// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee du catalogue pour limiter les recherches de paires par bande.

// Les fenetres disjointes d'une passe restent privees a son generateur.
// La premiere bande garde le producteur initial, meme si elle est la seule.
function OpexAsyncBuildRailUnitsFreight(catalog)
{
  local units = OpexAsyncBuildRailUnitsBeforeFreight(catalog), plans = {};
  foreach (u in units) {
    if (u.kind != "freight") continue;
    if (!(u.cargo in plans)) {
      plans.rawset(u.cargo, []);
      continue;
    }
    local plan = plans[u.cargo];
    if (!plan.len()) u.leanPlan <- plan;
    u.leanWindow <- { low = u.low, high = u.high, sinks = [], towns = [] };
    plan.append(u.leanWindow);
  }
  return units;
}

function OpexAsyncScanRailBandFreight(s, unit, out, stats)
{
  if (!("leanWindow" in unit)) return OpexAsyncScanRailBandBeforeFreight(s, unit, out, stats);
  return OpexCatalogFreightScan(s, unit, out, stats);
}

function OpexCatalogFreightScan(s, unit, out, stats)
{
  local catalog = s.railScanCatalog, lines = s.lines;
  local batch = OpexRailBatch(s);
  local cruise = OpexRailBatchSpeeds(batch, unit.cargo);
  local cargo = unit.cargo, industries = catalog.industries;
  local sinks = cargo in catalog.acceptors ? catalog.acceptors[cargo] : [];
  local townSinks = cargo in catalog.townAcceptors ? catalog.townAcceptors[cargo] : [];
  local sources = cargo in catalog.producers ? catalog.producers[cargo] : [];
  if (!(cargo in batch.release)) batch.release.rawset(cargo, {});
  local release = batch.release[cargo];
  // A la deuxieme bande seulement. Ne pas filtrer les sources sans production :
  // elles peuvent produire a nouveau quand viendra leur prochaine fenetre.
  local window = unit.leanWindow;
  if ("leanPlan" in unit) {
    local plan = unit.leanPlan, span = 0;
    foreach (item in plan) if (item.high > span) span = item.high;
    local byDistance = array(span + 1);
    foreach (item in plan) {
      for (local d = item.low; d <= item.high; d++) {
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        byDistance[d] = item;
      }
    }
    foreach (i, si in sources) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      foreach (item in plan) {
        item.sinks.append([]);
        item.towns.append([]);
      }
      local src = industries[si].tile;
      foreach (di in sinks) {
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        if (si == di) continue;
        local d = AIMap.DistanceManhattan(src, industries[di].tile);
        if (d >= 0 && d <= span && byDistance[d] != null) byDistance[d].sinks[i].append(di);
      }
      foreach (town in townSinks) {
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        local d = AIMap.DistanceManhattan(src, town.tile);
        if (d >= 0 && d <= span && byDistance[d] != null) byDistance[d].towns[i].append(town);
      }
    }
    delete unit.leanPlan;
  }
  foreach (i, si in sources) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local source = industries[si];
    if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(source.id, source.tile)) continue;
    local monthly = AIIndustry.GetLastMonthProduction(source.id, cargo);
    if (monthly <= 0) continue;
    local originCargoShort = false;
    /* A supplier-backed factory is treated by the historical producer, separately.
     * The row test is identical to OpexLongGoodsEvalSource's first admission guard
     * and avoids replaying its costly source scan on every rail band. */
    if (SAVE_FULL_STATE && LONG_GOODS_STATE != null
        && AICargo.GetCargoLabel(cargo) == "GOOD"
        && (source.id in LONG_GOODS_STATE.rows)) {
      /* Biens courts : seulement les villes plus proches que
       * LONG_GOODS_DISTANCE_MIN, en paires ordinaires, si la source est liberee pour ce cargo. */
      originCargoShort = true;
    }
    local ss = OpexRailBatchServed(batch, lines, source.tile) ? true : null;
    /* Source par cargo : meme regle que OpexFreightCandidates. */
    local originCargoWhy = null;
    if (ss != null) {
      // Conserver chaque trace de liberation sous sonde.
      if (DECISION_LOG || !(source.tile in release))
        release.rawset(source.tile, OpexOriginCargoWhy(
            OpexRailBatchLines(batch, lines, source.tile), source.tile, cargo));
      originCargoWhy = release[source.tile];
      if (originCargoWhy != null) ss = null;
    }
    if (originCargoShort && originCargoWhy == null) continue;
    /* REVUE P0-2 (rival_fix_po01c, defaut 0) : meme correction rivale que OpexFreightCandidates
     * (candidates.nut), sur la source non servie apres liberation pour ce cargo. Une source
     * ramenee a 0 est rejetee par OpexMakeCandidate (noMonthly), comme dans l'original. */
    if (ASYNC_SUBTRACT_RIVAL_CARGO && ss == null)
      monthly = OpexEstimRivalAvailableMonthly(monthly,
          AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
    foreach (di in (originCargoShort ? [] : window.sinks[i])) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      if (di == si) continue;
      unit.examined++;
      local sink = industries[di];
      unit.inBand++;
      local key = "freight|" + cargo + "|" + source.id + "|" + sink.id;
      if (key in s.abandoned) continue;
      stats.pairsTotal++;
      local sd = OpexRailBatchServed(batch, lines, sink.tile);
      local keepServedDestination = ss == null && sd;
      if (!keepServedDestination && (ss != null || sd)) {
        stats.pairsOriginServed++;
        continue;
      }
      local transformer = ("isTransformer" in sink) && sink.isTransformer;
      unit.evaluated++;
      local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
          sink.tile, monthly, false, stats, transformer, null, cruise);
      if (candidate != null) {
        if (keepServedDestination) candidate.alreadyServedDestination <- 1;
        if (originCargoWhy != null) candidate.originCargoKeep <- originCargoWhy;
        out.append(candidate);
        unit.produced++;
      }
    }
    foreach (town in window.towns[i]) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      unit.examined++;
      local distance = originCargoShort ? AIMap.DistanceManhattan(source.tile, town.tile) : null;
      if (originCargoShort && distance >= LONG_GOODS_DISTANCE_MIN) continue;
      unit.inBand++;
      local key = "freight|" + cargo + "|" + source.id + "|t" + town.id;
      if (key in s.abandoned) continue;
      stats.pairsTotal++;
      if (ss != null || OpexRailBatchServed(batch, lines, town.tile)) {
        stats.pairsOriginServed++;
        continue;
      }
      unit.evaluated++;
      local candidate = OpexMakeCandidate(catalog, "freight", cargo, source.tile,
          town.tile, monthly, false, stats, false, null, cruise);
      if (candidate != null) {
        candidate.dstTown <- town.id;
        if (originCargoWhy != null) candidate.originCargoKeep <- originCargoWhy;
        if (originCargoShort) {
          candidate.originCargoShort <- true;
          if (DECISION_LOG) OpexDecide("ORIGIN_CARGO_SHORT_GOOD", "src=" + source.tile + " town=" + town.id
              + " dist=" + distance + " cargo=" + cargo + " profit=" + candidate.profitAnnual + " eb14=1");
        }
        out.append(candidate);
        unit.produced++;
      }
    }
  }
}

::OpexAsyncBuildRailUnitsBeforeFreight <- OpexAsyncBuildRailUnits;
::OpexAsyncBuildRailUnits = OpexAsyncBuildRailUnitsFreight;
if ("OpexAsyncScanRailBandBeforeHub" in this) {
  ::OpexAsyncScanRailBandBeforeFreight <- OpexAsyncScanRailBandBeforeHub;
  ::OpexAsyncScanRailBandBeforeHub = OpexAsyncScanRailBandFreight;
} else if ("OpexAsyncScanRailBandBeforePool" in this) {
  ::OpexAsyncScanRailBandBeforeFreight <- OpexAsyncScanRailBandBeforePool;
  ::OpexAsyncScanRailBandBeforePool = OpexAsyncScanRailBandFreight;
} else {
  ::OpexAsyncScanRailBandBeforeFreight <- OpexAsyncScanRailBand;
  ::OpexAsyncScanRailBand = OpexAsyncScanRailBandFreight;
}
