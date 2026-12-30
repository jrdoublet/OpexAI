// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le nombre de camions vient du premier calcul. Pour estimer les recettes,
// la gare voit passer ces camions, meme si les quais pourraient en recevoir plus.
function OpexRoadFleetEconomics(catalog, cargo, distance, monthlyUnits, engine, kind,
                                routeDistance = null, fleetCapOverride = 0)
{
  local plan = OpexRoadCapacityEconomics(catalog, cargo, distance, monthlyUnits, engine,
      kind, routeDistance, fleetCapOverride);
  if (kind != "freight" || plan == null) return plan;
  local assumed = plan.roadBerthCapacity;
  if (fleetCapOverride > assumed) assumed = fleetCapOverride;
  if (plan.trains == assumed) return plan;

  local cycle = 2 * plan.oneWayDays;
  local rating = OpexStationRatingForHeadway(cycle.tofloat() / plan.trains);
  local offered = monthlyUnits * rating / 100;
  local capacity = plan.trains * engine.capacity * OpexLoadedTripsPerMonth(plan.oneWayDays, cycle, false);
  local carried = (offered < capacity ? offered : capacity).tointeger();
  if (carried == plan.carried) return plan;
  plan.carried = carried;
  plan.revenueAnnual = (12 * carried * OpexCargoIncomeUnit(cargo, distance, plan.transitDays)).tointeger();
  plan.profitAnnual = plan.revenueAnnual - plan.runningAnnual - plan.amortAnnual;
  if (TRANSIT_COST_PERMILLE > 0)
    plan.immobilise = plan.revenueAnnual * cycle * TRANSIT_COST_PERMILLE / 365000;
  local total = plan.capital + plan.immobilise;
  plan.roi = plan.profitAnnual > 0 && total > 0 ? plan.profitAnnual * 1000 / total : 0;
  return plan;
}

::OpexRoadCapacityEconomics <- OpexRoadLineEconomics;
::OpexRoadLineEconomics = OpexRoadFleetEconomics;
