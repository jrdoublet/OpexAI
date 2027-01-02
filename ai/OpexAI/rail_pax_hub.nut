// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Bit 1 only. A hub adds a dedicated parallel platform to the SAME station.
 * The existing track and train keep their own orders. Nothing is reserved
 * across producer passes; all observations and test plans are local. */
function OpexHubAirTowns(lines)
{
  local air = {};
  if (RAIL_PAX_ARBITRAGE_MASK & 1) foreach (line in lines) {
    if (!("mode" in line) || line.mode != "air" || (("scrapping" in line) && line.scrapping)) continue;
    air.rawset(line.originA, true);
    air.rawset(line.originB, true);
  }
  return air;
}

/* A rating alone may come from a bus. Check the actual rail order, including
 * the case where OpexOriginService found a freight line at the same StationID. */
function OpexHubLoads(station, cargo)
{
  local vehicles = AIVehicleList_Station(station, AIVehicle.VT_RAIL);
  for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) {
    if (AIVehicle.GetCapacity(v, cargo) <= 0 || !OpexEndBVehicleInService({}, v)) continue;
    local n = AIOrder.GetOrderCount(v);
    for (local i = 0; i < n; i++) {
      if (!AIOrder.IsValidVehicleOrder(v, i) || !AIOrder.IsGotoStationOrder(v, i)
          || AIStation.GetStationID(AIOrder.GetOrderDestination(v, i)) != station) continue;
      local flags = AIOrder.GetOrderFlags(v, i);
      if (flags != AIOrder.OF_INVALID && !(flags & (AIOrder.OF_NO_LOAD | AIOrder.OF_NON_STOP_DESTINATION))) return true;
    }
  }
  return false;
}

function OpexHubStationIssue(station, p, cargo)
{
  if (station < 0 || !AIStation.IsValidStation(station)
      || !AIStation.HasStationType(station, AIStation.STATION_TRAIN)) return "station";
  if (p == null || !("anchor" in p) || !("direction" in p) || !("step" in p)
      || !("length" in p) || p.length < OpexRailMinimumPlatformLength()) return "platform";
  if (!AIRail.IsRailStationTile(p.anchor) || AIStation.GetStationID(p.anchor) != station
      || AITile.GetOwner(p.anchor) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) return "owner";
  if (!AICargoList_StationAccepting(station).HasItem(cargo)) return "acceptance";
  if (!AIStation.HasCargoRating(station, cargo) || !OpexHubLoads(station, cargo)) return "loading";
  return null;
}

/* AITown counts units supplied to ALL stations last month. Debiting the
 * whole amount is conservative if another company or mode shares the town.
 * Do this before dividing the catchment share and only on the served end. A real zero
 * remainder must never trigger the population fallback. */
function OpexHubProduction(town, cargo, service, correctRival, rate, pax)
{
  local p = AITown.GetLastMonthProduction(town.id, cargo);
  if (service != null) {
    local supplied = AITown.GetLastMonthSupplied(town.id, cargo);
    return supplied >= 0 && p > supplied ? p - supplied : 0;
  }
  if (p <= 0 && pax && town.pop > 0)
    p = rate != null ? (town.pop * rate).tointeger() : (town.pop * 22) / 100;
  if (p < 0) p = 0;
  return correctRival ? OpexEstimRivalAvailableMonthly(p,
      AITown.GetLastMonthTransportedPercentage(town.id, cargo)) : p;
}

/* Memoized on the private OpexOriginService result for this town and scan. */
function OpexHubCheck(service, cargo)
{
  if (service.blocked) return "blocked";
  if (!("issue" in service)) {
    local key = service.lineEnd == "A" ? "platformA" : "platformB";
    service.platform <- key in service.line ? service.line[key] : null;
    service.issue <- OpexHubStationIssue(service.stationId, service.platform, cargo);
  }
  return service.issue;
}

/* One dedicated track per planned train. The two possible exits of one
 * anchor are a single platform. OpexJoinPlatformPlans tests station spread
 * and construction in AITestMode. The builder repeats it after selection. */
function OpexHubRoom(catalog, c, service)
{
  local len = service.platform.length;
  local wagons = c.wagons + OpexRailSecondaryWagons(c);
  if (c.trains < 1 || c.trains > OpexEstimRailPhysicalTrainCap() || c.wagons < 1) return "consist";
  if (len > catalog.platformLength || OpexRailPlatformLengthForWagons(wagons) > len) return "length";
  local need = OpexRailPlatformLengthForWagons(wagons + RAIL_PLATFORM_GROWTH_WAGONS);
  if (need > len || need > catalog.maxTrainLength) return "growth";
  if (!("tracks" in service)) {
    local anchors = {};
    local shield = AIAccounting();
    foreach (p in OpexJoinPlatformPlans(service.platform, service.stationId))
      anchors.rawset(p.anchor, true);
    service.tracks <- anchors.len();
  }
  return c.trains > service.tracks ? "tracks" : null;
}

function OpexHubReject(src, dst, why)
{
  if (DECISION_LOG) OpexDecide("RAIL_PAX_HUB", "phase=reject src=" + src + " dst=" + dst + " reason=" + why);
}

function OpexHubContext(diagnostics)
{
  local cover = CATCHMENT_COVER_STATE;
  return { used = false, now = AIDate.GetCurrentDate(), diagnostics = diagnostics, cover = {
      ownMonth = cover.ownMonth, advQuarter = cover.advQuarter,
      own = cover.own, adv = clone cover.adv, cache = clone cover.cache } };
}

/* A single optional producer for synchronous and progressive rail band
 * scans. Keep the original economics (including the asynchronous child and its
 * private station coverage cache), distance bands, abandoned pairs and target filters.
 * The synchronous caller drains the iterator without asynchronous checkpoints. */
function OpexHubScan(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
                     band, targetKind, targetId, diagnostics, unit, batch = null)
{
  local cargo = catalog.paxCargo;
  if (cargo < 0 || (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons))) return;
  local cache = null, context = null;
  local sliced = unit != null;
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  local air = OpexHubAirTowns(lines);
  local towns = catalog.towns, served = [], produced = [], mails = [];
  local mail = RAIL_PAX_WITH_MAIL && catalog.mailCargo >= 0 && (catalog.mailCargo in catalog.wagonByCargo);
  local rate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
  local rivals = (!sliced || ASYNC_SUBTRACT_RIVAL_CARGO);
  foreach (town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    // Les numeros de gare restent lus dans le jeu, dans le meme ordre.
    local nearby = batch == null ? lines : OpexRailBatchLines(batch, lines, town.tile);
    local service = OpexOriginService(nearby, town.tile);
    served.append(service);
    // Rail batches share their stats across bands and never count towns per band.
    if (unit == null) {
      if (service != null) stats.townsServed++; else stats.townsUnserved++;
    }
    local rival = rivals && service == null && !OpexOriginServed(nearby, town.tile, true);
    produced.append(OpexHubProduction(town, cargo, service, rival, rate, true));
    if (mail) mails.append(OpexHubProduction(town, catalog.mailCargo, service, rival, rate, false));
  }
  if (profile != null) { profile.paxPreparationOps += OpexOpsMeasureEnd(mark); mark = OpexOpsMeasureBegin(); }
  local bounds = OpexCatalogBounds(catalog), grid = OpexSpatialGrid();
  grid.Build(towns, unit != null ? unit.high : bounds.railMax);
  if (unit != null) {
    cache = clone ::OpexSitableCache;
    context = OpexHubContext(diagnostics);
  }
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  foreach (a, town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    foreach (b in grid.GetCandidatesFor(a)) {
      if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local ta = town.id, tb = towns[b].id;
      if (targetKind == "town" && targetId >= 0 && ta != targetId && tb != targetId) continue;
      local src = town.tile, dst = towns[b].tile;
      local distance = AIMap.DistanceManhattan(src, dst);
      if (unit != null) {
        unit.examined++;
        if (distance < unit.low || distance > unit.high) continue;
        unit.inBand++;
      } else {
        if (!OpexRailPaxPairInBand(bounds, distance, band)) continue;
        if (PROBE_TOWN_RATING_EXPOSURE) {
          OpexObserveTownRatingExposure("rail", "candidate_gen", ta);
          OpexObserveTownRatingExposure("rail", "candidate_gen", tb);
        }
      }
      // Rail batches count served pairs before checking the abandonment key.
      local skip = abandoned != null && ("pax|" + cargo + "|" + (ta < tb ? ta : tb)
          + "|" + (ta < tb ? tb : ta)) in abandoned;
      if (unit == null && skip) continue;
      stats.pairsTotal++;
      if (profile != null) profile.paxPairsScanned++;
      local sa = served[a], sb = served[b], hub = sa != null ? sa : sb;
      local why = null;
      if ((src in air) || (dst in air)) why = "air";
      else if (sa != null && sb != null) why = "both";
      else if (hub != null) why = OpexHubCheck(hub, cargo);
      if (why != null) {
        stats.pairsOriginServed++;
        if (hub != null) OpexHubReject(src, dst, why);
        continue;
      }
      if (skip) continue;
      local monthly = ((produced[a] + produced[b]) * part) / 100;
      local secondary = mail ? { cargo = catalog.mailCargo, monthly = ((mails[a] + mails[b]) * part) / 100 } : null;
      local candidateMark = profile != null ? OpexOpsMeasureBegin() : null;
      local c = null;
      if (sliced) {
        unit.evaluated++;
        local box = { value = null };
        local child = OpexAsyncMakeRailPaxCandidate(box, cache, context, catalog, "pax", cargo,
            src, dst, monthly, hub != null, stats, false, candidateProfile, cruiseCache, secondary);
        while (child.getstatus() != "dead") {
          resume child;
          if (child.getstatus() != "dead") yield null;
        }
        c = box.value;
      } else {
        c = OpexMakeCandidate(catalog, "pax", cargo, src, dst, monthly, hub != null, stats,
            false, candidateProfile, cruiseCache, secondary);
      }
      if (profile != null) {
        profile.paxCandidateOps += OpexOpsMeasureEnd(candidateMark);
        profile.paxCandidateCalls++;
      }
      if (c == null) {
        if (hub != null) OpexHubReject(src, dst, "candidate");
        continue;
      }
      if (hub != null) {
        if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        why = OpexHubRoom(catalog, c, hub);
        if (why != null) {
          stats.accepted--;
          stats.pairsOriginServed++;
          OpexHubReject(src, dst, why);
          continue;
        }
        c.joinPlatform <- hub.platform;
        c.joinStationId <- hub.stationId;
        c.joinEnd <- sa != null ? "A" : "B";
        if (DECISION_LOG) OpexDecide("RAIL_PAX_HUB", "phase=emit src=" + src + " dst=" + dst
            + " station=" + hub.stationId + " end=" + c.joinEnd + " monthly=" + monthly
            + " residual=" + produced[sa != null ? a : b] + " tracks=" + hub.tracks);
      }
      c.srcTown <- ta;
      c.dstTown <- tb;
      out.append(c);
      if (unit != null) unit.produced++;
    }
  }
  if (profile != null) profile.paxPairTotalOps += OpexOpsMeasureEnd(mark);
  if (sliced) {
    ::OpexSitableCache = cache;
    if (context.used && ESTIMATOR_SCORES_PROBE) CATCHMENT_COVER_STATE = context.cover;
  }
}

function OpexPaxCandidatesHub(catalog, lines, out, stats, abandoned = null, profile = null, cp = null,
                    cruise = null, band = PAX_BAND_ALL, target = null, id = -1)
{
  local scan = OpexHubScan(catalog, lines, out, stats, abandoned, profile, cp, cruise, band,
      target, id, null, null);
  while (scan.getstatus() != "dead") resume scan;
}

function OpexAsyncScanRailBandHub(s, unit, out, stats)
{
  if (unit.kind != "pax") return OpexAsyncScanRailBandBeforeHub(s, unit, out, stats);
  local batch = OpexRailBatch(s);
  return OpexHubScan(s.railScanCatalog, s.lines, out, stats, s.abandoned, null, null,
      OpexRailBatchSpeeds(batch, s.railScanCatalog.paxCargo),
      PAX_BAND_ALL, null, -1, s.paxDiagnostics, unit, batch);
}

function OpexHubJoined(c)
{
  return ("kind" in c) && c.kind == "pax" && ("joinEnd" in c)
      && ("joinPlatform" in c) && c.joinPlatform != null && ("joinStationId" in c);
}

/* Use the strict sibling planner on a private view. No railOpen, hence no
 * fallback to an unrelated station on either end. No freight economics. */
function OpexRailPlatformPlansHub(catalog, c)
{
  if (!OpexHubJoined(c)) return OpexRailPlatformPlansBeforeHub(catalog, c);
  local view = clone c;
  view.sibling_src <- 1;
  return OpexRailPlatformPlansBeforeHub(catalog, view);
}

/* Only the joined endpoint is exempt. Reuse the station spread test with the free
 * endpoint in A, including against BOTH ends of the original line. Never
 * set joinLineId, which would skip that entire line. */
function OpexTooCloseHub(c)
{
  if (!OpexHubJoined(c)) return this._tooCloseBeforeHub(c);
  local joinB = c.joinEnd == "B";
  local joined = joinB ? c.dst : c.src, free = joinB ? c.src : c.dst;
  local live = OpexOriginService(this._lines, joined);
  local air = OpexHubAirTowns(this._lines);
  if (live == null || live.blocked || live.stationId != c.joinStationId || (joined in air) || (free in air)) {
    OpexHubReject(c.src, c.dst, "stale");
    return { hard = 0, blocking = -1 };
  }
  local close = this._tooCloseBeforeHub({ kind = "pax", cargo = c.cargo, src = free, dst = joined,
      convergent_dest = 1 });
  if (close.blocking >= 0) OpexHubReject(c.src, c.dst, "free_end");
  return close;
}

/* Air stock is keyed by town pair. The old station plan may
 * predate the hub. Check the actual command again after a resumable A*
 * and after any site repair, before the first demolition or payment. */
function OpexExecuteRailPlanHub(catalog, budget, c, plan)
{
  if (c.kind == "pax") {
    local a = ("stationId" in plan.planA) ? plan.planA.stationId : AIStation.STATION_NEW;
    local b = ("stationId" in plan.planB) ? plan.planB.stationId : AIStation.STATION_NEW;
    local hub = OpexHubJoined(c);
    local why = null;
    if (a != (hub && c.joinEnd == "A" ? c.joinStationId : AIStation.STATION_NEW)
        || b != (hub && c.joinEnd == "B" ? c.joinStationId : AIStation.STATION_NEW)) why = "plan";
    else if (hub) {
      why = OpexHubStationIssue(c.joinStationId, c.joinPlatform, c.cargo);
      if (why == null) {
        local close = this._tooClose(c);
        if (close.hard >= 0 || close.blocking >= 0) why = "stale_plan";
      }
    }
    if (why != null) {
      OpexHubReject(c.src, c.dst, why);
      return { ok = false, reason = "STALE", iterations = plan.iterations, opcodes = plan.opcodes,
               actualCost = 0, error = 0 };
    }
  }
  return OpexHubOriginalExecute(catalog, budget, c, plan);
}

function OpexRecordRailAttemptHub(c, result, posPacked, year, railPlan = null)
{
  local id = this._nextLineId;
  local built = this._recordRailAttemptBeforeHub(c, result, posPacked, year, railPlan);
  if (DECISION_LOG && OpexHubJoined(c)) {
    if (!result.ok) OpexHubReject(c.src, c.dst, result.reason);
    else {
      local station = AIStation.GetStationID(c.joinEnd == "A" ? result.stationA : result.stationB);
      if (station != c.joinStationId) OpexHubReject(c.src, c.dst, "wrong_station");
      else OpexDecide("RAIL_PAX_HUB", "phase=join src=" + c.src + " dst=" + c.dst + " line=" + id
          + " station=" + station + " end=" + c.joinEnd + " waiting=" + AIStation.GetCargoWaiting(station, c.cargo)
          + " rating=" + AIStation.GetCargoRating(station, c.cargo));
    }
  }
  return built;
}

/* Bind to the running instance before site repair and air-rail arbitration capture the executor.
 * The line array itself may be replaced during reconciliation. */
function OpexLoadSettingsHub()
{
  ::OpexExecuteRailPlan = OpexExecuteRailPlanHub.bindenv(this);
  OpexLoadSettingsBeforeHub();
}

OpexAsyncScanRailBandBeforeHub <- OpexAsyncScanRailBand;
OpexRailPlatformPlansBeforeHub <- OpexRailPlatformPlans;
OpexHubOriginalExecute <- OpexExecuteRailPlan;
OpexLoadSettingsBeforeHub <- OpexLoadSettings;
OpexPaxCandidates = OpexPaxCandidatesHub;
OpexAsyncScanRailBand = OpexAsyncScanRailBandHub;
OpexRailPlatformPlans = OpexRailPlatformPlansHub;
OpexLoadSettings = OpexLoadSettingsHub;
OpexAI._tooCloseBeforeHub <- OpexAI._tooClose;
OpexAI._tooClose <- OpexTooCloseHub;
OpexAI._recordRailAttemptBeforeHub <- OpexAI._recordRailAttempt;
OpexAI._recordRailAttempt <- OpexRecordRailAttemptHub;
