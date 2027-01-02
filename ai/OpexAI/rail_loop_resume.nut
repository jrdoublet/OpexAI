// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Boucle de fret coupee par une sauvegarde (27/12). Le chantier d'une boucle (rail_loop.nut) vit en memoire : une
 * sauvegarde pendant la recherche, la pose de la voie 2, les signaux de la voie 1 ou l'achat de la rame laissait des
 * rails au sol, une ligne qui ne retentait plus rien, ou une rame arretee au depot.
 * Save() note le trace en cours de pose (OpexRailLoopSaved) ; le reste se lit sur la carte et dans la ligne. Apres un
 * chargement, OpexRailLoopAfterLoad termine la pose avant toute autre construction et fait partir la rame achetee ;
 * OpexRailLoopResumeLine relance une recherche perdue, ou reprend un armement inacheve une fois ses signaux retires.
 * Hors chargement, seul OpexRailLoopSaved s'execute, et seulement dans Save(). */

RAIL_LOOP_WORK <- null;  // { lineId, flow, tiles } lu dans la sauvegarde, tant qu'il n'est pas repris

/* Voie 2 en cours de pose, a ecrire dans la sauvegarde ; null sinon. */
function OpexRailLoopSaved(owner)
{
  local state = owner._railLoopState;
  if (state == null) return RAIL_LOOP_WORK;
  local line = state.line;
  if (state.tiles2 == null || (("railLoopTrack2" in line) && line.railLoopTrack2 == state.tiles2)) return null;
  return { lineId = line.lineId, flow = state.flow, tiles = state.tiles2 };
}

/* Appele a la fin de _reconcileAfterLoad, quand les lignes sont relues et les vehicules rattaches. */
function OpexRailLoopAfterLoad(owner)
{
  foreach (line in owner._lines) {
    if (line == null || !("railLoop" in line) || !("lineId" in line)) continue;
    if (line.railLoop == 2) OpexRailLoopStartBought(owner, line);
    else if (line.railLoop == 1 && RAIL_LOOP_WORK != null && RAIL_LOOP_WORK.lineId == line.lineId)
      OpexRailLoopFinishSecond(owner, line, RAIL_LOOP_WORK);
  }
  if (RAIL_LOOP_WORK == null) return;
  OpexRailLoopReopen(RAIL_LOOP_WORK.tiles);  // ligne retiree au chargement : sa voie 2 aussi
  OpexRailLoopRollbackSecond(RAIL_LOOP_WORK.tiles, null);
  RAIL_LOOP_WORK = null;
}

/* Une boucle finie compte ses rames dans line.trains. Une rame de plus dans line.vehicles a ete achetee juste avant la
 * sauvegarde et rattachee au chargement par ses ordres (OpexIdentityRepair, qui ajoute en fin de liste) : la compter,
 * et la faire partir. Une ligne dont une rame est en cours de remplacement est laissee a la reprise de celui-ci. */
function OpexRailLoopStartBought(owner, line)
{
  if (!("trains" in line) || !("vehicles" in line) || line.vehicles == null) return;
  if (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId) return;
  if (owner._locoReplacePending != null && owner._locoReplacePending.lineId == line.lineId) return;
  local known = {};
  foreach (train in line.vehicles) known.rawset(train, true);
  if (known.len() <= line.trains) return;
  for (local i = line.trains; i < line.vehicles.len(); i++) {
    local train = line.vehicles[i];
    if (AIVehicle.IsStoppedInDepot(train)) AIVehicle.StartStopVehicle(train);
    OpexRailLoopLog(line, "bought", "train=" + train + " stopped=" + (AIVehicle.IsStoppedInDepot(train) ? 1 : 0));
  }
  line.trains = known.len();
  line.rawset("railLoopNextGrow", AIDate.GetCurrentDate() + RAIL_LOOP_GROW_DAYS);
  OpexSaveProjectionInvalidate(owner, line);
}

/* La piece d'un index est-elle deja la ? Memes cas qu'OpexRailLoopBuildIndex. */
function OpexRailLoopIndexLaid(tiles, i)
{
  local prev = tiles[i - 1];
  local cur = tiles[i];
  local next = tiles[i + 1];
  if (AIMap.DistanceManhattan(prev, cur) > 1) return true;  // autre tete d'ouvrage
  if (AIMap.DistanceManhattan(cur, next) > 1)
    return (AIBridge.IsBridgeTile(cur) && AIBridge.GetOtherBridgeEnd(cur) == next)
        || (AITunnel.IsTunnelTile(cur) && AITunnel.GetOtherTunnelEnd(cur) == next);
  return AIRail.AreTilesConnected(prev, cur, next);
}

/* Signaux de sens unique de la voie 2, dans les fenetres d'OpexRailLoopSignalRun : ceux qui manquent sont poses. */
function OpexRailLoopFinishSignals(tiles, lo, hi, spacing)
{
  local count = 0;
  for (local k = lo; k <= hi; ) {
    local end = (k + spacing - 1 < hi) ? k + spacing - 1 : hi;
    local at = -1;
    for (local j = k; j <= end && at < 0; j++)
      if (AIRail.GetSignalType(tiles[j], tiles[j - 1]) == AIRail.SIGNALTYPE_PBS_ONEWAY) at = j;
    if (at < 0) at = OpexRailDirPlaceSignalWindow(tiles, k, end, 1, 1, []);
    if (at < 0) { k = end + 1; continue; }
    count++;
    k = at + spacing;
  }
  return count;
}

/* Rouvre le registre de pose du chantier. Aucune case du trace ne portait de rail avant lui (OpexJoinPathIsDedicated) :
 * tout ce qu'on y a est de lui, et OpexRailLoopRollbackSecond peut le retirer. */
function OpexRailLoopReopen(tiles)
{
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local rec = OpexRailTrackGuardOpen(tiles);
  for (local i = 1; i < tiles.len() - 1; i++) if (OpexRailTrackGuardKind(tiles[i], own) != null) rec.laid[tiles[i]] <- true;
  return rec;
}

/* Termine la pose dans l'ordre d'OpexRailLoopBuildSecondTrack, ou la defait. La ligne garde railLoop = 1 :
 * OpexRailLoopResumeLine l'arme, ou relance la recherche. RAIL_LOOP_WORK reste en place jusqu'au bout : une
 * sauvegarde peut retomber pendant ces commandes. */
function OpexRailLoopFinishSecond(owner, line, work)
{
  local tiles = work.tiles;
  local n = tiles.len();
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local oldType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(AIRail.GetRailType(line.depot));
  OpexAirInvalidateSiteValidity();
  local rec = OpexRailLoopReopen(tiles);
  local why = "";
  for (local i = 2; i <= n - 3 && why == ""; i++) {
    if (!OpexRailLoopIndexLaid(tiles, i) && !OpexRailLoopBuildIndexGuarded(rec, own, tiles, [], i)) why = "build_interior";
  }
  local count = why == "" ? OpexRailLoopFinishSignals(tiles, 3, n - 4, OpexRailLoopSpacing(line)) : 0;
  if (why == "" && count < 1) why = "signals_track2";
  foreach (i in [1, n - 2]) {
    if (why == "" && !OpexRailLoopIndexLaid(tiles, i)
        && !OpexRailLoopBuildIndexGuarded(rec, own, tiles, [], i)) why = "build_ends";
  }
  if (why == "" && !OpexRailTrackInteriorWhole(tiles, own)) why = "build_ends";
  AIRail.SetCurrentRailType(oldType);
  if (why != "") OpexRailLoopRollbackSecond(tiles, null);
  else {
    line.rawset("railLoopTrack2", tiles);
    line.rawset("railLoopFlow", work.flow);
    line.rawset("railLoopPbs2", count);
    OpexSaveProjectionInvalidate(owner, line);
  }
  RAIL_LOOP_WORK = null;
  OpexRailLoopLog(line, "relay", "tiles=" + n + " pbs=" + count + " undone=" + why);
}

/* Signaux de sens unique d'un armement coupe : retires, l'armement les reposera tous a leur place. Une voie 1 encore
 * sans boucle n'en porte pas d'autres (une ligne a une rame, sans embranchement). Faux tant qu'une rame en couvre un. */
function OpexRailLoopClearSignals(route, flow)
{
  local clear = true;
  for (local i = 1; i < route.len() - 1; i++) {
    local front = route[i - flow];
    if (AIRail.GetSignalType(route[i], front) == AIRail.SIGNALTYPE_PBS_ONEWAY
        && !AIRail.RemoveSignal(route[i], front)) clear = false;
  }
  return clear;
}

/* Recherche perdue au chargement : relancee tout de suite, sans attendre de nouveau une rame pleine. Comme
 * OpexRailLoopSelect, sauf pendant le remplacement de la rame. Dans ce cas, attendre la passe suivante. */
function OpexRailLoopRestart(owner, line, now)
{
  if (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId) return false;
  line.rawset("railLoop", 0);
  local live = OpexRailLoopLiveVehicles(line);
  local station = AIStation.GetStationID(line.stationA);
  if (OpexRailLoopEligible(line, now) && live.len() == 1 && AIStation.IsValidStation(station)) {
    local route = OpexDoubleGrowPrimaryRoute(line);
    if (route != null) return OpexRailLoopBegin(owner, line, route, AIStation.GetCargoWaiting(station, line.cargo),
                                                AIVehicle.GetCapacity(live[0], line.cargo));
  }
  line.rawset("railLoop", -1);
  line.rawset("railLoopRetry", now + 30);
  OpexSaveProjectionInvalidate(owner, line);
  return false;
}
