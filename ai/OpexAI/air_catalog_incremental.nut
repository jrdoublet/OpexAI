// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Catalogue aerien incremental, rejeu et mesures. */
/* Le cache est indexe sur la geometrie physique, jamais sur l'ordre du tableau de sites.
 * Les objets economics restent immuables jusqu'a leur copie dans le plan candidat. */
function OpexAirCatalogSiteKey(site)
{
  return site.town.id + ":" + site.anchor + ":"
      + (("stationId" in site) ? site.stationId : -1);
}

/* Le suivi des revisions ne donne que le nom de couche. Comparer les empreintes des stations AIR
 * une fois au bump permet de garder les plans sans lien avec la ligne modifiee. */
function OpexAirCatalogRefreshStations(lines)
{
  local nextLines = {};
  local changed = false;
  if (lines != null) foreach (line in lines) {
    if (!("mode" in line) || line.mode != "air"
        || !("stationA" in line) || !("stationB" in line)) continue;
    local a = OpexAirLineStationId(line, 0);
    local b = OpexAirLineStationId(line, 1);
    if (a >= 0) nextLines.rawset(a,
        (a in nextLines ? nextLines[a] : "") + b + ";");
    if (b >= 0) nextLines.rawset(b,
        (b in nextLines ? nextLines[b] : "") + a + ";");
  }
  foreach (stationId, signature in nextLines) {
    if (!(stationId in OPEX_AIR_CAT_STATION_LINES)
        || OPEX_AIR_CAT_STATION_LINES[stationId] != signature) {
      changed = true;
      OPEX_AIR_CAT_STATION_REV.rawset(stationId,
          (stationId in OPEX_AIR_CAT_STATION_REV
              ? OPEX_AIR_CAT_STATION_REV[stationId] : 0) + 1);
    }
  }
  foreach (stationId, signature in OPEX_AIR_CAT_STATION_LINES) {
    if (!(stationId in nextLines)) {
      changed = true;
      OPEX_AIR_CAT_STATION_REV.rawset(stationId,
        (stationId in OPEX_AIR_CAT_STATION_REV
            ? OPEX_AIR_CAT_STATION_REV[stationId] : 0) + 1);
    }
  }
  OPEX_AIR_CAT_STATION_LINES = nextLines;
  /* Une autre gare peut concurrencer le catchment de cette extremite.
   * Invalider le cache enfant, pas tous les choix du catalogue parent. */
  if (changed) OpexAirInvalidateEndpointGeo();
}

function OpexAirCatalogCompareTownPrio(a, b)
{
  local scoreA = a.id in OPEX_AIR_CAT_TOWN_PRIORITY ? OPEX_AIR_CAT_TOWN_PRIORITY[a.id] : -1.0;
  local scoreB = b.id in OPEX_AIR_CAT_TOWN_PRIORITY ? OPEX_AIR_CAT_TOWN_PRIORITY[b.id] : -1.0;
  if (scoreA > scoreB) return -1;
  if (scoreA < scoreB) return 1;
  if (a.pop > b.pop) return -1;
  if (a.pop < b.pop) return 1;
  return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0);
}

function OpexAirCatalogRankDirtyTowns()
{
  OPEX_AIR_CAT_TOWN_PRIORITY.clear();
  local today = AIDate.GetCurrentDate();
  foreach (key, entry in OPEX_AIR_CATALOG_CACHE) {
    local dirty = entry.airportRev != (entry.airportType in OPEX_AIR_CAT_AIRPORT_REV
        ? OPEX_AIR_CAT_AIRPORT_REV[entry.airportType] : 0)
        || entry.townA != (entry.townAId in OPEX_AIR_CAT_TOWN_REV
            ? OPEX_AIR_CAT_TOWN_REV[entry.townAId] : 0)
        || entry.townB != (entry.townBId in OPEX_AIR_CAT_TOWN_REV
            ? OPEX_AIR_CAT_TOWN_REV[entry.townBId] : 0)
        || entry.stationRevA != (entry.stationAId in OPEX_AIR_CAT_STATION_REV
            ? OPEX_AIR_CAT_STATION_REV[entry.stationAId] : 0)
        || entry.stationRevB != (entry.stationBId in OPEX_AIR_CAT_STATION_REV
            ? OPEX_AIR_CAT_STATION_REV[entry.stationBId] : 0)
        || entry.airportLearn != (entry.airportType in OPEX_AIR_CAT_AIRPORT_LEARN_REV
            ? OPEX_AIR_CAT_AIRPORT_LEARN_REV[entry.airportType] : 0)
        || entry.hubLearnA != (entry.stationAId in OPEX_AIR_CAT_HUB_LEARN_REV
            ? OPEX_AIR_CAT_HUB_LEARN_REV[entry.stationAId] : 0)
        || entry.hubLearnB != (entry.stationBId in OPEX_AIR_CAT_HUB_LEARN_REV
            ? OPEX_AIR_CAT_HUB_LEARN_REV[entry.stationBId] : 0)
        || entry.armLearn != (entry.arm in OPEX_AIR_CAT_ARM_LEARN_REV
            ? OPEX_AIR_CAT_ARM_LEARN_REV[entry.arm] : 0)
        || today - entry.date >= 365;
    if (!dirty) continue;
    local score = entry.lastScore;
    if (!(entry.townAId in OPEX_AIR_CAT_TOWN_PRIORITY)
        || OPEX_AIR_CAT_TOWN_PRIORITY[entry.townAId] < score)
      OPEX_AIR_CAT_TOWN_PRIORITY.rawset(entry.townAId, score);
    if (!(entry.townBId in OPEX_AIR_CAT_TOWN_PRIORITY)
        || OPEX_AIR_CAT_TOWN_PRIORITY[entry.townBId] < score)
      OPEX_AIR_CAT_TOWN_PRIORITY.rawset(entry.townBId, score);
  }
}

/* Le snapshot appartient a une election. Ne jamais recalculer une moitie
 * avec les services/invariants de l'election precedente sur le meme objet. */
function OpexAirCatalogClearPlanState(plan)
{
  foreach (field in ["airRouteDemand", "airStationServiceA", "airStationServiceB",
      "sharedAircraftInputs", "shadowMonthlyDemand", "chosenAircraftEngineId", "chosenMailCapacityKnown",
      "airDemandEstimateTicks", "airDemandEstimateOps", "sharedAircraftInputTicks", "sharedAircraftInputOps",
      "aircraftScanTicks", "aircraftScanOps", "aircraftEvaluations",
      "knownAircraftCount", "totalAircraftEvalOps", "sameTickAircraftEvalOps",
      "sameTickAircraftEvaluations", "winningAircraftEvalTicks", "winningAircraftEvalOps"]) {
    if (field in plan) delete plan[field];
  }
}

function OpexAirCatalogChoice(catalog, plan, lines)
{
  local cacheMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  local key = plan.arm + "|" + plan.airport.type + "|"
      + OpexAirCatalogSiteKey(plan.siteA) + "|"
      + OpexAirCatalogSiteKey(plan.siteB) + "|"
      + (plan.reuseA ? 1 : 0) + "|" + (plan.reuseB ? 1 : 0);
  plan.airRouteCatalogKey <- key;
  local date = AIDate.GetCurrentDate();
  local revA = plan.siteA.town.id in OPEX_AIR_CAT_TOWN_REV
      ? OPEX_AIR_CAT_TOWN_REV[plan.siteA.town.id] : 0;
  local revB = plan.siteB.town.id in OPEX_AIR_CAT_TOWN_REV
      ? OPEX_AIR_CAT_TOWN_REV[plan.siteB.town.id] : 0;
  local airportRev = plan.airport.type in OPEX_AIR_CAT_AIRPORT_REV
      ? OPEX_AIR_CAT_AIRPORT_REV[plan.airport.type] : 0;
  local airportLearn = plan.airport.type in OPEX_AIR_CAT_AIRPORT_LEARN_REV
      ? OPEX_AIR_CAT_AIRPORT_LEARN_REV[plan.airport.type] : 0;
  local stationA = OpexAirHubStationId(plan.siteA, plan.reuseA);
  local stationB = OpexAirHubStationId(plan.siteB, plan.reuseB);
  local stationRevA = stationA in OPEX_AIR_CAT_STATION_REV
      ? OPEX_AIR_CAT_STATION_REV[stationA] : 0;
  local stationRevB = stationB in OPEX_AIR_CAT_STATION_REV
      ? OPEX_AIR_CAT_STATION_REV[stationB] : 0;
  local hubLearnA = stationA in OPEX_AIR_CAT_HUB_LEARN_REV
      ? OPEX_AIR_CAT_HUB_LEARN_REV[stationA] : 0;
  local hubLearnB = stationB in OPEX_AIR_CAT_HUB_LEARN_REV
      ? OPEX_AIR_CAT_HUB_LEARN_REV[stationB] : 0;
  local armLearn = plan.arm in OPEX_AIR_CAT_ARM_LEARN_REV
      ? OPEX_AIR_CAT_ARM_LEARN_REV[plan.arm] : 0;
  local reason = "new";
  if (key in OPEX_AIR_CATALOG_CACHE) {
    local entry = OPEX_AIR_CATALOG_CACHE[key];
    if (entry.airportRev != airportRev) reason = "engine";
    else if (entry.townA != revA || entry.townB != revB) reason = "town";
    else if (entry.stationRevA != stationRevA || entry.stationRevB != stationRevB
        || entry.routes != plan.hubRoutes) reason = "station";
    else if (entry.airportLearn != airportLearn || entry.hubLearnA != hubLearnA
        || entry.hubLearnB != hubLearnB || entry.armLearn != armLearn) reason = "learning";
    else if (date - entry.date >= 365) reason = "age";
    else if (entry.distance != plan.distance
        || entry.airportPrice != plan.airport.price
        || entry.airportMaintenance != plan.airport.maintenance) reason = "input";
    else {
      OpexAirCatalogClearPlanState(plan);
      if (entry.demand != null) plan.airRouteDemand <- entry.demand;
      if (entry.serviceA != null) plan.airStationServiceA <- entry.serviceA;
      if (entry.serviceB != null) plan.airStationServiceB <- entry.serviceB;
      if (entry.engineStatic != null) plan.sharedAircraftInputs <- entry.engineStatic;
      if (entry.shadowMonthly != null) plan.shadowMonthlyDemand <- entry.shadowMonthly;
      if (entry.choice != null) {
        plan.chosenAircraftEngineId <- entry.choice.plane.id;
        plan.chosenMailCapacityKnown <- entry.mailKnown;
      }
      if (cacheMark != null) OpexSpanAgg("air.trip_model.cache", cacheMark);
      return entry.choice;
    }
  }
  if (cacheMark != null) OpexSpanAgg("air.trip_model.cache", cacheMark);
  OpexAirCatalogClearPlanState(plan);
  /* Les revisions locales suffisent pour ville/station. Pour un changement
   * d'entrees ou l'expiration, ne pas laisser le cache enfant annuler le miss.
   * Le flag reste local au calcul, jamais dans le snapshot publie. */
  plan.refreshAirportEndpoints <- reason == "input" || reason == "age";
  if (plan.refreshAirportEndpoints) OpexAirInvalidateEndpointGeo();
  local choice = null;
  try {
    choice = OpexAirChooseRoutePlane(catalog, plan, lines);
  } catch (error) {
    delete plan.refreshAirportEndpoints;
    throw error;
  }
  delete plan.refreshAirportEndpoints;
  OPEX_AIR_CATALOG_CACHE.rawset(key, {
    choice = choice, date = date, airportRev = airportRev,
    townA = revA, townB = revB, stationRevA = stationRevA,
    stationRevB = stationRevB, airportLearn = airportLearn,
    hubLearnA = hubLearnA, hubLearnB = hubLearnB, armLearn = armLearn,
    airportType = plan.airport.type, arm = plan.arm,
    townAId = plan.siteA.town.id, townBId = plan.siteB.town.id,
    stationAId = stationA, stationBId = stationB,
    lastScore = (key in OPEX_AIR_CATALOG_CACHE)
        ? OPEX_AIR_CATALOG_CACHE[key].lastScore
        : (choice != null && choice.economics != null && choice.economics.capital > 0
            ? choice.economics.profitAnnual.tofloat() / choice.economics.capital : 0.0),
    routes = plan.hubRoutes,
    distance = plan.distance, monthlyPax = plan.monthlyPax,
    airportPrice = plan.airport.price,
    airportMaintenance = plan.airport.maintenance,
    demand = ("airRouteDemand" in plan) ? plan.airRouteDemand : null,
    serviceA = ("airStationServiceA" in plan) ? plan.airStationServiceA : null,
    serviceB = ("airStationServiceB" in plan) ? plan.airStationServiceB : null,
    engineStatic = ("sharedAircraftInputs" in plan) ? plan.sharedAircraftInputs : null,
    shadowMonthly = ("shadowMonthlyDemand" in plan) ? plan.shadowMonthlyDemand : null,
    mailKnown = ("chosenMailCapacityKnown" in plan) ? plan.chosenMailCapacityKnown : false,
  });
  return choice;
}

/* Post-chantier : mesure exacte des deux capacites du vehicule refitte PASS. */
function OpexAirMeasureBuiltEconomics(catalog, plan, result)
{
  if (plan == null || result == null
      || !("airRouteDemand" in plan) || !("vehicle" in result) || !AIVehicle.IsValidVehicle(result.vehicle)) return;
  local paxCapacity = AIVehicle.GetCapacity(result.vehicle, catalog.paxCargo);
  local mailCapacity = (("mailCargo" in catalog) && catalog.mailCargo >= 0)
      ? AIVehicle.GetCapacity(result.vehicle, catalog.mailCargo) : -1;
  if (paxCapacity <= 0 || mailCapacity < 0) return;
  local engineId = AIVehicle.GetEngineType(result.vehicle);
  local newlyObserved = !(engineId in OPEX_AIR_ENGINE_CAP_OBSERVED);
  local priorMail = newlyObserved ? -1 : OPEX_AIR_ENGINE_CAP_OBSERVED[engineId].mail;
  OPEX_AIR_ENGINE_CAP_OBSERVED.rawset(engineId, { pax = paxCapacity, mail = mailCapacity });
  if (priorMail != mailCapacity && catalog != null && catalog.airPlaneChoicesByAirport != null) {
    foreach (airportType, choices in catalog.airPlaneChoicesByAirport) {
      foreach (candidatePlane in choices) {
        if (candidatePlane.id != engineId) continue;
        OPEX_AIR_CAT_AIRPORT_LEARN_REV.rawset(airportType,
            (airportType in OPEX_AIR_CAT_AIRPORT_LEARN_REV
                ? OPEX_AIR_CAT_AIRPORT_LEARN_REV[airportType] : 0) + 1);
        break;
      }
    }
  }
  local tick0 = AIController.GetTick();
  local ops0 = AIController.GetOpsTillSuspend();
  local actualN = ("vehicles" in result) && result.vehicles != null ? result.vehicles.len() : 1;
  /* Le shadow est descriptif : scanner toute la flotte optimale ne change aucune
   * decision et peut suspendre le script. Garder ce cout uniquement pour le futur
   * chemin causal du modele aerien ; le shadow mesure la flotte effectivement construite. */
  local target = OpexAirEngineEconomics(catalog, plan, plan.plane, 0);
  local actual = OpexAirPhysicalEconomics(catalog, plan, plan.plane, paxCapacity, mailCapacity, actualN);
  local next = null;
  if (target != null && actual != null && actualN < target.planes) {
    next = OpexAirPhysicalEconomics(
        catalog, plan, plan.plane, paxCapacity, mailCapacity, actualN + 1);
  }
  local tick1 = AIController.GetTick();
  local ops1 = AIController.GetOpsTillSuspend();
  result.aircraftPassengerCapacity <- paxCapacity;
  result.aircraftMailCapacity <- mailCapacity;
  result.targetFleetEconomics <- target;
  result.builtAirEconomics <- actual;
  result.extraPlaneProfit <- (next != null && actual != null)
      ? next.profitAnnual - actual.profitAnnual : 0;
  result.extraPlaneRevenue <- (next != null && actual != null)
      ? next.revenueAnnual - actual.revenueAnnual : 0;
  result.extraPlaneRunningCost <- (next != null && actual != null)
      ? next.runningAnnual - actual.runningAnnual : 0;
  result.extraPlaneDepreciation <- (next != null && actual != null)
      ? next.amortAnnual - actual.amortAnnual : 0;
  result.extraPlaneQuoteFleetSize <- (next != null && actual != null) ? actualN : -1;
  if (next != null && actual != null) {
    /* Le modele physique aerien fournit des deltas bruts persistables, au palier
     * n -> n+1 reellement construit. Aucun historique de marge ou de realisation dans ces champs. */
    /* Inclure la perte brute des autres lignes du hub, avant k_R. */
    result.estimMarginalRawRevenue <- (next.rawRevenueAnnual - next.rawCannibalLossAnnual)
        - (actual.rawRevenueAnnual - actual.rawCannibalLossAnnual);
    result.estimMarginalRunning <- next.runningAnnual - actual.runningAnnual;
    result.estimMarginalAmort <- next.vehicleAmortAnnual - actual.vehicleAmortAnnual;
    result.estimMarginalBaseVehicles <- actualN;
  }
  result.airBuildEstimateTicks <- tick1 - tick0;
  result.airBuildEstimateOps <- OpexAirCalcDeltaOps(tick0, ops0);
}

function OpexAirAttachLineEconShadow(line, lineId, plan, result)
{
  if (line == null || plan == null
      || result == null || !("airRouteDemand" in plan)) return;
  local paxCapacity = ("aircraftPassengerCapacity" in result) ? result.aircraftPassengerCapacity : -1;
  local mailCapacity = ("aircraftMailCapacity" in result) ? result.aircraftMailCapacity : -1;
  local demandOps = ("airDemandEstimateOps" in plan) ? plan.airDemandEstimateOps : -1;
  local demandTicks = ("airDemandEstimateTicks" in plan) ? plan.airDemandEstimateTicks : -1;
  local evalOps = ("airBuildEstimateOps" in result) ? result.airBuildEstimateOps : -1;
  local evalTicks = ("airBuildEstimateTicks" in result) ? result.airBuildEstimateTicks : -1;
  local target = ("targetFleetEconomics" in result) ? result.targetFleetEconomics : null;
  local actual = ("builtAirEconomics" in result) ? result.builtAirEconomics : null;
  /* Le modele aerien ne garde jamais ses tables riches dans line. SAVE_FULL_STATE projette
   * seulement les floats top-level : une table airRouteDemand/economics contenant
   * des floats imbriques fait refuser le savegame par OpenTTD. Les decisions ne
   * relisent pas ces tables apres le build ; conserver uniquement les scalaires
   * necessaires au probe maintient la telemetry et un graphe de sauvegarde plat. */
  line.airRouteKind <- ("arm" in plan) ? plan.arm : "unknown";
  line.extraPlaneProfit <- ("extraPlaneProfit" in result) ? result.extraPlaneProfit : 0;
  line.extraPlaneRevenue <- ("extraPlaneRevenue" in result) ? result.extraPlaneRevenue : 0;
  line.extraPlaneRunningCost <- ("extraPlaneRunningCost" in result) ? result.extraPlaneRunningCost : 0;
  line.extraPlaneDepreciation <- ("extraPlaneDepreciation" in result) ? result.extraPlaneDepreciation : 0;
  line.extraPlaneQuoteFleetSize <- ("extraPlaneQuoteFleetSize" in result)
      ? result.extraPlaneQuoteFleetSize : -1;
  if (("estimMarginalRawRevenue" in result)) {
    line.estimMarginalRawRevenue <- result.estimMarginalRawRevenue;
    line.estimMarginalRunning <- result.estimMarginalRunning;
    line.estimMarginalAmort <- result.estimMarginalAmort;
    line.estimMarginalBaseVehicles <- result.estimMarginalBaseVehicles;
  }
  /* 0 = aucune marge reelle encore observee. Le cold-start physique reste
   * disponible dans les champs extraPlaneProfit et extraPlaneRevenue, mais la premiere observation complete le
   * remplace ; seules les observations reelles suivantes sont moyennees. */
  line.airGrowthSampleCount <- 0;
  if (actual != null) {
    line.rawAirRevenueAnnual <- ("rawRevenueAnnual" in actual) ? actual.rawRevenueAnnual : actual.revenueAnnual;
    local realization = ("realizationFactor" in actual) ? actual.realizationFactor : 1.0;
    line.openingAirRevenueRatioPermille <- (realization * 1000.0).tointeger();
    line.depreciationPerPlane <- actual.planes > 0
        ? actual.vehicleAmortAnnual / actual.planes : 0;
  }
  if (target != null) {
    line.plannedAirPlanes <- target.planes;
  }
  /* Les scalaires de ligne sont deja ecrits. Les deux appels a
   * GetStationID ne servent qu'au journal de construction. */
  if (OpexProbeText()) {
  OpexDiagLog("C121_BUILD line=" + lineId
      + " arm=" + (("arm" in plan) ? plan.arm : "unknown") + " engine=" + plan.plane.id
      + " station_id_a=" + AIStation.GetStationID(result.stationA)
      + " station_id_b=" + AIStation.GetStationID(result.stationB)
      + " town_a=" + plan.siteA.town.id + " town_b=" + plan.siteB.town.id
      + " pax_produced_a=" + plan.airRouteDemand.paxProducedA
      + " pax_produced_b=" + plan.airRouteDemand.paxProducedB
      + " pax_town_tiles_a=" + plan.airRouteDemand.paxTownTilesA
      + " pax_town_tiles_b=" + plan.airRouteDemand.paxTownTilesB
      + " pax_union_tiles_a=" + plan.airRouteDemand.paxUnionTilesA
      + " pax_union_tiles_b=" + plan.airRouteDemand.paxUnionTilesB
      + " pax_a=" + plan.airRouteDemand.paxA + " pax_b=" + plan.airRouteDemand.paxB
      + " mail_a=" + plan.airRouteDemand.mailA + " mail_b=" + plan.airRouteDemand.mailB
      + " pax_raw_a=" + plan.airRouteDemand.paxRawA + " pax_raw_b=" + plan.airRouteDemand.paxRawB
      + " mail_raw_a=" + plan.airRouteDemand.mailRawA + " mail_raw_b=" + plan.airRouteDemand.mailRawB
      + " route_div_a=" + plan.airRouteDemand.routeDivA + " route_div_b=" + plan.airRouteDemand.routeDivB
      + " current_pax_rating_a=" + plan.airRouteDemand.currentPaxRatingA
      + " current_pax_rating_b=" + plan.airRouteDemand.currentPaxRatingB
      + " current_mail_rating_a=" + plan.airRouteDemand.currentMailRatingA
      + " current_mail_rating_b=" + plan.airRouteDemand.currentMailRatingB
      + " pax_ticks_a=" + plan.airRouteDemand.paxTicksA + " pax_ticks_b=" + plan.airRouteDemand.paxTicksB
      + " mail_ticks_a=" + plan.airRouteDemand.mailTicksA + " mail_ticks_b=" + plan.airRouteDemand.mailTicksB
      + " pax_ops_a=" + plan.airRouteDemand.paxOpsA + " pax_ops_b=" + plan.airRouteDemand.paxOpsB
      + " mail_ops_a=" + plan.airRouteDemand.mailOpsA + " mail_ops_b=" + plan.airRouteDemand.mailOpsB
      + " pax_predict_ticks_a=" + plan.airRouteDemand.paxPredictTicksA
      + " pax_predict_ticks_b=" + plan.airRouteDemand.paxPredictTicksB
      + " pax_coverage_ticks_a=" + plan.airRouteDemand.paxCoverageTicksA
      + " pax_coverage_ticks_b=" + plan.airRouteDemand.paxCoverageTicksB
      + " pax_union_ticks_a=" + plan.airRouteDemand.paxUnionTicksA
      + " pax_union_ticks_b=" + plan.airRouteDemand.paxUnionTicksB
      + " mail_union_ticks_a=" + plan.airRouteDemand.mailUnionTicksA
      + " mail_union_ticks_b=" + plan.airRouteDemand.mailUnionTicksB
      + " pax_cap=" + paxCapacity + " mail_cap=" + mailCapacity
      + " demand_ops=" + demandOps + " demand_ticks=" + demandTicks
      + " eval_ops=" + evalOps + " eval_ticks=" + evalTicks
      + " causal_scan_ops=" + (("aircraftScanOps" in plan) ? plan.aircraftScanOps : -1)
      + " causal_scan_ticks=" + (("aircraftScanTicks" in plan) ? plan.aircraftScanTicks : -1)
      + " causal_static_ops=" + (("sharedAircraftInputOps" in plan) ? plan.sharedAircraftInputOps : -1)
      + " causal_static_ticks=" + (("sharedAircraftInputTicks" in plan) ? plan.sharedAircraftInputTicks : -1)
      + " causal_engine_evals=" + (("aircraftEvaluations" in plan) ? plan.aircraftEvaluations : -1)
      + " causal_engine_known=" + (("knownAircraftCount" in plan) ? plan.knownAircraftCount : -1)
      + " causal_eval_ops_total=" + (("totalAircraftEvalOps" in plan) ? plan.totalAircraftEvalOps : -1)
      + " causal_eval_ops_same_tick=" + (("sameTickAircraftEvalOps" in plan) ? plan.sameTickAircraftEvalOps : -1)
      + " causal_eval_same_tick_count=" + (("sameTickAircraftEvaluations" in plan) ? plan.sameTickAircraftEvaluations : -1)
      + " causal_winner_full_ops=" + (("winningAircraftEvalOps" in plan) ? plan.winningAircraftEvalOps : -1)
      + " causal_winner_full_ticks=" + (("winningAircraftEvalTicks" in plan) ? plan.winningAircraftEvalTicks : -1)
      + " causal_choice_mail_known=" + (("chosenMailCapacityKnown" in plan) && plan.chosenMailCapacityKnown ? 1 : 0)
      + " postbuild_mail_known=" + (target != null && ("engineMailKnown" in target) && target.engineMailKnown ? 1 : 0)
      + " legacy_n=" + (("planes" in plan) ? plan.planes : -1)
      + " target_n=" + (target != null ? target.planes : -1)
      + " target_pax=" + (target != null ? target.carriedPax : -1)
      + " target_mail=" + (target != null ? target.carriedMail : -1)
      + " target_revenue=" + (target != null ? target.revenueAnnual : -1)
      + " target_revenue_pax=" + (target != null ? target.revenuePaxAnnual : -1)
      + " target_revenue_mail=" + (target != null ? target.revenueMailAnnual : -1)
      + " target_profit=" + (target != null ? target.profitAnnual : -1)
      + " target_running=" + (target != null ? target.runningAnnual : -1)
      + " target_vehicle_running=" + (target != null ? target.vehicleRunningAnnual : -1)
      + " target_amort=" + (target != null ? target.amortAnnual : -1)
      + " decision_kdec=" + (target != null && ("decisionKDec" in target) ? target.decisionKDec : -1)
      + " decision_n=" + (target != null && ("decisionPlanes" in target) ? target.decisionPlanes : -1)
      + " decision_score=" + (target != null && ("decisionScore" in target) ? target.decisionScore : -1)
      + " decision_pax=" + (target != null && ("decisionCarriedPax" in target) ? target.decisionCarriedPax : -1)
      + " decision_mail=" + (target != null && ("decisionCarriedMail" in target) ? target.decisionCarriedMail : -1)
      + " decision_revenue=" + (target != null && ("decisionRevenueAnnual" in target) ? target.decisionRevenueAnnual : -1)
      + " decision_profit=" + (target != null && ("decisionProfitAnnual" in target) ? target.decisionProfitAnnual : -1)
      + " decision_capital=" + (target != null && ("decisionCapital" in target) ? target.decisionCapital : -1)
      + " decision_rating=" + (target != null && ("decisionStationRating" in target) ? target.decisionStationRating : -1)
      + " decision_headway=" + (target != null && ("decisionHeadwayDays" in target) ? target.decisionHeadwayDays : -1)
      + " actual_n=" + (actual != null ? actual.planes : -1)
      + " actual_pax=" + (actual != null ? actual.carriedPax : -1)
      + " actual_mail=" + (actual != null ? actual.carriedMail : -1)
      + " actual_revenue=" + (actual != null ? actual.revenueAnnual : -1)
      + " actual_profit=" + (actual != null ? actual.profitAnnual : -1)
      + " actual_running=" + (actual != null ? actual.runningAnnual : -1)
      + " actual_vehicle_running=" + (actual != null ? actual.vehicleRunningAnnual : -1)
      + " actual_amort=" + (actual != null ? actual.amortAnnual : -1)
      + " actual_vehicle_amort=" + (actual != null ? actual.vehicleAmortAnnual : -1)
      + " actual_infra_running=" + (actual != null ? actual.infraRunningAnnual : -1)
      + " actual_infra_amort=" + (actual != null ? actual.infraAmortAnnual : -1)
      + " plane_price=" + (actual != null ? actual.planePrice : -1)
      + " life_years=" + (actual != null ? actual.lifeYears : -1)
      + " airport_capital=" + (actual != null ? actual.airportCapital : -1)
      + " new_airports=" + (actual != null ? actual.newAirportCount : -1)
      + " rating_base_a=" + (actual != null ? actual.ratingBaseA : -1)
      + " rating_base_b=" + (actual != null ? actual.ratingBaseB : -1)
      + " model_kdec=" + (actual != null && ("decisionKDec" in actual) ? actual.decisionKDec : -1)
      + " pax_income=" + (actual != null ? actual.paxIncome : -1)
      + " mail_income=" + (actual != null ? actual.mailIncome : -1)
      + " flight_days=" + (actual != null ? actual.flightDays : -1)
      + " maneuver_days=" + (actual != null ? actual.maneuverDays : -1)
      + " physical_one_way_days=" + (actual != null ? actual.physicalOneWayDays : -1)
      + " hub_delay_a=" + (actual != null ? actual.hubDelayA : -1)
      + " hub_delay_b=" + (actual != null ? actual.hubDelayB : -1)
      + " hub_delay_obs_a=" + (actual != null ? actual.hubDelayObsA : -1)
      + " hub_delay_obs_b=" + (actual != null ? actual.hubDelayObsB : -1)
      + " hub_delay_window_obs_a=" + (actual != null ? actual.hubDelayWindowObsA : -1)
      + " hub_delay_window_obs_b=" + (actual != null ? actual.hubDelayWindowObsB : -1)
      + " hub_delay_var_a=" + (actual != null ? actual.hubDelayVarianceA : -1)
      + " hub_delay_var_b=" + (actual != null ? actual.hubDelayVarianceB : -1)
      + " one_way_days=" + (actual != null ? actual.oneWayDays : -1)
      + " round_trip_days=" + (actual != null ? actual.roundTripDays : -1)
      + " headway_days=" + (actual != null ? actual.headwayDays : -1)
      + " station_headway_a=" + (actual != null ? actual.stationHeadwayA : -1)
      + " station_headway_b=" + (actual != null ? actual.stationHeadwayB : -1)
      + " existing_pickup_a=" + (actual != null ? actual.existingPickupRateA : -1)
      + " existing_pickup_b=" + (actual != null ? actual.existingPickupRateB : -1)
      + " existing_pax_rate_a=" + (actual != null ? actual.existingPaxRateA : -1)
      + " existing_pax_rate_b=" + (actual != null ? actual.existingPaxRateB : -1)
      + " existing_mail_rate_a=" + (actual != null ? actual.existingMailRateA : -1)
      + " existing_mail_rate_b=" + (actual != null ? actual.existingMailRateB : -1)
      + " runway_service_a=" + (actual != null && ("runwayServiceDaysA" in actual) ? actual.runwayServiceDaysA : -1)
      + " runway_service_b=" + (actual != null && ("runwayServiceDaysB" in actual) ? actual.runwayServiceDaysB : -1)
      + " runway_scale_a=" + (actual != null && ("runwayScaleA" in actual) ? actual.runwayScaleA : -1)
      + " runway_scale_b=" + (actual != null && ("runwayScaleB" in actual) ? actual.runwayScaleB : -1)
      + " requested_pickup=" + (actual != null && ("requestedPickupRate" in actual) ? actual.requestedPickupRate : -1)
      + " effective_pickup=" + (actual != null && ("pickupRate" in actual) ? actual.pickupRate : -1)
      + " rating=" + (actual != null ? actual.stationRating : -1)
      + " rating_pax_a=" + (actual != null ? actual.ratingPaxA : -1)
      + " rating_pax_b=" + (actual != null ? actual.ratingPaxB : -1)
      + " rating_mail_a=" + (actual != null ? actual.ratingMailA : -1)
      + " rating_mail_b=" + (actual != null ? actual.ratingMailB : -1)
      + " rating_cycle=" + (actual != null && actual.ratingCycle ? 1 : 0)
      + " fleet_scan_cap=" + (actual != null ? actual.fleetScanCap : -1)
      + " pax_dir_capacity=" + (actual != null ? actual.paxDirectionCapacity : -1)
      + " mail_dir_capacity=" + (actual != null ? actual.mailDirectionCapacity : -1)
      + " payment_distance=" + (actual != null ? actual.paymentDistance : -1)
      + " income_days=" + (actual != null ? actual.incomeDays : -1));
  }
}
