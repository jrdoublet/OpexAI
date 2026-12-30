// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Commit towns only after forming the window, as in OpexRailPaxTierDistinct.
function OpexProfitTakeWindow(window, selected, taken, limit)
{
  foreach (c in window) {
    if (!OpexRailPaxTierTownsFree(c, taken)) continue;
    selected.append(c);
    taken.rawset(c.src, true);
    taken.rawset(c.dst, true);
    if (selected.len() == limit) break;
  }
}

// Sort numeric keys natively and preserve input order inside exact ties.
function OpexRailPaxTierDistinctSorted(candidates, taken, limit)
{
  local selected = [];
  if (limit <= 0) return selected;
  local portfolio = (MAGIC_FIX & 8) != 0;
  local discount = null;
  local scores = [];
  local groups = {};
  foreach (c in candidates) {
    if (!OpexRailPaxTierTownsFree(c, taken)) continue;
    local score = c.ratio;
    if (portfolio) {
      if (discount == null) discount = OpexGetCachedDiscountFactor();
      score = OpexCandidatePortfolioKey(c, discount);
      if (score == null) continue;
    }
    if (!(score in groups)) {
      scores.append(score);
      groups.rawset(score, []);
    }
    groups[score].append(c);
  }
  scores.sort();
  local window = [];
  for (local i = scores.len() - 1; i >= 0; i--) {
    local group = groups[scores[i]];
    if (portfolio && group.len() > 1) {
      // OpexKeepPriorRevenue breaks equal portfolio scores by gross revenue.
      local revenues = [];
      local ties = {};
      foreach (c in group) {
        local key = -c.revenueAnnual;
        if (!(key in ties)) {
          revenues.append(key);
          ties.rawset(key, []);
        }
        ties[key].append(c);
      }
      revenues.sort();
      group = [];
      foreach (key in revenues) foreach (c in ties[key]) group.append(c);
    }
    foreach (c in group) {
      if (!OpexRailPaxTierTownsFree(c, taken)) continue;
      window.append(c);
      if (window.len() < TOP_K) continue;
      OpexProfitTakeWindow(window, selected, taken, limit);
      if (selected.len() == limit) return selected;
      // A yield can move the next portfolio window to a new discount day.
      // Reopen it from the original input, including previously unscored pairs.
      if (portfolio && AIDate.GetCurrentDate() != DISCOUNT_CACHED_DATE) {
        selected.extend(OpexRailPaxTierDistinctBeforeSorted(candidates, taken, limit - selected.len()));
        return selected;
      }
      window.clear();
    }
  }
  OpexProfitTakeWindow(window, selected, taken, limit);
  return selected;
}

if (RAIL_PAX_BIG_MAP & (4 | 8)) {
  OpexRailPaxTierDistinctBeforeSorted <- OpexRailPaxTierDistinct;
  OpexRailPaxTierDistinct = OpexRailPaxTierDistinctSorted;
}
