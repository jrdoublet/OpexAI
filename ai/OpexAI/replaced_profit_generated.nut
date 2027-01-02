// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee du bilan qui inclut les vehicules remplaces.

function OpexOpcodeReportLinesProfit(year)
{
  local detailSigns = DEBUG_SIGNS && !OpexBenchSignsOnly();
  this._purgeUnprofitableStreaks();
  local anchor = AIMap.GetTileIndex(1, 1);
  local realizationTotalsByMode = { rail = [0.0, 0], road = [0.0, 0], air = [0.0, 0], water = [0.0, 0] };
  local airRealizationByArm = OpexAirInitRealizationSums();
  local estimRevSums = OpexEstimRevenueSums();
  local profitRatiosByMode = PROBE_BOTTLENECK_ENABLED ? { rail = [], road = [], air = [], water = [] } : null;
  local revenueRatiosByMode = PROBE_BOTTLENECK_ENABLED ? { rail = [], road = [], air = [], water = [] } : null;
  local lineCountsByMode = PROBE_BOTTLENECK_ENABLED ? { rail = 0, road = 0, air = 0, water = 0 } : null;
  /* Le retrait des lignes se fait apres le bilan. La borne reste stable. */
  local keyProfit = "replacedProfit";
  local lines = this._lines;
  local lineCount = lines.len();
  local freightSampleLimit = 3; // Format historique VS/VL, par ligne et par an.
  for (local i = 0; i < lineCount; i++) {
    local line = lines[i];
    local stationA = AIStation.GetStationID(line.stationA);
    local stationB = AIStation.GetStationID(line.stationB);
    local vehicleType = OpexLineVehicleType(line);
    if (!AIStation.IsValidStation(stationA)) {
      if (DECISION_LOG) OpexDecide("LINE_INVALID_A", "line=" + line.lineId + " year=" + year);
      if (vehicleType == AIVehicle.VT_AIR) {
        local streak = ("deadStreak" in line) ? line.deadStreak : 0;
        line.deadStreak <- streak + 1;
        if (!("scrapping" in line)) line.scrapping <- false;
        if (!("scrapVehicles" in line)) line.scrapVehicles <- [];
        if (detailSigns) OpexSign(anchor, "OZ|" + line.lineId + "|" + year + "|SA|" + line.deadStreak);
      }
      continue;
    }

    /* Notes de gare : panneaux OY et, sous DECISION_LOG, le complement route.
     * probes=0 ne les interroge pas. */
    local ratingA = -1;
    local ratingB = -1;
    if (detailSigns || DECISION_LOG) {
      ratingA = AIStation.GetCargoRating(stationA, line.cargo);
      ratingB = AIStation.IsValidStation(stationB)
          ? AIStation.GetCargoRating(stationB, line.cargo) : -1;
      /* line.lineId, pas i : identite stable qui survit a un retrait de _lines par _scrapDeadLines
       * (cf. commentaire sur _nextLineId). Toutes les lignes rail/avion/bateau en ont une. */
      if (detailSigns) OpexSign(anchor, "OY|" + line.lineId + "|" + year + "|" + ratingA + "|" + ratingB);
    }

    /* Profit reel (deja mesure), plus le detail qui manquait : combien de convois roulent
     * VRAIMENT (vs. le trains predit dans _tryBuild), leur cout de fonctionnement reel, et le
     * revenu reel implicite (profit + cout de fonctionnement, puisque GetProfitLastYear n'est
     * pas decompose par l'API). C'est ce qui permet de departager "note de gare fausse" de
     * "cout de fonctionnement fausse" de "convois manquants" comme cause du 10x. */
    local profit = 0;
    local runCost = 0;
    local vehCount = 0;
    local isFreight = ("kind" in line) && line.kind == "freight";
    local diagSlot = 0;
    /* Une gare jointe possede un seul StationID : AIVehicleList_Station melangerait les lignes.
     * La route utilise les ordres aux deux gares, les autres modes leur propre inventaire. */
    local vehicles = OpexLineVehicleIds(line, stationA);
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.GetVehicleType(v) != vehicleType) continue;
      local prof = AIVehicle.GetProfitLastYear(v);
      profit += prof;
      runCost += AIVehicle.GetRunningCost(v);
      vehCount++;
      if (prof >= 0 && this._unprofitableStreaks != null && (v in this._unprofitableStreaks)) {
        delete this._unprofitableStreaks[v];
      }
      /* Diagnostic effondrement fret : etat REEL de CHAQUE convoi (pas juste le premier -- une
       * gare a UNE seule voie, donc un convoi bloque au puits peut faire la queue derriere les
       * autres, qui rendraient "en marche, vitesse 0" sans etre eux-memes la cause). L'ordre
       * courant (0 = source, 1 = puits), l'etat, la vitesse et le chargement du cargo de la
       * ligne. Echantillon borne par freightSampleLimit. */
      /* VS/VL sont des panneaux purs : ne pas interroger l'etat et les ordres
       * des convois en partie normale (probes=0). Les gains et le suivi de
       * sante des lignes, calcules ci-dessus, restent inchanges. */
      if (detailSigns && isFreight && diagSlot < freightSampleLimit) {
        local state = AIVehicle.GetState(v);
        local order = AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT);
        local speed = AIVehicle.GetCurrentSpeed(v);
        local load = AIVehicle.GetCargoLoad(v, line.cargo);
        OpexSign(anchor, "VS|" + line.lineId + "|" + year + "|" + diagSlot + "|" + state + "|" + order);
        OpexSign(anchor, "VL|" + line.lineId + "|" + year + "|" + diagSlot + "|" + speed + "|" + load);
        diagSlot++;
      }
    }
    if (keyProfit in line) profit += OpexTakeReplaced(line, year, profit);
    if (detailSigns) OpexSign(anchor, "OZ|" + line.lineId + "|" + year + "|" + profit);
    if (PROBE_TASK_DISPATCH_TRACE) {
      local lineCargo = ("cargo" in line) ? line.cargo : this._catalog.paxCargo;
      local waitA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoWaiting(stationA, lineCargo) : -1;
      local waitB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoWaiting(stationB, lineCargo) : -1;
      local rateA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoRating(stationA, lineCargo) : -1;
      local rateB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoRating(stationB, lineCargo) : -1;
      local modeName = ("mode" in line) ? line.mode : (vehicleType == AIVehicle.VT_AIR ? "air" : (vehicleType == AIVehicle.VT_ROAD ? "road" : (vehicleType == AIVehicle.VT_WATER ? "water" : "rail")));
      local cap = ("actualCapital" in line) ? line.actualCapital : (("capital" in line) ? line.capital : -1);
      local dist = ("distance" in line) ? line.distance : -1;
      local buildYr = ("year" in line) ? line.year : -1;
      OpexLogTaskDispatchTrace("LINE_PROFIT", line.lineId, "-", "year=" + year + " profit=" + profit
                     + " veh=" + vehCount + " mode=" + modeName + " capital=" + cap
                     + " dist=" + dist + " built=" + buildYr
                     + " stA=" + stationA + " stB=" + stationB
                     + " waitA=" + waitA + " waitB=" + waitB + " rateA=" + rateA + " rateB=" + rateB);
    }
    if (detailSigns) OpexSign(anchor, "OU|" + line.lineId + "|" + year + "|" + vehCount + "|" + runCost);
    /* Collision/crash detector: an owned train that disappears outside the explicit freight
     * scrapping path is never silently ignored. RX is an alarm (loss can also be engine-side),
     * not an unsafe recovery action; no replacement is launched from this path. */
    if (vehicleType == AIVehicle.VT_RAIL) {
      local priorLive = ("lastLiveVehicles" in line) ? line.lastLiveVehicles : vehCount;
      if (!line.scrapping && vehCount < priorLive) {
        local lost = priorLive - vehCount;
        local priorCrashes = ("suspectedCrashes" in line) ? line.suspectedCrashes : 0;
        line.suspectedCrashes <- priorCrashes + lost;
        if (DEBUG_SIGNS) OpexSign(anchor, "RX|" + (year % 100) + "|" + line.lineId + "|" + lost + "|" + line.suspectedCrashes);
      }
      line.lastLiveVehicles <- vehCount;
    }
    if (detailSigns) OpexSign(anchor, "OO|" + line.lineId + "|" + year + "|" + (profit + runCost));
    /* Rendement de vitesse. Releve annuel des convois en marche
     * (vitesse > 0, donc pas a quai). med / cat = rendement vs catalogue ; med / pred
     * vs la traction. "RV|99|999|8|999|999|999" = 22 caracteres. Rail seulement. */
    if (detailSigns && vehicleType == AIVehicle.VT_RAIL) {
      local moving = [];
      local catalogs = [];
      foreach (v in vehicles) {
        if (!AIVehicle.IsValidVehicle(v)) continue;
        if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) continue;
        local speed = AIVehicle.GetCurrentSpeed(v);
        if (speed <= 0) continue;
        moving.append(speed);
        catalogs.append(AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)));
      }
      local pred = ("effectiveSpeed" in line) ? line.effectiveSpeed.tointeger() : 0;
      local cat = 0;
      if (catalogs.len() > 0) cat = OpexMedianInt(catalogs);
      else if (("loco" in line) && line.loco != null && ("speed" in line.loco)) cat = line.loco.speed;
      OpexSign(anchor, "RV|" + (year % 100) + "|" + line.lineId + "|" + moving.len() + "|"
                               + OpexMedianInt(moving) + "|" + pred + "|" + cat);
    }
    /* Rendement route (ROAD_SPEED_EFFICIENCY_PCT = 60, hypothese). Meme instantane que RV.
     * "RY|99|999|P|8|999|999|999" = 24 caracteres. Vitesse lue seulement pour le
     * panneau ou le complement DECISION_LOG (real_speed). */
    local roadRealSpeed = -1;
    if (vehicleType == AIVehicle.VT_ROAD) {
      if (detailSigns || DECISION_LOG) {
        local moving = [];
        local catalogs = [];
        foreach (v in vehicles) {
          if (!AIVehicle.IsValidVehicle(v)) continue;
          if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_ROAD) continue;
          local speed = AIVehicle.GetCurrentSpeed(v);
          if (speed <= 0) continue;
          moving.append(speed);
          catalogs.append(AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)));
        }
        local pred = ("effectiveSpeed" in line) ? line.effectiveSpeed.tointeger() : 0;
        local cat = 0;
        if (catalogs.len() > 0) cat = OpexMedianInt(catalogs);
        else if ("catalogSpeed" in line) cat = line.catalogSpeed;
        local kindCh = (("kind" in line) && line.kind == "pax") ? "P" : "F";
        if (moving.len() > 0) roadRealSpeed = OpexMedianInt(moving);
        if (detailSigns) {
          OpexSign(anchor, "RY|" + (year % 100) + "|" + line.lineId + "|" + kindCh + "|"
                                   + moving.len() + "|" + (roadRealSpeed >= 0 ? roadRealSpeed : 0) + "|"
                                   + pred + "|" + cat);
        }
      }
    }
    local currentRevenue = profit + runCost;
    if (airRealizationByArm != null && ("mode" in line) && line.mode == "air"
        && ("airRouteKind" in line) && (line.airRouteKind in airRealizationByArm)
        && ("rawAirRevenueAnnual" in line) && line.rawAirRevenueAnnual > 0) {
      OpexAirObserveLineRealization(line, year, vehCount, currentRevenue, airRealizationByArm);
    }
    OpexEstimAccumulateLine(line, year, vehCount, currentRevenue, estimRevSums);
    if (("mode" in line) && line.mode == "air"
        && ("airGrowthReviewYear" in line) && year >= line.airGrowthReviewYear
        && ("profitBeforeAirGrowth" in line) && ("revenueBeforeAirGrowth" in line)
        && ("planesBeforeAirGrowth" in line) && vehCount > line.planesBeforeAirGrowth) {
      OpexAirObserveLineMarginal(line, year, vehCount, profit, currentRevenue);
    }
    /* `<-` : le slot n'existe pas a la construction. `=` leve "the index 'vehCount' does not
     * exist" et arrete le script des le premier bilan de la ligne. */
    line.vehCount <- vehCount;
    line.lastProfit <- profit;
    line.lastRevenue <- currentRevenue;
    if (PROBE_CHRONOLOGY_ENABLED) {
      local cLabel = AICargo.IsValidCargo(line.cargo) ? AICargo.GetCargoLabel(line.cargo) : "unknown";
      local lMode = ("mode" in line) ? line.mode : "unknown";
      local lAge = ("year" in line) ? (year - line.year) : -1;
      local predProfit = ("predicted" in line) ? line.predicted : 0;
      local lineRoi = ("roi" in line) ? line.roi : 0;
      OpexLogChronologyProbe("phase=line_profit year=" + year + " profit_year=" + (year - 1)
          + " line=" + line.lineId + " mode=" + lMode + " cargo=" + cLabel + " vehs=" + vehCount
          + " profit=" + profit + " run_cost=" + runCost + " rev=" + (profit + runCost)
          + " pred_profit=" + predProfit + " roi=" + lineRoi + " age=" + lAge);
    }
    if (PROBE_INVEST_LEDGER_ENABLED) {
      local lMode = ("mode" in line) ? line.mode : "unknown";
      local lAge = ("year" in line) ? (year - line.year) : -1;
      local predProfit = ("predicted" in line) ? line.predicted : 0;
      local predRev = ("predRevenue" in line) ? line.predRevenue : 0;
      OpexInvestLedgerLogLine(lMode, lAge, predProfit, profit, predRev, profit + runCost,
                        vehCount, line.lineId, year - 1);
    }
    /* accumulation de calibration (effet metier, cf. OpexRealizationAccumulateLine). */
    {
      OpexRealizationAccumulateLine(line, year, profit, vehCount, realizationTotalsByMode);
    }
    if (PROBE_BOTTLENECK_ENABLED) {
      local lMode = ("mode" in line) ? line.mode : "unknown";
      local lAge = ("year" in line) ? (year - line.year) : -1;
      if (lAge >= 1 && (lMode in profitRatiosByMode)) {
        lineCountsByMode[lMode]++;
        local predProfit = ("predicted" in line) ? line.predicted : 0;
        local predRev = ("predRevenue" in line) ? line.predRevenue : 0;
        local realRev = profit + runCost;
        /* Par convoi : la prediction porte sur la flotte initiale, le realise sur la flotte
         * courante (avions et bus ajoutes ensuite). Sans cette normalisation, le ratio mesure la
         * croissance de flotte, pas l'erreur du modele. */
        local n0 = ("trains0" in line) ? line.trains0 : 0;
        /* Une observation par ligne mure pour calculer les medianes hors partie. */
        OpexLogBottleneckProbe("phase=line_calib year=" + (year - 1) + " mode=" + lMode
            + " line=" + (("lineId" in line) ? line.lineId : -1) + " age=" + lAge
            + " pred_p=" + predProfit + " real_p=" + profit
            + " pred_r=" + predRev + " real_r=" + realRev
            + " pred_run=" + (("predRunning" in line) ? line.predRunning : 0)
            + " pred_amort=" + (("predAmort" in line) ? line.predAmort : 0)
            + " run=" + runCost
            + " trains0=" + n0 + " vehs=" + vehCount
            + " plane=" + (("planeId" in line) ? line.planeId : -1));
        if (n0 > 0 && vehCount > 0) {
          local scale = n0.tofloat() / vehCount.tofloat();
          if (predProfit > 0) {
            profitRatiosByMode[lMode].append(profit.tofloat() * scale / predProfit.tofloat());
          }
          if (predRev > 0) {
            revenueRatiosByMode[lMode].append(realRev.tofloat() * scale / predRev.tofloat());
          }
        }
      }
    }
    if (DECISION_LOG) {
      local realRevenue = profit + runCost;
      local predRevenue = ("predRevenue" in line) ? line.predRevenue : 0;
      local predProfit = ("predicted" in line) ? line.predicted : 0;
      local predRunning = ("predRunning" in line) ? line.predRunning : 0;
      local isLow = ("isLowRatio" in line && line.isLowRatio) ? 1 : 0;
      local opRatio = ("opcodeRatio" in line) ? line.opcodeRatio : -1;
      local lMode = ("mode" in line) ? line.mode : "unknown";
      local lKind = ("kind" in line) ? line.kind : "unknown";
      local lAge = ("year" in line) ? (year - line.year) : -1;
      local lPurpose = ("purpose" in line) ? line.purpose : "profit";
      local cLabel = AICargo.GetCargoLabel(line.cargo);
      local extra = "";
      if (lMode == "air") {
        local changed = ("lastAirFleetDate" in line) ? line.lastAirFleetDate : ("buildDate" in line ? line.buildDate : -1);
        local today = AIDate.GetCurrentDate();
        local counts = {};
        local models = [];
        if ("vehicles" in line && line.vehicles != null) foreach (v in line.vehicles) {
          if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
          // Un remplacement automatique peut etre plus recent que le dernier renfort.
          local born = today - AIVehicle.GetAge(v);
          if (born > changed) changed = born;
          local id = AIVehicle.GetEngineType(v);
          if (!(id in counts)) {
            counts.rawset(id, 0);
            models.append(id);
          }
          counts[id]++;
        }
        local result = " engines=";
        foreach (i, id in models) result += (i ? "," : "") + id + "x" + counts[id];
        extra = result + (models.len() ? "" : "none") + " fleet_date=" + changed;
      }
      if (lMode == "road") {
        local rawVehs = ("predVehiclesForVolume" in line) ? line.predVehiclesForVolume
                      : (("predTrains" in line) ? line.predTrains : 0);
        local predBerthCap = ("predRoadBerthCapacity" in line) ? line.predRoadBerthCapacity
                          : OpexRoadPhysicalVehicleCap(1, 1);
        local predVehicleCap = ("predRoadVehicleCap" in line) ? line.predRoadVehicleCap
                            : (("predTrains" in line) ? line.predTrains : predBerthCap);
        local predVehs = ("predTrains" in line) ? line.predTrains : 0;
        local predCarried = ("predCarried" in line) ? line.predCarried : 0;
        local predDays = ("predOneWayDays" in line) ? line.predOneWayDays : 0;
        local predDist = ("distance" in line) ? line.distance : 0;
        local predSpeed = ("effectiveSpeed" in line) ? line.effectiveSpeed.tointeger() : 0;
        local catSpeed = ("catalogSpeed" in line) ? line.catalogSpeed : 0;
        local realDist = (AIStation.IsValidStation(stationA) && AIStation.IsValidStation(stationB))
            ? AIMap.DistanceManhattan(AIStation.GetLocation(stationA), AIStation.GetLocation(stationB)) : predDist;
        local townA = ("originA" in line) ? AITile.GetClosestTown(line.originA) : -1;
        local townB = ("originB" in line) ? AITile.GetClosestTown(line.originB) : -1;
        local popA = AITown.IsValidTown(townA) ? AITown.GetPopulation(townA) : -1;
        local popB = AITown.IsValidTown(townB) ? AITown.GetPopulation(townB) : -1;
        local prodA = AITown.IsValidTown(townA) ? AITown.GetLastMonthProduction(townA, line.cargo) : -1;
        local prodB = AITown.IsValidTown(townB) ? AITown.GetLastMonthProduction(townB, line.cargo) : -1;
        local waitA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoWaiting(stationA, line.cargo) : -1;
        local waitB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoWaiting(stationB, line.cargo) : -1;
        local cap = ("capacity" in line) ? line.capacity : -1;
        local nStopsA = ("nStopsA" in line) ? line.nStopsA : 1;
        local nStopsB = ("nStopsB" in line) ? line.nStopsB : 1;
        local berthCap = OpexRoadPhysicalVehicleCap(nStopsA, nStopsB);
        local vehicleCap = berthCap;
        extra = " raw_vehs=" + rawVehs + " pred_berth_cap=" + predBerthCap
              + " pred_vehicle_cap=" + predVehicleCap + " berth_cap=" + berthCap
              + " vehicle_cap=" + vehicleCap
              + " pred_vehs=" + predVehs + " n_stops_a=" + nStopsA + " n_stops_b=" + nStopsB
              + " dist=" + predDist + " real_dist=" + realDist
              + " pred_carried=" + predCarried + " pred_days=" + predDays + " pred_speed=" + predSpeed
              + " cat_speed=" + catSpeed + " real_speed=" + roadRealSpeed + " rating_a=" + ratingA
              + " rating_b=" + ratingB + " pop_a=" + popA + " pop_b=" + popB + " prod_a=" + prodA
              + " prod_b=" + prodB + " wait_a=" + waitA + " wait_b=" + waitB + " cap=" + cap;
      }
      if (lMode == "rail") {
        /* Suivi annuel, sous le reglage pour conserver le chemin 0. */
        local srcInd = ("srcIndustry" in line) ? line.srcIndustry : -1;
        local srcOk = srcInd != null && srcInd >= 0 && AIIndustry.IsValidIndustry(srcInd);
        local trainCap = 0;
        foreach (v in vehicles) {
          if (AIVehicle.IsValidVehicle(v)) trainCap += AIVehicle.GetCapacity(v, line.cargo);
        }
        extra = " src_prod=" + (srcOk ? AIIndustry.GetLastMonthProduction(srcInd, line.cargo) : -1)
              + " src_pct=" + (srcOk ? AIIndustry.GetLastMonthTransportedPercentage(srcInd, line.cargo) : -1)
              + " rating_a=" + ratingA + " wait_a=" + AIStation.GetCargoWaiting(stationA, line.cargo)
              + " wagons=" + (("wagons" in line) ? line.wagons : -1)
              + " platform=" + (("platformLength" in line) ? line.platformLength : -1)
              + " cap=" + trainCap + " speed_model=" + (("effectiveSpeed" in line) ? line.effectiveSpeed.tointeger() : -1)
              + " double=" + (("doubleTrack" in line) ? line.doubleTrack : 0)
              + " dist=" + (("distance" in line) ? line.distance : -1);
      }
      if (("wagons2" in line) && line.wagons2 > 0 && ("cargo2" in line)) {
        /* le second cargo est-il reellement charge ? Note et attente des deux cargos a la
         * gare source, chargement et capacite instantanes sur les convois de la ligne. Le revenu
         * annuel n'est pas ventile par cargo dans l'API : real_rev couvre les deux. */
        local load1 = 0;
        local load2 = 0;
        local cap1 = 0;
        local cap2 = 0;
        foreach (v in vehicles) {
          if (!AIVehicle.IsValidVehicle(v)) continue;
          load1 += AIVehicle.GetCargoLoad(v, line.cargo);
          load2 += AIVehicle.GetCargoLoad(v, line.cargo2);
          cap1 += AIVehicle.GetCapacity(v, line.cargo);
          cap2 += AIVehicle.GetCapacity(v, line.cargo2);
        }
        local rating2A = AIStation.HasCargoRating(stationA, line.cargo2)
            ? AIStation.GetCargoRating(stationA, line.cargo2) : -1;
        extra += " cargo2=" + AICargo.GetCargoLabel(line.cargo2) + " wagons2=" + line.wagons2
               + " pred_rev2=" + (("predRevenue2" in line) ? line.predRevenue2 : 0)
               + " rating_a=" + ratingA + " rating2_a=" + rating2A
               + " wait_a=" + AIStation.GetCargoWaiting(stationA, line.cargo)
               + " wait2_a=" + AIStation.GetCargoWaiting(stationA, line.cargo2)
               + " load=" + load1 + " load2=" + load2 + " cap=" + cap1 + " cap2=" + cap2;
      }
      OpexDecide("LINE_REVENUE", "line=" + line.lineId + " mode=" + lMode + " kind=" + lKind + " cargo=" + cLabel + " year=" + year + " age=" + lAge + " pred_rev=" + predRevenue + " real_rev=" + realRevenue + " pred_prof=" + predProfit + " real_prof=" + profit + " pred_run=" + predRunning + " real_run=" + runCost + " vehs=" + vehCount + " low_ratio=" + isLow + " op_ratio=" + opRatio + LINE_REVENUE_PURPOSE + lPurpose + extra);

      /* vue AIR au meme instant annuel que la calibration du bilan, mais sans agregation.
       * Le profit/revenu viennent de l'annee ecoulee ; rating, charge et vitesse sont
       * des instantanes au jour du rapport. NoAI n'expose pas le nombre annuel de
       * rotations par ligne : moving/load sont donc des indices d'utilisation, pas une
       * mesure de cadence annuelle. Le bloc reste sous DECISION_LOG afin que le chemin
       * default (journal et suivi eteints) n'execute aucun opcode supplementaire par ligne. */
    }
    if (vehicleType == AIVehicle.VT_RAIL || vehicleType == AIVehicle.VT_AIR) {
      /* Instantane de backlog, complete par l'utilisation annuelle derivee du revenu dans
       * _expandRailLines. Le second signal evite que la phase du train au jour du releve fasse
       * disparaitre une saturation reelle ; deux annees consecutives restent obligatoires. */
      line.lastWaitingA <- AIStation.GetCargoWaiting(stationA, line.cargo);
      line.lastWaitingB <- AIStation.IsValidStation(stationB)
          ? AIStation.GetCargoWaiting(stationB, line.cargo) : 0;
      /* AUTO150 alone needs the age of this snapshot. OFF must preserve its
       * historical line/save projection byte-for-byte. */
      if (vehicleType == AIVehicle.VT_AIR && detailSigns) {
        OpexSign(anchor, "FA|" + (year % 100) + "|" + line.lineId + "|"
                         + line.lastWaitingA + "|" + line.lastWaitingB);
      }
    }

    /* Les deux industries sont-elles encore valides ? Et l'industrie source produit-elle encore ?
     * Depart le blocage "train coince" (hypothese 2) de la fermeture d'industrie (hypothese 1). */
    if (isFreight) {
      local srcAlive = AIIndustry.IsValidIndustry(line.srcIndustry) ? 1 : 0;
      local dstAlive = AIIndustry.IsValidIndustry(line.dstIndustry) ? 1 : 0;
      local srcProd = srcAlive ? AIIndustry.GetLastMonthProduction(line.srcIndustry, line.cargo) : -1;
      if (detailSigns) OpexSign(anchor, "IA|" + line.lineId + "|" + year + "|" + srcAlive + "|" + dstAlive + "|" + srcProd);
      /* RAIL-LINE-HEALTH : srcIndustry est lu sur le coin nord de l'emprise (-1 ou une autre
       * industrie possibles) ; la vie et la production de la source se lisent alors sur
       * l'identifiant du catalogue (OpexLineHealthSourceId). Le panneau IA garde la lecture brute. */
      if (vehicleType == AIVehicle.VT_RAIL) {
        local srcId = OpexLineHealthSourceId(line);
        srcAlive = AIIndustry.IsValidIndustry(srcId) ? 1 : 0;
        srcProd = srcAlive ? AIIndustry.GetLastMonthProduction(srcId, line.cargo) : -1;
      }
      /* RAIL-LINE-HEALTH : un IndustryID reattribue, un cargo plus produit (srcProd < 0) ou
       * une fermeture annoncee rendent la source morte pour la sante de la ligne ; le panneau IA
       * garde la lecture brute. */
      if (srcAlive && vehicleType == AIVehicle.VT_RAIL
          && OpexLineHealthSourceDead(line, srcProd)) {
        srcAlive = 0;
        if (DECISION_LOG) OpexDecide("LINE_HEALTH", "event=src_dead line=" + line.lineId
            + " industry=" + line.srcIndustry + " cargo=" + line.cargo + " src_prod=" + srcProd
            + " src_tile=" + (("lhSrcTile" in line) ? line.lhSrcTile : -1));
      }
      OpexUpdateFreightLineHealth(line, year, anchor, stationB, profit, runCost, srcAlive, srcProd);
    } else if (vehicleType == AIVehicle.VT_AIR) {
      OpexUpdateAirLineHealth(line, year, anchor, profit);
    }
  }
  if (PROBE_CHRONOLOGY_ENABLED) {
    local sumProf = 0;
    local sumRev = 0;
    local profCount = 0;
    local lossCount = 0;
    foreach (l in this._lines) {
      local p = ("lastProfit" in l) ? l.lastProfit : 0;
      local r = ("lastRevenue" in l) ? l.lastRevenue : 0;
      sumProf += p;
      sumRev += r;
      if (p >= 0) profCount++;
      else lossCount++;
    }
    OpexLogChronologyProbe("phase=line_profit_summary year=" + year + " profit_year=" + (year - 1)
        + " lines=" + this._lines.len()
        + " prof_sum=" + sumProf + " rev_sum=" + sumRev
        + " prof_lines=" + profCount + " loss_lines=" + lossCount);
  }
  {
    OpexRealizationPublishFactors(realizationTotalsByMode, year);
  }
  if (airRealizationByArm != null) {
    OpexAirApplyRealizationSums(airRealizationByArm, year, "annual");
  }
  /* Les projets AIR deja construits dans le vivier conservent l'ancien
   * decisionEconomics : la revision aerienne seule ne les recalcule pas. */
  if (OpexEstimPublishRevenueFactors(estimRevSums, year, "annual")) {
    if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=raise site=opcode_report_lines was=" + (this._portfolioInvalidated ? 1 : 0));
    this._portfolioInvalidated = true;
  }
  if (PROBE_BOTTLENECK_ENABLED && BOTTLENECK_PENDING_FOLLOWUPS != null) {
    foreach (item in BOTTLENECK_PENDING_FOLLOWUPS) {
      OpexLogBottleneckProbe("phase=affordable_pending pass=" + item.passId + " passes_waited=" + item.passesWaited
          + " target=" + item.topAffordableProjectKey);
    }
  }
  if (PROBE_BOTTLENECK_ENABLED) {
    foreach (m in ["rail", "road", "air", "water"]) {
      local nLines = lineCountsByMode[m];
      if (nLines > 0) {
        local pList = profitRatiosByMode[m];
        local rList = revenueRatiosByMode[m];
        local medP = OpexMedianFloat(pList);
        local medR = OpexMedianFloat(rList);
        OpexLogBottleneckProbe("phase=annual_calibration year=" + year + " profit_year=" + (year - 1)
            + " mode=" + m + " n=" + nLines + " n_prof=" + pList.len() + " n_rev=" + rList.len()
            + " med_real_pred_prof=" + medP + " med_real_pred_rev=" + medR);
      }
    }
    OpexLogBottleneckProbe("phase=plane_choice_count year=" + year
        + " calls=" + OPEX_AIR_DISCOUNT_CHOICE_CALLS
        + " differ_roi=" + OPEX_AIR_DISCOUNT_DIFFER_ROI
        + " differs_from_affordable=" + OPEX_AIR_DISCOUNT_DIFFER_COUNT);
    OPEX_AIR_DISCOUNT_CHOICE_CALLS = 0;
    OPEX_AIR_DISCOUNT_DIFFER_ROI = 0;
    OPEX_AIR_DISCOUNT_DIFFER_COUNT = 0;
    local reportedBuildYear = year - 1;
    if (reportedBuildYear >= OPEX_START_YEAR) {
      OpexPoolPipelineFlushLedger(reportedBuildYear);
      OpexChainBuildFlushYear(reportedBuildYear);
      if (PROBE_POOL_INVALIDATION) OpexLayerRegenProbeFlushYear(reportedBuildYear);
      OpexFlushAirRebuildCounts(reportedBuildYear);
    }
  }
  /* Annee de depart reelle (OPEX_START_YEAR), pas 1970 : une partie 1930
   * publie aussi ses bilans annuels. */
  /* la telemetrie du bras causal doit rester disponible sans
   * la sonde du portefeuille, sinon activer la sonde changerait le protocole mesure. */
  {
    local reportedBypassYear = year - 1;
    if (reportedBypassYear >= OPEX_START_YEAR && CHAIN_BUILD_BYPASS_YEAR == reportedBypassYear) {
      OpexChainBypassFlushYear(reportedBypassYear);
    }
  }
}

function OpexLocoReplaceStepProfit()
{
  local pending = this._locoReplacePending;
  local line = this._locoReplacePendingLine; // pas de recherche O(nombre de lignes) par passage.
  if (("locoSwap" in pending) && pending.locoSwap) {
    OpexRailLocoSwapReplaceStep(this, pending, line);
    return;
  }
  local oldVehicle = pending.vehicle;
  /* Champs absents d'une sauvegarde anterieure : les defauts du journal. */
  local lineProfit = ("lineProfit" in pending) ? pending.lineProfit : 0;
  local waiting = ("waiting" in pending) ? pending.waiting : 0;
  local rating = ("rating" in pending) ? pending.rating : -1;
  local load = ("load" in pending) ? pending.load : 0;
  local delivered = ("delivered" in pending) ? pending.delivered : 0;
  if (line == null || (("scrapping" in line) && line.scrapping) || !AIVehicle.IsValidVehicle(oldVehicle)) {
    this._locoReplacePending = null; this._locoReplacePendingLine = null;
    return;
  }
  if (!AIVehicle.IsStoppedInDepot(oldVehicle)) {
    /* Entretien des boucles, bit 1. Aucun envoi en cours tant que le depot le plus
     * proche n'est pas un depot de la boucle ; un essai par jour au plus. */
    if (("loopDeferred" in pending) && pending.loopDeferred == 1) {
      if (AIDate.GetCurrentDate() >= pending.deadline) {
        OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, pending.cost, "keep",
            "loop_depot_timeout", lineProfit, waiting, rating, load, delivered);
        this._locoReplacePending = null; this._locoReplacePendingLine = null;
      } else if (AIDate.GetCurrentDate() > pending.loopTry) {
        pending.loopTry = AIDate.GetCurrentDate();
        local outcome = OpexLocoReplaceLoopSend(line, oldVehicle, pending.deadline - pending.loopTry);
        if (outcome == "sent") pending.loopDeferred = 0;
      }
      return;
    }
    if (AIDate.GetCurrentDate() >= pending.deadline) {
      /* deuxieme appel : annule l'ordre automatique ; ligne convertie : seulement un arret
       * au depot (rail_double_link.nut, OpexRailDoubleLinkCancel). */
      OpexRailDoubleLinkCancel(line, oldVehicle, "replace_locomotive_timeout");
      OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, pending.cost, "keep", "depot_timeout",
          lineProfit, waiting, rating, load, delivered);
      this._locoReplacePending = null; this._locoReplacePendingLine = null;
    }
    return;
  }
  if (pending.phase == "resume") {
    if (OpexLocoReplaceRestartTrain(line, oldVehicle, AIDate.GetCurrentDate() >= pending.deadline)) {
      this._locoReplacePending = null; this._locoReplacePendingLine = null;
    }
    return;
  }
  local depot = AIVehicle.GetLocation(oldVehicle);
  /* Sur une boucle de fret longue distance, la rame neuve repart sur l'ordre
   * A. Le depot atteint par l'ancienne rame peut etre celui de voie 1, d'ou A
   * n'est accessible qu'a contresens : reconstruire au depot de voie 2 (ou
   * renoncer s'il manque, la recompatibilite ci-dessous echoue alors). */
  local loopRenewal = false;
  if (OpexLongGoodsLoopDepot(line) != line.depot) {
    loopRenewal = true;
    local reached = depot;
    depot = OpexLongGoodsLoopDepot(line);
    if (DECISION_LOG)
      OpexLongGoodsLog("LOOP_DEPOT", "line=" + line.lineId + " phase=renewal reached=" + reached
          + " depot=" + depot + " track=" + (depot < 0 ? "none" : "track2")
          + " reason=" + (depot < 0 ? "no_track2_depot" : "first_order_A_with_flow"));
  }
  /* rail_depot_guard bit 1 : SendVehicleToDepot a laisse OpenTTD choisir le depot le
   * plus proche, qui peut appartenir a une autre ligne quand les reseaux se touchent
   * et laisser le train neuf sans chemin vers sa gare. L'ancienne
   * rame y est vendue comme avant ; la neuve nait au premier depot de la ligne. */
  local guard = null;
  if (!loopRenewal && !OpexRailLineOwnsDepot(line, depot)) {
    local home = (("depot" in line) && line.depot != null && AIRail.IsRailDepotTile(line.depot)) ? line.depot : -1;
    guard = { reached = depot, depot = home };
    depot = home;
    /* Sans depot de ligne, la recompatibilite ci-dessous echoue : resume existant. */
    if (home < 0) OpexRailDepotGuardLog("replace_locomotive", line.lineId, guard, -1, "no_line_depot");
  }
  local loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
  local wagon = OpexLocoReplaceBuildSpec(pending.wagon, line.cargo, true);
  local price = loco.price + pending.wagons * wagon.price;
  local sale = OpexLocoReplaceSaleValue(oldVehicle);
  local cost = sale != null ? price - sale : price;
  /* Recontrole au depot : prix, projet marginal, compatibilite et liquidite brute.
   * La revente ne finance jamais un achat qui pourrait echouer ensuite. */
  local compatible = AIRail.IsRailDepotTile(depot) && AIEngine.IsBuildable(pending.engine)
      && AIEngine.IsBuildable(pending.wagon) && AIEngine.HasPowerOnRail(pending.engine, AIRail.GetRailType(depot))
      && AIEngine.CanRunOnRail(pending.wagon, AIRail.GetRailType(depot));
  /* Le trajet jusqu'au depot peut traverser un nouvel exercice ou une variation
   * de prix. Recalculer le gain avec l'entretien actuel et le stock
   * maintenant observe, sans figer le gain du jour de l'envoi. */
  local state = (line.lineId in this._locoReplaceStates) ? this._locoReplaceStates[line.lineId] : null;
  local number = AIVehicle.GetNumWagons(oldVehicle) - 1;
  local currentPlan = null;
  local targetPlan = null;
  if (state != null && state.annualDays > 0 && number > 0 && line.vehicles.len() > 0) {
    local wagonEngine = AIVehicle.GetWagonEngineType(oldVehicle, 1);
    local stock = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationA), line.cargo);
    if (line.kind == "pax") stock += AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationB), line.cargo);
    local monthly = (state.annualDelivered * 365.0 / state.annualDays + stock) / (12 * line.vehicles.len());
    local stationA = AIStation.GetStationID(line.stationA);
    if (AIStation.IsValidStation(stationA)) {
      local ratingNow = AIStation.GetCargoRating(stationA, line.cargo);
      if (line.kind == "pax") {
        local stationB = AIStation.GetStationID(line.stationB);
        if (AIStation.IsValidStation(stationB)) {
          local ratingB = AIStation.GetCargoRating(stationB, line.cargo);
          if (ratingB < ratingNow) ratingNow = ratingB;
        }
      }
      if (ratingNow >= 0) rating = ratingNow;
    }
    monthly = OpexLocoReplaceRawDemand(line, line.vehicles, rating, monthly);
    local wagonLimits = OpexLocoReplaceWagonSpeedLimit();
    local serviceLoco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(oldVehicle), line.cargo, false);
    local serviceWagon = OpexLocoReplaceBuildSpec(wagonEngine, line.cargo, true);
    local serviceSpeed = OpexLocoReplaceConsistSpeed(serviceLoco, serviceWagon, wagonLimits);
    currentPlan = OpexLocoReplaceEvalPlan(line, serviceLoco, serviceWagon, number, monthly, rating, serviceSpeed, wagonLimits);
    targetPlan = OpexLocoReplaceEvalPlan(line, loco, wagon, pending.wagons, monthly, rating, serviceSpeed, wagonLimits);
  }
  local refreshed = OpexEstimLocoReplaceProject(currentPlan, targetPlan, oldVehicle, sale, line);
  local estimPays = false;
  if (refreshed != null) {
    pending.gain = refreshed.deltaP;
    OpexEstimVLog("V257_DEPOT", line.lineId, refreshed);
    estimPays = refreshed.deltaP > 0 && refreshed.score > 0;
  } else {
    /* Sans projet valable, conserver le gain historique du journal et de
     * la transaction en attente de redemarrage. Aucun achat dans ce cas. */
    pending.gain = 0;
    if (currentPlan != null && targetPlan != null && currentPlan.revenue > 0) {
      local running = AIVehicle.GetRunningCost(oldVehicle);
      local realRevenue = AIVehicle.GetProfitLastYear(oldVehicle) + running;
      if (realRevenue > 0)
        pending.gain = (realRevenue * (targetPlan.revenue.tofloat() / currentPlan.revenue - 1.0)
            + running - targetPlan.running).tointeger();
    }
  }
  if (sale == null || !compatible || !estimPays
      /* rail_lost_guard bit 1 : la rame d'origine repart, pas de rame neuve sur une ligne perdue. */
      || OpexRailLineLostBlocked(line, "replace_locomotive")
      || AICompany.GetBankBalance(AICompany.COMPANY_SELF) <
          OpexEstimFinanceCapital("rail", price, 0, true)) {
    pending.phase = "resume";
    local resumed = OpexLocoReplaceRestartTrain(line, oldVehicle);
    if (guard != null && guard.depot >= 0) OpexRailDepotGuardLog("replace_locomotive", line.lineId, guard, -1, "depot_recheck");
    OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, cost, "keep", "depot_recheck",
        lineProfit, waiting, rating, load, delivered);
    if (resumed) { this._locoReplacePending = null; this._locoReplacePendingLine = null; }
    return;
  }
  local previousType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(AIRail.GetRailType(depot));
  /* Le builder existant mesure la longueur reelle et conserve chaque wagon
   * pour rollback. Il ne demarre aucun vehicule avant validation des ordres. */
  local equipment = { wagonByCargo = {} };
  equipment.wagonByCargo.rawset(line.cargo, wagon);
  /* Une sauvegarde peut interrompre les commandes du builder. Conserver le
   * contenu initial du depot pour retrouver ses creations partielles au Load. */
  pending.depot <- depot;
  pending.before <- [];
  local before = AIVehicleList(); // inclut les wagons libres, contrairement a la liste par ordres.
  for (local vehicle = before.Begin(); !before.IsEnd(); vehicle = before.Next()) {
    if (AIVehicle.GetLocation(vehicle) == depot) pending.before.append(vehicle);
  }
  pending.phase = "building";
  local built = OpexBuildTrains(equipment, line.cargo, line.kind, depot,
      line.stationA, line.stationB, 1, loco, pending.wagons, line.platformLength, false);
  AIRail.SetCurrentRailType(previousType);
  local newVehicle = built.vehicles.len() > 0 ? built.vehicles[0] : -1;
  pending.newVehicle = newVehicle;
  /* CopyOrders ne reinitialise l'index que si le nombre d'ordres differe
   * (15.3 CmdCloneOrder). La rame neuve est deja sur l'ordre 0, et
   * CmdSkipToOrder refuse l'ordre deja courant. Deja courant = succes. */
  local reason = null;
  if (built.failed) {
    reason = "build_failed";
  } else if (!AIOrder.CopyOrders(newVehicle, oldVehicle)) {
    reason = "copy_orders_failed";
  } else {
    local here = AIOrder.ResolveOrderPosition(newVehicle, AIOrder.ORDER_CURRENT);
    /* Sur une boucle de fret longue distance, la rame neuve est au depot de voie 2 (B->A). L'ordre courant
     * de l'ancienne rame (souvent B) n'y est accessible qu'apres un rebroussement
     * au terminus A. Le train risque de ne pas trouver cet itineraire.
     * Elle part donc vers la gare en aval de son depot. */
    local order = pending.order;
    /* Entretien des boucles, bit 1. L'ancienne rame n'a ete envoyee qu'a un depot de
     * la boucle ; la neuve, nee la, part aussi vers la gare en aval. */
    if (!loopRenewal && OpexLongGoodsIsLoopLine(line)
        && OpexLongGoodsIsLoopDepot(line, depot)) loopRenewal = true;
    if (loopRenewal) {
      order = OpexRailLoopDownstreamOrder(line, newVehicle, depot);
      if (DECISION_LOG)
        OpexLongGoodsLog("LOOP_ORDER", "line=" + line.lineId + " phase=renewal vehicle=" + newVehicle
            + " depot=" + depot + " old_order=" + pending.order + " order=" + order);
    } else if (guard != null) {
      /* Ordre d'une rame nee au premier depot de la ligne, cherche par gare :
       * pending.order valait depuis le depot etranger, pas depuis celui-ci. */
      order = OpexRailDepotGuardOrder(line, newVehicle, depot);
    }
    if (guard != null) guard.order <- order;
    if (order < 0) {
      reason = "loop_order_missing";
      if (guard != null) reason = "guard_order_missing";
    } else if (here != order && !AIOrder.SkipToOrder(newVehicle, order)) {
      reason = "skip_order_failed";
    } else if (!AIVehicle.StartStopVehicle(newVehicle)) {
      reason = "start_failed";
    }
  }
  if (reason != null) {
    foreach (vehicle in built.rollbackVehicles) {
      OpexLocoReplaceDiscardTrain(this, vehicle);
    }
    pending.newVehicle = -1; // vendu : le prochain achat peut reprendre ce numero.
    pending.phase = "resume";
    local resumed = OpexLocoReplaceRestartTrain(line, oldVehicle);
    if (guard != null) OpexRailDepotGuardLog("replace_locomotive", line.lineId, guard, ("order" in guard) ? guard.order : -1, reason);
    OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, cost, "keep", reason,
        lineProfit, waiting, rating, load, delivered);
    if (resumed) { this._locoReplacePending = null; this._locoReplacePendingLine = null; }
    return;
  }
  OpexKeepReplaced(this, line, pending);
  pending.phase = "started";
  line.loco = loco;
  line.wagons = pending.wagons;
  line.wagonId = pending.wagon;
  OpexSaveProjectionInvalidate(this, line); // identites de flotte a jour des la prochaine sauvegarde.
  /* L'ancien train est arrete au depot ; le retireur existant reessaie une vente refusee. */
  if (!AIVehicle.SellVehicle(oldVehicle)) {
    if (this._vehiclesToRetire == null) this._vehiclesToRetire = {};
    this._vehiclesToRetire.rawset(oldVehicle, { lineId = line.lineId,
      startedDate = AIDate.GetCurrentDate(), lastSendDate = AIDate.GetCurrentDate(), attempts = 1 });
  }
  if (guard != null) OpexRailDepotGuardLog("replace_locomotive", line.lineId, guard, guard.order, "replaced");
  if (DECISION_LOG) OpexDecide("V257_REPLACE", "line=" + line.lineId + " old_veh=" + oldVehicle
      + " new_veh=" + newVehicle + " current=" + pending.current + " best=" + pending.engine
      + " wagons=" + pending.wagons + " price=" + price + " cost=" + cost + " gain=" + pending.gain);
  this._locoReplacePending = null; this._locoReplacePendingLine = null;
}

function OpexLocoReplaceReconcileProfit(owner)
{
  owner._locoReplaceCache = null;
  owner._locoReplaceCatalog = null;
  owner._locoReplacePendingLine = null;
  if (owner._locoReplaceCursor < 0 || owner._locoReplaceCursor >= owner._lines.len()) owner._locoReplaceCursor = 0;
  if (owner._locoReplacePriorityRemaining < 0) owner._locoReplacePriorityRemaining = 0;
  if (owner._locoReplacePriorityRemaining > owner._lines.len()) owner._locoReplacePriorityRemaining = owner._lines.len();
  local states = {};
  if (SAVE_FULL_STATE && owner._locoReplaceStates != null) {
    foreach (line in owner._lines) {
      if (!(line.lineId in owner._locoReplaceStates)) continue;
      local state = owner._locoReplaceStates[line.lineId];
      if (typeof state != "table" || !("since" in state) || !("nextDate" in state)
          || !("delivered" in state) || !("loads" in state) || typeof state.loads != "table"
          || !("annualDelivered" in state) || !("annualDays" in state)) continue;
      states.rawset(line.lineId, state);
    }
  }
  owner._locoReplaceStates = SAVE_FULL_STATE ? states : null;
  local pending = owner._locoReplacePending;
  if (pending == null) return;
  local line = owner._findLineById(pending.lineId);
  owner._locoReplacePendingLine = line;
  if (("locoSwap" in pending) && pending.locoSwap) {
    OpexRailLocoSwapReconcile(owner, pending, line);
    return;
  }
  local newVehicle = pending.newVehicle;
  local adopted = line != null && AIVehicle.IsValidVehicle(newVehicle)
      && !AIVehicle.IsStoppedInDepot(newVehicle);
  if (line == null && AIVehicle.IsValidVehicle(newVehicle)) OpexLocoReplaceDiscardTrain(owner, newVehicle);
  if (line == null && AIVehicle.IsValidVehicle(pending.vehicle)) OpexLocoReplaceDiscardTrain(owner, pending.vehicle);
  if (adopted) {
    OpexKeepReplaced(owner, line, pending);
    local mapped = false;
    for (local index = 0; index < line.vehicles.len(); index++) {
      if (line.vehicles[index] == newVehicle) mapped = true;
      if (line.vehicles[index] == pending.vehicle) { line.vehicles[index] = newVehicle; mapped = true; }
    }
    if (!mapped) line.vehicles.append(newVehicle);
    line.loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
    line.wagons = pending.wagons;
    line.wagonId = pending.wagon;
    if (AIVehicle.IsValidVehicle(pending.vehicle) && AIVehicle.IsStoppedInDepot(pending.vehicle)) {
      if (!AIVehicle.SellVehicle(pending.vehicle)) {
        if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
        owner._vehiclesToRetire.rawset(pending.vehicle, { lineId = line.lineId,
          startedDate = AIDate.GetCurrentDate(), lastSendDate = AIDate.GetCurrentDate(), attempts = 1 });
      }
    }
  } else if (("depot" in pending) && ("before" in pending) && AIRail.IsRailDepotTile(pending.depot)) {
    local vehicles = AIVehicleList();
    for (local vehicle = vehicles.Begin(); !vehicles.IsEnd(); vehicle = vehicles.Next()) {
      if (AIVehicle.GetLocation(vehicle) == pending.depot && AIVehicle.IsStoppedInDepot(vehicle)
          && !OpexWaterContains(pending.before, vehicle) && !OpexIdentityListed(owner._lines, vehicle))
        OpexLocoReplaceDiscardTrain(owner, vehicle);
    }
    pending.newVehicle = -1;
  }
  if (adopted || !SAVE_FULL_STATE || line == null || pending.phase != "depot") {
    local keepResume = false;
    if (!adopted && line != null && (!("scrapping" in line) || !line.scrapping)
        && AIVehicle.IsValidVehicle(pending.vehicle)) {
      if (AIVehicle.IsStoppedInDepot(pending.vehicle)) {
        if (!OpexLocoReplaceRestartTrain(line, pending.vehicle, !SAVE_FULL_STATE) && SAVE_FULL_STATE) {
          pending.phase = "resume";
          keepResume = true;
        }
      }
      else if (pending.phase == "depot" && !(("loopDeferred" in pending) && pending.loopDeferred == 1))
        OpexRailDoubleLinkCancel(line, pending.vehicle, "replace_locomotive_load"); // un envoi differe n'a aucun ordre a annuler.
    }
    if (!keepResume) { owner._locoReplacePending = null; owner._locoReplacePendingLine = null; }
  }
  OpexSaveProjectionInvalidate(owner, line);
}

function OpexDispatchAirFleetRenewAirProfit(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  if (this._lastAirRenewalReviewMonth == ym) return false;
  this._lastAirRenewalReviewMonth = ym;

  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local loan = AICompany.GetLoanAmount();
  if (loan > 0) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=loan loan=" + loan);
    return true;
  }
  if (cashStop) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=cash_stop");
    return true;
  }

  if (this._lines == null || this._lines.len() == 0 || this._catalog == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_lines");
    return true;
  }

  local bestLine = null;
  local bestVeh = -1;
  local bestAge = -1;
  local bestProfit = 0;
  local bestNewEngine = -1;
  local curEngine = -1;
  local nAirLines = 0;
  local nOutdated = 0;
  local candidates = [];
  local rank = 0;
  local bestProject = null;
  local kDec = OpexComputeDiscountFactor().K_dec;

  foreach (line in this._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    nAirLines++;

    local lineProfit = 0;
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) lineProfit += AIVehicle.GetProfitLastYear(v);
    }
    /* Ligne rentable requise */
    if (lineProfit <= 0) continue;

    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (this._vehiclesToRetire != null && (v in this._vehiclesToRetire)) continue;
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      candidates.append({
        veh = v,
        line = line,
        age = AIVehicle.GetAge(v),
        profit = AIVehicle.GetProfitLastYear(v),
        engine = AIVehicle.GetEngineType(v),
        rank = rank++
      });
    }
  }

  /* Ordre de preference : age decroissant, profit croissant, rang croissant */
  candidates.sort(OpexAirRefreshOrder);

  local lineTargetCache = {};
  foreach (cand in candidates) {
    local lineKey = ("lineId" in cand.line) ? cand.line.lineId : cand.line;
    if (!(lineKey in lineTargetCache)) {
      lineTargetCache[lineKey] <- OpexAirBestEngineForLine(cand.line, this._catalog);
    }

    local targetEngine = lineTargetCache[lineKey];
    if (targetEngine == null) continue;
    if (cand.engine == targetEngine) continue;

    local airportTile = ("originA" in cand.line) && AIAirport.IsAirportTile(cand.line.originA)
        ? cand.line.originA : cand.line.stationA;
    local hangar = AIAirport.GetHangarOfAirport(airportTile);
    if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) continue;
    local project = OpexEstimAirRenewProject(cand.line, cand.veh, targetEngine, this._catalog, hangar, kDec);
    if (project == null || project.deltaP <= 0 || project.score <= 0) continue;
    if (bestProject != null && project.score <= bestProject.score) continue;
    bestProject = project;
    nOutdated = 1;
    bestLine = cand.line;
    bestVeh = cand.veh;
    bestAge = cand.age;
    bestProfit = cand.profit;
    bestNewEngine = targetEngine;
    curEngine = cand.engine;
  }

  if (bestVeh < 0 || bestLine == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_candidate air_lines=" + nAirLines + " outdated=" + nOutdated);
    return true;
  }

  local price = AIEngine.GetPrice(bestNewEngine);
  OpexEstimVLog("V252", bestLine.lineId, bestProject);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local threshold = 0;
  if (price <= 0 || cash < price) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=cost cash=" + cash + " cost=" + price + " threshold=" + threshold + " line=" + bestLine.lineId);
    return true;
  }

  local airportTile = ("originA" in bestLine) && AIAirport.IsAirportTile(bestLine.originA)
      ? bestLine.originA : bestLine.stationA;
  local hangar = AIAirport.GetHangarOfAirport(airportTile);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_hangar line=" + bestLine.lineId);
    return true;
  }

  if (!MODE_AIR || !OpexModeAllowedByGame("air")) return true;
  local cargo = ("cargo" in bestLine) ? bestLine.cargo : this._catalog.paxCargo;
  /* Le journal de flotte enregistre les profits passes de l'ancien appareil.
   * Il est distinct du delta marginal evalue dans bestProject. */
  local fleetShadowEvent = OPEX_AIR_FLEET_SHADOW_PROBE
      ? OpexAirFleetShadowBefore(this, "renewal", bestLine.lineId, price,
                        null, -1, curEngine, bestNewEngine, null, threshold, bestProfit) : null;
  if (fleetShadowEvent != null) OpexAirFleetShadowReady(fleetShadowEvent);
  local newPlane = AIVehicle.BuildVehicleWithRefit(hangar, bestNewEngine, cargo);
  if (!AIVehicle.IsValidVehicle(newPlane)) {
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "build_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=build_failed line=" + bestLine.lineId + " engine=" + bestNewEngine);
    return true;
  }

  local needsOrdinary = (AIR_PICKUP_ARMED.len() > 0 && (bestLine in AIR_PICKUP_ARMED))
      || AIR_PICKUP_RELEASE.len() > 0;
  local ordersOk = needsOrdinary ? OpexAirPickupOrdinaryOrders(newPlane, bestLine)
      : (AIOrder.ShareOrders(newPlane, bestVeh) || AIOrder.CopyOrders(newPlane, bestVeh));
  if (!ordersOk) {
    if (AIVehicle.IsStoppedInDepot(newPlane)) AIVehicle.SellVehicle(newPlane);
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "order_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=order_failed line=" + bestLine.lineId);
    return true;
  }

  if (!AIVehicle.StartStopVehicle(newPlane)) {
    if (AIVehicle.IsStoppedInDepot(newPlane)) AIVehicle.SellVehicle(newPlane);
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "start_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=start_failed line=" + bestLine.lineId);
    return true;
  }

  OpexBeginAirProfit(this, bestLine, bestVeh, newPlane, bestNewEngine, false, false);
  bestLine.vehicles.append(newPlane);
  for (local i = 0; i < bestLine.vehicles.len(); i++) {
    if (bestLine.vehicles[i] == bestVeh) {
      OpexKeepReplaced(this, bestLine, bestLine.airProfit, i);
      break;
    }
  }
  if (("vehicle" in bestLine) && bestLine.vehicle == bestVeh) {
    bestLine.vehicle = newPlane;
  }
  bestLine.refleetEngine = bestNewEngine;
  if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "built", 0, 1);

  /* Retraite et mise a la casse de l'ancien appareil via le mecanisme existant */
  if (this._vehiclesToRetire == null) this._vehiclesToRetire = {};
  this._vehiclesToRetire.rawset(bestVeh, {
    lineId = bestLine.lineId, startedDate = date, lastSendDate = date, attempts = 1
  });
  delete bestLine.airProfit;
  AIVehicle.SendVehicleToDepot(bestVeh);
  if (AIVehicle.IsStoppedInDepot(bestVeh)) {
    if (AIVehicle.SellVehicle(bestVeh)) {
      delete this._vehiclesToRetire[bestVeh];
    }
  }

  if (DECISION_LOG) OpexDecide("V252_REPLACE", "line=" + bestLine.lineId + " old_engine=" + curEngine
             + " new_engine=" + bestNewEngine + " old_veh=" + bestVeh + " new_veh=" + newPlane
             + " price=" + price + " age=" + bestAge + " profit=" + bestProfit);
  return true;
}

function OpexDispatchAirFleetRenewCashProfit(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  if (this._lastAirRenewalReviewMonth == ym) return false;
  this._lastAirRenewalReviewMonth = ym;

  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  if (cashStop) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=cash_stop");
    return true;
  }

  if (this._lines == null || this._lines.len() == 0 || this._catalog == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_lines");
    return true;
  }

  local bestLine = null;
  local bestVeh = -1;
  local bestAge = -1;
  local bestProfit = 0;
  local bestNewEngine = -1;
  local curEngine = -1;
  local nAirLines = 0;
  local nOutdated = 0;
  local candidates = [];
  local rank = 0;
  local bestProject = null;
  local kDec = OpexComputeDiscountFactor().K_dec;

  foreach (line in this._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    nAirLines++;

    local lineProfit = 0;
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) lineProfit += AIVehicle.GetProfitLastYear(v);
    }
    /* Ligne rentable requise */
    if (lineProfit <= 0) continue;

    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (this._vehiclesToRetire != null && (v in this._vehiclesToRetire)) continue;
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      candidates.append({
        veh = v,
        line = line,
        age = AIVehicle.GetAge(v),
        profit = AIVehicle.GetProfitLastYear(v),
        engine = AIVehicle.GetEngineType(v),
        rank = rank++
      });
    }
  }

  /* Ordre de preference : age decroissant, profit croissant, rang croissant */
  candidates.sort(OpexAirRefreshOrder);

  local lineTargetCache = {};
  foreach (cand in candidates) {
    local lineKey = ("lineId" in cand.line) ? cand.line.lineId : cand.line;
    if (!(lineKey in lineTargetCache)) {
      lineTargetCache[lineKey] <- OpexAirBestEngineForLine(cand.line, this._catalog);
    }

    local targetEngine = lineTargetCache[lineKey];
    if (targetEngine == null) continue;
    if (cand.engine == targetEngine) continue;

    local airportTile = ("originA" in cand.line) && AIAirport.IsAirportTile(cand.line.originA)
        ? cand.line.originA : cand.line.stationA;
    local hangar = AIAirport.GetHangarOfAirport(airportTile);
    if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) continue;
    local project = OpexEstimAirRenewProject(cand.line, cand.veh, targetEngine, this._catalog, hangar, kDec);
    if (project == null || project.deltaP <= 0 || project.score <= 0) continue;
    if (bestProject != null && project.score <= bestProject.score) continue;
    bestProject = project;
    nOutdated = 1;
    bestLine = cand.line;
    bestVeh = cand.veh;
    bestAge = cand.age;
    bestProfit = cand.profit;
    bestNewEngine = targetEngine;
    curEngine = cand.engine;
  }

  if (bestVeh < 0 || bestLine == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_candidate air_lines=" + nAirLines + " outdated=" + nOutdated);
    return true;
  }

  local price = AIEngine.GetPrice(bestNewEngine);
  OpexEstimVLog("V252", bestLine.lineId, bestProject);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local threshold = 0;
  if (price <= 0 || cash < price) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=cost cash=" + cash + " cost=" + price + " threshold=" + threshold + " line=" + bestLine.lineId);
    return true;
  }

  local airportTile = ("originA" in bestLine) && AIAirport.IsAirportTile(bestLine.originA)
      ? bestLine.originA : bestLine.stationA;
  local hangar = AIAirport.GetHangarOfAirport(airportTile);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_hangar line=" + bestLine.lineId);
    return true;
  }

  if (!MODE_AIR || !OpexModeAllowedByGame("air")) return true;
  local cargo = ("cargo" in bestLine) ? bestLine.cargo : this._catalog.paxCargo;
  /* Le journal de flotte enregistre les profits passes de l'ancien appareil.
   * Il est distinct du delta marginal evalue dans bestProject. */
  local fleetShadowEvent = OPEX_AIR_FLEET_SHADOW_PROBE
      ? OpexAirFleetShadowBefore(this, "renewal", bestLine.lineId, price,
                        null, -1, curEngine, bestNewEngine, null, threshold, bestProfit) : null;
  if (fleetShadowEvent != null) OpexAirFleetShadowReady(fleetShadowEvent);
  local newPlane = AIVehicle.BuildVehicleWithRefit(hangar, bestNewEngine, cargo);
  if (!AIVehicle.IsValidVehicle(newPlane)) {
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "build_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=build_failed line=" + bestLine.lineId + " engine=" + bestNewEngine);
    return true;
  }

  local needsOrdinary = (AIR_PICKUP_ARMED.len() > 0 && (bestLine in AIR_PICKUP_ARMED))
      || AIR_PICKUP_RELEASE.len() > 0;
  local ordersOk = needsOrdinary ? OpexAirPickupOrdinaryOrders(newPlane, bestLine)
      : (AIOrder.ShareOrders(newPlane, bestVeh) || AIOrder.CopyOrders(newPlane, bestVeh));
  if (!ordersOk) {
    if (AIVehicle.IsStoppedInDepot(newPlane)) AIVehicle.SellVehicle(newPlane);
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "order_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=order_failed line=" + bestLine.lineId);
    return true;
  }

  if (!AIVehicle.StartStopVehicle(newPlane)) {
    if (AIVehicle.IsStoppedInDepot(newPlane)) AIVehicle.SellVehicle(newPlane);
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "start_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=start_failed line=" + bestLine.lineId);
    return true;
  }

  OpexBeginAirProfit(this, bestLine, bestVeh, newPlane, bestNewEngine, false, false);
  bestLine.vehicles.append(newPlane);
  for (local i = 0; i < bestLine.vehicles.len(); i++) {
    if (bestLine.vehicles[i] == bestVeh) {
      OpexKeepReplaced(this, bestLine, bestLine.airProfit, i);
      break;
    }
  }
  if (("vehicle" in bestLine) && bestLine.vehicle == bestVeh) {
    bestLine.vehicle = newPlane;
  }
  bestLine.refleetEngine = bestNewEngine;
  if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "built", 0, 1);

  /* Retraite et mise a la casse de l'ancien appareil via le mecanisme existant */
  if (this._vehiclesToRetire == null) this._vehiclesToRetire = {};
  this._vehiclesToRetire.rawset(bestVeh, {
    lineId = bestLine.lineId, startedDate = date, lastSendDate = date, attempts = 1
  });
  delete bestLine.airProfit;
  AIVehicle.SendVehicleToDepot(bestVeh);
  if (AIVehicle.IsStoppedInDepot(bestVeh)) {
    if (AIVehicle.SellVehicle(bestVeh)) {
      delete this._vehiclesToRetire[bestVeh];
    }
  }

  if (DECISION_LOG) OpexDecide("V252_REPLACE", "line=" + bestLine.lineId + " old_engine=" + curEngine
             + " new_engine=" + bestNewEngine + " old_veh=" + bestVeh + " new_veh=" + newPlane
             + " price=" + price + " age=" + bestAge + " profit=" + bestProfit);
  return true;
}

function OpexDispatchAirFleetRenewIdleProfit(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = year * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  if (this._lastAirRenewalReviewMonth == ym) return false;
  this._lastAirRenewalReviewMonth = ym;

  local cashStop = OPEX_AIR_RENEW_CASH_STOP;
  ::OPEX_AIR_RENEW_CASH_STOP = false;
  local loan = AICompany.GetLoanAmount();
  /* Opened every month, also when the review then stops. */
  local purse = OpexIdlePurse(this);
  if (cashStop) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=cash_stop");
    return true;
  }

  if (this._lines == null || this._lines.len() == 0 || this._catalog == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_lines");
    return true;
  }

  local bestLine = null;
  local bestVeh = -1;
  local bestAge = -1;
  local bestProfit = 0;
  local bestNewEngine = -1;
  local curEngine = -1;
  local nAirLines = 0;
  local nOutdated = 0;
  local candidates = [];
  local offers = [];
  local rank = 0;
  local bestProject = null;
  local kDec = OpexComputeDiscountFactor().K_dec;

  foreach (line in this._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    nAirLines++;

    local lineProfit = 0;
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) lineProfit += AIVehicle.GetProfitLastYear(v);
    }
    /* Ligne rentable requise */
    if (lineProfit <= 0) continue;

    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (this._vehiclesToRetire != null && (v in this._vehiclesToRetire)) continue;
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      candidates.append({
        veh = v,
        line = line,
        age = AIVehicle.GetAge(v),
        profit = AIVehicle.GetProfitLastYear(v),
        engine = AIVehicle.GetEngineType(v),
        rank = rank++
      });
    }
  }

  /* Ordre de preference : age decroissant, profit croissant, rang croissant */
  candidates.sort(OpexAirRefreshOrder);

  if (DECISION_LOG && AIR_RENEW_FORECAST) OPEX_IDLE.noForecast = 0;
  local lineTargetCache = {};
  foreach (cand in candidates) {
    local lineKey = ("lineId" in cand.line) ? cand.line.lineId : cand.line;
    if (!(lineKey in lineTargetCache)) {
      local quote = OpexRenewDemand(cand.line, this._catalog);
      lineTargetCache[lineKey] <- { engine = OpexAirBestEngineForLine(quote, this._catalog), quote = quote };
    }

    local targetEngine = lineTargetCache[lineKey].engine;
    if (targetEngine == null) continue;
    if (cand.engine == targetEngine) continue;

    local airportTile = ("originA" in cand.line) && AIAirport.IsAirportTile(cand.line.originA)
        ? cand.line.originA : cand.line.stationA;
    local hangar = AIAirport.GetHangarOfAirport(airportTile);
    if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) continue;
    local project = OpexEstimAirRenewProject(lineTargetCache[lineKey].quote, cand.veh, targetEngine, this._catalog, hangar, kDec);
    if (project == null || project.deltaP <= 0 || project.score <= 0) continue;
    offers.append({ rank = offers.len(), project = project, cand = cand, backlog = lineTargetCache[lineKey].quote != cand.line });
    if (bestProject != null && project.score <= bestProject.score) continue;
    bestProject = project;
    nOutdated = 1;
    bestLine = cand.line;
    bestVeh = cand.veh;
    bestAge = cand.age;
    bestProfit = cand.profit;
    bestNewEngine = targetEngine;
    curEngine = cand.engine;
  }

  if (DECISION_LOG && AIR_RENEW_FORECAST) OpexDecide("AIR_RENEW_FORECAST", "skipped=" + OPEX_IDLE.noForecast);
  if (bestVeh < 0 || bestLine == null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_candidate air_lines=" + nAirLines + " outdated=" + nOutdated);
    return true;
  }

  local price = AIEngine.GetPrice(bestNewEngine);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local threshold = OpexCityFeederCashReserve(bestNewEngine);
  /* The portfolio is not read for a refusal the purse already decides. */
  local wait = price <= 0 || purse == null || purse < price + threshold ? "idle"
      : (OpexIdleAwaited(this, purse, bestProject.score) ? "project" : null);
  if (wait != null) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=" + wait + " purse=" + (purse == null ? "unread" : purse)
        + " loan=" + loan + " cash=" + cash + " cost=" + price + " threshold=" + threshold + " line=" + bestLine.lineId);
    return true;
  }

  offers.sort(function(a, b) {
    if (a.project.score != b.project.score) return a.project.score > b.project.score ? -1 : 1;
    return a.rank - b.rank;
  });
  foreach (offer in offers) {
    if (offer.cand.line != bestLine) continue;
    if (purse < price + threshold) break;
    if (OpexIdleAwaited(this, purse, offer.project.score)) continue;
    bestVeh = offer.cand.veh;
    bestAge = offer.cand.age;
    bestProfit = offer.cand.profit;
    curEngine = offer.cand.engine;
    OpexEstimVLog("V252", bestLine.lineId, offer.project);

  local airportTile = ("originA" in bestLine) && AIAirport.IsAirportTile(bestLine.originA)
      ? bestLine.originA : bestLine.stationA;
  local hangar = AIAirport.GetHangarOfAirport(airportTile);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) {
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=no_hangar line=" + bestLine.lineId);
    return true;
  }

  if (!MODE_AIR || !OpexModeAllowedByGame("air")) return true;
  local cargo = ("cargo" in bestLine) ? bestLine.cargo : this._catalog.paxCargo;
  /* Le journal de flotte enregistre les profits passes de l'ancien appareil.
   * Il est distinct du delta marginal evalue dans bestProject. */
  local fleetShadowEvent = OPEX_AIR_FLEET_SHADOW_PROBE
      ? OpexAirFleetShadowBefore(this, "renewal", bestLine.lineId, price,
                        null, -1, curEngine, bestNewEngine, null, threshold, bestProfit) : null;
  if (fleetShadowEvent != null) OpexAirFleetShadowReady(fleetShadowEvent);
  local costs = AIAccounting();
  local newPlane = AIVehicle.BuildVehicleWithRefit(hangar, bestNewEngine, cargo);
  if (!AIVehicle.IsValidVehicle(newPlane)) {
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "build_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=build_failed line=" + bestLine.lineId + " engine=" + bestNewEngine);
    return true;
  }

  OpexIdleTrack(this, newPlane);
  local needsOrdinary = (AIR_PICKUP_ARMED.len() > 0 && (bestLine in AIR_PICKUP_ARMED))
      || AIR_PICKUP_RELEASE.len() > 0;
  local ordersOk = needsOrdinary ? OpexAirPickupOrdinaryOrders(newPlane, bestLine)
      : (AIOrder.ShareOrders(newPlane, bestVeh) || AIOrder.CopyOrders(newPlane, bestVeh));
  if (!ordersOk) {
    OpexIdleDiscard(this, newPlane);
    OpexIdleSpent(costs.GetCosts());
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "order_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=order_failed line=" + bestLine.lineId);
    return true;
  }

  if (!AIVehicle.StartStopVehicle(newPlane)) {
    OpexIdleDiscard(this, newPlane);
    OpexIdleSpent(costs.GetCosts());
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "start_failed");
    if (DECISION_LOG) OpexDecide("V252_SKIP", "reason=start_failed line=" + bestLine.lineId);
    return true;
  }

  OpexBeginAirProfit(this, bestLine, bestVeh, newPlane, bestNewEngine, true, false);
  bestLine.vehicles.append(newPlane);
  local paid = costs.GetCosts();
  OpexIdleSpent(paid);
  purse -= paid;
  /* Commands may suspend across a month boundary. Reserve completion too. */
  local completed = AIDate.GetCurrentDate();
  this._lastAirRenewalReviewMonth = AIDate.GetYear(completed) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(completed);
  for (local i = 0; i < bestLine.vehicles.len(); i++) {
    if (bestLine.vehicles[i] == bestVeh) {
      OpexKeepReplaced(this, bestLine, bestLine.airProfit, i);
      break;
    }
  }
  if (("vehicle" in bestLine) && bestLine.vehicle == bestVeh) {
    bestLine.vehicle = newPlane;
  }
  bestLine.refleetEngine = bestNewEngine;
  if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "built", 0, 1);

  /* Retraite et mise a la casse de l'ancien appareil via le mecanisme existant */
  delete this._vehiclesToRetire[newPlane];
  this._vehiclesToRetire.rawset(bestVeh, {
    lineId = bestLine.lineId, mandatory = true, startedDate = date, lastSendDate = date, attempts = 1
  });
  delete bestLine.airProfit;
  AIVehicle.SendVehicleToDepot(bestVeh);
  if (AIVehicle.IsStoppedInDepot(bestVeh)) {
    if (AIVehicle.SellVehicle(bestVeh)) {
      delete this._vehiclesToRetire[bestVeh];
    }
  }

  if (DECISION_LOG) OpexDecide("V252_REPLACE", "line=" + bestLine.lineId + " old_engine=" + curEngine
             + " new_engine=" + bestNewEngine + " old_veh=" + bestVeh + " new_veh=" + newPlane
             + " price=" + price + " age=" + bestAge + " profit=" + bestProfit
             + " loan=" + loan + " purse=" + purse + " backlog=" + offer.backlog);
  }
  return true;
}

function OpexAirUpgradeBuyProfit(owner, line)
{
  local st = AIR_UPGRADE;
  local work = st.work;
  local engine = work.plane.id;
  local pax = owner._catalog.paxCargo;
  local fleet = OpexAirUpgradeFleet(owner, line, pax);
  // Seul le premier ancien et le dernier jumeau servent au remplacement.
  local old = -1;
  local twin = -1;
  foreach (v in fleet.planes) {
    if (AIVehicle.GetEngineType(v) == engine) twin = v;
    else if (old < 0) old = v;
  }
  if (old < 0 || !AIEngine.IsBuildable(engine)) {
    if (twin >= 0) OpexAirUpgradeRefresh(owner, line, fleet.planes, twin, work.plane);
    if (old >= 0) OpexAirUpgradeDrop(owner, "engine");
    st.work = null;
    return;
  }
  local price = AIEngine.GetPrice(engine);
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1) || !OpexAirUpgradePayable(owner, price, engine)) {
    // Same grace period as the works. A permanent fleet limit must not
    // monopolise the only work slot after both airports have reopened.
    if (st.month > work.month + 1) OpexAirUpgradeDrop(owner, "fleet_wait");
    return;
  }
  local side = work.side;
  work.side = 1 - side;
  local costs = AIAccounting();
  local plane = AIVehicle.BuildVehicleWithRefit(
      AIAirport.GetHangarOfAirport(side == 0 ? line.stationA : line.stationB), engine, pax);
  if (!AIVehicle.IsValidVehicle(plane)) {
    OpexAirUpgradeDrop(owner, "plane");
    return;
  }
  OpexIdleTrack(owner, plane);
  local model = AIR_HANGAR_ORDERS && OpexAhoRoute(old) ? old : twin;
  local ok = model >= 0 ? AIOrder.ShareOrders(plane, model) : OpexAirPickupOrdinaryOrders(plane, line);
  if (ok && side == 1) AIOrder.SkipToOrder(plane, 1);
  if (!ok || !AIVehicle.StartStopVehicle(plane)) {
    OpexIdleDiscard(owner, plane);
    OpexIdleSpent(costs.GetCosts());
    OpexAirUpgradeDrop(owner, "orders");
    return;
  }
  OpexIdleSpent(costs.GetCosts());
  local today = AIDate.GetCurrentDate();
  local vehicles = line.vehicles;
  OpexBeginAirProfit(owner, line, old, plane, engine, true, true);
  vehicles.append(plane);
  work.month = OpexAirUpgradeMonth();
  for (local i = 0; i < vehicles.len(); i++) {
    if (vehicles[i] != old) continue;
    OpexKeepReplaced(owner, line, line.airProfit, i);
    break;
  }
  if (("vehicle" in line) && line.vehicle == old) line.vehicle = plane;
  line.refleetEngine <- engine;
  line.lastAirFleetDate <- today;
  delete owner._vehiclesToRetire[plane];
  owner._vehiclesToRetire.rawset(old,
      { lineId = line.lineId, mandatory = true, startedDate = today, lastSendDate = today, attempts = 1 });
  delete line.airProfit;
  OpexAirUnloadBeforeHangar(line, old);
  /* Ordres de vidage refuses : l'envoyer tel quel. Sans effet s'il est deja en route. */
  if (AIOrder.GetOrderCount(old) < AIR_UPGRADE_RETIRE_ORDERS) OpexLineHealthSendToDepot(old);
}
