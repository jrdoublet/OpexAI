// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Update vehicle references in place after an automatic replacement.

// Only called after a match. Keep the original first occurrence of newVehicle
// wherever it is, including after the first old ID. Old == new removes all.
function OpexEventsReplaceKnown(ids, first, oldVehicle, newVehicle)
{
  local hasNew = false;
  for (local j = 0; j < ids.len(); j++) {
    if (ids[j] == newVehicle) { hasNew = true; break; }
  }
  local count = 0;
  local i = first;
  while (i < ids.len()) {
    if (ids[i] != oldVehicle) { i++; continue; }
    count++;
    if (hasNew) ids.remove(i);
    else { ids[i] = newVehicle; hasNew = true; i++; }
  }
  return count;
}

function OpexOnVehicleAutoreplacedInPlace(event)
{

  /* Integrite d'inventaire, pas une decision experimentale : le renouvellement
   * automatique est actif par defaut et les VehicleID peuvent etre reutilises.
   * Toujours remapper les references, les sondes ne controlent que le log. */
  {
    local replaceEvt = AIEventVehicleAutoReplaced.Convert(event);
    if (replaceEvt != null) {
      local oldVehicle = replaceEvt.GetOldVehicleID();
      local newVehicle = replaceEvt.GetNewVehicleID();
      local remapLineVehicles = 0;
      local remapLineVehicle = 0;
      local remapScrapVehicles = 0;
      local tracked = false;
      local mode = "unknown";
      foreach (line in this._lines) {
        if ("vehicles" in line) {
          if ("citySellPending" in line && line.citySellPending == oldVehicle) {
            line.citySellPending = newVehicle;
            local owner = this;
            OpexDropFleetProjection("_queueOwner" in owner ? owner._queueOwner : owner, line);
          }
          foreach (i, vehicle in line.vehicles) {
            if (vehicle != oldVehicle) continue;
            tracked = true;
            if (mode == "unknown" && "mode" in line) mode = line.mode;
            remapLineVehicles += OpexEventsReplaceKnown(line.vehicles, i, oldVehicle, newVehicle);
            break;
          }
        }
        if (("vehicle" in line) && line.vehicle == oldVehicle) {
          tracked = true;
          if (mode == "unknown" && "mode" in line) mode = line.mode;
          remapLineVehicle++;
          line.vehicle = newVehicle;
        }
        if (("mailPlanes" in line) && line.mailPlanes != null) {
          for (local i = 0; i < line.mailPlanes.len(); i++) {
            if (line.mailPlanes[i] != oldVehicle) continue;
            tracked = true;
            line.mailPlanes[i] = newVehicle;
          }
          if (("airMailAction" in line) && line.airMailAction.vehicle == oldVehicle)
            line.airMailAction.vehicle = newVehicle;
        }
        if ("scrapVehicles" in line) {
          foreach (i, vehicle in line.scrapVehicles) {
            if (vehicle != oldVehicle) continue;
            tracked = true;
            if (mode == "unknown" && "mode" in line) mode = line.mode;
            remapScrapVehicles += OpexEventsReplaceKnown(line.scrapVehicles, i, oldVehicle, newVehicle);
            break;
          }
        }
      }
      if (this._vehiclesToRetire != null && (oldVehicle in this._vehiclesToRetire)) {
        local lineId = this._vehiclesToRetire[oldVehicle];
        delete this._vehiclesToRetire[oldVehicle];
        this._vehiclesToRetire.rawset(newVehicle, lineId);
      }
      if (this._unprofitableStreaks != null && (oldVehicle in this._unprofitableStreaks)) {
        local oldStreak = this._unprofitableStreaks[oldVehicle];
        delete this._unprofitableStreaks[oldVehicle];
        if (!(newVehicle in this._unprofitableStreaks) || this._unprofitableStreaks[newVehicle] < oldStreak) {
          this._unprofitableStreaks.rawset(newVehicle, oldStreak);
        }
      }
      if (PROBE_AUTOREPLACE_ENABLED && AUTOREPLACE_EVENT_LEDGER != null) {
        local entry = AUTOREPLACE_EVENT_LEDGER;
        entry.events++;
        entry.remap_line_vehicles += remapLineVehicles;
        entry.remap_line_vehicle += remapLineVehicle;
        entry.remap_scrap_vehicles += remapScrapVehicles;
        if (!tracked) entry.untracked++;
        /* La ventilation doit venir du VEHICULE, pas de la ligne trouvee : la mesure 16 ans du
         * 2026-09-11 a rendu 33 evenements tous "untracked", donc tous "unknown" -- un mode
         * deduit d'une ligne introuvable n'apprend rien, et c'est precisement le cas qu'il faut
         * diagnostiquer. Le nouvel ID est valide au moment de l'evenement, contrairement a
         * l'ancien. Lecture faite UNIQUEMENT sous sonde : aucun cout en configuration normale. */
        local vType = AIVehicle.IsValidVehicle(newVehicle)
            ? AIVehicle.GetVehicleType(newVehicle) : AIVehicle.VT_INVALID;
        if (vType == AIVehicle.VT_RAIL) entry.rail++;
        else if (vType == AIVehicle.VT_ROAD) entry.road++;
        else if (vType == AIVehicle.VT_AIR) entry.air++;
        else if (vType == AIVehicle.VT_WATER) entry.water++;
        else entry.unknown++;
        if (mode == "rail") entry.line_rail++;
        else if (mode == "road") entry.line_road++;
        else if (mode == "air") entry.line_air++;
        else if (mode == "water") entry.line_water++;
      }
    }
  }
  return;
}
OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedInPlace;
