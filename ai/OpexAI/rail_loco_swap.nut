// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Journal (DECISION_LOG) : etape la plus avancee atteinte par une revue sans
 * candidat, rangs ordinaux dans l'ordre d'evaluation (motif why=). */
OPEX_RAIL_LOCO_SWAP_WHY <- { skipped = 0, consist = 1, young = 2, no_revenue = 3, station = 4,
    industry = 5, flow = 6, cur_revenue = 7, no_faster = 8, delta_p = 9 };

function OpexRailLocoSwapWhy(diag, why)
{
  local rank = OPEX_RAIL_LOCO_SWAP_WHY[why];
  if (rank > diag.rank) {
    diag.rank = rank;
    diag.why = why;
  }
}

/* Motif delta_p : garde le projet le moins mauvais (plus grand deltaP). */
function OpexRailLocoSwapWhyProject(diag, project, engine)
{
  OpexRailLocoSwapWhy(diag, "delta_p");
  if (diag.project == null || project.deltaP > diag.project.deltaP) {
    diag.project = project;
    diag.engine = engine;
  }
}

function OpexRailLocoSwapConsistInfo(line, vehicle)
{
  local engine = AIVehicle.GetEngineType(vehicle);
  local number = AIVehicle.GetNumWagons(vehicle) - 1;
  if (AIEngine.GetCapacity(engine) > 0 || number < 1) return null;
  local weight = 0;
  local speed = 0;
  local primary = null;
  for (local index = 1; index <= number; index++) {
    local wid = AIVehicle.GetWagonEngineType(vehicle, index);
    if (!AIEngine.IsWagon(wid)) return null;
    weight += AIEngine.GetWeight(wid);
    local limit = AIEngine.GetMaxSpeed(wid);
    if (limit > 0 && (speed == 0 || limit < speed)) speed = limit;
    if (primary == null || AIEngine.GetCargoType(wid) == line.cargo)
      primary = { id = wid, capacity = AIEngine.GetCapacity(wid) };
  }
  // La capacite de la rame par cargo inclut les refits effectifs.
  local capacities = {};
  local cargos = AICargoList();
  for (local c = cargos.Begin(); !cargos.IsEnd(); c = cargos.Next()) {
    local capacity = AIVehicle.GetCapacity(vehicle, c);
    if (capacity <= 0) continue;
    capacities.rawset(c, capacity);
    local loadWeight = AICargo.GetWeight(c, capacity);
    if (AICargo.IsFreight(c)) loadWeight *= AIGameSettings.GetValue("vehicle.freight_trains");
    weight += loadWeight;
  }
  if (capacities.len() == 0) return null;
  return { oldEngine = engine, numWagons = number, capacities = capacities,
      totalWagonWeight = weight, minWagonSpeed = speed, primaryWagon = primary };
}

function OpexRailLocoSwapMonthlyByCargo(line, vehicle, info, state, diag = null)
{
  local date = AIDate.GetCurrentDate();
  local realRevenue = AIVehicle.GetProfitLastYear(vehicle) + AIVehicle.GetRunningCost(vehicle);
  // Condition (age OU revenu) scindee pour le motif du journal, resultat identique.
  if (date - AIVehicle.GetAge(vehicle) > AIDate.GetDate(AIDate.GetYear(date) - 1, 1, 1)) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "young");
    return null;
  }
  if (realRevenue <= 0) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "no_revenue");
    return null;
  }
  local a = AIStation.GetStationID(line.stationA);
  local b = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "station");
    return null;
  }
  local count = 0;
  foreach (v in line.vehicles) if (AIVehicle.IsValidVehicle(v)) count++;
  if (count == 0) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "flow");
    return null;
  }
  local pax = line.kind == "pax";
  // Industrie d'origine par son emplacement exact, gardee sur la ligne (rail_fill.nut).
  local industry = pax ? -1 : OpexRailGrowIndustry(line);
  if (!pax && !AIIndustry.IsValidIndustry(industry)) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "industry");
    return null;
  }
  local monthly = {};
  local totalCapacity = 0;
  foreach (capacity in info.capacities) totalCapacity += capacity;
  foreach (c, capacity in info.capacities) {
    local rating = AIStation.GetCargoRating(a, c);
    local waiting = AIStation.GetCargoWaiting(a, c);
    local flow = 0.0;
    if (pax) {
      local other = AIStation.GetCargoRating(b, c);
      if (other < rating) rating = other;
      waiting += AIStation.GetCargoWaiting(b, c);
      if (("srcTown" in line) && ("dstTown" in line) && AITown.IsValidTown(line.srcTown)
          && AITown.IsValidTown(line.dstTown)) {
        local production = AITown.GetLastMonthProduction(line.srcTown, c) + AITown.GetLastMonthProduction(line.dstTown, c);
        local share = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
        flow = production * share / 100.0 * rating / (100.0 * count);
      } else if (c == line.cargo && state.annualDays > 0 && state.annualDelivered > 0) {
        flow = state.annualDelivered * 365.0 / state.annualDays / (12 * count);
      } else {
        // Au meilleur tarif, minimum d'unites pour la part de revenu de ce cargo.
        local income = AICargo.GetCargoIncome(c, line.distance, 1);
        if (income <= 0) {
          if (diag != null) OpexRailLocoSwapWhy(diag, "flow");
          return null;
        }
        flow = realRevenue.tofloat() * capacity / totalCapacity / (12 * income);
      }
    } else {
      local stations = AIIndustry.GetAmountOfStationsAround(industry);
      flow = AIIndustry.GetLastMonthProduction(industry, c) * rating / (100.0 * count * (stations > 0 ? stations : 1));
    }
    if (rating < 0) {
      if (diag != null) OpexRailLocoSwapWhy(diag, "flow");
      return null;
    }
    // Comme V257 : stock amorti sur un an et partage entre les rames de la ligne.
    monthly.rawset(c, { flow = flow + waiting / (12.0 * count), rating = rating });
  }
  return monthly;
}

function OpexRailLocoSwapRevenue(line, loco, info, monthly, serviceSpeed, wagonLimits)
{
  local wagon = { id = info.primaryWagon.id, speed = wagonLimits ? info.minWagonSpeed : 0,
      fullWeight = info.totalWagonWeight.tofloat() / info.numWagons };
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(loco, wagon, info.numWagons, distance);
  local steep = OpexRailGradeSteepness();
  if (speed <= 0 || (steep > 0 && OpexRailGradeCruise(loco, wagon, info.numWagons, steep) <= 0)) return null;
  // 0.036 tuile/jour par km/h : conversion de docs/mecanique_jeu.md section 2 (catalog.nut, OpexV257Plan).
  local days = distance / (0.036 * speed);
  if (days < 1) days = 1.0;
  local dwell = OpexRailStationDwellDays(info.primaryWagon);
  local trips = OpexLoadedTripsPerMonth(days + dwell, 2 * days + dwell, line.kind == "pax");
  local lastSpeed = OpexLocoReplaceConsistSpeed(loco, wagon, wagonLimits);
  local revenue = 0.0;
  foreach (c, capacity in info.capacities) {
    local captured = OpexLocoReplaceCapturedMonthly(monthly[c].flow, monthly[c].rating, serviceSpeed, lastSpeed);
    local carried = capacity * trips;
    if (captured < carried) carried = captured;
    revenue += 12 * carried * AICargo.GetCargoIncome(c, line.distance, OpexCeilDiv(days, 1));
  }
  return { revenue = revenue, effectiveSpeed = speed, days = days };
}

function OpexRailLocoSwapEvaluate(line, vehicle, loco, info, monthly, cur, serviceSpeed, limits, kDec, diag = null)
{
  if (cur == null || cur.revenue <= 0) return null;
  local nxt = OpexRailLocoSwapRevenue(line, loco, info, monthly, serviceSpeed, limits);
  if (nxt == null || nxt.effectiveSpeed <= cur.effectiveSpeed) return null;
  local running = AIVehicle.GetRunningCost(vehicle);
  local deltaR = (AIVehicle.GetProfitLastYear(vehicle) + running) * (nxt.revenue / cur.revenue - 1.0);
  // OpenTTD 15.3 ScriptVehicle::GetCurrentValue reads the head vehicle's value; wagons are separate.
  local sale = AIVehicle.GetCurrentValue(vehicle);
  local deltaC = loco.price - (sale > 0 ? sale : 0);
  if (deltaC < 0) deltaC = 0;
  local life = AIEngine.GetMaxAge(loco.id) / 365.0;
  if (life <= 0) return null;
  local project = OpexEstimVProject("rail", deltaR, loco.runningCost - AIEngine.GetRunningCost(info.oldEngine), deltaC / life, deltaC, kDec, null, line.distance);
  if (diag != null && project != null && (project.deltaP <= 0 || project.score <= 0))
    OpexRailLocoSwapWhyProject(diag, project, loco.id);
  return project != null && project.deltaP > 0 && project.score > 0 ? project : null;
}

function OpexRailLocoSwapBestLoco(owner, line, vehicle, state, railType, kDec, onlyEngine = -1, diag = null)
{
  local info = OpexRailLocoSwapConsistInfo(line, vehicle);
  if (info == null) {
    if (diag != null) OpexRailLocoSwapWhy(diag, "consist");
    return null;
  }
  local monthly = OpexRailLocoSwapMonthlyByCargo(line, vehicle, info, state, diag);
  if (monthly == null) return null;
  local old = OpexLocoReplaceBuildSpec(info.oldEngine, line.cargo, false);
  local limits = OpexLocoReplaceWagonSpeedLimit();
  local serviceSpeed = OpexLocoReplaceConsistSpeed(old, { speed = info.minWagonSpeed }, limits);
  local cur = OpexRailLocoSwapRevenue(line, old, info, monthly, serviceSpeed, limits);
  /* Revenu courant positif : faute de locomotive plus rapide, le motif reste no_faster
   * (liste vide, nxt null, vitesse non superieure, duree de vie nulle). */
  if (diag != null) OpexRailLocoSwapWhy(diag, (cur == null || cur.revenue <= 0) ? "cur_revenue" : "no_faster");
  local locos = [];
  if (onlyEngine >= 0) locos.append(OpexLocoReplaceBuildSpec(onlyEngine, line.cargo, false));
  else if (owner._catalog.railType == railType) locos = owner._catalog.railLocos;
  else {
    local engines = AIEngineList(AIVehicle.VT_RAIL);
    for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
      if (!AIEngine.IsWagon(e) && AIEngine.IsBuildable(e) && AIEngine.CanRunOnRail(e, railType)
          && AIEngine.HasPowerOnRail(e, railType) && AIEngine.GetCapacity(e) <= 0
          && AIEngine.GetPower(e) > 0 && AIEngine.GetMaxSpeed(e) > 0 && AIEngine.GetMaxTractiveEffort(e) > 0)
        locos.append(OpexLocoReplaceBuildSpec(e, line.cargo, false));
    }
  }
  local best = null;
  foreach (loco in locos) {
    if (loco.id == old.id || AIEngine.GetCapacity(loco.id) > 0 || !AIEngine.IsBuildable(loco.id)) continue;
    local project = OpexRailLocoSwapEvaluate(line, vehicle, loco, info, monthly, cur, serviceSpeed, limits, kDec, diag);
    if (project != null && (best == null || project.score > best.score))
      best = { score = project.score, engine = loco.id, current = old.id, vehicle = vehicle, oldWagons = info.numWagons };
  }
  return best;
}

function OpexRailLocoSwapLog(lineId, old, engine, ok, reason)
{
  if (DECISION_LOG) OpexDecide("RAIL_LOCO_SWAP", "line=" + lineId + " old=" + old
      + " new=" + engine + " ok=" + ok + " reason=" + reason);
}

/* Le capital immobilise est le prix de la neuve moins la revente de l'ancienne tete
 * (15.3 GetCurrentValue lit la seule tete). La neuve est achetee avant la vente de
 * l'ancienne : le solde doit aussi couvrir le prix brut. */
function OpexRailLocoSwapFunded(engine, vehicle)
{
  local price = AIEngine.GetPrice(engine);
  local sale = AIVehicle.IsValidVehicle(vehicle) ? AIVehicle.GetCurrentValue(vehicle) : 0;
  local net = price - (sale > 0 ? sale : 0);
  if (net < 0) net = 0;
  local balance = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  return balance >= price && balance >= OpexEstimFinanceCapital("rail", net, 0, true);
}

function OpexRailLocoSwapReview(owner, line, state, date, force)
{
  if (!SAVE_FULL_STATE
      || owner._railExpansion != null || OpexRailGrowBusy(owner) || owner._locoReplacePending != null
      || (("scrapping" in line) && line.scrapping) || !("depot" in line) || !AIRail.IsRailDepotTile(line.depot)
      || !("vehicles" in line) || line.vehicles == null || (!force && date < state.nextDate)) return;
  state.nextDate = AIDate.GetDate(AIDate.GetYear(date) + 1, AIDate.GetMonth(date), 1) + AIDate.GetDayOfMonth(date) - 1;
  local railType = AIRail.GetRailType(line.depot);
  local kDec = OpexComputeDiscountFactor().K_dec;
  local best = null;
  // Motif d'une revue sans candidat, tenu seulement sous DECISION_LOG.
  local diag = DECISION_LOG ? { rank = OPEX_RAIL_LOCO_SWAP_WHY.skipped, why = "skipped", project = null, engine = -1 } : null;
  foreach (vehicle in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle)) continue;
    if ((!AIVehicle.IsStoppedInDepot(vehicle) && AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT))
        || (owner._vehiclesToRetire != null && vehicle in owner._vehiclesToRetire)) continue;
    local candidate = OpexRailLocoSwapBestLoco(owner, line, vehicle, state, railType, kDec, -1, diag);
    if (candidate != null && (best == null || candidate.score > best.score)) best = candidate;
  }
  if (best == null) {
    local why = "";
    if (diag != null) {
      why = " why=" + diag.why;
      if (diag.project != null)
        why += " deltaP=" + diag.project.deltaP.tointeger() + " deltaR=" + diag.project.deltaR.tointeger()
            + " deltaE=" + diag.project.deltaE.tointeger() + " deltaA=" + diag.project.deltaA.tointeger()
            + " engine=" + diag.engine;
    }
    OpexRailLocoSwapLog(line.lineId, -1, -1, 0, "no_candidate" + why);
    return;
  }
  /* rail_lost_guard bit 1 : comme V257, pas de rame neuve sur une ligne a train perdu. */
  if (OpexRailLineLostBlocked(line, "loco_swap")) {
    OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 0, "lost_guard");
    return;
  }
  if (!OpexRailLocoSwapFunded(best.engine, best.vehicle)) {
    OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 0, "cash");
    return;
  }
  owner._locoReplacePending = { locoSwap = true, phase = "depot", lineId = line.lineId, vehicle = best.vehicle,
      current = best.current, engine = best.engine, oldWagons = best.oldWagons, deadline = state.nextDate,
      newVehicle = -1, order = AIOrder.ResolveOrderPosition(best.vehicle, AIOrder.ORDER_CURRENT) };
  owner._locoReplacePendingLine = line;
  /* v233l_loop_service bit 1 : meme envoi que V257 (OpexV257LoopSend), seul un depot
   * de la boucle est accepte ; sinon l'envoi est annule et retente chaque jour. */
  local loopSend = OpexLocoReplaceSendAsks(line)
      && !AIVehicle.IsStoppedInDepot(best.vehicle);
  local loopOutcome = loopSend ? OpexLocoReplaceLoopSend(line, best.vehicle, state.nextDate - date, "loco_swap") : "";
  if (loopSend ? loopOutcome == "failed"
      : (!AIVehicle.IsStoppedInDepot(best.vehicle) && !AIVehicle.SendVehicleToDepot(best.vehicle))) {
    OpexRailLocoSwapEnd(owner, owner._locoReplacePending, false, "depot_send_failed");
  } else if (loopOutcome == "deferred") {
    owner._locoReplacePending.loopDeferred <- 1;
    owner._locoReplacePending.loopTry <- date;
    OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 1, "loop_deferred");
  } else OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 1, "depot");
}

function OpexRailLocoSwapEnd(owner, p, ok, reason)
{
  owner._locoReplacePending = null;
  owner._locoReplacePendingLine = null;
  OpexRailLocoSwapLog(p.lineId, p.current, p.engine, ok ? 1 : 0, reason);
}

function OpexRailLocoSwapRollback(owner, p, reason)
{
  p.rawset("reason", reason);
  p.phase = "resume";
  local old = p.vehicle;
  local fresh = p.newVehicle;
  if (AIVehicle.IsValidVehicle(fresh)) {
    if (!AIVehicle.IsStoppedInDepot(fresh)) return;
    // Si la rame initiale est intacte, aucun wagon ne doit etre deplace.
    local intact = AIVehicle.IsValidVehicle(old) && AIVehicle.GetNumWagons(old) == 1 + p.oldWagons;
    if (!intact && AIVehicle.GetNumWagons(fresh) > 1) {
      if (!AIVehicle.IsValidVehicle(old) || !AIVehicle.IsStoppedInDepot(old)
          || !AIVehicle.MoveWagonChain(fresh, 1, old, 0)) return;
    }
    if (!intact && AIVehicle.GetNumWagons(fresh) != 1) return;
    OpexLocoReplaceDiscardTrain(owner, fresh);
    p.newVehicle = -1;
  }
  // Relance commune a V257 : depuis un depot de boucle, vers la gare en aval.
  if (AIVehicle.IsValidVehicle(old) && AIVehicle.IsStoppedInDepot(old)
      && !OpexLocoReplaceRestartTrain(owner._locoReplacePendingLine, old, AIDate.GetCurrentDate() >= p.deadline)) return;
  OpexRailLocoSwapEnd(owner, p, false, reason);
}

function OpexRailLocoSwapAdopt(owner, p, line)
{
  p.phase = "started";
  if (line != null) {
    for (local index = 0; index < line.vehicles.len(); index++)
      if (line.vehicles[index] == p.vehicle) line.vehicles[index] = p.newVehicle;
    if (!OpexWaterContains(line.vehicles, p.newVehicle)) line.vehicles.append(p.newVehicle);
    line.loco = OpexLocoReplaceBuildSpec(p.engine, line.cargo, false);
    OpexSaveProjectionInvalidate(owner, line);
  }
  if (AIVehicle.IsValidVehicle(p.vehicle) && AIVehicle.IsStoppedInDepot(p.vehicle)
      && AIVehicle.GetNumWagons(p.vehicle) == 1) OpexLocoReplaceDiscardTrain(owner, p.vehicle);
  OpexRailLocoSwapEnd(owner, p, true, "started");
}

function OpexRailLocoSwapFinish(owner, p, line)
{
  local fresh = p.newVehicle;
  if (line == null || AIVehicle.GetNumWagons(fresh) != 1 + p.oldWagons
      || AIVehicle.GetLength(fresh) > OpexRailGrowMaxTrainLength(line) * 16) {
    OpexRailLocoSwapRollback(owner, p, "consist");
    return;
  }
  local ordered = line.vehicles.len() > 1 ? AIOrder.ShareOrders(fresh, p.vehicle) : AIOrder.CopyOrders(fresh, p.vehicle);
  /* Comme la fin de _locoReplaceStep : nee a un depot de boucle, la rame part vers
   * la gare en aval de ce depot, jamais sur un ordre atteint a contresens. */
  local order = p.order;
  local depot = ("depot" in p) ? p.depot : AIVehicle.GetLocation(fresh);
  if (ordered && (OpexLongGoodsLoopDepot(line) != line.depot
      || (OpexLongGoodsIsLoopLine(line) && OpexLongGoodsIsLoopDepot(line, depot)))) {
    order = OpexRailLoopDownstreamOrder(line, fresh, depot);
    if (DECISION_LOG)
      OpexLongGoodsLog("LOOP_ORDER", "line=" + line.lineId + " phase=loco_swap vehicle=" + fresh
          + " depot=" + depot + " old_order=" + p.order + " order=" + order);
    if (order < 0) {
      OpexRailLocoSwapRollback(owner, p, "loop_order_missing");
      return;
    }
  }
  if (!ordered || (AIOrder.ResolveOrderPosition(fresh, AIOrder.ORDER_CURRENT) != order
      && !AIOrder.SkipToOrder(fresh, order))) {
    OpexRailLocoSwapRollback(owner, p, "orders");
    return;
  }
  if (!AIVehicle.StartStopVehicle(fresh)) {
    OpexRailLocoSwapRollback(owner, p, "start");
    return;
  }
  OpexRailLocoSwapAdopt(owner, p, line);
}

function OpexRailLocoSwapReconcile(owner, p, line)
{
  if (p.phase == "depot") return;
  if (p.phase == "resume") {
    OpexRailLocoSwapRollback(owner, p, p.reason);
    return;
  }
  // Une sauvegarde pendant BuildVehicle peut preceder le retour de l'ID.
  if (p.phase == "building" && p.newVehicle < 0) {
    local vehicles = AIVehicleList();
    for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) {
      if (AIVehicle.GetLocation(v) == p.depot && AIVehicle.IsStoppedInDepot(v)
          && AIVehicle.GetEngineType(v) == p.engine && !OpexWaterContains(p.before, v)) {
        p.newVehicle = v;
        break;
      }
    }
  }
  if (AIVehicle.IsValidVehicle(p.newVehicle)) {
    if (p.phase == "started" || !AIVehicle.IsStoppedInDepot(p.newVehicle)) {
      OpexRailLocoSwapAdopt(owner, p, line);
      return;
    }
    if (AIVehicle.GetNumWagons(p.newVehicle) == 1 + p.oldWagons) {
      OpexRailLocoSwapFinish(owner, p, line);
      return;
    }
  }
  OpexRailLocoSwapRollback(owner, p, "interrupted");
}

function OpexRailLocoSwapReplaceStep(owner, p, line)
{
  if (p.phase != "depot") {
    OpexRailLocoSwapReconcile(owner, p, line);
    return;
  }
  local old = p.vehicle;
  if (!AIVehicle.IsValidVehicle(old)) {
    OpexRailLocoSwapEnd(owner, p, false, "missing");
    return;
  }
  if (!AIVehicle.IsStoppedInDepot(old)) {
    /* v233l_loop_service bit 1 : reprise de l'envoi differe, un essai par jour (V257). */
    if (("loopDeferred" in p) && p.loopDeferred == 1) {
      if (AIDate.GetCurrentDate() >= p.deadline) {
        OpexRailLocoSwapEnd(owner, p, false, "loop_depot_timeout");
      } else if (line != null && AIDate.GetCurrentDate() > p.loopTry) {
        p.loopTry = AIDate.GetCurrentDate();
        if (OpexLocoReplaceLoopSend(line, old, p.deadline - p.loopTry, "loco_swap") == "sent") {
          p.loopDeferred = 0;
          OpexRailLocoSwapLog(p.lineId, p.current, p.engine, 1, "depot");
        }
      }
      return;
    }
    if (AIDate.GetCurrentDate() >= p.deadline) {
      /* Second appel : annulation ; ligne convertie : seulement un arret au depot
       * (rail_double_link.nut, OpexRailDoubleLinkCancel). */
      if (AIOrder.IsGotoDepotOrder(old, AIOrder.ORDER_CURRENT)) OpexRailDoubleLinkCancel(line, old, "loco_swap_timeout");
      OpexRailLocoSwapEnd(owner, p, false, "timeout");
    }
    return;
  }
  local depot = AIVehicle.GetLocation(old);
  /* Les wagons ne changent pas de depot : la ou V257 rachete au depot de la ligne,
   * l'echange renonce et la rame d'origine repart intacte. */
  if (line != null && OpexLongGoodsLoopDepot(line) != line.depot
      && depot != OpexLongGoodsLoopDepot(line)) {
    OpexRailLocoSwapRollback(owner, p, "loop_depot");
    return;
  }
  if (line != null && !OpexRailLineOwnsDepot(line, depot)) {
    OpexRailLocoSwapRollback(owner, p, "foreign_depot");
    return;
  }
  if (line != null && OpexRailLineLostBlocked(line, "loco_swap")) {
    OpexRailLocoSwapRollback(owner, p, "lost_guard");
    return;
  }
  if (line == null || (("scrapping" in line) && line.scrapping)
      || !OpexWaterContains(line.vehicles, old) || AIVehicle.GetEngineType(old) != p.current
      || AIVehicle.GetNumWagons(old) != 1 + p.oldWagons || !AIRail.IsRailDepotTile(depot)
      || !AIEngine.IsBuildable(p.engine) || !AIEngine.HasPowerOnRail(p.engine, AIRail.GetRailType(depot))
      || !OpexRailLocoSwapFunded(p.engine, old) || !(p.lineId in owner._locoReplaceStates)
      || OpexRailLocoSwapBestLoco(owner, line, old, owner._locoReplaceStates[p.lineId], AIRail.GetRailType(depot),
          OpexComputeDiscountFactor().K_dec, p.engine) == null) {
    OpexRailLocoSwapRollback(owner, p, "depot_recheck");
    return;
  }
  p.rawset("depot", depot);
  p.rawset("before", []);
  local vehicles = AIVehicleList();
  for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next())
    if (AIVehicle.GetLocation(v) == depot) p.before.append(v);
  p.phase = "building";
  p.newVehicle = AIVehicle.BuildVehicle(depot, p.engine);
  if (!AIVehicle.IsValidVehicle(p.newVehicle)) {
    OpexRailLocoSwapRollback(owner, p, "build");
    return;
  }
  if (AIVehicle.GetNumWagons(p.newVehicle) != 1 || !AIVehicle.MoveWagonChain(old, 1, p.newVehicle, 0)) {
    OpexRailLocoSwapRollback(owner, p, "move");
    return;
  }
  OpexRailLocoSwapFinish(owner, p, line);
}
