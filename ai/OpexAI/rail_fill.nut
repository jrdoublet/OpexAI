// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Dimensionnement des rames fret de RAIL-GROW.
 *
 * Le trafic livre ne suffit pas a estimer la demande.
 *  - les rames Opex sont dimensionnees sur la demande OBSERVEE, elle-meme
 *    plafonnee par la rame courante (renouvellement et ajout de wagons, `carried <= captured`
 *    ou `captured` est le fret deja livre) : une rame courte justifie une
 *    rame courte, et le renouvellement departage les ex aequo au moindre cout, ce qui peut la raccourcir.
 *  - un quai de 4 cases porte 7 wagons, la mediane en service est 3.
 *
 * L'ajout de wagons reprend les etapes du remplacement (approche du depot, construction,
 * copie des ordres, adoption) ; la taille visee est la production REELLE de
 * l'industrie x note cible 75 % sur un cycle et demi, bornee par le quai, et
 * une rame remplie n'est plus revue pour le renouvellement de sa locomotive (drapeau railFill).
 * Traction : le debit doit augmenter a chaque allongement. Si aucune
 * locomotive ne le permet, la taille descend jusqu'a +1 wagon.
 * Le remplissage et la croissance des rames utilisent les memes calculs.
 * Les constantes RAIL_FILL_* et les fonctions OpexRailFill* s'appliquent
 * aux deux chemins pour garder des estimations comparables. */

/* 75 % et 3/2 cycle : cibles historiques, sans derivation citee en revue
 * de code. Les conversions mensuelles ci-dessous supposent
 * 30 jours ; c'est une approximation, pas la longueur d'un mois calendaire. */
RAIL_FILL_TARGET_RATING <- 75;   // % : cible de note, non mesuree sur la gare courante
RAIL_FILL_CYCLES <- 3;           // numerateur : 3/2 cycle de cargaison par rame
RAIL_FILL_RESERVE <- 50000;      // Reserve voyageurs hors calcul RSR.

/* Capacite REELLE approximative mensuelle de la rame (offres sur 30 jours) :
 * meme calcul du trajet et du temps en gare que pour le fret longue distance, sans modifier la partie.
 * Une rame non valide n'ajoute pas de capacite fictive. */
function OpexInvestStallLineCapacity(line)
{
  if (line == null || !("vehicles" in line) || line.vehicles == null
      || !("cargo" in line) || !("distance" in line)) return 0.0;
  local dist = ("routeDistance" in line) && line.routeDistance > 0
      ? line.routeDistance : line.distance;
  if (dist <= 0) return 0.0;
  local total = 0.0;
  foreach (train in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(train)
        || AIVehicle.GetVehicleType(train) != AIVehicle.VT_RAIL
        || AIVehicle.GetNumWagons(train) < 2) continue;
    local wagonId = AIVehicle.GetWagonEngineType(train, 1);
    if (!AIEngine.IsWagon(wagonId)) continue;
    local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
    local loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(train), line.cargo, false);
    if (wagon == null || loco == null || wagon.capacity <= 0) continue;
    local speed = OpexRailEffectiveSpeed(loco, wagon,
        AIVehicle.GetNumWagons(train) - 1, dist);
    if (speed <= 0) continue;
    local oneWay = dist / (0.036 * speed);
    local cycle = 2.0 * oneWay + OpexRailStationDwellDays(wagon);
    if (cycle <= 0) continue;
    local capacity = AIVehicle.GetCapacity(train, line.cargo);
    if (capacity > 0) total += capacity * 30.0 / cycle;
  }
  return total;
}

function OpexRailFillLog(line, fields)
{
  if (DECISION_LOG) OpexDecide("RFILL", "line=" + line.lineId + " " + fields);
}

/* RAIL-GROW : offre mensuelle reelle de la gare amont, non censuree par
 * la rame en service : production de l'industrie a la note cible, partagee a parts egales entre
 * les gares qui captent cette industrie (concurrent ou seconde gare). */
function OpexRailGrowIndustry(line)
{
  /* line.originA est l'emplacement de l'industrie (coin nord), rarement une de ses tuiles :
   * AIIndustry.GetIndustryID(originA) est alors invalide.
   * OpexRSOriginIndustry retrouve l'industrie par son emplacement exact ; le resultat est
   * garde sur la ligne et revalide a chaque lecture. */
  if (("railGrowIndustry" in line) && AIIndustry.IsValidIndustry(line.railGrowIndustry)
      && AIIndustry.GetLocation(line.railGrowIndustry) == line.originA) return line.railGrowIndustry;
  local industry = OpexSidingOriginIndustry(line);
  if (AIIndustry.IsValidIndustry(industry)) line.rawset("railGrowIndustry", industry);
  return industry;
}

function OpexRailGrowProduction(line)
{
  local industry = OpexRailGrowIndustry(line);
  if (!AIIndustry.IsValidIndustry(industry)) return -1;
  return AIIndustry.GetLastMonthProduction(industry, line.cargo);
}

function OpexRailGrowMonthlyBase(line)
{
  local production = OpexRailGrowProduction(line);
  if (production <= 0) return 0.0;
  local industry = OpexRailGrowIndustry(line);
  local stations = AIIndustry.GetAmountOfStationsAround(industry);
  if (stations < 1) stations = 1;
  return production.tofloat() * RAIL_FILL_TARGET_RATING / (100.0 * stations);
}

/* RAIL-GROW : l'offre reelle d'un cycle et demi depasse ce que la rame emporte par voyage. Sans
 * ce test, tout stock d'un wagon a la gare (etat normal juste avant le retour de la rame)
 * ajouterait un wagon par trimestre jusqu'au bout du quai. */
function OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)
{
  /* Deux rames pleines a quai : preuve directe, meme si l'industrie est partagee ou inconnue. */
  if (capacity > 0 && waiting >= 2 * capacity) return true;
  if (wagon == null || wagon.capacity <= 0) return false;
  return OpexRailGrowUnits(line, vehicle, wagon, number) > number * wagon.capacity;
}

/* Offre reelle d'un cycle et demi a la vitesse de la rame en service (`number`
 * wagons), en unites de cargaison ; -1 si elle ne se calcule pas. Partagee par
 * OpexRailGrowWants et RAIL-PLATFORM-EXTEND (journal des grandeurs comparees). */
function OpexRailGrowUnits(line, vehicle, wagon, number)
{
  local current = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  if (current == null || wagon == null || wagon.capacity <= 0) return -1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(current, wagon, number, distance);
  if (speed <= 0) return -1;
  local cycleDays = 2.0 * distance.tofloat() / (0.036 * speed);
  return OpexRailGrowMonthly(line) * cycleDays * RAIL_FILL_CYCLES / (2.0 * 30.0);
}

/* Grandeurs comparees par OpexRailGrowWants, pour un journal why=no_want. */
function OpexRailGrowWantsFields(line, vehicle, wagon, number, waiting, capacity)
{
  return " waiting=" + waiting + " capacity=" + capacity
      + " units=" + OpexRailGrowUnits(line, vehicle, wagon, number).tointeger()
      + " carried=" + number * wagon.capacity + " monthly=" + OpexRailGrowMonthly(line).tointeger();
}

/* Locomotive que RAIL-GROW retiendrait pour une rame de `n` wagons (rame en
 * service a `number`). Pour un wagon de plus, utiliser OpexRailGrowSelectLine (stock
 * et kDec), au-dela par OpexRailFillPlan (memes arguments que lui). null = aucune
 * locomotive ne satisfait la regle de traction (motif de journal reason=traction). */
function OpexRailGrowEquipment(line, vehicle, wagon, number, n, waiting, kDec)
{
  if (n == number + 1)
    return OpexRailGrowSelectEquipment(line, vehicle, wagon, n, false, waiting, kDec);
  return OpexRailGrowSelectEquipment(line, vehicle, wagon, n);
}

/* RAIL-PLATFORM-EXTEND >= 2 : date (line.railGrowWant, sauvegardee avec la
 * ligne) du dernier balayage ou l'evaluation de la demande (OpexRailGrowWants)
 * voulait des wagons, aux memes gardes que OpexRailGrowSelectLine (rame homogene de la
 * cargaison, stock d'au moins un wagon). Pris avant le quota par ligne et que la
 * rame soit au plafond ou non. Le calcul de croissance ne juge pas la demande d'une rame au
 * plafond. Les mois productifs d'une industrie secondaire restent ainsi notes. */
function OpexRailGrowNoteWant(line, date)
{
  local vehicle = line.vehicles[0];
  if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetVehicleType(vehicle) != AIVehicle.VT_RAIL) return;
  local number = AIVehicle.GetNumWagons(vehicle) - 1;
  if (number < 1) return;
  local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
  if (!AIEngine.IsWagon(wagonId) || AIEngine.GetCargoType(wagonId) != line.cargo) return;
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return;
  local waiting = AIStation.GetCargoWaiting(station, line.cargo);
  local capacity = AIVehicle.GetCapacity(vehicle, line.cargo);
  local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
  if (wagon == null || capacity <= 0 || wagon.capacity <= 0 || waiting < wagon.capacity) return;
  if (OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)) line.rawset("railGrowWant", date);
}

/* RAIL-GROW, journal de decision : motifs partiels du balayage des lignes a une rame.
 * Ne reproduit pas toutes les gardes de croissance. OpexRailGrowIndustry peut mettre
 * a jour le cache railGrowIndustry de la ligne. */
function OpexRailGrowDiag(owner, state, date, kDec)
{
  local counts = { lines = 0, no_profit = 0, quota = 0, no_wait = 0, at_limit = 0, stopped = 0,
                   no_want = 0, ok = 0, other = 0 };
  local mark = OpexOpsMeasureBegin();
  local details = 0;
  foreach (line in owner._lines) {
    if (!("mode" in line) || line.mode != "rail" || !("kind" in line) || line.kind != "freight"
        || !("platformLength" in line) || !("depot" in line) || !("distance" in line)
        || line.vehicles.len() != 1 || line.trains != 1) continue;
    counts.lines++;
    if (!("lastProfit" in line) || line.lastProfit <= 0) { counts.no_profit++; continue; }
    if ((line.lineId in state.dates) && date < state.dates[line.lineId]) { counts.quota++; continue; }
    local vehicle = line.vehicles[0];
    if (line.depot == null || !AIRail.IsRailDepotTile(line.depot)
        || !AIVehicle.IsValidVehicle(vehicle) || (("railLoop" in line) && line.railLoop == 1)) {
      counts.other++; continue;
    }
    local number = AIVehicle.GetNumWagons(vehicle) - 1;
    if (number < 1) { counts.other++; continue; }
    local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
    local station = AIStation.GetStationID(line.stationA);
    if (!AIEngine.IsWagon(wagonId) || !AIStation.IsValidStation(station)) { counts.other++; continue; }
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    local capacity = AIVehicle.GetCapacity(vehicle, line.cargo);
    local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
    local maxWagons = OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line));
    local tag = "";
    if (wagon == null || capacity <= 0 || waiting < wagon.capacity) { counts.no_wait++; tag = "no_wait"; }
    else if (number >= maxWagons) { counts.at_limit++; continue; }
    else if (("railGrowStop" in line) && date < line.railGrowStop) { counts.stopped++; continue; }
    else if (!OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)) { counts.no_want++; tag = "no_want"; }
    else { counts.ok++; tag = "ok"; }
    if (tag != "no_wait" && details < 3) {
      details++;
      local industry = OpexRailGrowIndustry(line);
      OpexDecide("RGROW_LINE", "line=" + line.lineId + " state=" + tag + " waiting=" + waiting
          + " capacity=" + capacity + " wagons=" + number + " max=" + maxWagons
          + " industry=" + industry + " production=" + OpexRailGrowProduction(line)
          + " stations=" + (AIIndustry.IsValidIndustry(industry) ? AIIndustry.GetAmountOfStationsAround(industry) : -1)
          + " monthly=" + OpexRailGrowMonthly(line).tointeger() + " distance=" + line.distance);
    }
  }
  OpexDecide("RGROW_SCAN", "cash=" + OpexAvailableCapital() + " lines=" + counts.lines
      + " no_profit=" + counts.no_profit + " quota=" + counts.quota + " no_wait=" + counts.no_wait
      + " at_limit=" + counts.at_limit + " stopped=" + counts.stopped + " no_want=" + counts.no_want
      + " ok=" + counts.ok + " other=" + counts.other + " diag_ops=" + OpexOpsMeasureEnd(mark));
}

/* RAIL-GROW : la rame unique d'une ligne fret peut encore recevoir des wagons sur son quai.
 * railGrowStop date un refus de traction : la ligne retrouve alors les autres leviers (ligne
 * soeur, boucle) au lieu d'attendre un wagon impossible. */
function OpexRailGrowCanFill(line)
{
  if (line == null || !("kind" in line) || line.kind != "freight"
      || !("platformLength" in line) || !("wagons" in line)
      || !("vehicles" in line) || line.vehicles == null || line.vehicles.len() != 1) return false;
  if (("railGrowStop" in line) && AIDate.GetCurrentDate() < line.railGrowStop) return false;
  return line.wagons < OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(line));
}

/* Wagons vises : fret capte a la note cible pendant 1,5 cycle aller-retour,
 * pour qu'une rame reste en chargement pendant que la precedente roule
 * (note de prise en charge) sans attendre indefiniment un plein. */
function OpexRailFillTarget(line, wagon, number, maxWagons, speed)
{
  local production = OpexRailGrowProduction(line);
  if (production <= 0 || wagon.capacity <= 0 || speed <= 0) return number + 1;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local cycleDays = 2.0 * distance.tofloat() / (0.036 * speed);
  if (cycleDays < 1) cycleDays = 1;
  local monthly = OpexRailGrowMonthly(line);
  local units = monthly * cycleDays * RAIL_FILL_CYCLES / (2.0 * 30.0);
  local target = OpexCeilDiv(units, wagon.capacity);
  if (target < number + 1) target = number + 1;
  if (target > maxWagons) target = maxWagons;
  return target;
}

/* Plus grande taille <= cible qu'une locomotive tient avec un debit accru
 * et que la caisse couvre l'achat et la reserve de la rame. null conserve l'ajout d'un wagon.
 * Entretien de la rame visee sur le delai de retour de la rame en service. */
function OpexRailFillPlan(line, vehicle, wagon, number, maxWagons, waiting = 0, kDec = -1)
{
  local current = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  if (current == null) return null;
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(current, wagon, number, distance);
  local target = OpexRailFillTarget(line, wagon, number, maxWagons, speed);
  local leadDays = OpexRailGrowReturnDays(line, vehicle, wagon, number);
  local highest = number;
  /* Only the wagon bill is guaranteed monotone. The planner may change the engine
   * or reject a project on throughput/score. Bisect the necessary cash
   * bound, then check actual equipment from the largest survivor down. */
  local low = number + 1, high = target;
  local funds = OpexAvailableCapital();
  while (low <= high) {
    local mid = low + (high - low) / 2;
    if (mid * wagon.price <= funds) { highest = mid; low = mid + 1; }
    else high = mid - 1;
  }
  for (local n = highest; n > number; n--) {
    local equipment = OpexRailGrowEquipment(line, vehicle, wagon, number, n, waiting, kDec);
    if (equipment == null) continue;
    local loco = OpexLocoReplaceBuildSpec(equipment.engine, line.cargo, false);
    if (loco == null) continue;
    local price = OpexRailGrowConsistPrice(loco, wagon, n);
    local reserve = OpexRailGrowRunningReserve(OpexRailGrowConsistAnnualCost(loco, wagon, n, line, false), leadDays);
    if (OpexAvailableCapital() < price + reserve) continue;
    OpexRailFillLog(line, "action=plan old_wagons=" + number + " target=" + target
        + " chosen=" + n + " max=" + maxWagons
        + " production=" + OpexRailGrowProduction(line)
        + " speed=" + speed.tointeger() + " new_speed=" + equipment.speed.tointeger()
        + " price=" + price);
    return { number = n, equipment = equipment };
  }
  OpexRailFillLog(line, "action=fallback_plus_one old_wagons=" + number
      + " target=" + target + " max=" + maxWagons);
  return null;
}

/* Memes fenetres qu'OpexRailDensifyArrivals (rail_densify.nut).
 * Intervalle des revues par OpexRailGrowSelectLine (demi-mois de 28 jours), puis deux mois de
 * 30 jours d'OpexRailGrowUnits. Mois moyen sur quatre ans (3*365+366)/48,
 * OpenTTD 15.3, src/timer/timer_game_common.h, TimerGameConst. */
const RAIL_GROW_SAMPLE_DAYS = 14;
const RAIL_GROW_SAMPLE_MAX_DAYS = 60;
const RAIL_GROW_MONTH_DAYS = 30.4375;

/* La table ne contient que des entiers. Synchroniser ce seul champ avec
 * la copie superficielle d'OpexSaveProjectLine, sans l'invalider.
 * OpexSaveProjectionInvalidate et _refreshSaveProjection conservent
 * soit le cache courant, soit son secours (plafond MAX_SL_OPS de Save). */
function OpexRailGrowStoreSample(owner, line, sample)
{
  local cache = owner._saveProjection;
  if (cache == null) cache = owner._saveProjectionPrev;
  local copy = cache != null && (line in cache) ? cache[line] : null;
  if (sample != null) {
    line.rawset("railGrowSample", sample);
    if (copy != null) copy.rawset("railGrowSample", sample);
  } else {
    delete line.railGrowSample;
    if (copy != null && ("railGrowSample" in copy)) delete copy.railGrowSample;
  }
}

/* Le second train peut disparaitre avant le prochain releve. Purger des
 * l'adoption, avant que le remplacement de la rame ne bascule la projection en copie de secours. */
function OpexRailGrowAdoptTrain(owner, line, pending)
{
  if ("railGrowSample" in line) OpexRailGrowStoreSample(owner, line, null);
  OpexRailGrowAdoptBase(owner, line, pending);
  if (("railFill" in pending) && pending.railFill) line.rawset("railFill", true);
}

/* Le calcul de croissance ne dimensionne qu'une rame unique. Ne jamais reutiliser
 * l'encours d'un autre train, meme dans la quinzaine ou apres Load. */
function OpexRailGrowSampleArrivals(owner, line, date)
{
  if (line.vehicles.len() != 1 || line.trains != 1 || !AIVehicle.IsValidVehicle(line.vehicles[0])) {
    if ("railGrowSample" in line) OpexRailGrowStoreSample(owner, line, null);
    return;
  }
  local vehicle = line.vehicles[0];
  local old = ("railGrowSample" in line) ? line.railGrowSample : null;
  if (old != null && (!("vehicle" in old) || old.vehicle != vehicle)) old = null;
  if (old != null && date - old.date < RAIL_GROW_SAMPLE_DAYS) return;
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return;
  local waiting = AIStation.GetCargoWaitingFrom(station, station, line.cargo);
  local onboard = AIVehicle.GetCargoLoad(vehicle, line.cargo);
  local rate = 0, expiry = date;
  if (old != null) {
    local days = date - old.date;
    local received = waiting - old.stock + max(0, onboard - old.onboard);
    if (days <= RAIL_GROW_SAMPLE_MAX_DAYS && received > 0) {
      rate = (received * RAIL_GROW_MONTH_DAYS / days).tointeger();
      expiry = date + RAIL_GROW_SAMPLE_MAX_DAYS;
    } else if (date <= old.until) {
      rate = old.rate;
      expiry = old.until;
    }
  }
  OpexRailGrowStoreSample(owner, line, {vehicle = vehicle, date = date, stock = waiting,
      onboard = onboard, rate = rate, until = expiry});
}

function OpexRailGrowMonthly(line)
{
  local production = OpexRailGrowProduction(line);
  if (production <= 0) return 0.0;
  local industry = OpexRailGrowIndustry(line);
  local stations = max(1, AIIndustry.GetAmountOfStationsAround(industry));
  local target = production.tofloat() * RAIL_FILL_TARGET_RATING / 100.0;
  local equal = target / stations;
  local sample = ("railGrowSample" in line) ? line.railGrowSample : null;
  if (stations == 1 || sample == null || !("vehicle" in sample) || line.vehicles.len() != 1
      || line.trains != 1 || sample.vehicle != line.vehicles[0] || sample.rate <= 0
      || AIDate.GetCurrentDate() > sample.until) return equal;
  /* Une livraison entre deux releves masque les chargements. La borne
   * observee peut relever le partage egal, dans la limite de la production. */
  local transported = AIIndustry.GetLastMonthTransported(industry, line.cargo);
  if (transported <= 0) return equal;
  local observed = target * min(sample.rate, transported) / transported;
  return observed > equal ? observed : equal;
}

/* Controle de chaque ligne de fret a rame unique avant d'appliquer le quota.
 * La reservation de RAIL-DENSIFY garde la priorite. */
function OpexRailGrowLineReserved(line)
{
  if (::OpexIsRailGrowLineReserved(line)) return true;
  OpexRailGrowSampleArrivals(this.growOwner, line, this.growDate);
  return false;
}

/* Squirrel transmet la table receveuse aux appels imbriques. Specialiser
 * uniquement ce balayage, sans changer les globales en cours d'execution.
 * Le fret longue distance garde l'offre de base jusque dans OpexEstimRailGrowProject et ne fait
 * aucun releve pendant sa tranche de LONG_GOODS_SLICE_OPS opcodes. */
function OpexRailGrowSelectLine(owner, year, checkGoodsInput = false)
{
  local scan = { select = OpexRailGrowSelectBase };
  if (checkGoodsInput) scan.OpexRailGrowMonthly <- OpexRailGrowMonthlyBase;
  else {
    scan.growOwner <- owner;
    scan.growDate <- AIDate.GetCurrentDate();
    scan.OpexIsRailGrowLineReserved <- OpexRailGrowLineReserved;
  }
  return scan.select(owner, year, checkGoodsInput);
}
