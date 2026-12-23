// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Drop already publishes a dirty entry for Save. Keep the date of the
// complete snapshot so refresh repairs just that entry until month rollover.
function OpexSaveProjectionInvalidateLean(owner, line = null)
{
  if (owner != null && line != null && owner._saveProjection != null
      && ("list" in owner._saveProjection)) {
    OpexSaveProjectionDrop(owner, line);
    return;
  }
  OpexSaveProjectionInvalidateBeforeLean(owner, line);
}

if (OPS_LEAN & 1) {
  OpexSaveProjectionInvalidateBeforeLean <- OpexSaveProjectionInvalidate;
  OpexSaveProjectionInvalidate = OpexSaveProjectionInvalidateLean;
}
// Same whitelist as OpexSaveProjectLine. One lookup per field instead of
// testing each accepted type in turn. Keep the clone and publication atomic.
function OpexSaveProjectLineLean(line)
{
  local copy = clone line;
  local skip = OPEX_SAVE_LINE_SKIP;
  local accepted = OpexLeanSaveTypes;
  foreach (key, val in line) {
    if (key in skip) {
      delete copy[key];
      continue;
    }
    local kind = typeof val;
    if (kind in accepted) continue;
    if (kind == "float") copy[key] = val.tointeger();
    else delete copy[key];
  }
  return copy;
}

if (OPS_LEAN & 2) {
  OpexLeanSaveTypes <- { integer = true, string = true, bool = true,
      ["null"] = true, array = true, table = true };
  OpexSaveProjectLine = OpexSaveProjectLineLean;
}

OPS_PARENT_INDEX <- null;
/* La revue mensuelle cherche la ligne aerienne de chaque navette dans toutes les lignes. Avec
 * des centaines de navettes, un index le temps de la revue rend les memes lignes. */
function OpexCityFeederMaintainLean(owner, year)
{
  local index = {};
  foreach (line in owner._lines) {
    if (line == null || !("lineId" in line)) continue;
    if (line.lineId in index) index[line.lineId].append(line);
    else index.rawset(line.lineId, [line]);
  }
  OPS_PARENT_INDEX = index;
  local worked = false;
  try { worked = OpexCityFeederMaintainBeforeLean(owner, year); }
  catch (err) {
    OPS_PARENT_INDEX = null;
    throw err;
  }
  OPS_PARENT_INDEX = null;
  return worked;
}

function OpexOpsLines(lines, id)
{
  local index = OPS_PARENT_INDEX;
  if (index == null) return lines;
  return (id in index) ? index[id] : [];
}

function OpexCityFeederParentLean(lines, lineId, hub, cargo)
{
  return OpexCityFeederParentBeforeLean(OpexOpsLines(lines, lineId), lineId, hub, cargo);
}

function OpexCityFeederParentProfitLean(lines, id)
{
  return OpexCityFeederParentProfitBeforeLean(OpexOpsLines(lines, id), id);
}

if (OPS_LEAN & 16) {
  ::OpexCityFeederMaintainBeforeLean <- OpexCityFeederMaintain;
  ::OpexCityFeederMaintain = OpexCityFeederMaintainLean;
  ::OpexCityFeederParentBeforeLean <- OpexCityFeederParent;
  ::OpexCityFeederParent = OpexCityFeederParentLean;
  ::OpexCityFeederParentProfitBeforeLean <- OpexCityFeederParentProfit;
  ::OpexCityFeederParentProfit = OpexCityFeederParentProfitLean;
}

// Only OpexAirMailStationOutflow calls this scan. Its index already
// selected these lines, in order. Never retain a fleet across a purge.
function OpexMailOutflowScanLean(lines, station, mail, cache)
{
  local monthDays = OpexEstimDaysPerMonth();
  local total = 0.0;
  foreach (line in lines) {
    local fleet = line.vehicles;
    local passengers = true;
    while (true) {
      foreach (v in fleet) {
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
        local capacity = AIVehicle.GetCapacity(v, mail);
        if (capacity <= 0) continue;
        local trip = OpexAirMailRoundTrip(line, AIVehicle.GetEngineType(v), cache);
        if (trip > 0.0) total += capacity.tofloat() * monthDays / trip;
      }
      if (!passengers || !("mailPlanes" in line) || line.mailPlanes == null) break;
      passengers = false;
      fleet = line.mailPlanes;
    }
  }
  return total;
}

// OpexAirPhysicalOneWayDaysBySpeed: only flight time depends on distance.
// Keep its exact division (0.036 tiles/day per km/h), then its minimum
// of one day. The cache belongs to one review, as do the hub delays.
const MAIL_FLIGHT_TILES_PER_DAY_PER_KMH = 0.036;
function OpexAirMailRoundTripLean(line, engine, cache)
{
  local key = line.lineId + "|" + engine;
  if (key in cache) return cache[key];
  if (!("distance" in line) || line.distance <= 0 || !AIEngine.IsValidEngine(engine))
    return OpexAirMailRoundTripBeforeLean(line, engine, cache);
  local a = line.stationA, b = line.stationB;
  local typeA = AIAirport.IsAirportTile(a) ? AIAirport.GetAirportType(a) : AIAirport.AT_SMALL;
  local typeB = AIAirport.IsAirportTile(b) ? AIAirport.GetAirportType(b) : AIAirport.AT_SMALL;
  local speed = AIEngine.GetMaxSpeed(engine);
  if (speed <= 0) return OpexAirMailRoundTripBeforeLean(line, engine, cache);
  local pair = "taxi|" + speed + "|" + typeA + "|" + typeB;
  if (!(pair in cache))
    cache.rawset(pair, OpexAirPhysicalOneWayDaysBySpeed(line.distance, speed, typeA, typeB).maneuverDays);
  local oneWay = line.distance.tofloat() / (MAIL_FLIGHT_TILES_PER_DAY_PER_KMH * speed.tofloat()) + cache[pair];
  if (oneWay < 1.0) oneWay = 1.0;
  local trip = 2.0 * oneWay + OpexAirHubDelayDays(AIStation.GetStationID(a))
      + OpexAirHubDelayDays(AIStation.GetStationID(b));
  cache.rawset(key, trip);
  return trip;
}

if (OPS_LEAN & 512) {
  ::OpexAirMailRoundTripBeforeLean <- OpexAirMailRoundTrip;
  ::OpexAirMailRoundTrip = OpexAirMailRoundTripLean;
  ::OpexMailOutflowScan = OpexMailOutflowScanLean;
}

// Generated by sweeps/ops_lean_generate.py
function OpexProjectSelectAffordableLean(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  SELECT_BISECT_STAMP++;
  local spSelect = PROBE_SPAN_TRACE ? OpexSpanBegin("select.full") : null;
  /* R1 : dimensionnement AVANT plancher, sondes et classement commun a tous
   * les modes. Le budget fourni represente la caisse mobilisable. */
  local fittedAlternatives = [];
  foreach (project in alternatives) {
    local fitMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local fitted = OpexProjectFitFleetToBudget(project, capitalBudget);
    if (SELECT_TRACE_TEST_ONLY) fitted = OpexSelectTraceFit(project, fitted, capitalBudget);
    if (fitted != null) fittedAlternatives.append(fitted);
    if (fitMark != null) OpexSpanAgg("pub.select.score.fit", fitMark);
  }
  alternatives = fittedAlternatives;
  local spStates = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.score.states") : null;
  /* Avant plancher et filtre. */
  /* Le plancher relatif historique a ete retire par V93 : floorProfit est fixe a zero.
   * Le repli plus bas exige floorProfit > 0 et ne s'execute donc pas dans ce code.
   * Les gardes de rentabilite et le score financier restent celles de la boucle courante. */
  local floorProfit = 0;

  local affordable = [];
  local earlySlotState = OpexEarlySlotSelectionState();
  local defensiveSlotState = OpexDefensiveSlotSelectionState(earlySlotState);
  local scoreKey = "fundScore";

  local kDec = 0;
  local kDecData = null;
  local c69Affordable = null;
  {
    kDecData = OpexComputeDiscountFactor();
    kDec = kDecData.K_dec;
    /* AIR-FLOTTE-1 : le K_dec exact n'est normalement pas conserve hors
     * sonde C69. En shadow seulement, retenir la derniere vraie selection. */
    if (OPEX_AIR_FLEET_SHADOW_PROBE && realSelection) {
      ::OPEX_AIR_FLEET_SHADOW_KDEC = kDec;
      ::OPEX_AIR_FLEET_SHADOW_TICK = AIController.GetTick();
    }
    if (ESTIMATOR_SCORES_PROBE && realSelection) ESTIM_PROBE_LAST_KDEC = kDec;
    if (PROBE_BOTTLENECK_ENABLED) c69Affordable = [];
  }
  if (spStates != null) OpexSpanEnd(spStates);

  local scored = 0, differences = 0;
  local road1yFreightPool = ROAD_ONLY ? [] : null;
  foreach (project in alternatives) {
    local fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local slotMark = null;
    local insertMark = null;
    local financeCapital = OpexProjectFinanceCapital(project);

    if (fundMark != null) {
      OpexSpanAgg("pub.select.score.fund_score", fundMark);
      fundMark = null;
    }
    if (financeCapital > capitalBudget) {
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "cash", affordable, scoreKey, kDec);
      }
      continue;
    }
    if (project.profitAnnual < floorProfit) {
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "floor", affordable, scoreKey, kDec);
      }
      continue;
    }
    slotMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    OpexProjectRefreshEarlySlot(project, earlySlotState);
    OpexProjectRefreshDefensiveSlot(project, defensiveSlotState);
    if (slotMark != null) {
      OpexSpanAgg("pub.select.score.refresh_slots", slotMark);
      slotMark = null;
    }
    fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local decisionFinanceCapital = financeCapital;
    if (project.mode == "air" && ("decisionFinanceCapital" in project)
        && project.decisionFinanceCapital > 0)
      decisionFinanceCapital = project.decisionFinanceCapital;
    local scoreDecisionFinanceCapital = project.mode == "rail"
        ? OpexEstimRailScoreCapital(project, decisionFinanceCapital) : decisionFinanceCapital;
    /* C121 : un renfort d'avion est un vrai projet economique concurrent d'une
     * nouvelle ligne. L'exemption historique C69 lui donnerait un denominateur
     * ~= prix avion alors que les lignes AIR sont bornees par K_dec, ce qui
     * surclasse artificiellement les +1 avion. Conserver l'exemption pour le
     * chemin legacy, mais pas pour une flotte portant une marge C121. */
    local fleetExemptDecision = project.mode == "fleet"
        && !OpexAirProjectUsesRealization(project)
        && !(("v161NetMarginalModeled" in project) && project.v161NetMarginalModeled);
    local fundProfit = OpexProjectFundProfit(project);
    if (OPEX_PROBE_MASK & 16777216) {
      scored++;
      if (scoreDecisionFinanceCapital != OpexEstimRailScoreCapital(project, decisionFinanceCapital)
          || fundProfit != OpexProjectFundProfit(project)) differences++;
    }
    project.fundScore <- OpexProjectScore(fundProfit,
        (kDec > scoreDecisionFinanceCapital && !fleetExemptDecision)
            ? kDec : scoreDecisionFinanceCapital);
    /* Revue 07/12 P0-1 (ancien profit_floor_fix, bit 1) : un projet que son propre profit
     * calibre donne deficitaire n'entre pas dans le classement (seuil 0 GBP, comme V252/V284 :
     * deltaP <= 0). */
    if (fundProfit <= 0) {
      if (fundMark != null) {
        OpexSpanAgg("pub.select.score.fund_score", fundMark);
        fundMark = null;
      }
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "calib_profit", affordable, scoreKey, kDec);
      }
      continue;
    }
    if (DECISION_LOG && project.mode == "rail"
        && RAIL_SCORE_TRACE_COUNT < 32) {
      RAIL_SCORE_TRACE_COUNT++;
      OpexDecide("ESTIM16_RAIL_SCORE", "dist=" + project.distance
          + " capital=" + project.capital + " finance=" + financeCapital
          + " score_capital=" + scoreDecisionFinanceCapital
          + " actual=" + ((("capitalIsActual" in project) && project.capitalIsActual) ? 1 : 0)
          + " kR=" + OpexEstimRailRevenueFactor(project.distance)
          + " score=" + project.fundScore);
    }
    if (project.mode == "air" && ("payload" in project) && project.payload != null && ("c121CatalogKey" in project.payload) && project.payload.c121CatalogKey in OPEX_AIR_CATALOG_CACHE)
      OPEX_AIR_CATALOG_CACHE[project.payload.c121CatalogKey].lastScore = project.fundScore;
    if (fundMark != null) {
      OpexSpanAgg("pub.select.score.fund_score", fundMark);
      fundMark = null;
    }
    insertMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    if (PROBE_BOTTLENECK_ENABLED) {
      local denom = financeCapital > kDec ? financeCapital : kDec;
      project.c69Score <- OpexProjectScore(OpexCalibratedProfit(project), denom);
      OpexProjectInsertDefensive(c69Affordable, project, "c69Score", limit, true);
    }
    OpexProjectInsertDefensive(affordable, project, scoreKey, limit, true);
    if (road1yFreightPool != null && project.mode == "road"
        && ("kind" in project) && project.kind == "freight")
      OpexProjectInsertDefensive(road1yFreightPool, project, scoreKey, limit / 4, true);
    if (insertMark != null) {
      OpexSpanAgg("pub.select.score.insert", insertMark);
      insertMark = null;
    }
  }
  if (road1yFreightPool != null)
    OpexRoadFreightPoolAdmit(affordable, road1yFreightPool, scoreKey, limit, realSelection);
  local spEpilogue = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.score.epilogue") : null;

  if (PROBE_BOTTLENECK_ENABLED) {
    ::BOTTLENECK_LAST_AFFORDABLE = c69Affordable;
    ::DISCOUNT_LAST_COMPUTED_DATA = kDecData;
    local toSel = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    local aff = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    local sel = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    foreach (p in alternatives) {
      local m = ("mode" in p) ? p.mode : "unknown";
      if (m in toSel) toSel[m]++;
      local fc = OpexProjectFinanceCapital(p);
      if (fc <= capitalBudget && (floorProfit <= 0 || p.profitAnnual >= floorProfit)) {
        if (m in aff) aff[m]++;
      }
    }
    foreach (p in affordable) {
      local m = ("mode" in p) ? p.mode : "unknown";
      if (m in sel) sel[m]++;
    }
    OpexPoolPipelineRecordSelect(toSel, aff, sel);
  }

  OpexAirRecordPressureSnapshot(defensiveSlotState);
  if (SELECT_TRACE_TEST_ONLY) {
    foreach (project in alternatives) {
      if (!("r1r3Id" in project)) continue;
      local rank = -1;
      for (local k = 0; k < affordable.len(); k++) {
        if (affordable[k] == project) { rank = k; break; }
      }
      OpexSelectTraceLog("mechanism=R1 phase=rank id=" + project.r1r3Id
          + " rank=" + rank + " score=" + (("fundScore" in project) ? project.fundScore : "unknown")
          + " finance=" + OpexProjectFinanceCapital(project) + " budget=" + capitalBudget);
    }
  }
  if (DECISION_LOG)
    OpexEstimDTraceTopK(alternatives, affordable, capitalBudget, kDec, realSelection);
  if (spEpilogue != null) OpexSpanEnd(spEpilogue);
  if (spSelect != null) OpexSpanEnd(spSelect);
  if (OPEX_PROBE_MASK & 16777216)
    OpexDiagLog("OPS_LEAN checked=" + alternatives.len() + " scored=" + scored + " differences=" + differences);
  return affordable;
}

function OpexAirStationCompeteBucketsLean(town, cargo, cargoTiles, candidateStationId = -1)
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

function OpexCityFeederObserveServiceLean(line, now, owner)
{
  if (line.scrapping || !AIMap.IsValidTile(line.stationA)
      || !AIMap.IsValidTile(line.stationB)) return;
  local src = AIStation.GetStationID(line.stationA);
  local hub = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(src) || !AIStation.IsValidStation(hub)) return;
  local year = AIDate.GetYear(now);
  if (!("cityStatsYear" in line)) {
    line.cityStatsLegs <- 0;
    line.cityStatsTransfer <- false;
    line.cityStatsYear <- year;
  } else if (line.cityStatsYear != year) {
    line.cityLastStatsLegs <- line.cityStatsLegs;
    line.cityLastStatsTransfer <- line.cityStatsTransfer;
    line.cityLastStatsYear <- line.cityStatsYear;
    line.cityStatsLegs = 0;
    line.cityStatsTransfer = false;
    line.cityStatsYear = year;
    OpexSaveProjectionDrop(owner, line);
  }
  // A loaded departure on Dec 31 can prove next year's first transfer.
  // Stop polling waiting cargo only. Keep the vehicle transitions across years.
  local proven = !DECISION_LOG && line.cityStatsTransfer && line.cityTransferObserved
      && ("cityTransferYear" in line) && line.cityTransferYear == year;
  local waiting = proven ? 0 : AIStation.GetCargoWaitingFrom(hub, src, line.cargo);
  // The same waiting packets can be observed daily. Invalidate once per
  // change, including the first observation after a partial yearly rollover.
  if (waiting > 0 && (!line.cityStatsTransfer || !line.cityTransferObserved
      || !("cityTransferYear" in line) || line.cityTransferYear != year)) {
    line.cityTransferObserved = true;
    line.cityTransferYear <- year;
    line.cityStatsTransfer = true;
    OpexSaveProjectionDrop(owner, line);
  }
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_STOPPED
        || AIOrder.GetOrderCount(v) != 2
        || !AIOrder.IsCurrentOrderPartOfOrderList(v)) {
      if (v in OPEX_CITY_FEEDER_SERVICE) delete OPEX_CITY_FEEDER_SERVICE[v];
      continue;
    }
    local destA = AIOrder.GetOrderDestination(v, 0);
    local destB = AIOrder.GetOrderDestination(v, 1);
    local flagsB = AIOrder.GetOrderFlags(v, 1);
    if (AIStation.GetStationID(destA) != src
        || AIStation.GetStationID(destB) != hub
        || (flagsB & AIOrder.OF_TRANSFER) == 0
        || (flagsB & AIOrder.OF_NO_LOAD) == 0) {
      if (v in OPEX_CITY_FEEDER_SERVICE) delete OPEX_CITY_FEEDER_SERVICE[v];
      continue;
    }
    local order = AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT);
    if (order != 0 && order != 1) {
      if (v in OPEX_CITY_FEEDER_SERVICE) delete OPEX_CITY_FEEDER_SERVICE[v];
      continue;
    }
    local flagsA = AIOrder.GetOrderFlags(v, 0);
    local engine = AIVehicle.GetEngineType(v);
    local moving = AIVehicle.GetState(v) == AIVehicle.VS_RUNNING
        && AIVehicle.GetCurrentSpeed(v) > 0;
    local load = AIVehicle.GetCargoLoad(v, line.cargo);
    local s = v in OPEX_CITY_FEEDER_SERVICE ? OPEX_CITY_FEEDER_SERVICE[v] : null;
    local maxGap = 1;
    // maxGap >= 1. Its value is immaterial on first sight or consecutive days.
    if (s != null && now - s.last > 1) {
      local spd = AIEngine.GetMaxSpeed(engine).tofloat();
      local dist = ("distance" in line) && line.distance > 0
          ? line.distance : AIMap.DistanceManhattan(line.stationA, line.stationB);
      if (dist > 0 && spd > 0) {
        local leg = (dist * OpexDaysPerTile(spd, 0)).tointeger();
        if (leg > maxGap) maxGap = leg;
      }
    }
    if (s == null || s.id != line.lineId || s.engine != engine || now - s.last > maxGap
        || s.flagsA != flagsA || s.flagsB != flagsB || s.destA != destA || s.destB != destB) {
      OPEX_CITY_FEEDER_SERVICE.rawset(v, { id = line.lineId, engine = engine,
          flagsA = flagsA, flagsB = flagsB, destA = destA, destB = destB,
          last = now, order = order, complete = false, peak = moving ? load : 0,
          lastHubDeparture = -1 });
      continue;
    }
    local gap = now - s.last;
    s.last = now;
    if (s.order != order) {
      if (s.order == 1 && order == 0 && s.complete) {
        line.cityObservedLegYear <- year;
        if (s.peak > 0 && load == 0) {
          line.cityTransferObserved = true;
          line.cityTransferYear <- year;
          line.cityStatsTransfer = true;
          if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=unload_witness line="
              + line.lineId + " vehicle=" + v + " load_before=" + s.peak
              + " load_after=" + load + " waiting_from_source=" + waiting);
        }
        if (gap <= 1) {
          if (s.lastHubDeparture >= 0 && now > s.lastHubDeparture) {
            line.cityCycleDays = now - s.lastHubDeparture;
            line.cityStatsLegs++;
          }
          s.lastHubDeparture = now;
        } else {
          /* Transition 1->0 observee apres un trou > 1 j : ne pas enregistrer
           * un cycle allonge ni garder une date tardive qui raccourcirait le
           * cycle suivant. */
          s.lastHubDeparture = -1;
        }
        OpexSaveProjectionDrop(owner, line);
      }
      s.order = order; s.complete = true; s.peak = 0;
    }
    if (moving && load > s.peak) s.peak = load;
  }
}

function OpexAirThroughputStepLean(lines, catalog)
{
  // 43ce48b0 : fenetre fixe = 365 / 12 entier (15.3, timer_game_common.h:149-151).
  const OPEX_AIR_DEMAND_BUCKET_DAYS = 30;
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (OPEX_AIR_THROUGHPUT_LAST_DATE >= 0 && now - OPEX_AIR_THROUGHPUT_LAST_DATE < OPEX_AIR_THROUGHPUT_STEP_DAYS) return;
  OPEX_AIR_THROUGHPUT_LAST_DATE = now;
  local nowYear = AIDate.GetYear(now);

  local vehicle = AIVehicle, orders = AIOrder, invalidOrder = orders.ORDER_INVALID;
  local byLine = OPEX_AIR_THROUGHPUT_LINE_STATE, byVehicle = OPEX_AIR_THROUGHPUT_VEH_STATE;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || !("lineId" in line) || !("buildDate" in line)) continue;
    local ageDays = now - line.buildDate;
    if (ageDays < 0) continue;
    local bucket = ageDays / OPEX_AIR_DEMAND_BUCKET_DAYS;
    local lineKey = line.lineId;
    local state = (lineKey in byLine) ? byLine[lineKey] : null;
    if (state == null) {
      state = OpexAirThroughputInitLine(bucket, now);
      byLine.rawset(lineKey, state);
    } else if (state.bucket != bucket) {
      local bridgeStart = state.lastDate;
      OpexAirThroughputFlushLine(line, state);
      state = OpexAirThroughputInitLine(bucket, bridgeStart);
      byLine.rawset(lineKey, state);
    }

    // FirstLive is the only reader of load, profit and waiting. Its two
    // irreversible gates apply to the NEW sample, after flushing the old one.
    const OPEX_AIR_DEMAND_DAYS = 365;
    local demand = ageDays <= OPEX_AIR_DEMAND_DAYS && !("lastAirFleetYear" in line);
    local live = 0;
    local totalCap = 0;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (v in line.vehicles) {
        if (!vehicle.IsValidVehicle(v) || vehicle.GetVehicleType(v) != vehicle.VT_AIR) continue;
        live++;
        local engine = vehicle.GetEngineType(v);
        local cap = demand ? vehicle.GetCapacity(v, line.cargo) : 0;
        if (cap < 0) cap = 0;
        totalCap += cap;
        local load = cap > 0 ? vehicle.GetCargoLoad(v, line.cargo) : 0;
        local inOrderList = orders.IsCurrentOrderPartOfOrderList(v);
        local curOrder = inOrderList
            ? orders.ResolveOrderPosition(v, orders.ORDER_CURRENT) : invalidOrder;
        // Un hangar appartient au trajet vers son aeroport, des le premier releve.
        if (curOrder > 1 && AIR_HANGAR_ORDERS) curOrder = OpexAhoLeg(v, curOrder);
        local vehicleRunning = vehicle.GetState(v) == vehicle.VS_RUNNING;
        local thisProfit = demand ? vehicle.GetProfitThisYear(v) : 0;
        local vehicleState = (v in byVehicle) ? byVehicle[v] : null;
        if (vehicleState == null || vehicleState.lineId != lineKey
            || vehicleState.engine != engine) {
          local c121PhysicalOneWay = OpexAirProbePhysicalOneWay(line, engine);
          byVehicle.rawset(v, {
            lineId = lineKey, engine = engine, order = curOrder,
            legPaxMax = vehicleRunning ? load : 0, legCap = vehicleRunning ? cap : 0,
            legMoving = vehicleRunning, legStartDate = now, seenTransition = false,
            c121PhysicalOneWay = c121PhysicalOneWay,
            profitYear = nowYear, profitThisYear = thisProfit, lastDate = now
          });
          continue;
        }

        local deltaDays = now - vehicleState.lastDate;
        if (demand && deltaDays > 0) {
          local profitDelta = 0;
          if (vehicleState.profitYear == nowYear) {
            profitDelta = thisProfit - vehicleState.profitThisYear;
          } else if (vehicleState.profitYear + 1 == nowYear) {
            profitDelta = (vehicle.GetProfitLastYear(v) - vehicleState.profitThisYear) + thisProfit;
          }
          state.profit += profitDelta;

        }
        vehicleState.profitYear = nowYear;
        vehicleState.profitThisYear = thisProfit;
        vehicleState.lastDate = now;

        // Seules les positions 0 et 1 sont des etapes, ORDER_INVALID est hors de cette paire.
        if (curOrder & ~1) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }
        if (vehicleState.order == invalidOrder || vehicleState.order < 0
            || vehicleState.order > 1) {
          vehicleState.order = curOrder;
          vehicleState.legPaxMax = vehicleRunning ? load : 0;
          vehicleState.legCap = vehicleRunning ? cap : 0;
          vehicleState.legMoving = vehicleRunning;
          vehicleState.legStartDate = now;
          vehicleState.seenTransition = false;
          continue;
        }
        if (curOrder == vehicleState.order) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }

        if (vehicleState.legMoving) {
          state.pax += vehicleState.legPaxMax;
          state.seatLegs += vehicleState.legCap;
          state.trips++;
          if (vehicleState.order == 0) {
            state.tripsA++;
          } else if (vehicleState.order == 1) {
            state.tripsB++;
          }

          if (vehicleState.seenTransition) {
            local legDays = now - vehicleState.legStartDate;
            if (legDays > 0) {
              local physical = ("c121PhysicalOneWay" in vehicleState)
                  ? vehicleState.c121PhysicalOneWay : -1.0;
              if (physical > 0.0) {
                local residual = legDays.tofloat() - physical;
                if (vehicleState.order == 0) {
                  state.hubResidualASum += residual;
                  state.hubResidualASq += residual * residual;
                  state.hubResidualAN++;

                } else if (vehicleState.order == 1) {
                  state.hubResidualBSum += residual;
                  state.hubResidualBSq += residual * residual;
                  state.hubResidualBN++;

                }
              }
            }
          }
        }
        vehicleState.order = curOrder;
        vehicleState.legPaxMax = vehicleRunning ? load : 0;
        vehicleState.legCap = vehicleRunning ? cap : 0;
        vehicleState.legMoving = vehicleRunning;
        vehicleState.legStartDate = now;
        vehicleState.seenTransition = true;
      }
    }

    state.samples++;
    state.lastLive = live;
    state.lastCap = totalCap;
    state.lastDate = now;

    if (!demand) continue;
    local stationA = OpexAirLineStationId(line, 0);
    local stationB = OpexAirLineStationId(line, 1);
    if (AIStation.IsValidStation(stationA)) {
      local waitA = AIStation.GetCargoWaiting(stationA, line.cargo);
      if (waitA >= 0) {
        state.waitASum += waitA;
        state.waitAN++;

      }
    }
    if (AIStation.IsValidStation(stationB)) {
      local waitB = AIStation.GetCargoWaiting(stationB, line.cargo);
      if (waitB >= 0) {
        state.waitBSum += waitB;
        state.waitBN++;

      }
    }
  }
  if (AIR_PICKUP_ARMED.len() > 0) OpexAirPickupStep(now);
}

function OpexSteadyThroughput(lines, catalog)
{
  // 43ce48b0 : fenetre fixe = 365 / 12 entier (15.3, timer_game_common.h:149-151).
  const OPEX_AIR_DEMAND_BUCKET_DAYS = 30;
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (OPEX_AIR_THROUGHPUT_LAST_DATE >= 0 && now - OPEX_AIR_THROUGHPUT_LAST_DATE < OPEX_AIR_THROUGHPUT_STEP_DAYS) return;
  OPEX_AIR_THROUGHPUT_LAST_DATE = now;
  local nowYear = AIDate.GetYear(now);

  local vehicle = AIVehicle, orders = AIOrder, invalidOrder = orders.ORDER_INVALID;
  local byLine = OPEX_AIR_THROUGHPUT_LINE_STATE, byVehicle = OPEX_AIR_THROUGHPUT_VEH_STATE;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || !("lineId" in line) || !("buildDate" in line)) continue;
    local ageDays = now - line.buildDate;
    if (ageDays < 0) continue;
    local bucket = ageDays / OPEX_AIR_DEMAND_BUCKET_DAYS;
    local lineKey = line.lineId;
    local state = (lineKey in byLine) ? byLine[lineKey] : null;
    if (state == null) {
      state = OpexAirThroughputInitLine(bucket, now);
      byLine.rawset(lineKey, state);
    } else if (state.bucket != bucket) {
      local bridgeStart = state.lastDate;
      OpexAirThroughputFlushLine(line, state);
      state = OpexAirThroughputInitLine(bucket, bridgeStart);
      byLine.rawset(lineKey, state);
    }

    // FirstLive is the only reader of load, profit and waiting. Its two
    // irreversible gates apply to the NEW sample, after flushing the old one.
    const OPEX_AIR_DEMAND_DAYS = 365;
    local demand = ageDays <= OPEX_AIR_DEMAND_DAYS && !("lastAirFleetYear" in line);
    local live = 0;
    local totalCap = 0;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (v in line.vehicles) {
        if (!vehicle.IsValidVehicle(v) || vehicle.GetVehicleType(v) != vehicle.VT_AIR) continue;
        live++;
        local engine = vehicle.GetEngineType(v);
        local cap = 0, load = 0;
        if (demand) {
          cap = vehicle.GetCapacity(v, line.cargo);
          if (cap < 0) cap = 0;
          totalCap += cap;
          if (cap > 0) load = vehicle.GetCargoLoad(v, line.cargo);
        }
        local inOrderList = orders.IsCurrentOrderPartOfOrderList(v);
        local curOrder = inOrderList
            ? orders.ResolveOrderPosition(v, orders.ORDER_CURRENT) : invalidOrder;
        // Un hangar appartient au trajet vers son aeroport, des le premier releve.
        if (curOrder > 1 && AIR_HANGAR_ORDERS) curOrder = OpexAhoLeg(v, curOrder);
        local vehicleRunning = vehicle.GetState(v) == vehicle.VS_RUNNING;
        local thisProfit = demand ? vehicle.GetProfitThisYear(v) : 0;
        local vehicleState = (v in byVehicle) ? byVehicle[v] : null;
        if (vehicleState == null || vehicleState.lineId != lineKey
            || vehicleState.engine != engine) {
          local c121PhysicalOneWay = OpexAirProbePhysicalOneWay(line, engine);
          byVehicle.rawset(v, {
            lineId = lineKey, engine = engine, order = curOrder,
            legPaxMax = vehicleRunning ? load : 0, legCap = vehicleRunning ? cap : 0,
            legMoving = vehicleRunning, legStartDate = now, seenTransition = false,
            c121PhysicalOneWay = c121PhysicalOneWay,
            profitYear = nowYear, profitThisYear = thisProfit, lastDate = now
          });
          continue;
        }

        if (demand && now > vehicleState.lastDate) {
          local profitDelta = 0;
          if (vehicleState.profitYear == nowYear) {
            profitDelta = thisProfit - vehicleState.profitThisYear;
          } else if (vehicleState.profitYear + 1 == nowYear) {
            profitDelta = (vehicle.GetProfitLastYear(v) - vehicleState.profitThisYear) + thisProfit;
          }
          state.profit += profitDelta;

        }
        vehicleState.profitYear = nowYear;
        vehicleState.profitThisYear = thisProfit;
        vehicleState.lastDate = now;

        // No demand: both observations are zero. On the same valid leg
        // only the moving flag can change. Keep the transition path intact.
        if (!demand && curOrder == vehicleState.order && !(curOrder & ~1)) {
          if (vehicleRunning) vehicleState.legMoving = true;
          continue;
        }
        // Seules les positions 0 et 1 sont des etapes, ORDER_INVALID est hors de cette paire.
        if (curOrder & ~1) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }
        if (vehicleState.order == invalidOrder || vehicleState.order < 0
            || vehicleState.order > 1) {
          vehicleState.order = curOrder;
          vehicleState.legPaxMax = vehicleRunning ? load : 0;
          vehicleState.legCap = vehicleRunning ? cap : 0;
          vehicleState.legMoving = vehicleRunning;
          vehicleState.legStartDate = now;
          vehicleState.seenTransition = false;
          continue;
        }
        if (curOrder == vehicleState.order) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }

        if (vehicleState.legMoving) {
          state.pax += vehicleState.legPaxMax;
          state.seatLegs += vehicleState.legCap;
          state.trips++;
          if (vehicleState.order == 0) {
            state.tripsA++;
          } else if (vehicleState.order == 1) {
            state.tripsB++;
          }

          if (vehicleState.seenTransition) {
            local legDays = now - vehicleState.legStartDate;
            if (legDays > 0) {
              local physical = ("c121PhysicalOneWay" in vehicleState)
                  ? vehicleState.c121PhysicalOneWay : -1.0;
              if (physical > 0.0) {
                local residual = legDays.tofloat() - physical;
                if (vehicleState.order == 0) {
                  state.hubResidualASum += residual;
                  state.hubResidualASq += residual * residual;
                  state.hubResidualAN++;

                } else if (vehicleState.order == 1) {
                  state.hubResidualBSum += residual;
                  state.hubResidualBSq += residual * residual;
                  state.hubResidualBN++;

                }
              }
            }
          }
        }
        vehicleState.order = curOrder;
        vehicleState.legPaxMax = vehicleRunning ? load : 0;
        vehicleState.legCap = vehicleRunning ? cap : 0;
        vehicleState.legMoving = vehicleRunning;
        vehicleState.legStartDate = now;
        vehicleState.seenTransition = true;
      }
    }

    state.samples++;
    state.lastLive = live;
    state.lastCap = totalCap;
    state.lastDate = now;

    if (!demand) continue;
    local stationA = OpexAirLineStationId(line, 0);
    local stationB = OpexAirLineStationId(line, 1);
    if (AIStation.IsValidStation(stationA)) {
      local waitA = AIStation.GetCargoWaiting(stationA, line.cargo);
      if (waitA >= 0) {
        state.waitASum += waitA;
        state.waitAN++;

      }
    }
    if (AIStation.IsValidStation(stationB)) {
      local waitB = AIStation.GetCargoWaiting(stationB, line.cargo);
      if (waitB >= 0) {
        state.waitBSum += waitB;
        state.waitBN++;

      }
    }
  }
  if (AIR_PICKUP_ARMED.len() > 0) OpexAirPickupStep(now);
}

// The demand sampler is installed later than ops_lean. Keep the original loader at zero.
const OPS_STEADY_SAMPLE = 1024;
if (OPS_LEAN & (256 | OPS_STEADY_SAMPLE)) {
  ::OpexLoadReviewOpcodeBeforeLean <- OpexLoadReviewOpcode;
  function OpexLoadReviewOpcodeLean()
  {
    OpexLoadReviewOpcodeBeforeLean();
    if (OPMAGIC_FIX & 262144) {
      ::OpexAirThroughputStep = (OPS_LEAN & OPS_STEADY_SAMPLE) ? OpexSteadyThroughput : OpexAirThroughputStepLean;
    }
  }
  ::OpexLoadReviewOpcode = OpexLoadReviewOpcodeLean;
}
if (OPS_LEAN & 4) OpexProjectSelectAffordable = OpexProjectSelectAffordableLean;
if (OPS_LEAN & 8) OpexAirStationCompeteBuckets = OpexAirStationCompeteBucketsLean;
if (OPS_LEAN & 32) OpexCityFeederObserveService = OpexCityFeederObserveServiceLean;
