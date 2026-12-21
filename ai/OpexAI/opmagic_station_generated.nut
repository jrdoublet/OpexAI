// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Genere par sweeps/opmagic_tasks_generate.py depuis builder_rail.nut.
function OpexStationPlansRing(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                          wantProduction, stats = null, requireDouble = false, exactCargo = false, workMark = null)
{
  if (OPEX_LEVEL_LIMITS && wantProduction) {
    local indId = AIIndustry.GetIndustryID(center);
    if (AIIndustry.IsValidIndustry(indId) && OpexIndustryPrimaryRivalServed(indId, center, coverage)) return [];
  }
  local v307LogMark = DECISION_LOG ? OpexOpsClock() : 0;

  local plans = [];
  local axes = [
    [AIRail.RAILTRACK_NE_SW, AIMap.GetTileIndex(1, 0)],
    [AIRail.RAILTRACK_NW_SE, AIMap.GetTileIndex(0, 1)],
  ];
  for (local r = 0; r <= radius && plans.len() < maxPlans; r++) {
    for (local dx = -r; dx <= r && plans.len() < maxPlans; dx++) {
      // Colonne de bord entiere (y compris r = 0), sinon seulement -r et r.
      local dyStep = (dx == -r || dx == r) ? 1 : 2 * r;
      for (local dy = -r; dy <= r && plans.len() < maxPlans; dy += dyStep) {
        if (exactCargo && workMark != null && OpexOpsMeasureEnd(workMark) >= V233L_SLICE_OPS) return plans;
        local base = center + AIMap.GetTileIndex(dx, dy);
        if (!AIMap.IsValidTile(base)) continue;
        /* PO-02 : base est le premier/dernier quai selon sign, sur les deux axes.
         * Le filtre historique rejette avant stats/cargo/commande/paralleles.
         * Conserver le chemin historique pour une longueur non positive. */
        if (length > 0 &&
            (!AITile.IsBuildable(base) || AITile.GetSlope(base) != AITile.SLOPE_FLAT)) continue;
        foreach (axis in axes) {
          for (local sign = -1; sign <= 1; sign += 2) {
            local step = axis[1];
            local anchor = sign > 0 ? base : base - step * (length - 1);
            local stationExit = sign > 0 ? anchor + step * (length - 1) : anchor;
            local lead = sign > 0 ? stationExit + step : stationExit - step;
            local usable = AIMap.IsValidTile(lead) && AITile.IsBuildable(lead) &&
                AITile.GetSlope(lead) == AITile.SLOPE_FLAT;
            for (local i = 0; i < length && usable; i++) {
              local platformTile = anchor + step * i;
              usable = AIMap.IsValidTile(platformTile) && AITile.IsBuildable(platformTile) &&
                  AITile.GetSlope(platformTile) == AITile.SLOPE_FLAT;
            }
            if (usable) {
              if (stats != null) stats.nClear++;
              local cargoValue = exactCargo
                  ? OpexV233LCargoValue(anchor, step, length, cargo, coverage, wantProduction)
                  : OpexRailPlatformCargoValue(anchor, step, length, cargo, coverage, wantProduction);
              if (wantProduction ? (cargoValue <= 0) : (cargoValue < 8)) continue;
              if (stats != null) stats.nCargo++;
              /* Levier B, Niveau 0 : rejet si le rayon de captage chevauche celui d'une gare rivale */
              if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
                local endTile = anchor + step * (length - 1);
                local x1 = AIMap.GetTileX(anchor), y1 = AIMap.GetTileY(anchor);
                local x2 = AIMap.GetTileX(endTile), y2 = AIMap.GetTileY(endTile);
                local minX = x1 < x2 ? x1 : x2, maxX = x1 > x2 ? x1 : x2;
                local minY = y1 < y2 ? y1 : y2, maxY = y1 > y2 ? y1 : y2;
                if (OpexStationEncroachesRival(minX, minY, maxX, maxY, coverage)) continue;
              }
              /* Le rectangle plat ne prouve pas que la commande respecte le station_spread ou les
               * regles de gare. Ce test est au plus MAX_STATION_PLANS * 2 commandes par tentative
               * (24 avec le plafond deja mesure), tres petit devant les milliers d'iterations A* ;
               * il evite de lancer A* vers un quai que le moteur refuserait apres coup. */
              local stationOk = false;
              {
                local probe = AITestMode();
                stationOk = AIRail.BuildRailStation(anchor, axis[0], 1, length, AIStation.STATION_NEW);
              }
              if (stationOk) {
                local parallels = null;
                if (requireDouble) {
                  parallels = OpexV190FindParallelPlatformPlans({
                    anchor = anchor, direction = axis[0], step = step, length = length,
                    station_exit = stationExit, lead = lead
                  });
                  if (parallels.len() == 0) continue;
                }
                if (stats != null) stats.nCmd++;
                local planObj = { anchor = anchor, station_exit = stationExit, lead = lead,
                                  direction = axis[0], step = step, length = length, cargoValue = cargoValue };
                if (parallels != null && parallels.len() > 0) {
                  planObj.parallels <- parallels;
                  planObj.parallel <- parallels[0];
                }
                plans.push(planObj);
              }
              if (plans.len() >= maxPlans) break;
            }
          }
          if (plans.len() >= maxPlans) break;
        }
      }
    }
  }
  if (DECISION_LOG) {
    local usedOctants = [0, 0, 0, 0, 0, 0, 0, 0];
    foreach (p in plans) {
      local o = OpexV307SiteOctant(AIMap.GetTileX(p.anchor) - AIMap.GetTileX(center),
                                  AIMap.GetTileY(p.anchor) - AIMap.GetTileY(center));
      if (o >= 0) usedOctants[o]++;
    }
    // Une ville peut aussi recevoir des marchandises : le centre seul ne suffit pas.
    local industry = AIIndustry.GetIndustryID(center);
    local freight = AIIndustry.IsValidIndustry(industry)
        || AICargo.GetTownEffect(cargo) != AICargo.TE_PASSENGERS;
    OpexDecide("V307S_PLANS", "mode=" + (freight ? "freight" : "pax")
      + " side=" + (wantProduction ? "A" : "B") + " center=" + center
      + " oct_n=" + OpexV307SiteOctantCount(usedOctants)
      + " plans=" + plans.len() + " ops=" + (OpexOpsClock() - v307LogMark) + " v=0");
  }
  return plans;
}
