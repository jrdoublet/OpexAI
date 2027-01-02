// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

function OpexFloopLog(msg)
{
  if (DECISION_LOG) OpexDecide("FLOOP", msg);
}

// A start can already have released some trains. Use the normal group
// retirement even then. Before start the private depot is still sufficient.
function OpexFloopClose(s)
{
  if (s.phase == "live" || s.phase == "start") {
    s.activeSides <- 0;
    s.phase = "live";
  } else if (s.phase == "lay" || s.phase == "buy" || s.phase == "rollback") {
    s.phase = "rollback";
    s.inCommand <- false;
  } else s.phase = "done";
}

function OpexFloopSaveClosing(data)
{
  OpexFloopSaveBeforeClose(data);
  data.firstFreightLoop <- FLOOP_STATE;
}

function OpexFloopTickClosing(owner)
{
  local s = FLOOP_STATE;
  if (s.phase == "live") OpexFloopLife(s);
  else if (s.phase == "rollback") OpexFloopBuild(s);
  if (s.phase == "done" || s.phase == "failed") {
    ::OpexLongGoodsTick = OpexFloopTickBeforeClose;
    ::OpexSaveAirStrategy = OpexFloopSaveBeforeClose;
    if (OpexOrphanNoteLineStations == OpexFloopStations)
      ::OpexOrphanNoteLineStations = OpexStationsBeforeFloop;
  }
  return OpexFloopTickBeforeClose(owner);
}

// Both approaches need a lead and a tile beyond it for the first curve.
// A through platform has two possible orientations for each axis.
function OpexFloopStop(row, i, length, reserved)
{
  local centre = row.locations[i];
  local next = row.locations[(i + 1) % 4];
  local prev = row.locations[(i + 3) % 4];
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local plans = OpexStationPlans(centre, next, STATION_SEARCH_RADIUS, length,
      2 * 2 * MAX_STATION_PLANS, row.cargo, coverage, i % 2 == 0);
  local best = null;
  local least = 0;
  local width = AIMap.GetMapSizeX();
  foreach (p in plans) {
    // Horizontal leads can cross a row boundary yet remain valid tile IDs.
    if (p.step == 1) {
      local x = p.anchor % width;
      if (x < 2 || x + length + 1 >= width) continue;
    }
    local clear = true;
    for (local j = -2; j < length + 2; j++) {
      local t = p.anchor + p.step * j;
      if ((t in reserved) || !AIMap.IsValidTile(t) || !AITile.IsBuildable(t) || AITile.GetSlope(t) != AITile.SLOPE_FLAT) {
        clear = false;
        break;
      }
    }
    if (!clear) continue;
    local far = p.anchor + p.step * (length - 1);
    foreach (step in [p.step, -p.step]) {
      local entry = step > 0 ? p.anchor : far;
      local exit = step > 0 ? far : p.anchor;
      local score = AIMap.DistanceManhattan(exit + step, next) + AIMap.DistanceManhattan(entry - step, prev)
          + AIMap.DistanceManhattan(entry, centre) + AIMap.DistanceManhattan(exit, centre);
      if (best != null && score >= least) continue;
      if (!OpexLongGoodsPlatformTouches(p, row.industries[i], i % 2 == 0, coverage)) break;
      least = score;
      best = { anchor = p.anchor, direction = p.direction, step = p.step, length = length,
          entry = entry, entryLead = entry - step, exit = exit, exitLead = exit + step };
    }
  }
  if (best != null) {
    for (local j = -2; j < length + 2; j++) reserved[best.anchor + best.step * j] <- true;
  }
  return best;
}

function OpexFloopReject(s, reason)
{
  OpexFloopLog("fail=" + reason + " choice=" + s.index);
  if (s.index + 1 == s.choices.len()) {
    s.phase = "failed";
    return;
  }
  s.phase = "plan";
  s.index++;
  s.row = s.choices[s.index];
}

// Keep the search instances off the saved state. A save during a search only
// repeats that leg. The shorter empty links get first use of scarce space.
function OpexFloopBuildRoute(s, i)
{
  local a = s.stops[i];
  local b = s.stops[(i + 1) % 4];
  local ignored = [];
  foreach (t, _ in s.reserved) {
    if (t != a.exitLead && t != 2 * a.exitLead - a.exit && t != b.entryLead && t != 2 * b.entryLead - b.entry)
      ignored.append(t);
  }
  local from = [{ lead = a.exitLead, station_exit = a.exit }];
  local to = [{ lead = b.entryLead, station_exit = b.entry }];
  local r = OpexSearchPath(from, to, SEGMENTED_RECOVERY_ITERS, OPEX_TICK_NEVER, ignored);
  if (r.stop != "OK") {
    OpexFloopLog("retry=whole leg=" + i + " reason=" + r.stop);
    local pf = OpexCreateRailPathfinder(from, to, ignored);
    local path = false;
    local steps = 0;
    while (path == false && steps < SEGMENTED_RECOVERY_ITERS) {
      path = pf.FindPath(RAIL_PATH_BATCH_ITERS);
      if (pf.LastConsumed() == 0) break;
      steps += pf.LastConsumed();
    }
    if (path == false || path == null) return OpexFloopReject(s, "path leg=" + i);
    r = { path = path, iterations = steps };
  }
  local tiles = OpexResolveSearchTiles(r);
  local structures = OpexResolveSearchStructures(r);
  local last = tiles.len() - 1;
  if (last < 2 || tiles[0] != a.exit || tiles[last] != b.entry) return OpexFloopReject(s, "ends leg=" + i);
  if (AIMap.DistanceManhattan(tiles[1], tiles[2]) != 1)
    return OpexFloopReject(s, "signal_on_structure leg=" + i);
  local blocked = {};
  foreach (t in ignored) blocked[t] <- true;
  for (local k = 1; k < last; k++) {
    local t = tiles[k];
    if ((t in blocked) || AIRail.IsRailTile(t)) return OpexFloopReject(s, "overlap leg=" + i + " tile=" + t);
    blocked[t] <- true;
  }
  local below = OpexRailDeckBelowAdd({}, tiles, structures, s.stops, null);
  local decks = OpexRailBridgeSegments(tiles, structures);
  foreach (leg in s.routes) {
    if (OpexRailDeckClash(OpexRailBridgeSegments(leg.tiles, leg.structures), below) != null)
      return OpexFloopReject(s, "bridge leg=" + i);
  }
  local previous = OpexRailDeckBelowAdd({}, null, null, s.stops, null);
  foreach (leg in s.routes) OpexRailDeckBelowAdd(previous, leg.tiles, leg.structures, [], null);
  if (OpexRailDeckClash(decks, previous) != null) return OpexFloopReject(s, "deck leg=" + i);
  OpexFloopLog("leg=" + i + " tiles=" + tiles.len() + " iterations=" + r.iterations);
  s.routes.append({ i = i, tiles = tiles, structures = structures });
}

// Independent test commands on a straight, level section. The junction will
// carry three pieces, never a signal or a bridge head.
function OpexFloopDepot(s)
{
  local test = AITestMode();
  local below = {};
  foreach (leg in s.routes) OpexRailDeckBelowAdd(below, leg.tiles, leg.structures, [], null);
  local clearance = OpexRailDepotThroatClearance(s.length);
  foreach (leg in s.routes) {
    local path = leg.tiles;
    for (local i = clearance + 1; i < path.len() - clearance - 1; i++) {
      local a = path[i];
      if (a - path[i - 1] != path[i + 1] - a || AIMap.DistanceManhattan(a, path[i - 1]) != 1
          || !OpexRailDepotCandidateSafe(a) || AITile.GetSlope(a) != AITile.SLOPE_FLAT) continue;
      local side = abs(a - path[i - 1]) == 1 ? AIMap.GetMapSizeX() : 1;
      foreach (t in [a + side, a - side]) {
        if ((t in s.reserved) || (t in below) || !OpexRailDepotCandidateSafe(t)
            || OpexRailDepotIs90Turn(path[i - 2], path[i - 1], a, t)
            || OpexRailDepotIs90Turn(path[i + 2], path[i + 1], a, t)) continue;
        if (AIRail.BuildRailDepot(t, a) && AIRail.BuildRail(path[i - 1], a, t) && AIRail.BuildRail(path[i + 1], a, t))
          return { tile = t, front = a, prev = path[i - 1], next = path[i + 1], after = leg.i };
      }
    }
  }
  return null;
}

function OpexFloopSignalPlaces(tiles, length)
{
  local places = [1];
  for (local i = tiles.len() - 2; i > 1 + length; i -= length + 1) places.append(i);
  return places;
}

function OpexFloopBuildQuote(s, d)
{
  local meter = AIAccounting();
  local signals = 0;
  {
    local test = AITestMode();
    foreach (p in s.stops) if (!AIRail.BuildRailStation(p.anchor, p.direction, 1, p.length, AIStation.STATION_NEW)) return -1;
    foreach (leg in s.routes) {
      if (OpexTestRailTrack(leg.tiles, leg.structures).failed != 0) return -1;
      signals += OpexFloopSignalPlaces(leg.tiles, s.length).len();
    }
    if (!AIRail.BuildRailDepot(d.tile, d.front) || !AIRail.BuildRail(d.prev, d.front, d.tile)
        || !AIRail.BuildRail(d.next, d.front, d.tile)) return -1;
  }
  return meter.GetCosts() + signals * AIRail.GetBuildCost(s.row.railType, AIRail.BT_SIGNAL)
      + s.row.trains * (AIEngine.GetPrice(s.row.loco) + s.row.wagons * AIEngine.GetPrice(s.row.wagon));
}

function OpexFloopSignals(leg, length, recheck = false)
{
  local places = OpexFloopSignalPlaces(leg.tiles, length);
  local built = 0;
  foreach (place in places) {
    if (recheck) {
      // The first suitable tile may have been behind a bridge head.
      local found = false;
      for (local k = place; k >= 1 && k > place - length; k--) {
        if (AIRail.GetSignalType(leg.tiles[k], leg.tiles[k - 1]) != AIRail.SIGNALTYPE_NONE) {
          found = true;
          break;
        }
      }
      if (found) {
        built++;
        continue;
      }
    }
    for (local k = place; k >= 1 && k > place - length; k--) {
      if (OpexRailBuildOneWaySignal(leg.tiles[k], leg.tiles[k - 1]) == 1) {
        built++;
        break;
      }
    }
    if (built == 0) return false; // Each exit needs a one-way signal.
  }
  OpexFloopLog("signals=" + built + "/" + places.len() + " leg=" + leg.i);
  return true;
}

function OpexFloopBuy(s)
{
  local row = s.row;
  local book = { wagonByCargo = {} };
  book.wagonByCargo[row.cargo] <- { id = row.wagon };
  local made = OpexBuildTrains(book, row.cargo, "freight", s.depot, s.stops[0].exit, s.stops[1].exit, 1,
      { id = row.loco, price = AIEngine.GetPrice(row.loco) }, row.wagons, s.length, false);
  if (made.failed || made.built == 0) {
    OpexFloopLog("fail=train reason=" + made.failure + " error=" + made.error);
    return false;
  }
  local v = made.vehicles[0];
  local nonstop = AIOrder.OF_NON_STOP_INTERMEDIATE;
  if (!AIOrder.SetOrderFlags(v, 1, AIOrder.OF_NO_LOAD | nonstop)
      || !AIOrder.AppendOrder(v, s.stops[2].exit, AIOrder.OF_FULL_LOAD_ANY | nonstop)
      || !AIOrder.AppendOrder(v, s.stops[3].exit, AIOrder.OF_NO_LOAD | nonstop)
      || !AIOrder.InsertOrder(v, s.after + 1, s.depot, AIOrder.OF_SERVICE_IF_NEEDED | nonstop)
      || !AIGroup.MoveVehicle(s.group, v)) return false;
  if (s.trains.len() % 2 == 1 && !AIOrder.SkipToOrder(v, s.after < 2 ? 3 : 2)) return false;
  s.trains.append(v);
  return true;
}

// The private depot can contain one unfinished consist and one unattached
// wagon (BuildVehicle returned but MoveWagon has not yet executed). The
// vehicle list includes free wagons. GetNumWagons counts the engine too.
function OpexFloopResumeBuy(s)
{
  local known = {};
  foreach (id in s.trains) known[id] <- true;
  local v = null;
  local car = null;
  foreach (id, _ in AIVehicleList()) {
    if ((id in known) || AIVehicle.GetVehicleType(id) != AIVehicle.VT_RAIL
        || AIVehicle.GetLocation(id) != s.depot) continue;
    if (!AIVehicle.IsPrimaryVehicle(id)) {
      if (AIVehicle.GetEngineType(id) == s.row.wagon) car = id;
      continue;
    }
    if (!AIVehicle.IsStoppedInDepot(id) || AIVehicle.GetEngineType(id) != s.row.loco) continue;
    local g = AIVehicle.GetGroupID(id);
    if (g == s.group || g == AIGroup.GROUP_DEFAULT) v = id;
  }
  if (v == null) return OpexFloopBuy(s);

  local count = AIOrder.GetOrderCount(v);
  if (count < 0 || count > 5) return false;
  if (count == 0) {
    local attached = AIVehicle.GetNumWagons(v) - 1;
    for (local i = attached; i < s.row.wagons; i++) {
      if (car == null) car = AIVehicle.BuildVehicle(s.depot, s.row.wagon);
      if (!AIVehicle.IsValidVehicle(car)) return false;
      // Same measured platform limit and engine limit as OpexBuildTrains.
      if (AIVehicle.GetLength(v) + AIVehicle.GetLength(car) > s.length * 16) {
        if (!i || !AIVehicle.SellVehicle(car)) return false;
        break;
      }
      if (!AIVehicle.MoveWagon(car, 0, v, 0)) {
        if (!i || AIError.GetLastError() != AIVehicle.ERR_VEHICLE_TOO_LONG || !AIVehicle.SellVehicle(car)) return false;
        break;
      }
      car = null;
    }
  }

  // The depot is inserted only after the four station orders. Until then
  // the second stop can still have the ordinary builder's OF_NONE flags.
  local nonstop = AIOrder.OF_NON_STOP_INTERMEDIATE;
  if (count < 5) {
    for (local i = 0; i < 4; i++) {
      local flags = nonstop | (i % 2 == 0 ? AIOrder.OF_FULL_LOAD_ANY : AIOrder.OF_NO_LOAD);
      if (i >= count) {
        if (!AIOrder.AppendOrder(v, s.stops[i].exit, flags)) return false;
      } else if (AIOrder.GetOrderFlags(v, i) != flags && !AIOrder.SetOrderFlags(v, i, flags)) return false;
    }
    if (!AIOrder.InsertOrder(v, s.after + 1, s.depot, AIOrder.OF_SERVICE_IF_NEEDED | nonstop)) return false;
  }
  if (AIVehicle.GetGroupID(v) != s.group && !AIGroup.MoveVehicle(s.group, v)) return false;
  local start = s.after < 2 ? 3 : 2;
  if (s.trains.len() % 2 == 1 && AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) != start
      && !AIOrder.SkipToOrder(v, start)) return false;
  s.trains.append(v);
  return true;
}

// No shared rail allowed by preflight. Remove only the recorded pieces, not
// whole tiles. The normal builder's weak transaction keys do not survive Load.
function OpexFloopDismantle(s)
{
  local d = s.junction;
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  if (s.depotStarted) {
    if (AIRail.IsRailDepotTile(d.tile) && AITile.GetOwner(d.tile) == own && !AITile.DemolishTile(d.tile)) return false;
    foreach (t in [d.prev, d.next]) {
      if (AIRail.AreTilesConnected(t, d.front, d.tile) && !AIRail.RemoveRail(t, d.front, d.tile)) return false;
    }
    s.depotStarted = false;
  }
  foreach (leg in s.routes) {
    if (!("started" in leg) || !leg.started) continue;
    local path = leg.tiles;
    local record = { pre = {}, laid = {}, pieces = {} };
    for (local i = 1; i < path.len() - 1; i++) record.laid[path[i]] <- true;
    OpexRailTrackGuardUndo(path, "floop", null, record);
    for (local i = 1; i < path.len() - 1; i++) {
      if (AIMap.DistanceManhattan(path[i - 1], path[i]) != 1) continue;
      if (AIMap.DistanceManhattan(path[i], path[i + 1]) > 1) {
        // Undo deliberately spares a structure another line still joins.
        // Retry an occupied, unshared structure on the next turn.
        local kind = OpexRailTrackGuardKind(path[i], own);
        if ((kind == "bridge" || kind == "tunnel")
            && !OpexRailTrackGuardJoined(path[i - 1], path[i], own)
            && !(i + 2 < path.len() && OpexRailTrackGuardJoined(path[i + 2], path[i + 1], own))) return false;
      } else if (AIRail.AreTilesConnected(path[i - 1], path[i], path[i + 1])) return false;
    }
    leg.started = false;
  }
  foreach (p in s.stops) {
    if (!("started" in p) || !p.started) continue;
    if (AIRail.IsRailStationTile(p.anchor) && AITile.GetOwner(p.anchor) == own
        && !AIRail.RemoveRailStationTileRectangle(p.anchor, p.anchor + p.step * (p.length - 1), false)) return false;
    p.started = false;
  }
  if (("groupsBefore" in s) && s.groupsBefore != null && !AIGroup.IsValidGroup(s.group)) {
    // CreateGroup may have succeeded without returning the ID before Save.
    foreach (g, _ in AIGroupList()) {
      if (!(g in s.groupsBefore) && AIGroup.GetVehicleType(g) == AIVehicle.VT_RAIL
          && AIGroup.GetNumVehicles(g, AIVehicle.VT_RAIL) == 0) s.group = g;
    }
  }
  if (AIGroup.IsValidGroup(s.group) && !AIGroup.DeleteGroup(s.group)) return false;
  OpexAirInvalidateSiteValidity();
  OpexFloopLog("dismantled=1");
  return true;
}

// Reconstruct from the map, never from the suspended Squirrel stack.
// 'started' is set before the command. Do not claim pre-existing tracks
// on an unstarted leg: these must still pass the ordinary conflict check.
function OpexFloopRestoreLeg(leg, own, railType)
{
  local path = leg.tiles;
  for (local i = 1; i < path.len() - 1; i++) {
    local t = path[i];
    local next = path[i + 1];
    local kind = OpexRailTrackGuardKind(t, own);
    if (kind != null && AIRail.GetRailType(t) != railType) return false;
    if (AIMap.DistanceManhattan(t, next) > 1) {
      if (kind == null) {
        if (OpexBuildTrack([path[i - 1], t, next, path[i + 2]], leg.structures) != 0) return false;
      } else if (kind == "bridge") {
        if (AIBridge.GetOtherBridgeEnd(t) != next) return false;
      } else if (kind != "tunnel" || AITunnel.GetOtherTunnelEnd(t) != next) return false;
      i++;
    } else if (kind == null) {
      if (OpexBuildTrack([path[i - 1], t, next], leg.structures) != 0) return false;
    } else if (kind != "rail" || !AIRail.AreTilesConnected(path[i - 1], t, next)) return false;
  }
  return true;
}

function OpexFloopRestore(s)
{
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  foreach (p in s.stops) {
    if (!("started" in p)) return OpexFloopLay(s);
    if (!AIRail.IsRailStationTile(p.anchor)) {
      if (!AIRail.BuildRailStation(p.anchor, p.direction, 1, p.length, AIStation.STATION_NEW)) return false;
    } else {
      for (local i = 0; i < p.length; i++) {
        local t = p.anchor + p.step * i;
        if (!AIRail.IsRailStationTile(t) || AITile.GetOwner(t) != own || AIRail.GetRailType(t) != s.row.railType
            || AIRail.GetRailStationDirection(t) != p.direction
            || AIStation.GetStationID(t) != AIStation.GetStationID(p.anchor)) return false;
      }
    }
  }
  foreach (leg in s.routes) {
    if (!("started" in leg)) return OpexFloopLay(s);
    if (!OpexFloopRestoreLeg(leg, own, s.row.railType)) return false;
  }
  if (!s.depotStarted) return OpexFloopLay(s);
  local d = s.junction;
  if (!AIRail.IsRailDepotTile(d.tile)) {
    if (!OpexRailDepotCandidateSafe(d.tile) || !AIRail.BuildRailDepot(d.tile, d.front)) return false;
  } else if (AITile.GetOwner(d.tile) != own || AIRail.GetRailType(d.tile) != s.row.railType
      || AIRail.GetRailDepotFrontTile(d.tile) != d.front) return false;
  foreach (t in [d.prev, d.next]) {
    if (!AIRail.AreTilesConnected(t, d.front, d.tile) && !AIRail.BuildRail(t, d.front, d.tile)) return false;
  }
  if (!AIRail.AreTilesConnected(d.prev, d.front, d.next)) return false;
  foreach (leg in s.routes) if (!OpexFloopSignals(leg, s.length, true)) return false;
  if (s.phase == "lay") {
    if (!AIGroup.IsValidGroup(s.group) && ("groupsBefore" in s) && s.groupsBefore != null) {
      foreach (g, _ in AIGroupList()) {
        if (!(g in s.groupsBefore) && AIGroup.GetVehicleType(g) == AIVehicle.VT_RAIL
            && AIGroup.GetNumVehicles(g, AIVehicle.VT_RAIL) == 0) s.group = g;
      }
    }
    if (!AIGroup.IsValidGroup(s.group)) return OpexFloopGroup(s);
    s.groupsBefore = null;
    s.phase = "buy";
    return true;
  }
  // Filter stale saved IDs before counting completed trains. The last
  // group member may lack its SkipToOrder or its entry in s.trains.
  local complete = [];
  foreach (v in s.trains) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == s.group) complete.append(v);
  }
  s.trains = complete;
  return complete.len() == s.row.trains || OpexFloopResumeBuy(s);
}

function OpexFloopLay(s)
{
  foreach (p in s.stops) {
    if ("started" in p) continue;
    if (OpexRailDemolishNotePlatform(p) != 0) return false;
    p.started <- true;
    return AIRail.BuildRailStation(p.anchor, p.direction, 1, p.length, AIStation.STATION_NEW);
  }
  foreach (leg in s.routes) {
    if ("started" in leg) continue;
    local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
    for (local i = 1; i < leg.tiles.len() - 1; i++) {
      local t = leg.tiles[i];
      // IsRailTile excludes depots and the heads of bridges and tunnels.
      if (AIRail.IsRailTile(t) || OpexRailTrackGuardKind(t, own) != null) return false;
    }
    leg.started <- true;
    return OpexBuildTrack(leg.tiles, leg.structures) == 0;
  }
  local d = s.junction;
  if (!s.depotStarted) {
    if (!OpexRailDepotCandidateSafe(d.tile)) return false;
    s.depotStarted = true;
    return AIRail.BuildRailDepot(d.tile, d.front) && AIRail.BuildRail(d.prev, d.front, d.tile)
        && AIRail.BuildRail(d.next, d.front, d.tile) && AIRail.AreTilesConnected(d.prev, d.front, d.next);
  }
  foreach (leg in s.routes) if (!OpexFloopSignals(leg, s.length)) return false;
  return OpexFloopGroup(s);
}

function OpexFloopGroup(s)
{
  local groups = {};
  foreach (g, _ in AIGroupList()) groups[g] <- true;
  s.groupsBefore <- groups;
  s.group = AIGroup.CreateGroup(AIVehicle.VT_RAIL, AIGroup.GROUP_INVALID);
  s.groupsBefore = null;
  if (!AIGroup.IsValidGroup(s.group)) return false;
  s.phase = "buy";
  OpexFloopLog("laid=4 depot=" + s.depot + " after=" + s.after);
  return true;
}

function OpexFloopStep(s)
{
  local row = s.row;
  if (s.phase == "plan") {
    local length = OpexRailPlatformLengthForWagons(row.wagons);
    local reserved = {};
    local stops = [];
    for (local i = 0; i < 4; i++) {
      local p = OpexFloopStop(row, i, length, reserved);
      if (p == null) return OpexFloopReject(s, "site stop=" + i);
      stops.append(p);
    }
    s.stops <- stops;
    s.length <- length;
    s.reserved <- reserved;
    s.routes <- [];
    s.phase = "route";
    return;
  }
  if (s.phase == "route") {
    foreach (leg in s.routes) foreach (t in leg.tiles) s.reserved[t] <- true;
    if (s.routes.len() < 4) return OpexFloopBuildRoute(s, [1, 3, 0, 2][s.routes.len()]);
    if (OpexFloopSlots() < row.trains) return OpexFloopReject(s, "train_limit");
    // Test mode checks each command separately. Fund at least one platform
    // and the depot (whichever costs more), not the entire rough estimate.
    // When the balance covers those, keep the old exact-quote loan order.
    local infra = OpexRailInfraCosts(row.railType);
    local need = max(infra.depot, s.length * infra.station);
    if (!OpexFloopBorrow(need)) return OpexFloopReject(s, "credit");
    local d = OpexFloopDepot(s);
    if (d == null && OpexFloopFundRetry()) d = OpexFloopDepot(s);
    if (d == null) return OpexFloopReject(s, "depot");
    local price = OpexFloopBuildQuote(s, d);
    if (price < 0 && OpexFloopFundRetry()) price = OpexFloopBuildQuote(s, d);
    if (price < 0) return OpexFloopReject(s, "preflight");
    if (!OpexFloopFinance(price)) return OpexFloopReject(s, "cash price=" + price);
    s.quote <- price;
    s.junction <- d;
    s.depot <- d.tile;
    s.after <- d.after;
    s.depotStarted <- false;
    s.group <- AIGroup.GROUP_INVALID;
    s.loco <- row.loco;
    s.trains <- [];
    s.phase = "lay";
    s.reserved = null;
    OpexFloopLog("preflight=4 price=" + price);
    return;
  }
  if (s.phase == "lay" || s.phase == "buy") {
    local stage = s.phase;
    local recheck = (("recheck" in s) && s.recheck) || (("inCommand" in s) && s.inCommand);
    s.inCommand <- true;
    local ok = recheck ? OpexFloopRestore(s) : (stage == "lay" ? OpexFloopLay(s) : OpexFloopBuy(s));
    if (recheck) s.recheck <- false;
    if (!ok) {
      OpexFloopLog("fail=" + stage + " error=" + AIError.GetLastErrorString());
      s.phase = "rollback";
    } else if (s.trains.len() == row.trains) {
      s.phase = "start";
    }
    s.inCommand = false;
    return;
  }
  if (s.phase == "start") {
    local active = 0;
    foreach (parity in [1, 0]) foreach (n, v in s.trains) {
      if (n % 2 != parity || !AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.IsStoppedInDepot(v) && !AIVehicle.StartStopVehicle(v)) {
        OpexFloopLog("fail=start train=" + v);
        AIVehicle.SellVehicle(v);
      } else active++;
    }
    OpexFloopLog("trains=" + active + "/" + row.trains + " wagons=" + row.wagons + " group=" + s.group);
    s.phase = active > 0 ? "live" : "rollback";
  }
}

function OpexFloopBuild(s)
{
  if (s.phase == "plan") s.row <- s.choices[s.index];
  if (s.phase == "rollback") {
    // Includes loose wagons and heads bought before the suspended command
    // could return their IDs. The new depot is private to this line.
    if (s.depotStarted) foreach (v, _ in AIVehicleList()) {
      if (AIVehicle.GetVehicleType(v) == AIVehicle.VT_RAIL && AIVehicle.GetLocation(v) == s.depot
          && AIVehicle.IsStoppedInDepot(v) && !AIVehicle.SellVehicle(v)) return;
    }
    if (OpexFloopDismantle(s)) s.phase = "failed";
    return;
  }
  if (s.phase != "start") foreach (id in s.row.industries) {
    if (AIIndustry.IsValidIndustry(id)) continue;
    if (s.phase == "plan" || s.phase == "route") return OpexFloopReject(s, "industry id=" + id);
    OpexFloopLog("fail=closed id=" + id);
    s.phase = "rollback";
    return;
  }
  local before = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(s.row.railType);
  OpexFloopStep(s);
  if (AIRail.IsRailTypeAvailable(before)) AIRail.SetCurrentRailType(before);
}
