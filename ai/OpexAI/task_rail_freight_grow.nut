// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V284 : port du declencheur V270 c71b707, fret existant seulement.
 * Approche non bloquante du depot comme _continueRailExpansion ; assemblage
 * par OpexBuildTrains pour pouvoir redimensionner la locomotive. La rame
 * ancienne n'est jamais vendue avant validation de la nouvelle.
 * Aucune closure, aucun etat flottant sauvegarde. */

function OpexRailGrowBusy(owner)
{
  return owner._trainGrowthState != null && owner._trainGrowthState.pending != null;
}

/* Les anciennes sauvegardes peuvent encore contenir une transaction
 * INVEST-STALL a terminer ou annuler. */
function OpexInvestStallPending(owner)
{
  if (owner == null || owner._trainGrowthState == null
      || !("pending" in owner._trainGrowthState)) return false;
  local pending = owner._trainGrowthState.pending;
  return pending != null && ("investStall" in pending) && pending.investStall;
}

function OpexInvestStallFleetLog(event, lineId, fields)
{
  if (DECISION_LOG) OpexDecide("INVEST_STALL", "event=" + event
      + " route=fleet line=" + lineId + " " + fields);
}

/* INVEST-STALL diagnostic seul : pas de nouvel etat decisionnel. Le debut
 * survit au Save/Load avec le pending ; les vieilles sauvegardes sans
 * traceStart restent lisibles via deadline. */
function OpexInvestStallTraceId(pending)
{
  local start = ("traceStart" in pending) ? pending.traceStart : pending.deadline;
  return pending.lineId + "_" + pending.vehicle + "_" + start;
}

function OpexRailGrowMaxTrainLength(line)
{
  local length = line.platformLength;
  local limit = AIGameSettings.GetValue("vehicle.max_train_length");
  if (limit < length) length = limit;
  return length;
}

function OpexRailGrowLog(action, fields)
{
  if (DECISION_LOG) OpexDecide("V284", "action=" + action + " " + fields);
}

/* Jours du 1er janvier au 1er janvier suivant (AIDate). Au dernier millesime,
 * GetDate rend une date negative (DATE_INVALID) des que l'annee sort de
 * EconomyTime::MIN_YEAR..MAX_YEAR (script_date.cpp). Le repli est IsLeapYear
 * de date_type.h, pas une annee d'un jour. */
function OpexRailGrowYearDays(date)
{
  local year = AIDate.GetYear(date);
  local start = AIDate.GetDate(year, 1, 1);
  local next = AIDate.GetDate(year + 1, 1, 1);
  if (start >= 0 && next > start) return next - start;
  local leap = (year % 4) == 0 && ((year % 100) != 0 || (year % 400) == 0);
  return leap ? 366 : 365;
}

/* Longueur du mois economique en cours. Meme borne que l'annee : si le 1er
 * du mois suivant est invalide, mois gregorien (fevrier selon IsLeapYear). */
function OpexRailGrowMonthDays(date)
{
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  local nextYear = month >= 12 ? year + 1 : year;
  local nextMonth = month >= 12 ? 1 : month + 1;
  local start = AIDate.GetDate(year, month, 1);
  local next = AIDate.GetDate(nextYear, nextMonth, 1);
  if (start >= 0 && next > start) return next - start;
  if (month == 2) {
    local leap = (year % 4) == 0 && ((year % 100) != 0 || (year % 400) == 0);
    return leap ? 29 : 28;
  }
  if (month == 4 || month == 6 || month == 9 || month == 11) return 30;
  return 31;
}

/* Reserve de tresorerie sur un delai. train_cmd.cpp debite
 * GetRunningCost() * running_ticks / (CalendarTime::DAYS_IN_YEAR * DAY_TICKS)
 * avec DAYS_IN_YEAR = 365, pas la longueur de l'annee civile : une annee
 * bissextile divisee par 366 sous-estime un mois entier en marche. */
function OpexRailGrowRunningReserve(annual, leadDays)
{
  if (annual <= 0 || leadDays <= 0) return 0;
  return (annual.tofloat() * leadDays.tofloat() / 365.0).tointeger();
}

/* Entretien annuel des tetes de la ligne, pas de la flotte. GetRunningCost
 * sur la tete, comme OpexEstimV284Project. Une fois par decision, pas par tick. */
function OpexRailGrowLineAnnualCost(line)
{
  local annual = 0;
  if (line == null || !("vehicles" in line)) return 0;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v)) annual += AIVehicle.GetRunningCost(v);
  }
  return annual;
}

/* Borne basse prouvee avant le choix du moteur : les wagons vises seulement.
 * La locomotive retenue peut couter moins que celle en service. Un prix API
 * negatif est rabattu a 0 : c'est une borne, pas le devis. La seconde rame
 * reprend le nombre de wagons ; l'allongement vise number+1. */
function OpexRailGrowWagonFloorPrice(wagon, number, add)
{
  local wagonPrice = wagon != null ? wagon.price : 0;
  if (wagonPrice < 0) wagonPrice = 0;
  local wagons = add ? number : number + 1;
  if (wagons < 1) return 0;
  return wagons * wagonPrice;
}

/* Prix brut de la composition retenue, avant revente : le depot achete avant
 * de vendre. Un prix API negatif ne reduit pas le devis. */
function OpexRailGrowConsistPrice(loco, wagon, wagons)
{
  local locoPrice = loco != null ? loco.price : 0;
  if (locoPrice < 0) locoPrice = 0;
  local wagonPrice = wagon != null ? wagon.price : 0;
  if (wagonPrice < 0) wagonPrice = 0;
  if (wagons < 1) return locoPrice;
  return locoPrice + wagons * wagonPrice;
}

/* Entretien annuel de la rame achetee. Seconde rame : l'ancienne continue,
 * son entretien de ligne s'ajoute. Remplacement : elle est vendue au depot. */
function OpexRailGrowConsistAnnualCost(loco, wagon, wagons, line, add)
{
  local annual = 0;
  if (loco != null) annual += loco.runningCost;
  if (wagon != null && wagons > 0) annual += wagons * wagon.runningCost;
  if (annual < 0) annual = 0;
  if (add && line != null) {
    local lineAnnual = OpexRailGrowLineAnnualCost(line);
    if (lineAnnual > 0) annual += lineAnnual;
  }
  return annual;
}

/* Vitesse de la rame a deplacer, jamais celle du candidat. GetCurrentSpeed
 * si elle roule, sinon la vitesse effective de la locomotive installee. */
function OpexRailGrowServiceSpeed(line, vehicle, wagon, number)
{
  local speed = AIVehicle.GetCurrentSpeed(vehicle);
  if (speed >= 1) return speed.tofloat();
  if (("effectiveSpeed" in line) && line.effectiveSpeed != null && line.effectiveSpeed > 0)
    return line.effectiveSpeed.tofloat();
  if (wagon != null) {
    local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
    if (loco != null) {
      local distance = line.distance;
      if (("routeDistance" in line) && line.routeDistance > distance) distance = line.routeDistance;
      local effective = OpexRailEffectiveSpeed(loco, wagon, number, distance);
      if (effective > 0) return effective;
    }
  }
  local maxSpeed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(vehicle));
  if (maxSpeed >= 1) return maxSpeed.tofloat();
  return 1.0;
}

/* Parcours encore du par la rame en service. Chargee : au moins la longueur
 * rail connue (elle doit se vider). Vide : Manhattan jusqu'au depot, plancher
 * une tuile. Le detour rail, s'il est connu, allonge le delai. */
function OpexRailGrowTravelTiles(line, vehicle)
{
  local span = line.distance;
  if (("routeDistance" in line) && line.routeDistance > span) span = line.routeDistance;
  local hop = 1;
  if (line.depot != null && AIVehicle.IsValidVehicle(vehicle)) {
    hop = AIMap.DistanceManhattan(AIVehicle.GetLocation(vehicle), line.depot);
    if (hop < 1) hop = 1;
  } else {
    return span > 0 ? span : 1;
  }
  local cargo = AIVehicle.GetCargoLoad(vehicle, line.cargo);
  if (cargo > 0 && span > hop) return span;
  return hop;
}

/* Un dechargement mecanique : la moitie de OpexRailStationDwellDays, qui
 * compte un chargement et un dechargement (economy.nut). L'attente de fret
 * pour le plein chargement n'est pas dans ce sejour et n'est pas inventee. */
function OpexRailGrowUnloadDays(vehicle, line, wagon)
{
  if (wagon == null || !AIVehicle.IsValidVehicle(vehicle)) return 0.0;
  if (AIVehicle.GetCargoLoad(vehicle, line.cargo) <= 0) return 0.0;
  return OpexRailStationDwellDays(wagon) / 2.0;
}

/* Temps pour degager l'entree du depot. GetLength est en 1/16 de tuile
 * (compare ici a quai * 16). TicksToLeaveDepot est appele par train_cmd.cpp
 * mais n'est pas une fonction de l'API : la longueur du convoi a la vitesse
 * en service en tient lieu. */
function OpexRailGrowDepotEntryDays(vehicle, speed)
{
  if (speed < 1.0 || !AIVehicle.IsValidVehicle(vehicle)) return 0.0;
  local length = AIVehicle.GetLength(vehicle);
  if (length < 1) return 0.0;
  return (length.tofloat() / 16.0) / (0.036 * speed);
}

/* Echeance de la rame en service : parcours / (0,036 * vitesse) plus un
 * dechargement s'il reste du fret, plus le degagement du depot. 0,036 est la
 * conversion tuile/jour par km/h (catalog.nut). */
function OpexRailGrowReturnDays(line, vehicle, wagon, number)
{
  local speed = OpexRailGrowServiceSpeed(line, vehicle, wagon, number);
  local travel = OpexRailGrowTravelTiles(line, vehicle).tofloat() / (0.036 * speed);
  local total = travel + OpexRailGrowUnloadDays(vehicle, line, wagon) + OpexRailGrowDepotEntryDays(vehicle, speed);
  local days = total.tointeger();
  if (days.tofloat() < total) days++;
  if (days < 1) days = 1;
  return days;
}

/* Distance d'arret du modele realiste. ground_vehicle.cpp, AS_BRAKE :
 * a = min(-F - R, -10000) / masse (le /4 de l'acceleration ne s'applique pas).
 * 10000 N est le plancher du source. Defaut du jeu
 * vehicle.train_acceleration_model == 1, meme garde que OpexRailGradeSteepness :
 * a * 148 / 256 km/h par jour (2 mises a jour par tick, DAY_TICKS = 74, / 256).
 * Tuiles = 0,036 * (v/2) * (v / (|a| * 148/256)). Hors modele realiste, 0 :
 * le rayon retombe sur l'enveloppe des signaux. */
function OpexRailGrowBrakeTiles(loco, wagon, wagons, speed)
{
  if (speed < 1.0 || loco == null || wagon == null) return 0.0;
  if (AIGameSettings.GetValue("vehicle.train_acceleration_model") != 1) return 0.0;
  local mass = OpexRailTrainWeight(loco, wagon, wagons);
  if (mass <= 0) return 0.0;
  local force = OpexRailForce(loco, speed);
  local resistance = OpexRailResistance(loco, mass, 1 + wagons, speed);
  local brake = force + resistance;
  if (brake < 10000) brake = 10000;
  return 0.036 * speed * speed * mass.tofloat() * 256.0 / (2.0 * brake.tofloat() * 148.0);
}

/* Rayon d'approche. Le plancher est RAIL_EXPAND_APPROACH_TILES, l'enveloppe
 * des signaux d'approche (main.nut, builder_rail maxDistance=8). Une journee
 * de marche a 60 km/h vaut 0,036*60 tuiles, sous cette enveloppe : une rame
 * dans la zone des signaux manquerait le detournement. On elargit seulement
 * si la distance de freinage de la rame en service depasse ce plancher.
 * Calcule une fois a la decision, pas a chaque tick. */
function OpexRailGrowApproachRadius(line, vehicle, wagon, number)
{
  local tiles = RAIL_EXPAND_APPROACH_TILES;
  local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  local brake = OpexRailGrowBrakeTiles(loco, wagon, number, OpexRailGrowServiceSpeed(line, vehicle, wagon, number));
  local brakeTiles = brake.tointeger();
  if (brakeTiles.tofloat() < brake) brakeTiles++;
  if (brakeTiles > tiles) tiles = brakeTiles;
  return tiles;
}

/* Aller simple en jours. Vitesse deja mesuree sur la ligne, sinon le modele
 * C41 (0,036 tuile/jour par km/h, mecanique_jeu section 2). */
function OpexRailGrowOneWayDays(line, vehicle, wagon, number)
{
  local speed = 0.0;
  if (("effectiveSpeed" in line) && line.effectiveSpeed != null && line.effectiveSpeed > 0)
    speed = line.effectiveSpeed.tofloat();
  if (speed < 1.0 && wagon != null) {
    local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
    if (loco != null) {
      local effective = OpexRailEffectiveSpeed(loco, wagon, number, line.distance);
      if (effective > 0) speed = effective;
    }
  }
  if (speed < 1.0) speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(vehicle)).tofloat();
  if (speed < 1.0) speed = 1.0;
  return line.distance.tofloat() / (0.036 * speed);
}

/* Echeance = un cycle de la ligne : aller-retour plus le sejour mecanique
 * (OpexRailStationDwellDays : 2 * 40 ticks * tranches de 5 / 74 ticks/jour).
 * Remplace le coussin de 60 j, le plancher de 120 j et le plafond de 730 j.
 * vehicle.servint_trains est PerCompany, illisible par AIGameSettings. */
function OpexRailGrowApproachDays(oneWay, wagon)
{
  local days = (2.0 * oneWay + OpexRailStationDwellDays(wagon)).tointeger();
  if (days < 1) days = 1;
  return days;
}

/* Prochaine decision sur la ligne : pas avant que le mois economique ait
 * change, ni avant qu'un cycle ait pu modifier le stock. Le plus long des deux. */
function OpexRailGrowCooldownDays(date, oneWay, wagon)
{
  local cycle = OpexRailGrowApproachDays(oneWay, wagon);
  local monthDays = OpexRailGrowMonthDays(date);
  return cycle > monthDays ? cycle : monthDays;
}

/* ESTIM-1 : deux evaluations physiques de la meme ligne. Pour un train en
 * plus, la demande est partagee entre deux rames et la note utilise la demi-
 * cadence ; pour des wagons en plus, on conserve la cadence courante. */
function OpexEstimRailGrowProject(line, vehicle, wagon, number, loco, add, waiting, loopCost, kDec = -1)
{
  local oldLoco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  local oldNumber = AIVehicle.GetNumWagons(vehicle) - 1;
  if (oldNumber < 1 || oldLoco == null || loco == null) return null;
  local wagonLimits = OpexLocoReplaceWagonSpeedLimit();
  local serviceSpeed = OpexLocoReplaceConsistSpeed(oldLoco, wagon, wagonLimits);
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return null;
  local rating = AIStation.GetCargoRating(station, line.cargo);
  if (rating < 0) return null;
  local monthly = ("monthly" in line && line.monthly > 0) ? line.monthly : 0;
  if (("predCarried" in line) && line.predCarried > monthly) monthly = line.predCarried;
  monthly += waiting.tofloat() / 12.0; // stock etale sur une annee.
  /* RAIL-GROW : la demande d'une rame saturee n'est pas ce qu'elle emporte deja. */
  if (!add) {
    local real = OpexRailGrowMonthly(line);
    if (real > monthly) monthly = real;
  }
  if (monthly <= 0) return null;
  local current = OpexLocoReplaceEvalPlan(line, oldLoco, wagon, oldNumber, monthly, rating,
      serviceSpeed, wagonLimits);
  local targetRating = rating;
  if (add) {
    local oneWay = line.distance.tofloat() / (0.036 * loco.speed);
    local better = OpexStationRatingForHeadway(oneWay);
    if (better > targetRating) targetRating = better;
  }
  local target = OpexLocoReplaceEvalPlan(line, loco, wagon, number,
      add ? monthly / 2.0 : monthly, targetRating, serviceSpeed, wagonLimits);
  if (current == null || target == null) return null;
  local oldRunning = AIVehicle.GetRunningCost(vehicle);
  local newRevenue = target.revenue;
  local newRunning = target.running;
  if (add) {
    /* La premiere rame garde son moteur. Le service futur est donc un vieux
     * train et un nouveau, evalues a la meme demande et au meme headway. */
    local existing = OpexLocoReplaceEvalPlan(line, oldLoco, wagon, oldNumber,
        monthly / 2.0, targetRating, serviceSpeed, wagonLimits);
    if (existing == null) return null;
    newRevenue += existing.revenue;
    newRunning += oldRunning;
  }
  local sale = add ? 0 : AIVehicle.GetCurrentValue(vehicle);
  if (sale < 0) sale = 0;
  local netVehiclePrice = target.price - sale;
  if (netVehiclePrice < 0) netVehiclePrice = 0;
  /* GetLifeLengthInDays vaut
   * annees * DAYS_IN_LEAP_YEAR (366, engine.cpp) : diviser par l'annee civile
   * ferait varier l'amortissement entre 1971 et 1972. Age nul : candidat exclu. */
  local maxAge = AIEngine.GetMaxAge(loco.id);
  if (maxAge <= 0) return null;
  const RAIL_ENGINE_LIFE_YEAR_DAYS = 366.0;
  local years = maxAge.tofloat() / RAIL_ENGINE_LIFE_YEAR_DAYS;
  if (years <= 0) return null;
  return OpexEstimVProject("rail", newRevenue - current.revenue,
      newRunning - oldRunning, netVehiclePrice / years, netVehiclePrice + loopCost,
      kDec, null, line.distance);
}

/* Le modele C41 courant compare les deux compositions sur la meme distance.
 * La seconde rame garde sa vitesse. Pour un ajout de wagons, le debit doit
 * augmenter. */
function OpexRailGrowSelectEquipment(line, vehicle, wagon, number, add = false, waiting = 0, kDec = -1)
{
  local current = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  local oldNumber = AIVehicle.GetNumWagons(vehicle) - 1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(current, wagon, oldNumber, distance);
  local railType = AIRail.GetRailType(line.depot);
  local best = null;
  local engines = AIEngineList(AIVehicle.VT_RAIL);
  /* OPCODE-AILIST L6 : eliminer les wagons en natif avant les gardes metier. */
  engines.Valuate(AIEngine.IsWagon);
  engines.KeepValue(0);
  for (local engine = engines.Begin(); !engines.IsEnd(); engine = engines.Next()) {
    if (!AIEngine.IsBuildable(engine) || AIEngine.GetCapacity(engine) > 0 || AIEngine.GetPower(engine) <= 0
        || AIEngine.GetMaxSpeed(engine) <= 0 || AIEngine.GetMaxTractiveEffort(engine) <= 0
        || !AIEngine.CanRunOnRail(engine, railType) || !AIEngine.HasPowerOnRail(engine, railType)) continue;
    local loco = OpexLocoReplaceBuildSpec(engine, line.cargo, false);
    local nextSpeed = OpexRailEffectiveSpeed(loco, wagon, number, distance);
    /* RAIL-GROW : tout wagon ajoute ralentit la mise en vitesse, donc la regle "aucune perte de
     * vitesse" rejetterait meme des rames dont la capacite compense le ralentissement.
     * Le produit capacite x vitesse doit augmenter. L'estimateur
     * compare ensuite les scores marginaux. */
    if (!add ? (nextSpeed * number <= speed * oldNumber)
                          : (nextSpeed < speed || loco.speed < current.speed)) continue;
    local project = OpexEstimRailGrowProject(line, vehicle, wagon, number, loco, add, waiting, 0, kDec);
    if (project == null || project.deltaP <= 0 || project.score <= 0) continue;
    if (best == null || project.score > best.project.score)
      best = { engine = engine, speed = nextSpeed, oldSpeed = speed, project = project };
  }
  return best;
}

/* kDec partage avec RAIL-PLATFORM-EXTEND pour juger la traction comme RAIL-GROW. */
function OpexRailGrowDiscountFactor()
{
  return OpexComputeDiscountFactor().K_dec;
}

function OpexRailGrowSelectBase(owner, year, checkGoodsInput = false)
{
  if (OpexRailGrowBusy(owner)) return true;
  if (!SAVE_FULL_STATE || owner._v257Pending != null || owner._railExpansion != null
      || owner._catalog == null || owner._lines == null) return false;
  if (owner._railSearch != null && owner._railSearch.kind == "upgrade") return false;
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local state = owner._trainGrowthState;
  local date = AIDate.GetCurrentDate();
  if (!checkGoodsInput && date < state.nextDate) return false;
  /* Production industrielle et comptes du mois : le mois economique (AIDate),
   * pas 14 ni 30. La quinzaine serait une autre decoupe arbitraire du mois. */
  if (!checkGoodsInput)
    state.nextDate = date + OpexRailGrowMonthDays(date);
  local best = null;
  local kDec = OpexRailGrowDiscountFactor();
  if (DECISION_LOG && !checkGoodsInput) OpexRailGrowDiag(owner, state, date, kDec);
  local growMark = (DECISION_LOG && !checkGoodsInput) ? OpexOpsMeasureBegin() : null;
  local goodsWorkStart = checkGoodsInput ? OpexOpsMeasureBegin() : null;
  foreach (line in owner._lines) {
    if (checkGoodsInput && OpexOpsMeasureEnd(goodsWorkStart) >= LONG_GOODS_SLICE_OPS) break;
    if (checkGoodsInput && !OpexLongGoodsCheckInputTarget(line)) continue;
    if (!("mode" in line) || line.mode != "rail" || !("kind" in line) || line.kind != "freight"
        || !("platformLength" in line) || !("depot" in line) || !("distance" in line)) continue;
    if (line.vehicles.len() != 1 || line.trains != 1 || OpexRailSecondaryWagons(line) > 0) continue;
    if (("tandemTrains" in line) && line.tandemTrains) continue;
    if (("doubleTrack" in line) && line.doubleTrack != 0) continue;
    if (OpexIsRailGrowLineReserved(line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("lastProfit" in line) || line.lastProfit <= 0) continue;
    /* RAIL_PLATFORM_EXTEND >= 2 : memoire de la demande, avant le
     * quota (un refus geometry met la ligne au plafond en quota un an, et le juge
     * de demande plus bas ne voit que les rames sous le plafond). */
    if (RAIL_PLATFORM_EXTEND >= 2 && !checkGoodsInput) OpexRailGrowNoteWant(line, date);
    if ((line.lineId in state.dates) && date < state.dates[line.lineId]) continue;
    if (line.depot == null || !AIRail.IsRailDepotTile(line.depot)) continue;
    local vehicle = line.vehicles[0];
    if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetVehicleType(vehicle) != AIVehicle.VT_RAIL) continue;
    if (owner._vehiclesToRetire != null && (vehicle in owner._vehiclesToRetire)) continue;
    local number = AIVehicle.GetNumWagons(vehicle) - 1;
    if (number < 1 || AIEngine.GetCapacity(AIVehicle.GetEngineType(vehicle)) > 0) continue;
    local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
    if (!AIEngine.IsWagon(wagonId) || AIEngine.GetCargoType(wagonId) != line.cargo) continue;
    local homogeneous = true;
    for (local index = 1; index <= number; index++)
      if (AIVehicle.GetWagonEngineType(vehicle, index) != wagonId) homogeneous = false;
    if (!homogeneous || !AIEngine.IsBuildable(wagonId)) continue;
    local station = AIStation.GetStationID(line.stationA);
    if (!AIStation.IsValidStation(station)) continue;
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    local capacity = AIVehicle.GetCapacity(vehicle, line.cargo);
    local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
    if (capacity <= 0 || wagon.capacity <= 0 || waiting < wagon.capacity) continue;
    local length = OpexRailGrowMaxTrainLength(line);
    local maxWagons = OpexRailNominalMaxWagons(length);
    /* La longueur mesuree protege aussi les compositions NewGRF plus longues. */
    local atLimit = number >= maxWagons || AIVehicle.GetLength(vehicle) + 8 > length * 16;
    if (checkGoodsInput && !OpexLongGoodsHasSustainedBacklog(line, waiting, atLimit ? capacity : wagon.capacity)) continue;
    if (atLimit && (waiting < capacity || !OpexRailVehicleSlotAvailable())) continue;
    /* Seule la seconde rame hors V233 attend trois ans. */
    if (!checkGoodsInput) {
      if (OpexAvailableCapital() < OpexRailGrowWagonFloorPrice(wagon, number, atLimit)) continue;
      if (atLimit && year < OPEX_START_YEAR + 3) continue;
    }
    if (("railLoop" in line) && line.railLoop == 1) continue;
    if (!checkGoodsInput && !atLimit && ("railGrowStop" in line) && date < line.railGrowStop) continue;
    if (!checkGoodsInput && !atLimit
        && !OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)) continue;
    if (atLimit && (line.lineId in state.loops)) continue;
    local score = 0;
    local candidateEquipment = null;
    /* RAIL-GROW : sans la porte de 1 M GBP le balayage tourne toute la partie. Le parc de
     * locomotives n'est parcouru que pour la ligne retenue (stock x distance), pas pour
     * chaque ligne candidate (budget d'opcodes). */
    if (!atLimit && !checkGoodsInput) {
      score = line.distance.tofloat() * waiting / capacity;
    } else {
      candidateEquipment = OpexRailGrowSelectEquipment(line, vehicle, wagon,
          number + (atLimit ? 0 : 1), atLimit, waiting, kDec);
      if (candidateEquipment == null) continue;
      score = candidateEquipment.project.score;
    }
    if (best == null || score > best.score) {
      best = { line = line, vehicle = vehicle, wagon = wagon, number = number,
        waiting = waiting, capacity = capacity, add = atLimit, score = score, equipment = candidateEquipment };
    }
  }
  if (growMark != null) OpexDecide("RGROW_OPS", "loop_ops=" + OpexOpsMeasureEnd(growMark));
  if (best == null) return false;
  local line = best.line;
  /* Plus long entre le mois economique et un cycle (aller-retour + sejour).
   * Le cycle est rafraichi avec la vitesse retenue quand la decision tient. */
  state.dates.rawset(line.lineId, date + OpexRailGrowCooldownDays(date,
      OpexRailGrowOneWayDays(line, best.vehicle, best.wagon, best.number), best.wagon));
  local number = best.number + (best.add ? 0 : 1);
  if (best.equipment == null)
    best.equipment = OpexRailGrowSelectEquipment(line, best.vehicle, best.wagon, number, best.add, best.waiting, kDec);
  local equipment = best.equipment;
  local railFillPlan = (!best.add && !checkGoodsInput)
      ? OpexRailFillPlan(line, best.vehicle, best.wagon, best.number,
          OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line)), 0, -1) : null;
  if (railFillPlan != null) { number = railFillPlan.number; equipment = railFillPlan.equipment; }
  if (equipment == null) {
    /* Idem : le catalogue moteur bouge a l'annee civile mesuree (AIDate). */
    local tractionDays = OpexRailGrowYearDays(date);
    state.dates.rawset(line.lineId, date + tractionDays);
    if (!best.add) line.rawset("railGrowStop", date + tractionDays);
    OpexRailGrowLog("skip", "line=" + line.lineId + " reason=traction");
    return false;
  }
  /* Porte de caisse avant le depot (un refus au depot coute un aller-retour a vide).
   * Prix brut et entretien de la rame visee sur le delai de retour. */
  local chosen = OpexLocoReplaceBuildSpec(equipment.engine, line.cargo, false);
  local derivedLead = OpexRailGrowReturnDays(line, best.vehicle, best.wagon, best.number);
  local gross = OpexRailGrowConsistPrice(chosen, best.wagon, number);
  local annual = OpexRailGrowConsistAnnualCost(chosen, best.wagon, number, line, best.add);
  if (chosen == null || OpexAvailableCapital() < gross + OpexRailGrowRunningReserve(annual, derivedLead)) {
    state.dates.rawset(line.lineId, date + OpexRailGrowMonthDays(date));
    OpexRailGrowLog("skip", "line=" + line.lineId + " reason=grow_cash wagons=" + number
        + " cash=" + OpexAvailableCapital());
    return false;
  }
  local loopPlan = null;
  if (best.add) {
    local previousType = AIRail.GetCurrentRailType();
    AIRail.SetCurrentRailType(AIRail.GetRailType(line.depot));
    loopPlan = OpexRailGrowPlanPassingLoop(line, AIVehicle.GetLength(best.vehicle));
    AIRail.SetCurrentRailType(previousType);
    if (loopPlan == null) {
      state.dates.rawset(line.lineId, date + 365);
      /* Fenetre droite absente : fait de carte. Aucune API ne date la
       * liberation d'une tuile ; l'annee ne fait que borner les opcodes. */
      OpexRailGrowLog("skip", "line=" + line.lineId + " reason=geometry waiting=" + best.waiting);
      return false;
    }
  }
  local loopCost = loopPlan == null ? 0 : loopPlan.pieces.len() * AIRail.GetBuildCost(
      AIRail.GetRailType(line.depot), AIRail.BT_TRACK);
  local loco = OpexLocoReplaceBuildSpec(equipment.engine, line.cargo, false);
  local project = OpexEstimRailGrowProject(line, best.vehicle, best.wagon, number,
      loco, best.add, best.waiting, loopCost, kDec);
  if (project == null || project.deltaP <= 0 || project.score <= 0) return false;
  OpexEstimVLog("V284", line.lineId, project);
  /* Echeance de la rame en service, pas de la locomotive candidate.
   * derivedLead a deja ete mesure pour la meme reserve de caisse. */
  if (derivedLead < 1)
    derivedLead = OpexRailGrowReturnDays(line, best.vehicle, best.wagon, best.number);
  local waitDays = derivedLead;
  local monthDays = OpexRailGrowMonthDays(date);
  state.dates.rawset(line.lineId, date + (waitDays > monthDays ? waitDays : monthDays));
  state.pending = {
    lineId = line.lineId, vehicle = best.vehicle, newVehicle = -1,
    engine = equipment.engine, wagon = best.wagon.id, wagons = number,
    oldWagons = best.number, add = best.add, loopPlan = loopPlan,
    speedMilli = (equipment.speed * 1000).tointeger(),
    oldSpeedMilli = (equipment.oldSpeed * 1000).tointeger(),
    phase = "approach", deadline = date + waitDays, before = null,
    depot = line.depot, waiting = best.waiting, cashBefore = 0
  };
  /* Le rayon n'est calcule que si l'approche le consulte : RAIL-GROW envoie
   * une rame allongee de n'importe ou (growAnywhere) et ne lit pas la distance. */
  state.pending.derived <- true;
  state.pending.leadDays <- derivedLead;
  local railFillPending = !best.add && !checkGoodsInput;
  if (!railFillPending)
    state.pending.approachTiles <- OpexRailGrowApproachRadius(line, best.vehicle, best.wagon, best.number);
  if (checkGoodsInput) state.pending.checksGoodsInput <- true;
  if (railFillPending) state.pending.railFill <- true;
  OpexRailGrowLog("pick", "line=" + line.lineId + " kind=" + (best.add ? "train" : "wagon")
      + " waiting=" + best.waiting + " capacity=" + best.capacity + " distance=" + line.distance
      + " old_wagons=" + best.number + " new_wagons=" + number + " engine=" + equipment.engine
      + " old_engine=" + AIVehicle.GetEngineType(best.vehicle)
      + " speed=" + equipment.oldSpeed.tointeger() + " new_speed=" + equipment.speed.tointeger());
  return true;
}

/* RAIL-DENSIFY (bit 2) : seconde rame identique par la transaction V284 (approche du depot,
 * evitement, construction, copie des ordres, adoption, reprise au Load) quand la boucle
 * RAIL-LOOP est refusee. Le debit, la marge et la caisse ont ete juges par rail_densify.nut ;
 * seules la geometrie et la composition sont verifiees ici. "" = transaction ouverte. */
function OpexRailServiceRatingBeginDirect(owner, line, vehicle, waiting, ev)
{
  if (OpexRailGrowBusy(owner)) return "v284_busy";
  if (!SAVE_FULL_STATE || owner._v257Pending != null || owner._railExpansion != null) return "busy";
  if (!AIVehicle.IsValidVehicle(vehicle) || line.depot == null || !AIRail.IsRailDepotTile(line.depot))
    return "vehicle";
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local state = owner._trainGrowthState;
  /* rail_densify_pax_extend : la ligne a deja ses evitements, on en ajoute. */
  local extend = ("extend" in ev) && ev.extend;
  if (!extend && (line.lineId in state.loops)) return "has_siding";
  if (extend && !(line.lineId in state.loops)) return "geometry";
  local engine = AIVehicle.GetEngineType(vehicle);
  local number = AIVehicle.GetNumWagons(vehicle) - 1;
  local wagonId = number >= 1 ? AIVehicle.GetWagonEngineType(vehicle, 1) : -1;
  local railType = AIRail.GetRailType(line.depot);
  /* rail_densify_pax : une rame voyageurs porte aussi du courrier ; elle est
   * clonee telle quelle au depot, chaque element doit rester constructible. */
  local pax = ("kind" in line) && line.kind == "pax";
  if (number < 1 || !AIEngine.IsWagon(wagonId) || (!pax && AIEngine.GetCargoType(wagonId) != line.cargo)
      || AIEngine.GetCapacity(engine) > 0 || !AIEngine.IsBuildable(engine) || !AIEngine.IsBuildable(wagonId)
      || !AIEngine.HasPowerOnRail(engine, railType)
      || number > OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line))) return "equipment";
  if (pax) {
    if (OpexRailLoopTrainPrice(vehicle) < 0) return "equipment";
  } else {
    for (local index = 1; index <= number; index++)
      if (AIVehicle.GetWagonEngineType(vehicle, index) != wagonId) return "mixed_consist";
  }
  local previousType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(railType);
  local loopPlan = null;
  if (extend) {
    /* Longueur degagee : la plus grande de la rame et de celle deja prevue par l'evitement. */
    local oldPlan = state.loops[line.lineId];
    local length16 = AIVehicle.GetLength(vehicle);
    if (("clearTiles" in oldPlan) && oldPlan.clearTiles * 16 > length16) length16 = oldPlan.clearTiles * 16;
    loopPlan = OpexRailDensifyExtendPlan(owner, line, length16, ev.n + 1, ev.oneWay, ev.cycle, oldPlan);
  } else {
    loopPlan = OpexRailDensifySidingPlan(owner, line, AIVehicle.GetLength(vehicle));
  }
  AIRail.SetCurrentRailType(previousType);
  /* rail_siding_shape = 2 : la garde a coupe la recherche, le curseur de
   * reprise est sur la ligne ; ce n'est pas un echec de geometrie. */
  if (loopPlan == null && !extend && ("railDensifyShapeCursor" in line))
    return "geometry_resume";
  if (loopPlan == null) return "geometry";
  /* rail_siding_shape : journal de forme, retire avant toute sauvegarde
   * (une chaine longue casse la sauvegarde). */
  if ("shapeLog" in loopPlan) { ev.shapeLog <- loopPlan.shapeLog; loopPlan.rawdelete("shapeLog"); }
  /* Extension : gain borne par le goulot reel des troncons (nBefore, nAfter),
   * retires du plan avant toute sauvegarde (flottants). */
  if (extend) OpexRailDensifyExtendGain(line, ev, loopPlan);
  ev.infra = loopPlan.quote;
  if (!OpexRailDensifyPays(ev)) return "payback";
  if (!OpexRailDensifyFunds(owner, line, loopPlan.quote + OpexRailLoopTrainPrice(vehicle))) return "cash";
  local date = AIDate.GetCurrentDate();
  /* Le wagon 0 est valide apres IsWagon et IsBuildable. */
  local dwellWagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
  local speed = OpexRailGrowServiceSpeed(line, vehicle, dwellWagon, number);
  local waitDays = OpexRailGrowReturnDays(line, vehicle, dwellWagon, number);
  local monthDays = OpexRailGrowMonthDays(date);
  state.dates.rawset(line.lineId, date + (waitDays > monthDays ? waitDays : monthDays));
  state.pending = {
    lineId = line.lineId, vehicle = vehicle, newVehicle = -1,
    engine = engine, wagon = wagonId, wagons = number,
    oldWagons = number, add = true, loopPlan = loopPlan,
    speedMilli = (speed * 1000).tointeger(), oldSpeedMilli = (speed * 1000).tointeger(),
    phase = "approach", deadline = date + waitDays, before = null,
    depot = line.depot, waiting = waiting, cashBefore = 0, densify = true
  };
  /* La densification n'attend pas la distance au depot : pas de rayon.
   * leadDays fige le delai de retour pour une eventuelle prolongation. */
  state.pending.derived <- true;
  state.pending.leadDays <- waitDays;
  if (extend) state.pending.extend <- true;
  /* Addition only: the old consist keeps its orders and cargo and resumes
   * after construction. Waiting for an empty return can take several months
   * on a full-load order shared with another service at this station. */
  /* rail_extend_resume bit 4 : la ligne a deja des signaux, ses rames sont vues par leurs reservations ;
   * aucune ne va au depot. Le drapeau voyage avec la transaction : une rame envoyee avant un
   * changement de reglage est attendue comme avant. La place est attendue le temps d'un trajet entre
   * les deux gares, apres lequel toute rame qui l'occupait en est sortie, et non le retour au depot. */
  if (extend && RAIL_EXTEND_NO_HOLD) {
    state.pending.noHold <- true;
    state.pending.phase = "depot";
    state.pending.leadDays = OpexCeilDiv(ev.oneWay, 1);
  }
  /* rail_double_link bit 1 : ligne convertie, envoi garde ; un refus laisse la phase
   * approach, retentee par l'etape d'approche jusqu'a approach_timeout. */
  else if (AIVehicle.IsStoppedInDepot(vehicle) || OpexRailDoubleLinkSend(line, vehicle, "v284_pick", true) == "sent")
    state.pending.phase = "depot";
  else if (pax)
    OpexRailDensifyLog(line, "approach", "reason=" + AIError.GetLastErrorString());
  OpexRailGrowLog("pick", "line=" + line.lineId + " kind=train source=densify waiting=" + waiting
      + " capacity=" + AIVehicle.GetCapacity(vehicle, line.cargo) + " distance=" + line.distance
      + " old_wagons=" + number + " new_wagons=" + number + " engine=" + engine
      + " loop_pieces=" + loopPlan.pieces.len());
  return "";
}

/* Arret de OpexV284Trace : en mode mainAtSwitch, la cause (issue) et la case
 * sont notees dans la table de trace, pour le journal de l'extension. */
function OpexRailServiceRatingTraceStopDirect(line, mainAtSwitch, issue, tile)
{
  if (mainAtSwitch) { line.rawset("issue", issue); line.rawset("tile", tile); }
  return null;
}

/* Trace locale de la voie existante, pas un A*. Les tetes de pont/tunnel
 * ne sont pas IsRailTile : elles doivent rester traversables (lecon V271).
 * mainAtSwitch (rail_densify_pax_extend) : a une aiguille en pointe d'un
 * evitement (exactement deux suites, dont une seule dans l'axe), garder la
 * voie droite ; toute autre bifurcation reste refusee. Comme
 * OpexV271TraceJoinedDestination, les autres quais de la gare B (gare jointe)
 * ne comptent pas comme suites. La cause d'un arret est notee dans la table
 * passee (champs issue et tile, OpexV284TraceStop). */
function OpexRailGrowTraceTrack(line, mainAtSwitch = false)
{
  if (!("platformA" in line) || line.platformA == null) return null;
  local lead = OpexRailApproachLead(line.platformA, line.stationA);
  if (lead == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "lead", line.stationA);
  local tiles = [line.stationA, lead];
  local visited = {};
  local previous = line.stationA;
  local current = lead;
  local offsets = [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()];
  local targetId = mainAtSwitch ? AIStation.GetStationID(line.stationB) : -1;
  for (local step = 0; step < 2000; step++) {
    if (current == line.stationB) return tiles;
    if (current in visited) return OpexRailGrowTraceAbort(line, mainAtSwitch, "cycle", current);
    visited.rawset(current, true);
    local next = null;
    if (AITile.GetOwner(current) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF))
      return OpexRailGrowTraceAbort(line, mainAtSwitch, "foreign", current);
    if (AIBridge.IsBridgeTile(current) || AITunnel.IsTunnelTile(current)) {
      local other = AIBridge.IsBridgeTile(current) ? AIBridge.GetOtherBridgeEnd(current)
                                                  : AITunnel.GetOtherTunnelEnd(current);
      local span = AIMap.DistanceManhattan(current, other);
      if (span <= 1) return OpexRailGrowTraceAbort(line, mainAtSwitch, "structure", current);
      local direction = (other - current) / span;
      if (AIMap.DistanceManhattan(previous, current) == 1) {
        if (previous != current - direction) return OpexRailGrowTraceAbort(line, mainAtSwitch, "structure", current);
        next = other;
      } else {
        if (previous != other) return OpexRailGrowTraceAbort(line, mainAtSwitch, "structure", current);
        next = current - direction; // sortie dans l'axe, AreTilesConnected exclut les tetes.
        /* Reject adjacent bridge/tunnel span heads without an intermediate rail tile. */
        if (!AIMap.IsValidTile(next)
            || !AIRail.IsRailTile(next))
          return OpexRailGrowTraceAbort(line, mainAtSwitch, "structure", current);
      }
    } else {
      local candidates = 0;
      local straight = null;
      local firstCandidate = null;
      foreach (offset in offsets) {
        local tile = current + offset;
        if (!AIMap.IsValidTile(tile) || AIMap.DistanceManhattan(current, tile) != 1 || tile == previous) continue;
        if (AIRail.IsRailDepotTile(tile)) continue;
        if (!AIRail.IsRailTile(tile) && !AIBridge.IsBridgeTile(tile) && !AITunnel.IsTunnelTile(tile)) continue;
        if (mainAtSwitch && tile != line.stationB && AIRail.IsRailStationTile(tile)
            && AIStation.GetStationID(tile) == targetId) continue;
        if (AIRail.AreTilesConnected(previous, current, tile)) {
          if (next != null && !mainAtSwitch) return null; // pas de reseau partage/aiguillage ambigu.
          candidates++;
          if (mainAtSwitch && firstCandidate == null) firstCandidate = tile;
          if (tile - current == current - previous) straight = tile;
          next = tile;
        }
      }
      if (candidates > 1) {
        /* rail_siding_shape : a une aiguille hors axe, la voie principale est
         * la suite qui n'est pas une piece d'embranchement connue. */
        if (mainAtSwitch && candidates == 2 && ("branches" in line))
          straight = OpexSidingShapeMainOf(line.branches, firstCandidate, next, straight);
        if (candidates != 2 || straight == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "junction", current);
        next = straight;
      }
    }
    if (next == null) return OpexRailGrowTraceAbort(line, mainAtSwitch, "dead_end", current);
    previous = current; current = next; tiles.append(current);
  }
  return OpexRailGrowTraceAbort(line, mainAtSwitch, "length", current);
}

/* Check both turnouts and the old rail immediately beyond each turnout.
 * The trace must also enter and leave the window along that same axis. */
function OpexRailGrowStraightSwitch(tiles, start, width, direction)
{
  local end = start + width - 1;
  if (tiles[start] - tiles[start - 1] != direction
      || tiles[end + 1] - tiles[end] != direction) return false;
  local track = abs(direction) == 1 ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE;
  foreach (index in [start, start + 1, end - 1, end]) {
    if (AIRail.GetRailTracks(tiles[index]) != track) return false;
  }
  return true;
}

/* Geometrie Opex V202 (70dde94), politique et transaction nouvelles :
 * fenetre L+6, deux branches opposees, pas de modification d'un signal
 * preexistant. Liste exacte des pieces ajoutees pour retour arriere/Load. */
function OpexRailGrowPlanPassingLoop(line, trainLength)
{
  local tiles = OpexRailGrowTraceTrack(line);
  if (tiles == null) return null;
  local length = (trainLength + 15) / 16;
  local width = length + 6;
  if (tiles.len() < width + 6) return null;
  local ownerId = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local middle = (tiles.len() - width) / 2;
  /* 32 fenetres maximum, autour du milieu : pas de scan exhaustif repete. */
  for (local attempt = 0; attempt < 32; attempt++) {
    local start = middle + ((attempt % 2 == 0) ? attempt / 2 : -(attempt + 1) / 2);
    if (start < 2 || start + width >= tiles.len() - 1) continue;
    local direction = tiles[start + 1] - tiles[start];
    if (abs(direction) != 1 && abs(direction) != AIMap.GetMapSizeX()) continue;
    local straight = true;
    for (local k = 0; k < width; k++) {
      local tile = tiles[start + k];
      if (tile != tiles[start] + k * direction || !AIRail.IsRailTile(tile)
          || AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile)
          || AIBridge.IsBridgeTile(tile) || AITunnel.IsTunnelTile(tile)
          || AITile.GetOwner(tile) != ownerId || OpexTileTrackCount(tile) != 1
          || AITile.GetSlope(tile) != AITile.SLOPE_FLAT
          || (k > 0 && AIMap.DistanceManhattan(tile, tiles[start + k - 1]) != 1)) {
        straight = false; break;
      }
      if (k > 0 && k < width - 1 &&
          (AIRail.GetSignalType(tile, tiles[start + k - 1]) != AIRail.SIGNALTYPE_NONE
           || AIRail.GetSignalType(tile, tiles[start + k + 1]) != AIRail.SIGNALTYPE_NONE)) {
        straight = false; break;
      }
    }
    if (!straight) continue;
    if (!OpexRailGrowStraightSwitch(tiles, start, width, direction)) continue;
    local side = abs(direction) == 1 ? AIMap.GetMapSizeX() : 1;
    foreach (offset in [side, -side]) {
      local clear = true;
      for (local k = 1; k <= length + 4; k++) {
        local tile = tiles[start + k] + offset;
        if (!AIMap.IsValidTile(tile) || AIMap.DistanceManhattan(tile, tiles[start + k]) != 1
            || !AITile.IsBuildable(tile) || AITile.GetSlope(tile) != AITile.SLOPE_FLAT) {
          clear = false; break;
        }
      }
      if (!clear) continue;
      local first = tiles[start + 1];
      local last = tiles[start + length + 4];
      local pieces = [
        { prev = tiles[start], cur = first, next = first + offset },
        { prev = first, cur = first + offset, next = first + offset + direction }
      ];
      for (local k = 2; k <= length + 3; k++) pieces.append({
        prev = tiles[start + k - 1] + offset, cur = tiles[start + k] + offset,
        next = tiles[start + k + 1] + offset
      });
      pieces.append({ prev = last + offset - direction, cur = last + offset, next = last });
      pieces.append({ prev = last + offset, cur = last, next = last + direction });
      foreach (piece in pieces) {
        piece.before <- AIRail.IsRailTile(piece.cur) ? AIRail.GetRailTracks(piece.cur) : 0;
      }
      local signals = [
        { tile = first + direction, front = first, type = AIRail.SIGNALTYPE_PBS_ONEWAY },
        { tile = last - direction, front = last - 2 * direction, type = AIRail.SIGNALTYPE_PBS_ONEWAY },
        { tile = last + offset - direction, front = last + offset, type = AIRail.SIGNALTYPE_PBS_ONEWAY },
        { tile = first + offset + direction, front = first + offset + 2 * direction, type = AIRail.SIGNALTYPE_PBS_ONEWAY },
        { tile = tiles[1], front = tiles[0], type = AIRail.SIGNALTYPE_PBS },
        { tile = tiles[tiles.len()-2], front = tiles[tiles.len()-1], type = AIRail.SIGNALTYPE_PBS }
      ];
      local compatible = true;
      foreach (signal in signals) {
        signal.before <- AIRail.GetSignalType(signal.tile, signal.front);
        if (signal.before != AIRail.SIGNALTYPE_NONE && signal.before != signal.type) compatible = false;
      }
      if (!compatible) continue;
      /* AITestMode ne compose pas les mutations : les signaux sur la future
       * voie laterale sont verifies a la pose, avant tout lancement de train. */
      local possible = true;
      {
        local shield = AIAccounting();
        local test = AITestMode();
        foreach (piece in pieces)
          if (!AIRail.BuildRail(piece.prev, piece.cur, piece.next)) { possible = false; break; }
      }
      if (possible) {
        local plan = { pieces = pieces, signals = signals, started = false, ready = false };
        plan.clearTiles <- length;
        return plan;
      }
    }
  }
  return null;
}

function OpexRailGrowBuildPassingLoop(plan)
{
  /* La rame a pu mettre des mois a revenir au depot. Ne pas enlever au
   * rollback une piece construite entretemps par un autre chantier. */
  foreach (piece in plan.pieces) {
    local tracks = AIRail.IsRailTile(piece.cur) ? AIRail.GetRailTracks(piece.cur) : 0;
    if (tracks != piece.before || (tracks == 0 && !AITile.IsBuildable(piece.cur))) return false;
  }
  foreach (signal in plan.signals)
    if (AIRail.GetSignalType(signal.tile, signal.front) != signal.before) return false;
  plan.started = true; // ecrit AVANT la premiere commande, pour Save/Load.
  foreach (piece in plan.pieces) {
    if (!AIRail.BuildRail(piece.prev, piece.cur, piece.next)
        || !AIRail.AreTilesConnected(piece.prev, piece.cur, piece.next)) return false;
  }
  foreach (signal in plan.signals) {
    if (signal.before == signal.type) continue;
    if (!AIRail.BuildSignal(signal.tile, signal.front, signal.type)
        || AIRail.GetSignalType(signal.tile, signal.front) != signal.type) return false;
  }
  plan.ready = true;
  return true;
}

function OpexRailGrowRollbackLoop(plan)
{
  if (plan == null || !plan.started) return true;
  local ok = true;
  foreach (signal in plan.signals) {
    if (signal.before == AIRail.SIGNALTYPE_NONE
        && AIRail.GetSignalType(signal.tile, signal.front) == signal.type)
      if (!AIRail.RemoveSignal(signal.tile, signal.front)) ok = false;
  }
  for (local i = plan.pieces.len() - 1; i >= 0; i--) {
    local piece = plan.pieces[i];
    if (AIRail.AreTilesConnected(piece.prev, piece.cur, piece.next))
      if (!AIRail.RemoveRail(piece.prev, piece.cur, piece.next)) ok = false;
  }
  /* Jamais DemolishTile : les deux pieces droites initiales restent intactes. */
  if (ok) { plan.started = false; plan.ready = false; }
  return ok;
}

function OpexRailGrowAdoptBase(owner, line, pending)
{
  local newVehicle = pending.newVehicle;
  local present = OpexWaterContains(line.vehicles, newVehicle);
  if (pending.add) {
    if (!present) line.vehicles.append(newVehicle);
    owner._trainGrowthState.loops.rawset(line.lineId, pending.loopPlan);
  } else {
    for (local index = line.vehicles.len() - 1; index >= 0; index--) {
      if (line.vehicles[index] != pending.vehicle) continue;
      if (present) line.vehicles.remove(index);
      else { line.vehicles[index] = newVehicle; present = true; }
    }
    if (!present) line.vehicles.append(newVehicle);
    line.loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
    line.wagons = pending.wagons;
    line.wagonId <- pending.wagon;
    line.effectiveSpeed = pending.speedMilli / 1000.0;
    line.predOneWayDays <- line.distance.tofloat() / (0.036 * line.effectiveSpeed);
    line.headwayDays <- 2 * line.predOneWayDays;
  }
  line.trains = line.vehicles.len();
  line.vehCount <- line.trains;
  OpexSaveProjectionInvalidate(owner, line);
  if (("investStall" in pending) && pending.investStall
      && !(("investStallDoneLogged" in pending) && pending.investStallDoneLogged)) {
    /* Le drapeau voyage avec la transaction pour eviter un double DONE
     * apres un Save/Load entre le demarrage et l'adoption. */
    pending.investStallDoneLogged <- true;
    OpexInvestStallFleetLog("done", line.lineId,
        "kind=wagon old_vehicle=" + pending.vehicle + " new_vehicle=" + newVehicle
        + " old_wagons=" + pending.oldWagons + " wagons=" + pending.wagons
        + " capacity=" + AIVehicle.GetCapacity(newVehicle, line.cargo)
        + " txn=" + OpexInvestStallTraceId(pending));
  }
  if (("railLongV2" in pending) && pending.railLongV2
      && !(("railLongV2DoneLogged" in pending) && pending.railLongV2DoneLogged)) {
    pending.railLongV2DoneLogged <- true;
    if (DECISION_LOG) OpexDecide("RAIL_LONG_V2", "event=fleet_done line=" + line.lineId
        + " wagons_old=" + pending.oldWagons + " wagons_new=" + pending.wagons
        + " new_vehicle=" + newVehicle + " capacity="
        + AIVehicle.GetCapacity(newVehicle, line.cargo));
  }
  if (("checksGoodsInput" in pending) && DECISION_LOG)
    OpexLongGoodsLog("INPUT_GROW", "line=" + line.lineId + " trains=" + line.trains + " wagons=" + line.wagons);
}

function OpexRailGrowCancel(owner, pending, reason)
{
  OpexRailGrowLog("fail", "line=" + pending.lineId + " reason=" + reason + " error=" + AIError.GetLastError());
  if (("depotGuard" in pending)) {
    OpexRailDepotGuardLog("v284", pending.lineId, pending.depotGuard, pending.depotGuard.order, reason);
    delete pending.depotGuard;
  }
  if (("densify" in pending) && pending.densify) OpexRailDensifyGrowEnd(owner, pending, reason);
  pending.phase = "rollback";
}

function OpexRailServiceRatingTickDirect(owner)
{
  if (!OpexRailGrowBusy(owner)) return;
  local pending = owner._trainGrowthState.pending;
  local line = owner._findLineById(pending.lineId);
  if (owner._coachRecovery || ("coach" in pending)) { OpexCoachTick(owner, line, pending); return; }
  local oldVehicle = pending.vehicle;
  local held = !("noHold" in pending);  // rame gardee au depot pendant le chantier
  if (("investStall" in pending) && pending.investStall
      && pending.phase != "committed") {
    pending.phase = "rollback";
  } else if (("railLongV2" in pending) && pending.railLongV2
      && pending.phase != "committed") {
    pending.phase = "rollback";
  } else if ((line == null || !AIVehicle.IsValidVehicle(oldVehicle)) && pending.phase != "committed") {
    pending.phase = "rollback";
  } else if (line != null && ("scrapping" in line) && line.scrapping && pending.phase != "committed") {
    pending.phase = "rollback";
  }
  if (pending.phase == "rollback") {
    /* Retrouver aussi les wagons libres d'un builder interrompu par Save. */
    if (pending.before != null) {
      /* Sans rame gardee, une rame en service de la ligne peut passer au depot a cet instant. */
      local own = !held && line != null && ("vehicles" in line) && line.vehicles != null ? line.vehicles : [];
      local vehicles = AIVehicleList();
      for (local vehicle = vehicles.Begin(); !vehicles.IsEnd(); vehicle = vehicles.Next()) {
        if (AIVehicle.GetLocation(vehicle) == pending.depot && !OpexWaterContains(own, vehicle)
            && !OpexWaterContains(pending.before, vehicle)) OpexLocoReplaceDiscardTrain(owner, vehicle);
      }
    }
    if (!OpexRailGrowRollbackLoop(pending.loopPlan)) return;
    if (("investStall" in pending) && pending.investStall)
      OpexInvestStallFleetLog("rolled_back", pending.lineId,
          "kind=wagon txn=" + OpexInvestStallTraceId(pending));
    pending.phase = "resume";
  }
  if (pending.phase == "resume" || pending.phase == "committed") {
    if (held && AIVehicle.IsValidVehicle(oldVehicle) && AIVehicle.IsStoppedInDepot(oldVehicle)) {
      if (pending.phase == "committed" && !pending.add) OpexLocoReplaceDiscardTrain(owner, oldVehicle);
      else if (!AIVehicle.StartStopVehicle(oldVehicle)) return;
    }
    owner._trainGrowthState.pending = null;
    return;
  }
  if (pending.phase == "approach") {
    if (AIDate.GetCurrentDate() > pending.deadline) {
      OpexRailGrowLog("skip", "line=" + pending.lineId + " reason=approach_timeout");
      if (("densify" in pending) && pending.densify) OpexRailDensifyGrowEnd(owner, pending, "approach_timeout");
      owner._trainGrowthState.pending = null; return;
    }
    /* Un retour a vide evite de jeter le chargement d'une rame remplacee. */
    /* RAIL-GROW : sur une ligne saturee la rame recharge des son arrivee ; la fenetre "vide et a
     * moins de 8 cases du depot" ne dure que deux jours (approach_timeout). La rame vide est donc
     * envoyee au depot depuis n'importe ou sur son trajet de retour. */
    local growAnywhere = !pending.add && ("railFill" in pending) && pending.railFill;
    /* rail_densify_pax : une rame voyageurs porte des voyageurs dans les deux sens ; elle n'est
     * jamais vide. Elle garde son chargement au depot : l'envoi est retente sans attendre. */
    local paxLoaded = pending.add && ("densify" in pending) && pending.densify
        && ("kind" in line) && line.kind == "pax";
    if (!paxLoaded && AIVehicle.GetCargoLoad(oldVehicle, line.cargo) > 0) return;
    /* growAnywhere et la densification ne consultent pas la distance. Le rayon
     * n'est donc pas relu dans ces cas. pending.derived est pose seulement par
     * la selection et la densification V284, avec la valeur figee a la decision. */
    if (!growAnywhere && !("densify" in pending)) {
      local nearTiles = RAIL_EXPAND_APPROACH_TILES;
      if (("derived" in pending) && pending.derived && ("approachTiles" in pending)
          && pending.approachTiles > nearTiles) nearTiles = pending.approachTiles;
      if (AIMap.DistanceManhattan(AIVehicle.GetLocation(oldVehicle), line.depot) > nearTiles) return;
    }
    /* rail_double_link bit 1 : envoi garde ; refus sans commande, retente jusqu'a approach_timeout. */
    if (!AIVehicle.IsStoppedInDepot(oldVehicle)
        && OpexRailDoubleLinkSend(line, oldVehicle, "v284_approach", true) != "sent") return;
    pending.phase = "depot";
    local depotWait = RAIL_EXPAND_TIMEOUT_DAYS;
    if (("derived" in pending) && pending.derived && line != null) {
      /* Delai restant de la rame en service, a sa vitesse et a sa distance
       * du depot au moment de l'ordre, pas a la vitesse du candidat. */
      local wagonCount = ("oldWagons" in pending) ? pending.oldWagons : pending.wagons;
      local depotWagon = OpexLocoReplaceBuildSpec(pending.wagon, line.cargo, true);
      depotWait = OpexRailGrowReturnDays(line, oldVehicle, depotWagon, wagonCount);
    }
    pending.deadline = AIDate.GetCurrentDate() + depotWait;
    return;
  }
  if (held && !AIVehicle.IsStoppedInDepot(oldVehicle)) {
    if (AIDate.GetCurrentDate() > pending.deadline) {
      // Un second envoi sans ordre d'arret en cours immobiliserait la rame.
      local cancelStop = (RAIL_BUILD_OPTIONS_MASK & 32) == 0;
      if (!cancelStop && AIOrder.IsGotoDepotOrder(oldVehicle, AIOrder.ORDER_CURRENT)) {
        local flags = AIOrder.GetOrderFlags(oldVehicle, AIOrder.ORDER_CURRENT);
        cancelStop = flags != AIOrder.OF_INVALID && (flags & AIOrder.OF_STOP_IN_DEPOT) != 0;
      }
      if (cancelStop) OpexRailDoubleLinkCancel(line, oldVehicle, "v284_timeout");
      OpexRailGrowLog("skip", "line=" + pending.lineId + " reason=depot_timeout");
      if (("densify" in pending) && pending.densify) OpexRailDensifyGrowEnd(owner, pending, "depot_timeout");
      owner._trainGrowthState.pending = null;
    }
    return;
  }
  /* rail_densify_pax_extend : les aiguilles des nouveaux evitements se posent sur
   * la voie principale en service. Les autres rames de la ligne doivent etre
   * arretees en gare ou au depot ; sinon on attend, au plus le delai de retour
   * fige a la decision (ou RAIL_EXPAND_TIMEOUT_DAYS), puis on annule. Rien n'a
   * ete achete ni construit : le rollback relance seulement la rame au depot. */
  if (("extend" in pending) && pending.extend && pending.loopPlan != null
      && pending.loopPlan.pieces.len() > 0) {
    local today = AIDate.GetCurrentDate();
    if (!("extendDeadline" in pending)) {
      local extendWait = ("leadDays" in pending) && pending.leadDays > 0 ? pending.leadDays : RAIL_EXPAND_TIMEOUT_DAYS;
      pending.extendDeadline <- (today + extendWait).tointeger();
    }
    local moving = false;
    foreach (other in OpexRailGrowTraffic(line)) {
      if (held && other == oldVehicle) continue;
      if (AIVehicle.GetState(other) != AIVehicle.VS_AT_STATION && !AIVehicle.IsStoppedInDepot(other)) {
        moving = true;
        break;
      }
    }
    if (moving) {
      if (today > pending.extendDeadline) OpexRailGrowCancel(owner, pending, "extend_traffic");
      return;
    }
  }
  pending.depot = held ? AIVehicle.GetLocation(oldVehicle) : line.depot;
  /* rail_depot_guard bit 2 : SendVehicleToDepot (approche ci-dessus, sans contrainte
   * de distance sous RAIL-GROW) a laisse OpenTTD choisir le depot le plus proche, qui
   * peut appartenir a une autre ligne. Un achat dans ce depot peut laisser
   * le train sans chemin vers ses ordres. La rame neuve, ajoutee ou de
   * remplacement, nait au premier depot de la ligne : prix, type de rail, clone, achat,
   * inventaire de rollback et depot d'evitement lisent tous pending.depot. L'ancienne
   * rame reste ou elle est : vendue en "committed" (OpexV257Discard, sans condition de
   * lieu), relancee en "resume". Aucun wagon ne passe d'une rame a l'autre. */
  if (!OpexRailLineOwnsDepot(line, pending.depot)) {
    local home = (("depot" in line) && line.depot != null && AIRail.IsRailDepotTile(line.depot)) ? line.depot : -1;
    local guard = { reached = pending.depot, depot = home, order = -1 };
    if (home < 0) {
      OpexRailDepotGuardLog("v284", line.lineId, guard, -1, "no_line_depot");
      OpexRailGrowCancel(owner, pending, "depot_guard_no_line_depot"); return;
    }
    pending.depot = home;
    pending.depotGuard <- guard;
  }
  local wagon = OpexLocoReplaceBuildSpec(pending.wagon, line.cargo, true);
  local loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
  local price = loco.price + pending.wagons * wagon.price;
  /* rail_densify_pax : la seconde rame voyageurs est un clone de la rame
   * mixte ; son prix est celui de ses elements, pas de wagons homogenes. */
  local paxTwin = pending.add && ("densify" in pending) && pending.densify
      && ("kind" in line) && line.kind == "pax";
  if (paxTwin) {
    price = OpexRailLoopTrainPrice(oldVehicle);
    if (price < 0) { OpexRailGrowCancel(owner, pending, "depot_recheck"); return; }
  }
  local limit = OpexRailGrowMaxTrainLength(line);
  local station = AIStation.GetStationID(line.stationA);
  local waitingNow = AIStation.IsValidStation(station) ? AIStation.GetCargoWaiting(station, line.cargo) : -1;
  /* RAIL-DENSIFY : la saturation a ete jugee sur l'offre de l'industrie, pas sur un stock
   * qu'une rame en chargement vide a chaque passage. */
  local requiredWaiting = pending.add
      ? ((("densify" in pending) && pending.densify) ? 0 : AIVehicle.GetCapacity(oldVehicle, line.cargo))
      : wagon.capacity;
  local loopCost = pending.loopPlan != null ? pending.loopPlan.pieces.len()
      * AIRail.GetBuildCost(AIRail.GetRailType(pending.depot), AIRail.BT_TRACK) : 0;
  local cashNeed = OpexEstimFinanceCapital("rail", price + loopCost, 0, true);
  if (waitingNow < requiredWaiting || !AIEngine.IsBuildable(pending.engine) || !AIEngine.IsBuildable(pending.wagon)
      || !AIRail.IsRailDepotTile(pending.depot)
      || !AIEngine.HasPowerOnRail(pending.engine, AIRail.GetRailType(pending.depot))
      || pending.wagons > OpexRailNominalMaxWagons(limit)
      || AICompany.GetBankBalance(AICompany.COMPANY_SELF) < cashNeed) {
    /* cause de l'annulation au depot, journal seul. 7 % des choix
     * V284 finissaient en depot_recheck dans 128 parties, sans dire laquelle des six
     * conditions avait echoue. */
    if (DECISION_LOG) OpexRailGrowLog("depot_recheck", "line=" + pending.lineId
        + " kind=" + (pending.add ? "train" : "wagon")
        + " waiting=" + waitingNow + " required=" + requiredWaiting
        + " buildable=" + ((AIEngine.IsBuildable(pending.engine) && AIEngine.IsBuildable(pending.wagon)) ? 1 : 0)
        + " depot=" + (AIRail.IsRailDepotTile(pending.depot) ? 1 : 0)
        + " power=" + (AIEngine.HasPowerOnRail(pending.engine, AIRail.GetRailType(pending.depot)) ? 1 : 0)
        + " wagons=" + pending.wagons + " max_wagons=" + OpexRailNominalMaxWagons(limit)
        + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF) + " need=" + cashNeed
        + " loop_cost=" + loopCost);
    OpexRailGrowCancel(owner, pending, "depot_recheck"); return;
  }
  /* rail_lost_guard bit 1 : ni rame neuve ni jumelle sur une ligne dont un train est perdu. */
  if (OpexRailLineLostBlocked(line, "v284")) {
    OpexRailGrowCancel(owner, pending, "lost_guard"); return;
  }
  pending.cashBefore = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  pending.before = [];
  local vehicles = AIVehicleList();
  for (local vehicle = vehicles.Begin(); !vehicles.IsEnd(); vehicle = vehicles.Next())
    if (AIVehicle.GetLocation(vehicle) == pending.depot) pending.before.append(vehicle);
  if (("railLongV2" in pending) && pending.railLongV2) {
    /* RAIL-LONG v2 retire : une rame v2 restauree d'une ancienne sauvegarde est annulee. */
    OpexRailGrowCancel(owner, pending, "rail_long_v2_recheck"); return;
  }
  pending.phase = "building";
  local previousType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(AIRail.GetRailType(pending.depot));
  if (pending.add && ("densify" in pending) && pending.densify
      && (!("quote" in pending.loopPlan) || !OpexRailDensifyFunds(owner, line, pending.loopPlan.quote + price))) {
    AIRail.SetCurrentRailType(previousType);
    OpexRailGrowCancel(owner, pending, "surplus");
    OpexRailDensifyDeferQuote(owner, line, false, "surplus"); return;
  }
  if (pending.add && !OpexRailGrowBuildPassingLoop(pending.loopPlan)) {
    AIRail.SetCurrentRailType(previousType);
    OpexRailGrowCancel(owner, pending, "loop_build"); return;
  }
  local built = null;
  if (paxTwin) {
    /* Ordres copies, non partages : CopyOrders ci-dessous les reecrit. */
    local twin = AIVehicle.CloneVehicle(pending.depot, oldVehicle, false);
    local valid = AIVehicle.IsValidVehicle(twin);
    built = { vehicles = valid ? [twin] : [], failed = !valid };
  } else {
    local equipment = { wagonByCargo = {} };
    equipment.wagonByCargo.rawset(line.cargo, wagon);
    built = OpexBuildTrains(equipment, line.cargo, line.kind, pending.depot,
        line.stationA, line.stationB, 1, loco, pending.wagons, limit, false);
  }
  AIRail.SetCurrentRailType(previousType);
  pending.newVehicle = built.vehicles.len() > 0 ? built.vehicles[0] : -1;
  if (built.failed || !AIOrder.CopyOrders(pending.newVehicle, oldVehicle)) {
    OpexRailGrowCancel(owner, pending, built.failed ? "build" : "orders"); return;
  }
  /* Le train vide reprend a la source ; aucun ordre depot temporaire copie. */
  local startOrder = 0;
  if (("depotGuard" in pending)) {
    /* Ne au premier depot de la ligne : l'ordre d'une rame nee la a la construction,
     * cherche par gare (gare A, ou gare en aval sur une boucle a sens unique). */
    startOrder = OpexRailDepotGuardOrder(line, pending.newVehicle, pending.depot);
    pending.depotGuard.order = startOrder;
    if (startOrder < 0) { OpexRailGrowCancel(owner, pending, "guard_order_missing"); return; }
  }
  if (AIOrder.ResolveOrderPosition(pending.newVehicle, AIOrder.ORDER_CURRENT) != startOrder
      && !AIOrder.SkipToOrder(pending.newVehicle, startOrder)) {
    OpexRailGrowCancel(owner, pending, "source_order"); return;
  }
  pending.phase = "starting";
  if (!AIVehicle.StartStopVehicle(pending.newVehicle)) {
    OpexRailGrowCancel(owner, pending, "start"); return;
  }
  OpexRailGrowAdoptTrain(owner, line, pending);
  pending.phase = "committed";
  if ((RAIL_DEPOT_PLACE & 4) != 0 && pending.add && pending.loopPlan != null
      && ("sidingDepot" in pending.loopPlan) && pending.loopPlan.sidingDepot != null) {
    local sdPrevType = AIRail.GetCurrentRailType();
    AIRail.SetCurrentRailType(AIRail.GetRailType(pending.depot));
    OpexRailDepotBuildOnSiding(line, pending.loopPlan.sidingDepot);
    AIRail.SetCurrentRailType(sdPrevType);
  }
  if (("densify" in pending) && pending.densify) OpexRailDensifyGrowEnd(owner, pending, "");
  if (("depotGuard" in pending)) {
    OpexRailDepotGuardLog("v284", line.lineId, pending.depotGuard, pending.depotGuard.order,
        pending.add ? "added" : "replaced");
    delete pending.depotGuard;
  }
  OpexRailGrowLog("done", "line=" + line.lineId + " kind=" + (pending.add ? "train" : "wagon")
      + " old_vehicle=" + oldVehicle + " new_vehicle=" + pending.newVehicle
      + " wagons=" + pending.wagons + " trains=" + line.trains
      + " capacity=" + AIVehicle.GetCapacity(pending.newVehicle, line.cargo)
      + " length=" + AIVehicle.GetLength(pending.newVehicle) + " limit=" + limit * 16
      + " speed=" + pending.oldSpeedMilli / 1000 + " new_speed=" + pending.speedMilli / 1000
      + " engine_speed=" + AIEngine.GetMaxSpeed(pending.engine)
      + " gross_cost=" + (pending.cashBefore - AICompany.GetBankBalance(AICompany.COMPANY_SELF)));
}

function OpexRailGrowReconcile(owner)
{
  if (!OpexRailGrowBusy(owner)) return;
  local pending = owner._trainGrowthState.pending;
  if (owner._coachRecovery || ("coach" in pending)) return; // Reprise par OpexCoachTick.
  local line = owner._findLineById(pending.lineId);
  /* Le moteur peut sauvegarder juste apres StartStop et avant la mise a jour
   * de la flotte. L'identite moteur decide, jamais un clonage supplementaire. */
  if (line != null && AIVehicle.IsValidVehicle(pending.newVehicle)
      && !AIVehicle.IsStoppedInDepot(pending.newVehicle)) {
    OpexRailGrowAdoptTrain(owner, line, pending);
    pending.phase = "committed";
    /* rail_densify_pax_extend : une extension adoptee ici libere aussi la suivante. */
    if (("extend" in pending) && pending.extend) OpexRailDensifyGrowEnd(owner, pending, "");
  } else if (pending.phase != "approach" && pending.phase != "depot"
             && pending.phase != "resume") {
    pending.phase = "rollback";
  }
  OpexSaveProjectionInvalidate(owner, line);
}
