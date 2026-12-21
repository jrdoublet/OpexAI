// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Genere par python3 sweeps/road_pax_note_generate.py depuis economy.nut.
function OpexRoadPaxNoteEconomics(catalog, cargo, distance, monthlyUnits, engine, kind,
                               routeDistance = null, fleetCapOverride = 0)
{
  if (engine == null) return null;
  local effectiveSpeed = (engine.speed * ROAD_SPEED_EFFICIENCY_PCT) / 100;
  if (effectiveSpeed < 1) return null;

  local travelDist = (routeDistance != null && routeDistance > distance) ? routeDistance : distance;
  local transitDays = (travelDist * 1000) / (36 * effectiveSpeed);
  if (transitDays < 1) transitDays = 1;
  /* D4 (docs/taches.md S0 quadragesies / S0 trenonagies) : Dwell time de chargement/dechargement
   * a la station pour les bus passagers (~6 jours par arret). */
  local dwellDays = (kind == "pax") ? ROAD_PAX_STOP_DWELL_DAYS : 0;
  local oneWayDays = transitDays + dwellDays;
  local roundTripDays = 2 * oneWayDays;

  /* Pour dimensionner la flotte, estimer l'offre avec la frequence au plafond de vehicules. */
  local paxRatingCap = OpexRoadPhysicalVehicleCap(1, 1);
  if (fleetCapOverride > 0 && fleetCapOverride > paxRatingCap) paxRatingCap = fleetCapOverride;
  local volumeRating = OpexStationRatingForHeadway(roundTripDays.tofloat() / paxRatingCap);
  local offered = (monthlyUnits * volumeRating) / 100;
  if (offered <= 0) return null;

  /* D4 (docs/taches.md S0 quadragesies / S0 trenonagies) :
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
  /* ROAD100-4 : mesure ciblee d'un plafond plus eleve. Le risque d'attente
   * devant les quais reste reel, et sera juge sur le revenu effectivement
   * livre (jamais sur le seul score de cet estimateur). */
  if (fleetCapOverride == 8 && kind == "pax") roadVehicleCap = 8;
  /* ROAD100-31 : sur deux vrais quais joints, garder le contrat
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
  /* ROAD1Y-next3 : la voirie deja posee n'est pas payee, mais le bareme
   * facture tout le corridor. N>0 retire N tuiles du capital des seules
   * paires PAX 96-127. Le profit annuel ne bouge pas. A 0, test faux. */
  if (ROAD_ONLY && kind == "pax" && distance >= 96 && distance <= 127) {
    local credited = infraDist - 56;
    if (credited < 0) credited = 0;
    infraDist = credited;
  }
  /* Revue 08 P2-3 (revue_p2_fix bit 2) : BT_ROAD est le prix d'UNE piece (demi-tuile) ; une tuile
   * neuve en porte deux, comme le comptent les feeders (airport_feeder_siting.nut, city_feeder.nut). */
  local roadPieces = (REVUE_P2_FIX & 2) != 0 ? 2 : 1;
  local infraCost = infraDist * roadPieces * catalog.costRoadPerTile + 2 * stopCost + catalog.costRoadDepot;

  /* Repli historique de 12 ans, distinct du repli rail ; ce n'est pas une valeur
   * lue dans l'API du moteur (revue 07/12, rapport 08, inventaire des nombres). */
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
