// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_pax_big_map 1024. The queue and its rank boundaries belong to one
// progressive scan. Load drops that job, including the opening town list.

// Town IDs need not be dense or in catalog order. Until the first complete
// read, catalog order itself is a valid partition (also for a single slice).
function OpexTierOpening(s)
{
  local towns = s.railScanCatalog.towns;
  local ranks = {};
  local tiles = {};
  local span = 0;
  foreach (i, town in towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    ranks.rawset(town.id, i);
    tiles.rawset(town.id, town.tile);
    if (town.id >= span) span = town.id + 1;
  }
  s.paxTierOrder <- { month = null, ranks = ranks, tiles = tiles, span = span };
}

// Read only the suffix. Reverse the sorted integer keys for descending
// production and ascending ID. A real zero stays zero. Removing an ID or
// reusing it at a different location cannot add a town to this batch.
function OpexTierReorder(s, unit, order, month)
{
  local keys = [];
  local span = order.span;
  local catalog = s.railScanCatalog;
  local opening = unit.rankLow == 0;
  local rate = opening && (MAGIC_FIX & 1) ? OpexBinomialTownPaxRate() : null;
  local top = 0;
  foreach (town in catalog.towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local id = town.id;
    if (!(id in order.ranks) || order.ranks[id] < unit.rankLow) continue;
    if (town.tile != order.tiles[id] || AITown.GetLocation(id) != town.tile) continue;
    // Keep the original population fallback at opening only.
    local p = opening ? OpexHubProduction(town, catalog.paxCargo, null, false, rate, true)
                    : AITown.GetLastMonthProduction(id, catalog.paxCargo);
    if (p > top) top = p;
    if (p >= 0) keys.append(p * span + (span - 1 - id));
  }
  if (month != OpexAirSiteValidityMonth()) return;
  if (keys.len() > unit.rankHigh - unit.rankLow + 1) keys.sort();
  local fresh = {};
  foreach (id, r in order.ranks) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    if (r < unit.rankLow) fresh.rawset(id, r);
  }
  local entered = 0;
  local next = unit.rankLow;
  for (local i = keys.len() - 1; i >= 0; i--) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local id = span - 1 - (keys[i] % span);
    if (next <= unit.rankHigh && order.ranks[id] > unit.rankHigh) entered++;
    fresh.rawset(id, next++);
  }
  if (month != OpexAirSiteValidityMonth()) return;
  order.ranks = fresh;
  order.month = month;
  if (DECISION_LOG) {
    if (opening) OpexDecide("RAIL_PAX_TIER", "phase=rank towns=" + keys.len() + " top=" + top);
    else OpexDecide("RAIL_PAX_TIER", "phase=refresh month=" + month
        + " rank_low=" + unit.rankLow + " rank_high=" + unit.rankHigh
        + " remaining=" + keys.len() + " entered=" + entered);
  }
}

function OpexTierPrepare(s, unit)
{
  if (!("paxTierOrder" in s)) {
    local initial = OpexTierOpening(s);
    while (initial.getstatus() != "dead") {
      resume initial;
      if (initial.getstatus() != "dead") yield null;
    }
  }
  local order = s.paxTierOrder;
  if (!("lotReplay" in unit) && unit.rankHigh + 1 < order.ranks.len()) {
    local month = OpexAirSiteValidityMonth();
    // A crossing invalidates the entire read. Retry from the new month.
    // If even a full visit crosses again, use the intact previous order so
    // a starved worker still progresses. The next slice will try again.
    local retry = true;
    while (month != order.month) {
      local work = OpexTierReorder(s, unit, order, month);
      while (work.getstatus() != "dead") {
        resume work;
        if (work.getstatus() != "dead") yield null;
      }
      if (month == order.month) break;
      if (!retry) {
        if (DECISION_LOG) OpexDecide("RAIL_PAX_TIER", "phase=stale rank_low=" + unit.rankLow);
        break;
      }
      retry = false;
      month = OpexAirSiteValidityMonth();
    }
  }
  // Project only live opening identities onto the current catalog. The base
  // scan still owns orientation, distance filters and the old/old exclusion.
  local towns = s.railScanCatalog.towns;
  local rank = array(towns.len(), order.tiles.len());
  foreach (i, town in towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local id = town.id;
    if (id in order.ranks && order.tiles[id] == town.tile
        && (order.ranks[id] > unit.rankHigh || AITown.GetLocation(id) == town.tile))
      rank[i] = order.ranks[id];
  }
  s.paxTierRank <- rank;
}

function OpexRailPaxTierScanMonthly(s, unit, out, stats)
{
  local prep = OpexTierPrepare(s, unit);
  while (prep.getstatus() != "dead") {
    resume prep;
    if (prep.getstatus() != "dead") yield null;
  }
  local scan = OpexRailPaxTierScanBeforeMonthly(s, unit, out, stats);
  while (scan.getstatus() != "dead") {
    resume scan;
    if (scan.getstatus() != "dead") yield null;
  }
}

OpexRailPaxTierScanBeforeMonthly <- OpexRailPaxTierScanTier;
::OpexRailPaxTierScanTier = OpexRailPaxTierScanMonthly;
