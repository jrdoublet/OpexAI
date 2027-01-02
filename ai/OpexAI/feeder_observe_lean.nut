// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded after air_town_shuttle. Inline its guard once per line.
// The date passed to every service is the SAME snapshot.
function OpexCityFeederObserveDaily(lines, catalog, owner = null)
{
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (now == OPEX_CITY_FEEDER_OBS_DAY) return;
  OPEX_CITY_FEEDER_OBS_DAY = now;
  local serviceLive = {};
  local year = AIDate.GetYear(now);
  local purpose = "purpose";
  local feeder = "city_feeder";
  foreach (line in lines) {
    if (!line) continue;
    if (!(purpose in line)) continue;
    if (line.purpose != feeder) continue;
    if (!(("centre" in line) && line.centre && ("cityStatsYear" in line)
        && line.cityStatsYear == year && line.cityStatsTransfer && line.cityTransferObserved))
      OpexCityFeederObserveServicePreShuttle(line, now, owner);
    // A proven transfer still keeps the vehicle's service record alive.
    foreach (v in line.vehicles) serviceLive[v] <- true;
  }
  local expired = [];
  foreach (key, ignored in OPEX_CITY_FEEDER_SERVICE)
    if (!(key in serviceLive)) expired.append(key);
  foreach (key in expired) delete OPEX_CITY_FEEDER_SERVICE[key];
}

OpexCityFeederObserve = OpexCityFeederObserveDaily;
