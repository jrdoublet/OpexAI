// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// estim_jeu 64. C121 already prices the two cargoes separately. Only the
// downstream fleet model needs the forecast in place of a population share.
// unionAllocated already includes routeDiv (air_coverage.nut).
function OpexJeuAirAttach(line, lineId, plan, result)
{
  OpexJeuAirBaseAttach(line, lineId, plan, result);
  if (line == null || plan == null || !("airRouteDemand" in plan)) return;
  local d = plan.airRouteDemand;
  plan.monthlyPax <- d.paxA + d.paxB;
  line.jeuMailMonthly <- d.mailA + d.mailB;
  if (DECISION_LOG) OpexDecide("ESTIM_JEU_AIR", "line=" + lineId
      + " pax=" + plan.monthlyPax + " mail=" + line.jeuMailMonthly);
}

// Keep the restored observations private to fleet pricing. Start clears the
// C121 cache after Load. Restoring it globally would affect engine selection.
OPEX_JEU_AIR_HOLDS <- {};

function OpexJeuAirSave()
{
  local data = this._jeuAirSaveBase();
  local holds = clone OPEX_JEU_AIR_HOLDS;
  foreach (engine, cap in OPEX_AIR_ENGINE_CAP_OBSERVED)
    if (cap.mail >= 0) holds.rawset(engine, cap.mail);
  data.jeuAirHolds <- holds;
  return data;
}

function OpexJeuAirLoad(version, data)
{
  this._jeuAirLoadBase(version, data);
  OPEX_JEU_AIR_HOLDS.clear();
  if (typeof data != "table" || !("jeuAirHolds" in data) || typeof data.jeuAirHolds != "table") return;
  foreach (engine, mail in data.jeuAirHolds)
    if (typeof engine == "integer" && engine >= 0 && typeof mail == "integer" && mail >= 0)
      OPEX_JEU_AIR_HOLDS.rawset(engine, mail);
}

// One fare per passenger is the fleet model's interface. Assume equal
// occupancy, bounded by the covered mail per passenger when quoting a line.
// Unknown holds earn nothing, as in C121 before the first purchase.
function OpexJeuAirFare(catalog, plane, distance, incomeDays)
{
  local fare = AICargo.GetCargoIncome(catalog.paxCargo, distance, incomeDays);
  if (!("mailCargo" in catalog) || catalog.mailCargo < 0 || !("capacity" in plane) || plane.capacity <= 0) return fare;
  local id = plane.id;
  local mail = id in OPEX_AIR_ENGINE_CAP_OBSERVED ? OPEX_AIR_ENGINE_CAP_OBSERVED[id].mail
      : (id in OPEX_JEU_AIR_HOLDS ? OPEX_JEU_AIR_HOLDS[id] : 0);
  if (mail <= 0) return fare;
  local ratio = mail.tofloat() / plane.capacity;
  if (("jeuMailRatio" in catalog) && catalog.jeuMailRatio < ratio) ratio = catalog.jeuMailRatio;
  if (ratio <= 0) return fare;
  local postal = AICargo.GetCargoIncome(catalog.mailCargo, distance, incomeDays);
  return postal > 0 ? fare + postal * ratio : fare;
}

// Selection and V252 must price the same covered mail. Keep the shared
// catalogue intact for the next line, including lines predating C121.
function OpexJeuAirLineCatalog(line, catalog)
{
  if (line == null || catalog == null || !("mailCargo" in catalog) || catalog.mailCargo < 0
      || !("jeuMailMonthly" in line) || !("airMonthlyPax" in line) || line.airMonthlyPax <= 0) return catalog;
  // OpexCatalog is a class instance and cannot take an extra slot.
  return { paxCargo = catalog.paxCargo, mailCargo = catalog.mailCargo,
      airPlaneChoicesByAirport = ("airPlaneChoicesByAirport" in catalog) ? catalog.airPlaneChoicesByAirport : null,
      jeuMailRatio = line.jeuMailMonthly.tofloat() / line.airMonthlyPax };
}

function OpexJeuAirChoose(line, catalog)
{
  return OpexJeuAirBaseChoose(line, OpexJeuAirLineCatalog(line, catalog));
}

function OpexJeuAirRenew(line, vehicle, engine, catalog, hangar, kDec = -1)
{
  if (("mailCargo" in catalog) && catalog.mailCargo >= 0 && AIVehicle.IsValidVehicle(vehicle)) {
    local old = AIVehicle.GetEngineType(vehicle);
    if (!(old in OPEX_AIR_ENGINE_CAP_OBSERVED) && !(old in OPEX_JEU_AIR_HOLDS)) {
      local hold = AIVehicle.GetCapacity(vehicle, catalog.mailCargo);
      if (hold >= 0) OPEX_JEU_AIR_HOLDS.rawset(old, hold);
    }
  }
  return OpexJeuAirBaseRenew(line, vehicle, engine, OpexJeuAirLineCatalog(line, catalog), hangar, kDec);
}

// V252 only. One model aircraft-year of prior exposure, then the actual
// receipts of this engine on this line. On a partial year only take a
// positive profit as evidence of delivery. Daily running cost is estimated
// pro rata (script/api/script_vehicle.cpp:366-385, OpenTTD 15.3).
function OpexJeuAirFleetFactor(line, engine, modelPerPlane)
{
  // Le renouvellement des avions uses demande la recette brute par avion sur une annee entiere.
  if (modelPerPlane == 1.0) return OpexJeuAirObservedFactor(line, engine, modelPerPlane);
  if (modelPerPlane <= 0) return 1.0;
  local today = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(today);
  local start = AIDate.GetDate(year, 1, 1);
  local previous = AIDate.GetDate(year - 1, 1, 1);
  local days = AIDate.GetDate(year + 1, 1, 1) - start;
  local real = modelPerPlane.tofloat();
  local exposure = 1.0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetEngineType(v) != engine) continue;
    local age = AIVehicle.GetAge(v);
    local run = AIVehicle.GetRunningCost(v);
    if (age <= 0 || run < 0) continue;
    local elapsed = today - start;
    if (age > elapsed) {
      local priorDays = age - elapsed;
      local full = age >= today - previous;
      local profit = AIVehicle.GetProfitLastYear(v);
      if (full || profit > 0) {
        local share = full ? 1.0 : priorDays.tofloat() / (start - previous);
        local gross = profit + run * share;
        if (gross > 0) real += gross;
        exposure += share;
      }
    }
    if (elapsed > age) elapsed = age;
    if (elapsed <= 0) continue;
    local profit = AIVehicle.GetProfitThisYear(v);
    if (profit <= 0) continue;
    local share = elapsed.tofloat() / days;
    real += profit + run * share;
    exposure += share;
  }
  return real / (modelPerPlane * exposure);
}

// An explicit air_estim_ligne=0 must not bring the old 2.00 prior back.
// Install only the missing hooks (age and road may already wrap accumulation).
if (!("OpexAirLineEstimateInstall" in this)) require("air_estim_ligne.nut");
if (!(AIR_ESTIM_LIGNE & 2)) {
  // The rail pool consumes pending observations once. Split air from the
  // other modes downstream of that publication, as at normal startup.
  local publish = OpexEstimPublishRevenueFactors;
  OpexAirLineEstimateInstall(2);
  if ("OpexEstimPublishRevenueFactorsBeforePool" in this) {
    OpexEstimPublishRevenueFactorsPreByLine = OpexEstimPublishRevenueFactorsBeforePool;
    OpexEstimPublishRevenueFactorsBeforePool = OpexEstimPublishRevenueFactorsByLine;
    OpexEstimPublishRevenueFactors = publish;
  }
}
if (!(AIR_ESTIM_LIGNE & 4)) OpexAirLineEstimateInstall(4);
OpexJeuAirBaseAttach <- OpexAirAttachLineEconShadow;
OpexAirAttachLineEconShadow = OpexJeuAirAttach;
OpexAirFarePerPax = OpexJeuAirFare;
OpexJeuAirBaseChoose <- OpexAirBestEngineForLine;
OpexAirBestEngineForLine = OpexJeuAirChoose;
OpexJeuAirBaseRenew <- OpexEstimAirRenewProject;
OpexEstimAirRenewProject = OpexJeuAirRenew;
OpexJeuAirObservedFactor <- OpexAirLineEstimateFleetModelFactor;
OpexAirLineEstimateFleetModelFactor = OpexJeuAirFleetFactor;
OpexAI._jeuAirSaveBase <- OpexAI.Save;
OpexAI.Save <- OpexJeuAirSave;
OpexAI._jeuAirLoadBase <- OpexAI.Load;
OpexAI.Load <- OpexJeuAirLoad;
