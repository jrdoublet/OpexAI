// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// L'ajout d'un evitement conserve la locomotive, ses ordres et son chargement.
function OpexCoachPending(owner)
{
  return OpexRailGrowBusy(owner) && ("coach" in owner._trainGrowthState.pending);
}

function OpexCoachLog(p, after, reason)
{
  if (!DECISION_LOG) return;
  OpexDiagLog("RAIL_COACH line=" + p.lineId + " train=" + p.vehicle + " cargo=" + p.cargo
      + " before=" + p.before + " after=" + after + " demand_a=" + p.a + " demand_b=" + p.b
      + " marginal_profit=" + p.profit + " reason=" + reason);
}

function OpexCoachLimit(owner, line)
{
  local limit = OpexRailGrowMaxTrainLength(line);
  local state = owner._trainGrowthState;
  if (state != null && ("loops" in state) && line.lineId in state.loops) {
    local loop = state.loops[line.lineId];
    // Un ancien plan ne certifie aucune longueur pour une rame allongee.
    if (!("clearTiles" in loop)) return 0;
    limit = min(limit, loop.clearTiles);
  }
  return limit;
}

// Sans exercice complet, valoriser les places existantes pleines aux deux bouts.
function OpexCoachEarlyLoss(train, lostShare, oldFare, oldCycle)
{
  return lostShare * 2 * oldFare * (365.0 / oldCycle);
}

function OpexCoachQuote(owner, line, p, sample, date)
{
  local train = p.vehicle;
  local id = p.coach;
  local n = AIVehicle.GetNumWagons(train) - 1;
  local limit = OpexCoachLimit(owner, line);
  // Une voiture nominale occupe une demi-tuile (8/16).
  if (AIVehicle.GetLength(train) + 8 > 16 * limit || n != p.before || n < 1 || n + 1 > OpexRailNominalMaxWagons(limit))
    return "length";
  if (!AIEngine.IsBuildable(id) || AIEngine.GetCargoType(id) != p.cargo
      || !AIEngine.CanRunOnRail(id, AIRail.GetRailType(line.depot))) return "equipment";
  local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(train), p.cargo, false);
  local wagon = OpexLocoReplaceBuildSpec(id, p.cargo, true);
  if (wagon.capacity <= 0 || loco.speed <= 0 || loco.power <= 0) return "equipment";
  // Le modele du catalogue attend un wagon moyen. Conserver la masse totale
  // chargee et la vitesse limite la plus basse, y compris sur une rame mixte.
  local addedMass = wagon.fullWeight;
  local mass = 0;
  local capacities = {};
  local oldDwell = 0.0;
  local limitSpeed = 0;
  for (local i = 1; i <= n; i++) {
    local part = AIVehicle.GetWagonEngineType(train, i);
    local cargo = AIEngine.GetCargoType(part);
    if (!AIEngine.IsWagon(part) || !AICargo.IsValidCargo(cargo)) return "equipment";
    local existing = OpexLocoReplaceBuildSpec(part, cargo, true);
    if (!(cargo in capacities)) capacities.rawset(cargo, AIVehicle.GetCapacity(train, cargo));
    // Squirrel max() takes integers only; the dwell is a float.
    local dwell = OpexRailStationDwellDays(existing);
    if (dwell > oldDwell) oldDwell = dwell;
    mass += existing.fullWeight;
    if (existing.speed > 0 && (limitSpeed == 0 || existing.speed < limitSpeed)) limitSpeed = existing.speed;
  }
  local distance = (("routeDistance" in line) && line.routeDistance != null && line.routeDistance > 0) ? line.routeDistance : line.distance;
  if (distance == null || distance <= 0 || line.distance == null || line.distance <= 0) return "traction";
  local addedLimit = wagon.speed;
  wagon.fullWeight = mass.tofloat() / n;
  wagon.speed = limitSpeed;
  local oldSpeed = OpexRailEffectiveSpeed(loco, wagon, n, distance);
  if (oldSpeed <= 0) return "traction";
  wagon.fullWeight = (mass + addedMass).tofloat() / (n + 1);
  if (addedLimit > 0 && (limitSpeed == 0 || addedLimit < limitSpeed)) wagon.speed = addedLimit;
  local steep = OpexRailGradeSteepness();
  if (steep > 0 && OpexRailGradeCruise(loco, wagon, n + 1, steep) < 1) return "traction";
  local speed = OpexRailEffectiveSpeed(loco, wagon, n + 1, distance);
  if (speed <= 0) return "traction";
  local days = distance / (0.036 * speed);
  local newDwell = OpexRailStationDwellDays(wagon);
  local cycle = 2 * (days + (newDwell > oldDwell ? newDwell : oldDwell));
  local elapsed = date - sample.date;
  if (elapsed < cycle) return "observation";
  local phaseLoad = 0;
  foreach (v in line.vehicles)
    if (AIVehicle.IsValidVehicle(v)) phaseLoad = max(phaseLoad, AIVehicle.GetCapacity(v, p.cargo));
  // Soustraire une charge de rame : les deux observations peuvent tomber
  // de part et d'autre d'un ramassage. Seule la croissance residuelle compte.
  p.a = ((p.waitA - sample.a - phaseLoad) * cycle / elapsed).tointeger();
  p.b = ((p.waitB - sample.b - phaseLoad) * cycle / elapsed).tointeger();
  if (p.a <= 0 || p.b <= 0) return "demand";
  local units = (p.a < wagon.capacity ? p.a : wagon.capacity)
      + (p.b < wagon.capacity ? p.b : wagon.capacity);
  local paidDays = days.tointeger();
  if (paidDays < days) paidDays++;
  local income = AICargo.GetCargoIncome(p.cargo, line.distance, paidDays);
  local life = AIVehicle.GetAgeLeft(train);
  local wagonLife = AIEngine.GetMaxAge(id);
  if (wagonLife > 0 && wagonLife < life) life = wagonLife;
  if (life <= 0 || income <= 0) return "service_life";
  // Une rotation plus lente reduit aussi la recette des places deja vendues.
  local oldDays = distance / (0.036 * oldSpeed);
  local oldCycle = 2 * (oldDays + oldDwell);
  local oldPaidDays = oldDays.tointeger();
  if (oldPaidDays < oldDays) oldPaidDays++;
  local oldFare = 0.0, newFare = 0.0;
  foreach (cargo, capacity in capacities) {
    oldFare += capacity * AICargo.GetCargoIncome(cargo, line.distance, oldPaidDays);
    newFare += capacity * AICargo.GetCargoIncome(cargo, line.distance, paidDays);
  }
  if (oldFare <= 0) return "income";
  // max() de Squirrel n'accepte que des entiers : la part est un flottant.
  local lostShare = 1.0 - oldCycle / cycle * newFare / oldFare;
  if (lostShare < 0) lostShare = 0.0;
  local revenue = units * income * (365.0 / cycle);
  local loss = 0.0;
  if (date - AIVehicle.GetAge(train) <= AIDate.GetDate(AIDate.GetYear(date) - 1, 1, 1)) {
    loss = lostShare * max(0, AIVehicle.GetProfitLastYear(train) + AIVehicle.GetRunningCost(train));
  } else {
    revenue -= OpexCoachEarlyLoss(train, lostShare, oldFare, oldCycle);
  }
  local project = OpexEstimVProject("rail", revenue,
      wagon.runningCost + loss, wagon.price * 365.0 / life, wagon.price, -1, null, line.distance);
  p.profit = project.deltaP;
  if (project.deltaR <= project.deltaE + project.deltaA) return "margin";
  if (p.profit <= 0) return "margin";
  if (wagon.price > AICompany.GetBankBalance(AICompany.COMPANY_SELF)) return "cash";
  return "grow";
}

function OpexCoachTickBase(owner, line, p)
{
  local v = p.vehicle;
  local now = AIDate.GetCurrentDate();
  if (AIVehicle.IsValidVehicle(v) && !AIVehicle.IsStoppedInDepot(v) && p.phase == "depot") {
    if (now <= p.deadline) return;
    /* Second appel : annulation ; ligne convertie : seulement un arret au depot. */
    if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT) && !OpexRailDoubleLinkCancel(line, v, "coach")) return;
    OpexCoachLog(p, p.before, "cancel_depot");
  } else if (AIVehicle.IsValidVehicle(v) && AIVehicle.IsStoppedInDepot(v)) {
    if (p.phase == "depot") {
      local reason = "cancel";
      local member = false;
      if (line != null) foreach (id in line.vehicles) if (id == v) member = true;
      if (member && !("scrapping" in line && line.scrapping)
          && !(owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)
          && !OpexRailDensifyReserved(line)) {
        p.waitA = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationA), p.cargo);
        p.waitB = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationB), p.cargo);
        reason = OpexCoachQuote(owner, line, p, p.sample, now);
      }
      p.depot <- AIVehicle.GetLocation(v);
      if (reason == "grow" && (!AIRail.IsRailDepotTile(p.depot)
          || !AIEngine.CanRunOnRail(p.coach, AIRail.GetRailType(p.depot)))) reason = "equipment";
      if (reason == "grow") {
        p.stock <- [];
        foreach (other, _ in AIVehicleList())
          if (AIVehicle.GetLocation(other) == p.depot && AIVehicle.GetEngineType(other) == p.coach)
            p.stock.append(other);
        if (!MODE_RAIL || !OpexModeAllowedByGame("rail")) reason = "cancel";
      }
      if (reason == "grow") {
        p.phase = "building";
        p.car = AIVehicle.BuildVehicle(p.depot, p.coach);
        if (!AIVehicle.IsValidVehicle(p.car)) reason = "build_failed";
        else if (AIVehicle.GetLength(v) + AIVehicle.GetLength(p.car) > 16 * OpexCoachLimit(owner, line))
          reason = "actual_length";
        else if (!AIVehicle.MoveWagon(p.car, 0, v, 0)) reason = "attach_failed";
      }
      if (reason == "actual_length" || reason == "attach_failed" || reason == "build_failed") {
        local state = owner._trainGrowthState;
        if (!("coachRetry" in state)) state.coachRetry <- {};
        state.coachRetry.rawset(p.lineId + "/" + p.cargo, now + RAIL_EXPAND_TIMEOUT_DAYS);
      }
      p.reason <- reason;
      p.phase = "finish";
    }
  }
  if (p.phase == "building") {
    // Load entre une commande moteur et son retour. Ne jamais racheter.
    p.reason <- "interrupted";
    if (!AIVehicle.IsValidVehicle(p.car)) {
      foreach (other, _ in AIVehicleList())
        if (AIVehicle.GetLocation(other) == p.depot && AIVehicle.GetEngineType(other) == p.coach
            && !OpexWaterContains(p.stock, other)) { p.car = other; break; }
    }
    p.phase = "finish";
  }
  if (p.phase == "finish" && AIVehicle.IsValidVehicle(v)) {
    local after = AIVehicle.GetNumWagons(v) - 1;
    if (after == p.before + 1) {
      p.reason = "attached";
      // Les compteurs de ligne servent de modele pour reconstruire la premiere rame.
      if (line != null && line.vehicles.len() > 0 && line.vehicles[0] == v) {
        local coaches = 0;
        for (local i = 1; i <= after; i++)
          if (AIEngine.GetCargoType(AIVehicle.GetWagonEngineType(v, i)) == p.cargo) coaches++;
        if (p.cargo == line.cargo) line.wagons = coaches;
        else if (("cargo2" in line) && line.cargo2 == p.cargo) line.wagons2 = coaches;
        OpexSaveProjectionInvalidate(owner, line);
      }
    }
    OpexCoachLog(p, after, p.reason);
    p.phase = "resume";
  }
  // Une voiture attelee ne figure plus parmi les vehicules de tete.
  if (AIVehicle.IsValidVehicle(p.car) && AIVehicle.GetLocation(p.car) == p.depot
      && AIVehicle.GetEngineType(p.car) == p.coach && AIVehicleList().HasItem(p.car))
    OpexLocoReplaceDiscardTrain(owner, p.car);
  p.car = -1;
  if (AIVehicle.IsValidVehicle(v) && AIVehicle.IsStoppedInDepot(v)
      && !(line != null && ("scrapping" in line) && line.scrapping)
      && !(owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)
      && !AIVehicle.StartStopVehicle(v)) return;
  owner._coachRecovery = false;
  owner._trainGrowthState.pending = null;
}

/* L'ordre d'arret peut deja avoir disparu au retour de la commande (ou au
 * Load). En marche, seul un ordre d'arret peut etre annule par un second
 * envoi. A l'arret, seule la tuile physique autorise le travail au depot.
 * false : conserver la transaction et recontroler au prochain passage. */
function OpexCoachLoopDepotReady(line, p)
{
  local v = p.vehicle;
  if (AIVehicle.IsStoppedInDepot(v)) {
    if (!OpexLongGoodsIsLoopDepot(line, AIVehicle.GetLocation(v))) p.phase = "resume";
    return true;
  }
  if (!AIOrder.IsCurrentOrderPartOfOrderList(v) && AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) {
    local flags = AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT);
    if (flags != AIOrder.OF_INVALID && (flags & AIOrder.OF_STOP_IN_DEPOT) != 0) {
      local target = AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT);
      if (OpexLongGoodsIsLoopDepot(line, target)
          && AIDate.GetCurrentDate() <= p.deadline) return false;
      // A l'echeance aussi, ne jamais transformer une annulation en nouvel envoi.
      if (AIOrder.IsCurrentOrderPartOfOrderList(v) || !AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
          || AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT) != flags) return false;
      if (!AIVehicle.SendVehicleToDepot(v)) return false;
    }
  }
  p.phase = "resume";
  return true;
}

// Seul un entretien de la liste se transforme en arret sans recherche
// de depot ni demi-tour. Annuler ensuite ne retablirait pas le sens.
function OpexCoachLoopService(line, v)
{
  return OpexRailDoubleLinkSendWhy(v) == ""
      && OpexLongGoodsIsLoopDepot(line, AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT));
}

function OpexCoachLoopSend(line, p)
{
  // Le devis peut avoir laisse avancer la rame depuis la selection.
  if (!OpexCoachLoopService(line, p.vehicle)) return "deferred";
  p.loopCoach <- true; // Persiste avant la premiere commande, meme si le bit change au Load.
  if (!AIVehicle.SendVehicleToDepot(p.vehicle) && !AIVehicle.IsStoppedInDepot(p.vehicle)) return "failed";
  if (!OpexCoachLoopDepotReady(line, p) || p.phase == "depot") return "sent";
  // Arrivee hors boucle pendant l'envoi : le tick doit encore liberer la rame.
  return AIVehicle.IsStoppedInDepot(p.vehicle) ? "sent" : "deferred";
}

function OpexCoachTick(owner, line, p)
{
  local v = p.vehicle;
  local guarded = ("loopCoach" in p) || OpexLongGoodsIsLoopLine(line);
  if (guarded && AIVehicle.IsValidVehicle(v)) {
    // Save peut suivre state.pending = p avant que OpexCoachLoopSend
    // inscrive loopCoach. La ligne suffit pour reconnaitre la boucle.
    if (p.phase == "depot" && !OpexCoachLoopDepotReady(line, p)) return;
    if (AIVehicle.IsStoppedInDepot(v) && !(line != null && ("scrapping" in line) && line.scrapping)
        && !(owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) {
      local order = OpexRailLoopDownstreamOrder(line, v, AIVehicle.GetLocation(v));
      if (order >= 0 && AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) != order
          && !AIOrder.SkipToOrder(v, order)) return;
    }
  }
  OpexCoachTickBase(owner, line, p);
}

function OpexCoachSelect(owner)
{
  if (OpexRailGrowBusy(owner)) return false;
  if (!SAVE_FULL_STATE || owner._lines == null || owner._lines.len() == 0 || owner._catalog == null
      || owner._locoReplacePending != null || owner._railSearch != null) return false;
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local state = owner._trainGrowthState;
  if (!("coachSamples" in state)) {
    state.coachSamples <- {}; state.coachCursor <- 0; state.coachDate <- 0;
  }
  local now = AIDate.GetCurrentDate();
  if (now < state.coachDate) return false;
  state.coachDate = now + RAIL_DENSIFY_PERIOD;
  local mark = OpexOpsMeasureBegin();
  for (local i = 0; i < owner._lines.len() && i < RAIL_DENSIFY_SCAN; i++) {
    if (i > 0 && OpexOpsMeasureEnd(mark) >= LONG_GOODS_SLICE_OPS) break;
    state.coachCursor %= owner._lines.len();
    local line = owner._lines[state.coachCursor];
    state.coachCursor++;
    if (line == null || !("mode" in line) || line.mode != "rail" || !("lineId" in line)
        || !("platformLength" in line) || !("distance" in line) || !("depot" in line)
        || !AIRail.IsRailDepotTile(line.depot) || !("vehicles" in line) || line.vehicles.len() == 0
        || ("scrapping" in line && line.scrapping) || OpexRailDensifyReserved(line)) continue;
    local stationA = AIStation.GetStationID(line.stationA);
    local stationB = AIStation.GetStationID(line.stationB);
    if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB)) continue;
    local loop = OpexLongGoodsIsLoopLine(line);
    foreach (cargo in [owner._catalog.paxCargo, owner._catalog.mailCargo]) {
      if (!AICargo.IsValidCargo(cargo) || !(cargo in owner._catalog.wagonByCargo)) continue;
      local train = -1;
      foreach (v in line.vehicles) {
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, cargo) <= 0
            || AIVehicle.IsStoppedInDepot(v)
            || (loop ? !OpexCoachLoopService(line, v)
                : AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT))
            || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) continue;
        local status = AIVehicle.GetState(v);
        if (status != AIVehicle.VS_RUNNING && status != AIVehicle.VS_AT_STATION) continue;
        if (train < 0 || AIVehicle.GetNumWagons(v) < AIVehicle.GetNumWagons(train)) train = v;
      }
      if (train < 0) continue;
      local a = AIStation.GetCargoWaiting(stationA, cargo);
      local b = AIStation.GetCargoWaiting(stationB, cargo);
      if (a < 0 || b < 0) continue;
      local key = line.lineId + "/" + cargo;
      if (("coachRetry" in state) && key in state.coachRetry && now < state.coachRetry[key]) continue;
      local p = { lineId = line.lineId, vehicle = train, newVehicle = -1, cargo = cargo,
          coach = owner._catalog.wagonByCargo[cargo].id, before = AIVehicle.GetNumWagons(train) - 1,
          a = null, b = null, profit = null, waitA = a, waitB = b, phase = "depot", car = -1,
          deadline = now + RAIL_EXPAND_TIMEOUT_DAYS };
      if (key in state.coachSamples) {
        p.sample <- state.coachSamples[key];
        local reason = OpexCoachQuote(owner, line, p, p.sample, now);
        if (reason == "observation" || (reason == "demand" && a > p.sample.a && b > p.sample.b)) continue;
        if (reason == "grow") {
          state.pending = p;
          // La pile de selection disparait au Load. Les deux issues de l'envoi
          // avancent cet echantillon, p.sample conserve l'observation precedente.
          state.coachSamples[key] = { date = now, a = a, b = b };
          local sent = loop
              ? OpexCoachLoopSend(line, p) : OpexRailDoubleLinkSend(line, train, "coach", false);
          if (sent == "sent") {
            OpexCoachLog(p, p.before, "send_depot"); return true;
          }
          state.pending = null; reason = sent == "deferred" ? "send_deferred" : "send_failed";
        }
        OpexCoachLog(p, p.before, reason);
      }
      state.coachSamples.rawset(key, { date = now, a = a, b = b });
    }
  }
  return false;
}
