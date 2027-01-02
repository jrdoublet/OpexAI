// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Revenus du transport aerien et choix du modele d'avion. */
/* Revenu par passager transporte. Le courrier reste un forfait de 15 % du tarif postal. */
function OpexAirFarePerPax(catalog, plane, distance, incomeDays)
{
  local paxIncome = AICargo.GetCargoIncome(catalog.paxCargo, distance, incomeDays);
  local totalIncomePerUnit = paxIncome;
  if (("mailCargo" in catalog) && catalog.mailCargo >= 0) {
    local mailIncome = AICargo.GetCargoIncome(catalog.mailCargo, distance, incomeDays);
    local mailPct = 15;
    totalIncomePerUnit = paxIncome + (mailIncome * mailPct) / 100;
  }
  return (totalIncomePerUnit * AIR_PAX_REVENUE_CALIBRATION_PCT) / 100.0;
}

function OpexAirPhysicalPaymentDays(trip)
{
  if (trip == null || !("physicalOneWayDays" in trip)
      || trip.physicalOneWayDays <= 0.0) return 1;
  local days = trip.physicalOneWayDays.tointeger();
  if (days.tofloat() < trip.physicalOneWayDays) days++;
  return days > 0 ? days : 1;
}

/* aerien : type physique de l'aeroport a une extremite du plan. */
function OpexAirEndpointAirportType(plan, which)
{
  if (plan == null || !("airport" in plan) || plan.airport == null) return AIAirport.AT_SMALL;
  local site = which == 0 ? plan.siteA : plan.siteB;
  local reused = which == 0 ? (("reuseA" in plan) && plan.reuseA) : (("reuseB" in plan) && plan.reuseB);
  if (reused && site != null && ("anchor" in site) && AIAirport.IsAirportTile(site.anchor)) {
    return AIAirport.GetAirportType(site.anchor);
  }
  return plan.airport.type;
}

/* aerien : socle physique d'un leg. Ce helper est partage avec la sonde de trafic
 * afin que le residu appris compare exactement la meme cinematique que celle
 * utilisee au scoring. Aucun terme appris ne depend du moteur.
 * Les 8 tuiles de repli, le facteur d'emprise 2/3 et les 300 ticks de manoeuvre sont
 * des approximations historiques ; on ne dispose pas
 * de derivation complete de ces valeurs depuis les mouvements de chaque aeroport. */
function OpexAirPhysicalOneWayDaysBySpeed(distance, speed, typeA, typeB,
                                             groundTiles = -1.0, ticksPerDay = 0.0)
{
  if (distance <= 0 || speed <= 0) return null;
  local effectiveSpeed = speed.tofloat();
  if (effectiveSpeed < 1.0) effectiveSpeed = 1.0;
  local flightDays = distance.tofloat() / (0.036 * effectiveSpeed);
  local ground = groundTiles;
  if (ground < 0.0) {
    ground = 8.0;
    if (typeA != null && typeB != null && OpexAirTypeKnown(typeA)
        && OpexAirTypeKnown(typeB)) {
      ground = (AIAirport.GetAirportWidth(typeA) + AIAirport.GetAirportHeight(typeA)
                + AIAirport.GetAirportWidth(typeB) + AIAirport.GetAirportHeight(typeB)).tofloat();
      ground = ground * 2.0 / 3.0;
    }
  }
  local tpd = ticksPerDay > 0.0 ? ticksPerDay : OpexTicksPerDay(null);
  local taxiSpeed = effectiveSpeed < 50.0 ? effectiveSpeed : 50.0;
  local maneuverDays = ground * OpexDaysPerTile(taxiSpeed, tpd) + 300.0 / tpd;
  local oneWayDays = flightDays + maneuverDays;
  if (oneWayDays < 1.0) oneWayDays = 1.0;
  return { flightDays = flightDays, maneuverDays = maneuverDays, oneWayDays = oneWayDays };
}

function OpexAirPhysicalOneWayDays(distance, engineId, typeA, typeB)
{
  if (distance <= 0 || !AIEngine.IsValidEngine(engineId)) return null;
  return OpexAirPhysicalOneWayDaysBySpeed(
      distance, AIEngine.GetMaxSpeed(engineId), typeA, typeB);
}

/* Station reutilisee d'un endpoint de plan. Un site neuf n'a volontairement
 * aucun delai appris : il reste sur le cold-start physique. */
function OpexAirHubStationId(site, reused)
{
  if (!reused || site == null) return -1;
  local stationId = ("stationId" in site) ? site.stationId : -1;
  if (!AIStation.IsValidStation(stationId) && ("anchor" in site)
      && AIMap.IsValidTile(site.anchor)) {
    stationId = AIStation.GetStationID(site.anchor);
  }
  return AIStation.IsValidStation(stationId) ? stationId : -1;
}

function OpexAirHubDelayState(stationId)
{
  if (!AIStation.IsValidStation(stationId) || !(stationId in OPEX_AIR_HUB_DELAY_STATE)) return null;
  local state = OPEX_AIR_HUB_DELAY_STATE[stationId];
  if (state == null || !("lastUpdate" in state) || state.lastUpdate < 0
      || !("lastWindowN" in state) || state.lastWindowN < OPEX_AIR_HUB_DELAY_MIN_OBS) return null;
  return state;
}

function OpexAirHubDelayDays(stationId)
{
  local state = OpexAirHubDelayState(stationId);
  return state != null && ("days" in state) && state.days > 0.0 ? state.days : 0.0;
}

/* Estimation prudente de soute MAIL avant la premiere observation en jeu,
 * pour eviter le biais asymetrique entre un ancien modele deja observe et un
 * nouveau modele non observe (sinon 0 MAIL au demarrage a froid). */
function OpexAirColdStartMailCapacity(paxCapacity)
{
  if (paxCapacity < 8) return 0;
  local est = (paxCapacity / 8).tointeger();
  return est > 0 ? est : 0;
}

/* Valeur d'echec de AIStation.GetCargoRating (NoAI 15). */
const OPEX_AIR_UNKNOWN_RATING = -1;

/* Invariants du projet aerien : calcules une seule fois avant le scan moteur.
 * Aucun champ ci-dessous ne depend du moteur ni du nombre d'avions. */
function OpexAirPrepareEngineStatic(catalog, plan)
{
  if (catalog == null || plan == null || !("airRouteDemand" in plan)
      || !("siteA" in plan) || !("siteB" in plan)
      || !("airport" in plan) || plan.airport == null) return null;
  if (("sharedAircraftInputs" in plan) && plan.sharedAircraftInputs != null) {
    return plan.sharedAircraftInputs;
  }
  local typeA = OpexAirEndpointAirportType(plan, 0);
  local typeB = OpexAirEndpointAirportType(plan, 1);
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  local stationA = OpexAirHubStationId(plan.siteA, reuseA);
  local stationB = OpexAirHubStationId(plan.siteB, reuseB);
  local delayStateA = OpexAirHubDelayState(stationA);
  local delayStateB = OpexAirHubDelayState(stationB);
  local paymentDistance = AIMap.DistanceManhattan(plan.siteA.anchor, plan.siteB.anchor);
  if (paymentDistance < 1) paymentDistance = plan.distance;
  local newAirportCount = (reuseA ? 0 : 1) + (reuseB ? 0 : 1);
  local infrastructureMaintenance = AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0;
  local demand = plan.airRouteDemand;
  local decisionKDec = OpexGetCachedDiscountFactor();
  if (decisionKDec < 0) decisionKDec = 0;
  local runwayServiceDaysA = OpexAirRunwayServiceDays(typeA);
  local runwayServiceDaysB = OpexAirRunwayServiceDays(typeB);
  local emptyService = {
    pickupRate = 0.0, paxRate = 0.0, mailRate = 0.0,
    paxIncome = 0.0, mailIncome = 0.0, lines = 0, vehicles = 0
  };
  local serviceA = ("airStationServiceA" in plan) ? plan.airStationServiceA : emptyService;
  local serviceB = ("airStationServiceB" in plan) ? plan.airStationServiceB : emptyService;
  local runwayRateA = runwayServiceDaysA > 0.0 ? 1.0 / runwayServiceDaysA : 0.0;
  local runwayRateB = runwayServiceDaysB > 0.0 ? 1.0 / runwayServiceDaysB : 0.0;
  /* Cle absente = note inconnue NoAI. Debit nul aussi au defaut (rating <= 0).
   * Une mesure de 0 % a, elle, un milieu d'intervalle non nul en octets. */
  local currentPaxRatingA = ("currentPaxRatingA" in demand) ? demand.currentPaxRatingA : OPEX_AIR_UNKNOWN_RATING;
  local currentPaxRatingB = ("currentPaxRatingB" in demand) ? demand.currentPaxRatingB : OPEX_AIR_UNKNOWN_RATING;
  local currentMailRatingA = ("currentMailRatingA" in demand) ? demand.currentMailRatingA : OPEX_AIR_UNKNOWN_RATING;
  local currentMailRatingB = ("currentMailRatingB" in demand) ? demand.currentMailRatingB : OPEX_AIR_UNKNOWN_RATING;
  local paxCompetitionA = ("paxCompetitionA" in demand) ? demand.paxCompetitionA : null;
  local paxCompetitionB = ("paxCompetitionB" in demand) ? demand.paxCompetitionB : null;
  local mailCompetitionA = ("mailCompetitionA" in demand) ? demand.mailCompetitionA : null;
  local mailCompetitionB = ("mailCompetitionB" in demand) ? demand.mailCompetitionB : null;
  local paxRawA = ("paxRawA" in demand) ? demand.paxRawA : demand.paxA;
  local paxRawB = ("paxRawB" in demand) ? demand.paxRawB : demand.paxB;
  local mailRawA = ("mailRawA" in demand) ? demand.mailRawA : demand.mailA;
  local mailRawB = ("mailRawB" in demand) ? demand.mailRawB : demand.mailB;
  local existingPaxBeforeA = reuseA ? OpexAirExistingMonthlyBefore(
      paxRawA, currentPaxRatingA, paxCompetitionA,
      serviceA.pickupRate, serviceA.paxRate, runwayRateA) : 0.0;
  local existingPaxBeforeB = reuseB ? OpexAirExistingMonthlyBefore(
      paxRawB, currentPaxRatingB, paxCompetitionB,
      serviceB.pickupRate, serviceB.paxRate, runwayRateB) : 0.0;
  local existingMailBeforeA = reuseA ? OpexAirExistingMonthlyBefore(
      mailRawA, currentMailRatingA, mailCompetitionA,
      serviceA.pickupRate, serviceA.mailRate, runwayRateA) : 0.0;
  local existingMailBeforeB = reuseB ? OpexAirExistingMonthlyBefore(
      mailRawB, currentMailRatingB, mailCompetitionB,
      serviceB.pickupRate, serviceB.mailRate, runwayRateB) : 0.0;
  local maneuverGroundTiles = 8.0;
  if (OpexAirTypeKnown(typeA) && OpexAirTypeKnown(typeB)) {
    maneuverGroundTiles = (AIAirport.GetAirportWidth(typeA) + AIAirport.GetAirportHeight(typeA)
        + AIAirport.GetAirportWidth(typeB) + AIAirport.GetAirportHeight(typeB)).tofloat();
    maneuverGroundTiles = maneuverGroundTiles * 2.0 / 3.0;
  }
  local state = {
    airportTypeA = typeA, airportTypeB = typeB,
    hubDelayA = delayStateA != null ? delayStateA.days : 0.0,
    hubDelayB = delayStateB != null ? delayStateB.days : 0.0,
    hubDelayObsA = delayStateA != null ? delayStateA.observations : 0,
    hubDelayObsB = delayStateB != null ? delayStateB.observations : 0,
    hubDelayWindowObsA = delayStateA != null ? delayStateA.lastWindowN : 0,
    hubDelayWindowObsB = delayStateB != null ? delayStateB.lastWindowN : 0,
    hubDelayVarianceA = delayStateA != null ? delayStateA.variance : 0.0,
    hubDelayVarianceB = delayStateB != null ? delayStateB.variance : 0.0,
    paymentDistance = paymentDistance,
    newAirportCount = newAirportCount,
    airportMaintenanceAnnual = infrastructureMaintenance
        ? 12 * newAirportCount * plan.airport.maintenance : 0,
    airportAmortAnnual = (newAirportCount * plan.airport.price * INFRA_AMORT_PCT / 100) / 30,
    airportCapital = newAirportCount * plan.airport.price,
    decisionKDec = decisionKDec,
    statueRatingA = OpexAirStatueRatingPoints(plan.siteA.town),
    statueRatingB = OpexAirStatueRatingPoints(plan.siteB.town),
    runwayServiceDaysA = runwayServiceDaysA,
    runwayServiceDaysB = runwayServiceDaysB,
    runwayRateA = runwayRateA,
    runwayRateB = runwayRateB,
    maneuverGroundTiles = maneuverGroundTiles,
    ticksPerDay = OpexTicksPerDay(null),
    paxRawA = paxRawA, paxRawB = paxRawB,
    mailRawA = mailRawA, mailRawB = mailRawB,
    existingPaxBeforeA = existingPaxBeforeA, existingPaxBeforeB = existingPaxBeforeB,
    existingMailBeforeA = existingMailBeforeA, existingMailBeforeB = existingMailBeforeB,
    existingPaxIncomeA = serviceA.paxIncome, existingPaxIncomeB = serviceB.paxIncome,
    existingMailIncomeA = serviceA.mailIncome, existingMailIncomeB = serviceB.mailIncome,
  };
  /* Devis de terrassement pour la sonde probe_air_finance_margin seulement.
   * Le capital reste le prix catalogue. Extremite reutilisee : niveau 0 en
   * calcul, champ -2. Devis -1 (nivellement de test impossible) : 0 livre
   * et quote_fail. */
  plan.sharedAircraftInputs <- state;
  return state;
}

/* aerien : cycle physique + adaptation stationnaire distinct du temps de paiement.
 * Un tour complet contient deux legs physiques et une contribution de delai
 * propre a chaque hub. Les deux delais sont identiques pour tous les moteurs. */
function OpexAirPhysicalTripModel(plan, plane)
{
  if (plan == null || plane == null || !("distance" in plan) || plan.distance <= 0
      || !("id" in plane)) return null;
  local engineStatic = ("sharedAircraftInputs" in plan) ? plan.sharedAircraftInputs : null;
  local typeA = engineStatic != null ? engineStatic.airportTypeA : OpexAirEndpointAirportType(plan, 0);
  local typeB = engineStatic != null ? engineStatic.airportTypeB : OpexAirEndpointAirportType(plan, 1);
  local speed = (("speed" in plane) && plane.speed > 0) ? plane.speed : 0;
  if (speed <= 0) {
    if (!AIEngine.IsValidEngine(plane.id)) return null;
    speed = AIEngine.GetMaxSpeed(plane.id);
  }
  local physical = engineStatic != null
      ? OpexAirPhysicalOneWayDaysBySpeed(plan.distance, speed, typeA, typeB,
          engineStatic.maneuverGroundTiles, engineStatic.ticksPerDay)
      : OpexAirPhysicalOneWayDaysBySpeed(plan.distance, speed, typeA, typeB);
  if (physical == null) return null;
  local delayStateA = null;
  local delayStateB = null;
  local hubDelayA = 0.0;
  local hubDelayB = 0.0;
  if (engineStatic != null) {
    hubDelayA = engineStatic.hubDelayA;
    hubDelayB = engineStatic.hubDelayB;
  } else {
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local stationA = OpexAirHubStationId(plan.siteA, reuseA);
    local stationB = OpexAirHubStationId(plan.siteB, reuseB);
    delayStateA = OpexAirHubDelayState(stationA);
    delayStateB = OpexAirHubDelayState(stationB);
    hubDelayA = delayStateA != null ? delayStateA.days : 0.0;
    hubDelayB = delayStateB != null ? delayStateB.days : 0.0;
  }
  local roundTripDays = 2.0 * physical.oneWayDays + hubDelayA + hubDelayB;
  local oneWayDays = roundTripDays / 2.0;
  return {
    flightDays = physical.flightDays, maneuverDays = physical.maneuverDays,
    physicalOneWayDays = physical.oneWayDays,
    hubDelayA = hubDelayA, hubDelayB = hubDelayB,
    hubDelayObsA = engineStatic != null ? engineStatic.hubDelayObsA : (delayStateA != null ? delayStateA.observations : 0),
    hubDelayObsB = engineStatic != null ? engineStatic.hubDelayObsB : (delayStateB != null ? delayStateB.observations : 0),
    hubDelayWindowObsA = engineStatic != null ? engineStatic.hubDelayWindowObsA : (delayStateA != null ? delayStateA.lastWindowN : 0),
    hubDelayWindowObsB = engineStatic != null ? engineStatic.hubDelayWindowObsB : (delayStateB != null ? delayStateB.lastWindowN : 0),
    hubDelayVarianceA = engineStatic != null ? engineStatic.hubDelayVarianceA : (delayStateA != null ? delayStateA.variance : 0.0),
    hubDelayVarianceB = engineStatic != null ? engineStatic.hubDelayVarianceB : (delayStateB != null ? delayStateB.variance : 0.0),
    oneWayDays = oneWayDays, roundTripDays = roundTripDays,
    airportTypeA = typeA, airportTypeB = typeB,
  };
}

/* aerien : temps de service de la ressource piste partagee, derive du source
 * OpenTTD 15.3. Retour 0 si le type n'est pas encore modele : mieux vaut ne
 * pas plafonner que fabriquer une capacite d'aeroport.
 *
 * AT_LARGE (City Airport) possede un unique bloc RunwayInOut. AirportSetBlocks
 * reserve le bloc AVANT d'entrer dans la position suivante et AirportClearBlock
 * le libere des que l'avion atteint la premiere position hors bloc. Le chemin
 * occupe est donc 8->9->10->11 au decollage et 13->14->15->17 a
 * l'atterrissage. Les coordonnees airport_movement donnent, par visite
 * complete, 260 pas pixel axiaux et 30 diagonaux.
 *
 * NoAI n'expose pas l'acceleration AIR. Pour rester mecanique et conservateur,
 * tous les segments occupes sont avances a SPEED_LIMIT_TAXI=50. Dans le vieux
 * mouvement vehicule, UpdateAircraftSpeed est appele deux fois/tick et
 * GetOldAdvanceSpeed applique speed*3/4 (division entiere) sur les axes.
 *
 * La phrase precedente decrit l'ancien calcul, inverse.
 * Le moteur rend `(direction & 1) ? speed : speed * 3 / 4` (vehicle_base.h:385)
 * et les directions impaires sont les axiales (map.cpp:150-157, _tileoffs_by_dir) :
 * pas axiaux a pleine vitesse, pas diagonaux a 3/4. Bit 1 d'air_review_fix :
 * sens du moteur et pas recomptes sur airport_movement.h
 * (OpexAirLargeRunwaySteps) ; a 0, calcul historique inchange. */
/* Coordonnees pixel des positions du City Airport (AT_LARGE) parcourues sous le
 * bloc RunwayInOut, copiees de _airport_moving_data_city (OpenTTD 15.3,
 * src/table/airport_movement.h:124-127 pour 08->11, :129-131 et :133 pour
 * 13->15 puis 17). Le chemin vient de _airport_fta_city (:516-527) : le bloc est
 * pris avant 8->9 et rendu a l'arrivee en 11 (bloc Nothing) ; repris avant 13->14 et
 * rendu a l'arrivee en 17 (bloc InWay) (AirportClearBlock, aircraft_cmd.cpp:1797-1808). */
OPEX_AIR_LARGE_RUNWAY_SEGMENTS <- [
  [[58, 71], [72, 85]],   // 08 Towards takeoff -> 09 Taxi to runway
  [[72, 85], [89, 85]],   // 09 -> 10 Taxi to start of runway
  [[89, 85], [3, 85]],    // 10 -> 11 Accelerate to end of runway
  [[177, 87], [89, 87]],  // 13 Fly to landing position -> 14 Going down for land
  [[89, 87], [20, 87]],   // 14 -> 15 Just landed, brake
  [[20, 87], [36, 71]],   // 15 -> 17 Taxi from runway to crossing
];
OPEX_AIR_LARGE_RUNWAY_STEPS <- null;

/* Pas pixel axiaux et diagonaux du parcours occupe : AircraftController avance
 * d'un pixel par pas dans la direction de GetDirectionTowards (vehicle.cpp:1789-1808),
 * diagonale tant que dx et dy sont tous deux non nuls, axiale ensuite.
 * Rend { axial = 260, diagonal = 30 } en 15.3 ; calcule une seule fois. */
function OpexAirLargeRunwaySteps()
{
  if (OPEX_AIR_LARGE_RUNWAY_STEPS != null) return OPEX_AIR_LARGE_RUNWAY_STEPS;
  local axial = 0;
  local diagonal = 0;
  foreach (segment in OPEX_AIR_LARGE_RUNWAY_SEGMENTS) {
    local dx = abs(segment[1][0] - segment[0][0]);
    local dy = abs(segment[1][1] - segment[0][1]);
    local both = dx < dy ? dx : dy;
    diagonal += both;
    axial += dx + dy - 2 * both;
  }
  OPEX_AIR_LARGE_RUNWAY_STEPS = { axial = axial, diagonal = diagonal };
  return OPEX_AIR_LARGE_RUNWAY_STEPS;
}

/* Constantes du moteur 15.3 reprises a l'identique (sans changement numerique) :
 * SPEED_LIMIT_TAXI (aircraft_cmd.cpp:631) ; deux appels d'AircraftEventHandler,
 * donc d'UpdateAircraftSpeed, par tick (aircraft_cmd.cpp:2148-2151) ; 256 unites
 * de progression par pas (vehicle_base.h:381, `spd >> 8` aircraft_cmd.cpp:699) ;
 * facteur 3/4 de GetOldAdvanceSpeed (vehicle_base.h:385). */
OPEX_AIR_SPEED_LIMIT_TAXI <- 50;
OPEX_AIR_MOVES_PER_TICK <- 2.0;
OPEX_AIR_PROGRESS_PER_STEP <- 256.0;

function OpexAirRunwayServiceDays(airportType)
{
  if (airportType != AIAirport.AT_LARGE) return 0.0;
  local ticksPerDay = OpexTicksPerDay(null).tofloat();
  if (ticksPerDay <= 0.0) return 0.0;
  local taxiSpeed = OPEX_AIR_SPEED_LIMIT_TAXI;
  local slowedProgress = ((taxiSpeed * 3) / 4).tofloat();
  local fullProgress = taxiSpeed.tofloat();
  local engineSense = (AIR_REVIEW_FIX & 1) != 0;
  local axialProgress = engineSense ? fullProgress : slowedProgress;
  local diagonalProgress = engineSense ? slowedProgress : fullProgress;
  local axialPixelsPerDay = OPEX_AIR_MOVES_PER_TICK * axialProgress * ticksPerDay / OPEX_AIR_PROGRESS_PER_STEP;
  local diagonalPixelsPerDay = OPEX_AIR_MOVES_PER_TICK * diagonalProgress * ticksPerDay / OPEX_AIR_PROGRESS_PER_STEP;
  if (axialPixelsPerDay <= 0.0 || diagonalPixelsPerDay <= 0.0) return 0.0;
  if (!engineSense) return 260.0 / axialPixelsPerDay + 30.0 / diagonalPixelsPerDay;
  local steps = OpexAirLargeRunwaySteps();
  return steps.axial / axialPixelsPerDay + steps.diagonal / diagonalPixelsPerDay;
}

/* aerien : service AIR deja present a une gare, exprime en visites/jour et
 * capacite/jour. Cette photo est calculee une fois par plan puis reutilisee
 * pour tous les nombres d'avions candidats. */
function OpexAirExistingStationService(catalog, site, lines)
{
  local out = {
    pickupRate = 0.0, paxRate = 0.0, mailRate = 0.0,
    paxIncome = 0.0, mailIncome = 0.0,
    lines = 0, vehicles = 0
  };
  local paxIncomeWeighted = 0.0;
  local paxIncomeWeight = 0.0;
  local mailIncomeWeighted = 0.0;
  local mailIncomeWeight = 0.0;
  if (catalog == null || site == null || lines == null || !("anchor" in site)
      || !AIMap.IsValidTile(site.anchor)) return out;
  local stationId = ("stationId" in site) ? site.stationId : AIStation.GetStationID(site.anchor);
  if (!AIStation.IsValidStation(stationId)) return out;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air") continue;
    local sidA = ("stationA" in line) ? OpexAirLineStationId(line, 0) : -1;
    local sidB = ("stationB" in line) ? OpexAirLineStationId(line, 1) : -1;
    if (sidA != stationId && sidB != stationId) continue;
    local distance = ("distance" in line) ? line.distance : 0;
    if (distance <= 0 && ("stationA" in line) && ("stationB" in line)) {
      distance = OpexFlightDistance(line.stationA, line.stationB);
    }
    if (distance <= 0) continue;
    local typeA = (("stationA" in line) && AIAirport.IsAirportTile(line.stationA))
        ? AIAirport.GetAirportType(line.stationA) : AIAirport.AT_SMALL;
    local typeB = (("stationB" in line) && AIAirport.IsAirportTile(line.stationB))
        ? AIAirport.GetAirportType(line.stationB) : AIAirport.AT_SMALL;
    local countedLine = false;
    local vehicles = ("vehicles" in line) && line.vehicles != null
        ? line.vehicles : ((("vehicle" in line) && AIVehicle.IsValidVehicle(line.vehicle)) ? [line.vehicle] : []);
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
      local engine = AIVehicle.GetEngineType(v);
      if (!AIEngine.IsValidEngine(engine)) continue;
      local physical = OpexAirPhysicalOneWayDays(distance, engine, typeA, typeB);
      if (physical == null) continue;
      local hubDelayA = OpexAirHubDelayDays(sidA);
      local hubDelayB = OpexAirHubDelayDays(sidB);
      local roundTrip = 2.0 * physical.oneWayDays + hubDelayA + hubDelayB;
      if (roundTrip <= 0.0) continue;
      local rate = 1.0 / roundTrip;
      local paxCap = AIVehicle.GetCapacity(v, catalog.paxCargo);
      if (paxCap < 0) paxCap = 0;
      local mailCap = (("mailCargo" in catalog) && catalog.mailCargo >= 0)
          ? AIVehicle.GetCapacity(v, catalog.mailCargo) : 0;
      if (mailCap < 0) mailCap = 0;
      local paymentDistance = distance;
      if (("stationA" in line) && ("stationB" in line)
          && AIMap.IsValidTile(line.stationA) && AIMap.IsValidTile(line.stationB)) {
        paymentDistance = AIMap.DistanceManhattan(line.stationA, line.stationB);
      }
      local speed = AIEngine.GetMaxSpeed(engine);
      if (speed < 1) speed = 1;
      local dayLengthFactor = ("GetDayLengthFactor" in AIDate) ? AIDate.GetDayLengthFactor() : 1;
      if (dayLengthFactor < 1) dayLengthFactor = 1;
      local incomeDays = ((distance + 30) * 664) / (speed * 24 * dayLengthFactor);
      if (incomeDays < 1) incomeDays = 1;
      local paxIncome = AICargo.GetCargoIncome(catalog.paxCargo, paymentDistance, incomeDays);
      local paxFlow = paxCap * rate;
      if (paxIncome >= 0 && paxFlow > 0.0) {
        paxIncomeWeighted += paxFlow * paxIncome;
        paxIncomeWeight += paxFlow;
      }
      local mailFlow = mailCap * rate;
      if (("mailCargo" in catalog) && catalog.mailCargo >= 0 && mailFlow > 0.0) {
        local mailIncome = AICargo.GetCargoIncome(catalog.mailCargo, paymentDistance, incomeDays);
        if (mailIncome >= 0) {
          mailIncomeWeighted += mailFlow * mailIncome;
          mailIncomeWeight += mailFlow;
        }
      }
      out.pickupRate += rate;
      out.paxRate += paxCap * rate;
      out.mailRate += mailCap * rate;
      out.vehicles++;
      countedLine = true;
    }
    if (countedLine) out.lines++;
  }
  if (paxIncomeWeight > 0.0) out.paxIncome = paxIncomeWeighted / paxIncomeWeight;
  if (mailIncomeWeight > 0.0) out.mailIncome = mailIncomeWeighted / mailIncomeWeight;
  return out;
}

/* Debit mensuel que les lignes deja presentes peuvent conserver avant l'ajout
 * du candidat. La demande allouee vient de la note observee de la gare; la
 * capacite vient du snapshot agrege et de la piste. */
function OpexAirExistingMonthlyBefore(rawMonthly, currentRating, competition,
                                       servicePickupRate, serviceCargoRate, runwayRate)
{
  if (rawMonthly <= 0 || servicePickupRate <= 0.0 || serviceCargoRate <= 0.0) return 0.0;
  local runwayScale = 1.0;
  if (runwayRate > 0.0 && servicePickupRate > runwayRate) runwayScale = runwayRate / servicePickupRate;
  local allocated = OpexAirStationAllocMonthly(rawMonthly, currentRating, competition);
  local capacityMonthly = serviceCargoRate * runwayScale * OpexEstimDaysPerMonth();
  return allocated < capacityMonthly ? allocated : capacityMonthly;
}

/* aerien : points de rating OpenTTD calculables avant construction.
 * Aucune ancre STATION_RATING_PCT n'entre ici. */
function OpexAirPickupRatingPoints(headwayDays)
{
  if (headwayDays <= 0.0) return 0.0;
  /* OpenTTD 15.3 met le rating a jour tous les 185 ticks, soit 2,5 jours
   * avec 74 ticks/jour. time_since_pickup parcourt donc les paliers
   * 130/95/50/25/0 aux seuils 3/6/12/21 updates entre deux visites.
   * Le projet a besoin du rating moyen sur le cycle, pas du palier atteint
   * juste avant la visite suivante : integrer exactement ces marches sur le
   * headway evite de simuler les updates une par une. */
  local h = headwayDays.tofloat();
  if (h <= 7.5) return 130.0;
  local area = 7.5 * 130.0;
  if (h <= 15.0) return (area + (h - 7.5) * 95.0) / h;
  area += 7.5 * 95.0;
  if (h <= 30.0) return (area + (h - 15.0) * 50.0) / h;
  area += 15.0 * 50.0;
  if (h <= 52.5) return (area + (h - 30.0) * 25.0) / h;
  area += 22.5 * 25.0;
  return area / h;
}

function OpexAirStockRatingPoints(waiting)
{
  local points = -90;
  if (waiting <= 1500) points += 55;
  if (waiting <= 1000) points += 35;
  if (waiting <= 600) points += 10;
  if (waiting <= 300) points += 20;
  if (waiting <= 100) points += 10;
  return points;
}

function OpexAirSpeedRatingPoints(plane)
{
  if (plane == null || !("id" in plane)) return 0;
  /* AIEngine.GetMaxSpeed AIR est deja divise par vehicle.plane_speed.
   * Reconstituer cached_max_speed avant GetSpeedOldUnits() = speed * 10 / 128. */
  local speed = (("speed" in plane) && plane.speed > 0) ? plane.speed.tofloat() : 0.0;
  if (speed <= 0.0) {
    if (!AIEngine.IsValidEngine(plane.id)) return 0;
    speed = AIEngine.GetMaxSpeed(plane.id).tofloat();
  }
  local oldSpeed = (speed
      * OpexPlaneSpeedDivisor() * 10.0 / 128.0).tointeger();
  if (oldSpeed > 255) oldSpeed = 255;
  return oldSpeed > 85 ? (oldSpeed - 85) / 4 : 0;
}

function OpexAirStatueRatingPoints(town)
{
  if (town == null || !("id" in town) || !AITown.IsValidTown(town.id)) return 0;
  return AITown.HasStatue(town.id) ? 26 : 0;
}

/* OpenTTD 15.3, station_cmd.cpp:4068-4071. Au defaut, meme appel et meme
 * addition litterale pour l'avion neuf. Sous estim_age, le terme commun aux
 * deux bouts inclut aussi l'ecart de prime par rapport au neuf. La fonction
 * de vitesse seule reste disponible pour la flotte en exploitation. */
const OPEX_AIR_FRESH_AGE_POINTS = 33;
OpexAirVehicleRatingOffset <- OpexAirSpeedRatingPoints;

/* La base de note inclut la prime d'age du vehicule.
 * Pour le stock, si une visite peut vider le cargo produit depuis la visite
 * precedente, waitingUpper est une borne mecanique du stock. Sinon le backlog
 * est structurellement croissant et prend la penalite maximale. La recherche
 * est finie car le stock donne six notes possibles. En cas de cycle autour
 * de la saturation, l'etat moyen est fixe par conservation du flux
 * (production offerte = capacite de service), sans coefficient appris. */
function OpexAirRatingTarget(plane, town, capturableMonthly, headwayDays, capacityPerVisit,
                             baseWithoutPickup = null, pointsOnly = false)
{
  local base = baseWithoutPickup;
  if (base == null) {
    base = OpexAirVehicleRatingOffset(plane) + OPEX_AIR_FRESH_AGE_POINTS + OpexAirStatueRatingPoints(town);
  }
  base += OpexAirPickupRatingPoints(headwayDays);
  local daysPerMonth = OpexEstimDaysPerMonth();
  local rating = 175;
  local previous = null;
  local cycled = false;
  /* target(rating) est antitone : plus de rating => plus de stock => un terme
   * stock qui ne peut qu'empirer. Sur une echelle totalement ordonnee, une
   * iteration antitone converge vers un point fixe ou un cycle de periode 2 ;
   * les six paliers de stock bornent en plus strictement le nombre d'etats.
   * Eviter ici la table `seen` supprime une allocation/hash dans le coeur du
   * scan flotte (jusqu'a quatre ratings par N). */
  for (local iter = 0; iter < 8; iter++) {
    local offered = capturableMonthly > 0
        ? capturableMonthly * rating.tofloat() / 255.0 : 0.0;
    local waitingUpper = offered * headwayDays / daysPerMonth;
    /* OpenTTD 15.3 note le stock via ge->max_waiting_cargo = waiting_avg.
     * Meme en distribution manuelle, num_dests + 1 vaut au moins 2 :
     * waiting_avg <= waiting / 2. Garder waitingUpper pour savoir si une
     * visite vide physiquement la gare, mais appliquer au rating la borne
     * source waiting/2 plutot que le stock accumule sur tout le headway. */
    local ratingWaiting = waitingUpper / 2.0;
    local stockPoints = (capacityPerVisit > 0 && waitingUpper <= capacityPerVisit)
        ? OpexAirStockRatingPoints(ratingWaiting) : -90;
    local target = base + stockPoints;
    if (target < 0) target = 0;
    if (target > 255) target = 255;
    if (target == rating) break;
    if (previous != null && target == previous) {
      cycled = true;
      if (capturableMonthly > 0 && headwayDays > 0 && capacityPerVisit > 0) {
        // Si les deux visites vident la gare, seul un palier de stock oscille.
        // Les deux notes alternent a intervalles egaux, sans saturation.
        local high = target > rating ? target : rating;
        local peak = capturableMonthly * high.tofloat() / 255.0 * headwayDays / daysPerMonth;
        if (peak <= capacityPerVisit) {
          rating = (rating + target) / 2.0;
        } else {
          rating = (capacityPerVisit * daysPerMonth * 255.0
              / (capturableMonthly * headwayDays)).tointeger();
          if (rating < 0) rating = 0;
          if (rating > 255) rating = 255;
        }
      } else if (target < rating) {
        rating = target;
      }
      break;
    }
    previous = rating;
    rating = target;
  }
  if (pointsOnly) return rating;
  local offered = capturableMonthly > 0
      ? capturableMonthly * rating.tofloat() / 255.0 : 0.0;
  local waitingUpper = offered * headwayDays / daysPerMonth;
  return {
    points = rating, offered = offered, waitingUpper = waitingUpper,
    ratingWaiting = waitingUpper / 2.0, cycled = cycled
  };
}

/* Nombre maximal de points de flotte qu'il est utile de scanner :
 * - assez de capacite directionnelle pour toute la production brute ;
 * - assez de frequence pour atteindre le meilleur palier de ramassage (<7,5 j).
 * Au-dela, ni la demande brute ni le rating de ramassage ne peuvent augmenter.
 * Pas de borne globale historique ni de cadence copiee d'un autre AI. */
function OpexAirFleetScanCap(plan, roundTripDays, paxCapacity, mailCapacity)
{
  if (plan == null || !("airRouteDemand" in plan) || roundTripDays <= 0 || paxCapacity <= 0) return 1;
  local daysPerMonth = OpexEstimDaysPerMonth();
  local demand = plan.airRouteDemand;
  local paxPerPlaneDirection = paxCapacity * daysPerMonth / roundTripDays;
  local maxPax = demand.paxA > demand.paxB ? demand.paxA : demand.paxB;
  local cap = OpexCeilDiv(maxPax, paxPerPlaneDirection);
  local frequencyPlanes = OpexCeilDiv(roundTripDays, 7.5);
  if (frequencyPlanes > cap) cap = frequencyPlanes;
  if (mailCapacity > 0) {
    local mailPerPlaneDirection = mailCapacity * daysPerMonth / roundTripDays;
    local maxMail = demand.mailA > demand.mailB ? demand.mailA : demand.mailB;
    local mailPlanes = OpexCeilDiv(maxMail, mailPerPlaneDirection);
    if (mailPlanes > cap) cap = mailPlanes;
  }
  return cap > 0 ? cap : 1;
}

/* aerien : economie PASS/MAIL directionnelle, sans forfait mail ni plein retour. */
function OpexAirPhysicalEconomics(catalog, plan, plane, paxCapacity, mailCapacity, fixedPlanes = 0,
                             decisionOnly = false, decisionScoreFloor = null, openingOut = null,
                             engineContext = null)
{
  if (catalog == null || plan == null || plane == null || !("airRouteDemand" in plan)) return null;
  if (paxCapacity <= 0 || mailCapacity < 0 || catalog.paxCargo < 0) return null;
  /* Demarrage sans historique : tant que la sous-capacite MAIL exacte du refit PASS n'a
   * jamais ete observee, mailCapacity=0 signifie explicitement PASS-only. Ne
   * pas inventer de ratio MAIL et ne pas faire participer le cargo MAIL aux
   * ratings, parts de route ou bornes de flotte. */
  local useMail = mailCapacity > 0 && ("mailCargo" in catalog) && catalog.mailCargo >= 0;
  if (engineContext != null
      && !OpexAirEngineContextMatches(engineContext, catalog, plan, plane, paxCapacity, mailCapacity)) {
    engineContext = null;
  }
  local trip = engineContext != null ? engineContext.trip : OpexAirPhysicalTripModel(plan, plane);
  if (trip == null || trip.roundTripDays <= 0) return null;
  local engineStatic = ("sharedAircraftInputs" in plan) ? plan.sharedAircraftInputs : null;
  local paymentDistance = engineStatic != null ? engineStatic.paymentDistance
      : AIMap.DistanceManhattan(plan.siteA.anchor, plan.siteB.anchor);
  if (paymentDistance < 1) paymentDistance = plan.distance;
  local incomeDays = engineContext != null ? engineContext.incomeDays
      : (OpexAirPhysicalPaymentDays(trip));
  local paxIncome = engineContext != null ? engineContext.paxIncome
      : AICargo.GetCargoIncome(catalog.paxCargo, paymentDistance, incomeDays);
  local mailIncome = engineContext != null ? engineContext.mailIncome
      : (useMail ? AICargo.GetCargoIncome(catalog.mailCargo, paymentDistance, incomeDays) : 0);
  if (paxIncome < 0 || (useMail && mailIncome < 0)) return null;
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  local newAirportCount = engineStatic != null ? engineStatic.newAirportCount : (reuseA ? 0 : 1) + (reuseB ? 0 : 1);
  local airportMaintenanceAnnual = engineStatic != null ? engineStatic.airportMaintenanceAnnual
      : (AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0
          ? 12 * newAirportCount * plan.airport.maintenance : 0);
  local airportAmortAnnual = engineStatic != null ? engineStatic.airportAmortAnnual
      : (newAirportCount * plan.airport.price * INFRA_AMORT_PCT / 100) / 30;
  local lifeYears = engineContext != null ? engineContext.lifeYears : ((("ageYears" in plane) && plane.ageYears > 0)
      ? plane.ageYears : (AIEngine.GetMaxAge(plane.id) / 365));
  local vehicleAmortPerPlane = engineContext != null ? engineContext.amort
      : (lifeYears > 0 ? plane.price / lifeYears : 0);
  local airportCapital = engineStatic != null ? engineStatic.airportCapital : newAirportCount * plan.airport.price;
  local fleetScanCap = OpexAirFleetScanCap(plan, trip.roundTripDays, paxCapacity, mailCapacity);
  local maxAllowed = fixedPlanes > 0 ? fixedPlanes : fleetScanCap;
  local firstPlanes = fixedPlanes > 0 ? fixedPlanes : 1;
  local best = null;
  local scoreBest = null;
  local decisionKDec = engineStatic != null ? engineStatic.decisionKDec : OpexGetCachedDiscountFactor();
  if (decisionKDec < 0) decisionKDec = 0;
  local demand = plan.airRouteDemand;
  local emptyService = { pickupRate = 0.0, paxRate = 0.0, mailRate = 0.0, lines = 0, vehicles = 0 };
  local serviceA = ("airStationServiceA" in plan) ? plan.airStationServiceA : emptyService;
  local serviceB = ("airStationServiceB" in plan) ? plan.airStationServiceB : emptyService;
  local vehicleOffset = OpexAirVehicleRatingOffset(plane);
  local ratingBaseA = vehicleOffset + OPEX_AIR_FRESH_AGE_POINTS
      + (engineStatic != null ? engineStatic.statueRatingA : OpexAirStatueRatingPoints(plan.siteA.town));
  local ratingBaseB = vehicleOffset + OPEX_AIR_FRESH_AGE_POINTS
      + (engineStatic != null ? engineStatic.statueRatingB : OpexAirStatueRatingPoints(plan.siteB.town));
  local runwayServiceDaysA = engineStatic != null ? engineStatic.runwayServiceDaysA
      : OpexAirRunwayServiceDays(trip.airportTypeA);
  local runwayServiceDaysB = engineStatic != null ? engineStatic.runwayServiceDaysB
      : OpexAirRunwayServiceDays(trip.airportTypeB);
  local runwayRateA = engineStatic != null ? engineStatic.runwayRateA
      : (runwayServiceDaysA > 0.0 ? 1.0 / runwayServiceDaysA : 0.0);
  local runwayRateB = engineStatic != null ? engineStatic.runwayRateB
      : (runwayServiceDaysB > 0.0 ? 1.0 / runwayServiceDaysB : 0.0);
  local paxRawA = engineStatic != null ? engineStatic.paxRawA : (("paxRawA" in demand) ? demand.paxRawA : demand.paxA);
  local paxRawB = engineStatic != null ? engineStatic.paxRawB : (("paxRawB" in demand) ? demand.paxRawB : demand.paxB);
  local mailRawA = useMail ? (engineStatic != null ? engineStatic.mailRawA
      : (("mailRawA" in demand) ? demand.mailRawA : demand.mailA)) : 0;
  local mailRawB = useMail ? (engineStatic != null ? engineStatic.mailRawB
      : (("mailRawB" in demand) ? demand.mailRawB : demand.mailB)) : 0;
  local realizationFactor = OpexAirRealizationArmFactor(plan);
  local existingPaxBeforeA = engineStatic != null ? engineStatic.existingPaxBeforeA : 0.0;
  local existingPaxBeforeB = engineStatic != null ? engineStatic.existingPaxBeforeB : 0.0;
  local existingMailBeforeA = engineStatic != null ? engineStatic.existingMailBeforeA : 0.0;
  local existingMailBeforeB = engineStatic != null ? engineStatic.existingMailBeforeB : 0.0;
  local existingPaxIncomeA = engineStatic != null ? engineStatic.existingPaxIncomeA : 0.0;
  local existingPaxIncomeB = engineStatic != null ? engineStatic.existingPaxIncomeB : 0.0;
  local existingMailIncomeA = engineStatic != null ? engineStatic.existingMailIncomeA : 0.0;
  local existingMailIncomeB = engineStatic != null ? engineStatic.existingMailIncomeB : 0.0;
  local rawMaxRevenueUpper = (12.0 * (paxRawA + paxRawB).tofloat() * paxIncome
      + 12.0 * (mailRawA + mailRawB).tofloat() * mailIncome).tointeger();
  local maxRevenueUpper = (rawMaxRevenueUpper.tofloat() * realizationFactor).tointeger();
  /* Borne exacte pour l'argmax moteur : meme en transportant 100 % de la
   * production brute, sans perte de rating/partage/capacite, le score ne peut
   * depasser ce rendement. Les couts et le capital croissent avec N, donc la
   * borne N=1 domine aussi tous les N suivants. Strict < conserve les egalites,
   * car le chooser departage alors au profit. */
  if (decisionOnly && decisionScoreFloor != null && decisionScoreFloor >= 0.0
      && fixedPlanes <= 0 && plane.price > 0) {
    local upperProfitOne = maxRevenueUpper - (plane.runningCost + airportMaintenanceAnnual)
        - (vehicleAmortPerPlane + airportAmortAnnual);
    local upperCapitalOne = airportCapital + plane.price;
    local upperScoreOne = upperCapitalOne > 0
        ? upperProfitOne.tofloat() * 1000.0 / upperCapitalOne.tofloat() : 0.0;
    if (upperScoreOne < decisionScoreFloor) return null;
  }
  local daysPerMonth = OpexEstimDaysPerMonth();
  local fleetEvaluated = 0;
  for (local planes = firstPlanes; planes <= maxAllowed; planes++) {
    fleetEvaluated++;
    local requestedCandidatePickupRate = planes.tofloat() / trip.roundTripDays;
    local requestedStationPickupRateA = serviceA.pickupRate + requestedCandidatePickupRate;
    local requestedStationPickupRateB = serviceB.pickupRate + requestedCandidatePickupRate;
    local runwayScaleA = 1.0;
    local runwayScaleB = 1.0;
    if (runwayRateA > 0.0 && requestedStationPickupRateA > runwayRateA) {
      runwayScaleA = runwayRateA / requestedStationPickupRateA;
    }
    if (runwayRateB > 0.0 && requestedStationPickupRateB > runwayRateB) {
      runwayScaleB = runwayRateB / requestedStationPickupRateB;
    }
    /* Une rotation doit franchir les deux aeroports : sa cadence est bornee par
     * l'extremite la plus saturee. Les services deja presents partagent, eux,
     * la ressource locale de leur propre hub. C'est une conservation de debit,
     * pas une decote empirique de revenu. */
    local candidateRunwayScale = runwayScaleA < runwayScaleB ? runwayScaleA : runwayScaleB;
    local candidatePickupRate = requestedCandidatePickupRate * candidateRunwayScale;
    if (candidatePickupRate <= 0.0) continue;
    local existingPickupRateA = serviceA.pickupRate * runwayScaleA;
    local existingPickupRateB = serviceB.pickupRate * runwayScaleB;
    local existingPaxRateA = serviceA.paxRate * runwayScaleA;
    local existingPaxRateB = serviceB.paxRate * runwayScaleB;
    local existingMailRateA = useMail ? serviceA.mailRate * runwayScaleA : 0.0;
    local existingMailRateB = useMail ? serviceB.mailRate * runwayScaleB : 0.0;
    local headwayDays = 1.0 / candidatePickupRate;
    local stationPickupRateA = existingPickupRateA + candidatePickupRate;
    local stationPickupRateB = existingPickupRateB + candidatePickupRate;
    local candidatePaxRate = paxCapacity * candidatePickupRate;
    local candidateMailRate = useMail ? mailCapacity * candidatePickupRate : 0.0;
    local routeSharePaxA = existingPaxRateA > 0.0
        ? candidatePaxRate / (existingPaxRateA + candidatePaxRate) : 1.0;
    local routeSharePaxB = existingPaxRateB > 0.0
        ? candidatePaxRate / (existingPaxRateB + candidatePaxRate) : 1.0;
    local routeShareMailA = useMail
        ? (existingMailRateA > 0.0 ? candidateMailRate / (existingMailRateA + candidateMailRate) : 1.0)
        : 0.0;
    local routeShareMailB = useMail
        ? (existingMailRateB > 0.0 ? candidateMailRate / (existingMailRateB + candidateMailRate) : 1.0)
        : 0.0;
    local stationHeadwayA = stationPickupRateA > 0.0 ? 1.0 / stationPickupRateA : headwayDays;
    local stationHeadwayB = stationPickupRateB > 0.0 ? 1.0 / stationPickupRateB : headwayDays;
    local paxVisitCapA = stationPickupRateA > 0.0
        ? (existingPaxRateA + paxCapacity * candidatePickupRate) / stationPickupRateA : paxCapacity;
    local paxVisitCapB = stationPickupRateB > 0.0
        ? (existingPaxRateB + paxCapacity * candidatePickupRate) / stationPickupRateB : paxCapacity;
    local mailVisitCapA = useMail && stationPickupRateA > 0.0
        ? (existingMailRateA + mailCapacity * candidatePickupRate) / stationPickupRateA : 0.0;
    local mailVisitCapB = useMail && stationPickupRateB > 0.0
        ? (existingMailRateB + mailCapacity * candidatePickupRate) / stationPickupRateB : 0.0;
    local paxRatingA = OpexAirRatingTarget(
        plane, plan.siteA.town, paxRawA, stationHeadwayA, paxVisitCapA, ratingBaseA, decisionOnly);
    local paxRatingB = OpexAirRatingTarget(
        plane, plan.siteB.town, paxRawB, stationHeadwayB, paxVisitCapB, ratingBaseB, decisionOnly);
    local noMailRating = decisionOnly ? 0
        : { points = 0, offered = 0.0, waitingUpper = 0.0, ratingWaiting = 0.0, cycled = false };
    local mailRatingA = useMail ? OpexAirRatingTarget(
        plane, plan.siteA.town, mailRawA, stationHeadwayA, mailVisitCapA, ratingBaseA, decisionOnly) : noMailRating;
    local mailRatingB = useMail ? OpexAirRatingTarget(
        plane, plan.siteB.town, mailRawB, stationHeadwayB, mailVisitCapB, ratingBaseB, decisionOnly) : noMailRating;
    local paxRatingPointsA = decisionOnly ? paxRatingA : paxRatingA.points;
    local paxRatingPointsB = decisionOnly ? paxRatingB : paxRatingB.points;
    local mailRatingPointsA = decisionOnly ? mailRatingA : mailRatingA.points;
    local mailRatingPointsB = decisionOnly ? mailRatingB : mailRatingB.points;
    local stationPaxA = OpexAirStationAllocMonthly(
        paxRawA, paxRatingPointsA, ("paxCompetitionA" in demand) ? demand.paxCompetitionA : null);
    local stationPaxB = OpexAirStationAllocMonthly(
        paxRawB, paxRatingPointsB, ("paxCompetitionB" in demand) ? demand.paxCompetitionB : null);
    local stationMailA = useMail ? OpexAirStationAllocMonthly(
        mailRawA, mailRatingPointsA, ("mailCompetitionA" in demand) ? demand.mailCompetitionA : null) : 0.0;
    local stationMailB = useMail ? OpexAirStationAllocMonthly(
        mailRawB, mailRatingPointsB, ("mailCompetitionB" in demand) ? demand.mailCompetitionB : null) : 0.0;
    local offeredPaxA = stationPaxA * routeSharePaxA;
    local offeredPaxB = stationPaxB * routeSharePaxB;
    local offeredMailA = stationMailA * routeShareMailA;
    local offeredMailB = stationMailB * routeShareMailB;
    /* La capacite physique doit employer la cadence effectivement admise par
     * les deux pistes, pas la cadence demandee par N avions. Sinon le cap FTA
     * reduit le rating/partage mais laisse encore transporter du cargo sur des
     * rotations qui ne peuvent pas avoir lieu. */
    local departuresPerDirectionMonth = daysPerMonth * candidatePickupRate;
    local paxDirectionCapacity = paxCapacity.tofloat() * departuresPerDirectionMonth;
    local mailDirectionCapacity = useMail ? mailCapacity.tofloat() * departuresPerDirectionMonth : 0.0;
    local carriedPaxA = (offeredPaxA < paxDirectionCapacity ? offeredPaxA : paxDirectionCapacity).tointeger();
    local carriedPaxB = (offeredPaxB < paxDirectionCapacity ? offeredPaxB : paxDirectionCapacity).tointeger();
    local carriedMailA = (offeredMailA < mailDirectionCapacity ? offeredMailA : mailDirectionCapacity).tointeger();
    local carriedMailB = (offeredMailB < mailDirectionCapacity ? offeredMailB : mailDirectionCapacity).tointeger();
    local carriedPax = carriedPaxA + carriedPaxB;
    local carriedMail = carriedMailA + carriedMailB;
    /* Externalite aerienne : une nouvelle ligne sur une gare existante ne cree pas
     * tout son trafic. Une partie est detournee des lignes deja presentes et la
     * congestion de piste peut aussi reduire leur debit. Comparer le trafic
     * existant avant le candidat a ce qu'il lui reste apres partage, puis
     * valoriser la perte au revenu moyen par unite DES lignes du hub. */
    local existingPaxAfterA = stationPaxA * (1.0 - routeSharePaxA);
    local existingPaxAfterB = stationPaxB * (1.0 - routeSharePaxB);
    local existingPaxCapacityA = existingPaxRateA * daysPerMonth;
    local existingPaxCapacityB = existingPaxRateB * daysPerMonth;
    if (existingPaxAfterA > existingPaxCapacityA) existingPaxAfterA = existingPaxCapacityA;
    if (existingPaxAfterB > existingPaxCapacityB) existingPaxAfterB = existingPaxCapacityB;
    local lostPaxA = existingPaxBeforeA > existingPaxAfterA ? existingPaxBeforeA - existingPaxAfterA : 0.0;
    local lostPaxB = existingPaxBeforeB > existingPaxAfterB ? existingPaxBeforeB - existingPaxAfterB : 0.0;
    local existingMailAfterA = existingMailBeforeA;
    local existingMailAfterB = existingMailBeforeB;
    if (useMail) {
      existingMailAfterA = stationMailA * (1.0 - routeShareMailA);
      existingMailAfterB = stationMailB * (1.0 - routeShareMailB);
      local existingMailCapacityA = existingMailRateA * daysPerMonth;
      local existingMailCapacityB = existingMailRateB * daysPerMonth;
      if (existingMailAfterA > existingMailCapacityA) existingMailAfterA = existingMailCapacityA;
      if (existingMailAfterB > existingMailCapacityB) existingMailAfterB = existingMailCapacityB;
    }
    local lostMailA = existingMailBeforeA > existingMailAfterA ? existingMailBeforeA - existingMailAfterA : 0.0;
    local lostMailB = existingMailBeforeB > existingMailAfterB ? existingMailBeforeB - existingMailAfterB : 0.0;
    local rawCannibalLossAnnual = (12.0 * (lostPaxA * existingPaxIncomeA
        + lostPaxB * existingPaxIncomeB + lostMailA * existingMailIncomeA
        + lostMailB * existingMailIncomeB)).tointeger();
    local cannibalLossAnnual = rawCannibalLossAnnual > 0
        ? (rawCannibalLossAnnual.tofloat() * realizationFactor).tointeger() : 0;
    local rawRevenuePaxAnnual = (12.0 * carriedPax.tofloat() * paxIncome).tointeger();
    local rawRevenueMailAnnual = (12.0 * carriedMail.tofloat() * mailIncome).tointeger();
    local rawRevenueAnnual = rawRevenuePaxAnnual + rawRevenueMailAnnual;
    local revenuePaxAnnual = (rawRevenuePaxAnnual.tofloat() * realizationFactor).tointeger();
    local revenueMailAnnual = (rawRevenueMailAnnual.tofloat() * realizationFactor).tointeger();
    local revenueAnnual = revenuePaxAnnual + revenueMailAnnual - cannibalLossAnnual;
    local vehicleRunningAnnual = planes * plane.runningCost;
    local runningAnnual = vehicleRunningAnnual + airportMaintenanceAnnual;
    local vehicleAmortAnnual = planes * vehicleAmortPerPlane;
    local amortAnnual = vehicleAmortAnnual + airportAmortAnnual;
    local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
    local capital = airportCapital + planes * plane.price;
    local immobilise = (TRANSIT_COST_PERMILLE > 0) ? (revenueAnnual * trip.roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
    local totalCapital = capital + immobilise;
    local roi = totalCapital > 0 ? (profitAnnual * 1000) / totalCapital : 0;
    /* La profondeur de flotte est une optimisation interne au projet, pas un
     * arbitrage entre projets concurrents. K_dec mesure le budget d'opportunite
     * du portefeuille et ne doit donc pas creer une zone de capital
     * "gratuit" sous son seuil. Pour la flotte, comparer le rendement du capital
     * reellement immobilise par le projet. K_dec reste attache au resultat pour
     * le futur classement portefeuille aerien. */
    /* La profondeur locale historique maximise P/C. Le prototype portfolio-depth
     * ne change PAS le scan moteur (decisionOnly=true) : une fois le moteur choisi,
     * son scan complet maximise exactement le score que le portefeuille appliquera au projet
     * AIR, soit P / max(C_decision, K_dec). C_decision inclut immobilisation et
     * marge de chantier, comme OpexProjectFromAir. */
    local decisionCapital = totalCapital;
    local decisionScore = decisionCapital > 0
        ? (profitAnnual.tofloat() * 1000.0) / decisionCapital.tofloat() : 0.0;
    local decisionTieBetter = scoreBest != null && decisionScore == scoreBest.score
        && profitAnnual > scoreBest.profitAnnual;
    if (scoreBest == null || decisionScore > scoreBest.score || decisionTieBetter) {
      if (decisionOnly) {
        /* Le chooser moteur n'a besoin que d'un petit tuple de classement.
         * L'economie complete du gagnant est reconstruite une seule fois apres
         * l'argmax : ne pas allouer ici le gros snapshot aerien a chaque moteur. */
        scoreBest = {
          planes = planes, targetPlanes = planes, score = decisionScore,
          profitAnnual = profitAnnual, revenueAnnual = revenueAnnual,
          capital = capital, immobilise = immobilise, roi = roi,
          rawRevenueAnnual = rawRevenueAnnual, realizationFactor = realizationFactor,
          cannibalLossAnnual = cannibalLossAnnual, rawCannibalLossAnnual = rawCannibalLossAnnual,
          airRealizationApplied = true,
          fleetScanCap = fleetScanCap,
        };
      } else {
        scoreBest = {
        planes = planes, targetPlanes = planes, score = decisionScore,
        profitAnnual = profitAnnual, revenueAnnual = revenueAnnual,
        revenuePaxAnnual = revenuePaxAnnual, revenueMailAnnual = revenueMailAnnual,
        rawRevenueAnnual = rawRevenueAnnual, realizationFactor = realizationFactor,
        cannibalLossAnnual = cannibalLossAnnual, rawCannibalLossAnnual = rawCannibalLossAnnual,
        lostPaxA = lostPaxA, lostPaxB = lostPaxB,
        lostMailA = lostMailA, lostMailB = lostMailB,
        airRealizationApplied = true,
        runningAnnual = runningAnnual, vehicleRunningAnnual = vehicleRunningAnnual,
        infraRunningAnnual = airportMaintenanceAnnual,
        amortAnnual = amortAnnual, vehicleAmortAnnual = vehicleAmortAnnual,
        infraAmortAnnual = airportAmortAnnual, capital = capital, immobilise = immobilise, roi = roi,
        planePrice = plane.price, lifeYears = lifeYears,
        airportCapital = airportCapital, newAirportCount = newAirportCount,
        ratingBaseA = ratingBaseA, ratingBaseB = ratingBaseB,
        flightDays = trip.flightDays, maneuverDays = trip.maneuverDays,
        physicalOneWayDays = trip.physicalOneWayDays,
        hubDelayA = trip.hubDelayA, hubDelayB = trip.hubDelayB,
        hubDelayObsA = trip.hubDelayObsA, hubDelayObsB = trip.hubDelayObsB,
        hubDelayWindowObsA = trip.hubDelayWindowObsA, hubDelayWindowObsB = trip.hubDelayWindowObsB,
        hubDelayVarianceA = trip.hubDelayVarianceA, hubDelayVarianceB = trip.hubDelayVarianceB,
        oneWayDays = trip.oneWayDays, roundTripDays = trip.roundTripDays, headwayDays = headwayDays,
        stationHeadwayA = stationHeadwayA, stationHeadwayB = stationHeadwayB,
        existingPickupRateA = serviceA.pickupRate, existingPickupRateB = serviceB.pickupRate,
        existingPaxRateA = serviceA.paxRate, existingPaxRateB = serviceB.paxRate,
        existingMailRateA = serviceA.mailRate, existingMailRateB = serviceB.mailRate,
        runwayServiceDaysA = runwayServiceDaysA, runwayServiceDaysB = runwayServiceDaysB,
        runwayScaleA = runwayScaleA, runwayScaleB = runwayScaleB,
        requestedPickupRate = requestedCandidatePickupRate, pickupRate = candidatePickupRate,
        stationRating = ((paxRatingPointsA + paxRatingPointsB) * 50.0 / 255.0),
        ratingPaxA = paxRatingPointsA, ratingPaxB = paxRatingPointsB,
        ratingMailA = mailRatingPointsA, ratingMailB = mailRatingPointsB,
        routeSharePaxA = routeSharePaxA, routeSharePaxB = routeSharePaxB,
        routeShareMailA = routeShareMailA, routeShareMailB = routeShareMailB,
        waitingPaxA = paxRatingA.waitingUpper, waitingPaxB = paxRatingB.waitingUpper,
        waitingMailA = mailRatingA.waitingUpper, waitingMailB = mailRatingB.waitingUpper,
        ratingCycle = paxRatingA.cycled || paxRatingB.cycled || mailRatingA.cycled || mailRatingB.cycled,
        paymentDistance = paymentDistance, incomeDays = incomeDays, paxIncome = paxIncome, mailIncome = mailIncome,
        paxCapacity = paxCapacity, mailCapacity = mailCapacity, mailKnown = useMail,
        departuresPerDirectionMonth = departuresPerDirectionMonth,
        paxDirectionCapacity = paxDirectionCapacity, mailDirectionCapacity = mailDirectionCapacity,
        offeredPaxA = offeredPaxA, offeredPaxB = offeredPaxB, offeredMailA = offeredMailA, offeredMailB = offeredMailB,
        carriedPaxA = carriedPaxA, carriedPaxB = carriedPaxB, carriedMailA = carriedMailA, carriedMailB = carriedMailB,
        carriedPax = carriedPax, carriedMail = carriedMail, carried = carriedPax + carriedMail,
          fleetScanCap = fleetScanCap,
        };
      }
    }
    if (!decisionOnly && (best == null || profitAnnual > best.profitAnnual || (profitAnnual == best.profitAnnual && roi > best.roi))) {
      best = {
        planes = planes, targetPlanes = planes, profitAnnual = profitAnnual, revenueAnnual = revenueAnnual,
        revenuePaxAnnual = revenuePaxAnnual, revenueMailAnnual = revenueMailAnnual,
        rawRevenueAnnual = rawRevenueAnnual, realizationFactor = realizationFactor,
        cannibalLossAnnual = cannibalLossAnnual, rawCannibalLossAnnual = rawCannibalLossAnnual,
        lostPaxA = lostPaxA, lostPaxB = lostPaxB,
        lostMailA = lostMailA, lostMailB = lostMailB,
        airRealizationApplied = true,
        runningAnnual = runningAnnual, vehicleRunningAnnual = vehicleRunningAnnual,
        infraRunningAnnual = airportMaintenanceAnnual,
        amortAnnual = amortAnnual, vehicleAmortAnnual = vehicleAmortAnnual,
        infraAmortAnnual = airportAmortAnnual, capital = capital, immobilise = immobilise, roi = roi,
        planePrice = plane.price, lifeYears = lifeYears,
        airportCapital = airportCapital, newAirportCount = newAirportCount,
        ratingBaseA = ratingBaseA, ratingBaseB = ratingBaseB,
        flightDays = trip.flightDays, maneuverDays = trip.maneuverDays,
        physicalOneWayDays = trip.physicalOneWayDays,
        hubDelayA = trip.hubDelayA, hubDelayB = trip.hubDelayB,
        hubDelayObsA = trip.hubDelayObsA, hubDelayObsB = trip.hubDelayObsB,
        hubDelayWindowObsA = trip.hubDelayWindowObsA, hubDelayWindowObsB = trip.hubDelayWindowObsB,
        hubDelayVarianceA = trip.hubDelayVarianceA, hubDelayVarianceB = trip.hubDelayVarianceB,
        oneWayDays = trip.oneWayDays, roundTripDays = trip.roundTripDays, headwayDays = headwayDays,
        stationHeadwayA = stationHeadwayA, stationHeadwayB = stationHeadwayB,
        existingPickupRateA = serviceA.pickupRate, existingPickupRateB = serviceB.pickupRate,
        existingPaxRateA = serviceA.paxRate, existingPaxRateB = serviceB.paxRate,
        existingMailRateA = serviceA.mailRate, existingMailRateB = serviceB.mailRate,
        runwayServiceDaysA = runwayServiceDaysA, runwayServiceDaysB = runwayServiceDaysB,
        runwayScaleA = runwayScaleA, runwayScaleB = runwayScaleB,
        requestedPickupRate = requestedCandidatePickupRate, pickupRate = candidatePickupRate,
        stationRating = ((paxRatingPointsA + paxRatingPointsB) * 50.0 / 255.0),
        ratingPaxA = paxRatingPointsA, ratingPaxB = paxRatingPointsB,
        ratingMailA = mailRatingPointsA, ratingMailB = mailRatingPointsB,
        routeSharePaxA = routeSharePaxA, routeSharePaxB = routeSharePaxB,
        routeShareMailA = routeShareMailA, routeShareMailB = routeShareMailB,
        waitingPaxA = paxRatingA.waitingUpper, waitingPaxB = paxRatingB.waitingUpper,
        waitingMailA = mailRatingA.waitingUpper, waitingMailB = mailRatingB.waitingUpper,
        ratingCycle = paxRatingA.cycled || paxRatingB.cycled || mailRatingA.cycled || mailRatingB.cycled,
        paymentDistance = paymentDistance, incomeDays = incomeDays, paxIncome = paxIncome, mailIncome = mailIncome,
        paxCapacity = paxCapacity, mailCapacity = mailCapacity, mailKnown = useMail,
        departuresPerDirectionMonth = departuresPerDirectionMonth,
        paxDirectionCapacity = paxDirectionCapacity, mailDirectionCapacity = mailDirectionCapacity,
        offeredPaxA = offeredPaxA, offeredPaxB = offeredPaxB, offeredMailA = offeredMailA, offeredMailB = offeredMailB,
        carriedPaxA = carriedPaxA, carriedPaxB = carriedPaxB, carriedMailA = carriedMailA, carriedMailB = carriedMailB,
        carriedPax = carriedPax, carriedMail = carriedMail, carried = carriedPax + carriedMail,
        fleetScanCap = fleetScanCap,
      };
      if (openingOut != null && fixedPlanes <= 0 && planes == 1 && scoreBest != null) {
        openingOut.initial = OpexAirOpeningEconomics(clone best, clone scoreBest, decisionKDec);
      }
    }
    if (decisionOnly && fixedPlanes <= 0 && planes < maxAllowed && scoreBest != null
        && plane.price > 0 && plane.runningCost >= 0 && vehicleAmortPerPlane >= 0) {
      local nextPlanes = planes + 1;
      local upperProfit = maxRevenueUpper
          - (nextPlanes * plane.runningCost + airportMaintenanceAnnual)
          - (nextPlanes * vehicleAmortPerPlane + airportAmortAnnual);
      local nextCapital = airportCapital + nextPlanes * plane.price;
      local upperScore = nextCapital > 0
          ? upperProfit.tofloat() * 1000.0 / nextCapital.tofloat() : 0.0;
      if (upperScore <= scoreBest.score) break;
    }
  }
  if (decisionOnly) {
    if (scoreBest != null) {
      scoreBest.fleetEvaluated <- fleetEvaluated;
      scoreBest.fleetBoundPruned <- fixedPlanes <= 0 && fleetEvaluated < fleetScanCap;
      scoreBest.decisionKDec <- decisionKDec;
      scoreBest.decisionPlanes <- scoreBest.planes;
      scoreBest.decisionScore <- scoreBest.score;
      scoreBest.decisionProfitAnnual <- scoreBest.profitAnnual;
      scoreBest.decisionRevenueAnnual <- scoreBest.revenueAnnual;
      scoreBest.decisionCapital <- scoreBest.capital;
    }
    return scoreBest;
  }
  if (best != null && scoreBest != null) {
    scoreBest.fleetEvaluated <- fleetEvaluated;
    scoreBest.fleetBoundPruned <- decisionOnly && fixedPlanes <= 0 && fleetEvaluated < fleetScanCap;
    scoreBest.decisionKDec <- decisionKDec;
    scoreBest.decisionPlanes <- scoreBest.planes;
    scoreBest.decisionScore <- scoreBest.score;
    scoreBest.decisionProfitAnnual <- scoreBest.profitAnnual;
    scoreBest.decisionRevenueAnnual <- scoreBest.revenueAnnual;
    scoreBest.decisionCapital <- scoreBest.capital;
    scoreBest.decisionCarriedPax <- scoreBest.carriedPax;
    scoreBest.decisionCarriedMail <- scoreBest.carriedMail;
    scoreBest.decisionCarried <- scoreBest.carried;
    scoreBest.decisionStationRating <- scoreBest.stationRating;
    scoreBest.decisionHeadwayDays <- scoreBest.headwayDays;
    scoreBest.decisionRunwayScaleA <- scoreBest.runwayScaleA;
    scoreBest.decisionRunwayScaleB <- scoreBest.runwayScaleB;
    scoreBest.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
    scoreBest.decisionPickupRate <- scoreBest.pickupRate;
    best.decisionKDec <- decisionKDec;
    best.decisionPlanes <- scoreBest.planes;
    best.decisionScore <- scoreBest.score;
    best.decisionProfitAnnual <- scoreBest.profitAnnual;
    best.decisionRevenueAnnual <- scoreBest.revenueAnnual;
    best.decisionCapital <- scoreBest.capital;
    best.decisionCarriedPax <- scoreBest.carriedPax;
    best.decisionCarriedMail <- scoreBest.carriedMail;
    best.decisionCarried <- scoreBest.carried;
    best.decisionStationRating <- scoreBest.stationRating;
    best.decisionHeadwayDays <- scoreBest.headwayDays;
    best.decisionRunwayScaleA <- scoreBest.runwayScaleA;
    best.decisionRunwayScaleB <- scoreBest.runwayScaleB;
    best.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
    best.decisionPickupRate <- scoreBest.pickupRate;
    best.decisionEconomics <- scoreBest;
  }
  return best;
}

/* The captured N=1 snapshots must receive fixed-N annotations before the
 * full scan can overwrite its decision depth. Both inputs are independent. */
function OpexAirOpeningEconomics(best, scoreBest, decisionKDec)
{
  scoreBest.fleetEvaluated <- 1;
  scoreBest.fleetBoundPruned <- false;
  scoreBest.decisionKDec <- decisionKDec;
  scoreBest.decisionPlanes <- scoreBest.planes;
  scoreBest.decisionScore <- scoreBest.score;
  scoreBest.decisionProfitAnnual <- scoreBest.profitAnnual;
  scoreBest.decisionRevenueAnnual <- scoreBest.revenueAnnual;
  scoreBest.decisionCapital <- scoreBest.capital;
  scoreBest.decisionCarriedPax <- scoreBest.carriedPax;
  scoreBest.decisionCarriedMail <- scoreBest.carriedMail;
  scoreBest.decisionCarried <- scoreBest.carried;
  scoreBest.decisionStationRating <- scoreBest.stationRating;
  scoreBest.decisionHeadwayDays <- scoreBest.headwayDays;
  scoreBest.decisionRunwayScaleA <- scoreBest.runwayScaleA;
  scoreBest.decisionRunwayScaleB <- scoreBest.runwayScaleB;
  scoreBest.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
  scoreBest.decisionPickupRate <- scoreBest.pickupRate;
  best.decisionKDec <- decisionKDec;
  best.decisionPlanes <- scoreBest.planes;
  best.decisionScore <- scoreBest.score;
  best.decisionProfitAnnual <- scoreBest.profitAnnual;
  best.decisionRevenueAnnual <- scoreBest.revenueAnnual;
  best.decisionCapital <- scoreBest.capital;
  best.decisionCarriedPax <- scoreBest.carriedPax;
  best.decisionCarriedMail <- scoreBest.carriedMail;
  best.decisionCarried <- scoreBest.carried;
  best.decisionStationRating <- scoreBest.stationRating;
  best.decisionHeadwayDays <- scoreBest.headwayDays;
  best.decisionRunwayScaleA <- scoreBest.runwayScaleA;
  best.decisionRunwayScaleB <- scoreBest.runwayScaleB;
  best.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
  best.decisionPickupRate <- scoreBest.pickupRate;
  best.decisionEconomics <- scoreBest;
  return best;
}

/* Evaluation aerienne avec l'etat de connaissance courant d'un moteur : le premier
 * contact utilise la capacite PASS du catalogue et MAIL=0 ; apres la premiere
 * construction/refit PASS, le couple PASS/MAIL exact observe remplace ce cold
 * start. Aucun catalogue OpenGFX externe ni pourcentage MAIL n'intervient. */
function OpexAirEngineEconomics(catalog, plan, plane, fixedPlanes = 0, decisionOnly = false,
                                 decisionScoreFloor = null, openingOut = null, engineContext = null)
{
  if (openingOut != null) openingOut.initial = null;
  if (plane == null) return null;
  local paxCapacity = plane.capacity;
  local mailCapacity = 0;
  local mailKnown = false;
  if (plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED) {
    local caps = OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id];
    if (caps != null && caps.pax > 0 && caps.mail >= 0) {
      paxCapacity = caps.pax;
      mailCapacity = caps.mail;
      mailKnown = true;
    }
  } else {
    mailCapacity = OpexAirColdStartMailCapacity(paxCapacity);
  }
  local economics = OpexAirPhysicalEconomics(
      catalog, plan, plane, paxCapacity, mailCapacity, fixedPlanes, decisionOnly, decisionScoreFloor, openingOut, engineContext);
  if (economics != null) {
    economics.engineMailKnown <- mailKnown;
    if (("decisionEconomics" in economics) && economics.decisionEconomics != null) {
      economics.decisionEconomics.engineMailKnown <- mailKnown;
    }
  }
  if (openingOut != null && openingOut.initial != null) {
    openingOut.initial.engineMailKnown <- mailKnown;
    openingOut.initial.decisionEconomics.engineMailKnown <- mailKnown;
  }
  return economics;
}

/* Tariffs can change with monthly inflation. Keep the opening snapshot,
 * but refresh full-fleet economics if the fused scan crossed that boundary.
 * No persistent cache: these objects belong to this winner evaluation only. */


/* AIR 03/10 3b : invariants d'UN avion, partages par N=1 et N=2.
 * Tarifs PASS/MAIL, duree, amortissement, capacites, couts d'aeroport.
 * Ce n'est pas le contexte generique (pas de PrepareEngineContext, pas de
 * EngineContextMatches, pas de table par moteur). null si l'economie
 * historique le serait : avion/plan/demande absents, capacite, tarif
 * negatif, MAIL connu mais revenu inconnu, trajet nul. */
function OpexAirOneOrTwoInvariants(catalog, plan, plane)
{
  if (plane == null) return null;
  local paxCapacity = plane.capacity;
  local mailCapacity = 0;
  local observedMail = false;
  if (plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED) {
    local caps = OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id];
    if (caps != null && caps.pax > 0 && caps.mail >= 0) {
      paxCapacity = caps.pax;
      mailCapacity = caps.mail;
      observedMail = true;
    }
  } else {
    mailCapacity = OpexAirColdStartMailCapacity(paxCapacity);
  }
  if (catalog == null || plan == null || !("airRouteDemand" in plan)) return null;
  if (paxCapacity <= 0 || mailCapacity < 0 || catalog.paxCargo < 0) return null;
  /* MAIL inconnu : mailCapacity reste 0, le cargo MAIL ne participe pas.
   * Aucun ratio invente, aucun GetCargoIncome courrier. */
  local useMail = mailCapacity > 0 && ("mailCargo" in catalog) && catalog.mailCargo >= 0;
  local trip = OpexAirPhysicalTripModel(plan, plane);
  if (trip == null || trip.roundTripDays <= 0) return null;
  local engineStatic = ("sharedAircraftInputs" in plan) ? plan.sharedAircraftInputs : null;
  local paymentDistance = engineStatic != null ? engineStatic.paymentDistance
      : AIMap.DistanceManhattan(plan.siteA.anchor, plan.siteB.anchor);
  if (paymentDistance < 1) paymentDistance = plan.distance;
  local incomeDays = OpexAirPhysicalPaymentDays(trip);
  local paxIncome = AICargo.GetCargoIncome(catalog.paxCargo, paymentDistance, incomeDays);
  local mailIncome = useMail ? AICargo.GetCargoIncome(catalog.mailCargo, paymentDistance, incomeDays) : 0;
  if (paxIncome < 0 || (useMail && mailIncome < 0)) return null;
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  local newAirportCount = engineStatic != null ? engineStatic.newAirportCount : (reuseA ? 0 : 1) + (reuseB ? 0 : 1);
  local airportMaintenanceAnnual = engineStatic != null ? engineStatic.airportMaintenanceAnnual
      : (AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0
          ? 12 * newAirportCount * plan.airport.maintenance : 0);
  local airportAmortAnnual = engineStatic != null ? engineStatic.airportAmortAnnual
      : (newAirportCount * plan.airport.price * INFRA_AMORT_PCT / 100) / 30;
  local lifeYears = (("ageYears" in plane) && plane.ageYears > 0)
      ? plane.ageYears : (AIEngine.GetMaxAge(plane.id) / 365);
  local vehicleAmortPerPlane = lifeYears > 0 ? plane.price / lifeYears : 0;
  local airportCapital = engineStatic != null ? engineStatic.airportCapital : newAirportCount * plan.airport.price;
  local fleetScanCap = OpexAirFleetScanCap(plan, trip.roundTripDays, paxCapacity, mailCapacity);
  local decisionKDec = engineStatic != null ? engineStatic.decisionKDec : OpexGetCachedDiscountFactor();
  if (decisionKDec < 0) decisionKDec = 0;
  local demand = plan.airRouteDemand;
  /* Cle absente seulement. Un service present mais null reste null : le
   * ternaire de OpexAirPhysicalEconomics ne substitue pas dans ce cas. Les
   * cotes manquantes partagent une seule table vide. */
  local serviceA = ("airStationServiceA" in plan) ? plan.airStationServiceA : null;
  local serviceB = ("airStationServiceB" in plan) ? plan.airStationServiceB : null;
  if (!("airStationServiceA" in plan) || !("airStationServiceB" in plan)) {
    local emptyService = { pickupRate = 0.0, paxRate = 0.0, mailRate = 0.0, lines = 0, vehicles = 0 };
    if (!("airStationServiceA" in plan)) serviceA = emptyService;
    if (!("airStationServiceB" in plan)) serviceB = emptyService;
  }
  local vehicleOffset = OpexAirVehicleRatingOffset(plane);
  local ratingBaseA = vehicleOffset + OPEX_AIR_FRESH_AGE_POINTS
      + (engineStatic != null ? engineStatic.statueRatingA : OpexAirStatueRatingPoints(plan.siteA.town));
  local ratingBaseB = vehicleOffset + OPEX_AIR_FRESH_AGE_POINTS
      + (engineStatic != null ? engineStatic.statueRatingB : OpexAirStatueRatingPoints(plan.siteB.town));
  local runwayServiceDaysA = engineStatic != null ? engineStatic.runwayServiceDaysA
      : OpexAirRunwayServiceDays(trip.airportTypeA);
  local runwayServiceDaysB = engineStatic != null ? engineStatic.runwayServiceDaysB
      : OpexAirRunwayServiceDays(trip.airportTypeB);
  local runwayRateA = engineStatic != null ? engineStatic.runwayRateA
      : (runwayServiceDaysA > 0.0 ? 1.0 / runwayServiceDaysA : 0.0);
  local runwayRateB = engineStatic != null ? engineStatic.runwayRateB
      : (runwayServiceDaysB > 0.0 ? 1.0 / runwayServiceDaysB : 0.0);
  local paxRawA = engineStatic != null ? engineStatic.paxRawA : (("paxRawA" in demand) ? demand.paxRawA : demand.paxA);
  local paxRawB = engineStatic != null ? engineStatic.paxRawB : (("paxRawB" in demand) ? demand.paxRawB : demand.paxB);
  local mailRawA = useMail ? (engineStatic != null ? engineStatic.mailRawA
      : (("mailRawA" in demand) ? demand.mailRawA : demand.mailA)) : 0;
  local mailRawB = useMail ? (engineStatic != null ? engineStatic.mailRawB
      : (("mailRawB" in demand) ? demand.mailRawB : demand.mailB)) : 0;
  local realizationFactor = OpexAirRealizationArmFactor(plan);
  local existingPaxBeforeA = engineStatic != null ? engineStatic.existingPaxBeforeA : 0.0;
  local existingPaxBeforeB = engineStatic != null ? engineStatic.existingPaxBeforeB : 0.0;
  local existingMailBeforeA = engineStatic != null ? engineStatic.existingMailBeforeA : 0.0;
  local existingMailBeforeB = engineStatic != null ? engineStatic.existingMailBeforeB : 0.0;
  local existingPaxIncomeA = engineStatic != null ? engineStatic.existingPaxIncomeA : 0.0;
  local existingPaxIncomeB = engineStatic != null ? engineStatic.existingPaxIncomeB : 0.0;
  local existingMailIncomeA = engineStatic != null ? engineStatic.existingMailIncomeA : 0.0;
  local existingMailIncomeB = engineStatic != null ? engineStatic.existingMailIncomeB : 0.0;
  return {
    catalog = catalog, plan = plan, plane = plane, demand = demand,
    useMail = useMail, observedMail = observedMail,
    paxCapacity = paxCapacity, mailCapacity = mailCapacity, trip = trip,
    paymentDistance = paymentDistance, incomeDays = incomeDays,
    paxIncome = paxIncome, mailIncome = mailIncome,
    newAirportCount = newAirportCount,
    airportMaintenanceAnnual = airportMaintenanceAnnual,
    airportAmortAnnual = airportAmortAnnual, airportCapital = airportCapital,
    lifeYears = lifeYears, vehicleAmortPerPlane = vehicleAmortPerPlane,
    fleetScanCap = fleetScanCap, decisionKDec = decisionKDec,
    serviceA = serviceA, serviceB = serviceB,
    ratingBaseA = ratingBaseA, ratingBaseB = ratingBaseB,
    runwayServiceDaysA = runwayServiceDaysA, runwayServiceDaysB = runwayServiceDaysB,
    runwayRateA = runwayRateA, runwayRateB = runwayRateB,
    paxRawA = paxRawA, paxRawB = paxRawB, mailRawA = mailRawA, mailRawB = mailRawB,
    realizationFactor = realizationFactor,
    existingPaxBeforeA = existingPaxBeforeA, existingPaxBeforeB = existingPaxBeforeB,
    existingMailBeforeA = existingMailBeforeA, existingMailBeforeB = existingMailBeforeB,
    existingPaxIncomeA = existingPaxIncomeA, existingPaxIncomeB = existingPaxIncomeB,
    existingMailIncomeA = existingMailIncomeA, existingMailIncomeB = existingMailIncomeB
  };
}

/* Une profondeur N fixe. Meme arithmetique que l'unique iteration de
 * OpexAirPhysicalEconomics(..., fixedPlanes=N, decisionOnly=false). Le snapshot
 * de profit est le clone du snapshot de decision, sans la cle score. */
function OpexAirOneOrTwoDepth(inv, planes)
{
  local catalog = inv.catalog;
  local plan = inv.plan;
  local plane = inv.plane;
  local demand = inv.demand;
  local useMail = inv.useMail;
  local paxCapacity = inv.paxCapacity;
  local mailCapacity = inv.mailCapacity;
  local trip = inv.trip;
  local paymentDistance = inv.paymentDistance;
  local incomeDays = inv.incomeDays;
  local paxIncome = inv.paxIncome;
  local mailIncome = inv.mailIncome;
  local newAirportCount = inv.newAirportCount;
  local airportMaintenanceAnnual = inv.airportMaintenanceAnnual;
  local airportAmortAnnual = inv.airportAmortAnnual;
  local airportCapital = inv.airportCapital;
  local lifeYears = inv.lifeYears;
  local vehicleAmortPerPlane = inv.vehicleAmortPerPlane;
  local fleetScanCap = inv.fleetScanCap;
  local decisionKDec = inv.decisionKDec;
  local serviceA = inv.serviceA;
  local serviceB = inv.serviceB;
  local ratingBaseA = inv.ratingBaseA;
  local ratingBaseB = inv.ratingBaseB;
  local runwayServiceDaysA = inv.runwayServiceDaysA;
  local runwayServiceDaysB = inv.runwayServiceDaysB;
  local runwayRateA = inv.runwayRateA;
  local runwayRateB = inv.runwayRateB;
  local paxRawA = inv.paxRawA;
  local paxRawB = inv.paxRawB;
  local mailRawA = inv.mailRawA;
  local mailRawB = inv.mailRawB;
  local realizationFactor = inv.realizationFactor;
  local existingPaxBeforeA = inv.existingPaxBeforeA;
  local existingPaxBeforeB = inv.existingPaxBeforeB;
  local existingMailBeforeA = inv.existingMailBeforeA;
  local existingMailBeforeB = inv.existingMailBeforeB;
  local existingPaxIncomeA = inv.existingPaxIncomeA;
  local existingPaxIncomeB = inv.existingPaxIncomeB;
  local existingMailIncomeA = inv.existingMailIncomeA;
  local existingMailIncomeB = inv.existingMailIncomeB;
  local decisionOnly = false;
  local requestedCandidatePickupRate = planes.tofloat() / trip.roundTripDays;
  local requestedStationPickupRateA = serviceA.pickupRate + requestedCandidatePickupRate;
  local requestedStationPickupRateB = serviceB.pickupRate + requestedCandidatePickupRate;
  local runwayScaleA = 1.0;
  local runwayScaleB = 1.0;
  if (runwayRateA > 0.0 && requestedStationPickupRateA > runwayRateA) {
    runwayScaleA = runwayRateA / requestedStationPickupRateA;
  }
  if (runwayRateB > 0.0 && requestedStationPickupRateB > runwayRateB) {
    runwayScaleB = runwayRateB / requestedStationPickupRateB;
  }
  local candidateRunwayScale = runwayScaleA < runwayScaleB ? runwayScaleA : runwayScaleB;
  local candidatePickupRate = requestedCandidatePickupRate * candidateRunwayScale;
  if (candidatePickupRate <= 0.0) return null;
  local existingPickupRateA = serviceA.pickupRate * runwayScaleA;
  local existingPickupRateB = serviceB.pickupRate * runwayScaleB;
  local existingPaxRateA = serviceA.paxRate * runwayScaleA;
  local existingPaxRateB = serviceB.paxRate * runwayScaleB;
  local existingMailRateA = useMail ? serviceA.mailRate * runwayScaleA : 0.0;
  local existingMailRateB = useMail ? serviceB.mailRate * runwayScaleB : 0.0;
  local headwayDays = 1.0 / candidatePickupRate;
  local stationPickupRateA = existingPickupRateA + candidatePickupRate;
  local stationPickupRateB = existingPickupRateB + candidatePickupRate;
  local candidatePaxRate = paxCapacity * candidatePickupRate;
  local candidateMailRate = useMail ? mailCapacity * candidatePickupRate : 0.0;
  local routeSharePaxA = existingPaxRateA > 0.0
      ? candidatePaxRate / (existingPaxRateA + candidatePaxRate) : 1.0;
  local routeSharePaxB = existingPaxRateB > 0.0
      ? candidatePaxRate / (existingPaxRateB + candidatePaxRate) : 1.0;
  local routeShareMailA = useMail
      ? (existingMailRateA > 0.0 ? candidateMailRate / (existingMailRateA + candidateMailRate) : 1.0)
      : 0.0;
  local routeShareMailB = useMail
      ? (existingMailRateB > 0.0 ? candidateMailRate / (existingMailRateB + candidateMailRate) : 1.0)
      : 0.0;
  local stationHeadwayA = stationPickupRateA > 0.0 ? 1.0 / stationPickupRateA : headwayDays;
  local stationHeadwayB = stationPickupRateB > 0.0 ? 1.0 / stationPickupRateB : headwayDays;
  local paxVisitCapA = stationPickupRateA > 0.0
      ? (existingPaxRateA + paxCapacity * candidatePickupRate) / stationPickupRateA : paxCapacity;
  local paxVisitCapB = stationPickupRateB > 0.0
      ? (existingPaxRateB + paxCapacity * candidatePickupRate) / stationPickupRateB : paxCapacity;
  local mailVisitCapA = useMail && stationPickupRateA > 0.0
      ? (existingMailRateA + mailCapacity * candidatePickupRate) / stationPickupRateA : 0.0;
  local mailVisitCapB = useMail && stationPickupRateB > 0.0
      ? (existingMailRateB + mailCapacity * candidatePickupRate) / stationPickupRateB : 0.0;
  local paxRatingA = OpexAirRatingTarget(
      plane, plan.siteA.town, paxRawA, stationHeadwayA, paxVisitCapA, ratingBaseA, decisionOnly);
  local paxRatingB = OpexAirRatingTarget(
      plane, plan.siteB.town, paxRawB, stationHeadwayB, paxVisitCapB, ratingBaseB, decisionOnly);
  /* Pas de table MAIL vide quand le courrier est calcule : elle serait jete. */
  local mailRatingA = null;
  local mailRatingB = null;
  if (useMail) {
    mailRatingA = OpexAirRatingTarget(
        plane, plan.siteA.town, mailRawA, stationHeadwayA, mailVisitCapA, ratingBaseA, decisionOnly);
    mailRatingB = OpexAirRatingTarget(
        plane, plan.siteB.town, mailRawB, stationHeadwayB, mailVisitCapB, ratingBaseB, decisionOnly);
  } else {
    mailRatingA = { points = 0, offered = 0.0, waitingUpper = 0.0, ratingWaiting = 0.0, cycled = false };
    mailRatingB = mailRatingA;
  }
  local paxRatingPointsA = decisionOnly ? paxRatingA : paxRatingA.points;
  local paxRatingPointsB = decisionOnly ? paxRatingB : paxRatingB.points;
  local mailRatingPointsA = decisionOnly ? mailRatingA : mailRatingA.points;
  local mailRatingPointsB = decisionOnly ? mailRatingB : mailRatingB.points;
  local stationPaxA = OpexAirStationAllocMonthly(
      paxRawA, paxRatingPointsA, ("paxCompetitionA" in demand) ? demand.paxCompetitionA : null);
  local stationPaxB = OpexAirStationAllocMonthly(
      paxRawB, paxRatingPointsB, ("paxCompetitionB" in demand) ? demand.paxCompetitionB : null);
  local stationMailA = useMail ? OpexAirStationAllocMonthly(
      mailRawA, mailRatingPointsA, ("mailCompetitionA" in demand) ? demand.mailCompetitionA : null) : 0.0;
  local stationMailB = useMail ? OpexAirStationAllocMonthly(
      mailRawB, mailRatingPointsB, ("mailCompetitionB" in demand) ? demand.mailCompetitionB : null) : 0.0;
  local offeredPaxA = stationPaxA * routeSharePaxA;
  local offeredPaxB = stationPaxB * routeSharePaxB;
  local offeredMailA = stationMailA * routeShareMailA;
  local offeredMailB = stationMailB * routeShareMailB;
  local daysPerMonth = OpexEstimDaysPerMonth();
  local departuresPerDirectionMonth = daysPerMonth * candidatePickupRate;
  local paxDirectionCapacity = paxCapacity.tofloat() * departuresPerDirectionMonth;
  local mailDirectionCapacity = useMail ? mailCapacity.tofloat() * departuresPerDirectionMonth : 0.0;
  local carriedPaxA = (offeredPaxA < paxDirectionCapacity ? offeredPaxA : paxDirectionCapacity).tointeger();
  local carriedPaxB = (offeredPaxB < paxDirectionCapacity ? offeredPaxB : paxDirectionCapacity).tointeger();
  local carriedMailA = (offeredMailA < mailDirectionCapacity ? offeredMailA : mailDirectionCapacity).tointeger();
  local carriedMailB = (offeredMailB < mailDirectionCapacity ? offeredMailB : mailDirectionCapacity).tointeger();
  local carriedPax = carriedPaxA + carriedPaxB;
  local carriedMail = carriedMailA + carriedMailB;
  local existingPaxAfterA = stationPaxA * (1.0 - routeSharePaxA);
  local existingPaxAfterB = stationPaxB * (1.0 - routeSharePaxB);
  local existingPaxCapacityA = existingPaxRateA * daysPerMonth;
  local existingPaxCapacityB = existingPaxRateB * daysPerMonth;
  if (existingPaxAfterA > existingPaxCapacityA) existingPaxAfterA = existingPaxCapacityA;
  if (existingPaxAfterB > existingPaxCapacityB) existingPaxAfterB = existingPaxCapacityB;
  local lostPaxA = existingPaxBeforeA > existingPaxAfterA ? existingPaxBeforeA - existingPaxAfterA : 0.0;
  local lostPaxB = existingPaxBeforeB > existingPaxAfterB ? existingPaxBeforeB - existingPaxAfterB : 0.0;
  local existingMailAfterA = existingMailBeforeA;
  local existingMailAfterB = existingMailBeforeB;
  if (useMail) {
    existingMailAfterA = stationMailA * (1.0 - routeShareMailA);
    existingMailAfterB = stationMailB * (1.0 - routeShareMailB);
    local existingMailCapacityA = existingMailRateA * daysPerMonth;
    local existingMailCapacityB = existingMailRateB * daysPerMonth;
    if (existingMailAfterA > existingMailCapacityA) existingMailAfterA = existingMailCapacityA;
    if (existingMailAfterB > existingMailCapacityB) existingMailAfterB = existingMailCapacityB;
  }
  local lostMailA = existingMailBeforeA > existingMailAfterA ? existingMailBeforeA - existingMailAfterA : 0.0;
  local lostMailB = existingMailBeforeB > existingMailAfterB ? existingMailBeforeB - existingMailAfterB : 0.0;
  local rawCannibalLossAnnual = (12.0 * (lostPaxA * existingPaxIncomeA
      + lostPaxB * existingPaxIncomeB + lostMailA * existingMailIncomeA
      + lostMailB * existingMailIncomeB)).tointeger();
  local cannibalLossAnnual = rawCannibalLossAnnual > 0
      ? (rawCannibalLossAnnual.tofloat() * realizationFactor).tointeger() : 0;
  local rawRevenuePaxAnnual = (12.0 * carriedPax.tofloat() * paxIncome).tointeger();
  local rawRevenueMailAnnual = (12.0 * carriedMail.tofloat() * mailIncome).tointeger();
  local rawRevenueAnnual = rawRevenuePaxAnnual + rawRevenueMailAnnual;
  local revenuePaxAnnual = (rawRevenuePaxAnnual.tofloat() * realizationFactor).tointeger();
  local revenueMailAnnual = (rawRevenueMailAnnual.tofloat() * realizationFactor).tointeger();
  local revenueAnnual = revenuePaxAnnual + revenueMailAnnual - cannibalLossAnnual;
  local vehicleRunningAnnual = planes * plane.runningCost;
  local runningAnnual = vehicleRunningAnnual + airportMaintenanceAnnual;
  local vehicleAmortAnnual = planes * vehicleAmortPerPlane;
  local amortAnnual = vehicleAmortAnnual + airportAmortAnnual;
  local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
  local capital = airportCapital + planes * plane.price;
  local immobilise = (TRANSIT_COST_PERMILLE > 0) ? (revenueAnnual * trip.roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
  local totalCapital = capital + immobilise;
  local roi = totalCapital > 0 ? (profitAnnual * 1000) / totalCapital : 0;
  local decisionCapital = totalCapital;
  local decisionScore = decisionCapital > 0
      ? (profitAnnual.tofloat() * 1000.0) / decisionCapital.tofloat() : 0.0;
  local scoreBest = {
    planes = planes, targetPlanes = planes, score = decisionScore,
    profitAnnual = profitAnnual, revenueAnnual = revenueAnnual,
    revenuePaxAnnual = revenuePaxAnnual, revenueMailAnnual = revenueMailAnnual,
    rawRevenueAnnual = rawRevenueAnnual, realizationFactor = realizationFactor,
    cannibalLossAnnual = cannibalLossAnnual, rawCannibalLossAnnual = rawCannibalLossAnnual,
    lostPaxA = lostPaxA, lostPaxB = lostPaxB,
    lostMailA = lostMailA, lostMailB = lostMailB,
    airRealizationApplied = true,
    runningAnnual = runningAnnual, vehicleRunningAnnual = vehicleRunningAnnual,
    infraRunningAnnual = airportMaintenanceAnnual,
    amortAnnual = amortAnnual, vehicleAmortAnnual = vehicleAmortAnnual,
    infraAmortAnnual = airportAmortAnnual, capital = capital, immobilise = immobilise, roi = roi,
    planePrice = plane.price, lifeYears = lifeYears,
    airportCapital = airportCapital, newAirportCount = newAirportCount,
    ratingBaseA = ratingBaseA, ratingBaseB = ratingBaseB,
    flightDays = trip.flightDays, maneuverDays = trip.maneuverDays,
    physicalOneWayDays = trip.physicalOneWayDays,
    hubDelayA = trip.hubDelayA, hubDelayB = trip.hubDelayB,
    hubDelayObsA = trip.hubDelayObsA, hubDelayObsB = trip.hubDelayObsB,
    hubDelayWindowObsA = trip.hubDelayWindowObsA, hubDelayWindowObsB = trip.hubDelayWindowObsB,
    hubDelayVarianceA = trip.hubDelayVarianceA, hubDelayVarianceB = trip.hubDelayVarianceB,
    oneWayDays = trip.oneWayDays, roundTripDays = trip.roundTripDays, headwayDays = headwayDays,
    stationHeadwayA = stationHeadwayA, stationHeadwayB = stationHeadwayB,
    existingPickupRateA = serviceA.pickupRate, existingPickupRateB = serviceB.pickupRate,
    existingPaxRateA = serviceA.paxRate, existingPaxRateB = serviceB.paxRate,
    existingMailRateA = serviceA.mailRate, existingMailRateB = serviceB.mailRate,
    runwayServiceDaysA = runwayServiceDaysA, runwayServiceDaysB = runwayServiceDaysB,
    runwayScaleA = runwayScaleA, runwayScaleB = runwayScaleB,
    requestedPickupRate = requestedCandidatePickupRate, pickupRate = candidatePickupRate,
    stationRating = ((paxRatingPointsA + paxRatingPointsB) * 50.0 / 255.0),
    ratingPaxA = paxRatingPointsA, ratingPaxB = paxRatingPointsB,
    ratingMailA = mailRatingPointsA, ratingMailB = mailRatingPointsB,
    routeSharePaxA = routeSharePaxA, routeSharePaxB = routeSharePaxB,
    routeShareMailA = routeShareMailA, routeShareMailB = routeShareMailB,
    waitingPaxA = paxRatingA.waitingUpper, waitingPaxB = paxRatingB.waitingUpper,
    waitingMailA = mailRatingA.waitingUpper, waitingMailB = mailRatingB.waitingUpper,
    ratingCycle = paxRatingA.cycled || paxRatingB.cycled || mailRatingA.cycled || mailRatingB.cycled,
    paymentDistance = paymentDistance, incomeDays = incomeDays, paxIncome = paxIncome, mailIncome = mailIncome,
    paxCapacity = paxCapacity, mailCapacity = mailCapacity, mailKnown = useMail,
    departuresPerDirectionMonth = departuresPerDirectionMonth,
    paxDirectionCapacity = paxDirectionCapacity, mailDirectionCapacity = mailDirectionCapacity,
    offeredPaxA = offeredPaxA, offeredPaxB = offeredPaxB, offeredMailA = offeredMailA, offeredMailB = offeredMailB,
    carriedPaxA = carriedPaxA, carriedPaxB = carriedPaxB, carriedMailA = carriedMailA, carriedMailB = carriedMailB,
    carriedPax = carriedPax, carriedMail = carriedMail, carried = carriedPax + carriedMail,
    fleetScanCap = fleetScanCap,
  };
  local best = clone scoreBest;
  delete best.score;
  local fleetEvaluated = 1;
  /* Apres delete, best n'a pas score. decisionEconomics le garde, comme
   * le litteral scoreBest de OpexAirPhysicalEconomics a N fixe. */
  scoreBest.fleetEvaluated <- fleetEvaluated;
  scoreBest.fleetBoundPruned <- false;
  scoreBest.decisionKDec <- decisionKDec;
  scoreBest.decisionPlanes <- scoreBest.planes;
  scoreBest.decisionScore <- scoreBest.score;
  scoreBest.decisionProfitAnnual <- scoreBest.profitAnnual;
  scoreBest.decisionRevenueAnnual <- scoreBest.revenueAnnual;
  scoreBest.decisionCapital <- scoreBest.capital;
  scoreBest.decisionCarriedPax <- scoreBest.carriedPax;
  scoreBest.decisionCarriedMail <- scoreBest.carriedMail;
  scoreBest.decisionCarried <- scoreBest.carried;
  scoreBest.decisionStationRating <- scoreBest.stationRating;
  scoreBest.decisionHeadwayDays <- scoreBest.headwayDays;
  scoreBest.decisionRunwayScaleA <- scoreBest.runwayScaleA;
  scoreBest.decisionRunwayScaleB <- scoreBest.runwayScaleB;
  scoreBest.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
  scoreBest.decisionPickupRate <- scoreBest.pickupRate;
  best.decisionKDec <- decisionKDec;
  best.decisionPlanes <- scoreBest.planes;
  best.decisionScore <- scoreBest.score;
  best.decisionProfitAnnual <- scoreBest.profitAnnual;
  best.decisionRevenueAnnual <- scoreBest.revenueAnnual;
  best.decisionCapital <- scoreBest.capital;
  best.decisionCarriedPax <- scoreBest.carriedPax;
  best.decisionCarriedMail <- scoreBest.carriedMail;
  best.decisionCarried <- scoreBest.carried;
  best.decisionStationRating <- scoreBest.stationRating;
  best.decisionHeadwayDays <- scoreBest.headwayDays;
  best.decisionRunwayScaleA <- scoreBest.runwayScaleA;
  best.decisionRunwayScaleB <- scoreBest.runwayScaleB;
  best.decisionRequestedPickupRate <- scoreBest.requestedPickupRate;
  best.decisionPickupRate <- scoreBest.pickupRate;
  best.decisionEconomics <- scoreBest;
  best.engineMailKnown <- inv.observedMail;
  scoreBest.engineMailKnown <- inv.observedMail;
  return best;
}

/* Relit les invariants seulement si la date a bouge entre N=1 et N=2
 * (inflation, frontiere de mois, ou jour : le second appel historique
 * relirait GetCargoIncome). Sinon les deux profondeurs partagent le
 * meme passage. */
function OpexAirOneOrTwoFused(catalog, plan, plane)
{
  local dateBefore = AIDate.GetCurrentDate();
  local inv = OpexAirOneOrTwoInvariants(catalog, plan, plane);
  local econ1 = inv == null ? null : OpexAirOneOrTwoDepth(inv, 1);
  if (AIDate.GetCurrentDate() != dateBefore) {
    inv = OpexAirOneOrTwoInvariants(catalog, plan, plane);
  }
  local econ2 = inv == null ? null : OpexAirOneOrTwoDepth(inv, 2);
  local chosen = econ1;
  if (econ2 != null) {
    if (chosen == null) {
      chosen = econ2;
    } else {
      local score1 = ("decisionScore" in econ1) ? econ1.decisionScore : econ1.score;
      local score2 = ("decisionScore" in econ2) ? econ2.decisionScore : econ2.score;
      local profit1 = ("decisionProfitAnnual" in econ1) ? econ1.decisionProfitAnnual : econ1.profitAnnual;
      local profit2 = ("decisionProfitAnnual" in econ2) ? econ2.decisionProfitAnnual : econ2.profitAnnual;
      if (score2 > score1 || (score2 == score1 && profit2 > profit1)) chosen = econ2;
    }
  }
  return { initial = chosen, full = chosen };
}

/* Deux evaluations seulement, N=1 puis N=2. Le meilleur score de decision
 * gagne ; a score egal, le profit de decision ; a profit egal, N=1.
 * initial et full decrivent le meme N, pour que le chantier, le classement
 * et le financement lisent la meme profondeur. Le choix du moteur reste
 * celui du scan N d'ouverture dans OpexAirChooseRoutePlane.
 * Les deux profondeurs partagent les invariants via OpexAirOneOrTwoFused. */
function OpexAirOneOrTwoWinner(catalog, plan, plane, engineContext)
{
  return OpexAirOneOrTwoFused(catalog, plan, plane);
}

function OpexAirWinnerEconomics(catalog, plan, plane, engineContext = null)
{
  return OpexAirOneOrTwoWinner(catalog, plan, plane, engineContext);
}

function OpexAirEngineContextMatches(ctx, catalog, plan, plane, paxCapacity = null, mailCapacity = null)
{
  if (ctx == null || ctx.catalog != catalog || ctx.plan != plan || ctx.plane != plane || ctx.date != AIDate.GetCurrentDate()
      || !("sharedAircraftInputs" in plan) || !("airRouteDemand" in plan) || ctx.engineStatic != plan.sharedAircraftInputs
      || ctx.demand != plan.airRouteDemand || ctx.distance != plan.distance || ctx.price != plane.price
      || ctx.speed != (("speed" in plane) ? plane.speed : null) || ctx.ageYears != (("ageYears" in plane) ? plane.ageYears : null)
      || ctx.paxCargo != catalog.paxCargo || ctx.mailCargo != (("mailCargo" in catalog) ? catalog.mailCargo : -1)
      || ctx.incomeDays != (OpexAirPhysicalPaymentDays(ctx.trip))) return false;
  local known = false;
  local pax = plane.capacity;
  local mail = 0;
  if (plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED) {
    local caps = OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id];
    if (caps != null && caps.pax > 0 && caps.mail >= 0) {
      pax = caps.pax; mail = caps.mail; known = true;
    }
  } else {
    mail = OpexAirColdStartMailCapacity(pax);
  }
  return ctx.mailKnown == known && ctx.paxCapacity == pax && ctx.mailCapacity == mail
      && (paxCapacity == null || paxCapacity == pax)
      && (mailCapacity == null || mailCapacity == mail);
}

/* Borne superieure bon marche du score initial aerien a un avion. Elle ignore
 * rating, partage de route et saturation de piste, mais respecte la capacite
 * physique d'UN avion a sa cadence de rotation exacte. Elle reste donc
 * optimiste sans pretendre qu'un petit avion peut transporter 100 % d'une
 * grosse ville. Sert a ordonner les moteurs. La calibration du revenu peut
 * depasser cette borne, donc le scan evalue tous les candidats viables. */
function OpexAirInitialEngineUpperScore(catalog, plan, plane, engineContext = null)
{
  if (catalog == null || plan == null || plane == null || !("airRouteDemand" in plan)
      || !("sharedAircraftInputs" in plan) || plan.sharedAircraftInputs == null
      || plane.price <= 0 || plane.runningCost < 0) return null;
  local st = plan.sharedAircraftInputs;
  if (engineContext != null && !OpexAirEngineContextMatches(engineContext, catalog, plan, plane)) {
    engineContext = null;
  }
  local paxCapacity = plane.capacity;
  local mailCapacity = 0;
  local trip = engineContext != null ? engineContext.trip : OpexAirPhysicalTripModel(plan, plane);
  if (trip == null || trip.roundTripDays <= 0.0) return null;
  local incomeDays = engineContext != null ? engineContext.incomeDays
      : (OpexAirPhysicalPaymentDays(trip));
  local paxIncome = engineContext != null ? engineContext.paxIncome
      : AICargo.GetCargoIncome(catalog.paxCargo, st.paymentDistance, incomeDays);
  if (paxIncome < 0) return null;
  local useMail = false;
  if (plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED) {
    local caps = OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id];
    if (caps != null && caps.pax > 0 && caps.mail >= 0) {
      paxCapacity = caps.pax;
      mailCapacity = caps.mail;
      useMail = mailCapacity > 0 && ("mailCargo" in catalog) && catalog.mailCargo >= 0;
    }
  } else {
    mailCapacity = OpexAirColdStartMailCapacity(paxCapacity);
    useMail = mailCapacity > 0 && ("mailCargo" in catalog) && catalog.mailCargo >= 0;
  }
  if (paxCapacity <= 0) return null;
  local mailIncome = engineContext != null ? engineContext.mailIncome
      : (useMail ? AICargo.GetCargoIncome(catalog.mailCargo, st.paymentDistance, incomeDays) : 0);
  if (useMail && mailIncome < 0) return null;
  local departuresPerDirectionMonth = OpexEstimDaysPerMonth() / trip.roundTripDays;
  local paxDirectionCapacity = paxCapacity.tofloat() * departuresPerDirectionMonth;
  local paxUpperA = st.paxRawA.tofloat() < paxDirectionCapacity ? st.paxRawA.tofloat() : paxDirectionCapacity;
  local paxUpperB = st.paxRawB.tofloat() < paxDirectionCapacity ? st.paxRawB.tofloat() : paxDirectionCapacity;
  local mailUpperA = 0.0;
  local mailUpperB = 0.0;
  if (useMail) {
    local mailDirectionCapacity = mailCapacity.tofloat() * departuresPerDirectionMonth;
    mailUpperA = st.mailRawA.tofloat() < mailDirectionCapacity ? st.mailRawA.tofloat() : mailDirectionCapacity;
    mailUpperB = st.mailRawB.tofloat() < mailDirectionCapacity ? st.mailRawB.tofloat() : mailDirectionCapacity;
  }
  local revenueUpper = (12.0 * (paxUpperA + paxUpperB) * paxIncome
      + 12.0 * (mailUpperA + mailUpperB) * mailIncome).tointeger();
  local lifeYears = engineContext != null ? engineContext.lifeYears : ((("ageYears" in plane) && plane.ageYears > 0)
      ? plane.ageYears : (AIEngine.GetMaxAge(plane.id) / 365));
  local amort = engineContext != null ? engineContext.amort : (lifeYears > 0 ? plane.price / lifeYears : 0);
  local profitUpper = revenueUpper - plane.runningCost - st.airportMaintenanceAnnual
      - amort - st.airportAmortAnnual;
  local capital = st.airportCapital + plane.price;
  return capital > 0 ? profitUpper.tofloat() * 1000.0 / capital.tofloat() : 0.0;
}

/* La serie de victoires du meme moteur sert uniquement au journaldu choix de moteur.
 * Elle ne dispense jamais du balayage exhaustif. */
const OPEX_AIR_WINNER_STREAK = 8;

function OpexAirEngineLogDate()
{
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetMonth(date);
  local day = AIDate.GetDayOfMonth(date);
  return AIDate.GetYear(date) + "-"
      + (month < 10 ? "0" + month : "" + month) + "-"
      + (day < 10 ? "0" + day : "" + day);
}

function OpexAirTrackWinningEngine(airportType, best)
{
  if (!(airportType in OPEX_AIR_WINNER_ENGINE_STATE)) {
    OPEX_AIR_WINNER_ENGINE_STATE.rawset(airportType, {
      engine = -1, streak = 0, established = false
    });
  }
  if (best == null) return;
  local state = OPEX_AIR_WINNER_ENGINE_STATE[airportType];
  local winnerId = best.plane.id;
  local prev = state.engine;
  if (prev == winnerId) {
    state.streak++;
  } else {
    state.engine = winnerId;
    state.streak = 1;
    state.established = false;
  }
  if (!state.established && state.streak >= OPEX_AIR_WINNER_STREAK) {
    state.established = true;
    if (OpexProbeText())
      OpexDiagLog("C121_GE event=establish type=" + airportType
          + " eng=" + winnerId + " prev=" + prev + " streak=" + state.streak
          + " date=" + OpexAirEngineLogDate());
  }
}

/* Le classement initial a un avion fixe l'ordre des evaluations, jamais
 * leur nombre. Departage sur le score, le profit puis l'identifiant. */
function OpexAirScanRoutePlaneEngines(catalog, plan)
{
  local perf = OPEX_AIR_PLAN_PERF_STATS;
  local scanTick0 = AIController.GetTick();
  local scanOps0 = AIController.GetOpsTillSuspend();
  local scanMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  local evaluated = 0;
  local known = 0;
  local evalOpsTotal = 0;
  local evalOps = 0;
  local evalSameTick = 0;
  local best = null;
  local candidates = [];
  foreach (plane in catalog.airPlaneChoicesByAirport[plan.airport.type]) {
    if (!AIEngine.IsValidEngine(plane.id) || !AIEngine.IsBuildable(plane.id)) continue;
    if (!OpexAirEngineFitsPlan(plan, plane)) continue;
    if (!OpexAirPlaneInRange(plane, plan.distance)) continue;
    local upperScore = OpexAirInitialEngineUpperScore(catalog, plan, plane);
    if (upperScore == null) continue;
    candidates.append({ plane = plane, upperScore = upperScore });
  }
  candidates.sort(function(a, b) {
    if (a.upperScore > b.upperScore) return -1;
    if (a.upperScore < b.upperScore) return 1;
    if (a.plane.id < b.plane.id) return -1;
    if (a.plane.id > b.plane.id) return 1;
    return 0;
  });
  if (scanMark != null) OpexSpanAgg("air.trip_model.scan", scanMark);
  foreach (candidate in candidates) {
    local plane = candidate.plane;
    local engineMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local tick0 = AIController.GetTick();
    local ops0 = AIController.GetOpsTillSuspend();
    local evaluatedEconomics = OpexAirEngineEconomics(catalog, plan, plane, 1, true, null);
    local tick1 = AIController.GetTick();
    local ops = OpexAirCalcDeltaOps(tick0, ops0);
    if (ops >= 0) evalOpsTotal += ops;
    if (tick1 == tick0 && ops >= 0) {
      evalOps += ops;
      evalSameTick++;
    }
    if (engineMark != null) OpexSpanAgg("air.trip_model.engine", engineMark);
    if (evaluatedEconomics == null || !("decisionScore" in evaluatedEconomics)) {
      continue;
    }
    local economics = (("decisionEconomics" in evaluatedEconomics)
        && evaluatedEconomics.decisionEconomics != null)
        ? evaluatedEconomics.decisionEconomics : evaluatedEconomics;
    evaluated++;
    if (("engineMailKnown" in economics) && economics.engineMailKnown) known++;
    local item = { plane = plane, economics = economics };
    if (best == null
        || economics.decisionScore > best.economics.decisionScore
        || (economics.decisionScore == best.economics.decisionScore
            && economics.decisionProfitAnnual > best.economics.decisionProfitAnnual)
        || (economics.decisionScore == best.economics.decisionScore
            && economics.decisionProfitAnnual == best.economics.decisionProfitAnnual
            && plane.id < best.plane.id)) best = item;
  }
  local scanTick1 = AIController.GetTick();
  plan.aircraftScanTicks <- scanTick1 - scanTick0;
  plan.aircraftScanOps <- OpexAirCalcDeltaOps(scanTick0, scanOps0);
  plan.aircraftEvaluations <- evaluated;
  plan.knownAircraftCount <- known;
  plan.totalAircraftEvalOps <- evalOpsTotal;
  plan.sameTickAircraftEvalOps <- evalOps;
  plan.sameTickAircraftEvaluations <- evalSameTick;
  if (perf != null) {
    if (plan.aircraftScanOps >= 0) perf.scanOps += plan.aircraftScanOps;
    perf.scanTicks += plan.aircraftScanTicks;
    perf.engineEvals += evaluated;
  }
  return best;
}

/* Les invariants de route sont prepares une seule fois par projet. */
function OpexAirChooseRoutePlane(catalog, plan, lines = null)
{
  if (catalog == null || plan == null
      || !("airport" in plan) || plan.airport == null
      || !("distance" in plan)
      || catalog.airPlaneChoicesByAirport == null
      || !(plan.airport.type in catalog.airPlaneChoicesByAirport)) return null;
  local perf = OPEX_AIR_PLAN_PERF_STATS;
  if (perf != null) perf.calls++;
  local demandMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  OpexAirPrepareDemandShadow(catalog, plan, lines);
  if (demandMark != null) OpexSpanAgg("air.trip_model.demand", demandMark);
  if (perf != null && ("airDemandEstimateOps" in plan)) {
    if (plan.airDemandEstimateOps >= 0) perf.demandOps += plan.airDemandEstimateOps;
    perf.demandTicks += ("airDemandEstimateTicks" in plan) ? plan.airDemandEstimateTicks : 0;
  }
  if (!("airRouteDemand" in plan)) return null;
  local staticTick0 = AIController.GetTick();
  local staticOps0 = AIController.GetOpsTillSuspend();
  local staticMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  OpexAirPrepareEngineStatic(catalog, plan);
  if (staticMark != null) OpexSpanAgg("air.trip_model.static", staticMark);
  local staticTick1 = AIController.GetTick();
  plan.sharedAircraftInputTicks <- staticTick1 - staticTick0;
  plan.sharedAircraftInputOps <- OpexAirCalcDeltaOps(staticTick0, staticOps0);
  if (perf != null) {
    if (plan.sharedAircraftInputOps >= 0) perf.staticOps += plan.sharedAircraftInputOps;
    perf.staticTicks += plan.sharedAircraftInputTicks;
  }

  local best = OpexAirScanRoutePlaneEngines(catalog, plan);
  OpexAirTrackWinningEngine(plan.airport.type, best);
  if (best == null) {
    if (perf != null) perf.noWinner++;
    return null;
  }
  /* Pour le moteur elu, comparer une et deux machines a l'ouverture. */
  local fullTick0 = AIController.GetTick();
  local fullOps0 = AIController.GetOpsTillSuspend();
  local winnerMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  local winnerEconomics = OpexAirWinnerEconomics(catalog, plan, best.plane);
  local initialEconomics = winnerEconomics.initial;
  local fullBest = winnerEconomics.full;
  local fullTick1 = AIController.GetTick();
  plan.winningAircraftEvalTicks <- fullTick1 - fullTick0;
  plan.winningAircraftEvalOps <- OpexAirCalcDeltaOps(fullTick0, fullOps0);
  if (perf != null) {
    if (plan.winningAircraftEvalOps >= 0) perf.winnerOps += plan.winningAircraftEvalOps;
    perf.winnerTicks += plan.winningAircraftEvalTicks;
  }
  if (initialEconomics == null) {
    if (winnerMark != null) OpexSpanAgg("air.trip_model.winner", winnerMark);
    return null;
  }
  if (fullBest == null) fullBest = initialEconomics;
  local decisionEconomics = fullBest;
  local portfolioEconomics = null;
  plan.chosenAircraftEngineId <- best.plane.id;
  plan.chosenMailCapacityKnown <- (("engineMailKnown" in initialEconomics) && initialEconomics.engineMailKnown);
  if (winnerMark != null) OpexSpanAgg("air.trip_model.winner", winnerMark);
  local routeChoice = { plane = best.plane, economics = initialEconomics, decisionEconomics = decisionEconomics,
      portfolioEconomics = portfolioEconomics, targetPlanes = initialEconomics.planes };
  return routeChoice;
}
