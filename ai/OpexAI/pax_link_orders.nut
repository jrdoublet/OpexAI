// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Donnees de Save : ni reference aux lignes, ni flottant. Une observation par sens.
function OpexPaxLinkOrderState()
{
  return { pending = [], hubs = [], shares = [], days = 0, count = 0 };
}

// Load a un budget fixe : controler le format sans parcourir le reseau.
function OpexPaxLinkOrderStateValid(state)
{
  return typeof state == "table" && ("pending" in state) && typeof state.pending == "array"
      && ("hubs" in state) && typeof state.hubs == "array"
      && ("shares" in state) && typeof state.shares == "array"
      && ("days" in state) && typeof state.days == "integer" && state.days >= 0
      && ("count" in state) && typeof state.count == "integer" && state.count >= 0;
}

function OpexPaxLinkDelay(state)
{
  return state.count > 0 ? state.days / state.count : 0;
}

function OpexPaxLinkContinues(cargo, tileA, tileH, tileB, daysAH, daysHB)
{
  if (daysAH <= 0 || daysHB <= 0) return false;
  local ab = AICargo.GetCargoIncome(cargo, AIMap.DistanceManhattan(tileA, tileB), OpexCeilDiv(daysAH + daysHB, 1));
  return ab > AICargo.GetCargoIncome(cargo, AIMap.DistanceManhattan(tileA, tileH), OpexCeilDiv(daysAH, 1))
      && ab > AICargo.GetCargoIncome(cargo, AIMap.DistanceManhattan(tileH, tileB), OpexCeilDiv(daysHB, 1));
}

function OpexPaxLinkRail(line)
{
  return line != null && ("mode" in line) && line.mode == "rail" && ("kind" in line) && line.kind == "pax"
      && ("vehicles" in line) && line.vehicles != null && ("lineId" in line)
      && !(("scrapping" in line) && line.scrapping);
}

function OpexPaxLinkOther(line, station)
{
  local a = OpexLineStationId(line, "A"), b = OpexLineStationId(line, "B");
  return a == station ? b : (b == station ? a : -1);
}

// Une date par direction, y compris pour les lignes sans correspondance.
// En manuel les mois suivants ne mesurent plus l'attente de ce plan.
function OpexPaxLinkObserve(state, row, now)
{
  if (AICargo.GetDistributionType(row.cargo) == AICargo.DT_MANUAL) return true;
  if (AIStation.GetCargoPlannedVia(row.src, row.dst, row.cargo) > 0) {
    state.days += now - row.open;
    state.count++;
    if (DECISION_LOG) OpexDecide("PAX_LINK", "phase=plan a=" + row.a + " h=" + row.h + " b=" + row.b
        + " from=" + row.src + " via=" + row.dst + " open=" + row.open + " days=" + (now - row.open));
    return true;
  }
  return false;
}

// Deux voies livrees d'emblee : le constructeur a pu creer deux listes
// identiques. Ne jamais rediriger un train ayant un autre itineraire.
function OpexPaxLinkShareInitial(line)
{
  if (line.vehicles.len() < 2) return true;
  local first = line.vehicles[0], done = true;
  if (!AIVehicle.IsValidVehicle(first) || AIVehicle.GetVehicleType(first) != AIVehicle.VT_RAIL) return true;
  local shared = AIVehicleList_SharedOrders(first), n = AIOrder.GetOrderCount(first);
  foreach (v in line.vehicles) {
    if (v == first || !AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL
        || shared.HasItem(v) || AIOrder.GetOrderCount(v) != n) continue;
    local same = true;
    for (local i = 0; i < n; i++) {
      if (AIOrder.GetOrderDestination(first, i) != AIOrder.GetOrderDestination(v, i)
          || AIOrder.IsGotoStationOrder(first, i) != AIOrder.IsGotoStationOrder(v, i)) same = false;
    }
    if (same && !AIOrder.ShareOrders(v, first)) done = false;
  }
  return done;
}

// Un meme ordre vaut pour toutes les voitures et toutes les correspondances
// du quai. Si un trajet revient en arriere, le train entrant decharge.
function OpexPaxLinkUnload(hub, side, index, accepted)
{
  local line = index[side.id];
  if (!accepted.HasItem(line.cargo)) return false;
  local cargos = AICargoList();
  for (local c = cargos.Begin(); !cargos.IsEnd(); c = cargos.Next()) {
    if (accepted.HasItem(c)) continue;
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetCapacity(v, c) > 0) return false;
    }
  }
  foreach (next in hub.sides) {
    if (next == side) continue;
    if (!OpexPaxLinkContinues(line.cargo, AIStation.GetLocation(side.other), AIStation.GetLocation(hub.station),
        AIStation.GetLocation(next.other), OpexRailServiceRatingOneWayDays(line),
        OpexRailServiceRatingOneWayDays(index[next.id]))) return true;
  }
  return false;
}

// Seuls le plein et le dechargement de H nous appartiennent. SetOrderFlags
// peut suspendre entre les deux commandes : relire les ordres a chaque visite.
function OpexPaxLinkFlags(line, h, full, unload)
{
  local ok = true;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) continue;
    local n = AIOrder.GetOrderCount(v);
    for (local i = 0; i < n; i++) {
      if (!AIOrder.IsGotoStationOrder(v, i) || AIStation.GetStationID(AIOrder.GetOrderDestination(v, i)) != h) continue;
      local old = AIOrder.GetOrderFlags(v, i);
      if (old == AIOrder.OF_INVALID || (old & (AIOrder.OF_NO_LOAD | AIOrder.OF_NO_UNLOAD | AIOrder.OF_TRANSFER))) continue;
      local flags = old & ~(AIOrder.OF_FULL_LOAD_ANY | AIOrder.OF_UNLOAD);
      if (full) flags = flags | AIOrder.OF_FULL_LOAD_ANY;
      if (unload) flags = flags | AIOrder.OF_UNLOAD;
      if (old != flags && !AIOrder.SetOrderFlags(v, i, flags)) ok = false;
    }
  }
  return ok;
}

function OpexPaxLinkHubReview(hub, index, year)
{
  local live = [];
  foreach (side in hub.sides) {
    if (side.id in index && OpexPaxLinkOther(index[side.id], hub.station) == side.other) live.append(side);
  }
  if (live.len() == 0) return false;
  local alone = live.len() == 1;
  local manual = AICargo.GetDistributionType(index[live[0].id].cargo) == AICargo.DT_MANUAL;
  local refresh = alone || year != hub.year || live.len() != hub.sides.len() || manual != hub.manual;
  hub.sides = live;
  local accepted = refresh ? AICargoList_StationAccepting(hub.station) : null;
  local ok = true;
  local cleared = manual && AIStation.GetCargoPlanned(hub.station, index[live[0].id].cargo) == 0;
  foreach (side in live) {
    local line = index[side.id];
    local previous = side.unload;
    if (refresh || previous) {
      if (accepted == null) accepted = AICargoList_StationAccepting(hub.station);
      side.unload = !alone && !manual && OpexPaxLinkUnload(hub, side, index, accepted);
    }
    local full = manual ? cleared
        : AIStation.GetCargoPlannedFromVia(hub.station, hub.station, side.other, line.cargo) > 0
          && AIStation.GetCargoWaitingVia(hub.station, side.other, line.cargo) > 0;
    if (line.vehicles.len() > 1 && (!("doubleTrack" in line) || !line.doubleTrack)) full = false;
    local done = OpexPaxLinkFlags(line, hub.station, full, side.unload);
    if (!done) ok = false;
    if (DECISION_LOG && (refresh || previous != side.unload || !done || full != side.full)) {
      local peer = alone ? -1 : (side == live[0] ? live[1].other : live[0].other);
      OpexDecide("PAX_LINK", "phase=orders a=" + side.other + " h=" + hub.station + " b=" + peer
          + " line=" + side.id + " manual=" + manual + " unload=" + side.unload + " full=" + full + " ok=" + done);
    }
    if (done) side.full = full;
  }
  hub.year = year;
  hub.manual = manual;
  hub.rawset("restored", cleared && ok);
  return !alone || !ok || !live[0].full;
}

function OpexPaxLinkReview(state, lines)
{
  if (state.pending.len() == 0 && state.hubs.len() == 0 && state.shares.len() == 0) return;
  local index = {}, now = AIDate.GetCurrentDate();
  foreach (line in lines) if (OpexPaxLinkRail(line)) index.rawset(line.lineId, line);
  for (local i = state.pending.len() - 1; i >= 0; i--) {
    local row = state.pending[i];
    if (!(row.id in index) || OpexPaxLinkOther(index[row.id], row.src) != row.dst
        || OpexPaxLinkObserve(state, row, now)) state.pending.remove(i);
  }
  for (local i = state.shares.len() - 1; i >= 0; i--) {
    local id = state.shares[i];
    if (!(id in index) || OpexPaxLinkShareInitial(index[id])) state.shares.remove(i);
  }
  // Garder les autres gares dans Save meme pendant une commande suspendue.
  for (local i = state.hubs.len() - 1; i >= 0; i--) {
    if (!OpexPaxLinkHubReview(state.hubs[i], index, AIDate.GetYear(now))) state.hubs.remove(i);
  }
}

function OpexPaxLinkOpened(state, lines, line, hubStationId)
{
  if (!OpexPaxLinkRail(line)) return;
  local a = OpexLineStationId(line, "A"), b = OpexLineStationId(line, "B");
  if (a < 0 || b < 0 || a == b) return;
  local h = hubStationId, now = AIDate.GetCurrentDate();
  local hub = null, index = {};
  local first = a, last = b;
  if (h == a || h == b) {
    foreach (item in state.hubs) if (item.station == h) hub = item;
    if (hub == null) {
      hub = { station = h, sides = [], year = -1, manual = false };
      state.hubs.append(hub);
    }
    hub.year = -1;
    hub.sides = [];
    foreach (l in lines) {
      if (!OpexPaxLinkRail(l) || l.cargo != line.cargo) continue;
      local other = OpexPaxLinkOther(l, h);
      if (other < 0 || other == h) continue;
      index.rawset(l.lineId, l);
      hub.sides.append({ id = l.lineId, other = other, full = true, unload = false });
      if (l.lineId != line.lineId) first = other;
      else last = other;
    }
  }
  foreach (src in [a, b]) {
    local row = { id = line.lineId, cargo = line.cargo, open = line.buildDate,
        src = src, dst = src == a ? b : a, a = first, h = h, b = last };
    if (!OpexPaxLinkObserve(state, row, now)) state.pending.append(row);
  }
  if (line.vehicles.len() > 1) {
    state.shares.append(line.lineId);
    if (OpexPaxLinkShareInitial(line)) state.shares.pop();
  }
  if (hub != null) OpexPaxLinkHubReview(hub, index, AIDate.GetYear(now));
}
