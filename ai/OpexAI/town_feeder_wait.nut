// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded after the ordinary, lean and shuttle bindings. No per-call switch.
function OpexTownWaitLive(line)
{
  return line != null && ("mode" in line) && ("vehicles" in line) && line.vehicles != null
      && ("lineId" in line) && ("stationA" in line) && ("stationB" in line)
      && (!("scrapping" in line) || !line.scrapping)
      && ((MODE_AIR && line.mode == "air") || (MODE_RAIL && line.mode == "rail"));
}

function OpexTownWaitRoom(v, cargo)
{
  if (cargo < 0) return false;
  local cap = AIVehicle.GetCapacity(v, cargo);
  if (cap <= 0) return false;
  local load = AIVehicle.GetCargoLoad(v, cargo);
  return load >= 0 && load < cap;
}

// The month travels with the counts: a reload cannot sample the same month twice.
function OpexTownWaitSample(owner, month)
{
  local catalog = owner._catalog;
  foreach (line in owner._lines) {
    if (!OpexTownWaitLive(line) || (("townWaitMonth" in line) && line.townWaitMonth == month)) continue;
    local seen = 0, waiting = 0;
    local fleet = line.vehicles;
    if (("mailPlanes" in line) && line.mailPlanes != null && line.mailPlanes.len() > 0) {
      fleet = clone line.vehicles;
      fleet.extend(line.mailPlanes);
    }
    foreach (v in fleet) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      seen++;
      if (AIVehicle.GetState(v) == AIVehicle.VS_AT_STATION
          && (OpexTownWaitRoom(v, catalog.paxCargo) || OpexTownWaitRoom(v, catalog.mailCargo))) waiting++;
    }
    line.townWaitMonth <- month;
    line.townSeen <- seen + (("townSeen" in line) ? line.townSeen : 0);
    line.townWaiting <- waiting + (("townWaiting" in line) ? line.townWaiting : 0);
    OpexSaveProjectionDrop(owner, line);
  }
}

OpexCityFeederTryBeforeWaiting <- OpexCityFeederTry;
OPEX_TOWN_WAIT_MONTH <- -1;
function OpexCityFeederTryWaiting(owner, year)
{
  if (OpexCityFeederEnabled() && owner != null && owner._catalog != null && owner._lines != null) {
    // Refleet may have crossed New Year since dispatch.
    local date = AIDate.GetCurrentDate();
    local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
    if (month != OPEX_TOWN_WAIT_MONTH) {
      OpexTownWaitSample(owner, month);
      ::OPEX_TOWN_WAIT_MONTH = month;
    }
  }
  return OpexCityFeederTryBeforeWaiting(owner, AIDate.GetYear(AIDate.GetCurrentDate()));
}
::OpexCityFeederTry = OpexCityFeederTryWaiting;

// Same calendar and engine lifetime units as OpexCityFeederOrdinaryScore.
function OpexTownWaitAnnual(engine, quote, count)
{
  local days = AIEngine.GetMaxAge(engine);
  if (days <= 0) return null;
  return count * AIEngine.GetRunningCost(engine) + quote * 365.0 / days;
}

// Keep the construction quote. Older saves only have the vehicle purchase.
// Subsequent purchases are separate: charge each additional live vehicle once.
function OpexTownWaitCosts(lines, only = null)
{
  local costs = {};
  foreach (line in lines) {
    if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
        || line.scrapping || (only != null && line.parentAirLineId != only)) continue;
    local id = line.parentAirLineId;
    local first = true;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      local engine = AIVehicle.GetEngineType(v);
      local quote = first && ("actualCapital" in line) && line.actualCapital > 0
          ? line.actualCapital : AIEngine.GetPrice(engine);
      if (first && ("townWaitQuote" in line)) quote = line.townWaitQuote;
      first = false;
      local annual = OpexTownWaitAnnual(engine, quote, 1);
      if (annual != null) costs[id] <- annual + ((id in costs) ? costs[id] : 0.0);
    }
  }
  return costs;
}

function OpexTownWaitReady(line, now)
{
  return (!("townWaitDenied" in line) || now > line.townWaitDenied + CENTRE_FEEDER_RETRY_DAYS)
      && ("buildDate" in line) && now - line.buildDate >= 365 && ("lastRevenue" in line)
      && ("townSeen" in line) && line.townSeen > 0;
}

// Compare the products even for w=1. Positive revenue then has no finite
// break-even cost. Rank such lines ahead of all finite gains, in line order.
function OpexTownWaitMargin(line, cost)
{
  local numerator = line.lastRevenue * line.townWaiting;
  local moving = line.townSeen - line.townWaiting;
  local gain = moving == 0 ? 0.0 : numerator.tofloat() / moving;
  return { ok = numerator > cost * moving, infinite = moving == 0 && numerator > 0,
      gain = gain, cost = cost, margin = gain - cost };
}

function OpexTownWaitLog(line, end, cargo, bid)
{
  if (!DECISION_LOG) return;
  OpexDecide("TOWN_FEEDER_WAIT", "line=" + line.lineId + " mode=" + line.mode
      + " end=" + end + " cargo=" + cargo + " seen=" + line.townSeen
      + " waiting=" + line.townWaiting + " revenue=" + line.lastRevenue
      + " gain=" + (bid.infinite ? "inf" : bid.gain.tostring()) + " cost=" + bid.cost
      + " decision=" + (bid.ok ? "accept" : "refuse"));
}

function OpexTownWaitReset(owner, line)
{
  line.townSeen = 0;
  line.townWaiting = 0;
  OpexSaveProjectionDrop(owner, line);
}

function OpexTownWaitRefuse(owner, line, now)
{
  line.townWaitDenied <- now;
  foreach (endB in [false, true])
    foreach (pax in [true, false])
      OpexCityFeederCentreRecord(owner, line, OpexCityFeederCentreStateKey(pax, endB), -now);
  OpexTownWaitReset(owner, line);
}

// Le premier controle precede la passe. Pendant les travaux, la navette
// indique elle-meme si elle dessert la ville.
function OpexTownWaitOpening(shuttle = false)
{
  return (GAME_DATA_RULES & 1) && (AIR_TOWN_SHUTTLE & 1) && (shuttle || OPEX_AIR_TOWN_SHUTTLE.serving)
      ? 1 : CENTRE_FEEDER_OPENING;
}

// Quote the first due, carried cargo in the existing A/B and pax/mail order.
function OpexTownWaitBid(owner, line, now, costs, shuttle = false)
{
  local catalog = owner._catalog;
  foreach (endB in [false, true]) {
    local anchor = endB ? line.stationB : line.stationA;
    if (!AIMap.IsValidTile(anchor)) continue;
    local hub = AIStation.GetStationID(anchor);
    foreach (cargo in [catalog.paxCargo, catalog.mailCargo]) {
      local key = OpexCityFeederCentreStateKey(cargo == catalog.paxCargo, endB);
      if (!OpexCityFeederCentreDue(line, key, now) || !(cargo in catalog.roadEngineByCargo)) continue;
      local engine = catalog.roadEngineByCargo[cargo];
      if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)
          || OpexCityFeederParent([line], line.lineId, hub, cargo) == null) continue;
      local quote = OpexCityFeederCentreQuote(catalog, cargo, engine.id, true, true, true);
      local count = OpexTownWaitOpening(shuttle), quoted = OpexTownWaitOpening();
      if (count < quoted)
        quote -= (quoted - count) * AIEngine.GetPrice(engine.id);
      local cost = OpexTownWaitAnnual(engine.id, quote, count);
      if (cost == null) continue;
      if (line.lineId in costs) cost += costs[line.lineId];
      local bid = OpexTownWaitMargin(line, cost);
      bid.line <- line;
      bid.endB <- endB;
      bid.cargo <- cargo;
      return bid;
    }
  }
  return null;
}

function OpexCityFeederCentreRunWaiting(owner, year, now, month)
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
  local costs = OpexTownWaitCosts(lines);
  local best = null;
  foreach (line in lines) {
    if (!OpexTownWaitLive(line) || !OpexTownWaitReady(line, now)) continue;
    st.units += 2;
    if (!OpexCityFeederCentreEndDue(line, false, now)
        && !OpexCityFeederCentreEndDue(line, true, now)) continue;
    local bid = OpexTownWaitBid(owner, line, now, costs);
    if (bid == null) continue;
    st.due++;
    if (!bid.ok) {
      OpexTownWaitLog(line, bid.endB ? "B" : "A", bid.cargo, bid);
      OpexTownWaitRefuse(owner, line, now);
      continue;
    }
    if (st.broke != null) { st.deferred++; continue; }
    if (best != null) st.backlog++;
    if (best == null || (!best.infinite && (bid.infinite || bid.margin > best.margin))) best = bid;
  }
  if (best != null) {
    local line = best.line;
    OpexTownWaitLog(line, best.endB ? "B" : "A", best.cargo, best);
    local status = OpexCityFeederCentreHub(owner, line, best.endB, year, now);
    if (st.worked) st.towns++;
    if (status == "defer") {
      st.deferred++;
      st.backlog = 0;
    } else if (OpexCityFeederCentreEndDue(line, best.endB, now)
        || (!best.endB && OpexCityFeederCentreEndDue(line, true, now))) {
      // Both ends share one decision. Retain its observations until B is settled.
      st.backlog++;
    } else OpexTownWaitReset(owner, line);
  }
  st.month = month;
  st.outcome = st.backlog > 0 ? "backlog" : "end";
  return changed || st.towns > 0;
}
::OpexCityFeederCentreRun = OpexCityFeederCentreRunWaiting;

// Ordinary scans can span months. Recheck the live parent before searching,
// then use the transaction's own quote every time admission is revalidated.
function OpexTownWaitParent(lines, id)
{
  foreach (line in lines)
    if (line != null && ("lineId" in line) && line.lineId == id && OpexTownWaitLive(line)) return line;
  return null;
}

function OpexTownWaitAllow(owner, line, anchor, cargo, engine, quote, count)
{
  local now = AIDate.GetCurrentDate();
  if (line == null || !OpexTownWaitReady(line, now)) return false;
  local cost = OpexTownWaitAnnual(engine, quote, count);
  if (cost == null) return false;
  local costs = OpexTownWaitCosts(owner._lines, line.lineId);
  if (line.lineId in costs) cost += costs[line.lineId];
  local bid = OpexTownWaitMargin(line, cost);
  OpexTownWaitLog(line, anchor == line.stationB ? "B" : "A", cargo, bid);
  if (!bid.ok) OpexTownWaitRefuse(owner, line, now);
  return bid.ok;
}

OpexCityFeederScanOpenBeforeWaiting <- OpexCityFeederScanOpen;
function OpexCityFeederScanOpenWaiting(owner, scan, target)
{
  local catalog = owner._catalog;
  local line = OpexTownWaitParent(owner._lines, target.lineId);
  if (line == null || !(target.cargo in catalog.roadEngineByCargo)) return null;
  local engine = catalog.roadEngineByCargo[target.cargo];
  if (engine == null || !("id" in engine)) return null;
  local quote = OpexTownWaitOrdinaryQuote(catalog, target.cargo, engine);
  if (!OpexTownWaitAllow(owner, line, target.anchor, target.cargo, engine.id, quote, 1)) return null;
  return OpexCityFeederScanOpenBeforeWaiting(owner, scan, target);
}
::OpexCityFeederScanOpen = OpexCityFeederScanOpenWaiting;

OpexCityFeederOrdinaryAdmissionPreWait <- OpexCityFeederOrdinaryAdmission;
function OpexCityFeederOrdinaryAdmissionWait(catalog, lines, plan, sourceStation, owner = null)
{
  if (owner == null && ("cityOwner" in plan)) owner = plan.cityOwner;
  if (owner == null || !("scoreEngine" in plan) || !("scoreQuote" in plan)) return false;
  local line = OpexTownWaitParent(lines, plan.parentId);
  if (!OpexTownWaitAllow(owner, line, plan.airportTile, plan.cargo,
      plan.scoreEngine, plan.scoreQuote, 1)) return false;
  return OpexCityFeederOrdinaryAdmissionPreWait(catalog, lines, plan, sourceStation, owner);
}
::OpexCityFeederOrdinaryAdmission = OpexCityFeederOrdinaryAdmissionWait;

// Check subsequent stops and cargoes in the same town against the cost
// already committed by this call, before the next construction.
OpexCityFeederAdmissionBeforeWaiting <- OpexCityFeederAdmission;
function OpexCityFeederAdmissionWaiting(catalog, lines, plan, sourceStation, owner = null)
{
  if (("centre" in plan) && plan.centre && !("existingFeederId" in plan)) {
    if (owner == null) owner = plan.cityOwner;
    local line = OpexTownWaitParent(lines, plan.parentId);
    local count = OpexTownWaitOpening();
    local quote = plan.scoreQuote;
    if (("driveThrough" in plan) && plan.driveThrough)
      quote += (count - 1) * AIEngine.GetPrice(plan.scoreEngine);
    if (!OpexTownWaitAllow(owner, line, plan.airportTile, plan.cargo, plan.scoreEngine,
        quote, count)) return false;
  }
  return OpexCityFeederAdmissionBeforeWaiting(catalog, lines, plan, sourceStation, owner);
}
::OpexCityFeederAdmission = OpexCityFeederAdmissionWaiting;

OpexCityFeederCentreAddVehiclePreWaiting <- OpexCityFeederCentreAddVehicle;
function OpexCityFeederCentreAddVehicleWaiting(owner, line, year, action, reason, mark)
{
  local route = OpexTownWaitParent(owner._lines, line.parentAirLineId);
  if (!(line.cargo in owner._catalog.roadEngineByCargo)) return false;
  local engine = owner._catalog.roadEngineByCargo[line.cargo];
  if (engine == null || !("id" in engine) || !OpexTownWaitAllow(owner, route, line.originB,
      line.cargo, engine.id, AIEngine.GetPrice(engine.id), 1)) return false;
  local bought = OpexCityFeederCentreAddVehiclePreWaiting(owner, line, year, action, reason, mark);
  if (bought && reason != "opening") OpexTownWaitReset(owner, route);
  return bought;
}
::OpexCityFeederCentreAddVehicle = OpexCityFeederCentreAddVehicleWaiting;

OpexCityFeederOrdinaryExpandPreWaiting <- OpexCityFeederOrdinaryExpand;
function OpexCityFeederOrdinaryExpandWaiting(owner, line, hub, year)
{
  local before = line.vehicles.len();
  local bought = OpexCityFeederOrdinaryExpandPreWaiting(owner, line, hub, year);
  if (bought && line.vehicles.len() > before) {
    local route = OpexTownWaitParent(owner._lines, line.parentAirLineId);
    if (route != null) OpexTownWaitReset(owner, route);
  }
  return bought;
}
::OpexCityFeederOrdinaryExpand = OpexCityFeederOrdinaryExpandWaiting;

OpexAirportFeederRegisterBuiltBeforeWait <- OpexAirportFeederRegisterBuilt;
function OpexAirportFeederRegisterBuiltWait(owner, plan, r, year, createdSource = false)
{
  local id = ("pendingLineId" in plan) && plan.pendingLineId >= 0 ? plan.pendingLineId : owner._nextLineId;
  local built = OpexAirportFeederRegisterBuiltBeforeWait(owner, plan, r, year, createdSource);
  if (!built || !("cityFeeder" in plan) || !plan.cityFeeder) return built;
  local centre = ("centre" in plan) && plan.centre;
  // Le devis d'un arret reutilise compte les vehicules d'ouverture.
  // Celui d'un arret neuf ne compte deja que le premier.
  local quote = plan.scoreQuote;
  if (centre && !createdSource) quote -= (OpexTownWaitOpening() - 1) * AIEngine.GetPrice(plan.scoreEngine);
  for (local i = owner._lines.len() - 1; i >= 0; i--) {
    local child = owner._lines[i];
    if (child == null || !("lineId" in child) || child.lineId != id) continue;
    child.townWaitQuote <- quote;
    OpexSaveProjectionDrop(owner, child);
    break;
  }
  if (!centre) {
    local route = OpexTownWaitParent(owner._lines, plan.parentId);
    if (route != null) OpexTownWaitReset(owner, route);
  }
  return built;
}
::OpexAirportFeederRegisterBuilt = OpexAirportFeederRegisterBuiltWait;


function OpexTownWaitOrdinaryQuote(catalog, cargo, engine)
{
  local price = AIEngine.GetPrice(engine.id);
  // One ordinary vehicle, with a source stub instead of a drive-through.
  return OpexCityFeederCentreQuote(catalog, cargo, engine.id, true, true, true)
      - (CENTRE_FEEDER_OPENING - 1) * price + 2 * AIRoad.GetBuildCost(catalog.roadType, AIRoad.BT_ROAD);
}

// Rank before the ordinary scan coalesces targets sharing a hub and cargo.
// Its transient cache is scoped to one target list. Open rechecks live costs.
function OpexCityFeederTargetValueWaiting(lines, line, anchor, hub, cargo, catalog, statsCache = null)
{
  local val = { primary = false, secondary = 0.0 };
  if (!OpexTownWaitReady(line, AIDate.GetCurrentDate()) || !(cargo in catalog.roadEngineByCargo)) return val;
  local engine = catalog.roadEngineByCargo[cargo];
  if (engine == null || !("id" in engine)) return val;
  local cost = OpexTownWaitAnnual(engine.id, OpexTownWaitOrdinaryQuote(catalog, cargo, engine), 1);
  if (cost == null) return val;
  if (statsCache == null) statsCache = {};
  if (!("townCosts" in statsCache)) statsCache.townCosts <- OpexTownWaitCosts(lines);
  if (line.lineId in statsCache.townCosts) cost += statsCache.townCosts[line.lineId];
  local bid = OpexTownWaitMargin(line, cost);
  val.primary = bid.infinite;
  if (bid.ok) val.secondary = bid.margin;
  return val;
}

function OpexCityFeederTargetCmpWaiting(a, b)
{
  if (a.valPrimary != b.valPrimary) return a.valPrimary ? -1 : 1;
  if (a.valSecondary != b.valSecondary) return a.valSecondary > b.valSecondary ? -1 : 1;
  return a.cargoOrder - b.cargoOrder;
}
::OpexCityFeederTargetValue = OpexCityFeederTargetValueWaiting;
::OpexCityFeederTargetCmp = OpexCityFeederTargetCmpWaiting;

// The background shuttle calls CentreCargo directly, outside CentreRun.
// Leave young lines undated and check the same rule before any site search.
function OpexAirTownShuttleServeWaiting(owner, item, now, year, month)
{
  local line = item.line;
  if (!OpexTownWaitLive(line) || !OpexTownWaitReady(line, now)) return false;
  local bid = OpexTownWaitBid(owner, line, now, OpexTownWaitCosts(owner._lines, line.lineId), true);
  if (bid == null || bid.endB != item.endB) return false;
  OpexTownWaitLog(line, bid.endB ? "B" : "A", bid.cargo, bid);
  if (!bid.ok) {
    OpexTownWaitRefuse(owner, line, now);
    return false;
  }
  local worked = OpexAirTownShuttleServeBeforeWaiting(owner, item, now, year, month);
  if (!OpexCityFeederCentreEndDue(line, false, now) && !OpexCityFeederCentreEndDue(line, true, now))
    OpexTownWaitReset(owner, line);
  return worked;
}
if ("OpexAirTownShuttleServe" in this) {
  ::OpexAirTownShuttleServeBeforeWaiting <- OpexAirTownShuttleServe;
  ::OpexAirTownShuttleServe = OpexAirTownShuttleServeWaiting;
}
