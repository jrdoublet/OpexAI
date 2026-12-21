// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* BUS->AIR feeder: real NEW depot on an existing, proven road path.
 * OpexRoadFindDepot is the already-reviewed layout: it checks BOTH the
 * missing perpendicular road stub and depot under AITestMode. Without the
 * stub OpenTTD may build a depot whose bus cannot enter the road at all.
 * Only the single new depot and its single new spur can be rolled back.
 */

/* Retry another real depot site when traffic blocks the one selected in
 * AITestMode. The new source stop and route are already physically built,
 * so both candidates must use the CURRENT connected road graph. At most
 * two extra depot sites are considered by the calling transaction. */
/* City feeders may use an existing bidirectional branch off the service
 * trace. Search with the same reachability budget as depot validation.
 * The expanded trace is only a search index: no branch is built or removed. */
function OpexCityFeederFindDepot(edges, stopA, stopB, roadType,
                                excludedSites = null, excludedFronts = null)
{
  AIRoad.SetCurrentRoadType(roadType);
  local queue = [stopA.front];
  local seen = {};
  seen.rawset(stopA.front, true);
  local connected = [];
  /* Seed the whole proven service trace before exploring side branches. */
  local tail = stopA.front;
  foreach (edge in edges) {
    if (edge.from != tail || !AIRoad.HasRoadType(edge.from, roadType)
        || !AIRoad.HasRoadType(edge.to, roadType)
        || !AIRoad.AreRoadTilesConnected(edge.from, edge.to)
        || !AIRoad.AreRoadTilesConnected(edge.to, edge.from)) return null;
    connected.append(edge);
    tail = edge.to;
    if (!(tail in seen)) {
      seen.rawset(tail, true);
      queue.append(tail);
    }
  }
  if (tail != stopB.front) return null;
  local head = 0;
  local searchLimit = queue.len() + OPEX_AIRPORT_FEEDER_MAX_BFS;
  local dirs = [[1,0],[-1,0],[0,1],[0,-1]];
  while (head < queue.len() && head < searchLimit) {
    local cur = queue[head++];
    foreach (d in dirs) {
      local x = AIMap.GetTileX(cur) + d[0];
      local y = AIMap.GetTileY(cur) + d[1];
      if (!OpexRoadInMap(x, y)) continue;
      local next = AIMap.GetTileIndex(x, y);
      if (next in seen || !AIRoad.IsRoadTile(next)
          || !AIRoad.HasRoadType(next, roadType)) continue;
      if (!AIRoad.AreRoadTilesConnected(cur, next)
          || !AIRoad.AreRoadTilesConnected(next, cur)) continue;
      seen.rawset(next, true);
      queue.append(next);
      connected.append({from = cur, to = next});
    }
  }
  if (!(stopB.front in seen)) return null;
  local rejected = excludedSites == null ? {} : clone excludedSites;
  while (true) {
    local site = OpexRoadFindDepot(connected, stopA, stopB, true,
        rejected, excludedFronts);
    if (site == null) return null;
    if (AITile.IsBuildable(site.tile) && !AIRoad.IsRoadTile(site.tile)
        && AIRoad.HasRoadType(site.front, roadType)) return site;
    rejected.rawset(site.tile, true);
  }
}

function OpexAirportFeederAlternateDepot(plan, roadType, excludedSites,
                                        excludedFronts)
{
  if (plan == null || !("sourceStop" in plan)
      || !("sourceFront" in plan) || !("hubStop" in plan)
      || !AIMap.IsValidTile(plan.sourceStop)
      || !AIMap.IsValidTile(plan.sourceFront)
      || !AIMap.IsValidTile(plan.hubStop)) return null;
  AIRoad.SetCurrentRoadType(roadType);
  local hubFront = OpexAirportFeederRoadFront(plan.hubStop);
  if (hubFront == null) return null;
  // Meme plafond que la revalidation du trajet (airport_feeder.nut).
  local edges = OpexRoadBfsPath(plan.sourceFront, hubFront, OPEX_AIRPORT_FEEDER_MAX_BFS);
  if (edges == null || edges.len() < 3) return null;
  local nextDepot = ("cityFeeder" in plan && plan.cityFeeder)
      ? OpexCityFeederFindDepot(edges,
          { tile = plan.sourceStop, front = plan.sourceFront },
          { tile = plan.hubStop, front = hubFront }, roadType,
          excludedSites, excludedFronts)
      : OpexRoadFindDepot(edges,
      { tile = plan.sourceStop, front = plan.sourceFront },
      { tile = plan.hubStop, front = hubFront }, true,
      excludedSites, excludedFronts);
  if (nextDepot == null || !AIMap.IsValidTile(nextDepot.tile)
      || !AIMap.IsValidTile(nextDepot.front)
      || !AITile.IsBuildable(nextDepot.tile)
      || !AIRoad.IsRoadTile(nextDepot.front)
      || !AIRoad.HasRoadType(nextDepot.front, roadType))
    return null;
  return nextDepot;
}

/* Returns true exclusively for a physically connected depot, never for
 * an unproven successful BuildRoadDepot command. No airport is touched. */
/* Quote each remaining depot operation in native test mode before spending. */
function OpexCityFeederDepotCanSpend(plan, owner, roadType, stubNeeded)
{
  if (!("cityFeeder" in plan) || !plan.cityFeeder) return true;
  if (owner == null || !(plan.cargo in owner._catalog.roadEngineByCargo)) return false;
  local engine = owner._catalog.roadEngineByCargo[plan.cargo].id;
  local quote = AIRoad.GetBuildCost(roadType, AIRoad.BT_DEPOT);
  if (stubNeeded) {
    local costs = AIAccounting();
    local test = AITestMode();
    if (!AIRoad.BuildRoad(plan.depotFront, plan.depot)
        || !AIRoad.BuildRoadDepot(plan.depot, plan.depotFront)) return false;
    quote = costs.GetCosts();
  } else {
    local costs = AIAccounting();
    local test = AITestMode();
    if (!AIRoad.BuildRoadDepot(plan.depot, plan.depotFront)) return false;
    quote = costs.GetCosts();
  }
  return OpexCityFeederCanSpend(owner, engine, quote + AIEngine.GetPrice(engine), true,
      ("fundScore" in plan) ? plan.fundScore : null);
}

function OpexAirportFeederBuildDepot(plan, roadType, owner = null)
{
  if (plan == null || !("newDepot" in plan) || !plan.newDepot
      || !("depot" in plan) || !("depotFront" in plan)
      || !AIMap.IsValidTile(plan.depot)
      || !AIMap.IsValidTile(plan.depotFront)
      || !AITile.IsBuildable(plan.depot)
      || !AIRoad.IsRoadTile(plan.depotFront)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_DEPOT",
        "stage=precheck result=failed"
        + " plan=" + (plan == null ? "null" : "present")
        + " depot_valid=" + (plan != null && ("depot" in plan)
            && AIMap.IsValidTile(plan.depot) ? 1 : 0)
        + " front_valid=" + (plan != null && ("depotFront" in plan)
            && AIMap.IsValidTile(plan.depotFront) ? 1 : 0)
        + " depot_buildable=" + (plan != null && ("depot" in plan)
            && AIMap.IsValidTile(plan.depot)
            && AITile.IsBuildable(plan.depot) ? 1 : 0));
    return false;
  }
  AIRoad.SetCurrentRoadType(roadType);
  local excludedSites = {};
  local excludedFronts = {};
  for (local attempt = 0; attempt < 3; attempt++) {
    /* Never remove an old attempt's stub while cleaning up the new site. */
    plan.newDepotStubBuilt <- false;
    local failure = 0;
    local stubConnected = false, depotBuilt = false;
    local depotTile = false, frontCorrect = false, depotConnected = false;
    if (AIRoad.AreRoadTilesConnected(plan.depotFront, plan.depot)) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_DEPOT",
          "stage=stub result=already_connected attempt=" + attempt);
    } else {
      if (!OpexCityFeederDepotCanSpend(plan, owner, roadType, true)) return false;
      local builtStub = AIRoad.BuildRoad(plan.depotFront, plan.depot);
      failure = builtStub ? 0 : AIError.GetLastError();
      if (!builtStub && failure == AIError.ERR_VEHICLE_IN_THE_WAY) {
        /* AITest cannot reserve a busy road frontage. One tick, then
         * choose another depot rather than retrying this site indefinitely. */
        if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_DEPOT",
            "stage=stub action=defer_one_tick error=vehicle_in_the_way");
        AIController.Sleep(1);
        if (AIMap.IsValidTile(plan.depot)
            && AIMap.IsValidTile(plan.depotFront)
            && AITile.IsBuildable(plan.depot)
            && AIRoad.IsRoadTile(plan.depotFront)
            && !AIRoad.AreRoadTilesConnected(plan.depotFront, plan.depot)) {
          if (!OpexCityFeederDepotCanSpend(plan, owner, roadType, true)) return false;
          builtStub = AIRoad.BuildRoad(plan.depotFront, plan.depot);
          failure = builtStub ? 0 : AIError.GetLastError();
        }
      }
      if (builtStub) {
        plan.newDepotStubBuilt <- true;
        if (("recoveryTicket" in plan) && plan.recoveryTicket != null)
          plan.recoveryTicket.newDepotStubBuilt = true;
        OpexSaveProjectionDrop(owner, ("recoveryTicket" in plan) ? plan.recoveryTicket : null);
        stubConnected = AIRoad.AreRoadTilesConnected(plan.depotFront, plan.depot);
        if (stubConnected && OpexCityFeederDepotCanSpend(plan, owner, roadType, false)) {
          depotBuilt = AIRoad.BuildRoadDepot(plan.depot, plan.depotFront);
          if (!depotBuilt) failure = AIError.GetLastError();
          depotTile = depotBuilt && AIRoad.IsRoadDepotTile(plan.depot);
          frontCorrect = depotTile
              && AIRoad.GetRoadDepotFrontTile(plan.depot) == plan.depotFront;
          depotConnected = frontCorrect
              && AIRoad.AreRoadTilesConnected(plan.depot, plan.depotFront);
        }
      }
    }
    if (depotConnected) return true;
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_DEPOT",
        "stage=postcondition result=failed attempt=" + attempt
        + " stub_connected=" + (stubConnected ? 1 : 0)
        + " depot_built=" + (depotBuilt ? 1 : 0)
        + " depot_tile=" + (depotTile ? 1 : 0)
        + " front_correct=" + (frontCorrect ? 1 : 0)
        + " error=" + failure);
    if (("newDepotStubBuilt" in plan) && plan.newDepotStubBuilt
        && !OpexAirportFeederRollbackDepot(plan)) {
      plan.newDepotCleanupPending <- true;
      return false;
    }
    if (("recoveryTicket" in plan) && plan.recoveryTicket != null)
      plan.recoveryTicket.newDepotStubBuilt = false;
    OpexSaveProjectionDrop(owner, ("recoveryTicket" in plan) ? plan.recoveryTicket : null);
    excludedSites.rawset(plan.depot, true);
    /* A bus blocking the road frontage can obstruct ALL adjacent depot
     * tiles. Skip that frontage as well instead of retrying beside it. */
    if (failure == AIError.ERR_VEHICLE_IN_THE_WAY)
      excludedFronts.rawset(plan.depotFront, true);
    if (attempt >= 2) break;
    local alternate = OpexAirportFeederAlternateDepot(
        plan, roadType, excludedSites, excludedFronts);
    if (alternate == null) break;
    plan.depot = alternate.tile;
    plan.depotFront = alternate.front;
    /* Update the pre-commit ticket BEFORE the next native mutation.
     * Save/Load must never try to repair the previous failed site. */
    if (("recoveryTicket" in plan) && plan.recoveryTicket != null) {
      plan.recoveryTicket.depot = plan.depot;
      plan.recoveryTicket.depotFront = plan.depotFront;
      plan.recoveryTicket.newDepotStubBuilt = false;
    }
    OpexSaveProjectionDrop(owner, ("recoveryTicket" in plan) ? plan.recoveryTicket : null);
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_DEPOT",
        "stage=alternate attempt=" + (attempt + 1));
  }
  return false;
}

/* Call ONLY for depot plans explicitly created by this feeder. The road spur
 * consists of a formerly non-existent single edge ending at a previously
 * buildable empty tile. Never remove adjacent existing road segments. */
function OpexAirportFeederRollbackDepot(plan)
{
  if (plan == null || !("newDepot" in plan) || !plan.newDepot
      || !("depot" in plan) || !("depotFront" in plan)
      || !AIMap.IsValidTile(plan.depot)
      || !AIMap.IsValidTile(plan.depotFront)) return false;
  if (AIRoad.IsRoadDepotTile(plan.depot)) {
    if (!AICompany.IsMine(AITile.GetOwner(plan.depot))
        || !AIRoad.RemoveRoadDepot(plan.depot)) return false;
  }
  /* If the build changed the front's directional bit, this removes only
   * the new spur, not the through-road or third-party infrastructure. */
  /* The depot removal has emptied its tile. AreRoadTilesConnected now returns
   * false even if the perpendicular road bit on front is STILL present.
   * Thus remove the reviewed spur unconditionally whenever BuildRoad succeeded
   * (same sequence as OpexRoadRollback, never another existing road edge). */
  if (("newDepotStubBuilt" in plan) && plan.newDepotStubBuilt) {
    if (!AIRoad.RemoveRoad(plan.depotFront, plan.depot)) return false;
    plan.newDepotStubBuilt = false;
    return true;
  }
  return true;
}
