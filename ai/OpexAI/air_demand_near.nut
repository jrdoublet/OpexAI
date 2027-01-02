// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// selection_reuse_lean, bit 8. The demand of a town at an airport, with the same answers. Only the stations
// near the town are looked at, the tiles they share are counted as whole lists instead of one by one, and
// the stops to join to an airport are ranked in the same order with fewer calls.

// OpenTTD 15.3 station_type.h, MAX_CATCHMENT: no station serves a tile further than this.
const NEAR_MAX_CATCHMENT = 10;

// The sum of a list whose values are all 1 or more, and nearly all 1.
function OpexTilesTotal(tiles)
{
  local more = AITileList();
  more.AddList(tiles);
  more.KeepAboveValue(1);
  local total = tiles.Count();
  foreach (tile, value in more) total += value - 1;
  return total;
}

// The tiles a station covers, from the snapshot OpexAirStationCoverageTiles keeps.
function OpexAirCoverageList(station)
{
  local cache = OPEX_AIR_STATION_COVER_CACHE;
  if (station in cache) {
    local kept = cache[station];
    if (typeof kept != "array") return kept;
    local tiles = AITileList();
    foreach (tile in kept) tiles.AddTile(tile);
    cache[station] = tiles;
    return tiles;
  }
  local tiles = AITileList_StationCoverage(station);
  cache.rawset(station, tiles);
  return tiles;
}

// OpexAirStationCompeteBuckets. Each rival station cuts the groups of tiles in two: those it covers and
// the others.
function OpexAirNearShares(town, cargo, cargoTiles, candidateStationId = -1)
{
  local result = { buckets = [], totalWeight = 0, competingWeight = 0, competingStations = 0 };
  if (town == null || !AITown.IsValidTown(town.id) || cargo < 0 || cargoTiles == null) return result;
  local need = cargoTiles.Count();
  if (need == 0) return result;
  local box = AITileList();
  box.AddList(cargoTiles);
  box.KeepAboveValue(0);
  if (box.Count() != need) return OpexAirSharesBeforeNear(town, cargo, cargoTiles, candidateStationId);
  local total = OpexTilesTotal(cargoTiles);
  result.totalWeight = total;

  // Tile indices are row-major.
  local mapX = AIMap.GetMapSizeX();
  box.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
  local minY = box.Begin() / mapX;
  box.Sort(AIList.SORT_BY_ITEM, AIList.SORT_DESCENDING);
  local maxY = box.Begin() / mapX;
  box.Valuate(AIMap.GetTileX);
  box.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local minX = box.GetValue(box.Begin());
  box.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local maxX = box.GetValue(box.Begin());

  // A station lies at most spread - 1 tiles from any of its parts on each axis, see OpexAirStationCompeteBuckets.
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < 1) spread = 1;
  local midX = (minX + maxX) / 2, midY = (minY + maxY) / 2;
  local stations = AIStationList(AIStation.STATION_ANY);
  stations.Valuate(AIStation.GetDistanceManhattanToTile, midY * mapX + midX);
  stations.KeepBelowValue(maxX - midX + maxY - midY + 2 * (spread - 1 + NEAR_MAX_CATCHMENT) + 1);
  stations.Valuate(AIStation.HasCargoRating, cargo);
  stations.KeepValue(1);
  stations.RemoveItem(candidateStationId);

  local groups = [{ tiles = cargoTiles, sum = 0, high = 0 }];
  foreach (station, rated in stations) {
    local place = AIStation.GetLocation(station);
    if (!AIMap.IsValidTile(place)) continue;
    local reach = AIStation.GetStationCoverageRadius(station);
    reach = spread - 1 + (reach < 0 ? 0 : reach);
    local x = place % mapX, y = place / mapX;
    if (x + reach < minX || x - reach > maxX || y + reach < minY || y - reach > maxY) continue;
    local rating = OpexAirRatingPctToByteMid(AIStation.GetCargoRating(station, cargo));
    if (rating <= 0) continue;
    local cover = OpexAirCoverageList(station);
    local cut = [], met = false;
    foreach (group in groups) {
      local inside = AITileList();
      inside.AddList(group.tiles);
      inside.KeepList(cover);
      local count = inside.Count();
      if (count == 0) {
        cut.append(group);
        continue;
      }
      met = true;
      if (count < group.tiles.Count()) {
        local outside = AITileList();
        outside.AddList(group.tiles);
        outside.RemoveList(cover);
        cut.append({ tiles = outside, sum = group.sum, high = group.high });
      }
      cut.append({ tiles = inside, sum = group.sum + rating, high = rating > group.high ? rating : group.high });
    }
    if (met) result.competingStations++;
    groups = cut;
  }
  if (groups.len() == 1) {
    local only = groups[0];
    if (only.sum > 0) result.competingWeight = total;
    result.buckets.append({ sum = only.sum, maxRating = only.high, weight = total });
    return result;
  }

  // The shares are added as floats: keep the order of the original, which met the groups tile after tile,
  // the most productive first, then the highest index.
  local mapSize = mapX * AIMap.GetMapSizeY();
  local order = AIList();
  foreach (index, group in groups) {
    local first = group.tiles.Begin();
    order.AddItem(index, group.tiles.GetValue(first) * mapSize + first);
  }
  local grouped = {};
  foreach (index, rank in order) {
    local group = groups[index];
    local weight = OpexTilesTotal(group.tiles);
    if (group.sum > 0) result.competingWeight += weight;
    local key = group.sum + "|" + group.high;
    if (key in grouped) grouped[key].weight += weight;
    else grouped.rawset(key, { sum = group.sum, maxRating = group.high, weight = weight });
  }
  foreach (key, bucket in grouped) result.buckets.append(bucket);
  return result;
}

function OpexAirTownUnionMonthlyNear(town, airportTile, airportType, cargo, stopTiles,
                                     stationId = -1, sharedCoverageTiles = null)
{
  local out = {
    monthly = 0, produced = 0, townTiles = 0, coveredTiles = 0,
    competition = null
  };
  if (town == null || !AITown.IsValidTown(town.id) || cargo < 0) return out;
  local pop = AITown.GetPopulation(town.id);
  local townRadius = 4 + (sqrt(pop > 0 ? pop : 0) / 8).tointeger();
  if (townRadius > 20) townRadius = 20;
  out.townTiles = AITile.GetCargoProduction(AITown.GetLocation(town.id), cargo, 1, 1, townRadius);
  if (out.townTiles < 0) out.townTiles = 0;
  out.produced = AITown.GetLastMonthProduction(town.id, cargo);
  if (out.produced < 0) out.produced = 0;

  local cargoTiles = AITileList();
  cargoTiles.AddList(sharedCoverageTiles != null ? sharedCoverageTiles
      : OpexAirTownCoverageTiles(town, airportTile, airportType, stopTiles, stationId));
  cargoTiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  cargoTiles.KeepAboveValue(0);
  // Only the tiles that produce need their closest town. KeepList leaves the values of cargoTiles.
  local townOwned = AITileList();
  townOwned.AddList(cargoTiles);
  townOwned.Valuate(AITile.GetClosestTown);
  townOwned.KeepValue(town.id);
  cargoTiles.KeepList(townOwned);
  out.competition = OpexAirStationCompeteBuckets(town, cargo, cargoTiles, stationId);
  // air_mail_lean puts its own function there for a while, which only keeps the tiles.
  out.coveredTiles = out.competition != null ? out.competition.totalWeight : OpexTilesTotal(cargoTiles);
  local usable = out.coveredTiles;
  if (out.townTiles > 0 && usable > out.townTiles) usable = out.townTiles;
  if (out.townTiles > 0) out.monthly = (out.produced * usable) / out.townTiles;
  return out;
}

// OpexAirJoinedAllSelect for a new site, where nothing is built.
function OpexAirPredictJoinedStopsNear(site, airport, town, paxCargo)
{
  if (DECISION_LOG || AIR_JOINED_STOP_LIMIT <= 0 || site == null || town == null || airport == null || paxCargo < 0
      || !AIMap.IsValidTile(site.anchor)) return OpexAirPredictJoinedStopsBeforeNear(site, airport, town, paxCargo);
  local spread = AIGameSettings.GetValue("station.station_spread");
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local served = AIAirport.GetAirportCoverageRadius(airport.type);
  local mapX = AIMap.GetMapSizeX(), mapY = AIMap.GetMapSizeY();
  local w = airport.width, h = airport.height;
  local ax = site.anchor % mapX, ay = site.anchor / mapX;
  local minX = ax + w - spread, maxX = ax + spread - 1, minY = ay + h - spread, maxY = ay + spread - 1;
  // The first and last rows and columns may be void: the original function cuts its rectangles there.
  if (spread < 4 || w > spread || h > spread || radius < 0 || served < 0
      || minX <= radius || minY <= radius || maxX + radius > mapX - 2 || maxY + radius > mapY - 2
      || ax <= served || ay <= served || ax + w - 1 + served > mapX - 2 || ay + h - 1 + served > mapY - 2)
    return OpexAirPredictJoinedStopsBeforeNear(site, airport, town, paxCargo);
  local chosen = [];
  if (!OpexLevelAllows("air_joined_road_stops") || AIGameSettings.GetValue("station.distant_join_stations") == 0)
    return chosen;

  // A depot is not a road tile, and every kind of stop is a station tile.
  local tiles = AITileList();
  tiles.AddRectangle(minY * mapX + minX, maxY * mapX + maxX);
  tiles.Valuate(AIRoad.IsRoadTile);
  tiles.KeepValue(1);
  tiles.Valuate(AITile.IsStationTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.GetCargoProduction, paxCargo, 1, 1, radius);
  tiles.KeepAboveValue(0);
  local townRoad = AITileList();
  townRoad.AddList(tiles);
  townRoad.Valuate(AITile.GetClosestTown);
  townRoad.KeepValue(town.id);
  tiles.KeepList(townRoad);
  if (tiles.IsEmpty()) return chosen;

  // The producing tiles no part of the station serves yet.
  local free = AITileList();
  free.AddRectangle((minY - radius) * mapX + minX - radius, (maxY + radius) * mapX + maxX + radius);
  free.RemoveRectangle((ay - served) * mapX + ax - served, (ay + h - 1 + served) * mapX + ax + w - 1 + served);
  free.Valuate(AITile.GetCargoProduction, paxCargo, 1, 1, 0);
  free.KeepAboveValue(0);

  // The value of a stop can only fall: a key is a bound until its tile comes first.
  local scale = mapX + mapY;
  local queue = AIList();
  foreach (tile, raw in tiles) queue.AddItem(tile, raw * scale + (scale - 1 - AIMap.DistanceManhattan(tile, town.tile)));
  local dirs = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
    AIMap.GetTileIndex(-1, 0), AIMap.GetTileIndex(0, -1)
  ];
  local corner = radius * (mapX + 1);
  local bx0 = ax, bx1 = ax + w - 1, by0 = ay, by1 = ay + h - 1;
  local room = null; // where the spread still allows a stop, once one is chosen
  local tile = queue.Begin(), key = queue.GetValue(tile);
  while (true) {
    queue.RemoveItem(tile);
    if (room == null || room.HasItem(tile)) {
      local area = AITileList();
      area.AddRectangle(tile - corner, tile + corner);
      area.KeepList(free);
      local gain = area.Count();
      if (!queue.IsEmpty()) {
        local next = queue.Begin(), bound = queue.GetValue(next), exact = gain * scale + key % scale;
        if (exact < bound) {
          queue.AddItem(tile, exact);
          tile = next;
          key = bound;
          continue;
        }
      }
      if (gain <= 0) break; // no stop adds a tile any more
      local front = null;
      foreach (dir in dirs) {
        local ahead = tile + dir;
        if (!AIMap.IsValidTile(ahead) || !AIRoad.IsRoadTile(ahead)) continue;
        if (!AIRoad.AreRoadTilesConnected(tile, ahead)) continue;
        local shield = AIAccounting();
        local test = AITestMode();
        local ok = AIRoad.BuildDriveThroughRoadStation(tile, ahead, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
        test = null;
        shield = null;
        if (ok) {
          front = ahead;
          break;
        }
      }
      if (front != null) {
        free.RemoveList(area);
        local x = tile % mapX, y = tile / mapX;
        if (x < bx0) bx0 = x;
        if (x > bx1) bx1 = x;
        if (y < by0) by0 = y;
        if (y > by1) by1 = y;
        room = AITileList();
        room.AddRectangle((by1 - spread + 1) * mapX + bx1 - spread + 1, (by0 + spread - 1) * mapX + bx0 + spread - 1);
        chosen.append(tile);
      }
    }
    if (queue.IsEmpty()) break;
    tile = queue.Begin();
    key = queue.GetValue(tile);
  }
  return chosen;
}

// Without mail_fast the snapshots have to stay arrays.
if ("OPEX_MAIL_FAST_TILES" in this) {
  OpexAirSharesBeforeNear <- OpexAirStationCompeteBuckets;
  OpexAirStationCompeteBuckets = OpexAirNearShares;
  OpexMailBandBuckets = OpexAirNearShares;
  OpexAirTownUnionMonthly = OpexAirTownUnionMonthlyNear;
  OpexAirPredictJoinedStopsBeforeNear <- OpexAirPredictJoinedStops;
  OpexAirPredictJoinedStops = OpexAirPredictJoinedStopsNear;
}
