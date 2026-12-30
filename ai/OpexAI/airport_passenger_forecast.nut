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
      || !("paxTownTilesA" in demand) || !("paxTownTilesB" in demand)
      || demand.paxTownTilesA <= 0 || demand.paxTownTilesB <= 0) return;
  plan.monthlyPax = demand.paxA + demand.paxB;
}

::OpexAirReconcileBeforeCatchment <- OpexAirReconcileActualBuild;
::OpexAirReconcileActualBuild = OpexAirReconcileCatchment;
