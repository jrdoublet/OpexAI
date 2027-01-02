// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour ceder la main entre les lots de candidats rail.

function OpexAsyncGenerateRailListFirst(owner, s)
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
  foreach (index, unit in units) {
    while (!("tier" in unit) && OpexRailListRest(owner, s.snapshot)) {
      // Break the enclosing slice too, even if it still has opcode credit.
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
      while (child.getstatus() != "dead") { resume child; yield null; }
    } else {
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
      local child = OpexAsyncScanRailBand(s, unit, candidates, stats);
      while (child.getstatus() != "dead") {
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
        resume child;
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
    yield null;
  }
  s.outputs.rawset("rail", generated);
  s.seed.freightCargo = generated.freightCargo;
}

function OpexRailBandsLoggedListFirst(owner, s)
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
  foreach (index, unit in units) {
    while (!("tier" in unit) && OpexRailListRest(owner, s.snapshot)) {
      // Break the enclosing slice too, even if it still has opcode credit.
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
        resume child;
        OpexRailBandCharge(row, s.slices, costMark);
        yield null;
      }
    } else {
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
      local child = OpexAsyncScanRailBand(s, unit, candidates, stats);
      while (child.getstatus() != "dead") {
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
        local costMark = OpexOpsMeasureBegin();
        resume child;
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
    OpexRailBandCharge(row, s.slices, publishMark);
    OpexRailBandPrint(s, "done");
    delete s.bandLog;
    yield null;
  }
  s.outputs.rawset("rail", generated);
  s.seed.freightCargo = generated.freightCargo;
}

function OpexContinueCandidateSlicesListFirst(owner, task, opsBudget, deadlineTick)
{
  local mark = OpexOpsMeasureBegin();
  local startTick = AIController.GetTick();
  local progressed = false;
  if (!("candidateSliceState" in task) || task.candidateSliceState == null) {
    if (!("candidateSliceRequest" in task) || task.candidateSliceRequest == null) return false;
    if (owner._projects == null) return false;
    /* AIR initial d'abord ; une publication suffit, ne pas attendre un scan
     * perpetuellement renouvele (risque de famine). */
    if (MODE_AIR && ("airRebuildState" in task) && task.airRebuildState != null
        && !task.airRebuildState.published) return false;
    OpexStartCandidateSlices(owner, task);
    progressed = true;
  }
  local s = task.candidateSliceState;
  local firstUnit = s.unit, started = progressed;
  while (s.unit < s.units.len()) {
    if (progressed && (OpexOpsMeasureEnd(mark) >= opsBudget
        || AIController.GetTick() != startTick
        || AIController.GetTick() >= deadlineTick
        || AIController.GetOpsTillSuspend() < 2000)) return OpexYieldCandidateSlice(s, mark, opsBudget);
    progressed = true;
    local u = s.units[s.unit];
    if (s.phase == "init" && u.mode == "rail" && !u.pax
        && OpexRailListRest(owner, s.revisions)) return s.unit != firstUnit || started;
    if (s.phase == "init") { OpexPrepareCandidateUnit(s, u); continue; }
    local n = s.context.n;
    if (s.phase == "prepare") {
      local c = s.context;
      local towns = c.towns, sources = c.sources, sinks = c.sinks, townSinks = c.townSinks;
      /* Recherche de l'entite cible elle-meme reprenable, puis O(n) pax. */
      if (u.pax && s.kind == "town" && s.id >= 0 && s.targetScan < towns.len()) {
        local i = s.targetScan++;
        if (towns[i].id == s.id) s.target = i;
        continue;
      }
      if (!u.pax && s.kind != null && s.id >= 0 && s.prep < sources.len() + n) {
        local i = s.prep++;
        if (i < sources.len()) {
          if (s.kind == "industry" && s.catalog.industries[sources[i]].id == s.id) s.targetA = i;
        } else {
          local k = i - sources.len();
          if (k < sinks.len()) {
            if (s.kind == "industry" && s.catalog.industries[sinks[k]].id == s.id) s.targetB = k;
          } else if (s.kind == "town" && townSinks[k - sinks.len()].id == s.id) s.targetB = k;
        }
        continue;
      }
      s.phase = "enumerate";
      s.a = 0; s.b = 0;
      continue;
    }
    if (s.phase == "enumerate") {
      OpexEnumerateCandidatePairs(s, u, mark, opsBudget, startTick, deadlineTick);
      continue;
    }
    if (s.phase == "evaluate") {
      if (s.pairs.Count() == 0 || s.unitEvaluated >= SLICE_EVAL_CAP) { s.phase = "publish"; continue; }
      local key = s.pairs.Begin();
      s.pairs.RemoveItem(key); // curseur exact, meme si l'evaluation suspend la VM
      ::OpexSitableCache = {}; // terrain/gares peuvent avoir change entre deux tranches
      s.lastAtom = "economics";
      local evaluated = OpexEvaluateCandidatePair(s, u, key / n, key % n,
                                        owner._lines, owner._abandonedPairs, owner._budget);
      foreach (candidate in evaluated) s.unitBest.append(candidate);
      s.unitBest = OpexTopK(s.unitBest, TOP_K);
      s.unitEvaluated++; s.evaluated++;
      if (s.unitEvaluated % SLICE_PUBLISH_EVERY == 0) s.phase = "publish";
      continue;
    }
    s.lastAtom = "publish";
    if (s.lastPublished != s.unitEvaluated) OpexPublishCandidates(owner, task, s, u);
    if (s.pairs.Count() > 0 && s.unitEvaluated < SLICE_EVAL_CAP) {
      s.phase = "evaluate";
      continue;
    }
    s.unit++;
    s.phase = "init";
    s.context = null;
    s.prep = 0; s.targetA = -1; s.targetB = -1;
  }
  if (s.kind == null) OpexAcknowledgeCandidateLayers(owner, s.revisions);
  task.candidateSliceState = null;
  return OpexYieldCandidateSlice(s, mark, opsBudget);
}
