// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// La navette de l'aeroport ouvre chaque arret avec un seul vehicule.
// La visite mensuelle du centre peut toujours acheter la paire.
function OpexShuttleOpeningQuote(catalog, cargo, engine, newStop, newHub, newDepot)
{
  local quote = OpexCentrePairQuote(catalog, cargo, engine, newStop, newHub, newDepot);
  if (!OPEX_AIR_TOWN_SHUTTLE.serving) return quote;
  return quote - (CENTRE_FEEDER_OPENING - 1) * AIEngine.GetPrice(engine);
}

::OpexCentrePairQuote <- OpexCityFeederCentreQuote;
::OpexCityFeederCentreQuote = OpexShuttleOpeningQuote;
