// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// selection_reuse_lean, bit 2. The list of projects is ranked, and refreshed after a build, in one
// loop each. Same choices as the small functions replaced here (quote, learned cost and profit,
// score, place in the list, live test), which took a dozen calls for every offer. An offer that is
// not an aircraft holds no airport slot: its slot fields are not written any more, only the decision
// log and the aircraft code read them. Any diagnostic that watches the steps keeps the original path.
LIST_RANKED <- null; // the last direct ranking: its pool, its result and the figures read on the way
LIST_KEPT <- null; // the last refresh: its number, and the ends, pairs, failures and industries it knew
LIST_LIVE_TEST <- OpexCandidateStillValidIndexed;
// The distance cache alone cannot price construction time. Bind once, outside the loop.
LIST_RAIL_PROFIT <- ("RAIL_LAID" in this) ? OpexProjectFundProfit : OpexCalibratedProfit;
LIST_LEARNED_PROFIT <- ("OpexCalibratedProfitPool" in this) ? OpexCalibratedProfitPool : null;
LIST_LEARNED_COST <- ("OpexEstimRailScoreCapitalPool" in this) ? OpexEstimRailScoreCapitalPool : null;
OpexProjectSelectAffordableBeforeDirect <- OpexProjectSelectAffordable;
OpexReselectProjectsBeforeDirect <- OpexReselectProjects;
OpexIncrementalUpdateProjectsBeforeDirect <- OpexIncrementalUpdateProjects;
OpexStampSelectionStatsBeforeDirect <- OpexProjectsStampSelectionStats;

function OpexListWatched()
{
  return DECISION_LOG || PROBE_SPAN_TRACE || PROBE_SELECT_REJECT || PROBE_BOTTLENECK_ENABLED
      || SELECT_TRACE_TEST_ONLY || RAIL_FAILURE_AUDIT || ESTIMATOR_SCORES_PROBE
      || PROBE_TOWN_RATING_EXPOSURE || OPEX_AIR_FLEET_SHADOW_PROBE || OPEX_AIR_REGIME_SHADOW_PROBE
      || ROAD_ONLY;
}

function OpexProjectSelectAffordableDirect(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  LIST_RANKED = null;
  // project_list_mix puts its own insertion in place to observe the offers.
  if (!realSelection || limit < 1 || OpexListWatched()
      || OpexProjectInsertDefensive != OpexProjectInsertDefensiveRanked)
    return OpexProjectSelectAffordableBeforeDirect(alternatives, capitalBudget, limit, realSelection, abandonedPairs);

  SELECT_BISECT_STAMP++;
  local early = OpexEarlySlotSelectionState();
  local slots = OpexDefensiveSlotSelectionState(early);
  local wait = OpexComputeDiscountFactor().K_dec;
  local bias = RAIL_FINANCE_BIAS_PCT / 100.0;
  // Factors learned by distance. A distance missing from its table goes through the function that fills it.
  local freightCost = null, paxCost = null, freightGain = null, paxGain = null, trackPrices = null;
  local scoreCapital = OpexEstimRailScoreCapital;
  if (scoreCapital != LIST_LEARNED_COST) {
    if (("OpexJeuVoieScore" in this) && scoreCapital == OpexJeuVoieScore) {
      // Keep the table alive: bindenv only holds a weak reference.
      trackPrices = OpexJeuVoieListe();
      if (trackPrices != null) scoreCapital = OpexJeuVoieListeScore.bindenv(trackPrices);
    }
  } else {
    freightCost = RAIL_POOL_ESTIMATE_CAPITAL.freight.memo;
    paxCost = RAIL_POOL_ESTIMATE_CAPITAL.pax.memo;
  }
  if (LIST_RAIL_PROFIT == LIST_LEARNED_PROFIT) {
    if (RAIL_POOL_ESTIMATE_REVENUE_MASK & 32) freightGain = RAIL_POOL_ESTIMATE_FREIGHT.memo;
    if (RAIL_POOL_ESTIMATE_REVENUE_MASK & 1) paxGain = RAIL_POOL_ESTIMATE_MEMO;
  }

  local best = [], scores = [], quotes = [];
  local count = 0, last = 0.0;
  // Defensive aircraft come first: best[0, tops) are of tier 2, best[tops, heads) of tier 1.
  local tops = 0, heads = 0;
  // Lowest quotes: above the cash, below it but refused, and next aircraft of a fleet.
  local over = -1, under = -1, next = -1;

  foreach (offer in alternatives) {
    local p = offer, mode = p.mode, tier = 0;
    local quote, score, value, revenue;
    if (mode == "rail") {
      // OpexProjectFromCandidate always writes payload, kind, distance, capital, profit and revenue.
      local plan = p.payload, capital = p.capital;
      local real = ("capitalIsActual" in p) && p.capitalIsActual;
      if (!real && ("capitalIsActual" in plan)) real = plan.capitalIsActual;
      local held = 0, economics = ("economics" in plan) ? plan.economics : null;
      if (economics != null && ("immobilise" in economics)) held = economics.immobilise;
      else if ("immobilise" in plan) held = plan.immobilise;
      if (held < 0) held = 0;
      local paid = capital;
      if (real && ("capital" in plan) && plan.capital > 0) paid = plan.capital;
      else if (("deltaC" in p) && p.deltaC > 0) paid = p.deltaC;
      if (paid < 0) paid = 0;
      quote = (paid * (real ? 1.0 : bias) + 0.999).tointeger() + held;
      if (quote > capitalBudget) {
        if (over < 0 || quote < over) over = quote;
        continue;
      }
      local yearly = p.profitAnnual, distance = p.distance, freight = p.kind == "freight";
      if (yearly < 0) {
        if (under < 0 || quote < under) under = quote;
        continue;
      }
      revenue = p.revenueAnnual;
      local cost = quote, memo = freight ? freightCost : p.kind == "pax" ? paxCost : null;
      if (memo == null || !(distance in memo)) cost = scoreCapital(p, quote);
      else if (!real && distance > 0 && capital > 0) {
        cost = (capital * memo[distance] + 0.5).tointeger();
        if (quote > capital) cost += quote - capital;
      }
      memo = freight ? freightGain : p.kind == "pax" ? paxGain : null;
      if (memo == null || revenue <= 0 || !(distance in memo)) value = LIST_RAIL_PROFIT(p);
      else value = (yearly - (1.0 - memo[distance]) * revenue).tointeger();
      if (cost < wait) cost = wait;
      score = value <= 0 || cost <= 0 ? 0.0 : value * 1000.0 / cost;
      p.fundScore <- score;
      if (value <= 0) {
        if (under < 0 || quote < under) under = quote;
        continue;
      }
    } else {
      quote = OpexProjectFinanceCapital(p);
      local cost, exempt = false;
      if (mode == "fleet") {
        // The statistics read the whole request, the ranking what the cash pays of it.
        if (under < 0 || quote < under) under = quote;
        local entry = ("payload" in p) ? p.payload : null, ahead = quote;
        if (entry != null && ("planePrice" in entry) && entry.planePrice > 0) {
          local planes = (capitalBudget / entry.planePrice).tointeger();
          if (planes < 0) planes = 0;
          if (planes < (("want" in entry) ? entry.want : 1)) ahead = (planes + 1) * entry.planePrice;
        }
        if (ahead > capitalBudget && (next < 0 || ahead < next)) next = ahead;
        p = OpexProjectFitFleetToBudget(offer, capitalBudget);
        if (p == null) continue;
        if (p != offer) quote = OpexProjectFinanceCapital(p);
        if (quote > capitalBudget || p.profitAnnual < 0) continue;
        cost = quote;
        exempt = !OpexAirProjectUsesRealization(p) && !(("hasModeledNetMargin" in p) && p.hasModeledNetMargin);
      } else {
        if (quote > capitalBudget) {
          if (over < 0 || quote < over) over = quote;
          continue;
        }
        if (p.profitAnnual < 0) {
          if (under < 0 || quote < under) under = quote;
          continue;
        }
        cost = quote;
        if (mode == "air") {
          OpexProjectRefreshEarlySlot(p, early);
          OpexProjectRefreshDefensiveSlot(p, slots);
          if (("decisionFinanceCapital" in p) && p.decisionFinanceCapital > 0) cost = p.decisionFinanceCapital;
        }
      }
      value = OpexCalibratedProfit(p);
      score = OpexProjectScore(value, wait > cost && !exempt ? wait : cost);
      p.fundScore <- score;
      if (value <= 0) {
        if (mode != "fleet" && (under < 0 || quote < under)) under = quote;
        continue;
      }
      if (mode == "air") {
        if (("payload" in p) && p.payload != null && ("airRouteCatalogKey" in p.payload)
            && p.payload.airRouteCatalogKey in OPEX_AIR_CATALOG_CACHE)
          OPEX_AIR_CATALOG_CACHE[p.payload.airRouteCatalogKey].lastScore = score;
        tier = OpexProjectDefensiveAirPriority(p);
        score = OpexProjectSelectionScore(p, "fundScore");
      }
      revenue = p.revenueAnnual;
    }

    // Higher tier, then higher score, then higher revenue. The first of two equals stays ahead.
    local pos = heads, end = count;
    if (tier == 2) { pos = 0; end = tops; }
    else if (tier == 1) { pos = tops; end = heads; }
    else if (count == limit && (heads == count || last > score
        || (last == score && best[count - 1].revenueAnnual >= revenue))) continue;
    while (pos < end) {
      local mid = (pos + end) / 2, prior = scores[mid];
      if (prior > score || (prior == score && best[mid].revenueAnnual >= revenue)) pos = mid + 1;
      else end = mid;
    }
    if (pos >= limit) continue;
    best.insert(pos, p);
    scores.insert(pos, score);
    quotes.insert(pos, quote);
    if (tier) {
      heads++;
      if (tier == 2) tops++;
    }
    if (count < limit) count++;
    else {
      best.pop();
      scores.pop();
      quotes.pop();
      if (heads > limit) heads = limit;
      if (tops > limit) tops = limit;
    }
    if (count == limit) last = scores[count - 1];
  }

  OpexAirRecordPressureSnapshot(slots);
  if (over >= 0 && (next < 0 || over < next)) next = over;
  if (over >= 0 && (under < 0 || over < under)) under = over;
  LIST_RANKED = { pool = alternatives, funded = best, prices = quotes, next = next, lowest = under };
  return best;
}

// The original reads every quote again for two figures. Give it an empty pool, then write them.
function OpexProjectsStampSelectionStatsDirect(stats, projects, alternatives, funded, capitalBudget, extras)
{
  local ranked = LIST_RANKED;
  LIST_RANKED = null;
  if (ranked == null || ranked.pool != alternatives || ranked.funded != funded || alternatives.len() == 0)
    return OpexStampSelectionStatsBeforeDirect(stats, projects, alternatives, funded, capitalBudget, extras);
  OpexStampSelectionStatsBeforeDirect(stats, projects, [], funded, capitalBudget, extras);
  SELECTION_EMPTY_BOUND = null; // only the original ranking uses this hint, and this pool was not empty
  stats.nextProjectCapital = ranked.next;
  if (funded.len() > 0) return;
  stats.minCapital = ranked.lowest;
  stats.emptyCause = ranked.lowest > capitalBudget ? "all_unaffordable" : "selection_empty";
}

function OpexListCapital(best)
{
  local capital = 0;
  if (LIST_RANKED != null && LIST_RANKED.funded == best) foreach (price in LIST_RANKED.prices) capital += price;
  else foreach (p in best) capital += OpexProjectFinanceCapital(p);
  return capital;
}

// The offers in one array, with the ready plans of the rail stock; the aircraft are also listed apart. A
// group holds one pair of ends: they are looked up once, and the offers of a ready plan by their key.
// `ctx` comes from a refresh, which has just tested the passenger trains against the aircraft towns.
function OpexListPool(groups, stock, lines, air, ctx = null)
{
  local pool = [];
  local merge = MODE_AIR && MODE_RAIL && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE;
  local shared = merge && OpexCandidateStillValidIndexed == OpexCandidateStillValidArbitrated;
  local towns = ctx != null && ("servedAirTowns" in ctx) ? ctx.servedAirTowns : null;
  foreach (list in groups) {
    local size = list.len();
    if (size == 0) continue;
    local first = list[0];
    if (ctx == null) {
      if (size > 1) {
        foreach (p in list) if (p.mode == "air") air.append(p);
      } else if (first.mode == "air") air.append(first);
      if (shared && first.kind == "pax") {
        if (towns == null) towns = OpexArbitrageAirTowns(lines);
        if ((first.src in towns) || (first.dst in towns)) {
          foreach (p in list) if (p.mode != "rail" || !OpexArbitrageTouchesAirTown(p, towns)) pool.append(p);
          continue;
        }
      }
    }
    pool.extend(list);
  }
  if (!merge || stock == null || stock.len() == 0) return pool;

  if (shared) foreach (key, entry in clone stock) {
    if (entry == null || !("project" in entry) || entry.project == null || entry.project.kind != "pax") continue;
    if (towns == null) towns = OpexArbitrageAirTowns(lines);
    if (OpexArbitrageTouchesAirTown(entry.project, towns)) delete stock[key];
  }
  foreach (key, entry in stock) {
    local plan = entry != null && ("plan" in entry) ? entry.plan : null;
    if (plan != null && ("ok" in plan) && !plan.ok) plan = null;
    local seen = false;
    if (key in groups) foreach (p in groups[key]) {
      if (p.mode != "rail") continue;
      seen = true;
      if (plan != null) OpexListReadyPlan(p, plan);
    }
    if (seen || plan == null || !("project" in entry) || entry.project == null) continue;
    OpexListReadyPlan(entry.project, plan);
    pool.push(entry.project);
  }
  return pool;
}

function OpexListReadyPlan(p, plan)
{
  if (!("payload" in p) || p.payload == null) return;
  p.payload.rawset("railPlan", plan);
  p.payload.rawset("preparedDuringAirYear", true);
}

// The site filters only refuse aircraft: they get the aircraft alone, and the pool is built again if one is refused.
function OpexListLiveAir(pool, air, abandonedPairs, lines, reselect)
{
  local live = reselect && LARGE_MAP_SITE_CACHE ? OpexFilterSelectionHits(air, abandonedPairs, lines)
      : OpexFilterAirAlternativesStillValid(air, abandonedPairs, lines);
  if (live.len() == air.len()) return pool;
  local alive = {}, kept = [];
  foreach (p in live) alive.rawset(p, true);
  foreach (p in pool) if (p.mode != "air" || (p in alive)) kept.append(p);
  return kept;
}

function OpexReselectProjectsDirect(projects, capitalBudget, abandonedPairs = null, lines = null, railReadyStock = null)
{
  if (OpexListWatched() || lines == null)
    return OpexReselectProjectsBeforeDirect(projects, capitalBudget, abandonedPairs, lines, railReadyStock);
  if ("selectionStale" in projects) projects.selectionStale = false;
  local mark = OpexOpsMeasureBegin();
  if (MODE_AIR && MODE_RAIL && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && railReadyStock == null
      && ("railReadyStock" in projects)) railReadyStock = projects.railReadyStock;
  local air = [];
  local pool = OpexListPool(projects.candidateGroups, railReadyStock, lines, air);
  pool = OpexListLiveAir(pool, air, abandonedPairs, lines, true);
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local air = [];
    foreach (p in pool) if (p.mode == "air") air.append(p);
    pool = air;
  }
  if (OpexModePrioHoldsAir()) pool = OpexModePrioWithoutAir(pool);
  local best = OpexProjectSelectAffordable(pool, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  local stats = projects.stats;
  stats.knapsackNodes = 0;
  stats.knapsackExact = false;
  stats.selectionOpcodes <- OpexOpsMeasureEnd(mark);
  stats.budgetConsidered = pool.len();
  stats.budgetSelected = best.len();
  stats.budgetRejected = pool.len() - best.len();
  local revenue = 0, capital = OpexListCapital(best);
  foreach (p in best) revenue += p.revenueAnnual;
  stats.selectedRevenue = revenue;
  stats.selectedCapital = capital;
  stats.selectionPoolCapital <- capital;
  stats.nextProjectCapital <- 0;
  projects.capitalBudget = capitalBudget;
  projects.capitalRemaining = capitalBudget > capital ? capitalBudget - capital : 0;
  OpexProjectsStampSelectionStats(stats, projects, pool, best, capitalBudget, null);
  projects.best = best;
  if (MODE_AIR && MODE_RAIL && railReadyStock != null) projects.railReadyStock <- railReadyStock;
  return projects;
}

function OpexIncrementalUpdateProjectsDirect(projects, catalog, budget, lines, capitalBudget, fleetPlan = null,
    abandonedPairs = null, airTouchedTowns = null, railReadyStock = null)
{
  if (OpexListWatched() || lines == null)
    return OpexIncrementalUpdateProjectsBeforeDirect(projects, catalog, budget, lines, capitalBudget, fleetPlan,
        abandonedPairs, airTouchedTowns, railReadyStock);
  local airBuilt = airTouchedTowns != null && airTouchedTowns.len() > 0;
  local stats = {
    odProjects = 0, modeCandidates = 0, modeAlternatives = 0, modeReplaced = 0, poolInfundable = 0,
    budgetConsidered = 0, budgetSelected = 0, budgetRejected = 0, selectedRevenue = 0, selectedCapital = 0,
    selectionPoolCapital = 0, nextProjectCapital = 0, knapsackNodes = 0, knapsackExact = false,
  };
  local winners = {};
  local scanned = 0, retained = 0, abandoned = 0, offered = 0, doubled = 0;
  local ctx = OpexIncrRevalidateIndexContext(lines);
  // The choice between aircraft and trains adds one test on passenger lines, in front of the others.
  local shared = OpexCandidateStillValidIndexed == OpexCandidateStillValidArbitrated;
  local known = (shared ? OpexCandidateStillValidIndexedPreAirRail : OpexCandidateStillValidIndexed) == LIST_LIVE_TEST;
  local exact = ctx.exactLines, served = ctx.servedRailOnly;
  local failures = abandonedPairs != null && abandonedPairs.len() > 0;
  // A train kept by the last refresh is read again only if a line has reached one of its ends or built its
  // pair since. A pair abandoned since, even once more, or an industry opened or closed has all of them read
  // again: the catalog takes a new list of industries at each of these events.
  local last = LIST_KEPT, number = last == null ? 1 : last.number + 1, industries = AIIndustry.GetIndustryCount();
  local sources = catalog != null && ("industries" in catalog) ? catalog.industries : null;
  local read = last == null || last.industries != industries || last.sources != sources ? 0 : last.number;
  local fresh = {}, built = {};
  if (failures && read) foreach (key, entry in abandonedPairs) {
    if ((key in last.abandoned) && last.abandoned[key] == entry) continue;
    read = 0;
    break;
  }
  if (read) {
    foreach (tile, entry in served) if (!(tile in last.served)) fresh.rawset(tile, true);
    foreach (pair, entry in exact) if (!(pair in last.exact)) {
      built.rawset("freight|" + pair, true);
      built.rawset("pax|" + pair, true);
    }
  }
  local air = [];

  if (("candidateGroups" in projects) && projects.candidateGroups != null) {
    foreach (key, entry in projects.candidateGroups) {
      local list = (typeof entry == "array") ? entry : [entry];
      foreach (p in list) {
        scanned++;
        if (p == null) continue;
        local mode = p.mode;
        if (mode == "rail" && known) {
          local kind = p.kind, src = p.src, dst = p.dst;
          local again = !("listed" in p) || p.listed != read || (src in fresh) || (dst in fresh) || (key in built);
          if (again && failures) {
            // OpexAbandonedPairKey, freight branch: the industries, or the town where there is none.
            local plan = p.payload, failed;
            if (plan.kind == "freight") {
              local from = AIIndustry.GetIndustryID(plan.src), to = AIIndustry.GetIndustryID(plan.dst);
              if (("dstTown" in plan) && plan.dstTown >= 0 && !AIIndustry.IsValidIndustry(to)) to = "t" + plan.dstTown;
              if (("srcTown" in plan) && plan.srcTown >= 0 && !AIIndustry.IsValidIndustry(from)) from = "t" + plan.srcTown;
              failed = "freight|" + plan.cargo + "|" + from + "|" + to;
            } else failed = OpexAbandonedPairKey(plan);
            if (failed in abandonedPairs) {
              abandoned++;
              continue;
            }
          }
          if (shared && kind == "pax") {
            if (!("servedAirTowns" in ctx)) ctx.servedAirTowns <- OpexArbitrageAirTowns(lines);
            if (OpexArbitrageTouchesAirTown(p, ctx.servedAirTowns)) continue;
          }
          local pair = key;
          if (again) {
            pair = p.cargo + "|" + src + "|" + dst;
            if (pair in exact) continue;
            if ((src in served) && (dst in served) && !OpexLongGoodsSharedDest(p)) continue;
            pair = kind == "pax" && src > dst ? "pax|" + p.cargo + "|" + dst + "|" + src : kind + "|" + pair;
          }
          p.listed <- number;
          offered++;
          if (pair in winners) {
            doubled++;
            winners[pair].push(p);
          } else winners.rawset(pair, [p]);
          retained++;
          continue;
        }
        if (mode == "fleet" && fleetPlan != null) continue;
        if (airBuilt && mode == "air" && OpexAirPlanTouchesTowns(p, airTouchedTowns)) continue;
        if (OpexCandidateIsAbandoned(p, abandonedPairs)) {
          abandoned++;
          continue;
        }
        if (!OpexCandidateStillValidIndexed(p, lines, abandonedPairs, ctx)) continue;
        OpexProjectRememberAll(winners, p, stats);
        if (mode == "air") air.append(p);
        retained++;
      }
    }
  }
  stats.modeCandidates += offered;
  stats.modeAlternatives += doubled;
  if (fleetPlan != null) foreach (entry in fleetPlan) OpexProjectRememberAll(winners, OpexProjectFromFleet(entry), stats);
  stats.odProjects = winners.len();
  LIST_KEPT = { number = number, served = served, exact = exact, industries = industries, sources = sources,
      abandoned = failures ? clone abandonedPairs : {} };

  local mark = OpexOpsMeasureBegin();
  if (MODE_AIR && MODE_RAIL && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && railReadyStock == null
      && ("railReadyStock" in projects)) railReadyStock = projects.railReadyStock;
  local pool = OpexListPool(winners, railReadyStock, lines, air, ctx);
  if (air.len() > 0) {
    // The sites of these aircraft have just been tested: the filter takes the answers its monthly memory lacks.
    // A town noted as full this month refuses them without a test: the filter then reads them itself.
    local full = {}, sites = OpexAirBeginSiteValidity(full).entries;
    if (full.len() == 0) foreach (site, good in ctx.airSiteValidity)
      if (good && !(site in sites)) sites.rawset(site, true);
  }
  pool = OpexListLiveAir(pool, air, abandonedPairs, lines, false);
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local air = [];
    foreach (p in pool) if (p.mode == "air") air.append(p);
    pool = air;
  }
  if (OpexModePrioHoldsAir()) pool = OpexModePrioWithoutAir(pool);
  local best = OpexProjectSelectAffordable(pool, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  stats.budgetConsidered = pool.len();
  stats.budgetSelected = best.len();
  stats.budgetRejected = pool.len() - best.len();
  stats.selectionOpcodes <- OpexOpsMeasureEnd(mark);
  local revenue = 0, capital = OpexListCapital(best);
  foreach (p in best) revenue += p.revenueAnnual;
  stats.selectedRevenue = revenue;
  stats.selectedCapital = capital;
  stats.selectionPoolCapital = capital;
  local remaining = capitalBudget > capital ? capitalBudget - capital : 0;
  OpexProjectsStampSelectionStats(stats, projects, pool, best, capitalBudget, {
    abandonFiltered = abandoned, abandonedPairsCount = abandonedPairs != null ? abandonedPairs.len() : 0,
    cacheScanned = scanned, cacheRetained = retained });
  if (OpexProbeText()) OpexDiagLog("[PORTFOLIO_CACHE] incremental: candidates=" + stats.modeCandidates
      + " od=" + stats.odProjects + " selected=" + stats.budgetSelected + " remaining=" + remaining);

  projects.all = stats.odProjects;
  projects.best = best;
  if ("selectionStale" in projects) projects.selectionStale = false;
  projects.stats = stats;
  projects.capitalBudget = capitalBudget;
  projects.capitalRemaining = remaining;
  projects.candidateGroups = winners;
  if (MODE_AIR && MODE_RAIL && railReadyStock != null) projects.railReadyStock <- railReadyStock;
  return projects;
}

OpexProjectSelectAffordable = OpexProjectSelectAffordableDirect;
OpexProjectsStampSelectionStats = OpexProjectsStampSelectionStatsDirect;
OpexReselectProjects = OpexReselectProjectsDirect;
OpexIncrementalUpdateProjects = OpexIncrementalUpdateProjectsDirect;
