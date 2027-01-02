// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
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
