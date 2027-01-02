// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A l'ouverture, les deux compteurs de profit couvrent toute la vie des avions.
// Apres un renfort, ceux des anciens avions incluent aussi la periode d'avant.
// Attendre alors le bilan du nouveau palier pour ne pas effacer sa mesure.
function OpexAirObservedService(line, year)
{
  if ("lastAirFleetYear" in line)
    return OpexAirCalendarObservation(line, year);
  local now = AIDate.GetCurrentDate();
  if (!("buildDate" in line) || line.buildDate <= 0) {
    if (OpexAirCalendarObservation(line, year) != null) return "O";
  } else {
    if (now - line.buildDate < AIR_SERVICE_YEAR_DAYS) return "O";
    if (line.buildDate > AIDate.GetDate(year - 1, 1, 1)
        && (!("trains0" in line) || !("vehicles" in line) || line.vehicles == null
            || line.vehicles.len() != line.trains0)) return "O";
  }
  return OpexAirGrowthReference(line, now, true) != null ? null : "O";
}

// Le raccourci de croissance et la file du courrier doivent tous deux
// passer par OpexAirFleetObservation, meme si les premiers vols sont pleins.
function OpexAirWaitForService(line)
{
  return false;
}

::OpexAirCalendarObservation <- OpexAirFleetObservation;
::OpexAirFleetObservation = OpexAirObservedService;
::OpexAirFirstLiveBalanced = OpexAirWaitForService;

// Au-dela de la cible, le stock permet de proposer un premier renfort
// sans passer par le calendrier. Verifier aussi les avions de cette ligne.
function OpexAirStockMargin(line, catalog, have, neighbours)
{
  if (line != null && !("lastAirFleetYear" in line)
      && (!("targetAirPlanes" in line) || have >= line.targetAirPlanes)
      && OpexAirObservedService(line, AIDate.GetYear(AIDate.GetCurrentDate())) != null)
    return null;
  return OpexAirMarginBeforeService(line, catalog, have, neighbours);
}

::OpexAirMarginBeforeService <- OpexAirMarginalNextPlane;
::OpexAirMarginalNextPlane = OpexAirStockMargin;
