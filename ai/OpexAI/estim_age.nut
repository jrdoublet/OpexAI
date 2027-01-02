// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* OpenTTD 15.3 : src/station_cmd.cpp:4068-4071, UpdateStationRating
 * (+10 avant trois ans, +10 avant deux, +13 avant un). La prime porte
 * sur le dernier vehicule charge (src/economy.cpp:1765). Pour une ligne
 * entiere, on approche ce dernier par le plus jeune de l'exercice clos. */

/* Le catalogue stocke deja GetMaxAge / 365. Les trois premieres annees
 * epuisent la prime, d'ou le minimum de trois ans et le numerateur 63.
 * La prevision de vie garde la fraction de point, comme le ramassage aerien. */
function OpexAirVehicleRatingOffsetAged(plane)
{
  local speed = OpexAirSpeedRatingPoints(plane);
  if (plane == null || !("id" in plane)) return speed;
  if ("observedAgePoints" in plane) return speed + plane.observedAgePoints - OPEX_AIR_FRESH_AGE_POINTS;
  local years = ("ageYears" in plane) && plane.ageYears > 0
      ? plane.ageYears : AIEngine.GetMaxAge(plane.id) / 365;
  if (years < 3) years = 3;
  return speed + AGE_AIR_TOTAL / years - OPEX_AIR_FRESH_AGE_POINTS;
}

/* Le plan (captage, concurrence, pistes et voisinage) disparait apres
 * construction. Recalculer le modele aerien a effectif et capacites poses pour les
 * quatre primes, sans muter le catalogue ni appliquer k_R a l'observation.
 * Un simple rapport des notes ignorerait le stock et la saturation. */
function OpexAirMeasureBuiltEconomicsAged(catalog, plan, result)
{
  OpexAirMeasureBuiltEconomicsBeforeAged(catalog, plan, result);
  if (result == null || !("builtAirEconomics" in result) || result.builtAirEconomics == null) return;
  local plane = clone plan.plane;
  local forecasts = [];
  for (local years = 0; years <= 3; years++) {
    plane.observedAgePoints <- OpexRailServiceRatingAgePoints(years);
    local econ = OpexAirPhysicalEconomics(catalog, plan, plane, result.aircraftPassengerCapacity,
        result.aircraftMailCapacity, result.builtAirEconomics.planes);
    if (econ == null) return;
    forecasts.append(econ.rawRevenueAnnual.tointeger());
  }
  result.ageForecasts <- forecasts;
}

/* Seuls des entiers rejoignent la ligne et sa projection Save/Load. */
function OpexAirAttachLineEconShadowAged(line, lineId, plan, result)
{
  OpexAirAttachLineEconShadowBeforeAged(line, lineId, plan, result);
  if (line == null || result == null || !("ageForecasts" in result)) return;
  line.ageAir1 <- result.ageForecasts[1];
  line.ageAir2 <- result.ageForecasts[2];
  line.ageAir3 <- result.ageForecasts[3];
  // Publier le marqueur en dernier si Save interrompt la copie.
  line.ageAir0 <- result.ageForecasts[0];
}

/* L'ancre empirique de OpexStationRatingForHeadway ne se decompose pas
 * en points d'age. Mesurer l'effet relatif sur le cycle prevu par le rail
 * (comme OpexRsrPlannedPct, sans statue), a desserte et vitesse constantes.
 * Une rame neuve donne exactement 1. La periode est en pas de note. */
function OpexAgeRailRatio(headway, speed, years)
{
  if (years <= 0 || headway <= 0 || speed <= 0) return 1.0;
  // Meme precision que le champ de ligne recharge par OpexSaveProjectLine.
  local period = (headway.tointeger() / RAIL_SERVICE_RATING_STEP_DAYS + 0.5).tointeger().tofloat();
  local fixed = OpexRailServiceRatingSpeedPoints(speed) + OpexRailServiceRatingStockPoints(0);
  local young = OpexRailServiceRatingCycle(fixed + OpexRailServiceRatingAgePoints(0), 0.0, period);
  local aged = OpexRailServiceRatingCycle(fixed + OpexRailServiceRatingAgePoints(years), 0.0, period);
  return aged / young;
}

/* Au rapport de janvier Y, GetProfitLastYear porte sur Y-1. Le moteur
 * soustrait les annees civiles, pas les ages en jours divises par 365. */
function OpexAgeYoungest(line, type, year)
{
  if (!("vehicles" in line) || line.vehicles == null) return null;
  local built = -1, vehicle = null;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != type) continue;
    local days = AIVehicle.GetAge(v);
    if (days < 0) continue;
    local y = AIDate.GetYear(AIDate.GetCurrentDate() - days);
    if (y > built && y < year) { built = y; vehicle = v; }
  }
  return vehicle == null ? null : [year - 1 - built, vehicle];
}

/* Substituer seulement la prevision de l'exercice AVANT l'accumulation.
 * Le cumul ainsi normalise est lu tel quel par le rapport et au chargement.
 * La copie evite de publier une prevision temporaire si Save interrompt le
 * rapport. Les filtres de flotte, le prorata air et les sommes restent ceux
 * du chargeur precedent. Sans prevision publiee, garder le calcul usuel. */
function OpexEstimAccumulateLineAged(line, year, vehCount, currentRevenue, sums)
{
  local sample = line;
  if (("mode" in line) && ("trains0" in line) && vehCount == line.trains0 && vehCount > 0) {
    if ((ESTIM_AGE & 1) && line.mode == "air" && ("ageAir0" in line)) {
      local young = OpexAgeYoungest(line, AIVehicle.VT_AIR, year);
      if (young != null) {
        sample = clone line;
        local age = young[0];
        sample.rawAirRevenueAnnual = age == 0 ? line.ageAir0 : (age == 1 ? line.ageAir1
            : (age == 2 ? line.ageAir2 : line.ageAir3));
      }
    } else if (AGE_RAIL_ENABLED && line.mode == "rail" && ("kind" in line) && line.kind == "pax"
        && ("year" in line) && year - line.year >= 2 && ("headwayDays" in line)
        && ("predRevenue" in line) && line.predRevenue > 0) {
      local young = OpexAgeYoungest(line, AIVehicle.VT_RAIL, year);
      if (young != null) {
        sample = clone line;
        local ratio = OpexAgeRailRatio(line.headwayDays, OpexRailServiceRatingTrainSpeed(young[1]), young[0]);
        sample.predRevenue = (line.predRevenue * ratio).tointeger();
      }
    }
  }
  OpexEstimAccumulateLineBeforeAged(sample, year, vehCount, currentRevenue, sums);
  if (sample != line && ("estimRevPred" in sample)) {
    line.estimRevReal <- sample.estimRevReal;
    line.estimRevN <- sample.estimRevN;
    line.estimRevPred <- sample.estimRevPred;
  }
}

function OpexAgeInstall(mask)
{
  // Ne pas contaminer le facteur fret quand le facteur voyageurs est coupe.
  ::AGE_RAIL_ENABLED <- (mask & 2) && (RAIL_ESTIM_VIVIER & 1);
  if (!AGE_RAIL_ENABLED && !(mask & 1)) return;
  if (mask & 1) {
    ::AGE_AIR_TOTAL <- OpexRailServiceRatingAgePoints(0).tofloat() + OpexRailServiceRatingAgePoints(1) + OpexRailServiceRatingAgePoints(2);
    ::OpexAirVehicleRatingOffset = OpexAirVehicleRatingOffsetAged;
    ::OpexAirMeasureBuiltEconomicsBeforeAged <- OpexAirMeasureBuiltEconomics;
    ::OpexAirMeasureBuiltEconomics = OpexAirMeasureBuiltEconomicsAged;
    ::OpexAirAttachLineEconShadowBeforeAged <- OpexAirAttachLineEconShadow;
    ::OpexAirAttachLineEconShadow = OpexAirAttachLineEconShadowAged;
  }
  ::OpexEstimAccumulateLineBeforeAged <- OpexEstimAccumulateLine;
  ::OpexEstimAccumulateLine = OpexEstimAccumulateLineAged;
}
