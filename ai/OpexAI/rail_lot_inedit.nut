// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
require("rail_lot_blocked.nut");

// Match OpexEnsureSelectionPassLog.pay, not the later construction checks.
// The reserve's live entries are already in the portfolio. Only spare
// pairs can supply a new cut.
function OpexLotMissing(owner)
{
  OpexEnsureSelection(owner);
  local missing = { pax = true, freight = true };
  if ((RAIL_PAX_BIG_MAP & 8) && RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.spare.len())
    missing.pax = false;
  if (owner._projects == null || owner._projects.best == null) return missing;
  local available = OpexAvailableCapital();
  foreach (p in owner._projects.best) {
    if (p == null || p.mode != "rail" || !(p.kind in missing) || !missing[p.kind]) continue;
    if (OpexProjectFinanceCapital(p) > available) continue;
    missing[p.kind] = false;
    if (!missing.pax && !missing.freight) break;
  }
  return missing;
}

function OpexLotUnread(scope, kind)
{
  local units = scope.units;
  for (local i = scope.index; i < units.len(); i++) {
    local u = units[i];
    if ("lotReplay" in u) continue;
    if (kind == "pax" ? "tier" in u : u.kind == "freight") return i;
  }
  return -1;
}

// Do not sort the suffix. Move only one unit, keeping the relative order
// of the replays and of every cargo's lean windows. In a double shortage
// the tier goes first: it alone can also precede the advanced long-haul goods scan.
function OpexLotAdvance(scope, factory)
{
  local pos = scope.index;
  local units = scope.units;
  if (pos >= units.len()) return;
  local front = units[pos];
  local replay = "lotReplay" in front;
  if (!factory && !replay && front.kind != "long_goods") return;
  local missing = OpexLotMissing(scope.owner);
  local next = missing.pax ? OpexLotUnread(scope, "pax") : -1;
  if (next < 0 && replay && missing.freight) next = OpexLotUnread(scope, "freight");
  if (next > pos) {
    local u = units.remove(next);
    units.insert(pos, u);
  }
}

// A pending step alone proves nothing. Only defer when the factory
// reader actually found an eligible source. Restore the cursor so that
// the ordinary step revalidates the source on the next boundary.
function OpexLotFactoryScan(owner, s, generated, row)
{
  if (OpexLotUnread(this, "pax") >= 0 && OpexLotMissing(owner).pax) {
    owner._factory.cursor = this.cursor;
    this.deferred = true;
    return;
  }
  local scan = ::OpexFactoryScan(owner, s, generated, row);
  while (scan.getstatus() != "dead") {
    resume scan;
    if (scan.getstatus() != "dead") yield null;
  }
}

function OpexLotServiceFactory(scope)
{
  scope.deferred = false;
  scope.OpexFactoryScan <- OpexLotFactoryScan;
  scope.cursor <- scope.owner._factory.cursor;
  local work = OpexFactoryStep.bindenv(scope)(scope.owner, scope.job, scope.pending);
  while (work.getstatus() != "dead") {
    resume work;
    if (work.getstatus() != "dead") yield null;
  }
  if (!scope.deferred) delete scope.pending;
}

// Keep the ordinary iterator byte-for-byte unchanged for masks 0..63.
// Only the two marked boundaries differ from the ordinary lot iterator.
// Discard the queue with its job so a later scan starts with current data.
function OpexRailLotGenerateMissing(owner, s)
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
      // BEGIN factory boundary
      if ("factoryPending" in s) {
        scope.pending <- s.factoryPending;
        delete s.factoryPending;
      }
      yield null;
      scope.deferred <- false;
      if ("pending" in scope) {
        local work = OpexLotServiceFactory(scope);
        while (work.getstatus() != "dead") {
          resume work;
          if (work.getstatus() != "dead") yield null;
        }
      }
      // END factory boundary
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
      // BEGIN unread boundary
      // An offer can return during listWaiting or a long comparison.
      if (scope.deferred && !OpexLotMissing(owner).pax) {
        local retry = OpexLotServiceFactory(scope);
        while (retry.getstatus() != "dead") {
          resume retry;
          if (retry.getstatus() != "dead") yield null;
        }
      }
      OpexLotAdvance(scope, scope.deferred);
      // END unread boundary
    } else yield null;
  }
  s.lines = lines;
  s.abandoned = abandoned;
}

::OpexRailLotGenerate = OpexRailLotGenerateMissing;
