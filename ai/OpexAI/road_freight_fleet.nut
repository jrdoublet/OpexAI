// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Flotte des lignes de fret routier quand seule la route est active,
 * geree comme AAAHogEx (route.nut) pour une ligne unidirectionnelle. Appele
 * lors du reexamen de la flotte de camions, ce calcul remplace
 * pour ces lignes le plafond fixe (4 x min(quais)) et le plafond
 * physique historique de 2 camions.
 *  - plafond : EstimateMaxVehicles (route.nut:2374-2380), abaisse a chaque
 *    retrait (:2613-2616), releve de max(1, estimation/12) quand la source
 *    deborde (:2799-2808, IsOverflow :492-503) ;
 *  - ajout : attente a la source (ligne unidirectionnelle, :2720-2724) > 30
 *    (100 au-dela de 10 camions), moins de 2 camions arretes en charge a la
 *    source ou en file sur la voirie a 4 tuiles au plus du quai source
 *    (ExistsWaiting :3012-3026), nombre (attente - min(50, capacite))
 *    / capacite, au plus 4 (:2838-2921) ;
 *  - retrait : plus de 3 camions, attente < min(50, capacite), plus de 3
 *    camions arretes : un camion arrete VIDE (hors quai de preference, jamais
 *    un camion en charge) au depot puis vendu, au plus un par mois
 *    (:2553-2619).
 * Renvoie la cible de flotte pour OpexRoadRefleet (jamais sous la flotte
 * courante sauf apres une vente, ou elle vaut la flotte restante). */

function OpexRoadFreightFleetEstimate(line, vehicles)
{
  local engine = -1;
  foreach (v in vehicles) {
    if (AIVehicle.IsValidVehicle(v)) {
      engine = AIVehicle.GetEngineType(v);
      break;
    }
  }
  local speed = engine >= 0 ? AIEngine.GetMaxSpeed(engine) : 0;
  if (engine >= 0 && AIGameSettings.IsValid("difficulty.vehicle_breakdowns")
      && AIGameSettings.GetValue("difficulty.vehicle_breakdowns") > 0)
    speed = speed * (100 + AIEngine.GetReliability(engine)) / 200;
  if (speed < 4) speed = 4;
  local distance = AIMap.DistanceManhattan(line.stationA, line.stationB);
  local days = distance * 664 / speed / 24;
  local byTime = days * 2 + 1;
  local byLength = (distance + 4) * 16 / 8;
  return (byTime < byLength ? byTime : byLength) + 2;
}

function OpexRoadFreightFleetLog(action, line, have, cap, estimate, waitingA,
    stopped, stoppedAtSource, extra)
{
  if (!DECISION_LOG) return;
  OpexDecide("ROAD1Y_TRUCK_FLEET", "action=" + action + " line=" + line.lineId
      + " cargo=" + AICargo.GetCargoLabel(line.cargo)
      + " have=" + have + " cap=" + cap + " est=" + estimate
      + " dist=" + AIMap.DistanceManhattan(line.stationA, line.stationB)
      + " wait_a=" + waitingA + " stopped=" + stopped
      + " stopped_src=" + stoppedAtSource + extra);
}

// A null target means the depot order was cancelled and the review may
// continue. The event pass never makes a new fleet decision.
function OpexRoadFreightPending(line, vehicles, have, waitingA)
{
  local pending = line.truckPendingSale;
  if (!AIVehicle.IsValidVehicle(pending)) {
    // Load can resume after the sale but before the count was updated.
    // Recount the surviving trucks, without assuming the command ran.
    local first = -1, count = 0;
    foreach (v in vehicles) if (AIVehicle.IsValidVehicle(v) && OpexIdentityMatches(line, v)) {
      if (!count) first = v;
      count++;
    }
    if (count > 0 && "vehCount" in line) line.vehCount = count;
    if ("vehicle" in line && line.vehicle == pending) line.vehicle = first;
    line.truckPendingSale = -1;
    return count > 0 ? count : have;
  }
  if (!OpexPendingSaleMatches(line, vehicles, pending, AIVehicle.VT_ROAD)) {
    line.truckPendingSale = -1;
    return have;
  }
  if (!AIVehicle.IsStoppedInDepot(pending)) {
    if (AIOrder.IsGotoDepotOrder(pending, AIOrder.ORDER_CURRENT)) return have;
    line.truckPendingSale = -1;
    return null;
  }
  if (!AIVehicle.SellVehicle(pending)) return have;
  line.truckPendingSale = -1;
  if ("vehicle" in line && line.vehicle == pending) {
    line.vehicle = -1;
    foreach (v in vehicles) if (v != pending && AIVehicle.IsValidVehicle(v)) {
      line.vehicle = v;
      break;
    }
  }
  if (("vehCount" in line) && line.vehCount > 1) line.vehCount--;
  local sold = ("vehCount" in line) ? line.vehCount : have - 1;
  local soldCap = ("truckFleetLimit" in line) ? line.truckFleetLimit : sold;
  OpexRoadFreightFleetLog("sell", line, sold, soldCap,
      ("estimatedTruckCount" in line) ? line.estimatedTruckCount : 0,
      waitingA, 0, 0, " veh=" + pending);
  return sold;
}

function OpexRoadFreightTrimAndTargetFleet(line, have, capacity, waitingA, year)
{
  local stationA = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(stationA)) return have;
  local vehicles = OpexLineVehicleIds(line, stationA);
  local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
  if (("truckPendingSale" in line) && line.truckPendingSale >= 0) {
    local target = OpexRoadFreightPending(line, vehicles, have, waitingA);
    if (target != null) return target;
  }

  local estimate = OpexRoadFreightFleetEstimate(line, vehicles);
  if (!("truckFleetLimit" in line)) line.truckFleetLimit <- estimate;
  if (!("truckPendingSale" in line)) line.truckPendingSale <- -1;
  line.estimatedTruckCount <- estimate;
  if (line.truckFleetLimit > estimate) line.truckFleetLimit = estimate;

  local stopped = 0;
  local stoppedAtSource = 0;
  local queuedAtSource = 0;
  /* Camion a retirer : seulement un camion arrete VIDE (jamais un camion en
   * charge a quai ni un camion charge en route), de preference hors quai. */
  local retire = -1;
  local retireAtStation = false;
  local count = 0;
  local price = 0;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    if (AIVehicle.IsStoppedInDepot(v)) continue;
    if (AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    count++;
    if (price <= 0) price = AIEngine.GetPrice(AIVehicle.GetEngineType(v));
    if (AIVehicle.GetCurrentSpeed(v) != 0) continue;
    stopped++;
    local atStation = AIVehicle.GetState(v) == AIVehicle.VS_AT_STATION;
    local where = AIVehicle.GetLocation(v);
    if (atStation && AIStation.GetStationID(where) == stationA)
      stoppedAtSource++;
    else if (!atStation && AIMap.DistanceManhattan(where, line.stationA) <= 4)
      queuedAtSource++;  /* en file sur la voirie devant le quai source */
    if (AIVehicle.GetCargoLoad(v, line.cargo) == 0 && (retire < 0 || (retireAtStation && !atStation))) {
      retire = v;
      retireAtStation = atStation;
    }
  }
  local bottom = capacity < 50 ? capacity : 50;

  if (("truckReviewMonth" in line) && line.truckReviewMonth == ym) return have;
  line.truckReviewMonth <- ym;

  /* Releve progressif du plafond quand la source deborde. */
  local ratingA = AIStation.GetCargoRating(stationA, line.cargo);
  if (line.truckFleetLimit < estimate
      && ((AIStation.HasCargoRating(stationA, line.cargo) && ratingA < 40) || waitingA > 1000)) {
    local step = estimate / 12;
    if (step < 1) step = 1;
    line.truckFleetLimit += step;
    if (line.truckFleetLimit > estimate) line.truckFleetLimit = estimate;
    OpexRoadFreightFleetLog("raise", line, have, line.truckFleetLimit, estimate,
        waitingA, stopped, stoppedAtSource, " rating_a=" + ratingA);
  }

  /* Retrait : source peu fournie et plus de trois camions a l'arret ; le
   * camion envoye au depot est vide (aucune cargaison perdue). */
  if (count > 3 && waitingA < bottom && stopped > 3 && retire >= 0) {
    // La commande peut suspendre avant son retour. Conserver la cible
    // absolue : une deuxieme sauvegarde ne doit pas la diminuer deux fois.
    local lowered = (count < line.truckFleetLimit ? count : line.truckFleetLimit) - 1;
    if (lowered < 1) lowered = 1;
    line.roadSaleUnit <- AIVehicle.GetUnitNumber(retire);
    line.truckPendingSale = retire;
    line.truckSaleLimit <- lowered;
    if (AIVehicle.SendVehicleToDepot(retire)) {
      OpexQueueRoadSale(line);
      line.truckFleetLimit = lowered;
      OpexRoadFreightFleetLog("send", line, have, line.truckFleetLimit, estimate,
          waitingA, stopped, stoppedAtSource, " veh=" + retire + " queued_src=" + queuedAtSource);
    } else line.truckPendingSale = -1;
    delete line.truckSaleLimit;
    return have;
  }

  /* Ajout sur l'attente a la source, avec une reserve de caisse. */
  local needs = count < 10 ? 30 : 100;
  local want = 0;
  if (waitingA > needs && stoppedAtSource + queuedAtSource < 2 && capacity > 0) {
    want = (waitingA - bottom) / capacity;
    if (want > 4) want = 4;
    if (want > line.truckFleetLimit - have) want = line.truckFleetLimit - have;
    if (want > 0 && price > 0) {
      local affordable = (AICompany.GetBankBalance(AICompany.COMPANY_SELF) - 15000) / price;
      if (want > affordable) want = affordable;
    }
    if (want > 0 && !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, want)) want = 0;
    if (want < 0) want = 0;
  }
  OpexRoadFreightFleetLog(want > 0 ? "add" : "state", line, have, line.truckFleetLimit,
      estimate, waitingA, stopped, stoppedAtSource, " want=" + want + " queued_src=" + queuedAtSource);
  return have + want;
}
