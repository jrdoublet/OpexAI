// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// The drive-through stop itself is banned by the road builder. Start
// on either connected end of its axis, never cross the planned station.
function OpexAirportRoadPair(item, hubs, reach)
{
  local tile = item.tile;
  local best = null;
  foreach (front in [item.front, tile + (tile - item.front)]) {
    if (!AIMap.IsValidTile(front) || !AIRoad.AreRoadTilesConnected(tile, front)
        || !AIRoad.AreRoadTilesConnected(front, tile)
        || OpexCityFeederHubFrontBlocked({ tile = tile, front = front })) continue;
    foreach (h in hubs) {
      if (h.tile == tile || h.front == tile || h.tile == front || h.front == front) continue;
      local distance = AIMap.DistanceManhattan(front, h.front);
      if (distance > reach || (best != null && distance >= best.distance)
          || OpexCityFeederHubFrontBlocked(h)) continue;
      best = { tile = tile, front = front, hub = h, distance = distance };
    }
  }
  return best;
}

// Shared airports can appear on several lines. Rebuild once after load,
// then once per retry interval to discard obsolete geometry.
OPEX_AIRPORT_ROAD_INDEX <- null;
function OpexAirportRoadDates(owner, now)
{
  local index = OPEX_AIRPORT_ROAD_INDEX;
  if (index != null && index.owner == owner && now <= index.day + CENTRE_FEEDER_RETRY_DAYS)
    return index.dates;
  local dates = {};
  foreach (other in owner._lines) {
    if (other == null || !("airportRoadTried" in other)) continue;
    foreach (key, date in other.airportRoadTried)
      if (now <= date + CENTRE_FEEDER_RETRY_DAYS && (!(key in dates) || date > dates[key]))
        dates.rawset(key, date);
  }
  OPEX_AIRPORT_ROAD_INDEX = { owner = owner, day = now, dates = dates };
  return dates;
}

// One search for both cargos, also across slices and reloads. A refused
// trace is tied to the exact geometry, never to the town as a whole.
function OpexAirportRoadAccess(owner, line, town, item, hubs, route)
{
  local prefix = "no_path";
  if (route.reason.len() < prefix.len() || route.reason.slice(0, prefix.len()) != prefix
      || OpexRailPassengerSiteRefuses(town)) return false;
  // The stop-to-stop proof also expands the source and the last front.
  local reach = OPEX_AIRPORT_FEEDER_MAX_BFS - 2;
  local pair = OpexAirportRoadPair(item, hubs, reach);
  if (pair == null) return false;
  local h = pair.hub;
  local roadType = owner._catalog.roadType;
  local key = roadType + ":" + pair.tile + ":" + pair.front + ":" + h.tile + ":" + h.front;
  local now = AIDate.GetCurrentDate();
  local tried = ("airportRoadTried" in line) ? line.airportRoadTried : {};
  if (!OpexCityFeederCentreDue(tried, key, now)) return false;
  local dates = OpexAirportRoadDates(owner, now);
  if (!OpexCityFeederCentreDue(dates, key, now)) return false;
  dates.rawset(key, now);
  // Date the attempt before the first command: even a failed build or a
  // reload during construction must not trigger the same search.
  local keep = {};
  foreach (k, date in tried)
    if (now <= date + CENTRE_FEEDER_RETRY_DAYS) keep[k] <- date;
  keep[key] <- now;
  line.airportRoadTried <- keep;
  OpexSaveProjectionDrop(owner, line);
  local search = OpexCityFeederRaccordTrace(pair, reach, null, roadType);
  local link = resume search;
  while (search.getstatus() != "dead") link = resume search;
  // RaccordTrace proves both stops and the depot. LayRoad additionally
  // checks both fronts, before either station is built.
  if (link == null || !OpexCityFeederTraceBfsOk(pair.front, h.front, link.routeTrace,
          roadType, OPEX_AIRPORT_FEEDER_MAX_BFS)
      || !OpexCityFeederTraceBfsOk(h.front, pair.front, link.routeTrace,
          roadType, OPEX_AIRPORT_FEEDER_MAX_BFS)) return false;
  item.front = pair.front;
  route.link <- link;
  route.hub = h;
  route.edges = link.routeTrace.len();
  route.depot = link.depot;
  route.depotFront = link.depotFront;
  route.newDepot = true;
  return true;
}

OPEX_AIRPORT_ROAD_ACCESS = true;
