// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Charge uniquement dans Start sous DECISION_LOG. Les compteurs suivent le curseur,
// y compris ses reveils. Les stocks sont des sommes de releves, jamais des uniques.
if (!("OpexLoggedOpen" in this)) {
  ::OpexLoggedOpen <- OpexScanOpen;
  ::OpexScanOpen = function(ctx, scan, airport) {
    OpexLoggedOpen(ctx, scan, airport);
    if ("target" in scan) return;
    if (!("loss" in scan)) scan.loss <- {
      towns = { snapshots = 0, outside = 0, small = 0, refused = 0, owned = 0, eligible = 0 },
      hubs = { seen = 0, full = 0, blocked = 0, free = 0, reserved = 0, open = 0 },
      sites = { level = 0, served = 0, slots = 0, exhausted = 0, cached = 0, missing = 0, stale = 0 },
      pairs = { taken = 0, refused = 0, seats = 0, distance = 0, unmatched = 0 },
      verdict = {}
    };
    local t = scan.loss.towns;
    t.snapshots++;
    t.outside += ctx.towns.len() - ctx.limit;
    local ours = OpexAirServedMemo().towns;
    for (local i = 0; i < ctx.limit; i++) {
      local town = ctx.towns[i];
      if (town.pop < OPEX_AIRPORT_MIN_TOWN_POP) t.small++;
      else if (("t" + town.id) in scan.refused) t.refused++;
      else if ((town.id in ours) && !(town.id in ctx.topSlotTownIds)) t.owned++;
      else t.eligible++;
    }
    local h = scan.loss.hubs;
    local room = scan.work.townsLeft;
    foreach (hub in ctx.hubs) {
      h.seen++;
      if (hub.hubRouteLimitReached && hub.routes == 0) { h.blocked++; continue; }
      local left = OpexAirAirportMaxRoutes(AIAirport.GetAirportType(hub.anchor)) - hub.routes;
      if (left <= 0) h.full++;
      else { h.free += left; room += left; }
    }
    foreach (end in scan.work.open) { room -= end.room; h.open += end.room; }
    h.reserved += room;
  };

  ::OpexLoggedReady <- OpexScanReady;
  ::OpexScanReady = function(ctx, scan, at, airport, plane) {
    if (!("loss" in scan)) return OpexLoggedReady(ctx, scan, at, airport, plane);
    local n = scan.work.open.len();
    local end = scan.work.open[at];
    local searched = scan.searched;
    local key = end.town.id + "_" + airport.type;
    local cached = AIR_SITE_CACHE_ENABLED && (key in AIR_SITE_CACHE) && AIR_SITE_CACHE[key] == null;
    local result = OpexLoggedReady(ctx, scan, at, airport, plane);
    if (scan.work.open.len() < n) {
      local s = scan.loss.sites;
      if (end.site != null) s.stale++;
      else if (scan.searched == searched) {
        if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(end.town, null, -1, ctx.catalog)) s.level++;
        else s.served++;
      } else if (((key + "_-1") in OPEX_AIR_SLOT_WAIT_TOWNS)
          || ((key + "_" + end.town.id) in OPEX_AIR_SLOT_WAIT_TOWNS)) s.slots++;
      else if (cached) s.cached++;
      else if (scan.work.probes.left <= 0) s.exhausted++;
      else s.missing++;
    }
    return result;
  };

  // Seul le prefixe effectivement saute est classe. Le partenaire reste celui du code normal.
  ::OpexLoggedPartner <- OpexScanPartner;
  ::OpexScanPartner = function(ctx, scan) {
    local at = OpexLoggedPartner(ctx, scan);
    if (!("loss" in scan)) return at;
    local p = scan.loss.pairs;
    local open = scan.work.open;
    local a = open[0];
    if (at < 0) p.unmatched++;
    for (local k = 1; k < (at < 0 ? open.len() : at); k++) {
      local b = open[k];
      local key = OpexAirPairKey(a, b);
      if (key in scan.work.taken) p.taken++;
      else if (key in scan.refused) p.refused++;
      else if ((AIR_SCAN_FIX & 16) && a.hub && b.hub && OpexScanFull(a.site.stationId, b.site.stationId)) p.seats++;
      else p.distance++;
    }
    return at;
  };

  // Reutiliser le verdict des trois bras. La derniere paire est la vraie
  // (l'arm newpair commence par un doublon synthetique de distance nulle).
  ::OpexLoggedJudge <- OpexScanJudge;
  ::OpexLoggedSlot <- OpexLogAirSlotProbe;
  ::OPEX_SCAN_TRACE <- null;
  ::OpexLogAirSlotProbe = function(tag, fields) {
    local trace = OPEX_SCAN_TRACE;
    if (trace != null && tag == "C78_AIRPAIR") {
      local marker = " outcome=";
      local start = fields.find(marker);
      if (start != null) {
        start += marker.len();
        trace.reason = fields.slice(start, fields.find(" ", start));
      }
      if (!trace.forward) return;
    }
    OpexLoggedSlot(tag, fields);
  };
  ::OpexScanJudge = function(ctx, scan, combo, airport, plane, a, b) {
    if (!("loss" in scan)) return OpexLoggedJudge(ctx, scan, combo, airport, plane, a, b);
    local trace = { forward = ctx.logAirSiteScan, reason = "unknown" };
    OPEX_SCAN_TRACE = trace;
    ctx.logAirSiteScan = true;
    local ok;
    try {
      ok = OpexLoggedJudge(ctx, scan, combo, airport, plane, a, b);
    } catch (error) {
      ctx.logAirSiteScan = trace.forward;
      OPEX_SCAN_TRACE = null;
      throw error;
    }
    ctx.logAirSiteScan = trace.forward;
    OPEX_SCAN_TRACE = null;
    local reason = ok ? "plan" : trace.reason;
    if (!ok && reason == "economics_unavailable" && (AIR_SCAN_FIX & 16)
        && a.hub && b.hub && OpexScanFull(a.site.stationId, b.site.stationId)) reason = "seats";
    local v = scan.loss.verdict;
    v.rawset(reason, (reason in v ? v[reason] : 0) + 1);
    return ok;
  };
}
