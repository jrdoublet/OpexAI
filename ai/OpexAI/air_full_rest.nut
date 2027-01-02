// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* air_full_rest (0 a 3, defaut 0). Au plafond d'avions du jeu (vehicle.max_aircraft), la passe de
 * construction ecarte tout projet d'avion (mode_vehicle_limit). Le balayage aerien tourne pourtant
 * toute l'annee, les renforts sont chiffres a chaque tour et apres chaque chantier, et ces projets
 * tiennent des places dans la liste financee.
 * Bit 1 : faute de place, le balayage dort dans l'etat du bit 4 d'air_scan_fix (passe ouverte, coupee
 * en janvier ou par un nouvel avion), aucun renfort n'est chiffre, la liste financee ne prend ni avion
 * ni renfort et aucune recherche aerienne ciblee ne part.
 * Bit 2, avec le bit 1 : la passe endormie ne retient plus le catalogue des autres modes. */
AIR_REST_DATE <- -1;
AIR_REST <- false;
AIR_REST_ASLEEP <- false; // la passe ouverte dort faute de place

// Une lecture par jour : l'effectif ne change que par nos achats, nos ventes et les accidents.
function OpexAirRest()
{
  local today = AIDate.GetCurrentDate();
  if (today == AIR_REST_DATE) return AIR_REST;
  AIR_REST_DATE = today;
  local rest = !OpexModeVehicleRoom("air", 1);
  if (DECISION_LOG && rest != AIR_REST) OpexDecide("AIR_FULL_REST", "rest=" + (rest ? 1 : 0));
  AIR_REST = rest;
  return rest;
}

/* Sans portefeuille ou apres un chargement, la passe doit finir : elle construit le premier ou rend la
 * main au catalogue. Au reveil, le bit 4 d'air_scan_fix voit une signature etrangere et reprend. */
function OpexAirContinueRebuildRested(owner, task, year)
{
  local s = ("airRebuildState" in task) ? task.airRebuildState : null;
  if (s != null && typeof s == "table" && year > owner._startYear && owner._projects != null
      && !owner._regenerateAfterLoad && OpexAirPhaseCurrent(s) == "air_cat_scan"
      && !OpexScanOutdated(owner, s, year) && OpexAirRest()) {
    if (!("scanFix" in s.cursor)) OpexScanBegin(owner, task, s, year);
    local scan = s.cursor.scanFix;
    scan.asleep = "full";
    scan.tick = AIController.GetTick();
    AIR_REST_ASLEEP = true;
    return false;
  }
  AIR_REST_ASLEEP = false;
  local done = OpexAirContinueRebuildBeforeRest(owner, task, year);
  return done;
}

// La liste est propre a l'appelant, qui en tire ses comptes apres le choix : la filtrer sur place.
function OpexProjectSelectAffordableAirRest(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  if (realSelection && OpexAirRest()) {
    for (local i = alternatives.len() - 1; i >= 0; i--) {
      local project = alternatives[i];
      if (project != null && ("mode" in project) && (project.mode == "air" || project.mode == "fleet"))
        alternatives.remove(i);
    }
  }
  local funded = OpexProjectSelectAffordableBeforeAirRest(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
  return funded;
}

function OpexModePrioHoldsAirRested()
{
  if (OpexModePrioHoldsAirBeforeRest()) return true;
  return AIR_REST_ASLEEP;
}

// Une ville dont la derniere place d'aeroport est menacee, un site neuf : inutile sans avion a poser.
function OpexEnqueueEntityRefreshAirRest(modes, entityKind = null, entityId = -1, buildAfter = false, reason = "event")
{
  if (modes != null && OpexAirRest()) {
    local kept = [];
    foreach (mode in modes) if (mode != "air") kept.append(mode);
    modes = kept;
  }
  local queued = this._enqueueEntityRefreshBeforeAirRest(modes, entityKind, entityId, buildAfter, reason);
  return queued;
}

/* Tous les appelants demandent un plan, la tache air_fleet comprise : le portefeuille achete. L'echange
 * d'un avion postal contre un avion de voyageurs attend, lui aussi, qu'une place se libere. */
function OpexResizeAirFleetsAirRest(year, plan = null)
{
  if (plan != null && OpexAirRest()) return true;
  local done = this._resizeAirFleetsBeforeAirRest(year, plan);
  return done;
}

function OpexAirRestInstall(mask)
{
  if ("OpexAirContinueRebuildBeforeRest" in this) return;
  ::OpexAirContinueRebuildBeforeRest <- OpexAirContinueRebuild;
  ::OpexAirContinueRebuild = OpexAirContinueRebuildRested;
  ::OpexProjectSelectAffordableBeforeAirRest <- OpexProjectSelectAffordable;
  ::OpexProjectSelectAffordable = OpexProjectSelectAffordableAirRest;
  OpexAI._enqueueEntityRefreshBeforeAirRest <- OpexAI._enqueueEntityRefresh;
  OpexAI._enqueueEntityRefresh <- OpexEnqueueEntityRefreshAirRest;
  OpexAI._resizeAirFleetsBeforeAirRest <- OpexAI._resizeAirFleets;
  OpexAI._resizeAirFleets <- OpexResizeAirFleetsAirRest;
  if (mask & 2) {
    ::OpexModePrioHoldsAirBeforeRest <- OpexModePrioHoldsAir;
    ::OpexModePrioHoldsAir = OpexModePrioHoldsAirRested;
  }
}
