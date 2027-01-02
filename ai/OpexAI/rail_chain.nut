// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* scale_fix 262144 : apres une pose, laisser le temps de la recherche suivante
 * au balayage aerien si une ligne d'avion rapporte plus qu'une ligne de train.
 * Le bilan se reconstruit sur les lignes apres Load. Seul le bilan est annuel. */
OpexAI._railChainReport <- null;
OpexAI._railChainAirAhead <- false;
RAIL_CHAIN_PASS <- null;

// Comme C80, ignorer les lignes sans bilan ou sans vehicule. Diviser par ligne, pas par vehicule.
function OpexRailChainRead(lines)
{
  local profit = { rail = 0, air = 0 }, count = { rail = 0, air = 0 };
  foreach (line in lines) {
    if (line == null || !("mode" in line) || !(line.mode in count) || !("lastProfit" in line)
        || !("vehCount" in line) || line.vehCount <= 0) continue;
    profit[line.mode] += line.lastProfit;
    count[line.mode]++;
  }
  return count.air > 0 && count.rail > 0 && profit.air / count.air > profit.rail / count.rail;
}

// Meme sommeil que dans OpexAirCatalogCanContinueScanned, y compris "full".
// Le dernier avion peut avoir ete achete dans cette passe : eviter le cache journalier d'OpexAirRest.
function OpexRailChainAirIdle(ai)
{
  if (!MODE_AIR || !OpexModeVehicleRoom("air", 1)) return true;
  local catalog = ai._taskQueue[0];
  if (!("airRebuildState" in catalog) || catalog.airRebuildState == null) return true;
  local scan = catalog.airRebuildState;
  return ("scanFix" in scan.cursor) && scan.cursor.scanFix.asleep != null
      && OpexAirPhaseCurrent(scan) == "air_cat_scan";
}

// Le plancher ne recevra que les totaux d'un mode. Lire ici les lignes des deux modes.
function OpexFloorProjectsChained(year)
{
  if (this._railChainReport != this._lastReportYear) {
    this._railChainAirAhead = this._lastReportYear >= 0 && OpexRailChainRead(this._lines);
    this._railChainReport = this._lastReportYear;
  }
  RAIL_CHAIN_PASS = this._railChainAirAhead ? this : null;
  try {
    local ran = this._floorProjectsBeforeChained(year);
    RAIL_CHAIN_PASS = null;
    return ran;
  } catch (error) {
    RAIL_CHAIN_PASS = null;
    throw error;
  }
}

// task_projects ne consulte le plancher qu'apres une pose. Ni reprise ni seconde voie ici.
function OpexFloorScanChained(lines, project)
{
  if (RAIL_CHAIN_PASS != null && project != null && project.mode == "rail"
      && !OpexRailChainAirIdle(RAIL_CHAIN_PASS)) return true;
  return OpexFloorScanBeforeChained(lines, project);
}

OpexAI._floorProjectsBeforeChained <- OpexAI._floorProjects;
OpexAI._floorProjects <- OpexFloorProjectsChained;
::OpexFloorScanBeforeChained <- OpexFloorScan;
::OpexFloorScan = OpexFloorScanChained;
