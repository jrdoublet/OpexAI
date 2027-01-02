// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// airport_town_access, bit 1. One FIFO of stations, including pre-setting saves.
OPEX_JOINED_QUEUE <- null;

function OpexJoinedEnqueue(q, sid, due)
{
  if (sid in q.byId) return q.byId[sid];
  local entry = { sid = sid, due = due };
  q.items.append(entry);
  q.byId.rawset(sid, entry);
  return entry;
}

function OpexJoinedQueue()
{
  if (OPEX_JOINED_QUEUE != null) return OPEX_JOINED_QUEUE;
  local q = { items = [], cursor = 0, byId = {} };
  local airports = AIStationList(AIStation.STATION_AIRPORT);
  for (local sid = airports.Begin(); !airports.IsEnd(); sid = airports.Next())
    OpexJoinedEnqueue(q, sid, 0);
  OPEX_JOINED_QUEUE = q;
  return q;
}

function OpexJoinedAllowed()
{
  return OpexLevelAllows("air_joined_road_stops")
      && AIGameSettings.GetValue("station.distant_join_stations") != 0
      && AIGameSettings.GetValue("station.station_spread") >= 4;
}

// The aircraft are running. Keep at least the stop unit cost while planting.
// Check the actual quote (including road works) in the selector.
function OpexJoinedReserve()
{
  local reserve = AIRoad.GetBuildCost(AIRoad.GetCurrentRoadType(), AIRoad.BT_BUS_STOP);
  return reserve >= 0 && OpexAvailableCapital() >= reserve ? reserve : null;
}

function OpexJoinedAttempt(entry, tile, airport, town, cargo, reserve)
{
  local summary = { count = 0, monthlyPax = 0 };
  if (reserve == null) return summary;
  // Save may interrupt the first command. Do not retry the same search this year.
  entry.due = AIDate.GetCurrentDate() + CENTRE_FEEDER_RETRY_DAYS;
  local probe = AIGameSettings.GetValue("construction.road_stop_on_town_road") == 0
      && OpexRailPassengerSiteRefuses(town.id);
  if (!probe && !OpexAirportTownRestore(town.id, "joints", reserve)) return summary;
  local pick = OpexAirJoinedAllSelect(tile, airport, town, cargo, entry.sid, true, probe ? "probe" : true);
  if ("restore" in pick) {
    if (!OpexAirportTownRestore(town.id, "joints", reserve)) return summary;
    pick = OpexAirJoinedAllSelect(tile, airport, town, cargo, entry.sid, true, true);
  }
  summary.count = pick.tiles.len();
  summary.monthlyPax = pick.marginalTotal;
  if (summary.count || !("retry" in pick)) entry.due = -1;
  return summary;
}

// Shared by the regular route, the first-load route and airport upgrades.
function OpexBuildJoinedAccess(tile, sid, airport, town, cargo, pending = null)
{
  if (!OpexJoinedAllowed() || cargo < 0 || !AIStation.IsValidStation(sid)
      || town == null || !AITown.IsValidTown(town.id)) return { count = 0, monthlyPax = 0 };
  local entry = OpexJoinedEnqueue(OpexJoinedQueue(), sid, 0);
  // Save can interrupt the first end before the builder calls us for the other.
  if (pending != null) OpexJoinedEnqueue(OPEX_JOINED_QUEUE, pending, 0).due = 0;
  entry.due = 0;
  return OpexJoinedAttempt(entry, tile, airport, town, cargo, OpexJoinedReserve());
}

function OpexJoinedVisit(entry, cargo)
{
  local sid = entry.sid;
  if (entry.due < 0 || !AIStation.IsValidStation(sid)
      || !AIStation.HasStationType(sid, AIStation.STATION_AIRPORT)
      || AIStation.HasStationType(sid, AIStation.STATION_BUS_STOP)) return false;
  local reserve = OpexJoinedReserve();
  if (reserve == null) return true;
  if (AIVehicleList_Station(sid, AIVehicle.VT_AIR).IsEmpty()) return false;
  local town = AIStation.GetNearestTown(sid);
  if (!AITown.IsValidTown(town)) return false;
  local tiles = AITileList_StationType(sid, AIStation.STATION_AIRPORT);
  if (tiles.IsEmpty()) return false;
  tiles.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
  local tile = tiles.Begin();
  if (!AICompany.IsMine(AITile.GetOwner(tile))) return false;
  local type = AIAirport.GetAirportType(tile);
  local airport = { type = type, width = AIAirport.GetAirportWidth(type),
      height = AIAirport.GetAirportHeight(type) };
  if (airport.width <= 0 || airport.height <= 0) return false;
  local result = OpexJoinedAttempt(entry, tile, airport,
      { id = town, tile = AITown.GetLocation(town) }, cargo, reserve);
  if (result.count) OpexAirResetStationCoverageTownCache();
  return entry.due >= 0;
}

function OpexJoinedNext(owner)
{
  if (OPEX_JOINED_QUEUE != null && !OPEX_JOINED_QUEUE.items.len()) return;
  if (owner._catalog == null || owner._catalog.paxCargo < 0 || !OpexJoinedAllowed()) return;
  local q = OpexJoinedQueue();
  if (!q.items.len()) return;
  if (q.cursor >= q.items.len()) q.cursor = 0;
  local entry = q.items[q.cursor];
  if (entry.due > AIDate.GetCurrentDate() || OpexJoinedVisit(entry, owner._catalog.paxCargo)) {
    q.cursor++;
    return;
  }
  q.items.remove(q.cursor);
  delete q.byId[entry.sid];
}

function OpexDispatchJoinedAccess(task, year)
{
  OpexJoinedNext(this);
  return this._fleetBeforeJoinedAccess(task, year);
}

function OpexSaveJoinedAccess()
{
  local data = this._saveBeforeJoinedAccess();
  local q = OPEX_JOINED_QUEUE;
  if (q != null) data.joinedAccess <- { items = q.items, cursor = q.cursor };
  return data;
}

function OpexLoadJoinedAccess(version, data)
{
  this._loadBeforeJoinedAccess(version, data);
  OPEX_JOINED_QUEUE = null;
  if (typeof data != "table" || !("joinedAccess" in data)) return;
  local saved = data.joinedAccess;
  if (typeof saved != "table" || !("items" in saved) || typeof saved.items != "array"
      || !("cursor" in saved) || typeof saved.cursor != "integer" || saved.cursor < 0) return;
  local q = { items = [], cursor = saved.cursor, byId = {} };
  foreach (item in saved.items) {
    if (typeof item != "table" || !("sid" in item) || typeof item.sid != "integer" || item.sid < 0
        || !("due" in item) || typeof item.due != "integer" || item.due < -1) return;
    OpexJoinedEnqueue(q, item.sid, item.due);
  }
  OPEX_JOINED_QUEUE = q;
}

::OpexAirBuildJoinedStops = OpexBuildJoinedAccess;
OpexAI._fleetBeforeJoinedAccess <- OpexAI._dispatchAirFleet;
OpexAI._dispatchAirFleet <- OpexDispatchJoinedAccess;
OpexAI._saveBeforeJoinedAccess <- OpexAI.Save;
OpexAI._loadBeforeJoinedAccess <- OpexAI.Load;
OpexAI.Save <- OpexSaveJoinedAccess;
OpexAI.Load <- OpexLoadJoinedAccess;
