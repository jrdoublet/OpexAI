// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Recheck the site and rolling stock before committing a rail project.

// Never remove a tile reused by another station, company or transport mode.
function OpexReviewOwnPiece(fix, stationId)
{
  if (!AIMap.IsValidTile(fix.tile) || AIStation.GetStationID(fix.tile) != stationId
      || !AICompany.IsMine(AITile.GetOwner(fix.tile))) return false;
  return fix.kind == "road" ? AIRoad.IsRoadStationTile(fix.tile)
      : fix.kind == "rail" && AIRail.IsRailStationTile(fix.tile);
}

// Match the live 2x2 town test in OpexCatalog, including its train catchment.
function OpexReviewPrepDestination(candidate)
{
  if (!("dstTown" in candidate) || candidate.dstTown == null || candidate.dstTown < 0)
    return AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(candidate.dst));
  if (!AITown.IsValidTown(candidate.dstTown)
      || AITown.GetLocation(candidate.dstTown) != candidate.dst) return false;
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  return AITile.GetCargoAcceptance(candidate.dst, candidate.cargo, 2, 2, radius)
      >= ROAD_ACCEPTANCE_FULL_UNIT;
}

// Reduce only an impossible reference length. Keep all final traction checks
// in OpexLineEconomics and never trim the shared catalogue in place.
function OpexLineEconomicsReviewed(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength = 0,
    routeDistance = null, profile = null, cruiseCache = null, wagonOverride = null,
    locoChoicesOverride = null, secondary = null, longGood = false)
{
  local quote = OpexLineEconomicsBeforeReviewed(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength,
      routeDistance, profile, cruiseCache, wagonOverride, locoChoicesOverride, secondary, longGood);
  if (quote != null || kind != "freight") return quote;
  if (wagonOverride == null && !(cargo in catalog.wagonByCargo)) return null;
  local wagon = wagonOverride != null ? wagonOverride : catalog.wagonByCargo[cargo];
  local d = routeDistance != null && routeDistance > 0 ? routeDistance : distance;
  local choices = locoChoicesOverride;
  if (choices == null) {
    if (!(cargo in catalog.locoByCargoWagons)) return null;
    choices = catalog.locoByCargoWagons[cargo];
    if ((RAIL_ENGINE_VALUE & 8) && catalog.locoByCargoWagonsDist != null
        && cargo in catalog.locoByCargoWagonsDist)
      choices = OpexRailEconomicTableFor(catalog.locoByCargoWagonsDist[cargo], d);
  }
  local n = choices.len();
  foreach (length in [fixedPlatformLength, catalog.maxTrainLength]) {
    if (length <= 0) continue;
    local limit = OpexRailNominalMaxWagons(length);
    if (limit < n) n = limit;
  }
  local nominal = n;
  // A non-null cruise choice can still have zero acceleration.
  while (n > 0 && (choices[n - 1] == null || OpexRailEffectiveSpeed(choices[n - 1],
      wagon, n, d, null, cruiseCache, false, false, true) < 1)) n--;
  if (n == 0 || n == nominal) return null;
  locoChoicesOverride = [];
  for (local i = 0; i < n; i++) locoChoicesOverride.append(choices[i]);
  return OpexLineEconomicsBeforeReviewed(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength,
      routeDistance, profile, cruiseCache, wagonOverride, locoChoicesOverride, secondary, longGood);
}

function OpexRailLineHealthStepReviewed(owner, year)
{
  if (owner._lines == null) return;
  local now = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(now);
  local sweep = (RAIL_LINE_HEALTH_MONTH != ym);
  if (sweep) RAIL_LINE_HEALTH_MONTH = ym;
  local remedyDone = false;
  foreach (line in owner._lines) {
    if (!sweep && (OPMAGIC_FIX & 33554432)) {
      if (remedyDone) break;
      if (typeof line != "table" || !("lhRemedyDue" in line) || !line.lhRemedyDue) continue;
    }
    if (!OpexLineHealthIsRailFreight(line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    local stationId = OpexLineStationId(line, "B");
    if (stationId < 0) continue;

    if (sweep) {
      local lost = OpexLineHealthGet(line, "lhAcceptLost", -1);
      local fix = OpexLineHealthGet(line, "lhFix", null);
      if (OpexLineHealthAccepts(stationId, line.cargo)) {
        if (lost >= 0) {
          OpexLineHealthLog("accept_restored", line, stationId, " lost_date=" + lost
              + " tile=" + (fix != null ? fix.tile : -1)
              + " piece=" + (fix != null ? fix.kind : "none")
              + " tile_accept=" + (fix != null ? fix.accept : -1)
              + " accept_before=0 accept_after=1"
              + " cost=" + (fix != null ? fix.cost : 0));
        }
        /* Une ligne saine ne porte aucun champ lh* hormis l'empreinte de source : rien n'est
         * ecrit tant que l'acceptation tient, et les champs d'une perte passee sont supprimes
         * (cout de Save(), voir OPEX_SAVE_LINE_SKIP dans persist.nut). */
        if (lost >= 0) {
          OpexLineHealthClearAcceptState(line);
          OpexSaveProjectionDrop(owner, line);
        }
      } else if (lost < 0) {
        OpexLineHealthSet(line, "lhAcceptLost", now);
        OpexLineHealthSet(line, "lhRemedyDue", true);
        OpexSaveProjectionDrop(owner, line);
        OpexLineHealthLog("accept_lost", line, stationId, " tile=" + line.stationB
            + " accept_before=1 accept_after=0 cost=0");
      } else if (fix != null) {
        if (now - fix.date >= OpexLineHealthConfirmDays()) {
          /* La piece n'a pas ramene l'acceptation apres un recalcul du moteur : retiree. */
          local acct = AIAccounting();

          local retry = (RAIL_REVIEW_CASES & 2) != 0;
          local removed = (!retry || OpexReviewOwnPiece(fix, stationId))
              && OpexLineHealthRemovePiece(fix);
          local cost = acct.GetCosts();
          acct = null;

          // Keep the original lhFix until the next monthly acceptance check.
          if (retry && !removed && OpexReviewOwnPiece(fix, stationId)) {
            OpexLineHealthLog("accept_remove_retry", line, stationId, " tile=" + fix.tile);
            continue;
          }
          local tried = OpexLineHealthGet(line, "lhTried", []);
          if (tried == null) tried = [];
          tried.append(fix.tile);
          OpexLineHealthSet(line, "lhTried", tried);
          OpexLineHealthSet(line, "lhFix", null);
          OpexLineHealthSet(line, "lhRemedyDue", true);
          OpexSaveProjectionDrop(owner, line);
          OpexLineHealthLog("accept_fix_failed", line, stationId, " tile=" + fix.tile
              + " piece=" + fix.kind + " tile_accept=" + fix.accept
              + " accept_before=0 accept_after=0 cost=" + fix.cost
              + " removed=" + (removed ? 1 : 0) + " remove_cost=" + cost);
        }
      } else {
        local noFix = OpexLineHealthGet(line, "lhNoFix", -1);
        if (noFix >= 0) {
          local rotation = OpexLineHealthRotationDays(line);
          if (now - noFix >= rotation) {
            local detail = " tile=" + line.stationB + " lost_date=" + lost + " no_fix_date=" + noFix
                + " rotation_days=" + rotation + " accept_before=0 accept_after=0 cost=0";
            /* _triggerScrapLine pose toujours scrapping (plus de ligne protegee
             * en cas de perte d'acceptation). */
            owner._triggerScrapLine(line, "accept_lost");
            OpexLineHealthLog("accept_scrap", line, stationId, detail);
            continue;
          }
        }
      }
    }

    if (remedyDone || !OpexLineHealthGet(line, "lhRemedyDue", false)) continue;
    if (OpexLineHealthGet(line, "lhRemedyMonth", -1) == ym) continue;

    if ((RAIL_REVIEW_CASES & 1) && !sweep && OpexLineHealthAccepts(stationId, line.cargo)) {
      OpexLineHealthLog("accept_restored", line, stationId, " deferred=1");
      OpexLineHealthClearAcceptState(line);
      OpexSaveProjectionInvalidate(owner, line);
      continue;
    }
    OpexLineHealthSet(line, "lhRemedyMonth", ym);
    // La pose peut suspendre le script, garder la ligne vivante pendant le remede.
    OpexSaveProjectionDrop(owner, line);
    remedyDone = true;
    local res = OpexLineHealthRemedy(owner, line, stationId);
    if (res == "built") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
    } else if (res == "no_fix") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
      OpexLineHealthSet(line, "lhNoFix", now);
      OpexLineHealthLog("accept_no_fix", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0 rotation_days=" + OpexLineHealthRotationDays(line));
    } else {
      OpexLineHealthLog("accept_retry_cash", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0");
    }
    OpexSaveProjectionDrop(owner, line);
  }
}

function OpexRefreshEpochBoundsReviewed(catalog)
{
  if (catalog == null) return;
  local tpd = OpexTicksPerDay(catalog);
  local pax = catalog.paxCargo;
  local busR = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local roadMin = (busR * 2) + 1;
  if (roadMin < 1) roadMin = 1;

  local bestBus = (pax >= 0) ? OpexGetEpochVehicle(AIVehicle.VT_ROAD, pax) : null;
  local bestTrain = (pax >= 0) ? OpexGetEpochRailProfile(catalog, pax, 20) : null;
  local bestPlane = (pax >= 0) ? OpexGetEpochVehicle(AIVehicle.VT_AIR, pax) : null;

  local roadMax = OpexComputeRoadToRailDistance(catalog, bestBus, bestTrain, tpd);
  if (roadMax < roadMin) roadMax = roadMin;
  local mapSpan = OpexMapManhattanSpan();
  if (roadMax > mapSpan) roadMax = mapSpan;

  local railMax = RAIL_CANDIDATE_DIST_CAP;
  if (railMax < roadMax) railMax = roadMax;

  /* Si le rail s'amortit des le bassin, la bande exclusive route est vide. On
   * laisse quand meme les camions concourir jusqu'a l'horizon de transit du bus
   * (ROI, pas un plafond magique). */
  local roadGenMax = roadMax;
  if (bestBus != null && pax >= 0) {
    local vBus = AIEngine.GetMaxSpeed(bestBus).tofloat() * 0.8;
    local tauBus = OpexDaysPerTile(vBus, tpd);
    local horizon = OpexCargoTransitHorizon(pax, 25);
    local busHorizon = 0;
    if (tauBus > 0.0) busHorizon = (((RAIL_REVIEW_CASES & 64) ? horizon.tofloat() : horizon.tofloat() * 2.5) / tauBus).tointeger();
    if (busHorizon > roadGenMax) roadGenMax = busHorizon;
  }
  if (roadGenMax > railMax) roadGenMax = railMax;
  if (roadGenMax < roadMin) roadGenMax = roadMin;
  if (ROAD_FREIGHT_DIST_BANDS && ROAD_MAX_TRACE_TILES > roadGenMax) roadGenMax = ROAD_MAX_TRACE_TILES;

  local airportType = (catalog.airport != null) ? catalog.airport.type : null;
  local railAir = railMax;
  local tFixe = 0.0;
  local vRail = (RAIL_REVIEW_CASES & 16) && bestTrain != null ? bestTrain.speed : 0;
  local vAirEff = 0.0;
  if (bestPlane != null && bestTrain != null) {
    railAir = OpexComputeRailToAirDistance(bestTrain, bestPlane, tpd, airportType);
    vRail = bestTrain.speed;
    local physicalTiming = (SPEED_UNITS_FIX & 2) != 0;
    local planeDiv = physicalTiming ? 1.0 : OpexPlaneSpeedDivisor();
    vAirEff = AIEngine.GetMaxSpeed(bestPlane).tofloat() / planeDiv;
    tFixe = physicalTiming ? OpexAirTaxiManeuverDays(bestPlane, airportType, airportType)
        : OpexAirManeuverDays(bestPlane, airportType, airportType, tpd, planeDiv);
  } else if (bestPlane != null) {
    railAir = roadMax;
  }

  local airMax = bestPlane ? OpexComputeAirMaxDistance(bestPlane, tpd, airportType, pax) : 0;
  if (airMax > mapSpan) airMax = mapSpan;
  if (railAir > mapSpan) railAir = mapSpan;
  if (railMax > mapSpan) railMax = mapSpan;
  if (railAir < roadMax) railAir = roadMax;
  if (railAir > railMax) railAir = railMax;

  /* airMin : bascule cinematique, relevee par la borne d'offre sous le bit 8. Au-dela de
   * railMax seul l'avion peut servir la paire : la borne ne depasse donc jamais railMax. */
  local airMin = (railAir < railMax) ? railAir : railMax;
  local airSupply = 0;
  if ((SPEED_UNITS_FIX & 8) != 0 && bestPlane != null) {
    airSupply = OpexAirSupplyDominanceDistance(catalog);
    if (airSupply > airMin) airMin = airSupply;
    if (airMin > railMax) airMin = railMax;
  }

  catalog.bounds = {
    roadMin = roadMin,
    roadMax = roadMax,
    roadGenMax = roadGenMax,
    railMin = roadMax,
    railAirOverlapMin = railAir,
    railMax = railMax,
    airMax = airMax,
    airMin = airMin,
    airSupplyMin = airSupply,
    ticksPerDay = tpd,
    vRail = vRail,
    vAirEff = vAirEff,
    tFixeAir = tFixe,
    year = catalog.year,
  };


  if (DECISION_LOG) {
    OpexDecide("EPOCH_BOUNDS", "roadMin=" + roadMin + " roadMax=" + roadMax
               + " roadGen=" + roadGenMax + " railMin=" + roadMax + " railAir=" + railAir
               + " railMax=" + railMax + " airMax=" + airMax
               + " airMin=" + catalog.bounds.airMin
               + " airSupply=" + airSupply
               + " vRail=" + vRail + " vAir=" + vAirEff.tointeger()
               + " tFixe=" + tFixe.tointeger() + " tpd=" + tpd.tointeger());
  }
}

function OpexComputeRoadToRailDistanceReviewed(catalog, bestBus, bestTrain, ticksPerDay)
{
  local roadMin = (AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP) * 2) + 1;
  if (bestBus == null || bestTrain == null || catalog.paxCargo < 0) {
    return roadMin;
  }

  local kStop = catalog.costRoadBusStop;
  local kGare = catalog.costStation;
  if (catalog.platformLength > 0) kGare = catalog.costStation * catalog.platformLength;
  local cTile = (catalog.costTrackPerTile * RAIL_TERRAIN_FACTOR) / 100;
  local kBus = AIEngine.GetPrice(bestBus);
  local kTrain = bestTrain.price;
  local nBus = 2;
  local num = 2 * (kGare - kStop) + (kTrain - nBus * kBus);

  local meanM = 0;
  local nProd = 0;
  foreach (town in catalog.towns) {
    local p = AITown.GetLastMonthProduction(town.id, catalog.paxCargo);
    if (p > 0) {
      meanM += p;
      nProd++;
    }
  }
  local M = (nProd > 0) ? (meanM / nProd) : 0;
  if (M < 1) M = 1;

  local vBus = AIEngine.GetMaxSpeed(bestBus).tofloat() * 0.8;
  local vRail = bestTrain.speed.tofloat();
  local tauBus = OpexDaysPerTile(vBus, ticksPerDay);
  local tauRail = OpexDaysPerTile(vRail, ticksPerDay);
  local refD = 20;
  local transitBus = refD.tofloat() * tauBus;
  local transitRail = refD.tofloat() * tauRail;
  local incRail = AICargo.GetCargoIncome(catalog.paxCargo, refD, transitRail.tointeger());
  local incBus = AICargo.GetCargoIncome(catalog.paxCargo, refD, transitBus.tointeger());
  local deltaM = incRail - incBus;
  if (deltaM <= 0) {
    return roadMin;
  }
  /* GetCargoIncome livre ici le gain TOTAL a refD, pas un gain par tuile.
   * L'equation qui isole d doit soustraire deux coefficients par tuile. */
  local deltaPerTile = deltaM.tofloat() / refD.tofloat();

  /* r_cible = 0,40 : ROI annuel vise pour amortir le capital fixe ferroviaire. */
  local denom = ((12.0 * M * deltaPerTile * 100.0) / 40.0) - cTile;
  if (denom <= 0) {
    return roadMin;
  }
  if (num <= 0) {
    return roadMin;
  }
  local d = num / denom;
  if (d < roadMin) d = roadMin;
  return d.tointeger();
}

function OpexComputeAirMaxDistanceReviewed(bestPlane, ticksPerDay, airportType, paxCargo)
{
  if (bestPlane == null) return 0;
  local physicalTiming = (SPEED_UNITS_FIX & 2) != 0;
  local planeDiv = physicalTiming ? 1.0 : OpexPlaneSpeedDivisor();
  local vAir = AIEngine.GetMaxSpeed(bestPlane).tofloat() / planeDiv;
  local tauAir = OpexDaysPerTile(vAir, ticksPerDay);
  local tFixe = physicalTiming ? OpexAirTaxiManeuverDays(bestPlane, airportType, airportType)
      : OpexAirManeuverDays(bestPlane, airportType, airportType, ticksPerDay, planeDiv);
  local range = AIEngine.GetMaximumOrderDistance(bestPlane);
  local horizon = OpexCargoTransitHorizon(paxCargo, 100);
  local calendarMax = horizon.tofloat() - tFixe;
  local rentable = OpexMapManhattanSpan();
  if (calendarMax > 0.0 && tauAir > 0.0) {
    rentable = (calendarMax / tauAir).tointeger();
    if (rentable < 1) rentable = 1;
  }
  if (range > 0 && range < rentable) return range;
  return rentable;
}

function OpexSidingOriginIndustryReviewed(line)
{
  if(!("originA" in line) || !AIMap.IsValidTile(line.originA)
      || !("stationA" in line) || !AIMap.IsValidTile(line.stationA)
      || !("cargo" in line)) return -1;
  local direct=AIIndustry.GetIndustryID(line.originA);
  if(AIIndustry.IsValidIndustry(direct)) return direct;
  /* 12 tiles: historical proximity bound, not derived from rail catchment
   * or industry size. */
  if(AIMap.DistanceManhattan(line.originA,line.stationA)>12
      || !AIStation.IsValidStation(AIStation.GetStationID(line.stationA))
      || !AICompany.IsMine(AITile.GetOwner(line.stationA))) return -1;
  local candidate=-1,matches=0,examined=0;
  // Same produced cargo list as GetLastMonthProduction. The VM may suspend
  // this loop, unlike a Valuate callback. Check uniqueness even past 1024.
  foreach(id,_ in AIIndustryList_CargoProducing(line.cargo)) {
    examined++;
    if(!AIIndustry.IsValidIndustry(id)
        || AIIndustry.GetLocation(id)!=line.originA
        || AIIndustry.GetLastMonthProduction(id,line.cargo)<=0) continue;
    candidate=id;matches++;
    if(matches>1) return -1;
  }
  if(matches!=1 || !AIIndustry.IsValidIndustry(candidate)
      || AIIndustry.GetLocation(candidate)!=line.originA
      || AIIndustry.GetLastMonthProduction(candidate,line.cargo)<=0) return -1;
  if(DECISION_LOG) OpexDiagLog("RS_SOURCE_RECOVER line="+line.lineId
      +" origin="+line.originA+" industry="+candidate
      +" examined="+examined+" matching="+matches);
  return candidate;
}

function OpexAirYearRailPrepBlockedReviewed(ai, candidate, curDate)
{
  if (ai == null || candidate == null) return true;
  if (!(("kind" in candidate) && ("cargo" in candidate)
      && ("src" in candidate) && ("dst" in candidate))) return true;
  if (("mode" in candidate) && candidate.mode != "rail") return true;
  local pairKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
  if (ai._railReadyStock != null && (pairKey in ai._railReadyStock)) return true;
  if (ai._railStockCooldown != null && (pairKey in ai._railStockCooldown)) {
    if (curDate <= ai._railStockCooldown[pairKey]) return true;
    delete ai._railStockCooldown[pairKey];
  }
  if (ai._abandonedPairs != null) {
    local abndKey = OpexAbandonedPairKey(candidate);
    if (abndKey in ai._abandonedPairs) return true;
  }
  if (candidate.kind != "pax") {
    /* src/dst sont des tuiles (OpexMakeCandidate), pas des IndustryID. */
    if (!AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(candidate.src)) || !OpexReviewPrepDestination(candidate)) return true;
  }
  return false;
}

function OpexRevalidateRailStockPlanReviewed(candidate, plan)
{
  if (candidate == null || plan == null) return { ok = false, reason = "null_plan" };

  local need = OpexEstimFinanceCapital("rail", candidate.capital, candidate.distance,
      ("capitalIsActual" in candidate) && candidate.capitalIsActual,
      ("immobilise" in candidate) ? candidate.immobilise : 0);
  local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (money < need) return { ok = false, reason = "cash" };

  if (!OpexRailVehicleSlotAvailable()) return { ok = false, reason = "no_vehicle_slot" };

  if (candidate.kind != "pax") {
    /* src/dst sont des tuiles (OpexMakeCandidate), pas des IndustryID. */
    if (!AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(candidate.src)) || !OpexReviewPrepDestination(candidate)) {
      return { ok = false, reason = "industry_closed" };
    }
  }

  local planA = plan.planA;
  local planB = plan.planB;
  local tiles = plan.tiles;
  if (planA == null || planB == null || tiles == null || tiles.len() < 3) {
    return { ok = false, reason = "invalid_plan_structure" };
  }

  local testMode = AITestMode();
  local stIdA = ("stationId" in planA) ? planA.stationId : AIStation.STATION_NEW;
  local stIdB = ("stationId" in planB) ? planB.stationId : AIStation.STATION_NEW;
  local okA = AIRail.BuildRailStation(planA.anchor, planA.direction, 1, planA.length, stIdA);
  local okB = AIRail.BuildRailStation(planB.anchor, planB.direction, 1, planB.length, stIdB);
  if (!okA || !okB) return { ok = false, reason = "station_blocked" };

  local trackRes = OpexTestRailTrack(tiles, (("structures" in plan) ? plan.structures : null));
  if (trackRes.failed > 0) {
    return {
      ok = false,
      reason = "track_blocked",
      failedSegments = trackRes.failed,
      firstSegment = trackRes.firstSegment,
      firstTile = trackRes.firstTile
    };
  }

  local depotFound = false;
  local offsets = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
    AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)
  ];
  for (local idx = 1; idx < tiles.len() - 1 && !depotFound; idx++) {
    local anchor = tiles[idx];
    foreach (offset in offsets) {
      local cand = anchor + offset;
      if (AIMap.IsValidTile(cand) && AIRail.BuildRailDepot(cand, anchor)) {
        depotFound = true;
        break;
      }
    }
  }
  if (!depotFound) return { ok = false, reason = "depot_blocked" };

  return { ok = true, reason = "ok" };
}

function OpexInstallRailReviewCases()
{
  if (RAIL_REVIEW_CASES & 128) ::OpexSidingOriginIndustry = OpexSidingOriginIndustryReviewed;
  if (RAIL_REVIEW_CASES & 32) ::OpexComputeRoadToRailDistance = OpexComputeRoadToRailDistanceReviewed;
  if (RAIL_REVIEW_CASES & 64) ::OpexComputeAirMaxDistance = OpexComputeAirMaxDistanceReviewed;
  if (RAIL_REVIEW_CASES & (16 | 64)) {
    if (SCALE_FIX & 8) {
      ::OpexRefreshEpochBoundsBeforeScaled = OpexRefreshEpochBoundsReviewed;
    } else {
      ::OpexRefreshEpochBounds = OpexRefreshEpochBoundsReviewed;
    }
  }
  if (RAIL_REVIEW_CASES & 8) {
    ::OpexLineEconomicsBeforeReviewed <- OpexLineEconomics;
    ::OpexLineEconomics = OpexLineEconomicsReviewed;
  }
  if (RAIL_REVIEW_CASES & 4) {
    ::OpexAirYearRailPrepBlocked = OpexAirYearRailPrepBlockedReviewed;
    OpexAI._revalidateRailStockPlan <- OpexRevalidateRailStockPlanReviewed;
  }
  if (RAIL_REVIEW_CASES & 3) ::OpexRailLineHealthStep = OpexRailLineHealthStepReviewed;
}
