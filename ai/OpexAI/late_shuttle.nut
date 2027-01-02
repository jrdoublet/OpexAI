// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// late_game_lean bit 8.
// Monthly non-logging path. Reject roads and finished lines before
// validating the aircraft fields. Keep even non-running known aircraft,
// but discard removed vehicles and identities reused by another line.
function OpexLateShuttleSurvey(owner, now, year)
{
  if (DECISION_LOG) return OpexBeforeLateShuttleSurvey(owner, now, year);
  local st = OPEX_AIR_TOWN_SHUTTLE;
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  if (st.year != year) {
    st.before = st.year == year - SHUTTLE_PREVIOUS_YEAR_AGE ? st.ends : {};
    st.ends = {};
    st.year = year;
  }
  local known = st.seen;
  local seen = {};
  st.seen = seen;
  local due = false;
  local vehicles = AIVehicle;
  local orders = AIOrder;
  foreach (line in owner._lines) {
    if (line == null || !("mode" in line) || line.mode != "air") continue;
    if (!OpexAirTownShuttleDue(line) && !(OPEX_AIRPORT_SHUTTLE_ACCESS
        && OpexAirportShuttleRetryDue(line, AIDate.GetCurrentDate()))) continue;
    if (!OpexAirTownShuttleAirLine(line)) continue;
    due = true;
    foreach (v in line.vehicles) {
      if (!vehicles.IsValidVehicle(v)) continue;
      if (v in known) {
        local leg = known[v];
        if (leg.id == line.lineId) seen.rawset(v, leg);
      }
      if (vehicles.GetState(v) != vehicles.VS_RUNNING) continue;
      if (orders.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoStationLeg(v))) continue;
      if (orders.IsCurrentOrderPartOfOrderList(v)) OpexAirTownShuttleDeparture(line, v, cargos);
    }
  }
  st.todo = due ? null : [];
  st.shut = {};
}

// Gate and recovery can separate the list from the survey. Read the
// current lines. Candidate checks the exact retry date per refused cargo.
function OpexLateShuttleList(owner)
{
  if (DECISION_LOG) return OpexBeforeLateShuttleList(owner);
  local todo = [];
  OPEX_AIR_TOWN_SHUTTLE.todo = todo;
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  foreach (line in owner._lines) {
    if (line == null || !("mode" in line) || line.mode != "air") continue;
    local a = !("cityCentrePaxA" in line) || !("cityCentreMailA" in line);
    local b = !("cityCentrePaxB" in line) || !("cityCentreMailB" in line);
    if (OPEX_AIRPORT_SHUTTLE_ACCESS) {
      if (!a) a = line.cityCentrePaxA < 0 || line.cityCentreMailA < 0;
      if (!b) b = line.cityCentrePaxB < 0 || line.cityCentreMailB < 0;
    }
    if ((!a && !b) || !OpexAirTownShuttleAirLine(line)) continue;
    if (a) {
      local first = OpexAirTownShuttleCandidate(owner, line, false, cargos);
      if (first != null) todo.append(first);
    }
    if (b) {
      local second = OpexAirTownShuttleCandidate(owner, line, true, cargos);
      if (second != null) todo.append(second);
    }
  }
  todo.sort(OpexAirTownShuttleOrder);
}

// Do not displace optional overrides or their bound environments.
if (!("OpexShuttleSurveyBeforeStatues" in this)) {
  ::OpexBeforeLateShuttleSurvey <- OpexAirTownShuttleSurvey;
  ::OpexAirTownShuttleSurvey = OpexLateShuttleSurvey;
}
if (!("OpexShuttleListBeforeFlight" in this)) {
  ::OpexBeforeLateShuttleList <- OpexAirTownShuttleList;
  ::OpexAirTownShuttleList = OpexLateShuttleList;
}
