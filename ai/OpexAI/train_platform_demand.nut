// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Chaque rame charge aux deux gares au cours d'une rotation. Pour conclure
// a la saturation sur le seul stock, il faut pouvoir les remplir a chaque bout.
// Sinon OpexRailDensifyPaxEval reexamine le debit aux notes des deux gares.
function OpexTrainDemandBySeats(line, live, waitingA)
{
  local ev = OpexTrainDemandBeforeSeats(line, live, waitingA);
  if (ev.reason != "") return ev;

  local seats = ev.trainCap;
  for (local i = 1; i < live.len(); i++) {
    local capacity = AIVehicle.GetCapacity(live[i], line.cargo);
    if (capacity <= 0) return ev;
    seats += capacity;
  }
  if (waitingA < seats || ev.arrivals < seats) {
    ev.reason = "unsaturated";
    ev.score = 0.0;
  }
  return ev;
}

::OpexTrainDemandBeforeSeats <- OpexRailServiceRatingPaxEvalDirect;
::OpexRailServiceRatingPaxEvalDirect = OpexTrainDemandBySeats;
