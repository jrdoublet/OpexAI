// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A closure event confirms a lost source, but another industry can
// supply the same station. Check the actual catchment and the last
// loads before giving up a second year of observation. Unknown readings
// and lines with another cargo or another loading platform keep it.
function OpexFreightSourceEmpty(line)
{
  if (("cargo2" in line) || (("stationA2" in line) && line.stationA2 != null)
      || !("stationA" in line) || !("vehicles" in line) || line.vehicles == null
      || line.vehicles.len() == 0 || !AICargo.IsValidCargo(line.cargo)) return false;
  local station = OpexLineStationId(line, "A");
  if (station < 0 || AIStation.GetCargoWaiting(station, line.cargo) != 0) return false;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL
        || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
        || AIVehicle.GetCargoLoad(v, line.cargo) != 0) return false;
  }
  local covered = AITileList_StationCoverage(station);
  if (covered.IsEmpty()) return false;
  foreach (tile, ignored in covered)
    if (AITile.GetCargoProduction(tile, line.cargo, 1, 1, 0) != 0) return false;
  return true;
}

function OpexFreightHealthAfterClosure(line, year, anchor, stationB, profit, runCost, srcAlive, srcProd)
{
  OpexFreightHealthBeforeClosure(line, year, anchor, stationB, profit, runCost, srcAlive, srcProd);
  if (!srcAlive && line.deadStreak > 0 && line.deadStreak < DEAD_STREAK_THRESHOLD
      && ("lhSrcClosed" in line) && line.lhSrcClosed && OpexLineHealthIsRailFreight(line)
      && OpexFreightSourceEmpty(line)) {
    // Same persisted trigger as _triggerScrapLine. The normal task owns the sale.
    line.deadStreak = DEAD_STREAK_THRESHOLD;
  }
}

::OpexFreightHealthBeforeClosure <- OpexUpdateFreightLineHealth;
::OpexUpdateFreightLineHealth = OpexFreightHealthAfterClosure;
