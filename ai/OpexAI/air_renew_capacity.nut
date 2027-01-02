// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded only for grouped renewal. Reuse its visit, cash checks, groups and
// delayed events. Quotes and observed capacities live for one visit only.
const CAPACITY_SHUTTLE_MIN_DEPARTURES = 2;
const CAPACITY_SHUTTLE_PREVIOUS_YEAR_AGE = 1;
OPEX_RENEW_CAPACITY <- null;

function OpexRenewCapacityDemand(line, catalog, skipUnknown = false)
{
  local ctx = OPEX_RENEW_CAPACITY;
  local quote = ctx.demand(line, catalog, skipUnknown);
  if (quote == null || !line.vehicles.len() || (("cargo" in line) && line.cargo != catalog.paxCargo)) return quote;
  if (!OpexAirTownShuttleDue(line) || !("distance" in line) || line.distance <= 0) return quote;
  local a = OpexAirTownShuttleKey(line, false);
  local b = OpexAirTownShuttleKey(line, true);
  if (!(a in ctx.before) || !(b in ctx.before)) return quote;
  // A completed or pending part of the last batch fixes its target.
  local old = null;
  local remaining = 0;
  local target = line.refleetEngine;
  local revenue = 0.0;
  local sale = null;
  local vehicle = AIVehicle;
  local book = OPEX_IDLE.book;
  foreach (id in line.vehicles) {
    if (!vehicle.IsValidVehicle(id) || vehicle.GetState(id) == vehicle.VS_CRASHED
        || (ctx.retiring != null && id in ctx.retiring) || id in book.released
        || (("airMailAction" in line) && line.airMailAction.vehicle == id)) return quote;
    local model = vehicle.GetEngineType(id);
    if (id in book.pending || OpexRenewPending(id)) {
      if (!(id in book.pending) || AIGroup.GetEngineReplacement(vehicle.GetGroupID(id), model) != target) return quote;
      continue;
    }
    if (model == target && ctx.mixed) {
      // A replacement may be our only witness after a reload.
      if (!(model in ctx.caps)) ctx.caps.rawset(model, { pax = vehicle.GetCapacity(id, catalog.paxCargo),
          mail = vehicle.GetCapacity(id, catalog.mailCargo) });
      continue;
    }
    if (old == null) {
      old = model;
      if (!(old in ctx.caps)) ctx.caps.rawset(old, { pax = vehicle.GetCapacity(id, catalog.paxCargo),
          mail = vehicle.GetCapacity(id, catalog.mailCargo) });
    }
    if (model != old || vehicle.GetAge(id) < ctx.age) return quote;
    remaining++;
    revenue += vehicle.GetProfitLastYear(id);
    local value = vehicle.GetCurrentValue(id);
    if (sale == null || value < sale) sale = value;
  }
  if (!remaining) return quote;
  local partial = remaining != line.vehicles.len();
  local ends = [ctx.before[a], ctx.before[b]];
  local seats = ctx.caps[old];
  local pax = 0;
  local mail = 0;
  local paxFull = 0;
  local mailFull = 0;
  foreach (side in ends) {
    if (side.n < CAPACITY_SHUTTLE_MIN_DEPARTURES || side.room[0] != seats.pax * side.n || side.room[1] != seats.mail * side.n) return quote;
    pax += side.load[0];
    mail += side.load[1];
    if (side.room[0] > 0 && side.load[0] == side.room[0]) paxFull += side.n;
    if (side.room[1] > 0 && side.load[1] == side.room[1]) mailFull += side.n;
  }
  if (!paxFull && !mailFull) return quote;
  if (!AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return quote;
  local typeA = AIAirport.GetAirportType(line.stationA);
  local typeB = AIAirport.GetAirportType(line.stationB);
  if (!OpexAirTypeKnown(typeA) || !OpexAirTypeKnown(typeB)) return quote;
  local choices = catalog.airPlaneChoicesByAirport;
  if (choices == null || !(typeA in choices) || choices[typeA] == null) return quote;
  local engines = AIEngine;
  local speed = engines.GetMaxSpeed(old);
  local running = engines.GetRunningCost(old);
  revenue += running * remaining;
  if (revenue <= 0) return quote;
  if (sale < 0) sale = 0;
  local trip = OpexAirTripModel(speed, seats.pax, line.distance, old, typeA);
  local days = OpexCeilDiv(trip.oneWayDays, 1);
  local fare = AICargo.GetCargoIncome(catalog.paxCargo, line.distance, days);
  local postage = AICargo.GetCargoIncome(catalog.mailCargo, line.distance, days);
  local weight = pax.tofloat() * fare + mail.tofloat() * postage;
  if (fare <= 0 || postage <= 0 || weight <= 0) return quote;
  local unit = revenue / weight / remaining;
  local best = null;
  foreach (plane in choices[typeA]) {
    local engine = plane.id;
    if ((partial && engine != target) || engine == old || plane.speed != speed || !(engine in ctx.caps)) continue;
    local cap = ctx.caps[engine];
    if (cap.pax < seats.pax || cap.mail < seats.mail) continue;
    local extra = (cap.pax - seats.pax).tofloat() * paxFull * fare
        + (cap.mail - seats.mail).tofloat() * mailFull * postage;
    if (extra <= 0 || !engines.IsValidEngine(engine) || !engines.IsBuildable(engine)
        || !OpexAirAirportAcceptsPlane(typeA, plane.planeType)
        || !OpexAirAirportAcceptsPlane(typeB, plane.planeType)
        || !OpexAirPlaneInRange(plane, line.distance)
        || !engines.CanRefitCargo(engine, catalog.paxCargo)) continue;
    // The least valuable aircraft gives a conservative net purchase price.
    local capital = engines.GetPrice(engine) - sale;
    if (capital < 0) capital = 0;
    local delta = unit * extra;
    local cost = engines.GetRunningCost(engine) - running;
    local years = OpexAirPlaneLifeYears(plane);
    local profit = delta - cost - capital.tofloat() / years;
    if (profit <= 0 || (best != null && (profit < best.profit
        || (profit == best.profit && engine >= best.engine)))) continue;
    best = { engine = engine, profit = profit, delta = delta, cost = cost, years = years, old = old, pax = cap.pax, mail = cap.mail };
  }
  if (best == null || ctx.purse == null) return quote;
  // Zero claims no mail revenue and cannot shrink the old hold (also zero).
  if (best.mail > 0 && OpexRenewCapacityHold(ctx, best.engine, catalog) != best.mail) return quote;
  // Budget the whole group once. The payer still checks live cash at dispatch.
  if (!(best.engine in ctx.reserve)) ctx.reserve.rawset(best.engine, OpexRenewReserve(ctx.cache, best.engine));
  if (ctx.purse - ctx.reserve[best.engine] < engines.GetPrice(best.engine) * remaining) return quote;
  if (DECISION_LOG) OpexDecide("AIR_RENEW_CAPACITY", "line=" + line.lineId + " old=" + old
      + " target=" + best.engine + " pax_full=" + paxFull + " mail_full=" + mailFull
      + " delta=" + best.delta + " profit=" + best.profit);
  if (quote == line) quote = clone line;
  quote.rawset("capacityOffer", best);
  return quote;
}

function OpexRenewCapacityEngine(line, catalog)
{
  if (line != null && "capacityOffer" in line) return line.capacityOffer.engine;
  return OPEX_RENEW_CAPACITY.choose(line, catalog);
}

// A mail refit would measure a dedicated freighter. Check the secondary
// hold on a passenger aircraft instead, once per visit for all models.
function OpexRenewCapacityHold(ctx, engine, catalog)
{
  if (ctx.holds == null) {
    local holds = {};
    local vehicle = AIVehicle;
    local aircraft = AIVehicleList();
    aircraft.Valuate(AIVehicle.GetVehicleType);
    aircraft.KeepValue(vehicle.VT_AIR);
    local paxCargo = catalog.paxCargo;
    local mailCargo = catalog.mailCargo;
    foreach (id, unused in aircraft) {
      if (!vehicle.IsValidVehicle(id) || vehicle.GetCapacity(id, paxCargo) <= 0) continue;
      local model = vehicle.GetEngineType(id);
      local mail = vehicle.GetCapacity(id, mailCargo);
      if (model in holds && holds[model] != mail) mail = -1;
      holds.rawset(model, mail);
    }
    ctx.holds = holds;
  }
  return engine in ctx.holds ? ctx.holds[engine] : -1;
}

function OpexRenewCapacityProject(line, v, engine, catalog, hangar, kDec = -1)
{
  local ctx = OPEX_RENEW_CAPACITY;
  if (!("capacityOffer" in line)) {
    // Guard only the aircraft bought since an upgrade order on this line, until
    // offers may replace them in turn. Renew any other one as without this module.
    if (!("capacityUpgrade" in line)) return ctx.project(line, v, engine, catalog, hangar, kDec);
    local age = AIVehicle.GetAge(v);
    if (age >= ctx.age || age > ctx.today - line.capacityUpgrade) return ctx.project(line, v, engine, catalog, hangar, kDec);
    // Do not immediately undo an upgrade while the smaller model would
    // still saturate at the measured load on either end.
    local old = AIVehicle.GetEngineType(v);
    if ((!("cargo" in line) || line.cargo == catalog.paxCargo)
        && AIEngine.GetMaxSpeed(old) == AIEngine.GetMaxSpeed(engine)) {
      local pax = AIVehicle.GetBuildWithRefitCapacity(hangar, engine, catalog.paxCargo);
      local now = old in ctx.caps ? ctx.caps[old] : { pax = AIVehicle.GetCapacity(v, catalog.paxCargo),
          mail = AIVehicle.GetCapacity(v, catalog.mailCargo) };
      if (pax <= 0 || now.pax <= 0 || now.mail < 0) return null;
      local mail = now.mail > 0 ? OpexRenewCapacityHold(ctx, engine, catalog) : 0;
      // A new model has no witness yet. Require a strict seat gain in that case.
      if (mail < 0) {
        if (pax <= now.pax) return null;
        mail = now.mail;
      }
      if (now.pax > pax || now.mail > mail) {
        // Only the decision log keeps sampling a completed line. Treat it as
        // unsampled so that the order never depends on the log.
        if (!OpexAirTownShuttleDue(line)) return null;
        foreach (endB in [false, true]) {
          local key = OpexAirTownShuttleKey(line, endB);
          if (!(key in ctx.before)) return null;
          local side = ctx.before[key];
          if (side.n < CAPACITY_SHUTTLE_MIN_DEPARTURES
              || (now.pax > pax && side.load[0] >= pax * side.n)
              || (now.mail > mail && side.load[1] > 0 && side.load[1] >= mail * side.n)) return null;
        }
      }
    }
    return ctx.project(line, v, engine, catalog, hangar, kDec);
  }
  local offer = line.capacityOffer;
  if (engine != offer.engine || AIVehicle.GetEngineType(v) != offer.old
      || AIVehicle.GetBuildWithRefitCapacity(hangar, engine, catalog.paxCargo) != offer.pax) return null;
  local sale = AIVehicle.GetCurrentValue(v);
  local capital = AIEngine.GetPrice(engine) - (sale > 0 ? sale : 0);
  if (capital < 0) capital = 0;
  // Revenue already uses this line's realised earnings.
  return OpexEstimVProject("air", offer.delta, offer.cost, capital.tofloat() / offer.years,
      capital, kDec, { flotte = offer.delta });
}

function OpexRenewCapacityVisit(ym, previous, cache, stats)
{
  if (!(AIR_TOWN_SHUTTLE & 1) || this._catalog == null
      || this._catalog.mailCargo < 0)
    return this._renewBeforeCapacity(ym, previous, cache, stats);
  local today = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(today);
  local before = OPEX_AIR_TOWN_SHUTTLE.year == year ? OPEX_AIR_TOWN_SHUTTLE.before : {};
  local ctx = { demand = OpexRenewDemand, choose = OpexAirBestEngineForLine, project = OpexEstimAirRenewProject,
      caps = clone OPEX_AIR_ENGINE_CAP_OBSERVED,
      retiring = this._vehiclesToRetire, reserve = {}, cache = cache, purse = null,
      offers = before.len() > 0 && !OpexModeVehicleRoom("air", 1),
      before = before, holds = null, mixed = false,
      today = today, age = today - AIDate.GetDate(year - CAPACITY_SHUTTLE_PREVIOUS_YEAR_AGE, 1, 1) };
  ::OPEX_RENEW_CAPACITY = ctx;
  local result = null;
  try {
    result = this._renewCapacityBatches(ym, previous, cache, stats);
  } catch (err) {
    ::OPEX_RENEW_CAPACITY = null;
    throw err;
  }
  ::OPEX_RENEW_CAPACITY = null;
  return result;
}

OpexAI._renewBeforeCapacity <- OpexAI._renewVisit;
OpexAI._renewVisit <- OpexRenewCapacityVisit;

// Compare capacity changes for a group of aircraft before placing replacement orders.
function OpexRenewCapacityBatches(ym, previous, cache, stats)
{
  local quota = previous > 0 && ym > previous ? ym - previous : 1;
  this._lastAirRenewalReviewMonth = ym;
  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  local logVisit = DECISION_LOG;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local purse = OpexIdlePurse(this);
  local ctx = OPEX_RENEW_CAPACITY;
  ctx.purse = purse;
  if (this._lines == null || this._catalog == null) return true;

  // Only the diagnostic needs a full quote on a blocked visit.
  if (!logVisit && (cashStop || purse == null || purse <= 0)) return true;
  local book = OPEX_IDLE.book;
  local groups = book.groups;
  local pending = book.pending;
  local released = book.released;
  local reserved = book.reserved;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  local batches = [];
  local count = 0;
  local cost = 0;
  local retiring = this._vehiclesToRetire;
  local catalog = this._catalog;
  local only = OpexRenewOnlyModel(catalog);
  local kDec = OpexComputeDiscountFactor().K_dec;
  if (logVisit && AIR_RENEW_FORECAST) OPEX_IDLE.noForecast = 0;
  local demand = ctx.offers ? OpexRenewCapacityDemand : ctx.demand;
  local choose = ctx.offers ? OpexRenewCapacityEngine : ctx.choose;
  local projectFor = OpexRenewCapacityProject;
  // Read live values for each quote.
  local vehicle = AIVehicle;
  local engine = AIEngine;
  local airportApi = AIAirport;
  foreach (line in this._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;


    if (logVisit) stats.examined += line.vehicles.len();
    local different = only == null;
    local lineProfit = 0;
    ctx.mixed = false;
    foreach (v in line.vehicles) {
      if (!vehicle.IsValidVehicle(v)) continue;
      lineProfit += vehicle.GetProfitLastYear(v);
      local model = vehicle.GetEngineType(v);
      if (model != line.refleetEngine) ctx.mixed = true;
      if (!different && model != only) different = true;
    }
    /* Ligne rentable requise */
    if (lineProfit <= 0) continue;
    if (work != null && work.lineId == line.lineId) continue;
    if (!different) {
      if (logVisit && AIR_RENEW_FORECAST && OpexAirRenewForecast(line) <= 0) OPEX_IDLE.noForecast++;
      continue;
    }
    local quote = demand(line, catalog, true);
    if (quote == null) continue;
    if (logVisit) stats.quoted++;
    local target = choose(quote, catalog);
    if (target == null || !engine.IsBuildable(target)) continue;
    local airport = ("originA" in line) && airportApi.IsAirportTile(line.originA) ? line.originA : line.stationA;
    local hangar = airportApi.GetHangarOfAirport(airport);
    if (!AIMap.IsValidTile(hangar) || !airportApi.IsHangarTile(hangar)) continue;
    local price = engine.GetPrice(target);
    if (price <= 0) continue;
    local batch = { capacity = "capacityOffer" in quote, line = line, target = target, price = price, score = 0, rank = batches.len(), offers = [] };
    foreach (rank, v in line.vehicles) {
      if (!vehicle.IsValidVehicle(v)) continue;
      if (retiring != null && (v in retiring)) continue;
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      if (v in pending || v in released || vehicle.GetState(v) == vehicle.VS_CRASHED) continue;
      local old = vehicle.GetEngineType(v);
      if (old == target) continue;
      local project = projectFor(quote, v, target, catalog, hangar, kDec);
      if (project == null || project.deltaP <= 0 || project.score <= 0) continue;
      if (logVisit && quote != line) {
        local initial = projectFor(line, v, target, catalog, hangar, kDec);
        OpexDecide("AIR_RENEW_QUOTE", "line=" + line.lineId + " veh=" + v + " initial="
            + (initial == null ? "none" : initial.deltaP) + " revised=" + project.deltaP);
      }
      batch.offers.append({ veh = v, old = old, project = project, score = project.score, rank = rank });
      if (project.score > batch.score) batch.score = project.score;
      if (logVisit) { count++; cost += price; }
    }
    if (batch.offers.len() > 0) batches.append(batch);
  }
  if (logVisit) stats.batches = batches.len();
  if (logVisit && AIR_RENEW_FORECAST) OpexDecide("AIR_RENEW_FORECAST", "skipped=" + OPEX_IDLE.noForecast);
  if (logVisit) OpexDecide("AIR_RENEW_VISIT", "profitable=" + count + " cost=" + cost
      + " reserved=" + reserved + " pending=" + pending.len() + " lines=" + batches.len()
      + " quota=" + (!ctx.offers && AIR_RENEW_BURST ? "all" : quota) + " cash_stop=" + cashStop);
  if (cashStop || purse == null || purse <= 0) return true;
  batches.sort(OpexRenewOrder);
  foreach (batch in batches) {
    if (quota <= 0) {
      if (!AIR_RENEW_BURST) break;
      if (batch.capacity) continue;
    }
    // A non-negative reserve cannot rescue an unaffordable order.
    // Avoid walking the whole company fleet for each remaining batch.
    local total = batch.capacity ? batch.price * batch.offers.len() : batch.price;
    if (purse < total) continue;
    local served = false;
    local threshold = OpexRenewReserve(cache, batch.target);
    if (purse < total + threshold) continue;
    batch.offers.sort(OpexRenewOrder);
    foreach (offer in batch.offers) {
      local v = offer.veh;
      if (purse < batch.price + threshold) break;
      if (OpexIdleAwaited(this, purse, offer.score)) continue;
      local prior = AIVehicle.GetGroupID(v);
      local group = OpexRenewGroup(groups, offer.old, batch.target, prior, cache);
      if (group == null) continue;
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetEngineType(v) != offer.old) continue;
      // Ranking and group commands can span ticks or even a month.
      local available = OpexIdlePurse(this);
      if (book != OPEX_IDLE.book || available == null) return true;
      if (available < (served ? batch.price : total) + threshold) continue;
      local age = logVisit ? AIVehicle.GetAge(v) : null;
      cache.tick = null;
      if (!MODE_AIR || !OpexModeAllowedByGame("air")) return true;
      if (!AIGroup.MoveVehicle(group, v)) continue;
      // Service leaves the plane running. A depot entry can finish during MoveVehicle.
      local sent = AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == group
          && (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
              || AIVehicle.SendVehicleToDepotForServicing(v));
      if (!sent && AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == group
          && AIVehicle.GetEngineType(v) == offer.old && AIGroup.MoveVehicle(prior, v)) {
        if (logVisit) OpexDecide("AIR_RENEW_SKIP", "reason=service veh=" + v);
        continue;
      }
      if (!served) {
        if (batch.capacity || batch.line.refleetEngine != batch.target) {
          OpexDropFleetProjection(this, batch.line);
          // Saved with the line: only an upgraded line guards its new aircraft.
          // Completing an exchange (same target) keeps the date of its first order.
          if (batch.capacity && (batch.line.refleetEngine != batch.target || !("capacityUpgrade" in batch.line)))
            batch.line.capacityUpgrade <- ctx.today;
        }
        served = true;
        batch.line.refleetEngine = batch.target;
      }
      pending[v] <- batch.price;
      book.reserved += batch.price;
      OpexIdleSpent(batch.price);
      purse -= batch.price;
      OpexEstimVLog("V252", batch.line.lineId, offer.project);
      if (logVisit) OpexDecide("AIR_RENEW_ORDER", "line=" + batch.line.lineId + " veh=" + v
          + " old=" + offer.old + " target=" + batch.target + " sent=" + sent + " purse=" + purse
          + " forecast=" + OpexAirRenewForecast(batch.line) + " age=" + age + " group=" + group);
    }
    if (served && (batch.capacity || !AIR_RENEW_BURST)) quota--;
  }
  return true;
}

OpexAI._renewCapacityBatches <- OpexRenewCapacityBatches;
