// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// NoAI donne les gares actuelles mais les expeditions du mois clos.
// Garder les releves de ces deux mois, sans balayage ni sauvegarde.
// Apres reprise ou mois sans releve, revenir a l'estimation ordinaire.
OPEX_FREIGHT_SERVICE <- { month = -1, current = {}, previous = {} };

function OpexFreightServiceMonth(line, industry, station)
{
  local now = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now);
  local history = OPEX_FREIGHT_SERVICE;
  if (month != history.month) {
    history.previous = history.month + 1 == month ? history.current : {};
    history.current = {};
    history.month = month;
  }
  local rows = history.current;
  if (!AIIndustry.IsValidIndustry(industry) || AIIndustry.GetAmountOfStationsAround(industry) != 1
      || !AIStation.IsValidStation(station) || !AIStation.HasCargoRating(station, line.cargo)) {
    rows.rawset(line, null);
    return false;
  }
  local service = line in rows ? rows[line] : (line in history.previous ? history.previous[line] : null);
  if (service == null || service.station != station || service.industry != industry || service.cargo != line.cargo) {
    // Une observation en milieu de mois ou apres une interruption le
    // premier jour ne couvre pas tout le mois en cours.
    local whole = !(line in rows) && AIDate.GetDayOfMonth(now) == 1;
    service = { station = station, industry = industry, cargo = line.cargo,
        since = whole ? month : month + 1 };
  }
  rows.rawset(line, service);
  return service.since < month;
}

function OpexFreightDispatches(line)
{
  local industry = OpexRailGrowIndustry(line);
  local station = ("stationA" in line) && line.stationA != null ? AIStation.GetStationID(line.stationA) : -1;
  if (!OpexFreightServiceMonth(line, industry, station))
    return OpexRailGrowMonthlyBeforeDispatches(line);
  local sent = AIIndustry.GetLastMonthTransported(industry, line.cargo);
  return sent >= 0 ? sent.tofloat() : OpexRailGrowMonthlyBeforeDispatches(line);
}

::OpexRailGrowMonthlyBeforeDispatches <- OpexRailGrowMonthly;
::OpexRailGrowMonthly = OpexFreightDispatches;

// Le journal examine aussi les lignes qui n'ont pas les moyens d'acheter.
// Ses lectures ne doivent ni commencer ni interrompre un mois de desserte.
// Les lignes du mois precedent et les releves individuels sont immuables.
function OpexFreightDiagnostic(owner, state, date, kDec)
{
  local history = clone OPEX_FREIGHT_SERVICE;
  history.current = clone history.current;
  local view = { OPEX_FREIGHT_SERVICE = history, scan = OpexFreightBeforeDiagnostic };
  return view.scan(owner, state, date, kDec);
}

if ("OpexRailGrowDiag" in this) {
  ::OpexFreightBeforeDiagnostic <- OpexRailGrowDiag;
  ::OpexRailGrowDiag = OpexFreightDiagnostic;
}
