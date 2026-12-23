// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Etages 1 et 2 : ce que rapporte un candidat, et ce qu'il coute en opcodes.
 *
 * Etage 1 -- le profit attendu. Changement de fond par rapport a TrainLineAI : la variable n'est
 * plus population_a * population_b / distance (un proxy) mais la PRODUCTION reelle multipliee par
 * le revenu unitaire reel (AICargo.GetCargoIncome), c'est-a-dire la grandeur physique.
 *
 * Etage 2 -- le cout en opcodes attendu. Pour l'instant c'est un modele lineaire grossier ; il
 * sera remplace par une regression ajustee sur les campagnes, ou le nombre reel d'iterations
 * d'A* par ligne est connu.
 *
 * candidates.nut produit les alternatives : projects.nut choisit d'abord le ROI modal, remplit
 * ensuite le budget sur le revenu/capital, puis seulement ordonne sur le revenu/opcode.
 */

/* Les bandes de distance ne sont plus des constantes. OpexRefreshEpochBounds les
 * recalcule a chaque refresh de catalogue (et sur ET_ENGINE_AVAILABLE) dans
 * catalog.bounds : geometrie des bassins, egalite cinematique rail/air, plafond
 * A* inverse. Le reglage `rail_min_distance` n'alimente plus le filtre. */
/* Memo du predicat origin_sitable, keye par (srcTile * 64 + cargo). Slot de table racine, PAS
 * un `local` de fichier : OpexMakeCandidate le lit, et ce depot a deja verifie deux fois
 * qu'une closure ne capture pas une `local` englobante (voir ::REASON_CODES dans
 * ai/TrainLineAI/main.nut). Vide a chaque OpexBuildCandidates, donc jamais stale. */
::OpexSitableCache <- {};

TOP_K <- 20;
MIN_RATIO <- 500;
/* Plancher fret : borne historique, sans mesure ; commun au generateur et au rejeu B6. */
const RAIL_FREIGHT_MIN_OPCODE_RATIO = 200;
const PAX_BAND_ALL = 0;
const PAX_BAND_AIR_ONLY = 1;
const PAX_BAND_AIR_RAIL = 2;
const PAX_BAND_RAIL_ONLY = 3;
const PAX_BAND_ROUTE_ONLY = 4;

/* Lots fret dynamiques : les IDs et le nombre de cargos dependent du climat et
 * des NewGRF. La valeur comparee est le revenu brut d'un meme trajet de 20
 * tuiles, sans retard, afin de classer le prix du cargo et non la qualite d'une
 * liaison particuliere. Le cargoId ne sert qu'a rendre les ex-aequo stables. */
function OpexFreightCargoOrder(catalog)
{
  if (CANDIDATE_SLICES_MODE > 0 && catalog != null) return OpexRankCargoOrder(catalog);
  local ranked = [];
  if (catalog == null || catalog.producers == null) return ranked;
  foreach (cargo, sources in catalog.producers) {
    if (sources == null || sources.len() == 0 || cargo == catalog.paxCargo) continue;
    /* Un cargo peut exister dans le climat/NewGRF sans etre encore produit
     * (marchandises avant alimentation d'une usine, par exemple). Il ne doit
     * pas bloquer un lot au seul motif que son tarif est eleve. */
    local active = false;
    foreach (si in sources) {
      if (si >= 0 && si < catalog.industries.len()
          && AIIndustry.GetLastMonthProduction(catalog.industries[si].id, cargo) > 0) {
        active = true;
        break;
      }
    }
    if (!active) continue;
    local hasSink = (cargo in catalog.acceptors)
        || (cargo in catalog.townAcceptors);
    if (!hasSink) continue;
    local hasRail = catalog.wagonByCargo != null && (cargo in catalog.wagonByCargo)
        && (catalog.locoByCargoWagons == null || (cargo in catalog.locoByCargoWagons));
    local hasRoad = catalog.roadEngineByCargo != null && (cargo in catalog.roadEngineByCargo);
    if (!hasRail && !hasRoad) continue;
    ranked.append({ cargo = cargo, price = AICargo.GetCargoIncome(cargo, 20, 0) });
  }
  ranked.sort(function(a, b) {
    if (a.price != b.price) return a.price > b.price ? -1 : 1;
    if (a.cargo == b.cargo) return 0;
    return a.cargo < b.cargo ? -1 : 1;
  });
  local cargos = [];
  foreach (entry in ranked) cargos.append(entry.cargo);
  return cargos;
}

/* Etage 2 : le cout, AJUSTE sur la campagne v3 (1997 lignes reelles, OpenTTD 13.4).
 *
 * La grandeur utile n'est pas "iterations d'une tentative" mais "iterations par ligne REUSSIE",
 * qui absorbe l'echec : iterations_moyennes / P(construite).
 *
 * On garde une table de noeuds avec interpolation lineaire : exacte aux noeuds, entierement
 * en entiers, aucune fonction mathematique flottante en Squirrel.
 *
 *   distance :    23     33     48     63     81    105     150
 *   iterations:  371    673   2188   4066   7745  15308   53951
 *
 */
KNOT_DISTANCE <- [23, 33, 48, 63, 81, 105, 150];
KNOT_ASTAR_ITERATIONS <- [371, 673, 2188, 4066, 7745, 15308, 53951];

function OpexRailIterations(distance)
{
  local knots = KNOT_ASTAR_ITERATIONS;
  local n = KNOT_DISTANCE.len();
  if (distance <= KNOT_DISTANCE[0]) return knots[0];
  for (local i = 1; i < n; i++) {
    if (distance <= KNOT_DISTANCE[i]) {
      local d0 = KNOT_DISTANCE[i - 1];
      local d1 = KNOT_DISTANCE[i];
      local v0 = knots[i - 1];
      local v1 = knots[i];
      return v0 + ((v1 - v0) * (distance - d0)) / (d1 - d0);
    }
  }
  /* Au-dela du dernier noeud, la complexite empirique d'un pathfinder A* sur grille 2D croit
   * au moins comme le carre de la distance (surface exploree). */
  local dLast = KNOT_DISTANCE[n - 1];
  local vLast = knots[n - 1];
  return (vLast * distance * distance) / (dLast * dLast);
}

/* Inverse de OpexRailIterations : plus grande distance dont les iterations predites
 * restent <= maxIter. Dans la queue, I(D) = I_last * (D / D_last)^2. */
function OpexRailDistanceForIterations(maxIter)
{
  if (maxIter <= 0) return KNOT_DISTANCE[0];
  local knots = KNOT_ASTAR_ITERATIONS;
  local n = KNOT_DISTANCE.len();
  if (maxIter <= knots[0]) return KNOT_DISTANCE[0];
  for (local i = 1; i < n; i++) {
    if (maxIter <= knots[i]) {
      local d0 = KNOT_DISTANCE[i - 1];
      local d1 = KNOT_DISTANCE[i];
      local v0 = knots[i - 1];
      local v1 = knots[i];
      if (v1 == v0) return d1;
      return d0 + ((maxIter - v0) * (d1 - d0)) / (v1 - v0);
    }
  }
  local dLast = KNOT_DISTANCE[n - 1];
  local vLast = knots[n - 1];
  if (vLast <= 0) return dLast;
  return OpexIsqrt((dLast * dLast * maxIter) / vLast);
}

function OpexPlaneSpeedDivisor()
{
  if (AIGameSettings.IsValid("vehicle.plane_speed")) {
    local v = AIGameSettings.GetValue("vehicle.plane_speed");
    if (v > 0) return v.tofloat();
  }
  return 4.0;
}

function OpexTicksPerDay(catalog)
{
  /* AIController.GetTick n'est pas une horloge moteur continue : il n'avance
   * pas pendant toutes les suspensions du script. Le banc 1024^2 donnait ainsi
   * 18 ticks/jour apres le premier refresh contre les 74 ticks calendaires du
   * moteur, quadruplant artificiellement les manoeuvres aeroportuaires. */
  return 74.0;
}

function OpexDaysPerTile(effectiveSpeed, ticksPerDay)
{
  if (effectiveSpeed < 1.0) effectiveSpeed = 1.0;
  local tpd = (ticksPerDay > 0) ? ticksPerDay : 74.0;
  return 4096.0 / (tpd * 1.6 * effectiveSpeed);
}

function OpexGetEpochVehicle(vehicleType, cargoId, railType = -1)
{
  local list = AIEngineList(vehicleType);
  list.Valuate(AIEngine.IsBuildable);
  list.KeepValue(1);
  if (list.IsEmpty()) return null;
  if (vehicleType == AIVehicle.VT_RAIL) {
    list.Valuate(AIEngine.IsWagon);
    list.KeepValue(0);
    if (railType >= 0) {
      list.Valuate(AIEngine.HasPowerOnRail, railType);
      list.KeepValue(1);
    }
  }
  if (cargoId >= 0) {
    list.Valuate(AIEngine.CanRefitCargo, cargoId);
    list.KeepValue(1);
  }
  if (list.IsEmpty()) return null;
  if (vehicleType == AIVehicle.VT_AIR) {
    local best = null;
    local bestSpeed = -1;
    for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
      if (AIEngine.GetPlaneType(e) == AIAirport.PT_HELICOPTER) continue;
      local speed = AIEngine.GetMaxSpeed(e);
      if (speed > bestSpeed) {
        best = e;
        bestSpeed = speed;
      }
    }
    return best;
  }
  list.Valuate(AIEngine.GetMaxSpeed);
  return list.Begin();
}

/* Profil ferroviaire pax de reference. Une locomotive ne transporte pas elle-meme
 * les passagers : la filtrer par CanRefitCargo elimine les locomotives ordinaires
 * et ne laisse, selon l'epoque, que les automotrices. Le catalogue a deja resolu
 * locomotive + wagon + vitesse soutenable ; reutiliser cette autorite evite aussi
 * de comparer l'avion a la seule vitesse de pointe d'une locomotive a vide. */
function OpexGetEpochRailProfile(catalog, cargoId, distance = 20)
{
  if (catalog == null || cargoId < 0) return null;
  if (!(cargoId in catalog.wagonByCargo) || !(cargoId in catalog.locoByCargoWagons)) return null;
  local wagon = catalog.wagonByCargo[cargoId];
  local choices = catalog.locoByCargoWagons[cargoId];
  if (wagon == null || choices == null || choices.len() == 0) return null;
  local wagons = choices.len() >= 2 ? 2 : 1;
  local loco = choices[wagons - 1];
  if (loco == null) return null;
  local speed = OpexRailEffectiveSpeed(loco, wagon, wagons, distance);
  if (speed < 1) return null;
  return {
    id = loco.id,
    speed = speed,
    price = loco.price + wagons * wagon.price,
    wagons = wagons,
  };
}

function OpexAirManeuverDays(engineId, srcType, dstType, ticksPerDay, planeDiv)
{
  /* Modele historique : roulage 150, repli 12 cases et phase verticale 300 ticks.
   * Revue 07/12 etape 09 P3-4 : aucune mesure citee pour ces trois valeurs.
   * Le repli 74 est DAY_TICKS d'OpenTTD 15.3 (ticks de jeu, pas ticks IA). */
  local maxSpeed = AIEngine.GetMaxSpeed(engineId).tofloat();
  if (maxSpeed < 1.0) maxSpeed = 1.0;
  local taxiSpeed = 150.0;
  if (maxSpeed < taxiSpeed) taxiSpeed = maxSpeed;
  taxiSpeed = taxiSpeed / planeDiv;
  if (taxiSpeed < 1.0) taxiSpeed = 1.0;
  local groundTiles = 12.0;
  if (srcType != null && dstType != null && OpexAirTypeKnown(srcType)
      && OpexAirTypeKnown(dstType)) {
    groundTiles = (AIAirport.GetAirportWidth(srcType) + AIAirport.GetAirportHeight(srcType)
                   + AIAirport.GetAirportWidth(dstType) + AIAirport.GetAirportHeight(dstType)).tofloat();
  }
  local tpd = (ticksPerDay > 0) ? ticksPerDay : 74.0;
  local taxiDays = groundTiles * OpexDaysPerTile(taxiSpeed, tpd);
  local verticalDays = 300.0 / tpd;
  return taxiDays + verticalDays;
}

function OpexCargoTransitHorizon(cargo, distance)
{
  /* Seuil historique de 30 % du tarif initial, recherche limitee a 250 jours,
   * repli 20 jours. Ce ne sont pas des limites de cargo de l'API ; provenance
   * de calibration non documentee (revue 07/12 etape 09 P2-2). */
  if (cargo < 0 || distance < 1) return 20;
  local maxInc = AICargo.GetCargoIncome(cargo, distance, 0);
  if (maxInc <= 0) return 20;
  local limit = (maxInc * 30) / 100;
  if (limit < 1) limit = 1;
  local lo = 0;
  local hi = 250;
  while (lo < hi) {
    local mid = (lo + hi) / 2;
    local inc = AICargo.GetCargoIncome(cargo, distance, mid);
    if (inc <= limit) hi = mid;
    else lo = mid + 1;
  }
  return lo;
}

function OpexMapManhattanSpan()
{
  local span = AIMap.GetMapSizeX() + AIMap.GetMapSizeY();
  return span > 1 ? span : 1;
}

function OpexComputeRoadToRailDistance(catalog, bestBus, bestTrain, ticksPerDay)
{
  local roadMin = (AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP) * 2) + 1;
  if (bestBus == null || bestTrain == null || catalog.paxCargo < 0) {
    return roadMin;
  }

  local kStop = catalog.costRoadBusStop;
  local kGare = catalog.costStation;
  if (catalog.platformLength > 0) kGare = catalog.costStation * catalog.platformLength;
  local cTile = (catalog.costTrackPerTile * RAIL_TERRAIN_FACTOR) / 100;
  local kBus = AIEngine.GetPrice(bestBus);
  local kTrain = bestTrain.price;
  local nBus = 2;
  local num = 2 * (kGare - kStop) + (kTrain - nBus * kBus);

  local meanM = 0;
  local nProd = 0;
  foreach (town in catalog.towns) {
    local p = AITown.GetLastMonthProduction(town.id, catalog.paxCargo);
    if (p > 0) {
      meanM += p;
      nProd++;
    }
  }
  local M = (nProd > 0) ? (meanM / nProd) : 0;
  if (M < 1) M = 1;

  local vBus = AIEngine.GetMaxSpeed(bestBus).tofloat() * 0.8;
  local vRail = bestTrain.speed.tofloat();
  local tauBus = OpexDaysPerTile(vBus, ticksPerDay);
  local tauRail = OpexDaysPerTile(vRail, ticksPerDay);
  local refD = 20;
  local transitBus = ((refD.tofloat() * tauBus) * 2.0) / 5.0;
  local transitRail = ((refD.tofloat() * tauRail) * 2.0) / 5.0;
  local incRail = AICargo.GetCargoIncome(catalog.paxCargo, refD, transitRail.tointeger());
  local incBus = AICargo.GetCargoIncome(catalog.paxCargo, refD, transitBus.tointeger());
  local deltaM = incRail - incBus;
  if (deltaM <= 0) {
    return roadMin;
  }
  /* GetCargoIncome livre ici le gain TOTAL a refD, pas un gain par tuile.
   * L'equation qui isole d doit soustraire deux coefficients par tuile. */
  local deltaPerTile = deltaM.tofloat() / refD.tofloat();

  /* r_cible = 0,40 : ROI annuel vise pour amortir le capital fixe ferroviaire. */
  local denom = ((12.0 * M * deltaPerTile * 100.0) / 40.0) - cTile;
  if (denom <= 0) {
    return roadMin;
  }
  if (num <= 0) {
    return roadMin;
  }
  local d = num / denom;
  if (d < roadMin) d = roadMin;
  return d.tointeger();
}

function OpexComputeRailToAirDistance(bestTrain, bestPlane, ticksPerDay, airportType)
{
  if (bestTrain == null || bestPlane == null) return OpexMapManhattanSpan();
  local physicalTiming = (SPEED_UNITS_FIX & 2) != 0;
  local planeDiv = physicalTiming ? 1.0 : OpexPlaneSpeedDivisor();
  local vRail = bestTrain.speed.tofloat();
  local vAir = AIEngine.GetMaxSpeed(bestPlane).tofloat() / planeDiv;
  local tauRail = OpexDaysPerTile(vRail, ticksPerDay);
  local tauAir = OpexDaysPerTile(vAir, ticksPerDay);
  local tFixe = physicalTiming ? OpexAirTaxiManeuverDays(bestPlane, airportType, airportType)
      : OpexAirManeuverDays(bestPlane, airportType, airportType, ticksPerDay, planeDiv);
  if (tauRail <= tauAir) return OpexMapManhattanSpan();
  local d = tFixe / (tauRail - tauAir);
  if (d < 1.0) d = 1.0;
  return d.tointeger();
}

function OpexComputeAirMaxDistance(bestPlane, ticksPerDay, airportType, paxCargo)
{
  if (bestPlane == null) return 0;
  local physicalTiming = (SPEED_UNITS_FIX & 2) != 0;
  local planeDiv = physicalTiming ? 1.0 : OpexPlaneSpeedDivisor();
  local vAir = AIEngine.GetMaxSpeed(bestPlane).tofloat() / planeDiv;
  local tauAir = OpexDaysPerTile(vAir, ticksPerDay);
  local tFixe = physicalTiming ? OpexAirTaxiManeuverDays(bestPlane, airportType, airportType)
      : OpexAirManeuverDays(bestPlane, airportType, airportType, ticksPerDay, planeDiv);
  local range = AIEngine.GetMaximumOrderDistance(bestPlane);
  local horizon = OpexCargoTransitHorizon(paxCargo, 100);
  local calendarMax = (horizon.tofloat() * 2.5) - tFixe;
  local rentable = OpexMapManhattanSpan();
  if (calendarMax > 0.0 && tauAir > 0.0) {
    rentable = (calendarMax / tauAir).tointeger();
    if (rentable < 1) rentable = 1;
  }
  if (range > 0 && range < rentable) return range;
  return rentable;
}

/* VITESSE-UNITES, bit 8 de speed_units_fix : borne d'offre de l'avion.
 *
 * Avec la vitesse API exacte (bit 2), la bascule cinematique rail/avion tombe vers 50 cases.
 * Le diagnostic du 09/12 (graines 12345 et 723002, 3 ans) montre que la perte ne vient pas du
 * temps de trajet : le nombre d'aeroports reste le meme, les lignes courtes se partagent les
 * memes voyageurs, et le profit par aeroport suit la distance moyenne des lignes.
 *
 * Deux regles du jeu l'expliquent. Le tarif d'un voyageur est proportionnel a la distance
 * (GetTransportedGoodsIncome, economy.cpp : dist * facteur de temps * tarif). Les voyageurs
 * d'une ville sont une ressource finie : avec station_noise_level = 0, GetAllowedNoise borne
 * une ville a deux aeroports, et un aeroport porte au plus OpexAirAirportMaxRoutes lignes.
 *
 * Soit K ce plafond de lignes et d_K(v) la distance du K-ieme partenaire le plus lointain de
 * la ville v dans le vivier aerien (memes villes que OpexAirPlans : OpexAirSortedTowns borne
 * par OpexAirTownPoolLimit). Une paire plus courte que min_v d_K(v) n'est parmi les K
 * meilleures lignes d'aucune ville : chacune de ses deux extremites peut remplir toutes ses
 * lignes avec des partenaires plus lointains, donc mieux payes par voyageur. La borne rendue
 * est ce minimum. Aucune constante : K vient du plafond existant, les distances de la carte.
 *
 * Cout : n * (n - 1) distances, une fois par an et par taille de vivier (cache). */
function OpexAirSupplyDominanceDistance(catalog)
{
  if (catalog == null || catalog.towns == null) return 0;
  // La capacite ne depend que de la taille de la liste et de la carte.
  local n = OpexAirTownPoolLimit(catalog.towns);
  if (n < 2) return 0;
  local k = 1;
  if (catalog.airport != null) k = OpexAirAirportMaxRoutes(catalog.airport.type);
  if (k > n - 1) k = n - 1;
  if (k < 1) k = 1;
  local cache = AIR_SUPPLY_BOUND_CACHE;
  if (cache.year == catalog.year && cache.towns == n && cache.routes == k) return cache.value;
  local towns = OpexAirSortedTowns(catalog.towns);
  local bound = -1;
  for (local i = 0; i < n; i++) {
    local tile = towns[i].tile;
    /* Les k plus grandes distances de la ville i, en ordre croissant : top[0] = d_K. */
    local top = [];
    for (local j = 0; j < n; j++) {
      if (j == i) continue;
      local d = AIMap.DistanceManhattan(tile, towns[j].tile);
      if (top.len() == k) {
        if (d <= top[0]) continue;
        top.remove(0);
      }
      local pos = top.len();
      while (pos > 0 && top[pos - 1] > d) pos--;
      top.insert(pos, d);
    }
    if (bound < 0 || top[0] < bound) bound = top[0];
  }
  if (bound < 0) bound = 0;
  cache.year = catalog.year;
  cache.towns = n;
  cache.routes = k;
  cache.value = bound;
  return bound;
}

function OpexRefreshEpochBounds(catalog)
{
  if (catalog == null) return;
  local tpd = OpexTicksPerDay(catalog);
  local pax = catalog.paxCargo;
  local busR = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local roadMin = (busR * 2) + 1;
  if (roadMin < 1) roadMin = 1;

  local bestBus = (pax >= 0) ? OpexGetEpochVehicle(AIVehicle.VT_ROAD, pax) : null;
  local bestTrain = (pax >= 0) ? OpexGetEpochRailProfile(catalog, pax, 20) : null;
  local bestPlane = (pax >= 0) ? OpexGetEpochVehicle(AIVehicle.VT_AIR, pax) : null;

  local roadMax = OpexComputeRoadToRailDistance(catalog, bestBus, bestTrain, tpd);
  if (roadMax < roadMin) roadMax = roadMin;
  local mapSpan = OpexMapManhattanSpan();
  if (roadMax > mapSpan) roadMax = mapSpan;

  local iterCap = (HARD_ITERATION_CAP * 12) / 10;
  local railMax = OpexRailDistanceForIterations(iterCap);
  /* V168 : la table de noeuds date d'un ancien A* ; au banc rail contre rail du 13/10, les
   * recherches de 80-94 tuiles prennent 2 204 iterations medianes contre 7 745 predites, et
   * AAAHogEx pose ses lignes a 117 tuiles medianes. Le reglage remplace la borne derivee. */
  if (RAIL_CANDIDATE_MAX_DIST > 0) railMax = RAIL_CANDIDATE_MAX_DIST;
  railMax = RAIL_CANDIDATE_DIST_CAP;
  if (railMax < roadMax) railMax = roadMax;

  /* Si le rail s'amortit des le bassin, la bande exclusive route est vide. On
   * laisse quand meme les camions concourir jusqu'a l'horizon de transit du bus
   * (ROI, pas un plafond magique). */
  local roadGenMax = roadMax;
  if (bestBus != null && pax >= 0) {
    local vBus = AIEngine.GetMaxSpeed(bestBus).tofloat() * 0.8;
    local tauBus = OpexDaysPerTile(vBus, tpd);
    local horizon = OpexCargoTransitHorizon(pax, 25);
    local busHorizon = 0;
    if (tauBus > 0.0) busHorizon = ((horizon.tofloat() * 2.5) / tauBus).tointeger();
    if (busHorizon > roadGenMax) roadGenMax = busHorizon;
  }
  if (roadGenMax > railMax) roadGenMax = railMax;
  if (roadGenMax < roadMin) roadGenMax = roadMin;
  if (ROAD_FREIGHT_DIST_BANDS && ROAD_MAX_TRACE_TILES > roadGenMax) roadGenMax = ROAD_MAX_TRACE_TILES;

  local airportType = (catalog.airport != null) ? catalog.airport.type : null;
  local railAir = railMax;
  local tFixe = 0.0;
  local vRail = 0;
  local vAirEff = 0.0;
  if (bestPlane != null && bestTrain != null) {
    railAir = OpexComputeRailToAirDistance(bestTrain, bestPlane, tpd, airportType);
    vRail = bestTrain.speed;
    local physicalTiming = (SPEED_UNITS_FIX & 2) != 0;
    local planeDiv = physicalTiming ? 1.0 : OpexPlaneSpeedDivisor();
    vAirEff = AIEngine.GetMaxSpeed(bestPlane).tofloat() / planeDiv;
    tFixe = physicalTiming ? OpexAirTaxiManeuverDays(bestPlane, airportType, airportType)
        : OpexAirManeuverDays(bestPlane, airportType, airportType, tpd, planeDiv);
  } else if (bestPlane != null) {
    railAir = roadMax;
  }

  local airMax = bestPlane ? OpexComputeAirMaxDistance(bestPlane, tpd, airportType, pax) : 0;
  if (airMax > mapSpan) airMax = mapSpan;
  if (railAir > mapSpan) railAir = mapSpan;
  if (railMax > mapSpan) railMax = mapSpan;
  if (railAir < roadMax) railAir = roadMax;
  if (railAir > railMax) railAir = railMax;

  /* airMin : bascule cinematique, relevee par la borne d'offre sous le bit 8. Au-dela de
   * railMax seul l'avion peut servir la paire : la borne ne depasse donc jamais railMax. */
  local airMin = (railAir < railMax) ? railAir : railMax;
  local airSupply = 0;
  if ((SPEED_UNITS_FIX & 8) != 0 && bestPlane != null) {
    airSupply = OpexAirSupplyDominanceDistance(catalog);
    if (airSupply > airMin) airMin = airSupply;
    if (airMin > railMax) airMin = railMax;
  }

  catalog.bounds = {
    roadMin = roadMin,
    roadMax = roadMax,
    roadGenMax = roadGenMax,
    railMin = roadMax,
    railAirOverlapMin = railAir,
    railMax = railMax,
    airMax = airMax,
    airMin = airMin,
    airSupplyMin = airSupply,
    ticksPerDay = tpd,
    vRail = vRail,
    vAirEff = vAirEff,
    tFixeAir = tFixe,
    year = catalog.year,
  };


  if (DECISION_LOG) {
    OpexDecide("EPOCH_BOUNDS", "roadMin=" + roadMin + " roadMax=" + roadMax
               + " roadGen=" + roadGenMax + " railMin=" + roadMax + " railAir=" + railAir
               + " railMax=" + railMax + " airMax=" + airMax
               + " airMin=" + catalog.bounds.airMin
               + " airSupply=" + airSupply
               + " vRail=" + vRail + " vAir=" + vAirEff.tointeger()
               + " tFixe=" + tFixe.tointeger() + " tpd=" + tpd.tointeger());
  }
}

function OpexCatalogBounds(catalog)
{
  if (catalog != null && catalog.bounds != null) return catalog.bounds;
  if (catalog != null) {
    OpexRefreshEpochBounds(catalog);
    if (catalog.bounds != null) return catalog.bounds;
  }
  local busR = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local roadMin = (busR * 2) + 1;
  local railMax = OpexRailDistanceForIterations((HARD_ITERATION_CAP * 12) / 10);
  if (RAIL_CANDIDATE_MAX_DIST > 0) railMax = RAIL_CANDIDATE_MAX_DIST;
  railMax = RAIL_CANDIDATE_DIST_CAP;
  return {
    roadMin = roadMin, roadMax = roadMin, roadGenMax = railMax, railMin = roadMin,
    railAirOverlapMin = railMax, railMax = railMax, airMax = 0, airMin = railMax, airSupplyMin = 0,
    ticksPerDay = 74.0, vRail = 0, vAirEff = 0.0, tFixeAir = 0.0, year = 0,
  };
}

function OpexRoadDistanceAllowed(catalog, distance, stats)
{
  local b = OpexCatalogBounds(catalog);
  /* ROAD1Y : pendant une generation par bandes, seule la bande courante compte. */
  if (ROAD_FREIGHT_DIST_BANDS && ROAD_FREIGHT_ACTIVE_BAND >= 0) {
    local band = ROAD_FREIGHT_BAND_LIMITS[ROAD_FREIGHT_ACTIVE_BAND];
    local bandMin = band[0] > b.roadMin ? band[0] : b.roadMin;
    if (distance < bandMin) { stats.roadDistanceShort++; return false; }
    if (distance > band[1]) { stats.roadDistanceLong++; return false; }
    return true;
  }
  if (distance < b.roadMin) {
    stats.roadDistanceShort++;
    return false;
  }
  local roadCap = ("roadGenMax" in b) ? b.roadGenMax : b.roadMax;
  if (ROAD_FREIGHT_DIST_BANDS && ROAD_MAX_TRACE_TILES > roadCap) roadCap = ROAD_MAX_TRACE_TILES;
  if (distance > roadCap) {
    stats.roadDistanceLong++;
    return false;
  }
  return true;
}

function OpexAirPairInBand(catalog, manhattan, flightDistance, paxBand = PAX_BAND_ALL)
{
  local b = OpexCatalogBounds(catalog);
  if (paxBand == PAX_BAND_AIR_ONLY) {
    if (manhattan <= b.railMax) return false;
  } else if (paxBand == PAX_BAND_AIR_RAIL) {
    if (manhattan < b.railAirOverlapMin || manhattan > b.railMax) return false;
  } else if (manhattan < b.airMin) {
    return false;
  }
  if (b.airMax > 0 && flightDistance > b.airMax) return false;
  return true;
}

function OpexRailPaxPairInBand(bounds, distance, paxBand)
{
  if (paxBand == PAX_BAND_AIR_RAIL) {
    return distance >= bounds.railAirOverlapMin && distance <= bounds.railMax;
  }
  if (paxBand == PAX_BAND_RAIL_ONLY) {
    return distance >= bounds.railMin && distance < bounds.railAirOverlapMin;
  }
  return distance >= bounds.railMin && distance <= bounds.railMax;
}

/* Une origine rail est constructible s'il existe, dans le bassin, une tuile de TERRE qui voit
 * le cargo et qui n'est pas le batiment d'industrie lui-meme. Sans ce test, des origines fret
 * dont tout le bassin est de l'eau (ou du batiment) entraient au TOP_K puis mouraient en SITEA
 * a ~14 M d'opcodes (mesure 2026-08-29, graine 42 : 7 a 15 SITEA fret, nCargo=0, nCmd=0). */
function OpexRailOriginSitable(tile, cargo, coverage, wantProduction)
{
  /* Marge historique de trois cases au-dela du captage ; aucune derivation
   * geometrique citee dans la revue 07/12 etape 09 P3-4. */
  local radius = coverage + 3;
  for (local r = 0; r <= radius; r++) {
    for (local dx = -r; dx <= r; dx++) {
      for (local dy = -r; dy <= r; dy++) {
        if (abs(dx) != r && abs(dy) != r) continue;
        local t = tile + AIMap.GetTileIndex(dx, dy);
        if (!AIMap.IsValidTile(t)) continue;
        if (AITile.IsWaterTile(t)) continue;
        if (AITile.IsStationTile(t) || AIRail.IsRailTile(t)) continue;
        local industry = AIIndustry.GetIndustryID(t);
        if (AIIndustry.IsValidIndustry(industry)) continue;
        local value = wantProduction
            ? AITile.GetCargoProduction(t, cargo, 1, 1, coverage)
            : AITile.GetCargoAcceptance(t, cargo, 1, 1, coverage);
        if (wantProduction ? (value > 0) : (value >= 8)) return true;
      }
    }
  }
  return false;
}

/* C60 : Rend true si la tolerance municipale est permissive (difficulty.town_council_tolerance == 0).
 * Sous ce reglage de partie, OpenTTD autorise toujours la construction de gares et d'infrastructures
 * independamment de la note de la compagnie. */
function OpexTownCouncilTolerancePermissive()
{
  if (AIGameSettings.IsValid("difficulty.town_council_tolerance")) {
    return AIGameSettings.GetValue("difficulty.town_council_tolerance") == 0;
  }
  return false;
}

/* C60 : Extrait de facon robuste les IDs de ville aux deux extremites d'un candidat ou projet.
 * 1. Lit srcTown/dstTown depuis la charge utile ou le candidat direct (couvre la route,
 *    le rail pax, et le fret a destination/origine urbaine).
 * 2. Pour les liaisons passager, convertit les tuiles via AITile.GetClosestTown si non renseigne.
 * Rend { srcTown = ..., dstTown = ... } avec -1 pour les extremites non urbaines. */
function OpexGetCandidateTownEndpoints(candidate)
{
  local res = { srcTown = -1, dstTown = -1 };
  if (candidate == null) return res;

  local cand = ("payload" in candidate && candidate.payload != null) ? candidate.payload : candidate;

  if (("srcTown" in cand) && cand.srcTown >= 0) res.srcTown = cand.srcTown;
  if (("dstTown" in cand) && cand.dstTown >= 0) res.dstTown = cand.dstTown;

  local isPax = (("kind" in candidate) && candidate.kind == "pax") ||
                (("kind" in cand) && cand.kind == "pax");

  if (isPax) {
    if (res.srcTown < 0) {
      local sTile = ("src" in candidate) ? candidate.src : (("src" in cand) ? cand.src : -1);
      if (AIMap.IsValidTile(sTile)) res.srcTown = AITile.GetClosestTown(sTile);
    }
    if (res.dstTown < 0) {
      local dTile = ("dst" in candidate) ? candidate.dst : (("dst" in cand) ? cand.dst : -1);
      if (AIMap.IsValidTile(dTile)) res.dstTown = AITile.GetClosestTown(dTile);
    }
  }

  return res;
}

/* PUB-04 : implementation independante du contrat municipal (2026-11-19).
 * La tolerance permissive autorise immediatement la station.
 * Sinon, refuser une ville invalide ou une note trop basse,
 * en conservant l'autorisation explicite de la valeur NONE. */
function OpexTownRatingAllowStation(townId)
{
  if (OpexTownCouncilTolerancePermissive()) {
    return true;
  }

  if (!AITown.IsValidTown(townId)) {
    return false;
  }

  local councilRating = AITown.GetRating(townId, AICompany.COMPANY_SELF);
  if (councilRating == AITown.TOWN_RATING_NONE) {
    return true;
  }
  if (councilRating <= AITown.TOWN_RATING_VERY_POOR) {
    return false;
  }
  return true;
}

/* C60 : Sonde d'observation d'exposition aux notes municipales. */
function OpexObserveTownRatingExposure(mode, phase, townId)
{
  if (!AITown.IsValidTown(townId)) return true;
  local rating = AITown.GetRating(townId, AICompany.COMPANY_SELF);
  /* La sonde doit mesurer exactement le predicat comportemental. En particulier,
   * town_council_tolerance=0 rend la construction permissive quelle que soit la note :
   * compter alors VERY_POOR/APPALLING comme des refus cree une fausse exposition C60. */
  local allowed = OpexTownRatingAllowStation(townId);

  if (LEDGER_TOWN_RATING_EXPOSURE != null) {
    LEDGER_TOWN_RATING_EXPOSURE.checks++;
    if (rating == AITown.TOWN_RATING_NONE) LEDGER_TOWN_RATING_EXPOSURE.none++;
    else if (rating == AITown.TOWN_RATING_APPALLING) LEDGER_TOWN_RATING_EXPOSURE.appalling++;
    else if (rating == AITown.TOWN_RATING_VERY_POOR) LEDGER_TOWN_RATING_EXPOSURE.very_poor++;
    else LEDGER_TOWN_RATING_EXPOSURE.ok++;

    if (mode in LEDGER_TOWN_RATING_EXPOSURE.by_mode) {
      LEDGER_TOWN_RATING_EXPOSURE.by_mode[mode].checks++;
      if (!allowed) LEDGER_TOWN_RATING_EXPOSURE.by_mode[mode].refused++;
    }
  }

  if (!allowed || (DECISION_LOG && rating != AITown.TOWN_RATING_NONE)) {
    local rName = (rating == AITown.TOWN_RATING_NONE) ? "none"
                : ((rating == AITown.TOWN_RATING_APPALLING) ? "appalling"
                : ((rating == AITown.TOWN_RATING_VERY_POOR) ? "very_poor"
                : ((rating == AITown.TOWN_RATING_POOR) ? "poor"
                : ((rating == AITown.TOWN_RATING_MEDIOCRE) ? "mediocre"
                : ((rating == AITown.TOWN_RATING_GOOD) ? "good"
                : ((rating == AITown.TOWN_RATING_VERY_GOOD) ? "very_good"
                : ((rating == AITown.TOWN_RATING_EXCELLENT) ? "excellent"
                : "outstanding")))))));
    OpexDecide("TOWN_RATING_EXPOSURE", "mode=" + mode + " phase=" + phase + " town=" + townId + " rating=" + rating + " rating_name=" + rName + " allow=" + (allowed ? 1 : 0));
  }

  return allowed;
}

// Existing V233L long-GOOD tariff window, in Manhattan tiles, used at admission and build.
const LONG_GOODS_DISTANCE_MIN = 150;
const LONG_GOODS_DISTANCE_MAX = 300;

function OpexMakeCandidate(catalog, kind, cargo, srcTile, dstTile, monthly, originServed, stats, isTransformer = false, profile = null, cruiseCache = null, secondary = null, longGood = false)
{
  if (monthly <= 0) {
    stats.noMonthly++;
    return null;
  }
  local distance = AIMap.DistanceManhattan(srcTile, dstTile);
  local bounds = OpexCatalogBounds(catalog);
  if (longGood) {
    if (distance < LONG_GOODS_DISTANCE_MIN || distance > LONG_GOODS_DISTANCE_MAX) { stats.distanceLong++; return null; }
  } else if (kind == "pax") {
    if (distance < bounds.railMin) {
      stats.distanceShort++;
      return null;
    }
    if (distance > bounds.railMax) {
      stats.distanceLong++;
      return null;
    }
  } else {
    local freightCap = (RAIL_LATE_RELAX_YEARS > 0
        && RAIL_LATE_RELAX_TRIGGERED
        && RAIL_LATE_RELAX_MAX_DIST > bounds.railMax) ? RAIL_LATE_RELAX_MAX_DIST : bounds.railMax;
    if (distance > freightCap) {
      stats.distanceLong++;
      return null;
    }
  }
  local iterations = OpexRailIterations(distance);
  /* Source seulement, et seulement si origin_sitable = 1. Les 7 a 15 SITEA mesures etaient
   * tous du fret a nCargo=0 cote A. Filtrer aussi le puits enlevait des paires urbaines encore
   * constructibles. A 0, le classement est celui d'avant le filtre (SITEA reste possible).
   *
   * MEMO (2026-09-09) : le predicat ne depend que de (srcTile, cargo), jamais de dstTile. Dans
   * la boucle de paires, srcTile est invariant sur toute la liste de voisins d'une meme ville
   * source : sans memo, le balayage en anneaux (jusqu'a ~225 tuiles, un appel natif chacune)
   * etait refait une fois PAR PAIRE au lieu d'une fois par source. Table videe a chaque
   * OpexBuildCandidates -- aucune donnee stale possible : une gare ou un rail bati pres de la
   * source change le resultat, et la generation suivante le recalcule.
   * Cle entiere plutot que chaine : NUM_CARGO <= 64 dans OpenTTD, donc srcTile * 64 + cargo est
   * injectif, et evite de construire une chaine a chaque paire (ce qui aurait coute presque
   * aussi cher que le cas ou le predicat repond des le premier anneau).
   * [!] profile.paxSitableCalls compte desormais les CALCULS reels, pas les invocations : c'est
   * ce qu'on veut mesurer, mais ce n'est plus comparable aux releves anterieurs au memo.
   *
   * MESURE (2026-09-09, 3 graines x 2 ans, 256x256, c41_rail_pax_candidate_profile=1) :
   * graine 42 865 calculs pour 4 298 appels (5,0x), graine 100 920 pour 4 398 (4,8x),
   * graine 7 1 148 pour 6 197 (5,4x) -- ~100 opcodes par calcul reel. Le facteur de
   * reutilisation est borne par le nombre de voisins a portee d'une ville source : il vaut
   * ~5 sur 256x256 et croit avec la taille de carte, donc le gain est le plus grand la ou il
   * sert le plus (C46, cartes 1024x1024). */
  local sitable = true;
  local sitableKey = srcTile * 64 + cargo;
  if (sitableKey in ::OpexSitableCache) {
    sitable = ::OpexSitableCache[sitableKey];
  } else {
    local sitableMark = profile != null ? OpexOpsMeasureBegin() : null;
    sitable = OpexRailOriginSitable(srcTile, cargo, catalog.railCoverage, true);
    if (profile != null) {
      profile.paxSitableOps += OpexOpsMeasureEnd(sitableMark);
      profile.paxSitableCalls++;
    }
    ::OpexSitableCache[sitableKey] <- sitable;
  }
  if (!sitable) {
    stats.unsitable++;
    return null;
  }

  if (kind == "pax") {
    monthly = OpexCatchmentScaleDemand(srcTile, dstTile, cargo, monthly);
    if (secondary != null)
      secondary = { cargo = secondary.cargo,
                    monthly = OpexCatchmentScaleDemand(srcTile, dstTile, secondary.cargo, secondary.monthly) };
    if (monthly <= 0) {
      stats.noMonthly++;
      return null;
    }
  }
  local economicsMark = profile != null ? OpexOpsMeasureBegin() : null;
  /* C41.33 donne le total ; C41.34 le republie avec ses sous-phases afin que les sorties
   * precoces de OpexLineEconomics restent visibles comme reliquat de preparation. */
  local freightEconomicsMark = (profile != null && kind == "freight" && (PROFILE_RAIL_FREIGHT_ECON || PROFILE_RAIL_FREIGHT_ECON_DETAIL || PROFILE_RAIL_FREIGHT_ECON_SETUP || PROFILE_RAIL_FREIGHT_CONSIST)) ? OpexOpsMeasureBegin() : null;
  local economics = OpexLineEconomics(catalog, cargo, distance, monthly, kind, 0, null, profile, cruiseCache,
                                      null, null, secondary, longGood);
  if (profile != null) {
    profile.paxEconomicsOps += OpexOpsMeasureEnd(economicsMark);
    profile.paxEconomicsCalls++;
  }
  if (freightEconomicsMark != null) {
    profile.freightEconomicsOps += OpexOpsMeasureEnd(freightEconomicsMark);
    profile.freightEconomicsCalls++;
  }
  if (EQUIPMENT_ROI_PROBE) {
    local m3Candidate = { cargo = cargo, distance = distance, monthly = monthly, kind = kind };
    OpexProbeRailEquipmentRoi(catalog, m3Candidate, 0, null, economics, "pre_admission");
  }
  if (economics == null) {
    stats.economicsUnavailable++;
    return null;
  }
  /* Un candidat dont le profit annuel attendu est negatif ne merite aucun opcode.
   * L'ancienne famille pax_near (PAX_NEAR fige a false) n'admet plus rien. */
  if (economics.profitAnnual <= 0) {
    stats.profitNonPositive++;
    if (ESTIMATOR_SCORES_PROBE) OpexEstProbeNoteReject("profit", kind, srcTile, dstTile, monthly, economics);
    return null;
  }

  local opcodeRatio = (economics.profitAnnual * 1000) / iterations;
  /* MIN_RATIO reste une mesure et le cout d'opportunite terminal du pathfinder, mais il ne peut
   * plus eliminer un mode AVANT l'arbitrage par couple O/D. La contrainte d'opcodes est appliquee
   * apres la contrainte de capital dans projects.nut. */
  local minRatio = (kind == "freight") ? RAIL_FREIGHT_MIN_OPCODE_RATIO : MIN_RATIO;
  local isLowRatio = (opcodeRatio < minRatio);
  if (isLowRatio) {
    stats.ratioTooLow++;
    if (ESTIMATOR_SCORES_PROBE) OpexEstProbeNoteReject("ratio", kind, srcTile, dstTile, monthly, economics);
    return null;
  }

  /* Score composite : priorise le fort ROI et le retour sur investissement rapide (cash turnover).
   * Une rotation rapide (oneWayDays court) reinjecte du cash rapidement pour financer les lignes suivantes. */
  local turnoverBonus = 100;
  if (economics.oneWayDays <= 12) turnoverBonus = 130;
  else if (economics.oneWayDays <= 25) turnoverBonus = 115;
  else if (economics.oneWayDays <= 45) turnoverBonus = 100;
  else turnoverBonus = 60;
  /* C32 : un forfait n'est pas une estimation. Le monopole (+40 %) et la chaine (+35 %) deplacaient
   * le classement sans rien predire, et C27 avait deja du les sortir du numerateur de densite parce
   * qu'ils faussaient un diagnostic entier. Tous les modes concourent desormais
   * sur leur ROI estime. */
  local freightBonus = 100;
  local adjustedRoi = (((economics.roi * turnoverBonus) / 100) * freightBonus) / 100;
  /* magic_fix bit 8 : le poids 15 (GBP de capital par iteration d'A*) n'a pas de derivation ;
   * les candidats RAIL sont alors tronques sur la cle du portefeuille (OpexTopKPortfolio) et
   * ratio redevient la seule mesure profit / iterations. */
  local ratio = (MAGIC_FIX & 8) != 0 ? opcodeRatio : opcodeRatio + (adjustedRoi * 15);
  local effectiveRoi = (economics.roi * freightBonus) / 100;

  stats.accepted++;
  local candidate = {
    mode = "rail",
    kind = kind,            // "pax" ou "freight"
    cargo = cargo,
    /* Vrai quand UNE des deux extremites reutilise une origine deja desservie ; le champ
     * alimente le cout de tension fonciere (une seule origine libre consommee). */
    originServed = originServed,
    src = srcTile,
    dst = dstTile,
    distance = distance,
    monthly = monthly,
    trains = economics.trains,
    wagons = economics.wagons,
    perTrain = economics.perTrain,
    platformLength = economics.platformLength,
    loco = economics.loco,
    effectiveSpeed = economics.effectiveSpeed,
    tripsPerMonth = economics.tripsPerMonth,
    headwayDays = economics.headwayDays,
    stationRating = economics.stationRating,
    offered = economics.offered,
    monthlyCapacity = economics.monthlyCapacity,
    trainsForHeadway = economics.trainsForHeadway,
    trainsForVolume = economics.trainsForVolume,
    carried = economics.carried,
    capital = economics.capital,
    vehicleCost = economics.vehicleCost,
    immobilise = ("immobilise" in economics) ? economics.immobilise : 0,
    roi = effectiveRoi,
    /* B6 diagnostic : le bonus de rotation agit sur ratio/TopK en amont, pas sur ce roi. */
    turnoverBonus = turnoverBonus,
    freightBonus = freightBonus,
    isTransformer = isTransformer,
    profitAnnual = economics.profitAnnual,
    /* Detail du calcul, garde pour l'instrumentation predit-vs-reel (cf. main.nut). */
    revenueAnnual = economics.revenueAnnual,
    runningAnnual = economics.runningAnnual,
    amortAnnual = economics.amortAnnual,
    oneWayDays = economics.oneWayDays,
    iterations = iterations,
    ratio = ratio,
    opcodeRatio = opcodeRatio,
    isLowRatio = isLowRatio,
  };
  /* V163 : le second cargo n'est garde que s'il a trouve place dans la rame. */
  if (("wagons2" in economics) && economics.wagons2 > 0) {
    candidate.cargo2 <- economics.cargo2;
    candidate.monthly2 <- economics.monthly2;
    candidate.wagons2 <- economics.wagons2;
    candidate.perTrain2 <- economics.perTrain2;
    candidate.carried2 <- economics.carried2;
    candidate.revenue2 <- economics.revenue2;
  }
  return candidate;
}

/* Ne garder que les K meilleurs, sans trier les autres.
 *
 * Mesure du 2026-08-28 : trier les 687 candidats coutait 96 803 opcodes, soit 56 % du cout annuel
 * total de l'IA -- alors qu'on ne consomme jamais que la tete du classement. Contrairement au
 * catalogue (ou la mesure a REFUTE l'optimisation), ici elle la justifie. */
function OpexTopK(all, k)
{
  if ((MAGIC_FIX & 8) != 0) return OpexTopKPortfolio(all, k);
  local best = [];
  local floor = 0;      // ratio minimal present dans best, une fois best plein
  foreach (candidate in all) {
    if (best.len() >= k && candidate.ratio <= floor) continue;
    local pos = best.len();
    while (pos > 0 && best[pos - 1].ratio < candidate.ratio) pos--;
    best.insert(pos, candidate);
    if (best.len() > k) best.pop();
    if (best.len() >= k) floor = best[best.len() - 1].ratio;
  }
  return best;
}

/* magic_fix bit 8 : cle de troncature d'un candidat RAIL = cle de classement du portefeuille
 * (projects_selection.nut, fundScore) : profit calibre / max(capital de decision, K_dec).
 * Memes fonctions que la selection (OpexCalibratedProfit, OpexEstimFinanceCapital,
 * OpexEstimRailScoreCapital, OpexProjectScore), appliquees aux champs que
 * OpexProjectFromCandidate recopie tels quels du candidat (mode, capital, distance,
 * profitAnnual, revenueAnnual, immobilise, capitalIsActual). Une troncature sur cette cle ne
 * peut pas ecarter un candidat que la selection aurait classe parmi les k premiers au meme
 * K_dec ; aucun poids entre profit par iteration et ROI. Hors RAIL : ratio inchange. */
function OpexCandidatePortfolioKey(candidate, kDec)
{
  /* Garde de conversion d'OpexProjectFromCandidate, avant immobilise et plancher K_dec. */
  if (candidate.profitAnnual <= 0 || candidate.revenueAnnual <= 0 || candidate.capital <= 0)
    return null;
  local immobilise = (("immobilise" in candidate) && candidate.immobilise > 0)
      ? candidate.immobilise : 0;
  local capital = OpexEstimFinanceCapital("rail", candidate.capital, candidate.distance,
      ("capitalIsActual" in candidate) && candidate.capitalIsActual, immobilise);
  capital = OpexEstimRailScoreCapital(candidate, capital);
  return OpexProjectScore(OpexCalibratedProfit(candidate), kDec > capital ? kDec : capital);
}

/* Insertion stable, avec departage par la recette annuelle a score egal entre rails.
 * K_dec : valeur du jour (OpexC69CachedKDec), lue une fois par appel et
 * seulement si la liste contient un candidat RAIL. */
function OpexTopKPortfolio(all, k)
{
  local best = [];
  local keys = [];
  local kDec = null;
  foreach (candidate in all) {
    local key = candidate.ratio;
    local rail = ("mode" in candidate) && candidate.mode == "rail";
    if (rail) {
      if (kDec == null) kDec = OpexGetCachedDiscountFactor();
      key = OpexCandidatePortfolioKey(candidate, kDec);
      if (key == null) continue;
    }
    local pos = best.len();
    while (pos > 0) {
      local priorKey = keys[pos - 1];
      if (priorKey > key) break;
      if (priorKey == key) {
        local prior = best[pos - 1];
        if (!rail || !("mode" in prior) || prior.mode != "rail"
            || OpexKeepPriorRevenue(prior.revenueAnnual, candidate.revenueAnnual)) break;
      }
      pos--;
    }
    if (pos >= k) continue;
    best.insert(pos, candidate);
    keys.insert(pos, key);
    if (best.len() > k) { best.pop(); keys.pop(); }
  }
  return best;
}

/* Exclusion a la GENERATION plutot qu'au FILTRAGE (2026-08-28). Mesure sur graine 42/20 ans
 * (results/opex_full_campaign_20y.json) : les stalles restants de la campagne sont 20/20 candidats du
 * TOP_K rejetes par _tooClose (main.nut) pour la MEME raison -- une origine deja desservie, jamais
 * une proximite physique (near=20/far=0 a chaque annee bloquee). Le classement n'a alors aucune
 * chance de contenir un candidat constructible : TOP_K entier gaspille sur des origines mortes.
 * Exclure ici, avant OpexMakeCandidate, libere le TOP_K pour des candidats reellement
 * constructibles et evite le calcul economique (OpexLineEconomics) sur un candidat deja perdu.
 * Duplique deliberement le test ORIGIN_SEPARATION de _tooClose (meme rayon, meme regle "un seul
 * raccordement par origine") plutot que de changer sa signature : ORIGIN_SEPARATION reste une
 * const globale definie dans main.nut, visible ici car require()d avant toute execution (les
 * fonctions de ce fichier ne s'executent qu'apres que main.nut a fini de se charger).
 *
 * ATTENTION, cette exclusion a ete RAMENEE a son noyau le 2026-08-29 : elle ne vaut plus que pour
 * les paires dont les DEUX extremites sont servies. Une seule extremite servie passe desormais et
 * doit etre recuperee par un quai joint -- voir OpexOriginService plus bas, qui remplace l'appel
 * direct a OpexOriginServed dans les deux generateurs. _tooClose redevient l'autorite sur les deux
 * tests, MIN_SEPARATION comme identite d'origine.
 *
 * `includeRoad` (2026-08-29) : les lignes ROUTIERES vivent dans le meme tableau _lines que le rail
 * (pour etre rapportees et mises au rebut par le meme code), mais elles ne doivent PAS verrouiller
 * une ville pour une liaison rail interurbaine -- une desserte de bus sur 12 tuiles n'epuise pas
 * une ville, et le rail vaut bien davantage par ligne. Les generateurs rail passent donc false, et
 * seul le generateur routier passe true : lui doit s'exclure du rail ET de ses propres lignes,
 * sans quoi il rebatirait chaque annee la meme paire. */
function OpexOriginServed(lines, tile, includeRoad)
{
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail" && (!includeRoad || line.mode != "road")) continue;
    if (AIMap.DistanceManhattan(tile, line.originA) < ORIGIN_SEPARATION) return true;
    if (AIMap.DistanceManhattan(tile, line.originB) < ORIGIN_SEPARATION) return true;
  }
  return false;
}

/* Lot O 09. Pendant une generation synchrone les lignes sont immuables (C41.44).
 * Indexer les references, jamais les StationID : une lecture de station garde sa
 * place, y compris si la VM a suspendu. A distance stricte < 1, seule la tuile
 * elle-meme convient. Sinon |dx| < separation est une condition necessaire.
 * Les deux predicats d'origine tranchent toujours dans l'ordre ligne puis A/B. */
function OpexOriginBuckets(lines)
{
  local buckets = {};
  local radius = ORIGIN_SEPARATION - 1;
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail" && line.mode != "road") continue;
    if (!("originA" in line) || !("originB" in line)) return null;
    local first = null;
    foreach (tile in [line.originA, line.originB]) {
      if (typeof tile != "integer" || !AIMap.IsValidTile(tile)) return null;
      local x = radius == 0 ? tile : AIMap.GetTileX(tile);
      for (local key = x - radius; key <= x + radius; key++) {
        if (first != null && abs(key - first) <= radius) continue;
        if (!(key in buckets)) buckets.rawset(key, [line]);
        else buckets[key].append(line);
      }
      first = x;
    }
  }
  return { lines = lines, buckets = buckets, exact = radius == 0 };
}

function OpexOriginSubset(lines, tile)
{
  local pass = OPEX_ORIGIN_PASS;
  if (pass == null || pass.lines != lines || !AIMap.IsValidTile(tile)) return lines;
  local key = pass.exact ? tile : AIMap.GetTileX(tile);
  return key in pass.buckets ? pass.buckets[key] : [];
}

function OpexOriginServedIndexed(lines, tile, includeRoad)
{
  return OpexOriginServedScan(OpexOriginSubset(lines, tile), tile, includeRoad);
}

function OpexOriginServiceIndexed(lines, tile)
{
  return OpexOriginServiceScan(OpexOriginSubset(lines, tile), tile);
}

function OpexBuildCandidatesIndexed(catalog, budget, lines, abandonedPairs = null, profile = null,
    paxProfile = null, paxCandidateProfile = null, paxCruiseCache = null, freightCruiseCache = null,
    generatePax = true, generateFreight = true, paxBand = PAX_BAND_ALL, freightCargo = null,
    targetKind = null, targetId = -1)
{
  local previous = OPEX_ORIGIN_PASS;
  local result = null;
  try {
    ::OPEX_ORIGIN_PASS = MODE_RAIL && CANDIDATE_SLICES_MODE <= 0 && lines != null
        && (generatePax || generateFreight) ? OpexOriginBuckets(lines) : null;
    result = OpexBuildCandidatesBeforeIndexed(catalog, budget, lines, abandonedPairs, profile,
        paxProfile, paxCandidateProfile, paxCruiseCache, freightCruiseCache,
        generatePax, generateFreight, paxBand, freightCargo, targetKind, targetId);
  } catch (error) {
    ::OPEX_ORIGIN_PASS = previous;
    throw error;
  }
  ::OPEX_ORIGIN_PASS = previous;
  return result;
}

function OpexInstallOriginIndex()
{
  ::OpexOriginServedScan <- OpexOriginServed;
  ::OpexOriginServiceScan <- OpexOriginService;
  ::OpexBuildCandidatesBeforeIndexed <- OpexBuildCandidates;
  ::OpexOriginServed = OpexOriginServedIndexed;
  ::OpexOriginService = OpexOriginServiceIndexed;
  ::OpexBuildCandidates = OpexBuildCandidatesIndexed;
}

/* C41.18 : index spatial exact de la meme predicate que OpexOriginServed(..., true).
 * ORIGIN_SEPARATION = 3 est petit : materialiser son losange de rayon 2 pour chaque extremite
 * economise les appels DistanceManhattan repetees sur toutes les villes et industries. Ce helper
 * est volontairement local au fret route ; rail et controles de construction gardent
 * l'autorite historique OpexOriginServed. */
function OpexRoadFreightServedIndex(lines, cargoFilter = null)
{
  local served = {};
  local width = AIMap.GetMapSizeX();
  local height = AIMap.GetMapSizeY();
  local radius = ORIGIN_SEPARATION - 1;
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail" && line.mode != "road") continue;
    /* ROAD100-22 : une gare COAL n'epuise ni WOOD ni IORE. Une ligne
     * legacy sans cargo reste conservativement bloquante. */
    if (cargoFilter != null && ("cargo" in line) && line.cargo != cargoFilter) continue;
    /* Opt-in airport passenger feeders (including incomplete recovery
     * tickets) are NOT freight services. Their airport/town anchors must
     * never reserve freight origins in PO01C's shared spatial index. */
    if (("purpose" in line) && (
        line.purpose == "airport_feeder"
        || line.purpose == "city_feeder"
        || line.purpose == "airport_feeder_recovery"
        || line.purpose == "airport_rail_feeder"
        || line.purpose == "airport_rail_feeder_recovery")) continue;
    local origins = [line.originA, line.originB];
    foreach (origin in origins) {
      local ox = AIMap.GetTileX(origin);
      local oy = AIMap.GetTileY(origin);
      for (local dx = -radius; dx <= radius; dx++) {
        local x = ox + dx;
        if (x < 0 || x >= width) continue;
        local dyLimit = radius - abs(dx);
        for (local dy = -dyLimit; dy <= dyLimit; dy++) {
          local y = oy + dy;
          if (y < 0 || y >= height) continue;
          served.rawset(AIMap.GetTileIndex(x, y), true);
        }
      }
    }
  }
  return served;
}

/* C41.20 : les villes qui n'acceptent pas une unite pleine ne pourront jamais devenir un puits
 * fret. La liste est construite une fois par cargo et garde l'ordre croissant historique des
 * villes ; la boucle source->ville conserve donc l'ordre de tous les candidats admissibles. */
function OpexRoadFreightAcceptedTowns(towns, servedTown, cargo, truckCoverage)
{
  local accepted = [];
  for (local t = 0; t < towns.len(); t++) {
    if (servedTown[t]) continue;
    local acceptance = AITile.GetCargoAcceptance(towns[t].tile, cargo, 1, 1, truckCoverage);
    if (acceptance >= ROAD_ACCEPTANCE_FULL_UNIT) accepted.append(t);
  }
  return accepted;
}

/* Etat d'une origine face aux lignes RAIL deja baties. Rend null si elle est libre, sinon la ligne
 * qui la sert et l'extremite concernee -- ou une table dont `blocked` est vrai quand plusieurs
 * gares DISTINCTES la servent. Les lignes non ferroviaires sont ignorees. */
function OpexOriginService(lines, tile)
{
  local found = null;
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    foreach (lineEnd in ["A", "B"]) {
      local originTile = lineEnd == "A" ? line.originA : line.originB;
      if (AIMap.DistanceManhattan(tile, originTile) >= ORIGIN_SEPARATION) continue;
      local stationId = OpexLineStationId(line, lineEnd);
      local service = { line = line, lineEnd = lineEnd, stationId = stationId, blocked = false };
      if (found == null) {
        found = service;
      } else if (found.stationId != stationId) {
        return { line = null, lineEnd = "", stationId = -1, blocked = true };
      }
    }
  }
  return found;
}

/* Source par cargo : une extremite de ligne rail libere-t-elle la source pour `cargo` ?
 * Seule une ligne FRET (kind freight, cargo connu) libere : son bout B livre, son bout A charge
 * un autre cargo. Voyageurs, feeders et lignes heritees sans cargo restent bloquants. */
function OpexOriginCargoRelease(line, lineEnd, cargo)
{
  if (!("kind" in line) || line.kind != "freight" || !("cargo" in line)) return null;
  if (lineEnd == "B") return "delivery_end";
  if (line.cargo == cargo || (("cargo2" in line) && line.cargo2 == cargo)) return null;
  return "other_cargo";
}

/* Meme balayage que OpexOriginService : la source n'est liberee que si TOUTES les extremites
 * rail a moins de ORIGIN_SEPARATION la liberent (plusieurs gares dont une charge `cargo`
 * restent bloquantes). Rend la cause, ou null. */
function OpexOriginCargoWhy(lines, tile, cargo)
{
  local why = null;
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    foreach (lineEnd in ["A", "B"]) {
      local originTile = lineEnd == "A" ? line.originA : line.originB;
      if (AIMap.DistanceManhattan(tile, originTile) >= ORIGIN_SEPARATION) continue;
      local release = OpexOriginCargoRelease(line, lineEnd, cargo);
      if (release == null) return null;
      if (why == null || release == "delivery_end") why = release;
    }
  }
  if (why != null && DECISION_LOG)
    OpexDecide("ORIGIN_CARGO_KEEP", "src=" + tile + " cargo=" + cargo + " why=" + why);
  return why;
}

/* Exemption de _tooClose / _tryAttachSharedDest : entree A d'un candidat marque, extremite
 * liberee de SA source seulement. Les autres gares a moins de MIN_SEPARATION restent controlees. */
function OpexOriginCargoExempt(candidate, line, lineEnd, entryName)
{
  if (entryName != "A" || !("originCargoKeep" in candidate)) return false;
  local originTile = lineEnd == "A" ? line.originA : line.originB;
  if (AIMap.DistanceManhattan(candidate.src, originTile) >= ORIGIN_SEPARATION) return false;
  return OpexOriginCargoRelease(line, lineEnd, candidate.cargo) != null;
}

/* Biens courts : une ville plus proche que V233L_DISTANCE_MIN,
 * offerte a une usine suivie par V233L comme une paire de biens ordinaire. railMin reste
 * controle par OpexMakeCandidate ; la destination suit la regle ordinaire. */
function OpexOriginCargoShortGood(catalog, lines, out, stats, abandonedPairs, profile, cruiseCache,
                                  cargo, source, monthly, town, townServiceCache, why)
{
  local dist = AIMap.DistanceManhattan(source.tile, town.tile);
  if (dist >= LONG_GOODS_DISTANCE_MIN || monthly <= 0) return;
  if (abandonedPairs != null && ("freight|" + cargo + "|" + source.id + "|t" + town.id) in abandonedPairs) return;
  stats.pairsTotal++;
  local st = null;
  if (town.id in townServiceCache) st = townServiceCache[town.id];
  else {
    st = OpexOriginService(lines, town.tile);
    townServiceCache[town.id] <- st;
  }
  if (st != null) { stats.pairsOriginServed++; return; }
  local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile, town.tile, monthly,
                                      false, stats, false, profile, cruiseCache, null);
  if (candidate == null) return;
  candidate.dstTown <- town.id;
  candidate.originCargoKeep <- why;
  candidate.originCargoShort <- true;
  if (DECISION_LOG) OpexDecide("ORIGIN_CARGO_SHORT_GOOD", "src=" + source.tile + " town=" + town.id
      + " dist=" + dist + " cargo=" + cargo + " profit=" + candidate.profitAnnual);
  out.append(candidate);
}

/* Part de la production TOTALE d'une ville qui tombe dans le rayon de couverture d'UNE gare.
 * CALIBRE le 2026-08-28 (meme mesure que STATION_RATING_PCT ci-dessus) : en isolant le facteur
 * note de gare (mesure separement via AIStation.GetCargoRating), le residu -- production reelle
 * ayant atteint la gare divisee par AITown.GetLastMonthProduction -- vaut 8 a 37 % selon la
 * ligne, moyenne 22 % sur 9 lignes pax reelles. C'etait le biais deja signale, non calibre, dans
 * le commentaire precedent : AITown.GetLastMonthProduction porte sur la ville ENTIERE, une gare
 * n'en couvre qu'un rayon local. Domine le gap x10 predit/reel bien plus que STATION_RATING_PCT
 * (~1,4x seulement) : voir results/opex_predict_vs_actual.json.
 * Ne s'applique QU'aux paires de villes : une industrie produit depuis une seule tuile, elle n'a
 * pas cette dilution geometrique -- non mesure ici, donc non touche. */
const TOWN_CATCHMENT_SHARE_PCT = 22;

/* Terme lineaire par habitant du mois economique courant. OpenTTD 15.3 :
 * town.h:115 et town_cmd.cpp:586-590,658-660 : un bit par 8 habitants
 * (arrondi par maison inconnu du catalogue), une chance sur deux par bit.
 * landscape.cpp:89-90 : 256 ticks par visite, une visite sur quatre tire.
 * timer_game_tick.h:75 : 74 ticks par jour. Pour un facteur non entier,
 * economy_func.h:90-96 arrondit chaque tirage avant de sommer la ville. */
function OpexBinomialTownPaxRate()
{
  if (AIGameSettings.GetValue("economy.town_cargogen_mode") != 1) return null;
  local scale = AIGameSettings.GetValue("economy.town_cargo_scale");
  if (scale <= 0 || scale % 100 != 0) return null;
  local monthTicks = OpexRailGrowMonthDays(AIDate.GetCurrentDate()) * 74;
  return monthTicks.tofloat() * (scale / 100) / (256 * 4 * 8 * 2);
}

/* Paires de villes pour les passagers. */
function OpexPaxCandidates(catalog, lines, out, stats, abandonedPairs = null, profile = null, candidateProfile = null, cruiseCache = null, paxBand = PAX_BAND_ALL, targetKind = null, targetId = -1)
{
  local cargo = catalog.paxCargo;
  if (cargo < 0) return;
  if (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons)) return;
  /* V275 bit 4 retire le 24/10 (decision utilisateur) : plus d'attente du rail voyageurs ; les priorites passent par la calibration. */
  local towns = catalog.towns;
  local n = towns.len();
  local produced = [];
  local served = [];
  /* V275 bit 1 : villes ou nous avons deja un aeroport. Le rail y partagerait les memes
   * maisons que nos avions (V216 : 84 % du deficit rail voyageurs vient de nos modes). */
  local airTowns = null;
  if (RAIL_PAX_ARBITRAGE_MASK & 1) {
    airTowns = {};
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("scrapping" in line) && line.scrapping) continue;
      airTowns.rawset(line.originA, true);
      airTowns.rawset(line.originB, true);
    }
  }
  local preparationMark = profile != null ? OpexOpsMeasureBegin() : null;
  local paxRate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
  for (local i = 0; i < n; i++) {
    local p = AITown.GetLastMonthProduction(towns[i].id, cargo);
    /* Repli pop * 22 % herite ; distinct du captage TOWN_CATCHMENT_SHARE_PCT.
     * Sous magic_fix bit 1, paxRate derive du moteur le remplace si disponible. */
    if (p <= 0 && towns[i].pop > 0)
      p = paxRate != null ? (towns[i].pop * paxRate).tointeger() : (towns[i].pop * 22) / 100;
    if (!OpexOriginServed(lines, towns[i].tile, true))
      p = OpexEstimRivalAvailableMonthly(p,
          AITown.GetLastMonthTransportedPercentage(towns[i].id, cargo));
    produced.append(p);
    local service = OpexOriginService(lines, towns[i].tile);
    served.append(service);
    if (service != null) stats.townsServed++; else stats.townsUnserved++;
  }
  local hasMail = RAIL_PAX_WITH_MAIL && catalog.mailCargo >= 0 && (catalog.mailCargo in catalog.wagonByCargo);
  local mailProduced = null;
  if (hasMail) {
    mailProduced = [];
    for (local i = 0; i < n; i++) {
      local mp = AITown.GetLastMonthProduction(towns[i].id, catalog.mailCargo);
      if (mp < 0) mp = 0;
      if (!OpexOriginServed(lines, towns[i].tile, true))
        mp = OpexEstimRivalAvailableMonthly(mp,
            AITown.GetLastMonthTransportedPercentage(towns[i].id, catalog.mailCargo));
      mailProduced.append(mp);
    }
  }
  if (profile != null) profile.paxPreparationOps += OpexOpsMeasureEnd(preparationMark);
  local pairTotalMark = profile != null ? OpexOpsMeasureBegin() : null;
  local bounds = OpexCatalogBounds(catalog);
  local cellSize = bounds.railMax;
  if (cellSize < 1) cellSize = 1;
  local grid = OpexSpatialGrid();
  grid.Build(towns, cellSize);
  for (local a = 0; a < n; a++) {
    local neighbors = grid.GetCandidatesFor(a);
    foreach (b in neighbors) {
      if (targetKind == "town" && targetId >= 0
          && towns[a].id != targetId && towns[b].id != targetId) continue;
      local pairDistance = AIMap.DistanceManhattan(towns[a].tile, towns[b].tile);
      if (!OpexRailPaxPairInBand(bounds, pairDistance, paxBand)) continue;
      if (PROBE_TOWN_RATING_EXPOSURE) {
        OpexObserveTownRatingExposure("rail", "candidate_gen", towns[a].id);
        OpexObserveTownRatingExposure("rail", "candidate_gen", towns[b].id);
      }
      if (abandonedPairs != null) {
        local tA = towns[a].id;
        local tB = towns[b].id;
        if (tA > tB) { local swap = tA; tA = tB; tB = swap; }
        local pairKey = "pax|" + cargo + "|" + tA + "|" + tB;
        if (pairKey in abandonedPairs) continue;
      }
      stats.pairsTotal++;
      if (profile != null) profile.paxPairsScanned++;
      local sa = served[a];
      local sb = served[b];
      if (sa != null || sb != null) {
        stats.pairsOriginServed++;
        continue;
      }
      if (airTowns != null && ((towns[a].tile in airTowns) || (towns[b].tile in airTowns))) {
        stats.pairsOriginServed++;
        continue;
      }
      /* Une ligne dessert les deux sens, et chaque sens transporte la production de SON
       * origine : le debit utile est la somme, pas le minimum. On ignore encore la croissance de
       * la ville que la desserte provoque (sous-estimation non calibree, plus petite que le
       * facteur ci-dessus d'apres la mesure). */
      local prodA = produced[a];
      local prodB = produced[b];
      local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
      local monthly = ((prodA + prodB) * part) / 100;
      local secondary = null;
      if (hasMail) {
        local mailA = mailProduced[a];
        local mailB = mailProduced[b];
        local mailMonthly = ((mailA + mailB) * part) / 100;
        secondary = { cargo = catalog.mailCargo, monthly = mailMonthly };
      }
      local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
      local candidate = OpexMakeCandidate(catalog, "pax", cargo, towns[a].tile, towns[b].tile,
                                          monthly, false, stats, false, candidateProfile, cruiseCache,
                                          secondary);
      if (profile != null) {
        profile.paxCandidateOps += OpexOpsMeasureEnd(candidateMark);
        profile.paxCandidateCalls++;
      }
      if (candidate != null) {
        candidate.srcTown <- towns[a].id;
        candidate.dstTown <- towns[b].id;
        out.append(candidate);
      }
    }
  }
  if (profile != null) profile.paxPairTotalOps += OpexOpsMeasureEnd(pairTotalMark);
}

/* V264 : une source rail neuve peut livrer une industrie deja desservie, sur la gare
 * existante. Politique V264 figee active. Pas de filtre
 * isTransformer : une centrale (IT_POWER_STATION) n'en est pas une et reste un puits
 * de charbon. Les puits urbains ne passent pas ici. */
function OpexRailConvergentServiceInfo(lines, service, cargo, srcTile)
{
  if (service == null || service.blocked) return null;
  local stationId = service.stationId;
  if (stationId < 0 || !AIStation.IsValidStation(stationId)) return null;
  if (!AIStation.HasStationType(stationId, AIStation.STATION_TRAIN)) return null;
  if (!("line" in service) || service.line == null || !("lineEnd" in service)) return null;
  if (!("lineId" in service.line)) return null;
  local platformKey = service.lineEnd == "A" ? "platformA" : "platformB";
  if (!(platformKey in service.line) || service.line[platformKey] == null) return null;
  local platform = service.line[platformKey];
  if (!("direction" in platform) || !("length" in platform)
      || !("anchor" in platform) || !("step" in platform)) return null;
  if (platform.length < 1) return null;
  /* Meme comparaison que _tooClose : tuile d'industrie contre la tuile de gare
   * enregistree, seuil MIN_SEPARATION. ORIGIN_SEPARATION
   * est deja faux : l'appelant exige ss == null via OpexOriginService. */
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    foreach (lineEnd in ["A", "B"]) {
      local sid = OpexLineStationId(line, lineEnd);
      if (sid < 0) continue;
      local stationTile = lineEnd == "A" ? line.stationA : line.stationB;
      if (AIMap.DistanceManhattan(srcTile, stationTile) < MIN_SEPARATION) return null;
    }
  }
  local accepting = AICargoList_StationAccepting(stationId);
  if (!accepting.HasItem(cargo)) return null;
  return { platform = platform, stationId = stationId, lineId = service.line.lineId };
}

/* V264 : meme economie que la paire libre (OpexMakeCandidate), puis le quai a joindre.
 * joinLineId n'est pas pose : _tooClose sauterait toute la ligne, y compris l'extremite A. */
function OpexRailEmitConvergentPair(catalog, stats, profile, cruiseCache, cargo, source, destIndustry, monthly, others2, attached)
{
  local isTransformer = ("isTransformer" in destIndustry) && destIndustry.isTransformer;
  local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
  local secondary = null;
  local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
                                      destIndustry.tile, monthly, false, stats, isTransformer, profile, cruiseCache,
                                      secondary);
  if (profile != null) {
    profile.freightIndustryCandidateOps += OpexOpsMeasureEnd(candidateMark);
    profile.freightIndustryCandidateCalls++;
  }
  if (candidate == null) return null;
  candidate.convergent_dest <- 1;
  candidate.joinPlatform <- attached.platform;
  candidate.joinStationId <- attached.stationId;
  candidate.joinEnd <- "B";
  /* Cle deja creee par OpexMakeCandidate. Une gare reutilisee : tension.nut compte 1 origine. */
  candidate.originServed = true;
  if (DECISION_LOG) {
    local label = AICargo.IsValidCargo(cargo) ? AICargo.GetCargoLabel(cargo) : "?";
    OpexDecide("V264_KEEP", "cargo=" + label + " src=" + source.tile
        + " dst=" + destIndustry.tile + " station=" + attached.stationId
        + " line=" + attached.lineId);
  }
  return candidate;
}

/* Seuil de caisse du mode d'ouverture rail, avec devis et marge si connus. */
function OpexRailOpenCashReady(capital = 0)
{
  local bankBalance = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local needed = RAIL_OPEN_MIN_CASH;
  if (capital > 0 && capital + RAIL_OPEN_CASH_HEADROOM > needed)
    needed = capital + RAIL_OPEN_CASH_HEADROOM;
  return bankBalance >= needed;
}

/* RAIL-SIBLING : chemin sans reglage dedie depuis 48a7a2d0. Verifie la ligne mere,
 * sa recette et son surplus .
 * Le mode de caisse ouverte autorise jusqu'a trois lignes sur la gare et assouplit
 * les seuils de recette/stock. 3 lignes, 80/100 %, waiting * 4 et 75 % sont des
 * choix historiques sans calibration citee (revue 07/12 etape 09 P3-4).
 * waiting / 12 repartit conventionnellement le stock sur douze mois. */
function OpexRailSiblingParent(catalog, lines, service, cargo, source, monthly)
{
  if (service == null || service.blocked) return null;
  local openMode = OpexRailOpenCashReady();
  if (!("line" in service) || service.line == null || service.lineEnd != "A") return null;
  local line = service.line;
  if (!("kind" in line) || line.kind != "freight" || line.cargo != cargo) return null;
  /* RAIL-GROW : tant que la rame mere peut recevoir des wagons, le surplus lui revient. */
  if (!("lineId" in line) || !("lastRevenue" in line) || !("predRevenue" in line)) return null;
  if (line.predRevenue <= 0 || line.lastRevenue <= 0) return null;
  if (!("platformA" in line) || line.platformA == null) return null;
  local platform = line.platformA;
  if (!("direction" in platform) || !("length" in platform)
      || !("anchor" in platform) || !("step" in platform) || platform.length < 1) return null;
  local stationId = service.stationId;
  if (stationId < 0 || !AIStation.IsValidStation(stationId)) return null;
  local stationLines = 1;
  foreach (other in lines) {
    if (other == line || (("mode" in other) && other.mode != "rail")) continue;
    if (OpexLineStationId(other, "A") == stationId || OpexLineStationId(other, "B") == stationId) {
      if (!openMode) return null;
      stationLines++;
      /* Deux lignes existantes au plus : la candidate pourrait devenir la troisieme. */
      if (stationLines >= 3) return null;
    }
  }
  local revPct = (line.lastRevenue * 100) / line.predRevenue;
  if (revPct < (openMode ? 80 : 100)) return null;
  if (revPct > RAIL_SIBLING_MAX_REV_PCT) revPct = RAIL_SIBLING_MAX_REV_PCT;
  if (!(cargo in catalog.wagonByCargo) || !("wagons" in line)) return null;
  local trainCapacity = line.wagons * catalog.wagonByCargo[cargo].capacity;
  local waiting = AIStation.GetCargoWaiting(stationId, cargo);
  local transported = AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo);
  if (openMode && (trainCapacity <= 0 || waiting < 0 || transported < 0 || transported > 100)) return null;
  if (openMode) {
    if (waiting * 4 < trainCapacity && transported >= 75) return null;
  } else if (waiting * 2 < trainCapacity && transported >= RAIL_SIBLING_TRANSPORTED_PCT) return null;
  /* Offre de la soeur : la part non transportee, plus le stock en gare etale sur un an. */
  local surplus = (monthly * (100 - transported)) / 100 + waiting / 12;
  if (surplus <= 0) return null;
  local mother = { line = line, platform = platform, stationId = stationId, revPct = revPct,
                   surplus = surplus, waiting = waiting, transported = transported };
  if (openMode) mother.railOpen <- 1;
  return mother;
}

/* Majoration de recette d'une ligne soeur par le rapport realise/prevu de sa mere, reappliquee a
 * chaque reevaluation (OpexApplyRailEconomics) pour survivre au recalcul quai/trace reels. */
function OpexRailSiblingApplyRevenue(candidate)
{
  if (!("siblingRevPct" in candidate)) return;
  if (candidate.siblingRevPct <= 100 && !("railOpen" in candidate)) return;
  candidate.revenueAnnual = (candidate.revenueAnnual * candidate.siblingRevPct) / 100;
  candidate.profitAnnual = candidate.revenueAnnual - candidate.runningAnnual - candidate.amortAnnual;
  local immobilise = ("immobilise" in candidate) ? candidate.immobilise : 0;
  local totalCapital = candidate.capital + immobilise;
  candidate.roi = (candidate.profitAnnual > 0 && totalCapital > 0)
      ? (candidate.profitAnnual * 1000) / totalCapital : 0;
}

function OpexRailSiblingEmit(catalog, stats, profile, cruiseCache, cargo, source, dstTile, isTransformer, mother)
{
  local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile, dstTile,
                                      mother.surplus, true, stats, isTransformer, profile, cruiseCache, null);
  if (candidate == null) return null;
  if (("railOpen" in mother)) {
    local estimatedCash = candidate.capital + candidate.immobilise;
    if (!OpexRailOpenCashReady(estimatedCash)) {
      stats.accepted--;
      if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=cash src=" + source.tile
          + " dst=" + dstTile + " capital=" + estimatedCash);
      return null;
    }
    candidate.railOpen <- 1;
  }
  candidate.sibling_src <- 1;
  candidate.joinPlatform <- mother.platform;
  candidate.joinStationId <- mother.stationId;
  candidate.joinEnd <- "A";
  /* _tooClose ignore la ligne mere : le quai A est volontairement sur sa gare. */
  candidate.joinLineId <- mother.line.lineId;
  candidate.siblingOf <- mother.line.lineId;
  candidate.siblingRevPct <- mother.revPct;
  OpexRailSiblingApplyRevenue(candidate);
  /* Le seuil 80 % accepte des meres plus jeunes ; le revenu reel peut alors
   * faire tomber sous zero un devis initialement profitable. Ne pas le publier. */
  if (("railOpen" in candidate) && candidate.profitAnnual <= 0) {
    stats.accepted--;
    if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=profit src=" + source.tile
        + " dst=" + dstTile + " profit=" + candidate.profitAnnual);
    return null;
  }
  /* Meme composition que OpexMakeCandidate, sur le profit majore. */
  candidate.opcodeRatio = (candidate.profitAnnual * 1000) / candidate.iterations;
  candidate.ratio = (MAGIC_FIX & 8) != 0 ? candidate.opcodeRatio : candidate.opcodeRatio
      + ((((candidate.roi * candidate.turnoverBonus) / 100) * candidate.freightBonus) / 100) * 15;
  if (DECISION_LOG) {
    local label = AICargo.IsValidCargo(cargo) ? AICargo.GetCargoLabel(cargo) : "?";
    OpexDecide("RAIL_SIBLING_KEEP", "cargo=" + label + " src=" + source.tile + " dst=" + dstTile
        + " parent=" + mother.line.lineId + " station=" + mother.stationId
        + " rev_pct=" + mother.revPct + " waiting=" + mother.waiting
        + " transported=" + mother.transported + " surplus=" + mother.surplus
        + " profit=" + candidate.profitAnnual + " roi=" + candidate.roi);
  }
  return candidate;
}

/* RAIL-OPEN (c) : une soeur a deja une jointure A. Si B est dans la couverture
 * effective d'une AUTRE gare rail qui accepte ce cargo, la jointure B serait
 * indispensable, alors que _tooClose interdit une gare B independante.
 * Ne pas deduire "B desservie" de la seule proximite < MIN_SEPARATION : une
 * industrie/ville B plus eloignee que le rayon de couverture reste un puits
 * physiquement distinct, meme si _tooClose risque encore de la bloquer.
 * Conserver aussi les puits pres d'une gare qui n'accepte PAS ce cargo.
 * Le test est purement opt-in, sur le chemin soeur A, sans mutation de cache. */
function OpexRailOpenBAlreadyCovered(catalog, lines, cargo, dstTile, mother)
{
  if (mother == null || !("railOpen" in mother)) return false;
  if (!("line" in mother) || mother.line == null || catalog.railCoverage <= 0) return false;
  foreach (other in lines) {
    if (other == mother.line || (("mode" in other) && other.mode != "rail")) continue;
    foreach (lineEnd in ["A", "B"]) {
      local stationId = OpexLineStationId(other, lineEnd);
      if (stationId < 0 || stationId == mother.stationId || !AIStation.IsValidStation(stationId)
          || !AIStation.HasStationType(stationId, AIStation.STATION_TRAIN)) continue;
      local stationTile = lineEnd == "A" ? other.stationA : other.stationB;
      local distance = AIMap.DistanceManhattan(dstTile, stationTile);
      if (distance >= MIN_SEPARATION || distance > catalog.railCoverage) continue;
      local accepting = AICargoList_StationAccepting(stationId);
      if (accepting.HasItem(cargo)) return true;
    }
  }
  return false;
}

/* Industries : on n'apparie que des couples producteur/accepteur du MEME cargo, ce qui garde
 * l'etage 1 lineaire en nombre d'industries plutot que quadratique sur tout le catalogue. */
function OpexFreightCandidates(catalog, lines, out, stats, abandonedPairs = null, profile = null, cruiseCache = null, freightCargo = null, targetKind = null, targetId = -1)
{
  /* C41.44 : les lignes sont immuables pendant une generation ; une ville peut donc reutiliser
   * exactement son resultat OpexOriginService, y compris null et l'etat blocked. */
  local townServiceCache = {};
  local preparationMark = profile != null ? OpexOpsMeasureBegin() : null;
  local industries = catalog.industries;
  local served = [];
  for (local i = 0; i < industries.len(); i++) {
    local service = OpexOriginService(lines, industries[i].tile);
    served.append(service);
    if (service != null) stats.industriesServed++; else stats.industriesUnserved++;
  }
  if (profile != null) profile.freightPreparationOps += OpexOpsMeasureEnd(preparationMark);
  foreach (cargo, sources in catalog.producers) {
    if (freightCargo != null && cargo != freightCargo) continue;
    if (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons)) continue;
    local hasIndustrySinks = (cargo in catalog.acceptors);
    local hasTownSinks = (cargo in catalog.townAcceptors);
    if (!hasIndustrySinks && !hasTownSinks) continue;
    local sinks = hasIndustrySinks ? catalog.acceptors[cargo] : [];

    // Industrie cible en B : conserver ses indices dans l'ordre du catalogue,
    // une fois par cargo. Si elle est en A, toutes les destinations restent possibles.
    local targetSinks = null;
    if (targetKind == "industry" && targetId >= 0) {
      targetSinks = [];
      foreach (index in sinks)
        if (industries[index].id == targetId) targetSinks.append(index);
    }
    foreach (si in sources) {
      local source = industries[si];
      if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, source.tile)) continue;
      local monthly = AIIndustry.GetLastMonthProduction(source.id, cargo);
      local ss = served[si];
      /* Source par cargo : la source n'est servie pour ce cargo que si une de nos lignes
       * fret le charge deja en A. */
      local originCargoWhy = null;
      if (ss != null) {
        originCargoWhy = OpexOriginCargoWhy(lines, source.tile, cargo);
        if (originCargoWhy != null) ss = null;
      }
      if (ss == null)
        monthly = OpexEstimRivalAvailableMonthly(monthly,
            AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
      local longGood = OpexLongGoodsEvalSource(source, cargo, lines);
      local others2 = null;
      local sibling = (ss != null && longGood == null)
          ? OpexRailSiblingParent(catalog, lines, ss, cargo, source, monthly) : null;
      local industryMark = profile != null ? OpexOpsMeasureBegin() : null;
      local otherSource = targetSinks != null && source.id != targetId;
      local destinations = otherSource ? targetSinks : sinks;
      for (local k = 0; k < destinations.len(); k++) {
        if (longGood != null) continue;
        local di = destinations[k];
        if (di == si) continue;
        if (targetKind == "town") continue;
        if (abandonedPairs != null) {
          local pairKey = "freight|" + cargo + "|" + source.id + "|" + industries[di].id;
          if (pairKey in abandonedPairs) continue;
        }
        stats.pairsTotal++;
        local sd = served[di];
        /* V179 : source neuve, destination deja desservie : on garde la paire, V178 la rattache.
         * Ce chemin n'est pas marque convergent : V264 ne s'execute que dans l'exclusion. */
        local v179Keep = ss == null && sd != null;
        if (sibling != null && sd == null) {
          if (OpexRailOpenBAlreadyCovered(catalog, lines, cargo, industries[di].tile, sibling)) {
            stats.pairsOriginServed++;
            if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=too_close_no_join_b"
                + " src=" + source.tile + " dst=" + industries[di].tile + " cargo=" + cargo);
            continue;
          }
          local siblingTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
          local kept = OpexRailSiblingEmit(catalog, stats, profile, cruiseCache, cargo, source,
                                           industries[di].tile, siblingTransformer, sibling);
          if (kept != null) out.append(kept);
          continue;
        }
        /* V264 ne raccorde que la destination B d'une origine A libre. Une soeur qui
         * reutilise deja A devrait raccorder DEUX gares : aucun plan ne le garantit. */
        if (sibling != null && sd != null) {
          if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=both_ends_served src="
              + source.tile + " dst=" + industries[di].tile);
          stats.pairsOriginServed++;
          continue;
        }
        if (!v179Keep && (ss != null || sd != null)) {
          /* Paires deja rejetees. A 0 le drapeau est faux : aucun appel, pairsOriginServed. */
          local attached = null;
          if (ss == null && sd != null) {
            attached = OpexRailConvergentServiceInfo(lines, sd, cargo, source.tile);
          }
          if (attached == null) {
            stats.pairsOriginServed++;
            continue;
          }
          local kept = OpexRailEmitConvergentPair(catalog, stats, profile, cruiseCache, cargo,
                                              source, industries[di], monthly, others2, attached);
          if (kept != null) out.append(kept);
          continue;
        }
        local isTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
        local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
        local secondary = null;
        local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
                                            industries[di].tile, monthly, false, stats, isTransformer, profile, cruiseCache,
                                            secondary);
        if (profile != null) {
          profile.freightIndustryCandidateOps += OpexOpsMeasureEnd(candidateMark);
          profile.freightIndustryCandidateCalls++;
        }
        if (candidate != null) {
          if (v179Keep) candidate.v179DestServed <- 1;
          if (originCargoWhy != null) candidate.originCargoKeep <- originCargoWhy;
          out.append(candidate);
        }
      }
      if (profile != null) profile.freightIndustryOps += OpexOpsMeasureEnd(industryMark);

      /* Livraison des marchandises complexes aux villes acceptatrices (Goods, Food, Mail, etc.) */
      // Le curseur des biens longs avance meme sur une autre source.
      if (otherSource && longGood == null) continue;
      if (hasTownSinks) {
        local townMark = profile != null ? OpexOpsMeasureBegin() : null;
        local townSinks = catalog.townAcceptors[cargo];
        /* v233l_reemit : les couples retenus de cette source passent d'abord (k < 0), dans
         * leur part de tranche, puis les villes du curseur (k >= 0). Hors V233L, reemit
         * est null, reemitSteps vaut 0 et la boucle est l'historique. */
        local reemit = longGood != null ? OpexLongGoodsBeginReemit(longGood, source, cargo, townSinks) : null;
        local reemitSteps = reemit != null ? reemit.towns.len() : 0;
        for (local k = -reemitSteps; k < townSinks.len(); k++) {
          local retained = k < 0 ? OpexLongGoodsNextReemit(reemit, longGood, k + reemitSteps) : null;
          if (k < 0 && retained == null) { k = -1; continue; } // part des retenus consommee : curseur.
          if (retained != null && !(retained.key in LONG_GOODS_REEMIT_PAIRS)) continue; // sorti depuis Begin.
          /* La premiere ville du curseur reste garantie apres les retenus, comme sans eux. */
          if (longGood != null && k >= 0 && (k >= LONG_GOODS_TOWNS_PER_PASS || (longGood.ops >= LONG_GOODS_SLICE_OPS && !(k == 0 && reemit != null)))) break;
          local town = retained != null ? retained.town : townSinks[longGood != null ? (k + longGood.townStart) % townSinks.len() : k];
          /* Ville du curseur deja retenue : evaluee par la file des retenus, simple visite ici. */
          if (reemit != null && retained == null && (town.id in reemit.ids)) { longGood.visits++; continue; }
          if (longGood != null && !OpexLongGoodsAdmitPair(longGood, source, town, retained != null)) {
            if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, longGood.reason);
            continue;
          }
          if (targetKind == "industry" && targetId >= 0 && source.id != targetId) continue;
          if (targetKind == "town" && targetId >= 0 && town.id != targetId) continue;
          local townGuardMark = (profile != null && PROFILE_RAIL_FREIGHT_GUARDS) ? OpexOpsMeasureBegin() : null;
          if (abandonedPairs != null) {
            /* G9S1 : utiliser "t" + town.id au lieu de GetIndustryID (qui retourne -1
             * pour une ville), en coherence avec OpexAbandonedPairKey. */
            local pairKey = "freight|" + cargo + "|" + source.id + "|t" + town.id;
            if (pairKey in abandonedPairs) {
              if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
              if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "abandoned");
              continue;
            }
          }
          stats.pairsTotal++;
          local townServiceMark = (profile != null && PROFILE_RAIL_FREIGHT_GUARDS) ? OpexOpsMeasureBegin() : null;
          local st = null;
          if (townServiceCache != null && town.id in townServiceCache) st = townServiceCache[town.id];
          else {
            st = OpexOriginService(lines, town.tile);
            if (townServiceCache != null) townServiceCache[town.id] <- st;
          }
          if (townServiceMark != null) { profile.freightTownServiceOps += OpexOpsMeasureEnd(townServiceMark); profile.freightTownServiceCalls++; }
          if (sibling != null && st == null) {
            if (OpexRailOpenBAlreadyCovered(catalog, lines, cargo, town.tile, sibling)) {
              stats.pairsOriginServed++;
              if (DECISION_LOG) OpexDecide("RAIL_OPEN_REJECT", "reason=too_close_no_join_b"
                  + " src=" + source.tile + " dst=" + town.tile + " cargo=" + cargo);
              continue;
            }
            local kept = OpexRailSiblingEmit(catalog, stats, profile, cruiseCache, cargo, source,
                                             town.tile, false, sibling);
            if (kept != null) {
              kept.dstTown <- town.id;
              out.append(kept);
            }
            continue;
          }
          /* v233l_dest_shared : la gare de biens V233L est posee par l'entonnoir de site
           * autour de la ville, pas au centre ; une ligne rail OpexAI deja presente pres
           * du centre (voyageurs en pratique) ne la bloque donc pas. Seuls les couples
           * ordinaires (longGood nul, donc sans couple retenu) sont refuses ici. */
          if (longGood == null && (ss != null || st != null)) {
            stats.pairsOriginServed++;
            if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
            continue;
          }
          if (longGood != null && st != null && DECISION_LOG)
            OpexLongGoodsLog("DEST_SHARED", "industry=" + source.id + " town=" + town.id + " blocked=" + (st.blocked ? 1 : 0));
          local townMonthly = longGood != null ? longGood.monthly : monthly;
          if (townMonthly <= 0) {
            if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "no_residual");
            if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
            continue;
          }
          if (townGuardMark != null) { profile.freightTownGuardsOps += OpexOpsMeasureEnd(townGuardMark); profile.freightTownGuardsCalls++; }
          if (PROBE_TOWN_RATING_EXPOSURE) {
            OpexObserveTownRatingExposure("rail", "candidate_gen", town.id);
          }
          local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
          local v233Mark = longGood != null ? OpexOpsMeasureBegin() : null;
          /* Diagnostic : compteurs avant l'essai, pour nommer la cause du rejet economique. */
          local v233Before = (longGood != null && DECISION_LOG)
              ? [stats.economicsUnavailable, stats.profitNonPositive, stats.ratioTooLow] : null;
          local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
                                              town.tile, townMonthly, longGood != null, stats, false, profile, cruiseCache, null, longGood != null);
          if (longGood != null) longGood.ops += OpexOpsMeasureEnd(v233Mark);
          if (profile != null) {
            profile.freightTownCandidateOps += OpexOpsMeasureEnd(candidateMark);
            profile.freightTownCandidateCalls++;
          }
          if (candidate != null) {
            candidate.dstTown <- town.id;
            if (originCargoWhy != null && longGood == null) candidate.originCargoKeep <- originCargoWhy;
            if (longGood != null) {
              candidate.v233LongGood <- true;
              candidate.v233InputStation <- longGood.row.station;
              local siteMark = OpexOpsMeasureBegin();
              local siteCheck = OpexLongGoodsPreflightSites(catalog, candidate);
              longGood.ops += OpexOpsMeasureEnd(siteMark);
              if (!siteCheck.ready) {
                stats.unsitable++;
                stats.accepted--;
                if (DECISION_LOG) OpexLongGoodsLog("REJECT", "industry=" + source.id + " town=" + town.id
                    + " reason=" + siteCheck.reason + " sitable=0 phase=admission");
                /* Reprendre cette ville au prochain passage si le scan est incomplet. */
                if (siteCheck.pending && retained != null) { k = -1; continue; } // retenu garde, scan a reprendre.
                if (siteCheck.pending) { longGood.visits--; break; }
                if (retained != null) OpexLongGoodsRejectReemit(longGood, retained, "site:" + siteCheck.reason);
                continue;
              }
              if (DECISION_LOG) OpexLongGoodsLog("CANDIDATE", "industry=" + source.id + " town=" + town.id
                  + " distance=" + candidate.distance + " monthly=" + townMonthly + " trains=" + candidate.trains
                  + " wagons=" + candidate.wagons + " profit=" + candidate.profitAnnual + " capital=" + candidate.capital);
              OpexLongGoodsEmitCandidate(source, town, cargo, retained, candidate);
            }
            out.append(candidate);
          } else if (longGood != null && DECISION_LOG) {
            OpexLongGoodsLog("REJECT", "industry=" + source.id + " town=" + town.id
                + " reason=economics_or_site no_model=" + stats.economicsUnavailable
                + " profit=" + stats.profitNonPositive + " ratio=" + stats.ratioTooLow + " sitable=" + stats.unsitable
                + " cause=" + (v233Before == null ? "unknown"
                    : (stats.economicsUnavailable > v233Before[0] ? "no_model"
                    : (stats.profitNonPositive > v233Before[1] ? "profit"
                    : (stats.ratioTooLow > v233Before[2] ? "ratio" : "other"))))
                + " monthly=" + townMonthly
                + " distance=" + AIMap.DistanceManhattan(source.tile, town.tile));
          }
          if (candidate == null && retained != null) OpexLongGoodsRejectReemit(longGood, retained, "economics");
        }
        if (profile != null) profile.freightTownOps += OpexOpsMeasureEnd(townMark);
        if (longGood != null) OpexLongGoodsFinishSource(longGood, source);
        /* Biens courts : usine V233L liberee, villes plus proches que
         * V233L_DISTANCE_MIN offertes en paires ordinaires ; le portefeuille arbitre court/long. */
        if (longGood != null && ss == null && originCargoWhy != null
            && targetKind != "industry" && targetKind != "town") {
          for (local k = 0; k < townSinks.len(); k++) {
            OpexOriginCargoShortGood(catalog, lines, out, stats, abandonedPairs, profile, cruiseCache,
                cargo, source, monthly, townSinks[k], townServiceCache, originCargoWhy);
          }
        }

      }
    }
  }
}

/* Construit et classe tous les candidats. Rend la liste triee par rapport decroissant.
 * `lines` (this._lines de main.nut) sert a exclure les origines deja desservies avant meme de
 * calculer un candidat -- voir OpexOriginServed ci-dessus. */
function OpexRailCandidateStats()
{
  local stats = {
    townsServed = 0, townsUnserved = 0, industriesServed = 0, industriesUnserved = 0,
    pairsTotal = 0, pairsOriginServed = 0,
    noMonthly = 0, unsitable = 0,
    distanceShort = 0, distanceLong = 0, economicsUnavailable = 0,
    profitNonPositive = 0, ratioTooLow = 0, accepted = 0, topKOmitted = 0,
  };
  return stats;
}

function OpexBuildCandidates(catalog, budget, lines, abandonedPairs = null, profile = null, paxProfile = null, paxCandidateProfile = null, paxCruiseCache = null, freightCruiseCache = null, generatePax = true, generateFreight = true, paxBand = PAX_BAND_ALL, freightCargo = null, targetKind = null, targetId = -1)
{
  if (CANDIDATE_SLICES_MODE > 0) return OpexRequestAndGetRailCandidates(catalog, targetKind, targetId);
  /* Memo origin_sitable vide a chaque passe de generation : une gare ou un rail bati depuis la
   * derniere passe change le predicat, donc rien n'est reporte d'une passe a l'autre. Portee
   * volontairement plus courte que celle des caches de croisiere (crees dans OpexBuildProjects
   * et passes en parametre) : ici on evite de toucher dix signatures pour un gain deja capte a
   * l'interieur d'une seule passe, ou srcTile est invariant sur toute la liste de voisins. */
  ::OpexSitableCache = {};

  local all = [];
  /* Comptes de rejet : ils se trouvent ici, avant que TOP_K ne masque les candidats restants.
   * Une table explicite evite une closure imbriquee, non portable dans le Squirrel du scenario. */
  local stats = OpexRailCandidateStats();

  /* V166 : seul point d'entree des candidats rail (pax, fret). */
  if (!MODE_RAIL) {
    generatePax = false;
    generateFreight = false;
  }
  local paxMark = profile != null ? OpexOpsMeasureBegin() : null;
  budget.begin();
  if (generatePax) {
    OpexPaxCandidates(catalog, lines, all, stats, abandonedPairs, paxProfile, paxCandidateProfile,
                      paxCruiseCache, paxBand, targetKind, targetId);
  }
  local opsPax = budget.end("cand_pax");
  if (profile != null) profile.paxOps += OpexOpsMeasureEnd(paxMark);

  local freightMark = profile != null ? OpexOpsMeasureBegin() : null;
  budget.begin();
  if (generateFreight) {
    OpexFreightCandidates(catalog, lines, all, stats, abandonedPairs, profile, freightCruiseCache,
                          freightCargo, targetKind, targetId);
  }
  local opsFreight = budget.end("cand_freight");
  if (profile != null) profile.freightOps += OpexOpsMeasureEnd(freightMark);


  if (targetKind != null && targetId >= 0) {
    local targeted = [];
    foreach (candidate in all) {
      local touches = false;
      if (targetKind == "town") {
        touches = (("srcTown" in candidate) && candidate.srcTown == targetId)
            || (("dstTown" in candidate) && candidate.dstTown == targetId)
            || (("extensionTown" in candidate) && candidate.extensionTown == targetId);
      } else if (targetKind == "industry") {
        touches = (("srcIndustry" in candidate) && candidate.srcIndustry == targetId)
            || (("dstIndustry" in candidate) && candidate.dstIndustry == targetId)
            || (("src" in candidate) && AIMap.IsValidTile(candidate.src)
                && AIIndustry.GetIndustryID(candidate.src) == targetId)
            || (("dst" in candidate) && AIMap.IsValidTile(candidate.dst)
                && AIIndustry.GetIndustryID(candidate.dst) == targetId);
      }
      if (touches) targeted.append(candidate);
    }
    all = targeted;
  }

  local topKMark = profile != null ? OpexOpsMeasureBegin() : null;
  budget.begin();
  local best = OpexTopK(all, TOP_K);
  local opsRank = budget.end("cand_rank");
  if (profile != null) profile.topKOps += OpexOpsMeasureEnd(topKMark);

  stats.topKOmitted = all.len() - best.len();

  if (PROBE_BOTTLENECK_ENABLED) {
    OpexPoolPipelineRecordExamined("rail", stats.pairsTotal);
    if (stats.pairsOriginServed > 0) OpexPoolPipelineRecordReject("rail", "origin_served", stats.pairsOriginServed);
    if (stats.noMonthly > 0) OpexPoolPipelineRecordReject("rail", "no_monthly", stats.noMonthly);
    if (stats.unsitable > 0) OpexPoolPipelineRecordReject("rail", "unsitable", stats.unsitable);
    if (stats.distanceShort > 0) OpexPoolPipelineRecordReject("rail", "distance_short", stats.distanceShort);
    if (stats.distanceLong > 0) OpexPoolPipelineRecordReject("rail", "distance_long", stats.distanceLong);
    if (stats.economicsUnavailable > 0) OpexPoolPipelineRecordReject("rail", "economics_unavailable", stats.economicsUnavailable);
    if (stats.profitNonPositive > 0) OpexPoolPipelineRecordReject("rail", "profit_nonpositive", stats.profitNonPositive);
    if (stats.ratioTooLow > 0) OpexPoolPipelineRecordReject("rail", "ratio_floor", stats.ratioTooLow);
    OpexPoolPipelineRecordProduced("rail", all.len(), best.len());
  }

  if (DECISION_LOG) {
    OpexDecide("VIVIER_GEN", "mode=rail produced=" + stats.pairsTotal + " kept=" + all.len());
    if (stats.pairsOriginServed > 0) {
      OpexDecide("VIVIER_REJECT", "reason=origin_served n=" + stats.pairsOriginServed);
    }
    if (stats.noMonthly > 0) {
      OpexDecide("VIVIER_REJECT", "reason=no_monthly n=" + stats.noMonthly);
    }
    if (stats.unsitable > 0) {
      OpexDecide("VIVIER_REJECT", "reason=unsitable n=" + stats.unsitable);
    }
    if (stats.distanceShort > 0) {
      OpexDecide("VIVIER_REJECT", "reason=distance_short n=" + stats.distanceShort);
    }
    if (stats.distanceLong > 0) {
      OpexDecide("VIVIER_REJECT", "reason=distance_long n=" + stats.distanceLong);
    }
    if (stats.economicsUnavailable > 0) {
      OpexDecide("VIVIER_REJECT", "reason=economics_unavailable n=" + stats.economicsUnavailable);
    }
    if (stats.profitNonPositive > 0) {
      OpexDecide("VIVIER_REJECT", "reason=profit_non_positive n=" + stats.profitNonPositive);
    }
    if (stats.ratioTooLow > 0) {
      OpexDecide("VIVIER_REJECT", "reason=ratio_too_low n=" + stats.ratioTooLow);
    }
  }
  if (ESTIMATOR_SCORES_PROBE) OpexEstProbeFlushRejects();

  return { all = all.len(), candidates = all, best = best,
           bands = OpexBands(all), stats = stats,
           opcodes = opsPax + opsFreight + opsRank, profile = profile };
}

/* Meilleur rapport atteint dans chaque bande de distance.
 *
 * Diagnostic, pas decision : il sert a confronter la FORME de notre modele a la courbe mesuree
 * sur la campagne v3 (optimum profit/iteration a 48-63 tuiles, results/opex_cost_model.json). Si
 * notre modele prefere systematiquement une autre bande, c'est lui qui est faux, pas la mesure. */
BAND_EDGES <- [25, 45, 70, 110, 200];

function OpexBands(all)
{
  local best = [0, 0, 0, 0];
  foreach (candidate in all) {
    for (local i = 0; i < 4; i++) {
      if (candidate.distance >= BAND_EDGES[i] && candidate.distance < BAND_EDGES[i + 1]) {
        if (candidate.ratio > best[i]) best[i] = candidate.ratio;
        break;
      }
    }
  }
  return best;
}

/* --- Candidats ROUTIERS (2026-08-29) ---------------------------------------------------------
 *
 * Le creneau route reste borne a 5--25 tuiles, mais le rail descend maintenant a 5 : ce
 * chevauchement est volontaire. Une gare, une voie et une locomotive amortissent souvent moins
 * bien une liaison courte qu'un camion sans voie ni signaux ; projects.nut mesure pourtant les
 * deux au lieu de graver cette conclusion dans une bande de distance. Les modes se disputent donc
 * bien la meme PAIRE, et le gagnant est celui au meilleur ROI. Le revenu/capital remplit ensuite
 * le budget commun, puis le revenu/opcodes ordonne seulement les projets finances.
 *
 * Trois familles de candidats, la deuxieme et la troisieme etant l'objet meme de la manoeuvre --
 * "des petites lignes courtes avec du cargo" :
 *   1. ville <-> ville, passagers (l'ancienne liaison bus v1, desormais une famille parmi trois) ;
 *   2. industrie -> industrie, un cargo produit par l'une et accepte par l'autre ;
 *   3. industrie -> ville, pour les cargos qu'une ville accepte (biens, nourriture...) -- la
 *      famille la plus dense sur nos cartes, parce que les villes sont nombreuses et proches des
 *      industries de transformation, la ou deux industries appariables sont rarement voisines.
 */
/* ROAD_MIN_DISTANCE / ROAD_MAX_DISTANCE : remplacees par catalog.bounds.roadMin / roadMax. */

/* TOP_K reste une vue de diagnostic propre a la route. La decision d'investissement utilise la
 * liste complete candidates et le portefeuille commun de projects.nut ; ce plafond ne peut donc
 * plus imposer une priorite modale. */
ROAD_TOP_K <- 48;

/* Repere historique de profit, conserve pour RS et les campagnes comparables. Il ne coupe plus
 * aucun candidat rentable avant l'arbitrage modal : profitNonPositive compte le seul rejet
 * economique, profitBelowFloorKept compte les projets positifs sous ce repere qui RESTENT dans
 * le vivier. profitTooLow reste un agregat legacy interne pour compatibilite. Mesure 2026-08-30
 * (results/opex_road_predict_vs_actual.json) : 12 pax, mediane reel/predit 3,91 ; fret temoin 1,21.
 * La valeur n'est donc plus un parametre de decision.
 */
const ROAD_MIN_PROFIT_ANNUAL = 1000;

/* Pas un plancher de calibration -- une regle moteur. AITile.GetCargoAcceptance rend une
 * acceptation en huitiemes d'unite ; le moteur exige 8 (une unite pleine) pour livrer quoi que
 * ce soit. En dessous la gare accepterait le cargo a l'affichage sans que la livraison paie.
 * Renomme le 2026-09-08 (ex ROAD_ACCEPTANCE_MIN) apres avoir failli etre confondu avec les
 * planchers reglables de la famille 2 de l'audit C43/E3 (docs/taches.md) -- jamais expose en
 * reglage, et ne doit pas l'etre : l'abaisser ferait construire des lignes qui ne paient jamais. */
const ROAD_ACCEPTANCE_FULL_UNIT = 8;

/* Cout en "iterations equivalentes" d'une tentative routiere, pour rester dans la meme unite que
 * le rail (1 iteration ~ 2 700 opcodes).
 *
 * Mesure 2026-08-30 (results/opex_road_rb_calibrate.json, panneau RB, campagne TRACEX 5 graines,
 * n = 10). Plan OK mediane 31 440 opcodes (~11,7 iter) contre 20+d ~ 42,5 (rapport 0,29).
 * BASE impliquee plan seul : -9. TRACEX 70-107 k. Le build (mediane 287 k) est maintenant inclus
 * dans expectedOpcodes, comme la transaction rail : l'unite commune ne sert qu'a ordonner sous
 * contrainte de calcul APRES le choix modal par ROI et la selection sous capital.
 */
const ROAD_PLAN_ITERATIONS_BASE = 20;

function OpexRoadIterations(distance)
{
  return ROAD_PLAN_ITERATIONS_BASE + distance;
}

/* Un candidat routier porte les memes champs que son homologue rail (le constructeur de ligne, le
 * rapport annuel et la mise au rebut sont communs), plus ce qu'il faut pour retrouver les sites
 * d'arret : le role de chaque extremite (ville ou industrie) et, pour une ville, son identifiant. */
function OpexMakeRoadCandidate(catalog, kind, cargo, src, dst, srcTown, dstTown, distance,
                               monthly, stats, isTransformer = false, fleetCapOverride = 0)
{
  local engine = (cargo in catalog.roadEngineByCargo) ? catalog.roadEngineByCargo[cargo] : null;
  if (engine == null) {
    stats.noEngine++;
    return null;
  }
  local economics = OpexRoadLineEconomics(catalog, cargo, distance, monthly, engine, kind,
                                          null, fleetCapOverride);
  if (EQUIPMENT_ROI_PROBE) {
    local m3Candidate = {
      cargo = cargo, distance = distance, monthly = monthly, kind = kind, engine = engine
    };
    OpexProbeRoadEquipmentRoi(catalog, m3Candidate, distance, null, economics, "pre_admission");
  }
  if (economics == null) {
    stats.economicsUnavailable++;
    return null;
  }
  /* Le plancher historique reste telemetre mais ne peut plus eliminer un mode avant le ROI. */
  if (economics.profitAnnual <= 0) {
    stats.profitTooLow++;
    if ("profitNonPositive" in stats) stats.profitNonPositive++;
    return null;
  }
  if (economics.profitAnnual < ROAD_MIN_PROFIT_ANNUAL) {
    stats.profitTooLow++;
    if ("profitBelowFloorKept" in stats) stats.profitBelowFloorKept++;
  }
  local iterations = OpexRoadIterations(distance);
  local freightBonus = 100;
  local effectiveRoi = (economics.roi * freightBonus) / 100;
  stats.accepted++;
  return {
    mode = "road",
    kind = kind,
    cargo = cargo,
    src = src,
    dst = dst,
    /* -1 = extremite industrielle : le site d'arret se cherche dans un petit rayon autour de la
     * tuile de l'industrie. Un identifiant de ville >= 0 contraint au contraire la recherche a
     * rester dans cette ville (AITile.GetClosestTown), comme le faisait la v1. */
    srcTown = srcTown,
    dstTown = dstTown,
    distance = distance,
    monthly = monthly,
    engine = engine,
    /* B3 diagnostic-only : garder la cible brute sans remplacer la cible comportementale. */
    vehiclesForVolume = economics.vehiclesForVolume,
    roadBerthCapacity = economics.roadBerthCapacity,
    roadVehicleCap = economics.roadVehicleCap,
    trains = economics.trains,
    carried = economics.carried,
    capital = economics.capital,
    immobilise = ("immobilise" in economics) ? economics.immobilise : 0,
    roi = effectiveRoi,
    freightBonus = freightBonus,
    isTransformer = isTransformer,
    profitAnnual = economics.profitAnnual,
    revenueAnnual = economics.revenueAnnual,
    runningAnnual = economics.runningAnnual,
    amortAnnual = economics.amortAnnual,
    oneWayDays = economics.oneWayDays,
    effectiveSpeed = economics.effectiveSpeed,
    iterations = iterations,
    ratio = (economics.profitAnnual * 1000) / iterations,
  };
}

function OpexRoadPairServed(lines, tileA, tileB)
{
  if (lines == null) return false;
  foreach (line in lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if ((AIMap.DistanceManhattan(tileA, line.originA) < ORIGIN_SEPARATION &&
         AIMap.DistanceManhattan(tileB, line.originB) < ORIGIN_SEPARATION) ||
        (AIMap.DistanceManhattan(tileA, line.originB) < ORIGIN_SEPARATION &&
         AIMap.DistanceManhattan(tileB, line.originA) < ORIGIN_SEPARATION)) {
      return true;
    }
  }
  return false;
}

function OpexTownRoadLineCount(lines, townTile)
{
  local count = 0;
  if (lines == null) return 0;
  local townId = AITile.GetClosestTown(townTile);
  foreach (line in lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if (("cargo" in line) && line.cargo >= 0 && !AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)) continue;
    if (AITile.GetClosestTown(line.originA) == townId ||
        AITile.GetClosestTown(line.originB) == townId) {
      count++;
    }
  }
  return count;
}

/* Une commune passagers appartient a une seule ligne bus de base. Toute croissance ulterieure
 * passe par un projet d'extension de CETTE ligne, jamais par une seconde paire qui cannibalise
 * les memes maisons. */
function OpexTownBusPaxServed(lines, townId)
{
  if (lines == null || townId < 0) return false;
  foreach (line in lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("cargo" in line) || line.cargo < 0 ||
        !AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)) continue;
    local srcTown = ("srcTown" in line && line.srcTown >= 0)
        ? line.srcTown : AITile.GetClosestTown(line.originA);
    if (srcTown == townId) return true;
    local dstTown = ("dstTown" in line && line.dstTown >= 0)
        ? line.dstTown : AITile.GetClosestTown(line.originB);
    if (dstTown == townId) return true;
  }
  return false;
}

/* ROAD100 : candidats PAX destines aux seuls bancs ROAD. La selection et le chantier
 * continuent d'utiliser le portefeuille normal ; la garde de ville deja servie
 * reste en place. Trier par demande des villes evite de consacrer le vivier aux
 * premieres villes dans l'ordre du catalogue. Aucun etat persistant. */
function OpexRoadCompareCapturedDemand(a, b)
{
  if (a.captured != b.captured) return a.captured > b.captured ? -1 : 1;
  if (a.id != b.id) return a.id < b.id ? -1 : 1;
  return 0;
}

function OpexRoadSoloPaxCandidates(catalog, lines, out, stats,
                                      abandonedPairs = null, targetKind = null, targetId = -1)
{
  if (!ROAD_SOLO_PAX_ENABLED || (targetKind != null && targetKind != "town")) return;
  local cargo = catalog.paxCargo;
  if (cargo < 0 || !(cargo in catalog.roadEngineByCargo)) return;
  local towns = catalog.towns;
  local ranked = [];
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  foreach (i, town in towns) {
    if (OpexTownBusPaxServed(lines, town.id)
        || OpexTownRoadLineCount(lines, town.tile) >= 4) continue;
    if (ROAD_BUS_NATIVE_SITES) {
      local site = OpexRoadFindTownBusSite(town, cargo, coverage);
      if (site == null || site.monthly <= 0) continue;
      ranked.append({ index = i, id = town.id, site = site, captured = site.monthly, totalMonthly = site.monthly });
    } else {
      local monthly = AITown.GetLastMonthProduction(town.id, cargo);
      if (monthly <= 0 && town.pop > 0) monthly = (town.pop * 15) / 100;
      if (monthly <= 0) continue;
      local houses = ("houses" in town && town.houses > 0) ? town.houses : (town.pop / 25);
      if (houses < 1) houses = 1;
      /* Meme capture prudente que le generateur de bus historique V231 :
       * une dizaine de maisons dans le rayon de l'arret, au plus 86 % du flux.
       * Le site reel devra encore etre valide par le constructeur. */
      local pct = (10 * 100) / houses;
      if (pct > 86) pct = 86;
      if (pct < 1) pct = 1;
      local captured = (monthly * pct) / 100;
      if (captured < 1) continue;
      ranked.append({ index = i, id = town.id, site = null, captured = captured, totalMonthly = monthly });
    }
  }
  ranked.sort(OpexRoadCompareCapturedDemand);
  local n = ranked.len();
  if (n > 40) n = 40;
  local examined = 0;
  local positive = 0;
  for (local a = 0; a < n; a++) {
    local found = 0;
    for (local b = a + 1; b < n && found < 12; b++) {
      local src = ranked[a];
      local dst = ranked[b];
      if (targetKind == "town" && targetId >= 0
          && src.id != targetId && dst.id != targetId) continue;
      examined++;
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
      local townA = towns[src.index];
      local townB = towns[dst.index];
      if (OpexRoadPairServed(lines, townA.tile, townB.tile)) continue;
      local distance = AIMap.DistanceManhattan(townA.tile, townB.tile);
      if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
      if (abandonedPairs != null) {
        local idA = src.id;
        local idB = dst.id;
        if (idA > idB) { local swapId = idA; idA = idB; idB = swapId; }
        local pairKey = "pax|" + cargo + "|" + idA + "|" + idB;
        if (pairKey in abandonedPairs) continue;
      }
      stats.pairsInBand++;
      local monthly = ROAD_BUS_NATIVE_SITES
          ? (src.captured + dst.captured)
          : (src.captured + dst.captured);
      local candidate = OpexMakeRoadCandidate(catalog, "pax", cargo, townA.tile,
          townB.tile, src.id, dst.id, distance, monthly, stats, false,
          0);
      if (candidate != null) {
        if (ROAD_BUS_NATIVE_SITES && src.site != null && dst.site != null) {
          candidate.siteA <- src.site;
          candidate.siteB <- dst.site;
          candidate.road1yBusSite <- true;
        }
        out.append(candidate);
        positive++;
        found++;
      }
    }
  }
  if (DECISION_LOG) {
    OpexDecide("ROAD100_PAX_GEN", "towns=" + n + " examined=" + examined
        + " positive=" + positive + " kept_total=" + out.len());
  }
}

/* Familles 2 et 3 : industrie -> industrie, et industrie -> ville.
 *
 * Le sens est ORIENTE (un producteur vers un accepteur) : contrairement au pax, rien ne revient.
 * C'est exactement la lecon du fret rail du 2026-08-28 -- poser OF_FULL_LOAD_ANY au puits d'une
 * ligne a sens unique y bloquait le convoi pour toujours -- et builder_road.nut applique la meme
 * regle aux camions.
 *
 * Aucune dilution de bassin n'est appliquee au producteur : une industrie produit depuis une seule
 * tuile, elle n'a pas la dilution geometrique d'une ville (cf. TOWN_CATCHMENT_SHARE_PCT). */
/* C41.17 : `profile` ne sert qu'a separer le cout du fret en checkpoints candidats. Les trois
 * tranches restent synchrones : aucune ne modifie le vivier ni n'est reprise entre deux tours. */
/* ROAD100-21 : la meme liste d'admission est utilisee par les chemins
 * synchrones ET PO01C, sans multiplier les appels au generateur PAX.
 * V276 possede deja ses propres unites fret par cargo : ne pas les doubler. */
function OpexRoadDiverseFreightSet(catalog, primary)
{
  local allowed = {};
  if (primary == null) return allowed;
  allowed.rawset(primary, true);
  if (!ROAD_FREIGHT_DIVERSITY || !MODE_ROAD || MODE_RAIL || MODE_AIR ||
      MODE_WATER || CANDIDATE_SLICES_MODE > 0) return allowed;
  local order = OpexFreightCargoOrder(catalog);
  local first = -1;
  for (local i = 0; i < order.len(); i++) {
    if (order[i] == primary) { first = i; break; }
  }
  local extras = 0;
  for (local offset = 1; offset < order.len() && extras < 2; offset++) {
    local index = first >= 0 ? (first + offset) % order.len() : offset - 1;
    local cargo = order[index];
    if (cargo == primary || cargo == catalog.paxCargo ||
        !(cargo in catalog.roadEngineByCargo) ||
        !(cargo in catalog.producers) || catalog.producers[cargo].len() == 0)
      continue;
    allowed.rawset(cargo, true);
    extras++;
  }
  return allowed;
}

function OpexRoadFreightCandidates(catalog, lines, out, stats, abandonedPairs = null, profile = null, freightCargo = null, targetKind = null, targetId = -1)
{
  local preparationMark = profile != null ? OpexOpsMeasureBegin() : null;
  local industries = catalog.industries;
  local towns = catalog.towns;
  local servedIndex = OpexRoadFreightServedIndex(lines);
  local servedIndustry = [];
  for (local i = 0; i < industries.len(); i++) {
    servedIndustry.append(servedIndex != null
        ? (industries[i].tile in servedIndex) : OpexOriginServed(lines, industries[i].tile, true));
  }
  local servedTown = [];
  for (local i = 0; i < towns.len(); i++) {
    servedTown.append(servedIndex != null
        ? (towns[i].tile in servedIndex) : OpexOriginServed(lines, towns[i].tile, true));
  }

  /* L'acceptation d'une ville ne depend que du couple (ville, cargo) : la calculer une fois par
   * couple, et non par paire industrie-ville, evite de repayer AITile.GetCargoAcceptance pour
   * chaque producteur du meme cargo. Cle chaine plutot que table imbriquee : une seule table. */
  local acceptanceCache = {};
  local diversityCargos = (ROAD_FREIGHT_DIVERSITY && freightCargo != null &&
      CANDIDATE_SLICES_MODE <= 0) ? OpexRoadDiverseFreightSet(catalog, freightCargo) : null;
  /* Rayon d'une aire de chargement : c'est bien l'empreinte de la gare qu'on projette de poser,
   * pas un rayon arbitraire autour du centre administratif. Lu une fois, il ne change jamais. */
  local truckCoverage = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
  if (profile != null) profile.freightPreparationOps += OpexOpsMeasureEnd(preparationMark);

  foreach (cargo, sources in catalog.producers) {
    if (freightCargo != null && cargo != freightCargo &&
        (diversityCargos == null || !(cargo in diversityCargos))) continue;
    if (!(cargo in catalog.roadEngineByCargo)) { stats.noEngine++; continue; }
    /* Les passagers sont traites par la famille 1 : les inclure ici apparierait une industrie a
     * une ville pour un cargo qu'aucune industrie ne produit utilement en volume. */
    if (cargo == catalog.paxCargo) continue;
    local servedIndustryCargo = servedIndustry;
    local servedTownCargo = servedTown;
    local sinks = (cargo in catalog.acceptors) ? catalog.acceptors[cargo] : [];
    /* C41.20 : la liste est locale au cargo et a cette generation. Les appels API anticipes sont
     * purs ; ils ne changent ni l'industrie, ni le filtre de distance, ni l'ordre des candidats. */
    local townTargets = OpexRoadFreightAcceptedTowns(towns, servedTownCargo, cargo, truckCoverage);
    if (townTargets != null) stats.townAcceptancePrefiltered += towns.len() - townTargets.len();

    foreach (si in sources) {
      if (servedIndustryCargo[si]) {
        /* Le code livre saute toute la source. Sous sonde, enumerer seulement les paires
         * qu'il aurait sautees permet de compter ce filtre sans changer son continue. */
        if (PROBE_ROAD_ORIGIN_RELAX) {
          local source = industries[si];
          foreach (di in sinks) {
            if (di != si) OpexObserveRoadOriginRelax("freight", lines, source.tile,
                industries[di].tile, true, servedIndustryCargo[di]);
          }
          for (local ti = 0; ti < towns.len(); ti++) {
            OpexObserveRoadOriginRelax("freight", lines, source.tile, towns[ti].tile,
                true, servedTownCargo[ti]);
          }
        }
        continue;
      }
      local source = industries[si];
      if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, source.tile)) continue;
      local monthly = AIIndustry.GetLastMonthProduction(source.id, cargo);
      if (!OpexOriginServed(lines, source.tile, true))
        monthly = OpexEstimRivalAvailableMonthly(monthly,
            AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
      if (monthly <= 0) { stats.noMonthly++; continue; }

      local industryMark = profile != null ? OpexOpsMeasureBegin() : null;
      for (local k = 0; k < sinks.len(); k++) {
        local di = sinks[k];
        if (di == si) continue;
        if (targetKind == "town") continue;
        if (targetKind == "industry" && targetId >= 0
            && source.id != targetId && industries[di].id != targetId) continue;
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
        if (PROBE_ROAD_ORIGIN_RELAX) OpexObserveRoadOriginRelax("freight", lines,
            source.tile, industries[di].tile, false, servedIndustryCargo[di]);
        if (servedIndustryCargo[di]) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("road", "origin_served", 1);
          continue;
        }
        local distance = AIMap.DistanceManhattan(source.tile, industries[di].tile);
        if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
        if (abandonedPairs != null) {
          local pairKey = "freight|" + cargo + "|" + source.id + "|" + industries[di].id;
          if (pairKey in abandonedPairs) continue;
        }
        stats.pairsInBand++;
        local isTransformer = ("isTransformer" in industries[di]) && industries[di].isTransformer;
        local candidate = OpexMakeRoadCandidate(catalog, "freight", cargo, source.tile,
                                                industries[di].tile, -1, -1, distance, monthly,
                                                stats, isTransformer);
        if (candidate != null) out.append(candidate);
      }
      if (profile != null) profile.freightIndustryOps += OpexOpsMeasureEnd(industryMark);

      /* C41.19 pose des marques internes autour des deux appels chers : ne jamais les imbriquer
       * dans la mesure globale town, qui peut traverser un suspend. */
      local townMark = (profile != null && !PROFILE_ROAD_FREIGHT_TOWN)
          ? OpexOpsMeasureBegin() : null;
      /* L'index C41.20 saute les villes deja servies avant la boucle. Les enumerer ici sous
       * sonde conserve exactement cet index et rend ce second site de rejet visible. */
      if (PROBE_ROAD_ORIGIN_RELAX && townTargets != null) {
        for (local ti = 0; ti < towns.len(); ti++) {
          OpexObserveRoadOriginRelax("freight", lines, source.tile, towns[ti].tile,
              false, servedTownCargo[ti]);
        }
      }
      local townPool = (townTargets != null) ? townTargets : towns;
      for (local k = 0; k < townPool.len(); k++) {
        local ti = k;
        local t = (townTargets != null) ? townTargets[ti] : ti;
        if (targetKind == "industry" && targetId >= 0 && source.id != targetId) continue;
        if (targetKind == "town" && targetId >= 0 && towns[t].id != targetId) continue;
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("road", 1);
        if (profile != null && PROFILE_ROAD_FREIGHT_TOWN) profile.freightTownScanned++;
        if (PROBE_ROAD_ORIGIN_RELAX && townTargets == null) OpexObserveRoadOriginRelax("freight",
            lines, source.tile, towns[t].tile, false, servedTownCargo[t]);
        if (townTargets == null && servedTownCargo[t]) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("road", "origin_served", 1);
          continue;
        }
        local distance = AIMap.DistanceManhattan(source.tile, towns[t].tile);
        if (!OpexRoadDistanceAllowed(catalog, distance, stats)) continue;
        if (abandonedPairs != null) {
          /* G9S1 : "t" + towns[t].id, en coherence avec OpexAbandonedPairKey. */
          local pairKey = "freight|" + cargo + "|" + source.id + "|t" + towns[t].id;
          if (pairKey in abandonedPairs) continue;
        }
        local acceptance;
        if (townTargets != null) {
          /* L'index a deja verifie acceptance >= 8. Ne pas reecrire townRejected : son compteur
           * historique de paires filtrees n'est pertinent que sur le chemin exhaustif OFF. */
          acceptance = ROAD_ACCEPTANCE_FULL_UNIT;
        } else {
          local key = t + "|" + cargo;
          if (key in acceptanceCache) {
            acceptance = acceptanceCache[key];
            if (profile != null && PROFILE_ROAD_FREIGHT_TOWN) profile.freightTownAcceptanceHits++;
          } else {
            local acceptanceMark = (profile != null && PROFILE_ROAD_FREIGHT_TOWN)
                ? OpexOpsMeasureBegin() : null;
            acceptance = AITile.GetCargoAcceptance(towns[t].tile, cargo, 1, 1, truckCoverage);
            acceptanceCache.rawset(key, acceptance);
            if (acceptanceMark != null) {
              profile.freightTownAcceptanceOps += OpexOpsMeasureEnd(acceptanceMark);
              profile.freightTownAcceptanceMisses++;
            }
          }
        }
        if (acceptance < ROAD_ACCEPTANCE_FULL_UNIT) { stats.townRejected++; continue; }
        stats.pairsInBand++;
        if (PROBE_TOWN_RATING_EXPOSURE) {
          OpexObserveTownRatingExposure("road", "candidate_gen", towns[t].id);
        }
        local candidateMark = (profile != null && PROFILE_ROAD_FREIGHT_TOWN)
            ? OpexOpsMeasureBegin() : null;
        local candidate = OpexMakeRoadCandidate(catalog, "freight", cargo, source.tile,
                                                towns[t].tile, -1, towns[t].id, distance, monthly,
                                                stats);
        if (candidateMark != null) {
          profile.freightTownCandidateOps += OpexOpsMeasureEnd(candidateMark);
          profile.freightTownAcceptedPairs++;
        }
        if (candidate != null) out.append(candidate);
      }
      if (townMark != null) profile.freightTownOps += OpexOpsMeasureEnd(townMark);

    }
  }
}

/* Classement routier complet. Rendu a part de celui du rail : les deux ne partagent ni leur unite
 * de cout (cf. ROAD_PLAN_ITERATIONS_BASE) ni leur phase de construction. */
/* C41.16 : `profile` est fourni seulement par la sonde du scheduler. Il n'influence jamais les
 * filtres, l'ordre ni le vivier ; les compteurs mesurent les trois familles et le TopK qui suit
 * le budget historique. */

function OpexBuildRoadCandidates(catalog, budget, lines, abandonedPairs = null, profile = null, freightCargo = null, targetKind = null, targetId = -1, v276Pair = false)
{
  if (CANDIDATE_SLICES_MODE > 0 && !v276Pair) {
    OpexRequestCandidateSlices(catalog, targetKind, targetId);
    if (CANDIDATE_SLICE_TASK != null && ("v276Road" in CANDIDATE_SLICE_TASK))
      return OpexCloneCandidateBatch(CANDIDATE_SLICE_TASK.v276Road);
    return OpexProjectEmptyRoad();
  }
  local all = [];
  local stats = {
    pairsInBand = 0, noMonthly = 0, noEngine = 0, townRejected = 0, townAcceptancePrefiltered = 0,
    economicsUnavailable = 0, profitTooLow = 0, profitNonPositive = 0,
    profitBelowFloorKept = 0, accepted = 0,
    /* C43/E3 famille 2 : ROAD_MIN_DISTANCE/ROAD_MAX_DISTANCE mordent-elles ? */
    roadDistanceShort = 0, roadDistanceLong = 0,
  };
  if (catalog.roadType < 0 || (catalog.roadEngineByCargo != null && catalog.roadEngineByCargo.len() == 0)) return { all = 0, candidates = [], best = [], stats = stats, opcodes = 0, profile = profile };

  budget.begin();
  /* Les marques C41.17 internes ne doivent jamais etre imbriquees dans une mesure globale :
   * un suspend peut sinon faire compter le tick-frontiere deux fois. C41.16 porte deja le total
   * fret de reference ; C41.17 ne publie que ses intervalles disjoints. */
  local freightMark = (profile != null && !PROFILE_ROAD_FREIGHT && !PROFILE_ROAD_FREIGHT_TOWN)
      ? OpexOpsMeasureBegin() : null;
  if (ROAD_FREIGHT_DIST_BANDS && targetKind == null && targetId < 0) {
    /* ROAD1Y : bandes longues d'abord ; la premiere bande non vide l'emporte. */
    try {
      for (local band = 0; band < ROAD_FREIGHT_BAND_LIMITS.len(); band++) {
        local before = all.len();
        ROAD_FREIGHT_ACTIVE_BAND = band;
        OpexRoadFreightCandidates(catalog, lines, all, stats, abandonedPairs, profile, freightCargo,
                                  targetKind, targetId);
        ROAD_FREIGHT_ACTIVE_BAND = -1;
        if (all.len() > before) break;
      }
    } catch (e) {
      ROAD_FREIGHT_ACTIVE_BAND = -1;
      throw e;
    }
  } else {
    ROAD_FREIGHT_ACTIVE_BAND = -1;
    OpexRoadFreightCandidates(catalog, lines, all, stats, abandonedPairs, profile, freightCargo,
                              targetKind, targetId);
  }
  if (ROAD_SOLO_PAX_ENABLED)
    OpexRoadSoloPaxCandidates(catalog, lines, all, stats, abandonedPairs, targetKind, targetId);
  /* ROAD100-29 : diagnostics seulement. Aucun ajout dans `all`, donc TopK,
   * classement, projet et chantier restent exactement ceux d'avant. */
  if (freightMark != null) {
    profile.freightOps += OpexOpsMeasureEnd(freightMark);
  }
  local ops = budget.end("cand_road");

  if (targetKind != null && targetId >= 0) {
    local targeted = [];
    foreach (candidate in all) {
      local touches = false;
      if (targetKind == "town") {
        touches = (("srcTown" in candidate) && candidate.srcTown == targetId)
            || (("dstTown" in candidate) && candidate.dstTown == targetId)
            || (("extensionTown" in candidate) && candidate.extensionTown == targetId);
      } else if (targetKind == "industry") {
        touches = (("srcIndustry" in candidate) && candidate.srcIndustry == targetId)
            || (("dstIndustry" in candidate) && candidate.dstIndustry == targetId)
            || (("src" in candidate) && AIMap.IsValidTile(candidate.src)
                && AIIndustry.GetIndustryID(candidate.src) == targetId)
            || (("dst" in candidate) && AIMap.IsValidTile(candidate.dst)
                && AIIndustry.GetIndustryID(candidate.dst) == targetId);
      }
      if (touches) targeted.append(candidate);
    }
    all = targeted;
  }

  local topKMark = profile != null ? OpexOpsMeasureBegin() : null;
  local best = OpexTopK(all, ROAD_TOP_K);
  if (profile != null) profile.topKOps += OpexOpsMeasureEnd(topKMark);

  if (PROBE_BOTTLENECK_ENABLED) {
    if (stats.noMonthly > 0) OpexPoolPipelineRecordReject("road", "no_monthly", stats.noMonthly);
    if (stats.noEngine > 0) OpexPoolPipelineRecordReject("road", "no_engine", stats.noEngine);
    if (stats.townRejected > 0) OpexPoolPipelineRecordReject("road", "town_rejected", stats.townRejected);
    if (stats.townAcceptancePrefiltered > 0) OpexPoolPipelineRecordReject("road", "town_rejected", stats.townAcceptancePrefiltered);
    if (stats.economicsUnavailable > 0) OpexPoolPipelineRecordReject("road", "economics_unavailable", stats.economicsUnavailable);
    if (stats.profitNonPositive > 0) OpexPoolPipelineRecordReject("road", "profit_nonpositive", stats.profitNonPositive);
    if (stats.roadDistanceShort > 0) OpexPoolPipelineRecordReject("road", "distance_short", stats.roadDistanceShort);
    if (stats.roadDistanceLong > 0) OpexPoolPipelineRecordReject("road", "distance_long", stats.roadDistanceLong);
    OpexPoolPipelineRecordProduced("road", all.len(), best.len());
  }

  if (DECISION_LOG) {
    OpexDecide("VIVIER_GEN", "mode=road produced=" + stats.pairsInBand + " kept=" + all.len());
    if (stats.noMonthly > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_no_monthly n=" + stats.noMonthly);
    }
    if (stats.noEngine > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_no_engine n=" + stats.noEngine);
    }
    if (stats.townRejected > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_town_rejected n=" + stats.townRejected);
    }
    if (stats.townAcceptancePrefiltered > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_town_acceptance_prefiltered n=" + stats.townAcceptancePrefiltered);
    }
    if (stats.economicsUnavailable > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_economics_unavailable n=" + stats.economicsUnavailable);
    }
    if (stats.profitNonPositive > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_profit_non_positive n=" + stats.profitNonPositive);
    }
    if (stats.profitBelowFloorKept > 0) {
      OpexDecide("VIVIER_RETAINED", "reason=road_profit_below_floor n=" + stats.profitBelowFloorKept);
    }
    if (stats.roadDistanceShort > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_distance_short n=" + stats.roadDistanceShort);
    }
    if (stats.roadDistanceLong > 0) {
      OpexDecide("VIVIER_REJECT", "reason=road_distance_long n=" + stats.roadDistanceLong);
    }
  }

  /* Le cout de CETTE annee, pas le cumul : budget.get() totalise depuis le debut de la partie, et
   * c'est le debit annuel qui dit si la generation routiere merite sa place. Il est paye meme les
   * annees ou rien n'est bati, donc le panneau RN le porte sans condition (main.nut). */
  return { all = all.len(), candidates = all, best = best,
           stats = stats, opcodes = ops, profile = profile };
}

/* Rehausse la reputation municipale aupres de l'autorite locale en plantant des arbres.
 * Cout : ~40 GBP par arbre, gain : +7 points de note par arbre plante (plafond standard +220).
 * Empeche le blocage ERR_LOCAL_AUTHORITY_REFUSES lors des constructions urbaines. */
function OpexBoostTownRating(townId, targetRating = 700, maxTrees = 35)
{
  /* Le plafond 35 arbres et le rayon 7 ci-dessous sont des choix historiques,
   * distincts du gain/plafond de note du moteur documentes plus bas
   * (revue 07/12 etape 09 P3-4 : aucune calibration de ces deux budgets). */
  if (!AITown.IsValidTown(townId)) return;
  /* [!] AITown.GetRating rend un ENUM de 0 a 8 (script_town.hpp:83 : NONE, APPALLING, VERY_POOR,
   * POOR, MEDIOCRE, GOOD, VERY_GOOD, EXCELLENT, OUTSTANDING), PAS la note brute -1000..1000.
   * Le garde historique comparait cet enum aux `targetRating` 100/700/800 passes par les
   * appelants : la condition etait donc TOUJOURS fausse et la fonction plantait `maxTrees`
   * arbres a chaque appel, quelle que soit la note deja acquise.
   *
   * Planter ne sert qu'en dessous de RATING_TREE_MAXIMUM = 220 en note brute : tree_cmd.cpp:591
   * appelle ChangeTownRating(t, +7, 220), qui ne monte la note que `if (rating < max)`. Au-dessus,
   * chaque arbre est une depense a rendement strictement nul. 220 tombe juste au-dessus de
   * l'echelon MEDIOCRE (note brute <= 200), d'ou le plafond ci-dessous.
   *
   * `targetRating` n'est plus lu : aucun appelant ne peut exprimer un seuil utile sur cette
   * echelle. Le parametre reste dans la signature pour ne pas toucher aux quatre sites d'appel.
   *
   * Effet au reglage par defaut : AUCUN. La plantation preventive est coupee (tree_planting = 0)
   * et le seul appel vivant est le recours reactif de builder_air.nut, ou la ville vient
   * precisement de refuser -- donc note brute <= -200, tres en dessous du plafond. Ce correctif
   * repare la plantation preventive pour le jour ou on la remesure : c'est le garde mort qui
   * explique mecaniquement son -22,1 % de valeur (info.nut, tree_planting). */
  local currentRating = AITown.GetRating(townId, AICompany.COMPANY_SELF);
  if (currentRating != AITown.TOWN_RATING_NONE &&
      currentRating > AITown.TOWN_RATING_MEDIOCRE) return;

  local center = AITown.GetLocation(townId);
  local planted = 0;
  local radius = 7;

  for (local dx = -radius; dx <= radius && planted < maxTrees; dx++) {
    for (local dy = -radius; dy <= radius && planted < maxTrees; dy++) {
      local tile = center + AIMap.GetTileIndex(dx, dy);
      if (!AIMap.IsValidTile(tile)) continue;
      if (AITile.GetClosestTown(tile) != townId) continue;
      if (AITile.IsBuildable(tile)) {
        if (AITile.PlantTree(tile)) {
          planted++;
        }
      }
    }
  }
}

/* C42 : Verifie si une offre de subvention est deja couverte par une ligne du reseau (tout mode).
 * Recherche toujours dynamiquement dans les lignes actives vivantes (sans cache fige pour survivre a la mise au rebut). */
function OpexSubsidyMatchingLineId(sub, lines)
{
  if (sub == null || lines == null) return -1;

  local cargo = sub.cargo;
  local srcType = sub.srcType;
  local srcId = sub.srcId;
  local dstType = sub.dstType;
  local dstId = sub.dstId;

  foreach (line in lines) {
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("cargo" in line) || line.cargo != cargo) continue;
    local tA = ("srcTown" in line && line.srcTown >= 0) ? line.srcTown : (("originA" in line && AIMap.IsValidTile(line.originA)) ? AITile.GetClosestTown(line.originA) : -1);
    local tB = ("dstTown" in line && line.dstTown >= 0) ? line.dstTown : (("originB" in line && AIMap.IsValidTile(line.originB)) ? AITile.GetClosestTown(line.originB) : -1);

    // Liaison ville <-> ville (passagers, courrier, valeurs) : verification bidirectionnelle
    if (srcType == AISubsidy.SPT_TOWN && dstType == AISubsidy.SPT_TOWN) {
      if ((tA == srcId && tB == dstId) || (tA == dstId && tB == srcId)) return line.lineId;
    } else {
      local mSrc = false;
      local mDst = false;
      if (srcType == AISubsidy.SPT_INDUSTRY && ("srcIndustry" in line) && line.srcIndustry == srcId) mSrc = true;
      else if (srcType == AISubsidy.SPT_TOWN && tA == srcId) mSrc = true;
      if (dstType == AISubsidy.SPT_INDUSTRY && ("dstIndustry" in line) && line.dstIndustry == dstId) mDst = true;
      else if (dstType == AISubsidy.SPT_TOWN && tB == dstId) mDst = true;
      if (mSrc && mDst) return line.lineId;
    }
  }
  return -1;
}

/* C42 : Estimation physique du delai de mise en service jusqu'a la 1ere livraison (spec C42, docs/cible.md S5-6) :
 * - 30j de latence d'arbitrage portefeuille (attente du tour de batch mensuel)
 * - 30j pour sortie depot et premier chargement complet a l'arret source
 * - 10j de marge de voirie, carrefours et trafic
 * - oneWayDays : temps de trajet physique aller simple calcule par OpexRoadLineEconomics.
 * Repli minimum si oneWayDays inconnu : 75j. Ces 70/75 jours sont l'hypothese C42
 * ci-dessus, pas une duree mesuree ici (revue 07/12 etape 09 P3-4). */
function OpexSubsidyChantierDays(oneWayDays = -1)
{
  local setupDays = 70; // 30j cycle + 30j chargement/depot + 10j marge
  if (oneWayDays > 0) return setupDays + oneWayDays;
  return 75;
}

/* C42 : Genere des candidats de portefeuille pour les offres de subvention actives.
 * Une subvention multiplie les revenus par subsidy_multiplier (1.5x a 4x) pendant
 * difficulty.subsidy_duration annees (0 a 5000 annees, defaut 1 an) des la premiere livraison.
 * Les filtres 30 jours restants, population 150 et quatre lignes par ville sont des
 * heuristiques C42, sans calibration citee par la revue 07/12 etape 09 P3-4.
 * Les replis de production pop*15/100 (voyageurs) et pop*20/100 (autres cargos)
 * sont egalement historiques : ils ne lisent pas la formule des maisons du moteur. */
function OpexGenerateSubsidyCandidates(catalog, lines, activeSubsidies, stats, abandonedPairs)
{
  local candidates = [];
  if (activeSubsidies == null || activeSubsidies.len() == 0) return candidates;
  local today = AIDate.GetCurrentDate();
  local roadBounds = OpexCatalogBounds(catalog);

  // Multiplicateur de la partie : difficulty.subsidy_multiplier (0->1.5x, 1->2x, 2->3x, 3->4x)
  local rawMult = AIGameSettings.IsValid("difficulty.subsidy_multiplier")
      ? AIGameSettings.GetValue("difficulty.subsidy_multiplier") : 1;
  local multiplier = (rawMult == 0) ? 1.5 : (rawMult + 1.0);

  // Duree de la subvention : difficulty.subsidy_duration (0 a 5000 annees, defaut 1 an)
  local subsidyDuration = AIGameSettings.IsValid("difficulty.subsidy_duration")
      ? AIGameSettings.GetValue("difficulty.subsidy_duration") : 1;
  if (subsidyDuration <= 0) {
    multiplier = 1.0;
    subsidyDuration = 0;
  }

  foreach (subId, sub in activeSubsidies) {
    if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)) continue;

    // Garde 1 : Verification rapide de peremption absolue (> 30j minimum)
    local daysLeft = sub.expDate - today;
    if (daysLeft <= 30) continue;

    // Garde 2 : Disponibilite du vehicule dans le catalogue routier
    local cargo = sub.cargo;
    if (!(cargo in catalog.roadEngineByCargo)) continue;
    local engine = catalog.roadEngineByCargo[cargo];
    if (engine == null) continue;

    // Garde 3 : Localisation source et destination
    local srcTile = -1;
    local dstTile = -1;
    local srcTown = -1;
    local dstTown = -1;

    if (sub.srcType == AISubsidy.SPT_TOWN) {
      if (!AITown.IsValidTown(sub.srcId)) continue;
      srcTile = AITown.GetLocation(sub.srcId);
      srcTown = sub.srcId;
    } else if (sub.srcType == AISubsidy.SPT_INDUSTRY) {
      if (!AIIndustry.IsValidIndustry(sub.srcId)) continue;
      srcTile = AIIndustry.GetLocation(sub.srcId);
    }

    if (sub.dstType == AISubsidy.SPT_TOWN) {
      if (!AITown.IsValidTown(sub.dstId)) continue;
      dstTile = AITown.GetLocation(sub.dstId);
      dstTown = sub.dstId;
    } else if (sub.dstType == AISubsidy.SPT_INDUSTRY) {
      if (!AIIndustry.IsValidIndustry(sub.dstId)) continue;
      dstTile = AIIndustry.GetLocation(sub.dstId);
    }

    if (!AIMap.IsValidTile(srcTile) || !AIMap.IsValidTile(dstTile)) continue;

    // Garde 4 : Production source et acceptation destination
    local isPax = AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS);
    local kind = isPax ? "pax" : "freight";
    local monthlyProd = 0;

    // 4a. Production a la source
    if (sub.srcType == AISubsidy.SPT_INDUSTRY) {
      if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(sub.srcId, srcTile)) continue;
      monthlyProd = AIIndustry.GetLastMonthProduction(sub.srcId, cargo);
      if (monthlyProd <= 0) continue;
    } else {
      local pop = AITown.GetPopulation(sub.srcId);
      if (pop < 150) continue;
      monthlyProd = AITown.GetLastMonthProduction(sub.srcId, cargo);
      if (monthlyProd <= 0) {
        monthlyProd = isPax ? (pop * 15) / 100 : 20;
      }
      if (monthlyProd <= 0) monthlyProd = 20;
    }

    // 4b. Acceptation a la destination (systematique, cf. C42 revue [P2])
    if (sub.dstType == AISubsidy.SPT_INDUSTRY) {
      if (!AIIndustry.IsCargoAccepted(sub.dstId, cargo)) continue;
    } else if (sub.dstType == AISubsidy.SPT_TOWN && !isPax) {
      local truckRadius = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
      if (AITile.GetCargoAcceptance(dstTile, cargo, 1, 1, truckRadius) < ROAD_ACCEPTANCE_FULL_UNIT) continue;
    }

    // Garde 5 : Distance Manhattan dans les bornes routieres
    local distance = AIMap.DistanceManhattan(srcTile, dstTile);
    local maxDist = ("roadGenMax" in roadBounds) ? roadBounds.roadGenMax : roadBounds.roadMax;
    if (distance < roadBounds.roadMin || distance > maxDist) continue;

    // Garde 6 : Liaison deja desservie par le reseau ou abandonnee
    if (abandonedPairs != null) {
      local aKey = "subsidy|" + subId;
      if (aKey in abandonedPairs) continue;
    }

    // 6a. Offre deja couverte par une ligne existante (tout mode confondu : air, rail, route)
    local matched = OpexSubsidyMatchingLineId(sub, lines);
    if (matched >= 0) continue;

    // 6b. Ligne de meme subId deja batie par OpexAI
    local alreadyServed = false;
    foreach (l in lines) {
      if (("isSubsidy" in l) && l.isSubsidy && ("subsidyId" in l) && l.subsidyId == subId) {
        alreadyServed = true;
        break;
      }
    }
    if (alreadyServed) continue;

    // 6c. Gardes physiques routieres : ne pas generer de candidat qui sera refuse au batch
    if (isPax) {
      if (OpexRoadPairServed(lines, srcTile, dstTile)) continue;
      if (OpexTownRoadLineCount(lines, srcTile) >= 4 || OpexTownRoadLineCount(lines, dstTile) >= 4) continue;
    } else {
      if (OpexOriginServed(lines, srcTile, true) || OpexOriginServed(lines, dstTile, true)) continue;
    }

    // Evaluation economique de base
    local economics = OpexRoadLineEconomics(catalog, cargo, distance, monthlyProd, engine, kind);
    if (economics == null || economics.profitAnnual <= 0) continue;

    // Garde temporelle physique : comparaison au temps de chantier estime (spec C42)
    local chantierDays = OpexSubsidyChantierDays(economics.oneWayDays);
    if (daysLeft < chantierDays) continue;
    local slackDays = daysLeft - chantierDays;

    // Horizon d'amortissement (tau) du projet pour lisser le bonus temporaire
    local baseRev = economics.revenueAnnual;
    local baseProfit = economics.profitAnnual;
    local totalCapital = economics.capital + (("immobilise" in economics) ? economics.immobilise : 0);
    local tauYears = (baseProfit > 0 && totalCapital > 0) ? (totalCapital.tofloat() / baseProfit) : 1.0;
    if (tauYears < 1.0) tauYears = 1.0;

    // Couverture du bonus sur l'horizon d'amortissement :
    // Si subsidyDuration >= tau, le bonus couvre 100% de la periode de retour sur investissement.
    // Si subsidyDuration < tau, le bonus n'est percu que sur une fraction (subsidyDuration / tau) de l'horizon.
    local bonusCoverage = (subsidyDuration > 0)
        ? ((subsidyDuration.tofloat() < tauYears) ? (subsidyDuration.tofloat() / tauYears) : 1.0)
        : 0.0;
    local effectiveMultiplier = 1.0 + (multiplier - 1.0) * bonusCoverage;

    local subRev = (baseRev * effectiveMultiplier).tointeger();
    local subProfit = subRev - economics.runningAnnual - economics.amortAnnual;
    if (subProfit <= 0) continue;

    local freightBonus = 100;
    local effectiveRoi = (subProfit > 0 && totalCapital > 0) ? (subProfit * 1000) / totalCapital : 0;
    local iterations = OpexRoadIterations(distance);

    candidates.append({
      mode = "road",
      kind = kind,
      cargo = cargo,
      src = srcTile,
      dst = dstTile,
      srcTown = srcTown,
      dstTown = dstTown,
      distance = distance,
      monthly = monthlyProd,
      engine = engine,
      vehiclesForVolume = economics.vehiclesForVolume,
      roadBerthCapacity = economics.roadBerthCapacity,
      roadVehicleCap = economics.roadVehicleCap,
      trains = economics.trains,
      carried = economics.carried,
      capital = economics.capital,
      immobilise = ("immobilise" in economics) ? economics.immobilise : 0,
      roi = effectiveRoi,
      freightBonus = freightBonus,
      isTransformer = false,
      baseProfitAnnual = economics.profitAnnual,
      baseRevenueAnnual = economics.revenueAnnual,
      baseRoi = economics.roi,
      subsidyProfitAnnual = subProfit,
      subsidyRevenueAnnual = subRev,
      subsidyRoi = effectiveRoi,
      profitAnnual = subProfit,
      revenueAnnual = subRev,
      runningAnnual = economics.runningAnnual,
      amortAnnual = economics.amortAnnual,
      oneWayDays = economics.oneWayDays,
      effectiveSpeed = economics.effectiveSpeed,
      iterations = iterations,
      ratio = iterations > 0 ? (subProfit * 1000) / iterations : 0,
      isSubsidy = true,
      subsidyId = subId,
      subsidyMultiplier = multiplier,
      subsidyDuration = subsidyDuration,
      effectiveMultiplier = effectiveMultiplier,
      daysLeft = daysLeft,
      chantierDays = chantierDays,
      slackDays = slackDays
    });

    if (DECISION_LOG) {
      OpexDecide("SUBSIDY_CANDIDATE", "sub=" + subId + " cargo=" + AICargo.GetCargoLabel(cargo)
                 + " dist=" + distance + " mult=" + multiplier + " dur=" + subsidyDuration
                 + " effMult=" + effectiveMultiplier + " daysLeft=" + daysLeft
                 + " chantier=" + chantierDays + " slack=" + slackDays
                 + " profit=" + subProfit + " roi=" + effectiveRoi + " cap=" + economics.capital);
    }
  }

  return candidates;
}
