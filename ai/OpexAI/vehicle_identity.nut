// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Always loaded. A vehicle number is not an immutable identity.
// Use station IDs (not platforms) and keep the order of the saved fleet.
function OpexIdentityMatches(line, v)
{
  return OpexLineVehicleType(line) == AIVehicle.GetVehicleType(v)
      && "stationA" in line && "stationB" in line
      && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationA))
      && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationB));
}

// A deferred sale needs positive evidence. IsValidVehicle checks ownership,
// not the fleet, and depot orders may also point at station tiles.
function OpexPendingSaleMatches(line, fleet, v, kind)
{
  if (AIVehicle.GetVehicleType(v) != kind || fleet == null) return false;
  // A second purchase can reuse the ID even on the same route. The unit
  // number follows the replacement (OpenTTD 15.3, vehicle_base.h:738).
  if ("roadSaleUnit" in line && (("citySellPending" in line && line.citySellPending == v)
      || ("truckPendingSale" in line && line.truckPendingSale == v))
      && AIVehicle.GetUnitNumber(v) != line.roadSaleUnit) return false;
  local member = false;
  foreach (id in fleet) if (id == v) { member = true; break; }
  if (!member || !("stationA" in line) || !("stationB" in line)) return false;
  local a = AIStation.GetStationID(line.stationA);
  local b = AIStation.GetStationID(line.stationB);
  if (a == b || !AIStation.IsValidStation(a) || !AIStation.IsValidStation(b)) return false;
  local seenA = false, seenB = false;
  local count = AIOrder.GetOrderCount(v);
  for (local i = 0; i < count; i++) {
    if (!AIOrder.IsGotoStationOrder(v, i)) continue;
    local dest = AIStation.GetStationID(AIOrder.GetOrderDestination(v, i));
    if (dest == a) seenA = true;
    if (dest == b) seenB = true;
    if (seenA && seenB) return true;
  }
  return false;
}

// Do not toggle a depot order in transit. A refused sale stays on the
// list. A line being closed belongs to scrapVehicles from then on.
function OpexFinishRoadSales(owner)
{
  local sales = OPEX_ROAD_SALES;
  for (local i = sales.len() - 1; i >= 0; i--) {
    local line = sales[i];
    local city = "citySellPending" in line;
    local field = city ? "citySellPending" : "truckPendingSale";
    if (!line.scrapping && line[field] >= 0) {
      local v = line[field];
      if (AIVehicle.IsValidVehicle(v)) {
        if (!AIVehicle.IsStoppedInDepot(v)
            && (city || AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT))) continue;
      } else if (AIEventController.IsEventWaiting()) continue;
      // Use the installed rule, including the optional rail shuttle recall.
      if (city) OpexCityFeederSellPending(owner, line);
      else {
        local station = AIStation.GetStationID(line.stationA);
        local vehicles = AIStation.IsValidStation(station) ? OpexLineVehicleIds(line, station) : [];
        OpexSaveProjectionDrop(owner, line);
        OpexRoadFreightPending(line, vehicles, vehicles.len(),
            DECISION_LOG && vehicles.len() ? AIStation.GetCargoWaiting(station, line.cargo) : 0);
      }
      if (line[field] >= 0) continue;
    }
    sales.remove(i);
  }
}

function OpexIdentityForget(old)
{
  if (old in OPEX_AIR_THROUGHPUT_VEH_STATE) delete OPEX_AIR_THROUGHPUT_VEH_STATE[old];
  if (old in OPEX_CITY_FEEDER_SERVICE) delete OPEX_CITY_FEEDER_SERVICE[old];
  if ("OPEX_AIR_TOWN_SHUTTLE" in this && old in OPEX_AIR_TOWN_SHUTTLE.seen)
    delete OPEX_AIR_TOWN_SHUTTLE.seen[old];
}

// The same route bought the reused number: its list holds it twice, the
// earlier entry still standing for the replaced vehicle.
function OpexIdentitySplit(owner, line, fields, old, fresh)
{
  // A postal purchase and a passenger replacement can share the route.
  // Resolve only a proven double claim, with opposite passenger capacities.
  local displaced = null;
  if ("cargo" in line && "mailPlanes" in line && typeof line.mailPlanes == "array"
      && "vehicles" in line && typeof line.vehicles == "array") {
    foreach (mail in line.mailPlanes) if (mail == old) {
      local pax = AIVehicle.GetCapacity(old, line.cargo) > 0;
      if (pax == (AIVehicle.GetCapacity(fresh, line.cargo) > 0)) break;
      if (!OpexAirPickupLineHasVehicle(line, old)) break;
      displaced = pax ? "mailPlanes" : "vehicles";
      if (!pax && "vehicle" in line && line.vehicle == old) line.vehicle = fresh;
      OpexDropFleetProjection(owner, line);
      break;
    }
  }
  for (local k = 0; k < fields.len(); k++) {
    local f = fields[k];
    if (!(f in line) || typeof line[f] != "array") continue;
    local ids = line[f];
    local last = -1, has = false;
    for (local j = 0; j < ids.len(); j++) {
      if (ids[j] == old) last = j;
      else if (ids[j] == fresh) has = true;
    }
    local size = ids.len();
    // The retained occurrence is in the other fleet.
    if (f == displaced) last = size;
    for (local j = last - 1; j >= 0; j--) if (ids[j] == old) {
      if (has) ids.remove(j);
      else { ids[j] = fresh; has = true; }
      last = -1;
    }
    if (last >= 0) continue;
    // Deux achats sur la meme ligne. L'action precede le second achat.
    if ("airMailAction" in line && line.airMailAction != null && line.airMailAction.vehicle == old
        && f == "mailPlanes")
      line.airMailAction.vehicle = fresh;
    OpexDropFleetProjection(owner, line);
    if (f == "vehicles" && ids.len() != size && "vehCount" in line) line.vehCount = ids.len();
  }
}

function OpexOnVehicleAutoreplacedIdentified(event)
{
  local e = AIEventVehicleAutoReplaced.Convert(event);
  if (e == null) return;
  local old = e.GetOldVehicleID();
  local fresh = e.GetNewVehicleID();
  local reused = AIVehicle.IsValidVehicle(old);
  if (DECISION_LOG) OpexDecide(reused ? "VEHICLE_ID_REUSED" : "VEHICLE_ID_REPLACED",
      "old=" + old + " new=" + fresh);
  if (!reused) {
    this._identityBaseEvent(event);
    return OpexIdentityTrain(this, old, fresh);
  }
  if (old == fresh) return;
  ::OpexIdentityForget(old);
  local streaks = this._unprofitableStreaks;
  if (streaks != null && old in streaks) delete streaks[old];
  local retire = this._vehiclesToRetire;
  local ticket = retire != null && old in retire ? retire[old] : null;
  local retiring = ticket ? ticket.lineId : null;
  local fields = ["vehicles", "mailPlanes", "scrapVehicles"];
  local live = AIVehicle.IsValidVehicle(fresh);
  local keepTicket = false;
  local moveTicket = false;
  local lines = this._lines;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    local action = "airMailAction" in line ? line.airMailAction : null;
    local primary = "vehicle" in line && line.vehicle == old;
    local acting = action != null && "vehicle" in action && action.vehicle == old;
    local found = primary || acting;
    for (local k = 0; !found && k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local ids = line[f];
      for (local j = 0; j < ids.len(); j++) if (ids[j] == old) { found = true; break; }
    }
    local sale = retiring != null && "lineId" in line && line.lineId == retiring;
    if (!found && !sale) continue;
    if (OpexIdentityMatches(line, old)) {
      local both = found && live && OpexIdentityMatches(line, fresh);
      // L'avion en retrait avait quitte la flotte avant l'envoi au hangar.
      // Le numero rachete circule sur cette meme ligne.
      if (sale && both && AIVehicle.GetVehicleType(fresh) == AIVehicle.VT_AIR
          && AIVehicle.IsStoppedInDepot(fresh) && !AIVehicle.IsStoppedInDepot(old)) moveTicket = true;
      else if (sale) keepTicket = true;
      if (both) OpexIdentitySplit(this, line, fields, old, fresh);
      continue;
    }
    if (!live || !OpexIdentityMatches(line, fresh)) continue;
    if (sale) moveTicket = true;
    if (!found) continue;
    OpexDropFleetProjection(this, line);
    if (primary) line.vehicle = fresh;
    if ("citySellPending" in line && line.citySellPending == old) line.citySellPending = fresh;
    if (acting) action.vehicle = fresh;
    for (local k = 0; k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local ids = line[f];
      local seen = false;
      for (local j = 0; j < ids.len(); j++) if (ids[j] == fresh) seen = true;
      for (local j = ids.len() - 1; j >= 0; j--) if (ids[j] == old) {
        if (seen) ids.remove(j);
        else { ids[j] = fresh; seen = true; }
      }
    }
  }
  if (ticket != null && !keepTicket) {
    delete retire[old];
    if (moveTicket && !(fresh in retire)) retire.rawset(fresh, ticket);
  }
  OpexIdentityTrain(this, old, fresh);
}

// Les clones routiers sont recenses par gare, hors de l'index des evenements.
// En reprise sans evenement, seule l'unite conservee sur une ligne unique
// permet de transferer une vente. Ne rien deduire d'un ancien numero seul.
function OpexIdentityStopped(owner, old, v, lost = null)
{
  if (!AIVehicle.IsStoppedInDepot(v) || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) return;
  local kind = AIVehicle.GetVehicleType(v);
  if (kind != AIVehicle.VT_ROAD && kind != AIVehicle.VT_AIR) return;
  if (kind == AIVehicle.VT_AIR) {
    foreach (ticket in OPEX_AIR_ROLLBACKS) {
      foreach (pos, id in ticket.vehicles) {
        if (id == v) return;
        if (id == old && !AIVehicle.IsValidVehicle(old)) { ticket.vehicles[pos] = v; return; }
      }
    }
  }
  local line = null;
  for (local i = 0; i < owner._lines.len(); i++) {
    local candidate = owner._lines[i];
    if (!OpexIdentityMatches(candidate, v)) continue;
    local fleet = null;
    if (kind == AIVehicle.VT_ROAD) fleet = OpexLineVehicleIds(candidate, AIStation.GetStationID(candidate.stationA));
    else if ("mailPlanes" in candidate && candidate.mailPlanes != null && OpexWaterContains(candidate.mailPlanes, v))
      fleet = candidate.mailPlanes;
    else if (lost != null && "lineId" in candidate && candidate.lineId in lost && "vehicles" in candidate)
      fleet = candidate.vehicles;
    if (!OpexPendingSaleMatches(candidate, fleet, v, kind)) continue;
    if (line != null) return;
    line = candidate;
  }
  if (line == null || ("scrapping" in line && line.scrapping)
      || ("scrapVehicles" in line && line.scrapVehicles != null && OpexWaterContains(line.scrapVehicles, v))) return;
  if (kind == AIVehicle.VT_ROAD) {
    foreach (field in ["busPendingReassignment", "truckPendingSale", "citySellPending"]) {
      if (!(field in line)) continue;
      local reloaded = old == null && field != "busPendingReassignment"
          && line[field] >= 0 && line[field] != v && "roadSaleUnit" in line
          && line.roadSaleUnit == AIVehicle.GetUnitNumber(v);
      if (reloaded || (old != null && line[field] == old)) {
        OpexDropFleetProjection(owner, line);
        // Repair has already appended the replacement. Discard the dead
        // number before another purchase can inherit its fleet entry.
        if (reloaded && field == "citySellPending" && !AIVehicle.IsValidVehicle(line[field])) {
          for (local j = line.vehicles.len() - 1; j >= 0; j--)
            if (line.vehicles[j] == line[field]) line.vehicles.remove(j);
          if (line.vehicle == line[field]) line.vehicle = v;
          line.trains = line.vehCount = line.vehicles.len();
          if ("predTrains" in line) line.predTrains = line.trains;
        }
        line[field] = v;
      }
      if (line[field] == v) return;
    }
    // Une revue avant l'evenement a pu retirer le bus disparu de la navette.
    if ("purpose" in line && line.purpose == "city_feeder" && "vehicles" in line
        && line.vehicles != null && !OpexWaterContains(line.vehicles, v)) {
      OpexDropFleetProjection(owner, line);
      line.vehicles.append(v);
      line.trains = line.vehCount = line.vehicles.len();
      if ("predTrains" in line) line.predTrains = line.trains;
    }
  } else {
    if (("airMailAction" in line && line.airMailAction != null && line.airMailAction.vehicle == v)
        || ("mailDelivery" in line && line.mailDelivery.vehicle == v)
        || ("airDelivery" in line && line.airDelivery.vehicle == v)) return;
    // L'ordre temporaire de vidage et l'arret au hangar survivent a la vente abandonnee.
    if (OpexAirHasUnloadOrder(v)) {
      if (AIOrder.GetOrderCount(v) == 4 && (!AIOrder.IsGotoDepotOrder(v, 3)
          || AIOrder.GetOrderFlags(v, 3) != AIOrder.OF_STOP_IN_DEPOT)) return;
      if (!OpexAirClearUnloadOrders(v, { unloadOrders = true })) return;
    }
  }
  if (AIVehicle.IsStoppedInDepot(v)) AIVehicle.StartStopVehicle(v);
}

// Apres le transfert des flottes et des ventes, y compris si le numero a
// deja ete repris. Un autre achat peut avoir son propre travail sur une
// autre ligne. La visite voyageurs peut coexister avec le travail courant.
function OpexIdentityTrain(owner, old, v, line = null)
{
  if (!AIVehicle.IsPrimaryVehicle(v)) return;
  if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) return OpexIdentityStopped(owner, old, v);
  local grow = owner._trainGrowthState;
  local pending = grow != null && "pending" in grow ? grow.pending : null;
  local parked = grow != null && "crowdParked" in grow ? grow.crowdParked : null;
  local stopped = AIVehicle.IsStoppedInDepot(v);
  if (!stopped && owner._locoReplacePending == null && pending == null && parked == null) return;
  local held = false;
  foreach (job in [owner._locoReplacePending, pending, parked]) {
    if (job == null) continue;
    if (job.vehicle == old) {
      local target = owner._findLineById(job.lineId);
      if (owner._railLineHasVehicle(target, v) && OpexIdentityMatches(target, v)) job.vehicle = v;
    }
    if ((job.vehicle == v && !("noHold" in job)) || ("newVehicle" in job && job.newVehicle == v)) held = true;
  }
  if (held || !stopped || (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire)) return;
  if (line == null) line = OpexFindPersistedLineForVeh(owner._lines, v);
  if (line == null || OpexLineVehicleType(line) != AIVehicle.VT_RAIL || !("vehicles" in line)
      || ("scrapping" in line && line.scrapping)
      || ("scrapVehicles" in line && line.scrapVehicles != null && OpexWaterContains(line.scrapVehicles, v))
      || !OpexPendingSaleMatches(line, line.vehicles, v, AIVehicle.VT_RAIL)) return;
  // Apres OpexLongGoodsReconcileGrowth, "building" signifie que plusieurs
  // rames apparues au depot peuvent etre le clone dont le numero manque.
  local goods = LONG_GOODS_STATE != null ? LONG_GOODS_STATE.pending : null;
  if (goods != null && (goods.newVehicle == v || (goods.phase == "building" && goods.lineId == line.lineId
      && v != goods.vehicle && AIVehicle.GetLocation(v) == goods.depot && !OpexWaterContains(goods.before, v)))) return;
  // L'ordre temporaire aussi survit au renouvellement. Ne pas s'arreter
  // a nouveau au tour suivant (passage de boucle ou ancienne extension).
  for (local i = AIOrder.GetOrderCount(v) - 1; i >= 0; i--) {
    if (!AIOrder.IsGotoDepotOrder(v, i) || AIOrder.GetOrderFlags(v, i) != AIOrder.OF_STOP_IN_DEPOT) continue;
    local dest = AIOrder.GetOrderDestination(v, i);
    if (OpexLongGoodsIsLoopLine(line) && OpexLongGoodsIsLoopDepot(line, dest))
      AIOrder.SetOrderFlags(v, i, AIOrder.OF_SERVICE_IF_NEEDED);
    else if ("depot" in line && dest == line.depot) AIOrder.RemoveOrder(v, i);
  }
  // Aucun autre pas ne relancera cette rame.
  if (AIVehicle.IsStoppedInDepot(v)) OpexLocoReplaceRestartTrain(line, v, true);
}

function OpexIdentityKey(kind, a, b)
{
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b) || a == b) return null;
  return kind + "/" + min(a,b) + "/" + max(a,b);
}

// Only adopt an unclaimed vehicle when two distinct stations identify one route.
function OpexIdentityRoute(v)
{
  local a = null, b = null;
  local n = AIOrder.GetOrderCount(v);
  for (local i = 0; i < n; i++) {
    if (!AIOrder.IsGotoStationOrder(v, i)) continue;
    local sid = AIStation.GetStationID(AIOrder.GetOrderDestination(v, i));
    if (!AIStation.IsValidStation(sid)) continue;
    if (a == null) a = sid;
    else if (sid != a) {
      if (b != null && b != sid) return null;
      b = sid;
    }
  }
  return b == null ? null : OpexIdentityKey(AIVehicle.GetVehicleType(v), a, b);
}

// Un achat de train coupe par la sauvegarde est termine ou defait par sa propre reprise. Rattache ici, le train neuf,
// ou l'ancien deja remplace, laisserait dans la ligne un numero revendu, que le prochain achat reprendrait.
function OpexIdentityBeingBought(owner, v, partial = false)
{
  local growth = owner._trainGrowthState;
  foreach (p in [owner._locoReplacePending, growth != null ? growth.pending : null]) {
    if (p == null || "coach" in p) continue;
    local swap = "locoSwap" in p && p.locoSwap;
    if (partial) {
      // Un numero de la flotte peut resservir avant le retour du constructeur.
      // Garder le train d'origine et tout ce qui etait deja au depot.
      if (swap || v == p.vehicle || (p.phase != "building" && p.phase != "starting")) continue;
      // Avec les deux ordres, seul le numero rendu par le constructeur fait foi.
      if (p.newVehicle != v && (p.phase != "building" || AIOrder.GetOrderCount(v) >= 2)) continue;
      if (AIVehicle.GetEngineType(v) != p.engine) continue;
    } else if (v == p.vehicle || v == p.newVehicle) return true;
    if (!swap && p.phase == "resume") continue; // achat deja defait : ce train vient d'ailleurs
    // La commande peut avoir abouti avant le retour du numero : arrete au depot de l'achat, absent avant lui.
    if (!swap && "before" in p && p.before != null && AIVehicle.IsStoppedInDepot(v)
        && AIVehicle.GetLocation(v) == p.depot && !OpexWaterContains(p.before, v)) return true;
  }
  return false;
}

// Un train inscrit dans une ligne n'est pas le reste d'un achat interrompu.
function OpexIdentityListed(lines, v)
{
  foreach (line in lines) if (line != null && "vehicles" in line && line.vehicles != null
      && OpexWaterContains(line.vehicles, v)) return true;
  return false;
}

function OpexIdentityRepair(owner, lines)
{
  local routes = {}, claimed = {}, missingMail = {};
  local fields = ["vehicles", "mailPlanes", "scrapVehicles"];
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (typeof line != "table" || !("stationA" in line) || !("stationB" in line)) continue;
    local key = OpexIdentityKey(OpexLineVehicleType(line), AIStation.GetStationID(line.stationA),
        AIStation.GetStationID(line.stationB));
    if (key == null) continue;
    routes.rawset(key, key in routes ? null : line);
    local scrap = "scrapping" in line && line.scrapping;
    for (local k = 0; k < fields.len(); k++) {
      local f = fields[k];
      if (!(f in line) || typeof line[f] != "array") continue;
      local kept = [];
      // The sale queue repeats this line's fleet until each sale succeeds.
      // Deduplicate it separately, without taking another line's vehicles.
      local sales = scrap && f == "scrapVehicles" ? {} : null;
      for (local j = 0; j < line[f].len(); j++) {
        local v = line[f][j];
        if (!AIVehicle.IsValidVehicle(v)) { kept.append(v); continue; }
        if (v in claimed && (sales == null || claimed[v] != line || v in sales)) {
          // On reload the event can be gone. Leave the replacement to
          // route recovery below and keep the refitted aircraft in mail.
          if (f == "mailPlanes" && claimed[v] == line && "cargo" in line
              && "vehicles" in line && typeof line.vehicles == "array"
              && AIVehicle.GetCapacity(v, line.cargo) == 0) {
            foreach (pos, pax in line.vehicles) if (pax == v) {
              line.vehicles.remove(pos);
              if ("vehicle" in line && line.vehicle == v) line.vehicle = -1;
              if ("vehCount" in line) line.vehCount = line.vehicles.len();
              kept.append(v);
              break;
            }
          }
          continue;
        }
        local kind = AIVehicle.GetVehicleType(v);
        if (kind != OpexLineVehicleType(line)) continue;
        // Un wagon libre ne peut jamais etre la tete d'une rame en service.
        if (kind == AIVehicle.VT_RAIL && (!AIVehicle.IsPrimaryVehicle(v)
            || OpexIdentityBeingBought(owner, v, true))) continue;
        if (!OpexIdentityMatches(line, v) && OpexIdentityRoute(v) != null) continue;
        if (sales != null) sales.rawset(v, true);
        claimed.rawset(v, line);
        kept.append(v);
      }
      if (kept.len() != line[f].len()) line[f] = kept;
    }
    if ("vehicle" in line && line.vehicle >= 0) {
      local v = line.vehicle;
      if (!(v in claimed) && AIVehicle.IsValidVehicle(v) && OpexIdentityMatches(line,v)) claimed.rawset(v,line);
      if (!(v in claimed) || claimed[v] != line)
        line.vehicle = !scrap && "vehicles" in line && typeof line.vehicles == "array"
            && line.vehicles.len() > 0 ? line.vehicles[0] : -1;
    }
    if ("airMailAction" in line && line.airMailAction != null && "vehicle" in line.airMailAction) {
      local v = line.airMailAction.vehicle;
      if (v >= 0 && (!(v in claimed) || claimed[v] != line)) {
        if (!AIVehicle.IsValidVehicle(v)) missingMail[line] <- v;
        OpexAirMailActionClear(line);
      }
    }
    // La reallocation relance ce numero sans autre controle au prochain passage.
    if ("busPendingReassignment" in line && line.busPendingReassignment >= 0) {
      local v = line.busPendingReassignment;
      if (!AIVehicle.IsValidVehicle(v) || !OpexIdentityMatches(line, v)) line.busPendingReassignment = -1;
    }
  }
  local retire = owner._vehiclesToRetire;
  local fleet = AIVehicleList();
  for (local v = fleet.Begin(); !fleet.IsEnd(); v = fleet.Next()) {
    if (!AIVehicle.IsPrimaryVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
    if (v in claimed) {
      // A stale disposal may otherwise sell the active aircraft on another route.
      if (retire != null && v in retire && OpexIdentityMatches(claimed[v],v)) {
        local id = retire[v].lineId;
        if ("lineId" in claimed[v] && claimed[v].lineId != id) delete retire[v];
      }
      continue;
    }
    local key = OpexIdentityRoute(v);
    if (key == null || !(key in routes) || routes[key] == null || OpexIdentityBeingBought(owner, v)) continue;
    local line = routes[key];
    if (retire != null && v in retire) {
      local id = retire[v].lineId;
      if (id < 0 || !("lineId" in line) || line.lineId == id) continue;
      delete retire[v];
    }
    local field = "vehicles";
    if ("scrapping" in line && line.scrapping) field = "scrapVehicles";
    else if ("cargo" in line && AIVehicle.GetCapacity(v, line.cargo) <= 0) {
      if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR || !("mailPlanes" in line)) continue;
      field = "mailPlanes";
    }
    // Road fleets are queried by station, not stored as a list.
    if (field == "vehicles" && OpexLineVehicleType(line) == AIVehicle.VT_ROAD && !("vehicles" in line)) {
      if ("vehicle" in line && !AIVehicle.IsValidVehicle(line.vehicle)) line.vehicle = v;
      continue;
    }
    if (!(field in line) || line[field] == null) line.rawset(field, []);
    // Ne pas compter l'avion readopte au hangar comme un accident postal.
    if (field == "mailPlanes" && line in missingMail && AIVehicle.IsStoppedInDepot(v))
      OpexAirMailRemove(line.mailPlanes, missingMail[line]);
    line[field].append(v);
    if (owner._unprofitableStreaks != null && v in owner._unprofitableStreaks)
      delete owner._unprofitableStreaks[v];
    if (field == "vehicles") {
      if (!("vehicle" in line) || !AIVehicle.IsValidVehicle(line.vehicle)) line.rawset("vehicle",v);
      if ("vehCount" in line) line.vehCount = line.vehicles.len();
    }
    if (DECISION_LOG) OpexDecide("VEHICLE_ID_REPAIRED", "vehicle=" + v + " line=" + line.lineId);
  }
}

function OpexReconcileAfterLoadIdentified()
{
  // Le retrait d'un ancien avion est purge lors de la reprise. Seule sa
  // ligne peut avoir readopte un remplacant sans travail au hangar.
  local lost = {};
  if (this._vehiclesToRetire != null) foreach (v, ticket in this._vehiclesToRetire) {
    if (AIVehicle.IsValidVehicle(v)) continue;
    lost[ticket.lineId] <- true;
  }
  if (typeof this._pendingLines == "array") OpexIdentityRepair(this, this._pendingLines);
  this._reconcileAfterLoadBeforeIdentified();
  // Les evenements ne sont pas sauvegardes. Attendre la reprise des travaux.
  local fleet = AIVehicleList();
  for (local v = fleet.Begin(); !fleet.IsEnd(); v = fleet.Next()) {
    if (AIVehicle.IsPrimaryVehicle(v) && AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL)
      OpexIdentityStopped(this, null, v, lost);
  }
  ::OPEX_ROAD_SALES = [];
  foreach (line in this._lines) {
    if ("truckSaleLimit" in line) {
      // Une sauvegarde peut aussi preceder l'envoi ou suivre son refus.
      local v = line.truckPendingSale;
      OpexSaveProjectionDrop(this, line);
      if (v >= 0 && !line.scrapping && AIVehicle.IsValidVehicle(v)
          && (AIVehicle.IsStoppedInDepot(v) || AIOrder.IsGotoDepotOrder(v, AIOrder.ORDER_CURRENT))
          && OpexPendingSaleMatches(line, OpexLineVehicleIds(line, AIStation.GetStationID(line.stationA)),
              v, AIVehicle.VT_ROAD)) line.truckFleetLimit = line.truckSaleLimit;
      delete line.truckSaleLimit;
    }
    if ((("citySellPending" in line && line.citySellPending >= 0)
        || ("truckPendingSale" in line && line.truckPendingSale >= 0)) && !line.scrapping)
      OPEX_ROAD_SALES.append(line);
    if (OpexLineVehicleType(line) != AIVehicle.VT_RAIL || !("vehicles" in line) || line.vehicles == null) continue;
    foreach (v in line.vehicles)
      if (AIVehicle.IsStoppedInDepot(v)) OpexIdentityTrain(this, null, v, line);
  }
}

function OpexOnVehicleCrashedIdentified(event)
{
  local e = AIEventVehicleCrashed.Convert(event);
  if (e != null && AIVehicle.IsValidVehicle(e.GetVehicleID())
      && AIVehicle.GetState(e.GetVehicleID()) != AIVehicle.VS_CRASHED) return;
  return this._onVehicleCrashedBeforeIdentified(event);
}

// A missing order is normal during withdrawal. Reject positive evidence
// of another service, not an already dismantled route.
function OpexIdentityForeign(line, v)
{
  if (OpexLineVehicleType(line) != AIVehicle.GetVehicleType(v)) return true;
  return !OpexIdentityMatches(line,v) && OpexIdentityRoute(v) != null;
}

function OpexOnVehicleLostIdentified(event)
{
  local e = AIEventVehicleLost.Convert(event);
  if (e != null && AIVehicle.IsValidVehicle(e.GetVehicleID())) {
    local v = e.GetVehicleID();
    local line = OpexFindPersistedLineForVeh(this._lines, v);
    if (line != null && OpexIdentityForeign(line,v)) return;
  }
  return this._onVehicleLostBeforeIdentified(event);
}

OpexAI._identityForeign <- OpexIdentityForeign;
OpexAI._onVehicleLostBeforeIdentified <- OpexAI._onVehicleLost;
OpexAI._onVehicleLost <- OpexOnVehicleLostIdentified;
OpexAI._identityBaseEvent <- OpexAI._onVehicleAutoreplaced;
OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedIdentified;
OpexAI._reconcileAfterLoadBeforeIdentified <- OpexAI._reconcileAfterLoad;
OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadIdentified;
OpexAI._onVehicleCrashedBeforeIdentified <- OpexAI._onVehicleCrashed;
OpexAI._onVehicleCrashed <- OpexOnVehicleCrashedIdentified;
