// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut (R11) : modele de trajet, cadence et capacites des aeroports. */
/* C100.1 : cout de manoeuvre faible charge, isole du helper historique
 * OpexAirManeuverDays utilise aussi par le decoupage modal.
 *
 * OpenTTD 15.3 limite le roulage a SPEED_LIMIT_TAXI=50. La limite est
 * multipliee par vehicle.plane_speed dans UpdateAircraftSpeed puis le
 * deplacement est redivise par ce meme facteur : cote NoAI, l'equivalent est
 * donc 50, sans nouveau / plane_speed.
 *
 * Le proxy W+H historique compte tout le demi-perimetre des deux emprises.
 * La FTA AT_LARGE 6x6 n'en parcourt qu'environ 2/3 sur un aller complet
 * (taxi terminal->piste + sortie de piste->terminal). Ce facteur ramene le
 * socle AT_LARGE a ~15 j, coherent avec la sonde timetable faible charge,
 * tout en restant fonction de la geometrie de l'aeroport et non d'un EngineID. */
function OpexAirTaxiManeuverDays(engineId, srcType, dstType)
{
  local maxSpeed = AIEngine.GetMaxSpeed(engineId).tofloat();
  if (maxSpeed < 1.0) maxSpeed = 1.0;
  local taxiSpeed = maxSpeed < 50.0 ? maxSpeed : 50.0;
  local groundTiles = 8.0;
  if (srcType != null && dstType != null && OpexAirTypeKnown(srcType)
      && OpexAirTypeKnown(dstType)) {
    groundTiles = (AIAirport.GetAirportWidth(srcType) + AIAirport.GetAirportHeight(srcType)
                   + AIAirport.GetAirportWidth(dstType) + AIAirport.GetAirportHeight(dstType)).tofloat();
    groundTiles = groundTiles * 2.0 / 3.0;
  }
  local ticksPerDay = OpexTicksPerDay(null);
  local taxiDays = groundTiles * OpexDaysPerTile(taxiSpeed, ticksPerDay);
  local verticalDays = 300.0 / ticksPerDay;
  return taxiDays + verticalDays;
}

/* C100.1 : vitesse NoAI directe et manoeuvres de l'emprise. Sans moteur ou
 * type d'aeroport valide, le forfait historique de trois jours s'applique. */
function OpexAirTripModel(speed, capacity, distance, engineId, airportType)
{
  local effectiveSpeed = speed.tofloat();
  if (effectiveSpeed < 1.0) effectiveSpeed = 1.0;
  local flightDays = distance.tofloat() / (0.036 * effectiveSpeed);
  local airportDelayDays = 3.0;
  if (engineId >= 0 && airportType >= 0
      && AIEngine.IsValidEngine(engineId) && OpexAirTypeKnown(airportType)) {
    airportDelayDays = OpexAirTaxiManeuverDays(engineId, airportType, airportType);
  }
  local oneWayDays = flightDays + airportDelayDays;
  if (oneWayDays < 1.0) oneWayDays = 1.0;
  local roundTripDays = 2.0 * oneWayDays;
  local tripsPerMonth = OpexEstimDaysPerMonth() / oneWayDays;
  return {
    effectiveSpeed = effectiveSpeed, flightDays = flightDays,
    airportDelayDays = airportDelayDays, oneWayDays = oneWayDays,
    roundTripDays = roundTripDays, tripsPerMonth = tripsPerMonth,
    capacityPerPlane = capacity * tripsPerMonth,
  };
}

/* Compte les lignes aeriennes vivantes qui touchent CET aeroport. Les champs stationA/B sont
 * des TUILES : chaque comparaison passe donc par GetStationID, comme le controle des hubs de
 * batch dans main.nut. */
function OpexAirLiveRoutesAtAirport(airportTile, lines)
{
  if (airportTile == null || !AIMap.IsValidTile(airportTile) || lines == null) return 0;
  local station = AIStation.GetStationID(airportTile);
  if (!AIStation.IsValidStation(station)) return 0;
  local routes = 0;
  foreach (other in lines) {
    if (!("mode" in other) || other.mode != "air") continue;
    local live = false;
    if (("vehicles" in other) && other.vehicles != null) {
      foreach (v in other.vehicles) {
        if (AIVehicle.IsValidVehicle(v)) { live = true; break; }
      }
    } else if (("vehicle" in other) && AIVehicle.IsValidVehicle(other.vehicle)) {
      live = true;
    }
    if (!live) continue;
    local otherA = ("stationA" in other) ? OpexAirLineStationId(other, 0) : -1;
    local otherB = ("stationB" in other) ? OpexAirLineStationId(other, 1) : -1;
    if (otherA == station || otherB == station) routes++;
  }
  return routes;
}

/* C16 : Creneau physique d'absorption de la piste (en jours par atterrissage).
 * Tire du modele de cadence d'AAAHogEx (air.nut:10-75). */
function OpexAirportStationDateSpan(airportType)
{
  switch (airportType) {
    case AIAirport.AT_SMALL: return 20;
    case AIAirport.AT_COMMUTER: return 16;
    case AIAirport.AT_LARGE: return 10;
    case AIAirport.AT_METROPOLITAN: return 8;
    case AIAirport.AT_INTERNATIONAL: return 5;
    case AIAirport.AT_INTERCON: return 4;
    default: return 12;
  }
}

/* V160 : Construit une table StationID -> nombre de lignes air vivantes qui la desservent.
 * Predicat strictement identique a OpexAirLiveRoutesAtAirport.
 * Une ligne reliant la meme station aux deux bouts ne compte qu'une seule fois. */
function OpexAirBuildRoutesIndex(lines)
{
  local index = {};
  if (lines == null) return index;
  foreach (other in lines) {
    if (!("mode" in other) || other.mode != "air") continue;
    local live = false;
    if (("vehicles" in other) && other.vehicles != null) {
      foreach (v in other.vehicles) {
        if (AIVehicle.IsValidVehicle(v)) { live = true; break; }
      }
    } else if (("vehicle" in other) && AIVehicle.IsValidVehicle(other.vehicle)) {
      live = true;
    }
    if (!live) continue;
    local otherA = ("stationA" in other) ? OpexAirLineStationId(other, 0) : -1;
    local otherB = ("stationB" in other) ? OpexAirLineStationId(other, 1) : -1;
    local validA = AIStation.IsValidStation(otherA);
    local validB = AIStation.IsValidStation(otherB);
    if (validA) {
      if (otherA in index) index[otherA]++;
      else index.rawset(otherA, 1);
    }
    if (validB && (!validA || otherB != otherA)) {
      if (otherB in index) index[otherB]++;
      else index.rawset(otherB, 1);
    }
  }
  return index;
}

/* C16 : Plafond physique de flotte aerienne derive de la CADENCE et non de la demande (docs/taches.md C16).
 * Calcule le nombre maximal d'avions qui peuvent tourner sur la ligne sans creer d'embouteillage
 * dans le ciel (holding pattern), compte tenu de la rotation aller-retour et du partage de piste. */
function OpexAirCadenceCap(line, catalog, lines, routesIndex = null)
{
  local hasPlane = ("plane" in catalog) && catalog.plane != null;
  local speed = hasPlane ? catalog.plane.speed : 1;
  if (("vehicles" in line) && line.vehicles != null) {
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v));
      break;
    }
  } else if (("vehicle" in line) && AIVehicle.IsValidVehicle(line.vehicle)) {
    speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(line.vehicle));
  }
  local distance = OpexFlightDistance(line.stationA, line.stationB);

  local routesA = (routesIndex != null) ? OpexAirRoutesIndexAt(line.stationA, routesIndex)
      : OpexAirLiveRoutesAtAirport(line.stationA, lines);
  local routesB = (routesIndex != null) ? OpexAirRoutesIndexAt(line.stationB, routesIndex)
      : OpexAirLiveRoutesAtAirport(line.stationB, lines);
  if (routesA < 1) routesA = 1;
  if (routesB < 1) routesB = 1;

  local typeA = (line.stationA != null && AIAirport.IsAirportTile(line.stationA))
      ? AIAirport.GetAirportType(line.stationA) : AIAirport.AT_SMALL;
  local typeB = (line.stationB != null && AIAirport.IsAirportTile(line.stationB))
      ? AIAirport.GetAirportType(line.stationB) : AIAirport.AT_SMALL;
  /* Seul ce plafond par ligne garde la vitesse historique /4 et le forfait
   * de trois jours. La capacite n'intervient pas dans la duree de rotation. */
  local roundTripDays = OpexAirTripModel(speed / 4.0, 0, distance, -1, -1).roundTripDays;
  local spanA = OpexAirportStationDateSpan(typeA) * routesA;
  local spanB = OpexAirportStationDateSpan(typeB) * routesB;
  local effectiveSpan = (spanA > spanB) ? spanA : spanB;
  if (effectiveSpan < 1) effectiveSpan = 1;

  local cap = (roundTripDays / effectiveSpan.tofloat()).tointeger() + 1;
  if (cap < 1) cap = 1;
  if (cap > AIR_MAX_PLANES_PER_ROUTE) cap = AIR_MAX_PLANES_PER_ROUTE;
  return cap;
}

/* V160 : Variante indexee de OpexAirCadenceCap. routesIndex est une table StationID -> count
 * construite par OpexAirBuildRoutesIndex ; null retombe sur le comptage direct. */
function OpexAirCadenceCapIndexed(line, catalog, lines, routesIndex)
{
  return OpexAirCadenceCap(line, catalog, lines, routesIndex);
}

function OpexAirRoutesIndexAt(airportTile, routesIndex)
{
  if (airportTile == null || !AIMap.IsValidTile(airportTile)) return 0;
  local station = AIStation.GetStationID(airportTile);
  if (!AIStation.IsValidStation(station) || !(station in routesIndex)) return 0;
  return routesIndex[station];
}

/* AIR-CADENCE-SUM (07/12/2026). Une piste absorbe un atterrissage par
 * OpexAirportStationDateSpan(type) jours. Chaque avion d'une ligne s'y presente une fois par
 * aller-retour : la ligne y occupe avions / roundTripDays atterrissages par jour, aller-retour
 * tire de OpexAirTripModel. Tant qu'un emprunt court, la somme sur toutes les lignes Opex
 * de l'aeroport est bornee a 1 / span, sans le +1 de OpexAirCadenceCap.
 * Timing physique : AIEngine.GetMaxSpeed AIR est deja divise par
 * vehicle.plane_speed (ScriptEngine::GetMaxSpeed, cf. air_economics_c121.nut et C99) ; le /4
 * historique du modele quadruplait le temps de vol, et la borne ne mordait jamais (smoke du
 * 07/12 : somme maximale 0,028 pour 1/20, aller-retour de 296 j contre 100 j chez C121). */
function OpexAirCadenceSumRoundTrip(engine, tileA, tileB)
{
  local apType = -1;
  if (tileA != null && AIMap.IsValidTile(tileA) && AIAirport.IsAirportTile(tileA))
    apType = AIAirport.GetAirportType(tileA);
  else if (tileB != null && AIMap.IsValidTile(tileB) && AIAirport.IsAirportTile(tileB))
    apType = AIAirport.GetAirportType(tileB);
  /* La capacite n'entre pas dans roundTripDays. */
  return OpexAirTripModel(AIEngine.GetMaxSpeed(engine), 0, OpexFlightDistance(tileA, tileB),
      engine, apType).roundTripDays;
}

/* Moteur du premier avion vivant de la ligne (passagers, puis postaux), -1 sans avion. */
function OpexAirCadenceSumLineEngine(line)
{
  if (("vehicles" in line) && line.vehicles != null) {
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED)
        return AIVehicle.GetEngineType(v);
    }
  } else if (("vehicle" in line) && AIVehicle.IsValidVehicle(line.vehicle)) {
    return AIVehicle.GetEngineType(line.vehicle);
  }
  if (("mailPlanes" in line) && line.mailPlanes != null) {
    foreach (v in line.mailPlanes) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED)
        return AIVehicle.GetEngineType(v);
    }
  }
  return -1;
}

/* Une passe sur les lignes, au plus une fois par jour et par nombre de lignes ; un achat du
 * meme jour est ajoute par OpexAirCadenceSumNote. */
function OpexAirCadenceSumIndex(lines)
{
  local key = AIDate.GetCurrentDate() + "|" + lines.len();
  if (AIR_CADENCE_SUM_INDEX != null && AIR_CADENCE_SUM_KEY == key) return AIR_CADENCE_SUM_INDEX;
  local index = {};
  foreach (line in lines) {
    if (!("mode" in line) || line.mode != "air" || !("stationA" in line) || !("stationB" in line)) continue;
    local planes = 0;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (v in line.vehicles) {
        if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) planes++;
      }
    } else if (("vehicle" in line) && AIVehicle.IsValidVehicle(line.vehicle)) {
      planes = 1;
    }
    planes += OpexAirMailCount(line);
    if (planes <= 0) continue;
    local engine = OpexAirCadenceSumLineEngine(line);
    if (!AIEngine.IsValidEngine(engine)) continue;
    local rate = planes / OpexAirCadenceSumRoundTrip(engine, line.stationA, line.stationB);
    local stA = OpexAirLineStationId(line, 0);
    local stB = OpexAirLineStationId(line, 1);
    if (AIStation.IsValidStation(stA)) {
      if (stA in index) index[stA] += rate;
      else index.rawset(stA, rate);
    }
    if (AIStation.IsValidStation(stB) && stB != stA) {
      if (stB in index) index[stB] += rate;
      else index.rawset(stB, rate);
    }
  }
  AIR_CADENCE_SUM_INDEX = index;
  AIR_CADENCE_SUM_KEY = key;
  return index;
}

/* Vrai si un avion du moteur engine entre tileA et tileB tient dans le creneau des deux
 * aeroports. Un aeroport sans ligne vivante (absent de l'index) laisse toujours passer. */
function OpexAirCadenceSumAllows(who, tileA, tileB, engine, lines)
{
  /* Tant qu'on emprunte, un avion sur une piste saturee prend le capital
   * d'une ligne neuve ; sans emprunt, le capital n'est plus la contrainte. */
  if (AICompany.GetLoanAmount() <= 0) return true;
  if (lines == null || !AIEngine.IsValidEngine(engine)) return true;
  local index = OpexAirCadenceSumIndex(lines);
  local add = 1.0 / OpexAirCadenceSumRoundTrip(engine, tileA, tileB);
  local stA = -1;
  for (local e = 0; e < 2; e++) {
    local tile = (e == 0) ? tileA : tileB;
    if (tile == null || !AIMap.IsValidTile(tile) || !AIAirport.IsAirportTile(tile)) continue;
    local st = AIStation.GetStationID(tile);
    if (e == 0) stA = st;
    else if (st == stA) continue;
    if (!AIStation.IsValidStation(st) || !(st in index)) continue;
    local apType = AIAirport.GetAirportType(tile);
    local bound = 1.0 / OpexAirportStationDateSpan(apType);
    local sum = index[st];
    if (sum + add <= bound) continue;
    local logKey = st + "|" + who;
    /* Un refus par aeroport, demandeur et mois : l'index est refait chaque jour, le journal non. */
    local date = AIDate.GetCurrentDate();
    local logMonth = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
    if (!(logKey in AIR_CADENCE_SUM_LOGGED) || AIR_CADENCE_SUM_LOGGED[logKey] != logMonth) {
      AIR_CADENCE_SUM_LOGGED.rawset(logKey, logMonth);
      OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
          + AIDate.GetDayOfMonth(date) + " AIR_CADENCE_SUM action=refuse station=" + st
          + " type=" + apType + " line=" + who + " sum=" + sum + " add=" + add + " bound=" + bound);
    }
    return false;
  }
  return true;
}

/* Premier avion d'une ligne nouvelle sur un aeroport deja desservi (plan de batch). */
function OpexAirCadenceSumPlanAllows(plan, lines)
{
  return OpexAirCadenceSumAllows("new:" + plan.siteA.town.tile + "-" + plan.siteB.town.tile,
      plan.siteA.anchor, plan.siteB.anchor, plan.plane.id, lines);
}

/* Achat realise le meme jour que l'index : sa cadence s'ajoute aux deux aeroports. */
function OpexAirCadenceSumNote(line, engine, lines)
{
  if (lines == null || !AIEngine.IsValidEngine(engine) || AIR_CADENCE_SUM_INDEX == null) return;
  if (AIR_CADENCE_SUM_KEY != AIDate.GetCurrentDate() + "|" + lines.len()) return;
  local add = 1.0 / OpexAirCadenceSumRoundTrip(engine, line.stationA, line.stationB);
  local stA = OpexAirLineStationId(line, 0);
  local stB = OpexAirLineStationId(line, 1);
  if (AIStation.IsValidStation(stA)) {
    if (stA in AIR_CADENCE_SUM_INDEX) AIR_CADENCE_SUM_INDEX[stA] += add;
    else AIR_CADENCE_SUM_INDEX.rawset(stA, add);
  }
  if (AIStation.IsValidStation(stB) && stB != stA) {
    if (stB in AIR_CADENCE_SUM_INDEX) AIR_CADENCE_SUM_INDEX[stB] += add;
    else AIR_CADENCE_SUM_INDEX.rawset(stB, add);
  }
}

function OpexAirAirportAcceptsPlane(airportType, planeType)
{
  if (planeType == AIAirport.PT_SMALL_PLANE) return true;
  return airportType != AIAirport.AT_SMALL && airportType != AIAirport.AT_COMMUTER;
}

/* V86 Variante B : plafond de routes autorisees par type d'aeroport.
 * AIR_HUB_MAX_ROUTES vaut N = 3 (ancien reglage air_hub_max_routes, retire en V236), le plafond devient min(plafond actuel, N). */
/* magic_fix bit 32 : le moteur ne borne pas le nombre de lignes d'un aeroport ; il borne les
 * avions a quai. AirportFindFreeTerminal (aircraft_cmd.cpp:2007-2051) ne laisse entrer un
 * avion que si un terminal de la machine a etats est libre (airport_movement.h:422-652,
 * repris par OpexAirportTerminals), et un avion en plein chargement (air_pickup_early,
 * AIR-GUARD-FULL) garde le sien. Une ligne par terminal : chaque ligne peut tenir un avion a
 * quai sans en priver une autre. Le debit de piste reste borne par OpexAirCadenceSumAllows. */
function OpexAirAirportMaxRoutes(airportType)
{
  if ((MAGIC_FIX & 32) != 0) return OpexAirportTerminals(airportType);
  local defaultCap = (airportType == AIAirport.AT_SMALL || airportType == AIAirport.AT_COMMUTER) ? 4 : 12;
  if (AIR_HUB_MAX_ROUTES > 0) {
    return AIR_HUB_MAX_ROUTES < defaultCap ? AIR_HUB_MAX_ROUTES : defaultCap;
  }
  return defaultCap;
}

/* PETIT-AEROPORT-1960 : IsValidAirportType dit si le type est encore CONSTRUCTIBLE, pas s'il
 * est connu. Le petit aeroport ne l'est plus apres 1959 (OpenTTD 15.3, airport_defaults.h) alors
 * que les aeroports deja poses restent en service. Avec le bit 4 d'air_review_fix, un type retire
 * garde ses dimensions et ses appareils ; le constructible reste juge par IsValidAirportType. */
function OpexAirTypeKnown(type)
{
  return AIAirport.IsValidAirportType(type)
      || ((AIR_REVIEW_FIX & 4) != 0 && AIAirport.IsAirportInformationAvailable(type));
}

/* Type retire dont la compagnie possede encore un aeroport : le catalogue garde sa liste
 * d'appareils, sans combo de construction. */
function OpexAirRetiredTypeOwned(type)
{
  if ((AIR_REVIEW_FIX & 4) == 0 || !AIAirport.IsAirportInformationAvailable(type)) return false;
  foreach (station, _ in AIStationList(AIStation.STATION_AIRPORT)) {
    local tiles = AITileList_StationType(station, AIStation.STATION_AIRPORT);
    if (!tiles.IsEmpty() && AIAirport.GetAirportType(tiles.Begin()) == type) return true;
  }
  return false;
}
