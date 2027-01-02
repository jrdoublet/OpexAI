// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Fret au plein chargement, une rame. OpenTTD 15.3 economy.cpp:1749,
 * 1764-1773 : vitesse limite, age civil, compteur remis a zero a quai.
 * La rame est absente pendant les deux trajets et le dechargement.
 * Le chargement se fait a quai. Un pas de note vaut 185/74 jours.
 *
 * Meme periode limite que OpexRailServiceRatingCycle. Pour une suite de
 * cibles decroissantes, la note au retour est le maximum des cibles
 * atteignables a mi-cycle ou apres, moins la descente jusqu'au retour.
 * En effet, au temps t il reste periode-t pas de descente. Un palier fini
 * avant la moitie ne peut compenser cette descente en montant depuis le
 * debut. A egalite on prend le point fixe haut. OpexRailServiceRatingPass
 * integre alors les cinq segments en un passage, sans boucle par jour.
 *
 * Table pure et reconstructible. Hors ecretage, ajouter des points fixes
 * translate tout le cycle : la meme table sert a toutes les vitesses. */
::OpexJeuCycleTable <- {};
::OpexJeuCycleSpeeds <- {};
::OpexJeuCycleAges <- {};

// station_cmd.cpp:4068-4071. Apres trois anniversaires, plus de prime.
function OpexJeuCycleAgePoints(years)
{
  if (years <= 0) return 0.0;
  if (years in OpexJeuCycleAges) return OpexJeuCycleAges[years];
  local sum = OpexRailServiceRatingAgePoints(0);
  if (years > 1) sum += OpexRailServiceRatingAgePoints(1);
  if (years > 2) sum += OpexRailServiceRatingAgePoints(2);
  local points = sum.tofloat() / years;
  OpexJeuCycleAges[years] <- points;
  return points;
}

// train_cmd.cpp:184-188. OpexRailLocosForType plafonne la vitesse de
// marche par celle de la voie. Le cached_max_speed de la note l'ignore.
// La vitesse du wagon est deja celle de AIEngine.GetMaxSpeed.
function OpexJeuCycleLimit(loco, wagon)
{
  local speed = loco.speed;
  if ("id" in loco) {
    if (!(loco.id in OpexJeuCycleSpeeds)) OpexJeuCycleSpeeds[loco.id] <- AIEngine.GetMaxSpeed(loco.id);
    if (OpexJeuCycleSpeeds[loco.id] > 0) speed = OpexJeuCycleSpeeds[loco.id];
  }
  if (wagon == null || wagon.speed <= 0 || wagon.speed >= speed) return speed;
  local key = "vehicle.wagon_speed_limits";
  return AIGameSettings.IsValid(key) && !AIGameSettings.GetValue(key) ? speed : wagon.speed;
}

// Une operation a quai, sans debord. economy.cpp:1670,1716,1779,1817,1848-1862.
// NoAI 15 n'expose pas load_amount : wagons d'origine (table/engines.h:53-55),
// cinq unites en parallele par wagon tous les 40 ticks. Sans chargement
// progressif, le moteur somme les unites de la rame, une par tick.
function OpexJeuCycleStop(wagonCapacity, trainCapacity)
{
  if (wagonCapacity <= 0 || trainCapacity <= 0) return 0.0;
  local key = "order.gradual_loading";
  if (AIGameSettings.IsValid(key) && !AIGameSettings.GetValue(key))
    return trainCapacity.tofloat() / RAIL_SERVICE_RATING_DAY_TICKS;
  return 40.0 * ((wagonCapacity.tointeger() + 4) / 5) / RAIL_SERVICE_RATING_DAY_TICKS;
}

// Les paliers, leurs durees hors quai et leurs contributions a la note
// au retour sont communs a tous les essais de duree de chargement.
// Chaque entree conserve [duree, cible, periode minimale, note au retour].
function OpexJeuCycleShape(away, floorPts)
{
  local tiers = RAIL_SERVICE_RATING_TIER_POINTS;
  local ends = RAIL_SERVICE_RATING_TIER_END;
  local slew = RAIL_SERVICE_RATING_SLEW;
  local limit = RAIL_SERVICE_RATING_MAX;
  local shape = [];
  local left = away;
  for (local i = 0; left > 0; i++) {
    local tail = i < ends.len() && away > ends[i] ? away - ends[i] : 0;
    local goal = floorPts + tiers[i];
    if (goal > limit) goal = limit;
    if (goal < 0) goal = 0;
    shape.append([(left - tail).tofloat(), goal, 2 * tail, goal - slew * tail]);
    left = tail;
  }
  return shape;
}

function OpexJeuCycleTransition(away, stay, floorPts, shape = null)
{
  if (shape == null) shape = OpexJeuCycleShape(away, floorPts);
  local slew = RAIL_SERVICE_RATING_SLEW;
  local period = away + stay;
  local start = floorPts > 0 ? floorPts : 0;
  local count = shape.len();
  for (local i = 0; i < count; i++) {
    local tier = shape[i];
    if (tier[2] <= period && tier[3] > start) start = tier[3];
  }
  // Meme ordre arithmetique que OpexRailServiceRatingPass. Seul le
  // premier palier gagne les pas a quai, les autres gardent leur duree.
  local x = start.tofloat();
  local area = 0.0;
  for (local i = 0; i < count; i++) {
    local tier = shape[i];
    local k = tier[0];
    if (i == 0) k += stay;
    local goal = tier[1];
    local gap = goal - x;
    local reach = (gap < 0 ? -gap : gap) / slew;
    if (reach >= k) {
      local y = x + (gap < 0 ? -slew : slew) * k;
      area += (x + y) * k / 2;
      x = y;
    } else {
      area += (x + goal) * reach / 2 + goal * (k - reach);
      x = goal.tofloat();
    }
  }
  local mean = area / period;
  local ramp = (shape[0][1] - start).tofloat() / slew;
  if (ramp > stay) ramp = stay;
  local atQuay = start * stay + slew * ramp * (stay - ramp / 2.0);
  return [mean, (mean * period - atQuay) / away, start];
}

// Perte de stock du jeu (station_cmd.cpp:4081) : sous cette note, puis au-dela de ce stock par destination.
RAIL_SERVICE_RATING_LOSS_RATING <- 64;
RAIL_SERVICE_RATING_LOSS_WAITING <- 100;

/* station_cmd.cpp:4020,4081-4097. Une destination, stock moyen par
 * destination = stock / 2. Esperance des tirages uniformes, a la note
 * moyenne hors quai. Approximation : stock croissant lineairement entre
 * passages, donc seule la fin de l'absence depasse les seuils de perte. */
function OpexJeuCycleStock(supply, away, rating)
{
  local stock = supply * (rating + 1);
  if (rating < 128) {
    stock -= away * 2.5 * (128 - rating) / 128;
    if (stock <= 0) return 0.0;
    local threshold = 2 * RAIL_SERVICE_RATING_LOSS_WAITING;
    if (rating <= RAIL_SERVICE_RATING_LOSS_RATING && stock > threshold) {
      local loss = 4.5 * (1.0 - threshold.tofloat() / stock);
      if (stock > 2 * threshold) loss += (16.5 - 4.5) * (1.0 - 2.0 * threshold / stock);
      stock -= away * loss;
      if (stock < 0) return 0.0;
    }
  }
  return stock;
}

function OpexJeuCycle(prod, cap, absentDays, speed, age, statue)
{
  return OpexJeuCycleRated(prod, cap, absentDays, speed, OpexRailServiceRatingAgePoints(age), statue, 0.0);
}

function OpexJeuCycleRated(prod, cap, absentDays, speed, agePoints, statue, loadDays)
{
  if (prod <= 0 || cap <= 0 || absentDays <= 0)
    return { monthly = 0.0, rating = 0.0, wait = 0.0 };
  local step = RAIL_SERVICE_RATING_STEP_DAYS;
  local month = RAIL_SERVICE_RATING_MONTH_DAYS;
  local limit = RAIL_SERVICE_RATING_MAX;
  local slew = RAIL_SERVICE_RATING_SLEW;
  local away = (absentDays / step + 0.5).tointeger();
  if (away < 1) away = 1;
  // station_cmd.cpp:4631, note + 1 sur 256. Borne du stock d'un cycle
  // par la production pendant l'absence et le chargement d'une rame.
  local produced = prod * step / month;
  local peak = produced * away;
  if (peak > cap) peak = cap;
  local fixed = OpexRailServiceRatingSpeedPoints(speed.tointeger())
      + agePoints + OpexRailServiceRatingStockPoints(peak / 4.0) + statue;
  local top = fixed + RAIL_SERVICE_RATING_TIER_POINTS[0];
  local shift = fixed >= 0 && top <= limit ? fixed : 0;
  if (top > limit) top = limit;
  local floorPts = fixed - shift;
  // Au-dela de 255 pas sans prise, le moteur peut effacer la note
  // (station_cmd.cpp:3997). Ne pas etendre la table pour ces cas.
  local row = {};
  if (away <= limit) {
    local key = floorPts * (limit + 1) + away;
    if (key in OpexJeuCycleTable) row = OpexJeuCycleTable[key];
    else OpexJeuCycleTable[key] <- row;
  }
  // Apres ceil(255/2) pas a quai, toute note a atteint sa cible :
  // les pas suivants se traitent en bloc, meme avec une offre infime.
  local high = (limit + slew - 1) / slew;
  local minimum = (loadDays / step + 0.5).tointeger();
  local stay = minimum < high ? minimum : high;
  local low = stay;
  local rate = produced / (limit + 1);
  local supply = rate * away;
  local stock = 0.0, mean = 0.0, start = 0.0;
  local transition = null;
  local shape = null;
  while (true) {
    if (!(stay in row)) {
      if (shape == null) {
        // La cle compacte peut etre fractionnaire. Verifier les deux
        // arguments avant de reprendre les paliers d'un appel precedent.
        if (!("shape" in row) || row.away != away || row.floorPts != floorPts) {
          row.shape <- OpexJeuCycleShape(away, floorPts);
          row.away <- away;
          row.floorPts <- floorPts;
        }
        shape = row.shape;
      }
      row[stay] <- OpexJeuCycleTransition(away, stay, floorPts, shape);
    }
    transition = row[stay];
    mean = transition[0] + shift;
    local off = transition[1] + shift;
    stock = OpexJeuCycleStock(supply, away, off);
    local units = stock + rate * ((mean + 1) * (away + stay) - (off + 1) * away);
    if (stay == high && (units < cap || minimum > high)) {
      local extra = (cap - units) / (rate * (top + 1));
      if (extra < minimum - stay) extra = minimum - stay;
      mean += (top - mean) * extra / (away + stay + extra);
      stay += extra;
      break;
    }
    if (units >= cap) {
      if (stay == minimum || stay == low + 1) break;
      high = stay;
    } else {
      low = stay;
    }
    stay = (low + high + 1) / 2;
  }
  local period = away + stay;
  local monthly = cap * month / (period * step);
  if (monthly > prod) monthly = prod.tofloat();
  local physical = cap * month / (absentDays + loadDays);
  if (monthly > physical) monthly = physical;
  // Integral of time on board. The stock at arrival waits the whole
  // loading period. Later arrivals follow a linear ramp then a plateau.
  local wait = 0.0;
  if (stay > 0) {
    start = transition[2] + shift;
    local ramp = (top - start).tofloat() / slew;
    if (ramp > stay) ramp = stay;
    local end = start + 1 + ramp * slew;
    local area = end * stay - slew * ramp * ramp / 2.0;
    local moment = end * stay * stay / 2.0 - slew * ramp * ramp * ramp / 6.0;
    if (stock > cap) stock = cap;
    wait = step * (stay - (1.0 - stock / cap) * moment / area);
  }
  return { monthly = monthly, rating = mean * 100.0 / limit, wait = wait };
}
