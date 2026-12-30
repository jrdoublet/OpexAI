// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Compact loop only. A worker inside scale_scan belongs to scale_scan.
// Exclude the slack observation and head regen outside the orchestrator.
OpexOrchActive <- false;

function OpexRunOrchestratorTickTimed()
{
  ::OpexOrchActive = true;
  local result = this._runOrchestratorTickBeforeTimed();
  ::OpexOrchActive = false;
  return result;
}

function OpexOrchBegin()
{
  if (!OpexOrchActive || OpexLoopWait.task) return null;
  ::OpexOrchActive = false;
  return OpexLoopBegin();
}

function OpexOrchEnd(post, mark)
{
  if (mark == null) return;
  OpexLoopProfAdd(post, mark);
  ::OpexOrchActive = true;
}

function OpexCityFeederObserveTimed(lines, catalog, owner = null)
{
  local mark = OpexOrchBegin();
  local result = OpexCityFeederObserveBeforeTimed(lines, catalog, owner);
  OpexOrchEnd("orch.observe", mark);
  return result;
}

function OpexTraceDispatchReactiveTimed(owner, intention)
{
  local mark = OpexOrchBegin();
  local result = OpexTraceDispatchReactiveBeforeTimed(owner, intention);
  OpexOrchEnd("orch.reactive", mark);
  return result;
}

function OpexTraceWorkerStepTimed(worker, opsBudget, deadlineTick)
{
  local mark = OpexOrchBegin();
  local result = OpexTraceWorkerStepBeforeTimed(worker, opsBudget, deadlineTick);
  OpexOrchEnd("orch.worker", mark);
  return result;
}

// Inclusive parent. Subtract the dispatched tasks and any queue-side rail work.
function OpexRunBackgroundQueueTimed()
{
  local mark = OpexLoopBegin();
  local result = this._runBackgroundQueueBeforeTimed();
  OpexLoopProfAdd("orch.queue", mark);
  return result;
}

function OpexLocoReplaceReactiveStepTimed()
{
  local mark = OpexOrchBegin();
  local result = this._locoReplaceReactiveStepBeforeTimed();
  OpexOrchEnd("orch.loco", mark);
  return result;
}

function OpexContinueRailExpansionTimed()
{
  local mark = OpexOrchBegin();
  local result = this._continueRailExpansionBeforeTimed();
  OpexOrchEnd("orch.expansion", mark);
  return result;
}

function OpexOrchMeasure(post, step, owner)
{
  local mark = OpexOrchBegin();
  local result = step(owner);
  OpexOrchEnd(post, mark);
  return result;
}

function OpexLongGoodsTickTimed(owner)
{
  local result = OpexOrchMeasure("orch.goods", OpexLongGoodsTickBeforeTimed, owner);
  return result;
}

OpexLongGoodsTickBeforeTimed <- OpexLongGoodsTick;
OpexLongGoodsTick = OpexLongGoodsTickTimed;

function OpexRailGrowTickTimed(owner)
{
  local result = OpexOrchMeasure("orch.grow", OpexRailGrowTickBeforeTimed, owner);
  return result;
}

OpexRailGrowTickBeforeTimed <- OpexRailGrowTick;
OpexRailGrowTick = OpexRailGrowTickTimed;

function OpexRailLongStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.long", OpexRailLongStepBeforeTimed, owner);
  return result;
}

OpexRailLongStepBeforeTimed <- OpexRailLongStep;
OpexRailLongStep = OpexRailLongStepTimed;

function OpexRailLoopStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.loop", OpexRailLoopStepBeforeTimed, owner);
  return result;
}

OpexRailLoopStepBeforeTimed <- OpexRailLoopStep;
OpexRailLoopStep = OpexRailLoopStepTimed;

function OpexAsyncRegenStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.regen", OpexAsyncRegenStepBeforeTimed, owner);
  return result;
}

OpexAsyncRegenStepBeforeTimed <- OpexAsyncRegenStep;
OpexAsyncRegenStep = OpexAsyncRegenStepTimed;

function OpexScaleScanStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.scale_scan", OpexScaleScanStepBeforeTimed, owner);
  return result;
}

if ("OpexScaleScanStep" in this) {
  OpexScaleScanStepBeforeTimed <- OpexScaleScanStep;
  OpexScaleScanStep = OpexScaleScanStepTimed;
}

function OpexScaleRailStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.scale_rail", OpexScaleRailStepBeforeTimed, owner);
  return result;
}

if ("OpexScaleRailStep" in this) {
  OpexScaleRailStepBeforeTimed <- OpexScaleRailStep;
  OpexScaleRailStep = OpexScaleRailStepTimed;
}

function OpexAirTownShuttleStepTimed(owner)
{
  local result = OpexOrchMeasure("orch.shuttle", OpexAirTownShuttleStepBeforeTimed, owner);
  return result;
}

if ("OpexAirTownShuttleStep" in this) {
  OpexAirTownShuttleStepBeforeTimed <- OpexAirTownShuttleStep;
  OpexAirTownShuttleStep = OpexAirTownShuttleStepTimed;
}

OpexCityFeederObserveBeforeTimed <- OpexCityFeederObserve;
OpexCityFeederObserve = OpexCityFeederObserveTimed;
OpexTraceWorkerStepBeforeTimed <- OpexTraceWorkerStep;
OpexTraceWorkerStep = OpexTraceWorkerStepTimed;
OpexTraceDispatchReactiveBeforeTimed <- OpexTraceDispatchReactive;
OpexTraceDispatchReactive = OpexTraceDispatchReactiveTimed;
OpexAI._locoReplaceReactiveStepBeforeTimed <- OpexAI._locoReplaceReactiveStep;
OpexAI._locoReplaceReactiveStep <- OpexLocoReplaceReactiveStepTimed;
OpexAI._continueRailExpansionBeforeTimed <- OpexAI._continueRailExpansion;
OpexAI._continueRailExpansion <- OpexContinueRailExpansionTimed;
OpexAI._runBackgroundQueueBeforeTimed <- OpexAI._runBackgroundQueue;
OpexAI._runBackgroundQueue <- OpexRunBackgroundQueueTimed;
OpexAI._runOrchestratorTickBeforeTimed <- OpexAI._runOrchestratorTick;
OpexAI._runOrchestratorTick <- OpexRunOrchestratorTickTimed;
