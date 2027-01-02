// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// additional_game_rules, bit 64. Installed before air_full_rest, so this sees
// the empty mode list left by its filter for a rejected slot race.
OpexAI._deferredAirSlots <- null;

function OpexEnqueueEntityRefreshSlotRetry(modes, entityKind = null, entityId = -1, buildAfter = false, reason = "event")
{
  local queued = this._enqueueEntityRefreshBeforeSlotRetry(modes, entityKind, entityId, buildAfter, reason);
  if (!queued && reason == "air_slot_race" && ("_enqueueEntityRefreshBeforeAirRest" in this)) {
    if (this._deferredAirSlots == null) this._deferredAirSlots = {};
    this._deferredAirSlots.rawset(entityId, true);
  }
  return queued;
}

function OpexWatchAirSlotTransitionsRetry()
{
  if (this._deferredAirSlots != null && !OpexAirRest()) {
    // Let the usual watch check the current top towns, ownership, slots
    // and funded projects again. Like its cache, the retry is transient.
    local watched = this._watchedAirportSlots;
    foreach (id, _ in this._deferredAirSlots) {
      if (id in watched && watched[id] == 1 && AITown.IsValidTown(id)
          && AITown.GetAllowedNoise(id) == 1) delete watched[id];
    }
    this._deferredAirSlots = null;
  }
  return this._watchAirSlotTransitionsBeforeRetry();
}

OpexAI._enqueueEntityRefreshBeforeSlotRetry <- OpexAI._enqueueEntityRefresh;
OpexAI._enqueueEntityRefresh <- OpexEnqueueEntityRefreshSlotRetry;
OpexAI._watchAirSlotTransitionsBeforeRetry <- OpexAI._watchAirSlotTransitions;
OpexAI._watchAirSlotTransitions <- OpexWatchAirSlotTransitionsRetry;
