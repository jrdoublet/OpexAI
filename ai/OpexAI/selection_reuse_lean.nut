// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A previous empty result is a hint, never a proof. Groups, ready stock
// and even individual quotes can change in place. Check the actual live
// sequence after merging and filtering. No saved state is needed.
OpexProjectSelectAffordableBeforeReused <- OpexProjectSelectAffordable;
OpexProjectsStampSelectionStatsPreReuse <- OpexProjectsStampSelectionStats;
SELECTION_EMPTY_BOUND <- null;
SELECTION_PENDING_STATS <- null;

// This table lasts only from scoring to publication. Fitted fleets are
// clones, so the raw quote of their original is still computed at stamp.
OpexUncachedQuote <- OpexProjectFinanceCapital;
SELECTION_QUOTES <- null;

function OpexSelectionQuote(p)
{
  if (p == null) return OpexUncachedQuote(p);
  if (p in SELECTION_QUOTES) return SELECTION_QUOTES[p];
  local cap = OpexUncachedQuote(p);
  SELECTION_QUOTES.rawset(p, cap);
  return cap;
}

function OpexProjectSelectAffordableReused(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  SELECTION_PENDING_STATS = null;
  if (!realSelection || DECISION_LOG || PROBE_SPAN_TRACE || PROBE_SELECT_REJECT
      || SELECT_TRACE_TEST_ONLY || PROBE_BOTTLENECK_ENABLED)
    return OpexProjectSelectAffordableBeforeReused(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
  if (SELECTION_EMPTY_BOUND != null && capitalBudget < SELECTION_EMPTY_BOUND
      && alternatives.len() > 0) {
    local minimum = null;
    foreach (p in alternatives) {
      // A partial fleet can fit even when its full quote does not.
      if (p == null || p.mode == "fleet") { minimum = null; break; }
      local cap = OpexProjectFinanceCapital(p);
      if (cap <= capitalBudget) { minimum = null; break; }
      if (minimum == null || cap < minimum) minimum = cap;
    }
    if (minimum != null) {
      // Keep K_dec, pressure samples, slot state and the insertion stamp.
      local empty = OpexProjectSelectAffordableBeforeReused([], capitalBudget, limit, true, abandonedPairs);
      SELECTION_PENDING_STATS = { pool = alternatives, funded = empty, minimum = minimum };
      return empty;
    }
  }
  SELECTION_QUOTES = {};
  local funded;
  OpexProjectFinanceCapital = OpexSelectionQuote;
  try {
    funded = OpexProjectSelectAffordableBeforeReused(alternatives, capitalBudget, limit, true, abandonedPairs);
  } catch (error) {
    OpexProjectFinanceCapital = OpexUncachedQuote;
    SELECTION_QUOTES = null;
    throw error;
  }
  OpexProjectFinanceCapital = OpexUncachedQuote;
  SELECTION_PENDING_STATS = { pool = alternatives, funded = funded, minimum = null };
  return funded;
}

function OpexProjectsStampSelectionStatsReuse(stats, projects, alternatives, funded, capitalBudget, extras)
{
  local pending = SELECTION_PENDING_STATS;
  SELECTION_PENDING_STATS = null;
  local paired = pending != null && pending.pool == alternatives && pending.funded == funded;
  if (paired && pending.minimum != null) {
    OpexProjectsStampSelectionStatsPreReuse(stats, projects, [], funded, capitalBudget, extras);
    stats.minCapital = pending.minimum;
    stats.nextProjectCapital = pending.minimum;
    stats.emptyCause = "all_unaffordable";
  } else {
    if (paired) OpexProjectFinanceCapital = OpexSelectionQuote;
    try {
      OpexProjectsStampSelectionStatsPreReuse(stats, projects, alternatives, funded, capitalBudget, extras);
    } catch (error) {
      OpexProjectFinanceCapital = OpexUncachedQuote;
      SELECTION_QUOTES = null;
      throw error;
    }
    OpexProjectFinanceCapital = OpexUncachedQuote;
    SELECTION_QUOTES = null;
  }
  SELECTION_EMPTY_BOUND = funded.len() == 0 ? stats.minCapital : null;
}

OpexProjectSelectAffordable = OpexProjectSelectAffordableReused;
OpexProjectsStampSelectionStats = OpexProjectsStampSelectionStatsReuse;

// Keep the arbitration wrapper (including its deletions). Only keys
// actually present in stock need to be recorded as seen.
function OpexRailPrepMergeAlternativesReused(alternatives, railReadyStock)
{
  if (!(MODE_AIR && MODE_RAIL) || OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) return alternatives;
  if (railReadyStock == null || alternatives == null) return alternatives;
  if (railReadyStock.len() == 0) return alternatives;
  local seen = {};
  foreach (project in alternatives) {
    if (project == null || !("mode" in project) || project.mode != "rail") continue;
    if (!("kind" in project) || !("cargo" in project) || !("src" in project) || !("dst" in project)) continue;
    local pairKey = OpexProjectPairKey(project.kind, project.cargo, project.src, project.dst);
    if (!(pairKey in railReadyStock)) continue;
    seen[pairKey] <- true;
    local entry = railReadyStock[pairKey];
    if (entry == null || !("plan" in entry) || entry.plan == null) continue;
    if (("ok" in entry.plan) && !entry.plan.ok) continue;
    if (("payload" in project) && project.payload != null) {
      project.payload.rawset("railPlan", entry.plan);
      project.payload.rawset("preparedDuringAirYear", true);
    }
  }
  foreach (pairKey, entry in railReadyStock) {
    if (pairKey in seen) continue;
    if (entry == null || !("project" in entry) || entry.project == null) continue;
    if (!("plan" in entry) || entry.plan == null) continue;
    if (("ok" in entry.plan) && !entry.plan.ok) continue;
    if (("payload" in entry.project) && entry.project.payload != null) {
      entry.project.payload.rawset("railPlan", entry.plan);
      entry.project.payload.rawset("preparedDuringAirYear", true);
    }
    alternatives.push(entry.project);
  }
  return alternatives;
}

if (OpexRailPrepMergeAlternatives == OpexArbitrageDirectMerge)
  OpexRailPrepMergeAlternatives = OpexRailPrepMergeAlternativesReused;
OpexArbitrageDirectMerge = OpexRailPrepMergeAlternativesReused;

// Use the ordinary filter prologue, including month and revision changes.
// On any miss or second slot let the original process the entire batch.
// Do not commit any hit counts before that decision.
function OpexFilterSelectionHits(pool, abandoned, lines)
{
  OpexFilterAirAltsLargeMap([], abandoned, lines);
  local stamp = LARGE_MAP_FILTER_STAMP_ID;
  local hits = 0;
  local live = [];
  foreach (p in pool) {
    if (p != null && ("mode" in p) && p.mode == "air") {
      local plan = ("payload" in p) ? p.payload : null;
      if (!("_projectFilterStamp" in p) || p._projectFilterStamp != stamp
          || (plan != null && ((("secondAirportSlotA" in plan) && plan.secondAirportSlotA)
              || (("secondAirportSlotB" in plan) && plan.secondAirportSlotB))))
        return OpexFilterAirAltsLargeMap(pool, abandoned, lines);
      hits++;
      if (!p._cachedProjectIsLive) continue;
    }
    live.append(p);
  }
  LARGE_MAP_FILTER_HITS += hits;
  return live;
}

// Uninstrumented publication. Keep the original when any diagnostic
// consumes the original sequence or observes intermediate phases.
OpexReselectProjectsBeforeReused <- OpexReselectProjects;
function OpexReselectProjectsReused(projects, capitalBudget, abandonedPairs = null, lines = null, railReadyStock = null)
{
  if (DECISION_LOG || PROBE_SPAN_TRACE || PROBE_BOTTLENECK_ENABLED
      || RAIL_FAILURE_AUDIT || ESTIMATOR_SCORES_PROBE)
    return OpexReselectProjectsBeforeReused(projects, capitalBudget, abandonedPairs, lines, railReadyStock);
  if ("selectionStale" in projects) projects.selectionStale = false;
  local mark = OpexOpsMeasureBegin();
  local pool = [];
  foreach (list in projects.candidateGroups) pool.extend(list);
  if (MODE_AIR && MODE_RAIL && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    if (railReadyStock == null && ("railReadyStock" in projects)) railReadyStock = projects.railReadyStock;
    pool = OpexRailPrepMergeAlternatives(pool, railReadyStock);
  }
  pool = LARGE_MAP_SITE_CACHE ? OpexFilterSelectionHits(pool, abandonedPairs, lines)
      : OpexFilterAirAlternativesStillValid(pool, abandonedPairs, lines);
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local air = [];
    foreach (p in pool) if (p.mode == "air") air.append(p);
    pool = air;
  }
  if (OpexModePrioHoldsAir()) pool = OpexModePrioWithoutAir(pool);
  local best = OpexProjectSelectAffordable(pool, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  local stats = projects.stats;
  stats.knapsackNodes = 0;
  stats.knapsackExact = false;
  stats.selectionOpcodes <- OpexOpsMeasureEnd(mark);
  stats.budgetConsidered = pool.len();
  stats.budgetSelected = best.len();
  stats.budgetRejected = pool.len() - best.len();
  local revenue = 0;
  local capital = 0;
  foreach (p in best) {
    revenue += p.revenueAnnual;
    capital += OpexProjectFinanceCapital(p);
  }
  stats.selectedRevenue = revenue;
  stats.selectedCapital = capital;
  stats.selectionPoolCapital <- capital;
  stats.nextProjectCapital <- 0;
  projects.capitalBudget = capitalBudget;
  projects.capitalRemaining = capitalBudget - capital;
  if (projects.capitalRemaining < 0) projects.capitalRemaining = 0;
  OpexProjectsStampSelectionStats(stats, projects, pool, best, capitalBudget, null);
  projects.best = best;
  if (MODE_AIR && MODE_RAIL && railReadyStock != null) projects.railReadyStock <- railReadyStock;
  return projects;
}

OpexReselectProjects = OpexReselectProjectsReused;
