// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Bits 16 and 32 of air_airport_upgrade: the airport exchange at the game's aircraft limit.
 * The choice of the month refuses a quote ("slots") unless the limit leaves one free slot per
 * new plane of the quote. At the limit nothing was ever chosen. Here the copy of the choice
 * has no such refusal (air_upgrade_inplace_generated.nut), and both airports are exchanged as
 * before. A free slot is still filled by the purchase of the exchange, one plane per pass.
 * With no slot left:
 * - bit 16: each old plane of the line gets the game's replacement rule towards the quoted
 *   model (an OpexRenew group, then a service order), as the grouped renewal orders it at
 *   the limit: under DoCommandFlag::AutoReplace the game asks for no free unit number
 *   (vehicle_cmd.cpp). A service order guarantees neither arrival nor replacement.
 *   Once an armed plane stops, loses its rule or has no depot order left, release the
 *   work only. The book still covers any live rule, including a later automatic service.
 * - bit 32, read only with bit 16: the work ends once the airports are exchanged, with no
 *   purchase and no wait. The line keeps its planes, orders and new airports, with no failure
 *   mark and no new quote this year; the ordinary renewal replaces its planes at its pace.
 * Nothing is sold, the fleet never grows past the limit, no plane is armed twice, and every
 * order is paid from the idle purse. No constant. Loaded once, at file level, after
 * replaced_profit.nut (which replaces the purchase), only with bit 16 and the grouped renewal
 * (OpexLoadAirUpgradeInPlace in settings.nut). */
require("air_upgrade_inplace_generated.nut");

/* Bit 16: the replacement rule for each old plane, in the group the grouped renewal would use,
 * and a service order, checked as OpexRenewVisit checks them. Payable planes only; the others
 * at the next pass, once those are replaced. A plane the book released this month (stopped,
 * by a player or a game script) is not armed again: once only such planes are left, the work
 * ends as with bit 32. */
function OpexAirUpgradeArm(owner, line, olds)
{
  local st = AIR_UPGRADE;
  local work = st.work;
  local engine = work.plane.id;
  local price = AIEngine.GetPrice(engine);
  // Opens the book of the month before it is read.
  local payable = OpexAirUpgradePayable(owner, price, engine);
  local book = OPEX_IDLE.book;
  local free = [];
  if (book != null) foreach (v in olds) {
    if (!(v in book.pending) && !(v in book.released)) free.append(v);
  }
  if (book != null && free.len() == 0) {
    OpexAirUpgradeLeave(owner, line, olds.len(), "released");
    return;
  }
  local cache = { tick = null, total = 0, reads = 0 };
  local armed = 0;
  foreach (v in free) {
    if (!payable || book != OPEX_IDLE.book) break;
    local old = AIVehicle.GetEngineType(v);
    local prior = AIVehicle.GetGroupID(v);
    local group = OpexRenewGroup(book.groups, old, engine, prior, cache);
    if (group == null) continue;
    // Group commands may suspend. Payable rolls the book and checks the live balance,
    // outstanding orders and feeder reserve before the move.
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetEngineType(v) != old
        || AIVehicle.GetGroupID(v) != prior || !AIEngine.IsBuildable(engine)) continue;
    price = AIEngine.GetPrice(engine);
    if (!OpexAirUpgradePayable(owner, price, engine) || book != OPEX_IDLE.book) break;
    if (!MODE_AIR || !OpexModeAllowedByGame("air")) break;
    if (!("inPlace" in work)) work.inPlace <- {};
    if (!AIGroup.MoveVehicle(group, v)) continue;
    // Service leaves the plane running. A depot entry can finish during MoveVehicle.
    local sent = AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == group
        && (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)
            || AIVehicle.SendVehicleToDepotForServicing(v));
    if (!sent && AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == group
        && AIVehicle.GetEngineType(v) == old && AIGroup.MoveVehicle(prior, v)) continue;
    book.pending[v] <- price;
    book.reserved += price;
    OpexIdleSpent(price);
    work.inPlace[v] <- { group = group, old = old };
    armed++;
    payable = OpexAirUpgradePayable(owner, price, engine);
    if (DECISION_LOG) OpexDecide("AIR_UPGRADE_INPLACE", "line=" + line.lineId + " veh=" + v + " old=" + old
        + " target=" + engine + " group=" + group + " sent=" + sent);
  }
  if (armed > 0) {
    OpexDropFleetProjection(owner, line);
    work.month = OpexAirUpgradeMonth();
    line.refleetEngine <- engine;
    line.lastAirFleetDate <- AIDate.GetCurrentDate();
    return;
  }
  // The grace of the purchase: nothing could be ordered since the last step of the work.
  if (book == OPEX_IDLE.book) OpexAirUpgradeInPlaceGrace(owner, st, work);
}

/* Bit 32, or bit 16 with only released planes left. No refresh: the ordinary renewal keeps
 * reading the demand of the line, which OpexAirUpgradeRefresh sets to unknown. No requeue: the
 * yearly reading finds the line again (OpexAirUpgradeWaitsFleet). A work that exchanged no
 * airport did nothing: the choice of the month stays open. */
function OpexAirUpgradeLeave(owner, line, olds, reason)
{
  local st = AIR_UPGRADE;
  local work = st.work;
  st.work = null;
  local exchanged = (work.to[0] != null ? 1 : 0) + (work.to[1] != null ? 1 : 0);
  if (exchanged == 0) st.choose = true;
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_LEAVE", "line=" + line.lineId + " planes=" + line.vehicles.len()
      + " old=" + olds + " target=" + work.plane.id + " airports=" + exchanged + " reason=" + reason);
}

/* Only orders made by this work, after the last exchange. A missing vehicle can already
 * have been replaced: leave that to the ordinary fleet check. Never cancel a shared rule,
 * refund a reservation or re-arm a plane just because the depot order has ended. */
function OpexAirUpgradeWorkInPlace(owner)
{
  local work = AIR_UPGRADE.work;
  if ("inPlace" in work && AIEngine.IsBuildable(work.plane.id)) {
    local line = owner._findLineById(work.lineId);
    local planes = OpexAirUpgradeEligible(line) ? line.vehicles : null;
    if (planes != null) for (local i = 0; i < planes.len(); i++) {
      local v = planes[i];
      if (!(v in work.inPlace) || !AIVehicle.IsValidVehicle(v)) continue;
      local order = work.inPlace[v];
      if (AIVehicle.GetEngineType(v) != order.old) continue;
      local state = AIVehicle.GetState(v);
      local reason = null;
      if (state == AIVehicle.VS_CRASHED) reason = "crashed";
      else if (state == AIVehicle.VS_STOPPED || state == AIVehicle.VS_IN_DEPOT) reason = "stopped";
      else if (AIVehicle.GetGroupID(v) != order.group) reason = "group";
      else if (AIGroup.GetEngineReplacement(order.group, order.old) != work.plane.id) reason = "rule";
      else if (!AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) reason = "no_depot_order";
      if (reason == null) continue;
      local olds = 0;
      for (local j = 0; j < planes.len(); j++) {
        local id = planes[j];
        if (AIVehicle.IsValidVehicle(id) && AIVehicle.GetEngineType(id) != work.plane.id) olds++;
      }
      OpexAirUpgradeLeave(owner, line, olds, reason + " veh=" + v + " group=" + order.group);
      return;
    }
  }
  OpexAirUpgradeWorkBeforeInPlace(owner);
}

/* A free slot, or a model no longer sold: the purchase of the exchange, unchanged. */
function OpexAirUpgradeBuyInPlace(owner, line)
{
  local engine = AIR_UPGRADE.work.plane.id;
  if (OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1) || !AIEngine.IsBuildable(engine)) {
    OpexAirUpgradeBuyBeforeInPlace(owner, line);
    return;
  }
  local fleet = OpexAirUpgradeFleet(owner, line, owner._catalog.paxCargo);
  local olds = [];
  foreach (v in fleet.planes) {
    if (AIVehicle.GetEngineType(v) != engine) olds.append(v);
  }
  // Every plane flies the model: the purchase ends the work (OpexAirUpgradeRefresh).
  if (olds.len() == 0) OpexAirUpgradeBuyBeforeInPlace(owner, line);
  else if (AIR_UPGRADE_LEAVE) OpexAirUpgradeLeave(owner, line, olds.len(), "limit");
  else OpexAirUpgradeArm(owner, line, olds);
}

// At the limit the same aircraft may keep flying after the airport changes.
// Neither its cached flight time nor the unfinished delay sample describes
// the new route. Resolve shared lines before Relink moves their anchors.
function OpexAirUpgradeRelinkInPlace(owner, lines)
{
  if (lines == owner._lines) {
    local touched = OpexAirUpgradeTouched(lines, AIR_UPGRADE.ticket);
    local samples = OPEX_AIR_THROUGHPUT_LINE_STATE;
    local flights = OPEX_AIR_THROUGHPUT_VEH_STATE;
    for (local i = 0; i < touched.len(); i++) {
      local line = touched[i];
      if (!("mode" in line) || line.mode != "air" || !("lineId" in line)) continue;
      if (line.lineId in samples) delete samples[line.lineId];
      if (!("vehicles" in line) || line.vehicles == null) continue;
      for (local j = 0; j < line.vehicles.len(); j++) {
        local v = line.vehicles[j];
        if (v in flights && flights[v].lineId == line.lineId) delete flights[v];
      }
    }
  }
  OpexAirUpgradeRelinkBeforeInPlace(owner, lines);
}

// AIR_UPGRADE_LEAVE (bit 32) is set by OpexLoadAirUpgradeInPlace once this file is loaded.
if (!("OpexAirUpgradeBuyBeforeInPlace" in this)) {
  ::OpexAirUpgradeRelinkBeforeInPlace <- OpexAirUpgradeRelink;
  ::OpexAirUpgradeRelink = OpexAirUpgradeRelinkInPlace;
  ::OpexAirUpgradeBuyBeforeInPlace <- OpexAirUpgradeBuy;
  ::OpexAirUpgradeWorkBeforeInPlace <- OpexAirUpgradeWork;
  ::OpexAirUpgradeWork = OpexAirUpgradeWorkInPlace;
  ::OpexAirUpgradeChoose = OpexAirUpgradeChooseInPlace;
  ::OpexAirUpgradeBuy = OpexAirUpgradeBuyInPlace;
  AIR_UPGRADE.resumeInPlace <- true;
}
