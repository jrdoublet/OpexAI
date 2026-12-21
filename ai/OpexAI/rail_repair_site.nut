// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Per directed market: absent until quoted, an offer until applied to a fresh
 * route, then null (retry spent). This registry is transient, outside Save(). */
EB6_SITES <- {};
EB6_REPORT_ORIGINAL <- OpexC70C82AccumulateLine;
EB6_EXEC_ORIGINAL <- OpexExecuteRailPlan;
EB6_GOODS_EXEC_ORIGINAL <- OpexV190ExecuteRailPlan;

function OpexEB6Key(c)
{
  return c.kind + "|" + c.cargo + "|" + c.src + "|" + c.dst;
}

function OpexEB6Trace(c, stage, detail)
{
  if (DECISION_LOG) OpexDecide("RAIL_SITE_REPAIR", "stage=" + stage
      + " src=" + c.src + " dst=" + c.dst + " cargo=" + AICargo.GetCargoLabel(c.cargo)
      + " kind=" + c.kind + " shared_dest=" + ((("shared_dest" in c) && c.shared_dest) ? 1 : 0)
      + " " + detail);
}

function OpexEB6Join(c, source)
{
  if (!("joinPlatform" in c) || c.joinPlatform == null || !("joinStationId" in c)) return false;
  local joinsB = ("joinEnd" in c) && c.joinEnd == "B";
  return source != joinsB;
}

/* Price only the actual platform command. The normal complete route quote
 * and cash/slot checks still run before any construction. */
function OpexEB6Price(p, paired)
{
  local anchor = paired ? OpexV233LStationPair(p, p.parallel) : p.anchor;
  if (anchor < 0 || !AIMap.IsValidTile(p.lead) || !AITile.IsBuildable(p.lead)) return null;
  if (paired && !OpexV233LFlat(p.parallel.lead)) return null;
  local station = ("stationId" in p) ? p.stationId : AIStation.STATION_NEW;
  if (station != AIStation.STATION_NEW && !AIStation.IsValidStation(station)) return null;
  local cost = AIAccounting();
  local test = AITestMode();
  // One track per platform, plus the parallel platform when paired.
  if (!AIRail.BuildRailStation(anchor, p.direction, paired ? 2 : 1, p.length, station)) return null;
  return cost.GetCosts();
}

function OpexEB6Overlaps(p, old)
{
  if (old == null) return false;
  for (local i = 0; i < p.length; i++) {
    local t = p.anchor + i * p.step;
    if (OpexRailPlanContainsTile(old, t) ||
        (("parallel" in old) && OpexRailPlanContainsTile(old.parallel, t))) return true;
  }
  return false;
}

function OpexEB6Single(c, anchor, axis, sign, length, coverage, source, joined, retired, newTerrain)
{
  local ux = axis == 0 ? 1 : 0, uy = axis == 0 ? 0 : 1;
  local last = OpexV233LOffset(anchor, ux * (length - 1), uy * (length - 1));
  local leadOffset = sign > 0 ? length : -1;
  local lead = OpexV233LOffset(anchor, ux * leadOffset, uy * leadOffset);
  if (last < 0 || lead < 0 || !AITile.IsBuildable(lead)) return null;
  local step = axis == 0 ? 1 : AIMap.GetMapSizeX();
  local p = {anchor = anchor, length = length, step = step, lead = lead,
      direction = axis == 0 ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE,
      station_exit = sign > 0 ? last : anchor};
  if (OpexEB6Overlaps(p, retired)) return null;
  local slope = AITile.GetSlope(lead) != AITile.SLOPE_FLAT;
  for (local i = 0; i < length; i++) {
    local t = anchor + step * i;
    if (!AITile.IsBuildable(t)) return null;
    if (AITile.GetSlope(t) != AITile.SLOPE_FLAT) slope = true;
  }
  if (newTerrain && !slope) return null;
  /* v233l_foreign_platform bit 2 : le bout oppose a l'amorce ne prolonge rien a nous. */
  {
    local foreign = OpexForeignPlatformBack(anchor, length, p.direction, sign > 0);
    if (foreign != null) {
      if (DECISION_LOG) OpexDecide("FOREIGN_PLATFORM", "where=eb6 anchor=" + anchor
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
    local value = OpexV233LCargoValue(anchor, step, length, c.cargo, coverage, production);
    // NoAI reports acceptance in eighths for every station type.
    if (production ? value <= 0 : value < ROAD_ACCEPTANCE_FULL_UNIT) return null;
    p.cargoValue <- value;
  }
  local price = OpexEB6Price(p, false);
  if (price == null) return null;
  p.eb6Price <- price;
  return p;
}

/* Sleeping one game tick preserves the loop indices and the other end on the
 * VM stack. Resume this very probe with a fresh slice, even during admission. */
function OpexEB6ContinueSlice(mark)
{
  if (OpexOpsMeasureEnd(mark) < V233L_SLICE_OPS) return mark;
  AIController.Sleep(1);
  return OpexOpsMeasureBegin();
}

/* La ville desservie est celle du candidat, meme si la recherche
 * d'un quai joint sera recentree sur la gare existante. Pas de seconde plantation. */
function OpexEB6Town(c, source)
{
  if (c.kind != "pax") return null;
  return OpexRpsServedTown(source ? c.src : c.dst, c.cargo);
}

/* Meme interface HasItem que la zone industrielle : pas de test de masque par ancre. */
function OpexEB6InTown(anchor)
{
  return AITile.GetTownAuthority(anchor) == this.town;
}

function OpexEB6TownAllows(c, source, p)
{
  local town = OpexEB6Town(c, source);
  return town == null || (!OpexRpsRefuses(town) && AITile.GetTownAuthority(p.anchor) == town);
}

function OpexEB6End(c, coverage, source, length, retired, newTerrain, work)
{
  local center = source ? c.src : c.dst;
  local industry = AIIndustry.GetIndustryID(center);
  local paired = OpexV233LIs(c);
  local joined = OpexEB6Join(c, source);
  if (source && AIIndustry.IsValidIndustry(industry)) {
    if (OPEX_LEVEL_LIMITS && OpexIndustryPrimaryRivalServed(industry, center, coverage)) return null;
  }
  local area = null;
  if (!joined && c.kind == "freight" && AIIndustry.IsValidIndustry(industry))
    area = source ? AITileList_IndustryProducing(industry, coverage)
                  : AITileList_IndustryAccepting(industry, coverage);
  else if (c.kind == "pax") {
    local town = OpexEB6Town(c, source);
    if (town != null) {
      if (OpexRpsRefuses(town)) return null;
      area = {town = town, HasItem = OpexEB6InTown};
    }
  }
  local windows = null;
  // A free platform can reach the centre from its far end plus train catchment.
  local radius = coverage + length - 1;
  if (joined) {
    if (!AIStation.IsValidStation(c.joinStationId)) return null;
    local box = OpexV264StationRailBox(c.joinStationId);
    if (box == null) return null;
    local spread = AIGameSettings.GetValue("station.station_spread");
    windows = [OpexV264SpreadWindow(box, spread, length, true),
               OpexV264SpreadWindow(box, spread, length, false)];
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
  local stats = OpexV233LSiteStats();
  // A square ring has four sides of 2*r anchors; the centre is a singleton.
  for (local r = 0; r <= radius; r++) {
    for (local k = 0; k < (r == 0 ? 1 : 8*r); k++) {
      // Same cooperative slice as the V233L platform search; a probe is atomic.
      mark = OpexEB6ContinueSlice(mark);
      local side = r == 0 ? 0 : k / (2*r);
      local along = r == 0 ? 0 : k % (2*r) - r;
      local dx = side == 0 ? along : (side == 1 ? r : (side == 2 ? -along : -r));
      local dy = side == 0 ? -r : (side == 1 ? along : (side == 2 ? r : -along));
      local anchor = OpexV233LOffset(center, dx, dy);
      if (anchor < 0 || !AITile.IsBuildable(anchor) || (area != null && !area.HasItem(anchor))) continue;
      if (paired && !source && AITile.GetClosestTown(anchor) != c.dstTown) continue;
      foreach (axis in [0,1]) {
        if (joined && !OpexV264AnchorInWindow(windows[axis], AIMap.GetTileX(anchor), AIMap.GetTileY(anchor))) continue;
        local toward = OpexV233LFunnelSign(anchor, length, axis, source ? c.dst : c.src);
        foreach (sign in [-toward, toward]) {
          mark = OpexEB6ContinueSlice(mark);
          work.tests++;
          local p = null;
          if (paired) {
            // Swap which lane is primary. The urban funnel only tries side +1
            // with the exit pointing towards the source.
            p = OpexV233LSiteProbe(anchor, length, axis, sign, -1, c.cargo,
                coverage, source, industry, stats);
            if (p == null || OpexEB6Overlaps(p, retired) || OpexEB6Overlaps(p.parallel, retired)) continue;
            local price = OpexEB6Price(p, true);
            if (price == null) continue;
            p.eb6Price <- price;
          } else {
            p = OpexEB6Single(c, anchor, axis, sign, length, coverage, source, joined, retired, newTerrain);
          }
          if (p != null) return p;
        }
      }
    }
  }
  return null;
}

function OpexEB6Offer(catalog, c, reason, phase, old = null, failure = null)
{
  if (reason != "SITEA" && reason != "SITEB" && reason != "SITEAB" && reason != "STNFAIL") return null;
  local key = OpexEB6Key(c);
  if (key in EB6_SITES) {
    if (EB6_SITES[key] == null) return null;
    // A paid route supplies better evidence than an unused admission hint.
    if (old == null) return EB6_SITES[key];
    delete EB6_SITES[key];
  }
  local mark = OpexOpsMeasureBegin();
  local paired = OpexV233LIs(c);
  local joint = OpexEB6Join(c, true) || OpexEB6Join(c, false);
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
      if (failure == "B" && OpexEB6TownAllows(c, true, old.planA)
          && OpexEB6Price(old.planA, paired) != null) a = old.planA;
      if (failure == "A" && OpexEB6TownAllows(c, false, old.planB)
          && OpexEB6Price(old.planB, paired) != null) b = old.planB;
    }
  }
  local work = {tests = 0};
  local newTerrain = !paired && old == null && (!joint || length == c.joinPlatform.length);
  if (a == null) a = OpexEB6End(c, catalog.railCoverage, true, length, retiredA,
      newTerrain && reason != "SITEB", work);
  if (a != null && b == null) b = OpexEB6End(c, catalog.railCoverage, false, length, retiredB,
      newTerrain && reason != "SITEA", work);
  local ok = a != null && b != null;
  if (ok && paired) {
    local distance = AIMap.DistanceManhattan(OpexV233LTariffTile(a), OpexV233LTariffTile(b));
    ok = distance >= V233L_DISTANCE_MIN && distance <= V233L_DISTANCE_MAX;
  }
  local offer = ok ? {plansA = [a], plansB = [b], length = length, reason = "OK", eb6Reason = reason,
      statsA = OpexV233LSiteStats(), statsB = OpexV233LSiteStats(), slopeRelaxed = 0, pending = false} : null;
  if (ok) EB6_SITES[key] <- offer;
  OpexEB6Trace(c, "quote", "reason=" + reason + " phase=" + phase + " length=" + length
      + " ok=" + (ok ? 1 : 0) + " candidates=" + work.tests
      + " a=" + (a == null ? -1 : a.anchor) + " b=" + (b == null ? -1 : b.anchor)
      + " price_a=" + (a == null ? -1 : OpexEB6Price(a, paired))
      + " price_b=" + (b == null ? -1 : OpexEB6Price(b, paired))
      + " ops=" + OpexOpsMeasureEnd(mark));
  return offer;
}

/* A positive admission is only a hint. Re-run the engine and cargo checks
 * when it is selected. For a strict join, verify the actual mother station. */
function OpexEB6StillValid(catalog, c, p, source)
{
  if (!OpexEB6TownAllows(c, source, p)) return false;
  local paired = OpexV233LIs(c);
  if (OpexEB6Price(p, paired) == null) return false;
  if (OpexEB6Join(c, source))
    return ("stationId" in p) && p.stationId == c.joinStationId
        && AIRail.IsRailStationTile(c.joinPlatform.anchor)
        && AIStation.GetStationID(c.joinPlatform.anchor) == p.stationId;
  if (("stationId" in p) && p.stationId != AIStation.STATION_NEW) {
    if (paired && ("v233Airport" in p))
      return OpexV233LJoinHost(p.stationId, c.dstTown, c.cargo).reason == "OK";
    if (!source || !paired || p.stationId != c.v233InputStation) return false;
  }
  local industry = AIIndustry.GetIndustryID(source ? c.src : c.dst);
  if (c.kind == "freight" && AIIndustry.IsValidIndustry(industry)
      && !OpexV233LTouches(p, industry, source, catalog.railCoverage)) return false;
  local production = source || c.kind == "pax";
  local value = OpexV233LCargoValue(p.anchor, p.step, p.length, c.cargo, catalog.railCoverage, production);
  return production ? value > 0 : value >= ROAD_ACCEPTANCE_FULL_UNIT;
}

function OpexEB6ValidateOffer(catalog, c, offer)
{
  if (offer == null) return null;
  if ((!OpexV233LIs(c) || offer.length == OpexRailPlatformLengthForWagons(c.wagons))
      && OpexEB6StillValid(catalog, c, offer.plansA[0], true)
      && OpexEB6StillValid(catalog, c, offer.plansB[0], false)) return offer;
  delete EB6_SITES[OpexEB6Key(c)];
  OpexEB6Trace(c, "expired", "reason=" + offer.eb6Reason);
  return null;
}

/* Only admission and fresh route preparation enter here. An exact-interface
 * refresh of an existing route always uses the ordinary platform planner. */
function OpexEB6Sites(catalog, c, phase)
{
  local key = OpexEB6Key(c);
  if ((key in EB6_SITES) && EB6_SITES[key] != null && EB6_SITES[key].eb6Reason == "STNFAIL") {
    local queued = OpexEB6ValidateOffer(catalog, c, EB6_SITES[key]);
    if (queued != null) return queued;
  }
  local result = phase == "admission" ? OpexV233LPlatformPlans(catalog, c, phase)
                                     : OpexRailPlatformPlans(catalog, c);
  if (result.reason != "SITEA" && result.reason != "SITEB" && result.reason != "SITEAB") return result;
  local offer = OpexEB6ValidateOffer(catalog, c, OpexEB6Offer(catalog, c, result.reason, phase));
  return offer == null ? result : offer;
}

function OpexEB6Apply(c, plan, offer)
{
  plan.eb6Reason <- offer.eb6Reason;
  EB6_SITES[OpexEB6Key(c)] = null;
  OpexEB6Trace(c, "search", "reason=" + offer.eb6Reason + " a=" + plan.plansA[0].anchor
      + " b=" + plan.plansB[0].anchor + " length=" + plan.length);
}

function OpexEB6AfterExecution(catalog, c, plan, result)
{
  if ("eb6Reason" in plan) {
    if (result.ok) result.eb6Repaired <- true;
    OpexEB6Trace(c, result.ok ? "built" : "failed", "reason=" + plan.eb6Reason
        + " outcome=" + result.reason + " iters=" + result.iterations + " ops=" + result.opcodes
        + " paid=" + result.actualCost + " station_a=" + (result.ok ? AIStation.GetStationID(result.stationA) : -1)
        + " station_b=" + (result.ok ? AIStation.GetStationID(result.stationB) : -1));
  } else if (result.reason == "STNFAIL" || (result.reason == "REPLAN_GEOM"
      && ("quoteFailure" in result) && result.quoteFailure.reason == "STNFAIL")) {
    local failed = ("eb6FailedEnd" in result) ? result.eb6FailedEnd : null;
    if (("quoteFailure" in result) && ("tile" in result.quoteFailure)) {
      local tile = result.quoteFailure.tile;
      if (OpexRailPlanContainsTile(plan.planA, tile)) failed = "A";
      else if (OpexRailPlanContainsTile(plan.planB, tile)) failed = "B";
    }
    // Original executor has already rolled back before this point. A valid
    // offer uses the scheduler's existing fresh-plan path, not a nested A*.
    local mark = OpexOpsMeasureBegin();
    local offer = OpexEB6Offer(catalog, c, "STNFAIL", "execute", plan, failed);
    result.opcodes += OpexOpsMeasureEnd(mark);
    if (offer != null) result.reason = "REPLAN_GEOM";
  }
  return result;
}

function OpexEB6Exec(catalog, budget, c, plan)
{
  return OpexEB6AfterExecution(catalog, c, plan, EB6_EXEC_ORIGINAL(catalog, budget, c, plan));
}

function OpexEB6GoodsExec(catalog, budget, c, plan)
{
  return OpexEB6AfterExecution(catalog, c, plan, EB6_GOODS_EXEC_ORIGINAL(catalog, budget, c, plan));
}

function OpexEB6Annual(line, year, profit, count, sums)
{
  EB6_REPORT_ORIGINAL(line, year, profit, count, sums);
  if (!DECISION_LOG || !("eb6Repaired" in line) || !line.eb6Repaired) return;
  // Report the last closed year and convert the profit/revenue fraction to percent.
  OpexDecide("RAIL_SITE_REPAIR", "stage=profit line=" + line.lineId + " src=" + line.originA
      + " dst=" + line.originB + " cargo=" + AICargo.GetCargoLabel(line.cargo)
      + " year=" + (year - 1) + " trains=" + count + " profit=" + profit
      + " implied_revenue=" + line.lastRevenue + " margin_pct="
      + (line.lastRevenue > 0 ? (100.0 * profit / line.lastRevenue).tostring() : "unknown"));
}

function OpexEB6Bind()
{
  ::OpexC70C82AccumulateLine = DECISION_LOG ? OpexEB6Annual : EB6_REPORT_ORIGINAL;
  ::OpexExecuteRailPlan = OpexEB6Exec;
  ::OpexV190ExecuteRailPlan = OpexEB6GoodsExec;
}
RAIL_SITE_BIND = OpexEB6Bind;
