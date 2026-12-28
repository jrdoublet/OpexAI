// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// probes_more bit 2 et journal. Etat transitoire, jamais une entree de decision.
// Une ligne par appel de la file (meme invalide) ou par appel reactif direct.
OpexPassClock <- { last = -1, ticks = {}, active = null };

// Deltas entre fin et debut, sans dependre des remises a zero annuelles.
// Sous profil, prendre les mesures existantes avant aggregation, y compris
// loop_wait. Le detail po01c/rail_search peut etre imbrique dans une tache.
function OpexPassTime(post, start, finish)
{
  local clock = OpexPassClock;
  if (clock.last < 0 || clock.active != null || finish <= clock.last) return;
  if (start < clock.last) start = clock.last;
  if (finish <= start) return;
  local rows = clock.ticks;
  if (!(post in rows)) rows.rawset(post, 0);
  rows[post] += finish - start;
}

function OpexPassProfile(post, ops, ticks, mark = null)
{
  OpexPassRaw(post, ops, ticks, mark);
  if (ticks <= 0 || mark == null) return;
  if (post.len() > "task.".len() && post.slice(0, "task.".len()) == "task.") {
    OpexPassTime(post.slice("task.".len()), mark.tick, mark.tick + ticks);
  } else if (post == "po01c" || post == "rail_search" || post == "events"
      || post == "save_projection" || post == "c117_sample" || post == "c117_skip"
      || post == "rail_throughput" || post == "v276" || post == "c67_hook") {
    OpexPassTime(post, mark.tick, mark.tick + ticks);
  }
}

// Journal sans LOOP_OPS : memes bornes de mesure sans activer le profileur.
function OpexPassTask(task, year, dispatch)
{
  local start = AIController.GetTick();
  local result = this._passTask(task, year, dispatch);
  OpexPassTime(task.name, start, AIController.GetTick());
  return result;
}

function OpexPassSearch()
{
  local start = AIController.GetTick();
  local result = this._passSearch();
  OpexPassTime("rail_search", start, AIController.GetTick());
  return result;
}

function OpexPassRegen(owner)
{
  local start = AIController.GetTick();
  local result = OpexPassRegenBase(owner);
  OpexPassTime("po01c", start, AIController.GetTick());
  return result;
}

function OpexPassRail(job)
{
  if (job == null) return "-";
  local key = job.kind + "." + job.phase;
  if ("startTick" in job) key += "." + job.startTick;
  if ("candidate" in job && job.candidate != null) {
    local c = job.candidate;
    if ("src" in c && "dst" in c) key += "." + c.src + "." + c.dst;
  } else if ("line" in job && job.line != null && "lineId" in job.line) key += "." + job.line.lineId;
  return key;
}

function OpexPassDeferred(job)
{
  return job != null && ("c77DefensiveDeferred" in job) && job.c77DefensiveDeferred;
}

function OpexPassBegin(owner, site)
{
  local clock = OpexPassClock;
  local tick = AIController.GetTick();
  local gap = owner._passSeen ? tick - clock.last : -1;
  local byTask = "";
  if (gap >= 0) foreach (post, ticks in clock.ticks) byTask += " t_" + post + "=" + ticks;
  clock.ticks = {};
  clock.active = { site = site, tick = tick, date = AIDate.GetCurrentDate(), gap = gap,
    times = byTask, before = OpexPassRail(owner._railSearch), invalid = owner._portfolioInvalidated,
    deferred = OpexPassDeferred(owner._railSearch), size = -1, rail = 0, pay = 0, ready = 0, first = -1, tries = 0, reason = "-", built = "",
    resumeRail = "-", preempt = false, blocked = false, selected = -1 };
}

// Constructible au sens des gardes d'entree uniquement. Ne jamais sonder la carte
// en construisant, attribuer un quai, memoriser un refus ou rejouer le selecteur.
function OpexPassReady(owner, p)
{
  local c = p.payload;
  if (c == null || owner._portfolioInvalidated) return false;
  if (!OpexModeVehicleRoom("rail", OpexTensionProjectVehicleCount(p)) || !OpexRailVehicleSlotAvailable()) return false;
  if (OpexAbandonedPairKey(c) in owner._abandonedPairs) return false;
  // Comme OpexAsyncDeferUnpublishedRail, sans son OpexDecide.
  if (OpexAsyncRepublishActive(owner) && OpexAsyncRailJobAlive(owner)) {
    local job = owner._po01cJob;
    if (job == null || !("eb14Published" in job) || job.eb14Published == null
        || !(OpexProjectKeyFor(p) in job.eb14Published)) return false;
  }
  if (MODE_AIR && MODE_RAIL && ("c121PrepStock" in c) && c.c121PrepStock
      && ("railPlan" in c) && c.railPlan != null) {
    local first = OPEX_AIR_CAT_FIRST_YEAR_ACTIVE || (owner._generationStageMonth >= 0
        && AIDate.GetYear(AIDate.GetCurrentDate()) == (owner._generationStageMonth - 1) / 12);
    return !first || OpexModePrioRailFirst();
  }
  return owner._railSearch == null;
}

function OpexPassSelection()
{
  local result = this._passSelection();
  local row = OpexPassClock.active;
  if (row == null || row.selected >= 0) return result;
  // Le selecteur differe vient de tourner, meme pour une passe invalidee.
  row.selected = AIController.GetTick();
  row.blocked = this._portfolioInvalidated;
  local list = this._projects == null ? null : this._projects.best;
  row.size = list == null ? 0 : list.len();
  if (row.size == 0) return result;
  local available = OpexAvailableCapital();
  foreach (rank, p in list) {
    if (p == null || p.mode != "rail") continue;
    row.rail++;
    if (OpexProjectFinanceCapital(p) > available) continue;
    row.pay++;
    if (OpexPassReady(this, p)) {
      if (row.first < 0) row.first = rank;
      row.ready++;
    }
  }
  return result;
}

function OpexPassWatch()
{
  local result = this._passWatch();
  if (OpexPassClock.active != null && result > 0) OpexPassClock.active.preempt = true;
  return result;
}

function OpexPassBuilt(year, projects, built)
{
  local result = this._passBuilt(year, projects, built);
  local row = OpexPassClock.active;
  // _consumeResumableRailAtPassStart ajoute le candidat rail brut.
  if (row != null) foreach (p in built) {
    if (row.built != "") row.built += ",";
    row.built += ("mode" in p) ? p.mode : "rail";
  }
  return result;
}

function OpexPassConsume(year)
{
  local result = this._passConsume(year);
  if (OpexPassClock.active != null) OpexPassClock.active.resumeRail = result.outcome;
  return result;
}

function OpexPassAttempt(year, project, rank, built, discards, anchor, yy)
{
  local n = discards.len();
  local result = this._passAttempt(year, project, rank, built, discards, anchor, yy);
  local row = OpexPassClock.active;
  if (row != null) {
    row.tries++;
    row.reason = result.outcome;
    local ds = result.discards;
    if (ds != null && ds.len() > 0 && (ds != discards || ds.len() > n)) {
      local last = ds[ds.len() - 1];
      if (last.mode == "rail" && last.rank == rank) row.reason = last.reason;
    }
  }
  return result;
}

function OpexPassEnd(owner, failed)
{
  local tick = AIController.GetTick();
  local date = AIDate.GetCurrentDate();
  local clock = OpexPassClock;
  local r = clock.active;
  clock.active = null;
  clock.last = tick;
  owner._passSeen = true;
  if (!DECISION_LOG || FAIR_PLAY_COURTESY) return;
  local outcome = r.built;
  if (failed) outcome = "error";
  else if (outcome == "") {
    if (r.blocked && r.site == "queue") outcome = "invalid";
    else if (r.preempt) outcome = "c83";
    else if (r.reason == "pending" || r.reason == "searching") outcome = "rail";
    else if (r.reason != "-") outcome = r.reason;
    else if (r.resumeRail != "-") outcome = r.resumeRail;
    else if (owner._railSearch != null) outcome = "busy";
    else outcome = r.size == 0 ? "empty" : "skip";
  }
  // Eviter OpexDecide qui ajouterait aussi une ligne TASK sur une passe muette.
  OpexDiagLog("PROJECT_PASS site=" + r.site + " d0=" + r.date + " t0=" + r.tick
      + " d1=" + date + " t1=" + tick + " gap=" + r.gap + " sel=" + r.selected
      + " job0=" + r.before + " job1=" + OpexPassRail(owner._railSearch)
      + " def0=" + (r.deferred ? 1 : 0) + " def1=" + (OpexPassDeferred(owner._railSearch) ? 1 : 0)
      + " inv0=" + (r.invalid ? 1 : 0) + " inv=" + (r.blocked ? 1 : 0)
      + " inv1=" + (owner._portfolioInvalidated ? 1 : 0) + " n=" + r.size
      + " rail=" + r.rail + " pay=" + r.pay + " ready=" + r.ready + " rank=" + r.first
      + " tries=" + r.tries + " last=" + r.reason + " consume=" + r.resumeRail
      + " out=" + outcome + r.times);
}

function OpexPassDispatch(task, year)
{
  OpexPassBegin(this, "queue");
  local result;
  try {
    result = this._passDispatch(task, year);
  } catch (error) {
    OpexPassEnd(this, true);
    throw error;
  }
  OpexPassEnd(this, false);
  return result;
}

function OpexPassDirect(year)
{
  local direct = OpexPassClock.active == null;
  if (direct) OpexPassBegin(this, "event");
  local result;
  try {
    result = this._passDirect(year);
  } catch (error) {
    if (direct) OpexPassEnd(this, true);
    throw error;
  }
  if (direct) OpexPassEnd(this, false);
  return result;
}

if ("_loopGuard" in OpexAI) {
  OpexPassRaw <- OpexLoopProfAddRaw;
  OpexLoopProfAddRaw = OpexPassProfile;
} else {
  OpexAI._passTask <- OpexAI._dispatchTaskGuarded;
  OpexAI._dispatchTaskGuarded <- OpexPassTask;
  OpexAI._passSearch <- OpexAI._continueRailSearch;
  OpexAI._continueRailSearch <- OpexPassSearch;
  OpexPassRegenBase <- OpexAsyncRegenStep;
  OpexAsyncRegenStep = OpexPassRegen;
}
OpexAI._passSeen <- false;
OpexAI._passDispatch <- OpexAI._dispatchProjects;
OpexAI._dispatchProjects <- OpexPassDispatch;
OpexAI._passDirect <- OpexAI._tryBuildProjects;
OpexAI._tryBuildProjects <- OpexPassDirect;
OpexAI._passSelection <- OpexAI._ensureSelection;
OpexAI._ensureSelection <- OpexPassSelection;
OpexAI._passWatch <- OpexAI._watchAirSlotTransitions;
OpexAI._watchAirSlotTransitions <- OpexPassWatch;
OpexAI._passBuilt <- OpexAI._recordDiscountBuildPass;
OpexAI._recordDiscountBuildPass <- OpexPassBuilt;
OpexAI._passConsume <- OpexAI._consumeRailSearch;
OpexAI._consumeRailSearch <- OpexPassConsume;
OpexAI._passAttempt <- OpexAI._tryBuildRailProject;
OpexAI._tryBuildRailProject <- OpexPassAttempt;
