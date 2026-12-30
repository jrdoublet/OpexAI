// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Meme bassin municipal aux deux bouts. La note de gare et la capacite
// du navire limitent ensuite les embarquements. Un mois a zero compte.
function OpexFerryTownPassengers(townA, townB, cargo)
{
  local a = AITown.GetLastMonthProduction(townA.id, cargo);
  local b = AITown.GetLastMonthProduction(townB.id, cargo);
  if (a < 0 || b < 0) return OpexWaterPopulationEstimate(townA, townB, cargo);
  return a + b;
}

::OpexWaterPopulationEstimate <- OpexWaterPassengers;
::OpexWaterPassengers = OpexFerryTownPassengers;
