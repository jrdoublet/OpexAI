// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Reuse long-distance goods observations without changing the route planner.
// Observe newer inputs first. Goods planning restarts at the oldest line every month.
// The steel samples and quotes are transient, like the rail band iterator.
OpexAI._factory <- null;

function OpexFactoryCargo(label)
{
  local list = AICargoList();
  for (local c = list.Begin(); !list.IsEnd(); c = list.Next())
    if (AICargo.GetCargoLabel(c) == label) return c;
  return -1;
}

function OpexFactoryObserve(owner)
{
  OpexFactoryObserveBase(owner);
  if (owner._lines == null) return;
  local month = OpexLongGoodsCurrentMonth();
  local f = owner._factory;
  if (f.month != month) {
    f.month = month;
    f.next = owner._lines.len();
    if (f.steel == null) f.steel = OpexFactoryCargo("STEL");
    if (f.goods == null) f.goods = OpexLongGoodsFindCargoId();
  }
  if (!f.next) return;
  local mark = OpexOpsMeasureBegin();
  while (f.next && OpexOpsMeasureEnd(mark) < LONG_GOODS_SLICE_OPS) {
    f.next--;
    if (f.next >= owner._lines.len()) continue;
    local line = owner._lines[f.next];
    if (!("mode" in line) || line.mode != "rail" || !("kind" in line) || line.kind != "freight"
        || !("cargo" in line) || line.cargo < 0) continue;
    local steel = AICargo.GetCargoLabel(line.cargo) == "IORE";
    local cargo = steel ? f.steel : f.goods;
    if (cargo < 0) continue;
    local id = OpexLongGoodsFindInputIndustry(line, cargo);
    if (id < 0) continue;
    local rows = steel ? f.rows : f.extra;
    if (!(id in rows) || rows[id].tile != line.originB)
      rows.rawset(id, { tile = line.originB, month = -1, months = [], production = [], residual = [] });
    local row = rows[id];
    if (row.month >= month - 1) continue;
    local production = AIIndustry.GetLastMonthProduction(id, cargo);
    local left = production - AIIndustry.GetLastMonthTransported(id, cargo);
    if (OpexLongGoodsCurrentMonth() != month) break;
    OpexLongGoodsRecordMonth(row, month - 1, production, left > 0 ? left : 0);
  }
}

function OpexFactoryOpen(owner, tile, cargo)
{
  foreach (line in owner._lines) {
    if (!("originA" in line) || line.originA != tile || ("scrapping" in line && line.scrapping)) continue;
    if (("cargo" in line && line.cargo == cargo) || ("cargo2" in line && line.cargo2 == cargo)) return false;
  }
  return true;
}

function OpexFactoryFed(owner, row)
{
  local fed = false;
  foreach (line in owner._lines) {
    if ("originB" in line && line.originB == row.tile && OpexLongGoodsFindInputIndustry(line, row.cargo) == row.id) {
      fed = true;
      break;
    }
  }
  return fed && OpexFactoryOpen(owner, row.tile, row.cargo)
      && OpexOriginCargoWhy(owner._lines, row.tile, row.cargo) == "delivery_end";
}

// A catalogue rebuild alone is not a new locomotive. Keep the actual IDs,
// not table identities or the order in which the catalogue listed them.
function OpexFactoryEngines(cat)
{
  local ids = {};
  foreach (loco in cat.railLocos) ids.rawset(loco.id, true);
  return ids;
}

function OpexFactoryDue(cat, row, last)
{
  if (last == null || last.id != row.id || last.cargo != row.cargo) return true;
  foreach (loco in cat.railLocos) if (!(loco.id in last.engines)) return true;
  if (row.monthly <= last.monthly || last.distance == null) return false;
  if (last.checked == row.monthly) return false;
  local quote = OpexLineEconomics(cat, row.cargo, last.distance, row.monthly, "freight");
  if (quote != null && quote.wagons > last.wagons) return true;
  last.checked = row.monthly;
  return false;
}

// Publish a single quote without advancing rail_next or logging another
// ordinary band. Replace the previous quote in both writers on repricing.
function OpexFactoryPublish(owner, s, generated, row, c)
{
  local portfolio = owner._projects;
  if (portfolio == null || !("candidateGroups" in portfolio)) return;
  local previous = owner._factory.last[row.tile];
  local p = c == null ? null : OpexProjectFromCandidate(c);
  if (p != null && !OpexCandidateStillValidIndexed(p, owner._lines, owner._abandonedPairs,
      OpexRailPublishContext(owner._lines, false))) p = null;
  local key = p == null ? null : OpexProjectKeyFor(p);
  if (key == null && previous.key == null) return;
  local groups = portfolio.candidateGroups;
  local keys = key == null ? [] : [key];
  if (previous.key != null && previous.key != key) keys.append(previous.key);
  foreach (k in keys) {
    if (k in groups) {
      local group = groups[k];
      local kept = [];
      foreach (old in (typeof group == "array" ? group : [group])) {
        if (old.mode != "rail" || OpexProjectIsPersistentSpecial(old) || OpexIsLongGoodsCandidate(old.payload)
            || (k != key && !("factoryId" in old.payload))) kept.append(old);
      }
      if (kept.len()) groups[k] = kept;
      else delete groups[k];
    }
    if (k in s.publishedRailPairs) delete s.publishedRailPairs[k];
  }
  if (!("factoryQuotes" in generated)) generated.factoryQuotes <- {};
  if (previous.key != null && previous.key in generated.factoryQuotes) delete generated.factoryQuotes[previous.key];
  previous.key = key;
  if (p != null) {
    previous.offer = clone c;
    s.publishedRailPairs.rawset(key, true);
    generated.factoryQuotes.rawset(key, p);
    OpexProjectRememberAll(groups, p, { modeCandidates = 0, modeAlternatives = 0 });
  }
  OpexProjectsRecountGroups(portfolio);
  owner._projects = OpexReselectProjects(portfolio, OpexAvailableCapital(), owner._abandonedPairs, owner._lines);
  owner._ranked = owner._projects.rail;
}

// Keep the published offers out of the running top-K. Otherwise each
// ordinary band pays to sort them again, even on an empty scan. Integrate
// them once before the ordinary site, pickup and refusal checks.
function OpexFactoryMerge(generated, lines, abandoned)
{
  if ("factoryQuotes" in generated && generated.factoryQuotes.len()) {
    local quotes = generated.factoryQuotes;
    local kept = [];
    foreach (p in generated.projects) {
      if (!(OpexProjectKeyFor(p) in quotes) || OpexProjectIsPersistentSpecial(p)
          || OpexIsLongGoodsCandidate(p.payload)) kept.append(p);
    }
    foreach (p in quotes) {
      if (!OpexFactoryFed(this, { id = p.payload.factoryId, tile = p.src, cargo = p.cargo })) continue;
      kept.append(p);
      generated.rail.all++;
      generated.freightCargo = p.cargo;
    }
    generated.projects = kept;
    delete generated.factoryQuotes;
  }
  OpexFactoryMergeBase(generated, lines, abandoned);
}

// One source, all destinations. Use the normal freight model directly:
// the observed residual already excludes the cargo taken by competitors.
function OpexFactoryScan(owner, s, generated, row)
{
  local cat = clone owner._catalog;
  cat.bounds = clone OpexCatalogBounds(cat);
  cat.bounds.railMax = OpexMapManhattanSpan();
  local cargo = row.cargo;
  local stats = OpexRailCandidateStats(), speeds = {};
  local best = null;
  local refresh = OpexRailLotLines(owner, s);
  while (refresh.getstatus() != "dead") {
    resume refresh;
    if (refresh.getstatus() != "dead") yield null;
  }
  local lines = s.lines;
  local batch = s.railBatch;
  local distance = null;
  local towns = AICargo.GetCargoLabel(cargo) == "GOOD";
  local table = towns ? cat.townAcceptors : cat.acceptors;
  if (!(cargo in table) || !table[cargo].len()) return;
  foreach (index in table[cargo]) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local site = towns ? index : cat.industries[index];
    if (site.id < 0 || site.tile == row.tile || OpexRailBatchServed(batch, lines, site.tile)) continue;
    local key = "freight|" + cargo + "|" + row.id + "|" + (towns ? "t" + site.id : site.id);
    if (key in owner._abandonedPairs) continue;
    if (distance == null) distance = AIMap.DistanceManhattan(row.tile, site.tile);
    local c = OpexMakeCandidate(cat, "freight", cargo, row.tile, site.tile, row.monthly,
        false, stats, !towns && ("isTransformer" in site) && site.isTransformer, null, speeds);
    if (c == null || (best != null && c.profitAnnual <= best.profitAnnual)) continue;
    c.originCargoKeep <- "delivery_end";
    c.factoryId <- row.id;
    if (towns) c.dstTown <- site.id;
    best = c;
  }
  while (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") yield null;
  // The observer can advance the sample in place while the scan sleeps.
  local now = OpexLongGoodsCurrentMonth();
  if (!OpexLongGoodsSampleFresh(row.sampleMonth, now) || !OpexFactoryFresh(row.sample, now)
      || !OpexFactoryFed(owner, row)) return;
  local last = owner._factory.last;
  local prior = row.tile in last ? last[row.tile].key : null;
  if (best != null && (OpexOriginServed(owner._lines, best.dst, false)
      || (OpexAbandonedPairKey(best) in owner._abandonedPairs))) return;
  if (best != null && !OpexFactoryValid(owner, best)) return;
  // Even an unprofitable first scan needs a consist for comparison.
  local quote = best;
  if (best != null) distance = best.distance;
  else if (distance != null) quote = OpexLineEconomics(cat, cargo, distance, row.monthly, "freight");
  last.rawset(row.tile, { id = row.id, cargo = cargo, monthly = row.monthly, engines = OpexFactoryEngines(cat),
      wagons = quote == null ? 0 : quote.wagons, distance = distance, checked = null, key = prior,
      offer = null });
  OpexFactoryPublish(owner, s, generated, row, best);
}

function OpexFactoryFresh(sample, now)
{
  return OpexLongGoodsSampleFresh(sample.month, now) && OpexLongGoodsSourceDurable(sample)
      && OpexLongGoodsMeanValue(sample.residual) > 0;
}

// A read outside the lot writer must not consume its invalidation.
function OpexFactoryValid(owner, c)
{
  if (!(RAIL_LOT_FRESH & 2)) return true;
  local prior = owner._lotSites;
  local valid = OpexLotSiteValid(OpexLotSites(owner), c);
  owner._lotSites = prior;
  return valid;
}

function OpexFactoryStep(owner, s, generated)
{
  local f = owner._factory;
  if (LONG_GOODS_STATE == null) return;
  local cat = owner._catalog;
  local now = OpexLongGoodsCurrentMonth();
  local queue = [];
  local carry = !("factoryStarted" in s);
  s.factoryStarted <- true;
  foreach (rows in [LONG_GOODS_STATE.rows, f.rows]) {
    if (!rows.len() && (rows == f.rows || !f.extra.len())) continue;
    local cargo = rows == f.rows ? f.steel : ("lotGoods" in s ? s.lotGoods : OpexLongGoodsFindCargoId());
    if (cargo == null || cargo < 0 || !(cargo in cat.producers) || !(cargo in cat.locoByCargoWagons)) continue;
    local sinks = rows == f.rows ? cat.acceptors : cat.townAcceptors;
    if (!(cargo in sinks) || !sinks[cargo].len()) continue;
    foreach (idx in cat.producers[cargo]) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local site = cat.industries[idx];
      local row = site.id in rows ? rows[site.id] : null;
      if (rows != f.rows && site.id in f.extra) {
        local extra = f.extra[site.id];
        if (extra.tile == site.tile && (row == null || extra.month >= row.month)
            && OpexFactoryFresh(extra, now)) row = extra;
      }
      if (row == null || row.tile != site.tile || !OpexFactoryFresh(row, now)) continue;
      local item = { id = site.id, cargo = cargo, tile = site.tile,
          monthly = OpexLongGoodsMeanValue(row.residual), sample = row, sampleMonth = row.month };
      queue.append(item);
      // A new lot replaces all rail groups at merge. Carry its still valid
      // quotes once, without another sweep of the destinations.
      if (!carry || !(site.tile in f.last)) continue;
      local last = f.last[site.tile];
      local c = last.offer;
      if (c == null || last.id != site.id || last.cargo != cargo || last.key in s.publishedRailPairs
          || !OpexFactoryFed(owner, item) || !OpexFactoryValid(owner, c)
          || OpexAbandonedPairKey(c) in owner._abandonedPairs || OpexOriginServed(owner._lines, c.dst, false)) continue;
      // Only the private batch needs a copy. FilterLiveRail rebuilds its
      // top list from projects and checks for refusals before merging.
      if (!("factoryQuotes" in generated)) generated.factoryQuotes <- {};
      generated.factoryQuotes.rawset(last.key, OpexProjectFromCandidate(clone c));
      s.publishedRailPairs.rawset(last.key, true);
    }
  }
  for (local i = 0; i < queue.len(); i++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local pos = (f.cursor + i) % queue.len();
    local row = queue[pos];
    local last = row.tile in f.last ? f.last[row.tile] : null;
    if (!OpexFactoryDue(cat, row, last) || !OpexFactoryFed(owner, row)) continue;
    f.cursor = pos + 1;
    local scan = OpexFactoryScan(owner, s, generated, row);
    while (scan.getstatus() != "dead") {
      resume scan;
      if (scan.getstatus() != "dead") yield null;
    }
    return;
  }
}

// Capture the generated pool in the generator's own environment. The
// underlying writer still updates scope.finished and scope.index itself.
function OpexFactoryRecord(owner, s, generated, unit, candidates, stats)
{
  OpexFactoryRecordBase(owner, s, generated, unit, candidates, stats);
  if (unit.kind != "long_goods" && !("lotReplay" in unit)) s.factoryPending <- generated;
}

function OpexFactoryGenerate(owner, s)
{
  local child = OpexFactoryGenerateBase(owner, s);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() == "dead") break;
    yield null;
    if (!("factoryPending" in s)) continue;
    local work = OpexFactoryStep(owner, s, s.factoryPending);
    delete s.factoryPending;
    while (work.getstatus() != "dead") {
      resume work;
      if (work.getstatus() != "dead") yield null;
    }
  }
}

function OpexFactoryMatch(p, unit)
{
  return !(p != null && "payload" in p && p.payload != null && "factoryId" in p.payload)
      && OpexFactoryMatchBase(p, unit);
}

// Let the existing comparator decide which offer survives. Give a
// duplicate a temporary slot so it cannot evict an unrelated project.
function OpexFactoryInsert(best, p, field, limit, early = false, historic = false)
{
  if (p.mode != "rail" || p.kind != "freight"
      || (!(p.src in this._factory.last && p.cargo == this._factory.last[p.src].cargo)
          && !OpexIsLongGoodsCandidate(p.payload)
          && !("originCargoKeep" in p.payload && p.payload.originCargoKeep == "delivery_end")))
    return OpexFactoryInsertBase(best, p, field, limit, early, historic);
  if (!OpexFactoryOpen(this, p.src, p.cargo)) return;
  OpexFactoryInsertBase(best, p, field, limit + 1, early, historic);
  local seen = false;
  foreach (i, q in best) {
    if (q.mode != "rail" || q.kind != "freight" || q.src != p.src || q.cargo != p.cargo) continue;
    if (seen) { best.remove(i); break; }
    seen = true;
  }
  if (best.len() > limit) best.pop();
}

function OpexFactoryBuild(catalog, budget, c, ratio, cap = null)
{
  local stale = false;
  if ("factoryId" in c) {
    stale = !OpexFactoryValid(this, c) || AIIndustry.GetIndustryID(c.src) != c.factoryId
        || !OpexFactoryFed(this, { id = c.factoryId, tile = c.src, cargo = c.cargo });
  } else if (OpexIsLongGoodsCandidate(c)) stale = !OpexFactoryOpen(this, c.src, c.cargo);
  if (stale)
    return { ok = false, reason = "STALE", iterations = 0, opcodes = 0, error = 0 };
  if (cap == null) return OpexFactoryBuildBase(catalog, budget, c, ratio);
  return OpexFactoryBuildBase(catalog, budget, c, ratio, cap);
}

function OpexOnIndustryCloseFactory(event)
{
  this._onIndustryCloseBeforeFactory(event);
  local closed = AIEventIndustryClose.Convert(event);
  if (closed == null) return;
  local id = closed.GetIndustryID();
  if (id in this._factory.extra) delete this._factory.extra[id];
  if (id in this._factory.rows) delete this._factory.rows[id];
  foreach (tile, row in clone this._factory.last) if (row.id == id) delete this._factory.last[tile];
}

// Settings run after all optional list and band wrappers have been installed.
// A reload in the same VM must bind the new controller, not wrap twice.
function OpexLoadSettingsFactory()
{
  OpexLoadSettingsBeforeFactory();
  this._factory = { month = -1, next = 0, steel = null, goods = null, rows = {}, extra = {}, last = {}, cursor = 0 };
  if (OpexAsyncGenerateRail != OpexFactoryGenerate) {
    ::OpexFactoryGenerateBase <- OpexAsyncGenerateRail;
    ::OpexAsyncGenerateRail = OpexFactoryGenerate;
    ::OpexRailBandsLogged = OpexFactoryGenerate;
    // Same iterator for the revisit bits (8 or 16) and bit 64.
    if (RAIL_LOT_FRESH & (24 | 64)) {
      ::OpexFactoryRecordBase <- OpexLotRecord;
      ::OpexLotRecord = OpexFactoryRecord;
      ::OpexFactoryMatchBase <- OpexLotRevisitMatch;
      ::OpexLotRevisitMatch = OpexFactoryMatch;
    } else {
      ::OpexFactoryRecordBase <- OpexRailLotPublishBand;
      ::OpexRailLotPublishBand = OpexFactoryRecord;
    }
    ::OpexFactoryObserveBase <- OpexLongGoodsObserveFactories;
    ::OpexLongGoodsObserveFactories = OpexFactoryObserve;
    ::OpexFactoryMergeBase <- OpexAsyncFilterLiveRail;
    ::OpexFactoryBuildBase <- OpexBuildLine;
    ::OpexFactoryInsertBase <- OpexProjectInsertDefensive;
  }
  ::OpexAsyncFilterLiveRail = OpexFactoryMerge.bindenv(this);
  // Keep the billing hooks installed across a same-VM restart.
  if (OpexBuildLine == OpexBuildLineBilled) OPEX_RAIL_BILL.line = OpexFactoryBuild.bindenv(this);
  else ::OpexBuildLine = OpexFactoryBuild.bindenv(this);
  ::OpexProjectInsertDefensive = OpexFactoryInsert.bindenv(this);
}

::OpexLoadSettingsBeforeFactory <- OpexLoadSettings;
::OpexLoadSettings = OpexLoadSettingsFactory;
OpexAI._onIndustryCloseBeforeFactory <- OpexAI._onIndustryClose;
OpexAI._onIndustryClose <- OpexOnIndustryCloseFactory;
