// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_pax_big_map 256. The two tier generators pass their environment
// through the candidate calls, even across yields and reserve repricing.
// Keep the actual iterations and ratio for diagnostics and legacy ranking.
// The net profit guard in both candidate builders still rejects zero.
// bindenv holds a weak reference, so retain the environment at root.
RAIL_PAX_PROFIT_SCOPE <- {
  MIN_RATIO = 0,
  // The optional revenue bound also tests the obsolete ratio. Fall
  // through to the full quote even without mail. Other bands keep it.
  OpexRailRevenueBound = function(cat, cargo, distance, cruise) { return null; }
};
OpexHubScanTier = OpexHubScanTier.bindenv(RAIL_PAX_PROFIT_SCOPE);
OpexHubScanBoundedTier = OpexHubScanBoundedTier.bindenv(RAIL_PAX_PROFIT_SCOPE);

require("rail_cut_lean.nut");

if (RAIL_PAX_BIG_MAP & 8) {
  // Before repricing only validity and identity are read. Keep payload
  // for abandonments and town lookup. Publish full projects at root.
  RAIL_PAX_FILTER_SCOPE <- {
    OpexProjectFromCandidate = function(c) {
      if (c == null || c.profitAnnual <= 0 || c.revenueAnnual <= 0 || c.capital <= 0) return null;
      return { mode = c.mode, kind = c.kind, cargo = c.cargo, src = c.src, dst = c.dst, payload = c };
    },
    OpexAsyncPublishRailBandBeforeReserve = function(owner, job, generated, unit, ready, stats) {
      ::OpexAsyncPublishRailBandBeforeReserve(owner, job, generated, unit, ready, stats);
    }
  };
  OpexReserveDrain = OpexReserveDrain.bindenv(RAIL_PAX_FILTER_SCOPE);
}
