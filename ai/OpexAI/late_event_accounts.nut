// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// One drain of the event queue. Never keep a line across a task or a reload.
// Cache field names across the batch and avoid indexing the same primary twice.

// Match every field read by the ordinary remapper, including IDs which no
// longer designate a live vehicle. Null means multiple lines: replay in order.
function OpexAccountsEventOwners(lines)
{
  local hits = {};
  local fleet = "vehicles", primary = "vehicle", mail = "mailPlanes", scrap = "scrapVehicles";
  foreach (line in lines) {
    local last = null;
    if (fleet in line) foreach (v in line.vehicles) {
      last = v;
      if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
    }
    if (primary in line) {
      local v = line.vehicle;
      if (v != last && v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
    }
    if (mail in line && line.mailPlanes != null) {
      foreach (v in line.mailPlanes)
        if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
      if ("airMailAction" in line) {
        local v = line.airMailAction.vehicle;
        if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
      }
    }
    if (scrap in line) foreach (v in line.scrapVehicles)
      if (v != null) hits[v] <- v in hits && hits[v] != line ? null : line;
  }
  return hits;
}

::OpexEventOwners = OpexAccountsEventOwners;
