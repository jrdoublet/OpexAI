// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour ceder la main entre les lots de candidats rail.

function OpexAsyncGenerateRailDue(owner, s)
{
  ::OpexSitableCache = {};
  local generated = OpexAsyncEmptyGeneratedPools(s.seed);
  local stats = OpexRailCandidateStats();
  generated.rail = { all = 0, candidates = [], best = [],
      bands = [0, 0, 0, 0], stats = stats, opcodes = 0, profile = null };
  local catalog = clone s.catalog;
  catalog.bounds = clone OpexCatalogBounds(s.catalog);
  catalog.bounds.railMax = OpexMapManhattanSpan();
  s.railScanCatalog <- catalog;
  s.publishedRailPairs <- {};
  local units = OpexAsyncBuildRailUnits(s.catalog);
  s.railBandCount <- units.len();
  s.railBandsCompleted <- 0;
  s.throttleRailBands <- false;
  s.listUnits <- units;
  s.listIndex <- 0;
  s.listUntil <- 0;
  foreach (index, unit in units) {
    s.listIndex = index;
    while (true) {
      local next = OpexListDueIndex(owner, s);
      if (next > index) {
        unit = units.remove(next);
        units.insert(index, unit);
      }
      if (("tier" in unit) || !LIST_DUE_REST
          || !OpexRailListRest(owner, s.snapshot)) break;
      s.listWaiting <- true;
      s.yieldTickToBuild <- true;
      yield null;
    }
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateRail",
        "rail:" + unit.kind + ":" + unit.low + "-" + unit.high, index);
    local candidates = [];
    if (unit.kind == "long_goods") {
      local child = OpexAsyncFreightCandidates(s.catalog, s.lines, candidates, stats,
          s.abandoned, null, null, unit.cargo);
      while (child.getstatus() != "dead") { OpexListDueRead(s, child); yield null; }
    } else {
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
      local child = OpexAsyncScanRailBand(s, unit, candidates, stats);
      while (child.getstatus() != "dead") {
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
        OpexListDueRead(s, child);
        yield null;
      }
    }
    /* Leave the portfolio writer alone while its other regeneration owns it. */
    while (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates")
      yield null;
    /* rail_search_pool_hold bit 1 : la bande se publie (et se reselectionne)
     * apres l'A* de ligne neuve en cours et sa pose, sans attendre les
     * recherches suivantes. Au defaut, rien n'est evalue ni pose dans s. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0) {
      if (OpexAsyncPoolHoldBegin(owner, s, "band_publish", index))
        while (OpexAsyncPoolHoldWaiting(owner, s)) yield null;
      s.poolHoldSearch <- null;
    }
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncPublishRailBand", unit.kind, index);
    OpexAsyncOpenRailGateBand(owner, s);
    OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
    s.listIndex = index + 1;
    s.listUntil = 0;
    s.listMark <- null;
    yield null;
  }
  delete s.listUnits;
  s.outputs.rawset("rail", generated);
  s.seed.freightCargo = generated.freightCargo;
}

function OpexRailBandsLoggedDue(owner, s)
{
  ::OpexSitableCache = {};
  local generated = OpexAsyncEmptyGeneratedPools(s.seed);
  local stats = OpexRailCandidateStats();
  generated.rail = { all = 0, candidates = [], best = [],
      bands = [0, 0, 0, 0], stats = stats, opcodes = 0, profile = null };
  local catalog = clone s.catalog;
  catalog.bounds = clone OpexCatalogBounds(s.catalog);
  catalog.bounds.railMax = OpexMapManhattanSpan();
  s.railScanCatalog <- catalog;
  s.publishedRailPairs <- {};
  local units = OpexAsyncBuildRailUnits(s.catalog);
  s.railBandCount <- units.len();
  s.railBandsCompleted <- 0;
  s.throttleRailBands <- false;
  s.listUnits <- units;
  s.listIndex <- 0;
  s.listUntil <- 0;
  foreach (index, unit in units) {
    s.listIndex = index;
    while (true) {
      local next = OpexListDueIndex(owner, s);
      if (next > index) {
        unit = units.remove(next);
        units.insert(index, unit);
      }
      if (("tier" in unit) || !LIST_DUE_REST
          || !OpexRailListRest(owner, s.snapshot)) break;
      s.listWaiting <- true;
      s.yieldTickToBuild <- true;
      yield null;
    }
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateRail",
        "rail:" + unit.kind + ":" + unit.low + "-" + unit.high, index);
    local candidates = [];
    unit.boundRejected <- 0;
    unit.airRejected <- 0;
    unit.abandonedRejected <- 0;
    unit.roomRejected <- 0;
    unit.emptyRejected <- 0;
    unit.sourceRejected <- 0;
    local row = { index = index + 1, unit = unit, stats = stats, initial = clone stats,
        towns = catalog.towns.len(), slices = 0, last = -1, ops = 0, out = candidates };
    s.bandLog <- row;
    if (unit.kind == "long_goods") {
      local child = OpexRailGoodsLogged(unit, s.catalog, s.lines, candidates, stats,
          s.abandoned, null, null, unit.cargo);
      while (child.getstatus() != "dead") {
        local costMark = OpexOpsMeasureBegin();
        OpexListDueRead(s, child);
        OpexRailBandCharge(row, s.slices, costMark);
        yield null;
      }
    } else {
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
      local child = OpexAsyncScanRailBand(s, unit, candidates, stats);
      while (child.getstatus() != "dead") {
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
        local costMark = OpexOpsMeasureBegin();
        OpexListDueRead(s, child);
        OpexRailBandCharge(row, s.slices, costMark);
        yield null;
      }
    }
    /* Leave the portfolio writer alone while its other regeneration owns it. */
    while (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates")
      yield null;
    /* rail_search_pool_hold bit 1 : la bande se publie (et se reselectionne)
     * apres l'A* de ligne neuve en cours et sa pose, sans attendre les
     * recherches suivantes. Au defaut, rien n'est evalue ni pose dans s. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0) {
      if (OpexAsyncPoolHoldBegin(owner, s, "band_publish", index))
        while (OpexAsyncPoolHoldWaiting(owner, s)) yield null;
      s.poolHoldSearch <- null;
    }
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncPublishRailBand", unit.kind, index);
    OpexAsyncOpenRailGateBand(owner, s);
    local publishMark = OpexOpsMeasureBegin();
    OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
    s.listIndex = index + 1;
    s.listUntil = 0;
    s.listMark <- null;
    OpexRailBandCharge(row, s.slices, publishMark);
    OpexRailBandPrint(s, "done");
    delete s.bandLog;
    yield null;
  }
  delete s.listUnits;
  s.outputs.rawset("rail", generated);
  s.seed.freightCargo = generated.freightCargo;
}
