// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* RAIL-LOOP : doublement differe d'une ligne fret
 * SIMPLE en boucle a sens unique qui TRAVERSE ses deux gares.
 *
 * Voie 1 (existante) : sortie avant de la gare amont -> sortie avant de la
 * gare aval. Voie 2 (neuve) : sortie ARRIERE du quai aval -> sortie ARRIERE
 * du quai amont. Un quai ferroviaire OpenTTD est traversant : la rame entre
 * par un bout, s'arrete, ressort par l'autre bout, sans rebroussement. Toutes
 * les rames tournent dans le meme sens ; des PBS_ONEWAY espaces d'au moins
 * sept cases sur les deux voies donnent une cible bornee a 2..8 rames sur les ordres
 * partages existants (chargement complet amont, dechargement aval).
 *
 * Ce que ce module evite volontairement (causes des echecs du 3 novembre) :
 *  - aucun aiguillage de gorge ni quai parallele (virages a 90 degres,
 *    DIRECTIONAL_NO_SAFE_SWITCH_PAIR, NOPLATFORM ; DOUBLE-GROW :
 *    NO_PARALLEL_BAND, NO_NATIVE_STATION_SITES) ;
 *  - aucun embranchement de depot neuf (RDS : 26 rames perdues) : le depot
 *    primaire est garde, on lui ajoute au plus la courbe de sortie aval ;
 *  - la recherche de voie laisse _railSearch libre (motif search_in_progress). La
 *    recherche A* a son etat propre, avance d'une tranche bornee par passe
 *    de l'ordonnanceur et ne preempte ni ne bloque aucun projet ;
 *  - aucun refus de caisse bloquant (meme apres des refus repetes sur la
 *    meme ligne) : une ligne trop chere est reportee, le balayage continue.
 *
 * Etat transitoire owner._railLoopState (non sauvegarde). Les champs de
 * ligne railLoop* sont persistants : 1 = en cours (voie 2 posee si
 * railLoopTrack2 existe), 2 = boucle certifiee, -1 = echec avec delai. */

RAIL_LOOP_CURSOR <- 0;
/* Budgets 200/8000, plafond 8 rames, espacement 7 et delais 180/45/365 :
 * ces valeurs historiques limitent la duree des recherches et des attentes.
 * Les reprises de 30/60 jours, l'age de 180 jours, l'echeance
 * de 250 ticks IA, le devis x1.5, les 12 cases de voie 2 et les 16 lignes
 * par passe ci-dessous ont la meme limite de provenance. De meme pour la
 * marge d'espacement +2 et le multiplicateur 100 de report apres voie 2 conservee. */
RAIL_LOOP_SLICE <- 200;          // iterations A* par passe de l'ordonnanceur
RAIL_LOOP_BUDGET <- 8000;        // iterations A* au total pour la voie 2
/* Plafond de rames d'une boucle certifiee : OpexRailLoopCommit prend le nombre de
 * cantons moins deux, puis le borne ici. Deux cantons doivent rester libres
 * pour que les rames puissent circuler. Le plafond de huit rames est une
 * limite historique qui s'applique meme quand la boucle est plus longue.
 * La limite depend de l'espacement des signaux poses sur les deux voies.
 * Chaque voie apporte un canton de plus que son nombre de signaux.
 * La capacite retenue reste au moins egale a deux rames, meme si le
 * calcul donne une valeur inferieure pour une boucle courte. */
const LEGACY_RAIL_LOOP_MAX_TRAINS = 8;
RAIL_LOOP_MAX_TRAINS <- LEGACY_RAIL_LOOP_MAX_TRAINS;
RAIL_LOOP_MIN_SPACING <- 7;      // espacement minimal des PBS (cases)
RAIL_LOOP_ARM_DAYS <- 180;       // delai maximal pour armer la voie 1
RAIL_LOOP_GROW_DAYS <- 45;       // au plus une rame neuve par ligne et periode
RAIL_LOOP_RETRY_DAYS <- 365;

function OpexRailLoopLog(line, phase, detail)
{
  if (!DECISION_LOG) return;
  OpexDecide("RLOOP", "phase=" + phase
      + " line=" + ((line != null && ("lineId" in line)) ? line.lineId : -1)
      + " trains=" + ((line != null && ("trains" in line)) ? line.trains : -1)
      + (detail != "" ? " " + detail : ""));
}

/* Plan d'extremite ARRIERE d'un quai, au format du pathfinder
 * (anchor/step/length/station_exit/lead). Conventions de builder_rail.nut :
 * station_exit == anchor => lead = anchor - step ; sinon station_exit est la
 * derniere case du quai et lead = station_exit + step. */
function OpexRailLoopBackPlan(platform)
{
  if (platform == null || !("anchor" in platform) || !("step" in platform)
      || !("length" in platform) || !("station_exit" in platform)
      || !("lead" in platform) || platform.length < 2) return null;
  local endFar = platform.station_exit != platform.anchor;
  local backExit = endFar ? platform.anchor
      : platform.anchor + platform.step * (platform.length - 1);
  local backLead = endFar ? backExit - platform.step : backExit + platform.step;
  if (!AIMap.IsValidTile(backExit) || !AIMap.IsValidTile(backLead)
      || AIMap.DistanceManhattan(backExit, backLead) != 1
      || !AIRail.IsRailStationTile(backExit)
      || AIStation.GetStationID(backExit) != AIStation.GetStationID(platform.station_exit)
      || !AITile.IsBuildable(backLead)
      || AITile.GetSlope(backLead) != AITile.SLOPE_FLAT) return null;
  /* L'ancre du plan arriere est celle du quai : le sens est donne par
   * station_exit, comme pour un plan prepare par OpexPrepareRailRoute. */
  return { anchor = platform.anchor, step = platform.step, length = platform.length,
           direction = ("direction" in platform) ? platform.direction : -1,
           station_exit = backExit, lead = backLead };
}

/* Un quai partage (autre ligne qui y rebrousse) casserait le sens unique. */
function OpexRailLoopPlatformsExclusive(owner, line)
{
  foreach (other in owner._lines) {
    if (other == null || other == line || !("mode" in other) || other.mode != "rail") continue;
    foreach (key in ["platformA", "platformB", "platformA2", "platformB2"]) {
      if (!(key in other) || other[key] == null || !("anchor" in other[key])) continue;
      local a = other[key].anchor;
      if (a == line.platformA.anchor || a == line.platformB.anchor) return false;
    }
  }
  return true;
}

/* Sens de circulation de la voie 1 impose par le depot primaire : la courbe
 * existante doit etre AMONT (entree d'entretien) ; la courbe de sortie aval
 * sera ajoutee a l'armement. flow=+1 : index croissant (A->B). */
function OpexRailLoopDepotFlow(route, depot, preferred = 0)
{
  if (depot == null || !AIRail.IsRailDepotTile(depot)) return null;
  local front = AIRail.GetRailDepotFrontTile(depot);
  local n = route.len();
  /* Le depot primaire (OpexBuildDepot) touche la gare : chercher sur toute la voie. */
  for (local k = 1; k < n - 1; k++) {
    if (route[k] != front) continue;
    /* Reprise apres Load : la courbe de sortie aval a pu deja etre posee,
     * les deux courbes existent ; garder le sens enregistre. */
    if (preferred != 0 && AIRail.AreTilesConnected(route[k - preferred], front, depot))
      return { index = k, flow = preferred };
    if (AIRail.AreTilesConnected(route[k - 1], front, depot)) return { index = k, flow = 1 };
    if (AIRail.AreTilesConnected(route[k + 1], front, depot)) return { index = k, flow = -1 };
    return null;
  }
  return null;
}

/* Un PBS_ONEWAY deja pose a contre-sens bloquerait la boucle. Les signaux
 * de bloc et les PBS ordinaires se franchissent par l'arriere : acceptes. */
function OpexRailLoopRouteAccepts(route, flow)
{
  local n = route.len();
  for (local i = 1; i < n - 1; i++) {
    local t = route[i];
    if (!AIRail.IsRailTile(t) || AIRail.IsRailStationTile(t)) continue;
    local against = flow > 0 ? route[i + 1] : route[i - 1];
    if (AIMap.DistanceManhattan(against, t) == 1
        && AIRail.GetSignalType(t, against) == AIRail.SIGNALTYPE_PBS_ONEWAY) return false;
  }
  return true;
}

/* Avant toute depense : la sortie aval du depot et le PBS de garde entre
 * la gare amont et le depot doivent etre posables. Le front du depot doit
 * etre droit (aucun virage a 90 deg cree par la courbe de sortie). */
function OpexRailLoopArmPrecheck(route, depot, k, flow)
{
  local n = route.len();
  local front = route[k];
  if (AIMap.DistanceManhattan(route[k - 1], front) != 1
      || AIMap.DistanceManhattan(front, route[k + 1]) != 1
      || front - route[k - 1] != route[k + 1] - front) return "depot_front_curve";
  local downstream = route[k + flow];
  if (!AIRail.AreTilesConnected(depot, front, downstream)) {
    local shield = AIAccounting();
    local test = AITestMode();
    if (!AIRail.BuildRail(depot, front, downstream)) return "depot_exit";
  }
  /* PBS de garde facultatif : un depot colle a la gare n'a pas de case libre ;
   * la sortie a contre-sens exigerait de franchir un PBS_ONEWAY par l'arriere. */
  return "";
}

function OpexRailLoopTrainPrice(vehicle)
{
  if (!AIVehicle.IsValidVehicle(vehicle)) return -1;
  local price = 0;
  for (local i = 0; i < AIVehicle.GetNumWagons(vehicle); i++) {
    local engine = AIVehicle.GetWagonEngineType(vehicle, i);
    if (!AIEngine.IsBuildable(engine)) return -1;
    price += AIEngine.GetPrice(engine);
  }
  return price;
}

function OpexRailLoopLiveVehicles(line)
{
  local live = [];
  if (!("vehicles" in line) || line.vehicles == null) return live;
  foreach (v in line.vehicles) if (AIVehicle.IsValidVehicle(v)) live.append(v);
  return live;
}

function OpexRailLoopProtected(line, route)
{
  local blocked = {};
  foreach (tile in route) blocked[tile] <- true;
  foreach (platform in [line.platformA, line.platformB]) {
    for (local i = 0; i < platform.length; i++) blocked[platform.anchor + i * platform.step] <- true;
    blocked[platform.lead] <- true;
  }
  if (AIRail.IsRailDepotTile(line.depot)) {
    blocked[line.depot] <- true;
    blocked[AIRail.GetRailDepotFrontTile(line.depot)] <- true;
  }
  if ((RAIL_DEPOT_PLACE & 2) != 0 && ("depotB" in line) && line.depotB != null
      && AIRail.IsRailDepotTile(line.depotB)) {
    blocked[line.depotB] <- true;
    local frontB = AIRail.GetRailDepotFrontTile(line.depotB);
    if (AIMap.IsValidTile(frontB)) blocked[frontB] <- true;
  }
  if ((RAIL_DEPOT_PLACE & 8) != 0) {
    if (("midDepots" in line) && line.midDepots != null) {
      foreach (mt in line.midDepots) {
        if (mt != null && AIMap.IsValidTile(mt) && AIRail.IsRailDepotTile(mt)) {
          blocked[mt] <- true;
          local mf = AIRail.GetRailDepotFrontTile(mt);
          if (AIMap.IsValidTile(mf)) blocked[mf] <- true;
        }
      }
    }
    local mapX = AIMap.GetMapSizeX();
    local offsets = [1, -1, mapX, -mapX];
    for (local k = 1; k < route.len() - 1; k++) {
      local anchor = route[k];
      if (!AIRail.IsRailTile(anchor) || OpexTileTrackCount(anchor) <= 1) continue;
      foreach (off in offsets) {
        local nb = anchor + off;
        if (AIMap.IsValidTile(nb) && AIMap.DistanceManhattan(anchor, nb) == 1
            && AIRail.IsRailDepotTile(nb) && AIRail.GetRailDepotFrontTile(nb) == anchor) {
          blocked[nb] <- true;
          blocked[anchor] <- true;
        }
      }
    }
  }
  return blocked;
}

/* --- Admission ------------------------------------------------------------ */

function OpexRailLoopEligible(line, now)
{
  return line != null && ("lineId" in line) && ("mode" in line) && line.mode == "rail"
      && ("kind" in line) && line.kind == "freight"
      && ("vehicles" in line) && line.vehicles != null && line.vehicles.len() == 1
      && ("trains" in line) && line.trains == 1
      && (!("doubleTrack" in line) || line.doubleTrack == 0)
      && !(("tandemTrains" in line) && line.tandemTrains)
      && !(("scrapping" in line) && line.scrapping)
      && ("platformA" in line) && line.platformA != null
      && ("platformB" in line) && line.platformB != null
      && ("stationA" in line) && ("stationB" in line) && ("cargo" in line)
      && ("depot" in line) && line.depot != null
      && ("buildDate" in line) && now - line.buildDate >= 180
      && ("lastProfit" in line) && line.lastProfit > 0
      && (!("railLoop" in line) || line.railLoop == 0
          || (line.railLoop < 0 && ("railLoopRetry" in line) && now >= line.railLoopRetry));
}

/* Demarre la recherche de la voie 2 pour une ligne admissible. Ne pose rien. */
function OpexRailLoopBegin(owner, line, route, waiting, capacity)
{
  local now = AIDate.GetCurrentDate();
  local reject = "";
  if (route == null || !OpexDoubleGrowVerifyRoute(route, line.platformA, line.platformB))
    reject = "primary_route";
  else if (!OpexRailLoopPlatformsExclusive(owner, line)) reject = "shared_platform";
  local flowInfo = reject == "" ? OpexRailLoopDepotFlow(route, line.depot) : null;
  if (reject == "" && flowInfo == null) reject = "depot_flow";
  if (reject == "" && !OpexRailLoopRouteAccepts(route, flowInfo.flow)) reject = "oneway_against_flow";
  local railType = AIRail.GetRailType(line.depot);
  local oldType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(railType);
  if (reject == "" && AIRail.GetCurrentRailType() != railType) reject = "rail_type";
  if (reject == "") {
    local pre = OpexRailLoopArmPrecheck(route, line.depot, flowInfo.index, flowInfo.flow);
    if (pre != "") reject = pre;
  }
  local backA = reject == "" ? OpexRailFleetBackPlan(line.platformA) : null;
  local backB = reject == "" ? OpexRailFleetBackPlan(line.platformB) : null;
  if (reject == "" && backA == null) reject = "back_lead_A";
  if (reject == "" && backB == null) reject = "back_lead_B";
  local finder = null;
  local srcBack = null;
  local goalBack = null;
  local blocked = null;
  if (reject == "") {
    /* flow=+1 : voie 1 A->B, la voie 2 part de l'arriere de B vers l'arriere de A. */
    srcBack = flowInfo.flow > 0 ? backB : backA;
    goalBack = flowInfo.flow > 0 ? backA : backB;
    blocked = OpexRailLoopProtected(line, route);
    local ignored = [];
    foreach (tile, mark in blocked) {
      /* Les deux sorties arriere sont source et but : ne pas les fermer. */
      if (tile != srcBack.station_exit && tile != goalBack.station_exit) ignored.append(tile);
    }
    finder = OpexCreateRailLoopFinder([srcBack], [goalBack], ignored,
                                      OpexRailAstarWeight(line.distance));
    if (finder == null) reject = "pathfinder";
  }
  AIRail.SetCurrentRailType(oldType);
  /* RAIL-PLATFORM-EXTEND : mesure (et pose au niveau 2) avant le filtre du motif de refus. */
  if (RAIL_PLATFORM_EXTEND > 0) OpexRailPlatformExtendMeasure(owner, line, route, reject);
  if (reject != "") {
    line.rawset("railLoop", -1);
    line.rawset("railLoopRetry", now + RAIL_LOOP_RETRY_DAYS);
    OpexSaveProjectionInvalidate(owner, line);
    OpexRailLoopLog(line, "reject", "reason=" + reject + " waiting=" + waiting);
    return false;
  }
  owner._railLoopState = { phase = "search", line = line, route = route,
      flow = flowInfo.flow, depotIndex = flowInfo.index,
      srcBack = srcBack, goalBack = goalBack, blocked = blocked,
      railType = railType, pathfinder = finder, spent = 0,
      startDate = now, tiles2 = null, signals2 = 0 };
  line.rawset("railLoop", 1);
  OpexSaveProjectionInvalidate(owner, line);
  OpexRailLoopLog(line, "search", "flow=" + flowInfo.flow + " route=" + route.len()
      + " depot_index=" + flowInfo.index + " waiting=" + waiting + " capacity=" + capacity);
  return true;
}

/* Echec : jamais de demolition ici. Avant son raccordement, la voie 2 a deja
 * ete retiree par OpexRailLoopBuildSecondTrack. Ensuite, une rame peut y rouler
 * (sens unique correct) et la demolir l'isolerait. Une voie 2 conservee sans
 * armement reste une voie de retour a sens unique, sure pour une rame. */
function OpexRailLoopFail(owner, line, reason, keptTrack2)
{
  local route = owner._railLoopState != null ? owner._railLoopState.route : null;
  owner._railLoopState = null;
  if (line != null) {
    line.rawset("railLoop", -1);
    /* Avec une voie 2 posee, l'arriere des quais n'est plus libre : ne pas
     * relancer une admission vouee a back_lead. */
    line.rawset("railLoopRetry", AIDate.GetCurrentDate()
        + (keptTrack2 ? 100 * RAIL_LOOP_RETRY_DAYS : RAIL_LOOP_RETRY_DAYS));
  }
  OpexSaveProjectionInvalidate(owner, line);
  OpexRailLoopLog(line, "fail", "reason=" + reason + " kept_track2=" + (keptTrack2 ? 1 : 0));
  OpexRailPlatformExtendResume(owner, line, route, reason, keptTrack2);
}

/* --- Voie 2 ---------------------------------------------------------------- */

function OpexRailLoopBuildIndex(tiles, structures, i)
{
  local prev = tiles[i - 1];
  local cur = tiles[i];
  local next = tiles[i + 1];
  if (AIMap.DistanceManhattan(prev, cur) > 1) return true;  // autre tete d'ouvrage
  if (AIMap.DistanceManhattan(cur, next) > 1) {
    local kind = OpexPlannedStructureKind(structures, cur, next);
    if (kind == "tunnel" || (kind == null && AITunnel.GetOtherTunnelEnd(cur) == next))
      return AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
    local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(cur, next) + 1);
    OpexBridgeSortBySpeed(bridges);
    return !bridges.IsEmpty() && AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
  }
  return AIRail.BuildRail(prev, cur, next) && AIRail.AreTilesConnected(prev, cur, next);
}

/* rail_track_guard bit 1 : meme registre que OpexBuildTrack autour de la pose d'un index. */
function OpexRailLoopBuildIndexGuarded(rec, own, tiles, structures, i)
{
  if (rec == null) return OpexRailLoopBuildIndex(tiles, structures, i);
  local had = OpexRailTrackGuardBefore(rec, tiles, i, own);
  local ok = OpexRailLoopBuildIndex(tiles, structures, i);
  OpexRailTrackGuardAfter(rec, tiles, i, own, had, ok);
  return ok;
}

function OpexRailLoopRollbackSecond(tiles, blocked)
{
  OpexRailTrackGuardUndo(tiles, "rail_loop_track2", blocked);
  OpexAirInvalidateSiteValidity();
}

/* Pose des PBS_ONEWAY le long de `tiles` dans le sens `toward`, entre les
 * index lo et hi inclus, au plus un par fenetre de `spacing` cases. Une
 * fenetre sans case signalable (pont, aiguillage) allonge seulement le
 * canton : le sens unique reste garanti par les autres signaux. */
function OpexRailLoopSignalRun(tiles, lo, hi, toward, spacing, placed)
{
  local count = 0;
  if (toward > 0) {
    for (local k = lo; k <= hi; ) {
      local end = (k + spacing - 1 < hi) ? k + spacing - 1 : hi;
      local at = OpexRailDirPlaceSignalWindow(tiles, k, end, 1, 1, placed);
      if (at < 0) { k = end + 1; continue; }
      count++;
      k = at + spacing;
    }
  } else {
    for (local k = hi; k >= lo; ) {
      local end = (k - spacing + 1 > lo) ? k - spacing + 1 : lo;
      local at = OpexRailDirPlaceSignalWindow(tiles, k, end, -1, -1, placed);
      if (at < 0) { k = end - 1; continue; }
      count++;
      k = at - spacing;
    }
  }
  return count;
}

function OpexRailLoopSpacing(line)
{
  local trainTiles = ("platformLength" in line) ? line.platformLength : 3;
  return (trainTiles + 2 > RAIL_LOOP_MIN_SPACING) ? trainTiles + 2 : RAIL_LOOP_MIN_SPACING;
}

/* Fin de recherche : certification de la trace puis pose de la voie 2.
 * Ordre : cases interieures, PBS_ONEWAY, PUIS les deux raccords d'extremite.
 * La voie 2 n'est donc jamais accessible sans sa signalisation de sens. */
function OpexRailLoopBuildSecondTrack(owner, state, search)
{
  local line = state.line;
  local tiles = OpexResolveSearchTiles(search);
  local structures = OpexResolveSearchStructures(search);
  local n = tiles != null ? tiles.len() : 0;
  if (n < 12 || tiles[0] != state.srcBack.station_exit || tiles[1] != state.srcBack.lead
      || tiles[n - 2] != state.goalBack.lead || tiles[n - 1] != state.goalBack.station_exit)
    return "endpoints";
  /* Les deux raccords d'extremite sont des cases simples : un ouvrage qui
   * toucherait une gare la raccorderait avant la pose des PBS. */
  if (AIMap.DistanceManhattan(tiles[1], tiles[2]) != 1
      || AIMap.DistanceManhattan(tiles[n - 3], tiles[n - 2]) != 1) return "end_structure";
  if (!OpexJoinPathIsDedicated(tiles)) return "not_dedicated";
  for (local i = 1; i < n - 1; i++) if ((tiles[i] in state.blocked)) return "hits_primary";
  if (!OpexDoubleGrowTurnsSafe(tiles)) return "turn_90";
  local native = null;
  local trackCost = -1;
  {
    local account = AIAccounting();
    native = OpexTestRailTrack(tiles, structures);
    trackCost = account.GetCosts();
  }
  if (native == null || native.failed != 0) return "native_track";
  local live = OpexRailLoopLiveVehicles(line);
  local trainPrice = live.len() > 0 ? OpexRailLoopTrainPrice(live[0]) : -1;
  if (trainPrice < 0) return "train_price";
  if (RAIL_DENSIFY > 0) {
    local why = OpexRailDensifyTrackQuote(owner, state, tiles, trackCost);
    if (why != "") return why;
  }
  if (OpexAvailableCapital() < trackCost + trainPrice) {
    OpexRailLoopLog(line, "cash", "track=" + trackCost + " train=" + trainPrice
        + " available=" + OpexAvailableCapital());
    return "cash";
  }
  state.tiles2 = tiles;  // des maintenant : une sauvegarde pendant la pose note le trace (rail_loop_resume.nut)
  OpexAirInvalidateSiteValidity();
  local rec = OpexRailTrackGuardOpen(tiles);
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  /* 1. Cases interieures 2..n-3 : deconnectees des deux gares. */
  for (local i = 2; i <= n - 3; i++) {
    if (!OpexRailLoopBuildIndexGuarded(rec, own, tiles, structures, i)) {
      OpexRailLoopRollbackSecond(tiles, state.blocked);
      return "build_interior";
    }
  }
  /* 2. Sens unique de la voie 2 : index croissant. */
  local placed = [];
  local spacing = OpexRailLoopSpacing(line);
  local count2 = OpexRailLoopSignalRun(tiles, 3, n - 4, 1, spacing, placed);
  if (count2 < 1) {
    OpexRailLoopRollbackSecond(tiles, state.blocked);
    return "signals_track2";
  }
  /* 3. Raccords d'extremite, en dernier. */
  if (!OpexRailLoopBuildIndexGuarded(rec, own, tiles, structures, 1)
      || !OpexRailLoopBuildIndexGuarded(rec, own, tiles, structures, n - 2)
      || !OpexDoubleGrowVerifyRoute(tiles, state.srcBack, state.goalBack)) {
    OpexRailLoopRollbackSecond(tiles, state.blocked);
    return "build_ends";
  }
  state.signals2 = count2;
  state.trackCost <- trackCost;
  /* Persistant : un Load au milieu de l'armement retrouve la voie 2. */
  line.rawset("railLoopTrack2", tiles);
  line.rawset("railLoopFlow", state.flow);
  line.rawset("railLoopPbs2", count2);
  OpexSaveProjectionInvalidate(owner, line);
  OpexRailLoopLog(line, "track2", "tiles=" + n + " pbs=" + count2 + " cost=" + trackCost);
  return "";
}

/* --- Armement de la voie 1 -------------------------------------------------- */

/* Toutes les rames doivent rouler vers la gare AVAL de la voie 1 : elles
 * parcourent alors la voie 1 dans le sens des futurs PBS_ONEWAY. */
function OpexRailLoopArmSafe(line, flow)
{
  local downstream = AIStation.GetStationID(flow > 0 ? line.stationB : line.stationA);
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() == 0) return false;
  foreach (v in live) {
    if (AIVehicle.IsStoppedInDepot(v)) return false;
    local dest = AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT);
    if (!AIMap.IsValidTile(dest) || AIStation.GetStationID(dest) != downstream) return false;
  }
  return true;
}

function OpexRailLoopArm(owner, state)
{
  local line = state.line;
  local route = state.route;
  local n = route.len();
  local k = state.depotIndex;
  local flow = state.flow;
  local depot = line.depot;
  local front = route[k];
  /* rail_track_guard bit 2 : la voie 2 doit etre entiere avant le sens unique de la voie 1 ; une
   * voie 2 coupee (ouvrage disparu) laisserait les rames sans retour. Apres un Load, les plans de
   * quai ne sont plus en memoire : continuite seule. Echec : OpexRailLoopFail, voie 1 double sens. */
  {
    local whole = (state.srcBack != null && state.goalBack != null)
        ? OpexDoubleGrowVerifyRoute(state.tiles2, state.srcBack, state.goalBack)
        : OpexRailTrackInteriorWhole(state.tiles2, AICompany.ResolveCompanyID(AICompany.COMPANY_SELF));
    if (!whole) {
      OpexDecide("RAIL_TRACK_GUARD", "where=rail_loop_arm line=" + line.lineId + " action=refuse_arm"
          + " tiles2=" + (state.tiles2 != null ? state.tiles2.len() : 0));
      return "track2_cut";
    }
  }
  if (RAIL_DENSIFY > 0 && !OpexRailDensifyCanSpend(owner,
      (2 + n / OpexRailLoopSpacing(line)) * AIRail.GetBuildCost(state.railType, AIRail.BT_SIGNAL)
      + AIRail.GetBuildCost(state.railType, AIRail.BT_TRACK))) return "surplus";
  local downstreamTile = route[k + flow];
  /* Courbe de sortie aval du depot (l'entree amont existe deja). */
  local addedExit = false;
  if (!AIRail.AreTilesConnected(depot, front, downstreamTile)) {
    if (!AIRail.BuildRail(depot, front, downstreamTile)
        || !AIRail.AreTilesConnected(depot, front, downstreamTile)) return "depot_exit";
    addedExit = true;
  }
  local placed = [];
  local spacing = OpexRailLoopSpacing(line);
  /* Un PBS entre la gare amont et le depot interdit la sortie a contre-sens. */
  local guard = flow > 0
      ? OpexRailDirPlaceSignalWindow(route, k - 1, 2, -1, 1, placed)
      : OpexRailDirPlaceSignalWindow(route, k + 1, n - 3, 1, -1, placed);
  local count1 = -1;
  if (guard < 0) OpexDecide("RLOOP", "phase=guard_skip line=" + line.lineId + " k=" + k);
  {
    count1 = flow > 0
        ? OpexRailLoopSignalRun(route, k + 2, n - 3, 1, spacing, placed)
        : OpexRailLoopSignalRun(route, 2, k - 2, -1, spacing, placed);
  }
  if (count1 < 1) {
    OpexRailDirRollback([], placed);
    if (addedExit) AIRail.RemoveRail(depot, front, downstreamTile);
    return "signals_track1";
  }
  state.signals1 <- count1 + (guard >= 0 ? 1 : 0);
  return "";
}

/* --- Flotte ----------------------------------------------------------------- */

function OpexRailLoopClone(owner, line)
{
  /* rail_lost_guard bit 1 : pas de rame sur une ligne dont un train est perdu. */
  if (OpexRailLineLostBlocked(line, "loop_clone")) return null;
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() == 0 || !AIRail.IsRailDepotTile(line.depot)
      || !OpexRailVehicleSlotAvailable()) return null;
  local model = live[0];
  local price = OpexRailLoopTrainPrice(model);
  if (price < 0 || OpexAvailableCapital() < price) return null;
  if (!MODE_RAIL || !OpexModeAllowedByGame("rail")) return null;
  local train = AIVehicle.CloneVehicle(line.depot, model, true);
  if (!AIVehicle.IsValidVehicle(train)) return null;
  if (!AIVehicle.StartStopVehicle(train)) {
    AIVehicle.SellVehicle(train);
    return null;
  }
  line.vehicles.append(train);
  line.trains = line.vehicles.len();
  line.rawset("vehCount", line.vehicles.len());
  line.rawset("railLoopNextGrow", AIDate.GetCurrentDate() + RAIL_LOOP_GROW_DAYS);
  OpexSaveProjectionInvalidate(owner, line);
  return train;
}

function OpexRailLoopCommit(owner, state)
{
  local line = state.line;
  local blocks = state.signals1 + state.signals2 + 2;
  local cap = blocks - 2;
  if (cap > RAIL_LOOP_MAX_TRAINS) cap = RAIL_LOOP_MAX_TRAINS;
  if (cap < 2) cap = 2;
  line.rawset("railLoop", 2);
  line.rawset("railLoopBlocks", blocks);
  line.rawset("railLoopCap", cap);
  line.rawset("railLoopDate", AIDate.GetCurrentDate());
  owner._railLoopState = null;
  /* Avant l'achat : une sauvegarde pendant ses commandes doit porter la boucle finie. */
  OpexSaveProjectionInvalidate(owner, line);
  local train = OpexRailFleetCommitClone(owner, line);
  OpexRailLoopLog(line, "commit", "flow=" + state.flow + " pbs1=" + state.signals1
      + " pbs2=" + state.signals2 + " cap=" + cap
      + " second=" + (train != null ? train : -1));
}

/* Croissance d'une boucle certifiee : une rame si la cargaison attend une
 * rame pleine a la source, que la ligne gagne de l'argent et que le nombre
 * de cantons laisse au moins deux cantons libres. */
function OpexRailLoopGrow(owner, line, now)
{
  local cap = ("railLoopCap" in line) ? line.railLoopCap : 2;
  if (line.trains >= cap) return false;
  if (("railLoopNextGrow" in line) && now < line.railLoopNextGrow) return false;
  if (!("lastProfit" in line) || line.lastProfit <= 0) return false;
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() == 0) return false;
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return false;
  local capacity = AIVehicle.GetCapacity(live[0], line.cargo);
  local waiting = AIStation.GetCargoWaiting(station, line.cargo);
  if (capacity <= 0 || waiting < capacity) return false;
  local train = OpexRailLoopClone(owner, line);
  if (train == null) return false;
  OpexRailLoopLog(line, "grow", "waiting=" + waiting + " capacity=" + capacity
      + " cap=" + cap + " train=" + train);
  return true;
}

function OpexRailLoopResumeLine(owner, line, now)
{
  if (!("railLoopTrack2" in line)) return OpexRailLoopRestart(owner, line, now);
  local route = OpexDoubleGrowPrimaryRoute(line);
  local flowInfo = (route != null && ("railLoopFlow" in line))
      ? OpexRailLoopDepotFlow(route, line.depot, line.railLoopFlow) : null;
  if (flowInfo != null && ("railLoopFlow" in line) && flowInfo.flow == line.railLoopFlow) {
    if (!OpexRailLoopClearSignals(route, flowInfo.flow)) return false;
    owner._railLoopState = { phase = "arm", line = line, route = route,
        flow = flowInfo.flow, depotIndex = flowInfo.index,
        blocked = OpexRailLoopProtected(line, route), railType = AIRail.GetRailType(line.depot),
        tiles2 = line.railLoopTrack2,
        signals2 = ("railLoopPbs2" in line) ? line.railLoopPbs2 : 1, startDate = now, pathfinder = null,
        spent = 0, srcBack = null, goalBack = null };
    OpexRailLoopLog(line, "resume", "phase=arm");
    return true;
  }
  /* Voie 2 posee mais armement impossible : elle reste une voie de retour
   * sure, pas de nouvel essai. */
  line.rawset("railLoop", -1);
  line.rawset("railLoopRetry", now + 100 * RAIL_LOOP_RETRY_DAYS);
  OpexSaveProjectionInvalidate(owner, line);
  return false;
}

/* --- Points d'entree ---------------------------------------------------------- */

/* Appele en tete de _expandRailLines. true seulement si de l'argent a ete
 * depense (rame clonee) ; le demarrage d'une recherche ne consomme pas le
 * tour d'expansion. */
function OpexRailLoopSelect(owner, year)
{
  if (!MODE_RAIL || owner == null || owner._lines == null
      || owner._catalog == null || owner._lines.len() == 0) return false;
  local now = AIDate.GetCurrentDate();
  local count = owner._lines.len();
  /* Reprise apres Load : une voie 2 posee mais non armee reprend en armement ;
   * une recherche perdue recommence (rail_loop_resume.nut). */
  if (owner._railLoopState == null) {
    foreach (line in owner._lines) {
      if (line == null || !("railLoop" in line) || line.railLoop != 1) continue;
      if (OpexRailLoopResumeLine(owner, line, now)) break;
    }
  }
  /* Croissance des boucles certifiees d'abord. */
  foreach (line in owner._lines) {
    if (line == null || !("railLoop" in line) || line.railLoop != 2) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (OpexRailLoopGrow(owner, line, now)) return true;
  }
  if (owner._railLoopState != null) return false;
  local scan = count < 16 ? count : 16;
  for (local i = 0; i < scan; i++) {
    local line = owner._lines[(RAIL_LOOP_CURSOR + i) % count];
    if (!OpexRailLoopEligible(line, now)) continue;
    /* Ne pas creer de boucle sur la ligne dont on remplace la rame (la recherche
     * echouerait en primary_changed) ; mode 2 : ni sur une rame qui n'occupe pas son quai. */
    if (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId) continue;
    local station = AIStation.GetStationID(line.stationA);
    if (!AIStation.IsValidStation(station)) continue;
    local live = OpexRailLoopLiveVehicles(line);
    if (live.len() != 1) continue;
    local capacity = AIVehicle.GetCapacity(live[0], line.cargo);
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    if (capacity <= 0 || waiting < capacity) continue;
    /* Devis d'admission : voie 2 ~ 1,5 x la voie 1 + une rame. Un refus
     * reporte CETTE ligne et laisse le balayage continuer. */
    local route = OpexDoubleGrowPrimaryRoute(line);
    if (route == null) continue;
    local unit = AIRail.GetBuildCost(AIRail.GetRailType(line.depot), AIRail.BT_TRACK);
    local price = OpexRailLoopTrainPrice(live[0]);
    local quote = (unit > 0 && price >= 0) ? (route.len() * unit * 3) / 2 + price : -1;
    if (quote < 0 || OpexAvailableCapital() < quote) {
      line.rawset("railLoop", -1);
      line.rawset("railLoopRetry", now + 60);
      OpexSaveProjectionInvalidate(owner, line);
      OpexRailLoopLog(line, "defer", "reason=cash quote=" + quote
          + " available=" + OpexAvailableCapital());
      continue;
    }
    RAIL_LOOP_CURSOR = (RAIL_LOOP_CURSOR + i + 1) % count;
    OpexRailLoopBegin(owner, line, route, waiting, capacity);
    return false;
  }
  RAIL_LOOP_CURSOR = (RAIL_LOOP_CURSOR + scan) % count;
  return false;
}

/* Appele a chaque passe de l'ordonnanceur tant qu'un etat existe. Jamais
 * bloquant : une tranche A* bornee, ou un test d'armement, ou la pose. */
function OpexRailLoopStep(owner)
{
  local state = owner._railLoopState;
  if (state == null) return;
  local line = state.line;
  if (line == null || !("railLoop" in line) || line.railLoop != 1
      || (("scrapping" in line) && line.scrapping)) {
    OpexRailLoopFail(owner, line, "line_changed", state.tiles2 != null);
    return;
  }
  local oldType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(state.railType);
  if (AIRail.GetCurrentRailType() != state.railType) {
    AIRail.SetCurrentRailType(oldType);
    OpexRailLoopFail(owner, line, "rail_type", state.tiles2 != null);
    return;
  }
  if (state.phase == "search") {
    local result = OpexAdvanceRailPathfinder(state.pathfinder, state.spent, RAIL_LOOP_BUDGET,
                                             AIController.GetTick() + 250, RAIL_LOOP_SLICE);
    state.spent = result.iterations;
    if (!result.done) {
      AIRail.SetCurrentRailType(oldType);
      return;
    }
    state.pathfinder = null;
    if (result.path == null || result.path == false) {
      AIRail.SetCurrentRailType(oldType);
      OpexRailLoopFail(owner, line, "astar_" + result.stop + " iters=" + state.spent, false);
      return;
    }
    /* La carte a pu changer pendant la recherche : revalider la voie 1. */
    if (!OpexDoubleGrowVerifyRoute(state.route, line.platformA, line.platformB)
        || OpexRailLoopLiveVehicles(line).len() != 1) {
      AIRail.SetCurrentRailType(oldType);
      OpexRailLoopFail(owner, line, "primary_changed", false);
      return;
    }
    local why = OpexRailLoopBuildSecondTrack(owner, state, result);
    AIRail.SetCurrentRailType(oldType);
    if (why != "") {
      OpexRailLoopFail(owner, line, why, false);
      return;
    }
    state.phase = "arm";
    state.startDate = AIDate.GetCurrentDate();
    return;
  }
  if (state.phase == "arm") {
    if (AIDate.GetCurrentDate() - state.startDate > RAIL_LOOP_ARM_DAYS) {
      AIRail.SetCurrentRailType(oldType);
      OpexRailLoopFail(owner, line, "arm_timeout", true);
      return;
    }
    if (!OpexRailLoopArmSafe(line, state.flow)) {
      AIRail.SetCurrentRailType(oldType);
      return;
    }
    local why = OpexRailLoopArm(owner, state);
    if (why != "") {
      AIRail.SetCurrentRailType(oldType);
      OpexRailLoopFail(owner, line, why, true);
      return;
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0) {
      local liveMid = OpexRailLoopLiveVehicles(line);
      if (liveMid.len() > 0) {
        local engineId = AIVehicle.GetEngineType(liveMid[0]);
        local pLen = ("platformLength" in line) ? line.platformLength : 3;
        local clearA = OpexRailDepotThroatClearance(pLen, true);
        local clearB = clearA;
        local forb = OpexRailLoopProtected(line, state.route);
        local forb1 = {};
        foreach (fk, fv in forb) forb1[fk] <- fv;
        if (state.tiles2 != null) {
          foreach (t2 in state.tiles2) forb1[t2] <- true;
        }
        local sp1 = OpexRailDepotSpacing(state.route, engineId, state.flow);
        local start1 = state.flow > 0 ? state.depotIndex : (state.route.len() - 1 - clearB);
        local end1 = state.flow > 0 ? (state.route.len() - 1 - clearB) : state.depotIndex;
        local diag1 = {};
        local mid1 = OpexRailDepotBuildIntermediate(state.route, state.flow, clearA, clearB, forb1,
            sp1, start1, end1, null, line.lineId, { otherTiles = state.tiles2, strictSide = true },
            { requirePBS = true, track = "double", platformLength = pLen, hasEndDepot = true, diag = diag1 });
        local mid2 = [];
        if (state.tiles2 != null && state.tiles2.len() >= 5) {
          local forb2 = {};
          foreach (fk, fv in forb) forb2[fk] <- fv;
          foreach (mt in mid1) {
            forb2[mt] <- true;
            local mf = AIRail.GetRailDepotFrontTile(mt);
            if (AIMap.IsValidTile(mf)) forb2[mf] <- true;
          }
          local sp2 = OpexRailDepotSpacing(state.tiles2, engineId, 1);
          local diag2 = {};
          mid2 = OpexRailDepotBuildIntermediate(state.tiles2, 1, clearA, clearB, forb2,
              sp2, clearA + 1, state.tiles2.len() - 1 - clearB, null, line.lineId,
              { otherTiles = state.route, strictSide = true },
              { requirePBS = true, track = "double", platformLength = pLen, hasEndDepot = true, diag = diag2 });
        }
        if (mid1.len() > 0 || mid2.len() > 0) {
          if (!("midDepots" in line) || line.midDepots == null) line.midDepots <- [];
          foreach (mt in mid1) line.midDepots.append(mt);
          foreach (mt in mid2) line.midDepots.append(mt);
        }
        local existingMids = (("existing" in diag1) ? diag1.existing : 0)
            + (("midDepots" in line && line.midDepots != null) ? line.midDepots.len() : 0);
        if (existingMids == 0) {
          OpexRailDepotMidSkipLog(line.lineId, ("reason" in diag1) ? diag1.reason : "no_site", sp1.S, sp1.D, "double");
        }
      }
    }
    AIRail.SetCurrentRailType(oldType);
    OpexRailLoopCommit(owner, state);
    return;
  }
  AIRail.SetCurrentRailType(oldType);
}

/* --- RAIL-PLATFORM-EXTEND (etape A : mesure a blanc) -------------------------
 * Le plafond de wagons d'une ligne vient de la longueur du quai
 * (OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line)) = 2 x longueur - 1) et
 * line.platformLength n'est ecrit qu'a la construction. Mesure, sans rien
 * poser, de combien chaque quai pourrait s'allonger :
 * - vers l'avant, sur la voie d'acces : case de rail a nous, une seule piece
 *   dans l'axe du quai (ni courbe ni aiguillage), sans signal, sans depot
 *   accroche, et BuildRailStation jointe a la gare acceptee en AITestMode ;
 * - vers l'arriere : case sans rail, BuildRailStation jointe acceptee en
 *   AITestMode (terrain, pente et proprietaire juges par le jeu).
 * Une rame dans la case (ERR_VEHICLE_IN_THE_WAY) ne borne pas la geometrie :
 * la case compte, le journal le signale (veh=). Bornes du jeu seulement :
 * vehicle.max_train_length (meme borne que OpexRailGrowMaxTrainLength) et
 * station.station_spread, verifie par la commande elle-meme (union de la
 * gare, station_cmd.cpp CanExpandRailStation, voir OpexRailStationSpreadWindow) et
 * rappele au journal avec l'etendue de la gare dans l'axe du quai
 * (OpexRailStationTileBox). */

/* Annee de la derniere mesure par ligne : au plus une par ligne et par an.
 * Non sauvegarde : apres un chargement, une mesure de plus au pire. */
RAIL_PLATFORM_EXTEND_YEAR <- {};

/* Lignes dont la pose a ete sautee pour loop_search (rail_platform_extend=2) :
 * la recherche de voie 2 s'appuyait sur les sorties arriere. Non sauvegarde,
 * comme RAIL_PLATFORM_EXTEND_YEAR : apres un chargement, la reprise attend
 * la mesure annuelle. */
RAIL_PLATFORM_EXTEND_LOOP <- {};

/* Reprise (rail_platform_extend=2) : la recherche de voie 2 qui avait fait
 * sauter la pose a echoue sans laisser de voie 2. La mesure et la pose sont
 * relancees aussitot au lieu d'attendre l'annee suivante. Les echecs ou la
 * ligne ou la voie 1 ont change ne sont pas repris ; le trace de la voie 1
 * est revalide avant la mesure. */
function OpexRailPlatformExtendResume(owner, line, route, reason, keptTrack2)
{
  if (RAIL_PLATFORM_EXTEND < 2 || line == null || !("lineId" in line)
      || !(line.lineId in RAIL_PLATFORM_EXTEND_LOOP)) return false;
  delete RAIL_PLATFORM_EXTEND_LOOP[line.lineId];
  local why = "";
  if (keptTrack2) why = "kept_track2";
  else if (reason == "line_changed" || reason == "primary_changed" || reason == "rail_type") why = reason;
  else if (route == null || !("platformA" in line) || !("platformB" in line)
      || !OpexDoubleGrowVerifyRoute(route, line.platformA, line.platformB)) why = "route";
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=resume line=" + line.lineId + " loop_fail=" + reason
      + " why=" + (why == "" ? "none" : why));
  if (why != "") return false;
  if (line.lineId in RAIL_PLATFORM_EXTEND_YEAR) delete RAIL_PLATFORM_EXTEND_YEAR[line.lineId];
  return OpexRailPlatformExtendMeasure(owner, line, route, "loop_fail");
}

/* Rend { n, why, veh } : cases convertibles a partir de `first` dans le sens
 * `dir`, au plus `cap`, et le motif du premier refus ("cap" si la borne du
 * jeu arrete la marche). forward vrai : la case doit etre notre voie droite.
 * Appele sous AITestMode. */
function OpexRailPlatformExtendWalk(platform, stationId, first, dir, cap, forward)
{
  local out = { n = 0, why = "cap", veh = 0 };
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local offsets = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                   AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)];
  local t = first;
  for (local i = 0; i < cap; i++) {
    if (!AIMap.IsValidTile(t) || AIMap.DistanceManhattan(t, t - dir) != 1) {
      out.why = "map";
      return out;
    }
    if (forward) {
      if (!AIRail.IsRailTile(t)) {
        out.why = "not_rail";
        return out;
      }
      if (AITile.GetOwner(t) != self) {
        out.why = "owner";
        return out;
      }
      if (AIRail.GetRailTracks(t) != platform.direction) {
        out.why = "tracks";
        return out;
      }
      if (AIRail.GetSignalType(t, t + dir) != AIRail.SIGNALTYPE_NONE
          || AIRail.GetSignalType(t, t - dir) != AIRail.SIGNALTYPE_NONE) {
        out.why = "signal";
        return out;
      }
      local depot = false;
      foreach (off in offsets) {
        local nb = t + off;
        if (AIMap.IsValidTile(nb) && AIMap.DistanceManhattan(t, nb) == 1
            && AIRail.IsRailDepotTile(nb) && AIRail.GetRailDepotFrontTile(nb) == t) depot = true;
      }
      if (depot) {
        out.why = "depot";
        return out;
      }
    } else if (AIRail.IsRailTile(t) || AIRail.IsRailDepotTile(t)) {
      /* Lead arriere deja pose (voie 2, depot) : sa reprise releve de l'etape B. */
      out.why = "rail";
      return out;
    }
    if (!AIRail.BuildRailStation(t, platform.direction, 1, 1, stationId)) {
      if (AIError.GetLastError() != AIError.ERR_VEHICLE_IN_THE_WAY) {
        out.why = "cmd_" + AIError.GetLastErrorString();
        return out;
      }
      out.veh++;
    }
    out.n++;
    t += dir;
  }
  return out;
}

/* Faits d'une case pour le diagnostic not_rail (phase=probe). */
function OpexRailPlatformExtendTileFacts(name, t, stationId)
{
  if (t == null || !AIMap.IsValidTile(t)) return " " + name + "=invalid";
  return " " + name + "=" + t + " " + name + "_rail=" + (AIRail.IsRailTile(t) ? 1 : 0)
      + " " + name + "_stn=" + (AIRail.IsRailStationTile(t) ? 1 : 0)
      + " " + name + "_same=" + (AIStation.GetStationID(t) == stationId ? 1 : 0)
      + " " + name + "_bridge=" + (AIBridge.IsBridgeTile(t) ? 1 : 0)
      + " " + name + "_tunnel=" + (AITunnel.IsTunnelTile(t) ? 1 : 0)
      + " " + name + "_depot=" + (AIRail.IsRailDepotTile(t) ? 1 : 0)
      + " " + name + "_road=" + (AIRoad.IsRoadTile(t) ? 1 : 0);
}

/* Diagnostic not_rail (niveau 1, sous DECISION_LOG) : plan du quai, case
 * testee vers l'avant (fwd), case de l'autre cote de station_exit (opp),
 * lead, case derriere le quai (back), et nombre de cases du plan qui sont
 * bien des cases de quai de cette gare. Tranche entre tete de pont/tunnel et
 * convention de sens inversee. */
function OpexRailPlatformExtendProbe(line, platform, endName, stationId, dirFwd, backExit)
{
  local inPlan = 0;
  for (local i = 0; i < platform.length; i++) {
    local t = platform.anchor + platform.step * i;
    if (AIRail.IsRailStationTile(t) && AIStation.GetStationID(t) == stationId) inPlan++;
  }
  local lead = ("lead" in platform) ? platform.lead : null;
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=probe line=" + line.lineId + " end=" + endName
      + " anchor=" + platform.anchor + " step=" + platform.step + " length=" + platform.length
      + " station_exit=" + platform.station_exit + " lead=" + (lead == null ? -1 : lead)
      + " dir_fwd=" + dirFwd + " in_plan=" + inPlan
      + " lead_is_fwd=" + ((lead != null && lead == platform.station_exit + dirFwd) ? 1 : 0)
      + " lead_is_opp=" + ((lead != null && lead == platform.station_exit - dirFwd) ? 1 : 0)
      + OpexRailPlatformExtendTileFacts("fwd", platform.station_exit + dirFwd, stationId)
      + OpexRailPlatformExtendTileFacts("opp", platform.station_exit - dirFwd, stationId)
      + OpexRailPlatformExtendTileFacts("lead", lead, stationId)
      + OpexRailPlatformExtendTileFacts("back", backExit - dirFwd, stationId));
}

/* Un bout de la ligne : rend { fwd, back, whyFwd, whyBack, veh, stationId,
 * dirFwd, backExit } ou null si le quai n'a pas la forme attendue. Chaque
 * sens est mesure seul avec toute la borne `cap` : l'etape B choisit ensuite
 * la repartition. Journal phase=measure par bout. */
function OpexRailPlatformExtendEnd(line, platform, endName, cap)
{
  if (platform == null || !("anchor" in platform) || !("step" in platform)
      || !("length" in platform) || !("station_exit" in platform)
      || !("direction" in platform)) return null;
  local stationId = AIStation.GetStationID(platform.station_exit);
  if (!AIStation.IsValidStation(stationId)) return null;
  /* Conventions de OpexRailLoopBackPlan : station_exit == anchor => la voie
   * part en anchor - step ; sinon station_exit est la derniere case du quai.
   * La premiere case de voie est station_exit + dirFwd. L'autre bout du
   * quai sert de point de depart a la voie de retour. */
  local endFar = platform.station_exit != platform.anchor;
  local dirFwd = endFar ? platform.step : -platform.step;
  local backExit = endFar ? platform.anchor : platform.anchor + platform.step * (platform.length - 1);
  local box = OpexRailStationTileBox(stationId);
  local spread = AIGameSettings.GetValue("station.station_spread");
  local extent = -1;
  if (box != null) {
    extent = platform.direction == AIRail.RAILTRACK_NE_SW ? box.x1 - box.x0 + 1 : box.y1 - box.y0 + 1;
  }
  local res = null;
  {
    /* AIAccounting imbrique : bouclier du cout simule des commandes de test. */
    local shield = AIAccounting();
    local probe = AITestMode();
    local fwd = OpexRailPlatformExtendWalk(platform, stationId, platform.station_exit + dirFwd, dirFwd, cap, true);
    local back = OpexRailPlatformExtendWalk(platform, stationId, backExit - dirFwd, -dirFwd, cap, false);
    res = { fwd = fwd.n, back = back.n, whyFwd = fwd.why, whyBack = back.why, veh = fwd.veh + back.veh,
            stationId = stationId, dirFwd = dirFwd, backExit = backExit };
  }
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=measure line=" + line.lineId + " end=" + endName
      + " len=" + platform.length + " fwd=" + res.fwd + " back=" + res.back + " cap=" + cap
      + " spread=" + spread + " extent=" + extent + " veh=" + res.veh
      + " why_fwd=" + res.whyFwd + " why_back=" + res.whyBack);
  if (res.whyFwd == "not_rail") OpexRailPlatformExtendProbe(line, platform, endName, stationId, dirFwd, backExit);
  return res;
}

/* Mesure (rail_platform_extend >= 1) : lignes a rame au plafond nominal de
 * wagons, au plus une fois par ligne et par an. Le gain commun est le plus
 * petit des deux bouts : la rame doit tenir dans les deux. Niveau 1 : journal
 * seulement (sous DECISION_LOG). Niveau 2 : pose (OpexRailPlatformExtendBuild).
 * Rend true si une case de quai a ete posee. */
function OpexRailPlatformExtendMeasure(owner, line, route, reject)
{
  if (RAIL_PLATFORM_EXTEND <= 0 || (RAIL_PLATFORM_EXTEND < 2 && !DECISION_LOG)
      || line == null || !("lineId" in line)
      || !("platformLength" in line) || !("platformA" in line) || !("platformB" in line)
      || line.platformA == null || line.platformB == null) return false;
  local limit = OpexRailGrowMaxTrainLength(line);
  local wagonCap = OpexRailNominalMaxWagons(limit);
  if (!("wagons" in line) || line.wagons < wagonCap) return false;
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if ((line.lineId in RAIL_PLATFORM_EXTEND_YEAR) && RAIL_PLATFORM_EXTEND_YEAR[line.lineId] == year) return false;
  RAIL_PLATFORM_EXTEND_YEAR[line.lineId] <- year;
  local why = reject == "" ? "none" : reject;
  local maxTrain = AIGameSettings.GetValue("vehicle.max_train_length");
  local cap = maxTrain - line.platformLength;
  if (cap <= 0) {
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=summary line=" + line.lineId + " len=" + line.platformLength
        + " gain=0 why=max_train_length max_train=" + maxTrain + " reject=" + why);
    return false;
  }
  local oldType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(AIRail.GetRailType(line.platformA.station_exit));
  local a = OpexRailPlatformExtendEnd(line, line.platformA, "A", cap);
  local b = OpexRailPlatformExtendEnd(line, line.platformB, "B", cap);
  if (a == null || b == null) {
    AIRail.SetCurrentRailType(oldType);
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=summary line=" + line.lineId + " len=" + line.platformLength
        + " gain=0 why=platform_shape reject=" + why);
    return false;
  }
  local gainA = a.fwd + a.back < cap ? a.fwd + a.back : cap;
  local gainB = b.fwd + b.back < cap ? b.fwd + b.back : cap;
  local gain = gainA < gainB ? gainA : gainB;
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=summary line=" + line.lineId + " len=" + line.platformLength
      + " gain_a=" + gainA + " gain_b=" + gainB + " gain=" + gain
      + " wagons=" + line.wagons + " wagons_new=" + OpexRailNominalMaxWagons(limit + gain)
      + " cargo=" + (("cargo" in line) ? line.cargo : -1) + " reject=" + why);
  local built = false;
  if (RAIL_PLATFORM_EXTEND >= 2 && gain > 0) built = OpexRailPlatformExtendBuild(owner, line, route, reject, a, b, gain);
  AIRail.SetCurrentRailType(oldType);
  return built;
}

/* --- RAIL-PLATFORM-EXTEND (etape B : pose, rail_platform_extend=2) ---------
 * Ordre par bout : l'arriere d'abord, l'avant pour le reste. L'arriere ne
 * deplace que l'extremite morte du quai (anchor ou length) : station_exit,
 * lead, tete du trace (route[0], route[1]), gorge du depot et sorties de la
 * gare restent en place. L'avant deplace station_exit et lead, change la tete
 * du trace et raccourcit la gorge du depot : il ne sert que pour le reste. */

/* Motif de non-pose, "" si la ligne peut etre allongee. Memes exclusions que
 * Condition d'ajout de wagons au train de fret existant, une seule rame, wagons homogenes, ni tandem ni
 * double voie, ligne non reservee. Le refus RAIL-LOOP doit venir apres la
 * verification du trace et l'exclusivite des quais : "" (recherche de voie 2
 * lancee, qui s'appuie sur les sorties arriere), primary_route et
 * shared_platform ne sont pas allonges. */
function OpexRailPlatformExtendSkip(owner, line, route, reject)
{
  if (reject == "") return "loop_search";
  if (reject == "primary_route" || reject == "shared_platform") return reject;
  if (route == null) return "route";
  if (!("kind" in line) || line.kind != "freight") return "kind";
  if (line.vehicles.len() != 1 || !("trains" in line) || line.trains != 1) return "trains";
  if (OpexRailSecondaryWagons(line) > 0) return "wagons2";
  if (("tandemTrains" in line) && line.tandemTrains) return "tandem";
  if (("doubleTrack" in line) && line.doubleTrack != 0) return "double_track";
  if (("railLoopTrack2" in line) && line.railLoopTrack2 != null) return "track2";
  if (OpexIsRailGrowLineReserved(line)) return "reserved";
  if (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId) return "train_growth_busy";
  if (!("depot" in line) || line.depot == null || !AIRail.IsRailDepotTile(line.depot)) return "depot";
  return "";
}

/* Indice, dans le trace de la voie 1 (route[0] = station_exit de A), de la
 * case d'entree du depot ; -1 si elle n'y est pas. */
function OpexRailPlatformExtendDepotIndex(line, route)
{
  local front = AIRail.GetRailDepotFrontTile(line.depot);
  for (local i = 0; i < route.len(); i++) {
    if (route[i] == front) return i;
  }
  return -1;
}

/* Cases a poser a un bout : `back` derriere le quai puis `fwd` sur la voie
 * d'acces, dans l'ordre de pose (chaque case touche la precedente ou le quai). */
function OpexRailPlatformExtendTiles(platform, e, back, fwd)
{
  local out = { back = [], fwd = [] };
  for (local k = 1; k <= back; k++) out.back.append(e.backExit - e.dirFwd * k);
  for (local k = 1; k <= fwd; k++) out.fwd.append(platform.station_exit + e.dirFwd * k);
  return out;
}

/* Devis d'un bout en AITestMode sous AIAccounting : { cost, veh, err }. */
function OpexRailPlatformExtendQuote(platform, e, tiles)
{
  local out = { cost = 0, veh = 0, err = "" };
  local acc = AIAccounting();
  local test = AITestMode();
  foreach (list in [tiles.back, tiles.fwd]) {
    foreach (t in list) {
      if (AIRail.BuildRailStation(t, platform.direction, 1, 1, e.stationId)) continue;
      if (AIError.GetLastError() == AIError.ERR_VEHICLE_IN_THE_WAY) out.veh++;
      else if (out.err == "") out.err = AIError.GetLastErrorString();
    }
  }
  out.cost = acc.GetCosts();
  return out;
}

/* Pose reelle d'une serie contigue, case par case, arret au premier refus :
 * rend { n, cost, err }. Jamais de demolition : ce qui est pose reste. */
function OpexRailPlatformExtendLay(platform, stationId, list)
{
  local out = { n = 0, cost = 0, err = "" };
  local acc = AIAccounting();
  local exec = AIExecMode();
  foreach (t in list) {
    if (!AIRail.BuildRailStation(t, platform.direction, 1, 1, stationId)) {
      out.err = AIError.GetLastErrorString();
      break;
    }
    out.n++;
  }
  out.cost = acc.GetCosts();
  return out;
}

/* Le plan decrit exactement les cases posees : l'arriere recule anchor (quai
 * a sortie lointaine) ou allonge seulement length (sortie sur anchor) ;
 * l'avant avance station_exit et lead de `fwd` cases, et anchor avec eux
 * quand anchor est la sortie. */
function OpexRailPlatformExtendApply(platform, e, back, fwd)
{
  local endFar = platform.station_exit != platform.anchor;
  if (endFar) platform.anchor = platform.anchor - e.dirFwd * back;
  else platform.anchor = platform.anchor + e.dirFwd * fwd;
  platform.station_exit = platform.station_exit + e.dirFwd * fwd;
  if ("lead" in platform) platform.lead = platform.lead + e.dirFwd * fwd;
  platform.length = platform.length + back + fwd;
}

/* Cases du plan qui sont des cases de quai de `stationId`. */
function OpexRailPlatformExtendInPlan(platform, stationId)
{
  local n = 0;
  for (local i = 0; i < platform.length; i++) {
    local t = platform.anchor + platform.step * i;
    if (AIRail.IsRailStationTile(t) && AIStation.GetStationID(t) == stationId) n++;
  }
  return n;
}

/* Etape C : allonger si RAIL-GROW ajoutera des wagons.
 * Memes juges : la demande (OpexRailGrowWants, sinon why=no_want),
 * la taille visee (OpexRailFillTarget, bornee par le plafond de la nouvelle
 * longueur) et la traction (OpexRailGrowEquipment pour un wagon de plus,
 * OpexRailFillPlan au-dela). On garde la plus grande rame utile et le plus
 * petit allongement qui la porte ; aucune rame utile : why=traction.
 * Rend { gain, why, fields } ; why == "" si l'allongement sert. */
function OpexRailPlatformExtendUseful(line, gain)
{
  local out = { gain = 0, why = "", fields = "" };
  local vehicle = line.vehicles[0];
  local station = AIStation.GetStationID(line.stationA);
  if (!AIVehicle.IsValidVehicle(vehicle) || !AIStation.IsValidStation(station)) {
    out.why = "consist";
    return out;
  }
  local number = AIVehicle.GetNumWagons(vehicle) - 1;
  local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
  local wagon = (number < 1 || !AIEngine.IsWagon(wagonId)) ? null : OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
  local current = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  if (wagon == null || wagon.capacity <= 0 || current == null) {
    out.why = "consist";
    return out;
  }
  local waiting = AIStation.GetCargoWaiting(station, line.cargo);
  local capacity = AIVehicle.GetCapacity(vehicle, line.cargo);
  /* Etape D : la demande est la memoire de RAIL-GROW (railGrowWant, note par
   * OpexRailGrowNoteWant a chaque examen de la rame) si elle date de moins que la
   * reprise de l'allongement (RAIL_LOOP_RETRY_DAYS), sinon le juge instantane. */
  local now = AIDate.GetCurrentDate();
  local noted = ("railGrowWant" in line) && now - line.railGrowWant < RAIL_LOOP_RETRY_DAYS;
  local noteAge = ("railGrowWant" in line) ? (now - line.railGrowWant).tostring() : "none";
  if (!noted && !OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)) {
    out.why = "no_want";
    out.fields = OpexRailGrowWantsFields(line, vehicle, wagon, number, waiting, capacity)
        + " note_age=" + noteAge;
    return out;
  }
  local limitOld = OpexRailGrowMaxTrainLength(line);
  local capNew = OpexRailNominalMaxWagons(limitOld + gain);
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(current, wagon, number, distance);
  local target = OpexRailFillTarget(line, wagon, number, capNew, speed);
  if (target <= number) {
    /* Rame deja au plafond de la nouvelle longueur (NewGRF ou wagons hors norme). */
    out.why = "cap";
    out.fields = " wagons=" + number + " cap_new=" + capNew;
    return out;
  }
  local kDec = OpexRailGrowDiscountFactor();
  local useful = number;
  /* Traction : juge de RAIL-GROW, de la plus grande rame visee a +1 wagon. */
  for (local n = target; n > number && useful == number; n--) {
    if (OpexRailGrowEquipment(line, vehicle, wagon, number, n, waiting, kDec) != null) useful = n;
  }
  if (useful == number) {
    /* Debit de la rame en service et du +1 wagon avec la meme locomotive :
     * la regle RAIL-GROW refuse nextSpeed * n <= speed * number. */
    out.why = "traction";
    out.fields = " wagons=" + number + " target=" + target + " cap_new=" + capNew
        + " speed=" + speed.tointeger()
        + " speed_plus=" + OpexRailEffectiveSpeed(current, wagon, number + 1, distance).tointeger()
        + " engine=" + AIVehicle.GetEngineType(vehicle);
    return out;
  }
  local need = 1;
  while (need < gain && OpexRailNominalMaxWagons(limitOld + need) < useful) need++;
  out.gain = need;
  out.fields = " wagons=" + number + " target=" + target + " useful=" + useful + " cap_new=" + capNew
      + " want=" + (noted ? "note" : "now") + " note_age=" + noteAge;
  return out;
}

/* Pose du gain commun `gain` (deja borne par vehicle.max_train_length -
 * platformLength). Rend true si une case a ete posee. */
function OpexRailPlatformExtendBuild(owner, line, route, reject, a, b, gain)
{
  local skip = OpexRailPlatformExtendSkip(owner, line, route, reject);
  if (skip == "loop_search") RAIL_PLATFORM_EXTEND_LOOP[line.lineId] <- true;
  if (skip != "") {
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=skip line=" + line.lineId + " gain=" + gain + " why=" + skip);
    return false;
  }
  local use = OpexRailPlatformExtendUseful(line, gain);
  if (use.why != "") {
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=skip line=" + line.lineId + " gain=" + gain
        + " why=" + use.why + use.fields);
    return false;
  }
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=useful line=" + line.lineId + " gain_geom=" + gain
      + " gain=" + use.gain + use.fields);
  gain = use.gain;
  /* Gorge du depot : la construction laisse OpexRailDepotThroatClearance(longueur)
   * cases entre station_exit et l'entree du depot, et RAIL-DENSIFY la relit
   * avec line.platformLength. L'avant est refuse s'il la ferait passer sous la
   * formule pour la nouvelle longueur : on garde la regle de la construction
   * plutot que d'en inventer une autre. */
  local depotIndex = OpexRailPlatformExtendDepotIndex(line, route);
  local last = route.len() - 1;
  local g = gain;
  local splitA = null;
  local splitB = null;
  local clearance = 0;
  while (g > 0) {
    clearance = OpexRailDepotThroatClearance(line.platformLength + g, false);
    local roomA = depotIndex < 0 ? a.fwd : depotIndex - clearance;
    local roomB = depotIndex < 0 ? b.fwd : last - depotIndex - clearance;
    if (roomA > a.fwd) roomA = a.fwd;
    if (roomB > b.fwd) roomB = b.fwd;
    if (roomA < 0) roomA = 0;
    if (roomB < 0) roomB = 0;
    local backA = a.back < g ? a.back : g;
    local backB = b.back < g ? b.back : g;
    if (g - backA <= roomA && g - backB <= roomB) {
      splitA = { back = backA, fwd = g - backA };
      splitB = { back = backB, fwd = g - backB };
      break;
    }
    g--;
  }
  if (splitA == null) {
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=skip line=" + line.lineId + " gain=" + gain
        + " why=depot_throat depot_index=" + depotIndex + " route=" + route.len());
    return false;
  }
  local tilesA = OpexRailPlatformExtendTiles(line.platformA, a, splitA.back, splitA.fwd);
  local tilesB = OpexRailPlatformExtendTiles(line.platformB, b, splitB.back, splitB.fwd);
  local quoteA = OpexRailPlatformExtendQuote(line.platformA, a, tilesA);
  local quoteB = OpexRailPlatformExtendQuote(line.platformB, b, tilesB);
  local quote = quoteA.cost + quoteB.cost;
  local why = "";
  if (quoteA.err != "" || quoteB.err != "") why = "test";
  else if (quoteA.veh + quoteB.veh > 0) why = "vehicle";
  /* Meme regle de caisse que l'admission RAIL-LOOP : capital disponible. */
  else if (OpexAvailableCapital() < quote) why = "cash";
  if (why != "") {
    /* Report : le refus RAIL-LOOP qui suit pose railLoopRetry (RAIL_LOOP_RETRY_DAYS). */
    OpexDecide("RAIL_PLATFORM_EXTEND", "phase=skip line=" + line.lineId + " gain=" + g
        + " why=" + why + " quote=" + quote + " available=" + OpexAvailableCapital()
        + " veh=" + (quoteA.veh + quoteB.veh) + " err_a=" + quoteA.err + " err_b=" + quoteB.err);
    return false;
  }
  local lenOld = line.platformLength;
  local capOld = OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line));
  local stnA = AIStation.GetStationID(line.stationA);
  local stnB = AIStation.GetStationID(line.stationB);
  local builtA = OpexRailPlatformExtendEndBuild(line, line.platformA, "A", a, tilesA);
  local builtB = OpexRailPlatformExtendEndBuild(line, line.platformB, "B", b, tilesB);
  local grown = builtA.n < builtB.n ? builtA.n : builtB.n;
  line.platformLength = lenOld + grown;
  local capNew = OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line));
  /* Ordres : AIOrder vise les StationID des deux bouts, qui ne doivent pas changer. */
  local stnOk = AIStation.GetStationID(line.stationA) == stnA && AIStation.GetStationID(line.stationB) == stnB
      && AIStation.GetStationID(line.platformA.station_exit) == stnA
      && AIStation.GetStationID(line.platformB.station_exit) == stnB;
  local inA = OpexRailPlatformExtendInPlan(line.platformA, stnA);
  local inB = OpexRailPlatformExtendInPlan(line.platformB, stnB);
  local newRoute = OpexDoubleGrowPrimaryRoute(line);
  local routeOk = newRoute != null && OpexDoubleGrowVerifyRoute(newRoute, line.platformA, line.platformB)
      && newRoute[0] == line.platformA.station_exit && newRoute[1] == line.platformA.lead;
  local newDepot = newRoute == null ? -1 : OpexRailPlatformExtendDepotIndex(line, newRoute);
  if (builtA.n + builtB.n > 0) OpexSaveProjectionInvalidate(owner, line);
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=done line=" + line.lineId + " len_old=" + lenOld
      + " len_new=" + line.platformLength + " len_a=" + line.platformA.length + " len_b=" + line.platformB.length
      + " wagons_cap_old=" + capOld + " wagons_cap_new=" + capNew + " wagons=" + line.wagons
      + " route_ok=" + (routeOk ? 1 : 0) + " stations_ok=" + (stnOk ? 1 : 0)
      + " in_plan_a=" + inA + " in_plan_b=" + inB
      + " depot_index_old=" + depotIndex + " depot_index_new=" + newDepot + " clearance=" + clearance
      + " cost=" + (builtA.cost + builtB.cost) + " quote=" + quote + " reject=" + reject);
  return builtA.n + builtB.n > 0;
}

/* Pose d'un bout (arriere puis avant), mise a jour du plan sur les cases
 * reellement posees, journal phase=build. Rend { n, cost }. */
function OpexRailPlatformExtendEndBuild(line, platform, endName, e, tiles)
{
  local back = OpexRailPlatformExtendLay(platform, e.stationId, tiles.back);
  /* L'avant ne part que si l'arriere est complet : sinon la longueur commune
   * est deja bornee par ce bout et l'avant toucherait la tete pour rien. */
  local fwd = { n = 0, cost = 0, err = "" };
  if (back.n == tiles.back.len()) fwd = OpexRailPlatformExtendLay(platform, e.stationId, tiles.fwd);
  OpexRailPlatformExtendApply(platform, e, back.n, fwd.n);
  local ok = back.n == tiles.back.len() && fwd.n == tiles.fwd.len();
  local err = back.err != "" ? back.err : fwd.err;
  OpexDecide("RAIL_PLATFORM_EXTEND", "phase=build line=" + line.lineId + " end=" + endName
      + " fwd=" + fwd.n + " back=" + back.n + " cost=" + (back.cost + fwd.cost)
      + " ok=" + (ok ? 1 : 0) + " err=" + (err == "" ? "none" : err));
  return { n = back.n + fwd.n, cost = back.cost + fwd.cost };
}
