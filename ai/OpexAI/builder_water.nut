// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Liaison maritime passagers v1 : pas de canal, ecluse ni bouee. */
/* Pools 12/4, distance 45, sondes 720/96, marge BFS 24 et plafond 12000 :
 * bornes historiques sans derivation citee en revue du 07/12, etape 21 P3-1.
 * Le plafond 8 ne borne pas les quatre voisins cardinaux d'un quai. */
WATER_TOWN_POOL <- 12;
WATER_TOWN_MIN_DISTANCE <- 45;
WATER_MAX_SITE_PROBES <- 720;
WATER_MAX_WATER_TILES <- 8;
WATER_MAX_DEPOT_PROBES <- 96;
WATER_BFS_MARGIN <- 24;
WATER_BFS_MAX_NODES <- 12000;
WATER_PROJECT_POOL <- 4;

function OpexWaterInMap(x, y)
{
  return x >= 0 && y >= 0 && x < AIMap.GetMapSizeX() && y < AIMap.GetMapSizeY();
}

/* Insertion stable : l'enumeration OpenTTD departage les populations egales. */
function OpexWaterSortedTowns(towns)
{
  local out = [];
  foreach (town in towns) {
    local pos = out.len();
    while (pos > 0 && out[pos - 1].pop < town.pop) pos--;
    out.insert(pos, town);
  }
  return out;
}
function OpexWaterTownServed(town, lines)
{
  if (lines == null) return false;
  foreach (line in lines) {
    if (!("mode" in line) || line.mode != "water") continue;
    /* Rayon historique de 15 cases, non derive du captage d'un quai (revue 21 P3-1). */
    if (AIMap.DistanceManhattan(town.tile, line.originA) < 15) return true;
    if (AIMap.DistanceManhattan(town.tile, line.originB) < 15) return true;
  }
  return false;
}

/* Une tuile navigable a une vraie arete navigable ; aucun AIWaterTile n'est utilise. */
function OpexWaterIsNavigable(tile)
{
  if (!AITile.IsWaterTile(tile)) return false;
  local x = AIMap.GetTileX(tile);
  local y = AIMap.GetTileY(tile);
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (offset in offsets) {
    local nx = x + offset[0];
    local ny = y + offset[1];
    if (!OpexWaterInMap(nx, ny)) continue;
    local next = AIMap.GetTileIndex(nx, ny);
    if (AITile.IsWaterTile(next) && AIMarine.AreWaterTilesConnected(tile, next)) return true;
  }
  return false;
}

function OpexWaterAdjacentTiles(dock)
{
  local out = [];
  local x = AIMap.GetTileX(dock);
  local y = AIMap.GetTileY(dock);
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (offset in offsets) {
    if (out.len() >= WATER_MAX_WATER_TILES) break;
    local nx = x + offset[0];
    local ny = y + offset[1];
    if (!OpexWaterInMap(nx, ny)) continue;
    local water = AIMap.GetTileIndex(nx, ny);
    if (OpexWaterIsNavigable(water)) out.append(water);
  }
  return out;
}

/* Acces reel : land et waterPart sont des tuiles de station. Les fronts sont toutes les cases eau
 * cardinales autour de waterPart, sauf land ; aucun test de connectivite ne relie station et eau. */
function OpexWaterHistoricalFronts(dock)
{
  return OpexWaterAdjacentTiles(dock);
}

function OpexWaterFindDockAccess(land)
{
  if (!AIMarine.IsDockTile(land)) return null;
  local station = AIStation.GetStationID(land);
  if (!AIStation.IsValidStation(station)) return null;
  local x = AIMap.GetTileX(land);
  local y = AIMap.GetTileY(land);
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (offset in offsets) {
    local px = x + offset[0];
    local py = y + offset[1];
    if (!OpexWaterInMap(px, py)) continue;
    local waterPart = AIMap.GetTileIndex(px, py);
    if (!AIMarine.IsDockTile(waterPart)) continue;
    if (AIStation.GetStationID(waterPart) != station) continue;
    local fronts = [];
    foreach (side in offsets) {
      local fx = px + side[0];
      local fy = py + side[1];
      if (!OpexWaterInMap(fx, fy) || (fx == x && fy == y)) continue;
      local front = AIMap.GetTileIndex(fx, fy);
      if (!AITile.IsWaterTile(front) ||
          !AITile.HasTransportType(front, AITile.TRANSPORT_WATER)) continue;
      local navigable = false;
      foreach (near in offsets) {
        local qx = fx + near[0];
        local qy = fy + near[1];
        if (!OpexWaterInMap(qx, qy) || (qx == px && qy == py)) continue;
        local q = AIMap.GetTileIndex(qx, qy);
        if (AITile.IsWaterTile(q) && AIMarine.AreWaterTilesConnected(front, q)) {
          navigable = true;
          break;
        }
      }
      if (!navigable) continue;
      local duplicate = false;
      foreach (known in fronts) if (known == front) duplicate = true;
      if (!duplicate) fronts.append(front);
    }
    if (fronts.len() > 0) return { waterPart = waterPart, fronts = fronts };
  }
  return null;
}

function OpexWaterDockAccess(land)
{
  return OpexWaterFindDockAccess(land);
}

/* Les probes sont partagees equitablement : une cote sans dock ne mange pas tout le budget. */
function OpexWaterFindSite(town, probes, profile = null)
{
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_DOCK);
  local allowance = probes.townsLeft > 0
      ? (probes.left + probes.townsLeft - 1) / probes.townsLeft : 0;
  probes.townsLeft--;
  local used = 0;
  local tx = AIMap.GetTileX(town.tile);
  local ty = AIMap.GetTileY(town.tile);
  for (local r = 0; r <= coverage; r++) {
    for (local dx = -r; dx <= r; dx++) {
      for (local dy = -r; dy <= r; dy++) {
        if (abs(dx) != r && abs(dy) != r) continue;
        local x = tx + dx;
        local y = ty + dy;
        if (!OpexWaterInMap(x, y)) continue;
        local dock = AIMap.GetTileIndex(x, y);
        if (!AITile.IsCoastTile(dock)) continue;
        if (profile != null) profile.coast_candidates++;
        if (AIMap.DistanceManhattan(town.tile, dock) > coverage) continue;
        local waterTiles = OpexWaterHistoricalFronts(dock);
        if (waterTiles.len() == 0) continue;
        if (profile != null) profile.navigable_coast_candidates++;
        if (used >= allowance || probes.left <= 0) return { site = null, complete = false };
        local ok = false;
        local testMark = profile != null ? OpexOpsMeasureBegin() : null;
        { local probe = AITestMode(); ok = AIMarine.BuildDock(dock, AIStation.STATION_NEW); }
        if (profile != null) {
          profile.dock_test_ops += OpexOpsMeasureEnd(testMark);
          profile.dock_tests++;
        }
        used++;
        probes.left--;
        if (ok) return { site = { town = town, dock = dock, waterTiles = waterTiles }, complete = true };
      }
    }
  }
  return { site = null, complete = true };
}

/* Compatibilite opcodes : ancien OpexWaterCatalogSites sur son unique chemin siteCatalog=null. */
function OpexWaterHistoricalSites(town, siteCatalog, probes, profile = null)
{
  if (siteCatalog == null) {
    local legacy = OpexWaterFindSite(town, probes, profile);
    return legacy.site != null ? [legacy.site] : [];
  }
  return [];
}

function OpexWaterContains(tiles, tile)
{
  foreach (entry in tiles) if (entry == tile) return true;
  return false;
}

/* La portee est filtree avant le BFS ; le depot ne sera sonde qu apres les docks reels. */
function OpexWaterHasRange(catalog, orderDistance)
{
  foreach (ship in catalog.ships) {
    if (ship.maxOrderDistance <= 0 || orderDistance <= ship.maxOrderDistance) return true;
  }
  return false;
}

/* BFS 4 voisins avec rectangle x/y explicite. Retourne la longueur navigable minimale en
 * tuiles d'eau, ou -1 si les deux acces ne sont pas connectes dans le budget borne. */
function OpexWaterFindConnection(siteA, siteB)
{
  local ax = AIMap.GetTileX(siteA.dock);
  local ay = AIMap.GetTileY(siteA.dock);
  local bx = AIMap.GetTileX(siteB.dock);
  local by = AIMap.GetTileY(siteB.dock);
  local minX = max(0, min(ax, bx) - WATER_BFS_MARGIN);
  local minY = max(0, min(ay, by) - WATER_BFS_MARGIN);
  local maxX = min(AIMap.GetMapSizeX() - 1, max(ax, bx) + WATER_BFS_MARGIN);
  local maxY = min(AIMap.GetMapSizeY() - 1, max(ay, by) + WATER_BFS_MARGIN);
  local queue = [];
  local seen = {};
  foreach (water in siteA.waterTiles) { queue.append(water); seen.rawset(water, 0); }
  local head = 0;
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  while (head < queue.len() && head < WATER_BFS_MAX_NODES) {
    local current = queue[head++];
    local distance = seen[current];
    if (OpexWaterContains(siteB.waterTiles, current)) return distance;
    local x = AIMap.GetTileX(current);
    local y = AIMap.GetTileY(current);
    foreach (offset in offsets) {
      local nx = x + offset[0];
      local ny = y + offset[1];
      if (nx < minX || nx > maxX || ny < minY || ny > maxY) continue;
      local next = AIMap.GetTileIndex(nx, ny);
      if (next in seen) continue;
      if (!AITile.IsWaterTile(next)) continue;
      if (!AIMarine.AreWaterTilesConnected(current, next)) continue;
      seen.rawset(next, distance + 1);
      queue.append(next);
    }
  }
  return -1;
}

/* Lot O, 21 P2-2. Les fronts des quais sont dans le rectangle initial
 * (au plus deux pas depuis la terre du quai, marge de 24 depuis 51680b0b).
 * La tuile (x,y) vaut y * largeur + x, y compris
 * sur carte non carree (OpenTTD 15.3, map_func.h:385-388). Garder quatre
 * entrees, meme en bordure, pour les reprises PO01C dans l'ordre initial.
 * La table des destinations evite un parcours par noeud defile. */
function OpexWaterFindIndexed(siteA, siteB)
{
  local ax = AIMap.GetTileX(siteA.dock);
  local ay = AIMap.GetTileY(siteA.dock);
  local bx = AIMap.GetTileX(siteB.dock);
  local by = AIMap.GetTileY(siteB.dock);
  local width = AIMap.GetMapSizeX();
  local minX = max(0, min(ax, bx) - WATER_BFS_MARGIN);
  local minY = max(0, min(ay, by) - WATER_BFS_MARGIN);
  local maxX = min(width - 1, max(ax, bx) + WATER_BFS_MARGIN);
  local maxY = min(AIMap.GetMapSizeY() - 1, max(ay, by) + WATER_BFS_MARGIN);
  local queue = [];
  local seen = {}, targets = {};
  foreach (water in siteB.waterTiles) targets[water] <- true;
  foreach (water in siteA.waterTiles) { queue.append(water); seen.rawset(water, 0); }
  local head = 0;
  while (head < queue.len() && head < WATER_BFS_MAX_NODES) {
    local current = queue[head++];
    local distance = seen[current];
    if (current in targets) return distance;
    local x = AIMap.GetTileX(current), y = AIMap.GetTileY(current);
    local neighbours = [x < maxX ? current + 1 : null, x > minX ? current - 1 : null,
                        y < maxY ? current + width : null, y > minY ? current - width : null];
    foreach (next in neighbours) {
      if (next == null || next in seen) continue;
      if (!AITile.IsWaterTile(next)) continue;
      if (!AIMarine.AreWaterTilesConnected(current, next)) continue;
      seen.rawset(next, distance + 1);
      queue.append(next);
    }
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("PAIR", "bfs_stop", "-",
      "reason=" + (head < queue.len() ? "budget" : "rectangle") + " nodes=" + head);
  return -1;
}

/* Le depot est cherche apres la pose des docks, dans le composant deja prouve. AITestMode voit
 * donc les empreintes effectivement occupees par les docks. */
function OpexWaterFindDepot(siteA, siteB)
{
  /* Les deux cases du depot doivent laisser libres les fronts A ET B.
   * Le BFS traverse ces fronts pour chercher ailleurs, sans demolir l'existant. */
  local protectedFronts = {};
  if (!OpexLevelAllows("water_depot_dock_front")) {
    foreach (tile in siteA.waterTiles) protectedFronts[tile] <- true;
    foreach (tile in siteB.waterTiles) protectedFronts[tile] <- true;
  }
  local ax = AIMap.GetTileX(siteA.dock);
  local ay = AIMap.GetTileY(siteA.dock);
  local bx = AIMap.GetTileX(siteB.dock);
  local by = AIMap.GetTileY(siteB.dock);
  local minX = max(0, min(ax, bx) - WATER_BFS_MARGIN);
  local minY = max(0, min(ay, by) - WATER_BFS_MARGIN);
  local maxX = min(AIMap.GetMapSizeX() - 1, max(ax, bx) + WATER_BFS_MARGIN);
  local maxY = min(AIMap.GetMapSizeY() - 1, max(ay, by) + WATER_BFS_MARGIN);
  local queue = [];
  local seen = {};
  foreach (water in siteA.waterTiles) { queue.append(water); seen.rawset(water, true); }
  local head = 0;
  local probes = 0;
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  while (head < queue.len() && head < WATER_BFS_MAX_NODES && probes < WATER_MAX_DEPOT_PROBES) {
    local current = queue[head++];
    local x = AIMap.GetTileX(current);
    local y = AIMap.GetTileY(current);
    foreach (offset in offsets) {
      if (probes >= WATER_MAX_DEPOT_PROBES) break;
      local nx = x + offset[0];
      local ny = y + offset[1];
      if (nx < minX || nx > maxX || ny < minY || ny > maxY) continue;
      local next = AIMap.GetTileIndex(nx, ny);
      if (!AITile.IsWaterTile(next) || !AIMarine.AreWaterTilesConnected(current, next)) continue;
      local depotOk = false;
      if (!(current in protectedFronts) && !(next in protectedFronts)) {
        { local probe = AITestMode(); depotOk = AIMarine.BuildWaterDepot(current, next); }
        probes++;
      }
      if (depotOk) return { tile = current, front = next };
      if (!(next in seen)) { seen.rawset(next, true); queue.append(next); }
    }
  }
  return null;
}

/* Economie maritime avant construction. La capacite du catalogue est une approximation de refit,
 * comme pour la route ; le constructeur relit la capacite exacte dans le depot. */
/* `navigableDistance` (tuiles d'eau du chemin trouve par le BFS borne)
 * sert au temps de trajet -- un detour cotier doit rester lent. `tariffDistance` (Manhattan
 * entre les deux quais) sert UNIQUEMENT au revenu : le jeu paie sur la distance a vol d'oiseau
 * entre stations, jamais sur la distance parcourue (bug corrige le 2026-09-09, voir
 * docs/taches.md -- avant ce correctif, `AICargo.GetCargoIncome` etait appele avec la distance
 * navigable, surpayant systematiquement les routes maritimes sinueuses). */
function OpexWaterEconomics(catalog, navigableDistance, tariffDistance, orderDistance, monthlyPax)
{
  local best = null;
  foreach (ship in catalog.ships) {
    if (ship.capacity <= 0 || ship.speed <= 0) continue;
    if (ship.maxOrderDistance > 0 && orderDistance > ship.maxOrderDistance) continue;
    local effectiveSpeed = (SPEED_UNITS_FIX & 4) != 0 ? ship.speed : ship.speed / 2;
    if (effectiveSpeed < 1) effectiveSpeed = 1;
    local oneWayDays = (navigableDistance * 1000) / (36 * effectiveSpeed);
    if (oneWayDays < 1) oneWayDays = 1;
    local roundTripDays = 2 * oneWayDays;
    local headwayDays = roundTripDays;
    /* Division entiere Squirrel corrigee (bug 2026-09-09) : un aller simple de 35 jours donnait
     * 30/35 = 0, force a 1, ce qui triplait la capacite transportee sur les longs trajets.
     * Le mois de 30 jours reste une approximation historique du mois calendaire. */
    local tripsPerMonth = 30.0 / oneWayDays.tofloat();
    if (tripsPerMonth < 1.0) tripsPerMonth = 1.0;
    local stationRating = OpexStationRatingForHeadway(headwayDays);
    local offered = (monthlyPax * stationRating) / 100;
    local monthlyCapacity = (ship.capacity * tripsPerMonth).tointeger();
    local carried = offered < monthlyCapacity ? offered : monthlyCapacity;
    local income = AICargo.GetCargoIncome(catalog.paxCargo, tariffDistance, oneWayDays);
    local revenueAnnual = 12 * carried * income;
    local infraCapital = 2 * catalog.costDock + catalog.costWaterDepot;
    local capital = infraCapital + ship.price;
    local runningAnnual = ship.runningCost;
    /* 20 ans : duree d'amortissement forfaitaire historique, pas l'age maximal
     * du navire lu par l'API (revue du 07/12, etape 21 P3-1). */
    local amortAnnual = ((infraCapital * INFRA_AMORT_PCT / 100) / INFRA_LIFE_YEARS) + ship.price / 20;
    local profitAnnual = revenueAnnual - runningAnnual - amortAnnual;
    local immobilise = (TRANSIT_COST_PERMILLE > 0)
        ? (revenueAnnual * roundTripDays * TRANSIT_COST_PERMILLE) / 365000 : 0;
    local totalCapital = capital + immobilise;
    local roi = (profitAnnual > 0 && totalCapital > 0)
        ? (profitAnnual * 1000) / totalCapital : 0;
    local economics = {
      ship = ship, oneWayDays = oneWayDays, roundTripDays = roundTripDays,
      headwayDays = headwayDays, stationRating = stationRating,
      carried = carried,
      revenueAnnual = revenueAnnual, runningAnnual = runningAnnual,
      amortAnnual = amortAnnual, profitAnnual = profitAnnual,
      capital = capital, immobilise = immobilise, roi = roi,
    };
    if (best == null || economics.roi > best.roi ||
        (economics.roi == best.roi && economics.profitAnnual > best.profitAnnual)) {
      best = economics;
    }
  }
  return best;
}

function OpexWaterPlans(catalog, lines = null, projects = null, profile = null, siteCatalog = null)
{
  if (catalog.ships.len() == 0 || catalog.paxCargo < 0) {
    if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_engine", 1);
    return null;
  }
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_town_sort", "-");
  local towns = OpexWaterSortedTowns(catalog.towns);
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_town_sort", "-");
  if (profile != null) profile.town_sort_ops = OpexOpsMeasureEnd(mark);
  local historical = siteCatalog == null;
  local limit = towns.len() < (historical ? WATER_TOWN_POOL : WATER_TOWN_POOL)
      ? towns.len() : (historical ? WATER_TOWN_POOL : WATER_TOWN_POOL);
  local sites = historical ? [] : [];
  local probes = { left = WATER_MAX_SITE_PROBES, townsLeft = limit };
  mark = profile != null ? OpexOpsMeasureBegin() : null;
  local start = 0;
  if (!historical && towns.len() > 0 && siteCatalog != null) start = 0;
  local c56TownsScanned = 0;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_site_scan", "-");
  for (local step = 0; step < limit; step++) {
    if (PROBE_TASK_DISPATCH_TRACE) c56TownsScanned++;
    local i = historical ? step : step;
    if (profile != null) profile.towns_considered++;
    if (OpexWaterTownServed(towns[i], lines)) {
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "origin_served", 1);
      continue;
    }
    local wasKnownComplete = !historical && siteCatalog != null;
    local townSites = OpexWaterHistoricalSites(towns[i], siteCatalog, probes,
                                                  null);
    if (townSites.len() == 0 && PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_site", 1);
    if (historical || !wasKnownComplete) foreach (site in townSites) sites.append(site);
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_site_scan",
                                      "- towns=" + c56TownsScanned);
  if (!historical && towns.len() > 0 && siteCatalog != null) start = 0;
  if (profile != null) {
    profile.site_ops = OpexOpsMeasureEnd(mark);
    profile.site_scan_filter_ops = profile.site_ops - profile.dock_test_ops;
    profile.sites_found = sites.len();
    mark = OpexOpsMeasureBegin();
  }
  /* G11 : le BFS sert aussi a l'economie. Le limiter apres un classement Manhattan pouvait
   * elire un detour cotier comme s'il etait direct et ecarter une paire reellement meilleure.
   * Le bassin est deja borne par WATER_TOWN_POOL ; chaque paire admissible est donc chiffree
   * avec sa longueur navigable avant son classement. */
  local ranked = [];
  local c73WaterProduced = 0;
  local c56PairsExamined = 0;
  local c56LegacyInZero = 0;
  local c56LegacyOutZero = 0;
  local c56BfsIn = 0;
  local c56BfsOut = 0;
  /* Deux compteurs zero conservent le format et le cout du trace C56 historique. */
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "water_pair_loop", "-");
  for (local a = 0; a < sites.len(); a++) {
    for (local b = a + 1; b < sites.len(); b++) {
      if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordExamined("water", 1);
      /* Intervalle ramene de 500 a 10 le 2026-09-11 : a 500, la ligne n'etait JAMAIS atteinte
       * avant le gel, et la sonde restait muette sur le cas meme qu'elle devait diagnostiquer.
       * Un appel sain examine 0 paire (moins de deux sites), donc ce pas fin ne coute rien. */
      if (PROBE_TASK_DISPATCH_TRACE) {
        c56PairsExamined++;
        if (c56PairsExamined % 10 == 0) {
          OpexLogTaskDispatchTrace("WATER_PROBE_COUNTERS", "water_probe_counters",
                         "- pairs=" + c56PairsExamined + " lakes_in=" + c56LegacyInZero
                         + " lakes_out=" + c56LegacyOutZero + " bfs_in=" + c56BfsIn
                         + " bfs_out=" + c56BfsOut);
        }
      }
      if (profile != null) profile.pairs_considered++;
      local distance = AIMap.DistanceManhattan(sites[a].town.tile, sites[b].town.tile);
      if (distance < WATER_TOWN_MIN_DISTANCE) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "distance_short", 1);
        continue;
      }
      local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_WATER,
                                                      sites[a].dock, sites[b].dock);
      if (orderDistance < 0 || !OpexWaterHasRange(catalog, orderDistance)) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_range", 1);
        continue;
      }
      if (profile != null) profile.pairs_after_range++;
      /* 22 % : fraction de population historique sans calibration citee
       * en revue 21 P3-1 ; ce n'est pas une production lue autour des quais. */
      local monthlyPax = ((sites[a].town.pop + sites[b].town.pop) * 22) / 100;

      /* Distance TARIFAIRE (Manhattan entre quais, pas entre centres-villes) : corrige
       * inconditionnellement, independamment du calcul de distance navigable ; voir
       * OpexWaterEconomics. */
      local tariffDistance = AIMap.DistanceManhattan(sites[a].dock, sites[b].dock);
      local navigableDistance = -1;

      {
        /* Comportement historique : un seul BFS fait connectivite ET distance, les deux
         * bornees par WATER_BFS_MARGIN. */
        local bfsMark = profile != null ? OpexOpsMeasureBegin() : null;
        if (PROBE_TASK_DISPATCH_TRACE) { c56BfsIn++; OpexLogTaskDispatchTrace("PAIR", "bfs_enter", "- pair=" + c56PairsExamined); }
        navigableDistance = OpexWaterFindConnection(sites[a], sites[b]);
        if (WATER_EXPOSURE_PROBE) OpexWaterExposureNotePair(sites[a], sites[b], navigableDistance,
                                                         tariffDistance, orderDistance, monthlyPax);
        if (PROBE_TASK_DISPATCH_TRACE) { c56BfsOut++; OpexLogTaskDispatchTrace("PAIR", "bfs_exit", "- pair=" + c56PairsExamined); }
        if (profile != null) {
          profile.bfs_ops += OpexOpsMeasureEnd(bfsMark);
          profile.bfs_attempts++;
        }
        if (navigableDistance < 0) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "no_connection", 1);
          continue;
        }
        if (profile != null) profile.bfs_connected++;
      }

      local economicsMark = profile != null ? OpexOpsMeasureBegin() : null;
      local economics = OpexWaterEconomics(catalog, navigableDistance, tariffDistance,
                                            orderDistance, monthlyPax);
      if (profile != null) {
        profile.economics_ops += OpexOpsMeasureEnd(economicsMark);
        profile.economics_attempts++;
      }
      if (economics == null || economics.profitAnnual <= 0) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordReject("water", "profit_nonpositive", 1);
        continue;
      }
      if (profile != null) profile.positive_economics++;
      if (PROBE_BOTTLENECK_ENABLED) c73WaterProduced++;
      local plan = { siteA = sites[a], siteB = sites[b], distance = navigableDistance,
                     tariffDistance = tariffDistance,
                     orderDistance = orderDistance, economics = economics };
      local pos = ranked.len();
      while (pos > 0 && (ranked[pos - 1].economics.roi < economics.roi ||
             (ranked[pos - 1].economics.roi == economics.roi &&
              ranked[pos - 1].economics.profitAnnual < economics.profitAnnual))) pos--;
      ranked.insert(pos, plan);
      if (ranked.len() > WATER_PROJECT_POOL) ranked.pop();
    }
  }
  if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("water", c73WaterProduced, ranked.len());
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "water_pair_loop",
                                      "- pairs=" + c56PairsExamined);
  if (profile != null) {
    profile.pair_total_ops = OpexOpsMeasureEnd(mark);
    profile.pair_filter_rank_ops = profile.pair_total_ops - profile.bfs_ops - profile.economics_ops;
  }
  local best = null;
  foreach (plan in ranked) {
    if (projects != null) projects.append(plan);
    if (best == null) best = plan;
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("WATER_PROBE_COUNTERS", "water_probe_counters",
                                      "- pairs=" + c56PairsExamined + " lakes_in=" + c56LegacyInZero
                                      + " lakes_out=" + c56LegacyOutZero + " bfs_in=" + c56BfsIn
                                      + " bfs_out=" + c56BfsOut);
  return best;
}

function OpexWaterRollback(dockA, dockB, depot, ship)
{
  if (ship != null && AIVehicle.IsValidVehicle(ship)) AIVehicle.SellVehicle(ship);
  if (depot != null && AIMarine.IsWaterDepotTile(depot)) AIMarine.RemoveWaterDepot(depot);
  if (dockB != null && AIMarine.IsDockTile(dockB)) AIMarine.RemoveDock(dockB);
  if (dockA != null && AIMarine.IsDockTile(dockA)) AIMarine.RemoveDock(dockA);
  OpexAirInvalidateSiteValidity();
}

function OpexWaterStampCost(result, costs)
{
  result.actualCost = (costs != null) ? costs.GetCosts() : 0;
  return result;
}

function OpexWaterPlannedCapital(catalog, plan)
{
  local shipPrice = catalog.maxShipPrice;
  if (("economics" in plan) && plan.economics != null && ("ship" in plan.economics)
      && plan.economics.ship != null && ("price" in plan.economics.ship)) {
    shipPrice = plan.economics.ship.price;
  }
  return 2 * catalog.costDock + catalog.costWaterDepot + shipPrice;
}

/* Chaque retour ferme le budget ouvert et retourne une table. */
function OpexBuildWaterRoute(catalog, budget, plan)
{
  local result = { ok = false, reason = "", opcodes = 0, error = 0, dockA = null,
                   dockB = null, stationA = null, stationB = null, depot = null, vehicle = null,
                   actualCost = 0, plannedCapital = OpexWaterPlannedCapital(catalog, plan) };
  local costs = PROBE_INVEST_LEDGER_ENABLED ? AIAccounting() : null;
  local dockA = null;
  local dockB = null;
  local depot = null;
  local ship = null;

  /* V262 T12 : reverifier le plafond navires juste avant la premiere depense. Une ligne eau
   * n'achete qu'un navire (OpexBuildWaterRoute / OpexTensionProjectVehicleCount). */
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_WATER, 1)) {
    result.reason = "NOSLOT";
    OpexDecide("VEHICLE_SLOT", "mode=water planned=1 reason=NOSLOT");
    return OpexWaterStampCost(result, costs);
  }

  budget.begin();
  OpexAirInvalidateSiteValidity();
  local okA = AIMarine.BuildDock(plan.siteA.dock, AIStation.STATION_NEW);
  local errorA = okA ? 0 : AIError.GetLastError();
  if (okA && AIMarine.IsDockTile(plan.siteA.dock)) dockA = plan.siteA.dock;
  if (dockA == null) {
    result.error = errorA; result.opcodes += budget.end("build_docks"); result.reason = "ADOCK";
    return OpexWaterStampCost(result, costs);
  }
  local okB = AIMarine.BuildDock(plan.siteB.dock, AIStation.STATION_NEW);
  local errorB = okB ? 0 : AIError.GetLastError();
  if (okB && AIMarine.IsDockTile(plan.siteB.dock)) dockB = plan.siteB.dock;
  result.opcodes += budget.end("build_docks");
  if (dockB == null) {
    result.error = errorB; OpexWaterRollback(dockA, null, null, null); result.reason = "BDOCK";
    return OpexWaterStampCost(result, costs);
  }
  local stationA = AIStation.GetStationID(dockA);
  local stationB = AIStation.GetStationID(dockB);
  if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB) || stationA == stationB) {
    OpexWaterRollback(dockA, dockB, null, null); result.reason = "STATION"; return OpexWaterStampCost(result, costs);
  }

  local orderDistance = AIOrder.GetOrderDistance(AIVehicle.VT_WATER, dockA, dockB);
  if (orderDistance < 0 || !OpexWaterHasRange(catalog, orderDistance)) {
    OpexWaterRollback(dockA, dockB, null, null); result.reason = "RANGE"; return OpexWaterStampCost(result, costs);
  }

  /* Les fronts et leur composant sont relus apres les constructions reelles. */
  budget.begin();
  local accessA = OpexWaterDockAccess(dockA);
  local accessB = OpexWaterDockAccess(dockB);
  if (accessA == null || accessB == null) {
    result.opcodes += budget.end("build_water_depot");
    OpexWaterRollback(dockA, dockB, null, null); result.reason = "NOWATER"; return OpexWaterStampCost(result, costs);
  }
  local realA = { dock = dockA, waterTiles = accessA.fronts };
  local realB = { dock = dockB, waterTiles = accessB.fronts };
  /* Verification historique de connectivite apres construction des quais. */
  if (OpexWaterFindConnection(realA, realB) < 0) {
    result.opcodes += budget.end("build_water_depot");
    OpexWaterRollback(dockA, dockB, null, null); result.reason = "NOWATER"; return OpexWaterStampCost(result, costs);
  }
  local depotPlan = OpexWaterFindDepot(realA, realB);
  if (depotPlan == null) {
    result.opcodes += budget.end("build_water_depot");
    OpexWaterRollback(dockA, dockB, null, null); result.reason = "NOWATER"; return OpexWaterStampCost(result, costs);
  }
  local depotOk = AIMarine.BuildWaterDepot(depotPlan.tile, depotPlan.front);
  local depotError = depotOk ? 0 : AIError.GetLastError();
  if (depotOk && AIMarine.IsWaterDepotTile(depotPlan.tile)) depot = depotPlan.tile;
  result.opcodes += budget.end("build_water_depot");
  if (depot == null) {
    result.error = depotError; OpexWaterRollback(dockA, dockB, null, null); result.reason = "DEPOT";
    return OpexWaterStampCost(result, costs);
  }

  budget.begin();
  /* G7S4 : utiliser le navire elu par OpexWaterEconomics (meilleur ROI), pas le plus gros.
   * L'ancien code choisissait par capacite maximale, ce qui pouvait elire un navire lent
   * et cher dont le ROI n'avait jamais ete chiffre par le portefeuille. On valide la
   * capacite reelle de refit dans le depot et on retombe sur le scan uniquement en echec. */
  local chosen = null;
  local chosenCapacity = 0;
  if (("economics" in plan) && plan.economics != null && ("ship" in plan.economics)) {
    local elected = plan.economics.ship;
    if (elected.maxOrderDistance <= 0 || orderDistance <= elected.maxOrderDistance) {
      local cap = AIVehicle.GetBuildWithRefitCapacity(depot, elected.id, catalog.paxCargo);
      if (cap > 0) {
        chosen = elected;
        chosenCapacity = cap;
      }
    }
  }
  if (chosen == null) {
    foreach (candidate in catalog.ships) {
      if (candidate.maxOrderDistance > 0 && orderDistance > candidate.maxOrderDistance) continue;
      local capacity = AIVehicle.GetBuildWithRefitCapacity(depot, candidate.id, catalog.paxCargo);
      if (capacity > chosenCapacity ||
          (capacity == chosenCapacity && capacity > 0 &&
           (chosen == null || candidate.speed > chosen.speed ||
            (candidate.speed == chosen.speed && candidate.price < chosen.price)))) {
        chosen = candidate;
        chosenCapacity = capacity;
      }
    }
  }
  if (chosen == null || chosenCapacity <= 0) {
    result.opcodes += budget.end("build_ships");
    OpexWaterRollback(dockA, dockB, depot, null); result.reason = "REFIT"; return OpexWaterStampCost(result, costs);
  }
  ship = AIVehicle.BuildVehicleWithRefit(depot, chosen.id, catalog.paxCargo);
  local shipError = AIError.GetLastError();
  if (!AIVehicle.IsValidVehicle(ship)) {
    result.error = shipError; result.opcodes += budget.end("build_ships");
    OpexWaterRollback(dockA, dockB, depot, null); result.reason = "SHIP"; return OpexWaterStampCost(result, costs);
  }
  if (AIVehicle.GetCapacity(ship, catalog.paxCargo) <= 0) {
    result.opcodes += budget.end("build_ships"); OpexWaterRollback(dockA, dockB, depot, ship);
    result.reason = "PAX"; return OpexWaterStampCost(result, costs);
  }
  local maxOrderDistance = AIEngine.GetMaximumOrderDistance(chosen.id);
  if (maxOrderDistance > 0 && orderDistance > maxOrderDistance) {
    result.opcodes += budget.end("build_ships"); OpexWaterRollback(dockA, dockB, depot, ship);
    result.reason = "RANGE"; return OpexWaterStampCost(result, costs);
  }
  local orderA = AIOrder.AppendOrder(ship, dockA, AIOrder.OF_NONE);
  local errorOrderA = orderA ? 0 : AIError.GetLastError();
  local orderB = AIOrder.AppendOrder(ship, dockB, AIOrder.OF_NONE);
  local errorOrderB = orderB ? 0 : AIError.GetLastError();
  if (!orderA || !orderB || AIOrder.GetOrderCount(ship) != 2) {
    result.error = !orderA ? errorOrderA : errorOrderB; result.opcodes += budget.end("build_ships");
    OpexWaterRollback(dockA, dockB, depot, ship); result.reason = "ORDERS"; return OpexWaterStampCost(result, costs);
  }
  local started = AIVehicle.StartStopVehicle(ship);
  local startError = started ? 0 : AIError.GetLastError();
  if (!started) {
    result.error = startError; result.opcodes += budget.end("build_ships");
    OpexWaterRollback(dockA, dockB, depot, ship); result.reason = "START"; return OpexWaterStampCost(result, costs);
  }
  result.opcodes += budget.end("build_ships");
  result.ok = true; result.reason = "OK"; result.dockA = dockA; result.dockB = dockB;
  result.stationA = stationA; result.stationB = stationB; result.depot = depot; result.vehicle = ship;
  return OpexWaterStampCost(result, costs);
}

/* Une ligne eau ne porte qu'un navire. Son depot, son moteur et ses deux quais
 * sont conserves dans la ligne, ce qui permet de reconstruire apres un crash
 * sans template vivant ni replanification geometrique. */
function OpexWaterRefleetCrashedShip(line)
{
  local result = { added = 0, reason = "" };
  if (!(("refleetEngine" in line) && line.refleetEngine >= 0) ||
      !("depot" in line) || !AIMarine.IsWaterDepotTile(line.depot)) {
    result.reason = "NOMETADATA"; return result;
  }
  if (!AIMarine.IsDockTile(line.stationA) || !AIMarine.IsDockTile(line.stationB)) {
    result.reason = "NODOCK"; return result;
  }
  if (AIVehicle.GetBuildWithRefitCapacity(line.depot, line.refleetEngine, line.cargo) <= 0) {
    result.reason = "REFIT"; return result;
  }
  local price = AIEngine.GetPrice(line.refleetEngine);
  if (price <= 0 || AICompany.GetBankBalance(AICompany.COMPANY_SELF) < price) {
    result.reason = "CASH"; return result;
  }
  local ship = AIVehicle.BuildVehicleWithRefit(line.depot, line.refleetEngine, line.cargo);
  if (!AIVehicle.IsValidVehicle(ship)) { result.reason = "BUILD"; return result; }
  if (!AIOrder.AppendOrder(ship, line.stationA, AIOrder.OF_NONE) ||
      !AIOrder.AppendOrder(ship, line.stationB, AIOrder.OF_NONE) || AIOrder.GetOrderCount(ship) != 2) {
    AIVehicle.SellVehicle(ship); result.reason = "ORDER"; return result;
  }
  if (!AIVehicle.StartStopVehicle(ship)) {
    if (AIVehicle.IsStoppedInDepot(ship)) AIVehicle.SellVehicle(ship);
    result.reason = "START"; return result;
  }
  if (!("vehicles" in line)) line.vehicles <- [];
  else if (line.vehicles == null) line.vehicles = [];
  line.vehicles.append(ship);
  if ("vehicle" in line) line.vehicle = ship;
  else line.vehicle <- ship;
  result.added = 1; result.reason = "OK";
  return result;
}
