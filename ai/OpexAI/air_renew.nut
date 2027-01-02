// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Re-evaluate the aircraft fleet before placing replacement orders.
/* With air_renew_idle, reserve the cost of opening new lines before
 * renewing aircraft. A profitable replacement may still delay a line
 * that would make better use of the same capital.
 * The loan says nothing about that. Renewals are paid by the purse of
 * idle_cash.nut instead, with one month of operating costs kept, and wait while
 * the company saves for a better project. One line a month, the one of the best
 * plane, and all its planes worth it as far as the purse goes: one plane a
 * month was too slow, every line at once a burst (user, 21/12/2026). None in a
 * month whose passes stopped for lack of cash, as before.
 * No constant. Loaded once, before instantiation. */

function OpexDispatchAirFleetRenewRefresh(task, year)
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

  OpexDropFleetProjection(this, bestLine);
  bestLine.vehicles.append(newPlane);
  local paid = costs.GetCosts();
  OpexIdleSpent(paid);
  purse -= paid;
  /* Commands may suspend across a month boundary. Reserve completion too. */
  local completed = AIDate.GetCurrentDate();
  this._lastAirRenewalReviewMonth = AIDate.GetYear(completed) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(completed);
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
  delete this._vehiclesToRetire[newPlane];
  this._vehiclesToRetire.rawset(bestVeh, {
    lineId = bestLine.lineId, mandatory = true, startedDate = date, lastSendDate = date, attempts = 1
  });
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

OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewRefresh;
