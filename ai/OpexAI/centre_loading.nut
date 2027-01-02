// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// At the source, OpexCityFeederSourceStock already deducted free seats
// from the queue. A vehicle filling those seats is doing its job. A full
// vehicle at rest or any other stationary vehicle still blocks cloning.
function OpexCentreBlockedOnRoad(line)
{
  if (!("cityParentMode" in line) || line.cityParentMode != "rail"
      || !AIMap.IsValidTile(line.stationA)) return OpexCentreStoppedBeforeLoading(line);
  local src = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(src)) return OpexCentreStoppedBeforeLoading(line);
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    local state = AIVehicle.GetState(v);
    if (state == AIVehicle.VS_CRASHED || AIVehicle.GetCurrentSpeed(v) != 0) continue;
    if (state != AIVehicle.VS_AT_STATION || AIStation.GetStationID(AIVehicle.GetLocation(v)) != src
        || AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) != 0
        || AIVehicle.GetCapacity(v, line.cargo) <= AIVehicle.GetCargoLoad(v, line.cargo)) return true;
  }
  return false;
}

::OpexCentreStoppedBeforeLoading <- OpexCityFeederCentreStationary;
::OpexCityFeederCentreStationary = OpexCentreBlockedOnRoad;
