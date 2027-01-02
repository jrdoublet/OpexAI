// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded before instantiation, only for the selected passes. Leave recovery,
// caches and in-flight work to the existing reconciliation of the live lines.
// Save can run between append(line) and the increment of _nextLineId.
// Keep both lines when the number was reused.
function OpexFeederCompareIds(a, b)
{
  return a.lineId == b.lineId ? 0 : (a.lineId < b.lineId ? -1 : 1);
}

// Sort integers natively on networks with unique line numbers.
function OpexOrderedFeederLines(lines)
{
  local ids = [];
  local byId = {};
  foreach (line in lines) {
    if (!line || !("lineId" in line)) continue;
    ids.append(line.lineId);
    byId.rawset(line.lineId, line);
  }
  if (ids.len() != byId.len()) {
    local ordered = [];
    foreach (line in lines) if (line && ("lineId" in line)) ordered.append(line);
    ordered.sort(OpexFeederCompareIds);
    return ordered;
  }
  ids.sort();
  foreach (i, id in ids) ids[i] = byId[id];
  return ids;
}

// Check after reconciliation, never in Load.
// Normal publication appends increasing ids, so an ordered network
// needs no further checks. Never reorder the lines used by other tasks.
function OpexFeederNeedsOrder(lines, state)
{
  if (state.reordered) return true;
  local last = -1;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (!line || !("lineId" in line)) continue;
    if (line.lineId < last) { state.reordered = true; return true; }
    last = line.lineId;
  }
  delete state.reordered;
  return false;
}

function OpexSaveFeederTurns()
{
  local data = this._saveBeforeFeederTurns();
  local saved = {};
  if (FEEDER_ROUND_ROBIN & 1) {
    local st = OPEX_CITY_FEEDER_CENTRE;
    // Only a completed pass without backlog closes a month. A save in
    // a command resumes from the cursor and lets recovery run first.
    saved.nextId <- st.nextId;
    saved.nextB <- st.nextB;
    saved.fleetMonth <- st.fleetMonth;
    saved.closedMonth <- !st.spending && !st.backlog ? st.month : -1;
  }
  if (FEEDER_ROUND_ROBIN & 2) {
    saved.reviewMonth <- OPEX_FEEDER_REVIEW.month;
    saved.after <- OPEX_FEEDER_REVIEW.after;
  }
  data.feederTurns <- saved;
  return data;
}

function OpexLoadFeederTurns(version, data)
{
  this._loadBeforeFeederTurns(version, data);
  if (FEEDER_ROUND_ROBIN & 1) OPEX_CITY_FEEDER_CENTRE.reordered <- false;
  if (FEEDER_ROUND_ROBIN & 2) OPEX_FEEDER_REVIEW.reordered <- false;
  if (typeof data != "table" || !("feederTurns" in data) || typeof data.feederTurns != "table") return;
  local saved = data.feederTurns;
  if (FEEDER_ROUND_ROBIN & 1) {
    local st = OPEX_CITY_FEEDER_CENTRE;
    if (("nextId" in saved) && typeof saved.nextId == "integer" && saved.nextId >= 0
        && ("nextB" in saved) && typeof saved.nextB == "bool") {
      st.nextId = saved.nextId;
      st.nextB = saved.nextB;
    }
    if (("fleetMonth" in saved) && typeof saved.fleetMonth == "integer")
      st.fleetMonth = saved.fleetMonth;
    if (("closedMonth" in saved) && typeof saved.closedMonth == "integer")
      st.month = saved.closedMonth;
  }
  if (FEEDER_ROUND_ROBIN & 2) {
    if (("reviewMonth" in saved) && typeof saved.reviewMonth == "integer")
      OPEX_FEEDER_REVIEW.month = saved.reviewMonth;
    if (("after" in saved) && typeof saved.after == "integer" && saved.after >= 0)
      OPEX_FEEDER_REVIEW.after = saved.after;
  }
}

OpexAI._saveBeforeFeederTurns <- OpexAI.Save;
OpexAI._loadBeforeFeederTurns <- OpexAI.Load;
OpexAI.Save <- OpexSaveFeederTurns;
OpexAI.Load <- OpexLoadFeederTurns;
