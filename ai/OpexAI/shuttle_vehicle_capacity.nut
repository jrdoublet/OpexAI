// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Un renfort doit pouvoir partir plein avec le modele en vente au depot.
function OpexShuttleLoadAtDepot(stock, capacity, ...)
{
  if (!vargc) return OpexShuttleOpeningLoad(stock, capacity);
  local line = vargv[0], owner = vargv[1];
  if (stock.waiting <= stock.room) return false;
  local engines = owner._catalog.roadEngineByCargo;
  local engine = (line.cargo in engines) ? engines[line.cargo] : null;
  if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)) return false;
  capacity = AIVehicle.GetBuildWithRefitCapacity(line.depot, engine.id, line.cargo);
  return OpexShuttleOpeningLoad(stock, capacity);
}

::OpexShuttleOpeningLoad <- OpexCityFeederNeedsExpansion;
::OpexCityFeederNeedsExpansion = OpexShuttleLoadAtDepot;
