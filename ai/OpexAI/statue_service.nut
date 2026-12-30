// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Both passes over the loading lines are adjacent, before the quote.
// The waiting stock is sampled once for this station/cargo pair.
function OpexStatueServiceOnce(line, station, cargo, queue = null)
{
  if (this.station != station || this.cargo != cargo) {
    this.station = station;
    this.cargo = cargo;
    this.services.clear();
  }
  if (!(line in this.services)) this.services[line] <- this.compute(line, station, cargo, queue);
  return this.services[line];
}

function OpexStatueFleetServiceCached(env)
{
  env.station <- null;
  env.cargo <- null;
  env.services <- {};
  env.compute <- env.OpexStatueLineServiceInfo;
  env.OpexStatueLineServiceInfo = OpexStatueServiceOnce;
}

function OpexStatueDispatchMarginalService(ai, ym, year)
{
  local env = { OpexLineStationId=OPEX_ENDB_INDEX.OpexLineStationId,
      OpexStatueLineServiceInfo=OpexStatueLineServiceInfo };
  OpexStatueFleetServiceCached(env);
  return OpexStatueDispatchMarginalBeforeService.bindenv(env)(ai, ym, year);
}

if (!("OpexStatueDispatchMarginalFleet" in this)) {
  ::OpexStatueDispatchMarginalBeforeService <- OpexStatueDispatchMarginal;
  ::OpexStatueDispatchMarginal = OpexStatueDispatchMarginalService;
}
else {
  ::OpexStatueFleetService = OpexStatueFleetServiceCached;
}
