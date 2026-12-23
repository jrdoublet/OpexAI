// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Borne d'offre de l'avion (bit 8 de speed_units_fix) par elagage exact : bit 16384 d'ops_lean,
 * module charge par OpexLoadOpsLean (settings.nut) seulement si ce bit est allume.
 *
 * Meme valeur qu'OpexAirSupplyDominanceDistance (candidates.nut) : le minimum, sur les n villes
 * du vivier aerien, de d_K(v), K-ieme plus grande distance de Manhattan de v aux autres villes.
 * L'origine trie toutes les villes du catalogue par insertion, puis calcule les n * (n - 1)
 * distances : 6,5 M d'opcodes sur une carte de 2048 cases de cote, 1,65 M sur une carte de 1024
 * (span catalog.refresh.bounds de #515 et #496), a chaque annee du catalogue.
 *
 * Vivier. Les n villes gardees sont celles d'OpexAirSortedTowns : population decroissante, et
 * ordre de la liste a egalite (ses deux variantes inserent apres les villes aussi peuplees). La
 * borne ne depend que de cet ensemble de villes, pas de leur ordre.
 *
 * Minorant. Pour deux villes i et j, |dx| + |dy| >= +-(S_j - S_i) et >= +-(D_j - D_i), avec
 * S = x + y et D = x - y. Dans l'ordre des S decroissants, les K premieres villes autres que i
 * sont donc toutes a au moins S_K - S_i de i, et d_K(i) >= S_K - S_i ; de meme pour les S
 * croissants et pour D dans les deux sens. LB(i) est le plus grand des quatre minorants, et 0 au
 * moins. Une ville dont LB(i) atteint le minimum courant ne peut plus le faire baisser : les
 * villes sont ouvertes par LB croissant, et le parcours s'arrete a la premiere qui l'atteint.
 * Une ville ouverte parcourt les autres dans le sens de son minorant, les plus lointaines
 * d'abord, et s'arrete des que ses K plus grandes distances deja vues atteignent le minimum :
 * la K-ieme plus grande distance d'une partie des villes minore celle de toutes. Le minimum
 * rendu, le cache, airMin et la ligne EPOCH_BOUNDS sont donc ceux de l'origine.
 *
 * Tris : cles entieres valeur * taille + rang, rangees par le tri natif des tableaux, sans
 * comparateur Squirrel ; le rang rend l'ordre total. Si une cle peut depasser le plus grand
 * entier, si une population est negative ou si une tuile n'est pas valide (DistanceManhattan y
 * rendrait -1), l'origine sert telle quelle. */

/* Plus grand SQInteger garanti : entier signe de 32 bits, 2^31 - 1 (voir OPEX_TICK_NEVER, budget.nut). */
const AIR_SUPPLY_KEY_MAX = 2147483647;

function OpexAirSupplyDominanceDistancePruned(catalog)
{
  if (catalog == null || catalog.towns == null) return 0;
  // La capacite ne depend que de la taille de la liste et de la carte.
  local n = OpexAirTownPoolLimit(catalog.towns);
  if (n < 2) return 0;
  local k = 1;
  if (catalog.airport != null) k = OpexAirAirportMaxRoutes(catalog.airport.type);
  if (k > n - 1) k = n - 1;
  if (k < 1) k = 1;
  local cache = AIR_SUPPLY_BOUND_CACHE;
  if (cache.year == catalog.year && cache.towns == n && cache.routes == k) return cache.value;
  local tiles = OpexAirSupplyPoolTiles(catalog.towns, n);
  local bound = (tiles != null) ? OpexAirSupplyPrunedBound(tiles, n, k) : null;
  if (bound == null) {
    local exact = OpexAirSupplyDominanceDistanceBeforePruned(catalog);
    return exact;
  }
  if (bound < 0) bound = 0;
  cache.year = catalog.year;
  cache.towns = n;
  cache.routes = k;
  cache.value = bound;
  return bound;
}

/* Tuiles des n premieres villes d'OpexAirSortedTowns(towns), dans cet ordre. Cle d'une ville :
 * population * m + (m - 1 - rang) ; la plus grande cle est la premiere ville. null si une
 * population est negative ou si sa cle depasserait le plus grand entier. 1 <= n <= m. */
function OpexAirSupplyPoolTiles(towns, n)
{
  local m = towns.len();
  local limit = AIR_SUPPLY_KEY_MAX / m - 1;
  local keys = array(m);
  for (local i = 0; i < m; i++) {
    local pop = towns[i].pop;
    if (pop < 0 || pop > limit) return null;
    keys[i] = pop * m + (m - 1 - i);
  }
  keys.sort();
  local tiles = array(n);
  for (local r = 0; r < n; r++) tiles[r] = towns[m - 1 - keys[m - 1 - r] % m].tile;
  return tiles;
}

/* min sur les n villes de tiles de leur K-ieme plus grande distance aux autres ; null si le
 * calcul exact doit revenir a l'origine. 2 <= n et 1 <= k <= n - 1. */
function OpexAirSupplyPrunedBound(tiles, n, k)
{
  local offset = AIMap.GetMapSizeY();
  local span = AIMap.GetMapSizeX() + offset;
  if (span > AIR_SUPPLY_KEY_MAX / n) return null;
  local sKey = array(n);
  local dKey = array(n);
  for (local i = 0; i < n; i++) {
    local tile = tiles[i];
    if (!AIMap.IsValidTile(tile)) return null;
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    sKey[i] = (x + y) * n + i;
    dKey[i] = (x - y + offset) * n + i;
  }
  sKey.sort();
  dKey.sort();
  /* Rangs croissants de S et de D : valeur, tuile, et rang de chaque ville. */
  local sVal = array(n);
  local dVal = array(n);
  local sTile = array(n);
  local dTile = array(n);
  local sPos = array(n);
  local dPos = array(n);
  for (local q = 0; q < n; q++) {
    local key = sKey[q];
    local i = key % n;
    sVal[q] = key / n;
    sTile[q] = tiles[i];
    sPos[i] = q;
    key = dKey[q];
    i = key % n;
    dVal[q] = key / n;
    dTile[q] = tiles[i];
    dPos[i] = q;
  }
  /* K-ieme valeur de chaque bout, et la suivante quand la ville en fait partie. */
  local sHigh = sVal[n - k];
  local sHighNext = sVal[n - k - 1];
  local sLow = sVal[k - 1];
  local sLowNext = sVal[k];
  local dHigh = dVal[n - k];
  local dHighNext = dVal[n - k - 1];
  local dLow = dVal[k - 1];
  local dLowNext = dVal[k];
  local lbKey = array(n);
  local scanTiles = array(n);
  local scanSelf = array(n);
  local scanDown = array(n);
  for (local i = 0; i < n; i++) {
    local p = sPos[i];
    local v = sVal[p];
    local best = ((p >= n - k) ? sHighNext : sHigh) - v;
    local far = sTile;
    local own = p;
    local down = true;
    local lb = v - ((p < k) ? sLowNext : sLow);
    if (lb > best) {
      best = lb;
      down = false;
    }
    p = dPos[i];
    v = dVal[p];
    lb = ((p >= n - k) ? dHighNext : dHigh) - v;
    if (lb > best) {
      best = lb;
      far = dTile;
      own = p;
      down = true;
    }
    lb = v - ((p < k) ? dLowNext : dLow);
    if (lb > best) {
      best = lb;
      far = dTile;
      own = p;
      down = false;
    }
    if (best < 0) best = 0;
    lbKey[i] = best * n + i;
    scanTiles[i] = far;
    scanSelf[i] = own;
    scanDown[i] = down;
  }
  lbKey.sort();
  local bound = -1;
  for (local r = 0; r < n; r++) {
    local key = lbKey[r];
    if (bound >= 0 && key / n >= bound) break;
    local i = key % n;
    local far = scanTiles[i];
    local own = scanSelf[i];
    local q = 0;
    local step = 1;
    if (scanDown[i]) {
      q = n - 1;
      step = -1;
    }
    local tile = tiles[i];
    /* Les k plus grandes distances vues, en ordre croissant : top[0] minore d_K(i). */
    local top = [];
    for (local c = 0; c < n; c++) {
      local p = q;
      q += step;
      if (p == own) continue;
      local d = AIMap.DistanceManhattan(tile, far[p]);
      if (top.len() == k) {
        if (d <= top[0]) continue;
        top.remove(0);
      }
      local pos = top.len();
      while (pos > 0 && top[pos - 1] > d) pos--;
      top.insert(pos, d);
      if (bound >= 0 && top.len() == k && top[0] >= bound) break;
    }
    if (bound < 0 || top[0] < bound) bound = top[0];
  }
  return bound;
}

::OpexAirSupplyDominanceDistanceBeforePruned <- OpexAirSupplyDominanceDistance;
::OpexAirSupplyDominanceDistance = OpexAirSupplyDominanceDistancePruned;
