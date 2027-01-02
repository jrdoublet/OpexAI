// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// The monthly review buys just its best offer. Another model on that
// route competes for the same mail. A funded offer on another route
// warrants a fresh review after delivery, including a new passenger queue.
function OpexMailChooseAndCheckOthers(owner, now, adds, pax)
{
  local best = OpexMailChooseBeforeReview(owner, now, adds, pax);
  if (best == null) return null;
  // The lean review can reuse these offers after a first, silent pass.
  best.reviewAfterPurchase <- false;
  if (best.rank != 0 || best.competingAircraftKey != null || AICompany.GetLoanAmount() > 0) return best;
  local remaining = OpexAvailableCapital() - best.finance;
  foreach (offer in adds) {
    if (offer.line == best.line || offer.rank != 0 || offer.competingAircraftKey != null) continue;
    if (offer.finance + offer.aircraftReservePounds <= remaining) {
      best.reviewAfterPurchase = true;
      break;
    }
  }
  return best;
}

function OpexMailDeliverAndReview(line, candidate, mail)
{
  local result = OpexMailAddBeforeReview(line, candidate, mail);
  if (result == "ok" && ("reviewAfterPurchase" in candidate) && candidate.reviewAfterPurchase
      && OpexModeVehicleRoom("air", 1)) {
    // Keep the daily guard. No offer or reservation survives this visit.
    AIR_MAIL_STATE.month = -1;
  }
  return result;
}

::OpexMailChooseBeforeReview <- OpexMailQueueChooseNext;
::OpexMailQueueChooseNext = OpexMailChooseAndCheckOthers;
::OpexMailAddBeforeReview <- OpexAirMailAdd;
::OpexAirMailAdd = OpexMailDeliverAndReview;
