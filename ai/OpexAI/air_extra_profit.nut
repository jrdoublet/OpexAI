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

  // A un aeroport partage, seule la marge du plan d'ouverture tient compte
  // des autres lignes. Elle ne s'applique pas a un autre modele.
  local shared = neighbours > 0 ? OpexAirOriginalMargin(line, catalog, have, neighbours) : null;
  if (neighbours > 0 && (shared == null || !("planeId" in line) || line.planeId != shared.engine))
    return null;
  local monthly = ("airMonthlyPax" in line && line.airMonthlyPax > 0) ? line.airMonthlyPax
      : (("monthlyPax" in line) ? line.monthlyPax : 0);
  if (shared == null && monthly <= 0) return null;
  local frequency = 0.0, seats = 0.0, receipts = 0.0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
        || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) return null;
    local engine = AIVehicle.GetEngineType(v);
    if (shared != null) {
      if (engine != shared.engine) return null;
      continue;
    }
    local service = OpexAircraftService(catalog, airport, distance, engine, AIVehicle.GetCapacity(v, line.cargo));
    if (service == null) return null;
    frequency += service.frequency;
    seats += service.seats;
    receipts += service.receipts;
  }
  local before = shared == null ? OpexAircraftRevenue(monthly, frequency, seats, receipts) : 0;
  local best = null;
  foreach (plane in catalog.airPlaneChoicesByAirport[airport]) {
    local engine = plane.id;
    if (shared != null && engine != shared.engine) continue;
    if (!AIEngine.IsValidEngine(engine) || !AIEngine.IsBuildable(engine)
        || !OpexAirPlaneInRange(plane, distance) || !AIEngine.CanRefitCargo(engine, line.cargo)
        || !OpexAirAirportAcceptsPlane(a, plane.planeType) || !OpexAirAirportAcceptsPlane(b, plane.planeType)) continue;
    local capacity = AIVehicle.GetBuildWithRefitCapacity(hangar, engine, line.cargo);
    if (capacity <= 0) continue;
    local price = OpexAirReinforcementCost(line, hangar, engine, AIEngine.GetPrice(engine));
    if (price == null || price <= 0) continue;
    local revenue;
    if (shared != null) {
      revenue = shared.revenue;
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
          price=price, engine=engine, baseVehicles=have, source=shared != null ? shared.source : "physical" };
  }
  return best;
}

::OpexAirOriginalMargin <- OpexAirMarginalNextPlane;
::OpexAirMarginalNextPlane = OpexAirExtraProfit;
