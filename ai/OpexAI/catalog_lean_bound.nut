// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Mirror the reference consist of OpexLineEconomics for ordinary freight only.
// Each rail batch keeps a private cruise table for each catalogue and cargo.
// Cache physics, never fares or production (both can change between slices).
function OpexFreightEnvelope(cat, cargo, d, cruise)
{
  if (!(cargo in cat.wagonByCargo) || !(cargo in cat.locoByCargoWagons)) return null;
  local wagon = cat.wagonByCargo[cargo], choices = cat.locoByCargoWagons[cargo];
  if ((RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
      && (cargo in cat.locoByCargoWagonsDist))
    choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], d);
  local n = choices.len();
  if (cat.maxTrainLength > 0) {
    local limit = OpexRailNominalMaxWagons(cat.maxTrainLength);
    if (limit < n) n = limit;
  }
  if (n < 1 || wagon.capacity <= 0 || wagon.price < 0) return null;
  local loco = choices[n - 1];
  if (loco == null || loco.price < 0 || loco.runningCost < 0) return null;
  local speed = OpexRailEffectiveSpeed(loco, wagon, n, d, null, cruise, false, false, true);
  if (speed < 1) return null;
  local days = d.tofloat() / (0.036 * speed);
  if (days < 1) days = 1;
  local trains = OpexEstimRailPhysicalTrainCap(), dwell = OpexRailStationDwellDays(wagon);
  local trips = OpexLoadedTripsPerMonth(days + dwell, 2 * days + dwell, false);
  local track = d * ((cat.costTrackPerTile * RAIL_TERRAIN_FACTOR) / 100);
  local vehicle = loco.price + n * wagon.price;
  local life = loco.ageYears > 0 ? loco.ageYears : 20;
  // At least the track and one consist. Omit both stations, charge each
  // component at its own amortisation rate. Admission divides by A* work.
  return { n = n, rating = OpexStationRatingForHeadway(2 * days / trains),
    reference = wagon.capacity * OpexLoadedTripsPerMonth(days, 2 * days, false),
    roundTrip = 2 * days, loading = (n * wagon.capacity) * OpexEstimDaysPerMonth(),
    capacity = (trains * (n * wagon.capacity) * trips).tointeger(),
    days = OpexCeilDiv(days, 1), iterations = OpexRailIterations(d),
    cost = loco.runningCost + vehicle / life + (track * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS };
}

function OpexFreightBelowFloor(cat, cargo, d, monthly, cruise)
{
  if (d <= 0 || cat.bounds == null || d > cat.bounds.railMax || cat.costStation < 0
      || cat.costTrackPerTile < 0 || RAIL_TERRAIN_FACTOR < 0 || INFRA_AMORT_PCT < 0) return false;
  local cap = null;
  if (cruise == null) {
    // Sliced generation evaluates one pair at a time without the rail batch cache.
    cap = OpexFreightEnvelope(cat, cargo, d, null);
  } else {
    if (!("freightBounds" in cruise)) cruise.freightBounds <- {};
    local rows = cruise.freightBounds;
    if (!(cargo in rows)) rows.rawset(cargo, {});
    local byDistance = rows[cargo];
    if (!(d in byDistance)) byDistance.rawset(d, OpexFreightEnvelope(cat, cargo, d, cruise));
    cap = byDistance[d];
  }
  if (cap == null) return false;
  local offered = monthly * cap.rating / 100.0;
  if (RAIL_CONSIST_PCT > 100) offered = offered * RAIL_CONSIST_PCT / 100.0;
  // Only certify a saturated first sizing. Adding dwell cannot increase
  // trips, so correction also selects n. No monotonicity assumed for fares.
  if (OpexCeilDiv(offered * 200 / 100.0, cap.reference) < cap.n) return false;
  local fare = OpexCargoIncomeUnit(cargo, d, cap.days);
  if (fare < 0) return false;
  // Pickup rating is non-increasing with absence. The physical cap
  // therefore maximises both offered volume and transport capacity.
  local absence = cap.roundTrip - cap.loading / monthly;
  local rating = OpexStationRatingForHeadway((absence < 0 ? 0 : absence) / OpexEstimRailPhysicalTrainCap());
  local volume = (monthly * rating / 100.0).tointeger();
  local carried = volume < cap.capacity ? volume : cap.capacity;
  local profit = (12 * carried * fare).tointeger() - cap.cost;
  return (profit * 1000) / cap.iterations < RAIL_FREIGHT_MIN_OPCODE_RATIO;
}

function OpexMakeCandidateBounded(cat, kind, cargo, src, dst, monthly, served, stats,
    transformer = false, profile = null, cruise = null, secondary = null, longGood = false)
{
  if (kind == "freight" && monthly > 0 && profile == null
      && secondary == null && !longGood && !EQUIPMENT_ROI_PROBE && !ESTIMATOR_SCORES_PROBE) {
    // Sliced generation clears the site memo before every pair. Preserve the same
    // first observation and rejection precedence even on a cold miss.
    local key = src * 64 + cargo;
    if ((!(key in ::OpexSitableCache) || ::OpexSitableCache[key])
        && OpexFreightBelowFloor(cat, cargo, AIMap.DistanceManhattan(src, dst), monthly, cruise)) {
      if (!(key in ::OpexSitableCache))
        ::OpexSitableCache[key] <- OpexRailOriginSitable(src, cargo, cat.railCoverage, true);
      if (::OpexSitableCache[key]) stats.ratioTooLow++;
      else stats.unsitable++;
      return null;
    }
  }
  return OpexMakeCandidateBeforeBounded(cat, kind, cargo, src, dst, monthly, served, stats,
      transformer, profile, cruise, secondary, longGood);
}

::OpexMakeCandidateBeforeBounded <- OpexMakeCandidate;
::OpexMakeCandidate = OpexMakeCandidateBounded;
