// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Always loaded. A vehicle number is not an immutable identity.
// Use station IDs (not platforms) and keep the order of the saved fleet.
function OpexIdentityMatches(line, v)
{
  return OpexLineVehicleType(line) == AIVehicle.GetVehicleType(v)
      && "stationA" in line && "stationB" in line
      && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationA))
      && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationB));
}

function OpexIdentityForget(old)
{
  if (old in OPEX_AIR_THROUGHPUT_VEH_STATE) delete OPEX_AIR_THROUGHPUT_VEH_STATE[old];
  if (old in OPEX_CITY_FEEDER_SERVICE) delete OPEX_CITY_FEEDER_SERVICE[old];
  if ("OPEX_AIR_TOWN_SHUTTLE" in this && old in OPEX_AIR_TOWN_SHUTTLE.seen)
    delete OPEX_AIR_TOWN_SHUTTLE.seen[old];
}

// The same route bought the reused number: its list holds it twice, the
// earlier entry still standing for the replaced vehicle.
function OpexIdentitySplit(owner, line, fields, old, fresh)
{
  for (local k = 0; k < fields.len(); k++) {
    local f = fields[k];
    if (!(f in line) || typeof line[f] != "array") continue;
    local ids = line[f];
    local last = -1, has = false;
    for (local j = 0; j < ids.len(); j++) {
      if (ids[j] == old) last = j;
      else if (ids[j] == fresh) has = true;
    }
    local size = ids.len();
    for (local j = last - 1; j >= 0; j--) if (ids[j] == old) {
      if (has) ids.remove(j);
      else { ids[j] = fresh; has = true; }
      last = -1;
    }
    if (last >= 0) continue;
    OpexDropFleetProjection(owner, line);
    if (f == "vehicles" && ids.len() != size && "vehCount" in line) line.vehCount = ids.len();
  }
}

function OpexOnVehicleAutoreplacedIdentified(event)
{
  local e = AIEventVehicleAutoReplaced.Convert(event);
  if (e == null) return;
  local old = e.GetOldVehicleID();
  local fresh = e.GetNewVehicleID();
  local reused = AIVehicle.IsValidVehicle(old);
  if (DECISION_LOG) OpexDecide(reused ? "VEHICLE_ID_REUSED" : "VEHICLE_ID_REPLACED",
      "old=" + old + " new=" + fresh);
  if (!reused) return this._identityBaseEvent(event);
  if (old == fresh) return;
  ::OpexIdentityForget(old);
  local streaks = this._unprofitableStreaks;
  if (streaks != null && old in streaks) delete streaks[old];
  local retire = this._vehiclesToRetire;
  local ticket = retire != null && old in retire ? retire[old] : null;
  local retiring = typeof ticket == "table" ? ("lineId" in ticket ? ticket.lineId : -1) : ticket;
  local fields = ["vehicles", "mailPlanes", "scrapVehicles"];
  local live = AIVehicle.IsValidVehicle(fresh);
  local keepTicket = false;
  local moveTicket = false;
  local lines = this._lines;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    local action = "airMailAction" in line ? line.airMailAction : null;
    local primary = "vehicle" in line && line.vehicle == old;
    local acting = action != null && "vehicle" in action && action.vehicle == old;
    local found = primary || acting;
    for (local k = 0; !found && k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local ids = line[f];
      for (local j = 0; j < ids.len(); j++) if (ids[j] == old) { found = true; break; }
    }
    local sale = retiring != null && "lineId" in line && line.lineId == retiring;
    if (!found && !sale) continue;
    if (OpexIdentityMatches(line, old)) {
      if (sale) keepTicket = true;
      if (found && live && OpexIdentityMatches(line, fresh)) OpexIdentitySplit(this, line, fields, old, fresh);
      continue;
    }
    if (!live || !OpexIdentityMatches(line, fresh)) continue;
    if (sale) moveTicket = true;
    if (!found) continue;
    OpexDropFleetProjection(this, line);
    if (primary) line.vehicle = fresh;
    if (acting) action.vehicle = fresh;
    for (local k = 0; k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local ids = line[f];
      local seen = false;
      for (local j = 0; j < ids.len(); j++) if (ids[j] == fresh) seen = true;
      for (local j = ids.len() - 1; j >= 0; j--) if (ids[j] == old) {
        if (seen) ids.remove(j);
        else { ids[j] = fresh; seen = true; }
      }
    }
  }
  if (ticket != null && !keepTicket) {
    delete retire[old];
    if (moveTicket && !(fresh in retire)) retire.rawset(fresh, ticket);
  }
}

function OpexIdentityKey(kind, a, b)
{
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b) || a == b) return null;
  return kind + "/" + min(a,b) + "/" + max(a,b);
}

// Only adopt an unclaimed vehicle when two distinct stations identify one route.
function OpexIdentityRoute(v)
{
  local a = null, b = null;
  local n = AIOrder.GetOrderCount(v);
  for (local i = 0; i < n; i++) {
    if (!AIOrder.IsGotoStationOrder(v, i)) continue;
    local sid = AIStation.GetStationID(AIOrder.GetOrderDestination(v, i));
    if (!AIStation.IsValidStation(sid)) continue;
    if (a == null) a = sid;
    else if (sid != a) {
      if (b != null && b != sid) return null;
      b = sid;
    }
  }
  return b == null ? null : OpexIdentityKey(AIVehicle.GetVehicleType(v), a, b);
}

function OpexIdentityRepair(owner, lines)
{
  local routes = {}, claimed = {};
  local fields = ["vehicles", "mailPlanes", "scrapVehicles"];
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (typeof line != "table" || !("stationA" in line) || !("stationB" in line)) continue;
    local key = OpexIdentityKey(OpexLineVehicleType(line), AIStation.GetStationID(line.stationA),
        AIStation.GetStationID(line.stationB));
    if (key == null) continue;
    routes.rawset(key, key in routes ? null : line);
    local scrap = "scrapping" in line && line.scrapping;
    for (local k = 0; k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local kept = [];
      for (local j = 0; j < line[f].len(); j++) {
        local v = line[f][j];
        if (!AIVehicle.IsValidVehicle(v)) { kept.append(v); continue; }
        if (v in claimed || AIVehicle.GetVehicleType(v) != OpexLineVehicleType(line)) continue;
        if (!OpexIdentityMatches(line, v) && OpexIdentityRoute(v) != null) continue;
        claimed.rawset(v, line);
        kept.append(v);
      }
      if (kept.len() != line[f].len()) line[f] = kept;
    }
    if ("vehicle" in line && line.vehicle >= 0) {
      local v = line.vehicle;
      if (!(v in claimed) && AIVehicle.IsValidVehicle(v) && OpexIdentityMatches(line,v)) claimed.rawset(v,line);
      if (!(v in claimed) || claimed[v] != line)
        line.vehicle = !scrap && "vehicles" in line && typeof line.vehicles == "array"
            && line.vehicles.len() > 0 ? line.vehicles[0] : -1;
    }
    if ("airMailAction" in line && line.airMailAction != null && "vehicle" in line.airMailAction) {
      local v = line.airMailAction.vehicle;
      if (v >= 0 && (!(v in claimed) || claimed[v] != line)) OpexAirMailActionClear(line);
    }
  }
  local retire = owner._vehiclesToRetire;
  local fleet = AIVehicleList();
  for (local v = fleet.Begin(); !fleet.IsEnd(); v = fleet.Next()) {
    if (!AIVehicle.IsPrimaryVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    if (v in claimed) {
      // A stale disposal may otherwise sell the active aircraft on another route.
      if (retire != null && v in retire && OpexIdentityMatches(claimed[v],v)) {
        local ticket = retire[v];
        local id = typeof ticket == "table" ? ("lineId" in ticket ? ticket.lineId : -1) : ticket;
        if ("lineId" in claimed[v] && claimed[v].lineId != id) delete retire[v];
      }
      continue;
    }
    local key = OpexIdentityRoute(v);
    if (key == null || !(key in routes) || routes[key] == null) continue;
    local line = routes[key];
    if (retire != null && v in retire) {
      local ticket = retire[v];
      local id = typeof ticket == "table" ? ("lineId" in ticket ? ticket.lineId : -1) : ticket;
      if (id < 0 || !("lineId" in line) || line.lineId == id) continue;
      delete retire[v];
    }
    local field = "vehicles";
    if ("scrapping" in line && line.scrapping) field = "scrapVehicles";
    else if ("cargo" in line && AIVehicle.GetCapacity(v, line.cargo) <= 0) {
      if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR || !("mailPlanes" in line)) continue;
      field = "mailPlanes";
    }
    // Road fleets are queried by station, not stored as a list.
    if (field == "vehicles" && OpexLineVehicleType(line) == AIVehicle.VT_ROAD && !("vehicles" in line)) {
      if ("vehicle" in line && !AIVehicle.IsValidVehicle(line.vehicle)) line.vehicle = v;
      continue;
    }
    if (!(field in line) || line[field] == null) line.rawset(field, []);
    line[field].append(v);
    if (owner._unprofitableStreaks != null && v in owner._unprofitableStreaks)
      delete owner._unprofitableStreaks[v];
    if (field == "vehicles") {
      if (!("vehicle" in line) || !AIVehicle.IsValidVehicle(line.vehicle)) line.rawset("vehicle",v);
      if ("vehCount" in line) line.vehCount = line.vehicles.len();
    }
    if (DECISION_LOG) OpexDecide("VEHICLE_ID_REPAIRED", "vehicle=" + v + " line=" + line.lineId);
  }
}

function OpexReconcileAfterLoadIdentified()
{
  if (typeof this._pendingLines == "array") OpexIdentityRepair(this, this._pendingLines);
  return this._reconcileAfterLoadBeforeIdentified();
}

function OpexOnVehicleCrashedIdentified(event)
{
  local e = AIEventVehicleCrashed.Convert(event);
  if (e != null && AIVehicle.IsValidVehicle(e.GetVehicleID())
      && AIVehicle.GetState(e.GetVehicleID()) != AIVehicle.VS_CRASHED) return;
  return this._onVehicleCrashedBeforeIdentified(event);
}

// A missing order is normal during withdrawal. Reject positive evidence
// of another service, not an already dismantled route.
function OpexIdentityForeign(line, v)
{
  if (OpexLineVehicleType(line) != AIVehicle.GetVehicleType(v)) return true;
  return !OpexIdentityMatches(line,v) && OpexIdentityRoute(v) != null;
}

function OpexOnVehicleLostIdentified(event)
{
  local e = AIEventVehicleLost.Convert(event);
  if (e != null && AIVehicle.IsValidVehicle(e.GetVehicleID())) {
    local v = e.GetVehicleID();
    local line = OpexFindPersistedLineForVeh(this._lines, v);
    if (line != null && OpexIdentityForeign(line,v)) return;
  }
  return this._onVehicleLostBeforeIdentified(event);
}

OpexAI._identityForeign <- OpexIdentityForeign;
OpexAI._onVehicleLostBeforeIdentified <- OpexAI._onVehicleLost;
OpexAI._onVehicleLost <- OpexOnVehicleLostIdentified;
OpexAI._identityBaseEvent <- OpexAI._onVehicleAutoreplaced;
OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedIdentified;
OpexAI._reconcileAfterLoadBeforeIdentified <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadIdentified;
OpexAI._onVehicleCrashedBeforeIdentified <- OpexAI._onVehicleCrashed;
OpexAI._onVehicleCrashed <- OpexOnVehicleCrashedIdentified;
