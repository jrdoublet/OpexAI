// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Same fresh valuation as feeder_centre_lean. Drop free wagons (-1)
// and zero costs in the native list before the Squirrel sum.
function OpexCityFeederCashReserveFiltered(engine)
{
  local annual = AIEngine.GetRunningCost(engine);
  local fleet = AIVehicleList();
  fleet.Valuate(AIVehicle.GetRunningCost);
  fleet.KeepAboveValue(0);
  foreach (vehicle, cost in fleet) annual += cost;
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  local monthly = expenses < 0
      ? (-expenses + (RESERVE_MONTHS_PER_QUARTER - 1)) / RESERVE_MONTHS_PER_QUARTER : 0;
  return max(monthly, (annual + (RESERVE_MONTHS_PER_YEAR - 1)) / RESERVE_MONTHS_PER_YEAR);
}
::OpexCityFeederCashReserve = OpexCityFeederCashReserveFiltered;
