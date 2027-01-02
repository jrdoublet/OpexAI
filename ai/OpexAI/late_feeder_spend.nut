// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// late_game_lean bits 1 and 8. Only the boolean admission test can use an
// upper bound. Never return an estimate to a caller asking for a price.
function OpexLateFeederCanSpend(owner, engine, quote, completing = false, score = null)
{
  // A town visit also sets centre.spending. Only bit 8 owns it.
  local town = (AIR_TOWN_SHUTTLE & 1) && OPEX_AIR_TOWN_SHUTTLE.serving;
  if (DECISION_LOG || !OPEX_CITY_FEEDER_CENTRE.spending
      || !(LATE_GAME_LEAN & (town ? 8 : 1)))
    return OpexBeforeLateFeederSpend(owner, engine, quote, completing, score);
  local priority = OpexCityFeederPriorityCapital(owner, completing, score);
  local cash = OpexAvailableCapital();
  if (quote < 0 || cash < priority + quote) return false;

  // Same fresh list as OpexCityFeederCashReserveFiltered, including
  // discontinued models and train consists. No reuse across commands.
  local annual = AIEngine.GetRunningCost(engine);
  local fleet = AIVehicleList();
  fleet.Valuate(AIVehicle.GetRunningCost);
  fleet.KeepAboveValue(0);
  local count = fleet.Count();
  local roundUp = RESERVE_MONTHS_PER_YEAR - 1;
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  local monthly = expenses < 0 ? (-expenses + (RESERVE_MONTHS_PER_QUARTER - 1)) / RESERVE_MONTHS_PER_QUARTER : 0;
  if (count > 0) {
    fleet.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
    local highest = fleet.GetValue(fleet.Begin());
    // Divide first to avoid overflow of a fictitious fleet of the
    // costliest vehicle. Squirrel integers in OpenTTD are signed 64 bit.
    local limit = (1 << 62) + ((1 << 62) - 1);
    if (highest <= (limit - roundUp - annual) / count) {
      local upper = max(monthly, (annual + count * highest + roundUp) / RESERVE_MONTHS_PER_YEAR);
      if (priority >= 0 && priority <= limit - quote && upper <= limit - quote - priority
          && cash >= priority + upper + quote) return true;
    }
    foreach (vehicle, cost in fleet) annual += cost;
  }
  local operating = max(monthly, (annual + roundUp) / RESERVE_MONTHS_PER_YEAR);
  return operating >= 0 && cash >= priority + operating + quote;
}

::OpexBeforeLateFeederSpend <- OpexCityFeederCanSpend;
::OpexCityFeederCanSpend = OpexLateFeederCanSpend;
