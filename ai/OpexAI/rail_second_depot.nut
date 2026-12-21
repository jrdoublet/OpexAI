// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Doublement d'une ligne existante uniquement. La recherche orientee de la
 * sonde rail suit les voies physiques, y compris les ouvrages et signaux.
 * rev=false exclut le rebroussement en depot. Le premier etat part de la
 * bouche du depot sans piece precedente. Chaque etat oriente est visite au
 * plus une fois. Arret des que les deux StationID sont atteints. */
function OpexSecondDepotReaches(depot, front, stationA, stationB)
{
  if (!AIMap.IsValidTile(depot) || stationA == stationB || !AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB)
      || !AIMap.IsValidTile(front) || AIMap.DistanceManhattan(depot, front) != 1) return false;
  local job = { rev = false, head = 0, seen = {}, reached = {},
                open = [{ prev = depot, cur = front, prior = 0 }] };
  local state = { job = job, nStates = 0, wanted = { [stationA] = true, [stationB] = true } };
  while (job.head < job.open.len() && job.reached.len() < state.wanted.len()) {
    local cur = job.open[job.head].cur;
    if ((AIBridge.IsBridgeTile(cur) || AITunnel.IsTunnelTile(cur))
        && !AITile.HasTransportType(cur, AITile.TRANSPORT_RAIL)) {
      job.head++;
      continue;
    }
    OpexRailNetProbeVisit(state);
  }
  return job.reached.len() == state.wanted.len();
}

/* Les raccords existent deja. AreTilesConnected(prev, cur, next) examine
 * la tuile centrale, meme si prev est encore vide. Un refus laisse le
 * constructeur retirer ses raccords et retablir la voie de passage. */
function OpexSecondDepotBuild(candidate, anchor)
{
  if (!OpexSecondDepotReaches(candidate, anchor, this.a, this.b)) {
    this.refused = true;
    if (DECISION_LOG) OpexDecide("RAIL_SECOND_DEPOT", "action=reject depot=" + candidate + " front=" + anchor);
    return false;
  }
  return AIRail.BuildRailDepot(candidate, anchor);
}

// En placement par phases, ne pas refaire un parcours par site apres un veto.
function OpexSecondDepotCandidate(tile)
{
  return !this.OpexDepotPlacement.refused && ::OpexRailDepotCandidateSafe(tile);
}

/* La rame s'achete en A1. Les signaux et l'annulation ne doivent jamais
 * traiter A1 comme un depot neuf de la seconde voie. */
function OpexSecondDepotSignals(planA, planB, tiles, depot)
{
  return ::OpexPlaceJoinSignals(planA, planB, tiles, null);
}

function OpexSecondDepotRollback(tiles, planA, planB, depot, vehicles, site)
{
  ::OpexRollback(tiles, planA, planB, null, vehicles, site);
}

function OpexSecondDepotSelect(tiles, forbidden, opt = null)
{
  local site = {
    build = ::OpexBuildDepot,
    OpexDepotPlacement = { a = this.prep.stationIdA, b = this.prep.stationIdB,
                          refused = false, BuildRailDepot = OpexSecondDepotBuild },
    OpexRailDepotCandidateSafe = OpexSecondDepotCandidate
  };
  local depot = site.build(tiles, forbidden, opt);
  // Conserver DEPOTFAIL en cas d'echec de chantier sans veto de connectivite.
  if (depot != null || !site.OpexDepotPlacement.refused) return depot;
  local first = ("depot" in this.line) ? this.line.depot : null;
  if (first == null || !AIMap.IsValidTile(first) || !AIRail.IsRailDepotTile(first)
      || !AICompany.IsMine(AITile.GetOwner(first))
      || !OpexSecondDepotReaches(first, AIRail.GetRailDepotFrontTile(first),
                                this.prep.stationIdA, this.prep.stationIdB)) return null;
  if (DECISION_LOG) OpexDecide("RAIL_SECOND_DEPOT", "action=reuse line=" + this.line.lineId + " depot=" + first);
  this.reuse = true;
  // Seulement pour cette requete, sans depot B2, intermediaire ou log A2.
  this.rawset("RAIL_DEPOT_PLACE", 0);
  this.rawset("OpexPlaceJoinSignals", OpexSecondDepotSignals);
  this.rawset("OpexRollback", OpexSecondDepotRollback);
  return first;
}

OpexOriginalUpgradeAfterSearch <- OpexExecuteUpgradeAfterSearch;
function OpexSecondDepotUpgrade(catalog, budget, line, search, prep)
{
  /* Les appels de methode conservent leur receveur pendant les suspensions
   * NoAI. Les surcharges restent locales a cet achat, sans .call ni echange
   * temporaire d'une fonction globale. */
  local request = {
    execute = OpexOriginalUpgradeAfterSearch,
    line = line, prep = prep, reuse = false,
    OpexBuildDepot = OpexSecondDepotSelect
  };
  local result = request.execute(catalog, budget, line, search, prep);
  if (request.reuse && result.ok) {
    result.depot2 = null;
    result.platformA2.reuseFirstDepot <- true;
    OpexDropFleetProjection(this, line);
  }
  return result;
}
OpexExecuteUpgradeAfterSearch = OpexSecondDepotUpgrade;

/* Sinon un seul doublement sans A2 invaliderait la preuve d'isolement
 * de toutes les autres lignes. Pour un repli atteste, le seul depot a
 * verifier est A1. Garder les controles des deux quais et ne modifier
 * ni la ligne ni les anciens doubles dont le depot a disparu. */
OpexOriginalSecondaryDisjoint <- OpexRSSecondaryDisjoint;
function OpexSecondDepotDisjoint(other, used, reach)
{
  if (("depot2" in other) && other.depot2 == null && ("depot" in other)
      && ("platformA2" in other) && typeof other.platformA2 == "table"
      && ("reuseFirstDepot" in other.platformA2) && other.platformA2.reuseFirstDepot) {
    other = clone other;
    other.depot2 = other.depot;
  }
  return OpexOriginalSecondaryDisjoint(other, used, reach);
}
OpexRSSecondaryDisjoint = OpexSecondDepotDisjoint;
