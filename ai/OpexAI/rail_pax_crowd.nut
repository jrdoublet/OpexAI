// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* FOULES-EN-GARE, reglage rail_pax_crowd (defaut 0). Charge par OpexLoadRailPaxCrowd
 * seulement a 1, ou pour rendre une rame apres un Load (OpexReloadRailPaxCrowd).
 *
 * La revue des voitures du defaut (rail_coach_review.nut) n'ajoute une voiture
 * que si le stock grossit aux DEUX bouts de plus d'une rame pleine entre deux
 * releves : une foule stable compte pour zero, un seul bout calme bloque la
 * ligne. Elle lit aussi douze lignes par passage, tous modes confondus, et se
 * tait pendant toute recherche de trace : en fin de partie multimodale un tour
 * complet prend plus d'un an. Ici :
 *  - chaque bout compte seul, foule comprise (OpexCrowdDemand) ;
 *  - une voiture qui ferait attendre la rame plus longtemps au bout sans foule
 *    est comptee avec cette attente (OpexCrowdTurn, OpexCrowdWait) ;
 *  - le tour ne s'arrete que sur les lignes voyageurs, chacune relue une fois
 *    par rotation ; seule une recherche de doublement le suspend ;
 *  - une visite au depot attelle autant de voitures que le devis en accepte, et
 *    cede la transaction aux ajouts de rames (OpexCoachSelectCrowded).
 * La transaction, sa reprise apres Load, l'envoi au depot et les gardes des
 * boucles restent ceux du defaut, qui sait aussi finir une visite ouverte ici.
 *
 * Etat dans owner._trainGrowthState, entiers seulement : crowdDate (prochain passage), crowdParked
 * (visite ecartee le temps d'une passe), crowdSamples[lineId] = { date, next, stocks =
 * [{ cargo, a, b, added }] }, stocks des deux bouts au releve et voitures attelees depuis. */

CROWD_DUE <- 0; // Jour du prochain passage utile. Transitoire : relu de l'etat apres Load.

/* --- Demande --------------------------------------------------------------------- */

/* Note, en pour cent, d'une gare ou une rame charge en permanence devant un
 * quai sans foule. Paliers du moteur, module de note. La vitesse et
 * l'age des rames, qui l'ameliorent encore, ne sont pas comptes. */
function OpexCrowdFullRating(station)
{
  local points = RAIL_SERVICE_RATING_TIER_POINTS[0] + OpexRailServiceRatingStockPoints(0);
  if (AITown.HasStatue(AIStation.GetNearestTown(station))) points += RAIL_SERVICE_RATING_STATUE;
  return points * 100.0 / RAIL_SERVICE_RATING_MAX;
}

/* Voyageurs (ou sacs) de plus par depart au bout `end` (0 : A, 1 : B), en
 * moyenne sur la vie d'une voiture. Nul si la rame suivante vide le quai.
 *  - Croissance du stock par rotation, a une charge de rame pres dans les deux
 *    sens : les deux releves peuvent encadrer un ramassage.
 *  - Stock que la rame suivante laissera, reparti sur les departs de la voiture.
 *  - Quai qui debordait deja au releve precedent : ce que la gare recevrait de
 *    plus sans foule. Les rames y partent pleines, donc les arrivees valent
 *    leurs places, et elles suivent la note.
 * Les voitures attelees depuis le releve se servent d'abord (taken places). */
function OpexCrowdDemand(queue, end, before, cycle, elapsed, trips, taken)
{
  local now = queue.waiting[end], load = queue.load;
  if (now <= load) return 0;
  local change = now - before;
  if (change > load) change -= load;
  else if (change < -load) change += load;
  else change = 0;
  local more = change * cycle / elapsed + (now - load) / trips - taken;
  if (before > load) {
    local rating = AIStation.GetCargoRating(queue.stations[end], queue.cargo);
    local full = OpexCrowdFullRating(queue.stations[end]);
    if (rating > 0 && rating < full) more += (queue.places - taken) * (full / rating - 1);
  }
  return more > 0 ? more.tointeger() : 0;
}

/* --- Lecture d'une ligne ---------------------------------------------------------- */

/* Ce qui attend a chaque bout, par cargo que la ligne transporte. load : places
 * de sa plus grande rame, places : de toutes ses rames. */
function OpexCrowdQueues(owner, line)
{
  local queues = [];
  local stations = [AIStation.GetStationID(line.stationA), AIStation.GetStationID(line.stationB)];
  if (!AIStation.IsValidStation(stations[0]) || !AIStation.IsValidStation(stations[1])) return queues;
  local vehicles = line.vehicles;
  foreach (cargo in [owner._catalog.paxCargo, owner._catalog.mailCargo]) {
    if (!AICargo.IsValidCargo(cargo) || !(cargo in owner._catalog.wagonByCargo)) continue;
    local load = 0, places = 0;
    for (local i = 0; i < vehicles.len(); i++) {
      local seats = AIVehicle.GetCapacity(vehicles[i], cargo);
      if (seats <= 0) continue; // -1 : vehicule disparu.
      places += seats;
      if (seats > load) load = seats;
    }
    if (load > 0) queues.append({ cargo = cargo, load = load, places = places, stations = stations,
        waiting = [AIStation.GetCargoWaiting(stations[0], cargo), AIStation.GetCargoWaiting(stations[1], cargo)] });
  }
  return queues;
}

/* La rame suivante laissera du monde a l'un des bouts. */
function OpexCrowdLeft(queue)
{
  return queue.waiting[0] > queue.load || queue.waiting[1] > queue.load;
}

function OpexCrowdStock(seen, cargo)
{
  foreach (stock in seen.stocks) if (stock.cargo == cargo) return stock;
  return null;
}

/* Moins d'une charge de chaque cargo au bout `end`, aux deux releves : la rame qui
 * s'y presente attend son plein. */
function OpexCrowdIdle(queues, seen, end)
{
  foreach (queue in queues) {
    local stock = OpexCrowdStock(seen, queue.cargo);
    if (queue.waiting[end] >= queue.load
        || (stock != null && (end == 0 ? stock.a : stock.b) >= queue.load)) return false;
  }
  return true;
}

/* Les deux bouts montent depuis le releve : le garder laisse une croissance
 * lente depasser une charge de rame (regle du defaut). */
function OpexCrowdRising(seen, queues)
{
  foreach (queue in queues) {
    local stock = OpexCrowdStock(seen, queue.cargo);
    if (stock != null && queue.waiting[0] > stock.a && queue.waiting[1] > stock.b) return true;
  }
  return false;
}

/* Prochain releve utile : une rotation, telle que la note de gare la compte. */
function OpexCrowdLap(line)
{
  local days = OpexRailServiceRatingCycleDays(line).tointeger() + 1;
  return days > RAIL_DENSIFY_PERIOD ? days : RAIL_DENSIFY_PERIOD;
}

function OpexCrowdSample(queues, now, next)
{
  local stocks = [];
  foreach (queue in queues)
    stocks.append({ cargo = queue.cargo, a = queue.waiting[0], b = queue.waiting[1], added = 0 });
  return { date = now, next = next, stocks = stocks };
}

/* --- Devis ------------------------------------------------------------------------ */

/* Rotation et recette d'un depart plein de la rame `t`, avec la voiture `car` en
 * plus si elle n'est pas nulle. null : la rame ne roule pas, ou cale en rampe. */
function OpexCrowdPace(t, car)
{
  local wagons = t.wagons, mass = t.mass, limit = t.speed, dwell = t.dwell;
  if (car != null) {
    wagons++;
    mass += car.fullWeight;
    if (car.speed > 0 && (limit == 0 || car.speed < limit)) limit = car.speed;
    local wait = OpexRailStationDwellDays(car);
    if (wait > dwell) dwell = wait; // max() de Squirrel n'accepte que des entiers.
  }
  // Le modele du catalogue attend un wagon moyen : masse totale et vitesse la plus basse.
  local mean = { id = -1, speed = limit, fullWeight = mass.tofloat() / wagons };
  if (car != null) {
    local steep = OpexRailGradeSteepness();
    if (steep > 0 && OpexRailGradeCruise(t.loco, mean, wagons, steep) < 1) return null;
  }
  local speed = OpexRailEffectiveSpeed(t.loco, mean, wagons, t.distance);
  if (speed <= 0) return null;
  local days = t.distance / (0.036 * speed);
  local paid = days.tointeger();
  if (paid < days) paid++;
  local fare = 0.0;
  foreach (seat in t.seats) fare += seat.count * AICargo.GetCargoIncome(seat.cargo, t.paid, paid);
  return { cycle = 2 * (days + dwell), days = paid, fare = fare };
}

/* Jours d'une rotation d'apres la recette de la rame depuis le 1er janvier de l'an passe, ou
 * depuis son achat : un voyage plein par sens, celui en cours compris. Une rame qui attend son
 * plein a un bout sans foule tourne bien moins vite que le calcul. */
function OpexCrowdTurn(v, fare, now)
{
  local days = now - AIDate.GetDate(AIDate.GetYear(now) - 1, 1, 1), age = AIVehicle.GetAge(v);
  if (age < days) days = age;
  local money = AIVehicle.GetProfitLastYear(v) + AIVehicle.GetProfitThisYear(v)
      + AIVehicle.GetRunningCost(v) * days / 365.0;
  return 2.0 * days / (money > 0 ? 1 + money / fare : 1);
}

/* Combien de fois plus longtemps la rame attendrait au bout sans foule avec `extra`
 * places de plus pour `cargo`. Elle en part des qu'un cargo est plein, le plus rapide a
 * venir : production de la ville fois note, par place. */
function OpexCrowdWait(t, queues, seen, cargo, extra)
{
  local worst = 1.0;
  for (local end = 0; end < 2; end++) {
    if (!OpexCrowdIdle(queues, seen, end)) continue;
    local before = 0.0, after = 0.0;
    foreach (queue in queues) {
      foreach (seat in t.seats) if (seat.cargo == queue.cargo && seat.count > 0) {
        local station = queue.stations[end];
        local flow = AITown.GetLastMonthProduction(AIStation.GetNearestTown(station), queue.cargo)
            * AIStation.GetCargoRating(station, queue.cargo) * 1.0;
        local rate = flow / seat.count;
        if (rate > before) before = rate;
        if (queue.cargo == cargo) rate = flow / (seat.count + extra);
        if (rate > after) after = rate;
      }
    }
    if (after > 0 && before / after > worst) worst = before / after;
  }
  return worst;
}

/* La rame comme le calcul de vitesse la lit, une lecture du moteur par modele de
 * voiture. turn : sa rotation mesuree. null : rame que ce calcul ne represente pas. */
function OpexCrowdTrain(line, v, wagons)
{
  local distance = (("routeDistance" in line) && line.routeDistance != null && line.routeDistance > 0)
      ? line.routeDistance : line.distance;
  if (wagons < 1 || distance == null || distance <= 0 || line.distance == null || line.distance <= 0) return null;
  local t = { vehicle = v, wagons = wagons, distance = distance, paid = line.distance, mass = 0, speed = 0,
      dwell = 0.0, seats = [], loco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(v), line.cargo, false), pace = null,
      turn = 0.0 };
  if (t.loco.speed <= 0 || t.loco.power <= 0) return null;
  local models = {};
  for (local i = 1; i <= wagons; i++) {
    local id = AIVehicle.GetWagonEngineType(v, i);
    if (!(id in models)) {
      local cargo = AIEngine.GetCargoType(id);
      if (!AIEngine.IsWagon(id) || !AICargo.IsValidCargo(cargo)) return null;
      local part = OpexLocoReplaceBuildSpec(id, cargo, true);
      models.rawset(id, part.fullWeight);
      if (part.speed > 0 && (t.speed == 0 || part.speed < t.speed)) t.speed = part.speed;
      local wait = OpexRailStationDwellDays(part);
      if (wait > t.dwell) t.dwell = wait;
      local known = false;
      foreach (seat in t.seats) if (seat.cargo == cargo) known = true;
      if (!known) t.seats.append({ cargo = cargo, count = AIVehicle.GetCapacity(v, cargo) });
    }
    t.mass += models[id];
  }
  t.pace = OpexCrowdPace(t, null);
  if (t.pace == null || t.pace.fare <= 0) return null;
  t.turn = OpexCrowdTurn(v, t.pace.fare, AIDate.GetCurrentDate());
  return t;
}

/* Une voiture de plus sur la rame `t` pour la foule de `queue`. Memes termes que
 * OpexCoachQuote ; la demande et la rotation changent. next : prochain examen utile. */
function OpexCrowdQuote(owner, line, t, queues, queue, seen, now)
{
  local cargo = queue.cargo, coach = owner._catalog.wagonByCargo[cargo].id, stock = OpexCrowdStock(seen, cargo);
  local q = { reason = "equipment", cargo = cargo, coach = coach, a = 0, b = 0, waitA = queue.waiting[0],
      waitB = queue.waiting[1], profit = 0, turn = 0, slow = 100, next = now + OpexCrowdLap(line) };
  if (!AIEngine.IsBuildable(coach) || AIEngine.GetCargoType(coach) != cargo
      || !AIEngine.CanRunOnRail(coach, AIRail.GetRailType(line.depot))) return q;
  local car = OpexLocoReplaceBuildSpec(coach, cargo, true);
  if (car.capacity <= 0) return q;
  local pace = OpexCrowdPace(t, car);
  if (pace == null) { q.reason = "traction"; return q; }
  local elapsed = now - seen.date, turn = t.pace.cycle, cycle = turn;
  if (t.turn > turn) {
    // La rame attend deja a quai : la voiture peut allonger cette attente.
    local slow = OpexCrowdWait(t, queues, seen, cargo, car.capacity);
    turn = t.turn;
    cycle = turn * slow;
    q.slow = (100 * slow).tointeger();
  }
  q.turn = turn.tointeger();
  if (cycle < pace.cycle) cycle = pace.cycle;
  if (elapsed < cycle) { q.reason = "observation"; q.next = seen.date + cycle.tointeger() + 1; return q; }
  q.next = now + cycle.tointeger() + 1;
  local income = AICargo.GetCargoIncome(cargo, line.distance, pace.days);
  local life = AIVehicle.GetAgeLeft(t.vehicle), coachLife = AIEngine.GetMaxAge(coach);
  if (coachLife > 0 && coachLife < life) life = coachLife;
  if (life <= 0 || income <= 0) { q.reason = "service_life"; return q; }
  local trips = life / cycle;
  if (trips < 1) trips = 1.0;
  local taken = stock.added * car.capacity;
  q.a = OpexCrowdDemand(queue, 0, stock.a, cycle, elapsed, trips, taken);
  q.b = OpexCrowdDemand(queue, 1, stock.b, cycle, elapsed, trips, taken);
  if (q.a <= 0 && q.b <= 0) { q.reason = "demand"; return q; }
  local units = (q.a < car.capacity ? q.a : car.capacity) + (q.b < car.capacity ? q.b : car.capacity);
  // Une rotation plus lente reduit aussi la recette des places deja vendues.
  local lost = 1.0 - turn / cycle * pace.fare / t.pace.fare;
  if (lost < 0) lost = 0.0;
  local revenue = units * income * (365.0 / cycle) - lost * 2 * t.pace.fare * (365.0 / turn);
  // kDec ne sert qu'au score, inutile ici : 1 evite sa mesure et une division par zero.
  local project = OpexEstimVProject("rail", revenue, car.runningCost, car.price * 365.0 / life,
      car.price, 1, null, line.distance);
  q.profit = project.deltaP;
  if (project.deltaR <= project.deltaE + project.deltaA || q.profit <= 0) q.reason = "margin";
  else if (car.price > AICompany.GetBankBalance(AICompany.COMPANY_SELF)) q.reason = "cash";
  else q.reason = "grow";
  return q;
}

/* Meilleure voiture pour la rame `v`, voyageurs ou courrier selon le profit, ou
 * le motif du refus. La longueur se verifie avant tout calcul de vitesse. */
function OpexCrowdOffer(owner, line, v, queues, seen, now)
{
  local limit = OpexCoachLimit(owner, line), wagons = AIVehicle.GetNumWagons(v) - 1;
  // Une voiture nominale occupe une demi-tuile (8/16).
  if (AIVehicle.GetLength(v) + 8 > 16 * limit || wagons < 1
      || wagons + 1 > OpexRailNominalMaxWagons(limit)) return OpexCrowdRefusal(line, "length", now);
  local best = OpexCrowdRefusal(line, "demand", now), train = null;
  foreach (queue in queues) {
    if (!OpexCrowdLeft(queue) || AIVehicle.GetCapacity(v, queue.cargo) <= 0) continue;
    if (OpexCrowdStock(seen, queue.cargo) == null) continue;
    if (train == null) {
      train = OpexCrowdTrain(line, v, wagons);
      if (train == null) { best.reason = "traction"; return best; }
    }
    local offer = OpexCrowdQuote(owner, line, train, queues, queue, seen, now);
    if (offer.reason == "grow" ? best.reason != "grow" || offer.profit > best.profit
        : best.reason == "demand") best = offer;
  }
  return best;
}

function OpexCrowdRefusal(line, reason, now)
{
  return { reason = reason, cargo = -1, coach = -1, a = 0, b = 0, waitA = 0, waitB = 0, profit = 0,
      turn = 0, slow = 100, next = now + OpexCrowdLap(line) };
}

/* --- Tour des lignes -------------------------------------------------------------- */

function OpexCrowdState(owner)
{
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local state = owner._trainGrowthState;
  if (!("crowdSamples" in state)) {
    state.crowdSamples <- {};
    state.crowdDate <- 0;
  }
  return state;
}

/* Ligne voyageurs que la revue du defaut accepterait de lire. */
function OpexCrowdEligible(line)
{
  return line != null && ("kind" in line) && line.kind == "pax" && ("mode" in line) && line.mode == "rail"
      && ("lineId" in line) && ("platformLength" in line) && ("distance" in line) && ("depot" in line)
      && ("vehicles" in line) && line.vehicles.len() > 0 && !(("scrapping" in line) && line.scrapping)
      && AIRail.IsRailDepotTile(line.depot) && !OpexRailDensifyReserved(line);
}

/* Rame la plus courte qui porte un cargo en foule et que la revue du defaut
 * enverrait au depot. -1 : aucune en ce moment. */
function OpexCrowdPick(owner, line, queues)
{
  local loop = OpexLongGoodsIsLoopLine(line), train = -1, parts = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.IsStoppedInDepot(v)
        || (loop ? !OpexCoachLoopService(line, v) : AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT))
        || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) continue;
    local status = AIVehicle.GetState(v);
    if (status != AIVehicle.VS_RUNNING && status != AIVehicle.VS_AT_STATION) continue;
    local count = AIVehicle.GetNumWagons(v);
    if (train >= 0 && count >= parts) continue;
    local useful = false;
    foreach (queue in queues) if (OpexCrowdLeft(queue) && AIVehicle.GetCapacity(v, queue.cargo) > 0) useful = true;
    if (!useful) continue;
    train = v;
    parts = count;
  }
  return train;
}

/* Ouvre la transaction du defaut. Le releve reste en place : la visite s'en sert. */
function OpexCrowdSend(owner, line, train, offer, seen, now)
{
  local state = owner._trainGrowthState, stock = OpexCrowdStock(seen, offer.cargo);
  local p = { lineId = line.lineId, vehicle = train, newVehicle = -1, cargo = offer.cargo, coach = offer.coach,
      before = AIVehicle.GetNumWagons(train) - 1, a = offer.a, b = offer.b, profit = offer.profit,
      waitA = offer.waitA, waitB = offer.waitB, phase = "depot", car = -1,
      deadline = now + RAIL_EXPAND_TIMEOUT_DAYS, crowd = true,
      sample = { date = seen.date, a = stock.a, b = stock.b } };
  state.pending = p;
  local sent = OpexLongGoodsIsLoopLine(line) ? OpexCoachLoopSend(line, p)
      : OpexRailDoubleLinkSend(line, train, "coach", false);
  if (sent == "sent") {
    OpexCoachLog(p, p.before, "send_depot");
    return true;
  }
  state.pending = null;
  seen.next = now + RAIL_DENSIFY_PERIOD;
  OpexCoachLog(p, p.before, sent == "deferred" ? "send_deferred" : "send_failed");
  return false;
}

/* Examine une ligne et date son prochain examen. true : une rame part au depot. */
function OpexCrowdReview(owner, line, state, now)
{
  local samples = state.crowdSamples, id = line.lineId;
  local seen = (id in samples) ? samples[id] : null;
  local queues = OpexCrowdQueues(owner, line);
  local crowded = false;
  foreach (queue in queues) if (OpexCrowdLeft(queue)) crowded = true;
  local next = now + OpexCrowdLap(line);
  if (seen != null && crowded) {
    local train = OpexCrowdPick(owner, line, queues);
    if (train < 0) {
      seen.next = now + RAIL_DENSIFY_PERIOD;
      return false;
    }
    local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
    local offer = OpexCrowdOffer(owner, line, train, queues, seen, now);
    if (DECISION_LOG) OpexCrowdLog(line, train, queues, seen, offer, now, OpexOpsMeasureEnd(mark));
    if (offer.reason == "grow") return OpexCrowdSend(owner, line, train, offer, seen, now);
    if (offer.reason == "observation" || offer.reason == "cash") {
      seen.next = offer.reason == "cash" ? now + RAIL_DENSIFY_PERIOD : offer.next;
      return false;
    }
    next = offer.next;
    crowded = offer.reason != "demand";
  }
  if (seen != null && !crowded && OpexCrowdRising(seen, queues)) seen.next = next;
  else samples.rawset(id, OpexCrowdSample(queues, now, next));
  return false;
}

/* Appele par OpexRailGrowTickCrowded. Les lignes echues passent dans l'ordre de leur
 * echeance : une ligne jamais lue d'abord, et celles qu'un passage n'a pas
 * atteintes en tete du suivant. true : une rame part au depot. */
function OpexCrowdSelect(owner)
{
  local now = AIDate.GetCurrentDate(), search = owner._railSearch;
  CROWD_DUE = now + 1;
  if (OpexRailGrowBusy(owner) || !SAVE_FULL_STATE || owner._lines == null
      || owner._catalog == null || owner._locoReplacePending != null
      || (search != null && ("kind" in search) && search.kind == "upgrade")) return false;
  if (owner._lines.len() == 0) {
    if (owner._trainGrowthState != null && ("crowdSamples" in owner._trainGrowthState))
      owner._trainGrowthState.crowdSamples.clear();
    return false;
  }
  local state = OpexCrowdState(owner);
  if (now < state.crowdDate) {
    CROWD_DUE = state.crowdDate;
    return false;
  }
  local mark = OpexOpsMeasureBegin();
  // Ne publier la table filtree qu'apres le parcours complet (Save).
  local previous = state.crowdSamples, samples = {}, late = [], due = 0;
  foreach (line in owner._lines) {
    if (("kind" in line) && line.kind == "pax" && ("lineId" in line)) {
      local id = line.lineId, next = 0;
      if (id in previous) {
        samples[id] <- previous[id];
        next = samples[id].next;
      }
      if (next > now) {
        if (due == 0 || next < due) due = next;
      } else if (OpexCrowdEligible(line)) late.append({ line = line, next = next });
    }
  }
  state.crowdSamples = samples;
  local pause = now + RAIL_DENSIFY_PERIOD, sent = false, read = 0, text = "";
  while (late.len() > 0 && !sent) {
    // Au moins une ligne par passage, puis la tranche d'opcodes de la revue du defaut.
    if (read > 0 && OpexOpsMeasureEnd(mark) >= LONG_GOODS_SLICE_OPS) { due = pause; break; }
    local first = 0;
    for (local i = 1; i < late.len(); i++) if (late[i].next < late[first].next) first = i;
    local line = late.remove(first).line;
    sent = OpexCrowdReview(owner, line, state, now);
    read++;
    local next = samples[line.lineId].next;
    if (due == 0 || next < due) due = next;
    if (DECISION_LOG) text += (read == 1 ? "" : ",") + line.lineId;
  }
  state.crowdDate = due > pause ? due : pause;
  if (!sent) CROWD_DUE = state.crowdDate;
  if (DECISION_LOG) OpexDecide("RAIL_CROWD_SEEN", "lines=" + (text == "" ? "-" : text) + " total=" + owner._lines.len()
      + " sent=" + (sent ? 1 : 0) + " next=" + (state.crowdDate - now) + " ops=" + OpexOpsMeasureEnd(mark));
  return sent;
}

/* Remplace OpexRailGrowTick par un passage par jour utile, sans attendre la passe
 * d'extension, qui ne vient plus que quelques fois par an en fin de partie. */
function OpexRailGrowTickCrowded(owner)
{
  local due = AIDate.GetCurrentDate() >= CROWD_DUE;
  if (due) OpexCrowdReturn(owner);
  OpexRailGrowTickBeforeCrowded(owner);
  if (due) OpexCrowdSelect(owner);
}

/* Remplace OpexCoachSelect en tete de la passe d'extension. Elle vient rarement, ne
 * choisit une rame que si le remplacement est libre, et une passe refusee lui coute une
 * periode entiere : une visite dont la rame est encore en route s'ecarte. Copie d'abord,
 * pour qu'un Save entre les deux la garde. */
function OpexCoachSelectCrowded(owner)
{
  local state = owner._trainGrowthState, p = state != null ? state.pending : null;
  if (p != null && ("crowd" in p) && !("loopCoach" in p) && p.phase == "depot"
      && AIVehicle.IsValidVehicle(p.vehicle) && !AIVehicle.IsStoppedInDepot(p.vehicle)) {
    state.crowdParked <- p;
    state.pending = null;
    owner._coachRecovery = false; // Pose par Load pour cette visite, pas pour la rame qui prendra sa place.
    CROWD_DUE = 0; // Le prochain pas la reprend si la passe s'arrete avant OpexRailGrowSelectCrowded.
  }
  return false;
}

/* Remplace OpexRailGrowSelectBase, dernier choix de la passe : la visite ecartee revient
 * avant la suite, qui saute la ligne de la transaction. Le fret long l'appelle
 * aussi (checkGoodsInput), avant les rames voyageurs : la visite attend encore. */
function OpexRailGrowSelectCrowded(owner, year, checkGoodsInput = false)
{
  local sent = OpexRailGrowSelectBeforeCrowded(owner, year, checkGoodsInput);
  if (!checkGoodsInput) OpexCrowdReturn(owner);
  return sent;
}

/* La rame va s'arreter au depot, par un envoi et non pour un entretien. */
function OpexCrowdCalled(v)
{
  if (!AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) return false;
  local flags = AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT);
  return flags != AIOrder.OF_INVALID && (flags & AIOrder.OF_STOP_IN_DEPOT) != 0;
}

/* A zero, le chargeur ne passe qu'une fois. En cas de refus, reprendre au
 * prochain pas de croissance, puis remettre le pas d'origine sans activer la revue. */
function OpexCrowdRetry(owner)
{
  OpexCrowdReturn(owner);
  if (owner._trainGrowthState.crowdParked == null) ::OpexRailGrowTick = OpexCrowdRetryBase;
  OpexCrowdRetryBase(owner);
}

/* Rend la transaction a la visite ecartee. Si une autre l'a prise, la visite cesse, le
 * releve de la ligne reste et son train reprend ses ordres. Sauf s'il est justement celui que
 * l'autre attend au depot : l'envoi de celle-ci, le second, a annule le notre. Sans ordre,
 * la rame ne viendrait pas ; a l'echeance l'autre l'enverrait en croyant annuler, et rien ne
 * la relancerait. Il est donc redonne, une fois : un envoi de plus l'annulerait encore. */
function OpexCrowdReturn(owner)
{
  local state = owner._trainGrowthState;
  if (state == null || !("crowdParked" in state) || state.crowdParked == null) return;
  local p = state.crowdParked, v = p.vehicle, other = state.pending;
  if (other == null) state.pending = p;
  else if (!("crowd" in other)) {
    local shared = other.vehicle == v;
    if (AIVehicle.IsValidVehicle(v)) {
      local done = AIVehicle.IsStoppedInDepot(v)
          ? shared || AIVehicle.StartStopVehicle(v)
          : OpexCrowdCalled(v) == (shared && other.phase == "depot") || AIVehicle.SendVehicleToDepot(v);
      if (!done) {
        if (!RAIL_PAX_CROWD && OpexRailGrowTick != OpexCrowdRetry) {
          ::OpexCrowdRetryBase <- OpexRailGrowTick;
          ::OpexRailGrowTick = OpexCrowdRetry;
        }
        return;
      }
    }
    if (p.lineId in state.crowdSamples)
      state.crowdSamples[p.lineId].next = AIDate.GetCurrentDate() + RAIL_DENSIFY_PERIOD;
    OpexCoachLog(p, p.before, "yield");
  }
  state.crowdParked = null;
}

/* --- Visite au depot --------------------------------------------------------------- */

/* Les compteurs de la ligne servent de modele pour reconstruire sa premiere rame. */
function OpexCrowdModel(owner, line, v, cargo)
{
  if (line.vehicles.len() == 0 || line.vehicles[0] != v) return;
  local coaches = 0, last = AIVehicle.GetNumWagons(v) - 1;
  for (local i = 1; i <= last; i++)
    if (AIEngine.GetCargoType(AIVehicle.GetWagonEngineType(v, i)) == cargo) coaches++;
  if (cargo == line.cargo) line.wagons = coaches;
  else if (("cargo2" in line) && line.cargo2 == cargo) line.wagons2 = coaches;
  OpexSaveProjectionInvalidate(owner, line);
}

/* Achete et attelle une voiture. "" : c'est fait ; sinon le motif qui finit la
 * visite. Phase "building" pendant l'achat, comme le defaut : apres un Load,
 * OpexCoachTickBase reconnait la voiture attelee ou rend la voiture libre. */
function OpexCrowdBuy(owner, line, p)
{
  local v = p.vehicle, samples = owner._trainGrowthState.crowdSamples;
  if (!(p.lineId in samples)) return "cancel";
  local seen = samples[p.lineId];
  local offer = OpexCrowdOffer(owner, line, v, OpexCrowdQueues(owner, line), seen, AIDate.GetCurrentDate());
  p.before = AIVehicle.GetNumWagons(v) - 1;
  if (offer.cargo >= 0) {
    p.cargo = offer.cargo; p.coach = offer.coach; p.a = offer.a; p.b = offer.b;
    p.profit = offer.profit; p.waitA = offer.waitA; p.waitB = offer.waitB;
  }
  if (offer.reason != "grow") return offer.reason;
  if (!AIRail.IsRailDepotTile(p.depot)
      || !AIEngine.CanRunOnRail(p.coach, AIRail.GetRailType(p.depot))) return "equipment";
  // Voitures libres du depot avant l'achat : une seule lecture de la flotte par modele.
  if (!("stockOf" in p) || p.stockOf != p.coach) {
    p.stock <- [];
    foreach (other, _ in AIVehicleList())
      if (AIVehicle.GetLocation(other) == p.depot && AIVehicle.GetEngineType(other) == p.coach)
        p.stock.append(other);
    p.stockOf <- p.coach;
  }
  if (!MODE_RAIL || !OpexModeAllowedByGame("rail")) return "cancel";
  p.phase = "building";
  p.car = AIVehicle.BuildVehicle(p.depot, p.coach);
  if (!AIVehicle.IsValidVehicle(p.car)) return "build_failed";
  if (AIVehicle.GetLength(v) + AIVehicle.GetLength(p.car) > 16 * OpexCoachLimit(owner, line)) return "actual_length";
  if (!AIVehicle.MoveWagon(p.car, 0, v, 0)) return "attach_failed";
  OpexCoachLog(p, p.before + 1, "attached");
  OpexCrowdModel(owner, line, v, p.cargo);
  local stock = OpexCrowdStock(seen, p.cargo);
  if (stock != null) stock.added++;
  p.before++;
  p.car = -1;
  p.phase = "depot";
  return "";
}

/* La rame arretee est encore a nous : memes gardes que le defaut avant un achat. */
function OpexCrowdOpen(owner, line, v)
{
  if ((("scrapping" in line) && line.scrapping) || OpexRailDensifyReserved(line)
      || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) return false;
  foreach (id in line.vehicles) if (id == v) return true;
  return false;
}

/* Fin de visite : une seule par periode. Rame au bout de son quai : le releve reste,
 * et la rame suivante est jugee sur ce que les voitures attelees laissent. Sinon il
 * repart d'aujourd'hui. */
function OpexCrowdClose(owner, line, p)
{
  local state = OpexCrowdState(owner), now = AIDate.GetCurrentDate();
  state.crowdDate = now + RAIL_DENSIFY_PERIOD;
  if (line == null) return;
  local reason = ("reason" in p) ? p.reason : "cancel";
  if (reason == "length" && line.lineId in state.crowdSamples) {
    state.crowdSamples[line.lineId].next = now + RAIL_DENSIFY_PERIOD;
    return;
  }
  local wait = reason == "actual_length" || reason == "attach_failed" || reason == "build_failed"
      ? RAIL_EXPAND_TIMEOUT_DAYS : OpexCrowdLap(line);
  state.crowdSamples.rawset(line.lineId, OpexCrowdSample(OpexCrowdQueues(owner, line), now, now + wait));
}

/* Remplace OpexCoachTickBase : plusieurs voitures par arret au depot. */
function OpexCoachTickCrowded(owner, line, p)
{
  local v = p.vehicle;
  // Un entretien a pu remplacer l'arret. Un envoi le transformerait en
  // arret juste avant de perdre la transaction qui relance la rame.
  if (("crowd" in p) && p.phase == "depot" && AIDate.GetCurrentDate() > p.deadline
      && AIVehicle.IsValidVehicle(v) && !AIVehicle.IsStoppedInDepot(v)) {
    if (OpexCrowdCalled(v) && !OpexRailDoubleLinkCancel(line, v, "coach")) return;
    p.phase = "resume";
    OpexCoachLog(p, p.before, "cancel_depot");
  }
  if (("crowd" in p) && p.phase == "depot" && line != null && AIVehicle.IsValidVehicle(v)
      && AIVehicle.IsStoppedInDepot(v) && OpexCrowdOpen(owner, line, v)) {
    p.depot <- AIVehicle.GetLocation(v);
    local reason = "";
    while (reason == "") reason = OpexCrowdBuy(owner, line, p);
    p.reason <- reason;
    p.phase = "finish";
  }
  OpexCoachTickBeforeCrowded(owner, line, p);
  if (owner._trainGrowthState.pending == null) OpexCrowdClose(owner, line, p);
}

/* --- Journal et installation --------------------------------------------------------- */

function OpexCrowdLog(line, train, queues, seen, offer, now, ops)
{
  local text = "";
  foreach (queue in queues) {
    local stock = OpexCrowdStock(seen, queue.cargo);
    text += " cargo" + queue.cargo + "=" + queue.waiting[0] + "/" + queue.waiting[1]
        + " load=" + queue.load + " places=" + queue.places
        + (stock != null ? " was=" + stock.a + "/" + stock.b + " added=" + stock.added : "")
        + " rate=" + AIStation.GetCargoRating(queue.stations[0], queue.cargo)
        + "/" + AIStation.GetCargoRating(queue.stations[1], queue.cargo);
  }
  OpexDecide("RAIL_CROWD", "line=" + line.lineId + " train=" + train + " trains=" + line.vehicles.len()
      + " wagons=" + (AIVehicle.GetNumWagons(train) - 1) + " platform=" + line.platformLength
      + " reason=" + offer.reason + " cargo=" + offer.cargo + " a=" + offer.a + " b=" + offer.b
      + " profit=" + offer.profit + " turn=" + offer.turn + " slow=" + offer.slow
      + " elapsed=" + (now - seen.date) + " next=" + (offer.next - now)
      + text + " ops=" + ops);
}

function OpexCrowdInstall()
{
  ::OpexCoachSelect = OpexCoachSelectCrowded;
  ::OpexCoachTickBeforeCrowded <- OpexCoachTickBase;
  ::OpexCoachTickBase = OpexCoachTickCrowded;
  ::OpexRailGrowTickBeforeCrowded <- OpexRailGrowTick;
  ::OpexRailGrowTick = OpexRailGrowTickCrowded;
  ::OpexRailGrowSelectBeforeCrowded <- OpexRailGrowSelectBase;
  ::OpexRailGrowSelectBase = OpexRailGrowSelectCrowded;
}
