// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
require("operating_month.nut");

/* Wrap both executors before hub, site repair and arbitration
 * capture them. Only the successful result carries the bridge inventory. */
BRIDGE_RENEW <- { single = OpexExecuteRailPlan, dual = OpexRailExecuteDoublePlan,
                  invalidate = OpexSaveProjectionInvalidate, remaining = -1,
                  accumulate = OpexRealizationAccumulateLine, report = null,
                  reserve = null, reserveMonth = null,
                  speeds = {}, speedsTypes = null };

function OpexBridgeRenewCollect(out, tiles)
{
  if (tiles == null) return;
  for (local i = 1; i < tiles.len(); i++) {
    local a = tiles[i - 1];
    local b = tiles[i];
    if (AIMap.DistanceManhattan(a, b) > 1 && AIBridge.IsBridgeTile(a)
        && AIBridge.GetOtherBridgeEnd(a) == b && AITile.HasTransportType(a, AITile.TRANSPORT_RAIL))
      out.append({ start = a, end = b, vtype = AIVehicle.VT_RAIL, railType = AIRail.GetRailType(a) });
  }
}

function OpexExecuteRailPlanBridges(catalog, budget, c, plan)
{
  return OpexBridgeRenewAfter(plan, BRIDGE_RENEW.single(catalog, budget, c, plan));
}

function OpexRailExecuteDoublePlanBridges(catalog, budget, c, plan)
{
  return OpexBridgeRenewAfter(plan, BRIDGE_RENEW.dual(catalog, budget, c, plan));
}

function OpexBridgeRenewAfter(plan, result)
{
  if (result.ok) {
    local inventory = [];
    if ("tiles" in plan) OpexBridgeRenewCollect(inventory, plan.tiles);
    if ("doubleTrack" in result && result.doubleTrack == 1 && "tiles2" in plan)
      OpexBridgeRenewCollect(inventory, plan.tiles2);
    result.bridges <- inventory;
  }
  return result;
}

/* Locomotive replacement (including replaced_profit) invalidates the projection after swapping
 * IDs, before selling the old engine. No hook on the per-tick replacement path. */
function OpexSaveProjectionInvalidateBridges(owner, line = null)
{
  BRIDGE_RENEW.invalidate(owner, line);
  // Reconciliation precedes queue restoration. The initial scan sees its final state.
  if (BRIDGE_RENEW.remaining >= 0 && owner != null && line != null) OpexBridgeRenewChanged(owner, line);
}

function OpexBridgeRenewSaveQueue(queue)
{
  if (queue == null) return [];
  // Save can interrupt a retry after append and before the cursor advances.
  // Only that handover has the same object at both ends of the live suffix.
  if (queue.len() > 1 && queue[0] == queue.top()) queue = queue.slice(1);
  local out = [];
  foreach (item in queue) {
    if (item == null || !("bridge" in item) || item.bridge == null) continue;
    local b = item.bridge;
    out.append({
      lineId = ("lineId" in item) ? item.lineId : -1,
      retryDate = ("retryDate" in item) ? item.retryDate : 0,
      start = b.start,
      end = b.end,
      vtype = b.vtype,
      railType = ("railType" in b) ? b.railType : -1
    });
  }
  return out;
}

function OpexBridgeRenewLoadQueue(data, lines)
{
  if (data == null || data.len() == 0) return [];
  local out = [];
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local live = {};
  if (lines != null) foreach (slot, line in lines) {
    if (line != null && "lineId" in line) live.rawset(line.lineId, slot);
  }
  foreach (item in data) {
    if (item == null || !("start" in item) || !("end" in item)) continue;
    if (!AIBridge.IsBridgeTile(item.start) || AIBridge.GetOtherBridgeEnd(item.start) != item.end) continue;
    if (AITile.GetOwner(item.start) != self) continue;
    if (!(item.lineId in live)) continue;
    local slot = live[item.lineId];
    local line = lines[slot];
    out.append({
      bridge = { start = item.start, end = item.end, vtype = item.vtype, railType = item.railType },
      line = line, slot = slot,
      lineId = item.lineId,
      retryDate = ("retryDate" in item) ? item.retryDate : 0
    });
  }
  return out;
}

/* lastProfit is the line report, including replaced vehicles when tracked.
 * cumulativeRealizedProfit is normalised and amortised. Keep raw full-year sums instead,
 * on the first inventory entry shared with the projected save. */
function OpexRealizationAccumulateLineBridges(line, report, profit, count, sums)
{
  BRIDGE_RENEW.accumulate(line, report, profit, count, sums);
  if (!OpexBridgeRenewActive(line) || count <= 0 || profit == null) return;
  local first = line.bridges[0];
  if ("profitReport" in first && first.profitReport >= report) return;
  if ("buildDate" in line && line.buildDate != null) {
    if (line.buildDate > AIDate.GetDate(report - 1, 1, 1)) return;
  } else if (!("year" in line) || line.year == null || line.year >= report - 1) return;
  first.profitSum <- ("profitSum" in first ? first.profitSum : 0) + profit;
  first.profitYears <- ("profitYears" in first ? first.profitYears : 0) + 1;
  first.profitReport <- report;
}

function OpexBridgeRenewLineProfit(line, report)
{
  local first = line.bridges[0];
  if (!("profitReport" in first) || first.profitReport != report) return null;
  local date = AIDate.GetCurrentDate();
  local start = AIDate.GetDate(first.profitReport - 1, 1, 1);
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || !OpexIdentityMatches(line, v)) continue;
    if (date - AIVehicle.GetAge(v) <= start) return first.profitSum.tofloat() / first.profitYears;
  }
  return null;
}

function OpexBridgeRenewLineMaxSpeed(line)
{
  local fastest = 0;
  local limits = OpexLocoReplaceWagonSpeedLimit();
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || !OpexIdentityMatches(line, v)) continue;
    local speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v));
    if (limits) {
      local count = AIVehicle.GetNumWagons(v);
      for (local i = 1; i < count; i++) {
        local limit = AIEngine.GetMaxSpeed(AIVehicle.GetWagonEngineType(v, i));
        if (limit > 0 && limit < speed) speed = limit;
      }
    }
    if (speed > fastest) fastest = speed;
  }
  return fastest;
}

function OpexBridgeRenewMeasureCost(vtype, newBridgeType, start, end)
{
  local account = AIAccounting();
  {
    local testMode = AITestMode();
    if (!AIBridge.BuildBridge(vtype, newBridgeType, start, end))
      return AIError.GetLastError() == AIError.ERR_VEHICLE_IN_THE_WAY ? null : -1;
  }
  return account.GetCosts();
}

function OpexBridgeRenewActive(line)
{
  return line != null && "mode" in line && line.mode == "rail" && "lineId" in line
      && !("scrapping" in line && line.scrapping) && "vehicles" in line && line.vehicles != null
      && "bridges" in line && line.bridges != null && line.bridges.len() > 0;
}

/* Speed of the fastest model the game offers for this length, 0 if none.
 * Kept until the monthly count of models changes. */
function OpexBridgeRenewBestSpeed(owner, length)
{
  if (BRIDGE_RENEW.speedsTypes != owner._knownBridgeCount) {
    BRIDGE_RENEW.speeds = {};
    BRIDGE_RENEW.speedsTypes = owner._knownBridgeCount;
  }
  if (length in BRIDGE_RENEW.speeds) return BRIDGE_RENEW.speeds[length];
  local bridges = AIBridgeList_Length(length);
  local speed = 0;
  if (!bridges.IsEmpty()) {
    OpexBridgeSortBySpeed(bridges);
    speed = AIBridge.GetMaxSpeed(bridges.Begin());
  }
  BRIDGE_RENEW.speeds[length] <- speed;
  return speed;
}

/* Does this bridge slow trains of this speed while the game offers a faster model?
 * A visit takes a whole pass of the main loop: a bridge that cannot improve must not
 * ask for one. */
function OpexBridgeRenewUseful(owner, b, speed)
{
  if (!AIBridge.IsBridgeTile(b.start)) return false;
  local old = AIBridge.GetMaxSpeed(AIBridge.GetBridgeType(b.start));
  return old < speed && OpexBridgeRenewBestSpeed(owner, AIMap.DistanceManhattan(b.start, b.end) + 1) > old;
}

// Does this line have a bridge worth a visit?
function OpexBridgeRenewSlow(owner, line)
{
  if (!OpexBridgeRenewActive(line)) return false;
  local speed = OpexBridgeRenewLineMaxSpeed(line);
  foreach (b in line.bridges) if (OpexBridgeRenewUseful(owner, b, speed)) return true;
  return false;
}

/* The inventory is part of the projected line. Cache only integers.
 * An invalidation with unchanged speed, inventory and catalogue costs no visit. */
function OpexBridgeRenewChanged(owner, line, slot = -1)
{
  if (!OpexBridgeRenewActive(line)) return;
  local first = line.bridges[0];
  if (slot >= 0) first.slot <- slot;
  else slot = "slot" in first ? first.slot : owner._lines.len() - 1;
  local speed = OpexBridgeRenewLineMaxSpeed(line);
  local types = owner._knownBridgeCount;
  if (("deferred" in first) && first.deferred != owner._lastReportYear) {
    delete first.deferred;
  } else if ("checkedSpeed" in first && first.checkedSpeed == speed
      && first.checkedTypes == types && first.checkedSize == line.bridges.len()) return;
  local added = false;
  foreach (b in line.bridges) {
    if (!OpexBridgeRenewUseful(owner, b, speed)) continue;
    if (owner._bridgeReviewQueue == null) owner._bridgeReviewQueue = [];
    owner._bridgeReviewQueue.append({ line = line, lineId = line.lineId, bridge = b, retryDate = 0, slot = slot });
    added = true;
  }
  if (added) owner._enqueueReactive("renew_bridge", "renew_bridge", null);
  first.checkedTypes <- types;
  first.checkedSize <- line.bridges.len();
  first.checkedSpeed <- speed;
}

function OpexAI::_bridgeRenewScanTypes()
{
  if (BRIDGE_RENEW_MODE == 0) return;
  local date = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  // A new line report wakes deferred visits even with an unchanged catalogue.
  if (BRIDGE_RENEW.report != this._lastReportYear) {
    BRIDGE_RENEW.report = this._lastReportYear;
    BRIDGE_RENEW.reserve = null;
    BRIDGE_RENEW.remaining = this._lines.len();
  }
  if (this._lastBridgeReviewMonth != ym) {
    this._lastBridgeReviewMonth = ym;
    BRIDGE_RENEW.reserve = null;
    local count = AIBridgeList().Count();
    // The full save can interrupt a dispatch after pop and before re-enqueue.
    if (count != this._knownBridgeCount || BRIDGE_RENEW.remaining < 0) {
      this._knownBridgeCount = count;
      BRIDGE_RENEW.remaining = this._lines.len();
    }
    if (this._bridgeReviewQueue != null && this._bridgeQueueIndex < this._bridgeReviewQueue.len())
      this._enqueueReactive("renew_bridge", "renew_bridge", null);
  }
  // Descending order tolerates line removal. New lines notify directly.
  /* Stop at each line with a bridge worth a visit, not at every line. A large company gets about a hundred
   * passes in most years for 300 to 675 lines, and each report starts again from the newest one: at one
   * line per pass, the old lines were never seen. */
  while (BRIDGE_RENEW.remaining > 0 && (this._bridgeReviewQueue == null || this._bridgeReviewQueue.len() == 0)) {
    local slot = --BRIDGE_RENEW.remaining;
    if (slot < this._lines.len() && OpexBridgeRenewSlow(this, this._lines[slot]))
      OpexBridgeRenewChanged(this, this._lines[slot], slot);
  }
  if (this._bridgeReviewQueue != null && this._bridgeQueueIndex < this._bridgeReviewQueue.len()) {
    local head = this._bridgeReviewQueue[this._bridgeQueueIndex];
    if (head.retryDate > 0 && date >= head.retryDate)
      this._enqueueReactive("renew_bridge", "renew_bridge", null);
  } else if (BRIDGE_RENEW.remaining == 0) BRIDGE_RENEW.reserve = null;
}

function OpexAI::_bridgeRenewStepQueue()
{
  if (BRIDGE_RENEW_MODE == 0) return true;
  if (this._bridgeReviewQueue == null || this._bridgeQueueIndex >= this._bridgeReviewQueue.len()) return true;
  local item = this._bridgeReviewQueue[this._bridgeQueueIndex];
  if (item.retryDate > 0 && AIDate.GetCurrentDate() < item.retryDate) return true;
  // Save can interrupt BuildBridge. Advance only after the outcome is known.
  local occupied = this._bridgeRenewEvalAndBuild(item);
  if (occupied == "shift") {
    this._enqueueReactive("renew_bridge", "renew_bridge", null);
    return true;
  }
  if (occupied && item.retryDate == 0) {
    // One further attempt, no earlier than the next game day.
    item.retryDate = AIDate.GetCurrentDate() + 1;
    this._bridgeReviewQueue.append(item);
  } else if (occupied) {
    // End this pair. Only a later independent line notification or scan
    // can start another pair, even if the speed is still the same.
    local first = item.line.bridges[0];
    if ("checkedSpeed" in first) delete first.checkedSpeed;
  }
  this._bridgeQueueIndex++;
  if (this._bridgeQueueIndex < this._bridgeReviewQueue.len()) {
    this._enqueueReactive("renew_bridge", "renew_bridge", null);
  } else {
    this._bridgeReviewQueue = [];
    this._bridgeQueueIndex = 0;
    if (BRIDGE_RENEW.remaining == 0) BRIDGE_RENEW.reserve = null;
  }
  return true;
}

function OpexAI::_bridgeRenewEvalAndBuild(item)
{
  if (item == null || !("bridge" in item) || item.bridge == null || !("line" in item) || item.line == null) return;
  local b = item.bridge;
  local line = item.line;
  local lineId = item.lineId;
  local start = b.start;
  local end = b.end;
  local vtype = b.vtype;

  if (vtype != AIVehicle.VT_RAIL || !OpexBridgeRenewActive(line) || line.lineId != lineId) return;
  // Lines only append or shift left after removal. Repair one slot per pass.
  local first = line.bridges[0];
  if ("slot" in first && first.slot < item.slot && this._lines.len() > first.slot
      && this._lines[first.slot] == line) item.slot = first.slot;
  if (item.slot >= this._lines.len()) item.slot = this._lines.len() - 1;
  if (item.slot < 0) return;
  if (this._lines[item.slot] != line) {
    item.slot--;
    if (item.slot >= 0) return "shift";
    return;
  }
  first.slot <- item.slot;
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  if (!AIBridge.IsBridgeTile(start) || AIBridge.GetOtherBridgeEnd(start) != end || AITile.GetOwner(start) != self) return;

  if (!AITile.HasTransportType(start, AITile.TRANSPORT_RAIL)) return;
  local bridgeRailType = AIRail.GetRailType(start);
  if (!AIRail.IsRailTypeAvailable(bridgeRailType)) return;
  local oldBridgeType = AIBridge.GetBridgeType(start);
  local oldSpeed = AIBridge.GetMaxSpeed(oldBridgeType);
  if (oldSpeed <= 0) return;
  local maxVehSpeed = OpexBridgeRenewLineMaxSpeed(line);
  local railSpeed = AIRail.GetMaxSpeed(bridgeRailType);
  if (railSpeed > 0 && railSpeed < maxVehSpeed) maxVehSpeed = railSpeed;
  if (oldSpeed >= maxVehSpeed) return;

  local bridgeDist = AIMap.DistanceManhattan(start, end);
  local len = bridgeDist + 1;
  local bridges = AIBridgeList_Length(len);
  if (bridges.IsEmpty()) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=-1 new_speed=-1 cost=0 gain=0 decision=skip_speed");
    return;
  }
  OpexBridgeSortBySpeed(bridges);
  local bestBridgeType = bridges.Begin();
  local bestSpeed = AIBridge.GetMaxSpeed(bestBridgeType);

  if (bestSpeed <= oldSpeed) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=0 gain=0 decision=skip_speed");
    return;
  }

  local newSpeed = (bestSpeed < maxVehSpeed) ? bestSpeed : maxVehSpeed;
  local traversals = (("doubleTrack" in line) && line.doubleTrack == 1) ? 1 : 2;
  local oldDays = (traversals * bridgeDist).tofloat() / (0.036 * oldSpeed);
  local newDays = (traversals * bridgeDist).tofloat() / (0.036 * newSpeed);
  local savedDays = oldDays - newDays;

  local cycleDays = 0.0;
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    cycleDays = 2.0 * line.predOneWayDays;
  } else if (("distance" in line) && line.distance > 0 && maxVehSpeed > 0) {
    cycleDays = (2.0 * line.distance).tofloat() / (0.036 * maxVehSpeed);
  }
  if (cycleDays < 1.0) cycleDays = 1.0;

  local cycleFraction = savedDays / cycleDays;
  // A queued visit can straddle the report and precede the inventory scan.
  local revenue = OpexBridgeRenewLineProfit(line, this._lastReportYear);
  if (revenue == null || revenue <= 0) {
    first.deferred <- this._lastReportYear;
    return;
  }
  // Equal useful speeds above the train/track cap. Only the deck price
  // varies for the same span and track; quote the full replacement once.
  if (bestSpeed >= maxVehSpeed) {
    local bestPrice = AIBridge.GetPrice(bestBridgeType, len);
    for (local alt = bridges.Next(); !bridges.IsEnd(); alt = bridges.Next()) {
      local speed = AIBridge.GetMaxSpeed(alt);
      if (speed < maxVehSpeed) break;
      local price = AIBridge.GetPrice(alt, len);
      if (price < bestPrice) {
        bestPrice = price;
        bestBridgeType = alt;
        bestSpeed = speed;
      }
    }
  }
  // After Load there may be no previous type to restore.
  local currentRailType = AIRail.GetCurrentRailType();
  if (currentRailType != bridgeRailType) AIRail.SetCurrentRailType(bridgeRailType);
  local cost = OpexBridgeRenewMeasureCost(vtype, bestBridgeType, start, end);
  if (currentRailType != bridgeRailType && AIRail.IsRailTypeAvailable(currentRailType))
    AIRail.SetCurrentRailType(currentRailType);
  if (cost == null) return true;
  if (cost <= 0) return;

  // No departure-load average. Locomotive replacement observes only a lower bound on
  // deliveries. Realised profit already reflects trips with no delivery.
  foreach (vehicle in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle) || !OpexIdentityMatches(line, vehicle)) continue;
    revenue += AIVehicle.GetRunningCost(vehicle);
  }
  local mode = "rail";
  local project = OpexEstimVProject(mode, cycleFraction * revenue, 0, 0, cost,
      -1, null, line.distance);
  OpexEstimVLog("V259", lineId, project);
  local gain = project.deltaP;
  local estimViable = project.deltaP > 0 && project.score > 0;
  if (!estimViable) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=" + cost + " gain=" + gain + " decision=skip_unprofitable");
    return;
  }

  // A scan drains one queue per line. Share its reserve until the end
  // of the pass or the next calendar month, but always read cash again.
  local today = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(today) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(today);
  if (BRIDGE_RENEW.reserve == null || BRIDGE_RENEW.reserveMonth != month) {
    BRIDGE_RENEW.reserve = OpexOperatingMonthOutgoings();
    BRIDGE_RENEW.reserveMonth = month;
  }
  local reserve = BRIDGE_RENEW.reserve;
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (cash - cost < reserve) {
    first.deferred <- this._lastReportYear;
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=" + cost + " gain=" + gain + " decision=skip_cash");
    return;
  }

  if (currentRailType != bridgeRailType) AIRail.SetCurrentRailType(bridgeRailType);
  local built = AIBridge.BuildBridge(vtype, bestBridgeType, start, end);
  local occupied = !built && AIError.GetLastError() == AIError.ERR_VEHICLE_IN_THE_WAY;
  if (currentRailType != bridgeRailType && AIRail.IsRailTypeAvailable(currentRailType))
    AIRail.SetCurrentRailType(currentRailType);

  local decision = built ? "renew" : "failed";
  if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
    + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
    + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
    + " cost=" + cost + " gain=" + gain + " decision=" + decision);
  return occupied;
}

::OpexExecuteRailPlan = OpexExecuteRailPlanBridges;
::OpexRailExecuteDoublePlan = OpexRailExecuteDoublePlanBridges;
::OpexSaveProjectionInvalidate = OpexSaveProjectionInvalidateBridges;
::OpexRealizationAccumulateLine = OpexRealizationAccumulateLineBridges;
