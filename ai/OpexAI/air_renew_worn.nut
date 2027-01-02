// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bit 512 of air_renew_idle: on the lines where breakdowns already lengthen the flights of an ageing model,
// replace its planes by the most recent model that is still reliable there, if the purchase pays back within its life.
// Such a line never buys a model that has begun to age. Any other line keeps its ordinary choice and quote, but never buys a
// model that is worn on that line.
//
// CalcEngineReliability (engine.cpp): the reliability of a model rises, holds, then only falls until it leaves the market.
// CheckVehicleBreakdown (vehicle.cpp): each rolling day adds 1 to a counter, and 25 more one day in 25. The plane breaks
// down when the counter reaches the threshold of its reliability that day, then flies at 320 km/h until it lands.
// The first landing after 100 days services it. Normal breakdowns also keep a quarter of the counter: not modelled here.
const WORN_SERVICE_DAYS = 100; // DEF_SERVINT_DAYS_AIRCRAFT
const WORN_BROKEN_SPEED = 320.0; // SPEED_LIMIT_BROKEN, before the plane_speed divisor
const WORN_DAILY_LOSS = 80; // decay_speed 20 << 2, out of 65536
const WORN_REDUCED_BONUS = 0x6666; // added to the reliability by reduced breakdowns
const WORN_LEVEL_SHIFT = 10;
const WORN_LAST_LEVEL = 61; // levels 61 to 63 share one threshold
const WORN_LUCKY = 25; // extra points of a lucky day, and its odds
const WORN_PERFECT = 100;
// _breakdown_chance (vehicle.cpp), by level.
WORN_THRESHOLDS <- [3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 13, 13, 13, 13, 14, 15, 16,
    17, 19, 21, 25, 28, 31, 34, 37, 40, 44, 48, 52, 56, 60, 64, 68, 72, 80, 90, 100, 110, 120, 130, 140, 150, 170, 190, 210, 230, 250];

// top: best reading of each model, saved. tables and lost: the law of the game, the same whatever the order of the calls.
// choices, seen and recent: models on sale, readings and sorted models of this visit. Then the line being quoted: its number
// when it is worn, its worn models (out), what a full old plane earns (before), the share that each pair gains, last year's
// revenue of one old plane (real).
OPEX_RENEW_WORN <- { top = {}, tables = {}, lost = {}, bonus = 0, forever = false, divisor = 1.0,
    choices = null, seen = {}, recent = {},
    line = null, distance = 0, airport = -1, out = {}, before = {}, shares = {}, real = {},
    choose = null, project = null, trip = null, log = null };

// A reading below the best one proves the last phase. A model we own but cannot buy has finished it, unless models never expire.
function OpexRenewWornModel(engine)
{
  local state = OPEX_RENEW_WORN;
  if (engine in state.seen) return state.seen[engine];
  local top = state.top;
  local now = AIEngine.GetReliability(engine);
  if (!(engine in top) || now > top[engine]) top[engine] <- now;
  local model = { now = now, ageing = now < top[engine] || (!state.forever && !AIEngine.IsBuildable(engine)) };
  state.seen[engine] <- model;
  return model;
}

// Counter after n days: n + 25 K, K binomial (n, 1/25). p[n]: odds that it has reached the threshold. sum[n]: running total.
function OpexRenewWornTable(threshold, days)
{
  local tables = OPEX_RENEW_WORN.tables;
  if (!(threshold in tables)) tables.rawset(threshold, { p = [0.0], sum = [0.0], none = 1.0 });
  local table = tables[threshold];
  local p = table.p, sum = table.sum, none = table.none;
  local ordinary = WORN_LUCKY - 1.0;
  for (local day = p.len(); day <= days; day++) {
    none *= ordinary / WORN_LUCKY;
    local reached = 1.0;
    if (day < threshold) {
      local most = (threshold - day - 1) / WORN_LUCKY;
      if (most > day) most = day;
      local term = none;
      local safe = none;
      for (local k = 1; k <= most; k++) {
        term = term * (day - k + 1) / (ordinary * k);
        safe += term;
      }
      reached = safe < 1.0 ? 1.0 - safe : 0.0;
    }
    p.append(reached);
    sum.append(sum[day - 1] + reached);
  }
  table.none = none;
  return table;
}

// Odds of a breakdown within these rolling days. The reliability already includes the bonus of reduced breakdowns.
function OpexRenewWornOdds(reliability, days)
{
  local bonus = OPEX_RENEW_WORN.bonus;
  local level = (reliability > bonus ? reliability : bonus) >> WORN_LEVEL_SHIFT;
  return OpexRenewWornTable(WORN_THRESHOLDS[level < WORN_LAST_LEVEL ? level : WORN_LAST_LEVEL], days).p[days];
}

// Flight days covered broken between two services. next[i]: what is left to lose when the counter restarts at leg i.
function OpexRenewWornLost(flight, ground, legs, reliability)
{
  local bonus = OPEX_RENEW_WORN.bonus;
  local highest = WORN_LAST_LEVEL << WORN_LEVEL_SHIFT;
  local step = flight + ground;
  local taxi = ground / 2;
  local next = array(legs + 1, 0.0);
  for (local first = legs - 1; first >= 0; first--) {
    local broken = 0.0, lost = 0.0;
    for (local leg = first; leg < legs; leg++) {
      local rolled = (leg - first) * step + taxi;
      local worn = reliability + bonus - WORN_DAILY_LOSS * leg * step;
      // A plane that breaks down on the ground is slow for the whole flight.
      local start = OpexRenewWornOdds(worn, rolled);
      if (start < broken) start = broken;
      local during = 0.0;
      local day = 1;
      while (day <= flight) {
        // The days that share a threshold are read together.
        local now = worn - WORN_DAILY_LOSS * day;
        local level = bonus >> WORN_LEVEL_SHIFT;
        local last = flight;
        if (now >= highest) {
          level = WORN_LAST_LEVEL;
          last = day + (now - highest) / WORN_DAILY_LOSS;
        } else if (now > bonus) {
          level = now >> WORN_LEVEL_SHIFT;
          last = day + (now - (level << WORN_LEVEL_SHIFT)) / WORN_DAILY_LOSS;
        }
        if (last > flight) last = flight;
        local sum = OpexRenewWornTable(WORN_THRESHOLDS[level], rolled + last).sum;
        during += sum[rolled + last] - sum[rolled + day - 1];
        day = last + 1;
      }
      during -= start * flight;
      lost += (start - broken) * flight + (during > 0.0 ? during : 0.0);
      local end = OpexRenewWornOdds(worn - WORN_DAILY_LOSS * flight, rolled + flight);
      if (end < start) end = start;
      lost += (end - broken) * next[leg + 1];
      broken = end;
    }
    next[first] = lost;
  }
  return next[0];
}

// Mean days that breakdowns add to a trip at this reading (0 to 100).
function OpexRenewWornDays(trip, speed, now)
{
  local state = OPEX_RENEW_WORN;
  local slower = speed * state.divisor / WORN_BROKEN_SPEED - 1.0;
  if (slower <= 0.0) return 0.0;
  local flight = (trip.flightDays + 0.5).tointeger();
  local ground = (trip.oneWayDays - trip.flightDays + 0.5).tointeger();
  // First landing after the service interval, counted on the exact trip.
  local legs = (WORN_SERVICE_DAYS / trip.oneWayDays).tointeger() + 1;
  // GetReliability is reliability * 101 >> 16: take the middle of that range.
  local reliability = (2 * now + 1) * 32768 / 101;
  // From here up, the last level holds until the service and a better plane loses as much.
  local enough = (WORN_LAST_LEVEL << WORN_LEVEL_SHIFT) - state.bonus + WORN_DAILY_LOSS * legs * (flight + ground);
  if (reliability > enough) reliability = enough;
  local key = flight + "/" + ground + "/" + legs + "/" + reliability;
  if (!(key in state.lost)) state.lost.rawset(key, OpexRenewWornLost(flight, ground, legs, reliability) / legs);
  return slower * state.lost[key];
}

// A model is worn on the quoted line when it is ageing and already flies longer there than a perfect plane.
function OpexRenewWornOut(engine)
{
  local state = OPEX_RENEW_WORN;
  if (engine in state.out) return state.out[engine];
  local model = OpexRenewWornModel(engine);
  local out = false;
  if (model.ageing) {
    local speed = AIEngine.GetMaxSpeed(engine);
    local trip = state.trip(speed, 1, state.distance, engine, state.airport);
    out = OpexRenewWornDays(trip, speed, model.now) > OpexRenewWornDays(trip, speed, WORN_PERFECT);
  }
  state.out[engine] <- out;
  return out;
}

// Replaces OpexAirTripModel only while a worn line is quoted: breakdowns lengthen the trip.
function OpexRenewWornTrip(speed, capacity, distance, engineId, airportType)
{
  local trip = OPEX_RENEW_WORN.trip(speed, capacity, distance, engineId, airportType);
  trip.oneWayDays += OpexRenewWornDays(trip, speed, OpexRenewWornModel(engineId).now);
  trip.roundTripDays = 2.0 * trip.oneWayDays;
  trip.tripsPerMonth = OpexEstimDaysPerMonth() / trip.oneWayDays;
  trip.capacityPerPlane = capacity * trip.tripsPerMonth;
  return trip;
}

// Payment per day of a full plane on the quoted line, breakdowns included.
function OpexRenewWornPayment(engine, cargo, seats, mailCargo, bags)
{
  local state = OPEX_RENEW_WORN;
  local distance = state.distance;
  local trip = OpexRenewWornTrip(AIEngine.GetMaxSpeed(engine), seats, distance, engine, state.airport);
  local days = OpexCeilDiv(trip.oneWayDays, 1);
  local total = seats * AICargo.GetCargoIncome(cargo, distance, days);
  if (bags > 0) total += bags * AICargo.GetCargoIncome(mailCargo, distance, days);
  return total / trip.oneWayDays;
}

function OpexRenewWornCargo(line, catalog)
{
  return ("cargo" in line) ? line.cargo : catalog.paxCargo;
}

// What a full new plane earns more per day than a full old one, as a share.
function OpexRenewWornShare(line, vehicle, target, catalog, hangar)
{
  local state = OPEX_RENEW_WORN;
  local vehicles = AIVehicle;
  local cargo = OpexRenewWornCargo(line, catalog);
  local cabin = vehicles.GetCapacity(vehicle, cargo);
  // A mail plane flies on this line without a seat. It has its own renewal.
  if (cabin <= 0) return 0.0;
  local old = vehicles.GetEngineType(vehicle);
  local pair = old + ">" + target;
  if (pair in state.shares) return state.shares[pair];
  local mailCargo = (cargo == catalog.paxCargo && "mailCargo" in catalog) ? catalog.mailCargo : -1;
  if (!(old in state.before)) {
    local oldBags = mailCargo < 0 ? 0 : vehicles.GetCapacity(vehicle, mailCargo);
    state.before.rawset(old, OpexRenewWornPayment(old, cargo, cabin, mailCargo, oldBags));
  }
  // -1 for a model that is no longer sold. Refitted for mail, a plane carries its seats and its hold together
  // (Engine::DetermineCapacity).
  local seats = vehicles.GetBuildWithRefitCapacity(hangar, target, cargo);
  local bags = mailCargo < 0 ? 0 : vehicles.GetBuildWithRefitCapacity(hangar, target, mailCargo) - seats;
  local before = state.before[old];
  local share = before > 0 ? OpexRenewWornPayment(target, cargo, seats, mailCargo, bags) / before - 1.0 : 0.0;
  state.shares.rawset(pair, share);
  return share;
}

// The forecast counts the breakdown days, but a weak demand hides the seats and bags that a smaller plane loses.
// On a worn line, a full new plane must earn more, and the gain cannot exceed that share of last year's revenue.
function OpexRenewWornProject(line, vehicle, newEngine, catalog, hangar, kDec = -1)
{
  local state = OPEX_RENEW_WORN;
  if (line.lineId != state.line) return state.project(line, vehicle, newEngine, catalog, hangar, kDec);
  local share = OpexRenewWornShare(line, vehicle, newEngine, catalog, hangar);
  if (share <= 0) return null;
  ::OpexAirTripModel = OpexRenewWornTrip;
  local project = state.project(line, vehicle, newEngine, catalog, hangar, kDec);
  ::OpexAirTripModel = state.trip;
  if (project == null) return null;
  // 1.0 when no plane of this model has flown here for a full year: the forecast decides alone.
  local old = AIVehicle.GetEngineType(vehicle);
  if (!(old in state.real)) state.real.rawset(old, OpexAirLineEstimateFleetModelFactor(line, old, 1.0));
  local real = state.real[old];
  if (real == 1.0 || project.deltaP + project.deltaE + project.deltaA <= real * share) return project;
  return OpexEstimVProject(project.mode, project.deltaR, project.deltaE, project.deltaA, project.deltaC, kDec,
      { observed = real * share });
}

// Most recent design first.
function OpexRenewWornOrder(a, b)
{
  return b.date != a.date ? b.date - a.date : a.plane.id - b.plane.id;
}

// The most recent model whose reliability has not begun to fall and that pays for its purchase. It stays reliable for the
// longest time: the line changes its planes once, not twice. For the same reason, never an older design than the worn plane,
// nor a small plane for a big one: the ordinary choice would replace it at a next visit.
function OpexRenewWornNewest(line, vehicle, catalog)
{
  local state = OPEX_RENEW_WORN;
  state.before = {};
  state.shares = {};
  state.real = {};
  local engines = AIEngine, airports = AIAirport;
  local choices = state.choices;
  local type = state.airport, other = airports.GetAirportType(line.stationB);
  if (choices == null || !(type in choices) || choices[type] == null) return null;
  if (!OpexAirTypeKnown(type) || !OpexAirTypeKnown(other)) return null;
  if (!(type in state.recent)) {
    local models = [];
    foreach (plane in choices[type]) models.append({ plane = plane, date = engines.GetDesignDate(plane.id) });
    models.sort(OpexRenewWornOrder);
    state.recent.rawset(type, models);
  }
  local old = AIVehicle.GetEngineType(vehicle);
  local since = engines.GetDesignDate(old), big = engines.GetPlaneType(old) == airports.PT_BIG_PLANE;
  local airport = ("originA" in line) && airports.IsAirportTile(line.originA) ? line.originA : line.stationA;
  local hangar = airports.GetHangarOfAirport(airport);
  foreach (model in state.recent[type]) {
    if (model.date <= since) return null;
    local plane = model.plane;
    if (big && plane.planeType != airports.PT_BIG_PLANE) continue;
    if (OpexRenewWornModel(plane.id).ageing || !OpexAirPlaneInRange(plane, state.distance)
        || !OpexAirAirportAcceptsPlane(other, plane.planeType)) continue;
    // Only the sign of the profit matters here, not its rank: no discount factor.
    local project = OpexRenewWornProject(line, vehicle, plane.id, catalog, hangar, 0);
    if (project != null && project.deltaP > 0) return plane.id;
  }
  return null;
}

// A line is worn when one of its planes is of a worn model, mail planes excepted. Any other line keeps its ordinary choice,
// unless that model is worn there.
function OpexRenewWornChoose(line, catalog)
{
  local state = OPEX_RENEW_WORN;
  local vehicle = AIVehicle;
  state.line = null;
  state.out = {};
  state.distance = ("distance" in line && line.distance > 0) ? line.distance
      : AIMap.DistanceManhattan(line.stationA, line.stationB);
  state.airport = AIAirport.GetAirportType(line.stationA);
  foreach (v in line.vehicles) {
    if (!vehicle.IsValidVehicle(v) || !OpexRenewWornOut(vehicle.GetEngineType(v))
        || vehicle.GetCapacity(v, OpexRenewWornCargo(line, catalog)) <= 0) continue;
    state.line = line.lineId;
    return OpexRenewWornNewest(line, v, catalog);
  }
  local target = state.choose(line, catalog);
  return target != null && OpexRenewWornOut(target) ? null : target;
}

// Journal only: the quote carries what its order will print.
function OpexRenewWornLoggedProject(line, vehicle, newEngine, catalog, hangar, kDec = -1)
{
  local project = OpexRenewWornProject(line, vehicle, newEngine, catalog, hangar, kDec);
  local state = OPEX_RENEW_WORN;
  if (project == null || line.lineId != state.line) return project;
  local old = AIVehicle.GetEngineType(vehicle);
  project.worn <- " veh=" + vehicle + " distance=" + state.distance + " lost="
      + (state.top[old] - OpexRenewWornModel(old).now) + " old=" + old + " target=" + newEngine;
  return project;
}

// Journal only: one line per exchange ordered by this rule.
function OpexRenewWornLog(kind, id, project)
{
  if (project != null && ("worn" in project)) OpexDecide("AIR_RENEW_WORN", "line=" + id + project.worn);
  return OPEX_RENEW_WORN.log(kind, id, project);
}

function OpexRenewWornVisit(ym, previous, cache, stats)
{
  local state = OPEX_RENEW_WORN;
  local setting = "difficulty.vehicle_breakdowns";
  local breakdowns = AIGameSettings.IsValid(setting) ? AIGameSettings.GetValue(setting) : 0;
  // No breakdown, no lost day.
  if (breakdowns <= 0 || this._lines == null || this._catalog == null) return this._wornVisitBase(ym, previous, cache, stats);
  local bonus = breakdowns == 1 ? WORN_REDUCED_BONUS : 0;
  if (bonus != state.bonus) {
    state.bonus = bonus;
    state.lost = {};
  }
  setting = "vehicle.never_expire_vehicles";
  state.forever = AIGameSettings.IsValid(setting) && AIGameSettings.GetValue(setting) != 0;
  state.divisor = OpexPlaneSpeedDivisor();
  state.seen = {};
  state.recent = {};
  // Read every model on sale at each visit: its best reading may come before we own one.
  local choices = ("airPlaneChoicesByAirport" in this._catalog) ? this._catalog.airPlaneChoicesByAirport : null;
  state.choices = choices;
  if (choices != null) foreach (type, planes in choices) {
    if (planes != null) foreach (plane in planes) if (!(plane.id in state.seen)) OpexRenewWornModel(plane.id);
  }
  state.line = null;
  state.choose = OpexAirBestEngineForLine;
  state.project = OpexEstimAirRenewProject;
  state.trip = OpexAirTripModel;
  state.log = OpexEstimVLog;
  ::OpexAirBestEngineForLine = OpexRenewWornChoose;
  ::OpexEstimAirRenewProject = OpexRenewWornProject;
  if (DECISION_LOG) {
    ::OpexEstimAirRenewProject = OpexRenewWornLoggedProject;
    ::OpexEstimVLog = OpexRenewWornLog;
  }
  local result = null, error = null;
  try {
    result = this._wornVisitBase(ym, previous, cache, stats);
  } catch (err) {
    error = err;
  }
  ::OpexAirBestEngineForLine = state.choose;
  ::OpexEstimAirRenewProject = state.project;
  ::OpexAirTripModel = state.trip;
  ::OpexEstimVLog = state.log;
  if (error != null) throw error;
  return result;
}

function OpexSaveWorn()
{
  local data = this._saveBeforeWorn();
  data.airRenewWorn <- clone OPEX_RENEW_WORN.top;
  return data;
}

function OpexLoadWorn(version, data)
{
  this._loadBeforeWorn(version, data);
  local top = {};
  OPEX_RENEW_WORN.top = top;
  if (typeof data != "table" || !("airRenewWorn" in data) || typeof data.airRenewWorn != "table") return;
  foreach (engine, value in data.airRenewWorn)
    if (typeof engine == "integer" && typeof value == "integer") top[engine] <- value;
}

// The real revenue of a line is read by the line estimator, whatever its own setting.
if (!("OpexAirLineEstimateFleetModelFactor" in this)) require("air_estim_ligne.nut");
OpexAI._saveBeforeWorn <- OpexAI.Save;
OpexAI.Save <- OpexSaveWorn;
OpexAI._loadBeforeWorn <- OpexAI.Load;
OpexAI.Load <- OpexLoadWorn;
OpexAI._wornVisitBase <- OpexAI._renewVisit;
OpexAI._renewVisit <- OpexRenewWornVisit;
