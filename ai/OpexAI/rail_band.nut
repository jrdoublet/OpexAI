// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Private to one scan. Do not assume that fares decrease with travel time.
// Take maxima separately, over a superset of the possible final consists.
function OpexRailRevenueBound(cat, cargo, distance, cruise)
{
  local choices = cat.locoByCargoWagons[cargo];
  if ((RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
      && (cargo in cat.locoByCargoWagonsDist))
    choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], distance);
  local wagon = cat.wagonByCargo[cargo];
  local rating = 0.0, fare = 0, running = null;
  local trains = OpexEstimRailPhysicalTrainCap();
  foreach (i, loco in choices) {
    if (loco == null) continue;
    if (loco.price < 0 || loco.runningCost < 0) return null;
    local speed = OpexRailEffectiveSpeed(loco, wagon, i + 1, distance, null, cruise);
    if (speed < 1) continue;
    // Tiles per day per speed unit, exactly as in OpexLineEconomics.
    local days = distance.tofloat() / (0.036 * speed);
    if (days < 1) days = 1;
    local pct = OpexStationRatingForHeadway(2 * days / trains);
    local price = OpexCargoIncomeUnit(cargo, distance, OpexCeilDiv(days, 1));
    if (price > fare) fare = price;
    if (pct > rating) rating = pct;
    if (running == null || loco.runningCost < running) running = loco.runningCost;
  }
  if (running == null) return null;
  return { rating = rating, fare = fare, running = running, iterations = OpexRailIterations(distance) };
}

function OpexRailBandCharge(row, slice, mark)
{
  row.ops += OpexOpsMeasureEnd(mark);
  if (row.last != slice) { row.last = slice; row.slices++; }
}

function OpexRailBandPrint(job, phase)
{
  if (!DECISION_LOG || job == null || !("bandLog" in job)) return;
  local r = job.bandLog, u = r.unit;
  local served = r.stats.pairsOriginServed - r.initial.pairsOriginServed;
  local pairs = r.stats.pairsTotal - r.initial.pairsTotal;
  local text = "phase=" + phase + " batch=" + job.startTick + " index=" + r.index
      + " kind=" + u.kind + " cargo=" + u.cargo + " low=" + u.low + " high=" + u.high
      + " slices=" + r.slices + " ops=" + r.ops + " towns=" + r.towns;
  local evaluated = 0;
  foreach (key in ["noMonthly", "distanceShort", "distanceLong", "unsitable",
      "economicsUnavailable", "profitNonPositive", "ratioTooLow", "accepted"]) {
    local count = r.stats[key] - r.initial[key];
    evaluated += count;
    text += " " + key + "=" + count;
  }
  local legacy = u.kind == "long_goods";
  local abandoned = legacy || u.kind == "pax" ? u.abandonedRejected : u.inBand - pairs;
  local residual = legacy ? pairs - served - evaluated - u.emptyRejected : 0;
  OpexDecide("RAIL_BAND", text + " examined=" + (legacy ? pairs + abandoned + u.sourceRejected : u.examined)
      + " evaluated=" + (legacy ? evaluated + residual : u.evaluated)
      + " candidates=" + r.out.len() + " outside=" + (u.examined - u.inBand)
      + " air=" + u.airRejected + " served=" + (served - u.airRejected - u.roomRejected)
      + " room=" + u.roomRejected + " source=" + u.sourceRejected
      + " empty=" + u.emptyRejected + " sibling=" + residual
      + " bound=" + u.boundRejected
      + " abandoned=" + abandoned);
}

RAIL_STEP_LOG <- { month = -1, scan = false, orchestrator = false, counts = {} };

function OpexRailStepMonth()
{
  local state = RAIL_STEP_LOG, date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date) - 1;
  if (state.month == month) return;
  foreach (site in ["loop", "orchestrator"]) {
    if (!(site in state.counts)) continue;
    local text = "year=" + (state.month / 12) + " month=" + (state.month % 12 + 1) + " site=" + site;
    foreach (key, value in state.counts[site]) text += " " + key + "=" + value;
    OpexDecide("RAIL_STEP", text);
  }
  state.month = month;
  state.counts = { loop = {}, orchestrator = {} };
}

function OpexRailStepCount(reason)
{
  if (DECISION_LOG) {
    local state = RAIL_STEP_LOG;
    local counts = state.orchestrator ? state.counts.orchestrator : state.counts.loop;
    counts.rawset(reason, reason in counts ? counts[reason] + 1 : 1);
  }
  return false;
}

function OpexAsyncRegenStepAnnualBanded(owner)
{
  if (!DECISION_LOG) return OpexAsyncRegenStepAnnualBeforeBanded(owner);
  OpexRailStepMonth();
  local job = owner._asyncGenerationJob;
  local slices = job != null ? job.slices : 0;
  local held = ASYNC_KEEP_NON_AIR_ON_INVAL && !owner._regenerateAfterLoad
      && owner._portfolioInvalidated == "annual_air";
  local ran = OpexAsyncRegenStepAnnualBeforeBanded(owner);
  if (held) OpexRailStepCount("annual");
  if (ran) {
    OpexRailStepCount(RAIL_STEP_LOG.scan ? "admit_scan" : "admit_free");
    if (job != null && job.slices > slices) OpexRailStepCount("slice");
  }
  return ran;
}

function OpexRunOrchestratorTickBanded()
{
  RAIL_STEP_LOG.orchestrator = true;
  local result = this._runOrchestratorTickBeforeBanded();
  RAIL_STEP_LOG.orchestrator = false;
  return result;
}

function OpexOpcodeReportLinesBanded(year)
{
  if (DECISION_LOG) {
    OpexRailStepMonth();
    OpexRailBandPrint(this._asyncGenerationJob, "annual");
  }
  return this._opcodeReportLinesBeforeBanded(year);
}

require("rail_band_generated.nut");
// Preserve the pool wrapper, if installed, and its tagging after the scan.
if ("OpexAsyncScanRailBandBeforePool" in this) {
  ::OpexAsyncScanRailBandBeforePool = OpexAsyncScanRailBandBanded;
}
else if (RAIL_PAX_HUB & 1) {
  ::OpexAsyncScanRailBand = OpexAsyncScanRailBandBanded;
}

function OpexAsyncInstallAnnualGuardBanded(owner)
{
  if (DECISION_LOG) ::OpexAsyncGenerateRail = OpexRailBandsLogged;
  OpexAsyncInstallAnnualGuardBeforeBanded(owner);
}
::OpexAsyncInstallAnnualGuardBeforeBanded <- OpexAsyncInstallAnnualGuard;
::OpexAsyncInstallAnnualGuard = OpexAsyncInstallAnnualGuardBanded;
::OpexAsyncRegenStepAnnualBeforeBanded <- OpexAsyncRegenStepAnnual;
::OpexAsyncRegenStepAnnual = OpexAsyncRegenStepAnnualBanded;
::OpexAsyncRegenStepBeforeBanded <- OpexAsyncRegenStep;
::OpexAsyncRegenStep = OpexAsyncRegenStepBanded;
OpexAI._runOrchestratorTickBeforeBanded <- OpexAI._runOrchestratorTick;
OpexAI._runOrchestratorTick <- OpexRunOrchestratorTickBanded;
OpexAI._opcodeReportLinesBeforeBanded <- OpexAI._opcodeReportLines;
OpexAI._opcodeReportLines <- OpexOpcodeReportLinesBanded;
