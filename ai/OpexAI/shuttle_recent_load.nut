// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep both years for aircraft renewal and for ends still short of departures.
OPEX_SHUTTLE_HISTORY <- { OpexAirTownShuttleFill = OpexAirTownShuttleFill };
if (("OpexRenewObservedQuote" in this) && OpexRenewDemand == OpexRenewObservedQuote) {
  ::OpexRenewObservedQuote = OpexRenewObservedQuote.bindenv(OPEX_SHUTTLE_HISTORY);
  ::OpexRenewDemand = OpexRenewObservedQuote;
}

function OpexShuttleRecentFill(key, i)
{
  local ends = OPEX_AIR_TOWN_SHUTTLE.ends;
  if (!(key in ends) || ends[key].n < SHUTTLE_MIN_DEPARTURES)
    return OPEX_SHUTTLE_HISTORY.OpexAirTownShuttleFill(key, i);
  local sample = ends[key];
  return { n = sample.n, room = sample.room[i], load = sample.load[i] };
}

::OpexAirTownShuttleFill = OpexShuttleRecentFill;
