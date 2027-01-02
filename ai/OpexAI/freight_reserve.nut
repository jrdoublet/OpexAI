// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// freight_origins 2. Like the passenger reserve, own only the last rail
// batch, never its iterator, layer snapshots or a saved copy of the quotes.
FREIGHT_RESERVE <- null;

function OpexFreightReserveKeep(owner, s, generated, unit, stats, spare)
{
  local pool = FREIGHT_RESERVE;
  if (pool == null || pool.owner != owner || pool.generated != generated) {
    pool = { owner = owner, generated = generated, stats = stats, rest = {}, work = null,
        mark = AIController.GetTick(), month = -1, emptyDate = null,
        job = { publishedRailPairs = s.publishedRailPairs, snapshot = null, layers = [] } };
    ::FREIGHT_RESERVE = pool;
  }
  // At most one destination per producing tile and distance band per cargo.
  local prefix = unit.cargo + "|" + unit.low + "|" + unit.high + "|";
  foreach (c in spare) {
    pool.rest.rawset(prefix + c.src, { cargo = c.cargo, src = c.src, dst = c.dst,
        town = "dstTown" in c ? c.dstTown : -1 });
  }
}

function OpexFreightReserveThin(owner, offered)
{
  local projects = owner._projects;
  if (projects == null || !("candidateGroups" in projects) || projects.candidateGroups == null) return false;
  local n = 0;
  foreach (key, group in projects.candidateGroups) {
    foreach (p in (typeof group == "array" ? group : [group])) {
      if (p == null || p.mode != "rail" || p.kind != "freight") continue;
      if (++n >= TOP_K) return false;
      if (offered != null) offered.rawset(p.cargo + "|" + p.src, true);
    }
  }
  return OpexVehicleSlotAvailable(AIVehicle.VT_RAIL, 1);
}

function OpexFreightReserveFree(batch, lines, e)
{
  if (!OpexRailBatchServed(batch, lines, e.src)) return "";
  return OpexOriginCargoWhy(OpexRailBatchLines(batch, lines, e.src), e.src, e.cargo);
}

function OpexFreightReserveValid(ids, e)
{
  if (!(e.src in ids) || !AIIndustry.IsValidIndustry(ids[e.src].id)) return false;
  if (e.town >= 0) return AITown.IsValidTown(e.town);
  return e.dst in ids && AIIndustry.IsValidIndustry(ids[e.dst].id);
}

// A supplier may have started serving a factory since this band was read.
// As in OpexAsyncScanRailBand, reserve its long deliveries for V233.
function OpexFreightReserveAllowed(source, e, why)
{
  if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, e.src)) return false;
  if (!SAVE_FULL_STATE || LONG_GOODS_STATE == null || !(source.id in LONG_GOODS_STATE.rows)
      || AICargo.GetCargoLabel(e.cargo) != "GOOD") return true;
  return why != "" && e.town >= 0 && AIMap.DistanceManhattan(e.src, e.dst) < LONG_GOODS_DISTANCE_MIN;
}

function OpexFreightReserveQuote(owner, catalog, ids, batch, lines, e, why, stats)
{
  local source = ids[e.src];
  if (!OpexFreightReserveAllowed(source, e, why)) return null;
  local served = OpexRailBatchServed(batch, lines, e.dst);
  if (e.town >= 0 && served) return null;
  local key = "freight|" + e.cargo + "|" + source.id + "|" + (e.town >= 0 ? "t" + e.town : ids[e.dst].id);
  if (owner._abandonedPairs != null && key in owner._abandonedPairs) return null;
  local monthly = AIIndustry.GetLastMonthProduction(source.id, e.cargo);
  if (monthly <= 0) return null;
  if (ASYNC_SUBTRACT_RIVAL_CARGO) monthly = OpexEstimRivalAvailableMonthly(monthly,
      AIIndustry.GetLastMonthTransportedPercentage(source.id, e.cargo));
  local transformer = e.town < 0 && "isTransformer" in ids[e.dst] && ids[e.dst].isTransformer;
  // The original quote already passed the site scan. On a cold cache reuse
  // that result for this call alone (same NUM_CARGO key as OpexMakeCandidate).
  local site = e.src * 64 + e.cargo;
  local cold = !(site in ::OpexSitableCache);
  if (cold) ::OpexSitableCache.rawset(site, true);
  local c = OpexMakeCandidate(catalog, "freight", e.cargo, e.src, e.dst, monthly, false,
      stats, transformer, null, OpexRailBatchSpeeds(batch, e.cargo));
  if (cold) delete ::OpexSitableCache[site];
  if (c == null) return null;
  if (e.town >= 0) c.dstTown <- e.town;
  else if (served) c.alreadyServedDestination <- 1;
  if (why != "") c.originCargoKeep <- why;
  return c;
}

function OpexFreightReserveDrain(pool)
{
  local owner = pool.owner;
  local catalog = clone owner._catalog;
  catalog.bounds = clone OpexCatalogBounds(owner._catalog);
  catalog.bounds.railMax = OpexMapManhattanSpan();
  local ids = {};
  foreach (industry in catalog.industries) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    if (industry.id >= 0) ids.rawset(industry.tile, industry);
  }
  local lines = clone owner._lines;
  local batch = OpexRailBatch({ lines = lines });
  local stats = OpexRailCandidateStats();
  local discount = OpexGetCachedDiscountFactor();
  local best = {};
  local snapshot = clone pool.rest;
  local keys = [];
  foreach (id, e in snapshot) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    keys.append(id);
  }
  keys.sort(); // canonical order for equal quotes from different bands
  foreach (id in keys) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local e = snapshot[id];
    local why = OpexFreightReserveFree(batch, lines, e);
    if (why == null || !OpexFreightReserveValid(ids, e)) {
      if (id in pool.rest && pool.rest[id] == e) delete pool.rest[id];
      continue;
    }
    local c = OpexFreightReserveQuote(owner, catalog, ids, batch, lines, e, why, stats);
    if (c == null) continue;
    local key = OpexCandidatePortfolioKey(c, discount);
    if (key == null) continue;
    local origin = e.cargo + "|" + e.src;
    local row = { c = c, key = key, id = id };
    if (!(origin in best) || OpexFreightBetter(row, best[origin])) best.rawset(origin, row);
  }

  if (OpexAsyncPoolHoldBegin(owner, pool, "freight", 0))
    while (OpexAsyncPoolHoldWaiting(owner, pool)) yield null;
  pool.poolHoldSearch <- null;
  // No cooperative suspension between the final live check and publication.
  local offered = {};
  if (!OpexFreightReserveThin(owner, offered)) return;
  foreach (field in ["wagonByCargo", "locoByCargoWagons", "locoByCargoWagonsDist", "industries"]) {
    if (field in catalog && catalog[field] != owner._catalog[field]) {
      pool.work = OpexFreightReserveDrain(pool);
      return;
    }
  }
  lines = owner._lines;
  batch = OpexRailBatch({ lines = lines });
  local ready = {};
  local selected = {};
  local cargos = [];
  foreach (id in keys) {
    local e = snapshot[id];
    local origin = e.cargo + "|" + e.src;
    if (!(origin in best) || best[origin].id != id || origin in offered
        || !(id in pool.rest) || pool.rest[id] != e) continue;
    local why = OpexFreightReserveFree(batch, lines, e);
    if (why == null || !OpexFreightReserveValid(ids, e)) {
      delete pool.rest[id];
      continue;
    }
    if (!OpexFreightReserveAllowed(ids[e.src], e, why)) continue;
    // A regular scan can reject the site while this quote waits for A*.
    // Keep the offer for a later scan without probing a cold cache again.
    local site = e.src * 64 + e.cargo;
    if (site in ::OpexSitableCache && !::OpexSitableCache[site]) continue;
    local c = best[origin].c;
    if (why != "") c.originCargoKeep <- why;
    else if ("originCargoKeep" in c) delete c.originCargoKeep;
    if (OpexRailBatchServed(batch, lines, e.dst)) {
      if (e.town >= 0) continue;
      c.alreadyServedDestination <- 1;
    } else if ("alreadyServedDestination" in c) delete c.alreadyServedDestination;
    if (!(e.cargo in ready)) {
      ready.rawset(e.cargo, []);
      cargos.append(e.cargo);
    }
    ready[e.cargo].append(c);
    selected.rawset(c, id);
  }
  local generated = pool.generated;
  local before = generated.projects.len();
  foreach (cargo in cargos) {
    local offers = ready[cargo];
    local n = offers.len();
    local unit = { kind = "freight", freightDrain = true, cargo = cargo, low = 0,
        high = catalog.bounds.railMax, examined = n, inBand = n, evaluated = n, produced = n };
    OpexAsyncPublishRailBand(owner, pool.job, generated, unit, offers, pool.stats);
  }
  // Rejected quotes and siblings survive. Never drop a new entry added during a wait.
  for (local i = before; i < generated.projects.len(); i++) {
    local c = generated.projects[i].payload;
    if (c in selected) delete pool.rest[selected[c]];
  }
  pool.emptyDate = generated.projects.len() == before ? AIDate.GetCurrentDate() : null;
}

function OpexFreightReserveDue()
{
  if (OpexFreightReserveDueBefore()) return true;
  local pool = FREIGHT_RESERVE;
  if (pool == null) return false;
  if (pool.work != null) return true;
  if (!pool.rest.len()) return false;
  local date = AIDate.GetCurrentDate();
  return pool.month != AIDate.GetYear(date) * 12 + AIDate.GetMonth(date)
      && (pool.emptyDate == null || date - pool.emptyDate >= OpexRailGrowYearDays(pool.emptyDate));
}

function OpexFreightReserveWake(pool)
{
  if (pool.work != null) return true;
  if (!pool.rest.len()) return false;
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  if (month == pool.month || (pool.emptyDate != null &&
      date - pool.emptyDate < OpexRailGrowYearDays(pool.emptyDate))) return false;
  pool.month = month;
  if (!OpexFreightReserveThin(pool.owner, null)) return false;
  pool.work = OpexFreightReserveDrain(pool);
  return true;
}

function OpexFreightReserveResume(pool)
{
  resume pool.work;
  if (pool.work.getstatus() == "dead") pool.work = null;
}

// During a batch only take time inside an ordinary freight scan. The outer
// step keeps all air gates, deadlines, tick sharing and passenger priorities.
function OpexFreightReserveScan(s, child)
{
  local ordinary = false;
  while (child.getstatus() != "dead") {
    local pool = FREIGHT_RESERVE;
    // Alternate with the scan so the next town tier can advance even
    // when the drain is waiting for a train or needs a new price list.
    if (!ordinary && pool != null && pool.owner._asyncGenerationJob == s
        && (pool.owner._activeWorker == null || pool.owner._activeWorker.kind != "regen_candidates")
        && !OpexAsyncPoolHoldWaiting(pool.owner, pool) && OpexFreightReserveWake(pool)) {
      s.catalogScanning <- false;
      OpexFreightReserveResume(pool);
      ordinary = true;
    } else {
      resume child;
      ordinary = false;
    }
    if (child.getstatus() != "dead") yield null;
  }
}

function OpexFreightReserveBand(s, unit, out, stats)
{
  local child = OpexFreightReserveBandBefore(s, unit, out, stats);
  if (unit.kind != "freight" || !("publishedRailPairs" in s)) return child;
  return OpexFreightReserveScan(s, child);
}

// With no batch left, use at most one ordinary work slice per visit.
// Keep the original air scan throttle and charge overruns as in the town reserve.
function OpexFreightReserveStep(owner)
{
  local pool = FREIGHT_RESERVE;
  if (pool == null || pool.owner != owner || owner._asyncGenerationJob != null
      || owner._asyncGenerationPending || OpexFreightReserveDueBefore()
      || owner._portfolioInvalidated || owner._regenerateAfterLoad)
    return OpexFreightReserveStepBefore(owner);
  local tick = AIController.GetTick();
  if (tick == owner._lastAsyncGenerationTick || tick < pool.mark
      || (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates")
      || OpexAsyncPoolHoldWaiting(owner, pool)) return false;
  local shared = (SCALE_FIX & 32768) != 0;
  local interval = shared ? CATALOG_AIR_INTERVAL : 1;
  if (OpexAsyncAirCatalogPending(owner) && !OpexModePrioHoldsAir()) {
    if (!owner._airBuilt) return false;
    local opening = AIDate.GetYear(AIDate.GetCurrentDate()) == owner._startYear;
    if (shared) interval = opening ? CATALOG_START_INTERVAL : CATALOG_AIR_INTERVAL;
    else if (tick % (opening ? 64 : 16) != 0) return false;
  }
  if (shared && CATALOG_CLOCK.last >= 0
      && (tick - CATALOG_CLOCK.last) / interval < OpexCatalogReserveTicks()) return false;
  if (!OpexFreightReserveWake(pool)) return false;
  owner._lastAsyncGenerationTick = tick;
  ::ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
  OpexFreightReserveResume(pool);
  local end = AIController.GetTick();
  if (shared) {
    // Share the actual clock with the next regular job. Charge the
    // whole slice including any indivisible re-selection.
    CATALOG_CLOCK.last = tick;
    CATALOG_CLOCK.debt = (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) + OPS_PER_TICK - 1) / OPS_PER_TICK;
  }
  local excess = end - tick - (tick - pool.mark);
  pool.mark = excess > 0 ? end + excess : end;
  return true;
}

function OpexFreightReserveLoad(version, data)
{
  ::FREIGHT_RESERVE = null;
  this._loadBeforeFreightReserve(version, data);
}

function OpexFreightReserveInstall()
{
  ::OpexFreightReserveStepBefore <- OpexAsyncRegenStep;
  ::OpexAsyncRegenStep = OpexFreightReserveStep;
  ::OpexFreightReserveDueBefore <- OpexAsyncHasDeferredModeDue;
  ::OpexAsyncHasDeferredModeDue = OpexFreightReserveDue;
  ::OpexFreightReserveBandBefore <- OpexAsyncScanRailBand;
  ::OpexAsyncScanRailBand = OpexFreightReserveBand;
  OpexAI._loadBeforeFreightReserve <- OpexAI.Load;
  OpexAI.Load <- OpexFreightReserveLoad;
}
