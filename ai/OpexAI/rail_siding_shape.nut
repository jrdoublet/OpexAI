// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Evitements de forme libre (ancien rail_siding_shape, 08/12 ; niveau 2, reprise
 * par tranches au premier evitement, voir OpexRSShapeResume en fin de fichier,
 * fige le 20/12 au retrait du reglage, lot 15).
 * Un joueur humain pose un evitement en courbe ou en diagonale sans effort ;
 * le planificateur classique (retire le 20/12) exigeait au contraire
 * une voie principale droite dans l'axe aux deux aiguilles. Ici :
 *  - aiguille : case de voie principale simple (une piece, sans signal), la
 *    piece d'embranchement partage le bord exterieur de la piece principale,
 *    pas de 90 degres sur l'itineraire joint ; BuildRailTrack en AITestMode
 *    decide (OpexRSRailOps) ;
 *  - forme : evitement classique si l'axe est droit aux aiguilles, sinon
 *    translations de la voie principale (8 vecteurs, ecart 1 puis 2, cases
 *    neuves seulement), puis A* (OpexRSLoopPath) si aucune ne passe ;
 *  - place : comptee en pas de deplacement, avec la marge du classique.
 * Chaque refus restant porte un motif nomme (rejects), journalise par
 * l'appelant. Ni demolition ni terrassement ; gardes existantes seulement
 * (60000 opcodes, 192 fenetres, 256 tests natifs, A* 48/160/4000). */

/* Pas de deplacement d'un train sur la case tile, entre prev et next.
 * OpenTTD : une case fait TILE_SIZE = 16 unites de position ; sur une piece
 * droite le train avance d'une unite par pas (16 pas, GetAdvanceDistance()
 * = 192 dans l'axe), sur une piece de coin il va en diagonale du milieu d'un
 * bord au milieu du bord voisin, une unite en x ET en y par pas (8 pas,
 * GetAdvanceDistance() = 256). Les vehicules d'une rame se suivent a un nombre
 * de pas egal a leur longueur : AIVehicle.GetLength est en 1/16 de case
 * (VEHICLE_LENGTH = 8, un wagon standard = une demi-case). Une rame de L16
 * occupe donc L16 pas, quelle que soit la forme. Tete de pont ou de tunnel
 * (case voisine non adjacente dans la trace) : traversee droite, 16 pas. */
function OpexSidingShapeTileSteps(prev, tile, next)
{
  if (AIMap.DistanceManhattan(prev, tile) != 1 || AIMap.DistanceManhattan(tile, next) != 1) return 16;
  local bit = OpexSidingBit(prev, tile, next);
  if (bit == AIRail.RAILTRACK_NE_SW || bit == AIRail.RAILTRACK_NW_SE) return 16;
  return 8;
}

/* Pas de path[from .. to] (1 <= from, to <= len - 2), cases cachees d'un pont
 * ou d'un tunnel comprises : 16 pas par case entre les deux tetes. */
function OpexSidingShapeSteps(path, from, to)
{
  local steps = 0;
  for (local i = from; i <= to; i++) {
    steps += OpexSidingShapeTileSteps(path[i - 1], path[i], path[i + 1]);
    if (i < to) steps += 16 * (AIMap.DistanceManhattan(path[i], path[i + 1]) - 1);
  }
  return steps;
}

/* Plus petit last <= maxLast tel que route[first + 1 .. last - 2] compte
 * need pas ; -1 sinon. Sur une voie droite : last = first + length + 4, la
 * fenetre du classique. */
function OpexSidingShapeLast(route, first, need, maxLast)
{
  local steps = 0;
  for (local j = first + 1; j + 2 <= maxLast; j++) {
    steps += OpexSidingShapeTileSteps(route[j - 1], route[j], route[j + 1]);
    if (steps >= need) return j + 2;
    steps += 16 * (AIMap.DistanceManhattan(route[j], route[j + 1]) - 1);
  }
  return -1;
}

/* Voie principale a une aiguille en pointe (OpexRailGrowTraceTrack, mainAtSwitch)
 * la suite absente des embranchements connus si exactement une y figure,
 * sinon la suite droite du traceur. */
function OpexSidingShapeMainOf(branches, firstRouteTile, secondRouteTile, straight)
{
  local in1 = false, in2 = false;
  foreach (tile in branches) {
    if (tile == firstRouteTile) in1 = true;
    if (tile == secondRouteTile) in2 = true;
  }
  if (in1 && !in2) return secondRouteTile;
  if (in2 && !in1) return firstRouteTile;
  return straight;
}

/* Caches de terrain du seul appel de planification (AITestMode). */
function OpexSidingShapeSite(budget, tile)
{
  if (!("railCache" in budget)) budget.railCache <- {};
  if (!(tile in budget.railCache)) budget.railCache.rawset(tile, OpexSidingRailSite(tile));
  return budget.railCache[tile];
}

function OpexSidingShapePlainAt(budget, tile)
{
  if (!("plainCache" in budget)) budget.plainCache <- {};
  if (!(tile in budget.plainCache)) budget.plainCache.rawset(tile, OpexSidingPlain(tile));
  return budget.plainCache[tile];
}

/* Signal sur la case d'aiguille : la piece d'embranchement y serait refusee
 * (seules X et Y se combinent sur une case signalee). */
function OpexSidingShapeSignalled(route, i)
{
  return AIRail.GetSignalType(route[i], route[i - 1]) != AIRail.SIGNALTYPE_NONE
      || AIRail.GetSignalType(route[i], route[i + 1]) != AIRail.SIGNALTYPE_NONE;
}

/* Cases neuves d'un chemin (sans les deux cases de chaque bout) hors des
 * evitements deja retenus dans le meme plan. */
function OpexSidingShapeFree(path, reserved)
{
  for (local i = 2; i + 2 < path.len(); i++) if (path[i] in reserved) return false;
  return true;
}

function OpexSidingShapeVec(from, to)
{
  return (AIMap.GetTileX(to) - AIMap.GetTileX(from)) + ":" + (AIMap.GetTileY(to) - AIMap.GetTileY(from));
}

/* straight : pieces interieures toutes droites ; diag : toutes en coin ;
 * mixed sinon. Les deux pieces de chaque bout (aiguille et raccord) sont
 * exclues : elles tournent toujours. */
function OpexSidingShapeKind(path)
{
  local straight = 0, corner = 0;
  for (local i = 3; i + 3 < path.len(); i++) {
    local bit = OpexSidingBit(path[i - 1], path[i], path[i + 1]);
    if (bit == AIRail.RAILTRACK_NE_SW || bit == AIRail.RAILTRACK_NW_SE) straight++;
    else corner++;
  }
  if (corner == 0) return "straight";
  if (straight == 0) return "diag";
  return "mixed";
}

/* Signal PBS lateral a path[k], face a path[k + 1] : la rame B->A attend sur
 * path[k + 1 .. len - 3], hors de l'aiguille path[len - 2]. Bornes de
 * OpexRSLoopAt : k >= 3 et k + 4 < len. Premiere piece droite qui laisse
 * need pas, sinon premiere piece simple (un coin porte aussi un signal) ;
 * la place ne fait que baisser quand k monte. Rend k, -1 (place) ou -2
 * (aucune piece). */
function OpexSidingShapeSidePBS(path, need)
{
  local len = path.len(), any = -1, roomOK = false;
  local room = OpexSidingShapeSteps(path, 4, len - 3);
  for (local k = 3; k + 4 < len; k++) {
    if (room < need) break;
    roomOK = true;
    local bit = OpexSidingBit(path[k - 1], path[k], path[k + 1]);
    if (bit != 0) {
      if (path[k] - path[k - 1] == path[k + 1] - path[k]) return k;
      if (any < 0) any = k;
    }
    room -= OpexSidingShapeTileSteps(path[k], path[k + 1], path[k + 2])
        + 16 * (AIMap.DistanceManhattan(path[k + 1], path[k + 2]) - 1);
  }
  if (any >= 0) return any;
  return roomOK ? -2 : -1;
}

/* Candidats d'embranchement a l'aiguille sw : voisin libre autre que les deux
 * cases principales, dont la piece (outer -> sw -> x) partage le bord exterieur
 * de la piece principale. far -> outer -> sw -> x sans 90 degres. */
function OpexSidingShapeTurnouts(far, outer, sw, inner, offsets, reserved, budget)
{
  local out = { tiles = [], site = false };
  foreach (off in offsets) {
    local x = sw + off;
    if (x == outer || x == inner || !AIMap.IsValidTile(x) || AIMap.DistanceManhattan(sw, x) != 1) continue;
    if ((x in reserved) || !OpexSidingShapeSite(budget, x)) continue;
    out.site = true;
    if (OpexSidingPathHasNoSharpTurn([far, outer, sw, x])) out.tiles.append(x);
  }
  return out;
}

/* Bouts d'une translation de decalage s = g x v : [x, index] avec x le
 * candidat d'aiguille et index la case principale translatee qui le touche
 * (g = 1 : x lui-meme ; g = 2 : un voisin de x). */
function OpexSidingShapeHeads(tiles, sw, s, g, at, offsets)
{
  local heads = [];
  foreach (x in tiles) {
    if (g == 1) {
      if ((x - s) in at) heads.append([x, at[x - s]]);
      continue;
    }
    foreach (off in offsets) {
      local q = x + off;
      if (q == sw || AIMap.DistanceManhattan(x, q) != 1) continue;
      if ((q - s) in at) heads.append([x, at[q - s]]);
    }
  }
  return heads;
}

/* Ordre de construction du classique (OpexRSLoopAt) : evitement isole
 * d'abord, puis aiguille aval, puis aiguille amont ; signaux PBS a sens
 * unique, principal a route[last - 1] face a route[last - 2] (A->B), lateral
 * a path[k] face a path[k + 1] (B->A). Pas de depot d'evitement : le depot
 * d'origine sert (depotProof). */
function OpexSidingShapeLoop(route, first, last, length, path, ops, k, gap)
{
  local firstSwitch = ops.remove(0);
  local lastSwitch = ops.remove(ops.len() - 1);
  ops.append(lastSwitch);
  ops.append(firstSwitch);
  return { first = first, last = last, path = path, ops = ops, lateral = path[2] - route[first], gap = gap,
    span = last - (first + length + 4), depot = null,
    signals = [
      { kind = "signal", tile = route[last - 1], front = route[last - 2], type = AIRail.SIGNALTYPE_PBS_ONEWAY },
      { kind = "signal", tile = path[k], front = path[k + 1], type = AIRail.SIGNALTYPE_PBS_ONEWAY }
    ] };
}

/* Une translation : route[a .. b] + s entre les aiguilles, avec n et m en plus
 * quand g = 2. Rend { loop, k } ou { rank, reason } (motif le plus profond). */
function OpexSidingShapeShift(route, first, last, length, need, at, memo, g, v, dist, head, tail, reserved, budget)
{
  local n = head[0], a = head[1], m = tail[0], b = tail[1];
  if (a > b) return { rank = 1, reason = "SHIFT_NO_JOIN" };
  local s = g * v;
  local key = g + ":" + v;
  if (!(key in memo)) memo.rawset(key, {});
  local causes = memo[key];
  for (local j = a; j <= b; j++) {
    if (!(j in causes)) {
      local t = route[j] + s, cause = "";
      if (!AIMap.IsValidTile(t) || AIMap.DistanceManhattan(route[j], t) != g * dist) cause = "SHIFT_TERRAIN";
      else if (t in at) cause = "SHIFT_SHARED";
      else if (t in reserved) cause = "SHIFT_RESERVED";
      else if (!OpexSidingShapeSite(budget, t)) cause = "SHIFT_TERRAIN";
      causes.rawset(j, cause);
    }
    if (causes[j] != "") return { rank = 2, reason = causes[j] };
    /* Pont ou tunnel de la voie principale : pas de translation possible. */
    if (j < b && AIMap.DistanceManhattan(route[j], route[j + 1]) != 1)
      return { rank = 2, reason = "SHIFT_STRUCTURE" };
  }
  if (n == m) return { rank = 3, reason = "SHIFT_SELF_OVERLAP" };
  if (g > 1) {
    foreach (x in [n, m])
      if (((x - s) in at) && at[x - s] >= a && at[x - s] <= b) return { rank = 3, reason = "SHIFT_SELF_OVERLAP" };
  }
  local path = [route[first - 1], route[first]];
  if (g > 1) path.append(n);
  for (local j = a; j <= b; j++) path.append(route[j] + s);
  if (g > 1) path.append(m);
  path.append(route[last]);
  path.append(route[last + 1]);
  local joined = [route[first - 2]];
  foreach (t in path) joined.append(t);
  joined.append(route[last + 2]);
  if (!OpexSidingPathHasNoSharpTurn(joined)) return { rank = 4, reason = "SHIFT_90" };
  local k = OpexSidingShapeSidePBS(path, need);
  if (k < 0) return { rank = 5, reason = k == -1 ? "ROOM_SIDING" : "SIDE_PBS_PREFLIGHT" };
  local ops = OpexSidingRailOps(path, 1, path.len() - 2, budget);
  if (ops == null) return { rank = 6, reason = budget.tests >= 256 ? "TESTS_EXHAUSTED" : "SHIFT_RAILOPS" };
  if (ops.len() < 3 || ops[0].tile != route[first] || ops[ops.len() - 1].tile != route[last])
    return { rank = 7, reason = "SWITCH_OP_MISMATCH" };
  return { loop = OpexSidingShapeLoop(route, first, last, length, path, ops, k, g), k = k };
}

/* Translations d'une fenetre : ecart 1 puis 2, vecteurs dans l'axe puis en
 * diagonale. Un seul motif par fenetre : le plus profond atteint. */
function OpexSidingShapeShifts(route, first, last, length, need, starts, ends, vectors, dists, offsets, reserved, rejects, budget)
{
  local at = {};
  for (local j = first - 1; j <= last + 1; j++) at.rawset(route[j], j);
  local memo = {};
  local deep = 1, reason = "SHIFT_NO_JOIN";
  foreach (g in [1, 2]) {
    foreach (i, v in vectors) {
      if (OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS) return OpexSidingLoopReject(rejects, "PATH_BUDGET_EXHAUSTED");
      local s = g * v;
      local heads = OpexSidingShapeHeads(starts, route[first], s, g, at, offsets);
      if (heads.len() == 0) continue;
      local tails = OpexSidingShapeHeads(ends, route[last], s, g, at, offsets);
      foreach (head in heads) {
        if (OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS) return OpexSidingLoopReject(rejects, "PATH_BUDGET_EXHAUSTED");
        foreach (tail in tails) {
          local r = OpexSidingShapeShift(route, first, last, length, need, at, memo, g, v, dists[i], head, tail, reserved, budget);
          if ("loop" in r) {
            r.vector <- OpexSidingShapeVec(route[head[1]], route[head[1]] + v);
            r.gap <- g;
            return r;
          }
          if (r.rank > deep) { deep = r.rank; reason = r.reason; }
        }
      }
    }
  }
  return OpexSidingLoopReject(rejects, reason);
}

/* Chemin rendu par OpexRSLoopPath : memes controles que les translations. */
function OpexSidingShapeAstarLoop(route, first, last, length, need, found, reserved, rejects)
{
  local path = found.path, ops = found.ops, len = found.path.len();
  if (len < 4 || path[0] != route[first - 1] || path[1] != route[first]
      || path[len - 2] != route[last] || path[len - 1] != route[last + 1])
    return OpexSidingLoopReject(rejects, "SWITCH_ROUTE_MISMATCH");
  if (!OpexSidingShapeFree(path, reserved)) return OpexSidingLoopReject(rejects, "ASTAR_RESERVED");
  local joined = [route[first - 2]];
  foreach (t in path) joined.append(t);
  joined.append(route[last + 2]);
  if (!OpexSidingPathHasNoSharpTurn(joined)) return OpexSidingLoopReject(rejects, "ASTAR_90");
  local k = OpexSidingShapeSidePBS(path, need);
  if (k < 0) return OpexSidingLoopReject(rejects, k == -1 ? "ROOM_SIDING" : "SIDE_PBS_PREFLIGHT");
  if (ops.len() < 3 || ops[0].tile != route[first] || ops[ops.len() - 1].tile != route[last])
    return OpexSidingLoopReject(rejects, "SWITCH_OP_MISMATCH");
  return { loop = OpexSidingShapeLoop(route, first, last, length, path, ops, k, 0), k = k };
}

/* Assemblage du plan d'evitement avec les elements du plan classique et deux champs supplementaires,
 * branches (pieces d'embranchement, pour OpexRailGrowTraceTrack) et shapeLog (journal,
 * retire du plan avant toute sauvegarde par OpexRailDensifyBegin). */
function OpexSidingShapePlan(line, route, length, loop, via, fields, stats)
{
  local pieces = [], quote = 0, pieceQuote = 0;
  // Only the passenger service proxy requests a saved price per command.
  local itemized = "paxItemized" in line;
  foreach (op in loop.ops) {
    quote += op.quote;
    if (op.kind == "depot") continue;
    if ((RAIL_DEPOT_PLACE & 4) != 0 && loop.depot != null && op.tile == loop.depot.front
        && (op.next == loop.depot.tile || op.prev == loop.depot.tile)) continue;
    pieceQuote += op.quote;
    pieces.append({ prev = op.prev, cur = op.tile, next = op.next, before = op.before });
    if (itemized) pieces.top().quote <- op.quote;
  }
  foreach (signal in loop.signals) {
    signal.before <- AIRail.GetSignalType(signal.tile, signal.front);
    local price = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_SIGNAL);
    if (itemized) signal.rawset("quote", price);
    quote += price;
  }
  local resPlan = { pieces = pieces, signals = loop.signals, quote = quote, started = false, ready = false };
  if ((RAIL_DEPOT_PLACE & 4) != 0 && loop.depot != null && ("prev" in loop.depot)) {
    local rIdx = ("routeIndex" in loop.depot) ? loop.depot.routeIndex : -1;
    local rLast = route.len() - 1;
    local distP = rIdx >= 0 ? (rIdx <= rLast - rIdx ? rIdx : rLast - rIdx) : -1;
    resPlan.sidingDepot <- {
      tile = loop.depot.tile, front = loop.depot.front,
      prev = loop.depot.prev, next = loop.depot.next,
      index = rIdx, distPlatform = distP,
      clearance = OpexRailDepotThroatClearance(line.platformLength, false)
    };
  }
  resPlan.clearTiles <- length;
  local path = loop.path;
  local shape = OpexSidingShapeKind(path);
  resPlan.branches <- [path[2], path[path.len() - 3]];
  /* at : tuile du milieu de la voie laterale, pour retrouver l'evitement
   * dans une sauvegarde (captures). */
  resPlan.shapeLog <- "shape=" + shape + " at=" + path[path.len() / 2] + " " + fields;
  if ("reserved" in stats) {
    foreach (tile in path) stats.reserved.rawset(tile, true);
    if (loop.depot != null) stats.reserved.rawset(loop.depot.tile, true);
  }
  return { plan = resPlan, first = loop.first, last = loop.last, loop = loop, pieceQuote = pieceQuote,
           via = via, shape = shape };
}

function OpexSidingShapeAccept(line, route, length, loop, k, via, vector, gap, astarOps, stats)
{
  local path = loop.path;
  local fields = "via=" + via + " vector=" + vector + " gap=" + gap
      + " steps_main=" + OpexSidingShapeSteps(route, loop.first + 1, loop.last - 2)
      + " steps_siding=" + OpexSidingShapeSteps(path, k + 1, path.len() - 3) + " astar_ops=" + astarOps;
  return OpexSidingShapePlan(line, route, length, loop, via, fields, stats);
}

/* Fenetres de l'ancien planificateur classique (memes rangs, memes gardes),
 * formes libres. Place : celle du classique (last = first + length + 4,
 * soit length + 2 cases droites route[first + 1 .. last - 2] devant le signal
 * principal), comptee en pas : need = 16 x (length + 2), la meme exigence
 * cote evitement. stats.maxLast (extension : e - 3) borne la fenetre ;
 * stats.reserved (extension) tient les cases des evitements deja retenus. */
function OpexSidingShapeWindow(line, route, length, minFirst, maxFirst, rejects, budget, stats)
{
  local count = maxFirst - minFirst + 1;
  if (count <= 0) return null;
  local w = AIMap.GetMapSizeX();
  local need = 16 * (length + 2);
  local maxLast = ("maxLast" in stats) ? stats.maxLast : maxFirst + length + 4;
  if (maxLast > route.len() - 3) maxLast = route.len() - 3;
  local reserved = ("reserved" in stats) ? stats.reserved : {};
  local offsets = [1, -1, w, -w];
  /* Vecteurs unitaires dans l'axe puis en diagonale ; dists : leur longueur
   * de Manhattan (controle de bord de carte de la translation). */
  local vectors = [1, -1, w, -w, w + 1, -w - 1, w - 1, 1 - w];
  local dists = [1, 1, 1, 1, 2, 2, 2, 2];
  local kept = [];
  local visits = min(count, 192);
  for (local i = 0; i < visits && OpexOpsMeasureEnd(budget.mark) < SIDING_TOTAL_OPS && budget.tests < 256; i++) {
    local first = OpexSidingShapeFirst(minFirst, count, visits, i);
    if (first < 2) continue;
    stats.seen++;
    local last = OpexSidingShapeLast(route, first, need, maxLast);
    if (last < 0) { OpexSidingLoopReject(rejects, "ROOM_MAIN"); continue; }
    local simple = true;
    foreach (j in [first - 1, first, first + 1, last - 1, last, last + 1]) {
      if (!OpexSidingShapePlainAt(budget, route[j]) || OpexTileTrackCount(route[j]) != 1
          || AIMap.DistanceManhattan(route[j - 1], route[j]) != 1) { simple = false; break; }
    }
    if (!simple) { OpexSidingLoopReject(rejects, "MAIN_NOT_SIMPLE_FLAT"); continue; }
    if (OpexSidingShapeSignalled(route, first) || OpexSidingShapeSignalled(route, last)) {
      OpexSidingLoopReject(rejects, "SWITCH_SIGNAL");
      continue;
    }
    /* Bouclier : AIAccounting compte aussi le cout simule de l'AITestMode. */
    local shield = AIAccounting();
    local pbs = OpexSidingExistingPathSignalsReady(route, last - 1, last - 2, AIRail.SIGNALTYPE_PBS_ONEWAY);
    shield = null;
    if (!pbs) { OpexSidingLoopReject(rejects, "MAIN_PBS_PREFLIGHT"); continue; }
    /* Axe droit aux deux aiguilles : evitement classique d'abord. */
    local d = route[first + 1] - route[first];
    if ((abs(d) == 1 || abs(d) == w) && route[first] - route[first - 1] == d && route[last + 1] - route[last] == d) {
      foreach (side in [1, -1]) {
        local lateral = side * (abs(d) == 1 ? w : 1);
        local path = OpexSidingLoopDirectPath(route, first, last, lateral, 1, budget);
        if (path == null) { stats.blocked++; continue; }
        if (!OpexSidingShapeFree(path, reserved)) { OpexSidingLoopReject(rejects, "DIRECT_RESERVED"); continue; }
        local loop = OpexSidingLoopAt(route, first, length, side, rejects, line.depot, 1, last - (first + length + 4),
            budget, true, path);
        if (loop == null) continue;
        local k = -1;
        foreach (j, tile in loop.path) {
          if (tile == loop.signals[1].tile) { k = j; break; }
        }
        if (k < 0 || OpexSidingShapeSteps(loop.path, k + 1, loop.path.len() - 3) < need) {
          OpexSidingLoopReject(rejects, "ROOM_SIDING");
          continue;
        }
        return OpexSidingShapeAccept(line, route, length, loop, k, "direct",
            OpexSidingShapeVec(route[first], route[first] + lateral), 1, 0, stats);
      }
    } else {
      stats.bent++;
    }
    local starts = OpexSidingShapeTurnouts(route[first - 2], route[first - 1], route[first], route[first + 1],
        offsets, reserved, budget);
    local ends = OpexSidingShapeTurnouts(route[last + 2], route[last + 1], route[last], route[last - 1],
        offsets, reserved, budget);
    if (!starts.site || !ends.site) { OpexSidingLoopReject(rejects, "SWITCH_SIDE_OCCUPIED"); continue; }
    if (starts.tiles.len() == 0 || ends.tiles.len() == 0) { OpexSidingLoopReject(rejects, "SWITCH_OUTER_90"); continue; }
    local found = OpexSidingShapeShifts(route, first, last, length, need, starts.tiles, ends.tiles, vectors, dists,
        offsets, reserved, rejects, budget);
    if (found != null)
      return OpexSidingShapeAccept(line, route, length, found.loop, found.k, "shift", found.vector, found.gap, 0, stats);
    kept.append({ first = first, last = last, starts = starts.tiles });
  }
  /* A* seulement si aucune translation n'a abouti, dans le reste de la garde
   * de 60000 opcodes ; son cout est rapporte (astar_tries, astar_ops). */
  local astarOps = 0, tries = 0, spent = false;
  foreach (win in kept) {
    foreach (n in win.starts) {
      if (OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS || budget.tests >= 256) { spent = true; break; }
      if ("testsBeforeLoop" in budget) budget.testsBeforeLoop = budget.tests;
      else budget.testsBeforeLoop <- budget.tests;
      local before = OpexOpsMeasureEnd(budget.mark);
      tries++;
      local found = OpexSidingLoopPath(route, win.first, win.last, length, n - route[win.first], 1, rejects, budget);
      astarOps += OpexOpsMeasureEnd(budget.mark) - before;
      if (found == null) continue;
      local accepted = OpexSidingShapeAstarLoop(route, win.first, win.last, length, need, found, reserved, rejects);
      if (accepted == null) continue;
      return OpexSidingShapeAccept(line, route, length, accepted.loop, accepted.k, "astar",
          OpexSidingShapeVec(route[win.first], n), 0, astarOps, stats);
    }
    if (spent) break;
  }
  if (tries > 0) {
    rejects.rawset("astar_tries", (("astar_tries" in rejects) ? rejects.astar_tries : 0) + tries);
    rejects.rawset("astar_ops", (("astar_ops" in rejects) ? rejects.astar_ops : 0) + astarOps);
  }
  return null;
}

/* --- Niveau 2 : reprise par tranches (defaut fige) -----------------
 * OpexRSShapeWindow (niveau 1) n'est pas touche : le niveau 2 passe par
 * OpexRSShapeResume, appele par OpexRailDensifySidingPlan seulement (premier
 * evitement ; jamais par l'extension). Memes fenetres, memes gardes, meme
 * ordre ; seule difference : la ou la garde coupe, la recherche reprend a la
 * passe suivante du selecteur au lieu de s'arreter. */

/* Garde du niveau 1, inchangee : 60000 opcodes depuis la marque, 256 essais. */
function OpexSidingShapeSpent(budget)
{
  return OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS || budget.tests >= 256;
}

/* Case first du rang de visite i de OpexRSShapeWindow (quarts 2, 1, 3, 0) ;
 * -1 si ce rang est saute, comme le continue du niveau 1. */
function OpexSidingShapeFirst(minFirst, count, visits, i)
{
  local quarter = [2, 1, 3, 0][i % 4];
  local rank = quarter * ((visits + 3) / 4) + i / 4;
  if (rank >= visits) return -1;
  local first = minFirst + rank * count / visits;
  if (first < 2) return -1;
  return first;
}

/* OpexRSShapeLast par les caches de la tranche : meme boucle, meme resultat ;
 * ctx.steps[j] et ctx.gaps[j] (pas de la case j, pas caches entre j et j + 1)
 * ne dependent que de la route et sont calcules une fois par tranche. */
function OpexSidingShapeLastCached(route, first, need, maxLast, ctx)
{
  local steps = 0, tile = ctx.steps, gap = ctx.gaps;
  for (local j = first + 1; j + 2 <= maxLast; j++) {
    if (!(j in tile)) tile.rawset(j, OpexSidingShapeTileSteps(route[j - 1], route[j], route[j + 1]));
    steps += tile[j];
    if (steps >= need) return j + 2;
    if (!(j in gap)) gap.rawset(j, 16 * (AIMap.DistanceManhattan(route[j], route[j + 1]) - 1));
    steps += gap[j];
  }
  return -1;
}

/* Preconditions d'une fenetre, dans l'ordre de OpexRSShapeWindow : place
 * sur la voie principale, cases simples, signal, essai PBS sous bouclier.
 * Rend last, ou -1 apres avoir compte le motif (rien si rejects == null). */
function OpexSidingShapeReady(route, first, ctx, rejects, budget)
{
  local last = OpexSidingShapeLastCached(route, first, ctx.need, ctx.maxLast, ctx);
  if (last < 0) { OpexSidingLoopReject(rejects, "ROOM_MAIN"); return -1; }
  foreach (j in [first - 1, first, first + 1, last - 1, last, last + 1]) {
    if (!OpexSidingShapePlainAt(budget, route[j]) || OpexTileTrackCount(route[j]) != 1
        || AIMap.DistanceManhattan(route[j - 1], route[j]) != 1) {
      OpexSidingLoopReject(rejects, "MAIN_NOT_SIMPLE_FLAT");
      return -1;
    }
  }
  if (OpexSidingShapeSignalled(route, first) || OpexSidingShapeSignalled(route, last)) {
    OpexSidingLoopReject(rejects, "SWITCH_SIGNAL");
    return -1;
  }
  /* Bouclier : AIAccounting compte aussi le cout simule de l'AITestMode. */
  local shield = AIAccounting();
  local pbs = OpexSidingExistingPathSignalsReady(route, last - 1, last - 2, AIRail.SIGNALTYPE_PBS_ONEWAY);
  shield = null;
  if (!pbs) { OpexSidingLoopReject(rejects, "MAIN_PBS_PREFLIGHT"); return -1; }
  return last;
}

/* Candidats d'embranchement aux deux aiguilles, refus de OpexRSShapeWindow ;
 * { starts, ends } ou null. */
function OpexSidingShapeSwitches(route, first, last, ctx, rejects, budget)
{
  local starts = OpexSidingShapeTurnouts(route[first - 2], route[first - 1], route[first], route[first + 1],
      ctx.offsets, ctx.reserved, budget);
  local ends = OpexSidingShapeTurnouts(route[last + 2], route[last + 1], route[last], route[last - 1],
      ctx.offsets, ctx.reserved, budget);
  if (!starts.site || !ends.site) return OpexSidingLoopReject(rejects, "SWITCH_SIDE_OCCUPIED");
  if (starts.tiles.len() == 0 || ends.tiles.len() == 0) return OpexSidingLoopReject(rejects, "SWITCH_OUTER_90");
  return { starts = starts.tiles, ends = ends.tiles };
}

/* Controle des cases libres de route[a .. b] + s (boucle des causes de
 * OpexRSShapeShift), partage par toutes les fenetres de la tranche. key =
 * g:v, reach = g x dist. Cause d'une case j (ctx.causes[key][j]) : memes
 * tests et meme ordre qu'au niveau 1, mais ctx.at couvre toute la route : une
 * case decalee sur la route hors fenetre est SHIFT_SHARED la ou le niveau 1
 * disait SHIFT_TERRAIN (OpexRSRailSite refuse toute case de voie) ; elle
 * bloque dans les deux cas. ctx.stops[key][j] = q : premier blocage d'un
 * balayage parti de j (cause de q non vide, ou pont / tunnel entre q - 1 et q
 * avec q > j, controle avant la cause de q comme au niveau 1) ; un balayage
 * qui trouve q le pose pour j de a a q - 1, et pour q si sa propre cause bloque
 * (un pont devant q ne bloque pas un depart en q). Rend "" si libre, sinon le
 * motif que le niveau 1 aurait rendu. */
function OpexSidingShapeBlock(route, a, b, s, key, reach, ctx, budget)
{
  if (!(key in ctx.causes)) {
    ctx.causes.rawset(key, {});
    ctx.stops.rawset(key, {});
  }
  local causes = ctx.causes[key], stops = ctx.stops[key];
  local q = -1;
  if (a in stops) {
    q = stops[a];
  } else {
    for (local j = a; j <= b; j++) {
      if (j > a && AIMap.DistanceManhattan(route[j - 1], route[j]) != 1) { q = j; break; }
      if (!(j in causes)) {
        local t = route[j] + s, cause = "";
        if (!AIMap.IsValidTile(t) || AIMap.DistanceManhattan(route[j], t) != reach) cause = "SHIFT_TERRAIN";
        else if (t in ctx.at) cause = "SHIFT_SHARED";
        else if (t in ctx.reserved) cause = "SHIFT_RESERVED";
        else if (!OpexSidingShapeSite(budget, t)) cause = "SHIFT_TERRAIN";
        causes.rawset(j, cause);
      }
      if (causes[j] != "") { q = j; break; }
    }
    if (q < 0) return "";
    for (local j = a; j < q; j++) stops.rawset(j, q);
    if ((q in causes) && causes[q] != "") stops.rawset(q, q);
  }
  if (q > b) return "";
  if (q > a && AIMap.DistanceManhattan(route[q - 1], route[q]) != 1) return "SHIFT_STRUCTURE";
  return causes[q];
}

/* OpexRSShapeHeads avec ctx.at (toute la route) : seuls comptent les index de
 * [lo, hi] = [first - 1, last + 1], la plage de l'at de fenetre du niveau 1. */
function OpexSidingShapeHeadsCached(tiles, sw, s, g, at, offsets, lo, hi)
{
  local heads = [];
  foreach (x in tiles) {
    if (g == 1) {
      if ((x - s) in at) {
        local idx = at[x - s];
        if (idx >= lo && idx <= hi) heads.append([x, idx]);
      }
      continue;
    }
    foreach (off in offsets) {
      local q = x + off;
      if (q == sw || AIMap.DistanceManhattan(x, q) != 1) continue;
      if ((q - s) in at) {
        local idx = at[q - s];
        if (idx >= lo && idx <= hi) heads.append([x, idx]);
      }
    }
  }
  return heads;
}

/* OpexRSShapeShift dont la boucle des causes est OpexRSShapeBlock ; le reste
 * (rangs, motifs, controles finaux) est le meme texte. */
function OpexSidingShapeShiftCached(route, first, last, length, need, ctx, g, v, dist, head, tail, budget)
{
  local n = head[0], a = head[1], m = tail[0], b = tail[1];
  if (a > b) return { rank = 1, reason = "SHIFT_NO_JOIN" };
  local s = g * v;
  local block = OpexSidingShapeBlock(route, a, b, s, g + ":" + v, g * dist, ctx, budget);
  if (block != "") return { rank = 2, reason = block };
  local at = ctx.at;
  if (n == m) return { rank = 3, reason = "SHIFT_SELF_OVERLAP" };
  if (g > 1) {
    foreach (x in [n, m])
      if (((x - s) in at) && at[x - s] >= a && at[x - s] <= b) return { rank = 3, reason = "SHIFT_SELF_OVERLAP" };
  }
  local path = [route[first - 1], route[first]];
  if (g > 1) path.append(n);
  for (local j = a; j <= b; j++) path.append(route[j] + s);
  if (g > 1) path.append(m);
  path.append(route[last]);
  path.append(route[last + 1]);
  local joined = [route[first - 2]];
  foreach (t in path) joined.append(t);
  joined.append(route[last + 2]);
  if (!OpexSidingPathHasNoSharpTurn(joined)) return { rank = 4, reason = "SHIFT_90" };
  local k = OpexSidingShapeSidePBS(path, need);
  if (k < 0) return { rank = 5, reason = k == -1 ? "ROOM_SIDING" : "SIDE_PBS_PREFLIGHT" };
  local ops = OpexSidingRailOps(path, 1, path.len() - 2, budget);
  if (ops == null) return { rank = 6, reason = budget.tests >= 256 ? "TESTS_EXHAUSTED" : "SHIFT_RAILOPS" };
  if (ops.len() < 3 || ops[0].tile != route[first] || ops[ops.len() - 1].tile != route[last])
    return { rank = 7, reason = "SWITCH_OP_MISMATCH" };
  return { loop = OpexSidingShapeLoop(route, first, last, length, path, ops, k, g), k = k };
}

/* OpexRSShapeShifts avec les tables de la tranche (ctx.at, ctx.causes,
 * ctx.stops) au lieu d'un at et d'un memo refaits a chaque fenetre : memes
 * candidats, meme ordre (g = 1 puis 2, vecteurs, amont x aval), memes gardes. */
function OpexSidingShapeShiftsCached(route, first, last, length, need, starts, ends, ctx, rejects, budget)
{
  local deep = 1, reason = "SHIFT_NO_JOIN";
  foreach (g in [1, 2]) {
    foreach (i, v in ctx.vectors) {
      if (OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS) return OpexSidingLoopReject(rejects, "PATH_BUDGET_EXHAUSTED");
      local s = g * v;
      local heads = OpexSidingShapeHeadsCached(starts, route[first], s, g, ctx.at, ctx.offsets, first - 1, last + 1);
      if (heads.len() == 0) continue;
      local tails = OpexSidingShapeHeadsCached(ends, route[last], s, g, ctx.at, ctx.offsets, first - 1, last + 1);
      foreach (head in heads) {
        if (OpexOpsMeasureEnd(budget.mark) >= SIDING_TOTAL_OPS) return OpexSidingLoopReject(rejects, "PATH_BUDGET_EXHAUSTED");
        foreach (tail in tails) {
          local r = OpexSidingShapeShiftCached(route, first, last, length, need, ctx, g, v, ctx.dists[i], head, tail, budget);
          if ("loop" in r) {
            r.vector <- OpexSidingShapeVec(route[head[1]], route[head[1]] + v);
            r.gap <- g;
            return r;
          }
          if (r.rank > deep) { deep = r.rank; reason = r.reason; }
        }
      }
    }
  }
  return OpexSidingLoopReject(rejects, reason);
}

/* Passe 1 d'une fenetre : corps de la boucle de OpexRSShapeWindow
 * (preconditions, classique, aiguilles, translations), l'A* etant laisse a
 * la passe 2. Rend le resultat d'OpexRSShapeAccept ou null. Profil : ctx.prof
 * cumule les opcodes des preconditions, du classique, des aiguilles et des
 * translations (p_ready, p_direct, p_switch, p_shift). */
function OpexSidingShapeDirectPass(line, route, length, first, ctx, rejects, budget, stats)
{
  local prof = ctx.prof, lap = OpexOpsMeasureEnd(budget.mark), now = 0;
  local last = OpexSidingShapeReady(route, first, ctx, rejects, budget);
  now = OpexOpsMeasureEnd(budget.mark);
  prof.p_ready += now - lap;
  lap = now;
  if (last < 0) return null;
  local w = ctx.w;
  local d = route[first + 1] - route[first];
  if ((abs(d) == 1 || abs(d) == w) && route[first] - route[first - 1] == d && route[last + 1] - route[last] == d) {
    foreach (side in [1, -1]) {
      local lateral = side * (abs(d) == 1 ? w : 1);
      local path = OpexSidingLoopDirectPath(route, first, last, lateral, 1, budget);
      if (path == null) { stats.blocked++; continue; }
      if (!OpexSidingShapeFree(path, ctx.reserved)) { OpexSidingLoopReject(rejects, "DIRECT_RESERVED"); continue; }
      local loop = OpexSidingLoopAt(route, first, length, side, rejects, line.depot, 1, last - (first + length + 4),
          budget, true, path);
      if (loop == null) continue;
      local k = -1;
      foreach (j, tile in loop.path) {
        if (tile == loop.signals[1].tile) { k = j; break; }
      }
      if (k < 0 || OpexSidingShapeSteps(loop.path, k + 1, loop.path.len() - 3) < ctx.need) {
        OpexSidingLoopReject(rejects, "ROOM_SIDING");
        continue;
      }
      return OpexSidingShapeAccept(line, route, length, loop, k, "direct",
          OpexSidingShapeVec(route[first], route[first] + lateral), 1, 0, stats);
    }
    now = OpexOpsMeasureEnd(budget.mark);
    prof.p_direct += now - lap;
    lap = now;
  } else {
    stats.bent++;
  }
  local sw = OpexSidingShapeSwitches(route, first, last, ctx, rejects, budget);
  now = OpexOpsMeasureEnd(budget.mark);
  prof.p_switch += now - lap;
  lap = now;
  if (sw == null) return null;
  local found = OpexSidingShapeShiftsCached(route, first, last, length, ctx.need, sw.starts, sw.ends, ctx, rejects, budget);
  prof.p_shift += OpexOpsMeasureEnd(budget.mark) - lap;
  if (found == null) return null;
  return OpexSidingShapeAccept(line, route, length, found.loop, found.k, "shift", found.vector, found.gap, 0, stats);
}

/* Passe 2 d'une fenetre : preconditions et aiguilles recalculees (le terrain
 * a pu changer depuis la passe 1), sans recompter leurs motifs, deja comptes
 * en passe 1 ; puis l'A* de la boucle sur kept de OpexRSShapeWindow, un
 * essai par embranchement amont, garde verifiee avant chacun. acc cumule
 * essais et opcodes de l'A* de la tranche. */
function OpexSidingShapeAStarPass(line, route, length, first, ctx, rejects, budget, acc, stats)
{
  local last = OpexSidingShapeReady(route, first, ctx, null, budget);
  if (last < 0) return null;
  local sw = OpexSidingShapeSwitches(route, first, last, ctx, null, budget);
  if (sw == null) return null;
  foreach (n in sw.starts) {
    if (OpexSidingShapeSpent(budget)) return null;
    if ("testsBeforeLoop" in budget) budget.testsBeforeLoop = budget.tests;
    else budget.testsBeforeLoop <- budget.tests;
    local before = OpexOpsMeasureEnd(budget.mark);
    acc.tries++;
    local found = OpexSidingLoopPath(route, first, last, length, n - route[first], 1, rejects, budget);
    acc.ops += OpexOpsMeasureEnd(budget.mark) - before;
    if (found == null) continue;
    local accepted = OpexSidingShapeAstarLoop(route, first, last, length, ctx.need, found, ctx.reserved, rejects);
    if (accepted == null) continue;
    return OpexSidingShapeAccept(line, route, length, accepted.loop, accepted.k, "astar",
        OpexSidingShapeVec(route[first], n), 0, acc.ops, stats);
  }
  return null;
}

/* Positions p de 0 a 2 x visits - 1, une par passe et par rang de visite :
 * p < visits, passe 1 du rang p ; sinon passe 2 du rang p - visits (l'A* ne
 * vient qu'apres toutes les translations, comme au niveau 1). stats.cursor :
 * position de depart (non entiere ou hors bornes : 0). En sortie stats.start
 * (depart) et stats.next (reprise ; -1 si plan rendu ou deux passes finies).
 * Progression : la premiere fenetre de la tranche a toute la garde ; si elle
 * l'epuise a elle seule, elle est close (WINDOW_OVER_GUARD) et la tranche
 * s'arrete apres elle. Une fenetre suivante qui atteint la garde a pu etre
 * coupee : elle est refaite en tete de la tranche suivante. D'ou next > start
 * a chaque tranche coupee : ni boucle sans fin, ni index hors bornes. */
function OpexSidingShapeResume(line, route, length, minFirst, maxFirst, rejects, budget, stats)
{
  stats.start <- 0;
  stats.next <- -1;
  local count = maxFirst - minFirst + 1;
  if (count <= 0) return null;
  local w = AIMap.GetMapSizeX();
  local maxLast = ("maxLast" in stats) ? stats.maxLast : maxFirst + length + 4;
  if (maxLast > route.len() - 3) maxLast = route.len() - 3;
  local ctx = { w = w, need = 16 * (length + 2), maxLast = maxLast,
    reserved = ("reserved" in stats) ? stats.reserved : {},
    offsets = [1, -1, w, -w], vectors = [1, -1, w, -w, w + 1, -w - 1, w - 1, 1 - w],
    dists = [1, 1, 1, 1, 2, 2, 2, 2],
    /* Tables de la tranche, creees une fois ici : at (case -> index, toute
     * la route), causes et stops (OpexRSShapeBlock), steps et gaps
     * (OpexSidingShapeLastCached), prof (OpexSidingShapeDirectPass). */
    at = {}, causes = {}, stops = {}, steps = {}, gaps = {},
    prof = { p_ready = 0, p_direct = 0, p_switch = 0, p_shift = 0 } };
  foreach (j, tile in route) ctx.at.rawset(tile, j);
  local visits = min(count, 192);
  /* Deux passes : translations, puis A*. */
  local total = 2 * visits;
  local start = ("cursor" in stats) ? stats.cursor : 0;
  if (typeof(start) != "integer" || start < 0 || start >= total) start = 0;
  stats.start = start;
  local acc = { ops = 0, tries = 0 };
  local fresh = true, result = null, p = 0;
  for (p = start; p < total; p++) {
    if (!fresh && OpexSidingShapeSpent(budget)) break;
    local first = OpexSidingShapeFirst(minFirst, count, visits, p < visits ? p : p - visits);
    if (first < 0) continue;
    if (p < visits) {
      stats.seen++;
      result = OpexSidingShapeDirectPass(line, route, length, first, ctx, rejects, budget, stats);
    } else {
      result = OpexSidingShapeAStarPass(line, route, length, first, ctx, rejects, budget, acc, stats);
    }
    if (result != null) break;
    if (OpexSidingShapeSpent(budget)) {
      if (!fresh) break;
      OpexSidingLoopReject(rejects, "WINDOW_OVER_GUARD");
    }
    fresh = false;
  }
  /* Profil de la passe 1, journalise avec les motifs (nom=valeur), que la
   * tranche trouve un evitement ou non. */
  if (ctx.prof.p_ready > 0) {
    foreach (key, value in ctx.prof) rejects.rawset(key, ((key in rejects) ? rejects[key] : 0) + value);
  }
  if (result != null) return result;
  if (p < total) stats.next = p;
  if (acc.tries > 0) {
    rejects.rawset("astar_tries", (("astar_tries" in rejects) ? rejects.astar_tries : 0) + acc.tries);
    rejects.rawset("astar_ops", (("astar_ops" in rejects) ? rejects.astar_ops : 0) + acc.ops);
  }
  return null;
}
