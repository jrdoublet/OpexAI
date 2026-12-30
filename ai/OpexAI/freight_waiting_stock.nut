// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le fret deja en gare compte aussi pour le deuxieme wagon et les suivants.
// Chaque longueur est une solution de rechange, le stock ne se cumule pas.
function OpexFreightEquipmentWithStock(line, vehicle, wagon, number, n, waiting, kDec)
{
  return OpexRailGrowSelectEquipment(line, vehicle, wagon, n, false, waiting, kDec);
}

function OpexRailFillPlanWithStock(line, vehicle, wagon, number, maxWagons, waiting = 0, kDec = -1)
{
  if (waiting <= 0) {
    local station = AIStation.GetStationID(line.stationA);
    if (AIStation.IsValidStation(station))
      waiting = AIStation.GetCargoWaiting(station, line.cargo);
    if (waiting <= 0) return OpexRailFillPlanBeforeStock(line, vehicle, wagon, number, maxWagons, 0, kDec);
  }
  // Seul le devis de la rame change. Le calcul du quai reste intact.
  local pricing = { plan = OpexRailFillPlanBeforeStock, OpexRailGrowEquipment = OpexFreightEquipmentWithStock };
  return pricing.plan(line, vehicle, wagon, number, maxWagons, waiting, kDec);
}

::OpexRailFillPlanBeforeStock <- OpexRailFillPlan;
::OpexRailFillPlan = OpexRailFillPlanWithStock;
