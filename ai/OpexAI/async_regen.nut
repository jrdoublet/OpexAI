// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* ephemeral reactive batch, private producers, selective publication. */
/* Opcodes per call, across ticks if needed (about 4 ticks, < 1 day). The hook runs once
 * per main-loop pass (~44 ticks measured), so 4000 left a batch at ~26 k ops/day. */
ASYNC_REGEN_SLICE_OPS <- 40000;
/* One resume gets 30k before propagation. Step can start a second unit near
 * 40k: target <70k plus one indivisible operation, not a hard API-call bound.
 * Only Step writes the mark, immediately before resume; never persisted. */
ASYNC_REGEN_WORK_OPS <- 30000;
ASYNC_REGEN_WORK_MARK <- null;
/* Transient diagnostic only, never part of Save/Load. Allocated only on logging. */
ASYNC_REGEN_WHERE_LOG <- null;
function OpexAsyncRegenLogWhere(gen, site, idx)
{
  if (DECISION_LOG) {
    if (ASYNC_REGEN_WHERE_LOG == null) ASYNC_REGEN_WHERE_LOG = { gen = "", site = "", idx = -1 };
    ASYNC_REGEN_WHERE_LOG.gen = gen;
    ASYNC_REGEN_WHERE_LOG.site = site;
    ASYNC_REGEN_WHERE_LOG.idx = idx;
  }
}

function OpexAsyncRegenLogUnitEnd(mark, phase, unit, gen, site)
{
  if (!DECISION_LOG) return;
  local ops = OpexOpsMeasureEnd(mark);
  if (ops > ASYNC_REGEN_SLICE_OPS) OpexDecide("PO01C_UNIT", "phase=" + phase
      + " mode=" + unit + " gen=" + gen + " site=" + site + " idx=-1 ops=" + ops);
}

/* Expressions keep historical evaluation order inside table literals. Only the
 * logged branch calls these wrappers; no extra yield or historical computation. */
function OpexAsyncRegenSliceTopK(all, count, mode)
{
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateMode", mode + ":OpexTopK", -1);
  return OpexTopK(all, count);
}

function OpexAsyncRegenModeEnabled(mode)
{
  if (mode == "air") return MODE_AIR;
  if (mode == "rail") return MODE_RAIL;
  if (mode == "road") return MODE_ROAD && ROAD_BUILD_ENABLED;
  if (mode == "water") return MODE_WATER;
  return true;
}

function OpexAsyncEmptyGeneratedPools(projects)
{
  return { projects = [], rail = null, road = null, airPlan = null, waterPlan = null,
      airPlans = [], waterPlans = [], freightCargo = projects.freightCargo };
}

/* Physically bounded Manhattan bands, independent for each cargo.
 * No edits to the mechanically generated historical asynchronous producers are needed.
 * The maximum is the actual map span, never the old railMax=200. */
function OpexAsyncAddRailBand(units, kind, cargo, low, high, minDistance, span)
{
  if (low < minDistance) low = minDistance;
  if (high > span) high = span;
  if (low <= high) units.append({ kind = kind, cargo = cargo, low = low, high = high,
      examined = 0, inBand = 0, evaluated = 0, produced = 0 });
}

function OpexAsyncBuildRailUnits(catalog)
{
  /* sondes a 80/140/220 cases, +4 jours et rapport 0.70, puis bandes
   * historiques ci-dessous. Le span borne physiquement les distances ; les seuils
   * internes ne sont pas derives des delais du cargo. Aucune calibration
   * disponible ; conserver distincts choix et limites API. */
  local units = [], durable = [], fast = [];
  local span = OpexMapManhattanSpan();
  local minPax = OpexCatalogBounds(catalog).railMin;
  local cargoOrder = OpexFreightCargoOrder(catalog);
  local bounds = OpexCatalogBounds(catalog);
  local railSpeed = bounds.vRail > 0 ? bounds.vRail : 1;
  local ticksPerDay = bounds.ticksPerDay > 0 ? bounds.ticksPerDay : 74;
  local daysPerTile = OpexDaysPerTile(railSpeed, ticksPerDay);
  foreach (cargo in cargoOrder) {
    if (catalog.locoByCargoWagons != null && !(cargo in catalog.locoByCargoWagons)) continue;
    /* Evaluate the income curve at three travel times derived from the CURRENT
     * train speed, once per cargo. Compare tariff per Manhattan tile: OpenTTD
     * multiplies the tariff by distance, and a raw 220-vs-80 fare would
     * otherwise label even a highly perishable cargo as long-distance. */
    local days80 = (80.0 * daysPerTile + 4.0).tointeger();
    local days140 = (140.0 * daysPerTile + 4.0).tointeger();
    local days220 = (220.0 * daysPerTile + 4.0).tointeger();
    local income80 = AICargo.GetCargoIncome(cargo, 80, days80);
    local income140 = AICargo.GetCargoIncome(cargo, 140, days140);
    local income220 = AICargo.GetCargoIncome(cargo, 220, days220);
    local mediumTariff = income80 / 80.0;
    if (income140 / 140.0 > mediumTariff) mediumTariff = income140 / 140.0;
    if (mediumTariff > 0 && income220 / 220.0 < mediumTariff * 0.70)
      fast.append(cargo);
    else durable.append(cargo);
  }
  /* The first work units are valuable long-lived freight, then time-sensitive
   * freight, then independent passenger opportunities. No near-first policy. */
  foreach (cargo in durable) OpexAsyncAddRailBand(units, "freight", cargo, 196, 256, 0, span);
  foreach (cargo in fast) OpexAsyncAddRailBand(units, "freight", cargo, 72, 160, 0, span);
  if (catalog.paxCargo >= 0)
    OpexAsyncAddRailBand(units, "pax", catalog.paxCargo, 140, 256, minPax, span);

  foreach (cargo in durable) {
    OpexAsyncAddRailBand(units, "freight", cargo, 128, 195, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 257, 512, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 64, 127, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 0, 63, 0, span);
  }
  foreach (cargo in fast) {
    OpexAsyncAddRailBand(units, "freight", cargo, 161, 195, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 40, 71, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 196, 256, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 0, 39, 0, span);
    OpexAsyncAddRailBand(units, "freight", cargo, 257, 512, 0, span);
  }
  if (catalog.paxCargo >= 0) {
    OpexAsyncAddRailBand(units, "pax", catalog.paxCargo, 80, 139, minPax, span);
    OpexAsyncAddRailBand(units, "pax", catalog.paxCargo, 257, 512, minPax, span);
    OpexAsyncAddRailBand(units, "pax", catalog.paxCargo, 0, 79, minPax, span);
  }
  local lo = 513, hi = 1024;
  while (lo <= span) {
    foreach (cargo in durable) OpexAsyncAddRailBand(units, "freight", cargo, lo, hi, 0, span);
    foreach (cargo in fast) OpexAsyncAddRailBand(units, "freight", cargo, lo, hi, 0, span);
    if (catalog.paxCargo >= 0)
      OpexAsyncAddRailBand(units, "pax", catalog.paxCargo, lo, hi, minPax, span);
    lo = hi + 1;
    hi = hi * 2;
  }
  /* The long-distance planner remains the authority for fed-factory GOOD exports, with its
   * frozen 150..300 window, site preflight and source cursor. */
  local good = OpexLongGoodsFindCargoId();
  if (good >= 0 && good in catalog.producers)
    units.append({ kind = "long_goods", cargo = good, low = LONG_GOODS_DISTANCE_MIN, high = LONG_GOODS_DISTANCE_MAX,
        examined = -1, inBand = -1, evaluated = -1, produced = 0 });
  return units;
}

function OpexRailBatch(s)
{
  if (!("railBatch" in s))
    s.railBatch <- { index = OpexOriginBuckets(s.lines), served = {}, speeds = {}, release = {} };
  return s.railBatch;
}

/* Un wagon peut transporter plusieurs cargos de poids differents.
 * Garder la cle de croisiere historique dans un seul cargo du catalogue. */
function OpexRailBatchSpeeds(batch, cargo)
{
  if (!(cargo in batch.speeds)) batch.speeds.rawset(cargo, {});
  return batch.speeds[cargo];
}

/* Le lot copie ses lignes. Ici seul compte le fait de trouver une
 * extremite rail. Meme une gare invalide ou deux gares distinctes donnent
 * un service non nul. Aucun StationID vivant ne sort de ce test. */
function OpexRailBatchLines(batch, lines, tile)
{
  local index = batch.index;
  if (index == null || !AIMap.IsValidTile(tile)) return lines;
  local key = index.exact ? tile : AIMap.GetTileX(tile);
  return key in index.buckets ? index.buckets[key] : [];
}

function OpexRailBatchServed(batch, lines, tile)
{
  if (!(tile in batch.served))
    batch.served.rawset(tile, OpexOriginServed(OpexRailBatchLines(batch, lines, tile), tile, false));
  return batch.served[tile];
}

/* A single resumable unit: distance is tested before the expensive economics,
 * station search and pathfinder preparation. Each band has its own spatial
 * search radius; never build a grid whose cell size is the whole map span. */
function OpexAsyncScanRailBand(s, unit, out, stats)
{
  local catalog = s.railScanCatalog, lines = s.lines;
  local batch = OpexRailBatch(s);
  local cruise = OpexRailBatchSpeeds(batch, unit.kind == "pax" ? catalog.paxCargo : unit.cargo);
  if (unit.kind == "pax") {
    local towns = catalog.towns, cargo = catalog.paxCargo, produced = [], served = [];
    local mail = RAIL_PAX_WITH_MAIL && catalog.mailCargo >= 0
        && (catalog.mailCargo in catalog.wagonByCargo);
    local mails = [], airTowns = {};
    if (RAIL_PAX_ARBITRAGE_MASK & 1) foreach (line in lines) {
      if (("mode" in line) && line.mode == "air"
          && (!("scrapping" in line) || !line.scrapping)) {
        airTowns.rawset(line.originA, true);
        airTowns.rawset(line.originB, true);
      }
    }
    local paxRate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
    foreach (i, town in towns) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local monthly = AITown.GetLastMonthProduction(town.id, cargo);
      if (monthly <= 0 && town.pop > 0)
        monthly = paxRate != null ? (town.pop * paxRate).tointeger() : (town.pop * 22) / 100;
      /* Avec la correction de concurrence (0 par defaut), meme test d'origine
       * que OpexPaxCandidates (candidates.nut). A 0, la condition s'arrete au premier terme. */
      if (ASYNC_SUBTRACT_RIVAL_CARGO && !OpexOriginServed(lines, town.tile, true))
        monthly = OpexEstimRivalAvailableMonthly(monthly,
            AITown.GetLastMonthTransportedPercentage(town.id, cargo));
      produced.append(monthly);
      served.append(OpexRailBatchServed(batch, lines, town.tile));
      if (mail) {
        local mp = AITown.GetLastMonthProduction(town.id, catalog.mailCargo);
        /* Une production negative reste negative dans la correction, puis vaut 0 ci-dessous :
         * meme resultat que l'original, qui borne a 0 avant de corriger. */
        if (ASYNC_SUBTRACT_RIVAL_CARGO && !OpexOriginServed(lines, town.tile, true))
          mp = OpexEstimRivalAvailableMonthly(mp,
              AITown.GetLastMonthTransportedPercentage(town.id, catalog.mailCargo));
        mails.append(mp > 0 ? mp : 0);
      }
    }
    local grid = OpexSpatialGrid();
    grid.Build(towns, unit.high);
    local cache = clone ::OpexSitableCache;
    local cover = CATCHMENT_COVER_STATE;
    local context = { used = false, now = AIDate.GetCurrentDate(),
        diagnostics = s.paxDiagnostics, cover = {
        ownMonth = cover.ownMonth, advQuarter = cover.advQuarter,
        own = cover.own, adv = clone cover.adv, cache = clone cover.cache } };
    for (local a = 0; a < towns.len(); a++) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local neighbors = grid.GetCandidatesFor(a);
      foreach (b in neighbors) {
        if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
        unit.examined++;
        local distance = AIMap.DistanceManhattan(towns[a].tile, towns[b].tile);
        if (distance < unit.low || distance > unit.high) continue;
        unit.inBand++;
        stats.pairsTotal++;
        if (served[a] || served[b]
            || (RAIL_PAX_ARBITRAGE_MASK & 1) && ((towns[a].tile in airTowns) || (towns[b].tile in airTowns))) {
          stats.pairsOriginServed++;
          continue;
        }
        local aId = towns[a].id, bId = towns[b].id;
        if (aId > bId) { local swap = aId; aId = bId; bId = swap; }
        if (("pax|" + cargo + "|" + aId + "|" + bId) in s.abandoned) continue;
        local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
        local monthly = ((produced[a] + produced[b]) * part) / 100;
        local secondary = mail ? { cargo = catalog.mailCargo,
            monthly = ((mails[a] + mails[b]) * part) / 100 } : null;
        local box = { value = null };
        unit.evaluated++;
        local child = OpexAsyncMakeRailPaxCandidate(box, cache, context, catalog, "pax", cargo,
            towns[a].tile, towns[b].tile, monthly, false, stats, false, null, cruise, secondary);
        while (child.getstatus() != "dead") {
          resume child;
          if (child.getstatus() != "dead") yield null;
        }
        if (box.value != null) {
          box.value.srcTown <- towns[a].id;
          box.value.dstTown <- towns[b].id;
          out.append(box.value);
          unit.produced++;
        }
      }
    }
    ::OpexSitableCache = cache;
    if (ESTIMATOR_SCORES_PROBE && context.used) CATCHMENT_COVER_STATE = context.cover;
    return;
  }
  local cargo = unit.cargo, industries = catalog.industries;
  local sinks = cargo in catalog.acceptors ? catalog.acceptors[cargo] : [];
  local townSinks = cargo in catalog.townAcceptors ? catalog.townAcceptors[cargo] : [];
  local sources = cargo in catalog.producers ? catalog.producers[cargo] : [];
  if (!(cargo in batch.release)) batch.release.rawset(cargo, {});
  local release = batch.release[cargo];
  foreach (si in sources) {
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
    /* Meme correction de concurrence (0 par defaut) que dans OpexFreightCandidates
     * (candidates.nut), sur la source non servie apres liberation pour ce cargo. Une source
     * ramenee a 0 est rejetee par OpexMakeCandidate (noMonthly), comme dans l'original. */
    if (ASYNC_SUBTRACT_RIVAL_CARGO && ss == null)
      monthly = OpexEstimRivalAvailableMonthly(monthly,
          AIIndustry.GetLastMonthTransportedPercentage(source.id, cargo));
    foreach (di in (originCargoShort ? [] : sinks)) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      if (di == si) continue;
      unit.examined++;
      local sink = industries[di];
      local distance = AIMap.DistanceManhattan(source.tile, sink.tile);
      if (distance < unit.low || distance > unit.high) continue;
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
    foreach (town in townSinks) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      unit.examined++;
      local distance = AIMap.DistanceManhattan(source.tile, town.tile);
      if (distance < unit.low || distance > unit.high) continue;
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
              + " dist=" + distance + " cargo=" + cargo + " profit=" + candidate.profitAnnual + " rail_band=1");
        }
        out.append(candidate);
        unit.produced++;
      }
    }
  }
}

/* Provenance causale de l'offre RAIL. Les champs restent dans le payload
 * transitoire (pas dans Save/Load), pour suivre la MEME proposition depuis
 * sa bande jusqu'a sa tentative et sa construction physique. Aucune influence
 * sur score, top-K ou capital ; les panneaux ne sont emis qu'avec probes=258. */
function OpexAsyncLogBandTraceSign(name)
{
  if (!DECISION_LOG || !DEBUG_SIGNS
      || RAIL_BAND_TRACE_SIGN_COUNT >= 120 || name.len() > 31) return;
  local type = name.slice(0, 2);
  if (!(type in RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE)) return;
  /* Ne jamais laisser les nombreuses selections economiques masquer les
   * publications tardives ni les constructions physiques. */
  local cap = type == "E4" ? 48 : (type == "E5" ? 48 : 24);
  if (RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE[type] >= cap) return;
  RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE[type]++;
  local n = RAIL_BAND_TRACE_SIGN_COUNT;
  RAIL_BAND_TRACE_SIGN_COUNT++;
  OpexSign(AIMap.GetTileIndex(3 + (n % 12), 3 + (n / 12)), name);
}

function OpexAsyncLogBandProject(project, phase, rank, lineId = -1)
{
  if (!DECISION_LOG || project == null
      || !("payload" in project) || project.payload == null) return;
  local p = project.payload;
  if (!("railBandMinTiles" in p) || !("railBandMaxTiles" in p)) return;
  OpexDecide("EB14_PROJECT", "phase=" + phase + " rank=" + rank
      + " line=" + lineId + " kind=" + p.kind + " cargo=" + p.cargo
      + " low=" + p.railBandMinTiles + " high=" + p.railBandMaxTiles
      + " src=" + p.src + " dst=" + p.dst + " dist=" + p.distance
      + " capital=" + p.capital + " profit=" + p.profitAnnual);
  if (!DEBUG_SIGNS) return;
  local key = OpexProjectAttemptKey(project);
  if (phase == "selected") {
    if (key in RAIL_BAND_TRACE_SELECTED) return;
    RAIL_BAND_TRACE_SELECTED.rawset(key, true);
    OpexAsyncLogBandTraceSign("E6|" + p.cargo + "|" + p.railBandMinTiles + "|" + p.railBandMaxTiles
        + "|" + p.src + "|" + p.dst);
  } else if (phase == "built") {
    OpexAsyncLogBandTraceSign("E5|" + lineId + "|" + p.cargo + "|" + p.railBandMinTiles
        + "|" + p.railBandMaxTiles + "|" + p.src + "|" + p.dst);
  }
}

function OpexAsyncLogBandSelection(funded)
{
  if (!DECISION_LOG || funded == null) return;
  foreach (rank, project in funded) {
    if (project != null && project.mode == "rail"
        && ("payload" in project) && project.payload != null
        && ("railBandMinTiles" in project.payload)
        && !(OpexProjectAttemptKey(project) in RAIL_BAND_TRACE_SELECTED))
      OpexAsyncLogBandProject(project, "selected", rank);
  }
}

function OpexProjectsHasMode(projects, mode)
{
  if (projects == null || !("candidateGroups" in projects) || projects.candidateGroups == null)
    return false;
  foreach (group in projects.candidateGroups) {
    if (group == null) continue;
    if (typeof group == "array") {
      foreach (project in group)
        if (project != null && ("mode" in project) && project.mode == mode) return true;
    } else if (("mode" in group) && group.mode == mode) return true;
  }
  return false;
}

/* Bit 8 : le regime vient de la jauge de rythme de la passe en cours
 * (OpexAsyncOpenRailGateBand). Hors passe, aucun retard n'est mesurable. */
function OpexAsyncRepublishActive(owner)
{
  if ((RAIL_BAND_GATE_MASK & 8) == 0) return (RAIL_BAND_GATE_MASK & 4) != 0;
  local job = owner._asyncGenerationJob;
  return job != null && ("throttleRailBands" in job) && job.throttleRailBands;
}

/* Bit 4 : le lot de bandes rail est vivant tant qu'il doit encore produire le
 * mode rail, ou tant que la table des cles republiees est sur le job. */
function OpexAsyncRailJobAlive(owner)
{
  if (owner == null) return false;
  local job = owner._asyncGenerationJob;
  if (job == null) return owner._waitingForRailPublication;
  if (!("modes" in job) || !("modeCursor" in job) || job.modes == null) return false;
  local cursor = job.modeCursor;
  if (cursor < 0) cursor = 0;
  for (local i = cursor; i < job.modes.len(); i++) {
    if (job.modes[i] == "rail") return true;
  }
  return ("publishedRailPairs" in job);
}

/* Vrai si ce demarrage rail doit attendre une republication. Journalise
 * la cle et les jours ecoules depuis le debut de la passe. */
function OpexAsyncDeferUnpublishedRail(owner, project)
{
  if ((RAIL_BAND_GATE_MASK & (4 | 8)) == 0 || owner == null || project == null) return false;
  if (!("mode" in project) || project.mode != "rail") return false;
  local job = owner._asyncGenerationJob;
  if (!OpexAsyncRailJobAlive(owner) || !OpexAsyncRepublishActive(owner)) return false;
  local published = (job != null && ("publishedRailPairs" in job)) ? job.publishedRailPairs : null;
  local key = OpexProjectKeyFor(project);
  if (published != null && (key in published)) return false;
  if (DECISION_LOG) {
    local since = owner._railRepublishStartDate;
    if (job != null && ("startDate" in job)) since = job.startDate;
    OpexDecide("EB14_RAIL", "phase=defer_start key=" + key
        + " days=" + (AIDate.GetCurrentDate() - since));
  }
  return true;
}

/* Tant que rien n'est republie, le constructeur ne recoit pas le tick si la
 * tete financee est rail. Apres une bande, yieldTickToBuild reserve le tick
 * suivant : _lastAsyncGenerationTick empeche un second pas de generateur. */
function OpexAsyncRepublishHoldsBuild(owner)
{
  if ((RAIL_BAND_GATE_MASK & (4 | 8)) == 0 || owner == null || owner._railSearch != null) return false;
  local job = owner._asyncGenerationJob;
  if (!OpexAsyncRailJobAlive(owner) || !OpexAsyncRepublishActive(owner)) return false;
  if (job != null && ("yieldTickToBuild" in job) && job.yieldTickToBuild
      && owner._lastAsyncGenerationTick == AIController.GetTick()) return true;
  if (job != null && ("publishedRailPairs" in job) && job.publishedRailPairs != null
      && job.publishedRailPairs.len() > 0) return false;
  local headRail = true;
  if (owner._projects != null && ("best" in owner._projects) && owner._projects.best != null
      && owner._projects.best.len() > 0) {
    local head = owner._projects.best[0];
    headRail = head != null && ("mode" in head) && head.mode == "rail";
  }
  return headRail;
}

/* La revalidation rail ne lit que les doublons (tous modes, deux sens)
 * et les origines rail. A separation un, le losange est la case elle-meme.
 * Conserver l'initialisation mensuelle commune meme pour une bande vide. */
function OpexRailPublishContext(lines, empty)
{
  if (empty) return OpexIncrRevalidateIndexContext([]);
  if (ORIGIN_SEPARATION != 1) return OpexIncrRevalidateIndexContext(lines);
  local ctx = OpexIncrRevalidateIndexContext([]);
  foreach (line in lines) {
    if (line == null || !("originA" in line) || !("originB" in line)) continue;
    local a = line.originA, b = line.originB;
    if ("cargo" in line) {
      ctx.exactLines.rawset(line.cargo + "|" + a + "|" + b, true);
      ctx.exactLines.rawset(line.cargo + "|" + b + "|" + a, true);
    }
    if (("mode" in line) && line.mode != "rail") continue;
    if (AIMap.IsValidTile(a)) ctx.servedRailOnly.rawset(a, true);
    if (AIMap.IsValidTile(b)) ctx.servedRailOnly.rawset(b, true);
  }
  return ctx;
}

/* Only new, still live RAIL projects are appended to the current portfolio.
 * The later ordinary asynchronous final merge receives the accumulated rail set. */
function OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats)
{
  if (owner._projects == null || !("candidateGroups" in owner._projects)) return;
  local live = owner._lines, abandoned = owner._abandonedPairs;
  local ctx = OpexRailPublishContext(live, candidates.len() == 0);
  local newProjects = [];
  foreach (candidate in OpexTopK(candidates, TOP_K)) {
    local project = OpexProjectFromCandidate(candidate);
    if (project == null || !OpexCandidateStillValidIndexed(project, live, abandoned, ctx)) continue;
    local key = OpexProjectKeyFor(project);
    if (key in s.publishedRailPairs) continue;
    /* Identifier la bande seulement pour le suivi des projets. En mode
     * normal par bandes (probes=2) : pas de deux allocations par candidat. */
    if (unit.kind != "long_goods" && DECISION_LOG && DEBUG_SIGNS) {
      candidate.railBandMinTiles <- unit.low;
      candidate.railBandMaxTiles <- unit.high;
    }
    s.publishedRailPairs.rawset(key, true);
    generated.projects.append(project);
    newProjects.append(project);
    generated.rail.candidates.append(candidate);
  }
  generated.rail.all += candidates.len();
  generated.rail["best"] = OpexTopK(generated.rail.candidates, TOP_K);
  generated.rail.bands = OpexBands(generated.rail.candidates);
  generated.rail.stats = stats;
  if (unit.kind != "pax") generated.freightCargo = unit.cargo;
  local deferEnabled = (RAIL_BAND_GATE_MASK & 2) != 0;
  local eagerPublish = !deferEnabled || (owner._railSearch == null && !OpexProjectsHasMode(owner._projects, "rail"));
  if (DECISION_LOG) OpexDecide("EB14_RAIL", "phase=band_done kind=" + unit.kind
      + " cargo=" + unit.cargo + " low=" + unit.low + " high=" + unit.high
      + " examined=" + unit.examined + " in_band=" + unit.inBand
      + " evaluated=" + unit.evaluated + " produced=" + candidates.len()
      + " admitted=" + newProjects.len() + " total=" + generated.projects.len()
      + (deferEnabled ? " eager=" + (eagerPublish ? 1 : 0) : ""));
  if (DECISION_LOG && DEBUG_SIGNS)
    OpexAsyncLogBandTraceSign("E4|" + unit.cargo + "|" + (unit.kind == "pax" ? "P" : (unit.kind == "long_goods" ? "V" : "F"))
        + "|" + unit.low + "|" + unit.high + "|" + candidates.len()
        + "|" + newProjects.len());
  if (newProjects.len() == 0 || !eagerPublish) {
    OpexRailBandJournalRecord(owner, unit, s.snapshot, candidates.len(), newProjects.len());
    return;
  }
  /* The first RAIL project may be published before the final layer merge.
   * Install only the refreshed RAIL fields, and only if nobody has replaced
   * their source since the snapshot. Engines/site contracts then agree. */
  foreach (layer in s.layers) if (layer == "engines.rail") {
    foreach (field in OpexAsyncLayerCatalogFields(layer)) {
      if (owner._catalog[field] == s.initial[field])
        owner._catalog[field] = s.catalog[field];
    }
  }
  /* Other modes retain their currently published groups, even if they changed
   * while the generator was suspended. Revalidate again at final selection. */
  local projects = clone owner._projects;
  projects.stats = clone owner._projects.stats;
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  foreach (key, group in projects.candidateGroups) {
    local groupProjects = typeof group == "array" ? group : [group];
    foreach (project in groupProjects) {
      if (project != null && (project.mode != "rail"
          || OpexCandidateStillValidIndexed(project, live, abandoned, ctx)))
        OpexProjectRememberAll(winners, project, scratch);
    }
  }
  foreach (project in newProjects) OpexProjectRememberAll(winners, project, scratch);
  projects.candidateGroups = winners;
  projects.rail = generated.rail;
  projects.freightCargo = generated.freightCargo;
  OpexProjectsRecountGroups(projects);
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncPublishRailBand", "reselect", ASYNC_REGEN_WHERE_LOG.idx);
  owner._projects = OpexReselectProjects(projects, OpexAvailableCapital(), abandoned, live);
  owner._ranked = owner._projects.rail;
  /* Bit 4 : la bande a republie. Le yield null qui suit rend la main ;
   * le tick suivant, recherche libre, va au constructeur. */
  if (OpexAsyncRepublishActive(owner)) s.yieldTickToBuild <- true;
  /* Le journal est diagnostique : aucune bande n'est sautee apres Load
   * tant que ses offres n'ont pas ete reconstituees et reestimees. */
  OpexRailBandJournalRecord(owner, unit, s.snapshot,
      candidates.len(), newProjects.len());
}

/* Bit 8 : jauge de rythme, sans calendrier ni seuil regle. Le portefeuille
 * finance W projets rail que la caisse paie deja. Les ecouler avant la fin de
 * la passe demande (O + W) * u / U ouvertures apres u bandes sur U, O etant les
 * lignes ouvertes depuis le debut de la passe. Le regime de republication
 * commence quand le constructeur a une ligne entiere de retard sur ce rythme :
 * (O + W) * u >= (O + 1) * U. Sans projet payable (W = 0), jamais de retard.
 * Evalue une fois par bande, avant sa publication, qui rend la main au
 * constructeur selon ce regime ; la valeur reste sur le job jusqu'a la suivante. */
function OpexAsyncOpenRailGateBand(owner, s)
{
  if ((RAIL_BAND_GATE_MASK & 8) == 0) return;
  s.railBandsCompleted++;
  local opened = 0, waiting = 0;
  foreach (line in owner._lines)
    if (("mode" in line) && line.mode == "rail" && ("buildDate" in line)
        && line.buildDate >= s.startDate) opened++;
  if (owner._projects != null) {
    OpexEnsureSelection(owner);
    /* Caisse engagee dans l'ordre du portefeuille, tous modes confondus. */
    local capital = OpexAvailableCapital(), committed = 0;
    foreach (project in owner._projects.best) {
      committed += OpexProjectFinanceCapital(project);
      if (committed > capital) break;
      if (project.mode == "rail") waiting++;
    }
  }
  s.throttleRailBands = (opened + waiting) * s.railBandsCompleted >= (opened + 1) * s.railBandCount;
  if (DECISION_LOG) OpexDecide("EB14_OPEN_GATE", "opened=" + opened + " waiting=" + waiting
      + " bands_done=" + s.railBandsCompleted + " bands_total=" + s.railBandCount
      + " decision=" + (s.throttleRailBands ? "republish_only" : "normal"));
}

function OpexAsyncGenerateRail(owner, s)
{
  ::OpexSitableCache = {};
  local generated = OpexAsyncEmptyGeneratedPools(s.seed);
  local stats = OpexRailCandidateStats();
  generated.rail = { all = 0, candidates = [], best = [],
      bands = [0, 0, 0, 0], stats = stats, opcodes = 0, profile = null };
  local catalog = clone s.catalog;
  catalog.bounds = clone OpexCatalogBounds(s.catalog);
  catalog.bounds.railMax = OpexMapManhattanSpan();
  s.railScanCatalog <- catalog;
  s.publishedRailPairs <- {};
  local units = OpexAsyncBuildRailUnits(s.catalog);
  s.railBandCount <- units.len();
  s.railBandsCompleted <- 0;
  s.throttleRailBands <- false;
  foreach (index, unit in units) {
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateRail",
        "rail:" + unit.kind + ":" + unit.low + "-" + unit.high, index);
    local candidates = [];
    if (unit.kind == "long_goods") {
      local child = OpexAsyncFreightCandidates(s.catalog, s.lines, candidates, stats,
          s.abandoned, null, null, unit.cargo);
      while (child.getstatus() != "dead") { resume child; yield null; }
    } else {
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
      local child = OpexAsyncScanRailBand(s, unit, candidates, stats);
      while (child.getstatus() != "dead") {
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncScanRailBand", unit.kind, index);
        resume child;
        yield null;
      }
    }
    /* Leave the portfolio writer alone while its other regeneration owns it. */
    while (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates")
      yield null;
    /* rail_search_pool_hold bit 1 : la bande se publie (et se reselectionne)
     * apres l'A* de ligne neuve en cours et sa pose, sans attendre les
     * recherches suivantes. Au defaut, rien n'est evalue ni pose dans s. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0) {
      if (OpexAsyncPoolHoldBegin(owner, s, "band_publish", index))
        while (OpexAsyncPoolHoldWaiting(owner, s)) yield null;
      s.poolHoldSearch <- null;
    }
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncPublishRailBand", unit.kind, index);
    OpexAsyncOpenRailGateBand(owner, s);
    OpexAsyncPublishRailBand(owner, s, generated, unit, candidates, stats);
    yield null;
  }
  s.outputs.rawset("rail", generated);
  s.seed.freightCargo = generated.freightCargo;
}

function OpexAsyncFilterLiveRail(generated, lines, abandoned)
{
  local ctx = OpexIncrRevalidateIndexContext(lines);
  local kept = [], candidates = [];
  foreach (project in generated.projects) {
    if (!OpexCandidateStillValidIndexed(project, lines, abandoned, ctx)) continue;
    kept.append(project);
    candidates.append(project.payload);
  }
  generated.projects = kept;
  generated.rail.candidates = candidates;
  generated.rail["best"] = OpexTopK(candidates, TOP_K);
  generated.rail.bands = OpexBands(candidates);
}

function OpexAsyncGenerateMode(owner, s, mode)
{
  if (mode == "rail") {
    local progressive = OpexAsyncGenerateRail(owner, s);
    while (progressive.getstatus() != "dead") { resume progressive; yield null; }
    return;
  }
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateMode", "before_first_yield", -1);
  local generated = OpexAsyncEmptyGeneratedPools(s.seed);
  local all = [];
  local stats = null;
  local iterator = null;
  if (mode == "road") {
    stats = { pairsInBand = 0, noMonthly = 0, noEngine = 0, townRejected = 0,
        townAcceptancePrefiltered = 0, economicsUnavailable = 0, profitTooLow = 0,
        profitNonPositive = 0, profitBelowFloorKept = 0, accepted = 0,
        roadDistanceShort = 0, roadDistanceLong = 0 };
    if (s.catalog.roadType >= 0) {
      if (ROAD_FREIGHT_DIST_BANDS) {
        /* Meme ordre de bandes que la voie synchrone. La bande est
         * reposee a chaque reprise : un autre generateur peut tourner entre deux. */
        for (local band = 0; band < ROAD_FREIGHT_BAND_LIMITS.len(); band++) {
          local before = all.len();
          ROAD_FREIGHT_ACTIVE_BAND = band;
          iterator = OpexAsyncRoadFreightCandidates(s.catalog, s.lines, all, stats, s.abandoned,
              null, generated.freightCargo);
          while (iterator.getstatus() != "dead") {
            ROAD_FREIGHT_ACTIVE_BAND = band;
            resume iterator;
            ROAD_FREIGHT_ACTIVE_BAND = -1;
            yield null;
          }
          ROAD_FREIGHT_ACTIVE_BAND = -1;
          if (all.len() > before) break;
        }
      } else {
        ROAD_FREIGHT_ACTIVE_BAND = -1;
        iterator = OpexAsyncRoadFreightCandidates(s.catalog, s.lines, all, stats, s.abandoned,
            null, generated.freightCargo);
        while (iterator.getstatus() != "dead") { resume iterator; yield null; }
      }
      /* Le MEME iterateur cote synchrone et asynchrone. Le cout
       * unitaire du preflight reste atomique ; yield entre couples. */
      /* Meme generateur passif que la voie synchrone.
       * Ne publie aucun candidat et rend la main entre paires/sources. */
    }
    generated.road = { all = all.len(), candidates = all,
        best = DECISION_LOG ? OpexAsyncRegenSliceTopK(all, ROAD_TOP_K, mode) : OpexTopK(all, ROAD_TOP_K),
        stats = stats, opcodes = 0, profile = null };
  } else if (mode == "water") {
    iterator = OpexAsyncWaterPlans(s.catalog, s.lines, generated.waterPlans);
    while (iterator.getstatus() != "dead") { resume iterator; yield null; }
    generated.waterPlan = generated.waterPlans.len() > 0 ? generated.waterPlans[0] : null;
    foreach (plan in generated.waterPlans) {
      yield null;
      local project = OpexProjectFromWater(s.catalog, plan, 0);
      if (project != null) generated.projects.append(project);
    }
  }
  foreach (candidateIndex, candidate in all) {
    yield null;
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateMode", mode + ":project_filter", candidateIndex);
    if (OpexAbandonedPairKey(candidate) in s.abandoned) continue;
    if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateMode", mode + ":OpexProjectFromCandidate", candidateIndex);
    local project = OpexProjectFromCandidate(candidate);
    if (project != null) generated.projects.append(project);
  }
  s.outputs.rawset(mode, generated);
  if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncGenerateMode", "after_last_yield", -1);
}

/* AIR keeps its existing cursor protocol; nested generators only split the
 * atomic site/hub scans within each call. Null results use a separate box. */
function OpexAsyncGenerateAir(s)
{
  /* Echeance historique +5 ticks IA, distincte du budget d'opcodes passe au
   * meme appel ; aucune derivation citee. */
  local best = null;
  while (!("done" in s.airCursor) || !s.airCursor.done) {
    local result = { value = null };
    local iterator = OpexAsyncAirPlans(result, s.catalog, s.lines, 0, s.airPlans,
        s.abandoned, PAX_BAND_ALL, -1, s.airCursor, ASYNC_REGEN_SLICE_OPS,
        AIController.GetTick() + 5);
    while (iterator.getstatus() != "dead") {
      /* Other AIR planners can run between checkpoints. Restore the same
       * cursor-owned aircraft state that Prepare binds on synchronous entry. */
      if ("airPlanCounters" in s.airCursor) OPEX_AIR_PLAN_PERF_STATS = s.airCursor.airPlanCounters;
      if ("airEndpointCache" in s.airCursor) OPEX_AIR_ENDPOINT_CACHE = s.airCursor.airEndpointCache;
      resume iterator;
      yield null; // ASYNC_CHECKPOINT
    }
    best = result.value;
  }
  local generated = OpexAsyncEmptyGeneratedPools(s.seed);
  generated.airPlans = s.airPlans;
  generated.airPlan = best;
  foreach (plan in s.airPlans) {
    yield null; // ASYNC_CHECKPOINT
    local project = OpexProjectFromAir(s.catalog, plan, 0);
    if (project != null) generated.projects.append(project);
  }
  s.outputs.rawset("air", generated);
}

function OpexAsyncSnapshotLines(lines)
{
  local copied = [];
  foreach (line in lines) {
    local record = clone line;
    if (("vehicles" in record) && record.vehicles != null) record.vehicles = clone record.vehicles;
    foreach (key in ["platformA", "platformB"])
      if ((key in record) && record[key] != null) record[key] = clone record[key];
    copied.append(record);
  }
  return copied;
}

/* Conservative topology records, not a lossy hash. Unknown baseline rebuilds.
 * AIR vehicle counts are retained for its hub/capacity guards. */
function OpexAsyncCaptureLineState(lines)
{
  local state = { rail = "", road = "", air = "", water = "", airRail = "" };
  foreach (line in lines) {
    local mode = ("mode" in line) ? line.mode : "rail";
    if (!(mode in state)) continue;
    local record = "|";
    foreach (key in ["lineId", "originA", "originB", "stationA", "stationB",
        "cargo", "srcTown", "dstTown", "scrapping", "deadStreak", "platformLength"])
      record += key + "=" + ((key in line) ? line[key].tostring() : "-") + ";";
    if (mode == "air" && ("vehicles" in line) && line.vehicles != null)
      record += "vehicles=" + line.vehicles.len();
    foreach (key in ["platformA", "platformB"]) {
      if (!(key in line) || line[key] == null) continue;
      foreach (field in ["direction", "length", "anchor", "step"])
        if (field in line[key]) record += key + "." + field + "=" + line[key][field] + ";";
    }
    state[mode] += record;
    if (mode == "air") state.airRail += "|" + line.originA + "," + line.originB
        + "," + (("scrapping" in line) && line.scrapping ? 1 : 0);
  }
  return state;
}

function OpexAsyncLinesAffectMode(owner, state, mode)
{
  local old = owner._asyncLineSnapshot;
  if (old == null || mode == "fleet") return true;
  if (mode == "road") return old.rail != state.rail || old.road != state.road;
  if (mode == "rail") return old.rail != state.rail
      || ((RAIL_PAX_ARBITRAGE_MASK & 1) && old.airRail != state.airRail);
  return old[mode] != state[mode];
}

function OpexAsyncAirCatalogPending(owner)
{
  foreach (task in owner._taskQueue)
    if (task.name == "catalog" && ("airRebuildState" in task)
        && task.airRebuildState != null) return true;
  return false;
}

function OpexAsyncLayerCatalogFields(layer)
{
  if (layer == "towns") return ["towns", "townAcceptors"];
  if (layer == "industries") return ["industries", "producers", "acceptors"];
  if (layer == "engines.rail") return ["railType", "loco", "railLocos", "wagonByCargo",
      "locoByCargoWagons", "locoByCargoWagonsDist", "wagonChoicesByCargo", "platformLength", "maxTrainLength",
      "railCoverage", "freightTrainMultiplier", "costTrackPerTile", "costStation",
      "costRailDepot", "costRailSignal"];
  if (layer == "engines.road") return ["roadType", "roadEngineByCargo",
      "roadEngineChoicesByCargo", "maxRoadVehiclePrice", "costRoadPerTile",
      "costRoadBusStop", "costRoadTruckStop", "costRoadDepot"];
  if (layer == "engines.water") return ["ships", "maxShipPrice", "costDock", "costWaterDepot"];
  if (layer == "engines.air") return ["airport", "plane", "airCombos", "airPlaneChoicesByAirport"];
  return [];
}

function OpexAsyncRunLayerCatalog(catalog, layer)
{
  if (layer == "towns") return OpexAsyncRefreshTownCatalog(catalog);
  if (layer == "industries") return OpexAsyncRefreshIndustryCatalog(catalog);
  if (layer == "engines.rail") return OpexAsyncRefreshRailCatalog(catalog);
  if (layer == "engines.road") return OpexAsyncRefreshRoadCatalog(catalog);
  if (layer == "engines.air") return OpexAsyncRefreshAirCatalog(catalog);
  if (layer == "engines.water") return OpexAsyncRefreshWaterCatalog(catalog);
  return null;
}

function OpexAsyncModeLayerConsumed(owner, mode, layer)
{
  if (!(mode in owner._revisionsUsedByMode)) return 0;
  local consumed = owner._revisionsUsedByMode[mode];
  return layer in consumed ? consumed[layer] : 0;
}

function OpexAsyncDeferCause(now, lastPub, since, fresh, onlyLines, count)
{
  if (!onlyLines || count == 0 || lastPub <= 0 || now < lastPub || since > now) return "dirty";
  if (since > 0 && now - since >= ASYNC_MODE_MAX_DEFER_DAYS) return "forced_max";
  if (now - lastPub >= fresh) return "ttl";
  return "deferred";
}

function OpexAsyncModeProjects(projects, mode)
{
  local members = {};
  if (projects == null || !("candidateGroups" in projects) || projects.candidateGroups == null) return members;
  foreach (key, entry in projects.candidateGroups) {
    local list = typeof entry == "array" ? entry : [entry];
    foreach (project in list)
      if (project != null && project.mode == mode) members.rawset(project, true);
  }
  return members;
}

/* Publication clears only reports for modes whose output actually completed. */
function OpexAsyncClearModeDefer(modes)
{
  foreach (mode in modes) {
    if (mode in ASYNC_DEFER_SINCE_DATE) ASYNC_DEFER_SINCE_DATE[mode] = 0;
  }
  ASYNC_DEFER_RETRY_STATE = null;
}

function OpexAsyncModeDeferDueDate(mode, now)
{
  local since = (mode in ASYNC_DEFER_SINCE_DATE) ? ASYNC_DEFER_SINCE_DATE[mode] : 0;
  local lastPub = (mode in ASYNC_LAST_PUBLISH_DATE) ? ASYNC_LAST_PUBLISH_DATE[mode] : 0;
  if (since <= 0 || lastPub <= 0 || now < lastPub || since > now || !(mode in ASYNC_MODE_MIN_FRESH_DAYS)) return 0;
  local due = lastPub + ASYNC_MODE_MIN_FRESH_DAYS[mode];
  if (since + ASYNC_MODE_MAX_DEFER_DAYS < due) due = since + ASYNC_MODE_MAX_DEFER_DAYS;
  return due;
}

function OpexAsyncHasDeferredModeDue()
{
  local now = AIDate.GetCurrentDate();
  foreach (mode in ["road", "water", "fleet"]) {
    if (!OpexAsyncRegenModeEnabled(mode)) continue;
    if (ASYNC_DEFER_SINCE_DATE[mode] <= 0) continue;
    local due = OpexAsyncModeDeferDueDate(mode, now);
    if (due <= 0 || now >= due) return true;
  }
  return false;
}

/* True when the unacknowledged lines revision belongs solely to
 * actively deferred modes (not yet due), preventing spurious _dispatchCatalog
 * air or full rebuilds and _asyncGenerationPending stalls during the deferral window. */
function OpexAsyncOnlyDeferredModesDirty(owner)
{
  local now = AIDate.GetCurrentDate();
  local hasDeferred = false;
  foreach (mode in ["road", "water", "fleet"]) {
    if (!OpexAsyncRegenModeEnabled(mode)) continue;
    if (ASYNC_DEFER_SINCE_DATE[mode] <= 0) continue;
    local due = OpexAsyncModeDeferDueDate(mode, now);
    if (due <= 0 || now >= due) return false;
    hasDeferred = true;
  }
  if (!hasDeferred) return false;
  if (ASYNC_DEFER_RETRY_STATE != null && now < ASYNC_DEFER_RETRY_STATE.until
      && owner._projects != null && ASYNC_DEFER_RETRY_STATE.projects == owner._projects
      && ASYNC_DEFER_RETRY_STATE.groups == owner._projects.candidateGroups
      && ASYNC_DEFER_RETRY_STATE.airPending == OpexAsyncAirCatalogPending(owner)) {
    local snapshot = OpexCaptureLayerRevisions(owner);
    local same = true;
    foreach (key, revision in snapshot)
      if (ASYNC_DEFER_RETRY_STATE.snapshot[key] != revision) same = false;
    if (same) return true;
  }
  local linesRev = owner._layerRevisions.lines;
  foreach (mode in ["air", "rail", "road", "water", "fleet"]) {
    if (!OpexAsyncRegenModeEnabled(mode)) continue;
    if (OpexAsyncModeLayerConsumed(owner, mode, "lines") >= linesRev) continue;
    if (!(mode in ASYNC_DEFER_SINCE_DATE) || ASYNC_DEFER_SINCE_DATE[mode] <= 0) return false;
  }
  return true;
}

function OpexAsyncLogDeferDecisions(owner, s, phase)
{
  if (!DECISION_LOG) return;
  foreach (mode, d in s.modeDeferralDecisions) {
    // The airport scan may have taken AIR ownership after Start; it is not our publication.
    if (mode == "air" && OpexAsyncAirCatalogPending(owner)) continue;
    local after = OpexAsyncModeProjects(owner._projects, mode);
    local retained = 0;
    foreach (project, unused in d.before) if (project in after) retained++;
    // Keep the historical mode number for the decision reader.
    OpexDecide("PO02_DECISION", "setting=3"
        + " batch=" + s.startTick + " phase=" + phase + " mode=" + mode
        + " cause=" + d.cause + " age=" + d.age + " layers=" + d.layers
        + " deferSince=" + d.deferSince
        + " defer_days=" + (d.deferSince > 0 ? AIDate.GetCurrentDate() - d.deferSince : 0)
        + " ops_mode=" + (mode in s.modeOps ? s.modeOps[mode] : 0)
        + " candidats_avant=" + d.before.len() + " publies=" + (after.len() - retained)
        + " evinces=" + (d.before.len() - retained) + " retained=" + retained);
  }
}

/* Capture before any producer. The airport scan owns AIR while in flight. Fresh ROAD,
 * WATER and FLEET pools can wait if only their lines revision changed. */
function OpexAsyncRegenStart(owner, installed = null)
{
  local snapshot = OpexCaptureLayerRevisions(owner);
  local now = AIDate.GetCurrentDate();
  if (ASYNC_DEFER_RETRY_STATE != null && now < ASYNC_DEFER_RETRY_STATE.until && ASYNC_DEFER_RETRY_STATE.projects == owner._projects
      && ASYNC_DEFER_RETRY_STATE.groups == owner._projects.candidateGroups
      && ASYNC_DEFER_RETRY_STATE.airPending == OpexAsyncAirCatalogPending(owner)) {
    local same = true;
    foreach (key, revision in snapshot)
      if (ASYNC_DEFER_RETRY_STATE.snapshot[key] != revision) same = false;
    if (same) return null;
  }
  ASYNC_DEFER_RETRY_STATE = null;
  local decisions = {}, retryDate = now + ASYNC_MODE_MAX_DEFER_DAYS;
  local state = OpexAsyncCaptureLineState(owner._lines);
  local modes = [], coveredModes = [], layers = [], dirty = {};
  local airPending = OpexAsyncAirCatalogPending(owner);
  foreach (mode in ["rail", "road", "water", "fleet", "air"]) {
    local needed = false;
    local onlyLines = true, reasonLayers = "";
    local outstanding = (mode in ASYNC_DEFER_SINCE_DATE) && ASYNC_DEFER_SINCE_DATE[mode] > 0;
    foreach (layer in owner._getModeLayerDeps(mode)) {
      if (OpexGetSnapshotLayerRev(snapshot, layer) <= OpexAsyncModeLayerConsumed(owner, mode, layer)) continue;
      // RAIL can publish its shared signature while ROAD remains deferred.
      // Do not acknowledge that outstanding ROAD revision without producing it.
      if (layer == "lines" && !outstanding && !OpexAsyncLinesAffectMode(owner, state, mode)) continue;
      needed = true;
      if (layer != "lines") onlyLines = false;
      reasonLayers += (reasonLayers == "" ? "" : ",") + layer;
    }
    if (outstanding && !needed) ASYNC_DEFER_SINCE_DATE[mode] = 0;
    if (needed && mode == "air" && airPending) continue;
    // Observe other selected modes without changing their historical cadence.
    if (DECISION_LOG && needed && OpexAsyncRegenModeEnabled(mode) && !(mode in ASYNC_MODE_MIN_FRESH_DAYS)) {
      local lastPub = ASYNC_LAST_PUBLISH_DATE[mode];
      decisions.rawset(mode, { cause = "dirty", age = lastPub > 0 ? now - lastPub : -1,
          layers = reasonLayers, deferSince = 0, before = OpexAsyncModeProjects(owner._projects, mode) });
    }
    if (needed && OpexAsyncRegenModeEnabled(mode) && (mode in ASYNC_MODE_MIN_FRESH_DAYS)) {
      local lastPub = ASYNC_LAST_PUBLISH_DATE[mode];
      local age = lastPub > 0 ? now - lastPub : -1;
      local since = ASYNC_DEFER_SINCE_DATE[mode];
      local members = OpexAsyncModeProjects(owner._projects, mode);
      local cause = OpexAsyncDeferCause(now, lastPub, since, ASYNC_MODE_MIN_FRESH_DAYS[mode],
          onlyLines, members.len());
      local deferred = cause == "deferred";
      if (deferred && since == 0) since = now;
      if (DECISION_LOG) decisions.rawset(mode, { cause = cause, age = age,
          layers = reasonLayers, deferSince = since, before = members });
      if (deferred) {
        ASYNC_DEFER_SINCE_DATE[mode] = since;
        local due = lastPub + ASYNC_MODE_MIN_FRESH_DAYS[mode];
        if (since + ASYNC_MODE_MAX_DEFER_DAYS < due) due = since + ASYNC_MODE_MAX_DEFER_DAYS;
        if (due < retryDate) retryDate = due;
        // Neither merge nor acknowledge this mode, including its aliases.
        continue;
      }
    }
    coveredModes.append(mode);
    if (!needed || !OpexAsyncRegenModeEnabled(mode)) continue;
    modes.append(mode);
    foreach (layer in owner._getModeLayerDeps(mode)) {
      if (layer != "lines" && OpexGetSnapshotLayerRev(snapshot, layer)
          > OpexAsyncModeLayerConsumed(owner, mode, layer)) dirty.rawset(layer, true);
    }
  }
  if (modes.len() == 0) {
    ASYNC_DEFER_RETRY_STATE = { snapshot = snapshot, until = retryDate, projects = owner._projects,
        groups = owner._projects.candidateGroups,
        airPending = airPending };
    if (DECISION_LOG) OpexAsyncLogDeferDecisions(owner, { modeDeferralDecisions = decisions,
        modeOps = {}, startTick = AIController.GetTick() }, "deferred_only");
    return null;
  }
  foreach (layer in ["engines.rail", "towns", "industries", "engines.air", "engines.water", "engines.road"])
    if (layer in dirty && (installed == null || !(layer in installed)
        || installed[layer] != OpexGetSnapshotLayerRev(snapshot, layer))) layers.append(layer);
  local catalog = clone owner._catalog;
  catalog.bounds = clone OpexCatalogBounds(catalog);
  local initial = {};
  foreach (layer in layers) foreach (field in OpexAsyncLayerCatalogFields(layer))
    initial.rawset(field, owner._catalog[field]);
  return { modeDeferralDecisions = decisions, snapshot = snapshot, modes = modes, coveredModes = coveredModes, layers = layers,
      lineState = state, initial = initial, layerCursor = 0, modeCursor = 0,
      iterator = null, outputs = {}, catalog = catalog,
      seed = { freightCargo = owner._projects.freightCargo },
      lines = OpexAsyncSnapshotLines(owner._lines), abandoned = clone owner._abandonedPairs,
      airCursor = {}, airPlans = [], modeOps = {}, totalOps = 0, slices = 0, maxDays = 0,
      paxDiagnostics = DECISION_LOG ? { coverRebuilds = 0, sitableFills = 0 } : null,
      startTick = AIController.GetTick(), startDate = AIDate.GetCurrentDate() };
}

function OpexAsyncRegenAcknowledge(owner, s)
{
  foreach (mode in s.coveredModes) {
    local aliases = [mode];
    if (mode == "rail" || mode == "road") {
      aliases.append(mode + "_pax"); aliases.append(mode + "_freight");
    }
    foreach (alias in aliases) {
      if (!(alias in owner._revisionsUsedByMode)) owner._revisionsUsedByMode.rawset(alias, {});
      local consumed = owner._revisionsUsedByMode[alias];
      local sumRev = 0;
      foreach (layer in owner._getModeLayerDeps(alias)) {
        local covered = OpexGetSnapshotLayerRev(s.snapshot, layer);
        local old = layer in consumed ? consumed[layer] : 0;
        consumed.rawset(layer, covered > old ? covered : old);
        sumRev += consumed[layer];
      }
      owner._revisionSumByMode.rawset(alias, sumRev);
    }
  }
  OpexAsyncClearModeDefer(s.modes);
  local now = AIDate.GetCurrentDate();
  foreach (mode in s.modes) {
    if (mode in ASYNC_LAST_PUBLISH_DATE) ASYNC_LAST_PUBLISH_DATE[mode] = now;
  }
  /* Attendre que chaque consommateur ait couvert la revision de depart.
   * Les changements survenus pendant le calcul doivent rester en attente. */
  foreach (layer in ["towns", "industries", "lines", "engines.rail", "engines.road", "engines.air", "engines.water"]) {
    local covered = OpexGetSnapshotLayerRev(s.snapshot, layer);
    foreach (mode in ["air", "rail", "road", "water", "fleet"]) {
      if (!OpexAsyncRegenModeEnabled(mode)) continue;
      foreach (dep in owner._getModeLayerDeps(mode)) if (dep == layer) {
        local consumed = OpexAsyncModeLayerConsumed(owner, mode, layer);
        if (consumed < covered) covered = consumed;
      }
    }
    local ack = owner._acknowledgedLayerRevisions;
    if (layer == "towns" || layer == "industries" || layer == "lines") {
      if (covered > ack[layer]) ack[layer] = covered;
    } else {
      local mode = layer.slice(8);
      if (covered > ack.engines[mode]) ack.engines[mode] = covered;
    }
  }
  /* Do not erase AIR's baseline when that mode was deferred. */
  if (owner._asyncLineSnapshot == null) owner._asyncLineSnapshot = { rail = "?", road = "?", air = "?", water = "?", airRail = "?" };
  foreach (mode in s.coveredModes) if (mode != "fleet") {
    owner._asyncLineSnapshot[mode] = s.lineState[mode];
    if (mode == "rail") owner._asyncLineSnapshot.airRail = s.lineState.airRail;
  }
}

function OpexAsyncRegenPublish(owner, s)
{
  /* The airport scan can start even after our final AIR slice. It keeps write ownership. */
  if (OpexAsyncAirCatalogPending(owner)) {
    for (local i = s.modes.len() - 1; i >= 0; i--)
      if (s.modes[i] == "air") s.modes.remove(i);
    for (local i = s.coveredModes.len() - 1; i >= 0; i--)
      if (s.coveredModes[i] == "air") s.coveredModes.remove(i);
  }
  /* Merge into the LATEST portfolio. Other modes and special alternatives
   * remain owned by their current producers. No catalogue object replacement. */
  local projects = clone owner._projects;
  projects.stats = clone owner._projects.stats;
  foreach (mode in s.modes) {
    if (mode == "fleet") {
      local fleetRefreshOpsMark = OpexOpsMeasureBegin();
      local fleet = [];
      local fleetMark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
      owner._resizeAirFleets(AIDate.GetYear(AIDate.GetCurrentDate()), fleet);
      if (DECISION_LOG) OpexAsyncRegenLogUnitEnd(fleetMark, "publish", "fleet", "OpexAsyncRegenPublish", "resizeAirFleets");
      local generated = { projects = [] };
      foreach (entry in fleet) {
        local project = OpexProjectFromFleet(entry);
        if (project != null) generated.projects.append(project);
      }
      OpexAsyncRegenMergeMode(projects, generated, "fleet");
      s.modeOps.rawset("fleet",
          ("fleet" in s.modeOps ? s.modeOps.fleet : 0) + OpexOpsMeasureEnd(fleetRefreshOpsMark));
    } else if (mode in s.outputs) {
      if (mode == "rail")
        OpexAsyncFilterLiveRail(s.outputs[mode], owner._lines, owner._abandonedPairs);
      OpexAsyncRegenMergeMode(projects, s.outputs[mode], mode);
    }
  }
  local selectionMark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  owner._projects = OpexReselectProjects(projects, OpexAvailableCapital(), owner._abandonedPairs, owner._lines);
  if (DECISION_LOG) OpexAsyncRegenLogUnitEnd(selectionMark, "publish", "all", "OpexAsyncRegenPublish", "OpexReselectProjects");
  owner._ranked = owner._projects.rail;
  foreach (layer in s.layers) {
    if (layer == "engines.air" && OpexAsyncAirCatalogPending(owner)) continue;
    foreach (field in OpexAsyncLayerCatalogFields(layer)) {
      /* A concurrent refresh wins over our older copy. */
      if (owner._catalog[field] == s.initial[field]) owner._catalog[field] = s.catalog[field];
    }
  }
  if (DECISION_LOG) OpexAsyncLogDeferDecisions(owner, s, "publish");
  OpexAsyncRegenAcknowledge(owner, s);
}

/* Same merge as OpexApplyGeneratedModeProjects, with ONE final selection for
 * the whole lot. Calling that helper per mode would repeat the costly filter. */
function OpexAsyncRegenMergeMode(projects, generated, mode)
{
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  foreach (key, entry in projects.candidateGroups) {
    local list = typeof entry == "array" ? entry : [entry];
    foreach (project in list) {
      if (project != null && (project.mode != mode
          || (mode != "fleet" && OpexProjectIsPersistentSpecial(project))))
        OpexProjectRememberAll(winners, project, scratch);
    }
  }
  foreach (project in generated.projects) OpexProjectRememberAll(winners, project, scratch);
  projects.candidateGroups = winners;
  if (mode == "rail") { projects.rail = generated.rail; projects.freightCargo = generated.freightCargo; }
  else if (mode == "road") { projects.road = generated.road; projects.freightCargo = generated.freightCargo; }
  else if (mode == "water") { projects.waterPlan = generated.waterPlan; projects.waterPlans = generated.waterPlans; }
  else if (mode == "air") { projects.airPlan = generated.airPlan; projects.airPlans = generated.airPlans; }
  OpexProjectsRecountGroups(projects);
}

function OpexAsyncRegenLogBatch(owner, s, phase, cause = null)
{
  if (!DECISION_LOG) return;
  local modes = "", layers = "";
  foreach (mode in s.modes) modes += (modes == "" ? "" : ",") + mode;
  foreach (layer in s.layers) layers += (layers == "" ? "" : ",") + layer;
  local a = owner._acknowledgedLayerRevisions;
  OpexDecide("PO01C_BATCH", "phase=" + phase + " modes=" + modes + " layers=" + layers
      + " ops=" + s.totalOps + " slices=" + s.slices + " ticks=" + (AIController.GetTick() - s.startTick)
      + " days=" + (AIDate.GetCurrentDate() - s.startDate) + " max_slice_days=" + s.maxDays
      + " cover_rebuilds=" + (s.paxDiagnostics != null ? s.paxDiagnostics.coverRebuilds : 0)
      + " sitable_fills=" + (s.paxDiagnostics != null ? s.paxDiagnostics.sitableFills : 0)
      + " ack_towns=" + a.towns + " ack_industries=" + a.industries + " ack_lines=" + a.lines
      + " ack_air=" + a.engines.air + " ack_rail=" + a.engines.rail
      + " ack_road=" + a.engines.road + " ack_water=" + a.engines.water
      + (cause == null ? "" : " cause=" + cause));
  if (phase == "begin") OpexDecide("PO01C_SNAPSHOT", "towns=" + s.snapshot.towns
      + " industries=" + s.snapshot.industries + " lines=" + s.snapshot.lines
      + " air=" + s.snapshot.engines_air + " rail=" + s.snapshot.engines_rail
      + " road=" + s.snapshot.engines_road + " water=" + s.snapshot.engines_water);
}

/* rail_search_pool_hold (13/12) : vrai si le bit demande est actif et qu'une
 * ligne neuve a son A* en vol ou attend sa pose. Entre deux tranches,
 * une reselection de bande asynchrone (88 a 98 ticks de script) ou une
 * mise a jour incrementale d'abandon (113 a 121 ticks) gelait l'IA entre deux
 * tranches de 50 iterations ; l'A* n'obtenait que 13 a 19 % des ticks de sa
 * recherche. Bit 1 : seules les publications asynchrones attendent (bande ferroviaire et
 * publication finale), la generation continue : une recherche ratee de
 * 95 jours aurait sinon arrete toute la passe. Chaque
 * publication n'attend que la recherche en cours a son arrivee : en 1931 les
 * recherches s'enchainent et l'attente sans borne a repousse la publication
 * finale de plus d'un an (meme essai). Les preparations rail de premiere annee, qui cedent deja
 * la main a l'AIR, et les doublements (kind upgrade) ne sont pas concernes. */
function OpexRailSearchHoldsPool(owner, bit)
{
  if ((RAIL_SEARCH_POOL_HOLD & bit) == 0 || owner == null) return false;
  local search = owner._railSearch;
  if (search == null || search.kind != "primary") return false;
  if (("isAirYearRailPrep" in search) && search.isAirYearRailPrep) return false;
  return search.phase == "search" || search.phase == "build";
}

/* Bit 1 : la publication attend la recherche qu'elle a trouvee en vol. */
function OpexAsyncPoolHoldBegin(owner, s, work, band)
{
  if (!OpexRailSearchHoldsPool(owner, 1)) return false;
  s.poolHoldSearch <- owner._railSearch;
  if (DECISION_LOG)
    OpexDecide("POOL_HOLD", "work=" + work + " phase=" + owner._railSearch.phase
        + " spent=" + owner._railSearch.spent + " band=" + band);
  return true;
}

function OpexAsyncPoolHoldWaiting(owner, s)
{
  return (RAIL_SEARCH_POOL_HOLD & 1) != 0 && ("poolHoldSearch" in s) && s.poolHoldSearch != null
      && owner._railSearch == s.poolHoldSearch && OpexRailSearchHoldsPool(owner, 1);
}

/* Une lecture complete remplace aussi la copie privee en cours. Les
 * consommateurs des projets conservent leurs propres revisions. */
function OpexCatalogReadComplete(owner)
{
  local fresh = CATALOG_EARLY_LAYERS;
  local r = owner._layerRevisions;
  fresh.layer = null;
  fresh.ack.rawset("engines.rail", r.engines.rail);
  fresh.ack.rawset("industries", r.industries);
  if (ROAD_BUILD_ENABLED) fresh.ack.rawset("engines.road", r.engines.road);
}

/* Acquittement prive du catalogue : la revision reste la dette des consommateurs.
 * Une seule couche en vol. La revision est figee avant le premier resume. */
function OpexCatalogEarlyLayer(owner, fresh)
{
  local job = fresh.layer;
  if (job == null) {
    foreach (key in ["engines.rail", "engines.road", "industries"]) {
      local revision = owner._getLayerRevision(key);
      if (revision <= (key in fresh.ack ? fresh.ack[key] : 0)) continue;
      local catalog = clone owner._catalog;
      catalog.bounds = clone OpexCatalogBounds(catalog);
      local initial = {};
      foreach (field in OpexAsyncLayerCatalogFields(key)) initial.rawset(field, catalog[field]);
      job = { key = key, revision = revision, catalog = catalog, initial = initial,
          iterator = OpexAsyncRunLayerCatalog(catalog, key), ops = 0, slices = 0 };
      fresh.layer = job;
      break;
    }
    if (job == null) return false;
  }
  owner._asyncGenerationPending = true;
  local mark = OpexOpsMeasureBegin();
  while (job.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < ASYNC_REGEN_SLICE_OPS) {
    ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
    resume job.iterator;
  }
  job.ops += OpexOpsMeasureEnd(mark);
  job.slices++;
  if (job.iterator.getstatus() == "dead") {
    // Une mise a jour concurrente gagne. Ne jamais melanger les champs
    // de deux versions ni acquitter une couche partiellement installee.
    local skipped = 0;
    foreach (field in OpexAsyncLayerCatalogFields(job.key)) {
      if (owner._catalog[field] != job.initial[field]) skipped++;
    }
    if (skipped == 0) {
      foreach (field in OpexAsyncLayerCatalogFields(job.key)) owner._catalog[field] = job.catalog[field];
      fresh.ack.rawset(job.key, job.revision);
    }
    if (DECISION_LOG) OpexDecide("PO01C_LAYER", "layer=" + job.key + " revision=" + job.revision
        + " skipped=" + skipped + " ops=" + job.ops + " slices=" + job.slices);
    fresh.layer = null;
  }
  return true;
}

function OpexAsyncRegenStep(owner)
{
  local tick = AIController.GetTick();
  if (tick == owner._lastAsyncGenerationTick) return false;
  /* Bit 4 : yield null apres la bande a rendu la main. Ce tick ne reprend
   * pas l'iterateur. _lastAsyncGenerationTick reste celui du pas precedent. Tant qu'une
   * recherche rail tourne, la main reste rendue : la passe attend le trace. */
  if (owner._asyncGenerationJob != null && ("yieldTickToBuild" in owner._asyncGenerationJob)
      && owner._asyncGenerationJob.yieldTickToBuild && owner._railSearch == null) {
    owner._asyncGenerationJob.yieldTickToBuild = false;
    return false;
  }
  /* Plancher historique de reprise, sans preuve qu'une unite indivisible tient
   * dans 4000 opcodes. Ce n'est pas un budget garanti. */
  if (AIController.GetOpsTillSuspend() < 4000) return false;
  // Seule la mise a jour du catalogue precede le partage des ticks avec AIR.
  local early = CATALOG_EARLY_LAYERS;
  if (early != null && !owner._regenerateAfterLoad && !owner._portfolioInvalidated
      && owner._catalog != null && owner._layerRevisions != null && OpexCatalogEarlyLayer(owner, early)) {
    owner._lastAsyncGenerationTick = tick;
    return true;
  }
  /* Permettre au premier train de partir pendant le balayage aerien.
   * Une fois la premiere ligne aerienne construite, le rail peut concourir
   * sans attendre que toutes les paires de villes aient ete examinees.
   * Pendant la premiere annee, le catalogue aerien garde la priorite sur les
   * tranches. Le rail peut preparer un trace une fois tous les 64 ticks.
   * A partir de l'annee suivante, un seul tick sur 16 peut donner 40k
   * opcodes au travail asynchrone. Les autres
   * 15 ticks privilegient strictement AIR : aucun rail ne peut prendre en
   * boucle toutes les tranches aeriennes, contrairement au remplissage mensuel. Cette borne
   * limite les interruptions du catalogue par les publications rail. */
  if (OpexAsyncAirCatalogPending(owner)
      && !OpexModePrioHoldsAir()) {
    if (!owner._airBuilt) return false;
    if (AIDate.GetYear(AIDate.GetCurrentDate()) == owner._startYear) {
      /* Un pas tous les 64 ticks pour preserver le scan AIR 1970. Le RAIL
       * decouvert est mis en cache ; la priorite aux avions interdit encore son financement. */
      if ((tick % 64) != 0) return false;
    } else if (AIDate.GetYear(AIDate.GetCurrentDate()) <= owner._startYear
        || (tick % 16) != 0) return false;
  }
  owner._lastAsyncGenerationTick = tick;
  if (owner._regenerateAfterLoad || owner._portfolioInvalidated) {
    if (owner._asyncGenerationJob != null) owner._asyncGenerationPending = true;
    owner._asyncGenerationJob = null;
    return false;
  }
  if (owner._projects == null || owner._catalog == null || owner._layerRevisions == null
      || owner._acknowledgedLayerRevisions == null) return false;
  if (owner._asyncGenerationJob == null) {
    local deferredModeDue = OpexAsyncHasDeferredModeDue();
    if (!owner._asyncGenerationPending && !deferredModeDue) return false;
    owner._asyncGenerationJob = OpexAsyncRegenStart(owner, early == null ? null : early.ack);
    if (owner._asyncGenerationJob == null) {
      owner._asyncGenerationPending = owner._anyLayerChanged();
      return false;
    }
    owner._asyncGenerationPending = false;
    OpexAsyncRegenLogBatch(owner, owner._asyncGenerationJob, "begin");
    return true;
  }
  local s = owner._asyncGenerationJob;
  /* rail_search_pool_hold bit 1 : publication en attente, ni reprise ni
   * tranche comptee tant que la recherche attendue n'est pas posee. */
  if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) return false;
  local mark = OpexOpsMeasureBegin();
  local date = AIDate.GetCurrentDate();
  local phase = "layer";
  local unit = s.modeCursor < s.modes.len() ? s.modes[s.modeCursor] : "none";
  if (s.layerCursor < s.layers.len()) {
    unit = s.layers[s.layerCursor];
    if (s.iterator == null) s.iterator = OpexAsyncRunLayerCatalog(s.catalog, s.layers[s.layerCursor]);
  } else if (s.modeCursor < s.modes.len()) {
    phase = "mode";
    local mode = s.modes[s.modeCursor];
    if (mode == "fleet") { s.modeCursor++; }
    else if (mode == "air") {
      if (OpexAsyncAirCatalogPending(owner)) {
        /* The airport scan may have started after our snapshot. Release the non-AIR lot;
         * do not let its last unit hold all completed modes indefinitely. */
        s.iterator = null;
        s.modes.remove(s.modeCursor);
        for (local i = s.coveredModes.len() - 1; i >= 0; i--)
          if (s.coveredModes[i] == "air") s.coveredModes.remove(i);
        for (local i = s.layers.len() - 1; i >= 0; i--)
          if (s.layers[i] == "engines.air") s.layers.remove(i);
        return true;
      }
      if (s.iterator == null) s.iterator = OpexAsyncGenerateAir(s);
    } else if (s.iterator == null) s.iterator = OpexAsyncGenerateMode(owner, s, mode);
  } else {
    phase = "publish";
    if (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") return false;
    /* rail_search_pool_hold bit 1 : publication finale apres l'A* en cours et
     * sa pose, une seule attente. */
    if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && !("poolHoldFinal" in s)) {
      s.poolHoldFinal <- true;
      if (OpexAsyncPoolHoldBegin(owner, s, "final_publish", -1)) return false;
    }
    OpexAsyncRegenPublish(owner, s);
    if (DECISION_LOG) OpexAsyncRegenLogUnitEnd(mark, phase, "all", "OpexAsyncRegenPublish", "whole_publish");
    if (owner._waitingForRailPublication && ("modes" in s)) {
      local passHadRail = ("publishedRailPairs" in s);
      if (!passHadRail) {
        foreach (mode in s.modes) if (mode == "rail") passHadRail = true;
      }
      if (passHadRail) owner._waitingForRailPublication = false;
    }
    owner._asyncGenerationJob = null;
    if (owner._anyLayerChanged()) owner._asyncGenerationPending = true;
  }
  if (s.iterator != null) {
    if (DECISION_LOG) {
      local largest = null;
      while (s.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < ASYNC_REGEN_SLICE_OPS) {
        if (("yieldTickToBuild" in s) && s.yieldTickToBuild) break;
        if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) break;
        /* Seed each unit: no stale rail site when another mode starts. Nested
         * generators overwrite this only after entering their own work. */
        OpexAsyncRegenLogWhere(phase == "layer" ? "OpexAsyncRunLayerCatalog"
            : (unit == "air" ? "OpexAsyncGenerateAir" : "OpexAsyncGenerateMode"), "before_first_yield", -1);
        local unitMark = OpexOpsMeasureBegin();
        ASYNC_REGEN_WORK_MARK = unitMark;
        resume s.iterator;
        local unitOps = OpexOpsMeasureEnd(unitMark);
        if (unitOps > ASYNC_REGEN_SLICE_OPS && (largest == null || unitOps > largest.ops))
          largest = { gen = ASYNC_REGEN_WHERE_LOG.gen, site = ASYNC_REGEN_WHERE_LOG.site,
              idx = ASYNC_REGEN_WHERE_LOG.idx, ops = unitOps };
      }
      if (largest != null) OpexDecide("PO01C_UNIT", "phase=" + phase + " mode=" + unit
          + " gen=" + largest.gen + " site=" + largest.site + " idx=" + largest.idx
          + " ops=" + largest.ops);
    } else {
      while (s.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < ASYNC_REGEN_SLICE_OPS) {
        if (("yieldTickToBuild" in s) && s.yieldTickToBuild) break;
        if ((RAIL_SEARCH_POOL_HOLD & 1) != 0 && OpexAsyncPoolHoldWaiting(owner, s)) break;
        ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
        resume s.iterator;
      }
    }
    if (s.iterator.getstatus() == "dead") {
      s.iterator = null;
      if (phase == "layer") s.layerCursor++; else s.modeCursor++;
    }
  }
  local ops = OpexOpsMeasureEnd(mark);
  if (phase == "mode") {
    s.modeOps.rawset(unit, (unit in s.modeOps ? s.modeOps[unit] : 0) + ops);
    if (unit in s.outputs) {
      local generated = s.outputs[unit];
      if (unit == "rail") generated.rail.opcodes = s.modeOps[unit];
      if (unit == "road") generated.road.opcodes = s.modeOps[unit];
      local count = generated.projects.len();
      foreach (project in generated.projects)
        project.planningOpcodes <- count > 0 ? s.modeOps[unit] / count : s.modeOps[unit];
    }
  }
  local days = AIDate.GetCurrentDate() - date;
  if (days > s.maxDays) s.maxDays = days;
  s.totalOps += ops; s.slices++;
  if (DECISION_LOG) OpexDecide("PO01C_SLICE", "phase=" + phase + " ops=" + ops
      + " ticks=" + (AIController.GetTick() - tick) + " days=" + days);
  if (owner._asyncGenerationJob == null) {
    OpexAsyncRegenLogBatch(owner, s, "publish");
    if (PROBE_POOL_INVALIDATION) owner._recordLayerRegenMetric("split", s.totalOps, s.maxDays,
        AIDate.GetYear(AIDate.GetCurrentDate()), "reactive");
  } else if (DECISION_LOG && s.slices % 200 == 0) {
    OpexAsyncRegenLogBatch(owner, s, "progress");
  }
  return true;
}

/* Installe apres les estimateurs. Le rapport garde son contrat booleen.
 * "annual_air" est vrai pour le catalogue et projects. Tout autre auteur
 * d'une invalidation ecrit true et reprend donc la priorite. */
function OpexEstimPublishRevenueFactorsAnnual(sums, year, phase)
{
  local changed = ::OpexEstimPublishRevenueFactorsPreAnnual(sums, year, phase);
  if (!changed || phase != "annual") return changed;
  local job = this._asyncGenerationJob;
  if (job == null) return true;
  if (DECISION_LOG) {
    job.annualTick <- AIController.GetTick();
    OpexDecide("PO01C_ANNUAL", "phase=change batch=" + job.startTick
        + " tick=" + job.annualTick + " pending=" + OpexAsyncAirCatalogPending(this)
        + " invalid=" + this._portfolioInvalidated);
  }
  if (ASYNC_KEEP_NON_AIR_ON_INVAL) {
    foreach (mode in job.modes) if (mode == "air") {
      // Ne pas attendre Step : le catalogue aerien pourrait acquitter le changement avant lui.
      if (DECISION_LOG) OpexAsyncRegenLogBatch(this, job, "cancel", "annual_air_output");
      this._asyncGenerationJob = null;
      this._asyncGenerationPending = true;
      return true;
    }
  }
  if (!this._portfolioInvalidated) {
    if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=raise site=opex_estim_publish_revenue_factors_annual was=0");
    this._portfolioInvalidated = "annual_air";
  }
  return false;
}

function OpexAsyncRegenStepAnnual(owner)
{
  local job = owner._asyncGenerationJob;
  local reload = owner._regenerateAfterLoad;
  local invalid = owner._portfolioInvalidated;
  if (DECISION_LOG && job != null && ("annualTick" in job) && !invalid) {
    OpexDecide("PO01C_ANNUAL", "phase=resume batch=" + job.startTick
        + " ticks=" + (AIController.GetTick() - job.annualTick));
    delete job.annualTick;
  }
  // Attendre la revalidation sans publier dans un portefeuille invalide.
  if (ASYNC_KEEP_NON_AIR_ON_INVAL && !reload && invalid == "annual_air") return false;
  local result = OpexAsyncRegenStepBeforeAnnual(owner);
  if (DECISION_LOG && job != null && (reload || invalid) && owner._asyncGenerationJob == null)
    OpexAsyncRegenLogBatch(owner, job, "cancel", reload ? "reload"
        : (invalid == "annual_air" ? "annual_air" : "portfolio"));
  return result;
}

function OpexAsyncInstallAnnualGuard(owner)
{
  if (OpexAsyncRegenStep != OpexAsyncRegenStepAnnual) {
    ::OpexEstimPublishRevenueFactorsPreAnnual <- OpexEstimPublishRevenueFactors;
    ::OpexAsyncRegenStepBeforeAnnual <- OpexAsyncRegenStep;
    ::OpexAsyncRegenStep = OpexAsyncRegenStepAnnual;
  }
  // Reprendre le proprietaire courant apres une reprise dans la meme VM.
  ::OpexEstimPublishRevenueFactors = OpexEstimPublishRevenueFactorsAnnual.bindenv(owner);
}
