// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Avions postaux sur les lignes aeriennes existantes. L'achat ne vise que
 * le surplus de courrier et un creneau libre apres croissance voyageurs.
 * Si celle-ci reclame ensuite le creneau, le postal le moins rentable est revendu.
 * Registre : line.mailPlanes (IDs entiers), distinct de line.vehicles. Les modeles pax
 * (V161/C121, V252), le service, la collecte et les revues de flotte ne voient donc pas
 * les avions postaux ; seuls les plafonds par ligne et par aeroport les comptent
 * (OpexAirMailCount). Revue mensuelle, une seule action a la fois pour la compagnie.
 * Tout champ persiste est entier ou chaine (les flottants imbriques ne sont pas convertis
 * par OpexSaveProjectLine). Sans SAVE_FULL_STATE les lignes ne sont pas sauvees : inactif. */

/* Calendrier OpenTTD : douze mois par an (GetCargoIncome et les profits sont annuels). */
AIR_MAIL_MONTHS_PER_YEAR <- 12;
AIR_SCRAP_ROUTE_ORDERS <- 2; // un ordre par terminus
/* DistributionType::DT_MANUAL (linkgraph_type.h) : sans cargodist, le courrier attendu
 * n'a pas de prochain arret et GetCargoWaiting le compte entier. */
AIR_MAIL_DT_MANUAL <- 0;

/* day : dernier jour traite ; month : dernier mois revu ; line : ligne de l'action en cours
 * (null apres un chargement : retrouvee une fois par balayage, scanned) ; release : ligne dont
 * la croissance pax bute sur un creneau postal (refus C), non persistee : le refus se repete
 * au passage suivant de la croissance pax. */
AIR_MAIL_STATE <- { day = -1, month = -1, line = null, scanned = false, release = null };

/* Lot O, bit 2097152. OpexD3Queue filtre la file triee par rendement
 * decroissant sans la reordonner. Le cumul d'indice zero est la sentinelle.
 * La recherche inclut tous les ex aequo voyageurs, comme OpexD3Reserve. */
function OpexMailReserveByScanBinary(queue, ret)
{
  local last = queue.len() - 1;
  if (last == 0 || queue[1].ret < ret) return queue[0];
  if (queue[last].ret >= ret) return queue[last];
  local first = 1;
  while (last - first > 1) {
    local mid = (first + last) / 2;
    if (queue[mid].ret >= ret) first = mid;
    else last = mid;
  }
  return queue[first];
}

function OpexAirMailLog(action, line, engine, waitingA, waitingB, cap, deltaP, reason, extra = "")
{
  if (!DECISION_LOG) return;
  OpexDecide("AIR_MAIL_PLANE", "action=" + action + " line=" + (("lineId" in line) ? line.lineId : -1)
      + " engine=" + engine + " waiting_a=" + waitingA + " waiting_b=" + waitingB
      + " cap=" + cap + " deltaP=" + deltaP + " reason=" + reason + extra);
}

/* Avions postaux vivants a inclure dans les plafonds de task_air et task_projects. */
function OpexAirMailCount(line)
{
  if (line == null || !("mailPlanes" in line) || line.mailPlanes == null) return 0;
  local count = 0;
  foreach (v in line.mailPlanes) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) count++;
  }
  return count;
}

// OpexAirSelectReplacement installe le proprietaire au demarrage de l'IA.
OPEX_SAVE_OWNER <- null;
function OpexAirMailDropProjection(line)
{
  if (OPEX_SAVE_OWNER != null && OPEX_SAVE_OWNER._saveProjection != null)
    OpexSaveProjectionDrop(OPEX_SAVE_OWNER, line);
}

/* Champs crees une fois puis modifies en place : la projection de sauvegarde mensuelle
 * (copie superficielle) partage ainsi tableau et table avec la ligne vivante. */
function OpexAirMailInitLine(line)
{
  // Save may interrupt either rawset below. Only the last field proves completion.
  if ("airMailAction" in line) return false;
  OpexAirMailDropProjection(line);
  if (!("mailPlanes" in line)) line.rawset("mailPlanes", []);
  if (!("airMailReplace" in line)) line.rawset("airMailReplace", 0);
  line.rawset("airMailAction", { kind = "", vehicle = -1, since = 0, deadline = 0, gain = 0,
      paxRevenue = 0, curMail = 0, newCap = 0 });
  return true;
}

function OpexAirMailActionClear(line)
{
  local act = line.airMailAction;
  if ("unloadPeer" in act) delete act.unloadPeer;
  if ("unloadOrders" in act) delete act.unloadOrders;
  act.kind = "";
  act.vehicle = -1;
  if (AIR_MAIL_STATE.line == line) AIR_MAIL_STATE.line = null;
}

/* Courrier en attente a la gare `station` pour l'autre extremite `other`. Sous cargodist,
 * seul le courrier dont le prochain arret est `other` ou indetermine peut monter. */
function OpexAirMailWaiting(station, other, mail)
{
  local setting = "linkgraph.distribution_mail";
  if (!AIGameSettings.IsValid(setting) || AIGameSettings.GetValue(setting) == AIR_MAIL_DT_MANUAL)
    return AIStation.GetCargoWaiting(station, mail);
  return AIStation.GetCargoWaitingVia(station, other, mail)
      + AIStation.GetCargoWaitingVia(station, AIStation.STATION_INVALID, mail);
}

/* Duree d'une rotation (jours) : modele physique C121 et retards de hub mesures. */
function OpexAirMailRoundTripFallback(line, engine, cache)
{
  local key = line.lineId + "|" + engine;
  if (key in cache) return cache[key];
  local oneWay = OpexAirProbePhysicalOneWay(line, engine);
  local trip = -1.0;
  if (oneWay > 0.0) {
    trip = 2.0 * oneWay + OpexAirHubDelayDays(AIStation.GetStationID(line.stationA))
        + OpexAirHubDelayDays(AIStation.GetStationID(line.stationB));
  }
  cache.rawset(key, trip);
  return trip;
}

// OpexAirPhysicalOneWayDaysBySpeed: only flight time depends on distance.
// Keep its exact division (0.036 tiles/day per km/h), then its minimum
// of one day. The cache belongs to one review, as do the hub delays.
const MAIL_FLIGHT_TILES_PER_DAY_PER_KMH = 0.036;
function OpexAirMailRoundTrip(line, engine, cache)
{
  local key = line.lineId + "|" + engine;
  if (key in cache) return cache[key];
  if (!("distance" in line) || line.distance <= 0 || !AIEngine.IsValidEngine(engine))
    return OpexAirMailRoundTripFallback(line, engine, cache);
  local a = line.stationA, b = line.stationB;
  local typeA = AIAirport.IsAirportTile(a) ? AIAirport.GetAirportType(a) : AIAirport.AT_SMALL;
  local typeB = AIAirport.IsAirportTile(b) ? AIAirport.GetAirportType(b) : AIAirport.AT_SMALL;
  local speed = AIEngine.GetMaxSpeed(engine);
  if (speed <= 0) return OpexAirMailRoundTripFallback(line, engine, cache);
  local pair = "taxi|" + speed + "|" + typeA + "|" + typeB;
  if (!(pair in cache))
    cache.rawset(pair, OpexAirPhysicalOneWayDaysBySpeed(line.distance, speed, typeA, typeB).maneuverDays);
  local oneWay = line.distance.tofloat() / (MAIL_FLIGHT_TILES_PER_DAY_PER_KMH * speed.tofloat()) + cache[pair];
  if (oneWay < 1.0) oneWay = 1.0;
  local trip = 2.0 * oneWay + OpexAirHubDelayDays(AIStation.GetStationID(a))
      + OpexAirHubDelayDays(AIStation.GetStationID(b));
  cache.rawset(key, trip);
  return trip;
}

/* Capacite postale mensuelle offerte a la gare `station` par toutes les lignes air qui la
 * desservent (avions pax : soute postale ; avions postaux : soute entiere). */
function OpexMailOutflowScan(lines, station, mail, cache)
{
  local monthDays = OpexEstimDaysPerMonth();
  local total = 0.0;
  foreach (line in lines) {
    local fleet = line.vehicles;
    local passengers = true;
    while (true) {
      foreach (v in fleet) {
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
        local capacity = AIVehicle.GetCapacity(v, mail);
        if (capacity <= 0) continue;
        local trip = OpexAirMailRoundTrip(line, AIVehicle.GetEngineType(v), cache);
        if (trip > 0.0) total += capacity.tofloat() * monthDays / trip;
      }
      if (!passengers || !("mailPlanes" in line) || line.mailPlanes == null) break;
      passengers = false;
      fleet = line.mailPlanes;
    }
  }
  return total;
}

/* Surplus postal mensuel d'une extremite : le courrier que les avions deja en ligne
 * n'emportent pas (les avions pax de 1930 ont une soute postale).
 *   inflow  = flux alloue a la gare (B9 : AITown.GetLastMonthProduction au prorata des tuiles
 *             couvertes ; C121 : part allouee au rating courant de la gare), sacs par mois ;
 *   outflow = soutes postales des avions pax et des postaux de toutes les lignes air de la
 *             gare, AIVehicle.GetCapacity(v, mail) x jours par mois / rotation ;
 *   flux    = max(0, inflow - outflow) ;
 *   stock   = le courrier en attente n'est un surplus que pour la part que la capacite de
 *             reserve des soutes, max(0, outflow - inflow) par mois, ne viderait pas en un an :
 *             max(0, waiting - 12 x max(0, outflow - inflow)), etale sur l'annee.
 * Surplus mensuel = flux + stock / 12. */
function OpexAirMailResidual(owner, line, end, mail, waiting, cache)
{
  local tile = end == "A" ? line.stationA : line.stationB;
  local station = AIStation.GetStationID(tile);
  local key = "res|" + station;
  local balance = 0.0; // inflow - outflow, sacs par mois
  if (key in cache) balance = cache[key];
  else {
    local origin = end == "A" ? (("originA" in line) ? line.originA : tile) : (("originB" in line) ? line.originB : tile);
    local town = AITile.GetClosestTown(AIMap.IsValidTile(origin) ? origin : tile);
    local union = OpexAirTownUnionMonthly({ id = town }, tile, AIAirport.GetAirportType(tile), mail, [], station);
    local rating = OpexAirRatingPctToByteMid(AIStation.GetCargoRating(station, mail));
    local inflow = OpexAirStationAllocMonthly(union.monthly.tofloat(), rating, union.competition);
    balance = inflow - OpexAirMailStationOutflow(owner._lines, station, mail, cache);
    cache.rawset(key, balance);
  }
  local flow = balance > 0.0 ? balance : 0.0;
  local drain = balance < 0.0 ? -balance : 0.0;
  local stock = waiting.tofloat() - drain * AIR_MAIL_MONTHS_PER_YEAR;
  if (stock < 0.0) stock = 0.0;
  return flow + stock / AIR_MAIL_MONTHS_PER_YEAR;
}

/* Recette postale annuelle d'une capacite supplementaire `capacity` sur la ligne, bornee a
 * chaque bout par le surplus mensuel (OpexAirMailResidual). */
function OpexAirMailRevenue(line, engine, capacity, mail, residualA, residualB, cache)
{
  if (capacity <= 0) return 0;
  local trip = OpexAirMailRoundTrip(line, engine, cache);
  if (trip <= 0.0) return 0;
  local offered = capacity.tofloat() * OpexEstimDaysPerMonth() / trip;
  local carried = 0.0;
  carried += residualA < offered ? residualA : offered;
  carried += residualB < offered ? residualB : offered;
  /* Transit moyen d'une etape : la moitie de la rotation (vol et retards de hub). */
  local transit = ceil(trip / 2.0).tointeger();
  local income = AICargo.GetCargoIncome(mail, AIMap.DistanceManhattan(line.stationA, line.stationB), transit);
  return (carried * AIR_MAIL_MONTHS_PER_YEAR * income).tointeger();
}

/* Cout reel d'un achat en mode test (avec refit si cargo >= 0) ; 0 si la commande echoue. */
function OpexAirMailTestBuildCost(hangar, engine, cargo)
{
  local costs = AIAccounting();
  local test = AITestMode();
  if (cargo >= 0) AIVehicle.BuildVehicleWithRefit(hangar, engine, cargo);
  else AIVehicle.BuildVehicle(hangar, engine);
  return costs.GetCosts();
}

/* Cout reel du refit d'un avion arrete au hangar, en mode test ; -1 si refus. */
function OpexAirMailTestRefitCost(vehicle, cargo)
{
  local costs = AIAccounting();
  local test = AITestMode();
  if (!AIVehicle.RefitVehicle(vehicle, cargo)) return -1;
  return costs.GetCosts();
}

function OpexAirMailHangar(line)
{
  local tile = ("originA" in line) && AIAirport.IsAirportTile(line.originA) ? line.originA : line.stationA;
  local hangar = AIAirport.GetHangarOfAirport(tile);
  return AIMap.IsValidTile(hangar) && AIAirport.IsHangarTile(hangar) ? hangar : -1;
}

/* Choix d'appareils de la ligne, filtres comme OpexAirBestEngineForLine pour le MAIL. */
function OpexAirMailEngines(line, catalog, mail, hangar)
{
  local out = [];
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null) return out;
  local typeA = AIAirport.GetAirportType(line.stationA);
  local typeB = AIAirport.GetAirportType(line.stationB);
  local smallA = typeA == AIAirport.AT_SMALL || typeA == AIAirport.AT_COMMUTER;
  local smallB = typeB == AIAirport.AT_SMALL || typeB == AIAirport.AT_COMMUTER;
  local airportType = smallA ? typeA : (smallB ? typeB : typeA);
  if (!(airportType in catalog.airPlaneChoicesByAirport)) return out;
  local choices = catalog.airPlaneChoicesByAirport[airportType];
  if (choices == null) return out;
  local distance = ("distance" in line && line.distance > 0) ? line.distance
      : AIMap.DistanceManhattan(line.stationA, line.stationB);
  foreach (plane in choices) {
    if (!AIEngine.IsValidEngine(plane.id) || !AIEngine.IsBuildable(plane.id)) continue;
    if (!OpexAirPlaneInRange(plane, distance)) continue;
    if (!OpexAirAirportAcceptsPlane(typeA, plane.planeType) || !OpexAirAirportAcceptsPlane(typeB, plane.planeType)) continue;
    if (!AIEngine.CanRefitCargo(plane.id, mail)) continue;
    local cap = AIVehicle.GetBuildWithRefitCapacity(hangar, plane.id, mail);
    if (cap <= 0) continue;
    out.append({ id = plane.id, cap = cap });
  }
  return out;
}

/* Une ligne se prete-t-elle a une action postale ? */
function OpexAirMailLineEligible(line)
{
  if (!("vehicles" in line) || line.vehicles == null) return false;
  if (("scrapping" in line) && line.scrapping) return false;
  if (("airPickup" in line) && line.airPickup != null) return false;
  if (AIR_PICKUP_ARMED.len() > 0 && (line in AIR_PICKUP_ARMED)) return false;
  if (!AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return false;
  return AIStation.IsValidStation(AIStation.GetStationID(line.stationA))
      && AIStation.IsValidStation(AIStation.GetStationID(line.stationB));
}

function OpexAirMailLivePax(line)
{
  local live = [];
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) live.append(v);
  }
  return live;
}

/* Purge des avions postaux disparus ; un crash ouvre un droit de remplacement postal. */
function OpexAirMailPurge(line)
{
  local i = 0;
  while (i < line.mailPlanes.len()) {
    local v = line.mailPlanes[i];
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) {
      i++;
      continue;
    }
    OpexAirMailDropProjection(line);
    /* Vendu par la liquidation : pas de remplacement ; ecrase ou disparu sinon : un droit. */
    local replace = AIVehicle.IsValidVehicle(v) || !(("scrapping" in line) && line.scrapping);
    if (replace) {
      // Save can run between the credit and removal. Their sum is invariant.
      line.rawset("mailPurgeTotal", line.mailPlanes.len() + line.airMailReplace);
      line.airMailReplace++;
    }
    line.mailPlanes.remove(i);
    if (replace) delete line.mailPurgeTotal;
  }
}

/* Avion postal ayant vecu toute l'annee civile passee a perte : le pire est vendu. */
function OpexAirMailWorstLoser(line, now)
{
  local year = AIDate.GetYear(now);
  local worst, worstProfit;
  do {
    local yearStart = AIDate.GetDate(year - 1, 1, 1);
    worst = -1;
    worstProfit = 0;
    foreach (v in line.mailPlanes) {
      local age = AIVehicle.GetAge(v);
      if (AIDate.GetCurrentDate() - age > yearStart) continue;
      local profit = AIVehicle.GetProfitLastYear(v);
      if (profit < worstProfit) {
        worst = v;
        worstProfit = profit;
      }
    }
    // On January 1 all last-year profits roll over together. Repeat the
    // comparison if a suspension split it across two accounting years.
    local current = AIDate.GetYear(AIDate.GetCurrentDate());
    if (current == year) break;
    year = current;
  } while (true);
  return worst == -1 ? null : { vehicle = worst, profit = worstProfit };
}

/* Regle de croissance pax de OpexAI::_resizeAirFleets (task_air.nut) relue sans acheter :
 * nombre d'avions pax qu'elle prendrait maintenant et prix du prochain (V161). Memes refus,
 * meme ordre : K (liquidation), V, D, cible C121 (un renfort a la fois jusqu'a la cible),
 * S, L, stock pax au sol C14 (W : buildNum = (max(attente A, B) - bottom) / planeCapacity),
 * marginal V161 non nul. La cadence (Y) et la caisse (M) sont des delais, pas des refus du
 * creneau ; la caisse de la croissance pax est reservee a part (OpexAirMailReview). */
function OpexAirMailDirectPaxWant(line, catalog, routesIndex)
{
  local have = ("vehCount" in line) ? line.vehCount
      : (("vehicles" in line) && line.vehicles != null ? line.vehicles.len() : 0);
  local out = { count = 0, price = 0, have = have };
  if (("scrapping" in line) && line.scrapping) return out;
  if (have < 1) return out;
  if (("deadStreak" in line) && line.deadStreak >= 2) return out;
  local count = 0;
  if (("targetAirPlanes" in line) && line.targetAirPlanes > have) {
    count = 1;
  } else {
    if (("deadStreak" in line) && line.deadStreak >= 1) return out;
    if (("lastProfit" in line) && line.lastProfit < 0) return out;
    if (AIR_FLEET_BUFFER >= 0) {
      local planeCap = ("planeCapacity" in line && line.planeCapacity > 0) ? line.planeCapacity : 0;
      if (planeCap <= 0 && ("vehicles" in line) && line.vehicles != null) {
        foreach (v in line.vehicles) {
          if (!AIVehicle.IsValidVehicle(v)) continue;
          planeCap = AIVehicle.GetCapacity(v, line.cargo);
          if (planeCap > 0) break;
        }
      }
      local stA = AIStation.GetStationID(line.stationA);
      local stB = AIStation.GetStationID(line.stationB);
      local waitA = AIStation.IsValidStation(stA) ? AIStation.GetCargoWaiting(stA, line.cargo) : 0;
      local waitB = AIStation.IsValidStation(stB) ? AIStation.GetCargoWaiting(stB, line.cargo) : 0;
      local maxWait = waitA > waitB ? waitA : waitB;
      local bottom = AIR_FLEET_BUFFER < planeCap ? AIR_FLEET_BUFFER : planeCap;
      if (planeCap <= 0 || maxWait <= bottom) return out;
      count = (maxWait - bottom) / planeCap;
      if (count < 1) return out;
    } else {
      /* OpexLoadSettings force AIR_FLEET_BUFFER a 0 : repli sans stock, un avion. */
      count = 1;
    }
  }
  local margin = OpexAirMarginalNextPlane(line, catalog, have, OpexAirHubNeighbourCount(line, routesIndex));
  if (margin == null) return out;
  out.count = count;
  out.price = margin.price;
  out.margin <- margin;
  return out;
}

/* La revue d'investissement lit le marginal V161, meme quand la liberation
 * d'un creneau tient compte des remplacements de crash (air_replacement). */
function OpexAirMailPaxWant(line, catalog, routesIndex)
{
  if (("airCrash" in line) && line.airCrash.missing > 0) {
    local quote = OpexAirCrashQuote(line, catalog);
    if (quote != null) return { count = 1, price = quote.planePrice, have = quote.baseVehicles };
  }
  return OpexAirMailDirectPaxWant(line, catalog, routesIndex);
}

/* Avion postal le moins rentable : profit de l'annee en cours et de l'annee passee rapporte
 * aux jours de vie qu'ils couvrent (AIVehicle.GetAge borne au 1er janvier de l'an passe). */
function OpexAirMailLeastProfitable(line, now)
{
  local covered = now - AIDate.GetDate(AIDate.GetYear(now) - 1, 1, 1);
  local worst = null;
  foreach (v in line.mailPlanes) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    local days = AIVehicle.GetAge(v);
    if (days > covered) days = covered;
    local profit = AIVehicle.GetProfitThisYear(v) + AIVehicle.GetProfitLastYear(v);
    local rate = days > 0 ? profit.tofloat() / days : 0.0;
    if (worst == null || rate < worst.rate) worst = { vehicle = v, rate = rate, profit = profit };
  }
  return worst;
}

/* Refus C (task_air.nut) ou air_mail_cap (task_projects.nut) : la croissance pax bute sur le
 * plafond de la ligne alors que des avions postaux en occupent une part. Si la regle pax veut
 * un avion et que la caisse, plus la valeur de reprise du postal vendu, couvre son prix au
 * financement de la croissance pax (OpexEstimFinanceCapital("fleet")), demander la vente du
 * postal le moins rentable. OpexAirMailStep la lance ; une seule a la fois. */
function OpexAirMailPaxBlocked(line, catalog, routesIndex, have, cap)
{
  if (AIR_MAIL_STATE.release != null) return;
  if (have >= cap || OpexAirMailCount(line) == 0) return;
  if (("airMailAction" in line) && line.airMailAction.kind != "") return;
  local want = OpexAirMailPaxWant(line, catalog, routesIndex);
  if (want.count < 1) return;
  local worst = OpexAirMailLeastProfitable(line, AIDate.GetCurrentDate());
  if (worst == null) return;
  local resale = AIVehicle.GetCurrentValue(worst.vehicle);
  if (resale < 0) resale = 0;
  local need = OpexEstimFinanceCapital("fleet", want.price, 0);
  if (OpexAvailableCapital() + resale < need) {
    OpexAirMailLog("skip", line, AIVehicle.GetEngineType(worst.vehicle), -1, -1, -1, worst.profit,
        "release_no_cash", " need=" + need + " resale=" + resale);
    return;
  }
  AIR_MAIL_STATE.release = line;
}

/* Vente demandee par OpexAirMailPaxBlocked : meme machine a etats que la vente a perte. */
function OpexAirMailRelease(line, mail, now)
{
  if (!("airMailAction" in line) || line.airMailAction.kind != "") return false;
  OpexAirMailPurge(line);
  local worst = OpexAirMailLeastProfitable(line, now);
  if (worst == null) return false;
  local engine = AIVehicle.GetEngineType(worst.vehicle);
  OpexAirMailStartAction(line, "sell", worst.vehicle, now, OpexAirMailRoundTrip(line, engine, {}));
  OpexAirMailLog("sell", line, engine, -1, -1, AIVehicle.GetCapacity(worst.vehicle, mail), worst.profit,
      "release_for_pax");
  return true;
}

function OpexAirMailStartAction(line, kind, vehicle, now, trip)
{
  local act = line.airMailAction;
  act.kind = kind;
  act.vehicle = vehicle;
  act.since = now;
  /* Un avion rejoint un hangar en au plus une rotation : au-dela, l'envoi a echoue. */
  act.deadline = now + ceil(trip > 0.0 ? trip : OpexEstimDaysPerMonth()).tointeger();
  AIR_MAIL_STATE.line = line;
}

/* Avion postal neuf, ordres A puis B sans chargement complet. */
function OpexAirMailAdd(line, candidate, mail)
{
  local v = AIVehicle.BuildVehicleWithRefit(candidate.hangar, candidate.engine, mail);
  if (!AIVehicle.IsValidVehicle(v)) return "build_failed";
  local ok = AIOrder.AppendOrder(v, line.stationA, AIOrder.OF_NONE)
      && AIOrder.AppendOrder(v, line.stationB, AIOrder.OF_NONE)
      && AIOrder.GetOrderCount(v) == 2 && AIVehicle.StartStopVehicle(v);
  if (!ok) {
    if (AIVehicle.IsStoppedInDepot(v)) AIVehicle.SellVehicle(v);
    return "orders_failed";
  }
  OpexAirMailDropProjection(line);
  line.mailPlanes.append(v);
  if (line.airMailReplace > 0) {
    line.airMailReplace--;
    return "crash_replace";
  }
  return "ok";
}

function OpexAirMailBetter(best, rank, score)
{
  return best == null || rank > best.rank || (rank == best.rank && score > best.score);
}

/* Fin d'action : un avion arrete au hangar qui n'est ni vendu ni converti repart. */
function OpexAirMailAbort(line, v, reason, restart)
{
  if (reason != "scrapping" && reason != "vanished"
      && ("unloadPeer" in line.airMailAction)) {
    local peer = line.airMailAction.unloadPeer;
    if (AIVehicle.IsValidVehicle(peer) && AIOrder.GetOrderCount(peer) == 2
        && AIOrder.GetOrderCount(v) == 2) {
      local same = true;
      for (local i = 0; i < 2; i++) {
        if (OpexAirPickupOrderStation(v, i) != OpexAirPickupOrderStation(peer, i)
            || AIOrder.GetOrderFlags(v, i) != AIOrder.GetOrderFlags(peer, i)) same = false;
      }
      if (same) AIOrder.ShareOrders(v, peer);
    }
  }
  if (restart && AIVehicle.IsValidVehicle(v) && AIVehicle.IsStoppedInDepot(v)) AIVehicle.StartStopVehicle(v);
  OpexAirMailLog("skip", line, AIVehicle.IsValidVehicle(v) ? AIVehicle.GetEngineType(v) : -1, -1, -1, -1, 0, reason);
  OpexAirMailActionClear(line);
}

function OpexAirMailRemove(fleet, v)
{
  for (local i = 0; i < fleet.len(); i++) {
    if (fleet[i] != v) continue;
    fleet.remove(i);
    return true;
  }
  return false;
}

/* Seule une ancienne sauvegarde peut contenir un refit en cours.
 * Terminer cette action sans abandonner l'avion au hangar. */
function OpexAirMailFinishRefit(line, v, mail)
{
  local act = line.airMailAction;
  local cost = OpexAirMailTestRefitCost(v, mail);
  local newCap = AIVehicle.GetRefitCapacity(v, mail);
  if (cost < 0 || newCap <= act.curMail) return OpexAirMailAbort(line, v, "refit_refused", true);
  local gain = act.gain;
  if (newCap < act.newCap) gain = act.gain * (newCap - act.curMail) / (act.newCap - act.curMail);
  if (gain <= act.paxRevenue + cost) return OpexAirMailAbort(line, v, "refit_cost", true);
  if (OpexAvailableCapital() < OpexEstimFinanceCapital("fleet", cost, 0, true)) return OpexAirMailAbort(line, v, "cash", true);
  if (!AIVehicle.RefitVehicle(v, mail)) return OpexAirMailAbort(line, v, "refit_failed", true);
  AIOrder.UnshareOrders(v);
  while (AIOrder.GetOrderCount(v) > 0 && AIOrder.RemoveOrder(v, 0)) {}
  local ordered = AIOrder.AppendOrder(v, line.stationA, AIOrder.OF_NONE)
      && AIOrder.AppendOrder(v, line.stationB, AIOrder.OF_NONE) && AIOrder.GetOrderCount(v) == 2;
  if (!ordered) {
    while (AIOrder.GetOrderCount(v) > 0 && AIOrder.RemoveOrder(v, 0)) {}
    foreach (other in line.vehicles) {
      if (other != v && AIVehicle.IsValidVehicle(other) && AIOrder.ShareOrders(v, other)) break;
    }
  }
  AIVehicle.StartStopVehicle(v);
  OpexAirMailDropProjection(line);
  OpexAirMailRemove(line.vehicles, v);
  line.mailPlanes.append(v);
  if (("vehCount" in line) && line.vehCount > 0) line.vehCount--;
  if (("trains" in line) && line.trains > 0) line.trains--;
  if (("vehicle" in line) && line.vehicle == v) {
    foreach (other in line.vehicles) {
      if (AIVehicle.IsValidVehicle(other)) {
        line.vehicle = other;
        break;
      }
    }
  }
  OpexAirMailLog("refit", line, AIVehicle.GetEngineType(v), -1, -1, newCap, gain - act.paxRevenue - cost,
      ordered ? "ok" : "orders_shared");
  OpexAirMailActionClear(line);
}

/* Machine a etats d'une action (refit ou vente) : hangar -> operation -> reprise. */
function OpexAirMailAdvance(line, mail, now)
{
  local act = line.airMailAction;
  local v = act.vehicle;
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED)
    return OpexAirMailAbort(line, v, "vanished", false);
  if (act.kind == "sell" && !OpexPendingSaleMatches(line, line.mailPlanes, v, AIVehicle.VT_AIR))
    return OpexAirMailActionClear(line);
  local stopped = AIVehicle.IsStoppedInDepot(v);
  if (("scrapping" in line) && line.scrapping) {
    /* La liquidation reprend l'avion : il reste au hangar pour y etre vendu. */
    OpexAirUnloadBeforeHangar(line, v);
    return OpexAirMailAbort(line, v, "scrapping", false);
  }
  if ((!stopped || !OpexAirHoldsEmpty(v)) && now <= act.deadline) {
    OpexAirUnloadBeforeHangar(line, v);
    return;
  }
  if (!OpexAirClearUnloadOrders(v, act)) return;
  if (stopped && !OpexAirHoldsEmpty(v)) return OpexAirMailAbort(line, v, "loaded", true);
  if (!stopped) {
    if (now <= act.deadline) {
      OpexLineHealthSendToDepot(v);
      return;
    }
    if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
        && (AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT) & AIOrder.OF_STOP_IN_DEPOT) != 0)
      AIVehicle.SendVehicleToDepot(v); // second envoi : annule l'arret au depot
    return OpexAirMailAbort(line, v, "timeout", false);
  }
  if (act.kind == "sell") {
    // Removing unload orders may have suspended the script.
    if (!OpexPendingSaleMatches(line, line.mailPlanes, v, AIVehicle.VT_AIR))
      return OpexAirMailActionClear(line);
    local engine = AIVehicle.GetEngineType(v);
    local profit = AIVehicle.GetProfitLastYear(v);
    if (!AIVehicle.SellVehicle(v)) return OpexAirMailAbort(line, v, "sell_failed", true);
    OpexAirMailRemove(line.mailPlanes, v);
    OpexAirMailLog("sell", line, engine, -1, -1, -1, profit, "sold");
    return OpexAirMailActionClear(line);
  }
  return OpexAirMailFinishRefit(line, v, mail);
}

function OpexAirMailHasLine(lines, line)
{
  foreach (other in lines) {
    if (other == line) return true;
  }
  return false;
}

/* Pas quotidien appele par la boucle principale apres C117. */
function OpexAirMailStep(owner)
{
  if (!MODE_AIR || !SAVE_FULL_STATE || owner._lines == null || owner._catalog == null) return;
  local catalog = owner._catalog;
  if (!("mailCargo" in catalog) || !AICargo.IsValidCargo(catalog.mailCargo)) return;
  local now = AIDate.GetCurrentDate();
  if (now == AIR_MAIL_STATE.day) return;
  AIR_MAIL_STATE.day = now;
  local mail = catalog.mailCargo;
  if (AIR_MAIL_STATE.line == null && !AIR_MAIL_STATE.scanned) {
    AIR_MAIL_STATE.scanned = true;
    foreach (line in owner._lines) {
      if (("airMailAction" in line) && line.airMailAction.kind != "") {
        AIR_MAIL_STATE.line = line;
        break;
      }
    }
  }
  if (AIR_MAIL_STATE.line != null) {
    local line = AIR_MAIL_STATE.line;
    if (!OpexAirMailHasLine(owner._lines, line)) AIR_MAIL_STATE.line = null; // ligne retiree
    else return OpexAirMailAdvance(line, mail, now);
  }
  /* Creneau reclame par la croissance pax (refus C) : la vente passe avant la revue. */
  if (AIR_MAIL_STATE.release != null) {
    local line = AIR_MAIL_STATE.release;
    AIR_MAIL_STATE.release = null;
    if (OpexAirMailHasLine(owner._lines, line) && OpexAirMailRelease(line, mail, now)) return;
  }
  local month = AIDate.GetYear(now) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(now);
  if (month == AIR_MAIL_STATE.month) return;
  AIR_MAIL_STATE.month = month;
  OpexAirMailReview(owner, catalog, mail, now);
}

function OpexAirHoldsEmpty(v)
{
  foreach (cargo, unused in AICargoList()) {
    if (AIVehicle.GetCargoLoad(v, cargo) != 0) return false;
  }
  return true;
}

function OpexAirHasUnloadOrder(v)
{
  return AIOrder.IsGotoStationOrder(v, 2)
      && AIOrder.GetOrderFlags(v, 2) == (AIOrder.OF_UNLOAD | AIOrder.OF_NO_LOAD);
}

function OpexAirClearUnloadOrders(v, act)
{
  if (!("unloadOrders" in act)) return true;
  local count = AIOrder.GetOrderCount(v);
  if (count <= 2) return true;
  if (count > 4 || (count == 4 && !AIOrder.RemoveOrder(v, 3))) return false;
  return AIOrder.RemoveOrder(v, 2);
}

/* Le delai historique peut abandonner un avion vivant. Retirer le suffixe
 * avant de perdre la ligne, y compris si une precedente commande a ete refusee. */
function OpexAirReleaseScrapOrders(vehicles)
{
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || !OpexAirHasUnloadOrder(v)) continue;
    if (!OpexAirClearUnloadOrders(v, { unloadOrders = true })) return false;
  }
  return true;
}

function OpexAirUnloadBeforeHangar(line, v)
{
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) return;
  local stopped = AIVehicle.IsStoppedInDepot(v);
  local count = AIOrder.GetOrderCount(v);
  // La disparition de la gare a pu supprimer un ordre. La rotation de vidage
  // est impossible, meme si le dernier avion a encore des voyageurs.
  if ("airSwapFailed" in line && count < AIR_SCRAP_ROUTE_ORDERS) {
    if (!stopped) OpexLineHealthSendToDepot(v);
    return;
  }
  if (count == 2 && OpexAirHoldsEmpty(v)) {
    if (!stopped) OpexLineHealthSendToDepot(v);
    return;
  }
  local station = AIAirport.IsAirportTile(line.stationA) ? line.stationA : line.stationB;
  if (!AIAirport.IsAirportTile(station)) return;
  local hangar = AIAirport.GetHangarOfAirport(station);
  if (!AIAirport.IsHangarTile(hangar)) return;
  if (count == 2) {
    local act = ("airMailAction" in line) && line.airMailAction.vehicle == v ? line.airMailAction : null;
    foreach (peer, unused in AIVehicleList_SharedOrders(v)) {
      if (peer == v) continue;
      if (act != null) act.unloadPeer <- peer;
      if (!AIOrder.CopyOrders(v, peer)) return;
      break;
    }
    // Marquer avant la commande : pouvoir annuler meme si l'aeroport disparait ensuite.
    if (act != null) act.unloadOrders <- true;
    if (!AIOrder.AppendOrder(v, station, AIOrder.OF_UNLOAD | AIOrder.OF_NO_LOAD)) return;
  }
  if (!OpexAirHasUnloadOrder(v)) return;
  if (AIOrder.GetOrderCount(v) == 3) {
    if (!AIOrder.AppendOrder(v, hangar, AIOrder.OF_STOP_IN_DEPOT)) return;
    // Deja en vol vers A : livrer des cette arrivee. En chargement, finir la rotation.
    if (AIVehicle.GetState(v) != AIVehicle.VS_AT_STATION
        && OpexAirPickupOrderStation(v, AIOrder.ORDER_CURRENT) == AIStation.GetStationID(station))
      AIOrder.SkipToOrder(v, 2);
  }
  if (stopped && !OpexAirHoldsEmpty(v)) AIVehicle.StartStopVehicle(v);
}




/* Lot O, bit 32. The review owns cache and does not change station tiles.
 * Keep references in line order, never vehicle lists or capacity snapshots:
 * OpexAirMailPurge may still drop a plane before the next station. */
function OpexAirMailStationOutflow(lines, station, mail, cache)
{
  if (!("mailRoutes" in cache)) {
    local routes = {};
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air" || !("vehicles" in line) || line.vehicles == null) continue;
      local a = AIStation.GetStationID(line.stationA);
      local b = AIStation.GetStationID(line.stationB);
      if (!(a in routes)) routes.rawset(a, []);
      routes[a].append(line);
      if (a == b) continue;
      if (!(b in routes)) routes.rawset(b, []);
      routes[b].append(line);
    }
    cache.mailRoutes <- routes;
  }
  if (!(station in cache.mailRoutes)) return 0.0;
  return OpexMailOutflowScan(cache.mailRoutes[station], station, mail, cache);
}
