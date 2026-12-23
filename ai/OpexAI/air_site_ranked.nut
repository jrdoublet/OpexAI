// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Native score-ranked bands, then C96 spiral. Both phases share the
 * per-town BuildAirport allowance and the three leveling admissions.
 * Revalidation uses the same footprint and leveling predicates. */

/* Equivalent to production's max-height flat predicate, using a native list.
 * This is a fast ACCEPT path for foundations, never a flat-only prefilter. */
function OpexAirRankedFlat(anchor, airport)
{
  local endTile = anchor + AIMap.GetTileIndex(airport.width - 1, airport.height - 1);
  if (!AIMap.IsValidTile(anchor) || !AIMap.IsValidTile(endTile)) return false;
  local tiles = AITileList();
  tiles.AddRectangle(anchor, endTile);
  tiles.Valuate(AITile.GetMaxHeight);
  tiles.KeepValue(AITile.GetMaxHeight(anchor));
  return tiles.Count() == airport.width * airport.height;
}

function OpexAirRankedMovingCorners(anchor, airport)
{
  local ax = AIMap.GetTileX(anchor);
  local ay = AIMap.GetTileY(anchor);
  if (ax + airport.width >= AIMap.GetMapSizeX() || ay + airport.height >= AIMap.GetMapSizeY()) return null;
  local endTile = OpexAirFootprintEnd(anchor, airport);
  if (!AIMap.IsValidTile(anchor) || !AIMap.IsValidTile(endTile)) return null;
  local corners = AITileList();
  corners.AddRectangle(anchor, endTile);
  if (corners.Count() != (airport.width + 1) * (airport.height + 1)) return null;
  corners.Valuate(AITile.GetCornerHeight, AITile.CORNER_N);
  corners.RemoveValue(AITile.GetCornerHeight(anchor, AITile.CORNER_N));
  return corners;
}

/* Independent autoslope tests around roads/houses do not compose. Require clear
 * outside tiles only where a boundary corner actually has to move. Interior
 * terrain has already passed native CheapOk; unchanged boundary corners pass. */
function OpexAirRankedBoundaryClear(anchor, airport, corners)
{
  if (corners == null) return false;
  local mapX = AIMap.GetMapSizeX();
  local ax = AIMap.GetTileX(anchor);
  local ay = AIMap.GetTileY(anchor);
  foreach (tile, height in corners) {
    local dx = (tile - anchor) % mapX;
    local dy = (tile - anchor) / mapX;
    if (dx > 0 && dy > 0 && dx < airport.width && dy < airport.height) continue;
    for (local ox = -1; ox <= 0; ox++) {
      for (local oy = -1; oy <= 0; oy++) {
        local rx = dx + ox;
        local ry = dy + oy;
        if (rx >= 0 && ry >= 0 && rx < airport.width && ry < airport.height) continue;
        if (ax + rx < 0 || ay + ry < 0) return false;
        local adjacent = AIMap.GetTileIndex(ax + rx, ay + ry);
        if (!AIMap.IsValidTile(adjacent) || !AITile.IsBuildable(adjacent)
            || AITile.IsWaterTile(adjacent) || AITile.IsCoastTile(adjacent) || AITile.IsRiverTile(adjacent)) {
          if (DECISION_LOG) OpexDiagLog("AIR_RANKED_LEVEL_REJECT tile=" + anchor + " type=" + airport.type
              + " corner=" + tile + " height=" + height
              + " obstacle=" + adjacent + " reason=changed_border");
          return false;
        }
      }
    }
  }
  return true;
}

function OpexAirFootprintCheapOk(anchor, airport)
{
  if (!OpexAirFootprintCheapOkNative(anchor, airport)) return false;
  if (OpexAirRankedFlat(anchor, airport)) return true;
  // Pure geometry rejection must not consume one of the three native leveling
  // attempts. Applies identically to ranked bands, fallback and cache validation.
  return OpexAirRankedBoundaryClear(anchor, airport, OpexAirRankedMovingCorners(anchor, airport));
}

/* CmdLevelLand15.3 succeeds when ANY corner was changed, even if others failed.
 * Check every required atomic move, including the w/h boundary, under test mode.
 * CheapOk bounds the relief to one step; authority remains conditional on boost.
 * AITestMode cannot compose multi-step terrain changes: larger deltas fail closed.
 */
function OpexAirCanLevelFootprint(anchor, airport, townId = -1)
{
  local corners = OpexAirRankedMovingCorners(anchor, airport);
  if (corners == null) return false;
  if (OpexAirRankedFlat(anchor, airport)) return true;
  if (!OpexAirRankedBoundaryClear(anchor, airport, corners)) return false;
  local target = AITile.GetCornerHeight(anchor, AITile.CORNER_N);
  local shield = AIAccounting();
  local test = AITestMode();
  foreach (tile, height in corners) {
    if (abs(height - target) > 1) return false;
    local ok = height < target ? AITile.RaiseTile(tile, AITile.SLOPE_N)
                              : AITile.LowerTile(tile, AITile.SLOPE_N);
    if (ok) continue;
    local error = AIError.GetLastError();
    if (error == AIError.ERR_LOCAL_AUTHORITY_REFUSES && townId >= 0) continue;
    if (DECISION_LOG) {
      local bulkOk = AITile.LevelTiles(anchor, OpexAirFootprintEnd(anchor, airport));
      OpexDiagLog("AIR_RANKED_LEVEL_REJECT tile=" + anchor + " type=" + airport.type
          + " corner=" + tile + " height=" + height + " target=" + target
          + " error=" + error + " bulk_ok=" + (bulkOk ? 1 : 0));
    }
    return false;
  }
  return true;
}

function OpexAirRankedBox(townX, townY, offX, offY, mapX, mapY, radius)
{
  local minX = townX - radius;
  if (minX < 0) minX = 0;
  local minY = townY - radius;
  if (minY < 0) minY = 0;
  local maxX = townX + radius;
  local fitX = mapX - offX - 1;
  if (maxX > fitX) maxX = fitX;
  if (maxX >= mapX) maxX = mapX - 1;
  local maxY = townY + radius;
  local fitY = mapY - offY - 1;
  if (maxY > fitY) maxY = fitY;
  if (maxY >= mapY) maxY = mapY - 1;
  if (minX > maxX || minY > maxY) return null;
  return { minX = minX, minY = minY, maxX = maxX, maxY = maxY };
}

/* AddRectangle et RemoveRectangle ne font rien si un coin est MP_VOID :
 * la liste reste vide. Le bord nord (x=0 ou y=0) l'est quand freeform_edges
 * est actif ; les bords sud et est le sont toujours. On rentre la boite
 * jusqu'a deux coins valides, sans changer le domaine jouable. */
function OpexAirRankedInsetVoid(box, mapX, mapY)
{
  local minX = box.minX;
  local minY = box.minY;
  local maxX = box.maxX;
  local maxY = box.maxY;
  local north = 0;
  if (mapX > 2 && mapY > 2 && !AIMap.IsValidTile(AIMap.GetTileIndex(0, 1))) north = 1;
  if (minX < north) minX = north;
  if (minY < north) minY = north;
  local probeY = north == 0 ? 0 : 1;
  local probeX = north == 0 ? 0 : 1;
  local limitX = mapX - 1;
  local limitY = mapY - 1;
  if (mapX > 2 && !AIMap.IsValidTile(AIMap.GetTileIndex(mapX - 1, probeY))) limitX = mapX - 2;
  if (mapY > 2 && !AIMap.IsValidTile(AIMap.GetTileIndex(probeX, mapY - 1))) limitY = mapY - 2;
  if (maxX > limitX) maxX = limitX;
  if (maxY > limitY) maxY = limitY;
  if (minX > maxX || minY > maxY) return null;
  return { minX = minX, minY = minY, maxX = maxX, maxY = maxY };
}

/* Noyau Chebyshev <= inner. La spirale commence a r = 4, donc inner = 3. */
function OpexAirRankedDropCore(tiles, townX, townY, minX, minY, maxX, maxY, inner)
{
  local inMinX = townX - inner;
  if (inMinX < minX) inMinX = minX;
  local inMinY = townY - inner;
  if (inMinY < minY) inMinY = minY;
  local inMaxX = townX + inner;
  if (inMaxX > maxX) inMaxX = maxX;
  local inMaxY = townY + inner;
  if (inMaxY > maxY) inMaxY = maxY;
  if (inMinX <= inMaxX && inMinY <= inMaxY) {
    tiles.RemoveRectangle(AIMap.GetTileIndex(inMinX, inMinY), AIMap.GetTileIndex(inMaxX, inMaxY));
  }
}

/* Pour la rangee y, ancres dont la distance de Manhattan au rectangle <= rayon.
 * ax dans [townX - (w-1) - (R-dy), townX + (R-dy)], puis intersection avec la boite.
 */
function OpexAirRankedClipDistance(tiles, townX, townY, minX, minY, maxX, maxY, w, h)
{
  local radius = AIR_SITE_RADIUS;
  local span = h - 1;
  local widthGap = w - 1;
  for (local y = minY; y <= maxY; y++) {
    local bottom = y + span;
    local dy = 0;
    if (townY < y) dy = y - townY;
    else if (townY > bottom) dy = townY - bottom;
    if (dy > radius) {
      tiles.RemoveRectangle(AIMap.GetTileIndex(minX, y), AIMap.GetTileIndex(maxX, y));
      continue;
    }
    local budget = radius - dy;
    local axLo = townX - widthGap - budget;
    local axHi = townX + budget;
    if (axLo > maxX || axHi < minX) {
      tiles.RemoveRectangle(AIMap.GetTileIndex(minX, y), AIMap.GetTileIndex(maxX, y));
      continue;
    }
    if (axLo > minX) {
      tiles.RemoveRectangle(AIMap.GetTileIndex(minX, y), AIMap.GetTileIndex(axLo - 1, y));
    }
    if (axHi < maxX) {
      tiles.RemoveRectangle(AIMap.GetTileIndex(axHi + 1, y), AIMap.GetTileIndex(maxX, y));
    }
  }
}

/* Lot O, bit 1048576. Distance en X maximale parmi les deux ancres
 * extremes. Si elle laisse assez de rayon pour la distance en Y, toute
 * la rangee est admise. Les deux franges gardent l'ordre des retraits. */
function OpexAirRankedClipDistanceEdges(tiles, townX, townY, minX, minY, maxX, maxY, w, h)
{
  local left = townX - (minX + w - 1);
  local right = maxX - townX;
  local dx = left > right ? left : right;
  if (dx < 0) dx = 0;
  local room = AIR_SITE_RADIUS - dx;
  local first = townY - (h - 1) - room;
  local last = townY + room;
  if (room < 0 || last < minY || first > maxY)
    return OpexAirRankedClipDistanceBeforeEdges(tiles, townX, townY, minX, minY, maxX, maxY, w, h);
  if (first > minY)
    OpexAirRankedClipDistanceBeforeEdges(tiles, townX, townY, minX, minY, maxX, first - 1, w, h);
  if (last < maxY)
    OpexAirRankedClipDistanceBeforeEdges(tiles, townX, townY, minX, last + 1, maxX, maxY, w, h);
}

function OpexAirRankedTiles(town, airport, requiredSlotTownId, paxCargo, rInner, rOuter, probes)
{
  local w = airport.width;
  local h = airport.height;
  local offX = w - 1;
  local offY = h - 1;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local townX = AIMap.GetTileX(town.tile);
  local townY = AIMap.GetTileY(town.tile);
  local box = OpexAirRankedBox(townX, townY, offX, offY, mapX, mapY, rOuter);
  if (box == null) return null;
  box = OpexAirRankedInsetVoid(box, mapX, mapY);
  if (box == null) return null;
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(box.minX, box.minY), AIMap.GetTileIndex(box.maxX, box.maxY));
  OpexAirRankedDropCore(tiles, townX, townY, box.minX, box.minY, box.maxX, box.maxY, rInner - 1);
  if (tiles.Count() == 0) return null;
  OpexAirRankedClipDistance(tiles, townX, townY, box.minX, box.minY, box.maxX, box.maxY, w, h);
  local raw = tiles.Count();
  if ("examined" in probes) probes.examined += raw;
  if (raw == 0) return null;
  local radius = AIAirport.GetAirportCoverageRadius(airport.type);
  tiles.Valuate(AITile.IsBuildableRectangle, w, h);
  tiles.KeepValue(1);
  tiles.Valuate(AITile.IsWaterTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.IsCoastTile);
  tiles.KeepValue(0);
  if (requiredSlotTownId >= 0) {
    tiles.Valuate(AITile.GetClosestTown);
    tiles.KeepValue(requiredSlotTownId);
  }
  tiles.Valuate(AIAirport.GetNearestTown, airport.type);
  tiles.KeepValue(town.id);
  tiles.Valuate(AITile.GetCargoAcceptance, paxCargo, w, h, radius);
  tiles.KeepAboveValue(7);
  tiles.Valuate(AITile.GetCargoProduction, paxCargo, w, h, radius);
  tiles.KeepAboveValue(0);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  return { tiles = tiles, raw = raw };
}

/* Meme sonde que la spirale, plafond execLevels < 3 compris. Le cache n'utilise
 * pas cette fonction : son rejeu de nivellement n'a pas ce plafond. */
function OpexAirRankedProbe(anchor, airport, town, probes, execLevels)
{
  local ok = false;
  local limited = false;
  local refused771 = false;
  {
    {
      local probe = AITestMode();
      ok = AIAirport.BuildAirport(anchor, airport.type, AIStation.STATION_NEW);
    }
    if (!ok) {
      local err = AIError.GetLastError();
      refused771 = err == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN;
      if (OpexAirRememberTownStationLimit(probes, town, err, anchor)) {
        limited = true;
      } else if (err == AIError.ERR_LOCAL_AUTHORITY_REFUSES &&
          OpexAirFootprintIsFlat(anchor, airport)) {
        ok = true;
      } else if ((err == AIError.ERR_LOCAL_AUTHORITY_REFUSES ||
                  err == AIError.ERR_FLAT_LAND_REQUIRED) &&
                 execLevels < 3) {
        execLevels++;
        if (OpexAirCanLevelFootprint(anchor, airport, town.id)) ok = true;
      }
    }
  }
  return { ok = ok, limited = limited, refused771 = refused771, execLevels = execLevels };
}

/* C96 garde le meilleur captage PASS a partir du premier anneau valide.
 * En cas d'egalite, le premier site dans l'ordre des anneaux gagne. */
function OpexAirRankedSpiralRest(town, airport, probes, requiredSlotTownId, key, useSiteCache, allowance, used, execLevels, saw771 = false)
{
  if (used >= allowance || probes.left <= 0)
    return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
  local paxCargo = OpexAirDemandPaxCargo();
  local w = airport.width;
  local h = airport.height;
  local offX = w - 1;
  local offY = h - 1;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local townX = AIMap.GetTileX(town.tile);
  local townY = AIMap.GetTileY(town.tile);
  local best = null;
  local bestScore = -1;
  local firstAnchor = -1;
  local firstScore = -1;
  local valid = 0;
  local firstValidRing = -1;
  local bestRing = -1;

  for (local r = 4; r <= AIR_SITE_RADIUS; r++) {
    if (firstValidRing >= 0 && r > firstValidRing + OPEX_AIR_SITE_EXTRA_RINGS) break;
    if (used >= allowance || probes.left <= 0) break;
    local ring = OpexAirFindSiteRing(town, airport, requiredSlotTownId, townX, townY, r, offX, offY, mapX, mapY);
    if (ring == null) continue;
    foreach (anchor, anchorX in ring) {
      if (used >= allowance || probes.left <= 0) break;
      if (OpexAirDistanceToRect(town.tile, anchor, w, h) > 25) continue;
      local c4 = anchor + AIMap.GetTileIndex(offX, offY);
      if (AITile.IsWaterTile(c4) || AITile.IsCoastTile(c4)) continue;

      {
        if (!OpexAirFootprintCheapOk(anchor, airport)) {
          if ("cheapSkip" in probes) probes.cheapSkip++;
          continue;
        }
      }

      if (OpexAirAnchorSlotLimited(probes, town, anchor)) {
        used++;
        probes.left--;
        saw771 = true;
        continue;
      }

      if (used >= allowance || probes.left <= 0) {
        if (best != null) {
          OpexAirLogSiteChoice(town, airport, firstAnchor, firstScore, best, bestScore,
              valid, firstValidRing, bestRing, used);
          if (useSiteCache) AIR_SITE_CACHE[key] <- best.anchor;
          return { site = best, used = used, execLevels = execLevels, allowance = allowance };
        }
        OpexAirNoteNoSiteReason(probes, "no_site_budget");
        if (useSiteCache && used >= allowance && !saw771) AIR_SITE_CACHE[key] <- null;
        return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
      }

      local ok = false;
      {
        {
          local probe = AITestMode();
          ok = AIAirport.BuildAirport(anchor, airport.type, AIStation.STATION_NEW);
        }
        if (!ok) {
          local err = AIError.GetLastError();
          if (OpexAirRememberTownStationLimit(probes, town, err, anchor)) {
            saw771 = true;
            return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
          } else if (err == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN) {
            saw771 = true;
          } else if (err == AIError.ERR_LOCAL_AUTHORITY_REFUSES &&
              OpexAirFootprintIsFlat(anchor, airport)) {
            ok = true;
          } else if ((err == AIError.ERR_LOCAL_AUTHORITY_REFUSES ||
                      err == AIError.ERR_FLAT_LAND_REQUIRED) &&
                     execLevels < 3) {
            execLevels++;
            if (OpexAirCanLevelFootprint(anchor, airport, town.id)) ok = true;
          }
        }
      }

      used++;
      probes.left--;
      if ("tested" in probes) probes.tested++;
      if (!ok) continue;

      if (!OpexAirSiteHasCatchment(anchor, airport, paxCargo)) {
        if ("deadCatchment" in probes) probes.deadCatchment++;
        continue;
      }
      if (firstValidRing < 0) firstValidRing = r;
      local score = OpexAirSiteCatchmentScore(anchor, airport, paxCargo);
      valid++;
      if (firstAnchor < 0) {
        firstAnchor = anchor;
        firstScore = score;
      }
      if (best == null || score > bestScore) {
        best = { town = town, anchor = anchor };
        bestScore = score;
        bestRing = r;
      }
      if (valid >= OPEX_AIR_SITE_MAX_VALID) {
        OpexAirLogSiteChoice(town, airport, firstAnchor, firstScore, best, bestScore,
            valid, firstValidRing, bestRing, used);
        if (useSiteCache) AIR_SITE_CACHE[key] <- best.anchor;
        return { site = best, used = used, execLevels = execLevels, allowance = allowance };
      }
    }
  }

  if (best != null) {
    OpexAirLogSiteChoice(town, airport, firstAnchor, firstScore, best, bestScore,
        valid, firstValidRing, bestRing, used);
    if (useSiteCache) AIR_SITE_CACHE[key] <- best.anchor;
    return { site = best, used = used, execLevels = execLevels, allowance = allowance };
  }
  if (useSiteCache && (used >= allowance || probes.left > 0) && !saw771) AIR_SITE_CACHE[key] <- null;
  return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
}


function OpexAirRankedListed(town, airport, probes, requiredSlotTownId, key, useSiteCache, saw771 = false)
{
  local pax = OpexAirDemandPaxCargo();
  if (pax < 0) return OpexAirFindSiteListed(town, airport, probes, requiredSlotTownId, key, useSiteCache, saw771);
  local townsLeft = probes.townsLeft > 0 ? probes.townsLeft : 1;
  local allowance = (probes.left + townsLeft - 1) / townsLeft;
  probes.townsLeft--;
  local used = 0;
  local levels = 0;
  // Reserve half of a small allowance for the fallback. At most twelve budget
  // units in the ranked phase. A slot-filtered anchor consumes the probe it replaces.
  local cap = allowance / 2;
  if (cap > 12) cap = 12;
  local best = null;
  local bestScore = -1;
  local bands = [[4, 14], [15, AIR_SITE_RADIUS]];
  foreach (band in bands) {
    if (used >= cap || probes.left <= 0) break;
    local built = OpexAirRankedTiles(town, airport, requiredSlotTownId, pax, band[0], band[1], probes);
    if (built == null) continue;
    foreach (anchor, score in built.tiles) {
      if (score <= bestScore || used >= cap || probes.left <= 0) break;
      if (!OpexAirFootprintCheapOk(anchor, airport)) {
        if ("cheapSkip" in probes) probes.cheapSkip++;
        continue;
      }
      if (OpexAirAnchorSlotLimited(probes, town, anchor)) {
        used++;
        probes.left--;
        saw771 = true;
        continue;
      }

      local result = OpexAirRankedProbe(anchor, airport, town, probes, levels);
      if (result.refused771) saw771 = true;
      levels = result.execLevels;
      used++;
      probes.left--;
      if ("tested" in probes) probes.tested++;
      if (result.limited) {
        return { site = null, saw771 = saw771, used = used, execLevels = levels, allowance = allowance };
      }
      if (!result.ok) continue;
      best = { town = town, anchor = anchor };
      bestScore = score;
      break; // Native list is sorted by descending C96 production.
    }
    if (best != null && OpexAirTileInExpandedRect(town.tile, best.anchor,
        airport.width, airport.height, AIAirport.GetAirportCoverageRadius(airport.type))) break;
  }
  if (best != null) {
    if (useSiteCache) AIR_SITE_CACHE[key] <- best.anchor;
    if (DECISION_LOG) OpexDiagLog("AIR_RANKED_SITE town=" + town.id + " type=" + airport.type
        + " tile=" + best.anchor + " score=" + bestScore + " tested=" + used + " fallback=0");
    return { site = best, used = used, execLevels = levels, allowance = allowance };
  }
  if ("fallback" in probes) probes.fallback++;
  if (DECISION_LOG) OpexDiagLog("AIR_RANKED_SITE town=" + town.id + " type=" + airport.type
      + " tested=" + used + " fallback=1");
  // No negative cache write before the fallback. Continue the same budget and
  // leveling cap; do not reset either, or decrement townsLeft a second time.
  return OpexAirRankedSpiralRest(town, airport, probes, requiredSlotTownId, key, useSiteCache, allowance, used, levels, saw771);
}

// PO01C yields once before sharing the synchronous cache, search and measurement.
function OpexAsyncAirFindSite(result, town, airport, probes, requiredSlotTownId = -1)
{
  yield null; // PO01C_CHECKPOINT
  result.value = OpexAirFindSite(town, airport, probes, requiredSlotTownId);
}
