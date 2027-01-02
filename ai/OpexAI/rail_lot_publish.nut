// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Only ordinary banded freight was scanned. The long-haul planner has its own site preflight,
// and subsidies have their own keys even for the same pair of endpoints.
function OpexLotRevisitMatch(p, unit)
{
  return p != null && p.mode == "rail" && p.kind == "freight" && p.cargo == unit.cargo
      && !OpexProjectIsPersistentSpecial(p) && p.distance >= unit.low && p.distance <= unit.high
      && !("longGoodsRoute" in p.payload && p.payload.longGoodsRoute);
}

// The same key may belong to a newer sliced portfolio and the unfinished
// batch. Keep the first rail slot and all non-rail alternatives in order.
function OpexLotRevisitGroup(groups, key, fresh, unit)
{
  if (!(key in groups)) return false;
  local group = groups[key];
  local list = typeof group == "array" ? group : [group];
  local kept = [];
  local found = false;
  foreach (p in list) {
    if (!OpexLotRevisitMatch(p, unit)) kept.append(p);
    else {
      if (!found && fresh != null) kept.append(fresh);
      found = true;
    }
  }
  if (!found) return false;
  if (kept.len()) groups[key] = kept;
  else delete groups[key];
  return true;
}

function OpexLotRevisitPublish(owner, s, generated, unit, candidates, stats)
{
  local portfolio = owner._projects;
  if (portfolio == null || !("candidateGroups" in portfolio)) {
    if (!("held" in unit)) ::OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
    return;
  }
  local groups = portfolio.candidateGroups;
  local quotes = {};
  foreach (p in generated.projects)
    if (OpexLotRevisitMatch(p, unit)) quotes.rawset(OpexProjectKeyFor(p), null);
  // A pair retained by a synchronous rebuild can also need a replacement,
  // even when a closed source no longer generated any candidate at all.
  foreach (key, group in groups) {
    if (key in s.publishedRailPairs) continue;
    foreach (p in (typeof group == "array" ? group : [group]))
      if (OpexLotRevisitMatch(p, unit)) quotes.rawset(key, null);
  }
  // Do not truncate before updating: a held pair may now rank below TOP_K.
  local ctx = null;
  local view = null;
  foreach (c in candidates) {
    local key = OpexProjectPairKey(c.kind, c.cargo, c.src, c.dst);
    if (!(key in quotes) || quotes[key] != null) continue;
    // Direct replacements bypass the admission filter. Read its current
    // view without acknowledging a catalogue change for the other groups.
    if (RAIL_LOT_FRESH & 2) {
      if (view == null) {
        local prior = owner._lotSites;
        view = OpexLotSites(owner);
        owner._lotSites = prior;
      }
      if (!OpexLotSiteValid(view, c)) continue;
    }
    local fresh = OpexProjectFromCandidate(c);
    if (ctx == null) ctx = OpexRailPublishContext(owner._lines, false);
    if (!OpexCandidateStillValidIndexed(fresh, owner._lines, owner._abandonedPairs, ctx)) continue;
    quotes[key] = fresh;
  }
  local changed = false;
  if (quotes.len()) {
    local projects = [];
    local payloads = [];
    foreach (p in generated.projects) {
      local key = OpexProjectKeyFor(p);
      if (key in quotes) {
        p = quotes[key];
        local replaced = OpexLotRevisitGroup(groups, key, p, unit);
        if (replaced) changed = true;
        delete quotes[key];
        if (p == null) {
          if (key in s.publishedRailPairs) delete s.publishedRailPairs[key];
          continue;
        }
        // A withdrawal can erase the live slot and its key while this
        // batch is suspended. Only the normal publisher may readmit it.
        if (!(key in s.publishedRailPairs)) {
          if (!replaced) continue;
          s.publishedRailPairs.rawset(key, true);
        }
      }
      projects.append(p);
      payloads.append(p.payload);
    }
    // Remaining keys were held by the portfolio alone. Carry them through
    // the final batch merge, without appending them twice in the publisher.
    foreach (key, p in quotes) {
      if (OpexLotRevisitGroup(groups, key, p, unit)) changed = true;
      if (p == null) continue;
      s.publishedRailPairs.rawset(key, true);
      projects.append(p);
      payloads.append(p.payload);
    }
    generated.projects = projects;
    generated.rail.candidates = payloads;
    generated.rail.bands = OpexBands(payloads);
    generated.rail.best = OpexTopK(payloads, TOP_K);
  }
  // Exactly one call, even on an empty scan: rail_next advances the queue
  // here and the normal gate still decides whether to publish new pairs.
  if (!("held" in unit)) {
    if ("tier" in unit) {
      local newPairs = [];
      foreach (c in candidates)
        if (!(OpexProjectPairKey(c.kind, c.cargo, c.src, c.dst) in s.publishedRailPairs)) newPairs.append(c);
      candidates = newPairs;
    }
    ::OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
  }
  if (changed && owner._projects == portfolio) {
    // No new admission, or deferred by the gate. Reselect only the slots
    // already held, using their new prices and without any deferred pair.
    OpexProjectsRecountGroups(portfolio);
    owner._projects = OpexReselectProjects(portfolio, OpexAvailableCapital(), owner._abandonedPairs, owner._lines);
    owner._ranked = owner._projects.rail;
    if (OpexAsyncRepublishActive(owner)) s.yieldTickToBuild <- true;
  }
}
