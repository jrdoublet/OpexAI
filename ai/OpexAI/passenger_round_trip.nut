// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Attendre le premier retour prevu, arrets compris. Sans duree de trajet
// connue, conserver le delai ordinaire, comme pour le fret.
function OpexPassengerTrainAfterReturn(owner, line, now, pax = false)
{
  if (!pax || OpexRailServiceRatingOneWayDays(line) <= 0)
    return OpexTrainAgeScreen(owner, line, now, pax);
  return OpexTrainAgeScreen(owner, line, now, pax, OpexRailServiceRatingCycleDays(line));
}

::OpexTrainAgeScreen <- OpexRailServiceRatingScreenDirect;
::OpexRailServiceRatingScreenDirect = OpexPassengerTrainAfterReturn;
