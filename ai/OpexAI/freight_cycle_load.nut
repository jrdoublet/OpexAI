// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Une rotation de la rame en service, y compris chargement et dechargement.
// Le fret deja present donne un minimum : il peut provenir du meme cycle.
function OpexFreightCycleSupply(line, wagon, distance, speed)
{
  local cycle = 2.0 * distance.tofloat() / (0.036 * speed) + OpexRailStationDwellDays(wagon);
  local units = OpexRailGrowMonthly(line) * cycle / OpexEstimDaysPerMonth();
  local station = AIStation.GetStationID(line.stationA);
  if (AIStation.IsValidStation(station)) {
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    if (waiting > units) return waiting;
  }
  return units;
}

function OpexFreightCycleUnits(line, vehicle, wagon, number)
{
  local current = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  if (current == null || wagon == null || wagon.capacity <= 0) return -1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(current, wagon, number, distance);
  if (speed <= 0) return -1;
  return OpexFreightCycleSupply(line, wagon, distance, speed);
}

function OpexFreightCycleTarget(line, wagon, number, maxWagons, speed)
{
  if (wagon.capacity <= 0 || speed <= 0) return number + 1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local units = OpexFreightCycleSupply(line, wagon, distance, speed);
  local target = OpexCeilDiv(units, wagon.capacity);
  if (target < number + 1) target = number + 1;
  if (target > maxWagons) target = maxWagons;
  return target;
}

::OpexRailGrowUnits = OpexFreightCycleUnits;
::OpexRailFillTarget = OpexFreightCycleTarget;
