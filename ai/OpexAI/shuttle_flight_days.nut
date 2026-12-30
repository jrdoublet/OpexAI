// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le billet est celui du vol entre les deux aeroports. Garder le tarif
// maximal pour les anciennes lignes sans prevision de duree.
function OpexShuttleFlightValue(catalog, line, town, cargo, fill, days, monthly)
{
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0)
    days = OpexCeilDiv(line.predOneWayDays, 1);
  return OpexShuttleValueBeforeFlight(catalog, line, town, cargo, fill, days, monthly);
}

::OpexShuttleValueBeforeFlight <- OpexAirTownShuttleValue;
::OpexAirTownShuttleValue = OpexShuttleFlightValue;
