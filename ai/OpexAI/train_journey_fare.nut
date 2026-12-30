// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// On a mixed train the accounts do not split ticket sales from postage.
// When inferring loads from earnings, price the trip at the speed of the
// train that earned them. A one-day fare can make a full train look empty.
function OpexTrainJourneyFare(cargo, distance, fallbackDays)
{
  if (this.days == null) {
    local info = this.info;
    local loco = ::OpexLocoReplaceBuildSpec(info.oldEngine, cargo, false);
    local wagon = { id = info.primaryWagon.id,
        speed = ::OpexLocoReplaceWagonSpeedLimit() ? info.minWagonSpeed : 0,
        fullWeight = info.totalWagonWeight.tofloat() / info.numWagons };
    local speed = ::OpexRailEffectiveSpeed(loco, wagon, info.numWagons, this.travel);
    this.days = speed > 0 ? OpexCeilDiv(this.travel / (0.036 * speed), 1) : 0;
  }
  if (this.days > fallbackDays) {
    local fare = ::AICargo.GetCargoIncome(cargo, distance, this.days);
    if (fare > 0) return fare;
  }
  return ::AICargo.GetCargoIncome(cargo, distance, fallbackDays);
}

function OpexTrainLoadsByJourney(line, vehicle, info, state, diag = null)
{
  if (line.kind != "pax" || info.capacities.len() < 2)
    return OpexTrainLoadsBeforeJourney(line, vehicle, info, state, diag);
  // Only the fallback for missing traffic figures asks for a fare here.
  local fares = { info = info, days = null, GetCargoIncome = OpexTrainJourneyFare,
      travel = ("routeDistance" in line) ? line.routeDistance : line.distance };
  local scope = { AICargo = fares };
  return OpexTrainLoadsBeforeJourney.bindenv(scope)(line, vehicle, info, state, diag);
}

::OpexTrainLoadsBeforeJourney <- OpexRailLocoSwapMonthlyByCargo;
::OpexRailLocoSwapMonthlyByCargo = OpexTrainLoadsByJourney;
