// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Only loaded with the explicit compact loop diagnostic.
function OpexBenchSignsOnlyReduced()
{
  return true;
}

function OpexDispatchTaskGuardedTimed(task, year, dispatch)
{
  local annual = task.name == "report" && this._lastReportYear != year;
  local mark = OpexLoopBegin();
  local trace = task.name == "projects";
  if (trace) {
    mark.first <- this._nextLineId;
    OpexDiagLog("LOOP_PROJECT begin y=" + OPEX_LOOP_PROF_YEAR + " tick=" + mark.tick);
  }
  OpexLoopWait.task = true;
  local ran = this._loopGuard(task, year, dispatch);
  OpexLoopWait.task = false;
  local ops = mark.left - AIController.GetOpsTillSuspend();
  local ticks = AIController.GetTick() - mark.tick;
  ops += ticks * OPS_PER_TICK;
  OpexLoopProfAddRaw("task." + OpexTaskExternalName(task), ops, ticks, mark);
  if (annual) OpexLoopProfAddRaw("annual", ops, ticks, mark);
  if (trace) {
    OpexDiagLog("LOOP_PROJECT end y=" + OPEX_LOOP_PROF_YEAR + " tk=" + ticks + " ops=" + ops
        + " sign_n=" + (OpexLoopSignCount - mark.signs) + " opened=" + (this._nextLineId - mark.first)
        + " visible_ops=" + OpexLoopVisible(ops, ticks) + " budget=" + OpexLoopWait.budget);
  }
  return ran;
}

// Never replace a native method: a Squirrel tail call can destroy the
// caller's local AITestMode before the command. Observe only span edges.
// Remove the synthetic full ticks charged by OpexOpsMeasureEnd. A refill
// hides work, so the positive drop is only a lower bound across ticks.
function OpexLoopVisible(ops, ticks)
{
  local drop = ops - ticks * OPS_PER_TICK;
  return drop > 0 ? drop : 0;
}

// Keep the original aggregate and sign counters unchanged. Flush a
// companion block just before its matching annual or monthly snapshot.
function OpexLoopProfAddRawTimed(post, ops, ticks, mark = null)
{
  OpexLoopProfAddRawBeforeTimed(post, ops, ticks, mark);
  local state = OpexLoopWait;
  if (post == "turn") state.head = true;
  if (post == "events") state.head = false;
  if (mark == null) return;
  local rows = state.rows;
  if (!(post in rows)) rows.rawset(post, { visible = 0 });
  local visible = OpexLoopVisible(ops, ticks);
  rows[post].visible += visible;
  if ((post == "rail_search" && !state.task) || (post == "po01c" && state.head)) {
    local key = post == "rail_search" ? "rail_free" : "po01c_head";
    if (!(key in rows)) rows.rawset(key, { tk = 0, n = 0, signs = 0, visible = 0 });
    local item = rows[key];
    item.tk += ticks;
    item.n++;
    item.signs += OpexLoopSignCount - mark.signs;
    item.visible += visible;
  }
}

function OpexLoopProfFlushAnnualTimed()
{
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  local state = OpexLoopWait;
  local last = OPEX_LOOP_PROF_YEAR;
  if (last >= 0 && (year != last || month != OpexLoopSnapshotMonth)) {
    local rows = state.rows;
    OpexDiagLog("LOOP_WAIT y=" + last + " post=whole budget=" + state.budget);
    foreach (post, e in rows) {
      OpexDiagLog("LOOP_WAIT y=" + last + " post=" + post
          + " budget=" + state.budget + " visible_ops=" + e.visible
          + (("tk" in e) ? " n=" + e.n + " tk=" + e.tk + " sign_n=" + e.signs : ""));
    }
  }
  if (year != last) {
    state.rows = {};
  }
  OpexLoopProfFlushAnnualBeforeTimed();
}

OpexBenchSignsOnly = OpexBenchSignsOnlyReduced;
OpexAI._dispatchTaskGuarded <- OpexDispatchTaskGuardedTimed;
OpexLoopProfAddRawBeforeTimed <- OpexLoopProfAddRaw;
OpexLoopProfAddRaw = OpexLoopProfAddRawTimed;
OpexLoopProfFlushAnnualBeforeTimed <- OpexLoopProfFlushIfNewYear;
OpexLoopProfFlushIfNewYear = OpexLoopProfFlushAnnualTimed;
OpexLoopWait <- { rows = {}, head = false, task = false, budget = 0 };
local key = "script.script_max_opcode_till_suspend";
if (AIGameSettings.IsValid(key)) OpexLoopWait.budget = AIGameSettings.GetValue(key);
