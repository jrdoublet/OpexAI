// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Uniquement dans OpexProjectSelectAffordable. La liste nait vide, chaque
// insertion y ecrit les six champs pour la meme cle et la meme revision.
// La sonde de rentabilite classe aussi les memes objets selon une autre cle.
function OpexInsertSameSelection(best, project, field, limit, applyEarlySlot = false, forceHistoric = false)
{
  if (PROBE_BOTTLENECK_ENABLED || ::OpexProjectInsertDefensive != OpexProjectInsertDefensiveRanked
      || forceHistoric || (OPEX_AIR_REGIME_SHADOW_PROBE && OPEX_AIR_REAL_REGIME == 0))
    return ::OpexProjectInsertDefensive(best, project, field, limit, applyEarlySlot, forceHistoric);

  local stamp = SELECT_BISECT_STAMP;
  local tier = OpexProjectDefensiveAirPriority(project);
  local score = applyEarlySlot ? OpexProjectSelectionScore(project, field) : project[field];
  local revenue = ("revenueAnnual" in project) ? project.revenueAnnual : 0;
  project._bsTier <- tier;
  project._bsScore <- score;
  project._bsRevenue <- revenue;
  project._bsField <- field;
  project._bsEarly <- applyEarlySlot;
  project._bsStamp <- stamp;

  local pos = 0;
  local hi = best.len();
  while (pos < hi) {
    local mid = (pos + hi) / 2;
    local prior = best[mid];
    local oldTier = prior._bsTier;
    if (oldTier > tier || (oldTier == tier && (prior._bsScore > score
        || (prior._bsScore == score && OpexKeepPriorRevenue(prior._bsRevenue, revenue)))))
      pos = mid + 1;
    else hi = mid;
  }
  best.insert(pos, project);
  if (best.len() > limit) {
    local dropped = best.pop();
    if (PROBE_SELECT_REJECT && limit > 1 && ("mode" in dropped) && dropped.mode == "air")
      OpexSelectRejectLogTopK(dropped, best, limit);
  }
}

// bindenv garde une reference faible. Conserver la table pour toutes les passes.
OPEX_SELECTION_RANK_ENV <- {OpexProjectInsertDefensive=OpexInsertSameSelection};
::OpexProjectSelectAffordable = OpexProjectSelectAffordable.bindenv(OPEX_SELECTION_RANK_ENV);
