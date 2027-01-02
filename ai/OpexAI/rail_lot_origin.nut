// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// A nearby passenger or legacy line may also block the site. Leave those
// cases to the normal planner. Only an existing freight pickup of this
// cargo is a duplicate, including a secondary cargo.
function OpexLotOriginLoaded(lines, c)
{
  if (c.kind != "freight" || OpexIsLongGoodsCandidate(c)) return false;
  foreach (line in lines) {
    if (("mode" in line && line.mode != "rail") || !("kind" in line)
        || line.kind != "freight" || !("cargo" in line)) continue;
    if (OpexOriginCargoRelease(line, "A", c.cargo) != null) continue;
    if (AIMap.DistanceManhattan(c.src, line.originA) < ORIGIN_SEPARATION) return true;
  }
  return false;
}

// The caller is walking best by rank. Do not shift the next project into
// the current slot. The next pass materializes the updated selection.
function OpexLotOriginDrop(owner, project)
{
  local portfolio = owner._projects;
  local key = OpexProjectKeyFor(project);
  if (owner._railReadyStock != null && key in owner._railReadyStock)
    owner._airYearPrepDropStock(project.payload, "served", 0, 0);
  if (portfolio == null) return;
  if ("candidateGroups" in portfolio && key in portfolio.candidateGroups) {
    local group = portfolio.candidateGroups[key];
    local kept = [];
    foreach (p in (typeof group == "array" ? group : [group]))
      if (p.mode != "rail" || OpexIsLongGoodsCandidate(p.payload)) kept.append(p);
    if (kept.len()) portfolio.candidateGroups[key] = kept;
    else delete portfolio.candidateGroups[key];
    OpexProjectsRecountGroups(portfolio);
  }
  portfolio.rawset("selectionStale", true);
}

function OpexLotOriginBuild(year, project, rank, built, discards, anchor, yy)
{
  if (project != null && project.kind == "freight" && !OpexIsLongGoodsCandidate(project.payload)
      && !OpexProjectIsPersistentSpecial(project)) {
    local c = project.payload;
    // Busy searches that cannot enter the planner do not need another
    // pass over the lines. A precomputed rail plan can still be dispatched.
    if (this._railSearch == null || ("preparedDuringAirYear" in c && c.preparedDuringAirYear)) {
      if ("originCargoKeep" in c) delete c.originCargoKeep;
      if (OpexOriginServed(this._lines, c.src, false)) {
        local why = OpexOriginCargoWhy(this._lines, c.src, c.cargo);
        if (why != null) c.originCargoKeep <- why;
        else if (OpexLotOriginLoaded(this._lines, c)) {
          OpexLotOriginDrop(this, project);
          return { outcome = "deferred", discards = discards };
        }
      }
    }
  }
  local result = this._lotOriginBuildBase(year, project, rank, built, discards, anchor, yy);
  return result;
}

// Final asynchronous publication otherwise reinstalls the held project whenever
// only its pickup, not both endpoints, has been served in the meantime.
function OpexLotOriginMerge(generated, lines, abandoned)
{
  if (lines.len() && generated.projects.len()) {
    local batch = { index = OpexOriginBuckets(lines) };
    local kept = [];
    foreach (p in generated.projects) {
      if (p.kind == "freight" && !OpexProjectIsPersistentSpecial(p)
          && OpexLotOriginLoaded(OpexRailBatchLines(batch, lines, p.src), p.payload)) continue;
      kept.append(p);
    }
    generated.projects = kept;
  }
  OpexLotOriginBaseMerge(generated, lines, abandoned);
}

// Ordinary GOOD bands leave long trips from our fed factories to the long-haul planner.
// On large maps the single long-haul goods unit at the tail may never be reached.
// Move that unit once, after a durable positive window was observed for
// a producer still in this catalogue. Its own live input, export, supply
// and station checks still decide admission when the unit starts.
function OpexLotOriginGoods(s, units, pos)
{
  if (!SAVE_FULL_STATE || LONG_GOODS_STATE == null || !("lotGoods" in s)
      || s.lotGoods < 0 || "lotGoodsMoved" in s || pos >= units.len()) return;
  local state = LONG_GOODS_STATE;
  local cat = s.railScanCatalog;
  if (!state.rows.len() || !(s.lotGoods in cat.producers)) return;
  foreach (si in cat.producers[s.lotGoods]) {
    local site = cat.industries[si];
    if (!(site.id in state.rows)) continue;
    local row = state.rows[site.id];
    if (row.tile != site.tile || !OpexLongGoodsSampleFresh(row.month, state.month)
        || !OpexLongGoodsSourceDurable(row) || OpexLongGoodsMeanValue(row.residual) <= 0) continue;
    for (local i = pos; i < units.len(); i++) {
      if (units[i].kind != "long_goods") continue;
      s.lotGoodsMoved <- true;
      if (i > pos) {
        local goods = units.remove(i);
        units.insert(pos, goods);
      }
      break;
    }
    return;
  }
}

function OpexLotOriginRecord(owner, s, generated, unit, candidates, stats)
{
  OpexLotOriginRecordBase(owner, s, generated, unit, candidates, stats);
  if (unit.kind == "long_goods") s.lotGoodsMoved <- true;
  else OpexLotOriginGoods(s, this.units, this.index);
}

function OpexLoadRailListFirstByOrigin()
{
  OpexLoadRailListFirstBeforeByOrigin();
  OpexAI._lotOriginBuildBase <- OpexAI._tryBuildRailProject;
  OpexAI._tryBuildRailProject <- OpexLotOriginBuild;
  ::OpexLotOriginBaseMerge <- OpexAsyncFilterLiveRail;
  ::OpexAsyncFilterLiveRail = OpexLotOriginMerge;
  // Revisit iterator (8 or 16), also used by the unread queue (64).
  if (RAIL_LOT_FRESH & (24 | 64)) {
    ::OpexLotOriginRecordBase <- OpexLotRecord;
    ::OpexLotRecord = OpexLotOriginRecord;
  } else {
    ::OpexLotOriginRecordBase <- OpexRailLotPublishBand;
    ::OpexRailLotPublishBand = OpexLotOriginRecord;
  }
}

::OpexLoadRailListFirstBeforeByOrigin <- OpexLoadRailListFirst;
::OpexLoadRailListFirst = OpexLoadRailListFirstByOrigin;
