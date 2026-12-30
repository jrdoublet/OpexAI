// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Trajets longs de biens, calcules separement des paires ordinaires.
 * Toujours actif. Fenetres de
 * six mois CLOS observes sur sept mois au plus ; aucun mois absent impute.
 * Ni stock transforme en debit, ni croissance promise.
 * Budget cooperatif : une unite native/economique peut depasser le plafond. */
/* Fenetres 6/3 mois et quotas 64 usines, 8 villes, 8 lignes par observation :
 * bornes historiques, sans calibration documentee,
 * etape 31 P3-3. Les quotas de cache/lots ci-dessous sont egalement fixes. */
const LONG_GOODS_OBS_WINDOW = 6;
const LONG_GOODS_OBS_MAX_AGE = 3;
const LONG_GOODS_MAX_FACTORIES = 64;
LONG_GOODS_SLICE_OPS <- 20000;
const LONG_GOODS_TOWNS_PER_PASS = 8;
/* Curseurs sauvegardes par paire/geometrie. Seuls les indices des plans sont
 * gardes : toute preuve physique est recalculee avant admission/construction. */
LONG_GOODS_SITE_CACHE <- {};
LONG_GOODS_JOIN_CURSOR <- {};
/* geometrie (ancre:longueur:axe:sortie:cote) deja
 * refusee a la sonde parce qu'un quai prolonge une piece a nous. Valeur = { end,
 * dx, dy, direction } du quai fautif. Pas de duree : la memoire vaut tant que
 * OpexLongGoodsCheckForeignBack le constate encore sur la meme case, et tombe des que la
 * piece a nous n'y est plus (retrait, rachat). Non sauvegardee. */
LONG_GOODS_FOREIGN_MEMO <- {};
const LONG_GOODS_SITE_CACHE_MAX = 128;
LONG_GOODS_SITE_TOTAL_OPS <- 240000;
LONG_GOODS_JOIN_TOTAL_OPS <- 80000;
const LONG_GOODS_FUNNEL_BATCH = 5;
const LONG_GOODS_FUNNEL_ANCHORS = 256;

function OpexIsLongGoodsCandidate(candidate)
{
  return candidate != null
      && ("v233LongGood" in candidate) && candidate.v233LongGood;
}

/* candidat de biens longue distance dont la ville de destination peut deja etre
 * desservie par le rail. La gare B n'est pas posee sur candidate.dst (centre de la
 * ville) mais sur le site retenu par l'entonnoir de biens longue distance. Accepte le candidat ou le
 * projet qui l'enveloppe (payload). */
function OpexLongGoodsSharedDest(p)
{
  if (p == null) return false;
  if (OpexIsLongGoodsCandidate(p)) return true;
  return ("payload" in p) && OpexIsLongGoodsCandidate(p.payload);
}

function OpexLongGoodsLog(event, fields)
{
  if (DECISION_LOG) OpexDecide("V233L_" + event, fields);
}

/* sur une boucle de biens longue distance, la voie 1 est a sens unique A->B
 * et la voie 2 B->A. Le depot de voie 1 ne rejoint A qu'a contresens ; le
 * depot de voie 2 garde toujours son lien cote A, donc dans le sens de la
 * voie. Rend le depot ou faire naitre un train dont le premier ordre est A :
 * depot de voie 1 hors boucle, depot de voie 2 sur une boucle,
 * -1 si la boucle n'a pas de depot de voie 2 valide (aucun achat). */
function OpexLongGoodsLoopDepot(line)
{
  if (line == null) return -1;
  local depot1 = ("depot" in line) && line.depot != null ? line.depot : -1;
  local loop = ("v181Loop" in line) && line.v181Loop
      && ("doubleTrack" in line) && line.doubleTrack == 1;
  if (!loop) return depot1;
  if (("depot2" in line) && line.depot2 != null && AIRail.IsRailDepotTile(line.depot2)) return line.depot2;
  return -1;
}

/* Renouvellement de locomotive sur une boucle (cas observe,
 * 10 trains perdus sur 20) : la rame neuve nee au depot de voie 2 part vers la gare
 * en aval de cette voie (B->A, donc A), pas sur l'ordre courant de l'ancienne rame
 * (souvent B). L'ordre est rendu par OpexRailLoopDownstreamOrder (builder_rail.nut). */

/* boucle ferroviaire a double voie (voie 1 A->B, voie 2 B->A, signaux
 * PBS a sens unique). Memes criteres que OpexLongGoodsLoopDepot. */
function OpexLongGoodsIsLoopLine(line)
{
  return line != null && ("v181Loop" in line) && line.v181Loop
      && ("doubleTrack" in line) && line.doubleTrack == 1;
}

/* Depot de la boucle elle-meme : depot de voie 1 ou de voie 2. Un train y entre dans
 * le sens de sa voie et en ressort dans ce sens, vers la gare que rend
 * OpexRailLoopDownstreamOrder. Tout autre depot (pose plus tard pres d'une gorge de gare)
 * peut ne sortir que sur la voie de sens oppose. */
function OpexLongGoodsIsLoopDepot(line, depot)
{
  if (line == null || depot == null || depot < 0) return false;
  return (("depot" in line) && line.depot != null && depot == line.depot)
      || (("depot2" in line) && line.depot2 != null && depot == line.depot2);
}

/* Entretien des rames en boucle (incident observe,
 * 7 trains perdus) : sans ordre de depot, OpenTTD envoie un train a l'entretien
 * automatique au depot le plus proche (Vehicle::NeedsAutomaticServicing, desactive
 * des que la liste contient un ordre de depot). Un train charge vers B trouve ainsi,
 * par l'aiguillage de gorge, un depot pose sur la voie 2
 * dont la seule sortie praticable part vers A. Il est alors perdu. Chaque
 * groupe d'ordres de la boucle recoit en fin de liste un ordre d'entretien si besoin
 * au depot de voie 2 : [A, B, D2]. A et B gardent leurs indices ; les ordres sont
 * cherches par gare ailleurs. Depuis le bit 4 (fige le 20/12 avec le masque 7), le depot
 * vise doit avoir son double raccord : voir OpexLongGoodsAdjustServiceDepotOrders, qui fait la pose.
 * Rend le nombre d'ordres ajoutes. */
function OpexLongGoodsUpdateLoopServiceOrders(line)
{
  if (!OpexLongGoodsIsLoopLine(line)) return 0;
  if (!("vehicles" in line) || line.vehicles == null) return 0;
  return OpexLongGoodsAdjustServiceDepotOrders(line);
}

/* Acces au depot dans les deux sens. Un depot de voie 2 a un seul raccord
 * peut accepter l'achat de nouvelles rames alors que les trains deja en ligne
 * ne peuvent plus l'atteindre pour l'entretien.
 *
 * Sens des voies, lu dans le code :
 * - tiles1 et tiles2 vont toutes deux de A vers B (OpexTraceTrackTiles(stationA, ...,
 *   stationB) et (stationA2, ..., stationB2) dans OpexConvertDoubleTrackToLoop) ;
 * - OpexConvertDoubleTrackToLoop pose les PBS_ONEWAY de la voie 1 avec front = tiles1[k - 1]
 *   (le train arrive du cote A : voie 1 de A vers B) et ceux de la voie 2 avec
 *   front = tiles2[k + 1] (le train arrive du cote B : voie 2 de B vers A) ;
 * - OpexRailDepotTryAtAnchor raccorde toujours le depot a prev = tiles[index - 1], donc
 *   du cote A, et ne raccorde next (cote B) qu'en mode bidirectionnel ou en ligne droite
 *   sans virage a 90 degres. La conversion en sens unique vient apres la pose du depot.
 * Consequences : un depot de voie 2 a un seul raccord (cote A = aval) est en sortie
 * seule : on en sort vers A dans le flux, on n'y entre qu'a contresens. Un depot de
 * voie 1 a un seul raccord (cote A = amont) est en entree seule : on y entre dans le
 * flux, on n'en ressort que vers A, contre les signaux a sens unique.
 * Un train y entre dans le sens de sa voie ET en ressort dans ce sens si et seulement
 * si le depot est raccorde aux deux voisines de sa tuile de front sur la voie
 * traversante (amont pour entrer, aval pour sortir), quel que soit le sens de la voie :
 * le test ne depend donc ni de tiles1/tiles2 ni d'un etat memorise a la construction,
 * et couvre les lignes deja construites comme les parties rechargees. */

/* Raccords d'un depot ferroviaire a sa voie traversante, lus sur la carte :
 * -1 si la tuile n'est pas un depot ferroviaire, 0 sans raccord, 1 avec un seul cote
 * (ou plusieurs cotes qui ne forment pas une meme voie traversante), 2 quand deux
 * voisines de la tuile de front sont raccordees au depot et reliees entre elles par
 * cette tuile. Cout : au plus 4 + 6 appels AIRail.AreTilesConnected, sans cache (la
 * geometrie peut changer ; rien a sauvegarder ni a recalculer au chargement). */
function OpexLongGoodsDepotLinks(depot)
{
  if (depot == null || !AIMap.IsValidTile(depot) || !AIRail.IsRailDepotTile(depot)) return -1;
  local front = AIRail.GetRailDepotFrontTile(depot);
  if (!AIMap.IsValidTile(front)) return 0;
  local linked = [];
  foreach (d in [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1)]) {
    foreach (n in [front + d, front - d]) {
      if (n == depot || !AIMap.IsValidTile(n) || AIMap.DistanceManhattan(front, n) != 1) continue;
      if (AIRail.AreTilesConnected(n, front, depot)) linked.append(n);
    }
  }
  for (local i = 0; i < linked.len(); i++) {
    for (local j = i + 1; j < linked.len(); j++) {
      if (AIRail.AreTilesConnected(linked[i], front, linked[j])) return 2;
    }
  }
  return linked.len() > 0 ? 1 : 0;
}

/* Un train de la boucle peut entrer dans ce depot dans le sens de sa voie et en
 * ressortir dans ce sens : un raccord amont et un raccord aval (voir plus haut). */
function OpexLongGoodsDepotTwoWay(depot)
{
  return OpexLongGoodsDepotLinks(depot) == 2;
}

/* l'ordre d'entretien si besoin ne vise
 * qu'un depot de la boucle qui passe OpexLongGoodsDepotTwoWay : depot de voie 2, sinon
 * depot de voie 1, sinon aucun ordre de depot. Un ordre d'entretien de la boucle deja
 * present (dernier ordre, OF_SERVICE_IF_NEEDED sans OF_GOTO_NEAREST_DEPOT, vers
 * line.depot ou line.depot2) qui vise un depot ne passant pas le test est remplace
 * (retrait de l'ancien puis ajout du nouvel ordre) ou retire. Seul le dernier ordre est
 * retire : aucun autre indice ne bouge ; les ordres temporaires (OF_STOP_IN_DEPOT),
 * d'evitement (OF_GOTO_NEAREST_DEPOT) et tout autre depot ne sont pas touches. Les
 * ordres partages sont relus vehicule par vehicule : une liste n'est modifiee qu'une
 * fois. Rend le nombre d'ordres ajoutes ou remplaces. */
function OpexLongGoodsAdjustServiceDepotOrders(line)
{
  local depot2 = ("depot2" in line) ? line.depot2 : null;
  local depot1 = ("depot" in line) ? line.depot : null;
  local links2 = OpexLongGoodsDepotLinks(depot2);
  local links1 = OpexLongGoodsDepotLinks(depot1);
  local target = null;
  local reason = "no_reachable_depot";
  if (links2 == 2) { target = depot2; reason = "track2"; }
  else if (links1 == 2) { target = depot1; reason = "fallback_track1"; }
  local diag = " depot2=" + (depot2 == null ? -1 : depot2) + " links2=" + links2
      + " depot1=" + (depot1 == null ? -1 : depot1) + " links1=" + links1
      + (links2 == 1 ? " track2=exit_only" : "");
  local done = 0;
  local logged = false;
  foreach (vehicle in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle)) continue;
    local count = AIOrder.GetOrderCount(vehicle);
    local pos = -1;
    for (local i = 0; i < count; i++) {
      if (AIOrder.IsGotoDepotOrder(vehicle, i)) { pos = i; break; }
    }
    if (pos >= 0) {
      local flags = AIOrder.GetOrderFlags(vehicle, pos);
      local dest = AIOrder.GetOrderDestination(vehicle, pos);
      if (pos != count - 1 || (flags & AIOrder.OF_SERVICE_IF_NEEDED) == 0
          || (flags & AIOrder.OF_GOTO_NEAREST_DEPOT) != 0 || !OpexLongGoodsIsLoopDepot(line, dest)) continue;
      if (dest == target || (dest == depot2 && links2 == 2) || (dest == depot1 && links1 == 2)) continue;
      /* Retrait d'abord : si l'ajout echoue, le passage suivant l'ajoute (liste sans
       * ordre de depot) ; l'inverse laisserait deux ordres de depot, dont l'ancien
       * n'est plus le dernier et ne serait plus repris. */
      local removed = AIOrder.RemoveOrder(vehicle, pos);
      local appended = removed && target != null
          && AIOrder.AppendOrder(vehicle, target, AIOrder.OF_SERVICE_IF_NEEDED);
      if (appended) done++;
      if (DECISION_LOG)
        OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=service_order vehicle=" + vehicle
            + " depot=" + (target == null ? -1 : target) + " old=" + dest + " orders=" + count
            + " ok=" + (appended ? 1 : 0) + " removed=" + (removed ? 1 : 0)
            + " reason=" + (appended ? "replaced" : reason) + diag);
      continue;
    }
    if (target == null) {
      if (DECISION_LOG && !logged)
        OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=service_order vehicle=" + vehicle
            + " depot=-1 orders=" + count + " ok=0 reason=" + reason + diag);
      logged = true;
      continue;
    }
    local ok = AIOrder.AppendOrder(vehicle, target, AIOrder.OF_SERVICE_IF_NEEDED);
    if (ok) done++;
    if (DECISION_LOG)
      OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=service_order vehicle=" + vehicle
          + " depot=" + target + " orders=" + count + " ok=" + (ok ? 1 : 0)
          + " reason=" + (ok ? reason : "append_failed") + diag);
  }
  return done;
}

function OpexLongGoodsLoopDepotLog(candidate, train, depot, track, reason)
{
  if (!DECISION_LOG) return;
  local src = (candidate != null && ("src" in candidate)) ? candidate.src : -1;
  local dst = (candidate != null && ("dst" in candidate)) ? candidate.dst : -1;
  OpexLongGoodsLog("LOOP_DEPOT", "src=" + src + " dst=" + dst + " train=" + train
      + " depot=" + depot + " track=" + track + " reason=" + reason);
}

function OpexLongGoodsInitState()
{
  return { month = -1, cursor = 0, rows = {}, growth = {}, pending = null, sites = LONG_GOODS_SITE_CACHE };
}

function OpexLongGoodsFindCargoId()
{
  local cargos = AICargoList();
  for (local cargo = cargos.Begin(); !cargos.IsEnd(); cargo = cargos.Next())
    if (AICargo.GetCargoLabel(cargo) == "GOOD") return cargo;
  return -1;
}

function OpexLongGoodsCurrentMonth()
{
  local today = AIDate.GetCurrentDate();
  return AIDate.GetYear(today) * 12 + AIDate.GetMonth(today);
}

/* Le bassin doit toucher CETTE usine, pas seulement produire le meme cargo. */
function OpexLongGoodsPlatformTouches(plan, industry, producing, coverage)
{
  local tiles = producing ? AITileList_IndustryProducing(industry, coverage)
                         : AITileList_IndustryAccepting(industry, coverage);
  for (local i = 0; i < plan.length; i++)
    if (tiles.HasItem(plan.anchor + i * plan.step)) return true;
  return false;
}

function OpexLongGoodsPlatformCargo(anchor, step, length, cargo, coverage, producing)
{
  local horizontal = abs(step) == 1;
  return producing ? AITile.GetCargoProduction(anchor, cargo,
      horizontal ? length : 1, horizontal ? 1 : length, coverage)
      : AITile.GetCargoAcceptance(anchor, cargo,
      horizontal ? length : 1, horizontal ? 1 : length, coverage);
}

function OpexLongGoodsFindInputIndustry(line, cargo)
{
  if (line == null || !("mode" in line) || line.mode != "rail"
      || !("kind" in line) || line.kind != "freight" || line.cargo == cargo
      || !("platformB" in line) || line.platformB == null
      || !("vehicles" in line) || line.vehicles.len() == 0
      || (("scrapping" in line) && line.scrapping)) return -1;
  local industry = AIIndustry.GetIndustryID(line.originB);
  if (!AIIndustry.IsValidIndustry(industry)
      || !AIIndustryType.IsProcessingIndustry(AIIndustry.GetIndustryType(industry))) return -1;
  local producing = AICargoList_IndustryProducing(industry);
  local accepting = AICargoList_IndustryAccepting(industry);
  if (!producing.HasItem(cargo) || !accepting.HasItem(line.cargo)) return -1;
  local station = OpexLineStationId(line, "B");
  if (station < 0 || AITile.GetOwner(line.stationB) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) return -1;
  if (!OpexLongGoodsPlatformTouches(line.platformB, industry, false,
      AIStation.GetCoverageRadius(AIStation.STATION_TRAIN))) return -1;
  local vehicle = line.vehicles[0];
  if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetCapacity(vehicle, line.cargo) <= 0
      || !OpexVehicleServesStation(vehicle, station)) return -1;
  return industry;
}

function OpexLongGoodsObserveFactories(owner)
{
  local state = LONG_GOODS_STATE;
  local month = OpexLongGoodsCurrentMonth();
  if (state.month != month) { state.month = month; state.cursor = 0; }
  if (owner._lines == null || state.cursor >= owner._lines.len()) return;
  local mark = OpexOpsMeasureBegin();
  local cargo = OpexLongGoodsFindCargoId();
  if (cargo < 0) { state.cursor = owner._lines.len(); return; }
  local count = 0;
  while (state.cursor < owner._lines.len() && count < 8
      && OpexOpsMeasureEnd(mark) < LONG_GOODS_SLICE_OPS) {
    local line = owner._lines[state.cursor++];
    count++;
    OpexLongGoodsObserveBacklog(line, month);
    local industry = OpexLongGoodsFindInputIndustry(line, cargo);
    if (industry < 0) continue;
    if (!(industry in state.rows)) {
      if (state.rows.len() >= LONG_GOODS_MAX_FACTORIES) continue;
      state.rows.rawset(industry, { month = -1, tile = line.originB,
        months = [], production = [], residual = [], inputLine = line.lineId, station = -1, townCursor = 0,
        exportLine = -1, exportMonth = -1 });
    }
    local row = state.rows[industry];
    if (row.tile != line.originB) { row.months = []; row.production = []; row.residual = []; row.month = -1; }
    row.tile = line.originB;
    row.inputLine = line.lineId;
    row.station = OpexLineStationId(line, "B");
    if (row.month >= month - 1) continue; // plusieurs intrants : un seul mois observe, jamais de recul.
    local production = AIIndustry.GetLastMonthProduction(industry, cargo);
    local transported = AIIndustry.GetLastMonthTransported(industry, cargo);
    if (OpexLongGoodsCurrentMonth() != month) break; // ne pas etiqueter un mois nouveau avec l'ancien.
    local residual = production - transported;
    if (residual < 0) residual = 0;
    OpexLongGoodsRecordMonth(row, month - 1, production, residual);
    if (DECISION_LOG) OpexLongGoodsLog("PRODUCTION", "industry=" + industry + " month=" + row.month
        + " produced=" + production + " transported=" + transported + " residual=" + residual
        + " samples=" + row.production.len() + " station=" + row.station
        + " input_cargo=" + AICargo.GetCargoLabel(line.cargo)
        + " good_rating=" + AIStation.GetCargoRating(row.station, cargo));
  }
  if (DECISION_LOG) OpexLongGoodsLog("OPS", "phase=observe units=" + count
      + " ops=" + OpexOpsMeasureEnd(mark) + " budget=" + LONG_GOODS_SLICE_OPS);
}

/* Six valeurs reelles, au plus un mois absent dans les sept mois calendaires.
 * Une interruption longue evince les points anciens, sans fabriquer de zeros. */
function OpexLongGoodsRecordMonth(row, month, production, residual)
{
  if (month <= row.month) return;
  row.months.append(month);
  row.production.append(production);
  row.residual.append(residual);
  while (row.months.len() > LONG_GOODS_OBS_WINDOW || row.months[0] < month - LONG_GOODS_OBS_WINDOW) {
    row.months.remove(0); row.production.remove(0); row.residual.remove(0);
  }
  row.month = month;
}

/* Age calendaire du dernier mois CLOS : 1..3 inclus, jamais le mois en cours/futur. */
function OpexLongGoodsSampleFresh(month, now)
{
  return month >= 0 && month < now && now - month <= LONG_GOODS_OBS_MAX_AGE;
}

function OpexLongGoodsMinValue(values)
{
  local result = null;
  foreach (value in values) if (result == null || value < result) result = value;
  return result == null ? 0 : result;
}

function OpexLongGoodsMeanValue(values)
{
  local total = 0;
  foreach (value in values) total += value;
  return values.len() > 0 ? total / values.len() : 0;
}

/* Une secondaire produit a la livraison : des mois nuls entre deux trains
 * sont normaux. Six mois observes, au moins deux livraisons productives et
 * une production dans les trois derniers mois calendaires de la fenetre. */
function OpexLongGoodsSourceDurable(row)
{
  if (row.production.len() != LONG_GOODS_OBS_WINDOW || row.residual.len() != LONG_GOODS_OBS_WINDOW
      || row.months.len() != LONG_GOODS_OBS_WINDOW || row.month - row.months[0] > LONG_GOODS_OBS_WINDOW) return false;
  local positive = 0;
  local recent = 0;
  for (local i = 0; i < row.production.len(); i++) {
    if (row.production[i] > 0) positive++;
    if (row.months[i] >= row.month - 2) recent += row.production[i];
  }
  return positive >= 2 && recent > 0;
}

/* Appel une fois par source, jamais une fois par ville. Le service existant
 * NON-GOOD est distinct du depart GOOD ; une sortie deja exploitee est exclue. */
function OpexLongGoodsEvalSource(source, cargo, lines)
{
  if (!SAVE_FULL_STATE || LONG_GOODS_STATE == null || AICargo.GetCargoLabel(cargo) != "GOOD"
      || !(source.id in LONG_GOODS_STATE.rows)) return null;
  local row = LONG_GOODS_STATE.rows[source.id];
  local mark = OpexOpsMeasureBegin();
  local reasons = [];
  if (row.tile != source.tile) reasons.append("source_changed");
  if (!OpexLongGoodsSourceDurable(row)) reasons.append("window");
  local inputLive = false;
  local exportExists = false;
  local complete = true;
  foreach (line in lines) {
    if (OpexOpsMeasureEnd(mark) >= LONG_GOODS_SLICE_OPS) { complete = false; break; }
    if (("lineId" in line) && line.lineId == row.inputLine
        && OpexLongGoodsFindInputIndustry(line, cargo) == source.id) inputLive = true;
    if (("cargo" in line) && line.cargo == cargo && ("originA" in line)
        && line.originA == source.tile && (!("scrapping" in line) || !line.scrapping)) exportExists = true;
  }
  local now = OpexLongGoodsCurrentMonth();
  if (!OpexLongGoodsSampleFresh(row.month, now)) reasons.append("stale");
  if (!complete) reasons.append("budget");
  if (complete && !inputLive) reasons.append("input_not_live");
  if (exportExists) reasons.append("export_exists");
  local monthly = OpexLongGoodsMeanValue(row.residual);
  if (monthly <= 0) reasons.append("no_residual");
  /* Une ligne par condition/source, meme si la fenetre bloque deja. Ne pas
   * confondre un inventaire interrompu avec la preuve d'un intrant absent. */
  if (DECISION_LOG) foreach (reason in reasons) OpexLongGoodsLog("REJECT",
      "industry=" + source.id + " reason=" + reason + " sample_month=" + row.month
      + " age=" + (now - row.month) + " samples=" + row.production.len()
      + " input_live=" + (inputLive ? 1 : 0) + " export_exists=" + (exportExists ? 1 : 0)
      + " residual=" + monthly);
  return { ready = reasons.len() == 0, row = row, monthly = monthly, sampleMonth = row.month,
    ops = OpexOpsMeasureEnd(mark), townStart = row.townCursor, visits = 0,
    reasons = reasons, reason = "" };
}

/* retained : un couple retenu n'est pas une visite du curseur de
 * villes ; seul le curseur avance townCursor. Au defaut, retained est faux. */
function OpexLongGoodsAdmitPair(context, source, town, retained = false)
{
  local mark = OpexOpsMeasureBegin();
  if (!retained) context.visits++;
  if (!context.ready) { context.reason = "not_ready"; context.ops += OpexOpsMeasureEnd(mark); return false; }
  local distance = AIMap.DistanceManhattan(source.tile, town.tile);
  /* Le generateur asynchrone peut suspendre entre Source et Admit : dater l'offre figee, pas
   * une observation plus neuve arrivee entre-temps dans context.row. */
  local reason = !OpexLongGoodsSampleFresh(context.sampleMonth, OpexLongGoodsCurrentMonth()) ? "stale" :
      (distance < LONG_GOODS_DISTANCE_MIN || distance > LONG_GOODS_DISTANCE_MAX ? "distance" : "OK");
  if (reason != "OK" && DECISION_LOG) OpexLongGoodsLog("REJECT",
      "industry=" + source.id + " town=" + town.id + " reason=" + reason + " distance=" + distance);
  context.reason = reason;
  context.ops += OpexOpsMeasureEnd(mark);
  return reason == "OK";
}

function OpexLongGoodsFinishSource(context, source)
{
  context.row.townCursor = (context.row.townCursor + context.visits) % 65536;
  if (DECISION_LOG) OpexLongGoodsLog("OPS", "phase=candidates industry=" + source.id
      + " towns=" + context.visits + " ops=" + context.ops
      + " budget=" + LONG_GOODS_SLICE_OPS);
}

/* couples de biens longue distance admis (CANDIDATE emis), reproposes a chaque passe du
 * generateur tant qu'ils n'ont ete ni tentes ni abandonnes et qu'ils restent
 * admissibles. Le curseur de villes n'emet un couple qu'une fois ; si le vivier est
 * remplace pendant que le creneau rail est pris (search_in_progress) ou pendant un
 * differe par bandes, le couple disparaissait sans avoir ete tente.
 * Cle = cle d'abandon OpexAbandonedPairKey d'un candidat de biens longue distance
 * ("freight|cargo|industrie|tVille") : _markPairAbandoned et la tentative de
 * _tryBuildRailProject retirent le couple avec la cle qu'ils calculent deja.
 * Valeur : { src, town, cargo, last } ; last = rang de la derniere evaluation, pour
 * reevaluer d'abord le couple le moins recemment vu (aucun couple affame).
 * Rien n'est fige : chaque reemission repasse par Admit, le service de la ville,
 * OpexMakeCandidate (production et economie du moment) et le preflight de site.
 * Non sauvegardee, volontairement : apres rechargement la table est vide, le
 * generateur ne visite plus que les villes du curseur, exactement comme
 * sans reemission, jusqu'a la prochaine admission. */
LONG_GOODS_REEMIT_PAIRS <- {};
LONG_GOODS_REEMIT_SEQ <- 0;

function OpexLongGoodsReemitKey(cargo, sourceId, townId)
{
  return "freight|" + cargo + "|" + sourceId + "|t" + townId;
}

/* Sortie de table, quelle qu'en soit la cause ; sans effet si la cle est absente. */
function OpexLongGoodsDropReemitKey(key, cause)
{
  if (!(key in LONG_GOODS_REEMIT_PAIRS)) return;
  local entry = LONG_GOODS_REEMIT_PAIRS[key];
  delete LONG_GOODS_REEMIT_PAIRS[key];
  if (DECISION_LOG) OpexLongGoodsLog("REEMIT_OUT", "industry=" + entry.src + " town=" + entry.town
      + " cause=" + cause + " retained=" + LONG_GOODS_REEMIT_PAIRS.len());
}

/* Usine fermee : ses couples sortent (l'identifiant peut etre reattribue). */
function OpexLongGoodsDropIndustry(industry, cause)
{
  local keys = [];
  foreach (key, entry in LONG_GOODS_REEMIT_PAIRS) if (entry.src == industry) keys.append(key);
  foreach (key in keys) OpexLongGoodsDropReemitKey(key, cause);
}

/* Ordre de reevaluation : le couple le moins recemment evalue d'abord (fonction nommee,
 * le module n'a pas de closure). */
function OpexLongGoodsCompareReemit(a, b)
{
  return a.last < b.last ? -1 : (a.last > b.last ? 1 : 0);
}

/* Debut de passe pour une source : couples retenus de cette source, les moins
 * recemment evalues d'abord, et part de la tranche de biens longue distance_SLICE_OPS qui leur
 * revient. Chaque couple retenu et chaque ville du curseur coutent une evaluation
 * de paire par le meme chemin (Admit, service, economie, preflight) ; la part des
 * retenus est donc proportionnelle a leur nombre n parmi les n + de biens longue distance_TOWNS
 * evaluations demandees a la passe. Le cout de cette preparation compte dans
 * context.ops, donc dans la meme tranche. */
function OpexLongGoodsBeginReemit(context, source, cargo, townSinks)
{
  local mark = OpexOpsMeasureBegin();
  local entries = [];
  foreach (key, entry in LONG_GOODS_REEMIT_PAIRS)
    if (entry.src == source.id && entry.cargo == cargo) entries.append({ key = key, last = entry.last, town = entry.town });
  local towns = [];
  local ids = {};
  if (entries.len() > 0) {
    entries.sort(OpexLongGoodsCompareReemit);
    local byId = {};
    foreach (town in townSinks) byId.rawset(town.id, town);
    foreach (entry in entries) {
      /* La ville n'accepte plus GOOD : le curseur ne la proposerait pas non plus. */
      if (!(entry.town in byId)) { OpexLongGoodsDropReemitKey(entry.key, "not_acceptor"); continue; }
      towns.append({ key = entry.key, town = byId[entry.town] });
      ids.rawset(entry.town, true);
    }
  }
  local n = towns.len();
  context.ops += OpexOpsMeasureEnd(mark);
  return { towns = towns, ids = ids,
    share = n > 0 ? LONG_GOODS_SLICE_OPS * n / (n + LONG_GOODS_TOWNS_PER_PASS) : 0 };
}

/* Couple retenu suivant, ou null quand la part des retenus est consommee. Le premier
 * couple de la passe passe toujours, comme la premiere ville du curseur : la rotation
 * par `last` garantit que chaque couple retenu finit par etre reevalue. */
function OpexLongGoodsNextReemit(reemit, context, index)
{
  if (index >= reemit.towns.len()) return null;
  if (index > 0 && context.ops >= reemit.share) return null;
  local retained = reemit.towns[index];
  LONG_GOODS_REEMIT_SEQ++;
  if (retained.key in LONG_GOODS_REEMIT_PAIRS) LONG_GOODS_REEMIT_PAIRS[retained.key].last = LONG_GOODS_REEMIT_SEQ;
  return retained;
}

/* Classement des causes de rejet d'un couple retenu, en un seul endroit.
 * Passageres : la production d'une usine de biens arrive par a-coups (c'est ce que
 * mesurent OpexLongGoodsSourceDurable et OpexLongGoodsSampleFresh) ; fenetre, fraicheur, residu,
 * intrant du mois et economie du moment basculent d'un mois a l'autre, et un
 * inventaire de lignes interrompu (budget) ne prouve rien. Le couple reste et la
 * rotation par `last` le reevalue aux passes suivantes.
 * Toute autre cause est durable (source_changed, export_exists, distance,
 * destination_served, abandoned, not_acceptor, rejet de preflight non pending...) :
 * le couple sort. Une cause inconnue est durable, pour ne jamais retenir a tort. */
function OpexLongGoodsIsTransientReject(cause)
{
  return cause == "budget" || cause == "window" || cause == "stale" || cause == "input_not_live"
      || cause == "no_residual" || cause == "economics";
}

/* Rejet d'un couple retenu par le chemin d'admission. Cause passagere : le couple
 * reste (REEMIT_KEEP). Pour not_ready, le couple sort si au moins une raison de la
 * source est durable ; la cause journalisee liste alors ces raisons durables. Une
 * liste de raisons vide est une cause inconnue, donc durable (not_ready:unknown). */
function OpexLongGoodsRejectReemit(context, retained, cause)
{
  local keep = OpexLongGoodsIsTransientReject(cause);
  if (cause == "not_ready") {
    local durable = "";
    local all = "";
    foreach (reason in context.reasons) {
      all += (all == "" ? "" : ",") + reason;
      if (!OpexLongGoodsIsTransientReject(reason)) durable += (durable == "" ? "" : ",") + reason;
    }
    /* Liste vide : aucune raison connue, donc cause inconnue, donc durable. */
    if (all == "") durable = "unknown";
    keep = durable == "";
    cause = "not_ready:" + (keep ? all : durable);
  }
  if (!keep) { OpexLongGoodsDropReemitKey(retained.key, cause); return; }
  if (DECISION_LOG && (retained.key in LONG_GOODS_REEMIT_PAIRS))
    OpexLongGoodsLog("REEMIT_KEEP", "industry=" + LONG_GOODS_REEMIT_PAIRS[retained.key].src
        + " town=" + LONG_GOODS_REEMIT_PAIRS[retained.key].town + " cause=" + cause
        + " retained=" + LONG_GOODS_REEMIT_PAIRS.len());
}

/* Candidat de biens longue distance emis : un couple retenu est journalise comme reemis, un couple
 * nouveau entre dans la table. */
function OpexLongGoodsEmitCandidate(source, town, cargo, retained, candidate)
{
  if (retained != null) {
    if (DECISION_LOG) OpexLongGoodsLog("REEMIT", "industry=" + source.id + " town=" + town.id
        + " distance=" + candidate.distance + " monthly=" + candidate.monthly
        + " profit=" + candidate.profitAnnual + " capital=" + candidate.capital
        + " retained=" + LONG_GOODS_REEMIT_PAIRS.len());
    return;
  }
  local key = OpexLongGoodsReemitKey(cargo, source.id, town.id);
  if (!(key in LONG_GOODS_REEMIT_PAIRS))
    LONG_GOODS_REEMIT_PAIRS.rawset(key, { src = source.id, town = town.id, cargo = cargo, last = LONG_GOODS_REEMIT_SEQ });
}

/* Source propre d'abord si elle capte effectivement l'usine. Une jointure
 * native au quai d'intrants est aussi possible : pas de voie d'intrants reutilisee.
 * Le cargo de ce quai n'est jamais assimile a GOOD. */
function OpexLongGoodsPlatformPlans(catalog, candidate, phase = "build")
{
  local industry = AIIndustry.GetIndustryID(candidate.src);
  /* Quai pour la rame initiale, sans la marge de croissance facultative.
   * Ne jamais raccourcir en dessous des wagons promis au portefeuille. */
  local length = OpexRailPlatformLengthForWagons(candidate.wagons);
  local scanA = OpexLongGoodsSearchSiteRings(candidate.src, length, candidate.cargo, catalog.railCoverage, true, null, candidate);
  local plansA = scanA.plans;
  foreach (p in plansA) {
      if (!OpexLongGoodsPlatformTouches(p, industry, true, catalog.railCoverage)) continue;
      local station = candidate.goodsInputStation;
      /* Meme captage, StationID partage si le moteur l'autorise. Une note GOOD
       * deja active est relevee au recalcul, pas la note du cargo entrant. */
      local shared = false;
      local goodRating = AIStation.IsValidStation(station) ? AIStation.GetCargoRating(station, candidate.cargo) : -1;
      if (AIStation.IsValidStation(station) && (goodRating <= 0 || goodRating >= candidate.stationRating)) {
        local accounting = AIAccounting();
        local test = AITestMode();
        /* Tester l'emprise des DEUX quais : AITestMode ne pose pas le premier. */
        local adjacent = p.parallel.anchor < p.anchor ? p.parallel.anchor : p.anchor;
        shared = AIRail.BuildRailStation(adjacent, p.direction, 2, p.length, station);
      }
      if (shared) p.stationId <- station;
  }
  /* Chemin court en premier, meme si le scan urbain est encore censure.
   * Chaque recherche garde son curseur ; un aeroport difficile ne bloque pas
   * le scan urbain, et reciproquement. */
  local joined = OpexLongGoodsSearchJoinSite(candidate, length, catalog.railCoverage, phase + "_first");
  local compatible = plansA.len() == 0;
  foreach (p in plansA) foreach (q in joined.plans) {
    local distance = AIMap.DistanceManhattan(OpexLongGoodsTariffTile(p), OpexLongGoodsTariffTile(q));
    if (distance >= LONG_GOODS_DISTANCE_MIN && distance <= LONG_GOODS_DISTANCE_MAX) compatible = true;
  }
  local scanB = joined;
  if (joined.plans.len() == 0 || !compatible) {
    scanB = OpexLongGoodsFunnelSearchSite(candidate, length, catalog.railCoverage);
  }
  if (!compatible && joined.plans.len() > 0 && DECISION_LOG)
    OpexLongGoodsLog("SITE_B_JOIN", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=" + phase + " ok=0 reason=distance");
  local plansB = scanB.plans;
  /* Ne pas publier une paire hors de la fenetre tarifaire apres deplacement.
   * Le premier A compatible reste celui de la voie 1 : un couloir de voie 2
   * ferme ne deplace pas cette sortie. L'autre bout est un quai parallele. */
  local validA = [], validB = [];
  foreach (p in plansA) {
    foreach (q in plansB) {
      local origin = ("stationId" in p) ? AIStation.GetLocation(p.stationId) : p.anchor;
      local distance = AIMap.DistanceManhattan(origin, OpexLongGoodsTariffTile(q));
      if (distance < LONG_GOODS_DISTANCE_MIN || distance > LONG_GOODS_DISTANCE_MAX) continue;
      validB.append(q);
    }
    /* Un seul A, tous ses B compatibles : le produit cartesien offert a A*
     * ne doit pas reintroduire de paire hors bornes. */
    if (validB.len() > 0) { validA.append(p); break; }
  }
  local ok = validA.len() > 0 && validB.len() > 0;
  local pending = !ok && (scanA.reason == "budget" || scanB.reason == "budget"
      || (plansB.len() == 0 && joined.reason == "budget"));
  local limited = scanA.reason == "total_budget" || scanB.reason == "total_budget"
      || scanA.reason == "capacity" || scanB.reason == "capacity"
      || (plansB.len() == 0 && (joined.reason == "total_budget" || joined.reason == "capacity"));
  local reason = ok ? "OK" : (pending ? "SITE_PENDING" : (limited ? "SITE_LIMIT"
      : (plansA.len() > 0 && plansB.len() > 0 ? "DISTANCE" : OpexRailSiteReason(plansA.len() > 0, plansB.len() > 0))));
  if (DECISION_LOG) {
    OpexLongGoodsLogSiteSearch(candidate, scanA, "A", phase);
    OpexLongGoodsLogSiteSearch(candidate, scanB, "B", phase);
    if (!ok) OpexLongGoodsLog(pending ? "SITE_WAIT" : "REJECT", "src=" + candidate.src + " dst=" + candidate.dst
        + " reason=" + reason + " phase=" + phase + " site_a=" + scanA.reason + " site_b=" + scanB.reason);
  }
  /* Les geometries B alternatives peuvent se recouvrir (le quai primaire
   * de l'une est le secondaire de l'autre). Reserver une paire coherente,
   * avant A*, plutot que soustraire toutes les sorties de l'union reservee. */
  if (ok && phase == "build") {
    local selectedB = validB[0];
    foreach (q in validB) {
      if (OpexLongGoodsComputeParallelSide(validA[0], q, validA[0].parallel, q.parallel) != 0) {
        selectedB = q;
        break;
      }
    }
    validB = [selectedB];
  }
  return { plansA = ok ? validA : null, plansB = ok ? validB : null, length = length, slopeRelaxed = 0,
    reason = reason, pending = pending,
    statsA = scanA.stats, statsB = scanB.stats };
}

/* Bout marque pour la voie 2 seule. Le filtre historique ne reconnait qu'un
 * seul sens de quai traversant ; a contexte nul il reste inchange. */
function OpexLongGoodsMatchesPrimaryEnd(plan, original)
{
  if (("usesOppositeEnd" in plan) && plan.usesOppositeEnd == 1) return true;
  return OpexSameStationEnd(plan, original);
}

/* La voie 1 ne garde un couloir que s'il ne bouche pas son propre depart.
 * front dans le depart : rien de cet axe. after seul : on lache after. */
function OpexLongGoodsFilterExitTiles(front, after, departure)
{
  if (front == null || front in departure) return null;
  local kept = [front];
  if (after != null && !(after in departure)) kept.append(after);
  return kept;
}

/* Lead, sortie, deux pas en avant, et les deux lateraux du lead primaire. */
function OpexLongGoodsMarkDeparture(plan, departure)
{
  if (!(plan.lead in departure)) departure[plan.lead] <- true;
  if (!(plan.station_exit in departure)) departure[plan.station_exit] <- true;
  local dx = AIMap.GetTileX(plan.lead) - AIMap.GetTileX(plan.station_exit);
  local dy = AIMap.GetTileY(plan.lead) - AIMap.GetTileY(plan.station_exit);
  if (dx == 0 && dy == 0) return;
  local forward = OpexRailOffsetTileChecked(plan.lead, dx, dy);
  local second = OpexRailOffsetTileChecked(plan.lead, 2 * dx, 2 * dy);
  local left = OpexRailOffsetTileChecked(plan.lead, -dy, dx);
  local right = OpexRailOffsetTileChecked(plan.lead, dy, -dx);
  foreach (t in [forward, second, left, right]) {
    if (t != null && !(t in departure)) departure[t] <- true;
  }
}

/* Un essai precedent a pu greffer l'autre bout dans parallels. Le retirer
 * avant la fusion : ses tuiles ne doivent pas entrer dans l'interdit voie 1. */
function OpexLongGoodsDetachReturnEnd(plan)
{
  if (!("parallels" in plan) || plan.parallels == null) return;
  local kept = [];
  foreach (p in plan.parallels) {
    if (("usesOppositeEnd" in p) && p.usesOppositeEnd == 1) continue;
    kept.append(p);
  }
  plan.parallels = kept;
}

/* Meme ancre, pas, longueur et direction. Seuls la sortie et le lead changent.
 * Le pas reste positif : BuildRailStation exige l'ancre nord ou ouest. */
function OpexLongGoodsSamePlatformOther(p)
{
  if (p == null) return null;
  local dx = AIMap.GetTileX(p.lead) - AIMap.GetTileX(p.station_exit);
  local dy = AIMap.GetTileY(p.lead) - AIMap.GetTileY(p.station_exit);
  if (dx * dx + dy * dy != 1) return null;
  local low = p.anchor;
  local high = p.anchor + (p.length - 1) * p.step;
  local otherExit = p.station_exit == low ? high : low;
  if (otherExit == p.station_exit) return null;
  local otherLead = OpexRailOffsetTileChecked(otherExit, -dx, -dy);
  if (otherLead == null || otherLead == p.lead || otherLead == p.station_exit || otherLead == otherExit) return null;
  return { anchor = p.anchor, step = p.step, length = p.length, direction = p.direction,
    station_exit = otherExit, lead = otherLead, usesOppositeEnd = 1 };
}

/* Lenient = rail sur lead et front. Strict = rail aussi sur after, via beyond.
 * Les trois BuildRail restent dans le meme AITestMode. beyond n'est jamais
 * une tuile reservee : il ne sert qu'a prouver after. */
function OpexLongGoodsExitCorridorClear(p, ux, uy, primary, platforms)
{
  if (ux == 0 && uy == 0) return null;
  local front = OpexRailOffsetTileChecked(p.lead, ux, uy);
  local after = OpexRailOffsetTileChecked(p.lead, 2 * ux, 2 * uy);
  if (front == null || after == null || front in primary || after in primary
      || front in platforms || after in platforms) return null;
  local beyond = OpexRailOffsetTileChecked(p.lead, 3 * ux, 3 * uy);
  if (beyond == null || beyond in primary || beyond in platforms)
    beyond = OpexRailOffsetTileChecked(after, -uy, ux);
  if (beyond == null || beyond in primary || beyond in platforms)
    beyond = OpexRailOffsetTileChecked(after, uy, -ux);
  if (beyond == front || beyond == after) beyond = null;
  local lenient = false;
  local strict = false;
  {
    local testMode = AITestMode();
    lenient = AIRail.BuildRail(p.station_exit, p.lead, front)
        && AIRail.BuildRail(p.lead, front, after);
    if (lenient && beyond != null && !(beyond in primary) && !(beyond in platforms))
      strict = AIRail.BuildRail(front, after, beyond);
  }
  if (!lenient) return null;
  return { front = front, after = after, beyond = beyond, strict = strict, ux = ux, uy = uy };
}

/* <- cree le slot ; = le remplace. Le second essai ne doit pas tuer l'IA. */
function OpexLongGoodsSetPendingReturn(plan, extra)
{
  if ("v233PendingOther" in plan) plan.v233PendingOther = extra;
  else plan.v233PendingOther <- extra;
}

/* L'autre bout est un candidat de voie 2. Aucune de ses tuiles n'est ajoutee
 * a l'interdit de la voie 1. La greffe dans parallels attend la voie 2. */
function OpexLongGoodsOfferReturnEnd(candidate, host, parallel, side, primary, platforms)
{
  local other = OpexLongGoodsSamePlatformOther(parallel);
  if (other == null) return 0;
  OpexLongGoodsSetPendingReturn(host, other);
  local dx = AIMap.GetTileX(other.lead) - AIMap.GetTileX(other.station_exit);
  local dy = AIMap.GetTileY(other.lead) - AIMap.GetTileY(other.station_exit);
  local corridor = OpexLongGoodsExitCorridorClear(other, dx, dy, primary, platforms);
  if (corridor != null && corridor.strict) {
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=reserve reason=LAUNCH_OTHER side=" + side + " lead=" + other.lead
        + " front=" + corridor.front + " after=" + corridor.after
        + " ux=" + corridor.ux + " uy=" + corridor.uy);
    return 2;
  }
  return 1;
}

function OpexLongGoodsInstallReturnEnd(plan)
{
  if (!("v233PendingOther" in plan) || plan.v233PendingOther == null) return;
  local extra = plan.v233PendingOther;
  if (!("parallels" in plan)) {
    plan.parallels <- [extra];
    return;
  }
  if (plan.parallels == null) {
    plan.parallels = [extra];
    return;
  }
  local present = false;
  foreach (p in plan.parallels) {
    if (p.lead == extra.lead && p.station_exit == extra.station_exit) present = true;
  }
  if (!present) plan.parallels.append(extra);
}

/* Une seule paire en construction : aucun quai/lead secondaire ne doit etre
 * consomme par la voie primaire. Meme reservation pour A* direct, reprenable
 * et preplanification, y compris la recherche en sens inverse.
 * Le supplement de voie 1 est le premier axe lenient (deux BuildRail), comme
 * avant TRACK4. Un axe strict ferme n'ajoute pas de lateral ni l'autre bout
 * a cet interdit. En conflit avec le depart primaire, on lache after puis
 * l'axe entier, et la voie 2 essaie une autre geometrie. */
function OpexLongGoodsBuildDoubleEnds(candidate, plansA, plansB, clearance)
{
  OpexLongGoodsDetachReturnEnd(plansA[0]);
  OpexLongGoodsDetachReturnEnd(plansB[0]);
  local ignored = OpexRailMergeIgnoredTiles(clearance, plansA, plansB);
  /* Un lead libre ne suffit pas : la voie 1 peut fermer ses trois sorties.
   * Reserver deux pas droits seulement si leur pose native est possible.
   * Ne jamais interdire une interface primaire ni un quai de l'autre bout. */
  local primary = {}, platforms = {}, seen = {}, departure = {};
  foreach (t in ignored) seen[t] <- true;
  foreach (p in [plansA[0], plansB[0]]) {
    if (!(p.lead in primary)) primary[p.lead] <- true;
    if (!(p.station_exit in primary)) primary[p.station_exit] <- true;
    if (!(p.lead in departure)) departure[p.lead] <- true;
    OpexLongGoodsMarkDeparture(p, departure);
    for (local i = 0; i < p.length; i++) {
      local tile = p.anchor + p.step * i;
      local sideTile = p.parallel.anchor + p.parallel.step * i;
      if (!(tile in primary)) primary[tile] <- true;
      if (!(sideTile in platforms)) platforms[sideTile] <- true;
    }
  }
  if (DECISION_LOG) {
    local pa = plansA[0];
    local pb = plansB[0];
    OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=reserve reason=ENDPOINTS"
        + " exit_a=" + pa.station_exit + " lead_a=" + pa.lead
        + " dx_a=" + (AIMap.GetTileX(pa.lead) - AIMap.GetTileX(pa.station_exit))
        + " dy_a=" + (AIMap.GetTileY(pa.lead) - AIMap.GetTileY(pa.station_exit))
        + " exit_b=" + pb.station_exit + " lead_b=" + pb.lead
        + " dx_b=" + (AIMap.GetTileX(pb.lead) - AIMap.GetTileX(pb.station_exit))
        + " dy_b=" + (AIMap.GetTileY(pb.lead) - AIMap.GetTileY(pb.station_exit)));
  }
  /* Droit d'abord, puis les deux lateraux. Le retour vers le quai n'est pas
   * une sortie. NOPA a 5 iterations = file vide des le lead : sans ce couloir
   * la voie 1 ferme les trois voisins et l'A* secondaire n'a rien a ouvrir. */
  local labels = ["A", "B"];
  local hosts = [plansA[0], plansB[0]];
  for (local s = 0; s < 2; s++) {
    local host = hosts[s];
    local p = host.parallel;
    local side = labels[s];
    local dx = AIMap.GetTileX(p.lead) - AIMap.GetTileX(p.station_exit);
    local dy = AIMap.GetTileY(p.lead) - AIMap.GetTileY(p.station_exit);
    local chosen = null;
    local strictOpen = false;
    foreach (axis in [[dx, dy], [-dy, dx], [dy, -dx]]) {
      local corridor = OpexLongGoodsExitCorridorClear(p, axis[0], axis[1], primary, platforms);
      if (corridor == null) continue;
      if (chosen == null) chosen = corridor;
      else if (corridor.strict && !(corridor.front in departure) && DECISION_LOG) {
        OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=reserve reason=LAUNCH_OPEN side=" + side + " reserved=0 lead=" + p.lead
            + " front=" + corridor.front + " after=" + corridor.after
            + " ux=" + corridor.ux + " uy=" + corridor.uy);
      }
      if (corridor.strict && !(corridor.front in departure)) strictOpen = true;
    }
    OpexLongGoodsSetPendingReturn(host, null);
    local reservedTiles = false;
    if (chosen != null) {
      local kept = OpexLongGoodsFilterExitTiles(chosen.front, chosen.after, departure);
      if (kept == null) {
        if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=reserve reason=RELEASE side=" + side + " tile=" + chosen.front + " kind=front");
        if (DECISION_LOG && chosen.after != null) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=reserve reason=RELEASE side=" + side + " tile=" + chosen.after + " kind=after");
      } else {
        foreach (t in kept) if (!(t in seen)) { ignored.append(t); seen[t] <- true; }
        if (chosen.after != null && kept.len() < 2) {
          if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
              + " phase=reserve reason=RELEASE side=" + side + " tile=" + chosen.after + " kind=after");
        }
        if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=reserve reason=LAUNCH side=" + side + " strict=" + (chosen.strict ? 1 : 0)
            + " lead=" + p.lead + " front=" + chosen.front + " after=" + chosen.after
            + " ux=" + chosen.ux + " uy=" + chosen.uy);
        reservedTiles = true;
      }
    }
    if (!strictOpen) {
      local tried = OpexLongGoodsOfferReturnEnd(candidate, host, p, side, primary, platforms);
      if (!reservedTiles && DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=reserve reason=LAUNCH_NONE side=" + side + " lead=" + p.lead
          + " tried_other=" + (tried > 0 ? 1 : 0));
      else if (reservedTiles && tried < 2 && DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=reserve reason=OTHER_TRY side=" + side + " lead=" + p.lead
          + " tried_other=" + (tried > 0 ? 1 : 0));
    }
  }
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=reserve reason=RESERVED tiles=" + ignored.len()
      + " a=" + plansA[0].anchor + " a2=" + plansA[0].parallel.anchor
      + " lead_a2=" + plansA[0].parallel.lead
      + " b=" + plansB[0].anchor + " b2=" + plansB[0].parallel.anchor
      + " lead_b2=" + plansB[0].parallel.lead);
  return ignored;
}

/* Diagnostic exact du filtre de voie parallele, avant toute recherche de voie 2. */
function OpexLongGoodsLogDoublePlatform(candidate, platform, side, forbidden)
{
  foreach (p in platform.parallels) {
    local reason = "OK", tile = -1;
    if (!OpexLongGoodsMatchesPrimaryEnd(p, platform)) reason = "WRONG_END";
    else if (p.lead in forbidden) { reason = "PRIMARY_HITS_LEAD"; tile = p.lead; }
    else {
      for (local i = 0; i < p.length; i++) {
        local t = p.anchor + p.step * i;
        if (t in forbidden) { reason = "PRIMARY_HITS_PLATFORM"; tile = t; break; }
      }
    }
    if (reason == "OK" && ("usesOppositeEnd" in p) && p.usesOppositeEnd == 1) reason = "OTHER_END";
    OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=platform side=" + side + " reason=" + reason + " tile=" + tile
        + " anchor=" + platform.anchor + " parallel=" + p.anchor + " lead=" + p.lead);
  }
}

function OpexRailPlanLongDoubleTrack(catalog, candidate, planA, planB, tiles, iterations, deadline, structures)
{
  local cross = OpexRailCollectBridgeCrossingTiles(tiles);
  ::RAIL_BRIDGE_CROSS_TILES = cross;
  if ("enclosedLeads" in candidate) candidate.enclosedLeads = null;
  local routeLength = 0;
  for (local i = 1; i < tiles.len(); i++) routeLength += AIMap.DistanceManhattan(tiles[i - 1], tiles[i]);
  local supplied = iterations;
  iterations = OpexLongGoodsReturnTrackBudget(routeLength);
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=budget reason=ROUTE_LENGTH length=" + routeLength + " remaining_primary=" + supplied
      + " budget=" + iterations + " local_cap=" + (iterations / 2));
  /* Apres toutes les fusions d'interdit voie 1. L'autre bout n'y est pas. */
  OpexLongGoodsInstallReturnEnd(planA);
  OpexLongGoodsInstallReturnEnd(planB);
  if (DECISION_LOG) {
    local forbidden = {};
    foreach (t in tiles) if (!(t in forbidden)) forbidden[t] <- true;
    foreach (p in [planA, planB]) {
      for (local i = 0; i < p.length; i++) {
        local tile = p.anchor + p.step * i;
        if (!(tile in forbidden)) forbidden[tile] <- true;
      }
    }
    OpexLongGoodsLogDoublePlatform(candidate, planA, "A", forbidden);
    OpexLongGoodsLogDoublePlatform(candidate, planB, "B", forbidden);
  }
  local dual = OpexRailPlanDoubleTrack(catalog, planA, planB, tiles, iterations, deadline, structures, candidate);
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=plan reason=" + dual.reason + " step=" + dual.step + " ok=" + (dual.ok ? 1 : 0)
      + " iters=" + dual.iterations + " budget=" + iterations + " skip=" + dual.skip);
  ::RAIL_BRIDGE_CROSS_TILES = null;
  if (DECISION_LOG) {
    local starts = (dual.ok && dual.tiles != null) ? OpexRailCrossingBridgeStarts(dual.tiles, cross) : [];
    local crossings = starts.len();
    local at = "";
    for (local i = 0; i < crossings; i++) at += (i > 0 ? "," : "") + starts[i];
    OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=t2x reason=" + (crossings > 0 ? "CROSSED" : "NONE") + " ok=" + (dual.ok ? 1 : 0)
        + " crossings=" + crossings + " crossable=" + cross.len() + " step=" + dual.step
        + " at=" + (crossings > 0 ? at : "-"));
  }
  return dual;
}

/* Budget de voie 2 independant du reliquat de voie 1. 64 iterations par case,
 * bornees a 8000..24000 : formule experimentale historique, sans mesure de
 * calibration citee ; deadline commune inchangee. */
function OpexLongGoodsReturnTrackBudget(routeLength)
{
  return min(24000, max(8000, routeLength * 64));
}

/* Diagnostic des sorties directionnelles, sans poser ni ouvrir forbidden.
 * NOPA = file vide, contrairement a ABND ; le nombre de voisins libres
 * distingue un lead enferme d'un echec plus loin, sans promettre un chemin. */
function OpexLongGoodsLogExitProbe(candidate, p, side, forbidden)
{
  if (!DECISION_LOG) return;
  foreach (delta in [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
    local next = OpexRailOffsetTileChecked(p.lead, delta[0], delta[1]);
    if (next == null || next == p.station_exit) continue;
    local ok = false, error = -1;
    {
      local testMode = AITestMode();
      ok = AIRail.BuildRail(p.station_exit, p.lead, next);
      if (!ok) error = AIError.GetLastError();
    }
    OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=head reason=EXIT side=" + side + " exit=" + p.station_exit + " lead=" + p.lead
        + " next=" + next + " forbidden=" + ((next in forbidden) ? 1 : 0)
        + " lead_forbidden=" + ((p.lead in forbidden) ? 1 : 0)
        + " lead_rail=" + (AITile.HasTransportType(p.lead, AITile.TRANSPORT_RAIL) ? 1 : 0)
        + " next_rail=" + (AITile.HasTransportType(next, AITile.TRANSPORT_RAIL) ? 1 : 0)
        + " native=" + (ok ? 1 : 0) + " error=" + error);
  }
}

/* Meme longueur et selection que OpexBuildTrack : le type le plus rapide de
 * AIBridgeList_Length(manhattan + 1), celui que la pose utilisera. L'erreur
 * 260 indique AIError.ERR_AREA_NOT_CLEAR (pas 261, pas une longueur, une
 * pente ou un type absent : la liste n'etait pas vide). Un autre type de la
 * meme portee est journalise mais pas retenu : le constructeur partage ne
 * consomme pas un type par ouvrage et rejoue Begin(). Capturer l'erreur AVANT
 * tout diagnostic. Aucune demolition. Retour 0 si le type retenu passe. */
function OpexLongGoodsProbeBridgeSpan(candidate, fromTile, toTile, forbidden)
{
  local length = AIMap.DistanceManhattan(fromTile, toTile) + 1;
  local bridges = AIBridgeList_Length(length);
  OpexBridgeSortBySpeed(bridges);
  local bridgeType = bridges.IsEmpty() ? -1 : bridges.Begin();
  local ok = false, error = -1;
  if (bridgeType >= 0) {
    local testMode = AITestMode();
    ok = AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridgeType, fromTile, toTile);
    if (!ok) error = AIError.GetLastError();
  }
  if (DECISION_LOG) {
    OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=parallel reason=" + (ok ? "BRIDGE_OK" : (bridgeType < 0 ? "NO_BRIDGE_TYPE" : "BRIDGE_NATIVE"))
        + " tile=" + fromTile + " to=" + toTile + " length=" + length + " bridge_type=" + bridgeType
        + " rail_type=" + AIRail.GetCurrentRailType() + " error=" + error
        + " area_not_clear=" + (error == AIError.ERR_AREA_NOT_CLEAR ? 1 : 0)
        + " dx=" + (AIMap.GetTileX(toTile) - AIMap.GetTileX(fromTile))
        + " dy=" + (AIMap.GetTileY(toTile) - AIMap.GetTileY(fromTile)));
    foreach (t in [fromTile, toTile]) {
      OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=bridge_head reason=STATE tile=" + t + " forbidden=" + ((t in forbidden) ? 1 : 0)
          + " slope=" + AITile.GetSlope(t) + " lo=" + AITile.GetMinHeight(t) + " hi=" + AITile.GetMaxHeight(t)
          + " owner=" + AITile.GetOwner(t) + " buildable=" + (AITile.IsBuildable(t) ? 1 : 0)
          + " rail=" + (AITile.HasTransportType(t, AITile.TRANSPORT_RAIL) ? 1 : 0)
          + " road=" + (AITile.HasTransportType(t, AITile.TRANSPORT_ROAD) ? 1 : 0)
          + " station=" + (AIRail.IsRailStationTile(t) ? 1 : 0)
          + " bridge=" + (AIBridge.IsBridgeTile(t) ? 1 : 0)
          + " tunnel=" + (AITunnel.IsTunnelTile(t) ? 1 : 0));
    }
    /* Une obstruction peut etre sous le tablier plutot que sur une tete.
     * Etat descriptif borne, jamais assimile a la cause native certaine.
     * Pas d'arithmetique de TileIndex : un pas Y n'est pas +1. */
    local sameAxis = AIMap.GetTileX(fromTile) == AIMap.GetTileX(toTile)
        || AIMap.GetTileY(fromTile) == AIMap.GetTileY(toTile);
    if (!ok && length > 2 && sameAxis) {
      local udx = AIMap.GetTileX(toTile) - AIMap.GetTileX(fromTile);
      local udy = AIMap.GetTileY(toTile) - AIMap.GetTileY(fromTile);
      udx = udx > 0 ? 1 : (udx < 0 ? -1 : 0);
      udy = udy > 0 ? 1 : (udy < 0 ? -1 : 0);
      local reported = 0;
      for (local i = 1; i < length - 1 && reported < 8; i++) {
        local t = OpexRailOffsetTileChecked(fromTile, udx * i, udy * i);
        if (t == null || (AITile.IsBuildable(t) && !(t in forbidden))) continue;
        reported++;
        OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=bridge_span reason=STATE tile=" + t + " forbidden=" + ((t in forbidden) ? 1 : 0)
            + " owner=" + AITile.GetOwner(t) + " hi=" + AITile.GetMaxHeight(t)
            + " slope=" + AITile.GetSlope(t)
            + " buildable=" + (AITile.IsBuildable(t) ? 1 : 0)
            + " rail=" + (AITile.HasTransportType(t, AITile.TRANSPORT_RAIL) ? 1 : 0)
            + " bridge=" + (AIBridge.IsBridgeTile(t) ? 1 : 0)
            + " tunnel=" + (AITunnel.IsTunnelTile(t) ? 1 : 0)
            + " road=" + (AIRoad.IsRoadTile(t) ? 1 : 0)
            + " water=" + (AITile.IsWaterTile(t) ? 1 : 0)
            + " station=" + (AIRail.IsRailStationTile(t) ? 1 : 0)
            + " kind=" + OpexLongGoodsTileOccupantKind(t));
      }
    }
    if (!ok && bridgeType >= 0) {
      for (local alt = bridges.Next(); !bridges.IsEnd(); alt = bridges.Next()) {
        local altOk = false, altError = -1;
        {
          local testMode = AITestMode();
          altOk = AIBridge.BuildBridge(AIVehicle.VT_RAIL, alt, fromTile, toTile);
          if (!altOk) altError = AIError.GetLastError();
        }
        OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=parallel reason=BRIDGE_ALT tile=" + fromTile + " bridge_type=" + alt
            + " ok=" + (altOk ? 1 : 0) + " error=" + altError
            + " area_not_clear=" + (altError == AIError.ERR_AREA_NOT_CLEAR ? 1 : 0));
        if (altOk) break;
      }
    }
  }
  return ok ? 0 : error;
}

/* Premiere portion invalide du parallele. Tous les appels sont des tests.
 * Verifier aussi l'axe des rampes : un saut natif constructible ne prouve
 * pas son raccordement au prefixe et au suffixe. */
function OpexLongGoodsParallelPathIssueIndex(candidate, trace, forbidden)
{
  local tiles = trace.tiles;
  local seen = {};
  for (local i = 0; i < tiles.len(); i++) {
    if (tiles[i] in seen) return max(1, i - 1);
    seen[tiles[i]] <- true;
    if (i == 0 || i == tiles.len() - 1) continue;
    local prev = tiles[i - 1], cur = tiles[i], next = tiles[i + 1];
    if (cur in forbidden) {
      OpexLongGoodsLogDoubleTrace(candidate, "PRIMARY_COLLISION", cur);
      return i;
    }
    if (i >= 3 && AIMap.DistanceManhattan(prev, cur) == 1
        && AIMap.DistanceManhattan(tiles[i - 2], prev) == 1
        && AIMap.DistanceManhattan(tiles[i - 3], tiles[i - 2]) == 1
        && cur - prev == tiles[i - 3] - tiles[i - 2]) return i - 1;
    if (AIMap.DistanceManhattan(prev, cur) > 1) continue;
    local ok = false, error = -1;
    if (AIMap.DistanceManhattan(cur, next) > 1) {
      local dist = AIMap.DistanceManhattan(cur, next);
      local step = (next - cur) / dist;
      if ((AIMap.GetTileX(cur) != AIMap.GetTileX(next) && AIMap.GetTileY(cur) != AIMap.GetTileY(next))
          || cur - prev != step || i + 2 >= tiles.len() || tiles[i + 2] - next != step) {
        OpexLongGoodsLogDoubleTrace(candidate, "RAMP_AXIS", cur);
        return i;
      }
      local kind = OpexPlannedStructureKind(trace.structures, cur, next);
      if (kind == "tunnel" || (kind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
        local testMode = AITestMode();
        ok = AITunnel.GetOtherTunnelEnd(cur) == next && AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
        if (!ok) error = AIError.GetLastError();
      } else {
        /* 0 = type le plus rapide accepte. Une erreur native est positive. */
        error = OpexLongGoodsProbeBridgeSpan(candidate, cur, next, forbidden);
        ok = error == 0;
      }
    } else {
      local testMode = AITestMode();
      ok = AIRail.BuildRail(prev, cur, next);
      if (!ok) error = AIError.GetLastError();
    }
    if (!ok) {
      OpexLongGoodsLogDoubleTrace(candidate, "LOCAL_OBSTACLE", cur, error);
      /* Apres GetLastError : 260 = aire occupee, 264 = pente incompatible
       * avec deux axes. rail=0 distingue un objet d'une voie deja posee. */
      if (candidate != null && DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src
          + " dst=" + candidate.dst + " phase=obstacle tile=" + cur + " error=" + error
          + " slope=" + AITile.GetSlope(cur) + " owner=" + AITile.GetOwner(cur)
          + " buildable=" + (AITile.IsBuildable(cur) ? 1 : 0)
          + " rail=" + (AIRail.IsRailTile(cur) ? 1 : 0)
          + " station=" + (AIRail.IsRailStationTile(cur) ? 1 : 0)
          + " road=" + (AIRoad.IsRoadTile(cur) ? 1 : 0)
          + " water=" + (AITile.IsWaterTile(cur) ? 1 : 0));
      return i;
    }
  }
  return -1;
}

/* Une greffe de chemin conserve les deux interfaces directionnelles et
 * rejette tout retour sur la voie 1 ou le reste du parallele. */
function OpexLongGoodsSpliceParallelPath(tiles, tail, left, right, forbidden)
{
  if (tail.len() < 4 || tail[0] != tiles[left] || tail[1] != tiles[left + 1]
      || tail[tail.len() - 2] != tiles[right - 1] || tail.top() != tiles[right]) return null;
  local joined = [], seen = {};
  for (local i = 0; i < left; i++) joined.append(tiles[i]);
  foreach (t in tail) joined.append(t);
  for (local i = right + 1; i < tiles.len(); i++) joined.append(tiles[i]);
  foreach (t in joined) {
    if (t in seen || t in forbidden) return null;
    seen[t] <- true;
  }
  return joined;
}

/* Tuiles d'un segment d'axe, offsets inclus. MakeTile evite le retour a la
 * ligne d'une addition de TileIndex. null si le segment sort de la carte. */
function OpexLongGoodsCollectAxisTiles(origin, udx, udy, fromOff, toOff)
{
  local seq = [];
  local dir = toOff >= fromOff ? 1 : -1;
  local guard = 0;
  for (local off = fromOff; guard < 16; off += dir) {
    guard++;
    local t = OpexRailOffsetTileChecked(origin, udx * off, udy * off);
    if (t == null) return null;
    seq.append(t);
    if (off == toOff) return seq;
  }
  return null;
}

/* Index du saut a reparer. L'obstacle peut etre la tete (BuildBridge) ou la
 * tuile de rampe juste avant (BuildRail vers une tete non libre). */
function OpexLongGoodsBridgeAtIssue(tiles, issue)
{
  if (issue < 1 || tiles == null) return -1;
  if (issue + 2 < tiles.len() && AIMap.DistanceManhattan(tiles[issue], tiles[issue + 1]) > 1) return issue;
  if (issue + 3 < tiles.len() && AIMap.DistanceManhattan(tiles[issue], tiles[issue + 1]) == 1
      && AIMap.DistanceManhattan(tiles[issue + 1], tiles[issue + 2]) > 1) return issue + 1;
  return -1;
}

/* Glisse le pont parallele le long de son axe, meme longueur d'abord, puis
 * une portee voisine. Le type reste celui de OpexBuildTrack (le plus rapide
 * de la nouvelle longueur). Les tetes qui tombent sur la voie 1 ou hors carte
 * sont refusees. Le raccord est teste en bloc ; rien n'est pose. */
function OpexLongGoodsSlideBridgeAxial(candidate, trace, index, forbidden)
{
  local tiles = trace.tiles;
  if (index < 1 || index + 2 >= tiles.len()) return null;
  local prev = tiles[index - 1];
  local cur = tiles[index];
  local next = tiles[index + 1];
  local after = tiles[index + 2];
  local dist = AIMap.DistanceManhattan(cur, next);
  if (dist < 2) return null;
  if (AIMap.GetTileX(cur) != AIMap.GetTileX(next) && AIMap.GetTileY(cur) != AIMap.GetTileY(next)) return null;
  local udx = AIMap.GetTileX(next) - AIMap.GetTileX(cur);
  local udy = AIMap.GetTileY(next) - AIMap.GetTileY(cur);
  udx = udx > 0 ? 1 : (udx < 0 ? -1 : 0);
  udy = udy > 0 ? 1 : (udy < 0 ? -1 : 0);
  if (cur - prev != (next - cur) / dist || after - next != (next - cur) / dist) return null;
  /* Decalages enumeres historiquement ; aucune mesure ne permet
   * de deduire ces decalages. */
  local nudges = [
    [1, 1], [-1, -1], [2, 2], [-2, -2], [3, 3], [-3, -3], [4, 4], [-4, -4],
    [1, 0], [2, 0], [3, 0], [-1, 0], [-2, 0],
    [0, 1], [0, 2], [0, 3], [0, -1], [0, -2],
    [1, 2], [2, 1], [-1, -2], [-2, -1]
  ];
  local tries = 0, lastError = -1;
  foreach (nudge in nudges) {
    local startOff = nudge[0];
    local endOff = dist + nudge[1];
    if (endOff - startOff < 2) continue;
    local approach = OpexLongGoodsCollectAxisTiles(cur, udx, udy, -1, startOff);
    local landing = OpexLongGoodsCollectAxisTiles(cur, udx, udy, endOff, dist + 1);
    if (approach == null || landing == null || approach.len() < 1 || landing.len() < 1) continue;
    local seq = [];
    foreach (t in approach) seq.append(t);
    foreach (t in landing) seq.append(t);
    local seen = {}, clash = false;
    foreach (t in seq) {
      if (t in seen || t in forbidden) { clash = true; break; }
      seen[t] <- true;
    }
    if (clash) continue;
    for (local k = 0; k < index - 1; k++) if (tiles[k] in seen) { clash = true; break; }
    if (clash) continue;
    for (local k = index + 3; k < tiles.len(); k++) if (tiles[k] in seen) { clash = true; break; }
    if (clash) continue;
    /* k part de 0 : un decalage negatif place le saut entre seq[0] et seq[1].
     * Le saut et les rails de raccord sont testes ensemble ; rien n'est pose. */
    local bridgeType = -1, error = -1, built = true, bridged = false;
    {
      local testMode = AITestMode();
      for (local k = 0; k < seq.len() - 1; k++) {
        local far = AIMap.DistanceManhattan(seq[k], seq[k + 1]) > 1;
        if (far) {
          local length = AIMap.DistanceManhattan(seq[k], seq[k + 1]) + 1;
          local bridges = AIBridgeList_Length(length);
          OpexBridgeSortBySpeed(bridges);
          bridgeType = bridges.IsEmpty() ? -1 : bridges.Begin();
          if (bridgeType < 0 || !AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridgeType, seq[k], seq[k + 1])) {
            built = false;
            error = AIError.GetLastError();
            break;
          }
          bridged = true;
        } else if (k > 0 && AIMap.DistanceManhattan(seq[k - 1], seq[k]) == 1) {
          if (!AIRail.BuildRail(seq[k - 1], seq[k], seq[k + 1])) {
            built = false;
            error = AIError.GetLastError();
            break;
          }
        }
      }
    }
    tries++;
    if (!built || !bridged) { lastError = error; continue; }
    local joined = [];
    for (local k = 0; k < index - 1; k++) joined.append(tiles[k]);
    foreach (t in seq) joined.append(t);
    for (local k = index + 3; k < tiles.len(); k++) joined.append(tiles[k]);
    local structures = [];
    local start = approach[approach.len() - 1];
    local endTile = landing[0];
    foreach (s in trace.structures) {
      if (!("from" in s) || !("to" in s)) continue;
      if (s.from == cur && s.to == next) continue;
      local kept = false;
      for (local k = 0; k + 1 < joined.len(); k++) {
        if (s.from == joined[k] && s.to == joined[k + 1]) { kept = true; break; }
      }
      if (kept) structures.append(s);
    }
    structures.append({ from = start, to = endTile, kind = "bridge",
      length = AIMap.DistanceManhattan(start, endTile) });
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=bridge reason=SLIDE_CANDIDATE from=" + start + " to=" + endTile
        + " shift=" + startOff + " length=" + (endOff - startOff)
        + " bridge_type=" + bridgeType + " tries=" + tries);
    return { tiles = joined, structures = structures };
  }
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=bridge reason=SLIDE_NONE tile=" + cur + " tries=" + tries + " error=" + lastError
      + " area_not_clear=" + (lastError == AIError.ERR_AREA_NOT_CLEAR ? 1 : 0));
  return null;
}

/* Milieu de pont : la tuile reste MP_CLEAR et IsBuildable, IsBridgeTile ne
 * voit que les rampes. BuildRail repond alors MUST_DEMOLISH_BRIDGE_FIRST,
 * classe 260, alors que l'occupant semble libre. Pas d'API IsBridgeAbove :
 * une rampe a moins de 32 pas sur le meme axe, et l'autre tete de l'autre
 * cote de la tuile, prouve le tablier. */
function OpexLongGoodsIsAboveBridge(tile)
{
  if (!AIMap.IsValidTile(tile) || AIBridge.IsBridgeTile(tile)) return false;
  local tx = AIMap.GetTileX(tile);
  local ty = AIMap.GetTileY(tile);
  local axes = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (axis in axes) {
    local head = null;
    local ux = axis[0];
    local uy = axis[1];
    /* Borne diagnostique historique de 32, pas max_bridge_length. */
    for (local step = 1; step <= 32; step++) {
      local t = OpexRailOffsetTileChecked(tile, ux * step, uy * step);
      if (t == null) break;
      if (AIBridge.IsBridgeTile(t)) { head = t; break; }
    }
    if (head == null) continue;
    local other = AIBridge.GetOtherBridgeEnd(head);
    if (!AIMap.IsValidTile(other) || other == head) continue;
    local hx = AIMap.GetTileX(head);
    local hy = AIMap.GetTileY(head);
    local ox = AIMap.GetTileX(other);
    local oy = AIMap.GetTileY(other);
    if (hy == ty && oy == ty && (hx - tx) * (ox - tx) < 0) return true;
    if (hx == tx && ox == tx && (hy - ty) * (oy - ty) < 0) return true;
  }
  return false;
}

/* Voie au sol, tablier, rampe, route, eau, maison ou pente. Une rampe est
 * un pont : elle est comptee avant le rail au sol. `house` couvre aussi une
 * industrie ou un objet non constructible qui n'est ni eau ni transport.
 * Arbre, rocher, champ et friche sont un sol libre que la pose peut nettoyer.
 * `above` est le sol sous un tablier : il a l'air libre et refuse 260. */
function OpexLongGoodsTileOccupantKind(tile)
{
  if (tile == null || !AIMap.IsValidTile(tile)) return "off";
  if (AIRail.IsRailStationTile(tile)) return "station";
  if (AIBridge.IsBridgeTile(tile)) return "bridge";
  if (AITunnel.IsTunnelTile(tile)) return "tunnel";
  if (AIRail.IsRailTile(tile) || AITile.HasTransportType(tile, AITile.TRANSPORT_RAIL)) return "rail";
  if (AIRoad.IsRoadTile(tile)) return "road";
  if (AITile.IsWaterTile(tile) || AITile.IsCoastTile(tile)) return "water";
  if (!AITile.IsBuildable(tile)) return "house";
  if (AITile.GetSlope(tile) != AITile.SLOPE_FLAT) return "slope";
  if (AITile.HasTreeOnTile(tile)) return "tree";
  if (AITile.IsRockTile(tile)) return "rock";
  if (AITile.IsFarmTile(tile)) return "field";
  if (AITile.IsRoughTile(tile)) return "rough";
  if (OpexLongGoodsIsAboveBridge(tile)) return "above";
  return "clear";
}

/* Le glissement axial a echoue : le tablier ou la tete lointaine est occupe,
 * souvent par la voie 1 dont le milieu de pont n'est pas dans l'interdit.
 * Decale le pont sur l'autre perpendiculaire, meme portee d'abord, puis une
 * portee plus longue qui depasse l'occupation. Rien n'est pose. */
function OpexLongGoodsOffsetBridgeSide(candidate, trace, index, forbidden)
{
  local tiles = trace.tiles;
  if (candidate == null || index < 1 || index + 2 >= tiles.len()) return null;
  local prev = tiles[index - 1];
  local cur = tiles[index];
  local next = tiles[index + 1];
  local dist = AIMap.DistanceManhattan(cur, next);
  if (dist < 2) return null;
  if (AIMap.GetTileX(cur) != AIMap.GetTileX(next) && AIMap.GetTileY(cur) != AIMap.GetTileY(next)) return null;
  local udx = AIMap.GetTileX(next) - AIMap.GetTileX(cur);
  local udy = AIMap.GetTileY(next) - AIMap.GetTileY(cur);
  udx = udx > 0 ? 1 : (udx < 0 ? -1 : 0);
  udy = udy > 0 ? 1 : (udy < 0 ? -1 : 0);
  local step = (next - cur) / dist;
  if (cur - prev != step || tiles[index + 2] - next != step) return null;
  local kind = OpexLongGoodsTileOccupantKind(next);
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=bridge reason=OCCUPANT tile=" + next + " kind=" + kind
      + " rail=" + (AIRail.IsRailTile(next) ? 1 : 0)
      + " bridge=" + (AIBridge.IsBridgeTile(next) ? 1 : 0)
      + " road=" + (AIRoad.IsRoadTile(next) ? 1 : 0)
      + " water=" + (AITile.IsWaterTile(next) ? 1 : 0)
      + " station=" + (AIRail.IsRailStationTile(next) ? 1 : 0)
      + " buildable=" + (AITile.IsBuildable(next) ? 1 : 0)
      + " slope=" + AITile.GetSlope(next) + " owner=" + AITile.GetOwner(next));
  local perps = [[-udy, udx], [udy, -udx]];
  /* Indice de perpendiculaire, amplitude laterale, glissement de la tete
   * lointaine. La tete proche reste en face de cur : un seul coude suffit.
   * Liste historique sans calibration citee. */
  local specs = [
    [0, 1, 0], [1, 1, 0],
    [0, 2, 0], [1, 2, 0],
    [0, 1, 2], [1, 1, 2],
    [0, 1, 4], [1, 1, 4],
    [0, 1, 6], [1, 1, 6],
    [0, 1, 8], [1, 1, 8],
    [0, 2, 2], [1, 2, 2],
    [0, 2, 4], [1, 2, 4],
    [0, 1, -2], [1, 1, -2],
    [0, 1, -4], [1, 1, -4]
  ];
  local tries = 0;
  local lastError = -1;
  foreach (spec in specs) {
    local px = perps[spec[0]][0];
    local py = perps[spec[0]][1];
    local lateral = spec[1];
    local endSlide = spec[2];
    local gap = dist + endSlide;
    /* 20 recopie la borne historique RAIL_MAX_BRIDGE_TUNNEL_LEN, sans lecture ici. */
    if (gap < 2 || gap + 1 > 20) continue;
    local newStart = OpexRailOffsetTileChecked(cur, px * lateral, py * lateral);
    local newEnd = OpexRailOffsetTileChecked(next, px * lateral + udx * endSlide, py * lateral + udy * endSlide);
    if (newStart == null || newEnd == null) continue;
    if (AIMap.DistanceManhattan(newStart, newEnd) != gap) continue;
    if ((newEnd - newStart) / gap != step) continue;
    local axisBefore = OpexRailOffsetTileChecked(newStart, -udx, -udy);
    if (axisBefore == null) continue;
    local rejoin = -1;
    local seg = [];
    seg.append(prev);
    if (lateral == 2) {
      local midIn = OpexRailOffsetTileChecked(prev, px, py);
      if (midIn == null) continue;
      seg.append(midIn);
    }
    seg.append(axisBefore);
    seg.append(newStart);
    seg.append(newEnd);
    if (endSlide >= 0) {
      local axisAfter = OpexRailOffsetTileChecked(newEnd, udx, udy);
      if (axisAfter == null) continue;
      seg.append(axisAfter);
      local off = 0;
      local scanLimit = index + 1 + gap + 4;
      if (scanLimit > tiles.len()) scanLimit = tiles.len();
      for (local j = index + 1; j < scanLimit; j++) {
        local want = OpexRailOffsetTileChecked(next, udx * off, udy * off);
        if (want == null || tiles[j] != want) break;
        if (off > endSlide) { rejoin = j; break; }
        off++;
      }
      if (rejoin < 0) continue;
      if (lateral == 2) {
        local midOut = OpexRailOffsetTileChecked(tiles[rejoin], px, py);
        if (midOut == null) continue;
        seg.append(midOut);
      }
      seg.append(tiles[rejoin]);
    } else {
      if (index + 2 >= tiles.len() || tiles[index + 2] - next != step) continue;
      rejoin = index + 2;
      local walk = newEnd;
      local walkOk = true;
      for (local s = endSlide; s < 1; s++) {
        walk = OpexRailOffsetTileChecked(walk, udx, udy);
        if (walk == null) { walkOk = false; break; }
        seg.append(walk);
      }
      if (!walkOk) continue;
      if (lateral == 2) {
        local midOut = OpexRailOffsetTileChecked(tiles[rejoin], px, py);
        if (midOut == null) continue;
        seg.append(midOut);
      }
      seg.append(tiles[rejoin]);
    }
    local joined = [];
    for (local n = 0; n < index - 1; n++) joined.append(tiles[n]);
    foreach (t in seg) joined.append(t);
    for (local n = rejoin + 1; n < tiles.len(); n++) joined.append(tiles[n]);
    local seen = {};
    local clash = false;
    foreach (t in joined) {
      if (t in seen) { clash = true; break; }
      seen[t] <- true;
    }
    if (!clash) {
      foreach (t in seg) {
        if (t == prev || t == tiles[rejoin]) continue;
        if (t in forbidden) { clash = true; break; }
      }
    }
    if (clash || newStart in forbidden || newEnd in forbidden || axisBefore in forbidden) continue;
    local bridgeType = -1;
    local error = -1;
    local built = true;
    local testSeq = [];
    if (index >= 2) testSeq.append(tiles[index - 2]);
    foreach (t in seg) testSeq.append(t);
    if (rejoin + 1 < tiles.len()) testSeq.append(tiles[rejoin + 1]);
    {
      local testMode = AITestMode();
      for (local n = 0; n < testSeq.len() - 1; n++) {
        local far = AIMap.DistanceManhattan(testSeq[n], testSeq[n + 1]) > 1;
        if (far) {
          local length = AIMap.DistanceManhattan(testSeq[n], testSeq[n + 1]) + 1;
          local bridges = AIBridgeList_Length(length);
          OpexBridgeSortBySpeed(bridges);
          bridgeType = bridges.IsEmpty() ? -1 : bridges.Begin();
          if (bridgeType < 0 || !AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridgeType, testSeq[n], testSeq[n + 1])) {
            built = false;
            error = AIError.GetLastError();
            break;
          }
        } else if (n > 0 && AIMap.DistanceManhattan(testSeq[n - 1], testSeq[n]) == 1) {
          if (!AIRail.BuildRail(testSeq[n - 1], testSeq[n], testSeq[n + 1])) {
            built = false;
            error = AIError.GetLastError();
            break;
          }
        }
      }
    }
    tries++;
    if (!built) { lastError = error; continue; }
    if (!OpexLongGoodsValidTurnGeometry(candidate, joined)) continue;
    local structures = [];
    foreach (s in trace.structures) {
      if (!("from" in s) || !("to" in s)) continue;
      if (s.from == cur && s.to == next) continue;
      local kept = false;
      for (local n = 0; n + 1 < joined.len(); n++) {
        if (s.from == joined[n] && s.to == joined[n + 1]) { kept = true; break; }
      }
      if (kept) structures.append(s);
    }
    structures.append({ from = newStart, to = newEnd, kind = "bridge",
      length = AIMap.DistanceManhattan(newStart, newEnd) });
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=bridge reason=ASIDE_OK from=" + newStart + " to=" + newEnd
        + " perp=" + spec[0] + " k=" + lateral + " end_slide=" + endSlide
        + " length=" + (gap + 1) + " bridge_type=" + bridgeType
        + " tries=" + tries + " occupant=" + kind);
    return { tiles = joined, structures = structures };
  }
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=bridge reason=ASIDE_NONE tile=" + cur + " tries=" + tries
      + " error=" + lastError + " occupant=" + kind
      + " area_not_clear=" + (lastError == AIError.ERR_AREA_NOT_CLEAR ? 1 : 0));
  return null;
}

/* Bande fermee autour de la fenetre. L'interieur elargi de `margin` reste libre
 * pour le detour. L'epaisseur vaut la portee max du pathfinder : il n'ajoute
 * que la tuile d'atterrissage, donc une ligne d'une tuile se saute. Les tuiles
 * de la fenetre restent hors de la bande. */
function OpexLongGoodsFenceParallelWindow(tiles, left, right, margin, ignored)
{
  local minX = 100000, maxX = -1, minY = 100000, maxY = -1, keep = {};
  for (local i = left; i <= right; i++) {
    local x = AIMap.GetTileX(tiles[i]);
    local y = AIMap.GetTileY(tiles[i]);
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    if (!(tiles[i] in keep)) keep[tiles[i]] <- true;
  }
  local mapX = AIMap.GetMapSizeX() - 1;
  local mapY = AIMap.GetMapSizeY() - 1;
  local inMinX = minX - margin > 0 ? minX - margin : 0;
  local inMinY = minY - margin > 0 ? minY - margin : 0;
  local inMaxX = maxX + margin < mapX ? maxX + margin : mapX;
  local inMaxY = maxY + margin < mapY ? maxY + margin : mapY;
  /* i < max_bridge_length, donc un saut de cette epaisseur tombe encore dedans. */
  local thick = RAIL_MAX_BRIDGE_TUNNEL_LEN;
  local outMinX = inMinX - thick > 0 ? inMinX - thick : 0;
  local outMinY = inMinY - thick > 0 ? inMinY - thick : 0;
  local outMaxX = inMaxX + thick < mapX ? inMaxX + thick : mapX;
  local outMaxY = inMaxY + thick < mapY ? inMaxY + thick : mapY;
  for (local y = outMinY; y <= outMaxY; y++) {
    local insideY = y >= inMinY && y <= inMaxY;
    for (local x = outMinX; x <= outMaxX; x++) {
      if (insideY && x >= inMinX && x <= inMaxX) continue;
      local t = AIMap.GetTileIndex(x, y);
      if (!(t in keep)) ignored.append(t);
    }
  }
}

/* Reparer avant toute pose : conserver le parallele dans le PLAN evite
 * des rails orphelins et laisse devis/rollback integral au constructeur.
 * D'abord un pont parallele decale, puis trois fenetres (4/8/16 noeuds).
 * Le premier chemin local OK est greffe tout de suite : les rayons suivants
 * ne repartent pas, et l'A* complet ne demarre que si aucune greffe ne tient.
 * Six reparations, moitie du budget total au maximum ; l'autre moitie reste
 * disponible pour le repli complet. */
/* L'autre bout partage l'ancre : ce n'est pas une paire laterale.
 * Distance laterale exactement 1, meme pas, longueur et direction.
 * La tuile retournee est le coin nord-ouest, celui du recheck. */
function OpexLongGoodsPairedPlatformAnchor(primary, parallel)
{
  if (primary == null || parallel == null) return -1;
  if (("usesOppositeEnd" in parallel) && parallel.usesOppositeEnd == 1) return -1;
  if (primary.step != parallel.step || primary.length != parallel.length
      || primary.direction != parallel.direction) return -1;
  local sideways = primary.step == 1 ? AIMap.GetMapSizeX() : 1;
  if (abs(primary.anchor - parallel.anchor) != sideways) return -1;
  return primary.anchor < parallel.anchor ? primary.anchor : parallel.anchor;
}

function OpexLongGoodsPlatformTilesReady(platform, stationId)
{
  if (platform == null || !AIStation.IsValidStation(stationId)) return false;
  for (local i = 0; i < platform.length; i++) {
    local t = platform.anchor + i * platform.step;
    if (!AIRail.IsRailStationTile(t) || AIStation.GetStationID(t) != stationId) return false;
  }
  return true;
}

/* err est capture par l'appelant avant tout autre appel API. */
function OpexLongGoodsLogPoseFailure(candidate, step, anchor, err)
{
  if (!DECISION_LOG || candidate == null) return;
  local rail = AIRail.IsRailTile(anchor) ? 1 : 0;
  local station = AIRail.IsRailStationTile(anchor) ? 1 : 0;
  local slope = AITile.GetSlope(anchor);
  local owner = AITile.GetOwner(anchor);
  local buildable = AITile.IsBuildable(anchor) ? 1 : 0;
  OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=build step=" + step + " reason=FAIL error=" + err
      + " anchor=" + anchor + " rail=" + rail + " station=" + station
      + " slope=" + slope + " owner=" + owner + " buildable=" + buildable);
}

/* 1 = paire posee, 0 = pas adjacente, -1 = la commande a echoue.
 * parallelRollbackPlan n'est ecrit qu'apres succes, pour le rollback. */
function OpexLongGoodsBuildAdjacentPair(candidate, primary, parallel, stepName, stnErrors = null)
{
  local first = OpexLongGoodsPairedPlatformAnchor(primary, parallel);
  if (first < 0) return 0;
  local station = ("stationId" in primary) ? primary.stationId : AIStation.STATION_NEW;
  /* rail_demolish_guard : un quai a nous deja sur le parallele rend le plan perime (la pose
   * d'un bloc le traverserait) ; -1, chemin d'echec de la commande. 0 refus au defaut. */
  if (OpexRailDemolishAbort("v233l_pose_adjacent", OpexRailDemolishNotePlatform(parallel))) return -1;
  local ok = AIRail.BuildRailStation(first, primary.direction, 2, primary.length, station);
  if (!ok) {
    local err = AIError.GetLastError();
    if (stnErrors != null) stnErrors[stepName] <- err;
    OpexLongGoodsLogPoseFailure(candidate, stepName, first, err);
    return -1;
  }
  if ("parallelRollbackPlan" in primary) primary.parallelRollbackPlan = parallel;
  else primary.parallelRollbackPlan <- parallel;
  if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=build step=" + stepName + " reason=PAIRED anchor=" + first
      + " length=" + primary.length + " station=" + station);
  return 1;
}

/* Quai deja joint : ne pas le demolir pour rejouer un num=1.
 * Sinon la commande separee, avec l'erreur native immediate. */
function OpexLongGoodsBuildSinglePlatform(candidate, platform, stationId, stepName)
{
  if (OpexLongGoodsPlatformTilesReady(platform, stationId)) {
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=build step=" + stepName + " reason=ALREADY anchor=" + platform.anchor);
    return true;
  }
  RAIL_DEMOLISH_REFUSED = 0;
  for (local i = 0; i < platform.length; i++)
    OpexRailDemolish(platform.anchor + platform.step * i, "v233l_pose_one");
  /* Refus de la garde : plan perime, pas de pose par-dessus le quai d'une autre ligne. */
  if (OpexRailDemolishAbort("v233l_pose_one", RAIL_DEMOLISH_REFUSED)) return false;
  local ok = AIRail.BuildRailStation(platform.anchor, platform.direction, 1, platform.length, stationId);
  if (!ok) {
    local err = AIError.GetLastError();
    OpexLongGoodsLogPoseFailure(candidate, stepName, platform.anchor, err);
  }
  return ok;
}

function OpexLongGoodsRollbackBuiltPair(plan)
{
  if (plan == null || !("parallelRollbackPlan" in plan) || plan.parallelRollbackPlan == null) return;
  local extra = plan.parallelRollbackPlan;
  for (local i = 0; i < extra.length; i++) {
    local t = extra.anchor + extra.step * i;
    if (AIRail.IsRailStationTile(t)) OpexRailRollbackStationTile(t, "v233l_rb_pair");
    else AITile.DemolishTile(t);
  }
}

function OpexLongGoodsMarkEnclosedExit(candidate, lead)
{
  if (candidate == null || lead == null) return;
  if (!("enclosedLeads" in candidate) || candidate.enclosedLeads == null) {
    if ("enclosedLeads" in candidate) candidate.enclosedLeads = {};
    else candidate.enclosedLeads <- {};
  }
  if (!(lead in candidate.enclosedLeads)) candidate.enclosedLeads[lead] <- true;
}

/* Marche droite dans l'axe de sortie. Le premier obstacle est nomme
 * (rail, pont, route, eau, maison) avant toute recherche large. */
function OpexLongGoodsWalkExitCorridor(candidate, p, side, forbidden)
{
  if (!DECISION_LOG || candidate == null || p == null) return;
  local ux = AIMap.GetTileX(p.lead) - AIMap.GetTileX(p.station_exit);
  local uy = AIMap.GetTileY(p.lead) - AIMap.GetTileY(p.station_exit);
  ux = ux > 0 ? 1 : (ux < 0 ? -1 : 0);
  uy = uy > 0 ? 1 : (uy < 0 ? -1 : 0);
  local came = p.station_exit;
  local cur = p.lead;
  local steps = 0;
  local blocked = -1;
  local kind = "open";
  local error = -1;
  for (local n = 0; n < 10; n++) {
    local nxt = OpexRailOffsetTileChecked(cur, ux, uy);
    if (nxt == null) { kind = "edge"; break; }
    if (nxt in forbidden) { blocked = nxt; kind = "forbidden"; break; }
    local ok = false;
    {
      local testMode = AITestMode();
      ok = AIRail.BuildRail(came, cur, nxt);
      if (!ok) error = AIError.GetLastError();
    }
    if (!ok) {
      blocked = nxt;
      kind = OpexLongGoodsTileOccupantKind(nxt);
      break;
    }
    steps++;
    came = cur;
    cur = nxt;
  }
  OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=head reason=CORRIDOR side=" + side + " lead=" + p.lead
      + " ux=" + ux + " uy=" + uy + " steps=" + steps + " blocked=" + blocked
      + " kind=" + kind + " error=" + error);
}

/* Sonde indicative : ni ouvrages, ni etats directionnels complets, et une
 * fenetre bornee. Meme une file vide ne prouve donc pas une poche. Le seuil
 * de progression sert au diagnostic, jamais a interdire l'A* complet. */
function OpexLongGoodsProbeHeadExit(candidate, p, side, goal, forbidden, deadline)
{
  if (!DECISION_LOG || candidate == null || p == null || goal == null) return;
  OpexLongGoodsWalkExitCorridor(candidate, p, side, forbidden);
  local startDist = AIMap.DistanceManhattan(p.lead, goal);
  local need = startDist < 12 ? startDist : 12;
  if (need < 1) need = 1;
  local best = startDist;
  local seen = {};
  seen[p.lead] <- true;
  local qx = [p.lead];
  local qcame = [p.station_exit];
  local qh = 0;
  local expanded = 0;
  local cap = 64;
  while (qh < qx.len() && expanded < cap) {
    if (AIController.GetTick() >= deadline) return;
    /* Le plus proche du but d'abord : une poche ne doit pas remplir la
     * file avec des tuiles qui s'en eloignent avant d'avoir teste l'axe. */
    local bestI = qh;
    local bestD = AIMap.DistanceManhattan(qx[qh], goal);
    for (local i = qh + 1; i < qx.len(); i++) {
      local queued = AIMap.DistanceManhattan(qx[i], goal);
      if (queued < bestD) { bestD = queued; bestI = i; }
    }
    if (bestI != qh) {
      local swapTile = qx[qh];
      qx[qh] = qx[bestI];
      qx[bestI] = swapTile;
      local swapCame = qcame[qh];
      qcame[qh] = qcame[bestI];
      qcame[bestI] = swapCame;
    }
    local cur = qx[qh];
    local came = qcame[qh];
    qh++;
    expanded++;
    foreach (delta in [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
      local nxt = OpexRailOffsetTileChecked(cur, delta[0], delta[1]);
      if (nxt == null || nxt == came || nxt in seen || nxt in forbidden) continue;
      if (AIMap.DistanceManhattan(p.lead, nxt) > 16) continue;
      if (AIMap.DistanceManhattan(nxt, goal) > startDist + 3) continue;
      local ok = false;
      {
        local testMode = AITestMode();
        ok = AIRail.BuildRail(came, cur, nxt);
      }
      if (!ok) continue;
      seen[nxt] <- true;
      local dist = AIMap.DistanceManhattan(nxt, goal);
      if (dist < best) best = dist;
      qx.append(nxt);
      qcame.append(cur);
    }
  }
  local progress = startDist - best;
  local closed = qh >= qx.len() ? 1 : 0;
  if (progress >= need) {
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=head reason=POCKET_OPEN side=" + side + " lead=" + p.lead
        + " start=" + startDist + " best=" + best + " progress=" + progress
        + " expanded=" + expanded + " closed=" + closed);
    return;
  }
  if (progress < need && (closed == 1 || expanded >= cap)) {
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=head reason=POCKET_UNKNOWN side=" + side + " lead=" + p.lead
        + " start=" + startDist + " best=" + best + " progress=" + progress
        + " need=" + need + " expanded=" + expanded + " closed=" + closed);
  }
}

function OpexLongGoodsProbeCandidateHeads(candidate, plansA, plansB, forbidden, deadline)
{
  if (!DECISION_LOG || candidate == null) return;
  local goalA = (plansB != null && plansB.len() > 0) ? plansB[0].lead : null;
  local goalB = (plansA != null && plansA.len() > 0) ? plansA[0].lead : null;
  if (plansA != null) {
    foreach (p in plansA) OpexLongGoodsProbeHeadExit(candidate, p, "A", goalA, forbidden, deadline);
  }
  if (plansB != null) {
    foreach (p in plansB) OpexLongGoodsProbeHeadExit(candidate, p, "B", goalB, forbidden, deadline);
  }
}

/* Un NOPA local peut declasser une tete, jamais supprimer le dernier choix.
 * Si toutes sont suspectes, l'A* doit les essayer toutes. */
function OpexLongGoodsPreferOpenExits(plans, candidate)
{
  if (plans == null || candidate == null || !("enclosedLeads" in candidate)
      || candidate.enclosedLeads == null) return plans;
  local alternatives = 0;
  foreach (p in plans)
    if (!("lead" in p) || !(p.lead in candidate.enclosedLeads)) alternatives++;
  if (alternatives == 0 || plans.len() <= 1) {
    if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=search reason=KEEP_UNCERTAIN heads=" + plans.len());
    return plans;
  }
  local kept = [];
  foreach (p in plans) {
    if (("lead" in p) && (p.lead in candidate.enclosedLeads)) {
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=search reason=DROP_ENCLOSED lead=" + p.lead);
      continue;
    }
    kept.append(p);
  }
  return kept;
}

/* Heuristiques de reparation : jusqu'a 7 examens (repairs=0..6), rayons
 * 4/8/16, marge 20 et budget span^2*48 borne a 1000..8000. Aucune mesure
 * de dimensionnement documentee. */
function OpexLongGoodsRepairParallelTrack(candidate, trace, forbidden, planA, planB, budget, deadline)
{
  local result = { trace = null, iterations = 0, enclosedLead = null };
  local blocked = {};
  foreach (t, unused in forbidden) blocked[t] <- true;
  foreach (p in [planA, planB]) {
    for (local i = 0; i < p.length; i++) {
      local t = p.anchor + p.step * i;
      if (t != p.station_exit && !(t in blocked)) blocked[t] <- true;
    }
  }
  for (local repairs = 0; repairs <= 6; repairs++) {
    if (AIController.GetTick() >= deadline) return result;
    local issue = OpexLongGoodsParallelPathIssueIndex(candidate, trace, blocked);
    if (issue < 0) { result.trace = trace; return result; }
    local bridgeAt = OpexLongGoodsBridgeAtIssue(trace.tiles, issue);
    if (bridgeAt >= 0) {
      local slid = OpexLongGoodsSlideBridgeAxial(candidate, trace, bridgeAt, blocked);
      /* L'axe est occupe (voie 1, rampe, eau). L'autre cote et une portee
       * plus longue sont testes avant tout A*, meme local. */
      if (slid == null) slid = OpexLongGoodsOffsetBridgeSide(candidate, trace, bridgeAt, blocked);
      if (slid != null) {
        local nextIssue = OpexLongGoodsParallelPathIssueIndex(candidate, slid, blocked);
        /* L'index change avec la longueur du detour : comparer la tuile.
         * Un pont enfin libre doit sortir tout de suite : la boucle se termine
         * apres le dernier essai et result.trace resterait nul. */
        local oldHead = trace.tiles[bridgeAt];
        if (nextIssue < 0 || slid.tiles[nextIssue] != oldHead) {
          trace = slid;
          if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
              + " phase=bridge reason=SLIDE_KEEP tiles=" + trace.tiles.len() + " repairs=" + (repairs + 1));
          if (nextIssue < 0) {
            result.trace = trace;
            return result;
          }
          continue;
        }
      }
    }
    if (repairs == 6 || result.iterations >= budget) return result;
    local fixed = false;
    /* Un pont de longueur L est un seul saut du trace. Le rayon 4 ne voit
     * pas le contour : la fenetre et le budget suivent L, pas le nombre de
     * noeuds. 1000 iterations ne contournent pas un ouvrage de 8. */
    local span = 1;
    if (bridgeAt >= 0) span = AIMap.DistanceManhattan(trace.tiles[bridgeAt], trace.tiles[bridgeAt + 1]) + 1;
    local seenReach = -1;
    foreach (radius in [4, 8, 16]) {
      local reach = radius;
      if (span > reach) reach = span;
      if (reach == seenReach) continue;
      seenReach = reach;
      local tiles = trace.tiles;
      local left = max(0, issue - reach), right = min(tiles.len() - 1, issue + reach + 1);
      /* Deux interfaces disjointes, jamais un acces hors du trace. */
      if (left + 1 >= right) continue;
      /* Interfaces ordinaires : ne jamais couper au milieu d'un ouvrage. */
      if (AIMap.DistanceManhattan(tiles[left], tiles[left + 1]) != 1
          || AIMap.DistanceManhattan(tiles[right - 1], tiles[right]) != 1) continue;
      local ignored = [];
      foreach (t, unused in blocked) ignored.append(t);
      for (local i = 0; i < tiles.len(); i++)
        if (i < left || i > right) ignored.append(tiles[i]);
      /* Marge libre 20. L'epaisseur du cadre est RAIL_MAX_BRIDGE_TUNNEL_LEN. */
      OpexLongGoodsFenceParallelWindow(tiles, left, right, 20, ignored);
      local cap = min(budget - result.iterations, min(8000, max(1000, span * span * 48)));
      if (cap <= 0 || AIController.GetTick() >= deadline) return result;
      /* Grand-parent reel : sans lui le premier pas du pathfinder n'a pas
       * d'interdit de coude, et la greffe est refusee en silence. */
      local approach = null;
      if (left > 0 && AIMap.DistanceManhattan(tiles[left - 1], tiles[left]) == 1)
        approach = tiles[left - 1];
      else if (left == 0 && AIMap.DistanceManhattan(tiles[left], tiles[left + 1]) == 1) {
        local behind = OpexRailOffsetTileChecked(tiles[left],
            AIMap.GetTileX(tiles[left]) - AIMap.GetTileX(tiles[left + 1]),
            AIMap.GetTileY(tiles[left]) - AIMap.GetTileY(tiles[left + 1]));
        if (behind != null && AIMap.DistanceManhattan(behind, tiles[left]) == 1) approach = behind;
      }
      local a = { station_exit = tiles[left], lead = tiles[left + 1], approach = approach };
      local b = { station_exit = tiles[right], lead = tiles[right - 1] };
      local search = OpexSearchPath([a], [b], cap, deadline, ignored);
      result.iterations += search.iterations;
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=local reason=" + search.stop + " issue=" + tiles[issue] + " left=" + left + " right=" + right
          + " radius=" + radius + " reach=" + reach + " span=" + span
          + " iters=" + search.iterations + " budget=" + cap + " spent=" + result.iterations);
      /* Fenetre collee a la tete et file vide en 5 iterations : la sortie
       * est fermee. Ne pas elargir le rayon ni la redonner a l'A* complet. */
      if (radius == 4 && left == 0 && (search.path == null || search.path == false)
          && search.stop == "NOPA" && search.iterations <= 5) {
        result.enclosedLead = planA.lead;
        OpexLongGoodsMarkEnclosedExit(candidate, planA.lead);
        return result;
      }
      if (search.path == null || search.path == false) continue;
      local tail = OpexResolveSearchTiles(search);
      if (approach != null && tail.len() > 0 && tail[0] == approach) {
        local trimmed = [];
        for (local k = 1; k < tail.len(); k++) trimmed.append(tail[k]);
        tail = trimmed;
      }
      /* Une tuile du trace deja planifie n'est pas une collision nouvelle.
       * L'obstacle suivant reste au tour d'apres : sinon un recouvrement dans
       * le suffixe jette le detour et relance les rayons 8 et 16. */
      local ban = {};
      foreach (t, banFlag in blocked) ban[t] <- true;
      foreach (t in tiles) if (t in ban) delete ban[t];
      local joined = OpexLongGoodsSpliceParallelPath(tiles, tail, left, right, ban);
      if (joined == null) {
        if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=local reason=REJECT_SPLICE issue=" + tiles[issue] + " left=" + left
            + " right=" + right + " radius=" + radius + " tail=" + tail.len());
        break;
      }
      if (!OpexLongGoodsValidTurnGeometry(candidate, joined)) break;
      local dedicated = OpexJoinPathIsDedicated(joined);
      if (!OpexJoinPathIsDedicated(tail)) {
        if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=local reason=REJECT_DEDICATED radius=" + radius);
        break;
      }
      /* Garder seulement les ouvrages encore presents apres remplacement.
       * Les sauts A* sans metadata restent reconnus par le constructeur. */
      local structures = [];
      foreach (s in trace.structures) {
        for (local i = 0; i + 1 < joined.len(); i++)
          if (s.from == joined[i] && s.to == joined[i + 1]) { structures.append(s); break; }
      }
      foreach (s in OpexResolveSearchStructures(search)) structures.append(s);
      local patched = { tiles = joined, structures = structures };
      /* Le detour doit au moins eliminer l'obstacle courant. Le prochain
       * tour validera tous les autres obstacles et les raccords complets. */
      local nextIssue = OpexLongGoodsParallelPathIssueIndex(candidate, patched, blocked);
      if (nextIssue >= 0 && nextIssue <= left + tail.len() - 2) {
        if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
            + " phase=local reason=REJECT_ISSUE tile=" + patched.tiles[nextIssue]
            + " index=" + nextIssue + " radius=" + radius);
        break;
      }
      trace = patched;
      fixed = true;
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=adopt reason=LOCAL tiles=" + joined.len() + " radius=" + radius
          + " left=" + left + " right=" + right + " repairs=" + (repairs + 1)
          + " full_dedicated=" + (dedicated ? 1 : 0));
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=local reason=SPLICED tiles=" + joined.len() + " repairs=" + (repairs + 1));
      break;
    }
    if (!fixed) return result;
  }
  local leftover = OpexLongGoodsParallelPathIssueIndex(candidate, trace, blocked);
  if (leftover < 0) result.trace = trace;
  return result;
}

/* Le code classe comme locale toute erreur positive sauf le manque d'argent,
 * ainsi qu'un occupant qui n'est ni vide ni hors carte. Aire occupee et pente
 * sont reconnues explicitement ; les erreurs passageres positives passent aussi. */
function OpexLongGoodsIsLocalBuildError(error, tile)
{
  if (error == AIError.ERR_NOT_ENOUGH_CASH) return false;
  if (error == AIError.ERR_AREA_NOT_CLEAR || error == AIError.ERR_LAND_SLOPED_WRONG) return true;
  local kind = OpexLongGoodsTileOccupantKind(tile);
  if (kind != "clear" && kind != "off") return true;
  return error > 0;
}

/* Sol que la pose peut encore nettoyer. Le tablier (`above`) n'en fait pas
 * partie : il reste dans la zone ignoree. */
function OpexLongGoodsIsClearableTerrain(kind)
{
  return kind == "clear" || kind == "slope" || kind == "tree"
      || kind == "field" || kind == "rock" || kind == "rough";
}

/* La tuile a l'air libre, mais le triplet BuildRail est refuse. Deja pose
 * et manque d'argent ne sont pas un obstacle a contourner. */
function OpexLongGoodsRailTripletRefused(prev, cur, next)
{
  if (!AIMap.IsValidTile(prev) || !AIMap.IsValidTile(cur) || !AIMap.IsValidTile(next)) return false;
  if (AIMap.DistanceManhattan(prev, cur) != 1 || AIMap.DistanceManhattan(cur, next) != 1) return false;
  local refused = false;
  {
    local testMode = AITestMode();
    if (!AIRail.BuildRail(prev, cur, next)) {
      local err = AIError.GetLastError();
      refused = err != AIError.ERR_ALREADY_BUILT && err != AIError.ERR_NOT_ENOUGH_CASH;
    }
  }
  return refused;
}

/* Dernier index de la zone bloquee. Un saut natif compte ses deux tetes.
 * Un sol libre dont le triplet suivant est quand meme refuse (260 sur le
 * voisin, ou tablier classe a tort) reste dans la zone. Plafond historique
 * de 24 examens, sans derivation mesuree citee. */
function OpexLongGoodsFindBlockedSpan(tiles, index)
{
  local last = index;
  local n = tiles.len();
  if (index + 1 < n && AIMap.DistanceManhattan(tiles[index], tiles[index + 1]) > 1)
    last = index + 1;
  local guard = 0;
  while (last + 1 < n - 1 && guard < 24) {
    local nxt = last + 1;
    if (AIMap.DistanceManhattan(tiles[last], tiles[nxt]) > 1) {
      last = nxt;
      guard++;
      continue;
    }
    local kind = OpexLongGoodsTileOccupantKind(tiles[nxt]);
    if (OpexLongGoodsIsClearableTerrain(kind)) {
      local after = nxt + 1;
      if (after >= n || !OpexLongGoodsRailTripletRefused(tiles[last], tiles[nxt], tiles[after])) break;
    }
    last = nxt;
    guard++;
  }
  return last;
}

/* Interface adjacente avant l'echec, au moins 4 tuiles en arriere quand
 * c'est possible, jamais au milieu d'un ouvrage. -1 si aucune. Le recul
 * maximal de 16 est historique, sans calibration citee. */
function OpexLongGoodsFindRepairAnchor(tiles, index)
{
  local left = -1;
  local limit = index - 16;
  if (limit < 0) limit = 0;
  for (local anchor = index - 2; anchor >= limit; anchor--) {
    if (anchor + 2 >= tiles.len()) continue;
    if (AIMap.DistanceManhattan(tiles[anchor], tiles[anchor + 1]) != 1) continue;
    if (anchor > 0 && AIMap.DistanceManhattan(tiles[anchor - 1], tiles[anchor]) > 1) continue;
    if (AIMap.DistanceManhattan(tiles[anchor + 1], tiles[anchor + 2]) > 1) continue;
    left = anchor;
    if (index - left >= 4) break;
  }
  return left;
}

/* Premiere interface adjacente apres la zone, sur le plan restant. */
function OpexLongGoodsFindRepairExit(tiles, zone)
{
  local n = tiles.len();
  for (local far = zone + 2; far < n; far++) {
    if (AIMap.DistanceManhattan(tiles[far - 1], tiles[far]) != 1) continue;
    if (far >= 2 && AIMap.DistanceManhattan(tiles[far - 2], tiles[far - 1]) > 1) continue;
    return far;
  }
  return -1;
}

/* Retire seulement NOTRE rail deja pose dans la fenetre qu'on va remplacer.
 * Le pathfinder refuse une tuile qui a deja du rail : le lead doit etre libre.
 * La maison ou l'objet qui a fait echouer la pose n'est pas demoli. */
function OpexLongGoodsRemoveBuiltWindow(tiles, fromIdx, toIdx)
{
  if (fromIdx < 1) fromIdx = 1;
  /* rail_track_guard bit 1 : seul ce que la pose en cours a pose dans la fenetre est retire. */
  local last = toIdx < tiles.len() - 2 ? toIdx : tiles.len() - 2;
  if (last >= fromIdx) {
    OpexRailTrackGuardUndo(tiles.slice(fromIdx - 1, last + 2), "v233l_drop", null,
        OpexRailTrackGuardRec(tiles));
  }
}

/* Tuile en echec, voisine precedente et suivante, leur occupant, ancre,
 * but, iterations et budget. Les index hors fenetre restent a -1. */
function OpexLongGoodsFormatPoseContext(tiles, index, left, right, zone, iters, budget)
{
  local cur = -1;
  local prev = -1;
  local nxt = -1;
  local prevKind = "off";
  local nextKind = "off";
  local anchorTile = -1;
  local goal = -1;
  local goalIdx = -1;
  if (tiles != null && index >= 0 && index < tiles.len()) cur = tiles[index];
  if (tiles != null && index - 1 >= 0 && index - 1 < tiles.len()) {
    prev = tiles[index - 1];
    prevKind = OpexLongGoodsTileOccupantKind(prev);
  }
  if (tiles != null && index + 1 >= 0 && index + 1 < tiles.len()) {
    nxt = tiles[index + 1];
    nextKind = OpexLongGoodsTileOccupantKind(nxt);
  }
  if (tiles != null && left >= 0 && left < tiles.len()) anchorTile = tiles[left];
  if (tiles != null && right - 1 >= 0 && right - 1 < tiles.len()) {
    goalIdx = right - 1;
    goal = tiles[goalIdx];
  }
  return " cur=" + cur
      + " prev=" + prev + " prev_kind=" + prevKind
      + " next=" + nxt + " next_kind=" + nextKind
      + " anchor=" + left + " anchor_tile=" + anchorTile
      + " goal=" + goal + " goal_idx=" + goalIdx
      + " zone=" + zone + " iters=" + iters + " budget=" + budget;
}

function OpexLongGoodsLogPoseEvent(candidate, reason, index, kind, error, tiles, left, right, zone, iters, budget)
{
  if (!DECISION_LOG || candidate == null) return;
  OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=repair reason=" + reason
      + " idx=" + index + " kind=" + kind + " error=" + error
      + OpexLongGoodsFormatPoseContext(tiles, index, left, right, zone, iters, budget));
}

/* Voie 1, quais primaires et depot : meme interdit que la greffe du plan. */
function OpexLongGoodsCollectBlockedSet(ctx)
{
  local blocked = {};
  if (("primary" in ctx) && ctx.primary != null) {
    foreach (t in ctx.primary) blocked[t] <- true;
  }
  if (("planA" in ctx) && ctx.planA != null) {
    local p = ctx.planA;
    for (local i = 0; i < p.length; i++) {
      local t = p.anchor + p.step * i;
      if (t != p.station_exit && !(t in blocked)) blocked[t] <- true;
    }
  }
  if (("planB" in ctx) && ctx.planB != null) {
    local p = ctx.planB;
    for (local i = 0; i < p.length; i++) {
      local t = p.anchor + p.step * i;
      if (t != p.station_exit && !(t in blocked)) blocked[t] <- true;
    }
  }
  if (("depot" in ctx) && ctx.depot != null) {
    blocked[ctx.depot] <- true;
    local front = AIRail.GetRailDepotFrontTile(ctx.depot);
    if (AIMap.IsValidTile(front)) blocked[front] <- true;
  }
  return blocked;
}

/* Une fenetre, le budget local span^2*48, la meme greffe que SPLICED.
 * Rien n'est pose. null si le detour ne se raccorde pas. La cloture de
 * 20 cases est une marge historique. */
function OpexLongGoodsSearchBypassTrace(candidate, tiles, structures, blocked, left, right, index, zone, cap, deadline)
{
  if (left < 0 || right <= left + 1 || right >= tiles.len()) return null;
  if (AIMap.DistanceManhattan(tiles[left], tiles[left + 1]) != 1) return null;
  if (AIMap.DistanceManhattan(tiles[right - 1], tiles[right]) != 1) return null;
  local ignored = [];
  foreach (t, unused in blocked) ignored.append(t);
  for (local k = 0; k < tiles.len(); k++)
    if (k < left || k > right) ignored.append(tiles[k]);
  for (local z = index; z <= zone && z < tiles.len(); z++) ignored.append(tiles[z]);
  OpexLongGoodsFenceParallelWindow(tiles, left, right, 20, ignored);
  local approach = null;
  if (left > 0 && AIMap.DistanceManhattan(tiles[left - 1], tiles[left]) == 1)
    approach = tiles[left - 1];
  else if (left == 0 && AIMap.DistanceManhattan(tiles[left], tiles[left + 1]) == 1) {
    local behind = OpexRailOffsetTileChecked(tiles[left],
        AIMap.GetTileX(tiles[left]) - AIMap.GetTileX(tiles[left + 1]),
        AIMap.GetTileY(tiles[left]) - AIMap.GetTileY(tiles[left + 1]));
    if (behind != null && AIMap.DistanceManhattan(behind, tiles[left]) == 1) approach = behind;
  }
  local a = { station_exit = tiles[left], lead = tiles[left + 1], approach = approach };
  local b = { station_exit = tiles[right], lead = tiles[right - 1] };
  local search = OpexSearchPath([a], [b], cap, deadline, ignored);
  if (search.path == null || search.path == false) return { search = search, joined = null };
  local tail = OpexResolveSearchTiles(search);
  if (approach != null && tail.len() > 0 && tail[0] == approach) {
    local trimmed = [];
    for (local k = 1; k < tail.len(); k++) trimmed.append(tail[k]);
    tail = trimmed;
  }
  local ban = {};
  foreach (t, banFlag in blocked) ban[t] <- true;
  foreach (t in tiles) if (t in ban) delete ban[t];
  local joined = OpexLongGoodsSpliceParallelPath(tiles, tail, left, right, ban);
  if (joined == null) return { search = search, joined = null };
  if (!OpexLongGoodsValidTurnGeometry(candidate, joined)) return { search = search, joined = null };
  if (!(RAIL_GOODS_BYPASS ? OpexGoodsBypassDedicated(tiles, joined, left, blocked)
                          : OpexJoinPathIsDedicated(joined)) || !OpexJoinPathIsDedicated(tail))
    return { search = search, joined = null };
  local kept = [];
  if (structures != null) {
    foreach (s in structures) {
      for (local i = 0; i + 1 < joined.len(); i++)
        if (s.from == joined[i] && s.to == joined[i + 1]) { kept.append(s); break; }
    }
  }
  foreach (s in OpexResolveSearchStructures(search)) kept.append(s);
  local patched = { tiles = joined, structures = kept };
  /* Le prefixe est deja notre rail : BuildRail y repond ALREADY_BUILT et
   * masquerait l'obstacle. La fenetre seule, ancre en extremite. */
  local window = { tiles = tail, structures = kept };
  local nextIssue = OpexLongGoodsParallelPathIssueIndex(candidate, window, blocked);
  if (nextIssue >= 0) return { search = search, joined = null };
  return { search = search, joined = patched, tail = tail.len() };
}

/* Echec de pose a l'index i. Jusqu'a 3 greffes par ligne. giveUp : revenir
 * au rollback actuel. tiles : reprendre la pose a restart. null : pas un
 * obstacle local, le constructeur continue comme avant. Trois greffes,
 * span^2*48 borne a 1000..8000 et cap/3 ticks IA sont des heuristiques
 * historiques, sans conversion mesuree iterations/ticks. */
function OpexLongGoodsRepairPoseFailure(ctx, tiles, structures, index, failedTile, error)
{
  if (ctx == null || tiles == null || !OpexLongGoodsIsLocalBuildError(error, failedTile)) return null;
  local candidate = ("candidate" in ctx) ? ctx.candidate : null;
  local kindTile = (index >= 0 && index < tiles.len()) ? tiles[index] : failedTile;
  local kind = OpexLongGoodsTileOccupantKind(kindTile);
  if (!("repairs" in ctx) || ctx.repairs == null) ctx.repairs = 0;
  local zone = OpexLongGoodsFindBlockedSpan(tiles, index);
  local left = OpexLongGoodsFindRepairAnchor(tiles, index);
  local right = OpexLongGoodsFindRepairExit(tiles, zone);
  local span = zone - index + 1;
  if (span < 1) span = 1;
  local cap = min(8000, max(1000, span * span * 48));
  if (ctx.repairs >= 3) {
    OpexLongGoodsLogPoseEvent(candidate, "LIMIT", index, kind, error, tiles, left, right, zone, 0, cap);
    return { giveUp = true };
  }
  if (left < 0 || right < 0 || left + 1 >= right || zone >= right) {
    OpexLongGoodsLogPoseEvent(candidate, "NOPA", index, kind, error, tiles, left, right, zone, 0, -1);
    return { giveUp = true };
  }
  local deadline = OPEX_TICK_NEVER;
  /* Liberer le lead et le moignon deja pose, pas l'ancre ni l'obstacle. */
  OpexLongGoodsRemoveBuiltWindow(tiles, left + 1, index - 1);
  local blocked = OpexLongGoodsCollectBlockedSet(ctx);
  local found = OpexLongGoodsSearchBypassTrace(candidate, tiles, structures, blocked, left, right, index, zone, cap, deadline);
  if (!("iterations" in ctx) || ctx.iterations == null) ctx.iterations = 0;
  if (found != null && ("search" in found) && found.search != null)
    ctx.iterations = ctx.iterations + found.search.iterations;
  if (found == null || !("joined" in found) || found.joined == null) {
    local iters = 0;
    if (found != null && ("search" in found) && found.search != null)
      iters = found.search.iterations;
    OpexLongGoodsLogPoseEvent(candidate, "NOPA", index, kind, error, tiles, left, right, zone, iters, cap);
    return { giveUp = true };
  }
  ctx.repairs = ctx.repairs + 1;
  if (DECISION_LOG && candidate != null) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=repair reason=OK idx=" + index + " kind=" + kind + " error=" + error
      + OpexLongGoodsFormatPoseContext(tiles, index, left, right, zone, found.search.iterations, cap)
      + " left=" + left + " right=" + right + " tiles=" + found.joined.tiles.len()
      + " iters=" + found.search.iterations + " repairs=" + ctx.repairs);
  return { tiles = found.joined.tiles, structures = found.joined.structures, restart = left + 1 };
}

/* Vecteurs signes : une difference de TileIndex n'est PAS un TileIndex.
 * En B le trace arrive, alors que lead - exit pointe vers l'exterieur. */
function OpexLongGoodsComputeParallelSide(planA, planB, pA, pB)
{
  local dxA = AIMap.GetTileX(planA.lead) - AIMap.GetTileX(planA.station_exit);
  local dyA = AIMap.GetTileY(planA.lead) - AIMap.GetTileY(planA.station_exit);
  local oxA = AIMap.GetTileX(pA.station_exit) - AIMap.GetTileX(planA.station_exit);
  local oyA = AIMap.GetTileY(pA.station_exit) - AIMap.GetTileY(planA.station_exit);
  local side = dxA * oyA - dyA * oxA;
  if (side != 1 && side != -1) return 0;
  local dxB = AIMap.GetTileX(planB.lead) - AIMap.GetTileX(planB.station_exit);
  local dyB = AIMap.GetTileY(planB.lead) - AIMap.GetTileY(planB.station_exit);
  local oxB = AIMap.GetTileX(pB.station_exit) - AIMap.GetTileX(planB.station_exit);
  local oyB = AIMap.GetTileY(pB.station_exit) - AIMap.GetTileY(planB.station_exit);
  return oxB == side * dyB && oyB == -side * dxB ? side : 0;
}

function OpexLongGoodsLogDoubleTrace(candidate, reason, tile = -1, error = -1)
{
  if (candidate != null && DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=parallel reason=" + reason + " tile=" + tile + " error=" + error);
}

/* Meme contrainte de virage que _Neighbours du pathfinder, appliquee au
 * raccourci parallele qui ne passe pas dans A*. Les sauts restent natifs. */
function OpexLongGoodsValidTurnGeometry(candidate, tiles)
{
  local seen = {};
  for (local i = 0; i < tiles.len(); i++) {
    if (tiles[i] in seen) {
      OpexLongGoodsLogDoubleTrace(candidate, "SELF_INTERSECTION", tiles[i]);
      return false;
    }
    seen[tiles[i]] <- true;
    if (i >= 3 && AIMap.DistanceManhattan(tiles[i], tiles[i - 1]) == 1
        && AIMap.DistanceManhattan(tiles[i - 1], tiles[i - 2]) == 1
        && AIMap.DistanceManhattan(tiles[i - 2], tiles[i - 3]) == 1
        && tiles[i] - tiles[i - 1] == tiles[i - 3] - tiles[i - 2]) {
      OpexLongGoodsLogDoubleTrace(candidate, "FORBID_90", tiles[i - 1]);
      return false;
    }
  }
  return true;
}

function OpexLongGoodsPreflightSites(catalog, candidate)
{
  local sites = OpexRailSiteRepairSites(catalog, candidate, "admission");
  return { ready = sites.reason == "OK", pending = sites.pending, reason = sites.reason };
}

function OpexLongGoodsInitSiteStats()
{
  return { nClear = 0, nCargo = 0, nCmd = 0, terrain = 0, acceptance = 0,
    parallel = 0, authority = 0, native = 0, catchment = 0, spread = 0, error = 0, earlyAcceptance = 0 };
}

/* Coordonnees explicites : pas de retour a la ligne aux bords de carte. */
function OpexLongGoodsOffsetTile(tile, dx, dy)
{
  local x = AIMap.GetTileX(tile) + dx, y = AIMap.GetTileY(tile) + dy;
  if (x < 0 || y < 0 || x >= AIMap.GetMapSizeX() || y >= AIMap.GetMapSizeY()) return -1;
  return AIMap.GetTileIndex(x, y);
}

function OpexLongGoodsIsFlatBuildable(tile)
{
  return AIMap.IsValidTile(tile) && AITile.IsBuildable(tile) && AITile.GetSlope(tile) == AITile.SLOPE_FLAT;
}

/* sortie de l'A* rail (rail_path.nut, _Probe) ouverte si la tuile
 * est constructible ou route ; classe 0 sinon. Bord de carte (-1) : fermee. */
function OpexLongGoodsIsExitTileOpen(tile)
{
  return tile >= 0 && (AITile.IsBuildable(tile) || AIRoad.IsRoadTile(tile));
}

/* depuis un lead, l'A* n'avance que tout droit ou sur un lateral
 * (ni retour ni virage a 90 degres). Le lateral vers l'amorce soeur est reserve par
 * la voie 2 ou porte la voie 1 : chaque amorce doit sortir par le pas droit
 * (fx, fy) ou par son lateral exterieur (ox, oy), sinon la file se vide (NOPA). */
function OpexLongGoodsLeadHasClearExit(lead, fx, fy, ox, oy)
{
  return OpexLongGoodsIsExitTileOpen(OpexLongGoodsOffsetTile(lead, fx, fy))
      || OpexLongGoodsIsExitTileOpen(OpexLongGoodsOffsetTile(lead, ox, oy));
}

/* nature de ce qui, a nous, touche l'arriere d'un quai
 * neuf dans son axe (null si rien). end = case extreme du quai cote arriere,
 * (dx, dy) = pas unitaire de end vers la case arriere. Une gare de meme axe,
 * une voie dont une piece touche le bord commun, un depot ouvert sur end ou une
 * tete de pont/tunnel rail ouverte vers end rendraient le quai neuf contigu a
 * une autre ligne : un quai terminus deviendrait traversant ou quai de boucle. */
function OpexLongGoodsCheckForeignBack(end, dx, dy, direction)
{
  local back = OpexLongGoodsOffsetTile(end, dx, dy);
  if (back < 0) return null;
  if (AITile.GetOwner(back) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) return null;
  if (AIRail.IsRailStationTile(back))
    return AIRail.GetRailStationDirection(back) == direction ? "station" : null;
  if (AIRail.IsRailDepotTile(back))
    return AIRail.GetRailDepotFrontTile(back) == end ? "depot" : null;
  if (!AITile.HasTransportType(back, AITile.TRANSPORT_RAIL)) return null;
  local other = -1;
  if (AIBridge.IsBridgeTile(back)) other = AIBridge.GetOtherBridgeEnd(back);
  else if (AITunnel.IsTunnelTile(back)) other = AITunnel.GetOtherTunnelEnd(back);
  if (other >= 0) {
    /* Ouverture tournee vers end : l'autre tete est au-dela de back, dans le sens du pas. */
    local ox = AIMap.GetTileX(other) - AIMap.GetTileX(back);
    local oy = AIMap.GetTileY(other) - AIMap.GetTileY(back);
    return ox * dx + oy * dy > 0 ? "tunnelbridge" : null;
  }
  if (!AIRail.IsRailTile(back)) return null;
  /* Pieces de back qui touchent le bord commun avec end. dx/dy = -1 : bord SW/SE
   * de back ; +1 : bord NE/NW. */
  local mask;
  if (dx < 0) mask = AIRail.RAILTRACK_NE_SW | AIRail.RAILTRACK_SW_SE | AIRail.RAILTRACK_NW_SW;
  else if (dx > 0) mask = AIRail.RAILTRACK_NE_SW | AIRail.RAILTRACK_NW_NE | AIRail.RAILTRACK_NE_SE;
  else if (dy < 0) mask = AIRail.RAILTRACK_NW_SE | AIRail.RAILTRACK_SW_SE | AIRail.RAILTRACK_NE_SE;
  else mask = AIRail.RAILTRACK_NW_SE | AIRail.RAILTRACK_NW_NE | AIRail.RAILTRACK_NW_SW;
  return (AIRail.GetRailTracks(back) & mask) != 0 ? "rail" : null;
}

/* meme regle pour un quai simple d'une case de
 * large (OpexJoinPlatformPlans, OpexRailTrySpreadJoinAnchor, OpexEB6Single).
 * anchor = premiere case, direction = axe du quai (NE_SW = axe X, script_rail.cpp),
 * leadFar = l'amorce est apres la derniere case (station_exit = derniere case).
 * Seul le bout oppose a l'amorce est regarde : l'amorce elle-meme est exigee
 * constructible (AITile.IsBuildable) par chacun des appelants, donc jamais a nous.
 * Rend null ou { kind, back }. */
function OpexForeignPlatformBack(anchor, length, direction, leadFar)
{
  local ux = direction == AIRail.RAILTRACK_NE_SW ? 1 : 0;
  local uy = 1 - ux;
  local endIndex = leadFar ? 0 : length - 1;
  local s = leadFar ? -1 : 1;
  local end = OpexLongGoodsOffsetTile(anchor, ux * endIndex, uy * endIndex);
  if (end < 0) return null;
  local kind = OpexLongGoodsCheckForeignBack(end, ux * s, uy * s, direction);
  if (kind == null) return null;
  return { kind = kind, back = OpexLongGoodsOffsetTile(end, ux * s, uy * s) };
}

/* Une geometrie atomique. Aucun terrassement/demolition dans cette sonde.
 * Deux quais adjacents, sortie en tete au choix : un quai traversant libre
 * aux deux bouts fournit deux plans, sans exiger une sortie urbaine inutilisee. */
function OpexLongGoodsProbePlatformSite(anchor, length, axis, sign, side, cargo, coverage, producing, industry, stats, host = null)
{
  local ux = axis == 0 ? 1 : 0, uy = axis == 0 ? 0 : 1;
  local step = axis == 0 ? 1 : AIMap.GetMapSizeX();
  local direction = axis == 0 ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE;
  /* geometrie deja refusee pour un quai etranger.
   * Si la meme piece a nous touche encore l'arriere du meme quai, la sonde
   * complete refuserait aussi (tous ses tests sont des refus) : on saute les
   * lectures de terrain. Sinon la memoire tombe et la sonde rejoue. La memoire
   * n'est remplie que sous le bit 1 : au defaut elle reste vide. */
  if (LONG_GOODS_FOREIGN_MEMO.len() > 0) {
    local memoKey = anchor + ":" + length + ":" + axis + ":" + sign + ":" + side;
    if (memoKey in LONG_GOODS_FOREIGN_MEMO) {
      local m = LONG_GOODS_FOREIGN_MEMO[memoKey];
      local kind = OpexLongGoodsCheckForeignBack(m.end, m.dx, m.dy, m.direction);
      if (kind != null) {
        if ("foreignMemo" in stats) stats.foreignMemo++;
        else stats.foreignMemo <- 1;
        if (DECISION_LOG) OpexLongGoodsLog("FOREIGN_MEMO", "anchor=" + anchor + " length=" + length
          + " axis=" + axis + " sign=" + sign + " side=" + side
          + " back=" + OpexLongGoodsOffsetTile(m.end, m.dx, m.dy) + " kind=" + kind);
        return null;
      }
      delete LONG_GOODS_FOREIGN_MEMO[memoKey];
    }
  }
  local anchor2 = OpexLongGoodsOffsetTile(anchor, uy * side, ux * side);
  if (anchor2 < 0) { stats.parallel++; return null; }
  local first = anchor < anchor2 ? anchor : anchor2;
  local last = OpexLongGoodsOffsetTile(anchor > anchor2 ? anchor : anchor2, ux * (length - 1), uy * (length - 1));
  if (last < 0) { stats.terrain++; return null; }
  if (host != null && !OpexLongGoodsJoinFitsSpread(host, first, last)) { stats.spread++; return null; }
  local exitIndex = sign > 0 ? length - 1 : 0;
  local leadIndex = sign > 0 ? length : -1;
  local lead = OpexLongGoodsOffsetTile(anchor, ux * leadIndex, uy * leadIndex);
  local lead2 = OpexLongGoodsOffsetTile(anchor2, ux * leadIndex, uy * leadIndex);
  if (!OpexLongGoodsIsFlatBuildable(lead)) { stats.terrain++; return null; }
  if (!OpexLongGoodsIsFlatBuildable(lead2)) { stats.parallel++; return null; }
  /* amorce en poche (seule sortie = l'amorce soeur). L'amorce
   * soeur est decalee de (uy, ux) * side ; le pas droit vaut (ux, uy) * sign. */
  if (!OpexLongGoodsLeadHasClearExit(lead, ux * sign, uy * sign, -uy * side, -ux * side)
      || !OpexLongGoodsLeadHasClearExit(lead2, ux * sign, uy * sign, uy * side, ux * side)) {
    if ("pocket" in stats) stats.pocket++;
    else stats.pocket <- 1;
    return null;
  }
  for (local i = 0; i < length; i++) {
    if (!OpexLongGoodsIsFlatBuildable(OpexLongGoodsOffsetTile(anchor, ux * i, uy * i))) { stats.terrain++; return null; }
    if (!OpexLongGoodsIsFlatBuildable(OpexLongGoodsOffsetTile(anchor2, ux * i, uy * i))) { stats.parallel++; return null; }
  }
  /* l'arriere de chaque quai (index -1 ou length, oppose
   * a l'amorce) ne doit prolonger rien qui soit a nous dans l'axe. */
  {
    local backIndex = sign > 0 ? 0 : length - 1;
    local quays = [anchor, anchor2];
    for (local q = 0; q < quays.len(); q++) {
      local end = OpexLongGoodsOffsetTile(quays[q], ux * backIndex, uy * backIndex);
      local kind = OpexLongGoodsCheckForeignBack(end, -ux * sign, -uy * sign, direction);
      if (kind == null) continue;
      if ("foreign" in stats) stats.foreign++;
      else stats.foreign <- 1;
      LONG_GOODS_FOREIGN_MEMO[anchor + ":" + length + ":" + axis + ":" + sign + ":" + side] <-
          { end = end, dx = -ux * sign, dy = -uy * sign, direction = direction };
      if (DECISION_LOG) OpexLongGoodsLog("FOREIGN_PLATFORM", "anchor=" + anchor + " platform=" + (q + 1)
        + " back=" + OpexLongGoodsOffsetTile(end, -ux * sign, -uy * sign) + " kind=" + kind);
      return null;
    }
  }
  stats.nClear++;
  local value = OpexLongGoodsPlatformCargo(anchor, step, length, cargo, coverage, producing);
  if (host != null) value = host.acceptance;
  local p = { anchor = anchor, step = step, length = length, direction = direction,
    station_exit = anchor + exitIndex * step, lead = lead, cargoValue = value };
  if ((producing && (value <= 0 || !OpexLongGoodsPlatformTouches(p, industry, true, coverage)))
      || (!producing && value < 8)) { stats.acceptance++; return null; }
  stats.nCargo++;
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")
      && OpexStationEncroachesRival(AIMap.GetTileX(first), AIMap.GetTileY(first),
          AIMap.GetTileX(last), AIMap.GetTileY(last), coverage)) {
    stats.catchment++; return null;
  }
  local stationOk = false;
  {
    local accounting = AIAccounting();
    local test = AITestMode();
    local station = host == null ? AIStation.STATION_NEW : host.station;
    stationOk = AIRail.BuildRailStation(first, direction, 2, length, station);
    if (!stationOk) stats.error = AIError.GetLastError();
  }
  if (!stationOk) {
    if (stats.error == AIError.ERR_LOCAL_AUTHORITY_REFUSES) stats.authority++;
    else stats.native++;
    return null;
  }
  stats.nCmd++;
  p.parallel <- { anchor = anchor2, step = step, length = length, direction = direction,
    station_exit = anchor2 + exitIndex * step, lead = lead2 };
  p.parallels <- [p.parallel];
  if (host != null) { p.stationId <- host.station; p.hostAirportStationId <- host.station; }
  return p;
}

/* Anneaux sans reparcourir leur interieur. Chaque cote a son propre budget,
 * son curseur (anneau, position, geometrie) et sa preuve de fin de recherche.
 * Un budget epuise n'est jamais une preuve d'absence de gare. */
function OpexLongGoodsSearchSiteRings(center, length, cargo, coverage, producing, host = null, pair = null)
{
  local mark = OpexOpsMeasureBegin();
  if (producing) {
    local industry = AIIndustry.GetIndustryID(center);
    if (OPEX_LEVEL_LIMITS && industry >= 0 && OpexIndustryPrimaryRivalServed(industry, center, coverage))
      return { plans = [], stats = OpexLongGoodsInitSiteStats(), reason = "rival_source", ring = 0, ops = 0, length = length };
  }
  local now = AIDate.GetCurrentDate();
  local key = center + ":" + length + ":" + cargo + ":" + coverage + ":" + (producing ? 1 : 0)
      + ":" + AIRail.GetCurrentRailType();
  if (pair != null) key += ":pair:" + pair.src + ":" + pair.dst;
  local radius = host == null ? STATION_SEARCH_RADIUS : host.spread / 2;
  if (host != null) key += ":join:" + host.station + ":" + host.left + ":" + host.top
      + ":" + host.right + ":" + host.bottom + ":" + host.spread;
  local action = "start";
  if (key in LONG_GOODS_SITE_CACHE) {
    local old = LONG_GOODS_SITE_CACHE[key];
    /* Jamais de TTL sur une recherche en attente ni sur un indice positif.
     * Un plafond total reste censure, avec delai de 180 jours avant nouvel essai.
     * TTL 30/180 jours : choix historiques, sans calibration de peremption
     * documentee. */
    if (now < old.used || (old.done && old.hints.len() == 0
        && now - old.date > (old.limited ? 180 : 30))) delete LONG_GOODS_SITE_CACHE[key];
    else action = old.done ? "cached" : "continue";
  }
  if (!(key in LONG_GOODS_SITE_CACHE)) {
    if (LONG_GOODS_SITE_CACHE.len() >= LONG_GOODS_SITE_CACHE_MAX) {
      local oldest = null, date = now + 1;
      foreach (k, entry in LONG_GOODS_SITE_CACHE) if (entry.done && entry.used < date) { oldest = k; date = entry.used; }
      if (oldest != null) delete LONG_GOODS_SITE_CACHE[oldest];
      else return { plans = [], stats = OpexLongGoodsInitSiteStats(), reason = "capacity",
        ring = 0, ops = OpexOpsMeasureEnd(mark), length = length };
    }
    LONG_GOODS_SITE_CACHE[key] <- { ring = 0, pos = 0, geometry = 0, done = false,
      date = now, used = now, stats = OpexLongGoodsInitSiteStats(), hints = [],
      total = 0, slices = 0, limited = false, worked = -1,
      center = center, length = length, cargo = cargo, coverage = coverage, producing = producing,
      station = host == null ? -1 : host.station, railType = AIRail.GetCurrentRailType(),
      src = pair == null ? center : pair.src, dst = pair == null ? center : pair.dst,
      dstTown = pair == null ? -1 : pair.dstTown };
  }
  local scan = LONG_GOODS_SITE_CACHE[key];
  scan.used = now;
  local plans = [];
  local industry = producing ? AIIndustry.GetIndustryID(center) : -1;
  /* Relire le monde meme pour un cache positif ; jamais reutiliser une preuve
   * native stale apres pose voisine, changement de note ou chargement. */
  foreach (hint in scan.hints) {
    local p = OpexLongGoodsProbePlatformSite(hint.anchor, length, hint.axis, hint.sign, hint.side,
        cargo, coverage, producing, industry, scan.stats, host);
    if (p != null) plans.append(p);
  }
  if (scan.hints.len() > 0 && plans.len() == 0) {
    scan.hints.clear(); scan.done = false; scan.ring = 0; scan.pos = 0; scan.geometry = 0;
    scan.stats = OpexLongGoodsInitSiteStats();
    scan.total = 0; scan.slices = 0; scan.limited = false; action = "invalidate";
  }
  local totalLimit = host == null ? LONG_GOODS_SITE_TOTAL_OPS : LONG_GOODS_JOIN_TOTAL_OPS;
  local startRing = scan.ring, startPos = scan.pos, startGeometry = scan.geometry;
  while (plans.len() < 4 && !scan.done && OpexOpsMeasureEnd(mark) < LONG_GOODS_SLICE_OPS
      && scan.total + OpexOpsMeasureEnd(mark) < totalLimit) {
    local r = scan.ring, pos = scan.pos;
    local dx = 0, dy = 0;
    if (r > 0) {
      local edge = pos / (2 * r), order = pos % (2 * r);
      /* Milieu de chaque bord avant ses coins : distance au centre croissante. */
      local along = r + (order % 2 == 0 ? order / 2 : -(order + 1) / 2);
      if (edge == 0) { dx = -r + along; dy = -r; }
      else if (edge == 1) { dx = r; dy = -r + along; }
      else if (edge == 2) { dx = r - along; dy = r; }
      else { dx = -r; dy = r - along; }
    }
    local anchor = OpexLongGoodsOffsetTile(center, dx, dy);
    local clear = anchor >= 0 && OpexLongGoodsIsFlatBuildable(anchor);
    /* Fenetre rapide spread x spread centree sur l'aeroport (12x12 dans le cas mesure).
     * Le coin negatif de l'anneau pair est exclu pour ne pas scanner 13x13. */
    if (host != null && (dx < -((host.spread - 1) / 2) || dy < -((host.spread - 1) / 2))) clear = false;
    /* Un centre occupe refuse les huit geometries d'un coup. */
    if (!clear) { scan.geometry = 7; scan.stats.terrain++; }
    /* Une lecture d'acceptation par axe elimine ses quatre sorties/cotes avant
     * les boucles de terrain et les commandes natives. Pas de tri global cher. */
    if (clear && !producing && host == null && scan.geometry % 4 == 0) {
      local step = scan.geometry == 0 ? 1 : AIMap.GetMapSizeX();
      local last = OpexLongGoodsOffsetTile(anchor, scan.geometry == 0 ? length - 1 : 0,
          scan.geometry == 0 ? 0 : length - 1);
      if (last < 0 || OpexLongGoodsPlatformCargo(anchor, step, length, cargo, coverage, false) < 8) {
        scan.geometry += 3; scan.stats.earlyAcceptance++; clear = false;
      }
    }
    local geometry = scan.geometry;
    scan.geometry++;
    if (scan.geometry == 8) {
      scan.geometry = 0; scan.pos++;
      if (scan.pos >= (r == 0 ? 1 : 8 * r)) { scan.pos = 0; scan.ring++; }
      if (scan.ring > radius) { scan.done = true; scan.date = now; }
    }
    if (!clear) continue;
    local axis = geometry / 4, sign = (geometry % 4) < 2 ? -1 : 1, side = geometry % 2 == 0 ? -1 : 1;
    local p = OpexLongGoodsProbePlatformSite(anchor, length, axis, sign, side, cargo, coverage, producing, industry, scan.stats, host);
    if (p == null) continue;
    plans.append(p);
    scan.hints.append({ anchor = anchor, axis = axis, sign = sign, side = side });
  }
  /* Des que des plans existent, ils suffisent a l'admission ; pas de scan
   * jusqu'a douze resultats qui affame la destination. */
  if (plans.len() > 0) { scan.done = true; scan.date = now; }
  local ops = OpexOpsMeasureEnd(mark);
  /* Un indice positif revalide ne consomme pas une nouvelle recherche. */
  if (action != "cached") { scan.total += ops; scan.slices++; }
  scan.worked = AIController.GetTick();
  if (!scan.done && scan.total >= totalLimit) { scan.done = true; scan.limited = true; scan.date = now; }
  local reason = plans.len() > 0 ? "OK" : (scan.limited ? "total_budget" : (!scan.done ? "budget" : "exhausted"));
  if (DECISION_LOG) OpexLongGoodsLog("SITE_STEP", "src=" + scan.src + " dst=" + scan.dst
      + " side=" + (producing ? "A" : "B") + " station=" + scan.station + " action=" + action
      + " from=" + startRing + ":" + startPos + ":" + startGeometry
      + " next=" + scan.ring + ":" + scan.pos + ":" + scan.geometry + " reason=" + reason
      + " slices=" + scan.slices + " ops=" + ops + " total_ops=" + scan.total + " limit=" + totalLimit
      + " early_acceptance=" + scan.stats.earlyAcceptance);
  return { plans = plans, stats = scan.stats, reason = reason, ring = scan.ring,
    ops = ops, length = length, cacheKey = key };
}

/* The source scan is private to this OD. Retire only the tested exit and
 * parallel side. Its saved cursor already points past the published hints. */
function OpexLongGoodsAdvanceSrcSite(candidate, site, coverage)
{
  local axis = site.step == 1 ? 0 : 1;
  local sign = site.lead > site.station_exit ? 1 : -1;
  local side = site.parallel.anchor > site.anchor ? 1 : -1;
  local railType = AIRail.GetCurrentRailType();
  foreach (scan in LONG_GOODS_SITE_CACHE) {
    if (!("producing" in scan) || !scan.producing || scan.src != candidate.src
        || scan.dst != candidate.dst || scan.cargo != candidate.cargo
        || scan.length != site.length || scan.coverage != coverage || scan.railType != railType) continue;
    foreach (i, hint in scan.hints) {
      if (hint.anchor != site.anchor || hint.axis != axis || hint.sign != sign || hint.side != side) continue;
      scan.hints.remove(i);
      if (scan.hints.len() == 0) {
        scan.limited = scan.total >= LONG_GOODS_SITE_TOTAL_OPS;
        scan.done = scan.limited || scan.ring > STATION_SEARCH_RADIUS;
        scan.date = AIDate.GetCurrentDate();
      }
      if (DECISION_LOG) OpexLongGoodsLog("RETRY_SITE", "src=" + candidate.src + " dst=" + candidate.dst
          + " anchor=" + site.anchor + " lead=" + site.lead + " parallel=" + site.parallel.anchor
          + " remaining=" + scan.hints.len() + " ring=" + scan.ring);
      return;
    }
  }
}

/* Rayon du carre urbain : 12 jusqu'a 3000 hab., puis +2 par millier au-dela,
 * plafond 18. Heuristique historique de population, non derivee des zones
 * du jeu ni d'une mesure citee. */
function OpexLongGoodsFunnelTownRadius(population)
{
  if (population <= 3000) return 12;
  local band = (population - 1) / 1000;
  local radius = 8 + 2 * band;
  if (radius > 18) radius = 18;
  return radius;
}

/* Deux quais seuls. Axe 0 : longueur en X et 2 en Y. L'ancre Valuate est
 * le coin Nord-Ouest (coordonnees minimales) de ce rectangle. */
function OpexLongGoodsFunnelSpanSize(axis, length)
{
  return { w = axis == 0 ? length : 2, h = axis == 0 ? 2 : length };
}

function OpexLongGoodsFunnelAnchorBounds(center, radius, w, h)
{
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local minX = cx - radius;
  if (minX < 0) minX = 0;
  local minY = cy - radius;
  if (minY < 0) minY = 0;
  local maxX = cx + radius;
  local fitX = mapX - w;
  if (maxX > fitX) maxX = fitX;
  if (maxX >= mapX) maxX = mapX - 1;
  local maxY = cy + radius;
  local fitY = mapY - h;
  if (maxY > fitY) maxY = fitY;
  if (maxY >= mapY) maxY = mapY - 1;
  if (minX > maxX || minY > maxY) return null;
  return { minX = minX, minY = minY, maxX = maxX, maxY = maxY };
}

/* Liste native, une par axe. Pas de KeepTop : l'index squirrel reprend
 * apres reconstruction. L'acceptation retenue est strictement superieure a 7. */
function OpexLongGoodsFunnelRankAnchors(center, radius, w, h, cargo, coverage, entry)
{
  local box = OpexLongGoodsFunnelAnchorBounds(center, radius, w, h);
  if (box == null) return null;
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(box.minX, box.minY), AIMap.GetTileIndex(box.maxX, box.maxY));
  entry.tiles = tiles.Count();
  tiles.Valuate(AITile.IsBuildableRectangle, w, h);
  tiles.KeepValue(1);
  entry.buildable = tiles.Count();
  tiles.Valuate(AITile.GetCargoAcceptance, cargo, w, h, coverage);
  tiles.KeepAboveValue(7);
  entry.accepting = tiles.Count();
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  return tiles;
}

function OpexLongGoodsFunnelHasAnchor(entry, anchor)
{
  foreach (tile in entry.anchors) if (tile == anchor) return true;
  return false;
}

function OpexLongGoodsFunnelQuayFlat(anchor, length, axis)
{
  local ux = axis == 0 ? 1 : 0;
  local uy = axis == 0 ? 0 : 1;
  local px = axis == 0 ? 0 : 1;
  local py = axis == 0 ? 1 : 0;
  for (local i = 0; i < length; i++) {
    if (!OpexLongGoodsIsFlatBuildable(OpexLongGoodsOffsetTile(anchor, ux * i, uy * i))) return false;
    if (!OpexLongGoodsIsFlatBuildable(OpexLongGoodsOffsetTile(anchor, ux * i + px, uy * i + py))) return false;
  }
  return true;
}

/* Le signe positif sort apres le quai. Le signe negatif place la tete
 * avant l'ancre, donc en coordonnees negatives. */
function OpexLongGoodsFunnelExitSign(anchor, length, axis, source)
{
  local anchorCoord = axis == 0 ? AIMap.GetTileX(anchor) : AIMap.GetTileY(anchor);
  local sourceCoord = axis == 0 ? AIMap.GetTileX(source) : AIMap.GetTileY(source);
  local mid = anchorCoord + (length - 1) / 2;
  return sourceCoord >= mid ? 1 : -1;
}

function OpexLongGoodsFunnelThroatBuildable(anchor, length, axis, sign)
{
  local ux = axis == 0 ? 1 : 0;
  local uy = axis == 0 ? 0 : 1;
  local px = axis == 0 ? 0 : 1;
  local py = axis == 0 ? 1 : 0;
  local leadIndex = sign > 0 ? length : -1;
  local lead = OpexLongGoodsOffsetTile(anchor, ux * leadIndex, uy * leadIndex);
  local lead2 = OpexLongGoodsOffsetTile(lead, px, py);
  if (!OpexLongGoodsIsFlatBuildable(lead) || !OpexLongGoodsIsFlatBuildable(lead2)) return false;
  return OpexLongGoodsIsFlatBuildable(OpexLongGoodsOffsetTile(lead, -px, -py));
}

/* AITestMode reste dans OpexLongGoodsProbePlatformSite. Un quai qui n'est plus plat
 * invalide l'ancre ; une tete refusee depend de la source et reste en cache. */
function OpexLongGoodsFunnelProbeTile(anchor, length, axis, source, cargo, coverage, stats, verdict)
{
  verdict.plan = null;
  verdict.drop = false;
  if (!OpexLongGoodsFunnelQuayFlat(anchor, length, axis)) { verdict.drop = true; return; }
  local sign = OpexLongGoodsFunnelExitSign(anchor, length, axis, source);
  if (!OpexLongGoodsFunnelThroatBuildable(anchor, length, axis, sign)) return;
  verdict.plan = OpexLongGoodsProbePlatformSite(anchor, length, axis, sign, 1, cargo, coverage, false, -1, stats, null);
}

function OpexLongGoodsFunnelBudgetStopReason(entry, mark, charged)
{
  local spent = OpexOpsMeasureEnd(mark);
  local ops = spent - charged;
  if (entry.total + ops >= LONG_GOODS_SITE_TOTAL_OPS) return "total_budget";
  if (spent >= LONG_GOODS_SLICE_OPS) return "budget";
  return null;
}

/* Cle ville + axe, partagee entre les sources. Longueur, cargo et captage
 * restent dans la cle pour ne pas melanger des rectangles differents. */
function OpexLongGoodsFunnelGetEntry(town, axis, length, cargo, coverage)
{
  local now = AIDate.GetCurrentDate();
  local key = "funnel:" + town + ":" + axis + ":" + length + ":" + cargo + ":" + coverage;
  if (key in LONG_GOODS_SITE_CACHE) {
    local old = LONG_GOODS_SITE_CACHE[key];
    /* Memes TTL historiques 30/180 jours que les sites hors entonnoir. */
    if (old.done && now - old.date > (old.limited ? 180 : 30)) delete LONG_GOODS_SITE_CACHE[key];
    else { old.used = now; return old; }
  }
  if (LONG_GOODS_SITE_CACHE.len() >= LONG_GOODS_SITE_CACHE_MAX) {
    local oldest = null;
    local date = now + 1;
    foreach (k, item in LONG_GOODS_SITE_CACHE)
      if (item.done && item.used < date) { oldest = k; date = item.used; }
    if (oldest != null) delete LONG_GOODS_SITE_CACHE[oldest];
    else return null;
  }
  local entry = {
    funnel = true, town = town, axis = axis, length = length, cargo = cargo, coverage = coverage,
    radius = 0, anchors = [], cursor = 0, done = false, limited = false, centerReject = false,
    date = now, used = now, total = 0, slices = 0, worked = -1,
    tiles = 0, buildable = 0, accepting = 0, probes = {}
  };
  LONG_GOODS_SITE_CACHE[key] <- entry;
  return entry;
}

function OpexLongGoodsFunnelDropAnchor(entry, anchor)
{
  local kept = [];
  local removedAt = -1;
  for (local i = 0; i < entry.anchors.len(); i++) {
    if (removedAt < 0 && entry.anchors[i] == anchor) { removedAt = i; continue; }
    kept.append(entry.anchors[i]);
  }
  entry.anchors = kept;
  if (removedAt < 0 || typeof entry.probes != "table") return;
  foreach (src, probe in entry.probes) {
    if (typeof probe != "table") continue;
    if (probe.hint == anchor) probe.hint = -1;
    if (probe.index > removedAt) probe.index--;
  }
}

/* Remplit les ancres plates. Ne sonde pas : la tete depend de la source.
 * Le budget se lit entre les lots, pas au milieu d'un lot de cinq. */
function OpexLongGoodsFunnelScanAnchors(entry, center, radius, mark, charged)
{
  local stop = OpexLongGoodsFunnelBudgetStopReason(entry, mark, charged);
  if (stop != null) return { checked = 0, reason = stop };
  if (entry.radius != radius) {
    entry.radius = radius;
    entry.anchors = [];
    entry.cursor = 0;
    entry.done = false;
    entry.limited = false;
    entry.probes = {};
  }
  local span = OpexLongGoodsFunnelSpanSize(entry.axis, entry.length);
  local tiles = OpexLongGoodsFunnelRankAnchors(center, radius, span.w, span.h, entry.cargo, entry.coverage, entry);
  if (tiles == null) {
    entry.tiles = 0;
    entry.buildable = 0;
    entry.accepting = 0;
    entry.done = true;
    entry.limited = false;
    entry.date = AIDate.GetCurrentDate();
    return { checked = 0, reason = "exhausted" };
  }
  local checked = 0;
  local batch = 0;
  local index = 0;
  for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next()) {
    if (index < entry.cursor) { index++; continue; }
    if (batch == LONG_GOODS_FUNNEL_BATCH) {
      local halt = OpexLongGoodsFunnelBudgetStopReason(entry, mark, charged);
      if (halt != null) return { checked = checked, reason = halt };
      batch = 0;
    }
    entry.cursor = index + 1;
    checked++;
    batch++;
    index++;
    if (OpexLongGoodsFunnelQuayFlat(tile, entry.length, entry.axis)
        && entry.anchors.len() < LONG_GOODS_FUNNEL_ANCHORS
        && !OpexLongGoodsFunnelHasAnchor(entry, tile)) entry.anchors.append(tile);
    if (entry.anchors.len() >= LONG_GOODS_FUNNEL_ANCHORS) break;
  }
  entry.done = true;
  entry.limited = false;
  entry.date = AIDate.GetCurrentDate();
  return { checked = checked, reason = "exhausted" };
}

function OpexLongGoodsFunnelSourceRow(entry, source)
{
  if (!("probes" in entry) || typeof entry.probes != "table") entry.probes <- {};
  if (!(source in entry.probes))
    entry.probes.rawset(source, { index = 0, hint = -1, done = false });
  return entry.probes[source];
}

/* hint est l'index de tuile deja accepte, jamais le resultat AITestMode.
 * Chaque source ne refait que la tete orientee et la sonde. */
function OpexLongGoodsFunnelProbeSites(entry, source, coverage, stats, plans, mark, charged)
{
  local stop = OpexLongGoodsFunnelBudgetStopReason(entry, mark, charged);
  if (stop != null) return { checked = 0, ok = 0, reason = stop };
  local probe = OpexLongGoodsFunnelSourceRow(entry, source);
  local checked = 0;
  local ok = 0;
  local batch = 0;
  local verdict = { plan = null, drop = false };
  if (probe.hint >= 0) {
    if (!OpexLongGoodsFunnelHasAnchor(entry, probe.hint)) probe.hint = -1;
    else {
      OpexLongGoodsFunnelProbeTile(probe.hint, entry.length, entry.axis, source, entry.cargo, coverage, stats, verdict);
      checked++;
      batch++;
      if (verdict.drop) {
        OpexLongGoodsFunnelDropAnchor(entry, probe.hint);
        probe.hint = -1;
      } else if (verdict.plan != null) {
        if (plans.len() < 4) plans.append(verdict.plan);
        ok++;
      } else probe.hint = -1;
    }
  }
  while (plans.len() < 4 && probe.index < entry.anchors.len()) {
    if (batch == LONG_GOODS_FUNNEL_BATCH) {
      local halt = OpexLongGoodsFunnelBudgetStopReason(entry, mark, charged);
      if (halt != null) return { checked = checked, ok = ok, reason = halt };
      batch = 0;
    }
    local anchor = entry.anchors[probe.index];
    if (anchor == probe.hint) { probe.index++; continue; }
    verdict.plan = null;
    verdict.drop = false;
    OpexLongGoodsFunnelProbeTile(anchor, entry.length, entry.axis, source, entry.cargo, coverage, stats, verdict);
    checked++;
    batch++;
    if (verdict.drop) {
      OpexLongGoodsFunnelDropAnchor(entry, anchor);
      continue;
    }
    probe.index++;
    if (verdict.plan != null) {
      plans.append(verdict.plan);
      probe.hint = anchor;
      ok++;
    }
  }
  local reason = "exhausted";
  if (ok > 0) reason = "OK";
  else if (probe.index < entry.anchors.len() || !entry.done) reason = "budget";
  else probe.done = true;
  return { checked = checked, ok = ok, reason = reason };
}

function OpexLongGoodsFunnelLogTrace(town, axis, radius, tiles, buildable, accepting, checked, ok, ops, reason)
{
  if (!DECISION_LOG) return;
  OpexLongGoodsLog("SITE_FUNNEL", "town=" + town + " axis=" + axis + " radius=" + radius
      + " tiles=" + tiles + " buildable=" + buildable + " accepting=" + accepting
      + " checked=" + checked + " ok=" + ok + " ops=" + ops + " reason=" + reason);
}

function OpexLongGoodsFunnelSearchSite(candidate, length, coverage)
{
  local mark = OpexOpsMeasureBegin();
  local plans = [];
  local stats = OpexLongGoodsInitSiteStats();
  local town = ("dstTown" in candidate) ? candidate.dstTown : -1;
  local ops = 0;
  if (town < 0 || !AITown.IsValidTown(town)) {
    ops = OpexOpsMeasureEnd(mark);
    OpexLongGoodsFunnelLogTrace(town, -1, 0, 0, 0, 0, 0, 0, ops, "exhausted");
    return { plans = plans, stats = stats, reason = "exhausted", ring = 0, ops = ops, length = length };
  }
  local center = AITown.GetLocation(town);
  local radius = OpexLongGoodsFunnelTownRadius(AITown.GetPopulation(town));
  local charged = 0;
  local sawBudget = false;
  local sawTotal = false;
  local sawCapacity = false;
  local lastRing = 0;
  local cargo = candidate.cargo;
  local source = candidate.src;
  if (LONG_GOODS_FUNNEL_CENTER_TEST > 0) {
    local cached0 = OpexLongGoodsFunnelGetEntry(town, 0, length, cargo, coverage);
    local cached1 = OpexLongGoodsFunnelGetEntry(town, 1, length, cargo, coverage);
    if ((cached0 != null && ("centerReject" in cached0) && cached0.centerReject)
        || (cached1 != null && ("centerReject" in cached1) && cached1.centerReject)) {
      return { plans = plans, stats = stats, reason = "exhausted", ring = 0,
        ops = OpexOpsMeasureEnd(mark), length = length };
    }
    if (cached0 != null && cached0.done && cached0.anchors.len() == 0
        && cached1 != null && cached1.done && cached1.anchors.len() == 0) {
      return { plans = plans, stats = stats, reason = "exhausted", ring = 0,
        ops = OpexOpsMeasureEnd(mark), length = length };
    }
    if (cached0 != null && cached0.cursor == 0 && cached0.anchors.len() == 0 && !cached0.done) {
      /* Pre-test d'emprise du quai (w x h = length x 2 puis 2 x length) centree sur la ville. */
      local centerAcc = -1;
      local bestW = length;
      local bestH = 2;
      local cx = AIMap.GetTileX(center);
      local cy = AIMap.GetTileY(center);
      local mapX = AIMap.GetMapSizeX();
      local mapY = AIMap.GetMapSizeY();
      for (local axis = 0; axis < 2; axis++) {
        local w = axis == 0 ? length : 2;
        local h = axis == 0 ? 2 : length;
        local x0 = cx - (w / 2);
        local y0 = cy - (h / 2);
        if (x0 < 0) x0 = 0;
        if (y0 < 0) y0 = 0;
        if (x0 > mapX - w) x0 = mapX - w;
        if (y0 > mapY - h) y0 = mapY - h;
        local tile0 = AIMap.GetTileIndex(x0, y0);
        if (AIMap.IsValidTile(tile0)) {
          local acc = AITile.GetCargoAcceptance(tile0, cargo, w, h, coverage);
          if (acc > centerAcc) {
            centerAcc = acc;
            bestW = w;
            bestH = h;
          }
        }
      }
      if (centerAcc < 8) {
        cached0.done = true;
        cached0.limited = false;
        cached0.centerReject = true;
        cached0.date = AIDate.GetCurrentDate();
        if (cached1 != null) {
          cached1.done = true;
          cached1.limited = false;
          cached1.centerReject = true;
          cached1.date = cached0.date;
        }
        if (DECISION_LOG) OpexLongGoodsLog("SITE_FUNNEL", "town=" + town + " reason=CENTER_REJECT center_acc=" + centerAcc + " w=" + bestW + " h=" + bestH);
        return { plans = plans, stats = stats, reason = "exhausted", ring = 0,
          ops = OpexOpsMeasureEnd(mark), length = length };
      }
    }
  }
  for (local axis = 0; axis < 2 && plans.len() < 4; axis++) {
    local entry = OpexLongGoodsFunnelGetEntry(town, axis, length, cargo, coverage);
    if (entry == null) {
      sawCapacity = true;
      OpexLongGoodsFunnelLogTrace(town, axis, radius, 0, 0, 0, 0, 0, 0, "capacity");
      break;
    }
    local checked = 0;
    local ok = 0;
    local axisReason = entry.done ? "exhausted" : "budget";
    if (!entry.done) {
      local step = OpexLongGoodsFunnelScanAnchors(entry, center, radius, mark, charged);
      checked = step.checked;
      axisReason = step.reason;
    }
    if (plans.len() < 4 && axisReason != "budget" && axisReason != "total_budget") {
      local probed = OpexLongGoodsFunnelProbeSites(entry, source, coverage, stats, plans, mark, charged);
      checked += probed.checked;
      ok = probed.ok;
      axisReason = probed.reason;
    }
    local nowOps = OpexOpsMeasureEnd(mark);
    ops = nowOps - charged;
    entry.total += ops;
    charged = nowOps;
    entry.slices++;
    entry.used = AIDate.GetCurrentDate();
    entry.worked = AIController.GetTick();
    if (!entry.done && entry.total >= LONG_GOODS_SITE_TOTAL_OPS) {
      entry.done = true;
      entry.limited = true;
      entry.date = entry.used;
      axisReason = "total_budget";
    }
    if (axisReason == "budget") sawBudget = true;
    if (axisReason == "total_budget") sawTotal = true;
    lastRing = entry.cursor;
    OpexLongGoodsFunnelLogTrace(town, axis, radius, entry.tiles, entry.buildable, entry.accepting,
        checked, ok, ops, axisReason);
  }
  local verdict = plans.len() > 0 ? "OK" : (sawBudget ? "budget" : (sawTotal ? "total_budget"
      : (sawCapacity ? "capacity" : "exhausted")));
  return { plans = plans, stats = stats, reason = verdict, ring = lastRing,
    ops = OpexOpsMeasureEnd(mark), length = length };
}

function OpexLongGoodsFunnelStepBg(entry)
{
  local mark = OpexOpsMeasureBegin();
  local town = entry.town;
  local reason = "exhausted";
  local checked = 0;
  if (!AITown.IsValidTown(town)) {
    entry.done = true;
    entry.date = AIDate.GetCurrentDate();
  } else if (!entry.done) {
    local center = AITown.GetLocation(town);
    local radius = OpexLongGoodsFunnelTownRadius(AITown.GetPopulation(town));
    local step = OpexLongGoodsFunnelScanAnchors(entry, center, radius, mark, 0);
    checked = step.checked;
    reason = step.reason;
  }
  local ops = OpexOpsMeasureEnd(mark);
  entry.total += ops;
  entry.slices++;
  entry.used = AIDate.GetCurrentDate();
  entry.worked = AIController.GetTick();
  if (!entry.done && entry.total >= LONG_GOODS_SITE_TOTAL_OPS) {
    entry.done = true;
    entry.limited = true;
    entry.date = entry.used;
    reason = "total_budget";
  }
  OpexLongGoodsFunnelLogTrace(town, entry.axis, entry.radius, entry.tiles, entry.buildable,
      entry.accepting, checked, 0, ops, reason);
}

function OpexLongGoodsFunnelInvalidate(town, anchor)
{
  if (town < 0 || anchor < 0) return;
  foreach (key, entry in LONG_GOODS_SITE_CACHE) {
    if (!("funnel" in entry) || !entry.funnel || entry.town != town) continue;
    OpexLongGoodsFunnelDropAnchor(entry, anchor);
  }
}

function OpexLongGoodsFunnelValidateSavedEntry(scan)
{
  foreach (field in ["town", "axis", "radius", "length", "cargo", "coverage", "cursor",
      "date", "used", "total", "slices", "worked", "tiles", "buildable", "accepting"])
    if (!(field in scan) || typeof scan[field] != "integer") return false;
  foreach (field in ["done", "limited", "funnel"])
    if (!(field in scan) || typeof scan[field] != "bool") return false;
  if (!("centerReject" in scan)) scan.centerReject <- false;
  else if (typeof scan.centerReject != "bool") return false;
  /* 18 reproduit la borne du rayon heuristique d'OpexLongGoodsFunnelTownRadius. */
  if (scan.town < 0 || (scan.axis != 0 && scan.axis != 1) || scan.radius < 0 || scan.radius > 18
      || scan.length < 1 || scan.length > 64 || scan.cargo < 0 || scan.coverage < 0
      || scan.coverage > 64 || scan.cursor < 0 || scan.cursor > 4096 || scan.total < 0
      || scan.slices < 0 || scan.tiles < 0 || scan.buildable < 0 || scan.accepting < 0
      || (scan.limited && !scan.done)) return false;
  if (!("anchors" in scan) || typeof scan.anchors != "array"
      || scan.anchors.len() > LONG_GOODS_FUNNEL_ANCHORS) return false;
  foreach (anchor in scan.anchors)
    if (typeof anchor != "integer" || anchor < 0) return false;
  if (!("probes" in scan) || scan.probes == null) scan.probes <- {};
  else if (typeof scan.probes != "table") return false;
  else {
    foreach (src, probe in scan.probes) {
      if (typeof src != "integer" || typeof probe != "table") return false;
      if (!("index" in probe) || typeof probe.index != "integer" || probe.index < 0) return false;
      if (!("hint" in probe) || typeof probe.hint != "integer" || probe.hint < -1) return false;
      if (!("done" in probe) || typeof probe.done != "bool") return false;
    }
  }
  return true;
}

/* Une seule tranche par tour, la recherche la moins recemment travaillee.
 * Ne depend plus du prochain rafraichissement (parfois annuel) du portefeuille.
 * Aucun candidat financier n'est conserve/publie par ce worker. */
function OpexLongGoodsStepSiteCache()
{
  local selected = null, selectedKey = null;
  foreach (key, scan in LONG_GOODS_SITE_CACHE) {
    if (scan.done) continue;
    if (selected == null || scan.worked < selected.worked) { selected = scan; selectedKey = key; }
  }
  if (selected == null) return;
  /* Une entree d'entonnoir ne reprend jamais comme une spirale. */
  if (("funnel" in selected) && selected.funnel) {
    OpexLongGoodsFunnelStepBg(selected);
    return;
  }
  local host = null;
  if (selected.station >= 0) {
    host = OpexLongGoodsJoinHostBounds(selected.station, selected.dstTown, selected.cargo);
    if (host.reason != "OK") {
      selected.done = true; selected.date = AIDate.GetCurrentDate();
      if (DECISION_LOG) OpexLongGoodsLog("SITE_B_JOIN", "src=" + selected.src + " dst=" + selected.dst
          + " phase=background station=" + selected.station + " reason=" + host.reason + " ok=0");
      return;
    }
  }
  local railType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(selected.railType);
  local center = host == null ? selected.center
      : AIMap.GetTileIndex((host.left + host.right) / 2, (host.top + host.bottom) / 2);
  local result = OpexLongGoodsSearchSiteRings(center, selected.length, selected.cargo,
      selected.coverage, selected.producing, host, selected);
  AIRail.SetCurrentRailType(railType);
  /* Une extension de l'hote change la cle ; ne pas laisser son ancien scan
   * inacheve reprendre indefiniment. La nouvelle entree garde sa propre borne. */
  if (!("cacheKey" in result) || result.cacheKey != selectedKey) delete LONG_GOODS_SITE_CACHE[selectedKey];
  if (DECISION_LOG) OpexLongGoodsLogSiteSearch(selected, result, selected.producing ? "A" : "B", "background");
}

/* NoAI 15.3 n'expose pas GetCargoAcceptance sur AIStation. La liste de
 * couverture est le masque moteur (union dedupliquee, arrets routiers inclus).
 * radius=0 n'est respecte par AITile qu'avec modified_catchment actif. */
function OpexLongGoodsJoinHostBounds(station, town, cargo)
{
  local host = { station = station, reason = "host", acceptance = 0,
    left = AIMap.GetMapSizeX(), top = AIMap.GetMapSizeY(), right = -1, bottom = -1,
    spread = AIGameSettings.GetValue("station.station_spread") };
  if (!AIStation.IsValidStation(station) || !AIStation.HasStationType(station, AIStation.STATION_AIRPORT)
      || AIStation.GetNearestTown(station) != town) return host;
  local airport = AITileList_StationType(station, AIStation.STATION_AIRPORT);
  if (airport.IsEmpty() || AITile.GetOwner(airport.Begin()) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) return host;
  if (!AIGameSettings.GetValue("station.distant_join_stations")) { host.reason = "join_disabled"; return host; }
  if (!AIGameSettings.GetValue("station.modified_catchment")) { host.reason = "catchment_mode"; return host; }
  local parts = AITileList_StationType(station, AIStation.STATION_ANY);
  for (local t = parts.Begin(); !parts.IsEnd(); t = parts.Next()) {
    local x = AIMap.GetTileX(t), y = AIMap.GetTileY(t);
    host.left = min(host.left, x); host.right = max(host.right, x);
    host.top = min(host.top, y); host.bottom = max(host.bottom, y);
  }
  if (host.right < 0 || host.right - host.left + 1 > host.spread
      || host.bottom - host.top + 1 > host.spread) { host.reason = "spread"; return host; }
  local catchment = AITileList_StationCoverage(station);
  for (local t = catchment.Begin(); !catchment.IsEnd(); t = catchment.Next()) {
    local value = AITile.GetCargoAcceptance(t, cargo, 1, 1, 0);
    if (value < 0) { host.reason = "acceptance_unknown"; return host; }
    host.acceptance += value;
    if (host.acceptance >= 8) break;
  }
  host.reason = host.acceptance >= 8 ? "OK" : "acceptance";
  return host;
}

function OpexLongGoodsJoinFitsSpread(host, first, last)
{
  return max(host.right, AIMap.GetTileX(last)) - min(host.left, AIMap.GetTileX(first)) + 1 <= host.spread
      && max(host.bottom, AIMap.GetTileY(last)) - min(host.top, AIMap.GetTileY(first)) + 1 <= host.spread;
}

function OpexLongGoodsSearchJoinSite(candidate, length, coverage, phase)
{
  local mark = OpexOpsMeasureBegin();
  local result = { plans = [], stats = OpexLongGoodsInitSiteStats(), reason = "no_airport",
    ring = 0, ops = 0, length = length };
  local stations = AIStationList(AIStation.STATION_AIRPORT);
  local ids = [];
  for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next())
    if (AIStation.GetNearestTown(id) == candidate.dstTown) ids.append(id);
  local key = candidate.src + ":" + candidate.dst + ":" + length + ":" + candidate.cargo;
  if (!(key in LONG_GOODS_JOIN_CURSOR)) {
    if (LONG_GOODS_JOIN_CURSOR.len() >= LONG_GOODS_SITE_CACHE_MAX) LONG_GOODS_JOIN_CURSOR.clear();
    LONG_GOODS_JOIN_CURSOR[key] <- 0;
  }
  local start = LONG_GOODS_JOIN_CURSOR[key];
  for (local i = 0; i < ids.len(); i++) {
    local index = (start + i) % ids.len();
    local host = OpexLongGoodsJoinHostBounds(ids[index], candidate.dstTown, candidate.cargo);
    local reason = host.reason;
    /* Ne pas attribuer les compteurs du precedent aeroport a cet hote. */
    result = { plans = [], stats = OpexLongGoodsInitSiteStats(), reason = reason,
      ring = 0, ops = 0, length = length };
    if (reason == "OK") {
      result = OpexLongGoodsSearchSiteRings(AIMap.GetTileIndex((host.left + host.right) / 2, (host.top + host.bottom) / 2), length,
          candidate.cargo, coverage, false, host, candidate);
      reason = result.reason;
    }
    if (DECISION_LOG) OpexLongGoodsLog("SITE_B_JOIN", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=" + phase + " station=" + host.station + " ok=" + (result.plans.len() > 0 ? 1 : 0)
        + " reason=" + reason + " acceptance=" + host.acceptance + " spread=" + host.spread
        + " terrain=" + result.stats.terrain + " parallel=" + result.stats.parallel
        + " authority=" + result.stats.authority + " native=" + result.stats.native
        + " spread_refused=" + result.stats.spread + " error=" + result.stats.error
        + " scan_ops=" + result.ops + " ops=" + OpexOpsMeasureEnd(mark));
    if (result.plans.len() > 0 || reason == "budget") {
      LONG_GOODS_JOIN_CURSOR[key] = index;
      result.ops = OpexOpsMeasureEnd(mark);
      return result;
    }
    result.reason = reason;
    LONG_GOODS_JOIN_CURSOR[key] = (index + 1) % ids.len();
    if (i + 1 < ids.len() && OpexOpsMeasureEnd(mark) >= LONG_GOODS_SLICE_OPS) {
      result.reason = "budget"; break;
    }
  }
  result.ops = OpexOpsMeasureEnd(mark);
  if (ids.len() == 0 && DECISION_LOG) OpexLongGoodsLog("SITE_B_JOIN", "src=" + candidate.src
      + " dst=" + candidate.dst + " phase=" + phase + " station=-1 ok=0 reason=no_airport");
  return result;
}

function OpexLongGoodsTariffTile(platform)
{
  return ("stationId" in platform) ? AIStation.GetLocation(platform.stationId) : platform.anchor;
}

/* Avant devis/depense : la station a pu s'etendre pendant A*. Proteger ses
 * tuiles et les routes de desserte dans sa boite (+1), y compris les arrets routiers.
 * Le rollback commun retire des tuiles rail, jamais la station composite. */
function OpexLongGoodsJoinRouteClear(candidate, plan)
{
  if (!("hostAirportStationId" in plan.planB)) return true;
  local host = OpexLongGoodsJoinHostBounds(plan.planB.hostAirportStationId, candidate.dstTown, candidate.cargo);
  local reason = host.reason;
  local parts = AITileList_StationType(host.station, AIStation.STATION_ANY);
  if (reason == "OK") {
    foreach (path in [plan.tiles, plan.tiles2]) {
      if (path == null) { reason = "double_missing"; break; }
      foreach (t in path) {
        local x = AIMap.GetTileX(t), y = AIMap.GetTileY(t);
        if (parts.HasItem(t) || (AIRoad.IsRoadTile(t) && x >= host.left - 1 && x <= host.right + 1
            && y >= host.top - 1 && y <= host.bottom + 1)) { reason = "protected_route"; break; }
      }
      if (reason != "OK") break;
    }
  }
  if (reason == "OK") {
    local p = plan.planB, q = plan.planB2;
    if (q == null || p.step != q.step || p.length != q.length) reason = "double_geometry";
    else {
      local first = min(p.anchor, q.anchor), last = max(p.anchor, q.anchor) + (p.length - 1) * p.step;
      local sideways = p.step == 1 ? AIMap.GetMapSizeX() : 1;
      if (abs(p.anchor - q.anchor) != sideways || !OpexLongGoodsJoinFitsSpread(host, first, last)) reason = "spread";
      foreach (platform in [p, q]) {
        if (!OpexLongGoodsIsFlatBuildable(platform.lead)) reason = "occupied";
        for (local i = 0; i < platform.length; i++)
          if (!OpexLongGoodsIsFlatBuildable(platform.anchor + i * platform.step)) reason = "occupied";
      }
      if (reason == "OK") {
        local accounting = AIAccounting();
        local test = AITestMode();
        if (!AIRail.BuildRailStation(first, p.direction, 2, p.length, host.station)) reason = "native";
      }
    }
  }
  if (DECISION_LOG) OpexLongGoodsLog("SITE_B_JOIN", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=recheck station=" + host.station + " ok=" + (reason == "OK" ? 1 : 0) + " reason=" + reason);
  return reason == "OK";
}

function OpexLongGoodsLogSiteSearch(candidate, scan, side, phase)
{
  local s = scan.stats;
  OpexLongGoodsLog("SITE", "src=" + candidate.src + " dst=" + candidate.dst + " side=" + side
      + " phase=" + phase + " reason=" + scan.reason + " plans=" + scan.plans.len()
      + " length=" + scan.length + " ring=" + scan.ring + " ops=" + scan.ops
      + " clear=" + s.nClear + " cargo=" + s.nCargo + " cmd=" + s.nCmd
      + " terrain=" + s.terrain + " acceptance=" + s.acceptance + " parallel=" + s.parallel
      + " authority=" + s.authority + " native=" + s.native + " catchment=" + s.catchment
      + " spread=" + s.spread + " error=" + s.error
      + (("pocket" in s) ? " pocket=" + s.pocket : "")
      + (("foreign" in s) ? " foreign=" + s.foreign : "")
      + (("foreignMemo" in s) ? " foreign_memo=" + s.foreignMemo : ""));
  foreach (p in scan.plans) OpexLongGoodsLog("SITE_PLAN", "src=" + candidate.src + " dst=" + candidate.dst
      + " side=" + side + " phase=" + phase + " anchor=" + p.anchor + " parallel=" + p.parallel.anchor
      + " direction=" + p.direction + " length=" + p.length + " exit=" + p.station_exit + " lead=" + p.lead
      + " cargo_value=" + p.cargoValue + " threshold=" + (side == "B" ? 8 : 1));
}

/* Seule exception de proximite : cote A, quai NON-GOOD livrant exactement
 * cette usine. Cote B et tous les autres voisins restent controles. */
function OpexLongGoodsAllowSrcNeighbour(candidate, line, end)
{
  return OpexIsLongGoodsCandidate(candidate) && end == "A" && line.originB == candidate.src
      && line.cargo != candidate.cargo;
}

function OpexLongGoodsTick(owner)
{
  if (!SAVE_FULL_STATE) return; // transactions et identites exigent la sauvegarde complete.
  if (LONG_GOODS_STATE == null) LONG_GOODS_STATE = OpexLongGoodsInitState();
  OpexLongGoodsObserveFactories(owner);
  OpexLongGoodsStepSiteCache();
  OpexLongGoodsContinueGrowth(owner);
}

/* Condition du controle avant pose qui lache : nommee sous DECISION_LOG
 * (V233L_RECHECK cause=...), les STALE a cout nul restant sinon sans cause. */
function OpexLongGoodsLogRecheckFail(candidate, plan, cause)
{
  if (DECISION_LOG) {
    OpexLongGoodsLog("RECHECK", "src=" + candidate.src + " dst=" + candidate.dst
        + " cause=" + cause + (plan == null ? " phase=supply" : " double=" + plan.doubleTrack));
  }
  return false;
}

function OpexLongGoodsRecheckBeforeBuild(candidate, plan, supplyOnly = false)
{
  local industry = AIIndustry.GetIndustryID(candidate.src);
  if (LONG_GOODS_STATE == null) return OpexLongGoodsLogRecheckFail(candidate, plan, "state");
  if (!(industry in LONG_GOODS_STATE.rows)) return OpexLongGoodsLogRecheckFail(candidate, plan, "row");
  if (!supplyOnly) {
    if (plan.doubleTrack != 1)
      return OpexLongGoodsLogRecheckFail(candidate, plan, "single");
    if (plan.planA == null || plan.planB == null) return OpexLongGoodsLogRecheckFail(candidate, plan, "platform");
  }
  local row = LONG_GOODS_STATE.rows[industry];
  if (!OpexLongGoodsSampleFresh(row.month, OpexLongGoodsCurrentMonth())) return OpexLongGoodsLogRecheckFail(candidate, plan, "fresh");
  if (!OpexLongGoodsSourceDurable(row)) return OpexLongGoodsLogRecheckFail(candidate, plan, "durable");
  if (OpexLongGoodsMeanValue(row.residual) < candidate.monthly) return OpexLongGoodsLogRecheckFail(candidate, plan, "residual");
  if (supplyOnly) return true;
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  if (!OpexLongGoodsPlatformTouches(plan.planA, industry, true, coverage)) return OpexLongGoodsLogRecheckFail(candidate, plan, "touch");
  if ("hostAirportStationId" in plan.planB) {
    if (!OpexLongGoodsJoinRouteClear(candidate, plan)) return OpexLongGoodsLogRecheckFail(candidate, plan, "join");
  } else if (OpexLongGoodsPlatformCargo(plan.planB.anchor, plan.planB.step, plan.planB.length,
      candidate.cargo, coverage, false) < 8) return OpexLongGoodsLogRecheckFail(candidate, plan, "accept");
  local sourceTile = ("stationId" in plan.planA) ? AIStation.GetLocation(plan.planA.stationId) : plan.planA.anchor;
  local distance = AIMap.DistanceManhattan(sourceTile, OpexLongGoodsTariffTile(plan.planB));
  if (distance >= LONG_GOODS_DISTANCE_MIN && distance <= LONG_GOODS_DISTANCE_MAX) return true;
  return OpexLongGoodsLogRecheckFail(candidate, plan, "distance");
}

function OpexLongGoodsCheckInputTarget(line)
{
  if (LONG_GOODS_STATE == null || line == null || !("originB" in line)) return false;
  local industry = AIIndustry.GetIndustryID(line.originB);
  if (!(industry in LONG_GOODS_STATE.rows)) return false;
  local row = LONG_GOODS_STATE.rows[industry];
  if (row.exportLine < 0 || row.exportMonth < OpexLongGoodsCurrentMonth() - 1) return false;
  if (!OpexLongGoodsSampleFresh(row.month, OpexLongGoodsCurrentMonth()) || !OpexLongGoodsSourceDurable(row)) return false;
  return OpexLongGoodsFindInputIndustry(line, OpexLongGoodsFindCargoId()) == industry;
}

function OpexLongGoodsObserveBacklog(line, month)
{
  if (line == null || !("mode" in line) || line.mode != "rail"
      || !("vehicles" in line) || line.vehicles.len() == 0 || !("lineId" in line)) return;
  if (OpexIsLongGoodsCandidate(line) && (!("scrapping" in line) || !line.scrapping)
      && AIVehicle.IsValidVehicle(line.vehicles[0])) {
    local industry = AIIndustry.GetIndustryID(line.originA);
    if (industry in LONG_GOODS_STATE.rows) {
      LONG_GOODS_STATE.rows[industry].exportLine = line.lineId;
      LONG_GOODS_STATE.rows[industry].exportMonth = month;
    }
  }
  if (!OpexIsLongGoodsCandidate(line) && !OpexLongGoodsCheckInputTarget(line)) return;
  local station = OpexLineStationId(line, "A");
  if (station < 0) return;
  local growth = LONG_GOODS_STATE.growth;
  if (!(line.lineId in growth)) {
    /* Plafond historique de lignes suivies, egalement valide au Load ;
     * aucune derivation documentee. */
    if (growth.len() >= 128) return;
    growth.rawset(line.lineId, { month = -1, waiting = [], nextMonth = -1 });
  }
  local row = growth[line.lineId];
  if (row.month == month) return;
  if (row.month != month - 1) row.waiting = [];
  row.month = month;
  row.waiting.append(AIStation.GetCargoWaiting(station, line.cargo));
  if (row.waiting.len() > 3) row.waiting.remove(0);
}

function OpexLongGoodsHasSustainedBacklog(line, waiting, required)
{
  if (LONG_GOODS_STATE == null || !(line.lineId in LONG_GOODS_STATE.growth)) return false;
  local row = LONG_GOODS_STATE.growth[line.lineId];
  return row.month == OpexLongGoodsCurrentMonth() && row.month >= row.nextMonth
      && row.waiting.len() == 3 && waiting >= required && OpexLongGoodsMinValue(row.waiting) >= required;
}

/* Capacite mensuelle et tarif issus de la physique du train et de l'API du jeu.
 * Le stock confirme l'exposition, il n'est jamais annualise. Les 30 jours
 * par mois sont une approximation ; le repli d'amortissement a 20 ans est
 * historique, sans age moteur lu dans ce repli. */
function OpexLongGoodsEvalGrowthMargin(line, vehicle, added, newLoco, newWagons, extraCost = 0)
{
  local industry = AIIndustry.GetIndustryID(line.originA);
  if (!AIIndustry.IsValidIndustry(industry)) return null;
  local production = AIIndustry.GetLastMonthProduction(industry, line.cargo);
  local station = OpexLineStationId(line, "A");
  if (station < 0 || production <= 0) return null;
  local rating = AIStation.GetCargoRating(station, line.cargo);
  if (rating <= 0) return null;
  local wagon = OpexLocoReplaceBuildSpec(AIVehicle.GetWagonEngineType(vehicle, 1), line.cargo, true);
  local oldLoco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  local oldWagons = AIVehicle.GetNumWagons(vehicle) - 1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local oldSpeed = OpexRailEffectiveSpeed(oldLoco, wagon, oldWagons, distance);
  local newSpeed = OpexRailEffectiveSpeed(newLoco, wagon, newWagons, distance);
  if (oldSpeed <= 0 || newSpeed < oldSpeed) return null;
  local oldDays = distance / (0.036 * oldSpeed);
  local newDays = distance / (0.036 * newSpeed);
  local dwell = OpexRailStationDwellDays(wagon);
  local oldCapacity = AIVehicle.GetCapacity(vehicle, line.cargo) * 30.0 / (2 * oldDays + dwell);
  local newCapacity = newWagons * wagon.capacity * 30.0 / (2 * newDays + dwell);
  local offered = production * rating / 100.0;
  /* Pour une sortie neuve, ne pas promettre les flux pris par les rivaux. */
  if (OpexIsLongGoodsCandidate(line)) {
    local factory = AIIndustry.GetIndustryID(line.originA);
    if (!(factory in LONG_GOODS_STATE.rows)) return null;
    local row = LONG_GOODS_STATE.rows[factory];
    if (!OpexLongGoodsSampleFresh(row.month, OpexLongGoodsCurrentMonth()) || !OpexLongGoodsSourceDurable(row)) return null;
    offered = OpexLongGoodsMeanValue(row.production) * rating / 100.0;
  }
  local before = line.vehicles.len() * oldCapacity;
  local after = added ? before + newCapacity : before - oldCapacity + newCapacity;
  if (before > offered) before = offered;
  if (after > offered) after = offered;
  local delta = after - before;
  if (delta <= 0) return null;
  local loadDays = newWagons * wagon.capacity * 30.0 / offered;
  local income = AICargo.GetCargoIncome(line.cargo, line.distance, OpexCeilDiv(newDays + loadDays / 2, 1));
  local cost = newLoco.price + newWagons * wagon.price + extraCost;
  local running = newLoco.runningCost - (added ? 0 : oldLoco.runningCost);
  local profit = 12 * delta * income - running - cost / (newLoco.ageYears > 0 ? newLoco.ageYears : 20);
  if (profit <= 0 || OpexAvailableCapital() < cost) return null;
  return { profit = profit, cost = cost, monthly = delta };
}

function OpexLongGoodsSelectGrowthLine(owner, year)
{
  if (!SAVE_FULL_STATE || LONG_GOODS_STATE == null || owner._lines == null || owner._v257Pending != null
      || owner._railExpansion != null || OpexRailGrowBusy(owner) || LONG_GOODS_STATE.pending != null) return false;
  local mark = OpexOpsMeasureBegin();
  local best = null;
  foreach (line in owner._lines) {
    if (OpexOpsMeasureEnd(mark) >= LONG_GOODS_SLICE_OPS) break;
    local exportGood = OpexIsLongGoodsCandidate(line);
    local input = !exportGood && OpexLongGoodsCheckInputTarget(line);
    /* 14 trains : plafond historique fixe, pas une capacite de cantons
     * ni vehicle.max_trains. */
    if ((!exportGood && !input) || line.vehicles.len() < 2 || line.vehicles.len() >= 14
        || !("v181Loop" in line) || !line.v181Loop || line.doubleTrack != 1
        || (("scrapping" in line) && line.scrapping) || OpexRailSecondaryWagons(line) > 0) continue;
    local vehicle = line.vehicles[0];
    if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetNumWagons(vehicle) < 2) continue;
    local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
    if (!AIEngine.IsWagon(wagonId) || !AIEngine.IsBuildable(wagonId)
        || AIEngine.GetCargoType(wagonId) != line.cargo
        || AIEngine.GetCapacity(AIVehicle.GetEngineType(vehicle)) > 0
        || AIVehicle.GetLength(vehicle) > OpexRailGrowMaxTrainLength(line) * 16) continue;
    local homogeneous = true;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetEngineType(v) != AIVehicle.GetEngineType(vehicle)
          || AIVehicle.GetNumWagons(v) != AIVehicle.GetNumWagons(vehicle)
          || AIVehicle.GetCapacity(v, line.cargo) != AIVehicle.GetCapacity(vehicle, line.cargo)) homogeneous = false;
      if (!AIVehicle.IsValidVehicle(v)) continue;
      for (local w = 1; w < AIVehicle.GetNumWagons(v); w++)
        if (AIVehicle.GetWagonEngineType(v, w) != wagonId) homogeneous = false;
    }
    if (!homogeneous) continue;
    local station = OpexLineStationId(line, "A");
    if (station < 0) continue;
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    if (!OpexLongGoodsHasSustainedBacklog(line, waiting, AIVehicle.GetCapacity(vehicle, line.cargo))) continue;
    local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
    local number = AIVehicle.GetNumWagons(vehicle) - 1;
    local margin = OpexLongGoodsEvalGrowthMargin(line, vehicle, true, loco, number);
    if (margin == null) {
      if (DECISION_LOG) OpexLongGoodsLog("REJECT", "line=" + line.lineId + " reason=export_margin");
      continue;
    }
    if (best == null || margin.profit / margin.cost > best.score) best = {
      line = line, vehicle = vehicle, score = margin.profit / margin.cost, margin = margin };
  }
  if (DECISION_LOG) OpexLongGoodsLog("OPS", "phase=growth ops=" + OpexOpsMeasureEnd(mark) + " budget=" + LONG_GOODS_SLICE_OPS);
  if (best == null) return OpexRailGrowSelectLine(owner, year, true);
  local growDepot = OpexLongGoodsLoopDepot(best.line);
  if (DECISION_LOG)
    OpexLongGoodsLog("LOOP_DEPOT", "line=" + best.line.lineId + " phase=growth depot=" + growDepot
        + " track=" + (growDepot == best.line.depot ? "track1" : (growDepot < 0 ? "none" : "track2"))
        + " reason=" + (growDepot < 0 ? "no_track2_depot" : "first_order_A_with_flow"));
  if (!OpexRailVehicleSlotAvailable() || !AIRail.IsRailDepotTile(growDepot)) return false;
  LONG_GOODS_STATE.pending = { lineId = best.line.lineId, vehicle = best.vehicle,
    newVehicle = -1, depot = growDepot, phase = "prepare", before = null };
  LONG_GOODS_STATE.growth[best.line.lineId].nextMonth = OpexLongGoodsCurrentMonth() + 3;
  if (DECISION_LOG) OpexLongGoodsLog("GROW_PICK", "line=" + best.line.lineId + " monthly=" + best.margin.monthly
      + " profit=" + best.margin.profit + " cost=" + best.margin.cost);
  return true;
}

/* Transaction de renfort GOOD : identite avant lancement, adoption idempotente
 * et nettoyage des vehicules crees au depot si Save interrompt la construction. */
function OpexLongGoodsContinueGrowth(owner)
{
  if (LONG_GOODS_STATE.pending == null) return;
  local mark = OpexOpsMeasureBegin();
  OpexLongGoodsStepGrowth(owner);
  if (DECISION_LOG) OpexLongGoodsLog("OPS", "phase=growth_execute ops=" + OpexOpsMeasureEnd(mark));
}

function OpexLongGoodsStepGrowth(owner)
{
  local pending = LONG_GOODS_STATE.pending;
  if (pending == null) return;
  local line = owner._findLineById(pending.lineId);
  if (pending.phase == "rollback") {
    if (AIVehicle.IsValidVehicle(pending.newVehicle)) OpexLocoReplaceDiscardTrain(owner, pending.newVehicle);
    if (pending.before != null) {
      local vehicles = AIVehicleList();
      for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next())
        if (AIVehicle.IsStoppedInDepot(v) && AIVehicle.GetLocation(v) == pending.depot
            && !OpexWaterContains(pending.before, v)
            && OpexFindLineForVehicle(owner._lines, v) == null) OpexLocoReplaceDiscardTrain(owner, v);
    }
    LONG_GOODS_STATE.pending = null;
    return;
  }
  if (line == null || !AIVehicle.IsValidVehicle(pending.vehicle)
      || (("scrapping" in line) && line.scrapping)) { pending.phase = "rollback"; return; }
  if (pending.phase == "prepare") {
    if (!OpexRailVehicleSlotAvailable() || !AIRail.IsRailDepotTile(pending.depot)) { LONG_GOODS_STATE.pending = null; return; }
    /* rail_lost_guard bit 1 : pas de rame sur une ligne dont un train est perdu. */
    if (OpexRailLineLostBlocked(line, "v233l_grow")) { LONG_GOODS_STATE.pending = null; return; }
    local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(pending.vehicle), line.cargo, false);
    local wagons = AIVehicle.GetNumWagons(pending.vehicle) - 1;
    local margin = OpexLongGoodsEvalGrowthMargin(line, pending.vehicle, true, loco, wagons);
    if (margin == null || !AIEngine.IsBuildable(loco.id)) { LONG_GOODS_STATE.pending = null; return; }
    local vehicles = AIVehicleList();
    /* 2048 : garde-fou historique de parcours de flotte ; aucune borne
     * par le reglage courant du jeu. */
    if (vehicles.Count() > 2048) { LONG_GOODS_STATE.pending = null; return; }
    pending.before = [];
    for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next())
      if (AIVehicle.GetLocation(v) == pending.depot) pending.before.append(v);
    pending.phase = "building";
    pending.newVehicle = AIVehicle.CloneVehicle(pending.depot, pending.vehicle, true);
    if (!AIVehicle.IsValidVehicle(pending.newVehicle)) { pending.phase = "rollback"; return; }
    pending.phase = "starting";
  }
  if (pending.phase == "starting") {
    if (!AIVehicle.IsValidVehicle(pending.newVehicle)) { pending.phase = "rollback"; return; }
    if (AIVehicle.IsStoppedInDepot(pending.newVehicle) && !AIVehicle.StartStopVehicle(pending.newVehicle)) {
      pending.phase = "rollback"; return;
    }
    if (!OpexWaterContains(line.vehicles, pending.newVehicle)) line.vehicles.append(pending.newVehicle);
    line.trains = line.vehicles.len();
    line.vehCount <- line.trains;
    OpexSaveProjectionInvalidate(owner, line);
    if (DECISION_LOG) OpexLongGoodsLog(OpexIsLongGoodsCandidate(line) ? "GOOD_GROW" : "INPUT_GROW",
        "line=" + line.lineId + " trains=" + line.trains + " vehicle=" + pending.newVehicle);
    LONG_GOODS_STATE.pending = null;
  }
}

/* Un ancien save n'a pas de sites. Une entree invalide est abandonnee sans
 * perdre les observations/transactions ; aucun objet API ni plan natif sauve. */
function OpexLongGoodsLoadSiteCache(data)
{
  local restored = {};
  if (typeof data != "table" || data.len() > LONG_GOODS_SITE_CACHE_MAX) return restored;
  foreach (key, scan in data) {
    if (typeof key != "string" || typeof scan != "table") continue;
    if (("funnel" in scan) && scan.funnel) {
      if (!OpexLongGoodsFunnelValidateSavedEntry(scan)) continue;
      scan.worked = -1;
      restored[key] <- scan;
      continue;
    }
    local valid = true;
    foreach (field in ["ring", "pos", "geometry", "date", "used", "total", "slices", "worked",
        "center", "length", "cargo", "coverage", "station", "railType", "src", "dst", "dstTown"])
      if (!(field in scan) || typeof scan[field] != "integer") valid = false;
    foreach (field in ["done", "limited", "producing"])
      if (!(field in scan) || typeof scan[field] != "bool") valid = false;
    if (!valid) continue;
    if (scan.ring < 0 || scan.ring > 256 || scan.pos < 0
        || scan.pos >= (scan.ring == 0 ? 1 : 8 * scan.ring)
        || scan.geometry < 0 || scan.geometry > 7 || scan.length < 1 || scan.length > 64
        || scan.total < 0 || scan.slices < 0 || scan.coverage < 0 || scan.coverage > 64
        || scan.center < 0 || scan.src < 0 || scan.dst < 0 || scan.cargo < 0
        || scan.station < -1 || scan.railType < 0 || (scan.limited && !scan.done)) continue;
    if (!("stats" in scan) || typeof scan.stats != "table"
        || !("hints" in scan) || typeof scan.hints != "array" || scan.hints.len() > 4) continue;
    foreach (field, value in OpexLongGoodsInitSiteStats())
      if (!(field in scan.stats) || typeof scan.stats[field] != "integer" || scan.stats[field] < 0) valid = false;
    foreach (hint in scan.hints) {
      if (typeof hint != "table") { valid = false; break; }
      foreach (field in ["anchor", "axis", "sign", "side"])
        if (!(field in hint) || typeof hint[field] != "integer") valid = false;
      if (!valid) break;
      if (hint.anchor < 0 || hint.axis < 0 || hint.axis > 1
          || abs(hint.sign) != 1 || abs(hint.side) != 1) valid = false;
    }
    if (!valid) continue;
    scan.worked = -1; // horloge VM nouvelle ; curseurs et cumul conserves.
    restored[key] <- scan;
  }
  return restored;
}

function OpexLongGoodsLoadState(data)
{
  LONG_GOODS_SITE_CACHE.clear();
  LONG_GOODS_JOIN_CURSOR.clear();
  LONG_GOODS_FOREIGN_MEMO.clear();
  local state = OpexLongGoodsInitState();
  if (data == null || typeof data != "table") return state;
  /* 128 conserve ici le contrat du plafond de suivi d'ObserveBacklog. */
  if (!("month" in data) || typeof data.month != "integer"
      || !("cursor" in data) || typeof data.cursor != "integer" || data.cursor < 0
      || !("rows" in data) || typeof data.rows != "table" || data.rows.len() > LONG_GOODS_MAX_FACTORIES
      || !("growth" in data) || typeof data.growth != "table" || data.growth.len() > 128
      || !("pending" in data)) return state;
  foreach (id, row in data.rows) {
    if (typeof id != "integer" || typeof row != "table") return state;
    foreach (key in ["month", "tile", "inputLine", "station", "townCursor", "exportLine", "exportMonth"])
      if (!(key in row) || typeof row[key] != "integer") return state;
    foreach (key in ["production", "residual"]) {
      if (!(key in row) || typeof row[key] != "array" || row[key].len() > LONG_GOODS_OBS_WINDOW) return state;
      foreach (value in row[key]) if (typeof value != "integer" || value < 0) return state;
    }
    if (row.production.len() != row.residual.len() || row.townCursor < 0) return state;
    if ("months" in row) {
      if (typeof row.months != "array" || row.months.len() != row.production.len()) return state;
      local previous = -1;
      foreach (month in row.months) {
        if (typeof month != "integer" || month < 0 || month <= previous || month > row.month
            || month < row.month - LONG_GOODS_OBS_WINDOW) return state;
        previous = month;
      }
      if (row.months.len() > 0 && previous != row.month) return state;
    } else if (row.production.len() > 0 && row.month < row.production.len() - 1) return state;
  }
  foreach (id, row in data.growth) {
    if (typeof id != "integer" || typeof row != "table") return state;
    foreach (key in ["month", "nextMonth"])
      if (!(key in row) || typeof row[key] != "integer") return state;
    if (!("waiting" in row) || typeof row.waiting != "array" || row.waiting.len() > 3) return state;
    foreach (value in row.waiting) if (typeof value != "integer" || value < 0) return state;
  }
  if (("pending" in data) && data.pending != null) {
    local pending = data.pending;
    if (typeof pending != "table") return state;
    foreach (key in ["lineId", "vehicle", "newVehicle", "depot"])
      if (!(key in pending) || typeof pending[key] != "integer") return state;
    if (!("phase" in pending) || typeof pending.phase != "string"
        || !("before" in pending) || (pending.before != null && typeof pending.before != "array")) return state;
    if (pending.before != null) foreach (v in pending.before) if (typeof v != "integer") return state;
    if (pending.phase != "prepare" && pending.phase != "building"
        && pending.phase != "starting" && pending.phase != "rollback") return state;
    if (pending.phase != "prepare" && pending.before == null) return state;
  }
  /* Ancien schema : ses tableaux etaient strictement consecutifs et dates
   * par row.month. Restituer ces dates connues, sans inventer de production.
   * Migrer seulement apres validation de TOUT l'etat, sans API monde. */
  foreach (id, row in data.rows) {
    if ("months" in row) continue;
    row.months <- [];
    for (local i = 0; i < row.production.len(); i++)
      row.months.append(row.month - row.production.len() + 1 + i);
  }
  LONG_GOODS_SITE_CACHE = ("sites" in data) ? OpexLongGoodsLoadSiteCache(data.sites) : {};
  data.sites <- LONG_GOODS_SITE_CACHE;
  return data;
}

function OpexLongGoodsReconcileGrowth(owner)
{
  if (LONG_GOODS_STATE == null || LONG_GOODS_STATE.pending == null) return;
  local pending = LONG_GOODS_STATE.pending;
  if (pending.phase == "building") {
    /* CloneVehicle peut avoir abouti avant le retour de son numero.
     * OpexIdentityRepair a deja rattache le train par ses deux gares.
     * Ne reprendre que le clone unique, jamais un voisin du depot. */
    local line = owner._findLineById(pending.lineId);
    local model = pending.vehicle;
    local found = -1;
    if (line != null && ("vehicles" in line) && line.vehicles != null && ("cargo" in line)
        && ("trains" in line) && line.trains >= 0 && line.trains < line.vehicles.len()
        && !("scrapping" in line && line.scrapping)
        && AIVehicle.IsValidVehicle(model) && OpexWaterContains(line.vehicles, model)
        && OpexIdentityMatches(line, model)) {
      // La reparation ajoute ses rames apres celles deja comptees avant Save.
      local added = line.vehicles.slice(line.trains);
      local count = AIVehicle.GetNumWagons(model);
      foreach (v, unused in AIVehicleList_SharedOrders(model)) {
        if (v == model || (pending.newVehicle >= 0 && pending.newVehicle != v)
            || !AIVehicle.IsStoppedInDepot(v) || AIVehicle.GetLocation(v) != pending.depot
            || OpexWaterContains(pending.before, v) || !OpexWaterContains(added, v)
            || AIVehicle.GetNumWagons(v) != count
            || AIVehicle.GetCapacity(v, line.cargo) != AIVehicle.GetCapacity(model, line.cargo)) continue;
        local i = 0;
        while (i < count && AIVehicle.GetWagonEngineType(v, i) == AIVehicle.GetWagonEngineType(model, i)) i++;
        if (i != count) continue;
        if (found >= 0) return; // Plusieurs candidats : garder la transaction en attente.
        found = v;
      }
    }
    pending.newVehicle = found;
    pending.phase = found >= 0 ? "starting" : "rollback";
  }
  /* starting est repris par identite : un train deja parti n'est pas recree. */
}

/* Fenetre plus large que les 6 tuiles historiques. Un couple (3, 10)
 * n'est pas couvert par deux boucles qui partent a 7 : les deux indices
 * vont de 1 a `limit`. Rien n'est pose : chaque essai a son AITestMode. */
function OpexLongGoodsScanSwitchWindow(tilesFrom, tilesTo, atEnd, outbound, limit, usedFrom, usedTo)
{
  if (tilesFrom == null || tilesTo == null) return null;
  local lastFrom = tilesFrom.len() - 1;
  local lastTo = tilesTo.len() - 1;
  for (local dFrom = 1; dFrom <= limit; dFrom++) {
    local iFrom = atEnd ? lastFrom - dFrom : dFrom;
    if (atEnd) {
      if (iFrom <= 1 || iFrom >= lastFrom) continue;
    } else if (iFrom <= 0 || iFrom >= lastFrom - 2) continue;
    if (iFrom == usedFrom) continue;
    for (local dTo = 1; dTo <= limit; dTo++) {
      local iTo = atEnd ? lastTo - dTo : dTo;
      if (atEnd) {
        if (iTo <= 1 || iTo >= lastTo) continue;
      } else if (iTo <= 0 || iTo >= lastTo - 2) continue;
      if (iTo == usedTo) continue;
      local aPrev = tilesFrom[iFrom];
      local a = tilesFrom[iFrom];
      local b = tilesTo[iTo];
      local bNext = tilesTo[iTo];
      if (!atEnd && outbound) {
        aPrev = tilesFrom[iFrom - 1];
        bNext = tilesTo[iTo + 1];
      } else if (!atEnd) {
        aPrev = tilesFrom[iFrom + 1];
        bNext = tilesTo[iTo - 1];
      } else if (outbound) {
        aPrev = tilesFrom[iFrom + 1];
        bNext = tilesTo[iTo - 1];
      } else {
        aPrev = tilesFrom[iFrom - 1];
        bNext = tilesTo[iTo + 1];
      }
      local ok = false;
      {
        local testMode = AITestMode();
        ok = OpexRailTryBuildLoopSwitch(aPrev, a, b, bNext, null, true);
      }
      if (ok) return { fromIdx = iFrom, toIdx = iTo };
    }
  }
  return null;
}

/* Index de signal sur le trace reel. Le raccord brut peut etre hors trace :
 * le signal reste sur la voie, juste avant le bout concerne. Fenetre de 12
 * historique, sans derivation geometrique citee. */
function OpexLongGoodsNearestTraceEndIndex(tiles, atEnd, tile)
{
  if (tiles == null || tiles.len() < 4) return -1;
  local n = tiles.len();
  local start = atEnd ? n - 12 : 1;
  if (start < 1) start = 1;
  local stop = atEnd ? n - 2 : 12;
  if (stop > n - 2) stop = n - 2;
  if (stop < start) stop = start;
  local best = start;
  local bestDist = 100000;
  if (tile != null && AIMap.IsValidTile(tile)) {
    for (local i = start; i <= stop; i++) {
      local dist = AIMap.DistanceManhattan(tiles[i], tile);
      if (dist < bestDist) { bestDist = dist; best = i; }
    }
  }
  if (best <= 1) best = 2;
  if (best >= n - 1) best = n - 2;
  return best;
}

/* Distance du lead au bout du trace. Le but atteint par la voie 2 est le
 * lead le plus proche, pas forcement la sortie choisie par la voie 1.
 * Meme fenetre historique de 12 que ClampIndex. */
function OpexLongGoodsTraceEndDistance(tiles, atEnd, lead)
{
  if (tiles == null || lead == null || !AIMap.IsValidTile(lead)) return 100000;
  local n = tiles.len();
  local start = atEnd ? n - 12 : 0;
  if (start < 0) start = 0;
  local stop = atEnd ? n - 1 : 11;
  if (stop >= n) stop = n - 1;
  local best = 100000;
  for (local i = start; i <= stop; i++) {
    local dist = AIMap.DistanceManhattan(tiles[i], lead);
    if (dist < best) best = dist;
  }
  return best;
}

/* Raccord quai/voie : le cote voie doit etre sur le trace reel et garder
 * son voisin exterieur (qui peut tourner). L'autre cote rejoint directement
 * le quai, y compris son bout inutilise, sans inventer un rail de liaison. */
function OpexLongGoodsCheckRawSwitch(exitFrom, leadFrom, exitTo, leadTo, outbound, tilesFrom, tilesTo, atEnd)
{
  if (exitFrom == null || leadFrom == null || exitTo == null || leadTo == null) return null;
  local route = outbound ? tilesTo : tilesFrom;
  local lead = outbound ? leadTo : leadFrom;
  local routeIdx = atEnd ? route.len() - 2 : 1;
  if (routeIdx <= 0 || routeIdx >= route.len() - 1 || route[routeIdx] != lead) return null;
  local outside = route[routeIdx + (atEnd ? -1 : 1)];
  local aPrev = exitFrom;
  local a = leadFrom;
  local b = leadTo;
  local bNext = outside;
  if (!outbound) {
    aPrev = outside;
    bNext = exitTo;
  }
  if (aPrev == null || a == null || b == null || bNext == null) return null;
  local ok = false;
  {
    local testMode = AITestMode();
    ok = OpexRailTryBuildLoopSwitch(aPrev, a, b, bNext, null, true);
  }
  if (!ok) return null;
  return { raw = 1, aPrev = aPrev, a = a, b = b, bNext = bNext, fromIdx = 2, toIdx = 2 };
}

/* Les deux bouts d'un quai traversant. Le plus proche du trace de la voie 2
 * est essaye d'abord : l'autre bout reserve depuis 27d4df81 peut etre le
 * seul ou les voies se rejoignent. */
function OpexLongGoodsRecoverEndSwitch(line, tiles1, tiles2, atEnd)
{
  local plan1 = atEnd ? (("platformB" in line) ? line.platformB : null)
      : (("platformA" in line) ? line.platformA : null);
  local plan2 = atEnd ? (("platformB2" in line) ? line.platformB2 : null)
      : (("platformA2" in line) ? line.platformA2 : null);
  if (plan1 == null || plan2 == null) return null;
  if (!("lead" in plan1) || !("lead" in plan2)) return null;
  /* Les plans retenus peuvent sortir par des bouts opposes. Aligner la
   * premiere tete sur la seconde AVANT de construire les deux couples. */
  if (plan1.lead - plan1.station_exit != plan2.lead - plan2.station_exit) {
    plan1 = OpexLongGoodsSamePlatformOther(plan1);
    if (plan1 == null || plan1.lead - plan1.station_exit != plan2.lead - plan2.station_exit) return null;
  }
  local selected = { exit1 = plan1.station_exit, lead1 = plan1.lead,
    exit2 = plan2.station_exit, lead2 = plan2.lead };
  local specs = [];
  local other1 = OpexLongGoodsSamePlatformOther(plan1);
  local other2 = OpexLongGoodsSamePlatformOther(plan2);
  local other = null;
  if (other1 != null && other2 != null) {
    other = { exit1 = other1.station_exit, lead1 = other1.lead,
      exit2 = other2.station_exit, lead2 = other2.lead };
  }
  local rankSel = OpexLongGoodsTraceEndDistance(tiles2, atEnd, selected.lead2);
  local rankOther = other != null ? OpexLongGoodsTraceEndDistance(tiles2, atEnd, other.lead2) : 100000;
  if (other == null || rankSel <= rankOther) {
    specs.append(selected);
    if (other != null) specs.append(other);
  } else {
    specs.append(other);
    specs.append(selected);
  }
  local tilesFrom = atEnd ? tiles1 : tiles2;
  local tilesTo = atEnd ? tiles2 : tiles1;
  local bestOut = null;
  local bestIn = null;
  foreach (spec in specs) {
    local exitFrom = atEnd ? spec.exit1 : spec.exit2;
    local leadFrom = atEnd ? spec.lead1 : spec.lead2;
    local exitTo = atEnd ? spec.exit2 : spec.exit1;
    local leadTo = atEnd ? spec.lead2 : spec.lead1;
    if (bestOut == null) {
      local sw = OpexLongGoodsCheckRawSwitch(exitFrom, leadFrom, exitTo, leadTo, true, tilesFrom, tilesTo, atEnd);
      if (sw != null) {
        sw.fromIdx = OpexLongGoodsNearestTraceEndIndex(tilesFrom, atEnd, leadFrom);
        sw.toIdx = OpexLongGoodsNearestTraceEndIndex(tilesTo, atEnd, leadTo);
        if (sw.fromIdx < 2) sw.fromIdx = 2;
        if (sw.toIdx < 2) sw.toIdx = 2;
        bestOut = sw;
        if (DECISION_LOG) OpexLongGoodsLog("SWITCH", "end=" + (atEnd ? "B" : "A")
            + " dir=out raw=1 lead1=" + leadFrom + " lead2=" + leadTo
            + " fromIdx=" + sw.fromIdx + " toIdx=" + sw.toIdx);
      }
    }
    if (bestIn == null) {
      local swIn = OpexLongGoodsCheckRawSwitch(exitFrom, leadFrom, exitTo, leadTo, false, tilesFrom, tilesTo, atEnd);
      if (swIn != null) {
        local fromIdx = OpexLongGoodsNearestTraceEndIndex(tilesFrom, atEnd, leadFrom);
        local toIdx = OpexLongGoodsNearestTraceEndIndex(tilesTo, atEnd, leadTo);
        if (fromIdx < 2) fromIdx = 2;
        if (toIdx < 2) toIdx = 2;
        if (bestOut != null && fromIdx == bestOut.fromIdx) fromIdx = fromIdx > 2 ? fromIdx - 1 : fromIdx + 1;
        if (bestOut != null && toIdx == bestOut.toIdx) toIdx = toIdx > 2 ? toIdx - 1 : toIdx + 1;
        swIn.fromIdx = fromIdx;
        swIn.toIdx = toIdx;
        bestIn = swIn;
        if (DECISION_LOG) OpexLongGoodsLog("SWITCH", "end=" + (atEnd ? "B" : "A")
            + " dir=in raw=1 lead1=" + leadFrom + " lead2=" + leadTo
            + " fromIdx=" + swIn.fromIdx + " toIdx=" + swIn.toIdx);
      }
    }
  }
  if (bestOut == null && bestIn == null) return null;
  return { outbound = bestOut, inbound = bestIn };
}

/* Apres la fenetre de 6. D'abord 24 tuiles sur les traces, puis le lead
 * parallele du bout effectivement atteint, y compris l'autre extremite.
 * 24 est une extension historique, sans calibration citee. */
function OpexLongGoodsRecoverSwitches(line, tiles1, tiles2, outA, inA, outB, inB)
{
  if (outA == null) outA = OpexLongGoodsScanSwitchWindow(tiles2, tiles1, false, true, 24, -1, -1);
  if (outA != null && inA == null) {
    local skipFrom = ("fromIdx" in outA) ? outA.fromIdx : -1;
    local skipTo = ("toIdx" in outA) ? outA.toIdx : -1;
    inA = OpexLongGoodsScanSwitchWindow(tiles2, tiles1, false, false, 24, skipFrom, skipTo);
  }
  if (outB == null) outB = OpexLongGoodsScanSwitchWindow(tiles1, tiles2, true, true, 24, -1, -1);
  if (outB != null && inB == null) {
    local skipFrom = ("fromIdx" in outB) ? outB.fromIdx : -1;
    local skipTo = ("toIdx" in outB) ? outB.toIdx : -1;
    inB = OpexLongGoodsScanSwitchWindow(tiles1, tiles2, true, false, 24, skipFrom, skipTo);
  }
  if (outA == null || inA == null) {
    local endA = OpexLongGoodsRecoverEndSwitch(line, tiles1, tiles2, false);
    if (endA != null) {
      if (outA == null) outA = endA.outbound;
      if (inA == null) inA = endA.inbound;
    }
  }
  if (outB == null || inB == null) {
    local endB = OpexLongGoodsRecoverEndSwitch(line, tiles1, tiles2, true);
    if (endB != null) {
      if (outB == null) outB = endB.outbound;
      if (inB == null) inB = endB.inbound;
    }
  }
  return { outA = outA, inA = inA, outB = outB, inB = inB };
}

/* Pose reelle. Un raccord brut n'est pas indexe sur le trace : ses quatre
 * tuiles ont ete choisies sur les leads. Sinon, memes arguments que pour la boucle. */
function OpexLongGoodsBuildSwitchLink(sw, tilesFrom, tilesTo, atEnd, outbound, placed)
{
  if (sw == null || !("fromIdx" in sw) || !("toIdx" in sw)) return false;
  if (("raw" in sw) && sw.raw == 1)
    return OpexRailTryBuildLoopSwitch(sw.aPrev, sw.a, sw.b, sw.bNext, placed, false);
  local iFrom = sw.fromIdx;
  local iTo = sw.toIdx;
  if (tilesFrom == null || tilesTo == null) return false;
  if (iFrom <= 0 || iTo <= 0 || iFrom >= tilesFrom.len() - 1 || iTo >= tilesTo.len() - 1) return false;
  if (!atEnd && outbound)
    return OpexRailTryBuildLoopSwitch(tilesFrom[iFrom - 1], tilesFrom[iFrom], tilesTo[iTo], tilesTo[iTo + 1], placed, false);
  if (!atEnd)
    return OpexRailTryBuildLoopSwitch(tilesFrom[iFrom + 1], tilesFrom[iFrom], tilesTo[iTo], tilesTo[iTo - 1], placed, false);
  if (outbound)
    return OpexRailTryBuildLoopSwitch(tilesFrom[iFrom + 1], tilesFrom[iFrom], tilesTo[iTo], tilesTo[iTo - 1], placed, false);
  return OpexRailTryBuildLoopSwitch(tilesFrom[iFrom - 1], tilesFrom[iFrom], tilesTo[iTo], tilesTo[iTo + 1], placed, false);
}
