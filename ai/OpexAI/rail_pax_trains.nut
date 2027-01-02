// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Two ordinary terminus orders, plus the independent manual depot order.
function OpexPaxServeOrders(line, v)
{
  if (AIOrder.GetOrderCount(v) != 2 || AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) return false;
  foreach (i, end in [line.stationA, line.stationB]) {
    local station = AIStation.GetStationID(end);
    if (!AIStation.IsValidStation(station) || !AIOrder.IsGotoStationOrder(v, i)
        || AIStation.GetStationID(AIOrder.GetOrderDestination(v, i)) != station) return false;
  }
  return AIStation.GetStationID(line.stationA) != AIStation.GetStationID(line.stationB);
}

function OpexPaxServeConflict(owner, line, v)
{
  return (owner._locoReplacePending != null && owner._locoReplacePending.lineId == line.lineId)
      || (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId)
      || (owner._vehiclesToRetire != null && (v in owner._vehiclesToRetire))
      || (("scrapping" in line) && line.scrapping);
}

function OpexPaxServeTrain(owner, line, j)
{
  local v = j.vehicle;
  if (line == null || line.lineId != j.lineId || line.vehicles.len() != 1
      || line.vehicles[0] != v || !AIVehicle.IsValidVehicle(v)
      || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL || AIVehicle.IsInDepot(v)
      || OpexPaxServeConflict(owner, line, v) || !OpexPaxServeOrders(line, v)) return false;
  // Also catch a shared-order orphan and other trains using a joined station.
  foreach (end in [line.stationA, line.stationB]) {
    local users = AIVehicleList_Station(AIStation.GetStationID(end), AIVehicle.VT_RAIL);
    if (users.Count() != 1 || !users.HasItem(v)) return false;
  }
  local state = AIVehicle.GetState(v);
  return state == AIVehicle.VS_RUNNING || state == AIVehicle.VS_AT_STATION || state == AIVehicle.VS_STOPPED;
}

// GetTrainStopLocation (train_cmd.cpp) puts the whole loading train inside
// a fitting platform, for all three stop positions. Length is in 1/16 tiles.
// Check the actual contiguous platform, not the station ID of the head alone.
function OpexPaxServePlatform(line, j, atB, stopped)
{
  local v = j.vehicle;
  if (!AIVehicle.IsValidVehicle(v) || !OpexPaxServeOrders(line, v)) return false;
  local p = atB ? line.platformB : line.platformA;
  local station = AIStation.GetStationID(atB ? line.stationB : line.stationA);
  local length = AIVehicle.GetLength(v);
  if (p == null || !("anchor" in p) || !("direction" in p) || !("step" in p)
      || !("length" in p) || length <= 0 || length > p.length * 16) return false;
  local step = p.direction == AIRail.RAILTRACK_NE_SW ? 1 : AIMap.GetMapSizeX();
  if (p.step != step) return false;
  local company = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local pos = AIVehicle.GetLocation(v);
  local inside = false;
  for (local i = 0; i < p.length; i++) {
    local t = p.anchor + i * step;
    if ((t in j.plan.tiles) || !AIRail.IsRailStationTile(t) || AIStation.GetStationID(t) != station
        || AITile.GetOwner(t) != company || AIRail.GetRailStationDirection(t) != p.direction) return false;
    if (pos == t) inside = true;
  }
  return inside && AIVehicle.GetLocation(v) == pos
      && !AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
      && AIVehicle.GetState(v) == (stopped ? AIVehicle.VS_STOPPED : AIVehicle.VS_AT_STATION);
}

// Clone the admitted consist. A cheaper alternative is not a safety veto.
function OpexPaxServeModel(owner, line, j)
{
  local v = j.vehicle;
  local n = AIVehicle.GetNumWagons(v) - 1;
  if (n < 1 || OpexPaxServeConflict(owner, line, v) || !AIRail.IsRailDepotTile(line.depot)) return false;
  local engine = AIVehicle.GetEngineType(v);
  if (!AIEngine.IsBuildable(engine)) return false;
  // CmdCloneVehicle copies every unit. Mail vans can precede the coaches
  // (MoveWagon inserts after the engine), or follow an added coach.
  local passenger = false;
  for (local i = 1; i <= n; i++) {
    local wagon = AIVehicle.GetWagonEngineType(v, i);
    if (!AIEngine.IsBuildable(wagon) || !AIEngine.IsWagon(wagon)) return false;
    if (AIEngine.GetCargoType(wagon) == line.cargo) passenger = true;
  }
  return passenger;
}

function OpexPaxServeBuyLog(j, action, ok)
{
  if (!DECISION_LOG || FAIR_PLAY_COURTESY) return;
  OpexPaxServeLog("action=" + action + " line=" + j.lineId + " tick=" + AIController.GetTick()
      + " vehicle=" + j.vehicle + " state=" + AIVehicle.GetState(j.vehicle)
      + " tile=" + AIVehicle.GetLocation(j.vehicle) + " depot=" + j.buyDepot
      + " twin=" + j.cloneId + " twin_state=" + AIVehicle.GetState(j.cloneId)
      + " twin_tile=" + AIVehicle.GetLocation(j.cloneId) + " ok=" + (ok ? 1 : 0));
}

function OpexPaxServeDetach(owner, line, twin)
{
  if (line == null) return;
  for (local i = line.vehicles.len() - 1; i >= 0; i--)
    if (line.vehicles[i] == twin) line.vehicles.remove(i);
  line.trains = line.vehicles.len();
  line.rawset("vehCount", line.trains);
  OpexSaveProjectionInvalidate(owner, line);
}

// An interrupted clone command leaves only its intent and the inventory
// of the shared order group. A suspended sale may have freed the ID.
function OpexPaxServeRecover(owner, line, j)
{
  if (j.intent != "buy" && j.intent != "start" && j.intent != "adopt" && j.intent != "sell") return;
  if (j.intent == "buy" && j.cloneId < 0 && AIVehicle.IsValidVehicle(j.vehicle)) {
    local found = -1;
    foreach (v, unused in AIVehicleList_SharedOrders(j.vehicle)) {
      if (OpexWaterContains(j.before, v) || !AIVehicle.IsStoppedInDepot(v)
          || AIVehicle.GetLocation(v) != j.buyDepot || AIVehicle.GetEngineType(v) != j.buyEngine) continue;
      if (found >= 0) return;
      found = v;
    }
    j.cloneId = found;
    if (found >= 0) OpexPaxServiceLock(j, line);
  }
  local twin = j.cloneId;
  if (!AIVehicle.IsValidVehicle(twin)) return;
  // The original may disappear after the clone has been entered in the
  // fleet. The shared list no longer exists. Before a sale, the recorded
  // clone still has its own identity, depot and two orders as evidence.
  local orphan = line != null && j.intent != "sell" && !OpexWaterContains(j.before, twin)
      && OpexWaterContains(line.vehicles, twin)
      && (!AIVehicle.IsValidVehicle(j.vehicle) || !OpexWaterContains(line.vehicles, j.vehicle));
  if (twin == j.vehicle || AIVehicle.GetVehicleType(twin) != AIVehicle.VT_RAIL
      || AIVehicle.GetEngineType(twin) != j.buyEngine
      || (!orphan && (!AIVehicle.IsValidVehicle(j.vehicle)
          || !AIVehicleList_SharedOrders(j.vehicle).HasItem(twin)))
      // A lost stop invalidates both trains' orders. Keep the shared
      // clone at its purchase depot identifiable for the sale below.
      || (line != null && !OpexPaxServeOrders(line, twin)
          && (orphan || !AIVehicle.IsStoppedInDepot(twin)
              || AIVehicle.GetLocation(twin) != j.buyDepot || OpexWaterContains(j.before, twin)))) {
    if (twin != j.vehicle) OpexPaxServeDetach(owner, line, twin);
    return false;
  }
  // A train already on the line stays there. Never count it as a new pair.
  if (orphan && !AIVehicle.IsStoppedInDepot(twin)) return false;
  if (orphan) j.expired = true;
  if (line == null || OpexWaterContains(line.vehicles, twin)) return;
  line.vehicles.append(twin);
  line.trains = line.vehicles.len();
  line.rawset("vehCount", line.trains);
  OpexSaveProjectionInvalidate(owner, line);
}

function OpexPaxServeSell(owner, line, j)
{
  local twin = j.cloneId;
  if (AIVehicle.IsValidVehicle(twin)) {
    if (!AIVehicle.IsStoppedInDepot(twin) || AIVehicle.GetLocation(twin) != j.buyDepot
        || AIVehicle.GetEngineType(twin) != j.buyEngine) return "reject";
    j.intent = "sell";
    local ok = AIVehicle.SellVehicle(twin);
    OpexPaxServeBuyLog(j, "sell", ok);
    if (ok) j.paid = true;
    else {
      if (!j.expired) return "wait";
      // Hand a persistent refusal to the ordinary retirement queue. A mandatory
      // ticket cannot time out and launch this train without the guard at B.
      if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
      owner._vehiclesToRetire.rawset(twin, { lineId = j.lineId, mandatory = true });
    }
  }
  OpexPaxServeDetach(owner, line, twin);
  return "reject";
}

function OpexPaxServeBuy(owner, line, j, allow)
{
  if (j.intent == "done") return "done";
  local v = j.vehicle;
  local retry = j.intent == "buy" || j.intent == "start";
  if (!retry && j.intent != "sell" && j.intent != "adopt") {
    if (line == null || j.expired) return "reject";
    if (!allow || !OpexPaxServeTrain(owner, line, j)) { j.rawset("reason", "train"); return "wait"; }
    if (!OpexPaxServeModel(owner, line, j)) { j.rawset("reason", "consist"); return "wait"; }
    j.before = [];
    foreach (id, unused in AIVehicleList_SharedOrders(v)) j.before.append(id);
    j.rawset("buyDepot", line.depot);
    j.rawset("buyEngine", AIVehicle.GetEngineType(v));
    local tick = AIController.GetTick();
    // Permission may have changed on Load. Do not block recovery of an
    // existing twin or issue a new clone when rail is disabled.
    if (!MODE_RAIL || !OpexModeAllowedByGame("rail")) { j.rawset("reason", "rail_disabled"); return "reject"; }
    if (!OpexPaxServiceMoney(owner, j)) { j.rawset("reason", "money"); return "wait"; }
    if (!OpexPaxServePlatform(line, j, true, false) || AIController.GetTick() != tick) {
      j.rawset("reason", "missed_platform");
      return "wait";
    }
    j.intent = "buy";
    local fresh = AIVehicle.CloneVehicle(j.buyDepot, v, true);
    local ok = AIVehicle.IsValidVehicle(fresh);
    if (ok) { OpexPaxServiceLock(j, line); j.cloneId = fresh; j.paid = true; }
    OpexPaxServeBuyLog(j, "buy", ok);
    if (!ok) return "reject";
  }
  if (OpexPaxServeRecover(owner, line, j) == false) return "reject";
  local twin = j.cloneId;
  if (j.intent == "sell" || !AIVehicle.IsValidVehicle(twin)) return OpexPaxServeSell(owner, line, j);
  if (line == null) return OpexPaxServeSell(owner, line, j);
  if (AIVehicle.IsStoppedInDepot(twin)) {
    if (j.expired || !AIVehicle.IsValidVehicle(v) || line.vehicles.len() != 2
        || !OpexWaterContains(line.vehicles, v) || line.depot != j.buyDepot
        || AIVehicle.GetLocation(twin) != j.buyDepot || AIVehicle.GetEngineType(twin) != j.buyEngine
        || !AIVehicleList_SharedOrders(v).HasItem(twin)
        || AIOrder.ResolveOrderPosition(twin, AIOrder.ORDER_CURRENT) != 0
        || !OpexPaxServeOrders(line, twin)) return OpexPaxServeSell(owner, line, j);
    // After Load or a missed departure the original survey may be a
    // rotation old. Recheck the platform last, after the route scan.
    if (retry && OpexPaxServePlatform(line, j, true, false)
        && (OpexPaxWorksRead(j.plan) != j.plan.ops.len() || !OpexPaxWorksRoute(j.plan, line, v)))
      return OpexPaxServeSell(owner, line, j);
    j.intent = "start";
    if (OpexPaxServeConflict(owner, line, v) || !OpexPaxServePlatform(line, j, true, false)) return "wait";
    local ok = AIVehicle.StartStopVehicle(twin);
    OpexPaxServeBuyLog(j, "twin_start", ok);
    if (!ok) return OpexPaxServeSell(owner, line, j);
    j.paid = true;
    // The start suspended us. A different train may now have this ID.
    if (!AIVehicle.IsValidVehicle(twin) || (AIVehicle.IsValidVehicle(v)
        && !AIVehicleList_SharedOrders(v).HasItem(twin))) {
      OpexPaxServeDetach(owner, line, twin);
      return "reject";
    }
  }
  // Load after a successful start: never toggle a running train.
  j.intent = "adopt";
  OpexPaxWorksPublish(owner, line, j.plan);
  line.rawset("railDensifyN", line.vehicles.len());
  OpexRailGrowAdoptTrain(owner, line, { add = true, newVehicle = twin, vehicle = v,
      loopPlan = owner._trainGrowthState.loops[line.lineId] });
  j.intent = "done";
  OpexPaxServeBuyLog(j, "adopt", true);
  return "done";
}
