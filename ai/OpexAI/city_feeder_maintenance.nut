// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded only for feeder_round_robin bit 2. The scan and its plan remain
// transient. Only the month and last reviewed line survive a reload.
OPEX_FEEDER_REVIEW <- { month = -1, after = -1 };

// Called through Maintain: its parent index and exception cleanup stay intact.
// The ordinary entry and the extra visit during a scan share the month stamp.
function OpexCityFeederMonthlyScan(owner, year)
{
  local state = OPEX_FEEDER_REVIEW;
  local now = AIDate.GetCurrentDate();
  year = AIDate.GetYear(now);
  local month = year * 12 + AIDate.GetMonth(now);
  if (state.month == month) return false;
  state.month = month;
  local scan = OPEX_CITY_FEEDER_SCAN;
  local allowBuy = scan == null || !scan.done || scan.plan == null
      || !("maintenanceDeferred" in scan.plan);
  local feeders = [];
  local start = 0;
  // Lines are appended with increasing IDs. Find the successor even after
  // the previous line has gone. Never rotate owner._lines during a command.
  foreach (line in owner._lines) {
    if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
        || line.scrapping || !("lineId" in line)) continue;
    // The extra visit must not duplicate the separate centre fleet pass.
    if (scan != null && ("centre" in line) && line.centre) continue;
    if (line.lineId <= state.after) start++;
    feeders.append(line);
  }
  if (("reordered" in state) && OpexFeederNeedsOrder(owner._lines, state))
    feeders = OpexOrderedFeederLines(feeders);
  local count = owner._lines.len();
  for (local step = 0; step < feeders.len(); step++) {
    local line = feeders[(start + step) % feeders.len()];
    state.after = line.lineId;
    // Same parent, annual review, log and pending sale as MaintainScan.
    local hub = AIStation.GetStationID(line.stationB);
    if (!AIStation.IsValidStation(hub)
        || OpexCityFeederParent(owner._lines, line.parentAirLineId, hub, line.cargo) == null) {
      owner._triggerScrapLine(line, "city_feeder_parent_missing");
      OpexSaveProjectionDrop(owner, line);
      continue;
    }
    /* Only the log and the annual snapshot need a scan of the parent's vehicles. */
    local due = year >= line.year + 2 && (!("cityReviewYear" in line) || line.cityReviewYear < year);
    local parentProfit = (DECISION_LOG || due)
        ? OpexCityFeederParentProfit(owner._lines, line.parentAirLineId) : null;
    if (DECISION_LOG) {
      local feederProfit = 0;
      foreach (v in line.vehicles)
        if (AIVehicle.IsValidVehicle(v)) feederProfit += AIVehicle.GetProfitLastYear(v);
      local parentResidual = OpexCityFeederResidual(owner._lines, line.parentAirLineId, hub, line.cargo);
      local stats = OpexCityFeederParentStats(owner._lines, line.parentAirLineId, hub, line.cargo);
      OpexDecide("CITY_FEEDER", "action=review line=" + line.lineId
          + " feeder_profit_last_year=" + feederProfit
          + " parent_profit_last_year=" + parentProfit
          + " parent_profit_before=" + line.cityParentProfitBefore
          + " parent_residual_before=" + line.cityParentResidualBefore
          + " parent_residual_now=" + parentResidual
          + " parent_load_before=" + line.cityParentLoadBefore
          + " parent_cap_before=" + line.cityParentCapacityBefore
          + " parent_load_now=" + stats.load + " parent_cap_now=" + stats.cap
          + " parent_samples_now=" + stats.samples
          + " transfer_observed=" + (line.cityTransferObserved ? 1 : 0));
    }
    /* A whole calendar year after commissioning, and only once/year. The
     * parent profit is reported, never used to retire a feeder. */
    if (due) {
      line.cityReviewYear <- year;
      local validRotation = ("cityLastStatsYear" in line) && line.cityLastStatsYear == year - 1
          && line.cityLastStatsLegs > 0;
      if (validRotation && !line.cityLastStatsTransfer) {
        owner._triggerScrapLine(line, "city_feeder_no_transfer");
        OpexSaveProjectionDrop(owner, line);
        continue;
      }
      line.cityParentProfitBefore = parentProfit;
      OpexSaveProjectionDrop(owner, line);
    }
    OpexCityFeederSellPending(owner, line);
    if (allowBuy && OpexCityFeederExpand(owner, line, hub, year)) return true;
    // A failed purchase leaves a recovery ticket. Stop before another one.
    if (owner._lines.len() > count) return false;
  }
  return false;
}
::OpexCityFeederMaintainScan = OpexCityFeederMonthlyScan;

// Recheck at consumption, even after a suspension or a change of month.
// Admission reads the live parent, production and coverage. The transaction
// then prices the current engine, road, priority and operating reserve again.
::OpexAirportFeederTryBeforeReview <- OpexAirportFeederTryNewSource;
function OpexAirportFeederTryReviewed(owner, year, plan = null)
{
  if (plan != null && ("maintenanceCheck" in plan)) {
    // At this point the quote does not exist yet. town_feeder_wait needs
    // that quote and still applies at the normal transaction boundaries.
    local admit = TOWN_FEEDER_WAIT
        ? OpexCityFeederOrdinaryAdmissionPreWait : OpexCityFeederOrdinaryAdmission;
    if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)
        || !admit(owner._catalog, owner._lines, plan, -1, owner)) return false;
  }
  return OpexAirportFeederTryBeforeReview(owner, year, plan);
}
::OpexAirportFeederTryNewSource = OpexAirportFeederTryReviewed;

::OpexCityFeederTryBeforeMaintenance <- OpexCityFeederOrdinaryTry;
function OpexCityFeederTryWithMaintenance(owner, year)
{
  local scan = OPEX_CITY_FEEDER_SCAN;
  if (!OpexCityFeederEnabled() || owner == null || owner._lines == null
      || owner._catalog == null) return false;
  local now = AIDate.GetCurrentDate();
  year = AIDate.GetYear(now);
  if (scan == null) return OpexCityFeederTryBeforeMaintenance(owner, year);
  local month = year * 12 + AIDate.GetMonth(now);
  if (DECISION_LOG && month != OPEX_CITY_FEEDER_SEEN_MONTH) {
    OPEX_CITY_FEEDER_SEEN_MONTH = month;
    OpexDecide("CITY_FEEDER_TICK", "month=" + month
        + " scan=" + (scan.done ? 2 : 1)
        + " closed=" + (month == OPEX_CITY_FEEDER_MONTH ? 1 : 0)
        + " ops=" + AIController.GetOpsTillSuspend());
  }
  // Refleet may run only once in the month, late in its tick. Like the
  // centre fleet pass, maintenance may span ticks. The original finish
  // guard still defers a ready plan when the opcode budget is low.
  local due = OPEX_FEEDER_REVIEW.month != month;
  local plan = scan.done ? scan.plan : null;
  if ((due || plan != null) && OpexAirportFeederRecover(owner)) return false;
  local count = owner._lines.len();
  local bought = due && OpexCityFeederMaintain(owner, year);
  if (plan != null) {
    plan.maintenanceCheck <- true;
    if (bought || owner._lines.len() > count) {
      // One purchase per call. If refleet only runs once a month, the
      // waiting plan takes precedence over another expansion next month.
      plan.maintenanceDeferred <- true;
      return bought;
    }
  }
  // The original path keeps the scan cursor, diagnostics and opcode floor.
  // In particular a finished scan without a plan can close after a purchase.
  local built = OpexCityFeederTryBeforeMaintenance(owner, AIDate.GetYear(AIDate.GetCurrentDate()));
  return built || bought;
}
::OpexCityFeederOrdinaryTry = OpexCityFeederTryWithMaintenance;
