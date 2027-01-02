// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// At opening the first vehicle is registered. Compare its estimated
// monthly lift (as in the feeder trace) with production at this stop.
// The monthly review can still add a vehicle if a queue builds up.
function OpexCentreAddByDemand(owner, line, year, action, reason, mark)
{
  if (action == "vehicle" && ("cityParentMode" in line) && line.cityParentMode == "rail"
      && line.cityDemand >= 0 && line.capacity > 0
      && line.distance > 0 && AIVehicle.IsValidVehicle(line.vehicle)) {
    local speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(line.vehicle));
    if (speed > 0) {
      local cycle = 2.0 * line.distance * OpexDaysPerTile(speed, 0);
      if (line.cityDemand * cycle <= line.capacity * OpexEstimDaysPerMonth()) return false;
    }
  }
  return OpexCentreAddBeforeDemand(owner, line, year, action, reason, mark);
}

::OpexCentreAddBeforeDemand <- OpexCityFeederCentreAddVehicle;
::OpexCityFeederCentreAddVehicle = OpexCentreAddByDemand;
