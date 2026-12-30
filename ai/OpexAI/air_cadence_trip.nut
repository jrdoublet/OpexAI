// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// OpexAirCadenceCap appelle OpexAirTripModel avec (capacite 0, moteur -1,
// aeroport -1) et ne consulte que roundTripDays. Meme calcul flottant,
// sans les autres champs ni la conversion en rotations mensuelles.
function OpexAirCadenceTrip(speed, capacity, distance, engineId, airportType)
{
  local effectiveSpeed = speed.tofloat();
  if (effectiveSpeed < 1.0) effectiveSpeed = 1.0;
  local flightDays = distance.tofloat() / (0.036 * effectiveSpeed);
  local airportDelayDays = 3.0;
  local oneWayDays = flightDays + airportDelayDays;
  if (oneWayDays < 1.0) oneWayDays = 1.0;
  local roundTripDays = 2.0 * oneWayDays;
  return { roundTripDays = roundTripDays };
}

OPEX_AIR_CADENCE_ENV <- {OpexAirTripModel=OpexAirCadenceTrip};
::OpexAirCadenceCapIndexed = OpexAirCadenceCap.bindenv(OPEX_AIR_CADENCE_ENV);
