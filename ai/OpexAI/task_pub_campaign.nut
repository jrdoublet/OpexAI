// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* PUB-CAMPAGNE : campagnes publicitaires municipales (AITown.TOWN_ACTION_ADVERTISE_*).
 * En facile et moyen (OpexPubCampaignEnabled), chaque ville est eligible.
 * Une campagne n'est lancee que si notre gain estime pour la meilleure taille
 * depasse son cout mesure. Le mois d'une passe achevee est sauvegarde. Le travail decoupe reste
 * transitoire : une passe interrompue est reconstruite apres le chargement.
 *
 * Mecanique OpenTTD 15.3 (docs/diag/pub_campagne_mecanique.md) :
 * - TownActionAdvertise{Small,Medium,Large} (src/town_cmd.cpp:3412-3446) appelle
 *   ModifyStationRatingAround(t->xy, compagnie, hausse, rayon) ;
 * - ModifyStationRatingAround (src/station_cmd.cpp:4388-4399) ajoute la hausse a tous les
 *   cargos notes de nos gares dont DistanceManhattan(t->xy, st->xy) <= rayon, note
 *   tronquee a 255 ; aucun delai entre deux campagnes ;
 * - UpdateStationRating (src/station_cmd.cpp:4077) ramene ensuite la note vers son
 *   equilibre d'au plus 2 points par mise a jour, une mise a jour toutes les 185 ticks
 *   (src/timer/timer_game_tick.h:78), la premiere a une phase uniforme (4335-4339) ;
 * - MoveGoodsToStation (src/station_cmd.cpp:4635-4662) : volume = offre x (meilleure note
 *   + 1) / 256, partage entre compagnies au prorata de leurs meilleures notes, puis entre
 *   nos gares au prorata de leurs notes.
 *
 * Gain d'une taille = somme, par groupe (ville U la plus proche de la gare, cargo c), de
 *   offre de la zone / jour x aire(jours x points de part) / 256 x revenu unitaire.
 * Pieces de V249 reprises : bouclier AIAccounting+AITestMode, garde de financement
 * (caisse disponible), arret sur pret et sur
 * passe projets arretee faute de caisse, index des gares par GetNearestTown.
 * Pieces remplacees : part forfaitaire de la production de toute la ville, coupure sur le
 * cargo en attente, trajet forfaitaire, revenu moyen historique de la ligne, plafond par la
 * capacite libre du moment et horizon de 5 ans. */

/* STATION_RATING_TICKS : periode de mise a jour des notes, src/timer/timer_game_tick.h:78. */
const PUB_RATING_TICKS = 185;
/* MAX_STATION_RATING, src/station_base.h:24 ; troncature de la hausse, src/station_cmd.cpp:4394. */
const PUB_RATING_MAX = 255;
/* Capture d'une gare : offre x (note + 1) / 256, src/station_cmd.cpp:4584 et 4408-4411. */
const PUB_RATING_DIV = 256;
/* Variation bornee a [-2, 2] par mise a jour, src/station_cmd.cpp:4077. */
const PUB_RATING_STEP = 2;
/* Plancher de la note rivale inconnue : OPEX_SHARED_RIVAL_RATING_FLOOR (task_v249.nut). */
/* Jours par mois du calendrier economique : 365,25 / 12, src/timer/timer_game_common.h:149-151. */
PUB_DAYS_PER_MONTH <- 30.4375;
/* Tuiles parcourues par jour pour 1 km/h, docs/mecanique_jeu.md par. 2 (meme facteur que C121). */
PUB_TILES_PER_DAY_PER_KMH <- 0.036;

/* Les trois tailles de campagne et leurs parametres exacts du moteur. */
function OpexPubSizes()
{
  return [
    /* TownActionAdvertiseSmall : ModifyStationRatingAround(t->xy, company, 0x40, 10), src/town_cmd.cpp:3412-3418. */
    { name = "small", action = AITown.TOWN_ACTION_ADVERTISE_SMALL, boost = 64, radius = 10 },
    /* TownActionAdvertiseMedium : 0x70, rayon 15, src/town_cmd.cpp:3426-3432. */
    { name = "medium", action = AITown.TOWN_ACTION_ADVERTISE_MEDIUM, boost = 112, radius = 15 },
    /* TownActionAdvertiseLarge : 0xA0, rayon 20, src/town_cmd.cpp:3440-3446. */
    { name = "large", action = AITown.TOWN_ACTION_ADVERTISE_LARGE, boost = 160, radius = 20 }
  ];
}

/* Cout que PerformTownAction paierait (GetTownActionCost n'existe pas dans l'API). AITestMode
 * n'execute pas ; AIAccounting enregistre le cout simule et sert de bouclier. Meme patron
 * qu'OpexV249MeasureStatueCost. Vaut 0 si l'action est refusee (caisse insuffisante,
 * town_cmd.cpp:3672-3717). */
function OpexPubMeasureCost(townId, action)
{
  local account = AIAccounting();
  {
    local test = AITestMode();
    AITown.PerformTownAction(townId, action);
  }
  return account.GetCosts();
}

function OpexPubNewWork(ai)
{
  local sizes = OpexPubSizes();
  local rmax = 0;
  foreach (size in sizes) {
    if (size.radius > rmax) rmax = size.radius;
  }
  return {
    phase = 0, lines = ai._lines != null ? ai._lines : [], lineIdx = 0,
    sizes = sizes, rmax = rmax, stride = AIMap.GetMapSizeY() / rmax + 1,
    stations = {}, byTownCargo = {}, grid = {},
    towns = null, town = -1, near = [], nearIdx = 0,
    units = {}, coverage = {}, rivals = {}, supply = {}, costs = {}, threshold = null,
    /* Periode des notes en jours : 185 ticks / 74 ticks par jour = 2,5 jours. */
    tc = PUB_RATING_TICKS / OpexTicksPerDay(null),
    nTowns = 0, launched = 0, unprofitable = 0, nogain = 0, startDate = AIDate.GetCurrentDate(),
    ops = 0, maxUnit = [0, 0, 0], maxAct = 0, maxCall = 0, calls = 0, steps = 0, mark = null, preActOps = -1
  };
}

/* Phase 0 : une ligne par unite. Gares qui chargent (extremite A du fret, A et B sinon,
 * comme V249) et cargos notes ; grille de cote rmax pour retrouver les gares d'une ville. */
function OpexPubIndexLine(work, line)
{
  if (line == null || !("cargo" in line)) return;
  local ends = (("kind" in line) && line.kind == "freight") ? ["A"] : ["A", "B"];
  local cargos = [line.cargo];
  if (("cargo2" in line) && line.cargo2 >= 0 && line.cargo2 != line.cargo) cargos.append(line.cargo2);
  foreach (endName in ends) {
    local st = OpexLineStationId(line, endName);
    if (st < 0) continue;
    foreach (c in cargos) {
      if (!AICargo.IsValidCargo(c) || !AIStation.HasCargoRating(st, c)) continue;
      local rec = null;
      if (st in work.stations) {
        rec = work.stations[st];
      } else {
        local town = AIStation.GetNearestTown(st);
        if (!AITown.IsValidTown(town)) break;
        local loc = AIStation.GetLocation(st);
        rec = { loc = loc, town = town, cargos = {} };
        work.stations[st] <- rec;
        local key = (AIMap.GetTileX(loc) / work.rmax) * work.stride + AIMap.GetTileY(loc) / work.rmax;
        if (!(key in work.grid)) work.grid[key] <- [];
        work.grid[key].append(st);
      }
      if (!(c in rec.cargos)) {
        rec.cargos[c] <- [];
        if (!(rec.town in work.byTownCargo)) work.byTownCargo[rec.town] <- {};
        if (!(c in work.byTownCargo[rec.town])) work.byTownCargo[rec.town][c] <- [];
        work.byTownCargo[rec.town][c].append(st);
      }
      rec.cargos[c].append({ line = line, end = endName });
    }
  }
}

/* Phase 1 : une ville par unite. Garde les gares indexees a une distance Manhattan du
 * centre (AITown.GetLocation = t->xy) au plus egale au rayon de la grande campagne. */
function OpexPubScanTown(work, town)
{
  if (!AITown.IsValidTown(town)) return;
  local loc = AITown.GetLocation(town);
  local cx = AIMap.GetTileX(loc) / work.rmax;
  local cy = AIMap.GetTileY(loc) / work.rmax;
  local found = [];
  for (local gx = cx - 1; gx <= cx + 1; gx++) {
    if (gx < 0) continue;
    for (local gy = cy - 1; gy <= cy + 1; gy++) {
      if (gy < 0 || gy >= work.stride) continue;
      local key = gx * work.stride + gy;
      if (!(key in work.grid)) continue;
      foreach (st in work.grid[key]) {
        local d = AIMap.DistanceManhattan(loc, work.stations[st].loc);
        if (d <= work.rmax) found.append({ st = st, d = d });
      }
    }
  }
  if (found.len() > 0) work.near.append({ town = town, stations = found });
}

/* Nombre d'autres compagnies notees par la ville (have_ratings : une gare dans la zone
 * d'influence), meme lecture que la V250. L'API ne donne pas leurs notes de gare. */
function OpexPubRivalCount(work, town)
{
  if (town in work.rivals) return work.rivals[town];
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local n = 0;
  for (local c = AICompany.COMPANY_FIRST; c <= AICompany.COMPANY_LAST; c++) {
    if (c == self || AICompany.ResolveCompanyID(c) == AICompany.COMPANY_INVALID) continue;
    if (AITown.GetRating(town, c) != AITown.TOWN_RATING_NONE) n++;
  }
  work.rivals[town] <- n;
  return n;
}

/* Part de l'offre de la zone que prend notre compagnie, en 1/256, quand sa meilleure note
 * vaut x face a n rivaux de note rB (MoveGoodsToStation, src/station_cmd.cpp:4635-4662) :
 * volume total x (meilleure note + 1), puis prorata x / (x + n rB). Sans rival : x + 1. */
function OpexPubShare(x, rB, n)
{
  if (n <= 0) return (x + 1).tofloat();
  local top = x > rB ? x : rB;
  local denom = x + n * rB;
  if (denom <= 0) return 0.0;
  return (top + 1).tofloat() * x / denom;
}

/* Aire moyenne (jours x points) d'un surplus de note m qui redescend de PUB_RATING_STEP
 * points par mise a jour, la premiere arrivant en moyenne a mi-periode
 * (src/station_cmd.cpp:4335-4339). Avec N = ceil(m / pas) paliers :
 * A = tc x [m/2 + (N-1) m - pas (N-1) N / 2], soit tc m^2/4 pour m pair. */
function OpexPubArea(m, tc)
{
  if (m <= 0) return 0.0;
  local k = PUB_RATING_STEP;
  local steps = (m + k - 1) / k;
  return tc * (m * 0.5 + (steps - 1) * m - k * (steps - 1) * steps * 0.5);
}

function OpexPubAirportType(tile)
{
  return AIAirport.IsAirportTile(tile) ? AIAirport.GetAirportType(tile) : null;
}

/* Jours de trajet de la ligne reelle sur la distance reelle entre panneaux de gare :
 * modele physique C121 pour l'air (vol + manoeuvres selon les types d'aeroport), vitesse
 * maximale du moteur sinon ; prevision de construction seulement a defaut. */
function OpexPubLineOneWayDays(line, dist, engine, air)
{
  local days = 0.0;
  if (air) {
    local phys = OpexC121PhysicalOneWayDays(dist, engine,
        OpexPubAirportType(line.stationA), OpexPubAirportType(line.stationB));
    if (phys != null) days = phys.oneWayDays;
  } else if (AIEngine.IsValidEngine(engine) && AIEngine.GetMaxSpeed(engine) > 0) {
    days = dist / (PUB_TILES_PER_DAY_PER_KMH * AIEngine.GetMaxSpeed(engine));
  }
  if (days <= 0.0 && ("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    days = line.predOneWayDays.tofloat();
  }
  return days;
}

/* Revenu d'une unite de cargo c chargee a la gare st : AICargo.GetCargoIncome sur la
 * distance reelle vers l'autre extremite de chaque ligne et ses jours de trajet, moyenne
 * ponderee par le debit de la ligne (capacite / jours). Cache par passe. */
function OpexPubStationUnit(work, st, c)
{
  local key = st + ":" + c;
  if (key in work.units) return work.units[key];
  local loc = AIStation.GetLocation(st);
  local sum = 0.0;
  local weight = 0.0;
  foreach (ref in work.stations[st].cargos[c]) {
    local line = ref.line;
    local partner = OpexLineStationId(line, ref.end == "A" ? "B" : "A");
    if (partner < 0 || partner == st) continue;
    local dist = AIMap.DistanceManhattan(loc, AIStation.GetLocation(partner));
    if (dist <= 0) continue;
    local vehicles = OpexLineVehicleIds(line, st);
    if (vehicles == null) continue;
    local cap = 0;
    local engine = -1;
    local air = false;
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      local vc = AIVehicle.GetCapacity(v, c);
      if (vc <= 0) continue;
      cap += vc;
      if (engine < 0) {
        engine = AIVehicle.GetEngineType(v);
        air = AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR;
      }
    }
    if (cap <= 0) continue;
    local days = OpexPubLineOneWayDays(line, dist, engine, air);
    if (days <= 0.0) continue;
    local whole = days.tointeger();
    if (whole.tofloat() < days) whole++;
    local income = AICargo.GetCargoIncome(c, dist, whole);
    if (income <= 0) continue;
    local w = cap / days;
    sum += income * w;
    weight += w;
  }
  local unit = weight > 0.0 ? sum / weight : 0.0;
  work.units[key] <- unit;
  return unit;
}

/* Tuiles de la zone de chalandise de st qui produisent c et appartiennent a la ville U. */
function OpexPubCoverageWeight(work, st, town, c)
{
  local key = st + ":" + c;
  if (key in work.coverage) return work.coverage[key];
  local tiles = AITileList_StationCoverage(st);
  tiles.Valuate(AITile.GetCargoProduction, c, 1, 1, 0);
  tiles.KeepAboveValue(0);
  tiles.Valuate(AITile.GetClosestTown);
  tiles.KeepValue(town);
  local w = tiles.Count();
  work.coverage[key] <- w;
  return w;
}

function OpexPubTownSupply(work, town, c)
{
  local key = town + ":" + c;
  if (key in work.supply) return work.supply[key];
  local rec = { supplied = AITown.GetLastMonthSupplied(town, c),
                production = AITown.GetLastMonthProduction(town, c) };
  work.supply[key] <- rec;
  return rec;
}

/* Gain d'une campagne pour le groupe (ville U, cargo c) de gares touchees.
 * - rA : meilleure note touchee ; delta = min(hausse, 255 - rA), gain calcule sur la
 *   note plafonnee.
 * - Gares de U et c hors du rayon : meilleure note rU ; la zone touchee est la part f de
 *   leurs tuiles productrices de U.
 * - Offre de la zone : 256 x ramassage mensuel de la ville / (meilleure note + 1), bornee
 *   par la production de la ville (S = offre x (note + 1) / 256, src/station_cmd.cpp:4584).
 * - Rivaux : part de MoveGoodsToStation (OpexPubShare) avec rB = max(plancher mesure,
 *   borne ceil(256 S / P) - 1 deduite du ramassage).
 * - Cargo en plus = offre / jour x aire / 256 ; aucune coupure par la capacite. */
function OpexPubGroupGain(work, town, c, touched, size)
{
  local rA = -1;
  local unitSum = 0.0;
  local unitWeight = 0;
  foreach (st in touched) {
    local r = OpexC121RatingPercentToByteMid(AIStation.GetCargoRating(st, c));
    if (r > rA) rA = r;
    local after = r + size.boost;
    if (after > PUB_RATING_MAX) after = PUB_RATING_MAX;
    unitSum += OpexPubStationUnit(work, st, c) * after;
    unitWeight += after;
  }
  if (rA < 0 || unitWeight <= 0) return null;
  local delta = size.boost;
  if (delta > PUB_RATING_MAX - rA) delta = PUB_RATING_MAX - rA;
  if (delta <= 0) return null;
  local unit = unitSum / unitWeight;
  if (unit <= 0.0) return null;
  local supply = OpexPubTownSupply(work, town, c);
  if (supply.production <= 0) return null;

  local rU = 0;
  local others = [];
  /* Les tableaux Squirrel d'OpenTTD n'ont pas de methode find : table d'appartenance. */
  local inTouched = {};
  foreach (st in touched) inTouched[st] <- true;
  foreach (st in work.byTownCargo[town][c]) {
    if (st in inTouched) continue;
    if (!AIStation.IsValidStation(st) || !AIStation.HasCargoRating(st, c)) continue;
    others.append(st);
    local r = OpexC121RatingPercentToByteMid(AIStation.GetCargoRating(st, c));
    if (r > rU) rU = r;
  }
  local f = 1.0;
  if (others.len() > 0) {
    local wIn = 0;
    local wOut = 0;
    foreach (st in touched) wIn += OpexPubCoverageWeight(work, st, town, c);
    foreach (st in others) wOut += OpexPubCoverageWeight(work, st, town, c);
    f = wIn + wOut > 0 ? wIn.tofloat() / (wIn + wOut) : 0.0;
  }
  if (f <= 0.0) return null;

  local n = OpexPubRivalCount(work, town);
  local x0 = rA > rU ? rA : rU;
  local rB = 0;
  if (n > 0) {
    rB = OpexSharedRivalRating(supply.supplied, supply.production);
  }
  local top = (n > 0 && rB > x0) ? rB : x0;
  local amount = (PUB_RATING_DIV * supply.supplied).tofloat() / (top + 1);
  if (amount > supply.production) amount = supply.production.tofloat();
  amount *= f;
  if (amount <= 0.0) return null;

  local area = 0.0;
  if (n == 0) {
    local lead = rU > rA ? rU - rA : 0;
    area = OpexPubArea(delta - lead, work.tc);
  } else {
    local share0 = OpexPubShare(x0, rB, n);
    local weightDays = work.tc * 0.5;
    for (local s = delta; s > 0; s -= PUB_RATING_STEP) {
      local x = rA + s;
      if (x < rU) x = rU;
      local dy = OpexPubShare(x, rB, n) - share0;
      if (dy <= 0.0) break;
      area += dy * weightDays;
      weightDays = work.tc;
    }
  }
  if (area <= 0.0) return null;
  local units = amount / PUB_DAYS_PER_MONTH * area / PUB_RATING_DIV;
  return { gain = units * unit, delta = delta, rivals = n };
}

/* Gain d'une taille : groupes (ville la plus proche, cargo) des gares touchees. */
function OpexPubSizeGain(work, touched, size)
{
  local groups = {};
  foreach (entry in touched) {
    local rec = work.stations[entry.st];
    foreach (c, refs in rec.cargos) {
      if (!AIStation.HasCargoRating(entry.st, c)) continue;
      local key = rec.town + ":" + c;
      if (!(key in groups)) groups[key] <- { town = rec.town, cargo = c, stations = [] };
      groups[key].stations.append(entry.st);
    }
  }
  local result = { gain = 0.0, delta = 0, stations = touched.len(), groups = 0, rivals = 0 };
  foreach (key, group in groups) {
    local g = OpexPubGroupGain(work, group.town, group.cargo, group.stations, size);
    if (g == null) continue;
    result.gain += g.gain;
    result.groups++;
    if (g.delta > result.delta) result.delta = g.delta;
    if (g.rivals > result.rivals) result.rivals = g.rivals;
  }
  return result;
}

/* Phase 2 : une ville proche par unite. Compare les trois tailles, garde la plus forte
 * difference gain - cout, lance seulement si elle est positive et si la garde V249 tient. */
function OpexPubEvaluateTown(ai, work, entry)
{
  local town = entry.town;
  if (!AITown.IsValidTown(town)) return;
  local best = null;
  foreach (size in work.sizes) {
    local touched = [];
    foreach (item in entry.stations) {
      if (item.d <= size.radius && AIStation.IsValidStation(item.st)) touched.append(item);
    }
    if (touched.len() == 0) continue;
    local est = OpexPubSizeGain(work, touched, size);
    if (est.gain <= 0.0) continue;
    if (!AITown.IsActionAvailable(town, size.action)) continue;
    local cost = 0;
    if (size.name in work.costs) {
      cost = work.costs[size.name];
    } else {
      /* Le cout ne depend pas de la ville (town_cmd.cpp:3680, 3710) : une mesure par passe. */
      cost = OpexPubMeasureCost(town, size.action);
      if (cost > 0) work.costs[size.name] <- cost;
    }
    if (cost <= 0) continue;
    local net = est.gain - cost;
    if (best == null || net > best.net) best = { size = size, est = est, cost = cost, net = net };
  }
  if (best == null) {
    work.nogain++;
    return;
  }
  local gain = best.est.gain.tointeger();
  local fields = "town=" + town + " size=" + best.size.name + " cost=" + best.cost + " gain=" + gain
      + " delta=" + best.est.delta + " stations=" + best.est.stations + " groups=" + best.est.groups
      + " rivals=" + best.est.rivals + " pop=" + AITown.GetPopulation(town);
  if (best.net <= 0.0) {
    work.unprofitable++;
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=unprofitable " + fields);
    return;
  }
  local loan = AICompany.GetLoanAmount();
  if (loan > 0) {
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=loan loan=" + loan + " " + fields);
    return;
  }
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (work.threshold == null) {
    /* Le controle d'admissibilite peut actualiser le cache de cadence AIR.
     * Le financement de la campagne ne reserve aucun capital supplementaire. */
    OpexV249BestAdmissibleCapital(ai._projects, ai._lines, cash);
    work.threshold = 0;
  }
  if (cash - best.cost < work.threshold) {
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=cost cash=" + cash + " threshold=" + work.threshold + " " + fields);
    return;
  }
  /* Ops de l'evaluation seule : la commande executee suspend le script. */
  if (work.mark != null) work.preActOps = OpexOpsMeasureEnd(work.mark);
  if (!AITown.PerformTownAction(town, best.size.action)) {
    if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=failed cash=" + cash + " " + fields);
    return;
  }
  work.launched++;
  if (DECISION_LOG) OpexDecide("PUB_CAMPAIGN", fields + " cash=" + cash + " threshold=" + work.threshold);
  work.threshold = null;
}

/* Une unite de travail ; vrai quand la passe du mois est finie. */
function OpexPubStepUnit(ai, work)
{
  if (work.phase == 0) {
    if (work.lineIdx < work.lines.len()) {
      OpexPubIndexLine(work, work.lines[work.lineIdx]);
      work.lineIdx++;
      return false;
    }
    if (work.stations.len() == 0) return true;
    work.towns = AITownList();
    work.town = work.towns.Begin();
    work.phase = 1;
    return false;
  }
  if (work.phase == 1) {
    if (work.towns.IsEnd()) {
      work.towns = null;
      work.phase = 2;
      return false;
    }
    work.nTowns++;
    OpexPubScanTown(work, work.town);
    work.town = work.towns.Next();
    return false;
  }
  if (work.nearIdx >= work.near.len()) return true;
  OpexPubEvaluateTown(ai, work, work.near[work.nearIdx]);
  work.nearIdx++;
  return false;
}

/* Lecture decoupee : au moins une unite par appel, puis on continue tant que les ops deja
 * depensees dans l'appel plus la plus grosse unite mesuree de la phase tiennent dans un tick
 * de budget (OPS_PER_TICK, budget.nut, verifie dans le binaire 15.3). Le smoke du 06/12 avec
 * un arret au changement de tick mettait plus de trois mois a finir une passe : la tache ne
 * revient qu'une fois par tour de file. Une unite qui lance une campagne (seuil V249 puis
 * commande, qui suspend le script) termine l'appel : elle a son propre maximum (maxAct) et ne
 * sert pas a prevoir les evaluations seules (smoke du 06/12 : 18 000 a 20 000 ops contre
 * 2 000 a 6 000, ce qui limitait chaque appel a une seule ville). */
function OpexPubStep(ai, work)
{
  local spent = 0;
  work.calls++;
  while (true) {
    local phase = work.phase;
    work.mark = OpexOpsMeasureBegin();
    work.preActOps = -1;
    local done = OpexPubStepUnit(ai, work);
    local acted = work.preActOps >= 0;
    local ops = acted ? work.preActOps : OpexOpsMeasureEnd(work.mark);
    work.mark = null;
    work.ops += ops;
    spent += ops;
    if (acted) {
      if (ops > work.maxAct) work.maxAct = ops;
    } else if (ops > work.maxUnit[phase]) {
      work.maxUnit[phase] = ops;
    }
    if (spent > work.maxCall) work.maxCall = spent;
    work.steps++;
    if (done) return true;
    if (acted) return false;
    if (spent + work.maxUnit[work.phase] > OPS_PER_TICK) return false;
  }
  return false;
}

function OpexAI::_dispatchPubCampaign(task, year)
{
  if (!OpexPubCampaignEnabled()) return false;
  if (this._pubCampaignWork == null) {
    local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    if (this._pubCampaignMonth == ym) return false;
    this._pubCampaignMonth = ym;
    local cashStop = PUB_CASH_STOP;
    ::PUB_CASH_STOP = false;
    local loan = AICompany.GetLoanAmount();
    if (loan > 0) {
      if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=loan loan=" + loan);
      return true;
    }
    if (cashStop) {
      if (DECISION_LOG) OpexDecide("PUB_SKIP", "reason=cash_stop");
      return true;
    }
    this._pubCampaignWork = OpexPubNewWork(this);
  }
  local work = this._pubCampaignWork;
  if (!OpexPubStep(this, work)) return true;
  this._pubCampaignWork = null;
  if (DECISION_LOG) OpexDecide("PUB_MONTH", "lines=" + work.lines.len() + " stations=" + work.stations.len() + " towns=" + work.nTowns + " near=" + work.near.len() + " launched=" + work.launched + " unprofitable=" + work.unprofitable + " nogain=" + work.nogain + " days=" + (AIDate.GetCurrentDate() - work.startDate) + " calls=" + work.calls + " steps=" + work.steps + " ops=" + work.ops + " max_call_ops=" + work.maxCall + " max_unit_ops=" + work.maxUnit[0] + "/" + work.maxUnit[1] + "/" + work.maxUnit[2] + " max_launch_ops=" + work.maxAct);
  return true;
}
