// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// At the road vehicle limit the game refuses every extra bus. Ask first:
// the recovery ticket of a refused bus is a line to save, to revise and to
// remove a month later, for each line with a full load waiting.
OpexBeforeFeederSlots <- OpexCityFeederCentreAddVehicle;
function OpexFeederSlotsAdd(owner, line, year, action, reason, mark)
{
  if (OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1))
    return OpexBeforeFeederSlots(owner, line, year, action, reason, mark);
  if (DECISION_LOG) OpexCityFeederCentreNote("skip", "slots", line.sourceTownId, line.cargo,
      " line=" + line.lineId + " for=" + action, mark);
  return false;
}
::OpexCityFeederCentreAddVehicle = OpexFeederSlotsAdd;
