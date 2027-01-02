// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour le traitement du catalogue par bandes ferroviaires.

function OpexHubScanBounded(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
                     band, targetKind, targetId, diagnostics, unit, batch = null)
{
  local cargo = catalog.paxCargo;
  if (cargo < 0 || (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons))) return;
  local cache = null, context = null;
  local sliced = unit != null;
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  local air = OpexHubAirTowns(lines);
  local towns = catalog.towns, served = [], produced = [], mails = [];
  local mail = RAIL_PAX_WITH_MAIL && catalog.mailCargo >= 0 && (catalog.mailCargo in catalog.wagonByCargo);
  local rate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
  local rivals = (!sliced || ASYNC_SUBTRACT_RIVAL_CARGO);
  foreach (town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    // Les numeros de gare restent lus dans le jeu, dans le meme ordre.
    local nearby = batch == null ? lines : OpexRailBatchLines(batch, lines, town.tile);
    local service = OpexOriginService(nearby, town.tile);
    served.append(service);
    // Rail batches share their stats across bands and never count towns per band.
    if (unit == null) {
      if (service != null) stats.townsServed++; else stats.townsUnserved++;
    }
    local rival = rivals && service == null && !OpexOriginServed(nearby, town.tile, true);
    produced.append(OpexHubProduction(town, cargo, service, rival, rate, true));
    if (mail) mails.append(OpexHubProduction(town, catalog.mailCargo, service, rival, rate, false));
  }
  if (profile != null) { profile.paxPreparationOps += OpexOpsMeasureEnd(mark); mark = OpexOpsMeasureBegin(); }
  local bounds = OpexCatalogBounds(catalog), grid = OpexSpatialGrid();
  grid.Build(towns, unit != null ? unit.high : bounds.railMax);
  if (unit != null) {
    cache = clone ::OpexSitableCache;
    context = OpexHubContext(diagnostics);
  }
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;

  local boundsByDistance = {};
  local prune = sliced && !mail && !RAIL_PAX_ARBITRAGE_MASK
      && !ESTIMATOR_SCORES_PROBE && !EQUIPMENT_ROI_PROBE
      && catalog.locoByCargoWagons != null && (cargo in catalog.wagonByCargo)
      && catalog.wagonByCargo[cargo].price >= 0 && catalog.costTrackPerTile >= 0
      && catalog.costStation >= 0 && INFRA_AMORT_PCT >= 0 && RAIL_TERRAIN_FACTOR >= 0;
  foreach (a, town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    foreach (b in grid.GetCandidatesFor(a)) {
      if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local ta = town.id, tb = towns[b].id;
      if (targetKind == "town" && targetId >= 0 && ta != targetId && tb != targetId) continue;
      local src = town.tile, dst = towns[b].tile;
      local distance = AIMap.DistanceManhattan(src, dst);
      if (unit != null) {
        unit.examined++;
        if (distance < unit.low || distance > unit.high) continue;
        unit.inBand++;
      } else {
        if (!OpexRailPaxPairInBand(bounds, distance, band)) continue;
        if (PROBE_TOWN_RATING_EXPOSURE) {
          OpexObserveTownRatingExposure("rail", "candidate_gen", ta);
          OpexObserveTownRatingExposure("rail", "candidate_gen", tb);
        }
      }
      // Rail batches count served pairs before checking the abandonment key.
      local skip = abandoned != null && ("pax|" + cargo + "|" + (ta < tb ? ta : tb)
          + "|" + (ta < tb ? tb : ta)) in abandoned;
      if (unit == null && skip) continue;
      stats.pairsTotal++;
      if (profile != null) profile.paxPairsScanned++;
      local sa = served[a], sb = served[b], hub = sa != null ? sa : sb;
      local why = null;
      if ((src in air) || (dst in air)) {
        why = "air";
        if (sliced && DECISION_LOG) unit.airRejected++;
      }
      else if (sa != null && sb != null) why = "both";
      else if (hub != null) why = OpexHubCheck(hub, cargo);
      if (why != null) {
        stats.pairsOriginServed++;
        if (hub != null) OpexHubReject(src, dst, why);
        continue;
      }
      if (skip) {
        if (DECISION_LOG) unit.abandonedRejected++;
        continue;
      }
      local monthly = ((produced[a] + produced[b]) * part) / 100;
      if (prune && !RAIL_PAX_ARBITRAGE_MASK && monthly > 0) {
        if (!(distance in boundsByDistance))
          boundsByDistance.rawset(distance, OpexRailRevenueBound(catalog, cargo, distance, cruiseCache));
        local cap = boundsByDistance[distance];
        if (cap != null) {
          local offered = (monthly * cap.rating / 100.0).tointeger();
          local profit = (12 * offered * cap.fare).tointeger() - cap.running;
          if (profit <= 0 || (profit * 1000) / cap.iterations < MIN_RATIO) {
            if (DECISION_LOG) unit.boundRejected++;
            continue;
          }
        }
      }
      local secondary = mail ? { cargo = catalog.mailCargo, monthly = ((mails[a] + mails[b]) * part) / 100 } : null;
      local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
      local c = null;
      if (sliced) {
        unit.evaluated++;
        local box = { value = null };
        local child = OpexAsyncMakeRailPaxCandidate(box, cache, context, catalog, "pax", cargo,
            src, dst, monthly, hub != null, stats, false, candidateProfile, cruiseCache, secondary);
        while (child.getstatus() != "dead") {
          resume child;
          if (child.getstatus() != "dead") yield null;
        }
        c = box.value;
      } else {
        c = OpexMakeCandidate(catalog, "pax", cargo, src, dst, monthly, hub != null, stats,
            false, candidateProfile, cruiseCache, secondary);
      }
      if (profile != null) {
        profile.paxCandidateOps += OpexOpsMeasureEnd(candidateMark);
        profile.paxCandidateCalls++;
      }
      if (c == null) {
        if (hub != null) OpexHubReject(src, dst, "candidate");
        continue;
      }
      if (hub != null) {
        if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        why = OpexHubRoom(catalog, c, hub);
        if (why != null) {
          stats.accepted--;
          if (DECISION_LOG) unit.roomRejected++;
          stats.pairsOriginServed++;
          OpexHubReject(src, dst, why);
          continue;
        }
        c.joinPlatform <- hub.platform;
        c.joinStationId <- hub.stationId;
        c.joinEnd <- sa != null ? "A" : "B";
        if (DECISION_LOG) OpexDecide("RAIL_PAX_HUB", "phase=emit src=" + src + " dst=" + dst
            + " station=" + hub.stationId + " end=" + c.joinEnd + " monthly=" + monthly
            + " residual=" + produced[sa != null ? a : b] + " tracks=" + hub.tracks);
      }
      c.srcTown <- ta;
      c.dstTown <- tb;
      out.append(c);
      if (unit != null) unit.produced++;
    }
  }
  if (profile != null) profile.paxPairTotalOps += OpexOpsMeasureEnd(mark);
  if (sliced) {
    ::OpexSitableCache = cache;
    if (context.used && ESTIMATOR_SCORES_PROBE) CATCHMENT_COVER_STATE = context.cover;
  }
}

function OpexAsyncScanRailBandBanded(s, unit, out, stats)
{
  if (unit.kind != "pax") return OpexAsyncScanRailBandBeforeHub(s, unit, out, stats);
  if (!("publishedRailPairs" in s) || (!DECISION_LOG && RAIL_PAX_ARBITRAGE_MASK))
    return OpexAsyncScanRailBandHub(s, unit, out, stats);
  local batch = OpexRailBatch(s);

  if (DECISION_LOG) {
    unit.boundRejected <- 0;
    unit.airRejected <- 0;
    unit.abandonedRejected <- 0;
    unit.roomRejected <- 0;
  }
  return OpexHubScanBounded(s.railScanCatalog, s.lines, out, stats, s.abandoned, null, null,
      OpexRailBatchSpeeds(batch, s.railScanCatalog.paxCargo),
      PAX_BAND_ALL, null, -1, s.paxDiagnostics, unit, batch);
}

function OpexAsyncRegenStepBanded(owner)
{
  if (!DECISION_LOG) return OpexAsyncRegenStepBeforeBanded(owner);
  local tick = AIController.GetTick();
  if (tick == owner._lastAsyncGenerationTick) return OpexRailStepCount("same_tick");
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant qu'une
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && owner._railSearch == null) {
    owner._asyncGenerationJob.yieldTickToBuild = false;
    return OpexRailStepCount("hand");
  }
  /* Plancher historique de reprise, sans preuve qu'une unite indivisible tient
   * dans 4000 opcodes. Ce n'est pas un budget garanti. */
  if (AIController.GetOpsTillSuspend() < 4000) return OpexRailStepCount("budget");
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
      && !OpexModePrioHoldsAir()) {
    if (!owner._airBuilt) return OpexRailStepCount("first_plane");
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

function OpexRailGoodsLogged(unit, catalog, lines, out, stats, abandonedPairs = null, profile = null, cruiseCache = null, freightCargo = null, targetKind = null, targetId = -1)
{
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "before_first_yield", -1);
  /* Les lignes sont immuables pendant une generation. Une ville peut donc reutiliser
   * exactement son resultat OpexOriginService, y compris null et l'etat blocked. */
  local townServiceCache = {};
  local preparationMark = profile != null ? OpexOpsMeasureBegin() : null;
  local industries = catalog.industries;
  local served = [];
  for (local i = 0; i < industries.len(); i++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:service", i);
    local service = OpexOriginService(lines, industries[i].tile);
    served.append(service);
    if (service != null) stats.industriesServed++; else stats.industriesUnserved++;
  }
  if (profile != null) profile.freightPreparationOps += OpexOpsMeasureEnd(preparationMark);
  foreach (cargo, sources in catalog.producers) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:cargo", cargo);
    if (freightCargo != null && cargo != freightCargo) continue;
    if (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons)) continue;
    local hasIndustrySinks = (cargo in catalog.acceptors);
    local hasTownSinks = (cargo in catalog.townAcceptors);
    if (!hasIndustrySinks && !hasTownSinks) continue;
    local sinks = hasIndustrySinks ? catalog.acceptors[cargo] : [];

    // Industrie cible en B : conserver ses indices dans l'ordre du catalogue,
    // une fois par cargo. Si elle est en A, toutes les destinations restent possibles.
    local targetSinks = null;
    if (targetKind == "industry" && targetId >= 0) {
      targetSinks = [];
      foreach (index in sinks)
        if (industries[index].id == targetId) targetSinks.append(index);
    }
    foreach (si in sources) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:source", si);
      local source = industries[si];
      if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, source.tile)) continue;
      local monthly = AIIndustry.GetLastMonthProduction(source.id, cargo);
      local ss = served[si];
      /* Source par cargo : la source n'est servie pour ce cargo que si une de nos lignes
       * fret le charge deja en A. */
      local originCargoWhy = null;
      if (ss != null) {
        originCargoWhy = OpexOriginCargoWhy(lines, source.tile, cargo);
        if (originCargoWhy != null) ss = null;
      }
      if (ASYNC_SUBTRACT_RIVAL_CARGO && ss == null)
        monthly = OpexEstimRivalAvailableMonthly(monthly,
            AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
      local longGood = OpexLongGoodsEvalSource(source, cargo, lines);
      local others2 = null;
      local sibling = (ss != null && longGood == null)
          ? OpexRailSiblingParent(catalog, lines, ss, cargo, source, monthly) : null;
      local industryMark = profile != null ? OpexOpsMeasureBegin() : null;
      local otherSource = targetSinks != null && source.id != targetId;
      local destinations = otherSource ? targetSinks : sinks;
      for (local k = 0; k < destinations.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:industry_pair", k);
        if (longGood != null) continue;
        local di = destinations[k];
        if (di == si) continue;
        if (targetKind == "town") continue;
        if (abandonedPairs != null) {
          local pairKey = "freight|" + cargo + "|" + source.id + "|" + industries[di].id;
          if (pairKey in abandonedPairs) { unit.abandonedRejected++; continue; }
        }
        stats.pairsTotal++;
        local sd = served[di];
        /* Avec une source neuve et une destination desservie, garder la paire et joindre la gare existante.
         * Ce chemin n'est pas convergent. La recherche d'une gare voisine exige une exclusion. */
        local keepServedDestination = ss == null && sd != null;
        if (sibling != null && sd == null) {
          if (OpexRailOpenBAlreadyCovered(catalog, lines, cargo, industries[di].tile, sibling)) {
            stats.pairsOriginServed++;
            if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=too_close_no_join_b"
                + " src=" + source.tile + " dst=" + industries[di].tile + " cargo=" + cargo);
            continue;
          }
          local siblingTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
          local kept = OpexRailSiblingEmit(catalog, stats, profile, cruiseCache, cargo, source,
                                           industries[di].tile, siblingTransformer, sibling);
          if (kept != null) out.append(kept);
          continue;
        }
        /* Le raccordement concerne uniquement la destination B d'une origine A libre. Une gare soeur qui
         * reutilise deja A devrait raccorder DEUX gares : aucun plan ne le garantit. */
        if (sibling != null && sd != null) {
          if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=both_ends_served src="
              + source.tile + " dst=" + industries[di].tile);
          stats.pairsOriginServed++;
          continue;
        }
        if (!keepServedDestination && (ss != null || sd != null)) {
          /* Paires deja rejetees. A 0 le drapeau est faux : aucun appel, pairsOriginServed. */
          local attached = null;
          if (ss == null && sd != null) {
            attached = OpexRailConvergentServiceInfo(lines, sd, cargo, source.tile);
          }
          if (attached == null) {
            stats.pairsOriginServed++;
            continue;
          }
          if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:OpexRailEmitConvergentPair", ASYNC_REGEN_WHERE_LOG.idx);
          local kept = OpexRailEmitConvergentPair(catalog, stats, profile, cruiseCache, cargo,
                                              source, industries[di], monthly, others2, attached);
          if (kept != null) out.append(kept);
          continue;
        }
        local isTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
        local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
        local secondary = null;
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:pair_candidate", ASYNC_REGEN_WHERE_LOG.idx);
        local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
                                            industries[di].tile, monthly, false, stats, isTransformer, profile, cruiseCache,
                                            secondary);
        if (profile != null) {
          profile.freightIndustryCandidateOps += OpexOpsMeasureEnd(candidateMark);
          profile.freightIndustryCandidateCalls++;
        }
        if (candidate != null) {
          if (keepServedDestination) candidate.alreadyServedDestination <- 1;
          if (originCargoWhy != null) candidate.originCargoKeep <- originCargoWhy;
          out.append(candidate);
        }
      }
      if (profile != null) profile.freightIndustryOps += OpexOpsMeasureEnd(industryMark);

      /* Livraison des marchandises complexes aux villes acceptatrices (Goods, Food, Mail, etc.) */
      // Le curseur des biens longs avance meme sur une autre source.
      if (otherSource && longGood == null) continue;
      if (hasTownSinks) {
        local townMark = profile != null ? OpexOpsMeasureBegin() : null;
        local townSinks = catalog.townAcceptors[cargo];
        /* Les couples retenus de cette source passent d'abord (k < 0), dans
         * leur part de tranche, puis les villes du curseur (k >= 0). Hors fret longue distance, reemit
         * est null, reemitSteps vaut 0 et la boucle est l'historique. */
        local reemit = longGood != null ? OpexLongGoodsBeginReemit(longGood, source, cargo, townSinks) : null;
        local reemitSteps = reemit != null ? reemit.towns.len() : 0;
        for (local k = -reemitSteps; k < townSinks.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:town_pair", k);
          local retained = k < 0 ? OpexLongGoodsNextReemit(reemit, longGood, k + reemitSteps) : null;
          if (k < 0 && retained == null) { k = -1; continue; } // part des retenus consommee : curseur.
          if (retained != null && !(retained.key in LONG_GOODS_REEMIT_PAIRS)) continue; // sorti depuis Begin.
          /* La premiere ville du curseur reste garantie apres les retenus, comme sans eux. */
          if (longGood != null && k >= 0 && (k >= LONG_GOODS_TOWNS_PER_PASS || (longGood.ops >= LONG_GOODS_SLICE_OPS && !(k == 0 && reemit != null)))) break;
          local town = retained != null ? retained.town : townSinks[longGood != null ? (k + longGood.townStart) % townSinks.len() : k];
          /* Ville du curseur deja retenue : evaluee par la file des retenus, simple visite ici. */
          if (reemit != null && retained == null && (town.id in reemit.ids)) { longGood.visits++; continue; }
          if (longGood != null && !OpexLongGoodsAdmitPair(longGood, source, town, retained != null)) {
            unit.sourceRejected++;
            if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, longGood.reason);
            continue;
          }
          if (targetKind == "industry" && targetId >= 0 && source.id != targetId) continue;
          if (targetKind == "town" && targetId >= 0 && town.id != targetId) continue;
          local townGuardMark = (profile != null && PROFILE_RAIL_FREIGHT_GUARDS) ? OpexOpsMeasureBegin() : null;
          if (abandonedPairs != null) {
            /* Utiliser "t" + town.id au lieu de GetIndustryID (aucune industrie valide
             * pour une ville), en coherence avec OpexAbandonedPairKey. */
            local pairKey = "freight|" + cargo + "|" + source.id + "|t" + town.id;
            if (pairKey in abandonedPairs) {
              unit.abandonedRejected++;
              if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
              if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "abandoned");
              continue;
            }
          }
          stats.pairsTotal++;
          local townServiceMark = (profile != null && PROFILE_RAIL_FREIGHT_GUARDS) ? OpexOpsMeasureBegin() : null;
          local st = null;
          if (townServiceCache != null && town.id in townServiceCache) st = townServiceCache[town.id];
          else {
            st = OpexOriginService(lines, town.tile);
            if (townServiceCache != null) townServiceCache[town.id] <- st;
          }
          if (townServiceMark != null) { profile.freightTownServiceOps += OpexOpsMeasureEnd(townServiceMark); profile.freightTownServiceCalls++; }
          if (sibling != null && st == null) {
            if (OpexRailOpenBAlreadyCovered(catalog, lines, cargo, town.tile, sibling)) {
              stats.pairsOriginServed++;
              if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=too_close_no_join_b"
                  + " src=" + source.tile + " dst=" + town.tile + " cargo=" + cargo);
              continue;
            }
            local kept = OpexRailSiblingEmit(catalog, stats, profile, cruiseCache, cargo, source,
                                             town.tile, false, sibling);
            if (kept != null) {
              kept.dstTown <- town.id;
              out.append(kept);
            }
            continue;
          }
          /* La gare destinee aux biens longue distance est choisie par le filtre de sites
           * autour de la ville, pas au centre ; une ligne rail OpexAI deja presente pres
           * du centre (voyageurs en pratique) ne la bloque donc pas. Seuls les couples
           * ordinaires (longGood nul, donc sans couple retenu) sont refuses ici. */
          if (longGood == null && (ss != null || st != null)) {
            stats.pairsOriginServed++;
            if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
            continue;
          }
          if (longGood != null && st != null && DECISION_LOG)
            OpexLongGoodsLog("DEST_SHARED", "industry=" + source.id + " town=" + town.id + " blocked=" + (st.blocked ? 1 : 0));
          local townMonthly = longGood != null ? longGood.monthly : monthly;
          if (townMonthly <= 0) { unit.emptyRejected++;
            if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "no_residual");
            if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
            continue;
          }
          if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
          if (PROBE_TOWN_RATING_EXPOSURE) {
            OpexObserveTownRatingExposure("rail", "candidate_gen", town.id);
          }
          local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
          local goodsWorkStart = longGood != null ? OpexOpsMeasureBegin() : null;
          /* Diagnostic : compteurs avant l'essai, pour nommer la cause du rejet economique. */
          local goodsRejectionsBefore = (longGood != null && DECISION_LOG)
              ? [stats.economicsUnavailable, stats.profitNonPositive, stats.ratioTooLow] : null;
          if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:pair_candidate", ASYNC_REGEN_WHERE_LOG.idx);
          local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
                                              town.tile, townMonthly, longGood != null, stats, false, profile, cruiseCache, null, longGood != null);
          if (longGood != null) longGood.ops += OpexOpsMeasureEnd(goodsWorkStart);
          if (profile != null) {
            profile.freightTownCandidateOps += OpexOpsMeasureEnd(candidateMark);
            profile.freightTownCandidateCalls++;
          }
          if (candidate != null) {
            candidate.dstTown <- town.id;
            if (originCargoWhy != null && longGood == null) candidate.originCargoKeep <- originCargoWhy;
            if (longGood != null) {
              candidate.longGoodsRoute <- true;
              candidate.goodsInputStation <- longGood.row.station;
              local siteMark = OpexOpsMeasureBegin();
              local siteCheck = OpexLongGoodsPreflightSites(catalog, candidate);
              longGood.ops += OpexOpsMeasureEnd(siteMark);
              if (!siteCheck.ready) {
                stats.unsitable++;
                stats.accepted--;
                if (DECISION_LOG) OpexLongGoodsLog("REJECT", "industry=" + source.id + " town=" + town.id
                    + " reason=" + siteCheck.reason + " sitable=0 phase=admission");
                /* Reprendre cette ville au prochain passage si le scan est incomplet. */
                if (siteCheck.pending && retained != null) { k = -1; continue; } // retenu garde, scan a reprendre.
                if (siteCheck.pending) { longGood.visits--; break; }
                if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "site:" + siteCheck.reason);
                continue;
              }
              if (DECISION_LOG) OpexLongGoodsLog("CANDIDATE", "industry=" + source.id + " town=" + town.id
                  + " distance=" + candidate.distance + " monthly=" + townMonthly + " trains=" + candidate.trains
                  + " wagons=" + candidate.wagons + " profit=" + candidate.profitAnnual + " capital=" + candidate.capital);
              OpexLongGoodsEmitCandidate(source, town, cargo, retained, candidate);
            }
            out.append(candidate);
          } else if (longGood != null && DECISION_LOG) {
            OpexLongGoodsLog("REJECT", "industry=" + source.id + " town=" + town.id
                + " reason=economics_or_site no_model=" + stats.economicsUnavailable
                + " profit=" + stats.profitNonPositive + " ratio=" + stats.ratioTooLow + " sitable=" + stats.unsitable
                + " cause=" + (goodsRejectionsBefore == null ? "unknown"
                    : (stats.economicsUnavailable > goodsRejectionsBefore[0] ? "no_model"
                    : (stats.profitNonPositive > goodsRejectionsBefore[1] ? "profit"
                    : (stats.ratioTooLow > goodsRejectionsBefore[2] ? "ratio" : "other"))))
                + " monthly=" + townMonthly
                + " distance=" + AIMap.DistanceManhattan(source.tile, town.tile));
          }
          if (candidate == null && retained != null) OpexLongGoodsRejectReemit(longGood, retained, "economics");
        }
        if (profile != null) profile.freightTownOps += OpexOpsMeasureEnd(townMark);
        if (longGood != null) OpexLongGoodsFinishSource(longGood, source);
        /* Biens a courte distance. Une fois l'usine liberee, les villes plus proches que
         * LONG_GOODS_DISTANCE_MIN sont candidates ordinaires. Le portefeuille arbitre entre court et long. */
        if (longGood != null && ss == null && originCargoWhy != null
            && targetKind != "industry" && targetKind != "town") {
          for (local k = 0; k < townSinks.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "rail_freight:short_good", k);
            OpexOriginCargoShortGood(catalog, lines, out, stats, abandonedPairs, profile, cruiseCache,
                cargo, source, monthly, townSinks[k], townServiceCache, originCargoWhy);
          }
        }

      }
    }
  }
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncFreightCandidates", "after_last_yield", ASYNC_REGEN_WHERE_LOG.idx);
}

function OpexRailBandsLogged(owner, s)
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
