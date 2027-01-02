// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// feeder_round_robin bit 4. A stopped fleet is not a closed route.
function OpexFeederAirBus(bus)
{
  return bus != null && ("parentAirLineId" in bus) && ("purpose" in bus)
      && (bus.purpose == "airport_feeder" || (bus.purpose == "city_feeder"
          && (!("cityParentMode" in bus) || bus.cityParentMode == "air")));
}

// Keep duplicate numbers after an interrupted registration.
function OpexFeederAirIndex(lines, leaving = null)
{
  local index = {};
  for (local i = 0; i < lines.len(); i++) {
    local route = lines[i];
    if (route == null || route == leaving || !("mode" in route) || route.mode != "air"
        || !("lineId" in route) || (("scrapping" in route) && route.scrapping)) continue;
    if (route.lineId in index) index[route.lineId].append(route);
    else index.rawset(route.lineId, [route]);
  }
  return index;
}

function OpexFeederAirLive(fleet, current)
{
  if (fleet == null) return false;
  for (local i = 0; i < fleet.len(); i++) {
    local v = fleet[i];
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR
        // The crash event removes the wreck and publishes its replacement credit.
        && (current || AIVehicle.GetState(v) != AIVehicle.VS_CRASHED)) return true;
  }
  return false;
}

// A replacement can precede its inventory event or the next purchase.
function OpexFeederAirService(route, hub, current = false)
{
  if (("vehicles" in route && OpexFeederAirLive(route.vehicles, current))
      || ("mailPlanes" in route && OpexFeederAirLive(route.mailPlanes, current))
      || "airDelivery" in route || "mailDelivery" in route
      || ("airCrash" in route && (route.airCrash.missing > 0 || "loss" in route.airCrash))
      || ("airMailReplace" in route && route.airMailReplace > 0)) return true;
  foreach (v, unused in AIVehicleList_Station(hub, AIVehicle.VT_AIR)) {
    if (AIVehicle.GetState(v) != AIVehicle.VS_CRASHED && OpexIdentityMatches(route, v)) return true;
  }
  return false;
}

function OpexFeederOrphanCheck(owner, bus, index = null, leaving = null)
{
  if (!OpexFeederAirBus(bus)) return false;
  if (bus.scrapping) return true;
  if (index == null) index = OpexFeederAirIndex(owner._lines, leaving);
  local id = bus.parentAirLineId;
  local hub = AIStation.GetStationID(bus.stationB);
  if (id in index) {
    local routes = index[id];
    for (local i = 0; i < routes.len(); i++) {
      local route = routes[i];
      if (::OpexAirportAwaitingRepair(route)) return false;
      if (AIStation.IsValidStation(hub)
          && (AIStation.GetStationID(route.stationA) == hub || AIStation.GetStationID(route.stationB) == hub)
          && OpexFeederAirService(route, hub, true)) return false;
    }
  }

  // Reuse the admission rule for this cargo and this kind of feeder.
  if (AIStation.IsValidStation(hub)) {
    for (local i = 0; i < owner._lines.len(); i++) {
      local route = owner._lines[i];
      if (route == null || route == leaving || !("mode" in route) || route.mode != "air"
          || !("lineId" in route) || (("scrapping" in route) && route.scrapping)) continue;
      local anchor = route.stationA;
      if (AIStation.GetStationID(anchor) != hub) {
        anchor = route.stationB;
        if (AIStation.GetStationID(anchor) != hub) continue;
      }
      if (!OpexFeederAirService(route, hub)) continue;
      if (bus.purpose == "airport_feeder") {
        if (OpexAirportFeederParent([route], hub, bus.cargo) < 0) continue;
      } else if (OpexCityFeederParentScan([route], route.lineId, hub, bus.cargo) == null) continue;
      OpexDropFleetProjection(owner, bus);
      bus.originB <- anchor;
      bus.parentAirLineId = route.lineId;
      return false;
    }
  }

  local grouped = leaving != null && ("turnoverScrap" in leaving);
  OpexDropFleetProjection(owner, bus);
  // Share the grouped sale's timeout protection, even after a change of settings.
  bus.turnoverFeeder <- true;
  // Protect the first depot order as well as retries from recycled IDs.
  for (local j = bus.vehicles.len() - 1; j >= 0; j--) {
    local v = bus.vehicles[j];
    if (!AIVehicle.IsValidVehicle(v) || owner._identityForeign(bus, v)) {
      bus.vehicles.remove(j);
      if (("vehicle" in bus) && bus.vehicle == v) bus.vehicle = -1;
    }
  }
  // Save may interrupt the first depot order even without save_review_fix.
  if (!("_opcodeTriggerScrapBeforeReviewed" in owner)) bus.scrapVehicles = clone bus.vehicles;
  owner._scrapBeforeOrphans(bus, grouped ? "air_cap_turnover" : "city_feeder_parent_missing");
  return bus.scrapping;
}

function OpexFeederOrphanSweep(owner, leaving = null)
{
  local index = null;
  for (local i = 0; i < owner._lines.len(); i++) {
    local bus = owner._lines[i];
    if (!OpexFeederAirBus(bus) || bus.scrapping
        || (leaving != null && bus.parentAirLineId != leaving.lineId)) continue;
    if (index == null) index = OpexFeederAirIndex(owner._lines, leaving);
    OpexFeederOrphanCheck(owner, bus, index, leaving);
  }
}

function OpexFeederOrphanScrap(line, criterion)
{
  if (("scrapping" in line) && line.scrapping) return;
  if (criterion == "city_feeder_parent_missing" && OpexFeederAirBus(line)) {
    OpexFeederOrphanCheck(this, line);
    return;
  }
  this._scrapBeforeOrphans(line, criterion);
  if (line.scrapping && ("mode" in line) && line.mode == "air" && ("lineId" in line)
      && !(AIR_CAP_TURNOVER && "turnoverScrap" in line)) OpexFeederOrphanSweep(this, line);
}

function OpexFeederOrphanRemoval(i)
{
  local line = this._lines[i];
  if (("mode" in line) && line.mode == "air" && ("lineId" in line))
    OpexFeederOrphanSweep(this, line);
  this._removalBeforeOrphans(i);
}

function OpexFeederOrphanResend(owner, bus)
{
  for (local j = 0; j < bus.scrapVehicles.len(); j++) {
    local v = bus.scrapVehicles[j];
    if ("_identityForeign" in owner && owner._identityForeign(bus, v)) continue;
    if (OpexReviewFleetVehicle(owner._lines, bus, v))
      OpexLineHealthSendToDepot(v, bus, "scrap_resend");
  }
}

// Without turnover, do not forget a bus after a refused depot order.
function OpexFeederOrphanKeep(year)
{
  for (local i = 0; i < this._lines.len(); i++) {
    local bus = this._lines[i];
    if (!("turnoverFeeder" in bus) || !bus.scrapping || !("scrapStartYear" in bus)
        || year - bus.scrapStartYear < SCRAP_TIMEOUT_YEARS) continue;
    OpexDropFleetProjection(this, bus);
    bus.scrapStartYear = year;
    OpexFeederOrphanResend(this, bus);
  }
  this._keepBeforeOrphans(year);
}

function OpexFeederOrphanRestore()
{
  this._restoreBeforeOrphans();
  if (!(SAVE_REVIEW_FIX & 4)) {
    for (local i = 0; i < this._lines.len(); i++) {
      local bus = this._lines[i];
      if (("turnoverFeeder" in bus) && bus.scrapping) OpexFeederOrphanResend(this, bus);
    }
  }
  OpexFeederOrphanSweep(this);
}

// Share the index only within the fleet walk, including resumed deliveries.
OPEX_FEEDER_AIR_INDEX <- null;
function OpexFeederOrphanPass(owner, year)
{
  local result = false;
  try { result = OpexFeederPassBeforeOrphans(owner, year); }
  catch (err) {
    OPEX_FEEDER_AIR_INDEX = null;
    throw err;
  }
  OPEX_FEEDER_AIR_INDEX = null;
  return result;
}

function OpexFeederOrphanFleet(owner, line, year)
{
  if (OpexFeederAirBus(line)) {
    if (OPEX_FEEDER_AIR_INDEX == null && OPEX_CITY_FEEDER_CENTRE.spending)
      OPEX_FEEDER_AIR_INDEX = OpexFeederAirIndex(owner._lines);
    if (OpexFeederOrphanCheck(owner, line, OPEX_FEEDER_AIR_INDEX)) return false;
  }
  return OpexFeederFleetBeforeOrphans(owner, line, year);
}

::OpexFeederPassBeforeOrphans <- OpexCityFeederCentrePass;
::OpexCityFeederCentrePass = OpexFeederOrphanPass;
::OpexFeederFleetBeforeOrphans <- OpexCityFeederCentreFleet;
::OpexCityFeederCentreFleet = OpexFeederOrphanFleet;
OpexAI._scrapBeforeOrphans <- OpexAI._triggerScrapLine;
OpexAI._triggerScrapLine <- OpexFeederOrphanScrap;
OpexAI._removalBeforeOrphans <- OpexAI._prepareSaveRemoval;
OpexAI._prepareSaveRemoval <- OpexFeederOrphanRemoval;
OpexAI._restoreBeforeOrphans <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexFeederOrphanRestore;
if (AIR_CAP_TURNOVER) {
  ::OpexTurnoverSellFeeders = OpexFeederOrphanSweep;
} else {
  OpexAI._keepBeforeOrphans <- OpexAI._opcodeScrapLines;
  OpexAI._opcodeScrapLines <- OpexFeederOrphanKeep;
}
