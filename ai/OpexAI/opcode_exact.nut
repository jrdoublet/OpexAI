// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Chemins exacts adoptes. Le controle paired et son reglage ont ete retires
 * par V239 ; les balayages utilisent uniquement les classifieurs exacts.
 * Les oracles historiques vivent dans les fixtures des contrats, hors de l'IA. */

/* Borne de Manhattan. Les anneaux 0..R visitent le disque de Chebyshev de
 * rayon R : pour toute tuile balayee t, manhattan(centre, t) <= 2R.
 * Donc manhattan(t, arret) >= manhattan(centre, arret) - 2R.
 * Si manhattan(centre, arret) >= 2R + D, aucune tuile balayee (meme hors
 * carte : le bord ne fait que retirer des tuiles) n'est a distance < D.
 * L'ordre des arrets conserves est celui de la liste d'origine. */
function OpexRoadExcludeWithin(excludeTiles, center, radius, minDist) {
  if (excludeTiles == null) return null;
  /* minDist = seuil strict du test d'exclusion de l'appelant (voirie : ROAD_PAX_VOIRIE_MIN_PAIR). */
  local bound = 2 * radius + minDist;
  local near = [];
  foreach (exTile in excludeTiles) {
    if (AIMap.DistanceManhattan(center, exTile) < bound) near.append(exTile);
  }
  return near;
}

function OpexRoadStopsTooClose(tile, excludeTiles) {
  if (excludeTiles == null || excludeTiles.len() == 0) return false;
  foreach (exTile in excludeTiles) {
    if (AIMap.DistanceManhattan(tile, exTile) < ROAD_BUS_STOP_MIN_DISTANCE) return true;
  }
  return false;
}


function OpexRoadHuntCore(hunt) {
  return { sites = hunt.sites, nCargo = hunt.nCargo, nBuildable = hunt.nBuildable,
           nCmd = hunt.nCmd, probes = hunt.probes };
}

/* Meme resultat, cargo avant l'exclusion reduite. La ville reste l'appel
 * direct : un ensemble Valuate(GetClosestTown) a diverge (why=ok/town). */
function OpexRoadExactClassify(tile, townId, near, cargo, wantProduction, coverage, requireCargo) {
  if (townId >= 0 && AITile.GetClosestTown(tile) != townId) {
    return { skip = true, why = "town", value = 0, build = false };
  }
  local value = wantProduction
      ? AITile.GetCargoProduction(tile, cargo, 1, 1, coverage)
      : AITile.GetCargoAcceptance(tile, cargo, 1, 1, coverage);
  if (requireCargo && (wantProduction ? (value <= 0) : (value < ROAD_ACCEPTANCE_FULL_UNIT))) {
    return { skip = true, why = "cargo", value = value, build = false };
  }
  if (OpexRoadStopsTooClose(tile, near)) {
    return { skip = true, why = "excl", value = value, build = false };
  }
  local build = AITile.IsBuildable(tile) && OpexRoadIsFlat(tile);
  return { skip = false, why = "ok", value = value, build = build };
}

function OpexRoadAccumulateFronts(out, x, y, tile, value, otherCenter, vehType, offsets, probes, nCmd,
                                  existingOnly = false) {
  foreach (offset in offsets) {
    if (probes >= ROAD_MAX_SITE_PROBES) break;
    local fx = x + offset[0];
    local fy = y + offset[1];
    if (!OpexRoadInMap(fx, fy)) continue;
    local front = AIMap.GetTileIndex(fx, fy);
    if (!OpexRoadIsFlat(front)) continue;
    /* ROAD100-27b : ne pas remplir les quatre places du TopK avec
     * des facades seulement CONSTRUCTIBLES, mais sans route existante.
     * Tous les appels historiques conservent existingOnly=false. */
    if (existingOnly && !AIRoad.IsRoadTile(front)) continue;
    if (!AIRoad.IsRoadTile(front) && !AITile.IsBuildable(front)) continue;
    local ok = false;
    { local test = AITestMode();
      ok = AIRoad.BuildRoad(front, tile) &&
           AIRoad.BuildRoadStation(tile, front, vehType, AIStation.STATION_NEW); }
    probes++;
    if (!ok) continue;
    nCmd++;
    local onRoad = AIRoad.IsRoadTile(front);
    local toward = 0;
    if (otherCenter != null &&
        AIMap.DistanceManhattan(front, otherCenter) < AIMap.DistanceManhattan(tile, otherCenter)) {
      toward = 2;
    }
    local site = { tile = tile, front = front, value = value,
                   score = value * 2 + toward + (onRoad ? 1 : 0) };
    local pos = out.len();
    while (pos > 0 && out[pos - 1].score < site.score) pos--;
    out.insert(pos, site);
    if (out.len() > ROAD_MAX_SITES_PER_END) out.pop();
  }
  return { probes = probes, nCmd = nCmd };
}

function OpexRoadSitesScan(center, townId, cargo, vehType, coverage, wantProduction, radius,
                           otherCenter, requireCargo, excludeTiles, existingOnly = false) {
  local out = [];
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  local probes = 0;
  local nCargo = 0;
  local nBuildable = 0;
  local nCmd = 0;
  local near = OpexRoadExcludeWithin(excludeTiles, center, radius, ROAD_BUS_STOP_MIN_DISTANCE);
  for (local r = 0; r <= radius && probes < ROAD_MAX_SITE_PROBES; r++) {
    for (local dx = -r; dx <= r && probes < ROAD_MAX_SITE_PROBES; dx++) {
      for (local dy = -r; dy <= r && probes < ROAD_MAX_SITE_PROBES; dy++) {
        if (abs(dx) != r && abs(dy) != r) continue;
        local x = cx + dx;
        local y = cy + dy;
        if (!OpexRoadInMap(x, y)) continue;
        local tile = AIMap.GetTileIndex(x, y);
        local use = OpexRoadExactClassify(tile, townId, near, cargo, wantProduction,
                                          coverage, requireCargo);
        if (use.skip) continue;
        nCargo++;
        if (!use.build) continue;
        nBuildable++;
        local acc = OpexRoadAccumulateFronts(out, x, y, tile, use.value, otherCenter, vehType,
                                             offsets, probes, nCmd, existingOnly);
        probes = acc.probes;
        nCmd = acc.nCmd;
      }
    }
  }
  local exclLen = excludeTiles == null ? 0 : excludeTiles.len();
  local nearLen = near == null ? 0 : near.len();
  return {
    sites = out, nCargo = nCargo, nBuildable = nBuildable, nCmd = nCmd, probes = probes,
    /* Ces compteurs etaient toujours nuls sur le chemin public depuis V239. */
    tiles = 0, townSkip = 0, exclWalk = 0, exclHit = 0,
    exclSteps = 0, cargoFail = 0, buildFail = 0,
    exclLen = exclLen, nearLen = nearLen,
    opsOld = 0, opsNew = 0, mismatch = 0, detail = ""
  };
}

function OpexRoadSitesExact(center, townId, cargo, vehType, coverage, wantProduction, radius,
                            otherCenter, requireCargo, excludeTiles, existingOnly = false) {
  return OpexRoadSitesScan(center, townId, cargo, vehType, coverage, wantProduction, radius,
                           otherCenter, requireCargo, excludeTiles, existingOnly);
}

function OpexRoadSitesGated(center, townId, cargo, vehType, coverage, wantProduction, radius,
                            otherCenter, requireCargo, excludeTiles, existingOnly = false) {
  return OpexRoadHuntCore(OpexRoadSitesExact(center, townId, cargo, vehType, coverage,
                                               wantProduction, radius, otherCenter, requireCargo,
                                               excludeTiles, existingOnly));
}

function OpexRoadVoirieExactClassify(tile, townId, near, cargo, coverage, requireCargo, minPair) {
  if (townId >= 0 && AITile.GetClosestTown(tile) != townId) return { skip = true, why = "town", value = 0 };
  if (!AIRoad.IsRoadTile(tile)) return { skip = true, why = "road", value = 0 };
  if (AIRoad.IsRoadStationTile(tile) || AIRoad.IsRoadDepotTile(tile)) {
    return { skip = true, why = "stop", value = 0 };
  }
  local value = AITile.GetCargoProduction(tile, cargo, 1, 1, coverage);
  if (requireCargo && value <= 0) return { skip = true, why = "cargo", value = value };
  if (OpexRoadTileTooClose(tile, near, minPair)) return { skip = true, why = "excl", value = value };
  return { skip = false, why = "ok", value = value };
}

function OpexRoadVoirieTryFronts(out, tile, value, dirs, vehType, probes, sameTown, center, otherCenter) {
  foreach (dir in dirs) {
    if (probes >= ROAD_MAX_SITE_PROBES) return { probes = probes, stop = true };
    local front = tile + dir;
    if (!AIMap.IsValidTile(front) || !AIRoad.IsRoadTile(front)) continue;
    local ok = false;
    { local test = AITestMode();
      ok = AIRoad.BuildDriveThroughRoadStation(tile, front, vehType, AIStation.STATION_NEW); }
    probes++;
    if (!ok) continue;
    local score;
    if (sameTown) {
      local ring = AIMap.DistanceManhattan(tile, center);
      local ringPen = ring > 3 ? ring - 3 : 3 - ring;
      score = value * 2 - ringPen * 4;
    } else {
      local dOther = (otherCenter != null) ? AIMap.DistanceManhattan(tile, otherCenter) : 0;
      score = value * 2 - dOther;
    }
    local site = { tile = tile, front = front, value = value, score = score };
    local pos = out.len();
    while (pos > 0 && out[pos - 1].score < site.score) pos--;
    out.insert(pos, site);
    if (out.len() > ROAD_MAX_SITES_PER_END) out.pop();
    break;
  }
  return { probes = probes, stop = false };
}

function OpexRoadPaxVoirieScan(center, townId, cargo, vehType, coverage, otherCenter,
                               requireCargo, excludeTiles) {
  local out = [];
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1)];
  local probes = 0;
  local radius = ROAD_TOWN_SEARCH_RADIUS;
  local sameTown = otherCenter != null &&
                   AIMap.DistanceManhattan(center, otherCenter) < ROAD_PAX_VOIRIE_SAME_TOWN_MAX_DIST;
  local minPair = ROAD_PAX_VOIRIE_MIN_PAIR;
  local near = OpexRoadExcludeWithin(excludeTiles, center, radius, minPair);
  for (local r = 0; r <= radius; r++) {
    for (local dx = -r; dx <= r; dx++) {
      for (local dy = -r; dy <= r; dy++) {
        local adx = dx < 0 ? -dx : dx;
        local ady = dy < 0 ? -dy : dy;
        if (r > 0 && adx != r && ady != r) continue;
        if (!OpexRoadInMap(cx + dx, cy + dy)) continue;
        local tile = AIMap.GetTileIndex(cx + dx, cy + dy);
        local use = OpexRoadVoirieExactClassify(tile, townId, near, cargo, coverage,
                                                requireCargo, minPair);
        if (use.skip) continue;
        local fronts = OpexRoadVoirieTryFronts(out, tile, use.value, dirs, vehType, probes,
                                               sameTown, center, otherCenter);
        probes = fronts.probes;
        if (fronts.stop) return out;
      }
    }
  }
  return out;
}

function OpexRoadPaxVoirieExact(center, townId, cargo, vehType, coverage, otherCenter,
                                requireCargo, excludeTiles) {
  return OpexRoadPaxVoirieScan(center, townId, cargo, vehType, coverage, otherCenter,
                               requireCargo, excludeTiles);
}

function OpexRoadPaxVoirieGated(center, townId, cargo, vehType, coverage, otherCenter,
                                requireCargo, excludeTiles) {
  return OpexRoadPaxVoirieExact(center, townId, cargo, vehType, coverage, otherCenter,
                                  requireCargo, excludeTiles);
}


function OpexRoadPlanForActive(catalog, candidate) {
  if (catalog.roadType < 0) return { plan = null, reason = "NOROAD" };
  AIRoad.SetCurrentRoadType(catalog.roadType);
  if (candidate.kind == "pax") {
    local sameTown = candidate.srcTown >= 0 && candidate.srcTown == candidate.dstTown;
    /* ROAD100-2b : les bus intra-urbains peuvent emprunter la voirie deja
     * presente. Si la recherche BFS echoue, garder le fallback historique. */
    if (!sameTown) {
      local voirie = OpexRoadPlanPaxVoirie(candidate, catalog);
      if (voirie != null) return { plan = voirie, reason = "OK" };
      if (DECISION_LOG) {
        OpexDecide("VOIRIE_PLAN", "fail=FALLBACK srcTown=" + candidate.srcTown
                   + " dstTown=" + candidate.dstTown);
      }
    }
  }
  local stop = OpexRoadStopKind(candidate.cargo);
  local coverage = AIStation.GetCoverageRadius(stop.stationType);
  local radiusA = candidate.srcTown >= 0 ? ROAD_TOWN_SEARCH_RADIUS : ROAD_INDUSTRY_SEARCH_RADIUS;
  local radiusB = candidate.dstTown >= 0 ? ROAD_TOWN_SEARCH_RADIUS : ROAD_INDUSTRY_SEARCH_RADIUS;
  local dstWantsProduction = candidate.kind == "pax";

  local sitesA = null;
  local sitesB = null;
  if (ROAD_BUS_NATIVE_SITES && ("road1yBusSite" in candidate) && candidate.road1yBusSite) {
    if (!OpexRoadBusSiteStillBuildable(candidate.siteA) ||
        !OpexRoadBusSiteStillBuildable(candidate.siteB)) {
      return { plan = null, reason = "SITE_LOST" };
    }
    local frontA = OpexRoadSiteFrontToward(candidate.siteA, candidate.siteB.tile);
    local frontB = OpexRoadSiteFrontToward(candidate.siteB, candidate.siteA.tile);
    local copyA = clone candidate.siteA;
    copyA.front = frontA;
    local copyB = clone candidate.siteB;
    copyB.front = frontB;
    sitesA = [copyA];
    sitesB = [copyB];

    local directTrace = OpexRoadBfsPath(frontA, frontB, ROAD_MAX_TRACE_TILES, frontA, frontB);
    if (directTrace != null && directTrace.len() > 0 &&
        !OpexRoadTraceHitsStop(directTrace, copyA.tile) &&
        !OpexRoadTraceHitsStop(directTrace, copyB.tile)) {
      local depot = OpexRoadFindDepot(directTrace, copyA, copyB,
                                      copyA.driveThrough || copyB.driveThrough);
      if (depot != null) {
        return { plan = { stopA = copyA, stopB = copyB, trace = directTrace, depot = depot,
                          stationType = stop.stationType, vehType = stop.vehType,
                          routeDistance = directTrace.len(), shape = 100, trials = 1,
                          driveThrough = (copyA.driveThrough && copyB.driveThrough) },
                 reason = "OK" };
      }
    }
  } else {
    local excludeA = null;
    if (stop.vehType == AIRoad.ROADVEHTYPE_BUS) {
      excludeA = OpexRoadOurBusTiles();
      if (("existingStops" in candidate) && candidate.existingStops != null) {
        foreach (existingTile in candidate.existingStops) excludeA.append(existingTile);
      }
    } else if ("existingStops" in candidate) {
      excludeA = candidate.existingStops;
    }
    local huntA = OpexRoadSites(candidate.src, candidate.srcTown, candidate.cargo, stop.vehType,
                                coverage, true, radiusA, candidate.dst, true, excludeA);
    sitesA = huntA.sites;
    if (sitesA.len() == 0) {
      return { plan = null, reason = "SITEA", site = huntA };
    }
    local huntB = OpexRoadSites(candidate.dst, candidate.dstTown, candidate.cargo, stop.vehType,
                                coverage, dstWantsProduction, radiusB, candidate.src, true,
                                excludeA);
    sitesB = huntB.sites;
    if (sitesB.len() == 0) return { plan = null, reason = "SITEB", site = huntB };
  }

  local trials = 0;
  local nEmpty = 0;
  local nLong = 0;
  local nHit = 0;
  local nUnb = 0;
  local noDepot = 0;

  foreach (siteA in sitesA) {
    foreach (siteB in sitesB) {
      if (stop.vehType == AIRoad.ROADVEHTYPE_BUS &&
          AIMap.DistanceManhattan(siteA.tile, siteB.tile) < ROAD_BUS_STOP_MIN_DISTANCE) continue;
      for (local shape = 0; shape < 2; shape++) {
        if (trials >= ROAD_MAX_TRACE_TRIALS) break;
        trials++;
        local trace = OpexRoadTrace(siteA.front, siteB.front, shape == 0);
        if (trace.len() == 0) { nEmpty++; continue; }
        if (trace.len() > ROAD_MAX_TRACE_TILES) { nLong++; continue; }
        if (OpexRoadTraceHitsStop(trace, siteA.tile) || OpexRoadTraceHitsStop(trace, siteB.tile)) {
          nHit++;
          continue;
        }
        if (!OpexRoadTraceBuildable(trace)) { nUnb++; continue; }
        local depot = OpexRoadFindDepot(trace, siteA, siteB,
            (("driveThrough" in siteA) && siteA.driveThrough) || (("driveThrough" in siteB) && siteB.driveThrough));
        if (depot == null) { noDepot++; continue; }
        return { plan = { stopA = siteA, stopB = siteB, trace = trace, depot = depot,
                          stationType = stop.stationType, vehType = stop.vehType,
                          routeDistance = trace.len(), shape = shape, trials = trials,
                          driveThrough = (("driveThrough" in siteA) && siteA.driveThrough && ("driveThrough" in siteB) && siteB.driveThrough) },
                 reason = "OK" };
      }
    }
  }

  foreach (siteA in sitesA) {
    foreach (siteB in sitesB) {
      if (stop.vehType == AIRoad.ROADVEHTYPE_BUS &&
          AIMap.DistanceManhattan(siteA.tile, siteB.tile) < ROAD_BUS_STOP_MIN_DISTANCE) continue;
      for (local shape = 2; shape < 6; shape++) {
        if (trials >= ROAD_MAX_TRACE_TRIALS * 3) break;
        trials++;
        local trace = OpexRoadTraceMulti(siteA.front, siteB.front, shape);
        if (trace.len() == 0) { nEmpty++; continue; }
        if (trace.len() > ROAD_MAX_TRACE_TILES) { nLong++; continue; }
        if (OpexRoadTraceHitsStop(trace, siteA.tile) || OpexRoadTraceHitsStop(trace, siteB.tile)) {
          nHit++;
          continue;
        }
        if (!OpexRoadTraceBuildable(trace)) { nUnb++; continue; }
        local depot = OpexRoadFindDepot(trace, siteA, siteB,
            (("driveThrough" in siteA) && siteA.driveThrough) || (("driveThrough" in siteB) && siteB.driveThrough));
        if (depot == null) { noDepot++; continue; }
        return { plan = { stopA = siteA, stopB = siteB, trace = trace, depot = depot,
                          stationType = stop.stationType, vehType = stop.vehType,
                          routeDistance = trace.len(), shape = shape, trials = trials,
                          driveThrough = (("driveThrough" in siteA) && siteA.driveThrough && ("driveThrough" in siteB) && siteB.driveThrough) },
                 reason = "OK" };
      }
    }
  }


  return { plan = null, reason = noDepot > 0 ? "DEPOTX" : "TRACEX",
           trace = { trials = trials, nEmpty = nEmpty, nLong = nLong, nHit = nHit,
                     nUnb = nUnb, nNoDepot = noDepot } };
}

function OpexAirFleetYieldCompare(a, b) {
  if (a.lineYield > b.lineYield) return -1;
  if (a.lineYield < b.lineYield) return 1;
  return 0;
}

/* Keep only the permutation and its exact numeric inputs, never the lines.
 * Equal yields can move in the native sort, so reuse indices, not identities
 * or a new tie breaker. Preserve integer vs float comparisons as well. */
OPEX_OPCODE_FLEET_SORT <- null;

function OpexAirFleetSortSelect(airLines)
{
  local prior = OPEX_OPCODE_FLEET_SORT;
  local same = prior != null && prior.values.len() == airLines.len();
  local values = [];
  foreach (i, line in airLines) {
    local value = OpexAirFleetYield(line);
    if (same && (prior.values[i] != value || typeof prior.values[i] != typeof value)) same = false;
    values.append(value);
  }
  if (!same) {
    local order = [];
    foreach (i, value in values) order.append({ index = i, lineYield = value });
    order.sort(OpexAirFleetYieldCompare);
    prior = { values = values, order = order };
    ::OPEX_OPCODE_FLEET_SORT = prior;
  }
  local out = [];
  foreach (item in prior.order) out.append(airLines[item.index]);
  return out;
}

function OpexAirCatchmentSumExact(stationId, cargo) {
  local coverageTiles = AITileList_StationCoverage(stationId);
  coverageTiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  local total = 0;
  foreach (tile, value in coverageTiles) total += value;
  return total;
}

function OpexAirStationCatchmentProductionActive(stationId, cargo) {
  return OpexAirCatchmentSumExact(stationId, cargo);
}

