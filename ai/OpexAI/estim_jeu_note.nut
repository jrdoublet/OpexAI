// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* estim_jeu 1. Station neuve, rame neuve : OpenTTD 15.3 economy.cpp:1749,
 * 1761-1762 (vitesse limite, pas la vitesse de marche), station_cmd.cpp:
 * 4020,4048-4077. Comme OpexRailServiceRatingEndRating, faute de stock
 * observe, demi-rame en moyenne et moitie du stock par destination.
 * Dimensionnement, voyageurs et fret mixte. Pour le fret simple a une
 * rame, le cycle de chargement remplace cette note au classement. */
function OpexJeuNotePct(speed, capacity, absence, statue, agePoints = null)
{
  if (agePoints == null) agePoints = OpexRailServiceRatingAgePoints(0);
  local points = OpexRailServiceRatingSpeedPoints(speed) + agePoints
      + OpexRailServiceRatingStockPoints(capacity / 4.0) + OpexPickupRatingPoints(absence) + statue;
  if (points <= 0) return 0.0;
  if (points >= RAIL_SERVICE_RATING_MAX) return 100.0;
  return points * 100.0 / RAIL_SERVICE_RATING_MAX;
}

/* L'environnement est propre a cet appel. La reference, la rame corrigee,
 * puis le cas echeant la rame mixte passent toutes par le meme calcul C41.
 * Une rame mixte impossible ne remplace jamais la derniere rame viable. */
function OpexJeuNoteSpeed(loco, wagon, n, distance, profile = null, cruise = null,
    freight = false, detail = false, acceleration = false, measure = false)
{
  local speed = ::OpexRailEffectiveSpeed(loco, wagon, n, distance, profile, cruise,
      freight, detail, acceleration, measure);
  if (speed >= 1) {
    local limit = OpexJeuCycleLimit(loco, wagon);
    if (this.extra != null && this.sizing >= 3) {
      local second = OpexJeuCycleLimit(loco, this.extra);
      if (second < limit) limit = second;
    } else {
      this.capacity = n * wagon.capacity;
    }
    this.limit = limit;
    this.wagonCapacity = wagon.capacity;
    this.loco = loco;
  }
  return speed;
}

// economy.nut:290,315,349 : deux dimensionnements du premier cargo puis
// celui du second. Seul un appel de vitesse apres ce dernier les combine.
function OpexJeuNoteSize(a, b)
{
  this.sizing++;
  return ::OpexCeilDiv(a, b);
}

function OpexJeuNoteRating(absence)
{
  return OpexJeuNotePct(this.limit, this.capacity, absence, this.statue);
}

// Comme au site (OpexJeuPaxValue), repartir les trois primes sur la vie
// du moteur retenu a chaque etape, y compris pour dimensionner le courrier.
function OpexJeuNotePaxRating(absence)
{
  return OpexJeuNotePct(this.limit, this.capacity, absence, this.statue,
      OpexJeuCycleAgePoints(this.loco.ageYears));
}

function OpexJeuNoteScope(statue = 0)
{
  return { OpexRailEffectiveSpeed = OpexJeuNoteSpeed, OpexStationRatingForHeadway = OpexJeuNoteRating,
      limit = 0, capacity = 0, statue = statue, extra = null, sizing = 0,
      wagonCapacity = 0, loco = null };
}

function OpexJeuNoteEconomics(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength = 0,
    routeDistance = null, profile = null, cruiseCache = null, wagonOverride = null,
    locoChoicesOverride = null, secondary = null, longGood = false)
{
  local env = OpexJeuNoteScope(("noteStatue" in this) ? this.noteStatue : 0);
  if ((ESTIM_JEU & (4096 | 16)) == (4096 | 16) && kind == "pax"
      && ((fixedPlatformLength <= 0 && routeDistance == null) || ("noteAgeQuai" in this)))
    env.OpexStationRatingForHeadway = OpexJeuNotePaxRating;
  if (secondary != null && secondary.monthly > 0 && (secondary.cargo in catalog.wagonByCargo)) {
    env.extra = catalog.wagonByCargo[secondary.cargo];
    env.OpexCeilDiv <- OpexJeuNoteSize;
  }
  local e = OpexJeuNoteOriginal.bindenv(env)(catalog, cargo, distance, monthlyUnits, kind, fixedPlatformLength,
      routeDistance, profile, cruiseCache, wagonOverride, locoChoicesOverride, secondary, longGood);
  // Conserver le choix de rame. Le plein chargement d'un seul cargo
  // determine la date de depart, contrairement au cas mixte FULL_LOAD_ANY.
  if (e == null || kind != "freight" || e.trains != 1 || monthlyUnits <= 0 ||
      (("wagons2" in e) && e.wagons2 > 0)) return e;
  local stop = OpexJeuCycleStop(env.wagonCapacity, e.perTrain);
  // Meme duree d'amortissement que economy.nut:393, apres dimensionnement.
  local life = env.loco.ageYears > 0 ? env.loco.ageYears : 20;
  local cycle = OpexJeuCycleRated(monthlyUnits, e.perTrain, 2 * e.oneWayDays + stop,
      env.limit, OpexJeuCycleAgePoints(life), env.statue, stop);
  e.tripsPerMonth = OpexEstimDaysPerMonth() / (2 * (e.oneWayDays + stop));
  e.monthlyCapacity = e.tripsPerMonth * e.perTrain;
  e.stationRating = cycle.rating;
  e.offered = monthlyUnits * cycle.rating / 100.0;
  e.trainsForVolume = OpexCeilDiv(e.offered, e.monthlyCapacity);
  local delivered = cycle.monthly < e.monthlyCapacity ? cycle.monthly : e.monthlyCapacity;
  e.carried = delivered.tointeger(); // predCarried reste entier en sauvegarde.
  e.incomeDays = OpexCeilDiv(e.oneWayDays + cycle.wait, 1);
  e.revenueAnnual = (12 * delivered * OpexCargoIncomeUnit(cargo, distance, e.incomeDays)).tointeger();
  e.profitAnnual = e.revenueAnnual - e.runningAnnual - e.amortAnnual;
  e.immobilise = TRANSIT_COST_PERMILLE > 0
      ? (e.revenueAnnual * e.headwayDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
  local total = e.capital + e.immobilise;
  e.roi = e.profitAnnual > 0 && total > 0 ? (e.profitAnnual * 1000) / total : 0;
  return e;
}

// Le type de gare et son emplacement ne sont connus qu'apres la recherche.
function OpexJeuNoteStatue(site)
{
  local town = ("stationId" in site) && AIStation.IsValidStation(site.stationId)
      ? AIStation.GetNearestTown(site.stationId) : AITile.GetClosestTown(site.anchor);
  return AITown.IsValidTown(town) && AITown.HasStatue(town) ? RAIL_SERVICE_RATING_STATUE : 0;
}

function OpexJeuNoteAgeWithStatue(age)
{
  return ::OpexRailServiceRatingAgePoints(age) + this.noteStatue;
}

function OpexJeuNoteFinal(cat, cargo, distance, monthly, kind, length, travel, profile, cruise,
    wagon, locos, secondary, longGood)
{
  local bonus = OpexJeuNoteStatue(this.route.planA);
  if (kind == "pax") bonus = (bonus + OpexJeuNoteStatue(this.route.planB)) / 2.0;
  local env = { noteStatue = bonus };
  // La recherche de composition voyageurs mesure deja age, vitesse et stock.
  // Lui ajouter seulement la statue, y compris au solveur de chargement.
  if (this.consist && kind == "pax") {
    env.OpexLineEconomicsBeforeConsist <- OpexJeuNoteEconomics;
    env.OpexRailServiceRatingAgePoints <- OpexJeuNoteAgeWithStatue;
    env.OpexConsistPick <- ::OpexConsistPick;
    env.OpexConsistService <- ::OpexConsistService;
  }
  local result = ::OpexLineEconomics.bindenv(env)(cat, cargo, distance, monthly, kind, length, travel,
      profile, cruise, wagon, locos, secondary, longGood);
  if (!this.consist && kind == "pax" && result != null && length > 0 && travel != null
      && (ESTIM_JEU & (16 | 4096 | 8192)) == (16 | 4096 | 8192))
    return OpexJeuRameFinale(result, bonus, cat, cargo, distance, monthly, length, travel,
        profile, cruise, wagon, locos, secondary);
  return result;
}

function OpexJeuNoteAssemble(catalog, candidate, plan, search)
{
  local env = { route = plan, OpexLineEconomics = OpexJeuNoteFinal, consist = OpexJeuNoteHasConsist };
  local result = OpexJeuNoteOriginalAssemble.bindenv(env)(catalog, candidate, plan, search);
  return result;
}

// Les bornes d'elagage ne doivent plus supposer que la note plafonne
// a 32,5 + 130. Le dimensionnement de reference de L4 reste exact.
function OpexJeuNoteMax(absence) { return 100.0; }

function OpexJeuNoteEnvelope(cat, cargo, d, cruise)
{
  local env = OpexJeuNoteScope();
  local result = OpexJeuNoteOriginalEnvelope.bindenv(env)(cat, cargo, d, cruise);
  return result;
}

/* catalog.nut:119-162 et 182-200. Garder son echantillon, son trajet et
 * ses couts. Utiliser la production brute et la note de chaque composition
 * au lieu d'une production pre-divisee par deux et d'un bonus relatif. */
function OpexJeuNoteFlow(cargo)
{
  local total = 0;
  local n = 0;
  local producers = AIIndustryList_CargoProducing(cargo);
  for (local i = producers.Begin(); !producers.IsEnd() && n < 16; i = producers.Next()) {
    total += AIIndustry.GetLastMonthProduction(i, cargo);
    n++;
  }
  if (n == 0) {
    local towns = AITownList();
    for (local t = towns.Begin(); !towns.IsEnd() && n < 16; t = towns.Next()) {
      total += AITown.GetLastMonthProduction(t, cargo);
      n++;
    }
  }
  if (n == 0 || total <= 0) return 0.0;
  return total.tofloat() / n * 12;
}

function OpexJeuNoteScore(loco, wagon, wagons, cargo, distance, cache, flow, infra)
{
  local v = OpexRailEffectiveSpeed(loco, wagon, wagons, distance, null, cache, false, false, true, false);
  if (v < 1) return null;
  local oneWay = distance.tofloat() / (0.036 * v);
  /* Rampes : une part RAIL_GRADE_FRACTION du trajet est parcourue a la vitesse soutenable en montee
   * (pente du reglage de partie). Une rame incapable de monter est ecartee. */
  local steep = OpexRailGradeSteepness();
  if (steep > 0) {
    local gradeKey = "g|" + loco.id + "|" + wagon.id + "|" + wagons;
    local vg = 0;
    if (gradeKey in cache) vg = cache[gradeKey];
    else { vg = OpexRailGradeCruise(loco, wagon, wagons, steep); cache.rawset(gradeKey, vg); }
    if (vg < 1) return null;
    oneWay = distance * (1.0 - RAIL_GRADE_FRACTION) / (0.036 * v) + distance * RAIL_GRADE_FRACTION / (0.036 * vg);
  }
  if (oneWay < 1) oneWay = 1.0;
  local days = oneWay.tointeger();
  if (days < oneWay) days++;
  local legs = AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS) ? 2 : 1;
  local units = wagons * wagon.capacity;
  /* Une automotrice (capacite propre) ne compte sa capacite que pour son propre cargo. */
  if (("capacity" in loco) && loco.capacity > 0 && loco.cargo == cargo) units += loco.capacity;
  local stop = legs == 1 ? OpexJeuCycleStop(wagon.capacity, units) : OpexRailStationDwellDays(wagon) / 2;
  local capacity = legs * 365.0 / (2 * (oneWay + stop)) * units;
  local vmax = OpexJeuCycleLimit(loco, wagon);
  local life = loco.ageYears > 0 ? loco.ageYears : 20;
  local rated = 0.0;
  if (legs == 1 && flow > 0) {
    local service = OpexJeuCycleRated(flow / 12.0, units, 2 * oneWay + stop, vmax,
        OpexJeuCycleAgePoints(life), 0, stop);
    days = OpexCeilDiv(oneWay + service.wait, 1);
    rated = service.monthly * 12;
  } else {
    rated = flow * OpexJeuNotePct(vmax, units, 2 * oneWay, 0) / 100.0;
  }
  local carried = rated < capacity ? rated : capacity;
  local wagonLife = wagon.ageYears > 0 ? wagon.ageYears : 20;
  local profit = carried * AICargo.GetCargoIncome(cargo, distance, days)
      - loco.runningCost - loco.price.tofloat() / life
      - wagons * (wagon.runningCost + wagon.price.tofloat() / wagonLife);
  local capital = OpexRailLineCapital(infra, distance, wagons) + loco.price + wagons * wagon.price;
  if (capital <= 0) return null;
  return profit / capital;
}

::OpexRailReferenceFlow = OpexJeuNoteFlow;
::OpexRailLocoScore = OpexJeuNoteScore;
::OpexJeuNoteHasConsist <- "OpexLineEconomicsBeforeConsist" in this;
if (OpexJeuNoteHasConsist) {
  ::OpexJeuNoteOriginal <- OpexLineEconomicsBeforeConsist;
  ::OpexLineEconomicsBeforeConsist = OpexJeuNoteEconomics;
} else {
  ::OpexJeuNoteOriginal <- OpexLineEconomics;
  ::OpexLineEconomics = OpexJeuNoteEconomics;
}
::OpexJeuNoteOriginalAssemble <- OpexAssembleRailRoute;
::OpexAssembleRailRoute = OpexJeuNoteAssemble;
::OpexJeuNoteBounds <- { OpexStationRatingForHeadway = OpexJeuNoteMax };
if ("OpexRailRevenueBound" in this) {
  ::OpexRailRevenueBound = OpexRailRevenueBound.bindenv(OpexJeuNoteBounds);
}
if ("OpexRailRevenueBoundMail" in this) {
  ::OpexRailRevenueBoundMail = OpexRailRevenueBoundMail.bindenv(OpexJeuNoteBounds);
}
if ("OpexNextSkipFreight" in this) {
  ::OpexNextSkipFreight = OpexNextSkipFreight.bindenv(OpexJeuNoteBounds);
}
if ("OpexLotProfile" in this) {
  ::OpexLotProfile = OpexLotProfile.bindenv(OpexJeuNoteBounds);
}
if ("OpexFreightBelowFloor" in this) {
  ::OpexFreightBelowFloor = OpexFreightBelowFloor.bindenv(OpexJeuNoteBounds);
}
if ("OpexFreightEnvelope" in this) {
  ::OpexJeuNoteOriginalEnvelope <- OpexFreightEnvelope;
  ::OpexFreightEnvelope = OpexJeuNoteEnvelope;
}
