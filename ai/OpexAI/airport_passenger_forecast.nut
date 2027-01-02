// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A la mise en service, garder pour la flotte la demande des quartiers
// desservis. Le plan a deja reparti la production du mois entre les lignes
// de chaque aeroport. La note de gare sera appliquee au choix de l'avion.
function OpexAirReconcileCatchment(catalog, plan, result)
{
  OpexAirReconcileBeforeCatchment(catalog, plan, result);
  if (plan == null || !("airRouteDemand" in plan) || !("monthlyPax" in plan)
      || result == null || !("vehicles" in result) || result.vehicles == null
      || result.vehicles.len() == 0) return;
  local demand = plan.airRouteDemand;
  // Sans releve des deux villes, conserver la prevision de depart.
  if (demand == null || !("paxA" in demand) || !("paxB" in demand)
      || demand.paxA == null || demand.paxB == null || demand.paxA < 0 || demand.paxB < 0
      || !("paxTownTilesA" in demand) || !("paxTownTilesB" in demand)
      || demand.paxTownTilesA <= 0 || demand.paxTownTilesB <= 0) return;
  plan.monthlyPax = demand.paxA + demand.paxB;
  if (plan.monthlyPax == 0) result.retryCatchment <- true;
}

::OpexAirReconcileBeforeCatchment <- OpexAirReconcileActualBuild;
::OpexAirReconcileActualBuild = OpexAirReconcileCatchment;

// Une desserte ouverte grace au courrier peut ne transporter aucun
// voyageur le premier mois. Conserver le partage des deux quartiers.
function OpexAirAttachCatchment(line, id, plan, result)
{
  OpexAirAttachBeforeCatchment(line, id, plan, result);
  if (line == null) return;
  // L'agrandissement reutilise cette ligne. Son zero signifie "inconnu"
  // pour OpexAirUpgradeFloor, sans nouveau releve a faire.
  if ("airRetryDivA" in line) delete line.airRetryDivA;
  if ("airRouteDivB" in line) delete line.airRouteDivB;
  if (plan == null || result == null || !("retryCatchment" in result) || plan.monthlyPax != 0) return;
  local d = plan.airRouteDemand;
  // Garder le premier diviseur meme sans partage : il signale le releve en attente.
  line.airRetryDivA <- ("routeDivA" in d) && d.routeDivA > 1 ? d.routeDivA : 1;
  if (("routeDivB" in d) && d.routeDivB > 1) line.airRouteDivB <- d.routeDivB;
}

function OpexAirReadCatchment(tile, cargo, routes)
{
  if (tile == null || !AIAirport.IsAirportTile(tile)) return 0;
  local station = AIStation.GetStationID(tile);
  if (!AIStation.IsValidStation(station)) return 0;
  local town = AIStation.GetNearestTown(station);
  if (!AITown.IsValidTown(town) || AITown.GetLastMonthProduction(town, cargo) <= 0) return 0;
  local demand = OpexAirTownUnionMonthly({id=town}, tile,
      AIAirport.GetAirportType(tile), cargo, [], station);
  return demand.monthly / routes;
}

function OpexAirRetryForecast(line)
{
  local forecast = OpexAirForecastBeforeRetry(line);
  if (forecast != 0 || !("airRetryDivA" in line) || !("airMonthlyPax" in line) || line.airMonthlyPax != 0
      || !("stationA" in line) || !("stationB" in line) || !("cargo" in line)) return forecast;
  local a = OpexAirReadCatchment(line.stationA, line.cargo, line.airRetryDivA);
  local b = OpexAirReadCatchment(line.stationB, line.cargo, ("airRouteDivB" in line) ? line.airRouteDivB : 1);
  if (a + b > 0) {
    OpexAirMailDropProjection(line);
    line.airMonthlyPax = a + b;
    delete line.airRetryDivA;
    if ("airRouteDivB" in line) delete line.airRouteDivB;
  }
  return line.airMonthlyPax;
}

function OpexAirRetryMargin(line, catalog, have, neighbours)
{
  if (line != null && ("airMonthlyPax" in line) && line.airMonthlyPax == 0) OpexAirRetryForecast(line);
  return OpexAirMarginBeforeRetry(line, catalog, have, neighbours);
}

::OpexAirAttachBeforeCatchment <- OpexAirAttachLineEconShadow;
::OpexAirAttachLineEconShadow = OpexAirAttachCatchment;
::OpexAirForecastBeforeRetry <- OpexAirRenewForecast;
::OpexAirRenewForecast = OpexAirRetryForecast;
::OpexAirMarginBeforeRetry <- OpexAirMarginalNextPlane;
::OpexAirMarginalNextPlane = OpexAirRetryMargin;
