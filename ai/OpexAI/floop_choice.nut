// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Initial freight ring. Search envelope and consist grid from calcul_tete.py
// (FRET-BOUCLE, 360 starting maps, 30 Dec). These are search approximations,
// never conditions on year, map size or company finance.
const FLOOP_EMPTY = 60;
const FLOOP_SHORT = 30;
const FLOOP_LONG = 400;
const FLOOP_KEEP = 22;
const FLOOP_KEEP_GROSS = 10;
// calcul_tete: GBP 166 per tile including terrain. Subtract the signal
// (65 / 5 for the middle consist) before pricing signals individually.
// Scale the remaining 153 by today's track price (pricebase.h: 100).
const FLOOP_TRACK_FACTOR = 1.53;
// calcul_tete.ETA: measured median delivered / predicted revenue on
// the 1930 sample, held fixed across eras pending in-game measurements.
const FLOOP_REALIZATION = 0.83;
const FLOOP_INITIAL_RATING = 175; // station_base.h, INITIAL_STATION_RATING

function OpexFloopAbs(x) { return x < 0 ? -x : x; }

function OpexFloopSlots()
{
  return AIGameSettings.GetValue("vehicle.max_trains")
      - AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, AIVehicle.VT_RAIL);
}

function OpexFloopLoco(railType, cargo, catalog = null)
{
  local best = null;
  if (catalog == null) catalog = OpexRailLocosForType(railType);
  foreach (l in catalog) {
    // Platform length assumes one head. NoAI 15 has no IsMultihead:
    // OpenTTD 15.3 table/engines.h, RAILVEH_MULTIHEAD (including Lev4).
    local id = l.id;
    if (id == 11 || id == 12 || id == 20 || id == 22 || id == 25 || id == 26 || id == 55 || id == 87) continue;
    if ((l.capacity > 0 && !AICargo.IsFreight(l.cargo)) || !AIEngine.CanPullCargo(id, cargo)) continue;
    if (best == null || l.speed * l.power > best.speed * best.power ||
        (l.speed * l.power == best.speed * best.power && l.id < best.id)) best = l;
  }
  return best;
}

// Days per tile. The lab models two wagons climbing for 35% of the
// journey. Give GradeCruise the equivalent slope of the whole consist.
function OpexFloopPace(l, w, n, slope)
{
  local flat = OpexRailCruiseSpeed(l, w, n);
  local grade = OpexRailGradeCruise(l, w, n,
      2.0 * w.fullWeight * slope / (l.weight + n * w.fullWeight));
  if (flat < 1 || grade < 1) return null;
  return (0.65 / flat + 0.35 / grade) / 0.036;
}

function OpexFloopFleet(l, w, limit)
{
  local empty = clone w;
  empty.fullWeight = w.weight;
  local slope = OpexRailGradeSteepness();
  local fleet = [];
  foreach (want in [5, 9, 13]) {
    local n = want < limit ? want : limit;
    if (n < 1) break;
    local loaded = OpexFloopPace(l, w, n, slope);
    local light = OpexFloopPace(l, empty, n, slope);
    if (loaded != null && light != null) fleet.append({
      n = n, cap = n * w.capacity, loaded = loaded, light = light,
      length = OpexRailPlatformLengthForWagons(n),
      price = l.price + n * w.price, running = l.runningCost + n * w.runningCost
    });
    if (n == limit) break;
  }
  return fleet;
}

// Rotate the L1 ball into a square. The same nine block offsets suffice
// both for the short empty leg and the longer loaded leg. No API in the join.
function OpexFloopCell(p, span)
{
  // 65536 exceeds twice the maximum map side in tiles.
  return (p.x + p.y) / span * 65536 + (p.x - p.y + 65536) / span;
}

function OpexFloopPoint(id)
{
  local tile = AIIndustry.GetLocation(id);
  return { id = id, tile = tile, x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile) };
}

function OpexFloopRoute(a, b)
{
  // Two diagonal steps take 4/3 the time of one axial step.
  local dx = OpexFloopAbs(a.x - b.x);
  local dy = OpexFloopAbs(a.y - b.y);
  return OpexFloopAbs(dx - dy) + (dx < dy ? dx : dy) * (4.0 / 3);
}

function OpexFloopIncome(cargo, distance, days)
{
  local d = days.tointeger();
  return OpexCargoIncomeUnit(cargo, distance, days > d ? d + 1 : d);
}

function OpexFloopInsert(list, row, limit)
{
  local hi = list.len();
  if (hi >= limit && row.roi <= list[hi - 1].roi) return;
  local lo = 0;
  while (lo < hi) {
    local mid = (lo + hi) / 2;
    if (row.roi > list[mid].roi) hi = mid;
    else lo = mid + 1;
  }
  list.insert(lo, row);
  if (list.len() > limit) list.pop();
}

function OpexFloopJoin(cargo, fleet, costs, dwell, pool, revenue)
{
  local mines = {};
  local adjacent = [-65537, -65536, -65535, -1, 0, 1, 65535, 65536, 65537];
  foreach (id, _ in AIIndustryList_CargoProducing(cargo)) {
    local prod = AIIndustry.GetLastMonthProduction(id, cargo);
    if (prod <= 0) continue;
    local s = OpexFloopPoint(id);
    s.prod <- prod;
    local key = OpexFloopCell(s, FLOOP_EMPTY);
    if (!(key in mines)) mines[key] <- [];
    mines[key].append(s);
  }
  if (mines.len() == 0) return 0;
  local pairs = {};
  local count = 0;
  local v = fleet[fleet.len() / 2];
  // Linear interpolation is only for the two shortlists. Price the
  // finalists again at actual distance and loaded transit time.
  local rate = OpexCargoIncomeUnit(cargo, FLOOP_LONG, 0).tofloat() / FLOOP_LONG;
  local loss = (rate - OpexFloopIncome(cargo, FLOOP_LONG, FLOOP_LONG * v.loaded).tofloat() / FLOOP_LONG) / FLOOP_LONG;
  foreach (factory, _ in AIIndustryList_CargoAccepting(cargo)) {
    local k = OpexFloopPoint(factory);
    local key = OpexFloopCell(k, FLOOP_EMPTY);
    foreach (off in adjacent) {
      if (!((key + off) in mines)) continue;
      foreach (s in mines[key + off]) {
        local empty = OpexFloopAbs(s.x - k.x) + OpexFloopAbs(s.y - k.y);
        if (empty > FLOOP_EMPTY || s.id == k.id) continue;
        local leg = OpexFloopRoute(k, s);
        local reach = OpexFloopCell(s, FLOOP_LONG);
        foreach (step in adjacent) {
          if (!((reach + step) in pairs)) continue;
          foreach (old in pairs[reach + step]) {
            local a = old.mine;
            local b = old.plant;
            if (a.id == s.id || b.id == k.id || a.id == k.id || b.id == s.id) continue;
            local dx = a.x - k.x;
            local dy = a.y - k.y;
            local ax = dx < 0 ? -dx : dx;
            local da = ax + (dy < 0 ? -dy : dy);
            if (da < FLOOP_SHORT || da > FLOOP_LONG) continue;
            local ex = s.x - b.x;
            local ey = s.y - b.y;
            local bx = ex < 0 ? -ex : ex;
            local db = bx + (ey < 0 ? -ey : ey);
            local dead = empty + old.empty;
            if (db < FLOOP_SHORT || db > FLOOP_LONG || 2 * dead > da + db) continue;
            count++;
            local light = leg + old.leg;
            local la = da - (2 * ax < da ? ax : da - ax) * (2.0 / 3);
            local lb = db - (2 * bx < db ? bx : db - bx) * (2.0 / 3);
            local pay = (da + db) * rate - loss * (da * la + db * lb);
            local supply = a.prod < s.prod ? a.prod : s.prod;
            local volume = 365.0 * v.cap / ((la + lb) * v.loaded + light * v.light + 2 * dwell);
            // Quick pass only: 60% capture, one train (calcul_tete.estime).
            if (volume > supply * 7.2) volume = supply * 7.2;
            local roi = pay * volume / (v.price + ((da > db ? da : db) + dead) * FLOOP_TRACK_FACTOR * costs.track
                + 4 * costs.station * v.length + costs.depot);
            if (pool.len() == FLOOP_KEEP && roi <= pool.top().roi
                && revenue.len() == FLOOP_KEEP_GROSS && pay * supply <= revenue.top().roi) continue;
            local proposal = { roi = roi, cargo = cargo, a = a, k = k, s = s, b = b,
                da = da, db = db, track = da + db + dead, la = la, lb = lb, light = light,
                supply = supply, dwell = dwell, fleet = fleet };
            OpexFloopInsert(pool, proposal, FLOOP_KEEP);
            // Keep high gross returns at full supply too: the single train
            // proxy misses the best long rings with several trains.
            OpexFloopInsert(revenue, { roi = pay * supply, proposal = proposal }, FLOOP_KEEP_GROSS);
          }
        }
        local cell = OpexFloopCell(k, FLOOP_LONG);
        if (!(cell in pairs)) pairs[cell] <- [];
        pairs[cell].append({ mine = s, plant = k, leg = leg, empty = empty });
      }
    }
  }
  return count;
}

// Full loads must pass both mines. A train waiting for the weaker mine
// keeps resetting the pickup clock. Use year two, empty stock and maximum
// pickup points to cap supply; separately cap by physical round trips.
function OpexFloopQuote(r, rt, l, w, costs, slots)
{
  local points = OpexRailServiceRatingSpeedPoints(l.speed) + OpexRailServiceRatingAgePoints(1)
      + OpexRailServiceRatingStockPoints(0);
  local peak = points + OpexRailServiceRatingPickupPoints(0);

  local best = null;
  foreach (v in r.fleet) {
    local pay = OpexFloopIncome(r.cargo, r.da, r.la * v.loaded) + OpexFloopIncome(r.cargo, r.db, r.lb * v.loaded);
    local cycle = (r.la + r.lb) * v.loaded + r.light * v.light + 2 * r.dwell;
    local infra = costs.track * FLOOP_TRACK_FACTOR * r.track + costs.station * 4 * v.length
        + costs.depot + costs.signal * (r.track / v.length + 4);
    foreach (tr in [2, 3, 4, 6]) {
      if (tr > slots) break;
      // One train-equivalent loading across two mines, the others
      // travelling. Split the headway evenly into presence and absence.
      // Approximate both intervals from initial rating to their targets,
      // capped at two points per 185 ticks (2.5 days, station_cmd.cpp).
      local gap = cycle / (tr - 1) / 2 / 2.5;
      local low = points + OpexRailServiceRatingPickupPoints(gap);
      local high = FLOOP_INITIAL_RATING + 2 * gap;
      if (high > peak) high = peak;
      if (low < FLOOP_INITIAL_RATING - 2 * gap) low = FLOOP_INITIAL_RATING - 2 * gap;
      local rating = (high + low + 2 * FLOOP_INITIAL_RATING) / 4.0;
      local annual = r.supply * 12.0 * rating / 255;
      local volume = 365.0 * (tr - 1) * v.cap / cycle;
      local price = infra.tointeger() + tr * v.price;
      local profit = ((volume < annual ? volume : annual) * pay * FLOOP_REALIZATION - tr * v.running).tointeger();
      if (profit <= 0 || price <= 0) continue;
      local roi = profit.tofloat() / price;
      if (best == null || roi > best.roi) {
        best = { cargo = r.cargo, trains = tr, wagons = v.n, loco = l.id, wagon = w.id,
                 railType = rt, price = price, profit = profit, roi = roi };
      }
    }
  }
  if (best != null) {
    best.industries <- [r.a.id, r.k.id, r.s.id, r.b.id];
    best.locations <- [r.a.tile, r.k.tile, r.s.tile, r.b.tile];
  }
  return best;
}

function OpexFloopChoices()
{
  local slots = OpexFloopSlots();
  if (slots < 2) return []; // smallest fleet in the quote grid
  local rt = -1;
  foreach (t, _ in AIRailTypeList())
    if (AIRail.IsRailTypeAvailable(t) && (rt < 0 || t < rt)) rt = t;
  local locos = rt < 0 ? [] : OpexRailLocosForType(rt);
  if (!locos.len()) { OpexFloopLog("fail=loco"); return []; }
  local costs = OpexRailInfraCosts(rt);
  costs.signal <- AIRail.GetBuildCost(rt, AIRail.BT_SIGNAL);
  local len = AIGameSettings.GetValue("vehicle.max_train_length");
  local spread = AIGameSettings.GetValue("station.station_spread");
  local limit = OpexRailNominalMaxWagons(len < spread ? len : spread);
  local wagons = OpexRailWagonsForType(rt, AIGameSettings.GetValue("vehicle.freight_trains"));
  local pool = [];
  local revenue = [];
  local count = 0;
  local engines = {};
  foreach (cargo, wagon in wagons) {
    if (!AICargo.IsFreight(cargo)) continue;
    local l = OpexFloopLoco(rt, cargo, locos);
    if (l == null) continue;
    engines[cargo] <- l;
    local fleet = OpexFloopFleet(l, wagon, limit);
    if (fleet.len() > 0) count += OpexFloopJoin(cargo, fleet, costs, OpexRailStationDwellDays(wagon), pool, revenue);
  }
  foreach (e in revenue) {
    local fresh = true;
    foreach (r in pool) if (r == e.proposal) fresh = false;
    if (fresh) pool.append(e.proposal);
  }
  local choices = [];
  foreach (r in pool) {
    local row = OpexFloopQuote(r, rt, engines[r.cargo], wagons[r.cargo], costs, slots);
    if (row != null) OpexFloopInsert(choices, row, FLOOP_KEEP);
  }
  OpexFloopLog("loops=" + count + " quoted=" + choices.len());
  return choices;
}
