// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_pax_big_map 64. The queue lives only as long as this rail band scan.
// Load discards the generator and starts a fresh pass, just like the reserve.
function OpexAsyncBuildRailUnitsQueued(catalog)
{
  local units = OpexAsyncBuildRailUnitsBeforeQueued(catalog);
  if (!units.len() || !("tier" in units[0])) return units;
  // Keep the opening three tiers intact. Each later pair belongs to
  // exactly one slice, the one containing its larger endpoint rank.
  local queue = [];
  foreach (u in units) {
    if (!("tier" in u) || u.tier < 3) {
      queue.append(u);
      continue;
    }
    for (local low = u.rankLow; low <= u.rankHigh; low += 2 * TOP_K) {
      local part = clone u;
      part.rankLow = low;
      local high = low + 2 * TOP_K - 1;
      part.rankHigh = high < u.rankHigh ? high : u.rankHigh;
      queue.append(part);
    }
  }
  queue[0].nextQueue <- queue.weakref();
  return queue;
}

// Median annual profit per pound of the actual admissions. Zero for an
// empty publication, null before the first observation of each kind.
function OpexNextYield(projects, first)
{
  local ratios = [];
  local end = projects.len();
  for (local i = first; i < end; i++) {
    local c = projects[i].payload;
    if (c.capital > 0) ratios.append(c.profitAnnual.tofloat() / c.capital);
  }
  local n = ratios.len();
  if (!n) return 0.0;
  if (n == 1) return ratios[0];
  ratios.sort();
  return (ratios[(n - 1) / 2] + ratios[n / 2]) / 2;
}

function OpexNextFull(owner)
{
  if (!(RAIL_PAX_BIG_MAP & 8) || RAIL_PAX_RESERVE == null) return false;
  local pool = RAIL_PAX_RESERVE;
  if (pool.spare.len() < TOP_K) return false;
  local lines = owner._lines;
  local taken = OpexRailPaxTierLineTowns(lines);
  local ctx = OpexRailPublishContext(lines, false);
  local valid = [];
  // A full disjoint subset is already a witness. Avoid rebuilding and
  // sorting the whole reserve for every empty freight band.
  local used = {};
  local count = 0;
  foreach (c in pool.spare) {
    if ("joinEnd" in c || c.src in taken || c.dst in taken) continue;
    local p = OpexProjectFromCandidate(c);
    if (p == null || OpexProjectKeyFor(p) in pool.job.publishedRailPairs) continue;
    if (!OpexCandidateStillValidIndexed(p, lines, owner._abandonedPairs, ctx)) continue;
    valid.append(c);
    if (c.src in used || c.dst in used) continue;
    used.rawset(c.src, true);
    used.rawset(c.dst, true);
    if (++count == TOP_K) return true;
  }
  // A failed greedy pass is inconclusive. Try the reserve's own order.
  if (valid.len() < TOP_K) return false;
  local cut = OpexRailPaxTierDistinct(valid, taken, TOP_K);
  return cut.len() == TOP_K;
}

// Stable rotation in the unread suffix. Never swap two freight bands:
// catalog_lean builds its index on the first visit to each cargo.
function OpexNextAdvance(owner, state)
{
  local units = state.units;
  local pos = state.pos;
  if (pos >= units.len() || "tier" in units[pos] || state.pax == null
      || state.freight == null || state.pax <= state.freight) return;
  local i = pos + 1;
  while (i < units.len() && !("tier" in units[i])) i++;
  if (i == units.len() || OpexNextFull(owner)) return;
  local tier = units[i];
  while (i > pos) {
    units[i] = units[i - 1];
    i--;
  }
  units[pos] = tier;
}

function OpexAsyncPublishRailBandQueued(owner, s, generated, unit, candidates, stats)
{
  local first = generated.projects.len();
  OpexAsyncPublishRailBandBeforeQueued(owner, s, generated, unit, candidates, stats);
  if ("nextQueue" in unit && unit.nextQueue != null) {
    s.nextRead <- { units = unit.nextQueue, pos = 0, pax = null, freight = null };
    delete unit.nextQueue;
  }
  if (s == null || !("nextRead" in s)) return;
  local state = s.nextRead;
  state.pos++;
  if ("tier" in unit) state.pax = OpexNextYield(generated.projects, first);
  else if (unit.kind == "freight") state.freight = OpexNextYield(generated.projects, first);
  OpexNextAdvance(owner, state);
}

OpexAsyncBuildRailUnitsBeforeQueued <- OpexAsyncBuildRailUnits;
OpexAsyncPublishRailBandBeforeQueued <- OpexAsyncPublishRailBand;
::OpexAsyncBuildRailUnits = OpexAsyncBuildRailUnitsQueued;
::OpexAsyncPublishRailBand = OpexAsyncPublishRailBandQueued;

require("rail_next_freight.nut");
function OpexAsyncScanRailBandQueued(s, unit, out, stats)
{
  if (unit.kind == "freight" && "nextRead" in s) {
    local bounded = OpexNextFreightScan(s, unit, out, stats, OpexAsyncScanRailBandBeforeQueued);
    return bounded;
  }
  local child = OpexAsyncScanRailBandBeforeQueued(s, unit, out, stats);
  return child;
}
OpexAsyncScanRailBandBeforeQueued <- OpexAsyncScanRailBand;
::OpexAsyncScanRailBand = OpexAsyncScanRailBandQueued;
