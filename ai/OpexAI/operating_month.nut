// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
const OPERATING_MONTHS_PER_QUARTER = 3; // calendar

/* One month of operating outgoings, as OpexCityFeederCashReserve without the
 * extra engine: last closed quarter, or the fleet running costs. */
function OpexOperatingMonthOutgoings()
{
  local annual = 0;
  foreach (v, ignored in AIVehicleList()) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    local cost = AIVehicle.GetRunningCost(v);
    if (cost > 0) annual += cost;
  }
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  local monthly = expenses < 0 ? (OPERATING_MONTHS_PER_QUARTER - 1 - expenses) / OPERATING_MONTHS_PER_QUARTER : 0;
  local running = (annual + AIR_MAIL_MONTHS_PER_YEAR - 1) / AIR_MAIL_MONTHS_PER_YEAR;
  return monthly > running ? monthly : running;
}
