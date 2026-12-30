// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Toute observation publiee contribue au moins a la racine des bandes de
// distance. Ne pas majorer aussi la recette brute par la meme ligne.
// Le cumul en preparation n'intervient pas encore dans les prix.
OpexRailSiblingApplyRevenueBeforeOnce <- OpexRailSiblingApplyRevenue;

function OpexRailSiblingApplyRevenueOnce(candidate)
{
  if (!("siblingRevPct" in candidate)) return;
  if (candidate.siblingRevPct > 100 && ("siblingOf" in candidate)) {
    local id = candidate.siblingOf;
    foreach (observation in RAIL_POOL_ESTIMATE_FREIGHT.obs)
      if (observation[3] == id) return;
  }
  OpexRailSiblingApplyRevenueBeforeOnce(candidate);
}

OpexRailSiblingApplyRevenue = OpexRailSiblingApplyRevenueOnce;
