// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// The large-map rail survey records how much traffic each town can
// still offer. A station covering the larger town can take much more
// than half the business. Count passengers and mail separately.
function OpexRailDemandByTown(box, context, src, dst, cargo, monthly)
{
  local survey = OpexRailDemandBeforeTownWeights(box, context, src, dst, cargo, monthly);
  while (survey.getstatus() != "dead") {
    resume survey;
    if (survey.getstatus() != "dead") yield null;
  }
  if (monthly <= 0) return;
  local shares = context.shares[cargo];
  if (!(src in shares) || !(dst in shares) || shares[src] == shares[dst]) return;

  local a = AITile.GetClosestTown(src);
  local b = AITile.GetClosestTown(dst);
  if (!AITown.IsValidTown(a) || !AITown.IsValidTown(b)
      || AITown.GetLocation(a) != src || AITown.GetLocation(b) != dst) return;
  local left = AITown.GetLastMonthProduction(a, cargo);
  local right = AITown.GetLastMonthProduction(b, cargo);
  // Keep the original estimate if the survey used residual traffic,
  // or if the towns' production changed while the survey was running.
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  if (left < 0 || right < 0 || (left + right) * part / 100 != monthly) return;
  local pct = (left * shares[src] + right * shares[dst]) / (left + right);
  box.value = monthly * pct / 100;
}

// Only change the cached survey. Reopened airport towns use a separate
// calculation that already weights each end by its production.
function OpexLoadRailTownWeights()
{
  OpexLoadRailBeforeTownWeights();
  if (!("OpexPaxScanScale" in this)) return;
  ::OpexRailDemandBeforeTownWeights <- OpexPaxScanScale;
  ::OpexPaxScanScale = OpexRailDemandByTown;
}

::OpexLoadRailBeforeTownWeights <- OpexLoadRailPaxBigMap;
::OpexLoadRailPaxBigMap = OpexLoadRailTownWeights;
