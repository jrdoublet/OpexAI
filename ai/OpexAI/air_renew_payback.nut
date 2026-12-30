// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Bit 32 of air_renew_idle: an exchange of model must pay for itself before the date
 * the plane would be renewed anyway. Autorenew (main.nut) buys the same model again
 * when the plane nears its maximum age; an exchange made now only buys the time left.
 *
 * Over that horizon H, compared with waiting for autorenew, the exchange yields
 * g * H - C * (1 - k(H)) in company value: g is the yearly gain of the quote before
 * amortisation (deltaP + deltaA, the project subtracts the amortisation once), C the
 * net cost (deltaC: price of the new plane less the resale of the old one), and k(H)
 * the share of value a plane keeps over H, which the new plane still has at the date
 * when the old one would have been sold. Without k this is the plain payback
 * C <= g * H, checked first because it needs no power.
 * A plane whose model can no longer be built, or a company without autorenew, has
 * no such date: the quote is kept. Loaded once, only when the bit is set. */

// OpenTTD lowers a vehicle value by value >> 8 every 8 days (vehicle value decay).
// Apply each eight-day reduction to the remaining value to preserve integer rounding.
const RENEW_VALUE_STEP_DAYS = 8;
const RENEW_VALUE_STEP_SHARE = 256;
// The project amortises over GetMaxAge / 365 years (task_air_fleet_renew.nut).
const RENEW_DAYS_PER_YEAR = 365;

/* Journal only: the last plane judged and its month. Every quote is judged, logged
 * or not; the diagnostic second quote of the same plane (AIR_RENEW_QUOTE initial=)
 * follows at once and must not log a second line, nor one for an order kept. */
OPEX_RENEW_PAYBACK <- { veh = -1, month = -1 };

/* Share of its value a plane keeps over days: (1 - 1/256) per step, by squaring. */
function OpexRenewValueKept(days)
{
  local steps = days / RENEW_VALUE_STEP_DAYS;
  local factor = 1.0 - 1.0 / RENEW_VALUE_STEP_SHARE;
  local kept = 1.0;
  while (steps > 0) {
    if (steps % 2) kept *= factor;
    factor *= factor;
    steps /= 2;
  }
  return kept;
}

function OpexEstimAirRenewProjectPayback(line, vehicle, newEngine, catalog, hangar, kDec = -1)
{
  local project = OpexEstimAirRenewProjectBeforePayback(line, vehicle, newEngine, catalog, hangar, kDec);
  if (project == null || project.deltaP <= 0 || project.score <= 0) return project;
  local cost = project.deltaC;
  if (cost <= 0) return project;
  local old = AIVehicle.GetEngineType(vehicle);
  local company = AICompany.COMPANY_SELF;
  if (!AIEngine.IsBuildable(old) || !AICompany.GetAutoRenewStatus(company)) return project;
  local horizon = AIVehicle.GetAgeLeft(vehicle)
      + AICompany.GetAutoRenewMonths(company) * RENEW_DAYS_PER_YEAR / AIR_MAIL_MONTHS_PER_YEAR;
  if (horizon < 0) horizon = 0;
  local gain = project.deltaP + project.deltaA;
  local earned = gain * horizon;
  local spent = cost.tofloat() * RENEW_DAYS_PER_YEAR;
  local refused = earned < spent && earned < spent * (1.0 - OpexRenewValueKept(horizon));
  local first = DECISION_LOG && OpexRenewPaybackFirst(vehicle);
  if (refused && first && DECISION_LOG) OpexDecide("AIR_RENEW_PAYBACK", "line=" + (("lineId" in line) ? line.lineId : -1)
        + " veh=" + vehicle + " old=" + old + " target=" + newEngine + " age=" + AIVehicle.GetAge(vehicle)
        + " horizon=" + horizon + " cost=" + cost + " gain=" + gain + " deltaP=" + project.deltaP);
  if (refused) return null;
  return project;
}

/* Journal only: true for the first judgment of this plane this month. */
function OpexRenewPaybackFirst(vehicle)
{
  local today = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(today) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(today);
  local first = OPEX_RENEW_PAYBACK.veh != vehicle || OPEX_RENEW_PAYBACK.month != month;
  OPEX_RENEW_PAYBACK.veh = vehicle;
  OPEX_RENEW_PAYBACK.month = month;
  return first;
}

if (!("OpexEstimAirRenewProjectBeforePayback" in this)) {
  ::OpexEstimAirRenewProjectBeforePayback <- OpexEstimAirRenewProject;
  ::OpexEstimAirRenewProject = OpexEstimAirRenewProjectPayback;
}
