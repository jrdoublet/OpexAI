// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// selection_reuse_lean, bit 64. What a train station would add in a town our aircraft serve, with the same
// answers. As soon as one offer asked, every such town was read, after listing the tiles covered by all our
// stations, once a month. Now a town is read when an offer that touches it asks, from the stations near it.
TOWN_GAIN_MONTH <- { month = -1, known = {}, boxes = {}, squares = {}, side = 1, reach = 0, cargos = null };
AIR_TOWNS_TODAY <- { day = -1, lines = null, count = 0, last = null, towns = null };

// The boxes of a station, one for each kind of stop, widened by its catchment.
function OpexTownGainBoxes(station, cargos)
{
  local ratings = [];
  foreach (cargo in cargos) ratings.append(cargo != null && AIStation.HasCargoRating(station, cargo)
      ? AIStation.GetCargoRating(station, cargo) : 0);
  local boxes = [], width = AIMap.GetMapSizeX();
  foreach (type in [AIStation.STATION_TRAIN, AIStation.STATION_AIRPORT, AIStation.STATION_BUS_STOP,
                    AIStation.STATION_TRUCK_STOP, AIStation.STATION_DOCK]) {
    if (!AIStation.HasStationType(station, type)) continue;
    local tiles = AITileList_StationType(station, type);
    local count = tiles.Count();
    if (count == 0) continue;
    // Tile indices are row-major, and a new list begins with its highest one.
    local last = tiles.Begin(), first = last, reach = OpexCatchmentStationRadius(last);
    local left = last % width;
    local right = left; // in the statement above, the game's compiler would leave `left` empty
    if (count > 1) {
      tiles.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
      first = tiles.Begin();
      tiles.Valuate(AIMap.GetTileX);
      tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
      left = tiles.GetValue(tiles.Begin());
      tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
      right = tiles.GetValue(tiles.Begin());
    }
    boxes.append([left - reach, first / width - reach, right + reach, last / width + reach, ratings]);
  }
  return boxes;
}

// Once a month: our stations by square of the map. Their boxes are read when a town needs them.
function OpexTownGainStations()
{
  local now = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1;
  local kept = TOWN_GAIN_MONTH;
  if (kept.month == month) return kept;
  local rivals = CATCHMENT_COVER_STATE;
  if (rivals.advQuarter != month / 3) {
    rivals.advQuarter = month / 3;
    rivals.adv = {};
  }
  kept.known = {};
  kept.boxes = {};
  kept.cargos = [OpexCatchmentFindCargo(AICargo.CC_PASSENGERS), OpexCatchmentFindCargo(AICargo.CC_MAIL)];
  // A station's sign lies at most spread - 1 tiles from any of its parts on each axis, see
  // OpexAirStationCompeteBuckets, and no station serves a tile further than MAX_CATCHMENT, 10 tiles
  // (OpenTTD 15.3, station_type.h). A station built before the player lowered the setting may be wider.
  local spread = AIGameSettings.GetValue("station.station_spread");
  kept.reach = (spread < 1 ? 1 : spread) - 1 + 10;
  local side = kept.reach + AIStation.GetCoverageRadius(AIStation.STATION_TRAIN), width = AIMap.GetMapSizeX();
  local squares = {};
  local signs = AIStationList(AIStation.STATION_ANY);
  signs.Valuate(AIStation.GetLocation);
  foreach (station, tile in signs) {
    local x = tile % width, y = tile / width;
    local square = (x / side) * 4096 + y / side;
    if (square in squares) squares[square].append([station, x, y]);
    else squares.rawset(square, [[station, x, y]]);
  }
  kept.side = side;
  kept.squares = squares;
  kept.month = month;
  return kept;
}

// OpexCatchmentCoverage: the houses around a centre, those our stations or only rivals cover, our best rating.
function OpexCatchmentCoverageAsked(center, cargo, radius)
{
  local kept = OpexTownGainStations();
  local key = center + "|" + cargo + "|" + radius;
  if (key in kept.known) return kept.known[key];
  local rivals = OpexCatchmentRivalsAround(CATCHMENT_COVER_STATE, center, radius);
  local kind = AICargo.HasCargoClass(cargo, AICargo.CC_MAIL) ? 1 : 0;
  local width = AIMap.GetMapSizeX(), x = center % width, y = center / width;
  local left = x - radius, right = x + radius, top = y - radius, bottom = y + radius;
  local edge = AIMap.GetMapSizeY() - 2;
  if (left < 1) left = 1;
  if (top < 1) top = 1;
  if (right > width - 2) right = width - 2;
  if (bottom > edge) bottom = edge;
  local houses = AITileList();
  houses.AddRectangle(AIMap.GetTileIndex(left, top), AIMap.GetTileIndex(right, bottom));
  houses.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  houses.KeepAboveValue(0);
  local res = { prod = houses.Count(), own = 0, adv = 0, ownRating = 0 };
  if (res.prod > 0) {
    local free = AITileList();
    free.AddList(houses);
    local reach = kept.reach + radius, side = kept.side;
    for (local i = (x - reach) / side; i <= (x + reach) / side; i++) {
      for (local j = (y - reach) / side; j <= (y + reach) / side; j++) {
        local square = i * 4096 + j;
        if (!(square in kept.squares)) continue;
        foreach (sign in kept.squares[square]) {
          if (sign[1] > x + reach || sign[1] < x - reach || sign[2] > y + reach || sign[2] < y - reach) continue;
          local station = sign[0];
          if (!(station in kept.boxes)) kept.boxes.rawset(station, OpexTownGainBoxes(station, kept.cargos));
          foreach (box in kept.boxes[station]) {
            if (box[0] > right || box[2] < left || box[1] > bottom || box[3] < top) continue;
            local part = AITileList();
            part.AddRectangle(
                AIMap.GetTileIndex(box[0] > left ? box[0] : left, box[1] > top ? box[1] : top),
                AIMap.GetTileIndex(box[2] < right ? box[2] : right, box[3] < bottom ? box[3] : bottom));
            part.KeepList(houses);
            if (part.Count() == 0) continue;
            if (box[4][kind] > res.ownRating) res.ownRating = box[4][kind];
            free.RemoveList(part);
          }
        }
      }
    }
    res.own = res.prod - free.Count();
    if (rivals.len() > 0) foreach (tile, made in free) if (tile in rivals) res.adv++;
  }
  kept.known.rawset(key, res);
  return res;
}

// The towns of our air lines, each with the first line that serves it. Kept for the day, unless a line was
// added or removed.
function OpexArbitrageAirTownsAsked(lines)
{
  if (!(RAIL_PAX_ARBITRAGE_MASK & 1) || lines.len() == 0) return {};
  local kept = AIR_TOWNS_TODAY, day = AIDate.GetCurrentDate();
  if (kept.day == day && kept.lines == lines && kept.count == lines.len() && kept.last == lines.top())
    return kept.towns;
  local towns = {};
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || (("scrapping" in line) && line.scrapping)) continue;
    if (!(line.originA in towns)) towns.rawset(line.originA, line);
    if (!(line.originB in towns)) towns.rawset(line.originB, line);
  }
  kept.day = day;
  kept.lines = lines;
  kept.count = lines.len();
  kept.last = lines.top();
  kept.towns = towns;
  return towns;
}

// The percentage a train station would add in a town, read once a month.
function OpexAirTownGain(tile, line)
{
  local now = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1;
  local kept = RAIL_POOL_ESTIMATE_AIR_MONTH;
  if (kept.ym != month) {
    kept.ym = month;
    kept.towns = {};
  }
  return (tile in kept.towns) ? kept.towns[tile] : OpexRailPoolEstimateAirGain(tile, line);
}

// OpexArbitrageTouchesAirTown. An offer counted before the airport opened is refused without reading the town.
function OpexArbitrageTouchesAirTownAsked(p, towns)
{
  local a = p.src in towns, b = p.dst in towns;
  if (!a && !b) return false;
  local c = ("payload" in p) && p.payload != null ? p.payload : p;
  if ((a && !("revAirA" in c)) || (b && !("revAirB" in c))) return true;
  return (a && OpexAirTownGain(p.src, towns[p.src]) <= 0) || (b && OpexAirTownGain(p.dst, towns[p.dst]) <= 0);
}

OpexCatchmentCoverage = OpexCatchmentCoverageAsked;
OpexArbitrageAirTowns = OpexArbitrageAirTownsAsked;
OpexArbitrageTouchesAirTown = OpexArbitrageTouchesAirTownAsked;
