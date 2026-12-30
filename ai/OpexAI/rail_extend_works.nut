// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_extend_resume bit 2 (defaut 0) : le chantier d'un evitement de plus s'ouvre des que sa place est libre.
 * OpexRailServiceRatingTickDirect garde une rame au depot tant que les autres rames de la ligne ne sont pas
 * arretees ensemble en gare ou au depot, puis annule (extend_traffic) : avec deux autres rames, la moitie des
 * chantiers est perdue ; avec trois, pres des deux tiers. Or le jeu ne refuse une aiguille que sous une rame,
 * et une rame dont un signal neuf coupe la reservation reprend aussitot son chemin, par l'une ou l'autre voie.
 * Seules comptent donc les rames qui peuvent etre sur le chantier avant la fin des travaux : longueur de la
 * rame, plus sa course d'une journee a pleine vitesse (0.036 case par jour et par km/h). Les travaux prennent
 * une commande, donc un tick, par piece et par signal, et une journee compte 74 ticks. */
function OpexRailGrowTrafficNearby(line)
{
  local plan = RAIL_SERVICE_RATING_HOLD.owner._trainGrowthState.pending.loopPlan;
  local works = {}, near = [];
  foreach (piece in plan.pieces) works.rawset(piece.cur, true);
  foreach (train in OpexRailLoopLiveVehicles(line)) {
    local reach = AIVehicle.GetLength(train) / 16.0 + 0.036 * AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(train));
    local at = AIVehicle.GetLocation(train);
    local far = -1;  // dans un ouvrage, le jeu ne donne que le bout d'entree
    if (AIBridge.IsBridgeTile(at)) far = AIBridge.GetOtherBridgeEnd(at);
    else if (AITunnel.IsTunnelTile(at)) far = AITunnel.GetOtherTunnelEnd(at);
    foreach (span in plan.spans) {
      /* plan.spans tient aussi les evitements deja en service. */
      if (!(span[0] in works) || (OpexRailExtendDistance(at, span) > reach
          && (far < 0 || OpexRailExtendDistance(far, span) > reach))) continue;
      near.append(train);
      break;
    }
  }
  return near;
}

/* Cases de la tuile au rectangle qui joint les deux aiguilles : la voie en service passe entre elles, et
 * un trajet sur rails n'est jamais plus court que cette distance. */
function OpexRailExtendDistance(tile, span)
{
  local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile), out = 0;
  foreach (side in [[x, AIMap.GetTileX(span[0]), AIMap.GetTileX(span[1])],
                    [y, AIMap.GetTileY(span[0]), AIMap.GetTileY(span[1])]]) {
    local low = min(side[1], side[2]), high = max(side[1], side[2]);
    if (side[0] < low) out += low - side[0];
    if (side[0] > high) out += side[0] - high;
  }
  return out;
}

::OpexRailGrowTraffic = OpexRailGrowTrafficNearby;
