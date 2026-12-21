// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Legacy AIRPORT-RAIL-FEEDER helpers, loaded by task_road.nut.
 * The former admission, reachability and build entry points are no longer here.
 * This module retains the platform validator and order cleanup; the latter is
 * used by OpexAirportRailFeederRecover for old recovery records.
 * These remaining helpers do not open a new railway feeder. */

const OPEX_AIRPORT_RAIL_FEEDER_MAX_EXPANSIONS = 512;
const OPEX_AIRPORT_RAIL_FEEDER_MAX_PLATFORM_TILES = 24;
const OPEX_AIRPORT_RAIL_FEEDER_MIN_CASH = 150000;

/* Platform existence/ownership and exact StationID are checked against the
 * game, never inferred from an anchor, nearby tile or plan.stationId. */
function OpexAirportRailFeederPlatform(tile, stationId, maxTiles)
{
  if (tile == null || !AIMap.IsValidTile(tile)
      || !AIStation.IsValidStation(stationId)
      || !AIRail.IsRailStationTile(tile)
      || AIStation.GetStationID(tile) != stationId
      || !AICompany.IsMine(AITile.GetOwner(tile))) return false;
  local tiles = AITileList_StationType(stationId, AIStation.STATION_TRAIN);
  return tiles.Count() > 0 && tiles.Count() <= maxTiles && tiles.HasItem(tile);
}

/* Roll back ONLY our new orders on the previously orderless, idle train.
 * No rail, station, airport, depot or train is ever sold or removed. */
function OpexAirportRailFeederClearOrders(train)
{
  if (!AIVehicle.IsValidVehicle(train) || !AIVehicle.IsStoppedInDepot(train))
    return false;
  local count = AIOrder.GetOrderCount(train);
  if (count > 2) return false;
  while (count > 0) {
    if (!AIOrder.RemoveOrder(train, 0)) return false;
    local nextCount = AIOrder.GetOrderCount(train);
    if (nextCount >= count) return false;
    count = nextCount;
  }
  return true;
}
