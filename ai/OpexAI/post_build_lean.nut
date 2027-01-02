// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Les origines des lignes restent fixes pendant le replay. Seul cet ensemble
// est partage : la couverture mensuelle et les tests de site restent vivants.
// Restaurer aussi la portee appelante en cas d'erreur ou d'appel imbrique.
function OpexIncrementalUpdateProjectsBuilt(projects, catalog, budget, lines, capitalBudget, fleetPlan = null,
    abandonedPairs = null, airTouchedTowns = null, railReadyStock = null)
{
  local previous = OPEX_AIR_ORIGINS;
  OPEX_AIR_ORIGINS = { lines = lines, tiles = null };
  local updated = null;
  try {
    updated = OpexIncrementalUpdateProjectsBeforeBuilt(projects, catalog, budget, lines, capitalBudget,
        fleetPlan, abandonedPairs, airTouchedTowns, railReadyStock);
  } catch (error) {
    OPEX_AIR_ORIGINS = previous;
    throw error;
  }
  OPEX_AIR_ORIGINS = previous;
  return updated;
}

// OpexLoadReviewOpcode installe la recherche indexee et sa portee ensemble.
if (OpexAirTownServedCatchment == OpexAirTownServedCatchmentIndexed) {
  ::OpexIncrementalUpdateProjectsBeforeBuilt <- OpexIncrementalUpdateProjects;
  ::OpexIncrementalUpdateProjects = OpexIncrementalUpdateProjectsBuilt;
}

// A separation 1, le losange de chaque origine se reduit a sa propre
// tuile. Les tables touchees ne servent qu'a des tests d'appartenance.
// Garder le constructeur complet pour les autres modes et les vieux formats.
function OpexIncrRevalidateIndexContextBuilt(lines)
{
  if (ORIGIN_SEPARATION != 1 || lines == null || lines.len() == 0)
    return OpexIncrRevalidateIndexContextPreBuilt(lines);
  local rail = [], other = [];
  foreach (line in lines) {
    if (line != null && ("mode" in line) && line.mode == "rail"
        && ("cargo" in line) && ("originA" in line) && ("originB" in line))
      rail.append(line);
    else other.append(line);
  }
  local ctx = OpexIncrRevalidateIndexContextPreBuilt(other);
  local exact = ctx.exactLines;
  local busy = ctx.roadFreightBusy;
  local servedRail = ctx.servedRailOnly;
  local servedAll = ctx.servedWithRoad;
  foreach (line in rail) {
    local a = line.originA, b = line.originB;
    local prefix = line.cargo + "|";
    local from = prefix + a;
    local to = prefix + b;
    exact[from + "|" + b] <- true;
    exact[to + "|" + a] <- true;
    busy[from] <- true;
    busy[to] <- true;
    if (AIMap.IsValidTile(a)) {
      servedRail[a] <- true;
      servedAll[a] <- true;
    }
    if (AIMap.IsValidTile(b)) {
      servedRail[b] <- true;
      servedAll[b] <- true;
    }
  }
  return ctx;
}

::OpexIncrRevalidateIndexContextPreBuilt <- OpexIncrRevalidateIndexContext;
::OpexIncrRevalidateIndexContext = OpexIncrRevalidateIndexContextBuilt;
