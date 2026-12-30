// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Une seule gare dessert l'industrie. Compter ce que l'industrie lui a
// remis le mois dernier, meme si le train n'a pas encore tout emporte.
// En concurrence, le total de l'industrie inclut aussi le fret des voisins.
function OpexFreightDispatches(line)
{
  local industry = OpexRailGrowIndustry(line);
  if (!AIIndustry.IsValidIndustry(industry)
      || AIIndustry.GetAmountOfStationsAround(industry) != 1)
    return OpexRailGrowMonthlyBeforeDispatches(line);
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station) || !AIStation.HasCargoRating(station, line.cargo))
    return OpexRailGrowMonthlyBeforeDispatches(line);
  local sent = AIIndustry.GetLastMonthTransported(industry, line.cargo);
  return sent >= 0 ? sent.tofloat() : OpexRailGrowMonthlyBeforeDispatches(line);
}

::OpexRailGrowMonthlyBeforeDispatches <- OpexRailGrowMonthly;
::OpexRailGrowMonthly = OpexFreightDispatches;
