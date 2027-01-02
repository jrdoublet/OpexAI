// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* additional_game_rules, bit 2048. Only the renewal quote carries the original
 * forecast. OpexRenewQuote clones the line only for excess stock at both
 * airports. Growth and the saved line keep their usual fields. */
function OpexRenewDemandWithForecast(line, catalog, skipUnknown = false)
{
  local quote = OpexRenewQuote(line, catalog, skipUnknown);
  if (quote != null && quote != line) quote.renewForecastLine <- line;
  return quote;
}

/* A slower aircraft trades travel time for seats. Test the same replacement
 * for one month with the backlog and the other months at forecast demand.
 * Both margins are annual, so their weighted sum has the sign we need.
 * Leave model choice and the ordering of surviving offers alone. */
function OpexRenewProjectWithStock(line, vehicle, target, catalog, hangar, kDec = -1)
{
  local peak = OpexRenewProjectBeforeStock(line, vehicle, target, catalog, hangar, kDec);
  if (peak == null || peak.deltaP <= 0 || !("renewForecastLine" in line)
      || AIEngine.GetMaxSpeed(target) >= AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(vehicle))) return peak;
  local ordinary = OpexRenewProjectBeforeStock(line.renewForecastLine, vehicle, target, catalog, hangar, kDec);
  if (ordinary != null && ordinary.deltaP < 0
      && peak.deltaP + (AIR_MAIL_MONTHS_PER_YEAR - 1) * ordinary.deltaP <= 0) return null;
  return peak;
}

::OpexRenewDemand = OpexRenewDemandWithForecast;
::OpexRenewProjectBeforeStock <- OpexEstimAirRenewProject;
::OpexEstimAirRenewProject = OpexRenewProjectWithStock;
