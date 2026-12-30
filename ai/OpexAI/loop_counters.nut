// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
OpexLoopSnapshotMonth <- -1;
// Loaded only for LOOP_OPS. All calls are ordinary Squirrel frames.
// Detail rows overlap the enclosing task and orchestrator.
// Mirror OpexSign so refused requests do not count as commands.
function OpexSignCounted(anchor, name)
{
  if (!DEBUG_SIGNS) return;
  if (!OpexSignAllowed("debug_signs")) return;
  if (OpexBenchSignsOnly() && !OpexBenchSignRead(name)) return;
  if (name != null && name.len() > 31) name = name.slice(0, 31);
  OpexLoopProfAddRaw("sign", 0, 0);
  AISign.BuildSign(anchor, name);
}

function OpexOpcodeReportLinesCounted(year)
{
  local mark = OpexLoopBegin();
  local result = this._opcodeReportLinesBeforeCounted(year);
  OpexLoopProfAdd("report_lines", mark);
  return result;
}

function OpexDispatchTaskGuardedCounted(task, year, dispatch)
{
  local annual = task.name == "report" && this._lastReportYear != year;
  local mark = OpexLoopBegin();
  local ran = this._loopGuard(task, year, dispatch);
  local ops = OpexOpsMeasureEnd(mark);
  local ticks = AIController.GetTick() - mark.tick;
  OpexLoopProfAddRaw("task." + OpexTaskExternalName(task), ops, ticks, mark);
  if (annual) OpexLoopProfAddRaw("annual", ops, ticks, mark);
  return ran;
}

function OpexCityFeederCentrePassCounted(owner, year)
{
  local mark = OpexLoopBegin();
  local result = OpexCityFeederCentrePassBeforeCounted(owner, year);
  OpexLoopProfAdd("feeder", mark);
  return result;
}

function OpexAsyncRegenStepCounted(owner)
{
  local mark = OpexLoopBegin();
  local result = OpexAsyncRegenStepBeforeCounted(owner);
  OpexLoopProfAdd("po01c", mark);
  return result;
}

function OpexTryBuildRailProjectCounted(year, project, rank, builtCount, passDiscards, anchor, yy)
{
  local mark = OpexLoopBegin();
  local result = this._tryBuildRailProjectBeforeCounted(year, project, rank, builtCount, passDiscards, anchor, yy);
  OpexLoopProfAdd("rail_attempt", mark);
  return result;
}

function OpexContinueRailSearchCounted()
{
  local mark = OpexLoopBegin();
  local result = this._continueRailSearchBeforeCounted();
  OpexLoopProfAdd("rail_search", mark);
  return result;
}

OpexCityFeederCentrePassBeforeCounted <- OpexCityFeederCentrePass;
OpexCityFeederCentrePass = OpexCityFeederCentrePassCounted;
OpexAsyncRegenStepBeforeCounted <- OpexAsyncRegenStep;
OpexAsyncRegenStep = OpexAsyncRegenStepCounted;
OpexAI._loopGuard <- OpexAI._dispatchTaskGuarded;
OpexAI._dispatchTaskGuarded <- OpexDispatchTaskGuardedCounted;
OpexAI._tryBuildRailProjectBeforeCounted <- OpexAI._tryBuildRailProject;
OpexAI._tryBuildRailProject <- OpexTryBuildRailProjectCounted;
OpexAI._continueRailSearchBeforeCounted <- OpexAI._continueRailSearch;
OpexAI._continueRailSearch <- OpexContinueRailSearchCounted;
OpexSign = OpexSignCounted;
OpexAI._opcodeReportLinesBeforeCounted <- OpexAI._opcodeReportLines;
OpexAI._opcodeReportLines <- OpexOpcodeReportLinesCounted;
