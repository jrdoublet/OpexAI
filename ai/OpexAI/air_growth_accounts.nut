// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Meme unite que le devis : une annee de service (GetMaxAge / 365).
// GetRunningCost est deja annuel ; seul le profit est a ramener a 365 jours.
const AIR_SERVICE_YEAR_DAYS = 365;

function OpexAirGrowthReference(line, now, first)
{
  if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) return null;
  local year = AIDate.GetYear(now);
  local start = AIDate.GetDate(year - 1, 1, 1);
  local full = AIDate.GetDate(year, 1, 1) - start;
  local profit = 0;
  local running = 0;
  for (local i = 0; i < line.vehicles.len(); i++) {
    local v = line.vehicles[i];
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) return null;
    local age = AIVehicle.GetAge(v);
    if (age < 0 || (first && age < AIR_SERVICE_YEAR_DAYS)) return null;
    local earned = AIVehicle.GetProfitLastYear(v);
    // OpenTTD 15.3, Vehicle::CopyVehicleConfigAndStatistics : l'echange
    // automatique copie les deux profits mais remet l'age a zero. La
    // flotte est en service au moins depuis son dernier changement de
    // taille. Ne pas annualiser un exercice herite sur le seul avion neuf.
    if (earned != 0 && now - age > start) {
      local since = ("lastAirFleetDate" in line) ? line.lastAirFleetDate
          : (("buildDate" in line) ? line.buildDate : 0);
      if (since > 0 && since < now - age) age = now - since;
    }
    if (age == 0) return null;
    local days = full;
    // Si l'avion a commence en cours d'exercice, les deux compteurs
    // couvrent toute sa vie. Sinon ne prendre que l'exercice clos.
    if (now - age > start) {
      earned += AIVehicle.GetProfitThisYear(v);
      days = age;
    }
    if (first && earned <= 0) return null;
    profit += earned * AIR_SERVICE_YEAR_DAYS / days;
    running += AIVehicle.GetRunningCost(v);
  }
  return { profit = profit, revenue = profit + running };
}

// Un seul achat par devis du portefeuille. Figer les compteurs avant les
// commandes, qui peuvent finir apres le passage au premier janvier.
function OpexBuildFleetAccounted(year, project, rank, discards, builtKeys = null)
{
  local entry = project != null ? project.payload : null;
  local line = entry != null ? entry.line : null;
  if (line == null || ("crashEngine" in entry) || !("baseVehicles" in entry))
    return this._buildFleetBeforeAccounts(year, project, rank, discards, builtKeys);

  local now = AIDate.GetCurrentDate();
  local first = (GAME_DATA_RULES & 256) && !("lastAirFleetYear" in line);
  // Plusieurs renforts sur stock peuvent preceder le bilan. Garder
  // la reference anterieure au premier achat et amortir chaque livraison.
  local pending = ("airGrowthReviewYear" in line) && ("airGrowthAmortization" in line)
      && ("planesBeforeAirGrowth" in line) && entry.baseVehicles > line.planesBeforeAirGrowth;
  local ref = pending ? { profit = line.profitBeforeAirGrowth, revenue = line.revenueBeforeAirGrowth }
      : OpexAirGrowthReference(line, now, first);
  local before = pending ? line.planesBeforeAirGrowth : entry.baseVehicles;
  local amort = pending ? line.airGrowthAmortization : 0;
  // Un projet conserve peut avoir perdu son benefice ou change d'avion.
  if (first && ref == null) return { outcome = "rejected", discards = discards };
  local costs = AIAccounting();
  local result = this._buildFleetBeforeAccounts(year, project, rank, discards, builtKeys);
  if (result.outcome != "built" || line.vehCount != entry.baseVehicles + 1 || ref == null) return result;
  local engine = AIVehicle.GetEngineType(line.vehicles.top());
  local paid = costs.GetCosts();
  // La sonde de depenses possede son propre AIAccounting imbrique.
  if (paid <= 0) {
    local hangar = AIAirport.GetHangarOfAirport(line.stationA);
    paid = OpexAirReinforcementCost(line, hangar, engine, AIEngine.GetPrice(engine));
    if (paid == null || paid <= 0) return result;
  }
  line.profitBeforeAirGrowth <- ref.profit;
  line.revenueBeforeAirGrowth <- ref.revenue;
  line.planesBeforeAirGrowth <- before;
  line.airGrowthAmortization <- amort + paid / OpexAirPlaneLifeYears({ id = engine });
  // Comme task_projects : attendre l'exercice entier suivant la livraison.
  line.airGrowthReviewYear <- line.lastAirFleetYear + 2;
  return result;
}

function OpexAirAnnualGrowth(line, year, vehCount, profit, revenue)
{
  if ("airGrowthAmortization" in line) {
    local days = AIDate.GetDate(year, 1, 1) - AIDate.GetDate(year - 1, 1, 1);
    local annual = profit * AIR_SERVICE_YEAR_DAYS / days;
    revenue += annual - profit;
    // Neutraliser la deduction d'ouverture dans le cumul commun sans
    // modifier l'amortissement des avions d'origine.
    profit = annual - line.airGrowthAmortization;
    if (("depreciationPerPlane" in line) && line.depreciationPerPlane > 0)
      profit += line.depreciationPerPlane * (vehCount - line.planesBeforeAirGrowth);
    delete line.airGrowthAmortization;
  }
  OpexAirGrowthCalendarReport(line, year, vehCount, profit, revenue);
}

OpexAI._buildFleetBeforeAccounts <- OpexAI._buildFleetUnits;
OpexAI._buildFleetUnits <- OpexBuildFleetAccounted;
::OpexAirGrowthCalendarReport <- OpexAirObserveLineMarginal;
::OpexAirObserveLineMarginal = OpexAirAnnualGrowth;
