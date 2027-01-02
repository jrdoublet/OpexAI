// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Seuls les quatre debits avant ouverture de PrepareEngineStatic passent ici.
 * La demande et le journal de construction conservent les pourcentages NoAI. Les notes apres
 * ouverture et les concurrents sont deja exprimes en octets. */
function OpexAirExistingMonthlyBeforeByLine(rawMonthly, currentRating, competition,
                                      servicePickupRate, serviceCargoRate, runwayRate)
{
  return OpexAirExistingMonthlyBeforeBeforeByLine(rawMonthly,
      OpexAirRatingPctToByteMid(currentRating), competition,
      servicePickupRate, serviceCargoRate, runwayRate);
}

/* Bit 2 : facteur de realisation AIR (k_R.air) appris sans a priori choisi.
 * L'a priori 2,00 pesant 15 annees-lignes (globals_pre.nut) est le point gagnant
 * d'une grille 1970, pas une mesure. Il double pendant des annees la recette prevue
 * des ouvertures et des renforts, que le reste de l'IA lit dans ESTIM_K_R.air.
 * Ici le coefficient initial du modele physique vaut 1 et pese une ligne. L'unite est
 * la ligne : ses annees successives ne sont pas des observations independantes.
 * Echantillon : annees de recette dont la flotte est restee, du debut a la fin,
 * celle de construction (n0), sans avion postal vivant ; une ligne deja renforcee
 * n'apprend plus rien. L'annee de construction compte au prorata : la recette
 * n'arrive qu'a la livraison, apres l'aller en charge prevu par le modele, et
 * l'exploitation est facturee chaque jour depuis l'achat. */
function OpexAirLineEstimateOpenSample(line, year, vehCount, currentRevenue)
{
  if (!("rawAirRevenueAnnual" in line) || line.rawAirRevenueAnnual <= 0) return null;
  local n0 = ("trains0" in line) ? line.trains0 : 0;
  if (n0 <= 0 || vehCount != n0 || !("year" in line) || !("vehicles" in line)) return null;
  if (("mailPlanes" in line) && line.mailPlanes != null && line.mailPlanes.len() > 0) return null;
  local age = year - line.year;
  if (age < 1) return null;
  local yearEnd = AIDate.GetDate(year, 1, 1);
  local yearStart = AIDate.GetDate(year - 1, 1, 1);
  local start = yearStart;
  if (age == 1) {
    if (!("buildDate" in line) || !("predOneWayDays" in line)) return null;
    start = line.buildDate;
  }
  local window = AIDate.GetCurrentDate() - start;
  local runCost = 0;
  local live = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
    if (AIVehicle.GetAge(v) < window) return null;
    runCost += AIVehicle.GetRunningCost(v);
    live++;
  }
  if (live != n0) return null;
  local yearDays = (yearEnd - yearStart).tofloat();
  local real = currentRevenue.tofloat();
  local exposed = yearDays;
  if (age == 1) {
    local owned = yearEnd - start;
    real += runCost * (owned / yearDays - 1.0);
    exposed = owned - line.predOneWayDays;
    if (exposed <= 0) return null;
  }
  local pred = (line.rawAirRevenueAnnual * exposed / yearDays).tointeger();
  if (pred <= 0) return null;
  return [real > 0 ? real.tointeger() : 0, pred];
}

/* Meme contrat que OpexEstimAccumulateLine. Les cumuls de ligne gardent leurs noms
 * pour que OpexEstimRecomputeRevenueFactors les relise au chargement ; pour l'AIR,
 * estimRevN vaut 1 (la ligne) et estimRevPred la recette brute exposee. */
function OpexEstimAccumulateLineByLine(line, year, vehCount, currentRevenue, sums)
{
  if (!("mode" in line) || line.mode != "air")
    return OpexEstimAccumulateLineBeforeByLine(line, year, vehCount, currentRevenue, sums);
  if (!("air" in sums)) return;
  local sample = OpexAirLineEstimateOpenSample(line, year, vehCount, currentRevenue);
  if (sample != null) {
    if (!("estimRevPred" in line)) { line.estimRevReal <- 0; line.estimRevPred <- 0; line.estimRevN <- 0; }
    line.estimRevReal += sample[0];
    line.estimRevPred += sample[1];
    line.estimRevN = 1;
  }
  if (("estimRevPred" in line) && line.estimRevPred > 0) {
    sums.air[0] += line.estimRevReal.tofloat();
    sums.air[1] += line.estimRevPred.tofloat();
    sums.air[2] += line.estimRevN;
  }
}

/* Les autres modes gardent leur a priori et son poids ; l'AIR est publie a part,
 * avec le poids d'une ligne. Meme formule, meme invalidation du catalogue aerien,
 * meme journal ESTIM_KR (line_years y compte les lignes). */
function OpexEstimPublishRevenueFactorsByLine(sums, year, phase)
{
  if (sums == null || !("air" in sums)) return OpexEstimPublishRevenueFactorsPreByLine(sums, year, phase);
  local others = {};
  foreach (m, acc in sums) if (m != "air") others.rawset(m, acc);
  OpexEstimPublishRevenueFactorsPreByLine(others, year, phase);
  local w0 = ESTIM_K_R_PRIOR_WEIGHT;
  ESTIM_K_R_PRIOR_WEIGHT = 1.0;
  local changed = false;
  try {
    changed = OpexEstimPublishRevenueFactorsPreByLine({ air = sums.air }, year, phase);
  } catch (error) {
    ESTIM_K_R_PRIOR_WEIGHT = w0;
    throw error;
  }
  ESTIM_K_R_PRIOR_WEIGHT = w0;
  return changed;
}

/* Bit 4. Le renouvellement des avions chiffre son gain de recette avec le modele de
 * flotte homogene (OpexAirEconomics avant et apres le changement).
 * ESTIM_K_R.air mesure le rapport reel/prevu pour les ouvertures. L'appliquer a
 * ce gain corrige un modele avec le biais d'un autre. Le facteur est donc mesure
 * sur le modele de flotte lui-meme et sur la ligne a moderniser : recette du
 * dernier exercice des avions du moteur remplace, presents toute l'annee, sur la
 * recette par avion que ce modele prevoit pour la flotte en place. Sans avion
 * observe sur un exercice entier, le facteur est l'identite du modele (1). */
function OpexAirLineEstimateFleetModelFactor(line, engine, modelPerPlane)
{
  if (modelPerPlane <= 0) return 1.0;
  local today = AIDate.GetCurrentDate();
  local fullYear = today - AIDate.GetDate(AIDate.GetYear(today) - 1, 1, 1);
  local real = 0;
  local planes = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetEngineType(v) != engine
        || AIVehicle.GetAge(v) < fullYear) continue;
    real += AIVehicle.GetProfitLastYear(v) + AIVehicle.GetRunningCost(v);
    planes++;
  }
  if (planes == 0) return 1.0;
  if (real <= 0) return 0.0;
  return real.tofloat() / planes / modelPerPlane;
}

/* Meme contrat et memes entrees que dans OpexEstimAirRenewProject (task_air_fleet_renew.nut). Seule
 * la recette calibree change. La cle "flotte" n'est pas un mode d'ESTIM_K_R :
 * OpexEstimVProject la compte au facteur 1, deltaR journalise reste brut. */
function OpexEstimAirRenewProjectByLine(line, vehicle, newEngine, catalog, hangar, kDec = -1)
{
  local monthly = ("airMonthlyPax" in line && line.airMonthlyPax > 0) ? line.airMonthlyPax
      : (("monthlyPax" in line) ? line.monthlyPax : 0);
  if (monthly <= 0 || line.vehicles == null || line.vehicles.len() == 0) return null;
  local distance = ("distance" in line && line.distance > 0)
      ? line.distance : AIMap.DistanceManhattan(line.stationA, line.stationB);
  if (distance <= 0) return null;
  local cargo = ("cargo" in line) ? line.cargo : catalog.paxCargo;
  local oldEngine = AIVehicle.GetEngineType(vehicle);
  local oldCapacity = AIVehicle.GetCapacity(vehicle, cargo);
  local newCapacity = AIVehicle.GetBuildWithRefitCapacity(hangar, newEngine, cargo);
  if (oldCapacity <= 0 || newCapacity <= 0) return null;
  local airport = { type = AIAirport.GetAirportType(line.stationA), price = 0, maintenance = 0 };
  local oldPlane = { id = oldEngine, speed = AIEngine.GetMaxSpeed(oldEngine),
      capacity = oldCapacity, price = AIEngine.GetPrice(oldEngine),
      runningCost = AIEngine.GetRunningCost(oldEngine) };
  local newPlane = { id = newEngine, speed = AIEngine.GetMaxSpeed(newEngine),
      capacity = newCapacity, price = AIEngine.GetPrice(newEngine),
      runningCost = AIEngine.GetRunningCost(newEngine) };
  /* Capacite du cargo apres reamenagement, comparee a cet avion meme en flotte mixte. */
  if ((AIR_REVIEW_FIX & 16) != 0 && newCapacity * newPlane.speed < oldCapacity * oldPlane.speed) return null;
  local count = line.vehicles.len();
  local before = OpexAirEconomics(catalog, airport, oldPlane, distance, monthly,
      false, 0, 0, 0, count);
  local after = OpexAirEconomics(catalog, airport, newPlane, distance, monthly,
      false, 0, 0, 0, count);
  if (before == null || after == null) return null;
  local sale = AIVehicle.GetCurrentValue(vehicle);
  if (sale < 0) sale = 0;
  local netCapital = newPlane.price - sale;
  if (netCapital < 0) netCapital = 0;
  local years = AIEngine.GetMaxAge(newEngine).tofloat() / 365.0;
  if (years <= 0) return null;
  local deltaR = (after.revenueAnnual - before.revenueAnnual).tofloat() / count;
  local k = OpexAirLineEstimateFleetModelFactor(line, oldEngine, before.revenueAnnual.tofloat() / count);
  return OpexEstimVProject("air", deltaR, newPlane.runningCost - oldPlane.runningCost,
      netCapital / years, netCapital, kDec, { flotte = k * deltaR });
}

function OpexAirLineEstimateInstall(mask)
{
  if ((mask & 1) && OpexAirExistingMonthlyBefore != OpexAirExistingMonthlyBeforeByLine) {
    ::OpexAirExistingMonthlyBeforeBeforeByLine <- OpexAirExistingMonthlyBefore;
    ::OpexAirExistingMonthlyBefore = OpexAirExistingMonthlyBeforeByLine;
  }
  if ((mask & 2) && OpexEstimAccumulateLine != OpexEstimAccumulateLineByLine) {
    ESTIM_K_R_PRIOR.air = 1.0;
    ESTIM_K_R.air = 1.0;
    ::OpexEstimAccumulateLineBeforeByLine <- OpexEstimAccumulateLine;
    ::OpexEstimAccumulateLine = OpexEstimAccumulateLineByLine;
    ::OpexEstimPublishRevenueFactorsPreByLine <- OpexEstimPublishRevenueFactors;
    ::OpexEstimPublishRevenueFactors = OpexEstimPublishRevenueFactorsByLine;
  }
  if (mask & 4) ::OpexEstimAirRenewProject <- OpexEstimAirRenewProjectByLine;
}
