// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// La racine a deja exclu les distances hors carte. Un seul test suffit
// ensuite pour repartir la bande. Chaque somme garde l'ordre des lignes,
// sans soustraire la somme d'un cote a celle de la bande entiere.
function OpexSplitRailBand(node, mid)
{
  local left = [], right = [];
  local leftReal = 0.0, leftPred = 0.0, rightReal = 0.0, rightPred = 0.0;
  foreach (o in node.inside) {
    if (o[0] < mid) {
      leftReal += o[1];
      leftPred += o[2];
      left.append(o);
    } else {
      rightReal += o[1];
      rightPred += o[2];
      right.append(o);
    }
  }
  // Les deux enfants possedent desormais toutes les observations.
  node.inside = null;
  node.left = { real = leftReal, pred = leftPred, inside = left, count = left.len(), left = null, right = null };
  node.right = { real = rightReal, pred = rightPred, inside = right, count = right.len(), left = null, right = null };
}

function OpexRailPoolEstimateBandFactorSplit(distance, obs, k)
{
  local kind;
  if (obs == RAIL_POOL_ESTIMATE_CAPITAL.freight.obs) kind = "freight";
  else if (obs == RAIL_POOL_ESTIMATE_CAPITAL.pax.obs) kind = "pax";
  else return OpexBandFactorBeforeUpdate(distance, obs, k);

  local lo = 0, hi = OpexMapManhattanSpan();
  local tree = PROJECT_CAPITAL_BANDS[kind];
  if (tree == null || tree.obs != obs || tree.count != obs.len() || tree.span != hi) {
    tree = { obs = obs, count = obs.len(), span = hi, root = OpexProjectCapitalBand(obs, lo, hi) };
    tree.root.count <- tree.root.inside.len();
    PROJECT_CAPITAL_BANDS[kind] = tree;
  }
  // Reprendre la recurrence avec le facteur initial de cette distance.
  local node = tree.root;
  local measured = -1;
  while (true) {
    local m = node.count;
    if (m == 0 || node.pred <= 0) break;
    if (measured < 0 || (m >= 2 && m < measured)) {
      k = (m * node.real / node.pred + RAIL_POOL_ESTIMATE_PRIOR_LINES * k) / (m + RAIL_POOL_ESTIMATE_PRIOR_LINES);
      measured = m;
    }
    if (m < 2 || hi - lo < 2) break;
    local mid = (lo + hi) / 2;
    if (node.left == null) OpexSplitRailBand(node, mid);
    if (distance < mid) {
      hi = mid;
      node = node.left;
    } else {
      lo = mid;
      node = node.right;
    }
  }
  return k;
}

// Recettes par le receveur prive de pax_pair_lean, capital par le vivier.
OpexProjectCapitalFactor = OpexRailPoolEstimateBandFactorSplit;
OpexRailPoolEstimateBandFactor = OpexRailPoolEstimateBandFactorSplit;
