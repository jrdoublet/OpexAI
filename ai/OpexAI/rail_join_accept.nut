// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// rail_arrival_accept bit 2. Same source exclusions and strict minimum as
// OpexTryAttachSharedDestByDistance. A serving line says nothing about acceptance.
function OpexTryAttachSharedDestChecked(c)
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
      local distance = map.DistanceManhattan(dst, t);
      if (distance >= best) continue;
      // OpexLineStationId already checks station validity.
      local id = OpexLineStationId(line, side);
      if (id < 0) continue;
      local key = side == "A" ? "platformA" : "platformB";
      if (!(key in line) || line[key] == null) continue;
      if (!AICargoList_StationAccepting(id).HasItem(c.cargo)) continue;
      best = distance;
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

// A quote can survive several publications or a cash deferral. Drop its
// geometry with the obsolete join, before the usual attachment and checks.
function OpexJoinRefresh(c)
{
  if (c == null || c.kind != "freight") return false;
  // A stock plan can be grafted by pair key without the original join fields.
  local plan = ("railPlan" in c) ? c.railPlan : null;
  local b = plan != null && ("planB" in plan) ? plan.planB : null;
  local joined = ("joinEnd" in c) && c.joinEnd == "B";
  local id = joined && ("joinStationId" in c) ? c.joinStationId : AIStation.STATION_INVALID;
  if (b != null && ("stationId" in b) && b.stationId != AIStation.STATION_NEW) id = b.stationId;
  else if (!joined) return false;
  if (AIStation.IsValidStation(id) && AICargoList_StationAccepting(id).HasItem(c.cargo)) return false;
  if ("railPlan" in c) c.railPlan = null;
  if (!joined) return true;
  foreach (key in ["joinEnd", "joinPlatform", "joinStationId", "joinLineId", "shared_dest", "convergent_dest"])
    if (key in c) delete c[key];
  c.originServed <- OpexIsLongGoodsCandidate(c);
  return true;
}

function OpexTryBuildRailProjectChecked(year, project, rank, built, discards, anchor, yy)
{
  if (project != null) {
    local c = project.payload;
    // Do not detach the target of an in-flight search under its pathfinder.
    if ((this._railSearch == null || !("candidate" in this._railSearch)
        || this._railSearch.candidate != c) && OpexJoinRefresh(c)
        && ("preparedDuringAirYear" in c) && c.preparedDuringAirYear)
      this._airYearPrepDropStock(c, "stale", 0, 0);
  }
  return this._tryBuildRailProjectBeforeChecked(year, project, rank, built, discards, anchor, yy);
}

// The simulated quote can span ticks and the planner may refresh both
// platforms. Check the actual B of each successful quote before spending.
// STALE leaves the pair eligible for a fresh search on the next pass.
function OpexQuoteRailCapitalChecked(catalog, c, plan, failure = null)
{
  local cost = OpexQuoteRailCapitalBeforeChecked(catalog, c, plan, failure);
  if (cost == null || c.kind != "freight") return cost;
  local b = plan.planB;
  if (!("stationId" in b) || b.stationId == AIStation.STATION_NEW) return cost;
  if (AIStation.IsValidStation(b.stationId)
      && AICargoList_StationAccepting(b.stationId).HasItem(c.cargo)) return cost;
  return OpexRailQuoteFailure(failure, "STALE", b.anchor, 0);
}

OpexAI._tryAttachSharedDest <- OpexTryAttachSharedDestChecked;
OpexAI._tryBuildRailProjectBeforeChecked <- OpexAI._tryBuildRailProject;
OpexAI._tryBuildRailProject <- OpexTryBuildRailProjectChecked;
::OpexQuoteRailCapitalBeforeChecked <- OpexQuoteRailCapital;
::OpexQuoteRailCapital = OpexQuoteRailCapitalChecked;
