// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
require("rail_lot_bound.nut");
require("rail_lot_publish.nut");

// Never use a second copy of a distance window as the template for a
// newly opened cargo. The base routine mutates the original queue.
function OpexRailLotAddCargoRevisit(s, units, index)
{
  local copies = [];
  foreach (u in units) if ("lotReplay" in u && u.kind == "freight") {
    copies.append(u);
    u.kind = "replay";
  }
  local added = OpexRailLotAddCargoBeforeRevisit(s, units, index);
  foreach (u in copies) u.kind = "freight";
  return added;
}

// Refreshes also replace tables when no vehicle changed. Compare only
// the immutable freight profiles, in slices even for long consists.
function OpexLotEquivalent(a, b)
{
  return OpexLotSame(OpexLotEquipment(a), OpexLotEquipment(b));
}

// Keep only the immutable equipment tables used in the last reading.
// No reference to the generator, its owner or the industrial catalogue.
function OpexLotEquipment(cat)
{
  return { wagonByCargo = cat.wagonByCargo, locoByCargoWagons = cat.locoByCargoWagons,
      locoByCargoWagonsDist = cat.locoByCargoWagonsDist, maxTrainLength = cat.maxTrainLength };
}

function OpexLotRecord(owner, s, generated, unit, candidates, stats)
{
  OpexRailLotProtect(owner, s);
  if ("lotReplay" in unit) OpexLotRevisitPublish(owner, s, generated, unit, candidates, stats);
  else ::OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
  if ("tier" in unit && (RAIL_LOT_FRESH & 16)) s.lotTierBatch <- generated;
  this.finished = unit;
  if ("bandLog" in s) this.log = s.bandLog;
}

function OpexLotRemember(scope, unit)
{
  local row = null;
  if ("lotReplay" in unit) {
    row = scope.history[unit.lotSlot];
  } else {
    row = { cargo = unit.cargo, low = unit.low, high = unit.high, slot = scope.history.len() };
    scope.history.append(row);
  }
  row.ops <- scope.log != null ? scope.log.ops : scope.cost;
  row.previous <- OpexLotEquipment(scope.job.railScanCatalog);
}

// A replacement while comparing supersedes the pending queue. Recompute
// against each band's last actual scan. Never splice the active unit.
function OpexLotReorder(scope)
{
  local s = scope.job;
  local units = scope.units;
  local owner = scope.owner;
  while (OpexRailLotChanged(s, owner._catalog, "railLocos")) {
    local fresh = clone owner._catalog;
    local equivalent = OpexLotEquivalent(s.railScanCatalog, fresh);
    local same = false;
    while (equivalent.getstatus() != "dead") {
      same = resume equivalent;
      if (equivalent.getstatus() != "dead") yield null;
    }
    if (same) {
      if (owner._catalog.railLocos != fresh.railLocos) continue;
      return;
    }
    if (!(RAIL_LOT_FRESH & 2)) {
      fresh.industries = s.railScanCatalog.industries;
      fresh.producers = s.railScanCatalog.producers;
    }
    local rows = clone scope.history;
    local compare = OpexLotCompare(s.railScanCatalog, fresh, rows);
    while (compare.getstatus() != "dead") {
      resume compare;
      if (compare.getstatus() != "dead") yield null;
    }
    // Save can discard the suspended generator here. A new copy of
    // identical trains must not restart a long comparison.
    yield null;
    if (owner._catalog.railLocos != fresh.railLocos) {
      local latest = clone owner._catalog;
      equivalent = OpexLotEquivalent(fresh, latest);
      while (equivalent.getstatus() != "dead") {
        same = resume equivalent;
        if (equivalent.getstatus() != "dead") yield null;
      }
      if (!same || owner._catalog.railLocos != latest.railLocos) continue;
    }
    for (local i = units.len() - 1; i >= scope.index; i--)
      if ("lotReplay" in units[i]) units.remove(i);
    // Keep the original suffix and all its leanPlan windows intact.
    // Replays get independent scans. Unread bands have no measured cost.
    foreach (i, row in rows) {
      local band = [];
      OpexAsyncAddRailBand(band, "freight", row.cargo, row.low, row.high, 0, s.railScanCatalog.bounds.railMax);
      local unit = "template" in row ? clone row.template : band[0];
      unit.lotReplay <- true;
      unit.lotSlot <- row.slot;
      units.insert(scope.index + i, unit);
    }
    s.railBandCount = units.len();
    break;
  }
}

function OpexRailLotGenerateRevisit(owner, s)
{
  local lines = s.lines;
  local abandoned = s.abandoned;
  local scope = { owner = owner, job = s, units = null, index = 0,
      history = [], finished = null, cost = 0, log = null,
      OpexAsyncPublishRailBand = OpexLotRecord,
      OpexLongGoodsFindCargoId = OpexRailLotGoodsId,
      OpexAsyncBuildRailUnits = OpexRailLotUnits, OpexAsyncScanRailBand = OpexRailLotScan,
      OpexAsyncFreightCandidates = OpexRailLotGoods, OpexRailGoodsLogged = OpexRailLotGoodsLogged };
  local generate = DECISION_LOG ? OpexRailLotBaseLogged : OpexRailLotBase;
  local child = generate.bindenv(scope)(owner, s);
  while (child.getstatus() != "dead") {
    local mark = OpexOpsMeasureBegin();
    resume child;
    scope.cost += OpexOpsMeasureEnd(mark);
    if (child.getstatus() == "dead") break;
    if (scope.finished != null) {
      if (scope.finished.kind == "freight" && (RAIL_LOT_FRESH & 8)) OpexLotRemember(scope, scope.finished);
      else if ((RAIL_LOT_FRESH & 16) && "tier" in scope.finished) OpexLotRememberTier(scope, scope.finished);
      scope.cost = 0;
      scope.log = null;
      scope.finished = null;
      yield null;
      // Wait before the iterator picks its next unit. A train released
      // during listWaiting still belongs to this boundary.
      if (("OpexRailListStepBase" in this) && scope.index < scope.units.len()
          && !("tier" in scope.units[scope.index])) {
        while (OpexRailListRest(owner, s.snapshot)) {
          s.listWaiting <- true;
          s.yieldTickToBuild <- true;
          yield null;
        }
      }
      if (scope.history.len() && OpexRailLotChanged(s, owner._catalog, "railLocos")) {
        local sort = OpexLotReorder(scope);
        while (sort.getstatus() != "dead") {
          resume sort;
          if (sort.getstatus() != "dead") yield null;
        }
      }
    } else yield null;
  }
  s.lines = lines;
  s.abandoned = abandoned;
}

::OpexRailLotAddCargoBeforeRevisit <- OpexRailLotAddCargo;
::OpexRailLotAddCargo = OpexRailLotAddCargoRevisit;
::OpexRailLotGenerate = OpexRailLotGenerateRevisit;
