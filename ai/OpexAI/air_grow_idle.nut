// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded only for air_grow_idle. Same calendar rules as _resizeAirFleets:
// task_report publishes the previous year, so the first full year is seen two
// reports later. Only that wait AFTER growth may use the idle purse.
AIR_GROW_REPORTS <- 2;
AIR_GROW_DEAD_STREAK <- 2; // below-target refusal D in task_air
AIR_GROW_SMALL_LIMIT <- 4; // additional small-airport limit for idle growth only
OPEX_IDLE.served <- null;

function OpexGrowWaiting(line, pax, year, date, work)
{
  if (!("mode" in line) || line.mode != "air" || !("lastAirFleetYear" in line)
      || year - line.lastAirFleetYear >= AIR_GROW_REPORTS
      || !("targetAirPlanes" in line) || !("vehicles" in line) || line.vehicles == null) return false;
  local count = line.vehicles.len();
  if (count == 0 || count >= line.targetAirPlanes
      || ("vehCount" in line && line.vehCount != count)
      || !("cargo" in line) || line.cargo != pax
      || !("year" in line) || year - line.year < AIR_GROW_REPORTS
      || !("lastProfit" in line) || line.lastProfit <= 0
      || ("deadStreak" in line && line.deadStreak >= AIR_GROW_DEAD_STREAK)
      || ("scrapping" in line && line.scrapping) || ("needsRefleet" in line && line.needsRefleet)
      || ("airCrash" in line && line.airCrash.missing > 0)
      || ("airMailAction" in line && line.airMailAction.kind != "") || (work != null && work.lineId == line.lineId)) return false;
  local last = ("lastAirFleetDate" in line) ? line.lastAirFleetDate : (("buildDate" in line) ? line.buildDate : 0);
  return last <= 0 || date - last >= AIR_FLEET_CADENCE_DAYS;
}

function OpexGrowOffer(owner, line, index, kDec, floorScore = 0)
{
  local catalog = owner._catalog;
  local quote = OpexRenewQuote(line, catalog);
  if (quote == line) return null;
  local vehicle = AIVehicle;
  local groups = OPEX_IDLE.scan != null;
  foreach (v in line.vehicles) {
    if (!vehicle.IsValidVehicle(v) || vehicle.GetState(v) == vehicle.VS_CRASHED
        || (groups && OpexRenewPending(v))) return null;
  }
  local have = line.vehicles.len();
  local cap = OpexAirCadenceCap(line, catalog, owner._lines, index);
  local a = AIAirport.GetAirportType(line.stationA);
  local b = AIAirport.GetAirportType(line.stationB);
  if (a == AIAirport.AT_SMALL || b == AIAirport.AT_SMALL) cap = min(cap, AIR_GROW_SMALL_LIMIT);
  if (have + OpexAirMailCount(line) >= cap) return null;
  local neighbours = OpexAirHubNeighbourCount(line, index);
  local m = OpexAirMarginalNextPlane(quote, catalog, have, neighbours);
  if (m == null || m.profit <= 0) return null;
  local project = OpexProjectFromFleet({ line = quote, want = 1, planePrice = m.price,
      baseVehicles = have, v161BaseVehicles = have, v161DeltaR = m.revenue, v161DeltaE = m.running,
      v161DeltaA = m.amort, v161Profit = m.profit, v161Engine = m.engine,
      v161Source = m.source, v161Neighbours = neighbours });
  local score = OpexSelectRejectScore(project, kDec);
  // Equal scores keep the first line. Only a contender needs runway checks.
  if (score <= floorScore) return null;
  local plane = AIEngine.GetPlaneType(m.engine);
  if (!OpexAirAirportAcceptsPlane(a, plane) || !OpexAirAirportAcceptsPlane(b, plane)
      || !OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB, m.engine, owner._lines)) return null;
  return { line = line, engine = m.engine, score = score, price = m.price, profit = m.profit };
}

function OpexGrowVisit(owner, year)
{
  local purse = OpexIdlePurse(owner);
  if (purse == null || purse <= 0 || owner._catalog == null || owner._lines == null) return;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  // Leave the standing airport quote available. Only its actual commands
  // debit the purse. The quote is conservative during the exchange of planes.
  local works = work == null ? 0 : OpexAirUpgradeRest(work);
  local date = AIDate.GetCurrentDate();
  if (AIDate.GetYear(date) != year || (OPEX_IDLE.served != null
      && OPEX_IDLE.served.lastAirFleetYear == year
      && AIDate.GetMonth(OPEX_IDLE.served.lastAirFleetDate) == AIDate.GetMonth(date))) return;
  local month = OPEX_IDLE.month;
  local index = null;
  local kDec = OpexGetCachedDiscountFactor();
  local best = null;
  local floorScore = 0;
  local pax = owner._catalog.paxCargo;
  foreach (candidate in owner._lines) {
    if (!OpexGrowWaiting(candidate, pax, year, date, work)) continue;
    if (index == null) index = OpexAirBuildRoutesIndex(owner._lines);
    local offer = OpexGrowOffer(owner, candidate, index, kDec, floorScore);
    if (offer != null) { best = offer; floorScore = offer.score; }
  }
  if (best == null) return;
  local line = best.line;
  local before = line.vehicles.len();
  // A save between CloneVehicle and publication may already own the clone.
  local shared = AIVehicleList_SharedOrders(line.vehicles[0]);
  foreach (v in line.vehicles) shared.RemoveItem(v);
  if (!shared.IsEmpty()) return;
  while (best != null && OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1)) {
    local hangar = AIAirport.GetHangarOfAirport(line.stationA);
    local cost = OpexAirReinforcementCost(line, hangar, best.engine, best.price);
    purse = OpexIdlePurse(owner);
    if (month != OPEX_IDLE.month || purse == null || cost == null
        || purse < works + cost + OpexCityFeederCashReserve(best.engine)
        || OpexIdleAwaited(owner, purse, best.score)) break;
    OpexDropFleetProjection(owner, line);
    local costs = AIAccounting();
    // Null catalog keeps the quoted engine even with the legacy upgrade path.
    local grown = OpexGrowBaseAdd(line, null, owner._lines, best.engine);
    local paid = costs.GetCosts();
    OpexIdleSpent(paid);
    if (grown.added <= 0) break;
    line.vehCount <- line.vehicles.len();
    line.trains <- line.vehCount;
    line.lastAirFleetDate <- AIDate.GetCurrentDate();
    line.lastAirFleetYear <- AIDate.GetYear(line.lastAirFleetDate);
    OPEX_IDLE.served = line;
    if ("lastRevenue" in line) {
      line.c121MarginalBaselineProfit <- line.lastProfit;
      line.c121MarginalBaselineRevenue <- line.lastRevenue;
      line.c121MarginalBaselineVehicles <- before;
      line.c121MarginalObserveYear <- line.lastAirFleetYear + AIR_GROW_REPORTS;
    }
    OpexRecordCapexSpend("air", "vehBuy", paid);
    if (DECISION_LOG) OpexDecide("AIR_GROW_IDLE", "line=" + line.lineId + " total=" + line.vehCount
        + " cost=" + paid + " profit=" + best.profit + " score=" + best.score + " purse=" + OPEX_IDLE.purse);
    if (line.vehCount >= line.targetAirPlanes || month != OPEX_IDLE.month) break;
    best = OpexGrowOffer(owner, line, index, kDec);
  }
}

// At target the ordinary stock rule can otherwise buy again after seven days.
function OpexGrowOrdinary(line, catalog = null, lines = null, forcedEngine = null)
{
  if (OPEX_IDLE.served == line && !("airCrash" in line && line.airCrash.missing > 0)) {
    local now = AIDate.GetCurrentDate();
    if (line.lastAirFleetYear == AIDate.GetYear(now) && AIDate.GetMonth(line.lastAirFleetDate) == AIDate.GetMonth(now))
      return { added = 0, reason = "ALREADY_GROWN" };
  }
  return OpexGrowBaseAdd(line, catalog, lines, forcedEngine);
}

function OpexGrowRenew(task, year)
{
  local stopped = OPEX_AIR_RENEW_CASH_STOP;
  local reviewed = this._growBaseRenew(task, year);
  if (reviewed && !stopped && MODE_AIR) OpexGrowVisit(this, year);
  return reviewed;
}

OpexAI._growBaseRenew <- OpexAI._dispatchAirFleetRenew;
OpexAI._dispatchAirFleetRenew <- OpexGrowRenew;
::OpexGrowBaseAdd <- OpexAirAddPlane;
::OpexAirAddPlane = OpexGrowOrdinary;

// The saved ID refers to the published line, never to a stale projection.
function OpexGrowReconcile()
{
  local result = this._growBaseReconcile();
  if (OPEX_IDLE.served != null) {
    local line = this._findLineById(OPEX_IDLE.served.lineId);
    OPEX_IDLE.served = line != null && "lastAirFleetYear" in line && "lastAirFleetDate" in line ? line : null;
  }
  return result;
}
OpexAI._growBaseReconcile <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexGrowReconcile;

// Generated by sweeps/ops_lean_generate.py
function OpexShortlistOffer(owner, line, shortlist, kDec, floorScore = 0)
{
  local catalog = owner._catalog;
  local quote = OpexRenewQuote(line, catalog);
  if (quote == line) return null;
  local vehicle = AIVehicle;
  local groups = OPEX_IDLE.scan != null;
  foreach (v in line.vehicles) {
    if (!vehicle.IsValidVehicle(v) || vehicle.GetState(v) == vehicle.VS_CRASHED
        || (groups && OpexRenewPending(v))) return null;
  }
  local have = line.vehicles.len();
  // Only a healthy fleet with matched stock needs the routes index.
  if (shortlist.routes == null) shortlist.routes = OpexAirBuildRoutesIndex(owner._lines);
  local index = shortlist.routes;
  local neighbours = OpexAirHubNeighbourCount(line, index);
  local m = OpexAirMarginalNextPlane(quote, catalog, have, neighbours);
  if (m == null || m.profit <= 0) return null;
  local project = OpexProjectFromFleet({ line = quote, want = 1, planePrice = m.price,
      baseVehicles = have, v161BaseVehicles = have, v161DeltaR = m.revenue, v161DeltaE = m.running,
      v161DeltaA = m.amort, v161Profit = m.profit, v161Engine = m.engine,
      v161Source = m.source, v161Neighbours = neighbours });
  local score = OpexSelectRejectScore(project, kDec);
  // Equal scores keep the first line. Only a contender needs runway checks.
  if (score <= floorScore) return null;
  local cap = OpexAirCadenceCap(line, catalog, owner._lines, index);
  local a = AIAirport.GetAirportType(line.stationA);
  local b = AIAirport.GetAirportType(line.stationB);
  if (a == AIAirport.AT_SMALL || b == AIAirport.AT_SMALL) cap = min(cap, AIR_GROW_SMALL_LIMIT);
  if (have + OpexAirMailCount(line) >= cap) return null;
  local plane = AIEngine.GetPlaneType(m.engine);
  if (!OpexAirAirportAcceptsPlane(a, plane) || !OpexAirAirportAcceptsPlane(b, plane)
      || !OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB, m.engine, owner._lines)) return null;
  return { line = line, engine = m.engine, score = score, price = m.price, profit = m.profit };
}

function OpexShortlistVisit(owner, year)
{
  local purse = OpexIdlePurse(owner);
  if (purse == null || purse <= 0 || owner._catalog == null || owner._lines == null) return;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  // Leave the standing airport quote available. Only its actual commands
  // debit the purse. The quote is conservative during the exchange of planes.
  local works = work == null ? 0 : OpexAirUpgradeRest(work);
  local date = AIDate.GetCurrentDate();
  if (AIDate.GetYear(date) != year || (OPEX_IDLE.served != null
      && OPEX_IDLE.served.lastAirFleetYear == year
      && AIDate.GetMonth(OPEX_IDLE.served.lastAirFleetDate) == AIDate.GetMonth(date))) return;
  local month = OPEX_IDLE.month;
  local shortlist = { routes = null };
  local kDec = OpexGetCachedDiscountFactor();
  local best = null;
  local floorScore = 0;
  local pax = owner._catalog.paxCargo;
  foreach (candidate in owner._lines) {
    if (!OpexGrowWaiting(candidate, pax, year, date, work)) continue;
    local offer = OpexShortlistOffer(owner, candidate, shortlist, kDec, floorScore);
    if (offer != null) { best = offer; floorScore = offer.score; }
  }
  if (best == null) return;
  local index = shortlist.routes;
  local line = best.line;
  local before = line.vehicles.len();
  // A save between CloneVehicle and publication may already own the clone.
  local shared = AIVehicleList_SharedOrders(line.vehicles[0]);
  foreach (v in line.vehicles) shared.RemoveItem(v);
  if (!shared.IsEmpty()) return;
  while (best != null && OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1)) {
    local hangar = AIAirport.GetHangarOfAirport(line.stationA);
    local cost = OpexAirReinforcementCost(line, hangar, best.engine, best.price);
    purse = OpexIdlePurse(owner);
    if (month != OPEX_IDLE.month || purse == null || cost == null
        || purse < works + cost + OpexCityFeederCashReserve(best.engine)
        || OpexIdleAwaited(owner, purse, best.score)) break;
    OpexDropFleetProjection(owner, line);
    local costs = AIAccounting();
    // Null catalog keeps the quoted engine even with the legacy upgrade path.
    local grown = OpexGrowBaseAdd(line, null, owner._lines, best.engine);
    local paid = costs.GetCosts();
    OpexIdleSpent(paid);
    if (grown.added <= 0) break;
    line.vehCount <- line.vehicles.len();
    line.trains <- line.vehCount;
    line.lastAirFleetDate <- AIDate.GetCurrentDate();
    line.lastAirFleetYear <- AIDate.GetYear(line.lastAirFleetDate);
    OPEX_IDLE.served = line;
    if ("lastRevenue" in line) {
      line.c121MarginalBaselineProfit <- line.lastProfit;
      line.c121MarginalBaselineRevenue <- line.lastRevenue;
      line.c121MarginalBaselineVehicles <- before;
      line.c121MarginalObserveYear <- line.lastAirFleetYear + AIR_GROW_REPORTS;
    }
    OpexRecordCapexSpend("air", "vehBuy", paid);
    if (DECISION_LOG) OpexDecide("AIR_GROW_IDLE", "line=" + line.lineId + " total=" + line.vehCount
        + " cost=" + paid + " profit=" + best.profit + " score=" + best.score + " purse=" + OPEX_IDLE.purse);
    if (line.vehCount >= line.targetAirPlanes || month != OPEX_IDLE.month) break;
    best = OpexGrowOffer(owner, line, index, kDec);
  }
}
const OPS_GROW_SHORTLIST = 2048;
if (OPS_LEAN & OPS_GROW_SHORTLIST) ::OpexGrowVisit = OpexShortlistVisit;
