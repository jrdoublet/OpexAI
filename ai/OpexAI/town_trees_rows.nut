// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
//
// selection_reuse_lean, bit 32. The trees that win back a town council, planted by whole strips. A command that succeeds
// costs the script the rest of its turn (script_object.cpp, DoCommandProcessResult), whether it plants one tree or a
// hundred : forty single trees took forty turns. Only bare land raises the rating, by 7 (tree_cmd.cpp, CmdPlantTree).

/* Trees from the worst rating that is only very poor, -399, to the first one the council accepts, more than -200. */
const TOWN_TREES_VERY_POOR = 29;
/* Four strips of these cover the worst rating of all, -1000. A strip of ten rows is 19 tiles wide, and
 * AITile.PlantTreeRectangle takes 20 by 20 at most. */
const TOWN_TREES_ROWS = 9;

/* The bare tiles of a rectangle, cut at the edge of the map, whose outer row is not land. AITile.IsBuildable takes the end
 * of a road too. */
function OpexTreesArea(x0, y0, x1, y1)
{
  local lastX = AIMap.GetMapSizeX() - 2, lastY = AIMap.GetMapSizeY() - 2;
  local tiles = AITileList();
  if (x0 < 1) x0 = 1;
  if (y0 < 1) y0 = 1;
  if (x1 > lastX) x1 = lastX;
  if (y1 > lastY) y1 = lastY;
  if (x0 <= x1 && y0 <= y1) {
    tiles.AddRectangle(AIMap.GetTileIndex(x0, y0), AIMap.GetTileIndex(x1, y1));
    tiles.Valuate(AITile.IsBuildable);
    tiles.KeepValue(1);
    tiles.Valuate(AITile.HasTreeOnTile);
    tiles.KeepValue(0);
    tiles.Valuate(AIRoad.IsRoadTile);
    tiles.KeepValue(0);
  }
  return { x0 = x0, y0 = y0, x1 = x1, y1 = y1, tiles = tiles };
}

/* One command over the first columns (dx) or rows (dy) that hold `wanted` bare tiles, from the west, the east, the north
 * or the south. Returns the number of bare tiles that got a tree, 0 without cash or in test mode, where the command
 * succeeds and changes nothing, and null if there was no bare tile. The strip leaves the area. */
function OpexTreesPlantStrip(area, dx, dy, wanted, reserve = null)
{
  local tiles = area.tiles, low, high;
  if (dx) {
    tiles.Valuate(AIMap.GetTileX);
    low = area.x0;
    high = area.x1;
  } else {
    tiles.Valuate(AIMap.GetTileY);
    low = area.y0;
    high = area.y1;
  }
  if (!tiles.Count()) return null;
  local ranks = array(high - low + 1, 0);
  foreach (tile, at in tiles) ranks[at - low]++;
  local found = 0, width = 0;
  if (dx + dy < 0) {
    while (width < ranks.len() && found < wanted) found += ranks[width++];
    high = low + width - 1;
  } else {
    while (width < ranks.len() && found < wanted) found += ranks[ranks.len() - ++width];
    low = high - width + 1;
  }
  if (reserve != null) {
    local corner = dx ? AIMap.GetTileIndex(low, area.y0) : AIMap.GetTileIndex(area.x0, low);
    local ok = OpexAirportTreesAffordable(corner, dx ? width : area.x1 - area.x0 + 1,
                                         dx ? area.y1 - area.y0 + 1 : width, reserve);
    if (ok == null) return null;
    if (!ok) return -1;
  }
  if (!(dx ? AITile.PlantTreeRectangle(AIMap.GetTileIndex(low, area.y0), width, area.y1 - area.y0 + 1)
           : AITile.PlantTreeRectangle(AIMap.GetTileIndex(area.x0, low), area.x1 - area.x0 + 1, width))) return 0;
  local strip = AITileList();
  strip.AddList(tiles);
  if (dx + dy < 0) {
    strip.KeepBelowValue(high + 1);
    tiles.KeepAboveValue(high);
    if (dx) area.x0 = high + 1; else area.y0 = high + 1;
  } else {
    strip.KeepAboveValue(low - 1);
    tiles.KeepBelowValue(low);
    if (dx) area.x1 = low - 1; else area.y1 = low - 1;
  }
  strip.Valuate(AITile.HasTreeOnTile);
  strip.KeepValue(1);
  return strip.Count();
}

/* The square of OpexBoostTownRating, from the west like its single trees : all of these are planted, with the rest of
 * the columns it takes to raise the rating `maxTrees` times. */
function OpexBoostTownRatingRows(townId, targetRating = 700, maxTrees = 35)
{
  if (!AITown.IsValidTown(townId)) return;
  local rating = AITown.GetRating(townId, AICompany.COMPANY_SELF);
  if (rating != AITown.TOWN_RATING_NONE && rating > AITown.TOWN_RATING_MEDIOCRE) return;
  local center = AITown.GetLocation(townId), radius = 7;
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local area = OpexTreesArea(x - radius, y - radius, x + radius, y + radius);
  area.tiles.Valuate(AITile.GetClosestTown);
  area.tiles.KeepValue(townId);
  // A tile under a bridge reads as buildable and takes no tree: the next columns make up for it.
  while (maxTrees > 0) {
    local count = OpexTreesPlantStrip(area, -1, 0, maxTrees);
    if (count == null) return;
    if (count == 0) {
      // The single trees take what the cash allows.
      OpexBoostTownRatingBeforeRows(townId, targetRating, maxTrees);
      return;
    }
    maxTrees -= count;
  }
}

function OpexTreesKeepTown(area, town)
{
  local tiles = area.tiles;
  tiles.Valuate(AITile.GetTownAuthority);
  tiles.KeepValue(town);
  // Fields and rocks are cleared at our expense first.
  tiles.Valuate(AITile.IsFarmTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.IsRockTile);
  tiles.KeepValue(0);
}

/* The four points of the diamond that a council governs, from the edge inwards like the single trees, until it accepts.
 * The single trees finish what the points could not hold or the cash could not pay. */
function OpexRailPassengerSitePlantRows(town, reserve = null)
{
  local reach = OpexRailPassengerSiteReach();
  if (reach < 0 || !OpexRailPassengerSiteLow(town)) return 0;
  local center = AITown.GetLocation(town), planted = 0;
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local depth = reach < TOWN_TREES_ROWS ? reach : TOWN_TREES_ROWS;
  foreach (side in [[-1, 0], [1, 0], [0, -1], [0, 1]]) {
    local dx = side[0], dy = side[1];
    // From the point to `depth` rows further in, and `depth` tiles on each side of the axis.
    local px = x + dx * reach, py = y + dy * reach, qx = px - dx * depth, qy = py - dy * depth;
    local area = dx ? OpexTreesArea(px < qx ? px : qx, y - depth, px < qx ? qx : px, y + depth)
                    : OpexTreesArea(x - depth, py < qy ? py : qy, x + depth, py < qy ? qy : py);
    OpexTreesKeepTown(area, town);
    local count = OpexTreesPlantStrip(area, dx, dy, TOWN_TREES_VERY_POOR, reserve);
    if (count == null) continue;
    if (count < 0) return planted;
    if (count == 0) break;
    planted += count;
    if (!OpexRailPassengerSiteLow(town)) return planted;
  }
  if (reserve != null) return planted + OpexAirportTreesFinish(town, reach, reserve);
  return planted + OpexRailPassengerSitePlantBeforeRows(town);
}

// A late load for airports alone leaves the other builders unchanged.
if (!("OPEX_AIRPORT_TOWN_ACCESS" in this) || !OPEX_AIRPORT_TOWN_ACCESS) {
  ::OpexBoostTownRatingBeforeRows <- OpexBoostTownRating;
  ::OpexBoostTownRating = OpexBoostTownRatingRows;
  ::OpexRailPassengerSitePlantBeforeRows <- OpexRailPassengerSitePlant;
  ::OpexRailPassengerSitePlant = OpexRailPassengerSitePlantRows;
}
