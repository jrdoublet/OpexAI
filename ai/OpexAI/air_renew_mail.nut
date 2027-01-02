// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bit 4096. AutoReplace can refit even at the fleet limit, where an
// AITestMode purchase cannot. Standard aircraft, OpenTTD 15.3:
// table/pricebase.h, economy.cpp, table/engines.h MA, GetRefitCost.
function OpexRenewMailRefit()
{
  local level = AIGameSettings.GetValue("difficulty.construction_cost");
  const AIRCRAFT_BASE_PRICE = 700000;
  const AIRCRAFT_REFIT_FACTOR = 8;
  const AIRCRAFT_REFIT_SHIFT = 10;
  local weights = [6, 8, 9];
  return (AIRCRAFT_BASE_PRICE * weights[level] / weights[1] * AIRCRAFT_REFIT_FACTOR) >> AIRCRAFT_REFIT_SHIFT;
}

// The book has already reserved the bare price, once per group member.
function OpexRenewBookMail(owner)
{
  local book = OpexRenewBookBeforeMail(owner);
  local loading = "_pendingLines" in owner && typeof owner._pendingLines == "array";
  local lines = loading ? owner._pendingLines : owner._lines;
  if (!book.pending.len() || lines == null) return book;
  local refit = OpexRenewMailRefit();
  foreach (line in lines) {
    if (line == null || !("mailPlanes" in line) || line.mailPlanes == null) continue;
    foreach (v in line.mailPlanes) {
      if (!(v in book.pending)) continue;
      // Save may interrupt MoveVehicle before the service command. Reissue
      // only a missing order on load. A failed trip is requoted next month.
      local release = AIVehicle.GetState(v) == AIVehicle.VS_STOPPED;
      if (!release && !AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT))
        release = !loading || !AIVehicle.SendVehicleToDepotForServicing(v);
      if (release && AIVehicle.IsValidVehicle(v) && OpexRenewPending(v)
          && AIGroup.MoveVehicle(OpexRenewSource(AIVehicle.GetGroupID(v)), v)) {
        book.released.rawset(v, true);
        book.reserved -= book.pending[v];
        delete book.pending[v];
        continue;
      }
      book.pending[v] += refit;
      book.reserved += refit;
    }
  }
  return book;
}

function OpexRenewMailClaim(taken, route, extra)
{
  if (extra <= 0) return;
  foreach (station in [route.a, route.b])
    taken.rawset(station, extra + ((station in taken) ? taken[station] : 0.0));
}

function OpexRenewMailAvailable(route, station, total)
{
  local used = route.taken;
  if (!(station in used)) return total;
  return total > used[station] ? total - used[station] : 0.0;
}

// Only additional bags need a surplus. Preserve the observed revenue of
// the existing hold, including a possible empty return leg.
function OpexRenewMailProject(offer, kDec)
{
  local route = offer.route;
  local a = OpexRenewMailAvailable(route, route.a, route.left);
  local b = OpexRenewMailAvailable(route, route.b, route.right);
  local extra = offer.extra;
  local carried = (a < extra ? a : extra) + (b < extra ? b : extra);
  local gain = offer.revenue * carried / (2.0 * offer.flow);
  local net = offer.net;
  // No second calibration of a realized receipt.
  return OpexEstimVProject("air", gain, offer.running, net / offer.years, net, kDec, { observed = gain });
}

// Log even a full fleet at its best model. A replacement inherits last
// year's result, so mark partial exercises instead of crediting the new type.
function OpexRenewMailReport(line, now, start)
{
  for (local i = 0; i < line.mailPlanes.len(); i++) {
    local v = line.mailPlanes[i];
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    local engine = AIVehicle.GetEngineType(v);
    local profit = AIVehicle.GetProfitLastYear(v);
    OpexDecide("AIR_RENEW_MAIL_PLANE", "line=" + line.lineId + " veh=" + v + " engine=" + engine
        + " state=" + AIVehicle.GetState(v) + " full=" + (now - AIVehicle.GetAge(v) <= start)
        + " profit=" + profit + " revenue=" + (profit + AIEngine.GetRunningCost(engine)));
  }
}

function OpexRenewMailQuotes(owner, batches, book, work, kDec, stats)
{
  local catalog = owner._catalog;
  if (stats != null) {
    stats.mailExamined <- 0;
    stats.mailQuoted <- 0;
    stats.mailOrders <- 0;
  }
  if (!("mailCargo" in catalog) || catalog.mailCargo < 0) return;
  local mail = catalog.mailCargo;
  local now = AIDate.GetCurrentDate();
  local start = AIDate.GetDate(AIDate.GetYear(now) - 1, 1, 1);
  local cache = {}, taken = {}, candidates = [];
  local retiring = owner._vehiclesToRetire;
  local days = OpexEstimDaysPerMonth();
  local only = OpexRenewOnlyModel(catalog);
  foreach (line in owner._lines) {
    if (line == null || !("mailPlanes" in line) || line.mailPlanes == null || !line.mailPlanes.len()) continue;
    if (!("mode" in line) || line.mode != "air") continue;
    if (stats != null) OpexRenewMailReport(line, now, start);
    if (!OpexAirMailLineEligible(line)) continue;
    if (work != null && work.lineId == line.lineId) continue;
    if (only != null) {
      local same = true;
      foreach (v in line.mailPlanes) {
        if (AIVehicle.IsValidVehicle(v) && (v in book.pending || AIVehicle.GetEngineType(v) != only)) {
          same = false;
          break;
        }
      }
      if (same) {
        if (stats != null) stats.mailExamined += line.mailPlanes.len();
        continue;
      }
    }
    local hangar = OpexAirMailHangar(line);
    if (hangar < 0) continue;
    local choices = OpexAirMailEngines(line, catalog, mail, hangar);
    local a = AIStation.GetStationID(line.stationA);
    local b = AIStation.GetStationID(line.stationB);
    if (a == b) continue;
    local route = { a = a, b = b, taken = taken, left = null, right = null, line = line, groups = {} };
    foreach (v in line.mailPlanes) {
      if (stats != null) stats.mailExamined++;
      if (!AIVehicle.IsValidVehicle(v) || (v in book.released)) continue;
      local state = AIVehicle.GetState(v);
      if (state == AIVehicle.VS_CRASHED || state == AIVehicle.VS_STOPPED) continue;
      if (retiring != null && v in retiring) continue;
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      local old = AIVehicle.GetEngineType(v);
      local cap = AIVehicle.GetCapacity(v, mail);
      if (cap <= 0) continue;
      local trip = OpexAirMailRoundTrip(line, old, cache);
      if (trip <= 0) continue;
      local flow = cap * days / trip;
      local group = AIVehicle.GetGroupID(v);
      if (v in book.pending || AIGroup.IsValidGroup(group)) {
        local name = AIGroup.GetName(group);
        local target = AIGroup.GetEngineReplacement(group, old);
        local prefix = "OpexRenew ";
        if (v in book.pending || AIEngine.IsValidEngine(target)
            || (name != null && name.len() >= prefix.len() && name.slice(0, prefix.len()) == prefix)) {
          if (AIEngine.IsValidEngine(target)) {
            local duration = OpexAirMailRoundTrip(line, target, cache);
            if (duration > 0) OpexRenewMailClaim(taken, route,
                AIVehicle.GetBuildWithRefitCapacity(hangar, target, mail) * days / duration - flow);
          }
          continue;
        }
      }
      if (now - AIVehicle.GetAge(v) > start) continue;
      local run = AIEngine.GetRunningCost(old);
      local revenue = AIVehicle.GetProfitLastYear(v) + run;
      if (revenue <= 0) continue;
      local best = null;
      foreach (plane in choices) {
        local target = plane.id;
        if (target == old) continue;
        local duration = OpexAirMailRoundTrip(line, target, cache);
        if (duration <= 0) continue;
        local extra = plane.cap * days / duration - flow;
        if (extra <= 0) continue;
        local price = AIEngine.GetPrice(target);
        local years = AIEngine.GetMaxAge(target) / 365.0;
        if (price <= 0 || years <= 0) continue;
        if (route.left == null) {
          route.left = OpexAirMailResidual(owner, line, "A", mail, OpexAirMailWaiting(a, b, mail), cache);
          route.right = OpexAirMailResidual(owner, line, "B", mail, OpexAirMailWaiting(b, a, mail), cache);
        }
        price += OpexRenewMailRefit();
        local net = price - max(0, AIVehicle.GetCurrentValue(v));
        local offer = { veh = v, old = old, target = target, route = route, price = price,
            extra = extra, flow = flow, revenue = revenue, years = years, net = max(0, net),
            running = AIEngine.GetRunningCost(target) - run, rank = candidates.len() };
        local project = OpexRenewMailProject(offer, kDec);
        if (stats != null) stats.mailQuoted++;
        if (project.deltaP <= 0 || project.score <= 0 || (best != null && best.score >= project.score)) continue;
        offer.score <- project.score;
        best = offer;
      }
      if (best != null) candidates.append(best);
    }
  }

  // Allocate both station surpluses in score order, including across lines.
  // An unfunded offer releases its claim at the next visit.
  candidates.sort(OpexRenewOrder);
  foreach (offer in candidates) {
    local project = OpexRenewMailProject(offer, kDec);
    if (project.deltaP <= 0 || project.score <= 0) continue;
    local route = offer.route;
    OpexRenewMailClaim(taken, route, offer.extra);
    local target = offer.target;
    if (!(target in route.groups)) {
      local batch = { postal = true, capacity = false, line = route.line, price = offer.price,
          target = target, score = 0, rank = batches.len(), offers = [] };
      route.groups[target] <- batch;
      batches.append(batch);
    }
    local batch = route.groups[target];
    batch.offers.append({ veh = offer.veh, old = offer.old, project = project,
        score = project.score, rank = offer.rank });
    if (project.score > batch.score) batch.score = project.score;
  }
}

// Keep mail and passenger aircraft in the same renewal queue.
function OpexRenewMailVisit(ym, previous, cache, stats)
{
  local quota = previous > 0 && ym > previous ? ym - previous : 1;
  this._lastAirRenewalReviewMonth = ym;
  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  local logVisit = DECISION_LOG;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local purse = OpexIdlePurse(this);
  local ctx = ("_renewBeforeCapacity" in OpexAI) ? OPEX_RENEW_CAPACITY : null;
  if (ctx != null) ctx.purse = purse;
  local signal = ("_modelDirtyBase" in OpexAI) ? OPEX_RENEW_MODEL : null;
  if (this._lines == null || this._catalog == null) return true;

  // Only the diagnostic needs a full quote on a blocked visit.
  if (signal == null && !logVisit && (cashStop || purse == null || purse <= 0)) return true;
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
  local demand = ctx == null ? OpexRenewDemand : ctx.offers ? OpexRenewCapacityDemand : ctx.demand;
  local choose = ctx == null ? OpexAirBestEngineForLine : ctx.offers ? OpexRenewCapacityEngine : ctx.choose;
  local projectFor = ctx == null ? OpexEstimAirRenewProject : OpexRenewCapacityProject;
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
    if (ctx != null) ctx.mixed = false;
    foreach (v in line.vehicles) {
      if (!vehicle.IsValidVehicle(v)) continue;
      lineProfit += vehicle.GetProfitLastYear(v);
      local model = vehicle.GetEngineType(v);
      if (ctx != null && model != line.refleetEngine) ctx.mixed = true;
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
      count++; cost += price;
    }
    if (batch.offers.len() > 0) batches.append(batch);
  }
  local pax = batches.len();
  OpexRenewMailQuotes(this, batches, book, work, kDec, stats);
  for (local i = pax; i < batches.len(); i++) {
    count += batches[i].offers.len();
    cost += batches[i].price * batches[i].offers.len();
  }
  if (signal != null) signal.left = count;
  if (logVisit) stats.batches = batches.len();
  if (logVisit && AIR_RENEW_FORECAST) OpexDecide("AIR_RENEW_FORECAST", "skipped=" + OPEX_IDLE.noForecast);
  if (logVisit) OpexDecide("AIR_RENEW_VISIT", "profitable=" + count + " cost=" + cost
      + " reserved=" + reserved + " pending=" + pending.len() + " lines=" + batches.len()
      + " quota=" + ((ctx == null || !ctx.offers) && AIR_RENEW_BURST ? "all" : quota) + " cash_stop=" + cashStop);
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
      if (!AIVehicle.IsValidVehicle(v)) continue;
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
      if ("postal" in batch) {
        if (stats != null) stats.mailOrders++;
        served = true;
      } else if (!served) {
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
      if (signal != null) signal.left--;
      OpexIdleSpent(batch.price);
      purse -= batch.price;
      OpexEstimVLog("postal" in batch ? "V252_MAIL" : "V252", batch.line.lineId, offer.project);
      if (logVisit) OpexDecide("AIR_RENEW_ORDER", "line=" + batch.line.lineId + " veh=" + v
          + " old=" + offer.old + " target=" + batch.target + " sent=" + sent + " purse=" + purse
          + " postal=" + ("postal" in batch) + " forecast=" + ("postal" in batch ? 0 : OpexAirRenewForecast(batch.line)) + " age=" + age + " group=" + group);
    }
    if (served && (batch.capacity || !AIR_RENEW_BURST)) quota--;
  }
  if (logVisit) OpexDecide("AIR_RENEW_MAIL", "examined=" + stats.mailExamined
      + " quoted=" + stats.mailQuoted + " orders=" + stats.mailOrders);
  return true;
}

// air_review_fix 128 installs its own wrapper around this book at Start.
::OpexRenewBookBeforeMail <- OpexRenewBook;
::OpexRenewBook = OpexRenewBookMail;
OPEX_IDLE.scan = OpexRenewBook;
if ("_renewBeforeCapacity" in OpexAI) {
  OpexAI._renewBeforeCapacity <- OpexRenewMailVisit;
  OpexAI._renewCapacityBatches <- OpexRenewMailVisit;
} else if ("_declineVisitBase" in OpexAI) {
  OpexAI._declineVisitBase <- OpexRenewMailVisit;
} else {
  OpexAI._renewVisit <- OpexRenewMailVisit;
}
