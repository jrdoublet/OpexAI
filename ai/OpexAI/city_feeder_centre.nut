// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* FEEDERS-CENTRE (14/12/2026). Town-centre feeder network in the form of
 * AAAHogEx's TownBus transfer routes (ai/AAAHogEx-115). Loaded by
 * OpexLoadBusDistrictSettings before installing the scheduler hooks.
 *
 * Form. For each town hub (an airport, or a passenger or mail rail station)
 * of a live air or rail line, for passengers then mail (route.nut:4054-4077):
 * two drive-through stops near the town centre (road.nut:1356-1399), one
 * direct transfer line per stop to the hub (road.nut:1683-1785) and two
 * vehicles at opening (road.nut:1546, route.nut:2990-2998); then one more
 * vehicle when a whole vehicle load waits at the stop. No coverage test
 * against our own stations, no per-line profit gate. The cash protections
 * are the treasury of the projects, the loan and the air portfolio
 * (OpexCityFeederCentreReserve).
 *
 * State. On lines only, hence saved with them (persist.nut,
 * OpexSaveProjectLine): `centre` on a feeder line of this form and, on the
 * parent line, one signed date per end and cargo (cityCentrePaxA, ...):
 * > 0 equipped that day, < 0 refused that day. The pass keeps no cursor:
 * after a load it walks the lines again and finds the same dates.
 *
 * The pass is its own bounded loop (OpexCityFeederCentreRun): it does not
 * use the ordinary scan (OPEX_CITY_FEEDER_SCAN) and runs whatever its state.
 * One call walks every line to the end, whatever is left of the tick. */

/* road.nut:1460: Rectangle.Center(centre, 6). */
const CENTRE_FEEDER_HALF_SIDE = 6;
/* road.nut:1463-1465: first stop valued by |Manhattan distance to the centre - 3|. */
const CENTRE_FEEDER_FIRST_RING = 3;
/* road.nut:1472-1474: second stop penalised by max(7 - Chebyshev distance to the first, 0). */
const CENTRE_FEEDER_PAIR_GAP = 7;
/* road.nut:1356-1399: FindFirstStations returns a pair, both are built. */
const CENTRE_FEEDER_PAIR = 2;
/* route.nut:2990-2998: BuildVehicleFirst builds one vehicle and clones it once. */
const CENTRE_FEEDER_OPENING = 2;
/* road.nut:1487: a tile whose catchment acceptance is 8 or less is skipped. */
const CENTRE_FEEDER_REJECT_UP_TO = 8;
/* road.nut:1250-1251: CheckRetry waits 365 days. */
const CENTRE_FEEDER_RETRY_DAYS = 365;
OPEX_AIRPORT_SHUTTLE_ACCESS <- false;
OPEX_AIRPORT_ROAD_ACCESS <- false;
/* road.nut:1166-1168: without distant-join spreading, above 1300 inhabitants. */
const CENTRE_FEEDER_TOWN_POPULATION = 1300;

/* Transient, never saved. month: month of the last walk; backlog: the due
 * ends it left to the next call (one town per call); the month is closed
 * when it left none. fleetMonth, recovered: month of the last fleet sweep
 * and of the last recovery check.
 * broke: the transient refusal of the walk ("loan", "cash", "slots"), which
 * ends its purchases; loan: the loan stood first in the last reserve.
 * offers: the air offers, read once per call; spending: the mark of a
 * centre transaction for OpexCityFeederCentrePriority. The rest is what the
 * closing line says: outcome and counters of the walk, date of the last
 * closing line (closed) and calls that could not walk since (idle). */
OPEX_CITY_FEEDER_CENTRE <- { month = -1, backlog = 0, fleetMonth = -1, recovered = -1,
    broke = null, loan = false, worked = false, spending = false, offers = null,
    outcome = null, units = 0, fleet = 0, due = 0, towns = 0, deferred = 0,
    closed = -1, idle = 0 };

/* AAAHogEx's window: Rectangle.Center keeps an exclusive far corner at
 * centre + 6 + 1, clipped to 1 .. size - 2 (tile.nut:981-991), and
 * FindFirstStations hands it to the inclusive AITileList.AddRectangle
 * (road.nut:1460-1462): x - 6 .. x + 7 and y - 6 .. y + 7. */
function OpexCityFeederCentreWindow(center)
{
  local cx = AIMap.GetTileX(center), cy = AIMap.GetTileY(center);
  local w = { x0 = cx - CENTRE_FEEDER_HALF_SIDE, y0 = cy - CENTRE_FEEDER_HALF_SIDE,
      x1 = cx + CENTRE_FEEDER_HALF_SIDE + 1, y1 = cy + CENTRE_FEEDER_HALF_SIDE + 1 };
  if (w.x0 < 1) w.x0 = 1;
  if (w.y0 < 1) w.y0 = 1;
  if (w.x1 > AIMap.GetMapSizeX() - 2) w.x1 = AIMap.GetMapSizeX() - 2;
  if (w.y1 > AIMap.GetMapSizeY() - 2) w.y1 = AIMap.GetMapSizeY() - 2;
  return w;
}

/* Road tiles of the window, valued by |Manhattan distance to the centre - 3|
 * and sorted ascending (road.nut:1463-1466). The engine breaks equal values
 * by ascending tile index (script_list.cpp, ScriptListSorterValueAscending),
 * for this list as for AAAHogEx's. Only road tiles are kept: FindStationTile
 * skips every other tile (road.nut:1487), so their absence changes neither
 * the order nor the choice. */
function OpexCityFeederCentreRing(center, w)
{
  local ring = AIList();
  for (local y = w.y0; y <= w.y1; y++) {
    for (local x = w.x0; x <= w.x1; x++) {
      local tile = AIMap.GetTileIndex(x, y);
      if (!AIRoad.IsRoadTile(tile)) continue;
      local d = AIMap.DistanceManhattan(tile, center) - CENTRE_FEEDER_FIRST_RING;
      ring.AddItem(tile, d < 0 ? -d : d);
    }
  }
  ring.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  return ring;
}

/* Order of the second stop: the same value plus max(7 - Chebyshev distance
 * to the first stop, 0) (road.nut:1471-1475). The first stop stays in the
 * list, as in AAAHogEx: when it comes out again, there is no pair. */
function OpexCityFeederCentreSecondRing(ring, first)
{
  local second = AIList();
  for (local tile = ring.Begin(); !ring.IsEnd(); tile = ring.Next()) {
    local gap = CENTRE_FEEDER_PAIR_GAP - AIMap.DistanceMax(tile, first);
    second.AddItem(tile, ring.GetValue(tile) + (gap > 0 ? gap : 0));
  }
  second.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  return second;
}

/* First tile of the list that takes a drive-through stop (FindStationTile,
 * road.nut:1483-1503): its catchment accepts the cargo (acceptance above 8),
 * roads without a company owner first, then any owner, and never a tile
 * used by one of our lines (OpexCityFeederCentreUsed). AAAHogEx's second
 * walk tests every tile again; the unowned ones fail again, so walking the
 * owned ones only gives the same tile. Differences: the stop is tested with
 * the cargo's own stop type and from a connected road neighbour (+x, -x,
 * +y, -y), which the path proof and the builder need; AAAHogEx tests a bus
 * stop towards +x then +y. No test of our own coverage. */
function OpexCityFeederCentreSite(ring, cargo, vehType, radius, roadType, used, rejectUpTo)
{
  foreach (unowned in [true, false]) {
    for (local tile = ring.Begin(); !ring.IsEnd(); tile = ring.Next()) {
      if ((AITile.GetOwner(tile) == AICompany.COMPANY_INVALID) != unowned) continue;
      if (AITile.GetCargoAcceptance(tile, cargo, 1, 1, radius)
          <= rejectUpTo || (tile in used)) continue;
      foreach (front in OpexAirportFeederRoadFronts(tile, roadType))
        if (OpexCityFeederSourceSite(tile, front, vehType, AIStation.STATION_NEW,
            radius, true)) return { tile = tile, front = front };
    }
  }
  return null;
}

/* The stops to build for one cargo: AAAHogEx's pair (FindFirstStations and
 * _BuildBusStops, road.nut:1356-1363, 1459-1481), or its second stop alone
 * when one of our feeder stops already stands in the window (first >= 0).
 * null: no first site. Empty: the second site is missing or is the first
 * again, and AAAHogEx then builds neither stop. */
function OpexCityFeederCentrePair(center, w, cargo, roadType, first, used)
{
  local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(cargo));
  local vehType = AIRoad.GetRoadVehicleTypeForCargo(cargo);
  local ring = OpexCityFeederCentreRing(center, w);
  local sites = [];
  if (first < 0) {
    local s0 = OpexCityFeederCentreSite(ring, cargo, vehType, radius, roadType, used,
        CENTRE_FEEDER_REJECT_UP_TO);
    if (s0 == null) return null;
    sites.append(s0);
    first = s0.tile;
  }
  local s1 = OpexCityFeederCentreSite(OpexCityFeederCentreSecondRing(ring, first), cargo,
      vehType, radius, roadType, used, CENTRE_FEEDER_REJECT_UP_TO);
  if (s1 == null || s1.tile == first) return [];
  sites.append(s1);
  return sites;
}

/* The towns AAAHogEx equips for a transfer route: no TownBus under inflation
 * (road.nut:1106-1108); with distant-join stations the town must grow without
 * water or food (route.nut:4059-4063, place.nut:3116-3122), otherwise it may
 * also be larger than 1300 inhabitants (road.nut:1165-1172). AAAHogEx's
 * economy gate (road.nut:1140-1142, 1176-1178) is replaced by the air cash
 * protection below. */
function OpexCityFeederCentreTownOk(town)
{
  if (AIGameSettings.GetValue("economy.inflation") != 0) return false;
  local grows = AITown.GetCargoGoal(town, AICargo.TE_WATER) == 0
      && AITown.GetCargoGoal(town, AICargo.TE_FOOD) == 0;
  if (AIGameSettings.GetValue("station.distant_join_stations") != 0) return grows;
  return grows || AITown.GetPopulation(town) > CENTRE_FEEDER_TOWN_POPULATION;
}

/* Our feeder source stops of this town and cargo inside the window, in line
 * order, each with the hubs it already serves. An ordinary feeder stop in
 * the window counts as one of the pair: no second stop is built beside it.
 * Stops joined to the hub itself are not listed: they belong to the hub. */
function OpexCityFeederCentreStops(lines, town, cargo, w)
{
  local stops = [];
  local index = {};
  foreach (line in lines) {
    if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
        || line.scrapping || line.cargo != cargo || line.sourceTownId != town) continue;
    local tile = line.stationA;
    if (!AIMap.IsValidTile(tile) || !AIRoad.IsRoadStationTile(tile)
        || !AICompany.IsMine(AITile.GetOwner(tile))) continue;
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    if (x < w.x0 || x > w.x1 || y < w.y0 || y > w.y1) continue;
    if (!(tile in index)) {
      index.rawset(tile, stops.len());
      stops.append({ tile = tile, hubs = {} });
    }
    if (AIMap.IsValidTile(line.stationB))
      stops[index[tile]].hubs.rawset(AIStation.GetStationID(line.stationB), true);
  }
  return stops;
}

/* AAAHogEx's RoadRoute.IsUsedTile (road.nut:74-77, tested at road.nut:1490):
 * no new stop on a tile of its own road routes, that is their stops, their
 * depots and the tiles of their built paths (road.nut:408, 1395-1396,
 * 1417-1425). Our paths are not stored: for each feeder line of the town,
 * its stop, its depot with the depot's road front, and the shortest
 * existing road path from the stop to its hub stop, by the bounded search of
 * the route proof. A path beyond that search leaves the stop and the depot
 * marked. Lines of other towns and ordinary road lines are not read. */
function OpexCityFeederCentreUsed(lines, town)
{
  local used = {};
  foreach (line in lines) {
    if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
        || line.scrapping || line.sourceTownId != town) continue;
    local stop = line.stationA;
    if (!AIMap.IsValidTile(stop) || !AIRoad.IsRoadStationTile(stop)) continue;
    used.rawset(stop, true);
    if (AIMap.IsValidTile(line.depot) && AIRoad.IsRoadDepotTile(line.depot)) {
      used.rawset(line.depot, true);
      used.rawset(AIRoad.GetRoadDepotFrontTile(line.depot), true);
    }
    local from = AIRoad.IsDriveThroughRoadStationTile(stop) ? stop
        : OpexAirportFeederRoadFront(stop);
    local to = AIMap.IsValidTile(line.stationB) ? OpexAirportFeederRoadFront(line.stationB)
        : null;
    if (from == null || to == null) continue;
    local path = OpexRoadBfsPath(from, to, OPEX_AIRPORT_FEEDER_MAX_BFS);
    if (path == null) continue;
    foreach (edge in path) {
      used.rawset(edge.from, true);
      used.rawset(edge.to, true);
    }
  }
  return used;
}

/* Road depots of this town's feeder lines: AAAHogEx keeps one depot per
 * town network (road.nut:1568-1576, GetDepot), so a second stop first tries
 * the depot of the first. */
function OpexCityFeederCentreDepots(lines, town)
{
  local depots = [];
  foreach (line in lines) {
    if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
        || line.scrapping || line.sourceTownId != town
        || !AIMap.IsValidTile(line.depot) || !AIRoad.IsRoadDepotTile(line.depot)
        || !AICompany.IsMine(AITile.GetOwner(line.depot))) continue;
    local known = false;
    foreach (depot in depots) if (depot == line.depot) known = true;
    if (!known) depots.append(line.depot);
  }
  return depots;
}

/* Sans facade imposee, le BFS de OpexRoadBfsPath visite les memes voisins
 * pour toutes les destinations. Un echec laisse l'arbre complet dans la
 * limite de noeuds, y compris les voisins du dernier noeud depile.
 * Apres un succes l'arbre est partiel : le jeter avant tout essai de depot. */
function OpexCentreHubPath(search, src, dst, limit)
{
  if (!AIRoad.IsRoadTile(src) || !AIRoad.IsRoadTile(dst)) return null;
  local came = search.tree;
  if (came == null) {
    came = {};
    came.rawset(src, src);
    local queue = [src];
    local width = AIMap.GetMapSizeX();
    local dirs = [1, -1, width, -width];
    for (local head = 0; head < queue.len() && head < limit; head++) {
      local tile = queue[head];
      foreach (d in dirs) {
        local next = tile + d;
        // IsRoadTile inclut IsValidTile (script_road.cpp:36-38).
        if (next in came || !AIRoad.IsRoadTile(next)
            || !AIRoad.AreRoadTilesConnected(tile, next)) continue;
        came.rawset(next, tile);
        if (next == dst) break;
        queue.append(next);
      }
      if (dst in came) break;
    }
    search.tree = came;
  }
  if (!(dst in came)) return null;
  search.tree = null;
  local edges = [];
  for (local t = dst; t != src; t = came[t])
    edges.insert(0, { from = came[t], to = t });
  return edges;
}

/* Proofs of one stop on existing roads, with the bounded searches of the
 * ordinary scan (OpexCityFeederScanTile): front -> hub front and back, then
 * a depot reachable both ways, else a new depot site along the path.
 * AAAHogEx builds the missing road (road.nut:1773-1775); this does not. */
function OpexCityFeederCentreRoute(owner, town, tile, front, hubs)
{
  local roadType = owner._catalog.roadType;
  local route = { hub = null, edges = 0, depot = -1, depotFront = -1, newDepot = false,
      reason = "no_path" };
  /* The furthest proof that failed over the hub stops: 0 path, 1 return, 2 depot. */
  local depth = 0;
  local depots = null;
  local search = hubs.len() > 1 ? { tree = null } : null;
  foreach (h in hubs) {
    if (h.tile == tile || h.front == front) continue;
    local path = search == null ? OpexRoadBfsPath(front, h.front, OPEX_AIRPORT_FEEDER_MAX_BFS)
        : OpexCentreHubPath(search, front, h.front, OPEX_AIRPORT_FEEDER_MAX_BFS);
    if (path == null || path.len() == 0) {
      /* Journal only: the search budget, or a road network that does not join. */
      if (DECISION_LOG && depth == 0) route.reason = "no_path_" + OpexRoadBfsPathDiag(front,
          h.front, OPEX_AIRPORT_FEEDER_MAX_BFS).status;
      continue;
    }
    if (!OpexAirportFeederRoadReachable(h.front, front, roadType,
        OPEX_AIRPORT_FEEDER_MAX_BFS)) {
      if (depth < 1) { depth = 1; route.reason = "no_return"; }
      continue;
    }
    route.edges = path.len();
    if (depots == null) depots = OpexCityFeederCentreDepots(owner._lines, town);
    foreach (depot in depots) {
      if (OpexAirportFeederRoadReachable(depot, front, roadType, OPEX_AIRPORT_FEEDER_MAX_BFS)
          && OpexAirportFeederRoadReachable(front, depot, roadType,
              OPEX_AIRPORT_FEEDER_MAX_BFS)) {
        route.hub = h;
        route.depot = depot;
        return route;
      }
    }
    local site = OpexCityFeederFindDepot(path, { tile = tile, front = front },
        { tile = h.tile, front = h.front }, roadType);
    if (site == null) {
      depth = 2;
      route.reason = "no_depot";
      continue;
    }
    route.hub = h;
    route.depot = site.tile;
    route.depotFront = site.front;
    route.newDepot = true;
    return route;
  }
  return route;
}

/* Quote of one stop of the network with the terms of
 * OpexAirportFeederTryNewSource (airport_feeder_siting.nut:205-227): the
 * stop, a joined hub bay with its stub, a depot with its stub, and the
 * opening pair of vehicles (road.nut:1546, route.nut:2990-2998). */
function OpexCityFeederCentreQuote(catalog, cargo, engine, newStop, newHub, newDepot)
{
  local station = AIRoad.GetBuildCost(catalog.roadType,
      AIRoad.GetRoadVehicleTypeForCargo(cargo) == AIRoad.ROADVEHTYPE_BUS
          ? AIRoad.BT_BUS_STOP : AIRoad.BT_TRUCK_STOP);
  local stub = 2 * AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_ROAD);
  local quote = CENTRE_FEEDER_OPENING * AIEngine.GetPrice(engine);
  if (newStop) quote += station;
  if (newHub) quote += station + stub;
  if (newDepot) quote += AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_DEPOT) + stub;
  return quote;
}

function OpexCityFeederCentreIsAir(project)
{
  return project != null && ("mode" in project)
      && (project.mode == "air" || project.mode == "fleet");
}

/* Total order: best rank first, then the stable project key. The walk below
 * therefore does not depend on the iteration order of the tables read. */
function OpexCityFeederCentreOfferCmp(a, b)
{
  if (a.rank != b.rank) return a.rank < b.rank ? 1 : -1;
  return a.key < b.key ? -1 : (a.key > b.key ? 1 : 0);
}

/* Live air openings (mode "air") and air reinforcements (mode "fleet") with
 * a positive rank: a centre feeder is not priced, it ranks below each of
 * them. Same liveness filter and full quotes as the ordinary reserve
 * (OpexCityFeederRankAhead). Read once per pass call: no other code of the
 * AI runs meanwhile, so only the cash can change. The portfolio stays
 * unknown, and reserves all the cash, until it has been read to the end:
 * also for a call that would re-enter while the selection is refreshed
 * (the guard of OpexCityFeederPriorityCapital). */
function OpexCityFeederCentreOffers(owner)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  if (st.offers != null) return st.offers;
  local offers = { order = [], cheapest = null, unknown = true };
  st.offers = offers;
  if (MODE_AIR) {
    OpexEnsureSelection(owner);
    local projects = owner._projects;
    /* As in the ordinary reserve: an unknown portfolio is not an empty one. */
    if (projects == null) return offers;
    local kDec = OpexGetCachedDiscountFactor();
    local ahead = {};
    if (("best" in projects) && projects.best != null)
      foreach (project in projects.best)
        if (OpexCityFeederCentreIsAir(project))
          OpexCityFeederRankAhead(owner, project, 0.0, kDec, ahead);
    /* Bit 4 of air_town_shuttle: the offers the selection retained are the
     * next openings; the rest of the catalogue has no date. A deep catalogue
     * always costs more than the cash: 1 584 projects against 39.5 M, and
     * every feeder refused. It is still read when nothing was retained, for
     * its cheapest offer. */
    local whole = !(AIR_TOWN_SHUTTLE & 4);
    local retained = ahead.len() > 0;
    if ((whole || !retained) && ("candidateGroups" in projects)
        && projects.candidateGroups != null)
      foreach (key, group in projects.candidateGroups)
        foreach (project in group)
          if (OpexCityFeederCentreIsAir(project))
            OpexCityFeederRankAhead(owner, project, 0.0, kDec, ahead);
    foreach (key, entry in ahead) {
      if (whole || retained)
        offers.order.append({ key = key, cost = entry.cost, rank = entry.rank });
      if (offers.cheapest == null || entry.cost < offers.cheapest) offers.cheapest = entry.cost;
    }
    offers.order.sort(OpexCityFeederCentreOfferCmp);
  }
  offers.unknown = false;
  return offers;
}

/* The cash protections of the form. A centre feeder is not priced: it
 * ranks below every project of the company, those to come included.
 *
 * The treasury of the projects first. The openings to come are not in the
 * portfolio: air plans are published a few at a time and the selection
 * buys the best one the cash affords, so their quotes are not known and any
 * cash taken changes the next choice. What the company keeps for them is
 * LOAN_REPAY_FLOOR: it does not even repay its loan from it
 * (capital.nut:12-60). And while it borrows, capital is what bounds its
 * network (air_trip.nut:276-278) and every month repays the loan from all
 * the cash above that floor. A centre feeder therefore takes only what
 * would be left once the loan is repaid with the floor kept: the rule of
 * the mail aircraft, with the floor kept once
 * the loan is repaid as well. The portfolio is not read for a refusal this
 * already decides.
 *
 * Then capital engaged by in-flight builds (OpexCityFeederEngagedCapital)
 * and the selection's own greedy walk, on air offers only: each offer that
 * still fits the cash keeps its full quote. When none fits, the company is
 * saving for one: the cheapest must stay affordable after the feeder (the
 * rule of OpexCityFeederGrowthAirReady, extended to
 * reinforcements), which defers the feeder. */
function OpexCityFeederCentreReserve(owner)
{
  local cash = OpexAvailableCapital();
  if (owner == null) return cash;
  local st = OPEX_CITY_FEEDER_CENTRE;
  local loan = AICompany.GetLoanAmount();
  st.loan = loan > 0;
  local need = OpexCityFeederEngagedCapital(owner) + LOAN_REPAY_FLOOR + loan;
  if (need >= cash) return need;
  local offers = OpexCityFeederCentreOffers(owner);
  if (offers.unknown) return cash;
  local kept = 0;
  foreach (entry in offers.order) {
    if (need + entry.cost > cash) continue;
    need += entry.cost;
    kept++;
  }
  if (kept == 0 && offers.cheapest != null) need += offers.cheapest;
  return need;
}

/* true when the quote fits the cash left by the reserve above and by the
 * operating reserve of every feeder (OpexCityFeederCanSpend). A refusal
 * ends every purchase of the walk: the reserve is the expensive part and
 * cash does not turn within a month. Its name says which protection stood
 * first: "loan" while the company borrows, "cash" otherwise. */
function OpexCityFeederCentreSpend(owner, engine, quote)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  if (st.broke != null) return false;
  if (!OpexCityFeederCanSpend(owner, engine, quote, false, 0.0)) {
    st.broke = st.loan ? "loan" : "cash";
    if (DECISION_LOG) OpexDecide("CENTRE_FEEDER", "action=reserve reason=" + st.broke
        + " quote=" + quote + " cash=" + OpexAvailableCapital()
        + " need=" + OpexCityFeederCentreReserve(owner)
        + " offers=" + (st.offers == null ? "none" : st.offers.order.len()));
  }
  return st.broke == null;
}

function OpexCityFeederCentreNote(action, reason, town, cargo, detail, mark)
{
  OpexDecide("CENTRE_FEEDER", "action=" + action + " reason=" + reason + " town=" + town
      + " cargo=" + (cargo < 0 ? "none" : AICargo.GetCargoLabel(cargo)) + detail
      + " ops=" + OpexOpsMeasureEnd(mark));
}

/* Ordinary plans keep the ordinary score. A centre plan has no profit gate:
 * it is admitted by its form, with rank 0 against the portfolio. */
function OpexCityFeederScore(owner, plan, engine, quote, live = 0, cycleDays = 0)
{
  if (!("centre" in plan) || !plan.centre)
    return OpexCityFeederOrdinaryScore(owner, plan, engine, quote, live, cycleDays);
  plan.fundScore <- 0.0;
  plan.marginalProfit <- 0;
  plan.scoreEngine <- engine;
  plan.scoreQuote <- quote;
  plan.scoreLive <- live;
  plan.scoreCycle <- cycleDays;
  return 1.0;
}

/* Admission of a centre plan: the ownership and parent checks of
 * OpexCityFeederAdmission, without its demand, residual, stock and score
 * gates and without reading our own coverage. The recorded production is
 * the town's measured production shared by the producers of the stop's
 * catchment (OpexCityFeederMonthly). */
function OpexCityFeederAdmission(catalog, lines, plan, sourceStation, owner = null)
{
  if (!("centre" in plan) || !plan.centre)
    return OpexCityFeederOrdinaryAdmission(catalog, lines, plan, sourceStation, owner);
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
  if (!("parentStats" in plan)) {
    local radius = AIStation.GetCoverageRadius(OpexCityFeederStationType(plan.cargo));
    local monthly = OpexCityFeederMonthly(plan.townId, plan.cargo,
        AITile.GetCargoProduction(plan.sourceStop, plan.cargo, 1, 1, radius), radius);
    plan.production <- monthly;
    plan.monthly = monthly;
    plan.residual = monthly;
    plan.parentStats <- OpexCityFeederParentStats(lines, plan.parentId, hub, plan.cargo);
  }
  return true;
}

function OpexCityFeederPriorityCapital(owner, completing = false, score = null)
{
  if (!OPEX_CITY_FEEDER_CENTRE.spending)
    return OpexCityFeederOrdinaryPriority(owner, completing, score);
  return OpexCityFeederCentreReserve(owner);
}

/* The centre pass sizes these fleets; the ordinary extension, with
 * its profit gate, leaves them alone. */
function OpexCityFeederExpand(owner, line, hub, year)
{
  if (("centre" in line) && line.centre) return false;
  return OpexCityFeederOrdinaryExpand(owner, line, hub, year);
}

/* AAAHogEx's ExistsWaiting for a town transfer route (route.nut:3012-3026):
 * one vehicle standing still, crashed ones aside, and no vehicle is added. */
function OpexCityFeederCentreStationary(line)
{
  foreach (v in line.vehicles)
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED
        && AIVehicle.GetCurrentSpeed(v) == 0) return true;
  return false;
}

/* AAAHogEx's fleet ceiling of a road route, by the branch of GetMaxVehicles
 * that reads the vehicle itself (route.nut:2386-2398) and
 * EstimateMaxVehicles (route.nut:2374-2380): one departure per day
 * (GetStationDateSpan, route.nut:2405-2406) over the round trip, or one
 * vehicle length per sixteenth of tile over distance + 4 tiles, plus 2.
 * Cruise speed: the engine's, halved towards its reliability when vehicles
 * break down (main.nut:4395-4397), under the road type's limit
 * (road.nut:370-372). */
function OpexCityFeederCentreMaxVehicles(line, roadType)
{
  local sample = -1;
  foreach (v in line.vehicles)
    if (sample < 0 && AIVehicle.IsValidVehicle(v)) sample = v;
  if (sample < 0) return 1;
  local length = AIVehicle.GetLength(sample);
  if (length <= 0) length = 8;
  local engine = AIVehicle.GetEngineType(sample);
  local reliability = AIGameSettings.GetValue("difficulty.vehicle_breakdowns") >= 1
      ? AIEngine.GetReliability(engine) : 100;
  local speed = AIEngine.GetMaxSpeed(engine) * (100 + reliability) / 200;
  if (speed < 4) speed = 4;
  local limit = AIRoad.GetMaxSpeed(roadType) / 2;
  if (limit >= 1 && limit < speed) speed = limit;
  local days = line.distance * 664 / speed / 24;
  local byTime = days * 2 + 1;
  local bySpace = (line.distance + 4) * 16 / length;
  return (byTime < bySpace ? byTime : bySpace) + 2;
}

/* One more vehicle on an existing line, with the transaction of
 * OpexCityFeederExpand: recovery ticket, shared build (validation, slot,
 * cash, refit, transfer orders), then publication on the line. */
function OpexCityFeederCentreAddVehicle(owner, line, year, action, reason, mark)
{
  local cargo = line.cargo;
  local engine = (cargo in owner._catalog.roadEngineByCargo)
      ? owner._catalog.roadEngineByCargo[cargo] : null;
  if (engine == null || !("id" in engine)) return false;
  local price = AIEngine.GetPrice(engine.id);
  if (!OpexCityFeederCentreSpend(owner, engine.id, price)) {
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", OPEX_CITY_FEEDER_CENTRE.broke,
        line.sourceTownId, cargo, " line=" + line.lineId + " for=" + action, mark);
    return false;
  }
  local live = 0;
  foreach (v in line.vehicles) if (AIVehicle.IsValidVehicle(v)) live++;
  local plan = { cityFeeder = true, centre = true, cargo = cargo,
      townId = line.sourceTownId, parentId = line.parentAirLineId,
      parentMode = line.cityParentMode, airportTile = line.originB,
      sourceStop = line.stationA, hubStop = line.stationB, depot = line.depot,
      monthly = 0, residual = 0, existingFeederId = line.lineId };
  plan.cityOwner <- owner;
  OpexCityFeederScore(owner, plan, engine.id, price, live, line.cityCycleDays);
  OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, false);
  local r = OpexAirportFeederBuild(owner._catalog, owner._lines, plan, null, true);
  if (!r.ok) {
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", "build", line.sourceTownId, cargo,
        " line=" + line.lineId + " for=" + action + " build_reason=" + r.reason, mark);
    return false;
  }
  line.cityDemand = plan.production;
  line.vehicles.append(r.vehicle);
  line.trains = live + 1;
  line.vehCount = live + 1;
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
  if (DECISION_LOG) OpexCityFeederCentreNote(action, reason, line.sourceTownId, cargo,
      " line=" + line.lineId + " vehicle=" + r.vehicle + " live=" + (live + 1), mark);
  return true;
}

/* Monthly fleet step of one centre line. Sale and reduction are the
 * ordinary rules. One more vehicle when a whole vehicle load waits beyond
 * the room of the vehicles loading (OpexCityFeederNeedsExpansion), once the
 * line has delivered (cityTransferObserved), while no vehicle stands still
 * and under AAAHogEx's ceiling. No measured cycle, no score. */
function OpexCityFeederCentreFleet(owner, line, year)
{
  if (DECISION_LOG) OpexCityFeederWaitTrace(line);
  OpexCityFeederSellPending(owner, line);
  if (("citySellPending" in line) && line.citySellPending >= 0) return false;
  local capacity = line.capacity;
  if (capacity <= 0 || !AIRoad.IsRoadDepotTile(line.depot)) return false;
  local live = 0;
  foreach (v in line.vehicles) if (AIVehicle.IsValidVehicle(v)) live++;
  local stock = OpexCityFeederSourceStock(line);
  if (OpexCityFeederReduce(owner, line, stock, live)) return true;
  if (!OpexCityFeederNeedsExpansion(stock, capacity, line, owner)) return false;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local refusal = !line.cityTransferObserved ? "no_transfer"
      : OpexCityFeederCentreStationary(line) ? "stationary"
      : live >= OpexCityFeederCentreMaxVehicles(line, owner._catalog.roadType) ? "max_vehicles"
      : null;
  if (refusal != null) {
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", refusal, line.sourceTownId, line.cargo,
        " line=" + line.lineId + " for=clone live=" + live + " waiting=" + stock.waiting
        + " room=" + stock.room + " capacity=" + line.capacity, mark);
    return false;
  }
  return OpexCityFeederCentreAddVehicle(owner, line, year, "clone", "stock", mark);
}

/* A line from a feeder stop that already exists to a hub it does not serve
 * yet: the hub part of OpexAirportFeederTryNewSource, then the shared build
 * and registration. The ticket of a failure is cleaned by the monthly
 * OpexAirportFeederRecover. */
function OpexCityFeederCentreLink(owner, year, plan, engine, quote)
{
  local catalog = owner._catalog;
  OpexCityFeederScore(owner, plan, engine, quote);
  if (!OpexCityFeederAdmission(catalog, owner._lines, plan, -1, owner)) return false;
  plan.newRoadEdges <- [];
  OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, false);
  if (plan.newHub) {
    if (!OpexCityFeederBuildHub(plan, AIRoad.GetRoadVehicleTypeForCargo(plan.cargo)))
      return false;
    OpexAirportFeederRecordRecovery(owner, plan, { vehicle = null }, year, false);
  }
  local r = OpexAirportFeederBuild(catalog, owner._lines, plan, null, true);
  if (!r.ok) return false;
  return OpexAirportFeederRegisterBuilt(owner, plan, r, year, false);
}

/* The line just registered: mark it, then the rest of the opening pair
 * (CENTRE_FEEDER_OPENING; the shared build bought the first vehicle). A
 * refused second vehicle leaves the first, as in AAAHogEx. The line was
 * appended by this call: the month's save projection, rebuilt by the main
 * loop only (persist.nut, _refreshSaveProjection), does not hold it. */
function OpexCityFeederCentreOpened(owner, plan, existing, hub, year, mark)
{
  local line = null;
  for (local i = owner._lines.len() - 1; i >= 0 && line == null; i--) {
    local candidate = owner._lines[i];
    if (candidate != null && ("lineId" in candidate) && candidate.lineId == plan.pendingLineId
        && ("purpose" in candidate) && candidate.purpose == "city_feeder") line = candidate;
  }
  if (line == null) return;
  line.centre <- true;
  if (DECISION_LOG) {
    if (!existing) OpexCityFeederCentreNote("stop", "new_stop", plan.townId, plan.cargo,
        " tile=" + plan.sourceStop + " hub=" + hub, mark);
    OpexCityFeederCentreNote("line", existing ? "existing_stop" : "new_stop", plan.townId,
        plan.cargo, " line=" + line.lineId + " stop=" + plan.sourceStop + " hub=" + hub
        + " hub_stop=" + plan.hubStop + " parent=" + plan.parentId, mark);
  }
  for (local n = 1; n < CENTRE_FEEDER_OPENING; n++)
    if (!OpexCityFeederCentreAddVehicle(owner, line, year, "vehicle", "opening", mark)) break;
}

/* Hub stops for this cargo. The search for a new joined bay reads every tile
 * around the station (OpexCityFeederHubSites): it runs once per hub and pass
 * call. While the hub has no stop of the cargo's type, the sites it found
 * stay the candidates of the other cargo and of the next stop, less those
 * built on since; each is tested again when it is built
 * (OpexCityFeederBuildHub). */
function OpexCityFeederCentreHubs(memo, anchor, hub, cargo, roadType)
{
  if (memo.sites == null
      || AITileList_StationType(hub, OpexCityFeederStationType(cargo)).Count() > 0) {
    local found = OpexCityFeederHubSites(anchor, hub, cargo, roadType);
    if (found.len() == 0 || found[0].newHub) memo.sites = found;
    return found;
  }
  local left = [];
  foreach (site in memo.sites) if (AITile.IsBuildable(site.tile)) left.append(site);
  return left;
}

/* One hub and one cargo. "done": both stops of the pair serve the hub.
 * "refused": something structural is missing (parent, hub stop, site,
 * path, depot, build). "defer": vehicle slots, loan or cash; nothing is
 * recorded, and the walk buys nothing more (st.broke). */
function OpexCityFeederCentreCargo(owner, line, anchor, hub, town, cargo, year, memo)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  local catalog = owner._catalog, lines = owner._lines;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local engine = (cargo >= 0 && (cargo in catalog.roadEngineByCargo))
      ? catalog.roadEngineByCargo[cargo] : null;
  /* route.HasCargo (route.nut:4055): the parent line carries this cargo here,
   * by the ordinary proof of a live parent (a running vehicle of the line
   * with room for the cargo and plain orders at the hub), on this line alone. */
  local reason = (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id))
      ? "engine"
      : OpexCityFeederParent([line], line.lineId, hub, cargo) == null ? "parent" : null;
  if (reason != null) {
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo, " hub=" + hub, mark);
    return "refused";
  }
  local center = AITown.GetLocation(town);
  local w = OpexCityFeederCentreWindow(center);
  local stops = OpexCityFeederCentreStops(lines, town, cargo, w);
  local todo = [];
  local served = 0;
  for (local i = 0; i < stops.len() && i < CENTRE_FEEDER_PAIR; i++) {
    if (hub in stops[i].hubs) served++;
    else todo.append({ tile = stops[i].tile, front = null, existing = true });
  }
  if (served >= CENTRE_FEEDER_PAIR) return "done";
  local newStop = stops.len() < CENTRE_FEEDER_PAIR;
  /* Transient gates before any search. The quote is the dearest form of one
   * stop, so no search is started for a stop that cash would refuse. */
  reason = !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1) ? "slots"
      : !OpexCityFeederCentreSpend(owner, engine.id, OpexCityFeederCentreQuote(catalog, cargo,
          engine.id, newStop, true, true)) ? st.broke : null;
  if (reason != null) {
    st.broke = reason;
    if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo, " hub=" + hub, mark);
    return "defer";
  }
  st.worked = true;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  if (newStop) {
    if (OPEX_AIRPORT_SHUTTLE_ACCESS && line.mode == "air"
        && !OpexAirportShuttleReady(owner, line, hub, town, cargo, engine.id, memo)) return "refused";
    /* The centre before the hub: its search is the cheap one of the two. */
    local sites = OpexCityFeederCentrePair(center, w, cargo, catalog.roadType,
        stops.len() > 0 ? stops[0].tile : -1, OpexCityFeederCentreUsed(lines, town));
    if (sites != null && sites.len() > 0) {
      foreach (site in sites) todo.append({ tile = site.tile, front = site.front,
          existing = false });
    } else if (stops.len() == 0) {
      /* Both stops or none (road.nut:1360-1363). */
      if (DECISION_LOG) OpexCityFeederCentreNote("skip", sites == null ? "no_site" : "no_pair",
          town, cargo, " hub=" + hub, mark);
      return "refused";
    } else reason = "no_pair";
  }
  local hubs = [];
  if (todo.len() > 0) {
    hubs = OpexCityFeederCentreHubs(memo, anchor, hub, cargo, catalog.roadType);
    if (hubs.len() == 0) {
      if (DECISION_LOG) OpexCityFeederCentreNote("skip", "no_hub", town, cargo, " hub=" + hub,
          mark);
      return "refused";
    }
  }
  local built = 0;
  foreach (n, item in todo) {
    if (n > 0) {
      /* The first build may have created the hub stop or spent the cash. */
      hubs = OpexCityFeederCentreHubs(memo, anchor, hub, cargo, catalog.roadType);
      if (hubs.len() == 0) { reason = "no_hub"; break; }
      local gate = !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1) ? "slots"
          : !OpexCityFeederCentreSpend(owner, engine.id, OpexCityFeederCentreQuote(catalog,
              cargo, engine.id, !item.existing, hubs[0].newHub, true)) ? st.broke : null;
      if (gate != null) {
        st.broke = gate;
        if (DECISION_LOG) OpexCityFeederCentreNote("skip", gate, town, cargo,
            " hub=" + hub + " built=" + built, mark);
        return "defer";
      }
    }
    local front = item.existing ? OpexAirportFeederRoadFront(item.tile) : item.front;
    if (front == null) { reason = "no_front"; continue; }
    local route = OpexCityFeederCentreRoute(owner, town, item.tile, front, hubs);
    if (route.hub == null) {
      if (!OPEX_AIRPORT_ROAD_ACCESS || item.existing || line.mode != "air"
          || !OpexAirportRoadAccess(owner, line, town, item, hubs, route)) {
        reason = route.reason;
        continue;
      }
      front = item.front;
    }
    /* An existing stop keeps to existing depots: no depot is built for it. */
    if (item.existing && route.newDepot) { reason = "no_depot"; continue; }
    local plan = { cityFeeder = true, centre = true, cargo = cargo, parentId = line.lineId,
        parentMode = line.mode, townId = town, airportTile = anchor,
        sourceStop = item.tile, sourceFront = front, hubStop = route.hub.tile,
        hubFront = route.hub.front, newHub = route.hub.newHub,
        production = 0, monthly = 0, residual = 0, depot = route.depot,
        roadEdges = route.edges, driveThrough = !item.existing };
    if (route.newDepot) {
      plan.depotFront <- route.depotFront;
      plan.newDepot <- true;
      if ("link" in route) {
        plan.newRoad <- true;
        plan.routeTrace <- route.link.routeTrace;
        plan.roadCost <- route.link.roadCost;
      }
    }
    plan.cityOwner <- owner;
    local ok = item.existing
        ? OpexCityFeederCentreLink(owner, year, plan, engine.id, OpexCityFeederCentreQuote(
            catalog, cargo, engine.id, false, route.hub.newHub, false))
        : OpexAirportFeederTryNewSource(owner, year, plan);
    if (!ok) { reason = "build"; continue; }
    built++;
    OpexCityFeederCentreOpened(owner, plan, item.existing, hub, year, mark);
  }
  if (served + built >= CENTRE_FEEDER_PAIR) return "done";
  if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason == null ? "partial" : reason,
      town, cargo, " hub=" + hub + " served=" + (served + built), mark);
  return "refused";
}

function OpexCityFeederCentreStateKey(pax, endB)
{
  return pax ? (endB ? "cityCentrePaxB" : "cityCentrePaxA")
      : (endB ? "cityCentreMailB" : "cityCentreMailA");
}

/* An end and cargo is due when it was never examined, or more than
 * 365 days after its last outcome, whatever it was (road.nut:1250-1251;
 * AAAHogEx also re-checks a served station at random, route.nut:2813-2823). */
function OpexCityFeederCentreDue(line, key, now)
{
  if (!(key in line)) return true;
  local date = line[key];
  return now > (date < 0 ? -date : date) + CENTRE_FEEDER_RETRY_DAYS;
}

function OpexCityFeederCentreEndDue(line, endB, now)
{
  return OpexCityFeederCentreDue(line, endB ? "cityCentrePaxB" : "cityCentrePaxA", now)
      || OpexCityFeederCentreDue(line, endB ? "cityCentreMailB" : "cityCentreMailA", now);
}

function OpexCityFeederCentreRecord(owner, line, key, value)
{
  if (key in line) line[key] = value;
  else line[key] <- value;
  OpexSaveProjectionDrop(owner, line);
}

/* One end of one parent line, passengers then mail. Returns "idle" when
 * nothing was due or nothing was searched, "defer" on a transient refusal,
 * "worked" after a search or a build. st.worked says whether a town was
 * searched, also before a refusal: it is the town of the call. */
function OpexCityFeederCentreHub(owner, line, endB, year, now)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  local catalog = owner._catalog;
  local keys = [OpexCityFeederCentreStateKey(true, endB),
      OpexCityFeederCentreStateKey(false, endB)];
  local due = [OpexCityFeederCentreDue(line, keys[0], now),
      OpexCityFeederCentreDue(line, keys[1], now)];
  if (!due[0] && !due[1]) return "idle";
  local anchor = endB ? line.stationB : line.stationA;
  local hub = AIMap.IsValidTile(anchor) ? AIStation.GetStationID(anchor) : -1;
  local town = AIStation.IsValidStation(hub) ? AIStation.GetNearestTown(hub) : -1;
  /* station.place instanceof TownCargo (route.nut:4055): the end is a town
   * station of ours, an airport or a rail platform. */
  local reason = !AITown.IsValidTown(town) ? "hub"
      : (line.mode == "air" ? !AIAirport.IsAirportTile(anchor)
          : !OpexAirportRailFeederPlatform(anchor, hub,
              AITileList_StationType(hub, AIStation.STATION_TRAIN).Count())) ? "hub"
      : !OpexLevelAllows("drive_through_road_stops") ? "level"
      : !OpexCityFeederCentreTownOk(town) ? "town" : null;
  st.worked = false;
  local memo = { sites = null };
  foreach (i, cargo in [catalog.paxCargo, catalog.mailCargo]) {
    if (!due[i]) continue;
    local status = "refused";
    if (reason == null) status = OpexCityFeederCentreCargo(owner, line, anchor, hub, town,
        cargo, year, memo);
    else if (DECISION_LOG) OpexCityFeederCentreNote("skip", reason, town, cargo,
        " hub=" + hub + " line=" + line.lineId, OpexOpsMeasureBegin());
    if (status == "defer") return "defer";
    OpexCityFeederCentreRecord(owner, line, keys[i], status == "done" ? now : -now);
  }
  return st.worked ? "worked" : "idle";
}

/* The bounded pass: one call walks every line once, to the end.
 *
 * No opcode floor. The floor of the feeder module (city_feeder.nut:5-6) is
 * a scheduling heuristic, not the bound of an indivisible step. With it, a
 * walk never ended: the refleet task comes round 6 to 9 times in the worst
 * twelve months measured, two calls in five start under the floor, and
 * what the others had left of their tick paid a few fleet steps. Opcodes
 * are a rate, not a stock (budget.nut:3-7): a walk that crosses a tick
 * only resumes in the next one, as the ordinary monthly review of every
 * feeder line does (OpexCityFeederMaintain).
 *
 * Fleets first: once a month, every centre line, purchases
 * included: at most one vehicle per line. Then the network: every
 * end of every live air or rail line. The first end searched is the town
 * of the call, built or refused; the due ends behind it are counted and
 * left due (backlog), and the next call walks again: outcomes are dated on
 * the lines, so an end examined is not due and each walk settles one more.
 * A transient refusal (loan, cash, vehicle slots) stops the purchases, not
 * the walk: the ends it leaves due are counted (deferred) and wait for
 * next month. The month is closed when a walk leaves no backlog, or while
 * a failed transaction is being recovered: it is the shortest time between
 * two walks with nothing left to do, never a deadline. */
const CENTRE_LINE_ENDS = 2; // A, B
function OpexCityFeederCentreRun(owner, year, now, month)
{
  if (!OpexCityFeederEnabled() || owner == null || owner._lines == null
      || owner._catalog == null) return false;
  local st = OPEX_CITY_FEEDER_CENTRE;
  local lines = owner._lines;
  st.broke = null;
  st.backlog = 0;
  st.units = 0;
  st.fleet = 0;
  st.due = 0;
  st.towns = 0;
  st.deferred = 0;
  if (st.recovered != month) {
    if (OpexAirportFeederRecover(owner)) {
      st.month = month;
      st.outcome = "recover";
      return false;
    }
    st.recovered = month;
  }
  local changed = false;
  if (st.fleetMonth != month) {
    st.fleetMonth = month;
    for (local i = 0; i < lines.len(); i++) {
      local line = lines[i];
      if (!line || !("centre" in line) || !line.centre || !("purpose" in line)
          || line.purpose != "city_feeder" || line.scrapping) continue;
      st.fleet++;
      if (OpexCityFeederCentreFleet(owner, line, year)) changed = true;
    }
  }
  /* Lines opened by this walk are appended: they are road lines, skipped. */
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (!line || !("mode" in line)
        || !((line.mode == "air" && MODE_AIR) || (line.mode == "rail" && MODE_RAIL))
        || !("lineId" in line) || !("stationA" in line) || !("stationB" in line)
        || (("scrapping" in line) && line.scrapping)) continue;
    /* The two ends of the line: A, then B. */
    st.units += CENTRE_LINE_ENDS;
    for (local end = 0; end < CENTRE_LINE_ENDS; end++) {
      local endB = end != 0;
      if (!OpexCityFeederCentreEndDue(line, endB, now)) continue;
      st.due++;
      /* Counted, not examined: the end stays due. */
      if (st.broke != null) { st.deferred++; continue; }
      if (st.towns > 0) { st.backlog++; continue; }
      if (OpexCityFeederCentreHub(owner, line, endB, year, now) == "defer") st.deferred++;
      if (st.worked) st.towns++;
    }
  }
  st.month = month;
  st.outcome = st.backlog > 0 ? "backlog" : "end";
  return changed || st.towns > 0;
}

// Garder les mesures ops= des lignes CENTRE_FEEDER gap et close comparables.
function OpexCityFeederCentreRunLogged(owner, year, now, month)
{
  if (!OpexCityFeederEnabled() || owner == null || owner._lines == null
      || owner._catalog == null) return false;
  local st = OPEX_CITY_FEEDER_CENTRE;
  local lines = owner._lines;
  st.broke = null;
  st.backlog = 0;
  st.units = 0;
  st.fleet = 0;
  st.due = 0;
  st.towns = 0;
  st.deferred = 0;
  if (st.recovered != month) {
    if (OpexAirportFeederRecover(owner)) {
      st.month = month;
      st.outcome = "recover";
      return false;
    }
    st.recovered = month;
  }
  local changed = false;
  if (st.fleetMonth != month) {
    st.fleetMonth = month;
    for (local i = 0; i < lines.len(); i++) {
      local line = lines[i];
      if (line == null || !("centre" in line) || !line.centre || !("purpose" in line)
          || line.purpose != "city_feeder" || line.scrapping) continue;
      st.fleet++;
      if (OpexCityFeederCentreFleet(owner, line, year)) changed = true;
    }
  }
  /* Lines opened by this walk are appended: they are road lines, skipped. */
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (line == null || !("mode" in line)
        || !((line.mode == "air" && MODE_AIR) || (line.mode == "rail" && MODE_RAIL))
        || !("lineId" in line) || !("stationA" in line) || !("stationB" in line)
        || (("scrapping" in line) && line.scrapping)) continue;
    /* The two ends of the line: A, then B. */
    st.units += 2;
    for (local end = 0; end < 2; end++) {
      local endB = end != 0;
      if (!OpexCityFeederCentreEndDue(line, endB, now)) continue;
      st.due++;
      /* Counted, not examined: the end stays due. */
      if (st.broke != null) { st.deferred++; continue; }
      if (st.towns > 0) { st.backlog++; continue; }
      if (OpexCityFeederCentreHub(owner, line, endB, year, now) == "defer") st.deferred++;
      if (st.worked) st.towns++;
    }
  }
  st.month = month;
  st.outcome = st.backlog > 0 ? "backlog" : "end";
  return changed || st.towns > 0;
}

/* Every OpexCityFeederPriorityCapital asked during the pass is the reserve
 * of the form; the mark is cleared on every way out. A closed month costs
 * one date read. Journal: one closing line per walk, with its outcome (end
 * of the lines with nothing left, backlog, recovery), its counters, the
 * refusal that stopped its purchases, the loan, and the days since the
 * closing line before it; and one line when whole months went by without
 * a walk, because the task was not called or the feeders were off. */
function OpexCityFeederCentrePass(owner, year)
{
  local st = OPEX_CITY_FEEDER_CENTRE;
  local now = AIDate.GetCurrentDate();
  local month = year * 12 + AIDate.GetMonth(now);
  local last = st.month;
  if (last == month && st.backlog == 0) return false;
  st.spending = true;
  st.offers = null;
  st.outcome = null;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local worked = false;
  try { worked = OpexCityFeederCentreRun(owner, year, now, month); }
  catch (err) {
    st.spending = false;
    st.offers = null;
    throw err;
  }
  st.spending = false;
  st.offers = null;
  if (DECISION_LOG) {
    if (st.outcome == null) st.idle++;
    else {
      local since = st.closed < 0 ? -1 : now - st.closed;
      if (last >= 0 && month - last > 1)
        OpexCityFeederCentreNote("gap", st.idle > 0 ? "off" : "no_call", -1, -1, " months="
            + (month - last - 1) + " calls=" + st.idle + " since=" + since, mark);
      OpexCityFeederCentreNote("close", st.outcome, -1, -1, " units=" + st.units
          + " fleet=" + st.fleet + " due=" + st.due + " towns=" + st.towns
          + " deferred=" + st.deferred + " backlog=" + st.backlog
          + " stop=" + (st.broke == null ? "none" : st.broke)
          + " loan=" + AICompany.GetLoanAmount() + " since=" + since, mark);
      st.closed = now;
      st.idle = 0;
    }
  }
  return worked;
}

/* The ordinary monthly attempt, then the centre pass, from the same refleet
 * hook. The pass does not read the state of the ordinary scan. */
function OpexCityFeederTry(owner, year)
{
  local built = OpexCityFeederOrdinaryTry(owner, year);
  OpexCityFeederCentrePass(owner, year);
  return built;
}
