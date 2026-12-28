// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep the prefix through SetCurrentRoadType identical to OpexCityFeederValidate.
function OpexCentreSlotPrefix(catalog, lines, plan)
{
  local out = { ok = false, reason = "CITY_PLAN", parentLine = -1,
      sourceStation = -1, hubStation = -1, engine = null };
  if (!OpexCityFeederEnabled() || !(plan.cargo in catalog.roadEngineByCargo))
    return out;
  local engine = catalog.roadEngineByCargo[plan.cargo];
  if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)
      || AIEngine.GetVehicleType(engine.id) != AIVehicle.VT_ROAD
      || !AIEngine.CanRunOnRoad(engine.id, catalog.roadType)
      || !AIEngine.HasPowerOnRoad(engine.id, catalog.roadType)) return out;
  foreach (tile in [plan.airportTile, plan.sourceStop, plan.hubStop, plan.depot])
    if (!AIMap.IsValidTile(tile) || !AICompany.IsMine(AITile.GetOwner(tile))) return out;
  if (!AIRoad.IsRoadStationTile(plan.sourceStop) || !AIRoad.IsRoadStationTile(plan.hubStop)
      || !AIRoad.IsRoadDepotTile(plan.depot)) return out;
  if (!OpexLevelAllows("drive_through_road_stops")
      && (AIRoad.IsDriveThroughRoadStationTile(plan.sourceStop)
          || AIRoad.IsDriveThroughRoadStationTile(plan.hubStop))) return out;
  local src = AIStation.GetStationID(plan.sourceStop);
  local hub = AIStation.GetStationID(plan.airportTile);
  if (!AIStation.IsValidStation(src) || !AIStation.IsValidStation(hub)
      || src == hub || AIStation.GetStationID(plan.hubStop) != hub) return out;
  local type = OpexCityFeederStationType(plan.cargo);
  if (!AITileList_StationType(src, type).HasItem(plan.sourceStop)
      || !AITileList_StationType(hub, type).HasItem(plan.hubStop)) return out;
  AIRoad.SetCurrentRoadType(catalog.roadType);
}

::OpexAirportFeederBuildBeforeSlot <- OpexAirportFeederBuild;
function OpexAirportFeederBuildSlotFirst(catalog, lines, plan, classifyTown = null,
    optIn = false, maxSpend = 0, cashReserve = -1)
{
  // Spend has set loan and offers. Do not move this before the recovery ticket.
  if (plan != null && ("centre" in plan) && plan.centre && ("existingFeederId" in plan)
      && ("cityFeeder" in plan) && plan.cityFeeder && optIn && maxSpend == 0 && cashReserve == -1
      && OpexCityFeederEnabled() && !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) {
    OpexCentreSlotPrefix(catalog, lines, plan);
    return { ok = false, reason = "NO_SLOT", vehicle = null, sourceStation = -1,
        hubStation = -1, parentLine = -1, actualCost = 0 };
  }
  local result = OpexAirportFeederBuildBeforeSlot(catalog, lines, plan, classifyTown,
      optIn, maxSpend, cashReserve);
  return result;
}
::OpexAirportFeederBuild = OpexAirportFeederBuildSlotFirst;

// AIVehicleList includes free wagons. GetRunningCost returns -1 for them.
const RESERVE_MONTHS_PER_QUARTER = 3;
const RESERVE_MONTHS_PER_YEAR = 12;
function OpexCityFeederCashReserveValued(engine)
{
  local annual = AIEngine.GetRunningCost(engine);
  local fleet = AIVehicleList();
  fleet.Valuate(AIVehicle.GetRunningCost);
  foreach (vehicle, cost in fleet) if (cost > 0) annual += cost;
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  local monthly = expenses < 0
      ? (-expenses + (RESERVE_MONTHS_PER_QUARTER - 1)) / RESERVE_MONTHS_PER_QUARTER : 0;
  return max(monthly, (annual + (RESERVE_MONTHS_PER_YEAR - 1)) / RESERVE_MONTHS_PER_YEAR);
}
::OpexCityFeederCashReserve = OpexCityFeederCashReserveValued;

// Same breadth-first queue, order (+x, -x, +y, -y) and limit as Indexed.
// Only the start can be on the border. Every queued neighbour is interior,
// so test just the changing axis. Keep the original API order and allow
// non-road destinations (station or depot) exactly as before.
function OpexAirportFeederRoadReachableFast(from, to, roadType, maxNodes)
{
  if (::OpexAirportFeederRoadReachable != OpexAirportFeederRoadReachableIndexed)
    return ::OpexAirportFeederRoadReachable(from, to, roadType, maxNodes);
  if (from == to || !AIMap.IsValidTile(from)) return false;
  local width = AIMap.GetMapSizeX();
  local lastColumn = width - 1;
  local eastLimit = lastColumn - 1;
  local lastRow = width * (AIMap.GetMapSizeY() - 1);
  local road = AIRoad;
  local northLimit = width + width;
  local southLimit = lastRow - width;
  if (from < width || from >= lastRow || from % width == 0 || from % width == lastColumn)
    return OpexAirportFeederRoadReachableIndexed(from, to, roadType, maxNodes);
  local queue = [from];
  local seen = {};
  seen.rawset(from, true);
  local head = 0;
  while (head < queue.len() && head < maxNodes) {
    local tile = queue[head++];
    local column = tile % width;
    local next;
    next = tile + 1;
    if (column < eastLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile - 1;
    if (column > 1 && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile + width;
    if (tile < southLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile - width;
    if (tile >= northLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
  }
  return false;
}
// bindenv keeps a weak reference; retain the scope for the life of the script.
::OPEX_FEEDER_PATHS <- { OpexAirportFeederRoadReachable = OpexAirportFeederRoadReachableFast };
::OpexCityFeederValidate = OpexCityFeederValidate.bindenv(OPEX_FEEDER_PATHS);
