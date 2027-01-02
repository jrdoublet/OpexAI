// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Meme bassin municipal aux deux bouts. La note de gare et la capacite
// du navire limitent ensuite les embarquements. Un mois a zero compte.
function OpexFerryTownPassengers(townA, townB, cargo)
{
  local a = AITown.GetLastMonthProduction(townA.id, cargo);
  local b = AITown.GetLastMonthProduction(townB.id, cargo);
  if (a < 0 || b < 0) return OpexWaterPopulationEstimate(townA, townB, cargo);
  // Le BFS peut suspendre la recherche. Les deux releves voyagent
  // avec la paire, y compris si une autre recherche commence entre-temps.
  return { a = a, b = b };
}

function OpexFerryByDirection(catalog, distance, tariff, order, demand)
{
  if (typeof demand != "table")
    return OpexWaterCombinedQuote(catalog, distance, tariff, order, demand);
  local best = null;
  local single = { ships = [null], paxCargo = catalog.paxCargo,
      costDock = catalog.costDock, costWaterDepot = catalog.costWaterDepot };
  local total = demand.a + demand.b;
  local light = demand.a < demand.b ? demand.a : demand.b;
  foreach (ship in catalog.ships) {
    single.ships[0] = ship;
    local q = OpexWaterCombinedQuote(single, distance, tariff, order, total);
    if (q == null) continue;
    // Un seul embarquement par sens et par rotation (mois de 30 jours
    // du devis). Les places libres au retour ne servent pas a l'aller.
    // Le devis commun borne deja le total et applique la note une fois.
    local seats = ship.capacity * 30.0 / q.roundTripDays;
    if (q.carried > seats + light * q.stationRating / 100) {
      local capped = light + seats * 100 / q.stationRating;
      q = OpexWaterCombinedQuote(single, distance, tariff, order, capped);
    }
    if (best == null || q.roi > best.roi ||
        (q.roi == best.roi && q.profitAnnual > best.profitAnnual)) best = q;
  }
  return best;
}

::OpexWaterPopulationEstimate <- OpexWaterPassengers;
::OpexWaterPassengers = OpexFerryTownPassengers;
::OpexWaterCombinedQuote <- OpexWaterEconomics;
::OpexWaterEconomics = OpexFerryByDirection;
