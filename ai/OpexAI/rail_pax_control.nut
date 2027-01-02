// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Service in Y: the first complete comparison is Y+1 vs Y-1, read in Y+2.
// Close only if the loss survives dropping any one observed line.
function OpexPaxControlSample(owner, now, year)
{
  local since = now - AIDate.GetDate(year - 1, 1, 1);
  local singles = {};
  local pairs = {};
  foreach (l in owner._lines) {
    if (l == null || !("mode" in l) || l.mode != "rail" || !("kind" in l)
        || l.kind != "pax" || !("lineId" in l)) continue;
    local live = OpexRailLoopLiveVehicles(l);
    if (live.len() < 1 || live.len() > 2 || AIVehicle.GetAge(live[0]) < since) continue;
    local p = AIVehicle.GetProfitLastYear(live[0]);
    if (live.len() == 1) singles[l.lineId] <- [live[0], p];
    else if (AIVehicle.GetAge(live[1]) >= since)
      pairs[l.lineId] <- [live[0], live[1], p + AIVehicle.GetProfitLastYear(live[1])];
  }
  return { singles = singles, pairs = pairs };
}

function OpexPaxControlServed(owner, state, line)
{
  local now = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(now);
  if (!("years" in state)) {
    state.years <- {};
    state.checked <- year;
    state.open <- 1;
  }
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() != 2) return;
  // The clone is new. Only the original train can supply the baseline.
  local first = AIVehicle.GetAge(live[0]) >= AIVehicle.GetAge(live[1]) ? 0 : 1;
  local v = live[first];
  foreach (y, c in state.years) {
    if (line.lineId in c.singles) delete c.singles[line.lineId];
  }
  if (AIVehicle.GetAge(v) < now - AIDate.GetDate(year - 1, 1, 1)) return;
  if (!(year in state.years)) {
    local sample = OpexPaxControlSample(owner, now, year);
    state.years[year] <- { singles = sample.singles, served = {} };
  }
  state.years[year].served.rawset(line.lineId, [v, live[1 - first], AIVehicle.GetProfitLastYear(v)]);
}

function OpexPaxControlOpen(owner, state)
{
  if (!("years" in state)) return true;
  local now = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(now);
  if (state.checked == year) return state.open == 1;
  local sample = null;
  local total = 0.0;
  local count = 0;
  state.open = 1;
  local pending = {};
  foreach (y, c in state.years) {
    if (year < y + 2) pending.rawset(y, c);
    if (year != y + 2) continue;
    local weakest = null;
    local strongest = null;
    if (sample == null) sample = OpexPaxControlSample(owner, now, year);
    local served = 0;
    local gain = 0;
    foreach (id, before in c.served) {
      if (!(id in sample.pairs)) continue;
      local after = sample.pairs[id];
      if (!((before[0] == after[0] && before[1] == after[1])
          || (before[0] == after[1] && before[1] == after[0]))) continue;
      local delta = after[2] - before[2];
      if (weakest == null || delta < weakest) weakest = delta;
      gain += delta;
      served++;
    }
    local controls = 0;
    local trend = 0;
    foreach (id, before in c.singles) {
      if (!(id in sample.singles) || sample.singles[id][0] != before[0]) continue;
      local delta = sample.singles[id][1] - before[1];
      if (strongest == null || delta > strongest) strongest = delta;
      trend += delta;
      controls++;
    }
    // Compare over exactly the same years. Weight each served line once.
    if (served && controls) {
      total += (gain * controls - trend * served).tofloat() / controls;
      count = served;
      // Worst cases for a loss: omit the smallest gain or the largest
      // control increase. Empty comparisons give equality and stay open.
      if ((gain - weakest) * controls < trend * (served - 1)
          && gain * (controls - 1) < (trend - strongest) * served) state.open = 0;
    }
    if (DECISION_LOG && !FAIR_PLAY_COURTESY)
      OpexPaxServeLog("action=control tick=" + AIController.GetTick() + " cohort=" + y
        + " year=" + (year - 1) + " served=" + served + " gain=" + gain
        + " controls=" + controls + " trend=" + trend);
  }
  state.years = pending;
  state.checked = year;
  if (sample != null && DECISION_LOG && !FAIR_PLAY_COURTESY)
    OpexPaxServeLog("action=control_result tick=" + AIController.GetTick() + " year=" + (year - 1)
      + " count=" + count + " net=" + total + " open=" + state.open);
  return state.open == 1;
}
