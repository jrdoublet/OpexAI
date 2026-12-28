// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Recording a new rail cost only appends. Rebuild (including
// removal and load) replaces both arrays, even at the same line count.
// Keep one tree per kind, outside the projects and the saved state.
PROJECT_CAPITAL_BANDS <- { freight = null, pax = null };
OpexBandFactorBeforeUpdate <- OpexRailPoolEstimateBandFactor;

function OpexProjectCapitalBand(obs, lo, hi)
{
  local real = 0.0, pred = 0.0, inside = [];
  // Filter in parent order. Adding child sums would round differently.
  foreach (o in obs) {
    if (o[0] < lo || o[0] >= hi) continue;
    real += o[1];
    pred += o[2];
    inside.append(o);
  }
  return { real = real, pred = pred, inside = inside, left = null, right = null };
}

function OpexProjectCapitalFactor(distance, obs, k)
{
  local kind;
  if (obs == RAIL_POOL_ESTIMATE_CAPITAL.freight.obs) kind = "freight";
  else if (obs == RAIL_POOL_ESTIMATE_CAPITAL.pax.obs) kind = "pax";
  else return OpexBandFactorBeforeUpdate(distance, obs, k);

  local lo = 0, hi = OpexMapManhattanSpan();
  local tree = PROJECT_CAPITAL_BANDS[kind];
  if (tree == null || tree.obs != obs || tree.count != obs.len() || tree.span != hi) {
    tree = { obs = obs, count = obs.len(), span = hi, root = OpexProjectCapitalBand(obs, lo, hi) };
    PROJECT_CAPITAL_BANDS[kind] = tree;
  }
  // Replay the original recurrence with this distance's own prior.
  local node = tree.root;
  local measured = -1;
  while (true) {
    local m = node.inside.len();
    if (m == 0 || node.pred <= 0) break;
    if (measured < 0 || (m >= 2 && m < measured)) {
      k = (m * node.real / node.pred + RAIL_POOL_ESTIMATE_PRIOR_LINES * k) / (m + RAIL_POOL_ESTIMATE_PRIOR_LINES);
      measured = m;
    }
    if (m < 2 || hi - lo < 2) break;
    local mid = (lo + hi) / 2;
    if (distance < mid) {
      hi = mid;
      if (node.left == null) node.left = OpexProjectCapitalBand(node.inside, lo, hi);
      node = node.left;
    } else {
      lo = mid;
      if (node.right == null) node.right = OpexProjectCapitalBand(node.inside, lo, hi);
      node = node.right;
    }
  }
  return k;
}

OpexRailPoolEstimateBandFactor = OpexProjectCapitalFactor;
