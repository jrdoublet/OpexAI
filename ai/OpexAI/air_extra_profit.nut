// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Additionner les frequences et les places des avions reels. Le tarif moyen
// est pondere par les places offertes, y compris si les vitesses different.
function OpexAircraftService(catalog, airport, distance, engine, seats)
{
  if (seats <= 0) return null;
  local trip = OpexAirTripModel(AIEngine.GetMaxSpeed(engine), seats, distance, engine, airport);
  if (trip.capacityPerPlane <= 0 || trip.roundTripDays <= 0) return null;
  local fare = OpexAirFarePerPax(catalog, {id=engine}, distance, OpexCeilDiv(trip.oneWayDays, 1));
  return { frequency=1.0 / trip.roundTripDays, seats=trip.capacityPerPlane,
      receipts=trip.capacityPerPlane * fare };
}

function OpexAircraftRevenue(monthly, frequency, seats, receipts)
{
  local offered = monthly * OpexStationRatingForHeadway(1.0 / frequency) / 100.0;
  local carried = (offered < seats ? offered : seats).tointeger();
  return (12 * carried * (receipts / seats)).tointeger();
}

function OpexAirExtraProfit(line, catalog, have, neighbours)
{
  if (line == null || catalog == null || have <= 0 || !("vehicles" in line)
      || line.vehicles == null || line.vehicles.len() != have || !("cargo" in line)
      || !("stationA" in line) || !("stationB" in line)
      || !AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return null;
  if (OpexAirLastGrowthLost(line)) return null;

  local a = AIAirport.GetAirportType(line.stationA);
  local b = AIAirport.GetAirportType(line.stationB);
  if (!OpexAirTypeKnown(a) || !OpexAirTypeKnown(b)) return null;
  local airport = (a == AIAirport.AT_SMALL || a == AIAirport.AT_COMMUTER) ? a
      : ((b == AIAirport.AT_SMALL || b == AIAirport.AT_COMMUTER) ? b : a);
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null
      || !(airport in catalog.airPlaneChoicesByAirport) || catalog.airPlaneChoicesByAirport[airport] == null) return null;
  local origin = ("originA" in line) && AIAirport.IsAirportTile(line.originA) ? line.originA : line.stationA;
  local hangar = AIAirport.GetHangarOfAirport(origin);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) return null;
  local distance = ("distance" in line && line.distance > 0) ? line.distance
      : AIMap.DistanceManhattan(line.stationA, line.stationB);
  if (distance <= 0) return null;

  local monthly = ("airMonthlyPax" in line && line.airMonthlyPax > 0) ? line.airMonthlyPax
      : (("monthlyPax" in line) ? line.monthlyPax : 0);
  // Apres agrandissement la prevision est inconnue, mais le devis du renfort
  // vient d'etre refait. Comme sur une piste partagee, ne l'appliquer
  // qu'au modele et a l'effectif qui ont servi a le calculer.
  local needQuote = neighbours > 0 || monthly <= 0;
  local quote = needQuote ? OpexAirOriginalMargin(line, catalog, have, neighbours) : null;
  if (needQuote && (quote == null || quote.source != "air_trip_model"
      || !("planeId" in line) || line.planeId != quote.engine)) return null;
  local frequency = 0.0, seats = 0.0, receipts = 0.0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
        || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) return null;
    local engine = AIVehicle.GetEngineType(v);
    if (quote != null) {
      if (engine != quote.engine) return null;
      continue;
    }
    local service = OpexAircraftService(catalog, airport, distance, engine, AIVehicle.GetCapacity(v, line.cargo));
    if (service == null) return null;
    frequency += service.frequency;
    seats += service.seats;
    receipts += service.receipts;
  }
  local before = quote == null ? OpexAircraftRevenue(monthly, frequency, seats, receipts) : 0;
  local best = null;
  foreach (plane in catalog.airPlaneChoicesByAirport[airport]) {
    local engine = plane.id;
    if (quote != null && engine != quote.engine) continue;
    if (!AIEngine.IsValidEngine(engine) || !AIEngine.IsBuildable(engine)
        || !OpexAirPlaneInRange(plane, distance) || !AIEngine.CanRefitCargo(engine, line.cargo)
        || !OpexAirAirportAcceptsPlane(a, plane.planeType) || !OpexAirAirportAcceptsPlane(b, plane.planeType)) continue;
    local capacity = AIVehicle.GetBuildWithRefitCapacity(hangar, engine, line.cargo);
    if (capacity <= 0) continue;
    local price = OpexAirReinforcementCost(line, hangar, engine, AIEngine.GetPrice(engine));
    if (price == null || price <= 0) continue;
    local revenue;
    if (quote != null) {
      revenue = quote.revenue;
    } else {
      local extra = OpexAircraftService(catalog, airport, distance, engine, capacity);
      if (extra == null) continue;
      local after = OpexAircraftRevenue(monthly, frequency + extra.frequency,
          seats + extra.seats, receipts + extra.receipts);
      revenue = ((after - before) * ESTIM_K_R.air).tointeger();
    }
    local running = AIEngine.GetRunningCost(engine);
    local amort = price / OpexAirPlaneLifeYears(plane);
    local profit = revenue - running - amort;
    if (running < 0 || profit <= 0) continue;
    if (best == null || profit > best.profit || (profit == best.profit && price < best.price))
      best = { revenue=revenue, running=running, amort=amort, profit=profit,
          price=price, engine=engine, baseVehicles=have, source=quote != null ? quote.source : "physical" };
  }
  return best;
}

::OpexAirOriginalMargin <- OpexAirMarginalNextPlane;
::OpexAirMarginalNextPlane = OpexAirExtraProfit;

// Le renfort peut avoir une cabine plus petite que les autres avions.
// Au renouvellement, le devis homogene suppose alors toute la flotte
// equipee de petites cabines. A vitesse identique, la frequence et le
// tarif ne changent pas. Si les places reelles couvrent deja la demande,
// agrandir la derniere cabine ne rapporte rien. Garder le devis des lots.
function OpexAircraftRenewSingle(line, vehicle, target, catalog, hangar, kDec = -1)
{
  local quote = OpexAircraftRenewBeforeExtra(line, vehicle, target, catalog, hangar, kDec);
  if (quote == null || quote.deltaP <= 0 || quote.deltaE + quote.deltaA < 0
      || line.vehicles.len() < 2) return quote;
  local old = AIVehicle.GetEngineType(vehicle);
  local speed = AIEngine.GetMaxSpeed(old);
  if (old == target || speed != AIEngine.GetMaxSpeed(target)) return quote;
  local cargo = ("cargo" in line) ? line.cargo : catalog.paxCargo;
  local seats = 0;
  local found = false;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) return quote;
    local state = AIVehicle.GetState(v);
    if (state == AIVehicle.VS_CRASHED || state == AIVehicle.VS_STOPPED
        || state == AIVehicle.VS_IN_DEPOT) return quote;
    if (v == vehicle) found = true;
    else if (AIVehicle.GetEngineType(v) != target) return quote;
    local capacity = AIVehicle.GetCapacity(v, cargo);
    if (capacity <= 0) return quote;
    seats += capacity;
  }
  if (!found) return quote;
  local monthly = ("airMonthlyPax" in line && line.airMonthlyPax > 0) ? line.airMonthlyPax : line.monthlyPax;
  local distance = ("distance" in line && line.distance > 0)
      ? line.distance : AIMap.DistanceManhattan(line.stationA, line.stationB);
  local trip = OpexAirTripModel(speed, seats, distance, old, AIAirport.GetAirportType(line.stationA));
  local rating = OpexStationRatingForHeadway(trip.roundTripDays / line.vehicles.len());
  local offered = (monthly * rating / 100.0).tointeger();
  return trip.capacityPerPlane >= offered ? null : quote;
}

if ("OpexEstimAirRenewProject" in this) {
  ::OpexAircraftRenewBeforeExtra <- OpexEstimAirRenewProject;
  ::OpexEstimAirRenewProject = OpexAircraftRenewSingle;
}
