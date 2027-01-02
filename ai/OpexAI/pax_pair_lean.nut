// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Same dated, private snapshot as OpexAsyncCatchmentRefreshCover. No station
// survives into another snapshot. In particular do not reuse a rectangle
// by station ID: a platform can disappear without changing the line count.
OpexAsyncCatchmentRefreshCoverPreCached <- OpexAsyncCatchmentRefreshCover;
function OpexAsyncCatchmentRefreshCoverCached(box, context)
{
  if (OpexAsyncCatchmentCoverage != OpexRailPaxTierCoverageCached || OpexAsyncCatchmentMarkRect != OpexRailPaxTierMarkRect)
    return OpexAsyncCatchmentRefreshCoverPreCached(box, context);
  return OpexPairStations(box, context);
}

function OpexPairStations(box, context)
{
  local cover = context.cover;
  local ym = AIDate.GetYear(context.now) * 12 + AIDate.GetMonth(context.now) - 1;
  if (cover.ownMonth == ym) { box.value = cover; return; }
  cover.ownMonth = ym;
  if (DECISION_LOG && context.diagnostics != null) context.diagnostics.coverRebuilds++;
  cover.cache = {};
  cover.own = {};
  if (cover.advQuarter != ym / 3) {
    cover.advQuarter = ym / 3;
    cover.adv = {};
  }
  local pax = OpexCatchmentFindCargo(AICargo.CC_PASSENGERS);
  local mail = OpexCatchmentFindCargo(AICargo.CC_MAIL);
  local types = [AIStation.STATION_TRAIN, AIStation.STATION_AIRPORT, AIStation.STATION_BUS_STOP,
                 AIStation.STATION_TRUCK_STOP, AIStation.STATION_DOCK];
  local width = AIMap.GetMapSizeX();
  local size = width * AIMap.GetMapSizeY();
  foreach (st, sv in AIStationList(AIStation.STATION_ANY)) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
      yield null;
      if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
    }
    local ratings = [0, 0];
    if (pax != null && AIStation.HasCargoRating(st, pax)) ratings[0] = AIStation.GetCargoRating(st, pax);
    if (mail != null && AIStation.HasCargoRating(st, mail)) ratings[1] = AIStation.GetCargoRating(st, mail);
    foreach (type in types) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
        yield null;
        if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
      }
      if (!AIStation.HasStationType(st, type)) continue;
      local left = width;
      local first = size;
      local right = -1;
      local last = -1;
      local radius = 0;
      local work = 0;
      // TileIndex = y * width + x. Min and max preserve the row even
      // for sparse stations. Check the budget every 32 tiles as in the coverage scan.
      foreach (tile, tv in AITileList_StationType(st, type)) {
        if (work++ % 32 == 0 && OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) {
          yield null;
          if (DECISION_LOG) OpexAsyncRegenLogWhere("OpexAsyncCatchmentRefreshCover", "pax:CatchmentRefreshCover", -1);
        }
        local x = tile % width;
        if (x < left) left = x;
        if (x > right) right = x;
        if (tile < first) first = tile;
        if (tile > last) last = tile;
        if (radius == 0) radius = OpexCatchmentStationRadius(tile);
      }
      if (last < 0) continue;
      local child = OpexRailPaxTierMarkRect(box, context, cover.own, left - radius,
          first / width - radius, right + radius, last / width + radius, ratings);
      resume child; // The own-station branch always returns without yielding.
    }
  }
  box.value = cover;
}

// A rectangle is stored by reference in every cell it touches. Replaying
// the same intersection only repeats max(pax) and max(mail). Keep its
// first visit, including when several DIFFERENT rectangles overlap.
function OpexRailPaxTierCoverageCached(generatorResult, catchmentWork, center, cargo, radius)
{
  local cover = catchmentWork.cover;
  local box = { value = null };
  local child = null;
  if ("rects" in cover) {
    // La date du contexte est fixe : ce qu'il a lu vaut jusqu'a sa fin.
    local key = center + "|" + cargo + "|" + radius;
    if (key in cover.cache) { generatorResult.value = cover.cache[key]; return; }
  } else {
    child = OpexAsyncCatchmentRefreshCover(box, catchmentWork);
    while (child.getstatus() != "dead") {
      resume child;
      if (child.getstatus() != "dead") yield null;
    }
  }
  local full = cover.own;
  if ("rects" in cover) {
    local near = center + "|" + radius;
    if (!(near in cover.near)) {
      local own = {};
      local seen = {};
      local side = cover.side;
      local left = AIMap.GetTileX(center) - radius;
      local top = AIMap.GetTileY(center) - radius;
      local right = left + 2 * radius;
      local bottom = top + 2 * radius;
      for (local x = left / side; x <= right / side; x++) {
        for (local y = top / side; y <= bottom / side; y++) {
          local cell = x * 4096 + y;
          if (!(cell in cover.rects)) continue;
          foreach (r in cover.rects[cell]) {
            if (r[0] > right || r[2] < left || r[1] > bottom || r[3] < top) continue;
            if (r in seen) continue;
            seen.rawset(r, true);
            child = OpexAsyncCatchmentMarkRectBeforeTiers(box, catchmentWork, own, r[0] > left ? r[0] : left,
                r[1] > top ? r[1] : top, r[2] < right ? r[2] : right, r[3] < bottom ? r[3] : bottom, r[4]);
            while (child.getstatus() != "dead") {
              resume child;
              if (child.getstatus() != "dead") yield null;
            }
          }
        }
      }
      cover.near.rawset(near, own);
    }
    cover.own = cover.near[near];
  }
  // Le contexte n'a qu'un lecteur : la table de la ville y tient lieu de la table entiere.
  child = OpexAsyncCatchmentCoverageBeforeTiers(generatorResult, catchmentWork, center, cargo, radius);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  cover.own = full;
}

::OpexRailPaxTierCoverage = OpexRailPaxTierCoverageCached;
::OpexAsyncCatchmentRefreshCover = OpexAsyncCatchmentRefreshCoverCached;

// Installed before project_update_lean. Its fallback receives the revenue
// observations. Use its ordered partition with a private receiver, never
// the cost trees. Annual publication and Load replace the observation
// arrays, even when the number of mature lines has stayed the same.
if ("OpexRailPoolEstimateBandFactor" in this) {
  OpexRailPoolEstimateBandFactorPreCached <- OpexRailPoolEstimateBandFactor;
  OpexPairRevenue <- { PROJECT_CAPITAL_BANDS = { freight = null, pax = null },
      RAIL_POOL_ESTIMATE_CAPITAL = { freight = { obs = null }, pax = { obs = null } } };

  function OpexRailPoolEstimateBandFactorCached(distance, obs, prior)
  {
    if (!obs.len() || !PROJECT_UPDATE_LEAN || !(RAIL_ESTIM_VIVIER & 8) ||
        (obs != RAIL_POOL_ESTIMATE_OBS && obs != RAIL_POOL_ESTIMATE_FREIGHT.obs))
      return OpexRailPoolEstimateBandFactorPreCached(distance, obs, prior);
    local groups = OpexPairRevenue.RAIL_POOL_ESTIMATE_CAPITAL;
    groups.pax.obs = RAIL_POOL_ESTIMATE_OBS;
    groups.freight.obs = RAIL_POOL_ESTIMATE_FREIGHT.obs;
    if (!("factor" in OpexPairRevenue)) OpexPairRevenue.factor <- OpexProjectCapitalFactor;
    return OpexPairRevenue.factor(distance, obs, prior);
  }
  ::OpexRailPoolEstimateBandFactor = OpexRailPoolEstimateBandFactorCached;
}
