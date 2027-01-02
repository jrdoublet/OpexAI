// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// One expansion, including the demand and shuttle wrappers. No command
// between CentreSpend and Build. Never reuse the quote for the next bus.
OPEX_FEEDER_BUY <- null;
OpexBeforeFeederAdd <- OpexCityFeederCentreAddVehicle;
function OpexFeederAdd(owner, line, year, action, reason, mark)
{
  local previous = OPEX_FEEDER_BUY;
  ::OPEX_FEEDER_BUY = { line = line, engine = null, operating = null };
  local result;
  try {
    result = OpexBeforeFeederAdd(owner, line, year, action, reason, mark);
  } catch (err) {
    ::OPEX_FEEDER_BUY = previous;
    throw err;
  }
  ::OPEX_FEEDER_BUY = previous;
  return result;
}

// Build needs the exact amount even if an upper bound would suffice here.
function OpexFeederQuote(owner, engine, quote, completing = false, score = null)
{
  local buy = OPEX_FEEDER_BUY;
  if (buy == null || DECISION_LOG || !OPEX_CITY_FEEDER_CENTRE.spending
      || !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1))
    return ::OpexCityFeederCanSpend(owner, engine, quote, completing, score);
  local priority = OpexCityFeederPriorityCapital(owner, completing, score);
  local cash = OpexAvailableCapital();
  if (quote < 0 || cash < priority + quote) return false;
  buy.engine = engine;
  buy.date <- AIDate.GetCurrentDate();
  buy.operating = OpexCityFeederCashReserve(engine);
  return buy.operating >= 0 && cash >= priority + buy.operating + quote;
}
OPEX_FEEDER_QUOTE <- { OpexCityFeederCanSpend = OpexFeederQuote };
::OpexCityFeederCentreSpend = OpexCityFeederCentreSpend.bindenv(OPEX_FEEDER_QUOTE);
::OpexCityFeederCentreAddVehicle = OpexFeederAdd;

// CmdCloneVehicle copies group, service settings and cargo subtype.
// OpexAI leaves road service intervals and vehicle names at their defaults.
// A multi-part refit cannot be proved from aggregate capacity.
function OpexFeederTemplate(line, plan, checked, capacity, srcFlags, hubFlags)
{
  local engine = checked.engine.id;
  if (line.lineId != plan.existingFeederId || line.cargo != plan.cargo
      || line.stationA != plan.sourceStop || line.stationB != plan.hubStop
      || AIEngine.IsArticulated(engine)) return null;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
        || AIVehicle.GetEngineType(v) != engine || AIVehicle.GetGroupID(v) != AIGroup.GROUP_DEFAULT
        || AIVehicle.GetCapacity(v, plan.cargo) != capacity || AIOrder.GetOrderCount(v) != 2) continue;
    if (AIOrder.IsGotoStationOrder(v, 0) && AIOrder.IsGotoStationOrder(v, 1)
        && AIOrder.GetOrderFlags(v, 0) == srcFlags && AIOrder.GetOrderFlags(v, 1) == hubFlags
        && AIOrder.GetOrderRefit(v, 0) == AICargo.CT_NO_REFIT
        && AIOrder.GetOrderRefit(v, 1) == AICargo.CT_NO_REFIT
        && AIStation.GetStationID(AIOrder.GetOrderDestination(v, 0)) == checked.sourceStation
        && AIStation.GetStationID(AIOrder.GetOrderDestination(v, 1)) == checked.hubStation) return v;
  }
  return null;
}

function OpexFeederBuy(catalog, lines, plan, classifyTown = null,
    optIn = false, maxSpend = 0, cashReserve = -1)
{
  if (plan == null || !("cityFeeder" in plan) || !plan.cityFeeder || !("centre" in plan)
      || !plan.centre || !optIn || maxSpend != 0 || cashReserve != -1
      || !("recoveryTicket" in plan) || plan.recoveryTicket == null
      || DECISION_LOG || !OPEX_CITY_FEEDER_CENTRE.spending)
    return OpexBeforeFeederBuy(catalog, lines, plan, classifyTown, optIn, maxSpend, cashReserve);
  local result = { ok = false, reason = "DISABLED", vehicle = null,
      sourceStation = -1, hubStation = -1, parentLine = -1, actualCost = 0 };
  if (!OpexCityFeederEnabled()) return result;
  local checked = OpexCityFeederValidate(catalog, lines, plan);
  if (!checked.ok) {
    result.reason = checked.reason;
    return result;
  }
  local owner = plan.cityOwner;
  local cargo = plan.cargo;
  local engine = checked.engine.id;
  local score = ("fundScore" in plan) ? plan.fundScore : null;
  local buy = ("existingFeederId" in plan) ? OPEX_FEEDER_BUY : null;
  local operating = buy != null && buy.engine == engine && buy.date == AIDate.GetCurrentDate()
      ? buy.operating : OpexCityFeederCashReserve(engine);
  local reserve = operating + OpexCityFeederPriorityCapital(owner, true, score);
  if (OPEX_FEEDER_DELIVERIES) foreach (pending in lines) {
    if (pending == null || !("feederDelivery" in pending)) continue;
    if (pending.cargo == cargo && pending.sourceTownId == plan.townId
        && pending.feederDelivery.source == checked.sourceStation
        && pending.feederDelivery.hub == checked.hubStation) {
      result.reason = "PENDING";
      return result;
    }
  }
  result.sourceStation = checked.sourceStation;
  result.hubStation = checked.hubStation;
  result.parentLine = checked.parentLine;
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) {
    result.reason = "NO_SLOT";
    return result;
  }
  local cap = OPEX_AIRPORT_FEEDER_MAX_SPEND;
  local price = AIEngine.GetPrice(engine);
  if (price <= 0 || price > cap || OpexAvailableCapital() - price < reserve) {
    result.reason = "CASH";
    return result;
  }
  local capacity = AIVehicle.GetBuildWithRefitCapacity(plan.depot, engine, cargo);
  if (capacity <= 0) {
    result.reason = "REFIT";
    return result;
  }
  // Validate already admitted the expansion. Opening can have a waiting gate.
  if (operating < 0 || (!("existingFeederId" in plan)
      && !OpexCityFeederAdmission(catalog, lines, plan, checked.sourceStation, owner))) {
    result.reason = "CITY_RECHECK";
    return result;
  }
  local srcFlags = AIOrder.OF_NON_STOP_INTERMEDIATE | AIOrder.OF_FULL_LOAD_ANY;
  local hubFlags = AIOrder.OF_TRANSFER | AIOrder.OF_NO_LOAD | AIOrder.OF_NON_STOP_INTERMEDIATE;
  local model = buy == null ? null
      : OpexFeederTemplate(buy.line, plan, checked, capacity, srcFlags, hubFlags);
  local costs = AIAccounting();
  local recovery = plan.recoveryTicket;
  local receipt = { vehicle = null, engine = engine, hangar = plan.depot,
      shared = false, city = true, centre = true, hub = checked.hubStation,
      source = checked.sourceStation, route = checked.parentLine, price = price,
      roadType = catalog.roadType, production = plan.production.tointeger(),
      quote = ("scoreQuote" in plan) ? plan.scoreQuote.tointeger() : price };
  if (!("existingFeederId" in plan)) {
    receipt.parentMode <- plan.parentMode;
    receipt.residual <- plan.residual.tointeger();
    receipt.load <- plan.parentStats.load.tointeger();
    receipt.cap <- plan.parentStats.cap.tointeger();
  }
  OpexSaveProjectionDrop(owner, recovery);
  ::OPEX_BUY_PENDING <- { receipt = receipt, fleet = AIVehicleList(), costs = costs };
  recovery.feederDelivery <- receipt;
  local bus = null;
  if (model != null) {
    receipt.copied <- true;
    bus = AIVehicle.CloneVehicle(plan.depot, model, false);
    if (!AIVehicle.IsValidVehicle(bus)) {
      delete receipt.copied;
      model = null;
    }
  }
  if (model == null) bus = AIVehicle.BuildVehicleWithRefit(plan.depot, engine, cargo);
  if (!AIVehicle.IsValidVehicle(bus)) {
    delete recovery.feederDelivery;
    ::OPEX_BUY_PENDING = null;
    result.reason = "BUILD_BUS";
    return result;
  }
  result.vehicle = bus;
  receipt.unit <- AIVehicle.GetUnitNumber(bus);
  receipt.vehicle = bus;
  ::OPEX_BUY_PENDING = null;
  if ("before" in receipt) delete receipt.before;
  if ("copied" in receipt) delete receipt.copied;
  recovery.vehicle = bus;
  recovery.vehicles = [bus];
  recovery.recoveryEngine = AIVehicle.GetEngineType(bus);
  result.actualCost = costs.GetCosts();
  receipt.price = result.actualCost;
  local valid = AIVehicle.IsStoppedInDepot(bus)
      && AIVehicle.GetVehicleType(bus) == AIVehicle.VT_ROAD
      && AIVehicle.GetCapacity(bus, cargo) > 0
      && AIRoad.RoadVehHasPowerOnRoad(AIVehicle.GetRoadType(bus), catalog.roadType)
      && result.actualCost <= cap && OpexAvailableCapital() >= reserve
      && AIOrder.AreOrderFlagsValid(plan.sourceStop, srcFlags)
      && AIOrder.AreOrderFlagsValid(plan.hubStop, hubFlags)
      && (model != null || (AIOrder.AppendOrder(bus, plan.sourceStop, srcFlags)
          && AIOrder.AppendOrder(bus, plan.hubStop, hubFlags)))
      && AIOrder.GetOrderCount(bus) == 2
      && AIStation.GetStationID(AIOrder.GetOrderDestination(bus, 0)) == result.sourceStation
      && AIStation.GetStationID(AIOrder.GetOrderDestination(bus, 1)) == result.hubStation
      && (AIOrder.GetOrderFlags(bus, 0) & AIOrder.OF_NO_LOAD) == 0
      && (AIOrder.GetOrderFlags(bus, 1) & AIOrder.OF_TRANSFER) != 0
      && (AIOrder.GetOrderFlags(bus, 1) & AIOrder.OF_NO_LOAD) != 0;
  if (!valid || !AIVehicle.StartStopVehicle(bus)) {
    delete recovery.feederDelivery;
    result.reason = "ORDERS_OR_START";
    if (AIVehicle.IsStoppedInDepot(bus) && AIVehicle.SellVehicle(bus)) result.vehicle = null;
    else {
      AIVehicle.SendVehicleToDepot(bus);
      result.reason = "PENDING_SELL";
    }
    result.actualCost = costs.GetCosts();
    recovery.vehicle = result.vehicle;
    recovery.vehicles = result.vehicle != null ? [result.vehicle] : [];
    recovery.recoveryEngine = result.vehicle != null ? AIVehicle.GetEngineType(result.vehicle) : -1;
    return result;
  }
  result.ok = true;
  result.reason = "OK";
  return result;
}

// Keep SlotFirst outside the purchase, including its failure prefix.
if ("OpexAirportFeederBuildBeforeSlot" in this) {
  ::OpexBeforeFeederBuy <- OpexAirportFeederBuildBeforeSlot;
  ::OpexAirportFeederBuildBeforeSlot = OpexFeederBuy;
} else {
  ::OpexBeforeFeederBuy <- OpexAirportFeederBuild;
  ::OpexAirportFeederBuild = OpexFeederBuy;
}

// Keep the first refresh even for a stale catalogue. The only edits up
// to publication are a road ticket, its removal and the new road vehicle.
function OpexFeederRefreshStations(lines)
{
  local buy = OPEX_FEEDER_BUY;
  if (buy != null && ("refreshed" in buy) && buy.refreshed == lines) return;
  OpexBeforeFeederRefresh(lines);
  if (buy != null) buy.refreshed <- lines;
}
if ("OpexAirCatalogRefreshStations" in this) {
  ::OpexBeforeFeederRefresh <- OpexAirCatalogRefreshStations;
  ::OpexAirCatalogRefreshStations = OpexFeederRefreshStations;
}
