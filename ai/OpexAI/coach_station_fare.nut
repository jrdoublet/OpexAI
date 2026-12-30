// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Tickets pay for the distance between stations. The town centres used
// to plan the line may be much further apart than the stations we built.
function OpexCoachFareDistance(line, planned)
{
  if (!("stationA" in line) || !("stationB" in line)
      || line.stationA == null || line.stationB == null) return planned;
  local a = AIStation.GetStationID(line.stationA);
  local b = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)) return planned;
  local start = AIStation.GetLocation(a);
  local end = AIStation.GetLocation(b);
  if (!AIMap.IsValidTile(start) || !AIMap.IsValidTile(end)) return planned;
  local paid = AIMap.DistanceManhattan(start, end);
  return paid > 0 ? paid : planned;
}

function OpexCoachStationFare(cargo, planned, days)
{
  if (this.paid == null) this.paid = OpexCoachFareDistance(this.line, planned);
  return ::AICargo.GetCargoIncome(cargo, this.paid, days);
}

// Use the same fare distance for the old seats and the extra coach.
// The train still follows the same track and takes the same time.
function OpexCoachQuoteByStation(owner, line, p, sample, date)
{
  local fares = { line = line, paid = null, GetCargoIncome = OpexCoachStationFare,
      IsValidCargo = ::AICargo.IsValidCargo, GetWeight = ::AICargo.GetWeight,
      IsFreight = ::AICargo.IsFreight };
  local scope = { AICargo = fares };
  return OpexCoachQuoteBeforeStationFare.bindenv(scope)(owner, line, p, sample, date);
}

::OpexCoachQuoteBeforeStationFare <- OpexCoachQuote;
::OpexCoachQuote = OpexCoachQuoteByStation;
