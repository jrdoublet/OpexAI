// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// late_game_lean bit 1. Index only while examining a single parent end.
// Recovery and fleet changes finish before the first call. The end may
// append tickets, promote them in place, and remove temporary clone tickets.
// Rebuild on growth/shrinkage; promotions precede the next stop search.
// Keep references in line order, including duplicates. All tile, road,
// scrapping and vehicle checks still run at the point of use.
OPEX_LATE_CENTRE_VIEW <- null;
OpexLateCentreBeforeHub <- OpexCityFeederCentreHub;
function OpexLateCentreHub(owner, line, endB, year, now)
{
  ::OPEX_LATE_CENTRE_VIEW = {};
  local result;
  try {
    result = OpexLateCentreBeforeHub(owner, line, endB, year, now);
  } catch (err) {
    ::OPEX_LATE_CENTRE_VIEW = null;
    throw err;
  }
  ::OPEX_LATE_CENTRE_VIEW = null;
  return result;
}

function OpexLateCentreLines(lines, town)
{
  local view = OPEX_LATE_CENTRE_VIEW;
  if (view == null) return lines; // The airport shuttle has its own view.
  if (("town" in view) && view.town == town && view.count == lines.len())
    return view.lines;
  local nearby = [];
  foreach (line in lines)
    if (line && ("sourceTownId" in line) && line.sourceTownId == town) nearby.append(line);
  ::OPEX_LATE_CENTRE_VIEW = { town = town, count = lines.len(), lines = nearby };
  return nearby;
}

OpexLateCentreBeforeStops <- OpexCityFeederCentreStops;
OpexLateCentreBeforeUsed <- OpexCityFeederCentreUsed;
OpexLateCentreBeforeDepots <- OpexCityFeederCentreDepots;

function OpexLateCentreStops(lines, town, cargo, w)
{
  return OpexLateCentreBeforeStops(OpexLateCentreLines(lines, town), town, cargo, w);
}
function OpexLateCentreUsed(lines, town)
{
  return OpexLateCentreBeforeUsed(OpexLateCentreLines(lines, town), town);
}
function OpexLateCentreDepots(lines, town)
{
  return OpexLateCentreBeforeDepots(OpexLateCentreLines(lines, town), town);
}

// Same inclusive window. The native road filter costs five operations per
// tile. Keep the final valuation and ascending tie break on the tile index.
function OpexLateCentreRing(center, w)
{
  local roads = AITileList();
  roads.AddRectangle(AIMap.GetTileIndex(w.x0, w.y0), AIMap.GetTileIndex(w.x1, w.y1));
  roads.Valuate(AIRoad.IsRoadTile);
  roads.KeepValue(1);
  local ring = AIList();
  foreach (tile, ignored in roads) {
    local d = AIMap.DistanceManhattan(tile, center) - CENTRE_FEEDER_FIRST_RING;
    ring.AddItem(tile, d < 0 ? -d : d);
  }
  ring.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  return ring;
}

// Used and single-hub Route have no forced front. Use the same bounded
// BFS as multi-hub Route, with a fresh tree even for repeated endpoints.
function OpexLateCentrePath(src, dst, limit)
{
  if (src == dst) return [];
  return OpexCentreHubPath({ tree = null }, src, dst, limit);
}

// Retain the environment (bindenv keeps only a weak reference). Target
// the actual path reader behind the optional airport shuttle wrapper.
OPEX_LATE_CENTRE_PATHS <- { OpexRoadBfsPath = OpexLateCentrePath };
if ("OpexAirportFeederRoadReachableFast" in this)
  OPEX_LATE_CENTRE_PATHS.OpexAirportFeederRoadReachable <- OpexAirportFeederRoadReachableFast;
if ("OpexCityFeederCentreUsedBeforeIndexed" in this)
  ::OpexCityFeederCentreUsedBeforeIndexed = OpexCityFeederCentreUsedBeforeIndexed.bindenv(OPEX_LATE_CENTRE_PATHS);
else
  ::OpexLateCentreBeforeUsed = OpexLateCentreBeforeUsed.bindenv(OPEX_LATE_CENTRE_PATHS);
::OpexCityFeederCentreRoute = OpexCityFeederCentreRoute.bindenv(OPEX_LATE_CENTRE_PATHS);
::OpexCityFeederCentreHub = OpexLateCentreHub;
::OpexCityFeederCentreStops = OpexLateCentreStops;
::OpexCityFeederCentreUsed = OpexLateCentreUsed;
::OpexCityFeederCentreDepots = OpexLateCentreDepots;
::OpexCityFeederCentreRing = OpexLateCentreRing;
