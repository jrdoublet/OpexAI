// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Rank rail candidates by an upper bound without discarding any pairs.

// Upper envelope for ranking only, never for pruning. For a table of
// consists, relax acceleration and take independent extrema: fastest
// cruise, longest legal consist and least running cost. As in the rail band's
// tariff probe this assumes an ordinary time-decaying cargo tariff.
function OpexLotProfile(cat, cargo, choices, best)
{
  local wagon = cat.wagonByCargo[cargo];
  local n = choices.len();
  if (cat.maxTrainLength > 0) {
    local limit = OpexRailNominalMaxWagons(cat.maxTrainLength);
    if (limit < n) n = limit;
  }
  local offered = (best * OpexStationRatingForHeadway(0) / 100.0).tointeger();
  local trains = OpexEstimRailPhysicalTrainCap();
  local dwell = OpexRailStationDwellDays(wagon);
  local speed = 0;
  local running = null;
  local length = 0;
  for (local i = 0; i < n; i++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local loco = choices[i];
    if (loco == null) continue;
    local cruise = OpexRailCruiseSpeed(loco, wagon, i + 1);
    if (cruise > speed) speed = cruise;
    if (running == null || loco.runningCost < running) running = loco.runningCost;
    length = i + 1;
  }
  return { speed = speed, running = running, n = length, offered = offered,
      trains = trains, dwell = dwell, wagon = wagon };
}

function OpexLotCeiling(cargo, d, profile, bidirectional = false)
{
  local speed = profile.speed;
  if (speed < 1) return 0;
  local trains = profile.trains, dwell = profile.dwell, wagon = profile.wagon;
  local offered = profile.offered, n = profile.n;
  local days = d.tofloat() / (0.036 * speed);
  if (days < 1) days = 1;
  local trips = OpexLoadedTripsPerMonth(days + dwell, 2 * days + dwell, bidirectional);
  local capacity = (trains * (n * wagon.capacity) * trips).tointeger();
  local carried = offered < capacity ? offered : capacity;
  local fare = OpexCargoIncomeUnit(cargo, d, OpexCeilDiv(days, 1));
  local profit = (12 * carried * fare).tointeger() - profile.running;
  return profit;
}

function OpexLotOrder(a, b)
{
  local left = a.gain * b.ops;
  local right = b.gain * a.ops;
  if (left != right) return left > right ? -1 : 1;
  return a.order - b.order;
}

function OpexLotCompare(old, fresh, rows)
{
  local production = {};
  local kept = [];
  foreach (order, row in rows) {
    local cargo = row.cargo;
    if (row.ops <= 0 || !(cargo in fresh.producers)) continue;
    if (!(cargo in production)) {
      local best = 0;
      foreach (si in fresh.producers[cargo]) {
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        local monthly = AIIndustry.GetLastMonthProduction(fresh.industries[si].id, cargo);
        if (monthly > best) best = monthly;
      }
      production.rawset(cargo, best);
    }
    local monthly = production[cargo];
    if (monthly <= 0) continue;
    local previous = "previous" in row ? row.previous : old;
    local before = 0;
    local after = 0;
    foreach (side, cat in [previous, fresh]) {
      if (!(cargo in cat.wagonByCargo) || cat.locoByCargoWagons == null
          || !(cargo in cat.locoByCargoWagons)) continue;
      local choices = cat.locoByCargoWagons[cargo];
      local byDistance = (RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
          && cargo in cat.locoByCargoWagonsDist;
      local last = null;
      local profile = null;
      local peak = 0;
      for (local d = row.low; d <= row.high; d++) {
        if (d <= 0) continue;
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        if (byDistance) choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], d);
        if (choices != last) {
          local build = OpexLotProfile(cat, cargo, choices, monthly);
          while (build.getstatus() != "dead") {
            profile = resume build;
            if (build.getstatus() != "dead") yield null;
          }
          last = choices;
        }
        local value = OpexLotCeiling(cargo, d, profile);
        if (value > peak) peak = value;
      }
      if (side == 0) before = peak;
      else after = peak;
    }
    if (after > before) {
      row.gain <- after - before;
      row.order <- order;
      kept.append(row);
    }
  }
  kept.sort(OpexLotOrder);
  rows.clear();
  foreach (row in kept) rows.append(row);
}
