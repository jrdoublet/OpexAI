// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// A layer that the batch itself rebuilt may be newer than the owner's copy.
// Compare the owner with its original table until it publishes a replacement.
function OpexRailLotChanged(s, current, field)
{
  if (current[field] == s.railScanCatalog[field]) return false;
  return !(field in s.initial) || current[field] != s.initial[field];
}

// The owner may have changed during the scan or after rail finished.
// Both writers compare individual fields: suppress the entire older layer
// so even a scalar still equal to its initial value cannot be overwritten.
// All layer readers have finished by the first rail band publication.
function OpexRailLotProtect(owner, s)
{
  for (local i = s.layers.len() - 1; i >= 0; i--) {
    local layer = s.layers[i];
    local field = null;
    if ((RAIL_LOT_FRESH & 1) && layer == "engines.rail") field = "railLocos";
    if ((RAIL_LOT_FRESH & 2) && layer == "industries") field = "industries";
    if ((RAIL_LOT_FRESH & 2) && layer == "towns") field = "townAcceptors";
    if (field == null) continue;
    local live = owner._catalog[field];
    if (live != s.initial[field] && live != s.catalog[field]) s.layers.remove(i);
  }
}

function OpexRailLotPublishBand(owner, s, generated, unit, candidates, stats)
{
  OpexRailLotProtect(owner, s);
  ::OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
}

function OpexRailLotPublish(owner, s)
{
  if ("railScanCatalog" in s) OpexRailLotProtect(owner, s);
  OpexRailLotBasePublish(owner, s);
}

// Do not rerun OpexFreightCargoOrder (possibly cached for the month)
// or the tariff probes. Reuse an existing complete distance partition.
// Without a freight template, cover the map once. Keep the unread queue
// in place for rail_next and insert each new cargo's opening band first.
function OpexRailLotAddCargo(s, units, index)
{
  local cat = s.railScanCatalog;
  local known = {};
  local model = [];
  local goods = false;
  foreach (u in units) {
    if (u.kind == "long_goods") goods = true;
    if (u.kind != "freight") continue;
    known.rawset(u.cargo, true);
    if (!model.len() || u.cargo == model[0].cargo) model.append(u);
  }
  local added = [];
  foreach (cargo, sources in cat.producers) {
    if (cargo in known || cargo == cat.paxCargo || !sources.len()) continue;
    if (cat.locoByCargoWagons != null && !(cargo in cat.locoByCargoWagons)) continue;
    added.append(cargo);
  }
  added.sort();
  local span = cat.bounds.railMax;
  foreach (cargo in added) {
    local bands = [];
    foreach (u in model) OpexAsyncAddRailBand(bands, "freight", cargo, u.low, u.high, 0, span);
    if (!bands.len()) OpexAsyncAddRailBand(bands, "freight", cargo, 0, span, 0, span);
    units.insert(++index, bands[0]);
    for (local n = 1; n < bands.len(); n++) {
      local u = bands[n];
      if (CATALOG_LEAN & 2) u.leanWindow <- null;
      units.append(u);
    }
  }
  if (!goods && "lotGoods" in s && s.lotGoods >= 0 && s.lotGoods in cat.producers)
    units.append({ kind = "long_goods", cargo = s.lotGoods, low = LONG_GOODS_DISTANCE_MIN,
        high = LONG_GOODS_DISTANCE_MAX, examined = -1, inBand = -1, evaluated = -1, produced = 0 });
  s.railBandCount = units.len();
  return added.len() > 0;
}

// leanWindow holds row numbers, not IDs. Reinstall one plan per cargo on
// the first unread indexed band, even if the previous plan is long gone.
function OpexRailLotWindows(units, index)
{
  local plans = {};
  for (local i = index; i < units.len(); i++) {
    local u = units[i];
    if (!("leanWindow" in u)) continue;
    if ("leanPlan" in u) delete u.leanPlan;
    if (!(u.cargo in plans)) {
      plans.rawset(u.cargo, []);
      u.leanPlan <- plans[u.cargo];
    }
    u.leanWindow = { low = u.low, high = u.high, sinks = [], towns = [] };
    plans[u.cargo].append(u.leanWindow);
  }
}

// Lines are normally mutated in place. Their layer revision is independent
// of the abandonment table: ASYNC_ABANDON_SKIP_BUMP allows a removal and
// a new refusal in the same table, at the same size and revision.
function OpexRailLotLines(owner, s)
{
  while (!("lotLines" in s) || s.lotLines.revision != owner._layerRevisions.lines
      || s.lotLines.source != owner._lines) {
    local revision = owner._layerRevisions.lines;
    local source = owner._lines;
    local lines = [], buckets = {};
    local radius = ORIGIN_SEPARATION - 1;
    local indexed = true;
    foreach (line in source) {
      if (ASYNC_REGEN_WORK_MARK != null && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
        yield null;
        if (revision != owner._layerRevisions.lines || source != owner._lines) break;
      }
      local copy = OpexAsyncSnapshotLines([line])[0];
      lines.append(copy);
      if (!indexed || ("mode" in copy && copy.mode != "rail" && copy.mode != "road")) continue;
      // Preserve OpexOriginBuckets order and its all-or-nothing fallback.
      if (!("originA" in copy) || !("originB" in copy)) { indexed = false; continue; }
      local first = null;
      foreach (tile in [copy.originA, copy.originB]) {
        if (typeof tile != "integer" || !AIMap.IsValidTile(tile)) { indexed = false; break; }
        local x = radius == 0 ? tile : AIMap.GetTileX(tile);
        for (local key = x - radius; key <= x + radius; key++) {
          if (first != null && abs(key - first) <= radius) continue;
          if (!(key in buckets)) buckets.rawset(key, [copy]);
          else buckets[key].append(copy);
        }
        first = x;
      }
    }
    if (revision != owner._layerRevisions.lines || source != owner._lines) continue;
    s.lotLines <- { revision = revision, source = source.weakref() };
    s.lines = lines;
    if (!("railBatch" in s)) s.railBatch <- { speeds = {} };
    local batch = s.railBatch;
    batch.index <- indexed ? { lines = lines, buckets = buckets, exact = radius == 0 } : null;
    batch.served <- {};
    batch.release <- {};
    ::OpexSitableCache = {};
  }
  s.abandoned = clone owner._abandonedPairs;
}

function OpexLotSame(a, b)
{
  local pending = [[a, b]];
  while (pending.len()) {
    local pair = pending.pop();
    local x = pair[0], y = pair[1];
    if (x == y) continue;
    if (typeof x != typeof y || (typeof x != "array" && typeof x != "table")
        || x.len() != y.len()) return false;
    foreach (key, value in x) {
      if (ASYNC_REGEN_WORK_MARK != null && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      if (!(key in y)) return false;
      if (value != y[key]) pending.append([value, y[key]]);
    }
  }
  return true;
}

// Only this rail view follows the owner. The other modes, lineState and
// Layer acknowledgements still refer to the snapshot at batch opening.
function OpexRailLotFresh(owner, s, units, index)
{
  local current = owner._catalog;
  local cat = s.railScanCatalog;
  local trains = (RAIL_LOT_FRESH & 1) && OpexRailLotChanged(s, current, "railLocos");
  local sites = (RAIL_LOT_FRESH & 2) && OpexRailLotChanged(s, current, "industries");
  local towns = (RAIL_LOT_FRESH & 2) && OpexRailLotChanged(s, current, "townAcceptors");
  if (trains || sites || towns) {
    current = clone current;
    // Adopt equal replacement tables once, without discarding derived data.
    foreach (layer in ["engines.rail", "industries", "towns"]) {
      if (!(layer == "towns" ? towns : layer == "industries" ? sites : trains)) continue;
      local fields = layer == "towns" ? ["townAcceptors"] : OpexAsyncLayerCatalogFields(layer);
      local same = true;
      foreach (field in fields) {
        if (cat[field] == current[field]) continue;
        local comparison = OpexLotSame(cat[field], current[field]);
        while (comparison.getstatus() != "dead") {
          same = resume comparison;
          if (comparison.getstatus() != "dead") yield null;
        }
        if (!same) break;
      }
      if (!same) continue;
      foreach (field in fields) cat[field] = current[field];
      if (layer == "towns") towns = false;
      else if (layer == "industries") sites = false;
      else trains = false;
    }
  }
  if (trains) {
    // Bit 128 : la reserve garde ses paires et les rechiffre elle-meme.
    if ((RAIL_PAX_BIG_MAP & 8) && RAIL_PAX_RESERVE != null && !(RAIL_PAX_BIG_MAP & 128)
        && !OpexReserveTrains(cat, current)) {
      OpexReserveStop();
      ::RAIL_PAX_RESERVE = null;
    }
    foreach (field in OpexAsyncLayerCatalogFields("engines.rail")) cat[field] = current[field];
    if (current.bounds != null) {
      local span = cat.bounds.railMax;
      cat.bounds = clone current.bounds;
      cat.bounds.railMax = span;
    }
    // Cruise tables also own freightBounds and the effective-speed cache.
    if ("railBatch" in s) s.railBatch.speeds = {};
    if ("lotTierBatch" in s && owner._projects != null && "candidateGroups" in owner._projects) {
      local update = OpexLotHeldPrices(owner, s);
      while (update.getstatus() != "dead") {
        resume update;
        if (update.getstatus() != "dead") yield null;
      }
    }
  }
  if (sites) foreach (field in OpexAsyncLayerCatalogFields("industries")) cat[field] = current[field];
  // The town ranking and its tier boundaries still refer to the opening towns.
  if (towns) cat.townAcceptors = current.townAcceptors;
  if (trains || sites || towns) ::OpexSitableCache = {};
  local added = (trains || sites) && OpexRailLotAddCargo(s, units, index);
  if ((CATALOG_LEAN & 2) && (sites || towns || added)) OpexRailLotWindows(units, index);
  if (RAIL_LOT_FRESH & 4) {
    local work = OpexRailLotLines(owner, s);
    while (work.getstatus() != "dead") {
      resume work;
      if (work.getstatus() != "dead") yield null;
    }
  }
}

// Bind only the rail band generator. The inner scan has already chosen its
// inputs when it yields. Neither the catch-up slices nor the reserve nor
// the independent sliced reader can re-enter this boundary.
function OpexRailLotUnits(catalog)
{
  this.units = ::OpexAsyncBuildRailUnits.bindenv(this)(catalog);
  return this.units;
}

// Remember the lookup already made by OpexAsyncBuildRailUnits even when
// no goods producer existed and the original queue has no long-haul goods unit.
function OpexRailLotGoodsId()
{
  this.job.lotGoods <- ::OpexLongGoodsFindCargoId();
  return this.job.lotGoods;
}

function OpexRailLotScan(s, unit, out, stats)
{
  local work = OpexRailLotFresh(this.owner, s, this.units, this.index++);
  while (work.getstatus() != "dead") {
    resume work;
    if (work.getstatus() != "dead") yield null;
  }
  // For sparse cargos the ordinary reader checks fewer distances across
  // all remaining bands than the lean plan would initialise in one pass.
  if ((RAIL_LOT_FRESH & 2) && "leanWindow" in unit) {
    local cat = s.railScanCatalog, cargo = unit.cargo;
    local sources = cargo in cat.producers ? cat.producers[cargo].len() : 0;
    local sinks = cargo in cat.acceptors ? cat.acceptors[cargo].len() : 0;
    if (cargo in cat.townAcceptors) sinks += cat.townAcceptors[cargo].len();
    if ("leanPlan" in unit) {
      local span = 0;
      foreach (window in unit.leanPlan) span += window.high - window.low + 1;
      if (sources * sinks * unit.leanPlan.len() <= span)
        foreach (window in unit.leanPlan) window.direct <- true;
    }
    if (unit.leanWindow != null && "direct" in unit.leanWindow) {
      delete unit.leanWindow;
      if ("leanPlan" in unit) delete unit.leanPlan;
    }
  }
  local scan = ::OpexAsyncScanRailBand(s, unit, out, stats);
  while (scan.getstatus() != "dead") {
    resume scan;
    if (scan.getstatus() != "dead") yield null;
  }
}

// The dedicated long-haul goods reader uses the ordinary distance limit, not the rail scan's
// map span. Both the logged and the ordinary generator call it directly.
function OpexRailLotGoodsView(scope)
{
  local s = scope.job;
  local catalog = clone s.railScanCatalog;
  catalog.bounds = clone catalog.bounds;
  catalog.bounds.railMax = s.catalog.bounds.railMax;
  return catalog;
}

function OpexRailLotGoods(catalog, lines, out, stats, abandoned, profile, cruise, cargo)
{
  local work = OpexRailLotFresh(this.owner, this.job, this.units, this.index++);
  while (work.getstatus() != "dead") {
    resume work;
    if (work.getstatus() != "dead") yield null;
  }
  local view = OpexRailLotGoodsView(this);
  local scan = ::OpexAsyncFreightCandidates(view, this.job.lines, out, stats, this.job.abandoned, profile, cruise, cargo);
  while (scan.getstatus() != "dead") {
    resume scan;
    if (scan.getstatus() != "dead") yield null;
  }
}

function OpexRailLotGoodsLogged(unit, catalog, lines, out, stats, abandoned, profile, cruise, cargo)
{
  local work = OpexRailLotFresh(this.owner, this.job, this.units, this.index++);
  while (work.getstatus() != "dead") {
    resume work;
    if (work.getstatus() != "dead") yield null;
  }
  local view = OpexRailLotGoodsView(this);
  local scan = ::OpexRailGoodsLogged(unit, view, this.job.lines, out, stats, this.job.abandoned, profile, cruise, cargo);
  while (scan.getstatus() != "dead") {
    resume scan;
    if (scan.getstatus() != "dead") yield null;
  }
}

function OpexRailLotGenerate(owner, s)
{
  local lines = s.lines;
  local abandoned = s.abandoned;
  local scope = { owner = owner, job = s, units = null, index = 0,
      OpexAsyncPublishRailBand = OpexRailLotPublishBand,
      OpexLongGoodsFindCargoId = OpexRailLotGoodsId,
      OpexAsyncBuildRailUnits = OpexRailLotUnits, OpexAsyncScanRailBand = OpexRailLotScan,
      OpexAsyncFreightCandidates = OpexRailLotGoods, OpexRailGoodsLogged = OpexRailLotGoodsLogged };
  local generate = DECISION_LOG ? OpexRailLotBaseLogged : OpexRailLotBase;
  local child = generate.bindenv(scope)(owner, s);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  // The asynchronous generator builds its modes sequentially. Leave the other consumers
  // their original snapshots even when rail ran first.
  s.lines = lines;
  s.abandoned = abandoned;
}

// rail_list_first can replace both generators. The annual guard selects
// the logged one later in Start.
function OpexLoadRailListFirstFresh()
{
  OpexLoadRailListFirstBeforeFresh();
  ::OpexRailLotBase <- OpexAsyncGenerateRail;
  ::OpexRailLotBaseLogged <- OpexRailBandsLogged;
  ::OpexRailLotBasePublish <- OpexAsyncRegenPublish;
  ::OpexAsyncRegenPublish = OpexRailLotPublish;
  ::OpexAsyncGenerateRail = OpexRailLotGenerate;
  ::OpexRailBandsLogged = OpexRailLotGenerate;
}

::OpexLoadRailListFirstBeforeFresh <- OpexLoadRailListFirst;
::OpexLoadRailListFirst = OpexLoadRailListFirstFresh;
