// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Genere par python3 sweeps/bus_district_fix_generate.py depuis bus_districts.nut.
// OpenTTD 15.3 CalendarTime::DAYS_IN_YEAR (src/timer/timer_game_calendar.h).
const BUS_DISTRICT_DAYS_IN_YEAR = 365;
// Plancher de rayon de OpexBusDistrictSites (bus_districts.nut:73).
const BUS_DISTRICT_TOWN_MIN_RADIUS = 4;

function OpexRoad1yMonthlyMail(townId, cargo, siteTile)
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

function OpexRoad1yBuildMailChildFix(ai, parentLine, cashReserve)
{
  local catalog = ai._catalog;
  local mailCargo = catalog.mailCargo;
  local engine = catalog.roadEngineByCargo[mailCargo];
  local townA = parentLine.srcTown;
  local townB = parentLine.dstTown;
  local siteA = OpexRoad1yFindMailSite(ai, catalog, townA, parentLine.stationA, mailCargo);
  local siteB = siteA != null ? OpexRoad1yFindMailSite(ai, catalog, townB, parentLine.stationB, mailCargo) : null;
  if (siteA == null || siteB == null) {
    if (ROAD_ONLY_STARTED) parentLine.road1yMailNoSite <- 1;
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB
        + " tiles=" + (siteA != null ? siteA.tile : -1) + ":" + (siteB != null ? siteB.tile : -1)
        + " mail_vol=0 vans=0 reason=" + (siteA == null ? "NO_SITE_A" : "NO_SITE_B"));
    return false;
  }
  local mailVol = OpexRoad1yMonthlyMail(townA, mailCargo, siteA.tile)
      + OpexRoad1yMonthlyMail(townB, mailCargo, siteB.tile);
  local refitCap = OpexRoadRefitCapacity(parentLine.depot, engine, mailCargo);
  if (refitCap <= 0) {
    OpexDiagLog("ROAD1Y_MAIL action=fail parent=" + parentLine.lineId
        + " pair=" + townA + ":" + townB + " tiles=" + siteA.tile + ":" + siteB.tile
        + " mail_vol=" + mailVol + " vans=0 reason=REFIT_CAP");
    return false;
  }
  AIRoad.SetCurrentRoadType(catalog.roadType);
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
    OpexRoad1ySpreadStops(catalog, spreadLine, "A", AIRoad.ROADVEHTYPE_TRUCK, 2);
    OpexRoad1ySpreadStops(catalog, spreadLine, "B", AIRoad.ROADVEHTYPE_TRUCK, 2);
    OpexRoad1ySpreadMark(spreadLine, AIDate.GetCurrentDate());
    mailSatellites = [];
    if ("road1ySpreadA" in spreadLine) {
      foreach (tile in spreadLine.road1ySpreadA)
        mailSatellites.append({ tile = tile, id = stIdA });
    }
    if ("road1ySpreadB" in spreadLine) {
      foreach (tile in spreadLine.road1ySpreadB)
        mailSatellites.append({ tile = tile, id = stIdB });
    }
  }
  local wantVans = (mailVol >= 2 * refitCap
      && AICompany.GetBankBalance(AICompany.COMPANY_SELF) >= cashReserve + 2 * engine.price
      && OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 2)) ? 2 : 1;
  local built = [];
  local first = AIVehicle.BuildVehicleWithRefit(parentLine.depot, engine.id, mailCargo);
  if (!AIVehicle.IsValidVehicle(first)) {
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
  if (wantVans == 2) {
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
    OpexRoad1ySpreadCopy(spreadLine, childLine);
  }
  ai._lines.append(childLine);
  if (ai._saveProjection != null) ai._saveProjection[childLine] <- OpexSaveProjectLine(childLine);
  parentLine.mailChildLineId <- idx;
  if (V279_LARGE_MAP) OPEX_LINES_REVISION++;
  ai._c76BumpLayer("lines", false);
  OpexAir0310InvalidateSiteValidity();
  OpexDiagLog("ROAD1Y_MAIL action=create line=" + idx
      + " parent=" + parentLine.lineId + " pair=" + townA + ":" + townB
      + " tiles=" + siteA.tile + ":" + siteB.tile
      + " mail_vol=" + mailVol + " vans=" + built.len() + " reason=OK");
  return true;
}

function OpexRoad1yWeakStepFix(ai, year)
{
  if (!ROAD_ONLY) return;
  local catalog = ai._catalog;
  if (catalog == null) return;
  local weakLimit = 1500;
  if (weakLimit <= 0) weakLimit = 1500;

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
    OpexRoad1yWeakReleaseStopped(ai);
    return;
  }
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) {
    OpexRoad1yWeakReleaseStopped(ai);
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
    if (ppb >= weakLimit) continue; // Pas faible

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
      // Cloner AVANT de vendre pour eviter une perte seche si CloneVehicle echoue.
      local newVeh = AIVehicle.CloneVehicle(bestStrong.depot, bestTemplate, true);
      if (AIVehicle.IsValidVehicle(newVeh)) {
        AIVehicle.StartStopVehicle(newVeh);
        if ("vehCount" in bestStrong) bestStrong.vehCount++;
        if (AIVehicle.SellVehicle(inDepot)) {
          if ("vehCount" in line && line.vehCount > 1) line.vehCount--;
        } else {
          AIVehicle.StartStopVehicle(inDepot);
        }
        if ("road1yWeakDepotVeh" in line) line.road1yWeakDepotVeh = -1;
        if (DECISION_LOG) {
          OpexDecide("ROAD1Y_WEAK", "action=transfer from_line=" + line.lineId
              + " to_line=" + bestStrong.lineId + " old_veh=" + inDepot
              + " new_veh=" + newVeh + " ppb=" + ppb + " wait=" + (waitA + waitB)
              + " strong_wait=" + bestWait);
        }
        OpexRoad1yWeakReleaseStopped(ai, line.lineId);
        return;
      }
      AIVehicle.StartStopVehicle(inDepot);
      if ("road1yWeakDepotVeh" in line) line.road1yWeakDepotVeh = -1;
      continue;
    } else {
      // Envoyer le dernier bus mature au depot
      local victim = eligible[eligible.len() - 1];
      if (AIVehicle.IsValidVehicle(victim) && !AIVehicle.IsStoppedInDepot(victim)) {
        AIVehicle.SendVehicleToDepot(victim);
        line.rawset("road1yWeakDepotVeh", victim);
        OpexRoad1yWeakReleaseStopped(ai, line.lineId);
        if (DECISION_LOG) {
          OpexDecide("ROAD1Y_WEAK", "action=send_depot line=" + line.lineId
              + " veh=" + victim + " ppb=" + ppb + " wait=" + (waitA + waitB)
              + " vehs=" + vehs.len());
        }
        return; // Un envoi au plus par appel ; les autres lignes peuvent deja en avoir un.
      }
    }
  }
  OpexRoad1yWeakReleaseStopped(ai);
}
