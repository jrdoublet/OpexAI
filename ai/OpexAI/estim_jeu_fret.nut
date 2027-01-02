// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Bit 4. Le cycle inclut deja acceleration, freinage et sejour mecanique.
 * Le vieillissement a quai seul aggrave l'erreur au rejeu. Garder la
 * recette brute et apprendre son residu dans les bandes du vivier.
 * Une ligne vaut une observation, y compris au premier paiement. */
function OpexJeuFretEligible(line)
{
  return ("buildDate" in line) && ("year" in line) && ("lineId" in line)
      && ("distance" in line) && ("predRevenue" in line) && line.predRevenue > 0
      && ("trains0" in line) && line.trains0 > 0
      && (!("initialRailWagons" in line) || line.wagons + (("wagons2" in line) ? line.wagons2 : 0) == line.initialRailWagons)
      && (!("estimRevPred" in line) || line.estimRevPred <= 0);
}

/* Un benefice positif prouve une livraison, contrairement au seul
 * redressement des frais annuels au prorata. Les deux montants couvrent
 * la meme duree depuis la pose (mois de planification de 365/12 jours).
 * La table de deux entiers est projetee telle quelle par Save. */
function OpexJeuFretPremier(line, days, profit, running)
{
  if (days <= 0 || profit <= 0) return false;
  local fraction = days / 365.0;
  local pred = (line.predRevenue * fraction).tointeger();
  if (pred <= 0) return false;
  local real = (profit + running * fraction).tointeger();
  line.jeuFretDebut <- [real, pred];
  if (DECISION_LOG) OpexDecide("ESTIM_JEU_FRET", "phase=first line=" + line.lineId
      + " days=" + days + " real=" + real + " pred=" + pred);
  return true;
}

/* Releve mensuel V284 avant quota, rame unique. Ne pas attendre janvier
 * pour informer le prochain classement. La partition rapide indexe le
 * tableau par identite : publier une nouvelle reference comme au rapport. */
function OpexJeuFretStore(owner, line, sample)
{
  OpexJeuFretStoreBase(owner, line, sample);
  if (sample == null || ("jeuFretDebut" in line) || !OpexJeuFretEligible(line)
      || line.trains0 != 1) return;
  local age = AIDate.GetYear(sample.date) - line.year;
  if (age < 0 || age > 1) return;
  local profit = AIVehicle.GetProfitThisYear(sample.vehicle);
  // Pose tardive : la premiere livraison peut franchir le nouvel an.
  if (age == 1) profit += AIVehicle.GetProfitLastYear(sample.vehicle);
  if (profit <= 0) return;
  local days = sample.date - line.buildDate;
  if (AIVehicle.GetAge(sample.vehicle) < days
      || !OpexJeuFretPremier(line, days, profit, AIVehicle.GetRunningCost(sample.vehicle))) return;
  OpexSaveProjectionDrop(owner, line);
  local group = RAIL_POOL_ESTIMATE_FREIGHT;
  local obs = clone group.obs;
  obs.append([line.distance, line.jeuFretDebut[0].tofloat(), line.jeuFretDebut[1].tofloat(), line.lineId]);
  group.obs = obs;
  group.memo = {};
}

/* Le premier rapport remplace le releve provisoire et couvre les rames
 * non visitees par V284. Comme dans task_report, currentRevenue contient
 * une annee entiere de frais, a retirer avant proratisation. */
function OpexJeuFretAccumulate(line, year, vehCount, currentRevenue, sums)
{
  if (("mode" in line) && line.mode == "rail" && ("kind" in line) && line.kind == "freight"
      && OpexJeuFretEligible(line) && year == line.year + 1 && vehCount == line.trains0
      && ("vehicles" in line) && line.vehicles != null && line.vehicles.len() == vehCount) {
    local running = 0;
    local age = AIDate.GetCurrentDate() - line.buildDate;
    local valid = true;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL
          || AIVehicle.GetAge(v) < age) { valid = false; break; }
      running += AIVehicle.GetRunningCost(v);
    }
    if (valid) OpexJeuFretPremier(line, AIDate.GetDate(year, 1, 1) - line.buildDate,
        currentRevenue - running, running);
  }
  OpexJeuFretAccumulateBase(line, year, vehCount, currentRevenue, sums);
  if (("jeuFretDebut" in line) && ("estimRevPred" in line) && line.estimRevPred > 0)
    delete line.jeuFretDebut;
}

/* Meme chemin au rapport et a la reprise. Un exercice entier remplace
 * definitivement le provisoire sans l'ajouter au cumul ESTIM-1. */
function OpexJeuFretObserve(line)
{
  if (("jeuFretDebut" in line) && (!("estimRevPred" in line) || line.estimRevPred <= 0)) {
    local sample = { kind = "freight", distance = line.distance, lineId = line.lineId,
        estimRevReal = line.jeuFretDebut[0], estimRevPred = line.jeuFretDebut[1] };
    return OpexJeuFretObserveBase(sample);
  }
  return OpexJeuFretObserveBase(line);
}

if (!("OpexRailPoolEstimateInstall" in this)) require("rail_estim_vivier.nut");
if (!RAIL_POOL_ESTIMATE_REVENUE_MASK) {
  // N'installer que le canal recette, sans doubler le crochet des arrets.
  local stops = OpexArbitrageDirectJoinedStops;
  local before = ("OpexArbitrageDirectJoinedStopsBeforePool" in this) ? OpexArbitrageDirectJoinedStopsBeforePool : stops;
  OpexRailPoolEstimateInstall(32);
  ::OpexArbitrageDirectJoinedStops = stops;
  ::OpexArbitrageDirectJoinedStopsBeforePool = before;
}
RAIL_POOL_ESTIMATE_REVENUE_MASK = (RAIL_POOL_ESTIMATE_REVENUE_MASK | 32) & ~64;
OpexJeuFretObserveBase <- OpexRailPoolEstimateObserve;
OpexJeuFretAccumulateBase <- OpexEstimAccumulateLine;
OpexJeuFretStoreBase <- OpexRailGrowStoreSample;
::OpexRailPoolEstimateObserve = OpexJeuFretObserve;
::OpexEstimAccumulateLine = OpexJeuFretAccumulate;
::OpexRailGrowStoreSample = OpexJeuFretStore;
