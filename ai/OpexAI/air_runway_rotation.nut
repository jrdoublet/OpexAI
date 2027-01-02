// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Chaque appareil, postal compris, occupe la piste une fois par rotation.
// Grouper les moteurs et additionner dans un ordre fixe, meme en flottants.
function OpexRunwayFleet(line)
{
  local pax = ("vehicles" in line) && line.vehicles != null ? line.vehicles
      : (("vehicle" in line) ? [line.vehicle] : []);
  local counts = {};
  local models = [];
  local planes = 0;
  foreach (fleet in [pax, ("mailPlanes" in line) ? line.mailPlanes : null]) {
    if (fleet == null) continue;
    foreach (v in fleet) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      local engine = AIVehicle.GetEngineType(v);
      if (!AIEngine.IsValidEngine(engine)) continue;
      if (!(engine in counts)) {
        counts.rawset(engine, 0);
        models.append(engine);
      }
      counts[engine]++;
      planes++;
    }
  }
  if (models.len() > 1) models.sort();
  return { counts = counts, models = models, planes = planes };
}

function OpexAirRunwayRotation(speed, capacity, distance, engineId, airportType)
{
  local line = this.route;
  local fleet = OpexRunwayFleet(line);
  if (!fleet.planes) {
    // Aucun appareil en service : le premier accidente n'est pas le modele
    // de secours. Reprendre le repli catalogue de OpexAirCadenceCap.
    local fallback = ("plane" in this.catalog) && this.catalog.plane != null ? this.catalog.plane.speed : 1;
    return ::OpexAirTripModel(fallback / 4.0, capacity, distance, engineId, airportType);
  }
  local a = line.stationA;
  local b = line.stationB;
  local airports = a != null && b != null && AIAirport.IsAirportTile(a) && AIAirport.IsAirportTile(b);
  local typeA = airports ? AIAirport.GetAirportType(a) : null;
  local typeB = airports ? AIAirport.GetAirportType(b) : null;
  local rate = 0.0;
  foreach (engine in fleet.models) {
    // GetMaxSpeed tient deja compte de plane_speed. Sans les aeroports,
    // garder le modele de repli du plafond historique pour chaque moteur.
    local trip = airports ? OpexAirPhysicalOneWayDays(distance, engine, typeA, typeB) : null;
    local days = trip != null ? 2.0 * trip.oneWayDays
        : ::OpexAirTripModel(AIEngine.GetMaxSpeed(engine) / 4.0, capacity,
            distance, engineId, airportType).roundTripDays;
    if (fleet.models.len() == 1) return { roundTripDays = days };
    rate += fleet.counts[engine] / days;
  }
  // La rotation equivalente de N avions doit donner N / T = somme(1 / Ti).
  return { roundTripDays = fleet.planes / rate };
}

function OpexAirFleetByRotation(line, catalog, lines, routesIndex = null)
{
  // Conserver le partage des pistes, leur cadence et les bornes par ligne.
  local view = { route = line, catalog = catalog, cap = OpexAirCapBeforeRotation,
      OpexAirTripModel = OpexAirRunwayRotation };
  return view.cap(line, catalog, lines, routesIndex);
}

::OpexAirCapBeforeRotation <- OpexAirCadenceCap;
::OpexAirCadenceCap = OpexAirFleetByRotation;

// La garde commune, lorsque l'emprunt court, mesure les passages avec
// son propre modele. Garder son index journalier et l'ajout a la livraison.
// Remplacer seulement le moteur representatif et sa rotation dans l'index.
function OpexRunwayIndexEngine(line)
{
  this.fleet = OpexRunwayFleet(line);
  return this.fleet.planes > 0 ? this.fleet.models[0] : -1;
}

function OpexRunwayIndexTrip(engine, a, b)
{
  local fleet = this.fleet;
  if (fleet.models.len() == 1) return ::OpexAirCadenceSumRoundTrip(engine, a, b);
  local rate = 0.0;
  foreach (model in fleet.models)
    rate += fleet.counts[model] / ::OpexAirCadenceSumRoundTrip(model, a, b);
  return fleet.planes / rate;
}

function OpexRunwayIndex(lines)
{
  local view = { index = OpexRunwayPreviousIndex, fleet = null,
      OpexAirCadenceSumLineEngine = OpexRunwayIndexEngine,
      OpexAirCadenceSumRoundTrip = OpexRunwayIndexTrip };
  // Le parcours peut durer plus d'une journee. La cle du debut serait
  // deja perimee a la premiere livraison. Ne pas prolonger une relecture.
  local previous = AIR_CADENCE_SUM_INDEX;
  local index = view.index(lines);
  if (index != previous) ::AIR_CADENCE_SUM_KEY = AIDate.GetCurrentDate() + "|" + lines.len();
  return index;
}

// Avant le choix du moteur, ne refuser que si meme l'avion le moins
// frequent de la ligne ne tient pas. L'achat verifie le moteur retenu.
function OpexRunwayPreviewEngine(line)
{
  if (AICompany.GetLoanAmount() <= 0) return -1;
  local fleet = OpexRunwayFleet(line);
  local engine = -1;
  local longest = 0.0;
  foreach (model in fleet.models) {
    local days = OpexAirCadenceSumRoundTrip(model, line.stationA, line.stationB);
    if (days > longest) {
      engine = model;
      longest = days;
    }
  }
  return engine;
}

if ("OpexAirCadenceSumIndex" in this) {
  ::OpexRunwayPreviousIndex <- OpexAirCadenceSumIndex;
  ::OpexAirCadenceSumIndex = OpexRunwayIndex;
  ::OpexAirCadenceSumLineEngine = OpexRunwayPreviewEngine;
}

// Retirer un postal lent raccourcit la rotation moyenne et peut faire
// disparaitre le creneau vise. Si les voyageurs seuls saturent deja
// la piste, garder tout sous-ensemble des postaux ajoute de la frequence.
// Sinon laisser la revue ordinaire liberer les places une par une.
function OpexRunwayReleaseForPassengers(line, catalog, routesIndex, have, cap)
{
  if (AIR_MAIL_STATE.release != null || have >= cap) return;
  if (have > 0 && routesIndex != null) {
    local passengers = clone line;
    passengers.mailPlanes <- [];
    if (have >= OpexAirCadenceCap(passengers, catalog, null, routesIndex)) return;
  }
  OpexRunwayReleaseBeforeRotation(line, catalog, routesIndex, have, cap);
}

if ("OpexAirMailPaxBlocked" in this) {
  ::OpexRunwayReleaseBeforeRotation <- OpexAirMailPaxBlocked;
  ::OpexAirMailPaxBlocked = OpexRunwayReleaseForPassengers;
}
