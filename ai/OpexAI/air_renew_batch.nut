// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Group compatible aircraft for replacement. The engine saves groups and rules.
// One immutable rule per old/new pair and source group. No other aircraft join this group.
function OpexRenewGroup(groups, oldEngine, target, prior, cache)
{
  local key = "OpexRenew " + oldEngine + "-" + target;
  local source = AIGroup.IsValidGroup(prior) ? prior : AIGroup.GROUP_INVALID;
  if (source != AIGroup.GROUP_INVALID) key += "/" + source;
  if (key in groups) {
    local existing = groups[key];
    if (AIGroup.GetEngineReplacement(existing, oldEngine) == target) return existing;
    // A save between SetName and SetAutoReplace leaves an empty named group.
    if (AIGroup.GetNumVehicles(existing, AIVehicle.VT_AIR) != 0) return null;
    cache.tick = null;
    return AIGroup.SetAutoReplace(existing, oldEngine, target) ? existing : null;
  }
  cache.tick = null;
  local group = AIGroup.CreateGroup(AIVehicle.VT_AIR, source);
  if (!AIGroup.IsValidGroup(group)) return null;
  if (!AIGroup.SetName(group, key) || !AIGroup.SetAutoReplace(group, oldEngine, target)) {
    AIGroup.DeleteGroup(group);
    return null;
  }
  groups[key] <- group;
  return group;
}

function OpexRenewOrder(a, b)
{
  if (a.score != b.score) return a.score > b.score ? -1 : 1;
  return a.rank - b.rank;
}

// A vehicle ID can be reused between the monthly scan and the arrival
// of its replacement event. A second order can then create a subgroup.
// Returning it to the immediate parent could rearm the reverse rule.
function OpexRenewSource(group)
{
  local source = AIGroup.GetParent(group);
  while (AIGroup.IsValidGroup(source)) {
    local name = AIGroup.GetName(source);
    if (name == null || name.find("OpexRenew ") != 0) return source;
    source = AIGroup.GetParent(source);
  }
  return AIGroup.GROUP_DEFAULT;
}

function OpexRenewBook(owner)
{
  // Reserve outstanding orders again after a month change or a reload.
  local groups = {};
  local pending = {}, released = {};
  local children = {}, leaves = [], empty = {};
  local reserved = 0;
  foreach (g, ignored in AIGroupList()) {
    local source = AIGroup.GetParent(g);
    if (AIGroup.IsValidGroup(source)) {
      if (!(source in children)) children.rawset(source, 0);
      children[source]++;
    }
    local name = AIGroup.GetName(g);
    if (name == null || name.find("OpexRenew ") != 0) continue;
    local dash = name.find("-");
    if (dash == null) continue;
    local old = null;
    try { old = name.slice("OpexRenew ".len(), dash).tointeger(); } catch (e) { continue; }
    local prefix = "OpexRenew " + old + "-";
    if (name.find(prefix) != 0) continue;
    local target = AIGroup.GetEngineReplacement(g, old);
    local suffix = name.find("/");
    local pair = suffix == null ? name : name.slice(0, suffix);
    local active = AIEngine.IsValidEngine(target) && AIEngine.IsBuildable(target);
    local armed = active && pair == prefix + target;
    local prior = OpexRenewSource(g);
    local keep = false;
    foreach (v, unused in AIVehicleList_Group(g)) {
      if (AIVehicle.GetGroupID(v) != g) continue;
      local original = AIVehicle.GetEngineType(v) == old;
      if (!original || !armed || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
          || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) {
        local moved = AIGroup.MoveVehicle(prior, v);
        if (original || !moved) released[v] <- true;
        if (moved || !original || !active) continue;
        // A failed release still exposes the old model to the rule.
      }
      keep = true;
      pending[v] <- AIEngine.GetPrice(target);
      reserved += pending[v];
    }
    if (keep) {
      if (armed) groups[name] <- g;
      continue;
    }
    if (AIEngine.IsValidEngine(target) && !AIGroup.StopAutoReplace(g, old)) continue;
    empty.rawset(g, source);
    leaves.append(g);
  }
  // DeleteGroup includes descendants. Process only childless, empty groups,
  // then revisit a parent when the last child has actually gone.
  while (leaves.len()) {
    local g = leaves.pop();
    if (g in children || !(g in empty) || AIGroup.GetNumVehicles(g, AIVehicle.VT_AIR) != 0) continue;
    if (!AIGroup.DeleteGroup(g)) continue;
    local source = empty[g];
    delete empty[g];
    if (source in children && --children[source] == 0) {
      delete children[source];
      if (source in empty) leaves.append(source);
    }
  }
  return { groups = groups, pending = pending, released = released, reserved = reserved };
}
OPEX_IDLE.scan = OpexRenewBook;

function OpexRenewResume()
{
  OpexIdlePurse(this);
  return true;
}
OpexAI._renewOffResume <- OpexRenewResume;

// Every possible target comes from one of these lists, even on mixed routes.
function OpexRenewOnlyModel(catalog)
{
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null) return null;
  local only = null;
  foreach (choices in catalog.airPlaneChoicesByAirport) {
    if (choices == null) continue;
    foreach (plane in choices) {
      if (only != null && only != plane.id) return null;
      only = plane.id;
    }
  }
  return only;
}

// Same rounding as OpexCityFeederCashReserve. Only the fleet sum is reusable.
// Stamp before enumeration: a suspension during the scan must prevent reuse.
function OpexRenewReserve(cache, engine)
{
  local annual = AIEngine.GetRunningCost(engine);
  local tick = AIController.GetTick();
  if (cache.tick != tick) {
    cache.tick = tick;
    cache.reads++;
    local total = 0;
    local api = AIVehicle;
    foreach (v, ignored in AIVehicleList()) {
      if (!api.IsValidVehicle(v)) continue;
      local running = api.GetRunningCost(v);
      if (running > 0) total += running;
    }
    cache.total = total;
  }
  annual += cache.total;
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  const RENEW_QUARTERS_PER_YEAR = 4;
  local quarter = AIR_MAIL_MONTHS_PER_YEAR / RENEW_QUARTERS_PER_YEAR;
  local monthly = expenses < 0 ? (-expenses + (quarter - 1)) / quarter : 0;
  return max(monthly, (annual + (AIR_MAIL_MONTHS_PER_YEAR - 1)) / AIR_MAIL_MONTHS_PER_YEAR);
}

function OpexRenewBatch(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  local previous = this._lastAirRenewalReviewMonth;
  if (previous == ym) return false;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local cache = { tick = null, total = 0, reads = 0 };
  local stats = DECISION_LOG ? { quoted = 0, examined = 0, batches = 0 } : null;
  local result = this._renewVisit(ym, previous, cache, stats);
  if (DECISION_LOG) OpexDecide("AIR_RENEW_COST", "ops=" + OpexOpsMeasureEnd(mark)
      + " ticks=" + (AIController.GetTick() - mark.tick) + " quoted=" + stats.quoted
      + " examined=" + stats.examined + " batches=" + stats.batches + " reads=" + cache.reads);
  return result;
}

function OpexRenewVisit(ym, previous, cache, stats)
{
  local quota = previous > 0 && ym > previous ? ym - previous : 1;
  this._lastAirRenewalReviewMonth = ym;
  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  local logVisit = DECISION_LOG;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local purse = OpexIdlePurse(this);
  if (this._lines == null || this._catalog == null) return true;

  // Only the diagnostic needs a full quote on a blocked visit.
  if (!logVisit && (cashStop || purse == null || purse <= 0)) return true;
  local book = OPEX_IDLE.book;
  local groups = book.groups;
  local pending = book.pending, released = book.released, reserved = book.reserved;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  local batches = [];
  local count = 0;
  local cost = 0;
  local retiring = this._vehiclesToRetire;
  local catalog = this._catalog;
  local only = OpexRenewOnlyModel(catalog);
  local kDec = OpexComputeDiscountFactor().K_dec;
  if (logVisit && AIR_RENEW_FORECAST) OPEX_IDLE.noForecast = 0;
  // The monthly survey cannot run during this visit. Skip the wrapper
  // until the first observed departure, including after a reload.
  local demand = OpexRenewDemand, choose = OpexAirBestEngineForLine, projectFor = OpexEstimAirRenewProject;
  if (demand == OpexRenewObservedQuote && (!AIR_TOWN_SHUTTLE
      || (!OPEX_AIR_TOWN_SHUTTLE.ends.len() && !OPEX_AIR_TOWN_SHUTTLE.before.len()))) demand = OpexRenewQuote;
  // Read live values for each quote.
  local vehicle = AIVehicle, engine = AIEngine, airportApi = AIAirport;
  foreach (line in this._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;


    if (logVisit) stats.examined += line.vehicles.len();
    local different = only == null;
    local lineProfit = 0;
    foreach (v in line.vehicles) {
      if (!vehicle.IsValidVehicle(v)) continue;
      lineProfit += vehicle.GetProfitLastYear(v);
      if (!different && vehicle.GetEngineType(v) != only) different = true;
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
    local batch = { line = line, target = target, price = price, score = 0, rank = batches.len(), offers = [] };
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
        local initial = OpexEstimAirRenewProject(line, v, target, catalog, hangar, kDec);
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
      + " quota=" + (AIR_RENEW_BURST ? "all" : quota) + " cash_stop=" + cashStop);
  if (cashStop || purse == null || purse <= 0) return true;
  batches.sort(OpexRenewOrder);
  foreach (batch in batches) {
    if (!AIR_RENEW_BURST && quota <= 0) break;
    // A non-negative reserve cannot rescue an unaffordable order.
    // Avoid walking the whole company fleet for each remaining batch.
    if (purse < batch.price) continue;
    local served = false;
    local threshold = OpexRenewReserve(cache, batch.target);
    if (purse < batch.price + threshold) continue;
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
      if (available < batch.price + threshold) continue;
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
      if (!served && batch.line.refleetEngine != batch.target) OpexDropFleetProjection(this, batch.line);
      served = true;
      batch.line.refleetEngine = batch.target;
      pending[v] <- batch.price;
      book.reserved += batch.price;
      OpexIdleSpent(batch.price);
      purse -= batch.price;
      OpexEstimVLog("V252", batch.line.lineId, offer.project);
      if (logVisit) OpexDecide("AIR_RENEW_ORDER", "line=" + batch.line.lineId + " veh=" + v
          + " old=" + offer.old + " target=" + batch.target + " sent=" + sent + " purse=" + purse
          + " forecast=" + OpexAirRenewForecast(batch.line) + " age=" + age + " group=" + group);
    }
    if (served) quota--;
  }
  return true;
}

// Record completions separately from service orders, even after a reload.
function OpexOnVehicleAutoreplacedBatch(event)
{
  this._renewBaseCompleted(event);
  local e = AIEventVehicleAutoReplaced.Convert(event);
  if (e == null) return;
  local old = e.GetOldVehicleID();
  if ("_identityBaseEvent" in this && OPEX_IDLE.book != null && AIVehicle.IsValidVehicle(old)) {
    local book = OPEX_IDLE.book;
    if (old in book.released) delete book.released[old];
    if (old in book.pending && !OpexRenewPending(old)) {
      book.reserved -= book.pending[old];
      delete book.pending[old]; // no refund: the replacement has been paid
    }
  }
  local v = e.GetNewVehicleID();
  if (!AIVehicle.IsValidVehicle(v)) return;
  local group = AIVehicle.GetGroupID(v);
  if (!AIGroup.IsValidGroup(group)) return;
  local name = AIGroup.GetName(group);
  if (name == null || name.find("OpexRenew ") != 0) return;
  // A delayed event may refer to a plane already awaiting another model.
  if (OpexRenewPending(v)) return;
  if (DECISION_LOG) OpexDecide("AIR_RENEW_DONE", "old_veh=" + e.GetOldVehicleID() + " new_veh=" + v
      + " target=" + AIVehicle.GetEngineType(v) + " group=" + group);
  AIGroup.MoveVehicle(OpexRenewSource(group), v); // retried by the next book
}

if (!("_renewBaseCompleted" in OpexAI)) {
  OpexAI._renewBaseCompleted <- OpexAI._onVehicleAutoreplaced;
  OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedBatch;
}
OpexAI._renewVisit <- OpexRenewVisit;
OpexAI._dispatchAirFleetRenew <- OpexRenewBatch;

// CloneVehicle inherits the group. Never clone a template awaiting exchange:
// even a save immediately after cloning must not expose an unpaid replacement.
function OpexRenewPending(v)
{
  local g = AIVehicle.GetGroupID(v);
  if (!AIGroup.IsValidGroup(g)) return false;
  local name = AIGroup.GetName(g);
  return name != null && name.find("OpexRenew " + AIVehicle.GetEngineType(v) + "-") == 0;
}

function OpexAirAddPlaneBatch(line, catalog = null, lines = null, forcedEngine = null)
{
  if ("vehicles" in line) foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
    if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
    if (OpexRenewPending(v)) return { added = 0, reason = "MARGINAL_ENGINE_STALE" };
    break;
  }
  return OpexAirAddPlaneBeforeBatch(line, catalog, lines, forcedEngine);
}

if (!("OpexAirAddPlaneBeforeBatch" in this)) {
  ::OpexAirAddPlaneBeforeBatch <- OpexAirAddPlane;
  ::OpexAirAddPlane = OpexAirAddPlaneBatch;
}
