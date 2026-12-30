// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_pax_big_map, bit 16. Uniquement la paire retenue : quai souhaite,
 * quai effectivement trouve, puis distance du trace. Le catalogue et le
 * choix du nombre de trains restent ceux d'OpexLineEconomics. */

/* La demande du candidat couvre les deux villes. On partage a parts egales
 * faute de releve de captage avant la pose. A chaque bout, le temps au-dela
 * de la marche et du service mecanique se passe a charger. Le dechargement
 * (premiere moitie du service) ne remet pas time_since_pickup a zero.
 * La note de la rame neuve suit les paliers et la pente de UpdateStationRating. */
function OpexConsistShare(end, trains, oneWay, dwell, headway, capacity)
{
  local loading = trains * headway / 2.0 - oneWay - dwell / 2.0;
  // Meme point fixe et meme precision que le cycle de gare. Durant
  // la recherche seule la note de fin sert, pas l'aire des segments.
  local step = RAIL_SERVICE_RATING_STEP_DAYS;
  local period = headway / step;
  local present = loading / step;
  local stock = capacity * (present < period ? 1.0 - present / period : 0.0) / 4;
  local floor = end.fixed + OpexRailServiceRatingStockPoints(stock);
  local points = RAIL_SERVICE_RATING_TIER_POINTS;
  local high = floor + points[0];
  if (high > RAIL_SERVICE_RATING_MAX) high = RAIL_SERVICE_RATING_MAX;
  if (present >= period) return (high + 1.0) / (RAIL_SERVICE_RATING_MAX + 1.0);
  local low = floor > 0 ? floor.tofloat() : 0.0;
  local stops = RAIL_SERVICE_RATING_TIER_END;
  local slew = RAIL_SERVICE_RATING_SLEW;
  // Cinq segments de ramassage. Les segments apres la fin du
  // cycle ont une duree nulle. Repli general si une cible est bornee.
  if (floor < 0 || floor + points[0] > RAIL_SERVICE_RATING_MAX || stops.len() != 4) {
    local rating = OpexRailServiceRatingCycle(floor, present, period);
    return (rating + 1.0) / (RAIL_SERVICE_RATING_MAX + 1.0);
  }
  local a = present + stops[0], b = present + stops[1];
  local c = present + stops[2], d = present + stops[3];
  if (a > period) a = period;
  if (b > period) b = period;
  if (c > period) c = period;
  if (d > period) d = period;
  local s0 = slew * a, s1 = slew * (b-a), s2 = slew * (c-b);
  local s3 = slew * (d-c), s4 = slew * (period-d);
  local g1 = floor + points[1], g2 = floor + points[2], g3 = floor + points[3];
  local g0 = high;
  local x = low;
  for (local round = 0; ; round++) {
    local y = x + s0 < g0 ? x + s0 : g0;
    y = y + s1 < g1 ? y + s1 : y - s1 > g1 ? y - s1 : g1;
    y = y + s2 < g2 ? y + s2 : y - s2 > g2 ? y - s2 : g2;
    y = y + s3 < g3 ? y + s3 : y - s3 > g3 ? y - s3 : g3;
    y = y - s4 > floor ? y - s4 : floor;
    if (round < points.len()) {
      if (y - x < 1 && x - y < 1) break;
      x = y;
      if (round + 1 < points.len()) continue;
    } else if (y > x) low = x;
    else high = x;
    x = (low + high) / 2.0;
    if (high - low <= 1) break;
  }
  local rating = OpexRailServiceRatingPass(floor, present, period, x)[1];
  return (rating + 1.0) / (RAIL_SERVICE_RATING_MAX + 1.0);
}

/* OF_FULL_LOAD_ANY : le premier cargo plein commande le depart. A chaque
 * debit essaye, reevaluer la note avec le temps de chargement correspondant.
 * Meme precision que le solveur de debit de la gare, sans etat durable. */
function OpexConsistService(speed, trains, oneWay, dwell, cap, monthly, cap2, monthly2)
{
  local month = OpexEstimDaysPerMonth();
  local end = { fixed = OpexRailServiceRatingSpeedPoints(speed) + OpexRailServiceRatingAgePoints(0) };
  local need = 2.0 * month * cap / monthly;
  if (cap2 > 0) {
    local postal = 2.0 * month * cap2 / monthly2;
    if (postal < need) need = postal;
  }
  local headway = 2.0 * (oneWay + dwell) / trains;
  local share = OpexConsistShare(end, trains, oneWay, dwell, headway, cap);
  if (share * headway < need) {
    local high = 1.0 / headway;
    local low = 0.0;
    for (local i = 0; i < RAIL_SERVICE_RATING_FLOW_BITS; i++) {
      local mid = (low + high) / 2.0;
      local offered = OpexConsistShare(end, trains, oneWay, dwell, 1.0 / mid, cap);
      if (offered >= need * mid) {
        low = mid;
        share = offered;
      } else {
        high = mid;
      }
    }
    if (low <= 0) return null;
    headway = 1.0 / low;
  }
  return { headway = headway, share = share };
}

/* Offre, capital et rendement coherents pour une flotte donnee. */
function OpexConsistOffer(cargo, distance, monthly, trains, secondary, pax, mail, p, m,
    loco, platform, infra, price, speed, vmax, oneWay, stop)
{
  local month = OpexEstimDaysPerMonth();
  local life = loco.ageYears > 0 ? loco.ageYears : 20; // repli OpexLineEconomics
  local running = trains * loco.runningCost;
  local vehicle = trains * price;
  local capital = infra + vehicle;
  local cap = p * pax.capacity;
  local cap2 = m > 0 ? m * mail.capacity : 0;
  local service = OpexConsistService(vmax, trains, oneWay, stop, cap, monthly, cap2, m > 0 ? secondary.monthly : 0);
  if (service == null) return null;
  local leg = trains * service.headway / 2.0;
  local trips = month / leg;
  local offered = monthly * service.share;
  local capacity = trains * cap * trips;
  local carried = (offered < capacity ? offered : capacity).tointeger();
  // Duree moyenne a bord avant le depart : demi-chargement. Comme
  // dans OpexLineEconomics, seul le tarif arrondit les jours a l'entier.
  local days = OpexCeilDiv(oneWay + (leg - oneWay - stop / 2.0) / 2.0, 1);
  local revenue = (12 * carried * OpexCargoIncomeUnit(cargo, distance, days)).tointeger();
  local carried2 = 0;
  local revenue2 = 0;
  if (m > 0) {
    local offered2 = secondary.monthly * service.share;
    local capacity2 = trains * cap2 * trips;
    carried2 = (offered2 < capacity2 ? offered2 : capacity2).tointeger();
    revenue2 = (12 * carried2 * OpexCargoIncomeUnit(secondary.cargo, distance, days)).tointeger();
    revenue += revenue2;
  }
  local amort = vehicle / life + ((infra * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS);
  local profit = revenue - running - amort;
  local held = (revenue * 2 * oneWay * TRANSIT_COST_PERMILLE / 365000).tointeger();
  local roi = profit > 0 ? profit * 1000 / (capital + held) : 0;
  local best = { oneWayDays = oneWay, incomeDays = days, trains = trains, wagons = p, perTrain = cap,
      platformLength = platform, loco = loco, effectiveSpeed = speed, tripsPerMonth = trips,
      headwayDays = service.headway, stationRating = service.share * 100, offered = offered,
      monthlyCapacity = capacity, trainsForHeadway = OpexCeilDiv(2 * oneWay, TARGET_HEADWAY_DAYS),
      trainsForVolume = OpexCeilDiv(offered, cap * trips), carried = carried, revenueAnnual = revenue,
      runningAnnual = running, amortAnnual = amort, capital = capital, vehicleCost = vehicle,
      immobilise = held, roi = roi, profitAnnual = profit };
  if (secondary != null) {
    best.cargo2 <- secondary.cargo;
    best.monthly2 <- secondary.monthly;
    best.wagons2 <- m;
    best.perTrain2 <- cap2;
    best.carried2 <- carried2;
    best.revenue2 <- revenue2;
  }
  return best;
}

/* Une locomotive par longueur, comme au catalogue. Masse en charge du
 * melange exact, vitesse limite du wagon le plus lent, rampe du catalogue.
 * Pas de cache de croisiere indexe par le seul nombre de wagons : deux
 * compositions de meme longueur n'ont pas la meme masse. */
function OpexConsistPick(cat, cargo, distance, monthly, trains, secondary, length, travel, budget)
{
  if (monthly <= 0 || trains < 1 || travel <= 0) return null;
  local choices = cat.locoByCargoWagons[cargo];
  if ((RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null && (cargo in cat.locoByCargoWagonsDist))
    choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], travel);
  local limit = length > 0 ? length : cat.platformLength;
  if (cat.maxTrainLength > 0 && cat.maxTrainLength < limit) limit = cat.maxTrainLength;
  local maximum = OpexRailNominalMaxWagons(limit);
  if (maximum > choices.len()) maximum = choices.len();
  local pax = cat.wagonByCargo[cargo];
  local mail = secondary != null && secondary.monthly > 0 && (secondary.cargo in cat.wagonByCargo)
      ? cat.wagonByCargo[secondary.cargo] : null;
  local grade = OpexRailGradeSteepness();
  local track = travel * ((cat.costTrackPerTile * RAIL_TERRAIN_FACTOR) / 100);
  local dwell = OpexRailStationDwellDays(pax);
  local postalDwell = OpexRailStationDwellDays(mail);
  local month = OpexEstimDaysPerMonth();
  local postal = mail == null ? 0 : secondary.monthly;
  local best = null;
  local quote = null;
  local roi = -1;
  local profit = 0;
  local step = RAIL_SERVICE_RATING_STEP_DAYS;
  local tiers = RAIL_SERVICE_RATING_TIER_END;
  local slew = RAIL_SERVICE_RATING_SLEW;
  local shelf = RAIL_SERVICE_RATING_TIER_POINTS[3];
  local stock = OpexRailServiceRatingStockPoints(0);
  local floor = OpexRailServiceRatingAgePoints(0) + stock;
  local lastDays = -1, fare = 0, fare2 = 0;
  for (local n = 1; n <= maximum; n++) {
    local loco = choices[n - 1];
    if (loco == null) continue;
    local platform = length > 0 ? length : OpexRailWantedPlatformLength(n, cat.platformLength);
    local infra = track + 2 * platform * cat.costStation;
    local fixed = loco.runningCost + (infra * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS;
    local life = loco.ageYears > 0 ? loco.ageYears : 20;
    local mixed = clone pax;
    local stop = dwell;
    local vmax = pax.speed > 0 && pax.speed < loco.speed ? pax.speed : loco.speed;
    local points = floor + OpexRailServiceRatingSpeedPoints(vmax);
    local cruise = 0, climb = 0, flatMass = 0, hillMass = 0;
    local increasing = mail == null || mail.fullWeight >= pax.fullWeight;
    local next = 1, last = n - 1;
    for (local m = 0; m <= last && (m == 0 || mail != null); m = next++) {
      local p = n - m;
      local price = loco.price + p * pax.price + (m > 0 ? m * mail.price : 0);
      local capital = infra + trains * price;
      if (capital <= 0 || OpexEstimFinanceCapital("rail", capital, distance) > budget) continue;
      if (m > 0) {
        mixed.fullWeight = (p * pax.fullWeight + m * mail.fullWeight).tofloat() / n;
        if (postalDwell > dwell) stop = postalDwell;
        if (mail.speed > 0 && mail.speed < vmax) {
          vmax = mixed.speed = mail.speed;
          points = floor + OpexRailServiceRatingSpeedPoints(vmax);
          flatMass = hillMass = 0;
        }
      }
      // A longueur fixe, la resistance est affine en masse. Tant que la
      // masse augmente et reste sous la limite, la vitesse reste exacte.
      local mass = loco.weight + n * mixed.fullWeight;
      if (!increasing || mass >= flatMass) {
        cruise = OpexRailForce(loco, vmax) > OpexRailResistance(loco, mass, n + 1, vmax)
            ? vmax : OpexRailCruiseSpeed(loco, mixed, n);
        if (cruise < 1) continue;
        flatMass = (OpexRailForce(loco, cruise) - OpexRailResistance(loco, 0, n + 1, cruise))
            / (10 + 15 * (512 + cruise) / 512);
      }
      if (grade > 0 && (!increasing || mass >= hillMass)) {
        climb = OpexRailGradeCruise(loco, mixed, n, grade);
        if (climb < 1) continue;
        hillMass = (OpexRailForce(loco, climb) - OpexRailResistance(loco, 0, n + 1, climb))
            / (10 + 15 * (512 + climb) / 512 + grade * 100);
      }
      // Integration trapezoidale de OpexRailEffectiveSpeed (148 demi-ticks/jour).
      local accel = OpexRailAcceleration(loco, mixed, n, cruise / 2);
      if (accel < 1) continue;
      local rate = accel * 148.0 / 256.0;
      local start = cruise / rate;
      local span = 0.036 * (cruise / 2.0) * start;
      local time = travel >= 2 * span ? 2 * start + (travel - 2 * span) / (0.036 * cruise)
          : 2 * sqrt(travel * rate / 0.036) / rate;
      local speed = travel / (0.036 * time);
      local oneWay = travel / (0.036 * speed);
      if (grade > 0) {
        oneWay = oneWay * (1.0 - RAIL_GRADE_FRACTION) + travel * RAIL_GRADE_FRACTION / (0.036 * climb);
        speed = travel / (0.036 * oneWay);
      }
      if (oneWay < 1) oneWay = 1.0;
      local leg = oneWay + stop;
      local cap = p * pax.capacity;
      local cap2 = m > 0 ? m * mail.capacity : 0;
      local trips = month / leg;
      // Sans attente, la note monte puis redescend jusqu'au palier 25,
      // y reste et revient au socle. Aire du triangle + rectangle.
      local period = 2 * leg / step;
      local up = stop / (2 * step) + tiers[2];
      local tail = tiers[3] - tiers[2];
      local hold = tail - (up - shelf.tofloat() / slew);
      local share = 0.0;
      if (hold >= 0 && hold <= tail
          && period >= 2 * up && points + slew * up + shelf <= RAIL_SERVICE_RATING_MAX) {
        local bottom = shelf - slew * (period - up - tail);
        if (bottom < 0) bottom = 0.0;
        hold += bottom / slew;
        share = (points + 1 + bottom + (slew * up * up + (shelf - bottom) * hold) / period)
            / (RAIL_SERVICE_RATING_MAX + 1.0);
      // Cycle plus court : creux triangulaire sous le palier precedent.
      // A moins d un point du changement, garder la tolerance du solveur.
      } else if (period < 2 * up - 1.0 / slew
          && period >= 2 * (up - tiers[2] + tiers[1]) && points + RAIL_SERVICE_RATING_TIER_POINTS[2] <= RAIL_SERVICE_RATING_MAX) {
        local down = period - up;
        share = (points + 1 + RAIL_SERVICE_RATING_TIER_POINTS[2] - slew * down * down / period)
            / (RAIL_SERVICE_RATING_MAX + 1.0);
      } else {
        share = OpexConsistShare({fixed=points - stock}, 1, oneWay, stop, 2 * leg, 0);
      }
      // Pres du coude de recette du cargo le plus remunerateur par
      // wagon : essayer les deux entiers voisins. Estimer ce coude sans
      // penalite de stock puis appliquer le stock de la composition reelle.
      if (m == 0 && mail != null && mail.capacity > 0 && pax.capacity > 0) {
        local days = OpexCeilDiv(oneWay + stop / 4.0, 1);
        lastDays = days;
        fare = OpexCargoIncomeUnit(cargo, distance, days);
        fare2 = OpexCargoIncomeUnit(secondary.cargo, distance, days);
        local target = mail.capacity * fare2 >= pax.capacity * fare
            ? postal * share / (mail.capacity * trips) : n - monthly * share / (pax.capacity * trips);
        next = target.tointeger();
        if (next >= n) next = n - 1;
        if (next < 1) next = 1;
        if (last > next + 1) last = next + 1;
      }
      // Deux directions, stock moyen sur un intervalle (EndRating).
      local waiting = cap * (1.0 - stop / (4 * leg)) / 4;
      share += (OpexRailServiceRatingStockPoints(waiting) - stock) / (RAIL_SERVICE_RATING_MAX + 1.0);
      if (cap * trips > monthly * share && (m == 0 || cap2 * trips > postal * share)) {
        // En attente, preferer le melange au tout voyageurs si le courrier
        // est disponible. Garder le premier entier qui couvre
        // chaque demande, sans voiture ni fourgon entier excedentaire.
        if (quote != null && ((m == 0 && mail != null && last > 0) || (cap - pax.capacity) * trips >= monthly * share ||
            (m > 0 && (cap2 - mail.capacity) * trips >= postal * share))) continue;
        local service = OpexConsistService(vmax, 1, oneWay, stop, cap, monthly, cap2, postal);
        if (service == null) continue;
        leg = service.headway / 2;
        trips = month / leg;
        share = service.share;
      }
      local days = OpexCeilDiv(oneWay + (leg - oneWay - stop / 2.0) / 2.0, 1);
      if (days != lastDays) {
        lastDays = days;
        fare = OpexCargoIncomeUnit(cargo, distance, days);
        if (mail != null) fare2 = OpexCargoIncomeUnit(secondary.cargo, distance, days);
      }
      local rev = (12 * (cap * trips < monthly * share ? cap * trips : monthly * share).tointeger() * fare).tointeger()
          + (12 * (cap2 * trips < postal * share ? cap2 * trips : postal * share).tointeger() * fare2).tointeger();
      local net = rev - fixed - price / life;
      local held = (rev * 2 * oneWay * TRANSIT_COST_PERMILLE / 365000).tointeger();
      local score = net > 0 ? net * 1000 / (infra + price + held) : 0;
      if (score < roi || (score == roi && net <= profit)) continue;

      if (TRANSIT_COST_PERMILLE != 0) {
        local fleet = OpexConsistOffer(cargo, distance, monthly, trains, secondary, pax, mail, p, m,
            loco, platform, infra, price, speed, vmax, oneWay, stop);
        if (fleet == null || OpexEstimFinanceCapital("rail", fleet.capital, distance, false, fleet.immobilise) > budget) continue;
        best = fleet;
      }
      roi = score;
      profit = net;
      quote = [p, m, loco, platform, infra, price, speed, vmax, oneWay, stop];
    }
  }
  if (quote != null && best == null) best = OpexConsistOffer(cargo, distance, monthly, trains, secondary,
      pax, mail, quote[0], quote[1], quote[2], quote[3], quote[4], quote[5], quote[6], quote[7], quote[8], quote[9]);
  return best;
}

/* Pendant le seul appel synchrone de preparation, le premier calcul peut
 * servir tel quel si le site accepte le quai voulu et la flotte ne change
 * pas. Aucune recherche reprenable ne conserve cette reference. */
RAIL_CONSIST_WANTED <- null;
OpexPrepareRailRouteBeforeConsist <- OpexPrepareRailRoute;
function OpexPrepareRailRouteConsist(catalog, budget, candidate, alternativeRatio, hardCap = null)
{
  local wanted = null;
  local original = null;
  local missing = false;
  if (CANDIDATE_SLICES_MODE > 0 && MODE_RAIL && candidate.kind == "pax") {
    original = candidate.platformLength;
    // A queued candidate can outlive its wagon or locomotive table.
    missing = !(candidate.cargo in catalog.locoByCargoWagons) || !(candidate.cargo in catalog.wagonByCargo);
    if (!missing) wanted = OpexConsistPick(catalog, candidate.cargo, candidate.distance, candidate.monthly,
        candidate.trains, OpexRailCandidateSecondary(candidate), 0, candidate.distance, OpexAvailableCapital());
    if (wanted != null) candidate.platformLength = wanted.platformLength;
  }
  ::RAIL_CONSIST_WANTED = wanted;
  local plan = null;
  try {
    plan = hardCap == null ? OpexPrepareRailRouteBeforeConsist(catalog, budget, candidate, alternativeRatio)
        : OpexPrepareRailRouteBeforeConsist(catalog, budget, candidate, alternativeRatio, hardCap);
  } catch (err) {
    ::RAIL_CONSIST_WANTED = null;
    if (wanted != null) candidate.platformLength = original;
    throw err;
  }
  ::RAIL_CONSIST_WANTED = null;
  // Both search starters use plansA, not reason, to decide whether to run A*.
  if (missing) plan.plansA = null;
  if (wanted != null && (plan.plansA == null || plan.reason != "")) candidate.platformLength = original;
  return plan;
}

OpexLineEconomicsBeforeConsist <- OpexLineEconomics;
function OpexLineEconomicsConsist(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength = 0,
    routeDistance = null, profile = null, cruiseCache = null, wagonOverride = null,
    locoChoicesOverride = null, secondary = null, longGood = false)
{
  local prior = OpexLineEconomicsBeforeConsist(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength,
      routeDistance, profile, cruiseCache, wagonOverride, locoChoicesOverride, secondary, longGood);
  if (fixedPlatformLength <= 0 || kind != "pax" || CANDIDATE_SLICES_MODE <= 0 || !MODE_RAIL
      || prior == null || wagonOverride != null || locoChoicesOverride != null) return prior;
  local budget = OpexAvailableCapital();
  local wanted = RAIL_CONSIST_WANTED;
  if (wanted != null && routeDistance == null && wanted.platformLength == fixedPlatformLength
      && prior.trains == wanted.trains
      && OpexEstimFinanceCapital("rail", wanted.capital, distance, false, wanted.immobilise) <= budget)
    return wanted;
  local travel = routeDistance != null && routeDistance > 0 ? routeDistance : distance;
  local pick = OpexConsistPick(catalog, cargo, distance, monthlyUnits, prior.trains, secondary,
      fixedPlatformLength, travel, budget);
  // Aucun devis accessible : la garde de financement ordinaire reste seule decisionnaire.
  return pick == null ? prior : pick;
}
OpexPrepareRailRoute = OpexPrepareRailRouteConsist;
OpexLineEconomics = OpexLineEconomicsConsist;
