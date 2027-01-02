// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Rank replacement models with the same fleet size as the marginal
// project. Keep the catalogue, hangar checks and tie breaker intact.
function OpexRenewFleetEconomics(catalog, airport, plane, distance, monthly,
    maintenance, capital, newAirports, padding, single)
{
  return ::OpexAirEconomics(catalog, airport, plane, distance, monthly,
      maintenance, capital, newAirports, padding, this.count);
}

function OpexRenewFleetChoice(line, catalog)
{
  if (line == null || !("vehicles" in line) || line.vehicles == null || line.vehicles.len() <= 1)
    return OpexRenewSingleChoice(line, catalog);
  local scope = { OpexAirEconomics = OpexRenewFleetEconomics, count = line.vehicles.len() };
  return OpexRenewSingleChoice.bindenv(scope)(line, catalog);
}

// Both monthly and new-model visits share this entry point. Growth and
// crash replacement also call the selector, outside the visit.
function OpexRenewVisitByFleet(ym, previous, cache, stats)
{
  local original = OpexAirBestEngineForLine;
  ::OpexAirBestEngineForLine = OpexRenewFleetChoice;
  local result = null;
  try {
    result = this._renewVisitBeforeFleet(ym, previous, cache, stats);
  } catch (err) {
    ::OpexAirBestEngineForLine = original;
    throw err;
  }
  ::OpexAirBestEngineForLine = original;
  return result;
}

::OpexRenewSingleChoice <- OpexAirBestEngineForLine;
OpexAI._renewVisitBeforeFleet <- OpexAI._renewVisit;
OpexAI._renewVisit <- OpexRenewVisitByFleet;
