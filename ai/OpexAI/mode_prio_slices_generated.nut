// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour le traitement du catalogue par bandes ferroviaires.

PRIORITY_MIN_OPS <- 4000;
PRIORITY_SHORT_CANDIDATES <- false;
{
  local key = "script.script_max_opcode_till_suspend";
  if (AIGameSettings.IsValid(key)) {
    local limit = AIGameSettings.GetValue(key);
    // NewgameOnly. Let the VM suspend and resume the slice on short turns.
    if (limit > 0 && limit <= PRIORITY_MIN_OPS) PRIORITY_MIN_OPS = 0;
    PRIORITY_SHORT_CANDIDATES = limit > 0 && limit <= 2000 + 1000;
  }
}

function OpexPriorityStep(owner)
{
  local tick = AIController.GetTick();
  if (tick == owner._lastAsyncGenerationTick) return false;
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant que la meme
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && OpexPriorityHandDone(owner)) {
    owner._asyncGenerationJob.yieldTickToBuild = false;
    return false;
  }
  /* Plancher historique de reprise, sans preuve qu'une unite indivisible tient
   * dans 4000 opcodes. Ce n'est pas un budget garanti. */
  if (AIController.GetOpsTillSuspend() < PRIORITY_MIN_OPS) return false;
  // Seule la mise a jour du catalogue precede le partage des ticks avec AIR.
  local early = CATALOG_EARLY_LAYERS;
  if (early != null && !owner._regenerateAfterLoad && !owner._portfolioInvalidated
      && owner._catalog != null && owner._layerRevisions != null && OpexCatalogEarlyLayer(owner, early)) {
    owner._lastAsyncGenerationTick = tick;
    return true;
  }
  /* Permettre au premier train de partir pendant le balayage aerien.
   * Une fois la premiere ligne aerienne construite, le rail peut concourir
   * sans attendre que toutes les paires de villes aient ete examinees.
   * Pendant la premiere annee, le catalogue aerien garde la priorite sur les
   * tranches. Le rail peut preparer un trace une fois tous les 64 ticks.
   * A partir de l'annee suivante, un seul tick sur 16 peut donner 40k
   * opcodes au travail asynchrone. Les autres
   * 15 ticks privilegient strictement AIR : aucun rail ne peut prendre en
   * boucle toutes les tranches aeriennes, contrairement au remplissage mensuel. Cette borne
   * limite les interruptions du catalogue par les publications rail. */
  if (OpexAsyncAirCatalogPending(owner)
      && !OpexModePrioHoldsAir() && !OpexPriorityScanAsleep(owner)) {
    if (!owner._airBuilt && MODE_PRIO_STATE != MODE_PRIO_RAIL) return false;
    if (AIDate.GetYear(AIDate.GetCurrentDate()) == owner._startYear) {
      /* Un pas tous les 64 ticks pour preserver le scan AIR 1970. Le RAIL
       * decouvert est mis en cache ; la priorite aux avions interdit encore son financement. */
      if ((tick % 64) != 0) return false;
    } else if (AIDate.GetYear(AIDate.GetCurrentDate()) <= owner._startYear
        || (tick % 16) != 0) return false;
  }
  owner._lastAsyncGenerationTick = tick;
  if (owner._regenerateAfterLoad || owner._portfolioInvalidated) {
    if (owner._asyncGenerationJob != null) owner._asyncGenerationPending = true;
    owner._asyncGenerationJob = null;
    return false;
  }
  if (owner._projects == null || owner._catalog == null || owner._layerRevisions == null
      || owner._acknowledgedLayerRevisions == null) return false;
  if (owner._asyncGenerationJob == null) {
    local deferredModeDue = OpexAsyncHasDeferredModeDue();
    if (!owner._asyncGenerationPending && !deferredModeDue) return false;
    owner._asyncGenerationJob = OpexAsyncRegenStart(owner, early == null ? null : early.ack);
    if (owner._asyncGenerationJob == null) {
      owner._asyncGenerationPending = owner._anyLayerChanged();
      return false;
    }
    owner._asyncGenerationPending = false;
    OpexAsyncRegenLogBatch(owner, owner._asyncGenerationJob, "begin");
    return true;
  }
  local s = owner._asyncGenerationJob;
  /* rail_search_pool_hold bit 1 : publication en attente, ni reprise ni
   * tranche comptee tant que la recherche attendue n'est pas posee. */
  if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) return false;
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
    if (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") return false;
    /* rail_search_pool_hold bit 1 : publication finale apres l'A* en cours et
     * sa pose, une seule attente. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && !("poolHoldFinal" in s)) {
      s.poolHoldFinal <- true;
      if (OpexAsyncPoolHoldBegin(owner, s, "final_publish", -1)) return false;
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

function OpexPriorityLogged(owner)
{
  if (!DECISION_LOG) return OpexAsyncRegenStepBeforeBanded(owner);
  local tick = AIController.GetTick();
  if (tick == owner._lastAsyncGenerationTick) return OpexRailStepCount("same_tick");
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant que la meme
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && OpexPriorityHandDone(owner)) {
    owner._asyncGenerationJob.yieldTickToBuild = false;
    return OpexRailStepCount("hand");
  }
  /* Plancher historique de reprise, sans preuve qu'une unite indivisible tient
   * dans 4000 opcodes. Ce n'est pas un budget garanti. */
  if (AIController.GetOpsTillSuspend() < PRIORITY_MIN_OPS) return OpexRailStepCount("budget");
  // Seule la mise a jour du catalogue precede le partage des ticks avec AIR.
  local early = CATALOG_EARLY_LAYERS;
  if (early != null && !owner._regenerateAfterLoad && !owner._portfolioInvalidated
      && owner._catalog != null && owner._layerRevisions != null && OpexCatalogEarlyLayer(owner, early)) {
    RAIL_STEP_LOG.scan = OpexAsyncAirCatalogPending(owner);
    owner._lastAsyncGenerationTick = tick;
    return true;
  }
  /* Permettre au premier train de partir pendant le balayage aerien.
   * Une fois la premiere ligne aerienne construite, le rail peut concourir
   * sans attendre que toutes les paires de villes aient ete examinees.
   * Pendant la premiere annee, le catalogue aerien garde la priorite sur les
   * tranches. Le rail peut preparer un trace une fois tous les 64 ticks.
   * A partir de l'annee suivante, un seul tick sur 16 peut donner 40k
   * opcodes au travail asynchrone. Les autres
   * 15 ticks privilegient strictement AIR : aucun rail ne peut prendre en
   * boucle toutes les tranches aeriennes, contrairement au remplissage mensuel. Cette borne
   * limite les interruptions du catalogue par les publications rail. */
  RAIL_STEP_LOG.scan = OpexAsyncAirCatalogPending(owner);
  if (RAIL_STEP_LOG.scan
      && !OpexModePrioHoldsAir() && !OpexPriorityScanAsleep(owner)) {
    if (!owner._airBuilt && MODE_PRIO_STATE != MODE_PRIO_RAIL) return OpexRailStepCount("first_plane");
    if (AIDate.GetYear(AIDate.GetCurrentDate()) == owner._startYear) {
      /* Un pas tous les 64 ticks pour preserver le scan AIR 1970. Le RAIL
       * decouvert est mis en cache ; la priorite aux avions interdit encore son financement. */
      if ((tick % 64) != 0) return OpexRailStepCount("mod64");
    } else if (AIDate.GetYear(AIDate.GetCurrentDate()) <= owner._startYear
        || (tick % 16) != 0) return OpexRailStepCount("mod16");
  }
  owner._lastAsyncGenerationTick = tick;
  if (owner._regenerateAfterLoad || owner._portfolioInvalidated) {
    if (owner._asyncGenerationJob != null) owner._asyncGenerationPending = true;
    owner._asyncGenerationJob = null;
    return OpexRailStepCount("invalid");
  }
  if (owner._projects == null || owner._catalog == null || owner._layerRevisions == null
      || owner._acknowledgedLayerRevisions == null) return OpexRailStepCount("missing");
  if (owner._asyncGenerationJob == null) {
    local deferredModeDue = OpexAsyncHasDeferredModeDue();
    if (!owner._asyncGenerationPending && !deferredModeDue) return OpexRailStepCount("idle");
    owner._asyncGenerationJob = OpexAsyncRegenStart(owner, early == null ? null : early.ack);
    if (owner._asyncGenerationJob == null) {
      owner._asyncGenerationPending = owner._anyLayerChanged();
      return OpexRailStepCount("empty");
    }
    owner._asyncGenerationPending = false;
    OpexAsyncRegenLogBatch(owner, owner._asyncGenerationJob, "begin");
    return true;
  }
  local s = owner._asyncGenerationJob;
  /* rail_search_pool_hold bit 1 : publication en attente, ni reprise ni
   * tranche comptee tant que la recherche attendue n'est pas posee. */
  if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) return OpexRailStepCount("rail");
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
    if (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") return OpexRailStepCount("worker");
    /* rail_search_pool_hold bit 1 : publication finale apres l'A* en cours et
     * sa pose, une seule attente. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && !("poolHoldFinal" in s)) {
      s.poolHoldFinal <- true;
      if (OpexAsyncPoolHoldBegin(owner, s, "final_publish", -1)) return OpexRailStepCount("final_rail");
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

function OpexCatalogSliceModeFirst(owner, extra, elapsed)
{

  local tick = AIController.GetTick();
  if (!extra && tick == owner._lastAsyncGenerationTick) return OpexCatalogRefuse("same_tick");
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant que la meme
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && OpexPriorityHandDone(owner)) {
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
    local interval = OpexPriorityWaiting() ? 1 : CATALOG_AIR_INTERVAL;
    if (pending && !OpexModePrioHoldsAir() && !OpexPriorityScanAsleep(owner)) {
      if (!owner._airBuilt && MODE_PRIO_STATE != MODE_PRIO_RAIL) return OpexCatalogRefuse("first_plane");
      local year = AIDate.GetYear(AIDate.GetCurrentDate());
      interval = year == owner._startYear ? CATALOG_START_INTERVAL : CATALOG_AIR_INTERVAL;
      if (year < owner._startYear || (CATALOG_CLOCK.last >= 0 && elapsed < interval))
        return OpexCatalogRefuse(interval == CATALOG_START_INTERVAL ? "wait64" : "wait16");
    }
    // A slice may cross its threshold by one cooperative work unit.
    if (owner._asyncGenerationJob != null && !owner._portfolioInvalidated && !owner._regenerateAfterLoad
        && CATALOG_CLOCK.last >= 0
        && !OpexPriorityWaiting() && elapsed / interval < OpexCatalogReserveTicks()) return OpexCatalogRefuse("credit");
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

function OpexAsyncRegenStartModeFirst(owner, installed = null)
{
  if (!OpexPriorityWaiting()) return OpexAsyncRegenStartBeforeModeFirst(owner, installed);
  ASYNC_DEFER_RETRY_STATE = null;
  local snapshot = OpexCaptureLayerRevisions(owner);
  local now = AIDate.GetCurrentDate();
  if (ASYNC_DEFER_RETRY_STATE != null && now < ASYNC_DEFER_RETRY_STATE.until && ASYNC_DEFER_RETRY_STATE.projects == owner._projects
      && ASYNC_DEFER_RETRY_STATE.groups == owner._projects.candidateGroups
      && ASYNC_DEFER_RETRY_STATE.airPending == OpexAsyncAirCatalogPending(owner)) {
    local same = true;
    foreach (key, revision in snapshot)
      if (ASYNC_DEFER_RETRY_STATE.snapshot[key] != revision) same = false;
    if (same) return null;
  }
  ASYNC_DEFER_RETRY_STATE = null;
  local decisions = {}, retryDate = now + ASYNC_MODE_MAX_DEFER_DAYS;
  local state = OpexAsyncCaptureLineState(owner._lines);
  local modes = [], coveredModes = [], layers = [], dirty = {};
  local airPending = OpexAsyncAirCatalogPending(owner);
  foreach (mode in ["rail", "road", "water", "fleet", "air"]) {
    local needed = mode == "rail";
    local onlyLines = !needed, reasonLayers = "";
    local outstanding = (mode in ASYNC_DEFER_SINCE_DATE) && ASYNC_DEFER_SINCE_DATE[mode] > 0;
    foreach (layer in owner._getModeLayerDeps(mode)) {
      if (OpexGetSnapshotLayerRev(snapshot, layer) <= OpexAsyncModeLayerConsumed(owner, mode, layer)) continue;
      // RAIL can publish its shared signature while ROAD remains deferred.
      // Do not acknowledge that outstanding ROAD revision without producing it.
      if (layer == "lines" && !outstanding && !OpexAsyncLinesAffectMode(owner, state, mode)) continue;
      needed = true;
      if (layer != "lines") onlyLines = false;
      reasonLayers += (reasonLayers == "" ? "" : ",") + layer;
    }
    if (outstanding && !needed) ASYNC_DEFER_SINCE_DATE[mode] = 0;
    if (needed && mode == "air" && airPending) continue;
    // Observe other selected modes without changing their historical cadence.
    if (DECISION_LOG && needed && OpexAsyncRegenModeEnabled(mode) && !(mode in ASYNC_MODE_MIN_FRESH_DAYS)) {
      local lastPub = ASYNC_LAST_PUBLISH_DATE[mode];
      decisions.rawset(mode, { cause = "dirty", age = lastPub > 0 ? now - lastPub : -1,
          layers = reasonLayers, deferSince = 0, before = OpexAsyncModeProjects(owner._projects, mode) });
    }
    if (needed && OpexAsyncRegenModeEnabled(mode) && (mode in ASYNC_MODE_MIN_FRESH_DAYS)) {
      local lastPub = ASYNC_LAST_PUBLISH_DATE[mode];
      local age = lastPub > 0 ? now - lastPub : -1;
      local since = ASYNC_DEFER_SINCE_DATE[mode];
      local members = OpexAsyncModeProjects(owner._projects, mode);
      local cause = OpexAsyncDeferCause(now, lastPub, since, ASYNC_MODE_MIN_FRESH_DAYS[mode],
          onlyLines, members.len());
      local deferred = cause == "deferred";
      if (deferred && since == 0) since = now;
      if (DECISION_LOG) decisions.rawset(mode, { cause = cause, age = age,
          layers = reasonLayers, deferSince = since, before = members });
      if (deferred) {
        ASYNC_DEFER_SINCE_DATE[mode] = since;
        local due = lastPub + ASYNC_MODE_MIN_FRESH_DAYS[mode];
        if (since + ASYNC_MODE_MAX_DEFER_DAYS < due) due = since + ASYNC_MODE_MAX_DEFER_DAYS;
        if (due < retryDate) retryDate = due;
        // Neither merge nor acknowledge this mode, including its aliases.
        continue;
      }
    }
    coveredModes.append(mode);
    if (!needed || !OpexAsyncRegenModeEnabled(mode)) continue;
    modes.append(mode);
    foreach (layer in owner._getModeLayerDeps(mode)) {
      if (layer != "lines" && OpexGetSnapshotLayerRev(snapshot, layer)
          > OpexAsyncModeLayerConsumed(owner, mode, layer)) dirty.rawset(layer, true);
    }
  }
  if (modes.len() == 0) {
    ASYNC_DEFER_RETRY_STATE = { snapshot = snapshot, until = retryDate, projects = owner._projects,
        groups = owner._projects.candidateGroups,
        airPending = airPending };
    if (DECISION_LOG) OpexAsyncLogDeferDecisions(owner, { modeDeferralDecisions = decisions,
        modeOps = {}, startTick = AIController.GetTick() }, "deferred_only");
    return null;
  }
  foreach (layer in ["engines.rail", "towns", "industries", "engines.air", "engines.water", "engines.road"])
    if (layer in dirty && (installed == null || !(layer in installed)
        || installed[layer] != OpexGetSnapshotLayerRev(snapshot, layer))) layers.append(layer);
  local catalog = clone owner._catalog;
  catalog.bounds = clone OpexCatalogBounds(catalog);
  local initial = {};
  foreach (layer in layers) foreach (field in OpexAsyncLayerCatalogFields(layer))
    initial.rawset(field, owner._catalog[field]);
  return { modeDeferralDecisions = decisions, snapshot = snapshot, modes = modes, coveredModes = coveredModes, layers = layers,
      lineState = state, initial = initial, layerCursor = 0, modeCursor = 0,
      iterator = null, outputs = {}, catalog = catalog,
      seed = { freightCargo = owner._projects.freightCargo },
      lines = OpexAsyncSnapshotLines(owner._lines), abandoned = clone owner._abandonedPairs,
      airCursor = {}, airPlans = [], modeOps = {}, totalOps = 0, slices = 0, maxDays = 0,
      paxDiagnostics = DECISION_LOG ? { coverRebuilds = 0, sitableFills = 0 } : null,
      startTick = AIController.GetTick(), startDate = AIDate.GetCurrentDate() };
}

function OpexEnumerateCandidatePairsModeFirst(s, u, mark, opsBudget, startTick, deadlineTick)
{
  local c = s.context;
  local towns = c.towns, sources = c.sources, sinks = c.sinks;
  local n = c.n;
  local targetedPax = u.pax && s.kind != null;
  local targetedFreight = !u.pax && s.kind != null && s.id >= 0;
  local outer = targetedPax ? (s.kind == "town" && s.target >= 0 ? 1 : 0) : c.outer;
  s.lastAtom = "enumerate";
  for (local once = true; once; once = false) {
    if (s.a >= outer || n == 0) {
      s.lastAtom = "native_sort";
      s.pairs.Sort(AIList.SORT_BY_VALUE, false); // natif, pas de comparateur Squirrel
      if (s.pairs.Count() > SLICE_EVAL_CAP) s.pairs.KeepTop(SLICE_EVAL_CAP);
      s.phase = "evaluate";
      return;
    }
    local wholeRow = !targetedFreight || s.a == s.targetA;
    local a = targetedPax ? s.target : s.a;
    local src = u.pax ? towns[a] : s.catalog.industries[sources[a]];
    if (c.neighbors == null) {
      c.neighbors = wholeRow ? c.grid.GetCandidatesAt(src.tile, u.pax && !targetedPax ? a : -1)
          : (s.targetB >= 0 ? [s.targetB] : []);
    }
    if (s.b >= c.neighbors.len()) { s.a++; s.b = 0; c.neighbors = null; continue; }
    local b = c.neighbors[s.b];
    s.b++;
    s.enumerated++;
    if (u.pax && a == b) continue;
    local dst = c.destinations[b];
    if (!u.pax && src.tile == dst.tile) continue;
    if (!u.pax && s.kind != null && s.id >= 0) {
      local touches = s.kind == "industry" ? src.id == s.id || (b < sinks.len() && dst.id == s.id)
          : b >= sinks.len() && dst.id == s.id;
      if (!touches) continue;
    }
    local distance = AIMap.DistanceManhattan(src.tile, dst.tile);
    if (u.mode == "rail") {
      if (!OpexRailPaxPairInBand(s.catalog.bounds, distance, u.band)) continue;
    }
    if (u.mode == "road" && !OpexRoadDistanceAllowed(s.catalog, distance, c.roadStats)) continue;
    local score = u.pax ? (src.pop.tofloat() * dst.pop * sqrt(distance.tofloat())).tointeger() : distance;
    /* Prune par la meme priorite native avant que la liste depasse 1000 paires.
     * Les ex aequo au rang 500 peuvent dependre du moment du prune : verifier
     * la neutralite des trajectoires a graine identique. */
    if (s.pairs.Count() >= SLICE_EVAL_CAP * 2) {
      s.pairs.Sort(AIList.SORT_BY_VALUE, false);
      s.pairs.KeepTop(SLICE_EVAL_CAP);
    }
    s.pairs.AddItem(a * n + b, score);
  }
}
