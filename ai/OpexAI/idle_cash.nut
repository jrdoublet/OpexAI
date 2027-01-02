// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* VERROUS-EMPRUNT (21/12/2026). The cash the projects leave idle, used for
 * aircraft renewal (air_renew.nut, setting air_renew_idle).
 *
 * The outstanding loan says whether the company was ever richer than its
 * repayment floor, once and for all. What matters is whether the openings need
 * the cash now, and the known projects do not tell it: they are published a few
 * at a time, so an empty list may simply mean the next pass is unfinished.
 * To measure the available cash at the end of every project pass, the
 * balance is what the openings did not take. The lowest of the month is the
 * purse of the next one:
 * - one purse for all: what one investment spends, the other no longer has;
 * - a live project ranked above that costs more than the purse is one the
 *   company saves for: nothing is bought. One that costs less was payable all
 *   month and not built, so cash is not what it waits for;
 * - capital engaged by the works in progress stays out of it.
 * No constant. Loaded once, before instantiation, by air_renew_idle. */

/* Transient, never saved: null is unknown, and buys nothing.
 * low: lowest balance seen since the purse was opened; purse: what the passes
 * of the previous month left, less what was spent since; month: its month. */
OPEX_IDLE <- { low = null, purse = null, month = null, scan = null, book = null, noForecast = 0 };

/* One review month of backlog, not a permanent demand update.
 * Use only the stock matched at both ends, never add it to the forecast.
 * The same quote feeds model choice and the marginal project. */
function OpexRenewQuote(line, catalog, skipUnknown = false)
{
  local monthly = OpexAirRenewForecast(line);
  if (monthly <= 0 && AIR_RENEW_FORECAST) {
    if (DECISION_LOG) OPEX_IDLE.noForecast++;
    return skipUnknown ? null : line;
  }
  local a = OpexAirLineStationId(line, 0);
  local b = OpexAirLineStationId(line, 1);
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)) return line;
  local cargo = ("cargo" in line) ? line.cargo : catalog.paxCargo;
  local left = AIStation.GetCargoWaiting(a, cargo);
  local right = AIStation.GetCargoWaiting(b, cargo);
  local stock = left < right ? left : right;
  if (stock <= monthly) return line;
  local quote = clone line;
  quote.rawset("airMonthlyPax", stock);
  return quote;
}

// Growth keeps the original stock quote. Only renewal selects this alternative.
OpexRenewDemand <- OpexRenewQuote;
const AIR_RENEW_RATING_SCALE = 100; // OpexStationRatingForHeadway returns percent.

function OpexRenewObservedQuote(line, catalog, skipUnknown = false)
{
  local quote = OpexRenewQuote(line, catalog, skipUnknown);
  if (quote == null || !AIR_TOWN_SHUTTLE) return quote;
  local st = OPEX_AIR_TOWN_SHUTTLE;
  if (!st.ends.len() && !st.before.len()) return quote;
  // Completed ends are followed for diagnostics only. Never trade on those samples.
  if (!OpexAirTownShuttleDue(line) || !("lineId" in line) || !("distance" in line)
      || line.distance <= 0 || !AIAirport.IsAirportTile(line.stationA)) return quote;
  local monthly = OpexAirRenewForecast(quote);
  if (monthly <= 0) return quote;
  local keyA = OpexAirTownShuttleKey(line, false), keyB = OpexAirTownShuttleKey(line, true);
  local a = OpexAirTownShuttleFill(keyA, 0), b = OpexAirTownShuttleFill(keyB, 0);
  local load = a.n > 0 ? a.load.tofloat() / a.n : 0.0;
  if (b.n > 0 && b.load > load * b.n) load = b.load.tofloat() / b.n;
  if (load <= 0) return quote;
  local v = line.vehicles[0];
  if (!AIVehicle.IsValidVehicle(v)) return quote;
  local engine = AIVehicle.GetEngineType(v);
  local trip = OpexAirTripModel(AIEngine.GetMaxSpeed(engine), load, line.distance,
      engine, AIAirport.GetAirportType(line.stationA));
  // Invert the rating applied by OpexAirEconomics. At model selection
  // price one plane at the observed mean, never multiply pre-growth
  // loads by the new fleet size. Also cover actual directional traffic
  // over the last closed year at the project cadence.
  local n = line.vehicles.len();
  local rating = OpexStationRatingForHeadway(trip.roundTripDays);
  if (rating <= 0) return quote;
  local floorPax = trip.capacityPerPlane * AIR_RENEW_RATING_SCALE / rating;
  local annual = (keyA in st.before) ? st.before[keyA].load[0] : 0;
  if (keyB in st.before && st.before[keyB].load[0] > annual) annual = st.before[keyB].load[0];
  if (annual > 0) {
    local carried = annual.tofloat() / AIR_MAIL_MONTHS_PER_YEAR;
    local fleetFloor = carried * AIR_RENEW_RATING_SCALE / OpexStationRatingForHeadway(trip.roundTripDays / n);
    if (fleetFloor > floorPax) floorPax = fleetFloor;
  }
  if (DECISION_LOG) OpexDecide("AIR_RENEW_LOAD", "line=" + line.lineId + " planes=" + n
      + " engine=" + engine + " a=" + a.load + "/" + a.n + " b=" + b.load + "/" + b.n
      + " annual=" + annual + " monthly=" + monthly + " floor=" + floorPax);
  if (floorPax <= monthly) return quote;
  if (quote == line) quote = clone quote;
  quote.rawset("airMonthlyPax", floorPax);
  return quote;
}

function OpexIdleSee()
{
  OpexIdleMonth();
  local left = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (OPEX_IDLE.low == null || left < OPEX_IDLE.low) OPEX_IDLE.low = left;
}

/* End of a completed project pass. */
function OpexFinalizeChainBuildPassIdleCash(year, builtCount, chainBuildFactor, chainStopReason, discardedInPass)
{
  OpexIdleSee();
  return this._idleBaseOutcome(year, builtCount, chainBuildFactor, chainStopReason, discardedInPass);
}

/* Roll before both observations and requests, whichever comes first. */
function OpexIdleMonth()
{
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  if (OPEX_IDLE.month != month) {
    OPEX_IDLE.purse = OPEX_IDLE.month == month - 1 ? OPEX_IDLE.low : null;
    OPEX_IDLE.month = month;
    OPEX_IDLE.book = null;
    OPEX_IDLE.low = null;
  }
}

function OpexIdlePurse(owner)
{
  OpexIdleMonth();
  if (OPEX_IDLE.scan != null && OPEX_IDLE.book == null) {
    OPEX_IDLE.book = OPEX_IDLE.scan(owner);
    if (OPEX_IDLE.purse != null) OPEX_IDLE.purse -= OPEX_IDLE.book.reserved;
  }
  if (OPEX_IDLE.purse == null) return null;
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  // Other projects may have lowered the live balance since the order.
  // An exchange already paid still counts against the purse, never twice against cash.
  local book = OPEX_IDLE.book;
  if (book != null && cash < OPEX_IDLE.purse + book.reserved) {
    foreach (v, price in book.pending) {
      if (AIVehicle.IsValidVehicle(v) && OpexRenewPending(v)) cash -= price;
    }
  }
  // Both balances are gross. Engaged capital excludes the train held by OpexAvailableCapital.
  return (OPEX_IDLE.purse < cash ? OPEX_IDLE.purse : cash)
      - RAIL_SERVICE_RATING_HOLD.amount - OpexCityFeederEngagedCapital(owner);
}

/* The balance left is seen as well: a purse opened before the next pass must
 * not count this money again. */
function OpexIdleSpent(amount)
{
  if (OPEX_IDLE.purse != null && amount > 0) OPEX_IDLE.purse -= amount;
  OpexIdleSee();
}

/* true when the company saves for a live project ranked above this score, or
 * while the portfolio is unknown: an unknown list is not an empty one. */
function OpexIdleAwaited(owner, purse, score)
{
  OpexEnsureSelection(owner);
  local projects = owner._projects;
  if (projects == null) return true;
  local kDec = OpexGetCachedDiscountFactor();
  local ahead = {};
  if (("best" in projects) && projects.best != null)
    foreach (project in projects.best) OpexCityFeederRankAhead(owner, project, score, kDec, ahead);
  if (("candidateGroups" in projects) && projects.candidateGroups != null)
    foreach (key, group in projects.candidateGroups)
      foreach (project in group) OpexCityFeederRankAhead(owner, project, score, kDec, ahead);
  foreach (key, entry in ahead) if (entry.cost > purse) return true;
  return false;
}

OpexAI._idleBaseOutcome <- OpexAI._finalizeChainBuildPass;
OpexAI._finalizeChainBuildPass <- OpexFinalizeChainBuildPassIdleCash;

// Do not reopen a purse: Save can interrupt a purchase before its debit.
// Only the two guards cannot be reconstructed from the engine's balance.
function OpexSaveIdleCash()
{
  local data = this._saveBeforeIdleCash();
  local state = { stopped = OPEX_AIR_RENEW_CASH_STOP };
  if ("served" in OPEX_IDLE && OPEX_IDLE.served != null) state.line <- OPEX_IDLE.served.lineId;
  data.idleGuards <- state;
  return data;
}

function OpexLoadIdleCash(version, data)
{
  this._loadBeforeIdleCash(version, data);
  if (typeof data != "table" || !("idleGuards" in data) || typeof data.idleGuards != "table") return;
  local state = data.idleGuards;
  if ("stopped" in state && typeof state.stopped == "bool") ::OPEX_AIR_RENEW_CASH_STOP = state.stopped;
  if ("served" in OPEX_IDLE && "line" in state && typeof state.line == "integer")
    OPEX_IDLE.served <- { lineId = state.line };
}

if ("Save" in OpexAI) {
  OpexAI._saveBeforeIdleCash <- OpexAI.Save;
  OpexAI.Save <- OpexSaveIdleCash;
  OpexAI._loadBeforeIdleCash <- OpexAI.Load;
  OpexAI.Load <- OpexLoadIdleCash;
}

// A failed purchase is never returned to service, even after the usual timeout.
function OpexIdleTrack(owner, plane)
{
  if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
  // No deadline. The first retry supplies the send date and attempt count.
  owner._vehiclesToRetire.rawset(plane, { lineId = -1, mandatory = true });
}

function OpexIdleDiscard(owner, plane)
{
  if (AIVehicle.IsStoppedInDepot(plane) && AIVehicle.SellVehicle(plane)) delete owner._vehiclesToRetire[plane];
}
