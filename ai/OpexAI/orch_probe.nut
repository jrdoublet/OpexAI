// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Compact loop only. A worker inside scale_scan belongs to scale_scan.
// Exclude the slack observation and head regen outside the orchestrator.
OpexOrchActive <- false;

function OpexOrchTick()
{
  ::OpexOrchActive = true;
  local result = this._beforeOrchTick();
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

function OpexOrchObserve(lines, catalog, owner = null)
{
  local mark = OpexOrchBegin();
  local result = OpexOrchBeforeObserve(lines, catalog, owner);
  OpexOrchEnd("orch.observe", mark);
  return result;
}

function OpexOrchReactive(owner, intention)
{
  local mark = OpexOrchBegin();
  local result = OpexOrchBeforeReactive(owner, intention);
  OpexOrchEnd("orch.reactive", mark);
  return result;
}

function OpexOrchWorker(worker, opsBudget, deadlineTick)
{
  local mark = OpexOrchBegin();
  local result = OpexOrchBeforeWorker(worker, opsBudget, deadlineTick);
  OpexOrchEnd("orch.worker", mark);
  return result;
}

// Inclusive parent. Subtract the dispatched tasks and any queue-side rail work.
function OpexOrchQueue()
{
  local mark = OpexLoopBegin();
  local result = this._beforeOrchQueue();
  OpexLoopProfAdd("orch.queue", mark);
  return result;
}

function OpexOrchLoco()
{
  local mark = OpexOrchBegin();
  local result = this._beforeOrchLoco();
  OpexOrchEnd("orch.loco", mark);
  return result;
}

function OpexOrchExpansion()
{
  local mark = OpexOrchBegin();
  local result = this._beforeOrchExpansion();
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

function OpexOrchGoods(owner)
{
  local result = OpexOrchMeasure("orch.goods", OpexOrchBeforeGoods, owner);
  return result;
}

OpexOrchBeforeGoods <- OpexLongGoodsTick;
OpexLongGoodsTick = OpexOrchGoods;

function OpexOrchGrow(owner)
{
  local result = OpexOrchMeasure("orch.grow", OpexOrchBeforeGrow, owner);
  return result;
}

OpexOrchBeforeGrow <- OpexRailGrowTick;
OpexRailGrowTick = OpexOrchGrow;

function OpexOrchLong(owner)
{
  local result = OpexOrchMeasure("orch.long", OpexOrchBeforeLong, owner);
  return result;
}

OpexOrchBeforeLong <- OpexRailLongStep;
OpexRailLongStep = OpexOrchLong;

function OpexOrchLoop(owner)
{
  local result = OpexOrchMeasure("orch.loop", OpexOrchBeforeLoop, owner);
  return result;
}

OpexOrchBeforeLoop <- OpexRailLoopStep;
OpexRailLoopStep = OpexOrchLoop;

function OpexOrchRegen(owner)
{
  local result = OpexOrchMeasure("orch.regen", OpexOrchBeforeRegen, owner);
  return result;
}

OpexOrchBeforeRegen <- OpexAsyncRegenStep;
OpexAsyncRegenStep = OpexOrchRegen;

function OpexOrchScan(owner)
{
  local result = OpexOrchMeasure("orch.scale_scan", OpexOrchBeforeScan, owner);
  return result;
}

if ("OpexScaleScanStep" in this) {
  OpexOrchBeforeScan <- OpexScaleScanStep;
  OpexScaleScanStep = OpexOrchScan;
}

function OpexOrchRail(owner)
{
  local result = OpexOrchMeasure("orch.scale_rail", OpexOrchBeforeRail, owner);
  return result;
}

if ("OpexScaleRailStep" in this) {
  OpexOrchBeforeRail <- OpexScaleRailStep;
  OpexScaleRailStep = OpexOrchRail;
}

function OpexOrchShuttle(owner)
{
  local result = OpexOrchMeasure("orch.shuttle", OpexOrchBeforeShuttle, owner);
  return result;
}

if ("OpexAirTownShuttleStep" in this) {
  OpexOrchBeforeShuttle <- OpexAirTownShuttleStep;
  OpexAirTownShuttleStep = OpexOrchShuttle;
}

OpexOrchBeforeObserve <- OpexCityFeederObserve;
OpexCityFeederObserve = OpexOrchObserve;
OpexOrchBeforeWorker <- OpexTraceWorkerStep;
OpexTraceWorkerStep = OpexOrchWorker;
OpexOrchBeforeReactive <- OpexTraceDispatchReactive;
OpexTraceDispatchReactive = OpexOrchReactive;
OpexAI._beforeOrchLoco <- OpexAI._locoReplaceReactiveStep;
OpexAI._locoReplaceReactiveStep <- OpexOrchLoco;
OpexAI._beforeOrchExpansion <- OpexAI._continueRailExpansion;
OpexAI._continueRailExpansion <- OpexOrchExpansion;
OpexAI._beforeOrchQueue <- OpexAI._runBackgroundQueue;
OpexAI._runBackgroundQueue <- OpexOrchQueue;
OpexAI._beforeOrchTick <- OpexAI._runOrchestratorTick;
OpexAI._runOrchestratorTick <- OpexOrchTick;
