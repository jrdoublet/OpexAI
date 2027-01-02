// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Yield during long candidate scans so the scheduler can run other tasks.
 * Checkpoints retain VM locals; no captured closures. Never saved. */

function OpexAsyncFreightCandidates(catalog, lines, out, stats, abandonedPairs = null, profile = null, cruiseCache = null, freightCargo = null, targetKind = null, targetId = -1)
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
          if (pairKey in abandonedPairs) continue;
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
          if (townMonthly <= 0) {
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

function OpexAsyncRoadFreightCandidates(catalog, lines, out, stats, abandonedPairs = null, profile = null, freightCargo = null, targetKind = null, targetId = -1)
{
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "before_first_yield", -1);
  local preparationMark = profile != null ? OpexOpsMeasureBegin() : null;
  local industries = catalog.industries;
  local towns = catalog.towns;
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:OpexRoadFreightServedIndex", ASYNC_REGEN_WHERE_LOG.idx);
  local servedIndex = OpexRoadFreightServedIndex(lines);
  local servedIndustry = [];
  for (local i = 0; i < industries.len(); i++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:industry_service", i);
    servedIndustry.append(servedIndex != null
        ? (industries[i].tile in servedIndex) : OpexOriginServed(lines, industries[i].tile, true));
  }
  local servedTown = [];
  for (local i = 0; i < towns.len(); i++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:town_service", i);
    servedTown.append(servedIndex != null
        ? (towns[i].tile in servedIndex) : OpexOriginServed(lines, towns[i].tile, true));
  }

  /* L'acceptation d'une ville ne depend que du couple (ville, cargo) : la calculer une fois par
   * couple, et non par paire industrie-ville, evite de repayer AITile.GetCargoAcceptance pour
   * chaque producteur du meme cargo. Cle chaine plutot que table imbriquee : une seule table. */
  local acceptanceCache = {};
  local diversityCargos = (ROAD_FREIGHT_DIVERSITY && freightCargo != null &&
      CANDIDATE_SLICES_MODE <= 0) ? OpexRoadDiverseFreightSet(catalog, freightCargo) : null;
  /* Rayon d'une aire de chargement : c'est bien l'empreinte de la gare qu'on projette de poser,
   * pas un rayon arbitraire autour du centre administratif. Lu une fois, il ne change jamais. */
  local truckCoverage = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
  if (profile != null) profile.freightPreparationOps += OpexOpsMeasureEnd(preparationMark);

  foreach (cargo, sources in catalog.producers) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:cargo", cargo);
    if (freightCargo != null && cargo != freightCargo &&
        (diversityCargos == null || !(cargo in diversityCargos))) continue;
    if (!(cargo in catalog.roadEngineByCargo)) { stats.noEngine++; continue; }
    /* Les passagers sont traites par la famille 1 : les inclure ici apparierait une industrie a
     * une ville pour un cargo qu'aucune industrie ne produit utilement en volume. */
    if (cargo == catalog.paxCargo) continue;
    local servedIndustryCargo = servedIndustry;
    local servedTownCargo = servedTown;
    local sinks = (cargo in catalog.acceptors) ? catalog.acceptors[cargo] : [];
    /* La liste est locale au cargo et a cette generation. Les appels API anticipes sont
     * purs ; ils ne changent ni l'industrie, ni le filtre de distance, ni l'ordre des candidats. */
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:OpexRoadFreightAcceptedTowns", ASYNC_REGEN_WHERE_LOG.idx);
    local townTargets = OpexRoadFreightAcceptedTowns(towns, servedTownCargo, cargo, truckCoverage);
    if (townTargets != null) stats.townAcceptancePrefiltered += towns.len() - townTargets.len();

    foreach (si in sources) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:source", si);
      if (servedIndustryCargo[si]) {
        /* Le code livre saute toute la source. Sous sonde, enumerer seulement les paires
         * qu'il aurait sautees permet de compter ce filtre sans changer son continue. */
        if (PROBE_ROAD_ORIGIN_RELAX) {
          local source = industries[si];
          foreach (di in sinks) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:rejected_industry", di);
            if (di != si) OpexObserveRoadOriginRelax("freight", lines, source.tile,
                industries[di].tile, true, servedIndustryCargo[di]);
          }
          for (local ti = 0; ti < towns.len(); ti++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:rejected_town", ti);
            OpexObserveRoadOriginRelax("freight", lines, source.tile, towns[ti].tile,
                true, servedTownCargo[ti]);
          }
        }
        continue;
      }
      local source = industries[si];
      if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, source.tile)) continue;
      local monthly = AIIndustry.GetLastMonthProduction(source.id, cargo);
      if (ASYNC_SUBTRACT_RIVAL_CARGO && !OpexOriginServed(lines, source.tile, true))
        monthly = OpexEstimRivalAvailableMonthly(monthly,
            AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
      if (monthly <= 0) { stats.noMonthly++; continue; }

      local industryMark = profile != null ? OpexOpsMeasureBegin() : null;
      for (local k = 0; k < sinks.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:industry_pair", k);
        local di = sinks[k];
        if (di == si) continue;
        if (targetKind == "town") continue;
        if (targetKind == "industry" && targetId >= 0
            && source.id != targetId && industries[di].id != targetId) continue;
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
        if (PROBE_ROAD_ORIGIN_RELAX) OpexObserveRoadOriginRelax("freight", lines,
            source.tile, industries[di].tile, false, servedIndustryCargo[di]);
        if (servedIndustryCargo[di]) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("road", "origin_served", 1);
          continue;
        }
        local distance = AIMap.DistanceManhattan(source.tile, industries[di].tile);
        if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
        if (abandonedPairs != null) {
          local pairKey = "freight|" + cargo + "|" + source.id + "|" + industries[di].id;
          if (pairKey in abandonedPairs) continue;
        }
        stats.pairsInBand++;
        local isTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:pair_candidate", ASYNC_REGEN_WHERE_LOG.idx);
        local candidate = OpexMakeRoadCandidate(catalog, "freight", cargo, source.tile,
                                                industries[di].tile, -1, -1, distance, monthly,
                                                stats, isTransformer);
        if (candidate != null) out.append(candidate);
      }
      if (profile != null) profile.freightIndustryOps += OpexOpsMeasureEnd(industryMark);

      /* Le profilage des villes pose des marques autour des deux appels chers. Ne jamais les imbriquer
       * dans la mesure globale town, qui peut traverser un suspend. */
      local townMark = (profile != null && !PROFILE_ROAD_FREIGHT_TOWN)
          ? OpexOpsMeasureBegin() : null;
      /* L'index des villes acceptant ce cargo saute les villes deja servies avant la boucle. Les enumerer ici sous
       * sonde conserve exactement cet index et rend ce second site de rejet visible. */
      if (PROBE_ROAD_ORIGIN_RELAX && townTargets != null) {
        for (local ti = 0; ti < towns.len(); ti++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:town_probe", ti);
          OpexObserveRoadOriginRelax("freight", lines, source.tile, towns[ti].tile,
              false, servedTownCargo[ti]);
        }
      }
      local townPool = (townTargets != null) ? townTargets : towns;
      for (local k = 0; k < townPool.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:town_pair", k);
        local ti = k;
        local t = (townTargets != null) ? townTargets[ti] : ti;
        if (targetKind == "industry" && targetId >= 0 && source.id != targetId) continue;
        if (targetKind == "town" && targetId >= 0 && towns[t].id != targetId) continue;
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
        if (profile != null && PROFILE_ROAD_FREIGHT_TOWN) profile.freightTownScanned++;
        if (PROBE_ROAD_ORIGIN_RELAX && townTargets == null) OpexObserveRoadOriginRelax("freight",
            lines, source.tile, towns[t].tile, false, servedTownCargo[t]);
        if (townTargets == null && servedTownCargo[t]) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("road", "origin_served", 1);
          continue;
        }
        local distance = AIMap.DistanceManhattan(source.tile, towns[t].tile);
        if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
        if (abandonedPairs != null) {
          /* Former la cle avec "t" + towns[t].id, comme dans OpexAbandonedPairKey. */
          local pairKey = "freight|" + cargo + "|" + source.id + "|t" + towns[t].id;
          if (pairKey in abandonedPairs) continue;
        }
        local acceptance;
        if (townTargets != null) {
          /* L'index a deja verifie acceptance >= 8. Ne pas reecrire townRejected : son compteur
           * historique de paires filtrees n'est pertinent que sur le chemin exhaustif OFF. */
          acceptance = ROAD_ACCEPTANCE_FULL_UNIT;
        } else {
          local key = t + "|" + cargo;
          if (key in acceptanceCache) {
            acceptance = acceptanceCache[key];
            if (profile != null && PROFILE_ROAD_FREIGHT_TOWN) profile.freightTownAcceptanceHits++;
          } else {
            local acceptanceMark = (profile != null && PROFILE_ROAD_FREIGHT_TOWN)
                ? OpexOpsMeasureBegin() : null;
            acceptance = AITile.GetCargoAcceptance(towns[t].tile, cargo, 1, 1, truckCoverage);
            acceptanceCache.rawset(key, acceptance);
            if (acceptanceMark != null) {
              profile.freightTownAcceptanceOps += OpexOpsMeasureEnd(acceptanceMark);
              profile.freightTownAcceptanceMisses++;
            }
          }
        }
        if (acceptance < ROAD_ACCEPTANCE_FULL_UNIT) { stats.townRejected++; continue; }
        stats.pairsInBand++;
        if (PROBE_TOWN_RATING_EXPOSURE) {
          OpexObserveTownRatingExposure("road", "candidate_gen", towns[t].id);
        }
        local candidateMark = (profile != null && PROFILE_ROAD_FREIGHT_TOWN)
            ? OpexOpsMeasureBegin() : null;
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "road_freight:pair_candidate", ASYNC_REGEN_WHERE_LOG.idx);
        local candidate = OpexMakeRoadCandidate(catalog, "freight", cargo, source.tile,
                                                towns[t].tile, -1, towns[t].id, distance, monthly,
                                                stats);
        if (candidateMark != null) {
          profile.freightTownCandidateOps += OpexOpsMeasureEnd(candidateMark);
          profile.freightTownAcceptedPairs++;
        }
        if (candidate != null) out.append(candidate);
      }
      if (townMark != null) profile.freightTownOps += OpexOpsMeasureEnd(townMark);

    }
  }
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRoadFreightCandidates", "after_last_yield", ASYNC_REGEN_WHERE_LOG.idx);
}

function OpexAsyncWaterPlans(catalog, lines = null, projects = null, profile = null, siteCatalog = null)
{
  if (catalog.ships.len() == 0 || catalog.paxCargo < 0) {
    if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_engine", 1);
    return;
  }
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_town_sort", "-");
  local towns = OpexWaterSortedTowns(catalog.towns);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_town_sort", "-");
  if (profile != null) profile.town_sort_ops = OpexOpsMeasureEnd(mark);
  local limit = towns.len() < WATER_TOWN_POOL ? towns.len() : WATER_TOWN_POOL;
  local sites = [];
  local probes = { left = WATER_MAX_SITE_PROBES, townsLeft = limit };
  mark = profile != null ? OpexOpsMeasureBegin() : null;
  local waterTownsScanned = 0;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_site_scan", "-");
  for (local i = 0; i < limit; i++) {
    yield null; // ASYNC_CHECKPOINT
    if (PROBE_TASK_DISPATCH_TRACE) waterTownsScanned++;
    if (profile != null) profile.towns_considered++;
    if (OpexWaterTownServed(towns[i], lines)) {
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "origin_served", 1);
      continue;
    }
    local townSites = OpexWaterHistoricalSites(towns[i], siteCatalog, probes,
                                                  null);
    if (townSites.len() == 0 && PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_site", 1);
    foreach (site in townSites) sites.append(site);
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_site_scan",
                                      "- towns=" + waterTownsScanned);
  if (profile != null) {
    profile.site_ops = OpexOpsMeasureEnd(mark);
    profile.site_scan_filter_ops = profile.site_ops - profile.dock_test_ops;
    profile.sites_found = sites.len();
    mark = OpexOpsMeasureBegin();
  }
  /* Le parcours en largeur sert aussi au calcul economique. Le limiter apres un classement Manhattan pouvait
   * elire un detour cotier comme s'il etait direct et ecarter une paire reellement meilleure.
   * Le bassin est deja borne par WATER_TOWN_POOL ; chaque paire admissible est donc chiffree
   * avec sa longueur navigable avant son classement. */
  local ranked = [];
  local waterCandidatesProduced = 0;
  local waterPairsExamined = 0;
  local legacyLakeEntries = 0;
  local legacyLakeExits = 0;
  local waterSearchesStarted = 0;
  local waterSearchesFinished = 0;
  /* Deux compteurs a zero conservent le format et le cout du journal des taches. */
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_pair_loop", "-");
  for (local a = 0; a < sites.len(); a++) {
    yield null; // ASYNC_CHECKPOINT
    local townA = sites[a].town;
    for (local b = a + 1; b < sites.len(); b++) {
    yield null; // ASYNC_CHECKPOINT
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("water", 1);
      /* Intervalle ramene de 500 a 10 le 2026-09-11 : a 500, la ligne n'etait JAMAIS atteinte
       * avant le gel, et la sonde restait muette sur le cas meme qu'elle devait diagnostiquer.
       * Un appel sain examine 0 paire (moins de deux sites), donc ce pas fin ne coute rien. */
      if (PROBE_TASK_DISPATCH_TRACE) {
        waterPairsExamined++;
        if (waterPairsExamined % 10 == 0) {
          OpexLogTaskDispatchTrace("WATER_PROBE_COUNTERS", "water_probe_counters",
                         "- pairs=" + waterPairsExamined + " lakes_in=" + legacyLakeEntries
                         + " lakes_out=" + legacyLakeExits + " bfs_in=" + waterSearchesStarted
                         + " bfs_out=" + waterSearchesFinished);
        }
      }
      if (profile != null) profile.pairs_considered++;
      local townB = sites[b].town;
      local distance = AIMap.DistanceManhattan(townA.tile, townB.tile);
      if (distance < WATER_TOWN_MIN_DISTANCE) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "distance_short", 1);
        continue;
      }
      local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_WATER,
                                                      sites[a].dock, sites[b].dock);
      if (orderDistance < 0 || !OpexWaterHasRange(catalog, orderDistance)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_range", 1);
        continue;
      }
      if (profile != null) profile.pairs_after_range++;
      local monthlyPax = OpexWaterPassengers(townA, townB, catalog.paxCargo);

      /* Distance TARIFAIRE (Manhattan entre quais, pas entre centres-villes) : corrige
       * inconditionnellement, independamment du calcul de distance navigable ; voir
       * OpexWaterEconomics. */
      local tariffDistance = AIMap.DistanceManhattan(sites[a].dock, sites[b].dock);
      local navigableDistance = -1;

      {
        /* Comportement historique : un seul BFS fait connectivite ET distance, les deux
         * bornees par WATER_BFS_MARGIN. */
        local bfsMark = profile != null ? OpexOpsMeasureBegin() : null;
        if (PROBE_TASK_DISPATCH_TRACE) { waterSearchesStarted++; OpexLogTaskDispatchTrace("PAIR", "bfs_enter", "- pair=" + waterPairsExamined); }
        local childResultBox = { value = null };
    local childGenerator = OpexAsyncWaterFindConnection(childResultBox, sites[a], sites[b]);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    navigableDistance = childResultBox.value;
        if (WATER_EXPOSURE_PROBE) OpexWaterExposureNotePair(sites[a], sites[b], navigableDistance,
                                                         tariffDistance, orderDistance, monthlyPax);
        if (PROBE_TASK_DISPATCH_TRACE) { waterSearchesFinished++; OpexLogTaskDispatchTrace("PAIR", "bfs_exit", "- pair=" + waterPairsExamined); }
        if (profile != null) {
          profile.bfs_ops += OpexOpsMeasureEnd(bfsMark);
          profile.bfs_attempts++;
        }
        if (navigableDistance < 0) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_connection", 1);
          continue;
        }
        if (profile != null) profile.bfs_connected++;
      }

      local economicsMark = profile != null ? OpexOpsMeasureBegin() : null;
      local economics = OpexWaterEconomics(catalog, navigableDistance, tariffDistance,
                                            orderDistance, monthlyPax);
      if (profile != null) {
        profile.economics_ops += OpexOpsMeasureEnd(economicsMark);
        profile.economics_attempts++;
      }
      if (economics == null || economics.profitAnnual <= 0) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "profit_nonpositive", 1);
        continue;
      }
      if (profile != null) profile.positive_economics++;
      if (PROBE_BOTTLENECK_ENABLED) waterCandidatesProduced++;
      local plan = { siteA = sites[a], siteB = sites[b], distance = navigableDistance,
                     tariffDistance = tariffDistance,
                     orderDistance = orderDistance, economics = economics };
      local pos = ranked.len();
      while (pos > 0 && (ranked[pos - 1].economics.roi < economics.roi ||
             (ranked[pos - 1].economics.roi == economics.roi &&
              ranked[pos - 1].economics.profitAnnual < economics.profitAnnual))) pos--;
      ranked.insert(pos, plan);
      if (ranked.len() > WATER_PROJECT_POOL) ranked.pop();
    }
  }
  if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("water", waterCandidatesProduced, ranked.len());
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_pair_loop",
                                      "- pairs=" + waterPairsExamined);
  if (profile != null) {
    profile.pair_total_ops = OpexOpsMeasureEnd(mark);
    profile.pair_filter_rank_ops = profile.pair_total_ops - profile.bfs_ops - profile.economics_ops;
  }
  local best = null;
  foreach (plan in ranked) {
    yield null; // ASYNC_CHECKPOINT
    if (projects != null) projects.append(plan);
    if (best == null) best = plan;
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("WATER_PROBE_COUNTERS", "water_probe_counters",
                                      "- pairs=" + waterPairsExamined + " lakes_in=" + legacyLakeEntries
                                      + " lakes_out=" + legacyLakeExits + " bfs_in=" + waterSearchesStarted
                                      + " bfs_out=" + waterSearchesFinished);
  return;
}

function OpexAsyncRefreshRailCatalog(catalog)
{
  catalog.loco = null;
  catalog.railLocos = [];
  catalog.wagonByCargo = {};
  catalog.locoByCargoWagons = {};
  catalog.locoByCargoWagonsDist = {};
  catalog.wagonChoicesByCargo = {};

  /* `station_spread` est la borne que CmdBuildRailStation controle sur `length`. Dans OpenTTD
   * 15.3 elle est entiere, entre 4 et 64, et vaut 12 dans la configuration gelee ; on lit donc la
   * partie, jamais un "7" suppose. Une valeur invalide signifie API/reglage indisponible : mieux
   * vaut alors rendre le rail non constructible que fabriquer une longueur silencieuse. */
  catalog.platformLength = AIGameSettings.GetValue("station.station_spread");
  catalog.maxTrainLength = AIGameSettings.GetValue("vehicle.max_train_length");
  catalog.freightTrainMultiplier = AIGameSettings.GetValue("vehicle.freight_trains");
  catalog.railCoverage = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  if (catalog.platformLength < 1 || catalog.freightTrainMultiplier < 1 || catalog.railCoverage < 1) return;
  /* Types disponibles pour la compagnie : preference par ID, puis choix economique
   * optionnel. Aucun type ni aucune date d'introduction n'est code en dur ici. */
  local types = AIRailTypeList();
  types.Valuate(AIRail.IsRailTypeAvailable);
  types.KeepValue(1);
  /* Le choix ne doit PAS dependre de l'ordre d'iteration : le tri par defaut d'une AIList est
   * SORT_BY_VALUE DECROISSANT (script_list.cpp:397-403), donc le Valuate ci-dessus change cet
   * ordre. L'ancien "le dernier gagne" rendait le type de rail dependant du tri -- invisible a
   * 3 ans de partie ou un seul type est disponible, et instable des qu'il y en a plusieurs.
   * Comparer les identifiants pour rendre le choix independant de ce tri. */
  local chosen = -1;
  for (local t = types.Begin(); !types.IsEnd(); t = types.Next()) {
    yield null; // ASYNC_CHECKPOINT
    if (OpexRailTypePreferred(t, chosen)) chosen = t;
  }
  if ((RAIL_ENGINE_VALUE & 8) != 0)
    chosen = OpexRailTypeEconomic(types, OpexRailNominalMaxWagons(catalog.platformLength), catalog.freightTrainMultiplier);
  if (chosen < 0) return;
  catalog.railType = chosen;
  AIRail.SetCurrentRailType(chosen);
  catalog.costTrackPerTile = AIRail.GetBuildCost(chosen, AIRail.BT_TRACK);
  catalog.costStation = AIRail.GetBuildCost(chosen, AIRail.BT_STATION);
  /* Prix du depot disponible aux devis qui le comptent, dont OpexRailLineCapital.
   * Le classement initial d'OpexLineEconomics ne l'inclut pas dans son infraCost. */
  catalog.costRailDepot = AIRail.GetBuildCost(chosen, AIRail.BT_DEPOT);
  catalog.costRailSignal = AIRail.GetBuildCost(chosen, AIRail.BT_SIGNAL);

  local engines = AIEngineList(AIVehicle.VT_RAIL);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  /* Sans le filtre du bit 16, on retient pour chaque cargo le plus grand wagon de tous
   * les types de voie. Des que la compagnie dispose du monorail (premiere locomotive, 1998-1999 en
   * tempere), ses wagons plus grands l'emportent alors que `chosen` reste le rail classique : le
   * depot refuse chaque wagon et toute ligne neuve finit en NOTRAIN. Filtre natif, avant la boucle :
   * les moteurs des autres types ne coutent plus d'iteration. */
  if ((RAIL_ENGINE_VALUE & 16) != 0) {
    engines.Valuate(AIEngine.CanRunOnRail, chosen);
    engines.KeepValue(1);
  }
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    yield null; // ASYNC_CHECKPOINT
    if (AIEngine.IsWagon(e)) {
      local cargo = AIEngine.GetCargoType(e);
      local capacity = AIEngine.GetCapacity(e);
      if (capacity <= 0) continue;
      /* Retenir le wagon de plus grande capacite par cargo. La sonde de rentabilite conserve en parallele
       * les alternatives SANS changer ce departage, y compris son premier-gagne en cas d'egalite. */
      local replaces = !(cargo in catalog.wagonByCargo) || capacity > catalog.wagonByCargo[cargo].capacity;
      if (!replaces && !EQUIPMENT_ROI_PROBE) continue;
      local cargoWeight = AICargo.GetWeight(cargo, capacity);
      /* Le moteur applique `vehicle.freight_trains` aux seuls cargos fret dans Train::GetWeight.
       * AICargo.GetWeight livre le poids nu, donc le multiplicateur lu ci-dessus est indispensable
       * pour que la masse utilisee par le catalogue soit celle du convoi plein reel. */
      if (AICargo.IsFreight(cargo)) cargoWeight *= catalog.freightTrainMultiplier;
      local wagonWeight = AIEngine.GetWeight(e);
      local entry = {
        id = e, capacity = capacity, speed = AIEngine.GetMaxSpeed(e), price = AIEngine.GetPrice(e),
        weight = wagonWeight, fullWeight = wagonWeight + cargoWeight,
        runningCost = AIEngine.GetRunningCost(e), ageYears = AIEngine.GetMaxAge(e) / 365,
      };
      if (EQUIPMENT_ROI_PROBE) {
        if (!(cargo in catalog.wagonChoicesByCargo)) catalog.wagonChoicesByCargo.rawset(cargo, []);
        catalog.wagonChoicesByCargo[cargo].append(entry);
      }
      if (replaces) {
        if (cargo in catalog.wagonByCargo) catalog.wagonByCargo[cargo] = entry;
        else catalog.wagonByCargo.rawset(cargo, entry);
      }
    } else {
      /* [!] PIEGE D'API, verifie le 2026-08-28. CanRunOnRail() ne suffit PAS : une locomotive
       * ELECTRIQUE "peut rouler" sur une voie non electrifiee (elle peut y etre tractee), mais
       * elle n'y a AUCUNE PUISSANCE. Symptome observe : AIEngine.IsBuildable et CanRunOnRail
       * rendaient tous deux vrai, le depot etait valide, la tresorerie suffisante -- et
       * AIVehicle.BuildVehicle echouait avec ERR_UNKNOWN sur les 100 tentatives. Le diagnostic
       * qui a tranche : engine_rail = 1 (electrifie) contre depot_rail = 0.
       * HasPowerOnRail() est le bon predicat. */
      if (!AIEngine.CanRunOnRail(e, chosen)) continue;
      if (!AIEngine.HasPowerOnRail(e, chosen)) continue;
      local speed = AIEngine.GetMaxSpeed(e);
      local power = AIEngine.GetPower(e);
      local weight = AIEngine.GetWeight(e);
      local tractiveEffort = AIEngine.GetMaxTractiveEffort(e);
      if (speed <= 0 || power <= 0 || weight <= 0 || tractiveEffort <= 0) continue;
      local entry = {
        id = e, speed = speed, power = power, weight = weight, tractiveEffort = tractiveEffort,
        price = AIEngine.GetPrice(e), runningCost = AIEngine.GetRunningCost(e),
        ageYears = AIEngine.GetMaxAge(e) / 365,
      };
      catalog.railLocos.append(entry);
      /* Conserve seulement le comparateur historique pour OL annuel : il ne decide plus RIEN. */
      if (catalog.loco == null || speed > catalog.loco.speed) {
        catalog.loco = entry;
      }
    }
  }

  /* Precalcul de la seule boucle couteuse : cargos x compositions x locomotives, une fois par
   * annee. Le catalogue complet mesurait 21 492 opcodes (0,008 % du budget de partie) ; cette
   * table supprime ensuite toute boucle moteur du chemin OpexLineEconomics, appele pour chaque
   * paire ville/industrie. La cle est le nombre de wagons, donc la selection voit bien la charge
   * reelle, pas une rame fictive de cinq wagons.
   *
   * La dichotomie est ecrite ici, plutot que par les appels imbriques OpexRailCruiseSpeed(),
   * OpexRailForce() et OpexRailResistance(). A 12 tuiles, au plus 23 wagons et 16 iterations par
   * moteur, les memes operations reviennent dans la boucle interne.
   * Garder les equations dans la boucle evite les appels Squirrel repetes.
   * Le temps de calcul reste inclus dans le cout annuel du catalogue.
   *
   * Les profils sont tries par vitesse decroissante avant ce cache. Si le premier soutient son
   * plafond, un moteur dont le plafond est inferieur ne peut mathematiquement ni le depasser ni
   * l'egaler : il est saute. Les seuls ex aequo possibles (meme plafond de wagon ou de moteur)
   * restent evalues pour conserver le departage acceleration, cout annuel, capital. C'est une
   * equivalence, pas un echantillonnage : si le plus rapide ne soutient pas son plafond, tous les
   * moteurs sont de nouveau evalues. Un moteur moins rapide a vide peut
   * soutenir une meilleure vitesse avec cette charge. Il suffit de comparer
   * les moteurs dont le plafond peut encore atteindre cette vitesse. */
  if ((RAIL_ENGINE_VALUE & 8) != 0) {
    catalog.railLocos = OpexRailLocosForType(chosen);
    catalog.wagonByCargo = OpexRailWagonsForType(chosen, catalog.freightTrainMultiplier);
  }
  local maxWagons = OpexRailNominalMaxWagons(catalog.platformLength);
  if (maxWagons < 1 || catalog.railLocos.len() == 0) return;
  for (local i = 1; i < catalog.railLocos.len(); i++) {
    yield null; // ASYNC_CHECKPOINT
    local current = catalog.railLocos[i];
    local j = i - 1;
    while (j >= 0 && catalog.railLocos[j].speed < current.speed) {
    yield null; // ASYNC_CHECKPOINT
      catalog.railLocos[j + 1] = catalog.railLocos[j];
      j--;
    }
    catalog.railLocos[j + 1] = current;
  }
  if (!EQUIPMENT_ROI_PROBE && (RAIL_ENGINE_VALUE & 8) == 0
      && OpexRailIndexChoices(catalog, maxWagons, true)) return;
  foreach (cargo, wagon in catalog.wagonByCargo) {
    if ((RAIL_ENGINE_VALUE & 8) != 0) {
      yield null; // ASYNC_CHECKPOINT
      local tables = OpexRailEconomicTables(catalog.railLocos, wagon, maxWagons, cargo, chosen);
      catalog.locoByCargoWagonsDist.rawset(cargo, tables);
      catalog.locoByCargoWagons.rawset(cargo, OpexRailEconomicTableFor(tables, 96));
      continue;
    }
    yield null; // ASYNC_CHECKPOINT
    local choices = [];
    for (local wagons = 1; wagons <= maxWagons; wagons++) {
    yield null; // ASYNC_CHECKPOINT
      local best = null;
      local bestSpeed = -1;
      local bestAcceleration = -1;
      local topCeiling = catalog.railLocos[0].speed;
      if (wagon.speed > 0 && wagon.speed < topCeiling) topCeiling = wagon.speed;
      local topSustained = false;
      foreach (loco in catalog.railLocos) {
    yield null; // ASYNC_CHECKPOINT
        if (topSustained && loco.speed < topCeiling && (RAIL_ENGINE_VALUE & 2) == 0) continue;
        local ceiling = loco.speed;
        if (wagon.speed > 0 && wagon.speed < ceiling) ceiling = wagon.speed;
        local totalWeight = loco.weight + wagons * wagon.fullWeight;
        local parts = 1 + wagons;
        local airDrag = 2048 / loco.speed;
        if (airDrag < 1) airDrag = 1;
        if (airDrag > 192) airDrag = 192;
        local airFactor = 14 * airDrag * (1 + (3 * parts) / 20.0) / 1000.0;
        local low = 0;
        local high = ceiling;
        while (low < high) {
    yield null; // ASYNC_CHECKPOINT
          local middle = (low + high + 1) / 2;
          local powerForce = (loco.power * 746 * 18) / (middle * 5);
          local tractiveForce = loco.tractiveEffort * 1000;
          local force = powerForce < tractiveForce ? powerForce : tractiveForce;
          local rolling = 15 * (512 + middle) / 512;
          local resistance = totalWeight * (10 + rolling) + airFactor * middle * middle;
          if (force > resistance) low = middle;
          else high = middle - 1;
        }
        local cruise = low;
        if (cruise < 1) continue;
        if (loco.id == catalog.railLocos[0].id && cruise == topCeiling) topSustained = true;
        local halfSpeed = cruise / 2;
        if (halfSpeed < 1) halfSpeed = 1;
        local powerForce = (loco.power * 746 * 18) / (halfSpeed * 5);
        local tractiveForce = loco.tractiveEffort * 1000;
        local force = powerForce < tractiveForce ? powerForce : tractiveForce;
        local rolling = 15 * (512 + halfSpeed) / 512;
        local resistance = totalWeight * (10 + rolling) + airFactor * halfSpeed * halfSpeed;
        local acceleration = force > resistance ? (force - resistance) / (totalWeight * 4) : 0;
        /* Regle de selection, dans cet ordre : vitesse soutenable de la rame pleine, acceleration
         * a mi-vitesse (donc effort de traction et puissance), cout annuel, puis capital. Les deux
         * derniers ne servent qu'a departager deux locomotives que la physique rend equivalentes. */
        if ((RAIL_ENGINE_VALUE & 1) != 0
            ? OpexRailLocoBetter(loco, cruise, acceleration, best, bestSpeed, bestAcceleration)
            : (best == null || cruise > bestSpeed ||
            (cruise == bestSpeed && acceleration > bestAcceleration) ||
            (cruise == bestSpeed && acceleration == bestAcceleration && loco.runningCost < best.runningCost) ||
            (cruise == bestSpeed && acceleration == bestAcceleration && loco.runningCost == best.runningCost &&
             loco.price < best.price))) {
          best = loco;
          bestSpeed = cruise;
          bestAcceleration = acceleration;
        }
      }
      choices.append(best);
    }
    catalog.locoByCargoWagons.rawset(cargo, choices);
  }
  if (EQUIPMENT_ROI_PROBE) {
    foreach (cargo, wagons in catalog.wagonChoicesByCargo) {
    yield null; // ASYNC_CHECKPOINT
      if (!(cargo in catalog.wagonByCargo) || !(cargo in catalog.locoByCargoWagons)) continue;
      local selectedId = catalog.wagonByCargo[cargo].id;
      foreach (wagon in wagons) {
    yield null; // ASYNC_CHECKPOINT
        wagon.compatibleLocomotives <- (wagon.id == selectedId)
            ? catalog.locoByCargoWagons[cargo]
            : OpexProbeRailLocoChoices(catalog.railLocos, wagon, maxWagons);
      }
    }
  }
}

function OpexAsyncRefreshTownCatalog(catalog)
{
  catalog.towns = [];
  catalog.townAcceptors = {};
  local list = AITownList();
  for (local t = list.Begin(); !list.IsEnd(); t = list.Next()) {
    yield null; // ASYNC_CHECKPOINT
    local townMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local tile = AITown.GetLocation(t);
    local pop = AITown.GetPopulation(t);
    local houses = AITown.GetHouseCount(t);
    local townObj = {
      id = t,
      tile = tile,
      pop = pop,
      houses = houses,
    };
    catalog.towns.append(townObj);

    /* Indexation des marchandises complexes et cargos urbains acceptes par la ville (Goods, Food, Mail, etc.) */
    foreach (cargo in catalog.cargos) {
    yield null; // ASYNC_CHECKPOINT
      if (cargo == catalog.paxCargo) continue;
      /* Rayon de repli historique 4 si le catalogue rail n'en fournit pas ; il n'est pas
       * deduit ici du mode consommateur. */
      local acceptance = AITile.GetCargoAcceptance(tile, cargo, 2, 2, catalog.railCoverage > 0 ? catalog.railCoverage : 4);
      local acceptValid = acceptance >= 8; // Exiger une acceptation effective du cargo par la ville.
      if (acceptValid) {
        if (!(cargo in catalog.townAcceptors)) catalog.townAcceptors.rawset(cargo, []);
        catalog.townAcceptors[cargo].append(townObj);
      }
    }
    if (townMark != null) OpexSpanAgg("catalog.town", townMark);
  }
  /* Hors de la boucle : au defaut, un seul test par rafraichissement (identite des opcodes). */

}

function OpexAsyncRefreshIndustryCatalog(catalog)
{
  catalog.industries = [];
  catalog.producers = {};
  catalog.acceptors = {};

  local list = AIIndustryList();
  for (local i = list.Begin(); !list.IsEnd(); i = list.Next()) {
    yield null; // ASYNC_CHECKPOINT
    if (!AIIndustry.IsValidIndustry(i)) continue;
    local type = AIIndustry.GetIndustryType(i);
    if (!AIIndustryType.IsValidIndustryType(type)) continue;
    catalog.industries.append({ id = i, tile = AIIndustry.GetLocation(i), type = type });
  }

  /* Les cargos produits/acceptes se lisent sur le TYPE d'industrie, pas sur l'instance
   * (AIIndustry.IsCargoProduced n'existe pas). On memorise par type : il y a une poignee de
   * types pour des dizaines d'industries, donc les listes ne sont lues qu'une fois chacune. */
  local producedByType = {};
  local acceptedByType = {};
  for (local k = 0; k < catalog.industries.len(); k++) {
    yield null; // ASYNC_CHECKPOINT
    local industryMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local type = catalog.industries[k].type;
    if (!(type in producedByType)) {
      local prodList = AIIndustryType.IsValidIndustryType(type) ? AIIndustryType.GetProducedCargo(type) : null;
      local accList = AIIndustryType.IsValidIndustryType(type) ? AIIndustryType.GetAcceptedCargo(type) : null;
      producedByType.rawset(type, catalog._cargoArray(prodList));
      acceptedByType.rawset(type, catalog._cargoArray(accList));
    }
    local isTransformer = (producedByType[type].len() > 0 && acceptedByType[type].len() > 0);
    catalog.industries[k].isTransformer <- isTransformer;
    foreach (cargo in producedByType[type]) {
    yield null; // ASYNC_CHECKPOINT
      if (!(cargo in catalog.producers)) catalog.producers.rawset(cargo, []);
      catalog.producers[cargo].append(k);
    }
    foreach (cargo in acceptedByType[type]) {
    yield null; // ASYNC_CHECKPOINT
      if (!(cargo in catalog.acceptors)) catalog.acceptors.rawset(cargo, []);
      catalog.acceptors[cargo].append(k);
    }
    if (industryMark != null) OpexSpanAgg("catalog.industry", industryMark);
  }
}

function OpexAsyncRefreshAirCatalog(catalog)
{
  catalog.airport = null;
  catalog.plane = null;
  catalog.airCombos = [];
  catalog.airPlaneChoicesByAirport = {};
  if (catalog.paxCargo < 0) return;
  /* En mode aerien interdit, le catalogue est vide comme en l'absence d'appareils disponibles. */
  if (!MODE_AIR) return;

  local airportLargeTypes = [
    { type = AIAirport.AT_INTERNATIONAL, allowBig = true, name = "INTERNATIONAL" },
    { type = AIAirport.AT_METROPOLITAN, allowBig = true, name = "METROPOLITAN" },
    { type = AIAirport.AT_LARGE, allowBig = true, name = "LARGE" },
  ];
  local airportSmallTypes = [
    { type = AIAirport.AT_COMMUTER, allowBig = false, name = "COMMUTER" },
    { type = AIAirport.AT_SMALL, allowBig = false, name = "SMALL" },
  ];

  local engines = AIEngineList(AIVehicle.VT_AIR);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  local keepPlaneChoices = true;

  // 1. Combo Grand Aeroport + Avion compatible
  foreach (choice in airportLargeTypes) {
    yield null; // ASYNC_CHECKPOINT
    if (!AIAirport.IsValidAirportType(choice.type)) continue;
    local best = null;
    local probeChoices = [];
    for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    yield null; // ASYNC_CHECKPOINT
      if (!AIEngine.CanRefitCargo(e, catalog.paxCargo)) continue;
      local planeType = AIEngine.GetPlaneType(e);
      if (planeType != AIAirport.PT_SMALL_PLANE && planeType != AIAirport.PT_BIG_PLANE) continue;
      local capacity = AIEngine.GetCapacity(e);
      local speed = AIEngine.GetMaxSpeed(e);
      if (capacity <= 0) continue;
      local isBig = (planeType == AIAirport.PT_BIG_PLANE);
      local bestIsBig = (best != null && best.isBig);
      local replaces = best == null || (isBig && !bestIsBig) ||
          (isBig == bestIsBig && (capacity > best.capacity || (capacity == best.capacity && speed > best.speed)));
      if (!replaces && !keepPlaneChoices) continue;
      local entry = {
        id = e, defaultCargo = AIEngine.GetCargoType(e), capacity = capacity, speed = speed,
        price = AIEngine.GetPrice(e), runningCost = AIEngine.GetRunningCost(e),
        maxOrderDistance = AIEngine.GetMaximumOrderDistance(e), planeType = planeType, isBig = isBig,
        ageYears = AIEngine.GetMaxAge(e) / 365, mailCapacity = -1,
      };
      if (keepPlaneChoices) probeChoices.append(entry);
      if (replaces) best = entry;
    }
    if (keepPlaneChoices && probeChoices.len() > 0) {
      catalog.airPlaneChoicesByAirport.rawset(choice.type, probeChoices);
    }
    if (best != null) {
      local ap = {
        type = choice.type,
        kind = "large",
        name = choice.name,
        allowBig = true,
        width = AIAirport.GetAirportWidth(choice.type),
        height = AIAirport.GetAirportHeight(choice.type),
        coverage = AIAirport.GetAirportCoverageRadius(choice.type),
        price = AIAirport.GetPrice(choice.type),
        maintenance = AIAirport.GetMonthlyMaintenanceCost(choice.type),
      };
      catalog.airCombos.append({ kind = "large", airport = ap, plane = best });
      if (catalog.airport == null) {
        catalog.airport = ap;
        catalog.plane = best;
      }
    }
  }

  // 2. Combo Petit Aeroport + Petit Avion (strictement PT_SMALL_PLANE)
  foreach (choice in airportSmallTypes) {
    yield null; // ASYNC_CHECKPOINT
    local retired = !AIAirport.IsValidAirportType(choice.type);
    if (retired && !OpexAirRetiredTypeOwned(choice.type)) continue;
    local best = null;
    local probeChoices = [];
    for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    yield null; // ASYNC_CHECKPOINT
      if (!AIEngine.CanRefitCargo(e, catalog.paxCargo)) continue;
      local planeType = AIEngine.GetPlaneType(e);
      // Regle d'or : les gros avions ne vont JAMAIS dans les petits aeroports
      if (planeType != AIAirport.PT_SMALL_PLANE) continue;
      local capacity = AIEngine.GetCapacity(e);
      local speed = AIEngine.GetMaxSpeed(e);
      if (capacity <= 0) continue;
      local replaces = best == null || capacity > best.capacity ||
          (capacity == best.capacity && speed > best.speed);
      if (!replaces && !keepPlaneChoices) continue;
      local entry = {
        id = e, defaultCargo = AIEngine.GetCargoType(e), capacity = capacity, speed = speed,
        price = AIEngine.GetPrice(e), runningCost = AIEngine.GetRunningCost(e),
        maxOrderDistance = AIEngine.GetMaximumOrderDistance(e), planeType = planeType, isBig = false,
        ageYears = AIEngine.GetMaxAge(e) / 365, mailCapacity = -1,
      };
      if (keepPlaneChoices) probeChoices.append(entry);
      if (replaces) best = entry;
    }
    if (keepPlaneChoices && probeChoices.len() > 0) {
      catalog.airPlaneChoicesByAirport.rawset(choice.type, probeChoices);
    }
    if (best != null && !retired) {
      local ap = {
        type = choice.type,
        kind = "small",
        name = choice.name,
        allowBig = false,
        width = AIAirport.GetAirportWidth(choice.type),
        height = AIAirport.GetAirportHeight(choice.type),
        coverage = AIAirport.GetAirportCoverageRadius(choice.type),
        price = AIAirport.GetPrice(choice.type),
        maintenance = AIAirport.GetMonthlyMaintenanceCost(choice.type),
      };
      catalog.airCombos.append({ kind = "small", airport = ap, plane = best });
      if (catalog.airport == null) {
        catalog.airport = ap;
        catalog.plane = best;
      }
    }
  }
  {
    foreach (airportType, choices in catalog.airPlaneChoicesByAirport) {
      local prices = "";
      foreach (plane in choices) prices += plane.id + ":" + plane.price + ":" + plane.runningCost + ";";
      if (!(airportType in OPEX_AIR_CAT_AIRPORT_PRICES)
          || OPEX_AIR_CAT_AIRPORT_PRICES[airportType] != prices) {
        OPEX_AIR_CAT_AIRPORT_PRICES.rawset(airportType, prices);
        OPEX_AIR_CAT_AIRPORT_REV.rawset(airportType,
            (airportType in OPEX_AIR_CAT_AIRPORT_REV
                ? OPEX_AIR_CAT_AIRPORT_REV[airportType] : 0) + 1);
      }
    }
  }
  if (OpexProbeText()) {
    OpexDiagLog("_refreshAir: combos=" + catalog.airCombos.len()
      + " airport=" + (catalog.airport != null ? "YES" : "NULL")
      + " plane=" + (catalog.plane != null ? "YES" : "NULL"));
  }
}

function OpexAsyncRefreshWaterCatalog(catalog)
{
  catalog.ships = [];
  catalog.maxShipPrice = 0;
  catalog.costDock = AIMarine.GetBuildCost(AIMarine.BT_DOCK);
  catalog.costWaterDepot = AIMarine.GetBuildCost(AIMarine.BT_DEPOT);
  if (catalog.paxCargo < 0) return;
  /* En mode maritime interdit, aucune coque ne figure au catalogue. */
  if (!MODE_WATER) return;
  local engines = AIEngineList(AIVehicle.VT_WATER);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    yield null; // ASYNC_CHECKPOINT
    if (!AIEngine.CanRefitCargo(e, catalog.paxCargo)) continue;
    local capacity = AIEngine.GetCapacity(e);
    local speed = AIEngine.GetMaxSpeed(e);
    local ship = { id = e, capacity = capacity, speed = speed, price = AIEngine.GetPrice(e),
                   runningCost = AIEngine.GetRunningCost(e),
                   maxOrderDistance = AIEngine.GetMaximumOrderDistance(e) };
    catalog.ships.append(ship);
    if (ship.price > catalog.maxShipPrice) catalog.maxShipPrice = ship.price;
  }
}

function OpexAsyncRefreshRoadCatalog(catalog)
{
  catalog.roadType = -1;
  catalog.roadEngineByCargo = {};
  catalog.roadEngineChoicesByCargo = {};
  catalog.maxRoadVehiclePrice = 0;
  catalog.costRoadPerTile = 0;
  catalog.costRoadBusStop = 0;
  catalog.costRoadTruckStop = 0;
  catalog.costRoadDepot = 0;
  if (!AIRoad.IsRoadTypeAvailable(AIRoad.ROADTYPE_ROAD)) return;
  catalog.roadType = AIRoad.ROADTYPE_ROAD;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  catalog.costRoadPerTile = AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_ROAD);
  catalog.costRoadBusStop = AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_BUS_STOP);
  catalog.costRoadTruckStop = AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_TRUCK_STOP);
  catalog.costRoadDepot = AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_DEPOT);

  /* Deux passes plutot qu'une boucle imbriquee sur AIEngineList : les predicats chers
   * (IsBuildable, CanRunOnRoad, HasPowerOnRoad, IsArticulated) sont evalues UNE fois par moteur,
   * et seul CanRefitCargo depend du cargo. Le relire pour chaque paire de
   * moteur et de cargaison permet de reutiliser la liste des vehicules
   * admissibles pour tous les transports routiers. */
  local usable = [];
  local engines = AIEngineList(AIVehicle.VT_ROAD);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  engines.Valuate(AIEngine.IsArticulated);
  engines.KeepValue(0);
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    yield null; // ASYNC_CHECKPOINT
    if (!AIEngine.CanRunOnRoad(e, catalog.roadType)) continue;
    if (!AIEngine.HasPowerOnRoad(e, catalog.roadType)) continue;
    local capacity = AIEngine.GetCapacity(e);
    if (capacity <= 0) continue;
    usable.append({
      id = e, defaultCargo = AIEngine.GetCargoType(e), capacity = capacity,
      speed = AIEngine.GetMaxSpeed(e), price = AIEngine.GetPrice(e),
      runningCost = AIEngine.GetRunningCost(e),
      /* GetMaxAge rend des jours, comme pour la locomotive. */
      ageYears = AIEngine.GetMaxAge(e) / 365,
    });
  }

  foreach (cargo in catalog.cargos) {
    yield null; // ASYNC_CHECKPOINT
    local best = null;
    local probeChoices = [];
    foreach (engine in usable) {
    yield null; // ASYNC_CHECKPOINT
      if (engine.defaultCargo != cargo && !AIEngine.CanRefitCargo(engine.id, cargo)) continue;
      if (EQUIPMENT_ROI_PROBE) probeChoices.append(engine);
      /* capacity est celle du cargo D'ORIGINE : apres refit elle peut changer (le GRF decide).
       * C'est une approximation assumee pour le CLASSEMENT ; la valeur qui sert au dimensionnement
       * reel est relue depuis le depot par GetBuildWithRefitCapacity dans builder_road.nut. */
      if (best == null || engine.capacity > best.capacity ||
          (engine.capacity == best.capacity && engine.speed > best.speed)) {
        best = engine;
      }
    }
    if (best == null) continue;
    catalog.roadEngineByCargo.rawset(cargo, best);
    if (EQUIPMENT_ROI_PROBE) catalog.roadEngineChoicesByCargo.rawset(cargo, probeChoices);
    if (best.price > catalog.maxRoadVehiclePrice) catalog.maxRoadVehiclePrice = best.price;
  }
}

function OpexAsyncWaterFindConnection(generatorResult, siteA, siteB)
{
  local ax = AIMap.GetTileX(siteA.dock);
  local ay = AIMap.GetTileY(siteA.dock);
  local bx = AIMap.GetTileX(siteB.dock);
  local by = AIMap.GetTileY(siteB.dock);
  local minX = max(0, min(ax, bx) - WATER_BFS_MARGIN);
  local minY = max(0, min(ay, by) - WATER_BFS_MARGIN);
  local maxX = min(AIMap.GetMapSizeX() - 1, max(ax, bx) + WATER_BFS_MARGIN);
  local maxY = min(AIMap.GetMapSizeY() - 1, max(ay, by) + WATER_BFS_MARGIN);
  local queue = [];
  local seen = {};
  foreach (water in siteA.waterTiles) {
    yield null; // ASYNC_CHECKPOINT
 queue.append(water); seen.rawset(water, 0); }
  local head = 0;
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  while (head < queue.len() && head < WATER_BFS_MAX_NODES) {
    yield null; // ASYNC_CHECKPOINT

    local current = queue[head++];
    local distance = seen[current];
    if (OpexWaterContains(siteB.waterTiles, current)) { generatorResult.value = distance; return; }
    local x = AIMap.GetTileX(current);
    local y = AIMap.GetTileY(current);
    foreach (offset in offsets) {
    yield null; // ASYNC_CHECKPOINT

      local nx = x + offset[0];
      local ny = y + offset[1];
      if (nx < minX || nx > maxX || ny < minY || ny > maxY) continue;
      local next = AIMap.GetTileIndex(nx, ny);
      if (next in seen) continue;
      if (!AITile.IsWaterTile(next)) continue;
      if (!AIMarine.AreWaterTilesConnected(current, next)) continue;
      seen.rawset(next, distance + 1);
      queue.append(next);
    }
  }
  { generatorResult.value = -1; return; }
}

function OpexAsyncWaterFindConnectionIndexed(generatorResult, siteA, siteB)
{
  local ax = AIMap.GetTileX(siteA.dock);
  local ay = AIMap.GetTileY(siteA.dock);
  local bx = AIMap.GetTileX(siteB.dock);
  local by = AIMap.GetTileY(siteB.dock);
  local width = AIMap.GetMapSizeX();
  local minX = max(0, min(ax, bx) - WATER_BFS_MARGIN);
  local minY = max(0, min(ay, by) - WATER_BFS_MARGIN);
  local maxX = min(width - 1, max(ax, bx) + WATER_BFS_MARGIN);
  local maxY = min(AIMap.GetMapSizeY() - 1, max(ay, by) + WATER_BFS_MARGIN);
  local queue = [];
  local seen = {}, targets = {};
  foreach (water in siteB.waterTiles) targets[water] <- true;
  foreach (water in siteA.waterTiles) {
    yield null; // ASYNC_CHECKPOINT
 queue.append(water); seen.rawset(water, 0); }
  local head = 0;
  while (head < queue.len() && head < WATER_BFS_MAX_NODES) {
    yield null; // ASYNC_CHECKPOINT

    local current = queue[head++];
    local distance = seen[current];
    if (current in targets) { generatorResult.value = distance; return; }
    local x = AIMap.GetTileX(current), y = AIMap.GetTileY(current);
    local neighbours = [x < maxX ? current + 1 : null, x > minX ? current - 1 : null,
                        y < maxY ? current + width : null, y > minY ? current - width : null];
    foreach (next in neighbours) {
    yield null; // ASYNC_CHECKPOINT

      if (next == null || next in seen) continue;
      if (!AITile.IsWaterTile(next)) continue;
      if (!AIMarine.AreWaterTilesConnected(current, next)) continue;
      seen.rawset(next, distance + 1);
      queue.append(next);
    }
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("PAIR", "bfs_stop", "-",
      "reason=" + (head < queue.len() ? "budget" : "rectangle") + " nodes=" + head);
  { generatorResult.value = -1; return; }
}

function OpexAsyncAirPlans(generatorResult, catalog, lines = null, maxCapital = 0, projects = null, abandoned = null,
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
    { generatorResult.value = ctx.bestPlan; return; }
  }

  for (local comboIndex = ctx.comboStart; comboIndex < ctx.combos.len(); comboIndex++) {
    yield null; // ASYNC_CHECKPOINT

    local combo = ctx.combos[comboIndex];
    local airport = combo.airport;
    local plane = combo.plane;
    local minDist = (plane.speed >= 400) ? 32 : 30;
    local resumingCombo = ctx.sliced && ctx.resumeState.combo == comboIndex && ctx.resumeState.sites != null;

    local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirPlansStepFindSites(childResultBox, ctx, comboIndex, combo, airport, plane, resumingCombo);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    local sitesOk = childResultBox.value;
    if (!sitesOk) {
      if (spPlans != null) OpexSpanEnd(spPlans);
      { generatorResult.value = ctx.bestPlan; return; }
    }

    local pairsOk = OpexAirPlansStepNewPairs(ctx, comboIndex, combo, airport, plane,
        minDist, resumingCombo);
    if (!pairsOk) {
      if (spPlans != null) OpexSpanEnd(spPlans);
      { generatorResult.value = ctx.bestPlan; return; }
    }

    {
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirPlansHubDiscoveryPhase(childResultBox, ctx, comboIndex, combo, airport, plane);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    }

    local plansBeforeHubRoutes = (ctx.projects != null) ? ctx.projects.len() : 0;
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_hub_to_site", "-");
    local tHubEval0 = AIController.GetTick();
    local lHubEval0 = AIController.GetOpsTillSuspend();
    local spHubSite = PROBE_SPAN_TRACE ? OpexSpanBegin("air.hub_site") : null;
    if (!OpexAirPlansHubToSitePhase(ctx, combo, airport, plane)) {
      if (spHubSite != null) OpexSpanEnd(spHubSite);
      if (spPlans != null) OpexSpanEnd(spPlans);
      { generatorResult.value = ctx.bestPlan; return; }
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
      { generatorResult.value = ctx.bestPlan; return; }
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
  { generatorResult.value = finalPlan; return; }
}

function OpexAsyncAirPlansStepFindSites(generatorResult, ctx, comboIndex, combo, airport, plane, resumingCombo)
{
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "air_find_sites", "-");
  local spSites = PROBE_SPAN_TRACE ? OpexSpanBegin("air.sites") : null;
  local sitesOk;
  if (OPEX_AIR_LAZY_SITES_ENABLED && OpexAirLazyEnabled(ctx)) {
    sitesOk = OpexAirLazyFindSites(ctx, comboIndex, combo, airport, plane);
  } else {
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirPlansFindSites(childResultBox, ctx, comboIndex, combo, airport, plane, resumingCombo);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    sitesOk = childResultBox.value;
  }
  if (spSites != null) OpexSpanEnd(spSites);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_find_sites", "-",
      "combo=" + comboIndex + " sites=" + ctx.sites.len() + " probes=" + ctx.perfProbesCount);
  { generatorResult.value = sitesOk; return; }
}

function OpexAsyncAirPlansFindSites(generatorResult, ctx, comboIndex, combo, airport, plane, resumingCombo)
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
    yield null; // ASYNC_CHECKPOINT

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
          local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirFindSite(childResultBox, towns[i], airport, probes, secondSlotTownId);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    local site = childResultBox.value;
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
          { generatorResult.value = false; return; }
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
    yield null; // ASYNC_CHECKPOINT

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
          { generatorResult.value = false; return; }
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
  { generatorResult.value = true; return; }
}

function OpexAsyncAirPlansHubDiscoveryPhase(generatorResult, ctx, comboIndex, combo, airport, plane)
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
      {
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirPlansDiscoverHubs(childResultBox, ctx, combo, airport, plane);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    }
      if (spDisc != null) OpexSpanEnd(spDisc);
      if (ctx.sliced) OpexAirStoreHubSnapshot(ctx, comboIndex);
    }
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "air_hub_discover", "-",
        "hubs=" + ctx.hubs.len() + " sites=" + ctx.sites.len());
    OpexAirValidateHubsAtUsage(ctx);
}

function OpexAsyncAirPlansDiscoverHubs(generatorResult, ctx, combo, airport, plane)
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
    yield null; // ASYNC_CHECKPOINT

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
        local childResultBox = { value = null };
    local childGenerator = OpexAsyncAirFindSite(childResultBox, towns[i], airport, hubProbes, secondSlotTownId);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      yield null; // ASYNC_CHECKPOINT
    }
    local extraSite = childResultBox.value;
        if (extraSite != null) {
          if (OpexAirExtraSiteKnown(sites, extraSite))
            continue;
          if (secondAirportSlot) extraSite.secondAirportSlot <- true;
          /* Signaler la petite ville seulement si le scan principal ne l'a pas deja retenue. */
          if (towns[i].pop < 600 && ("logAirSiteScan" in ctx) && ctx.logAirSiteScan) {
            local townAlreadyListed = false;
            foreach (prev in sites) {
    yield null; // ASYNC_CHECKPOINT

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
    foreach (line in lines) {
    yield null; // ASYNC_CHECKPOINT

      if (!("mode" in line) || line.mode != "air") continue;
      if (("deadStreak" in line) && line.deadStreak >= 2) continue;
      /* L'ancre d'un hub est la tuile d'aeroport (line.stationA/B). */
      local ends = [
        { anchor = line.stationA, origin = line.originA, stationId = line.stationA },
        { anchor = line.stationB, origin = line.originB, stationId = line.stationB },
      ];
      foreach (end in ends) {
    yield null; // ASYNC_CHECKPOINT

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
    yield null; // ASYNC_CHECKPOINT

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
        local hubTown = null;
        foreach (town in towns) {
    yield null; // ASYNC_CHECKPOINT

          if (town.id == townId) { hubTown = town; break; }
        }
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
    yield null; // ASYNC_CHECKPOINT

      if (st in seenStations) continue;
      local loc = AIStation.GetLocation(st);
      if (!AIMap.IsValidTile(loc) || !AIAirport.IsAirportTile(loc)) continue;
      local existingType = AIAirport.GetAirportType(loc);
      if (!OpexAirAirportAcceptsPlane(existingType, plane.planeType)) continue;
      local townId = AITile.GetClosestTown(loc);
      if (townId < 0) continue;
      local hubTown = null;
      foreach (town in towns) {
    yield null; // ASYNC_CHECKPOINT

        if (town.id == townId) { hubTown = town; break; }
      }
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
    yield null; // ASYNC_CHECKPOINT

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
    yield null; // ASYNC_CHECKPOINT

      if (siteFields != "") siteFields += ",";
      siteFields += site.town.id + ":" + site.town.tile;
    }
    local hubFields = hubs.len() == 0 ? "none" : "";
    foreach (hub in hubs) {
    yield null; // ASYNC_CHECKPOINT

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

function OpexAsyncMakeRailPaxCandidate(generatorResult, stationFitCache, catchmentWork, catalog, kind, cargo, srcTile, dstTile, monthly, originServed, stats, isTransformer = false, profile = null, cruiseCache = null, secondary = null, longGood = false)
{
  if (monthly <= 0) {
    stats.noMonthly++;
    { generatorResult.value = null; return; }
  }
  local distance = AIMap.DistanceManhattan(srcTile, dstTile);
  local bounds = OpexCatalogBounds(catalog);
  if (longGood) {
    if (distance < LONG_GOODS_DISTANCE_MIN || distance > LONG_GOODS_DISTANCE_MAX) { stats.distanceLong++; { generatorResult.value = null; return; } }
  } else if (kind == "pax") {
    if (distance < bounds.railMin) {
      stats.distanceShort++;
      { generatorResult.value = null; return; }
    }
    if (distance > bounds.railMax) {
      stats.distanceLong++;
      { generatorResult.value = null; return; }
    }
  } else {
    local freightCap = (RAIL_LATE_RELAX_YEARS > 0
        && RAIL_LATE_RELAX_TRIGGERED
        && RAIL_LATE_RELAX_MAX_DIST > bounds.railMax) ? RAIL_LATE_RELAX_MAX_DIST : bounds.railMax;
    if (distance > freightCap) {
      stats.distanceLong++;
      { generatorResult.value = null; return; }
    }
  }
  local iterations = OpexRailIterations(distance);
  /* Source seulement, et seulement si origin_sitable = 1. Les 7 a 15 SITEA mesures etaient
   * tous du fret a nCargo=0 cote A. Filtrer aussi le puits enlevait des paires urbaines encore
   * constructibles. A 0, le classement est celui d'avant le filtre (SITEA reste possible).
   *
   * MEMO (2026-09-09) : le predicat ne depend que de (srcTile, cargo), jamais de dstTile. Dans
   * la boucle de paires, srcTile est invariant sur toute la liste de voisins d'une meme ville
   * source : sans memo, le balayage en anneaux (jusqu'a ~225 tuiles, un appel natif chacune)
   * etait refait une fois PAR PAIRE au lieu d'une fois par source. Table videe a chaque
   * OpexBuildCandidates -- aucune donnee stale possible : une gare ou un rail bati pres de la
   * source change le resultat, et la generation suivante le recalcule.
   * Cle entiere plutot que chaine : NUM_CARGO <= 64 dans OpenTTD, donc srcTile * 64 + cargo est
   * injectif, et evite de construire une chaine a chaque paire (ce qui aurait coute presque
   * aussi cher que le cas ou le predicat repond des le premier anneau).
   * [!] profile.paxSitableCalls compte desormais les CALCULS reels, pas les invocations : c'est
   * ce qu'on veut mesurer, mais ce n'est plus comparable aux releves anterieurs au memo.
   *
   * Plusieurs destinations peuvent partager la meme ville de depart.
   * La possibilite de poser une gare a cette origine ne depend pas du
   * choix de la destination. Reutiliser la reponse pour toutes les paires
   * qui ont la meme origine et la meme cargaison. Le nombre de lectures
   * evitees augmente avec le nombre de voisins a portee, tandis que le
   * nombre d'entrees depend du nombre d'origines distinctes. */
  local sitable = true;
  local sitableKey = srcTile * 64 + cargo;
  if (sitableKey in stationFitCache) {
    sitable = stationFitCache[sitableKey];
  } else {
    local sitableMark = profile != null ? OpexOpsMeasureBegin() : null;
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncRailOriginSitable(childResultBox, srcTile, cargo, catalog.railCoverage, true);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    sitable = childResultBox.value;
    if (profile != null) {
      profile.paxSitableOps += OpexOpsMeasureEnd(sitableMark);
      profile.paxSitableCalls++;
    }
    stationFitCache[sitableKey] <- sitable;
      if (DECISION_LOG && catchmentWork.diagnostics != null)
        catchmentWork.diagnostics.sitableFills++;
  }
  if (!sitable) {
    stats.unsitable++;
    { generatorResult.value = null; return; }
  }

  if (kind == "pax") {
    catchmentWork.used = true;
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentScaleDemand(childResultBox, catchmentWork, srcTile, dstTile, cargo, monthly);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    monthly = childResultBox.value;
    if (secondary != null) {
      local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentScaleDemand(childResultBox, catchmentWork, srcTile, dstTile, secondary.cargo, secondary.monthly);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    local scaledMailDemand = childResultBox.value;
      secondary = { cargo = secondary.cargo, monthly = scaledMailDemand };
    }
    if (monthly <= 0) {
      stats.noMonthly++;
      { generatorResult.value = null; return; }
    }
  }
  local economicsMark = profile != null ? OpexOpsMeasureBegin() : null;
  /* La premiere sonde totalise les couts, la seconde detaille les phases afin que les sorties
   * precoces de OpexLineEconomics restent visibles comme reliquat de preparation. */
  local freightEconomicsMark = (profile != null && kind == "freight" && (PROFILE_RAIL_FREIGHT_ECON || PROFILE_RAIL_FREIGHT_ECON_DETAIL || PROFILE_RAIL_FREIGHT_ECON_SETUP || PROFILE_RAIL_FREIGHT_CONSIST)) ? OpexOpsMeasureBegin() : null;
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncMakeRailPaxCandidate", "pax:LineEconomics", -1);
  local economics = OpexLineEconomics(catalog, cargo, distance, monthly, kind, 0, null, profile, cruiseCache,
                                      null, null, secondary, longGood);
  if (profile != null) {
    profile.paxEconomicsOps += OpexOpsMeasureEnd(economicsMark);
    profile.paxEconomicsCalls++;
  }
  if (freightEconomicsMark != null) {
    profile.freightEconomicsOps += OpexOpsMeasureEnd(freightEconomicsMark);
    profile.freightEconomicsCalls++;
  }
  if (EQUIPMENT_ROI_PROBE) {
    local equipmentProbeCandidate = { cargo = cargo, distance = distance, monthly = monthly, kind = kind };
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncMakeRailPaxCandidate", "pax:ProbeRailEquipmentRoi", -1);
    OpexProbeRailEquipmentRoi(catalog, equipmentProbeCandidate, 0, null, economics, "pre_admission");
  }
  if (economics == null) {
    stats.economicsUnavailable++;
    { generatorResult.value = null; return; }
  }
  /* Un candidat dont le profit annuel attendu est negatif ne merite aucun opcode.
   * L'ancienne famille pax_near (PAX_NEAR fige a false) n'admet plus rien. */
  if (economics.profitAnnual <= 0) {
    stats.profitNonPositive++;
    if (ESTIMATOR_SCORES_PROBE) OpexEstProbeNoteReject("profit", kind, srcTile, dstTile, monthly, economics);
    { generatorResult.value = null; return; }
  }

  local opcodeRatio = (economics.profitAnnual * 1000) / iterations;
  /* Le plancher de profit par iteration filtre les paires avant le portefeuille. */
  local minRatio = (kind == "freight") ? RAIL_FREIGHT_MIN_OPCODE_RATIO : MIN_RATIO;
  local isLowRatio = (opcodeRatio < minRatio);
  if (isLowRatio) {
    stats.ratioTooLow++;
    if (ESTIMATOR_SCORES_PROBE) OpexEstProbeNoteReject("ratio", kind, srcTile, dstTile, monthly, economics);
    { generatorResult.value = null; return; }
  }

  /* Score composite : priorise le fort ROI et le retour sur investissement rapide (cash turnover).
   * Une rotation rapide (oneWayDays court) reinjecte du cash rapidement pour financer les lignes suivantes. */
  local turnoverBonus = 100;
  if (economics.oneWayDays <= 12) turnoverBonus = 130;
  else if (economics.oneWayDays <= 25) turnoverBonus = 115;
  else if (economics.oneWayDays <= 45) turnoverBonus = 100;
  else turnoverBonus = 60;
  /* Un forfait n'est pas une estimation. Le monopole (+40 %) et la chaine (+35 %) deplacaient
   * le classement sans rien predire. Ces bonus etaient deja exclus du numerateur de densite parce
   * qu'ils faussaient un diagnostic entier. Tous les modes concourent desormais
   * sur leur ROI estime. */
  local freightBonus = 100;
  local adjustedRoi = (((economics.roi * turnoverBonus) / 100) * freightBonus) / 100;
  /* magic_fix bit 8 : le poids 15 (GBP de capital par iteration d'A*) n'a pas de derivation ;
   * les candidats RAIL sont alors tronques sur la cle du portefeuille (OpexTopKPortfolio) et
   * ratio redevient la seule mesure profit / iterations. */
  local ratio = (MAGIC_FIX & 8) != 0 ? opcodeRatio : opcodeRatio + (adjustedRoi * 15);
  local effectiveRoi = (economics.roi * freightBonus) / 100;

  stats.accepted++;
  local candidate = {
    mode = "rail",
    kind = kind,            // "pax" ou "freight"
    cargo = cargo,
    /* Vrai quand UNE des deux extremites reutilise une origine deja desservie ; le champ
     * alimente le cout de tension fonciere (une seule origine libre consommee). */
    originServed = originServed,
    src = srcTile,
    dst = dstTile,
    distance = distance,
    monthly = monthly,
    trains = economics.trains,
    wagons = economics.wagons,
    perTrain = economics.perTrain,
    platformLength = economics.platformLength,
    loco = economics.loco,
    effectiveSpeed = economics.effectiveSpeed,
    tripsPerMonth = economics.tripsPerMonth,
    headwayDays = economics.headwayDays,
    stationRating = economics.stationRating,
    offered = economics.offered,
    monthlyCapacity = economics.monthlyCapacity,
    trainsForHeadway = economics.trainsForHeadway,
    trainsForVolume = economics.trainsForVolume,
    carried = economics.carried,
    capital = economics.capital,
    vehicleCost = economics.vehicleCost,
    immobilise = ("immobilise" in economics) ? economics.immobilise : 0,
    roi = effectiveRoi,
    /* Diagnostic du portefeuille. Le bonus de rotation agit sur ratio/TopK en amont du calcul de roi. */
    turnoverBonus = turnoverBonus,
    freightBonus = freightBonus,
    isTransformer = isTransformer,
    profitAnnual = economics.profitAnnual,
    /* Detail du calcul, garde pour l'instrumentation predit-vs-reel (cf. main.nut). */
    revenueAnnual = economics.revenueAnnual,
    runningAnnual = economics.runningAnnual,
    amortAnnual = economics.amortAnnual,
    oneWayDays = economics.oneWayDays,
    iterations = iterations,
    ratio = ratio,
    opcodeRatio = opcodeRatio,
    isLowRatio = isLowRatio,
  };
  /* Le second cargo est garde seulement s'il a trouve place dans la rame. */
  if (("wagons2" in economics) && economics.wagons2 > 0) {
    candidate.cargo2 <- economics.cargo2;
    candidate.monthly2 <- economics.monthly2;
    candidate.wagons2 <- economics.wagons2;
    candidate.perTrain2 <- economics.perTrain2;
    candidate.carried2 <- economics.carried2;
    candidate.revenue2 <- economics.revenue2;
  }
  { generatorResult.value = candidate; return; }
}

function OpexAsyncRailOriginSitable(generatorResult, tile, cargo, coverage, wantProduction)
{
  local catchmentWorkCount = 0;
  /* Marge historique de trois cases au-dela du captage ; aucune derivation
   * geometrique citee. */
  local radius = coverage + 3;
  for (local r = 0; r <= radius; r++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRailOriginSitable", "pax:RailOriginSitable", -1);
    }

    for (local dx = -r; dx <= r; dx++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRailOriginSitable", "pax:RailOriginSitable", -1);
    }

      for (local dy = -r; dy <= r; dy++) {
    if (++catchmentWorkCount % 32 == 0) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncRailOriginSitable", "pax:RailOriginSitable", -1);
    }
    }

        if (abs(dx) != r && abs(dy) != r) continue;
        local t = tile + AIMap.GetTileIndex(dx, dy);
        if (!AIMap.IsValidTile(t)) continue;
        if (AITile.IsWaterTile(t)) continue;
        if (AITile.IsStationTile(t) || AIRail.IsRailTile(t)) continue;
        local industry = AIIndustry.GetIndustryID(t);
        if (AIIndustry.IsValidIndustry(industry)) continue;
        local value = wantProduction
            ? AITile.GetCargoProduction(t, cargo, 1, 1, coverage)
            : AITile.GetCargoAcceptance(t, cargo, 1, 1, coverage);
        if (wantProduction ? (value > 0) : (value >= 8)) { generatorResult.value = true; return; }
      }
    }
  }
  { generatorResult.value = false; return; }
}

function OpexAsyncCatchmentMarkRect(generatorResult, catchmentWork, table, x0, y0, x1, y1, ratings)
{
  local catchmentWorkCount = 0;
  if (x0 < 1) x0 = 1;
  if (y0 < 1) y0 = 1;
  local width = AIMap.GetMapSizeX(), maxY = AIMap.GetMapSizeY() - 2;
  if (x1 > width - 2) x1 = width - 2;
  if (y1 > maxY) y1 = maxY;
  local pax, mail;
  if (ratings != null) { pax = ratings[0]; mail = ratings[1]; }
  /* Rectangle borne : meme index que GetTileIndex, sans appel par case. */
  for (local x = x0; x <= x1; x++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentMarkRect", "pax:CatchmentMarkRect", -1);
    }

    for (local y = y0; y <= y1; y++) {
    if (++catchmentWorkCount % 32 == 0) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentMarkRect", "pax:CatchmentMarkRect", -1);
    }
    }

      local key = x + y * width;
      if (ratings == null) {
        table.rawset(key, true);
      } else if (key in table) {
        local cur = table[key];
        if (pax > cur[0]) cur[0] = pax;
        if (mail > cur[1]) cur[1] = mail;
      } else {
        table.rawset(key, [pax, mail]);
      }
    }
  }
}

function OpexAsyncCatchmentRefreshCover(generatorResult, catchmentWork)
{
  local now = catchmentWork.now;
  local ym = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1;
  local cover = catchmentWork.cover;
  if (cover.ownMonth == ym) { generatorResult.value = cover; return; }
  cover.ownMonth = ym;
  if (DECISION_LOG && catchmentWork.diagnostics != null)
    catchmentWork.diagnostics.coverRebuilds++;
  cover.cache = {};
  cover.own = {};
  if (cover.advQuarter != ym / 3) {
    cover.advQuarter = ym / 3;
    cover.adv = {};
  }
  local pax = OpexCatchmentFindCargo(AICargo.CC_PASSENGERS);
  local mail = OpexCatchmentFindCargo(AICargo.CC_MAIL);
  local types = [AIStation.STATION_TRAIN, AIStation.STATION_AIRPORT, AIStation.STATION_BUS_STOP,
                 AIStation.STATION_TRUCK_STOP, AIStation.STATION_DOCK];
  foreach (st, sv in AIStationList(AIStation.STATION_ANY)) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
    }

    local ratings = [0, 0];
    if (pax != null && AIStation.HasCargoRating(st, pax)) ratings[0] = AIStation.GetCargoRating(st, pax);
    if (mail != null && AIStation.HasCargoRating(st, mail)) ratings[1] = AIStation.GetCargoRating(st, mail);
    foreach (type in types) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
    }

      if (!AIStation.HasStationType(st, type)) continue;
      local x0 = 99999, y0 = 99999, x1 = -1, y1 = -1, r = 0;
      foreach (tile, tv in AITileList_StationType(st, type)) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
    }

        local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
        if (x < x0) x0 = x;
        if (y < y0) y0 = y;
        if (x > x1) x1 = x;
        if (y > y1) y1 = y;
        if (r == 0) r = OpexCatchmentStationRadius(tile);
      }
      if (x1 >= 0) {
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentMarkRect(childResultBox, catchmentWork, cover.own, x0 - r, y0 - r, x1 + r, y1 + r, ratings);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    }
    }
  }
  { generatorResult.value = cover; return; }
}

function OpexAsyncCatchmentRivalsAround(generatorResult, catchmentWork, cover, center, radius)
{
  if (center in cover.adv) { generatorResult.value = cover.adv[center]; return; }
  local table = {};
  local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local cx = AIMap.GetTileX(center), cy = AIMap.GetTileY(center);
  local w = radius + CATCHMENT_RIVAL_MAX_RADIUS;
  local tiles = AITileList();
  local mx = AIMap.GetMapSizeX() - 2, my = AIMap.GetMapSizeY() - 2;
  tiles.AddRectangle(AIMap.GetTileIndex(cx - w < 1 ? 1 : cx - w, cy - w < 1 ? 1 : cy - w),
      AIMap.GetTileIndex(cx + w > mx ? mx : cx + w, cy + w > my ? my : cy + w));
  tiles.Valuate(AITile.IsStationTile);
  tiles.KeepValue(1);
  foreach (tile, tv in tiles) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRivalsAround", "pax:CatchmentRivalsAround", -1);
    }

    if (AITile.GetOwner(tile) == me) continue;
    if (!AIRail.IsRailStationTile(tile) && !AIAirport.IsAirportTile(tile)
        && !AIRoad.IsRoadStationTile(tile) && !AIMarine.IsDockTile(tile)) continue;
    local r = OpexCatchmentStationRadius(tile);
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    {
    local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentMarkRect(childResultBox, catchmentWork, table, x - r > cx - radius ? x - r : cx - radius,
        y - r > cy - radius ? y - r : cy - radius,
        x + r < cx + radius ? x + r : cx + radius,
        y + r < cy + radius ? y + r : cy + radius, null);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    }
  }
  cover.adv.rawset(center, table);
  { generatorResult.value = table; return; }
}

function OpexAsyncCatchmentCoverage(generatorResult, catchmentWork, center, cargo, radius)
{
  local catchmentWorkCount = 0;
  local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentRefreshCover(childResultBox, catchmentWork);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    local cover = childResultBox.value;
  local key = center + "|" + cargo + "|" + radius;
  if (key in cover.cache) { generatorResult.value = cover.cache[key]; return; }
  local adv;
  { local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentRivalsAround(childResultBox, catchmentWork, cover, center, radius);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    adv = childResultBox.value; }
  local ci = AICargo.HasCargoClass(cargo, AICargo.CC_MAIL) ? 1 : 0;
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local width = AIMap.GetMapSizeX(), maxY = AIMap.GetMapSizeY() - 2;
  local maxX = width - 2;
  local own = cover.own;
  local res = { prod = 0, own = 0, adv = 0, ownRating = 0 };
  for (local x = cx - radius; x <= cx + radius; x++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentCoverage", "pax:CatchmentCoverage", -1);
    }

    for (local y = cy - radius; y <= cy + radius; y++) {
    if (++catchmentWorkCount % 32 == 0) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null; // ASYNC_CHECKPOINT
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentCoverage", "pax:CatchmentCoverage", -1);
    }
    }

      if (x < 1 || y < 1 || x > maxX || y > maxY) continue;
      local tile = x + y * width;
      if (AITile.GetCargoProduction(tile, cargo, 1, 1, 0) <= 0) continue;
      res.prod++;
      if (tile in own) {
        res.own++;
        local r = own[tile][ci];
        if (r > res.ownRating) res.ownRating = r;
      } else if (tile in adv) {
        res.adv++;
      }
    }
  }
  cover.cache.rawset(key, res);
  { generatorResult.value = res; return; }
}

function OpexAsyncCatchmentGainPct(generatorResult, catchmentWork, center, cargo, radius, rn)
{
  if (center == null || center < 0 || rn <= 0) { generatorResult.value = 100; return; }
  local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentCoverage(childResultBox, catchmentWork, center, cargo, radius);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    local c = childResultBox.value;
  if (c.prod <= 0) { generatorResult.value = 100; return; }
  local rnf = rn.tofloat();
  local ro = c.ownRating.tofloat();
  local best = rnf > ro ? rnf : ro;
  local free = (c.prod - c.own - c.adv).tofloat();
  { generatorResult.value = (100.0 * (free * rnf + c.own * (best - ro) + c.adv * rnf * 0.5) / (c.prod * rnf)).tointeger(); return; }
}

function OpexAsyncCatchmentEndPct(generatorResult, catchmentWork, center, cargo, radius)
{
  { local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentGainPct(childResultBox, catchmentWork, center, cargo, radius, CATCHMENT_REF_RATING);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    generatorResult.value = childResultBox.value; return; }
}

function OpexAsyncCatchmentScaleDemand(generatorResult, catchmentWork, srcTile, dstTile, cargo, monthly)
{
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local originGainPct, destinationGainPct;
  { local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentEndPct(childResultBox, catchmentWork, srcTile, cargo, radius);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    originGainPct = childResultBox.value; }
  { local childResultBox = { value = null };
    local childGenerator = OpexAsyncCatchmentEndPct(childResultBox, catchmentWork, dstTile, cargo, radius);
    while (childGenerator.getstatus() != "dead") {
      resume childGenerator;
      if (childGenerator.getstatus() != "dead") yield null; // ASYNC_CHECKPOINT
    }
    destinationGainPct = childResultBox.value; }
  local pct = (originGainPct + destinationGainPct) / 2;
  if (pct >= 100) { generatorResult.value = monthly; return; }
  { generatorResult.value = (monthly * pct) / 100; return; }
}

function OpexAsyncRoadSoloPaxCandidates(catalog, lines, out, stats,
                                      abandonedPairs = null, targetKind = null, targetId = -1)
{
  if (!ROAD_SOLO_PAX_ENABLED || (targetKind != null && targetKind != "town")) return;
  local cargo = catalog.paxCargo;
  if (cargo < 0 || !(cargo in catalog.roadEngineByCargo)) return;
  local towns = catalog.towns;
  local ranked = [];
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  foreach (i, town in towns) {
    yield null; // ASYNC_CHECKPOINT
    if ((!ROAD_BUS_NATIVE_SITES && OpexTownBusPaxServed(lines, town.id))
        || OpexTownRoadLineCount(lines, town.tile) >= 4) continue;
    if (ROAD_BUS_NATIVE_SITES) {
      foreach (site in OpexBusDistrictSites(town, cargo, coverage))
        ranked.append({ index = i, id = town.id, site = site, captured = site.monthly, totalMonthly = site.monthly });
    } else {
      local monthly = AITown.GetLastMonthProduction(town.id, cargo);
      if (monthly <= 0 && town.pop > 0) monthly = (town.pop * 15) / 100;
      if (monthly <= 0) continue;
      local houses = ("houses" in town && town.houses > 0) ? town.houses : (town.pop / 25);
      if (houses < 1) houses = 1;
      /* Meme estimation prudente du captage que le generateur de bus
       * une dizaine de maisons dans le rayon de l'arret, au plus 86 % du flux.
       * Le site reel devra encore etre valide par le constructeur. */
      local pct = (10 * 100) / houses;
      if (pct > 86) pct = 86;
      if (pct < 1) pct = 1;
      local captured = (monthly * pct) / 100;
      if (captured < 1) continue;
      ranked.append({ index = i, id = town.id, site = null, captured = captured, totalMonthly = monthly });
    }
  }
  ranked.sort(OpexRoadCompareCapturedDemand);
  local n = ranked.len();
  if (n > 40) n = 40;
  local examined = 0;
  local positive = 0;
  local paxMinScored = 0;
  local paxMinPenalized = 0;
  local paxMinLost = 0;
  for (local a = 0; a < n; a++) {
    yield null; // ASYNC_CHECKPOINT
    local found = 0;
    for (local b = a + 1; b < n && found < 12; b++) {
    yield null; // ASYNC_CHECKPOINT
      local src = ranked[a];
      local dst = ranked[b];
      if (targetKind == "town" && targetId >= 0
          && src.id != targetId && dst.id != targetId) continue;
      examined++;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
      local townA = towns[src.index];
      local townB = towns[dst.index];
      if (src.id == dst.id) continue;
      local tileA = ROAD_BUS_NATIVE_SITES ? src.site.tile : townA.tile;
      local tileB = ROAD_BUS_NATIVE_SITES ? dst.site.tile : townB.tile;
      if (OpexRoadPairServed(lines, tileA, tileB)) continue;
      local distance = AIMap.DistanceManhattan(tileA, tileB);
      if (ROAD_ONLY && distance < 64) continue;
      if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
      if (abandonedPairs != null) {
        local idA = src.id;
        local idB = dst.id;
        if (idA > idB) { local swapId = idA; idA = idB; idB = swapId; }
        local pairKey = "pax|" + cargo + "|" + idA + "|" + idB;
        if (!ROAD_BUS_NATIVE_SITES && pairKey in abandonedPairs) continue;
      }
      stats.pairsInBand++;
      local monthly = ROAD_BUS_NATIVE_SITES
          ? (src.captured + dst.captured)
          : (src.captured + dst.captured);
      /* La demande est la somme des deux captages. L'ancienne interpolation
       * pax_min vers 2*min n'existe plus et n'est plus un reglage. */
      local candidate = OpexMakeRoadCandidate(catalog, "pax", cargo, tileA,
          tileB, src.id, dst.id, distance, monthly, stats, false,
          0);
      if (candidate != null) {
        if (ROAD_BUS_NATIVE_SITES && src.site != null && dst.site != null) {
          candidate.siteA <- src.site;
          candidate.siteB <- dst.site;
          candidate.nativeBusSite <- true;
          if (abandonedPairs != null && OpexAbandonedPairKey(candidate) in abandonedPairs) continue;
          if (DECISION_LOG) OpexDecide("BUS_DISTRICT_CAND", "town_a=" + src.id
              + " town_b=" + dst.id + " site_a=" + tileA + " site_b=" + tileB
              + " distance=" + distance + " monthly=" + monthly
              + " profit=" + candidate.profitAnnual + " roi=" + candidate.roi);
        }
        out.append(candidate);
        positive++;
        found++;
      }
    }
  }
  if (DECISION_LOG) {
    OpexDecide("ROAD100_PAX_GEN", "towns=" + n + " examined=" + examined
        + " positive=" + positive + " kept_total=" + out.len());
  }
}
