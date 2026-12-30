// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* FEEDERS-VILLES: observations are deliberately cold after load. No
 * nominal capacity, partial trip or stale observation admits a feeder. */
/* The repeated 4000-opcode floor is a historical scheduling heuristic,
 * not a measured bound on an indivisible step.
 * Monthly capacity conversions below approximate a month as 30 days;
 * GetLastMonthProduction actually covers a calendar month. */
OPEX_CITY_FEEDER_OBS_DAY <- -1;
OPEX_CITY_FEEDER_MONTH <- -1;
OPEX_CITY_FEEDER_SEEN_MONTH <- -1;
OPEX_CITY_FEEDER_OPS_DEFER_MONTH <- -1;
OPEX_CITY_FEEDER_SERVICE <- {};
OPEX_CITY_FEEDER_PRIORITY_ACTIVE <- false;
/* Resumable town scan (cursor of OpexCityFeederScanStep). Not saved: a
 * loaded game simply starts a new scan at its next monthly attempt. */
OPEX_CITY_FEEDER_SCAN <- null;
OPEX_CITY_FEEDER_STERILE <- {};

function OpexCityFeederEnabled()
{
  return MODE_ROAD && ROAD_BUILD_ENABLED
      && (MODE_AIR || MODE_RAIL);
}

/* Preserve one month's operating outgoings, using the last completed
 * quarter and the current fleet's annual running costs for cold starts.
 * The ordinary portfolio already has first call on the refleet pass.
 * Never draw a new loan for a feeder. */
function OpexCityFeederCashReserve(engine)
{
  local annual = AIEngine.GetRunningCost(engine);
  foreach (v, ignored in AIVehicleList())
    if (AIVehicle.IsValidVehicle(v)) annual += max(0, AIVehicle.GetRunningCost(v));
  local expenses = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1);
  local monthly = expenses < 0 ? (-expenses + 2) / 3 : 0;
  return max(monthly, (annual + 11) / 12);
}

/* The feeder is an ordinary portfolio project: it may spend only the cash
 * left once every live project RANKED ABOVE IT (higher fundScore, same
 * formula as the selection) has its full quote. A project ranked below it
 * reserves nothing. score == null is the most favourable rank (a lower
 * bound used only to spare a scan). The quotes are refreshed on each call. */
function OpexCityFeederOrdinaryPriority(owner, completing = false, score = null)
{
  if (score == null) return 0;
  /* Unknown priority is not zero priority: a reentrant call reserves all
   * cash. The evaluation itself may suspend and resume on the same stack, so
   * a low opcode budget no longer turns an unevaluated priority into a
   * refusal that closes the month (r43). */
  if (owner == null || OPEX_CITY_FEEDER_PRIORITY_ACTIVE) return OpexAvailableCapital();
  // Recompute actual commitments rather than inventing a cash reservation from opcodes.
  OPEX_CITY_FEEDER_PRIORITY_ACTIVE = true;
  local need = 0;
  try { need = OpexCityFeederPriorityCapitalImpl(owner, score); }
  catch (err) {
    OPEX_CITY_FEEDER_PRIORITY_ACTIVE = false;
    throw err;
  }
  OPEX_CITY_FEEDER_PRIORITY_ACTIVE = false;
  return need;
}

/* The selection fits a fleet purchase to the current budget on a reduced
 * copy; the complete demand stays in the pool under the same stable key.
 * Read the full quote there rather than tagging projects in the selector. */
function OpexCityFeederFullQuote(projects, project)
{
  local cost = OpexProjectFinanceCapital(project);
  if (project.mode != "fleet" || !("candidateGroups" in projects)
      || projects.candidateGroups == null) return cost;
  local key = OpexProjectKeyFor(project);
  if (!(key in projects.candidateGroups)) return cost;
  foreach (full in projects.candidateGroups[key]) {
    if (full == null) continue;
    local quote = OpexProjectFinanceCapital(full);
    if (quote > cost) cost = quote;
  }
  return cost;
}

/* Remaining capital committed to in-flight builds (not yet debited from
 * GetBankBalance). This ensures a feeder never spends
 * capital already engaged by a pending rail search, upgrade or expansion. */
function OpexRailServiceRatingEngagedDirect(owner)
{
  if (owner == null) return 0;
  local engaged = 0;
  if (("_railSearch" in owner) && owner._railSearch != null) {
    local rs = owner._railSearch;
    local kind = ("kind" in rs) ? rs.kind : "";
    if (kind == "primary" && !(("isStockSearch" in rs) && rs.isStockSearch)
        && ("candidate" in rs) && rs.candidate != null
        && ("capital" in rs.candidate) && rs.candidate.capital > 0) {
      engaged += rs.candidate.capital;
    } else if (kind == "upgrade" && ("line" in rs) && rs.line != null
        && ("_catalog" in owner) && owner._catalog != null) {
      local line = rs.line;
      local cat = owner._catalog;
      if (("cargo" in line) && ("distance" in line) && ("platformLength" in line)
          && ("costTrackPerTile" in cat) && ("costStation" in cat)) {
        local wagon = ("wagonByCargo" in cat) && (line.cargo in cat.wagonByCargo)
            ? cat.wagonByCargo[line.cargo] : null;
        local depotCost = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_DEPOT);
        local trackCost = line.distance * cat.costTrackPerTile
            + 2 * line.platformLength * cat.costStation + depotCost;
        local trainCost = (wagon != null && ("loco" in line) && line.loco != null
            && ("price" in line.loco) && ("wagons" in line))
            ? (line.loco.price + line.wagons * wagon.price + OpexRailSecondaryWagonsPrice(cat, line))
            : 0;
        local upgNeed = trackCost + trainCost;
        if (upgNeed > 0) engaged += upgNeed;
      }
    }
  }
  if (("_railExpansion" in owner) && owner._railExpansion != null) {
    local ex = owner._railExpansion;
    if (("phase" in ex) && ex.phase != "resume"
        && ("wagonId" in ex) && ex.wagonId >= 0) {
      local delta = (("newWagons" in ex) && ("oldWagons" in ex) && ex.newWagons > ex.oldWagons)
          ? (ex.newWagons - ex.oldWagons) : 1;
      local price = AIEngine.GetPrice(ex.wagonId);
      if (price > 0) engaged += delta * price;
    }
  }
  if (("_railLongV2Pending" in owner) && owner._railLongV2Pending != null) {
    local lv2 = owner._railLongV2Pending;
    if (("quotedCost" in lv2) && lv2.quotedCost > 0) engaged += lv2.quotedCost;
  }
  if (("_trainGrowthState" in owner) && owner._trainGrowthState != null
      && ("pending" in owner._trainGrowthState) && owner._trainGrowthState.pending != null) {
    local p = owner._trainGrowthState.pending;
    if (("phase" in p) && (p.phase == "approach" || p.phase == "depot")
        && ("engine" in p) && p.engine >= 0
        && ("wagon" in p) && p.wagon >= 0 && ("wagons" in p)) {
      local wPrice = AIEngine.GetPrice(p.wagon);
      if (("add" in p) && p.add) {
        local ePrice = AIEngine.GetPrice(p.engine);
        if (ePrice > 0) engaged += ePrice;
        if (wPrice > 0 && p.wagons > 0) engaged += p.wagons * wPrice;
      } else if (("oldWagons" in p) && p.wagons > p.oldWagons && wPrice > 0) {
        engaged += (p.wagons - p.oldWagons) * wPrice;
      }
    }
  }
  return engaged;
}

/* One live project ranked above the feeder: keep its full quote, once per
 * stable key (the selected copy and its pool entry are the same demand). */
function OpexCityFeederRankAhead(owner, project, score, kDec, ahead)
{
  if (project == null || !("profitAnnual" in project) || project.profitAnnual <= 0) return;
  if (!OpexModeVehicleRoom(project.mode, OpexTensionProjectVehicleCount(project))) return;
  if (project.mode == "air" && !OpexAirBatchPlanStillLive(project.payload, owner._lines)) return;
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && project.mode != "air") return;
  local abandoned = ("_abandonedPairs" in owner) ? owner._abandonedPairs : null;
  if (OpexCandidateIsAbandoned(project, abandoned)) return;
  if ((project.mode == "rail" || project.mode == "road")
      && !OpexCandidateStillValid(project, owner._lines, abandoned)) return;
  if (("_railSearch" in owner) && owner._railSearch != null
      && ("kind" in owner._railSearch) && owner._railSearch.kind == "primary"
      && !(("isStockSearch" in owner._railSearch) && owner._railSearch.isStockSearch)
      && ("candidate" in owner._railSearch) && owner._railSearch.candidate != null
      && ("payload" in project) && project.payload != null) {
    local engagedCand = owner._railSearch.candidate;
    if (project.payload == engagedCand
        || (project.mode == "rail"
            && OpexAbandonedPairKey(project.payload) == OpexAbandonedPairKey(engagedCand)))
      return;
  }
  /* The selection's own score: its fundScore when it was ranked, else the
   * same profit / max(K_dec, finance capital) quotient. */
  local rank = OpexSelectRejectScore(project, kDec);
  if (rank <= score) return;
  local cost = OpexCityFeederFullQuote(owner._projects, project);
  if (cost <= 0) return;
  local key = OpexProjectKeyFor(project);
  if (!(key in ahead)) ahead.rawset(key, { cost = cost, rank = rank, mode = project.mode });
  else {
    if (ahead[key].cost < cost) ahead[key].cost = cost;
    if (ahead[key].rank < rank) ahead[key].rank = rank;
  }
}

function OpexCityFeederPriorityCapitalImpl(owner, score)
{
  OpexEnsureSelection(owner);
  if (owner._projects == null) return OpexAvailableCapital();
  local kDec = OpexGetCachedDiscountFactor();
  local ahead = {};
  local best = ("best" in owner._projects) && owner._projects.best != null
      ? owner._projects.best : [];
  // Same object only. A fitted copy with the same key can carry another quote.
  local checked = {};
  foreach (project in best) {
    OpexCityFeederRankAhead(owner, project, score, kDec, ahead);
    if (project != null) checked.rawset(project, true);
  }
  /* A live but temporarily unfunded project still ranks: its quote is kept
   * if, and only if, it scores above the feeder. */
  if ("candidateGroups" in owner._projects && owner._projects.candidateGroups != null)
    foreach (key, group in owner._projects.candidateGroups)
      foreach (project in group) if (!(project in checked)) OpexCityFeederRankAhead(owner, project, score, kDec, ahead);
  /* The selection's own greedy walk (OpexProjectSelectAffordable skips a
   * project whose quote exceeds the budget and goes on): best score first,
   * a project ranked above the feeder reserves its quote only if it still
   * fits the cash left by those above it. */
  local order = [];
  foreach (key, entry in ahead) order.append(entry);
  order.sort(function(a, b) { return a.rank < b.rank ? 1 : (a.rank > b.rank ? -1 : 0); });
  local cash = OpexAvailableCapital();
  local need = OpexCityFeederEngagedCapital(owner);
  local count = 0, skipped = 0, capped = 0;
  // Le quota desactive rend null. Seul un devis financable consomme une ouverture.
  local slots = (SCALE_FIX & 2048) && MODE_AIR && order.len() > 0
      ? OpexAirLineQuota(owner._lines, AIDate.GetYear(AIDate.GetCurrentDate()), true) : null;
  foreach (entry in order) {
    if (need + entry.cost > cash) { skipped++; continue; }
    if (slots != null && entry.mode == "air") {
      if (slots == 0) { capped++; continue; }
      slots--;
    }
    need += entry.cost;
    count++;
  }
  if (DECISION_LOG) OpexDecide("CITY_FEEDER_PRIORITY", "stage=ranked score=" + score
      + " ahead=" + count + " skipped=" + skipped + " need=" + need + " kdec=" + kDec
      + " cash=" + cash + " capped=" + capped);
  return need;
}

/* A quote is admitted only from disposable cash, with the same check at
 * construction boundaries and before vehicle acquisition. */
function OpexCityFeederCanSpend(owner, engine, quote, completing = false, score = null)
{
  local priority = OpexCityFeederPriorityCapital(owner, completing, score);
  local cash = OpexAvailableCapital();
  /* The operating reserve walks the whole fleet: do not pay for it when
   * the priority quote alone already refuses (-1 = not evaluated). */
  local operating = (quote >= 0 && cash >= priority + quote)
      ? OpexCityFeederCashReserve(engine) : -1;
  if (DECISION_LOG) OpexDecide("CITY_FEEDER_PRIORITY", "cash=" + cash
      + " priority=" + priority + " operating=" + operating + " quote=" + quote
      + " score=" + score);
  return operating >= 0 && cash >= priority + operating + quote;
}

/* fundScore of a feeder purchase, with the selection's formula:
 * marginal annual profit * 1000 / max(K_dec, quote). The marginal profit
 * is the payment of the passengers it adds to the parent (its free seats
 * are already paid for: no cost is charged for them), less the vehicle's
 * running cost and straight-line depreciation over the engine lifetime.
 * Travel times use the candidates' OpexDaysPerTile (raw road/rail speed,
 * plane speed divided by the plane_speed setting); the payment is the
 * game's own AICargo.GetCargoIncome for source -> far end of the parent,
 * over the bus leg plus the parent leg. live/cycleDays describe an
 * existing feeder: only demand its live buses do not carry is marginal.
 * With bit 1 of speed_units_fix set, the parent aircraft uses its API speed directly.
 * The source order is full load: a passenger boarding a bus that fills at
 * the admitted flow waits on average half the fill time, capacity / (2 *
 * monthly) months, and that wait counts in the payment delay. */
function OpexCityFeederOrdinaryScore(owner, plan, engine, quote, live = 0, cycleDays = 0)
{
  plan.fundScore <- 0.0;
  plan.marginalProfit <- 0;
  plan.scoreEngine <- engine;
  plan.scoreQuote <- quote;
  plan.scoreLive <- live;
  plan.scoreCycle <- cycleDays;
  local hub = AIStation.GetStationID(plan.airportTile);
  local route = AIStation.IsValidStation(hub)
      ? OpexCityFeederParent(owner._lines, plan.parentId, hub, plan.cargo) : null;
  local capacity = AIEngine.GetCapacity(engine);
  /* GetMaxAge is in days; a calendar year has 365 of them. */
  local years = AIEngine.GetMaxAge(engine).tofloat() / 365.0;
  if (route == null || capacity <= 0 || years <= 0 || quote <= 0) return 0.0;
  local far = -1, parentDays = 0.0;
  foreach (v in route.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)
        || (AIOrder.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoRoute(v)))) continue;
    local a = AIOrder.GetOrderDestination(v, 0), b = AIOrder.GetOrderDestination(v, 1);
    if (!AIMap.IsValidTile(a) || !AIMap.IsValidTile(b)) continue;
    far = AIStation.GetStationID(a) == hub ? b : a;
    local speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)).tofloat();
    if (route.mode == "air" && (SPEED_UNITS_FIX & 1) == 0) speed = speed / OpexPlaneSpeedDivisor();
    parentDays = AIMap.DistanceManhattan(a, b) * OpexDaysPerTile(speed, 0);
    break;
  }
  if (far < 0) return 0.0;
  local tiles = AIMap.DistanceManhattan(plan.sourceStop, plan.hubStop);
  if (("roadEdges" in plan) && plan.roadEdges > tiles) tiles = plan.roadEdges;
  local legDays = tiles * OpexDaysPerTile(AIEngine.GetMaxSpeed(engine).tofloat(), 0);
  local cycle = cycleDays > 0 ? cycleDays.tofloat() : 2.0 * legDays;
  if (cycle <= 0) return 0.0;
  local oneBus = capacity * 365.0 / cycle;
  local extra = plan.monthly * 12.0 - live * oneBus;
  if (extra > oneBus) extra = oneBus;
  if (plan.monthly <= 0) return 0.0;
  /* Historical 30-day approximation; game production uses calendar months. */
  local waitDays = capacity * 30.0 / (2.0 * plan.monthly);
  local income = AICargo.GetCargoIncome(plan.cargo,
      AIMap.DistanceManhattan(plan.sourceStop, far),
      (waitDays + legDays + parentDays).tointeger());
  local profit = extra <= 0 ? 0 : (extra * income - AIEngine.GetRunningCost(engine)
      - AIEngine.GetPrice(engine) / years).tointeger();
  local kDec = OpexGetCachedDiscountFactor();
  plan.marginalProfit = profit;
  plan.fundScore = OpexProjectScore(profit, kDec > quote ? kDec : quote);
  if (DECISION_LOG) OpexDecide("CITY_FEEDER_SCORE", "parent=" + plan.parentId
      + " cargo=" + plan.cargo + " town=" + plan.townId + " monthly=" + plan.monthly
      + " live=" + live + " cycle=" + cycle + " wait=" + waitDays + " carried_extra=" + extra
      + " income=" + income + " profit=" + profit + " quote=" + quote
      + " kdec=" + kDec + " score=" + plan.fundScore);
  return plan.fundScore;
}

/* Lower bound of any city feeder quote: one source bay, its road stub and
 * one vehicle, with the formulas of OpexAirportFeederTryNewSource. No plan
 * can cost less, so a refusal here spares the whole town scan. */
function OpexCityFeederMinimumQuote(catalog)
{
  local best = null;
  local stub = 2 * AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_ROAD);
  foreach (cargo in [catalog.paxCargo, catalog.mailCargo]) {
    if (cargo < 0 || !(cargo in catalog.roadEngineByCargo)) continue;
    local engine = catalog.roadEngineByCargo[cargo];
    if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)) continue;
    local station = AIRoad.GetBuildCost(catalog.roadType,
        AIRoad.GetRoadVehicleTypeForCargo(cargo) == AIRoad.ROADVEHTYPE_BUS
            ? AIRoad.BT_BUS_STOP : AIRoad.BT_TRUCK_STOP);
    local price = AIEngine.GetPrice(engine.id);
    if (station <= 0 || price <= 0 || stub <= 0) continue;
    if (best == null || station + price + stub < best.quote)
      best = { engine = engine.id, quote = station + price + stub };
  }
  return best;
}

function OpexCityFeederCoverage(excludeStation = -1)
{
  local result = AITileList();
  local stations = AIStationList(AIStation.STATION_ANY);
  foreach (sid, ignored in stations) {
    if (sid != excludeStation && AIStation.IsValidStation(sid))
      result.AddList(AITileList_StationCoverage(sid));
  }
  return result;
}

function OpexCityFeederProduction(tile, town, cargo, radius, covered)
{
  if (covered.HasItem(tile)) return 0;
  local uncov = 0, ownCov = 0;
  local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
  local maxX = AIMap.GetMapSizeX(), maxY = AIMap.GetMapSizeY();
  for (local dx = -radius; dx <= radius; dx++) {
    for (local dy = -radius; dy <= radius; dy++) {
      local xx = x + dx, yy = y + dy;
      if (xx < 0 || yy < 0 || xx >= maxX || yy >= maxY) continue;
      local t = AIMap.GetTileIndex(xx, yy);
      local n = AITile.GetCargoProduction(t, cargo, 1, 1, 0);
      if (n <= 0 || AITile.GetClosestTown(t) != town) continue;
      if (covered.HasItem(t)) ownCov += n;
      else uncov += n;
    }
  }
  return uncov > ownCov ? uncov : 0;
}

/* Keep the source stop's own production, excluding every other station of ours. */
function OpexCityFeederSourceProducers(stop, town, cargo, radius, sourceStation)
{
  local others = OpexCityFeederCoverage(sourceStation);
  return OpexCityFeederProduction(stop, town, cargo, radius, others);
}

/* Observe feeder service independently of the parent capacity. */
function OpexCityFeederObserve(lines, catalog, owner = null)
{
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (now == OPEX_CITY_FEEDER_OBS_DAY) return;
  OPEX_CITY_FEEDER_OBS_DAY = now;
  local serviceLive = {};
  foreach (line in lines) {
    if (line && ("purpose" in line) && line.purpose == "city_feeder") {
      OpexCityFeederObserveService(line, now, owner);
      foreach (v in line.vehicles) serviceLive.rawset(v, true);
    }
  }
  local expired = [];
  foreach (key, ignored in OPEX_CITY_FEEDER_SERVICE)
    if (!(key in serviceLive)) expired.append(key);
  foreach (key in expired) delete OPEX_CITY_FEEDER_SERVICE[key];
}

/* Instantaneous outbound capacity. The load of a moving vehicle on a
 * two-station direct service is unchanged between its station visits.
 * The cycle is an estimate, not a measured departure interval. */
function OpexCityFeederParentStats(lines, lineId, hub, cargo)
{
  local out = { freeMonthly = 0, cap = 0, load = 0, samples = 0, inbound = 0 };
  local route = OpexCityFeederParent(lines, lineId, hub, cargo);
  if (route == null) return out;
  foreach (v in route.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    local cap = AIVehicle.GetCapacity(v, cargo);
    local load = AIVehicle.GetCargoLoad(v, cargo);
    local state = AIVehicle.GetState(v);
    local order = AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT);
    local reason = "eligible";
    local cycle = 0.0;
    local destA = -1, destB = -1;
    if (state != AIVehicle.VS_RUNNING || AIVehicle.GetCurrentSpeed(v) <= 0)
      reason = "not_moving";
    else if (AIVehicle.GetVehicleType(v) !=
        (route.mode == "air" ? AIVehicle.VT_AIR : AIVehicle.VT_RAIL))
      reason = "vehicle_type";
    else if ((AIOrder.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoRoute(v)))
        || !AIOrder.IsCurrentOrderPartOfOrderList(v)
        || (order != 0 && order != 1))
      reason = "order";
    else {
      destA = AIOrder.GetOrderDestination(v, 0);
      destB = AIOrder.GetOrderDestination(v, 1);
      if (!AIMap.IsValidTile(destA) || !AIMap.IsValidTile(destB)) reason = "destination";
      else {
        local a = AIStation.GetStationID(destA), b = AIStation.GetStationID(destB);
        if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b) || a == b
            || (order == 0 ? b : a) != hub) {
          reason = "direction";
          /* Heading to the hub: it will depart from it once this cycle too,
           * its next departure is estimated by the sampled ones below. */
          if (AIStation.IsValidStation(a) && AIStation.IsValidStation(b) && a != b
              && (order == 0 ? a : b) == hub) out.inbound++;
        }
        else if (((AIOrder.GetOrderFlags(v, 0) | AIOrder.GetOrderFlags(v, 1))
            & (AIOrder.OF_TRANSFER | AIOrder.OF_NO_LOAD)) != 0) reason = "flags";
        else if (cap <= 0 || load < 0 || load > cap) reason = "capacity";
        else {
          local engine = AIVehicle.GetEngineType(v);
          local speed = AIEngine.GetMaxSpeed(engine);
          local distance = AIMap.DistanceManhattan(destA, destB);
          if (route.mode == "air") {
            /* One departure from this hub per round trip. Use the existing
             * physical timing model, with each endpoint's airport type. */
            local tripA = OpexAirTripModel(speed, cap, distance, engine,
                AIAirport.GetAirportType(destA));
            local tripB = OpexAirTripModel(speed, cap, distance, engine,
                AIAirport.GetAirportType(destB));
            cycle = tripA.oneWayDays + tripB.oneWayDays
                + OpexAirHubDelayDays(a) + OpexAirHubDelayDays(b);
          } else {
            if ("routeDistance" in route && route.routeDistance > distance)
              distance = route.routeDistance;
            if (speed > 0) cycle = 2.0 * distance.tofloat() / (0.036 * speed);
          }
          if (cycle <= 0) reason = "cycle";
          /* A vehicle younger than one estimated round trip may still be on
           * its way out of the depot: its load is not a departure from this
           * hub. Its seats are counted from its second rotation onwards. */
          else if (AIVehicle.GetAge(v) < cycle) reason = "first_rotation";
        }
      }
    }
    if (DECISION_LOG) OpexDecide("CITY_FEEDER_PARENT", "line=" + lineId
        + " hub=" + hub + " cargo=" + cargo + " vehicle=" + v + " state=" + state
        + " order=" + order + " dest_a=" + destA + " dest_b=" + destB
        + " cap=" + cap + " load=" + load + " cycle_est=" + cycle + " reason=" + reason);
    if (reason != "eligible") continue;
    out.freeMonthly += ((cap - load) * 30.0 / cycle).tointeger();
    out.cap += cap;
    out.load += load;
    out.samples++;
  }
  /* Each vehicle departs from the hub once per cycle: the sampled departures
   * stand for the whole fleet serving the hub, inbound vehicles included. */
  if (out.samples > 0 && out.inbound > 0)
    out.freeMonthly = out.freeMonthly * (out.samples + out.inbound) / out.samples;
  return out;
}

function OpexCityFeederResidual(lines, lineId, hub, cargo)
{
  local free = OpexCityFeederParentStats(lines, lineId, hub, cargo).freeMonthly;
  local waiting = AIStation.GetCargoWaiting(hub, cargo);
  return free > waiting ? free - waiting : 0;
}

const SHUTTLE_PARENT_FLEET = 32;
// Index temporaire de la revue mensuelle. Conserver les doublons en ordre.
OPS_PARENT_INDEX <- null;
function OpexFeederParentLines(lines, id)
{
  local index = OPS_PARENT_INDEX;
  if (index == null) return lines;
  return (id in index) ? index[id] : [];
}

function OpexCityFeederParent(lines, lineId, hub, cargo)
{
  return OpexCityFeederParentScan(OpexFeederParentLines(lines, lineId), lineId, hub, cargo);
}

function OpexCityFeederParentScan(lines, lineId, hub, cargo)
{
  foreach (line in lines) {
    if (line == null || !("lineId" in line) || line.lineId != lineId
        || !("mode" in line) || (line.mode != "air" && line.mode != "rail")
        || (("scrapping" in line) && line.scrapping)
        || !("vehicles" in line) || line.vehicles == null) continue;
    local checkFleet = line.mode == "air" && (AIR_TOWN_SHUTTLE & SHUTTLE_PARENT_FLEET);
    local fleet = line.vehicles;
    if (checkFleet && ("mailPlanes" in line) && line.mailPlanes != null && line.mailPlanes.len() > 0) {
      // Ne jamais ajouter les postaux au registre voyageurs de la ligne.
      fleet = clone line.vehicles;
      foreach (postal in line.mailPlanes) fleet.append(postal);
    }
    foreach (v in fleet) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, cargo) <= 0) continue;
      local state = AIVehicle.GetState(v);
      if (state == AIVehicle.VS_STOPPED || (checkFleet && state == AIVehicle.VS_CRASHED)
          || (AIOrder.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoRoute(v))))
        continue;
      local a = AIOrder.GetOrderDestination(v, 0), b = AIOrder.GetOrderDestination(v, 1);
      if (!AIMap.IsValidTile(a) || !AIMap.IsValidTile(b)) continue;
      a = AIStation.GetStationID(a); b = AIStation.GetStationID(b);
      if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)
          || a == b || (a != hub && b != hub)) continue;
      local f = AIOrder.GetOrderFlags(v, 0) | AIOrder.GetOrderFlags(v, 1);
      if ((f & (AIOrder.OF_TRANSFER | AIOrder.OF_NO_LOAD)) == 0) return line;
    }
  }
  return null;
}

function OpexCityFeederParentProfit(lines, id)
{
  return OpexCityFeederParentProfitScan(OpexFeederParentLines(lines, id), id);
}

function OpexCityFeederParentProfitScan(lines, id)
{
  local profit = 0;
  foreach (line in lines) {
    if (line == null || !("lineId" in line) || line.lineId != id
        || !("vehicles" in line) || line.vehicles == null) continue;
    foreach (v in line.vehicles)
      if (AIVehicle.IsValidVehicle(v)) profit += AIVehicle.GetProfitLastYear(v);
  }
  return profit;
}

function OpexCityFeederStationType(cargo)
{
  return AIRoad.GetRoadVehicleTypeForCargo(cargo) == AIRoad.ROADVEHTYPE_BUS
      ? AIStation.STATION_BUS_STOP : AIStation.STATION_TRUCK_STOP;
}

/* Same house-count scale as district buses, enlarged only by the actual
 * diameter of the cargo-specific stop. */
function OpexCityFeederTownRadius(town, coverage)
{
  local r = sqrt(AITown.GetHouseCount(town)).tointeger();
  if (r < coverage * 2) r = coverage * 2;
  if (r > ROAD_TOWN_SEARCH_RADIUS) r = ROAD_TOWN_SEARCH_RADIUS;
  return r;
}

/* GetCargoProduction is a producer count, not units/month. As for district
 * buses, weight the town's measured last-month production by producer share.
 * The denominator includes the entire search window plus catchment. */
function OpexCityFeederMonthly(town, cargo, producers, coverage)
{
  local r = OpexCityFeederTownRadius(town, coverage) + coverage;
  local count = AITile.GetCargoProduction(AITown.GetLocation(town), cargo, 1, 1, r);
  local monthly = AITown.GetLastMonthProduction(town, cargo);
  if (count <= 0 || monthly <= 0 || producers <= 0) return 0;
  if (producers > count) producers = count;
  return monthly * producers / count;
}

/* Re-score the measured production without capping it at the parent line capacity. */
function OpexCityFeederOrdinaryAdmission(catalog, lines, plan, sourceStation, owner = null)
{
  if (!OpexCityFeederEnabled() || !AITown.IsValidTown(plan.townId)
      || (plan.cargo != catalog.paxCargo && plan.cargo != catalog.mailCargo)
      || !AIMap.IsValidTile(plan.airportTile)
      || !AICompany.IsMine(AITile.GetOwner(plan.airportTile))) return false;
  local hub = AIStation.GetStationID(plan.airportTile);
  if (!AIStation.IsValidStation(hub)) return false;
  if (OpexCityFeederParent(lines, plan.parentId, hub, plan.cargo) == null) {
    if (DECISION_LOG) OpexDecide("CITY_FEEDER_ADMISSION", "reason=parent town=" + plan.townId);
    return false;
  }
  local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(plan.cargo));
  local producers = OpexCityFeederSourceProducers(plan.sourceStop, plan.townId,
      plan.cargo, radius, sourceStation);
  local monthly = OpexCityFeederMonthly(plan.townId, plan.cargo, producers, radius);
  local excludeLine = ("existingFeederId" in plan) ? plan.existingFeederId : -1;
  if (monthly <= 0) {
    if (DECISION_LOG) OpexDecide("CITY_FEEDER_ADMISSION", "reason=demand town=" + plan.townId
        + " producers=" + producers + " monthly=" + monthly + " residual=" + monthly
        + " free=" + OpexCityFeederParentStats(lines, plan.parentId, hub, plan.cargo).freeMonthly
        + " waiting=" + AIStation.GetCargoWaiting(hub, plan.cargo));
    return false;
  }
  if (excludeLine >= 0) {
    local found = false;
    foreach (line in lines) {
      if (line == null || !("lineId" in line) || line.lineId != excludeLine) continue;
      found = true;
      if (!("sourceStock" in plan)
          || !OpexCityFeederNeedsExpansion(plan.sourceStock, line.capacity)) return false;
      break;
    }
    if (!found) return false;
  }
  plan.production <- monthly;
  plan.monthly = monthly;
  plan.residual = monthly;
  plan.parentStats <- OpexCityFeederParentStats(lines, plan.parentId, hub, plan.cargo);
  if (owner != null && ("scoreEngine" in plan)
      && OpexCityFeederScore(owner, plan, plan.scoreEngine, plan.scoreQuote,
          plan.scoreLive, plan.scoreCycle) <= 0) {
    if (DECISION_LOG) OpexDecide("CITY_FEEDER_ADMISSION", "reason=score town=" + plan.townId
        + " monthly=" + plan.monthly + " residual=" + monthly
        + " profit=" + plan.marginalProfit);
    return false;
  }
  return true;
}

function OpexCityFeederValidate(catalog, lines, plan)
{
  local out = { ok = false, reason = "CITY_PLAN", parentLine = -1,
      sourceStation = -1, hubStation = -1, engine = null };
  if (!OpexCityFeederEnabled() || !(plan.cargo in catalog.roadEngineByCargo))
    return out;
  local engine = catalog.roadEngineByCargo[plan.cargo];
  if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)
      || AIEngine.GetVehicleType(engine.id) != AIVehicle.VT_ROAD
      || !AIEngine.CanRunOnRoad(engine.id, catalog.roadType)
      || !AIEngine.HasPowerOnRoad(engine.id, catalog.roadType)) return out;
  foreach (tile in [plan.airportTile, plan.sourceStop, plan.hubStop, plan.depot])
    if (!AIMap.IsValidTile(tile) || !AICompany.IsMine(AITile.GetOwner(tile))) return out;
  if (!AIRoad.IsRoadStationTile(plan.sourceStop) || !AIRoad.IsRoadStationTile(plan.hubStop)
      || !AIRoad.IsRoadDepotTile(plan.depot)) return out;
  if (!OpexLevelAllows("drive_through_road_stops")
      && (AIRoad.IsDriveThroughRoadStationTile(plan.sourceStop)
          || AIRoad.IsDriveThroughRoadStationTile(plan.hubStop))) return out;
  local src = AIStation.GetStationID(plan.sourceStop);
  local hub = AIStation.GetStationID(plan.airportTile);
  if (!AIStation.IsValidStation(src) || !AIStation.IsValidStation(hub)
      || src == hub || AIStation.GetStationID(plan.hubStop) != hub) return out;
  local type = OpexCityFeederStationType(plan.cargo);
  if (!AITileList_StationType(src, type).HasItem(plan.sourceStop)
      || !AITileList_StationType(hub, type).HasItem(plan.hubStop)) return out;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  foreach (pair in [[plan.sourceStop, plan.hubStop], [plan.hubStop, plan.sourceStop],
      [plan.depot, plan.sourceStop], [plan.sourceStop, plan.depot]]) {
    if (!OpexAirportFeederRoadReachable(pair[0], pair[1], catalog.roadType,
        OPEX_AIRPORT_FEEDER_MAX_BFS)) { out.reason = "NO_ROAD_PATH"; return out; }
  }
  if (!OpexCityFeederAdmission(catalog, lines, plan, src)) {
    out.reason = "NO_ADDITIONAL_DEMAND_OR_RESIDUAL"; return out;
  }
  out.ok = true; out.reason = "OK"; out.engine = engine;
  out.parentLine = plan.parentId; out.sourceStation = src; out.hubStation = hub;
  return out;
}

/* The road builder's same test-mode stub + bay pair on an empty tile. No
 * demolition. Easy only uses this form. */
function OpexCityFeederBay(tile, front, vehType, station, radius)
{
  if (!AITile.IsBuildable(tile) || AIRoad.IsRoadTile(tile)
      || AITile.IsStationTile(tile)) return false;
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    if (OpexStationEncroachesRival(x, y, x, y, radius)) return false;
  }
  local test = AITestMode();
  return AIRoad.BuildRoad(front, tile)
      && AIRoad.BuildRoadStation(tile, front, vehType, station);
}

/* Drive-through stop on an existing straight road tile, entered from a
 * connected neighbour. Only where the difficulty level permits it (levels
 * 2-3); the game itself refuses a junction, a curve, a rival's road or a
 * town road when station.road_stop_on_town_road is off. */
function OpexCityFeederThrough(tile, front, vehType, station, radius)
{
  if (!OpexLevelAllows("drive_through_road_stops") || !AIRoad.IsRoadTile(tile)
      || AITile.IsStationTile(tile) || AIRoad.IsRoadDepotTile(tile)
      || !AIRoad.AreRoadTilesConnected(tile, front)) return false;
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    if (OpexStationEncroachesRival(x, y, x, y, radius)) return false;
  }
  local test = AITestMode();
  return AIRoad.BuildDriveThroughRoadStation(tile, front, vehType, station);
}

/* The source site form of a plan: drive-through on a road tile, else bay. */
function OpexCityFeederSourceSite(tile, front, vehType, station, radius, through)
{
  return through ? OpexCityFeederThrough(tile, front, vehType, station, radius)
      : OpexCityFeederBay(tile, front, vehType, station, radius);
}

function OpexCityFeederBuildHub(plan, vehType)
{
  local hub = AIStation.GetStationID(plan.airportTile);
  if (!AIStation.IsValidStation(hub)
      || !OpexCityFeederBay(plan.hubStop, plan.hubFront, vehType, hub,
          AIStation.GetCoverageRadius(OpexCityFeederStationType(plan.cargo)))) return false;
  if (!AIRoad.BuildRoad(plan.hubFront, plan.hubStop)
      || !AIRoad.AreRoadTilesConnected(plan.hubFront, plan.hubStop)) return false;
  if (!AIRoad.BuildRoadStation(plan.hubStop, plan.hubFront, vehType, hub)) return false;
  OpexAirInvalidateSiteValidity();
  return AIRoad.IsRoadStationTile(plan.hubStop)
      && AIStation.GetStationID(plan.hubStop) == hub
      && AIRoad.AreRoadTilesConnected(plan.hubStop, plan.hubFront)
      && AIRoad.AreRoadTilesConnected(plan.hubFront, plan.hubStop);
}

/* Run only for a quoted new city link. The scan is transient. The ordinary
 * recovery ticket and active line share the journal of actual road commands;
 * a load discards the plan and never replays a proposed trace. */
function OpexCityFeederLayRoad(owner, plan)
{
  local roadType = owner._catalog.roadType;
  foreach (edge in plan.routeTrace) {
    if (AIRoad.IsRoadStationTile(edge.from) || AIRoad.IsRoadStationTile(edge.to)
        || AIRoad.IsRoadDepotTile(edge.from) || AIRoad.IsRoadDepotTile(edge.to)) return false;
    if (AIRoad.AreRoadTilesConnected(edge.from, edge.to)) {
      if (!AIRoad.AreRoadTilesConnected(edge.to, edge.from)) return false;
      continue;
    }
    // A one-way edge already belongs to the network. Never claim it for rollback.
    if (AIRoad.AreRoadTilesConnected(edge.to, edge.from)
        || !AIRoad.BuildRoad(edge.from, edge.to)) return false;
    plan.newRoadEdges.append(edge);
    OpexSaveProjectionDrop(owner, plan.recoveryTicket);
    if (!AIRoad.AreRoadTilesConnected(edge.from, edge.to)) return false;
  }
  return OpexAirportFeederRoadReachable(plan.sourceFront, plan.hubFront, roadType,
          OPEX_AIRPORT_FEEDER_MAX_BFS)
      && OpexAirportFeederRoadReachable(plan.hubFront, plan.sourceFront, roadType,
          OPEX_AIRPORT_FEEDER_MAX_BFS);
}

/* Keep the new spur in the road journal until a station actually occupies it.
 * From that point the joined hub is a shared extension of a live station. */
function OpexCityFeederJoinRoadHub(owner, plan, vehType)
{
  local hub = AIStation.GetStationID(plan.airportTile);
  if (!AIStation.IsValidStation(hub)
      || !OpexCityFeederBay(plan.hubStop, plan.hubFront, vehType, hub,
          AIStation.GetCoverageRadius(OpexCityFeederStationType(plan.cargo)))
      || !AIRoad.BuildRoad(plan.hubFront, plan.hubStop)) return false;
  plan.newRoadEdges.append({ from = plan.hubFront, to = plan.hubStop });
  OpexSaveProjectionDrop(owner, plan.recoveryTicket);
  if (!AIRoad.AreRoadTilesConnected(plan.hubFront, plan.hubStop)
      || !AIRoad.BuildRoadStation(plan.hubStop, plan.hubFront, vehType, hub)) return false;
  plan.newRoadEdges.pop();
  OpexAirInvalidateSiteValidity();
  return AIRoad.IsRoadStationTile(plan.hubStop)
      && AIStation.GetStationID(plan.hubStop) == hub
      && AIRoad.AreRoadTilesConnected(plan.hubStop, plan.hubFront)
      && AIRoad.AreRoadTilesConnected(plan.hubFront, plan.hubStop);
}

/* The joined hub remains shared. On an immediate failure remove the
 * isolated source/depot only if this transaction built them. A pending
 * vehicle keeps its infrastructure until ordinary save-safe recovery. */
function OpexCityFeederAbortRoad(owner, year, plan, stage, builtSource, builtDepot)
{
  if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=" + stage
      + " failed town=" + plan.townId + " built_edges=" + plan.newRoadEdges.len());
  if (builtSource && AIRoad.RemoveRoadStation(plan.sourceStop)) {
    builtSource = false;
    OpexAirInvalidateSiteValidity();
  }
  if (builtDepot) builtDepot = !OpexAirportFeederRollbackDepot(plan);
  for (local i = plan.newRoadEdges.len() - 1; i >= 0; i--) {
    if (OpexAirportFeederRollbackRoadEdges([plan.newRoadEdges[i]]))
      plan.newRoadEdges.remove(i);
  }
  local ticket = OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, builtSource);
  ticket.createdDepot = builtDepot || (("newDepotCleanupPending" in plan) && plan.newDepotCleanupPending);
  return false;
}

function OpexCityFeederTryRoadFirst(owner, year, plan, engine, vehType,
                                    stationCost, busPrice, depotCost, sourceStub, depotStub, hubCost)
{
  local catalog = owner._catalog;
  local remaining = stationCost + busPrice + depotCost + sourceStub + depotStub + hubCost;
  // The scan may precede this purchase by several ticks. Admission re-scores
  // the full project using the current road quote before the first mutation.
  AIRoad.SetCurrentRoadType(catalog.roadType);
  plan.roadCost = OpexFeederRoadQuote(plan.routeTrace);
  local total = remaining + plan.roadCost;
  plan.scoreQuote = total;
  if (stationCost <= 0 || busPrice <= 0 || busPrice > OPEX_AIRPORT_FEEDER_MAX_SPEND
      || depotCost < 0 || depotStub <= 0 || plan.roadCost < 0
      || !OpexCityFeederAdmission(catalog, owner._lines, plan, -1, owner)
      || !OpexCityFeederCanSpend(owner, engine, total, false, plan.fundScore)) {
    if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_BUILD", "stage=raccord_admission failed town="
        + plan.townId + " need=" + total);
    return false;
  }
  plan.newRoadEdges <- [];
  OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, false);
  if (!OpexCityFeederLayRoad(owner, plan))
    return OpexCityFeederAbortRoad(owner, year, plan, "road_path", false, false);
  if (plan.newHub) {
    if (!OpexCityFeederCanSpend(owner, engine, remaining, true, plan.fundScore)
        || !OpexCityFeederJoinRoadHub(owner, plan, vehType))
      return OpexCityFeederAbortRoad(owner, year, plan, "hub", false, false);
    remaining -= hubCost;
  }
  if (!OpexCityFeederSourceSite(plan.sourceStop, plan.sourceFront, vehType,
          AIStation.STATION_NEW, AIStation.GetCoverageRadius(OpexCityFeederStationType(plan.cargo)),
          plan.driveThrough)
      || !OpexCityFeederAdmission(catalog, owner._lines, plan, -1, owner)
      || !OpexCityFeederCanSpend(owner, engine, remaining, true, plan.fundScore))
    return OpexCityFeederAbortRoad(owner, year, plan, "post_hub_admission", false, false);
  if (!plan.driveThrough) {
    if (!AIRoad.BuildRoad(plan.sourceFront, plan.sourceStop))
      return OpexCityFeederAbortRoad(owner, year, plan, "source_stub", false, false);
    plan.newRoadEdges.append({ from = plan.sourceFront, to = plan.sourceStop });
    OpexSaveProjectionDrop(owner, plan.recoveryTicket);
    remaining -= sourceStub;
  }
  if (!AIRoad.AreRoadTilesConnected(plan.sourceFront, plan.sourceStop)
      || !OpexCityFeederCanSpend(owner, engine, remaining, true, plan.fundScore))
    return OpexCityFeederAbortRoad(owner, year, plan, "canspend_station", false, false);
  local source = plan.driveThrough
      ? AIRoad.BuildDriveThroughRoadStation(plan.sourceStop, plan.sourceFront, vehType, AIStation.STATION_NEW)
      : AIRoad.BuildRoadStation(plan.sourceStop, plan.sourceFront, vehType, AIStation.STATION_NEW);
  if (!source || !AIRoad.IsRoadStationTile(plan.sourceStop)
      || (plan.driveThrough ? !AIRoad.IsDriveThroughRoadStationTile(plan.sourceStop)
          : AIRoad.GetRoadStationFrontTile(plan.sourceStop) != plan.sourceFront)
      || !AIRoad.AreRoadTilesConnected(plan.sourceStop, plan.sourceFront))
    return OpexCityFeederAbortRoad(owner, year, plan, "source_station_or_link", source, false);
  OpexAirInvalidateSiteValidity();
  OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, true);
  if (!OpexCityFeederCanSpend(owner, engine, remaining - stationCost, true, plan.fundScore)
      || !OpexAirportFeederBuildDepot(plan, catalog.roadType, owner))
    return OpexCityFeederAbortRoad(owner, year, plan, "depot", true, false);
  local r = OpexAirportFeederBuild(catalog, owner._lines, plan, OpexAirportFeederTownSlotProof, true);
  if (r.ok) return OpexAirportFeederRegisterBuilt(owner, plan, r, year, true);
  if (r.reason == "PENDING_SELL") {
    OpexAirportFeederRecordRecovery(owner, plan, r, year, true);
    return false;
  }
  return OpexCityFeederAbortRoad(owner, year, plan, "bus", true, true);
}

function OpexCityFeederTiles(center, radius)
{
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local out = AITileList();
  local x0 = x - radius > 0 ? x - radius : 1;
  local y0 = y - radius > 0 ? y - radius : 1;
  local x1 = x + radius < AIMap.GetMapSizeX() - 1 ? x + radius : AIMap.GetMapSizeX() - 2;
  local y1 = y + radius < AIMap.GetMapSizeY() - 1 ? y + radius : AIMap.GetMapSizeY() - 2;
  if (x0 <= x1 && y0 <= y1)
    out.AddRectangle(AIMap.GetTileIndex(x0, y0), AIMap.GetTileIndex(x1, y1));
  return out;
}

function OpexCityFeederHubSites(anchor, hub, cargo, roadType)
{
  local out = [];
  local type = OpexCityFeederStationType(cargo);
  local vehType = AIRoad.GetRoadVehicleTypeForCargo(cargo);
  local coverage = AIStation.GetCoverageRadius(type);
  foreach (tile, ignored in AITileList_StationType(hub, type)) {
    if (!AIRoad.IsRoadStationTile(tile)
        || (!OpexLevelAllows("drive_through_road_stops")
            && AIRoad.IsDriveThroughRoadStationTile(tile))) continue;
    local front = OpexAirportFeederRoadFront(tile);
    if (front != null && AIRoad.IsRoadTile(front))
      out.append({ tile = tile, front = front, newHub = false });
  }
  if (out.len() > 0) return out;
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread <= 0) return out;
  /* Native join preflight enforces station spread against every existing
   * part, not just against the airport/rail anchor. */
  foreach (tile, ignored in OpexCityFeederTiles(anchor, spread - 1)) {
    if (out.len() >= ROAD_MAX_SITES_PER_END) break;
    if (!AITile.IsBuildable(tile) || AIRoad.IsRoadTile(tile)) continue;
    foreach (front in OpexAirportFeederRoadFronts(tile, roadType)) {
      if (OpexCityFeederBay(tile, front, vehType, hub, coverage)) {
        out.append({ tile = tile, front = front, newHub = true });
        break;
      }
    }
  }
  return out;
}

/* FEEDERS-DEBIT : utilitaires de ciblage, cache sterile durable et scan C++ rapide. */
function OpexCityFeederResetDiag(diag)
{
  foreach (k, v in diag) {
    if (typeof v == "integer") diag[k] = 0;
  }
  if ("raccordCauses" in diag) delete diag.raccordCauses;
}

/* Cache reconstructible strictement limite aux causes durables ("no_prod" et
 * "all_covered") qui garantissent un retour null immediat dans FastOpen/FastStep.
 * Leve des que la cause change ; ne change aucune decision au rechargement. */
function OpexCityFeederMarkSterile(town, cargo, anchor, reason, coveredCount = 0)
{
  if (reason != "no_prod" && reason != "all_covered") return;
  if (!AIMap.IsValidTile(anchor) || !AITown.IsValidTown(town)) return;
  local hub = AIStation.GetStationID(anchor);
  if (!AIStation.IsValidStation(hub)) return;
  local key = hub + ":" + cargo;
  OPEX_CITY_FEEDER_STERILE.rawset(key, {
      reason = reason,
      hub = hub,
      town = town,
      year = AIDate.GetYear(AIDate.GetCurrentDate()),
      houses = AITown.GetHouseCount(town),
      pop = AITown.GetPopulation(town),
      prod = AITown.GetLastMonthProduction(town, cargo),
      covered = coveredCount });
}

function OpexCityFeederIsSterileValid(mem, town, cargo, curYear, coveredCount)
{
  if (mem == null || !("reason" in mem) || !("hub" in mem)) return false;
  if (!("town" in mem) || mem.town != town
      || !AIStation.IsValidStation(mem.hub) || !AITown.IsValidTown(town)
      || mem.year != curYear) return false;
  if (AITown.GetHouseCount(town) != mem.houses
      || AITown.GetPopulation(town) != mem.pop) return false;
  if (mem.reason == "no_prod")
    return AITown.GetLastMonthProduction(town, cargo) <= 0;
  if (mem.reason == "all_covered")
    return AITown.GetLastMonthProduction(town, cargo) == mem.prod
        && coveredCount == mem.covered;
  return false;
}

/* Meme predicat de service actif qu'OpexCityFeederParent, sur une seule ligne,
 * pour eviter qu'une longue ligne arretee n'evince une courte ligne active. */
function OpexCityFeederLineServesHub(line, hub, cargo)
{
  if (line == null || !("mode" in line) || (line.mode != "air" && line.mode != "rail")
      || (("scrapping" in line) && line.scrapping)
      || !("vehicles" in line) || line.vehicles == null) return false;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, cargo) <= 0
        || AIVehicle.GetState(v) == AIVehicle.VS_STOPPED
        || (AIOrder.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoRoute(v))))
      continue;
    local a = AIOrder.GetOrderDestination(v, 0), b = AIOrder.GetOrderDestination(v, 1);
    if (!AIMap.IsValidTile(a) || !AIMap.IsValidTile(b)) continue;
    a = AIStation.GetStationID(a); b = AIStation.GetStationID(b);
    if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)
        || a == b || (a != hub && b != hub)) continue;
    local f = AIOrder.GetOrderFlags(v, 0) | AIOrder.GetOrderFlags(v, 1);
    if ((f & (AIOrder.OF_TRANSFER | AIOrder.OF_NO_LOAD)) == 0) return true;
  }
  return false;
}

function OpexCityFeederTargetCmp(a, b)
{
  if (a.cargoOrder != b.cargoOrder) return a.cargoOrder < b.cargoOrder ? -1 : 1;
  if (a.valPrimary != b.valPrimary) return a.valPrimary > b.valPrimary ? -1 : 1;
  if (a.valSecondary != b.valSecondary) return a.valSecondary > b.valSecondary ? -1 : 1;
  return 0;
}

function OpexCityFeederTargetValue(lines, line, anchor, hub, cargo, catalog, statsCache = null)
{
  local town = AIStation.GetNearestTown(hub);
  if (!AITown.IsValidTown(town)) return { primary = 0, secondary = 0 };
  local prod = AITown.GetLastMonthProduction(town, cargo);
  local trans = AITown.GetLastMonthSupplied(town, cargo);
  local untrans = prod > trans ? prod - trans : 0;
  local income = 0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, cargo) <= 0
        || AIVehicle.GetState(v) == AIVehicle.VS_STOPPED
        || (AIOrder.GetOrderCount(v) != 2 && (!AIR_HANGAR_ORDERS || !OpexAhoRoute(v)))) continue;
    local oa = AIOrder.GetOrderDestination(v, 0);
    local ob = AIOrder.GetOrderDestination(v, 1);
    if (!AIMap.IsValidTile(oa) || !AIMap.IsValidTile(ob)) continue;
    local speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)).tofloat();
    if (line.mode == "air" && (SPEED_UNITS_FIX & 1) == 0) speed = speed / OpexPlaneSpeedDivisor();
    if (speed <= 0) continue;
    local dist = AIMap.DistanceManhattan(oa, ob);
    local days = (dist * OpexDaysPerTile(speed, 0)).tointeger();
    income = AICargo.GetCargoIncome(cargo, dist, days);
    break;
  }
  if (income <= 0) {
    local dist = AIMap.DistanceManhattan(line.stationA, line.stationB);
    income = dist > 0 ? AICargo.GetCargoIncome(cargo, dist, 0) : 0;
  }
  local stats = null;
  if (statsCache != null) {
    local ckey = line.lineId + ":" + hub + ":" + cargo;
    if (ckey in statsCache) stats = statsCache[ckey];
    else {
      stats = OpexCityFeederParentStats(lines, line.lineId, hub, cargo);
      statsCache.rawset(ckey, stats);
    }
  } else {
    stats = OpexCityFeederParentStats(lines, line.lineId, hub, cargo);
  }
  local waiting = AIStation.GetCargoWaiting(hub, cargo);
  local free = stats.samples > 0 && stats.freeMonthly > waiting
      ? stats.freeMonthly - waiting : 0;
  local cap = untrans < free ? untrans : free;
  return {
      primary = cap * income,
      secondary = (untrans > 0 ? untrans : prod) * income };
}

/* Curseur reprenable de construction des cibles (purge sterile, enumeration,
 * deduplication ordonnee sur parents valides, tri valeur). */
function OpexCityFeederDebitTargetsInit(owner, month, coveredCount = 0)
{
  local catalog = owner._catalog;
  local cargos = [catalog.paxCargo, catalog.mailCargo];
  local sterileKeys = [];
  foreach (k, ignored in OPEX_CITY_FEEDER_STERILE) sterileKeys.append(k);
  return {
      phase = sterileKeys.len() > 0 ? 0 : 1,
      sterileKeys = sterileKeys,
      si = 0,
      cargos = cargos,
      modes = ["air", "rail"],
      lines = owner._lines.slice(0),
      month = month,
      ci = 0, mi = 0, li = 0, ai = 0,
      curYear = AIDate.GetYear(AIDate.GetCurrentDate()),
      coveredCount = coveredCount,
      byHubCargo = {},
      statsCache = {} };
}

function OpexCityFeederDebitTargetsStep(owner, scan)
{
  local tb = scan.targetBuild;
  local catalog = owner._catalog;
  if (tb.phase == 0) {
    while (tb.si < tb.sterileKeys.len() && AIController.GetOpsTillSuspend() >= 4000) {
      local k = tb.sterileKeys[tb.si++];
      if (!(k in OPEX_CITY_FEEDER_STERILE)) continue;
      local mem = OPEX_CITY_FEEDER_STERILE[k];
      if (!("hub" in mem) || !("town" in mem)
          || !AIStation.IsValidStation(mem.hub) || !AITown.IsValidTown(mem.town))
        delete OPEX_CITY_FEEDER_STERILE[k];
    }
    if (tb.si < tb.sterileKeys.len()) return;
    tb.phase = 1;
    return;
  }
  if (tb.phase == 1) {
    local nLines = tb.lines.len();
    while (tb.ci < tb.cargos.len() && AIController.GetOpsTillSuspend() >= 4000) {
      local cargo = tb.cargos[tb.ci];
      if ((cargo < 0 || !(cargo in catalog.roadEngineByCargo))) {
        tb.ci++; tb.mi = 0; tb.li = 0; tb.ai = 0;
        continue;
      }
      if (tb.mi >= tb.modes.len()) {
        tb.ci++; tb.mi = 0; tb.li = 0; tb.ai = 0;
        continue;
      }
      local mode = tb.modes[tb.mi];
      if ((mode == "air" && !MODE_AIR) || (mode == "rail" && !MODE_RAIL) || nLines == 0) {
        tb.mi++; tb.li = 0; tb.ai = 0;
        continue;
      }
      if (tb.li >= nLines) {
        tb.mi++; tb.li = 0; tb.ai = 0;
        continue;
      }
      local line = tb.lines[(tb.li + tb.month) % nLines];
      if (line == null || !("mode" in line) || line.mode != mode
          || !("lineId" in line) || !("stationA" in line) || !("stationB" in line)
          || (("scrapping" in line) && line.scrapping)
          || (mode == "rail" && (!("cargo" in line) || line.cargo != cargo))) {
        tb.li++; tb.ai = 0;
        continue;
      }
      local anchor = tb.ai == 0 ? line.stationA : line.stationB;
      tb.ai++;
      if (tb.ai >= 2) { tb.ai = 0; tb.li++; }
      local cargoOrd = (cargo == catalog.paxCargo) ? 0 : 1;
      local lineDist = AIMap.DistanceManhattan(line.stationA, line.stationB);
      local t = { lineId = line.lineId, mode = mode, anchor = anchor, cargo = cargo,
          cargoOrder = cargoOrd, valPrimary = 0, valSecondary = 0, dist = lineDist };
      if (!AIMap.IsValidTile(anchor)) continue;
      if (mode == "air" && !AIAirport.IsAirportTile(anchor)) continue;
      local hub = AIStation.GetStationID(anchor);
      if (!AIStation.IsValidStation(hub)) continue;
      local town = AIStation.GetNearestTown(hub);
      if (!AITown.IsValidTown(town)) continue;
      local skey = hub + ":" + cargo;
      if (skey in OPEX_CITY_FEEDER_STERILE) {
        if (OpexCityFeederIsSterileValid(OPEX_CITY_FEEDER_STERILE[skey],
                town, cargo, tb.curYear, tb.coveredCount)) continue;
        delete OPEX_CITY_FEEDER_STERILE[skey];
      }
      if (!OpexCityFeederLineServesHub(line, hub, cargo)) continue;
      local val = OpexCityFeederTargetValue(tb.lines, line, anchor, hub, cargo,
          catalog, tb.statsCache);
      t.valPrimary = val.primary;
      t.valSecondary = val.secondary;
      if (skey in tb.byHubCargo) {
        local idx = tb.byHubCargo[skey];
        local prev = scan.targets[idx];
        local cmp = OpexCityFeederTargetCmp(t, prev);
        local better = cmp < 0 || (cmp == 0 && lineDist > prev.dist);
        if (better) scan.targets[idx] = t;
      } else {
        tb.byHubCargo.rawset(skey, scan.targets.len());
        scan.targets.append(t);
      }
    }
    if (tb.ci < tb.cargos.len()) return;
    tb.phase = 2;
    return;
  }
  if (AIController.GetOpsTillSuspend() < 4000) return;
  if (scan.targets.len() > 1) scan.targets.sort(OpexCityFeederTargetCmp);
  scan.targetBuild = null;
  if (scan.targets.len() == 0) scan.done = true;
}

function OpexCityFeederDebitTargets(owner, month, coveredCount = 0)
{
  local tmp = { targets = [], done = false,
      targetBuild = OpexCityFeederDebitTargetsInit(owner, month, coveredCount) };
  while (tmp.targetBuild != null) OpexCityFeederDebitTargetsStep(owner, tmp);
  return tmp.targets;
}

/* The scan is a micro-task: one unit of work per step (open a parent
 * target, or examine one town tile), driven from the end-of-tick slack.
 * No scheduler task waits for a town sweep, and an opcode boundary never
 * discards visited tiles. The parents are a snapshot; whatever changed in
 * the meantime is caught by the admission checks of the transaction. */
function OpexCityFeederScanStart(owner, month)
{
  local catalog = owner._catalog;
  if (catalog == null || !OpexCityFeederEnabled() || catalog.roadType < 0) return null;
  local covered = OpexCityFeederCoverage();
  local targets = [];
  local targetBuild = OpexCityFeederDebitTargetsInit(owner, month, covered.Count());
  local diag = { liveParent = 0, instantSamples = 0, residual = 0, hubSites = 0,
      uncovered = 0, demand = 0, bay = 0, path = 0,
      noInvalid = 0, noRailPlat = 0, noParentAir = 0, noParentRail = 0,
      liveAir = 0, liveRail = 0, noHub = 0, noSource = 0, noFeasible = 0,
      noDepot = 0 };
  if (DECISION_LOG) {
    diag.raccordTried <- 0;
    diag.raccordFound <- 0;
    diag.raccordMissing <- 0;
    diag.bfsFwdBudget <- 0;
    diag.bfsFwdNet <- 0;
    diag.bfsFwdEnd <- 0;
    diag.bfsFwdNetNewHub <- 0;
    diag.bfsNetNodesSum <- 0;
    diag.bfsNetNodesMax <- 0;
    diag.bfsNetDistSum <- 0;
    diag.bfsRevBudget <- 0;
    diag.bfsRevNet <- 0;
    diag.bfsBudgetDistSum <- 0;
    diag.bfsBudgetDistMax <- 0;
    diag.bfsBudgetDistMin <- 0;
  }
  local scan = { month = month, started = AIDate.GetCurrentDate(), targets = targets, next = 0,
      covered = covered, current = null, plan = null,
      done = false, slices = 0,
      diag = diag };
  scan.targetBuild <- targetBuild;
  scan.builtCount <- 0;
  scan.plansEmitted <- 0;
  return scan;
}

/* Scan C++ rapide : remplace le balayage case-par-case de la grille par des
 * Valuate natifs (GetCargoProduction, GetClosestTown, IsRoadTile), puis une
 * diffusion limitee aux seules tuiles productrices et candidates adjacentes aux
 * routes. La production non couverte doit etre majoritaire. */
function OpexCityFeederFastOpen(owner, scan, target, town, cargo, radius, hubs, span)
{
  local diag = scan.diag;
  local townLoc = AITown.GetLocation(town);
  local prods = OpexCityFeederTiles(townLoc, span + radius);
  prods.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  prods.KeepAboveValue(0);
  if (prods.Count() == 0) {
    diag.noSource++;
    OpexCityFeederMarkSterile(town, cargo, target.anchor, "no_prod", scan.covered.Count());
    return null;
  }
  local townProds = AITileList();
  townProds.AddList(prods);
  townProds.Valuate(AITile.GetClosestTown);
  townProds.KeepValue(town);
  local uncoveredProds = AITileList();
  uncoveredProds.AddList(townProds);
  uncoveredProds.RemoveList(scan.covered);
  if (uncoveredProds.Count() == 0) {
    diag.noSource++;
    OpexCityFeederMarkSterile(town, cargo, target.anchor, "all_covered", scan.covered.Count());
    return null;
  }
  local coveredProds = AITileList();
  coveredProds.AddList(townProds);
  coveredProds.KeepList(scan.covered);
  local roads = OpexCityFeederTiles(townLoc, span + 1);
  roads.Valuate(AIRoad.IsRoadTile);
  roads.KeepValue(1);
  if (roads.Count() == 0) {
    diag.noSource++;
    return null;
  }
  local cx = AIMap.GetTileX(townLoc), cy = AIMap.GetTileY(townLoc);
  local tx0 = cx - span > 0 ? cx - span : 1;
  local ty0 = cy - span > 0 ? cy - span : 1;
  local tx1 = cx + span < AIMap.GetMapSizeX() - 1 ? cx + span : AIMap.GetMapSizeX() - 2;
  local ty1 = cy + span < AIMap.GetMapSizeY() - 1 ? cy + span : AIMap.GetMapSizeY() - 2;
  return { target = target, town = town, townLoc = townLoc, radius = radius, hubs = hubs,
      vehType = AIRoad.GetRoadVehicleTypeForCargo(cargo),
      fast = true, fastPhase = 0,
      prods = prods, roads = roads, roadTile = roads.Begin(),
      uncoveredProds = uncoveredProds, coveredProds = coveredProds,
      prodTile = -1, candUncov = {}, candCov = {}, candKeys = [],
      rankIdx = 0, townCount = -1, townMonthly = -1,
      tx0 = tx0, ty0 = ty0, tx1 = tx1, ty1 = ty1,
      ranked = AIList(), hadRanked = false,
      maxDist = 2 * span,
      through = OpexLevelAllows("drive_through_road_stops") };
}

function OpexCityFeederFastStep(owner, scan, cur)
{
  local diag = scan.diag, town = cur.town, roadType = owner._catalog.roadType;
  if (cur.fastPhase == 0) {
    local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
    while (!cur.roads.IsEnd() && AIController.GetOpsTillSuspend() >= 4000) {
      local r = cur.roadTile;
      cur.roadTile = cur.roads.Next();
      if (!AIRoad.HasRoadType(r, roadType)) continue;
      local rx = AIMap.GetTileX(r), ry = AIMap.GetTileY(r);
      if (cur.through && rx >= cur.tx0 && rx <= cur.tx1 && ry >= cur.ty0 && ry <= cur.ty1
          && !AITile.IsStationTile(r) && !AIRoad.IsRoadDepotTile(r)
          && AITile.GetClosestTown(r) == town) {
        if (!(r in cur.candUncov)) {
          cur.candUncov.rawset(r, 0);
          cur.candCov.rawset(r, 0);
          cur.candKeys.append(r);
        }
      }
      foreach (d in dirs) {
        local nx = rx + d[0], ny = ry + d[1];
        if (nx < cur.tx0 || nx > cur.tx1 || ny < cur.ty0 || ny > cur.ty1) continue;
        local nb = AIMap.GetTileIndex(nx, ny);
        if (!(nb in cur.candUncov) && AITile.IsBuildable(nb)
            && !AIRoad.IsRoadTile(nb) && !AITile.IsStationTile(nb)
            && AITile.GetClosestTown(nb) == town) {
          cur.candUncov.rawset(nb, 0);
          cur.candCov.rawset(nb, 0);
          cur.candKeys.append(nb);
        }
      }
    }
    if (!cur.roads.IsEnd()) return;
    if (cur.candKeys.len() == 0) {
      diag.noSource++;
      scan.current = null;
      return;
    }
    cur.fastPhase = 1;
    cur.prodTile = cur.uncoveredProds.Begin();
    return;
  }
  if (cur.fastPhase == 1 || cur.fastPhase == 2) {
    local list = cur.fastPhase == 1 ? cur.uncoveredProds : cur.coveredProds;
    local targetMap = cur.fastPhase == 1 ? cur.candUncov : cur.candCov;
    local rad = cur.radius;
    while (!list.IsEnd() && AIController.GetOpsTillSuspend() >= 4000) {
      local pt = cur.prodTile;
      cur.prodTile = list.Next();
      local val = cur.prods.GetValue(pt);
      if (val <= 0) continue;
      local px = AIMap.GetTileX(pt), py = AIMap.GetTileY(pt);
      local ax = px - rad > cur.tx0 ? px - rad : cur.tx0;
      local ay = py - rad > cur.ty0 ? py - rad : cur.ty0;
      local bx = px + rad < cur.tx1 ? px + rad : cur.tx1;
      local by = py + rad < cur.ty1 ? py + rad : cur.ty1;
      for (local xx = ax; xx <= bx; xx++) {
        for (local yy = ay; yy <= by; yy++) {
          local nb = AIMap.GetTileIndex(xx, yy);
          if (nb in targetMap) targetMap[nb] += val;
        }
      }
    }
    if (!list.IsEnd()) return;
    if (cur.fastPhase == 1 && cur.coveredProds.Count() > 0) {
      cur.fastPhase = 2;
      cur.prodTile = cur.coveredProds.Begin();
      return;
    }
    cur.fastPhase = 3;
    return;
  }
  if (cur.townCount < 0) {
    local rTotal = OpexCityFeederTownRadius(town, cur.radius) + cur.radius;
    local townCount = AITile.GetCargoProduction(cur.townLoc, cur.target.cargo, 1, 1, rTotal);
    local townMonthly = AITown.GetLastMonthProduction(town, cur.target.cargo);
    if (townCount <= 0) {
      diag.noSource++;
      OpexCityFeederMarkSterile(town, cur.target.cargo, cur.target.anchor,
          "no_prod", scan.covered.Count());
      scan.current = null;
      return;
    }
    if (townMonthly <= 0) {
      diag.noSource++;
      scan.current = null;
      return;
    }
    cur.townCount = townCount;
    cur.townMonthly = townMonthly;
  }
  while (cur.rankIdx < cur.candKeys.len() && AIController.GetOpsTillSuspend() >= 4000) {
    local tile = cur.candKeys[cur.rankIdx++];
    local uncov = cur.candUncov[tile];
    if (uncov <= 0) continue;
    if (scan.covered.HasItem(tile) || uncov <= cur.candCov[tile]) continue;
    diag.uncovered++;
    local p = uncov > cur.townCount ? cur.townCount : uncov;
    local monthly = cur.townMonthly * p / cur.townCount;
    if (monthly <= 0) continue;
    diag.demand++;
    local d = AIMap.DistanceManhattan(tile, cur.townLoc);
    if (d > cur.maxDist) d = cur.maxDist;
    cur.ranked.AddItem(tile, monthly * (cur.maxDist + 1) + cur.maxDist - d);
  }
  if (cur.rankIdx < cur.candKeys.len()) return;
  if (AIController.GetOpsTillSuspend() < 4000) return;
  cur.hadRanked = cur.ranked.Count() > 0;
  if (!cur.hadRanked) {
    diag.noSource++;
    scan.current = null;
    return;
  }
  cur.ranked.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  cur.fast = false;
  cur.tile <- cur.ranked.Begin();
}

/* Parent-side admission of one target, then the cursor over its town. */
function OpexCityFeederScanOpen(owner, scan, target)
{
  local catalog = owner._catalog, lines = owner._lines, diag = scan.diag;
  local anchor = target.anchor, cargo = target.cargo;
  if (!AIMap.IsValidTile(anchor)) { diag.noInvalid++; return null; }
  local hub = AIStation.GetStationID(anchor);
  if (!AIStation.IsValidStation(hub)) { diag.noInvalid++; return null; }
  if (target.mode == "rail" && !OpexAirportRailFeederPlatform(anchor, hub,
      AITileList_StationType(hub, AIStation.STATION_TRAIN).Count())) {
    diag.noRailPlat++;
    return null;
  }
  if (target.mode == "air" && !AIAirport.IsAirportTile(anchor)) { diag.noInvalid++; return null; }
  local town = AIStation.GetNearestTown(hub);
  if (!AITown.IsValidTown(town)) { diag.noInvalid++; return null; }
  if (cargo < 0 || !(cargo in catalog.roadEngineByCargo)
      || OpexCityFeederParent(lines, target.lineId, hub, cargo) == null) {
    if (target.mode == "air") diag.noParentAir++; else diag.noParentRail++;
    return null;
  }
  diag.liveParent++;
  if (target.mode == "air") diag.liveAir++; else diag.liveRail++;
  diag.instantSamples += OpexCityFeederParentStats(lines, target.lineId, hub, cargo).samples;
  diag.residual++;
  local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(cargo));
  local hubs = OpexCityFeederHubSites(anchor, hub, cargo, catalog.roadType);
  diag.hubSites += hubs.len();
  if (hubs.len() == 0) { diag.noHub++; return null; }
  local span = OpexCityFeederTownRadius(town, radius);
  return OpexCityFeederFastOpen(owner, scan, target, town, cargo, radius, hubs, span);
}

/* Cumul des distances de Manhattan front->hub sur rejet BFS par budget (DECISION_LOG seul). */
function OpexCityFeederBfsBudgetDist(diag, front, hubFront)
{
  local d = AIMap.DistanceManhattan(front, hubFront);
  diag.bfsBudgetDistSum += d;
  if (d > diag.bfsBudgetDistMax) diag.bfsBudgetDistMax = d;
  if (diag.bfsBudgetDistMin == 0 || d < diag.bfsBudgetDistMin) diag.bfsBudgetDistMin = d;
}

/* Diagnostic (DECISION_LOG) : causes de refus des traces de raccord. */
function OpexCityFeederRaccordDiag(diag)
{
  if (!("raccordCauses" in diag))
    diag.raccordCauses <- { invalid = 0, unbuildable = 0, depotMissing = 0, errors = {} };
  return diag.raccordCauses;
}

function OpexCityFeederRaccordCausesText(diag)
{
  if (!("raccordCauses" in diag)) return "none";
  local c = diag.raccordCauses;
  local text = "no_path:" + c.invalid + ",unbuildable:" + c.unbuildable
      + ",depot:" + c.depotMissing;
  foreach (k, v in c.errors) text += "," + k + ":" + v;
  return text;
}

/* Keep the failed front pair until a fresh scan slice. A connected site on
 * this same ranked tile still wins without any speculative road construction. */
function OpexCityFeederQueueRaccord(cur, tile, front, h, monthly, through)
{
  if (h.front == tile || front == h.tile) return;
  if (("raccordFailedHubs" in cur) && (h.front in cur.raccordFailedHubs))
    return;
  if (!("raccords" in cur)) {
    cur.raccords <- [];
    cur.raccordIndex <- 0;
  }
  cur.raccords.append({ tile = tile, front = front, hub = h, monthly = monthly,
      through = through });
}

/* Teste uniquement des causes qui tiennent au front du hub lui-meme (front
 * invalide pour A* ou aucun des 3 autres voisins raccordables). Un vehicule
 * en transit (ERR_VEHICLE_IN_THE_WAY) n'est pas une condamnation du hub. */
function OpexCityFeederHubFrontBlocked(h)
{
  local banned = {};
  banned.rawset(h.tile, true);
  if (!OpexRoadBusAStarTileOk(h.front, banned)) return true;
  local hx = AIMap.GetTileX(h.front), hy = AIMap.GetTileY(h.front);
  local maxX = AIMap.GetMapSizeX(), maxY = AIMap.GetMapSizeY();
  local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  foreach (d in dirs) {
    local nx = hx + d[0], ny = hy + d[1];
    if (nx < 0 || ny < 0 || nx >= maxX || ny >= maxY) continue;
    local nb = AIMap.GetTileIndex(nx, ny);
    if (!AIMap.IsValidTile(nb) || nb == h.tile) continue;
    if (AIRoad.AreRoadTilesConnected(h.front, nb)
        && AIRoad.AreRoadTilesConnected(nb, h.front)) return false;
    if (AIRoad.AreRoadTilesConnected(h.front, nb)
        || AIRoad.AreRoadTilesConnected(nb, h.front)) continue;
    if (!OpexRoadBusAStarTileOk(nb, banned)) continue;
    if (OpexRoadBusAStarSlopeClass(h.front, d[0] != 0) < 0) continue;
    local ok = false;
    { local test = AITestMode(); ok = AIRoad.BuildRoad(nb, h.front); }
    if (ok || AIError.GetLastError() == AIError.ERR_VEHICLE_IN_THE_WAY) return false;
  }
  return true;
}

/* FEEDERS-RACCORD : A* routier du front source au front du hub, repris d'une
 * tranche de balayage a l'autre (generateur : le module ne prend que le reste
 * du tick, sous le meme plancher d'opcodes qu'OpexCityFeederScanAdvance).
 * Predicats de tuile, pentes, couts et heuristique sont ceux de l'A* ROAD1Y-K
 * qualifie (road1y_astar.nut) : une route existante coute 1, ce qui fait
 * suivre la voirie de la ville et ne poser que le troncon manquant. Sans pont :
 * OpexCityFeederLayRoad ne pose que des aretes simples. Une arete raccordee
 * dans un seul sens est refusee, comme dans OpexCityFeederLayRoad.
 * steps + Manhattan > maxEdges est un elagage pragmatique sous cout pondere g :
 * tout detour de voirie existante qui depasse maxEdges echouerait au BFS
 * de revalidation (OPEX_AIRPORT_FEEDER_MAX_BFS). budget.nodes borne les essais. */
function OpexCityFeederRaccordSearch(src, dst, banned, maxEdges, budget = null)
{
  if (!OpexRoadBusAStarTileOk(src, banned) || !OpexRoadBusAStarTileOk(dst, banned))
    return null;
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)];
  local stepX = dirs[0];
  local came = {}, inDir = {}, gScore = {}, steps = {}, closed = {};
  local heap = OpexMinQueue();
  came.rawset(src, src);
  gScore.rawset(src, 0);
  steps.rawset(src, 0);
  heap.Insert(src, 2 * AIMap.DistanceManhattan(src, dst));
  while (heap.Count() > 0) {
    if (AIController.GetOpsTillSuspend() < 4000) yield null;
    local cur = heap.Pop();
    if (cur in closed) continue;
    closed.rawset(cur, true);
    if (cur == dst) {
      local edges = [];
      for (local t = dst; t != src; t = came[t]) edges.insert(0, { from = came[t], to = t });
      return edges;
    }
    if (budget != null) {
      budget.nodes--;
      if (budget.nodes <= 0) return null;
    }
    local g = gScore[cur], n = steps[cur] + 1, prev = came[cur];
    local curFlat = AITile.GetSlope(cur) == AITile.SLOPE_FLAT;
    foreach (d in dirs) {
      local nxt = cur + d;
      if (nxt == prev || (nxt in closed) || !AIMap.IsValidTile(nxt)
          || n + AIMap.DistanceManhattan(nxt, dst) > maxEdges
          || !OpexRoadBusAStarTileOk(nxt, banned)) continue;
      local cost = 1;
      if (AIRoad.AreRoadTilesConnected(cur, nxt)) {
        if (!AIRoad.AreRoadTilesConnected(nxt, cur)) continue;
      } else {
        if (AIRoad.AreRoadTilesConnected(nxt, cur)) continue;
        local slope = OpexRoadBusAStarSlopeClass(nxt, d == stepX || d == -stepX);
        if (slope < 0) continue;
        cost = (AIRoad.IsRoadTile(nxt) ? 2 : 3) + 2 * slope;
      }
      if (cur != src && d != inDir[cur]) {
        if (!curFlat) continue;
        cost++;
      }
      local ng = g + cost;
      if ((nxt in gScore) && ng >= gScore[nxt]) continue;
      gScore.rawset(nxt, ng);
      came.rawset(nxt, cur);
      inDir.rawset(nxt, d);
      steps.rawset(nxt, n);
      heap.Insert(nxt, ng + 2 * AIMap.DistanceManhattan(nxt, dst));
    }
  }
  return null;
}

function OpexCityFeederTraceBfsAddEdge(edges, a, b)
{
  if (!(a in edges)) edges.rawset(a, []);
  if (!(b in edges)) edges.rawset(b, []);
  edges[a].append(b);
  edges[b].append(a);
}

/* Graphe virtuel (voirie existante U trace U raccords d'arrets/depot) pour
 * simuler exactement OpexAirportFeederRoadReachable avant toute depense.
 * roads liste les tuiles qui porteront une route traversable apres pose
 * (aretes du trace et facades) ; les arrets en baie et le depot ne sont
 * atteints qu'en tant qu'extremites from/to, comme dans le jeu reel. */
function OpexCityFeederTraceBfsGraph(trace, roadTiles = null, extraEdges = null)
{
  local edges = {};
  local roads = {};
  if (trace != null) {
    foreach (edge in trace) {
      OpexCityFeederTraceBfsAddEdge(edges, edge.from, edge.to);
      roads.rawset(edge.from, true);
      roads.rawset(edge.to, true);
    }
  }
  if (roadTiles != null) {
    foreach (t in roadTiles) roads.rawset(t, true);
  }
  if (extraEdges != null) {
    foreach (edge in extraEdges)
      OpexCityFeederTraceBfsAddEdge(edges, edge.from, edge.to);
  }
  return { edges = edges, roads = roads };
}

/* Revalidation BFS virtuelle reprenable (generateur) sur (voirie existante U
 * graphe virtuel) avec la meme geometrie et le meme plafond maxNodes que
 * OpexAirportFeederRoadReachable. */
function OpexCityFeederTraceBfsSearch(from, to, graph, roadType, maxNodes)
{
  if (from == to) return false;
  local vEdges = graph.edges;
  local vRoads = graph.roads;
  local queue = [from];
  local seen = {};
  seen.rawset(from, true);
  local head = 0;
  local expanded = 0;
  local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  local maxX = AIMap.GetMapSizeX() - 1;
  local maxY = AIMap.GetMapSizeY() - 1;
  while (head < queue.len() && expanded < maxNodes) {
    if (AIController.GetOpsTillSuspend() < 4000) yield null;
    local tile = queue[head++];
    expanded++;
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    local virt = (tile in vEdges) ? vEdges[tile] : null;
    foreach (d in dirs) {
      local nx = x + d[0];
      local ny = y + d[1];
      if (nx <= 0 || ny <= 0 || nx >= maxX || ny >= maxY) continue;
      local next = AIMap.GetTileIndex(nx, ny);
      if (next in seen) continue;
      local isVirt = false;
      if (virt != null) {
        foreach (vt in virt) {
          if (vt == next) { isVirt = true; break; }
        }
      }
      if (isVirt) {
        if (next != to && !(next in vRoads)
            && (!AIRoad.IsRoadTile(next) || !AIRoad.HasRoadType(next, roadType)))
          continue;
      } else {
        if (next != to && !(next in vRoads)
            && (!AIRoad.IsRoadTile(next) || !AIRoad.HasRoadType(next, roadType)))
          continue;
        if (!AIRoad.AreRoadTilesConnected(tile, next)) continue;
      }
      if (next == to) return true;
      seen.rawset(next, true);
      queue.append(next);
    }
  }
  return false;
}

function OpexCityFeederTraceBfsOk(from, to, trace, roadType, maxNodes,
                                  roadTiles = null, extraEdges = null)
{
  local graph = OpexCityFeederTraceBfsGraph(trace, roadTiles, extraEdges);
  local g = OpexCityFeederTraceBfsSearch(from, to, graph, roadType, maxNodes);
  local ok = resume g;
  while (g.getstatus() != "dead") ok = resume g;
  return ok;
}

/* Recherche, validation arete par arete en AITestMode, bannissement de la
 * tuile refusee et relance, au plus ROAD1Y_ASTAR_RETRIES fois comme l'A*
 * ROAD1Y-K ; puis chiffrage, depot et revalidation BFS virtuelle exacte
 * arret-a-arret et depot<->source sous OPEX_AIRPORT_FEEDER_MAX_BFS.
 * Les deux arrets (source et hub) sont bannis : le trace relie leurs fronts. */
function OpexCityFeederRaccordTrace(pair, maxEdges, causes, roadType = -1)
{
  local h = pair.hub;
  local banned = {};
  banned.rawset(pair.tile, true);
  banned.rawset(h.tile, true);
  local side = 2 * ROAD_TOWN_SEARCH_RADIUS + 1;
  local budget = { nodes = side * side };
  for (local tries = 0; tries <= ROAD_BUS_ASTAR_RETRIES && budget.nodes > 0; tries++) {
    local search = OpexCityFeederRaccordSearch(pair.front, h.front, banned, maxEdges, budget);
    local trace = resume search;
    while (search.getstatus() != "dead") {
      yield null;
      trace = resume search;
    }
    if (trace == null) {
      if (causes != null) causes.invalid++;
      return null;
    }
    local bad = null;
    foreach (edge in trace) {
      if (AIController.GetOpsTillSuspend() < 4000) yield null;
      if (AIRoad.AreRoadTilesConnected(edge.from, edge.to)) {
        if (!AIRoad.AreRoadTilesConnected(edge.to, edge.from)) { bad = edge; break; }
        continue;
      }
      if (AIRoad.AreRoadTilesConnected(edge.to, edge.from)) { bad = edge; break; }
      local ok = false;
      { local test = AITestMode(); ok = AIRoad.BuildRoad(edge.from, edge.to); }
      if (!ok) { bad = edge; break; }
    }
    if (bad == null) {
      local stopGraph = OpexCityFeederTraceBfsGraph(trace, [pair.front, h.front],
          [{ from = pair.tile, to = pair.front }, { from = h.tile, to = h.front }]);
      local bfs1 = OpexCityFeederTraceBfsSearch(pair.tile, h.tile, stopGraph, roadType,
          OPEX_AIRPORT_FEEDER_MAX_BFS);
      local ok1 = resume bfs1;
      while (bfs1.getstatus() != "dead") { yield null; ok1 = resume bfs1; }
      if (!ok1) {
        if (causes != null) causes.invalid++;
        return null;
      }
      local bfs2 = OpexCityFeederTraceBfsSearch(h.tile, pair.tile, stopGraph, roadType,
          OPEX_AIRPORT_FEEDER_MAX_BFS);
      local ok2 = resume bfs2;
      while (bfs2.getstatus() != "dead") { yield null; ok2 = resume bfs2; }
      if (!ok2) {
        if (causes != null) causes.invalid++;
        return null;
      }
      if (AIController.GetOpsTillSuspend() < 4000) yield null;
      local link = OpexFeederRoadLinkFromTrace(pair.tile, pair.front, h.tile, h.front,
          trace, causes, true);
      if (link == null) return null;
      if (("depot" in link) && ("depotFront" in link)
          && AIMap.IsValidTile(link.depot) && AIMap.IsValidTile(link.depotFront)) {
        local depotGraph = OpexCityFeederTraceBfsGraph(trace,
            [pair.front, h.front, link.depotFront],
            [{ from = pair.tile, to = pair.front }, { from = h.tile, to = h.front },
             { from = link.depot, to = link.depotFront }]);
        local bfs3 = OpexCityFeederTraceBfsSearch(link.depot, pair.tile, depotGraph,
            roadType, OPEX_AIRPORT_FEEDER_MAX_BFS);
        local ok3 = resume bfs3;
        while (bfs3.getstatus() != "dead") { yield null; ok3 = resume bfs3; }
        if (!ok3) {
          if (causes != null) causes.invalid++;
          return null;
        }
        local bfs4 = OpexCityFeederTraceBfsSearch(pair.tile, link.depot, depotGraph,
            roadType, OPEX_AIRPORT_FEEDER_MAX_BFS);
        local ok4 = resume bfs4;
        while (bfs4.getstatus() != "dead") { yield null; ok4 = resume bfs4; }
        if (!ok4) {
          if (causes != null) causes.invalid++;
          return null;
        }
      }
      return link;
    }
    if (causes != null) {
      local why = AIError.GetLastErrorString();
      if (!(why in causes.errors)) causes.errors[why] <- 0;
      causes.errors[why]++;
    }
    local victim = (bad.to != h.front) ? bad.to : bad.from;
    if (victim == pair.front) break;
    banned.rawset(victim, true);
  }
  if (causes != null) causes.unbuildable++;
  return null;
}

/* One corridor search per pair, resumed across slices until it ends. The
 * search keeps the BFS revalidation bound: for N front-to-front edges the BFS
 * expands the source stop and N+1 fronts and discovers the destination
 * without expanding it, hence N <= maxNodes-2. */
function OpexCityFeederRaccordStep(owner, scan)
{
  local cur = scan.current;
  if (cur == null || !("raccords" in cur)) {
    OpexCityFeederScanStep(owner, scan);
    return;
  }
  if (AIController.GetOpsTillSuspend() < 4000) return;
  local pair = cur.raccords[cur.raccordIndex], h = pair.hub;
  if (("raccordFailedHubs" in cur) && (h.front in cur.raccordFailedHubs)) {
    cur.raccordIndex++;
    if (cur.raccordIndex == cur.raccords.len()) delete cur.raccords;
    return;
  }
  local maxEdges = OPEX_AIRPORT_FEEDER_MAX_BFS - 2;
  if (!("search" in pair)) {
    if (DECISION_LOG) scan.diag.raccordTried++;
    pair.search <- AIMap.DistanceManhattan(pair.front, h.front) <= maxEdges
        ? OpexCityFeederRaccordTrace(pair, maxEdges,
            DECISION_LOG ? OpexCityFeederRaccordDiag(scan.diag) : null,
            owner._catalog.roadType)
        : null;
  }
  local link = null;
  if (pair.search != null) {
    link = resume pair.search;
    if (pair.search.getstatus() != "dead") return;
  }
  if (link != null) {
    if (DECISION_LOG) scan.diag.raccordFound++;
    scan.diag.path++;
    link.cityFeeder <- true;
    link.cargo <- cur.target.cargo;
    link.parentId <- cur.target.lineId;
    link.parentMode <- cur.target.mode;
    link.townId <- cur.town;
    link.airportTile <- cur.target.anchor;
    link.sourceStop <- pair.tile;
    link.sourceFront <- pair.front;
    link.hubStop <- h.tile;
    link.hubFront <- h.front;
    link.newHub <- h.newHub;
    link.production <- pair.monthly;
    link.monthly <- pair.monthly;
    link.residual <- pair.monthly;
    link.roadEdges <- link.routeTrace.len();
    link.driveThrough <- pair.through;
    scan.plan = link;
    scan.done = true;
    return;
  }
  if (DECISION_LOG) scan.diag.raccordMissing++;
  if (pair.search != null
      && OpexCityFeederHubFrontBlocked(h)) {
    if (!("raccordFailedHubs" in cur)) cur.raccordFailedHubs <- {};
    cur.raccordFailedHubs.rawset(h.front, true);
  }
  cur.raccordIndex++;
  if (cur.raccordIndex == cur.raccords.len()) delete cur.raccords;
}

/* One ranked town tile: a buildable bay (or a drive-through stop on a road
 * tile on Medium and Hard), a road path to a hub stop and a depot. Tiles come
 * best first, so the first feasible plan is the best feasible one. */
function OpexCityFeederScanTile(owner, scan, cur, tile)
{
  local catalog = owner._catalog, diag = scan.diag;
  local town = cur.town, cargo = cur.target.cargo, radius = cur.radius;
  local monthly = cur.ranked.GetValue(tile) / (cur.maxDist + 1);
  local through = AIRoad.IsRoadTile(tile);
  if (monthly <= 0 || through && !cur.through) return null;
  foreach (front in OpexAirportFeederRoadFronts(tile, catalog.roadType)) {
    if (!OpexCityFeederSourceSite(tile, front, cur.vehType, AIStation.STATION_NEW,
        radius, through)) continue;
    diag.bay++;
    foreach (h in cur.hubs) {
      if (h.tile == tile || h.front == front) continue;
      /* The planned hub itself must not take over this source's
       * catchment; use the same rectangle-overlap geometry as districts. */
      if (h.newHub && OpexRoadCatchmentOverlaps(tile, [h.tile], radius)) continue;
      local fwd = OpexRoadBfsPathDiag(front, h.front, OPEX_AIRPORT_FEEDER_MAX_BFS);
      if (fwd.status != "found" || fwd.path == null || fwd.path.len() == 0) {
        if (DECISION_LOG) {
          if (fwd.status == "budget") {
            diag.bfsFwdBudget++;
            OpexCityFeederBfsBudgetDist(diag, front, h.front);
          } else if (fwd.status == "endpoint") {
            diag.bfsFwdEnd++;
          } else {
            /* Composante routiere de la source et distance a couvrir par un raccord. */
            diag.bfsFwdNet++;
            if (h.newHub) diag.bfsFwdNetNewHub++;
            if ("nodes" in fwd) {
              diag.bfsNetNodesSum += fwd.nodes;
              if (fwd.nodes > diag.bfsNetNodesMax) diag.bfsNetNodesMax = fwd.nodes;
            }
            diag.bfsNetDistSum += AIMap.DistanceManhattan(front, h.front);
          }
        }
        if (fwd.status == "network")
          OpexCityFeederQueueRaccord(cur, tile, front, h, monthly, through);
        continue;
      }
      local path = fwd.path;
      local rev = OpexAirportFeederRoadReachableDiag(h.front, front, catalog.roadType,
          OPEX_AIRPORT_FEEDER_MAX_BFS);
      if (rev != "found") {
        if (DECISION_LOG) {
          if (rev == "budget") {
            diag.bfsRevBudget++;
            OpexCityFeederBfsBudgetDist(diag, front, h.front);
          } else {
            diag.bfsRevNet++;
          }
        }
        if (rev == "network")
          OpexCityFeederQueueRaccord(cur, tile, front, h, monthly, through);
        continue;
      }
      diag.path++;
      local plan = { cityFeeder = true, cargo = cargo, parentId = cur.target.lineId,
          parentMode = cur.target.mode, townId = town, airportTile = cur.target.anchor,
          sourceStop = tile, sourceFront = front, hubStop = h.tile,
          hubFront = h.front, newHub = h.newHub,
          production = monthly,
          monthly = monthly,
          residual = monthly, depot = -1, roadEdges = path.len(),
          driveThrough = through };
      foreach (depot, ignoredDepot in AIDepotList(AITile.TRANSPORT_ROAD)) {
        if (OpexAirportFeederRoadReachable(depot, front, catalog.roadType,
                OPEX_AIRPORT_FEEDER_MAX_BFS)
            && OpexAirportFeederRoadReachable(front, depot, catalog.roadType,
                OPEX_AIRPORT_FEEDER_MAX_BFS)) {
          plan.depot = depot;
          return plan;
        }
      }
      local d = OpexCityFeederFindDepot(path, {tile = tile, front = front},
          {tile = h.tile, front = h.front}, catalog.roadType);
      if (DECISION_LOG) OpexDecide("CITY_FEEDER_DEPOT", "line=" + cur.target.lineId
          + " cargo=" + cargo + " source=" + tile + " source_front=" + front
          + " hub=" + h.tile + " hub_front=" + h.front + " edges=" + path.len()
          + " production=" + monthly + " residual=0"
          + " result=" + (d == null ? "no_site" : "new_site"));
      if (d == null) { diag.noDepot++; continue; }
      plan.depot = d.tile; plan.depotFront <- d.front; plan.newDepot <- true;
      return plan;
    }
  }
  return null;
}

function OpexCityFeederScanStep(owner, scan)
{
  if (("targetBuild" in scan) && scan.targetBuild != null) {
    OpexCityFeederDebitTargetsStep(owner, scan);
    return;
  }
  local cur = scan.current;
  if (cur == null) {
    if (scan.next >= scan.targets.len()) { scan.done = true; return; }
    scan.current = OpexCityFeederScanOpen(owner, scan, scan.targets[scan.next++]);
    return;
  }
  if (("fast" in cur) && cur.fast) {
    OpexCityFeederFastStep(owner, scan, cur);
    return;
  }
  if (cur.ranked.IsEnd()) {
    if (cur.hadRanked) scan.diag.noFeasible++;
    scan.current = null;
    return;
  }
  local tile = cur.tile;
  cur.tile = cur.ranked.Next();
  scan.plan = OpexCityFeederScanTile(owner, scan, cur, tile);
  if (scan.plan != null) scan.done = true;
}

/* Spend only what is left of the tick, with the opcode floor used by the
 * rest of this module; the build itself stays in the refleet task. */
function OpexCityFeederScanAdvance(owner)
{
  local scan = OPEX_CITY_FEEDER_SCAN;
  if (scan == null || scan.done || owner._catalog == null || owner._lines == null
      || AIController.GetOpsTillSuspend() < 4000) return;
  AIRoad.SetCurrentRoadType(owner._catalog.roadType);
  scan.slices++;
  while (!scan.done && AIController.GetOpsTillSuspend() >= 4000)
    OpexCityFeederRaccordStep(owner, scan);
}

/* An exact transfer-order service. Waiting packets from the source prove
 * transfer directly. A complete observed hub leg with cargo followed by
 * an empty departure is a second in-game witness (not a SAV feeder_share
 * measurement). Cold state after Load cannot manufacture a completed leg. */
function OpexCityFeederObserveService(line, now, owner)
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

function OpexCityFeederRoadStopAudit()
{
  if (!DECISION_LOG) return;
  local dt = 0, bays = 0;
  foreach (sid, ignored in AIStationList(AIStation.STATION_ANY)) {
    foreach (type in [AIStation.STATION_BUS_STOP, AIStation.STATION_TRUCK_STOP]) {
      foreach (tile, ignoredTile in AITileList_StationType(sid, type)) {
        if (!AIRoad.IsRoadStationTile(tile)) continue;
        if (AIRoad.IsDriveThroughRoadStationTile(tile)) dt++;
        else bays++;
      }
    }
  }
  OpexDecide("CITY_FEEDER_STOP_AUDIT", "drive_through=" + dt + " bay=" + bays
      + " allowed=" + (OpexLevelAllows("drive_through_road_stops") ? 1 : 0));
}

/* Reuse the same refit + transfer-order transaction for one additional
 * vehicle. A recovery ticket precedes the purchase, and ownership is
 * published before the ticket is removed. No generic road expansion. */
/* Measured stock at the source stop. With a full-load order the buses
 * standing at the stop absorb what is waiting; only cargo left once their
 * free room is filled is surplus. loading counts those standing buses. */
function OpexCityFeederSourceStock(line)
{
  local out = { waiting = 0, room = 0, loading = 0, idle = -1 };
  if (!AIMap.IsValidTile(line.stationA)) return out;
  local src = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(src)) return out;
  out.waiting = AIStation.GetCargoWaiting(src, line.cargo);
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) != AIVehicle.VS_AT_STATION
        || AIStation.GetStationID(AIVehicle.GetLocation(v)) != src
        || AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) != 0) continue;
    local cap = AIVehicle.GetCapacity(v, line.cargo);
    local load = AIVehicle.GetCargoLoad(v, line.cargo);
    if (cap > load) out.room += cap - load;
    out.loading++;
    /* The emptiest standing bus is the one a smaller fleet does not need. */
    if (out.idle < 0 || load < AIVehicle.GetCargoLoad(out.idle, line.cargo)) out.idle = v;
  }
  return out;
}

/* One more bus when a whole busload is still waiting after every bus at
 * the stop is full: the measured stock exceeds what the fleet lifts. Centre lines also
 * supply the line and owner for a capacity quote at their depot. */
function OpexCityFeederNeedsExpansion(stock, capacity, ...)
{
  return capacity > 0 && stock.waiting - stock.room >= capacity;
}

/* One bus fewer when nothing waits while two or more stand loading: the
 * second one only waits for the first to fill. */
function OpexCityFeederNeedsReduction(stock, live)
{
  return live > 1 && stock.waiting == 0 && stock.loading >= 2 && stock.idle >= 0;
}

/* Sell the bus sent to depot by a reduction, once it is stopped there. */
function OpexCityFeederSellPending(owner, line)
{
  if (!("citySellPending" in line) || line.citySellPending < 0) return;
  local v = line.citySellPending;
  if (AIVehicle.IsValidVehicle(v)) {
    if (!OpexPendingSaleMatches(line, line.vehicles, v, AIVehicle.VT_ROAD)) {
      line.citySellPending = -1;
      OpexSaveProjectionDrop(owner, line);
      return;
    }
    if (!AIVehicle.IsStoppedInDepot(v)) {
      /* SendVehicleToDepot toggles an existing depot order: resend only if lost. */
      if (!AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT)) AIVehicle.SendVehicleToDepot(v);
      return;
    }
    if (!AIVehicle.SellVehicle(v)) return;
  }
  for (local i = line.vehicles.len() - 1; i >= 0; i--)
    if (line.vehicles[i] == v) line.vehicles.remove(i);
  local live = 0;
  local first = -1;
  foreach (x in line.vehicles) if (AIVehicle.IsValidVehicle(x)) {
    if (live == 0) first = x;
    live++;
  }
  // Event lookup also reads the original bus number outside the fleet.
  if ("vehicle" in line && line.vehicle == v) line.vehicle = first;
  line.trains = live; line.vehCount = live; line.predTrains = live;
  line.citySellPending = -1;
  OpexSaveProjectionDrop(owner, line);
  owner._bumpLayerRevision("lines", false);
  if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=sold line=" + line.lineId
      + " vehicle=" + v + " live=" + live);
}

function OpexCityFeederReduce(owner, line, stock, live)
{
  if (!OpexCityFeederNeedsReduction(stock, live)) return false;
  if (!OpexPendingSaleMatches(line, line.vehicles, stock.idle, AIVehicle.VT_ROAD)) return false;
  if (!AIVehicle.SendVehicleToDepot(stock.idle)) return false;
  if ("citySellPending" in line) line.citySellPending = stock.idle;
  else line.citySellPending <- stock.idle;
  OpexSaveProjectionDrop(owner, line);
  if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=reduce line=" + line.lineId
      + " vehicle=" + stock.idle + " live=" + live + " waiting=" + stock.waiting
      + " loading=" + stock.loading);
  return true;
}

/* FEEDER-WAIT diagnostic (DECISION_LOG only, once per feeder and month):
 * what waits at the source stop against what the buses lift, and the first
 * gate of OpexCityFeederExpand that refuses one more bus. Read-only. */
function OpexCityFeederWaitTrace(line)
{
  if (!DECISION_LOG) return;
  local now = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now);
  if (("cityWaitTraceYm" in line) && line.cityWaitTraceYm == ym) return;
  if ("cityWaitTraceYm" in line) line.cityWaitTraceYm = ym;
  else line.cityWaitTraceYm <- ym;
  local live = 0;
  local speed = 0.0;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    live++;
    if (speed <= 0) speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v)).tofloat();
  }
  local stock = OpexCityFeederSourceStock(line);
  local src = AIMap.IsValidTile(line.stationA) ? AIStation.GetStationID(line.stationA) : -1;
  local rating = AIStation.IsValidStation(src) ? AIStation.GetCargoRating(src, line.cargo) : -1;
  /* Round trip used to price the feeder in OpexCityFeederScore. */
  local cycleEst = (("distance" in line) && line.distance > 0 && speed > 0)
      ? 2.0 * line.distance * OpexDaysPerTile(speed, 0) : 0.0;
  local cycle = line.cityCycleDays > 0 ? line.cityCycleDays.tofloat() : cycleEst;
  local lift = cycle > 0 ? (live * line.capacity * 30 / cycle).tointeger() : 0;
  local gate = "pass";
  if (!line.cityTransferObserved) gate = "no_transfer_observed";
  else if (line.cityCycleDays <= 0) gate = "no_cycle_measured";
  else if (line.capacity <= 0) gate = "no_capacity";
  else if (!AIRoad.IsRoadDepotTile(line.depot)) gate = "no_depot";
  else if (("citySellPending" in line) && line.citySellPending >= 0) gate = "sell_pending";
  else if (OpexCityFeederNeedsReduction(stock, live)) gate = "reduce";
  else if (!OpexCityFeederNeedsExpansion(stock, line.capacity)) gate = "no_surplus";
  OpexDecide("FEEDER_WAIT", "line=" + line.lineId + " live=" + live
      + " waiting=" + stock.waiting + " room=" + stock.room + " loading=" + stock.loading
      + " surplus=" + (stock.waiting - stock.room) + " bus_cap=" + line.capacity
      + " rating=" + rating + " cycle_measured=" + line.cityCycleDays
      + " cycle_est=" + cycleEst
      + " cycle_origin=" + (line.cityCycleDays > 0 ? "measured" : "est")
      + " lift_monthly=" + lift
      + " demand=" + (("cityDemand" in line) ? line.cityDemand : -1) + " gate=" + gate);
}

/* FEEDERS-SPREAD (06/12): why Expand added no bus, logged under
 * DECISION_LOG only; every caller guards it, so the conditions and the code
 * run without the journal are those of OpexCityFeederExpand before. */
function OpexCityFeederExpandSkip(line, reason)
{
  OpexDecide("CITY_FEEDER", "action=expand_skip line=" + line.lineId + " reason=" + reason);
}

function OpexCityFeederOrdinaryExpand(owner, line, hub, year)
{
  OpexCityFeederWaitTrace(line);
  if (!line.cityTransferObserved || line.cityCycleDays <= 0
      || line.capacity <= 0 || !AIRoad.IsRoadDepotTile(line.depot)) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, !line.cityTransferObserved ? "no_transfer"
        : line.cityCycleDays <= 0 ? "no_cycle" : line.capacity <= 0 ? "capacity" : "depot");
    return false;
  }
  if (("citySellPending" in line) && line.citySellPending >= 0) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "sell_pending");
    return false;
  }
  local live = 0;
  foreach (v in line.vehicles) if (AIVehicle.IsValidVehicle(v)) live++;
  local stock = OpexCityFeederSourceStock(line);
  if (OpexCityFeederReduce(owner, line, stock, live)) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "reduced");
    return false;
  }
  if (!OpexCityFeederNeedsExpansion(stock, line.capacity)) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "no_need waiting=" + stock.waiting
        + " room=" + stock.room + " capacity=" + line.capacity + " live=" + live);
    return false;
  }
  local cargo = line.cargo;
  local engine = (cargo in owner._catalog.roadEngineByCargo)
      ? owner._catalog.roadEngineByCargo[cargo] : null;
  if (engine == null || !("id" in engine)) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "engine");
    return false;
  }
  local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(cargo));
  local src = AIStation.GetStationID(line.stationA);
  local producers = OpexCityFeederSourceProducers(line.stationA, line.sourceTownId,
      cargo, radius, src);
  local production = OpexCityFeederMonthly(line.sourceTownId, cargo, producers, radius);
  local plan = { cityFeeder = true, cargo = cargo,
      townId = line.sourceTownId, parentId = line.parentAirLineId,
      parentMode = line.cityParentMode, airportTile = line.originB,
      sourceStop = line.stationA, hubStop = line.stationB, depot = line.depot,
      monthly = production,
      residual = production,
      existingFeederId = line.lineId };
  /* The extra bus competes like any purchase: its marginal fundScore. */
  if (OpexCityFeederScore(owner, plan, engine.id, AIEngine.GetPrice(engine.id),
      live, line.cityCycleDays) <= 0) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "score live=" + live
        + " monthly=" + plan.monthly + " profit=" + plan.marginalProfit);
    return false;
  }
  plan.cityOwner <- owner;
  plan.sourceStock <- stock;
  OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, false);
  local r = OpexAirportFeederBuild(owner._catalog, owner._lines, plan, null, true);
  if (!r.ok) {
    if (DECISION_LOG) OpexCityFeederExpandSkip(line, "build build_reason=" + r.reason);
    return false;
  }
  line.cityDemand = plan.production;
  line.vehicles.append(r.vehicle);
  line.trains = live + 1; line.vehCount = live + 1;
  line.predTrains = live + 1;
  OpexSaveProjectionDrop(owner, line);
  /* Do not discard the ticket until the vehicle has an active owner. */
  for (local i = owner._lines.len() - 1; i >= 0; i--) {
    if (owner._lines[i] == plan.recoveryTicket) {
      if ("_prepareSaveRemoval" in owner) owner._prepareSaveRemoval(i);
      owner._lines.remove(i);
      break;
    }
  }
  OpexSaveProjectionDrop(owner, plan.recoveryTicket);
  owner._bumpLayerRevision("lines", false);
  if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=expand line=" + line.lineId
      + " live=" + (live + 1) + " waiting=" + stock.waiting + " room=" + stock.room
      + " loading=" + stock.loading + " cycle_days=" + line.cityCycleDays
      + " cycle_origin=measured"
      + " capacity=" + line.capacity + " score=" + plan.fundScore);
  return true;
}

function OpexCityFeederMaintain(owner, year)
{
  local index = {};
  foreach (line in owner._lines) {
    if (line == null || !("lineId" in line)) continue;
    if (line.lineId in index) index[line.lineId].append(line);
    else index.rawset(line.lineId, [line]);
  }
  OPS_PARENT_INDEX = index;
  local worked = false;
  try { worked = OpexCityFeederMaintainScan(owner, year); }
  catch (err) {
    OPS_PARENT_INDEX = null;
    throw err;
  }
  OPS_PARENT_INDEX = null;
  return worked;
}

function OpexCityFeederMaintainScan(owner, year)
{
  /* Do not mutate the active array while iterating it. */
  local feeders = [];
  foreach (line in owner._lines)
    if (line != null && ("purpose" in line) && line.purpose == "city_feeder"
        && !line.scrapping) feeders.append(line);
  foreach (line in feeders) {
    local hub = AIStation.GetStationID(line.stationB);
    if (!AIStation.IsValidStation(hub)
        || OpexCityFeederParent(owner._lines, line.parentAirLineId, hub, line.cargo) == null) {
      owner._triggerScrapLine(line, "city_feeder_parent_missing");
      OpexSaveProjectionDrop(owner, line);
      continue;
    }
    /* Only the log and the annual snapshot need a scan of the parent's vehicles. */
    local due = year >= line.year + 2 && (!("cityReviewYear" in line) || line.cityReviewYear < year);
    local parentProfit = (DECISION_LOG || due)
        ? OpexCityFeederParentProfit(owner._lines, line.parentAirLineId) : null;
    if (DECISION_LOG) {
      local feederProfit = 0;
      foreach (v in line.vehicles)
        if (AIVehicle.IsValidVehicle(v)) feederProfit += AIVehicle.GetProfitLastYear(v);
      local parentResidual = OpexCityFeederResidual(owner._lines, line.parentAirLineId, hub, line.cargo);
      local stats = OpexCityFeederParentStats(owner._lines, line.parentAirLineId, hub, line.cargo);
      OpexDecide("CITY_FEEDER", "action=review line=" + line.lineId
          + " feeder_profit_last_year=" + feederProfit
          + " parent_profit_last_year=" + parentProfit
          + " parent_profit_before=" + line.cityParentProfitBefore
          + " parent_residual_before=" + line.cityParentResidualBefore
          + " parent_residual_now=" + parentResidual
          + " parent_load_before=" + line.cityParentLoadBefore
          + " parent_cap_before=" + line.cityParentCapacityBefore
          + " parent_load_now=" + stats.load + " parent_cap_now=" + stats.cap
          + " parent_samples_now=" + stats.samples
          + " transfer_observed=" + (line.cityTransferObserved ? 1 : 0));
    }
    /* A whole calendar year after commissioning, and only once/year. The
     * parent profit is reported, never used to retire a feeder. */
    if (due) {
      line.cityReviewYear <- year;
      local validRotation = ("cityLastStatsYear" in line) && line.cityLastStatsYear == year - 1
          && line.cityLastStatsLegs > 0;
      if (validRotation && !line.cityLastStatsTransfer) {
        owner._triggerScrapLine(line, "city_feeder_no_transfer");
        OpexSaveProjectionDrop(owner, line);
        continue;
      }
      line.cityParentProfitBefore = parentProfit;
      OpexSaveProjectionDrop(owner, line);
    }
    OpexCityFeederSellPending(owner, line);
    if (OpexCityFeederExpand(owner, line, hub, year)) return true;
  }
  return false;
}

/* Monthly attempt, from the refleet task. Every terminal outcome (budget
 * refusal, empty scan, build tried) closes the month; only an opcode
 * deferral retries at the next refleet. */
function OpexCityFeederOrdinaryTry(owner, year)
{
  if (!OpexCityFeederEnabled() || owner == null || owner._lines == null
      || owner._catalog == null) return false;
  local month = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
  local scan = OPEX_CITY_FEEDER_SCAN;
  if (DECISION_LOG && month != OPEX_CITY_FEEDER_SEEN_MONTH) {
    OPEX_CITY_FEEDER_SEEN_MONTH = month;
    OpexDecide("CITY_FEEDER_TICK", "month=" + month
        + " scan=" + (scan == null ? 0 : (scan.done ? 2 : 1))
        + " closed=" + (month == OPEX_CITY_FEEDER_MONTH ? 1 : 0)
        + " ops=" + AIController.GetOpsTillSuspend());
  }
  if (scan != null) {
    if (!scan.done || AIController.GetOpsTillSuspend() < 4000) {
      if (DECISION_LOG && scan.done && AIController.GetOpsTillSuspend() < 4000
          && month != OPEX_CITY_FEEDER_OPS_DEFER_MONTH) {
        OPEX_CITY_FEEDER_OPS_DEFER_MONTH = month;
        OpexDecide("CITY_FEEDER", "action=ops_defer month=" + month
            + " stage=finish ops=" + AIController.GetOpsTillSuspend());
      }
      return false;
    }
    local p = scan.plan;
    local diag = scan.diag;
    local logPlan = (p != null || scan.plansEmitted == 0);
    if (DECISION_LOG) {
      if (logPlan) {
        local pCargo = p == null ? "none" : AICargo.GetCargoLabel(p.cargo);
        local pMode = p == null ? "none" : p.parentMode;
        local pNewHub = p != null && p.newHub ? 1 : 0;
        local pNewDepot = p != null && ("newDepot" in p) && p.newDepot ? 1 : 0;
        OpexDecide("CITY_FEEDER", "action="
            + (p == null ? "scan_none" : "scan_plan") + " month=" + scan.month
            + " live_parent=" + diag.liveParent + " instant_samples=" + diag.instantSamples
            + " residual=" + diag.residual + " hub_sites=" + diag.hubSites
            + " uncovered=" + diag.uncovered + " demand=" + diag.demand
            + " bay=" + diag.bay + " path=" + diag.path
            + " visited=" + scan.next + " no_invalid=" + diag.noInvalid
            + " no_rail_plat=" + diag.noRailPlat + " no_parent_air=" + diag.noParentAir
            + " no_parent_rail=" + diag.noParentRail + " live_air=" + diag.liveAir
            + " live_rail=" + diag.liveRail + " no_hub=" + diag.noHub
            + " no_source=" + diag.noSource + " no_feasible=" + diag.noFeasible
            + " no_depot=" + diag.noDepot
            + " raccord_tried=" + diag.raccordTried
            + " raccord_found=" + diag.raccordFound
            + " raccord_missing=" + diag.raccordMissing
            + " raccord_causes=" + OpexCityFeederRaccordCausesText(diag)
            + " bfs_fwd_budget=" + diag.bfsFwdBudget
            + " bfs_fwd_net=" + diag.bfsFwdNet
            + " bfs_fwd_end=" + diag.bfsFwdEnd
            + " bfs_fwd_net_new_hub=" + diag.bfsFwdNetNewHub
            + " bfs_net_nodes_sum=" + diag.bfsNetNodesSum
            + " bfs_net_nodes_max=" + diag.bfsNetNodesMax
            + " bfs_net_dist_sum=" + diag.bfsNetDistSum
            + " bfs_rev_budget=" + diag.bfsRevBudget
            + " bfs_rev_net=" + diag.bfsRevNet
            + " bfs_budget_dist_sum=" + diag.bfsBudgetDistSum
            + " bfs_budget_dist_max=" + diag.bfsBudgetDistMax
            + " bfs_budget_dist_min=" + diag.bfsBudgetDistMin
            + " plan_cargo=" + pCargo
            + " plan_mode=" + pMode + " plan_new_hub=" + pNewHub
            + " plan_new_depot=" + pNewDepot
            + " targets=" + scan.targets.len() + " slices=" + scan.slices
            + " days=" + (AIDate.GetCurrentDate() - scan.started));
      }
    }
    if (p == null) {
      OPEX_CITY_FEEDER_SCAN = null;
      if (scan.builtCount == 0) OPEX_CITY_FEEDER_MONTH = month;
      return false;
    }
    scan.plansEmitted++;
    scan.plan = null;
    scan.done = false;
    scan.current = null;
    scan.started = AIDate.GetCurrentDate();
    scan.slices = 0;
    OpexCityFeederResetDiag(diag);
    p.cityOwner <- owner;
    local built = OpexAirportFeederTryNewSource(owner, year, p);
    if (built) {
      scan.builtCount++;
      scan.covered = OpexCityFeederCoverage();
    }
    return built;
  }
  if (month == OPEX_CITY_FEEDER_MONTH) return false;
  if (AIController.GetOpsTillSuspend() < 4000) {
    if (DECISION_LOG && month != OPEX_CITY_FEEDER_OPS_DEFER_MONTH) {
      OPEX_CITY_FEEDER_OPS_DEFER_MONTH = month;
      OpexDecide("CITY_FEEDER", "action=ops_defer month=" + month
          + " stage=entry ops=" + AIController.GetOpsTillSuspend());
    }
    return false;
  }
  OpexCityFeederRoadStopAudit();
  if (OpexAirportFeederRecover(owner)) {
    OPEX_CITY_FEEDER_MONTH = month;
    if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=recover_defer month=" + month);
    return false;
  }
  if (OpexCityFeederMaintain(owner, year)) {
    return true;
  }
  if (AIController.GetOpsTillSuspend() < 4000) {
    if (DECISION_LOG && month != OPEX_CITY_FEEDER_OPS_DEFER_MONTH) {
      OPEX_CITY_FEEDER_OPS_DEFER_MONTH = month;
      OpexDecide("CITY_FEEDER", "action=ops_defer month=" + month
          + " stage=post_maintain ops=" + AIController.GetOpsTillSuspend());
    }
    return false;
  }
  /* Budget before scan: a quote that cannot be paid needs no site. */
  local cheapest = OpexCityFeederMinimumQuote(owner._catalog);
  if (cheapest == null || !OpexCityFeederCanSpend(owner, cheapest.engine, cheapest.quote)) {
    OPEX_CITY_FEEDER_MONTH = month;
    if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=budget_defer month=" + month
        + " quote=" + (cheapest == null ? -1 : cheapest.quote));
    return false;
  }
  OPEX_CITY_FEEDER_SCAN = OpexCityFeederScanStart(owner, month);
  if (OPEX_CITY_FEEDER_SCAN == null) {
    OPEX_CITY_FEEDER_MONTH = month;
    if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=scan_null month=" + month);
  } else if (DECISION_LOG) OpexDecide("CITY_FEEDER", "action=scan_start month=" + month
      + " targets=" + OPEX_CITY_FEEDER_SCAN.targets.len());
  return false;
}
