// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded before rail_pax_stops. Only its deferred opening supplies a
// candidate. Without it (including small maps), keep the ordinary builder.
RAIL_STOPS_OPENING <- null;
function OpexRailStopsBeforeFirstQuote(platform, station, town, cargo, limit)
{
  local c = RAIL_STOPS_OPENING;
  // Leave the entire catchment to OpexPlaceJoinedStopsWithinSpread.
  // It prices uncovered houses against spare seats and the actual quote.
  if (c != null && c.kind == "pax" && MODE_RAIL && CANDIDATE_SLICES_MODE > 0
      && limit > 0 && platform != null && AIStation.IsValidStation(station)
      && AITown.IsValidTown(town) && c.trains > 0 && c.perTrain > 0
      && c.headwayDays > 0 && c.stationRating > 0
      && AIGameSettings.GetValue("station.distant_join_stations")
      && AITown.GetHouseCount(town) > 0 && AITown.GetLastMonthProduction(town, cargo) > 0
      && OpexCargoIncomeUnit(cargo, c.distance, OpexCeilDiv(c.oneWayDays, 1)) > 0) return 0;
  return OpexRailStopsBeforeOpeningQuote(platform, station, town, cargo, limit);
}

::OpexRailStopsBeforeOpeningQuote <- OpexPlaceJoinedStops;
::OpexPlaceJoinedStops = OpexRailStopsBeforeFirstQuote;
