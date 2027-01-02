// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Planification des liaisons aeriennes par OpexAirPlans et ses etapes. */
/* Seuils historiques du planificateur : distances
 * 30/32 au depart et 20 pour un hub, seuil de vitesse 400, population 2500 pour un petit
 * aeroport et demande minimale 10. Aucune derivation commune ni calibration de ces
 * valeurs n'est citee dans le rapport ; elles ne sont pas les limites physiques du jeu. */
/* Une paire d'aeroports est non orientee. Generation et chantier ecrivent
 * exactement la meme cle, meme si un hub inverse l'ordre des extremites. */
function OpexAirPairKey(siteA, siteB)
{
  local a = siteA.town.tile;
  local b = siteB.town.tile;
  if (a > b) {
    local swap = a;
    a = b;
    b = swap;
  }
  return "air|" + a + "|" + b;
}

/* Compatibilite avec les sauvegardes ou les paires etaient orientees. Les anciennes cles
 * pouvaient avoir ete ecrites dans l'autre sens. */
function OpexAirPairIsAbandoned(abandoned, siteA, siteB)
{
  if (abandoned == null || siteA == null || siteB == null) return false;
  local canonical = OpexAirPairKey(siteA, siteB);
  if (canonical in abandoned) return true;
  local legacyForward = "air|" + siteA.town.tile + "|" + siteB.town.tile;
  if (legacyForward != canonical && (legacyForward in abandoned)) return true;
  local legacyReverse = "air|" + siteB.town.tile + "|" + siteA.town.tile;
  return legacyReverse != canonical && (legacyReverse in abandoned);
}

/* Identifier la ville de rattachement d'un hub aerien. */
function OpexAirHubTownId(h)
{
  if (h != null) {
    if (("town" in h) && h.town != null && ("id" in h.town)) return h.town.id;
    if (("anchor" in h) && AIMap.IsValidTile(h.anchor)) return AITile.GetClosestTown(h.anchor);
  }
  return -1;
}

/* Calcul du delta d'opcodes consommes depuis (t0, l0), avec le budget du protocole
 * OPS_PER_TICK documente dans budget.nut. */
function OpexAirCalcDeltaOps(t0, l0)
{
  local left = AIController.GetOpsTillSuspend();
  local elapsed = AIController.GetTick() - t0;
  return elapsed <= 0
    ? l0 - left
    : l0 + (elapsed - 1) * OPS_PER_TICK + (OPS_PER_TICK - left);
}

/* 1. Preparation : combos, villes, OpexAirTownPoolLimit, indices et reprise. */
function OpexAirPlansPrepare(ctx)
{
  local catalog = ctx.catalog;
  local lines = ctx.lines;
  local targetTownId = ctx.targetTownId;
  local resumeState = ctx.resumeState;
  local t0_all = ctx.t0_all;
  local sliced = ctx.sliced;

  if (!sliced) {
    OpexAirResetStationCoverageTownCache();
  } else if (!("stationCoverageTownCacheInit" in resumeState)) {
    OpexAirResetStationCoverageTownCache();
    resumeState.stationCoverageTownCacheInit <- true;
  }

  /* Reutiliser seulement la preparation stable et relire les entrees variables. */
  if (OPEX_AIR_LAZY_SITES_ENABLED && sliced && ("sitePreparationMemo" in resumeState)
      && !resumeState.done && OpexAirLazyRestorePrepare(ctx)) return true;
  if (sliced) {
    if (!("done" in resumeState)) resumeState.done <- false;
    if (resumeState.done) {
      ctx.bestPlan = ("bestPlan" in resumeState) ? resumeState.bestPlan : null;
      return false;
    }
    if (!("combo" in resumeState)) resumeState.combo <- 0;
    if (!("a" in resumeState)) resumeState.a <- 0;
    if (!("b" in resumeState)) resumeState.b <- 1;
    if (!("sites" in resumeState)) resumeState.sites <- null;
    if (!("bestPlan" in resumeState)) resumeState.bestPlan <- null;
    if (!("stationLimitedTowns" in resumeState)) resumeState.stationLimitedTowns <- {};
    if (!("perfOpsSites" in resumeState)) resumeState.perfOpsSites <- 0;
    if (!("perfOpsEval" in resumeState)) resumeState.perfOpsEval <- 0;
    if (!("perfProbesCount" in resumeState)) resumeState.perfProbesCount <- 0;
    if (!("perfCheapSkip" in resumeState)) resumeState.perfCheapSkip <- 0;
    if (!("perfSitesFound" in resumeState)) resumeState.perfSitesFound <- 0;
    if (!("totalOps" in resumeState)) resumeState.totalOps <- 0;
    if (!("startTick" in resumeState)) resumeState.startTick <- t0_all;
    if (!("towns" in resumeState)) resumeState.towns <- null;
    if (!("combos" in resumeState)) resumeState.combos <- null;
    if (!("townLimit" in resumeState)) resumeState.townLimit <- -1;
    if (!("scanIndex" in resumeState)) resumeState.scanIndex <- 0;
    if (!("scanSites" in resumeState)) resumeState.scanSites <- [];
    if (!("scanProbes" in resumeState)) resumeState.scanProbes <- null;
    if (!("rankIndex" in resumeState)) resumeState.rankIndex <- 0;
    if (!("rankSites" in resumeState)) resumeState.rankSites <- [];
    if (!("topSlotTownIds" in resumeState)) resumeState.topSlotTownIds <- null;
  }
  if (sliced) {
    if (!("airPlanCounters" in resumeState)) {
      resumeState.airPlanCounters <- { calls = 0, demandOps = 0, demandTicks = 0,
          staticOps = 0, staticTicks = 0, scanOps = 0, scanTicks = 0,
          engineEvals = 0, winnerOps = 0, winnerTicks = 0, noWinner = 0,
          endpointHits = 0, endpointMisses = 0 };
    }
    if (!("airEndpointCache" in resumeState)) resumeState.airEndpointCache <- {};
    OPEX_AIR_PLAN_PERF_STATS = resumeState.airPlanCounters;
    OPEX_AIR_ENDPOINT_CACHE = resumeState.airEndpointCache;
  } else {
    OPEX_AIR_PLAN_PERF_STATS = { calls = 0, demandOps = 0, demandTicks = 0,
        staticOps = 0, staticTicks = 0, scanOps = 0, scanTicks = 0,
        engineEvals = 0, winnerOps = 0, winnerTicks = 0, noWinner = 0,
        endpointHits = 0, endpointMisses = 0 };
    OPEX_AIR_ENDPOINT_CACHE = {};
  }
  local perfOpsSites = sliced ? resumeState.perfOpsSites : 0;
  local perfOpsEval = sliced ? resumeState.perfOpsEval : 0;
  local perfProbesCount = sliced ? resumeState.perfProbesCount : 0;
  local perfCheapSkip = sliced ? resumeState.perfCheapSkip : 0;
  local perfSitesFound = sliced ? resumeState.perfSitesFound : 0;

  local combos = sliced && resumeState.combos != null
      ? resumeState.combos
      : ((("airCombos" in catalog) && catalog.airCombos != null && catalog.airCombos.len() > 0)
          ? catalog.airCombos
          : (catalog.airport != null && catalog.plane != null ? [{ airport = catalog.airport, plane = catalog.plane }] : []));
  if (sliced && resumeState.combos == null) resumeState.combos = combos;
  local servedDiag = sliced && ("servedDiag" in resumeState) ? resumeState.servedDiag : null;
  if (DECISION_LOG && servedDiag == null) {
    AIR_PLAN_DIAG_SEQ++;
    servedDiag = {
      scan = AIR_PLAN_DIAG_SEQ,
      nullCalls = 0, emptyCalls = 0, nonemptyCalls = 0,
      trueCalls = 0, falseCalls = 0,
      loggedFalseTowns = {}, loggedFalseCount = 0, noAirLogged = false,
    };
    local linesState = lines == null ? "null" : (lines.len() == 0 ? "empty" : "nonempty");
    local lineCount = lines == null ? 0 : lines.len();
    local airLineCount = 0;
    if (lines != null) {
      foreach (line in lines) {
        if (("mode" in line) && line.mode == "air") airLineCount++;
      }
    }
    OpexDecide("AIR_PLAN_INPUT", "scan=" + servedDiag.scan + " lines_state=" + linesState
               + " line_count=" + lineCount + " air_line_count=" + airLineCount
               + " combos=" + combos.len());
    if (sliced) resumeState.servedDiag <- servedDiag;
  }
  if (combos.len() == 0) {
    if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "no_engine", 1);
    if (DECISION_LOG) {
      OpexDecide("AIR_SERVED_SUMMARY", "scan=" + servedDiag.scan
                 + " null_calls=0 empty_calls=0 nonempty_calls=0 true_calls=0 false_calls=0"
                 + " false_towns_logged=0");
    }
    if (sliced) {
      resumeState.bestPlan = null;
      resumeState.sites = null;
      resumeState.done = true;
    }

    ctx.bestPlan = null;
    return false;
  }

  /* Construire une fois par appel les index exacts des lignes aeriennes (les
   * lignes ne changent pas pendant la planification). Memes resolutions de gare que les boucles
   * qu'ils remplacent : nombre de routes par gare (decouverte des hubs) et paires deja reliees
   * (hub a hub), au lieu d'un parcours de toutes les lignes par hub et par paire de hubs. */
  local hubIndex = null;
  if (lines != null) {
    hubIndex = { routes = {}, pairs = {} };
    foreach (other in lines) {
      if (!("mode" in other) || other.mode != "air") continue;
      local oA = OpexAirLineStationId(other, 0);
      local oB = OpexAirLineStationId(other, 1);
      hubIndex.routes.rawset(oA, ((oA in hubIndex.routes) ? hubIndex.routes[oA] : 0) + 1);
      if (oB != oA) hubIndex.routes.rawset(oB, ((oB in hubIndex.routes) ? hubIndex.routes[oB] : 0) + 1);
      if (AIStation.IsValidStation(oA) && AIStation.IsValidStation(oB)) {
        hubIndex.pairs.rawset(oA + "|" + oB, true);
        hubIndex.pairs.rawset(oB + "|" + oA, true);
      }
    }
  }

  local topSlotTownIds = sliced && resumeState.topSlotTownIds != null
      ? resumeState.topSlotTownIds
      : {};
  local towns = sliced && resumeState.towns != null
      ? resumeState.towns
      : OpexAirSortedTowns(catalog.towns);
  if (!sliced || resumeState.towns == null) {
    /* La reservation anticipee de deux creneaux ne concerne que les plus grandes
     * villes deja couvertes par la politique early-slot. Calculer ce rang
     * avant une eventuelle remise en tete targetTownId preserve le vrai
     * classement par population. */
    if (OpexAirSlotSignalEnabled() && OPEX_AIR_SLOT_TARGET_TOWNS > 0
        && OpexLevelAllows("second_airport_same_town")) {
      /* Cette liste autorise le second slot proactif d'une ville
       * deja servie par Opex, au niveau 2 seulement. */
      local slotTownLimit = towns.len() < OPEX_AIR_SLOT_TARGET_TOWNS
          ? towns.len() : OPEX_AIR_SLOT_TARGET_TOWNS;
      for (local slotTownIndex = 0; slotTownIndex < slotTownLimit; slotTownIndex++) {
        if (towns[slotTownIndex].pop >= AIR_EARLY_SLOT_MIN_POP) {
          topSlotTownIds.rawset(towns[slotTownIndex].id, true);
        }
      }
    }
    if (sliced) resumeState.topSlotTownIds = topSlotTownIds;
    if (targetTownId >= 0) {
      local targetedTowns = [];
      foreach (town in towns) if (town.id == targetTownId) targetedTowns.append(town);
      foreach (town in towns) if (town.id != targetTownId) targetedTowns.append(town);
      towns = targetedTowns;
    } else if (sliced) {
      OpexAirCatalogRankDirtyTowns();
      towns.sort(OpexAirCatalogCompareTownPrio);
    }
    if (sliced) resumeState.towns = towns;
  }
  local limit = sliced && resumeState.townLimit >= 0
      ? resumeState.townLimit
      : OpexAirTownPoolLimit(towns);
  if (sliced) resumeState.townLimit = limit;
  /* Sous sonde seulement, journaliser une generation complete par an (aucun appel
   * d'API au defaut). Les bornes et les tuiles permettent de situer toute paire d'AAAHogEx par
   * rapport aux bandes de distance (airMin = bascule rail/avion). En mode reprenable,
   * la decision est prise a la premiere tranche et conservee dans resumeState. */
  local airSiteScanYear = -1;
  local logAirSiteScan = false;
  if (sliced && ("logAirSiteScan" in resumeState)) {
    airSiteScanYear = resumeState.airSiteScanYear;
    logAirSiteScan = resumeState.logAirSiteScan;
  } else {
    if (PROBE_BOTTLENECK_ENABLED && targetTownId < 0) {
      airSiteScanYear = AIDate.GetYear(AIDate.GetCurrentDate());
      logAirSiteScan = OPEX_AIR_GEN_LOG_YEAR != airSiteScanYear;
    }
    if (logAirSiteScan) {
      OPEX_AIR_GEN_LOG_YEAR = airSiteScanYear;
      local poolLimit = towns.len() < 120 ? towns.len() : 120;
      local townsStr = "";
      for (local idx = 0; idx < poolLimit; idx++) {
        if (idx > 0) townsStr += ",";
        townsStr += towns[idx].id + ":" + towns[idx].pop + ":" + towns[idx].tile;
      }
      local airDistanceBounds = OpexCatalogBounds(catalog);
      OpexLogAirSlotProbe("C78_AIRPOOL", "year=" + airSiteScanYear + " pool=" + limit
          + " mapx=" + AIMap.GetMapSizeX() + " airMin=" + airDistanceBounds.airMin + " airMax=" + airDistanceBounds.airMax
          + " railMin=" + airDistanceBounds.railMin + " railMax=" + airDistanceBounds.railMax
          + " overlap=" + airDistanceBounds.railAirOverlapMin
          + " e_cash=" + AIError.ERR_NOT_ENOUGH_CASH + " e_authority=" + AIError.ERR_LOCAL_AUTHORITY_REFUSES
          + " e_clear=" + AIError.ERR_AREA_NOT_CLEAR + " e_flat=" + AIError.ERR_FLAT_LAND_REQUIRED
          + " e_site=" + AIError.ERR_SITE_UNSUITABLE
          + " e_town_stations=" + AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN
          + " e_too_close=" + AIStation.ERR_STATION_TOO_CLOSE_TO_ANOTHER_STATION
          + " towns=" + townsStr);
    }
    if (sliced) {
      resumeState.airSiteScanYear <- airSiteScanYear;
      resumeState.logAirSiteScan <- logAirSiteScan;
    }
  }
  local stationLimitedTowns = sliced ? resumeState.stationLimitedTowns : {};
  local bestPlan = sliced ? resumeState.bestPlan : null;
  /* GetMonthlyMaintenanceCost expose le tarif potentiel, pas une depense toujours active.
   * CompaniesGenStatistics ne le debite que si l'entretien est actif.
   * Verifier le reglage de la partie pour eviter de rejeter des paires
   * rentables en leur imputant des frais que le jeu ne facture pas. */
  local infrastructureMaintenance =
      AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0;
  local comboStart = sliced ? resumeState.combo : 0;

  ctx.combos = combos;
  ctx.servedDiag = servedDiag;
  ctx.hubIndex = hubIndex;
  ctx.topSlotTownIds = topSlotTownIds;
  ctx.towns = towns;
  ctx.limit = limit;
  ctx.airSiteScanYear = airSiteScanYear;
  ctx.logAirSiteScan = logAirSiteScan;
  ctx.stationLimitedTowns = stationLimitedTowns;
  ctx.bestPlan = bestPlan;
  ctx.infrastructureMaintenance = infrastructureMaintenance;
  ctx.comboStart = comboStart;
  ctx.perfOpsSites = perfOpsSites;
  ctx.perfOpsEval = perfOpsEval;
  ctx.perfProbesCount = perfProbesCount;
  ctx.perfCheapSkip = perfCheapSkip;
  ctx.perfSitesFound = perfSitesFound;

  if (OPEX_AIR_LAZY_SITES_ENABLED && sliced) OpexAirLazyStorePrepare(ctx);
  return true;
}

/* 2. Recherche des sites : sondage des villes candidates et revalidation avant classement. */
function OpexAirPlansFindSites(ctx, comboIndex, combo, airport, plane, resumingCombo)
{
  local sliced = ctx.sliced;
  local resumeState = ctx.resumeState;
  local opsBudget = ctx.opsBudget;
  local deadlineTick = ctx.deadlineTick;
  local limit = ctx.limit;
  local stationLimitedTowns = ctx.stationLimitedTowns;
  local towns = ctx.towns;
  local lines = ctx.lines;
  local targetTownId = ctx.targetTownId;
  local servedDiag = ctx.servedDiag;
  local topSlotTownIds = ctx.topSlotTownIds;
  local logAirSiteScan = ctx.logAirSiteScan;
  local airSiteScanYear = ctx.airSiteScanYear;
  local t0_all = ctx.t0_all;
  local l0_all = ctx.l0_all;
  local perfOpsSites = ctx.perfOpsSites;
  local perfOpsEval = ctx.perfOpsEval;
  local perfProbesCount = ctx.perfProbesCount;
  local perfCheapSkip = ctx.perfCheapSkip;
  local perfSitesFound = ctx.perfSitesFound;
  local bestPlan = ctx.bestPlan;
  local _calcDeltaOps = OpexAirCalcDeltaOps;

  local sites = resumingCombo ? resumeState.sites : [];
  if (!resumingCombo) {
    local scanSites = sliced ? resumeState.scanSites : [];
    local probes = sliced && resumeState.scanProbes != null
        ? resumeState.scanProbes
        : {
            left = AIR_MAX_SITE_PROBES, townsLeft = limit, tested = 0, cheapSkip = 0,
            stationLimitedTowns = stationLimitedTowns
          };
    local scanStart = sliced ? resumeState.scanIndex : 0;
    local scanEnd = limit;
    if (OPEX_AIR_LAZY_SITES_ENABLED && ("siteScanEnd" in ctx)) scanEnd = ctx.siteScanEnd;
    local testedBefore = probes.tested;
    local cheapBefore = ("cheapSkip" in probes) ? probes.cheapSkip : 0;
    local foundBefore = scanSites.len();
    local tSites0 = AIController.GetTick();
    local lSites0 = AIController.GetOpsTillSuspend();
    for (local i = scanStart; i < scanEnd; i++) {
      probes.townsLeft = limit - i;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("air", 1);
      if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(towns[i], null, -1, ctx.catalog)) {
        /* Levier A : bridage de difficulte (Easy). Medium et Hard : lecture du drapeau. */
      } else {
        /* Ne filtrer que les lignes aeriennes existantes : un aeroport ne concurrence pas une
         * gare ferroviaire, et exclure les villes deja servies en rail empechait toute
         * construction aerienne sur une carte partiellement couverte. */
        local isServed = OpexAirTownServed(towns[i], lines, servedDiag);
        local secondAirportSlot = isServed && (towns[i].id in topSlotTownIds)
            && OpexAirSecondSlotOpen(towns[i]);
        local skipServed = isServed && !secondAirportSlot;
        if (skipServed) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "origin_served", 1);
          if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=origin_served");
        } else if (towns[i].pop < OPEX_AIRPORT_MIN_TOWN_POP) {
          /* Meme population minimale pour les grands et petits aeroports. */
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "town_population_floor", 1);
          if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=town_population_floor");
        } else {
          local secondSlotTownId = (targetTownId >= 0 && towns[i].id == targetTownId)
              ? targetTownId : -1;
          if (logAirSiteScan && ("airSiteRejection" in probes)) probes.airSiteRejection = null;
          local siteSearchStartTick = OPEX_AIR_LAZY_SITES_ENABLED ? AIController.GetTick() : -1;
          local site = OpexAirFindSite(towns[i], airport, probes, secondSlotTownId);
          if (site != null) {
            if (secondAirportSlot) site.secondAirportSlot <- true;
            if (OPEX_AIR_LAZY_SITES_ENABLED) OpexAirLazyRememberSite(site, airport, siteSearchStartTick);
            scanSites.append(site);
            if (logAirSiteScan) {
              if (towns[i].pop < 600) {
                OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=site population_filter=1 pop=" + towns[i].pop);
              } else {
                OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=site");
              }
            }
          }
          else {
            if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "no_site", 1);
            if (logAirSiteScan) {
              local siteFailureReason = "no_site_terrain";
              if (("airSiteRejection" in probes) && probes.airSiteRejection != null) siteFailureReason = probes.airSiteRejection;
              if (siteFailureReason != "no_site_slot" && OpexAirSlotSignalEnabled()
                  && AITown.GetAllowedNoise(towns[i].id) < 1) {
                siteFailureReason = "no_site_slot";
              }
              OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=" + siteFailureReason);
            }
          }
        }
      }
      if (sliced) {
        resumeState.combo = comboIndex;
        resumeState.scanIndex = i + 1;
        resumeState.scanSites = scanSites;
        resumeState.scanProbes = probes;
        local scanSliceOps = _calcDeltaOps(t0_all, l0_all);
        if ((opsBudget > 0 && scanSliceOps >= opsBudget)
            || (deadlineTick > 0 && AIController.GetTick() >= deadlineTick)) {
          perfOpsSites += _calcDeltaOps(tSites0, lSites0);
          perfProbesCount += probes.tested - testedBefore;
          perfCheapSkip += (("cheapSkip" in probes) ? probes.cheapSkip : 0) - cheapBefore;
          perfSitesFound += scanSites.len() - foundBefore;
          resumeState.bestPlan = bestPlan;
          resumeState.stationLimitedTowns = stationLimitedTowns;
          resumeState.perfOpsSites = perfOpsSites;
          resumeState.perfOpsEval = perfOpsEval;
          resumeState.perfProbesCount = perfProbesCount;
          resumeState.perfCheapSkip = perfCheapSkip;
          resumeState.perfSitesFound = perfSitesFound;
          resumeState.totalOps += scanSliceOps;
          ctx.perfOpsSites = perfOpsSites;
          ctx.perfOpsEval = perfOpsEval;
          ctx.perfProbesCount = perfProbesCount;
          ctx.perfCheapSkip = perfCheapSkip;
          ctx.perfSitesFound = perfSitesFound;
          return false;
        }
      }
    }
    perfOpsSites += _calcDeltaOps(tSites0, lSites0);
    if (sliced) {
      perfProbesCount += probes.tested - testedBefore;
      perfCheapSkip += (("cheapSkip" in probes) ? probes.cheapSkip : 0) - cheapBefore;
      perfSitesFound += scanSites.len() - foundBefore;
    } else {
      perfProbesCount += probes.tested;
      if ("cheapSkip" in probes) perfCheapSkip += probes.cheapSkip;
      perfSitesFound += scanSites.len();
    }

    /* La revalidation peut elle aussi consommer plusieurs ticks. Elle
     * reprend par index de site ; aucun site valide n'est sonde deux fois juste
     * parce qu'une tranche a rendu la main. */
    local rankableSites = sliced ? resumeState.rankSites : [];
    local rankStart = sliced ? resumeState.rankIndex : 0;
    for (local rankIndex = rankStart; rankIndex < scanSites.len(); rankIndex++) {
      local site = scanSites[rankIndex];
      if (OPEX_AIR_LAZY_SITES_ENABLED
          ? OpexAirLazyCheckSiteOk(site, airport, plane, stationLimitedTowns)
          : OpexAirSiteStillBuildable(site, airport, plane, false, stationLimitedTowns)) {
        rankableSites.append(site);
      } else if (PROBE_BOTTLENECK_ENABLED) {
        OpexPoolPipelineRecordReject("air", "site_stale_before_rank", 1);
      }
      if (sliced) {
        resumeState.combo = comboIndex;
        resumeState.rankIndex = rankIndex + 1;
        resumeState.rankSites = rankableSites;
        local rankSliceOps = _calcDeltaOps(t0_all, l0_all);
        if ((opsBudget > 0 && rankSliceOps >= opsBudget)
            || (deadlineTick > 0 && AIController.GetTick() >= deadlineTick)) {
          resumeState.bestPlan = bestPlan;
          resumeState.stationLimitedTowns = stationLimitedTowns;
          resumeState.perfOpsSites = perfOpsSites;
          resumeState.perfOpsEval = perfOpsEval;
          resumeState.perfProbesCount = perfProbesCount;
          resumeState.perfCheapSkip = perfCheapSkip;
          resumeState.perfSitesFound = perfSitesFound;
          resumeState.totalOps += rankSliceOps;
          ctx.perfOpsSites = perfOpsSites;
          ctx.perfOpsEval = perfOpsEval;
          ctx.perfProbesCount = perfProbesCount;
          ctx.perfCheapSkip = perfCheapSkip;
          ctx.perfSitesFound = perfSitesFound;
          return false;
        }
      }
    }
    sites = rankableSites;
    if (sliced) {
      resumeState.combo = comboIndex;
      resumeState.a = 0;
      resumeState.b = 1;
      resumeState.sites = sites;
      resumeState.scanIndex = 0;
      resumeState.scanSites = [];
      resumeState.scanProbes = null;
      resumeState.rankIndex = 0;
      resumeState.rankSites = [];
    }
  }
  /* En mode reprenable, ne pas reconstruire le meme panneau a chaque
   * tranche de paires. Outre la pollution de SIGN, AISign.BuildSign consomme
   * des opcodes et faisait de la reprise elle-meme une part majeure du cout. */
  if (!sliced || !resumingCombo) {
    OpexSign(AIMap.GetTileIndex(1, 3), "AS|S=" + sites.len() + "|A=" + airport.name);
  }

  ctx.sites = sites;
  ctx.perfOpsSites = perfOpsSites;
  ctx.perfOpsEval = perfOpsEval;
  ctx.perfProbesCount = perfProbesCount;
  ctx.perfCheapSkip = perfCheapSkip;
  ctx.perfSitesFound = perfSitesFound;
  return true;
}

/* 3. Arm " nouvelles paires " : evaluation de toutes les paires (a, b) de sites neufs. */
function OpexAirPlansNewPairs(ctx, comboIndex, combo, airport, plane, minDist, resumingCombo)
{
  local sites = ctx.sites;
  local sliced = ctx.sliced;
  local resumeState = ctx.resumeState;
  local opsBudget = ctx.opsBudget;
  local deadlineTick = ctx.deadlineTick;
  local stationLimitedTowns = ctx.stationLimitedTowns;
  local targetTownId = ctx.targetTownId;
  local lines = ctx.lines;
  local catalog = ctx.catalog;
  local paxBand = ctx.paxBand;
  local abandoned = ctx.abandoned;
  local infrastructureMaintenance = ctx.infrastructureMaintenance;
  local maxCapital = ctx.maxCapital;
  local projects = ctx.projects;
  local logAirSiteScan = ctx.logAirSiteScan;
  local airSiteScanYear = ctx.airSiteScanYear;
  local t0_all = ctx.t0_all;
  local l0_all = ctx.l0_all;
  local perfOpsSites = ctx.perfOpsSites;
  local perfOpsEval = ctx.perfOpsEval;
  local perfProbesCount = ctx.perfProbesCount;
  local perfCheapSkip = ctx.perfCheapSkip;
  local perfSitesFound = ctx.perfSitesFound;
  local bestPlan = ctx.bestPlan;
  local _calcDeltaOps = OpexAirCalcDeltaOps;

  local tEval0 = AIController.GetTick();
  local lEval0 = AIController.GetOpsTillSuspend();
  local siteValidity = {};
  /* Une regeneration AIR ciblee sur une ville ne conservera plus tard que les
   * projets qui touchent cette ville. OpexAirPlansPrepare met deja la cible en
   * tete : dans le cas normal, evaluer seulement a=0 transforme C(n,2) en O(n)
   * sans changer l'ensemble de candidats finalement reinjecte. Si l'invariant
   * ne tient pas, repli exact sur le parcours complet + filtre historique. */
  local targetSiteIndex = -1;
  if (targetTownId >= 0) {
    for (local targetIndex = 0; targetIndex < sites.len(); targetIndex++) {
      if (sites[targetIndex].town.id == targetTownId) {
        targetSiteIndex = targetIndex;
        break;
      }
    }
  }
  local pairOuterLimit = sites.len();
  if (targetTownId >= 0 && targetSiteIndex < 0) pairOuterLimit = 0;
  else if (targetTownId >= 0 && targetSiteIndex == 0) pairOuterLimit = 1;
  local startA = sliced && resumeState.combo == comboIndex ? resumeState.a : 0;
  local pairProgress = false;
  for (local a = startA; a < pairOuterLimit; a++) {
    local startB = sliced && resumeState.combo == comboIndex && a == startA
        ? resumeState.b : a + 1;
    for (local b = startB; b < sites.len(); b++) {
      if (sliced) {
        resumeState.bestPlan = bestPlan;
        resumeState.perfOpsSites = perfOpsSites;
        resumeState.perfOpsEval = perfOpsEval + _calcDeltaOps(tEval0, lEval0);
        resumeState.perfProbesCount = perfProbesCount;
        resumeState.perfCheapSkip = perfCheapSkip;
        resumeState.perfSitesFound = perfSitesFound;
        local sliceOps = _calcDeltaOps(t0_all, l0_all);
        /* Toujours consommer au moins UNE paire par appel. Le cout fixe de
         * reprise peut depasser le reliquat du tick ; rendre la main avant la
         * premiere paire bloquait alors eternellement sur le meme curseur. */
        if (pairProgress && ((opsBudget > 0 && sliceOps >= opsBudget)
            || (deadlineTick > 0 && AIController.GetTick() >= deadlineTick))) {
          resumeState.totalOps += sliceOps;
          ctx.bestPlan = bestPlan;
          ctx.perfOpsSites = perfOpsSites;
          ctx.perfOpsEval = perfOpsEval;
          ctx.perfProbesCount = perfProbesCount;
          ctx.perfCheapSkip = perfCheapSkip;
          ctx.perfSitesFound = perfSitesFound;
          return false;
        }
        resumeState.combo = comboIndex;
        resumeState.sites = sites;
        local nextA = a;
        local nextB = b + 1;
        if (nextB >= sites.len()) {
          nextA = a + 1;
          nextB = nextA + 1;
        }
        resumeState.a = nextA;
        resumeState.b = nextB;
        pairProgress = true;
        if (resumingCombo) {
          local keyA = sites[a].anchor;
          local keyB = sites[b].anchor;
          if (!(keyA in siteValidity)) {
            siteValidity.rawset(keyA, OpexAirSiteStillBuildable(
                sites[a], airport, plane, false, stationLimitedTowns));
          }
          if (!siteValidity[keyA]) continue;
          if (!(keyB in siteValidity)) {
            siteValidity.rawset(keyB, OpexAirSiteStillBuildable(
                sites[b], airport, plane, false, stationLimitedTowns));
          }
          if (!siteValidity[keyB]) continue;
        }
      }
      local pairMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      if (targetTownId >= 0
          && sites[a].town.id != targetTownId && sites[b].town.id != targetTownId) continue;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("air", 1);
      local distance = AIMap.DistanceManhattan(sites[a].town.tile, sites[b].town.tile);

      local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_AIR,
                                                      sites[a].anchor, sites[b].anchor);
      local flightDistance = OpexFlightDistance(sites[a].anchor, sites[b].anchor);
      if (distance < minDist) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_short", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=distance_short P=-1 C=-1");
        continue;
      }
      if (!OpexAirPairInBand(catalog, distance, flightDistance, paxBand)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "pax_band", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=pax_band P=-1 C=-1");
        continue;
      }
      if (AIR_MAX_DISTANCE > 0 && flightDistance > AIR_MAX_DISTANCE) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_long", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=distance_long P=-1 C=-1");
        continue;
      }
      if (plane.maxOrderDistance > 0 && flightDistance > plane.maxOrderDistance) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "max_order_distance", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=max_order_distance P=-1 C=-1");
        continue;
      }

      if (abandoned != null) {
        if (OpexAirPairIsAbandoned(abandoned, sites[a], sites[b])) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "abandoned", 1);
          if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=abandoned P=-1 C=-1");
          continue;
        }
      }

      local popA = sites[a].town.pop;
      local popB = sites[b].town.pop;
      local monthlyPax = ((popA + popB) * TOWN_CATCHMENT_SHARE_PCT) / 100;
      local opcodePadding = 0;
      if (monthlyPax < 10) monthlyPax = 10;
      if (a == 0 && b == 1 && !(OPEX_AIR_LAZY_SITES_ENABLED && ("singleSitePair" in ctx))) {
        OpexSign(AIMap.GetTileIndex(1, 5), "AX|PA=" + popA + "|PB=" + popB + "|MPX=" + monthlyPax);
      }

      local plan = {
        siteA = sites[a], siteB = sites[b], distance = flightDistance,
        orderDistance = orderDistance,
        airport = airport, plane = plane,
        monthlyPax = monthlyPax, planes = 1, capital = 0, economics = null,
        reuseA = false, reuseB = false, hubRoutes = 0, arm = "newpair",
        secondAirportSlotA = ("secondAirportSlot" in sites[a]) && sites[a].secondAirportSlot,
        secondAirportSlotB = ("secondAirportSlot" in sites[b]) && sites[b].secondAirportSlot,
      };
      local routeChoice = OpexAirCatalogChoice(catalog, plan, ctx.lines);
      local routePlane = routeChoice != null ? routeChoice.plane : null;
      local economics = routeChoice != null ? routeChoice.economics : null;
      local decisionEconomics = (routeChoice != null && ("decisionEconomics" in routeChoice) && routeChoice.decisionEconomics != null)
          ? routeChoice.decisionEconomics : null;
      local portfolioEconomics = (routeChoice != null && ("portfolioEconomics" in routeChoice) && routeChoice.portfolioEconomics != null)
          ? routeChoice.portfolioEconomics : null;
      local admissionEconomics = economics;
      if (EQUIPMENT_ROI_PROBE && routePlane != null && economics != null) {
        OpexProbeAirPreAdmissionRoi(catalog, airport, routePlane, flightDistance, monthlyPax,
            infrastructureMaintenance, maxCapital, 2, opcodePadding, economics, "pre_admission_newpair");
      }
      if (economics == null) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "economics_unavailable", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=economics_unavailable P=-1 C=-1");
        continue;
      }

      plan.orderDistance = orderDistance;
      plan.plane = routePlane;
      plan.planes = economics.planes;
      plan.capital = economics.capital;
      plan.economics = economics;
      if (decisionEconomics != null) plan.decisionEconomics <- decisionEconomics;
      if (portfolioEconomics != null) plan.portfolioEconomics <- portfolioEconomics;
      plan.targetPlanes <- routeChoice.targetPlanes;
      OpexAirReserveJoinedStops(catalog, plan);

      if (a == 0 && b == 1 && !(OPEX_AIR_LAZY_SITES_ENABLED && ("singleSitePair" in ctx))) {
        OpexSign(AIMap.GetTileIndex(1, 8), "AY|" + economics.capital + "|"
                                              + economics.profitAnnual);
        OpexSign(AIMap.GetTileIndex(1, 9), "AV|" + routePlane.speed + "|" + routePlane.capacity
                                              + "|" + economics.planes + "|"
                                              + economics.oneWayDays.tointeger());
      }
      if (admissionEconomics.profitAnnual <= 0) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "profit_nonpositive", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=profit_nonpositive P=" + economics.profitAnnual + " C=" + economics.capital);
      } else {
        if (logAirSiteScan) {
          OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=newpair combo=" + airport.type + ":" + plane.id + " townA=" + sites[a].town.id + " townB=" + sites[b].town.id + " dist=" + distance + " outcome=admitted P=" + economics.profitAnnual + " C=" + economics.capital);
        }
        bestPlan = OpexAirStoreRoutePlan(projects, plan, routeChoice, bestPlan);
      }
      if (pairMark != null) OpexSpanAgg("air.pair", pairMark);
    }
  }
  perfOpsEval += _calcDeltaOps(tEval0, lEval0);
  if (sliced) {
    resumeState.a = sites.len();
    resumeState.b = sites.len();
    resumeState.bestPlan = bestPlan;
    resumeState.perfOpsEval = perfOpsEval;
    local pairSliceOps = _calcDeltaOps(t0_all, l0_all);
    if ((opsBudget > 0 && pairSliceOps >= opsBudget)
        || (deadlineTick > 0 && AIController.GetTick() >= deadlineTick)) {
      resumeState.perfOpsSites = perfOpsSites;
      resumeState.perfProbesCount = perfProbesCount;
      resumeState.perfCheapSkip = perfCheapSkip;
      resumeState.perfSitesFound = perfSitesFound;
      resumeState.totalOps += pairSliceOps;
      ctx.bestPlan = bestPlan;
      ctx.perfOpsSites = perfOpsSites;
      ctx.perfOpsEval = perfOpsEval;
      ctx.perfProbesCount = perfProbesCount;
      ctx.perfCheapSkip = perfCheapSkip;
      ctx.perfSitesFound = perfSitesFound;
      return false;
    }
  }

  ctx.bestPlan = bestPlan;
  ctx.perfOpsSites = perfOpsSites;
  ctx.perfOpsEval = perfOpsEval;
  ctx.perfProbesCount = perfProbesCount;
  ctx.perfCheapSkip = perfCheapSkip;
  ctx.perfSitesFound = perfSitesFound;
  return true;
}

/* AIR 03/10 2 : signature topologique bon marche. Le nombre de lignes
 * aeriennes vivantes reprend le filtre de la decouverte (deadStreak < 2).
 * Le nombre de gares aeroport est celui de la compagnie. Deux topologies
 * distinctes de memes effectifs partagent donc la signature. */
function OpexAirHubTopologySignature(lines)
{
  local live = 0;
  if (lines != null) {
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("deadStreak" in line) && line.deadStreak >= 2) continue;
      live++;
    }
  }
  local stations = 0;
  local stationList = AIStationList(AIStation.STATION_AIRPORT);
  if (stationList != null) stations = stationList.Count();
  return live + ":" + stations;
}

function OpexAirNoteHubOrigin(ctx, orphan)
{
  if (!("orphanHubFlags" in ctx)) ctx.orphanHubFlags <- [];
  ctx.orphanHubFlags.append(orphan);
}

function OpexAirCopyHubList(hubs)
{
  local copy = [];
  if (hubs == null) return copy;
  foreach (hub in hubs) {
    copy.append({
      town = hub.town,
      anchor = hub.anchor,
      stationId = hub.stationId,
      routes = hub.routes,
    });
  }
  return copy;
}

function OpexAirCopySiteList(sites)
{
  local copy = [];
  if (sites == null) return copy;
  foreach (site in sites) copy.append(site);
  return copy;
}

/* Meme resolution que la decouverte des hubs issus d'une ligne. Les orphelins
 * gardent routes = 0 : la decouverte ne consulte pas l'index pour eux. */
function OpexAirCountStationRoutes(ctx, stationId)
{
  local hubIndex = ctx.hubIndex;
  if (hubIndex != null) {
    if (stationId in hubIndex.routes) return hubIndex.routes[stationId];
    return 0;
  }
  local routeCount = 0;
  local lines = ctx.lines;
  if (lines == null) return 0;
  foreach (other in lines) {
    if (!("mode" in other) || other.mode != "air") continue;
    local otherA = OpexAirLineStationId(other, 0);
    local otherB = OpexAirLineStationId(other, 1);
    if (otherA == stationId || otherB == stationId) routeCount++;
  }
  return routeCount;
}

/* Ne pas modifier l'ordre de decouverte, les indices de curseur
 * ni la longueur des snapshots. Une station non retenue car pleine par
 * DiscoverHubs pouvait revenir avec routes=0 par le bras orphelin. La
 * classification au point d'usage lit l'index des lignes deja construit (O(1)),
 * avec repli sur le parcours des lignes si l'index manque. Les lignes deadStreak>=2 comptent,
 * comme dans OpexAirBatchHubHasCapacity avant construction. */
function OpexAirValidateHubsAtUsage(ctx)
{
  foreach (hub in ctx.hubs) {
    hub.hubRouteLimitReached <- false;
    if (hub.routes != 0) continue;
    local effective = OpexAirCountStationRoutes(ctx, hub.stationId);
    if (effective <= 0) continue;
    if (!AIMap.IsValidTile(hub.anchor) || !AIAirport.IsAirportTile(hub.anchor)) {
      hub.hubRouteLimitReached = true;
      continue;
    }
    hub.routes = effective;
    hub.hubRouteLimitReached = effective >= OpexAirAirportMaxRoutes(AIAirport.GetAirportType(hub.anchor));
  }
}

function OpexAirRefreshHubRoutes(ctx, orphan)
{
  local hubs = ctx.hubs;
  if (hubs == null) return;
  for (local i = 0; i < hubs.len(); i++) {
    local isOrphan = orphan != null && i < orphan.len() && orphan[i];
    if (isOrphan) continue;
    hubs[i].routes = OpexAirCountStationRoutes(ctx, hubs[i].stationId);
  }
}

function OpexAirRestoredHubUsable(ctx, hub)
{
  if (hub == null || !("stationId" in hub)) return false;
  if (!("liveHubCache" in ctx)) ctx.liveHubCache <- {};
  local key = hub.stationId;
  if (key in ctx.liveHubCache) return ctx.liveHubCache[key];
  local ok = AIMap.IsValidTile(hub.anchor) && AIAirport.IsAirportTile(hub.anchor)
      && AIStation.IsValidStation(hub.stationId);
  if (ok && hub.routes >= OpexAirAirportMaxRoutes(AIAirport.GetAirportType(hub.anchor))) ok = false;
  ctx.liveHubCache.rawset(key, ok);
  return ok;
}

function OpexAirRestoredSiteUsable(ctx, site, airport, plane)
{
  if (site == null || !("anchor" in site)) return false;
  if (!("liveAirportSiteCache" in ctx)) ctx.liveAirportSiteCache <- {};
  local key = site.anchor;
  if (key in ctx.liveAirportSiteCache) return ctx.liveAirportSiteCache[key];
  local ok = OpexAirSiteStillBuildable(site, airport, plane, false, ctx.stationLimitedTowns);
  ctx.liveAirportSiteCache.rawset(key, ok);
  return ok;
}

/* Paires deja admises dans ce scan pour cet aeroport. Le moteur choisi peut
 * differer de l'avion du combo : la cle est le bras, le type d'aeroport et
 * la paire de villes. hubHubJ repart a 1, pas a 0 : 0 evaluerait un hub
 * contre lui-meme. */
function OpexAirRememberHubPairs(ctx, airport)
{
  local skip = {};
  local projects = ctx.projects;
  if (projects != null && airport != null && ("type" in airport)) {
    local airportType = airport.type;
    foreach (plan in projects) {
      if (plan == null) continue;
      if (!("arm" in plan) || (plan.arm != "hubsite" && plan.arm != "hubhub")) continue;
      if (!("airport" in plan) || plan.airport == null || !("type" in plan.airport)
          || plan.airport.type != airportType) continue;
      if (!("siteA" in plan) || !("siteB" in plan) || plan.siteA == null || plan.siteB == null) continue;
      if (!("town" in plan.siteA) || plan.siteA.town == null || !("tile" in plan.siteA.town)) continue;
      if (!("town" in plan.siteB) || plan.siteB.town == null || !("tile" in plan.siteB.town)) continue;
      skip.rawset(plan.arm + "|" + airportType + "|" + OpexAirPairKey(plan.siteA, plan.siteB), true);
    }
  }
  ctx.resumeState.skippedHubPairs <- skip;
  ctx.skippedHubPairs = skip;
}

function OpexAirSkipRestoredHubPair(ctx, airport, arm, hubA, hubB, site, plane)
{
  if (ctx.skippedHubPairs != null && airport != null && hubA != null) {
    local other = site != null ? site : hubB;
    if (other != null) {
      local key = arm + "|" + airport.type + "|" + OpexAirPairKey(hubA, other);
      if (key in ctx.skippedHubPairs) return true;
    }
  }
  if (!ctx.hubSnapshotRestored) return false;
  if (hubA != null && !OpexAirRestoredHubUsable(ctx, hubA)) return true;
  if (hubB != null && !OpexAirRestoredHubUsable(ctx, hubB)) return true;
  if (site != null && !OpexAirRestoredSiteUsable(ctx, site, airport, plane)) return true;
  return false;
}

/* "reuse" : meme combo, meme signature. "invalidate" : meme combo, signature
 * differente, curseurs remis au depart. "discover" : pas de snapshot
 * utilisable. Les compteurs vivent dans le curseur du scan. */
function OpexAirPrepareHubSnapshot(ctx, comboIndex, airport, plane)
{
  local resumeState = ctx.resumeState;
  local sig = OpexAirHubTopologySignature(ctx.lines);
  ctx.hubSnapshotSignature <- sig;
  ctx.hubSnapshotRestored = false;
  ctx.skippedHubPairs = ("skippedHubPairs" in resumeState) ? resumeState.skippedHubPairs : null;
  ctx.liveHubCache <- {};
  ctx.liveAirportSiteCache <- {};
  local snap = ("savedHubSnapshot" in resumeState) ? resumeState.savedHubSnapshot : null;
  if (snap != null && snap.combo == comboIndex && snap.sig == sig) {
    ctx.hubs = OpexAirCopyHubList(snap.hubs);
    ctx.sites = OpexAirCopySiteList(snap.sites);
    OpexAirRefreshHubRoutes(ctx, ("orphan" in snap) ? snap.orphan : null);
    ctx.hubSnapshotRestored = true;
    return "reuse";
  }
  if (snap != null && snap.combo == comboIndex) {
    delete resumeState.savedHubSnapshot;
    resumeState.hubPhase <- 0;
    resumeState.hubSiteI <- 0;
    resumeState.hubSiteJ <- 0;
    resumeState.hubHubI <- 0;
    resumeState.hubHubJ <- 1;
    OpexAirRememberHubPairs(ctx, airport);
    return "invalidate";
  }
  return "discover";
}

function OpexAirStoreHubSnapshot(ctx, comboIndex)
{
  local orphan = ("orphanHubFlags" in ctx) ? ctx.orphanHubFlags : [];
  local orphanCopy = [];
  foreach (flag in orphan) orphanCopy.append(flag ? 1 : 0);
  local sig = ("hubSnapshotSignature" in ctx) ? ctx.hubSnapshotSignature
      : OpexAirHubTopologySignature(ctx.lines);
  ctx.resumeState.savedHubSnapshot <- {
    combo = comboIndex,
    sig = sig,
    hubs = OpexAirCopyHubList(ctx.hubs),
    sites = OpexAirCopySiteList(ctx.sites),
    orphan = orphanCopy,
  };
}

function OpexAirCountHubSnapshot(ctx, kind)
{
  local resumeState = ctx.resumeState;
  if (!("hubSnapshotCounters" in resumeState)) {
    resumeState.hubSnapshotCounters <- { discover = 0, reuse = 0, invalidate = 0 };
  }
  local counts = resumeState.hubSnapshotCounters;
  if (kind == "discover") counts.discover++;
  else if (kind == "reuse") counts.reuse++;
  else if (kind == "invalidate") counts.invalidate++;
  if (PROBE_SPAN_TRACE || PROBE_TASK_DISPATCH_TRACE) {
    OpexDecide("AIR0310_HUB_SNAPSHOT", "discover=" + counts.discover
        + " reuse=" + counts.reuse
        + " invalidate=" + counts.invalidate);
  }
}

/* 4. Decouverte des hubs : lignes existantes et aeroports orphelins. */
/* Seule la position distingue un site supplementaire. C'est l'ancre
 * physique qui compte. La course aux creneaux peut retenir plusieurs ancres dans la meme ville. */
function OpexAirExtraSiteKnown(sites, candidate)
{
  if (sites == null || candidate == null || !("anchor" in candidate)) return false;
  foreach (site in sites) {
    if (site != null && ("anchor" in site) && site.anchor == candidate.anchor)
      return true;
  }
  return false;
}

/* Lot O, bit 4096. Preserve the first match, even for a repeated town.
 * Built lazily for one synchronous search. Asynchronous generation keeps its checkpoints. */
function OpexHubTownIndex(towns)
{
  local byTown = {};
  foreach (town in towns) if (!(town.id in byTown)) byTown.rawset(town.id, town);
  return byTown;
}

function OpexAirPlansDiscoverHubs(ctx, combo, airport, plane)
{
  /* Bras hub : un aeroport existant, rentable et non sature (max 8 routes), plus UNE destination. */
  local hubs = [];
  local sites = ctx.sites;
  local lines = ctx.lines;
  local limit = ctx.limit;
  local stationLimitedTowns = ctx.stationLimitedTowns;
  local towns = ctx.towns;
  local targetTownId = ctx.targetTownId;
  local servedDiag = ctx.servedDiag;
  local topSlotTownIds = ctx.topSlotTownIds;
  local hubIndex = ctx.hubIndex;
  local _calcDeltaOps = OpexAirCalcDeltaOps;

  if (lines != null) {
    if (sites.len() < AIR_HUB_NEW_SITE_POOL) {
      local hubProbes = {
        left = AIR_MAX_SITE_PROBES, townsLeft = limit, tested = 0, cheapSkip = 0,
        stationLimitedTowns = stationLimitedTowns
      };
      local tHubSites0 = AIController.GetTick();
      local lHubSites0 = AIController.GetOpsTillSuspend();
      local hubScanEnd = limit;
      for (local i = 0; i < hubScanEnd && sites.len() < AIR_HUB_NEW_SITE_POOL; i++) {
        hubProbes.townsLeft = limit - i;
        if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(towns[i], null, -1, ctx.catalog)) continue;
        local isServed = OpexAirTownServed(towns[i], lines, servedDiag);
        local secondAirportSlot = isServed && (towns[i].id in topSlotTownIds)
            && OpexAirSecondSlotOpen(towns[i]);
        if (isServed && !secondAirportSlot) continue;
        /* Population minimale commune aux differents types d'aeroport. */
        if (towns[i].pop < OPEX_AIRPORT_MIN_TOWN_POP) continue;
        if (combo.kind == "small" && towns[i].pop >= 2500) continue;
        local secondSlotTownId = (targetTownId >= 0 && towns[i].id == targetTownId)
            ? targetTownId : -1;
        local extraSite = OpexAirFindSite(towns[i], airport, hubProbes, secondSlotTownId);
        if (extraSite != null) {
          if (OpexAirExtraSiteKnown(sites, extraSite))
            continue;
          if (secondAirportSlot) extraSite.secondAirportSlot <- true;
          /* Signaler la petite ville seulement si le scan principal ne l'a pas deja retenue. */
          if (towns[i].pop < 600 && ("logAirSiteScan" in ctx) && ctx.logAirSiteScan) {
            local townAlreadyListed = false;
            foreach (prev in sites) {
              if (("town" in prev) && prev.town != null && ("id" in prev.town) && prev.town.id == towns[i].id) {
                townAlreadyListed = true;
                break;
              }
            }
            if (!townAlreadyListed) {
              OpexLogAirSlotProbe("C78_AIRTOWN", "year=" + ctx.airSiteScanYear + " combo=" + airport.type + ":" + plane.id + " town=" + towns[i].id + " rank=" + i + " outcome=site population_filter=1 pop=" + towns[i].pop);
            }
          }
          sites.append(extraSite);
          ctx.perfSitesFound++;
        }
      }
      ctx.perfOpsSites += _calcDeltaOps(tHubSites0, lHubSites0);
      ctx.perfProbesCount += hubProbes.tested;
      if ("cheapSkip" in hubProbes) ctx.perfCheapSkip += hubProbes.cheapSkip;
    }
    local seenStations = {};
    local byTown = null;
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("deadStreak" in line) && line.deadStreak >= 2) continue;
      /* L'ancre d'un hub est la tuile d'aeroport (line.stationA/B). */
      local ends = [
        { anchor = line.stationA, origin = line.originA, stationId = line.stationA },
        { anchor = line.stationB, origin = line.originB, stationId = line.stationB },
      ];
      foreach (end in ends) {
        if (!AIMap.IsValidTile(end.anchor) || !AIAirport.IsAirportTile(end.anchor)) continue;
        local existingType = AIAirport.GetAirportType(end.anchor);
        if (!OpexAirAirportAcceptsPlane(existingType, plane.planeType)) continue;
        /* Resolution non ambigue : `end.stationId` est une tuile, et `IsValidStation(tuile)`
         * peut etre vrai par pure collision d'indices. On resout toujours depuis l'ancre. */
        local station = AIStation.GetStationID(end.anchor);
        if (!AIStation.IsValidStation(station) || (station in seenStations)) continue;

        local routeCount = 0;
        if (hubIndex != null) {
          if (station in hubIndex.routes) routeCount = hubIndex.routes[station];
        } else {
          foreach (other in lines) {
            if (!("mode" in other) || other.mode != "air") continue;
            local otherA = OpexAirLineStationId(other, 0);
            local otherB = OpexAirLineStationId(other, 1);
            if (otherA == station || otherB == station) routeCount++;
          }
        }
        local maxRoutes = OpexAirAirportMaxRoutes(existingType);
        if (routeCount >= maxRoutes) continue;
        local townId = AITile.GetClosestTown(end.origin);
        if (townId < 0) continue;
        if (byTown == null) byTown = OpexHubTownIndex(towns);
        local hubTown = townId in byTown ? byTown[townId] : null;
        if (hubTown == null) {
          hubTown = { id = townId, tile = end.origin, pop = AITown.GetPopulation(townId) };
        }
        seenStations.rawset(station, true);
        hubs.append({ town = hubTown, anchor = end.anchor, stationId = station, routes = routeCount });
        OpexAirNoteHubOrigin(ctx, 0);
      }
    }
    /* Aeroports orphelins : aeroports batis sans ligne active (ex: issu d'un BFAIL conserve). */
    local orphanList = AIStationList(AIStation.STATION_AIRPORT);
    for (local st = orphanList.Begin(); !orphanList.IsEnd(); st = orphanList.Next()) {
      if (st in seenStations) continue;
      local loc = AIStation.GetLocation(st);
      if (!AIMap.IsValidTile(loc) || !AIAirport.IsAirportTile(loc)) continue;
      local existingType = AIAirport.GetAirportType(loc);
      if (!OpexAirAirportAcceptsPlane(existingType, plane.planeType)) continue;
      local townId = AITile.GetClosestTown(loc);
      if (townId < 0) continue;
      if (byTown == null) byTown = OpexHubTownIndex(towns);
      local hubTown = townId in byTown ? byTown[townId] : null;
      if (hubTown == null) {
        hubTown = { id = townId, tile = loc, pop = AITown.GetPopulation(townId) };
      }
      seenStations.rawset(st, true);
      hubs.append({ town = hubTown, anchor = loc, stationId = st, routes = 0 });
      OpexAirNoteHubOrigin(ctx, 1);
    }
  }

  /* La decouverte des hubs et des sites supplementaires peut elle aussi
   * suspendre. Revalider les destinations neuves au dernier moment avant
   * le classement hub-site. */
  if (sites.len() > 0) {
    local liveHubSites = [];
    foreach (site in sites) {
      if (OpexAirSiteStillBuildable(site, airport, plane, false, stationLimitedTowns)) {
        liveHubSites.append(site);
      } else if (PROBE_BOTTLENECK_ENABLED) {
        OpexPoolPipelineRecordReject("air", "site_stale_before_rank", 1);
      }
    }
    sites = liveHubSites;
  }

  if (DECISION_LOG) {
    local siteFields = sites.len() == 0 ? "none" : "";
    foreach (site in sites) {
      if (siteFields != "") siteFields += ",";
      siteFields += site.town.id + ":" + site.town.tile;
    }
    local hubFields = hubs.len() == 0 ? "none" : "";
    foreach (hub in hubs) {
      if (hubFields != "") hubFields += ",";
      hubFields += hub.town.id + ":" + hub.town.tile;
    }
    OpexDecide("AIR_PLAN_SETS", "scan=" + servedDiag.scan + " combo=" + combo.kind
               + " airport_type=" + airport.type + " plane=" + plane.id
               + " sites_count=" + sites.len() + " sites=" + siteFields
               + " hubs_count=" + hubs.len() + " hubs=" + hubFields);
  }

  ctx.sites = sites;
  ctx.hubs = hubs;
}

/* 5. Arm " hub vers site " : evaluation des paires (hub existant, site neuf). */
function OpexAirPlansHubToSite(ctx, combo, airport, plane)
{
  local hubs = ctx.hubs;
  local sites = ctx.sites;
  local catalog = ctx.catalog;
  local paxBand = ctx.paxBand;
  local abandoned = ctx.abandoned;
  local infrastructureMaintenance = ctx.infrastructureMaintenance;
  local maxCapital = ctx.maxCapital;
  local airSiteScanYear = ctx.airSiteScanYear;
  local logAirSiteScan = ctx.logAirSiteScan;
  local projects = ctx.projects;
  local bestPlan = ctx.bestPlan;
  local targetTownId = ctx.targetTownId;
  local lines = ctx.lines;

  local incrementalSlice = ctx.sliced;
  local resumeHub = incrementalSlice && ("hubSiteI" in ctx.resumeState)
      ? ctx.resumeState.hubSiteI : 0;
  local resumeSite = incrementalSlice && ("hubSiteJ" in ctx.resumeState)
      ? ctx.resumeState.hubSiteJ : 0;
  local progressed = false;
  for (local hi = resumeHub; hi < hubs.len(); hi++) {
    local hub = hubs[hi];
    if (hub.hubRouteLimitReached) continue;
    for (local sj = hi == resumeHub ? resumeSite : 0; sj < sites.len(); sj++) {
      if (incrementalSlice) {
        local used = OpexAirCalcDeltaOps(ctx.t0_all, ctx.l0_all);
        if (progressed && ((ctx.opsBudget > 0 && used >= ctx.opsBudget)
            || (ctx.deadlineTick > 0 && AIController.GetTick() >= ctx.deadlineTick))) {
          ctx.resumeState.hubSiteI <- hi;
          ctx.resumeState.hubSiteJ <- sj;
          ctx.bestPlan = bestPlan;
          return false;
        }
        progressed = true;
      }
      local site = sites[sj];
      local hubSiteMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      if ((ctx.hubSnapshotRestored || ctx.skippedHubPairs != null) && OpexAirSkipRestoredHubPair(ctx, airport, "hubsite", hub, null, site, plane)) continue;
      if (targetTownId >= 0
          && hub.town.id != targetTownId && site.town.id != targetTownId) continue;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("air", 1);
      local distance = AIMap.DistanceManhattan(hub.town.tile, site.town.tile);
      if (distance < 20) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_short", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=distance_short P=-1 C=-1");
        continue;
      }
      local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_AIR,
                                                      hub.anchor, site.anchor);
      local flightDistance = OpexFlightDistance(hub.anchor, site.anchor);
      if (!OpexAirPairInBand(catalog, distance, flightDistance, paxBand)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "pax_band", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=pax_band P=-1 C=-1");
        continue;
      }
      if (AIR_MAX_DISTANCE > 0 && flightDistance > AIR_MAX_DISTANCE) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_long", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=distance_long P=-1 C=-1");
        continue;
      }
      if (plane.maxOrderDistance > 0 && flightDistance > plane.maxOrderDistance) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "max_order_distance", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=max_order_distance P=-1 C=-1");
        continue;
      }
      if (abandoned != null) {
        if (OpexAirPairIsAbandoned(abandoned, hub, site)) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "abandoned", 1);
          if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=abandoned P=-1 C=-1");
          continue;
        }
      }
      local hubMonthly = (((hub.town.pop * TOWN_CATCHMENT_SHARE_PCT) / 100) / (hub.routes + 1));
      local newMonthly = (site.town.pop * TOWN_CATCHMENT_SHARE_PCT) / 100;
      local monthlyPax = hubMonthly + newMonthly;
      local opcodePadding = 0;
      if (monthlyPax < 10) monthlyPax = 10;
      local plan = {
        siteA = hub, siteB = site, distance = flightDistance, orderDistance = orderDistance,
        airport = airport, plane = plane, monthlyPax = monthlyPax, planes = 1,
        capital = 0, economics = null,
        reuseA = true, reuseB = false, hubRoutes = hub.routes, arm = "hubsite",
        secondAirportSlotA = false,
        secondAirportSlotB = ("secondAirportSlot" in site) && site.secondAirportSlot,
      };
      local routeChoice = OpexAirCatalogChoice(catalog, plan, ctx.lines);
      local routePlane = routeChoice != null ? routeChoice.plane : null;
      local economics = routeChoice != null ? routeChoice.economics : null;
      local decisionEconomics = (routeChoice != null && ("decisionEconomics" in routeChoice) && routeChoice.decisionEconomics != null)
          ? routeChoice.decisionEconomics : null;
      local portfolioEconomics = (routeChoice != null && ("portfolioEconomics" in routeChoice) && routeChoice.portfolioEconomics != null)
          ? routeChoice.portfolioEconomics : null;
      local admissionEconomics = economics;
      if (EQUIPMENT_ROI_PROBE && routePlane != null && economics != null) {
        OpexProbeAirPreAdmissionRoi(catalog, airport, routePlane, flightDistance, monthlyPax,
            infrastructureMaintenance, maxCapital, 1, opcodePadding, economics, "pre_admission_hubsite");
      }
      if (economics == null || admissionEconomics == null || admissionEconomics.profitAnnual <= 0) {
        if (PROBE_BOTTLENECK_ENABLED) {
          if (economics == null) OpexPoolPipelineRecordReject("air", "economics_unavailable", 1);
          else OpexPoolPipelineRecordReject("air", "profit_nonpositive", 1);
        }
        if (logAirSiteScan) {
          if (economics == null) {
            OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=economics_unavailable P=-1 C=-1");
          } else {
            OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=profit_nonpositive P=" + economics.profitAnnual + " C=" + economics.capital);
          }
        }
        if (hubSiteMark != null) OpexSpanAgg("air.hub_site_pair", hubSiteMark);
        continue;
      }

      plan.orderDistance = orderDistance;
      plan.plane = routePlane;
      plan.planes = economics.planes;
      plan.capital = economics.capital;
      plan.economics = economics;
      if (decisionEconomics != null) plan.decisionEconomics <- decisionEconomics;
      if (portfolioEconomics != null) plan.portfolioEconomics <- portfolioEconomics;
      plan.targetPlanes <- routeChoice.targetPlanes;
      OpexAirReserveJoinedStops(catalog, plan);
      if (admissionEconomics.profitAnnual <= 0) {
        if (hubSiteMark != null) OpexSpanAgg("air.hub_site_pair", hubSiteMark);
        continue;
      }
      if (logAirSiteScan) {
        OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hubsite combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub) + " townB=" + site.town.id + " dist=" + distance + " outcome=admitted P=" + economics.profitAnnual + " C=" + economics.capital);
      }
      bestPlan = OpexAirStoreRoutePlan(projects, plan, routeChoice, bestPlan);
      if (hubSiteMark != null) OpexSpanAgg("air.hub_site_pair", hubSiteMark);
    }
  }
  ctx.bestPlan = bestPlan;
  if (incrementalSlice) {
    ctx.resumeState.hubSiteI <- hubs.len();
    ctx.resumeState.hubSiteJ <- 0;
  }
  return true;
}

/* 6. Arm " hub vers hub " : liaisons directes entre deux aeroports existants. */
function OpexAirPlansHubToHub(ctx, combo, airport, plane)
{
  /* Liaisons Hub-a-Hub directes entre deux aeroports existants (capital = 1 avion seul) */
  local hubs = ctx.hubs;
  local catalog = ctx.catalog;
  local paxBand = ctx.paxBand;
  local abandoned = ctx.abandoned;
  local infrastructureMaintenance = ctx.infrastructureMaintenance;
  local maxCapital = ctx.maxCapital;
  local airSiteScanYear = ctx.airSiteScanYear;
  local logAirSiteScan = ctx.logAirSiteScan;
  local projects = ctx.projects;
  local lines = ctx.lines;
  local hubIndex = ctx.hubIndex;
  local bestPlan = ctx.bestPlan;
  local targetTownId = ctx.targetTownId;

  local incrementalSlice = ctx.sliced;
  local resumeI = incrementalSlice && ("hubHubI" in ctx.resumeState)
      ? ctx.resumeState.hubHubI : 0;
  local resumeJ = incrementalSlice && ("hubHubJ" in ctx.resumeState)
      ? ctx.resumeState.hubHubJ : 1;
  local progressed = false;
  for (local i = resumeI; i < hubs.len(); i++) {
    for (local j = i == resumeI ? resumeJ : i + 1; j < hubs.len(); j++) {
      if (incrementalSlice) {
        local used = OpexAirCalcDeltaOps(ctx.t0_all, ctx.l0_all);
        if (progressed && ((ctx.opsBudget > 0 && used >= ctx.opsBudget)
            || (ctx.deadlineTick > 0 && AIController.GetTick() >= ctx.deadlineTick))) {
          ctx.resumeState.hubHubI <- i;
          ctx.resumeState.hubHubJ <- j;
          ctx.bestPlan = bestPlan;
          return false;
        }
        progressed = true;
      }
      local hub1 = hubs[i];
      local hub2 = hubs[j];
      if ((hub1.hubRouteLimitReached || hub2.hubRouteLimitReached)) continue;
      local hubHubMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      if ((ctx.hubSnapshotRestored || ctx.skippedHubPairs != null) && OpexAirSkipRestoredHubPair(ctx, airport, "hubhub", hub1, hub2, null, plane)) continue;
      if (targetTownId >= 0
          && hub1.town.id != targetTownId && hub2.town.id != targetTownId) continue;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("air", 1);
      local st1 = hub1.stationId;
      local st2 = hub2.stationId;
      local alreadyConnected = false;
      if (hubIndex != null) {
        alreadyConnected = (st1 + "|" + st2) in hubIndex.pairs;
      } else
      foreach (line in lines) {
        if (!("mode" in line) || line.mode != "air") continue;
        /* air_hub_fix : c'est CETTE comparaison qui etait morte -- un StationID (st1/st2, issus
         * de la decouverte de hub) contre une tuile d'aeroport (line.stationA/B). */
        local oA = OpexAirLineStationId(line, 0);
        local oB = OpexAirLineStationId(line, 1);
        if (!AIStation.IsValidStation(oA) || !AIStation.IsValidStation(oB)) continue;
        if ((oA == st1 && oB == st2) || (oA == st2 && oB == st1)) {
          alreadyConnected = true; break;
        }
      }
      if (alreadyConnected) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "already_connected", 1);
        if (logAirSiteScan) {
          local hubPairDistance = AIMap.DistanceManhattan(hub1.town.tile, hub2.town.tile);
          OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + hubPairDistance + " outcome=already_connected P=-1 C=-1");
        }
        continue;
      }
      local distance = AIMap.DistanceManhattan(hub1.town.tile, hub2.town.tile);
      if (distance < 20) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_short", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=distance_short P=-1 C=-1");
        continue;
      }
      local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_AIR, hub1.anchor, hub2.anchor);
      local flightDistance = OpexFlightDistance(hub1.anchor, hub2.anchor);
      if (!OpexAirPairInBand(catalog, distance, flightDistance, paxBand)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "pax_band", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=pax_band P=-1 C=-1");
        continue;
      }
      if (AIR_MAX_DISTANCE > 0 && flightDistance > AIR_MAX_DISTANCE) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "distance_long", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=distance_long P=-1 C=-1");
        continue;
      }
      if (plane.maxOrderDistance > 0 && flightDistance > plane.maxOrderDistance) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "max_order_distance", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=max_order_distance P=-1 C=-1");
        continue;
      }
      if (OpexAirPairIsAbandoned(abandoned, hub1, hub2)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("air", "abandoned", 1);
        if (logAirSiteScan) OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=abandoned P=-1 C=-1");
        continue;
      }
      local monthly1 = (((hub1.town.pop * TOWN_CATCHMENT_SHARE_PCT) / 100) / (hub1.routes + 1));
      local monthly2 = ((hub2.town.pop * TOWN_CATCHMENT_SHARE_PCT) / 100) / (hub2.routes + 1);
      local monthlyPax = monthly1 + monthly2;
      local opcodePadding = 0;
      if (monthlyPax < 10) monthlyPax = 10;
      local plan = {
        siteA = hub1, siteB = hub2, distance = flightDistance, orderDistance = orderDistance,
        airport = airport, plane = plane, monthlyPax = monthlyPax, planes = 1,
        capital = 0, economics = null,
        reuseA = true, reuseB = true, hubRoutes = hub1.routes + hub2.routes,
        arm = "hubhub",
      };
      local routeChoice = OpexAirCatalogChoice(catalog, plan, lines);
      local routePlane = routeChoice != null ? routeChoice.plane : null;
      local economics = routeChoice != null ? routeChoice.economics : null;
      local decisionEconomics = (routeChoice != null && ("decisionEconomics" in routeChoice) && routeChoice.decisionEconomics != null)
          ? routeChoice.decisionEconomics : null;
      local portfolioEconomics = (routeChoice != null && ("portfolioEconomics" in routeChoice) && routeChoice.portfolioEconomics != null)
          ? routeChoice.portfolioEconomics : null;
      if (EQUIPMENT_ROI_PROBE && routePlane != null && economics != null) {
        OpexProbeAirPreAdmissionRoi(catalog, airport, routePlane, flightDistance, monthlyPax,
            infrastructureMaintenance, maxCapital, 0, opcodePadding, economics, "pre_admission_hubhub");
      }
      local admissionEconomics = economics;
      if (economics == null || admissionEconomics == null || admissionEconomics.profitAnnual <= 0) {
        if (PROBE_BOTTLENECK_ENABLED) {
          if (economics == null) OpexPoolPipelineRecordReject("air", "economics_unavailable", 1);
          else OpexPoolPipelineRecordReject("air", "profit_nonpositive", 1);
        }
        if (logAirSiteScan) {
          if (economics == null) {
            OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=economics_unavailable P=-1 C=-1");
          } else {
            OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=profit_nonpositive P=" + economics.profitAnnual + " C=" + economics.capital);
          }
        }
        if (hubHubMark != null) OpexSpanAgg("air.hub_hub_pair", hubHubMark);
        continue;
      }
      if (decisionEconomics != null && decisionEconomics.profitAnnual <= 0) {
        if (hubHubMark != null) OpexSpanAgg("air.hub_hub_pair", hubHubMark);
        continue;
      }

      plan.orderDistance = orderDistance;
      plan.plane = routePlane;
      plan.planes = economics.planes;
      plan.capital = economics.capital;
      plan.economics = economics;
      if (decisionEconomics != null) plan.decisionEconomics <- decisionEconomics;
      if (portfolioEconomics != null) plan.portfolioEconomics <- portfolioEconomics;
      plan.targetPlanes <- routeChoice.targetPlanes;
      OpexAirReserveJoinedStops(catalog, plan);
      if (hubHubMark != null && admissionEconomics.profitAnnual <= 0) OpexSpanAgg("air.hub_hub_pair", hubHubMark);
      if (admissionEconomics.profitAnnual <= 0) continue;
      if (logAirSiteScan) {
        OpexLogAirSlotProbe("C78_AIRPAIR", "year=" + airSiteScanYear + " arm=hub combo=" + airport.type + ":" + plane.id + " townA=" + OpexAirHubTownId(hub1) + " townB=" + OpexAirHubTownId(hub2) + " dist=" + distance + " outcome=admitted P=" + economics.profitAnnual + " C=" + economics.capital);
      }
      bestPlan = OpexAirStoreRoutePlan(projects, plan, routeChoice, bestPlan);
      if (hubHubMark != null) OpexSpanAgg("air.hub_hub_pair", hubHubMark);
    }
  }
  ctx.bestPlan = bestPlan;
  if (incrementalSlice) {
    ctx.resumeState.hubHubI <- hubs.len();
    ctx.resumeState.hubHubJ <- 0;
  }
  return true;
}

/* 7. Finalisation : enregistrement des perf, sondes et nettoyage de la reprise. */
function OpexAirPlansFinalize(ctx)
{
  /* Mutating evaluation is restricted to ON and to the completed scan.
   * Shadow reports only the selected references and arithmetic shortlist. */
  local servedDiag = ctx.servedDiag;
  local t0_all = ctx.t0_all;
  local l0_all = ctx.l0_all;
  local sliced = ctx.sliced;
  local resumeState = ctx.resumeState;
  local bestPlan = ctx.bestPlan;
  local perfOpsSites = ctx.perfOpsSites;
  local perfOpsEval = ctx.perfOpsEval;
  local perfProbesCount = ctx.perfProbesCount;
  local perfCheapSkip = ctx.perfCheapSkip;
  local perfSitesFound = ctx.perfSitesFound;
  local combos = ctx.combos;
  local projects = ctx.projects;
  local _calcDeltaOps = OpexAirCalcDeltaOps;

  if (DECISION_LOG) {
    OpexDecide("AIR_SERVED_SUMMARY", "scan=" + servedDiag.scan
               + " null_calls=" + servedDiag.nullCalls + " empty_calls=" + servedDiag.emptyCalls
               + " nonempty_calls=" + servedDiag.nonemptyCalls + " true_calls=" + servedDiag.trueCalls
               + " false_calls=" + servedDiag.falseCalls
               + " false_towns_logged=" + servedDiag.loggedFalseCount);
  }
  local totalOps = _calcDeltaOps(t0_all, l0_all);
  local elapsedTicks = AIController.GetTick() - t0_all;
  if (sliced) {
    totalOps += resumeState.totalOps;
    elapsedTicks = AIController.GetTick() - resumeState.startTick;
    resumeState.totalOps = totalOps;
    resumeState.bestPlan = bestPlan;
    resumeState.done = true;
    resumeState.sites = null;
    resumeState.towns = null;
    resumeState.combos = null;
    if (OPEX_AIR_LAZY_SITES_ENABLED && ("sitePreparationMemo" in resumeState)) delete resumeState.sitePreparationMemo;
  }
  /* Conversion historique du journal : 74 est DAY_TICKS (ticks de jeu), alors que
   * GetTick compte des tours IA. Ce champ days n'est donc pas une duree calendaire fiable
   * pour le calendrier du jeu. Aucune decision ne lit cette estimation. */
  local elapsedDays = elapsedTicks / 74;
  if (DECISION_LOG) {
    local scanNum = (servedDiag != null && ("scan" in servedDiag)) ? servedDiag.scan : 0;
    OpexDecide("AIR_PLAN_PERF", "scan=" + scanNum + " total_ops=" + totalOps
               + " ops_sites=" + perfOpsSites + " ops_eval=" + perfOpsEval
               + " ticks=" + elapsedTicks + " days=" + elapsedDays
               + " probes=" + perfProbesCount + " cheap_skip=" + perfCheapSkip
               + " sites=" + perfSitesFound
               + " combos=" + combos.len()
               + " plans=" + (projects != null ? projects.len() : (bestPlan != null ? 1 : 0))
               + " site_search_ops=" + AIR_SITE_SEARCH_OPS
               + " site_search_calls=" + AIR_SITE_SEARCH_CALLS);
  }
  /* totalOps et resumeState sont deja comptes. Le texte et le panneau AP|
   * ne decident rien ; probes=2 (bit 2) les conserve pour le harnais. */
  if (OpexProbeText()) {
  OpexDiagLog("AIR_PLAN_PERF: total_ops=" + totalOps + " ops_sites=" + perfOpsSites
             + " ops_eval=" + perfOpsEval + " ticks=" + elapsedTicks + " days=" + elapsedDays
             + " probes=" + perfProbesCount + " cheap_skip=" + perfCheapSkip
             + " sites=" + perfSitesFound
             + " air_plan_calls=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.calls : 0)
             + " air_plan_demand_ops=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.demandOps : 0)
             + " air_plan_demand_ticks=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.demandTicks : 0)
             + " air_plan_static_ops=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.staticOps : 0)
             + " air_plan_static_ticks=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.staticTicks : 0)
             + " air_plan_scan_ops=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.scanOps : 0)
             + " air_plan_scan_ticks=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.scanTicks : 0)
             + " air_plan_engine_evals=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.engineEvals : 0)
             + " air_plan_winner_ops=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.winnerOps : 0)
             + " air_plan_winner_ticks=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.winnerTicks : 0)
             + " air_plan_no_winner=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.noWinner : 0)
             + " air_plan_endpoint_hits=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.endpointHits : 0)
             + " air_plan_endpoint_misses=" + (OPEX_AIR_PLAN_PERF_STATS != null ? OPEX_AIR_PLAN_PERF_STATS.endpointMisses : 0)
             + " site_search_ops=" + AIR_SITE_SEARCH_OPS
             + " site_search_calls=" + AIR_SITE_SEARCH_CALLS);
  }
  if (DEBUG_SIGNS) {
    OpexSign(AIMap.GetTileIndex(1, 2), "AP|T=" + totalOps + "|S=" + perfOpsSites + "|E=" + perfOpsEval + "|TK=" + elapsedTicks);
  }
  if (PROBE_BOTTLENECK_ENABLED) {
    local actualPlans = (projects != null) ? projects.len() : (bestPlan != null ? 1 : 0);
    OpexPoolPipelineRecordProduced("air", actualPlans, actualPlans);
  }

  return bestPlan;
}

/* Index du prochain combo kind=small apres comboIndex, ou -1. Aucun appel d'API. */
function OpexAirNextSmallCombo(combos, comboIndex)
{
  local nextSmall = comboIndex + 1;
  while (nextSmall < combos.len()) {
    local candidate = combos[nextSmall];
    if (("kind" in candidate) && candidate.kind == "small") return nextSmall;
    nextSmall++;
  }
  return -1;
}

/* La preparation est une sous-etape reutilisable sur le
 * meme contexte d'invocation. Un echec de Prepare signifie deja termine
 * (done/no combo), jamais un yield de tranche. Les sondes restent entourees
 * exactement comme dans le driver initial. */
function OpexAirPlansStepPrepare(ctx)
{
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_prepare", "-");
  local spPrepare = PROBE_SPAN_TRACE ? OpexSpanBegin("air.prepare") : null;
  local prepared = OpexAirPlansPrepare(ctx);
  if (spPrepare != null) OpexSpanEnd(spPrepare);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_prepare", "-",
      "combos=" + (ctx.combos != null ? ctx.combos.len() : 0) + " towns=" + (ctx.towns != null ? ctx.towns.len() : 0)
      + " target=" + ctx.targetTownId);
  return prepared;
}

/* La tranche Sites a le meme point de suspension unique que
 * FindSites (scanIndex/rankIndex et course aux creneaux). L'appelant conserve son bestPlan
 * quand la sous-etape renvoie false. */
function OpexAirPlansStepFindSites(ctx, comboIndex, combo, airport, plane, resumingCombo)
{
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_find_sites", "-");
  local spSites = PROBE_SPAN_TRACE ? OpexSpanBegin("air.sites") : null;
  local sitesOk = OPEX_AIR_LAZY_SITES_ENABLED && OpexAirLazyEnabled(ctx)
      ? OpexAirLazyFindSites(ctx, comboIndex, combo, airport, plane)
      : OpexAirPlansFindSites(ctx, comboIndex, combo, airport, plane, resumingCombo);
  if (spSites != null) OpexSpanEnd(spSites);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_find_sites", "-",
      "combo=" + comboIndex + " sites=" + ctx.sites.len() + " probes=" + ctx.perfProbesCount);
  return sitesOk;
}

/* NewPairs reutilise le meme contexte et les memes curseurs a/b.
 * Aucun point de yield ni reevaluation supplementaire d'une paire. */
function OpexAirPlansStepNewPairs(ctx, comboIndex, combo, airport, plane, minDist, resumingCombo)
{
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_new_pairs", "-");
  local spPairs = PROBE_SPAN_TRACE ? OpexSpanBegin("air.new_pairs") : null;
  local pairsOk = OPEX_AIR_LAZY_SITES_ENABLED && OpexAirLazyEnabled(ctx)
      ? OpexAirLazyEvalPairs(ctx, comboIndex, combo, airport, plane, minDist)
      : OpexAirPlansNewPairs(ctx, comboIndex, combo, airport, plane, minDist, resumingCombo);
  if (spPairs != null) OpexSpanEnd(spPairs);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_new_pairs", "-",
      "combo=" + comboIndex + " plans=" + (ctx.projects != null ? ctx.projects.len() : -1));
  return pairsOk;
}

/* Terminer une seule combinaison et preciser laquelle suivre.
 * -1 signifie break ; aucun point de yield ni nouvelle transaction. */
function OpexAirPlansCompleteCombo(ctx, comboIndex, combo)
{
    if (ctx.hubs.len() > 0) {
      OpexSign(AIMap.GetTileIndex(1, 6), "AU|" + ctx.hubs.len() + "|"
               + (ctx.bestPlan != null && ctx.bestPlan.reuseA ? 1 : 0));
    }
    OpexSign(AIMap.GetTileIndex(1, 4), "AE|S=" + ctx.sites.len() + "|B=" + (ctx.bestPlan != null ? ctx.bestPlan.economics.profitAnnual : "NO"));
    if (ctx.sliced) {
      if (OPEX_AIR_LAZY_SITES_ENABLED && ("deferredSiteScan" in ctx.resumeState)) delete ctx.resumeState.deferredSiteScan;
      ctx.resumeState.combo = comboIndex + 1;
      ctx.resumeState.a = 0;
      ctx.resumeState.b = 1;
      ctx.resumeState.sites = null;
      ctx.resumeState.scanIndex = 0;
      ctx.resumeState.scanSites = [];
      ctx.resumeState.scanProbes = null;
      ctx.resumeState.rankIndex = 0;
      ctx.resumeState.rankSites = [];
      {
        ctx.resumeState.hubPhase <- 0;
        ctx.resumeState.hubSiteI <- 0;
        ctx.resumeState.hubSiteJ <- 0;
        ctx.resumeState.hubHubI <- 0;
        ctx.resumeState.hubHubJ <- 1;
      }
      {
        if ("savedHubSnapshot" in ctx.resumeState) delete ctx.resumeState.savedHubSnapshot;
        if ("skippedHubPairs" in ctx.resumeState) delete ctx.resumeState.skippedHubPairs;
      }
      ctx.resumeState.bestPlan = ctx.bestPlan;
      ctx.resumeState.stationLimitedTowns = ctx.stationLimitedTowns;
      ctx.resumeState.perfOpsSites = ctx.perfOpsSites;
      ctx.resumeState.perfOpsEval = ctx.perfOpsEval;
      ctx.resumeState.perfProbesCount = ctx.perfProbesCount;
      ctx.resumeState.perfCheapSkip = ctx.perfCheapSkip;
      ctx.resumeState.perfSitesFound = ctx.perfSitesFound;
    }
    /* Un grand aeroport arrete la boucle. Avec le seuil de population, les petits qui suivent
     * sont quand meme parcourus ; les grands suivants restent sautes. A 0, le
     * booleen provoque le meme break, sans helper ni appel d'API. */
    local bestPlan = ctx.bestPlan;
    if (bestPlan != null && bestPlan.airport.allowBig) {

      if (!(("kind" in combo) && combo.kind == "small")) {
        local nextSmall = OpexAirNextSmallCombo(ctx.combos, comboIndex);
        if (nextSmall < 0) return -1;
        if (ctx.sliced) ctx.resumeState.combo = nextSmall;
        return nextSmall;
      }
    }
    return comboIndex + 1;
}

/* Parcourir et reprendre la copie des hubs dans une seule phase interne.
 * Le span de decouverte reste conditionne a !reuseHubs ; aucun nouveau yield. */
function OpexAirPlansHubDiscoveryPhase(ctx, comboIndex, combo, airport, plane)
{
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_hubs", "-");
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_hub_discover", "-");
    local reuseHubs = false;
    if (ctx.sliced) {
      local hubSnapAction = OpexAirPrepareHubSnapshot(ctx, comboIndex, airport, plane);
      OpexAirCountHubSnapshot(ctx, hubSnapAction);
      reuseHubs = hubSnapAction == "reuse";
    }
    if (!reuseHubs) {
      ctx.orphanHubFlags <- [];
      local spDisc = PROBE_SPAN_TRACE ? OpexSpanBegin("air.hub_discover") : null;
      OpexAirPlansDiscoverHubs(ctx, combo, airport, plane);
      if (spDisc != null) OpexSpanEnd(spDisc);
      if (ctx.sliced) OpexAirStoreHubSnapshot(ctx, comboIndex);
    }
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_hub_discover", "-",
        "hubs=" + ctx.hubs.len() + " sites=" + ctx.sites.len());
    OpexAirValidateHubsAtUsage(ctx);
}

/* La sous-etape hub->site conserve le point de reprise hubPhase et
 * retourne false sur exactement le meme yield qu'avant. */
function OpexAirPlansHubToSitePhase(ctx, combo, airport, plane)
{
  if (!ctx.sliced || !("hubPhase" in ctx.resumeState) || ctx.resumeState.hubPhase < 1) {
    if (!OpexAirPlansHubToSite(ctx, combo, airport, plane)) return false;
    if (ctx.sliced) ctx.resumeState.hubPhase <- 1;
  }
  return true;
}
/* `abandoned` : table des paires dont une construction a deja echoue (cle
 * canonique OpexAirPairKey). Aucun filtre distinct de site exact/type n'est implemente.
 * null = filtre desactive.
 * Le filtre est place APRES les tests de distance et AVANT OpexAirEconomics : les paires
 * ecartees pour distance ne paient pas la concatenation, et celles qui restent evitent le
 * calcul cher. */
function OpexAirPlans(catalog, lines = null, maxCapital = 0, projects = null, abandoned = null,
                      paxBand = PAX_BAND_ALL, targetTownId = -1,
                      resumeState = null, opsBudget = 0, deadlineTick = 0)
{
  local t0_all = AIController.GetTick();
  local l0_all = AIController.GetOpsTillSuspend();
  local _calcDeltaOps = OpexAirCalcDeltaOps;
  local ctx = {
    catalog = catalog,
    lines = lines,
    maxCapital = maxCapital,
    projects = projects,
    abandoned = abandoned,
    paxBand = paxBand,
    targetTownId = targetTownId,
    resumeState = resumeState,
    opsBudget = opsBudget,
    deadlineTick = deadlineTick,
    t0_all = t0_all,
    l0_all = l0_all,
    sliced = resumeState != null,
    combos = null,
    servedDiag = null,
    hubIndex = null,
    topSlotTownIds = null,
    towns = null,
    limit = 0,
    airSiteScanYear = -1,
    logAirSiteScan = false,
    stationLimitedTowns = null,
    bestPlan = null,
    infrastructureMaintenance = false,
    comboStart = 0,
    perfOpsSites = 0,
    perfOpsEval = 0,
    perfProbesCount = 0,
    perfCheapSkip = 0,
    perfSitesFound = 0,
    sites = [],
    hubs = [],
    hubSnapshotRestored = false,
    skippedHubPairs = null,
  };

  local spPlans = PROBE_SPAN_TRACE ? OpexSpanBegin("air.plans") : null;
  local prepared = OpexAirPlansStepPrepare(ctx);
  if (!prepared) {
    if (spPlans != null) OpexSpanEnd(spPlans);
    return ctx.bestPlan;
  }

  for (local comboIndex = ctx.comboStart; comboIndex < ctx.combos.len(); comboIndex++) {
    local combo = ctx.combos[comboIndex];
    local airport = combo.airport;
    local plane = combo.plane;
    local minDist = (plane.speed >= 400) ? 32 : 30;
    local resumingCombo = ctx.sliced && ctx.resumeState.combo == comboIndex && ctx.resumeState.sites != null;

    local sitesOk = OpexAirPlansStepFindSites(ctx, comboIndex, combo, airport, plane, resumingCombo);
    if (!sitesOk) {
      if (spPlans != null) OpexSpanEnd(spPlans);
      return ctx.bestPlan;
    }

    local pairsOk = OpexAirPlansStepNewPairs(ctx, comboIndex, combo, airport, plane,
        minDist, resumingCombo);
    if (!pairsOk) {
      if (spPlans != null) OpexSpanEnd(spPlans);
      return ctx.bestPlan;
    }

    OpexAirPlansHubDiscoveryPhase(ctx, comboIndex, combo, airport, plane);

    local plansBeforeHubRoutes = (ctx.projects != null) ? ctx.projects.len() : 0;
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_hub_to_site", "-");
    local tHubEval0 = AIController.GetTick();
    local lHubEval0 = AIController.GetOpsTillSuspend();
    local spHubSite = PROBE_SPAN_TRACE ? OpexSpanBegin("air.hub_site") : null;
    if (!OpexAirPlansHubToSitePhase(ctx, combo, airport, plane)) {
      if (spHubSite != null) OpexSpanEnd(spHubSite);
      if (spPlans != null) OpexSpanEnd(spPlans);
      return ctx.bestPlan;
    }
    if (spHubSite != null) OpexSpanEnd(spHubSite);
    local plansBeforeHubPairs = (ctx.projects != null) ? ctx.projects.len() : 0;
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_hub_to_site", "-",
        "hubs=" + ctx.hubs.len() + " sites=" + ctx.sites.len() + " admitted=" + (plansBeforeHubPairs - plansBeforeHubRoutes));
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_hub_to_hub", "-");
    local spHubHub = PROBE_SPAN_TRACE ? OpexSpanBegin("air.hub_hub") : null;
    local hubsOk = OpexAirPlansHubToHub(ctx, combo, airport, plane);
    if (spHubHub != null) OpexSpanEnd(spHubHub);
    if (!hubsOk) {
      if (spPlans != null) OpexSpanEnd(spPlans);
      return ctx.bestPlan;
    }
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_hub_to_hub", "-",
        "hubs=" + ctx.hubs.len() + " admitted=" + (((ctx.projects != null) ? ctx.projects.len() : 0) - plansBeforeHubPairs));
    ctx.perfOpsEval += _calcDeltaOps(tHubEval0, lHubEval0);
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_hubs", "-", "hubs=" + ctx.hubs.len());

    local nextCombo = OpexAirPlansCompleteCombo(ctx, comboIndex, combo);
    if (nextCombo < 0) break;
    comboIndex = nextCombo - 1;
  }

  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_finalize", "-");
  local spFinal = PROBE_SPAN_TRACE ? OpexSpanBegin("air.finalize") : null;
  local finalPlan = OpexAirPlansFinalize(ctx);
  if (spFinal != null) OpexSpanEnd(spFinal);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_finalize", "-");
  if (spPlans != null) OpexSpanEnd(spPlans);
  return finalPlan;
}

