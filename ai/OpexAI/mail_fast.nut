// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// mail_fast: limit the conversion to tiles the current postal share tests.
OpexMailBandBucketsBeforeFiltered <- OpexMailBandBuckets;
OpexAirStationCoverageTilesPreFiltered <- OpexAirStationCoverageTiles;
OPEX_MAIL_FAST_TILES <- null;

function OpexMailBandBucketsFiltered(town, cargo, cargoTiles, candidateStationId = -1)
{
  local previous = OPEX_MAIL_FAST_TILES;
  OPEX_MAIL_FAST_TILES = cargoTiles;
  local result = null;
  try {
    result = OpexMailBandBucketsBeforeFiltered(town, cargo, cargoTiles, candidateStationId);
  } catch (error) {
    OPEX_MAIL_FAST_TILES = previous;
    throw error;
  }
  OPEX_MAIL_FAST_TILES = previous;
  return result;
}

function OpexAirStationCoverageTilesFiltered(stationId)
{
  local cache = OPEX_AIR_STATION_COVER_CACHE;
  local share = OPEX_MAIL_FAST_TILES;
  if (!(stationId in cache)) {
    if (share == null) return OpexAirStationCoverageTilesPreFiltered(stationId);
    if (!AIStation.IsValidStation(stationId)) return [];
    cache.rawset(stationId, AITileList_StationCoverage(stationId));
  } else if (!AIStation.IsValidStation(stationId)) return [];

  // Use one complete snapshot and exactly the original invalidations.
  // An ordinary caller always receives the full array in native order.
  local tiles = cache[stationId];
  if (typeof tiles == "array") return tiles;
  if (share != null) {
    // Both band implementations only inspect tiles present in cargoTiles.
    // KeepList on a copy preserves the coverage order and the full snapshot.
    local overlap = AITileList();
    overlap.AddList(tiles);
    overlap.KeepList(share);
    tiles = overlap;
  }
  local out = [];
  foreach (tile, value in tiles) out.append(tile);
  if (share == null) cache[stationId] = out;
  return out;
}

::OpexAirStationCoverageTiles = OpexAirStationCoverageTilesFiltered;
::OpexMailBandBuckets = OpexMailBandBucketsFiltered;
