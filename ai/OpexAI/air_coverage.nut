// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Caches et estimation de la demande dans la zone de couverture des aeroports. */
/* Generation transitoire : les curseurs gardent leur table entre tranches,
 * mais pas le droit de reutiliser une geometrie/concurrence invalidee. */
OPEX_AIR_ENDPOINT_EPOCH <- 0;

function OpexAirInvalidateEndpointGeo()
{
  OPEX_AIR_ENDPOINT_EPOCH++;
  OPEX_AIR_STATION_COVER_CACHE.clear();
}

function OpexAirResetSiteCache(invalidateGeometry = true)
{
  if (OPEX_AIR_LAZY_SITES_ENABLED) OpexAirLazyInvalidateSites();
  AIR_SITE_CACHE.clear();
  OPEX_AIR_SLOT_WAIT_TOWNS.clear();
  AIR_STATION_COVERAGE_TOWN_CACHE.clear();
  OPEX_AIR_STATION_COVER_CACHE.clear();
  if (invalidateGeometry) OpexAirInvalidateEndpointGeo();
  AIR_STATION_COVERAGE_HITS = 0;
  AIR_STATION_COVERAGE_MISSES = 0;
  if (invalidateGeometry) OpexAirInvalidateSiteValidity();
  if (LARGE_MAP_SITE_CACHE) OPEX_AIR_SITE_EPOCH++;
}

function OpexAirResetStationCoverageTownCache()
{
  AIR_STATION_COVERAGE_TOWN_CACHE.clear();
  OpexAirInvalidateEndpointGeo();
}

/* validite OpexAirSiteStillBuildable par cle keyA/keyB.
 * month = annee * 12 + mois. entries[cle] = bool. limited = villes deja
 * au plafond ERR_STATION_TOO_MANY_STATIONS_IN_TOWN. Ce plafond est une
 * propriete de ville, mutee pendant le filtre : on le rejoue seulement
 * pour les cles absentes. Une reponse deja stockee, vraie ou fausse,
 * reste jusqu'au mois suivant ou jusqu'a un chantier/demolition d'OpexAI.
 * Un concurrent qui occupe ou libere la tuile n'est pas vu avant. Le
 * chantier sur un true perime passe par OpexAirLevelFootprint (depense
 * reelle possible) puis BuildAirport : echec AFAIL/BFAIL, sans aeroport
 * laisse par l'echec de pose ; rollback de A si B echoue ensuite, sauf
 * infrastructure_maintenance a 0. */
function OpexAirSiteValidityMonth()
{
  local date = AIDate.GetCurrentDate();
  return AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
}

function OpexAirInvalidateSiteValidity()
{
  if (OPEX_AIR_LAZY_SITES_ENABLED) OpexAirLazyInvalidateSites();
  OPEX_AIR_SITE_VALIDITY_STATE = null;
  if (LARGE_MAP_SITE_CACHE) OPEX_AIR_SITE_EPOCH++;
}

function OpexAirBeginSiteValidity(stationLimitedTowns)
{
  local month = OpexAirSiteValidityMonth();
  local state = OPEX_AIR_SITE_VALIDITY_STATE;
  if (state == null || state.month != month) {
    state = { month = month, entries = {}, limited = {} };
    OPEX_AIR_SITE_VALIDITY_STATE = state;
  }
  foreach (townId, ignored in state.limited) stationLimitedTowns.rawset(townId, true);
  return state;
}

function OpexAirCheckSiteValidity(state, key, site, airport, plane, reuse, stationLimitedTowns)
{
  if (key in state.entries) return state.entries[key];
  local ok = OpexAirSiteStillBuildable(site, airport, plane, reuse, stationLimitedTowns);
  state.entries.rawset(key, ok);
  if (!reuse && !ok && site != null && ("town" in site) && site.town != null
      && ("id" in site.town)) {
    local slotTownId = ("anchor" in site) ? OpexAirSlotTownId(site.anchor) : -1;
    local limitedTownId = slotTownId >= 0 ? slotTownId : site.town.id;
    if (limitedTownId in stationLimitedTowns) {
      state.limited.rawset(limitedTownId, true);
    }
  }
  return ok;
}

/* Un test de site n'est qu'une prediction : si le chantier reel le contredit, ne jamais
 * re-servir exactement cette ancre au prochain rafraichissement. On efface seulement l'entree
 * qui pointe encore vers l'ancre refusee (un autre calcul peut deja l'avoir remplacee), afin de
 * forcer la recherche d'une alternative dans cette meme ville et pour ce meme type d'aeroport. */
function OpexAirInvalidateCachedSite(site, airport)
{
  if (OPEX_AIR_LAZY_SITES_ENABLED) OpexAirLazyInvalidateSites();
  if (site == null) return;
  local key = site.town.id + "_" + airport.type;
  if (key in AIR_SITE_CACHE && AIR_SITE_CACHE[key] == site.anchor) {
    delete AIR_SITE_CACHE[key];
    if (LARGE_MAP_SITE_CACHE) OPEX_AIR_SITE_EPOCH++;
  }
}

/* uniquement le tick de DEBUT d'une preuve complete. Une suspension
 * automatique au milieu du predicat interdit de memoriser sa reponse.
 * Les chantiers de tous les modes appellent deja InvalidateSiteValidity ;
 * ResetSiteCache(false) et l'echec d'une ancre invalident aussi ce memo. */
function OpexAirLazyInvalidateSites()
{
  OPEX_AIR_LAZY_VALIDITY_MEMO = null;
  OPEX_AIR_LAZY_SITE_EPOCH++;
}

function OpexAirLazySiteKey(site, airport)
{
  return airport.type + "|" + site.anchor + "|" + site.town.id + "|-1";
}

function OpexAirLazyGetSiteMemo()
{
  local tick = AIController.GetTick();
  if (OPEX_AIR_LAZY_VALIDITY_MEMO == null || OPEX_AIR_LAZY_VALIDITY_MEMO.tick != tick)
    OPEX_AIR_LAZY_VALIDITY_MEMO = { tick = tick, entries = {} };
  return OPEX_AIR_LAZY_VALIDITY_MEMO;
}

function OpexAirLazyCheckSiteOk(site, airport, plane, limited)
{
  if (limited.len() > 0) {
    local slotTownId = OpexAirSlotTownId(site.anchor);
    if ((slotTownId >= 0 ? slotTownId : site.town.id) in limited) return false;
  }
  local memo = OpexAirLazyGetSiteMemo();
  local key = OpexAirLazySiteKey(site, airport);
  if ((key in memo.entries) && AIController.GetTick() == memo.tick
      && OPEX_AIR_LAZY_VALIDITY_MEMO == memo) return memo.entries[key];
  local ok = OpexAirSiteStillBuildable(site, airport, plane, false, limited);
  if (AIController.GetTick() == memo.tick && OPEX_AIR_LAZY_VALIDITY_MEMO == memo)
    memo.entries.rawset(key, ok);
  return ok;
}

/* FindSite a deja prouve nearest-town, footprint et BuildAirport/terrassement.
 * Completer les deux gardes propres a StillBuildable, apres ajout du second creneau.
 * Ne rien memoriser si la recherche a traverse un tick. */
function OpexAirLazyRememberSite(site, airport, started)
{
  if (AIController.GetTick() != started || OpexAirRecoveryOwnsAirport(site.anchor)) return;
  local memo = OpexAirLazyGetSiteMemo();
  if (AIController.GetTick() == started)
    memo.entries.rawset(OpexAirLazySiteKey(site, airport), true);
}

/* Distance euclidienne exacte a vol d'oiseau pour la cinematique et le paiement aerien :
 * sqrt(dx^2 + dy^2) approxime par 0.414 * min(dx, dy) + max(dx, dy) */
function OpexFlightDistance(tileA, tileB)
{
  local dx = abs(AIMap.GetTileX(tileA) - AIMap.GetTileX(tileB));
  local dy = abs(AIMap.GetTileY(tileA) - AIMap.GetTileY(tileB));
  local minD = dx < dy ? dx : dy;
  local maxD = dx > dy ? dx : dy;
  local dist = (minD * 414) / 1000 + maxD;
  return dist > 0 ? dist : 1;
}

/* Distance Manhattan d'une tuile au rectangle [anchor, anchor + width/height - 1]. */
function OpexAirDistanceToRect(tile, anchor, width, height)
{
  local x = AIMap.GetTileX(tile);
  local y = AIMap.GetTileY(tile);
  local left = AIMap.GetTileX(anchor);
  local top = AIMap.GetTileY(anchor);
  local right = left + width - 1;
  local bottom = top + height - 1;
  local dx = x < left ? left - x : (x > right ? x - right : 0);
  local dy = y < top ? top - y : (y > bottom ? y - bottom : 0);
  return dx + dy;
}

/* Mesure de couverture uniquement : appartenance au catchment reel d'une emprise.
 * OpenTTD etend TileArea(width,height) de radius sur X et Y independamment ;
 * ce n'est pas le losange Manhattan utilise ailleurs pour le classement. */
function OpexAirTileInExpandedRect(tile, anchor, width, height, radius)
{
  if (!AIMap.IsValidTile(tile) || !AIMap.IsValidTile(anchor)) return false;
  local x = AIMap.GetTileX(tile);
  local y = AIMap.GetTileY(tile);
  local ax = AIMap.GetTileX(anchor);
  local ay = AIMap.GetTileY(anchor);
  return x >= ax - radius && x <= ax + width - 1 + radius
      && y >= ay - radius && y <= ay + height - 1 + radius;
}

/* toutes les demandes AIR sont exprimees en production mensuelle de
 * cargo couverte. Pour un site neuf, l'emprise et le type d'aeroport sont deja
 * connus avant construction, donc cette grandeur est mesurable sans proxy de
 * population. */
function OpexAirAirportCatchmentProduction(airportTile, airportType, cargo)
{
  if (!AIMap.IsValidTile(airportTile) || cargo < 0
      || !AIAirport.IsValidAirportType(airportType)) return 0;
  local w = AIAirport.GetAirportWidth(airportType);
  local h = AIAirport.GetAirportHeight(airportType);
  local radius = AIAirport.GetAirportCoverageRadius(airportType);
  return AITile.GetCargoProduction(airportTile, cargo, w, h, radius);
}

function OpexAirEngineFitsPlan(plan, plane)
{
  if (plan == null || plane == null) return false;
  if (("reuseA" in plan) && plan.reuseA && AIAirport.IsAirportTile(plan.siteA.anchor)
      && !OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(plan.siteA.anchor), plane.planeType)) return false;
  if (("reuseB" in plan) && plan.reuseB && AIAirport.IsAirportTile(plan.siteB.anchor)
      && !OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(plan.siteB.anchor), plane.planeType)) return false;
  return true;
}

/* Production de l'union reelle d'une station, pieces jointes comprises.
 * Chaque tuile est comptee une fois par AITileList_StationCoverage. */
function OpexAirStationCatchmentProduction(stationId, cargo)
{
  if (!AIStation.IsValidStation(stationId) || cargo < 0) return 0;
  return OpexAirStationCatchmentProductionActive(stationId, cargo);
}

function OpexAirJoinedMarginalProduction(stationId, airportTile, airportType, cargo)
{
  local unionProduction = OpexAirStationCatchmentProduction(stationId, cargo);
  local airportProduction = OpexAirAirportCatchmentProduction(airportTile, airportType, cargo);
  local marginal = unionProduction - airportProduction;
  return marginal > 0 ? marginal : 0;
}

/* ScriptTileList ignores the entire rectangle if either corner is void. */
function OpexAirCoverageFirst(x, y, north)
{
  return AIMap.GetTileIndex(x < north ? north : x, y < north ? north : y);
}

function OpexAirCoverageLast(x, y, east, south)
{
  return AIMap.GetTileIndex(x > east ? east : x, y > south ? south : y);
}

/* air_joined_all=1 : selection gloutonne des pieces (arrets de bus traversants)
 * jointes a la gare d'un aeroport, PARTAGEE par la prediction (build=false,
 * stationId=-1, sondage AITestMode en STATION_NEW) et par le chantier
 * (build=true, stationId reel, pose effective). Les deux ne peuvent donc pas
 * diverger, hormis une pose refusee par le moteur au chantier (sautee).
 *
 * Valeur d'une piece = nombre de tuiles productrices de cargo de son aire de
 * captage (rectangle de rayon arret de bus, comme TileArea::Expand d'OpenTTD ;
 * unite de AITile.GetCargoProduction, qui compte des tuiles productrices) qui ne
 * sont couvertes ni par le rectangle de l'aeroport, ni par la couverture reelle
 * de la gare si elle existe (AITileList_StationCoverage), ni par les pieces deja
 * retenues. On retient la meilleure, on continue tant que la meilleure valeur
 * marginale est > 0. Departage : distance au centre de la ville (comme le chemin
 * historique), puis l'ordre de AIList.
 *
 * Glouton paresseux : la couverture ne fait que grandir, donc la valeur marginale
 * d'un candidat ne fait que baisser (sous-modularite). La valeur stockee dans la
 * file est une borne haute ; seule la tete est recalculee, et retenue si sa valeur
 * exacte reste >= la borne de la suivante. Cle de tri = marginal * K + (K-1-dist),
 * K = mapX + mapY > toute distance de Manhattan sur la carte.
 *
 * station.station_spread (game_settings.ini, defaut 12, min 4, max 64) : le
 * rectangle englobant aeroport + pieces retenues reste <= spread sur chaque axe,
 * calcule ici (STATION_NEW ne le verifie pas). Un spread < 4 (lecture invalide)
 * est refuse, comme OpexRailFindSpreadJoinPlans, sans repli. station.distant_join_stations
 * a 0 interdit de joindre une piece non contigue : aucune piece dans ce cas. */
function OpexAirJoinedAllSelect(airportTile, airport, town, paxCargo, stationId, build, access = false)
{
  local result = { tiles = [], marginalTotal = 0, candidates = 0, evals = 0, ops = -1, ticks = 0 };
  local t0 = AIController.GetTick();
  local o0 = AIController.GetOpsTillSuspend();
  if (town == null || paxCargo < 0 || airport == null || !AIMap.IsValidTile(airportTile)) return result;
  if (!OpexLevelAllows("air_joined_road_stops")) return result;
  if (AIGameSettings.GetValue("station.distant_join_stations") == 0) return result;
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < 4) return result;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local w = airport.width;
  local h = airport.height;
  local ax = AIMap.GetTileX(airportTile);
  local ay = AIMap.GetTileY(airportTile);
  /* Meme boite que le chemin historique : toute tuile hors de cette boite
   * depasserait deja le spread avec l'aeroport seul ; bordure de carte exclue. */
  local minX = ax + w - spread;
  if (minX < 1) minX = 1;
  local maxX = ax + spread - 1;
  if (maxX >= mapX - 1) maxX = mapX - 2;
  local minY = ay + h - spread;
  if (minY < 1) minY = 1;
  local maxY = ay + spread - 1;
  if (maxY >= mapY - 1) maxY = mapY - 2;
  if (minX > maxX || minY > maxY) return result;
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local airportRadius = AIAirport.GetAirportCoverageRadius(airport.type);
  if (radius < 0 || airportRadius < 0) return result;

  /* Candidats : memes filtres natifs que le chemin historique (route libre,
   * production brute > 0, ville la plus proche = ville hote). Les exclusions
   * geometriques historiques (centre < 3, rayon aeroport, 2 x rayon entre pieces)
   * sont remplacees par la valeur marginale. */
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(minX, minY), AIMap.GetTileIndex(maxX, maxY));
  tiles.Valuate(AIRoad.IsRoadTile);
  tiles.KeepValue(1);
  tiles.Valuate(AIRoad.IsRoadStationTile);
  tiles.KeepValue(0);
  tiles.Valuate(AIRoad.IsRoadDepotTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.IsStationTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.GetCargoProduction, paxCargo, 1, 1, radius);
  tiles.KeepAboveValue(0);
  local townRoad = AITileList();
  townRoad.AddList(tiles);
  townRoad.Valuate(AITile.GetClosestTown);
  townRoad.KeepValue(town.id);
  tiles.KeepList(townRoad);
  if (tiles.IsEmpty()) return result;

  /* Tuiles productrices encore non couvertes, dans l'enveloppe des aires candidates. */
  // The last row and column are void, the first only with freeform edges.
  local north = AIMap.IsValidTile(AIMap.GetTileIndex(0, 1)) ? 0 : 1;
  local east = mapX - 2;
  local south = mapY - 2;
  local uncovered = AITileList();
  uncovered.AddRectangle(
      OpexAirCoverageFirst(minX - radius, minY - radius, north),
      OpexAirCoverageLast(maxX + radius, maxY + radius, east, south));
  uncovered.Valuate(AITile.GetCargoProduction, paxCargo, 1, 1, 0);
  uncovered.KeepAboveValue(0);
  uncovered.RemoveRectangle(
      OpexAirCoverageFirst(ax - airportRadius, ay - airportRadius, north),
      OpexAirCoverageLast(ax + w - 1 + airportRadius, ay + h - 1 + airportRadius, east, south));
  if (stationId >= 0 && AIStation.IsValidStation(stationId)) {
    uncovered.RemoveList(AITileList_StationCoverage(stationId));
  }

  local K = mapX + mapY;
  local queue = AIList();
  queue.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  foreach (tile, raw in tiles) {
    queue.AddItem(tile, raw * K + (K - 1 - AIMap.DistanceManhattan(tile, town.tile)));
  }
  result.candidates = queue.Count();

  local testStation = build ? stationId : AIStation.STATION_NEW;
  local dirs = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
    AIMap.GetTileIndex(-1, 0), AIMap.GetTileIndex(0, -1)
  ];
  local bx0 = ax;
  local bx1 = ax + w - 1;
  local by0 = ay;
  local by1 = ay + h - 1;
  while (!queue.IsEmpty()) {
    local tile = queue.Begin();
    local key = queue.GetValue(tile);
    queue.RemoveItem(tile);
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    local nx0 = x < bx0 ? x : bx0;
    local nx1 = x > bx1 ? x : bx1;
    local ny0 = y < by0 ? y : by0;
    local ny1 = y > by1 ? y : by1;
    /* Le rectangle englobant ne fait que grandir : un candidat hors spread l'est pour de bon. */
    if (nx1 - nx0 + 1 > spread || ny1 - ny0 + 1 > spread) continue;
    local area = AITileList();
    area.AddRectangle(
        OpexAirCoverageFirst(x - radius, y - radius, north),
        OpexAirCoverageLast(x + radius, y + radius, east, south));
    area.KeepList(uncovered);
    local marginal = area.Count();
    result.evals++;
    local exactKey = marginal * K + key % K;
    if (!queue.IsEmpty() && exactKey < queue.GetValue(queue.Begin())) {
      queue.AddItem(tile, exactKey);
      continue;
    }
    /* Tete exacte >= toutes les bornes : plus aucune piece n'ajoute de tuile. */
    if (marginal <= 0) break;
    local front = null;
    foreach (dir in dirs) {
      local tryFront = tile + dir;
      if (!AIMap.IsValidTile(tryFront) || !AIRoad.IsRoadTile(tryFront)) continue;
      if (!AIRoad.AreRoadTilesConnected(tile, tryFront)) continue;
      local shield = AIAccounting();
      local test = AITestMode();
      local ok = AIRoad.BuildDriveThroughRoadStation(
          tile, tryFront, AIRoad.ROADVEHTYPE_BUS, testStation);
      test = null;
      if (access) {
        if (ok && shield.GetCosts() > OpexAvailableCapital()) {
          result.retry <- true;
          ok = false;
        } else if (!ok) {
          local err = AIError.GetLastError();
          // Only a connected road with additional coverage can justify trees.
          if (access == "probe" && err == AIError.ERR_LOCAL_AUTHORITY_REFUSES
              && !result.tiles.len() && OpexStopRoadForTrees(tile, town.id)) {
            result.restore <- true;
            return result;
          }
          if (err == AIError.ERR_NOT_ENOUGH_CASH || err == AIError.ERR_LOCAL_AUTHORITY_REFUSES)
            result.retry <- true;
        }
      }
      shield = null;
      if (ok) {
        front = tryFront;
        break;
      }
    }
    if (front == null) continue;
    if (build) {
      local ok = AIRoad.BuildDriveThroughRoadStation(tile, front, AIRoad.ROADVEHTYPE_BUS, stationId);
      if (!ok && AIError.GetLastError() == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
        if (access) {
          result.retry <- true;
          break;
        }
        OpexBoostTownRating(town.id, 800, 40);
        ok = AIRoad.BuildDriveThroughRoadStation(tile, front, AIRoad.ROADVEHTYPE_BUS, stationId);
      }
      if (!ok && access && AIError.GetLastError() == AIError.ERR_NOT_ENOUGH_CASH) result.retry <- true;
      if (!ok) continue;
      OpexAirInvalidateSiteValidity();
      if (DECISION_LOG) {
        OpexDecide("AIR_JOINED_STOP", "station=" + stationId + " town=" + town.id + " tile=" + tile
            + " val=" + marginal + " mode=all");
      }
    }
    uncovered.RemoveList(area);
    bx0 = nx0;
    bx1 = nx1;
    by0 = ny0;
    by1 = ny1;
    result.tiles.append(tile);
    result.marginalTotal += marginal;
  }
  result.ticks = AIController.GetTick() - t0;
  if (result.ticks == 0) result.ops = o0 - AIController.GetOpsTillSuspend();
  if (DECISION_LOG) {
    OpexDecide(build ? "AIR_JOINED_SUMMARY" : "AIR_JOINED_PREDICT",
        "station=" + stationId + " town=" + town.id + " anchor=" + airportTile
        + " pieces=" + result.tiles.len() + " marginal_total=" + result.marginalTotal
        + " candidates=" + result.candidates + " evals=" + result.evals
        + " ops=" + result.ops + " ticks=" + result.ticks);
  }
  return result;
}

/* prediction passive des arrets joints d'un site neuf.
 * Meme geometrie, meme tri et meme anti-chevauchement que le chantier reel,
 * mais aucun ordre n'est execute. Le AITestMode ne sert qu'a eliminer les
 * orientations impossibles ; AIAccounting imbrique jette leur cout simule. */
function OpexAirPredictJoinedStops(site, airport, town, paxCargo)
{
  if (AIR_JOINED_STOP_LIMIT <= 0
      || site == null || town == null || paxCargo < 0) return [];
  /* Meme selection que le chantier (OpexAirBuildJoinedStops). */
  return OpexAirJoinedAllSelect(site.anchor, airport, town, paxCargo, -1, false).tiles;
}

/* Production mensuelle de LA ville couverte par l'union pre-build.
 * stationId >= 0 : union exacte d'un hub existant.
 * stationId < 0  : union geometrique aeroport + stops predicts du site neuf. */
function OpexAirTownCoverageTiles(town, airportTile, airportType, stopTiles, stationId = -1)
{
  local coverageTiles = AITileList();
  if (town == null || !AITown.IsValidTown(town.id)) return coverageTiles;
  if (stationId >= 0 && AIStation.IsValidStation(stationId)) {
    coverageTiles.AddList(AITileList_StationCoverage(stationId));
  } else {
    if (!AIMap.IsValidTile(airportTile) || !AIAirport.IsValidAirportType(airportType)) return coverageTiles;
    local w = AIAirport.GetAirportWidth(airportType);
    local h = AIAirport.GetAirportHeight(airportType);
    local airportRadius = AIAirport.GetAirportCoverageRadius(airportType);
    local busRadius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
    // Keep both corners playable, as in OpexAirJoinedAllSelect.
    local north = AIMap.IsValidTile(AIMap.GetTileIndex(0, 1)) ? 0 : 1;
    local east = AIMap.GetMapSizeX() - 2;
    local south = AIMap.GetMapSizeY() - 2;
    local x = AIMap.GetTileX(airportTile);
    local y = AIMap.GetTileY(airportTile);
    coverageTiles.AddRectangle(
        OpexAirCoverageFirst(x - airportRadius, y - airportRadius, north),
        OpexAirCoverageLast(x + w - 1 + airportRadius, y + h - 1 + airportRadius, east, south));
    foreach (stop in stopTiles) {
      local sx = AIMap.GetTileX(stop);
      local sy = AIMap.GetTileY(stop);
      coverageTiles.AddRectangle(
          OpexAirCoverageFirst(sx - busRadius, sy - busRadius, north),
          OpexAirCoverageLast(sx + busRadius, sy + busRadius, east, south));
    }
  }
  return coverageTiles;
}

/* NoAI expose le rating gare+cargo en pourcentage via ToPercent8(byte).
 * Inverser l'intervalle exact et prendre son milieu minimise l'erreur rendue
 * inevitable par l'API (au plus quelques points sur 255), sans calibration. */
function OpexAirRatingPctToByteMid(pct)
{
  if (pct < 0) return 0;
  if (pct > 100) pct = 100;
  local low = (pct * 256 + 100) / 101;
  local high = (((pct + 1) * 256 + 100) / 101) - 1;
  if (low < 0) low = 0;
  if (high > 255) high = 255;
  if (high < low) high = low;
  return (low + high) / 2;
}

/* Topologie exacte d'une gare existante. Le filtrage ville/cargo est deja fait
 * sur `weights` pendant le calcul du bassin ; refaire GetCargoProduction + GetClosestTown ici serait
 * redondant et multipliait le cout par endpoint et cargo. */
function OpexAirStationCoverageTiles(stationId)
{
  local empty = [];
  if (!AIStation.IsValidStation(stationId)) return empty;
  if (stationId in OPEX_AIR_STATION_COVER_CACHE) return OPEX_AIR_STATION_COVER_CACHE[stationId];

  local out = [];
  local tiles = AITileList_StationCoverage(stationId);
  foreach (tile, value in tiles) out.append(tile);
  OPEX_AIR_STATION_COVER_CACHE.rawset(stationId, out);
  return out;
}

/* OpenTTD 15.3 MoveGoodsToStation, cas avec une seule compagnie :
 * - le meilleur rating de la compagnie determine la fraction de production
 *   qui entre dans son reseau ;
 * - a l'interieur de la compagnie, les gares couvrant la tuile se partagent
 *   cette production proportionnellement a leur rating.
 *
 * Le calcul groupe ici les tuiles productrices par (somme,max) des ratings des gares
 * EXISTANTES concurrentes. La gare candidate est exclue si elle est reutilisee
 * car son rating projete la remplacera dans OpexAirStationAllocMonthly(). */
function OpexAirStationCompeteBuckets(town, cargo, cargoTiles, candidateStationId = -1)
{
  local result = { buckets = [], totalWeight = 0, competingWeight = 0, competingStations = 0 };
  if (town == null || !AITown.IsValidTown(town.id) || cargo < 0 || cargoTiles == null) return result;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local minX = mapX;
  local minY = mapY;
  local maxX = -1;
  local maxY = -1;
  foreach (tile, producedHere in cargoTiles) {
    if (producedHere <= 0) continue;
    result.totalWeight += producedHere;
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  if (result.totalWeight <= 0 || maxX < minX || maxY < minY) return result;

  /* BaseStation::xy est le premier facility tile de la gare. OpenTTD refuse
   * ensuite toute extension dont le rectangle depasse station_spread. Meme si
   * ce premier tile est retire plus tard, chaque facility qui subsiste a donc
   * ete construit a au plus spread-1 cases par axe de xy. En ajoutant le rayon
   * de catchment reel de la gare, on obtient une borne spatiale conservatrice
   * exacte avant de materialiser son AITileList_StationCoverage. */
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < 1) spread = 1;
  local sums = {};
  local maxima = {};
  local stations = AIStationList(AIStation.STATION_ANY);
  // 19+19N vs 27+5N+12.1K (21/12), K <= N. Equal values preserve item order.
  local nativeRatings = stations.Count() >= 5;
  if (nativeRatings) {
    stations.Valuate(AIStation.HasCargoRating, cargo);
    stations.KeepValue(1);
  }
  for (local st = stations.Begin(); !stations.IsEnd(); st = stations.Next()) {
    if (st == candidateStationId || (!nativeRatings && !AIStation.HasCargoRating(st, cargo))) continue;
    local pct = AIStation.GetCargoRating(st, cargo);
    if (pct < 0) continue;
    local rating = OpexAirRatingPctToByteMid(pct);
    if (rating <= 0) continue;
    local loc = AIStation.GetLocation(st);
    if (!AIMap.IsValidTile(loc)) continue;
    local radius = AIStation.GetStationCoverageRadius(st);
    if (radius < 0) radius = 0;
    local reach = (spread - 1) + radius;
    local sx = AIMap.GetTileX(loc);
    local sy = AIMap.GetTileY(loc);
    if (sx + reach < minX || sx - reach > maxX || sy + reach < minY || sy - reach > maxY) continue;

    local touched = false;
    foreach (tile in OpexAirStationCoverageTiles(st)) {
      if (!cargoTiles.HasItem(tile)) continue;
      local sum = (tile in sums) ? sums[tile] : 0;
      sums.rawset(tile, sum + rating);
      local oldMax = (tile in maxima) ? maxima[tile] : 0;
      if (rating > oldMax) maxima.rawset(tile, rating);
      touched = true;
    }
    if (touched) result.competingStations++;
  }

  local grouped = {};
  foreach (tile, producedHere in cargoTiles) {
    if (producedHere <= 0) continue;
    local sum = (tile in sums) ? sums[tile] : 0;
    local maxRating = (tile in maxima) ? maxima[tile] : 0;
    if (sum > 0) result.competingWeight += producedHere;
    local key = sum + "|" + maxRating;
    if (!(key in grouped)) grouped.rawset(key, { sum = sum, maxRating = maxRating, weight = 0 });
    grouped[key].weight += producedHere;
  }
  foreach (key, bucket in grouped) result.buckets.append(bucket);
  return result;
}

/* Fraction mensuelle allouee a la gare candidate par MoveGoodsToStation.
 * rawMonthly est la production situee dans son catchment avant rating.
 * Pour une tuile sans autre gare : (r+1)/256.
 * Avec d'autres gares de la meme compagnie :
 *   (max(r,m)+1)/256 * r/(r+S).
 * Aucune constante ajustee aux seeds n'intervient. */
function OpexAirStationAllocMonthly(rawMonthly, rating, competition)
{
  if (rawMonthly <= 0.0 || rating <= 0) return 0.0;
  if (competition == null || !("totalWeight" in competition)
      || competition.totalWeight <= 0 || !("buckets" in competition)) {
    return rawMonthly.tofloat() * (rating + 1).tofloat() / 256.0;
  }
  local weighted = 0.0;
  foreach (bucket in competition.buckets) {
    if (bucket == null || bucket.weight <= 0) continue;
    local best = rating > bucket.maxRating ? rating : bucket.maxRating;
    local denom = rating + bucket.sum;
    if (denom <= 0) continue;
    local sourceFraction = (best + 1).tofloat() / 256.0;
    local stationShare = rating.tofloat() / denom.tofloat();
    weighted += bucket.weight.tofloat() * sourceFraction * stationShare;
  }
  return rawMonthly.tofloat() * weighted / competition.totalWeight.tofloat();
}

function OpexAirTownUnionMonthly(town, airportTile, airportType, cargo, stopTiles,
                                  stationId = -1, sharedCoverageTiles = null)
{
  local out = {
    monthly = 0, produced = 0, townTiles = 0, coveredTiles = 0,
    competition = null
  };
  if (town == null || !AITown.IsValidTown(town.id) || cargo < 0) return out;
  local pop = AITown.GetPopulation(town.id);
  local townRadius = 4 + (sqrt(pop > 0 ? pop : 0) / 8).tointeger();
  if (townRadius > 20) townRadius = 20;
  local townTile = AITown.GetLocation(town.id);
  out.townTiles = AITile.GetCargoProduction(townTile, cargo, 1, 1, townRadius);
  if (out.townTiles < 0) out.townTiles = 0;
  out.produced = AITown.GetLastMonthProduction(town.id, cargo);
  if (out.produced < 0) out.produced = 0;

  local geometry = sharedCoverageTiles;
  if (geometry == null) {
    geometry = OpexAirTownCoverageTiles(
        town, airportTile, airportType, stopTiles, stationId);
  }
  local cargoTiles = AITileList();
  cargoTiles.AddList(geometry);
  cargoTiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  cargoTiles.KeepAboveValue(0);
  /* Ne demander GetClosestTown qu'aux tuiles qui produisent reellement ce
   * cargo. KeepList conserve les valeurs de production de cargoTiles. Cela
   * donne exactement geometry & producer & target-town, mais evite de
   * valoriser toutes les tuiles vides du catchment. */
  local townOwned = AITileList();
  townOwned.AddList(cargoTiles);
  townOwned.Valuate(AITile.GetClosestTown);
  townOwned.KeepValue(town.id);
  cargoTiles.KeepList(townOwned);
  foreach (tile, producedHere in cargoTiles) out.coveredTiles += producedHere;
  out.competition = OpexAirStationCompeteBuckets(town, cargo, cargoTiles, stationId);
  local usable = out.coveredTiles;
  if (out.townTiles > 0 && usable > out.townTiles) usable = out.townTiles;
  if (out.townTiles > 0) out.monthly = (out.produced * usable) / out.townTiles;
  return out;
}

/* Metadonnees separees de la cle physique : remplacer une entree perimee
 * plutot qu'accumuler une entree par revision pendant un long scan. */
function OpexAirEndpointCacheStamp(townId, stationId)
{
  return {
    town = townId in OPEX_AIR_CAT_TOWN_REV ? OPEX_AIR_CAT_TOWN_REV[townId] : 0,
    station = stationId in OPEX_AIR_CAT_STATION_REV ? OPEX_AIR_CAT_STATION_REV[stationId] : 0,
    geometry = OPEX_AIR_ENDPOINT_EPOCH,
    date = AIDate.GetCurrentDate(),
  };
}

function OpexAirEndpointCacheFresh(result, stamp)
{
  if (!("catalogStamp" in result)) return false;
  local old = result.catalogStamp;
  return old.town == stamp.town && old.station == stamp.station
      && old.geometry == stamp.geometry && stamp.date >= old.date
      && stamp.date - old.date < 365;
}

function OpexAirDemandEndpointCargo(catalog, plan, site, reused, cargo,
                                           stopTiles = null, sharedCoverageTiles = null)
{
  local result = {
    airportMonthly = 0, unionMonthly = 0, unionAllocated = 0,
    routeDiv = 1, predictedStops = 0, produced = 0,
    townTiles = 0, unionTiles = 0, stopTiles = [], coverageTiles = null,
    competition = null,
    predictTicks = 0, coverageTicks = 0, unionTicks = 0
  };
  if (site == null || !("town" in site) || site.town == null || cargo < 0) return result;
  local airportType = plan.airport.type;
  if (reused && AIAirport.IsAirportTile(site.anchor)) {
    airportType = AIAirport.GetAirportType(site.anchor);
  }
  local cacheKey = null;
  local cacheStamp = null;
  local cached = null;
  local forceRefresh = false;
  if (OPEX_AIR_ENDPOINT_CACHE != null) {
    local anchorKey = ("anchor" in site) ? site.anchor : -1;
    local townKey = ("town" in site) && site.town != null && ("id" in site.town) ? site.town.id : -1;
    local routesKey = reused && ("routes" in site) ? site.routes : 0;
    local stationKey = reused && ("stationId" in site) ? site.stationId : -1;
    cacheKey = cargo + "|" + airportType + "|" + anchorKey + "|" + townKey
        + "|" + (reused ? 1 : 0) + "|" + routesKey + "|" + stationKey;
    cacheStamp = OpexAirEndpointCacheStamp(townKey, stationKey);
    forceRefresh = ("refreshAirportEndpoints" in plan) && plan.refreshAirportEndpoints;
    if (cacheKey in OPEX_AIR_ENDPOINT_CACHE) cached = OPEX_AIR_ENDPOINT_CACHE[cacheKey];
    if (!forceRefresh && cached != null
      && (cacheStamp == null || OpexAirEndpointCacheFresh(cached, cacheStamp))) {
      if (OPEX_AIR_PLAN_PERF_STATS != null) OPEX_AIR_PLAN_PERF_STATS.endpointHits++;
      return cached;
    }
    if (OPEX_AIR_PLAN_PERF_STATS != null) OPEX_AIR_PLAN_PERF_STATS.endpointMisses++;
  }
  /* airportOnly ne sert qu'au journal de couverture. Le recalculer dans le shadow
   * La version initiale doublait le scan geometrique pour chaque cargo et extremite. */
  local airportOnly = { monthly = 0 };
  if (AIR_CATCHMENT_PROBE) {
    airportOnly = OpexAirTownUnionMonthly(
        site.town, site.anchor, airportType, cargo, [], -1);
  }
  local stops = stopTiles == null ? [] : stopTiles;
  local stationId = -1;
  if (reused) {
    if ("stationId" in site) stationId = site.stationId;
  } else if (stopTiles == null) {
    /* Les arrets reels sont choisis sur les passagers. Le MAIL doit reutiliser
     * exactement cette meme geometrie de station, pas choisir ses propres stops. */
    local tPredict0 = AIController.GetTick();
    stops = OpexAirPredictJoinedStops(site, plan.airport, site.town, catalog.paxCargo);
    result.predictTicks = AIController.GetTick() - tPredict0;
  }
  local coverageTiles = sharedCoverageTiles;
  if (coverageTiles == null) {
    local tCoverage0 = AIController.GetTick();
    coverageTiles = OpexAirTownCoverageTiles(
        site.town, site.anchor, airportType, stops, stationId);
    result.coverageTicks = AIController.GetTick() - tCoverage0;
  }
  local tUnion0 = AIController.GetTick();
  local union = OpexAirTownUnionMonthly(
      site.town, site.anchor, airportType, cargo, stops, stationId, coverageTiles);
  result.unionTicks = AIController.GetTick() - tUnion0;
  local routeDiv = reused && ("routes" in site) ? site.routes + 1 : 1;
  result.airportMonthly = airportOnly.monthly / routeDiv;
  result.unionMonthly = union.monthly;
  result.unionAllocated = union.monthly / routeDiv;
  result.routeDiv = routeDiv;
  result.predictedStops = stops.len();
  result.produced = union.produced;
  result.townTiles = union.townTiles;
  result.unionTiles = union.coveredTiles;
  result.competition = union.competition;
  result.stopTiles = stops;
  result.coverageTiles = coverageTiles;
  if (cacheStamp != null) result.catalogStamp <- cacheStamp;
  if (cacheKey != null) OPEX_AIR_ENDPOINT_CACHE.rawset(cacheKey, result);
  return result;
}

function OpexAirDemandEndpoint(catalog, plan, site, reused)
{
  return OpexAirDemandEndpointCargo(
      catalog, plan, site, reused, catalog.paxCargo, null);
}

/* aerien : observation O(1) du rating gare+cargo deja en place.
 * Elle ne sert qu'aux hubs reutilises ; une gare neuve n'a pas encore de rating. */
function OpexAirExistingStationRating(site, reused, cargo)
{
  if (!reused || site == null || cargo < 0) return -1;
  local stationId = ("stationId" in site) ? site.stationId : -1;
  if (!AIStation.IsValidStation(stationId) && ("anchor" in site)
      && AIMap.IsValidTile(site.anchor)) {
    stationId = AIStation.GetStationID(site.anchor);
  }
  if (!AIStation.IsValidStation(stationId)) return -1;
  return AIStation.GetCargoRating(stationId, cargo);
}

function OpexAirDemandShadow(catalog, plan)
{
  if (plan == null
      || !("siteA" in plan) || !("siteB" in plan)) return null;
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  local tA0 = AIController.GetTick();
  local oA0 = AIController.GetOpsTillSuspend();
  local a = OpexAirDemandEndpoint(catalog, plan, plan.siteA, reuseA);
  local tA1 = AIController.GetTick();
  local oA1 = AIController.GetOpsTillSuspend();
  local tB0 = tA1;
  local oB0 = oA1;
  local b = OpexAirDemandEndpoint(catalog, plan, plan.siteB, reuseB);
  local tB1 = AIController.GetTick();
  local oB1 = AIController.GetOpsTillSuspend();
  local shadowMonthly = a.unionAllocated + b.unionAllocated;
  plan.shadowMonthlyDemand <- shadowMonthly;
  local mailCargo = ("mailCargo" in catalog) ? catalog.mailCargo : -1;
  local tMa0 = tB1;
  local oMa0 = oB1;
  local ma = OpexAirDemandEndpointCargo(
      catalog, plan, plan.siteA, reuseA, mailCargo, a.stopTiles, a.coverageTiles);
  local tMa1 = AIController.GetTick();
  local oMa1 = AIController.GetOpsTillSuspend();
  local tMb0 = tMa1;
  local oMb0 = oMa1;
  local mb = OpexAirDemandEndpointCargo(
      catalog, plan, plan.siteB, reuseB, mailCargo, b.stopTiles, b.coverageTiles);
  local tMb1 = AIController.GetTick();
  local oMb1 = AIController.GetOpsTillSuspend();
  local currentPaxRatingA = OpexAirExistingStationRating(plan.siteA, reuseA, catalog.paxCargo);
  local currentPaxRatingB = OpexAirExistingStationRating(plan.siteB, reuseB, catalog.paxCargo);
  local currentMailRatingA = OpexAirExistingStationRating(plan.siteA, reuseA, mailCargo);
  local currentMailRatingB = OpexAirExistingStationRating(plan.siteB, reuseB, mailCargo);
  plan.airRouteDemand <- {
    paxA = a.unionAllocated, paxB = b.unionAllocated,
    mailA = ma.unionAllocated, mailB = mb.unionAllocated,
    paxRawA = a.unionMonthly, paxRawB = b.unionMonthly,
    mailRawA = ma.unionMonthly, mailRawB = mb.unionMonthly,
    paxProducedA = a.produced, paxProducedB = b.produced,
    mailProducedA = ma.produced, mailProducedB = mb.produced,
    routeDivA = a.routeDiv, routeDivB = b.routeDiv,
    paxTownTilesA = a.townTiles, paxTownTilesB = b.townTiles,
    mailTownTilesA = ma.townTiles, mailTownTilesB = mb.townTiles,
    paxUnionTilesA = a.unionTiles, paxUnionTilesB = b.unionTiles,
    mailUnionTilesA = ma.unionTiles, mailUnionTilesB = mb.unionTiles,
    predictedStopsA = a.predictedStops, predictedStopsB = b.predictedStops,
    currentPaxRatingA = currentPaxRatingA, currentPaxRatingB = currentPaxRatingB,
    currentMailRatingA = currentMailRatingA, currentMailRatingB = currentMailRatingB,
    paxCompetitionA = a.competition, paxCompetitionB = b.competition,
    mailCompetitionA = ma.competition, mailCompetitionB = mb.competition,
    paxPredictTicksA = a.predictTicks, paxPredictTicksB = b.predictTicks,
    paxCoverageTicksA = a.coverageTicks, paxCoverageTicksB = b.coverageTicks,
    paxUnionTicksA = a.unionTicks, paxUnionTicksB = b.unionTicks,
    mailUnionTicksA = ma.unionTicks, mailUnionTicksB = mb.unionTicks,
    paxTicksA = tA1 - tA0, paxTicksB = tB1 - tB0,
    mailTicksA = tMa1 - tMa0, mailTicksB = tMb1 - tMb0,
    paxOpsA = tA1 == tA0 ? oA0 - oA1 : -1,
    paxOpsB = tB1 == tB0 ? oB0 - oB1 : -1,
    mailOpsA = tMa1 == tMa0 ? oMa0 - oMa1 : -1,
    mailOpsB = tMb1 == tMb0 ? oMb0 - oMb1 : -1,
  };
  if (AIR_CATCHMENT_PROBE) OpexAirCatchmentLog("AIR_DEMAND_SHADOW",
      "arm=" + (("arm" in plan) ? plan.arm : "unknown")
      + " town_a=" + plan.siteA.town.id + " town_b=" + plan.siteB.town.id
      + " anchor_a=" + plan.siteA.anchor + " anchor_b=" + plan.siteB.anchor
      + " reuse_a=" + (reuseA ? 1 : 0) + " reuse_b=" + (reuseB ? 1 : 0)
      + " route_div_a=" + a.routeDiv + " route_div_b=" + b.routeDiv
      + " base_monthly=" + plan.monthlyPax
      + " airport_monthly_a=" + a.airportMonthly + " airport_monthly_b=" + b.airportMonthly
      + " union_monthly_a=" + a.unionAllocated + " union_monthly_b=" + b.unionAllocated
      + " shadow_monthly=" + shadowMonthly
      + " raw_union_a=" + a.unionMonthly + " raw_union_b=" + b.unionMonthly
      + " predicted_stops_a=" + a.predictedStops + " predicted_stops_b=" + b.predictedStops
      + " town_prod_a=" + a.produced + " town_prod_b=" + b.produced
      + " town_tiles_a=" + a.townTiles + " town_tiles_b=" + b.townTiles
      + " union_tiles_a=" + a.unionTiles + " union_tiles_b=" + b.unionTiles);
  return shadowMonthly;
}

function OpexAirPrepareDemandShadow(catalog, plan, lines = null)
{
  if (plan == null) return null;
  /* En mode causal, la generation du projet a deja subi ce calcul avant le
   * choix moteur. Le build doit reutiliser exactement le meme etat, pas rescanner
   * les catchments/gares quelques ticks plus tard et casser le contrat
   * moteur -> flotte -> economie -> projet. */
  if (("airRouteDemand" in plan)
      && ("airStationServiceA" in plan) && ("airStationServiceB" in plan)) {
    return ("shadowMonthlyDemand" in plan) ? plan.shadowMonthlyDemand : null;
  }
  local tick0 = AIController.GetTick();
  local ops0 = AIController.GetOpsTillSuspend();
  local value = OpexAirDemandShadow(catalog, plan);
  plan.airStationServiceA <- OpexAirExistingStationService(catalog, plan.siteA, lines);
  plan.airStationServiceB <- OpexAirExistingStationService(catalog, plan.siteB, lines);
  local tick1 = AIController.GetTick();
  local ops1 = AIController.GetOpsTillSuspend();
  plan.airDemandEstimateTicks <- tick1 - tick0;
  plan.airDemandEstimateOps <- OpexAirCalcDeltaOps(tick0, ops0);
  return value;
}

function OpexAirCatchmentProbeEndpoint(catalog, stationId, airportTile, townId,
                                      rawJoinedPax, modelJoinedPax, reused, endpoint)
{
  if (!AIR_CATCHMENT_PROBE) return 0;
  if (!AIStation.IsValidStation(stationId) || !AIAirport.IsAirportTile(airportTile)
      || !AITown.IsValidTown(townId)) return 0;
  local t0 = AIController.GetTick();
  local l0 = AIController.GetOpsTillSuspend();
  local airportType = AIAirport.GetAirportType(airportTile);
  local w = AIAirport.GetAirportWidth(airportType);
  local h = AIAirport.GetAirportHeight(airportType);
  local airportRadius = AIAirport.GetAirportCoverageRadius(airportType);
  local townTile = AITown.GetLocation(townId);
  local airportPax = AITile.GetCargoProduction(airportTile, catalog.paxCargo, w, h, airportRadius);
  local airportMail = 0;
  if (("mailCargo" in catalog) && catalog.mailCargo >= 0) {
    airportMail = AITile.GetCargoProduction(airportTile, catalog.mailCargo, w, h, airportRadius);
  }
  local unionPax = 0;
  local unionMail = 0;
  local townAirportPaxTiles = 0;
  local townAirportMailTiles = 0;
  local townUnionPaxTiles = 0;
  local townUnionMailTiles = 0;
  local unionTiles = 0;
  local townCenterInUnion = false;
  local coverageTiles = AITileList_StationCoverage(stationId);
  foreach (coverageTile, value in coverageTiles) {
    unionTiles++;
    if (coverageTile == townTile) townCenterInUnion = true;
    local paxHere = AITile.GetCargoProduction(coverageTile, catalog.paxCargo, 1, 1, 0);
    unionPax += paxHere;
    local mailHere = 0;
    if (("mailCargo" in catalog) && catalog.mailCargo >= 0) {
      mailHere = AITile.GetCargoProduction(coverageTile, catalog.mailCargo, 1, 1, 0);
      unionMail += mailHere;
    }
    /* GetCargoProduction compte des tuiles productrices, pas un volume mensuel.
     * Estimer passivement la part de production de cette ville captee par le site. */
    if (AITile.GetClosestTown(coverageTile) == townId) {
      townUnionPaxTiles += paxHere;
      townUnionMailTiles += mailHere;
      if (OpexAirTileInExpandedRect(
          coverageTile, airportTile, w, h, airportRadius)) {
        townAirportPaxTiles += paxHere;
        townAirportMailTiles += mailHere;
      }
    }
  }
  local townPop = AITown.GetPopulation(townId);
  local townRadius = 4 + (sqrt(townPop > 0 ? townPop : 0) / 8).tointeger();
  if (townRadius > 20) townRadius = 20;
  local townPaxTiles = AITile.GetCargoProduction(townTile, catalog.paxCargo, 1, 1, townRadius);
  if (townPaxTiles < 0) townPaxTiles = 0;
  local townPaxMonth = AITown.GetLastMonthProduction(townId, catalog.paxCargo);
  if (townPaxMonth < 0) townPaxMonth = 0;
  local townPaxTransportedPct = AITown.GetLastMonthTransportedPercentage(townId, catalog.paxCargo);
  if (townPaxTransportedPct < 0) townPaxTransportedPct = 0;
  local townMailTiles = 0;
  local townMailMonth = 0;
  local townMailTransportedPct = 0;
  if (("mailCargo" in catalog) && catalog.mailCargo >= 0) {
    townMailTiles = AITile.GetCargoProduction(townTile, catalog.mailCargo, 1, 1, townRadius);
    if (townMailTiles < 0) townMailTiles = 0;
    townMailMonth = AITown.GetLastMonthProduction(townId, catalog.mailCargo);
    if (townMailMonth < 0) townMailMonth = 0;
    townMailTransportedPct = AITown.GetLastMonthTransportedPercentage(townId, catalog.mailCargo);
    if (townMailTransportedPct < 0) townMailTransportedPct = 0;
  }
  local airportPaxTilesForEstimate = townAirportPaxTiles;
  if (townPaxTiles > 0 && airportPaxTilesForEstimate > townPaxTiles) airportPaxTilesForEstimate = townPaxTiles;
  local unionPaxTilesForEstimate = townUnionPaxTiles;
  if (townPaxTiles > 0 && unionPaxTilesForEstimate > townPaxTiles) unionPaxTilesForEstimate = townPaxTiles;
  local airportPaxMonthEst = townPaxTiles > 0 ? (townPaxMonth * airportPaxTilesForEstimate) / townPaxTiles : 0;
  local unionPaxMonthEst = townPaxTiles > 0 ? (townPaxMonth * unionPaxTilesForEstimate) / townPaxTiles : 0;
  local airportMailTilesForEstimate = townAirportMailTiles;
  if (townMailTiles > 0 && airportMailTilesForEstimate > townMailTiles) airportMailTilesForEstimate = townMailTiles;
  local unionMailTilesForEstimate = townUnionMailTiles;
  if (townMailTiles > 0 && unionMailTilesForEstimate > townMailTiles) unionMailTilesForEstimate = townMailTiles;
  local airportMailMonthEst = townMailTiles > 0 ? (townMailMonth * airportMailTilesForEstimate) / townMailTiles : 0;
  local unionMailMonthEst = townMailTiles > 0 ? (townMailMonth * unionMailTilesForEstimate) / townMailTiles : 0;
  local marginalPax = unionPax - airportPax;
  if (marginalPax < 0) marginalPax = 0;
  local marginalMail = unionMail - airportMail;
  if (marginalMail < 0) marginalMail = 0;
  local rawMinusTrue = reused ? 0 : rawJoinedPax - marginalPax;
  local modelMinusTrue = reused ? 0 : modelJoinedPax - marginalPax;
  local rectDistance = OpexAirDistanceToRect(townTile, airportTile, w, h);
  local townCenterInAirport = OpexAirTileInExpandedRect(
      townTile, airportTile, w, h, airportRadius);
  local airportCenter = airportTile + AIMap.GetTileIndex(w / 2, h / 2);
  local left = AIController.GetOpsTillSuspend();
  local elapsed = AIController.GetTick() - t0;
  local probeOps = elapsed <= 0
      ? l0 - left
      : l0 + (elapsed - 1) * OPS_PER_TICK + (OPS_PER_TICK - left);
  OpexAirCatchmentLog("AIR_CATCHMENT_ENDPOINT",
      "endpoint=" + endpoint + " station=" + stationId + " town=" + townId
      + " town_tile=" + townTile + " town_pop=" + townPop
      + " airport_tile=" + airportTile + " airport_type=" + airportType
      + " airport_w=" + w + " airport_h=" + h + " airport_radius=" + airportRadius
      + " airport_generic_radius=" + AIStation.GetCoverageRadius(AIStation.STATION_AIRPORT)
      + " bus_radius=" + AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP)
      + " rect_distance=" + rectDistance
      + " center_distance=" + AIMap.DistanceManhattan(townTile, airportCenter)
      + " town_center_airport=" + (townCenterInAirport ? 1 : 0)
      + " town_center_union=" + (townCenterInUnion ? 1 : 0)
      + " coverage_tiles=" + unionTiles
      + " airport_pax_prod=" + airportPax + " union_pax_prod=" + unionPax
      + " airport_pax_tiles=" + airportPax + " union_pax_tiles=" + unionPax
      + " town_pax_tiles=" + townPaxTiles
      + " town_airport_pax_tiles=" + townAirportPaxTiles
      + " town_union_pax_tiles=" + townUnionPaxTiles
      + " town_pax_month=" + townPaxMonth
      + " town_pax_transported_pct=" + townPaxTransportedPct
      + " airport_pax_month_est=" + airportPaxMonthEst
      + " union_pax_month_est=" + unionPaxMonthEst
      + " joined_marginal_pax=" + marginalPax
      + " joined_marginal_pax_tiles=" + marginalPax
      + " model_joined_pax=" + modelJoinedPax + " raw_joined_pax=" + rawJoinedPax
      + " model_joined_pax_tiles=" + modelJoinedPax + " raw_joined_pax_tiles=" + rawJoinedPax
      + " overlap_overcount_pax=" + (rawMinusTrue > 0 ? rawMinusTrue : 0)
      + " raw_undercount_pax=" + (rawMinusTrue < 0 ? -rawMinusTrue : 0)
      + " model_error_pax=" + modelMinusTrue
      + " airport_mail_prod=" + airportMail + " union_mail_prod=" + unionMail
      + " airport_mail_tiles=" + airportMail + " union_mail_tiles=" + unionMail
      + " town_mail_tiles=" + townMailTiles
      + " town_airport_mail_tiles=" + townAirportMailTiles
      + " town_union_mail_tiles=" + townUnionMailTiles
      + " town_mail_month=" + townMailMonth
      + " town_mail_transported_pct=" + townMailTransportedPct
      + " airport_mail_month_est=" + airportMailMonthEst
      + " union_mail_month_est=" + unionMailMonthEst
      + " joined_marginal_mail=" + marginalMail
      + " reused=" + (reused ? 1 : 0) + " probe_ops=" + probeOps);
  return probeOps;
}
