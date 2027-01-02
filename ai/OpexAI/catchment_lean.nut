// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Les contextes de bande copient cinq champs et partagent own. Y loger
// l'index entier, sans ajouter de champ au contexte ni modifier un instantane
// publie. Une table de tuiles publiee par une bande reste lisible telle quelle.
OpexCatchmentRefreshCoverBeforeLean <- OpexCatchmentRefreshCover;
OpexCatchmentCoverageBeforeLean <- OpexCatchmentCoverage;
OpexAsyncCatchmentCoverageBeforeLean <- OpexAsyncCatchmentCoverage;

function OpexInstallCatchmentLean(mask)
{
  ::CATCHMENT_LEAN = mask;
  ::OpexCatchmentRefreshCover = (mask & 3) ? OpexCatchmentRefreshCoverLean : OpexCatchmentRefreshCoverBeforeLean;
  ::OpexCatchmentCoverage = (mask & 5) ? OpexCatchmentCoverageLean : OpexCatchmentCoverageBeforeLean;
  ::OpexAsyncCatchmentCoverage = (mask & 1) ? OpexAsyncCatchmentCoverageLean : OpexAsyncCatchmentCoverageBeforeLean;
}

// Meme decoupage que les paliers, avec la largeur de carte comme pas.
// Un seul objet par emprise, meme si elle traverse plusieurs secteurs.
function OpexCatchmentIndexRect(own, left, top, right, bottom, ratings)
{
  local side = own.side;
  local cells = own.cells;
  local rect = [left, top, right, bottom, ratings];
  local last = right / side;
  local end = bottom / side;
  for (local y = top / side; y <= end; y++) {
    local row = y * own.width;
    for (local x = left / side; x <= last; x++) {
      local key = row + x;
      if (key in cells) cells[key].append(rect);
      else cells.rawset(key, [rect]);
    }
  }
}

function OpexCatchmentWindow(own, left, top, right, bottom)
{
  local cells = own.cells;
  local side = own.side;
  local seen = {};
  local tiles = {};
  local last = right / side;
  local end = bottom / side;
  for (local y = top / side; y <= end; y++) {
    local row = y * own.width;
    for (local x = left / side; x <= last; x++) {
      local key = row + x;
      if (!(key in cells)) continue;
      foreach (r in cells[key]) {
        if (r in seen || r[0] > right || r[2] < left || r[1] > bottom || r[3] < top) continue;
        seen.rawset(r, true);
        OpexCatchmentMarkRect(tiles, r[0] > left ? r[0] : left, r[1] > top ? r[1] : top,
            r[2] < right ? r[2] : right, r[3] < bottom ? r[3] : bottom, r[4]);
      }
    }
  }
  return tiles;
}

function OpexCatchmentRefreshCoverLean()
{
  local now = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1;
  local cover = CATCHMENT_COVER_STATE;
  if (cover.ownMonth == ym) return cover;
  cover.ownMonth = ym;
  cover.cache = {};
  local indexed = CATCHMENT_LEAN & 1;
  local bounds = CATCHMENT_LEAN & 2;
  local width = AIMap.GetMapSizeX();
  cover.own = indexed ? { cells = {}, width = width,
      side = 2 * AIStation.GetCoverageRadius(AIStation.STATION_TRAIN) + 1 } : {};
  if (cover.advQuarter != ym / 3) {
    cover.advQuarter = ym / 3;
    cover.adv = {};
  }
  local pax = OpexCatchmentFindCargo(AICargo.CC_PASSENGERS);
  local mail = OpexCatchmentFindCargo(AICargo.CC_MAIL);
  local types = [AIStation.STATION_TRAIN, AIStation.STATION_AIRPORT, AIStation.STATION_BUS_STOP,
                 AIStation.STATION_TRUCK_STOP, AIStation.STATION_DOCK];
  foreach (st, sv in AIStationList(AIStation.STATION_ANY)) {
    local ratings = [0, 0];
    if (pax != null && AIStation.HasCargoRating(st, pax)) ratings[0] = AIStation.GetCargoRating(st, pax);
    if (mail != null && AIStation.HasCargoRating(st, mail)) ratings[1] = AIStation.GetCargoRating(st, mail);
    foreach (type in types) {
      if (!AIStation.HasStationType(st, type)) continue;
      local tiles = AITileList_StationType(st, type);
      local x0 = width, y0, x1 = -1, y1 = -1, r = 0;
      // ScriptList 15.3 : valeurs initiales nulles, depart au plus grand
      // indice. Lire le rayon avant le tri. Les indices extremes donnent
      // les lignes, jamais les colonnes d'une gare discontinue.
      // Valuate facture 5 ops par case. Au-dela d'un tour revenir a la boucle.
      local count = bounds ? tiles.Count() : 0;
      if (bounds && count <= OPS_PER_TICK / 5) {
        if (count == 0) continue;
        local last = tiles.Begin();
        r = OpexCatchmentStationRadius(last);
        y1 = last / width;
        if (count == 1) {
          y0 = y1;
          x0 = last % width;
          x1 = x0;
        } else {
          tiles.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
          local first = tiles.Begin();
          y0 = first / width;
          if (y0 == y1) {
            x0 = first % width;
            x1 = last % width;
          } else {
            tiles.Valuate(AIMap.GetTileX);
            tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
            x0 = tiles.Begin() % width;
            tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
            x1 = tiles.Begin() % width;
          }
        }
      } else {
        y0 = AIMap.GetMapSizeY();
        foreach (tile, tv in tiles) {
          local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
          if (x < x0) x0 = x;
          if (y < y0) y0 = y;
          if (x > x1) x1 = x;
          if (y > y1) y1 = y;
          if (r == 0) r = OpexCatchmentStationRadius(tile);
        }
        if (x1 < 0) continue;
      }
      if (indexed) OpexCatchmentIndexRect(cover.own, x0 - r, y0 - r, x1 + r, y1 + r, ratings);
      else OpexCatchmentMarkRect(cover.own, x0 - r, y0 - r, x1 + r, y1 + r, ratings);
    }
  }
  if (indexed && cover.own.cells.len() == 0) cover.own = {}; // pax_scan_lean tests own.len().
  return cover;
}

// La copie partage cache et adv mais pas la table locale de tuiles, meme
// pendant un yield. Un nouveau mois laisse le generateur reconstruire et
// publier son propre releve a la date fixe du contexte.
function OpexAsyncCatchmentCoverageLean(box, work, center, cargo, radius)
{
  local cover = work.cover;
  if ("cells" in cover.own && cover.ownMonth == AIDate.GetYear(work.now) * 12 + AIDate.GetMonth(work.now) - 1
      && !((center + "|" + cargo + "|" + radius) in cover.cache)) {
    local cx = AIMap.GetTileX(center);
    local cy = AIMap.GetTileY(center);
    work = clone work;
    work.cover = clone cover;
    work.cover.own = OpexCatchmentWindow(cover.own, cx - radius, cy - radius, cx + radius, cy + radius);
  }
  return OpexAsyncCatchmentCoverageBeforeLean(box, work, center, cargo, radius);
}

function OpexCatchmentCoverageLean(center, cargo, radius)
{
  local cover = OpexCatchmentRefreshCover();
  local key = center + "|" + cargo + "|" + radius;
  if (key in cover.cache) return cover.cache[key];
  local adv = OpexCatchmentRivalsAround(cover, center, radius);
  local ci = AICargo.HasCargoClass(cargo, AICargo.CC_MAIL) ? 1 : 0;
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local width = AIMap.GetMapSizeX(), maxY = AIMap.GetMapSizeY() - 2;
  local left = cx - radius, top = cy - radius, right = cx + radius, bottom = cy + radius;
  if (left < 1) left = 1;
  if (top < 1) top = 1;
  if (right > width - 2) right = width - 2;
  if (bottom > maxY) bottom = maxY;
  local res = { prod = 0, own = 0, adv = 0, ownRating = 0 };
  if (left <= right && top <= bottom) {
    local own = cover.own;
    if ("cells" in own) own = OpexCatchmentWindow(own, left, top, right, bottom);
    // Chaque productrice compte une fois. Sommes entieres et maximum
    // independants de l'ordre. Meme borne de Valuate que pour les gares.
    if ((CATCHMENT_LEAN & 4) && (right - left + 1) * (bottom - top + 1) <= OPS_PER_TICK / 5) {
      local tiles = AITileList();
      tiles.AddRectangle(left + top * width, right + bottom * width);
      tiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, 0);
      tiles.KeepAboveValue(0);
      res.prod = tiles.Count();
      if (own.len() != 0 || adv.len() != 0) {
        foreach (tile, production in tiles) {
          if (tile in own) {
            res.own++;
            local r = own[tile][ci];
            if (r > res.ownRating) res.ownRating = r;
          } else if (tile in adv) res.adv++;
        }
      }
    } else {
      for (local x = left; x <= right; x++) {
        for (local y = top; y <= bottom; y++) {
          local tile = x + y * width;
          if (AITile.GetCargoProduction(tile, cargo, 1, 1, 0) <= 0) continue;
          res.prod++;
          if (tile in own) {
            res.own++;
            local r = own[tile][ci];
            if (r > res.ownRating) res.ownRating = r;
          } else if (tile in adv) res.adv++;
        }
      }
    }
  }
  cover.cache.rawset(key, res);
  return res;
}
