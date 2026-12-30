// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut (R11) : economie historique des routes et reconciliation de construction. */
/* Economie et dimensionnement optimal de flotte selon les caracteristiques du vehicule.
 * serviceScan reste un argument positionnel, toujours false : il leve le plafond d'appareils. */
function OpexAirEconomics(catalog, airport, plane, distance, monthlyPax,
                          infrastructureMaintenance, maxCapital, newAirportCount = 2,
                          opcodePadding = 0, fixedPlanes = 0, targetSizing = false,
                          serviceScan = false)
{
  local trip = OpexAirTripModel(plane.speed, plane.capacity, distance, plane.id, airport.type);
  local oneWayDays = trip.oneWayDays;
  local roundTripDays = trip.roundTripDays;
  local tripsPerMonth = trip.tripsPerMonth;
  local capacityPerPlane = trip.capacityPerPlane;
  if (capacityPerPlane <= 0) return null;
  local incomeDays = OpexCeilDiv(oneWayDays, 1);
  /* En soute, ~15 % du tarif postal par passager. */
  local incomePerUnit = OpexAirFarePerPax(catalog, plane, distance, incomeDays);
  local airportMaintenanceAnnual =
      infrastructureMaintenance ? 12 * newAirportCount * airport.maintenance : 0;
  local airportAmortAnnual = (newAirportCount * airport.price * INFRA_AMORT_PCT / 100) / 30;
  local best = null;
  /* Plafond d'appareils initial : le portefeuille flotte demarre a un seul avion. */
  local isSmall = (airport.type == AIAirport.AT_SMALL || airport.type == AIAirport.AT_COMMUTER);
  local multiPlaneMax = (newAirportCount == 2) ? 3 : (isSmall ? 4 : 6);
  local maxAllowed = (targetSizing || serviceScan) ? multiPlaneMax
      : 1;
  /* Dimensionnement cible selon le volume passagers */
  local targetPlanes = OpexCeilDiv(monthlyPax, capacityPerPlane.tointeger());
  if (targetPlanes < 1) targetPlanes = 1;
  if (targetPlanes > maxAllowed) targetPlanes = maxAllowed;
  /* Apres chantier, la flotte existe deja : mesurer son economie ne doit pas proposer un
   * nombre theorique d'avions different de celui effectivement livre. */
  if (fixedPlanes > 0) targetPlanes = fixedPlanes;

  local firstPlanes = fixedPlanes > 0 ? fixedPlanes : 1;
  for (local planes = firstPlanes; planes <= targetPlanes; planes++) {
    local capital = newAirportCount * airport.price + planes * plane.price;
    if (maxCapital > 0 && capital > maxCapital) break;
    local headwayDays = roundTripDays / planes;
    local stationRating = OpexStationRatingForHeadway(headwayDays);
    local offered = (monthlyPax * stationRating) / 100.0;
    local monthlyCapacity = planes * capacityPerPlane;
    local carried = (offered < monthlyCapacity ? offered : monthlyCapacity).tointeger();
    local revenueAnnual = (12 * carried * incomePerUnit).tointeger();
    local runningAnnual = planes * plane.runningCost + airportMaintenanceAnnual;
    local lifeYears = OpexAirPlaneLifeYears(plane);
    local amortAnnual = planes * plane.price / lifeYears + airportAmortAnnual;
    local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
    local immobilise = (TRANSIT_COST_PERMILLE > 0)
        ? (revenueAnnual * roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
    local totalCapital = capital + immobilise;
    local roi = totalCapital > 0 ? (profitAnnual * 1000) / totalCapital : 0;
    if (best == null || profitAnnual > best.profitAnnual ||
        (profitAnnual == best.profitAnnual && roi > best.roi)) {
      best = {
        planes = planes, profitAnnual = profitAnnual, revenueAnnual = revenueAnnual,
        runningAnnual = runningAnnual, amortAnnual = amortAnnual, capital = capital,
        immobilise = immobilise, roi = roi,
        oneWayDays = oneWayDays, roundTripDays = roundTripDays, headwayDays = headwayDays,
        stationRating = stationRating, tripsPerMonth = tripsPerMonth,
        monthlyCapacity = monthlyCapacity, carried = carried,
      };
    }
  }

  return best;
}

function OpexAirPlaneLifeYears(plane)
{
  local years = 20;
  if (("ageYears" in plane) && plane.ageYears > 0) {
    years = plane.ageYears;
  } else if (("id" in plane) && AIEngine.IsValidEngine(plane.id)) {
    local maxAge = AIEngine.GetMaxAge(plane.id);
    if (maxAge >= 365) years = (maxAge / 365).tointeger();
  }
  return years >= 1 ? years : 1;
}

/* G4 : Reconcile le contrat economique d'une ligne air avec ce qui a ete effectivement pose.
 * Les arrets joints n'ajoutent que leur bassin marginal hors couverture de l'aeroport et la flotte
 * est figee au nombre reellement construit. Le cout comptable final remplace le capital estime,
 * puis amortissement, profit et ROI sont derives ensemble. */
function OpexAirReconcileActualBuild(catalog, plan, result)
{
  if (plan == null || result == null || !("economics" in plan)) return;
  local actualPlanes = ("vehicles" in result && result.vehicles != null) ? result.vehicles.len() : 0;
  if (actualPlanes <= 0) return;
  local baseMonthly = ("monthlyPax" in plan) ? plan.monthlyPax : 0;
  local joinedMonthly = 0;
  local monthlyPax = baseMonthly + joinedMonthly;
  if (monthlyPax < 10) monthlyPax = 10;
  local newAirports = (("reuseA" in plan) && plan.reuseA ? 0 : 1)
      + (("reuseB" in plan) && plan.reuseB ? 0 : 1);
  /* C121 causal ne doit jamais etre reecrit par l'economie AIR legacy apres le
   * chantier. OpexBuildAirRoute vient de publier la soute PASS/MAIL exacte dans
   * C121_AIR_ENGINE_CAPACITY_OBS : reutiliser donc le meme modele C121, flotte
   * figee au nombre effectivement construit. */
  local economics = ("airRouteDemand" in plan)
      ? OpexAirEngineEconomics(catalog, plan, plan.plane, actualPlanes)
      : OpexAirEconomics(catalog, plan.airport, plan.plane, plan.distance, monthlyPax,
          AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0,
          0, newAirports, 0, actualPlanes);
  if (economics == null) return;

  if (("actualCost" in result) && result.actualCost > 0) {
    local vehicleFloor = actualPlanes * plan.plane.price;
    local actualCapital = result.actualCost;
    if (actualCapital < vehicleFloor) actualCapital = vehicleFloor;
    local capitalDelta = actualCapital - economics.capital;
    economics.capital = actualCapital;
    economics.amortAnnual += ((capitalDelta * INFRA_AMORT_PCT / 100) / 30);
    economics.profitAnnual = economics.revenueAnnual - economics.runningAnnual - economics.amortAnnual;
    local totalCapital = economics.capital + economics.immobilise;
    economics.roi = totalCapital > 0 ? (economics.profitAnnual * 1000) / totalCapital : 0;
  }
  plan.monthlyPax = monthlyPax;
  plan.planes = actualPlanes;
  plan.capital = economics.capital;
  plan.economics = economics;
}

/* G4/B9 : contrat pre-chantier des arrets joints.
 * Les arrets sont optionnels et leur cout exact depend du site et d'eventuelles depenses
 * d'autorite locale. Le 5x6 B9 a invalide BT_BUS_STOP comme estimateur du cout traversant.
 * On ne melange donc plus un faux cout connu avec une demande inconnue : les deux restent
 * nuls a l'election et sont remplaces par leurs valeurs mesurees apres chantier. */
function OpexAirReserveJoinedStops(catalog, plan)
{
  if (plan == null || !("economics" in plan)) return;
  /* B9/08.6 : extension optionnelle apres le coeur aeroport+avion. Le 5x6
   * mesure 450..2250 GBP par arret selon le site/autorite : BT_BUS_STOP n'est
   * pas une reserve exacte. Avant chantier, cout ET demande joints restent a
   * zero ; apres chantier, actualCost et catchment union reel sont reconcilies. */
  plan.joinedStopReserve <- 0;
}
