// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Meme cle et meme division aux bords que dans le marquage de rail_pax_big_map.nut.
// Un carreau commun peut contenir des rectangles hors de la zone lue.
function OpexPaxScanOwnPossible(cover, center, radius)
{
  if (!("rects" in cover)) return cover.own.len() != 0;
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local side = cover.side;
  local left = cx - radius;
  local right = cx + radius;
  local top = cy - radius;
  local bottom = cy + radius;
  for (local x = left / side; x <= right / side; x++) {
    for (local y = top / side; y <= bottom / side; y++) {
      local cell = x * 4096 + y;
      if (!(cell in cover.rects)) continue;
      foreach (r in cover.rects[cell])
        if (r[0] <= right && r[2] >= left && r[1] <= bottom && r[3] >= top) return true;
    }
  }
  return false;
}

// Le contexte a une date fixe. Conserver le pourcentage entier, jamais la
// demande ni sa moyenne. Ne rien publier dans le cache de production commun.
function OpexPaxScanScale(box, context, src, dst, cargo, monthly)
{
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local cover = context.cover;
  if (!("shares" in context) || context.sharesRadius != radius) {
    local refresh = OpexAsyncCatchmentRefreshCover(box, context);
    while (refresh.getstatus() != "dead") {
      resume refresh;
      if (refresh.getstatus() != "dead") yield null;
    }
    context.shares <- {};
    context.sharesRadius <- radius;
  }
  if (!(cargo in context.shares)) context.shares.rawset(cargo, {});
  local shares = context.shares[cargo];
  if (!(src in shares) || !(dst in shares)) foreach (center in [src, dst]) {
    if (center in shares) continue;
    local key = center + "|" + cargo + "|" + radius;
    if (!(key in cover.cache) && !OpexPaxScanOwnPossible(cover, center, radius)) {
      local rivals = OpexAsyncCatchmentRivalsAround(box, context, cover, center, radius);
      while (rivals.getstatus() != "dead") {
        resume rivals;
        if (rivals.getstatus() != "dead") yield null;
      }
      // Sans couverture, free == prod et rn == 35 : 100 meme si prod == 0.
      if (box.value.len() == 0) {
        shares.rawset(center, 100);
        continue;
      }
    }
    local child = OpexAsyncCatchmentEndPct(box, context, center, cargo, radius);
    while (child.getstatus() != "dead") {
      resume child;
      if (child.getstatus() != "dead") yield null;
    }
    shares.rawset(center, box.value);
  }
  local pct = (shares[src] + shares[dst]) / 2;
  box.value = pct >= 100 ? monthly : (monthly * pct) / 100;
}

// Une demande commencee avant le premier palier peut reprendre au milieu du
// marquage d'une gare. Garder son generateur, y compris pour la seconde ville.
OpexPaxScanInitialCoverage <- OpexAsyncCatchmentCoverage;
function OpexAsyncCatchmentScaleDemandByRow(box, context, src, dst, cargo, monthly)
{
  if (OpexAsyncCatchmentCoverage == OpexPaxScanInitialCoverage
      || ESTIMATOR_SCORES_PROBE || CANDIDATE_SLICES_MODE <= 0
      || src == null || dst == null || src < 0 || dst < 0)
    return OpexAsyncCatchmentScaleDemandBeforeByRow(box, context, src, dst, cargo, monthly);
  return OpexPaxScanScale(box, context, src, dst, cargo, monthly);
}

// Le vivier garde la main sur les villes rouvertes.
if ("OpexAsyncCatchmentScaleDemandBeforePool" in this) {
  OpexAsyncCatchmentScaleDemandBeforeByRow <- OpexAsyncCatchmentScaleDemandBeforePool;
  OpexAsyncCatchmentScaleDemandBeforePool = OpexAsyncCatchmentScaleDemandByRow;
} else {
  OpexAsyncCatchmentScaleDemandBeforeByRow <- OpexAsyncCatchmentScaleDemand;
  OpexAsyncCatchmentScaleDemand = OpexAsyncCatchmentScaleDemandByRow;
}
