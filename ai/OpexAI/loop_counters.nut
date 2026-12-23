// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
OpexLoopSnapshotMonth <- -1;
// Loaded only for LOOP_OPS. All calls are ordinary Squirrel frames.
// Detail rows overlap the enclosing task and orchestrator.
// Mirror OpexSign so refused requests do not count as commands.
function OpexLoopSign(anchor, name)
{
  if (!DEBUG_SIGNS) return;
  if (!OpexSignAllowed("debug_signs")) return;
  if (OpexBenchSignsOnly() && !OpexBenchSignRead(name)) return;
  if (name != null && name.len() > 31) name = name.slice(0, 31);
  OpexLoopProfAddRaw("sign", 0, 0);
  AISign.BuildSign(anchor, name);
}

function OpexLoopReportLines(year)
{
  local mark = OpexLoopBegin();
  local result = this._loopReportLines(year);
  OpexLoopProfAdd("report_lines", mark);
  return result;
}

function OpexLoopDispatch(task, year, dispatch)
{
  local annual = task.name == "report" && this._lastReportYear != year;
  local mark = OpexLoopBegin();
  local ran = this._loopGuard(task, year, dispatch);
  local ops = OpexOpsMeasureEnd(mark);
  local ticks = AIController.GetTick() - mark.tick;
  OpexLoopProfAddRaw("task." + task.name, ops, ticks, mark);
  if (annual) OpexLoopProfAddRaw("annual", ops, ticks, mark);
  return ran;
}

function OpexLoopFeeder(owner, year)
{
  local mark = OpexLoopBegin();
  local result = OpexLoopBaseFeeder(owner, year);
  OpexLoopProfAdd("feeder", mark);
  return result;
}

function OpexLoopSlice(owner)
{
  local mark = OpexLoopBegin();
  local result = OpexLoopBaseSlice(owner);
  OpexLoopProfAdd("po01c", mark);
  return result;
}

function OpexLoopRail(year, project, rank, builtCount, passDiscards, anchor, yy)
{
  local mark = OpexLoopBegin();
  local result = this._loopRail(year, project, rank, builtCount, passDiscards, anchor, yy);
  OpexLoopProfAdd("rail_attempt", mark);
  return result;
}

function OpexLoopSearch()
{
  local mark = OpexLoopBegin();
  local result = this._loopSearch();
  OpexLoopProfAdd("rail_search", mark);
  return result;
}

OpexLoopBaseFeeder <- OpexCityFeederCentrePass;
OpexCityFeederCentrePass = OpexLoopFeeder;
OpexLoopBaseSlice <- OpexAsyncRegenStep;
OpexAsyncRegenStep = OpexLoopSlice;
OpexAI._loopGuard <- OpexAI._dispatchTaskGuarded;
OpexAI._dispatchTaskGuarded <- OpexLoopDispatch;
OpexAI._loopRail <- OpexAI._tryBuildRailProject;
OpexAI._tryBuildRailProject <- OpexLoopRail;
OpexAI._loopSearch <- OpexAI._continueRailSearch;
OpexAI._continueRailSearch <- OpexLoopSearch;
OpexSign = OpexLoopSign;
OpexAI._loopReportLines <- OpexAI._opcodeReportLines;
OpexAI._opcodeReportLines <- OpexLoopReportLines;
