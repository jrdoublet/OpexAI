// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Private to a single proximity check pass. The original handler deliberately skips
// hubs, whose joined candidates inspect the entire network.
function OpexReuseHubSpatialGridIndexed(owner)
{
  return { ready = false, cells = {} };
}

function OpexRefillBuild(owner, view)
{
  local size = MIN_SEPARATION > ORIGIN_SEPARATION ? MIN_SEPARATION : ORIGIN_SEPARATION;
  if (size <= 0 || owner._lines == null) return false;
  local width = AIMap.GetMapSizeX();
  local stride = width * size;
  local cells = view.cells;
  local map = AIMap;
  foreach (i, line in owner._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (!("originA" in line) || !("originB" in line) || !("stationA" in line) || !("stationB" in line))
      return false;
    foreach (tile in [line.originA, line.originB, line.stationA, line.stationB]) {
      if (typeof tile != "integer" || !map.IsValidTile(tile)) return false;
      local key = tile / stride * width + tile % width / size;
      if (key in cells) cells[key].append(i);
      else cells[key] <- [i];
    }
  }
  view.width <- width;
  view.stride <- stride;
  view.size <- size;
  return true;
}

function OpexReuseHubPairTooCloseIndexed(owner, view, c)
{
  // Keep the full diagnostic path for originCargoKeep. A joined
  // candidate also checks air towns and the live service on the other end.
  if (("originCargoKeep" in c) || OpexHubJoined(c)
      || typeof c.src != "integer" || typeof c.dst != "integer"
      || !AIMap.IsValidTile(c.src) || !AIMap.IsValidTile(c.dst)) return owner._tooClose(c);
  if (!view.ready) {
    view.ready = true;
    view.valid <- OpexRefillBuild(owner, view);
  }
  if (!view.valid) return owner._tooClose(c);
  // Manhattan distance below either threshold implies at most one cell
  // on each axis. Keep the original line order for live station reads.
  local seen = {}, indices = [];
  local width = view.width;
  local cells = view.cells;
  foreach (tile in [c.src, c.dst]) {
    local key = tile / view.stride * width + tile % width / view.size;
    foreach (row in [key - width, key, key + width]) {
      for (local k = row - 1; k <= row + 1; k++) {
        if (!(k in cells)) continue;
        foreach (i in cells[k]) if (!(i in seen)) {
          seen[i] <- true;
          indices.append(i);
        }
      }
    }
  }
  indices.sort();
  local nearby = [];
  foreach (i in indices) nearby.append(owner._lines[i]);
  local scope = { _lines = nearby, check = owner._tooCloseBeforeHub };
  return scope.check(c);
}
OpexReuseHubSpatialGrid = OpexReuseHubSpatialGridIndexed;
OpexReuseHubPairTooClose = OpexReuseHubPairTooCloseIndexed;
