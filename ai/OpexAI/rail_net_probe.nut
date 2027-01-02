// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Verifier la connectivite du reseau sans modifier la partie.
 * rail_net_probe limite le travail a une fraction des opcodes du tour.
 * Ne construit rien, ne touche a aucun ordre, n'achete ni ne vend rien.
 *
 * Pour chaque ligne rail en service, un parcours en largeur part de la sortie
 * de chacun de ses depots (depot, depot2, depotB, depotB2, midDepots) puis de
 * chacun des quais de ses deux gares, et verifie que stationA et stationB sont
 * atteignables sans demi-tour, sans virage a 90 degres (toujours refuse, voir
 * plus bas) et sans franchir par l'arriere un signal a sens unique. Une gare
 * n'est atteinte que si le train entre sur une tuile de la gare dans l'axe de
 * son quai. Chaque gare manquante donne une ligne RAIL_NET_PROBE
 * kind=violation ; chaque ligne donne une ligne kind=line (quai, wagons,
 * plafond de quai, trains, double voie, boucle) ; chaque tour complet donne une
 * ligne kind=tour.
 *
 * Rebroussement en depot : YAPF (OpenTTD 15.3) planifie un demi-tour a
 * l'interieur d'un depot, jamais en bout de voie. Quand le parcours strict
 * manque une gare, le meme depart est rejoue en mode rev, ou un depot rail a
 * nous dont la sortie est la case courante peut etre traverse (le train y
 * entre et ressort dans l'autre sens). via_depot=1 : la gare n'est atteinte
 * qu'en rebroussant en depot ; via_depot=0 : elle reste inatteignable, train
 * perdu probable.
 *
 * Departs de quai : un depart par quai (suite de tuiles de la gare dans l'axe),
 * dont la file initiale contient ses deux bouts, chacun quitte vers l'exterieur
 * (un terminus rebrousse a quai, les deux sens sont legitimes). Limite de
 * lecture : une gare jointe partagee avec une autre ligne apporte ses quais
 * etrangers, qui peuvent donner des violations ; c'est voulu, c'est ce que
 * mesure la sonde de connectivite.
 *
 * Parcours repris de OpexRailDepotReachableStations (e80ad893,
 * rail_depot_start.nut), avec trois ecarts :
 *  - signal : un train va de prev a next par cur ; le signal de SON sens est
 *    GetSignalType(cur, prev) (front = cote d'ou il arrive, convention de
 *    rail_directional_build.nut et rail_loop.nut) et le signal contraire est
 *    GetSignalType(cur, next). e80ad893 testait l'inverse ;
 * - Refuser les virages a 90 degres comme le constructeur de voies.
 *   La sonde applique cette contrainte sans lire pf.forbid_90_deg.
 *   Si le jeu autorise ces virages, une liaison que le jeu juge
 *   praticable peut donc etre signalee comme inaccessible.
 *  - une gare atteinte ne coupe pas le parcours : une gare de passage ou une
 *    boucle peut mener a l'autre gare.
 *
 * Reprise par tranches : file ouverte, ensemble vu et curseurs ligne/depart/gare
 * sont gardes dans RAIL_NET_PROBE_STATE entre deux passages de la boucle
 * principale, ou la sonde est appelee une fois, en tete (voir
 * OpexRailNetProbeStep). Le reglage rail_net_probe est la part en pour cent du budget
 * ecoule depuis le passage precedent (ticks IA x OPS_PER_TICK) ; 0 = coupee.
 * Cet etat n'est PAS sauvegarde :
 * apres un chargement, la sonde repart de zero (premier tour au premier
 * passage). Cadence : un nouveau tour commence quand la tache mensuelle de
 * remboursement (_dispatchRepay) a change de mois depuis le debut du tour
 * precedent ; aucune periode propre a la sonde. */

RAIL_NET_PROBE_STATE <- null;

/* Signaux qui arretent un train qui les aborde par l'arriere : tous sauf le
 * PBS bidirectionnel (moteur OpenTTD, IsOnewaySignal). */
function OpexRailNetProbeOneWay(sig)
{
  return sig == AIRail.SIGNALTYPE_NORMAL || sig == AIRail.SIGNALTYPE_ENTRY
      || sig == AIRail.SIGNALTYPE_EXIT || sig == AIRail.SIGNALTYPE_COMBO
      || sig == AIRail.SIGNALTYPE_PBS_ONEWAY;
}

function OpexRailNetProbeLog(text)
{
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
    + AIDate.GetDayOfMonth(date) + " RAIL_NET_PROBE " + text);
}

/* Le train qui entre sur cur depuis prev y suit l'axe X (NE_SW, indices voisins
 * de 1, meme Y) ou Y (NW_SE) ; la gare n'est atteinte que si son quai a cet axe. */
function OpexRailNetProbeStationAxisOk(prev, cur)
{
  if (!AIMap.IsValidTile(prev) || AIMap.DistanceManhattan(prev, cur) != 1) return false;
  local axis = AIMap.GetTileY(prev) == AIMap.GetTileY(cur)
    ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE;
  return AIRail.GetRailStationDirection(cur) == axis;
}

/* Virage a 90 degres : une piece UPPER/LOWER (NW_NE, SW_SE) suivie d'une piece
 * LEFT/RIGHT (NW_SW, NE_SE), ou l'inverse. prior = 0 : piece precedente inconnue. */
function OpexRailNetProbeTurn90(prior, bit)
{
  local horizontal = AIRail.RAILTRACK_NW_NE | AIRail.RAILTRACK_SW_SE;
  local vertical = AIRail.RAILTRACK_NW_SW | AIRail.RAILTRACK_NE_SE;
  return ((prior & horizontal) != 0 && (bit & vertical) != 0)
      || ((prior & vertical) != 0 && (bit & horizontal) != 0);
}

function OpexRailNetProbeSamePlatform(tile, sid, dir)
{
  return AIMap.IsValidTile(tile) && AIRail.IsRailStationTile(tile)
    && AIStation.GetStationID(tile) == sid && AIRail.GetRailStationDirection(tile) == dir;
}

function OpexRailNetProbeBegin(owner)
{
  local lines = [];
  if (owner._lines != null) {
    foreach (line in owner._lines) {
      if (!("mode" in line) || line.mode != "rail") continue;
      if (("scrapping" in line) && line.scrapping) continue;
      lines.append(line);
    }
  }
  return { month = owner._lastRepayMonth, done = false, start = AIDate.GetCurrentDate(),
    lines = lines, li = 0, line = null, wanted = null, sources = null, di = 0,
    stations = null, si = 0, job = null,
    nLines = 0, nDepots = 0, nPlatforms = 0, nViolations = 0, nLostViolations = 0,
    nPlatViolations = 0, nPlatLostViolations = 0, nStates = 0, nCeiling = 0,
    slices = 0, ops = 0, maxStepOps = 0, credit = 0, lastTick = 0 };
}

function OpexRailNetProbeAddDepot(sources, tile)
{
  if (tile == null || !AIMap.IsValidTile(tile) || !AIRail.IsRailDepotTile(tile)) return;
  foreach (src in sources) {
    if (src.from == tile) return;
  }
  sources.append({ kind = "depot", from = tile,
    starts = [{ prev = tile, cur = AIRail.GetRailDepotFrontTile(tile) }] });
}

/* Prepare une ligne : gares voulues, departs depot, statistiques. Les departs
 * de quai sont ajoutes plus tard, une gare par pas. Renvoie false si la ligne
 * n'est plus exploitable (gare disparue). */
function OpexRailNetProbePrepareLine(st, line)
{
  if (!("stationA" in line) || !("stationB" in line)
      || line.stationA == null || line.stationB == null
      || !AIMap.IsValidTile(line.stationA) || !AIMap.IsValidTile(line.stationB)) return false;
  local sa = AIStation.GetStationID(line.stationA);
  local sb = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(sa) || !AIStation.IsValidStation(sb)) return false;
  local wanted = {};
  wanted.rawset(sa, line.stationA);
  wanted.rawset(sb, line.stationB);
  local sources = [];
  foreach (key in ["depot", "depot2", "depotB", "depotB2"]) {
    if (key in line) OpexRailNetProbeAddDepot(sources, line[key]);
  }
  if (("midDepots" in line) && line.midDepots != null) {
    foreach (mt in line.midDepots) OpexRailNetProbeAddDepot(sources, mt);
  }
  local trains = 0, wagons = -1;
  if (("vehicles" in line) && line.vehicles != null) {
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      trains++;
      if (wagons >= 0) continue;
      wagons = 0;
      local parts = AIVehicle.GetNumWagons(v);
      for (local i = 0; i < parts; i++) {
        if (AIEngine.IsWagon(AIVehicle.GetWagonEngineType(v, i))) wagons++;
      }
    }
  }
  local plat = ("platformLength" in line) ? line.platformLength : -1;
  local ceiling = wagons >= 0 && plat != null && plat > 0
    && wagons == OpexRailNominalMaxWagons(plat);
  st.nLines++;
  if (ceiling) st.nCeiling++;
  OpexRailNetProbeLog("kind=line line=" + (("lineId" in line) ? line.lineId : -1)
    + " plat=" + plat + " wagons=" + wagons
    + " planned_wagons=" + (("wagons" in line) ? line.wagons : -1)
    + " ceiling=" + (ceiling ? 1 : 0) + " trains=" + trains
    + " double=" + (("doubleTrack" in line) ? line.doubleTrack : 0)
    + " loop=" + (("loop" in line) ? line.loop : 0)
    + " rail_loop=" + (("railLoop" in line) ? line.railLoop : 0)
    + " depots=" + sources.len());
  st.line = line;
  st.wanted = wanted;
  st.sources = sources;
  st.di = 0;
  st.stations = sa == sb ? [sa] : [sa, sb];
  st.si = 0;
  return true;
}

/* Un pas : releve des quais d'une gare. Un quai = suite de tuiles de la gare
 * dans l'axe de sa voie ; ses deux bouts partent vers l'exterieur. */
function OpexRailNetProbeScanStation(st, sid)
{
  local sizeX = AIMap.GetMapSizeX();
  local tiles = AITileList_StationType(sid, AIStation.STATION_TRAIN);
  foreach (t, unused in tiles) {
    local dir = AIRail.GetRailStationDirection(t);
    local d = dir == AIRail.RAILTRACK_NE_SW ? 1 : sizeX;
    if (OpexRailNetProbeSamePlatform(t - d, sid, dir)) continue;
    local e = t;
    while (OpexRailNetProbeSamePlatform(e + d, sid, dir)) e += d;
    st.sources.append({ kind = "platform", from = t,
      starts = [{ prev = t + d, cur = t }, { prev = e - d, cur = e }] });
  }
}

/* Lance un parcours d'un depart ; rev = rebroussement en depot permis,
 * missing = gares manquantes au parcours strict (mode rev seulement). */
function OpexRailNetProbeStartWalk(st, src, rev, missing)
{
  if (!rev) {
    if (src.kind == "depot") st.nDepots++;
    else st.nPlatforms++;
  }
  local open = [];
  foreach (start in src.starts) open.append({ prev = start.prev, cur = start.cur, prior = 0 });
  st.job = { src = src, rev = rev, missing = missing, head = 0, seen = {}, reached = {}, open = open };
}

function OpexRailNetProbeEndWalk(st)
{
  local job = st.job;
  if (!job.rev) {
    local missing = [];
    foreach (sid, tile in st.wanted) {
      if (!(sid in job.reached)) missing.append(sid);
    }
    if (missing.len() > 0) {
      OpexRailNetProbeStartWalk(st, job.src, true, missing);
      return;
    }
  } else {
    local platform = job.src.kind == "platform";
    foreach (sid in job.missing) {
      local via = sid in job.reached;
      if (platform) {
        st.nPlatViolations++;
        if (!via) st.nPlatLostViolations++;
      } else {
        st.nViolations++;
        if (!via) st.nLostViolations++;
      }
      OpexRailNetProbeLog("kind=violation line=" + (("lineId" in st.line) ? st.line.lineId : -1)
        + " from_kind=" + job.src.kind + " from=" + job.src.from
        + " missing_station=" + sid + " missing_tile=" + st.wanted[sid]
        + " via_depot=" + (via ? 1 : 0));
    }
  }
  st.job = null;
  st.di++;
}

/* Un etat du parcours : une case cur atteinte depuis prev, avec le bit de voie
 * prior du pas precedent (0 = inconnu, apres depot, quai ou pont/tunnel). */
function OpexRailNetProbeVisit(st)
{
  local job = st.job;
  local s = job.open[job.head];
  job.head++;
  st.nStates++;
  local key = s.prev + ":" + s.cur + ":" + s.prior;
  if (key in job.seen) return;
  job.seen.rawset(key, true);
  if (!AIMap.IsValidTile(s.cur) || !AICompany.IsMine(AITile.GetOwner(s.cur))) return;
  if (AIRail.IsRailStationTile(s.cur)) {
    local sid = AIStation.GetStationID(s.cur);
    if ((sid in st.wanted) && OpexRailNetProbeStationAxisOk(s.prev, s.cur)) job.reached.rawset(sid, true);
  }
  if (AIBridge.IsBridgeTile(s.cur) || AITunnel.IsTunnelTile(s.cur)) {
    local other = AIBridge.IsBridgeTile(s.cur) ? AIBridge.GetOtherBridgeEnd(s.cur)
      : AITunnel.GetOtherTunnelEnd(s.cur);
    local span = AIMap.DistanceManhattan(s.cur, other);
    if (span <= 1) return;
    local direction = (other - s.cur) / span;
    if (s.prev == s.cur - direction) job.open.append({ prev = s.cur, cur = other, prior = 0 });
    else if (s.prev == other) job.open.append({ prev = s.cur, cur = s.cur - direction, prior = 0 });
    return;
  }
  local sizeX = AIMap.GetMapSizeX();
  foreach (delta in [1, -1, sizeX, -sizeX]) {
    local next = s.cur + delta;
    if (!AIMap.IsValidTile(next) || AIMap.DistanceManhattan(s.cur, next) != 1 || next == s.prev) continue;
    /* Mode rev : le train entre au depot dont cur est la sortie et en ressort
     * vers cur, dans l'autre sens (YAPF rebrousse en depot). */
    if (job.rev && AIRail.IsRailDepotTile(next) && AICompany.IsMine(AITile.GetOwner(next))
        && AIRail.GetRailDepotFrontTile(next) == s.cur
        && AIRail.AreTilesConnected(s.prev, s.cur, next)
        && !OpexRailNetProbeTurn90(s.prior, OpexSidingBit(s.prev, s.cur, next))
        && !(OpexRailNetProbeOneWay(AIRail.GetSignalType(s.cur, next))
          && AIRail.GetSignalType(s.cur, s.prev) == AIRail.SIGNALTYPE_NONE)) {
      job.open.append({ prev = next, cur = s.cur, prior = 0 });
      continue;
    }
    if (!AIRail.IsRailTile(next) && !AIBridge.IsBridgeTile(next) && !AITunnel.IsTunnelTile(next)) continue;
    if (!AIRail.AreTilesConnected(s.prev, s.cur, next)) continue;
    local bit = OpexSidingBit(s.prev, s.cur, next);
    if (bit == 0) continue;
    if (OpexRailNetProbeTurn90(s.prior, bit)) continue;
    if (OpexRailNetProbeOneWay(AIRail.GetSignalType(s.cur, next))
        && AIRail.GetSignalType(s.cur, s.prev) == AIRail.SIGNALTYPE_NONE) continue;
    job.open.append({ prev = s.cur, cur = next, prior = bit });
  }
}

/* Un pas indivisible : un etat de parcours, le releve des quais d'une gare,
 * ou une transition ligne/depart/tour. */
function OpexRailNetProbeAdvance(st)
{
  if (st.job != null) {
    if (st.job.head < st.job.open.len() && st.job.reached.len() < st.wanted.len()) {
      // Comme OpexSecondDepotReaches, ne pas suivre un ouvrage routier
      // de la compagnie dans le prolongement de la voie.
      local cur = st.job.open[st.job.head].cur;
      if (AIMap.IsValidTile(cur) && (AIBridge.IsBridgeTile(cur) || AITunnel.IsTunnelTile(cur))
          && !AITile.HasTransportType(cur, AITile.TRANSPORT_RAIL)) {
        st.job.head++;
        return;
      }
      OpexRailNetProbeVisit(st);
    } else {
      OpexRailNetProbeEndWalk(st);
    }
    return;
  }
  if (st.line != null && st.di < st.sources.len()) {
    OpexRailNetProbeStartWalk(st, st.sources[st.di], false, null);
    return;
  }
  if (st.line != null && st.si < st.stations.len()) {
    OpexRailNetProbeScanStation(st, st.stations[st.si]);
    st.si++;
    return;
  }
  if (st.line != null) {
    st.line = null;
    st.li++;
    return;
  }
  if (st.li < st.lines.len()) {
    if (!OpexRailNetProbePrepareLine(st, st.lines[st.li])) st.li++;
    return;
  }
  st.done = true;
}

/* Resume d'un tour, ecrit apres la mesure de la derniere tranche. */
function OpexRailNetProbeReport(st)
{
  OpexRailNetProbeLog("kind=tour lines=" + st.nLines + " depots=" + st.nDepots
    + " platforms=" + st.nPlatforms
    + " violations=" + st.nViolations + " lost_violations=" + st.nLostViolations
    + " plat_violations=" + st.nPlatViolations + " plat_lost_violations=" + st.nPlatLostViolations
    + " states=" + st.nStates + " slices=" + st.slices + " ops=" + st.ops
    + " ceiling=" + st.nCeiling + "/" + st.nLines
    + " max_step_ops=" + st.maxStepOps
    + " share_pct=" + RAIL_NET_PROBE + " days=" + (AIDate.GetCurrentDate() - st.start));
}

/* Un appel par passage de la boucle principale, en tete. Un passage n'est pas
 * un tick : en rail seul une tache longue occupe le passage pendant des
 * centaines de ticks. Le budget attribue a cette lecture est
 * donc une PART du temps de l'IA : RAIL_NET_PROBE pour cent des opcodes ecoules
 * depuis le passage precedent (ticks ecoules x OPS_PER_TICK) sont credites a
 * la sonde, qui enchaine les pas tant que son credit est positif, en
 * traversant les ticks s'il le faut. Le dernier pas peut laisser une dette,
 * retiree du credit suivant. Rien n'est credite entre deux tours : la sonde ne
 * coute que pendant un tour, et au plus la part demandee. */
function OpexRailNetProbeStep(owner)
{
  if (RAIL_NET_PROBE == 0) return;
  local st = RAIL_NET_PROBE_STATE;
  local now = AIController.GetTick();
  if (st == null || (st.done && st.month != owner._lastRepayMonth)) {
    local last = st == null ? now : st.lastTick;
    st = OpexRailNetProbeBegin(owner);
    st.lastTick = last;
    RAIL_NET_PROBE_STATE = st;
  }
  if (st.done) {
    st.lastTick = now;
    return;
  }
  st.credit += (now - st.lastTick) * OPS_PER_TICK * RAIL_NET_PROBE / 100;
  st.slices++;
  while (!st.done && st.credit > 0) {
    local mark = OpexOpsMeasureBegin();
    OpexRailNetProbeAdvance(st);
    local used = OpexOpsMeasureEnd(mark);
    st.credit -= used;
    st.ops += used;
    if (used > st.maxStepOps) st.maxStepOps = used;
  }
  st.lastTick = AIController.GetTick();
  if (st.done) OpexRailNetProbeReport(st);
}
