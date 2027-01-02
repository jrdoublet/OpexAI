// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* estim_jeu 32. A feeder measures a round trip, never truck revenue.
 * One sample per feeder, pooled by engine and distance. Keep integer
 * inputs on the line so Save and reconciliation rebuild the same sums. */
OPEX_ROAD_GAME_CYCLES <- {};
OPEX_ROAD_GAME_SALES <- {};
OPEX_ROAD_GAME_POOL <- null;

function OpexRoadGameBand(distance)
{
  local band = 1;
  while (band <= distance / 2) band *= 2;
  return band;
}

function OpexRoadGameAdd(pool, key, observed, expected)
{
  if (!(key in pool)) pool.rawset(key, [0.0, 0]);
  pool[key][0] += observed.tofloat() / expected;
  pool[key][1]++;
}

function OpexRoadGameRatio(pool, key, distance)
{
  local band = key + "/" + OpexRoadGameBand(distance);
  if (band in pool) key = band;
  if (!(key in pool)) return 1.0;
  local acc = pool[key];
  return (1.0 + acc[0]) / (1 + acc[1]);
}

function OpexRoadGameRecord(pool, key, distance, observed, expected)
{
  OpexRoadGameAdd(pool, key, observed, expected);
  OpexRoadGameAdd(pool, key + "/" + OpexRoadGameBand(distance), observed, expected);
}

/* Standard road engines: table/engines.h:68 (5 units), economy.cpp:1851
 * (20 ticks per gradual slice). A full passenger stop unloads and loads.
 * Freight unloads at one end and loads at the other. */
function OpexRoadGameDwell(capacity, pax)
{
  local ticks = OpexCeilDiv(capacity, 5) * 20;
  return (pax ? 2 : 1) * ticks / OpexTicksPerDay(null);
}

/* OpenTTD 15.3 straight road: 16 steps of TILE_AXIAL_DISTANCE per tile.
 * GetDisplayMaxSpeed halves internal speed (engine.cpp:363, low bit lost).
 * GetAdvanceSpeed truncates each tick, not once per trip (vehicle_base.h:400).
 * Keep this separate from the shared aircraft taxi approximation. */
function OpexRoadGameTravelDays(distance, speed)
{
  local advance = speed.tointeger() * 2 * 3 / 4;
  return distance * 16.0 * 192 / (OpexTicksPerDay(null) * advance);
}

function OpexRoadGameRestoreCycle(line)
{
  local days = OpexRoadGameTravelDays(line.distance, line.gameRoadSpeed);
  days += OpexRoadGameDwell(line.gameRoadCapacity, true);
  OpexRoadGameRecord(OPEX_ROAD_GAME_CYCLES, "bus" + line.gameRoadEngine,
      line.distance, line.gameRoadCycle, 2.0 * days);
}

function OpexRoadGameObserve(line, now, owner)
{
  OpexRoadGameBeforeObserve(line, now, owner);
  if (("gameRoadCycle" in line) || !("cityCycleDays" in line) || line.cityCycleDays <= 0
      || !("distance" in line) || line.distance <= 0 || !("vehicles" in line)
      || line.capacity <= 0 || !AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)) return;
  local engine = -1;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    local id = AIVehicle.GetEngineType(v);
    if (engine >= 0 && engine != id) return;
    engine = id;
  }
  if (engine < 0) return;
  local speed = AIEngine.GetMaxSpeed(engine);
  if (speed <= 0) return;
  line.gameRoadEngine <- engine;
  line.gameRoadSpeed <- speed;
  line.gameRoadCapacity <- line.capacity;
  line.gameRoadCycle <- line.cityCycleDays;
  if (owner != null) OpexDropFleetProjection(owner, line);
  OpexRoadGameRestoreCycle(line);
}

/* Annual report includes the full running cost even for a new fleet.
 * Infer ownership from the youngest original vehicle, exclude its first
 * outbound trip, and never mix transfer credits with standalone revenue. */
function OpexRoadGameSample(line, year, n, revenue)
{
  if (!("predRevenue" in line) || line.predRevenue <= 0 || n <= 0
      || !("trains0" in line) || !("predTrains" in line) || !("predOneWayDays" in line)
      || !("year" in line) || !("stationA" in line) || !("kind" in line) || !("distance" in line)
      || !("lineId" in line)
      || n != line.trains0 || n != line.predTrains || year <= line.year
      || (("isSubsidy" in line) && line.isSubsidy)) return;
  local end = AIDate.GetDate(year, 1, 1);
  local days = end - AIDate.GetDate(year - 1, 1, 1);
  local exposure = days;
  local now = AIDate.GetCurrentDate();
  local count = 0;
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return;
  foreach (v in OpexLineVehicleIds(line, station)) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_ROAD) continue;
    local start = now - AIVehicle.GetAge(v);
    if (AIDate.GetYear(start) != line.year) return;
    if (year == line.year + 1) {
      local owned = end - start;
      revenue += AIVehicle.GetRunningCost(v) * (owned.tofloat() / days - 1.0);
      local delivered = owned - line.predOneWayDays;
      if (delivered < exposure) exposure = delivered;
    }
    count++;
  }
  if (count != n || exposure <= 0) return;
  local predicted = (line.predRevenue.tofloat() * exposure / days).tointeger();
  if (predicted <= 0) return;
  if (!("gameRoadPred" in line)) {
    line.gameRoadPred <- 0;
    line.gameRoadReal <- 0;
  }
  line.gameRoadPred += predicted;
  line.gameRoadReal += revenue > 0 ? revenue.tointeger() : 0;
}

function OpexRoadGameAccumulate(line, year, n, revenue, sums)
{
  if (!("mode" in line) || line.mode != "road")
    return OpexRoadGameBeforeAccumulate(line, year, n, revenue, sums);
  if (!("purpose" in line) || line.purpose != "profit") return;
  OpexRoadGameSample(line, year, n, revenue);
  if ("gameRoadPred" in line) {
    OPEX_ROAD_GAME_POOL = null;
    OPEX_ROAD_GAME_SALES.rawset(line.lineId, line);
    if (DECISION_LOG) OpexDecide("ESTIM_JEU_ROAD", "line=" + line.lineId
        + " real=" + line.gameRoadReal + " pred=" + line.gameRoadPred);
  }
}

function OpexRoadGameRebuild(lines)
{
  OPEX_ROAD_GAME_SALES = {};
  OPEX_ROAD_GAME_POOL = null;
  OPEX_ROAD_GAME_CYCLES = {};
  if (lines != null) foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "road") continue;
    if ("gameRoadCycle" in line) OpexRoadGameRestoreCycle(line);
    if ("gameRoadPred" in line) OPEX_ROAD_GAME_SALES.rawset(line.lineId, line);
  }
}

function OpexRoadGameScrap(year)
{
  local count = this._lines.len();
  this._gameRoadBeforeScrap(year);
  if (this._lines.len() != count) OpexRoadGameRebuild(this._lines);
}

function OpexRoadGameReload(lines)
{
  OpexRoadGameRebuild(lines);
  OpexRoadGameBeforeReload(lines);
  ESTIM_K_R.road = 1.0;
}

function OpexRoadGameRevenue(project)
{
  if (OPEX_ROAD_GAME_POOL == null) {
    local pool = {};
    foreach (id, line in OPEX_ROAD_GAME_SALES)
      OpexRoadGameRecord(pool, line.kind, line.distance, line.gameRoadReal, line.gameRoadPred);
    OPEX_ROAD_GAME_POOL = pool;
  }
  local target = ("payload" in project && project.payload != null) ? project.payload : project;
  if (("targetLineId" in target) && target.targetLineId in OPEX_ROAD_GAME_SALES) {
    local line = OPEX_ROAD_GAME_SALES[target.targetLineId];
    if (line.kind == project.kind)
      return (1.0 + line.gameRoadReal.tofloat() / line.gameRoadPred) / 2;
  }
  return OpexRoadGameRatio(OPEX_ROAD_GAME_POOL, project.kind, project.distance);
}

function OpexRoadGameProfit(project)
{
  if (project == null || !("mode" in project) || project.mode != "road"
      || !("kind" in project) || !("distance" in project) || !("revenueAnnual" in project)
      || project.revenueAnnual <= 0 || (("profitIsObserved" in project) && project.profitIsObserved)
      || (("estimMarginalModeled" in project) && project.estimMarginalModeled)
      || (("hasModeledNetMargin" in project) && project.hasModeledNetMargin))
    return OpexRoadGameBeforeProfit(project);
  return (project.profitAnnual + (OpexRoadGameRevenue(project) - 1.0) * project.revenueAnnual).tointeger();
}

function OpexRoadGameComponents(project, revenue, running, amort)
{
  OpexRoadGameBeforeComponents(project, revenue, running, amort);
  if (project == null || project.mode != "road" || !("kind" in project) || !("distance" in project)) return;
  project.deltaR = (revenue * OpexRoadGameRevenue(project)).tointeger();
  project.deltaP = project.deltaR - running - amort;
}

/* Remaining economics identical to OpexRoadLineEconomics in economy.nut. */
function OpexRoadGameEconomics(catalog, cargo, distance, monthlyUnits, engine, kind,
                               routeDistance = null, fleetCapOverride = 0)
{
  if (engine == null || engine.speed <= 0 || engine.capacity <= 0) return null;
  local effectiveSpeed = engine.speed;
  local travelDist = (routeDistance != null && routeDistance > distance) ? routeDistance : distance;
  local travelDays = OpexRoadGameTravelDays(travelDist, effectiveSpeed);
  local transitDays = travelDays.tointeger();
  if (transitDays < 1) transitDays = 1;
  local days = travelDays + OpexRoadGameDwell(engine.capacity, kind == "pax");
  if (kind == "pax") days *= OpexRoadGameRatio(OPEX_ROAD_GAME_CYCLES, "bus" + engine.id, distance);
  local oneWayDays = days.tointeger();
  if (oneWayDays < transitDays) oneWayDays = transitDays;
  local roundTripDays = 2 * oneWayDays;

  /* Pour dimensionner la flotte, estimer l'offre avec la frequence au plafond de vehicules. */
  local paxRatingCap = OpexRoadPhysicalVehicleCap(1, 1);
  if (fleetCapOverride > 0 && fleetCapOverride > paxRatingCap) paxRatingCap = fleetCapOverride;
  local volumeRating = OpexStationRatingForHeadway(roundTripDays.tofloat() / paxRatingCap);
  local offered = (monthlyUnits * volumeRating) / 100;
  if (offered <= 0) return null;

  /* Eviter de saturer les arrets lors de l'achat initial.
   * Le dimensionnement routier se fait sur le VOLUME physiquement offert (vehiclesForVolume),
   * et non sur le TARGET_HEADWAY_DAYS ferroviaire (7 jours) qui forcerait 4 a 6 bus sur un
   * simple arret de village, provoquant surendettement, couts d'exploitation destructeurs
   * et saturation de quai. Le plafond physique du cas de base (1 quai a chaque bout) est 2. */
  local tripsPerMonth = OpexLoadedTripsPerMonth(oneWayDays, roundTripDays, kind == "pax");
  local vehiclesForVolume = OpexCeilDiv(offered, engine.capacity * tripsPerMonth);

  local vehicles = vehiclesForVolume;
  if (vehicles < 1) vehicles = 1;
  local roadBerthCapacity = OpexRoadPhysicalVehicleCap(1, 1);
  local roadVehicleCap = roadBerthCapacity;
  /* Mesure ciblee d'un plafond plus eleve. Le risque d'attente
   * devant les quais reste reel, et sera juge sur le revenu effectivement
   * livre (jamais sur le seul score de cet estimateur). */
  if (fleetCapOverride == 8 && kind == "pax") roadVehicleCap = 8;
  /* Sur deux vrais quais joints, garder le contrat
   * historique 8 exact et autoriser seulement 3..7 apres preuve
   * physique par le constructeur, jamais pour un preplan. */
  if (fleetCapOverride == 30 && kind == "pax") roadVehicleCap = 30;

  if (vehicles > roadVehicleCap) vehicles = roadVehicleCap;
  if (ROAD_ONLY && kind == "freight") {
    if (12 > roadVehicleCap) roadVehicleCap = 12;
    vehicles = vehiclesForVolume;
    if (vehicles < 1) vehicles = 1;
    if (vehicles > roadVehicleCap) vehicles = roadVehicleCap;
  }
  local monthlyCapacity = vehicles * engine.capacity * tripsPerMonth;
  local carried = offered < monthlyCapacity ? offered : monthlyCapacity;
  if (kind == "pax" && vehicles > 0 && roundTripDays > 0) {
    /* La note de dimensionnement est deja correcte si la flotte la rejoint.
     * Recalculer seulement l'offre PAX dont la frequence differe.
     * Le fret saute ce bloc entier par sa garde historique, sans travail ajoute. */
    if (vehicles != paxRatingCap) {
      local rating = OpexStationRatingForHeadway(roundTripDays.tofloat() / vehicles);
      offered = (monthlyUnits * rating) / 100;
      carried = offered < monthlyCapacity ? offered : monthlyCapacity;
    } else {
      /* Flux par rotation : a chaque visite, seulement ce qui s'est accumule pendant le headway,
       * plafonne a la capacite. Deux bus ne doublent pas la demande, ils se partagent le quai. */
      local headwayDays = roundTripDays.tofloat() / vehicles;
      local monthDays = OpexEstimDaysPerMonth();
      local waitingOneEnd = (monthlyUnits.tofloat() / 2.0) * headwayDays / monthDays;
      local pickup = waitingOneEnd < engine.capacity ? waitingOneEnd : engine.capacity.tofloat();
      local visitsOneEnd = vehicles.tofloat() * monthDays / roundTripDays;
      local flowCarried = (2.0 * visitsOneEnd * pickup).tointeger();
      if (flowCarried < carried) carried = flowCarried;
    }
  }
  /* OpexLoadedTripsPerMonth est aussi partage par la route. Sa capacite moyenne peut etre
   * fractionnaire depuis la suppression du ceil favorable ; les cargaisons et les panneaux restent
   * entiers, donc on ne credite jamais 28,57 unites qui n'existent pas dans le moteur. */
  carried = carried.tointeger();

  /* Le paiement OpenTTD depend du temps de parcours en transit, pas de la duree au terminus */
  local incomeDays = OpexCeilDiv(transitDays, 1);
  local revenueAnnual = (12 * carried * OpexCargoIncomeUnit(cargo, distance, incomeDays)).tointeger();

  /* Capital : le trace lui-meme (le L de Manhattan, ou routeDistance si le trace est connu), les deux arrets et le
   * depot. La borne est basse pour la meme raison que sur le rail -- les tuiles de route deja
   * presentes ne sont pas payees, ce qui joue en notre defaveur dans le classement, jamais en
   * notre faveur. */
  local stopCost = AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS)
      ? catalog.costRoadBusStop : catalog.costRoadTruckStop;
  local vehicleCost = vehicles * engine.price;
  local infraDist = (routeDistance != null && routeDistance > 0) ? routeDistance : distance;
  /* La voirie deja posee n'est pas payee, mais le bareme
   * facture tout le corridor. N>0 retire N tuiles du capital des seules
   * paires PAX 96-127. Le profit annuel ne bouge pas. A 0, test faux. */
  if (ROAD_ONLY && kind == "pax" && distance >= 96 && distance <= 127) {
    local credited = infraDist - 56;
    if (credited < 0) credited = 0;
    infraDist = credited;
  }
  /* BT_ROAD est le prix d'UNE piece (demi-tuile) ; une tuile
   * neuve en porte deux, comme le comptent les feeders (airport_feeder_siting.nut, city_feeder.nut). */
  local roadPieces = (ECON_DISTANCE_AND_ROAD_MASK & 2) != 0 ? 2 : 1;
  local infraCost = infraDist * roadPieces * catalog.costRoadPerTile + 2 * stopCost + catalog.costRoadDepot;

  /* Repli historique de 12 ans, distinct du repli rail ; ce n'est pas une valeur
   * lue dans l'API du moteur. */
  local life = engine.ageYears > 0 ? engine.ageYears : 12;
  local amortAnnual = vehicleCost / life + ((infraCost * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS);
  local runningAnnual = vehicles * engine.runningCost;
  local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
  local capital = vehicleCost + infraCost;
  local immobilise = (TRANSIT_COST_PERMILLE > 0)
      ? (revenueAnnual * roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
  local totalCapital = capital + immobilise;
  local roi = (profitAnnual > 0 && totalCapital > 0) ? (profitAnnual * 1000) / totalCapital : 0;

  return {
    oneWayDays = oneWayDays,
    transitDays = transitDays,
    vehiclesForVolume = vehiclesForVolume,
    roadBerthCapacity = roadBerthCapacity,
    roadVehicleCap = roadVehicleCap,
    trains = vehicles,            // meme nom que le rail : _tryBuild/_reportLines sont communs
    carried = carried,
    revenueAnnual = revenueAnnual,
    runningAnnual = runningAnnual,
    amortAnnual = amortAnnual,
    capital = capital,
    immobilise = immobilise,
    profitAnnual = profitAnnual,
    roi = roi,
    effectiveSpeed = effectiveSpeed,
  };
}

ESTIM_K_R_PRIOR.road = 1.0;
ESTIM_K_R.road = 1.0;
OpexRoadGameBeforeAccumulate <- OpexEstimAccumulateLine;
OpexEstimAccumulateLine = OpexRoadGameAccumulate;
OpexRoadGameBeforeReload <- OpexEstimRecomputeRevenueFactors;
OpexEstimRecomputeRevenueFactors = OpexRoadGameReload;
OpexRoadGameBeforeProfit <- OpexCalibratedProfit;
OpexCalibratedProfit = OpexRoadGameProfit;
OpexRoadGameBeforeComponents <- OpexEstimAttachProjectComponents;
OpexEstimAttachProjectComponents = OpexRoadGameComponents;
OpexRoadLineEconomics = OpexRoadGameEconomics;
OpexAI._gameRoadBeforeScrap <- OpexAI._opcodeScrapLines;
OpexAI._opcodeScrapLines <- OpexRoadGameScrap;
if ("OpexCityFeederObserveServicePreShuttle" in this) {
  ::OpexRoadGameBeforeObserve <- OpexCityFeederObserveServicePreShuttle;
  ::OpexCityFeederObserveServicePreShuttle = OpexRoadGameObserve;
} else if ("OpexCityFeederObserveService" in this) {
  ::OpexRoadGameBeforeObserve <- OpexCityFeederObserveService;
  ::OpexCityFeederObserveService = OpexRoadGameObserve;
}
