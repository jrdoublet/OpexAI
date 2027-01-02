// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded only for scale_fix 32768, after the band logger.
const CATALOG_DAYS_PER_YEAR = 365;
const CATALOG_MAX_DAY_TICKS = 74;
const CATALOG_START_INTERVAL = 64;
const CATALOG_AIR_INTERVAL = 16;
// Same ceiling without a pending air scan (23 December decision).
CATALOG_CLOCK <- { last = -1, interval = 0, debt = 0, logged = false };

function OpexCatalogRefuse(reason)
{
  if (CATALOG_CLOCK.logged) OpexRailStepCount(reason);
  return false;
}

// Only an unfinished child may be resumed on catch-up time. In particular
// never enter the portfolio writer from an additional slice.
function OpexAsyncScanRailBandTickShared(s, unit, out, stats)
{
  local child = OpexAsyncScanRailBandBeforeTickShared(s, unit, out, stats);
  if (!("publishedRailPairs" in s)) return child;
  return OpexCatalogScanProgress(s, child);
}

function OpexCatalogScanProgress(s, child)
{
  while (child.getstatus() != "dead") {
    resume child;
    s.catalogScanning <- child.getstatus() != "dead";
    if (s.catalogScanning) yield null;
  }
}

function OpexCatalogReserveTicks()
{
  return (ASYNC_REGEN_SLICE_OPS + ASYNC_REGEN_WORK_OPS + OPS_PER_TICK - 1) / OPS_PER_TICK
      + CATALOG_CLOCK.debt;
}

function OpexAsyncRegenStepTickShared(owner)
{
  local mark = OpexOpsMeasureBegin();
  local clock = CATALOG_CLOCK;
  // persist.nut discards the iterator on Load, including in the same VM.
  if (owner._lastAsyncGenerationTick < 0 || mark.tick < clock.last) {
    clock.last = -1;
    clock.debt = 0;
  }
  clock.logged = DECISION_LOG;
  local job = owner._asyncGenerationJob;
  local before = job == null ? 0 : job.slices;
  local elapsed = clock.last < 0 ? 0 : mark.tick - clock.last;
  local date = DECISION_LOG ? AIDate.GetCurrentDate() : 0;
  clock.interval = 0;
  if (!OpexCatalogSlice(owner, false, elapsed)) return false;
  clock.last = mark.tick;
  if (job == null || job.slices == before) return true;
  local interval = clock.interval;
  // Bound multiplication even after a long idle period. Never bank more
  // than one year at the fastest supported script speed.
  local yearTicks = CATALOG_DAYS_PER_YEAR * CATALOG_MAX_DAY_TICKS;
  local prior = clock.debt;
  local available = elapsed / interval - prior;
  local credit = (available > yearTicks / interval ? yearTicks / interval : available) * OPS_PER_TICK;
  local reserve = ASYNC_REGEN_SLICE_OPS + ASYNC_REGEN_WORK_OPS;
  local first = DECISION_LOG ? OpexOpsMeasureEnd(mark) : 0;
  while (owner._asyncGenerationJob == job && ("catalogScanning" in job) && job.catalogScanning
      && OpexOpsMeasureEnd(mark) + reserve <= credit) {
    if (!OpexCatalogSlice(owner, true, elapsed)) break;
    if (clock.logged) OpexRailStepCount("slice");
  }
  // A synchronous portfolio publication cannot be suspended here. Debit
  // any excess in full script ticks before admitting another slice.
  local used = OpexOpsMeasureEnd(mark);
  clock.debt = used > credit ? (used - credit + OPS_PER_TICK - 1) / OPS_PER_TICK : 0;
  if (DECISION_LOG) {
    local site = clock.logged ? (RAIL_STEP_LOG.orchestrator ? "orchestrator" : "loop") : "unknown";
    OpexDecide("CATALOG_STEP", "tick=" + mark.tick + " site=" + site + " elapsed=" + elapsed
        + " interval=" + interval + " prior=" + prior + " debt=" + clock.debt
        + " credit=" + credit + " slices=" + (job.slices - before)
        + " first=" + first + " ops=" + used + " days=" + (AIDate.GetCurrentDate() - date)
        + OpexCatalogQueue(owner));
  }
  return true;
}

// Both indexed validators only read town endpoints for the rating probe.
// Keep passenger arbitrage, special records and the probe on the full path.
function OpexCatalogRailValid(p, lines, abandoned, ctx)
{
  if (PROBE_TOWN_RATING_EXPOSURE || !("kind" in p) || p.kind != "freight"
      || !("cargo" in p) || !("src" in p) || !("dst" in p))
    return OpexCandidateStillValidIndexed(p, lines, abandoned, ctx);
  if (OpexCandidateIsAbandoned(p, abandoned)) return false;
  if ((p.cargo + "|" + p.src + "|" + p.dst) in ctx.exactLines) return false;
  return !(p.src in ctx.servedRailOnly) || !(p.dst in ctx.servedRailOnly) || OpexLongGoodsSharedDest(p);
}

// Sample the funded list at return, after any partial publication.
function OpexCatalogQueue(owner)
{
  if (owner._projects == null) return "";
  // Do not materialize a deferred selection just for a diagnostic.
  if (("selectionStale" in owner._projects) && owner._projects.selectionStale)
    return " search=" + (owner._railSearch != null ? 1 : 0) + " head=stale";
  OpexEnsureSelection(owner);
  if (!("best" in owner._projects) || owner._projects.best == null) return "";
  local best = owner._projects.best, rail = 0, capital = 0;
  foreach (project in best) {
    if (project.mode != "rail") continue;
    if (rail == 0) capital = OpexProjectFinanceCapital(project);
    rail++;
  }
  return " search=" + (owner._railSearch != null ? 1 : 0)
      + " head=" + (best.len() ? best[0].mode : "none") + " funded_rail=" + rail
      + " first_rail_capital=" + capital + " cash=" + OpexAvailableCapital();
}

require("catalog_step_generated.nut");
::OpexAsyncScanRailBandBeforeTickShared <- OpexAsyncScanRailBand;
::OpexAsyncScanRailBand = OpexAsyncScanRailBandTickShared;
::OpexAsyncPublishRailBand = OpexAsyncPublishRailBandTickShared;
::OpexAsyncRegenStep = OpexAsyncRegenStepTickShared;
