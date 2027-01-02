// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Same two minima as lines.nut. Keep the original pass for originCargoKeep:
 * its diagnostic counts exemptions even at distant stations. No map state
 * survives the call. Install before the hub wraps _tooClose. */
function OpexRailCloseByDistance(c)
{
  if ("originCargoKeep" in c) {
    local view = { _lines = this._lines, check = OpexAI._closeBeforeDistance };
    return view.check(c);
  }
  local join = ("joinLineId" in c) ? c.joinLineId : -1;
  local station = ("joinStationId" in c) ? c.joinStationId : -1;
  local shared = ("shared_dest" in c) && c.shared_dest == 1;
  local checkB = !shared && !(("convergent_dest" in c) && c.convergent_dest == 1)
      && !OpexLongGoodsSharedDest(c);
  local goods = OpexIsLongGoodsCandidate(c);
  local src = c.src;
  local dst = c.dst;
  local a = -1;
  local b = -1;
  local ends = ["A", "B"];
  local origins = ["originA", "originB"];
  // Only the script can change membership, mode or lineId. Keep references
  // in input order for this call, and read stations only in the second pass.
  local rails = [];
  local map = AIMap;
  local separation = ORIGIN_SEPARATION;
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (join >= 0 && ("lineId" in line) && line.lineId == join) continue;
    rails.append(line);
    local checkA = !goods || !OpexLongGoodsAllowSrcNeighbour(c, line, "A");
    foreach (key in origins) {
      local t = line[key];
      if (checkA) {
        local d = map.DistanceManhattan(src, t);
        if (d < separation && (a < 0 || d < a)) a = d;
      }
      if (checkB) {
        local d = map.DistanceManhattan(dst, t);
        if (d < separation && (b < 0 || d < b)) b = d;
      }
    }
  }
  if (a >= 0 && b >= 0) return { hard = a < b ? a : b, blocking = -1 };
  local best = a >= 0 ? a : b;
  local limit = best >= 0 && best < MIN_SEPARATION ? best : MIN_SEPARATION;
  foreach (line in rails) {
    local checkA = !goods || !OpexLongGoodsAllowSrcNeighbour(c, line, "A");
    foreach (side in ends) {
      local t = side == "A" ? line.stationA : line.stationB;
      local da = checkA ? map.DistanceManhattan(src, t) : limit;
      local db = checkB ? map.DistanceManhattan(dst, t) : limit;
      if (da >= limit && db >= limit) continue;
      local id = OpexLineStationId(line, side);
      if (id < 0 || (shared && id == station)) continue;
      if (da < limit && !OpexTooCloseOtherTraffic(c, line, side, src)) best = da;
      if (db < limit && (best < 0 || db < best)
          && !OpexTooCloseOtherTraffic(c, line, side, dst)) best = db;
      // DistanceManhattan returns -1 for an invalid endpoint. In that case
      // the next station must use the full separation distance again.
      limit = best >= 0 && best < MIN_SEPARATION ? best : MIN_SEPARATION;
    }
  }
  return { hard = -1, blocking = best };
}

/* A shared destination must beat bestDist strictly, even when its
 * origin is nearby. Resolve ties in line order, then A before B. */
function OpexTryAttachSharedDestByDistance(c)
{
  if (c == null || !("kind" in c) || c.kind != "freight"
      || !("cargo" in c) || !AICargo.IsValidCargo(c.cargo)
      || !("src" in c) || !("dst" in c)
      || (("joinPlatform" in c) && c.joinPlatform != null)) return false;
  local src = c.src;
  local dst = c.dst;
  local originCargo = "originCargoKeep" in c;
  local ends = ["A", "B"];
  local map = AIMap;
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    foreach (side in ends) {
      local origin = side == "A" ? line.originA : line.originB;
      if (map.DistanceManhattan(src, origin) < ORIGIN_SEPARATION) {
        if (originCargo && OpexOriginCargoExempt(c, line, side, "A")) continue;
        return false;
      }
      local t = side == "A" ? line.stationA : line.stationB;
      if (map.DistanceManhattan(src, t) < MIN_SEPARATION && OpexLineStationId(line, side) >= 0
          && !OpexTooCloseOtherTraffic(c, line, side, src)) return false;
    }
  }
  local best = MIN_SEPARATION;
  local match = null;
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (!("lineId" in line)) continue;
    foreach (side in ends) {
      local t = side == "A" ? line.stationA : line.stationB;
      local d = map.DistanceManhattan(dst, t);
      if (d >= best) continue;
      local id = OpexLineStationId(line, side);
      if (id < 0 || !AIStation.IsValidStation(id)) continue;
      local key = side == "A" ? "platformA" : "platformB";
      if (!(key in line) || line[key] == null) continue;
      if (!(("cargo" in line) && line.cargo == c.cargo)
          && !AICargoList_StationAccepting(id).HasItem(c.cargo)) continue;
      best = d;
      match = { platform = line[key], stationId = id, line = line };
    }
  }
  if (match == null) return false;
  c.joinPlatform <- match.platform;
  c.joinStationId <- match.stationId;
  c.joinLineId <- match.line.lineId;
  c.joinEnd <- "B";
  c.originServed <- true;
  c.shared_dest <- 1;
  if (originCargo && DECISION_LOG) OpexDecide("ORIGIN_CARGO_ATTACH", "src=" + src
      + " dst=" + dst + " cargo=" + c.cargo + " station=" + match.stationId
      + " why=" + c.originCargoKeep);
  return true;
}

OpexAI._closeBeforeDistance <- OpexAI._tooClose;
OpexAI._tooClose <- OpexRailCloseByDistance;
OpexAI._tryAttachSharedDest <- OpexTryAttachSharedDestByDistance;
