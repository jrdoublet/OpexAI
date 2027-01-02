// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Only the first train of a new plan, in a newly built depot. Leave
// replacements, growth, upgrades and second trains to the original builder.
// The hub installs its bound guard at Start. Wrap its delegate so the
// guard still runs first and cannot overwrite the lean executor.
OpexLayOriginalPlan <- ("OpexHubOriginalExecute" in this) ? OpexHubOriginalExecute : OpexExecuteRailPlan;
OpexBuildTrainsBeforeBatched <- OpexBuildTrains;
OPEX_LAY_TRAINS <- { first = false, models = {} }; // empty on script load

function OpexExecuteRailPlanBatched(catalog, budget, candidate, plan)
{
  OPEX_LAY_TRAINS.first = true;
  local result = OpexLayOriginalPlan(catalog, budget, candidate, plan);
  OPEX_LAY_TRAINS.first = false;
  return result;
}

function OpexBuildTrainsBatched(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                         startVehicles = true, cargo2 = -1, n2 = 0)
{
  if (!MODE_RAIL || !OpexModeAllowedByGame("rail")) {
    OPEX_LAY_TRAINS.first = false;
    return { built = 0, vehicles = [], rollbackVehicles = [], failed = true,
             failure = "VEHICLE", error = 0, diag = null };
  }
  if (OPEX_LAY_TRAINS.first) {
    OPEX_LAY_TRAINS.first = false;
    return OpexBuildLayTrain(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                             startVehicles, cargo2, n2);
  }
  return OpexBuildTrainsBeforeBatched(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                               startVehicles, cargo2, n2);
}

// MoveWagon(..., train, 0) inserts after the engine, so mail comes first.
// GetNumWagons counts the engine too (script_vehicle.cpp).
function OpexLayMatches(v, spec, length)
{
  if (!AIVehicle.IsValidVehicle(v) || !AIVehicle.IsPrimaryVehicle(v) ||
      AIVehicle.GetState(v) == AIVehicle.VS_CRASHED ||
      AIVehicle.GetGroupID(v) != AIGroup.GROUP_DEFAULT ||
      AIVehicle.GetEngineType(v) != spec.engine ||
      AIVehicle.GetNumWagons(v) != 1 + spec.n + spec.n2 ||
      AIVehicle.GetLength(v) != length) return false;
  local cars = spec.n + spec.n2;
  for (local i = 1; i <= cars; i++) {
    if (AIVehicle.GetWagonEngineType(v, i) != (i <= spec.n2 ? spec.second : spec.car)) return false;
  }
  return true;
}

function OpexLayFail(r, reason, error)
{
  r.failed = true;
  r.failure = reason;
  r.error = error;
  return r;
}

// One lookup, no fleet scan. Only remember new unnamed, ungrouped builds.
// GetName returns the displayed default name as well, so compare to birth.
function OpexLayClone(spec, r)
{
  local models = OPEX_LAY_TRAINS.models;
  if (!(spec.key in models)) return false;
  local m = models[spec.key];
  if (m.length > spec.limit || !OpexLayMatches(m.id, spec, m.length) ||
      AIVehicle.GetName(m.id) != m.name) {
    delete models[spec.key];
    return false;
  }
  local v = AIVehicle.CloneVehicle(spec.depot, m.id, true);
  if (!AIVehicle.IsValidVehicle(v)) return false;
  // NoAI exposes no IDs for attached parts of a clone. Its head owns them all.
  r.vehicles.append(v);
  r.rollbackVehicles.append(v);
  if (!OpexLayMatches(v, spec, m.length)) {
    if (!AIVehicle.SellVehicle(v)) {
      OpexLayFail(r, "WAGON", AIError.GetLastError());
      return true;
    }
    r.vehicles.pop();
    r.rollbackVehicles.pop();
    return false;
  }
  if (!AIOrder.UnshareOrders(v) || AIOrder.GetOrderCount(v) != 0) {
    OpexLayFail(r, "ORDER", AIError.GetLastError());
    return true;
  }
  r.trainLength <- m.length;
  r.locoLength <- m.loco;
  r.wagonLength <- m.wagon;
  return true;
}

// Free chains are sold as a unit. If a sale fails, leave only outstanding
// heads to the caller. Never retry a purchase after a real cash refusal.
function OpexLayRetry(r)
{
  while (r.rollbackVehicles.len() > 0) {
    local v = r.rollbackVehicles.top();
    if (AIVehicle.IsValidVehicle(v) && !AIVehicle.SellVehicle(v))
      return OpexLayFail(r, "WAGON", AIError.GetLastError());
    r.rollbackVehicles.pop();
  }
  return null;
}

function OpexLayChain(spec, r, model, count)
{
  local train = r.vehicles[0];
  local head = null;
  local length = 0;
  local unit = 0;
  for (local i = 0; i < count; i++) {
    // Once the first car has been measured, stop before buying an excess one.
    if (i > 0 && r.trainLength + length + unit > spec.limit) {
      // The original builder would fail BEFORE trimming if the next
      // purchase was unaffordable. Preserve that refusal without buying.
      if (AIEngine.GetPrice(model) > AICompany.GetBankBalance(AICompany.COMPANY_SELF)) {
        r.trainLength += length;
        return OpexLayFail(r, "WAGON", AIError.ERR_NOT_ENOUGH_CASH);
      }
      break;
    }
    local car = AIVehicle.BuildVehicle(spec.depot, model);
    local err = AIError.GetLastError();
    if (err != AIError.ERR_NONE) {
      r.trainLength += length;
      return OpexLayFail(r, "WAGON", err);
    }
    r.rollbackVehicles.append(car);
    if (i == 0) head = car;
    // The returned ID of a newly attached tail is NOT a valid vehicle.
    if (!AIVehicle.IsValidVehicle(head) || AIVehicle.GetNumWagons(head) != i + 1)
      return OpexLayRetry(r);
    local total = AIVehicle.GetLength(head);
    unit = total - length;
    r.wagonLength = unit;
    if (unit <= 0 || total + r.trainLength > spec.limit) {
      if (i == 0 && unit > 0 && total + r.trainLength > spec.platform) {
        if (r.trainLength == r.locoLength) return OpexLayFail(r, "LENGTH", 0);
        if (!AIVehicle.SellVehicle(head)) return OpexLayFail(r, "WAGON", AIError.GetLastError());
        r.rollbackVehicles.pop();
        return r;
      }
      return OpexLayRetry(r);
    }
    length = total;
  }
  if (!AIVehicle.MoveWagonChain(head, 0, train, 0)) return OpexLayRetry(r);
  r.trainLength += length;
  if (AIVehicle.GetLength(train) != r.trainLength) return OpexLayRetry(r);
  return r;
}

function OpexBuildLayTrain(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                           startVehicles = true, cargo2 = -1, n2 = 0)
{
  local car = catalog.wagonByCargo[cargo].id;
  local second = n2 > 0 && (cargo2 in catalog.wagonByCargo) ? catalog.wagonByCargo[cargo2] : null;
  if (second == null) n2 = 0;
  local rail = AIRail.GetRailType(depot);
  if (startVehicles || wanted != 1 || n < 1 || n + n2 > OpexRailNominalMaxWagons(platform) ||
      rail != AIRail.GetCurrentRailType() || !AIEngine.IsBuildable(loco.id) ||
      !AIEngine.CanRunOnRail(loco.id, rail) || !AIEngine.IsBuildable(car) ||
      !AIEngine.CanRunOnRail(car, rail) || (n2 && (!AIEngine.IsBuildable(second.id) ||
      !AIEngine.CanRunOnRail(second.id, rail)))) {
    return OpexBuildTrainsBeforeBatched(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                                 startVehicles, cargo2, n2);
  }
  // Lengths in sixteenths of a tile, as in OpexBuildTrains.
  local maxTiles = AIGameSettings.GetValue("vehicle.max_train_length");
  local spec = { depot = depot, engine = loco.id, car = car, n = n, n2 = n2,
                 second = n2 ? second.id : -1, platform = platform * 16,
                 limit = (maxTiles > 0 && maxTiles < platform ? maxTiles : platform) * 16 };
  local cloning = LAY_COMMANDS_LEAN & 4;
  if (cloning) spec.key <- loco.id + "|" + car + "|" + n + "|" + spec.second + "|" + n2;
  local r = { built = 0, vehicles = [], rollbackVehicles = [], failed = false,
              failure = "", error = 0, diag = null };
  if (!cloning || !OpexLayClone(spec, r)) {
    local train = AIVehicle.BuildVehicle(depot, loco.id);
    if (!AIVehicle.IsValidVehicle(train)) {
      local err = AIError.GetLastError();
      local ok = 0;
      {
        local shield = AIAccounting();
        local probe = AITestMode();
        ok = AIVehicle.BuildVehicle(depot, loco.id) != null ? 1 : 0;
      }
      r.diag = { railtype = rail, isDepot = AIRail.IsRailDepotTile(depot) ? 1 : 0,
                 buildable = AIEngine.IsBuildable(loco.id) ? 1 : 0,
                 canRun = AIEngine.CanRunOnRail(loco.id, rail) ? 1 : 0,
                 price = loco.price, cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF),
                 engineRail = AIEngine.GetRailType(loco.id), depotRail = rail,
                 vehType = AIEngine.GetVehicleType(loco.id), testOk = ok };
      return OpexLayFail(r, "VEHICLE", err);
    }
    r.vehicles.append(train);
    r.rollbackVehicles.append(train);
    r.locoLength <- AIVehicle.GetLength(train);
    r.trainLength <- r.locoLength;
    r.wagonLength <- 0;
    local result = OpexLayChain(spec, r, car, n);
    if (result != null && !r.failed && n2 && AIVehicle.GetNumWagons(train) == n + 1)
      result = OpexLayChain(spec, r, second.id, n2);
    if (result == null)
      return OpexBuildTrainsBeforeBatched(catalog, cargo, kind, depot, a, b, wanted, loco, n, platform,
                                   startVehicles, cargo2, n2);
  }
  if (r.failed) return r;
  local v = r.vehicles[0];
  local flags = AIOrder.OF_FULL_LOAD_ANY | AIOrder.OF_NON_STOP_INTERMEDIATE;
  local back = kind == "freight" ? AIOrder.OF_NONE | AIOrder.OF_NON_STOP_INTERMEDIATE : flags;
  if (!AIOrder.AppendOrder(v, a, flags) || !AIOrder.AppendOrder(v, b, back))
    return OpexLayFail(r, "ORDER", AIError.GetLastError());
  if (AIOrder.GetOrderCount(v) != 2) return OpexLayFail(r, "ORDER", 0);
  r.built = 1;
  if (cloning && OpexLayMatches(v, spec, r.trainLength)) {
    OPEX_LAY_TRAINS.models[spec.key] <- { id = v, name = AIVehicle.GetName(v),
        length = r.trainLength, loco = r.locoLength, wagon = r.wagonLength };
  }
  return r;
}

if ("OpexHubOriginalExecute" in this) {
  ::OpexHubOriginalExecute = OpexExecuteRailPlanBatched;
} else {
  ::OpexExecuteRailPlan = OpexExecuteRailPlanBatched;
}
::OpexBuildTrains = OpexBuildTrainsBatched;
