// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Releve annuel des trains, charge avec le journal seulement (OpexLoadRailLocoAutoreplace, settings.nut) : au defaut
 * et a probes=2, ni module ni substitution. Il observe et ne decide rien.
 * TRAIN_YEAR, une fois par an et par train : sa ligne (-1 : aucune), seen = jours depuis la derniere revue de cette
 * ligne (-1 : jamais depuis le debut du script), son modele, son age, ses wagons, son etat, stopped = arrete au depot,
 * sa vitesse, sa charge, sa fiabilite et la recette de l'an passe. */
OPEX_TRAIN_LOG <- { year = 0, seen = {} };

function OpexTrainLogYear(owner)
{
  local today = AIDate.GetCurrentDate();
  local home = {};
  foreach (line in owner._lines) {
    if (line == null || !("vehicles" in line) || line.vehicles == null) continue;
    foreach (v in line.vehicles) home.rawset(v, line);
  }
  local vehicles = AIVehicleList();
  for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) {
    if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) continue;
    local line = v in home ? home[v] : null;
    local id = line != null ? line.lineId : -1;
    OpexDecide("TRAIN_YEAR", "line=" + id + " kind=" + (line != null ? line.kind : "none")
        + " seen=" + (id in OPEX_TRAIN_LOG.seen ? today - OPEX_TRAIN_LOG.seen[id] : -1)
        + " vehicle=" + v + " engine=" + AIVehicle.GetEngineType(v) + " age=" + AIVehicle.GetAge(v)
        + " wagons=" + (AIVehicle.GetNumWagons(v) - 1) + " state=" + AIVehicle.GetState(v)
        + " stopped=" + (AIVehicle.IsStoppedInDepot(v) ? 1 : 0) + " speed=" + AIVehicle.GetCurrentSpeed(v)
        + " load=" + (line != null ? AIVehicle.GetCargoLoad(v, line.cargo) : -1)
        + " reliability=" + AIVehicle.GetReliability(v)
        + " revenue=" + (AIVehicle.GetProfitLastYear(v) + AIVehicle.GetRunningCost(v)));
  }
}

function OpexLocoReplaceReviewLineLogged(line, state, date, force)
{
  OPEX_TRAIN_LOG.seen.rawset(line.lineId, date);
  this._locoReplaceReviewLineBeforeLogged(line, state, date, force);
}

function OpexLocoReplaceReactiveStepLogged()
{
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if (year != OPEX_TRAIN_LOG.year) {
    OPEX_TRAIN_LOG.year = year;
    OpexTrainLogYear(this);
  }
  this._locoReplaceReactiveStepBeforeLogged();
}

OpexAI._locoReplaceReviewLineBeforeLogged <- OpexAI._locoReplaceReviewLine;
OpexAI._locoReplaceReviewLine <- OpexLocoReplaceReviewLineLogged;
OpexAI._locoReplaceReactiveStepBeforeLogged <- OpexAI._locoReplaceReactiveStep;
OpexAI._locoReplaceReactiveStep <- OpexLocoReplaceReactiveStepLogged;
