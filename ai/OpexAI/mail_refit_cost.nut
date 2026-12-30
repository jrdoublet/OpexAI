// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Comparer les avions postaux en service aux achats proposes au meme prix,
// transformation pour le courrier comprise. Un devis par modele suffit.
function OpexMailReturnWithRefit(lines, now)
{
  local mail = OpexCatchmentFindCargo(AICargo.CC_MAIL);
  local yearStart = AIDate.GetDate(AIDate.GetYear(now) - 1, 1, 1);
  local models = {}, fleet = [];
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (!("mailPlanes" in line) || line.mailPlanes == null) continue;
    for (local j = 0; j < line.mailPlanes.len(); j++) {
      local v = line.mailPlanes[j];
      if (!AIVehicle.IsValidVehicle(v) || now - AIVehicle.GetAge(v) > yearStart) continue;
      local engine = AIVehicle.GetEngineType(v);
      if (!(engine in models)) {
        local model = { id = engine, profit = 0.0, count = 0, hangar = -1 };
        models.rawset(engine, model);
        fleet.append(model);
      }
      local model = models[engine];
      model.profit += AIVehicle.GetProfitLastYear(v);
      model.count++;
      // Si cet aeroport a disparu, chercher un hangar sur la ligne suivante.
      if (model.hangar < 0) model.hangar = OpexAirMailHangar(line);
    }
  }
  local gain = 0.0, capital = 0, n = 0;
  for (local i = 0; i < fleet.len(); i++) {
    local model = fleet[i];
    local price = 0;
    if (model.hangar >= 0 && mail != null && AIEngine.IsBuildable(model.id))
      price = OpexAirMailTestBuildCost(model.hangar, model.id, mail);
    // Garder le prix catalogue si le modele a disparu ou si le devis echoue.
    if (price <= 0) price = AIEngine.GetPrice(model.id);
    if (price <= 0) continue;
    gain += model.profit - model.count * price.tofloat() / OpexAirPlaneLifeYears(model);
    capital += model.count * price;
    n += model.count;
  }
  return { n = n, ret = capital > 0 ? gain / capital : 0.0 };
}

::OpexMailQueueObservedReturn = OpexMailReturnWithRefit;
