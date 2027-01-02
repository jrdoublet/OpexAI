// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Un renfort doit couvrir ses frais sur un aller-retour avec ce qui
// attend au chargement, apres deduction des places encore libres.
function OpexRoadTruckLoad(line, waiting, vehicles, money, cap)
{
  if (waiting <= 0 || vehicles.len() >= cap || !("predOneWayDays" in line)
      || line.predOneWayDays == null || line.predOneWayDays <= 0
      || !("distance" in line) || line.distance <= 0) return false;
  local engine = null;
  local capacity = 0;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_ROAD) continue;
    local room = AIVehicle.GetCapacity(v, line.cargo);
    local load = AIVehicle.GetCargoLoad(v, line.cargo);
    if (room <= 0 || load < 0 || load > room) return false;
    waiting -= room - load;
    if (waiting <= 0) return false;
    // Le premier camion sert aussi de modele au depot.
    if (engine == null) {
      engine = AIVehicle.GetEngineType(v);
      capacity = room;
    }
  }
  if (engine == null || !AIEngine.IsBuildable(engine)) return false;
  local price = AIEngine.GetPrice(engine);
  local life = AIEngine.GetMaxAge(engine);
  local running = AIEngine.GetRunningCost(engine);
  if (price <= 0 || money < price || life <= 0 || running < 0) return false;
  local days = line.predOneWayDays;
  local fare = OpexCargoIncomeUnit(line.cargo, line.distance, OpexCeilDiv(days, 1));
  local carried = waiting < capacity ? waiting : capacity;
  local cost = 2 * days * (running / 365.0 + price.tofloat() / life);
  return carried * fare > cost && money - price >= OpexCityFeederCashReserve(engine);
}
