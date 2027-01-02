// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Bit 16. Pendant le balayage, la production entiere est une borne.
 * Au stade du captage, la couverture calculee une fois par centre et cargo
 * contient deja le nombre de tuiles productrices (GetCargoProduction).
 * Hypothese : meme production moyenne par maison. La maison proche peut
 * dependre d'une autre ville, ne jamais depasser la production municipale. */
function OpexJeuVilleProduction(town, cargo, covered)
{
  if (covered <= 0 || !AITown.IsValidTown(town)) return 0.0;
  local production = AITown.GetLastMonthProduction(town, cargo);
  if (production <= 0) return 0.0;
  local houses = AITown.GetHouseCount(town);
  if (houses <= covered) return production.tofloat();
  return production.tofloat() * covered / houses;
}

function OpexJeuVilleEnd(center, cargo, cover)
{
  if (cover.prod <= 0) return 0.0;
  local town = AITile.GetClosestTown(center);
  // station_cmd.cpp:4631-4672 : le partage depend de toutes les notes
  // par maison. Ni la presence en ville ni une moyenne ne le donnent.
  return OpexJeuVilleProduction(town, cargo, cover.prod);
}

function OpexJeuVillePair(src, dst, a, b)
{
  if (OpexJeuVilleHasPool) {
    if ((a <= 0 && (src in RAIL_POOL_ESTIMATE_OPEN)) || (b <= 0 && (dst in RAIL_POOL_ESTIMATE_OPEN))) return 0;
  }
  return (a + b).tointeger();
}

function OpexJeuVilleScale(src, dst, cargo, monthly)
{
  local r = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  return OpexJeuVillePair(src, dst,
      OpexJeuVilleEnd(src, cargo, OpexCatchmentCoverage(src, cargo, r)),
      OpexJeuVilleEnd(dst, cargo, OpexCatchmentCoverage(dst, cargo, r)));
}

function OpexJeuVilleAsync(box, context, src, dst, cargo, monthly)
{
  local r = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  if (!("jeuVille" in context)) context.jeuVille <- {};
  if (!(cargo in context.jeuVille)) context.jeuVille.rawset(cargo, {});
  local cache = context.jeuVille[cargo];
  foreach (center in [src, dst]) {
    if (center in cache) continue;
    local child = OpexAsyncCatchmentCoverage(box, context, center, cargo, r);
    while (child.getstatus() != "dead") {
      resume child;
      if (child.getstatus() != "dead") yield null;
    }
    cache.rawset(center, OpexJeuVilleEnd(center, cargo, box.value));
  }
  box.value = OpexJeuVillePair(src, dst, cache[src], cache[dst]);
}

// La rame en place a deja une note observee. Utiliser ses gares et non
// une seconde penalite de concurrence sur le flux remis a la compagnie.
function OpexJeuVilleGare(town, tile, cargo)
{
  local r = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  return OpexJeuVilleProduction(town, cargo, AITile.GetCargoProduction(tile, cargo, 1, 1, r));
}

function OpexJeuVilleLoco(line, vehicle, info, state, diag = null)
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
      // task_rail conserve les tuiles des gares, pas les TownID de la paire.
      local ta = AIStation.GetNearestTown(a);
      local tb = AIStation.GetNearestTown(b);
      if (AITown.IsValidTown(ta) && AITown.IsValidTown(tb)) {
        local production = OpexJeuVilleGare(ta, line.stationA, c)
            + OpexJeuVilleGare(tb, line.stationB, c);
        flow = production * rating / (100.0 * count);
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

function OpexJeuVilleBound()
{
  ::RAIL_PAX_CATCHMENT_PCT = 100;
  // V275 peut se decider apres le demarrage. Retirer le couple recette
  // x 150 %, capital x 85 % sans changer le prior fret du masque partiel.
  if ((ESTIM_JEU & 31) == 31 || (ESTIM_JEU & (4096 | 1)) == (4096 | 1))
    ::RAIL_PAX_ARBITRAGE_MASK = RAIL_PAX_ARBITRAGE_MASK & ~2;
}

function OpexJeuVilleChoice()
{
  OpexJeuVilleChoiceBase();
  OpexJeuVilleBound();
}

function OpexJeuVilleSettings()
{
  // Relecture dans la meme VM : magic_fix peut ecrire dans ces deux cases.
  if ((ESTIM_JEU & 31) == 31) {
    ESTIM_K_R.rawset("rail", 1.0);
    ESTIM_K_R_PRIOR.rawset("rail", 1.0);
  }
  OpexJeuVilleSettingsBase();
  OpexJeuVilleBound();
  if ((ESTIM_JEU & 31) == 31) {
    // Le poids commun reste necessaire aux autres modes.
    if ("rail" in ESTIM_K_R) delete ESTIM_K_R.rail;
    if ("rail" in ESTIM_K_R_PRIOR) delete ESTIM_K_R_PRIOR.rail;
  }
}

function OpexJeuVillePublish(sums, year, phase)
{
  if ("rail" in sums) {
    sums = clone sums;
    delete sums.rail;
  }
  return OpexJeuVillePublishBase(sums, year, phase);
}

function OpexJeuRailIdentity(distance) { return 1.0; }

OpexJeuVilleHasPool <- "RAIL_POOL_ESTIMATE_OPEN" in this;
OpexJeuVilleSettingsBase <- OpexLoadSettings;
OpexJeuVilleChoiceBase <- OpexArbitrageApplyChoice;
::OpexArbitrageApplyChoice = OpexJeuVilleChoice;
::OpexLoadSettings = OpexJeuVilleSettings;
::OpexCatchmentScaleDemand = OpexJeuVilleScale;
if ("OpexCatchmentScaleDemandPool" in this) {
  ::OpexCatchmentScaleDemandPool = OpexJeuVilleScale;
}
::OpexAsyncCatchmentScaleDemand = OpexJeuVilleAsync;
::OpexRailLocoSwapMonthlyByCargo = OpexJeuVilleLoco;
if ((ESTIM_JEU & 31) == 31) {
  // Le bit 4 a installe le canal des bandes, meme sans vivier initial.
  ::RAIL_POOL_ESTIMATE_REVENUE_MASK = RAIL_POOL_ESTIMATE_REVENUE_MASK | 1;
  ::OpexJeuVillePublishBase <- OpexEstimPublishRevenueFactors;
  ::OpexEstimPublishRevenueFactors = OpexJeuVillePublish;
  ::OpexEstimRailRevenueFactor = OpexJeuRailIdentity;
}
