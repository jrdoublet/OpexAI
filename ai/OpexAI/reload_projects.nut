// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Project list of a loaded game. Load drops every project, and the first list then read every mode in
 * one call: three to four months without the main loop for several hundred lines. That call now keeps
 * what is short: trucks, ships, the plans of the airport scan and the final choice. The rail offers come
 * from the save. The asynchronous batch reads the rest, like any later refresh: rail, band by band, or
 * the buses of a company on roads alone. A new game installs none of this but the offers in its saves. */
RELOAD_LIST_INSTALLED <- false;
RELOAD_LIST_OWNER <- null; // set until a batch has published the whole missing mode
RELOAD_LIST_MODE <- "rail";
/* Rail bands to read before the batch gives its extra time back: as many as the save had read. From
 * 512x512 up, no batch reads them all in ten years, and a faster one opened no more lines. */
RELOAD_LIST_BANDS <- 0;
RELOAD_LIST_OFFERS <- []; // rail offers of the save, until the first batch after Load answers for the list
RELOAD_LIST_KEYS <- {}; // on a large map, the keys of these offers for that batch
RELOAD_SAVED_SCALARS <- { integer = true, bool = true, string = true, ["null"] = true };

/* A copy the save format takes: no floating point number, so those go apart, as text. The path plan of a
 * search stays out: Load drops that search. Anything else the format refuses would lose the whole save:
 * null instead of that offer. */
function OpexReloadOfferSaved(offer)
{
  local saved = {}, reals = {};
  foreach (key, value in offer) {
    local kind = typeof value;
    if (kind in RELOAD_SAVED_SCALARS) saved[key] <- value;
    else if (kind == "float") reals[key] <- value.tostring();
    else if (key != "railPlan") {
      if (kind != "table") return null;
      foreach (item in value) if (!(typeof item in RELOAD_SAVED_SCALARS)) return null;
      saved[key] <- value;
    }
  }
  saved.reals <- reals;
  return saved;
}

// Null when the game cannot read a number back: "inf", or "1e-05", without a point.
function OpexReloadOfferLoaded(saved)
{
  local offer = clone saved;
  delete offer.reals;
  try {
    foreach (key, text in saved.reals) offer[key] <- text.tofloat();
  } catch (error) {
    return null;
  }
  return offer;
}

// False once Save is down to its reserve.
function OpexReloadTakeOffers(projects, offers, taken)
{
  foreach (project in projects) {
    if (AIController.GetOpsTillSuspend() < SAVE_OPS_RESERVE) return false;
    if (project.mode != "rail" || project in taken) continue;
    taken[project] <- true;
    local saved = OpexReloadOfferSaved(project.payload);
    if (saved != null) offers.append(saved);
  }
  return true;
}

/* The rail offers of the list, the chosen ones first. From 512x512 up no batch reads them all in ten
 * years, and the few of its first bands mostly fail, a month each. */
function OpexReloadOffers(owner)
{
  if (owner._projects == null) return RELOAD_LIST_OFFERS; // saved again before the first list
  local offers = [], taken = {};
  if (OpexReloadTakeOffers(owner._projects.best, offers, taken))
    foreach (group in owner._projects.candidateGroups) if (!OpexReloadTakeOffers(group, offers, taken)) break;
  return offers;
}

function OpexSaveProjects()
{
  local saved = this._saveBeforeProjects();
  if (SAVE_FULL_STATE) saved.railOffers <- OpexReloadOffers(this);
  if (DECISION_LOG && SAVE_FULL_STATE) OpexDecide("RELOAD_SAVE", "offers=" + saved.railOffers.len());
  return saved;
}

function OpexLoadProjects(version, data)
{
  this._loadBeforeProjects(version, data);
  ::RELOAD_LIST_OFFERS = data != null && "railOffers" in data ? data.railOffers : [];
}

// Trucks and subsidized lines are in the first list: on roads, only the other buses are missing.
function OpexReloadMissing(project)
{
  return project.mode == RELOAD_LIST_MODE
      && (project.mode == "rail" || project.kind == "pax" && !OpexProjectIsPersistentSpecial(project));
}

/* The missing mode as published so far, by the batch or by the monthly search: before the first list, the
 * offers of the save, and with them the batch has nothing to make up for. The catalogue has been read again
 * since: no offer for a cargo it has no train for. A line laid or a failed search has already taken its
 * projects out of these groups. */
function OpexReloadPublished(owner)
{
  local candidates = [];
  if (owner._projects == null) {
    local catalog = owner._catalog;
    foreach (saved in RELOAD_LIST_OFFERS) {
      local offer = OpexReloadOfferLoaded(saved);
      if (offer != null && offer.cargo in catalog.wagonByCargo && offer.cargo in catalog.locoByCargoWagons)
        candidates.append(offer);
    }
    if (candidates.len() > 0) ::RELOAD_LIST_BANDS = 0;
  } else foreach (group in owner._projects.candidateGroups) foreach (project in group)
    if (OpexReloadMissing(project)) candidates.append(project.payload);
  return candidates;
}

// As many projects are chosen as in a whole list.
function OpexReloadListFull(owner)
{
  return owner._projects != null && owner._projects.stats.budgetSelected == PROJECT_TOP_K;
}

/* The first list leaves the whole rail to the batch. Until it is back, a list that would read every
 * passenger pair again, even for a new engine or industry, is what has been published so far: those pairs
 * are the long call. Only the first year and the choice between planes and trains still need them at once.
 * The monthly search of a single freight cargo stays as it is. Large maps read rail in slices, never in one
 * call: only their first list changes. */
function OpexBuildCandidatesReloaded(catalog, budget, lines, abandonedPairs = null, profile = null,
    paxProfile = null, paxCandidateProfile = null, paxCruiseCache = null, freightCruiseCache = null,
    generatePax = true, generateFreight = true, paxBand = PAX_BAND_ALL, freightCargo = null,
    targetKind = null, targetId = -1)
{
  local owner = RELOAD_LIST_OWNER;
  if (owner != null && targetKind == null && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && !MODE_PRIO_POOL_PASS
      && (generatePax && CANDIDATE_SLICES_MODE <= 0 || owner._projects == null)) {
    local rail = OpexEmptyRailCandidates();
    // Without a freight offer, the first list asks again, cargo by cargo and without passengers.
    if (generatePax) rail.candidates = OpexReloadPublished(owner);
    return rail;
  }
  return OpexBuildCandidatesBeforeReloaded(catalog, budget, lines, abandonedPairs, profile, paxProfile,
      paxCandidateProfile, paxCruiseCache, freightCruiseCache, generatePax, generateFreight, paxBand,
      freightCargo, targetKind, targetId);
}

/* With the offers of the save, the first list does not wait for the airport scan: the planes join it as
 * they do in any other year. Building goes on at once, not after a turn of every task. */
function OpexAirRebuildStartReloaded(owner, task, ym, fleetPlan, refreshReason, fullLayerRegen = false,
    generationStartYear = 0, layerRegenReason = null)
{
  local scan = OpexAirRebuildStartBeforeReloaded(owner, task, ym, fleetPlan, refreshReason, fullLayerRegen,
      generationStartYear, layerRegenReason);
  if (scan && owner._projects == null && RELOAD_LIST_OFFERS.len() > 0) {
    OpexAirPublishPartial(owner, task.airRebuildState);
    if ((SCALE_FIX & 32) && SCALE_BUILD != null) SCALE_BUILD.due = true;
  }
  return scan;
}

// Finding the bus stops of every town takes most of the first list of a company on roads alone.
function OpexRoadSoloPaxCandidatesReloaded(catalog, lines, out, stats, abandonedPairs = null,
    targetKind = null, targetId = -1)
{
  if (RELOAD_LIST_OWNER == null || targetKind != null)
    return OpexRoadSoloPaxCandidatesBeforeReloaded(catalog, lines, out, stats, abandonedPairs,
        targetKind, targetId);
  out.extend(OpexReloadPublished(RELOAD_LIST_OWNER));
}

// The buses found so far replace those of the smaller read before them.
function OpexReloadPublishBuses(owner, buses)
{
  local projects = owner._projects, groups = {};
  foreach (group in projects.candidateGroups) foreach (project in group)
    if (!OpexReloadMissing(project)) OpexProjectRememberAll(groups, project, projects.stats);
  foreach (project in buses) OpexProjectRememberAll(groups, project, projects.stats);
  projects.candidateGroups = groups;
  OpexProjectsRecountGroups(projects);
  owner._projects = OpexReselectProjects(projects, OpexAvailableCapital(), owner._abandonedPairs, owner._lines);
}

// The buses of the towns of this catalogue, without those that a line laid during the read has taken.
function OpexAsyncReloadBuses(owner, s, catalog, buses)
{
  local found = [];
  local search = OpexAsyncRoadSoloPaxCandidates(catalog, s.lines, found, OpexProjectEmptyRoad().stats,
      s.abandoned);
  while (search.getstatus() != "dead") { resume search; yield null; }
  local context = OpexIncrRevalidateIndexContext(owner._lines);
  foreach (candidate in found) {
    local project = OpexProjectFromCandidate(candidate);
    if (OpexCandidateStillValidIndexed(project, owner._lines, owner._abandonedPairs, context))
      buses.append(project);
  }
}

/* The batch only reads trucks. The buses of the largest towns come before them, twice as many towns each
 * time until the list is full; the buses of every town join the trucks before the publication. */
function OpexAsyncGenerateModeReloaded(owner, s, mode)
{
  local missing = owner == RELOAD_LIST_OWNER; // a company on roads alone has no other mode
  if (missing) {
    local towns = clone s.catalog.towns;
    towns.sort(OpexAirCatalogCompareTownPrio); // no plane has ranked them: by population
    // Two towns make the smallest line.
    for (local count = 2; count < towns.len() && !OpexReloadListFull(owner); count *= 2) {
      local buses = [], catalog = clone s.catalog;
      catalog.towns = towns.slice(0, count);
      local part = OpexAsyncReloadBuses(owner, s, catalog, buses);
      while (part.getstatus() != "dead") { resume part; yield null; }
      OpexReloadPublishBuses(owner, buses);
    }
  }
  local trucks = OpexAsyncGenerateModeBeforeReloaded(owner, s, mode);
  while (trucks.getstatus() != "dead") { resume trucks; yield null; }
  if (!missing) return;
  local every = OpexAsyncReloadBuses(owner, s, s.catalog, s.outputs.road.projects);
  while (every.getstatus() != "dead") { resume every; yield null; }
}

/* An extra statue must leave the price of the chosen projects. That of a short list says nothing about the
 * cash of the lines to come: wait until the list is full, or until the bands of the save are back. */
function OpexStatueExtraTownsHookReloaded(ai, strict, kept)
{
  if (RELOAD_LIST_OWNER == null || RELOAD_LIST_BANDS == 0 || OpexReloadListFull(ai))
    OpexStatueExtraTownsHookBeforeReloaded(ai, strict, kept);
}

/* On a large map the bands pass over the offers of the save, already in the list. The last publication of
 * the batch replaces the whole rail: those still there go with it. */
function OpexAsyncRegenPublishReloaded(owner, s)
{
  if ("reloadedRailPairs" in s && "rail" in s.outputs) foreach (key, group in owner._projects.candidateGroups)
    if (key in s.reloadedRailPairs) foreach (project in group)
      if (project.mode == "rail") s.outputs.rail.projects.append(project);
  OpexAsyncRegenPublishBeforeReloaded(owner, s);
}

// Answers the pace check only: the batch must still leave the planes to an open airport scan.
function OpexAirCatalogClosedOnce(owner)
{
  ::OpexAsyncAirCatalogPending = OpexAsyncAirCatalogPendingBeforeReloaded;
  return false;
}

/* Once the first list is published, the batch owes the missing mode. Until the bands of the save are
 * back, it keeps the pace it has without an airport scan: that scan has its own share of the time. In the
 * first year it has none, trains are not funded yet, and the batch keeps the pace of a new game. */
function OpexAsyncRegenStepReloaded(owner)
{
  if (owner != RELOAD_LIST_OWNER || owner._projects == null) return OpexAsyncRegenStepBeforeReloaded(owner);
  owner._regenerateAfterLoad = false;
  // A saved refresh would hold every band until the end of the airport scan.
  local worker = owner._activeWorker;
  if (worker != null && "waitingForInitialCatalog" in worker.state)
    worker.state.waitingForInitialCatalog = false;
  local job = owner._asyncGenerationJob;
  if (job == null) {
    /* After a cancelled batch, or an acknowledgement of layers the batch had not read, the next one reads
     * the mode again: to it, those lines were never read and nothing was ever published. */
    if (!(RELOAD_LIST_MODE in owner._revisionsUsedByMode))
      owner._revisionsUsedByMode.rawset(RELOAD_LIST_MODE, {});
    owner._revisionsUsedByMode[RELOAD_LIST_MODE].rawset("lines", -1);
    if (owner._asyncLineSnapshot != null) owner._asyncLineSnapshot[RELOAD_LIST_MODE] = "?";
    ASYNC_LAST_PUBLISH_DATE[RELOAD_LIST_MODE] = 0;
  }
  if (RELOAD_LIST_BANDS > 0 && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE)
    ::OpexAsyncAirCatalogPending = OpexAirCatalogClosedOnce;
  local ran = OpexAsyncRegenStepBeforeReloaded(owner);
  ::OpexAsyncAirCatalogPending = OpexAsyncAirCatalogPendingBeforeReloaded;
  if (job == null) return ran;
  /* On a large map each slice publishes the whole rail list again: its own offers, and those the batch has
   * published. The offers of the save count as such, and once more when the rail part of the batch, months
   * later, starts a new table. */
  if (RELOAD_LIST_OFFERS.len() > 0) {
    ::RELOAD_LIST_OFFERS = [];
    if (CANDIDATE_SLICES_MODE > 0) foreach (key, group in owner._projects.candidateGroups)
      foreach (project in group) if (project.mode == "rail") RELOAD_LIST_KEYS.rawset(key, true);
  }
  if (RELOAD_LIST_KEYS.len() > 0) {
    if (!("publishedRailPairs" in job)) job.publishedRailPairs <- RELOAD_LIST_KEYS;
    else if (job.publishedRailPairs != RELOAD_LIST_KEYS) {
      foreach (key, known in RELOAD_LIST_KEYS) job.publishedRailPairs.rawset(key, true);
      job.reloadedRailPairs <- RELOAD_LIST_KEYS;
      ::RELOAD_LIST_KEYS = {};
    }
  }
  if ("railBandsCompleted" in job && job.railBandsCompleted >= RELOAD_LIST_BANDS) ::RELOAD_LIST_BANDS = 0;
  // A cancelled batch answers false. Only its last publication closes it and answers true.
  if (ran && owner._asyncGenerationJob == null) ::RELOAD_LIST_OWNER = null;
  return ran;
}

function OpexReloadListInstall(owner)
{
  local wholeLists = CANDIDATE_SLICES_MODE <= 0; // large maps already read rail and road in slices
  local buses = wholeLists && ROAD_SOLO_PAX_ENABLED && ROAD_BUS_NATIVE_SITES;
  if (!ASYNC_REGEN_ENABLED || !MODE_RAIL && !buses) return;
  ::RELOAD_LIST_OWNER = owner;
  ::RELOAD_LIST_MODE = buses ? "road" : "rail";
  local known = RAIL_BAND_JOURNAL_STATE.observed.len();
  ::RELOAD_LIST_BANDS = known > 0 ? known : 1;
  if (buses) owner._asyncGenerationPending = true; // the main loop already asks for rail
  if (RELOAD_LIST_INSTALLED) return;
  ::RELOAD_LIST_INSTALLED = true;
  if (buses) {
    ::OpexRoadSoloPaxCandidatesBeforeReloaded <- OpexRoadSoloPaxCandidates;
    ::OpexRoadSoloPaxCandidates = OpexRoadSoloPaxCandidatesReloaded;
    ::OpexAsyncGenerateModeBeforeReloaded <- OpexAsyncGenerateMode;
    ::OpexAsyncGenerateMode = OpexAsyncGenerateModeReloaded;
  } else {
    ::OpexBuildCandidatesBeforeReloaded <- OpexBuildCandidates;
    ::OpexBuildCandidates = OpexBuildCandidatesReloaded;
    ::OpexAirRebuildStartBeforeReloaded <- OpexAirRebuildStart;
    ::OpexAirRebuildStart = OpexAirRebuildStartReloaded;
    if (!wholeLists) {
      ::OpexAsyncRegenPublishBeforeReloaded <- OpexAsyncRegenPublish;
      ::OpexAsyncRegenPublish = OpexAsyncRegenPublishReloaded;
    }
  }
  ::OpexStatueExtraTownsHookBeforeReloaded <- OpexStatueExtraTownsHook;
  ::OpexStatueExtraTownsHook = OpexStatueExtraTownsHookReloaded;
  ::OpexAsyncAirCatalogPendingBeforeReloaded <- OpexAsyncAirCatalogPending;
  // Under the annual guard, which would put itself back over any other step.
  if (OpexAsyncRegenStep == OpexAsyncRegenStepAnnual) {
    ::OpexAsyncRegenStepBeforeReloaded <- OpexAsyncRegenStepBeforeAnnual;
    ::OpexAsyncRegenStepBeforeAnnual = OpexAsyncRegenStepReloaded;
  } else {
    ::OpexAsyncRegenStepBeforeReloaded <- OpexAsyncRegenStep;
    ::OpexAsyncRegenStep = OpexAsyncRegenStepReloaded;
  }
}

function OpexReconcileAfterLoadProjects()
{
  this._reconcileAfterLoadBeforeProjects();
  OpexReloadListInstall(this);
}

OpexAI._reconcileAfterLoadBeforeProjects <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadProjects;
OpexAI._saveBeforeProjects <- OpexAI.Save;
OpexAI.Save <- OpexSaveProjects;
OpexAI._loadBeforeProjects <- OpexAI.Load;
OpexAI.Load <- OpexLoadProjects;
