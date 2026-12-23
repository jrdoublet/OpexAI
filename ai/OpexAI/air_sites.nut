// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut (R11) : emprises et recherche de sites (C36/C96/V94). */

function OpexAirFootprintEnd(anchor, airport)
{
  /* AITile.LevelTiles prend le coin terminal de TERRASSEMENT, pas la derniere
   * tuile de l'aeroport. Pour une emprise w x h il est donc a +(w,h) :
   * SuperLib.Tile.CostToFlattern et AAAHogEx::AirStation.Build emploient tous
   * deux cette convention. L'ancienne borne +(w-1,h-1) laissait la rangee et
   * la colonne finales en pente, puis BuildAirport echouait ERR_FLAT_LAND_REQUIRED
   * bien que notre sonde ait annonce le site nivelable. */
  return anchor + AIMap.GetTileIndex(airport.width, airport.height);
}

function OpexAirFootprintIsFlat(anchor, airport)
{
  /* CheckFlatLandAirport compare le z du coin haut de chaque tuile (allowed_z), pas l'absence
   * de pente : min==max par tuile est plus dur que le moteur. */
  local z = AITile.GetMaxHeight(anchor);
  local offX = airport.width - 1;
  local offY = airport.height - 1;
  for (local tx = 0; tx <= offX; tx++) {
    for (local ty = 0; ty <= offY; ty++) {
      local t = anchor + AIMap.GetTileIndex(tx, ty);
      if (!AIMap.IsValidTile(t)) return false;
      if (AITile.GetMaxHeight(t) != z) return false;
    }
  }
  return true;
}

/* BFAIL : photographie pure des tuiles du rectangle de nivellement (w+1 x h+1),
 * sous la seule sonde AIR_BFAIL_PRECHECK_SHADOW. Les cases sont en ordre dx/dy,
 * code min.max.slope avec ! si non constructible. Le bord supplementaire est
 * essentiel : LevelTiles utilise +(w,h), et non la derniere tuile aeroport. */
function OpexAirBLevelTerrainSnapshot(anchor, airport)
{
  local ax = AIMap.GetTileX(anchor);
  local ay = AIMap.GetTileY(anchor);
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local grid = "";
  local minH = 999;
  local maxH = -1;
  local slopes = 0;
  local blocked = 0;
  local invalid = 0;
  local mismatched = 0;
  local airportZ = AITile.GetMaxHeight(anchor);
  for (local dx = 0; dx <= airport.width; dx++) {
    for (local dy = 0; dy <= airport.height; dy++) {
      if (grid != "") grid += ",";
      if (ax + dx >= mapX || ay + dy >= mapY) {
        grid += "X";
        invalid++;
        continue;
      }
      local tile = AIMap.GetTileIndex(ax + dx, ay + dy);
      /* La derniere colonne/ligne physique est hors carte jouable, meme
       * lorsque l'index lineaire reste inferieur a GetMapSize(). */
      if (!AIMap.IsValidTile(tile)) {
        grid += "X";
        invalid++;
        continue;
      }
      local lo = AITile.GetMinHeight(tile);
      local hi = AITile.GetMaxHeight(tile);
      local slope = AITile.GetSlope(tile);
      local buildable = AITile.IsBuildable(tile);
      grid += lo + "." + hi + "." + slope + (buildable ? "" : "!");
      if (lo < minH) minH = lo;
      if (hi > maxH) maxH = hi;
      if (slope != AITile.SLOPE_FLAT) slopes++;
      if (!buildable) blocked++;
      if (dx < airport.width && dy < airport.height && hi != airportZ) mismatched++;
    }
  }
  return { grid = grid, minH = minH, maxH = maxH, slopes = slopes,
           blocked = blocked, invalid = invalid, mismatched = mismatched,
           x = ax, y = ay, target = AITile.GetCornerHeight(anchor, AITile.CORNER_N) };
}

/* Nivellement REEL (pas AITestMode) de l'emprise exacte, puis verification min=max.
 * LevelTiles en test ne change pas la carte ; BuildAirport ne terrasse pas. */
function OpexAirLevelFootprint(anchor, airport, townId = -1, shadow = null)
{
  local end = OpexAirFootprintEnd(anchor, airport);
  /* R18 : ne pas relire une erreur moteur apres une autre commande (boost,
   * aeroport, invalidation ou rollback). Les echecs geometriques sont explicites. */
  if (!AIMap.IsValidTile(end)) {
    if (shadow != null) shadow.phase <- "invalid_end";
    return { ok = false, error = AIError.ERR_PRECONDITION_FAILED,
             errorText = "invalid airport footprint" };
  }
  if (OpexAirFootprintIsFlat(anchor, airport)) {
    if (shadow != null) shadow.phase <- "already_flat";
    return { ok = true, error = 0, errorText = "" };
  }
  if (!AITile.LevelTiles(anchor, end)) {
    local err = AIError.GetLastError();
    local errorText = AIError.GetLastErrorString();
    if (shadow != null) { shadow.command <- "failed"; shadow.commandError <- err; }
    if (err == AIError.ERR_LOCAL_AUTHORITY_REFUSES && townId >= 0) {
      OpexBoostTownRating(townId, 800, 40);
      if (!AITile.LevelTiles(anchor, end)) {
        err = AIError.GetLastError();
        errorText = AIError.GetLastErrorString();
        if (shadow != null) shadow.retryError <- err;
        if (err != AITile.ERR_AREA_ALREADY_FLAT) {
          if (shadow != null) shadow.phase <- "retry_failed";
          return { ok = false, error = err, errorText = errorText };
        }
      } else if (shadow != null) {
        shadow.retryError <- 0;
      }
    } else if (err != AITile.ERR_AREA_ALREADY_FLAT) {
      if (shadow != null) shadow.phase <- "command_failed";
      return { ok = false, error = err, errorText = errorText };
    }
  } else if (shadow != null) {
    shadow.command <- "ok";
    shadow.commandError <- 0;
  }
  if (!OpexAirFootprintIsFlat(anchor, airport)) {
    if (shadow != null) shadow.phase <- "postcheck_nonflat";
    return { ok = false, error = AIError.ERR_FLAT_LAND_REQUIRED,
             errorText = "airport footprint remains non-flat" };
  }
  if (shadow != null) shadow.phase <- "success";
  return { ok = true, error = 0, errorText = "" };
}

/* Only eligible anchors can defer a permanent cache miss. An unrelated
 * terrain failure does not invalidate a site waiting for a free slot. */
function OpexAirAnchorSlotLimited(probes, town, anchor)
{
  if (probes == null || !("stationLimitedTowns" in probes)
      || probes.stationLimitedTowns.len() == 0) return false;
  local slotTownId = OpexAirSlotTownId(anchor);
  if (slotTownId < 0) slotTownId = town.id;
  local limited = slotTownId in probes.stationLimitedTowns;
  if (limited && ("slotProbes" in probes)) probes.slotProbes++;
  if (limited && ("retrySlotTowns" in probes)) probes.retrySlotTowns.rawset(slotTownId, true);
  return limited;
}

function OpexAirRememberTownStationLimit(probes, town, error, anchor = null)
{
  if (error != AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN) return false;
  if (anchor != null) {
    local slotTownId = OpexAirSlotTownId(anchor);
    if (slotTownId < 0) slotTownId = town.id;
    if (probes != null && ("slotProbes" in probes)) probes.slotProbes++;
    if (probes != null && ("retrySlotTowns" in probes)) probes.retrySlotTowns.rawset(slotTownId, true);
    if (probes != null && ("stationLimitedTowns" in probes)) {
      probes.stationLimitedTowns.rawset(slotTownId, true);
    }
    OpexAirNoteNoSiteReason(probes, "no_site_slot");
    return false;
  }
  if (probes != null && ("retrySlotTowns" in probes)) {
    local slotTownId = OpexAirSlotTownId(anchor);
    probes.retrySlotTowns.rawset(slotTownId >= 0 ? slotTownId : town.id, true);
  }
  if (probes != null && ("stationLimitedTowns" in probes)) {
    probes.stationLimitedTowns.rawset(town.id, true);
  }
  OpexAirNoteNoSiteReason(probes, "no_site_slot");
  return true;
}

/* Un seul anneau r. Carre [ville+/-r] moins [ville+/-(r-1)], meme clamp carte/emprise
 * que le rejet ax+offX >= mapX. Equivalent a DistanceMax(ancre, ville) == r,
 * sans valuer l'interieur.
 * IsWaterTile / IsCoastTile : (tuile) -> bool, 0/1 dans Valuate.
 * GetClosestTown : (tuile) -> TownID. GetNearestTown : (tuile, type) -> TownID.
 * Ordre natif : Valuate(AIMap.GetTileX) puis Sort(VALUE, ASCENDING).
 * ScriptList range son set par paire (valeur, index). A X egal, l'index croissant
 * est Y croissant (index = y * mapX + x), soit (dx, dy) dans l'anneau.
 * Aucune table Squirrel par ancre. */
function OpexAirFindSiteRing(town, airport, requiredSlotTownId, townX, townY, r, offX, offY, mapX, mapY)
{
  local minX = townX - r;
  if (minX < 0) minX = 0;
  local minY = townY - r;
  if (minY < 0) minY = 0;
  local maxX = townX + r;
  local fitX = mapX - offX - 1;
  if (maxX > fitX) maxX = fitX;
  if (maxX >= mapX) maxX = mapX - 1;
  local maxY = townY + r;
  local fitY = mapY - offY - 1;
  if (maxY > fitY) maxY = fitY;
  if (maxY >= mapY) maxY = mapY - 1;
  if (minX > maxX || minY > maxY) return null;

  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(minX, minY), AIMap.GetTileIndex(maxX, maxY));

  local inner = r - 1;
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
  if (tiles.Count() == 0) return null;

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
  if (tiles.Count() == 0) return null;

  tiles.Valuate(AIMap.GetTileX);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  return tiles;
}

/* Sans cargo passagers, retenir le premier site constructible par anneaux.
 * Le mode check (useSiteCache faux) ne reecrit pas AIR_SITE_CACHE. */
function OpexAirFindSiteListed(town, airport, probes, requiredSlotTownId, key, useSiteCache, saw771 = false)
{
  local townsLeft = probes.townsLeft > 0 ? probes.townsLeft : 1;
  local allowance = (probes.left + townsLeft - 1) / townsLeft;
  probes.townsLeft--;
  local used = 0;
  local execLevels = 0;
  local w = airport.width;
  local h = airport.height;
  local offX = w - 1;
  local offY = h - 1;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local townX = AIMap.GetTileX(town.tile);
  local townY = AIMap.GetTileY(town.tile);

  for (local r = 4; r <= AIR_SITE_RADIUS; r++) {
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

      if (used >= allowance) {
        OpexAirNoteNoSiteReason(probes, "no_site_budget");
        if (useSiteCache && !saw771) AIR_SITE_CACHE[key] <- null;
        return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
      }
      if (probes.left <= 0) {
        OpexAirNoteNoSiteReason(probes, "no_site_budget");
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
            if (OpexAirCanLevelFootprint(anchor, airport, town.id)) {
              ok = true;
            }
          }
        }
      }
      used++;
      probes.left--;
      if ("tested" in probes) probes.tested++;
      if (ok) {
        if (useSiteCache) AIR_SITE_CACHE[key] <- anchor;
        return {
          site = { town = town, anchor = anchor },
          used = used, execLevels = execLevels, allowance = allowance
        };
      }
    }
  }
  if (useSiteCache && (used >= allowance || probes.left > 0) && !saw771) {
    AIR_SITE_CACHE[key] <- null;
  }
  return { site = null, saw771 = saw771, used = used, execLevels = execLevels, allowance = allowance };
}

/* C96 : score relatif de placement uniquement. GetCargoProduction est utilise
 * ici comme compte de tuiles productrices dans le catchment physique ; ce
 * score ne devient jamais une demande mensuelle et n'entre pas dans C68. */
function OpexAirSiteCatchmentScore(anchor, airport, paxCargo)
{
  if (paxCargo < 0) return 0;
  return OpexAirAirportCatchmentProduction(anchor, airport.type, paxCargo);
}

/* V125 : un aeroport dont le catchment ne produit ni n'accepte de passagers ne
 * transporte rien (vu en jeu le 06/10 : " Accepte : Rien "). Seuil d'acceptation
 * OpenTTD = 8. Production comptee en tuiles, comme C96. */
function OpexAirSiteHasCatchment(anchor, airport, paxCargo)
{
  if (paxCargo < 0) return true;
  local radius = AIAirport.GetAirportCoverageRadius(airport.type);
  if (AITile.GetCargoAcceptance(anchor, paxCargo, airport.width, airport.height, radius) < 8) return false;
  return OpexAirAirportCatchmentProduction(anchor, airport.type, paxCargo) > 0;
}

function OpexAirLogSiteChoice(town, airport, firstAnchor, firstScore, best, bestScore,
                            valid, firstValidRing, bestRing, used)
{
  /* Distances et population ne nourrissent que C96_SITE. probes=0 (masque nul)
   * sort avant l'API ; le texte reste emis des qu'un bit de probes est actif. */
  if (best == null || !OpexProbeText()) return;
  local firstDist = OpexAirDistanceToRect(town.tile, firstAnchor, airport.width, airport.height);
  local bestDist = OpexAirDistanceToRect(town.tile, best.anchor, airport.width, airport.height);
  local ops = -1;
  if (AIR_SITE_OPS_MARK != null) ops = OpexOpsMeasureEnd(AIR_SITE_OPS_MARK);
  OpexDiagLog("C96_SITE town=" + town.id
      + " pop=" + AITown.GetPopulation(town.id)
      + " type=" + airport.type
      + " first=" + firstAnchor + " first_score=" + firstScore
      + " best=" + best.anchor + " best_score=" + bestScore
      + " gain=" + (bestScore - firstScore)
      + " first_dist=" + firstDist + " best_dist=" + bestDist
      + " valid=" + valid + " first_ring=" + firstValidRing
      + " best_ring=" + bestRing + " probes=" + used + " ops=" + ops);
}

/* OpenTTD 15.3 ScriptTown::GetAllowedNoise counts free airport slots when
 * station noise is disabled. Wake the search if any blocking town opens. */
function OpexAirSlotsStillBlocked(towns)
{
  if (!OpexAirSlotSignalEnabled()) return false;
  foreach (slotTownId, _ in towns) {
    if (AITown.GetAllowedNoise(slotTownId) != 0) return false;
  }
  return true;
}

/* Revalider le cache avant la recherche classee. Le creneau vise impose
 * une contrainte supplementaire sur la ville de l'ancre (coin haut-gauche). */
function OpexAirSearchSite(town, airport, probes, requiredSlotTownId = -1)
{
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(town)) return null;
  if (PROBE_TOWN_RATING_EXPOSURE) {
    OpexObserveTownRatingExposure("air", "find_site", town.id);
  }
  local key = town.id + "_" + airport.type;
  /* C83 cible : le cache historique est indexe par ville commerciale/type.
   * Une course au slot exige en plus ClosestTown(anchor)==ville cible ; ne pas
   * reutiliser ni ecrire ce cache dans ce chemin rare. */
  local useSiteCache = AIR_SITE_CACHE_ENABLED && requiredSlotTownId < 0;
  local retryKey = key + "_" + requiredSlotTownId;
  if (retryKey in OPEX_AIR_SLOT_WAIT_TOWNS) {
    if (OpexAirSlotsStillBlocked(OPEX_AIR_SLOT_WAIT_TOWNS[retryKey])) return null;
    delete OPEX_AIR_SLOT_WAIT_TOWNS[retryKey];
  }
  probes.rawset("retrySlotTowns", {});
  local saw771 = false;
  if (useSiteCache && (key in AIR_SITE_CACHE)) {
    local cachedAnchor = AIR_SITE_CACHE[key];
    if (cachedAnchor == null) {
      return null;
    }
    local offX = airport.width - 1;
    local offY = airport.height - 1;
    local mapX = AIMap.GetMapSizeX();
    local mapY = AIMap.GetMapSizeY();
    local ax = AIMap.GetTileX(cachedAnchor);
    local ay = AIMap.GetTileY(cachedAnchor);
    if (ax + offX < mapX && ay + offY < mapY) {
      local c4 = cachedAnchor + AIMap.GetTileIndex(offX, offY);
      if (!AITile.IsWaterTile(cachedAnchor) && !AITile.IsCoastTile(cachedAnchor) && !AITile.IsWaterTile(c4)
          && !AITile.IsCoastTile(c4) && AIAirport.GetNearestTown(cachedAnchor, airport.type) == town.id && (OpexAirFootprintCheapOk(cachedAnchor, airport))
          && (OpexAirSiteHasCatchment(cachedAnchor, airport, OpexAirDemandPaxCargo()))) {
        if (OpexAirAnchorSlotLimited(probes, town, cachedAnchor)) {
          saw771 = true;
        } else {
          local ok = false;
          {
            {
              local probe = AITestMode();
              ok = AIAirport.BuildAirport(cachedAnchor, airport.type, AIStation.STATION_NEW);
            }
            if (!ok) {
              local err = AIError.GetLastError();
              saw771 = err == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN;
              if (OpexAirRememberTownStationLimit(probes, town, err, cachedAnchor)) {
                if (probes.left > 0) OPEX_AIR_SLOT_WAIT_TOWNS[retryKey] <- probes.retrySlotTowns;
                return null;
              } else if (err == AIError.ERR_LOCAL_AUTHORITY_REFUSES &&
                  OpexAirFootprintIsFlat(cachedAnchor, airport)) {
                ok = true;
              } else if ((err == AIError.ERR_LOCAL_AUTHORITY_REFUSES ||
                          err == AIError.ERR_FLAT_LAND_REQUIRED) &&
                         OpexAirCanLevelFootprint(cachedAnchor, airport, town.id)) {
                /* G7S2 : test-mode seulement ; le terrassement reel est fait par le constructeur. */
                ok = true;
              }
            }
          }
          if ("tested" in probes) probes.tested++;
          if (ok) return { town = town, anchor = cachedAnchor };
        }
      }
    }
    delete AIR_SITE_CACHE[key];
  }
  if (probes.left <= 0) return null;

  // Cache replay is free. Count only the slot refusals/skips in this search.
  probes.rawset("slotProbes", 0);
  local result = OpexAirRankedListed(town, airport, probes, requiredSlotTownId, key, useSiteCache, saw771);
  if (result.site == null && result.saw771 && probes.retrySlotTowns.len() > 0) {
    local budgetRemaining = probes.left > 0 && result.used < result.allowance;
    // At the budget limit, a blocked neighbour alone cannot speak for this town.
    if (budgetRemaining || (town.id in probes.retrySlotTowns
        && result.used > 0 && probes.slotProbes == result.used)) {
      OPEX_AIR_SLOT_WAIT_TOWNS[retryKey] <- probes.retrySlotTowns;
    }
  }
  delete probes.slotProbes;
  return result.site;
}

/* C78.2 : revalidation legere d'un site deja trouve. Le scan complet peut
 * suspendre pendant que la carte evolue ; ce predicat est donc rejoue juste
 * avant le classement, puis par le portefeuille avant sa propre selection. */
function OpexAirSiteStillBuildable(site, airport, plane, reuse, stationLimitedTowns = null)
{
  if (site == null || airport == null || plane == null || !AIMap.IsValidTile(site.anchor)) return false;
  if (OpexAirRecoveryOwnsAirport(site.anchor)) return false;
  if (reuse) {
    return AIAirport.IsAirportTile(site.anchor)
        && OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(site.anchor), plane.planeType);
  }
  if (!("town" in site) || site.town == null || !("id" in site.town)) return false;
  if (stationLimitedTowns != null) {
    if (stationLimitedTowns.len() > 0) {
      local slotTownId = OpexAirSlotTownId(site.anchor);
      if ((slotTownId >= 0 ? slotTownId : site.town.id) in stationLimitedTowns) return false;
    }
  }
  if (AIAirport.GetNearestTown(site.anchor, airport.type) != site.town.id) return false;
  if (!OpexAirFootprintCheapOk(site.anchor, airport)) return false;

  local ok = false;
  local error = 0;
  {
    local probe = AITestMode();
    ok = AIAirport.BuildAirport(site.anchor, airport.type, AIStation.STATION_NEW);
    if (!ok) error = AIError.GetLastError();
  }
  if (ok) return true;

  if (error == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN) {
    if (stationLimitedTowns != null) {
      local slotTownId = OpexAirSlotTownId(site.anchor);
      stationLimitedTowns.rawset(slotTownId >= 0 ? slotTownId : site.town.id, true);
    }
    return false;
  }
  if (error == AIError.ERR_LOCAL_AUTHORITY_REFUSES
      && OpexAirFootprintIsFlat(site.anchor, airport)) return true;
  if ((error == AIError.ERR_LOCAL_AUTHORITY_REFUSES || error == AIError.ERR_FLAT_LAND_REQUIRED)
      && OpexAirCanLevelFootprint(site.anchor, airport, site.town.id)) return true;
  return false;
}
