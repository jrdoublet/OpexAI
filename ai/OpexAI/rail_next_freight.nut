// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Balayage ferroviaire ordinaire, un seul cargo. Le premier passage leanPlan indexe aussi les
 * bandes suivantes : ne jamais le supprimer, meme s'il est vide lui-meme.
 * La plus courte distance donne le premier seuil. Aux distances suivantes
 * le tarif n'est pas forcement monotone (NewGRF) : les verifier toutes,
 * sans parcourir le produit cartesien des industries. */
function OpexNextSkipFreight(s, unit)
{
  if (unit.kind != "freight" || "leanPlan" in unit) return false;
  local cat = s.railScanCatalog;
  local cargo = unit.cargo;
  if (!(cargo in cat.producers) || !(cargo in cat.wagonByCargo)
      || cat.locoByCargoWagons == null || !(cargo in cat.locoByCargoWagons)) return false;
  // Ne pas calculer plus de distances que le balayage direct n'a de paires.
  local count = 0;
  if ("leanWindow" in unit) {
    foreach (row in unit.leanWindow.sinks) count += row.len();
    foreach (row in unit.leanWindow.towns) count += row.len();
  } else {
    if (cargo in cat.acceptors) count += cat.acceptors[cargo].len();
    if (cargo in cat.townAcceptors) count += cat.townAcceptors[cargo].len();
    count *= cat.producers[cargo].len();
  }
  if (!count) return true;
  if (count < unit.high - unit.low + 1) return false;
  local wagon = cat.wagonByCargo[cargo];
  if (wagon.capacity <= 0 || wagon.price < 0 || cat.costStation < 0
      || cat.costTrackPerTile < 0 || INFRA_AMORT_PCT < 0 || RAIL_TERRAIN_FACTOR < 0) return false;
  local month = OpexLongGoodsCurrentMonth();
  local best = 0;
  foreach (si in cat.producers[cargo]) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null;
      if (month != OpexLongGoodsCurrentMonth()) return false;
    }
    local production = AIIndustry.GetLastMonthProduction(cat.industries[si].id, cargo);
    if (production > best) best = production;
  }
  // La concurrence ne peut qu'abaisser la production. Le chargement complet
  // peut ramener l'absence a zero, donc utiliser la meilleure note possible.
  local offered = (best * OpexStationRatingForHeadway(0) / 100.0).tointeger();
  local trains = OpexEstimRailPhysicalTrainCap();
  local dwell = OpexRailStationDwellDays(wagon);
  local cruise = {};
  local choices = cat.locoByCargoWagons[cargo];
  local byDistance = (RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
      && (cargo in cat.locoByCargoWagonsDist);
  for (local d = unit.low; d <= unit.high && offered > 0; d++) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null;
      if (month != OpexLongGoodsCurrentMonth()) return false;
    }
    if (byDistance) choices = OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], d);
    local iterations = OpexRailIterations(d);
    // Superset des rames de OpexLineEconomics. Compter la capacite
    // maximale mais les frais d'une seule locomotive, sans amortissement.
    for (local n = choices.len(); n > 0; n--) {
      local loco = choices[n - 1];
      if (loco == null) continue;
      if (loco.runningCost < 0 || loco.price < 0) return false;
      local speed = OpexRailEffectiveSpeed(loco, wagon, n, d, null, cruise, false, false, true);
      if (speed < 1) continue;
      local days = d.tofloat() / (0.036 * speed);
      if (days < 1) days = 1;
      local trips = OpexLoadedTripsPerMonth(days + dwell, 2 * days + dwell, false);
      local capacity = (trains * (n * wagon.capacity) * trips).tointeger();
      local carried = offered < capacity ? offered : capacity;
      local fare = OpexCargoIncomeUnit(cargo, d, OpexCeilDiv(days, 1));
      local profit = (12 * carried * fare).tointeger() - loco.runningCost;
      if (profit > 0 && (profit * 1000) / iterations >= RAIL_FREIGHT_MIN_OPCODE_RATIO) return false;
    }
  }
  // Un changement de mois pendant la lecture invalide le maximum des sources.
  return month == OpexLongGoodsCurrentMonth();
}

function OpexNextFreightScan(s, unit, out, stats, scan)
{
  local gate = OpexNextSkipFreight(s, unit);
  while (gate.getstatus() != "dead") {
    local skip = resume gate;
    if (skip) {
      if (DECISION_LOG) OpexDecide("RAIL_FREIGHT_BOUND", "cargo=" + unit.cargo
          + " low=" + unit.low + " high=" + unit.high);
      return;
    }
    if (gate.getstatus() != "dead") yield null;
  }
  local child = scan(s, unit, out, stats);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
}
