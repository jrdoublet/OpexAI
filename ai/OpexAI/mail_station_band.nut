// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Estimate spare mail capacity by station before buying another aircraft.
function OpexMailBandBuckets(town, cargo, cargoTiles, candidateStationId = -1)
{
  local result = { buckets = [], totalWeight = 0, competingWeight = 0, competingStations = 0 };
  if (town == null || !AITown.IsValidTown(town.id) || cargo < 0 || cargoTiles == null) return result;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local minX = mapX;
  local minY = mapY;
  local maxX = -1;
  local maxY = -1;
  foreach (tile, producedHere in cargoTiles) {
    if (producedHere <= 0) continue;
    result.totalWeight += producedHere;
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  if (result.totalWeight <= 0 || maxX < minX || maxY < minY) return result;

  /* BaseStation::xy est le premier facility tile de la gare. OpenTTD refuse
   * ensuite toute extension dont le rectangle depasse station_spread. Meme si
   * ce premier tile est retire plus tard, chaque facility qui subsiste a donc
   * ete construit a au plus spread-1 cases par axe de xy. En ajoutant le rayon
   * de catchment reel de la gare, on obtient une borne spatiale conservatrice
   * exacte avant de materialiser son AITileList_StationCoverage. */
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < 1) spread = 1;
  local sums = {};
  local maxima = {};
  local stations = AIStationList(AIStation.STATION_ANY);
  // 19+19N vs 27+5N+12.1K (21/12), K <= N. Equal values preserve item order.
  local nativeRatings = stations.Count() >= 5;
  if (nativeRatings) {
    // The highest coverage radius bounds every individual reach below.
    // Tile indices are row-major. Use strict filters outside inclusive rows.
    // Final valuation restores equal keys and hence the original item order.
    // OpenTTD 15.3 station_type.h MAX_CATCHMENT. Even NewGRF airports
    // are clamped to it (newgrf/newgrf_act0_airports.cpp, property 0x0E).
    const MAIL_MAX_CATCHMENT = 10;
    local margin = spread - 1 + MAIL_MAX_CATCHMENT;
    stations.Valuate(AIStation.GetLocation);
    if (minY > margin) stations.KeepAboveValue((minY - margin) * mapX - 1);
    if (maxY + margin < mapY - 1) stations.KeepBelowValue((maxY + margin + 1) * mapX);
    stations.Valuate(AIStation.HasCargoRating, cargo);
    stations.KeepValue(1);
  }
  for (local st = stations.Begin(); !stations.IsEnd(); st = stations.Next()) {
    if (st == candidateStationId || (!nativeRatings && !AIStation.HasCargoRating(st, cargo))) continue;
    local pct = AIStation.GetCargoRating(st, cargo);
    if (pct < 0) continue;
    local rating = OpexAirRatingPctToByteMid(pct);
    if (rating <= 0) continue;
    local loc = AIStation.GetLocation(st);
    if (!AIMap.IsValidTile(loc)) continue;
    local radius = AIStation.GetStationCoverageRadius(st);
    if (radius < 0) radius = 0;
    local reach = (spread - 1) + radius;
    local sx = AIMap.GetTileX(loc);
    local sy = AIMap.GetTileY(loc);
    if (sx + reach < minX || sx - reach > maxX || sy + reach < minY || sy - reach > maxY) continue;

    local touched = false;
    foreach (tile in OpexAirStationCoverageTiles(st)) {
      if (!cargoTiles.HasItem(tile)) continue;
      local sum = (tile in sums) ? sums[tile] : 0;
      sums.rawset(tile, sum + rating);
      local oldMax = (tile in maxima) ? maxima[tile] : 0;
      if (rating > oldMax) maxima.rawset(tile, rating);
      touched = true;
    }
    if (touched) result.competingStations++;
  }

  local grouped = {};
  foreach (tile, producedHere in cargoTiles) {
    if (producedHere <= 0) continue;
    local sum = (tile in sums) ? sums[tile] : 0;
    local maxRating = (tile in maxima) ? maxima[tile] : 0;
    if (sum > 0) result.competingWeight += producedHere;
    local key = sum + "|" + maxRating;
    if (!(key in grouped)) grouped.rawset(key, { sum = sum, maxRating = maxRating, weight = 0 });
    grouped[key].weight += producedHere;
  }
  foreach (key, bucket in grouped) result.buckets.append(bucket);
  return result;
}

function OpexAirMailLeanSurplusByStation(owner, line, end, stage, visit)
{
  local tile = end == "A" ? line.stationA : line.stationB;
  local station = AIStation.GetStationID(tile);
  local balances = visit.balances[stage];
  local key = "res|" + station;
  if (!(key in balances)) {
    if (!(station in visit.places)) {
      local origin = end == "A" ? (("originA" in line) ? line.originA : tile) : (("originB" in line) ? line.originB : tile);
      visit.places.rawset(station, { town = AITile.GetClosestTown(AIMap.IsValidTile(origin) ? origin : tile),
          rating = OpexAirRatingPctToByteMid(AIStation.GetCargoRating(station, visit.mail)),
          outflow = OpexAirMailStationOutflow(owner._lines, station, visit.mail, visit.cache), union = null });
    }
    local place = visit.places[station];
    local monthly = 0;
    local share = null;
    if (stage == 0) monthly = AITown.GetLastMonthProduction(place.town, visit.mail);
    else {
      if (place.union == null) place.union = OpexAirMailLeanUnion(place.town, tile, station, visit.mail);
      monthly = place.union.monthly;
      if (stage == MAIL_SHARED_STAGE) share = OpexMailBandBuckets({ id = place.town }, visit.mail, place.union.tiles, station);
    }
    balances.rawset(key, OpexAirStationAllocMonthly(monthly.tofloat(), place.rating, share) - place.outflow);
  }
  return OpexAirMailResidual(owner, line, end, visit.mail, end == "A" ? visit.waitingA : visit.waitingB, balances);
}

::OpexAirMailLeanSurplus = OpexAirMailLeanSurplusByStation;
