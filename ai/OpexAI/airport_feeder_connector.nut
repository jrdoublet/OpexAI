// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Physical BUS source -> hub road link helpers (city feeder).
 * No fake join: the destination BUS stop MUST belong to the hub's
 * StationID; the link's real bits are rechecked AFTER construction.
 */

/* Test mode books simulated commands to AIAccounting. The depot probe has a
 * separate cost, and existing connected edges issue no command. */
function OpexFeederRoadQuote(trace)
{
  local costs = AIAccounting();
  return OpexRoadTraceBuildable(trace) ? costs.GetCosts() : -1;
}

/* Diagnostic (DECISION_LOG) : erreur du premier troncon refuse en mode test. */
function OpexFeederRoadTraceError(trace)
{
  foreach (edge in trace) {
    if (AIRoad.AreRoadTilesConnected(edge.from, edge.to)) continue;
    local ok = false;
    { local test = AITestMode(); ok = AIRoad.BuildRoad(edge.from, edge.to); }
    if (!ok) return AIError.GetLastErrorString();
  }
  return "NONE";
}

/* Test-mode road, optional quote of the missing edges and depot site for one
 * candidate trace, whether it comes from a fixed geometry or from a search. */
function OpexFeederRoadLinkFromTrace(sourceStop, sourceFront, hubStop, hubFront,
                                     trace, diag, measureRoad)
{
  local blocked = false;
  foreach (edge in trace) {
    if (!AIMap.IsValidTile(edge.from) || !AIMap.IsValidTile(edge.to)
        || AIRoad.IsRoadStationTile(edge.from)
        || AIRoad.IsRoadStationTile(edge.to)
        || AIRoad.IsRoadDepotTile(edge.from)
        || AIRoad.IsRoadDepotTile(edge.to)
        || (measureRoad && AIRoad.AreRoadTilesConnected(edge.from, edge.to)
            != AIRoad.AreRoadTilesConnected(edge.to, edge.from))) {
      blocked = true;
      break;
    }
  }
  local linkCost = -1;
  if (!blocked) {
    if (measureRoad) linkCost = OpexFeederRoadQuote(trace);
    else if (OpexRoadTraceBuildable(trace)) linkCost = 0;
  }
  if (linkCost < 0) {
    if (diag != null) {
      /* Diagnostic des feeders ville seulement (table avec "errors") : cause du refus. */
      if ("errors" in diag) {
        local why = blocked ? "BLOCKED_STOP_DEPOT_ONEWAY" : OpexFeederRoadTraceError(trace);
        if (!(why in diag.errors)) diag.errors[why] <- 0;
        diag.errors[why]++;
      }
      diag.unbuildable++;
    }
    return null;
  }
  local depot = OpexRoadFindDepot(trace,
      { tile = sourceStop, front = sourceFront },
      { tile = hubStop, front = hubFront }, true);
  if (depot == null || !AIMap.IsValidTile(depot.tile)
      || !AIMap.IsValidTile(depot.front)
      || !AITile.IsBuildable(depot.tile)) {
    if (diag != null) diag.depotMissing++;
    return null;
  }
  local link = { routeTrace = trace, depot = depot.tile,
      depotFront = depot.front, newDepot = true, newRoad = true };
  if (measureRoad) link.roadCost <- linkCost;
  return link;
}


/* The reviewed ROAD transaction only records edges which were REALLY built.
 * This rollback never removes pre-existing road edges and never touches the
 * joined hub airport stop. It is appropriate for immediate failed builds;
 * delayed recovery must ensure no other service has started using the route. */
function OpexAirportFeederRollbackRoadEdges(edges)
{
  if (edges == null) return true;
  local ok = true;
  for (local i = edges.len() - 1; i >= 0; i--) {
    local edge = edges[i];
    if (edge == null || !("from" in edge) || !("to" in edge)
        || !AIMap.IsValidTile(edge.from) || !AIMap.IsValidTile(edge.to)) {
      ok = false;
      continue;
    }
    if (!AIRoad.RemoveRoad(edge.from, edge.to)) ok = false;
  }
  return ok;
}
