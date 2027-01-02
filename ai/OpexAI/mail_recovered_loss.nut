// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep the full-year and renewal checks. If this year's flights have
// covered last year's loss, look for another seller in the original order.
// The monthly review can suspend between the two profit readings.
function OpexMailUnrecoveredLoss(line, now)
{
  while (true) {
    local year = AIDate.GetYear(now);
    local worst = OpexMailLossBeforeRecovery(line, now);
    if (worst == null) return null;
    if (AIVehicle.GetProfitThisYear(worst.vehicle) + worst.profit >= 0) {
      local losses = [];
      foreach (v in line.mailPlanes) {
        if (v == worst.vehicle || !AIVehicle.IsValidVehicle(v)) continue;
        local profit = AIVehicle.GetProfitLastYear(v);
        if (profit < 0 && profit + AIVehicle.GetProfitThisYear(v) < 0) losses.append(v);
      }
      worst = OpexMailLossBeforeRecovery({ mailPlanes = losses }, now);
    }
    now = AIDate.GetCurrentDate();
    if (AIDate.GetYear(now) == year) return worst;
  }
}

::OpexMailLossBeforeRecovery <- OpexAirMailWorstLoser;
::OpexAirMailWorstLoser = OpexMailUnrecoveredLoss;
