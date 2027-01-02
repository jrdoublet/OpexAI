// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Split passenger searches into town tiers to bound each pass on large maps.

function OpexHubScanTier(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
                     band, targetKind, targetId, diagnostics, unit, batch = null)
{
  local cargo = catalog.paxCargo;
  if (cargo < 0 || (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons))) return;
  local cache = null, context = null;
  local sliced = unit != null;
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  local air = OpexHubAirTowns(lines);
  local towns = unit.paxTierTowns, served = [], produced = [], mails = [];
  local tierOld = unit.paxTierOld;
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
    context = ("paxTierContext" in unit) ? unit.paxTierContext : OpexHubContext(diagnostics);
  }
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  foreach (a, town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    foreach (b in grid.GetCandidatesFor(a)) {
      if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      if (tierOld[a] && tierOld[b]) continue;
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

function OpexHubScanBoundedTier(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
                     band, targetKind, targetId, diagnostics, unit, batch = null)
{
  local cargo = catalog.paxCargo;
  if (cargo < 0 || (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons))) return;
  local cache = null, context = null;
  local sliced = unit != null;
  local mark = profile != null ? OpexOpsMeasureBegin() : null;
  local air = OpexHubAirTowns(lines);
  local towns = unit.paxTierTowns, served = [], produced = [], mails = [];
  local tierOld = unit.paxTierOld;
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

  local boundsByDistance = {};
  local prune = sliced && !mail && !RAIL_PAX_ARBITRAGE_MASK
      && !ESTIMATOR_SCORES_PROBE && !EQUIPMENT_ROI_PROBE
      && catalog.locoByCargoWagons != null && (cargo in catalog.wagonByCargo)
      && catalog.wagonByCargo[cargo].price >= 0 && catalog.costTrackPerTile >= 0
      && catalog.costStation >= 0 && INFRA_AMORT_PCT >= 0 && RAIL_TERRAIN_FACTOR >= 0;
  foreach (a, town in towns) {
    if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    foreach (b in grid.GetCandidatesFor(a)) {
      if (sliced && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      if (tierOld[a] && tierOld[b]) continue;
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
      if ((src in air) || (dst in air)) {
        why = "air";
        if (sliced && DECISION_LOG) unit.airRejected++;
      }
      else if (sa != null && sb != null) why = "both";
      else if (hub != null) why = OpexHubCheck(hub, cargo);
      if (why != null) {
        stats.pairsOriginServed++;
        if (hub != null) OpexHubReject(src, dst, why);
        continue;
      }
      if (skip) {
        if (DECISION_LOG) unit.abandonedRejected++;
        continue;
      }
      if (DECISION_LOG && (RAIL_ESTIM_VIVIER & 2)
          && ((src in RAIL_POOL_ESTIMATE_OPEN) || (dst in RAIL_POOL_ESTIMATE_OPEN))) unit.reopened++;
      local monthly = ((produced[a] + produced[b]) * part) / 100;
      if (prune && !RAIL_PAX_ARBITRAGE_MASK && monthly > 0) {
        if (!(distance in boundsByDistance))
          boundsByDistance.rawset(distance, OpexRailRevenueBound(catalog, cargo, distance, cruiseCache));
        local cap = boundsByDistance[distance];
        if (cap != null) {
          local offered = (monthly * cap.rating / 100.0).tointeger();
          local profit = (12 * offered * cap.fare).tointeger() - cap.running;
          if (profit <= 0 || (profit * 1000) / cap.iterations < MIN_RATIO) {
            if (DECISION_LOG) unit.boundRejected++;
            continue;
          }
        }
      }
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
          if (DECISION_LOG) unit.roomRejected++;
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

function OpexRailRevenueBoundMail(cat, cargo, distance, cruise, mail)
{
  local choices = cat.locoByCargoWagons[cargo];
  if ((RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
      && (cargo in cat.locoByCargoWagonsDist))
    choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], distance);
  local wagon = cat.wagonByCargo[cargo];
  local rating = 0.0, fare = 0, running = null;
  local fare2 = 0;
  local trains = OpexEstimRailPhysicalTrainCap();
  foreach (i, loco in choices) {
    if (loco == null) continue;
    if (loco.price < 0 || loco.runningCost < 0) return null;
    local speed = OpexRailEffectiveSpeed(loco, wagon, i + 1, distance, null, cruise);
    if (speed < 1) continue;
    // Tiles per day per speed unit, exactly as in OpexLineEconomics.
    local days = distance.tofloat() / (0.036 * speed);
    if (days < 1) days = 1;
    local pct = OpexStationRatingForHeadway(2 * days / trains);
    local paidDays = OpexCeilDiv(days, 1);
    local price = OpexCargoIncomeUnit(cargo, distance, paidDays);
    if (price > fare) fare = price;
    local price2 = OpexCargoIncomeUnit(mail, distance, paidDays);
    if (price2 > fare2) fare2 = price2;
    if (pct > rating) rating = pct;
    if (running == null || loco.runningCost < running) running = loco.runningCost;
  }
  if (running == null) return null;
  return { rating = rating, fare = fare, fare2 = fare2, running = running, iterations = OpexRailIterations(distance) };
}

function OpexHubScanKept(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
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

  local boundsByDistance = {};
  local prune = sliced && !(RAIL_PAX_ARBITRAGE_MASK & 2)
      && (!mail || catalog.wagonByCargo[catalog.mailCargo].price >= 0)
      && !ESTIMATOR_SCORES_PROBE && !EQUIPMENT_ROI_PROBE
      && catalog.locoByCargoWagons != null && (cargo in catalog.wagonByCargo)
      && catalog.wagonByCargo[cargo].price >= 0 && catalog.costTrackPerTile >= 0
      && catalog.costStation >= 0 && INFRA_AMORT_PCT >= 0 && RAIL_TERRAIN_FACTOR >= 0;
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
      if (prune && monthly > 0) {
        if (!(distance in boundsByDistance))
          boundsByDistance.rawset(distance, mail
              ? OpexRailRevenueBoundMail(catalog, cargo, distance, cruiseCache, catalog.mailCargo)
              : OpexRailRevenueBound(catalog, cargo, distance, cruiseCache));
        local cap = boundsByDistance[distance];
        if (cap != null) {
          local offered = (monthly * cap.rating / 100.0).tointeger();
          local profit = (12 * offered * cap.fare).tointeger() - cap.running;
          if (mail) {
            local offered2 = ((((mails[a] + mails[b]) * part) / 100) * cap.rating / 100.0).tointeger();
            profit += (12 * offered2 * cap.fare2).tointeger();
          }
          if (profit <= 0 || (profit * 1000) / cap.iterations < MIN_RATIO) continue;
        }
      }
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

function OpexHubScanBoundedKept(catalog, lines, out, stats, abandoned, profile, candidateProfile, cruiseCache,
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

  local boundsByDistance = {};
  local prune = sliced && !(RAIL_PAX_ARBITRAGE_MASK & 2)
      && (!mail || catalog.wagonByCargo[catalog.mailCargo].price >= 0)
      && !ESTIMATOR_SCORES_PROBE && !EQUIPMENT_ROI_PROBE
      && catalog.locoByCargoWagons != null && (cargo in catalog.wagonByCargo)
      && catalog.wagonByCargo[cargo].price >= 0 && catalog.costTrackPerTile >= 0
      && catalog.costStation >= 0 && INFRA_AMORT_PCT >= 0 && RAIL_TERRAIN_FACTOR >= 0;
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
      if ((src in air) || (dst in air)) {
        why = "air";
        if (sliced && DECISION_LOG) unit.airRejected++;
      }
      else if (sa != null && sb != null) why = "both";
      else if (hub != null) why = OpexHubCheck(hub, cargo);
      if (why != null) {
        stats.pairsOriginServed++;
        if (hub != null) OpexHubReject(src, dst, why);
        continue;
      }
      if (skip) {
        if (DECISION_LOG) unit.abandonedRejected++;
        continue;
      }
      local monthly = ((produced[a] + produced[b]) * part) / 100;
      if (prune && monthly > 0) {
        if (!(distance in boundsByDistance))
          boundsByDistance.rawset(distance, mail
              ? OpexRailRevenueBoundMail(catalog, cargo, distance, cruiseCache, catalog.mailCargo)
              : OpexRailRevenueBound(catalog, cargo, distance, cruiseCache));
        local cap = boundsByDistance[distance];
        if (cap != null) {
          local offered = (monthly * cap.rating / 100.0).tointeger();
          local profit = (12 * offered * cap.fare).tointeger() - cap.running;
          if (mail) {
            local offered2 = ((((mails[a] + mails[b]) * part) / 100) * cap.rating / 100.0).tointeger();
            profit += (12 * offered2 * cap.fare2).tointeger();
          }
          if (profit <= 0 || (profit * 1000) / cap.iterations < MIN_RATIO) {
            if (DECISION_LOG) unit.boundRejected++;
            continue;
          }
        }
      }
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
          if (DECISION_LOG) unit.roomRejected++;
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
