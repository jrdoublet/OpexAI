// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Pour chaque modele admissible, comparer le prix et la recette d'un
// avion et de deux avions avec les memes pistes et les memes voyageurs.
function OpexAircraftOpeningOffer(catalog, plan, plane, planes, decisionOnly, floor)
{
  return OpexAirOneOrTwoFused(catalog, plan, plane).initial;
}

function OpexCompareOpeningFleets(catalog, plan)
{
  local offers = { OpexAirEngineEconomics = OpexAircraftOpeningOffer };
  return OpexOpeningModelScan.bindenv(offers)(catalog, plan);
}

// Conserver le filtre des aeroports deja desservis en amont du classement.
if (AIR_SCAN_FIX & 16) {
  ::OpexOpeningModelScan <- OpexAirScanRoutePlaneEnginesPreScanned;
  ::OpexAirScanRoutePlaneEnginesPreScanned = OpexCompareOpeningFleets;
} else {
  ::OpexOpeningModelScan <- OpexAirScanRoutePlaneEngines;
  ::OpexAirScanRoutePlaneEngines = OpexCompareOpeningFleets;
}
