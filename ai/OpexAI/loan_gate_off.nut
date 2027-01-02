// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee des decisions sans recours au credit.
// Only the loan and its repayment floor cease to constrain spending.

function OpexCityFeederCentreReserveLoanFree(owner)
{
  local cash = OpexAvailableCapital();
  if (owner == null) return cash;
  local st = OPEX_CITY_FEEDER_CENTRE;
  st.loan = false;
  local need = OpexCityFeederEngagedCapital(owner);
  if (need >= cash) return need;
  local offers = OpexCityFeederCentreOffers(owner);
  if (offers.unknown) return cash;
  local kept = 0;
  foreach (entry in offers.order) {
    if (need + entry.cost > cash) continue;
    need += entry.cost;
    kept++;
  }
  if (kept == 0 && offers.cheapest != null) need += offers.cheapest;
  return need;
}

function OpexMailCashCheckWithoutLoan(cand, cash, queue, loan, observed)
{
  cand.mailReturnPerPound <- OpexMailQueueCorrectedReturn(OpexMailQueueReturnPerPound(cand.deltaP, cand.finance), observed);
  cand.aircraftReservePounds <- 0;
  cand.competingAircraftKey <- null;
  if (cash < cand.finance) return "cash";
  local reserve = OpexMailReserveByScan(queue, cand.mailReturnPerPound);
  cand.aircraftReservePounds = reserve.aircraft;
  if (reserve.full || cash - cand.aircraftReservePounds < cand.finance) {
    cand.competingAircraftKey = reserve.key;
    return reserve.full ? "fleet_limit" : "pax_cash";
  }
  return "";
}

function OpexPubEvaluateTownLoanFree(ai, work, entry)
{
  local town = entry.town;
  if (!AITown.IsValidTown(town)) return;
  local best = null;
  foreach (size in work.sizes) {
    local touched = [];
    foreach (item in entry.stations) {
      if (item.d <= size.radius && AIStation.IsValidStation(item.st)) touched.append(item);
    }
    if (touched.len() == 0) continue;
    local est = OpexPubSizeGain(work, touched, size);
    if (est.gain <= 0.0) continue;
    if (!AITown.IsActionAvailable(town, size.action)) continue;
    local cost = 0;
    if (size.name in work.costs) {
      cost = work.costs[size.name];
    } else {
      /* Le cout ne depend pas de la ville (town_cmd.cpp:3680, 3710) : une mesure par passe. */
      cost = OpexPubMeasureCost(town, size.action);
      if (cost > 0) work.costs[size.name] <- cost;
    }
    if (cost <= 0) continue;
    local net = est.gain - cost;
    if (best == null || net > best.net) best = { size = size, est = est, cost = cost, net = net };
  }
  if (best == null) {
    work.nogain++;
    return;
  }
  local gain = best.est.gain.tointeger();
  local fields = "town=" + town + " size=" + best.size.name + " cost=" + best.cost + " gain=" + gain
      + " delta=" + best.est.delta + " stations=" + best.est.stations + " groups=" + best.est.groups
      + " rivals=" + best.est.rivals + " pop=" + AITown.GetPopulation(town);
  if (best.net <= 0.0) {
    work.unprofitable++;
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=unprofitable " + fields);
    return;
  }
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (work.threshold == null) {
    /* Le controle d'admissibilite peut actualiser le cache de cadence AIR.
     * Le financement de la campagne ne reserve aucun capital supplementaire. */
    OpexStatueBestProjectCapital(ai._projects, ai._lines, cash);
    work.threshold = 0;
  }
  if (cash - best.cost < work.threshold) {
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=cost cash=" + cash + " threshold=" + work.threshold + " " + fields);
    return;
  }
  /* Ops de l'evaluation seule : la commande executee suspend le script. */
  if (work.mark != null) work.preActOps = OpexOpsMeasureEnd(work.mark);
  if (!AITown.PerformTownAction(town, best.size.action)) {
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=failed cash=" + cash + " " + fields);
    return;
  }
  work.launched++;
  if (DECISION_LOG) OpexDecide("PUB_CAMPAIGN", fields + " cash=" + cash + " threshold=" + work.threshold);
  work.threshold = null;
}

function OpexDispatchPubCampaignLoanFree(task, year)
{
  if (!OpexPubCampaignEnabled()) return false;
  if (this._pubCampaignWork == null) {
    local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    if (this._pubCampaignMonth == ym) return false;
    this._pubCampaignMonth = ym;
    local cashStop = PUB_CASH_STOP;
    ::PUB_CASH_STOP = false;
    if (cashStop) {
      if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=cash_stop");
      return true;
    }
    this._pubCampaignWork = OpexPubNewWork(this);
  }
  local work = this._pubCampaignWork;
  if (!OpexPubStep(this, work)) return true;
  this._pubCampaignWork = null;
  if (DECISION_LOG) OpexDecide("PUB_MONTH", "lines=" + work.lines.len() + " stations=" + work.stations.len() + " towns=" + work.nTowns + " near=" + work.near.len() + " launched=" + work.launched + " unprofitable=" + work.unprofitable + " nogain=" + work.nogain + " days=" + (AIDate.GetCurrentDate() - work.startDate) + " calls=" + work.calls + " steps=" + work.steps + " ops=" + work.ops + " max_call_ops=" + work.maxCall + " max_unit_ops=" + work.maxUnit[0] + "/" + work.maxUnit[1] + "/" + work.maxUnit[2] + " max_launch_ops=" + work.maxAct);
  return true;
}

function OpexStatueGetPendingRenewCostLoanFree(ai)
{
  if (ai == null || ai._lines == null || ai._lines.len() == 0 || ai._catalog == null) return 0;
  if (OPEX_AIR_RENEW_CASH_STOP) return 0;

  local candidates = [];
  local rank = 0;
  foreach (line in ai._lines) {
    if (!line) continue;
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

  candidates.sort(OpexAirRefreshOrder);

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

function OpexDispatchTownStatueLoanFree(task, year)
{
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  if (this._lastStatueMonth == ym) return false;
  this._lastStatueMonth = ym;

  local cashStop = STATUE_CASH_STOP_ACTIVE;
  ::STATUE_CASH_STOP_ACTIVE = false;
  if (cashStop) {
    if (DECISION_LOG) OpexDecide("V249_SKIP", "reason=cash_stop");
    return true;
  }

  /* Statues avec trois composantes de gain, seul mode depuis le 18/11 ; le mode 1 est retire. */
  local res = OpexStatueDispatchMarginal(this, ym, year);
  return res;
}

function OpexDispatchAirFleetRenewLoanFree(task, year)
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

  bestLine.vehicles.append(newPlane);
  for (local i = 0; i < bestLine.vehicles.len(); i++) {
    if (bestLine.vehicles[i] == bestVeh) {
      bestLine.vehicles.remove(i);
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

function OpexRailDensifyNetCashLoanFree()
{
  return AICompany.GetBankBalance(AICompany.COMPANY_SELF);
}

function OpexAirCadenceSumAllowsLoanFree(who, tileA, tileB, engine, lines)
{
  return true;
}

// Install once, before instantiation. Do not mask the real loan in AICompany.
::OpexCityFeederCentreReserve = OpexCityFeederCentreReserveLoanFree;
::OpexMailCashCheckWithLoan = OpexMailCashCheckWithoutLoan;
::OpexPubEvaluateTown = OpexPubEvaluateTownLoanFree;
OpexAI._dispatchPubCampaign <- OpexDispatchPubCampaignLoanFree;
::OpexStatueGetPendingRenewCost = OpexStatueGetPendingRenewCostLoanFree;
OpexAI._dispatchTownStatue <- OpexDispatchTownStatueLoanFree;
OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewLoanFree;
::OpexRailDensifyNetCash = OpexRailDensifyNetCashLoanFree;
::OpexAirCadenceSumAllows = OpexAirCadenceSumAllowsLoanFree;
