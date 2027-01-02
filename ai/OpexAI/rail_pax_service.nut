// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
require("rail_pax_works.nut");
require("rail_pax_trains.nut");
require("rail_pax_control.nut");

// Save only intent and physical identities. In particular no reference to a
// live line, the observation book, the portfolio or a borrowed growth slot.
PAX_SERVICE <- { fix = false, jobs = [], lines = {}, tiles = {}, next = 0, committed = 0,
  control = {}, blocked = {}, cursor = 0, since = -1, passes = 0,
  urgent = 0, readNext = false, links = "OpexPaxLinkActive" in this };

// The ordered array is authoritative. Both lookup tables and the sum of
// outstanding quotes are rebuilt from it, including after a suspended call.
function OpexPaxServiceIndex(s, j, add)
{
  if (add) s.lines.rawset(j.lineId, j);
  else delete s.lines[j.lineId];
  if (j.plan == null) return;
  foreach (tile, unused in j.plan.tiles) {
    if (add) s.tiles.rawset(tile, j);
    else if (tile in s.tiles && s.tiles[tile] == j) delete s.tiles[tile];
  }
}

// Site checks protect new rail. Also protect the existing main line and
// the switches of a reused plan before publishing any reservation.
function OpexPaxServiceFree(s, plan)
{
  foreach (tile, unused in plan.tiles) if (tile in s.tiles) return false;
  return true;
}

function OpexPaxServiceSave()
{
  local data = this._beforeServiceSave();
  local s = PAX_SERVICE;
  data.paxService <- { jobs = s.jobs, next = s.next, cursor = s.cursor, control = s.control,
    blocked = s.blocked, since = s.since, passes = s.passes };
  return data;
}

function OpexPaxServiceLoad(version, data)
{
  this._beforeServiceLoad(version, data);
  if (data == null || !("paxService" in data)) return;
  local s = PAX_SERVICE;
  local saved = data.paxService;
  s.jobs = ("jobs" in saved) ? saved.jobs : (saved.job == null ? [] : [saved.job]);
  s.next = ("next" in saved) ? saved.next : 0;
  s.cursor = ("cursor" in saved) ? saved.cursor : 0;
  s.lines = {};
  s.tiles = {};
  s.committed = 0;
  s.urgent = 0;
  s.readNext = false;
  for (local i = 0; i < s.jobs.len(); i++) {
    local j = s.jobs[i];
    OpexPaxServiceIndex(s, j, true);
    s.committed += j.quote;
    if (j.held || j.phase == "stop") s.urgent++;
  }
  s.control = saved.control;
  s.blocked = saved.blocked;
  if ("since" in saved && "passes" in saved) {
    s.since = saved.since;
    s.passes = saved.passes;
  }
}

function OpexPaxServiceLog(j, action, result, index = -1)
{
  if (!DECISION_LOG || FAIR_PLAY_COURTESY) return;
  local v = j.vehicle;
  local valid = AIVehicle.IsValidVehicle(v);
  local cells = "";
  if (action == "plan") {
    foreach (op in j.plan.ops) cells += (cells == "" ? "" : ",") + (("cur" in op) ? op.cur : op.tile);
  }
  if (index >= 0) {
    local op = j.plan.ops[index];
    cells = ("cur" in op) ? op.prev + "," + op.cur + "," + op.next : op.tile + "," + op.front;
  }
  OpexPaxServeLog("action=" + action + " tick=" + AIController.GetTick() + " line=" + j.lineId
    + " phase=" + j.phase + " result=" + result + " reason=" + (("reason" in j) ? j.reason : "-") + " index=" + index + " cells=" + cells
    + " vehicle=" + v + " state=" + (valid ? AIVehicle.GetState(v) : -1)
    + " tile=" + (valid ? AIVehicle.GetLocation(v) : -1));
}

function OpexPaxServiceLock(j, line)
{
  j.until = AIDate.GetCurrentDate() + j.cycle;
  if (line != null) line.rawset("railDensifyLockUntil", j.until);
}

function OpexPaxServiceClose(owner, line, j, result)
{
  // A card can be refreshed during removal. Discard it at the very end.
  if (("reason" in j) && j.reason == "rotation" && PAX_SERVICE.fix
      && (result == "removed" || result == "isolated_residue"))
    OpexPaxServiceReject(j.lineId);
  if (line != null) {
    if (("railDensifyLockUntil" in line) && line.railDensifyLockUntil == j.until && result != "done")
      delete line.railDensifyLockUntil;
    OpexSaveProjectionDrop(owner, line);
  }
  OpexPaxServiceLog(j, "close", result);
  local s = PAX_SERVICE;
  s.jobs.remove(s.next);
  OpexPaxServiceIndex(s, j, false);
}

function OpexPaxServiceBuying(j)
{
  return j.intent == "buy" || j.intent == "start" || j.intent == "sell"
    || j.intent == "adopt" || j.intent == "done";
}

// On reload, identity repair can find the clone before the suspended
// CloneVehicle call returns an ID. Only the service can release it at B.
function OpexIdentityTrainPax(owner, old, v, line = null)
{
  local s = PAX_SERVICE;
  if (s.jobs.len() && AIVehicle.IsPrimaryVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_RAIL
      && AIVehicle.IsStoppedInDepot(v)) {
    local l = line != null ? line : OpexFindPersistedLineForVeh(owner._lines, v);
    if (l != null && ("lineId" in l) && l.lineId in s.lines) {
      local j = s.lines[l.lineId];
      if (OpexPaxServiceBuying(j) && v != j.vehicle && AIVehicle.GetLocation(v) == j.buyDepot) {
        if (j.cloneId == v) return;
        if (j.intent == "buy" && j.cloneId < 0 && !OpexWaterContains(j.before, v)
            && AIVehicle.GetEngineType(v) == j.buyEngine) return;
      }
    }
  }
  OpexIdentityTrainBeforePax(owner, old, v, line);
}

function OpexPaxServiceReconcile()
{
  this._beforeServiceReconcile();
  local jobs = PAX_SERVICE.jobs;
  for (local i = 0; i < jobs.len(); i++) OpexPaxServiceRestore(this, jobs[i]);
}

function OpexPaxServiceRestore(owner, j)
{
  local line = owner._findLineById(j.lineId);
  if (line != null) {
    line.rawset("railDensifyLockUntil", j.until);
    if (OpexPaxServiceBuying(j)) OpexPaxServeRecover(owner, line, j);
  }
  // The return of a suspended command has been lost. Trust only the map.
  if (j.plan == null || OpexPaxServiceBuying(j)) return;
  local count = OpexPaxWorksRead(j.plan);
  if (count == j.count || (j.intent == "build" && count == j.index + 1)
      || (j.intent == "remove" && count == j.index)) j.count = count;
  else if (j.phase == "lay" || j.phase == "join" || j.phase == "undo") {
    // A foreign object on an unbuilt tile cannot make us claim it or
    // forget the earlier, verified pieces. Resolve only the in-flight call.
    if (j.intent == "build" && OpexPaxWorksCheck(j.plan, j.index, true)) j.count = j.index + 1;
    if (j.intent == "remove" && OpexPaxWorksCheck(j.plan, j.index, false)) j.count = j.index;
    j.phase = "undo";
  }
  // A save can interrupt the command before count and quote are updated.
  // Rebuild from the verified prefix, including after a change of mask.
  if (PAX_SERVICE.fix && line != null && j.phase != "undo") {
    local old = j.quote;
    if (!("trainQuote" in j)) {
      local price = OpexRailLoopTrainPrice(j.vehicle);
      j.trainQuote <- price > 0 ? price + OpexRailServiceRatingReserve(line) : old;
    }
    j.quote = j.trainQuote;
    for (local i = j.count; i < j.plan.ops.len(); i++) {
      local op = j.plan.ops[i];
      // Legacy saves have no item prices. Use the current rail tariff.
      if (!("quote" in op)) op.quote <- AIRail.GetBuildCost(j.plan.railType,
          "tile" in op ? AIRail.BT_SIGNAL : AIRail.BT_TRACK);
      j.quote += op.quote;
    }
    PAX_SERVICE.committed += j.quote - old;
  }
  OpexPaxServiceLog(j, "reload", j.count);
}

function OpexPaxServiceDisabled()
{
  return !MODE_RAIL || !OpexModeAllowedByGame("rail");
}

// Only promises without a clone still need a slot. The group count
// includes stopped trains and clones already waiting in the depot.
function OpexPaxServiceRoom(s)
{
  if (OpexPaxServiceDisabled()) return false;
  local needed = 1;
  foreach (job in s.jobs)
    if (job.phase != "undo" && job.cloneId < 0) needed++;
  return OpexVehicleSlotAvailable(AIVehicle.VT_RAIL, needed);
}

// A full fleet can shrink without another decision only when a train
// is already on the retirement list. Road vehicles do not free rail slots.
function OpexPaxServiceSale(owner)
{
  if (owner._vehiclesToRetire != null)
    foreach (v, entry in owner._vehiclesToRetire)
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.IsPrimaryVehicle(v)
          && AIVehicle.GetVehicleType(v) == AIVehicle.VT_RAIL) return true;
  return false;
}

// Existing trains keep running when the player lowers the limit (16 units per tile).
function OpexPaxServiceTooLong(v)
{
  return AIVehicle.GetLength(v) > 16 * AIGameSettings.GetValue("vehicle.max_train_length");
}

// Never remove a lock on the live line while calling the ordinary screen.
// A foreign growth transaction may temporarily make the siding unavailable.
function OpexPaxServiceAdmission(owner, line, j)
{
  if (("railRsrNeed" in line) || (("railDensifyN" in line) && line.railDensifyN > 1)) return "wait";
  if (PAX_SERVICE.fix && !OpexPaxServiceRoom(PAX_SERVICE)) return "wait";
  local view = clone line;
  if (("railDensifyLockUntil" in view) && view.railDensifyLockUntil == j.until)
    delete view.railDensifyLockUntil;
  local screen = OpexRailServiceRatingScreenDirect(owner, view, AIDate.GetCurrentDate(), true);
  if (screen.reason != "") return OpexPaxServeClass(owner, view, screen.reason);
  if (screen.kind != "siding" || screen.live.len() != 1 || screen.live[0] != j.vehicle) return "reject";
  if (OpexPaxServiceTooLong(j.vehicle)) return "reject";
  local ev = OpexRailServiceRatingPaxEvalDirect(view, screen.live, screen.waiting);
  if (ev.reason != "") return OpexPaxServeClass(owner, view, ev.reason);
  j.quote = ev.capex + OpexRailServiceRatingReserve(view);
  if (PAX_SERVICE.fix && j.lineId in PAX_SERVICE.blocked && "siding" in PAX_SERVICE.blocked[j.lineId])
    j.quote -= OpexRailDensifySidingInfra(view);
  return OpexPaxServiceMoney(owner, j, PAX_SERVICE.committed) ? "admit" : "wait";
}

// OpexAvailableCapital already excludes the ordinary train hold. At each
// payment protect the other open quotes as well, even after a drop in cash.
function OpexPaxServiceMoney(owner, j, committed = null, f = null)
{
  if (committed == null) committed = PAX_SERVICE.committed;
  if (f == null) f = OpexPaxServeFinance(owner);
  // The portfolio is rebuilt after Load. Keep the last known reserve
  // only for the already stopped train, still checking cash and debt.
  if (!f.portfolio) return j.phase == "join" && ("reserve" in j)
      && f.cash - f.debt - j.quote - committed >= j.reserve;
  if (f.unpaid < 0) j.rawset("reserve", f.head);
  return f.unpaid < 0 && f.cash - f.debt - j.quote - committed >= f.head;
}

function OpexPaxServiceReject(id)
{
  local b = PAX_SERVE;
  if (!(id in b.cards)) return;
  local c = b.cards[id];
  if (c.ready && AIDate.GetCurrentDate() < c.expires) {
    b.ready--;
    b.expiry[c.expires]--;
  }
  c.ready = false;
  if (c.first >= 0) b.open--;
  c.first = -1;
  c.admitted = -1;
}

function OpexPaxServiceUpgrade(owner, line)
{
  return owner._railSearch != null && ("kind" in owner._railSearch)
      && owner._railSearch.kind == "upgrade" && owner._railSearch.line == line;
}

function OpexPaxServiceNew(c, cycle, sig, quote)
{
  return { lineId = c.id, vehicle = c.vehicle, phase = "plan", intent = "", plan = null,
    quote = quote, count = 0, cycle = cycle,
    until = -1, expired = false, paid = false, held = false, berth = -1, sig = sig, index = -1,
    cloneId = -1, before = [], cursor = -1 };
}

// A pass pays for one command. Sites sharing these commands would all
// outlive their rotation, lose every piece and start again. So a job opens
// only when no other one searches, lays isolated pieces or removes them.
// Confirmed lines keep their card meanwhile. A job waiting for its train
// at either platform needs no command and holds nobody back, nor does an
// expired one whose last removal was refused.
// The latest job is the likeliest to answer. Keeping a count instead takes
// more from every pass than this loop does from the rare confirmations.
function OpexPaxServiceLaying(jobs)
{
  for (local i = jobs.len() - 1; i >= 0; i--) {
    local j = jobs[i];
    local phase = j.phase;
    if (phase == "plan" || (phase == "undo" && (j.paid || !j.expired))
        || (phase == "lay" && j.count < j.plan.ops.len() - 3)) return true;
  }
  return false;
}

function OpexPaxServiceOpen(s, j, line)
{
  s.jobs.append(j);
  s.committed += j.quote;
  OpexPaxServiceIndex(s, j, true);
  OpexPaxServiceLock(j, line);
}

function OpexPaxServiceBusy(owner, line)
{
  return ("railDensifyShapeCursor" in line) || OpexRailDensifyReserved(line)
    || owner._railExpansion != null || OpexPaxServiceUpgrade(owner, line)
    || OpexRailLineLostBlocked(line, "pax_service");
}

// The book has just checked the single train, both stocks, the ordinary
// screen and its quote. Reserve this line now. The expensive route survey
// and the full order checks belong to the first planning turn. A pending
// annual review or an old site must go through the ordinary picker.
function OpexPaxServiceConfirm(owner, line, c, now, quote, f)
{
  local s = PAX_SERVICE;
  if (!SAVE_FULL_STATE || s.since < 0 || now <= s.since || c.id in s.lines || c.id in s.blocked
      || OpexPaxServiceLaying(s.jobs)) return;
  if ("years" in s.control && (s.control.checked != AIDate.GetYear(now) || !s.control.open)) return;
  if ("lostTrains" in line && line.lostTrains != null && line.lostTrains.len()) return;
  if (line.vehicles.len() != 1 || line.vehicles[0] != c.vehicle || OpexPaxServiceBusy(owner, line)) return;
  if (s.fix && !OpexPaxServiceRoom(s)) return;
  local j = OpexPaxServiceNew(c, c.until - now, null, quote);
  if (OpexPaxServiceMoney(owner, j, s.committed, f)) OpexPaxServiceOpen(s, j, line);
}

// Use the last verified position while the book is live. On a removal
// or after Load the ordinary lookup remains authoritative.
function OpexPaxServiceLine(owner, id)
{
  if (id in PAX_SERVE.cards) {
    local c = PAX_SERVE.cards[id];
    if (c.pos < owner._lines.len()) {
      local line = owner._lines[c.pos];
      if (line != null && ("lineId" in line) && line.lineId == id) return line;
    }
  }
  return owner._findLineById(id);
}

function OpexPaxServicePick(owner, s, now, c = null)
{
  if (c == null) {
    local cards = PAX_SERVE.watches;
    if (!cards.len() || !s.passes || now <= s.since || !SAVE_FULL_STATE || OpexPaxServiceLaying(s.jobs)) return;
    c = cards[s.cursor++ % cards.len()];
  }
  if (c.id in s.lines || !c.ready || now >= c.expires) return;
  local line = OpexPaxServiceLine(owner, c.id);
  if (line == null || OpexPaxServiceBusy(owner, line)) return;
  local sig = OpexRailServiceRatingLineSig(owner, line);
  local siding = c.id in s.blocked && ("siding" in s.blocked[c.id]);
  if (!siding && c.id in s.blocked) {
    local old = s.blocked[c.id];
    if (old.sig == sig) {
      if (old.commands > 0) {
        if (old.commands * (now - s.since) > OpexRailServiceRatingCycleDays(line) * s.passes) return;
      } else {
        if (now < old.review) return;
        old.review = now + OpexRailServiceRatingYearDays(now);
        if (OpexRailServiceRatingSide(OpexRailServiceRatingRoute(owner, line)) <= old.free) return;
      }
    }
    delete s.blocked[c.id];
  }
  local cycle = OpexRailServiceRatingCycleDays(line);
  local j = OpexPaxServiceNew(c, cycle.tointeger() + (cycle > cycle.tointeger() ? 1 : 0), sig, 0);
  if (!OpexPaxServeTrain(owner, line, j)) return;
  local admission = OpexPaxServiceAdmission(owner, line, j);
  if (admission != "admit") {
    if (admission == "reject") OpexPaxServiceReject(c.id);
    return;
  }
  if (siding) {
    // A replacement may fit the platforms but exceed the clear length
    // of the fallback siding. Check the actual consist before locking.
    j.plan = s.blocked[c.id].siding;
    if (!OpexPaxServiceFree(s, j.plan)) return;
    if (s.fix && (!OpexPaxWorksRoute(j.plan, line, j.vehicle)
        || OpexPaxWorksRead(j.plan) != j.plan.ops.len() || !OpexPaxServeModel(owner, line, j))) return;
    j.phase = "cross";
    delete s.blocked[c.id];
  }
  OpexPaxServiceOpen(s, j, line);
}

// The confirmation reads neither the stations nor the orders. A joined
// station, foreign orders or a line being removed will not heal while the
// job waits, and would keep every other line out for a whole rotation.
function OpexPaxServiceUnfit(line, v)
{
  if (("scrapping" in line) && line.scrapping) return true;
  if (PAX_SERVICE.fix && ((("doubleTrack" in line) && line.doubleTrack != 0)
      || (("tandemTrains" in line) && line.tandemTrains)
      || (("railLoop" in line) && line.railLoop != 0))) return true;
  if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) return false; // a visit to the depot ends
  if (!OpexPaxServeOrders(line, v)) return true;
  foreach (end in [line.stationA, line.stationB])
    if (AIVehicleList_Station(AIStation.GetStationID(end), AIVehicle.VT_RAIL).Count() > 1) return true;
  return false;
}

function OpexPaxServicePlan(owner, line, j, s)
{
  if (OpexPaxServiceTooLong(j.vehicle)) {
    OpexPaxServiceReject(j.lineId);
    return OpexPaxServiceClose(owner, line, j, "too_long");
  }
  if (!s.passes || !OpexPaxServiceMoney(owner, j)) return;
  if (!OpexPaxServeTrain(owner, line, j)) {
    // Another train took over: the next reading may confirm it at once.
    local changed = line.vehicles.len() != 1 || line.vehicles[0] != j.vehicle;
    if (!changed && !OpexPaxServiceUnfit(line, j.vehicle)) return;
    if (!changed) {
      // Ask again in a year, whatever room there is beside the track.
      local now = AIDate.GetCurrentDate();
      s.blocked.rawset(j.lineId, { sig = OpexRailServiceRatingLineSig(owner, line), commands = 0,
        review = now + OpexRailServiceRatingYearDays(now), free = RAIL_SERVICE_RATING_PLACE_BLIND });
    }
    OpexPaxServiceReject(j.lineId);
    OpexPaxServiceClose(owner, line, j, changed ? "fleet_changed" : "unfit");
    return;
  }
  if (j.sig == null) j.sig = OpexRailServiceRatingLineSig(owner, line);
  if (s.fix) j.rawset("paxItemized", true);
  local p = OpexPaxWorksPlan(owner, line, j.vehicle, j);
  if (p == null) {
    if (j.cursor >= 0) return;
    local now = AIDate.GetCurrentDate();
    s.blocked.rawset(j.lineId, { sig = j.sig, commands = 0, review = now + OpexRailServiceRatingYearDays(now),
      free = OpexRailServiceRatingSide(OpexRailServiceRatingRoute(owner, line)) });
    OpexPaxServiceReject(j.lineId);
    OpexPaxServiceClose(owner, line, j, "no_site");
    return;
  }
  // Mean calendar days per completed pass. Count both toggles, the
  // shared-order clone and its start in addition to the track commands.
  local commands = p.ops.len() + 2 + 2;
  local days = AIDate.GetCurrentDate() - s.since;
  if (commands * days > OpexRailServiceRatingCycleDays(line) * s.passes) {
    s.blocked.rawset(j.lineId, { sig = j.sig, commands = commands });
    OpexPaxServiceClose(owner, line, j, "slow");
    return;
  }
  if (!OpexPaxServiceFree(s, p)) {
    OpexPaxServiceClose(owner, line, j, "site_busy");
    return;
  }
  local infra = OpexRailDensifySidingInfra(line);
  if (s.fix) {
    j.trainQuote <- j.quote - infra;
    j.quote = j.trainQuote + p.quote;
  } else if (p.quote > infra) j.quote += p.quote - infra;
  j.plan = p;
  OpexPaxServiceIndex(s, j, true);
  j.phase = "lay";
  OpexPaxServiceLog(j, "plan", commands);
}

function OpexPaxServiceHeld(owner, line, j)
{
  return j.held && AIVehicle.IsValidVehicle(j.vehicle)
    && AIVehicle.GetLocation(j.vehicle) == j.berth && AIVehicle.GetState(j.vehicle) == AIVehicle.VS_STOPPED
    && (line == null || (OpexPaxServeTrain(owner, line, j)
      && OpexPaxServePlatform(line, j, false, true)));
}

function OpexPaxServicePiece(owner, line, j, remove)
{
  local index = remove ? j.count - 1 : j.count;
  if (remove) {
    // A flood may have removed a piece together with its signal.
    local op = j.plan.ops[index];
    local tile = "tile" in op ? op.tile : op.cur;
    if (!AIRail.IsRailTile(tile) || OpexPaxWorksCheck(j.plan, index, false)) {
      j.count = index;
      return true;
    }
  }
  if (!OpexPaxWorksCheck(j.plan, index, remove)) return false;
  j.index = index;
  j.intent = remove ? "remove" : "build";
  if (!remove && j.held && !OpexPaxServiceHeld(owner, line, j)) return false;
  local ok = OpexPaxWorksCommand(j.plan, index, remove);
  if (ok == false && j.phase == "lay") {
    local error = AIError.GetLastError();
    if (error == AIError.ERR_VEHICLE_IN_THE_WAY || error == AIError.ERR_NOT_ENOUGH_CASH) {
      OpexPaxServiceLog(j, "wait_piece", error, index);
      return false;
    }
  }
  if (ok) {
    j.paid = true;
    OpexPaxServiceLock(j, line);
    j.count += remove ? -1 : 1;
    if (!remove && PAX_SERVICE.fix) j.quote -= j.plan.ops[index].quote;
  }
  local checked = ok && OpexPaxWorksCheck(j.plan, index, !remove);
  OpexPaxServiceLog(j, remove ? "remove" : (j.held ? "join" : "piece"), checked, index);
  if (!checked && !remove) {
    j.rawset("reason", "piece_failed");
    OpexPaxServiceReject(j.lineId);
    j.phase = "undo";
  }
  return checked;
}

function OpexPaxServiceStop(owner, line, j)
{
  if (!OpexPaxServePlatform(line, j, false, false)) return;
  if (OpexPaxWorksRead(j.plan) != j.count || !OpexPaxWorksRoute(j.plan, line, j.vehicle)) {
    j.rawset("reason", "route_before_stop");
    j.phase = "undo";
    return;
  }
  if (!OpexPaxServiceMoney(owner, j) || !OpexPaxServeTrain(owner, line, j)) return;
  local v = j.vehicle;
  local tick = AIController.GetTick();
  j.berth = AIVehicle.GetLocation(v);
  if (!OpexPaxServePlatform(line, j, false, false)) return;
  if (AIVehicle.GetState(v) != AIVehicle.VS_AT_STATION || AIVehicle.GetLocation(v) != j.berth
      || AIController.GetTick() != tick) return;
  j.phase = "stop";
  j.intent = "stop";
  local ok = AIVehicle.StartStopVehicle(v);
  local timely = AIController.GetTick() == tick + 1;
  j.held = ok;
  j.paid = ok;
  j.phase = ok && timely && OpexPaxServiceHeld(owner, line, j) ? "join" : "undo";
  if (j.phase == "undo") j.rawset("reason", !ok ? "stop_refused" : (!timely ? "late_stop" : "not_held"));
  if (ok && j.phase == "undo") j.phase = "stop";
  OpexPaxServiceLog(j, "stop", ok);
}

function OpexPaxServiceRestart(owner, line, j)
{
  if (!j.held && !j.count) { OpexPaxServiceClose(owner, line, j, "removed"); return; }
  if (j.phase == "restart" && j.count && OpexPaxWorksRead(j.plan) != j.count) {
    j.rawset("reason", "changed_before_restart");
    j.phase = "undo";
    return;
  }
  // A renewed train can leave its former number to a different line.
  // If the line has disappeared, identify the stopped train by its berth.
  if (j.held && AIVehicle.IsValidVehicle(j.vehicle) && AIVehicle.GetVehicleType(j.vehicle) == AIVehicle.VT_RAIL
      && (line != null ? OpexWaterContains(line.vehicles, j.vehicle) : AIVehicle.GetLocation(j.vehicle) == j.berth)) {
    // Save can interrupt a successful restart before the flag is cleared.
    local state = AIVehicle.GetState(j.vehicle);
    if (state == AIVehicle.VS_BROKEN) return;
    if (state == AIVehicle.VS_STOPPED || AIVehicle.IsStoppedInDepot(j.vehicle)) {
      j.intent = "restart";
      local ok = AIVehicle.StartStopVehicle(j.vehicle);
      OpexPaxServiceLog(j, "restart", ok);
      if (!ok) return;
      j.paid = true;
    }
  }
  j.held = false;
  if (j.phase == "undo") return;
  if (!j.count) { OpexPaxServiceClose(owner, line, j, "removed"); return; }
  j.phase = "cross";
  OpexPaxServiceLock(j, line);
}

function OpexPaxServiceBuy(owner, line, j)
{
  local result = OpexPaxServeBuy(owner, line, j, !j.expired && line != null);
  if (result == "wait") {
    if (!OpexPaxServiceBuying(j)) OpexPaxServiceLog(j, "wait_buy", false);
    return;
  }
  if (result == "reject" && j.intent == "buy" && j.cloneId < 0 && line != null) {
    // No vehicle was created. Keep the verified site and retry at B.
    j.intent = "";
    j.rawset("reason", "clone_refused");
    OpexPaxServiceLog(j, "wait_buy", false);
    return;
  }
  if (result == "reject" && line != null) PAX_SERVICE.blocked.rawset(j.lineId, { siding = j.plan });
  if (result == "done" && line != null) {
    // Retry shared orders until the rotation ends, without buying again.
    if (PAX_SERVICE.fix && PAX_SERVICE.links && OpexPaxLinkActive()
        && OpexWaterContains(line.vehicles, j.cloneId) && AIVehicle.IsValidVehicle(j.vehicle)
        && AIVehicleList_SharedOrders(j.vehicle).HasItem(j.cloneId)
        && !OpexPaxLinkSidingOrders(j.cloneId)) {
      if (!j.expired) return;
      OpexPaxServiceLog(j, "orders_refused", false);
    }
    OpexPaxControlServed(owner, PAX_SERVICE.control, line);
  }
  OpexPaxServiceClose(owner, line, j, result);
}

// Use the original two-ended stock test only at rotation boundaries.
// A loading train can temporarily empty B during the purchase window.
function OpexPaxServiceFull(line, j)
{
  local capacity = AIVehicle.GetCapacity(j.vehicle, line.cargo);
  local a = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationA), line.cargo);
  local b = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationB), line.cargo);
  return capacity > 0 && a + b >= 2 * capacity && a * 2 >= capacity && b * 2 >= capacity;
}

function OpexPaxServiceKeep(owner, line, j, reason)
{
  j.rawset("reason", reason);
  if (line != null) PAX_SERVICE.blocked.rawset(j.lineId, { siding = j.plan });
  OpexPaxServiceReject(j.lineId);
  OpexPaxServiceClose(owner, line, j, "keep_siding");
}

function OpexPaxServiceCross(owner, line, j)
{
  local reason = "";
  if (line == null || (("scrapping" in line) && line.scrapping)) reason = "closed";
  else if (!AIVehicle.IsValidVehicle(j.vehicle) || line.vehicles.len() != 1
      || line.vehicles[0] != j.vehicle) reason = "fleet_changed";
  else if (OpexPaxServiceTooLong(j.vehicle)) reason = "too_long";
  else if (j.expired && !OpexPaxServiceFull(line, j)) reason = "unsaturated";
  // Invalid orders may prevent any further sighting at B. Check the
  // physical state once per rotation even when the train was missed.
  local inspect = PAX_SERVICE.fix && j.expired;
  if (reason != "") return OpexPaxServiceKeep(owner, line, j, reason);
  if (j.expired) {
    j.expired = false;
    OpexPaxServiceLock(j, line);
    OpexPaxServiceLog(j, "renew", true);
  }
  local atB = OpexPaxServePlatform(line, j, true, false);
  if (!atB && !inspect) return;
  if (PAX_SERVICE.fix && OpexPaxServiceUnfit(line, j.vehicle))
    return OpexPaxServiceKeep(owner, line, j, "unfit");
  if (atB && (!OpexPaxServeTrain(owner, line, j) || OpexPaxOriginalBlocked(line, "pax_service")
      || OpexPaxServiceUpgrade(owner, line)
      || (owner._railExpansion != null && owner._railExpansion.lineId == j.lineId)
      || (("railDensifyLockUntil" in line) && line.railDensifyLockUntil != j.until
        && AIDate.GetCurrentDate() < line.railDensifyLockUntil)
      || (("railLoop" in line) && line.railLoop == 1))) reason = "line_busy";
  else if (!OpexRailVehicleSlotAvailable()) reason = "slot";
  else if (OpexPaxWorksRead(j.plan) != j.plan.ops.len()) reason = "siding";
  else if (!OpexPaxWorksRoute(j.plan, line, j.vehicle)) reason = "route";
  else {
    local price = OpexRailLoopTrainPrice(j.vehicle);
    if (price <= 0) reason = "unbuildable";
    else j.quote = price + OpexRailServiceRatingReserve(line);
  }
  if (PAX_SERVICE.fix && (reason == "siding" || reason == "route" || reason == "unbuildable"
      || (reason == "slot" && !OpexPaxServiceSale(owner))))
    return OpexPaxServiceKeep(owner, line, j, reason);
  if (!atB) return;
  j.rawset("reason", reason == "" ? "ready" : reason);
  OpexPaxServiceLog(j, "cross", reason == "");
  if (reason == "") OpexPaxServiceBuy(owner, line, j);
}

// An isolated siding may miss A just as the train empties its platform.
// On a low reading, watch both stocks for a whole rotation. The first
// full reading cancels the observation, even between two deadlines.
function OpexPaxServiceRenewLay(line, j, now)
{
  if (!PAX_SERVICE.fix) return OpexPaxServiceFull(line, j);
  if (OpexPaxServiceUnfit(line, j.vehicle)) return false;
  if (OpexPaxServiceFull(line, j)) {
    if ("lowSince" in j) delete j.lowSince;
    return true;
  }
  if ("lowSince" in j) return false;
  j.lowSince <- now;
  return true;
}

function OpexPaxServiceAdvance(owner, s, now, j)
{
  j.paid = false;
  local line = OpexPaxServiceLine(owner, j.lineId);
  j.expired = line == null || now >= j.until || !AIVehicle.IsValidVehicle(j.vehicle);
  if (OpexPaxServiceBuying(j)) {
    // A clone waiting in the depot must not be sold just for missing B.
    if (j.expired && j.intent == "start" && line != null && AIVehicle.IsValidVehicle(j.vehicle)
        && OpexPaxServiceFull(line, j)) {
      j.expired = false;
      OpexPaxServiceLock(j, line);
    }
    OpexPaxServiceBuy(owner, line, j);
    return j.paid;
  }
  local fix = s.fix;
  if (fix && OpexPaxServiceDisabled()) {
    if (j.phase == "cross") {
      OpexPaxServiceKeep(owner, line, j, "rail_disabled");
      return false;
    }
    if (j.phase == "plan") {
      OpexPaxServiceClose(owner, line, j, "rail_disabled");
      return false;
    }
    if (j.phase == "lay") {
      j.rawset("reason", "rail_disabled");
      j.phase = "undo";
    }
  }
  if (j.phase == "cross") OpexPaxServiceCross(owner, line, j);
  else if (j.phase == "plan") {
    if (j.expired) OpexPaxServiceClose(owner, line, j, "expired");
    else OpexPaxServicePlan(owner, line, j, s);
  } else {
    local end = j.plan.ops.len();
    local isolated = end - 3; // two switches and the main PBS remain
    if (j.phase == "stop") {
      // VS_BROKEN masks VS_STOPPED. A reload loses the normal delay proof.
      local state = AIVehicle.GetState(j.vehicle);
      if (state == AIVehicle.VS_BROKEN) return false;
      if (!("reason" in j)) j.rawset("reason", "stop_reload");
      j.held = state == AIVehicle.VS_STOPPED || AIVehicle.IsStoppedInDepot(j.vehicle);
      j.phase = "undo";
    }
    if (j.expired && j.phase == "lay" && j.count == isolated && line != null
        && line.vehicles.len() == 1 && line.vehicles[0] == j.vehicle && AIVehicle.IsValidVehicle(j.vehicle)
        && !(("scrapping" in line) && line.scrapping) && OpexPaxServiceRenewLay(line, j, now)) {
      j.expired = false;
      OpexPaxServiceLock(j, line);
      OpexPaxServiceLog(j, "renew", true);
    }
    if (j.expired && j.phase != "restart" && j.phase != "undo") {
      j.rawset("reason", line == null ? "closed" : (!AIVehicle.IsValidVehicle(j.vehicle) ? "lost" : "rotation"));
      j.phase = "undo";
    }
    if (j.phase == "lay") {
      if (("lowSince" in j) && now > j.lowSince && PAX_SERVICE.fix
          && OpexPaxServiceFull(line, j)) delete j.lowSince;
      if (!OpexPaxServeTrain(owner, line, j) || !OpexPaxServiceMoney(owner, j)) return false;
      if (j.count < isolated) {
        if (!OpexPaxWorksCheck(j.plan, j.count, false)) { j.rawset("reason", "site_changed"); j.phase = "undo"; }
        else OpexPaxServicePiece(owner, line, j, false);
        return j.paid;
      }
      OpexPaxServiceStop(owner, line, j);
    }
    if (j.phase == "join") {
      // Stop can suspend. Finish a connection already started on reload.
      if (fix && j.count == isolated && OpexPaxServiceDisabled()) {
        j.rawset("reason", "rail_disabled");
        j.phase = "undo";
        OpexPaxServiceRestart(owner, line, j);
        return j.paid;
      }
      while (j.count < end) {
        if (!OpexPaxServiceMoney(owner, j) || !OpexPaxServicePiece(owner, line, j, false)) {
          if (!("reason" in j)) j.rawset("reason", "join_guard");
          j.phase = "undo";
          if (j.count <= isolated) OpexPaxServiceRestart(owner, line, j);
          return j.paid;
        }
      }
      j.phase = "restart";
    }
    if (j.phase == "undo") {
      if (!AIVehicle.IsValidVehicle(j.vehicle)) j.held = false;
      if (j.held && j.count <= isolated) {
        OpexPaxServiceRestart(owner, line, j);
        return j.paid;
      }
      if (j.count > 0) {
        // A refusal ends this pass, even if it did not suspend the VM.
        if (!OpexPaxServicePiece(owner, line, j, true)) {
          if (j.expired && !j.held && j.count <= isolated)
            OpexPaxServiceClose(owner, line, j, "isolated_residue");
          return j.paid;
        }
        if (j.held && j.count == isolated) OpexPaxServiceRestart(owner, line, j);
        if (j.count > 0) return j.paid;
      }
      j.phase = "restart";
    }
    if (j.phase == "restart") OpexPaxServiceRestart(owner, line, j);
  }
  return j.paid;
}

// A successful command consumes the end of this pass. Resume with its
// neighbour. When no command runs, visit each job at most once per pass.
function OpexPaxServiceStep(owner, s, now)
{
  local tick = AIController.GetTick();
  local budget = OpexPaxServeBound("read");
  if (AIController.GetOpsTillSuspend() < budget) return false;
  if (s.next >= s.jobs.len()) s.next = 0;
  // A resumed stop or a failed restart precedes the annual fleet scan
  // and any fresh search, which can suspend the script for several ticks.
  local candidates = s.urgent ? 0 : PAX_SERVE.watches.len();
  if (candidates && OpexPaxControlOpen(owner, s.control)) {
    // Leave room for an existing job even when admissions are expensive.
    if (!s.jobs.len() || AIController.GetOpsTillSuspend() >= budget + budget) {
      OpexPaxServicePick(owner, s, now);
      candidates--;
    }
  } else candidates = 0;
  for (local remaining = s.jobs.len(); remaining > 0; remaining--) {
    if (AIController.GetTick() != tick || AIController.GetOpsTillSuspend() < budget) break;
    if (s.next >= s.jobs.len()) s.next = 0;
    local j = s.jobs[s.next];
    // The total excludes just the current job during its turn. Save takes
    // the jobs themselves, never this transient counter.
    s.committed -= j.quote;
    if (j.held || j.phase == "stop") s.urgent--;
    local paid = OpexPaxServiceAdvance(owner, s, now, j);
    if (j.lineId in s.lines) {
      if (j.cloneId >= 0) j.quote = 0;
      s.committed += j.quote;
      if (j.held || j.phase == "stop") s.urgent++;
      if (!paid || !j.held) s.next++;
    }
    if (paid) return true;
  }
  while (candidates > 0 && AIController.GetTick() == tick && AIController.GetOpsTillSuspend() >= budget) {
    OpexPaxServicePick(owner, s, now);
    candidates--;
  }
  return false;
}

// If the last reservation prevented any reading, give the book first
// use of the next remainder. Never defer the release of a stopped train.
// With a head reading the book has its own turn and jobs keep this one.
function OpexPaxServiceSlack()
{
  local b = PAX_SERVE;
  local s = PAX_SERVICE;
  local minimum = b.minimum;
  local stats = b.stats;
  local before = stats.reads;
  local reserve = s.urgent > 0 || (!s.readNext && (s.jobs.len() || b.ready > 0));
  if (reserve) b.minimum += OpexPaxServeBound("read");
  local reserved = b.minimum;
  this._beforeServiceSlack();
  if (b.minimum == reserved) b.minimum = minimum;
  s.readNext = reserve && b.stats.reads == (b.stats == stats ? before : 0) && b.head == null;
  b.finish = this;
}

function OpexPaxServiceFinish()
{
  local s = PAX_SERVICE;
  // The expansion guard receives only the line. Never save the controller.
  if (s.fix && !("owner" in s)) s.owner <- this;
  local now = AIDate.GetCurrentDate();
  if (s.since < 0) s.since = now;
  else s.passes++;
  if (!OpexPaxServiceStep(this, s, now)) AIController.Sleep(1);
}

// Keep exclusive access across failed disconnects and restart retries.
function OpexPaxServiceReservation(line)
{
  if (line == null || !("lineId" in line) || !(line.lineId in PAX_SERVICE.lines)) return null;
  local j = PAX_SERVICE.lines[line.lineId];
  return j.held || j.phase == "stop" || j.phase == "cross" || AIDate.GetCurrentDate() < j.until ? j : null;
}

function OpexPaxServiceLoco(line, state, date, force)
{
  local j = OpexPaxServiceReservation(line);
  if (j != null && (j.phase != "cross" || OpexPaxServiceBuying(j))) return;
  this._beforeServiceLoco(line, state, date, force);
}

function OpexPaxServiceSite(tile)
{
  return !(tile in PAX_SERVICE.tiles) && OpexPaxOriginalSite(tile);
}

function OpexPaxServiceDepot(tile)
{
  return !(tile in PAX_SERVICE.tiles) && OpexPaxOriginalDepot(tile);
}

function OpexPaxServiceLoop(plan)
{
  if (PAX_SERVICE.tiles.len()) {
    foreach (op in plan.pieces) if (op.cur in PAX_SERVICE.tiles) return false;
    foreach (op in plan.signals) if (op.tile in PAX_SERVICE.tiles) return false;
  }
  return OpexPaxOriginalLoop(plan);
}

function OpexPaxServiceTrack(tiles, structures = null, failure = null, options = null)
{
  if (PAX_SERVICE.tiles.len())
    foreach (t in tiles) if (t in PAX_SERVICE.tiles) return 1;
  return OpexPaxOriginalTrack(tiles, structures, failure, options);
}

// Both expansion loops ask this guard before searching for a second track.
// Claim an already connected siding now, without waiting for the watch
// cursor or a free construction turn. Only a real booking vetoes expansion.
function OpexPaxServiceReuse(s, line)
{
  if (line == null || !("lineId" in line) || !(line.lineId in s.blocked)
      || !("siding" in s.blocked[line.lineId]) || !(line.lineId in PAX_SERVE.cards)
      || !SAVE_FULL_STATE || !("owner" in s) || !s.passes || s.urgent) return false;
  local now = AIDate.GetCurrentDate();
  if (now <= s.since || !OpexPaxControlOpen(s.owner, s.control)) return false;
  OpexPaxServicePick(s.owner, s, now, PAX_SERVE.cards[line.lineId]);
  return line.lineId in s.lines;
}

// While the siding waits for the train at B, its locomotive may still be
// replaced. The site name depends on which replacement module is loaded.
function OpexPaxServiceBlocked(line, site)
{
  local j = OpexPaxServiceReservation(line);
  if (site == "expand_rail" && PAX_SERVICE.fix && j == null
      && OpexPaxServiceReuse(PAX_SERVICE, line)) return true;
  if (j != null && j.phase == "cross" && (site == "replace_locomotive" || site == "v257" || site == "loco_swap")
      && !OpexPaxServiceBuying(j)) return OpexPaxOriginalBlocked(line, site);
  return j != null || OpexPaxOriginalBlocked(line, site);
}

// Do not send the ordinary builder looking for a second site on a line
// with an unclaimed siding.
function OpexPaxServiceScreen(owner, line, now, pax = false)
{
  local s = PAX_SERVICE;
  local id = line.lineId;
  if (id in s.lines || (id in s.blocked && "siding" in s.blocked[id]))
    return { reason = "growth_reserved", kind = "", live = null, waiting = 0, station = -1 };
  return OpexPaxOriginalScreen(owner, line, now, pax);
}

PAX_SERVE.confirm <- OpexPaxServiceConfirm;
OpexIdentityTrainBeforePax <- OpexIdentityTrain;
OpexIdentityTrain = OpexIdentityTrainPax;
OpexPaxOriginalScreen <- OpexRailDensifyScreen;
OpexRailDensifyScreen = OpexPaxServiceScreen;
OpexPaxOriginalBlocked <- OpexRailLineLostBlocked;
OpexRailLineLostBlocked = OpexPaxServiceBlocked;
OpexPaxOriginalSite <- OpexSidingRailSite;
OpexSidingRailSite = OpexPaxServiceSite;
OpexPaxOriginalDepot <- OpexRailDepotCandidateSafe;
OpexRailDepotCandidateSafe = OpexPaxServiceDepot;
OpexPaxOriginalLoop <- OpexRailGrowBuildPassingLoop;
OpexRailGrowBuildPassingLoop = OpexPaxServiceLoop;
OpexPaxOriginalTrack <- OpexBuildTrack;
OpexBuildTrack = OpexPaxServiceTrack;
OpexAI._beforeServiceLoco <- OpexAI._locoReplaceReviewLine;
OpexAI._locoReplaceReviewLine <- OpexPaxServiceLoco;
OpexAI._beforeServiceSave <- OpexAI.Save;
OpexAI.Save <- OpexPaxServiceSave;
OpexAI._beforeServiceLoad <- OpexAI.Load;
OpexAI.Load <- OpexPaxServiceLoad;
OpexAI._beforeServiceReconcile <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexPaxServiceReconcile;
OpexAI._beforeServiceSlack <- OpexAI._refreshTownPopulationDuringSlack;
OpexAI._refreshTownPopulationDuringSlack <- OpexPaxServiceSlack;
OpexAI._finishPass <- OpexPaxServiceFinish;
