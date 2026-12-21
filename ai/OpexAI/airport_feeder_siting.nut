// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Shared feeder siting: create a source stop, its road connection and any
 * required hub stop or depot. Cleanup tracks newly created resources;
 * existing shared infrastructure is retained. Save/Load recovery tickets
 * keep a failed vehicle identifiable for cleanup. */
function OpexAirportFeederRecordRecovery(owner, plan, result, year, createdSource)
{
  /* The recovery record MUST survive deletion of the source bay and Save/Load.
   * Anchor both station fields to the still-owned AIR hub; the source tile is
   * a separate optional resource, NEVER the persistence identity. */
  local sourceStillExists = AIMap.IsValidTile(plan.sourceStop)
      && AIRoad.IsRoadStationTile(plan.sourceStop)
      && AICompany.IsMine(AITile.GetOwner(plan.sourceStop))
      && AIStation.GetStationID(plan.sourceStop)
          != AIStation.GetStationID(plan.hubStop);
  local recoveryEngine = result.vehicle != null
      && AIVehicle.IsValidVehicle(result.vehicle)
      ? AIVehicle.GetEngineType(result.vehicle) : -1;
  local city = ("cityFeeder" in plan) && plan.cityFeeder;
  local anchor = city && !AIRoad.IsRoadStationTile(plan.hubStop)
      ? plan.airportTile : plan.hubStop;
  local cargo = city ? plan.cargo : owner._catalog.paxCargo;
  local ticket = { mode = "road", kind = "pax",
      purpose = "airport_feeder_recovery", scrapping = true,
      expandBlocked = true, sourceTownId = plan.townId,
      stationA = anchor,
      stationB = anchor,
      sourceStopTile = plan.sourceStop,
      sourceStationId = sourceStillExists
          ? AIStation.GetStationID(plan.sourceStop) : -1,
      recoveryEngine = recoveryEngine,
      /* All lines, including recovery records, are visited by the shared
       * freight origin index and Save/Load validators. Supply valid tiles
       * but NEVER report a completed passenger service for this record. */
      originA = AITown.GetLocation(plan.townId),
      originB = plan.airportTile,
      depot = plan.depot, cargo = cargo,
      vehicle = result.vehicle, vehicles = result.vehicle != null ? [result.vehicle] : [],
      trains = 0, trains0 = 0, vehCount = 0, predTrains = 0,
      predicted = 0, predRevenue = 0, predRunning = 0, predAmort = 0,
      createdSourceStop = createdSource,
      createdDepot = ("newDepot" in plan) && plan.newDepot,
      newRoadEdges = ("newRoadEdges" in plan) ? plan.newRoadEdges : [],
      newDepotStubBuilt = ("newDepotStubBuilt" in plan)
          && plan.newDepotStubBuilt,
      depotFront = ("depotFront" in plan) ? plan.depotFront : -1,
      buildDate = AIDate.GetCurrentDate(), year = year,
      lineId = owner._nextLineId };
  if (city && ("existingFeederId" in plan))
    ticket.cityExpansionLineId <- plan.existingFeederId;
  /* A recovery record may already exist: it is installed BEFORE the first
   * native mutation and refreshed as the transaction progresses. Never
   * publish duplicate records for one construction attempt. */
  if (("recoveryTicket" in plan) && plan.recoveryTicket != null) {
    local existing = plan.recoveryTicket;
    ticket.lineId = existing.lineId;
    foreach (key, value in ticket) existing[key] = value;
    OpexSaveProjectionDrop(owner, existing);
    return existing;
  }
  owner._lines.append(ticket);
  plan.pendingLineId <- ticket.lineId;
  plan.recoveryTicket <- ticket;
  owner._nextLineId++;
  OpexSaveProjectionDrop(owner, ticket);
  owner._c76BumpLayer("lines", false);
  if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY", "mode=road line="
      + (owner._nextLineId - 1) + " town=" + plan.townId
      + " vehicle=" + result.vehicle);
  return ticket;
}

function OpexAirportFeederRecover(owner)
{
  local pending = false;
  for (local i = owner._lines.len() - 1; i >= 0; i--) {
    local line = owner._lines[i];
    if (!("purpose" in line) || line.purpose != "airport_feeder_recovery") continue;
    local v = ("vehicle" in line) ? line.vehicle : null;
    if (v != null && AIVehicle.IsValidVehicle(v)) {
      /* Vehicle IDs are recycled in OpenTTD. A stale ticket must NEVER
       * sell another line's bus after Load or change of opt-in settings. */
      local ours = AIVehicleList();
      if (!ours.HasItem(v)
          || AIVehicle.GetVehicleType(v) != AIVehicle.VT_ROAD
          || !("recoveryEngine" in line) || line.recoveryEngine < 0
          || AIVehicle.GetEngineType(v) != line.recoveryEngine) {
        pending = true;
        if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY",
            "mode=road action=blocked reason=vehicle_identity line=" + line.lineId);
        continue;
      }
      local assignedElsewhere = false;
      foreach (other in owner._lines) {
        if (other == null || other == line) continue;
        if (("vehicle" in other) && other.vehicle == v) assignedElsewhere = true;
        if (("vehicles" in other) && other.vehicles != null)
          foreach (known in other.vehicles)
            if (known == v) assignedElsewhere = true;
      }
      if (assignedElsewhere) {
        /* An expansion may have published the vehicle just before a
         * Save/Load or suspend. The active city line owns it now. */
        if ("cityExpansionLineId" in line) {
          local committed = false;
          foreach (other in owner._lines) {
            if (other == null || !("purpose" in other)
                || other.purpose != "city_feeder"
                || other.lineId != line.cityExpansionLineId
                || !("vehicles" in other)) continue;
            foreach (known in other.vehicles) if (known == v) committed = true;
          }
          if (committed) {
            if ("_prepareSaveRemoval" in owner) owner._prepareSaveRemoval(i);
            owner._lines.remove(i);
            OpexSaveProjectionDrop(owner, line);
            owner._c76BumpLayer("lines", false);
            continue;
          }
        }
        pending = true;
        continue;
      }
      if (!AIVehicle.IsStoppedInDepot(v)) {
        AIVehicle.SendVehicleToDepot(v);
        pending = true;
        continue;
      }
      if (!AIVehicle.SellVehicle(v)) { pending = true; continue; }
    }
    if (("createdSourceStop" in line) && line.createdSourceStop) {
      /* A delayed station demolition is safe only if it is still our
       * original isolated source and no vehicle is visiting it. */
      local source = ("sourceStopTile" in line) ? line.sourceStopTile : -1;
      if (AIMap.IsValidTile(source) && AIRoad.IsRoadStationTile(source)) {
        local sid = AIStation.GetStationID(source);
        local expected = ("sourceStationId" in line) ? line.sourceStationId : -1;
        /* If Save happened between BuildRoadStation and journal update,
         * the identity was never certified. Retain the bay: guessing from
         * tile coordinates could destroy a station now owned by others. */
        if (expected < 0) {
          if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY",
              "mode=road action=source_retained reason=unknown_station_identity"
              + " line=" + line.lineId);
        } else if (!AICompany.IsMine(AITile.GetOwner(source))
            || sid != expected
            || sid == AIStation.GetStationID(line.stationB)
            || AIVehicleList_Station(sid).Count() != 0
            || !AIRoad.RemoveRoadStation(source)) {
          pending = true;
          continue;
        }
        OpexAir0310InvalidateSiteValidity();
      }
      line.createdSourceStop = false;
      OpexSaveProjectionDrop(owner, line);
    }
    /* A route/depot may have become shared since this transaction failed.
     * We cannot prove exclusivity from a historical list of new edges.
     * Retain those assets rather than demolish another service's access.
     * Immediate, synchronous failure still uses the precise rollback. */
    if ((("createdDepot" in line) && line.createdDepot)
        || (("newRoadEdges" in line) && line.newRoadEdges != null
            && line.newRoadEdges.len() > 0)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY",
          "mode=road action=infrastructure_retained line=" + line.lineId
          + " depot=" + ((("createdDepot" in line) && line.createdDepot) ? 1 : 0)
          + " edges=" + (("newRoadEdges" in line) && line.newRoadEdges != null
              ? line.newRoadEdges.len() : 0));
    }
    if ("_prepareSaveRemoval" in owner) owner._prepareSaveRemoval(i);
    owner._lines.remove(i);
    OpexSaveProjectionDrop(owner, line);
    owner._c76BumpLayer("lines", false);
  }
  return pending;
}

function OpexAirportFeederRoadFronts(tile, roadType)
{
  local fronts = [];
  local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
  local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (d in dirs) {
    local xx = x + d[0], yy = y + d[1];
    if (xx < 1 || yy < 1 || xx >= AIMap.GetMapSizeX() - 1
        || yy >= AIMap.GetMapSizeY() - 1) continue;
    local front = AIMap.GetTileIndex(xx, yy);
    if (AIRoad.IsRoadTile(front) && AIRoad.HasRoadType(front, roadType))
      fronts.append(front);
  }
  return fronts;
}

function OpexAirportFeederTryNewSource(owner, year, suppliedPlan = null)
{
  if (owner == null) return false;
  local city = suppliedPlan != null && ("cityFeeder" in suppliedPlan)
      && suppliedPlan.cityFeeder;
  if (!city || !OpexCityFeederEnabled()) return false;
  local plan = suppliedPlan;
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local cargo = city ? plan.cargo : owner._catalog.paxCargo;
  local vehType = city ? AIRoad.GetRoadVehicleTypeForCargo(cargo)
      : AIRoad.ROADVEHTYPE_BUS;
  local stationCost = AIRoad.GetBuildCost(owner._catalog.roadType,
      vehType == AIRoad.ROADVEHTYPE_BUS ? AIRoad.BT_BUS_STOP : AIRoad.BT_TRUCK_STOP);
  local engine = (cargo in owner._catalog.roadEngineByCargo)
      ? owner._catalog.roadEngineByCargo[cargo] : null;
  if (engine == null || !("id" in engine)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=engine result=missing town=" + plan.townId);
    return false;
  }
  local busPrice = AIEngine.GetPrice(engine.id);
  local newDepotCost = (("newDepot" in plan) && plan.newDepot)
      ? AIRoad.GetBuildCost(owner._catalog.roadType, AIRoad.BT_DEPOT) : 0;
  local newRoadCost = (("newRoad" in plan) && plan.newRoad)
      ? (city ? plan.roadCost : plan.routeTrace.len() * 2 * AIRoad.GetBuildCost(
          owner._catalog.roadType, AIRoad.BT_ROAD)) : 0;
  local stubCost = 2 * AIRoad.GetBuildCost(
      owner._catalog.roadType, AIRoad.BT_ROAD);
  /* A drive-through source sits on the road itself: no stub to build. */
  local through = city && ("driveThrough" in plan) && plan.driveThrough;
  local sourceStubCost = through ? 0 : stubCost;
  local hubCost = city && plan.newHub ? stationCost + stubCost : 0;
  local reserve = city ? OpexCityFeederCashReserve(engine.id)
      : OPEX_AIRPORT_FEEDER_MIN_RESERVE;
  local depotStubCost = city && ("newDepot" in plan) && plan.newDepot ? stubCost : 0;
  /* The feeder competes on the selection's own fundScore: a project that
   * does not pay for its bus (score <= 0) is not a project. */
  if (city && OpexCityFeederScore(owner, plan, engine.id, stationCost + busPrice
      + newDepotCost + newRoadCost + sourceStubCost + hubCost + depotStubCost) <= 0) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=score town=" + plan.townId
        + " profit=" + plan.marginalProfit);
    return false;
  }
  local priorityReserve = city ? OpexCityFeederPriorityCapital(owner, false, plan.fundScore) : 0;
  if (city) reserve += priorityReserve;
  if (city) cash = OpexAvailableCapital();
  if (city) {
    if (DECISION_LOG) OpexDecide("CITY_FEEDER_BUDGET", "cash=" + cash
        + " station=" + stationCost + " bus=" + busPrice + " depot=" + newDepotCost
        + " road=" + newRoadCost + " source_stub=" + sourceStubCost
        + " depot_stub=" + depotStubCost + " hub=" + hubCost + " reserve=" + reserve
        + " operating=" + (reserve - priorityReserve) + " priority=" + priorityReserve);
    if (("newRoad" in plan) && plan.newRoad)
      return OpexCityFeederTryRoadFirst(owner, year, plan, engine.id, vehType,
          stationCost, busPrice, newDepotCost, sourceStubCost, depotStubCost, hubCost);
  }
  if (stationCost <= 0 || busPrice <= 0 || newDepotCost < 0
      || newRoadCost < 0 || stubCost <= 0
      || busPrice > OPEX_AIRPORT_FEEDER_MAX_SPEND
      || cash < stationCost + busPrice + newDepotCost + newRoadCost
          + sourceStubCost + hubCost + depotStubCost
          + reserve) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=budget town="
        + plan.townId + " cash=" + cash + " need="
        + (stationCost + busPrice + newDepotCost + newRoadCost
            + sourceStubCost + hubCost + depotStubCost + reserve));
    return false;
  }
  AIRoad.SetCurrentRoadType(owner._catalog.roadType);
  if (city && !OpexCityFeederAdmission(owner._catalog, owner._lines, plan, -1, owner)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=admission_pre failed town=" + plan.townId);
    return false;
  }
  if (city && !OpexCityFeederCanSpend(owner, engine.id,
      stationCost + busPrice + newDepotCost + newRoadCost
      + sourceStubCost + hubCost + depotStubCost, false, plan.fundScore)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=canspend_pre failed town=" + plan.townId);
    return false;
  }
  /* PRE-COMMIT: this hub-anchored line is saved even if OpenTTD suspends or
   * reloads after any of the following native construction commands. */
  plan.newRoadEdges <- [];
  OpexAirportFeederRecordRecovery(owner, plan,
      { vehicle = null }, year, true);
  /* A newly joined hub bay is a shared extension of a live station. On
   * failure retain it rather than risk destroying another service's access. */
  if (city && plan.newHub) {
    if (!OpexCityFeederBuildHub(plan, vehType)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=hub failed town=" + plan.townId
          + " err=" + AIError.GetLastErrorString());
      return false;
    }
    OpexAirportFeederRecordRecovery(owner, plan,
        { vehicle = null }, year, true);
  }
  if (city) {
    if (!OpexCityFeederSourceSite(plan.sourceStop, plan.sourceFront, vehType,
            AIStation.STATION_NEW,
            AIStation.GetCoverageRadius(OpexCityFeederStationType(cargo)), through)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=post_hub_site failed town=" + plan.townId);
      return false;
    }
    if (!OpexCityFeederAdmission(owner._catalog, owner._lines, plan, -1, owner)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=post_hub_admission failed town=" + plan.townId);
      return false;
    }
    if (!OpexCityFeederCanSpend(owner, engine.id, stationCost + busPrice
            + newDepotCost + newRoadCost + sourceStubCost + depotStubCost, true, plan.fundScore)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=post_hub_canspend failed town=" + plan.townId);
      return false;
    }
  }
  /* A bay's declared front direction is not a physical connection. Install
   * the missing road bit while the source tile is STILL EMPTY; only then
   * place the stop and verify the real OpenTTD road-station connection. */
  local builtStub = through || AIRoad.BuildRoad(plan.sourceFront, plan.sourceStop);
  /* Record the NEW edge immediately after the native command succeeds:
   * even a failed connectivity postcondition may have changed road bits. */
  if (builtStub && !through) {
    /* Keep the SAME array referenced by the pre-commit recovery record. */
    plan.newRoadEdges.append(
        { from = plan.sourceFront, to = plan.sourceStop });
    OpexSaveProjectionDrop(owner, ("recoveryTicket" in plan) ? plan.recoveryTicket : null);
  }
  if (!builtStub || !AIRoad.AreRoadTilesConnected(
          plan.sourceFront, plan.sourceStop)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=source_stub failed town=" + plan.townId);
    if (builtStub && !through && !OpexAirportFeederRollbackRoadEdges(plan.newRoadEdges))
      OpexAirportFeederRecordRecovery(owner, plan,
          { vehicle = null }, year, false);
    return false;
  }
  if (city && !OpexCityFeederCanSpend(owner, engine.id,
      stationCost + busPrice + newDepotCost + newRoadCost + depotStubCost, true, plan.fundScore)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=canspend_station failed town=" + plan.townId);
    return false;
  }
  local builtSource = through
      ? AIRoad.BuildDriveThroughRoadStation(plan.sourceStop, plan.sourceFront,
          vehType, AIStation.STATION_NEW)
      : AIRoad.BuildRoadStation(plan.sourceStop, plan.sourceFront,
          vehType, AIStation.STATION_NEW);
  /* A drive-through stop reports either end as its front tile. */
  if (!builtSource || !AIRoad.IsRoadStationTile(plan.sourceStop)
      || (through ? !AIRoad.IsDriveThroughRoadStationTile(plan.sourceStop)
          : AIRoad.GetRoadStationFrontTile(plan.sourceStop) != plan.sourceFront)
      || !AIRoad.AreRoadTilesConnected(plan.sourceStop, plan.sourceFront)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=source_station_or_link failed town=" + plan.townId);
    local clearedSource = !AIRoad.IsRoadStationTile(plan.sourceStop)
        || AIRoad.RemoveRoadStation(plan.sourceStop);
    local clearedStub = OpexAirportFeederRollbackRoadEdges(plan.newRoadEdges);
    if (!clearedSource || !clearedStub)
      OpexAirportFeederRecordRecovery(owner, plan,
          { vehicle = null }, year, true);
    OpexAir0310InvalidateSiteValidity();
    return false;
  }
  OpexAir0310InvalidateSiteValidity();
  if (city) OpexAirportFeederRecordRecovery(owner, plan,
      { vehicle = null }, year, true);
  if (city && !OpexCityFeederCanSpend(owner, engine.id,
      busPrice + newDepotCost + newRoadCost + depotStubCost, true, plan.fundScore)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=canspend_road failed town=" + plan.townId);
    return false;
  }
  if (("newRoad" in plan) && plan.newRoad) {
    local added = plan.newRoadEdges;
    local okRoute = OpexRoadBuildTrace(plan.routeTrace, added);
    if (!okRoute || !OpexAirportFeederRoadReachable(plan.sourceStop,
            plan.hubStop, owner._catalog.roadType,
            OPEX_AIRPORT_FEEDER_MAX_BFS)
        || !OpexAirportFeederRoadReachable(plan.hubStop,
            plan.sourceStop, owner._catalog.roadType,
            OPEX_AIRPORT_FEEDER_MAX_BFS)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=road_path failed town="
          + plan.townId + " built_edges=" + added.len() + " trace=" + plan.routeTrace.len());
      local clearedStop = AIRoad.RemoveRoadStation(plan.sourceStop);
      local clearedRoad = OpexAirportFeederRollbackRoadEdges(added);
      if (!clearedStop || !clearedRoad)
        OpexAirportFeederRecordRecovery(owner, plan,
            { vehicle = null }, year, true);
      OpexAir0310InvalidateSiteValidity();
      return false;
    }
  }
  if (city && !OpexCityFeederCanSpend(owner, engine.id,
      busPrice + newDepotCost + depotStubCost, true, plan.fundScore)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=canspend_depot failed town=" + plan.townId);
    return false;
  }
  if (("newDepot" in plan) && plan.newDepot
      && !OpexAirportFeederBuildDepot(plan, owner._catalog.roadType, owner)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=depot failed town=" + plan.townId);
    local clearedStop = AIRoad.RemoveRoadStation(plan.sourceStop);
    local clearedRoad = !("newRoadEdges" in plan)
        || OpexAirportFeederRollbackRoadEdges(plan.newRoadEdges);
    if (!clearedStop || !clearedRoad
        || (("newDepotCleanupPending" in plan) && plan.newDepotCleanupPending)) {
      OpexAirportFeederRecordRecovery(owner, plan,
          { vehicle = null }, year, true);
    }
    OpexAir0310InvalidateSiteValidity();
    return false;
  }
  local r = OpexAirportFeederBuild(owner._catalog, owner._lines, plan,
      OpexAirportFeederTownSlotProof, true);
  if (r.ok) return OpexAirportFeederRegisterBuilt(owner, plan, r, year, true);
  if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=bus failed town="
      + plan.townId + " reason=" + r.reason);
  if (r.reason == "PENDING_SELL" && r.vehicle != null
      && AIVehicle.IsValidVehicle(r.vehicle)) {
    OpexAirportFeederRecordRecovery(owner, plan, r, year, true);
    return false;
  }
  /* The newly built bay is an isolated STATION_NEW on a formerly EMPTY tile
   * (or a drive-through stop whose removal leaves the road in place); no
   * airport was replaced. Remove ONLY our new unused station. */
  local cleanedStop = AIRoad.RemoveRoadStation(plan.sourceStop);
  local cleanedDepot = !("newDepot" in plan) || !plan.newDepot
      || OpexAirportFeederRollbackDepot(plan);
  local cleanedRoad = !("newRoadEdges" in plan)
      || OpexAirportFeederRollbackRoadEdges(plan.newRoadEdges);
  if (!cleanedStop || !cleanedDepot || !cleanedRoad)
    OpexAirportFeederRecordRecovery(owner, plan, r, year, true);
  OpexAir0310InvalidateSiteValidity();
  return false;
}
