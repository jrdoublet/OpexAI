// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// selection_reuse_lean, bit 4. The tests of an airport footprint, with the same answers, read each
// thing once. AITile.IsBuildableRectangle already refuses sea and river tiles, so only the shore is
// read again, and a shore tile always lies at level 0. One look at the heights gives the relief and the
// flat test. The border of a footprint to level is read as a whole, and once instead of twice.

// 0 refused, 1 every tile has the same top height, 2 some corners have to move.
function OpexAirFootprintRead(anchor, airport)
{
  local w = airport.width, h = airport.height, need = w * h;
  if (!AITile.IsBuildableRectangle(anchor, w, h)) return 0;
  local tiles = AITileList();
  tiles.AddRectangle(anchor, anchor + AIMap.GetTileIndex(w - 1, h - 1));
  if (tiles.Count() != need) return 0; // the rectangle wrapped around the edge of the map
  tiles.Valuate(AITile.GetMinHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local low = tiles.GetValue(tiles.Begin());
  if (low < 1) {
    tiles.Valuate(AITile.IsCoastTile);
    tiles.KeepValue(0);
    if (tiles.Count() != need) return 0;
  }
  tiles.Valuate(AITile.GetMaxHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  if (tiles.GetValue(tiles.Begin()) - low >= 2) return 0;
  tiles.KeepValue(AITile.GetMaxHeight(anchor));
  return tiles.Count() == need ? 1 : 2;
}

// OpexAirRankedBoundaryClear: every tile outside the footprint that touches a corner to move must be free.
// Look for the tiles that are not free, then for a corner to move on one of them.
function OpexAirBorderClear(anchor, airport, corners)
{
  if (corners == null) return false;
  if (DECISION_LOG) return OpexAirRankedBoundaryClear(anchor, airport, corners);
  local w = airport.width + 2, h = airport.height + 2;
  local first = anchor - AIMap.GetTileIndex(1, 1);
  local ring = AITileList();
  ring.AddRectangle(first, first + AIMap.GetTileIndex(w - 1, h - 1));
  if (ring.Count() != w * h) return OpexAirRankedBoundaryClear(anchor, airport, corners); // edge of the map
  local shore = AITileList();
  shore.AddList(ring);
  shore.Valuate(AITile.IsCoastTile);
  shore.KeepValue(1);
  if (shore.Count() == 0 && AITile.IsBuildableRectangle(first, w, h)) return true;
  ring.Valuate(AITile.IsBuildable);
  ring.KeepValue(0);
  ring.AddList(shore);
  local down = AIMap.GetTileIndex(0, 1);
  foreach (tile, value in ring) {
    if (corners.HasItem(tile) || corners.HasItem(tile + 1)
        || corners.HasItem(tile + down) || corners.HasItem(tile + down + 1)) return false;
  }
  return true;
}

function OpexAirFootprintCheapOkNativeLean(anchor, airport)
{
  return OpexAirFootprintRead(anchor, airport) != 0;
}

function OpexAirFootprintCheapOkLean(anchor, airport)
{
  local shape = OpexAirFootprintRead(anchor, airport);
  if (shape != 2) return shape == 1;
  return OpexAirBorderClear(anchor, airport, OpexAirRankedMovingCorners(anchor, airport));
}

// The end of OpexAirCanLevelFootprint: its corners and its border have just been read, and no corner is
// more than one level away.
function OpexAirCornersMove(anchor, corners, townId)
{
  local target = AITile.GetCornerHeight(anchor, AITile.CORNER_N);
  local shield = AIAccounting();
  local test = AITestMode();
  foreach (tile, height in corners) {
    if (height < target ? AITile.RaiseTile(tile, AITile.SLOPE_N) : AITile.LowerTile(tile, AITile.SLOPE_N)) continue;
    if (AIError.GetLastError() != AIError.ERR_LOCAL_AUTHORITY_REFUSES || townId < 0) return false;
  }
  return true;
}

function OpexAirSiteStillBuildableLean(site, airport, plane, reuse, stationLimitedTowns = null)
{
  if (reuse || DECISION_LOG || site == null || airport == null || plane == null)
    return OpexAirSiteStillBuildableBeforeLean(site, airport, plane, reuse, stationLimitedTowns);
  local anchor = site.anchor;
  if (!AIMap.IsValidTile(anchor) || OpexAirRecoveryOwnsAirport(anchor)
      || !("town" in site) || site.town == null || !("id" in site.town)) return false;
  local townId = site.town.id;
  if (stationLimitedTowns != null && stationLimitedTowns.len() > 0) {
    local slotTownId = OpexAirSlotTownId(anchor);
    if ((slotTownId >= 0 ? slotTownId : townId) in stationLimitedTowns) return false;
  }
  if (AIAirport.GetNearestTown(anchor, airport.type) != townId) return false;
  local shape = OpexAirFootprintRead(anchor, airport);
  if (shape == 0) return false;
  local corners = null;
  if (shape == 2) {
    corners = OpexAirRankedMovingCorners(anchor, airport);
    if (!OpexAirBorderClear(anchor, airport, corners)) return false;
  }

  local error = 0;
  {
    local probe = AITestMode();
    if (AIAirport.BuildAirport(anchor, airport.type, AIStation.STATION_NEW)) return true;
    error = AIError.GetLastError();
  }
  if (error == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN) {
    if (stationLimitedTowns != null) {
      local slotTownId = OpexAirSlotTownId(anchor);
      stationLimitedTowns.rawset(slotTownId >= 0 ? slotTownId : townId, true);
    }
    return false;
  }
  local refused = error == AIError.ERR_LOCAL_AUTHORITY_REFUSES;
  if (!refused && error != AIError.ERR_FLAT_LAND_REQUIRED) return false;
  if (shape == 1) return refused || OpexAirCanLevelFootprint(anchor, airport, townId);
  return OpexAirCornersMove(anchor, corners, townId);
}

OpexAirFootprintCheapOkNative = OpexAirFootprintCheapOkNativeLean;
OpexAirFootprintCheapOk = OpexAirFootprintCheapOkLean;
// air_scan_fix, bit 8, already stands in front of this test and keeps its own copy of it.
if ("OpexAirSiteStillBuildableBeforeScanned" in this) {
  OpexAirSiteStillBuildableBeforeLean <- OpexAirSiteStillBuildableBeforeScanned;
  OpexAirSiteStillBuildableBeforeScanned = OpexAirSiteStillBuildableLean;
} else {
  OpexAirSiteStillBuildableBeforeLean <- OpexAirSiteStillBuildable;
  OpexAirSiteStillBuildable = OpexAirSiteStillBuildableLean;
}
