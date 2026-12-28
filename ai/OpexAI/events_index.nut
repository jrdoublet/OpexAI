// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// One drain of the event queue. Never keep a line across a task or a reload.
OPEX_EVENT_QUEUE <- null;

// Match every field read by the ordinary remapper, including IDs which no
// longer designate a live vehicle. Null means multiple lines: replay in order.
function OpexEventOwners(lines)
{
  local hits = {};
  foreach (line in lines) {
    if ("vehicles" in line) foreach (v in line.vehicles)
      if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
    if ("vehicle" in line) {
      local v = line.vehicle;
      if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
    }
    if ("mailPlanes" in line && line.mailPlanes != null) {
      foreach (v in line.mailPlanes)
        if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
      if ("airMailAction" in line) {
        local v = line.airMailAction.vehicle;
        if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
      }
    }
    if ("scrapVehicles" in line) foreach (v in line.scrapVehicles)
      if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
  }
  return hits;
}

function OpexQueueRemap(event)
{
  local q = OPEX_EVENT_QUEUE;
  if (q == null) return this._queueRemapBase(event);
  local e = AIEventVehicleAutoReplaced.Convert(event);
  local old = e.GetOldVehicleID();
  local fresh = e.GetNewVehicleID();
  if (q.hits == null) q.hits = OpexEventOwners(this._lines);
  local hits = q.hits;
  q.ordinary = true;
  // A later chained replacement must visit all occurrences of the new ID.
  // Leave the old entry in place: a stale extra line is harmless.
  local affected = old in hits ? hits[old] : null;
  hits[fresh] <- null;
  if (old in hits && affected == null) return this._queueRemapBase(event);
  // Never substitute the live _lines, even transiently: Save may interrupt.
  local view = { _lines = affected == null ? [] : [affected],
      _vehiclesToRetire = this._vehiclesToRetire,
      _unprofitableStreaks = this._unprofitableStreaks,
      remap = this._queueRemapBase };
  return view.remap(event);
}

function OpexQueueReplaced(event)
{
  local q = OPEX_EVENT_QUEUE;
  if (q == null) return this._queueReplacedBase(event);
  q.ordinary = false;
  this._queueReplacedBase(event);
  // Identity repair bypasses _identityBaseEvent on reused IDs.
  if (!q.ordinary) q.hits = null;
}

function OpexQueueCrashed(event)
{
  if (OPEX_EVENT_QUEUE != null) OPEX_EVENT_QUEUE.hits = null;
  return this._queueCrashedBase(event);
}

function OpexQueueDrain()
{
  ::OPEX_EVENT_QUEUE = { hits = null, ordinary = false };
  this._queueDrainBase();
  ::OPEX_EVENT_QUEUE = null;
}

OpexAI._queueDrainBase <- OpexAI._processEvents;
OpexAI._processEvents <- OpexQueueDrain;
OpexAI._queueReplacedBase <- OpexAI._onVehicleAutoreplaced;
OpexAI._onVehicleAutoreplaced <- OpexQueueReplaced;
OpexAI._queueCrashedBase <- OpexAI._onVehicleCrashed;
OpexAI._onVehicleCrashed <- OpexQueueCrashed;
OpexAI._queueRemapBase <- OpexAI._identityBaseEvent;
OpexAI._identityBaseEvent <- OpexQueueRemap;
