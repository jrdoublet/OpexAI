// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Resume the town scan at its next stop when the current slice ends.
function OpexSliceCargo(owner, line, anchor, hub, town, cargo, year, memo)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  local catalog = owner._catalog, lines = owner._lines;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local engine = (cargo >= 0 && (cargo in catalog.roadEngineByCargo))
      ? catalog.roadEngineByCargo[cargo] : null;
  /* route.HasCargo (route.nut:4055): the parent line carries this cargo here,
   * by the ordinary proof of a live parent (a running vehicle of the line
   * with room for the cargo and plain orders at the hub), on this line alone. */
  local reason = (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id))
      ? "engine"
      : OpexCityFeederParent([line], line.lineId, hub, cargo) == null ? "parent" : null;
  if (reason != null) {
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo, " hub=" + hub, mark);
    return "refused";
  }
  local center = AITown.GetLocation(town);
  local w = OpexCityFeederCentreWindow(center);
  local stops = OpexCityFeederCentreStops(lines, town, cargo, w);
  local todo = [];
  local served = 0;
  for (local i = 0; i < stops.len() && i < CENTRE_FEEDER_PAIR; i++) {
    if (hub in stops[i].hubs) served++;
    else todo.append({ tile = stops[i].tile, front = null, existing = true });
  }
  if (served >= CENTRE_FEEDER_PAIR) return "done";
  local newStop = stops.len() < CENTRE_FEEDER_PAIR;
  /* Transient gates before any search. The quote is the dearest form of one
   * stop, so no search is started for a stop that cash would refuse. */
  reason = !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1) ? "slots"
      : !OpexCityFeederCentreSpend(owner, engine.id, OpexCityFeederCentreQuote(catalog, cargo,
          engine.id, newStop, true, true)) ? st.broke : null;
  if (reason != null) {
    st.broke = reason;
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo, " hub=" + hub, mark);
    return "defer";
  }
  st.worked = true;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  if (newStop) {
    if (OPEX_AIRPORT_SHUTTLE_ACCESS && line.mode == "air"
        && !OpexAirportShuttleReady(owner, line, hub, town, cargo, engine.id, memo)) return "refused";
    /* The centre before the hub: its search is the cheap one of the two. */
    local sites = OpexCityFeederCentrePair(center, w, cargo, catalog.roadType,
        stops.len() > 0 ? stops[0].tile : -1, OpexCityFeederCentreUsed(lines, town));
    if (sites != null && sites.len() > 0) {
      foreach (site in sites) todo.append({ tile = site.tile, front = site.front,
          existing = false });
    } else if (stops.len() == 0) {
      /* Both stops or none (road.nut:1360-1363). */
      if (DECISION_LOG) OpexCityFeederCentreNote("skip", sites == null ? "no_site" : "no_pair",
          town, cargo, " hub=" + hub, mark);
      return "refused";
    } else reason = "no_pair";
  }
  local hubs = [];
  if (todo.len() > 0) {
    hubs = OpexCityFeederCentreHubs(memo, anchor, hub, cargo, catalog.roadType);
    if (hubs.len() == 0) {
      if (DECISION_LOG) OpexCityFeederCentreNote("skip", "no_hub", town, cargo, " hub=" + hub,
          mark);
      return "refused";
    }
  }
  local built = 0;
  foreach (n, item in todo) {
    if (n > 0) {
      /* The first build may have created the hub stop or spent the cash. */
      hubs = OpexCityFeederCentreHubs(memo, anchor, hub, cargo, catalog.roadType);
      if (hubs.len() == 0) { reason = "no_hub"; break; }
      local gate = !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1) ? "slots"
          : !OpexCityFeederCentreSpend(owner, engine.id, OpexCityFeederCentreQuote(catalog,
              cargo, engine.id, !item.existing, hubs[0].newHub, true)) ? st.broke : null;
      if (gate != null) {
        st.broke = gate;
        if (DECISION_LOG) OpexCityFeederCentreNote("skip", gate, town, cargo,
            " hub=" + hub + " built=" + built, mark);
        return "defer";
      }
    }
    local front = item.existing ? OpexAirportFeederRoadFront(item.tile) : item.front;
    if (front == null) { reason = "no_front"; continue; }
    local route = OpexCityFeederCentreRoute(owner, town, item.tile, front, hubs);
    if (route.hub == null) {
      if (!OPEX_AIRPORT_ROAD_ACCESS || item.existing || line.mode != "air"
          || !OpexAirportRoadAccess(owner, line, town, item, hubs, route)) {
        reason = route.reason;
        continue;
      }
      front = item.front;
    }
    /* An existing stop keeps to existing depots: no depot is built for it. */
    if (item.existing && route.newDepot) { reason = "no_depot"; continue; }
    local plan = { cityFeeder = true, centre = true, cargo = cargo, parentId = line.lineId,
        parentMode = line.mode, townId = town, airportTile = anchor,
        sourceStop = item.tile, sourceFront = front, hubStop = route.hub.tile,
        hubFront = route.hub.front, newHub = route.hub.newHub,
        production = 0, monthly = 0, residual = 0, depot = route.depot,
        roadEdges = route.edges, driveThrough = !item.existing };
    if (route.newDepot) {
      plan.depotFront <- route.depotFront;
      plan.newDepot <- true;
      if ("link" in route) {
        plan.newRoad <- true;
        plan.routeTrace <- route.link.routeTrace;
        plan.roadCost <- route.link.roadCost;
      }
    }
    plan.cityOwner <- owner;
    local ok = item.existing
        ? OpexCityFeederCentreLink(owner, year, plan, engine.id, OpexCityFeederCentreQuote(
            catalog, cargo, engine.id, false, route.hub.newHub, false))
        : OpexAirportFeederTryNewSource(owner, year, plan);
    if (!ok) { reason = "build"; continue; }
    built++;
    OpexCityFeederCentreOpened(owner, plan, item.existing, hub, year, mark);
    // The committed line is the site cursor. Leave the cargo undated
    // until the pair is complete. Recompute stops, parent and cash on entry.
    memo.opened <- true;
    if (served + built < CENTRE_FEEDER_PAIR) return "partial";
    break;
  }
  if (served + built >= CENTRE_FEEDER_PAIR) return "done";
  if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason == null ? "partial" : reason,
      town, cargo, " hub=" + hub + " served=" + (served + built), mark);
  return "refused";
}

function OpexCityFeederCentreHubSliced(owner, line, endB, year, now)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  local catalog = owner._catalog;
  local keys = [OpexCityFeederCentreStateKey(true, endB),
      OpexCityFeederCentreStateKey(false, endB)];
  local due = [OpexCityFeederCentreDue(line, keys[0], now),
      OpexCityFeederCentreDue(line, keys[1], now)];
  if (!due[0] && !due[1]) return "idle";
  local anchor = endB ? line.stationB : line.stationA;
  local hub = AIMap.IsValidTile(anchor) ? AIStation.GetStationID(anchor) : -1;
  local town = AIStation.IsValidStation(hub) ? AIStation.GetNearestTown(hub) : -1;
  /* station.place instanceof TownCargo (route.nut:4055): the end is a town
   * station of ours, an airport or a rail platform. */
  local reason = !AITown.IsValidTown(town) ? "hub"
      : (line.mode == "air" ? !AIAirport.IsAirportTile(anchor)
          : !OpexAirportRailFeederPlatform(anchor, hub,
              AITileList_StationType(hub, AIStation.STATION_TRAIN).Count())) ? "hub"
      : !OpexLevelAllows("drive_through_road_stops") ? "level"
      : !OpexCityFeederCentreTownOk(town) ? "town" : null;
  st.worked = false;
  local memo = { sites = null };
  foreach (i, cargo in [catalog.paxCargo, catalog.mailCargo]) {
    if (!due[i]) continue;
    local status = "refused";
    if (reason == null) status = OpexSliceCargo(owner, line, anchor, hub, town,
        cargo, year, memo);
    else if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo,
        " hub=" + hub + " line=" + line.lineId, OpexOpsMeasureBegin());
    if (status == "defer") return "defer";
    if (status == "partial") {
      st.backlog++;
      return "worked";
    }
    OpexCityFeederCentreRecord(owner, line, keys[i], status == "done" ? now : -now);
    if (("opened" in memo) && i == 0 && due[1]) {
      st.backlog++;
      return "worked";
    }
  }
  return st.worked ? "worked" : "idle";
}

OpexCityFeederCentreHub = OpexCityFeederCentreHubSliced;
