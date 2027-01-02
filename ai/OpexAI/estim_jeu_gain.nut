// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Before siting, rank the extra traffic for the company. Keep the line's
// own demand for the actual platform and for locomotive replacement.
function OpexJeuVilleGain(center, cargo, cover)
{
  local gross = OpexJeuVilleEndBeforeGain(center, cargo, cover);
  if (gross <= 0 || cover.own <= 0) return gross;

  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local houses = AITileList();
  houses.AddRectangle(OpexJeuPaxCorner(x - radius, y - radius), OpexJeuPaxCorner(x + radius, y + radius));
  houses.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  houses.KeepAboveValue(0);
  // One vote per productive tile, as in OpexJeuVilleProduction.
  houses.Valuate(AIMap.IsValidTile);
  local shares = OpexAirStationCompeteBuckets({id = AITile.GetClosestTown(center)}, cargo, houses);
  if (shares.competingWeight <= 0) return gross;

  // MoveGoodsToStation, one company: (best + 1)/256 before and after.
  // Normalise by the standalone rating already applied downstream.
  local r = OpexAirRatingPctToByteMid(CATCHMENT_REF_RATING);
  local full = shares.totalWeight * (r + 1);
  local lost = 0;
  foreach (bucket in shares.buckets) {
    local old = bucket.maxRating;
    if (old > 0) lost += bucket.weight * ((old < r ? old : r) + 1);
  }
  return gross * (full - lost) / full;
}

OpexJeuVilleEndBeforeGain <- OpexJeuVilleEnd;
::OpexJeuVilleEnd = OpexJeuVilleGain;
