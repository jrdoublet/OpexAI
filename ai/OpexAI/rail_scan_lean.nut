// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Private to one rail band snapshot and cargo. Dropped with the job, never saved.
// The original cruise cache uses string keys containing two separators.
function OpexRailBatchSpeedsCached(batch, cargo)
{
  if (!(cargo in batch.speeds)) batch.speeds.rawset(cargo, { effective = {} });
  return batch.speeds[cargo];
}

function OpexRailEffectiveSpeedCached(loco, wagon, wagons, distance, profile = null, cruiseCache = null,
    freightCruiseProfile = false, freightSpeedDetailProfile = false,
    freightAccelerationCache = false, freightEffectiveSpeedProfile = false)
{
  if (profile != null || cruiseCache == null || !("effective" in cruiseCache))
    return OpexRailEffectiveSpeedBeforeCached(loco, wagon, wagons, distance, profile, cruiseCache,
        freightCruiseProfile, freightSpeedDetailProfile, freightAccelerationCache, freightEffectiveSpeedProfile);

  // One consist per length. A different economic choice evicts that length.
  // Catalogue entries are immutable during a rail band scan. Never reuse an engine id across
  // objects, even for the same cargo. Only the pure physics result is shared.
  local rows = cruiseCache.effective;
  local row = wagons in rows ? rows[wagons] : null;
  if (row == null || row.loco != loco || row.wagon != wagon) {
    row = { loco = loco, wagon = wagon, physics = {}, byDistance = {} };
    rows.rawset(wagons, row);
  }
  local values = row.byDistance;
  if (distance in values) return values[distance];
  // Same acceleration for every distance of this exact consist. Use the
  // existing formula and its freight cache path, including for revenue caps.
  local physics = freightAccelerationCache ? cruiseCache : row.physics;
  local speed = OpexRailEffectiveSpeedBeforeCached(loco, wagon, wagons, distance, null, physics,
      freightCruiseProfile, freightSpeedDetailProfile, true, freightEffectiveSpeedProfile);
  values.rawset(distance, speed);
  return speed;
}

::OpexRailEffectiveSpeedBeforeCached <- OpexRailEffectiveSpeed;
::OpexRailEffectiveSpeed = OpexRailEffectiveSpeedCached;
::OpexRailBatchSpeeds = OpexRailBatchSpeedsCached;

// Keep every distance and station query, including the second end of a
// line serving the tile twice. Installed before OpexInstallOriginIndex.
// Only the two-element allocation and the inner foreach disappear.
function OpexOriginServiceEndpoints(lines, tile)
{
  local found = null;
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (AIMap.DistanceManhattan(tile, line.originA) < ORIGIN_SEPARATION) {
      local id = OpexLineStationId(line, "A");
      if (found == null) found = { line = line, lineEnd = "A", stationId = id, blocked = false };
      else if (found.stationId != id) return { line = null, lineEnd = "", stationId = -1, blocked = true };
    }
    if (AIMap.DistanceManhattan(tile, line.originB) < ORIGIN_SEPARATION) {
      local id = OpexLineStationId(line, "B");
      if (found == null) found = { line = line, lineEnd = "B", stationId = id, blocked = false };
      else if (found.stationId != id) return { line = null, lineEnd = "", stationId = -1, blocked = true };
    }
  }
  return found;
}

::OpexOriginService = OpexOriginServiceEndpoints;

// The ordinary untargeted rail scan owns an immutable snapshot. The
// selected bounds and the current source are fixed within one row.
function OpexEnumerateCandidatePairsByRow(s, u, mark, opsBudget, startTick, deadlineTick)
{
  if (u.mode != "rail" || s.kind != null)
    return OpexEnumerateCandidatePairsBeforeByRow(s, u, mark, opsBudget, startTick, deadlineTick);
  // Same admission predicate, cutoff and native tie order as
  // OpexEnumerateCandidatePairs. Keep the cursor live even during a sort.
  local c = s.context, bounds = s.catalog.bounds;
  local n = c.n, outer = c.outer, dsts = c.destinations;
  local low = u.band == PAX_BAND_AIR_RAIL ? bounds.railAirOverlapMin : bounds.railMin;
  local high = u.band == PAX_BAND_RAIL_ONLY ? bounds.railAirOverlapMin - 1 : bounds.railMax;
  local pax = u.pax, pairs = s.pairs, src = null, a = s.a;
  local neighbors = c.neighbors;
  local limit = SLICE_EVAL_CAP * 2;
  s.lastAtom = "enumerate";
  while (OpexOpsMeasureEnd(mark) < opsBudget && AIController.GetTick() == startTick
      && AIController.GetTick() < deadlineTick && AIController.GetOpsTillSuspend() >= 2000) {
    if (src == null) {
      if (a >= outer || n == 0) {
        s.lastAtom = "native_sort";
        pairs.Sort(AIList.SORT_BY_VALUE, false);
        if (pairs.Count() > SLICE_EVAL_CAP) pairs.KeepTop(SLICE_EVAL_CAP);
        s.phase = "evaluate";
        break;
      }
      src = pax ? c.towns[a] : s.catalog.industries[c.sources[a]];
      if (neighbors == null) {
        neighbors = c.grid.GetCandidatesAt(src.tile, pax ? a : -1);
        c.neighbors = neighbors;
      }
    }
    if (s.b >= neighbors.len()) {
      a++;
      s.a = a;
      s.b = 0;
      c.neighbors = null;
      neighbors = null;
      src = null;
      continue;
    }
    local idx = neighbors[s.b];
    s.b++;
    s.enumerated++;
    local dst = dsts[idx];
    if (!pax && src.tile == dst.tile) continue;
    local distance = AIMap.DistanceManhattan(src.tile, dst.tile);
    if (distance < low || distance > high) continue;
    local score = pax ? (src.pop.tofloat() * dst.pop * sqrt(distance.tofloat())).tointeger() : distance;
    if (pairs.Count() >= limit) {
      pairs.Sort(AIList.SORT_BY_VALUE, false);
      pairs.KeepTop(SLICE_EVAL_CAP);
    }
    pairs.AddItem(a * n + idx, score);
  }
}

::OpexEnumerateCandidatePairsBeforeByRow <- OpexEnumerateCandidatePairs;
::OpexEnumerateCandidatePairs = OpexEnumerateCandidatePairsByRow;
