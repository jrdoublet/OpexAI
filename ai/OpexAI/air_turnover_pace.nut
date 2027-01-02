// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Etat transitoire, jamais dans le portefeuille ni dans la file sauvegardee.
AIR_TURNOVER_PACE <- null;
AIR_TURNOVER_HAS_REST <- "OpexAirRest" in this;
AIR_TURNOVER_HAS_BUILD <- "SCALE_BUILD" in this;

function OpexTurnoverCountOffers(owner, groups, room)
{
  if (groups == null) return 0;
  local offers = [];
  foreach (entry in groups) {
    local list = typeof entry == "array" ? entry : [entry];
    foreach (p in list)
      if (p != null && p.mode == "air" && OpexTurnoverProjectAccepted(p)) offers.append(p);
  }
  if (offers.len() == 0) return 0;
  local valid = LARGE_MAP_SITE_CACHE ? OpexFilterAirAltsLargeMap(offers, owner._abandonedPairs, owner._lines)
      : OpexFilterAirAlternativesStillValid(offers, owner._abandonedPairs, owner._lines);
  local count = 0;
  foreach (p in valid) if (p.payload.planes <= room) count += p.payload.planes;
  return count;
}

// Les publications remplacent candidateGroups, parfois sur le meme portefeuille.
// Ajouter les invalidations du filtre de sites, meme au sein d'une journee.
function OpexTurnoverOffers(owner, pace, room)
{
  local groups = ("candidateGroups" in owner._projects) ? owner._projects.candidateGroups : null;
  local today = AIDate.GetCurrentDate();
  local lines = owner._layerRevisions.lines;
  // Un rejet peut aussi supprimer un groupe en place.
  local size = groups == null ? 0 : groups.len();
  local cache = pace.cache;
  if (cache != null && cache.groups == groups && cache.size == size && cache.room == room
      && cache.projects == owner._projects && cache.date == today && cache.lines == lines
      && cache.live == OPEX_LINES_REVISION && cache.site == OPEX_AIR_SITE_EPOCH
      && cache.abandon == OPEX_ABANDON_REVISION && cache.rollback == OPEX_AIR_ROLLBACK_REVISION)
    return cache.count;
  cache = { projects = owner._projects, groups = groups, size = size, date = today, lines = lines, live = OPEX_LINES_REVISION,
      site = OPEX_AIR_SITE_EPOCH, abandon = OPEX_ABANDON_REVISION, rollback = OPEX_AIR_ROLLBACK_REVISION,
      room = room, count = OpexTurnoverCountOffers(owner, groups, room) };
  pace.cache = cache;
  return cache.count;
}

function OpexTurnoverNext(owner, pace, room)
{
  local catalog = owner._taskQueue[0];
  local s = ("airRebuildState" in catalog) ? catalog.airRebuildState : null;
  local phase = OpexAirPhaseCurrent(s);
  if (phase == "air_cat_publish") return phase;
  local count = OpexTurnoverOffers(owner, pace, room);
  if (count > 0 && pace.last != "projects") return "projects";
  if (phase == "air_cat_apply") return phase;
  if (count >= room) return null;
  if (phase == null) return "catalog";
  // Endormie flotte pleine, ou faute de paire, la passe se reveille seule des qu'une place ou une gare a change.
  // Sa verification ne coute presque rien : la visiter une fois par pas ordinaire, sans tourner a vide.
  if (("scanFix" in s.cursor) && s.cursor.scanFix.asleep != null && pace.scanned) return null;
  return phase;
}

/* Une passe de projets se paie sur le compte de la construction (OpexFloorProjectsPaced), qui sert aussi
 * aux traces et aux chantiers de rail. Les pas de la campagne ont deja leur propre temps : comptes la
 * aussi, ils laissaient le rail sans credit tant que des places vendues restaient vides. */
function OpexTurnoverBuildPause()
{
  if (!AIR_TURNOVER_HAS_BUILD || SCALE_BUILD == null) return null;
  return { mark = SCALE_BUILD.mark, due = SCALE_BUILD.due, turn = SCALE_BUILD.turn, tick = AIController.GetTick() };
}

// Credit, chantier du et alternance reviennent a leur etat d'avant ; une ligne posee ici reste due.
function OpexTurnoverBuildResume(pause)
{
  if (pause == null) return;
  SCALE_BUILD.mark = pause.mark + AIController.GetTick() - pause.tick;
  if (pause.due) SCALE_BUILD.due = true;
  SCALE_BUILD.turn = pause.turn;
}

function OpexTurnoverExtraStep(owner, pace)
{
  if (!AIR_TURNOVER.refill || owner._projects == null || owner._railExpansion != null
      || owner._taskQueue == null || owner._taskQueue.len() == 0
      || OpexTurnoverLimit() != AIR_TURNOVER.limit || (AIR_TURNOVER_HAS_REST && OpexAirRest())) return false;
  local room = OpexTurnoverRoom();
  if (room <= 0) return false;
  local name = OpexTurnoverNext(owner, pace, room);
  pace.last = name;
  if (name == null) return false;
  if (name == "air_cat_scan") pace.scanned = true;
  foreach (index, task in owner._taskQueue) {
    if (task.name != name) continue;
    if (!task.enabled || (name in owner._failedTasks)) return false;
    local cursor = owner._taskCursor;
    local cycle = owner._taskCycle;
    local due = task.dueCycle;
    local pause = OpexTurnoverBuildPause();
    task.dueCycle = cycle;
    owner._taskCursor = index;
    try {
      // Appeler la file sans les rappels de cadence ou de construction du rail.
      if ("_runNextTaskBeforePaced" in owner) owner._runNextTaskBeforePaced();
      else if ("_listNextBase" in owner) owner._listNextBase();
      else owner._runNextTask();
    } catch (error) {
      owner._taskCursor = cursor;
      owner._taskCycle = cycle;
      task.dueCycle = due;
      OpexTurnoverBuildResume(pause);
      throw error;
    }
    owner._taskCursor = cursor;
    owner._taskCycle = cycle;
    OpexTurnoverBuildResume(pause);
    return true;
  }
  return false;
}

// Le pas ordinaire peut deja avoir visite le balayage endormi.
function OpexTurnoverRebuild(owner, task, year)
{
  if (AIR_TURNOVER_PACE != null && "airRebuildState" in task
      && OpexAirPhaseCurrent(task.airRebuildState) == "air_cat_scan")
    AIR_TURNOVER_PACE.scanned = true;
  return OpexAirContinueRebuildBeforeTurnover(owner, task, year);
}

function OpexTurnoverPace(owner, start)
{
  if (!AIR_TURNOVER.refill) {
    AIR_TURNOVER_PACE = null;
    return owner._turnoverBaseTick();
  }
  if (AIR_TURNOVER_PACE == null || AIR_TURNOVER_PACE.market != AIR_TURNOVER.market)
    AIR_TURNOVER_PACE = { market = AIR_TURNOVER.market, cache = null, last = null, scanned = false };
  AIR_TURNOVER_PACE.scanned = false;
  local ran = owner._turnoverBaseTick();
  local end = AIController.GetTick();
  // Meme si la file a rendu la main dans le tick courant, essayer une fois.
  while (OpexTurnoverExtraStep(owner, AIR_TURNOVER_PACE) && AIController.GetTick() - end < end - start) {}
  return ran;
}
