// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Sur une ligne de fret, seule la gare de chargement mesure le service.
// L'appelant exclut deja tout vehicule a l'arret, donc un clone reste au depot.
function OpexRoadFreightRatingNeedsTruck(line, stationA, vehicles, have, cap, money)
{
  // vehCount peut etre en retard sur la flotte : ne corriger que ce critere,
  // pour laisser les ventes et les autres achats sur l'effectif historique.
  if (vehicles.len() > have) have = vehicles.len();
  if (have >= cap) return false;
  if (have <= 0 || !AIStation.IsValidStation(stationA)
      || !AIStation.HasCargoRating(stationA, line.cargo)) return false;
  local rating = AIStation.GetCargoRating(stationA, line.cargo);
  if (rating < 0) return false;
  // Anciennes sauvegardes sans duree : note de calibration du modele.
  local equilibrium = STATION_RATING_PCT;
  if (("predOneWayDays" in line) && line.predOneWayDays > 0)
    equilibrium = OpexStationRatingForHeadway(2.0 * line.predOneWayDays / have);
  if (rating >= equilibrium) return false;

  // Meme camion modele que le clonage dans OpexRoadRefleet.
  foreach (vehicle in vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetVehicleType(vehicle) != AIVehicle.VT_ROAD) continue;
    local engine = AIVehicle.GetEngineType(vehicle);
    local price = AIEngine.GetPrice(engine);
    if (price <= 0 || money < price) return false;
    return money - price >= OpexCityFeederCashReserve(engine);
  }
  return false;
}

// Les options ROAD1Y installent normalement la methode speciale des Start.
// Sinon, un marqueur reconcilie apres Load y conduit apres les deux nettoyages.
function OpexRoadNoteRefleet(year)
{
  if (this._lines != null) {
    OpexAirportRailFeederRecover(this);
    OpexAirportFeederRecover(this);
  }
  return this._roadNoteLines(year, ROAD_SAVED_STOPS_ACTIVE);
}

function OpexRefleetRoadLinesRated(year)
{
  return this._roadNoteLines(year, true);
}

require("road_note_lines.nut");
OpexAI._refleetRoadLines <- (ROAD_BUS_EXTRA_STOPS_MAX > 0 || ROAD_MAIL_ON_PAX_ENABLED)
    ? OpexRefleetRoadLinesRated : OpexRoadNoteRefleet;
