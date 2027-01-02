// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Registration shared by FEEDERS-VILLES and the historical PAX-AIR-FIRST path.
 * Loaded by task_road.nut. The caller supplies the constructed or reused
 * source stop, joined hub stop, route and depot, then publishes the vehicle. */
PAX_AIR_FEEDER_LAST_MONTH <- -1;

/* Publish immediately after successful construction. Save/Load's ordinary
 * _lines array then owns this route and its exact transfer orders. Never
 * refleet using the generic road builder (which would discard OF_TRANSFER). */
function OpexAirportFeederRegisterBuilt(owner, plan, r, year, createdSource = false)
{
  local v = r.vehicle;
  local hasTicket = ("pendingLineId" in plan) && plan.pendingLineId >= 0;
  local id = hasTicket ? plan.pendingLineId : owner._nextLineId;
  local city = ("cityFeeder" in plan) && plan.cityFeeder;
  local cargo = city ? plan.cargo : owner._catalog.paxCargo;
  local activeLine = { stationA = plan.sourceStop, stationB = plan.hubStop,
      originA = AITown.GetLocation(plan.townId), originB = plan.airportTile,
      cargo = cargo, mode = "road", kind = city ? "city_feeder" : "pax",
      purpose = city ? "city_feeder" : "airport_feeder", sourceTownId = plan.townId,
      parentAirLineId = r.parentLine, lineId = id,
      depot = plan.depot, vehicle = v, vehicles = [v],
      trains = 1, trains0 = 1, vehCount = 1, predTrains = 1,
      nStopsA = 1, nStopsB = 1,
      capacity = AIVehicle.GetCapacity(v, cargo),
      buildDate = AIDate.GetCurrentDate(), year = year,
      distance = AIMap.DistanceManhattan(plan.sourceStop, plan.hubStop),
      actualCapital = r.actualCost, predicted = 0,
      predRevenue = 0, predRunning = 0, predAmort = 0,
      predCarried = 0, predOneWayDays = 0,
      deadStreak = 0, scrapping = false, scrapVehicles = [],
      lastLiveVehicles = 1, expandBlocked = true,
      createdSourceStop = createdSource,
      createdDepot = ("newDepot" in plan) && plan.newDepot,
      newRoadEdges = ("newRoadEdges" in plan) ? plan.newRoadEdges : [],
      newDepotStubBuilt = ("newDepotStubBuilt" in plan)
          && plan.newDepotStubBuilt,
      depotFront = ("depotFront" in plan) ? plan.depotFront : -1 };
  if (city) {
    // Publish the type with the line. Save can interrupt before the caller marks it.
    if ("centre" in plan && plan.centre) activeLine.centre <- true;
    activeLine.cityDemand <- plan.production;
    activeLine.cityParentMode <- plan.parentMode;
    activeLine.cityParentProfitBefore <- OpexCityFeederParentProfit(owner._lines, r.parentLine);
    activeLine.cityParentResidualBefore <- plan.residual;
    activeLine.cityParentLoadBefore <- plan.parentStats.load;
    activeLine.cityParentCapacityBefore <- plan.parentStats.cap;
    activeLine.cityTransferObserved <- false;
    activeLine.cityCycleDays <- 0;
  }
  if (hasTicket) {
    /* Atomic in-memory promotion: never leave a recovery record referring
     * to a bus that is now owned by a successful active line. */
    local replaced = false;
    for (local i = 0; i < owner._lines.len(); i++) {
      local line = owner._lines[i];
      if (line != null && ("purpose" in line)
          && line.purpose == "airport_feeder_recovery"
          && ("lineId" in line) && line.lineId == id) {
        // Save may interrupt before the new line is registered below.
        OpexSaveProjectionDrop(owner, line);
        owner._lines[i] = activeLine;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY",
          "mode=road action=missing_commit_ticket line=" + id);
      /* Preserve a live vehicle's ownership if a corruption removed the
       * pre-commit record, but surface the broken transaction in the logs. */
      owner._lines.append(activeLine);
    }
  } else {
    owner._nextLineId++;
    owner._lines.append(activeLine);
  }
  OpexSaveProjectionDrop(owner, activeLine);
  owner._bumpLayerRevision("lines", false);
  if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER", "mode=road action=built line="
      + id + " town=" + plan.townId + " hub=" + r.hubStation
      + " parent_air=" + r.parentLine + " vehicle=" + v);
  if (city && DECISION_LOG) OpexDecide("CITY_FEEDER", "action=built line=" + id
      + " cargo=" + AICargo.GetCargoLabel(cargo) + " parent=" + r.parentLine
      + " parent_mode=" + plan.parentMode + " monthly=" + plan.monthly
      + " residual_before=" + plan.residual + " source=" + plan.sourceStop
      + " parent_load_before=" + plan.parentStats.load
      + " parent_cap_before=" + plan.parentStats.cap
      + " hub=" + plan.hubStop + " hub_dt="
      + (AIRoad.IsDriveThroughRoadStationTile(plan.hubStop) ? 1 : 0));
  return true;
}
