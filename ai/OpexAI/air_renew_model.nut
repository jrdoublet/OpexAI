// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bit 2048, grouped payer. A signal belongs to the whole fleet, so two
// introductions before the next queue turn share one up-to-date quote.
OPEX_RENEW_MODEL <- null;

// Only the log needs the preview ID. Remember the name before acceptance,
// then use the same tie breaker as OpexAirIntroLogResolve.
OPEX_MODEL_OFFER <- null;
function OpexAirIntroLogOfferModel(event)
{
  ::OPEX_MODEL_OFFER = OpexAirIntroLogOfferBeforeModel(event);
  return OPEX_MODEL_OFFER;
}

if ("OpexAirIntroLogOffer" in this) {
  ::OpexAirIntroLogOfferBeforeModel <- OpexAirIntroLogOffer;
  ::OpexAirIntroLogOffer = OpexAirIntroLogOfferModel;
}

function OpexModelPreview()
{
  if (OPEX_MODEL_OFFER == null) return -1;
  local id = -1;
  local engines = AIEngineList(AIVehicle.VT_AIR);
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    if (AIEngine.GetName(e) != OPEX_MODEL_OFFER.name) continue;
    if (id < 0 || AIEngine.GetDesignDate(e) > AIEngine.GetDesignDate(id)) id = e;
  }
  return id;
}

function OpexModelLog(phase)
{
  local model = OPEX_RENEW_MODEL;
  OpexDecide("AIR_RENEW_MODEL", "phase=" + phase + " engine=" + model.engine
      + " days=" + (AIDate.GetCurrentDate() - model.date) + " remaining=" + model.left);
}

function OpexModelCatalog(owner)
{
  // Only the aircraft layer, never the town/site scan or a catalog refresh.
  // Publish only the choice table. Leave construction combinations and
  // their revision stamps to the ordinary layer, even during a site scan.
  local layer = clone owner._catalog;
  layer._refreshAir();
  owner._catalog.airPlaneChoicesByAirport = layer.airPlaneChoicesByAirport;
  if (OPEX_RENEW_MODEL != null) {
    OPEX_RENEW_MODEL.catalog = owner._catalog;
    if (DECISION_LOG) OpexModelLog("catalog");
  }
}

function OpexMarkDirtyModel(reason, catalogLayers = null, candidateLayers = null,
                        portfolio = false, selection = false, affectedKind = null,
                        affectedId = -1, affectedMode = null, targetedRelevant = true)
{
  // Both event paths converge here. A preview reaches this call only after
  // AcceptPreview succeeded. Its event has no engine ID.
  if (MODE_AIR && reason == "engine_available" && affectedMode == "air"
      && (affectedId < 0 || AIEngine.IsBuildable(affectedId))) {
    ::OPEX_RENEW_MODEL = { engine = affectedId, date = AIDate.GetCurrentDate(), left = -1,
                           month = null, catalog = null };
    if (DECISION_LOG) {
      if (affectedId < 0) OPEX_RENEW_MODEL.engine = OpexModelPreview();
      OpexModelLog("signal");
    }
    if (this._catalog != null) OpexModelCatalog(this);
  }
  return this._modelDirtyBase(reason, catalogLayers, candidateLayers, portfolio, selection,
                              affectedKind, affectedId, affectedMode, targetedRelevant);
}

function OpexRunNextTaskWithSlackLedgerModel()
{
  local model = OPEX_RENEW_MODEL;
  // A visit can outlast a month even at the normal opcode budget.
  // Let the queue update the project list and the idle cash reading before
  // another priority visit. A new signal replaces the model and goes first.
  if (model != null && ("queueDue" in model)) {
    delete model.queueDue;
    return this._runNextTaskWithSlackLedgerBeforeModel();
  }
  if (model != null && MODE_AIR && this._projects != null && this._catalog != null && this._lines != null && this._taskQueue != null) {
    // Let the ordinary queue finish the search holding a band publication.
    // Keep the signal and its opening month until the priority visit runs.
    local job = this._asyncGenerationJob;
    if (job != null && (OpexAsyncPoolHoldWaiting(this, job)
        || (("handSearch" in job) && this._railSearch != null && job.handSearch == this._railSearch)))
      return this._runNextTaskWithSlackLedgerBeforeModel();
    local date = AIDate.GetCurrentDate();
    local year = AIDate.GetYear(date);
    local month = year * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
    if (model.month != month) foreach (task in this._taskQueue) {
      if (task.name != "renew_aircraft") continue;
      if (!task.enabled || task.name in this._failedTasks) break;
      if (model.catalog != this._catalog) OpexModelCatalog(this);
      // Do not move the ordinary cursor. A fresh signal can follow a visit
      // earlier this month. Preserve the elapsed quota in all other cases.
      if (this._lastAirRenewalReviewMonth == month) this._lastAirRenewalReviewMonth = -1;
      task.dueCycle = this._taskCycle + 1;
      local ran = this._dispatchTaskGuarded(task, year, OpexDispatchSelectedTask);
      // Remember the opening month, never the closing one. If the payer
      // stopped on a new book, next turn re-quotes without the pending orders.
      model.month = this._lastAirRenewalReviewMonth;
      if (DECISION_LOG) OpexModelLog("visit");
      if (model.left == 0) {
        if (DECISION_LOG) OpexModelLog("done");
        ::OPEX_RENEW_MODEL = null;
      } else if (model.left > 0) {
        local endDate = AIDate.GetCurrentDate();
        if (model.month != AIDate.GetYear(endDate) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(endDate))
          model.queueDue <- true;
      }
      this._railWorkerSteppedThisTick = false;
      return ran;
    }
  }
  return this._runNextTaskWithSlackLedgerBeforeModel();
}

// Never persist the book, offers or catalog. A save inside a visit keeps
// the previous month until dispatch returns, so a partial visit can retry.
function OpexSaveModel()
{
  local data = this._saveBeforeModel();
  local model = OPEX_RENEW_MODEL;
  if (model != null) {
    data.airRenewModel <- { engine = model.engine, date = model.date, left = model.left };
    if (model.month != null) data.airRenewModel.month <- model.month;
  }
  return data;
}

function OpexLoadModel(version, data)
{
  this._loadBeforeModel(version, data);
  ::OPEX_RENEW_MODEL = null;
  if (typeof data != "table" || !("airRenewModel" in data)) return;
  local saved = data.airRenewModel;
  if (typeof saved != "table") return;
  foreach (key in ["engine", "date", "left"])
    if (!(key in saved) || typeof saved[key] != "integer") return;
  local month = ("month" in saved && typeof saved.month == "integer") ? saved.month : null;
  ::OPEX_RENEW_MODEL = { engine = saved.engine, date = saved.date, left = saved.left,
                         month = month, catalog = null };
}

function OpexModelVisit(ym, previous, cache, stats)
{
  if (OPEX_RENEW_MODEL == null) return OpexRenewVisit(ym, previous, cache, stats);
  return OpexRenewVisitModel(ym, previous, cache, stats);
}

function OpexModelCapacity(ym, previous, cache, stats)
{
  if (OPEX_RENEW_MODEL == null) return OpexRenewCapacityBatches(ym, previous, cache, stats);
  return OpexRenewCapacityBatchesModel(ym, previous, cache, stats);
}

OpexAI._modelDirtyBase <- OpexAI._markDirty;
OpexAI._saveBeforeModel <- OpexAI.Save;
OpexAI.Save <- OpexSaveModel;
OpexAI._loadBeforeModel <- OpexAI.Load;
OpexAI.Load <- OpexLoadModel;
OpexAI._markDirty <- OpexMarkDirtyModel;
OpexAI._runNextTaskWithSlackLedgerBeforeModel <- OpexAI._runNextTaskWithSlackLedger;
OpexAI._runNextTaskWithSlackLedger <- OpexRunNextTaskWithSlackLedgerModel;
if ("_renewBeforeCapacity" in OpexAI) {
  OpexAI._renewBeforeCapacity <- OpexModelVisit;
  OpexAI._renewCapacityBatches <- OpexModelCapacity;
} else {
  OpexAI._renewVisit <- OpexModelVisit;
}

function OpexModelInstallBatch()
{
  // Use one date at payer entry even if the scheduler suspended in December.
  // Preserve the batch identity checked by replaced_profit and the grow wrapper.
  ::OpexRenewBatch = OpexRenewBatchModel;
  if ("_dispatchAirFleetRenewBeforeIdleGrow" in OpexAI) {
    OpexAI._dispatchAirFleetRenewBeforeIdleGrow <- OpexRenewBatch;
  } else {
    OpexAI._dispatchAirFleetRenew <- OpexRenewBatch;
  }
}

// Reuse the current fleet quote until a change invalidates it.

function OpexRenewBatchModel(task, year)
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

function OpexRenewVisitModel(ym, previous, cache, stats)
{
  local quota = previous > 0 && ym > previous ? ym - previous : 1;
  this._lastAirRenewalReviewMonth = ym;
  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  local logVisit = DECISION_LOG;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local purse = OpexIdlePurse(this);
  if (this._lines == null || this._catalog == null) return true;

  local model = OPEX_RENEW_MODEL;
  model.left = 0;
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
      model.left++;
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
      model.left--;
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

function OpexRenewCapacityBatchesModel(ym, previous, cache, stats)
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

  local model = OPEX_RENEW_MODEL;
  model.left = 0;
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
      model.left++;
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
      model.left--;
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

OpexModelInstallBatch();
