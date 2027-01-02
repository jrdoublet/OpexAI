// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// The transfer order unloads at the hub. Each moving vehicle can take
// another load on its next visit. Loading vehicles already count in room.
function OpexCentreLoadAfterReturns(stock, capacity, ...)
{
  if (!vargc) return OpexCentreLoadBeforeReturns(stock, capacity);
  local line = vargv[0];
  if (!("cityParentMode" in line) || line.cityParentMode != "rail")
    return OpexCentreLoadBeforeReturns(stock, capacity, line, vargv[1]);
  if (stock.waiting <= stock.room) return false;
  local room = stock.room;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) != AIVehicle.VS_RUNNING) continue;
    local seats = AIVehicle.GetCapacity(v, line.cargo);
    if (seats > 0) room += seats;
    if (room >= stock.waiting) return false;
  }
  // Keep the depot quote when the model for sale has changed (bit 16384).
  return OpexCentreLoadBeforeReturns({ waiting = stock.waiting, room = room },
      capacity, line, vargv[1]);
}

::OpexCentreLoadBeforeReturns <- OpexCityFeederNeedsExpansion;
::OpexCityFeederNeedsExpansion = OpexCentreLoadAfterReturns;
