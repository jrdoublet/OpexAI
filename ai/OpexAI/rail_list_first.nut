// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Transient like the selection and the live pathfinder. A fresh VM after
// Load starts with the normal queue until a pass sees the rebuilt list.
const RAIL_LIST_YEAR_DAYS = 365;
OPEX_RAIL_LIST <- { ready = 0, laid = 0, rest = false, cycle = null, start = 0, build = 0, recalled = false };

function OpexRailListLog(phase)
{
  local s = OPEX_RAIL_LIST;
  OpexDecide("RAIL_LIST_FIRST", "phase=" + phase + " ready=" + s.ready
      + " laid=" + s.laid + " build_ticks=" + s.build
      + " other_ticks=" + (AIController.GetTick() - s.start - s.build));
}

function OpexRailListClock(owner, tick)
{
  local s = OPEX_RAIL_LIST;
  if (s.cycle != owner._taskCycle) {
    s.cycle = owner._taskCycle;
    s.start = tick;
    s.build = 0;
  }
}

function OpexRailListPass(year)
{
  local tick = AIController.GetTick();
  OpexRailListClock(this, tick);
  local s = OPEX_RAIL_LIST;
  s.ready = 0;
  local result = this._listPassBase(year);
  this._ensureSelection();
  local ready = 0, laid = 0;
  // Same payable selection as PROJECT_PASS, sampled after construction.
  // The occupied search slot delays dispatch, it does not empty the list.
  if (this._projects != null && this._projects.best != null && !this._portfolioInvalidated
      && OpexRailVehicleSlotAvailable()) {
    local available = OpexAvailableCapital();
    local gate = OpexAsyncRepublishActive(this) && OpexAsyncRailJobAlive(this);
    local job = this._asyncGenerationJob;
    local keys = gate && job != null && ("publishedRailPairs" in job) ? job.publishedRailPairs : null;
    foreach (p in this._projects.best) {
      if (p == null || p.mode != "rail" || p.payload == null
          || OpexProjectFinanceCapital(p) > available) continue;
      if (gate && (keys == null || !(OpexProjectKeyFor(p) in keys))) continue;
      if (OpexAbandonedPairKey(p.payload) in this._abandonedPairs) continue;
      if (OpexModeVehicleRoom("rail", OpexTensionProjectVehicleCount(p))) ready++;
    }
  }
  local cutoff = AIDate.GetCurrentDate() - RAIL_LIST_YEAR_DAYS;
  if (this._lines != null) foreach (line in this._lines)
    if (line.mode == "rail" && ("buildDate" in line) && line.buildDate > cutoff) laid++;
  if (ready <= laid) s.rest = false;
  s.ready = ready;
  s.laid = laid;
  s.build += AIController.GetTick() - tick;
  if (DECISION_LOG) OpexRailListLog(ready > laid ? "full" : "free");
  return result;
}

function OpexRailListFull(owner)
{
  return OPEX_RAIL_LIST.ready > OPEX_RAIL_LIST.laid && owner._projects != null
      && !owner._portfolioInvalidated && !("projects" in owner._failedTasks);
}

// Inside the slack ledger, hence below OpexRunNextTaskWithSlackLedgerModel. Its caller clears
// _railWorkerSteppedThisTick. Never step the worker in a priority visit.
function OpexRailListNext()
{
  local tick = AIController.GetTick();
  OpexRailListClock(this, tick);
  local s = OPEX_RAIL_LIST;
  // A short pass can keep its tick credit forever without advancing the queue.
  if (!s.recalled && OpexRailListFull(this) && (this._railSearch == null || this._railSearch.phase == "build")
      && s.build <= tick - s.start - s.build) {
    foreach (task in this._taskQueue) {
      if (task.name != "projects") continue;
      if (!task.enabled) break;
      s.recalled = true;
      task.dueCycle = this._taskCycle + 1;
      this._lastDispatchedTaskName = task.name;
      if (DECISION_LOG) {
        _currentTaskName = task.name;
        _currentTaskLogged = false;
        OpexRailListLog("pass");
      }
      return this._dispatchTaskGuarded(task, AIDate.GetYear(AIDate.GetCurrentDate()), OpexDispatchSelectedTask);
    }
  }
  s.recalled = false;
  local ran = this._listNextBase();
  // A wrap inside the scan charges its first ordinary task to the new cycle.
  OpexRailListClock(this, tick);
  return ran;
}

function OpexRailListInstall(mask)
{
  OpexAI._listPassBase <- OpexAI._tryBuildProjects;
  OpexAI._tryBuildProjects <- OpexRailListPass;
  if (mask >= 2) {
    if (mask & 4) {
      if (mask & 2) OpexRailListCatalog();
      if (mask == 4) OpexAI._tryBuildProjects <- OpexAI._listPassBase;
      require("rail_list_due.nut");
    } else OpexRailListCatalog();
  }
  if (mask & 1) {
    OpexAI._listNextBase <- OpexAI._runNextTask;
    OpexAI._runNextTask <- OpexRailListNext;
  }
}

function OpexRailListRest(owner, snapshot)
{
  if (!OpexRailListFull(owner) || owner._regenerateAfterLoad) return false;
  // A new batch may have taken ownership since the last pass. Before
  // its first eligible publication the rail scan can hold the entire build queue.
  local job = owner._asyncGenerationJob;
  if (OpexAsyncRepublishActive(owner) && OpexAsyncRailJobAlive(owner)
      && (job == null || !("publishedRailPairs" in job) || job.publishedRailPairs == null
          || job.publishedRailPairs.len() == 0)) return false;
  local r = owner._layerRevisions;
  // Lines change on every build. Only changes to the supply, acceptance
  // or rail engines invalidate the reason to wait for this snapshot.
  local rest = r != null && r.engines.rail == snapshot.engines_rail
      && r.towns == snapshot.towns && r.industries == snapshot.industries;
  if (DECISION_LOG && rest != OPEX_RAIL_LIST.rest) {
    OPEX_RAIL_LIST.rest = rest;
    OpexRailListLog(rest ? "rest" : "free");
  }
  return rest;
}

function OpexRailListStep(owner)
{
  local job = owner._asyncGenerationJob;
  if (job != null && ("listWaiting" in job)) {
    if (OpexRailListRest(owner, job.snapshot)) return false;
    delete job.listWaiting;
    job.yieldTickToBuild = false;
  }
  return OpexRailListStepBase(owner);
}

function OpexRailListCatalog()
{
  require("rail_list_first_generated.nut");
  // Called on the root table from main, including the rail lot wrappers.
  // Direct assignments pay for the extra mask dispatch at load time.
  OpexAsyncGenerateRail = OpexAsyncGenerateRailListFirst;
  // The annual guard selects the logged generator later, in LoadSettings.
  OpexRailBandsLogged = OpexRailBandsLoggedListFirst;
  OpexContinueCandidateSlices = OpexContinueCandidateSlicesListFirst;
  ::OpexRailListStepBase <- OpexAsyncRegenStep;
  OpexAsyncRegenStep = OpexRailListStep;
}
