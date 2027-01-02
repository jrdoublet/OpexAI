// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Un depart de ce cote par aller-retour. Limiter le trafic mensuel
// aux avions de la ligne avant d'appliquer la part de places libres.
function OpexShuttleFlightCapacity(line, cargo)
{
  if (!("predOneWayDays" in line) || line.predOneWayDays == null
      || line.predOneWayDays <= 0) return null;
  local room = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    // VS_IN_DEPOT est un arret au hangar, pas un passage pour entretien.
    local state = AIVehicle.GetState(v);
    if (state == AIVehicle.VS_CRASHED || state == AIVehicle.VS_STOPPED
        || state == AIVehicle.VS_IN_DEPOT) continue;
    local capacity = AIVehicle.GetCapacity(v, cargo);
    if (capacity > 0) room += capacity;
  }
  return room * OpexEstimDaysPerMonth() / (2.0 * line.predOneWayDays);
}

function OpexShuttleValueByPlane(catalog, line, town, cargo, fill, days, monthly)
{
  return OpexShuttleValueBeforeCapacity(catalog, line, town, cargo, fill, days,
      OpexShuttleFlightCapacity(line, cargo));
}

::OpexShuttleValueBeforeCapacity <- OpexAirTownShuttleValue;
::OpexAirTownShuttleValue = OpexShuttleValueByPlane;
