// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Statues and advertising ask only whether the active fleet is empty.
// Keep the full inventory for all pricing and maintenance calls.
function OpexEndBActiveStationIdFirst(line, end)
{
  local station = ::OpexLineStationId(line, end);
  if (station < 0 || (("scrapping" in line) && line.scrapping)) return -1;
  if (("predCarried" in line) && line.predCarried != null && line.predCarried <= 0) return -1;
  local type = OpexLineVehicleType(line);
  local source = station;
  if (type == AIVehicle.VT_ROAD) {
    source = ::OpexLineStationId(line, "A");
    local other = ::OpexLineStationId(line, "B");
    if (source < 0 || other < 0 || other == source) return -1;
  }
  local ids = ::OpexLineVehicleIds(line, source);
  if (ids != null) {
    foreach (v in ids) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == type &&
          OpexEndBVehicleInService(line, v)) return station;
    }
  }
  return -1;
}

::OpexEndBActiveStationId = OpexEndBActiveStationIdFirst;
