// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// A through stop has no stub and a centre has no road to lay. Consecutive
// calls then ask the same question. A command or a VM pause ends the tick.
function OpexOpeningCanSpend(owner, engine, quote, completing = false, score = null)
{
  local tick = AIController.GetTick();
  if (this.paidTick == tick && this.paidQuote == quote
      && this.paidEngine == engine && this.paidScore == score
      && this.paidCompletion == completing) return true;
  if (!::OpexCityFeederCanSpend(owner, engine, quote, completing, score)) return false;
  this.paidTick = tick;
  this.paidQuote = quote;
  this.paidEngine = engine;
  this.paidScore = score;
  this.paidCompletion = completing;
  return true;
}

::OpexBeforeOpeningSource <- OpexAirportFeederTryNewSource;
function OpexOpeningSource(owner, year, suppliedPlan = null)
{
  if (DECISION_LOG || suppliedPlan == null || !("centre" in suppliedPlan)
      || !suppliedPlan.centre || !OPEX_CITY_FEEDER_CENTRE.spending)
    return OpexBeforeOpeningSource(owner, year, suppliedPlan);
  // One transaction, one owner. No reference survives the return.
  local scope = { run = OpexBeforeOpeningSource, OpexCityFeederCanSpend = OpexOpeningCanSpend,
      paidTick = null, paidQuote = null, paidEngine = null, paidScore = null, paidCompletion = null };
  return scope.run(owner, year, suppliedPlan);
}
::OpexAirportFeederTryNewSource = OpexOpeningSource;

// Keep the exact branch order and all test commands of OpexCityFeederFindDepot.
// Index neighbours directly. Reject row wraps, including on freeform edges.
function OpexOpeningDepot(edges, stopA, stopB, roadType,
                                excludedSites = null, excludedFronts = null)
{
  AIRoad.SetCurrentRoadType(roadType);
  local queue = [stopA.front];
  local seen = {};
  seen.rawset(stopA.front, true);
  local connected = [];
  local tail = stopA.front;
  foreach (edge in edges) {
    if (edge.from != tail || !AIRoad.HasRoadType(edge.from, roadType)
        || !AIRoad.HasRoadType(edge.to, roadType)
        || !AIRoad.AreRoadTilesConnected(edge.from, edge.to)
        || !AIRoad.AreRoadTilesConnected(edge.to, edge.from)) return null;
    connected.append(edge);
    tail = edge.to;
    if (!(tail in seen)) {
      seen.rawset(tail, true);
      queue.append(tail);
    }
  }
  if (tail != stopB.front) return null;
  local head = 0;
  local searchLimit = queue.len() + OPEX_AIRPORT_FEEDER_MAX_BFS;
  local width = AIMap.GetMapSizeX();
  local size = width * AIMap.GetMapSizeY();
  local dirs = [1, -1, width, -width];
  local road = AIRoad;
  while (head < queue.len() && head < searchLimit) {
    local cur = queue[head++];
    local col = cur % width;
    foreach (d in dirs) {
      local next = cur + d;
      if (next in seen || next < 0 || next >= size
          || (d == 1 && col == width - 1) || (d == -1 && col == 0)) continue;
      if (!road.IsRoadTile(next) || !road.HasRoadType(next, roadType)) continue;
      if (!road.AreRoadTilesConnected(cur, next)
          || !road.AreRoadTilesConnected(next, cur)) continue;
      seen.rawset(next, true);
      queue.append(next);
      connected.append({from = cur, to = next});
    }
  }
  local rejected = excludedSites == null ? {} : clone excludedSites;
  while (true) {
    local site = OpexRoadFindDepot(connected, stopA, stopB, true,
        rejected, excludedFronts);
    if (site == null) return null;
    if (AITile.IsBuildable(site.tile) && !AIRoad.IsRoadTile(site.tile)
        && AIRoad.HasRoadType(site.front, roadType)) return site;
    rejected.rawset(site.tile, true);
  }
}
::OpexCityFeederFindDepot = OpexOpeningDepot;
