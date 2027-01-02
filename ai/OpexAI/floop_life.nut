// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// The four-stop line lives outside _lines: a two-station repair, extension
// or fleet adoption must never see it. Its stable vehicle identity is the group.
function OpexFloopTaken(p)
{
  local s = FLOOP_STATE;
  if (s == null || !("row" in s) || s.row == null || !("phase" in s)
      || s.phase == "done" || s.phase == "failed" || s.phase == "ready"
      || p == null || !("src" in p)) return false;
  local active = "activeSides" in s ? s.activeSides : 3;
  return ((active & 1) && p.src == s.row.locations[0])
      || ((active & 2) && p.src == s.row.locations[2]);
}

function OpexFloopValid(p, lines, abandoned = null)
{
  return !OpexFloopTaken(p) && OpexValidBeforeFloop(p, lines, abandoned);
}

function OpexFloopValidIndexed(p, lines, abandoned, ctx)
{
  return !OpexFloopTaken(p) && OpexValidIndexedBeforeFloop(p, lines, abandoned, ctx);
}

function OpexFloopStations(into, lines)
{
  OpexStationsBeforeFloop(into, lines);
  local s = FLOOP_STATE;
  if (s == null || !("phase" in s) || s.phase != "live") return;
  foreach (stop in s.stops) OpexOrphanNoteStationTile(into, stop, "exit");
}

// Re-read the order list on each attempt: a save can split two deletions.
// GetOrderDestination returns the first station tile, not necessarily exit.
// DeleteOrder in order_cmd.cpp cancels loading at a deleted current order.
function OpexFloopDropClosed(s, v)
{
  local dead = s.activeSides == 1 ? 2 : 0;
  local mine = AIStation.GetStationID(s.stops[dead].exit);
  local plant = AIStation.GetStationID(s.stops[dead + 1].exit);
  for (local i = AIOrder.GetOrderCount(v) - 1; i >= 0; i--) {
    local tile = AIOrder.GetOrderDestination(v, i);
    if (tile == s.depot) continue;
    local id = AIStation.GetStationID(tile);
    if ((id == mine || id == plant) && !AIOrder.RemoveOrder(v, i)) return false;
  }
  return true;
}

// Change the scheduled service into a stop at this loop's own depot. Do
// not toggle SendVehicleToDepot on every visit while the train is en route.
function OpexFloopRetire(s, v)
{
  if (AIVehicle.IsStoppedInDepot(v)) return AIVehicle.SellVehicle(v);
  for (local i = 0; i < AIOrder.GetOrderCount(v); i++) {
    if (AIOrder.GetOrderDestination(v, i) != s.depot) continue;
    local flags = AIOrder.OF_STOP_IN_DEPOT | AIOrder.OF_NON_STOP_INTERMEDIATE;
    if (AIOrder.GetOrderFlags(v, i) != flags && !AIOrder.SetOrderFlags(v, i, flags)) return false;
    return AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) == i || AIOrder.SkipToOrder(v, i);
  }
  return false;
}

function OpexFloopAnnual(s, year)
{
  local profit = 0;
  local engines = {};
  foreach (v in s.trains) {
    profit += AIVehicle.GetProfitLastYear(v);
    engines[AIVehicle.GetEngineType(v)] <- true;
  }
  s.lastProfit <- profit;
  if ("lineId" in s && DEBUG_SIGNS && !OpexBenchSignsOnly())
    OpexSign(AIMap.GetTileIndex(1, 1), "OZ|" + s.lineId + "|" + year + "|" + profit);
  OpexFloopLog("year=" + (year - 1) + " profit=" + profit + " trains=" + s.trains.len()
      + " sides=" + s.activeSides);
  // The shared fleet has a single profit, not receipts per mine. Use the
  // ordinary consecutive loss threshold. Publish date and count together:
  // a save inside SetAutoReplace may replay this year's report.
  if (s.activeSides == 3 && (!("loss" in s) || s.loss.year != year)) {
    local prior = "loss" in s && s.loss.year == year - 1 ? s.loss.streak : 0;
    s.loss <- { year = year, streak = profit < 0 ? prior + 1 : 0 };
  }
  // Keep the existing full-year rule for a single surviving pair.
  if ((s.activeSides == 3 && s.loss.streak >= DEAD_STREAK_THRESHOLD)
      || ("splitYear" in s && year - 1 > s.splitYear && profit <= 0)) {
    s.activeSides = 0;
    OpexFloopLog("retire=loss");
  }
  if (!s.activeSides) return;
  local loco = OpexFloopLoco(s.row.railType, s.row.cargo);
  if (loco == null) return;
  foreach (old, _ in engines) {
    if (old == loco.id || AIGroup.GetEngineReplacement(s.group, old) == loco.id) continue;
    local ok = AIGroup.SetAutoReplace(s.group, old, loco.id);
    OpexFloopLog((ok ? "renew=" : "fail=renew old=") + old + " new=" + loco.id);
  }
}

function OpexFloopVehicleLost(event)
{
  local s = FLOOP_STATE;
  if (s.phase == "live") {
    local e = AIEventVehicleLost.Convert(event);
    local v = e == null ? -1 : e.GetVehicleID();
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetGroupID(v) == s.group) {
      OpexRailLostNote(s, v);
      if (PROBE_VEHICLE_LOST) OpexLogVehicleLostProbe("vehicle=" + v + " valid=1 line="
          + ("lineId" in s ? s.lineId : -1) + " mode=rail orphan=0");
      return;
    }
  }
  return this._floopLostBase(event);
}

function OpexFloopVehicleCrashed(event)
{
  local s = FLOOP_STATE;
  if (s.phase == "live") {
    local e = AIEventVehicleCrashed.Convert(event);
    if (e != null && AICompany.IsMine(e.GetVehicleOwner())) {
      local v = e.GetVehicleID();
      local ours = false;
      if (AIVehicle.IsValidVehicle(v)) {
        ours = AIVehicle.GetGroupID(v) == s.group && AIVehicle.GetState(v) == AIVehicle.VS_CRASHED;
      } else {
        foreach (old in s.trains) if (old == v) ours = true;
      }
      if (ours) {
        // Wake the monthly reconciliation, including for a wreck whose
        // vehicle ID is still valid. Never bill a crash to a nearby line.
        s.lifeMonth <- -1;
        local id = "lineId" in s ? s.lineId : -1;
        local site = e.GetCrashSite();
        if (PROBE_VEHICLE_CRASH_LOG || DECISION_LOG)
          OpexDecide("VEHICLE_CRASHED", "vehicle=" + v + " reason=" + e.GetCrashReason()
              + " mode=rail line=" + id + " site=" + site + " victims=" + e.GetVictims());
        if (e.GetCrashReason() == AIEventVehicleCrashed.CRASH_TRAIN)
          OpexSign(AIMap.GetTileIndex(1, 1), "XC|" + (AIDate.GetYear(AIDate.GetCurrentDate()) % 100)
              + "|" + id + "|" + v + "|" + AIMap.GetTileX(site) + "|" + AIMap.GetTileY(site) + "|" + e.GetVictims());
        return;
      }
    }
  }
  return this._floopCrashBase(event);
}

// The depot is private. On failure, sell only unfinished stock, never a
// returning train. Keep the transaction until every sale has completed.
function OpexFloopAbortRebuy(s)
{
  s.rebuy.failed <- true;
  foreach (v, _ in AIVehicleList()) {
    if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL || AIVehicle.GetLocation(v) != s.depot
        || !AIVehicle.IsStoppedInDepot(v)) continue;
    local old = false;
    for (local i = 0; i < s.rebuy.before; i++) if (s.rebuy.trains[i] == v) old = true;
    if (!old && !AIVehicle.SellVehicle(v)) return;
  }
  delete s.rebuy;
}

function OpexFloopRebuy(s)
{
  if (!("rebuy" in s)) {
    if (!MODE_RAIL || !s.activeSides || s.trains.len() >= s.row.trains
        || !("lastProfit" in s) || s.lastProfit <= 0 || !AIGroup.IsValidGroup(s.group)
        || OpexRailLineLostBlocked(s, "floop")) return;
    local loco = OpexFloopLoco(s.row.railType, s.row.cargo);
    local row = clone s.row;
    if (!AIEngine.IsBuildable(row.wagon)) {
      local wagons = OpexRailWagonsForType(row.railType, AIGameSettings.GetValue("vehicle.freight_trains"));
      row.wagon = row.cargo in wagons ? wagons[row.cargo].id : null;
    }
    // Lack of money or a free slot can pass. An empty group with no
    // compatible rolling stock should no longer monopolise the mines.
    if (loco == null || row.wagon == null) {
      if (!s.trains.len()) s.activeSides = 0;
      return;
    }
    if (OpexFloopSlots() <= 0 ||
        OpexAvailableCapital() < AIEngine.GetPrice(loco.id) + row.wagons * AIEngine.GetPrice(row.wagon)) return;
    row.loco = loco.id;
    s.rebuy <- { row = row, stops = s.stops, length = s.length, depot = s.depot, after = s.after,
        group = s.group, trains = clone s.trains, before = s.trains.len() };
    if (!OpexFloopBuy(s.rebuy)) return OpexFloopAbortRebuy(s);
  }
  local b = s.rebuy;
  if (!s.activeSides || !MODE_RAIL || "failed" in b) return OpexFloopAbortRebuy(s);
  if (b.trains.len() == b.before && !OpexFloopResumeBuy(b)) return OpexFloopAbortRebuy(s);
  local v = b.trains.top();
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetGroupID(v) != s.group
      || (s.activeSides != 3 && !OpexFloopDropClosed(s, v))
      || (AIVehicle.IsStoppedInDepot(v) && !AIVehicle.StartStopVehicle(v))) return OpexFloopAbortRebuy(s);
  s.trains = b.trains;
  delete s.rebuy;
  OpexFloopLog("rebuy=" + v);
}

function OpexFloopLife(s)
{
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  if (!("activeSides" in s)) s.activeSides <- 3; // bits 1 and 2, one per mine/plant pair
  if ("rebuy" in s) {
    OpexFloopRebuy(s);
    if ("rebuy" in s) return;
  }
  if (s.activeSides && "lifeYear" in s && s.lifeYear == year && "lifeMonth" in s && s.lifeMonth == month) return;
  local fleet = [];
  local wreck = false;
  if (AIGroup.IsValidGroup(s.group)) {
    foreach (v, _ in AIVehicleList_Group(s.group)) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) wreck = true;
      else fleet.append(v);
    }
  }
  s.trains = fleet;
  if (fleet.len() && "lifeYear" in s && s.lifeYear != year) OpexFloopAnnual(s, year);
  s.lifeYear <- year;
  foreach (i, industry in s.row.industries) {
    local bit = 1 << (i / 2);
    if (!(s.activeSides & bit)) continue;
    if (AIIndustry.IsValidIndustry(industry) && AIIndustry.GetLocation(industry) == s.row.locations[i]) continue;
    s.splitYear <- year;
    s.activeSides = s.activeSides & ~bit;
    OpexFloopLog("closed=" + industry + " stop=" + i + " sides=" + s.activeSides);
  }
  if (s.activeSides != 3) {
    foreach (v in fleet) {
      // Commands suspend; an autoreplaced number can already be reused.
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetGroupID(v) != s.group) continue;
      if (!s.activeSides) {
        if (!OpexFloopRetire(s, v)) OpexFloopLog("fail=retire vehicle=" + v);
      } else if (!OpexFloopDropClosed(s, v)) {
        OpexFloopLog("fail=orders vehicle=" + v);
        return;
      }
    }
  }
  if ("lostTrains" in s) {
    foreach (key, _ in clone s.lostTrains) {
      local v = key.tointeger();
      if (AIVehicle.IsValidVehicle(v) && (AIVehicle.GetGroupID(v) != s.group
          || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED)) delete s.lostTrains[key];
    }
    OpexRailLostPurge(s, "floop");
  }
  OpexFloopRebuy(s);
  if (!s.trains.len() && !wreck && !("rebuy" in s)
      && (!s.activeSides || !("lastProfit" in s) || s.lastProfit <= 0 || !AIGroup.IsValidGroup(s.group))) {
    s.activeSides = 0;
    if (OpexFloopDismantle(s)) s.phase = "done";
    return;
  }
  s.lifeMonth <- month;
}

::OpexStationsBeforeFloop <- OpexOrphanNoteLineStations;
::OpexOrphanNoteLineStations = OpexFloopStations;
