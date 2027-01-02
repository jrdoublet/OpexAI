// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* air_mail_lean (defaut 1 depuis le 22/12) : la revue mensuelle des avions postaux avec les memes achats et les memes ventes,
 * sans les calculs qui ne changent rien.
 *
 * La revue d'origine (OpexAirMailReview) chiffre pour chaque ligne la croissance voyageurs, puis le
 * surplus postal des deux gares : tuiles couvertes, partage avec toutes les gares de la carte. En
 * 512 x 512 elle prend 2 a 4 millions d'opcodes par mois, un quart a un tiers du temps de l'IA, pour
 * deux a douze achats par an : presque toutes les lignes sont refusees faute de surplus (22/12/2026).
 *
 * Ce refus est cherche ici du moins cher au plus cher, en trois etages dont chacun majore le suivant :
 *   0. toute la production postale de la ville ;
 *   1. celle des seules tuiles couvertes par la gare ;
 *   2. la meme, partagee avec les gares voisines : le compte d'origine, inchange.
 * Une gare de note r recoit au plus (r + 1) / 256 de ce qui est produit. C'est exact sans voisine ;
 * avec des voisines de notes r1, r2... de somme S et de maximum m <= S,
 *   (max(r, m) + 1) x r / (r + S) <= r + 1.
 * Le surplus par passage croit avec les arrivees et avec la duree de la rotation : les etages 0 et 1
 * ne peuvent ecarter aucun avion que le compte d'origine garderait.
 *
 * La croissance voyageurs ne sert qu'a reserver un creneau et de la caisse : elle est chiffree pour
 * les lignes qui restent, puis pour toutes si un avion postal est payable sans cette reserve. A la
 * limite d'avions du jeu aucun achat n'est possible : seules restent la purge et la vente a perte.
 * Les postaux disparus sont purges avant ces chiffrages, et non ligne apres ligne. */

/* Tuiles que OpexAirTownUnionMonthly partage entre les gares dans OpexAirMailLeanUnion. */
AIR_MAIL_LEAN_TILES <- null;
const MAIL_SHARED_STAGE = 2;
const MAIL_STAGE_COUNT = 3;
// Marge en sacs selon l'erreur maximale d'arrondi a la capacite de la soute.
const MAIL_ROUNDING_BAGS = 1;

function OpexAirMailLeanKeepTiles(town, cargo, tiles, station)
{
  AIR_MAIL_LEAN_TILES = tiles;
  return null;
}

/* Production couverte par une gare. Le partage entre gares attend l'etage 2. */
function OpexAirMailLeanUnion(town, tile, station, mail)
{
  local share = OpexAirStationCompeteBuckets;
  local union = null;
  AIR_MAIL_LEAN_TILES = null;
  OpexAirStationCompeteBuckets = OpexAirMailLeanKeepTiles;
  try {
    union = OpexAirTownUnionMonthly({ id = town }, tile, AIAirport.GetAirportType(tile), mail, [], station);
  } catch (error) {
    OpexAirStationCompeteBuckets = share;
    throw error;
  }
  OpexAirStationCompeteBuckets = share;
  return { monthly = union.monthly, tiles = AIR_MAIL_LEAN_TILES };
}

/* Etat d'une revue : comptes partages entre les lignes, puis hangar et courrier en attente de la ligne lue. */
function OpexAirMailLeanVisit(catalog, mail)
{
  return { catalog = catalog, mail = mail, cache = {}, routes = null, kDec = -1, adds = [], places = {},
      balances = [{}, {}, {}], spans = {}, hangar = -1, waitingA = 0, waitingB = 0 };
}

/* Surplus postal mensuel d'une gare a l'etage demande. Le solde est pose la ou OpexAirMailResidual
 * lit le sien : la formule du flux et du stock reste ecrite une seule fois. */
function OpexAirMailLeanSurplus(owner, line, end, stage, visit)
{
  local tile = end == "A" ? line.stationA : line.stationB;
  local station = AIStation.GetStationID(tile);
  local balances = visit.balances[stage];
  local key = "res|" + station;
  if (!(key in balances)) {
    if (!(station in visit.places)) {
      local origin = end == "A" ? (("originA" in line) ? line.originA : tile) : (("originB" in line) ? line.originB : tile);
      visit.places.rawset(station, { town = AITile.GetClosestTown(AIMap.IsValidTile(origin) ? origin : tile),
          rating = OpexAirRatingPctToByteMid(AIStation.GetCargoRating(station, visit.mail)),
          outflow = OpexAirMailStationOutflow(owner._lines, station, visit.mail, visit.cache), union = null });
    }
    local place = visit.places[station];
    local monthly = 0;
    local share = null;
    if (stage == 0) monthly = AITown.GetLastMonthProduction(place.town, visit.mail);
    else {
      if (place.union == null) place.union = OpexAirMailLeanUnion(place.town, tile, station, visit.mail);
      monthly = place.union.monthly;
      if (stage == MAIL_SHARED_STAGE) share = OpexAirStationCompeteBuckets({ id = place.town }, visit.mail, place.union.tiles, station);
    }
    balances.rawset(key, OpexAirStationAllocMonthly(monthly.tofloat(), place.rating, share) - place.outflow);
  }
  return OpexAirMailResidual(owner, line, end, visit.mail, end == "A" ? visit.waitingA : visit.waitingB, balances);
}

/* Vrai si ce surplus ne remplit pas la soute a chaque passage. Un sac de marge : les bornes sont des
 * flottants de 32 bits, le compte d'origine un nombre entier de sacs. */
function OpexAirMailLeanShort(surplus, trip, hold)
{
  return surplus * trip / OpexEstimDaysPerMonth() + MAIL_ROUNDING_BAGS < hold;
}

/* La plus petite soute et l'appareil le plus lent (la plus longue rotation) parmi ceux
 * qu'OpexAirMailEngines peut rendre pour ce type d'aeroport ; engine = -1 s'il n'y en a aucun. */
function OpexAirMailLeanSpan(line, visit)
{
  local type = AIAirport.GetAirportType(line.stationA);
  if (type != AIAirport.AT_SMALL && type != AIAirport.AT_COMMUTER) {
    local other = AIAirport.GetAirportType(line.stationB);
    if (other == AIAirport.AT_SMALL || other == AIAirport.AT_COMMUTER) type = other;
  }
  if (type in visit.spans) return visit.spans[type];
  local span = { engine = -1, speed = 0, hold = 0 };
  visit.spans.rawset(type, span);
  local catalog = visit.catalog;
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null
      || !(type in catalog.airPlaneChoicesByAirport)) return span;
  local choices = catalog.airPlaneChoicesByAirport[type];
  if (choices == null) return span;
  foreach (plane in choices) {
    if (!AIEngine.IsValidEngine(plane.id) || !AIEngine.IsBuildable(plane.id)
        || !AIEngine.CanRefitCargo(plane.id, visit.mail)) continue;
    local speed = AIEngine.GetMaxSpeed(plane.id);
    local hold = AIVehicle.GetBuildWithRefitCapacity(visit.hangar, plane.id, visit.mail);
    if (speed <= 0 || hold <= 0) continue;
    if (span.engine < 0 || hold < span.hold) span.hold = hold;
    if (span.engine < 0 || speed < span.speed) {
      span.engine = plane.id;
      span.speed = speed;
    }
  }
  return span;
}

/* Les ajouts possibles sur une ligne dont l'etage 0 n'exclut pas le surplus : la fin de la boucle
 * d'origine, sur les seuls appareils que chaque etage laisse passer. */
function OpexAirMailLeanLine(owner, line, visit)
{
  local mail = visit.mail;
  local cache = visit.cache;
  if (visit.routes == null) visit.routes = OpexAirBuildRoutesIndex(owner._lines);
  local want = OpexAirMailDirectPaxWant(line, visit.catalog, visit.routes);
  local cap = OpexAirCadenceCap(line, visit.catalog, owner._lines, visit.routes);
  local used = want.have + line.mailPlanes.len();
  if (used >= cap) return;
  if (used + want.count >= cap) {
    /* Reserver le creneau au renfort voyageurs si le stock ou la cible de flotte le justifient. */
    OpexAirMailLog("skip", line, -1, visit.waitingA, visit.waitingB, -1, 0, "pax_slot",
        " pax_want=" + want.count + " slots=" + (cap - used));
    return;
  }
  local replace = line.airMailReplace > 0;
  local engines = [];
  foreach (engine in OpexAirMailEngines(line, visit.catalog, mail, visit.hangar)) {
    engine.trip <- OpexAirMailRoundTrip(line, engine.id, cache);
    if (engine.trip > 0.0) engines.append(engine);
  }
  for (local stage = 0; stage < MAIL_STAGE_COUNT && !replace; stage++) {
    foreach (end in ["A", "B"]) {
      if (engines.len() == 0) return;
      local surplus = OpexAirMailLeanSurplus(owner, line, end, stage, visit);
      local kept = [];
      foreach (engine in engines) if (!OpexAirMailLeanShort(surplus, engine.trip, engine.cap)) kept.append(engine);
      engines = kept;
    }
  }
  if (engines.len() == 0) return;
  local residualA = OpexAirMailLeanSurplus(owner, line, "A", MAIL_SHARED_STAGE, visit);
  local residualB = OpexAirMailLeanSurplus(owner, line, "B", MAIL_SHARED_STAGE, visit);
  if (visit.kDec < 0) visit.kDec = OpexComputeDiscountFactor().K_dec;
  local monthDays = OpexEstimDaysPerMonth();
  foreach (engine in engines) {
    /* Une soute pleine a chaque passage aux deux bouts, sur le seul surplus. */
    local perTripA = (residualA * engine.trip / monthDays).tointeger();
    local perTripB = (residualB * engine.trip / monthDays).tointeger();
    if (!replace && (perTripA < engine.cap || perTripB < engine.cap)) continue;
    local price = OpexAirMailTestBuildCost(visit.hangar, engine.id, mail);
    if (price <= 0) continue;
    local revenue = OpexAirMailRevenue(line, engine.id, engine.cap, mail, residualA, residualB, cache);
    local project = OpexEstimVProject("air_mail", revenue, AIEngine.GetRunningCost(engine.id),
        price / OpexAirPlaneLifeYears({ id = engine.id }), price, visit.kDec);
    if (!replace && (project.deltaP <= 0 || project.score <= 0)) {
      OpexAirMailLog("skip", line, engine.id, visit.waitingA, visit.waitingB, engine.cap, project.deltaP, "model");
      continue;
    }
    /* Un remplacement de crash passe avant toute croissance (rang, puis score). */
    visit.adds.append({ line = line, engine = engine.id, cap = engine.cap, hangar = visit.hangar,
        rank = replace ? 1 : 0, score = project.score, deltaP = project.deltaP,
        waitingA = visit.waitingA, waitingB = visit.waitingB,
        finance = OpexEstimFinanceCapital("fleet", price, 0, true) });
  }
}

/* Les renforts voyageurs passent avant l'achat au meilleur rendement (OpexMailQueueBuildCumul). Cette reserve ne
 * peut que reduire ce qu'un avion postal depense : si aucun n'est payable sans elle, le choix est
 * vide. Ce premier essai est muet, le choix final ecrit son journal. */
function OpexAirMailLeanChoose(owner, now, visit)
{
  if (visit.adds.len() == 0) return null;
  local journal = DECISION_LOG;
  DECISION_LOG = false;
  local payable = OpexMailQueueChooseNext(owner, now, visit.adds, []) != null;
  DECISION_LOG = journal;
  local demands = [];
  if (payable) {
    foreach (line in owner._lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      local want = OpexAirMailDirectPaxWant(line, visit.catalog, visit.routes);
      if (want.count <= 0) continue;
      local demand = OpexMailQueuePaxDemand(line, want, OpexAirCadenceCap(line, visit.catalog, owner._lines, visit.routes),
          owner._lines, now, OpexAvailableCapital());
      if (demand != null) demands.append(demand);
    }
  } else if (!journal) return null;
  return OpexMailQueueChooseNext(owner, now, visit.adds, demands);
}

/* Remplace OpexAirMailReview : meme parcours, meme arret a la premiere vente a perte. */
function OpexAirMailReviewLean(owner, catalog, mail, now)
{
  local room = OpexModeVehicleRoom("air", 1);
  local visit = OpexAirMailLeanVisit(catalog, mail);
  local lines = 0;
  foreach (line in owner._lines) {
    if (!("mode" in line) || line.mode != "air" || OpexAirMailInitLine(line)) continue;
    OpexAirMailPurge(line);
    if (!OpexAirMailLineEligible(line)) continue;
    local loser = line.mailPlanes.len() > 0 ? OpexAirMailWorstLoser(line, now) : null;
    if (loser != null) {
      OpexAirMailStartAction(line, "sell", loser.vehicle, now,
          OpexAirMailRoundTrip(line, AIVehicle.GetEngineType(loser.vehicle), visit.cache));
      OpexAirMailLog("sell", line, AIVehicle.GetEngineType(loser.vehicle), -1, -1,
          AIVehicle.GetCapacity(loser.vehicle, mail), loser.profit, "loss_last_year");
      return;
    }
    if (!room) continue;
    // Same predicate as OpexAirMailLivePax, without building the fleet list.
    local live = false;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      live = true;
      break;
    }
    if (!live) continue;
    visit.hangar = OpexAirMailHangar(line);
    if (visit.hangar < 0) continue;
    lines++;
    local span = OpexAirMailLeanSpan(line, visit);
    if (span.engine < 0) continue;
    local trip = OpexAirMailRoundTrip(line, span.engine, visit.cache);
    if (trip <= 0.0) continue; // distance nulle : aucun appareil n'a de rotation
    local sidA = AIStation.GetStationID(line.stationA);
    local sidB = AIStation.GetStationID(line.stationB);
    visit.waitingA = OpexAirMailWaiting(sidA, sidB, mail);
    visit.waitingB = OpexAirMailWaiting(sidB, sidA, mail);
    if (line.airMailReplace <= 0
        && (OpexAirMailLeanShort(OpexAirMailLeanSurplus(owner, line, "A", 0, visit), trip, span.hold)
            || OpexAirMailLeanShort(OpexAirMailLeanSurplus(owner, line, "B", 0, visit), trip, span.hold))) continue;
    OpexAirMailLeanLine(owner, line, visit);
  }
  local best = OpexAirMailLeanChoose(owner, now, visit);
  if (DECISION_LOG) OpexDecide("AIR_MAIL_REVIEW", "room=" + (room ? 1 : 0) + " lines=" + lines
      + " town=" + visit.balances[0].len() + " tiles=" + visit.balances[1].len()
      + " shared=" + visit.balances[MAIL_SHARED_STAGE].len() + " adds=" + visit.adds.len());
  if (best == null) return;
  local result = OpexAirMailAdd(best.line, best, mail);
  if (result == "ok" || result == "crash_replace")
    OpexAirCadenceSumNote(best.line, best.engine, owner._lines);
  OpexAirMailLog(result == "ok" || result == "crash_replace" ? "add" : "skip", best.line, best.engine,
      best.waitingA, best.waitingB, best.cap, best.deltaP, result);
}

::OpexAirMailReview = OpexAirMailReviewLean;
