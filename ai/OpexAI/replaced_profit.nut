// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Une ligne cesse de compter un vehicule des la substitution dans son inventaire.
// Une vente differee ou reessayee ne doit donc jamais crediter une seconde fois.
function OpexBeginAirProfit(owner, line, old, plane, engine, mandatory, upgrade)
{
  OpexDropFleetProjection(owner, line);
  line.airProfit <- { vehicle = old, newVehicle = plane, engine = engine,
                      mandatory = mandatory, upgrade = upgrade };
}

// La cible reste dans la transaction de renouvellement, de croissance ou d'achat de la rame.
// Toute reprise avant le retrait republie le meme total, jamais un increment.
function OpexKeepReplaced(owner, line, pending, airIndex = -1)
{
  if (line == null) return;
  local vehicle = pending.vehicle;
  local next = pending.newVehicle;
  local fleet = line.vehicles;
  local index = airIndex;
  if (index < 0) {
    for (index = 0; index < fleet.len(); index++) if (fleet[index] == vehicle) break;
    if (index == fleet.len()) return;
  }
  local year, amount, previous;
  if (!("profitTarget" in pending) && AIVehicle.IsValidVehicle(vehicle)) {
    do {
      year = AIDate.GetYear(AIDate.GetCurrentDate());
      amount = AIVehicle.GetProfitThisYear(vehicle);
      // En janvier, avant le rapport, les deux exercices sont ouverts.
      previous = owner._lastReportYear < year ? AIVehicle.GetProfitLastYear(vehicle) : 0;
    } while (year != AIDate.GetYear(AIDate.GetCurrentDate()));
    local target = "replacedProfit" in line ? clone line.replacedProfit : {};
    local closed = year - 1;
    if (previous != 0) target[closed] <- previous + (closed in target ? target[closed] : 0);
    if (amount != 0) target[year] <- amount + (year in target ? target[year] : 0);
    pending.profitTarget <- target;
  }
  if ("profitTarget" in pending && pending.profitTarget.len()) {
    if (airIndex < 0) OpexDropFleetProjection(owner, line);
    line.replacedProfit <- clone pending.profitTarget;
  }
  // Conserver l'ordre des avions (achat deja ajoute en queue) et la place du train.
  if (airIndex >= 0 || OpexWaterContains(fleet, next)) fleet.remove(index);
  else fleet[index] = next;
  if (DECISION_LOG) {
    local path = airIndex >= 0 ? (pending.upgrade ? "airport" : "air")
        : ("locoSwap" in pending ? "swap" : ("add" in pending ? "grow" : "train"));
    local keys = "path=" + path + " line=" + line.lineId + " old=" + vehicle + " new=" + next;
    if (year != null) OpexDecide("VEHICLE_REPLACED_PROFIT", keys
        + " year=" + year + " current=" + amount + " previous=" + previous);
    OpexDecide("VEHICLE_SUBSTITUTED", keys);
  }
}

// Avant la reconstitution par ordres : un avion sans ticket serait reintegre.
function OpexReconcileAfterLoadProfit()
{
  if (typeof this._pendingLines == "array") foreach (line in this._pendingLines) {
    if (typeof line != "table" || !("airProfit" in line)) continue;
    local p = line.airProfit;
    local old = p.vehicle;
    local plane = p.newVehicle;
    if (AIVehicle.IsValidVehicle(plane) && !AIVehicle.IsStoppedInDepot(plane)) {
      if (!OpexWaterContains(line.vehicles, plane)) line.vehicles.append(plane);
      for (local i = 0; i < line.vehicles.len(); i++) {
        if (line.vehicles[i] != old) continue;
        OpexKeepReplaced(this, line, p, i);
        break;
      }
      if ("vehicle" in line && line.vehicle == old) line.vehicle = plane;
      line.refleetEngine <- p.engine;
      local today = AIDate.GetCurrentDate();
      if (p.upgrade) line.lastAirFleetDate <- today;
      if (this._vehiclesToRetire == null) this._vehiclesToRetire = {};
      if (plane in this._vehiclesToRetire) delete this._vehiclesToRetire[plane];
      if (AIVehicle.IsValidVehicle(old)) {
        local ticket = { lineId = line.lineId, startedDate = today, lastSendDate = -1, attempts = 0 };
        if (p.mandatory) ticket.mandatory <- true;
        this._vehiclesToRetire.rawset(old, ticket);
      }
    }
    delete line.airProfit;
  }
  this._reconcileAfterLoadBeforeProfit();
}

// La projection est une copie superficielle. Vider la table partagee rend
// la consommation visible meme dans la projection du mois precedent.
function OpexTakeReplaced(line, year, profit)
{
  local gains = line.replacedProfit;
  local closed = year - 1;
  local amount = 0;
  if (closed in gains) {
    amount = gains[closed];
    delete gains[closed];
  }
  local left = gains.len();
  if (left == 0) delete line.replacedProfit;
  else if (left > 1 || !(year in gains)) {
    // Exercices plus anciens d'une ligne absente des bilans precedents (gare A invalide).
    // Une suppression pendant le parcours peut retailler la table et sauter des cles.
    local stale = [];
    foreach (y, value in gains) if (y < year) stale.append(y);
    foreach (y in stale) delete gains[y];
    if (gains.len() == 0) delete line.replacedProfit;
  }
  if (DECISION_LOG && amount != 0) OpexDecide("LINE_REPLACED", "line=" + line.lineId
      + " year=" + year + " live=" + profit + " replaced=" + amount + " total=" + (profit + amount));
  return amount;
}

OpexRailGrowAdoptTrainBeforeProfit <- OpexRailGrowAdoptTrain;
function OpexRailGrowAdoptTrainProfit(owner, line, pending)
{
  if (!pending.add) OpexKeepReplaced(owner, line, pending);
  OpexRailGrowAdoptTrainBeforeProfit(owner, line, pending);
}

OpexRailLocoSwapAdoptBeforeProfit <- OpexRailLocoSwapAdopt;
function OpexRailLocoSwapAdoptProfit(owner, p, line)
{
  OpexKeepReplaced(owner, line, p);
  OpexRailLocoSwapAdoptBeforeProfit(owner, p, line);
}

require("replaced_profit_generated.nut");
OpexAI._reconcileAfterLoadBeforeProfit <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadProfit;
::OpexRailGrowAdoptTrain = OpexRailGrowAdoptTrainProfit;
::OpexRailLocoSwapAdopt = OpexRailLocoSwapAdoptProfit;
::OpexLocoReplaceReconcile = OpexLocoReplaceReconcileProfit;
OpexAI._locoReplaceStep <- OpexLocoReplaceStepProfit;
// Conserver les enveloppes des sondes, dans leur ordre d'installation.
OpexAI._opcodeReportLinesBeforeBanded <- OpexOpcodeReportLinesProfit;

if (AIR_AIRPORT_UPGRADE) ::OpexAirUpgradeBuy = OpexAirUpgradeBuyProfit;
if (LOAN_GATE_OFF) OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewCashProfit;
else {
  local renew = AIR_GROW_IDLE ? OpexAI._dispatchAirFleetRenewBeforeIdleGrow : OpexAI._dispatchAirFleetRenew;
  // Le lot automatique conserve deja les deux profits dans OpenTTD.
  if (!("OpexRenewBatch" in this) || renew != OpexRenewBatch) {
    if ("OpexDispatchAirFleetRenewRefresh" in this && renew == OpexDispatchAirFleetRenewRefresh) {
      if (AIR_GROW_IDLE) OpexAI._dispatchAirFleetRenewBeforeIdleGrow <- OpexDispatchAirFleetRenewIdleProfit;
      else OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewIdleProfit;
    } else {
      if (AIR_GROW_IDLE) OpexAI._dispatchAirFleetRenewBeforeIdleGrow <- OpexDispatchAirFleetRenewAirProfit;
      else OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewAirProfit;
    }
  }
}
