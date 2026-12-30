// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A road line always reads A. An explicit fleet is independent of the
// station. Otherwise the two ends can have different shared orders.
function OpexStatueVehicles(line, station)
{
  if (line in this.fleets) {
    local entry = this.fleets[line];
    if (entry.station == station || entry.shared) return entry.ids;
  }
  local ids = ::OpexEndBLineVehicleIds(line, station);
  this.fleets[line] <- {station=station, ids=ids,
      shared=("vehicles" in line) || (("mode" in line) && line.mode == "road")};
  return ids;
}

function OpexStatueStation(line, end)
{
  local station = ::OpexLineStationId(line, end);
  if (station < 0 || (("predCarried" in line) && line.predCarried != null && line.predCarried <= 0)) return -1;
  return OpexStatueVehicles(line, station).len() ? station : -1;
}

function OpexStatueFleetService(env) {}

function OpexStatueDispatchMarginalFleet(ai, ym, year)
{
  local env = { fleets={}, OpexLineStationId=OpexStatueStation,
      OpexLineVehicleIds=OpexStatueVehicles, OpexEndBLineVehicleIds=OpexStatueVehicles };
  // Profit takes A whenever valid, even if only B has active vehicles.
  local price = { fleets=env.fleets, OpexLineVehicleIds=OpexStatueVehicles };
  price.OpexStatueLineProfit <- OpexStatueLineProfit.bindenv(price);
  env.OPEX_ENDB_PRICE <- price;
  env.OpexStatueLineGrossRevenue <- OpexStatueLineGrossRevenue.bindenv(env);
  env.OpexStatueLineServiceInfo <- OpexStatueLineServiceInfo.bindenv(env);
  OpexStatueFleetService(env);
  return OpexStatueDispatchMarginalBeforeFleet.bindenv(env)(ai, ym, year);
}

::OpexStatueDispatchMarginalBeforeFleet <- OpexStatueDispatchMarginal;
::OpexStatueDispatchMarginal = OpexStatueDispatchMarginalFleet;
