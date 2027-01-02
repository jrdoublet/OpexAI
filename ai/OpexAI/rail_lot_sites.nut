// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// A rail band search may outlive several industry catalogues. Build each cargo index
// only on demand. A close event can precede the next full catalogue read.
function OpexLotSites(owner)
{
  local cat = owner._catalog;
  local view = owner._lotSites;
  if (view == null || view.industries != cat.industries || view.producers != cat.producers
      || view.acceptors != cat.acceptors || view.towns != cat.townAcceptors
      || view.size != cat.industries.len() || view.locos != cat.railLocos) {
    view = { industries = cat.industries, producers = cat.producers, acceptors = cat.acceptors,
        size = cat.industries.len(), locos = cat.railLocos,
        towns = cat.townAcceptors, byCargo = {}, closed = owner._lotClosed };
    owner._lotSites = view;
  }
  return view;
}

function OpexLotSiteValid(view, c)
{
  if (RAIL_LOT_FRESH & 1) {
    if ("loco" in c && c.loco != null && !AIEngine.IsBuildable(c.loco.id)) return false;
    if ("wagon" in c && c.wagon != null && !AIEngine.IsBuildable(c.wagon.id)) return false;
  }
  if (c.kind != "freight") return true;
  local cargo = c.cargo;
  if (!(cargo in view.byCargo)) {
    local sources = {}, sinks = {}, towns = {};
    if (cargo in view.producers) foreach (index in view.producers[cargo]) {
      local site = view.industries[index];
      if (site.id >= 0 && (view.closed == null || !(site.id in view.closed))) sources.rawset(site.tile, true);
    }
    if (cargo in view.acceptors) foreach (index in view.acceptors[cargo]) {
      local site = view.industries[index];
      if (site.id >= 0 && (view.closed == null || !(site.id in view.closed))) sinks.rawset(site.tile, true);
    }
    if (cargo in view.towns) foreach (town in view.towns[cargo]) towns.rawset(town.tile, town.id);
    view.byCargo.rawset(cargo, { sources = sources, sinks = sinks, towns = towns });
  }
  local index = view.byCargo[cargo];
  if (!(c.src in index.sources)) return false;
  if ("dstTown" in c && c.dstTown >= 0)
    return c.dst in index.towns && index.towns[c.dst] == c.dstTown;
  return c.dst in index.sinks;
}

function OpexLotSiteDrop(view, p)
{
  return p.mode == "rail" && !OpexProjectIsPersistentSpecial(p)
      && !OpexLotSiteValid(view, p.payload);
}

// OpexRailPrepMergeAlternatives also admits ready plans absent from groups.
function OpexLotSiteStock(owner, view)
{
  if (!(MODE_AIR && MODE_RAIL) || owner._railReadyStock == null) return false;
  local stale = [];
  foreach (key, entry in owner._railReadyStock) {
    if (entry != null && "project" in entry && entry.project != null && OpexLotSiteDrop(view, entry.project))
      stale.append(entry.project.payload);
  }
  foreach (candidate in stale) owner._airYearPrepDropStock(candidate, "obsolete", 0, 0);
  return stale.len() > 0;
}

// Keep other modes in a mixed group. The portfolio may also contain
// rail offers from an earlier lot, absent from the current generator.
function OpexLotSiteGroups(owner, s, view)
{
  local portfolio = owner._projects;
  if (portfolio == null || !("candidateGroups" in portfolio)) return;
  local stockChanged = OpexLotSiteStock(owner, view);
  local groups = portfolio.candidateGroups;
  local dropped = [];
  foreach (key, group in groups) {
    local list = typeof group == "array" ? group : [group];
    local kept = null;
    foreach (i, p in list) {
      if (OpexLotSiteDrop(view, p)) {
        if (kept == null) kept = list.slice(0, i);
      } else if (kept != null) kept.append(p);
    }
    if (kept == null) continue;
    dropped.append(key);
    groups[key] = kept;
  }
  if (!dropped.len() && !stockChanged) return;
  foreach (key in dropped) {
    if (!groups[key].len()) delete groups[key];
    if (s != null && "publishedRailPairs" in s && key in s.publishedRailPairs) delete s.publishedRailPairs[key];
  }
  OpexProjectsRecountGroups(portfolio);
  owner._projects = OpexReselectProjects(portfolio, OpexAvailableCapital(), owner._abandonedPairs, owner._lines);
  owner._ranked = owner._projects.rail;
}

function OpexLotSiteBatch(view, generated, published, merging)
{
  local kept = null;
  foreach (i, p in generated.projects) {
    if (OpexLotSiteDrop(view, p)) {
      if (kept == null) kept = generated.projects.slice(0, i);
      local key = OpexProjectKeyFor(p);
      if (key in published) delete published[key];
    } else if (kept != null) kept.append(p);
  }
  if (kept == null) return;
  generated.projects = kept;
  if (merging) return; // FilterLiveRail rebuilds the lists after its own checks.
  local payloads = [];
  foreach (p in kept) payloads.append(p.payload);
  generated.rail.candidates = payloads;
  generated.rail.best = OpexTopK(payloads, TOP_K);
  generated.rail.bands = OpexBands(payloads);
}

function OpexLotSitePublish(owner, s, generated, unit, candidates, stats)
{
  local previous = owner._lotSites;
  local view = OpexLotSites(owner);
  if (previous != view) OpexLotSiteGroups(owner, s, view);
  if (!("lotOwner" in generated)) generated.lotOwner <- owner.weakref();
  if (!("lotView" in generated) || generated.lotView != view) {
    OpexLotSiteBatch(view, generated, s.publishedRailPairs, false);
    generated.lotView <- view;
  }
  if (candidates.len()) {
    local kept = null;
    foreach (i, c in candidates) {
      if (!OpexLotSiteValid(view, c)) {
        if (kept == null) kept = candidates.slice(0, i);
      } else if (kept != null) kept.append(c);
    }
    if (kept != null) candidates = kept;
  }
  OpexLotSiteBasePublish(owner, s, generated, unit, candidates, stats);
}

// A band may be suspended for several ticks after an engine withdrawal.
// Invalidate held offers now. The suspended generator still has its own
// lotView and checks it against the current view at publication.
function OpexLotSiteStep(owner)
{
  if (owner._catalog != null && owner._lotLocos != owner._catalog.railLocos) {
    owner._lotLocos = owner._catalog.railLocos;
    if (owner._projects != null) OpexLotSiteGroups(owner, owner._asyncGenerationJob, OpexLotSites(owner));
  }
  return OpexLotSiteBaseStep(owner);
}

function OpexLotSiteMerge(generated, lines, abandoned)
{
  if ("lotOwner" in generated && generated.lotOwner != null) {
    local owner = generated.lotOwner;
    local view = OpexLotSites(owner);
    local s = owner._asyncGenerationJob;
    local published = s != null && "publishedRailPairs" in s ? s.publishedRailPairs : {};
    OpexLotSiteStock(owner, view);
    OpexLotSiteBatch(view, generated, published, true);
  }
  OpexLotSiteBaseMerge(generated, lines, abandoned);
}

// Match complete endpoint fields. A town, a cargo and an industry may
// all have the same number. Include the geometric and site memories.
function OpexLotSiteRefusal(key, number)
{
  local end = key.len();
  local pair = "freight|";
  local memory = "railmem|";
  if (end < pair.len()) return false;
  if (key.slice(0, pair.len()) != pair) {
    if (key.slice(0, memory.len()) != memory) return false;
    local prefix = "railmem|src|freight|";
    if (end <= prefix.len()) return false;
    local tag = key.slice(0, prefix.len());
    if (tag == prefix || tag == "railmem|dst|freight|") {
      local suffix = "|i" + number;
      return key.slice(end - suffix.len()) == suffix;
    }
    if (tag != "railmem|sig|freight|" && tag != "railmem|geo|freight|") return false;
  }
  local last = end - 1;
  while (last >= 0 && key[last] != '|') last--;
  if (key.slice(last + 1) == number) return true;
  local first = last - 1;
  while (first >= 0 && key[first] != '|') first--;
  return first >= 0 && key.slice(first + 1, last) == number;
}

function OpexLotSiteForget(owner, id)
{
  local tables = [owner._abandonCounts, owner._abandonedPairs];
  local s = owner._asyncGenerationJob;
  if (s != null && "abandoned" in s) tables.append(s.abandoned);
  local number = id.tostring();
  foreach (entries in tables) {
    if (entries == null) continue;
    local keys = [];
    // Every match contains the number: let the native search discard the rest.
    foreach (key, value in entries)
      if (key.find(number) != null && OpexLotSiteRefusal(key, number)) keys.append(key);
    foreach (key in keys) delete entries[key];
    if (entries == owner._abandonedPairs && keys.len() && LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  }
  owner._lotSites = null;
}

function OpexLotSiteClose(event)
{
  this._lotSiteCloseBase(event);
  local e = AIEventIndustryClose.Convert(event);
  if (e == null) return;
  local id = e.GetIndustryID();
  if (this._lotClosed == null) this._lotClosed = {};
  this._lotClosed.rawset(id, true);
  OpexLotSiteForget(this, id);
}

function OpexLotSiteOpen(event)
{
  this._lotSiteOpenBase(event);
  local e = AIEventIndustryOpen.Convert(event);
  if (e == null) return;
  local id = e.GetIndustryID();
  if (this._lotClosed != null && id in this._lotClosed) delete this._lotClosed[id];
  OpexLotSiteForget(this, id);
}

function OpexLoadRailListFirstSites()
{
  OpexLoadRailListFirstBeforeSites();
  OpexAI._lotSites <- null;
  OpexAI._lotClosed <- null;
  OpexAI._lotSiteCloseBase <- OpexAI._onIndustryClose;
  OpexAI._onIndustryClose <- OpexLotSiteClose;
  OpexAI._lotSiteOpenBase <- OpexAI._onIndustryOpen;
  OpexAI._onIndustryOpen <- OpexLotSiteOpen;
  ::OpexLotSiteBasePublish <- OpexAsyncPublishRailBand;
  ::OpexAsyncPublishRailBand = OpexLotSitePublish;
  ::OpexLotSiteBaseMerge <- OpexAsyncFilterLiveRail;
  ::OpexAsyncFilterLiveRail = OpexLotSiteMerge;
  if (RAIL_LOT_FRESH & 1) {
    OpexAI._lotLocos <- null;
    ::OpexLotSiteBaseStep <- OpexAsyncRegenStep;
    ::OpexAsyncRegenStep = OpexLotSiteStep;
  }
}

::OpexLoadRailListFirstBeforeSites <- OpexLoadRailListFirst;
::OpexLoadRailListFirst = OpexLoadRailListFirstSites;
