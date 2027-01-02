// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Per directed market: absent until quoted, an offer until applied to a fresh
 * route, then null (retry spent). This registry is transient, outside Save(). */
RAIL_SITE_REPAIR_CACHE <- {};
RAIL_SITE_REPAIR_DIRECT_REPORT <- OpexRealizationAccumulateLine;
OpexExecuteRailPlanBeforeSiteRepair <- OpexExecuteRailPlan;

function OpexRailSiteRepairKey(c)
{
  return c.kind + "|" + c.cargo + "|" + c.src + "|" + c.dst;
}

function OpexRailSiteRepairLog(c, stage, detail)
{
  if (DECISION_LOG) OpexDecide("RAIL_SITE_REPAIR", "stage=" + stage
      + " src=" + c.src + " dst=" + c.dst + " cargo=" + AICargo.GetCargoLabel(c.cargo)
      + " kind=" + c.kind + " shared_dest=" + ((("shared_dest" in c) && c.shared_dest) ? 1 : 0)
      + " " + detail);
}

function OpexRailSiteRepairCheckJoin(c, source)
{
  if (!("joinPlatform" in c) || c.joinPlatform == null || !("joinStationId" in c)) return false;
  local joinsB = ("joinEnd" in c) && c.joinEnd == "B";
  return source != joinsB;
}

/* Price only the actual platform command. The normal complete route quote
 * and cash/slot checks still run before any construction. */
function OpexRailSiteRepairPrice(p, paired)
{
  local anchor = paired ? OpexLongGoodsPairedPlatformAnchor(p, p.parallel) : p.anchor;
  if (anchor < 0 || !AIMap.IsValidTile(p.lead) || !AITile.IsBuildable(p.lead)) return null;
  if (paired && !OpexLongGoodsIsFlatBuildable(p.parallel.lead)) return null;
  local station = ("stationId" in p) ? p.stationId : AIStation.STATION_NEW;
  if (station != AIStation.STATION_NEW && !AIStation.IsValidStation(station)) return null;
  local cost = AIAccounting();
  local test = AITestMode();
  // One track per platform, plus the parallel platform when paired.
  if (!AIRail.BuildRailStation(anchor, p.direction, paired ? 2 : 1, p.length, station)) return null;
  return cost.GetCosts();
}

function OpexRailSiteRepairOverlaps(p, old)
{
  if (old == null) return false;
  for (local i = 0; i < p.length; i++) {
    local t = p.anchor + i * p.step;
    if (OpexRailPlanContainsTile(old, t) ||
        (("parallel" in old) && OpexRailPlanContainsTile(old.parallel, t))) return true;
  }
  return false;
}

function OpexRailSiteRepairTrySingle(c, anchor, axis, sign, length, coverage, source, joined, retired, newTerrain)
{
  local ux = axis == 0 ? 1 : 0, uy = axis == 0 ? 0 : 1;
  local last = OpexLongGoodsOffsetTile(anchor, ux * (length - 1), uy * (length - 1));
  local leadOffset = sign > 0 ? length : -1;
  local lead = OpexLongGoodsOffsetTile(anchor, ux * leadOffset, uy * leadOffset);
  if (last < 0 || lead < 0 || !AITile.IsBuildable(lead)) return null;
  local step = axis == 0 ? 1 : AIMap.GetMapSizeX();
  local p = {anchor = anchor, length = length, step = step, lead = lead,
      direction = axis == 0 ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE,
      station_exit = sign > 0 ? last : anchor};
  if (OpexRailSiteRepairOverlaps(p, retired)) return null;
  local slope = AITile.GetSlope(lead) != AITile.SLOPE_FLAT;
  for (local i = 0; i < length; i++) {
    local t = anchor + step * i;
    if (!AITile.IsBuildable(t)) return null;
    if (AITile.GetSlope(t) != AITile.SLOPE_FLAT) slope = true;
  }
  if (newTerrain && !slope) return null;
  /* le bout oppose a l'amorce ne prolonge rien a nous. */
  {
    local foreign = OpexForeignPlatformBack(anchor, length, p.direction, sign > 0);
    if (foreign != null) {
      if (DECISION_LOG) OpexDecide("FOREIGN_PLATFORM", "where=repair_site anchor=" + anchor
          + " src=" + c.src + " dst=" + c.dst + " back=" + foreign.back + " kind=" + foreign.kind);
      return null;
    }
  }
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")
      && OpexStationEncroachesRival(AIMap.GetTileX(anchor), AIMap.GetTileY(anchor),
          AIMap.GetTileX(last), AIMap.GetTileY(last), coverage)) return null;
  if (joined) {
    if (!AIStation.IsValidStation(c.joinStationId)
        || !AIRail.IsRailStationTile(c.joinPlatform.anchor)
        || AIStation.GetStationID(c.joinPlatform.anchor) != c.joinStationId
        || AITile.GetOwner(c.joinPlatform.anchor) != AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) return null;
    p.stationId <- c.joinStationId;
  } else {
    local production = source || c.kind == "pax";
    local value = OpexLongGoodsPlatformCargo(anchor, step, length, c.cargo, coverage, production);
    // NoAI reports acceptance in eighths for every station type.
    if (production ? value <= 0 : value < ROAD_ACCEPTANCE_FULL_UNIT) return null;
    p.cargoValue <- value;
  }
  local price = OpexRailSiteRepairPrice(p, false);
  if (price == null) return null;
  p.repairSitePriceGBP <- price;
  return p;
}

/* Sleeping one game tick preserves the loop indices and the other end on the
 * VM stack. Resume this very probe with a fresh slice, even during admission. */
function OpexRailSiteRepairYieldIfOverBudget(mark)
{
  if (OpexOpsMeasureEnd(mark) < LONG_GOODS_SLICE_OPS) return mark;
  AIController.Sleep(1);
  return OpexOpsMeasureBegin();
}

/* La ville desservie est celle du candidat, meme si la recherche
 * d'un quai joint sera recentree sur la gare existante. Pas de seconde plantation. */
function OpexRailSiteRepairTown(c, source)
{
  if (c.kind != "pax") return null;
  return OpexRailPassengerSiteServedTown(source ? c.src : c.dst, c.cargo);
}

/* Meme interface HasItem que la zone industrielle : pas de test de masque par ancre. */
function OpexRailSiteRepairInTown(anchor)
{
  return AITile.GetTownAuthority(anchor) == this.town;
}

function OpexRailSiteRepairTownAllows(c, source, p)
{
  local town = OpexRailSiteRepairTown(c, source);
  return town == null || (!OpexRailPassengerSiteRefuses(town) && AITile.GetTownAuthority(p.anchor) == town);
}

function OpexRailSiteRepairFindEnd(c, coverage, source, length, retired, newTerrain, work)
{
  local center = source ? c.src : c.dst;
  local industry = AIIndustry.GetIndustryID(center);
  local paired = OpexIsLongGoodsCandidate(c);
  local joined = OpexRailSiteRepairCheckJoin(c, source);
  if (source && AIIndustry.IsValidIndustry(industry)) {
    if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(industry, center, coverage)) return null;
  }
  local area = null;
  if (!joined && c.kind == "freight" && AIIndustry.IsValidIndustry(industry))
    area = source ? AITileList_IndustryProducing(industry, coverage)
                  : AITileList_IndustryAccepting(industry, coverage);
  else if (c.kind == "pax") {
    local town = OpexRailSiteRepairTown(c, source);
    if (town != null) {
      if (OpexRailPassengerSiteRefuses(town)) return null;
      area = {town = town, HasItem = OpexRailSiteRepairInTown};
    }
  }
  local windows = null;
  // A free platform can reach the centre from its far end plus train catchment.
  local radius = coverage + length - 1;
  if (joined) {
    if (!AIStation.IsValidStation(c.joinStationId)) return null;
    local box = OpexRailStationTileBox(c.joinStationId);
    if (box == null) return null;
    local spread = AIGameSettings.GetValue("station.station_spread");
    windows = [OpexRailStationSpreadWindow(box, spread, length, true),
               OpexRailStationSpreadWindow(box, spread, length, false)];
    center = c.joinPlatform.anchor;
    local cx = AIMap.GetTileX(center), cy = AIMap.GetTileY(center);
    radius = -1; // No rings when neither orientation fits.
    foreach (win in windows) {
      if (win.ax0 > win.ax1 || win.ay0 > win.ay1) continue;
      local maxDx = max(cx - win.ax0, win.ax1 - cx);
      local maxDy = max(cy - win.ay0, win.ay1 - cy);
      radius = max(radius, max(maxDx, maxDy));
    }
  }
  local mark = OpexOpsMeasureBegin();
  local stats = OpexLongGoodsInitSiteStats();
  // A square ring has four sides of 2*r anchors; the centre is a singleton.
  for (local r = 0; r <= radius; r++) {
    for (local k = 0; k < (r == 0 ? 1 : 8*r); k++) {
      // Same cooperative slice as the long-haul platform search; a probe is atomic.
      mark = OpexRailSiteRepairYieldIfOverBudget(mark);
      local side = r == 0 ? 0 : k / (2*r);
      local along = r == 0 ? 0 : k % (2*r) - r;
      local dx = side == 0 ? along : (side == 1 ? r : (side == 2 ? -along : -r));
      local dy = side == 0 ? -r : (side == 1 ? along : (side == 2 ? r : -along));
      local anchor = OpexLongGoodsOffsetTile(center, dx, dy);
      if (anchor < 0 || !AITile.IsBuildable(anchor) || (area != null && !area.HasItem(anchor))) continue;
      if (paired && !source && AITile.GetClosestTown(anchor) != c.dstTown) continue;
      foreach (axis in [0,1]) {
        if (joined && !OpexRailAnchorInSpreadWindow(windows[axis], AIMap.GetTileX(anchor), AIMap.GetTileY(anchor))) continue;
        local toward = OpexLongGoodsFunnelExitSign(anchor, length, axis, source ? c.dst : c.src);
        foreach (sign in [-toward, toward]) {
          mark = OpexRailSiteRepairYieldIfOverBudget(mark);
          work.tests++;
          local p = null;
          if (paired) {
            // Swap which lane is primary. The urban funnel only tries side +1
            // with the exit pointing towards the source.
            p = OpexLongGoodsProbePlatformSite(anchor, length, axis, sign, -1, c.cargo,
                coverage, source, industry, stats);
            if (p == null || OpexRailSiteRepairOverlaps(p, retired) || OpexRailSiteRepairOverlaps(p.parallel, retired)) continue;
            local price = OpexRailSiteRepairPrice(p, true);
            if (price == null) continue;
            p.repairSitePriceGBP <- price;
          } else {
            p = OpexRailSiteRepairTrySingle(c, anchor, axis, sign, length, coverage, source, joined, retired, newTerrain);
          }
          if (p != null) return p;
        }
      }
    }
  }
  return null;
}

function OpexRailSiteRepairOffer(catalog, c, reason, phase, old = null, failure = null)
{
  if (reason != "SITEA" && reason != "SITEB" && reason != "SITEAB" && reason != "STNFAIL") return null;
  local key = OpexRailSiteRepairKey(c);
  if (key in RAIL_SITE_REPAIR_CACHE) {
    if (RAIL_SITE_REPAIR_CACHE[key] == null) return null;
    // A paid route supplies better evidence than an unused admission hint.
    if (old == null) return RAIL_SITE_REPAIR_CACHE[key];
    delete RAIL_SITE_REPAIR_CACHE[key];
  }
  local mark = OpexOpsMeasureBegin();
  local paired = OpexIsLongGoodsCandidate(c);
  local joint = OpexRailSiteRepairCheckJoin(c, true) || OpexRailSiteRepairCheckJoin(c, false);
  local length = paired ? OpexRailPlatformLengthForWagons(c.wagons)
      : (joint ? c.joinPlatform.length : min(catalog.platformLength, c.platformLength));
  if (old != null) length = old.length;
  // Try the next shorter integer tile length within the builder minimum.
  else if (joint) length = max(OpexRailMinimumPlatformLength(), length - 1);
  local a = null, b = null, retiredA = null, retiredB = null;
  if (old != null) {
    retiredA = old.planA; retiredB = old.planB;
    // A station refused on the other end can be retained after rollback,
    // but it must still pass an independent, fresh engine command.
    if (failure != null) {
      if (failure == "B" && OpexRailSiteRepairTownAllows(c, true, old.planA)
          && OpexRailSiteRepairPrice(old.planA, paired) != null) a = old.planA;
      if (failure == "A" && OpexRailSiteRepairTownAllows(c, false, old.planB)
          && OpexRailSiteRepairPrice(old.planB, paired) != null) b = old.planB;
    }
  }
  local work = {tests = 0};
  local newTerrain = !paired && old == null && (!joint || length == c.joinPlatform.length);
  if (a == null) a = OpexRailSiteRepairFindEnd(c, catalog.railCoverage, true, length, retiredA,
      newTerrain && reason != "SITEB", work);
  if (a != null && b == null) b = OpexRailSiteRepairFindEnd(c, catalog.railCoverage, false, length, retiredB,
      newTerrain && reason != "SITEA", work);
  local ok = a != null && b != null;
  if (ok && paired) {
    local distance = AIMap.DistanceManhattan(OpexLongGoodsTariffTile(a), OpexLongGoodsTariffTile(b));
    ok = distance >= LONG_GOODS_DISTANCE_MIN && distance <= LONG_GOODS_DISTANCE_MAX;
  }
  local offer = ok ? {plansA = [a], plansB = [b], length = length, reason = "OK", siteRepairReason = reason,
      statsA = OpexLongGoodsInitSiteStats(), statsB = OpexLongGoodsInitSiteStats(), slopeRelaxed = 0, pending = false} : null;
  if (ok) RAIL_SITE_REPAIR_CACHE[key] <- offer;
  if (DECISION_LOG || (RAIL_BUILD_OPTIONS_MASK & 2) == 0) OpexRailSiteRepairLog(c, "quote", "reason=" + reason + " phase=" + phase + " length=" + length
      + " ok=" + (ok ? 1 : 0) + " candidates=" + work.tests
      + " a=" + (a == null ? -1 : a.anchor) + " b=" + (b == null ? -1 : b.anchor)
      + " price_a=" + (a == null ? -1 : OpexRailSiteRepairPrice(a, paired))
      + " price_b=" + (b == null ? -1 : OpexRailSiteRepairPrice(b, paired))
      + " ops=" + OpexOpsMeasureEnd(mark));
  return offer;
}

/* A positive admission is only a hint. Re-run the engine and cargo checks
 * when it is selected. For a strict join, verify the actual mother station. */
function OpexRailSiteRepairStillValid(catalog, c, p, source)
{
  if (!OpexRailSiteRepairTownAllows(c, source, p)) return false;
  local paired = OpexIsLongGoodsCandidate(c);
  if (OpexRailSiteRepairPrice(p, paired) == null) return false;
  if (OpexRailSiteRepairCheckJoin(c, source))
    return ("stationId" in p) && p.stationId == c.joinStationId
        && AIRail.IsRailStationTile(c.joinPlatform.anchor)
        && AIStation.GetStationID(c.joinPlatform.anchor) == p.stationId;
  if (("stationId" in p) && p.stationId != AIStation.STATION_NEW) {
    if (paired && ("hostAirportStationId" in p))
      return OpexLongGoodsJoinHostBounds(p.stationId, c.dstTown, c.cargo).reason == "OK";
    if (!source || !paired || p.stationId != c.goodsInputStation) return false;
  }
  local industry = AIIndustry.GetIndustryID(source ? c.src : c.dst);
  if (c.kind == "freight" && AIIndustry.IsValidIndustry(industry)
      && !OpexLongGoodsPlatformTouches(p, industry, source, catalog.railCoverage)) return false;
  local production = source || c.kind == "pax";
  local value = OpexLongGoodsPlatformCargo(p.anchor, p.step, p.length, c.cargo, catalog.railCoverage, production);
  return production ? value > 0 : value >= ROAD_ACCEPTANCE_FULL_UNIT;
}

function OpexRailSiteRepairValidate(catalog, c, offer)
{
  if (offer == null) return null;
  if ((!OpexIsLongGoodsCandidate(c) || offer.length == OpexRailPlatformLengthForWagons(c.wagons))
      && OpexRailSiteRepairStillValid(catalog, c, offer.plansA[0], true)
      && OpexRailSiteRepairStillValid(catalog, c, offer.plansB[0], false)) return offer;
  delete RAIL_SITE_REPAIR_CACHE[OpexRailSiteRepairKey(c)];
  OpexRailSiteRepairLog(c, "expired", "reason=" + offer.siteRepairReason);
  return null;
}

/* Only admission and fresh route preparation enter here. An exact-interface
 * refresh of an existing route always uses the ordinary platform planner. */
function OpexRailSiteRepairSites(catalog, c, phase)
{
  local key = OpexRailSiteRepairKey(c);
  if ((key in RAIL_SITE_REPAIR_CACHE) && RAIL_SITE_REPAIR_CACHE[key] != null && RAIL_SITE_REPAIR_CACHE[key].siteRepairReason == "STNFAIL") {
    local queued = OpexRailSiteRepairValidate(catalog, c, RAIL_SITE_REPAIR_CACHE[key]);
    if (queued != null) return queued;
  }
  local result = phase == "admission" ? OpexLongGoodsPlatformPlans(catalog, c, phase)
                                     : OpexRailPlatformPlans(catalog, c);
  if (result.reason != "SITEA" && result.reason != "SITEB" && result.reason != "SITEAB") return result;
  local offer = OpexRailSiteRepairValidate(catalog, c, OpexRailSiteRepairOffer(catalog, c, result.reason, phase));
  return offer == null ? result : offer;
}

function OpexRailSiteRepairApply(c, plan, offer)
{
  plan.siteRepairReason <- offer.siteRepairReason;
  RAIL_SITE_REPAIR_CACHE[OpexRailSiteRepairKey(c)] = null;
  OpexRailSiteRepairLog(c, "search", "reason=" + offer.siteRepairReason + " a=" + plan.plansA[0].anchor
      + " b=" + plan.plansB[0].anchor + " length=" + plan.length);
}

function OpexRailSiteRepairAfterExec(catalog, c, plan, result)
{
  if ("siteRepairReason" in plan) {
    if (result.ok) result.railSiteRepaired <- true;
    OpexRailSiteRepairLog(c, result.ok ? "built" : "failed", "reason=" + plan.siteRepairReason
        + " outcome=" + result.reason + " iters=" + result.iterations + " ops=" + result.opcodes
        + " paid=" + result.actualCost + " station_a=" + (result.ok ? AIStation.GetStationID(result.stationA) : -1)
        + " station_b=" + (result.ok ? AIStation.GetStationID(result.stationB) : -1));
  } else if (result.reason == "STNFAIL" || (result.reason == "REPLAN_GEOM"
      && ("quoteFailure" in result) && result.quoteFailure.reason == "STNFAIL")) {
    local failed = ("failedStationEnd" in result) ? result.failedStationEnd : null;
    if (("quoteFailure" in result) && ("tile" in result.quoteFailure)) {
      local tile = result.quoteFailure.tile;
      if (OpexRailPlanContainsTile(plan.planA, tile)) failed = "A";
      else if (OpexRailPlanContainsTile(plan.planB, tile)) failed = "B";
    }
    // Original executor has already rolled back before this point. A valid
    // offer uses the scheduler's existing fresh-plan path, not a nested A*.
    local mark = OpexOpsMeasureBegin();
    local offer = OpexRailSiteRepairOffer(catalog, c, "STNFAIL", "execute", plan, failed);
    result.opcodes += OpexOpsMeasureEnd(mark);
    if (offer != null) result.reason = "REPLAN_GEOM";
  }
  return result;
}

function OpexExecuteRailPlanSiteRepair(catalog, budget, c, plan)
{
  return OpexRailSiteRepairAfterExec(catalog, c, plan, OpexExecuteRailPlanBeforeSiteRepair(catalog, budget, c, plan));
}

function OpexRealizationAccumulateLineSiteRepair(line, year, profit, count, sums)
{
  RAIL_SITE_REPAIR_DIRECT_REPORT(line, year, profit, count, sums);
  if (!DECISION_LOG || !("railSiteRepaired" in line) || !line.railSiteRepaired) return;
  // Report the last closed year and convert the profit/revenue fraction to percent.
  OpexDecide("RAIL_SITE_REPAIR", "stage=profit line=" + line.lineId + " src=" + line.originA
      + " dst=" + line.originB + " cargo=" + AICargo.GetCargoLabel(line.cargo)
      + " year=" + (year - 1) + " trains=" + count + " profit=" + profit
      + " implied_revenue=" + line.lastRevenue + " margin_pct="
      + (line.lastRevenue > 0 ? (100.0 * profit / line.lastRevenue).tostring() : "unknown"));
}

function OpexRailSiteRepairInstall()
{
  ::OpexRealizationAccumulateLine = DECISION_LOG ? OpexRealizationAccumulateLineSiteRepair : RAIL_SITE_REPAIR_DIRECT_REPORT;
  ::OpexExecuteRailPlan = OpexExecuteRailPlanSiteRepair;
}
RAIL_SITE_BIND = OpexRailSiteRepairInstall;
