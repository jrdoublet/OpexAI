// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Below target the passenger plan quotes one aircraft, even while the
// line is still waiting for its earnings report. Reserve that slot only
// when the same observation allows growth. Crash recovery has priority
// and the separate stock rule at or above target keeps its own count.
function OpexMailPassengerSlots(line, catalog, routesIndex)
{
  local want = OpexMailSlotsBeforeObservation(line, catalog, routesIndex);
  if (want.count > 0 && ("targetAirPlanes" in line) && line.targetAirPlanes > want.have
      && !(("airCrash" in line) && line.airCrash.missing > 0)
      && !OpexMailQueuePaxBuyableNow(line, want.have, AIDate.GetCurrentDate()))
    return { count = 0, have = want.have, price = 0 };
  return want;
}

::OpexMailSlotsBeforeObservation <- OpexAirMailDirectPaxWant;
::OpexAirMailDirectPaxWant = OpexMailPassengerSlots;
