// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep signed dates visible to renewal, idle cash and the ordinary centre pass.
function OpexAirportShuttleRetry(date, now)
{
  return date < 0 && now > CENTRE_FEEDER_RETRY_DAYS - date;
}

// Only called after OpexAirTownShuttleDue found all four dates.
function OpexAirportShuttleRetryDue(line, now)
{
  return OpexAirportShuttleRetry(line.cityCentrePaxA, now)
      || OpexAirportShuttleRetry(line.cityCentreMailA, now)
      || OpexAirportShuttleRetry(line.cityCentrePaxB, now)
      || OpexAirportShuttleRetry(line.cityCentreMailB, now);
}

function OpexShuttleStopForTrees(owner, town, cargo)
{
  local center = AITown.GetLocation(town);
  local ring = OpexCityFeederCentreRing(center, OpexCityFeederCentreWindow(center));
  local used = OpexCityFeederCentreUsed(owner._lines, town);
  local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(cargo));
  for (local tile = ring.Begin(); !ring.IsEnd(); tile = ring.Next()) {
    if (tile in used || AITile.IsStationTile(tile)
        || AITile.GetCargoAcceptance(tile, cargo, 1, 1, radius) <= CENTRE_FEEDER_REJECT_UP_TO) continue;
    foreach (front in OpexAirportFeederRoadFronts(tile, owner._catalog.roadType))
      if (AIRoad.AreRoadTilesConnected(tile, front)) {
        if (OpexStopRoadForTrees(tile, town)) return true;
        break;
      }
  }
  return false;
}

// Parent, engine, slots and opening quote have passed. Do not spend the quote on trees.
function OpexAirportShuttleReady(owner, line, hub, town, cargo, engine, memo)
{
  if (!OpexRailPassengerSiteRefuses(town)) return true;
  if ("townRefused" in memo) return false;
  // The legacy parent check accepts a crashed aircraft that still has its orders.
  if (!(AIR_TOWN_SHUTTLE & SHUTTLE_PARENT_FLEET)) {
    local live = { mode = "air", lineId = line.lineId, vehicles = [] };
    foreach (v in line.vehicles)
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED)
        live.vehicles.append(v);
    if (OpexCityFeederParentScan([live], line.lineId, hub, cargo) == null) return false;
  }
  if (AIGameSettings.GetValue("construction.road_stop_on_town_road") == 0
      && !OpexShuttleStopForTrees(owner, town, cargo)) return true;
  local quote = OpexCityFeederCentreQuote(owner._catalog, cargo, engine, true, true, true);
  local reserve = OpexCityFeederPriorityCapital(owner, false, 0.0) + OpexCityFeederCashReserve(engine) + quote;
  if (OpexAirportTownRestore(town, "shuttle", reserve)) return true;
  // No second scan for mail after the same council refused passengers.
  memo.townRefused <- true;
  return false;
}

// Only the survey needs samples from previously refused lines.
function OpexAirportShuttleSample(line)
{
  return ::OpexAirTownShuttleDue(line) || OpexAirportShuttleRetryDue(line, AIDate.GetCurrentDate());
}

function OpexAirportShuttleStatueLine(line)
{
  if (OpexAirportShuttleSample(line)) this.due = true;
  return true;
}

OPEX_AIRPORT_SHUTTLE_ACCESS = true;
if ("OpexAirTownShuttleSurvey" in this) {
  // Statues sample every flight under their own binding, except when logging.
  ::OPEX_AIRPORT_SURVEY_VIEW <- { OpexAirTownShuttleDue = OpexAirportShuttleSample,
      OpexStatueSurveyLine = OpexAirportShuttleStatueLine };
  ::OpexAirTownShuttleSurvey = OpexAirTownShuttleSurvey.bindenv(OPEX_AIRPORT_SURVEY_VIEW);
}
