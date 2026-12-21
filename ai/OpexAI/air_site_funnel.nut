// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* AIR_SITE_SEARCH_OPS cumule chaque recherche de site, meme interrompue.
 * La ligne AIR_SITE_SEARCH est ecrite apres la mesure et reste conditionnee
 * a OpexProbeText. Telemetrie de partie, sans Save. */
function OpexAirSiteSearchNote(reason)
{
  if (!OpexProbeText()) return;
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  OpexDiagLog("AIR_SITE_SEARCH ops=" + AIR_SITE_SEARCH_OPS
      + " calls=" + AIR_SITE_SEARCH_CALLS
      + " month=" + month
      + " reason=" + reason);
}

function OpexAirFindSite(town, airport, probes, requiredSlotTownId = -1)
{
  local mark = OpexOpsMeasureBegin();
  AIR_SITE_OPS_MARK = mark;
  local site = OpexAirSearchSite(town, airport, probes, requiredSlotTownId);
  local spent = OpexOpsMeasureEnd(mark);
  if (spent > 0) AIR_SITE_SEARCH_OPS += spent;
  AIR_SITE_SEARCH_CALLS++;
  OpexAirSiteSearchNote("call");
  return site;
}

/* Meme porte que la boucle Squirrel. IsBuildableRectangle d'abord : il
 * refuse maisons, industries, rail, mer et riviere, et laisse passer le
 * cote. Le cote, l'eau et la riviere sont repris sur chaque tuile. */
function OpexAirFootprintCheapOkNative(anchor, airport)
{
  local w = airport.width;
  local h = airport.height;
  if (!AITile.IsBuildableRectangle(anchor, w, h)) return false;
  local endTile = anchor + AIMap.GetTileIndex(w - 1, h - 1);
  if (!AIMap.IsValidTile(anchor) || !AIMap.IsValidTile(endTile)) return false;
  local tiles = AITileList();
  tiles.AddRectangle(anchor, endTile);
  local need = w * h;
  if (tiles.Count() != need) return false;
  tiles.Valuate(AITile.IsWaterTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) return false;
  tiles.Valuate(AITile.IsCoastTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) return false;
  tiles.Valuate(AITile.IsRiverTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) return false;
  tiles.Valuate(AITile.GetMinHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local minH = tiles.GetValue(tiles.Begin());
  tiles.Valuate(AITile.GetMaxHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local maxH = tiles.GetValue(tiles.Begin());
  if (maxH - minH >= 2) return false;
  return true;
}
