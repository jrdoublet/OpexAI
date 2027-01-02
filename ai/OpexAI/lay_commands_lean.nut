// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// OpenTTD 15.3, script_tile.cpp: IsBuildable also accepts trees, coast
// and road stubs. MP_CLEAR has the same clearing cost inside
// BuildRailStation (station_cmd.cpp) and outside (clear_cmd.cpp).
// Keep fields and rocks explicit: clearing them also makes them
// eligible for town rating restoration. On failure OpexRollback
// clears the unbuilt platform tiles itself.
OpexRailDemolishBeforeClearing <- OpexRailDemolish;
OpexSimulateRailInfraCostBeforeClearing <- OpexSimulateRailInfraCost;
OPEX_PLATFORM_AUTO_CLEAR <- false;

function OpexPlatformWithoutTrees(p)
{
  if (p == null) return false;
  for (local i = 0; i < p.length; i++) {
    if (AITile.HasTreeOnTile(p.anchor + p.step * i)) return false;
  }
  return true;
}

// Each execution quotes again, including after a geometry refresh.
// A tree on either platform can trigger town rating restoration on
// ground cleared earlier. Keep the entire original sequence in that case.
// Bit 8: the restoration plants on bare tiles, cleared or not, so the bare
// tiles next to a tree need no command either. Wooded tiles keep theirs.
function OpexSimulateRailInfraCostClearing(plan, failure = null)
{
  OPEX_PLATFORM_AUTO_CLEAR = false;
  local quote = OpexSimulateRailInfraCostBeforeClearing(plan, failure);
  if (quote != null && ((LAY_COMMANDS_LEAN & 8) ||
      OpexPlatformWithoutTrees(plan.planA) && OpexPlatformWithoutTrees(plan.planB) &&
      (!("doubleTrack" in plan) || plan.doubleTrack != 1 ||
       (OpexPlatformWithoutTrees(plan.planA2) && OpexPlatformWithoutTrees(plan.planB2))))) {
    OPEX_PLATFORM_AUTO_CLEAR = true;
  }
  return quote;
}

function OpexRailDemolishClearing(tile, where)
{
  if (OPEX_PLATFORM_AUTO_CLEAR &&
      (where == "exec_pre_a" || where == "exec_pre_b" ||
       where == "exec_dbl_a2" || where == "exec_dbl_b2" ||
       where == "upgrade_a2" || where == "upgrade_b2") &&
      OpexRailPassengerSiteBare(tile) && !AITile.IsCoastTile(tile)) {
    if (tile in RAIL_DEMOLISH_KEPT) delete RAIL_DEMOLISH_KEPT[tile];
    return true;
  }
  return OpexRailDemolishBeforeClearing(tile, where);
}

// Automatic clearing bypasses the company limit. Require replenishment
// of at least one explicit clear per frame (16 fractional bits,
// landscape.cpp and company_cmd.cpp), including during rollback.
if (AIGameSettings.IsValid("construction.clear_per_64k_frames") &&
    AIGameSettings.IsValid("construction.clear_frame_burst") &&
    AIGameSettings.GetValue("construction.clear_per_64k_frames") >= (1 << 16) &&
    AIGameSettings.GetValue("construction.clear_frame_burst") >= 1) {
  ::OpexSimulateRailInfraCost = OpexSimulateRailInfraCostClearing;
  ::OpexRailDemolish = OpexRailDemolishClearing;
}
