// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Company safety net, bit 64 of save_review_fix (on by default). Loaded once,
 * before the class is instantiated, near the end of
 * OpexLoadBusDistrictSettings (settings.nut). With the bit off: neither module
 * nor substitution.
 *
 * Trigger: the game event ET_COMPANY_IN_TROUBLE for our own company. The game
 * counts the monthly checks where cash + max loan - loan is negative and
 * sends the event at the fourth one (economy.cpp, CompanyCheckBankrupt). The
 * event goes to every company: GetCompanyID() is tested. No counter and no
 * threshold are kept here.
 * - At the event: arm, freeze OpexAvailableCapital at 0 for every mode, and
 *   make the step of the alert month due.
 * - The step of the alert month is done once, by the first of the monthly slot
 *   (_tryBuildCompanyHq, called once a month by _dispatchRepay) and the pass of
 *   the retirement queue (_scrapRetiredVehicles); the slot of that month is
 *   then skipped. It commits empty aircraft in time first, then the late ones,
 *   then the loaded ones in time, and holds them: sent to a hangar, stopped
 *   there, not sold.
 * - At the slot of a later month, margin = cash + max loan - loan, the game rule:
 *   margin < 0: the held aircraft become sellable; commit passenger aircraft to
 *   the existing retirement queue (sold in a hangar under a final peer check)
 *   until the pending tickets cover the deficit and one month of outgoings per
 *   check before the last counted arrival;
 *   0 <= margin < one month of outgoings: the held aircraft are released, the
 *   other tickets wait;
 *   margin >= one month of outgoings: cancel the pending tickets, then 'safe';
 *   one month later, still there: 'disarm', the freeze is lifted.
 * - At each pass of the queue, margin >= one month of outgoings cancels every
 *   ticket still held or queued.
 * The loan is read, never changed. The last aircraft of every line is kept,
 * at the commit and when a held one would become sellable. A held ticket is
 * hidden from the queue, so from its identity check: the net applies it
 * before any command to that number.
 * No train, road vehicle, ship, mail aircraft, station or airport is sold.
 * Spending paths that read the bank balance directly are not frozen. */

/* armed: net armed; month: month index of the last event; safe: month index of
 * the first solvent slot, or null; tickets: vehicle -> lineId committed here;
 * held: vehicle -> true, committed in the alert month, kept in a hangar and
 * hidden from the queue while it runs; due: the step of the alert month is
 * still to be done; stepMonth: month index of that step; capital: the
 * OpexAvailableCapital frozen away while armed, null otherwise; aside:
 * vehicle -> retirement ticket taken out of the queue by the armed pass while
 * it runs; units: aircraft unit numbers preserved through autoreplace. */
OPEX_TROUBLE <- { armed = false, month = null, safe = null, tickets = {}, held = {}, due = false, stepMonth = null,
    capital = null, aside = {}, units = {} };
// Read once at loading: both modules are required earlier in OpexLoadBusDistrictSettings.
OPEX_TROUBLE.upgrade <- ("AIR_UPGRADE" in this) ? AIR_UPGRADE : null;
OPEX_TROUBLE.renewing <- ("OpexRenewPending" in this) ? OpexRenewPending : null;
if (!("OpexOperatingMonthOutgoings" in this)) require("operating_month.nut");

function OpexTroubleMonth(date)
{
  return AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
}

/* The game rule (economy.cpp): the counter runs while this is negative. */
function OpexTroubleMargin()
{
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  return cash + AICompany.GetMaxLoanAmount() - AICompany.GetLoanAmount();
}

/* Days until the first day of next month, when the game checks again. */
function OpexTroubleDaysToCheck()
{
  local today = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(today);
  local month = AIDate.GetMonth(today);
  local next = month < AIR_MAIL_MONTHS_PER_YEAR ? AIDate.GetDate(year, month + 1, 1)
      : AIDate.GetDate(year + 1, 1, 1);
  return next - today;
}

function OpexTroubleNoCapital()
{
  return 0;
}

function OpexTroubleFreeze()
{
  local st = OPEX_TROUBLE;
  if (st.capital != null) return;
  st.capital = ::OpexAvailableCapital;
  ::OpexAvailableCapital = OpexTroubleNoCapital;
}

function OpexTroubleThaw()
{
  local st = OPEX_TROUBLE;
  if (st.capital == null) return;
  ::OpexAvailableCapital = st.capital;
  st.capital = null;
}

/* Live passenger aircraft of the line that no retirement ticket holds. */
function OpexTroubleKept(owner, line)
{
  local retire = owner._vehiclesToRetire;
  local kept = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    if (retire != null && (v in retire)) continue;
    kept++;
  }
  return kept;
}

/* An airport exchange in progress at either end keeps the line out. */
function OpexTroubleUpgrading(line)
{
  local upgrade = OPEX_TROUBLE.upgrade;
  if (upgrade == null || (upgrade.ticket == null && upgrade.closed < 0)) return false;
  local a = OpexAirLineStationId(line, 0);
  local b = OpexAirLineStationId(line, 1);
  if (upgrade.closed >= 0 && (a == upgrade.closed || b == upgrade.closed)) return true;
  return upgrade.ticket != null && (a == upgrade.ticket.sid || b == upgrade.ticket.sid);
}

/* Days before the aircraft can be in a hangar: 0 at a station or in a depot,
 * else the estimator's flight time to the destination of its current order;
 * without a valid destination, the farther end of its line, and unknown
 * (null) when the line is gone or the estimator has no answer. */
function OpexTroubleEta(line, v)
{
  local state = AIVehicle.GetState(v);
  if (state == AIVehicle.VS_AT_STATION || AIVehicle.IsStoppedInDepot(v)) return 0;
  local here = AIVehicle.GetLocation(v);
  local target = AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT);
  local distance = 0;
  if (AIMap.IsValidTile(target)) distance = OpexFlightDistance(here, target);
  else if (line == null) return null;
  else {
    local a = OpexFlightDistance(here, line.stationA);
    local b = OpexFlightDistance(here, line.stationB);
    distance = a > b ? a : b;
  }
  local trip = OpexAirPhysicalOneWayDaysBySpeed(distance, AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)),
      null, null);
  if (trip == null) return null;
  return trip.oneWayDays;
}

/* Checks crossed before an arrival in eta days (0: before the next check);
 * null when the arrival is unknown. */
function OpexTroubleMonthsTo(eta)
{
  if (eta == null) return null;
  local today = AIDate.GetCurrentDate();
  local crossed = OpexTroubleMonth(today + eta.tointeger()) - OpexTroubleMonth(today);
  return crossed;
}

/* Arrival a strictly before arrival b; an unknown arrival (null) comes after
 * every known one. */
function OpexTroubleBefore(a, b)
{
  if (a == null) return false;
  return b == null || a < b;
}

/* since: days from the first of January of last year to today. */
function OpexTroublePlane(line, v, toCheck, since)
{
  local age = AIVehicle.GetAge(v);
  local days = age < since ? age : since;
  // The current day counts: a plane bought today has one day of profit.
  if (days < 1) days = 1;
  local eta = OpexTroubleEta(line, v);
  return { v = v, line = line, load = AIVehicle.GetCargoLoad(v, line.cargo), eta = eta,
      inTime = OpexTroubleBefore(eta, toCheck), days = days, value = AIVehicle.GetCurrentValue(v),
      profit = AIVehicle.GetProfitThisYear(v) + AIVehicle.GetProfitLastYear(v) };
}

/* Those in a hangar before the next check first: a later sale does not stop
 * the game counter. Among the late ones, the earliest arrival first (unknown
 * last). Then the least load on board: a full aircraft sent to a hangar lands
 * without unloading. Then, among those in time, the lowest observed profit per
 * day (cross products, integers); then the nearest, then the smallest id. */
function OpexTroubleOrder(a, b)
{
  if (a.inTime != b.inTime) return a.inTime ? -1 : 1;
  if (!a.inTime && a.eta != b.eta) {
    local first = OpexTroubleBefore(a.eta, b.eta);
    return first ? -1 : 1;
  }
  if (a.load != b.load) return a.load < b.load ? -1 : 1;
  if (a.inTime) {
    local left = a.profit * b.days;
    local right = b.profit * a.days;
    if (left != right) return left < right ? -1 : 1;
    if (a.eta != b.eta) return a.eta < b.eta ? -1 : 1;
  }
  if (a.v != b.v) return a.v < b.v ? -1 : 1;
  return 0;
}

/* Arrays only: the order never depends on a table traversal. */
function OpexTroubleCandidates(owner, toCheck)
{
  local out = [];
  if (owner._lines == null) return out;
  local retire = owner._vehiclesToRetire;
  local renewing = OPEX_TROUBLE.renewing;
  local today = AIDate.GetCurrentDate();
  local since = today - AIDate.GetDate(AIDate.GetYear(today) - 1, 1, 1);
  foreach (line in owner._lines) {
    if (line == null || !("mode" in line) || line.mode != "air" || !("vehicles" in line)
        || line.vehicles == null || !("cargo" in line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (("airPickup" in line) && line.airPickup != null) continue;
    if (!AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)) continue;
    if (OpexTroubleKept(owner, line) < 2 || OpexTroubleUpgrading(line)) continue;
    local mailAction = ("airMailAction" in line) && line.airMailAction != null;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      if (retire != null && (v in retire)) continue;
      if (mailAction && line.airMailAction.vehicle == v) continue;
      if (renewing != null && renewing(v)) continue;
      out.append(OpexTroublePlane(line, v, toCheck, since));
    }
  }
  out.sort(OpexTroubleOrder);
  return out;
}

function OpexTroublePending()
{
  local keys = [];
  foreach (v, lineId in OPEX_TROUBLE.tickets) keys.append(v);
  keys.sort();
  return keys;
}

function OpexTroubleHeldList()
{
  local keys = [];
  foreach (v, ignored in OPEX_TROUBLE.held) keys.append(v);
  keys.sort();
  return keys;
}

/* Pending tickets of live, uncrashed aircraft. Those that can be in a hangar
 * before the next check cover the deficit. The late ones are summed apart,
 * with the first and the last check crossed before their arrivals; a ticket
 * whose line is gone is estimated from its current order. */
function OpexTroubleCovered(owner, toCheck)
{
  local out = {
    inTime = 0, late = 0, lateList = [], first = null, last = 0
  };
  foreach (v in OpexTroublePending()) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    local line = owner._findLineById(OPEX_TROUBLE.tickets[v]);
    local eta = OpexTroubleEta(line, v);
    local value = AIVehicle.GetCurrentValue(v);
    if (OpexTroubleBefore(eta, toCheck)) {
      out.inTime += value;
      continue;
    }
    out.late += value;
    out.lateList.append(v);
    local months = OpexTroubleMonthsTo(eta);
    if (months == null) continue;
    if (out.first == null || months < out.first) out.first = months;
    if (months > out.last) out.last = months;
  }
  return out;
}

/* Alert month: empty aircraft in time first, then the late ones, then the
 * loaded ones in time; the order of OpexTroubleOrder inside each group. */
function OpexTroubleAlertOrder(cands)
{
  local out = [];
  foreach (p in cands) {
    if (p.inTime && p.load == 0) out.append(p);
  }
  foreach (p in cands) {
    if (!p.inTime) out.append(p);
  }
  foreach (p in cands) {
    if (p.inTime && p.load != 0) out.append(p);
  }
  return out;
}

/* Stopped in a depot, or going to stop there. */
function OpexTroubleParked(v)
{
  if (AIVehicle.IsStoppedInDepot(v)) return true;
  return AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
      && (AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT) & AIOrder.OF_STOP_IN_DEPOT) != 0;
}

/* Sent to a hangar to stop there, unless already stopped or going to stop. */
function OpexTroubleSendHeld(v)
{
  if (!OpexTroubleParked(v)) AIVehicle.SendVehicleToDepot(v);
}

/* The identity check of the queue (vehicle_identity.nut, always loaded), which
 * a held ticket escapes while hidden: another type, or another route of ours.
 * Without the line, the type only. */
function OpexTroubleForeign(owner, line, v)
{
  if (line == null || !("_identityForeign" in owner)) return AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR;
  local foreign = owner._identityForeign(line, v);
  return foreign;
}

/* Both registers and the queue let the ticket go, as the queue does for a
 * vehicle gone or foreign; action: gone or released. */
function OpexTroubleDrop(owner, v, action)
{
  local st = OPEX_TROUBLE;
  local lineId = st.tickets[v];
  delete st.tickets[v];
  if (v in st.units) delete st.units[v];
  if (v in st.held) delete st.held[v];
  local retire = owner._vehiclesToRetire;
  if (retire != null && (v in retire)) delete retire[v];
  if (DECISION_LOG) OpexDecide("TROUBLE", "action=" + action + " vehicle=" + v + " line=" + lineId);
}

/* need: the deficit. Covered: the deficit plus one month of outgoings for the
 * next check and for each check crossed before the last counted late arrival.
 * A candidate goes beside late tickets only if it is in time or reaches a
 * hangar a month earlier than the first of them: a day earlier in the same
 * month does not prevent any checks. The
 * price, measured in the VM: 5 companies more put up for sale out of 9 528
 * draws, all with slow aircraft and breakdowns, where the sale comes after
 * the deadline. When the tickets in time cover, the late ones are cancelled.
 * alert: the step of the alert month, whose commits are held. */
function OpexTroubleCommit(owner, need, alert)
{
  local toCheck = OpexTroubleDaysToCheck();
  local out = OpexOperatingMonthOutgoings();
  local pending = OpexTroubleCovered(owner, toCheck);
  local coveredIn = pending.inTime;
  local covered = coveredIn;
  local late = pending.lateList.len() > 0;
  local horizon = 0;
  if (covered >= need + out) {
    foreach (v in pending.lateList) OpexTroubleCancel(owner, v);
    return;
  }
  local cands = OpexTroubleCandidates(owner, toCheck);
  if (alert) cands = OpexTroubleAlertOrder(cands);
  local sent = false;
  foreach (plane in cands) {
    local months = plane.inTime ? 0 : OpexTroubleMonthsTo(plane.eta);
    if (late && !plane.inTime && (months == null || (pending.first != null && months >= pending.first))) {
      covered += pending.late;
      late = false;
      if (pending.last > horizon) horizon = pending.last;
    }
    if (covered >= need + out * (1 + horizon)) break;
    local line = plane.line;
    // Earlier commits of this pass may have left this line one aircraft.
    if (OpexTroubleKept(owner, line) < 2) continue;
    local v = plane.v;
    /* After a send (it suspended the script), the number may be gone or
     * another vehicle's: checked as the queue checks it, before the command. */
    if (sent && (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
        || OpexTroubleForeign(owner, line, v))) continue;
    if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
    /* Every register before the send: a command that succeeds suspends the
     * script, and the game may save then (script_instance.cpp). A ticket
     * first: a held mark without it is dropped at loading. The held mark
     * before the queue: saved between them, a held ticket missing from the
     * queue is put back in it at loading, held; a queue ticket saved without
     * its held mark would be sold as soon as it lands. */
    OPEX_TROUBLE.units.rawset(v, AIVehicle.GetUnitNumber(v));
    OPEX_TROUBLE.tickets.rawset(v, line.lineId);
    if (alert) OPEX_TROUBLE.held.rawset(v, true);
    owner._vehiclesToRetire.rawset(v, { lineId = line.lineId, mandatory = true });
    OpexAirFinishLoss(owner, line, v);
    if (alert) {
      OpexTroubleSendHeld(v);
      sent = true;
    }
    covered += plane.value;
    if (plane.inTime) coveredIn += plane.value;
    else {
      // Alert order can still reach loaded aircraft in time after this one.
      pending.lateList.append(v);
      if (months != null && months > horizon) horizon = months;
    }
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=commit vehicle=" + v + " line=" + line.lineId
        + " value=" + plane.value + " need=" + need + " load=" + plane.load
        + " eta=" + (plane.eta == null ? "unknown" : plane.eta.tointeger()) + " to_check=" + toCheck
        + " hold=" + (alert ? 1 : 0));
    if (coveredIn >= need + out) break;
  }
  if (coveredIn >= need + out) {
    foreach (v in pending.lateList) {
      if (v in OPEX_TROUBLE.tickets) OpexTroubleCancel(owner, v);
    }
    return;
  }
  if (late) {
    covered += pending.late;
    if (pending.last > horizon) horizon = pending.last;
  }
  if (covered < need + out * (1 + horizon) && DECISION_LOG)
    OpexDecide("TROUBLE", "action=none reason=no_candidate need=" + need + " covered=" + covered);
}

/* A foreign vehicle loses the ticket. An aircraft that the hold stopped, whose
 * route is now another line's (vehicle_identity.nut, at loading), is started
 * again first; a refused start keeps the ticket, held, for the next pass, as a
 * refused cancellation does. */
function OpexTroubleDropForeign(owner, v)
{
  if (AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR && !OpexTroubleRestart(v)) {
    OPEX_TROUBLE.held.rawset(v, true);
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=released vehicle=" + v + " back=0 retry=1");
    return;
  }
  OpexTroubleDrop(owner, v, "released");
}

/* Undo the depot stop: false when the game refuses the command. */
function OpexTroubleRestart(v)
{
  if (AIVehicle.IsStoppedInDepot(v)) {
    local started = AIVehicle.StartStopVehicle(v);
    return started;
  }
  if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
      && (AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT) & AIOrder.OF_STOP_IN_DEPOT) != 0) {
    // Sent here or by _scrapRetiredVehicles: a second call cancels it. A service visit stays one.
    local undone = AIVehicle.SendVehicleToDepot(v);
    return undone;
  }
  return true;
}

/* The aircraft goes back to its orders and to its line. A plane whose line is
 * gone or being scrapped, or a wreck, keeps its retirement ticket; a foreign
 * vehicle loses it. A refused command keeps the ticket, held, for the next
 * pass. */
function OpexTroubleCancel(owner, v)
{
  local st = OPEX_TROUBLE;
  local lineId = st.tickets[v];
  local valid = AIVehicle.IsValidVehicle(v);
  // Autoreplace queues the event before freeing the number. Once drained,
  // an invalid number without a successor can be forgotten immediately.
  if (!valid && AIEventController.IsEventWaiting()) return;
  local line = valid ? owner._findLineById(lineId) : null;
  // A number another vehicle of ours took is neither restarted nor put in the line.
  if (valid && OpexTroubleForeign(owner, line, v)) {
    OpexTroubleDropForeign(owner, v);
    return;
  }
  local back = line != null && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED
      && !(("scrapping" in line) && line.scrapping) && ("vehicles" in line) && line.vehicles != null;
  if (back && !OpexTroubleRestart(v)) {
    st.held.rawset(v, true);
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=cancel vehicle=" + v + " line=" + lineId + " back=0 retry=1");
    return;
  }
  /* The queue first, the line next, the registers last: a save between two instructions
   * never leaves the aircraft to the queue alone (it would be sold); out of its line, it
   * keeps the ticket of the net (held again after loading, or released and taken back in
   * its line by the identity repair at loading, vehicle_identity.nut). */
  if (!AIVehicle.IsValidVehicle(v) && AIEventController.IsEventWaiting()) return;
  if (back) {
    local retire = owner._vehiclesToRetire;
    if (retire != null && (v in retire)) delete retire[v];
    local known = false;
    foreach (id in line.vehicles) {
      if (id == v) {
        known = true;
        break;
      }
    }
    if (!known) line.vehicles.append(v);
    local live = OpexAirMailLivePax(line);
    line.vehCount <- live.len();
    line.trains <- live.len();
    if (("vehicle" in line) && !AIVehicle.IsValidVehicle(line.vehicle)) line.vehicle = v;
    OpexDropFleetProjection(owner, line);
  }
  delete st.tickets[v];
  if (v in st.units) delete st.units[v];
  if (v in st.held) delete st.held[v];
  if (DECISION_LOG) OpexDecide("TROUBLE", "action=cancel vehicle=" + v + " line=" + lineId
      + " back=" + (back ? 1 : 0));
}

/* The check that followed the alert is behind: the held aircraft may be sold,
 * unless the number is now another vehicle's, or the other aircraft of its
 * line went during the hold: the last one goes back. */
function OpexTroubleSellable(owner)
{
  local st = OPEX_TROUBLE;
  foreach (v in OpexTroubleHeldList()) {
    local line = owner._findLineById(st.tickets[v]);
    if (AIVehicle.IsValidVehicle(v) && OpexTroubleForeign(owner, line, v)) {
      OpexTroubleDropForeign(owner, v);
      continue;
    }
    if (line != null && ("vehicles" in line) && line.vehicles != null && OpexTroubleKept(owner, line) == 0) {
      OpexTroubleCancel(owner, v);
      continue;
    }
    if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
    if (!(v in owner._vehiclesToRetire)) owner._vehiclesToRetire.rawset(v, { lineId = st.tickets[v], mandatory = true });
    delete st.held[v];
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=sellable vehicle=" + v);
  }
}

/* The decision on a held aircraft is due at the slot after its commit,
 * whatever the margin: between zero and one month of outgoings it goes back. */
function OpexTroubleHeldDue(owner)
{
  foreach (v in OpexTroubleHeldList()) OpexTroubleCancel(owner, v);
}

/* alert: the step of the alert month (held commits, no decision on held ones). */
function OpexTroubleStep(owner, alert)
{
  local st = OPEX_TROUBLE;
  local retire = owner._vehiclesToRetire;
  foreach (v in OpexTroublePending()) {
    local valid = AIVehicle.IsValidVehicle(v);
    if (!valid) {
      if (!AIEventController.IsEventWaiting()) OpexTroubleDrop(owner, v, "gone");
      continue;
    }
    if (AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) {
      // A wreck is neither sold nor sent: both registers let it go.
      OpexTroubleDrop(owner, v, "crashed");
      continue;
    }
    if ((v in st.held) || (retire != null && (v in retire))) continue;
    // A sale is logged by the pass that made it; anything else (identity, timeout) is a release.
    OpexTroubleDrop(owner, v, "released");
  }
  local margin = OpexTroubleMargin();
  if (margin < 0) {
    st.safe = null;
    if (!alert) OpexTroubleSellable(owner);
    OpexTroubleCommit(owner, -margin, alert);
    return;
  }
  if (margin < OpexOperatingMonthOutgoings()) {
    // Two solvent slots in a row are needed to disarm.
    st.safe = null;
    if (!alert) OpexTroubleHeldDue(owner);
    return;
  }
  foreach (v in OpexTroublePending()) OpexTroubleCancel(owner, v);
  local month = OpexTroubleMonth(AIDate.GetCurrentDate());
  if (st.safe == null) {
    st.safe = month;
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=safe margin=" + margin + " month=" + month);
    return;
  }
  if (st.safe >= month || st.tickets.len() != 0) return;
  st.armed = false;
  st.month = null;
  st.safe = null;
  st.stepMonth = null;
  OpexTroubleThaw();
  if (DECISION_LOG) OpexDecide("TROUBLE", "action=disarm margin=" + margin);
}

/* Before each pass and each sale: one month of outgoings cancels every
 * remaining ticket. Stop selling even if a restart has to be retried. */
function OpexTroublePass(owner)
{
  local st = OPEX_TROUBLE;
  local margin = OpexTroubleMargin();
  if (margin < 0 || margin < OpexOperatingMonthOutgoings()) return false;
  local retire = owner._vehiclesToRetire;
  foreach (v in OpexTroublePending()) {
    // A ticket that left the queue (sold, released) is left to the monthly bookkeeping.
    if (!(v in st.held) && (retire == null || !(v in retire))) continue;
    OpexTroubleCancel(owner, v);
  }
  return true;
}

/* Arm and freeze; the step of the alert month is due. A second event while
 * armed drops a 'safe' state and makes a step due again. */
function OpexTroubleEvent(owner, event)
{
  local e = AIEventCompanyInTrouble.Convert(event);
  if (e == null || !AICompany.IsMine(e.GetCompanyID())) return;
  local st = OPEX_TROUBLE;
  local again = st.armed;
  st.armed = true;
  st.month = OpexTroubleMonth(AIDate.GetCurrentDate());
  st.safe = null;
  st.due = true;
  OpexTroubleFreeze();
  if (!DECISION_LOG) return;
  local planes = 0;
  if (owner._lines != null) {
    foreach (line in owner._lines) {
      if (line != null && ("mode" in line) && line.mode == "air" && ("vehicles" in line) && line.vehicles != null)
        planes += OpexTroubleKept(owner, line);
    }
  }
  OpexDecide("TROUBLE", "action=arm margin=" + OpexTroubleMargin() + " planes=" + planes
      + " again=" + (again ? 1 : 0));
}

/* Order of a step: the due step of the alert month, by the first of the slot
 * and the pass; the slot of that month and of the event month is skipped. */
function OpexTroubleDueStep(owner)
{
  local st = OPEX_TROUBLE;
  st.due = false;
  st.stepMonth = OpexTroubleMonth(AIDate.GetCurrentDate());
  OpexTroubleStep(owner, true);
}

function OpexTroubleArmedMonth(owner)
{
  local st = OPEX_TROUBLE;
  if (st.due) {
    OpexTroubleDueStep(owner);
    return;
  }
  local month = OpexTroubleMonth(AIDate.GetCurrentDate());
  if (month != st.month && month != st.stepMonth) OpexTroubleStep(owner, false);
}

/* Monthly slot, after the loan task. Nothing is read while the net is at rest. */
function OpexTryBuildCompanyHqTrouble(year)
{
  if (OPEX_TROUBLE.armed) OpexTroubleArmedMonth(this);
  this._tryBuildCompanyHqBeforeTrouble(year);
}

/* Reduced trace C, under DECISION_LOG: one line per ticket and per pass. */
function OpexTroubleTrace(owner, v)
{
  local retire = owner._vehiclesToRetire;
  local ticket = retire != null && (v in retire) ? retire[v] : null;
  local sent = typeof ticket == "table" && ("lastSendDate" in ticket) ? ticket.lastSendDate : -1;
  OpexDecide("HANGAR", "vehicle=" + v + " hold=" + ((v in OPEX_TROUBLE.held) ? 1 : 0) + " last_send=" + sent
      + " state=" + AIVehicle.GetState(v) + " speed=" + AIVehicle.GetCurrentSpeed(v)
      + " tile=" + AIVehicle.GetLocation(v) + " dest=" + AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT)
      + " depot=" + (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT) ? 1 : 0)
      + " stopped=" + (AIVehicle.IsStoppedInDepot(v) ? 1 : 0));
}

/* Armed pass: due step, cancellation, then the base pass with the held tickets
 * hidden (sent again to a hangar if the order was lost) and the other tickets
 * of the net set aside, then checked one by one. A flying ticket is also
 * kept out of the ordinary sale path: a command
 * of the base pass suspends the script, and it may land meanwhile. */
function OpexTroubleArmedScrap(owner, year)
{
  local st = OPEX_TROUBLE;
  if (st.due) OpexTroubleDueStep(owner);
  if (st.tickets.len() == 0) {
    owner._scrapRetiredVehiclesBeforeTrouble(year);
    return;
  }
  OpexTroublePass(owner);
  local retire = owner._vehiclesToRetire;
  local hidden = [];
  local sales = [];
  local live = [];
  foreach (v in OpexTroublePending()) {
    if (!AIVehicle.IsValidVehicle(v)) {
      // Keep the original queue object out of the base purge until dispatch.
      if (AIEventController.IsEventWaiting()) {
        if (retire != null && (v in retire)) hidden.append(v);
      } else OpexTroubleDrop(owner, v, "gone");
      continue;
    }
    live.append(v);
    if (DECISION_LOG) OpexTroubleTrace(owner, v);
    if (!(v in st.held)) {
      // Stopped, or landing during a command of the base pass: passed alone, after it.
      if (retire != null && (v in retire)) sales.append(v);
      continue;
    }
    if (!OpexTroubleParked(v)) {
      // Order lost, or the number taken by another vehicle of ours.
      if (OpexTroubleForeign(owner, owner._findLineById(st.tickets[v]), v)) {
        OpexTroubleDrop(owner, v, "released");
        continue;
      }
      OpexTroubleSendHeld(v);
    }
    if (retire != null && (v in retire)) hidden.append(v);
  }
  // Hidden after the sends: a save during them sees the whole queue.
  foreach (v in hidden) {
    st.aside.rawset(v, retire[v]);
    delete retire[v];
  }
  foreach (v in sales) {
    st.aside.rawset(v, retire[v]);
    delete retire[v];
  }
  owner._scrapRetiredVehiclesBeforeTrouble(year);
  /* A ticket goes back to the queue before it leaves aside: the script may be suspended
   * between two instructions and saved there; Save skips a ticket already in the queue. */
  foreach (v in hidden) {
    local ticket = st.aside[v];
    owner._vehiclesToRetire.rawset(v, ticket);
    delete st.aside[v];
  }
  // Restore every ticket before any sale, so another retirement cannot count as a peer.
  foreach (v in sales) {
    retire.rawset(v, st.aside[v]);
    delete st.aside[v];
  }
  foreach (v in sales) {
    // The base queue or a previous sale may have covered the deficit.
    if (OpexTroublePass(owner)) break;
    OpexTroubleSell(owner, v);
  }
  foreach (v in live) {
    if (AIVehicle.IsValidVehicle(v) || !(v in st.tickets)) continue;
    if (!AIEventController.IsEventWaiting()) OpexTroubleDrop(owner, v, "gone");
  }
}

/* Mandatory tickets never expire. Use the retry constant registered by the
 * compiler in task_report.nut. A plane landing during this path must wait
 * for a guarded sale, never fall through to the ordinary queue's sale. */
function OpexTroubleRetry(v, ticket)
{
  local now = AIDate.GetCurrentDate();
  if (("lastSendDate" in ticket) && ticket.lastSendDate >= 0 && now - ticket.lastSendDate < RETIRE_RETRY_DAYS) return;
  if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) {
    local flags = AIOrder.GetOrderFlags(v, AIOrder.ORDER_CURRENT);
    if (flags == AIOrder.OF_INVALID || (flags & AIOrder.OF_STOP_IN_DEPOT) != 0) return;
  }
  if (!AIVehicle.IsStoppedInDepot(v) && AIVehicle.SendVehicleToDepot(v)) {
    ticket.rawset("lastSendDate", now);
    ticket.rawset("attempts", ("attempts" in ticket) ? ticket.attempts + 1 : 1);
  }
}

/* Measure a longer, command-free path on this tick. After the last budget
 * read only the comparison, one native state read, two enum checks and the
 * native sale remain. No search, loop or command in that interval. */
function OpexTroubleSell(owner, v)
{
  local retire = owner._vehiclesToRetire;
  local lineId = OPEX_TROUBLE.tickets[v];
  local line = owner._findLineById(lineId);
  if (!AIVehicle.IsValidVehicle(v)) return;
  if (OpexTroubleForeign(owner, line, v)) {
    OpexTroubleDrop(owner, v, "released");
    return;
  }
  if (line != null && ("vehicles" in line) && line.vehicles != null) {
    foreach (peer in line.vehicles) {
      if (peer in retire) continue;
      local tick = AIController.GetTick();
      local before = AIController.GetOpsTillSuspend();
      if (!AIVehicle.IsValidVehicle(peer) || AIVehicle.GetState(peer) == AIVehicle.VS_CRASHED) continue;
      if (!AIVehicle.IsStoppedInDepot(v)) {
        OpexTroubleRetry(v, retire[v]);
        return;
      }
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) return;
      local cost = before - AIController.GetOpsTillSuspend();
      if (tick != AIController.GetTick() || cost <= 0 || AIController.GetOpsTillSuspend() <= cost) return;
      local state = AIVehicle.GetState(peer);
      if (state == AIVehicle.VS_INVALID || state == AIVehicle.VS_CRASHED) continue;
      if (AIVehicle.SellVehicle(v)) OpexTroubleSold(owner, v, lineId);
      return;
    }
    if (DECISION_LOG) OpexDecide("TROUBLE", "action=last vehicle=" + v + " line=" + lineId);
    OpexTroubleCancel(owner, v);
    return;
  }
  // The original line no longer exists: there is no inventory to restore.
  if (!AIVehicle.IsStoppedInDepot(v)) OpexTroubleRetry(v, retire[v]);
  else if (AIVehicle.SellVehicle(v)) OpexTroubleSold(owner, v, lineId);
}

function OpexTroubleSold(owner, v, lineId)
{
  if (owner._unprofitableStreaks != null && (v in owner._unprofitableStreaks)) delete owner._unprofitableStreaks[v];
  if (PROBE_UNPROFITABLE_LOG || DECISION_LOG) OpexDecide("UNPROFITABLE_RETIRE", "action=sell vehicle=" + v + " line=" + lineId);
  OpexTroubleDrop(owner, v, "sold");
}

/* Pass of the retirement queue. At rest: one test, then the base. */
function OpexScrapRetiredVehiclesTrouble(year)
{
  if (!OPEX_TROUBLE.armed) {
    this._scrapRetiredVehiclesBeforeTrouble(year);
    return;
  }
  OpexTroubleArmedScrap(this, year);
}

/* Nothing is written at rest: the save is that of the base chain. */
function OpexSaveTrouble()
{
  local data = this._saveBeforeTrouble();
  if (OPEX_TROUBLE.armed) OpexTroubleSaveArmed(data);
  return data;
}

/* A save made while the armed pass runs (each command suspends the script)
 * writes the tickets set aside back into the saved queue: a reader without
 * the module then finds every ticket, and the base queue sells it. */
function OpexTroubleSaveArmed(data)
{
  local st = OPEX_TROUBLE;
  data.trouble <- { armed = true, month = st.month, safe = st.safe, tickets = st.tickets, held = st.held, due = st.due,
      stepMonth = st.stepMonth, units = st.units };
  if (st.aside.len() == 0 || !("vehiclesToRetire" in data)) return;
  local base = data.vehiclesToRetire;
  local queue = base == null ? {} : clone base;
  foreach (v, ticket in st.aside) {
    if (!(v in queue)) queue.rawset(v, ticket);
  }
  data.vehiclesToRetire = queue;
}

function OpexLoadTrouble(version, data)
{
  this._loadBeforeTrouble(version, data);
  if (typeof data == "table" && ("trouble" in data)) OpexTroubleRestore(this, data.trouble);
}

/* A held ticket missing from the queue (saved while the pass hid it) is put
 * back in it. */
function OpexTroubleRestore(owner, saved)
{
  if (typeof saved != "table" || !("armed" in saved) || saved.armed != true) return;
  local st = OPEX_TROUBLE;
  st.armed = true;
  st.month = (("month" in saved) && typeof saved.month == "integer") ? saved.month : null;
  st.safe = (("safe" in saved) && typeof saved.safe == "integer") ? saved.safe : null;
  st.due = ("due" in saved) && saved.due == true;
  st.stepMonth = (("stepMonth" in saved) && typeof saved.stepMonth == "integer") ? saved.stepMonth : null;
  st.units = {};
  st.tickets = {};
  st.held = {};
  if (("tickets" in saved) && typeof saved.tickets == "table") {
    foreach (v, lineId in saved.tickets) {
      if (typeof v == "integer" && typeof lineId == "integer") st.tickets.rawset(v, lineId);
    }
  }
  if (("units" in saved) && typeof saved.units == "table") {
    foreach (v, unit in saved.units) {
      if ((v in st.tickets) && typeof unit == "integer" && unit > 0) st.units.rawset(v, unit);
    }
  }
  if (("held" in saved) && typeof saved.held == "table") {
    foreach (v, ignored in saved.held) {
      if (typeof v != "integer" || !(v in st.tickets)) continue;
      st.held.rawset(v, true);
      if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
      if (!(v in owner._vehiclesToRetire)) owner._vehiclesToRetire.rawset(v, { lineId = st.tickets[v], mandatory = true });
    }
  }
  OpexTroubleFreeze();
}

/* Load cannot query the world. Before identity repair claims unlisted planes,
 * recover the event missing from the save. Autoreplace transfers the unit
 * number (unique among our aircraft) without freeing it. Require a hangar
 * stop and both stations too: a unit may be recycled after a real sale.
 * Keep the old key until the new hold and queue entry are both published. */
function OpexReconcileAfterLoadTrouble()
{
  local st = OPEX_TROUBLE;
  if (st.units.len() != 0 && typeof this._pendingLines == "array") {
    local fleet = null;
    foreach (old in OpexTroublePending()) {
      if (!(old in st.units)) continue;
      local unit = st.units[old];
      if (AIVehicle.IsValidVehicle(old) && AIVehicle.GetVehicleType(old) == AIVehicle.VT_AIR
          && AIVehicle.GetUnitNumber(old) == unit) continue;
      local lineId = st.tickets[old];
      local line = null;
      foreach (item in this._pendingLines) {
        if (typeof item == "table" && ("lineId" in item) && item.lineId == lineId) {
          line = item;
          break;
        }
      }
      if (line == null) continue;
      if (fleet == null) fleet = AIVehicleList();
      foreach (v, ignored in fleet) {
        if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR || AIVehicle.GetUnitNumber(v) != unit
            || !AIVehicle.IsStoppedInDepot(v) || !OpexIdentityMatches(line, v)) continue;
        local retire = this._vehiclesToRetire;
        if (retire == null) {
          this._vehiclesToRetire = {};
          retire = this._vehiclesToRetire;
        }
        if ((v in retire) && !(v in st.tickets)) break;
        st.units.rawset(v, unit);
        st.tickets.rawset(v, lineId);
        if (old in st.held) st.held.rawset(v, true);
        if (!(v in retire)) {
          local ticket = null;
          if (old in retire) ticket = retire[old];
          else ticket = { lineId = lineId, mandatory = true };
          retire.rawset(v, ticket);
        }
        OpexTroubleDrop(this, old, "replaced");
        break;
      }
    }
  }
  this._reconcileAfterLoadBeforeTrouble();
}

/* Autoreplace: a ticket moved by the identity handler, and only then, follows
 * the same retirement ticket to the new vehicle, held or not. The new number
 * enters the registers of the net before the handler moves the queue ticket:
 * saved in between, it would come back with a queue ticket alone, and a held
 * aircraft would be sold before its decision. Undone when the queue does not
 * follow; the old number leaves the registers last. */
function OpexOnVehicleAutoreplacedTrouble(event)
{
  local tickets = OPEX_TROUBLE.tickets;
  if (tickets.len() == 0) {
    this._onVehicleAutoreplacedBeforeTrouble(event);
    return;
  }
  local e = AIEventVehicleAutoReplaced.Convert(event);
  local old = e != null ? e.GetOldVehicleID() : -1;
  local retire = this._vehiclesToRetire;
  // A base pass interrupted in flight may already have purged the invalid ID.
  if ((old in tickets) && !AIVehicle.IsValidVehicle(old)) {
    if (retire == null) {
      this._vehiclesToRetire = {};
      retire = this._vehiclesToRetire;
    }
    if (!(old in retire)) retire.rawset(old, { lineId = tickets[old], mandatory = true });
  }
  local ticket = ((old in tickets) && retire != null && (old in retire)) ? retire[old] : null;
  if (ticket == null) {
    // A replacement may reuse a lost aircraft's ID even on the same route.
    // A ticket already issued to the new unit while the event waited is its own.
    if (e != null && !(old in tickets)) {
      local nextId = e.GetNewVehicleID();
      local units = OPEX_TROUBLE.units;
      if ((nextId in tickets) && AIVehicle.IsValidVehicle(nextId)
          && (!(nextId in units) || units[nextId] != AIVehicle.GetUnitNumber(nextId)))
        OpexTroubleDrop(this, nextId, "gone");
    }
    this._onVehicleAutoreplacedBeforeTrouble(event);
    return;
  }
  local fresh = e.GetNewVehicleID();
  local lineId = tickets[old];
  local held = old in OPEX_TROUBLE.held;
  local before = (fresh in tickets) ? tickets[fresh] : null;
  local wasHeld = fresh in OPEX_TROUBLE.held;
  tickets.rawset(fresh, lineId);
  if (held) OPEX_TROUBLE.held.rawset(fresh, true);
  this._onVehicleAutoreplacedBeforeTrouble(event);
  if ((old in retire) || !(fresh in retire) || retire[fresh] != ticket) {
    if (held && !wasHeld) delete OPEX_TROUBLE.held[fresh];
    if (before == null) delete tickets[fresh];
    else tickets.rawset(fresh, before);
    if (old in retire) return;
  }
  if (old in OPEX_TROUBLE.units) {
    if (fresh in tickets) OPEX_TROUBLE.units.rawset(fresh, OPEX_TROUBLE.units[old]);
    delete OPEX_TROUBLE.units[old];
  }
  delete tickets[old];
  if (held) delete OPEX_TROUBLE.held[old];
}

OpexAI._tryBuildCompanyHqBeforeTrouble <- OpexAI._tryBuildCompanyHq;
OpexAI._tryBuildCompanyHq <- OpexTryBuildCompanyHqTrouble;
OpexAI._scrapRetiredVehiclesBeforeTrouble <- OpexAI._scrapRetiredVehicles;
OpexAI._scrapRetiredVehicles <- OpexScrapRetiredVehiclesTrouble;
if ("_onVehicleAutoreplaced" in OpexAI) {
  OpexAI._onVehicleAutoreplacedBeforeTrouble <- OpexAI._onVehicleAutoreplaced;
  OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedTrouble;
}
if ("_reconcileAfterLoad" in OpexAI) {
  OpexAI._reconcileAfterLoadBeforeTrouble <- OpexAI._reconcileAfterLoad;
  OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadTrouble;
}
if ("Save" in OpexAI) {
  OpexAI._saveBeforeTrouble <- OpexAI.Save;
  OpexAI.Save <- OpexSaveTrouble;
  OpexAI._loadBeforeTrouble <- OpexAI.Load;
  OpexAI.Load <- OpexLoadTrouble;
}

// Preserve the retirement queue while the company recovers from financial trouble.
function OpexTroubleEvents()
{
  if (AIR_PICKUP_RELEASE.len() > 0) {
    for (local i = AIR_PICKUP_RELEASE.len() - 1; i >= 0; i--) {
      local line = AIR_PICKUP_RELEASE[i];
      if (!("airPickup" in line) || OpexAirPickupClear(line)) AIR_PICKUP_RELEASE.remove(i);
    }
  }
  local backlog = PROBE_EVENT_BACKLOG;
  local eventCount = 0;
  local mark = null;
  if (backlog) {
    local curDate = AIDate.GetCurrentDate();
    local ym = AIDate.GetYear(curDate) * 12 + AIDate.GetMonth(curDate);
    if (EVENT_BACKLOG_MONTH >= 0 && ym != EVENT_BACKLOG_MONTH) {
      OpexEventBacklogFlush(curDate);
    }
    if (EVENT_BACKLOG_MONTH < 0) {
      EVENT_BACKLOG_MONTH = ym;
    }
    mark = OpexOpsMeasureBegin();
  }
  while (AIEventController.IsEventWaiting()) {
    local event = AIEventController.GetNextEvent();
    if (event == null) continue;
    if (backlog) eventCount++;
    local eventType = event.GetEventType();
    if (PROBE_EVENT_EXPOSURE) OpexObserveEventExposure(event, eventType);
    if (PROBE_POOL_INVALIDATION) OpexLayerRegenObserveEvent(eventType);

    local spEv = PROBE_SPAN_TRACE ? OpexSpanBegin(OpexSpanEventKind(eventType)) : null;
    if (eventType == AIEvent.ET_VEHICLE_CRASHED) {
      this._onVehicleCrashed(event);
    } else if (eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT) {
    } else if (eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) {
      this._onVehicleAutoreplaced(event);
    } else if (eventType == AIEvent.ET_VEHICLE_UNPROFITABLE) {
      this._onVehicleUnprofitable(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_CLOSE) {
      this._onIndustryClose(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER) {
      this._onSubsidyOffer(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED) {
      this._onSubsidyOfferExpired(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_AWARDED) {
      this._onSubsidyAwarded(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_EXPIRED) {
      this._onSubsidyExpired(event);
    } else if (eventType == AIEvent.ET_VEHICLE_LOST) {
      this._onVehicleLost(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_OPEN) {
      this._onIndustryOpen(event);
    } else if (eventType == AIEvent.ET_TOWN_FOUNDED) {
      this._onTownFounded(event);
    } else if (eventType == AIEvent.ET_ENGINE_AVAILABLE) {
      this._onEngineAvailable(event);
    } else if (eventType == AIEvent.ET_ENGINE_PREVIEW) {
      if (MODE_AIR) {
        local previewEvt = AIEventEnginePreview.Convert(event);
        if (previewEvt != null && previewEvt.GetVehicleType() == AIVehicle.VT_AIR) {
          if (previewEvt.AcceptPreview()) {
            this._recomputeEpochBounds = true;
            if (this._catalog != null) OpexRefreshEpochBounds(this._catalog);
            this._markDirty("engine_available", ["air"], ["air"], true, true, "engine", -1,
                            "air", true);
          }
        }
      }
      /* Le prochain refresh compare les listes de moteurs par type d'aeroport. */
    } else if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) {
      this._onStationFirstVehicle(event);
    } else if (eventType == AIEvent.ET_COMPANY_IN_TROUBLE) {
      OpexTroubleEvent(this, event);
    }
    if (spEv != null) OpexSpanEnd(spEv);
  }
  if (backlog) {
    local ops = OpexOpsMeasureEnd(mark);
    if (ops < 0) ops = 0;
    EVENT_BACKLOG_CALLS++;
    EVENT_BACKLOG_EVENTS += eventCount;
    if (eventCount > EVENT_BACKLOG_MAX_BURST) EVENT_BACKLOG_MAX_BURST = eventCount;
    EVENT_BACKLOG_OPS_TOTAL += ops;
    if (ops > EVENT_BACKLOG_OPS_MAX) EVENT_BACKLOG_OPS_MAX = ops;
  }
  // Depot arrival can precede autoreplacement. Read the updated fleet
  // after draining both events, including on the first pass after Load.
  if (OPEX_ROAD_SALES.len() > 0) OpexFinishRoadSales(this);
}

function OpexTroubleEventsLogged()
{
  if (AIR_PICKUP_RELEASE.len() > 0) {
    for (local i = AIR_PICKUP_RELEASE.len() - 1; i >= 0; i--) {
      local line = AIR_PICKUP_RELEASE[i];
      if (!("airPickup" in line) || OpexAirPickupClear(line)) AIR_PICKUP_RELEASE.remove(i);
    }
  }
  local backlog = PROBE_EVENT_BACKLOG;
  local eventCount = 0;
  local mark = null;
  if (backlog) {
    local curDate = AIDate.GetCurrentDate();
    local ym = AIDate.GetYear(curDate) * 12 + AIDate.GetMonth(curDate);
    if (EVENT_BACKLOG_MONTH >= 0 && ym != EVENT_BACKLOG_MONTH) {
      OpexEventBacklogFlush(curDate);
    }
    if (EVENT_BACKLOG_MONTH < 0) {
      EVENT_BACKLOG_MONTH = ym;
    }
    mark = OpexOpsMeasureBegin();
  }
  while (AIEventController.IsEventWaiting()) {
    local event = AIEventController.GetNextEvent();
    if (event == null) continue;
    if (backlog) eventCount++;
    local eventType = event.GetEventType();
    if (PROBE_EVENT_EXPOSURE) OpexObserveEventExposure(event, eventType);
    if (PROBE_POOL_INVALIDATION) OpexLayerRegenObserveEvent(eventType);

    local spEv = PROBE_SPAN_TRACE ? OpexSpanBegin(OpexSpanEventKind(eventType)) : null;
    if (eventType == AIEvent.ET_VEHICLE_CRASHED) {
      this._onVehicleCrashed(event);
    } else if (eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT) {
    } else if (eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) {
      this._onVehicleAutoreplaced(event);
    } else if (eventType == AIEvent.ET_VEHICLE_UNPROFITABLE) {
      this._onVehicleUnprofitable(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_CLOSE) {
      this._onIndustryClose(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER) {
      this._onSubsidyOffer(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED) {
      this._onSubsidyOfferExpired(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_AWARDED) {
      this._onSubsidyAwarded(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_EXPIRED) {
      this._onSubsidyExpired(event);
    } else if (eventType == AIEvent.ET_VEHICLE_LOST) {
      this._onVehicleLost(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_OPEN) {
      this._onIndustryOpen(event);
    } else if (eventType == AIEvent.ET_TOWN_FOUNDED) {
      this._onTownFounded(event);
    } else if (eventType == AIEvent.ET_ENGINE_AVAILABLE) {
      OpexAirIntroLogPublic(this, event);
      this._onEngineAvailable(event);
    } else if (eventType == AIEvent.ET_ENGINE_PREVIEW) {
      local offer = OpexAirIntroLogOffer(event);
      if (MODE_AIR) {
        local previewEvt = AIEventEnginePreview.Convert(event);
        if (previewEvt != null && previewEvt.GetVehicleType() == AIVehicle.VT_AIR) {
          if (previewEvt.AcceptPreview()) {
            if (offer != null) offer.taken = true;
            this._recomputeEpochBounds = true;
            if (this._catalog != null) OpexRefreshEpochBounds(this._catalog);
            this._markDirty("engine_available", ["air"], ["air"], true, true, "engine", -1,
                            "air", true);
          }
        }
      }
      /* Le prochain refresh compare les listes de moteurs par type d'aeroport. */
      if (offer != null) OpexAirIntroLogResolve(offer);
    } else if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) {
      this._onStationFirstVehicle(event);
    } else if (eventType == AIEvent.ET_COMPANY_IN_TROUBLE) {
      OpexTroubleEvent(this, event);
    }
    if (spEv != null) OpexSpanEnd(spEv);
  }
  if (backlog) {
    local ops = OpexOpsMeasureEnd(mark);
    if (ops < 0) ops = 0;
    EVENT_BACKLOG_CALLS++;
    EVENT_BACKLOG_EVENTS += eventCount;
    if (eventCount > EVENT_BACKLOG_MAX_BURST) EVENT_BACKLOG_MAX_BURST = eventCount;
    EVENT_BACKLOG_OPS_TOTAL += ops;
    if (ops > EVENT_BACKLOG_OPS_MAX) EVENT_BACKLOG_OPS_MAX = ops;
  }
  // Depot arrival can precede autoreplacement. Read the updated fleet
  // after draining both events, including on the first pass after Load.
  if (OPEX_ROAD_SALES.len() > 0) OpexFinishRoadSales(this);
}

OpexAI._processEvents <- (("OpexProcessEventsAirIntro" in this) && OpexAI._processEvents == OpexProcessEventsAirIntro) ? OpexTroubleEventsLogged : OpexTroubleEvents;
