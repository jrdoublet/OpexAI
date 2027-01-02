// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour le traitement du catalogue par bandes ferroviaires.

function OpexCatalogSlice(owner, extra, elapsed)
{

  local tick = AIController.GetTick();
  if (!extra && tick == owner._lastAsyncGenerationTick) return OpexCatalogRefuse("same_tick");
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant qu'une
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && owner._railSearch == null) {
    owner._asyncGenerationJob.yieldTickToBuild = false;
    return OpexCatalogRefuse("hand");
  }
  // Seule la mise a jour du catalogue precede le partage des ticks avec AIR.
  local early = CATALOG_EARLY_LAYERS;
  if (!extra && early != null && !owner._regenerateAfterLoad && !owner._portfolioInvalidated
      && owner._catalog != null && owner._layerRevisions != null && OpexCatalogEarlyLayer(owner, early)) {
    if (CATALOG_CLOCK.logged) RAIL_STEP_LOG.scan = OpexAsyncAirCatalogPending(owner);
    owner._lastAsyncGenerationTick = tick;
    return true;
  }
  if (!extra) {
    local pending = OpexAsyncAirCatalogPending(owner);
    if (CATALOG_CLOCK.logged) RAIL_STEP_LOG.scan = pending;
    local interval = CATALOG_AIR_INTERVAL;
    if (pending && !OpexModePrioHoldsAir()) {
      if (!owner._airBuilt) return OpexCatalogRefuse("first_plane");
      local year = AIDate.GetYear(AIDate.GetCurrentDate());
      interval = year == owner._startYear ? CATALOG_START_INTERVAL : CATALOG_AIR_INTERVAL;
      if (year < owner._startYear || (CATALOG_CLOCK.last >= 0 && elapsed < interval))
        return OpexCatalogRefuse(interval == CATALOG_START_INTERVAL ? "wait64" : "wait16");
    }
    // A slice may cross its threshold by one cooperative work unit.
    if (owner._asyncGenerationJob != null && !owner._portfolioInvalidated && !owner._regenerateAfterLoad
        && CATALOG_CLOCK.last >= 0
        && elapsed / interval < OpexCatalogReserveTicks()) return OpexCatalogRefuse("credit");
    CATALOG_CLOCK.interval = interval;
  }
  owner._lastAsyncGenerationTick = tick;
  if (owner._regenerateAfterLoad || owner._portfolioInvalidated) {
    if (owner._asyncGenerationJob != null) owner._asyncGenerationPending = true;
    owner._asyncGenerationJob = null;
    return OpexCatalogRefuse("invalid");
  }
  if (owner._projects == null || owner._catalog == null || owner._layerRevisions == null
      || owner._acknowledgedLayerRevisions == null) return OpexCatalogRefuse("missing");
  if (owner._asyncGenerationJob == null) {
    local deferredModeDue = OpexAsyncHasDeferredModeDue();
    if (!owner._asyncGenerationPending && !deferredModeDue) return OpexCatalogRefuse("idle");
    owner._asyncGenerationJob = OpexAsyncRegenStart(owner, early == null ? null : early.ack);
    if (owner._asyncGenerationJob == null) {
      owner._asyncGenerationPending = owner._anyLayerChanged();
      return OpexCatalogRefuse("empty");
    }
    owner._asyncGenerationPending = false;
    OpexAsyncRegenLogBatch(owner, owner._asyncGenerationJob, "begin");
    return true;
  }
  local s = owner._asyncGenerationJob;
  /* rail_search_pool_hold bit 1 : publication en attente, ni reprise ni
   * tranche comptee tant que la recherche attendue n'est pas posee. */
  if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) return OpexCatalogRefuse("rail");
  local mark = OpexOpsMeasureBegin();
  local date = AIDate.GetCurrentDate();
  local phase = "layer";
  local unit = s.modeCursor < s.modes.len() ? s.modes[s.modeCursor] : "none";
  if (s.layerCursor < s.layers.len()) {
    unit = s.layers[s.layerCursor];
    if (s.iterator == null) s.iterator = OpexAsyncRunLayerCatalog(s.catalog, s.layers[s.layerCursor]);
  } else if (s.modeCursor < s.modes.len()) {
    phase = "mode";
    local mode = s.modes[s.modeCursor];
    if (mode == "fleet") { s.modeCursor++; }
    else if (mode == "air") {
      if (OpexAsyncAirCatalogPending(owner)) {
        /* The airport scan may have started after our snapshot. Release the non-AIR lot;
         * do not let its last unit hold all completed modes indefinitely. */
        s.iterator = null;
        s.modes.remove(s.modeCursor);
        for (local i = s.coveredModes.len() - 1; i >= 0; i--)
          if (s.coveredModes[i] == "air") s.coveredModes.remove(i);
        for (local i = s.layers.len() - 1; i >= 0; i--)
          if (s.layers[i] == "engines.air") s.layers.remove(i);
        return true;
      }
      if (s.iterator == null) s.iterator = OpexAsyncGenerateAir(s);
    } else if (s.iterator == null) s.iterator = OpexAsyncGenerateMode(owner, s, mode);
  } else {
    phase = "publish";
    if (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") return OpexCatalogRefuse("worker");
    /* rail_search_pool_hold bit 1 : publication finale apres l'A* en cours et
     * sa pose, une seule attente. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && !("poolHoldFinal" in s)) {
      s.poolHoldFinal <- true;
      if (OpexAsyncPoolHoldBegin(owner, s, "final_publish", -1)) return OpexCatalogRefuse("final_rail");
    }
    OpexAsyncRegenPublish(owner, s);
    if (DECISION_LOG) OpexAsyncRegenLogUnitEnd(mark, phase, "all", "OpexAsyncRegenPublish", "whole_publish");
    if (owner._waitingForRailPublication && ("modes" in s)) {
      local passHadRail = ("publishedRailPairs" in s);
      if (!passHadRail) {
        foreach (mode in s.modes) if (mode == "rail") passHadRail = true;
      }
      if (passHadRail) owner._waitingForRailPublication = false;
    }
    owner._asyncGenerationJob = null;
    if (owner._anyLayerChanged()) owner._asyncGenerationPending = true;
  }
  if (s.iterator != null) {
    if (DECISION_LOG) {
      local largest = null;
      while (s.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < ASYNC_REGEN_SLICE_OPS) {
        if (extra && !s.catalogScanning) break;
        if (("yieldTickToBuild" in s) && s.yieldTickToBuild) break;
        if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) break;
        /* Seed each unit: no stale rail site when another mode starts. Nested
         * generators overwrite this only after entering their own work. */
        OpexAsyncRegenLogWhere(phase == "layer" ? "OpexAsyncRunLayerCatalog"
            : (unit == "air" ? "OpexAsyncGenerateAir" : "OpexAsyncGenerateMode"), "before_first_yield", -1);
        local unitMark = OpexOpsMeasureBegin();
        ASYNC_REGEN_WORK_MARK = unitMark;
        resume s.iterator;
        local unitOps = OpexOpsMeasureEnd(unitMark);
        if (unitOps > ASYNC_REGEN_SLICE_OPS && (largest == null || unitOps > largest.ops))
          largest = { gen = ASYNC_REGEN_WHERE_LOG.gen, site = ASYNC_REGEN_WHERE_LOG.site,
              idx = ASYNC_REGEN_WHERE_LOG.idx, ops = unitOps };
      }
      if (largest != null) OpexDecide("PO01C_UNIT", "phase=" + phase + " mode=" + unit
          + " gen=" + largest.gen + " site=" + largest.site + " idx=" + largest.idx
          + " ops=" + largest.ops);
    } else {
      while (s.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < ASYNC_REGEN_SLICE_OPS) {
        if (extra && !s.catalogScanning) break;
        if (("yieldTickToBuild" in s) && s.yieldTickToBuild) break;
        if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) break;
        ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
        resume s.iterator;
      }
    }
    if (s.iterator.getstatus() == "dead") {
      s.iterator = null;
      if (phase == "layer") s.layerCursor++; else s.modeCursor++;
    }
  }
  local ops = OpexOpsMeasureEnd(mark);
  if (phase == "mode") {
    s.modeOps.rawset(unit, (unit in s.modeOps ? s.modeOps[unit] : 0) + ops);
    if (unit in s.outputs) {
      local generated = s.outputs[unit];
      if (unit == "rail") generated.rail.opcodes = s.modeOps[unit];
      if (unit == "road") generated.road.opcodes = s.modeOps[unit];
      local count = generated.projects.len();
      foreach (project in generated.projects)
        project.planningOpcodes <- count > 0 ? s.modeOps[unit] / count : s.modeOps[unit];
    }
  }
  local days = AIDate.GetCurrentDate() - date;
  if (days > s.maxDays) s.maxDays = days;
  s.totalOps += ops; s.slices++;
  if (DECISION_LOG) OpexDecide("PO01C_SLICE", "phase=" + phase + " ops=" + ops
      + " ticks=" + (AIController.GetTick() - tick) + " days=" + days);
  if (owner._asyncGenerationJob == null) {
    OpexAsyncRegenLogBatch(owner, s, "publish");
    if (PROBE_POOL_INVALIDATION) owner._recordLayerRegenMetric("split", s.totalOps, s.maxDays,
        AIDate.GetYear(AIDate.GetCurrentDate()), "reactive");
  } else if (DECISION_LOG && s.slices % 200 == 0) {
    OpexAsyncRegenLogBatch(owner, s, "progress");
  }
  return true;
}

function OpexCatalogBands(all, previous, added)
{
  local best = clone previous;
  for (local j = all.len() - added; j < all.len(); j++) {
    local candidate = all[j];
    for (local i = 0; i < 4; i++) {
      if (candidate.distance >= BAND_EDGES[i] && candidate.distance < BAND_EDGES[i + 1]) {
        if (candidate.ratio > best[i]) best[i] = candidate.ratio;
        break;
      }
    }
  }
  return best;
}

function OpexAsyncPublishRailBandTickShared(owner, s, generated, unit, candidates, stats)
{
  if (owner._projects == null || !("candidateGroups" in owner._projects)) return;
  local live = owner._lines, abandoned = owner._abandonedPairs;
  local ctx = candidates.len() ? OpexRailPublishContext(live, false) : null;
  local newProjects = [], newKeys = [];
  if (candidates.len()) foreach (candidate in OpexTopK(candidates, TOP_K)) {
    local project = OpexProjectFromCandidate(candidate);
    if (project == null || !OpexCatalogRailValid(project, live, abandoned, ctx)) continue;
    local key = OpexProjectKeyFor(project);
    if (key in s.publishedRailPairs) continue;
    /* Identifier la bande seulement pour le suivi des projets. En mode
     * normal par bandes (probes=2) : pas de deux allocations par candidat. */
    if (unit.kind != "long_goods" && DECISION_LOG && DEBUG_SIGNS) {
      candidate.railBandMinTiles <- unit.low;
      candidate.railBandMaxTiles <- unit.high;
    }
    s.publishedRailPairs.rawset(key, true);
    generated.projects.append(project);
    newProjects.append(project);
    newKeys.append(key);
    generated.rail.candidates.append(candidate);
  }
  generated.rail.all += candidates.len();
  if (newProjects.len() || (MAGIC_FIX & 8))
    generated.rail["best"] = OpexTopK(generated.rail.candidates, TOP_K);
  // Ratio maxima are stable, the calibrated ranking above is not.
  if (newProjects.len() != 0)
    generated.rail.bands = OpexCatalogBands(generated.rail.candidates, generated.rail.bands, newProjects.len());
  generated.rail.stats = stats;
  if (unit.kind != "pax") generated.freightCargo = unit.cargo;
  local deferEnabled = (RAIL_BAND_GATE_MASK & 2) != 0;
  local eagerPublish = !deferEnabled || (owner._railSearch == null && !OpexProjectsHasMode(owner._projects, "rail"));
  if (DECISION_LOG) OpexDecide("EB14_RAIL", "phase=band_done kind=" + unit.kind
      + " cargo=" + unit.cargo + " low=" + unit.low + " high=" + unit.high
      + " examined=" + unit.examined + " in_band=" + unit.inBand
      + " evaluated=" + unit.evaluated + " produced=" + candidates.len()
      + " admitted=" + newProjects.len() + " total=" + generated.projects.len()
      + (deferEnabled ? " eager=" + (eagerPublish ? 1 : 0) : ""));
  if (DECISION_LOG && DEBUG_SIGNS)
    OpexAsyncLogBandTraceSign("E4|" + unit.cargo + "|" + (unit.kind == "pax" ? "P" : (unit.kind == "long_goods" ? "V" : "F"))
        + "|" + unit.low + "|" + unit.high + "|" + candidates.len()
        + "|" + newProjects.len());
  if (newProjects.len() == 0 || !eagerPublish) {
    OpexRailBandJournalRecord(owner, unit, s.snapshot, candidates.len(), newProjects.len());
    return;
  }
  /* The first RAIL project may be published before the final layer merge.
   * Install only the refreshed RAIL fields, and only if nobody has replaced
   * their source since the snapshot. Engines/site contracts then agree. */
  foreach (layer in s.layers) if (layer == "engines.rail") {
    foreach (field in OpexAsyncLayerCatalogFields(layer)) {
      if (owner._catalog[field] == s.initial[field])
        owner._catalog[field] = s.catalog[field];
    }
  }
  /* Other modes retain their currently published groups, even if they changed
   * while the generator was suspended. Revalidate again at final selection. */
  local projects = clone owner._projects;
  projects.stats = clone owner._projects.stats;
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  foreach (key, group in projects.candidateGroups) {
    local groupProjects = typeof group == "array" ? group : [group];
    foreach (project in groupProjects) {
      if (project != null && (project.mode != "rail"
          || OpexCatalogRailValid(project, live, abandoned, ctx)))
        OpexProjectRememberAll(winners, project, scratch);
    }
  }
  for (local i = 0; i < newProjects.len(); i++) {
    local key = newKeys[i], project = newProjects[i];
    if (key in winners) {
      winners[key].push(project);
      scratch.modeAlternatives++;
    } else winners.rawset(key, [project]);
  }
  scratch.modeCandidates += newProjects.len();
  projects.candidateGroups = winners;
  projects.rail = generated.rail;
  projects.freightCargo = generated.freightCargo;
  projects.all = winners.len();
  projects.stats.odProjects = projects.all;
  projects.stats.modeCandidates = scratch.modeCandidates;
  projects.stats.modeAlternatives = scratch.modeAlternatives;
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncPublishRailBand", "reselect", ASYNC_REGEN_WHERE_LOG.idx);
  owner._projects = OpexReselectProjects(projects, OpexAvailableCapital(), abandoned, live);
  owner._ranked = owner._projects.rail;
  /* Bit 4 : la bande a republie. Le yield null qui suit rend la main ;
   * le tick suivant, recherche libre, va au constructeur. */
  if (OpexAsyncRepublishActive(owner)) s.yieldTickToBuild <- true;
  /* Le journal est diagnostique : aucune bande n'est sautee apres Load
   * tant que ses offres n'ont pas ete reconstituees et reestimees. */
  OpexRailBandJournalRecord(owner, unit, s.snapshot,
      candidates.len(), newProjects.len());
}
