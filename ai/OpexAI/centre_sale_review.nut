// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A reduction was ordered at an empty stop. By the time the vehicle
// reaches the depot, a full load may already be waiting for it.
function OpexCentreReviewPending(owner, line)
{
  if (("citySellPending" in line) && line.citySellPending >= 0
      && ("centre" in line) && line.centre && ("cityParentMode" in line)
      && line.cityParentMode == "rail" && line.cityTransferObserved && !line.scrapping) {
    local v = line.citySellPending;
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.IsStoppedInDepot(v)
        && OpexPendingSaleMatches(line, line.vehicles, v, AIVehicle.VT_ROAD)) {
      local stock = OpexCityFeederSourceStock(line);
      local capacity = AIVehicle.GetCapacity(v, line.cargo);
      if (capacity > 0 && stock.waiting - stock.room >= capacity) {
        // A save during the command must not send the restarted bus
        // back to the depot. Restore the pending sale on refusal.
        OpexSaveProjectionDrop(owner, line);
        line.citySellPending = -1;
        if (AIVehicle.StartStopVehicle(v)) return true;
        line.citySellPending = v;
      }
    }
  }
  OpexCentreSellBeforeReview(owner, line);
  return false;
}

// Ordinary maintenance also calls SellPending. On the centre pass, finish
// this line after a restart so it cannot also buy a replacement.
function OpexCentreFleetReviewSale(owner, line, year)
{
  if (("citySellPending" in line) && line.citySellPending >= 0
      && ("cityParentMode" in line) && line.cityParentMode == "rail") {
    if (DECISION_LOG) OpexCityFeederWaitTrace(line);
    if (OpexCentreReviewPending(owner, line)) return true;
    if (line.citySellPending >= 0) return false;
  }
  return OpexCentreFleetBeforeReview(owner, line, year);
}

::OpexCentreSellBeforeReview <- OpexCityFeederSellPending;
::OpexCityFeederSellPending = OpexCentreReviewPending;
::OpexCentreFleetBeforeReview <- OpexCityFeederCentreFleet;
::OpexCityFeederCentreFleet = OpexCentreFleetReviewSale;
