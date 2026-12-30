// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* effets de bord metier de _reportLines, extraits en fonctions nommees.
 * Corps deplaces a l'identique ; les gardes restent a l'appelant pour que le
 * chemin par defaut n'execute aucun appel supplementaire quand la branche est
 * inactive. Ordre d'appel dans _reportLines inchange. */

/* aerien : echantillon de realisation (ligne a flotte de construction). Mutation de
 * la ligne + accumulation dans les sommes publiees en fin de rapport. */
function OpexAirObserveLineRealization(line, year, vehCount, currentRevenue, airRealizationByArm)
{
  local airLineAgeYears = ("year" in line) ? year - line.year : -1;
  local initialPlaneCount = ("trains0" in line) ? line.trains0 : 0;
  /* Calibrer une NOUVELLE ligne sur des lignes restees a leur flotte de
   * construction. Une ligne deja renforcee porte de la saturation/marge
   * decroissante : la rabattre artificiellement par N0/N sous-estime alors
   * la realisation d'un projet neuf a N0. */
  if (airLineAgeYears >= 2 && initialPlaneCount > 0 && vehCount == initialPlaneCount) {
    local normalizedRevenue = currentRevenue.tofloat() * initialPlaneCount.tofloat() / vehCount.tofloat();
    if (normalizedRevenue < 0.0) normalizedRevenue = 0.0;
    local ratioPm = (normalizedRevenue * 1000.0 / line.rawAirRevenueAnnual.tofloat()).tointeger();
    line.airRevenueRatioPermille <- ratioPm;
    line.airRevenueRatioYear <- year;
    airRealizationByArm[line.airRouteKind][0] += ratioPm;
    airRealizationByArm[line.airRouteKind][1]++;
  }
}

/* aerien : marge observee d'un renfort de flotte (moyenne glissante persistee sur la ligne). */
function OpexAirObserveLineMarginal(line, year, vehCount, profit, currentRevenue)
{
  local addedObserved = vehCount - line.planesBeforeAirGrowth;
  local observedProfit = profit - line.profitBeforeAirGrowth;
  if (("depreciationPerPlane" in line) && line.depreciationPerPlane > 0) {
    observedProfit -= line.depreciationPerPlane * addedObserved;
  }
  local observedRevenue = currentRevenue - line.revenueBeforeAirGrowth;
  /* Publier une marge PAR avion. La croissance aerienne construit normalement un seul renfort
   * a la fois, mais cette normalisation garde le contrat exact apres crash,
   * reconstitution ou ancien savegame portant plusieurs ajouts. */
  if (addedObserved > 1) {
    observedProfit /= addedObserved;
    observedRevenue /= addedObserved;
  }
  local samples = ("airGrowthSampleCount" in line) ? line.airGrowthSampleCount : 0;
  local avgProfit = samples > 0 && ("extraPlaneProfit" in line)
      ? (line.extraPlaneProfit * samples + observedProfit) / (samples + 1)
      : observedProfit;
  local avgRevenue = samples > 0 && ("extraPlaneRevenue" in line)
      ? (line.extraPlaneRevenue * samples + observedRevenue) / (samples + 1)
      : observedRevenue;
  if ("extraPlaneProfit" in line) line.extraPlaneProfit = avgProfit;
  else line.extraPlaneProfit <- avgProfit;
  if ("extraPlaneRevenue" in line) line.extraPlaneRevenue = avgRevenue;
  else line.extraPlaneRevenue <- avgRevenue;
  /* La moyenne sert au scoring, mais ne doit jamais masquer un dernier palier
   * destructeur : un renfort suivant exige aussi une marge recente positive. */
  line.lastExtraPlaneProfit <- observedProfit;
  line.lastExtraPlaneRevenue <- observedRevenue;
  if ("airGrowthSampleCount" in line) line.airGrowthSampleCount = samples + 1;
  else line.airGrowthSampleCount <- samples + 1;
  if (OpexProbeText()) {
    OpexDiagLog("C121_FLEET_MARGINAL line=" + line.lineId + " year=" + year
        + " added=" + addedObserved + " obs_profit=" + observedProfit
        + " obs_revenue=" + observedRevenue + " avg_profit=" + avgProfit
        + " avg_revenue=" + avgRevenue + " samples=" + (samples + 1));
  }
  delete line.profitBeforeAirGrowth;
  delete line.revenueBeforeAirGrowth;
  delete line.planesBeforeAirGrowth;
  delete line.airGrowthReviewYear;
}

/* ratio realise/predit par ligne, cumule sur ses annees pleines (age >= 2 : l'annee de
 * construction est partielle). Par convoi initial, amortissement predit retire du realise
 * (GetProfitLastYear n'amortit rien). Ratio de sommes : une annee aberrante pese son poids.
 * Mutation persistante (cumulativeRealizedProfit/cumulativePredictedProfit) + accumulation dans realizationTotalsByMode. */
function OpexRealizationAccumulateLine(line, year, profit, vehCount, realizationTotalsByMode)
{
  local cMode = ("mode" in line) ? line.mode : "unknown";
  local cAge = ("year" in line) ? (year - line.year) : -1;
  local cPred = ("predicted" in line) ? line.predicted : 0;
  local cN0 = ("trains0" in line) ? line.trains0 : 0;
  local modeOk = (realizationTotalsByMode != null && (cMode in realizationTotalsByMode)) || (cMode == "air");
  if (cAge >= 2 && cPred > 0 && cN0 > 0 && vehCount > 0 && modeOk
      && (!("initialRailWagons" in line) || (RAIL_BUILD_OPTIONS_MASK & 128) == 0
          || line.wagons + (("wagons2" in line) ? line.wagons2 : 0) <= line.initialRailWagons)) {
    local cAmort = ("predAmort" in line) ? line.predAmort : 0;
    local real = profit.tofloat() * cN0 / vehCount - cAmort;
    if (!("cumulativeRealizedProfit" in line)) { line.cumulativeRealizedProfit <- 0.0; line.cumulativePredictedProfit <- 0.0; }
    line.cumulativeRealizedProfit += real;
    line.cumulativePredictedProfit += cPred.tofloat();
  }
  if (("cumulativePredictedProfit" in line) && line.cumulativePredictedProfit > 0 && (cMode in realizationTotalsByMode)) {
    /* tofloat : apres chargement, les cumuls sont des entiers (la sauvegarde arrondit les
     * flottants) et une division entiere fausserait le ratio. */
    realizationTotalsByMode[cMode][0] += line.cumulativeRealizedProfit.tofloat() / line.cumulativePredictedProfit.tofloat();
    realizationTotalsByMode[cMode][1]++;
  }
}

/* publication des facteurs par mode (etat global lu par l'economie). */
function OpexRealizationPublishFactors(realizationTotalsByMode, year)
{
  /* Pseudo-ligne a 1 : k = (somme des ratios + 1) / (n + 1). Sans ligne mure, k = 1 ; la premiere
   * ligne ne pese que la moitie ; l'effet s'efface a mesure que les lignes s'accumulent. */
  foreach (m, acc in realizationTotalsByMode) {
    MODE_REALIZATION_FACTOR[m] = (acc[0] + 1.0) / (acc[1] + 1).tofloat();
    if (PROBE_BOTTLENECK_ENABLED) {
      OpexLogBottleneckProbe("phase=c70_factor year=" + year + " mode=" + m + " lines=" + acc[1]
          + " k=" + MODE_REALIZATION_FACTOR[m]);
    }
  }
}

/* sante annuelle d'une ligne fret (compteur deadStreak lu par _scrapDeadLines).
 * Appelee apres le signe IA, dans la meme branche isFreight qu'avant l'extraction. */
function OpexUpdateFreightLineHealth(line, year, anchor, stationB, profit, runCost, srcAlive, srcProd)
{
  /* La note de gare peut rester figee apres le dernier chargement. Compter les
   * annees consecutives sans recettes (profit + cout de fonctionnement <= 0)
   * seulement si la source souffre ou si la gare a perdu son debouche. */
  local srcSuffering = (!srcAlive) || (srcProd == 0);
  /* l'IndustryID n'est pas le debouche effectif. La gare peut encore
   * accepter via une industrie voisine ou une ville ; interroger son bassin
   * reel seulement en l'absence de recettes. Garder l'hysteresis existante. */
  local dstSuffering = false;
  if (!srcSuffering && (profit + runCost) <= 0) {
    // Road freight records the catalogue origin and the industry on that tile.
    // A distant producer can inherit its number after closure.
    if (("mode" in line) && line.mode == "road" && ("originA" in line)
        && AIIndustry.GetLocation(line.srcIndustry) != line.originA
        && AIIndustry.GetIndustryID(line.originA) != line.srcIndustry) {
      srcSuffering = true;
    } else if (!AIStation.IsValidStation(stationB)) {
      dstSuffering = true;
    } else if (AICargo.IsValidCargo(line.cargo)) {
      local accepting = AICargoList_StationAccepting(stationB);
      dstSuffering = !accepting.HasItem(line.cargo);
    }
  }
  local collapsed = (srcSuffering || dstSuffering) && (profit + runCost) <= 0;
  line.deadStreak = collapsed ? line.deadStreak + 1 : 0;
  if (line.deadStreak > 0) {
    OpexSign(anchor, "DL|" + year + "|" + line.lineId + "|" + line.deadStreak);
  }
}

/* sante annuelle d'une ligne air (G10). */
function OpexUpdateAirLineHealth(line, year, anchor, profit)
{
  if (line.vehCount > 0) OpexAirObserveCrashEarnings(this, line, profit, line.lastRevenue, line.vehCount);
  /* une ligne air n'a pas de signal industrie. Son bilan annuel est donc la mesure
   * directe de sa viabilite. Deux pertes consecutives, comme le seuil fret, evitent de
   * vendre un appareil sur une seule annee de mise en route ou de fluctuation du trafic. */
  local priorStreak = ("deadStreak" in line) ? line.deadStreak : 0;
  local nextStreak = profit < 0 ? priorStreak + 1 : 0;
  if ("deadStreak" in line) line.deadStreak = nextStreak;
  else line.deadStreak <- nextStreak;
  if (!("scrapping" in line)) line.scrapping <- false;
  if (!("scrapVehicles" in line)) line.scrapVehicles <- [];
  if (nextStreak > 0) OpexSign(anchor, "DL|" + year + "|" + line.lineId + "|" + nextStreak);
}

/* Legacy loaded town-growth lines retain their default health/rejection policy. */
function OpexTownGrowthRejectKey(townId)
{
  return "town_growth|" + townId;
}

function OpexAI::_markTownGrowthRejected(townId)
{
  local key = OpexTownGrowthRejectKey(townId);
  local count = (key in this._abandonCounts) ? (this._abandonCounts[key] + 1) : 1;
  this._abandonCounts[key] <- count;
  this._abandonedPairs[key] <- { date = AIDate.GetCurrentDate(), count = count };
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
}

/* sante annuelle d'une ligne de croissance urbaine ; peut rejeter la ville.
 * Fonction libre recevant l'instance : main.nut (non modifie ici) declare les methodes
 * de OpexAI dans le corps de classe. */
function OpexUpdateTownGrowthLineHealth(ai, line, year, anchor, profit)
{
  /* une ligne de croissance urbaine n'a pas d'autre justification que son bilan. Comme
   * l'air (G10), deux annees deficitaires consecutives la ferment via _scrapDeadLines ; seules
   * comptent les annees pleines (ligne construite avant le 1er janvier de l'annee rapportee). */
  local fullYear = ("year" in line) && line.year <= year - 2;
  local priorStreak = ("deadStreak" in line) ? line.deadStreak : 0;
  local nextStreak = (fullYear && profit < 0) ? priorStreak + 1 : 0;
  if ("deadStreak" in line) line.deadStreak = nextStreak;
  else line.deadStreak <- nextStreak;
  if (!("scrapping" in line)) line.scrapping <- false;
  if (!("scrapVehicles" in line)) line.scrapVehicles <- [];
  if (nextStreak > 0) OpexSign(anchor, "DL|" + year + "|" + line.lineId + "|" + nextStreak);
  if (nextStreak >= DEAD_STREAK_THRESHOLD && !line.scrapping && ("srcTown" in line)) {
    ai._markTownGrowthRejected(line.srcTown);
    if (DECISION_LOG) {
      OpexDecide("TOWN_GROWTH", "action=close town=" + line.srcTown + " line=" + line.lineId
                 + " profit=" + profit + " streak=" + nextStreak);
    }
  }
}

/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
/* Le releve qui permet de calibrer l'etage 1 : pour chaque ligne, la note de gare REELLE (on
 * suppose STATION_RATING_PCT = 75) et le profit REEL des vehicules (on a predit profitAnnual).
 * Ces valeurs permettent de comparer pour chaque ligne la prevision au resultat. */
function OpexAI::_reportLines(year)
{
  this._opcodeScrapIdle = null;
  return this._opcodeReportLines(year);
}

function OpexAI::_opcodeReportLines(year)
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
  local lines = this._lines;
  local lineCount = lines.len();
  local freightSampleLimit = 3; // Format historique VS/VL, par ligne et par an.
  for (local i = 0; i < lineCount; i++) {
    local line = lines[i];
    local stationA = AIStation.GetStationID(line.stationA);
    local stationB = AIStation.GetStationID(line.stationB);
    local vehicleType = OpexLineVehicleType(line);
    if (!AIStation.IsValidStation(stationA)) {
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
     * La liste figee a la construction est l'attribution correcte ; le helper ne consulte la gare
     * que pour les etats sauvegardes anterieurs a ce correctif. */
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
    /* Rendement de vitesse (taches S4.3). Instantane annuel des convois EN MARCHE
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
        /* une ligne brute par ligne mure, pour les medianes hors partie (M1-M4). */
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
      OpexDecide("LINE_REVENUE", "line=" + line.lineId + " mode=" + lMode + " kind=" + lKind + " cargo=" + cLabel + " year=" + year + " age=" + lAge + " pred_rev=" + predRevenue + " real_rev=" + realRevenue + " pred_prof=" + predProfit + " real_prof=" + profit + " pred_run=" + predRunning + " real_run=" + runCost + " vehs=" + vehCount + " low_ratio=" + isLow + " op_ratio=" + opRatio + " purpose=" + lPurpose + extra);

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
    } else if (("purpose" in line) && line.purpose == "town_growth") {
      OpexUpdateTownGrowthLineHealth(this, line, year, anchor, profit);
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
      OpexLogBottleneckProbe("phase=c3_pending pass=" + item.passId + " passes_waited=" + item.passesWaited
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
        + " differ_c69=" + OPEX_AIR_DISCOUNT_DIFFER_COUNT);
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
   * publie aussi ses bilans annuels (PUB-25, 04/12). */
  /* la telemetrie du bras causal doit rester disponible sans
   * la sonde du portefeuille, sinon activer la sonde changerait le protocole mesure. */
  {
    local reportedBypassYear = year - 1;
    if (reportedBypassYear >= OPEX_START_YEAR && CHAIN_BUILD_BYPASS_YEAR == reportedBypassYear) {
      OpexChainBypassFlushYear(reportedBypassYear);
    }
  }
}
/* Remediation ligne morte (2026-08-28) : une fois deadStreak >= DEAD_STREAK_THRESHOLD confirme
 * par _reportLines, on arrete l'hemorragie de cout de fonctionnement en vendant les convois --
 * mais AIVehicle.SellVehicle exige un convoi a l'arret DANS un depot (verifie sur la doc API
 * ai-api/classAIVehicle.html le 2026-08-28 : precondition "the vehicle must be stopped in the
 * depot", exception ERR_VEHICLE_NOT_IN_DEPOT sinon). La vente se fait en plusieurs passages
 * de _dispatchScrap, appele a chaque cycle : quand le seuil est franchi on
 * envoie chaque convoi au depot (SendVehicleToDepot) et on fige la liste de leurs IDs sur la
 * ligne (scrapVehicles), depuis la liste vehicles posee par cette ligne -- PAS une interrogation
 * par gare qui prendrait les convois du voisin sur un StationID partage. Aux passages suivants, on
 * verifie IsStoppedInDepot() sur cette liste figee
 * et on vend (SellVehicle) ce qui est arrive ; quand elle est vide, la ligne est retiree de
 * _lines -- ce qui l'arrete d'etre rapportee chaque annee ET libere stationA/stationB/originA/
 * originB du filet _tooClose, pour qu'une ligne neuve et proche ne soit plus bloquee par un
 * cadavre. Les gares et voies physiques ne sont PAS demolies : une fois hors de _lines elles ne
 * bloquent plus rien (le seul frein etait la presence dans _lines), et demolir ajoute un risque
 * (note d'autorite locale, infrastructure partagee) pour un gain nul ici. */

function OpexAI::_triggerScrapLine(line, criterion)
{
  this._opcodeScrapIdle = null;
  return this._opcodeTriggerScrap(line, criterion);
}

function OpexAI::_opcodeTriggerScrap(line, criterion)
{
  if (("scrapping" in line) && line.scrapping) return;
  line.scrapping = true;
  line.deadStreak = DEAD_STREAK_THRESHOLD;
  local anchor = AIMap.GetTileIndex(1, 1);
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  /* chaque NOUVEAU cycle de rebut repart de son annee propre. Cela ecrase aussi un champ
   * stale provenant d'une ancienne sauvegarde/reprise avant le correctif. */
  if ("scrapStartYear" in line) line.scrapStartYear = year;
  else line.scrapStartYear <- year;
  local ids = [];
  local vehicleType = OpexLineVehicleType(line);
  /* Les lignes air gardent leurs IDs de flotte. Meme si l'aeroport A est invalide, les avions
   * doivent rejoindre un hangar et etre vendus ; une liste par gare serait alors vide et
   * retirerait seulement la ligne logique en laissant les couts d'exploitation actifs. */
  local stationA = AIStation.GetStationID(line.stationA);
  local vehicles = ("vehicles" in line) ? line.vehicles
      : (AIStation.IsValidStation(stationA) ? OpexLineVehicleIds(line, stationA) : []);
  local unload = vehicleType == AIVehicle.VT_AIR;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    if (AIVehicle.GetVehicleType(v) != vehicleType) continue;
    if (unload) { ids.append(v); continue; }
    /* RAIL-LINE-HEALTH : ne pas annuler un ordre d'arret au depot deja actif. */
    /* rail_double_link bit 1 : ligne convertie, envoi garde (refus retente par scrap_resend). */
    if (vehicleType == AIVehicle.VT_RAIL) OpexLineHealthSendToDepot(v, line, "scrap_line");
    else AIVehicle.SendVehicleToDepot(v);
    ids.append(v);
  }
  /* air_mail_planes : les avions postaux de la ligne partent aussi au hangar pour y etre
   * vendus ; l'envoi ne bascule pas un arret au depot deja ordonne (vente en cours). */
  if (("mailPlanes" in line) && line.mailPlanes != null) {
    foreach (v in line.mailPlanes) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      if (!unload) OpexLineHealthSendToDepot(v);
      ids.append(v);
    }
  }
  OpexAirPickupDropProjection(this, line);
  line.scrapVehicles = ids;
  if (unload) {
    line.airScrapUnload <- true;
    foreach (v in ids) OpexAirUnloadBeforeHangar(line, v);
  }
  if (DECISION_LOG) {
    local m = ("mode" in line) ? line.mode : "unknown";
    OpexDecide("SCRAP_LINE", "action=start line=" + line.lineId + " mode=" + m
               + " dead_streak=" + line.deadStreak + " threshold=" + DEAD_STREAK_THRESHOLD
               + " vehicles=" + ids.len() + " criterion=" + criterion
               + " start_year=" + line.scrapStartYear);
  }
  OpexSign(anchor, "DL|" + year + "|" + line.lineId + "|2");
  if (("mailChildLineId" in line) && line.mailChildLineId >= 0) {
    local child = this._findLineById(line.mailChildLineId);
    line.mailChildLineId = -1;
    if (child != null) OpexBusDistrictScrapMailChild(this, child, "PARENT_SCRAPPED");
  }
}
function OpexAI::_scrapDeadLines(year)
{
  /* Unknown, idle or active. New lines start healthy. Recovery tickets
   * marked scrapping but without deadStreak are skipped by both originals.
   * An active sale keeps every pass until the lines are removed. */
  if (this._opcodeScrapIdle == null) {
    local idle = true;
    foreach (line in this._lines) {
      if (("deadStreak" in line) && (line.scrapping || line.deadStreak >= DEAD_STREAK_THRESHOLD)) {
        idle = false;
        break;
      }
    }
    this._opcodeScrapIdle = idle;
  }
  if (this._opcodeScrapIdle) return;
  local count = this._lines.len();
  this._opcodeScrapLines(year);
  if (count != this._lines.len()) this._opcodeScrapIdle = null;
}

function OpexAI::_opcodeScrapLines(year)
{
  local anchor = AIMap.GetTileIndex(1, 1);
  local toRemove = [];

  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    if (!("deadStreak" in line)) continue;

    if (!line.scrapping && line.deadStreak >= DEAD_STREAK_THRESHOLD) {
      this._triggerScrapLine(line, "dead_streak");
    }

    if (line.scrapping) {
      local remaining = [];
      foreach (v in line.scrapVehicles) {
        if (!AIVehicle.IsValidVehicle(v)) continue;  // deja vendu ou detruit
        if ("_identityForeign" in this && this._identityForeign(line, v)) continue;
        if (("mode" in line) && line.mode == "air"
            && (!AIVehicle.IsStoppedInDepot(v) || (!OpexAirHoldsEmpty(v)
                && !("airSwapFailed" in line && AIOrder.GetOrderCount(v) < AIR_SCRAP_ROUTE_ORDERS)))) {
          OpexAirUnloadBeforeHangar(line, v);
          remaining.append(v);
          continue;
        }
        if (AIVehicle.IsStoppedInDepot(v) && AIVehicle.SellVehicle(v)) {
          if (this._unprofitableStreaks != null && (v in this._unprofitableStreaks)) {
            delete this._unprofitableStreaks[v];
          }
          if (DECISION_LOG) {
            OpexDecide("SCRAP_LINE", "action=sell_vehicle line=" + line.lineId + " vehicle=" + v);
          }
        } else {
          remaining.append(v);
        }
      }
      if (remaining.len() > 0 && remaining.len() < line.scrapVehicles.len()) {
        // Other lines can buy a released number while this one waits for
        // the last vehicle. Keep event lookup and the saved fleet in sync.
        OpexAirPickupDropProjection(this, line);
        local pending = {};
        foreach (v in remaining) pending.rawset(v, true);
        foreach (field in ["vehicles", "mailPlanes"]) {
          if (!(field in line) || typeof line[field] != "array") continue;
          local fleet = line[field];
          for (local j = fleet.len() - 1; j >= 0; j--)
            if (!(fleet[j] in pending)) fleet.remove(j);
        }
        if ("vehicle" in line && !(line.vehicle in pending))
          line.vehicle = ("vehicles" in line && typeof line.vehicles == "array"
              && line.vehicles.len() > 0) ? line.vehicles[0] : -1;
      }
      line.scrapVehicles = remaining;
      /* RAIL-LINE-HEALTH : a chaque passage, renvoyer au depot les trains qui n'y vont pas
       * et n'y sont pas arretes ; et ne jamais retirer la ligne tant qu'un train vit encore
       * (remaining ne garde que des vehicules valides). */
      local completeScrap = OpexLineVehicleType(line) == AIVehicle.VT_RAIL;
      if (completeScrap) {
        foreach (v in remaining) {
          if (OpexLineHealthSendToDepot(v, line, "scrap_resend") && DECISION_LOG) {
            OpexDecide("LINE_HEALTH", "event=scrap_resend line=" + line.lineId + " vehicle=" + v);
          }
        }
      }
      /* Sortie de secours du ferraillage. Sans elle, la SEULE sortie etait `remaining.len() == 0` :
       * un vehicule qui ne peut plus atteindre un depot -- depot detruit, route coupee, convoi
       * bloque -- figeait la ligne DEFINITIVEMENT. Elle restait alors dans _lines, re-scannee
       * chaque annee, payant son cout d'exploitation, et ses deux extremites continuaient de
       * bloquer _tooClose pour de nouveaux candidats : exactement l'interblocage que le retrait
       * est cense empecher.
       *
       * On borne donc la phase en ANNEES. Les vehicules encore vivants sont abandonnes en l'etat
       * plutot que de garder la ligne en vie : ils continueront a rouler, mais la ligne libere ses
       * origines et cesse d'etre re-scannee. Panneau DL|...|4 pour distinguer cette sortie de la
       * sortie propre DL|...|3. */
      if (!("scrapStartYear" in line)) line.scrapStartYear <- year;
      local stuck = (year - line.scrapStartYear) >= SCRAP_TIMEOUT_YEARS;
      if (stuck && "airSwapFailed" in line) stuck = false;
      if (completeScrap && remaining.len() > 0 && stuck) {
        /* Le rail neutralise la sortie de secours : une trace par an et par ligne retenue. */
        stuck = false;
        if (DECISION_LOG && (!("lhHeldYear" in line) || line.lhHeldYear != year)) {
          line.rawset("lhHeldYear", year);
          OpexDecide("LINE_HEALTH", "event=scrap_held line=" + line.lineId
              + " remaining=" + remaining.len() + " elapsed=" + (year - line.scrapStartYear));
        }
      }
      if (stuck && ("mode" in line) && line.mode == "air"
          && !OpexAirReleaseScrapOrders(remaining)) stuck = false;
      if (remaining.len() == 0 || stuck) {
        if (this._unprofitableStreaks != null) {
          foreach (v in line.scrapVehicles) {
            if (v in this._unprofitableStreaks) delete this._unprofitableStreaks[v];
          }
        }
        toRemove.append(i);  // i = position physique dans _lines, pour le retrait -- pas le sign
        if (DECISION_LOG) {
          local crit = (remaining.len() == 0) ? "all_sold" : "timeout";
          local elapsed = ("scrapStartYear" in line) ? year - line.scrapStartYear : -1;
          OpexDecide("SCRAP_LINE", "action=removed line=" + line.lineId + " criterion=" + crit
                     + " remaining=" + remaining.len()
                     + " start_year=" + (("scrapStartYear" in line) ? line.scrapStartYear : -1)
                     + " elapsed=" + elapsed);
        }
        OpexSign(anchor, "DL|" + year + "|" + line.lineId + "|" + (remaining.len() == 0 ? "3" : "4"));
      }
    }
  }

  /* Retrait du plus grand indice au plus petit pour ne jamais invalider un indice pas encore
   * traite dans toRemove. */
  for (local k = toRemove.len() - 1; k >= 0; k--) {
    if (AIR_PICKUP_ARMED.len() > 0 && (this._lines[toRemove[k]] in AIR_PICKUP_ARMED))
      OpexAirPickupQueueRelease(this._lines[toRemove[k]]);
    if ("_prepareSaveRemoval" in this) this._prepareSaveRemoval(toRemove[k]);
    this._lines.remove(toRemove[k]);
  }
  if (toRemove.len() > 0 && LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
  if (toRemove.len() > 0) OpexAirInvalidateSiteValidity();
  if (toRemove.len() > 0) this._bumpLayerRevision("lines", false);
}
/* Vente autonome des retraites unitaires. Contrairement a la mise au rebut
 * d'une ligne, la ligne reste exploitee : cette file ne touche ni scrapping ni
 * ses gares. */
function OpexAI::_scrapRetiredVehicles(year)
{
  if (this._vehiclesToRetire == null) return;
  const RETIRE_DAYS_PER_YEAR = 365;
  const RETIRE_RETRY_DAYS = 90; // delai historique entre deux envois
  local now = AIDate.GetCurrentDate();
  local removeTickets = [];
  local clearStreaks = [];
  local upgradeTickets = [];
  foreach (vehicle, savedTicket in this._vehiclesToRetire) {
    /* Compatibilite : les premieres sauvegardes portent simplement lineId (int).
     * Les tickets recents ajoutent le calendrier de relance sans invalider ces etats. */
    local ticket = null;
    if (typeof savedTicket == "table") ticket = savedTicket;
    else {
      ticket = { lineId = savedTicket, startedDate = now, lastSendDate = now, attempts = 0 };
      upgradeTickets.append({ vehicle = vehicle, ticket = ticket });
    }
    local lineId = ("lineId" in ticket) ? ticket.lineId : -1;
    if (!AIVehicle.IsValidVehicle(vehicle)) {
      removeTickets.append(vehicle);
      clearStreaks.append(vehicle);
      continue;
    }
    if ("_identityForeign" in this && lineId >= 0) {
      local source = this._findLineById(lineId);
      if (source != null && this._identityForeign(source, vehicle)) {
        removeTickets.append(vehicle);
        clearStreaks.append(vehicle);
        continue;
      }
    }
    local started = ("startedDate" in ticket) ? ticket.startedDate : now;
    local expired = now - started >= SCRAP_TIMEOUT_YEARS * RETIRE_DAYS_PER_YEAR && !("mandatory" in ticket);
    if (AIVehicle.IsStoppedInDepot(vehicle)) {
      if (AIVehicle.SellVehicle(vehicle)) {
        removeTickets.append(vehicle);
        clearStreaks.append(vehicle);
        if (PROBE_UNPROFITABLE_LOG || DECISION_LOG) {
          OpexDecide("UNPROFITABLE_RETIRE", "action=sell vehicle=" + vehicle + " line=" + lineId);
        }
        continue;
      }
      /* Si la vente echoue durablement meme au depot, laisser tomber dans le
       * chemin timeout ci-dessous plutot que garder un ticket a vie. */
      if (!expired) continue;
    }

    if (expired) {
      /* Ne jamais laisser une retraite impossible rendre l'inventaire permanent
       * mensonger. On annule le retrait, remet le vehicule dans l'inventaire de
       * la ligne et le redemarre s'il attend finalement au depot. */
      local line = this._findLineById(lineId);
      if (line != null) {
        if (("mode" in line) && line.mode != "road") {
          if (!("vehicles" in line)) line.vehicles <- [];
          else if (line.vehicles == null) line.vehicles = [];
          local known = false;
          foreach (existing in line.vehicles) {
            if (existing == vehicle) { known = true; break; }
          }
          if (!known) line.vehicles.append(vehicle);
          if (!("vehicle" in line) || !AIVehicle.IsValidVehicle(line.vehicle)) {
            if ("vehicle" in line) line.vehicle = vehicle;
            else line.vehicle <- vehicle;
          }
          local restored = line.vehicles.len();
          if ("vehCount" in line) line.vehCount = restored;
          else line.vehCount <- restored;
          if ("trains" in line) line.trains = restored;
          else line.trains <- restored;
        } else {
          /* Une ligne route est inventoriee par ses ordres : un rapport annuel a
           * pu deja recompter le camion pendant l'attente. Ne pas l'incrementer
           * aveuglement; relever seulement la cible retiree. */
          if ("predTrains" in line) {
            line.predTrains++;
            if ("vehCount" in line && line.vehCount < line.predTrains) line.vehCount++;
            if ("trains" in line && line.trains < line.predTrains) line.trains++;
          }
        }
        OpexSaveProjectionDrop(this, line);
      }
      if (AIVehicle.IsStoppedInDepot(vehicle)) AIVehicle.StartStopVehicle(vehicle);
      removeTickets.append(vehicle);
      clearStreaks.append(vehicle);
      if (PROBE_UNPROFITABLE_LOG || DECISION_LOG) {
        OpexDecide("UNPROFITABLE_RETIRE", "action=cancel_timeout vehicle=" + vehicle + " line=" + lineId);
      }
      continue;
    }

    local lastSend = ("lastSendDate" in ticket) ? ticket.lastSendDate : -1;
    if (lastSend < 0 || now - lastSend >= RETIRE_RETRY_DAYS) {
      /* SendVehicleToDepot annule un ordre d'arret au depot deja actif.
       * Lire ORDER_CURRENT directement : l'envoi manuel est hors liste.
       * Un simple entretien peut en revanche etre converti en arret. */
      if (AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT)) {
        local flags = AIOrder.GetOrderFlags(vehicle, AIOrder.ORDER_CURRENT);
        if (flags == AIOrder.OF_INVALID || (flags & AIOrder.OF_STOP_IN_DEPOT) != 0) continue;
      }
      if (AIVehicle.SendVehicleToDepot(vehicle)) {
        ticket.rawset("lastSendDate", now);
        ticket.rawset("attempts", ("attempts" in ticket) ? ticket.attempts + 1 : 1);
      }
    }
  }
  foreach (vehicle in removeTickets) {
    if (vehicle in this._vehiclesToRetire) delete this._vehiclesToRetire[vehicle];
  }
  foreach (upgrade in upgradeTickets) {
    if (upgrade.vehicle in this._vehiclesToRetire) {
      this._vehiclesToRetire.rawset(upgrade.vehicle, upgrade.ticket);
    }
  }
  if (this._unprofitableStreaks != null) {
    foreach (vehicle in clearStreaks) {
      if (vehicle in this._unprofitableStreaks) delete this._unprofitableStreaks[vehicle];
    }
  }
}
/* Les VehicleID sont reutilisables. Ne jamais laisser un streak attache a un ID
 * mort survivre jusqu'a ce qu'un vehicule sans rapport recupere son numero. */
function OpexAI::_purgeUnprofitableStreaks()
{
  if (this._unprofitableStreaks == null) return;
  local stale = [];
  foreach (vehicle, ignored in this._unprofitableStreaks) {
    if (!AIVehicle.IsValidVehicle(vehicle)) stale.append(vehicle);
  }
  foreach (vehicle in stale) {
    if (vehicle in this._unprofitableStreaks) delete this._unprofitableStreaks[vehicle];
  }
}
function OpexAI::_reportYear(year, ranked)
{
  /* Les tableaux annuels ne pilotent aucune decision. Conserver cependant
   * la sonde de capital et des creneaux meme lorsque les panneaux sont desactives. */
  if (!DEBUG_SIGNS && !PROBE_BOTTLENECK_ENABLED) return;
  if (!DEBUG_SIGNS) return this._reportAirPoolCandidates(year);
  local anchor = AIMap.GetTileIndex(1, 1);
  local detail = !OpexBenchSignsOnly();
  local stats = ranked.stats;

  OpexSign(anchor, "OX|" + year + "|" + this._catalog.towns.len()
                           + "|" + this._catalog.industries.len() + "|" + ranked.all);
  /* Croissance de ville (taches S4.5). Ville desservie = GetClosestTown d'une de
   * nos gares (rail/route/air/eau). "TV|89|12|9999|30|999" = 22 caracteres. */
  local servedTowns = {};
  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    local ends = [line.stationA];
    if (("stationB" in line) && line.stationB != null) ends.append(line.stationB);
    foreach (tile in ends) {
      if (tile == null || !AIMap.IsValidTile(tile)) continue;
      local town = AITile.GetClosestTown(tile);
      if (town >= 0) servedTowns.rawset(town, true);
    }
  }
  local servedPops = [];
  local freePops = [];
  foreach (town in this._catalog.towns) {
    if (town.id in servedTowns) servedPops.append(town.pop);
    else freePops.append(town.pop);
  }
  OpexSign(anchor, "TV|" + (year % 100) + "|" + servedPops.len() + "|"
                           + OpexMedianInt(servedPops) + "|" + freePops.len() + "|"
                           + OpexMedianInt(freePops));
  local budget = this._budget;
  if (detail) OpexSign(anchor, "OC|" + year + "|" + budget.get("cat_towns")
                           + "|" + budget.get("cat_industries")
                           + "|" + budget.get("cat_rail"));
  OpexSign(anchor, "OP|" + year + "|" + budget.get("cand_pax")
                           + "|" + budget.get("cand_freight"));
  OpexSign(anchor, "OS|" + year + "|" + budget.get("cand_rank")
                           + "|" + budget.utilisationPerMille(this._startTick));

  /* Le poste qui domine tout le reste : la recherche de chemin et la construction. */
  local buildOps = budget.get("build_plans") + budget.get("build_search")
                 + budget.get("build_stations") + budget.get("build_track")
                 + budget.get("build_trains") + budget.get("build_water_plans")
                 + budget.get("build_docks") + budget.get("build_water_depot")
                 + budget.get("build_ships");
  OpexSign(anchor, "OW|" + year + "|" + buildOps + "|" + this._lines.len());

  if (DEBUG_SIGNS) {
    if (!OpexSignAllowed("budget")) {
      OpexClearBudgetSigns(_budgetSignIds);
    } else if (detail) {
      local totalAvail = (AIController.GetTick() - this._startTick) * OPS_PER_TICK;
      local totalUsed = budget.total();
      local totalUnused = totalAvail - totalUsed;
      if (totalUnused < 0) totalUnused = 0;
      local pctUsed = (totalAvail > 0) ? ((totalUsed * 1000) / totalAvail) : 0;
      local pctUnused = 1000 - pctUsed;
      local btText = "BT|" + (totalUsed / 1000000) + "M|" + (totalUnused / 1000000) + "M|" + pctUsed + "|" + pctUnused;
      if ("tot" in _budgetSignIds && AISign.IsValidSign(_budgetSignIds["tot"])) {
        AISign.SetName(_budgetSignIds["tot"], btText);
      } else {
        _budgetSignIds["tot"] <- AISign.BuildSign(AIMap.GetTileIndex(20, 1), btText);
      }

      local catY = 2;
      foreach (cat, spent in this._budget.totals) {
        local catPct = (totalUsed > 0) ? ((spent * 1000) / totalUsed) : 0;
        local availPct = (totalAvail > 0) ? ((spent * 1000) / totalAvail) : 0;
        local bcText = "BC|" + cat + "|" + (spent / 1000) + "k|" + catPct + "|" + availPct;
        if (bcText.len() > 31) bcText = bcText.slice(0, 31);
        if (cat in _budgetSignIds && AISign.IsValidSign(_budgetSignIds[cat])) {
          AISign.SetName(_budgetSignIds[cat], bcText);
        } else {
          _budgetSignIds[cat] <- AISign.BuildSign(AIMap.GetTileIndex(20, catY), bcText);
        }
        catY++;
      }
    }
  }

  /* Ces quatre panneaux mesurent les rejets AVANT TOP_K : sans eux, ranked.all ne dit pas si le
   * vivier est epuise par les origines, les bornes de distance ou le plancher de rendement. */
  OpexSign(anchor, "CG|" + year + "|" + stats.townsServed + "|" + stats.townsUnserved + "|"
                           + stats.industriesServed + "|" + stats.industriesUnserved);
  OpexSign(anchor, "CR|" + year + "|" + stats.pairsTotal + "|" + stats.pairsOriginServed
                           + "|" + stats.noMonthly);
  OpexSign(anchor, "CD|" + year + "|" + stats.distanceShort + "|" + stats.distanceLong);
  OpexSign(anchor, "CE|" + year + "|" + stats.economicsUnavailable + "|"
                           + stats.profitNonPositive + "|" + stats.ratioTooLow);
  OpexSign(anchor, "CK|" + year + "|" + stats.accepted + "|" + stats.topKOmitted);

  if (detail) {
    local best = ranked.best.len() > 0 ? ranked.best[0] : null;
    if (best != null) {
      OpexSign(anchor, "OB|" + year + "|" + best.distance
                               + "|" + best.monthly + "|" + best.ratio);
      OpexSign(anchor, "OE|" + year + "|" + best.trains
                               + "|" + best.profitAnnual + "|" + best.capital);
    }
    OpexSign(anchor, "OD|" + year + "|" + ranked.bands[0] + "|" + ranked.bands[1]
                             + "|" + ranked.bands[2] + "|" + ranked.bands[3]);
    if (this._catalog.loco != null) {
      OpexSign(anchor, "OL|" + year + "|" + this._catalog.loco.speed
                               + "|" + this._catalog.costTrackPerTile
                               + "|" + this._catalog.costStation);
    }
  }

  if (PROBE_BOTTLENECK_ENABLED) {
    this._reportAirPoolCandidates(year);
  }
}

/* deduction des extremites (villes et industries) d'un projet ou candidat. */
function OpexAirSlotProjectTowns(p)
{
  local townA = -1;
  local townB = -1;
  local indA = -1;
  local indB = -1;

  if (p == null) return { townA = -1, townB = -1, indA = -1, indB = -1 };

  local mode = ("mode" in p) ? p.mode : "unknown";
  local cand = ("payload" in p && p.payload != null) ? p.payload : p;

  if (mode == "air") {
    local plan = cand;
    if (typeof plan == "table") {
      if (("siteA" in plan) && plan.siteA != null && typeof plan.siteA == "table") {
        if (("town" in plan.siteA) && plan.siteA.town != null) {
          if (typeof plan.siteA.town == "table" && ("id" in plan.siteA.town)) {
            townA = plan.siteA.town.id;
          } else if (typeof plan.siteA.town == "integer") {
            townA = plan.siteA.town;
          }
        }
        if (townA < 0 && ("anchor" in plan.siteA) && AIMap.IsValidTile(plan.siteA.anchor)) {
          townA = AITile.GetClosestTown(plan.siteA.anchor);
        }
      }
      if (("siteB" in plan) && plan.siteB != null && typeof plan.siteB == "table") {
        if (("town" in plan.siteB) && plan.siteB.town != null) {
          if (typeof plan.siteB.town == "table" && ("id" in plan.siteB.town)) {
            townB = plan.siteB.town.id;
          } else if (typeof plan.siteB.town == "integer") {
            townB = plan.siteB.town;
          }
        }
        if (townB < 0 && ("anchor" in plan.siteB) && AIMap.IsValidTile(plan.siteB.anchor)) {
          townB = AITile.GetClosestTown(plan.siteB.anchor);
        }
      }
    }
    if (townA < 0 && ("src" in p) && AIMap.IsValidTile(p.src)) townA = AITile.GetClosestTown(p.src);
    if (townB < 0 && ("dst" in p) && AIMap.IsValidTile(p.dst)) townB = AITile.GetClosestTown(p.dst);
  } else if (mode == "fleet") {
    if (typeof cand == "table" && ("line" in cand) && cand.line != null && typeof cand.line == "table") {
      local l = cand.line;
      if (("stationA" in l) && AIMap.IsValidTile(l.stationA)) townA = AITile.GetClosestTown(l.stationA);
      if (("stationB" in l) && AIMap.IsValidTile(l.stationB)) townB = AITile.GetClosestTown(l.stationB);
    }
  } else {
    if (typeof cand == "table") {
      if (("srcTown" in cand) && cand.srcTown >= 0) townA = cand.srcTown;
      if (("dstTown" in cand) && cand.dstTown >= 0) townB = cand.dstTown;
      if (("srcIndustry" in cand) && cand.srcIndustry >= 0) indA = cand.srcIndustry;
      if (("dstIndustry" in cand) && cand.dstIndustry >= 0) indB = cand.dstIndustry;
    }
    if (townA < 0 && ("srcTown" in p) && p.srcTown >= 0) townA = p.srcTown;
    if (townB < 0 && ("dstTown" in p) && p.dstTown >= 0) townB = p.dstTown;
    if (indA < 0 && ("srcIndustry" in p) && p.srcIndustry >= 0) indA = p.srcIndustry;
    if (indB < 0 && ("dstIndustry" in p) && p.dstIndustry >= 0) indB = p.dstIndustry;

    local isFreight = (("kind" in p) && p.kind == "freight") || (typeof cand == "table" && ("kind" in cand) && cand.kind == "freight");
    if (isFreight) {
      if (indA < 0) {
        local sTile = (typeof cand == "table" && ("src" in cand)) ? cand.src : (("src" in p) ? p.src : -1);
        if (AIMap.IsValidTile(sTile)) {
          local id = AIIndustry.GetIndustryID(sTile);
          if (AIIndustry.IsValidIndustry(id)) indA = id;
        }
      }
      if (indB < 0) {
        local dTile = (typeof cand == "table" && ("dst" in cand)) ? cand.dst : (("dst" in p) ? p.dst : -1);
        if (AIMap.IsValidTile(dTile)) {
          local id = AIIndustry.GetIndustryID(dTile);
          if (AIIndustry.IsValidIndustry(id)) indB = id;
        }
      }
    }

    /* Ville la plus proche meme pour le fret : les lignes relevees dans la sauvegarde sont
     * identifiees par la ville de leurs gares, l'appariement se fait donc par paire de villes. */
    if (townA < 0) {
      local sTile = (typeof cand == "table" && ("src" in cand)) ? cand.src : (("src" in p) ? p.src : -1);
      if (AIMap.IsValidTile(sTile)) townA = AITile.GetClosestTown(sTile);
    }
    if (townB < 0) {
      local dTile = (typeof cand == "table" && ("dst" in cand)) ? cand.dst : (("dst" in p) ? p.dst : -1);
      if (AIMap.IsValidTile(dTile)) townB = AITile.GetClosestTown(dTile);
    }
  }

  if (townA >= 0 && !AITown.IsValidTown(townA)) townA = -1;
  if (townB >= 0 && !AITown.IsValidTown(townB)) townB = -1;
  if (indA >= 0 && !AIIndustry.IsValidIndustry(indA)) indA = -1;
  if (indB >= 0 && !AIIndustry.IsValidIndustry(indB)) indB = -1;

  return { townA = townA, townB = townB, indA = indA, indB = indB };
}

/* publication annuelle passive du vivier de candidats OpexAI */
function OpexAI::_reportAirPoolCandidates(year)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  if (this._projects == null) return;

  local bestRank = {};
  if (("best" in this._projects) && this._projects.best != null) {
    for (local i = 0; i < this._projects.best.len(); i++) {
      local bp = this._projects.best[i];
      if (bp != null) {
        local k = OpexProjectAttemptKey(bp);
        if (!(k in bestRank)) bestRank[k] <- i;
      }
    }
  }

  local allCandidates = [];
  if (("candidateGroups" in this._projects) && this._projects.candidateGroups != null) {
    foreach (groupKey, list in this._projects.candidateGroups) {
      local arr = (typeof list == "array") ? list : [list];
      foreach (p in arr) {
        if (p != null) allCandidates.append(p);
      }
    }
  } else if (("best" in this._projects) && this._projects.best != null) {
    foreach (p in this._projects.best) {
      if (p != null) allCandidates.append(p);
    }
  }

  if (allCandidates.len() > 400) {
    allCandidates.sort(function(a, b) {
      local pa = ("profitAnnual" in a) ? a.profitAnnual : 0;
      local pb = ("profitAnnual" in b) ? b.profitAnnual : 0;
      if (pa != pb) return (pa > pb) ? -1 : 1;
      return 0;
    });
    allCandidates.resize(400);
  }

  local availableCapital = OpexAvailableCapital();

  foreach (p in allCandidates) {
    local mode = ("mode" in p) ? p.mode : "unknown";
    local towns = OpexAirSlotProjectTowns(p);
    local townA = towns.townA;
    local townB = towns.townB;
    local indA = towns.indA;
    local indB = towns.indB;

    local pP = ("profitAnnual" in p) ? p.profitAnnual : 0;
    local pC = OpexProjectFinanceCapital(p);
    local key = OpexProjectAttemptKey(p);
    local rank = (key in bestRank) ? bestRank[key] : -1;
    local affordable = (pC <= availableCapital) ? 1 : 0;

    local fields = "year=" + year + " mode=" + mode + " townA=" + townA + " townB=" + townB
                 + " indA=" + indA + " indB=" + indB + " P=" + pP + " C=" + pC
                 + " rank=" + rank + " affordable=" + affordable;
    OpexLogAirSlotCandidate(fields);
  }
}

function OpexAI::_recordLayerRegenMetric(kind, ops, days, year, reason = "unknown")
{
  if (!PROBE_POOL_INVALIDATION) return;

  local dateNow = AIDate.GetCurrentDate();
  local prev = LAYER_REGEN_PREV_STATE;
  local daysSincePrev = (prev != null && ("date" in prev)) ? (dateNow - prev.date) : 0;

  local townPopSum = 0;
  local townsN = 0;
  local townsCurr = {};
  if (this._catalog != null && ("towns" in this._catalog) && this._catalog.towns != null) {
    townsN = this._catalog.towns.len();
    foreach (t in this._catalog.towns) {
      if (t != null) {
        if ("pop" in t) townPopSum += t.pop;
        if ("id" in t) townsCurr.rawset(t.id, true);
      }
    }
  }
  local townsDelta = 0;
  if (prev != null && ("towns" in prev) && prev.towns != null) {
    foreach (id, _ in townsCurr) {
      if (!(id in prev.towns)) townsDelta++;
    }
    foreach (id, _ in prev.towns) {
      if (!(id in townsCurr)) townsDelta++;
    }
  }
  local townPopDeltaPct = OpexFormatDeltaPct(townPopSum, (prev != null && ("towns_pop" in prev)) ? prev.towns_pop : null);

  local indCurr = {};
  local indProdSum = 0;
  if (this._catalog != null && ("industries" in this._catalog) && this._catalog.industries != null) {
    foreach (ind in this._catalog.industries) {
      if (ind != null && ("id" in ind) && AIIndustry.IsValidIndustry(ind.id)) {
        indCurr.rawset(ind.id, true);
      }
    }
  }
  if (this._catalog != null && ("producers" in this._catalog) && this._catalog.producers != null
      && ("industries" in this._catalog) && this._catalog.industries != null) {
    foreach (cargo, indIdxs in this._catalog.producers) {
      foreach (idx in indIdxs) {
        if (idx >= 0 && idx < this._catalog.industries.len()) {
          local ind = this._catalog.industries[idx];
          if (ind != null && ("id" in ind) && AIIndustry.IsValidIndustry(ind.id)) {
            indProdSum += AIIndustry.GetLastMonthProduction(ind.id, cargo);
          }
        }
      }
    }
  }
  local indChanged = 0;
  if (prev != null && ("industries" in prev) && prev.industries != null) {
    foreach (id, _ in indCurr) {
      if (!(id in prev.industries)) indChanged++;
    }
    foreach (id, _ in prev.industries) {
      if (!(id in indCurr)) indChanged++;
    }
  }
  local indProdDeltaPct = OpexFormatDeltaPct(indProdSum, (prev != null && ("ind_prod" in prev)) ? prev.ind_prod : null);

  local enginesRail = OpexListBuildableEngineIds(AIVehicle.VT_RAIL);
  local enginesRoad = OpexListBuildableEngineIds(AIVehicle.VT_ROAD);
  local enginesAir = OpexListBuildableEngineIds(AIVehicle.VT_AIR);
  local enginesWater = OpexListBuildableEngineIds(AIVehicle.VT_WATER);

  local chgRail = OpexCountAddedBuildableEngines(enginesRail, (prev != null && ("engines" in prev) && ("rail" in prev.engines)) ? prev.engines.rail : null);
  local chgRoad = OpexCountAddedBuildableEngines(enginesRoad, (prev != null && ("engines" in prev) && ("road" in prev.engines)) ? prev.engines.road : null);
  local chgAir = OpexCountAddedBuildableEngines(enginesAir, (prev != null && ("engines" in prev) && ("air" in prev.engines)) ? prev.engines.air : null);
  local chgWater = OpexCountAddedBuildableEngines(enginesWater, (prev != null && ("engines" in prev) && ("water" in prev.engines)) ? prev.engines.water : null);

  local linesN = (this._lines != null) ? this._lines.len() : 0;
  local linesDelta = (prev != null && ("lines_n" in prev)) ? (linesN - prev.lines_n) : 0;

  local budgetNow = OpexAvailableCapital();
  local cashBudgetDeltaPct = OpexFormatDeltaPct(budgetNow, (prev != null && ("budget" in prev)) ? prev.budget : null);

  local evStr = "0";
  if (LAYER_REGEN_PENDING_EVENTS != null) {
    evStr = "" + LAYER_REGEN_PENDING_EVENTS.total;
    if (LAYER_REGEN_PENDING_EVENTS.total > 0 && LAYER_REGEN_PENDING_EVENTS.by_type.len() > 0) {
      local parts = [];
      foreach (k, v in LAYER_REGEN_PENDING_EVENTS.by_type) {
        parts.append(k + ":" + v);
      }
      evStr += "(" + parts[0];
      for (local i = 1; i < parts.len(); i++) {
        evStr += "," + parts[i];
      }
      evStr += ")";
    }
  }

  local candByMode = {
    rail = {},
    road = {},
    air = {},
    water = {},
    fleet = {}
  };
  if (this._projects != null && ("candidateGroups" in this._projects) && this._projects.candidateGroups != null) {
    foreach (groupKey, list in this._projects.candidateGroups) {
      local arr = (typeof list == "array") ? list : [list];
      foreach (p in arr) {
        if (p == null) continue;
        local m = ("mode" in p) ? p.mode : "unknown";
        if (!(m in candByMode)) candByMode.rawset(m, {});
        local key = OpexProjectAttemptKey(p);
        local profit = ("profitAnnual" in p) ? p.profitAnnual : 0;
        candByMode[m].rawset(key, profit);
      }
    }
  }

  local candN = {};
  local candSameKeys = {};
  local candSameEcon = {};
  local modeOrder = ["rail", "road", "air", "water", "fleet"];
  foreach (m in modeOrder) {
    local currKeys = candByMode[m];
    local prevKeys = (prev != null && ("cand_keys" in prev) && (m in prev.cand_keys)) ? prev.cand_keys[m] : null;
    candN.rawset(m, currKeys.len());
    if (prevKeys == null) {
      candSameKeys.rawset(m, "100.00");
      candSameEcon.rawset(m, "100.00");
    } else {
      local maxN = (currKeys.len() > prevKeys.len()) ? currKeys.len() : prevKeys.len();
      if (maxN == 0) {
        candSameKeys.rawset(m, "100.00");
        candSameEcon.rawset(m, "100.00");
      } else {
        local commonCount = 0;
        local sameEconCount = 0;
        foreach (k, currProfit in currKeys) {
          if (k in prevKeys) {
            commonCount++;
            local prevProfit = prevKeys[k];
            local diff = currProfit - prevProfit;
            if (diff < 0) diff = -diff;
            local baseP = prevProfit >= 0 ? prevProfit : -prevProfit;
            local tol = baseP / 100;
            if (diff <= tol) sameEconCount++;
          }
        }
        candSameKeys.rawset(m, OpexFormatRatioPct(commonCount, maxN));
        candSameEcon.rawset(m, (commonCount > 0) ? OpexFormatRatioPct(sameEconCount, commonCount) : "0.00");
      }
    }
  }

  local bestKeys = [];
  local bestTop1 = null;
  if (this._projects != null && ("best" in this._projects) && this._projects.best != null) {
    foreach (p in this._projects.best) {
      if (p != null) {
        local k = OpexProjectAttemptKey(p);
        bestKeys.append(k);
      }
    }
    if (bestKeys.len() > 0) bestTop1 = bestKeys[0];
  }

  local bestSameTop1 = 1;
  local bestSameKeysPct = "100.00";
  if (prev != null && ("best_keys" in prev)) {
    if (bestTop1 == null && prev.best_top1 == null) {
      bestSameTop1 = 1;
    } else if (bestTop1 != null && prev.best_top1 != null && bestTop1 == prev.best_top1) {
      bestSameTop1 = 1;
    } else {
      bestSameTop1 = 0;
    }

    local prevBestTable = {};
    if (prev.best_keys != null) {
      foreach (k in prev.best_keys) prevBestTable.rawset(k, true);
    }
    local maxBest = (bestKeys.len() > prev.best_keys.len()) ? bestKeys.len() : prev.best_keys.len();
    if (maxBest == 0) {
      bestSameKeysPct = "100.00";
    } else {
      local commonBest = 0;
      foreach (k in bestKeys) {
        if (k in prevBestTable) commonBest++;
      }
      bestSameKeysPct = OpexFormatRatioPct(commonBest, maxBest);
    }
  }

  local unchangedDeps = (prev != null
    && indChanged == 0
    && chgRail == 0 && chgRoad == 0 && chgAir == 0 && chgWater == 0
    && linesDelta == 0
    && townsDelta == 0) ? 1 : 0;

  local line = "phase=regen kind=" + kind + " reason=" + reason + " year=" + year
    + " days=" + days
    + " days_since_prev=" + daysSincePrev
    + " ops=" + ops
    + " towns_n=" + townsN
    + " towns_pop_delta_pct=" + townPopDeltaPct
    + " industries_n=" + indCurr.len()
    + " industries_changed=" + indChanged
    + " ind_prod_delta_pct=" + indProdDeltaPct
    + " engines_changed_rail=" + chgRail
    + " engines_changed_road=" + chgRoad
    + " engines_changed_air=" + chgAir
    + " engines_changed_water=" + chgWater
    + " lines_n=" + linesN
    + " lines_delta=" + linesDelta
    + " cash_budget_delta_pct=" + cashBudgetDeltaPct
    + " events_since_prev=" + evStr;
  local freightCargoId = (this._projects != null && ("freightCargo" in this._projects))
      ? this._projects.freightCargo : null;
  line += " freight_cargo=" + (freightCargoId != null ? AICargo.GetCargoLabel(freightCargoId) : "none");

  foreach (m in modeOrder) {
    line += " cand_" + m + "_n=" + candN[m]
         + " cand_" + m + "_same_keys_pct=" + candSameKeys[m]
         + " cand_" + m + "_same_econ_pct=" + candSameEcon[m];
  }

  line += " best_same_top1=" + bestSameTop1
        + " best_same_keys_pct=" + bestSameKeysPct;

  OpexLogLayerRegenProbe(line);

  if (LAYER_REGEN_YEAR_LEDGER != null) {
    if (!(year in LAYER_REGEN_YEAR_LEDGER)) {
      LAYER_REGEN_YEAR_LEDGER.rawset(year, {
        full = 0,
        incremental = 0,
        avoided = 0,
        ops_total = 0,
        days_total = 0,
        unchanged_deps = 0,
        top1_unchanged = 0,
        reasons = {}
      });
    }
    local rec = LAYER_REGEN_YEAR_LEDGER[year];
    if (kind == "full") rec.full++;
    else if (kind == "incremental") rec.incremental++;
    rec.ops_total += ops;
    rec.days_total += days;
    if (unchangedDeps == 1) rec.unchanged_deps++;
    if (bestSameTop1 == 1) rec.top1_unchanged++;
    if (!("reasons" in rec)) rec.reasons <- {};
    if (reason in rec.reasons) rec.reasons[reason]++;
    else rec.reasons.rawset(reason, 1);
  }

  LAYER_REGEN_PREV_STATE = {
    date = dateNow,
    towns = townsCurr,
    towns_n = townsN,
    towns_pop = townPopSum,
    industries = indCurr,
    industries_n = indCurr.len(),
    ind_prod = indProdSum,
    engines = {
      rail = enginesRail,
      road = enginesRoad,
      air = enginesAir,
      water = enginesWater
    },
    lines_n = linesN,
    budget = budgetNow,
    cand_keys = candByMode,
    best_keys = bestKeys,
    best_top1 = bestTop1
  };

  LAYER_REGEN_PENDING_EVENTS = { total = 0, by_type = {} };
}

function OpexAI::_recordAvoidedLayerRegen(year)
{
  if (!PROBE_POOL_INVALIDATION) return;
  if (LAYER_REGEN_YEAR_LEDGER != null) {
    if (!(year in LAYER_REGEN_YEAR_LEDGER)) {
      LAYER_REGEN_YEAR_LEDGER.rawset(year, {
        full = 0,
        incremental = 0,
        avoided = 0,
        ops_total = 0,
        days_total = 0,
        unchanged_deps = 0,
        top1_unchanged = 0,
        reasons = {}
      });
    }
    local rec = LAYER_REGEN_YEAR_LEDGER[year];
    if (!("avoided" in rec)) rec.avoided <- 0;
    rec.avoided++;
  }
  local avoidedCount = (LAYER_REGEN_YEAR_LEDGER != null && (year in LAYER_REGEN_YEAR_LEDGER) && ("avoided" in LAYER_REGEN_YEAR_LEDGER[year]))
      ? LAYER_REGEN_YEAR_LEDGER[year].avoided : 1;
  OpexLogLayerRegenProbe("phase=regen_avoided year=" + year + " avoided_count=" + avoidedCount);
}

/* rapport annuel de selection paresseuse sous DECISION_LOG */
function OpexAI::_logAirLazySelect(year)
{
  if (!DECISION_LOG) return;
  local pubs = ("_lazyPubsYear" in this) ? this._lazyPubsYear : 0;
  local deferred = ("_lazyDeferredYear" in this) ? this._lazyDeferredYear : 0;
  local materialized = ("_lazyMaterializedYear" in this) ? this._lazyMaterializedYear : 0;
  OpexDecide("AIR_LAZY_SELECT", "year=" + year
      + " pubs=" + pubs
      + " deferred=" + deferred
      + " materialized=" + materialized);
  this._lazyPubsYear = 0;
  this._lazyDeferredYear = 0;
  this._lazyMaterializedYear = 0;
}

/* pose du QG une seule fois pres de la gare voyageurs la plus chargee.
 * Aucun deplacement. En cas d'echec, reessayer au plus une fois par an. */
const HQ_BUILD_DEFAULT_RADIUS = 4;
const HQ_BUILD_MAX_TRIES = 64;

function OpexCompareHqSiteCandidates(a, b)
{
  if (a.dist < b.dist) return -1;
  if (a.dist > b.dist) return 1;
  return 0;
}

function OpexAI::_tryBuildCompanyHq(year)
{
  // 1. Ne jamais demenager : si le QG existe deja, rien a faire.
  local hqTile = AICompany.GetCompanyHQ(AICompany.COMPANY_SELF);
  if (hqTile != null && AIMap.IsValidTile(hqTile)) return;

  // 2. En cas d'echec precedent, reessayer au plus une fois par an.
  if (this._lastHeadquartersAttemptYear >= 0 && year <= this._lastHeadquartersAttemptYear) return;

  // 3. Identifier le cargo voyageurs.
  local paxCargo = ("_catalog" in this && this._catalog != null && ("paxCargo" in this._catalog)) ? this._catalog.paxCargo : -1;
  if (!AICargo.IsValidCargo(paxCargo)) {
    local cList = AICargoList();
    foreach (c, _ in cList) {
      if (AICargo.HasCargoClass(c, AICargo.CC_PASSENGERS)) {
        paxCargo = c;
        break;
      }
    }
  }
  if (!AICargo.IsValidCargo(paxCargo)) return;

  // 4. Parcourir toutes nos gares (toutes categories, AIStationList).
  // Verifier qu'on a au moins une gare voyageurs et choisir celle qui a le plus de passagers en attente.
  local bestStation = -1;
  local maxWaiting = -1;
  // Memes filtres que le scan historique. OpexLineStationId renvoie un id
  // entier ou -1 (lines.nut:302-306), utilisable comme cle sans conversion.
  local passengerStations = {};
  if (this._lines != null) {
    foreach (line in this._lines) {
      if (line == null) continue;
      if (("cargo" in line) && AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)) {
        passengerStations.rawset(OpexLineStationId(line, "A"), true);
        passengerStations.rawset(OpexLineStationId(line, "B"), true);
      }
    }
  }
  local stList = AIStationList(AIStation.STATION_ANY);
  foreach (st, _ in stList) {
    local isPax = false;
    if (AIStation.HasStationType(st, AIStation.STATION_BUS_STOP) || AIStation.HasStationType(st, AIStation.STATION_AIRPORT)) {
      isPax = true;
    } else if (AIStation.HasCargoRating(st, paxCargo) || AIStation.GetCargoWaiting(st, paxCargo) > 0) {
      isPax = true;
    } else if (st in passengerStations) {
      isPax = true;
    }
    if (!isPax) continue;

    local waiting = AIStation.GetCargoWaiting(st, paxCargo);
    if (waiting < 0) waiting = 0;
    if (waiting > maxWaiting) {
      maxWaiting = waiting;
      bestStation = st;
    }
  }

  // Si aucune gare voyageurs, ne rien faire (aucun essai consomme).
  if (bestStation < 0) return;

  local stTile = AIStation.GetLocation(bestStation);
  if (stTile == null || !AIMap.IsValidTile(stTile)) return;

  // 5. Rayon de captage de la gare.
  local radius = -1;
  if (AIStation.HasStationType(bestStation, AIStation.STATION_TRAIN)) {
    radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  } else if (AIStation.HasStationType(bestStation, AIStation.STATION_BUS_STOP)) {
    radius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  } else if (AIStation.HasStationType(bestStation, AIStation.STATION_DOCK)) {
    radius = AIStation.GetCoverageRadius(AIStation.STATION_DOCK);
  } else if (AIStation.HasStationType(bestStation, AIStation.STATION_AIRPORT)) {
    if ("GetStationCoverageRadius" in AIStation) {
      radius = AIStation.GetStationCoverageRadius(bestStation);
    }
    if (radius <= 0 && AIAirport.IsAirportTile(stTile)) {
      radius = AIAirport.GetAirportCoverageRadius(AIAirport.GetAirportType(stTile));
    }
  }
  if (radius <= 0) radius = HQ_BUILD_DEFAULT_RADIUS;

  // 6. Tuiles d'un carre autour de la gare dans son rayon de captage, du plus proche au plus loin.
  local cx = AIMap.GetTileX(stTile);
  local cy = AIMap.GetTileY(stTile);
  local candidates = [];
  for (local dx = -radius; dx <= radius; dx++) {
    local x = cx + dx;
    for (local dy = -radius; dy <= radius; dy++) {
      local y = cy + dy;
      local t = AIMap.GetTileIndex(x, y);
      if (!AIMap.IsValidTile(t)) continue;
      local dist = AIMap.DistanceSquare(t, stTile);
      candidates.append({ tile = t, dist = dist });
    }
  }

  candidates.sort(OpexCompareHqSiteCandidates);

  // 7. Essayer AICompany.BuildCompanyHQ(t) en s'arretant au premier succes, borne a 64 essais.
  local tries = 0;
  local built = false;
  local builtTile = -1;
  foreach (cand in candidates) {
    tries++;
    if (AICompany.BuildCompanyHQ(cand.tile)) {
      built = true;
      builtTile = cand.tile;
      break;
    }
    if (tries >= HQ_BUILD_MAX_TRIES) break;
  }

  if (built) {
    if (DECISION_LOG) {
      OpexDecide("V292_HQ", "event=built station=" + bestStation + " tile=" + builtTile + " tries=" + tries);
    }
  } else {
    this._lastHeadquartersAttemptYear = year;
    if (DECISION_LOG) {
      OpexDecide("V292_HQ", "event=fail station=" + bestStation + " tile=-1 tries=" + tries);
    }
  }
}

function OpexOpcodeTriggerScrapReviewed(line, criterion)
{
  if (("scrapping" in line) && line.scrapping) return;
  // Publier la flotte complete avant que le premier envoi puisse suspendre le script.
  // Le corps historique la remplace ensuite par la liste des envois effectifs.
  local station = AIStation.GetStationID(line.stationA);
  local vehicles = ("vehicles" in line) ? line.vehicles
      : (AIStation.IsValidStation(station) ? OpexLineVehicleIds(line, station) : []);
  local ids = [];
  local kind = OpexLineVehicleType(line);
  foreach (v in vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == kind) ids.append(v);
  }
  if ("mailPlanes" in line && line.mailPlanes != null) {
    foreach (v in line.mailPlanes) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) ids.append(v);
    }
  }
  line.scrapVehicles = ids;
  OpexDropFleetProjection(this, line);
  this._opcodeTriggerScrapBeforeReviewed(line, criterion);
}
