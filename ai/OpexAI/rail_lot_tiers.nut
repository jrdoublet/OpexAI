// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// One history slot per actual slice (rail_next can split a tier).
// Keep its opening ranks, never its scan counters, queue or catchment cache.
function OpexLotRememberTier(scope, unit)
{
  OpexLotRemember(scope, unit);
  if ("lotReplay" in unit) return;
  local row = scope.history.top();
  row.template <- { kind = unit.kind, cargo = unit.cargo, low = unit.low, high = unit.high,
      tier = unit.tier, rankLow = unit.rankLow, rankHigh = unit.rankHigh,
      examined = 0, inBand = 0, evaluated = 0, produced = 0, reopened = 0 };
  row.towns <- unit.paxTierTowns;
  row.old <- unit.paxTierOld;
}

// As in the tier scan, at least one endpoint belongs to this slice.
// Relax distance and take independent production maxima for the two cargos.
function OpexLotTierSupply(row, cargo, pax)
{
  local rate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
  local peak = 0;
  local second = 0;
  local best = null;
  foreach (i, town in row.towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local value = OpexHubProduction(town, cargo, null, false, rate, pax);
    if (!row.old[i] && (best == null || value > best)) best = value;
    if (value > peak) {
      second = peak;
      peak = value;
    } else if (value > second) second = value;
  }
  if (best == null || row.towns.len() < 2) return 0;
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  return ((best + (best == peak ? second : peak)) * part) / 100;
}

// Use the freight relaxation, with loads in both directions. Mail shares
// passenger traction and contributes no second engine running cost.
function OpexLotTierCeiling(row, cat, mail, supply, distances)
{
  local result = { pax = 0, mail = 0, ops = row.ops };
  local cargo = row.cargo;
  if (cat.locoByCargoWagons == null || !(cargo in cat.locoByCargoWagons)
      || !(cargo in cat.wagonByCargo)) return result;
  local byDistance = (RAIL_ENGINE_VALUE & 8) && cat.locoByCargoWagonsDist != null
      && cargo in cat.locoByCargoWagonsDist;
  foreach (kind in ["pax", "mail"]) {
    local id = kind == "pax" ? cargo : mail;
    if (supply[kind] <= 0 || !(id in cat.wagonByCargo)) continue;
    local last = null;
    local profile = null;
    foreach (d in distances) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local choices = byDistance ? OpexRailEconomicTableFor(cat.locoByCargoWagonsDist[cargo], d)
          : cat.locoByCargoWagons[cargo];
      if (choices != last) {
        local build = OpexLotProfile(cat, id, choices, supply[kind]);
        while (build.getstatus() != "dead") {
          profile = resume build;
          if (build.getstatus() != "dead") yield null;
        }
        if (kind == "mail") profile.running = 0;
        last = choices;
      }
      local value = OpexLotCeiling(id, d, profile, true);
      if (value > result[kind]) result[kind] = value;
    }
  }
  return result;
}

// Enumerate pairs only if cheaper than visiting the whole distance range.
function OpexLotTierDistances(row)
{
  local n = row.towns.len();
  local ds = [];
  if (n * (n - 1) / 2 <= row.high - row.low + 1) {
    foreach (i, town in row.towns) for (local j = 0; j < i; j++) {
      if (row.old[i] && row.old[j]) continue;
      local d = AIMap.DistanceManhattan(town.tile, row.towns[j].tile);
      if (d > 0 && d >= row.low && d <= row.high) ds.append(d);
    }
  } else {
    for (local d = row.low; d <= row.high; d++) if (d > 0) ds.append(d);
  }
  return ds;
}

function OpexLotCompareTiers(old, fresh, rows)
{
  local freight = [];
  local kept = [];
  foreach (row in rows) {
    if (!("template" in row)) {
      freight.append(row);
      continue;
    }
    if (row.ops <= 0) continue;
    local mail = RAIL_PAX_WITH_MAIL ? old.mailCargo : -1;
    local supply = { pax = 0, mail = 0 };
    foreach (kind in ["pax", "mail"]) {
      local cargo = kind == "pax" ? row.cargo : mail;
      if (cargo < 0) continue;
      local read = OpexLotTierSupply(row, cargo, kind == "pax");
      while (read.getstatus() != "dead") {
        supply[kind] = resume read;
        if (read.getstatus() != "dead") yield null;
      }
    }
    local distances = OpexLotTierDistances(row);
    local peaks = [];
    foreach (cat in [row.previous, fresh]) {
      local read = OpexLotTierCeiling(row, cat, mail, supply, distances);
      local value = null;
      while (read.getstatus() != "dead") {
        value = resume read;
        if (read.getstatus() != "dead") yield null;
      }
      peaks.append(value);
    }
    local gain = 0;
    foreach (kind in ["pax", "mail"]) {
      local delta = peaks[1][kind] - peaks[0][kind];
      if (delta > 0) gain += delta;
    }
    if (gain <= 0) continue;
    row.gain <- gain;
    kept.append(row);
  }
  local compare = OpexLotCompareFreight(old, fresh, freight);
  while (compare.getstatus() != "dead") {
    resume compare;
    if (compare.getstatus() != "dead") yield null;
  }
  foreach (row in freight) kept.append(row);
  foreach (row in kept) row.order <- row.slot;
  kept.sort(OpexLotOrder);
  rows.clear();
  foreach (row in kept) rows.append(row);
}

// A pair is owned by the slice of its larger endpoint rank. Do not touch
// distant pairs, other slices, subsidies or a non-rail alternative.
function OpexLotRevisitMatchByTier(p, unit)
{
  if ("held" in unit) return p != null && p.mode == "rail" && p.kind == "pax"
      && !OpexProjectIsPersistentSpecial(p) && OpexProjectKeyFor(p) in unit.held;
  if (!("tier" in unit)) return OpexLotRevisitMatchBeforeByTier(p, unit);
  if (p == null || p.mode != "rail" || p.kind != "pax" || p.cargo != unit.cargo
      || OpexProjectIsPersistentSpecial(p) || p.distance < unit.low || p.distance > unit.high) return false;
  local old = unit.previousRanks;
  return p.src in old && p.dst in old && !(old[p.src] && old[p.dst]);
}

function OpexLotRevisitPublishByTier(owner, s, generated, unit, candidates, stats)
{
  if ("tier" in unit && !("held" in unit)) {
    local old = {};
    foreach (i, town in unit.paxTierTowns) old.rawset(town.tile, unit.paxTierOld[i]);
    unit.previousRanks <- old;
    local taken = OpexRailPaxTierLineTowns(owner._lines);
    local free = [];
    foreach (c in candidates) {
      if (c.src in taken || c.dst in taken || "joinEnd" in c) continue;
      if (owner._abandonedPairs != null && OpexAbandonedPairKey(c) in owner._abandonedPairs) continue;
      free.append(c);
    }
    candidates = free;
  }
  OpexLotRevisitPublishBeforeByTier(owner, s, generated, unit, candidates, stats);
  if ("previousRanks" in unit) delete unit.previousRanks;
}

// Reprice the live rail alternatives before the next scan (which may be
// freight). Like the reserve, scan just the two towns, with today's supply.
// The ordinary replacement path updates the pending merge too. No extra
// publication, admission, queue advance or new order for a running search.
function OpexLotHeldPrices(owner, s)
{
  local cat = s.railScanCatalog;
  local groups = owner._projects.candidateGroups;
  local held = {};
  local pairs = [];
  foreach (key, group in groups) {
    foreach (p in (typeof group == "array" ? group : [group])) {
      if (p == null || p.mode != "rail" || p.kind != "pax" || OpexProjectIsPersistentSpecial(p)) continue;
      held.rawset(key, true);
      pairs.append(p);
      break;
    }
  }
  if (!pairs.len()) return;
  local towns = {};
  foreach (town in cat.towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    towns.rawset(town.tile, town);
  }
  local unit = { held = held, low = cat.bounds.railMin, high = cat.bounds.railMax,
      examined = 0, inBand = 0, evaluated = 0, produced = 0, reopened = 0, paxTierOld = [false, false],
      paxTierContext = OpexHubContext(null) };
  local stats = OpexRailCandidateStats();
  local speeds = {};
  local found = [];
  local taken = OpexRailPaxTierLineTowns(owner._lines);
  foreach (p in pairs) {
    if (!(p.src in towns) || !(p.dst in towns) || p.src in taken || p.dst in taken) continue;
    unit.paxTierTowns <- [towns[p.src], towns[p.dst]];
    local scan = OpexHubScanTier(cat, owner._lines, found, stats, owner._abandonedPairs,
        null, null, speeds, PAX_BAND_ALL, null, -1, null, unit);
    while (scan.getstatus() != "dead") {
      resume scan;
      if (scan.getstatus() != "dead") yield null;
    }
  }
  taken = OpexRailPaxTierLineTowns(owner._lines);
  local free = [];
  foreach (c in found) if (!(c.src in taken) && !(c.dst in taken) && !("joinEnd" in c)) free.append(c);
  OpexLotRevisitPublishBeforeByTier(owner, s, s.lotTierBatch, unit, free, stats);
}

::OpexLotCompareFreight <- OpexLotCompare;
::OpexLotCompare = OpexLotCompareTiers;
::OpexLotRevisitMatchBeforeByTier <- OpexLotRevisitMatch;
::OpexLotRevisitMatch = OpexLotRevisitMatchByTier;
::OpexLotRevisitPublishBeforeByTier <- OpexLotRevisitPublish;
::OpexLotRevisitPublish = OpexLotRevisitPublishByTier;
