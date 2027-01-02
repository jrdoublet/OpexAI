// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded after all ordinary wrappers, only for the Custom menu.

require("pax_link_orders.nut");
OPEX_PAX_LINK <- { custom = true, dormant = true, cargo = OpexCatchmentFindCargo(AICargo.CC_PASSENGERS),
    orders = OpexPaxLinkOrderState(), queue = [], flight = null, opening = null };

function OpexPaxLinkActive()
{
  return OPEX_PAX_LINK.custom && OPEX_PAX_LINK.cargo != null
      && AICargo.GetDistributionType(OPEX_PAX_LINK.cargo) != AICargo.DT_MANUAL;
}

function OpexPaxLinkLogFleet(line, fields)
{
  foreach (hub in OPEX_PAX_LINK.orders.hubs) {
    foreach (side in hub.sides) {
      if (side.id != line.lineId || hub.sides.len() < 2) continue;
      local peer = hub.sides[0] == side ? hub.sides[1] : hub.sides[0];
      OpexDecide("PAX_LINK", "phase=fleet a=" + side.other + " h=" + hub.station
          + " b=" + peer.other + " line=" + side.id + " " + fields);
      return;
    }
  }
  OpexDecide("PAX_LINK", "phase=fleet a=" + OpexLineStationId(line, "A") + " h=-1 b="
      + OpexLineStationId(line, "B") + " line=" + line.lineId + " " + fields);
}

OPEX_PAX_LINK.hasHub <- "OpexHubRoom" in this;
require("pax_link_fleet.nut");

// Recheck a suspended search immediately before the hub builder spends.
function OpexPaxLinkExecute(catalog, budget, c, plan)
{
  if ("linkSource" in c && !OpexPaxLinkActive())
    return { ok = false, reason = "STALE", iterations = plan.iterations, opcodes = plan.opcodes,
        actualCost = 0, error = 0 };
  return OpexPaxLinkBaseExecute.bindenv(this)(catalog, budget, c, plan);
}

if ("OpexExecuteRailPlanHub" in this) {
  ::OpexPaxLinkBaseExecute <- OpexExecuteRailPlanHub;
  ::OpexExecuteRailPlanHub = OpexPaxLinkExecute;
}

// Three stations, monthly flows. Approximate destination shares by supply.
// Passengers left behind earn nothing, even on the first leg.
function OpexPaxLinkDelta(a, h, b, sa, sb, ah, hb, ab)
{
  if (a <= 0 || b <= 0) return 0;
  local up = a < sa ? a : sa, down = b < sb ? b : sb;
  local before = (up + (h < sa ? h : sa)) * ah;
  local toB = h * b / (a + b);
  local toA = h - toB;
  local thruB = ab > 0 ? up * b / (h + b) : 0;
  local thruA = ab > 0 ? down * a / (h + a) : 0;
  local fB = toB + thruB > sb ? sb / (toB + thruB) : 1.0;
  local fA = toA + thruA > sa ? sa / (toA + thruA) : 1.0;
  return (up - thruB) * ah + fB * (toB * hb + thruB * ab)
      + (down - thruA) * hb + fA * (toA * ah + thruA * ab) - before;
}

function OpexPaxLinkQuote(c, end, production, discount)
{
  local cargo = c.cargo;
  local hb = OpexCargoIncomeUnit(cargo, c.distance, OpexCeilDiv(c.oneWayDays, 1));
  local ab = OpexPaxLinkContinues(cargo, end.a, end.location, c.dst, end.days, c.oneWayDays)
      ? OpexCargoIncomeUnit(cargo, AIMap.DistanceManhattan(end.a, c.dst), OpexCeilDiv(end.days + c.oneWayDays, 1)) : 0;
  // B has no rating yet. Use the headway estimate of the new service.
  local b = production * c.stationRating / 100.0;
  local gain = OpexPaxLinkDelta(end.offer, end.hub, b, end.seats, c.monthlyCapacity / 2.0, end.fare, hb, ab);
  local revenue = (gain * AIR_MAIL_MONTHS_PER_YEAR).tointeger();
  if ("revenue2" in c) revenue += c.revenue2;
  local p = OpexProjectFromCandidate(c);
  if (p == null) return null;
  // Keep the train's own forecast for the builder. Rank the marginal company profit.
  p.profitAnnual = revenue - c.runningAnnual - c.amortAnnual;
  p.revenueAnnual = revenue;
  if (p.profitAnnual <= 0) return null;
  OpexEstimAttachProjectComponents(p, revenue, c.runningAnnual, c.amortAnnual);
  local profit = OpexProjectFundProfit(p);
  if (profit <= 0) return null;
  local wait = end.planned ? OpexPaxLinkDelay(OPEX_PAX_LINK.orders) : 0;
  // With an old plan only B can load immediately. Capitalise H's half of revenue.
  local loss = (revenue * wait / (2.0 * OpexRailServiceRatingYearDays(AIDate.GetCurrentDate()))).tointeger();
  local finance = OpexProjectFinanceCapital(p);
  local scoreCost = OpexEstimRailScoreCapital(p, finance) + loss;
  p.linkPrice <- finance + loss;
  p.linkDelay <- wait;
  p.linkFrom <- end.other;
  p.fundScore <- OpexProjectScore(profit, scoreCost > discount ? scoreCost : discount);
  return p;
}

function OpexPaxLinkEnd(line, which, lines, air, share, live)
{
  local first = which == "A";
  local h = first ? line.originA : line.originB, a = first ? line.originB : line.originA;
  local station = OpexLineStationId(line, which);
  local other = OpexLineStationId(line, first ? "B" : "A");
  local service = OpexOriginService(lines, h);
  if (h in air || service == null || service.blocked || service.stationId != station) return null;
  // Do not debit a third line as though H still supplied just one.
  foreach (hub in OPEX_PAX_LINK.orders.hubs) if (hub.station == station || hub.station == other) return null;
  service.line = line;
  service.lineEnd = which;
  local cargo = line.cargo;
  if (OpexHubCheck(service, cargo) != null) return null;
  local town = AITile.GetClosestTown(h);
  local supply = AITown.GetLastMonthProduction(town, cargo) * share / 100.0;
  local offer = AITown.GetLastMonthProduction(AITile.GetClosestTown(a), cargo) * share / 100.0;
  local rating = AIStation.GetCargoRating(station, cargo);
  local waiting = AIStation.GetCargoWaiting(station, cargo);
  local days = OpexRailServiceRatingOneWayDays(line);
  if (rating <= 0 || waiting < 0 || days <= 0 || supply <= 0) return null;
  local current = live * OpexEstimDaysPerMonth() / OpexRailServiceRatingCycleDays(line);
  local hub = supply * rating / 100.0;
  // Stock is available once, not every month of the forecast year.
  local limit = current + waiting.tofloat() / AIR_MAIL_MONTHS_PER_YEAR;
  if (hub > limit) hub = limit;
  return { service = service, town = town, a = AIStation.GetLocation(other), location = AIStation.GetLocation(station), h = h, days = days, other = other,
      seats = current, supply = supply, hub = hub,
      offer = offer * AIStation.GetCargoRating(other, cargo) / 100.0,
      fare = OpexCargoIncomeUnit(cargo, line.distance, OpexCeilDiv(days, 1)),
      planned = AIStation.GetCargoPlanned(station, cargo) > 0 };
}

function OpexPaxLinkSearch(owner, source)
{
  local catalog = owner._catalog, lines = owner._lines, cargo = source.cargo;
  local live = OpexEndBLineVehicleIds(source, OpexLineStationId(source, "A"));
  if (live.len() == 0) return null;
  local capacity = 0;
  foreach (v in live) capacity += AIVehicle.GetCapacity(v, cargo);
  if (capacity <= 0) return null;
  local line = source;
  local share = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  local air = {}, bounds = OpexCatalogBounds(catalog);
  foreach (l in lines) if (("mode" in l) && l.mode == "air" && !(("scrapping" in l) && l.scrapping)) {
    air.rawset(l.originA, true);
    air.rawset(l.originB, true);
  }
  local available = OpexAvailableCapital();
  // A fresh index over the live lines, never the long-running EB14 snapshot.
  local batch = OpexRailBatch({ lines = lines });
  local stats = OpexRailCandidateStats(), best = null, cruise = {};
  local discount = OpexComputeDiscountFactor().K_dec;
  local mail = RAIL_PAX_WITH_MAIL && catalog.mailCargo >= 0 && (catalog.mailCargo in catalog.wagonByCargo);
  foreach (which in ["A", "B"]) {
    local end = OpexPaxLinkEnd(line, which, lines, air, share, capacity);
    if (DECISION_LOG) OpexDecide("PAX_LINK", "phase=search line=" + line.lineId
        + " a=" + OpexLineStationId(line, which == "A" ? "B" : "A")
        + " h=" + OpexLineStationId(line, which) + " b=-1 ready=" + (end != null));
    if (end == null) continue;
    foreach (town in catalog.towns) {
      local dst = town.tile;
      if (dst in air || !OpexRailPaxPairInBand(bounds, AIMap.DistanceManhattan(end.h, dst), PAX_BAND_ALL)) continue;
      local nearby = OpexRailBatchLines(batch, lines, dst);
      if (OpexOriginService(nearby, dst) != null) continue;
      local key = OpexAbandonedPairKey({ kind = "pax", cargo = cargo, src = end.h, dst = dst });
      if (owner._abandonedPairs != null && key in owner._abandonedPairs) continue;
      local rival = !OpexOriginServed(nearby, dst, true);
      local b = OpexHubProduction(town, cargo, null, rival, null, true) * share / 100.0;
      if (b <= 0) continue;
      local secondary = mail ? { cargo = catalog.mailCargo, monthly = (OpexHubProduction(town,
          catalog.mailCargo, null, rival, null, false) * share / 100).tointeger() } : null;
      local c = OpexMakeCandidate(catalog, "pax", cargo, end.h, dst, (end.supply + b).tointeger(),
          true, stats, false, null, cruise, secondary);
      if (c == null || OpexHubRoom(catalog, c, end.service) != null) continue;
      c.srcTown <- end.town;
      c.dstTown <- town.id;
      c.joinPlatform <- end.service.platform;
      c.joinStationId <- end.service.stationId;
      c.joinEnd <- "A";
      local p = OpexPaxLinkQuote(c, end, b, discount);
      if (p != null && OpexProjectFinanceCapital(p) <= available && (best == null || p.fundScore > best.fundScore)) best = p;
    }
  }
  return best;
}

// A station acquires its rating on first service. Keep just the line id
// across that wait, not a town list, quote or platform from an old pass.
function OpexPaxLinkNext(owner)
{
  local queue = OPEX_PAX_LINK.queue;
  if (!queue.len() || owner._railSearch != null || !OPEX_PAX_LINK.hasHub || owner._catalog == null
      || owner._projects == null || !MODE_RAIL || !OpexPaxLinkActive()) return null;
  // _floorProjects would otherwise replace a stale list after insertion.
  OpexEnsureSelection(owner);
  if (owner._projects.best == null) return null;
  local index = {};
  foreach (l in owner._lines) if (OpexPaxLinkRail(l)) index.rawset(l.lineId, l);
  for (local i = 0; i < queue.len(); ) {
    local id = queue[i];
    if (!(id in index)) { queue.remove(i); continue; }
    local line = index[id];
    local a = OpexLineStationId(line, "A"), b = OpexLineStationId(line, "B");
    if (a < 0 || b < 0) { queue.remove(i); continue; }
    if (!AIStation.HasCargoRating(a, line.cargo) || !AIStation.HasCargoRating(b, line.cargo)) { i++; continue; }
    local p = OpexPaxLinkSearch(owner, line);
    if (p != null) {
      p.payload.linkSource <- id;
      OPEX_PAX_LINK.flight = id;
    }
    queue.remove(i);
    return p;
  }
  return null;
}

function OpexPaxLinkInsert(best, p, purse)
{
  // Single policy choice. Otherwise compete at the normal calibrated rank.
  local priority = purse != null && purse >= p.linkPrice;
  if (priority) best.insert(0, p);
  else OpexProjectInsertDefensive(best, p, "fundScore", best.len() + 1, true);
  if (DECISION_LOG) OpexDecide("PAX_LINK", "phase=choice a=" + p.linkFrom + " h=" + p.payload.joinStationId
      + " b=-1 town=" + p.payload.dstTown + " price=" + p.linkPrice + " wait=" + p.linkDelay
      + " profit=" + p.profitAnnual + " score=" + p.fundScore + " priority=" + priority);
}

function OpexPaxLinkRemove(best, p)
{
  if (best == null) return;
  foreach (i, item in best) if (item == p) { best.remove(i); return; }
}

function OpexPaxLinkPass(year)
{
  if (!OpexPaxLinkActive()) return this._paxLinkPass(year);
  if (this._railSearch == null) OPEX_PAX_LINK.flight = null;
  local p = OpexPaxLinkNext(this);
  if (p == null) return this._paxLinkPass(year);
  local best = this._projects.best;
  local purse = OPEX_PAX_LINK.hasPurse ? OpexIdlePurse(this) : null;
  local built = false;
  try {
    OpexPaxLinkInsert(best, p, purse);
    built = this._paxLinkPass(year);
  } catch (error) {
    OpexPaxLinkRemove(best, p);
    OPEX_PAX_LINK.flight = null;
    throw error;
  }
  OpexPaxLinkRemove(best, p);
  if (this._railSearch == null || !("candidate" in this._railSearch)
      || this._railSearch.candidate != p.payload) OPEX_PAX_LINK.flight = null;
  return built;
}

// This one-pass quote was made against today's lines outside the EB14 pool.
function OpexPaxLinkDefer(owner, p)
{
  if (p != null && "linkPrice" in p) return false;
  return OpexPaxLinkBaseDefer(owner, p);
}

// The ordinary recorder may suspend after appending the line, while
// building its feeder stops. Reconcile this small receipt on a fresh VM.
function OpexPaxLinkFinish(owner)
{
  local opening = OPEX_PAX_LINK.opening;
  if (opening == null) return;
  // The recorder can suspend while building the feeder stops.
  if (!OpexPaxLinkActive()) {
    OPEX_PAX_LINK.opening = null;
    return;
  }
  foreach (line in owner._lines) {
    if (!OpexPaxLinkRail(line) || line.lineId != opening.id) continue;
    OPEX_PAX_LINK.flight = null;
    if (opening.queued) {
      // ShareOrders or SetOrderFlags suspended after both observations.
      // Retry the pending commands, never record another pair of dates.
      OpexPaxLinkReview(OPEX_PAX_LINK.orders, owner._lines);
      break;
    }
    OPEX_PAX_LINK.queue.append(line.lineId);
    opening.queued = true;
    OpexPaxLinkOpened(OPEX_PAX_LINK.orders, owner._lines, line, opening.hub);
    break;
  }
  OPEX_PAX_LINK.opening = null;
}

function OpexPaxLinkRecord(c, result, pos, year, plan = null)
{
  if (!OpexPaxLinkActive() || !OPEX_PAX_LINK.hasHub)
    return this._paxLinkRecord(c, result, pos, year, plan);
  if (result.ok && c.kind == "pax" && c.cargo == OPEX_PAX_LINK.cargo) {
    OPEX_PAX_LINK.dormant = false;
    OPEX_PAX_LINK.opening = { id = this._nextLineId, queued = false,
        hub = OpexHubJoined(c) ? c.joinStationId : -1 };
  }
  local built = this._paxLinkRecord(c, result, pos, year, plan);
  if ("linkSource" in c) {
    OPEX_PAX_LINK.flight = null;
    if (built && OPEX_PAX_LINK.hasPurse) OpexIdleSpent(result.actualCost);
  }
  OpexPaxLinkFinish(this);
  return built;
}

function OpexPaxLinkReconcile()
{
  this._paxLinkReconcile();
  if (!OPEX_PAX_LINK.custom) return;
  if (!OpexPaxLinkActive()) {
    OpexPaxLinkCleanup(this);
    return;
  }
  OpexPaxLinkFinish(this);
  // The engine cannot save the suspended rail pathfinder.
  if (OPEX_PAX_LINK.flight != null) {
    OPEX_PAX_LINK.queue.insert(0, OPEX_PAX_LINK.flight);
    OPEX_PAX_LINK.flight = null;
  }
}

// One final review after switching off, retried only for a stale plan
// or a failed command. Keep the hub list for a possible return to auto.
function OpexPaxLinkCleanup(owner)
{
  local st = OPEX_PAX_LINK;
  st.orders.shares.clear();
  st.orders.pending.clear();
  st.queue.clear();
  st.opening = null;
  st.flight = null;
  OpexPaxLinkReview(st.orders, owner._lines);
  foreach (hub in st.orders.hubs) if (!hub.manual || !("restored" in hub) || !hub.restored) return;
  st.dormant = true;
}

function OpexPaxLinkMonth(year)
{
  local result = this._paxLinkMonth(year);
  if (OpexPaxLinkActive()) {
    OPEX_PAX_LINK.dormant = false;
    OpexPaxLinkReview(OPEX_PAX_LINK.orders, this._lines);
  } else if (!OPEX_PAX_LINK.dormant) OpexPaxLinkCleanup(this);
  return result;
}

function OpexPaxLinkSave()
{
  local data = this._paxLinkSave();
  if (!OPEX_PAX_LINK.custom || (!OpexPaxLinkActive() && OPEX_PAX_LINK.orders.hubs.len() == 0)) return data;
  data.level = 3;
  data.paxLink <- { orders = OPEX_PAX_LINK.orders, queue = OPEX_PAX_LINK.queue,
      flight = OPEX_PAX_LINK.flight, opening = OPEX_PAX_LINK.opening };
  return data;
}

function OpexPaxLinkLoad(version, data)
{
  this._paxLinkLoad(version, data);
  OPEX_PAX_LINK.custom = typeof data != "table" || !("level" in data) || data.level == 3;
  if (!OPEX_PAX_LINK.custom || typeof data != "table" || !("paxLink" in data)) return;
  OPEX_PAX_LINK.dormant = false;
  local state = data.paxLink;
  if (typeof state != "table" || !("orders" in state) || !("queue" in state)
      || typeof state.queue != "array" || !OpexPaxLinkOrderStateValid(state.orders)) return;
  OPEX_PAX_LINK.orders = state.orders;
  OPEX_PAX_LINK.queue = state.queue;
  if ("flight" in state) OPEX_PAX_LINK.flight = state.flight;
  if ("opening" in state) OPEX_PAX_LINK.opening = state.opening;
}

OPEX_PAX_LINK.hasPurse <- "OpexIdlePurse" in this;
OpexPaxLinkBaseDefer <- OpexAsyncDeferUnpublishedRail;
::OpexAsyncDeferUnpublishedRail = OpexPaxLinkDefer;
OpexAI._paxLinkPass <- OpexAI._tryBuildProjects;
OpexAI._tryBuildProjects <- OpexPaxLinkPass;
OpexAI._paxLinkRecord <- OpexAI._recordRailAttempt;
OpexAI._recordRailAttempt <- OpexPaxLinkRecord;
OpexAI._paxLinkMonth <- OpexAI._tryRepayLoan;
OpexAI._tryRepayLoan <- OpexPaxLinkMonth;
OpexAI._paxLinkSave <- OpexAI.Save;
OpexAI.Save <- OpexPaxLinkSave;
OpexAI._paxLinkLoad <- OpexAI.Load;
OpexAI.Load <- OpexPaxLinkLoad;
OpexAI._paxLinkReconcile <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexPaxLinkReconcile;
