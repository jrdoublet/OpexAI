// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// estim_jeu 128. C77 classe deja la derniere place devant les offres ordinaires.
// La double prise proactive de niveau 3 conserve ses propres gardes dans air_planning.
function OpexJeuDepartEtat()
{
  local state = { servedTowns = {}, servedCount = 0 };
  local airports = AIStationList(AIStation.STATION_AIRPORT);
  for (local st = airports.Begin(); !airports.IsEnd(); st = airports.Next()) {
    local id = AIStation.GetNearestTown(st);
    if (id >= 0 && AITown.IsValidTown(id)) state.servedTowns.rawset(id, true);
  }
  state.servedCount = state.servedTowns.len();
  return state;
}

function OpexJeuDepartEfface(project, state)
{
  // Purger aussi un projet annote avant la reprise.
  if (project != null && ("earlySlotBonusPct" in project)) project.earlySlotBonusPct = 0;
}

function OpexJeuDepartScore(project, field)
{
  return project == null ? 0.0 : project[field];
}

function OpexJeuDepartVille(site)
{
  if (site == null || !("town" in site)) return -1;
  if (("anchor" in site) && AIMap.IsValidTile(site.anchor)) {
    local id = AITile.GetClosestTown(site.anchor);
    if (id >= 0) return id;
  }
  return site.town.id;
}

function OpexJeuDepartDefense(project, state)
{
  if (project == null || state == null) return;
  local rival = 0;
  local own = 0;
  local fresh = 0;
  local a = -1;
  local b = -1;
  if (("mode" in project) && project.mode == "air" && ("payload" in project)
      && project.payload != null && project.profitAnnual > 0) {
    local plan = project.payload;
    if ("siteA" in plan) a = OpexJeuDepartVille(plan.siteA);
    if ("siteB" in plan) b = OpexJeuDepartVille(plan.siteB);
    local previous = -1;
    foreach (side, id in [a, b]) {
      if (id < 0 || !AITown.IsValidTown(id)) continue;
      if (side == 0 ? (("reuseA" in plan) && plan.reuseA)
                    : (("reuseB" in plan) && plan.reuseB)) continue;
      if (id in state.servedTowns) {
        local second = side == 0 ? (("secondAirportSlotA" in plan) && plan.secondAirportSlotA)
                                 : (("secondAirportSlotB" in plan) && plan.secondAirportSlotB);
        if (!second) continue;
        if (id != previous && OpexAirTownSlotsRemaining(id, state) == 1) own++;
      } else if (id != previous) {
        // script/api/script_town.cpp:374-388. Sans bruit et hors conseil
        // permissif, une place libre et aucune gare a nous impliquent un rival.
        fresh++;
        if (OpexTownHasOneAirSlotLeft(id, state)) rival++;
      }
      previous = id;
    }
  }
  project.defensiveSlotClaims <- rival + own;
  project.defensiveCompetitorClaims <- rival;
  project.defensiveOwnClaims <- own;
  if (OPEX_AIR_REGIME_SHADOW_PROBE) project.defensiveNewTownClaims <- fresh;
  project.defensiveSlotTownA <- a;
  project.defensiveSlotTownB <- b;
}

// C83 surveille les villes physiques deja examinees par C77 apres les filtres
// de financement et de rentabilite. Le cumul annuel existe dans Save/Load.
// Le nombre de places est relu par _watchAirSlotTransitions a chaque passe.
function OpexJeuDepartVeille(towns)
{
  local watched = [];
  if (towns == null || OPEX_AIR_PRESSURE_ACCUM == null || !OpexAirSlotSignalEnabled()) return watched;
  local ids = [];
  foreach (id, remaining in OPEX_AIR_PRESSURE_ACCUM.towns) {
    if (AITown.IsValidTown(id)) ids.append(id);
  }
  ids.sort();
  foreach (id in ids) watched.append({ id = id });
  return watched;
}

// C83 efface les villes hors liste. Lui presenter seulement le sous-ensemble
// de l'annee puis reporter les observations, sans sonder les villes absentes.
function OpexJeuDepartTransitions()
{
  local last = this._watchedAirportSlots;
  if (OPEX_AIR_PRESSURE_ACCUM == null) return 0;
  if (last == null || !last.len()) return this._jeuDepartTransitionsBase();
  local current = {};
  foreach (id, remaining in OPEX_AIR_PRESSURE_ACCUM.towns)
    if (id in last) current.rawset(id, last[id]);
  this._jeuDepartLast = last;
  this._watchedAirportSlots = current;
  local count = 0;
  try {
    count = this._jeuDepartTransitionsBase();
  } catch (error) {
    this._watchedAirportSlots = last;
    this._jeuDepartLast = null;
    throw error;
  }
  foreach (id, state in current) last.rawset(id, state);
  this._watchedAirportSlots = last;
  this._jeuDepartLast = null;
  return count;
}

function OpexJeuDepartSave()
{
  local data = this._jeuDepartSaveBase();
  // Une suspension peut survenir pendant la veille.
  local last = this._jeuDepartLast;
  data.jeuDepartLast <- last == null ? clone this._watchedAirportSlots : clone last;
  if (last != null)
    foreach (id, state in this._watchedAirportSlots) data.jeuDepartLast.rawset(id, state);
  return data;
}

function OpexJeuDepartLoad(version, data)
{
  this._jeuDepartLoadBase(version, data);
  this._watchedAirportSlots = {};
  if (typeof data != "table" || !("jeuDepartLast" in data) || typeof data.jeuDepartLast != "table") return;
  foreach (id, state in data.jeuDepartLast)
    if (typeof id == "integer" && id >= 0 && typeof state == "integer"
        && ((state >= 0 && state <= 2) || (state >= 10 && state <= 12)))
      this._watchedAirportSlots.rawset(id, state);
}

OpexAI._jeuDepartLast <- null;
OpexAI._jeuDepartTransitionsBase <- OpexAI._watchAirSlotTransitions;
OpexAI._watchAirSlotTransitions <- OpexJeuDepartTransitions;
OpexAI._jeuDepartSaveBase <- OpexAI.Save;
OpexAI.Save <- OpexJeuDepartSave;
OpexAI._jeuDepartLoadBase <- OpexAI.Load;
OpexAI.Load <- OpexJeuDepartLoad;
OpexEarlySlotSelectionState = OpexJeuDepartEtat;
OpexProjectRefreshEarlySlot = OpexJeuDepartEfface;
OpexProjectRefreshDefensiveSlot = OpexJeuDepartDefense;
OpexProjectSelectionScore = OpexJeuDepartScore;
OpexAirWatchTownSlots = OpexJeuDepartVeille;
