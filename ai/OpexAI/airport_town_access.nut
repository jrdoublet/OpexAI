// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Quote the entire rectangle, including trees and clearing outside the bare tiles.
function OpexAirportTreesAffordable(tile, width, height, reserve)
{
  local available = OpexAvailableCapital() - reserve;
  if (available <= 0) return false;
  local costs = AIAccounting();
  local test = AITestMode();
  // Under a bridge even a buildable tile may refuse. Try another strip.
  if (!AITile.PlantTreeRectangle(tile, width, height)) return null;
  return costs.GetCosts() <= available;
}

// After the four tips, cover the rest in rectangles within the command limit.
function OpexAirportTreesFinish(town, reach, reserve)
{
  local center = AITown.GetLocation(town);
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local span = 2 * TOWN_TREES_ROWS + 1;
  local planted = 0;
  for (local left = x - reach; left <= x + reach; left += span) {
    for (local top = y - reach; top <= y + reach; top += span) {
      local right = left + span - 1, bottom = top + span - 1;
      local area = OpexTreesArea(left, top, right < x + reach ? right : x + reach,
                                 bottom < y + reach ? bottom : y + reach);
      OpexTreesKeepTown(area, town);
      while (area.tiles.Count()) {
        local n = OpexTreesPlantStrip(area, -1, 0, TOWN_TREES_VERY_POOR, reserve);
        if (n == null) break;
        if (n < 0) return planted;
        if (!n) break;
        planted += n;
        if (!OpexRailPassengerSiteLow(town)) return planted;
      }
    }
  }
  return planted;
}

function OpexAirportTownRestore(town, where, reserve)
{
  if (!OpexRailPassengerSiteRefuses(town)) return true;
  if (OpexAvailableCapital() <= reserve) return false;
  OpexRailPassengerSiteRestore(town, where, reserve);
  return !OpexRailPassengerSiteRefuses(town);
}
