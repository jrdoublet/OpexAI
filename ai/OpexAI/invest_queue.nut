// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* File d'investissement triee par rendement annuel par livre, net d'amortissement.
 * L'avion courrier est evalue par le deltaP d'OpexEstimVProject rapporte au
 * capital finance, corrige du rendement observe. Chaque renfort voyageurs
 * achetable lui oppose la marge n -> n+1 calculee par OpexAirMarginalNextPlane.
 * Le remboursement de l'emprunt reste prioritaire.
 *
 * Seul un conflit identique deux mois de suite peut lever la reservation.
 * Aucune ligne ni somme bloquee a restaurer apres Load. */
MAIL_QUEUE_DEFERRED <- null;

function OpexMailQueueYieldOnce(now, conflict)
{
  local month = AIDate.GetYear(now) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(now);
  if (MAIL_QUEUE_DEFERRED != null && MAIL_QUEUE_DEFERRED.month == month - 1 && MAIL_QUEUE_DEFERRED.conflict == conflict) {
    MAIL_QUEUE_DEFERRED = null;
    return false;
  }
  MAIL_QUEUE_DEFERRED = { month = month, conflict = conflict };
  return true;
}

/* Rendement annuel par livre engagee. */
function OpexMailQueueReturnPerPound(gainAnnual, capital)
{
  return capital > 0 ? gainAnnual.tofloat() / capital.tofloat() : 0.0;
}

/* Rendement realise des avions courrier restes en service toute l'annee civile precedente :
 * somme des (profit de l'annee - amortissement) / somme des prix d'achat ; n = appareils mesures.
 * Meme amortissement que le deltaP des candidats (prix / duree de vie de l'appareil). */
function OpexMailQueueObservedReturn(lines, now)
{
  local yearStart = AIDate.GetDate(AIDate.GetYear(now) - 1, 1, 1);
  local gain = 0.0;
  local capital = 0;
  local n = 0;
  foreach (line in lines) {
    if (!("mailPlanes" in line) || line.mailPlanes == null) continue;
    foreach (v in line.mailPlanes) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (now - AIVehicle.GetAge(v) > yearStart) continue; // exercice incomplet
      local engine = AIVehicle.GetEngineType(v);
      local price = AIEngine.GetPrice(engine);
      if (price <= 0) continue;
      gain += AIVehicle.GetProfitLastYear(v) - price.tofloat() / OpexAirPlaneLifeYears({ id = engine });
      capital += price;
      n++;
    }
  }
  return { n = n, ret = capital > 0 ? gain / capital : 0.0 };
}

/* Un renfort voyageurs est-il achetable maintenant ? Gardes non monetaires de task_air.nut :
 * delai AIR_FLEET_CADENCE_DAYS depuis la derniere extension et, sous la cible de flotte, une annee
 * pleine observee a profit positif, et jamais deux renforts sur la meme observation annuelle. */
function OpexMailQueuePaxBuyableNow(line, have, now)
{
  local lastDate = ("lastAirFleetDate" in line) ? line.lastAirFleetDate
      : (("buildDate" in line) ? line.buildDate : 0);
  if (lastDate > 0 && (now - lastDate) < AIR_FLEET_CADENCE_DAYS) return false;
  if (("targetAirPlanes" in line) && line.targetAirPlanes > have) {
    local year = AIDate.GetYear(now);
    // Meme raccourci 1 -> 2 que _resizeAirFleets. A defaut, garder la voie annuelle.
    if (have == 1 && !("lastAirFleetYear" in line)
        && (OPEX_AIR_FIRST_LIVE_GROWTH_YRS <= 0
            || year - OPEX_START_YEAR < OPEX_AIR_FIRST_LIVE_GROWTH_YRS)
        && OpexAirFirstLiveBalanced(line)) return true;
    return OpexAirFleetObservation(line, year) == null;
  }
  return true;
}

/* Deux estimations de meme poids : le modele de la ligne et le rendement
 * global de la flotte (deja pondere par le capital de chaque appareil). */
function OpexMailQueueCorrectedReturn(modelReturn, observed)
{
  // Un remplacement de crash reste possible, mais ne gagne aucune priorite par lissage.
  if (modelReturn <= 0 || observed.n == 0) return modelReturn;
  return (observed.ret + modelReturn) / 2;
}

/* Le calcul marginal ne chiffre qu'un renfort. Reprendre les refus C (postaux compris), Q
 * et le devis du hangar avant de lui attribuer une place et de la caisse. */
function OpexMailQueuePaxDemand(line, want, cap, lines, now, cash)
{
  if (want.have + OpexAirMailCount(line) >= cap || !OpexModeVehicleRoom("air", 1)
      || !OpexMailQueuePaxBuyableNow(line, want.have, now)) return null;
  if (!OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB,
      want.margin.engine, lines)) return null;
  local hangar = OpexAirMailHangar(line);
  if (hangar < 0) return null;
  local need = OpexAirReinforcementCost(line, hangar, want.margin.engine, want.price);
  if (need == null || need <= 0 || need > cash) return null;
  return { ret = OpexMailQueueReturnPerPound(want.margin.profit, need), cost = need,
      key = "pax|" + line.lineId + "|" + want.have + "|" + want.margin.engine };
}

/* A rendement egal proteger d'abord le plus gros decaissement.
 * L'identite departage les ex aequo independamment de l'ordre des lignes. */
function OpexMailQueueCompareReturn(a, b)
{
  if (a.ret != b.ret) return a.ret > b.ret ? -1 : 1;
  if (a.cost != b.cost) return a.cost > b.cost ? -1 : 1;
  return a.key < b.key ? -1 : (a.key > b.key ? 1 : 0);
}

/* Construire une fois les cumuls de la revue. Chaque candidat lit le
 * dernier cumul prioritaire sans refaire le tri ni les tests de plafond. */
function OpexMailQueueBuildCumul(demands, cash)
{
  demands.sort(OpexMailQueueCompareReturn);
  local queue = [{ aircraft = 0, full = false, key = "" }];
  local planes = 0;
  local aircraft = 0;
  local key = "";
  local full = false;
  foreach (d in demands) {
    if (d.cost > cash || full || !OpexModeVehicleRoom("air", planes + 1)) continue;
    planes++;
    full = !OpexModeVehicleRoom("air", planes + 1);
    cash -= d.cost;
    aircraft += d.cost;
    key += "/" + d.key;
    queue.append({ ret = d.ret, aircraft = aircraft, full = full, key = key });
  }
  return queue;
}

function OpexMailReserveByScan(queue, ret)
{
  local i = 1;
  while (i < queue.len() && queue[i].ret >= ret) i++;
  return queue[i - 1];
}

function OpexMailCashCheckWithLoan(cand, cash, queue, loan, observed)
{
  cand.mailReturnPerPound <- OpexMailQueueCorrectedReturn(OpexMailQueueReturnPerPound(cand.deltaP, cand.finance), observed);
  cand.aircraftReservePounds <- 0;
  cand.competingAircraftKey <- null;
  if (cash < cand.finance) return "cash";
  local reserve = OpexMailReserveByScan(queue, cand.mailReturnPerPound);
  cand.aircraftReservePounds = reserve.aircraft;
  if (loan > 0 && cash - cand.aircraftReservePounds - loan - LOAN_REPAY_FLOOR < cand.finance) return "loan_first";
  if (reserve.full || cash - cand.aircraftReservePounds < cand.finance) {
    cand.competingAircraftKey = reserve.key;
    return reserve.full ? "fleet_limit" : "pax_cash";
  }
  return "";
}

function OpexMailQueueEntryKey(cand)
{
  return "mail|" + cand.line.lineId + "|" + cand.line.mailPlanes.len() + "|" + cand.engine + "|" + cand.rank;
}

/* Conserver le classement postal apres filtrage de caisse. */
function OpexMailQueueChooseNext(ai, now, adds, pax)
{
  if (adds.len() == 0) return null;
  local cash = OpexAvailableCapital();
  local observed = OpexMailQueueObservedReturn(ai._lines, now);
  local loan = AICompany.GetLoanAmount();
  local queue = OpexMailQueueBuildCumul(pax, cash);
  local best = null;
  local deferred = null;
  foreach (cand in adds) {
    local reason = OpexMailCashCheckWithLoan(cand, cash, queue, loan, observed);
    if (DECISION_LOG) cand.mailFundingReason <- reason;
    if (reason != "") {
      if (cand.competingAircraftKey != null && OpexAirMailBetter(deferred, cand.rank, cand.score)) deferred = cand;
      continue;
    }
    if (OpexAirMailBetter(best, cand.rank, cand.score)) best = cand;
  }
  if (best == null && deferred != null &&
      !OpexMailQueueYieldOnce(now, OpexMailQueueEntryKey(deferred) + deferred.competingAircraftKey)) best = deferred;
  if (DECISION_LOG) {
    foreach (cand in adds) {
      if (cand == best || cand.mailFundingReason == "") continue;
      OpexAirMailLog("skip", cand.line, cand.engine, cand.waitingA, cand.waitingB,
          cand.cap, cand.deltaP, cand.mailFundingReason, " cash=" + cash + " pax_need=" + cand.aircraftReservePounds + " loan=" + loan
          + " need=" + cand.finance + " mail_return_per_pound=" + cand.mailReturnPerPound + " mail_return_samples=" + observed.n + " mail_return_line=0");
    }
  }
  return best;
}

/* Revue mensuelle : vente d'un postal deficitaire, puis meilleur ajout
 * sur le surplus que les soutes existantes ne peuvent pas emporter. */
function OpexAirMailReview(owner, catalog, mail, now)
{
  local cache = {};
  local routesIndex = null;
  local adds = [];
  local paxDemands = [];
  local kDec = OpexComputeDiscountFactor().K_dec;
  local cash = OpexAvailableCapital();
  local monthDays = OpexEstimDaysPerMonth();
  foreach (line in owner._lines) {
    if (!("mode" in line) || line.mode != "air") continue;
    local cap = -1;
    if (routesIndex == null) routesIndex = OpexAirBuildRoutesIndex(owner._lines);
    local paxWant = OpexAirMailDirectPaxWant(line, catalog, routesIndex);
    if (paxWant.count > 0) {
      cap = OpexAirCadenceCap(line, catalog, owner._lines, routesIndex);
      // Le besoin de creneaux reste entier, meme si le paiement doit attendre.
      local demand = OpexMailQueuePaxDemand(line, paxWant, cap, owner._lines, now, cash);
      if (demand != null) paxDemands.append(demand);
    }
    if (OpexAirMailInitLine(line)) continue;
    OpexAirMailPurge(line);
    if (!OpexAirMailLineEligible(line)) continue;
    local loser = OpexAirMailWorstLoser(line, now);
    if (loser != null) {
      OpexAirMailStartAction(line, "sell", loser.vehicle, now,
          OpexAirMailRoundTrip(line, AIVehicle.GetEngineType(loser.vehicle), cache));
      OpexAirMailLog("sell", line, AIVehicle.GetEngineType(loser.vehicle), -1, -1,
          AIVehicle.GetCapacity(loser.vehicle, mail), loser.profit, "loss_last_year");
      return;
    }
    local pax = OpexAirMailLivePax(line);
    if (pax.len() == 0) continue;
    local sidA = AIStation.GetStationID(line.stationA);
    local sidB = AIStation.GetStationID(line.stationB);
    local waitingA = OpexAirMailWaiting(sidA, sidB, mail);
    local waitingB = OpexAirMailWaiting(sidB, sidA, mail);
    local hangar = OpexAirMailHangar(line);
    if (hangar < 0) continue;
    local residualA = -1.0; // surplus mensuel, calcule au premier besoin
    local residualB = -1.0;
    if (cap < 0) cap = OpexAirCadenceCap(line, catalog, owner._lines, routesIndex);
    local used = paxWant.have + line.mailPlanes.len();
    if (used < cap && used + paxWant.count >= cap) {
      /* Reserver le creneau au renfort voyageurs si le stock ou la cible de flotte le justifient. */
      OpexAirMailLog("skip", line, -1, waitingA, waitingB, -1, 0, "pax_slot",
          " pax_want=" + paxWant.count + " slots=" + (cap - used));
    } else if (used < cap) {
      local noSurplusLogged = false;
      foreach (engine in OpexAirMailEngines(line, catalog, mail, hangar)) {
        local replace = line.airMailReplace > 0;
        local trip = OpexAirMailRoundTrip(line, engine.id, cache);
        if (trip <= 0.0) continue;
        if (residualA < 0.0) {
          residualA = OpexAirMailResidual(owner, line, "A", mail, waitingA, cache);
          residualB = OpexAirMailResidual(owner, line, "B", mail, waitingB, cache);
        }
        /* Une soute pleine a chaque passage aux deux bouts, sur le seul surplus. */
        local perTripA = (residualA * trip / monthDays).tointeger();
        local perTripB = (residualB * trip / monthDays).tointeger();
        if (!replace && (perTripA < engine.cap || perTripB < engine.cap)) {
          if (!noSurplusLogged)
            OpexAirMailLog("skip", line, engine.id, waitingA, waitingB, engine.cap, 0, "no_surplus",
                " surplus_a=" + perTripA + " surplus_b=" + perTripB);
          noSurplusLogged = true;
          continue;
        }
        local price = OpexAirMailTestBuildCost(hangar, engine.id, mail);
        if (price <= 0) continue;
        local revenue = OpexAirMailRevenue(line, engine.id, engine.cap, mail, residualA, residualB, cache);
        local project = OpexEstimVProject("air_mail", revenue, AIEngine.GetRunningCost(engine.id),
            price / OpexAirPlaneLifeYears({ id = engine.id }), price, kDec);
        if (!replace && (project.deltaP <= 0 || project.score <= 0)) {
          OpexAirMailLog("skip", line, engine.id, waitingA, waitingB, engine.cap, project.deltaP, "model");
          continue;
        }
        /* Un remplacement de crash passe avant toute croissance (rang, puis score). */
        adds.append({ line = line, engine = engine.id, cap = engine.cap, hangar = hangar,
            rank = replace ? 1 : 0, score = project.score, deltaP = project.deltaP,
            waitingA = waitingA, waitingB = waitingB,
            finance = OpexEstimFinanceCapital("fleet", price, 0, true) });
      }
    }
  }
  local best = OpexMailQueueChooseNext(owner, now, adds, paxDemands);
  if (best == null) return;
  local result = OpexAirMailAdd(best.line, best, mail);
  if (result == "ok" || result == "crash_replace")
    OpexAirCadenceSumNote(best.line, best.engine, owner._lines);
  OpexAirMailLog(result == "ok" || result == "crash_replace" ? "add" : "skip", best.line, best.engine,
      best.waitingA, best.waitingB, best.cap, best.deltaP, result);
}
