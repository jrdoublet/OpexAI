// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Debut en tranches. La regeneration publie la premiere bande apres validation et
 * dedoublonnage. La generation par lots peut deja avoir acquitte les couches. Demander
 * explicitement le mode rail, sans inventer de revision du catalogue. */
require("mode_prio_slices_generated.nut");

function OpexModePrioEnabledModeFirst()
{
  return MODE_AIR && MODE_RAIL && ASYNC_REGEN_ENABLED;
}

function OpexPriorityWaiting()
{
  return MODE_PRIO_STATE == MODE_PRIO_PENDING && OpexModePrioEnabledModeFirst() && OpexModePrioStartYear();
}

function OpexModePrioAwaitsRailPoolModeFirst()
{
  return false;
}

/* L'arbitrage air-rail a deja configure le rail voyageurs et annule le lot precedent.
 * Apres Load les iterateurs sont perdus. Relancer aussi dans ce cas. */
function OpexPriorityRequest()
{
  if (this._asyncGenerationJob != null) {
    this._asyncGenerationJob = null;
    this._waitingForRailPublication = false;
  }
  this._asyncGenerationPending = true;
}

function OpexPriorityObserve(alternatives, capitalBudget, railPool)
{
  if (MODE_PRIO_STATE != MODE_PRIO_UNSEEN) return;
  OpexPriorityOriginalObserve(alternatives, capitalBudget, false);
  if (OpexPriorityWaiting()) this._priorityRequest();
}

/* La recherche aerienne peut publier des le premier lot dans un portefeuille existant.
 * Sa selection paresseuse ne repasse pas par OpexBuildProjects. */
function OpexProjectSelectAffordableModeFirst(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  if (realSelection && MODE_PRIO_STATE == MODE_PRIO_UNSEEN && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    OpexModePrioObserve(alternatives, capitalBudget, false);
    if (OpexPriorityWaiting()) alternatives = OpexModePrioWithoutAir(alternatives);
  }
  return OpexProjectSelectAffordablePreModeFirst(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
}

function OpexLoadSettingsModeFirst()
{
  OpexLoadSettingsBeforeModeFirst();
  ::OpexModePrioObserve = OpexPriorityObserve.bindenv(this);
  // Start ne publie OPEX_START_YEAR qu'apres la reconciliation.
  if (MODE_PRIO_STATE == MODE_PRIO_PENDING && OpexModePrioEnabledModeFirst()
      && this._startYear == AIDate.GetYear(AIDate.GetCurrentDate())) this._priorityRequest();
}

/* La publication appelle sa selection apres admission. Une portee locale
 * intercepte cet appel sans changer la liaison globale, y compris si un
 * autre module enveloppe deja la publication. Le lot vide sort sans appel. */
function OpexPriorityReselect(projects, capital, abandoned = null, lines = null, stock = null)
{
  this.selected = true;
  OpexPriorityDecide(this.owner, this.admitted);
  return ::OpexReselectProjects(projects, capital, abandoned, lines, stock);
}

function OpexAsyncPublishRailBandModeFirst(owner, s, generated, unit, candidates, stats)
{
  if (!OpexPriorityWaiting() || owner._asyncGenerationJob != s || owner._projects == null
      || !("candidateGroups" in owner._projects)) {
    OpexAsyncPublishRailBandBeforeModeFirst(owner, s, generated, unit, candidates, stats);
    return;
  }
  // Le bit 2 differe la publication si la generation par tranches a deja livre un projet rail.
  // La premiere bande doit concourir tout de suite, sans modifier le masque global.
  local scope = { RAIL_BAND_GATE_MASK = RAIL_BAND_GATE_MASK & ~2, owner = owner, admitted = generated.projects, selected = false,
                  OpexReselectProjects = OpexPriorityReselect };
  local publish = OpexAsyncPublishRailBandBeforeModeFirst.bindenv(scope);
  publish(owner, s, generated, unit, candidates, stats);
  if (!scope.selected) {
    OpexPriorityDecide(owner, generated.projects);
    owner._projects = OpexReselectProjects(owner._projects, OpexAvailableCapital(),
        owner._abandonedPairs, owner._lines);
  }
}

/* Lot termine sans aucune bande : aucun rail ne viendra concourir. Meme repli
 * que la passe d'origine, avant la selection finale du lot. */
function OpexAsyncRegenPublishModeFirst(owner, s)
{
  if (OpexPriorityWaiting()) OpexModePrioPoolPassEnd();
  OpexAsyncRegenPublishBeforeModeFirst(owner, s);
}

function OpexPriorityDecide(owner, admitted)
{
  local offers = clone admitted;
  foreach (key, group in owner._projects.candidateGroups) {
    foreach (p in group) if (p.mode == "air") offers.append(p);
  }
  local lines = owner._lines;
  local abandoned = owner._abandonedPairs;
  local valid = LARGE_MAP_SITE_CACHE ? OpexFilterAirAltsLargeMap(offers, abandoned, lines)
      : OpexFilterAirAlternativesStillValid(offers, abandoned, lines);
  local capital = OpexAvailableCapital();
  // Autoriser uniquement le dernier bloc de la regle, sans regenerer le vivier.
  ::MODE_PRIO_POOL_PASS = true;
  OpexPriorityOriginalObserve(valid, capital, true);
  ::MODE_PRIO_POOL_PASS = false;
}

function OpexSaveModeFirst()
{
  local data = this._saveBeforeModeFirst();
  if (!SAVE_FULL_STATE) {
    data.modePrioState <- MODE_PRIO_STATE;
    data.modePrioRa <- MODE_PRIO_RA;
  }
  return data;
}

// A zero budget yields after the first atom, even if it straddles two ticks.
function OpexStepCandidateSlicesModeFirst(owner)
{
  if (!OpexHasPendingCandidateSlices()) return false;
  return OpexContinueCandidateSlices(owner, CANDIDATE_SLICE_TASK, 0, AIController.GetTick() + 1);
}

// The annual barrier keeps a non-air batch alive but stops its iterator.
// Only the background queue can acknowledge the new portfolio here.
function OpexAsyncRepublishHoldsBuildModeFirst(owner)
{
  if (owner != null && owner._portfolioInvalidated == "annual_air") return false;
  if (!OpexAsyncRepublishHoldsBuildPreModeFirst(owner)) return false;
  // Before the first plane, the rail iterator itself waits for the air scan.
  // A sleeping scan can only wake through the queue, even in January.
  return owner._airBuilt || MODE_PRIO_STATE == MODE_PRIO_RAIL
      || OpexModePrioHoldsAir() || !OpexAsyncAirCatalogPending(owner);
}

if (MODE_PRIO_SLICES) {
  OpexAsyncRepublishHoldsBuildPreModeFirst <- OpexAsyncRepublishHoldsBuild;
  ::OpexAsyncRepublishHoldsBuild = OpexAsyncRepublishHoldsBuildModeFirst;
}
// The control uses the same queue and handoff guards without choosing a mode.
if (MODE_PRIO_SLICES == 1) {
  if (PRIORITY_SHORT_CANDIDATES) {
    ::OpexStepCandidateSlices = OpexStepCandidateSlicesModeFirst;
    ::OpexEnumerateCandidatePairs = OpexEnumerateCandidatePairsModeFirst;
  }
  OpexProjectSelectAffordablePreModeFirst <- OpexProjectSelectAffordable;
  ::OpexProjectSelectAffordable = OpexProjectSelectAffordableModeFirst;
  OpexPriorityOriginalObserve <- OpexModePrioObserve;
  OpexLoadSettingsBeforeModeFirst <- OpexLoadSettings;
  OpexAsyncRegenStartBeforeModeFirst <- OpexAsyncRegenStart;
  OpexAI._priorityRequest <- OpexPriorityRequest;
  OpexAI._saveBeforeModeFirst <- OpexAI.Save;
  OpexAI.Save <- OpexSaveModeFirst;
  ::OpexModePrioEnabled = OpexModePrioEnabledModeFirst;
  ::OpexModePrioAwaitsRailPool = OpexModePrioAwaitsRailPoolModeFirst;
  ::OpexLoadSettings = OpexLoadSettingsModeFirst;
  ::OpexAsyncRegenStart = OpexAsyncRegenStartModeFirst;
  OpexAsyncRegenPublishBeforeModeFirst <- OpexAsyncRegenPublish;
  ::OpexAsyncRegenPublish = OpexAsyncRegenPublishModeFirst;
  OpexAsyncPublishRailBandBeforeModeFirst <- OpexAsyncPublishRailBand;
  ::OpexAsyncPublishRailBand = OpexAsyncPublishRailBandModeFirst;
}

// Conserver les enveloppes de journal et le partage des ticks du catalogue.
if (MODE_PRIO_SLICES && "OpexCatalogSlice" in this) {
  ::OpexCatalogSlice = OpexCatalogSliceModeFirst;
} else if (MODE_PRIO_SLICES || (PRIORITY_MIN_OPS == 0 && !("OpexCatalogSlice" in this))) {
  ::OpexAsyncRegenStepBeforeBanded = OpexPriorityStep;
  local step = OpexPriorityLogged;
  // Un compteur du journal (loop_counters, sinon project_pass_probe) enveloppe deja le pas : remplacer sous lui.
  if ("OpexAsyncRegenStepBeforeCounted" in this) ::OpexAsyncRegenStepBeforeCounted = step;
  else if ("OpexAsyncRegenStepBeforePassLog" in this) ::OpexAsyncRegenStepBeforePassLog = step;
  else ::OpexAsyncRegenStep = step;
}

// A build can start another search before the next catalogue step.
// Keep only the identity of the first search seen on this handoff.
function OpexPriorityHandDone(owner)
{
  local job = owner._asyncGenerationJob;
  if (!("handSearch" in job)) {
    if (owner._railSearch == null) return true;
    job.handSearch <- owner._railSearch.weakref();
    return false;
  }
  if (owner._railSearch != null && job.handSearch == owner._railSearch) return false;
  delete job.handSearch;
  return true;
}

// The air scan stays open after exhaustion to watch for changes. A final batch
// may still need publication. Only release the rail step, never the air layer.
function OpexPriorityScanAsleep(owner)
{
  if (MODE_PRIO_SLICES != 2 || owner._airBuilt) return false;
  local task = owner._taskQueue[0];
  local s = ("airRebuildState" in task) ? task.airRebuildState : null;
  return typeof s == "table" && ("cursor" in s) && ("scanFix" in s.cursor)
      && s.cursor.scanFix.asleep != null && OpexAirPhaseCurrent(s) == "air_cat_scan";
}
