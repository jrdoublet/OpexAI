// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Transport aerien. Sondage, construction des aeroports et annulation des travaux. */

function OpexAirRollback(airportA, airportB, planes, pairKey = "")
{
  local airports = [];
  if (airportB != null) airports.append(airportB);
  if (airportA != null && airportA != airportB) airports.append(airportA);
  local ticket = { version = 1, vehicles = clone planes, airports = airports,
      pairKey = pairKey, nextDate = 0 };
  local traceId = "";
  /* Enregistrer AVANT toute commande susceptible de suspendre / sauvegarder. */
  OPEX_AIR_ROLLBACKS.append(ticket);
  if (LARGE_MAP_SITE_CACHE) OPEX_AIR_ROLLBACK_REVISION++;
  OpexAirInvalidateSiteValidity();
  if (OpexAirContinueRollback(ticket)) {
    OPEX_AIR_ROLLBACKS.pop();
    if (LARGE_MAP_SITE_CACHE) OPEX_AIR_ROLLBACK_REVISION++;
    if (OpexProbeText()) OpexDiagLog("AIR_ROLLBACK_DONE pair=" + pairKey + " immediate=1");
  }
  else AILog.Warning("AIR_ROLLBACK_PENDING pair=" + pairKey
      + " vehicles=" + ticket.vehicles.len() + " airports=" + ticket.airports.len());
  return traceId;
}

/* Joindre a la gare de l'aeroport des arrets de bus traversants, comme les gares par morceaux d'AAAHogEx.
 * Ces arrets etendent l'aire de captage de l'aeroport jusqu'au coeur de la ville hote,
 * captant les passagers directement a l'aeroport sans aucun vehicule routier ni frais de transfert. */
function OpexAirBuildJoinedStops(airportTile, stationId, airport, town, paxCargo, pending = null)
{
  local summary = { count = 0, monthlyPax = 0 };
  if (!OpexLevelAllows("air_joined_road_stops")) return summary;
  if (!AIStation.IsValidStation(stationId)) return summary;
  /* Selection gloutonne par production ajoutee, partagee avec
   * la prediction OpexAirPredictJoinedStops, sans plafond AIR_JOINED_STOP_LIMIT.
   * monthlyPax y est la somme des tuiles productrices ajoutees (marginales). */
  local pick = OpexAirJoinedAllSelect(airportTile, airport, town, paxCargo, stationId, true);
  summary.count = pick.tiles.len();
  summary.monthlyPax = pick.marginalTotal;
  return summary;
}

/* Probe seule (probe_air_finance_margin) : attribue a `key` la part du cout deja
 * depense qui n'est pas encore ventilee dans `brk`. Simple lecture du compteur
 * `costs` de l'appelant : ce helper ne cree aucun compteur, donc ne peut pas
 * effacer le cout vu par l'appelant. */
function OpexAirCostBreakdownMark(costs, brk, key)
{
  local spent = costs.GetCosts();
  local booked = brk.levelA + brk.airportA + brk.levelB + brk.airportB + brk.planes + brk.stops;
  brk[key] = spent - booked;
}

/* Construit une ligne aerienne complete. Le caller a deja mesure la recherche des sites et
 * verifie le budget monetaire. Rend toujours une table, jamais une exception. */
function OpexBuildAirRoute(catalog, budget, plan)
{
  local result = { ok = false, reason = "", opcodes = 0, error = 0, errorText = "", stationA = null,
                   stationB = null, vehicle = null, vehicles = [], actualCost = 0,
                   plannedCapital = (("capital" in plan) ? plan.capital : 0),
                   joinedStopsA = 0, joinedStopsB = 0, joinedMonthlyPax = 0,
                   joinedMonthlyPaxA = 0, joinedMonthlyPaxB = 0,
                   joinedRawMonthlyPax = 0, joinedRawMonthlyPaxA = 0, joinedRawMonthlyPaxB = 0,
                   joinedStopCost = 0, recoveryTraceId = "", orphanRetained = false };
  /* Un nouvel essai ne doit pas dupliquer le service ni reutiliser un aeroport
   * promis a la demolition pendant la liquidation du chantier precedent. */
  if (OpexAirRecoveryBlocksPlan(plan)) {
    result.reason = "RECOVERY";
    return result;
  }

  /* Reverifier le plafond d'avions juste avant la premiere depense. */
  local plannedAir = (("planes" in plan) && plan.planes > 0) ? plan.planes : 1;
  if (!MODE_AIR || !OpexVehicleSlotAvailable(AIVehicle.VT_AIR, plannedAir)) {
    result.reason = "NOSLOT";
    OpexDecide("VEHICLE_SLOT", "mode=air planned=" + plannedAir + " reason=NOSLOT");
    return result;
  }

  /* Garde finale, avant toute depense : pas de second aeroport Opex dans une ville qui en a
   * deja un, quel que soit le chemin du plan (niveau 2 seulement, difficulty.nut). Echec
   * durable : la paire est abandonnee comme les autres impossibilites. */
  if (!OpexLevelAllows("second_airport_same_town")) {
    local takenTown = OpexAirPlanOwnTownTaken(plan);
    if (takenTown >= 0) {
      result.reason = "SAMETOWN";
      if (DECISION_LOG) OpexDecide("AIR_SAME_TOWN", "town=" + takenTown + " reason=SAMETOWN");
      return result;
    }
  }

  /* Garde finale du niveau Easy, avant toute depense : la regle d'aeroport du niveau tient
   * quel que soit le chemin du plan (un concurrent a pu s'installer depuis la recherche).
   * Echec durable comme SAMETOWN : la paire part en refroidissement (ABANDON_COOLDOWN_DAYS),
   * puis la recherche rejuge la ville. Medium et Hard : la seule lecture du drapeau. */
  if (OPEX_LEVEL_LIMITS) {
    local levelEnd = "A";
    local levelTown = OpexAirPlanEndLevelRefusedTown(plan, levelEnd, catalog);
    if (levelTown < 0) {
      levelEnd = "B";
      levelTown = OpexAirPlanEndLevelRefusedTown(plan, levelEnd, catalog);
    }
    if (levelTown >= 0) {
      result.reason = "LEVEL";
      if (DECISION_LOG) {
        local feature = OpexLevelAllows("airport_rival_town") ? "preempt_last_airport_slot" : "airport_rival_town";
        OpexDecide("LEVEL_SKIP", "feature=" + feature + " town=" + levelTown + " stage=build end=" + levelEnd);
      }
      return result;
    }
  }

  local spBuild = null;
  local airportA = null;
  local airportB = null;
  local plane = null;
  local airportErrorA = 0;
  local airportErrorTextA = "";
  local airportErrorB = 0;
  local airportErrorTextB = "";

  local airport = ("airport" in plan) ? plan.airport : catalog.airport;
  local planeChoice = ("plane" in plan) ? plan.plane : catalog.plane;
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;

  /* Shadow uniquement sur newpair. Le shadow ne peut jamais
   * retourner PREB ni invalider le cache : la route est TOUJOURS construite. */

  /* air_cost_probe : le cout REEL de la ligne aerienne, nivellement, aeroports, avions et
   * demolitions de repli compris. Symetrique du `costs` de builder_rail.nut. */
  local costs = AIAccounting();
  /* Sonde probe_air_finance_margin : ventilation du cout reel par etape, lue sur le
   * compteur `costs` ci-dessus (aucun autre compteur n'est cree ici). Nul au defaut. */
  local brk = null;

  budget.begin();

  if (reuseA) {
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.airport_a") : null;
    if (AIAirport.IsAirportTile(plan.siteA.anchor) &&
        OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(plan.siteA.anchor),
                                   planeChoice.planeType)) {
      airportA = plan.siteA.anchor;
    }
    if (spBuild != null) OpexSpanEnd(spBuild);
  } else {
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.level_a") : null;
    OpexAirInvalidateSiteValidity();
    local levelA = OpexAirLevelFootprint(plan.siteA.anchor, airport, plan.siteA.town.id);
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "levelA");
    if (spBuild != null) OpexSpanEnd(spBuild);
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.airport_a") : null;
    local okA = levelA.ok && AIAirport.BuildAirport(plan.siteA.anchor, airport.type, AIStation.STATION_NEW);
    if (!levelA.ok) {
      airportErrorA = levelA.error;
      airportErrorTextA = levelA.errorText;
    } else if (!okA) {
      local errorA = AIError.GetLastError();
      if (errorA == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
        OpexBoostTownRating(plan.siteA.town.id, 800, 40);
        okA = AIAirport.BuildAirport(plan.siteA.anchor, airport.type, AIStation.STATION_NEW);
        if (!okA) {
          airportErrorA = AIError.GetLastError();
          airportErrorTextA = AIError.GetLastErrorString();
        }
      } else {
        airportErrorA = errorA;
        airportErrorTextA = AIError.GetLastErrorString();
      }
    }
    if (okA && AIAirport.IsAirportTile(plan.siteA.anchor)) airportA = plan.siteA.anchor;
    if (airportA != null) OpexAirServedInvalidate();
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "airportA");
    if (spBuild != null) OpexSpanEnd(spBuild);
  }
  if (airportA == null) {
    if (!reuseA) {
      OpexAirInvalidateCachedSite(plan.siteA, airport);
      result.error = airportErrorA;
      result.errorText = airportErrorTextA;
    }
    result.opcodes += budget.end("build_airports");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    result.reason = reuseA ? "HUB" : "AFAIL";
    return result;
  }

  /* Easy : les travaux du premier bout ont pris du temps (nivellement, mairie, pose) et
   * un concurrent a pu s'installer depuis la garde. Le second bout neuf est rejuge juste avant ses
   * propres travaux. Refus : le premier bout suit la politique d'un echec du second (BFAIL), le
   * terrain du second n'est pas marque invalide et la paire part en refroidissement comme a la
   * garde. Medium et Hard : la seule lecture du drapeau. */
  if (OPEX_LEVEL_LIMITS && !reuseA && !reuseB) {
    local lateTown = OpexAirPlanEndLevelRefusedTown(plan, "B", catalog);
    if (lateTown >= 0) {
      result.opcodes += budget.end("build_airports");
      if (AIGameSettings.GetValue("economy.infrastructure_maintenance") == 0) result.orphanRetained = true;
      else result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, null, []);
      result.actualCost = costs != null ? costs.GetCosts() : 0;
      result.reason = "LEVEL";
      if (DECISION_LOG) {
        local lateFeature = OpexLevelAllows("airport_rival_town") ? "preempt_last_airport_slot" : "airport_rival_town";
        OpexDecide("LEVEL_SKIP", "feature=" + lateFeature + " town=" + lateTown + " stage=build_second end=B");
      }
      return result;
    }
  }

  if (reuseB) {
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.airport_b") : null;
    if (AIAirport.IsAirportTile(plan.siteB.anchor) &&
        OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(plan.siteB.anchor),
                                   planeChoice.planeType)) {
      airportB = plan.siteB.anchor;
    }
    if (spBuild != null) OpexSpanEnd(spBuild);
  } else {
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.level_b") : null;
    OpexAirInvalidateSiteValidity();
    /* Autopsie geometrique passive : les deux photos encadrent seulement le
     * nivellement de B, avant la pose. Aucun releve au defaut OFF ; aucune
     * lecture du shadow par les choix ou la validation du chantier. */
    local levelBShadow = null;
    local levelB = OpexAirLevelFootprint(plan.siteB.anchor, airport, plan.siteB.town.id,
                                        levelBShadow);
    if (levelBShadow != null) {
      levelBShadow.after <- OpexAirBLevelTerrainSnapshot(plan.siteB.anchor, airport);
      levelBShadow.cashAfter <- AICompany.GetBankBalance(AICompany.COMPANY_SELF);
      result.preBLevelShadow <- levelBShadow;
    }
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "levelB");
    if (spBuild != null) OpexSpanEnd(spBuild);
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.airport_b") : null;
    local okB = levelB.ok && AIAirport.BuildAirport(plan.siteB.anchor, airport.type, AIStation.STATION_NEW);
    if (!levelB.ok) {
      airportErrorB = levelB.error;
      airportErrorTextB = levelB.errorText;
    } else if (!okB) {
      local errorB = AIError.GetLastError();
      if (errorB == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
        OpexBoostTownRating(plan.siteB.town.id, 800, 40);
        okB = AIAirport.BuildAirport(plan.siteB.anchor, airport.type, AIStation.STATION_NEW);
        if (!okB) {
          airportErrorB = AIError.GetLastError();
          airportErrorTextB = AIError.GetLastErrorString();
        }
      } else {
        airportErrorB = errorB;
        airportErrorTextB = AIError.GetLastErrorString();
      }
    }
    if (okB && AIAirport.IsAirportTile(plan.siteB.anchor)) airportB = plan.siteB.anchor;
    if (airportB != null) OpexAirServedInvalidate();
    /* Diagnostic du maillon reel : distinguer echec de LevelTiles/verification
     * physique et refus de BuildAirport APRES nivellement reussi. Aucun effet
     * hors sonde ni sur l'issue du chantier. */
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "airportB");
    if (spBuild != null) OpexSpanEnd(spBuild);
  }
  result.opcodes += budget.end("build_airports");
  if (airportB == null) {
    if (!reuseB) {
      OpexAirInvalidateCachedSite(plan.siteB, airport);
      result.error = airportErrorB;
      result.errorText = airportErrorTextB;
    }
    /* A neuf conserve si l'entretien d'infra est coupe (politique historique). */
    local keepOrphan = (AIGameSettings.GetValue("economy.infrastructure_maintenance") == 0);
    if (!keepOrphan) {
      result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, null, []);
    } else result.orphanRetained = !reuseA;
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
    result.reason = reuseB ? "HUBB" : "BFAIL";
    /* L'aeroport A neuf et conserve est un actif, pas une perte liquidee.
     * La provenance sera jointe hors moteur au premier service du meme
     * (anchor, station). Aucun etat de Save/Load ni calcul hors sonde. */
    return result;
  }

  local stationA = AIStation.GetStationID(airportA);
  local stationB = AIStation.GetStationID(airportB);
  if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB)) {
    result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, []);
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
    result.reason = "STNFAIL";
    return result;
  }
  local hangar = AIAirport.GetHangarOfAirport(airportA);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) {
    result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, []);
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
    result.reason = "HANGAR";
    return result;
  }

  budget.begin();
  spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.plane") : null;
  local allowed = OpexModeAllowedByGame("air");
  if (allowed) plane = AIVehicle.BuildVehicleWithRefit(hangar, planeChoice.id, catalog.paxCargo);
  if (!allowed || !AIVehicle.IsValidVehicle(plane)) {
    if (spBuild != null) OpexSpanEnd(spBuild);
    if (allowed) {
      result.error = AIError.GetLastError();
      result.errorText = AIError.GetLastErrorString();
    }
    result.opcodes += budget.end("build_aircraft");
    result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, []);
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
    result.reason = allowed ? "PLANE" : "MODE";
    return result;
  }
  if (spBuild != null) OpexSpanEnd(spBuild);

  local airFlagsA = AIOrder.OF_NONE;
  spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.orders") : null;
  local airFlagsB = AIOrder.OF_NONE;
  local okOrderA = AIOrder.AppendOrder(plane, airportA, airFlagsA);
  local errorA = okOrderA ? 0 : AIError.GetLastError();
  local okOrderB = AIOrder.AppendOrder(plane, airportB, airFlagsB);
  local errorB = okOrderB ? 0 : AIError.GetLastError();
  local ordersOk = okOrderA && okOrderB && AIOrder.GetOrderCount(plane) == 2;
  if (!ordersOk) {
    if (spBuild != null) OpexSpanEnd(spBuild);
    result.error = !okOrderA ? errorA : errorB;
    result.errorText = AIError.GetLastErrorString();
    result.opcodes += budget.end("build_aircraft");
    result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, [plane],
      OpexAirPairKey(plan.siteA, plan.siteB));
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
    result.reason = "ORDFAIL";
    return result;
  }
  if (spBuild != null) OpexSpanEnd(spBuild);
  local built = [plane];
  spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.plane") : null;
  local wanted = ("planes" in plan) ? plan.planes : 1;
  /* Depart oppose pour le second avion du choix un/deux avions. */
  local hangarB = (wanted == 2)
      ? AIAirport.GetHangarOfAirport(airportB) : null;
  for (local i = 1; i < wanted; i++) {
    local fromB = (i % 2 == 1) && hangarB != null && AIMap.IsValidTile(hangarB)
        && AIAirport.IsHangarTile(hangarB);
    if (!OpexModeAllowedByGame("air")) break;
    local extra = AIVehicle.CloneVehicle(fromB ? hangarB : hangar, plane, true);
    if (fromB && AIVehicle.IsValidVehicle(extra)) AIOrder.SkipToOrder(extra, 1);
    if (!AIVehicle.IsValidVehicle(extra)) {
      local engine = AIVehicle.GetEngineType(plane);
      if (!OpexModeAllowedByGame("air")) break;
      extra = AIVehicle.BuildVehicleWithRefit(hangar, engine, catalog.paxCargo);
      if (AIVehicle.IsValidVehicle(extra) && !AIOrder.ShareOrders(extra, plane)) {
        if (spBuild != null) OpexSpanEnd(spBuild);
        result.error = AIError.GetLastError();
        result.errorText = AIError.GetLastErrorString();
        built.append(extra);
        result.opcodes += budget.end("build_aircraft");
        result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, built,
          OpexAirPairKey(plan.siteA, plan.siteB));
        result.actualCost = costs != null ? costs.GetCosts() : 0;
        if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
        result.reason = "ORDFAIL";
        return result;
      }
    }
    if (!AIVehicle.IsValidVehicle(extra)) {
      break;
    }
    built.append(extra);
  }
  foreach (aircraft in built) {
    if (!AIVehicle.StartStopVehicle(aircraft)) {
      if (spBuild != null) OpexSpanEnd(spBuild);
      result.error = AIError.GetLastError();
      result.errorText = AIError.GetLastErrorString();
      result.opcodes += budget.end("build_aircraft");
        result.recoveryTraceId = OpexAirRollback(reuseA ? null : airportA, reuseB ? null : airportB, built,
          OpexAirPairKey(plan.siteA, plan.siteB));
      result.actualCost = costs != null ? costs.GetCosts() : 0;
      if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");
      result.reason = "START";
      return result;
    }
  }
  if (spBuild != null) OpexSpanEnd(spBuild);
  result.opcodes += budget.end("build_aircraft");
  if (brk != null) OpexAirCostBreakdownMark(costs, brk, "planes");

  {
    spBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("build.air.joined") : null;
    local beforeStops = costs != null ? costs.GetCosts() : 0;
    if (!reuseA) {
      local joinedA = OpexAirBuildJoinedStops(airportA, stationA, airport, plan.siteA.town, catalog.paxCargo,
          reuseB ? null : stationB);
      result.joinedStopsA = joinedA.count;
      result.joinedRawMonthlyPaxA = joinedA.monthlyPax;
      result.joinedRawMonthlyPax += joinedA.monthlyPax;
      result.joinedMonthlyPaxA = OpexAirJoinedMarginalProduction(
          stationA, airportA, airport.type, catalog.paxCargo);
      result.joinedMonthlyPax += result.joinedMonthlyPaxA;
    }
    if (!reuseB) {
      local joinedB = OpexAirBuildJoinedStops(airportB, stationB, airport, plan.siteB.town, catalog.paxCargo);
      result.joinedStopsB = joinedB.count;
      result.joinedRawMonthlyPaxB = joinedB.monthlyPax;
      result.joinedRawMonthlyPax += joinedB.monthlyPax;
      result.joinedMonthlyPaxB = OpexAirJoinedMarginalProduction(
          stationB, airportB, airport.type, catalog.paxCargo);
      result.joinedMonthlyPax += result.joinedMonthlyPaxB;
    }
    local afterStops = costs != null ? costs.GetCosts() : beforeStops;
    result.joinedStopCost = afterStops - beforeStops;
    if (result.joinedStopCost < 0) result.joinedStopCost = 0;
    if (brk != null) brk.stops = result.joinedStopCost;
    if (spBuild != null) OpexSpanEnd(spBuild);
  }

  result.actualCost = costs != null ? costs.GetCosts() : 0;
  result.ok = true;
  result.reason = "OK";
  result.stationA = airportA;
  result.stationB = airportB;
  result.vehicle = plane;
  result.vehicles = built;
  result.capacity <- AIVehicle.GetCapacity(plane, catalog.paxCargo);
  OpexAirMeasureBuiltEconomics(catalog, plan, result);
  if (EQUIPMENT_ROI_PROBE) {
    OpexProbeEquipmentLog("mode=air phase=post_refit selected=" + planeChoice.id
        + " cargo=" + catalog.paxCargo
        + " selected_refit=" + (planeChoice.defaultCargo != catalog.paxCargo ? 1 : 0)
        + " catalog_capacity=" + planeChoice.capacity + " actual_capacity=" + result.capacity
        + " capacity_delta=" + (result.capacity - planeChoice.capacity));
  }
  result.reusedA <- reuseA;
  if (AIR_CATCHMENT_PROBE) {
    local probeOps = 0;
    probeOps += OpexAirCatchmentProbeEndpoint(catalog, stationA, airportA, plan.siteA.town.id,
                                             result.joinedRawMonthlyPaxA,
                                             result.joinedMonthlyPaxA, reuseA, "A");
    probeOps += OpexAirCatchmentProbeEndpoint(catalog, stationB, airportB, plan.siteB.town.id,
                                             result.joinedRawMonthlyPaxB,
                                             result.joinedMonthlyPaxB, reuseB, "B");
    local predictedAnnualProfit = (("economics" in plan) && plan.economics != null
        && ("profitAnnual" in plan.economics)) ? plan.economics.profitAnnual : 0;
    local predictedAnnualRevenue = (("economics" in plan) && plan.economics != null
        && ("revenueAnnual" in plan.economics)) ? plan.economics.revenueAnnual : 0;
    local routeDivA = reuseA && ("routes" in plan.siteA) ? plan.siteA.routes + 1 : 1;
    local routeDivB = reuseB && ("routes" in plan.siteB) ? plan.siteB.routes + 1 : 1;
    OpexAirCatchmentLog("AIR_CATCHMENT_BUILD",
        "arm=" + (("arm" in plan) ? plan.arm : "unknown")
        + " base_source=town_population_proxy"
        + " base_monthly=" + plan.monthlyPax
        + " route_div_a=" + routeDivA + " route_div_b=" + routeDivB
        + " reserve_stop_cost=" + (("joinedStopReserve" in plan) ? plan.joinedStopReserve : 0)
        + " actual_stop_cost=" + result.joinedStopCost + " stop_limit=" + AIR_JOINED_STOP_LIMIT
        + " stops_a=" + result.joinedStopsA + " stops_b=" + result.joinedStopsB
        + " model_joined_a=" + result.joinedMonthlyPaxA
        + " model_joined_b=" + result.joinedMonthlyPaxB
        + " model_joined_total=" + result.joinedMonthlyPax
        + " predicted_annual_profit=" + predictedAnnualProfit
        + " predicted_annual_revenue=" + predictedAnnualRevenue
        + " raw_joined_a=" + result.joinedRawMonthlyPaxA
        + " raw_joined_b=" + result.joinedRawMonthlyPaxB
        + " raw_joined_total=" + result.joinedRawMonthlyPax
        + " reuse_a=" + (reuseA ? 1 : 0) + " reuse_b=" + (reuseB ? 1 : 0)
        + " planned_capital=" + result.plannedCapital + " actual_cost=" + result.actualCost
        + " probe_ops=" + probeOps);
  }
  OpexAirReconcileActualBuild(catalog, plan, result);
  return result;
}
