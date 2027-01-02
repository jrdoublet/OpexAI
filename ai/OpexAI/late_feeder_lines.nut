// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// During a centre pass, a cargo visit or recovery only road lines change.
// Keep references in their original order, never station or vehicle facts.
OPEX_FEEDER_LINES <- null;
OpexFeederBaseRun <- OpexCityFeederCentreRun;
OpexFeederBaseCargo <- OpexCityFeederCentreCargo;
OpexFeederBaseRecover <- OpexAirportFeederRecover;
OpexFeederBaseParent <- OpexCityFeederParent;

function OpexFeederLinesIndex(view, lines)
{
  local air = [];
  local byId = {};
  foreach (line in lines) {
    if (!line || !("mode" in line)) continue;
    if (line.mode == "air") air.append(line);
    else if (line.mode != "rail") continue;
    // A malformed recovery ticket could remove a non-road entry.
    if ((("purpose" in line) && line.purpose == "airport_feeder_recovery")
        || (("lineId" in line) && typeof line.lineId != "integer")) {
      view.air <- lines;
      view.byId <- null;
      return;
    }
    if (!("lineId" in line)) continue;
    local id = line.lineId;
    if (!(id in byId)) byId[id] <- [];
    byId[id].append(line);
  }
  view.air <- air;
  view.byId <- byId;
}

function OpexFeederLinesParent(lines, id, hub, cargo)
{
  local view = OPEX_FEEDER_LINES;
  // Preserve deliberate singleton lists and the maintenance index.
  if (view == null || view.lines != lines || OPS_PARENT_INDEX != null)
    return OpexFeederBaseParent(lines, id, hub, cargo);
  if (!("byId" in view)) {
    // The usual scan already starts at this candidate.
    if (lines.len() && lines[0] && ("lineId" in lines[0]) && lines[0].lineId == id)
      return OpexFeederBaseParent(lines, id, hub, cargo);
    OpexFeederLinesIndex(view, lines);
  }
  if (view.byId == null || typeof id != "integer")
    return OpexFeederBaseParent(lines, id, hub, cargo);
  if (!(id in view.byId)) return null;
  return OpexCityFeederParentScan(view.byId[id], id, hub, cargo);
}

function OpexFeederLinesRefresh(lines)
{
  local view = OPEX_FEEDER_LINES;
  if (view == null || view.lines != lines) return OpexFeederBaseRefresh(lines);
  if (!("air" in view)) {
    // Recovery may remove dozens of tickets without a single parent query.
    local air = [];
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("purpose" in line) && line.purpose == "airport_feeder_recovery")
        return OpexFeederBaseRefresh(lines);
      air.append(line);
    }
    view.air <- air;
  }
  return OpexFeederBaseRefresh(view.air);
}

function OpexFeederLinesRun(owner, year, now, month)
{
  local previous = OPEX_FEEDER_LINES;
  ::OPEX_FEEDER_LINES = owner == null || !("_lines" in owner) ? null : { lines = owner._lines };
  local result;
  try {
    result = OpexFeederBaseRun(owner, year, now, month);
  } catch (err) {
    ::OPEX_FEEDER_LINES = previous;
    throw err;
  }
  ::OPEX_FEEDER_LINES = previous;
  return result;
}

// Airport shuttles also visit a cargo outside the regular centre pass.
function OpexFeederLinesCargo(owner, line, anchor, hub, town, cargo, year, memo)
{
  if (OPEX_FEEDER_LINES != null)
    return OpexFeederBaseCargo(owner, line, anchor, hub, town, cargo, year, memo);
  ::OPEX_FEEDER_LINES = { lines = owner._lines };
  local result;
  try {
    result = OpexFeederBaseCargo(owner, line, anchor, hub, town, cargo, year, memo);
  } catch (err) {
    ::OPEX_FEEDER_LINES = null;
    throw err;
  }
  ::OPEX_FEEDER_LINES = null;
  return result;
}

function OpexFeederLinesRecover(owner)
{
  // Without a ticket neither the shuttle nor the reverse walk can act.
  if ("OpexAirportFeederRecoverBeforeShuttle" in this) {
    local found = false;
    foreach (line in owner._lines) {
      if (!line || (("purpose" in line) && line.purpose == "airport_feeder_recovery")) {
        found = true;
        break;
      }
    }
    if (!found) return false;
  }
  if (OPEX_FEEDER_LINES != null) return OpexFeederBaseRecover(owner);
  ::OPEX_FEEDER_LINES = { lines = owner._lines };
  local result;
  try {
    result = OpexFeederBaseRecover(owner);
  } catch (err) {
    ::OPEX_FEEDER_LINES = null;
    throw err;
  }
  ::OPEX_FEEDER_LINES = null;
  return result;
}

::OpexCityFeederCentreRun = OpexFeederLinesRun;
::OpexCityFeederCentreCargo = OpexFeederLinesCargo;
::OpexCityFeederParent = OpexFeederLinesParent;
::OpexAirportFeederRecover = OpexFeederLinesRecover;
// Install below bit 16 so its list identity check still sees owner._lines.
if ("OpexBeforeFeederRefresh" in this) {
  ::OpexFeederBaseRefresh <- OpexBeforeFeederRefresh;
  ::OpexBeforeFeederRefresh = OpexFeederLinesRefresh;
} else if ("OpexAirCatalogRefreshStations" in this) {
  ::OpexFeederBaseRefresh <- OpexAirCatalogRefreshStations;
  ::OpexAirCatalogRefreshStations = OpexFeederLinesRefresh;
}

// Same directed search as OpexCentreHubPath. Array iteration sees appends.
// A failed search leaves the same partial tree for the next destination.
function OpexFeederHubPath(search, src, dst, limit)
{
  local road = AIRoad;
  if (!road.IsRoadTile(src) || !road.IsRoadTile(dst)) return null;
  local came = search.tree;
  if (came == null) {
    came = {};
    came[src] <- src;
    local queue = [src];
    local width = AIMap.GetMapSizeX();
    foreach (head, tile in queue) {
      if (head >= limit) break;
      local next = tile + 1;
      if (!(next in came) && road.IsRoadTile(next) && road.AreRoadTilesConnected(tile, next)) {
        came[next] <- tile;
        if (next == dst) break;
        queue.append(next);
      }
      next = tile - 1;
      if (!(next in came) && road.IsRoadTile(next) && road.AreRoadTilesConnected(tile, next)) {
        came[next] <- tile;
        if (next == dst) break;
        queue.append(next);
      }
      next = tile + width;
      if (!(next in came) && road.IsRoadTile(next) && road.AreRoadTilesConnected(tile, next)) {
        came[next] <- tile;
        if (next == dst) break;
        queue.append(next);
      }
      next = tile - width;
      if (!(next in came) && road.IsRoadTile(next) && road.AreRoadTilesConnected(tile, next)) {
        came[next] <- tile;
        if (next == dst) break;
        queue.append(next);
      }
    }
    search.tree = came;
  }
  if (!(dst in came)) return null;
  search.tree = null;
  local edges = [];
  for (local t = dst; t != src; t = came[t])
    edges.insert(0, { from = came[t], to = t });
  return edges;
}
::OpexCentreHubPath = OpexFeederHubPath;

// Like RoadReachableFast, including the border fallback. Iterate the growing
// queue directly. Each direction and each purchase still starts from scratch.
function OpexFeederDirectedPath(from, to, roadType, maxNodes)
{
  if (::OpexAirportFeederRoadReachable != OpexAirportFeederRoadReachableIndexed)
    return ::OpexAirportFeederRoadReachable(from, to, roadType, maxNodes);
  if (from == to || !AIMap.IsValidTile(from)) return false;
  local width = AIMap.GetMapSizeX();
  local lastColumn = width - 1;
  local eastLimit = lastColumn - 1;
  local lastRow = width * (AIMap.GetMapSizeY() - 1);
  local road = AIRoad;
  local northLimit = width + width;
  local southLimit = lastRow - width;
  if (from < width || from >= lastRow || from % width == 0 || from % width == lastColumn)
    return OpexAirportFeederRoadReachableIndexed(from, to, roadType, maxNodes);
  local queue = [from];
  local seen = {};
  seen.rawset(from, true);
  foreach (head, tile in queue) {
    if (head >= maxNodes) break;
    local column = tile % width;
    local next;
    next = tile + 1;
    if (column < eastLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile - 1;
    if (column > 1 && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile + width;
    if (tile < southLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
    next = tile - width;
    if (tile >= northLimit && !(next in seen)
        && (next == to || (road.IsRoadTile(next) && road.HasRoadType(next, roadType)))
        && road.AreRoadTilesConnected(tile, next)) {
      if (next == to) return true;
      seen[next] <- true;
      queue.append(next);
    }
  }
  return false;
}
if ("OPEX_FEEDER_PATHS" in this) {
  OPEX_FEEDER_PATHS.OpexAirportFeederRoadReachable = OpexFeederDirectedPath;
  if ("OPEX_LATE_CENTRE_PATHS" in this)
    OPEX_LATE_CENTRE_PATHS.OpexAirportFeederRoadReachable = OpexFeederDirectedPath;
}
