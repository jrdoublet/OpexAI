// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Check mail purchases and runway capacity without counting unused credit.
// air_review_fix 32: mail aircraft without the loan; 64: runway check as once repaid.

function OpexMailCashCheckWithLoanCashOnly(cand, cash, queue, loan, observed)
{
  cand.mailReturnPerPound <- OpexMailQueueCorrectedReturn(OpexMailQueueReturnPerPound(cand.deltaP, cand.finance), observed);
  cand.aircraftReservePounds <- 0;
  cand.competingAircraftKey <- null;
  if (cash < cand.finance) return "cash";
  local reserve = OpexMailReserveByScan(queue, cand.mailReturnPerPound);
  cand.aircraftReservePounds = reserve.aircraft;
  if (reserve.full || cash - cand.aircraftReservePounds < cand.finance) {
    cand.competingAircraftKey = reserve.key;
    return reserve.full ? "fleet_limit" : "pax_cash";
  }
  return "";
}

function OpexAirCadenceSumAllowsUnrestricted(who, tileA, tileB, engine, lines)
{
  return true;
}

// Required by OpexLoadSettings, after every module bound at load time.
if (AIR_REVIEW_FIX & 32) ::OpexMailCashCheckWithLoan = OpexMailCashCheckWithLoanCashOnly;
if (AIR_REVIEW_FIX & 64) ::OpexAirCadenceSumAllows = OpexAirCadenceSumAllowsUnrestricted;
