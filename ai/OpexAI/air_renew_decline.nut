// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bit 256 of air_renew_idle. CalcEngineReliability (engine.cpp) rises,
// plateaus, then falls. Only a fall from a witnessed peak proves decline.
OPEX_RENEW_DECLINE <- { top = {}, record = false };

function OpexRenewDeclineSeen(engine)
{
  local top = OPEX_RENEW_DECLINE.top;
  local now = AIEngine.GetReliability(engine);
  if ((engine in top) && now < top[engine]) return true;
  if (OPEX_RENEW_DECLINE.record) top[engine] <- now;
  return false;
}

// Reject ordinary quotes (including capacity fallback) before counting
// profitable offers or outstanding priority work.
function OpexRenewDeclineChoose(line, catalog)
{
  local target = OPEX_RENEW_DECLINE.choose(line, catalog);
  if (target == null || !AIEngine.IsBuildable(target)) return target;
  if (!OpexRenewDeclineSeen(target)) return target;
  if (DECISION_LOG) OpexDecide("AIR_RENEW_DECLINE", "line=" + line.lineId + " target=" + target
      + " rel=" + AIEngine.GetReliability(target) + " top=" + OPEX_RENEW_DECLINE.top[target]);
  return null;
}

// Read exactly the payer's opening balance. A second call could rebuild
// the book or cross a month. Later live checks use the original function.
function OpexRenewDeclinePurse(owner)
{
  local state = OPEX_RENEW_DECLINE;
  ::OpexIdlePurse = state.purse;
  local purse = OpexIdlePurse(owner);
  state.record = state.record && purse != null && purse > 0;
  return purse;
}

function OpexRenewDeclineBatches(ym, previous, cache, stats)
{
  if (OpexModeVehicleRoom("air", 1)) return this._declineVisitBase(ym, previous, cache, stats);
  local state = OPEX_RENEW_DECLINE;
  // A diagnostic visits lines even when the ordinary payer would stop.
  state.record = true;
  state.purse <- OpexIdlePurse;
  // Priority visits quote even when blocked, with or without the log.
  if (DECISION_LOG && !("_modelDirtyBase" in OpexAI && OPEX_RENEW_MODEL != null)) {
    state.record = !OPEX_AIR_RENEW_CASH_STOP;
    ::OpexIdlePurse = OpexRenewDeclinePurse;
  }
  state.choose <- OpexAirBestEngineForLine;
  ::OpexAirBestEngineForLine = OpexRenewDeclineChoose;
  local result = null;
  try {
    result = this._declineVisitBase(ym, previous, cache, stats);
  } catch (err) {
    ::OpexAirBestEngineForLine = state.choose;
    ::OpexIdlePurse = state.purse;
    throw err;
  }
  ::OpexAirBestEngineForLine = state.choose;
  ::OpexIdlePurse = state.purse;
  return result;
}

function OpexSaveDecline()
{
  local data = this._saveBeforeDecline();
  data.airRenewDecline <- clone OPEX_RENEW_DECLINE.top;
  return data;
}

function OpexLoadDecline(version, data)
{
  this._loadBeforeDecline(version, data);
  local top = {};
  OPEX_RENEW_DECLINE.top = top;
  if (typeof data != "table" || !("airRenewDecline" in data) || typeof data.airRenewDecline != "table") return;
  foreach (engine, value in data.airRenewDecline)
    if (typeof engine == "integer" && typeof value == "integer") top[engine] <- value;
}

OpexAI._saveBeforeDecline <- OpexAI.Save;
OpexAI.Save <- OpexSaveDecline;
OpexAI._loadBeforeDecline <- OpexAI.Load;
OpexAI.Load <- OpexLoadDecline;
OpexAI._declineVisitBase <- OpexAI._renewVisit;
OpexAI._renewVisit <- OpexRenewDeclineBatches;

// Account for declining aircraft models when estimating replacement demand.
function OpexRenewCapacityDemandDecline(line, catalog, skipUnknown = false)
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
    if (OpexRenewDeclineSeen(engine)) {
      if (DECISION_LOG) OpexDecide("AIR_RENEW_DECLINE", "line=" + line.lineId + " old=" + old + " target=" + engine
          + " rel=" + engines.GetReliability(engine) + " top=" + OPEX_RENEW_DECLINE.top[engine]);
      continue;
    }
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

if ("_renewBeforeCapacity" in OpexAI) ::OpexRenewCapacityDemand = OpexRenewCapacityDemandDecline;
