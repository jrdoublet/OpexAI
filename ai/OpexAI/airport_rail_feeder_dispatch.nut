// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Recovery of legacy airport_rail_feeder_recovery records. task_road.nut
 * still calls this path; the former feeder producer is no longer present.
 * Existing identity/shared-use guards keep a live recovery record pending
 * when its train's orders cannot be safely cleared. */

function OpexAirportRailFeederRecover(owner)
{
  local pending = false;
  for (local i = owner._lines.len() - 1; i >= 0; i--) {
    local line = owner._lines[i];
    if (!("purpose" in line) || line.purpose != "airport_rail_feeder_recovery") continue;
    local v = ("vehicle" in line) ? line.vehicle : null;
    if (v != null && AIVehicle.IsValidVehicle(v)) {
      /* ID recycling after Save/Load must never make us clear a train's
       * orders after another service has taken ownership of that ID. */
      local ownVehicles = AIVehicleList();
      if (!ownVehicles.HasItem(v)
          || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL
          || !("recoveryEngine" in line)
          || line.recoveryEngine != AIVehicle.GetEngineType(v)) {
        pending = true;
        continue;
      }
      local shared = false;
      foreach (other in owner._lines) {
        if (other == null || other == line) continue;
        if (("vehicle" in other) && other.vehicle == v) shared = true;
        if (("vehicles" in other) && other.vehicles != null)
          foreach (known in other.vehicles)
            if (known == v) shared = true;
      }
      if (shared) { pending = true; continue; }
      if (!AIVehicle.IsStoppedInDepot(v)) {
        AIVehicle.SendVehicleToDepot(v);
        pending = true;
        continue;
      }
      if (!OpexAirportRailFeederClearOrders(v)) { pending = true; continue; }
    }
    if ("_prepareSaveRemoval" in owner) owner._prepareSaveRemoval(i);
    owner._lines.remove(i);
    owner._bumpLayerRevision("lines", false);
  }
  return pending;
}
