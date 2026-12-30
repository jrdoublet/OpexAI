// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep the first publication (repricing) and detailed spans on the original path.
::OpexAirPublishIncrementalBeforeByRow <- OpexAirPublishIncremental;

function OpexAirPublishIncrementalByRow(owner, scanPlans, publishedCount, airOps, bestPlan)
{
  if (publishedCount <= 0 || PROBE_SPAN_TRACE || owner == null || scanPlans == null
      || owner._projects == null || owner._catalog == null)
    return OpexAirPublishIncrementalBeforeByRow(owner, scanPlans, publishedCount, airOps, bestPlan);
  local projects = owner._projects;
  if (!("candidateGroups" in projects) || projects.candidateGroups == null
      || !("stats" in projects) || projects.stats == null) return null;

  local size = scanPlans.len();
  local cost = size ? airOps / size : airOps;
  local pending = {}, order = [], added = 0, invalid = 0, refreshed = 0;
  for (local i = publishedCount; i < size; i++) {
    local created = OpexProjectFromAir(owner._catalog, scanPlans[i], cost);
    if (created == null || (OPEX_AIR_FAST_PUBLISH_MODE >= 1 && !OpexAirPublishedPlanValid(created.payload))) {
      invalid++;
      continue;
    }
    local key = OpexProjectKeyFor(created);
    if (!(key in pending)) {
      pending.rawset(key, []);
      order.append(key);
    }
    pending[key].append(created);
    added++;
  }

  // Reserve early keys in traversal order. A later move may still target
  // any of them. Only combine blocks once all moves are known.
  local rebuilt = {}, moved = {}, rows = {}, late = [];
  foreach (key, entry in projects.candidateGroups) {
    local list = typeof entry == "array" ? entry : [entry];
    local others = [], kept = [], early = false;
    foreach (p in list) {
      if (p == null) continue;
      if (!("mode" in p) || p.mode != "air") {
        others.append(p);
        if (("mode" in p) && (p.mode == "rail" || p.mode == "road")) early = true;
        continue;
      }
      local plan = ("payload" in p) ? p.payload : null;
      if (plan == null || !("economics" in plan) || !("siteA" in plan)
          || !("siteB" in plan) || plan.siteA == null || plan.siteB == null) {
        kept.append(p);
        continue;
      }
      local e = plan.economics;
      local decision = "decisionEconomics" in plan ? plan.decisionEconomics : null;
      if (e.profitAnnual <= 0 || e.revenueAnnual <= 0 || e.capital <= 0
          || (decision != null && (decision.profitAnnual <= 0
              || decision.revenueAnnual <= 0 || decision.capital <= 0))) {
        invalid++;
        continue;
      }
      p.planningOpcodes = cost;
      refreshed++;
      local dest = ("isSubsidy" in plan || "isRoadExtension" in plan)
          ? OpexProjectKeyFor(p) : OpexProjectPairKey(p.kind, p.cargo, p.src, p.dst);
      if (dest == key) kept.append(p);
      else {
        if (!(dest in moved)) moved.rawset(dest, []);
        moved[dest].append(p);
      }
    }
    if (!others.len() && !kept.len()) continue;
    local row = [others, kept];
    // Ordinary pair keys cannot start with the two special prefixes.
    if ((early || kept.len()) && (typeof key != "string" || !key.len()
        || (key[0] != 's' && key[0] != 'f') || !OpexAirLatePriorityKey(key)))
      rebuilt.rawset(key, row);
    else {
      rows.rawset(key, row);
      late.append(key);
    }
  }
  foreach (key in order) if (!(key in rebuilt)) rebuilt.rawset(key, key in rows ? rows[key] : null);
  foreach (key, block in moved) if (!(key in rebuilt)) rebuilt.rawset(key, key in rows ? rows[key] : null);
  foreach (key in late) if (!(key in rebuilt)) rebuilt.rawset(key, key in rows ? rows[key] : null);

  local count = 0;
  foreach (key, row in rebuilt) {
    local air = row == null ? [] : row[1];
    if (key in moved) air.extend(moved[key]);
    if (key in pending) air.extend(pending[key]);
    if (air.len() > 1) air = OpexAirDedupPublishedBlock(air);
    if (row != null && row[0].len()) air = air.len() ? OpexAirInsertPlanGroup(row[0], air) : row[0];
    rebuilt[key] = air;
    count += air.len();
  }

  projects.candidateGroups = rebuilt;
  projects.airPlans = clone scanPlans;
  projects.airPlanningOpcodes = airOps;
  if (OPEX_AIR_FAST_PUBLISH_MODE >= 1) {
    projects.airOpsPerPlan <- cost;
    projects.airEconomicsDate <- AIDate.GetCurrentDate();
  }
  if ("airPlan" in projects) projects.airPlan = bestPlan;
  else projects.airPlan <- bestPlan;
  projects.all = rebuilt.len();
  projects.stats.odProjects = projects.all;
  projects.stats.modeCandidates = count;
  projects.stats.modeAlternatives = count - projects.all;
  if ("_lazyPubsYear" in owner) owner._lazyPubsYear++;
  if ("selectionStale" in projects) projects.selectionStale = true;
  else projects.selectionStale <- true;
  if ("_lazyDeferredYear" in owner) owner._lazyDeferredYear++;
  return { added = added, reconverted = 0, invalidated = invalid, refreshed = refreshed };
}
::OpexAirPublishIncremental = OpexAirPublishIncrementalByRow;
