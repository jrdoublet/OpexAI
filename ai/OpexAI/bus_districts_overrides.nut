// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* ROAD1Y-B2 lazy overrides. Only loaded when a B2 setting is enabled.
 * Each enabled setting replaces its corresponding ordinary function bodies. */

if (ROAD1Y_PAX_SITES) {
function OpexRoadBusSiteStillBuildable(site)
{
  if (site == null || !("tile" in site) || !("front" in site)) return false;
  if (!AIMap.IsValidTile(site.tile) || !AIMap.IsValidTile(site.front)) return false;
  if (AITile.IsStationTile(site.tile) || AIRoad.IsRoadDepotTile(site.tile)) return false;
  local liveBusStops = OpexRoadOurBusTiles();
  if (OpexRoad100CatchmentOverlaps(site.tile, liveBusStops,
      AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP))) return false;
  local isDriveThrough = ("driveThrough" in site) && site.driveThrough;
  local ok = false;
  {
    local test = AITestMode();
    if (isDriveThrough) {
      ok = AIRoad.IsRoadTile(site.tile) && AIRoad.IsRoadTile(site.front)
          && AIRoad.AreRoadTilesConnected(site.tile, site.front)
          && AIRoad.BuildDriveThroughRoadStation(site.tile, site.front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
    } else {
      ok = (AIRoad.IsRoadTile(site.front) || AITile.IsBuildable(site.front))
          && AIRoad.BuildRoad(site.front, site.tile)
          && AIRoad.BuildRoadStation(site.tile, site.front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
    }
  }
  return ok;
}
}

if (ROAD1Y_PAX_SITES) {
function OpexRoadPlanPaxVoirie(candidate, catalog = null)
{
  local stop = OpexRoadStopKind(candidate.cargo);
  if (stop.vehType != AIRoad.ROADVEHTYPE_BUS) return null;
  local coverage = AIStation.GetCoverageRadius(stop.stationType);
  local exclude = OpexRoadOurBusTiles();
  if (("existingStops" in candidate) && candidate.existingStops != null) {
    foreach (t in candidate.existingStops) exclude.append(t);
  }
  local sitesA = null, sitesB = null;
  if (ROAD1Y_PAX_SITES && ("road1yBusSite" in candidate)) {
    if (!candidate.siteA.driveThrough || !candidate.siteB.driveThrough) return null;
    if (!OpexRoadBusSiteStillBuildable(candidate.siteA)
        || !OpexRoadBusSiteStillBuildable(candidate.siteB)) return null;
    sitesA = [candidate.siteA]; sitesB = [candidate.siteB];
  } else {
  sitesA = OpexRoadPaxVoirieSites(candidate.src, candidate.srcTown, candidate.cargo,
                                        stop.vehType, coverage, candidate.dst, true, exclude);
  if (sitesA.len() == 0) {
    if (DECISION_LOG) OpexDecide("VOIRIE_PLAN", "fail=SITEA srcTown=" + candidate.srcTown
                                 + " dstTown=" + candidate.dstTown);
    return null;
  }
  sitesB = OpexRoadPaxVoirieSites(candidate.dst, candidate.dstTown, candidate.cargo,
                                        stop.vehType, coverage, candidate.src, true, exclude);
  if (sitesB.len() == 0) {
    if (DECISION_LOG) OpexDecide("VOIRIE_PLAN", "fail=SITEB srcTown=" + candidate.srcTown + " dstTown=" + candidate.dstTown
                                 + " nA=" + sitesA.len());
    return null;
  }
  }
  local minPair = ROAD_PAX_VOIRIE_MIN_PAIR;
  local pairs = [];
  local nClose = 0;
  foreach (siteA in sitesA) {
    foreach (siteB in sitesB) {
      if (siteA.tile == siteB.tile) continue;
      local d = AIMap.DistanceManhattan(siteA.tile, siteB.tile);
      if (d < minPair) { nClose++; continue; }
      pairs.append({ a = siteA, b = siteB, d = d });
    }
  }
  pairs.sort(OpexBusDistrictSortDistance);
  local nBfs = 0;
  local nBfsNoDepot = 0;
  local nL = 0;
  local nLNoDepot = 0;
  local nAStar = 0;
  foreach (pair in pairs) {
    local siteA = pair.a;
    local siteB = pair.b;
    local trace = OpexRoadBfsPath(siteA.tile, siteB.tile, ROAD_MAX_TRACE_TILES, siteA.front, siteB.front);
    local via = "L";
    local depot = null;
    if (trace != null) {
      nBfs++;
      depot = OpexRoadFindDepot(trace, siteA, siteB, true);
      if (depot == null) nBfsNoDepot++;
    }
    if (depot == null) {
      trace = null;
      local axisH = AIMap.GetTileX(siteA.front) != AIMap.GetTileX(siteA.tile);
      for (local k = 0; k < 2; k++) {
        local firstH = (k == 0) ? axisH : !axisH;
        local dx = AIMap.GetTileX(siteB.tile) - AIMap.GetTileX(siteA.tile);
        local dy = AIMap.GetTileY(siteB.tile) - AIMap.GetTileY(siteA.tile);
        /* Premier pas reel du L : s'il est perpendiculaire a l'axe DT, le bus ne sort pas. */
        local firstIsH = firstH ? (dx != 0) : (dy == 0);
        if (firstIsH != axisH) continue;
        local l = OpexRoadTrace(siteA.tile, siteB.tile, firstH);
        if (l.len() == 0 || l.len() > ROAD_MAX_TRACE_TILES) continue;
        if (!OpexRoadTraceBuildable(l)) continue;
        nL++;
        local dpt = OpexRoadFindDepot(l, siteA, siteB, true);
        if (dpt == null) { nLNoDepot++; continue; }
        trace = l;
        depot = dpt;
        break;
      }
    } else {
      via = "BFS";
    }
    /* ROAD1Y-K : dernier recours a la construction, une fois par plan. */
    if ((trace == null || depot == null) && ROAD_ONLY_STARTED
        && ("road1yBusSite" in candidate) && nAStar == 0) {
      nAStar++;
      trace = OpexRoad1yAStarTrace(siteA, siteB, ROAD_MAX_TRACE_TILES + 64);
      depot = trace != null ? OpexRoadFindDepot(trace, siteA, siteB, true) : null;
      if (depot != null) via = "ASTAR";
    }
    if (trace == null || depot == null) continue;
    if (DECISION_LOG) {
      OpexDecide("VOIRIE_PLAN", "ok=1 via=" + via + " d=" + pair.d
                 + " route=" + (trace.len() > 0 ? trace.len() : 1)
                 + " nA=" + sitesA.len() + " nB=" + sitesB.len()
                 + " nClose=" + nClose);
    }
    return { stopA = siteA, stopB = siteB, trace = trace, depot = depot,
             stationType = stop.stationType, vehType = stop.vehType,
             routeDistance = trace.len() > 0 ? trace.len() : 1,
             shape = 0, trials = 1, driveThrough = true };
  }
  /* ROAD100-13 : filet opt-in UNIQUEMENT apres l'echec de tous les plans BFS/L.
   * Ne jamais supplanter un trace historique viable, meme non rentable.
   * Les variantes 2..9 ont deux virages plats verifies par OpexRoadTraceMulti.
   * Deux couples et 250k opcodes supplementaires au maximum (borne souple :
   * une tentative indivisible peut terminer au-dela du seuil). */
  if (DECISION_LOG) {
    local minD = (pairs.len() > 0) ? pairs[0].d : -1;
    OpexDecide("VOIRIE_PLAN", "fail=" +
               ((nBfs == 0 && nL == 0) ? "NO_PATH" : "DEPOT")
               + " nA=" + sitesA.len() + " nB=" + sitesB.len()
               + " nPairs=" + pairs.len() + " minD=" + minD + " nClose=" + nClose
               + " nBfs=" + nBfs + " nBfsNoDepot=" + nBfsNoDepot
               + " nL=" + nL + " nLNoDepot=" + nLNoDepot);
  }
  return null;
}
}

if (ROAD1Y_PAX_SITES) {
function OpexRoad100SoloPaxCandidates(catalog, lines, out, stats,
                                      abandonedPairs = null, targetKind = null, targetId = -1)
{
  if (!ROAD100_SOLO_PAX || (targetKind != null && targetKind != "town")) return;
  local cargo = catalog.paxCargo;
  if (cargo < 0 || !(cargo in catalog.roadEngineByCargo)) return;
  local towns = catalog.towns;
  local ranked = [];
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  foreach (i, town in towns) {
    if ((!ROAD1Y_PAX_SITES && OpexTownBusPaxServed(lines, town.id))
        || OpexTownRoadLineCount(lines, town.tile) >= 4) continue;
    if (ROAD1Y_PAX_SITES) {
      foreach (site in OpexBusDistrictSites(town, cargo, coverage))
        ranked.append({ index = i, id = town.id, site = site, captured = site.monthly, totalMonthly = site.monthly });
    } else {
      local monthly = AITown.GetLastMonthProduction(town.id, cargo);
      if (monthly <= 0 && town.pop > 0) monthly = (town.pop * 15) / 100;
      if (monthly <= 0) continue;
      local houses = ("houses" in town && town.houses > 0) ? town.houses : (town.pop / 25);
      if (houses < 1) houses = 1;
      /* Meme capture prudente que le generateur de bus historique V231 :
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
  ranked.sort(OpexRoad100SortTownDemand);
  local n = ranked.len();
  if (n > 40) n = 40;
  local examined = 0;
  local positive = 0;
  local paxMinScored = 0;
  local paxMinPenalized = 0;
  local paxMinLost = 0;
  for (local a = 0; a < n; a++) {
    local found = 0;
    for (local b = a + 1; b < n && found < 12; b++) {
      local src = ranked[a];
      local dst = ranked[b];
      if (targetKind == "town" && targetId >= 0
          && src.id != targetId && dst.id != targetId) continue;
      examined++;
      if (C69_BOTTLENECK_PROBE) OpexC73RecordExamined("road", 1);
      local townA = towns[src.index];
      local townB = towns[dst.index];
      if (src.id == dst.id) continue;
      local tileA = ROAD1Y_PAX_SITES ? src.site.tile : townA.tile;
      local tileB = ROAD1Y_PAX_SITES ? dst.site.tile : townB.tile;
      if (OpexRoadPairServed(lines, tileA, tileB)) continue;
      local distance = AIMap.DistanceManhattan(tileA, tileB);
      if (ROAD_ONLY && distance < 64) continue;
      if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
      if (abandonedPairs != null) {
        local idA = src.id;
        local idB = dst.id;
        if (idA > idB) { local swapId = idA; idA = idB; idB = swapId; }
        local pairKey = "pax|" + cargo + "|" + idA + "|" + idB;
        if (!ROAD1Y_PAX_SITES && pairKey in abandonedPairs) continue;
      }
      stats.pairsInBand++;
      local monthly = ROAD1Y_PAX_SITES
          ? (src.captured + dst.captured)
          : (src.captured + dst.captured);
      /* La demande est la somme des deux captages. L'ancienne interpolation
       * pax_min vers 2*min n'existe plus et n'est plus un reglage. */
      local candidate = OpexMakeRoadCandidate(catalog, "pax", cargo, tileA,
          tileB, src.id, dst.id, distance, monthly, stats, false,
          0);
      if (candidate != null) {
        if (ROAD1Y_PAX_SITES && src.site != null && dst.site != null) {
          candidate.siteA <- src.site;
          candidate.siteB <- dst.site;
          candidate.road1yBusSite <- true;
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
}

if (ROAD1Y_PAX_SITES) {
function OpexAbandonedPairKey(candidate)
{
  if (ROAD1Y_PAX_SITES && ("road1yBusSite" in candidate)) {
    local a = candidate.siteA.tile, b = candidate.siteB.tile;
    return "bus_district|" + candidate.cargo + "|" + (a < b ? a : b) + "|" + (a < b ? b : a);
  }

  if (("isSubsidy" in candidate) && candidate.isSubsidy) {
    return "subsidy|" + candidate.subsidyId;
  }
  local src = candidate.src;
  local dst = candidate.dst;
  if (candidate.kind == "pax") {
    /* catalog.nut garde AITown.GetLocation(t), donc GetClosestTown retrouve ici t a distance 0. */
    src = AITile.GetClosestTown(candidate.src);
    dst = AITile.GetClosestTown(candidate.dst);
    if (src > dst) {
      local swap = src;
      src = dst;
      dst = swap;
    }
  } else if (candidate.kind == "freight") {
    src = AIIndustry.GetIndustryID(candidate.src);
    dst = AIIndustry.GetIndustryID(candidate.dst);
    /* G9S1 : Pour du fret vers une ville, GetIndustryID retourne -1 (invalide).
     * La cle devenait freight|cargo|sourceId|-1, partagee par TOUTES les villes du
     * meme producteur/cargo : un seul echec bannissait la famille entiere pendant
     * au moins un an. On utilise dstTown (pose par les generateurs) prefixe "t"
     * pour distinguer ville/industrie sans collision d'identifiants. */
    /* EB-10 (adopte le 20/11/2026) : GetIndustryID rend INVALID_INDUSTRY (65535), pas -1 ;
     * toute extremite qui n'est pas une industrie valide prend la ville du generateur. */
    if (("dstTown" in candidate) && candidate.dstTown >= 0 && !AIIndustry.IsValidIndustry(dst)) dst = "t" + candidate.dstTown;
    if (("srcTown" in candidate) && candidate.srcTown >= 0 && !AIIndustry.IsValidIndustry(src)) src = "t" + candidate.srcTown;
  }
  return candidate.kind + "|" + candidate.cargo + "|" + src + "|" + dst;
}
}

if (ROAD1Y_PAX_SITES) {
function OpexCandidateStillValid(p, lines, abandonedPairs = null)
{
  if (p == null) return false;
  local mode = p.mode;

  /* 0. Candidat abandonne (echec de trace ou depot) */
  if (OpexCandidateIsAbandoned(p, abandonedPairs)) return false;

  if (mode == "road" && ("payload" in p) && p.payload != null &&
      ("isRoadExtension" in p.payload) && p.payload.isRoadExtension) {
    return false;
  }

  /* 1. Doublon exact avec une ligne deja batie */
  foreach (line in lines) {
    if (("cargo" in line) && line.cargo == p.cargo &&
        ("originA" in line) && ("originB" in line) &&
        ((line.originA == p.src && line.originB == p.dst) ||
         (line.originA == p.dst && line.originB == p.src))) {
      return false;
    }
  }

  /* 2. Mode route */
  if (mode == "road") {
    local isSubsidy = (("payload" in p) && p.payload != null &&
                       ("isSubsidy" in p.payload) && p.payload.isSubsidy);
    if (isSubsidy) {
      local subId = p.payload.subsidyId;
      if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)) return false;
      local today = AIDate.GetCurrentDate();
      local oneWay = ("oneWayDays" in p.payload) ? p.payload.oneWayDays : -1;
      local chantier = ("chantierDays" in p.payload) ? p.payload.chantierDays : OpexSubsidyChantierDays(oneWay);
      if (AISubsidy.GetExpireDate(subId) - today < chantier) return false;
      return true;
    }

    if (p.kind == "pax" && !(ROAD1Y_PAX_SITES && ("road1yBusSite" in p.payload))) {
      local endpoints = OpexGetCandidateTownEndpoints(p.payload);
      if ((endpoints.srcTown >= 0 && OpexTownBusPaxServed(lines, endpoints.srcTown)) ||
          (endpoints.dstTown >= 0 && OpexTownBusPaxServed(lines, endpoints.dstTown))) return false;
    }
      if (p.kind == "pax") {
        local srcServed = OpexOriginServed(lines, p.src, true);
        local dstServed = OpexOriginServed(lines, p.dst, true);
        local isOriginBlocked = srcServed || dstServed;

        if (C55_PAX_TRACE_PROBE) {
          OpexC55PaxTraceObserveRevalidated(isOriginBlocked);
        }

          if (C55_ORIGIN_RELAX_PROBE) {
            OpexC55OriginRelaxObserve("pax", lines, p.src, p.dst, srcServed, dstServed);
          }
          if (isOriginBlocked) return false;
          if (OpexRoadPairServed(lines, p.src, p.dst)) return false;
      } else {
        /* Fret routier : exclusivite d'origine historique (C55_FREIGHT_ORIGIN_RELAX fige a false). */
        if (C55_ORIGIN_RELAX_PROBE) {
          local srcServed = OpexOriginServed(lines, p.src, true);
          local dstServed = OpexOriginServed(lines, p.dst, true);
          OpexC55OriginRelaxObserve("freight", lines, p.src, p.dst, srcServed, dstServed);
          if (srcServed || dstServed) return false;
        } else {
          if (OpexOriginServed(lines, p.src, true)) return false;
          if (OpexOriginServed(lines, p.dst, true)) return false;
        }
      local towns = OpexGetCandidateTownEndpoints(p);
      if (C60_TOWN_RATING_PROBE) {
        if (towns.srcTown >= 0) OpexC60ObserveTownRating("road", "incremental_valid", towns.srcTown);
        if (towns.dstTown >= 0) OpexC60ObserveTownRating("road", "incremental_valid", towns.dstTown);
      }
    }
    return true;
  }

  /* 3. Mode rail : les deux extremites servies excluent la ligne */
  if (mode == "rail") {
    local towns = OpexGetCandidateTownEndpoints(p);
    if (C60_TOWN_RATING_PROBE) {
      if (towns.srcTown >= 0) OpexC60ObserveTownRating("rail", "incremental_valid", towns.srcTown);
      if (towns.dstTown >= 0) OpexC60ObserveTownRating("rail", "incremental_valid", towns.dstTown);
    }
    /* v233l_dest_shared : un candidat V233L garde sa ville desservie (gare B posee par l'entonnoir). */
    if (OpexOriginServed(lines, p.src, false) && OpexOriginServed(lines, p.dst, false)
        && !OpexV233LDestSharedCandidate(p)) {
      return false;
    }
    return true;
  }

  /* 4. Mode aerien : validite du plan de lot et constructibilite des sites */
  if (mode == "air") {
    local plan = p.payload;
    if (plan == null) return false;
    if (C60_TOWN_RATING_PROBE) {
      if (("siteA" in plan) && ("town" in plan.siteA)) OpexC60ObserveTownRating("air", "incremental_valid", plan.siteA.town.id);
      if ("siteB" in plan && ("town" in plan.siteB)) OpexC60ObserveTownRating("air", "incremental_valid", plan.siteB.town.id);
    }
    if (!OpexAirBatchPlanStillLive(plan, lines)) return false;
    if (!OpexAirBatchSiteStillBuildable(plan.siteA, plan.airport, plan.plane,
                                         ("reuseA" in plan) && plan.reuseA)) {
      return false;
    }
    if (!OpexAirBatchSiteStillBuildable(plan.siteB, plan.airport, plan.plane,
                                         ("reuseB" in plan) && plan.reuseB)) {
      return false;
    }
    return true;
  }

  /* 5. Mode maritime : dock constructible */
  if (mode == "water") {
    local plan = p.payload;
    if (plan == null || !("siteA" in plan) || !("siteB" in plan)) return false;
    if (!OpexWaterBatchSiteStillBuildable(plan.siteA) ||
        !OpexWaterBatchSiteStillBuildable(plan.siteB)) {
      return false;
    }
    return true;
  }

  return true;
}
}

if (ROAD1Y_PAX_SITES) {
function OpexCandidateStillValidIndexed(p, lines, abandonedPairs, ctx)
{
  if (p == null) return false;
  local mode = p.mode;

  /* 0. Candidat abandonne (echec de trace ou depot) */
  if (OpexCandidateIsAbandoned(p, abandonedPairs)) return false;

  if (mode == "road" && ("payload" in p) && p.payload != null &&
      ("isRoadExtension" in p.payload) && p.payload.isRoadExtension) {
    return false;
  }

  /* 1. Doublon exact avec une ligne deja batie */
  if (("cargo" in p) && ("src" in p) && ("dst" in p)) {
    local dupKey = p.cargo + "|" + p.src + "|" + p.dst;
    if (dupKey in ctx.exactLines) return false;
  }

  /* 2. Mode route */
  if (mode == "road") {
    local isSubsidy = (("payload" in p) && p.payload != null &&
                       ("isSubsidy" in p.payload) && p.payload.isSubsidy);
    if (isSubsidy) {
      local subId = p.payload.subsidyId;
      if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)) return false;
      local today = AIDate.GetCurrentDate();
      local oneWay = ("oneWayDays" in p.payload) ? p.payload.oneWayDays : -1;
      local chantier = ("chantierDays" in p.payload) ? p.payload.chantierDays : OpexSubsidyChantierDays(oneWay);
      if (AISubsidy.GetExpireDate(subId) - today < chantier) return false;
      return true;
    }

    if (p.kind == "pax" && !(ROAD1Y_PAX_SITES && ("road1yBusSite" in p.payload))) {
      local endpoints = OpexGetCandidateTownEndpoints(p.payload);
      if ((endpoints.srcTown >= 0 && (endpoints.srcTown in ctx.townBusPaxServed)) ||
          (endpoints.dstTown >= 0 && (endpoints.dstTown in ctx.townBusPaxServed))) return false;
    }
    if (p.kind == "pax") {
      local srcServed = (p.src in ctx.servedWithRoad);
      local dstServed = (p.dst in ctx.servedWithRoad);
      local isOriginBlocked = srcServed || dstServed;

      if (C55_PAX_TRACE_PROBE) {
        OpexC55PaxTraceObserveRevalidated(isOriginBlocked);
      }

      if (C55_ORIGIN_RELAX_PROBE) {
        OpexC55OriginRelaxObserve("pax", lines, p.src, p.dst, srcServed, dstServed);
      }
      if (isOriginBlocked) return false;
      if (OpexRoadPairServed(lines, p.src, p.dst)) return false;
    } else {
      /* Fret routier : exclusivite d'origine historique (C55_FREIGHT_ORIGIN_RELAX fige a false). */
      if (C55_ORIGIN_RELAX_PROBE) {
        local srcServed = (p.src in ctx.servedWithRoad);
        local dstServed = (p.dst in ctx.servedWithRoad);
        OpexC55OriginRelaxObserve("freight", lines, p.src, p.dst, srcServed, dstServed);
        if (srcServed || dstServed) return false;
      } else {
        if (p.src in ctx.servedWithRoad) return false;
        if (p.dst in ctx.servedWithRoad) return false;
      }
      local towns = OpexGetCandidateTownEndpoints(p);
      if (C60_TOWN_RATING_PROBE) {
        if (towns.srcTown >= 0) OpexC60ObserveTownRating("road", "incremental_valid", towns.srcTown);
        if (towns.dstTown >= 0) OpexC60ObserveTownRating("road", "incremental_valid", towns.dstTown);
      }
    }
    return true;
  }

  /* 3. Mode rail : les deux extremites servies excluent la ligne */
  if (mode == "rail") {
    local towns = OpexGetCandidateTownEndpoints(p);
    if (C60_TOWN_RATING_PROBE) {
      if (towns.srcTown >= 0) OpexC60ObserveTownRating("rail", "incremental_valid", towns.srcTown);
      if (towns.dstTown >= 0) OpexC60ObserveTownRating("rail", "incremental_valid", towns.dstTown);
    }
    /* v233l_dest_shared : un candidat V233L garde sa ville desservie (gare B posee par l'entonnoir). */
    if ((p.src in ctx.servedRailOnly) && (p.dst in ctx.servedRailOnly)
        && !OpexV233LDestSharedCandidate(p)) {
      return false;
    }
    return true;
  }

  /* 4. Mode aerien : validite du plan de lot et constructibilite des sites */
  if (mode == "air") {
    local plan = p.payload;
    if (plan == null) return false;
    if (C60_TOWN_RATING_PROBE) {
      if (("siteA" in plan) && ("town" in plan.siteA)) OpexC60ObserveTownRating("air", "incremental_valid", plan.siteA.town.id);
      if ("siteB" in plan && ("town" in plan.siteB)) OpexC60ObserveTownRating("air", "incremental_valid", plan.siteB.town.id);
    }
    if (!OpexAirBatchPlanStillLiveIndexed(plan, lines, ctx)) return false;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    if (!OpexAirSiteStillBuildableIndexed(plan.siteA, plan.airport, plan.plane, reuseA, ctx)) {
      return false;
    }
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    if (!OpexAirSiteStillBuildableIndexed(plan.siteB, plan.airport, plan.plane, reuseB, ctx)) {
      return false;
    }
    return true;
  }

  /* 5. Mode maritime : dock constructible */
  if (mode == "water") {
    local plan = p.payload;
    if (plan == null || !("siteA" in plan) || !("siteB" in plan)) return false;
    if (!OpexWaterBatchSiteStillBuildable(plan.siteA) ||
        !OpexWaterBatchSiteStillBuildable(plan.siteB)) {
      return false;
    }
    return true;
  }

  return true;
}
}

if (ROAD1Y_PAX_SITES) {
function OpexAI::_tryBuildRoadProject(year, project, rank, passDiscards, anchor, yy)
{
  if (project == null) return { outcome = "no_candidate", discards = passDiscards };
  local i = rank;
      if (!ROAD_BUILD_ENABLED || this._catalog.roadType < 0) {
        if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = project.src, dst = project.dst, reason = "road_disabled", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      local candidate = project.payload;

      local isSubsidy = ("isSubsidy" in candidate) && candidate.isSubsidy;
      if (isSubsidy) {
        local subId = candidate.subsidyId;
        local today = AIDate.GetCurrentDate();
        local oneWay = ("oneWayDays" in candidate) ? candidate.oneWayDays : -1;
        // Au moment de la construction immediate, la latence d'attente de cycle de batch (30j) est deja ecoulee
        local chantier = ("chantierDays" in candidate)
            ? (candidate.chantierDays - 30) : (OpexSubsidyChantierDays(oneWay) - 30);
        if (chantier < 30) chantier = 30;
        if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)
            || (AISubsidy.GetExpireDate(subId) - today < chantier)) {
          if (DECISION_LOG) {
            OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road reason=subsidy_lost sub=" + subId);
          }
          if (this._activeSubsidies != null && (subId in this._activeSubsidies)) {
            delete this._activeSubsidies[subId];
          }
          this._purgeSubsidyFromProjects(subId);
          this._portfolioInvalidated = true;
          this._hadAbandonsThisPass = true;
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      local towns = OpexGetCandidateTownEndpoints(candidate);
      if (C60_TOWN_RATING_PROBE) {
        if (towns.srcTown >= 0) OpexC60ObserveTownRating("road", "build_precheck", towns.srcTown);
        if (towns.dstTown >= 0) OpexC60ObserveTownRating("road", "build_precheck", towns.dstTown);
      }
      if (candidate.kind == "pax") {
        /* Dernier verrou contre un candidat cache : des qu'une des communes a recu une ligne bus,
         * sa croissance passe exclusivement par une extension de cette ligne. */
        if (!(ROAD1Y_PAX_SITES && ("road1yBusSite" in candidate)) && ((towns.srcTown >= 0 && OpexTownBusPaxServed(this._lines, towns.srcTown)) ||
                (towns.dstTown >= 0 && OpexTownBusPaxServed(this._lines, towns.dstTown)))) {
          if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) {
            passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
                                  reason = "town_already_bus_served", extra = "" });
          }
          /* ROAD100-25b : le veto est fonde sur les lignes LIVE, pas sur une
           * faillite de la paire. Demander une reelection en fin de passe
           * (sans tombstone persistant ni faux bump de revision `lines`) :
           * le filtre LIVE de la selection retirera la tete perimee. */
          return { outcome = "rejected", discards = passDiscards };
        }
        local alreadyServed = OpexRoadPairServed(this._lines, candidate.src, candidate.dst);
        if (alreadyServed) {
          if (DECISION_LOG || C63_INVEST_PROBE
              || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "pair_already_served", extra = "" });
          local abandonedKey = OpexAbandonedPairKey(candidate);
          this._markPairAbandoned(abandonedKey);
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexTownRoadLineCount(this._lines, candidate.src) >= 4) {
          if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "town_road_line_cap", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexTownRoadLineCount(this._lines, candidate.dst) >= 4) {
          if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "town_road_line_cap", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
      } else {
        if (OpexOriginServed(this._lines, candidate.src, true)) {
          if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "src_origin_served", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexOriginServed(this._lines, candidate.dst, true)) {
          if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "dst_origin_served", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      local abandonedKey = OpexAbandonedPairKey(candidate);
      if ((abandonedKey in this._abandonedPairs)) {
        if (DECISION_LOG || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "abandoned_pair", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }

      local need = OpexEstimFinanceCapital("road", candidate.capital, candidate.distance,
          ("capitalIsActual" in candidate) && candidate.capitalIsActual,
          ("immobilise" in candidate) ? candidate.immobilise : 0);
      local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
      if (money < need) {
        if (C50_CHRONOLOGY_PROBE) this._logC50CashRefusal("road", i, candidate.capital, candidate.profitAnnual, candidate.roi, candidate.src, candidate.dst, need, money);
        if (DECISION_LOG || C63_INVEST_PROBE
            || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "insufficient_cash", extra = "need=" + need + " cash=" + money });
        return { outcome = "rejected", discards = passDiscards };
      }

      OpexSign(anchor, "IP|" + yy + "|R|" + project.budgetScore + "|" + project.opcodeScore);

      this._budget.begin();
      local planning = OpexRoadPlanFor(this._catalog, candidate);
      local planOps = this._budget.end("build_road_plans");
      local plan = planning.plan;
      local idx = this._nextLineId;
      if (plan == null) {
        if (C49_SCARCITY_LEDGER || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({
          rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
          reason = "plan_failed", detail = planning.reason, extra = ""
        });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=plan_failed detail=" + planning.reason);
        }
        local isAbandonable = true;
        if (isAbandonable) {
          this._markPairAbandoned(abandonedKey);
        }
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|" + planning.reason + "|0");
        OpexSign(anchor, "RB|" + yy + "|" + idx + "|1|" + planOps + "|0");
        return { outcome = "rejected", discards = passDiscards };
      }
      /* ROAD100-20e : eviter le second inventaire natif de quartiers si la
       * geometrie et le type routier n'ont PAS change depuis generation.
       * Le constructeur refait les AITest, la connectivite, la couverture
       * marginale et les controles de caisse APRES pose des racines.
       * Tout changement de facade ou de plan force la relecture complete. */
      local actualDist = AIMap.DistanceManhattan(plan.stopA.tile, plan.stopB.tile);
      if (actualDist < 1) actualDist = 1;
      local economics = OpexRoadLineEconomics(this._catalog, candidate.cargo, actualDist,
                                              candidate.monthly, candidate.engine, candidate.kind,
                                              plan.routeDistance,
                                              0);
      if (EQUIPMENT_ROI_PROBE) {
        OpexM3ProbeRoadEquipment(this._catalog, candidate, actualDist, plan.routeDistance,
                                 economics, "post_route");
      }
      if (economics == null || economics.profitAnnual <= 0) {
        if (C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "unprofitable_after_siting", extra = "" });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=unprofitable_after_siting");
        }
        this._markPairAbandoned(abandonedKey);
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|ECON|0");
        return { outcome = "rejected", discards = passDiscards };
      }
      /* ROAD100-5 : economie nette REVALIDEE apres selection des deux arrets
       * et du trajet, mais avant de construire la moindre tuile. */
      OpexApplyRoadEconomics(candidate, economics, actualDist);

      if (isSubsidy) {
        candidate.baseRevenueAnnual = economics.revenueAnnual;
        candidate.baseProfitAnnual = economics.profitAnnual;
        candidate.baseRoi = economics.roi;
        local mult = ("effectiveMultiplier" in candidate)
            ? candidate.effectiveMultiplier
            : (("subsidyMultiplier" in candidate) ? candidate.subsidyMultiplier : 1.0);
        local subRev = (economics.revenueAnnual * mult).tointeger();
        local subProfit = subRev - economics.runningAnnual - economics.amortAnnual;
        local freightBonus = ("freightBonus" in candidate) ? candidate.freightBonus : 100;
        local subRoi = (subProfit > 0 && candidate.capital > 0) ? (subProfit * 1000) / candidate.capital : 0;
        if (freightBonus != 100) subRoi = (subRoi * freightBonus) / 100;

        candidate.subsidyRevenueAnnual = subRev;
        candidate.subsidyProfitAnnual = subProfit;
        candidate.subsidyRoi = subRoi;

        // Le candidat actif utilise l'economie subventionnee pour sa premiere annee
        candidate.revenueAnnual = subRev;
        candidate.profitAnnual = subProfit;
        candidate.roi = subRoi;
      }
      if (isSubsidy) {
        local subId = candidate.subsidyId;
        if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)) {
          if (DECISION_LOG) {
            OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road reason=subsidy_lost_during_planning sub=" + subId);
          }
          if (this._activeSubsidies != null && (subId in this._activeSubsidies)) {
            delete this._activeSubsidies[subId];
          }
          this._purgeSubsidyFromProjects(subId);
          this._portfolioInvalidated = true;
          this._hadAbandonsThisPass = true;
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      if (ROAD_ONLY) plan.road1ySpreadLineId <- idx;
      local result = OpexBuildRoadRoute(this._catalog, this._budget, plan, candidate);

      if (C63_INVEST_PROBE) OpexC63RecordSpendResult("road", result, candidate.capital);
      OpexSign(anchor, "RB|" + yy + "|" + idx + "|1|" + planOps + "|" + result.opcodes);
      if (ROAD_COST_PROBE) {
        OpexSign(anchor, "RP|" + idx + "|" + result.plannedCapital + "|" + result.actualCost
                               + "|" + (result.ok ? result.vehicles.len() : 0));
      }
      if (!result.ok) {
        if (C49_SCARCITY_LEDGER || C63_INVEST_PROBE || MONTHLY_FUNNEL) passDiscards.append({
          rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
          reason = "build_failed", detail = result.reason, error = result.error, extra = ""
        });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=build_failed detail=" + result.reason + " error=" + result.error);
        }
        if (OpexBuildFailureIsAbandonable(result)) this._markPairAbandoned(abandonedKey);
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|" + result.reason + "|" + result.error);
        return { outcome = "rejected", discards = passDiscards };
      }

      if (DECISION_LOG) {
        foreach (d in passDiscards) {
          OpexDecide("PROJECT_DISCARD", "rank=" + d.rank + " mode=" + d.mode + " src=" + d.src + " dst=" + d.dst + " reason=" + d.reason + (d.extra != "" ? " " + d.extra : ""));
        }
        passDiscards = [];
        local cargoStr = AICargo.GetCargoLabel(candidate.cargo);
        local extraSub = (isSubsidy && ("baseProfitAnnual" in candidate))
            ? (" base_profit=" + candidate.baseProfitAnnual + " base_roi=" + candidate.baseRoi
               + " mult=" + candidate.subsidyMultiplier
               + (("subsidyDuration" in candidate) ? (" dur=" + candidate.subsidyDuration) : "")
               + (("slackDays" in candidate) ? (" slack=" + candidate.slackDays) : ""))
            : "";
        local fleetDiag = ("vehiclesForVolume" in candidate)
            ? (" raw_vehs=" + candidate.vehiclesForVolume
               + " berth_cap=" + (("roadBerthCapacity" in candidate) ? candidate.roadBerthCapacity
                                  : OpexRoadPhysicalVehicleCap(1, 1))
               + " fleet_cap=" + (("roadVehicleCap" in candidate) ? candidate.roadVehicleCap : candidate.trains)
               + " capped_vehs=" + candidate.trains)
            : "";
        OpexDecide("PROJECT_CHOSEN", "rank=" + i + " mode=road kind=" + candidate.kind + " cargo=" + cargoStr + " src=" + candidate.src + " dst=" + candidate.dst + " dist=" + candidate.distance + " cost=" + candidate.capital + " profit=" + candidate.profitAnnual + " roi=" + candidate.roi + fleetDiag + extraSub);
        OpexDecide("ROAD_BUILD", "line=" + idx + " src=" + candidate.src + " dst=" + candidate.dst + " cargo=" + cargoStr + " dist=" + candidate.distance + " profit=" + candidate.profitAnnual + " cost=" + result.cost + " vehicles=" + result.vehicles.len());
      }

      OpexSign(anchor, "OF|" + idx + "|" + candidate.revenueAnnual);
      OpexSign(anchor, "OJ|" + idx + "|" + candidate.runningAnnual);
      OpexSign(anchor, "OK|" + idx + "|" + candidate.amortAnnual);
      OpexSign(anchor, "OQ|" + idx + "|" + candidate.carried + "|" + candidate.trains);
      OpexSign(anchor, "OT|" + idx + "|" + candidate.oneWayDays + "|" + candidate.distance);
      OpexSign(anchor, "PK|" + idx + "|" + (candidate.kind == "pax" ? "P" : "F")
                               + "|" + candidate.monthly);
      OpexSign(anchor, "PC|" + idx + "|" + AICargo.GetCargoLabel(candidate.cargo));
      OpexSign(anchor, "PM|" + idx + "|R|" + candidate.distance + "|"
                               + AICargo.GetCargoLabel(candidate.cargo));
      OpexSign(anchor, "RC|" + yy + "|" + idx + "|1|" + result.cost
                               + "|" + result.vehicles.len());
      if (C56_TASK_TRACE) {
        OpexC56TaskLog("ROAD_BUILT", candidate.kind, "-",
                       "line=" + idx + " cost=" + candidate.capital + " dist=" + candidate.distance
                       + " veh=" + result.vehicles.len() + " profit=" + candidate.profitAnnual);
      }
      OpexAir0310InvalidateSiteValidity();
      this._lines.append({
        stationA = result.stopA, stationB = result.stopB,
        originA = candidate.src, originB = candidate.dst,
        cargo = candidate.cargo,
        predicted = candidate.profitAnnual, iterations = candidate.iterations,
        trains = result.vehicles.len(), trains0 = result.vehicles.len(), distance = candidate.distance, year = year,
        predRevenue = candidate.revenueAnnual, predRunning = candidate.runningAnnual,
        predAmort = candidate.amortAnnual, predCarried = candidate.carried,
        predVehiclesForVolume = ("vehiclesForVolume" in candidate) ? candidate.vehiclesForVolume : candidate.trains,
        predRoadBerthCapacity = ("roadBerthCapacity" in candidate) ? candidate.roadBerthCapacity
                               : OpexRoadPhysicalVehicleCap(1, 1),
        predRoadVehicleCap = ("roadVehicleCap" in candidate) ? candidate.roadVehicleCap : candidate.trains,
        predTrains = candidate.trains, predOneWayDays = candidate.oneWayDays,
        effectiveSpeed = candidate.effectiveSpeed,
        catalogSpeed = candidate.engine.speed,
        bridges = ("bridges" in result && result.bridges != null) ? result.bridges : [],
        mode = "road", kind = candidate.kind, depot = result.depot,
        nStopsA = result.nStopsA, nStopsB = result.nStopsB,
        capacity = ("capacity" in result) ? result.capacity : 25,
        srcTown = ("srcTown" in candidate) ? candidate.srcTown : -1,
        dstTown = ("dstTown" in candidate) ? candidate.dstTown : -1,
        srcIndustry = (candidate.kind == "freight" && candidate.srcTown < 0)
                      ? AIIndustry.GetIndustryID(candidate.src) : -1,
        dstIndustry = (candidate.kind == "freight" && candidate.dstTown < 0)
                      ? AIIndustry.GetIndustryID(candidate.dst) : -1,
        deadStreak = 0, scrapping = false, scrapVehicles = [],
        isLowRatio = ("isLowRatio" in candidate) ? candidate.isLowRatio : false,
        opcodeRatio = ("opcodeRatio" in candidate) ? candidate.opcodeRatio : -1,
        purpose = "profit",
        isSubsidy = (("isSubsidy" in candidate) && candidate.isSubsidy),
        subsidyId = (("subsidyId" in candidate) ? candidate.subsidyId : -1),
        baseProfit = (isSubsidy && ("baseProfitAnnual" in candidate)) ? candidate.baseProfitAnnual : candidate.profitAnnual,
        baseRevenue = (isSubsidy && ("baseRevenueAnnual" in candidate)) ? candidate.baseRevenueAnnual : candidate.revenueAnnual,
        subsidyProfit = (isSubsidy && ("subsidyProfitAnnual" in candidate)) ? candidate.subsidyProfitAnnual : candidate.profitAnnual,
        subsidyRevenue = (isSubsidy && ("subsidyRevenueAnnual" in candidate)) ? candidate.subsidyRevenueAnnual : candidate.revenueAnnual,
        subsidyMultiplier = (isSubsidy && ("subsidyMultiplier" in candidate)) ? candidate.subsidyMultiplier : 1.0,
        lineId = idx,
      });
      if ("road1ySpreadA" in result)
        OpexRoad1ySpreadCopy(result, this._lines[this._lines.len() - 1]);
      if (("road100PaxPortfolio" in result) &&
          result.road100PaxPortfolio != null) {
        local port = result.road100PaxPortfolio;
        local satA = [];
        local satB = [];
        if (("stopsA" in port) && typeof port.stopsA == "array") {
          foreach (t in port.stopsA) satA.append(t);
        }
        if (("stopsB" in port) && typeof port.stopsB == "array") {
          foreach (t in port.stopsB) satB.append(t);
        }
        local sidA = ("stationA" in result && result.stationA != null)
            ? result.stationA : AIStation.GetStationID(result.stopA);
        local sidB = ("stationB" in result && result.stationB != null)
            ? result.stationB : AIStation.GetStationID(result.stopB);
        this._lines[this._lines.len() - 1].rawset("road100PaxPortfolio", {
          stopsA = satA,
          stopsB = satB,
          stationA = sidA,
          stationB = sidB,
        });
      }
      if (("road100PaxInitialBays" in result) &&
          result.road100PaxInitialBays != null)
        this._lines[this._lines.len() - 1].rawset(
            "road100PaxInitialBays", result.road100PaxInitialBays);
      if (V279_LARGE_MAP) OPEX_LINES_REVISION++;
      if (("isSubsidy" in candidate) && candidate.isSubsidy) {
        if (this._activeSubsidies != null && (candidate.subsidyId in this._activeSubsidies)) {
          delete this._activeSubsidies[candidate.subsidyId];
        }
        this._purgeSubsidyFromProjects(candidate.subsidyId);
        if (DECISION_LOG) {
          OpexDecide("C42_SUBSIDY_BUILD", "line=" + idx + " sub=" + candidate.subsidyId
                     + " cargo=" + AICargo.GetCargoLabel(candidate.cargo)
                     + " mult=" + (("subsidyMultiplier" in candidate) ? candidate.subsidyMultiplier : 1));
        }
      }
      this._nextLineId++;
      this._c76BumpLayer("lines", false);
      return { outcome = "built", discards = passDiscards };

}
}

function OpexRoad1yRefleetSaved(year)
{

  local anchor = AIMap.GetTileIndex(1, 1);
  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (("kind" in line) && line.kind == "mail_pax") {
      OpexRoad1yRefleetMailLine(this, line, year);
      continue;
    }
    /* ROAD100-31 : les tuiles physiques des deux quais ayant
     * permis quatre bus initiaux traversent Save/Load. Meme
     * avec le reglage OFF au rechargement, une destruction
     * externe n'autorise plus de nouvelles acquisitions selon
     * un plafond de qua i fantome. Ne touche pas le chemin
     * historique sans marqueur. */
    if (("road100PaxInitialBays" in line) &&
        line.road100PaxInitialBays != null) {
      local pairValid = typeof line.road100PaxInitialBays == "array"
          && line.road100PaxInitialBays.len() == 2;
      if (!pairValid) {
        line.nStopsA = 1;
        line.nStopsB = 1;
        line.road100PaxInitialBays = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_INITIAL_FLEET",
            "phase=recover line=" + line.lineId + " reason=BAD_BAYS");
      } else {
        for (local side = 0; side < 2; side++) {
          local bay = line.road100PaxInitialBays[side];
          if (bay == -1) continue;
          local root = side == 0 ? line.stationA : line.stationB;
          local good = typeof bay == "integer" && AIMap.IsValidTile(bay)
              && AIRoad.IsRoadStationTile(root)
              && AIRoad.IsRoadStationTile(bay)
              && AICompany.IsMine(AITile.GetOwner(bay))
              && AIStation.GetStationID(bay) == AIStation.GetStationID(root);
          if (!good) {
            line.road100PaxInitialBays[side] = -1;
            if (side == 0) line.nStopsA = 1;
            else line.nStopsB = 1;
            if (DECISION_LOG) OpexDecide("ROAD100_PAX_INITIAL_FLEET",
                "phase=recover line=" + line.lineId
                + " side=" + side + " reason=LOST_BAY");
          }
        }
      }
    }
    /* ROAD100-20 : les satellites PORTFOLIO et leurs StationID
     * traversent Save/Load. Si un satellite est detruit ou invalide,
     * recalculer nStopsA/nStopsB pour ne pas conserver un plafond fantome.
     * Ce controle survit meme si l'option repasse a OFF. */
    if (("road100PaxPortfolio" in line) &&
        line.road100PaxPortfolio != null) {
      local portValid = typeof line.road100PaxPortfolio == "table";
      if (!portValid) {
        line.nStopsA = 1;
        line.nStopsB = 1;
        line.road100PaxPortfolio = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_PORTFOLIO",
            "phase=recover line=" + line.lineId + " reason=BAD_PORTFOLIO");
      } else {
        local port = line.road100PaxPortfolio;
        local roots = [line.stationA, line.stationB];
        local ids = [
          ("stationA" in port && port.stationA != null) ? port.stationA : -1,
          ("stationB" in port && port.stationB != null) ? port.stationB : -1
        ];
        local stopsArrays = [
          ("stopsA" in port && typeof port.stopsA == "array") ? port.stopsA : null,
          ("stopsB" in port && typeof port.stopsB == "array") ? port.stopsB : null
        ];
        local lostSat = false;
        local newCounts = [1, 1];
        for (local side = 0; side < 2; side++) {
          local root = roots[side];
          local rootId = ids[side];
          if (rootId < 0 && AIRoad.IsRoadStationTile(root)) {
            rootId = AIStation.GetStationID(root);
            if (side == 0) port.stationA <- rootId;
            else port.stationB <- rootId;
          }
          local rootOk = typeof root == "integer" && AIMap.IsValidTile(root)
              && AIRoad.IsRoadStationTile(root)
              && AICompany.IsMine(AITile.GetOwner(root))
              && rootId >= 0 && AIStation.IsValidStation(rootId)
              && AIStation.GetStationID(root) == rootId;
          local remaining = [];
          if (rootOk && stopsArrays[side] != null) {
            foreach (sat in stopsArrays[side]) {
              local good = typeof sat == "integer" && AIMap.IsValidTile(sat)
                  && AIRoad.IsRoadStationTile(sat)
                  && AICompany.IsMine(AITile.GetOwner(sat))
                  && AIStation.GetStationID(sat) == rootId;
              if (good) {
                remaining.append(sat);
              } else {
                lostSat = true;
              }
            }
          } else if (stopsArrays[side] != null && stopsArrays[side].len() > 0) {
            lostSat = true;
          }
          if (side == 0) port.stopsA = remaining;
          else port.stopsB = remaining;
          newCounts[side] = 1 + remaining.len();
        }
        if (lostSat || line.nStopsA != newCounts[0] || line.nStopsB != newCounts[1]) {
          line.nStopsA = newCounts[0];
          line.nStopsB = newCounts[1];
          if (DECISION_LOG) OpexDecide("ROAD100_PAX_PORTFOLIO",
              "phase=recover line=" + line.lineId
              + " stops_a=" + line.nStopsA + " stops_b=" + line.nStopsB
              + " reason=LOST_SATELLITE");
        }
      }
    }
    /* ROAD100-26 : un quai PAX disparu ne laisse pas un plafond fantome.
     * Ce controle fonctionne aussi apres retour du setting a OFF. */
    if (("road100PaxBalanceTile" in line)
        && line.road100PaxBalanceTile != null) {
      local bayTile = line.road100PaxBalanceTile;
      local baySide = ("road100PaxBalanceSide" in line)
          ? line.road100PaxBalanceSide : -1;
      local bayRoot = baySide == 0 ? line.stationA : line.stationB;
      local bayOk = (baySide == 0 || baySide == 1)
          && typeof bayTile == "integer" && AIMap.IsValidTile(bayTile)
          && AIRoad.IsRoadStationTile(bayTile)
          && AICompany.IsMine(AITile.GetOwner(bayTile))
          && AIRoad.IsRoadStationTile(bayRoot)
          && AIStation.GetStationID(bayTile) == AIStation.GetStationID(bayRoot);
      if (!bayOk) {
        local previousStops = ("road100PaxBalancePreviousStops" in line)
            ? line.road100PaxBalancePreviousStops : 1;
        if (previousStops < 1) previousStops = 1;
        if (baySide == 0) line.nStopsA = previousStops;
        else if (baySide == 1) line.nStopsB = previousStops;
        line.road100PaxBalanceTile = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_BERTH",
            "phase=recover line=" + line.lineId + " reason=LOST_BAY");
      }
    }
    /* ROAD100-28 : deux vrais quais distincts de terminus, chacun joint
     * au StationID d'origine. Leurs tuiles sont sauvegardees dans la ligne.
     * La recuperation verifie chaque cote meme si le reglage est OFF :
     * une demolition exterieure ne laisse aucun plafond fantome. */
    if (("road100PaxDoubleBays" in line)
        && line.road100PaxDoubleBays != null
        && (typeof line.road100PaxDoubleBays != "array"
            || line.road100PaxDoubleBays.len() != 2)) {
      /* Un marqueur corrompu ne peut justifier aucune place de quai
       * additionnelle et ne doit pas bloquer un nouveau depart 1/1. */
      line.nStopsA = 1;
      line.nStopsB = 1;
      line.road100PaxDoubleBays = null;
      if (DECISION_LOG) OpexDecide("ROAD100_PAX_DOUBLE",
          "phase=recover line=" + line.lineId + " reason=BAD_BAYS");
    }
    if (("road100PaxDoubleBays" in line)
        && typeof line.road100PaxDoubleBays == "array"
        && line.road100PaxDoubleBays.len() == 2) {
      local doubleRoots = [line.stationA, line.stationB];
      for (local dbSide = 0; dbSide < 2; dbSide++) {
        local bay = line.road100PaxDoubleBays[dbSide];
        if (bay == -1) continue;
        local root = doubleRoots[dbSide];
        local valid = typeof bay == "integer" && AIMap.IsValidTile(bay)
            && AIRoad.IsRoadStationTile(root) && AIRoad.IsRoadStationTile(bay)
            && AICompany.IsMine(AITile.GetOwner(bay))
            && AIStation.GetStationID(bay) == AIStation.GetStationID(root);
        if (!valid) {
          line.road100PaxDoubleBays[dbSide] = -1;
          if (dbSide == 0) line.nStopsA = 1;
          else line.nStopsB = 1;
          if (DECISION_LOG) OpexDecide("ROAD100_PAX_DOUBLE",
              "phase=recover line=" + line.lineId
              + " side=" + dbSide + " reason=LOST_BAY");
        }
      }
      /* Les deux poses ont disparu : revenir a l'etat initial 1/1
       * plutot que garder [-1,-1] et bloquer toute premiere pose. */
      if (line.road100PaxDoubleBays[0] == -1
          && line.road100PaxDoubleBays[1] == -1)
        line.road100PaxDoubleBays = null;
    }
    /* ROAD100-14 : Save/Load ou demolition externe de A1 peuvent invalider
     * un circuit deja paye. Restaurer les DEUX ordres historiques sur les
     * listes partagees pendant la tache normale, jamais dans Load(). Ce
     * garde s'applique meme si le switch de creation est repasse a OFF. */
    if (("road100TourActive" in line) && line.road100TourActive) {
      local tourBroken = ("road100TourNeedsRepair" in line) && line.road100TourNeedsRepair;
      local tourStop = -1;
      if (!("road100TourStops" in line) || typeof line.road100TourStops != "array"
          || line.road100TourStops.len() != 4) {
        tourBroken = true;
      } else {
        tourStop = line.road100TourStops[2];
        if (typeof tourStop != "integer" || !AIMap.IsValidTile(tourStop)
            || !AIRoad.IsRoadStationTile(tourStop)
            || !AICompany.IsMine(AITile.GetOwner(tourStop))) {
          tourBroken = true;
        } else {
          local extraId = AIStation.GetStationID(tourStop);
          if (!AIStation.IsValidStation(extraId)
              || extraId == AIStation.GetStationID(line.stationA)
              || extraId == AIStation.GetStationID(line.stationB)) tourBroken = true;
        }
      }
      if (tourBroken) {
        local allRestored = true;
        local primaryId = AIStation.GetStationID(line.stationA);
        if (AIStation.IsValidStation(primaryId)) {
          foreach (bus in OpexLineVehicleIds(line, primaryId)) {
            if (!AIVehicle.IsValidVehicle(bus)) continue;
            local count = AIOrder.GetOrderCount(bus);
            /* Deux suppressions max, meme si un autre vehicule partage ces
             * ordres. Ne jamais effacer les ordres originaux 0/1. */
            for (local removeCount = 0; count > 2 && removeCount < 2; removeCount++) {
              if (!AIOrder.RemoveOrder(bus, count - 1)) { allRestored = false; break; }
              count = AIOrder.GetOrderCount(bus);
            }
            if (count != 2) allRestored = false;
            if (!allRestored) break;
          }
        }
        if (!allRestored) {
          if (DECISION_LOG) OpexDecide("ROAD100_TOUR", "phase=repair_failed line=" + line.lineId);
          continue;
        }
        line.road100TourActive = false;
        line.road100TourNeedsRepair <- false;
        if (DECISION_LOG) OpexDecide("ROAD100_TOUR", "phase=recover line=" + line.lineId
            + " reason=INVALID_A1 orders=2");
      }
    }
    // Maintenance avant tout veto economique (m1). Invalidation AVANT mutation (M2).
    if (ROAD1Y_EXTRA_STOPS > 0 || ("road1yExtraStops" in line) || ("road1yExtraPending" in line)) {
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexRoad1yCleanupExtraStop(line);
      OpexRoad1yReconcileExtraStops(line);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
    if (("expandBlocked" in line) && line.expandBlocked) continue;
    if (("expandRetryCycle" in line) && line.expandRetryCycle > this._taskCycle) continue;
    if (!("depot" in line) || !AIRoad.IsRoadDepotTile(line.depot)) continue;
    if (("deadStreak" in line) && line.deadStreak > 0) continue;
    local have = 0;
    if ("vehCount" in line) {
      have = line.vehCount;
    } else if (("trains" in line)) {
      have = line.trains;
    }
    local target = ("predTrains" in line) ? line.predTrains : (("trains" in line) ? line.trains : 1);
    if (("trains" in line) && line.trains > target) target = line.trains;
    if (target < 1) target = 1;

    /* Une ligne passagers rentable existe deja : plutot que construire un
     * autre depot + 2 terminus, experimenter UN vrai arret complementaire
     * avec StationID autonome et quatre ordres sur la flotte existante.
     * Une absence de site ne change ni la ligne ni ses deux ordres. */

    // Dimensionnement dynamique intelligent base sur les flux physiques
    local stationA = AIStation.GetStationID(line.stationA);
    local stationB = AIStation.GetStationID(line.stationB);
    local waitingA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoWaiting(stationA, line.cargo) : 0;
    local waitingB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoWaiting(stationB, line.cargo) : 0;
    local ratingA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoRating(stationA, line.cargo) : 100;
    local ratingB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoRating(stationB, line.cargo) : 100;
    local minRating = (ratingA < ratingB) ? ratingA : ratingB;
    local totalWaiting = waitingA + waitingB;

    // Analyse des vehicules de la ligne : y en a-t-il qui attendent a l'arret ?
    local vehicles = OpexLineVehicleIds(line, stationA);
    local isAnyWaiting = false;
    local movingCount = 0;
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.GetCurrentSpeed(v) == 0) {
        isAnyWaiting = true;
      } else movingCount++;
    }

    local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    local dedupRoad = false;
    if (!("c50_road_ym" in line) || line.c50_road_ym != ym) {
      line.c50_road_ym <- ym;
      dedupRoad = true;
    }

    if (("lastProfit" in line) && line.lastProfit < -200 && have >= 2) {
      if (C50_CHRONOLOGY_PROBE && dedupRoad && C50_NON_EXPANSION_LEDGER != null) {
        C50_NON_EXPANSION_LEDGER.road.loss_hit++;
      }
      continue;
    }

    local capacity = ("capacity" in line && line.capacity > 0) ? line.capacity : 25;
    local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    local extraNeeded = 0;

    /* ROAD100-26 : deux essais sur des lignes distinctes dans l'annee,
     * mais une seule construction. Les villes/stations/origines restent
     * identiques : seul le cote min(nStopsA,B)==1 peut monter a 2.
     * Les attentes sont celles d'une ligne EXISTANTE, jamais un devis. */

    /* ROAD100-28 : la plupart des PAX encore a 1/1 quai ne sont pas
     * eligibles a V26. Deux poses reelles, dans des exercices distincts,
     * preservent A/B, StationIDs, depots, vehicules et ordres. Aucune
     * production de nouveau quartier n'est jamais creditee.
     * Une ligne sans deuxieme pose reste plafonnee a deux bus. */

    if (ROAD1Y_EXTRA_STOPS > 0) {
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexRoad1yExtraStops(this._catalog, line, have, capacity,
          waitingA, waitingB, movingCount, ym);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
      money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    }

    if ("road1ySpreadA" in line) OpexRoad1ySpreadCount(line);
    /* Plafond physique historique des arrets. */
    local physicalCap = OpexRoadPhysicalVehicleCap(
        ("nStopsA" in line) ? line.nStopsA : 1, ("nStopsB" in line) ? line.nStopsB : 1);

    if (have >= physicalCap) {
      if (C50_CHRONOLOGY_PROBE && dedupRoad && C50_NON_EXPANSION_LEDGER != null) {
        C50_NON_EXPANSION_LEDGER.road.physical_cap_hit++;
      }
    } else if (isAnyWaiting) {
      if (C50_CHRONOLOGY_PROBE && dedupRoad && C50_NON_EXPANSION_LEDGER != null) {
        C50_NON_EXPANSION_LEDGER.road.congestion_hit++;
      }
    }

    // 1. S'il y a du stock en attente et que les vehicules circulent bien
    if (totalWaiting >= capacity && !isAnyWaiting) {
      extraNeeded = totalWaiting / capacity;
      if (extraNeeded > 3) extraNeeded = 3;
    }
    // 2. Si la note de station s'effondre faute de frequence (distance longue)
    else if (minRating < 65 && have < physicalCap && !isAnyWaiting && money > 35000) {
      extraNeeded = 1;
    }
    // 3. Si la ligne est tres rentable (> 1000 GBP) et qu'on a du cash
    else if (("lastProfit" in line) && line.lastProfit > 1000 && have < physicalCap && money > 60000 && !isAnyWaiting) {
      extraNeeded = 1;
    }
    /* La politique d'attente reste soumise a la caisse et au plafond
     * temporel et n'ajoute jamais plus de deux bus par mois. */

    if (("road100PaxBalanceTile" in line)
        && line.road100PaxBalanceTile != null
        && ("kind" in line) && line.kind == "pax") {
      /* Achat a vrai prix, reserve 50k, benefice clos et stock de la ligne.
       * Pas de credit de profit pour le quai ; refleet garde les ordres.
       * Limiter l'achat a deux bus par appel au plafond physique courant. */
      local paxBalanceReserve = 50000;
      if (("lastProfit" in line) && line.lastProfit >= 5000
          && totalWaiting >= 3 * capacity && movingCount > 0
          && !isAnyWaiting && have < physicalCap) {
        local busPrice = 0;
        foreach (bus in vehicles) {
          if (!AIVehicle.IsValidVehicle(bus)) continue;
          busPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(bus));
          if (busPrice > 0) break;
        }
        local wanted = totalWaiting / capacity - have;
        if (wanted > 2) wanted = 2;
        if (wanted > physicalCap - have) wanted = physicalCap - have;
        if (busPrice <= 0) wanted = 0;
        else {
          local canPay = (money - paxBalanceReserve) / busPrice;
          if (wanted > canPay) wanted = canPay;
        }
        if (wanted > 0 && !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, wanted))
          wanted = 0;
        if (wanted > extraNeeded) extraNeeded = wanted;
      } else if (have >= 2) extraNeeded = 0;
      /* Le refleet historique peut demander plus que la reserve de cash :
       * conserver la meme garde sous le nouveau quai PAX. */
      local busUnitPrice = 0;
      foreach (bus in vehicles) {
        if (AIVehicle.IsValidVehicle(bus)) {
          busUnitPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(bus));
          if (busUnitPrice > 0) break;
        }
      }
      if (busUnitPrice > 0) {
        local affordableAboveReserve = (money - paxBalanceReserve) / busUnitPrice;
        if (extraNeeded > affordableAboveReserve) extraNeeded = affordableAboveReserve;
      } else extraNeeded = 0;
    }
    /* Aucun bus supplementaire sur un bonus de quai purement theorique.
     * Avec 2/2 vrais quais recuperes au debut de la tache, financer
     * au plus deux bus par exercice et conserver 50k de caisse. */

    /* B3 : `physicalCap` garde son ancien nom pour preserver le chemin 0 ; sous le switch pax,
     * sa valeur devient le plafond temporel de flotte. La capacite de quai reste reportee a part. */
    if (have + extraNeeded > physicalCap) extraNeeded = physicalCap - have;
    if (extraNeeded < 0) extraNeeded = 0;

    if (have + extraNeeded > target) target = have + extraNeeded;
    if (target > physicalCap) target = physicalCap;

    /* ROAD1Y : des la premiere annee, le stock reellement en attente
     * commande la flotte, au plus deux vehicules par mois et par ligne,
     * sous un plafond de ROAD1Y_FLEET vehicules par paire de quais. Un
     * vehicule a l'arret qui charge ne bloque pas l'achat. */
    if (ROAD1Y_FLEET > 0 && capacity > 0 && movingCount > 0) {
      local road1yStopsA = ("nStopsA" in line) ? line.nStopsA : 1;
      local road1yStopsB = ("nStopsB" in line) ? line.nStopsB : 1;
      local road1yStops = (road1yStopsB < road1yStopsA ? road1yStopsB : road1yStopsA);
      if (road1yStops < 1) road1yStops = 1;
      local fleetPerStop = ROAD1Y_FLEET;
      local road1yCap = fleetPerStop * road1yStops;
      local road1yMonth = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
      if (!("road1yMonth" in line) || line.road1yMonth != road1yMonth) {
        local road1yWait = (("kind" in line) && line.kind == "freight") ? waitingA : totalWaiting;
        local road1yWant = road1yWait / capacity;
        if (road1yWant > 2) road1yWant = 2;
        if (have + road1yWant > road1yCap) road1yWant = road1yCap - have;
        if (road1yWant > 0) {
          line.road1yMonth <- road1yMonth;
          if (have + road1yWant > target) target = have + road1yWant;
        }
      }
    }

    /* ROAD1Y truck_fleet : pour les camions fret, la gestion de flotte
     * d'AAAHogEx remplace le plafond fixe 4 x min(quais) ci-dessus. */
    if (ROAD_ONLY && ("kind" in line) && line.kind == "freight")
      target = OpexRoad1yTruckFleetTarget(line, have, capacity, waitingA, year);

    if (have >= target) {
      if (C50_CHRONOLOGY_PROBE && dedupRoad && C50_NON_EXPANSION_LEDGER != null && have < physicalCap && !isAnyWaiting) {
        C50_NON_EXPANSION_LEDGER.road.no_demand++;
      }
      if (("needsRefleet" in line) && line.needsRefleet) line.needsRefleet = false;
      continue;
    }
    local refill = OpexRoadRefleet(this._catalog, line, have, target);
    if (refill.added > 0) {
      line.vehCount <- refill.after;
      if (("trains" in line) && line.trains < refill.after) line.trains = refill.after;
      if (refill.after >= target && ("needsRefleet" in line)) line.needsRefleet = false;
      if (C50_CHRONOLOGY_PROBE) {
        if (C50_NON_EXPANSION_LEDGER != null) C50_NON_EXPANSION_LEDGER.road.refill_built += refill.added;
        OpexC50ChronologyLog("phase=fleet_built mode=road line=" + line.lineId + " added=" + refill.added + " total=" + refill.after + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
      }
    } else if (C50_CHRONOLOGY_PROBE) {
      if (C50_NON_EXPANSION_LEDGER != null) {
        if (refill.reason == "CASH") C50_NON_EXPANSION_LEDGER.road.cash_refused++;
        else C50_NON_EXPANSION_LEDGER.road.other_refused++;
      }
      if (refill.reason == "CASH") {
        this._logC50CashRefusal("road_refleet", line.lineId, 0, 0, 0, line.stationA, line.stationB, 0, AICompany.GetBankBalance(AICompany.COMPANY_SELF));
      }
    }
    if (DECISION_LOG) {
      if (refill.added > 0) {
        OpexDecide("ROAD_REFLEET", "action=refill line=" + line.lineId + " added=" + refill.added + " total=" + refill.after);
      } else {
        local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
        if (!("lastRefleetRefuseMonth" in line) || line.lastRefleetRefuseMonth != ym) {
          line.lastRefleetRefuseMonth <- ym;
          OpexDecide("ROAD_REFLEET", "action=refuse line=" + line.lineId + " reason=" + refill.reason + " have=" + have + " target=" + target);
        }
      }
    }
    OpexSign(anchor, "RF|" + year + "|" + line.lineId + "|" + refill.added + "|"
                     + (refill.added > 0 ? refill.after : refill.reason));
  }
  if (ROAD1Y_MAIL_ON_PAX) OpexRoad1yMailStep(this, year);
}

if (ROAD1Y_EXTRA_STOPS > 0 || ROAD1Y_MAIL_ON_PAX) OpexAI._refleetRoadLines <- OpexRoad1yRefleetSaved;

ROAD1Y_RECONCILE_ORIGINAL <- OpexAI._reconcileAfterLoad;
function OpexAI::_reconcileAfterLoad()
{
  local reconcile = ::ROAD1Y_RECONCILE_ORIGINAL;
  reconcile();
  foreach (line in this._lines) {
    if (!("road1ySpreadA" in line)) continue;
    OpexRoad1ySpreadCount(line);
    if (this._saveProjection != null) {
      OpexSaveProjectionDrop(this, line);
      this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
  }
  ROAD_BUS_SITE_CACHE.clear();
  ROAD1Y_SAVED_STOPS = false;
  foreach (line in this._lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if ((("kind" in line) && line.kind == "mail_pax")
        || (("mailChildLineId" in line) && line.mailChildLineId >= 0)) {
      ROAD1Y_SAVED_STOPS = true;
    }
    if (ROAD1Y_EXTRA_STOPS > 0 || ("road1yExtraStops" in line) || ("road1yExtraPending" in line)) {
      ROAD1Y_SAVED_STOPS = true;
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexRoad1yCleanupExtraStop(line);
      OpexRoad1yReconcileExtraStops(line);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
  }
}
