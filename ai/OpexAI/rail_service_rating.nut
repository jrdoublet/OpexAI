// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_service_rating : bits 1 et 2 de l'ancien masque (defaut 3 depuis le 17/12),
 * figes le 20/12 au retrait du reglage (lot 15) ; bits 4 et 8, non retenus, retires.
 *
 * Note de gare PREVUE pour un service donne, tiree de
 * la formule du moteur (OpenTTD 15.3, src/station_cmd.cpp UpdateStationRating,
 * lignes 3973-4134), et l'OFFRE qui en decoule (production de la zone x note,
 * partagee comme MoveGoodsToStation, lignes 4599-4682). Le bit 1 projette
 * une variation depuis la note lue et le captage initial de la ligne.
 *
 * Constat du 16/12 (docs/journaux/rail_service_rating_20261216.md) : nos rames
 * voyageurs chargent a plein aux DEUX bouts. Le terme de ramassage vaut 130
 * tant qu'une rame charge a quai (economy.cpp:1771-1773 remet
 * time_since_pickup a zero a chaque pas de chargement) et retombe par paliers
 * apres son depart. La note suit sa cible de 2 points par pas de 2,5 jours :
 * a long terme elle depend de la PART DU TEMPS ou une rame est a quai, pas du
 * seul intervalle. Sous 64/255 le moteur efface le stock au-dela de 100 par
 * destination (station_cmd.cpp:4081-4086) : la demande n'apparait jamais dans
 * le stock, le critere de stock dit "unsaturated", la note reste au plancher.
 *
 * Bits :
 *  1 : densification. Une ligne voyageurs que le critere de stock juge
 *      "unsaturated" est rejugee sur le debit prevu a n puis n+1 rames.
 *  2 : relances, reserve et somme engagee. Un essai d'evitement echoue ne
 *      redevient eligible que sur un fait nouveau (caisse, rame a quai, voie
 *      degagee, case ou terrain change) ; la reserve de 50 000 devient
 *      l'entretien de la ligne sur un cycle ; de l'ouverture a l'achat, le
 *      devis de la rame reste hors de portee des autres chantiers.
 *
 * Etat : champs entiers de ligne railRsrWhy, railRsrNeed, railRsrFails,
 * railRsrQuote, railRsrCash, railRsrMark et railRsrCount (bit 2), sauvegardes
 * avec la ligne. La somme engagee se relit sur la transaction V284. Tout le
 * reste est recalculable. Le bit 1 n'ecrit aucun etat durable. */

/* --- Formule du moteur ------------------------------------------------------- */

RSR_STEP_TICKS <- 185;   // STATION_RATING_TICKS, timer_game_tick.h:78
RSR_DAY_TICKS <- 74;     // DAY_TICKS, timer_game_tick.h:75
RSR_STEP_DAYS <- RSR_STEP_TICKS.tofloat() / RSR_DAY_TICKS;
RSR_SLEW <- 2;           // station_cmd.cpp:4077 : Clamp(rating - or_, -2, 2)
RSR_STATUE <- 26;        // station_cmd.cpp:4066
RSR_MAX <- 255;          // MAX_STATION_RATING ; MoveGoodsToStation divise par 256
RSR_MONTH_DAYS <- 365.25 / 12;  // meme mois moyen que rail_densify.nut (30,4375)
RSR_LOSS_RATING <- 64;   // station_cmd.cpp:4081 : sous cette note, le stock est efface
RSR_LOSS_WAITING <- 100; // station_cmd.cpp:4081 : au-dela de ce stock par destination

/* station_cmd.cpp:4051-4056 : time_since_pickup en pas de 185 ticks. */
function OpexRsrPickupPoints(steps)
{
  local points = 0;
  if (steps <= 21) points += 25;
  if (steps <= 12) points += 25;
  if (steps <= 6) points += 45;
  if (steps <= 3) points += 35;
  return points;
}

/* station_cmd.cpp:4058-4063 : max_waiting_cargo est le stock par destination,
 * soit la moitie du stock de la gare en distribution manuelle (ligne 4020). */
function OpexRsrStockPoints(waitingAvg)
{
  local points = -90;
  if (waitingAvg <= 1500) points += 55;
  if (waitingAvg <= 1000) points += 35;
  if (waitingAvg <= 600) points += 10;
  if (waitingAvg <= 300) points += 20;
  if (waitingAvg <= 100) points += 10;
  return points;
}

/* station_cmd.cpp:4048-4049 ; economy.cpp:1761 borne last_speed a un octet. */
function OpexRsrSpeedPoints(speed)
{
  if (speed > 255) speed = 255;
  local over = speed - 85;
  return over >= 0 ? over >> 2 : 0;
}

/* station_cmd.cpp:4068-4071 : age en annees de la derniere rame chargee. */
function OpexRsrAgePoints(years)
{
  local points = 0;
  if (years < 3) points += 10;
  if (years < 2) points += 10;
  if (years < 1) points += 13;
  return points;
}

/* Paliers de ramassage apres le depart d'une rame : durees en pas, puis points.
 * Tout vient de OpexRsrPickupPoints ; le dernier palier (0 point) n'a pas de fin. */
RSR_TIER_END <- [3, 6, 12, 21];
RSR_TIER_STEPS <- [];
RSR_TIER_POINTS <- [];
for (local i = 0; i < RSR_TIER_END.len(); i++) {
  RSR_TIER_STEPS.append((RSR_TIER_END[i] - (i > 0 ? RSR_TIER_END[i - 1] : 0)).tofloat());
  RSR_TIER_POINTS.append(OpexRsrPickupPoints(RSR_TIER_END[i]));
}
RSR_TIER_POINTS.append(OpexRsrPickupPoints(RSR_TIER_END[RSR_TIER_END.len() - 1] + 1));

/* Une periode du suiveur du moteur, en pas de note. Une rame charge a quai
 * pendant `present` pas (cible = socle + 130), puis la cible descend les
 * paliers jusqu'a l'arrivee suivante, `period` pas apres la precedente. La
 * note part de `start` et avance de RSR_SLEW par pas vers la cible.
 * Rend [note en fin de periode, note moyenne sur la periode]. */
function OpexRsrPass(floorPts, present, period, start)
{
  local x = start.tofloat();
  local area = 0.0;
  local left = period.tofloat();
  local last = RSR_TIER_STEPS.len();
  for (local i = 0; i <= last && left > 0; i++) {
    local k = i == 0 ? present + RSR_TIER_STEPS[0] : (i < last ? RSR_TIER_STEPS[i] : left);
    if (k > left) k = left;
    left -= k;
    local goal = floorPts + RSR_TIER_POINTS[i];
    if (goal > RSR_MAX) goal = RSR_MAX;
    if (goal < 0) goal = 0;
    local gap = goal - x;
    local reach = (gap < 0 ? -gap : gap) / RSR_SLEW;
    if (reach >= k) {
      local y = x + (gap < 0 ? -RSR_SLEW : RSR_SLEW) * k;
      area += (x + y) * k / 2;
      x = y;
    } else {
      area += (x + goal) * reach / 2 + goal * (k - reach);
      x = goal.tofloat();
    }
  }
  return [x, area / period];
}

/* Note moyenne (0..255) du cycle limite. Chaque segment est croissant et
 * 1-lipschitzien en `start` : la derive d'une periode decroit avec la note de
 * depart. Quelques periodes suffisent des qu'un segment atteint sa cible ;
 * sinon une dichotomie sur la note de depart, a un point de note pres. */
function OpexRsrCycle(floorPts, present, period)
{
  local low = floorPts < 0 ? 0.0 : (floorPts > RSR_MAX ? RSR_MAX : floorPts).tofloat();
  local high = floorPts + RSR_TIER_POINTS[0];
  high = high < 0 ? 0.0 : (high > RSR_MAX ? RSR_MAX : high).tofloat();
  if (period <= 0 || present >= period) return high;
  local x = low;
  local out = null;
  for (local i = 0; i < RSR_TIER_POINTS.len(); i++) {
    out = OpexRsrPass(floorPts, present, period, x);
    local moved = out[0] - x;
    x = out[0];
    if (moved < 1 && moved > -1) return out[1];
  }
  while (high - low > 1) {
    local mid = (low + high) / 2;
    if (OpexRsrPass(floorPts, present, period, mid)[0] > mid) low = mid;
    else high = mid;
  }
  return OpexRsrPass(floorPts, present, period, (low + high) / 2)[1];
}

/* MoveGoodsToStation pour une maison vue par notre gare (note `rating`), une
 * autre de nos gares (`own`, 0 sans) et une compagnie adverse (`rival`, 0
 * sans) : part de la production recue par notre gare, en 1/256.
 * station_cmd.cpp:4631 (gare seule) et 4653-4660 (partage). */
function OpexRsrShare(rating, own, rival)
{
  if (rating <= 0) return 0.0;
  local mine = rating > own ? rating : own;          // company_best
  local all = mine > rival ? mine : rival;           // best_rating
  return (all + 1.0) * mine * rating / ((mine + rival) * (rating + own));
}

/* --- Zone d'une gare ---------------------------------------------------------- */

RSR_CACHE <- { month = -1, zones = {}, towns = null, lost = {}, lostAt = {} };
RSR_PLANNED <- {};   // note prevue par socle puis par cycle en pas : fonction pure, jamais perimee
RSR_PAX <- { speed = 0, effective = 0.0 };   // dernier service voyageurs evalue (bit 8)
RSR_LAST <- null;                           // dernier refus de OpexV284DensifyBegin (bit 2)

function OpexRsrCache()
{
  local now = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now);
  local cache = RSR_CACHE;
  if (cache.month != month) {
    cache.month = month;
    cache.zones = {};
    cache.towns = null;
    cache.lost = {};
    cache.lostAt = {};
  }
  return cache;
}

/* Boite de captage : tuiles de la gare elargies du plus grand rayon de ses
 * parties (station.modified_catchment : rayon par type). [x0, y0, x1, y1]. */
function OpexRsrCatchment(station)
{
  local x0 = -1, y0 = 0, x1 = 0, y1 = 0, radius = 0;
  foreach (tile, _ in AITileList_StationType(station, AIStation.STATION_ANY)) {
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    if (x0 < 0) { x0 = x; x1 = x; y0 = y; y1 = y; }
    if (x < x0) x0 = x;
    if (x > x1) x1 = x;
    if (y < y0) y0 = y;
    if (y > y1) y1 = y;
    local r = OpexV216StationRadius(tile);
    if (r > radius) radius = r;
  }
  if (x0 < 0) return null;
  local box = [x0 - radius, y0 - radius, x1 + radius, y1 + radius];
  if (box[0] < 1) box[0] = 1;
  if (box[1] < 1) box[1] = 1;
  if (box[2] > AIMap.GetMapSizeX() - 2) box[2] = AIMap.GetMapSizeX() - 2;
  if (box[3] > AIMap.GetMapSizeY() - 2) box[3] = AIMap.GetMapSizeY() - 2;
  return box;
}

/* Tuiles productrices d'un rectangle (AITile.GetCargoProduction compte des
 * producteurs, pas des unites). */
function OpexRsrProducers(box, cargo)
{
  if (box == null || box[2] < box[0] || box[3] < box[1]) return 0;
  local count = AITile.GetCargoProduction(AIMap.GetTileIndex(box[0], box[1]), cargo,
      box[2] - box[0] + 1, box[3] - box[1] + 1, 0);
  return count > 0 ? count : 0;
}

function OpexRsrOverlap(a, b)
{
  if (a == null || b == null) return null;
  local box = [a[0] > b[0] ? a[0] : b[0], a[1] > b[1] ? a[1] : b[1],
               a[2] < b[2] ? a[2] : b[2], a[3] < b[3] ? a[3] : b[3]];
  return (box[2] < box[0] || box[3] < box[1]) ? null : box;
}

/* Nos gares rangees par ville de rattachement, une fois par mois. */
function OpexRsrTownStations(cache, town)
{
  if (cache.towns == null) {
    cache.towns = {};
    foreach (station, _ in AIStationList(AIStation.STATION_ANY)) {
      local home = AIStation.GetNearestTown(station);
      if (!(home in cache.towns)) cache.towns[home] <- [];
      cache.towns[home].append(station);
    }
  }
  return (town in cache.towns) ? cache.towns[town] : [];
}

/* Gares adverses autour d'une zone : meme lecture et meme duree de vie que
 * V216 (un trimestre civil), dans une table propre pour ne pas forcer la
 * reconstruction mensuelle de la couverture de V216. */
RSR_ADV <- { quarter = -1, adv = {} };

function OpexRsrAdversaries(center, radius)
{
  local now = AIDate.GetCurrentDate();
  local quarter = (AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1) / 3;
  if (RSR_ADV.quarter != quarter) {
    RSR_ADV.quarter = quarter;
    RSR_ADV.adv = {};
  }
  return OpexV216AdvAround(RSR_ADV, center, radius);
}

/* Zone d'une gare pour un cargo de ville : production mensuelle a 100 % par
 * tuile productrice (production de la ville / nombre de maisons), tuiles
 * productrices captees, et groupes de tuiles partagees [tuiles, note de notre
 * autre gare, note adverse]. La note adverse est illisible par l'API : comme
 * V216, elle est supposee egale a la note actuelle de notre gare. */
function OpexRsrZone(station, cargo)
{
  local cache = OpexRsrCache();
  local key = station + "/" + cargo;
  if (key in cache.zones) return cache.zones[key];
  local zone = null;
  local town = AIStation.GetNearestTown(station);
  local box = OpexRsrCatchment(station);
  local houses = AITown.IsValidTown(town) ? AITown.GetHouseCount(town) : 0;
  local produced = houses > 0 ? AITown.GetLastMonthProduction(town, cargo) : 0;
  local tiles = OpexRsrProducers(box, cargo);
  /* Une maison de plusieurs tuiles compte plusieurs producteurs : la zone ne
   * produit jamais plus que la ville. */
  if (tiles > houses) tiles = houses;
  if (houses > 0 && produced > 0 && tiles > 0) {
    local rating = AIStation.HasCargoRating(station, cargo)
        ? AIStation.GetCargoRating(station, cargo) * RSR_MAX / 100.0 : 0.0;
    zone = { perTile = produced.tofloat() / houses, tiles = tiles, free = tiles, groups = [],
             statue = AITown.HasStatue(town), rating = rating };
    local others = OpexRsrTownStations(cache, town);
    for (local i = 0; i < others.len(); i++) {
      local other = others[i];
      if (other == station || !AIStation.HasCargoRating(other, cargo)) continue;
      local shared = OpexRsrProducers(OpexRsrOverlap(box, OpexRsrCatchment(other)), cargo);
      if (shared <= 0) continue;
      zone.groups.append([shared, AIStation.GetCargoRating(other, cargo) * RSR_MAX / 100.0, 0.0]);
      zone.free -= shared;
    }
    local span = box[2] - box[0] > box[3] - box[1] ? box[2] - box[0] : box[3] - box[1];
    local center = AIMap.GetTileIndex((box[0] + box[2]) / 2, (box[1] + box[3]) / 2);
    local rivals = 0;
    foreach (tile, _ in OpexRsrAdversaries(center, (span + 1) / 2)) {
      local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
      if (x < box[0] || x > box[2] || y < box[1] || y > box[3]) continue;
      if (AITile.GetCargoProduction(tile, cargo, 1, 1, 0) > 0) rivals++;
    }
    if (rivals > zone.free) rivals = zone.free > 0 ? zone.free : 0;
    if (rivals > 0) {
      zone.groups.append([rivals, 0.0, rating]);
      zone.free -= rivals;
    }
    if (zone.free < 0) zone.free = 0;
  }
  cache.zones[key] <- zone;
  return zone;
}

/* Offre mensuelle de la gare a la note `rating` (0..255). */
function OpexRsrSupply(zone, rating)
{
  local units = zone.free * (rating + 1.0);
  for (local i = 0; i < zone.groups.len(); i++) {
    local group = zone.groups[i];
    units += group[0] * OpexRsrShare(rating, group[1], group[2]);
  }
  return zone.perTile * units / (RSR_MAX + 1.0);
}

/* --- Debit a plein chargement pour le devis de voiture (bit 4) ---------------- */

/* Note moyenne d'un bout : socle (vitesse, age, statue) + stock + ramassage.
 * Entre deux departs le stock monte de zero a la part de la rame qui n'est
 * pas chargee a quai ; le moteur note la moitie du stock (une destination). */
function OpexRsrEndRating(end, present, period, cap)
{
  local absent = period > 0 ? 1.0 - present / period : 0.0;
  if (absent < 0) absent = 0.0;
  local floorPts = end.fixed + OpexRsrStockPoints(cap * absent / 2 / 2);
  return OpexRsrCycle(floorPts, present, period);
}

/* Les deux bouts peuvent-ils fournir `flow` voyageurs par jour et par sens a
 * `trains` rames de `cap` places ? Un depart tous les cap / flow jours ; le
 * temps qui reste au cycle hors trajet (`travel` jours) est de l'attente a
 * quai. La rame attend au bout qui manque d'offre : il recoit toute
 * l'attente, ou la moitie si les deux bouts manquent. */
function OpexRsrFeasible(ends, trains, cap, travel, flow)
{
  local headway = cap / flow;
  local slack = trains * headway - travel;
  if (slack < 0) slack = 0.0;
  local period = headway / RSR_STEP_DAYS;
  local need = flow * RSR_MONTH_DAYS;
  local short = 0;
  local lacking = [];
  for (local i = 0; i < ends.len(); i++) {
    local missing = OpexRsrSupply(ends[i].zone, OpexRsrEndRating(ends[i], 0.0, period, cap)) < need;
    lacking.append(missing);
    if (missing) short++;
  }
  if (short == 0) return true;
  if (slack <= 0) return false;   // aucune attente a donner : memes notes, meme manque
  local wait = slack / short;
  if (wait > headway) wait = headway;
  for (local i = 0; i < ends.len(); i++) {
    if (lacking[i] && OpexRsrSupply(ends[i].zone,
        OpexRsrEndRating(ends[i], wait / RSR_STEP_DAYS, period, cap)) < need) return false;
  }
  return true;
}

/* Resolution numerique du debit : 2^-6 de la capacite, sous la quantification
 * d'une voiture sur une rame de max_train_length (7 tuiles, 13 voitures). */
RSR_FLOW_BITS <- 6;

/* Debit soutenable par jour et par sens : [debit, 1 si la capacite borne]. */
function OpexRsrSolve(ends, trains, cap, travel, boundOnly = false)
{
  if (trains < 1 || cap <= 0 || travel <= 0) return [0.0, 0];
  local top = trains * cap / travel.tofloat();
  if (OpexRsrFeasible(ends, trains, cap, travel, top)) return [top, 1];
  // Le devis des voitures hors journal ne lit que le drapeau de saturation.
  if (boundOnly) return [0.0, 0];
  local low = 0.0, high = top;
  for (local i = 0; i < RSR_FLOW_BITS; i++) {
    local mid = (low + high) / 2;
    if (OpexRsrFeasible(ends, trains, cap, travel, mid)) low = mid;
    else high = mid;
  }
  return [low, 0];
}

/* Vitesse retenue par le moteur pour la note : la plus basse de la rame. */
function OpexRsrTrainSpeed(vehicle)
{
  local speed = 0;
  local count = AIVehicle.GetNumWagons(vehicle);
  for (local i = 0; i < count; i++) {
    local limit = AIEngine.GetMaxSpeed(AIVehicle.GetWagonEngineType(vehicle, i));
    if (limit > 0 && (speed == 0 || limit < speed)) speed = limit;
  }
  return speed;
}

/* Les deux bouts d'une ligne avec `added` rames neuves en plus : la derniere
 * rame chargee fixe l'age (economy.cpp:1762), d'ou la moyenne des points. */
function OpexRsrEnds(line, live, added)
{
  local now = AIDate.GetCurrentDate();
  local age = added * OpexRsrAgePoints(0);
  foreach (v in live)
    age += OpexRsrAgePoints(AIDate.GetYear(now) - AIDate.GetYear(now - AIVehicle.GetAge(v)));
  local fixed = OpexRsrSpeedPoints(OpexRsrTrainSpeed(live[0])) + age.tofloat() / (live.len() + added);
  local ends = [];
  foreach (tile in [line.stationA, line.stationB]) {
    local station = AIStation.GetStationID(tile);
    if (!AIStation.IsValidStation(station)) return null;
    local zone = OpexRsrZone(station, line.cargo);
    if (zone == null) return null;
    ends.append({ zone = zone, fixed = fixed + (zone.statue ? RSR_STATUE : 0) });
  }
  return ends;
}

/* Trajet simple et cycle d'une rame, meme lecture que OpexRailDensifyPaxEval :
 * deux trajets et son forfait de sejour de 10 jours, 60 jours sans prediction. */
RSR_DWELL_DAYS <- 10.0;

function OpexRsrOneWayDays(line)
{
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0)
    return line.predOneWayDays.tofloat();
  if (("effectiveSpeed" in line) && line.effectiveSpeed != null && line.effectiveSpeed > 0
      && ("distance" in line)) return line.distance.tofloat() / (0.036 * line.effectiveSpeed);
  return 0.0;
}

function OpexRsrCycleDays(line)
{
  local oneWay = OpexRsrOneWayDays(line);
  return oneWay > 0 ? 2.0 * oneWay + RSR_DWELL_DAYS : 60.0;
}

/* --- Bit 1 : densification sur le debit prevu ------------------------------------ */

/* Moyenne de la CIBLE de ramassage pendant un intervalle entre passages.
 * Le sejour du cycle de reference est partage entre les deux arrets. Ensuite
 * chaque palier du moteur contribue pendant sa seule duree dans l'intervalle.
 * Pas de credit pour le reste du cycle : ni un signal ni le plein du courrier
 * ne garantissent un chargement de voyageurs (OF_FULL_LOAD_ANY). */
function OpexRsrMeanPickup(headway)
{
  local left = headway / RSR_STEP_DAYS;
  local area = 0.0;
  local steps = RSR_TIER_STEPS, points = RSR_TIER_POINTS;
  for (local i = 0; i < steps.len() && left > 0; i++) {
    local duration = steps[i];
    if (i == 0) duration += RSR_DWELL_DAYS / (2 * RSR_STEP_DAYS);
    if (duration > left) duration = left;
    area += duration * points[i];
    left -= duration;
  }
  return area * RSR_STEP_DAYS / headway;
}

/* Ecart en points de pourcentage. La note lue contient deja l'effet du
 * stock, des attentes, de la vitesse, des statues et du suivi a +/-2. On
 * approxime sa variation par celle de la cible moyenne, a stock et vitesse
 * constants. La nouvelle rame contribue a une prise sur n+1. */
function OpexRsrRatingGain(headway, nextHeadway, ageSum, n)
{
  local ageGain = (OpexRsrAgePoints(0) - ageSum.tofloat() / n) / (n + 1);
  return (OpexRsrMeanPickup(nextHeadway) - OpexRsrMeanPickup(headway) + ageGain) * 100 / RSR_MAX;
}

/* line.monthly : offre des DEUX villes corrigee a l'ouverture par V216a
 * (candidates.nut, task_rail.nut). Conserver ce volume total et le ventiler
 * au prorata des productions courantes. Ni nouveau balayage adverse ni
 * deuxieme application du facteur de captage. Le bout faible limite le debit
 * des rames pleines. Toutes les valeurs de debit sont mensuelles et par sens. */
function OpexRsrLineModel(line, live, ev, stationA, effNow, effNext)
{
  if (!("monthly" in line) || line.monthly == null || line.monthly <= 0 || ev.rNow <= 0) return null;
  local cargo = line.cargo;
  local stationB = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(stationB) || !AIStation.HasCargoRating(stationB, cargo)) return null;
  local rB = AIStation.GetCargoRating(stationB, cargo);
  if (rB <= 0) return null;
  local a = AIStation.GetNearestTown(stationA), b = AIStation.GetNearestTown(stationB);
  if (!AITown.IsValidTown(a) || !AITown.IsValidTown(b)) return null;
  local prodA = AITown.GetLastMonthProduction(a, cargo), prodB = AITown.GetLastMonthProduction(b, cargo);
  if (prodA <= 0 || prodB <= 0) return null;
  local share = line.monthly.tofloat() / (prodA + prodB);
  if (share > 1.0) share = 1.0;
  local zoneA = prodA * share, zoneB = prodB * share;

  local now = AIDate.GetCurrentDate(), year = AIDate.GetYear(now);
  local age = 0;
  foreach (v in live) {
    local days = AIVehicle.GetAge(v);
    if (days < 0) return null;
    age += OpexRsrAgePoints(year - AIDate.GetYear(now - days));
  }
  local n = ev.n;
  local delta = OpexRsrRatingGain(ev.cycle / (n * effNow), ev.cycle / ((n + 1) * effNext), age, n);
  local nextA = ev.rNow + delta, nextB = rB + delta;
  if (nextA > 100) nextA = 100.0;
  if (nextB > 100) nextB = 100.0;
  local scale = RSR_MAX / 100.0;
  local units = RSR_MAX + 1.0;
  local supplyA = zoneA * (ev.rNow * scale + 1) / units;
  local supplyB = zoneB * (rB * scale + 1) / units;
  local moreA = zoneA * (nextA * scale + 1) / units;
  local moreB = zoneB * (nextB * scale + 1) / units;
  local supply = supplyA < supplyB ? supplyA : supplyB;
  local more = moreA < moreB ? moreA : moreB;
  local cap = ev.capNow / 2.0, capNext = ev.capNext / 2.0;
  local current = supply < cap ? supply : cap;
  // Le gain relatif ne doit pas depasser celui qui a servi au prefiltre.
  local bound = supply >= cap;
  local limit = bound ? capNext : current * capNext / cap;
  return { now = current, next = more < limit ? more : limit, bound = bound,
           boundNext = bound && more >= capNext, zone = zoneA, rNext = nextA, rB = rB, nextB = nextB };
}

/* Au devis reel, garder la plus petite des deux hausses (offre, voie).
 * L'original retire aussi les flottants du plan avant sauvegarde. */
function OpexRsrExtendGain(line, ev, plan)
{
  if (!("rsrGain" in ev)) return OpexRsrExtendBase(line, ev, plan);
  local carried = ev.carriedNow;
  OpexRsrExtendBase(line, ev, plan);
  if (ev.capNow <= 0) return;
  local trackGain = ev.extra / ev.capNow;
  if (carried < ev.capNow) ev.capNow = carried;
  ev.carriedNow = ev.capNow;
  OpexRailDensifyPaxGain(line, ev, trackGain < ev.rsrGain ? trackGain : ev.rsrGain);
}

/* Reserve derivee (bit 2) : entretien de la ligne et de la rame neuve pendant
 * un cycle, delai avant la premiere recette de la rame (train_cmd.cpp debite
 * l'entretien au prorata des jours, OpexV284RunningReserve). */
function OpexRsrReserve(line)
{
  local annual = OpexV284LineAnnual(line);
  local trains = OpexRailLoopLiveVehicles(line).len();
  if (trains > 0) annual += annual / trains;
  return OpexV284RunningReserve(annual, OpexRsrCycleDays(line).tointeger());
}

/* Remplace OpexRailDensifyPaxEval. Le critere de stock reste suffisant ; quand
 * il dit "unsaturated", le debit prevu a n et n + 1 rames decide. Le revenu
 * suit le revenu realise de la ligne, comme pour une ligne saturee.
 * Le modele coute des opcodes : il ne tourne que si la rame peut se payer au
 * gain maximal (ligne bornee par sa capacite, le gain du critere d'origine)
 * et si la caisse couvre le forfait. */
function OpexRsrPaxEval(line, live, waitingA)
{
  local ev = OpexRsrPaxEvalBase(line, live, waitingA);
  if (ev.reason == "unsaturated"
      && ("lastRevenue" in line) && line.lastRevenue > 0) {
    local n = ev.n;
    local effNow = OpexRailDensifyEfficiency("siding", n);
    local effNext = OpexRailDensifyEfficiency("siding", n + 1);
    local top = (n + 1) * effNext / (n * effNow) - 1.0;
    ev.oneWay <- OpexRsrOneWayDays(line);
    if (ev.oneWay > 0) ev.cycle = 2.0 * ev.oneWay + RSR_DWELL_DAYS;
    ev.q1 = ev.trainCap * 2 * RSR_MONTH_DAYS / ev.cycle;
    ev.capNow = ev.q1 * n * effNow;
    ev.carriedNow = ev.capNow;
    OpexRailDensifyPaxGain(line, ev, top);
    local stationA = AIStation.GetStationID(line.stationA);
    ev.rNow = AIStation.HasCargoRating(stationA, line.cargo) ? AIStation.GetCargoRating(stationA, line.cargo) : 0;
    ev.rNext = ev.rNow.tofloat();
    ev.running = AIVehicle.GetRunningCost(live[0]);
    ev.train = OpexRailLoopTrainPrice(live[0]);
    ev.infra = OpexRailDensifySidingInfra(line);
    /* Depuis le nettoyage du 16/12, aucune offre hors de portee de caisse
     * ne peut retenir l'air. La reserve reste au selecteur et au bit 2. */
    if (!OpexRailDensifyPays(ev)) ev.reason = "payback";
    else if (ev.capex > ::OpexAvailableCapital()) ev.reason = "cash";
    else {
      local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
      local model = OpexRsrLineModel(line, live, ev, stationA, effNow, effNext);
      if (model != null) {
        ev.rNext = model.rNext;
        ev.production = model.zone.tointeger();
        ev.capNow = model.now * 2;
        ev.carriedNow = ev.capNow;
        local gain = model.boundNext ? top : model.next / model.now - 1.0;
        if (gain > top) gain = top;
        OpexRailDensifyPaxGain(line, ev, gain);
        if (gain > 0) {
          ev.rsrGain <- gain;
          ev.reason = OpexRailDensifyPays(ev) ? "" : "payback";
        }
      }
      if (DECISION_LOG) {
        local ops = OpexOpsMeasureEnd(mark);
        OpexRailDensifyLog(line, "rsr_model", "n=" + n + " cap=" + ev.trainCap
            + " zone=" + ev.production
            + " now=" + (model != null ? model.now.tointeger() + "/" + (model.bound ? 1 : 0) : "none")
            + " next=" + (model != null ? model.next.tointeger() + "/" + (model.boundNext ? 1 : 0) : "none")
            + " anchor=read r_read=" + ev.rNow + " r_now=" + ev.rNow + " r_next=" + ev.rNext.tointeger()
            + " r_b=" + (model != null ? model.rB : -1) + " next_b=" + (model != null ? model.nextB.tointeger() : -1)
            + " cycle=" + ev.cycle + " reason=" + (ev.reason == "" ? "ok" : ev.reason) + " ops=" + ops);
      }
    }
  }
  if (ev.reason == ""
      && ev.capex + OpexRsrReserve(line) > OpexRsrFree(RSR_HOLD.owner)) ev.reason = "cash";
  return ev;
}

/* --- Bit 2 : reserve derivee, somme engagee et relances sur fait -------------------- */

RSR_WHY_CASH <- 1;     // railRsrNeed : capital libre exige
RSR_WHY_RAME <- 2;     // la rame choisie doit etre revue a quai, en service ; Mark : passes ou elle l'etait
RSR_WHY_PLACE <- 3;    // railRsrMark : empreinte de la case ou de la ligne refusee ; Need : case, ou date du releve
RSR_WHY_PAYBACK <- 4;  // railRsrNeed : revenu annuel de la ligne qui rentabilise l'offre refusee
RSR_WHY_TRAFFIC <- 5;  // railRsrNeed : attente de la transaction ; Mark passes vues, Count passes degagees
RSR_PLACE_TILE <- -2;  // railRsrCount : le traceur s'est arrete sur la case railRsrNeed
RSR_PLACE_BLIND <- -1; // railRsrCount : seule l'empreinte de la ligne compte (voie illisible, gain nul)
RSR_PACK <- 1024;      // base de rangement des empreintes, pas un seuil

/* Somme engagee par la transaction voyageurs ouverte. Rien n'est sauvegarde :
 * elle se relit sur owner._v284State.pending, que Load restaure et que le
 * succes, l'annulation et l'abandon de la ligne remettent a null.
 * quote : devis et reserve de la transaction `pending` ; amount : ce qui est
 * retenu aux autres chantiers en ce moment. */
RSR_HOLD <- { owner = null, pending = null, quote = 0, amount = 0, day = -1, crash = false };
/* Arret du traceur de l'extension pendant OpexV284DensifyBegin. */
RSR_TRACE <- { issue = "", tile = -1 };

/* La reserve fret est derivee. OpexRsrFunds et OpexRsrPaxEval couvrent les voyageurs. */
function OpexRsrSettings()
{
  OpexRsrSettingsBase();
  ::RAIL_FILL_RESERVE = 0;
}

/* Capital que les chantiers deja lances n'ont pas encore debite (recherche
 * rail, mise a niveau, allongement) : la somme que les dessertes respectent
 * deja, OpexCityFeederEngagedCapital, hors transaction V284. */
function OpexRsrOthers(owner)
{
  local all = OpexRsrEngagedBase(owner);
  local state = owner._v284State;
  if (all <= 0 || state == null || state.pending == null) return all;
  return all - OpexRsrEngagedBase({ _v284State = state });
}

/* Capital libre pour une rame voyageurs : la caisse entiere moins ce que les
 * autres chantiers ont engage. */
function OpexRsrFree(owner)
{
  local free = OpexRsrCapitalBase();
  if (owner != null) free -= OpexRsrOthers(owner);
  return free > 0 ? free : 0;
}

/* Ce que le depot exigera de la transaction `p` : le devis de l'ouverture et
 * la reserve (OpexRsrFunds). Sans devis garde, le prix de la rame que les
 * dessertes retiennent deja. 0 hors rame voyageurs sur capital. */
function OpexRsrHoldAmount(owner, p)
{
  if (!("densify" in p) || !p.densify || !("add" in p) || !p.add) return 0;
  local line = owner._findLineById(p.lineId);
  if (line == null || !("kind" in line) || line.kind != "pax") return 0;
  local quote = ("railRsrQuote" in line) ? line.railRsrQuote
      : OpexRsrEngagedBase({ _v284State = owner._v284State });
  return quote + OpexRsrReserve(line);
}

/* Un avion accidente attend son remplacement, qui passe par le portefeuille :
 * la somme retenue s'efface ce jour-la. Le remboursement de l'emprunt lit le
 * solde bancaire, il n'est jamais retenu. */
function OpexRsrCrashAwaited(owner)
{
  local lines = owner._lines;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (line != null && ("airCrash" in line) && line.airCrash.missing > 0
        && OpexAirCrashQuote(line, owner._catalog) != null) return true;
  }
  return false;
}

/* Somme a tenir hors de portee des autres chantiers, relue a l'ouverture et
 * a chaque pas de la transaction (OpexRsrTick) : le devis et la reserve tant
 * que la rame est en approche ou au depot, les phases que les dessertes
 * comptent. 0 des l'achat, l'annulation ou l'abandon de la ligne. */
function OpexRsrHeldNow(owner)
{
  local hold = RSR_HOLD;
  local state = owner._v284State;
  local p = state != null ? state.pending : null;
  if (p != hold.pending) {
    hold.pending = p;
    hold.quote = p != null ? OpexRsrHoldAmount(owner, p) : 0;
  }
  if (hold.quote <= 0 || (p.phase != "approach" && p.phase != "depot")) return 0;
  local day = AIDate.GetCurrentDate();
  if (day != hold.day) {
    hold.day = day;
    hold.crash = OpexRsrCrashAwaited(owner);
  }
  return hold.crash ? 0 : hold.quote;
}

/* Remplace OpexAvailableCapital : le capital des autres chantiers ne compte
 * pas la somme engagee. */
function OpexRsrCapital()
{
  local cash = OpexRsrCapitalBase();
  local held = RSR_HOLD.amount;
  if (held <= 0) return cash;
  return cash > held ? cash - held : 0;
}

/* Remplace OpexCityFeederEngagedCapital : la rame engagee est deja retiree du
 * capital, les dessertes ne la retranchent pas une seconde fois. */
function OpexRsrEngaged(owner)
{
  local all = OpexRsrEngagedBase(owner);
  if (all <= 0 || RSR_HOLD.amount <= 0) return all;
  return all - OpexRsrEngagedBase({ _v284State = owner._v284State });
}

/* Remplace OpexV284Tick. Pendant son propre pas, la transaction lit toute la
 * caisse ; apres lui, la somme retenue suit sa phase. Apres un Load, le
 * premier pas retrouve la transaction restauree, donc sa somme. */
function OpexRsrTick(owner)
{
  local hold = RSR_HOLD;
  hold.owner = owner;
  hold.amount = 0;
  OpexRsrTickBase(owner);
  hold.amount = OpexRsrHeldNow(owner);
}

/* Remplace OpexRailDensifyFunds pour les rames voyageurs sur capital. A
 * l'ouverture, le capital libre (caisse moins ce que les autres chantiers ont
 * engage) couvre le devis et la reserve. Au depot, la somme de la transaction
 * est retenue depuis l'ouverture : la caisse seule la couvre, le capital
 * engage par un autre chantier ne la lui dispute plus. */
function OpexRsrFunds(owner, line, cost)
{
  if (line == null || !("kind" in line) || line.kind != "pax")
    return OpexRsrFundsBase(owner, line, cost);
  local reserve = OpexRsrReserve(line);
  local cash = OpexRsrCapitalBase();
  local state = owner._v284State;
  local mine = state != null && state.pending != null && state.pending.lineId == line.lineId;
  local others = mine ? 0 : OpexRsrOthers(owner);
  local ok = cost >= 0 && cash - others >= cost + reserve;
  if (DECISION_LOG)
    OpexRailDensifyLog(line, "rsr_funds", "cash=" + cash + " others=" + others + " cost=" + cost
        + " reserve=" + reserve + " ok=" + (ok ? 1 : 0));
  return ok;
}

/* Une cause a surveiller. Les echecs se comptent par cause consecutive : la
 * cause precedente reste sur la ligne apres une relance. railRsrNeed arme. */
function OpexRsrArm(owner, line, why, need, mark, count, reason)
{
  local same = ("railRsrWhy" in line) && line.railRsrWhy == why && ("railRsrFails" in line);
  line.rawset("railRsrFails", same ? line.railRsrFails + 1 : 1);
  line.rawset("railRsrWhy", why);
  line.rawset("railRsrNeed", need);
  line.rawset("railRsrMark", mark);
  line.rawset("railRsrCount", count);
  OpexSaveProjectionDrop(owner, line);
  OpexRailDensifyLog(line, "rsr_arm", "why=" + why + " need=" + need + " mark=" + mark + " count=" + count
      + " fails=" + line.railRsrFails + " reason=" + reason);
}

/* Remplace OpexV284TraceStop : cause et case de l'arret du traceur de
 * l'extension (seul appel en mode mainAtSwitch du code d'origine). */
function OpexRsrTraceStop(line, mainAtSwitch, issue, tile)
{
  if (mainAtSwitch) {
    RSR_TRACE.issue = issue;
    RSR_TRACE.tile = tile;
  }
  return OpexRsrTraceStopBase(line, mainAtSwitch, issue, tile);
}

/* Etat de la case qui a arrete le traceur : voies, ouvrage, proprietaire. */
function OpexRsrTileSig(tile)
{
  local sig = AIRail.IsRailTile(tile) ? AIRail.GetRailTracks(tile) : 0;
  sig = sig * 2 + (AIBridge.IsBridgeTile(tile) ? 1 : 0);
  sig = sig * 2 + (AITunnel.IsTunnelTile(tile) ? 1 : 0);
  return sig * 2 + (AITile.GetOwner(tile) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF) ? 1 : 0);
}

/* Ce que la recherche de place lit de la ligne : nombre de rames, longueur
 * de la rame choisie, evitements deja poses. */
function OpexRsrLineSig(owner, line)
{
  local live = OpexRailLoopLiveVehicles(line);
  local state = owner._v284State;
  local plan = (state != null && (line.lineId in state.loops)) ? state.loops[line.lineId] : null;
  local spans = (plan != null && ("spans" in plan)) ? plan.spans.len() : 0;
  local length = live.len() > 0 ? AIVehicle.GetLength(live[0]) : 0;
  return (live.len() * RSR_PACK + length) * RSR_PACK + spans;
}

/* Voie principale, tracee comme OpexRailDensifyExtendPlan. null si illisible. */
function OpexRsrRoute(owner, line)
{
  local a = ("platformA" in line) ? line.platformA : null;
  local b = ("platformB" in line) ? line.platformB : null;
  if (a == null || b == null || !("station_exit" in a) || !("lead" in a) || !("station_exit" in b)) return null;
  local trace = { stationA = a.station_exit, stationB = b.station_exit,
      platformA = { station_exit = a.station_exit, lead = a.lead }, issue = "", tile = -1 };
  local state = owner._v284State;
  /* Les branches du plan ne sont lues par le traceur que sous sa propre garde. */
  if (state != null && (line.lineId in state.loops)
      && ("branches" in state.loops[line.lineId])) trace.branches <- state.loops[line.lineId].branches;
  local route = OpexV284Trace(trace, true);
  return (route != null && route[route.len() - 1] == b.station_exit) ? route : null;
}

/* Terrain bordant la voie : cases constructibles voisines de la voie
 * principale, hors quais. RSR_PLACE_BLIND sans voie lisible. Le nombre ne se
 * compare qu'a lui-meme, releve sur la meme voie : une case hors carte n'est
 * pas constructible, un voisin replie au bord de carte reste le meme d'un
 * releve a l'autre. */
function OpexRsrSide(route)
{
  if (route == null) return RSR_PLACE_BLIND;
  local row = AIMap.GetMapSizeX();
  local free = 0;
  for (local i = route.len() - 2; i > 0; i--) {
    local tile = route[i];
    if (AITile.IsBuildable(tile + 1)) free++;
    if (AITile.IsBuildable(tile - 1)) free++;
    if (AITile.IsBuildable(tile + row)) free++;
    if (AITile.IsBuildable(tile - row)) free++;
  }
  return free;
}

/* Un an de calendrier a partir de `date` : le delai que le code d'origine
 * pose apres un refus de place, ici l'intervalle entre deux releves du
 * terrain. */
function OpexRsrYearDays(date)
{
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  return AIDate.GetDate(year + 1, month, 1) - AIDate.GetDate(year, month, 1);
}

/* Le test de OpexV284Tick avant de poser les aiguilles d'une extension :
 * toutes les rames sauf la rame choisie (la premiere) sont a quai ou
 * arretees au depot. */
function OpexRsrSectionClear(line)
{
  local live = OpexRailLoopLiveVehicles(line);
  for (local i = 1; i < live.len(); i++)
    if (AIVehicle.GetState(live[i]) != AIVehicle.VS_AT_STATION && !AIVehicle.IsStoppedInDepot(live[i]))
      return false;
  return true;
}

/* Revenu annuel de la ligne a partir duquel l'offre refusee pour rentabilite
 * passerait le test d'origine (OpexRailDensifyPays, dont le capital a risque
 * est repris ici), a gain et devis egaux. -1 : aucun revenu ne la ferait
 * passer (gain nul, devis illisible). */
function OpexRsrPaybackNeed(line, ev)
{
  if (!("lastRevenue" in line) || ev.revenue <= 0 || ev.infra < 0 || ev.train < 0) return -1;
  local risk = ev.infra + (ev.extra * 100 < RAIL_DENSIFY_MIN_EXTRA_PCT * ev.q1 ? ev.train : ev.train / 2);
  local revenue = ev.revenue + risk.tofloat() / RAIL_DENSIFY_PAYBACK_YEARS - ev.margin;
  return (line.lastRevenue.tofloat() * revenue / ev.revenue).tointeger();
}

/* Remplace OpexV284DensifyBegin : garde le motif et le devis du dernier essai.
 * A l'ouverture, la somme engagee est retenue. */
function OpexRsrBegin(owner, line, vehicle, waiting, ev)
{
  local hold = RSR_HOLD;
  hold.owner = owner;
  local why = OpexRsrBeginBase(owner, line, vehicle, waiting, ev);
  ::RSR_LAST = { why = why, capex = ("capex" in ev) ? ev.capex : 0,
      payback = why == "payback" ? OpexRsrPaybackNeed(line, ev) : -1 };
  if (why == "" && ("kind" in line) && line.kind == "pax") {
    line.rawset("railRsrQuote", ev.capex);
    line.rawset("railRsrCash", OpexRsrCapitalBase());
    OpexSaveProjectionDrop(owner, line);
    hold.pending = null; // le devis vient d'etre garde : la somme se recalcule
    hold.amount = OpexRsrHeldNow(owner);
    if (DECISION_LOG)
      OpexRailDensifyLog(line, "rsr_hold", "amount=" + hold.amount + " quote=" + ev.capex
          + " cash=" + line.railRsrCash);
  }
  return why;
}

/* Remplace OpexRailDensifyApply : apres un refus, note la cause a surveiller.
 * Rentabilite : le revenu qui ferait passer la meme offre ; si aucun ne le
 * peut, l'empreinte de la ligne. Place : la case ou le traceur s'est arrete,
 * sinon l'empreinte de la ligne et le terrain qui borde la voie. */
function OpexRsrApply(owner, pick, surplus, now)
{
  ::RSR_LAST = null;
  RSR_TRACE.issue = "";
  RSR_TRACE.tile = -1;
  local done = OpexRsrApplyBase(owner, pick, surplus, now);
  local last = RSR_LAST;
  ::RSR_LAST = null;
  local line = pick.line;
  if (last == null || last.why == "" || !("kind" in line) || line.kind != "pax") return done;
  if (last.why == "cash")
    OpexRsrArm(owner, line, RSR_WHY_CASH, last.capex + OpexRsrReserve(line), 0, 0, last.why);
  else if (last.why == "payback") {
    if (last.payback >= 0) OpexRsrArm(owner, line, RSR_WHY_PAYBACK, last.payback, 0, 0, last.why);
    else OpexRsrArm(owner, line, RSR_WHY_PLACE, 0, OpexRsrLineSig(owner, line), RSR_PLACE_BLIND, last.why);
  } else if (last.why == "geometry") {
    local tile = RSR_TRACE.tile;
    if (tile >= 0)
      OpexRsrArm(owner, line, RSR_WHY_PLACE, tile, OpexRsrTileSig(tile), RSR_PLACE_TILE,
          last.why + "_" + RSR_TRACE.issue);
    else
      OpexRsrArm(owner, line, RSR_WHY_PLACE, now + OpexRsrYearDays(now), OpexRsrLineSig(owner, line),
          OpexRsrSide(OpexRsrRoute(owner, line)), last.why);
  }
  return done;
}

/* Remplace OpexRailDensifyV284End. Caisse au depot : le devis et la reserve,
 * la condition de l'ouverture, fausse a l'annulation. Caisse de nouveau
 * manquante sans chantier acheve entre-temps, ou commande refusee faute de
 * caisse (cout reel au-dessus du devis) : s'y ajoute ce qui a fui depuis
 * l'ouverture. Rame jamais rentree, plan devenu inconstructible ou commande refusee pour
 * une autre cause : la rame revue a quai. Voie occupee : le delai d'attente de
 * la transaction, a comparer aux passes ou la voie est degagee. */
function OpexRsrV284End(owner, pending, reason)
{
  /* Erreur de la commande refusee, lue avant tout autre appel. */
  local cashless = AIError.GetLastError() == AIError.ERR_NOT_ENOUGH_CASH;
  OpexRsrV284EndBase(owner, pending, reason);
  local line = owner._findLineById(pending.lineId);
  if (line == null || !("densify" in pending) || !pending.densify
      || !("kind" in line) || line.kind != "pax") return;
  if (reason == "") {
    foreach (field in ["railRsrWhy", "railRsrNeed", "railRsrFails", "railRsrQuote", "railRsrCash",
        "railRsrMark", "railRsrCount"])
      if (field in line) line.rawdelete(field);
    OpexSaveProjectionDrop(owner, line);
    return;
  }
  local quote = ("railRsrQuote" in line) ? line.railRsrQuote : 0;
  local leak = reason == "surplus" || reason == "depot_recheck";
  if (leak || ((reason == "build" || reason == "loop_build") && cashless)) {
    local again = !leak || (("railRsrWhy" in line) && line.railRsrWhy == RSR_WHY_CASH);
    local drain = (again && ("railRsrCash" in line)) ? line.railRsrCash - OpexRsrCapitalBase() : 0;
    OpexRsrArm(owner, line, RSR_WHY_CASH, quote + OpexRsrReserve(line) + (drain > 0 ? drain : 0), 0, 0, reason);
  } else if (reason == "approach_timeout" || reason == "depot_timeout"
      || reason == "loop_build" || reason == "build") {
    OpexRsrArm(owner, line, RSR_WHY_RAME, 0, 0, 0, reason);
  } else if (reason == "extend_traffic") {
    local lead = ("leadDays" in pending) && pending.leadDays > 0 ? pending.leadDays : RAIL_EXPAND_TIMEOUT_DAYS;
    OpexRsrArm(owner, line, RSR_WHY_TRAFFIC, lead, 0, 0, reason);
  }
}

/* Le fait nouveau est-il la ? Un controle par ligne armee et par passe.
 *  - caisse : le capital libre atteint la somme exigee ;
 *  - rentabilite : le revenu annuel de la ligne a depasse celui qui fait
 *    passer l'offre refusee ;
 *  - rame : la rame choisie a ete vue a quai, en service (ni en panne ni en
 *    route), a autant de passes que d'echecs consecutifs ;
 *  - voie occupee : sur une duree d'observation egale a l'attente de la
 *    transaction, les autres rames ont ete vues toutes a l'arret a autant de
 *    passes que d'echecs consecutifs (ou a toutes) ; sinon l'observation
 *    repart de zero ;
 *  - place : la case qui a arrete le traceur a change, ou la ligne (rames,
 *    longueur, evitements), ou, relu une fois par an (le delai que le code
 *    d'origine pose apres ce refus), le terrain qui borde la voie compte plus
 *    de cases constructibles qu'au refus.
 * Sans fait, la ligne attend : ni date ni delai ne la relance. */
function OpexRsrRetry(owner, line, now)
{
  local why = line.railRsrWhy;
  local need = line.railRsrNeed;
  local mark = ("railRsrMark" in line) ? line.railRsrMark : 0;
  local count = ("railRsrCount" in line) ? line.railRsrCount : 0;
  local fails = ("railRsrFails" in line) ? line.railRsrFails : 1;
  local ready = false;
  if (why == RSR_WHY_CASH) ready = OpexRsrFree(owner) >= need;
  else if (why == RSR_WHY_PAYBACK) ready = ("lastRevenue" in line) && line.lastRevenue > need;
  else if (why == RSR_WHY_RAME) {
    local live = OpexRailLoopLiveVehicles(line);
    if (live.len() > 0 && AIVehicle.GetState(live[0]) == AIVehicle.VS_AT_STATION) {
      mark++;
      line.rawset("railRsrMark", mark);
      OpexSaveProjectionDrop(owner, line);
    }
    ready = mark >= fails;
  } else if (why == RSR_WHY_TRAFFIC) {
    mark++;
    if (OpexRsrSectionClear(line)) count++;
    if (mark * RAIL_DENSIFY_PERIOD >= need) {
      ready = count >= fails || count == mark;
      if (!ready) { mark = 0; count = 0; }
    }
    line.rawset("railRsrMark", mark);
    line.rawset("railRsrCount", count);
    OpexSaveProjectionDrop(owner, line);
  } else if (why == RSR_WHY_PLACE) {
    if (count == RSR_PLACE_TILE) ready = OpexRsrTileSig(need) != mark;
    else if (OpexRsrLineSig(owner, line) != mark) ready = true;
    else if (count >= 0 && now >= need) {
      ready = OpexRsrSide(OpexRsrRoute(owner, line)) > count;
      if (!ready) {
        line.rawset("railRsrNeed", now + OpexRsrYearDays(now));
        OpexSaveProjectionDrop(owner, line);
      }
    }
  }
  if (!ready) return false;
  local flag = ("railDensifyExtendTried" in line) ? "railDensifyExtendTried"
      : (("railDensifySidingTried" in line) ? "railDensifySidingTried" : null);
  if (flag != null) line.rawdelete(flag);
  /* Le fait est la : le delai fixe pose avec le refus tombe aussi. */
  if (("railDensifyNext" in line) && line.railDensifyNext > now) line.rawset("railDensifyNext", now);
  OpexRailDensifyLog(line, "rsr_retry", "why=" + why + " need=" + need + " mark=" + mark + " count=" + count
      + " fails=" + fails + " flag=" + (flag != null ? 1 : 0));
  foreach (field in ["railRsrNeed", "railRsrMark", "railRsrCount"])
    if (field in line) line.rawdelete(field);
  OpexSaveProjectionDrop(owner, line);
  return true;
}

/* Remplace OpexRailDensifyScreen. Une ligne armee n'atteint pas le crible
 * d'origine tant que son fait manque : aucun report a date fixe ne la relance. */
function OpexRsrScreen(owner, line, now, pax = false)
{
  RSR_HOLD.owner = owner;
  if (pax && ("railRsrNeed" in line) && !OpexRsrRetry(owner, line, now))
    return { reason = "rsr_wait", kind = "", live = null, waiting = 0, station = -1 };
  return OpexRsrScreenBase(owner, line, now, pax);
}

/* --- Installation ------------------------------------------------------------------ */

function OpexRsrInstall()
{
  ::OpexRsrExtendBase <- OpexRailDensifyExtendGain;
  ::OpexRailDensifyExtendGain = OpexRsrExtendGain;
  ::OpexRsrPaxEvalBase <- OpexRailDensifyPaxEval;
  ::OpexRailDensifyPaxEval = OpexRsrPaxEval;
  ::OpexRsrSettingsBase <- OpexLoadSettings;
  ::OpexLoadSettings = OpexRsrSettings;
  ::OpexRsrFundsBase <- OpexRailDensifyFunds;
  ::OpexRailDensifyFunds = OpexRsrFunds;
  ::OpexRsrScreenBase <- OpexRailDensifyScreen;
  ::OpexRailDensifyScreen = OpexRsrScreen;
  ::OpexRsrBeginBase <- OpexV284DensifyBegin;
  ::OpexV284DensifyBegin = OpexRsrBegin;
  ::OpexRsrApplyBase <- OpexRailDensifyApply;
  ::OpexRailDensifyApply = OpexRsrApply;
  ::OpexRsrV284EndBase <- OpexRailDensifyV284End;
  ::OpexRailDensifyV284End = OpexRsrV284End;
  ::OpexRsrCapitalBase <- OpexAvailableCapital;
  ::OpexAvailableCapital = OpexRsrCapital;
  ::OpexRsrEngagedBase <- OpexCityFeederEngagedCapital;
  ::OpexCityFeederEngagedCapital = OpexRsrEngaged;
  ::OpexRsrTickBase <- OpexV284Tick;
  ::OpexV284Tick = OpexRsrTick;
  ::OpexRsrTraceStopBase <- OpexV284TraceStop;
  ::OpexV284TraceStop = OpexRsrTraceStop;
}
