// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_pax_big_map, bit 32. Loaded after the optional town_feeder_wait.
// The bounding box includes existing stops, including those added by feeders.
function OpexRailStopsExtend(box, x, y)
{
  if (x < box.x0) box.x0 = x;
  if (x > box.x1) box.x1 = x;
  if (y < box.y0) box.y0 = y;
  if (y > box.y1) box.y1 = y;
}

function OpexRailStopsRect(x0, y0, x1, y1)
{
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(max(0, x0), max(0, y0)),
      AIMap.GetTileIndex(min(x1, AIMap.GetMapSizeX() - 1), min(y1, AIMap.GetMapSizeY() - 1)));
  return tiles;
}

// Same lazy greedy order as OpexAirJoinedAllSelect. Each productive tile
// counts once. The second key is strictly smaller than one productive tile.
function OpexRailStopsQueue(win, town, cargo, radius, scale)
{
  local tiles = OpexRailStopsRect(win.ax0, win.ay0, win.ax1, win.ay1);
  tiles.Valuate(AIRoad.IsRoadTile);
  tiles.KeepValue(1);
  tiles.Valuate(AIRoad.IsRoadStationTile);
  tiles.KeepValue(0);
  tiles.Valuate(AIRoad.IsRoadDepotTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.IsStationTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.GetClosestTown);
  tiles.KeepValue(town);
  tiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, radius);
  tiles.KeepAboveValue(0);
  local centre = AITown.GetLocation(town);
  local queue = AIList();
  queue.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  foreach (tile, raw in tiles)
    queue.AddItem(tile, raw * scale + (scale - 1 - AIMap.DistanceManhattan(tile, centre)));
  return queue;
}

function OpexRailStopsQuote(tile, station, dirs)
{
  foreach (dir in dirs) {
    local front = tile + dir;
    if (!AIMap.IsValidTile(front) || !AIRoad.IsRoadTile(front)
        || !AIRoad.AreRoadTilesConnected(tile, front)) continue;
    local shield = AIAccounting();
    local test = AITestMode();
    local ok = AIRoad.BuildDriveThroughRoadStation(tile, front, AIRoad.ROADVEHTYPE_BUS, station);
    test = null;
    local cost = shield.GetCosts();
    shield = null;
    if (ok && cost >= 0) return { front = front, cost = cost };
  }
  return null;
}

// At either visit, the first year must pay for each extra stop.
function OpexRailStopsSelect(station, town, cargo, review)
{
  if (!AIStation.IsValidStation(station) || !AITown.IsValidTown(town)
      || !OpexLevelAllows("drive_through_road_stops")
      || !AIGameSettings.GetValue("station.distant_join_stations")) return 0;
  local box = OpexRailStationTileBox(station);
  if (box == null) return 0;
  foreach (tile, ignored in AITileList_StationType(station, AIStation.STATION_ANY))
    OpexRailStopsExtend(box, AIMap.GetTileX(tile), AIMap.GetTileY(tile));
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (box.x1 - box.x0 >= spread || box.y1 - box.y0 >= spread) return 0;
  local win = OpexRailStationSpreadWindow(box, spread, 1, true);
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  if (radius < 0) return 0;
  local scale = AIMap.GetMapSizeX() + AIMap.GetMapSizeY();
  local queue = OpexRailStopsQueue(win, town, cargo, radius, scale);
  if (queue.IsEmpty()) return 0;
  local free = OpexRailStopsRect(win.ax0 - radius, win.ay0 - radius, win.ax1 + radius, win.ay1 + radius);
  free.RemoveList(AITileList_StationCoverage(station));
  // script_tile.cpp ignores even radius zero under unmodified catchment.
  // Count house tiles there, never every road tile near a house.
  if (AIGameSettings.GetValue("station.modified_catchment")) {
    free.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  } else {
    free.Valuate(AITile.IsHouseTile);
  }
  free.KeepAboveValue(0);
  free.Valuate(AITile.GetClosestTown);
  free.KeepValue(town);
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
                AIMap.GetTileIndex(-1, 0), AIMap.GetTileIndex(0, -1)];
  local built = 0;
  while (!queue.IsEmpty() && !free.IsEmpty()) {
    local tile = queue.Begin();
    local key = queue.GetValue(tile);
    queue.RemoveItem(tile);
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    if (!OpexRailAnchorInSpreadWindow(win, x, y)) continue;
    local extra = OpexRailStopsRect(x - radius, y - radius, x + radius, y + radius);
    extra.KeepList(free);
    local count = extra.Count();
    if (count == 0) continue;
    local exact = count * scale + key % scale;
    if (!queue.IsEmpty() && exact < queue.GetValue(queue.Begin())) {
      queue.AddItem(tile, exact);
      continue;
    }
    if (OpexRailPassengerSiteRefuses(town)) break;
    local quote = OpexRailStopsQuote(tile, station, dirs);
    if (quote == null || quote.cost > AICompany.GetBankBalance(AICompany.COMPANY_SELF)) continue;
    local offered = count * review.perHouse;
    local added = offered < review.seats ? offered : review.seats;
    local annual = added * review.fare;
    if (annual <= quote.cost) continue;
    if (OpexRailPassengerSiteRefuses(town)) break;
    if (!AIRoad.BuildDriveThroughRoadStation(tile, quote.front, AIRoad.ROADVEHTYPE_BUS, station)) continue;
    OpexAirInvalidateSiteValidity();
    built++;
    if (DECISION_LOG) OpexDecide("RAIL_PAX_STOP", "station=" + station + " town=" + town
        + " tile=" + tile + " extra=" + count + " quote=" + quote.cost
        + " review=" + (review.opening ? 0 : 1) + " annual=" + annual.tointeger());
    review.seats -= added;
    if (!review.opening || review.seats <= 0) break;
    free.RemoveList(extra);
    OpexRailStopsExtend(box, x, y);
    win = OpexRailStationSpreadWindow(box, spread, 1, true);
  }
  return built;
}

// The two deferred calls run inside _recordRailAttempt. Never persist
// the candidate or use the frequency of a future multi-train fleet.
RAIL_STOPS_OPENING <- null;
function OpexRecordRailAttemptStops(c, result, posPacked, year, railPlan = null)
{
  ::RAIL_STOPS_OPENING = c;
  local built = null;
  try {
    built = this._recordRailAttemptBeforeStops(c, result, posPacked, year, railPlan);
  } catch (err) {
    ::RAIL_STOPS_OPENING = null;
    throw err;
  }
  ::RAIL_STOPS_OPENING = null;
  return built;
}
OpexAI._recordRailAttemptBeforeStops <- OpexAI._recordRailAttempt;
OpexAI._recordRailAttempt <- OpexRecordRailAttemptStops;

OpexPlaceJoinedStopsBeforeWithinSpread <- OpexPlaceJoinedStops;
function OpexPlaceJoinedStopsWithinSpread(platform, station, town, cargo, limit)
{
  local built = OpexPlaceJoinedStopsBeforeWithinSpread(platform, station, town, cargo, limit);
  local c = RAIL_STOPS_OPENING;
  if (!MODE_RAIL || CANDIDATE_SLICES_MODE <= 0 || c == null || c.kind != "pax"
      || limit <= 0 || platform == null || !AITown.IsValidTown(town)
      || c.trains <= 0 || c.headwayDays <= 0 || c.stationRating <= 0) return built;
  if (!AIStation.IsValidStation(station)) station = AIStation.GetStationID(platform.anchor);
  if (!AIStation.IsValidStation(station)) return built;
  local houses = AITown.GetHouseCount(town);
  local production = AITown.GetLastMonthProduction(town, cargo);
  if (houses <= 0 || production <= 0) return built;
  local covered = AITileList_StationCoverage(station);
  covered.Valuate(AITile.IsHouseTile);
  covered.KeepValue(1);
  covered.Valuate(AITile.GetClosestTown);
  covered.KeepValue(town);
  local perHouse = production * 12.0 * c.stationRating / (100 * houses);
  local seats = c.perTrain * 365.0 / (c.headwayDays * c.trains) - covered.Count() * perHouse;
  if (seats <= 0) return built;
  local fare = OpexCargoIncomeUnit(cargo, c.distance, OpexCeilDiv(c.oneWayDays, 1));
  if (fare <= 0) return built;
  return built + OpexRailStopsSelect(station, town, cargo,
      { opening = true, perHouse = perHouse, seats = seats, fare = fare });
}
::OpexPlaceJoinedStops = OpexPlaceJoinedStopsWithinSpread;

// Last month's town production per house, weighted by this end's measured
// rating, capped by the observed empty seats at the predicted headway.
function OpexRailStopsReview(best)
{
  local line = best.line;
  local station = best.station;
  local town = AITile.GetClosestTown(best.origin);
  if (!AITown.IsValidTown(town) || !AIStation.IsValidStation(station)
      || !AIStation.HasCargoRating(station, line.cargo)) return;
  local houses = AITown.GetHouseCount(town);
  local production = AITown.GetLastMonthProduction(town, line.cargo);
  local rating = AIStation.GetCargoRating(station, line.cargo);
  if (houses <= 0 || production <= 0 || rating <= 0) return;
  local fare = OpexCargoIncomeUnit(line.cargo, line.distance, OpexCeilDiv(line.predOneWayDays, 1));
  if (fare <= 0) return;
  OpexRailStopsSelect(station, town, line.cargo, {
      opening = false, perHouse = production * 12.0 * rating / (100 * houses),
      seats = best.room * 365.0 / line.headwayDays, fare = fare });
}

// Share the town sampler's month and counts. Its ordinary pass skips these
// records by townWaitMonth, including after reload. Mail-only room counts
// for the feeder but cannot trigger a passenger stop. No second fleet read.
function OpexRailStopsSample(owner, month, shared)
{
  local best = null;
  local catalog = owner._catalog;
  foreach (line in owner._lines) {
    if (line == null || !("mode" in line) || line.mode != "rail" || !("kind" in line) || line.kind != "pax"
        || !("cargo" in line) || line.cargo != catalog.paxCargo || !("vehicles" in line) || line.vehicles == null
        || (("scrapping" in line) && line.scrapping)
        || (("railStopsReview" in line) && line.railStopsReview == month)
        || (shared && (!OpexTownWaitLive(line) || (("townWaitMonth" in line) && line.townWaitMonth == month)))) continue;
    local seen = 0;
    local waiting = 0;
    local last = ("railStopsReview" in line) ? line.railStopsReview : -1;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      seen++;
      if (AIVehicle.GetState(v) != AIVehicle.VS_AT_STATION) continue;
      local cap = AIVehicle.GetCapacity(v, catalog.paxCargo);
      local load = cap > 0 ? AIVehicle.GetCargoLoad(v, catalog.paxCargo) : -1;
      if (load < 0 || load >= cap) {
        if (shared && OpexTownWaitRoom(v, catalog.mailCargo)) waiting++;
        continue;
      }
      waiting++;
      if ((best != null && best.last <= last) || !("headwayDays" in line) || line.headwayDays <= 0
          || !("predOneWayDays" in line) || line.predOneWayDays <= 0 || !("distance" in line)
          || !("originA" in line) || !("originB" in line)) continue;
      local station = AIStation.GetStationID(AIVehicle.GetLocation(v));
      if (!AIStation.IsValidStation(station)) continue;
      local first = station == AIStation.GetStationID(line.stationA);
      if (!first && station != AIStation.GetStationID(line.stationB)) continue;
      best = { line = line, station = station, origin = first ? line.originA : line.originB,
               room = cap - load, last = last };
    }
    if (shared) {
      line.townWaitMonth <- month;
      line.townSeen <- seen + (("townSeen" in line) ? line.townSeen : 0);
      line.townWaiting <- waiting + (("townWaiting" in line) ? line.townWaiting : 0);
      OpexSaveProjectionDrop(owner, line);
    }
  }
  if (best != null) {
    best.line.railStopsReview <- month;
    OpexSaveProjectionDrop(owner, best.line);
    OpexRailStopsReview(best);
  }
}

RAIL_STOPS_MONTH <- -1;
OpexCityFeederTryBeforeStops <- OpexCityFeederTry;
function OpexCityFeederTryStops(owner, year)
{
  if (MODE_RAIL && CANDIDATE_SLICES_MODE > 0 && owner != null && owner._catalog != null && owner._lines != null
      && OpexLevelAllows("drive_through_road_stops")) {
    local date = AIDate.GetCurrentDate();
    local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
    if (month != RAIL_STOPS_MONTH) {
      ::RAIL_STOPS_MONTH = month;
      OpexRailStopsSample(owner, month, TOWN_FEEDER_WAIT && OpexCityFeederEnabled());
      year = AIDate.GetYear(AIDate.GetCurrentDate());
    }
  }
  local result = OpexCityFeederTryBeforeStops(owner, year);
  return result;
}
::OpexCityFeederTry = OpexCityFeederTryStops;
