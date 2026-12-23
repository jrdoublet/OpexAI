// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded only inside the existing DECISION_LOG branch. One opening per
// observed month, then the effective balance after renewal on each visit.
OPEX_IDLE.monthBase <- OpexIdleMonth;
function OpexIdleMonthLog()
{
  local previous = OPEX_IDLE.month;
  local low = OPEX_IDLE.low;
  OPEX_IDLE.monthBase();
  if (previous != OPEX_IDLE.month) OpexDecide("IDLE_CASH", "month=" + OPEX_IDLE.month
      + " previous=" + (previous == null ? "unknown" : previous)
      + " low=" + (low == null ? "unknown" : low)
      + " opening=" + (OPEX_IDLE.purse == null ? "unknown" : OPEX_IDLE.purse));
}
::OpexIdleMonth = OpexIdleMonthLog;

function OpexGrowReject(key)
{
  local counts = OPEX_IDLE.rejects;
  if (key in counts) counts[key]++;
  else counts.rawset(key, 1);
  return true;
}

function OpexGrowVisitLog(owner, year)
{
  OPEX_IDLE.rejects <- {};
  OPEX_IDLE.available <- null;
  if (OPEX_IDLE.shortlist) OpexLoggedShortlistVisit(owner, year);
  else OpexLoggedGrowVisit(owner, year);
  local fields = "purse=" + (OPEX_IDLE.available == null ? "unknown" : OPEX_IDLE.available);
  foreach (key, n in OPEX_IDLE.rejects) fields += " " + key + "=" + n;
  OpexDecide("AIR_GROW_VISIT", fields);
}
if (AIR_GROW_IDLE) {
  OPEX_IDLE.shortlist <- OpexGrowVisit == OpexShortlistVisit;
  ::OpexGrowVisit = OpexGrowVisitLog;
}

function OpexIdleRefusal(line, detail, guard, reason)
{
  OpexDecide("AIR_GROW_REFUSAL", "line=" + line.lineId + " guard=" + guard + " reason=" + reason
      + " waiting_a=" + detail.left + " waiting_b=" + detail.right + " monthly=" + detail.monthly
      + " planes=" + line.vehicles.len() + " target=" + line.targetAirPlanes
      + " last_year=" + line.lastAirFleetYear
      + " last_date=" + (("lastAirFleetDate" in line) ? line.lastAirFleetDate : -1));
  return null;
}

// Un seul champ par plan, dans l'ordre de la preuve. Ne jamais refaire
// la recherche pour le journal : un vehicule peut avoir bouge entre-temps.
function OpexAirFollowMovesText(moves)
{
  if (moves == null) return "none";
  local text = "";
  for (local i = 0; i < moves.len(); i++) {
    local m = moves[i];
    text += (i ? "," : "") + m.old + "/" + m.stop + "/" + m.front + "/" + m.kind + "/" + m.cost;
  }
  return text == "" ? "empty" : text;
}

function OpexAirFollowPlanLog(owner, station, airport, tile)
{
  local moves = AIR_UPGRADE.logPlan(owner, station, airport, tile);
  if ("moves" in airport) AIR_UPGRADE.checkedMoves = moves;
  return moves;
}

function OpexAirFollowDifference(quoted, actual)
{
  if (actual == null) return "unavailable";
  if (actual.len() != quoted.len()) return "count";
  for (local i = 0; i < actual.len(); i++) {
    local m = actual[i];
    local q = null;
    for (local j = 0; j < quoted.len(); j++) if (quoted[j].old == m.old) q = quoted[j];
    if (q == null) return "origin";
    if (m.stop != q.stop || m.kind != q.kind || m.front != q.front) return "layout";
    if (m.cost > q.cost) return "cost";
  }
  return "unknown";
}

function OpexAirFollowSearchLog(owner, station, airport, catalog)
{
  local end = AIR_UPGRADE.search(owner, station, airport, catalog);
  OpexDecide("AIR_UPGRADE_WIDE", "station=" + station.sid + " type=" + airport.type
      + " stops=" + station.keep.len() + " tile=" + (end == null ? -1 : end.tile)
      + " ok=" + (end == null ? 0 : 1) + " moves=" + OpexAirFollowMovesText(end == null ? null : end.moves));
  return end;
}

function OpexAirFollowMoveLog(owner, ticket, move)
{
  local ok = AIR_UPGRADE.move(owner, ticket, move);
  if (ok == false) AIR_UPGRADE.roadLog = " stage=" + ("placed" in ticket ? "cancel" : "move")
      + " station=" + ticket.sid + " tile=" + ticket.to + " closed=" + AIR_UPGRADE.closed
      + " move=" + OpexAirFollowMovesText([move]);
  if (ok != null) OpexDecide("AIR_UPGRADE_STOP", "station=" + ticket.sid + " from=" + move.old
      + " to=" + move.stop + " kind=" + move.kind + " ok=" + (ok ? 1 : 0));
  return ok;
}

if (AIR_AIRPORT_UPGRADE && "offer" in AIR_UPGRADE) {
  AIR_UPGRADE.checkedMoves <- null;
  AIR_UPGRADE.roadLog <- "";
  AIR_UPGRADE.logPlan <- OpexAirFollowPlan;
  ::OpexAirFollowPlan = OpexAirFollowPlanLog;
  AIR_UPGRADE.search <- OpexAirFollowSearch;
  AIR_UPGRADE.move <- OpexAirFollowMove;
  ::OpexAirFollowSearch = OpexAirFollowSearchLog;
  ::OpexAirFollowMove = OpexAirFollowMoveLog;
}

// Ces enveloppes ne sont installees que dans la branche DECISION_LOG.
// Une remise en file est publiee a la fin de sa lecture, ou a son eviction.
function OpexUpgradeLogFlush(id, complete)
{
  local pending = AIR_UPGRADE.pendingLog;
  if (!(id in pending)) return;
  local item = pending[id];
  OpexDecide("AIR_UPGRADE_REQUEUE", "line=" + id + " why=" + item.why + " age=" + item.age
      + " reread=" + item.read[0] + "/" + item.read[1] + " month=" + item.month + " complete=" + complete);
  delete pending[id];
}

function OpexUpgradeLogOpen(owner, year)
{
  local queue = AIR_UPGRADE.queue;
  for (local i = 0; i < queue.len(); i++) OpexUpgradeLogFlush(queue[i], 0);
  AIR_UPGRADE.pendingLog = {};
  AIR_UPGRADE.logOpen(owner, year);
}

function OpexUpgradeLogScan(owner)
{
  local st = AIR_UPGRADE;
  local id = st.queue[0];
  local side = 0;
  if (id in st.pendingLog) {
    local line = owner._findLineById(id);
    if (OpexAirUpgradeEligible(line) && (OpexAirLineStationId(line, 0) in st.sites)) side = 1;
  }
  local kind = st.logScan(owner);
  if (id in st.pendingLog) {
    if (kind == AIR_UPGRADE_SITE) {
      st.pendingLog[id].read[side] = 1;
    } else OpexUpgradeLogFlush(id, kind == AIR_UPGRADE_QUOTE ? 1 : 0);
  }
  return kind;
}

function OpexUpgradeLogRenew(owner, line, quote)
{
  AIR_UPGRADE.staleLog = quote;
  AIR_UPGRADE.logRenew(owner, line, quote);
  AIR_UPGRADE.staleLog = null;
}

function OpexUpgradeLogDrop(owner, reason)
{
  AIR_UPGRADE.dropLog = AIR_UPGRADE.work;
  AIR_UPGRADE.logDrop(owner, reason);
  AIR_UPGRADE.dropLog = null;
}

function OpexUpgradeLogRequeue(line, first = false, removed = false)
{
  local st = AIR_UPGRADE;
  local quote = st.staleLog;
  local why = "stale";
  if (quote == null) {
    quote = st.dropLog;
    why = quote == null ? "neighbor" : "drop";
    if (quote == null) foreach (q in st.quotes) if (q.lineId == line.lineId) quote = q;
  }
  local n = st.queue.len();
  st.logRequeue(line, first, removed);
  if (st.queue.len() == n && !(first && st.renew == line.lineId)) return;
  OpexUpgradeLogFlush(line.lineId, 0);
  local month = OpexAirUpgradeMonth();
  st.pendingLog.rawset(line.lineId, { why = why, month = month, read = [0, 0],
      age = quote == null ? -1 : month - quote.month });
}

// Photographier chaque phase separement : entre niveau et pose une autre
// compagnie peut enlever une rue. Ne relire que les tuiles qui en portaient.
function OpexUpgradeRoadsBefore(to)
{
  local x0 = AIMap.GetTileX(to.tile), y0 = AIMap.GetTileY(to.tile);
  local roads = { inside = [], border = [] };
  for (local y = -1; y <= to.height; y++) {
    for (local x = -1; x <= to.width; x++) {
      local t = AIMap.GetTileIndex(x0 + x, y0 + y);
      if (!AIMap.IsValidTile(t) || !AIRoad.IsRoadTile(t)) continue;
      if (x < 0 || y < 0 || x == to.width || y == to.height) roads.border.append(t);
      else roads.inside.append(t);
    }
  }
  to.roadsBefore <- roads;
}

function OpexUpgradeRoadsRemoved(to)
{
  // Totaux du bout depuis le niveau, hors intervalle entre les phases.
  local inside = "roadsInside" in to ? to.roadsInside : 0;
  local border = "roadsBorder" in to ? to.roadsBorder : 0;
  local roads = to.roadsBefore;
  while (roads.inside.len()) if (!AIRoad.IsRoadTile(roads.inside.pop())) inside++;
  while (roads.border.len()) if (!AIRoad.IsRoadTile(roads.border.pop())) border++;
  to.roadsInside <- inside;
  to.roadsBorder <- border;
  delete to.roadsBefore;
  return " roads_inside=" + inside + " roads_border=" + border;
}

function OpexUpgradeLogSwap(owner, station, to)
{
  OpexUpgradeRoadsBefore(to);
  AIR_UPGRADE.logSwap(owner, station, to);
}

function OpexUpgradeLogLevel(owner, to, sid)
{
  OpexUpgradeRoadsBefore(to);
  local town = AIStation.GetNearestTown(sid);
  AIR_UPGRADE.ratingLog <- " town=" + town + " rating=" + AITown.GetRating(town, AICompany.COMPANY_SELF);
  AIR_UPGRADE.logLevel(owner, to, sid);
}

function OpexUpgradeLogProof(owner, station, to)
{
  local town = station.town.id;
  local before = AITown.GetRating(town, AICompany.COMPANY_SELF);
  local reason = AIR_UPGRADE.logProof(owner, station, to);
  if (reason == "road") {
    local actual = AIR_UPGRADE.checkedMoves;
    AIR_UPGRADE.roadLog = " stage=proof cause=" + OpexAirFollowDifference(to.moves, actual)
        + " station=" + station.sid + " tile=" + to.tile + " closed=" + AIR_UPGRADE.closed
        + " quoted=" + OpexAirFollowMovesText(to.moves) + " actual=" + OpexAirFollowMovesText(actual);
  }
  if (reason == "authority") AIR_UPGRADE.authorityLog <- " town=" + town + " rating=" + before
      + " after=" + AITown.GetRating(town, AICompany.COMPANY_SELF);
  return reason;
}

if (AIR_AIRPORT_UPGRADE) {
  AIR_UPGRADE.pendingLog <- {};
  AIR_UPGRADE.staleLog <- null;
  AIR_UPGRADE.dropLog <- null;
  AIR_UPGRADE.logOpen <- OpexAirUpgradeOpenYear;
  AIR_UPGRADE.logScan <- OpexAirUpgradeScan;
  AIR_UPGRADE.logRenew <- OpexAirUpgradeRenew;
  AIR_UPGRADE.logDrop <- OpexAirUpgradeDrop;
  AIR_UPGRADE.logRequeue <- OpexAirUpgradeRequeue;
  AIR_UPGRADE.logLevel <- OpexAirUpgradeLevel;
  AIR_UPGRADE.logSwap <- OpexAirUpgradeSwap;
  AIR_UPGRADE.logProof <- OpexAirUpgradeProof;
  ::OpexAirUpgradeOpenYear = OpexUpgradeLogOpen;
  ::OpexAirUpgradeScan = OpexUpgradeLogScan;
  ::OpexAirUpgradeRenew = OpexUpgradeLogRenew;
  ::OpexAirUpgradeDrop = OpexUpgradeLogDrop;
  ::OpexAirUpgradeRequeue = OpexUpgradeLogRequeue;
  ::OpexAirUpgradeLevel = OpexUpgradeLogLevel;
  ::OpexAirUpgradeSwap = OpexUpgradeLogSwap;
  ::OpexAirUpgradeProof = OpexUpgradeLogProof;
}

// Generated by sweeps/idle_log_generate.py
function OpexLoggedRenewQuote(line, catalog, detail)
{
  local monthly = OpexAirRenewForecast(line);
  if (monthly <= 0 && AIR_RENEW_FORECAST) {
    OpexGrowReject("noForecast");
    return line;
  }
  local a = OpexAirLineStationId(line, 0);
  local b = OpexAirLineStationId(line, 1);
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)) { OpexGrowReject("station"); return line; }
  local cargo = ("cargo" in line) ? line.cargo : catalog.paxCargo;
  local left = AIStation.GetCargoWaiting(a, cargo);
  local right = AIStation.GetCargoWaiting(b, cargo);
  local stock = left < right ? left : right;
  detail.left <- left;
  detail.right <- right;
  detail.monthly <- monthly;
  if (stock <= monthly) {
    OpexGrowReject("stock");
    OpexIdleRefusal(line, detail, "stock", "below_or_equal");
    return line;
  }
  local quote = clone line;
  quote.rawset("airMonthlyPax", stock);
  return quote;
}

function OpexLoggedMarginal(line, catalog, have, neighbours, detail)
{
  if (line == null || catalog == null || have <= 0 || !("vehicles" in line)
      || line.vehicles == null || !("cargo" in line)) return OpexIdleRefusal(line, detail, "marginal", "inputs");
  local template = null;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR) {
      template = v; break;
    }
  }
  if (template == null) return OpexIdleRefusal(line, detail, "marginal", "template");
  local engineId = AIVehicle.GetEngineType(template);
  /* Le devis de renfort porte sur le moteur de la flotte en place. */
  if (!AIEngine.IsValidEngine(engineId) || !AIEngine.IsBuildable(engineId)) return OpexIdleRefusal(line, detail, "marginal", "engine");
  local price = AIEngine.GetPrice(engineId);
  if (price <= 0) return OpexIdleRefusal(line, detail, "marginal", "price");
  /* Une observation du dernier renfort deficitaire constitue un veto. */
  if (("c121MarginalSamples" in line) && line.c121MarginalSamples > 0
      && ("c121LastMarginalProfit" in line) && line.c121LastMarginalProfit <= 0)
    return OpexIdleRefusal(line, detail, "marginal", "last_loss");

  if (("c121MarginalBaseVehicles" in line) && line.c121MarginalBaseVehicles == have
      && ("c121MarginalSamples" in line) && line.c121MarginalSamples == 0
      && ("c121MarginalProfit" in line) && ("c121MarginalRevenue" in line)
      && ("c121MarginalRunning" in line) && ("c121MarginalAmort" in line)) {
    local dR = line.c121MarginalRevenue;
    local dE = line.c121MarginalRunning;
    local dA = line.c121MarginalAmort;
    if (("estimMarginalBaseVehicles" in line)
        && line.estimMarginalBaseVehicles == have
        && ("estimMarginalRawRevenue" in line)
        && ("estimMarginalRunning" in line) && ("estimMarginalAmort" in line)) {
      dR = (line.estimMarginalRawRevenue.tofloat() * ESTIM_K_R.air).tointeger();
      dE = line.estimMarginalRunning;
      dA = line.estimMarginalAmort;
    }
    /* Save/Load arrondit les floats top-level separement : reconstruire le
     * profit depuis les trois composantes sauvegardees reste exact pour le
     * classement, meme si l'ancien champ c121MarginalProfit differait d'1 GBP. */
    local dP = dR - dE - dA;
    if (dP <= 0 || dR <= 0 || dE < 0 || dA < 0) return OpexIdleRefusal(line, detail, "marginal", "cached_margin");
    return { revenue = dR, running = dE, amort = dA, profit = dP,
             price = price, engine = engineId, baseVehicles = have, source = "c121" };
  }
  if (neighbours > 0) return OpexIdleRefusal(line, detail, "marginal", "neighbours");
  local monthlyPax = ("airMonthlyPax" in line && line.airMonthlyPax > 0)
      ? line.airMonthlyPax : (("monthlyPax" in line && line.monthlyPax > 0) ? line.monthlyPax : 0);
  if (monthlyPax <= 0 || !("stationA" in line) || !("stationB" in line)
      || !AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return OpexIdleRefusal(line, detail, "marginal", "demand_or_airport");
  local typeA = AIAirport.GetAirportType(line.stationA);
  local typeB = AIAirport.GetAirportType(line.stationB);
  if (!OpexAirTypeKnown(typeA) || !OpexAirTypeKnown(typeB)) return OpexIdleRefusal(line, detail, "marginal", "airport_type");
  local airportType = (typeA == AIAirport.AT_SMALL || typeA == AIAirport.AT_COMMUTER)
      ? typeA : ((typeB == AIAirport.AT_SMALL || typeB == AIAirport.AT_COMMUTER)
          ? typeB : typeA);
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null
      || !(airportType in catalog.airPlaneChoicesByAirport)) return OpexIdleRefusal(line, detail, "marginal", "catalog");
  local plane = null;
  foreach (choice in catalog.airPlaneChoicesByAirport[airportType]) {
    if (choice.id == engineId) { plane = choice; break; }
  }
  if (plane == null) return OpexIdleRefusal(line, detail, "marginal", "model");
  local distance = ("distance" in line && line.distance > 0) ? line.distance
      : AIMap.DistanceManhattan(line.stationA, line.stationB);
  if (distance <= 0 || !OpexAirPlaneInRange(plane, distance)) return OpexIdleRefusal(line, detail, "marginal", "range");
  local airport = { type = airportType, price = 0, maintenance = 0 };
  local before = OpexAirEconomics(catalog, airport, plane, distance,
      monthlyPax, false, 0, 0, 0, have);
  local after = OpexAirEconomics(catalog, airport, plane, distance,
      monthlyPax, false, 0, 0, 0, have + 1);
  if (before == null || after == null) return OpexIdleRefusal(line, detail, "marginal", "economics");
  local dR = after.revenueAnnual - before.revenueAnnual;
  local dE = after.runningAnnual - before.runningAnnual;
  local dA = after.amortAnnual - before.amortAnnual;
  dR = (dR.tofloat() * ESTIM_K_R.air).tointeger();
  local dP = dR - dE - dA;
  if (dR <= 0 || dP <= 0 || dE < 0 || dA < 0) return OpexIdleRefusal(line, detail, "marginal", "physical_margin");
  return { revenue = dR, running = dE, amort = dA, profit = dP,
           price = price, engine = engineId, baseVehicles = have, source = "physical" };
}

function OpexLoggedGrowWaiting(line, pax, year, date, work)
{
  if (((!("mode" in line)) && OpexGrowReject("other")) || ((line.mode != "air") && OpexGrowReject("other")) || ((!("lastAirFleetYear" in line)) && OpexGrowReject("never"))
      || ((year - line.lastAirFleetYear >= AIR_GROW_REPORTS) && OpexGrowReject("expired"))
      || ((!("targetAirPlanes" in line)) && OpexGrowReject("noTarget")) || ((!("vehicles" in line)) && OpexGrowReject("empty")) || ((line.vehicles == null) && OpexGrowReject("empty"))) return false;
  local count = line.vehicles.len();
  if (((count == 0) && OpexGrowReject("empty")) || ((count >= line.targetAirPlanes) && OpexGrowReject("target"))
      || ((("vehCount" in line && line.vehCount != count)) && OpexGrowReject("count"))
      || ((!("cargo" in line)) && OpexGrowReject("cargo")) || ((line.cargo != pax) && OpexGrowReject("cargo"))
      || ((!("year" in line)) && OpexGrowReject("age")) || ((year - line.year < AIR_GROW_REPORTS) && OpexGrowReject("age"))
      || ((!("lastProfit" in line)) && OpexGrowReject("profit")) || ((line.lastProfit <= 0) && OpexGrowReject("profit"))
      || ((("deadStreak" in line && line.deadStreak >= AIR_GROW_DEAD_STREAK)) && OpexGrowReject("dead"))
      || ((("scrapping" in line && line.scrapping)) && OpexGrowReject("scrap")) || ((("needsRefleet" in line && line.needsRefleet)) && OpexGrowReject("refleet"))
      || ((("airCrash" in line && line.airCrash.missing > 0)) && OpexGrowReject("crash"))
      || ((("airMailAction" in line && line.airMailAction.kind != "")) && OpexGrowReject("mail")) || (((work != null && work.lineId == line.lineId)) && OpexGrowReject("works"))) return false;
  local last = ("lastAirFleetDate" in line) ? line.lastAirFleetDate : (("buildDate" in line) ? line.buildDate : 0);
  return last <= 0 || date - last >= AIR_FLEET_CADENCE_DAYS || !OpexGrowReject("days");
}

function OpexLoggedGrowOffer(owner, line, index, kDec, floorScore = 0)
{
  local catalog = owner._catalog;
  local detail = {};
  local quote = OpexLoggedRenewQuote(line, catalog, detail);
  if (quote == line) return null;
  local vehicle = AIVehicle;
  local groups = OPEX_IDLE.scan != null;
  foreach (v in line.vehicles) {
    if (((!vehicle.IsValidVehicle(v)) && OpexGrowReject("vehicle")) || ((vehicle.GetState(v) == vehicle.VS_CRASHED) && OpexGrowReject("crashed"))
        || (((groups && OpexRenewPending(v))) && OpexGrowReject("pending"))) return null;
  }
  local have = line.vehicles.len();
  local cap = OpexAirCadenceCap(line, catalog, owner._lines, index);
  local a = AIAirport.GetAirportType(line.stationA);
  local b = AIAirport.GetAirportType(line.stationB);
  if (a == AIAirport.AT_SMALL || b == AIAirport.AT_SMALL) cap = min(cap, AIR_GROW_SMALL_LIMIT);
  if (((have + OpexAirMailCount(line) >= cap) && OpexGrowReject("cap"))) return null;
  local neighbours = OpexAirHubNeighbourCount(line, index);
  local m = OpexLoggedMarginal(quote, catalog, have, neighbours, detail);
  if (((m == null) && OpexGrowReject("marginal")) || ((m.profit <= 0) && OpexGrowReject("margin"))) return null;
  local project = OpexProjectFromFleet({ line = quote, want = 1, planePrice = m.price,
      baseVehicles = have, v161BaseVehicles = have, v161DeltaR = m.revenue, v161DeltaE = m.running,
      v161DeltaA = m.amort, v161Profit = m.profit, v161Engine = m.engine,
      v161Source = m.source, v161Neighbours = neighbours });
  local score = OpexSelectRejectScore(project, kDec);
  // Equal scores keep the first line. Only a contender needs runway checks.
  if (((score <= floorScore) && OpexGrowReject("score"))) return null;
  local plane = AIEngine.GetPlaneType(m.engine);
  if (((!OpexAirAirportAcceptsPlane(a, plane)) && OpexGrowReject("runway")) || ((!OpexAirAirportAcceptsPlane(b, plane)) && OpexGrowReject("runway"))
      || ((!OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB, m.engine, owner._lines)) && OpexGrowReject("cadence"))) return null;
  return { line = line, engine = m.engine, score = score, price = m.price, profit = m.profit };
}

function OpexLoggedShortlistOffer(owner, line, shortlist, kDec, floorScore = 0)
{
  local catalog = owner._catalog;
  local detail = {};
  local quote = OpexLoggedRenewQuote(line, catalog, detail);
  if (quote == line) return null;
  local vehicle = AIVehicle;
  local groups = OPEX_IDLE.scan != null;
  foreach (v in line.vehicles) {
    if (((!vehicle.IsValidVehicle(v)) && OpexGrowReject("vehicle")) || ((vehicle.GetState(v) == vehicle.VS_CRASHED) && OpexGrowReject("crashed"))
        || (((groups && OpexRenewPending(v))) && OpexGrowReject("pending"))) return null;
  }
  local have = line.vehicles.len();
  // Only a healthy fleet with matched stock needs the routes index.
  if (shortlist.routes == null) shortlist.routes = OpexAirBuildRoutesIndex(owner._lines);
  local index = shortlist.routes;
  local neighbours = OpexAirHubNeighbourCount(line, index);
  local m = OpexLoggedMarginal(quote, catalog, have, neighbours, detail);
  if (((m == null) && OpexGrowReject("marginal")) || ((m.profit <= 0) && OpexGrowReject("margin"))) return null;
  local project = OpexProjectFromFleet({ line = quote, want = 1, planePrice = m.price,
      baseVehicles = have, v161BaseVehicles = have, v161DeltaR = m.revenue, v161DeltaE = m.running,
      v161DeltaA = m.amort, v161Profit = m.profit, v161Engine = m.engine,
      v161Source = m.source, v161Neighbours = neighbours });
  local score = OpexSelectRejectScore(project, kDec);
  // Equal scores keep the first line. Only a contender needs runway checks.
  if (((score <= floorScore) && OpexGrowReject("score"))) return null;
  local cap = OpexAirCadenceCap(line, catalog, owner._lines, index);
  local a = AIAirport.GetAirportType(line.stationA);
  local b = AIAirport.GetAirportType(line.stationB);
  if (a == AIAirport.AT_SMALL || b == AIAirport.AT_SMALL) cap = min(cap, AIR_GROW_SMALL_LIMIT);
  if (((have + OpexAirMailCount(line) >= cap) && OpexGrowReject("cap"))) return null;
  local plane = AIEngine.GetPlaneType(m.engine);
  if (((!OpexAirAirportAcceptsPlane(a, plane)) && OpexGrowReject("runway")) || ((!OpexAirAirportAcceptsPlane(b, plane)) && OpexGrowReject("runway"))
      || ((!OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB, m.engine, owner._lines)) && OpexGrowReject("cadence"))) return null;
  return { line = line, engine = m.engine, score = score, price = m.price, profit = m.profit };
}

function OpexLoggedGrowVisit(owner, year)
{
  local purse = OpexIdlePurse(owner);
  OPEX_IDLE.available = purse;
  if (((purse == null) && OpexGrowReject("unknown")) || ((purse <= 0) && OpexGrowReject("emptyPurse")) || ((owner._catalog == null) && OpexGrowReject("catalog")) || ((owner._lines == null) && OpexGrowReject("lines"))) return;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  // Leave the standing airport quote available. Only its actual commands
  // debit the purse. The quote is conservative during the exchange of planes.
  local works = work == null ? 0 : OpexAirUpgradeRest(work);
  local date = AIDate.GetCurrentDate();
  if (((AIDate.GetYear(date) != year) && OpexGrowReject("year")) || (((OPEX_IDLE.served != null
      && OPEX_IDLE.served.lastAirFleetYear == year
      && AIDate.GetMonth(OPEX_IDLE.served.lastAirFleetDate) == AIDate.GetMonth(date))) && OpexGrowReject("served"))) return;
  local month = OPEX_IDLE.month;
  local index = null;
  local kDec = OpexGetCachedDiscountFactor();
  local best = null;
  local floorScore = 0;
  local pax = owner._catalog.paxCargo;
  foreach (candidate in owner._lines) {
    if (!OpexLoggedGrowWaiting(candidate, pax, year, date, work)) continue;
    if (index == null) index = OpexAirBuildRoutesIndex(owner._lines);
    local offer = OpexLoggedGrowOffer(owner, candidate, index, kDec, floorScore);
    if (offer != null) { best = offer; floorScore = offer.score; }
  }
  if (best == null) return;
  local line = best.line;
  local before = line.vehicles.len();
  // A save between CloneVehicle and publication may already own the clone.
  local shared = AIVehicleList_SharedOrders(line.vehicles[0]);
  foreach (v in line.vehicles) shared.RemoveItem(v);
  if (((!shared.IsEmpty()) && OpexGrowReject("shared"))) return;
  while (best != null && (OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1) || !OpexGrowReject("slots"))) {
    local hangar = AIAirport.GetHangarOfAirport(line.stationA);
    local cost = OpexAirReinforcementCost(line, hangar, best.engine, best.price);
    purse = OpexIdlePurse(owner);
    if ((month != OPEX_IDLE.month && OpexGrowReject("month")) || ((purse == null) && OpexGrowReject("unknown")) || ((cost == null) && OpexGrowReject("cost"))
        || ((purse < works + cost + OpexCityFeederCashReserve(best.engine)) && OpexGrowReject("reserve"))
        || ((OpexIdleAwaited(owner, purse, best.score)) && OpexGrowReject("project"))) break;
    OpexDropFleetProjection(owner, line);
    local costs = AIAccounting();
    // Null catalog keeps the quoted engine even with the legacy upgrade path.
    local grown = OpexGrowBaseAdd(line, null, owner._lines, best.engine);
    local paid = costs.GetCosts();
    OpexIdleSpent(paid);
    if (((grown.added <= 0) && OpexGrowReject("failed"))) break;
    line.vehCount <- line.vehicles.len();
    line.trains <- line.vehCount;
    line.lastAirFleetDate <- AIDate.GetCurrentDate();
    line.lastAirFleetYear <- AIDate.GetYear(line.lastAirFleetDate);
    OPEX_IDLE.served = line;
    if ("lastRevenue" in line) {
      line.c121MarginalBaselineProfit <- line.lastProfit;
      line.c121MarginalBaselineRevenue <- line.lastRevenue;
      line.c121MarginalBaselineVehicles <- before;
      line.c121MarginalObserveYear <- line.lastAirFleetYear + AIR_GROW_REPORTS;
    }
    OpexRecordCapexSpend("air", "vehBuy", paid);
    if (DECISION_LOG) OpexDecide("AIR_GROW_IDLE", "line=" + line.lineId + " total=" + line.vehCount
        + " cost=" + paid + " profit=" + best.profit + " score=" + best.score + " purse=" + OPEX_IDLE.purse);
    if (line.vehCount >= line.targetAirPlanes || month != OPEX_IDLE.month) break;
    best = OpexLoggedGrowOffer(owner, line, index, kDec);
  }
}

function OpexLoggedShortlistVisit(owner, year)
{
  local purse = OpexIdlePurse(owner);
  OPEX_IDLE.available = purse;
  if (((purse == null) && OpexGrowReject("unknown")) || ((purse <= 0) && OpexGrowReject("emptyPurse")) || ((owner._catalog == null) && OpexGrowReject("catalog")) || ((owner._lines == null) && OpexGrowReject("lines"))) return;
  local work = ("upgrade" in OPEX_IDLE) ? OPEX_IDLE.upgrade.work : null;
  // Leave the standing airport quote available. Only its actual commands
  // debit the purse. The quote is conservative during the exchange of planes.
  local works = work == null ? 0 : OpexAirUpgradeRest(work);
  local date = AIDate.GetCurrentDate();
  if (((AIDate.GetYear(date) != year) && OpexGrowReject("year")) || (((OPEX_IDLE.served != null
      && OPEX_IDLE.served.lastAirFleetYear == year
      && AIDate.GetMonth(OPEX_IDLE.served.lastAirFleetDate) == AIDate.GetMonth(date))) && OpexGrowReject("served"))) return;
  local month = OPEX_IDLE.month;
  local shortlist = { routes = null };
  local kDec = OpexGetCachedDiscountFactor();
  local best = null;
  local floorScore = 0;
  local pax = owner._catalog.paxCargo;
  foreach (candidate in owner._lines) {
    if (!OpexLoggedGrowWaiting(candidate, pax, year, date, work)) continue;
    local offer = OpexLoggedShortlistOffer(owner, candidate, shortlist, kDec, floorScore);
    if (offer != null) { best = offer; floorScore = offer.score; }
  }
  if (best == null) return;
  local index = shortlist.routes;
  local line = best.line;
  local before = line.vehicles.len();
  // A save between CloneVehicle and publication may already own the clone.
  local shared = AIVehicleList_SharedOrders(line.vehicles[0]);
  foreach (v in line.vehicles) shared.RemoveItem(v);
  if (((!shared.IsEmpty()) && OpexGrowReject("shared"))) return;
  while (best != null && (OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1) || !OpexGrowReject("slots"))) {
    local hangar = AIAirport.GetHangarOfAirport(line.stationA);
    local cost = OpexAirReinforcementCost(line, hangar, best.engine, best.price);
    purse = OpexIdlePurse(owner);
    if ((month != OPEX_IDLE.month && OpexGrowReject("month")) || ((purse == null) && OpexGrowReject("unknown")) || ((cost == null) && OpexGrowReject("cost"))
        || ((purse < works + cost + OpexCityFeederCashReserve(best.engine)) && OpexGrowReject("reserve"))
        || ((OpexIdleAwaited(owner, purse, best.score)) && OpexGrowReject("project"))) break;
    OpexDropFleetProjection(owner, line);
    local costs = AIAccounting();
    // Null catalog keeps the quoted engine even with the legacy upgrade path.
    local grown = OpexGrowBaseAdd(line, null, owner._lines, best.engine);
    local paid = costs.GetCosts();
    OpexIdleSpent(paid);
    if (((grown.added <= 0) && OpexGrowReject("failed"))) break;
    line.vehCount <- line.vehicles.len();
    line.trains <- line.vehCount;
    line.lastAirFleetDate <- AIDate.GetCurrentDate();
    line.lastAirFleetYear <- AIDate.GetYear(line.lastAirFleetDate);
    OPEX_IDLE.served = line;
    if ("lastRevenue" in line) {
      line.c121MarginalBaselineProfit <- line.lastProfit;
      line.c121MarginalBaselineRevenue <- line.lastRevenue;
      line.c121MarginalBaselineVehicles <- before;
      line.c121MarginalObserveYear <- line.lastAirFleetYear + AIR_GROW_REPORTS;
    }
    OpexRecordCapexSpend("air", "vehBuy", paid);
    if (DECISION_LOG) OpexDecide("AIR_GROW_IDLE", "line=" + line.lineId + " total=" + line.vehCount
        + " cost=" + paid + " profit=" + best.profit + " score=" + best.score + " purse=" + OPEX_IDLE.purse);
    if (line.vehCount >= line.targetAirPlanes || month != OPEX_IDLE.month) break;
    best = OpexLoggedGrowOffer(owner, line, index, kDec);
  }
}

// Generated by sweeps/airport_sieve.py via idle_log_generate.py.
// Count overlap once, in the old airport scan. Never edit the planner list.
function OpexSieveApartCount(n, tiles)
{
  if (n.zone.IsEmpty()) return tiles.Count();
  local other = AITileList();
  other.AddList(tiles);
  other.RemoveList(n.zone);
  return other.Count();
}

function OpexSieveStart(n, tiles)
{
  n.apart = OpexSieveApartCount(n, tiles);
  n.previous = n.apart;
}

function OpexSieveCount(n, tiles, key)
{
  local count = tiles.Count();
  if (key == "distance" || key == "rectangle") count = OpexSieveApartCount(n, tiles);
  n[key] += n.previous - count;
  n.previous = count;
}

function OpexSieveReport(n, station, airport)
{
  local bare = "keep" in station && station.keep == station.pieces && station.leave.len() > 0;
  OpexDecide("AIR_UPGRADE_SIEVE", "station=" + station.sid + " town=" + station.town.id
      + " type=" + airport.type + " bare=" + (bare ? 1 : 0) + " stops=" + station.pieces.len()
      + " over=" + n.over + " apart=" + n.apart + " area=" + (n.over + n.apart)
      + " spread=" + n.spread
      + " emptyBox=" + n.emptyBox
      + " noise=" + n.noise
      + " slopes=" + n.slopes
      + " overSpread=" + n.overSpread
      + " overBusy=" + n.overBusy
      + " overCoast=" + n.overCoast
      + " high=" + n.high
      + " low=" + n.low
      + " distance=" + n.distance
      + " rectangle=" + n.rectangle
      + " water=" + n.water
      + " coast=" + n.coast
      + " slot=" + n.slot
      + " nearest=" + n.nearest
      + " acceptance=" + n.acceptance
      + " production=" + n.production
      + " town=" + n.town
      + " passengers=" + n.passengers
      + " houses=" + n.houses
      + " tie=" + n.tie
      + " refused=" + n.refused
      + " contact=" + n.contact
      + " ground=" + n.ground
      + " edge=" + n.edge
      + " incomplete=" + n.incomplete
      + " wet=" + n.wet
      + " shore=" + n.shore
      + " river=" + n.river
      + " relief=" + n.relief
      + " corner=" + n.corner
      + " border=" + n.border
      + " level=" + n.level
      + " ranked=" + n.ranked
      + " left=" + n.left);
}

function OpexSieveRankedTiles(n, town, airport, requiredSlotTownId, paxCargo, rInner, rOuter, probes)
{
  local w = airport.width;
  local h = airport.height;
  local offX = w - 1;
  local offY = h - 1;
  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local townX = AIMap.GetTileX(town.tile);
  local townY = AIMap.GetTileY(town.tile);
  local box = OpexAirRankedBox(townX, townY, offX, offY, mapX, mapY, rOuter);
  if (box == null) return null;
  box = OpexAirRankedInsetVoid(box, mapX, mapY);
  if (box == null) return null;
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(box.minX, box.minY), AIMap.GetTileIndex(box.maxX, box.maxY));
  OpexSieveStart(n, tiles);
  OpexAirRankedDropCore(tiles, townX, townY, box.minX, box.minY, box.maxX, box.maxY, rInner - 1);
  if (tiles.Count() == 0) return null;
  OpexAirRankedClipDistance(tiles, townX, townY, box.minX, box.minY, box.maxX, box.maxY, w, h);
  OpexSieveCount(n, tiles, "distance");
  local raw = tiles.Count();
  if ("examined" in probes) probes.examined += raw;
  if (raw == 0) return null;
  local radius = AIAirport.GetAirportCoverageRadius(airport.type);
  tiles.Valuate(AITile.IsBuildableRectangle, w, h);
  tiles.KeepValue(1);
  OpexSieveCount(n, tiles, "rectangle");
  tiles.Valuate(AITile.IsWaterTile);
  tiles.KeepValue(0);
  OpexSieveCount(n, tiles, "water");
  tiles.Valuate(AITile.IsCoastTile);
  tiles.KeepValue(0);
  OpexSieveCount(n, tiles, "coast");
  if (requiredSlotTownId >= 0) {
    tiles.Valuate(AITile.GetClosestTown);
    tiles.KeepValue(requiredSlotTownId);
    OpexSieveCount(n, tiles, "slot");
  }
  tiles.Valuate(AIAirport.GetNearestTown, airport.type);
  tiles.KeepValue(town.id);
  OpexSieveCount(n, tiles, "nearest");
  tiles.Valuate(AITile.GetCargoAcceptance, paxCargo, w, h, radius);
  tiles.KeepAboveValue(7);
  OpexSieveCount(n, tiles, "acceptance");
  tiles.Valuate(AITile.GetCargoProduction, paxCargo, w, h, radius);
  tiles.KeepAboveValue(0);
  OpexSieveCount(n, tiles, "production");
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  return { tiles = tiles, raw = raw };
}

function OpexSieveUpgradeApartTiles(n, station, airport, box, pax)
{
  if (box == null) {
    local ranked = OpexSieveRankedTiles(n, station.town, airport, station.town.id, pax, 0, AIR_SITE_RADIUS, {});
    return ranked != null ? ranked.tiles : AITileList();
  }
  local tiles = AITileList();
  OpexAirUpgradeRect(tiles, box.minX, box.minY, box.maxX, box.maxY, true);
  OpexSieveStart(n, tiles);
  tiles.Valuate(AITile.IsBuildableRectangle, airport.width, airport.height);
  tiles.KeepValue(1);
  OpexSieveCount(n, tiles, "rectangle");
  return tiles;
}

function OpexSieveRemove(tiles, airport, bad)
{
  local dx = airport.width - 1;
  local dy = airport.height - 1;
  for (local t = bad.Begin(); !bad.IsEnd(); t = bad.Next()) {
    local x = AIMap.GetTileX(t);
    local y = AIMap.GetTileY(t);
    tiles.RemoveRectangle(AIMap.GetTileIndex(x > dx ? x - dx : 1, y > dy ? y - dy : 1), t);
  }
}

function OpexSieveUpgradeBad(n, shadow, airport, area, z)
{
  local bad = AITileList();
  local part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.IsBuildable);
  part.KeepValue(0);
  bad.AddList(part);
  OpexSieveRemove(shadow, airport, part);
  OpexSieveCount(n, shadow, "overBusy");
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.IsCoastTile);
  part.KeepValue(1);
  bad.AddList(part);
  OpexSieveRemove(shadow, airport, part);
  OpexSieveCount(n, shadow, "overCoast");
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.GetMaxHeight);
  part.KeepAboveValue(z + 1);
  bad.AddList(part);
  OpexSieveRemove(shadow, airport, part);
  OpexSieveCount(n, shadow, "high");
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.GetMinHeight);
  part.KeepBelowValue(z - 1);
  bad.AddList(part);
  OpexSieveRemove(shadow, airport, part);
  OpexSieveCount(n, shadow, "low");
  return bad;
}

function OpexSieveUpgradeOverTiles(n, station, airport, box)
{
  local tiles = AITileList();
  if (station.anchor < 0) return tiles;
  if (AIGameSettings.GetValue("economy.station_noise_level") != 0) { n.noise = 1; return tiles; }
  if (AIGameSettings.GetValue("construction.build_on_slopes") == 0) { n.slopes = 1; return tiles; }
  local x0 = station.x - airport.width + 1;
  local y0 = station.y - airport.height + 1;
  local x1 = station.x + station.width - 1;
  local y1 = station.y + station.height - 1;
  local lastX = AIMap.GetMapSizeX() - 1 - airport.width;
  local lastY = AIMap.GetMapSizeY() - 1 - airport.height;
  OpexAirUpgradeRect(tiles, x0, y0, x1 < lastX ? x1 : lastX, y1 < lastY ? y1 : lastY, true);
  n.over = tiles.Count();
  n.previous = n.over;
  n.zone.AddList(tiles);
  if (box != null) {
    local keep = AITileList();
    OpexAirUpgradeRect(keep, box.minX, box.minY, box.maxX, box.maxY, true);
    tiles.KeepList(keep);
    OpexSieveCount(n, tiles, "overSpread");
  }
  if (tiles.IsEmpty()) return tiles;
  local area = AITileList();
  OpexAirUpgradeRect(area, x0, y0, x1 + airport.width - 1, y1 + airport.height - 1, true);
  OpexAirUpgradeRect(area, station.x, station.y, x1, y1, false);
  local shadow = AITileList();
  shadow.AddList(tiles);
  local bad = OpexSieveUpgradeBad(n, shadow, airport, area, AITile.GetMaxHeight(station.anchor));
  // bad is a subset of the clipped area: t is already a valid far corner.
  local dx = airport.width - 1;
  local dy = airport.height - 1;
  for (local t = bad.Begin(); !bad.IsEnd(); t = bad.Next()) {
    local x = AIMap.GetTileX(t);
    local y = AIMap.GetTileY(t);
    tiles.RemoveRectangle(AIMap.GetTileIndex(x > dx ? x - dx : 1, y > dy ? y - dy : 1), t);
  }
  return tiles;
}

function OpexSieveFootprintCheapOkNative(n, anchor, airport)
{
  local w = airport.width;
  local h = airport.height;
  if (!AITile.IsBuildableRectangle(anchor, w, h)) { n.ground++; return false; }
  local endTile = anchor + AIMap.GetTileIndex(w - 1, h - 1);
  if (!AIMap.IsValidTile(anchor) || !AIMap.IsValidTile(endTile)) { n.edge++; return false; }
  local tiles = AITileList();
  tiles.AddRectangle(anchor, endTile);
  local need = w * h;
  if (tiles.Count() != need) { n.incomplete++; return false; }
  tiles.Valuate(AITile.IsWaterTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) { n.wet++; return false; }
  tiles.Valuate(AITile.IsCoastTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) { n.shore++; return false; }
  tiles.Valuate(AITile.IsRiverTile);
  tiles.KeepValue(0);
  if (tiles.Count() != need) { n.river++; return false; }
  tiles.Valuate(AITile.GetMinHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local minH = tiles.GetValue(tiles.Begin());
  tiles.Valuate(AITile.GetMaxHeight);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local maxH = tiles.GetValue(tiles.Begin());
  if (maxH - minH >= 2) { n.relief++; return false; }
  return true;
}

function OpexSieveUpgradeCorners(n, tile, airport, z)
{
  local x0 = AIMap.GetTileX(tile);
  local y0 = AIMap.GetTileY(tile);
  local grid = [];
  local top = 0;
  for (local y = 0; y <= airport.height; y++) {
    local row = [];
    for (local x = 0; x <= airport.width; x++) {
      local high = AITile.GetCornerHeight(AIMap.GetTileIndex(x0 + x, y0 + y), AITile.CORNER_N);
      if (high > top) top = high;
      row.append(high);
    }
    grid.append(row);
  }
  if (z < 0) z = top;
  local out = [];
  for (local y = 0; y <= airport.height; y++) {
    for (local x = 0; x <= airport.width; x++) {
      if (grid[y][x] > z + 1 || grid[y][x] < z - 1) { n.corner++; return null; }
      if (grid[y][x] <= z) continue;
      grid[y][x] = z;
      out.append({ tile = AIMap.GetTileIndex(x0 + x, y0 + y), up = false });
    }
  }
  if (out.len() > 0 && !OpexAirUpgradeBorder(x0, y0, airport, grid)) { n.border++; return null; }
  for (local y = 0; y < airport.height; y++) {
    for (local x = 0; x < airport.width; x++) {
      if (grid[y][x] == z || grid[y][x + 1] == z || grid[y + 1][x] == z || grid[y + 1][x + 1] == z) continue;
      local cx = x + 1 < airport.width ? x + 1 : x;
      local cy = y + 1 < airport.height ? y + 1 : y;
      grid[cy][cx] = z;
      out.append({ tile = AIMap.GetTileIndex(x0 + cx, y0 + cy), up = true });
    }
  }
  return out;
}

function OpexSieveUpgradeLevelCost(n, tile, airport, z)
{
  local corners = OpexSieveUpgradeCorners(n, tile, airport, z);
  if (corners == null) return null;
  local costs = AIAccounting();
  local test = AITestMode();
  for (local i = 0; i < corners.len(); i++) {
    if (!OpexAirUpgradeMove(corners[i])) { n.level++; return null; }
  }
  return costs.GetCosts();
}

function OpexSieveUpgradeSite(station, airport, pax)
{
  local n = { over = 0, apart = 0, previous = 0, zone = AITileList(),
      spread = 0, emptyBox = 0, noise = 0, slopes = 0, overSpread = 0, overBusy = 0, overCoast = 0, high = 0, low = 0, distance = 0, rectangle = 0, water = 0, coast = 0, slot = 0, nearest = 0, acceptance = 0, production = 0, town = 0, passengers = 0, houses = 0, tie = 0, refused = 0, contact = 0, ground = 0, edge = 0, incomplete = 0, wet = 0, shore = 0, river = 0, relief = 0, corner = 0, border = 0, level = 0, ranked = 0, left = 0 };
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (airport.width > spread || airport.height > spread) {
    n.spread = 1;
    OpexSieveReport(n, station, airport);
    return null;
  }
  local box = OpexAirUpgradeKeepBox(station, airport, spread);
  if (box != null && (box.minX > box.maxX || box.minY > box.maxY)) n.emptyBox = 1;
  local over = OpexSieveUpgradeOverTiles(n, station, airport, box);
  local tiles = OpexSieveUpgradeApartTiles(n, station, airport, box, pax);
  local apart = tiles.Count();
  tiles.AddList(over);
  n.previous = tiles.Count();
  // Neither terrain scan found an anchor: skip town, stops and sorting.
  if (!tiles.IsEmpty()) {
    tiles.Valuate(AITile.GetClosestTown);
    tiles.KeepValue(station.town.id);
    OpexSieveCount(n, tiles, "town");
    if (!OpexAirUpgradeStopsAccept(station, pax)) {
      local reach = AIAirport.GetAirportCoverageRadius(airport.type);
      tiles.Valuate(AITile.GetCargoAcceptance, pax, airport.width, airport.height, reach);
      tiles.KeepAboveValue(AIR_UPGRADE_LAST_PARTIAL);
      OpexSieveCount(n, tiles, "passengers");
    }
    if (!tiles.IsEmpty()) OpexAirUpgradeWeigh(station, airport, tiles, pax);
    if (station.pieces.len() == 0) tiles.KeepAboveValue(0);
    OpexSieveCount(n, tiles, "houses");
    tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  }
  local found = null;
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    if (found != null && tiles.GetValue(t) < found.value) break;
    n.previous--;
    local flat = OpexAirRankedFlat(t, airport);
    local inside = over.HasItem(t);
    local plain = flat && !inside;
    if (found != null && !plain) { n.tie++; continue; }
    if (t in AIR_UPGRADE.refused) { n.refused++; continue; }
    if (!OpexAirUpgradeApart(t, airport, station.sid)) { n.contact++; continue; }
    if (!inside && !OpexSieveFootprintCheapOkNative(n, t, airport)) continue;
    local z = inside ? AITile.GetMaxHeight(station.anchor) : -1;
    local cost = flat ? 0 : OpexSieveUpgradeLevelCost(n, t, airport, z);
    if (cost == null) continue;
    if (found != null) n.ranked++;
    found = { tile = t, over = inside, level = !flat, z = z, cost = cost, value = tiles.GetValue(t) };
    if (plain) break;
  }
  if (found == null && DECISION_LOG) {
    OpexAirPlaceLog(station, airport, box, pax);
    OpexDecide("AIR_UPGRADE_NOSITE", "station=" + station.sid
      + " town=" + station.town.id + " type=" + airport.type + " stops=" + station.pieces.len()
      + " apart=" + apart + " over=" + over.Count() + " kept=" + tiles.Count());
  }
  n.ranked += n.previous;
  if (found != null) n.left++;
  OpexSieveReport(n, station, airport);
  return found;
}

function OpexSieveUpgradeRecord(owner, sid)
{
  local station = OpexAirUpgradeStation(sid);
  if (station == null || station.anchor < 0) return null;
  local catalog = owner._catalog;
  local now = OpexAirUpgradeEnd(station.type, station.width, station.height, station.anchor, station.pieces);
  now.done = true;
  OpexAirUpgradeDemand(station, now, true, catalog);
  local record = { station = station, now = now, options = [] };
  /* Un aeroport ouvert aux gros avions n'a plus que des passagers a gagner. */
  local open = OpexAirAirportAcceptsPlane(station.type, AIAirport.PT_BIG_PLANE);
  local recovery = OpexAirRecoveryOwnsAirport(station.anchor);
  if (recovery || (open && now.all)) {
    OpexDecide("AIR_UPGRADE_OPTIONS", "station=" + sid + " skip=" + (recovery ? "recovery" : "covered"));
    return record;
  }
  local upkeep = AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0;
  local types = OpexAirUpgradeTypes(station.type);
  if (types.len() == 0) OpexDecide("AIR_UPGRADE_OPTIONS", "station=" + sid + " skip=types");
  for (local i = 0; i < types.len(); i++) {
    local end = OpexAirUpgradeOffer(owner, station, now, types[i], catalog);
    if (end == null) continue;
    if (open && end.pax <= now.pax) {
      OpexDecide("AIR_UPGRADE_OPTIONS", "station=" + sid + " type=" + types[i].type + " skip=demand");
      continue;
    }
    if (upkeep) end.yearly = AIR_MAIL_MONTHS_PER_YEAR * (AIAirport.GetMonthlyMaintenanceCost(end.type)
        - AIAirport.GetMonthlyMaintenanceCost(station.type));
    record.options.append(end);
  }
  return record;
}
if (AIR_AIRPORT_UPGRADE) {
  ::OpexAirUpgradeSite = OpexSieveUpgradeSite;
  ::OpexAirUpgradeRecord = OpexSieveUpgradeRecord;
}
