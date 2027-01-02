// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Le traceur de la voie existante (OpexRailGrowTraceTrack)
 * franchit deux ouvrages colles et un ouvrage dont les deux tetes sont voisines.
 *
 * Quand le traceur s'arrete sur un pont ou un tunnel, la ligne reste
 * suspendue tant que la case d'arret ne change pas. Suivre la voie
 * jusqu'a l'autre tete de l'ouvrage permet de poursuivre le trace
 * et de verifier si la ligne peut accueillir une rame supplementaire.
 *
 * Le traceur d'origine lit une tete d'ouvrage en deux temps : entree par la case
 * de rail derriere la tete (saut vers l'autre bout), puis sortie dans l'axe, qui
 * doit etre une case de rail. Il s'arrete donc :
 *  - quand la sortie d'un ouvrage est la tete d'un autre ouvrage, sans case de
 *    rail entre les deux (tunnel suivi d'un pont, par exemple). Notre A* peut
 *    poser cette forme : un ouvrage peut partir de la case qui suit une sortie ;
 *  - quand les deux tetes sont voisines (tunnel sous une crete d'une case :
 *    CmdBuildTunnel n'impose aucune longueur minimale) : l'arrivee par
 *    l'ouvrage, a une case, y est lue comme une entree hors de l'axe.
 * Ici l'arrivee par l'ouvrage (previous est l'autre bout) est testee d'abord, et
 * la sortie accepte aussi une tete d'ouvrage ; cette tete est verifiee au pas
 * suivant comme toute entree (axe, proprietaire). Restent refusees, avec une cause
 * precise : l'entree hors de l'axe (structure_axis) et la sortie sur une case qui
 * n'est ni du rail ni un ouvrage (structure_exit).
 *
 * Reglage rail_trace_structure (defaut 0) : a 0 ce fichier n'est pas charge et
 * OpexRailGrowTraceTrack reste la fonction d'origine (task_rail_freight_grow.nut). Tous les appelants du
 * traceur en profitent, dont l'evitement de fret, l'extension voyageurs, la relance de service,
 * geometrie des evitements et des paires.
 */

/* Suite d'une tete d'ouvrage : l'autre bout si on y entre par la case de rail
 * dans l'axe, la case de sortie si on arrive par l'ouvrage. Sinon une cause. */
function OpexTraceStructureNext(previous, current)
{
  local other = AIBridge.IsBridgeTile(current) ? AIBridge.GetOtherBridgeEnd(current)
                                              : AITunnel.GetOtherTunnelEnd(current);
  local span = AIMap.DistanceManhattan(current, other);
  if (span < 1) return { next = null, issue = "structure" };
  local direction = (other - current) / span;
  if (previous == other) {
    local exit = current - direction;
    if (AIMap.IsValidTile(exit) && (AIRail.IsRailTile(exit)
        || AIBridge.IsBridgeTile(exit) || AITunnel.IsTunnelTile(exit)))
      return { next = exit, issue = "" };
    return { next = null, issue = "structure_exit" };
  }
  if (previous != current - direction) return { next = null, issue = "structure_axis" };
  return { next = other, issue = "" };
}

/* Copie de OpexRailGrowTraceTrack (task_rail_freight_grow.nut). Seule la lecture d'une tete d'ouvrage
 * change (OpexTraceStructureNext). */
function OpexRailGrowTraceTrackThroughStructures(line, mainAtSwitch = false)
{
  if (!("platformA" in line) || line.platformA == null) return null;
  local lead = OpexRailApproachLead(line.platformA, line.stationA);
  if (lead == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "lead", line.stationA);
  local tiles = [line.stationA, lead];
  local visited = {};
  local previous = line.stationA;
  local current = lead;
  local offsets = [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()];
  local targetId = mainAtSwitch ? AIStation.GetStationID(line.stationB) : -1;
  for (local step = 0; step < 2000; step++) {
    if (current == line.stationB) return tiles;
    if (current in visited) return OpexRailGrowTraceAbort(line, mainAtSwitch, "cycle", current);
    visited.rawset(current, true);
    local next = null;
    if (AITile.GetOwner(current) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF))
      return OpexRailGrowTraceAbort(line, mainAtSwitch, "foreign", current);
    if (AIBridge.IsBridgeTile(current) || AITunnel.IsTunnelTile(current)) {
      local crossing = OpexTraceStructureNext(previous, current);
      if (crossing.next == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, crossing.issue, current);
      next = crossing.next;
    } else {
      local candidates = 0;
      local straight = null;
      local firstCandidate = null;
      foreach (offset in offsets) {
        local tile = current + offset;
        if (!AIMap.IsValidTile(tile) || AIMap.DistanceManhattan(current, tile) != 1 || tile == previous) continue;
        if (AIRail.IsRailDepotTile(tile)) continue;
        if (!AIRail.IsRailTile(tile) && !AIBridge.IsBridgeTile(tile) && !AITunnel.IsTunnelTile(tile)) continue;
        if (mainAtSwitch && tile != line.stationB && AIRail.IsRailStationTile(tile)
            && AIStation.GetStationID(tile) == targetId) continue;
        if (AIRail.AreTilesConnected(previous, current, tile)) {
          if (next != null && !mainAtSwitch) return null; // pas de reseau partage/aiguillage ambigu.
          candidates++;
          if (mainAtSwitch && firstCandidate == null) firstCandidate = tile;
          if (tile - current == current - previous) straight = tile;
          next = tile;
        }
      }
      if (candidates > 1) {
        /* rail_siding_shape : a une aiguille hors axe, la voie principale est
         * la suite qui n'est pas une piece d'embranchement connue. */
        if (mainAtSwitch && candidates == 2 && ("branches" in line))
          straight = OpexSidingShapeMainOf(line.branches, firstCandidate, next, straight);
        if (candidates != 2 || straight == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "junction", current);
        next = straight;
      }
    }
    if (next == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "dead_end", current);
    previous = current; current = next; tiles.append(current);
  }
  return OpexRailGrowTraceAbort(line, mainAtSwitch, "length", current);
}

function OpexTraceStructureInstall()
{
  ::OpexRailGrowTraceTrack = OpexRailGrowTraceTrackThroughStructures;
}
