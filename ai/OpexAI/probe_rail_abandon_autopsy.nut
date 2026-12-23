// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V307 : autopsie des abandons rail (bit de probes V307_ABND_AUTOPSY). La sonde de longs
 * traces v307_long_probe et les sites v307_sites ont ete retires (PUB-25, 04/12/2026). */

const RAIL_AUTOPSY_PROBE_ITERS = 20000;

/* Octants numerotes E, SE, S, SW, W, NW, N, NE (masque de 8 bits).
 * Une tuile au centre n'indique aucune direction. */
function OpexRailAutopsyOctant(dx, dy)
{
  if (dx == 0 && dy == 0) return -1;
  local ax = abs(dx), ay = abs(dy);
  if (ax > 2 * ay) return dx > 0 ? 0 : 4;
  if (ay > 2 * ax) return dy > 0 ? 2 : 6;
  if (dx > 0) return dy > 0 ? 1 : 7;
  return dy > 0 ? 3 : 5;
}

/* Dans le carre 7x7 autour du lead (sortie du quai), categories disjointes.
 * L'ordre rail > eau > maison > relief > libre rend les sommes comparables.
 * Les routes/industries et objets occupes non constructibles vont dans other. */
function OpexRailAutopsyTileClass(tile)
{
  if (AIRail.IsRailTile(tile) || AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile))
    return AICompany.IsMine(AITile.GetOwner(tile)) ? 0 : 1;
  if (AITile.IsWaterTile(tile)) return 2;
  if (AITile.IsHouseTile(tile)) return 3;
  if (AITile.GetSlope(tile) != AITile.SLOPE_FLAT) return 4;
  if (AITile.IsBuildable(tile)) return 5;
  return 6;
}

/* Explorateur approximatif : 8 rayons, pas de recherche de quais ni de couverture cargo.
 * Un autre octant libre signifie terrain plat disponible, pas un quai constructible. */
function OpexRailAutopsyEndpointScout(center)
{
  local dirs = [[1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0], [-1, -1], [0, -1], [1, -1]];
  local cx = AIMap.GetTileX(center), cy = AIMap.GetTileY(center);
  local mx = AIMap.GetMapSizeX(), my = AIMap.GetMapSizeY();
  local mask = 0;
  for (local k = 0; k < 8; k++) {
    for (local radius = 4; radius <= STATION_SEARCH_RADIUS; radius += 4) {
      local x = cx + dirs[k][0] * radius, y = cy + dirs[k][1] * radius;
      if (x < 1 || y < 1 || x >= mx - 1 || y >= my - 1) continue;
      local tile = AIMap.GetTileIndex(x, y);
      if (AITile.IsBuildable(tile) && AITile.GetSlope(tile) == AITile.SLOPE_FLAT) {
        mask = mask | (1 << k);
        break;
      }
    }
  }
  return mask;
}

function OpexRailAutopsyCountOctants(mask)
{
  local count = 0;
  for (local k = 0; k < 8; k++) if ((mask & (1 << k)) != 0) count++;
  return count;
}

function OpexRailAutopsyInspectEnd(head, side, center, plans)
{
  local sums = [0, 0, 0, 0, 0, 0, 0];
  local mins = [49, 49, 49, 49, 49, 49, 49];
  local maxDist = 0, octMask = 0, scanned = 0;
  local mx = AIMap.GetMapSizeX(), my = AIMap.GetMapSizeY();
  foreach (p in plans) {
    local d = AIMap.DistanceManhattan(p.anchor, center);
    if (d > maxDist) maxDist = d;
    local dx = AIMap.GetTileX(p.anchor) - AIMap.GetTileX(center);
    local dy = AIMap.GetTileY(p.anchor) - AIMap.GetTileY(center);
    if (dx == 0 && dy == 0) {
      dx = AIMap.GetTileX(p.lead) - AIMap.GetTileX(center);
      dy = AIMap.GetTileY(p.lead) - AIMap.GetTileY(center);
    }
    local oct = OpexRailAutopsyOctant(dx, dy);
    if (oct >= 0) octMask = octMask | (1 << oct);
    local counts = [0, 0, 0, 0, 0, 0, 0];
    local x0 = AIMap.GetTileX(p.lead), y0 = AIMap.GetTileY(p.lead);
    for (local ox = -3; ox <= 3; ox++) {
      local x = x0 + ox;
      if (x < 1 || x >= mx - 1) continue;
      for (local oy = -3; oy <= 3; oy++) {
        local y = y0 + oy;
        if (y < 1 || y >= my - 1) continue;
        counts[OpexRailAutopsyTileClass(AIMap.GetTileIndex(x, y))]++;
      }
    }
    for (local k = 0; k < 7; k++) {
      sums[k] += counts[k];
      if (counts[k] < mins[k]) mins[k] = counts[k];
    }
    scanned++;
  }
  if (scanned == 0) for (local k = 0; k < 7; k++) mins[k] = 0;
  local scoutMask = OpexRailAutopsyEndpointScout(center);
  local otherMask = scoutMask & (255 ^ octMask);
  local names = ["own", "rival", "water", "house", "slope", "free", "other"];
  local values = "";
  for (local k = 0; k < 7; k++) values += " " + names[k] + "_sum=" + sums[k] + " " + names[k] + "_min=" + mins[k];
  OpexDecide("V307_ENDPOINT", head + " side=" + side + " center=" + center
      + " plans=" + scanned + " maxdist=" + maxDist + " oct_mask=" + octMask
      + " oct_n=" + OpexRailAutopsyCountOctants(octMask) + " scout_mask=" + scoutMask
      + " other_mask=" + otherMask + " other_n=" + OpexRailAutopsyCountOctants(otherMask) + values);
}

function OpexRailAutopsyInspectPair(head, centerA, centerB, plansA, plansB)
{
  OpexRailAutopsyInspectEnd(head, "A", centerA, plansA);
  OpexRailAutopsyInspectEnd(head, "B", centerB, plansB);
}

/* V307 autopsie : apres un ABND de production (recherche primaire), deux A* frais non segmentes,
 * bloquants, de V307_ITERS iterations, avec les memes quais, interdictions, poids et moteur :
 * aller (A -> B) et inverse (B -> A). null = file ouverte videe, but prouve inaccessible avec ces
 * contraintes ; false = budget epuise ; sinon trace trouve (le plafond de production manquait). */
function OpexRailAutopsySingleSearch(plansFrom, plansTo, ignored, weight, outwardSide, engine)
{
  local mark = OpexOpsMeasureBegin();
  local date0 = AIDate.GetCurrentDate();
  local pf = OpexCreateRailPathfinder(plansFrom, plansTo, ignored, weight, outwardSide, null, engine);
  if (pf == null) return "out=NOPLAN iters=0 ops=0 days=0 len=-1";
  local res = pf.FindPath(RAIL_AUTOPSY_PROBE_ITERS);
  local out = res == null ? "NOPA" : (res == false ? "CAP" : "OK");
  local len = -1;
  if (out == "OK") len = OpexPathTiles(res).len();
  return "out=" + out + " iters=" + pf.LastConsumed() + " ops=" + OpexOpsMeasureEnd(mark)
      + " days=" + (AIDate.GetCurrentDate() - date0) + " len=" + len;
}

function OpexRailAbandonAutopsy(state)
{
  local plan = state.plan, cand = state.candidate;
  if (plan == null || cand == null || plan.plansA == null || plan.plansB == null) return;
  local seg = ("segmented" in state) ? state.segmented : null;
  local ignored = ("clearanceTiles" in state) ? state.clearanceTiles : null;
  local outward = (seg != null && ("outwardSide" in seg)) ? seg.outwardSide : null;
  local engine = (seg != null && ("engine" in seg)) ? seg.engine : null;
  local joinB = ("joinEnd" in cand) && cand.joinEnd == "B";
  local joined = ("joinStationId" in cand) && cand.joinStationId != null && cand.joinStationId >= 0;
  local head = "src=" + cand.src + " dst=" + cand.dst + " dist=" + (("distance" in cand) ? cand.distance : -1)
      + " kind=" + cand.kind + " join=" + (joined ? (joinB ? "B" : "A") : "none")
      + " shared=" + ((("shared_dest" in cand) && cand.shared_dest) ? 1 : 0)
      + " na=" + plan.plansA.len() + " nb=" + plan.plansB.len()
      + " ignored=" + (ignored == null ? 0 : ignored.len()) + " spent=" + state.spent;
  OpexRailAutopsyInspectPair("event=autopsy arm=autopsy " + head, cand.src, cand.dst, plan.plansA, plan.plansB);
  OpexDecide("V307_AUTOPSY", head + " dir=fwd " + OpexRailAutopsySingleSearch(plan.plansA, plan.plansB, ignored, state.weight, outward, engine));
  OpexDecide("V307_AUTOPSY", head + " dir=rev " + OpexRailAutopsySingleSearch(plan.plansB, plan.plansA, ignored, state.weight, null, engine));
}
