// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// During a town visit, several quotes precede the same purchase. Reuse
// only the fleet term within one tick and date. Always read the current
// engine and quarter. A new vehicle invalidates even on a frozen clock.
OPEX_SHUTTLE_RESERVE <- null;
function OpexCityFeederCashReserveCached(engine)
{
  if (!OPEX_AIR_TOWN_SHUTTLE.serving) return OpexCityFeederCashReserveBeforeCached(engine);
  local fleet = AIVehicleList();
  local tick = AIController.GetTick(), date = AIDate.GetCurrentDate();
  local last = OPEX_SHUTTLE_RESERVE;
  if (last == null || last.tick != tick || last.date != date || last.count != fleet.Count()) {
    local annual = 0;
    foreach (v, ignored in fleet) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      local cost = AIVehicle.GetRunningCost(v);
      if (cost > 0) annual += cost;
    }
    last = { tick = tick, date = date, count = fleet.Count(), annual = annual };
    OPEX_SHUTTLE_RESERVE = last;
  }
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  // Ceiling of the monthly average, as in OpexCityFeederCashReserve.
  local monthly = expenses < 0 ? (-expenses + 2) / 3 : 0;
  return max(monthly, (last.annual + AIEngine.GetRunningCost(engine) + 11) / 12);
}
::OpexCityFeederCashReserveBeforeCached <- OpexCityFeederCashReserve;
::OpexCityFeederCashReserve = OpexCityFeederCashReserveCached;
