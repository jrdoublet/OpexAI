// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Bit 8. rail_loco_swap applique deja le rapport des plans au brut observe.
 * Les ponts et statues partent aussi du brut (ou d'une prediction de secours).
 * Les voitures evaluent des places marginales, sans modele du train courant.
 * Sans observation comparable, identite. Ne pas importer le profil d'ouverture.
 * Une statue mixte garde les coefficients des autres modes. */
function OpexJeuRailProject(mode, deltaR, deltaE, deltaA, deltaC, kDec = -1, modeRevenues = null, distance = 0)
{
  if (mode == "rail" && modeRevenues == null) modeRevenues = { observed = deltaR };
  else if (modeRevenues != null && ("rail" in modeRevenues)) {
    modeRevenues = clone modeRevenues;
    modeRevenues.rawset("observed", modeRevenues.rail + (("observed" in modeRevenues) ? modeRevenues.observed : 0));
    delete modeRevenues.rail;
  }
  return OpexJeuProjectBefore(mode, deltaR, deltaE, deltaA, deltaC, kDec, modeRevenues, distance);
}

/* Comparer deux compositions sur la meme demande. L'observation appartient
 * au vehicule evalue. Une annee partielle ne mesure pas son debit annuel.
 * Aucun cumul de pose n'a pour denominateur le plan courant de V257/V284. */
function OpexJeuRailGain(vehicle, current, target, running, line = null, add = false)
{
  local gain = target - current;
  if (current <= 0) return gain;
  local date = AIDate.GetCurrentDate();
  // V257 filtre deja les jeunes rames. Pour V284, distinguer demande
  // partagee et agrandissement (seul ce dernier lit les arrivees).
  local group = line == null ? null : OpexJeuGrowBands[add ? 1 : 0];
  if (date - AIVehicle.GetAge(vehicle) > AIDate.GetDate(AIDate.GetYear(date) - 1, 1, 1)) {
    if (group == null || group.rows.len() == 0) return gain;
    if (!(line.distance in group.memo))
      group.memo.rawset(line.distance, OpexRailPoolEstimateBandFactor(line.distance, group.rows, 1.0));
    return gain * group.memo[line.distance];
  }
  local gross = AIVehicle.GetProfitLastYear(vehicle) + running;
  if (group != null && ("lineId" in line) && current >= 1) {
    local id = line.lineId;
    local prev = (id in group.at) ? group.rows[group.at[id]] : null;
    if (prev == null || prev[1] != gross || prev[2] != current.tointeger()) {
      OpexJeuGrowRecord(group, [line.distance, gross > 0 ? gross : 0, current.tointeger(), id]);
    }
  }
  return gross > 0 ? gain * (gross.tofloat() / current) : 0.0;
}

// Une observation par ligne, pas une par moteur essaye. Seules les lignes
// d'entiers sont persistantes. Reconstruire index et cache a la reprise.
function OpexJeuGrowRecord(group, row)
{
  local id = row[3];
  if (id in group.at) group.rows[group.at[id]] = row;
  else {
    group.at.rawset(id, group.rows.len());
    group.rows.append(row);
  }
  group.memo = {};
}

function OpexJeuGrowReset()
{
  return [{ rows = [], at = {}, memo = {} }, { rows = [], at = {}, memo = {} }];
}

function OpexJeuGrowSave()
{
  local data = this._jeuGrowSaveBase();
  local g = OpexJeuGrowBands;
  if (g[0].rows.len() || g[1].rows.len()) data.jeuGrow <- [clone g[0].rows, clone g[1].rows];
  return data;
}

function OpexJeuGrowLoad(version, data)
{
  this._jeuGrowLoadBase(version, data);
  ::OpexJeuGrowBands = OpexJeuGrowReset();
  if (typeof data != "table" || !("jeuGrow" in data)
      || typeof data.jeuGrow != "array" || data.jeuGrow.len() != 2) return;
  foreach (i, rows in data.jeuGrow) {
    if (typeof rows != "array") continue;
    foreach (r in rows) {
      if (typeof r != "array" || r.len() != 4 || typeof r[0] != "integer" || r[0] <= 0
          || typeof r[1] != "integer" || r[1] < 0 || typeof r[2] != "integer" || r[2] <= 0
          || typeof r[3] != "integer") continue;
      OpexJeuGrowRecord(OpexJeuGrowBands[i], r);
    }
  }
}

function OpexJeuLocoReplaceProject(current, target, oldVehicle, sale, line)
{
  if (current == null || target == null || sale == null || line == null
      || current.revenue <= 0) return null;
  local years = AIEngine.GetMaxAge(target.loco.id).tofloat() / 366.0;
  if (years <= 0) return null;
  local netPrice = target.price - sale;
  if (netPrice < 0) netPrice = 0;
  local running = AIVehicle.GetRunningCost(oldVehicle);
  return OpexEstimVProject("rail", OpexJeuRailGain(oldVehicle, current.revenue, target.revenue, running),
      target.running - running,
      netPrice / years, netPrice, -1, null, line.distance);
}
function OpexJeuRailGrowProject(line, vehicle, wagon, number, loco, add, waiting, loopCost, kDec = -1)
{
  local oldLoco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(vehicle), line.cargo, false);
  local oldNumber = AIVehicle.GetNumWagons(vehicle) - 1;
  if (oldNumber < 1 || oldLoco == null || loco == null) return null;
  local wagonLimits = OpexLocoReplaceWagonSpeedLimit();
  local serviceSpeed = OpexLocoReplaceConsistSpeed(oldLoco, wagon, wagonLimits);
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station)) return null;
  local rating = AIStation.GetCargoRating(station, line.cargo);
  if (rating < 0) return null;
  local monthly = ("monthly" in line && line.monthly > 0) ? line.monthly : 0;
  if (("predCarried" in line) && line.predCarried > monthly) monthly = line.predCarried;
  monthly += waiting.tofloat() / 12.0; // stock etale sur une annee.
  /* RAIL-GROW : la demande d'une rame saturee n'est pas ce qu'elle emporte deja. */
  if (!add) {
    local real = OpexRailGrowMonthly(line);
    if (real > monthly) monthly = real;
  }
  if (monthly <= 0) return null;
  local current = OpexLocoReplaceEvalPlan(line, oldLoco, wagon, oldNumber, monthly, rating,
      serviceSpeed, wagonLimits);
  local targetRating = rating;
  if (add) {
    local oneWay = line.distance.tofloat() / (0.036 * loco.speed);
    local better = OpexStationRatingForHeadway(oneWay);
    if (better > targetRating) targetRating = better;
  }
  local target = OpexLocoReplaceEvalPlan(line, loco, wagon, number,
      add ? monthly / 2.0 : monthly, targetRating, serviceSpeed, wagonLimits);
  if (current == null || target == null) return null;
  local oldRunning = AIVehicle.GetRunningCost(vehicle);
  local newRevenue = target.revenue;
  local newRunning = target.running;
  if (add) {
    /* La premiere rame garde son moteur. Le service futur est donc un vieux
     * train et un nouveau, evalues a la meme demande et au meme headway. */
    local existing = OpexLocoReplaceEvalPlan(line, oldLoco, wagon, oldNumber,
        monthly / 2.0, targetRating, serviceSpeed, wagonLimits);
    if (existing == null) return null;
    newRevenue += existing.revenue;
    newRunning += oldRunning;
  }
  local sale = add ? 0 : AIVehicle.GetCurrentValue(vehicle);
  if (sale < 0) sale = 0;
  local netVehiclePrice = target.price - sale;
  if (netVehiclePrice < 0) netVehiclePrice = 0;
  /* GetLifeLengthInDays vaut
   * annees * DAYS_IN_LEAP_YEAR (366, engine.cpp) : diviser par l'annee civile
   * ferait varier l'amortissement entre 1971 et 1972. Age nul : candidat exclu. */
  local maxAge = AIEngine.GetMaxAge(loco.id);
  if (maxAge <= 0) return null;
  const RAIL_ENGINE_LIFE_YEAR_DAYS = 366.0;
  local years = maxAge.tofloat() / RAIL_ENGINE_LIFE_YEAR_DAYS;
  if (years <= 0) return null;
  return OpexEstimVProject("rail", OpexJeuRailGain(vehicle, current.revenue, newRevenue, oldRunning, line, add),
      newRunning - oldRunning, netVehiclePrice / years, netVehiclePrice + loopCost,
      kDec, null, line.distance);
}

if ((ESTIM_JEU & 8) != 0) {
  if (!("OpexRailPoolEstimateBandFactor" in this)) require("rail_estim_vivier.nut");
  ::OpexJeuGrowBands <- OpexJeuGrowReset();
  OpexAI._jeuGrowSaveBase <- OpexAI.Save;
  OpexAI.Save <- OpexJeuGrowSave;
  OpexAI._jeuGrowLoadBase <- OpexAI.Load;
  OpexAI.Load <- OpexJeuGrowLoad;
  ::OpexJeuProjectBefore <- OpexEstimVProject;
  ::OpexEstimVProject = OpexJeuRailProject;
  ::OpexEstimLocoReplaceProject = OpexJeuLocoReplaceProject;
  ::OpexEstimRailGrowProject = OpexJeuRailGrowProject;
}

// Les bornes de recette sont installees par le dernier chargeur des paliers.
function OpexJeuRailLoadTiers()
{
  OpexJeuRailLoadTiersBase();
  require("estim_jeu_cycle.nut");
  if (ESTIM_JEU & 1) require("estim_jeu_note.nut");
  if (ESTIM_JEU & 16) {
    require("estim_jeu_ville.nut");
    require("estim_jeu_pax.nut");
    if (ESTIM_JEU & 16384) require("estim_jeu_gain.nut");
    if ((ESTIM_JEU & (1 | 4096 | 8192)) == (1 | 4096 | 8192)) require("estim_jeu_rame.nut");
  }
}
if (ESTIM_JEU & (1 | 16)) {
  ::OpexJeuRailLoadTiersBase <- OpexLoadRailPaxBigMap;
  ::OpexLoadRailPaxBigMap = OpexJeuRailLoadTiers;
}
if (ESTIM_JEU & 2) require("estim_jeu_voie.nut");
if (ESTIM_JEU & 4) require("estim_jeu_fret.nut");
