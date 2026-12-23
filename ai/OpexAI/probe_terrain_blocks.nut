// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V308 : mesure passive ponctuelle des blocs 8x8, defaut 0.
 * Verite exhaustive (64 tuiles), V307 5 points, quinconce 6 points, court-circuit
 * decisif, decalage de parite et variante plat/sec. Le parcours des blocs
 * n'utilise pas le generateur aleatoire du script, partage avec le rail. */

TERRAIN_PROBE_FIVE_POINTS <- [[4, 4], [2, 2], [6, 2], [2, 6], [6, 6]];
TERRAIN_PROBE_PERIPHERAL <- [[3, 1], [6, 2], [1, 5], [4, 6]];
TERRAIN_PROBE_CENTRAL <- [[2, 3], [5, 4]];

function OpexTerrainProbeInitStats()
{
  return { n = 0, sea = 0, lake = 0, river = 0, coast = 0, house = 0,
           town = 0, road = 0, build = 0, obst = 0, lo = 999, hi = -1, relief = 0 };
}

/* Chaque lecture de motif rappelle vraiment les API, afin de mesurer leur cout.
 * Le champ town compte une autorite valide, les maisons sont comptees a part. */
function OpexTerrainProbeReadTile(bx, by, x, y)
{
  local tile = AIMap.GetTileIndex(bx * 8 + x, by * 8 + y);
  local sea = AITile.IsSeaTile(tile) ? 1 : 0;
  local river = AITile.IsRiverTile(tile) ? 1 : 0;
  local water = AITile.IsWaterTile(tile) ? 1 : 0;
  local coast = AITile.IsCoastTile(tile) ? 1 : 0;
  local house = AITile.IsHouseTile(tile) ? 1 : 0;
  local town = AITile.GetTownAuthority(tile);
  local road = AIRoad.IsRoadTile(tile) ? 1 : 0;
  local build = AITile.IsBuildable(tile) ? 1 : 0;
  return { sea = sea, river = river, lake = (water && !sea && !river) ? 1 : 0,
           coast = coast, house = house, town = AITown.IsValidTown(town) ? 1 : 0,
           road = road, build = build,
           obst = (!water && !house && !road && !build) ? 1 : 0,
           lo = AITile.GetMinHeight(tile), hi = AITile.GetMaxHeight(tile) };
}

function OpexTerrainProbeAccumTile(s, t)
{
  s.n++;
  s.sea += t.sea;
  s.lake += t.lake;
  s.river += t.river;
  s.coast += t.coast;
  s.house += t.house;
  s.town += t.town;
  s.road += t.road;
  s.build += t.build;
  s.obst += t.obst;
  if (t.lo < s.lo) s.lo = t.lo;
  if (t.hi > s.hi) s.hi = t.hi;
  s.relief = s.hi - s.lo;
}

/* Une composante fluviale connexe a quatre voisins touche deux bords opposes. */
function OpexTerrainProbeRiverCross(rivers)
{
  local visited = [];
  for (local i = 0; i < 64; i++) visited.push(false);
  local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  for (local start = 0; start < 64; start++) {
    if (rivers[start] == 0 || visited[start]) continue;
    local queue = [start];
    visited[start] = true;
    local index = 0, edges = 0;
    while (index < queue.len()) {
      local current = queue[index++];
      local x = current % 8, y = current / 8;
      if (x == 0) edges = edges | 1;
      if (x == 7) edges = edges | 2;
      if (y == 0) edges = edges | 4;
      if (y == 7) edges = edges | 8;
      if ((edges & 3) == 3 || (edges & 12) == 12) return 1;
      foreach (dir in dirs) {
        local nx = x + dir[0], ny = y + dir[1];
        if (nx < 0 || ny < 0 || nx >= 8 || ny >= 8) continue;
        local next = ny * 8 + nx;
        if (rivers[next] == 0 || visited[next]) continue;
        visited[next] = true;
        queue.push(next);
      }
    }
  }
  return 0;
}

function OpexTerrainProbeFullBlock(bx, by)
{
  local s = OpexTerrainProbeInitStats();
  local rivers = [];
  for (local y = 0; y < 8; y++) {
    for (local x = 0; x < 8; x++) {
      local t = OpexTerrainProbeReadTile(bx, by, x, y);
      OpexTerrainProbeAccumTile(s, t);
      rivers.push(t.river);
    }
  }
  s.riverCross <- OpexTerrainProbeRiverCross(rivers);
  return s;
}

/* Modes : 0 V307, 1 full6, 2 short6, 3 parity6, 4 flatdry6.
 * Les quatre peripheriques sont toujours lus avant le test des deux centraux. */
function OpexTerrainProbeSampleArm(bx, by, mode)
{
  local mark = OpexOpsMeasureBegin();
  local s = OpexTerrainProbeInitStats();
  if (mode == 0) {
    foreach (p in TERRAIN_PROBE_FIVE_POINTS) OpexTerrainProbeAccumTile(s, OpexTerrainProbeReadTile(bx, by, p[0], p[1]));
  } else {
    local delta = (mode == 3 && ((bx + by) % 2) != 0) ? 1 : 0;
    foreach (p in TERRAIN_PROBE_PERIPHERAL) {
      OpexTerrainProbeAccumTile(s, OpexTerrainProbeReadTile(bx, by, p[0] + delta, p[1] + delta));
    }
    local centers = true;
    if (mode == 2) {
      centers = !(s.sea + s.lake >= 2 || s.house >= 2 || s.town >= 3 || s.relief >= 4);
    } else if (mode == 4) {
      centers = s.relief == 0 && s.sea + s.lake + s.river == 0;
    }
    if (centers) {
      foreach (p in TERRAIN_PROBE_CENTRAL) {
        OpexTerrainProbeAccumTile(s, OpexTerrainProbeReadTile(bx, by, p[0] + delta, p[1] + delta));
      }
    }
  }
  local ops = OpexOpsMeasureEnd(mark);
  return { stats = s, ops = ops };
}

function OpexTerrainProbeFormatArm(name, arm)
{
  local s = arm.stats;
  return " " + name + "_n=" + s.n + " " + name + "_sea=" + s.sea
      + " " + name + "_lake=" + s.lake + " " + name + "_river=" + s.river
      + " " + name + "_coast=" + s.coast + " " + name + "_house=" + s.house
      + " " + name + "_town=" + s.town + " " + name + "_obst=" + s.obst
      + " " + name + "_relief=" + s.relief + " " + name + "_ops=" + arm.ops;
}

function OpexTerrainProbeRunSurvey()
{
  /* Protocole V308 historique : 400 mesures de blocs 8x8, sans le pourtour
   * d'un bloc dont les tuiles en bord de carte peuvent etre invalides.
   * Locaux a la sonde : aucune initialisation ajoutee quand elle est eteinte. */
  local sampleCount = 400, blockSide = 8, borderBlocks = 1;
  local nx = AIMap.GetMapSizeX() / blockSide, ny = AIMap.GetMapSizeY() / blockSide;
  local width = nx - 2 * borderBlocks, height = ny - 2 * borderBlocks;
  if (width <= 0 || height <= 0) {
    OpexDecide("V308_START", "n=0 reason=map_too_small");
    return;
  }

  /* Grille repartie sur tout le rectangle interieur. Le nombre de colonnes
   * approche sqrt(n * largeur / hauteur), arrondi vers le haut et borne par
   * la largeur et n ; calcul entier sans bibliotheque ni tirage aleatoire.
   * S'il existe moins de 400 blocs, les visiter tous avant de repeter. */
  local distinctCount = width * height;
  if (distinctCount > sampleCount) distinctCount = sampleCount;
  local columns = 1;
  while (columns < width && columns < distinctCount
      && columns * columns * height < distinctCount * width) columns++;
  local rows = (distinctCount + columns - 1) / columns;

  OpexDecide("V308_START", "n=" + sampleCount + " side=" + blockSide + " year_offset=0"
      + " mapx=" + AIMap.GetMapSizeX() + " mapy=" + AIMap.GetMapSizeY());
  for (local i = 0; i < sampleCount; i++) {
    local sample = i % distinctCount, row = sample / columns;
    local rowColumns = distinctCount - row * columns;
    if (rowColumns > columns) rowColumns = columns;
    /* Milieux des cellules : (colonne + 1/2) * largeur / colonnes, en entiers.
     * La derniere ligne repartit aussi ses points sur toute la largeur. */
    local bx = borderBlocks + ((2 * (sample % columns) + 1) * width) / (2 * rowColumns);
    local by = borderBlocks + ((2 * row + 1) * height) / (2 * rows);
    local truth = OpexTerrainProbeFullBlock(bx, by);
    local v307 = OpexTerrainProbeSampleArm(bx, by, 0);
    local full6 = OpexTerrainProbeSampleArm(bx, by, 1);
    local short6 = OpexTerrainProbeSampleArm(bx, by, 2);
    local parity6 = OpexTerrainProbeSampleArm(bx, by, 3);
    local flatdry6 = OpexTerrainProbeSampleArm(bx, by, 4);
    OpexDecide("V308_BLOCK", "i=" + i + " bx=" + bx + " by=" + by
        + " t_n=" + truth.n + " t_sea=" + truth.sea + " t_lake=" + truth.lake
        + " t_river=" + truth.river + " t_river_cross=" + truth.riverCross
        + " t_coast=" + truth.coast + " t_house=" + truth.house
        + " t_town=" + truth.town + " t_build=" + truth.build
        + " t_road=" + truth.road + " t_obst=" + truth.obst
        + " t_relief=" + truth.relief
        + OpexTerrainProbeFormatArm("v307", v307) + OpexTerrainProbeFormatArm("full6", full6)
        + OpexTerrainProbeFormatArm("short6", short6) + OpexTerrainProbeFormatArm("parity6", parity6)
        + OpexTerrainProbeFormatArm("flatdry6", flatdry6));
  }
  OpexDecide("V308_END", "n=" + sampleCount);
}

/* Identique a V307 : une fois apres le demarrage, jamais apres un chargement. */
function OpexTerrainProbeRunOnce(loadedFromSave)
{
  if (TERRAIN_BLOCKS_PROBE_DONE || loadedFromSave) return;
  if (AIDate.GetYear(AIDate.GetCurrentDate()) < OPEX_START_YEAR) return;
  TERRAIN_BLOCKS_PROBE_DONE = true;
  OpexTerrainProbeRunSurvey();
}
