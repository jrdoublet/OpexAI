// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Le modele economique d'une ligne : du REVENU au PROFIT.
 *
 * Une ligne rapporte la recette des livraisons, diminuee des frais de service.
 * La production mensuelle indique ce qui pourrait voyager. La part remise
 * a la gare depend de sa note et de la desserte des gares concurrentes.
 *
 * Pour estimer le volume disponible, appliquer la note a la production.
 * La frequence des ramassages influe a son tour sur la note. Une rame
 * plus longue peut donc offrir davantage de places et transporter moins
 * de voyageurs que deux rames plus courtes desservant la meme gare.
 *
 * Le temps de trajet determine la penalite de retard. A vitesse constante,
 * 100 km/h correspondent a environ 3,6 tuiles par jour dans le jeu.
 * Le trajet reel comprend aussi les attentes et les ralentissements.
 * AICargo.GetCargoIncome applique les penalites de retard au nombre de
 * jours indique. Une seconde deduction compterait deux fois le retard.
 */

/* Note de gare supposee en regime etabli, en pourcent.
 * La valeur initiale de 50 % est une approximation. La note reelle varie
 * avec la frequence de passage, les vehicules et le fret qui attend.
 * AIStation.GetCargoRating donne la note une fois la gare en service.
 * Le calcul doit aussi pouvoir comparer des lignes encore sur le papier,
 * avant de disposer de la moindre observation. */
const STATION_RATING_PCT = 50;

/* Le facteur de terrain est exprime en pourcentage du cout ferroviaire.
 * A 100, le modele garde le devis sans majoration pour le relief.
 * Le cout des travaux deja compris dans ce devis reste donc compte une fois. */
RAIL_TERRAIN_FACTOR <- 100;

/* AICargo.GetCargoIncome rend le revenu d'UNE unite,
 * tronque a la livre ; le jeu ne tronque qu'une fois par livraison. Sur 20 tuiles, 7,62 GBP de
 * voyageur deviennent 7 (-8 %), ce qui penalise les lignes courtes. Le moteur calcule
 * dist x facteur_temps x unites, lineaire en dist x unites : demander le revenu a une distance
 * multipliee par k, puis diviser par k. k est borne par 65535 / distance, la distance que lit un
 * rappel de cargaison NewGRF (uint16) ; 65535 x 255 reste sous 2^32 (entier moteur non signe). */
function OpexCargoIncomeUnit(cargo, distance, days)
{
  if ((ECON_DISTANCE_AND_ROAD_MASK & 1) == 0 || typeof distance != "integer" || distance <= 0)
    return AICargo.GetCargoIncome(cargo, distance, days);
  local k = 65535 / distance;
  if (k <= 1) return AICargo.GetCargoIncome(cargo, distance, days);
  return AICargo.GetCargoIncome(cargo, distance * k, days).tofloat() / k;
}

/* Cout d'opportunite du capital immobilise en transit, en pour mille.
 * 0 = inerte, 1000 = cout complet inspire de lostOpportunity dans AAAHogEx. */
TRANSIT_COST_PERMILLE <- 0;

/* Cible historique de 7 jours entre ramassages. Le bareme corrige ci-dessous utilise
 * 3 cycles de 185/74 jours, soit 7.5 jours pour son premier seuil : 7 est une cible,
 * pas la conversion exacte de l'ancien texte en secondes de temps reel. */
const TARGET_HEADWAY_DAYS = 7;

/* Duree moyenne du mois de planification, commune aux modes. */
function OpexEstimDaysPerMonth()
{
  return 365.0 / 12.0;
}

function OpexEstimRivalAvailableMonthly(monthly, transportedPercent)
{
  if (monthly <= 0) return monthly;
  if (transportedPercent < 0) return monthly;
  if (transportedPercent > 100) transportedPercent = 100;
  return (monthly.tofloat() * (100 - transportedPercent) / 100.0).tointeger();
}

/* Le chantier ferroviaire realise au plus deux voies dediees. Cette limite
 * provient du constructeur, et non d'une taille de flotte arbitraire. */
function OpexEstimRailPhysicalTrainCap()
{
  return 2;
}

/* Duree d'amortissement de l'infrastructure, en annees. Convention deja utilisee par les
 * campagnes (profit_ligne), gardee pour rester comparable. */
const INFRA_LIFE_YEARS = 30;
/* D3.2 : Taux d'amortissement de l'infrastructure (100 = defaut historique, 0 = reel OpenTTD, adopte). */
INFRA_AMORT_PCT <- 0;

function OpexCeilDiv(a, b)
{
  if (b <= 0) return 0;
  local quotient = a.tofloat() / b;
  local floor = quotient.tointeger();
  return floor < quotient ? floor + 1 : floor;
}

/* Trajets charges par mois. Distinguer une rotation et un aller charge.
 *
 * La grandeur utile n'est pas "aller-retours par mois" mais "trajets CHARGES par mois", et les deux
 * ne coincident que pour le fret :
 *
 *   - une ligne PASSAGERS ville <-> ville est BIDIRECTIONNELLE. Chaque ville produit pour l'autre,
 *     donc le vehicule est charge a l'aller ET au retour : DEUX trajets payants par aller-retour ;
 *   - une ligne de FRET est a SENS UNIQUE par construction -- OpexFreightCandidates n'apparie qu'un
 *     producteur a un accepteur du MEME cargo, et l'accepteur ne produit pas ce cargo. Le retour se
 *     fait a vide : UN seul trajet payant par aller-retour. C'est la meme asymetrie qui impose
 *     OF_NONE au puits (un convoi qui attend un chargement de retour inexistant reste bloque pour
 *     toujours, mesure du 2026-08-28).
 *
 * LE DEFAUT CORRIGE : le modele comptait deja la demande des DEUX villes pour le passager
 * (monthly = production_A + production_B) mais ne lui accordait qu'un seul trajet charge par
 * aller-retour, comme au fret. Les deux cotes de l'equation etaient incoherents. Effet, et il faut
 * savoir lequel mord quand : la flotte demandee etait TOUJOURS doublee sur une ligne passagers
 * (donc cout de fonctionnement et capital surestimes, profit sous-estime, bons candidats ecartes) ;
 * le tonnage, lui, n'etait sous-estime que sur les lignes limitees par la CAPACITE et non par la
 * demande.
 *
 * Le fret est inchange au bit pres : legDays y vaut roundTripDays, exactement l'ancien calcul. */
/* V216f : sejour mecanique en gare (EST-16 : 40 ticks par tranche de 5 unites par wagon, wagons
 * en parallele, 74 ticks par jour). Chaque trajet charge finit par un dechargement et repart apres
 * un chargement : deux operations par trajet voyageurs (a chaque extremite) comme par aller-retour
 * fret (dechargement au puits, chargement mecanique a la source ; l'attente de cargaison du plein
 * chargement reste comptee a part dans loadDays). Ce calcul est actif sans reglage V216f.
 * Les 5 unites par tranche sont l'hypothese vanilla load_amount, non une mesure NewGRF. */
function OpexRailStationDwellDays(wagon)
{
  // OpenTTD 15.3 : timer_game_tick.h (DAY_TICKS), EST-16, chargement vanilla.
  const RAIL_DWELL_DAY_TICKS = 74.0;
  const RAIL_DWELL_BATCH_TICKS = 40.0;
  const RAIL_DWELL_BATCH_UNITS = 5;
  const RAIL_DWELL_ROUND_UP = 4; // taille du lot moins un, avant division entiere
  if (wagon == null || wagon.capacity <= 0) return 0.0;
  return 2.0 * RAIL_DWELL_BATCH_TICKS
      * ((wagon.capacity + RAIL_DWELL_ROUND_UP) / RAIL_DWELL_BATCH_UNITS) / RAIL_DWELL_DAY_TICKS;
}

function OpexLoadedTripsPerMonth(oneWayDays, roundTripDays, bidirectional)
{
  local legDays = bidirectional ? oneWayDays : roundTripDays;
  if (legDays <= 0) return 0;
  /* 30 / duree, sans plafond : ceil(30 / legDays) etait favorable de 1,20x a 1,63x sur les
   * 155 lignes mesurees (mediane 1,27x). Une fraction est une capacite MENSUELLE moyenne, pas un
   * demi-convoi a construire ; les arrondis ne reviennent qu'au nombre entier de convois. */
  return OpexEstimDaysPerMonth() / legDays;
}

/* La note initiale de 50 % represente 127,5 points sur les 255 du jeu.
 * Le modele en attribue 95 au delai entre ramassages. Il conserve donc
 * 32,5 points pour les autres facteurs quand la frequence change.
 * Ce calcul separe l'effet estime de la cadence des autres contributions,
 * telles que l'age et la vitesse des vehicules. Les seuils de la fonction
 * ci-dessous proviennent du compteur de ramassage du jeu.
 *
 * Elle rend visible le conflit que l'ancien `max(headway, volume)` cachait : ajouter une locomotive
 * raccourcit le headway et augmente le cargo capte, mais coute son capital et son entretien. */
/* Dans OpenTTD 15.3, time_since_pickup avance par cycles de notation.
 * Le jeu compare le compteur aux seuils de 3, 6, 12 et 21 cycles.
 * Un cycle vaut STATION_RATING_TICKS / DAY_TICKS = 185 / 74 jours,
 * soit 2,5 jours. Les seuils correspondent donc a 7,5, 15, 30 et 52,5 jours.
 * Un intervalle de sept jours rapporte encore 130 points. A partir de
 * 7,5 jours, il n'en rapporte plus que 95. Les comparaisons strictes
 * ci-dessous font passer chaque valeur limite au palier suivant. */
function OpexPickupRatingPoints(headwayDays)
{
  {
    if (headwayDays < 7.5) return 130;
    if (headwayDays < 15.0) return 95;
    if (headwayDays < 30.0) return 50;
    if (headwayDays < 52.5) return 25;
    return 0;
  }

}

function OpexStationRatingForHeadway(headwayDays)
{
  /* [!] L'ANCRE RESTE A 95, MEME SOUS economy_fix -- et c'est un choix, pas un oubli.
   *
   * La re-derivation " logique " serait OpexPickupRatingPoints(TARGET_HEADWAY_DAYS), pour que le
   * modele reproduise STATION_RATING_PCT au headway de calibration quels que soient les seuils.
   * Elle a ete implantee, essayee, et RETIREE le 2026-09-02 :
   *
   * L'intervalle de sept jours est un objectif de conception.
   * La decomposition initiale utilise cet intervalle cible des lignes de
   *    calibration, jamais leur roundTripDays / trains reellement mesure. Si leur headway reel
   *    depassait 7,5 jours, elles n'etaient pas dans la tranche 130 et l'ancre 95 est la bonne.
   * 2. Elle donnerait otherPoints = -2,5, c'est-a-dire que TOUS les autres facteurs de note du
   *    moteur (vitesse, age du materiel, cargo en attente, statue) contribueraient ensemble ~0.
   *    C'est invraisemblable au vu du source.
   * Garder l'ancre fixe permet de faire varier la seule part liee au ramassage.
   * Quand le nombre de convois augmente, le delai change et peut franchir un
   * seuil de notation sans que les autres facteurs aient change.
   *
   * Les seuils corriges, eux, sont conserves : ils viennent du source et ne deplacent la courbe
   * qu'au voisinage des bandes-frontieres. Trancher l'ancre demande de MESURER le headway reel des
   * lignes de calibration -- tache ouverte, pas un reglage a deviner. */
  local otherPoints = STATION_RATING_PCT * 255.0 / 100.0 - 95.0;
  local rating = 100.0 * (otherPoints + OpexPickupRatingPoints(headwayDays)) / 255.0;
  if (rating < 0) return 0;
  if (rating > 100) return 100;
  return rating;
}

/* Economie complete d'une ligne rail. `fixedPlatformLength` vaut 0 au classement : on peut alors
 * choisir la rame jusqu'au maximum du jeu, puis lui donner le quai voulu avec sa marge. Apres la
 * recherche de site, il vaut le quai reellement trouvable : wagons, locomotive, capital et profit
 * sont alors recalcules sur cette longueur, jamais sur le souhait initial. */
/* G5S1 : routeDistance (optionnel) : longueur reelle du trace A*, pour recalibrage post-recherche.
 * Quand fourni et > 0, il remplace distance pour le temps de trajet, la vitesse et le
 * cout de voie. `distance` (Manhattan entre extremites) reste la distance TARIFAIRE, exactement
 * comme OpexRoadLineEconomics distingue deja les deux. */
function OpexLineEconomics(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength = 0,
                           routeDistance = null, profile = null, cruiseCache = null,
                           wagonOverride = null, locoChoicesOverride = null, secondary = null,
                           longGood = false)
{
  local longModel = longGood;
  local setupMark = profile != null ? OpexOpsMeasureBegin() : null;
  local freightDetail = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_ECON_DETAIL;
  local freightSetupDetail = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_ECON_SETUP;
  local freightConsistDetail = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_CONSIST;
  local freightCruiseProfile = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_CRUISE;
  local freightSpeedDetailProfile = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_SPEED_DET;
  local freightAccelerationCache = kind == "freight";
  local freightEffectiveSpeedProfile = profile != null && kind == "freight" && PROFILE_RAIL_FREIGHT_EFF_SPEED;
  local travelDist = (routeDistance != null && routeDistance > 0) ? routeDistance : distance;
  if (wagonOverride == null && !(cargo in catalog.wagonByCargo)) return null;
  if (locoChoicesOverride == null && !(cargo in catalog.locoByCargoWagons)) return null;
  local wagon = wagonOverride != null ? wagonOverride : catalog.wagonByCargo[cargo];

  /* Les wagons et la locomotive sont couples. Le maximum de jeu ne sert ici qu'a trouver la rame
   * cible ; son quai voulu est derive plus bas de cette rame et de sa marge. Cela n'autorise PAS a
   * rabougrir chaque rame a un wagon parce que le headway a deja achete 3 a 5 locomotives. On
   * dimensionne d'abord UNE rame pour emporter l'offre au regime calibre de 50 %,
   * puis seulement on arbitre le nombre de rames. Ainsi une ligne de 36 tuiles qui offrait 68
   * unites/mois avec 1,9 trajet charge par mois demande ceil(68/(30*1,9)) = 2 wagons, pas le wagon
   * unique produit par la formule ancienne qui le divisait d'abord par ses 3 trains.
   *
   * La seconde boucle est bornee par deux trains, le maximum realisable par le
   * constructeur (une rame par voie dediee). Elle ne boucle
   * jamais sur les moteurs : pour chaque nombre de rames elle compare le revenu de la note issue du
   * bareme au capital et au cout courant. Le gagnant est le profit maximal, et l'egalite garde moins
   * de trains parce qu'ils n'apportent alors aucun point de note ni cargo supplementaire. */
  local referenceMark = freightSetupDetail ? OpexOpsMeasureBegin() : null;
  local choices = locoChoicesOverride != null ? locoChoicesOverride : catalog.locoByCargoWagons[cargo];
  /* RAIL-ENGINE-VALUE bit 8 : table economique de la distance de reference la plus proche. */
  if (locoChoicesOverride == null && (RAIL_ENGINE_VALUE & 8) != 0 && catalog.locoByCargoWagonsDist != null
      && (cargo in catalog.locoByCargoWagonsDist))
    choices = OpexRailEconomicTableFor(catalog.locoByCargoWagonsDist[cargo], travelDist);
  local maxWagons = choices.len();
  /* Le cache catalogue va jusqu'a station_spread ; une longueur imposee apres recherche doit
   * couper cette table a la meme capacite nominale que OpexBuildTrains. */
  if (fixedPlatformLength > 0) {
    local platformMaxWagons = OpexRailNominalMaxWagons(fixedPlatformLength);
    if (platformMaxWagons < maxWagons) maxWagons = platformMaxWagons;
  }
  /* V207 : une rame passagers (+ courrier) plus longue que vehicle.max_train_length ne quitte
   * jamais le depot (MoveWagon : ERR_VEHICLE_TOO_LONG, voir V206). Borne limitee aux rames pax
   * V207 : le quai, le fret et les defauts restent inchanges. */
  if ((longModel || (kind == "pax" && OpexRailPaxMailEnabled()) || kind != "pax")
      && catalog.maxTrainLength > 0) {
    local trainMaxWagons = OpexRailNominalMaxWagons(catalog.maxTrainLength);
    if (trainMaxWagons < maxWagons) maxWagons = trainMaxWagons;
  }
  if (maxWagons < 1) return null;
  local referenceLoco = choices[maxWagons - 1];
  if (referenceLoco == null) return null;

  local speedMark = profile != null ? OpexOpsMeasureBegin() : null;
  local referenceSpeed = OpexRailEffectiveSpeed(referenceLoco, wagon, maxWagons, travelDist, profile, cruiseCache, freightCruiseProfile, freightSpeedDetailProfile, freightAccelerationCache, freightEffectiveSpeedProfile);
  if (profile != null) {
    profile.paxSpeedOps += OpexOpsMeasureEnd(speedMark);
    profile.paxSpeedCalls++;
  }
  if (referenceSpeed < 1) return null;
  local referenceOneWayDays = travelDist.tofloat() / (0.036 * referenceSpeed);
  if (referenceOneWayDays < 1) referenceOneWayDays = 1;
  local referenceRoundTripDays = 2 * referenceOneWayDays;
  local referenceTrips = OpexLoadedTripsPerMonth(referenceOneWayDays, referenceRoundTripDays,
                                                  kind == "pax");
  if (freightSetupDetail) {
    profile.freightEconomicsReferenceOps += OpexOpsMeasureEnd(referenceMark);
    profile.freightEconomicsReferenceCalls++;
  }
  local consistMark = freightSetupDetail ? OpexOpsMeasureBegin() : null;
  local maxTrains = OpexEstimRailPhysicalTrainCap();
  local calibrationRating = OpexStationRatingForHeadway(referenceRoundTripDays / maxTrains);
  local calibrationOffered = (monthlyUnits * calibrationRating) / 100.0;
  if (longModel) calibrationOffered /= 2.0; // deux rames partageant le debit observe.
  /* Une rame de fret plus longue reste davantage a quai en chargement
   * complet, ce qui peut ameliorer la note de la gare. Sa longueur reste
   * bornee par le quai et le reglage max_train_length. */
  if (RAIL_CONSIST_PCT > 100 && kind != "pax") calibrationOffered = calibrationOffered * RAIL_CONSIST_PCT / 100.0;
  if (calibrationOffered <= 0) return null;
  /* RAIL-CONSIST-HEADROOM (defaut 0) : rame fret dimensionnee pour (100 + marge) % de l'offre
   * calibree, donc quai plus long et place pour la croissance de note et de production, au lieu
   * d'une rame exactement ajustee a la production du jour. Le revenu reste borne par `offered`. */
  if (kind == "freight")
    calibrationOffered = calibrationOffered * 200 / 100.0;
  local wagons = OpexCeilDiv(calibrationOffered, wagon.capacity * referenceTrips);
  if (wagons < 1) wagons = 1;
  if (wagons > maxWagons) wagons = maxWagons;

  local loco = choices[wagons - 1];
  if (loco == null) return null;
  speedMark = profile != null ? OpexOpsMeasureBegin() : null;
  local effectiveSpeed = OpexRailEffectiveSpeed(loco, wagon, wagons, travelDist, profile, cruiseCache, freightCruiseProfile, freightSpeedDetailProfile, freightAccelerationCache, freightEffectiveSpeedProfile);
  if (profile != null) {
    local speedOps = OpexOpsMeasureEnd(speedMark);
    profile.paxSpeedOps += speedOps;
    profile.paxSpeedCalls++;
    if (freightConsistDetail) { profile.freightEconomicsConsistInitialSpeedOps += speedOps; profile.freightEconomicsConsistInitialSpeedCalls++; }
  }
  if (effectiveSpeed < 1) return null;
  local oneWayDays = travelDist.tofloat() / (0.036 * effectiveSpeed);
  if (oneWayDays < 1) oneWayDays = 1;
  local roundTripDays = 2 * oneWayDays;
  local dwellDays = OpexRailStationDwellDays(wagon);
  local tripsPerMonth = OpexLoadedTripsPerMonth(oneWayDays + dwellDays, roundTripDays + dwellDays, kind == "pax");

  /* La locomotive de la rame deja remplie peut modifier le cycle ; une correction referme ce
   * couplage sans reintroduire les trains dans le denominateur des wagons. */
  local correctedWagons = OpexCeilDiv(calibrationOffered, wagon.capacity * tripsPerMonth);
  if (correctedWagons < 1) correctedWagons = 1;
  if (correctedWagons > maxWagons) correctedWagons = maxWagons;
  if (correctedWagons != wagons) {
    wagons = correctedWagons;
    loco = choices[wagons - 1];
    if (loco == null) return null;
    speedMark = profile != null ? OpexOpsMeasureBegin() : null;
    effectiveSpeed = OpexRailEffectiveSpeed(loco, wagon, wagons, travelDist, profile, cruiseCache, freightCruiseProfile, freightSpeedDetailProfile, freightAccelerationCache, freightEffectiveSpeedProfile);
    if (profile != null) {
      local speedOps = OpexOpsMeasureEnd(speedMark);
      profile.paxSpeedOps += speedOps;
      profile.paxSpeedCalls++;
      profile.paxCorrectedSpeedCalls++;
      if (freightConsistDetail) { profile.freightEconomicsConsistCorrectedSpeedOps += speedOps; profile.freightEconomicsConsistCorrectedSpeedCalls++; }
    }
    if (effectiveSpeed < 1) return null;
    oneWayDays = travelDist.tofloat() / (0.036 * effectiveSpeed);
    if (oneWayDays < 1) oneWayDays = 1;
    roundTripDays = 2 * oneWayDays;
    tripsPerMonth = OpexLoadedTripsPerMonth(oneWayDays + dwellDays, roundTripDays + dwellDays, kind == "pax");
  }
  if (freightSetupDetail) {
    profile.freightEconomicsConsistOps += OpexOpsMeasureEnd(consistMark);
    profile.freightEconomicsConsistCalls++;
  }

  /* V163 : second cargo de la MEME rame (ferme -> usine : GRAI + LVST). Ses wagons sont
   * dimensionnes comme ceux du premier, sur sa propre production au regime calibre, puis
   * ajoutes derriere eux dans la limite du quai ; la locomotive est reprise pour le total
   * (table du premier cargo, poids de son wagon), ce qui garde le meme cycle pour les deux.
   * Sans place ou sans locomotive pour le total, la ligne reste mono-cargo. */
  local wagon2 = null;
  local wagons2 = 0;
  if (secondary != null && secondary.monthly > 0 && (secondary.cargo in catalog.wagonByCargo)) {
    wagon2 = catalog.wagonByCargo[secondary.cargo];
    wagons2 = OpexCeilDiv((secondary.monthly * calibrationRating) / 100.0, wagon2.capacity * tripsPerMonth);
    if (wagons2 < 1) wagons2 = 1;
    if (wagons + wagons2 > maxWagons) wagons2 = maxWagons - wagons;
    local loco2 = wagons2 > 0 ? choices[wagons + wagons2 - 1] : null;
    if (loco2 == null) {
      wagons2 = 0;
    } else {
      local speed2 = OpexRailEffectiveSpeed(loco2, wagon, wagons + wagons2, travelDist, profile, cruiseCache, freightCruiseProfile, freightSpeedDetailProfile, freightAccelerationCache, freightEffectiveSpeedProfile);
      if (speed2 < 1) {
        wagons2 = 0;
      } else {
        loco = loco2;
        effectiveSpeed = speed2;
        oneWayDays = travelDist.tofloat() / (0.036 * effectiveSpeed);
        if (oneWayDays < 1) oneWayDays = 1;
        roundTripDays = 2 * oneWayDays;
        tripsPerMonth = OpexLoadedTripsPerMonth(oneWayDays + dwellDays, roundTripDays + dwellDays, kind == "pax");
      }
    }
    if (wagons2 <= 0) wagon2 = null;
  }

  local capitalMark = freightSetupDetail ? OpexOpsMeasureBegin() : null;
  local perTrain = wagons * wagon.capacity;
  local perTrain2 = wagon2 != null ? wagons2 * wagon2.capacity : 0;
  /* Le modele de cycle conserve les jours fractionnaires, mais l'API de revenu et le moteur
   * comptent des jours calendaires entiers. Arrondir vers le haut evite de crediter un trajet de
   * 4,01 jours du tarif de 4 jours ; c'est un choix discret impose par l'API, pas un rendement. */
  local incomeDays = OpexCeilDiv(oneWayDays, 1);

  /* Au classement, la rame cible choisit son quai : 1 tuile = 2 wagons vanilla de 8/16 et la
   * marge de 2 wagons ajoute donc la plus petite croissance geometrique non nulle. Apres le site,
   * `fixedPlatformLength` ecrase ce souhait. Le capital compte ainsi 2 quais de la longueur qui
   * sera effectivement posee, pas `station.station_spread` lu a 12. */
  local platformLength = fixedPlatformLength > 0
      ? fixedPlatformLength
      : OpexRailWantedPlatformLength(wagons + wagons2, catalog.platformLength);
  local effectiveTrackCost = (catalog.costTrackPerTile * RAIL_TERRAIN_FACTOR) / 100;
  local infraCost = travelDist * effectiveTrackCost + 2 * platformLength * catalog.costStation;
  if (longModel) {
    infraCost = 2 * travelDist * effectiveTrackCost + 4 * platformLength * catalog.costStation;
  }
  /* Repli historique de 20 ans si l'age du catalogue est inconnu ; aucune duree physique
   * de locomotive n'est garantie par cette valeur. */
  local locoLife = loco.ageYears > 0 ? loco.ageYears : 20;
  if (freightSetupDetail) {
    profile.freightEconomicsCapitalOps += OpexOpsMeasureEnd(capitalMark);
    profile.freightEconomicsCapitalCalls++;
  }
  if (profile != null) {
    local setupOps = OpexOpsMeasureEnd(setupMark);
    profile.paxEconomicsSetupOps += setupOps;
    if (freightDetail) {
      profile.freightEconomicsSetupOps += setupOps;
      profile.freightEconomicsSetupCalls++;
    }
  }
  local loopMark = profile != null ? OpexOpsMeasureBegin() : null;
  local best = null;
  local startTrains = longModel ? 2 : 1;
  local monthDays = OpexEstimDaysPerMonth();
  for (local trains = startTrains; trains <= maxTrains; trains++) {
    local headwayDays = roundTripDays / trains;
    local effectiveHeadway = headwayDays;
    if (kind == "freight") {
      /* Pour le fret, tenir compte du temps passe a charger.
       * Un convoi de fret charge a 100 % (OF_FULL_LOAD_ANY, builder_rail.nut:1188).
       * Tant que le train charge a quai, time_since_pickup = 0 (130 points de ramassage).
       * La gare n'est vide que pendant le trajet aller-retour moins le temps passe en chargement. */
      local loadDays = monthlyUnits > 0 ? (perTrain * monthDays) / monthlyUnits : 0;
      /* V163 : OF_FULL_LOAD_ANY part des que l'UN des cargos remplit ses wagons. */
      if (wagon2 != null) {
        local loadDays2 = (perTrain2 * monthDays) / secondary.monthly;
        if (loadDays2 < loadDays) loadDays = loadDays2;
      }
      local absentDays = roundTripDays - loadDays;
      if (absentDays < 0) absentDays = 0;
      effectiveHeadway = absentDays / trains;
    }
    local stationRating = OpexStationRatingForHeadway(effectiveHeadway);
    local offered = monthlyUnits * stationRating / 100.0;
    local monthlyCapacity = trains * perTrain * tripsPerMonth;
    local carried = (offered < monthlyCapacity ? offered : monthlyCapacity).tointeger();
    local paidDays = incomeDays;
    /* 15.0 est le demi-mois forfaitaire du modele de remplissage (30 / 2 jours) ;
     * cette expression ne reprend pas la conversion ESTIM du mois en 365/12 jours. */
    if (longModel && offered > 0) paidDays = OpexCeilDiv(oneWayDays + dwellDays / 2 + perTrain * 15.0 / offered, 1);
    local revenueAnnual = (12 * carried * OpexCargoIncomeUnit(cargo, distance, paidDays)).tointeger();
    local vehicleCost = trains * (loco.price + wagons * wagon.price);
    local carried2 = 0;
    local revenue2 = 0;
    if (wagon2 != null) {
      local offered2 = secondary.monthly * stationRating / 100.0;
      local capacity2 = trains * perTrain2 * tripsPerMonth;
      carried2 = (offered2 < capacity2 ? offered2 : capacity2).tointeger();
      revenue2 = (12 * carried2 * OpexCargoIncomeUnit(secondary.cargo, distance, incomeDays)).tointeger();
      revenueAnnual += revenue2;
      vehicleCost += trains * wagons2 * wagon2.price;
    }
    local amortAnnual = vehicleCost / locoLife + ((infraCost * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS);
    local runningAnnual = trains * loco.runningCost;
    local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
    local capital = vehicleCost + infraCost;
    local immobilise = (TRANSIT_COST_PERMILLE > 0)
        ? (revenueAnnual * roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
    local totalCapital = capital + immobilise;
    local roi = (profitAnnual > 0 && totalCapital > 0) ? (profitAnnual * 1000) / totalCapital : 0;
    /* economy_fix : la selection maximisait le profit ABSOLU, sans jamais consulter `roi` ni
     * `capital` -- or c'est `roi` que le portefeuille classe en aval. Ajouter un convoi augmente
     * presque toujours profitAnnual et BAISSE roi : le modele livrait donc au portefeuille, pour
     * chaque ligne, la variante la plus gourmande en capital de toutes celles qu'il avait
     * evaluees. On choisit desormais la variante sur le
     * MEME objectif que celui qui l'arbitrera ensuite, le profit par livre de capital, en
     * departageant les egalites -- roi est quantifie par sa division entiere -- au profit absolu. */
    local better = false;
    if (best == null) {
      better = true;
    } else {
      better = (roi != best.roi) ? (roi > best.roi) : (profitAnnual > best.profitAnnual);
    }
    if (better) {
      best = { trains = trains, headwayDays = headwayDays, stationRating = stationRating,
               offered = offered, monthlyCapacity = monthlyCapacity, carried = carried,
               revenueAnnual = revenueAnnual, vehicleCost = vehicleCost, amortAnnual = amortAnnual,
               runningAnnual = runningAnnual, profitAnnual = profitAnnual, capital = capital,
               immobilise = immobilise, roi = roi, carried2 = carried2, revenue2 = revenue2 };
    }
  }
  if (profile != null) {
    local loopOps = OpexOpsMeasureEnd(loopMark);
    profile.paxEconomicsLoopOps += loopOps;
    profile.paxEconomicsLoopCalls++;
    if (freightDetail) {
      profile.freightEconomicsLoopOps += loopOps;
      profile.freightEconomicsLoopCalls++;
    }
  }
  if (best == null) return null;
  local postMark = profile != null ? OpexOpsMeasureBegin() : null;
  local trainsForHeadway = OpexCeilDiv(roundTripDays, TARGET_HEADWAY_DAYS);
  local trainsForVolume = OpexCeilDiv(best.offered, perTrain * tripsPerMonth);

  local result = {
    oneWayDays = oneWayDays,
    incomeDays = incomeDays,
    trains = best.trains,
    wagons = wagons,
    perTrain = perTrain,
    platformLength = platformLength,
    loco = loco,
    effectiveSpeed = effectiveSpeed,
    tripsPerMonth = tripsPerMonth,
    headwayDays = best.headwayDays,
    stationRating = best.stationRating,
    offered = best.offered,
    monthlyCapacity = best.monthlyCapacity,
    trainsForHeadway = trainsForHeadway,
    trainsForVolume = trainsForVolume,
    carried = best.carried,
    revenueAnnual = best.revenueAnnual,
    runningAnnual = best.runningAnnual,
    amortAnnual = best.amortAnnual,
    capital = best.capital,
    vehicleCost = best.vehicleCost,
    immobilise = best.immobilise,
    roi = best.roi,
    profitAnnual = best.profitAnnual,
  };
  /* V163 : champs presents des qu'un second cargo a ete demande, a 0 s'il n'a pas trouve place,
   * pour qu'une reevaluation sur le quai reel efface un second cargo devenu impossible. */
  if (secondary != null) {
    result.cargo2 <- secondary.cargo;
    result.monthly2 <- secondary.monthly;
    result.wagons2 <- wagons2;
    result.perTrain2 <- perTrain2;
    result.carried2 <- best.carried2;
    result.revenue2 <- best.revenue2;
  }

  /* V275 bit 2 : recalage pax V212 (revenu 150 %, capital 85 %), qualifie en rail seul,
   * applique APRES le choix du nombre de trains pour ne deplacer que le classement et le
   * budget, jamais la rame ni la double voie. Le devis remplace ensuite le capital
   * (OpexApplyRailActualCapital) : la garde de tresorerie reste sur le cout reel. */
  if (kind == "pax" && (RAIL_PAX_ARBITRAGE_MASK & 2)) {
    /* Le recalage porte sur le revenu ; le profit en decoule comme dans
     * OpexApplyRailActualCapital, pour rester coherent apres le devis. */
    result.revenueAnnual = (result.revenueAnnual * 150) / 100;
    result.profitAnnual = result.revenueAnnual - result.runningAnnual - result.amortAnnual;
    result.capital = (result.capital * 85) / 100;
    local totalCapital = result.capital + result.immobilise;
    result.roi = (result.profitAnnual > 0 && totalCapital > 0)
        ? (result.profitAnnual * 1000) / totalCapital : 0;
  }
  if (profile != null) {
    local postOps = OpexOpsMeasureEnd(postMark);
    profile.paxEconomicsPostOps += postOps;
    if (freightDetail) {
      profile.freightEconomicsPostOps += postOps;
      profile.freightEconomicsPostCalls++;
    }
  }
  return result;
}

/* Le candidat est cree avec l'economie du quai voulu, puis devient le contrat du quai trouve.
 * Cette copie explicite empeche le cas dangereux "quai court, wagons longs, capital long" : tous
 * les champs qui alimentent construction, panneaux, classement local et suivi de ligne changent
 * ensemble apres la seconde evaluation. */
function OpexApplyRailEconomics(candidate, economics)
{
  candidate.oneWayDays = economics.oneWayDays;
  candidate.trains = economics.trains;
  candidate.wagons = economics.wagons;
  candidate.perTrain = economics.perTrain;
  candidate.platformLength = economics.platformLength;
  candidate.loco = economics.loco;
  candidate.effectiveSpeed = economics.effectiveSpeed;
  candidate.tripsPerMonth = economics.tripsPerMonth;
  candidate.headwayDays = economics.headwayDays;
  candidate.stationRating = economics.stationRating;
  candidate.offered = economics.offered;
  candidate.monthlyCapacity = economics.monthlyCapacity;
  candidate.trainsForHeadway = economics.trainsForHeadway;
  candidate.trainsForVolume = economics.trainsForVolume;
  candidate.carried = economics.carried;
  candidate.revenueAnnual = economics.revenueAnnual;
  candidate.runningAnnual = economics.runningAnnual;
  candidate.amortAnnual = economics.amortAnnual;
  candidate.capital = economics.capital;
  candidate.vehicleCost = economics.vehicleCost;
  candidate.immobilise = economics.immobilise;
  candidate.roi = economics.roi;
  candidate.profitAnnual = economics.profitAnnual;
  if ("wagons2" in economics) {
    if (!("wagons2" in candidate)) {
      candidate.cargo2 <- economics.cargo2; candidate.monthly2 <- economics.monthly2;
      candidate.wagons2 <- 0; candidate.perTrain2 <- 0; candidate.carried2 <- 0; candidate.revenue2 <- 0;
    }
    candidate.wagons2 = economics.wagons2;
    candidate.perTrain2 = economics.perTrain2;
    candidate.carried2 = economics.carried2;
    candidate.revenue2 = economics.revenue2;
  } else if ("wagons2" in candidate) {
    candidate.wagons2 = 0;
  }
  OpexRailSiblingApplyRevenue(candidate);
}

/* V163 : second cargo memorise sur un candidat rail, a repasser a OpexLineEconomics quand le
 * quai ou le trace reels sont connus. Conserve pour V207 courrier ; null hors pax V207. */
function OpexRailCandidateSecondary(candidate)
{
  if (!(RAIL_PAX_WITH_MAIL && (("kind" in candidate) && candidate.kind == "pax"))) return null;
  if (!("cargo2" in candidate) || !("monthly2" in candidate)) return null;
  return { cargo = candidate.cargo2, monthly = candidate.monthly2 };
}

/* G3 : le devis AITestMode et le cout finalement debite ne doivent pas seulement proteger la
 * caisse. Ils remplacent aussi le capital d'infrastructure du candidat, donc son amortissement,
 * profit et ROI. La cinematique (distance A* / capacite) a deja ete recalculee par
 * OpexLineEconomics ; seul son cout d'infrastructure est ici reconcilie avec la carte reelle.
 * `actualCapital` est le cout total, vehicules inclus. */
function OpexApplyRailActualCapital(candidate, actualCapital)
{
  if (candidate == null || actualCapital <= 0 || candidate.capital <= 0) return;
  /* Un remboursement de demolition ne peut pas rendre les locomotives gratuites dans le modele. */
  local vehicleFloor = ("vehicleCost" in candidate && candidate.vehicleCost > 0)
      ? candidate.vehicleCost : 0;
  if (actualCapital < vehicleFloor) actualCapital = vehicleFloor;
  local previousCapital = candidate.capital;
  local previousAmort = candidate.amortAnnual;
  local infrastructureDelta = actualCapital - previousCapital;
  candidate.capital = actualCapital;
  /* P1 : les appels ulterieurs au filtre de financabilite doivent preferer ce
   * devis/ce cout physique au facteur empirique rail. */
  candidate.capitalIsActual <- true;
  candidate.amortAnnual = previousAmort
      + ((infrastructureDelta * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS);
  candidate.profitAnnual = candidate.revenueAnnual - candidate.runningAnnual - candidate.amortAnnual;
  local immobilise = ("immobilise" in candidate) ? candidate.immobilise : 0;
  local totalCapital = candidate.capital + immobilise;
  candidate.roi = (candidate.profitAnnual > 0 && totalCapital > 0)
      ? (candidate.profitAnnual * 1000) / totalCapital : 0;
}

/* Recalibre l'economie d'un candidat routier apres decouverte des sites d'arret reels et du trace
 * pour tenir compte de la distance payee et du temps de parcours.
 *
 * La distance centre-a-centre utilisait le vol d'oiseau entre centres urbains ; les arrets reels
 * sont situes en peripherie ou decales (D_real / D_pred in [0.55, 1.20]), ce qui faussait
 * revenueAnnual (loi de paiement OpenTTD = Manhattan entre arrets) et oneWayDays (duree de parcours
 * le long du trace routier).
 * Cette fonction met a jour les champs du candidat de facon atomique, a l'image d'OpexApplyRailEconomics. */
function OpexApplyRoadEconomics(candidate, economics, actualDistance = null)
{
  if (actualDistance != null) candidate.distance = actualDistance;
  candidate.oneWayDays = economics.oneWayDays;
  /* B3 diagnostic-only : conserver la cible de demande brute et la borne de quai deja calculees.
   * Elles ne pilotent aucune decision ; `candidate.trains` reste la cible historique plafonnee. */
  candidate.vehiclesForVolume = economics.vehiclesForVolume;
  candidate.roadBerthCapacity = economics.roadBerthCapacity;
  candidate.roadVehicleCap = economics.roadVehicleCap;
  candidate.trains = economics.trains;
  candidate.carried = economics.carried;
  candidate.revenueAnnual = economics.revenueAnnual;
  candidate.runningAnnual = economics.runningAnnual;
  candidate.amortAnnual = economics.amortAnnual;
  candidate.capital = economics.capital;
  candidate.roi = economics.roi;
  candidate.profitAnnual = economics.profitAnnual;
  candidate.effectiveSpeed = economics.effectiveSpeed;
}

/* --- Economie d'une ligne ROUTIERE (2026-08-29) --------------------------------------------
 *
 * Le modele rail ci-dessus n'est PAS transposable tel quel, pour trois raisons mesurees ou
 * documentees, et chacune donne une constante propre :
 *
 * 1. Le plafond de quai. Dans OpenTTD, un arret de bus n'accueille que
 * DEUX bus a la fois, comme une aire de chargement pour camions. Au-dela les vehicules font la
 *     queue SUR LA ROUTE et se bloquent. Le modele rail a son propre plafond OpexEstimRailPhysicalTrainCap et
 *     prescrirait donc une flotte auto-congestionnee. OpexRoadPhysicalVehicleCap(1, 1) = 2 est la traduction
 *     directe de la regle du jeu, pas une precaution. Le classement ici reste borne a 2.
 *  2. Le rendement de vitesse. Un vehicule routier traverse des villes, s'arrete a chaque
 *     extremite et suit un trace en L (deux angles droits par sens) sur des distances ou
 *     l'acceleration compte proportionnellement bien plus que sur une ligne rail de 50 tuiles.
 *     60 % est une HYPOTHESE, plus severe que les 70 % du rail. Wiki 37 km-ish/h/j =
 *     AM_ORIGINAL ; defaut 15.3 = realiste, plafond 3/4 sur un L d'axes. Panneau RY :
 *     instantane en marche, pax 0,75 (= le 3/4), fret 1,00. Pas un temps de trajet.
 *     Ne pas retuner.
 *  3. La duree de trajet reelle suit le TRACE, pas la distance a vol d'oiseau. Ici les deux
 *     coincident : le trace est un L de Manhattan, dont la longueur EST la distance Manhattan
 *     entre les deux facades. C'est la seule raison pour laquelle on peut reutiliser la meme
 *     formule jours = distance / (0,036 * vitesse) sans facteur de detour.
 */
const ROAD_SPEED_EFFICIENCY_PCT = 60;
/* Seuil global entre deux arrets bus. Cette constante est aussi verifiee au dernier moment par
 * le constructeur : un candidat mis en cache ne peut donc pas contourner la regle. */
const ROAD_BUS_STOP_MIN_DISTANCE = 6;

function OpexRoadPhysicalVehicleCap(nStopsA, nStopsB)
{
  local nMin = nStopsA < nStopsB ? nStopsA : nStopsB;
  if (nMin < 1) nMin = 1;
  return 2 * nMin;
}

/* Economie complete d'une ligne routiere. Rend null si le materiel manque pour ce cargo.
 * `engine` vient de catalog.roadEngineByCargo[cargo] ; sa capacite est celle du cargo d'origine
 * (approximation assumee au classement, cf. catalog.nut) -- le constructeur relit la vraie
 * capacite apres refit depuis le depot.
 * `routeDistance` (optionnel) : longueur reelle du trace routier decouvert, pour recalibrage post-site (D4). */
function OpexRoadLineEconomics(catalog, cargo, distance, monthlyUnits, engine, kind,
                               routeDistance = null, fleetCapOverride = 0)
{
  if (engine == null) return null;
  local effectiveSpeed = (engine.speed * ROAD_SPEED_EFFICIENCY_PCT) / 100;
  if (effectiveSpeed < 1) return null;

  local travelDist = (routeDistance != null && routeDistance > distance) ? routeDistance : distance;
  local transitDays = (travelDist * 1000) / (36 * effectiveSpeed);
  if (transitDays < 1) transitDays = 1;
  /* Ajouter au trajet des bus le temps de chargement et de dechargement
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

/* M3/G12 -- canal de mesure uniquement. Les alternatives ci-dessous ne sont jamais renvoyees aux
 * generateurs ni aux constructeurs : elles servent a mesurer le regret du pre-choix catalogue sur
 * une route qui a deja franchi le site/pathfinding. `native` signifie seulement que la capacite
 * catalogue porte deja sur le cargo cible ; une alternative refittable reste un PROXY tant qu'un
 * vehicule n'a pas ete construit/refitte dans un depot. */
function OpexProbeEquipmentLog(text)
{
  if (!EQUIPMENT_ROI_PROBE) return;
  OpexDiagLog("M3_EQUIP date=" + AIDate.GetCurrentDate() + " " + text);
}

function OpexProbeRailEquipmentRoi(catalog, candidate, fixedPlatformLength, routeDistance,
                                  selectedEconomics, phase = "post_route")
{
  if (!EQUIPMENT_ROI_PROBE || candidate == null ||
      !(candidate.cargo in catalog.wagonChoicesByCargo)) return;
  local alternatives = catalog.wagonChoicesByCargo[candidate.cargo];
  if (alternatives.len() == 0) return;
  local selectedId = (candidate.cargo in catalog.wagonByCargo)
      ? catalog.wagonByCargo[candidate.cargo].id : -1;
  local bestProfit = null;
  local bestProfitId = -1;
  local bestRoi = null;
  local bestRoiId = -1;
  local viable = 0;
  foreach (wagon in alternatives) {
    if (!("compatibleLocomotives" in wagon) || wagon.compatibleLocomotives == null) continue;
    local economics = OpexLineEconomics(catalog, candidate.cargo, candidate.distance,
        candidate.monthly, candidate.kind, fixedPlatformLength, routeDistance, null, null,
        wagon, wagon.compatibleLocomotives);
    if (economics == null) continue;
    viable++;
    if (bestProfit == null || economics.profitAnnual > bestProfit.profitAnnual ||
        (economics.profitAnnual == bestProfit.profitAnnual && economics.roi > bestProfit.roi)) {
      bestProfit = economics; bestProfitId = wagon.id;
    }
    if (bestRoi == null || economics.roi > bestRoi.roi ||
        (economics.roi == bestRoi.roi && economics.profitAnnual > bestRoi.profitAnnual)) {
      bestRoi = economics; bestRoiId = wagon.id;
    }
  }
  local selectedProfit = selectedEconomics != null ? selectedEconomics.profitAnnual : -999999999;
  local selectedRoi = selectedEconomics != null ? selectedEconomics.roi : -1;
  OpexProbeEquipmentLog("mode=rail phase=" + phase + " cargo=" + candidate.cargo
      + " choices=" + alternatives.len() + " viable=" + viable + " selected=" + selectedId
      + " selected_ok=" + (selectedEconomics != null ? 1 : 0)
      + " selected_profit=" + selectedProfit + " selected_roi=" + selectedRoi
      + " best_profit_id=" + bestProfitId
      + " best_profit=" + (bestProfit != null ? bestProfit.profitAnnual : -999999999)
      + " best_profit_roi=" + (bestProfit != null ? bestProfit.roi : -1)
      + " best_roi_id=" + bestRoiId
      + " best_roi=" + (bestRoi != null ? bestRoi.roi : -1)
      + " best_roi_profit=" + (bestRoi != null ? bestRoi.profitAnnual : -999999999)
      + " admission_flip=" + ((selectedEconomics == null || selectedEconomics.profitAnnual <= 0)
          && bestProfit != null && bestProfit.profitAnnual > 0 ? 1 : 0));
}

function OpexProbeRoadEquipmentRoi(catalog, candidate, distance, routeDistance, selectedEconomics, phase)
{
  if (!EQUIPMENT_ROI_PROBE || candidate == null ||
      !(candidate.cargo in catalog.roadEngineChoicesByCargo)) return;
  local alternatives = catalog.roadEngineChoicesByCargo[candidate.cargo];
  if (alternatives.len() == 0) return;
  local selectedId = candidate.engine != null ? candidate.engine.id : -1;
  local bestProfit = null, bestProfitId = -1;
  local bestRoi = null, bestRoiId = -1;
  local bestNativeProfit = null, bestNativeProfitId = -1;
  local bestNativeRoi = null, bestNativeRoiId = -1;
  local viable = 0, nativeChoices = 0, refitProxyChoices = 0;
  foreach (engine in alternatives) {
    local native = engine.defaultCargo == candidate.cargo;
    if (native) nativeChoices++; else refitProxyChoices++;
    local economics = OpexRoadLineEconomics(catalog, candidate.cargo, distance, candidate.monthly,
                                             engine, candidate.kind, routeDistance);
    if (economics == null) continue;
    viable++;
    if (bestProfit == null || economics.profitAnnual > bestProfit.profitAnnual ||
        (economics.profitAnnual == bestProfit.profitAnnual && economics.roi > bestProfit.roi)) {
      bestProfit = economics; bestProfitId = engine.id;
    }
    if (bestRoi == null || economics.roi > bestRoi.roi ||
        (economics.roi == bestRoi.roi && economics.profitAnnual > bestRoi.profitAnnual)) {
      bestRoi = economics; bestRoiId = engine.id;
    }
    if (native && (bestNativeProfit == null || economics.profitAnnual > bestNativeProfit.profitAnnual ||
        (economics.profitAnnual == bestNativeProfit.profitAnnual && economics.roi > bestNativeProfit.roi))) {
      bestNativeProfit = economics; bestNativeProfitId = engine.id;
    }
    if (native && (bestNativeRoi == null || economics.roi > bestNativeRoi.roi ||
        (economics.roi == bestNativeRoi.roi && economics.profitAnnual > bestNativeRoi.profitAnnual))) {
      bestNativeRoi = economics; bestNativeRoiId = engine.id;
    }
  }
  local selectedProfit = selectedEconomics != null ? selectedEconomics.profitAnnual : -999999999;
  local selectedRoi = selectedEconomics != null ? selectedEconomics.roi : -1;
  OpexProbeEquipmentLog("mode=road phase=" + phase + " cargo=" + candidate.cargo
      + " choices=" + alternatives.len() + " viable=" + viable + " native_choices=" + nativeChoices
      + " refit_proxy_choices=" + refitProxyChoices + " selected=" + selectedId
      + " selected_refit=" + (candidate.engine != null && candidate.engine.defaultCargo != candidate.cargo ? 1 : 0)
      + " selected_ok=" + (selectedEconomics != null ? 1 : 0)
      + " selected_profit=" + selectedProfit + " selected_roi=" + selectedRoi
      + " best_profit_id=" + bestProfitId
      + " best_profit=" + (bestProfit != null ? bestProfit.profitAnnual : -999999999)
      + " best_roi_id=" + bestRoiId + " best_roi=" + (bestRoi != null ? bestRoi.roi : -1)
      + " best_native_profit_id=" + bestNativeProfitId
      + " best_native_profit=" + (bestNativeProfit != null ? bestNativeProfit.profitAnnual : -999999999)
      + " best_native_roi_id=" + bestNativeRoiId
      + " best_native_roi=" + (bestNativeRoi != null ? bestNativeRoi.roi : -1)
      + " admission_flip=" + ((selectedEconomics == null || selectedEconomics.profitAnnual <= 0)
          && bestProfit != null && bestProfit.profitAnnual > 0 ? 1 : 0)
      + " native_admission_flip=" + ((selectedEconomics == null || selectedEconomics.profitAnnual <= 0)
          && bestNativeProfit != null && bestNativeProfit.profitAnnual > 0 ? 1 : 0));
}
