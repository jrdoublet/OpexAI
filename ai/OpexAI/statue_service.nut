// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Both passes over the loading lines are adjacent, before the quote.
// The waiting stock is sampled once for this station/cargo pair.
function OpexStatueServiceOnce(line, station, cargo)
{
  if (this.station != station || this.cargo != cargo) {
    this.station = station;
    this.cargo = cargo;
    this.services.clear();
  }
  if (!(line in this.services)) this.services[line] <- this.compute(line, station, cargo);
  return this.services[line];
}

function OpexStatueCacheService(env)
{
  env.station <- null;
  env.cargo <- null;
  env.services <- {};
  env.compute <- env.OpexStatueLineServiceInfo;
  env.OpexStatueLineServiceInfo = OpexStatueServiceOnce;
}

function OpexStatueServiceVisit(ai, ym, year)
{
  local env = { OpexLineStationId=OPEX_ENDB_INDEX.OpexLineStationId,
      OpexStatueLineServiceInfo=OpexStatueLineServiceInfo };
  OpexStatueCacheService(env);
  return OpexStatueBeforeService.bindenv(env)(ai, ym, year);
}

if (!("OpexStatueFleetVisit" in this)) {
  ::OpexStatueBeforeService <- OpexStatueDispatchMarginal;
  ::OpexStatueDispatchMarginal = OpexStatueServiceVisit;
}
else {
  ::OpexStatueFleetService = OpexStatueCacheService;
}
