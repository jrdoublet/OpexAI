// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le demi-cycle inclut l'attente aux pistes. Pour le billet, reprendre
// le trajet physique du modele qui a servi a prevoir ce cycle.
function OpexShuttleFlightValue(catalog, line, town, cargo, fill, days, monthly)
{
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    local physical = ("planeId" in line) && line.planeId != null
        ? OpexAirProbePhysicalOneWay(line, line.planeId) : -1;
    days = OpexCeilDiv(physical > 0 ? physical : line.predOneWayDays, 1);
  }
  return OpexShuttleValueBeforeFlight(catalog, line, town, cargo, fill, days, monthly);
}

::OpexShuttleValueBeforeFlight <- OpexAirTownShuttleValue;
::OpexAirTownShuttleValue = OpexShuttleFlightValue;

// Le classement examine les deux cargaisons des deux bouts a la suite.
// Le trajet ne depend ni du bout ni du cargo. Ne rien garder entre listes.
function OpexShuttleLineFlight(line, engine)
{
  if (line != this.flightLine) {
    this.flightDays = ::OpexAirProbePhysicalOneWay(line, engine);
    this.flightLine = line;
  }
  return this.flightDays;
}

function OpexShuttleListByFlight(owner)
{
  local view = { flightLine = null, flightDays = null, rank = OpexShuttleListBeforeFlight,
      OpexAirProbePhysicalOneWay = OpexShuttleLineFlight };
  return view.rank(owner);
}

if ("OpexAirTownShuttleList" in this) {
  ::OpexShuttleListBeforeFlight <- OpexAirTownShuttleList;
  ::OpexAirTownShuttleList = OpexShuttleListByFlight;
}
