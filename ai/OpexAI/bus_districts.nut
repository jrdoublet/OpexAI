// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Cache reconstructible des sites de bus. Aucune reservation speculative ne
 * survit au chantier. La carte est l'autorite, y compris apres Load. */
/* Heuristiques historiques, sans derivation citee :
 * cache 90 jours, rayon sqrt(maisons) min 4, 12 sites/32 essais, budgets 120k/24k
 * opcodes et 4 essais ; BFS 32/48, rayons 6/4, reserves 50k/15k/25k livres,
 * 2 fourgons/mois, seuil 500 livres, plafond 8 bus, 2 conserves et 20 passagers.
 * Les seuils de task_road recopies ici gardent leur provenance historique. */
function OpexBusDistrictOccupied(townId)
{
  local out = [];
  local stations = AIStationList(AIStation.STATION_BUS_STOP);
  for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
    if (AIStation.GetNearestTown(id) != townId) continue;
    local tiles = AITileList_StationType(id, AIStation.STATION_BUS_STOP);
    for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next())
      out.append(tile);
  }
  return out;
}

/* Une liste de nos gares par generation de candidats,
 * avant le chrono du premier site. Cette passe ne fait que des sondages.
 * Grouper les identifiants dans l'ordre de la liste, puis relire les
 * quais de la seule ville demandee, comme dans OpexBusDistrictOccupied. */
function OpexBusDistrictOccupiedIndexed(townId)
{
  local groups = this.byTown;
  if (groups == null) {
    groups = {};
    local stations = AIStationList(AIStation.STATION_BUS_STOP);
    for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
      local town = AIStation.GetNearestTown(id);
      if (!(town in groups)) groups[town] <- [];
      groups[town].append(id);
    }
    this.byTown = groups;
  }
  local out = [];
  if (townId in groups) {
    foreach (id in groups[townId]) {
      local tiles = AITileList_StationType(id, AIStation.STATION_BUS_STOP);
      for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next())
        out.append(tile);
    }
  }
  return out;
}

function OpexRoadSoloPaxCandidatesIndexed(catalog, lines, out, stats,
                           abandonedPairs = null, targetKind = null, targetId = -1)
{
  // bindenv utilise une reference faible : garder la portee locale vivante.
  local scope = { byTown = null, OpexBusDistrictOccupied = OpexBusDistrictOccupiedIndexed };
  scope.OpexBusDistrictSites <- OpexBusDistrictSites.bindenv(scope);
  local scan = OpexRoadSoloPaxCandidatesBeforeIndexed.bindenv(scope);
  scan(catalog, lines, out, stats, abandonedPairs, targetKind, targetId);
}

function OpexBusDistrictAxis(tile)
{
  if (!AIRoad.IsRoadTile(tile) || AITile.IsStationTile(tile)
      || AIRoad.IsRoadDepotTile(tile)) return 0;
  local width = AIMap.GetMapSizeX();
  local xConnected = false;
  local yConnected = false;
  foreach (offset in [1, -1, width, -width]) {
    local neighbour = tile + offset;
    if (!AIMap.IsValidTile(neighbour) || AIMap.DistanceManhattan(tile, neighbour) != 1) continue;
    if (!AIRoad.AreRoadTilesConnected(tile, neighbour)
        && !AIRoad.AreRoadTilesConnected(neighbour, tile)) continue;
    if (offset == 1 || offset == -1) xConnected = true;
    else yConnected = true;
  }
  if (xConnected == yConnected) return 0; // virage, carrefour ou route isolee
  return xConnected ? 1 : width;
}

function OpexBusDistrictSortDistance(a, b)
{
  if (a.d < b.d) return -1;
  if (a.d > b.d) return 1;
  return 0;
}

/* Reserve the geometry of a neighbourhood before excluding the next one.
 * Test mode does not create a StationID: real joins are rechecked later. */
function OpexBusDistrictJoinedPreflight(tile, axis, excluded, coverage)
{
  local out = [];
  if (ROAD_BUS_EXTRA_STOPS_MAX <= 0) return out;
  foreach (offset in [axis, -axis]) {
    if (out.len() >= ROAD_BUS_EXTRA_STOPS_MAX) break;
    local neighbour = tile + offset;
    if (!AIMap.IsValidTile(neighbour) || AIMap.DistanceManhattan(tile, neighbour) != 1
        || OpexBusDistrictAxis(neighbour) != axis
        || OpexRoadCatchmentOverlaps(neighbour, excluded, coverage)) continue;
    local ok = false;
    { local test = AITestMode();
      ok = AIRoad.BuildDriveThroughRoadStation(neighbour, neighbour + axis,
          AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW); }
    if (ok) out.append(neighbour);
  }
  return out;
}

function OpexBusDistrictSites(town, cargo, coverage)
{
  local today = AIDate.GetCurrentDate();
  local occupied = OpexBusDistrictOccupied(town.id);
  local entry = town.id in ROAD_BUS_SITE_CACHE ? ROAD_BUS_SITE_CACHE[town.id] : null;
  if (entry == null || !("sites" in entry) || today - entry.date >= 90) {
    local mark = OpexOpsMeasureBegin();
    local radius = sqrt(AITown.GetHouseCount(town.id)).tointeger();
    if (radius < 4) radius = 4;
    if (radius > ROAD_TOWN_SEARCH_RADIUS) radius = ROAD_TOWN_SEARCH_RADIUS;
    local cx = AIMap.GetTileX(town.tile), cy = AIMap.GetTileY(town.tile);
    local x0 = cx - radius, y0 = cy - radius;
    local x1 = cx + radius, y1 = cy + radius;
    if (x0 < 1) x0 = 1;
    if (y0 < 1) y0 = 1;
    if (x1 >= AIMap.GetMapSizeX() - 1) x1 = AIMap.GetMapSizeX() - 2;
    if (y1 >= AIMap.GetMapSizeY() - 1) y1 = AIMap.GetMapSizeY() - 2;
    local corner = AIMap.GetTileIndex(x0, y0);
    // Meme unite (tuiles productrices), aucun recouvrement de sommes rad=3.
    local producers = AITile.GetCargoProduction(corner, cargo, x1-x0+1, y1-y0+1, 0);
    local tiles = AITileList();
    tiles.AddRectangle(corner, AIMap.GetTileIndex(x1, y1));
    tiles.Valuate(AIRoad.IsRoadTile);
    tiles.KeepValue(1);
    tiles.Valuate(AITile.GetClosestTown);
    tiles.KeepValue(town.id);
    tiles.Valuate(AITile.GetCargoAcceptance, cargo, 1, 1, coverage);
    tiles.KeepAboveValue(7);
    tiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, coverage);
    tiles.KeepAboveValue(0);
    tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
    local sites = [], excluded = [];
    foreach (tile in occupied) excluded.append(tile);
    local tested = 0, corners = 0, overlap = 0;
    for (local tile = tiles.Begin(); !tiles.IsEnd() && sites.len() < 12; tile = tiles.Next()) {
      if (tested >= 32 || OpexOpsMeasureEnd(mark) >= BUS_DISTRICT_SEARCH_OPS) break;
      if (OpexRoadCatchmentOverlaps(tile, excluded, coverage)) { overlap++; continue; }
      local axis = OpexBusDistrictAxis(tile);
      if (axis == 0) { corners++; continue; }
      local front = tile + axis, back = tile - axis;
      if (!AIMap.IsValidTile(front) || !AIMap.IsValidTile(back)
          || AIMap.DistanceManhattan(tile, front) != 1
          || AIMap.DistanceManhattan(tile, back) != 1) continue;
      local ok = false;
      tested++;
      { local test = AITestMode();
        ok = AIRoad.BuildDriveThroughRoadStation(tile, front,
            AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW); }
      if (!ok) continue;
      local joined = OpexBusDistrictJoinedPreflight(tile, axis, excluded, coverage);
      sites.append({ tile = tile, front = front, front2 = back,
          driveThrough = true, townId = town.id, prod = tiles.GetValue(tile),
          accept = 8, score = tiles.GetValue(tile), claimed = false, joined = joined });
      foreach (plannedTile in joined) excluded.append(plannedTile);
      excluded.append(tile);
    }
    // Repli en baie : utilise le chercheur existant, seulement sans site DT.
    if (sites.len() == 0) {
      local hunt = OpexRoadSites(town.tile, town.id, cargo, AIRoad.ROADVEHTYPE_BUS,
          coverage, true, radius, town.tile, true, occupied);
      foreach (site in hunt.sites) {
        if (sites.len() >= 12) break;
        if (OpexRoadCatchmentOverlaps(site.tile, excluded, coverage)) continue;
        site.prod <- AITile.GetCargoProduction(site.tile, cargo, 1, 1, coverage);
        if (site.prod <= 0) continue;
        site.driveThrough <- false;
        site.townId <- town.id;
        site.claimed <- false;
        sites.append(site); excluded.append(site.tile);
      }
    }
    entry = { date = today, sites = sites, producers = producers };
    ROAD_BUS_SITE_CACHE[town.id] <- entry;
    if (DECISION_LOG) OpexDecide("BUS_DISTRICT_SCAN", "town=" + town.id
        + " tiles=" + tiles.Count() + " tests=" + tested + " corners=" + corners
        + " overlap=" + overlap + " sites=" + sites.len() + " producers=" + producers
        + " ops=" + OpexOpsMeasureEnd(mark));
  }
  local monthly = AITown.GetLastMonthProduction(town.id, cargo);
  local out = [];
  foreach (site in entry.sites) {
    site.claimed = OpexRoadCatchmentOverlaps(site.tile, occupied, coverage);
    if (site.claimed || AITile.IsStationTile(site.tile) || entry.producers <= 0) continue;
    local captured = site.prod < entry.producers ? site.prod : entry.producers;
    site.monthly <- monthly * captured / entry.producers;
    // La note est appliquee UNE fois par OpexRoadLineEconomics (headway).
    site.value <- site.monthly;
    if (site.monthly > 0) out.append(site);
  }
  return out;
}

/* Utiliser uniquement des routes deja raccordees, sans terrassement ni
 * branche morte. Les ordres existants vers A/B designent leur StationID :
 * les quais joints sont donc accessibles sans dupliquer les ordres. */
function OpexBusDistrictBuildExtraStop(catalog, line, side, tiles)
{
  local out = { ok = false, tile = -1, reason = "NO_SITE" };
  local root = side == 0 ? line.stationA : line.stationB;
  if (!AIRoad.IsRoadStationTile(root) || !AICompany.IsMine(AITile.GetOwner(root))) {
    out.reason = "ROOT"; return out;
  }
  AIRoad.SetCurrentRoadType(catalog.roadType);
  local id = AIStation.GetStationID(root);
  local rootFront = AIRoad.GetRoadStationFrontTile(root);
  local passenger = AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS);
  local vehType = passenger ? AIRoad.ROADVEHTYPE_BUS : AIRoad.ROADVEHTYPE_TRUCK;
  local price = AIRoad.GetBuildCost(catalog.roadType,
      passenger ? AIRoad.BT_BUS_STOP : AIRoad.BT_TRUCK_STOP);
  if (price <= 0 || AICompany.GetBankBalance(AICompany.COMPANY_SELF) < price + 50000) {
    out.reason = "CASH"; return out;
  }
  local mark = OpexOpsMeasureBegin();
  local anchors = [root];
  foreach (tile in tiles) anchors.append(tile);
  local offsets = [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()];
  local seen = {};
  local tested = 0;
  // Au plus 4 ancres x 4 voisins ; quatre preflights, BFS 32 noeuds.
  foreach (anchor in anchors) {
    foreach (offset in offsets) {
      if (OpexOpsMeasureEnd(mark) >= BUS_DISTRICT_SITE_OPS || tested >= 4) {
        out.reason = "BUDGET"; return out;
      }
      local tile = anchor + offset;
      if (!AIMap.IsValidTile(tile) || AIMap.DistanceManhattan(anchor, tile) != 1
          || tile in seen) continue;
      seen[tile] <- true;
      if (!AIRoad.IsRoadTile(tile) || AITile.IsStationTile(tile)
          || AIRoad.IsRoadDepotTile(tile)) continue;
      if (passenger && ROAD_BUS_NATIVE_SITES) {
        local neighbours = OpexRoadOurBusTiles();
        local otherDistrict = [];
        foreach (existing in neighbours) {
          if (AIStation.GetStationID(existing) != id) otherDistrict.append(existing);
        }
        if (OpexRoadCatchmentOverlaps(tile, otherDistrict,
            AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP))) continue;
      }
      foreach (axis in [1, AIMap.GetMapSizeX()]) {
        local front = tile + axis;
        local back = tile - axis;
        // Ne pas convertir un carrefour : le quai traversant supprimerait
        // l'acces lateral d'un ancien terminus ou d'une autre route.
        local lateral = axis == 1 ? AIMap.GetMapSizeX() : 1;
        local crossing = false;
        foreach (neighbour in [tile + lateral, tile - lateral]) {
          if (AIMap.IsValidTile(neighbour) && AIMap.DistanceManhattan(tile, neighbour) == 1
              && (AIRoad.AreRoadTilesConnected(tile, neighbour)
                  || AIRoad.AreRoadTilesConnected(neighbour, tile))) crossing = true;
        }
        if (crossing) continue;
        if (!AIMap.IsValidTile(front) || !AIMap.IsValidTile(back)
            || AIMap.DistanceManhattan(tile, front) != 1
            || AIMap.DistanceManhattan(tile, back) != 1
            || !AIRoad.AreRoadTilesConnected(tile, front)
            || !AIRoad.AreRoadTilesConnected(front, tile)
            || !AIRoad.AreRoadTilesConnected(tile, back)
            || !AIRoad.AreRoadTilesConnected(back, tile)) continue;
        if (OpexOpsMeasureEnd(mark) >= BUS_DISTRICT_SITE_OPS || tested >= 4) {
          out.reason = "BUDGET"; return out;
        }
        tested++;
        if (OpexRoadBfsPath(front, rootFront, 32) == null
            || OpexRoadBfsPath(rootFront, front, 32) == null) continue;
        if (OpexOpsMeasureEnd(mark) >= BUS_DISTRICT_SITE_OPS) { out.reason = "BUDGET"; return out; }
        local canBuild = false;
        local cost = 0;
        { local accounting = AIAccounting();
          local test = AITestMode();
          canBuild = AIRoad.BuildDriveThroughRoadStation(tile, front, vehType, id);
          cost = accounting.GetCosts(); }
        if (!canBuild) continue;
        local cashReserve = 50000;
        if (cost < 0 || AICompany.GetBankBalance(AICompany.COMPANY_SELF) < cost + cashReserve) {
          out.reason = "CASH"; return out;
        }
        local built = AIRoad.BuildDriveThroughRoadStation(tile, front, vehType, id);
        local ours = AIRoad.IsRoadStationTile(tile) && AICompany.IsMine(AITile.GetOwner(tile));
        if (built && ours && AIStation.GetStationID(tile) == id
            && AIRoad.AreRoadTilesConnected(root, rootFront)
            && AIRoad.AreRoadTilesConnected(rootFront, root)
            && AIRoad.AreRoadTilesConnected(tile, front)
            && AIRoad.AreRoadTilesConnected(front, tile)
            && AIRoad.AreRoadTilesConnected(tile, back)
            && AIRoad.AreRoadTilesConnected(back, tile)) {
          out.ok = true; out.tile = tile; out.reason = "OK";
        } else {
          out.reason = "BUILD";
          if (ours && !AIRoad.RemoveRoadStation(tile)) {
            out.reason = "ROLLBACK"; out.tile = tile;
          }
        }
        return out; // Une seule commande effective par extremite.
      }
    }
  }
  return out;
}

/* Compter chaque arret physique une seule fois, meme s'il figure dans les deux inventaires.
 * Reconstruit aussi les tuiles absentes d'une ancienne projection Save. */
function OpexBusDistrictReconcileStops(line)
{
  line.extraRoadStops <- [[], []];
  for (local side = 0; side < 2; side++) {
    local root = side == 0 ? line.stationA : line.stationB;
    if (!AIRoad.IsRoadStationTile(root) || !AICompany.IsMine(AITile.GetOwner(root))) continue;
    local kind = AICargo.HasCargoClass(line.cargo, AICargo.CC_PASSENGERS)
        ? AIStation.STATION_BUS_STOP : AIStation.STATION_TRUCK_STOP;
    local tiles = AITileList_StationType(AIStation.GetStationID(root), kind);
    for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next()) {
      if (("extraStopToRemove" in line) && tile == line.extraStopToRemove) continue;
      if (tile != root) line.extraRoadStops[side].append(tile);
    }
    local count = 1 + line.extraRoadStops[side].len();
    if (side == 0) line.nStopsA = count;
    else line.nStopsB = count;
  }
}

function OpexBusDistrictCleanupExtraStop(line)
{
  if (!("extraStopToRemove" in line) || line.extraStopToRemove < 0) return;
  local tile = line.extraStopToRemove;
  if (!AIRoad.IsRoadStationTile(tile) || !AICompany.IsMine(AITile.GetOwner(tile))
      || AIRoad.RemoveRoadStation(tile)) line.extraStopToRemove = -1;
}

function OpexBusDistrictManageStops(catalog, line, have, capacity, waitingA, waitingB, moving, month)
{
  OpexBusDistrictReconcileStops(line);
  if (("extraStopToRemove" in line) && line.extraStopToRemove >= 0) return;
  if (ROAD_BUS_EXTRA_STOPS_MAX <= 0 || capacity <= 0 || moving <= 0) return;
  if (("extraStopAttemptMonth" in line) && line.extraStopAttemptMonth == month) return;
  local stops = line.nStopsA < line.nStopsB ? line.nStopsA : line.nStopsB;
  local cap = OpexRoadPhysicalVehicleCap(line.nStopsA, line.nStopsB);
  // ROAD_INITIAL_FLEET_SIZE fixe le plafond lors de la reconstitution de la flotte.
  if (ROAD_INITIAL_FLEET_SIZE > 0) cap = ROAD_INITIAL_FLEET_SIZE * stops;
  local waiting = waitingA > waitingB ? waitingA : waitingB;
  if (have < cap || waiting <= cap * capacity) return;
  line.extraStopAttemptMonth <- month; // Echecs et manque de caisse dedupliques aussi.
  if (!("extraRoadStops" in line)) line.extraRoadStops <- [[], []];
  // Les deux extremites limitantes sont concernees, meme un puits de fret.
  for (local side = 0; side < 2; side++) {
    local count = side == 0 ? line.nStopsA : line.nStopsB;
    local tiles = line.extraRoadStops[side];
    if (count > stops || count >= 1 + ROAD_BUS_EXTRA_STOPS_MAX) continue;
    local result = OpexBusDistrictBuildExtraStop(catalog, line, side, tiles);
    if (result.reason == "ROLLBACK") line.extraStopToRemove <- result.tile;
    if (result.ok) {
      tiles.append(result.tile);
      if (side == 0) line.nStopsA++;
      else line.nStopsB++;
      OpexAirInvalidateSiteValidity();
    }
    if (DECISION_LOG) OpexDecide("ROAD1Y_EXTRA_STOPS",
        "phase=build line=" + line.lineId + " side=" + side
        + " ok=" + result.ok + " reason=" + result.reason + " tile=" + result.tile
        + " stops_a=" + line.nStopsA + " stops_b=" + line.nStopsB);
    if (result.reason == "ROLLBACK") break;
  }
}

/* Ligne postale fille sur une paire de villes desservies par une ligne de bus rentable. */

function OpexBusDistrictOurTruckTiles(ai, townId)
{
  local tiles = [];
  foreach (line in ai._lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    local isPax = ("kind" in line) && line.kind == "pax";
    if (isPax) continue;
    local ends = [line.stationA, line.stationB];
    foreach (t in ends) {
      if (typeof t != "integer" || !AIMap.IsValidTile(t)) continue;
      if (!AIRoad.IsRoadStationTile(t) || !AICompany.IsMine(AITile.GetOwner(t))) continue;
      if (AITile.GetClosestTown(t) == townId) tiles.append(t);
    }
  }
  return tiles;
}

function OpexBusDistrictFindMailSite(ai, catalog, townId, busTile, mailCargo)
{
  if (!AITown.IsValidTown(townId) || !AIMap.IsValidTile(busTile)
      || !AIRoad.IsRoadStationTile(busTile)) return null;
  local busFront = AIRoad.GetRoadStationFrontTile(busTile);
  if (!AIMap.IsValidTile(busFront)) return null;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
  local used = OpexBusDistrictOurTruckTiles(ai, townId);
  local center = AITown.GetLocation(townId);
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local bx = AIMap.GetTileX(busTile);
  local by = AIMap.GetTileY(busTile);
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local cands = [];
  for (local pass = 0; pass < 2; pass++) {
    local ox = pass == 0 ? cx : bx;
    local oy = pass == 0 ? cy : by;
    local rad = pass == 0 ? 6 : 4;
    for (local dx = -rad; dx <= rad; dx++) {
      for (local dy = -rad; dy <= rad; dy++) {
        local x = ox + dx;
        local y = oy + dy;
        if (x <= 0 || y <= 0 || x >= mapX - 1 || y >= mapY - 1) continue;
        if (pass == 1) {
          local cdx = x - cx; if (cdx < 0) cdx = -cdx;
          local cdy = y - cy; if (cdy < 0) cdy = -cdy;
          if (cdx <= 6 && cdy <= 6) continue;
        }
        local tile = AIMap.GetTileIndex(x, y);
        if (tile == busTile || !AIRoad.IsRoadTile(tile)
            || AIRoad.IsRoadDepotTile(tile) || AIRoad.IsRoadStationTile(tile)
            || AITile.IsStationTile(tile)) continue;
        if (AITile.GetClosestTown(tile) != townId) continue;
        if (OpexRoadCatchmentOverlaps(tile, used, coverage)) continue;
        local axis = OpexBusDistrictAxis(tile);
        if (axis == 0) continue;
        local front = tile + axis;
        local back = tile - axis;
        if (!AIMap.IsValidTile(front) || !AIMap.IsValidTile(back)) continue;
        local prod = AITile.GetCargoProduction(tile, mailCargo, 1, 1, coverage);
        if (prod <= 0) continue;
        local acc = AITile.GetCargoAcceptance(tile, mailCargo, 1, 1, coverage);
        if (acc < 8) continue;
        local score = prod * 100 + acc - AIMap.DistanceManhattan(tile, center);
        local item = { tile = tile, front = front, back = back, prod = prod, acc = acc, score = score };
        local pos = cands.len();
        cands.append(item);
        while (pos > 0 && cands[pos - 1].score < item.score) {
          cands[pos] = cands[pos - 1];
          pos--;
        }
        cands[pos] = item;
        if (cands.len() > 4) cands.pop();
      }
    }
  }
  foreach (c in cands) {
    if (OpexRoadBfsPath(c.front, busFront, 48) == null
        || OpexRoadBfsPath(busFront, c.front, 48) == null) continue;
    local canBuild = false;
    { local test = AITestMode();
      canBuild = AIRoad.BuildDriveThroughRoadStation(c.tile, c.front,
          AIRoad.ROADVEHTYPE_TRUCK, AIStation.STATION_NEW); }
    if (canBuild) return c;
  }
  return null;
}

function OpexBusDistrictFindLiveParentLine(ai, parentId)
{
  if (parentId < 0) return null;
  local p = ai._findLineById(parentId);
  if (p == null) return null;
  if (("scrapping" in p) && p.scrapping) return null;
  if (("deadStreak" in p) && p.deadStreak >= DEAD_STREAK_THRESHOLD) return null;
  if (!AIMap.IsValidTile(p.stationA) || !AIRoad.IsRoadStationTile(p.stationA)
      || !AICompany.IsMine(AITile.GetOwner(p.stationA))) return null;
  if (!AIMap.IsValidTile(p.stationB) || !AIRoad.IsRoadStationTile(p.stationB)
      || !AICompany.IsMine(AITile.GetOwner(p.stationB))) return null;
  return p;
}

function OpexBusDistrictScrapMailChild(ai, child, reason)
{
  if (("scrapping" in child) && child.scrapping) return;
  local parentId = ("parentLineId" in child) ? child.parentLineId : -1;
  if (parentId >= 0) {
    local p = ai._findLineById(parentId);
    if (p != null && ("mailChildLineId" in p) && p.mailChildLineId == child.lineId)
      p.mailChildLineId = -1;
  }
  ai._triggerScrapLine(child, reason);
  if (AIMap.IsValidTile(child.stationA) && AIRoad.IsRoadStationTile(child.stationA)
      && AICompany.IsMine(AITile.GetOwner(child.stationA)))
    AIRoad.RemoveRoadStation(child.stationA);
  if (AIMap.IsValidTile(child.stationB) && AIRoad.IsRoadStationTile(child.stationB)
      && AICompany.IsMine(AITile.GetOwner(child.stationB)))
    AIRoad.RemoveRoadStation(child.stationB);
  OpexDiagLog("ROAD1Y_MAIL action=abandon line=" + child.lineId
      + " parent=" + parentId
      + " pair=" + (("srcTown" in child) ? child.srcTown : -1) + ":" + (("dstTown" in child) ? child.dstTown : -1)
      + " tiles=" + child.stationA + ":" + child.stationB
      + " mail_vol=0 vans=" + (("vehCount" in child) ? child.vehCount : 0)
      + " reason=" + reason);
}

function OpexBusDistrictRefleetMail(ai, line, year)
{
  local parentId = ("parentLineId" in line) ? line.parentLineId : -1;
  if (OpexBusDistrictFindLiveParentLine(ai, parentId) == null) {
    OpexBusDistrictScrapMailChild(ai, line, "PARENT_ABANDONED");
    return;
  }
  if (!AIMap.IsValidTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationA)
      || !AICompany.IsMine(AITile.GetOwner(line.stationA))
      || !AIMap.IsValidTile(line.stationB) || !AIRoad.IsRoadStationTile(line.stationB)
      || !AICompany.IsMine(AITile.GetOwner(line.stationB))) {
    OpexBusDistrictScrapMailChild(ai, line, "STOP_LOST");
    return;
  }
  local stationA = AIStation.GetStationID(line.stationA);
  local stationB = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB)) {
    OpexBusDistrictScrapMailChild(ai, line, "STATION_INVALID");
    return;
  }
  local waitingA = AICargo.IsValidCargo(line.cargo) ? AIStation.GetCargoWaiting(stationA, line.cargo) : 0;
  local waitingB = AICargo.IsValidCargo(line.cargo) ? AIStation.GetCargoWaiting(stationB, line.cargo) : 0;
  local totalWaiting = waitingA + waitingB;
  local vehicles = OpexLineVehicleIds(line, stationA);
  local have = 0;
  local movingCount = 0;
  local liveCap = 0;
  local unitPrice = 0;
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    have++;
    if (AIVehicle.GetCurrentSpeed(v) > 0) movingCount++;
    if (liveCap <= 0) {
      local c = AIVehicle.GetCapacity(v, line.cargo);
      if (c > 0) liveCap = c;
    }
    if (unitPrice <= 0) unitPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(v));
  }
  line.vehCount <- have;
  local stopsA = ("nStopsA" in line) && line.nStopsA > 0 ? line.nStopsA : 1;
  local stopsB = ("nStopsB" in line) && line.nStopsB > 0 ? line.nStopsB : 1;
  local stops = stopsA < stopsB ? stopsA : stopsB;
  local mailCap = 2 * stops;
  if (ROAD_ONLY_STARTED && 12 > mailCap) mailCap = 12;
  local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
  if (("roadMailRefleetMonth" in line) && line.roadMailRefleetMonth == ym) return;
  local capacity = liveCap > 0 ? liveCap : (("capacity" in line) ? line.capacity : 0);
  if (have >= mailCap || movingCount <= 0 || capacity <= 0 || totalWaiting < capacity) return;
  if (unitPrice <= 0 && ai._catalog != null && (line.cargo in ai._catalog.roadEngineByCargo))
    unitPrice = ai._catalog.roadEngineByCargo[line.cargo].price;
  local cashReserve = 25000;
  if (ROAD_ONLY && AIDate.GetYear(AIDate.GetCurrentDate()) < OPEX_START_YEAR + 3) cashReserve = 5000;
  local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (unitPrice <= 0 || money < cashReserve + unitPrice) return;
  local want = totalWaiting / capacity;
  if (want > 2) want = 2;
  if (have + want > mailCap) want = mailCap - have;
  local canPay = (money - cashReserve) / unitPrice;
  if (want > canPay) want = canPay;
  if (want <= 0) return;
  line.roadMailRefleetMonth <- ym;
  local refill = OpexRoadRefleet(ai._catalog, line, have, have + want);
  if (refill.added > 0) {
    line.vehCount <- refill.after;
    if (("trains" in line) && line.trains < refill.after) line.trains = refill.after;
    OpexDiagLog("ROAD1Y_MAIL action=refleet line=" + line.lineId
        + " parent=" + parentId + " pair=" + line.srcTown + ":" + line.dstTown
        + " tiles=" + line.stationA + ":" + line.stationB
        + " mail_vol=" + totalWaiting + " vans=" + refill.after
        + " added=" + refill.added + " reason=OK");
  } else {
    OpexDiagLog("ROAD1Y_MAIL action=fail line=" + line.lineId
        + " parent=" + parentId + " pair=" + line.srcTown + ":" + line.dstTown
        + " tiles=" + line.stationA + ":" + line.stationB
        + " mail_vol=" + totalWaiting + " vans=" + have
        + " added=0 reason=REFLEET_" + refill.reason);
  }
}

// OpenTTD 15.3 CalendarTime::DAYS_IN_YEAR (src/timer/timer_game_calendar.h).
const BUS_DISTRICT_DAYS_IN_YEAR = 365;
// Plancher de rayon de OpexBusDistrictSites (bus_districts.nut:73).
const BUS_DISTRICT_TOWN_MIN_RADIUS = 4;

function OpexBusDistrictMonthlyMail(townId, cargo, siteTile)
{
  local coverage = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
  local center = AITown.GetLocation(townId);
  local radius = sqrt(AITown.GetHouseCount(townId)).tointeger();
  if (radius < BUS_DISTRICT_TOWN_MIN_RADIUS) radius = BUS_DISTRICT_TOWN_MIN_RADIUS;
  if (radius > ROAD_TOWN_SEARCH_RADIUS) radius = ROAD_TOWN_SEARCH_RADIUS;
  local cx = AIMap.GetTileX(center), cy = AIMap.GetTileY(center);
  local sx = AIMap.GetTileX(siteTile), sy = AIMap.GetTileY(siteTile);
  local sx0 = sx - coverage, sy0 = sy - coverage;
  local sx1 = sx + coverage, sy1 = sy + coverage;
  local x0 = cx - radius, y0 = cy - radius;
  local x1 = cx + radius, y1 = cy + radius;
  if (sx0 < x0) x0 = sx0;
  if (sy0 < y0) y0 = sy0;
  if (sx1 > x1) x1 = sx1;
  if (sy1 > y1) y1 = sy1;
  if (x0 < 1) x0 = 1;
  if (y0 < 1) y0 = 1;
  if (x1 >= AIMap.GetMapSizeX() - 1) x1 = AIMap.GetMapSizeX() - 2;
  if (y1 >= AIMap.GetMapSizeY() - 1) y1 = AIMap.GetMapSizeY() - 2;
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(x0, y0), AIMap.GetTileIndex(x1, y1));
  tiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  tiles.KeepAboveValue(0);
  local owned = AITileList();
  owned.AddList(tiles);
  owned.Valuate(AITile.GetClosestTown);
  owned.KeepValue(townId);
  tiles.KeepList(owned);
  local total = 0;
  local captured = 0;
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    local prod = tiles.GetValue(t);
    total += prod;
    local tx = AIMap.GetTileX(t), ty = AIMap.GetTileY(t);
    if (tx >= sx0 && tx <= sx1 && ty >= sy0 && ty <= sy1) captured += prod;
  }
  if (total <= 0) return 0;
  return AITown.GetLastMonthProduction(townId, cargo) * captured / total;
}

function OpexBusDistrictBuildMailChild(ai, parentLine, cashReserve)
{
  local catalog = ai._catalog;
  local mailCargo = catalog.mailCargo;
  local engine = catalog.roadEngineByCargo[mailCargo];
  local townA = parentLine.srcTown;
  local townB = parentLine.dstTown;
  local siteA = OpexBusDistrictFindMailSite(ai, catalog, townA, parentLine.stationA, mailCargo);
  local siteB = siteA != null ? OpexBusDistrictFindMailSite(ai, catalog, townB, parentLine.stationB, mailCargo) : null;
  if (siteA == null || siteB == null) {
    if (ROAD_ONLY_STARTED) parentLine.roadMailSiteUnavailable <- 1;
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB
        + " tiles=" + (siteA != null ? siteA.tile : -1) + ":" + (siteB != null ? siteB.tile : -1)
        + " mail_vol=0 vans=0 reason=" + (siteA == null ? "NO_SITE_A" : "NO_SITE_B"));
    return false;
  }
  local mailVol = OpexBusDistrictMonthlyMail(townA, mailCargo, siteA.tile)
      + OpexBusDistrictMonthlyMail(townB, mailCargo, siteB.tile);
  local refitCap = OpexRoadRefitCapacity(parentLine.depot, engine, mailCargo);
  if (refitCap <= 0) {
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=REFIT_CAP");
    return false;
  }
  AIRoad.SetCurrentRoadType(catalog.roadType);
  if (!MODE_ROAD || !OpexModeAllowedByGame("road")) return false;
  local okA = AIRoad.BuildDriveThroughRoadStation(siteA.tile, siteA.front,
      AIRoad.ROADVEHTYPE_TRUCK, AIStation.STATION_NEW);
  local validA = okA && AIRoad.IsRoadStationTile(siteA.tile)
      && AICompany.IsMine(AITile.GetOwner(siteA.tile))
      && AIRoad.AreRoadTilesConnected(siteA.tile, siteA.front)
      && AIRoad.AreRoadTilesConnected(siteA.tile, siteA.back);
  if (!validA) {
    if (AIRoad.IsRoadStationTile(siteA.tile) && AICompany.IsMine(AITile.GetOwner(siteA.tile)))
      AIRoad.RemoveRoadStation(siteA.tile);
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=BUILD_STOP_A");
    return false;
  }
  local okB = AIRoad.BuildDriveThroughRoadStation(siteB.tile, siteB.front,
      AIRoad.ROADVEHTYPE_TRUCK, AIStation.STATION_NEW);
  local stIdA = AIStation.GetStationID(siteA.tile);
  local stIdB = AIStation.GetStationID(siteB.tile);
  local validB = okB && AIRoad.IsRoadStationTile(siteB.tile)
      && AICompany.IsMine(AITile.GetOwner(siteB.tile))
      && AIStation.IsValidStation(stIdA) && AIStation.IsValidStation(stIdB) && stIdA != stIdB
      && AIRoad.AreRoadTilesConnected(siteB.tile, siteB.front)
      && AIRoad.AreRoadTilesConnected(siteB.tile, siteB.back);
  if (!validB) {
    if (AIRoad.IsRoadStationTile(siteB.tile) && AICompany.IsMine(AITile.GetOwner(siteB.tile)))
      AIRoad.RemoveRoadStation(siteB.tile);
    if (AIRoad.IsRoadStationTile(siteA.tile) && AICompany.IsMine(AITile.GetOwner(siteA.tile)))
      AIRoad.RemoveRoadStation(siteA.tile);
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=BUILD_STOP_B");
    return false;
  }
  local mailSatellites = null;
  local spreadLine = null;
  if (ROAD_ONLY_STARTED) {
    spreadLine = {
      mode = "road",
      kind = "mail_pax",
      cargo = mailCargo,
      lineId = -1,
      stationA = siteA.tile,
      stationB = siteB.tile,
      nStopsA = 1,
      nStopsB = 1
    };
    OpexRoadSpreadBuildStops(catalog, spreadLine, "A", AIRoad.ROADVEHTYPE_TRUCK, 2);
    OpexRoadSpreadBuildStops(catalog, spreadLine, "B", AIRoad.ROADVEHTYPE_TRUCK, 2);
    OpexRoadSpreadMarkDone(spreadLine, AIDate.GetCurrentDate());
    mailSatellites = [];
    if ("catchmentStopsA" in spreadLine) {
      foreach (tile in spreadLine.catchmentStopsA)
        mailSatellites.append({ tile = tile, id = stIdA });
    }
    if ("catchmentStopsB" in spreadLine) {
      foreach (tile in spreadLine.catchmentStopsB)
        mailSatellites.append({ tile = tile, id = stIdB });
    }
  }
  local wantVans = (mailVol >= 2 * refitCap
      && AICompany.GetBankBalance(AICompany.COMPANY_SELF) >= cashReserve + 2 * engine.price
      && OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 2)) ? 2 : 1;
  local built = [];
  local first = OpexModeAllowedByGame("road")
      ? AIVehicle.BuildVehicleWithRefit(parentLine.depot, engine.id, mailCargo) : null;
  if (first == null || !AIVehicle.IsValidVehicle(first)) {
    OpexRoadRollback(siteA.tile, siteB.tile, null, built, null, mailSatellites);
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=BUILD_VEH");
    return false;
  }
  built.append(first);
  local cap = AIVehicle.GetCapacity(first, mailCargo);
  local orderFlags = AIOrder.OF_NONE | AIOrder.OF_NON_STOP_INTERMEDIATE;
  local ordersOk = cap > 0
      && AIOrder.AppendOrder(first, siteA.tile, orderFlags)
      && AIOrder.AppendOrder(first, siteB.tile, orderFlags)
      && AIOrder.GetOrderCount(first) == 2;
  if (!ordersOk) {
    OpexRoadRollback(siteA.tile, siteB.tile, null, built, null, mailSatellites);
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=ORDERS");
    return false;
  }
  if (wantVans == 2 && OpexModeAllowedByGame("road")) {
    local second = AIVehicle.CloneVehicle(parentLine.depot, first, true);
    if (AIVehicle.IsValidVehicle(second)) built.append(second);
  }
  local started = 0;
  foreach (v in built) {
    if (AIVehicle.StartStopVehicle(v)) started++;
  }
  if (started <= 0) {
    OpexRoadRollback(siteA.tile, siteB.tile, null, built, null, mailSatellites);
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=START_VEH");
    return false;
  }
  local idx = ai._nextLineId++;
  local dist = AIMap.DistanceManhattan(siteA.tile, siteB.tile);
  local childLine = {
    mode = "road",
    kind = "mail_pax",
    parentLineId = parentLine.lineId,
    stationA = siteA.tile,
    stationB = siteB.tile,
    originA = ("originA" in parentLine) ? parentLine.originA : siteA.tile,
    originB = ("originB" in parentLine) ? parentLine.originB : siteB.tile,
    depot = parentLine.depot,
    cargo = mailCargo,
    nStopsA = (spreadLine != null) ? spreadLine.nStopsA : 1,
    nStopsB = (spreadLine != null) ? spreadLine.nStopsB : 1,
    trains = built.len(),
    trains0 = built.len(),
    predTrains = built.len(),
    vehCount = built.len(),
    capacity = cap,
    distance = dist,
    srcTown = townA,
    dstTown = townB,
    srcIndustry = -1,
    dstIndustry = -1,
    deadStreak = 0,
    scrapping = false,
    scrapVehicles = [],
    lineId = idx
  };
  if (spreadLine != null) {
    spreadLine.lineId = idx;
    OpexRoadSpreadCopyFields(spreadLine, childLine);
  }
  ai._lines.append(childLine);
  if (ai._saveProjection != null) ai._saveProjection[childLine] <- OpexSaveProjectLine(childLine);
  parentLine.mailChildLineId <- idx;
  if (LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
  ai._bumpLayerRevision("lines", false);
  OpexAirInvalidateSiteValidity();
  OpexDiagLog("ROAD1Y_MAIL action=create line=" + idx
      + " parent=" + parentLine.lineId + " pair=" + townA + ":" + townB
      + " tiles=" + siteA.tile + ":" + siteB.tile
      + " mail_vol=" + mailVol + " vans=" + built.len() + " reason=OK");
  return true;
}

/* Route seule : jusqu'a 4 parents PAX par passe, en sautant un parent sans
 * site postal. Un seul succes. Sinon, OpexBusDistrictStepMail garde le parent unique. */
function OpexBusDistrictMailStepGap(ai, cashReserve, activeParents, activePairs, ym)
{
  local attempts = 0;
  while (attempts < 4) {
    local bestLine = null;
    local bestProfit = 0;
    foreach (line in ai._lines) {
      if (!("mode" in line) || line.mode != "road") continue;
      if (("scrapping" in line) && line.scrapping) continue;
      if (!("kind" in line) || line.kind != "pax") continue;
      if (("deadStreak" in line) && line.deadStreak > 0) continue;
      if (line.lineId in activeParents) continue;
      if (("roadMailAttemptMonth" in line) && line.roadMailAttemptMonth == ym) continue;
      if (("roadMailSiteUnavailable" in line) && line.roadMailSiteUnavailable != 0) continue;
      local ta = ("srcTown" in line) ? line.srcTown : -1;
      local tb = ("dstTown" in line) ? line.dstTown : -1;
      if (ta < 0 || tb < 0 || ta == tb) continue;
      local pairKey = ta < tb ? (ta + ":" + tb) : (tb + ":" + ta);
      if (pairKey in activePairs) continue;
      if (!AIMap.IsValidTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationA)
          || !AICompany.IsMine(AITile.GetOwner(line.stationA))) continue;
      if (!AIMap.IsValidTile(line.stationB) || !AIRoad.IsRoadStationTile(line.stationB)
          || !AICompany.IsMine(AITile.GetOwner(line.stationB))) continue;
      if (!("depot" in line) || !AIMap.IsValidTile(line.depot)
          || !AIRoad.IsRoadDepotTile(line.depot)
          || !AICompany.IsMine(AITile.GetOwner(line.depot))) continue;
      local profit = 0;
      if ("lastProfit" in line) {
        profit = line.lastProfit;
      } else {
        local stA = AIStation.GetStationID(line.stationA);
        if (AIStation.IsValidStation(stA)) {
          local vehs = OpexLineVehicleIds(line, stA);
          foreach (v in vehs) {
            if (AIVehicle.IsValidVehicle(v)) profit += AIVehicle.GetProfitThisYear(v);
          }
          if (profit <= 500) profit = 0;
        }
      }
      if (profit > bestProfit) {
        bestProfit = profit;
        bestLine = line;
      }
    }
    if (bestLine == null) return;
    bestLine.roadMailAttemptMonth <- ym;
    attempts++;
    if (OpexBusDistrictBuildMailChild(ai, bestLine, cashReserve)) return;
  }
}

function OpexBusDistrictStepMail(ai, year)
{
  local catalog = ai._catalog;
  if (catalog == null || !("mailCargo" in catalog) || catalog.mailCargo < 0) return;
  local mailCargo = catalog.mailCargo;
  if (!(mailCargo in catalog.roadEngineByCargo)) return;
  local engine = catalog.roadEngineByCargo[mailCargo];
  if (engine == null || engine.price <= 0) return;
  local cashReserve = 25000;
  if (ROAD_ONLY && AIDate.GetYear(AIDate.GetCurrentDate()) < OPEX_START_YEAR + 3) cashReserve = 5000;
  local needCash = cashReserve + 2 * catalog.costRoadTruckStop + engine.price;
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < needCash) return;
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) return;
  local activeParents = {};
  local activePairs = {};
  foreach (line in ai._lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("kind" in line) || line.kind != "mail_pax") continue;
    if ("parentLineId" in line) activeParents[line.parentLineId] <- true;
    local ta = ("srcTown" in line) ? line.srcTown : -1;
    local tb = ("dstTown" in line) ? line.dstTown : -1;
    if (ta >= 0 && tb >= 0) {
      local key = ta < tb ? (ta + ":" + tb) : (tb + ":" + ta);
      activePairs[key] <- true;
    }
  }
  local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
  if (ROAD_ONLY_STARTED) {
    OpexBusDistrictMailStepGap(ai, cashReserve, activeParents, activePairs, ym);
    return;
  }
  local bestParent = null;
  local bestProfit = 0;
  foreach (line in ai._lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("kind" in line) || line.kind != "pax") continue;
    if (("deadStreak" in line) && line.deadStreak > 0) continue;
    if (line.lineId in activeParents) continue;
    if (("roadMailAttemptMonth" in line) && line.roadMailAttemptMonth == ym) continue;
    local ta = ("srcTown" in line) ? line.srcTown : -1;
    local tb = ("dstTown" in line) ? line.dstTown : -1;
    if (ta < 0 || tb < 0 || ta == tb) continue;
    local pairKey = ta < tb ? (ta + ":" + tb) : (tb + ":" + ta);
    if (pairKey in activePairs) continue;
    if (!AIMap.IsValidTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationA)
        || !AICompany.IsMine(AITile.GetOwner(line.stationA))) continue;
    if (!AIMap.IsValidTile(line.stationB) || !AIRoad.IsRoadStationTile(line.stationB)
        || !AICompany.IsMine(AITile.GetOwner(line.stationB))) continue;
    if (!("depot" in line) || !AIMap.IsValidTile(line.depot)
        || !AIRoad.IsRoadDepotTile(line.depot)
        || !AICompany.IsMine(AITile.GetOwner(line.depot))) continue;
    local profit = 0;
    if ("lastProfit" in line) {
      profit = line.lastProfit;
    } else {
      local stA = AIStation.GetStationID(line.stationA);
      if (AIStation.IsValidStation(stA)) {
        local vehs = OpexLineVehicleIds(line, stA);
        foreach (v in vehs) {
          if (AIVehicle.IsValidVehicle(v)) profit += AIVehicle.GetProfitThisYear(v);
        }
        if (profit <= 500) profit = 0;
      }
    }
    if (profit > bestProfit) {
      bestProfit = profit;
      bestParent = line;
    }
  }
  if (bestParent == null) return;
  bestParent.roadMailAttemptMonth <- ym;
  OpexBusDistrictBuildMailChild(ai, bestParent, cashReserve);
}

/* Reaffecter les bus des lignes voyageurs peu rentables (< 1500 GBP/bus)
 * vers les lignes PAX fortes saturees par les passagers en attente.
 * Une vente et un achat de clone ont des prix distincts. Le clone est achete avant la vente : la caisse doit payer cet achat brut. */
function OpexBusDistrictReleaseStopped(ai, keepLineId = -1)
{
  if (ai == null || ai._lines == null) return;
  foreach (line in ai._lines) {
    if (line == null || typeof line != "table") continue;
    if (!("mode" in line) || line.mode != "road") continue;
    if (!("kind" in line) || line.kind != "pax") continue;
    if (line.lineId == keepLineId) continue;
    if (!("busPendingReassignment" in line) || line.busPendingReassignment < 0) continue;
    local dv = line.busPendingReassignment;
    if (!AIVehicle.IsValidVehicle(dv)) {
      line.busPendingReassignment = -1;
    } else if (AIVehicle.IsStoppedInDepot(dv)) {
      if (AIVehicle.StartStopVehicle(dv)) line.busPendingReassignment = -1;
    }
  }
}

// Seuil historique de reallocation en livres par bus et par an.
const BUS_DISTRICT_WEAK_ANNUAL_PROFIT = 1500;

function OpexBusDistrictReallocWeak(ai, year)
{
  if (!ROAD_ONLY) return;
  local catalog = ai._catalog;
  if (catalog == null) return;

  local dateNow = AIDate.GetCurrentDate();
  local curMonth = AIDate.GetMonth(dateNow);

  // 1. Chercher d'abord la meilleure ligne forte saturee pouvant recevoir un bus
  local bestStrong = null;
  local bestWait = 0;
  local bestTemplate = null;

  foreach (line in ai._lines) {
    if (line == null || typeof line != "table") continue;
    if (!("mode" in line) || line.mode != "road") continue;
    if (!("kind" in line) || line.kind != "pax") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (("deadStreak" in line) && line.deadStreak > 0) continue;
    if (!("depot" in line) || !AIMap.IsValidTile(line.depot) || !AIRoad.IsRoadDepotTile(line.depot)) continue;
    if (!AICompany.IsMine(AITile.GetOwner(line.depot))) continue;
    if (!("stationA" in line) || !AIMap.IsValidTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationA)) continue;
    if (!("stationB" in line) || !AIMap.IsValidTile(line.stationB) || !AIRoad.IsRoadStationTile(line.stationB)) continue;

    local stA = AIStation.GetStationID(line.stationA);
    local stB = AIStation.GetStationID(line.stationB);
    if (!AIStation.IsValidStation(stA) || !AIStation.IsValidStation(stB)) continue;

    local sVehs = OpexLineVehicleIds(line, stA);
    if (sVehs.len() == 0 || sVehs.len() >= 8) continue;

    local sWaitA = AIStation.GetCargoWaiting(stA, line.cargo);
    local sWaitB = AIStation.GetCargoWaiting(stB, line.cargo);
    local sTotalWait = sWaitA + sWaitB;
    local cap = AIVehicle.GetCapacity(sVehs[0], line.cargo);
    if (cap <= 0) continue;

    if (sTotalWait >= cap && sTotalWait > bestWait) {
      bestWait = sTotalWait;
      bestStrong = line;
      bestTemplate = sVehs[0];
    }
  }

  if (bestStrong == null || bestTemplate == null) {
    OpexBusDistrictReleaseStopped(ai);
    return;
  }
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) {
    OpexBusDistrictReleaseStopped(ai);
    return;
  }

  local previous = curMonth < 3;
  local calendarYear = AIDate.GetYear(dateNow);
  local start = AIDate.GetDate(calendarYear, 1, 1);
  local elapsed = dateNow - start;
  local yearDays = previous ? start - AIDate.GetDate(calendarYear - 1, 1, 1)
                            : AIDate.GetDate(calendarYear + 1, 1, 1) - start;
  local periodDays = previous ? yearDays : elapsed;

  // 2. Parcourir les lignes pour trouver une ligne faible eligible
  foreach (line in ai._lines) {
    if (line == null || typeof line != "table") continue;
    if (!("mode" in line) || line.mode != "road") continue;
    if (!("kind" in line) || line.kind != "pax") continue;
    if (line.lineId == bestStrong.lineId) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (("deadStreak" in line) && line.deadStreak > 0) continue;
    if (!("stationA" in line) || !AIMap.IsValidTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationA)) continue;
    if (!("stationB" in line) || !AIMap.IsValidTile(line.stationB) || !AIRoad.IsRoadStationTile(line.stationB)) continue;

    local stA = AIStation.GetStationID(line.stationA);
    local stB = AIStation.GetStationID(line.stationB);
    if (!AIStation.IsValidStation(stA) || !AIStation.IsValidStation(stB)) continue;

    local vehs = OpexLineVehicleIds(line, stA);
    if (vehs.len() <= 2) continue; // Toujours garder au moins 2 bus

    local waitA = AIStation.GetCargoWaiting(stA, line.cargo);
    local waitB = AIStation.GetCargoWaiting(stB, line.cargo);
    if (waitA + waitB > 20) continue; // Ne pas toucher si forte attente

    local lineProfit = 0;
    local eligible = [];
    foreach (v in vehs) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      local age = AIVehicle.GetAge(v);
      if (age < BUS_DISTRICT_DAYS_IN_YEAR) continue;
      local daysOwned = previous ? age - elapsed : age;
      local covered = daysOwned < periodDays ? daysOwned : periodDays;
      if (covered <= 0) continue;
      local profit = previous ? AIVehicle.GetProfitLastYear(v) : AIVehicle.GetProfitThisYear(v);
      lineProfit += profit * yearDays / covered;
      eligible.append(v);
    }
    if (eligible.len() == 0) continue;
    local ppb = lineProfit / eligible.len();
    if (ppb >= BUS_DISTRICT_WEAK_ANNUAL_PROFIT) continue; // Pas faible

    // Verifier si un vehicule de cette ligne est deja au depot
    local inDepot = null;
    local blocked = false;
    foreach (v in vehs) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.IsStoppedInDepot(v)) {
        // Un jeune immobilise ou un second arret interdit tout autre retrait.
        if (inDepot != null || AIVehicle.GetAge(v) < BUS_DISTRICT_DAYS_IN_YEAR) {
          blocked = true;
          break;
        }
        inDepot = v;
      } else if (AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) {
        blocked = true;
        break;
      }
    }
    if (blocked) continue;

    if (inDepot != null) {
      // Un seul marqueur par ligne : terminer une reprise avant un autre achat.
      if (("busPendingReassignment" in bestStrong) && bestStrong.busPendingReassignment >= 0
          && AIVehicle.IsValidVehicle(bestStrong.busPendingReassignment)
          && (AIVehicle.IsStoppedInDepot(bestStrong.busPendingReassignment)
              || AIOrder.IsGotoDepotOrder(bestStrong.busPendingReassignment, AIOrder.ORDER_CURRENT))) {
        OpexBusDistrictReleaseStopped(ai);
        return;
      }
      // Cloner AVANT de vendre pour eviter une perte seche si CloneVehicle echoue.
      if (!MODE_ROAD || !OpexModeAllowedByGame("road")) {
        OpexBusDistrictReleaseStopped(ai);
        return;
      }
      local newVeh = AIVehicle.CloneVehicle(bestStrong.depot, bestTemplate, true);
      if (AIVehicle.IsValidVehicle(newVeh)) {
        if (!AIVehicle.StartStopVehicle(newVeh)) {
          // Un achat immobilise ne remplace pas le bus donneur.
          local kept = AIVehicle.IsStoppedInDepot(newVeh) && !AIVehicle.SellVehicle(newVeh)
              && AIVehicle.IsValidVehicle(newVeh);
          if (kept && ("vehCount" in bestStrong)) bestStrong.vehCount++;
          line.busPendingReassignment <- inDepot;
          OpexBusDistrictReleaseStopped(ai);
          // La vente a echoue : reprendre le demarrage au prochain passage.
          if (kept) bestStrong.busPendingReassignment <- newVeh;
          return;
        }
        if ("vehCount" in bestStrong) bestStrong.vehCount++;
        if (AIVehicle.SellVehicle(inDepot)) {
          if ("vehCount" in line && line.vehCount > 1) line.vehCount--;
        } else {
          AIVehicle.StartStopVehicle(inDepot);
        }
        if ("busPendingReassignment" in line) line.busPendingReassignment = -1;
        if (DECISION_LOG) {
          OpexDecide("ROAD1Y_WEAK", "action=transfer from_line=" + line.lineId
              + " to_line=" + bestStrong.lineId + " old_veh=" + inDepot
              + " new_veh=" + newVeh + " ppb=" + ppb + " wait=" + (waitA + waitB)
              + " strong_wait=" + bestWait);
        }
        OpexBusDistrictReleaseStopped(ai, line.lineId);
        return;
      }
      AIVehicle.StartStopVehicle(inDepot);
      if ("busPendingReassignment" in line) line.busPendingReassignment = -1;
      continue;
    } else {
      // Envoyer le dernier bus mature au depot
      local victim = eligible[eligible.len() - 1];
      if (AIVehicle.IsValidVehicle(victim) && !AIVehicle.IsStoppedInDepot(victim)) {
        AIVehicle.SendVehicleToDepot(victim);
        line.rawset("busPendingReassignment", victim);
        OpexBusDistrictReleaseStopped(ai, line.lineId);
        if (DECISION_LOG) {
          OpexDecide("ROAD1Y_WEAK", "action=send_depot line=" + line.lineId
              + " veh=" + victim + " ppb=" + ppb + " wait=" + (waitA + waitB)
              + " vehs=" + vehs.len());
        }
        return; // Un envoi au plus par appel ; les autres lignes peuvent deja en avoir un.
      }
    }
  }
  OpexBusDistrictReleaseStopped(ai);
}
