// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* GRANDES-CARTES-SUITE (reglage scale_fix, bits 32 et plus ; en dessous, module non charge).
 *
 * Sur une grande carte, un tour complet de la file peut etre long. Si la construction
 * doit attendre ce tour a chaque trace acheve, elle peut rester inactive alors que
 * la compagnie a les moyens de lancer le chantier suivant. De meme, relire tout le
 * catalogue a chaque changement d'industrie retarde les autres taches. Donner une
 * part du temps de calcul a chaque travail permet de poursuivre les chantiers en cours.
 *   bit 32 : la construction repasse entre deux autres taches tant qu'elle a de quoi faire ;
 *   bit 64 : une passe qui pose une ligne de rail lance le trace suivant quand la caisse paie toute la
 *            liste (avec le bit 32) ;
 *   bit 128 : le balayage cible (bit 1) cherche une ligne par type d'aeroport avec la passe courte
 *             (air_scan_fix bit 4), dans la part de temps d'une tache de la file ;
 *   bit 256 : une industrie qui ouvre ou ferme ne fait relire qu'elle, et aucun evenement ne fait plus
 *             recalculer les projets d'un seul bloc ;
 *   bit 512 : plus de quota de lignes aeriennes, 30 par an et 250 au total ;
 *   bit 1024 : une visite de la tache des statues sert toutes les villes admises, et plus la seule
 *              meilleure, tant que la caisse paie en plus toute la liste ;
 *   bit 131072 : le trace d'une seconde voie recoit la meme part de temps que celui d'une ligne neuve
 *                (avec le bit 32). Il occupe la seule place de recherche : lent, il retient toutes les
 *                lignes suivantes.
 *
 * Reduire le cout individuel des taches laisse leur ordre de passage intact.
 * Ici l'ordre change : la construction n'attend plus un tour complet. */

/* ----------------------------------------------------------------- bit 32 */

/* { mark, due, turn, track, rich }. Le credit est le temps ecoule depuis mark. due : la derniere passe a
 * bati sans vider la caisse, ou un trace vient de finir. turn : une passe vient d'avoir lieu.
 * track : trace en cours. rich : la caisse paie toute la liste de la passe (bit 64).
 * Transitoire : Load recommence sans credit. */
SCALE_BUILD <- null;
// Inverse de la part de construction, a calibrer sur le retard des autres taches.
const BUILD_TIME_FACTOR = 2;

/* Trace en cours d'une ligne neuve, et avec le bit 131072 d'une seconde voie. Jamais la reserve de projets
 * aeriens (isStockSearch), qui a son travailleur. */
function OpexPaceTrack(ai)
{
  local search = ai._railSearch;
  return search != null && (search.kind == "primary" || (SCALE_FIX & 131072)) && search.phase == "search"
      && !("isStockSearch" in search) ? search : null;
}

function OpexPaceTrackUpgrade(ai)
{
  local search = OpexPaceTrackBeforeUpgrade(ai);
  if (search == null || search.kind != "upgrade" || SCALE_BUILD.track == search) return search;
  // La seconde voie ne peut depenser le credit d'une passe en attente.
  // Garder la dette et ne pas remettre a zero un trace deja pris en charge.
  local tick = AIController.GetTick();
  if (SCALE_BUILD.mark < tick) SCALE_BUILD.mark = tick;
  return search;
}

// Une autre ligne peut prendre la derniere place pendant la recherche.
// Verifier aux deux bouts, sans memoriser un echec de trace au plafond.
function OpexStartRailUpgradeSearchPaced(line, prep)
{
  if (OpexRailVehicleSlotAvailable()) this._startRailUpgradeSearchBeforePaced(line, prep);
}

// La pose a lieu hors de la passe, dans la tranche qui suit la fin de recherche.
function OpexConsumeRailUpgradePaced()
{
  local line = this._railSearch.line;
  if ((("scrapping" in line) && line.scrapping) || !OpexRailVehicleSlotAvailable()) {
    this._railSearch = null;
    return;
  }
  local tick = AIController.GetTick();
  this._consumeRailUpgradeBeforePaced();
  if (SCALE_BUILD != null) SCALE_BUILD.mark += BUILD_TIME_FACTOR * (AIController.GetTick() - tick);
}

/* La construction (trace et passes) prend au plus autant de temps que le reste de la boucle : apres
 * d ticks de construction, mark avance de 2 d et le credit baisse de d. Sans rien a construire, le
 * credit reste nul et la boucle ne change pas. Une autre tache passe entre deux passes. */
function OpexRunNextTaskPaced()
{
  local tick = AIController.GetTick();
  if (SCALE_BUILD == null) SCALE_BUILD = { mark = tick, due = false, turn = false, track = null, rich = false };
  local build = SCALE_BUILD;
  if (OPEX_AIR_CAT_FIRST_YEAR_ACTIVE || this._projects == null) {
    build.mark = tick;
    return this._runNextTaskBeforePaced();
  }
  // Une seconde voie se cherche hors des passes : la prendre des le tour suivant.
  if (build.track == null && (SCALE_FIX & 131072)) build.track = OpexPaceTrack(this);
  local track = build.track;
  if (track != null) {
    while (track == this._railSearch && track.phase == "search"
        && AIController.GetTick() - tick < tick - build.mark) this._advanceRailSearchSliceWithLedgers();
    build.mark += BUILD_TIME_FACTOR * (AIController.GetTick() - tick);
    /* Trouve, la ligne est a poser ; sinon, la place de recherche est libre. */
    if (track != this._railSearch || track.phase != "search") {
      build.track = null;
      build.due = true;
    }
  } else if (!build.due && build.mark < tick) {
    build.mark = tick;
  }
  // Un portefeuille a refaire rendrait la main sans passer : le credit attend.
  if (build.due && !build.turn && !this._portfolioInvalidated && AIController.GetTick() > build.mark) {
    for (local index = 0; index < this._taskQueue.len(); index++) {
      local task = this._taskQueue[index];
      if (task.name != "projects") continue;
      if (!task.enabled || (task.name in this._failedTasks)) break;
      if (DECISION_LOG) OpexDecide("SCALE_BUILD", "credit=" + (AIController.GetTick() - build.mark));
      local cursor = this._taskCursor, due = task.dueCycle;
      task.dueCycle = this._taskCycle;
      this._taskCursor = index;
      local ran = false;
      try {
        ran = this._runNextTaskBeforePaced();
      } catch (error) {
        this._taskCursor = cursor;
        task.dueCycle = due;
        throw error;
      }
      this._taskCursor = cursor;
      build.turn = true;
      return ran;
    }
  }
  build.turn = false;
  return this._runNextTaskBeforePaced();
}

// Toute passe se paie, celles de la file et des evenements comprises.
function OpexFloorProjectsPaced(year)
{
  local build = SCALE_BUILD;
  if (build == null) return this._floorProjectsBeforePaced(year);
  local tick = AIController.GetTick();
  build.due = false;
  if (SCALE_FIX & 64) {
    // Premier geste de la passe : la selection qui suit est deja faite.
    this._ensureSelection();
    build.rich = this._projects != null && OpexAvailableCapital() >= this._projects.stats.selectedCapital;
  }
  local ran = this._floorProjectsBeforePaced(year);
  build.turn = true;
  build.track = OpexPaceTrack(this);
  build.mark += BUILD_TIME_FACTOR * (AIController.GetTick() - tick);
  return ran;
}

function OpexFinalizeChainBuildPassPaced(year, builtCount, chainBuildFactor, chainStopReason, discardedInPass)
{
  local stop = this._finalizeChainBuildPassBeforePaced(year, builtCount, chainBuildFactor, chainStopReason, discardedInPass);
  if (builtCount > 0 && stop != "cash" && SCALE_BUILD != null) SCALE_BUILD.due = true;
  return stop;
}

/* La passe s'arretait au premier trace lance. Elle continue si le projet suivant se paie en plus de
 * ce trace ; les autres lignes de rail attendent la place de recherche, comme avant. */
function OpexPaceCovers(ai, project, rank)
{
  local best = ai._projects.best, left = OpexAvailableCapital() - OpexProjectFinanceCapital(project);
  for (local i = rank + 1; i < best.len(); i++) {
    if (best[i] != null && best[i].mode != "rail") return OpexProjectFinanceCapital(best[i]) <= left;
  }
  return false;
}

function OpexTryBuildRailProjectPaced(year, project, rank, builtCount, passDiscards, anchor, yy)
{
  local attempt = this._tryBuildRailProjectBeforePaced(year, project, rank, builtCount, passDiscards, anchor, yy);
  if (attempt.outcome == "pending" && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE
      && OpexPaceCovers(this, project, rank)) attempt.outcome = "searching";
  return attempt;
}

/* Une passe cedait sa place a la reaction qu'elle venait de lancer. Avec le bit 1, celle-ci part
 * dans sa propre file et dure des semaines. */
function OpexWatchAirSlotTransitionsPaced()
{
  local reactions = this._watchAirSlotTransitionsBeforePaced();
  return (SCALE_FIX & 1) ? 0 : reactions;
}

/* ----------------------------------------------------------------- bit 64 */

/* Des le deuxieme chantier d'une passe, le plancher marginal ecarte une ligne dont le profit par vehicule est
 * sous la moyenne du mode ; en tete de la passe suivante, il ne la regarde meme pas. Il reserve l'argent
 * aux meilleurs projets. Quand la caisse les paie tous, il ne fait que couter une passe : la place de
 * recherche reste vide derriere chaque ligne posee. Rail seulement : les lignes faibles des autres
 * modes prendraient des places d'avions ou de vehicules routiers. */
function OpexFloorScanPaced(lines, project)
{
  if (SCALE_BUILD != null && SCALE_BUILD.rich && project != null && project.mode == "rail")
    return OpexCalibratedProfit(project) <= 0;
  return OpexFloorScanBeforePaced(lines, project);
}

/* ---------------------------------------------------------------- bit 128 */

/* Le balayage en cours relit l'etat vivant a chaque tranche : la meme ville n'attend pas un second
 * tour derriere lui. */
function OpexDispatchReactiveIntentionPaced(intention)
{
  if (intention != null && SCALE_SCAN != null && intention.key == SCALE_SCAN.key) return false;
  return this._dispatchReactiveIntentionBeforePaced(intention);
}

function OpexScaleScanTakePaced(ai, key, payload)
{
  local race = ("reason" in payload) && payload.reason == "air_slot_race";
  // Le creneau a pu partir pendant l'attente derriere un autre balayage.
  if (race && AITown.GetAllowedNoise(payload.entityId) <= 0) return;
  // Le travailleur actif sauvegarde sans le bit 1 a perdu sa cle de file reactive.
  if (key == "reactive|save" && ("targeted" in payload) && payload.targeted && payload.entityKind == "town")
    key = "reactive|town|" + payload.entityId + "|air";
  OpexScaleScanTakeBeforePaced(ai, key, payload);
  if (!race || !(AIR_SCAN_FIX & 4)) return;
  local fix = { opened = SCALE_SCAN.date, previous = 0, initial = false, tick = SCALE_SCAN.tick,
      useful = 0, published = 0, portfolio = null, work = null, refused = {}, minDist = 0,
      towns = null, combos = null, asleep = null, slices = 0, judged = 0, searched = 0, passes = 0,
      cut = 0, target = payload.entityId };
  payload.airState <- { airCursor = { scanFix = fix } };
  SCALE_SCAN.fix <- fix;
}

/* La part d'une tache de la file : le temps ecoule divise par le nombre de taches. Une unite qui
 * deborde (un emplacement, une paire) se rend au meme taux. */
function OpexScaleScanStepPaced(ai)
{
  local scan = SCALE_SCAN;
  if (ai._projects == null || !("fix" in scan)) {
    OpexScaleScanStepBeforePaced(ai);
    return;
  }
  // A la publication, la premiere tranche doit aussi payer sa part.
  if (scan.wait) {
    local catalog = ai._taskQueue[0];
    if (("airRebuildState" in catalog) && catalog.airRebuildState != null) {
      scan.mark = AIController.GetTick();
      return;
    }
    scan.wait = false;
  }
  local tasks = 0;
  for (local i = 0; i < ai._taskQueue.len(); i++) if (ai._taskQueue[i].enabled) tasks++;
  if (tasks == 0) return;
  local tick = AIController.GetTick(), share = (tick - scan.mark) / tasks;
  if (share <= 0) return;
  scan.fix.useful = share * OPS_PER_TICK;
  scan.mark = tick - share;
  try {
    OpexScaleScanStepBeforePaced(ai);
  } catch (error) {
    // Ne pas laisser les appels AIR ordinaires utiliser les hubs du balayage interrompu.
    scan.running = false;
    SCALE_SCAN = null;
    throw error;
  }
  local now = AIController.GetTick(), over = now - tick - share;
  scan.mark = over > 0 ? now + over * tasks : now;
  if (SCALE_SCAN == null && DECISION_LOG) OpexDecide("SCALE_TARGET", "town=" + scan.fix.target
      + " searched=" + scan.fix.searched + " judged=" + scan.fix.judged);
}

// La ville visee doit offrir son propre creneau, comme dans le balayage cible exhaustif.
function OpexScanFindTownPaced(ctx, scan, town, airport)
{
  if (!("target" in scan) || town.id != scan.target) return OpexScanFindTownBeforePaced(ctx, scan, town, airport);
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(town, null, -1, ctx.catalog)) return null;
  local second = OpexAirTownServed(town, ctx.lines, ctx.servedDiag);
  if (second && (!(town.id in ctx.topSlotTownIds) || !OpexAirSecondSlotOpen(town))) return null;
  scan.searched++;
  scan.work.probes.townsLeft = scan.work.townsLeft--;
  local site = OpexAirFindSite(town, airport, scan.work.probes, town.id);
  if (site != null && second) site.secondAirportSlot <- true;
  return site;
}

/* La ville visee d'abord, puis ses partenaires dans l'ordre de la passe courte, jusqu'a la premiere
 * paire admise : une proposition par type d'aeroport. */
function OpexAirPlansHubToSitePhasePaced(ctx, combo, airport, plane)
{
  local scan = OpexScanState(ctx);
  if (scan == null || !("target" in scan)) return OpexAirPlansHubToSitePhaseBeforePaced(ctx, combo, airport, plane);
  if (scan.work == null || !ctx.hubSnapshotRestored) {
    OpexScanOpen(ctx, scan, airport);
    local ends = scan.work.open, at = 0;
    while (at < ends.len() && (ends[at].hub || ends[at].town.id != scan.target)) at++;
    if (at < ends.len()) {
      local end = ends[at];
      ends.remove(at);
      ends.insert(0, end);
    }
  }
  local open = scan.work.open;
  for (local started = false; open.len() > 1 && !open[0].hub && open[0].town.id == scan.target; started = true) {
    if (started && OpexAirLazyBudgetSpent(ctx)) {
      ctx.resumeState.bestPlan = ctx.bestPlan;
      return false;
    }
    if (!OpexScanReady(ctx, scan, 0, airport, plane)) continue;
    local at = OpexScanPartner(ctx, scan);
    if (at < 0) break;
    if (!OpexScanReady(ctx, scan, at, airport, plane)) continue;
    if (OpexScanJudge(ctx, scan, combo, airport, plane, open[0], open[at])) break;
    scan.refused.rawset(OpexAirPairKey(open[0], open[at]), true);
  }
  scan.work = null;
  scan.refused = {};
  return true;
}

/* ---------------------------------------------------------------- bit 256 */

/* Avant le premier portefeuille, cette reaction le calculait d'un seul bloc. Le balayage en tranches le
 * prepare deja, et l'industrie neuve est au catalogue : la regeneration attend sa publication. */
function OpexDispatchReactiveIntentionDeferred(intention)
{
  if (intention != null && this._projects == null && !OpexAirPhaseFailed(this)) {
    if (intention.kind == "regen") {
      this._enqueueReactive(intention.key, intention.kind, intention.payload);
      return false;
    }
    if (intention.kind == "refresh_entity" && ("reason" in intention.payload)
        && intention.payload.reason == "industry_open") return false;
  }
  return this._dispatchReactiveIntentionBeforeDeferred(intention);
}

/* Sans ligne changee depuis le dernier acquittement, une industrie ou un moteur neuf faisait refaire
 * rail et route d'un bloc (2 300 ticks en 512 x 512). Le lot en tranches les prend aussi. */
function OpexModeRegenTargetsIncremental()
{
  local modes = this._modeRegenTargetsBeforeIncremental();
  if (!ASYNC_REGEN_ENABLED || modes == null || modes.len() == 0) return modes;
  if (CANDIDATE_SLICES_MODE > 0) OpexRequestCandidateSlices(this._catalog);
  return null;
}

/* Ajouter ou retirer un rang dans les listes des cargos d'un type. Tables et listes neuves, comme
 * apres une relecture : un calcul en tranches garde celles qu'il a copiees. */
function OpexPaceRank(catalog, field, cargos, rank, add)
{
  local table = clone catalog[field];
  for (local i = 0; i < cargos.len(); i++) {
    local ranks = cargos[i] in table ? clone table[cargos[i]] : [];
    if (add) ranks.append(rank);
    else for (local k = ranks.len() - 1; k >= 0; k--) if (ranks[k] == rank) ranks.remove(k);
    // Une liste vide passerait pour un debouche.
    if (ranks.len() > 0) table.rawset(cargos[i], ranks);
    else if (cargos[i] in table) table.rawdelete(cargos[i]);
  }
  catalog[field] = table;
}

/* Une industrie a ouvert ou va fermer : elle seule change. Le rang des autres ne bouge pas ; la
 * relecture suivante du catalogue remet la liste dans son ordre. */
function OpexPaceIndustry(catalog, id, open)
{
  local list = clone catalog.industries, old = list.len() - 1;
  while (old >= 0 && list[old].id != id) old--;
  local type = open ? AIIndustry.GetIndustryType(id) : -1, valid = AIIndustryType.IsValidIndustryType(type);
  // Les trois champs changent ensemble ou pas du tout (OpexAsyncRegenPublish les compare un par un).
  if (old < 0 && !valid) return;
  // Un numero libere sert de nouveau : l'ancienne industrie sort aussi a l'ouverture.
  if (old >= 0) {
    local gone = list[old].type;
    OpexPaceRank(catalog, "producers", catalog._cargoArray(AIIndustryType.GetProducedCargo(gone)), old, false);
    OpexPaceRank(catalog, "acceptors", catalog._cargoArray(AIIndustryType.GetAcceptedCargo(gone)), old, false);
    list[old] = { id = -1, tile = list[old].tile, type = gone, isTransformer = false };
  }
  if (valid) {
    local produced = catalog._cargoArray(AIIndustryType.GetProducedCargo(type));
    local accepted = catalog._cargoArray(AIIndustryType.GetAcceptedCargo(type));
    OpexPaceRank(catalog, "producers", produced, list.len(), true);
    OpexPaceRank(catalog, "acceptors", accepted, list.len(), true);
    list.append({ id = id, tile = AIIndustry.GetLocation(id), type = type,
        isTransformer = produced.len() > 0 && accepted.len() > 0 });
  }
  catalog.industries = list;
  CARGO_ORDER_CACHE = null;
}

// Comme _onIndustryOpen, sauf la relecture de toutes les industries.
function OpexOnIndustryOpenIncremental(event)
{
  local opened = AIEventIndustryOpen.Convert(event);
  if (opened == null) return;
  local id = opened.GetIndustryID();
  this._markDirty("industry_open", ["industries"], ["rail", "road"], true, true, "industry", id);
  if (!AIIndustry.IsValidIndustry(id)) return;
  local type = AIIndustry.GetIndustryType(id);
  if (DECISION_LOG) OpexDecide("EVENT_INDUSTRY_OPEN", "industry=" + id + " type=" + type);
  OpexSign(AIMap.GetTileIndex(1, 1), "IO|" + (AIDate.GetYear(AIDate.GetCurrentDate()) % 100)
      + "|" + id + "|" + type);
  if (this._catalog != null) OpexPaceIndustry(this._catalog, id, true);
}

function OpexOnIndustryCloseIncremental(event)
{
  this._onIndustryCloseBeforeIncremental(event);
  local closed = AIEventIndustryClose.Convert(event);
  if (closed != null && this._catalog != null) OpexPaceIndustry(this._catalog, closed.GetIndustryID(), false);
}

/* La regeneration ciblee relisait villes, industries et moteurs pour chaque mode, puis reclassait tout.
 * L'industrie neuve est deja au catalogue. La recherche par tranches prend la demande et rien
 * n'est encore a reclasser. */
function OpexWorkerRegenCandidatesStepIncremental(worker, opsBudget, deadlineTick)
{
  // Memes gardes que le travailleur de la file reactive.
  if (worker == null || !("state" in worker) || typeof worker.state != "table"
      || !("ai" in worker) || worker.ai == null) return "cancelled";
  local s = worker.state, owner = worker.ai;
  if (!("modes" in s) || typeof s.modes != "array") return "cancelled";
  if (!("cursor" in s)) s.cursor <- 0;
  if (owner._projects != null && ("reason" in s) && s.reason == "industry_open" && s.cursor < s.modes.len()) {
    if (CANDIDATE_SLICES_MODE > 0) {
      OpexRequestCandidateSlices(owner._catalog, "industry", s.entityId);
      s.cursor = s.modes.len();
      OpexFinishRegenEntity(owner, s);
      return "done";
    }
    s.preparedCursor <- s.cursor;
  }
  return OpexRegenCandidatesStepPreIncremental(worker, opsBudget, deadlineTick);
}

/* ---------------------------------------------------------------- bit 512 */

/* Aucune mesure ne fonde ces quotas (revue du 07/12). Le premier s'atteint la deuxieme et la troisieme
 * annee en 512 x 512. La limite d'avions du jeu, la caisse et le classement decident. */
function OpexAirLineQuotaUnlimited(lines, year, remaining = false)
{
  return null;
}

/* --------------------------------------------------------------- bit 1024 */

// La meilleure d'abord, et la meme ville que la visite entre deux egales.
function OpexPaceStatueOrder(a, b)
{
  if (a.project.score != b.project.score) return a.project.score > b.project.score ? -1 : 1;
  return a.town < b.town ? -1 : (a.town > b.town ? 1 : 0);
}

/* La visite evalue toutes les villes, une vingtaine de ticks, et ne posait qu'une statue, un tick. La
 * suivante attendait un tour de file, deux a cinq mois en 512 x 512 : deux statues par an, caisse pleine.
 * Cout et avance de valeur sont relus avant chaque achat. Meme avec cette avance, qui libere la premiere,
 * chaque statue de plus doit se rembourser dans le delai exige sans elle. */
function OpexStatueExtraTownsHookPaced(ai, strict, kept)
{
  if (ai._projects == null) return;
  kept.sort(OpexPaceStatueOrder);
  foreach (item in kept) {
    if (AITown.HasStatue(item.town)) continue;
    // Les gains ne sont plafonnes que sans avance : une fois perdue, tout est a reevaluer.
    if (!strict && !OpexStatueHasValueLead()) return;
    local cost = OpexStatueMeasureCost(item.town), cash = OpexAvailableCapital();
    if (cost <= 0) continue;
    if (item.project.deltaP * STATUE_STRICT_HORIZON_YEARS <= cost) return;
    if (cash - cost < ai._projects.stats.selectedCapital) return;
    local built = AITown.PerformTownAction(item.town, AITown.TOWN_ACTION_BUILD_STATUE);
    if (DECISION_LOG) OpexDecide(built ? "V249_STATUE" : "V249_SKIP", (built ? "" : "reason=failed ") + "town=" + item.town
        + " gain=" + item.gain + " cost=" + cost + " cash=" + cash + " same_visit=1");
  }
}

/* -------------------------------------------------------------- installation */

// Apres scale_fix.nut et air_scan_fix.nut, avant la creation de l'instance.
function OpexPaceInstall()
{
  if (SCALE_FIX & 32) {
    if (SCALE_FIX & 131072) {
      ::OpexPaceTrackBeforeUpgrade <- OpexPaceTrack;
      ::OpexPaceTrack = OpexPaceTrackUpgrade;
      OpexAI._startRailUpgradeSearchBeforePaced <- OpexAI._startRailUpgradeSearch;
      OpexAI._startRailUpgradeSearch <- OpexStartRailUpgradeSearchPaced;
      OpexAI._consumeRailUpgradeBeforePaced <- OpexAI._consumeRailUpgrade;
      OpexAI._consumeRailUpgrade <- OpexConsumeRailUpgradePaced;
    }
    OpexAI._runNextTaskBeforePaced <- OpexAI._runNextTask;
    OpexAI._runNextTask <- OpexRunNextTaskPaced;
    if (AIR_SCAN_FIX & 32) {
      require("pace_published_generated.nut");
      OpexAI._runNextTask <- OpexRunNextTaskPublished;
    }
    OpexAI._floorProjectsBeforePaced <- OpexAI._floorProjects;
    OpexAI._floorProjects <- OpexFloorProjectsPaced;
    OpexAI._finalizeChainBuildPassBeforePaced <- OpexAI._finalizeChainBuildPass;
    OpexAI._finalizeChainBuildPass <- OpexFinalizeChainBuildPassPaced;
    OpexAI._tryBuildRailProjectBeforePaced <- OpexAI._tryBuildRailProject;
    OpexAI._tryBuildRailProject <- OpexTryBuildRailProjectPaced;
    OpexAI._watchAirSlotTransitionsBeforePaced <- OpexAI._watchAirSlotTransitions;
    OpexAI._watchAirSlotTransitions <- OpexWatchAirSlotTransitionsPaced;
  }
  if ((SCALE_FIX & 64) && (SCALE_FIX & 32)) {
    ::OpexFloorScanBeforePaced <- OpexFloorScan;
    ::OpexFloorScan = OpexFloorScanPaced;
  }
  if ((SCALE_FIX & 128) && (SCALE_FIX & 1)) {
    OpexAI._dispatchReactiveIntentionBeforePaced <- OpexAI._dispatchReactiveIntention;
    OpexAI._dispatchReactiveIntention <- OpexDispatchReactiveIntentionPaced;
    ::OpexScaleScanTakeBeforePaced <- OpexScaleScanTake;
    ::OpexScaleScanTake = OpexScaleScanTakePaced;
    if (AIR_SCAN_FIX & 4) {
      ::OpexScaleScanStepBeforePaced <- OpexScaleScanStep;
      ::OpexScaleScanStep = OpexScaleScanStepPaced;
      ::OpexScanFindTownBeforePaced <- OpexScanFindTown;
      ::OpexScanFindTown = OpexScanFindTownPaced;
      ::OpexAirPlansHubToSitePhaseBeforePaced <- OpexAirPlansHubToSitePhase;
      ::OpexAirPlansHubToSitePhase = OpexAirPlansHubToSitePhasePaced;
    }
  }
  if (SCALE_FIX & 256) {
    OpexAI._dispatchReactiveIntentionBeforeDeferred <- OpexAI._dispatchReactiveIntention;
    OpexAI._dispatchReactiveIntention <- OpexDispatchReactiveIntentionDeferred;
    OpexAI._modeRegenTargetsBeforeIncremental <- OpexAI._modeRegenTargets;
    OpexAI._modeRegenTargets <- OpexModeRegenTargetsIncremental;
    OpexAI._onIndustryOpen <- OpexOnIndustryOpenIncremental;
    OpexAI._onIndustryCloseBeforeIncremental <- OpexAI._onIndustryClose;
    OpexAI._onIndustryClose <- OpexOnIndustryCloseIncremental;
    ::OpexRegenCandidatesStepPreIncremental <- OpexWorkerRegenCandidatesStep;
    // Sans la garde de la file reactive, le registre conserve la fonction liee avant le chargement.
    if (OPEX_WORKER_REGISTRY.regen_candidates.step == OpexRegenCandidatesStepPreIncremental)
      OPEX_WORKER_REGISTRY.regen_candidates.step = OpexWorkerRegenCandidatesStepIncremental;
    ::OpexWorkerRegenCandidatesStep = OpexWorkerRegenCandidatesStepIncremental;
  }
  if (SCALE_FIX & 512) ::OpexAirLineQuota = OpexAirLineQuotaUnlimited;
  if (SCALE_FIX & 1024) ::OpexStatueExtraTownsHook = OpexStatueExtraTownsHookPaced;
}
OpexPaceInstall();
// En dernier : la fermeture doit primer sur le bit 64 sans toucher aux secondes voies.
if (SCALE_FIX & 262144) require("rail_chain.nut");
