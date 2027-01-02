// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_pax_serve, lot 2. La carte ne peut representer qu'un prefixe :
 * rails isoles, PBS lateral, aiguille A, aiguille B, PBS principal.
 * Les indices sont les memes au retrait, parcourus a rebours. */

/* La piece centrale doit etre exactement celle attendue. A l'aiguille,
 * verifier aussi la voie initiale et ses deux faces. Le PBS lateral est
 * une operation a part, sur une piece dont on controle les deux faces
 * lors de la lecture du signal. */
function OpexPaxWorksState(p, index)
{
  local op = p.ops[index];
  local signal = "tile" in op;
  local t = signal ? op.tile : op.cur;
  if (!AIRail.IsRailTile(t))
    return (signal ? op.side : op.before == 0) ? 0 : -1;
  if (!OpexSidingPlain(t) && !(AIRail.IsLevelCrossingTile(t)
      && AICompany.IsMine(AITile.GetOwner(t)))) return -1;
  if (AIRail.GetRailType(t) != p.railType) return -1;
  local bits = AIRail.GetRailTracks(t);
  local none = AIRail.SIGNALTYPE_NONE;
  if (signal) {
    if (bits != op.bit || !AIRail.AreTilesConnected(op.front, t, op.back)
        || AIRail.GetSignalType(t, op.back) != none) return -1;
    local face = AIRail.GetSignalType(t, op.front);
    return face == none ? 0 : (face == op.type ? 1 : -1);
  }
  if (!op.pbs && (AIRail.GetSignalType(t, op.prev) != none
      || AIRail.GetSignalType(t, op.next) != none)) return -1;
  if (op.before != 0 && (!AIRail.AreTilesConnected(op.outer, t, op.inner)
      || AIRail.GetSignalType(t, op.inner) != none)) return -1;
  if (bits == op.before && op.before != 0) return 0;
  return bits == (op.before | op.bit) && AIRail.AreTilesConnected(op.prev, t, op.next) ? 1 : -1;
}

function OpexPaxWorksCheck(p, index, present)
{
  return OpexPaxWorksState(p, index) == (present ? 1 : 0);
}

function OpexPaxWorksRead(p)
{
  local count = 0;
  foreach (i, op in p.ops) {
    local state = OpexPaxWorksState(p, i);
    if (state < 0 || (state == 1 && count != i)) return -1;
    count += state;
  }
  return count;
}

// null: no command issued, so GetLastError belongs to another call.
function OpexPaxWorksCommand(p, index, remove)
{
  if (!OpexPaxWorksCheck(p, index, remove)) return null;
  local op = p.ops[index];
  if ("tile" in op) {
    // Jamais de PBS sur une voie disparue, ni de remplacement de signal.
    if (!AIRail.IsRailTile(op.tile)) return null;
    return remove ? AIRail.RemoveSignal(op.tile, op.front) : AIRail.BuildSignal(op.tile, op.front, op.type);
  }
  if (remove) {
    if (op.pbs && (AIRail.GetSignalType(op.cur, op.prev) != AIRail.SIGNALTYPE_NONE
        || AIRail.GetSignalType(op.cur, op.next) != AIRail.SIGNALTYPE_NONE)) return null;
    return AIRail.RemoveRail(op.prev, op.cur, op.next);
  }
  if (op.before == 0 && !OpexPaxOriginalSite(op.cur)) return null;
  local old = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(p.railType);
  local ok = AIRail.GetCurrentRailType() == p.railType ? AIRail.BuildRail(op.prev, op.cur, op.next) : null;
  AIRail.SetCurrentRailType(old);
  return ok;
}

/* Seul branchement admis hors aiguilles : bouche de depot avant ou
 * apres l'evitement. Les deux pieces d'acces sont symetriques, sans
 * virage interdit a leur jonction avec la ligne. Ainsi chaque depot
 * rejoint A et B et reste accessible dans les deux sens, meme apres
 * separation A->B par la principale et B->A par la voie neuve. */
function OpexPaxWorksDepot(p, i)
{
  local r = p.route;
  local t = r[i];
  if (i >= p.first && i <= p.last) return false;
  local d = p.depots[t];
  if (!AIRail.IsRailDepotTile(d) || AIRail.GetRailDepotFrontTile(d) != t
      || !AICompany.IsMine(AITile.GetOwner(d)) || AIRail.GetRailType(d) != p.railType
      || AIMap.DistanceManhattan(t, d) != 1) return false;
  local mask = OpexSidingBit(r[i - 1], t, r[i + 1]);
  foreach (step in [-1, 1]) {
    local n = r[i + step];
    if (!AIRail.AreTilesConnected(d, t, n) || !AIRail.AreTilesConnected(n, t, d)) return false;
    local far = i + step + step;
    if (far >= 0 && far < r.len() && AIMap.DistanceManhattan(n, r[far]) == 1
        && !OpexSidingPathHasNoSharpTurn([d, t, n, r[far]])) return false;
    mask = mask | OpexSidingBit(d, t, n);
  }
  return AIRail.GetRailTracks(t) == mask && AIRail.GetSignalType(t, d) == AIRail.SIGNALTYPE_NONE;
}

function OpexPaxWorksRoute(p, line, vehicle)
{
  local r = p.route;
  local length = AIVehicle.GetLength(vehicle);
  // GetLength est en seiziemes de case.
  if (length <= 0 || length > p.clearTiles * 16 || p.depot != line.depot
      || line.platformA == null || line.platformB == null
      || line.platformA.station_exit != r[0] || line.platformB.station_exit != r[r.len() - 1]
      || !OpexRailNetProbeStationAxisOk(r[1], r[0])
      || !OpexRailNetProbeStationAxisOk(r[r.len() - 2], r[r.len() - 1])) return false;
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local none = AIRail.SIGNALTYPE_NONE;
  for (local i = 1; i < r.len() - 1; i++) {
    local t = r[i];
    if (AITile.GetOwner(t) != own || AIRail.GetRailType(t) != p.railType) return false;
    // Les deux aiguilles et le PBS principal sont relus par WorksRead.
    if (i == p.first || i == p.last || i == p.last - 1) continue;
    if (p.tracks[i] == 0) {
      local other = AIMap.DistanceManhattan(t, r[i - 1]) > 1 ? r[i - 1] : r[i + 1];
      if (!OpexSidingRealSpan(t, other)) return false;
      continue;
    }
    if (AIRail.GetRailTracks(t) != p.tracks[i] || AIRail.IsRailStationTile(t)) return false;
    if (t in p.depots && !OpexPaxWorksDepot(p, i)) return false;
    local a = AIRail.GetSignalType(t, r[i - 1]);
    local b = AIRail.GetSignalType(t, r[i + 1]);
    if (a != none || b != none) return false;
  }
  return true;
}

/* La verification complete du trace est faite au devis. Les relectures
 * comparent ses bits exacts. Verifier aussi sur le terrain
 * les depots enregistres avec la ligne. */
function OpexPaxWorksCorridor(p, line)
{
  local r = p.route;
  if (!OpexDoubleGrowVerifyRoute(r, line.platformA, line.platformB)) return false;
  p.tracks <- [0];
  p.depots <- {};
  local w = AIMap.GetMapSizeX();
  for (local i = 1; i < r.len() - 1; i++) {
    local t = r[i];
    if (AIBridge.IsBridgeTile(t) || AITunnel.IsTunnelTile(t)) {
      p.tracks.append(0);
      continue;
    }
    local bits = AIRail.GetRailTracks(t);
    if (bits <= 0) return false;
    p.tracks.append(bits);
    if ((bits & (bits - 1)) == 0) continue;
    foreach (delta in [1, -1, w, -w]) {
      local d = t + delta;
      if (!AIRail.IsRailDepotTile(d) || AIRail.GetRailDepotFrontTile(d) != t) continue;
      if (t in p.depots) return false;
      p.depots.rawset(t, d);
    }
    if (!(t in p.depots) || i == p.last - 1 || i == p.first || i == p.last) return false;
  }
  local all = [p.depot];
  foreach (key in ["depotB", "depot2", "depotB2"])
    if (key in line && line[key] != null) all.append(line[key]);
  if ("midDepots" in line && line.midDepots != null)
    foreach (d in line.midDepots) all.append(d);
  foreach (d in all) {
    if (!AIRail.IsRailDepotTile(d)) return false;
    local front = AIRail.GetRailDepotFrontTile(d);
    if (!(front in p.depots) || p.depots[front] != d) return false;
  }
  return true;
}

/* Verifier la chaine jointe, y compris les deux coudes exterieurs,
 * avant de retenir un plan V284. La longueur utile requise est celle
 * de OpexSidingShapeResume (deux cases de marge, 16 pas par case). */
function OpexPaxWorksPrepare(line, vehicle, plan, route, railType)
{
  if (route == null || ("sidingDepot" in plan) || plan.signals.len() != 2
      || plan.pieces.len() < 3 || !OpexDoubleGrowTurnsSafe(route)) return null;
  local n = plan.pieces.len() - 2;
  local left = plan.pieces[n + 1];
  local right = plan.pieces[n];
  local main = plan.signals[0];
  local side = plan.signals[1];
  local p = { ops = [], tiles = {}, route = route, first = -1, last = -1,
      depot = line.depot, railType = railType, clearTiles = plan.clearTiles, quote = plan.quote };
  foreach (i, t in route) {
    if (t == left.cur) p.first = i;
    if (t == right.cur) p.last = i;
  }
  local lo = p.first;
  local hi = p.last;
  if (lo < 2 || hi <= lo || hi + 2 >= route.len() || main.tile != route[hi - 1]
      || main.front != route[hi - 2] || left.prev != route[lo - 1] || right.next != route[hi + 1]) return null;
  for (local i = lo; i <= hi; i++) p.tiles.rawset(route[i], true);
  local path = [route[lo - 2], left.prev, left.cur];
  local at = -1;
  for (local i = 0; i < n; i++) {
    local op = plan.pieces[i];
    if (op.before != 0 || op.cur in p.tiles || !OpexSidingRailSite(op.cur)) return null;
    p.tiles.rawset(op.cur, true);
    op.pbs <- op.cur == side.tile;
    op.bit <- OpexSidingBit(op.prev, op.cur, op.next);
    if (op.pbs) {
      if (op.next != side.front) return null;
      side.back <- op.prev;
      side.bit <- op.bit;
      at = path.len();
    }
    path.append(op.cur);
    p.ops.append(op);
  }
  path.append(right.cur);
  path.append(right.next);
  path.append(route[hi + 2]);
  if (at < 0 || left.next != path[3] || right.prev != path[n + 2]
      || !OpexSidingPathHasNoSharpTurn(path)) return null;
  foreach (i, op in p.ops)
    if (op.prev != path[i + 2] || op.next != path[i + 4]) return null;
  local need = 16 * (p.clearTiles + 2);
  if (OpexSidingShapeSteps(route, lo + 1, hi - 2) < need
      || OpexSidingShapeSteps(path, at + 1, n + 2) < need) return null;
  main.back <- route[hi];
  main.bit <- OpexSidingBit(main.front, main.tile, main.back);
  main.side <- false;
  side.side <- true;
  foreach (s in [main, side])
    if (s.type != AIRail.SIGNALTYPE_PBS_ONEWAY || s.before != AIRail.SIGNALTYPE_NONE) return null;
  p.ops.append(side);
  foreach (op in [left, right]) {
    op.inner <- op == left ? route[lo + 1] : route[hi - 1];
    op.outer <- op == left ? op.prev : op.next;
    op.bit <- OpexSidingBit(op.prev, op.cur, op.next);
    op.pbs <- false;
    if (op.before != OpexSidingBit(op.outer, op.cur, op.inner) || op.before == 0 || op.before == op.bit) return null;
    p.ops.append(op);
  }
  p.ops.append(main);
  return OpexPaxWorksRead(p) == 0 && OpexPaxWorksCorridor(p, line)
      && OpexPaxWorksRoute(p, line, vehicle) ? p : null;
}

/* La recherche ordinaire teste l'identite de la ligne dans owner._lines.
 * Substituer une copie dans cette seule vue, y compris pendant une Save
 * en cours de recherche. Les temoins transitoires du planificateur sont
 * rapatries avec le curseur, jamais sur la ligne. */
function OpexPaxWorksPlan(owner, line, vehicle, j)
{
  if (!("platformLength" in line) || line.platformLength == null) return null;
  foreach (end in [line.platformA, line.platformB])
    foreach (key in ["anchor", "station_exit", "lead", "length", "step"])
      if (end == null || !(key in end)) return null;
  local proxy = clone line;
  if ("paxItemized" in j) proxy.paxItemized <- true;
  local id = line.lineId;
  local lines = [];
  foreach (l in owner._lines) lines.append(l == line ? proxy : l);
  if ("cursor" in j && j.cursor >= 0) proxy.rawset("railDensifyShapeCursor", j.cursor);
  j.rawset("cursor", -1);
  if ("railDensifyShapeCursor" in line || id in SIDING_FULL_TRY || id in SIDING_FULL_FALLBACK) return null;
  if ("fallback" in j && j.fallback) SIDING_FULL_FALLBACK.rawset(id, true);
  else if ("railDensifyShapeCursor" in proxy) SIDING_FULL_TRY.rawset(id, true);
  local old = AIRail.GetCurrentRailType();
  local rt = AIRail.GetRailType(line.depot);
  AIRail.SetCurrentRailType(rt);
  local plan = AIRail.GetCurrentRailType() == rt
      ? OpexRailDensifySidingPlan({ _lines = lines }, proxy, AIVehicle.GetLength(vehicle)) : null;
  AIRail.SetCurrentRailType(old);
  j.rawset("fallback", id in SIDING_FULL_FALLBACK);
  if (id in SIDING_FULL_TRY) delete SIDING_FULL_TRY[id];
  if (id in SIDING_FULL_FALLBACK) delete SIDING_FULL_FALLBACK[id];
  if ("railDensifyShapeCursor" in proxy) j.cursor = proxy.railDensifyShapeCursor;
  if (plan == null) return null;
  local r = OpexRailTraceLineTrackTiles(line.platformA.station_exit, line.platformA.lead,
      line.platformB.station_exit, true);
  return OpexPaxWorksPrepare(line, vehicle, plan, r, rt);
}

/* Conserver uniquement les champs du plan commun. Aucun curseur du
 * service, ni sauvegarde du corridor dans les boucles terminees. */
function OpexPaxWorksPublish(owner, line, p)
{
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local pieces = [];
  local signals = [];
  foreach (op in p.ops) {
    if ("tile" in op) signals.append({ tile = op.tile, front = op.front, type = op.type, before = op.before, kind = "signal" });
    else pieces.append({ prev = op.prev, cur = op.cur, next = op.next, before = op.before });
  }
  owner._trainGrowthState.loops.rawset(line.lineId, { pieces = pieces, signals = signals,
      started = true, ready = true, quote = p.quote, clearTiles = p.clearTiles,
      branches = [pieces[0].cur, pieces[pieces.len() - 3].cur], spans = [[p.route[p.first], p.route[p.last]]] });
}
