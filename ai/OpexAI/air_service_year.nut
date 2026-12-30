// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A l'ouverture, les deux compteurs de profit couvrent toute la vie des avions.
// Apres un renfort, ceux des anciens avions incluent aussi la periode d'avant.
// Attendre alors le bilan du nouveau palier pour ne pas effacer sa mesure.
function OpexAirObservedService(line, year)
{
  if (!("lastProfit" in line) || line.lastProfit <= 0) return "O";
  if (!("buildDate" in line) || line.buildDate <= 0
      || (("lastAirFleetYear" in line) && !("lastAirFleetDate" in line)))
    return OpexAirCalendarObservation(line, year);

  local changed = ("lastAirFleetDate" in line) ? line.lastAirFleetDate : line.buildDate;
  local start = AIDate.GetDate(year - 1, 1, 1);
  // Un renfort du premier janvier peut suivre le bilan du meme jour.
  if ("lastAirFleetYear" in line) return changed < start ? null : "Y";
  if (changed <= start) return null;

  // Une annee de service du jeu, comme pour le bilan des vehicules.
  const SERVICE_YEAR_DAYS = 365;
  local now = AIDate.GetCurrentDate();
  if (now - changed < SERVICE_YEAR_DAYS || !("vehicles" in line) || line.vehicles == null
      || !("trains0" in line) || line.vehicles.len() != line.trains0) return "O";
  local profit = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) return "O";
    local age = AIVehicle.GetAge(v);
    if (age < SERVICE_YEAR_DAYS || now - age < start) return "O";
    profit += AIVehicle.GetProfitLastYear(v) + AIVehicle.GetProfitThisYear(v);
  }
  return profit > 0 ? null : "O";
}

::OpexAirCalendarObservation <- OpexAirFleetObservation;
::OpexAirFleetObservation = OpexAirObservedService;
