// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Index existing feeder lines to avoid scanning the whole fleet for each airport.
OPEX_SHUTTLE_VIEW <- null;
function OpexShuttleLines(lines)
{
  local view = OPEX_SHUTTLE_VIEW;
  if (view == null) return lines;
  // A ticket is appended then promoted in place before the next search.
  while (view.cursor < lines.len()) view.lines.append(lines[view.cursor++]);
  return view.lines;
}

function OpexCityFeederCentreStopsIndexed(lines, town, cargo, w)
{
  return OpexCityFeederCentreStopsBeforeIndexed(OpexShuttleLines(lines), town, cargo, w);
}
function OpexCityFeederCentreUsedIndexed(lines, town)
{
  return OpexCityFeederCentreUsedBeforeIndexed(OpexShuttleLines(lines), town);
}
function OpexCityFeederCentreDepotsIndexed(lines, town)
{
  return OpexCityFeederCentreDepotsBeforeIndexed(OpexShuttleLines(lines), town);
}
function OpexCityFeederParentProfitIndexed(lines, id)
{
  local view = OPEX_SHUTTLE_VIEW;
  return OpexCityFeederParentProfitBeforeIndexed(view != null && view.air[0].lineId == id ? view.air : lines, id);
}

function OpexAirTownShuttleServeIndexed(owner, item, now, year, month)
{
  local st = OPEX_AIR_TOWN_SHUTTLE, centre = OPEX_CITY_FEEDER_CENTRE, line = item.line;
  local known = false;
  foreach (other in owner._lines) if (other == line) { known = true; break; }
  if (!known || !OpexAirTownShuttleAirLine(line)) return false;
  // Le dernier avion a pu s'ecraser depuis le releve et garder ses ordres.
  local live = false;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) {
      live = true;
      break;
    }
  }
  if (!live) return false;
  local place = OpexAirTownShuttlePlace(line, item.endB);
  if (place == null) return false;
  local mark = OpexOpsMeasureBegin();
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  local memo = { sites = null };
  local result = "";
  centre.broke = null;
  centre.worked = false;
  local chosen = OpexAirTownShuttleChosen(owner);
  centre.offers = st.offersMonth == month ? OpexAirTownShuttleOffers(owner, st.offers, chosen) : null;
  centre.spending = true;
  // Only line references survive a build. Read tiles and vehicles again.
  local nearby = [];
  foreach (l in owner._lines)
    if (l != null && ("sourceTownId" in l) && l.sourceTownId == place.town) nearby.append(l);
  ::OPEX_SHUTTLE_VIEW = { lines = nearby, cursor = owner._lines.len(), air = [line] };
  st.serving = true;
  try {
    foreach (i in item.picks) {
      local key = OpexCityFeederCentreStateKey(i == 0, item.endB);
      if (!OPEX_AIRPORT_SHUTTLE_ACCESS) {
        if (key in line) continue;
      } else if (key in line && !OpexAirportShuttleRetry(line[key], now)) continue;
      local status = OpexCityFeederCentreCargo(owner, line, place.anchor, place.hub, place.town,
          cargos[i], year, memo);
      result += (result == "" ? "" : ",") + (i == 0 ? "pax:" : "mail:") + status;
      if (status == "defer") { st.todo = []; break; }
      OpexCityFeederCentreRecord(owner, line, key, status == "done" ? now : -now);
    }
  } catch (err) {
    ::OPEX_SHUTTLE_VIEW = null;
    st.serving = false;
    centre.spending = false;
    centre.offers = null;
    throw err;
  }
  if (centre.offers != null && !centre.offers.unknown) {
    if (st.offers != centre.offers) OpexAirTownShuttleKeepOffers(centre.offers, chosen);
    st.offers = centre.offers;
    st.offersMonth = month;
  }
  ::OPEX_SHUTTLE_VIEW = null;
  st.serving = false;
  centre.spending = false;
  centre.offers = null;
  st.end = AIController.GetTick();
  st.spent = st.end - mark.tick;
  if (DECISION_LOG && result != "") {
    local key = OpexAirTownShuttleKey(line, item.endB), fill = "";
    foreach (i in item.picks) {
      local sum = OpexAirTownShuttleFill(key, i);
      fill += (i == 0 ? " pax=" : " mail=") + sum.load + "/" + sum.room + " n=" + sum.n;
    }
    OpexDecide("AIR_TOWN_SHUTTLE", "action=town town=" + place.town + " hub=" + place.hub
        + " line=" + line.lineId + " end=" + (item.endB ? "B" : "A") + " result=" + result + fill
        + " value=" + item.value.tointeger() + " todo=" + st.todo.len()
        + " cash=" + OpexAvailableCapital() + " ticks=" + st.spent
        + " ops=" + OpexOpsMeasureEnd(mark));
  }
  return centre.worked;
}

// The recovery ticket has a unique lineId and was just appended.
function OpexAirportFeederRegisterBuiltIndexed(owner, plan, r, year, createdSource = false)
{
  if (OPEX_SHUTTLE_VIEW == null)
    return OpexAirportFeederRegisterBuiltPreIndexed(owner, plan, r, year, createdSource);
  local v = r.vehicle;
  local hasTicket = ("pendingLineId" in plan) && plan.pendingLineId >= 0;
  local id = hasTicket ? plan.pendingLineId : owner._nextLineId;
  local city = ("cityFeeder" in plan) && plan.cityFeeder;
  local cargo = city ? plan.cargo : owner._catalog.paxCargo;
  local activeLine = { stationA = plan.sourceStop, stationB = plan.hubStop,
      originA = AITown.GetLocation(plan.townId), originB = plan.airportTile,
      cargo = cargo, mode = "road", kind = city ? "city_feeder" : "pax",
      purpose = city ? "city_feeder" : "airport_feeder", sourceTownId = plan.townId,
      parentAirLineId = r.parentLine, lineId = id,
      depot = plan.depot, vehicle = v, vehicles = [v],
      trains = 1, trains0 = 1, vehCount = 1, predTrains = 1,
      nStopsA = 1, nStopsB = 1,
      capacity = AIVehicle.GetCapacity(v, cargo),
      buildDate = AIDate.GetCurrentDate(), year = year,
      distance = AIMap.DistanceManhattan(plan.sourceStop, plan.hubStop),
      actualCapital = r.actualCost, predicted = 0,
      predRevenue = 0, predRunning = 0, predAmort = 0,
      predCarried = 0, predOneWayDays = 0,
      deadStreak = 0, scrapping = false, scrapVehicles = [],
      lastLiveVehicles = 1, expandBlocked = true,
      createdSourceStop = createdSource,
      createdDepot = ("newDepot" in plan) && plan.newDepot,
      newRoadEdges = ("newRoadEdges" in plan) ? plan.newRoadEdges : [],
      newDepotStubBuilt = ("newDepotStubBuilt" in plan)
          && plan.newDepotStubBuilt,
      depotFront = ("depotFront" in plan) ? plan.depotFront : -1 };
  if (city) {
    // Publish the type with the line. Save can interrupt before the caller marks it.
    if ("centre" in plan && plan.centre) activeLine.centre <- true;
    activeLine.cityDemand <- plan.production;
    activeLine.cityParentMode <- plan.parentMode;
    activeLine.cityParentProfitBefore <- OpexCityFeederParentProfit(owner._lines, r.parentLine);
    activeLine.cityParentResidualBefore <- plan.residual;
    activeLine.cityParentLoadBefore <- plan.parentStats.load;
    activeLine.cityParentCapacityBefore <- plan.parentStats.cap;
    activeLine.cityTransferObserved <- false;
    activeLine.cityCycleDays <- 0;
  }
  if (hasTicket) {
    /* Atomic in-memory promotion: never leave a recovery record referring
     * to a bus that is now owned by a successful active line. */
    local replaced = false;
    for (local i = owner._lines.len() - 1; i >= 0; i--) {
      local line = owner._lines[i];
      if (line != null && ("purpose" in line)
          && line.purpose == "airport_feeder_recovery"
          && ("lineId" in line) && line.lineId == id) {
        // Save may interrupt before the new line is registered below.
        OpexSaveProjectionDrop(owner, line);
        owner._lines[i] = activeLine;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER_RECOVERY",
          "mode=road action=missing_commit_ticket line=" + id);
      /* Preserve a live vehicle's ownership if a corruption removed the
       * pre-commit record, but surface the broken transaction in the logs. */
      owner._lines.append(activeLine);
    }
  } else {
    owner._nextLineId++;
    owner._lines.append(activeLine);
  }
  OpexSaveProjectionDrop(owner, activeLine);
  owner._bumpLayerRevision("lines", false);
  if (DECISION_LOG) OpexDecide("AIRPORT_FEEDER", "mode=road action=built line="
      + id + " town=" + plan.townId + " hub=" + r.hubStation
      + " parent_air=" + r.parentLine + " vehicle=" + v);
  if (city && DECISION_LOG) OpexDecide("CITY_FEEDER", "action=built line=" + id
      + " cargo=" + AICargo.GetCargoLabel(cargo) + " parent=" + r.parentLine
      + " parent_mode=" + plan.parentMode + " monthly=" + plan.monthly
      + " residual_before=" + plan.residual + " source=" + plan.sourceStop
      + " parent_load_before=" + plan.parentStats.load
      + " parent_cap_before=" + plan.parentStats.cap
      + " hub=" + plan.hubStop + " hub_dt="
      + (AIRoad.IsDriveThroughRoadStationTile(plan.hubStop) ? 1 : 0));
  return true;
}

OpexCityFeederCentreStopsBeforeIndexed <- OpexCityFeederCentreStops;
OpexCityFeederCentreUsedBeforeIndexed <- OpexCityFeederCentreUsed;
OpexCityFeederCentreDepotsBeforeIndexed <- OpexCityFeederCentreDepots;
OpexCityFeederParentProfitBeforeIndexed <- OpexCityFeederParentProfit;
OpexCityFeederCentreStops = OpexCityFeederCentreStopsIndexed;
OpexCityFeederCentreUsed = OpexCityFeederCentreUsedIndexed;
OpexCityFeederCentreDepots = OpexCityFeederCentreDepotsIndexed;
OpexCityFeederParentProfit = OpexCityFeederParentProfitIndexed;
OpexAirportFeederRegisterBuiltPreIndexed <- OpexAirportFeederRegisterBuilt;
OpexAirportFeederRegisterBuilt = OpexAirportFeederRegisterBuiltIndexed;
OpexAirTownShuttleServe = OpexAirTownShuttleServeIndexed;
