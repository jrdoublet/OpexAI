// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V249 : au plus une visite par mois, sans emprunt ni passe projets arretee faute de caisse.
 * Une visite pose la statue de la meilleure ville ; OpexV249Others decide des suivantes.
 * Sans avance de valeur, remboursement sur dix ans au gain plafonne par la recette observee.
 * Le gain et la capacite sont evalues aux gares.
 * La caisse doit couvrir la statue. Le montant des autres projets ne sert qu'au journal.
 * Aucun etat sauvegarde. La statue est un bit du monde (AITown.HasStatue). */

const STATUE_LOG_HORIZON_YEARS = 5; // Horizon historique du journal hors politique stricte.
/* Remboursement strict sur dix ans tant que la garde d'avance de valeur est fausse
 * (decision utilisateur du 29/10, docs/taches.md) : gain annuel x 10 > cout. */
const STATUE_STRICT_HORIZON_YEARS = 10;
/* Quand notre valeur vaut au moins 110 % de celle du
 * meilleur concurrent, la contrainte stricte de remboursement est levee (decision
 * utilisateur du 05/12). */
const STATUE_LEAD_VALUE_PCT = 110;

/* Note PASS des aeroports AAAHogEx mesuree fin 1970 (docs/taches.md:156, mesure du 06/12).
 * Plancher de la note rivale inconnue : une note rivale plus haute rend le gain plus petit.
 * Cette estimation sert aux campagnes municipales des niveaux facile et moyen. */
const OPEX_SHARED_RIVAL_RATING_FLOOR = 183;
/* MAX_STATION_RATING, src/station_base.h:24. */
const OPEX_SHARED_RATING_MAX = 255;
/* Capture d'une gare : offre x (note + 1) / 256, src/station_cmd.cpp:4584 et 4408-4411. */
const OPEX_SHARED_RATING_DIV = 256;
/* Bonus de note de gare pour une statue municipale (src/station_cmd.cpp:4066). */
const STATUE_RATING_BONUS = 26;

/* Note rivale inconnue : borne ceil(256 S / P) - 1 deduite du ramassage mensuel S et de la
 * production P de la ville (S = offre x (note + 1) / 256, src/station_cmd.cpp:4584), bornee a
 * [OPEX_SHARED_RIVAL_RATING_FLOOR, 255]. P doit etre positive. */
function OpexSharedRivalRating(supplied, production)
{
  local bound = (OPEX_SHARED_RATING_DIV * supplied + production - 1) / production - 1;
  if (bound > OPEX_SHARED_RATING_MAX) bound = OPEX_SHARED_RATING_MAX;
  return bound > OPEX_SHARED_RIVAL_RATING_FLOOR ? bound : OPEX_SHARED_RIVAL_RATING_FLOOR;
}

/* Valeur d'entreprise courante (CalculateCompanyValue du moteur) de chaque
 * compagnie ; vrai si la notre vaut au moins V249_LEAD_VALUE_PCT % de la
 * meilleure valeur adverse, ou s'il n'y a aucun adversaire. */
function OpexStatueHasValueLead()
{
  local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local mine = AICompany.GetQuarterlyCompanyValue(me, AICompany.CURRENT_QUARTER);
  local best = null;
  for (local c = AICompany.COMPANY_FIRST; c <= AICompany.COMPANY_LAST; c++) {
    local id = AICompany.ResolveCompanyID(c);
    if (id == AICompany.COMPANY_INVALID || id == me) continue;
    local value = AICompany.GetQuarterlyCompanyValue(id, AICompany.CURRENT_QUARTER);
    if (best == null || value > best) best = value;
  }
  local lead = best == null || mine * 100 >= best * STATUE_LEAD_VALUE_PCT;
  if (DECISION_LOG) OpexDecide("V249_LEAD", "mine=" + mine + " rival=" + best + " lead=" + (lead ? 1 : 0));
  return lead;
}

/* Recette brute de l'an dernier (profit + entretien) des
 * vehicules de la ligne qui chargent a cette gare. */
function OpexStatueLineGrossRevenue(line, stationId)
{
  local vehicles = OpexLineVehicleIds(line, stationId);
  if (vehicles == null) return 0;
  local vehicleType = OpexLineVehicleType(line);
  local gross = 0;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    if (AIVehicle.GetVehicleType(v) != vehicleType) continue;
    gross += AIVehicle.GetProfitLastYear(v) + AIVehicle.GetRunningCost(v);
  }
  return gross > 0 ? gross : 0;
}

/* ESTIM-1 : contrat M1 commun aux investissements sur lignes
 * existantes. deltaR est une recette BRUTE, deltaE l'entretien annuel,
 * deltaA l'amortissement annuel des vehicules, deltaC le prix net a payer.
 * Une amelioration peut avoir deltaR/deltaE negatifs : garder leurs signes. */
function OpexEstimVProject(mode, deltaR, deltaE, deltaA, deltaC, kDec = -1, modeRevenues = null, distance = 0)
{
  local calibrated = 0.0;
  if (modeRevenues != null) {
    foreach (revenueMode, revenue in modeRevenues)
      calibrated += revenue * ((revenueMode in ESTIM_K_R) ? ESTIM_K_R[revenueMode] : 1.0);
  } else {
    local kR = mode == "rail" ? OpexEstimRailRevenueFactor(distance)
        : ((mode in ESTIM_K_R) ? ESTIM_K_R[mode] : 1.0);
    calibrated = kR * deltaR;
  }
  local deltaP = (calibrated - deltaE - deltaA).tointeger();
  if (kDec < 0) kDec = OpexComputeDiscountFactor().K_dec;
  local capital = deltaC > 0 ? deltaC : 0;
  local denominator = capital > kDec ? capital : kDec;
  return { mode = mode, deltaR = deltaR, deltaE = deltaE, deltaA = deltaA,
      deltaC = deltaC, deltaP = deltaP, score = OpexProjectScore(deltaP, denominator) };
}

function OpexEstimVLog(kind, id, project)
{
  if (!DECISION_LOG || project == null) return;
  OpexDecide("ESTIM_VPROJECT", "kind=" + kind + " id=" + id
      + " mode=" + project.mode + " deltaR=" + project.deltaR
      + " deltaE=" + project.deltaE + " deltaA=" + project.deltaA
      + " deltaC=" + project.deltaC + " deltaP=" + project.deltaP
      + " score=" + project.score);
}

/* V249 mode 2 : capital du meilleur projet admissible et financable maintenant dans la liste des projets */
function OpexStatueBestProjectCapital(projects, lines, currentCash)
{
  if (projects == null || !("best" in projects) || projects.best == null) return 0;
  foreach (project in projects.best) {
    if (project == null) continue;
    if (!OpexModeVehicleRoom(project.mode, OpexTensionProjectVehicleCount(project))) continue;
    if (project.mode == "air" && !OpexAirBatchPlanStillLive(project.payload, lines)) continue;
    local cap = OpexProjectFinanceCapital(project);
    if (cap > 0 && cap <= currentCash) {
      return cap;
    }
  }
  return 0;
}

/* V249 mode 2 : cout du renouvellement V252 en attente sur une ligne rentable (ne pas l'evincer) */
function OpexStatueGetPendingRenewCost(ai)
{
  if (ai == null || ai._lines == null || ai._lines.len() == 0 || ai._catalog == null) return 0;
  local loan = AICompany.GetLoanAmount();
  if (loan > 0) return 0;
  if (OPEX_AIR_RENEW_CASH_STOP) return 0;

  local candidates = [];
  local rank = 0;
  foreach (line in ai._lines) {
    if (line == null) continue;
    if (("mode" in line) && line.mode != "air") continue;
    if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) continue;
    if (("scrapping" in line) && line.scrapping) continue;

    local lineProfit = 0;
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) lineProfit += AIVehicle.GetProfitLastYear(v);
    }
    if (lineProfit <= 0) continue;

    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (ai._vehiclesToRetire != null && (v in ai._vehiclesToRetire)) continue;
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
  if (candidates.len() == 0) return 0;

  candidates.sort(function(a, b) {
    if (a.age != b.age) return a.age > b.age ? -1 : 1;
    if (a.profit != b.profit) return a.profit < b.profit ? -1 : 1;
    if (a.rank != b.rank) return a.rank < b.rank ? -1 : 1;
    return 0;
  });

  local lineTargetCache = {};
  foreach (cand in candidates) {
    local lineKey = ("lineId" in cand.line) ? cand.line.lineId : cand.line;
    if (!(lineKey in lineTargetCache)) {
      lineTargetCache[lineKey] <- OpexAirBestEngineForLine(cand.line, ai._catalog);
    }
    local targetEngine = lineTargetCache[lineKey];
    if (targetEngine == null || cand.engine == targetEngine) continue;

    local airportTile = ("originA" in cand.line) && AIAirport.IsAirportTile(cand.line.originA)
        ? cand.line.originA : cand.line.stationA;
    local hangar = AIAirport.GetHangarOfAirport(airportTile);
    if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) continue;

    local price = AIEngine.GetPrice(targetEngine);
    if (price > 0) return price;
  }
  return 0;
}

function OpexStatueLineProfit(line)
{
  local stationId = OpexLineStationId(line, "A");
  if (stationId < 0) stationId = OpexLineStationId(line, "B");
  local vehicles = null;
  if (stationId >= 0) {
    vehicles = OpexLineVehicleIds(line, stationId);
  } else if (("vehicles" in line) && line.vehicles != null) {
    vehicles = line.vehicles;
  } else {
    return 0;
  }
  local vehicleType = OpexLineVehicleType(line);
  local profit = 0;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    if (AIVehicle.GetVehicleType(v) != vehicleType) continue;
    profit += AIVehicle.GetProfitLastYear(v);
  }
  return profit;
}

/* Cout que PerformTownAction paierait. AITestMode n'execute pas : la statue
 * n'est pas posee. AIAccounting enregistre le cout de commande simule. */
function OpexStatueMeasureCost(townId)
{
  local account = AIAccounting();
  {
    local test = AITestMode();
    AITown.PerformTownAction(townId, AITown.TOWN_ACTION_BUILD_STATUE);
  }
  return account.GetCosts();
}

/* Capacite disponible et revenu unitaire estime d'une ligne pour un cargo donne */
function OpexStatueLineServiceInfo(line, stationId, cargo)
{
  local vehicles = OpexEndBLineVehicleIds(line, stationId);
  local totalVehCap = 0;
  local vehCount = 0;
  if (vehicles != null) {
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      totalVehCap += AIVehicle.GetCapacity(v, cargo);
      vehCount++;
    }
  }
  if (vehCount == 0 || totalVehCap <= 0) {
    return { spareCapacity = 0, unitRevenue = 0.0 };
  }

  /* Seuil de saturation historique : deux capacites de vehicules en attente,
   * pas la capacite d'une rotation mesuree (revue 07/12, rapport 33, P3-2). */
  local waiting = AIStation.GetCargoWaiting(stationId, cargo);
  if (waiting > totalVehCap * 2) {
    return { spareCapacity = 0, unitRevenue = 0.0 };
  }

  /* Replis historiques : la distance est utilisee directement comme des jours, puis
   * 30 jours si elle manque. Il n'y a pas de conversion par vitesse dans ce chemin ;
   * limite d'unite signalee dans la revue du 07/12, rapport 33, P3-2. */
  local oneWayDays = 0;
  if (("predOneWayDays" in line) && line.predOneWayDays > 0) {
    oneWayDays = line.predOneWayDays;
  } else if (("distance" in line) && line.distance > 0) {
    oneWayDays = line.distance;
  } else {
    oneWayDays = 30;
  }
  local roundTripDays = 2 * oneWayDays;
  if (roundTripDays < 1) roundTripDays = 1;
  local annualTrips = 365.0 / roundTripDays;
  local annualCapacity = (totalVehCap * annualTrips).tointeger();

  /* predCarried est mensuel (economy.nut, air_economics_c121.nut : capacite par mois) ; le reste
   * du calcul est annuel. */
  local currentCarried = ("predCarried" in line && line.predCarried > 0) ? line.predCarried * 12 : 0;
  local spareCapacity = annualCapacity - currentCarried;
  if (spareCapacity < 0) spareCapacity = 0;

  local profit = OPEX_ENDB_PRICE.OpexStatueLineProfit(line);
  local unitRevenue = 0.0;
  if (profit > 0 && currentCarried > 0) {
    local expenses = 0;
    foreach (vehicle in vehicles)
      if (AIVehicle.IsValidVehicle(vehicle)) expenses += AIVehicle.GetRunningCost(vehicle);
    unitRevenue = (profit + expenses).tofloat() / currentCarried;
  } else if (("predRevenue" in line) && line.predRevenue > 0 && ("predCarried" in line) && line.predCarried > 0) {
    unitRevenue = line.predRevenue.tofloat() / (line.predCarried * 12);
  } else if (("predicted" in line) && line.predicted > 0 && ("predCarried" in line) && line.predCarried > 0) {
    unitRevenue = line.predicted.tofloat() / (line.predCarried * 12);
  }

  /* Sans prix, ne pas diluer la recette unitaire des autres lignes de la gare. */
  if (unitRevenue <= 0) spareCapacity = 0;
  return { spareCapacity = spareCapacity, unitRevenue = unitRevenue };
}

/* Apres la meilleure ville, les autres villes admises attendent une autre visite. */
function OpexStatueExtraTownsHook(ai, strict, kept) {}

/* V249 mode 2 : gain marginal capturable (V249a + V249b + V249c) */
function OpexStatueDispatchMarginal(ai, ym, year)
{
  /* Regles strictes seulement sans avance de valeur. */
  local strict = !OpexStatueHasValueLead();
  local byTownCargoStation = {};
  local nLines = 0;
  if (ai._lines != null) {
    foreach (line in ai._lines) {
      if (line == null) continue;
      nLines++;
      local isFreight = (("kind" in line) && line.kind == "freight");
      local cargos = [line.cargo];
      if (("cargo2" in line) && line.cargo2 >= 0 && line.cargo2 != line.cargo) {
        cargos.append(line.cargo2);
      }

      foreach (cg in cargos) {
        if (!AICargo.IsValidCargo(cg)) continue;
        local loadingEnds = [];
        if (isFreight) {
          loadingEnds.append("A");
        } else {
          loadingEnds.append("A");
          loadingEnds.append("B");
        }

        foreach (endName in loadingEnds) {
          local stationId = OpexLineStationId(line, endName);
          if (stationId < 0 || !AIStation.IsValidStation(stationId)) continue;
          if (!AIStation.HasCargoRating(stationId, cg)) continue;
          local townId = AIStation.GetNearestTown(stationId);
          if (!AITown.IsValidTown(townId)) continue;

          if (!(townId in byTownCargoStation)) byTownCargoStation[townId] <- {};
          if (!(cg in byTownCargoStation[townId])) byTownCargoStation[townId][cg] <- {};
          if (!(stationId in byTownCargoStation[townId][cg])) {
            byTownCargoStation[townId][cg][stationId] <- [];
          }
          byTownCargoStation[townId][cg][stationId].append(line);
        }
      }
    }
  }

  local bestTown = -1;
  local bestGain = 0;
  local bestStation = -1;
  local bestCargo = -1;
  local bestRating = -1;
  local bestProd = 0;
  local bestProject = null;
  local found = false;
  local nStatue = 0;
  local nUnavail = 0;
  local nTowns = 0;
  local kept = (SCALE_FIX & 1024) ? [] : null;
  local kDec = OpexComputeDiscountFactor().K_dec;

  foreach (townId, cargoMap in byTownCargoStation) {
    nTowns++;
    if (AITown.HasStatue(townId)) {
      nStatue++;
      continue;
    }
    if (!AITown.IsActionAvailable(townId, AITown.TOWN_ACTION_BUILD_STATUE)) {
      nUnavail++;
      continue;
    }

    local townGain = 0;
    local townObservedCap = 0.0;
    local townModeRevenues = {};
    local topSt = -1;
    local topCg = -1;
    local topRt = -1;
    local topPr = 0;
    local topStGain = -1;

    foreach (cg, stations in cargoMap) {
      local isPax = AICargo.HasCargoClass(cg, AICargo.CC_PASSENGERS) || AICargo.HasCargoClass(cg, AICargo.CC_MAIL);
      local prodMonthly = 0;
      if (isPax) {
        prodMonthly = AITown.GetLastMonthProduction(townId, cg);
      } else {
        foreach (stId, linesList in stations) {
          foreach (line in linesList) {
            local ind = ("srcIndustry" in line && AIIndustry.IsValidIndustry(line.srcIndustry))
                ? line.srcIndustry
                : (("originA" in line) ? AIIndustry.GetIndustryID(line.originA) : -1);
            if (AIIndustry.IsValidIndustry(ind)) {
              local p = AIIndustry.GetLastMonthProduction(ind, cg);
              if (p > prodMonthly) prodMonthly = p;
            }
            if (prodMonthly <= 0 && ("monthly" in line) && line.monthly > prodMonthly) {
              prodMonthly = line.monthly;
            }
          }
        }
      }
      if (prodMonthly <= 0) continue;
      local annualProd = prodMonthly * 12;
      local maxTownExtra = (annualProd * STATUE_RATING_BONUS) / OPEX_SHARED_RATING_DIV;

      local cargoExtraTotal = 0;
      local cargoRevSum = 0.0;
      local cargoModeRevenues = {};

      foreach (stId, linesList in stations) {
        local ratingPct = AIStation.GetCargoRating(stId, cg);
        if (ratingPct < 0) continue;
        local curByte = OpexAirRatingPctToByteMid(ratingPct);
        local targetByte = curByte + STATUE_RATING_BONUS;
        if (targetByte > OPEX_SHARED_RATING_MAX) targetByte = OPEX_SHARED_RATING_MAX;
        local deltaByte = targetByte - curByte;
        if (deltaByte <= 0) continue;

        /* La quantite chargee suit la note (part = note / 256),
         * donc la statue ajoute au plus deltaByte / curByte de la recette
         * observee de chaque ligne qui charge ici. La recette d'une ligne est
         * partagee a parts egales entre ses extremites qui chargent et ses
         * cargos : aucune n'est comptee deux fois. */
        if (strict && curByte > 0) {
          foreach (line in linesList) {
            local ends = (("kind" in line) && line.kind == "freight") ? 1 : 2;
            local nCargo = (("cargo2" in line) && line.cargo2 >= 0 && line.cargo2 != line.cargo) ? 2 : 1;
            townObservedCap += OpexStatueLineGrossRevenue(line, stId).tofloat()
                * deltaByte / curByte / (ends * nCargo);
          }
        }
        local stationDeltaCargo = (annualProd * deltaByte) / OPEX_SHARED_RATING_DIV;
        local stationSpareCap = 0;
        local stationRevWeighted = 0.0;

        foreach (line in linesList) {
          local sInfo = OpexStatueLineServiceInfo(line, stId, cg);
          stationSpareCap += sInfo.spareCapacity;
          stationRevWeighted += sInfo.spareCapacity * sInfo.unitRevenue;
        }

        if (stationSpareCap <= 0) continue;
        local stationAvgUnitRev = stationRevWeighted / stationSpareCap;
        local deliverableStation = stationDeltaCargo < stationSpareCap ? stationDeltaCargo : stationSpareCap;
        if (deliverableStation <= 0) continue;

        local stGain = (deliverableStation * stationAvgUnitRev).tointeger();
        if (stGain > topStGain) {
          topStGain = stGain;
          topSt = stId;
          topCg = cg;
          topRt = ratingPct;
          topPr = prodMonthly;
        }

        cargoExtraTotal += deliverableStation;
        cargoRevSum += deliverableStation * stationAvgUnitRev;
        foreach (line in linesList) {
          local sInfo = OpexStatueLineServiceInfo(line, stId, cg);
          local mode = ("mode" in line) ? line.mode : "unknown";
          if (!(mode in cargoModeRevenues)) cargoModeRevenues.rawset(mode, 0.0);
          cargoModeRevenues[mode] += deliverableStation * sInfo.spareCapacity
              * sInfo.unitRevenue / stationSpareCap;
        }
      }

      if (cargoExtraTotal <= 0) continue;
      local deliverableCargoTown = cargoExtraTotal < maxTownExtra ? cargoExtraTotal : maxTownExtra;
      local avgCargoUnitRev = cargoRevSum / cargoExtraTotal;
      townGain += (deliverableCargoTown * avgCargoUnitRev).tointeger();
      foreach (mode, revenue in cargoModeRevenues) {
        if (!(mode in townModeRevenues)) townModeRevenues.rawset(mode, 0.0);
        townModeRevenues[mode] += revenue * deliverableCargoTown / cargoExtraTotal;
      }
    }

    if (strict) {
      local observedCap = townObservedCap.tointeger();
      if (DECISION_LOG && observedCap < townGain)
        OpexDecide("V249_OBSERVED_CAP", "town=" + townId + " gain=" + townGain + " cap=" + observedCap);
      if (observedCap < townGain) {
        if (townGain > 0)
          foreach (mode, revenue in townModeRevenues)
            townModeRevenues[mode] = revenue * observedCap / townGain;
        townGain = observedCap;
      }
    }
    if (townGain <= 0) continue;
    local statueCost = OpexStatueMeasureCost(townId);
    local statueProject = OpexEstimVProject("mixed", townGain, 0, 0, statueCost,
        kDec, townModeRevenues);
    if (statueProject.deltaP <= 0 || statueProject.deltaC <= 0) continue;
    if (kept != null) kept.append({ town = townId, gain = townGain, project = statueProject });
    local better = !found;
    if (!better) {
      better = statueProject.score > bestProject.score
          || (statueProject.score == bestProject.score && townId < bestTown);
    }
    if (better) {
      found = true;
      bestTown = townId;
      bestGain = townGain;
      bestProject = statueProject;
      bestStation = topSt;
      bestCargo = topCg;
      bestRating = topRt;
      bestProd = topPr;
    }
  }

  if (!found) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=no_town statue=" + nStatue + " unavailable=" + nUnavail + " towns=" + nTowns + " lines=" + nLines);
    return true;
  }

  local cost = OpexStatueMeasureCost(bestTown);
  local bestCargoLabel = AICargo.IsValidCargo(bestCargo) ? AICargo.GetCargoLabel(bestCargo) : "unknown";

  bestProject.deltaC = cost;
  OpexEstimVLog("V249", bestTown, bestProject);
  if (bestProject.deltaP <= 0 || cost <= 0) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=estim_margin town=" + bestTown + " deltaP=" + bestProject.deltaP);
    return true;
  }

  /* Sans avance de valeur : remboursement strict sur dix ans
   * au gain net calibre, sur le cout re-mesure avant l'achat. */
  local horizon = strict ? STATUE_STRICT_HORIZON_YEARS : STATUE_LOG_HORIZON_YEARS;
  local paybackGain = bestProject.deltaP;
  if (strict && paybackGain * horizon <= cost) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=payback town=" + bestTown + " station=" + bestStation + " cargo=" + bestCargoLabel + " rating=" + bestRating + " prod=" + bestProd + " gain=" + paybackGain + " cost=" + cost + " horizon=" + horizon);
    return true;
  }

  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  /* Cette validation peut mettre a jour l'index et le journal de cadence aerienne. */
  local bestProjCap = OpexStatueBestProjectCapital(ai._projects, ai._lines, cash);
  local threshold = 0;
  if (cash < cost) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=cost town=" + bestTown + " station=" + bestStation + " cargo=" + bestCargoLabel + " rating=" + bestRating + " prod=" + bestProd + " gain=" + bestGain + " cost=" + cost + " cash=" + cash + " threshold=" + threshold + " best_proj=" + bestProjCap + " v252=" + OpexStatueGetPendingRenewCost(ai));
    return true;
  }

  local built = AITown.PerformTownAction(bestTown, AITown.TOWN_ACTION_BUILD_STATUE);
  if (!built) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=failed town=" + bestTown + " station=" + bestStation + " cargo=" + bestCargoLabel + " rating=" + bestRating + " prod=" + bestProd + " gain=" + bestGain + " cost=" + cost + " cash=" + cash + " threshold=" + threshold);
    return true;
  }

  if (DECISION_LOG) OpexDecide("V249_STATUE", "town=" + bestTown + " station=" + bestStation + " cargo=" + bestCargoLabel + " rating=" + bestRating + " prod=" + bestProd + " gain=" + bestGain + " cost=" + cost + " cash=" + cash + " threshold=" + threshold + " horizon=" + horizon);
  if (kept != null) OpexStatueExtraTownsHook(ai, strict, kept);
  return true;
}

function OpexAI::_dispatchTownStatue(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  if (this._v249StatueMonth == ym) return false;
  this._v249StatueMonth = ym;

  local cashStop = STATUE_CASH_STOP_ACTIVE;
  ::STATUE_CASH_STOP_ACTIVE = false;
  local loan = AICompany.GetLoanAmount();
  if (loan > 0) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=loan loan=" + loan);
    return true;
  }
  if (cashStop) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=cash_stop");
    return true;
  }

  /* V249 mode 2 (V249a+b+c), seul mode depuis le 18/11 ; le mode 1 est retire. */
  local res = OpexStatueDispatchMarginal(this, ym, year);
  return res;
}
