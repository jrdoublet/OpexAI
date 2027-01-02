// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Meme zone, tri et espacement que OpexPlaceJoinedStops. Comme dans
 * OpexAirJoinedAllSelect, STATION_NEW teste seulement l'orientation :
 * verifier aussi le rectangle englobant des arrets et du quai. */
function OpexJeuPaxCorner(x, y)
{
  if (x < 1) x = 1;
  if (y < 1) y = 1;
  if (x > AIMap.GetMapSizeX() - 2) x = AIMap.GetMapSizeX() - 2;
  if (y > AIMap.GetMapSizeY() - 2) y = AIMap.GetMapSizeY() - 2;
  return AIMap.GetTileIndex(x, y);
}

function OpexJeuPaxStops(anchor, w, h, radius, town, cargo, mail)
{
  if (RAIL_PAX_JOINED_STOPS_MAX <= 0 || !OpexLevelAllows("drive_through_road_stops")
      || !AITown.IsValidTown(town) || !AIGameSettings.GetValue("station.distant_join_stations")
      || !AIGameSettings.GetValue("station.modified_catchment")) return null;
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < w || spread < h) return null;
  local ax = AIMap.GetTileX(anchor), ay = AIMap.GetTileY(anchor);
  local bx = ax + w - 1, by = ay + h - 1;
  local bus = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local roads = AITileList();
  roads.AddRectangle(OpexJeuPaxCorner(bx - spread + 1, by - spread + 1),
      OpexJeuPaxCorner(ax + spread - 1, ay + spread - 1));
  roads.Valuate(AIRoad.IsRoadTile);
  roads.KeepValue(1);
  roads.Valuate(AIRoad.IsRoadStationTile);
  roads.KeepValue(0);
  roads.Valuate(AIRoad.IsRoadDepotTile);
  roads.KeepValue(0);
  roads.Valuate(AITile.IsStationTile);
  roads.KeepValue(0);
  roads.Valuate(AITile.GetClosestTown);
  roads.KeepValue(town);
  roads.Valuate(AITile.GetCargoProduction, cargo, 1, 1, bus);
  roads.KeepAboveValue(0);
  local center = AITown.GetLocation(town);
  local scale = AIMap.GetMapSizeX() + AIMap.GetMapSizeY();
  local queue = AIList();
  queue.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  for (local t = roads.Begin(); !roads.IsEnd(); t = roads.Next()) {
    local x = AIMap.GetTileX(t), y = AIMap.GetTileY(t);
    local dx = x < ax ? ax - x : (x > bx ? x - bx : 0);
    local dy = y < ay ? ay - y : (y > by ? y - by : 0);
    if (dx + dy > radius)
      queue.AddItem(t, roads.GetValue(t) * scale - AIMap.DistanceManhattan(t, center));
  }
  local chosen = [], extra = AITileList();
  local lx = ax, ly = ay, rx = bx, ry = by;
  local row = AIMap.GetMapSizeX();
  while (!queue.IsEmpty() && chosen.len() < RAIL_PAX_JOINED_STOPS_MAX) {
    local tile = queue.Begin();
    queue.RemoveItem(tile);
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    if (rx - x >= spread || x - lx >= spread || ry - y >= spread || y - ly >= spread) continue;
    local near = false;
    foreach (prev in chosen) if (AIMap.DistanceManhattan(tile, prev) <= 2 * bus) near = true;
    if (near) continue;
    local possible = false;
    foreach (dir in [1, row, -1, -row]) {
      local front = tile + dir;
      if (!AIMap.IsValidTile(front) || !AIRoad.IsRoadTile(front) || !AIRoad.AreRoadTilesConnected(tile, front)) continue;
      local meter = AIAccounting();
      local test = AITestMode();
      possible = AIRoad.BuildDriveThroughRoadStation(tile, front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
      test = null;
      meter = null;
      if (possible) break;
    }
    if (!possible) continue;
    chosen.append(tile);
    if (x < lx) lx = x;
    if (x > rx) rx = x;
    if (y < ly) ly = y;
    if (y > ry) ry = y;
    extra.AddRectangle(OpexJeuPaxCorner(x - bus, y - bus), OpexJeuPaxCorner(x + bus, y + bus));
  }
  if (chosen.len() == 0) return null;
  extra.RemoveRectangle(OpexJeuPaxCorner(ax - radius, ay - radius), OpexJeuPaxCorner(bx + radius, by + radius));
  local bags = 0;
  if (mail != null) {
    local postal = AITileList();
    postal.AddList(extra);
    postal.Valuate(AITile.GetCargoProduction, mail, 1, 1, 0);
    postal.KeepAboveValue(0);
    bags = postal.Count();
  }
  extra.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
  extra.KeepAboveValue(0);
  return [extra.Count(), bags];
}

/* Bit 16. Apres A*, le quai, la rame et les deux trajets sont connus.
 * GetProductionAroundTiles (station_cmd.cpp:533-559) etend le rectangle
 * du quai du rayon de captage. Ajouter les arrets projetes hors doublons. */
function OpexJeuPaxSite(p, cargo, mail)
{
  local town = AITile.GetClosestTown(p.anchor);
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local w = p.step == 1 ? p.length : 1;
  local h = p.step == 1 ? 1 : p.length;
  local a = AITile.GetCargoProduction(p.anchor, cargo, w, h, radius);
  local b = mail == null ? 0 : AITile.GetCargoProduction(p.anchor, mail, w, h, radius);
  local extra = OpexJeuPaxStops(p.anchor, w, h, radius, town, cargo, mail);
  if (extra != null) { a += extra[0]; b += extra[1]; }
  return { pax = OpexJeuVilleProduction(town, cargo, a),
      mail = b > 0 ? OpexJeuVilleProduction(town, mail, b) : 0.0,
      statue = AITown.IsValidTown(town) && AITown.HasStatue(town) ? RAIL_SERVICE_RATING_STATUE : 0 };
}

/* OF_FULL_LOAD_ANY aux deux bouts (builder_rail.nut:5146-5147).
 * A note commune, le premier cargo plein maximise production / capacite.
 * En deduire la fraction livree des deux productions, sans imposer que
 * l'autre cargo soit plein. Approximation : la gare lente donne la
 * cadence commune, la gare rapide ne peut vendre plus que ses places. */
function OpexJeuPaxEnd(site, cap, cap2, away, speed, agePoints, load)
{
  local postal = cap2 > 0 && site.mail * cap > site.pax * cap2;
  local prod = postal ? site.mail : site.pax;
  local places = postal ? cap2 : cap;
  if (prod <= 0) return null;
  local cycle = OpexJeuCycleRated(prod, places, away, speed, agePoints, site.statue, load);
  // station_cmd.cpp:4631. La saturation d'un cargo ne limite pas
  // l'offre de l'autre. Plafonner chacun par ses propres places.
  local share = (cycle.rating * 255.0 / 100 + 1) / 256;
  return { pax = site.pax * share, mail = site.mail * share, trips = cycle.monthly / places,
      wait = cycle.wait, rating = cycle.rating };
}

function OpexJeuPaxValue(cat, c, plan)
{
  if (c.perTrain <= 0 || c.trains <= 0 || !(c.cargo in cat.wagonByCargo)) return;
  local car = cat.wagonByCargo[c.cargo];
  local cap2 = ("perTrain2" in c) && ("wagons2" in c) && c.wagons2 > 0 ? c.perTrain2 : 0;
  if (cap2 > 0 && !(c.cargo2 in cat.wagonByCargo)) return;
  local mail = cap2 > 0 ? c.cargo2 : null;
  local speed = OpexJeuCycleLimit(c.loco, car);
  local stop = 2 * OpexJeuCycleStop(car.capacity, c.perTrain);
  if (cap2 > 0) {
    local van = cat.wagonByCargo[mail];
    local limit = OpexJeuCycleLimit(c.loco, van);
    if (limit < speed) speed = limit;
    local other = 2 * OpexJeuCycleStop(van.capacity, cap2);
    // economy.cpp:1716,1817 : sans chargement progressif, les quantites
    // se cumulent. Sinon les wagons travaillent en parallele.
    local key = "order.gradual_loading";
    if (AIGameSettings.IsValid(key) && !AIGameSettings.GetValue(key)) stop += other;
    else if (other > stop) stop = other;
  }
  local agePoints = OpexJeuCycleAgePoints(c.loco.ageYears);
  local load = stop / 2.0;
  local away = 2.0 * (c.oneWayDays + stop) / c.trains - load;
  local a = OpexJeuPaxSite(plan.planA, c.cargo, mail);
  local b = OpexJeuPaxSite(plan.planB, c.cargo, mail);
  local left = OpexJeuPaxEnd(a, c.perTrain, cap2, away, speed, agePoints, load);
  local right = OpexJeuPaxEnd(b, c.perTrain, cap2, away, speed, agePoints, load);
  local trips = left == null || right == null ? 0.0 : (left.trips < right.trips ? left.trips : right.trips);
  local dist = AIMap.DistanceManhattan(plan.planA.anchor, plan.planB.anchor);
  local sold = 0.0, sent = 0.0, fare = 0.0, postage = 0.0;
  if (trips > 0) {
    foreach (leg in [left, right]) {
      local days = OpexCeilDiv(c.oneWayDays + leg.wait, 1);
      local pax = leg.pax < c.perTrain * trips ? leg.pax : c.perTrain * trips;
      sold += pax;
      fare += pax * OpexCargoIncomeUnit(c.cargo, dist, days);
      if (cap2 > 0) {
        local bags = leg.mail < cap2 * trips ? leg.mail : cap2 * trips;
        sent += bags;
        postage += bags * OpexCargoIncomeUnit(mail, dist, days);
      }
    }
    c.headwayDays = OpexEstimDaysPerMonth() / trips;
    c.stationRating = (left.rating + right.rating) / 2.0;
  }
  c.monthly = (a.pax + b.pax).tointeger();
  c.tripsPerMonth = 2.0 * trips / c.trains;
  c.monthlyCapacity = 2.0 * c.perTrain * trips;
  c.carried = sold.tointeger();
  c.offered = trips > 0 ? left.pax + right.pax : 0.0;
  if (cap2 > 0) {
    c.monthly2 = (a.mail + b.mail).tointeger();
    c.carried2 = sent.tointeger();
    c.revenue2 = (12 * postage).tointeger();
  }
  c.revenueAnnual = (12 * fare).tointeger() + (12 * postage).tointeger();
  c.jeuAgeMoyen <- true;
  c.profitAnnual = c.revenueAnnual - c.runningAnnual - c.amortAnnual;
  c.immobilise = (c.revenueAnnual * 2 * c.oneWayDays * TRANSIT_COST_PERMILLE / 365000).tointeger();
  local total = c.capital + c.immobilise;
  c.roi = c.profitAnnual > 0 && total > 0 ? c.profitAnnual * 1000 / total : 0;
  if (DECISION_LOG) OpexDecide("ESTIM_JEU_PAX", "a=" + plan.planA.anchor + " b=" + plan.planB.anchor
      + " pax_a=" + a.pax + " pax_b=" + b.pax + " mail_a=" + a.mail + " mail_b=" + b.mail
      + " trips=" + trips + " revenue=" + c.revenueAnnual);
}

function OpexJeuPaxAssemble(cat, candidate, plan, search)
{
  local route = OpexJeuPaxBase(cat, candidate, plan, search);
  if (candidate.kind == "pax" && route.ok) {
    OpexJeuPaxValue(cat, candidate, route);
    // Meme admission qu'au centre (candidates.nut:845), avant les travaux.
    if (candidate.profitAnnual <= 0) {
      route.ok = false;
      route.reason = "ECON";
    }
  }
  return route;
}

::OpexJeuPaxBase <- OpexAssembleRailRoute;
::OpexAssembleRailRoute = OpexJeuPaxAssemble;

// Seules les recettes recalculees au site incluent la prime moyenne.
// Le marqueur suit la ligne dans la projection de sauvegarde.
function OpexJeuPaxRecord(candidate, result, posPacked, year, railPlan = null)
{
  local built = this._jeuPaxRecordBase(candidate, result, posPacked, year, railPlan);
  if (built && ("jeuAgeMoyen" in candidate)) {
    local line = this._lines.top();
    line.jeuAgeMoyen <- true;
    OpexDropFleetProjection(this, line);
  }
  return built;
}

OpexAI._jeuPaxRecordBase <- OpexAI._arbitrageRecordAttempt;
OpexAI._arbitrageRecordAttempt <- OpexJeuPaxRecord;

// estim_age utilise null pour conserver la prevision de la ligne.
// Ne modifier ni les anciennes lignes ni le chemin du masque eteint.
function OpexJeuPaxYoungest(line, type, year)
{
  if ("jeuAgeMoyen" in line) return null;
  return OpexJeuPaxYoungestBase(line, type, year);
}

if (("AGE_RAIL_ENABLED" in this) && AGE_RAIL_ENABLED) {
  ::OpexJeuPaxYoungestBase <- OpexAgeYoungest;
  ::OpexAgeYoungest = OpexJeuPaxYoungest;
}
