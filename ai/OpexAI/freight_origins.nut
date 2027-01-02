// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// True only for a strict improvement. Keep the first quote on an exact tie.
function OpexFreightBetter(a, b)
{
  if (a.key != b.key) return a.key > b.key;
  return !OpexKeepPriorRevenue(b.c.revenueAnnual, a.c.revenueAnnual);
}

// Same ties as OpexTopKPortfolio. Sort numbers only, no Squirrel callback
// under a native frame. Candidates with identical revenue keep scan order.
function OpexFreightRevenueOrder(group)
{
  local revenues = [], ties = {};
  foreach (c in group) {
    local key = -c.revenueAnnual;
    if (!(key in ties)) {
      revenues.append(key);
      ties.rawset(key, []);
    }
    ties[key].append(c);
  }
  revenues.sort();
  local ordered = [];
  foreach (key in revenues) ordered.extend(ties[key]);
  return ordered;
}

// Walk the ordinary ranking once. The visit number of a source is its
// round. A second round can only start after every source has had a turn.
function OpexFreightCut(candidates, k)
{
  local spare = [];
  if (candidates.len() <= k) return { chosen = OpexTopK(candidates, k), spare = spare };
  local distinct = (FREIGHT_ORIGINS & 1) != 0;
  local reserve = (FREIGHT_ORIGINS & 2) != 0;
  local portfolio = (MAGIC_FIX & 8) != 0;
  local discount = portfolio ? OpexGetCachedDiscountFactor() : null;
  local scores = [], groups = {};
  foreach (c in candidates) {
    local key = portfolio ? OpexCandidatePortfolioKey(c, discount) : c.ratio;
    if (key == null) continue;
    if (!(key in groups)) {
      scores.append(key);
      groups.rawset(key, []);
    }
    groups[key].append(c);
  }
  scores.sort();
  local chosen = [], counts = {}, rounds = [];
  for (local i = scores.len() - 1; i >= 0; i--) {
    local group = groups[scores[i]];
    if (portfolio && group.len() > 1) group = OpexFreightRevenueOrder(group);
    foreach (c in group) {
      local src = c.src;
      if (chosen.len() == k) {
        if (!reserve) return { chosen = chosen, spare = spare };
        if (!(src in counts)) {
          spare.append(c);
          counts.rawset(src, 1);
        }
      } else if (!distinct || !(src in counts)) {
        chosen.append(c);
        counts.rawset(src, 1);
      } else {
        local rank = counts[src] - 1;
        if (rank >= k - 1) continue;
        if (rank == rounds.len()) rounds.append([]);
        rounds[rank].append(c);
        counts[src]++;
      }
    }
  }
  foreach (round in rounds) {
    foreach (c in round) {
      if (chosen.len() == k) break;
      chosen.append(c);
    }
    if (chosen.len() == k) break;
  }
  return { chosen = chosen, spare = spare };
}

// Only replace the family's cut. The second TopK ranks all published
// rail candidates, including passengers, and retains the ordinary limit.
function OpexFreightBandTopK(all, k)
{
  if (all == this.family && k == TOP_K) return this.offers;
  return ::OpexTopK(all, k);
}

function OpexAsyncPublishRailBandFreight(owner, s, generated, unit, candidates, stats)
{
  local drain = "freightDrain" in unit;
  if (unit.kind != "freight" || (!drain && candidates.len() <= TOP_K && !(FREIGHT_ORIGINS & 2))) {
    OpexAsyncPublishRailBandBeforeFreight(owner, s, generated, unit, candidates, stats);
    return;
  }
  // Both the standard and tick-shared bodies are installed below the
  // passenger and mode-priority wrappers. Preserve their local selection
  // context. A drain has no final merge, so publish its unique offers now.
  local cut = drain ? null : OpexFreightCut(candidates, TOP_K);
  local scope = { family = candidates, offers = drain ? candidates : cut.chosen,
      OpexTopK = OpexFreightBandTopK, OpexReselectProjects = OpexReselectProjects.bindenv(this),
      RAIL_BAND_GATE_MASK = drain ? (RAIL_BAND_GATE_MASK & ~2) : RAIL_BAND_GATE_MASK };
  local before = generated.projects.len();
  local publish = OpexAsyncPublishRailBandBeforeFreight.bindenv(scope);
  publish(owner, s, generated, unit, candidates, stats);
  if (drain || !(FREIGHT_ORIGINS & 2)) return;
  // A chosen quote can still fail live validation. Keep its best sibling
  // only if none of that source's quotes reached the project list.
  if (generated.projects.len() - before < cut.chosen.len()) {
    local used = {};
    for (local i = before; i < generated.projects.len(); i++) used.rawset(generated.projects[i].src, true);
    foreach (c in cut.chosen) if (!(c.src in used)) {
      cut.spare.append(c);
      used.rawset(c.src, true);
    }
  }
  OpexFreightReserveKeep(owner, s, generated, unit, stats, cut.spare);
}

OpexAsyncPublishRailBandBeforeFreight <- OpexAsyncPublishRailBand;
::OpexAsyncPublishRailBand = OpexAsyncPublishRailBandFreight;
