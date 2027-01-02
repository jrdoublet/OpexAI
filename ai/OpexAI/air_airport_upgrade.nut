// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Remplacer un aeroport en place par un type plus grand. Les lignes
 * peuvent alors recevoir les avions rapides que les petits aeroports
 * refusent. Conserver la gare evite de refaire les ordres des vehicules
 * qui la desservent, y compris les rabattements routiers.
 *
 * OpenTTD 15.3 (station_cmd.cpp) : une gare garde numero, ordres et notes quand son aeroport est
 * demoli, et BuildAirport accepte ce numero ; vide, elle meurt apres 2 000 ticks environ ; un
 * avion au sol interdit la demolition ; un type retire ne se reconstruit pas ; un aeroport ferme
 * laisse partir ses avions et n'en recoit plus. L'ancien est donc ferme jusqu'a ce qu'il soit vide,
 * tout est prouve avant la demolition, dans la meme passe, et la construction suit aussitot.
 *
 * Une fois par an, chiffrer chaque ligne a flotte constante et ajuster la prevision a sa recette reelle.
 * Une fois par mois, la meilleure ligne que paie la caisse laissee par les projets
 * (idle_cash.nut) est traitee en entier : terrain, un aeroport a la fois, puis les avions.
 * L'emprunt n'est lu nulle part. Charge une fois, avant l'instanciation. */

/* ticket : echange en cours { sid, from, fromType, to, type, bare }. En panne,
 * since et triedDay bornent les essais. placing precede la commande et remove
 * conserve la tuile a deposer avec sa gare wrong. closed : gare dont l'aeroport est
 * ferme, -1 sinon. grown : gares agrandies ici, dont les lignes attendent leurs gros avions, puis se
 * modernisent par le devis. Le devis retenu accompagne le chantier. refused : emplacements dont la preuve a echoue
 * cette annee. onSale : annee ou chaque modele est arrive en vente ; judged : annee du dernier devis perdant de
 * chaque ligne. ops, steps : opcodes et passes du mois, par nature (OpexAirUpgradeStep), journal seulement.
 * follow : bit 4 demande au chargement, pose au demarrage si le niveau le permet (OpexAirUpgradeDifficultyHooks). */
// Two ends, two stop layouts (kept or detached), two station orders
// plus unloading and depot, and a square of four corners per map tile.
const AIR_UPGRADE_ENDS = 2;
const AIR_UPGRADE_STOP_LAYOUTS = 2;
const AIR_UPGRADE_RETIRE_ORDERS = 4;
const AIR_UPGRADE_CORNERS = 4;
const AIR_UPGRADE_CORNER_STRIDE = 2;
// Last usable coordinate before the void edge, counting from zero.
const AIR_UPGRADE_MAP_INSET = 2;
// Same ground manoeuvre as air_economics_physical, preserving float order.
const AIR_UPGRADE_GROUND_NUM = 2.0;
const AIR_UPGRADE_GROUND_DEN = 3.0;
// Positions in the monthly ops and steps arrays.
const AIR_UPGRADE_IDLE = 0;
const AIR_UPGRADE_SITE = 1;
const AIR_UPGRADE_QUOTE = 2;
const AIR_UPGRADE_WORK = 3;
const AIR_UPGRADE_CHOICE = 4;
const AIR_UPGRADE_PHASES = 5;

AIR_UPGRADE <- { year = -1, month = -1, choose = false, ops = array(AIR_UPGRADE_PHASES, 0), steps = array(AIR_UPGRADE_PHASES, 0),
  early = false, follow = false, retry = false, renew = -1,
  engines = [], queue = [], sites = {}, quotes = [], refused = {}, grown = {}, onSale = {}, judged = {},
  work = null, ticket = null, closed = -1, brokeDay = -1 };

/* Acceptation en huitiemes. Le dernier entier insuffisant vaut donc 7.
 * Plantation historique de ce module : la cible brute est ignoree par
 * OpexBoostTownRating, seul le budget par tentative est effectif. */
const AIR_UPGRADE_LAST_PARTIAL = 7;
const AIR_UPGRADE_TREE_TARGET = 800;
const AIR_UPGRADE_TREE_BUDGET = 40;
// CalendarTime::DAYS_IN_YEAR, as used for aircraft running costs.
const AIR_UPGRADE_DAYS_PER_YEAR = 365;

function OpexAirUpgradeMonth()
{
  local now = AIDate.GetCurrentDate();
  return AIDate.GetYear(now) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(now);
}

/* Gare et emplacements ------------------------------------------------------------------- */

/* Types constructibles aujourd'hui, ouverts aux gros avions et plus grands que l'ancien, parmi
 * ceux que le catalogue sait exploiter (catalog.nut, _refreshAir). */
function OpexAirUpgradeTypes(oldType)
{
  local out = [];
  local oldTiles = AIAirport.GetAirportWidth(oldType) * AIAirport.GetAirportHeight(oldType);
  local types = [AIAirport.AT_LARGE, AIAirport.AT_METROPOLITAN, AIAirport.AT_INTERNATIONAL];
  for (local i = 0; i < types.len(); i++) {
    local type = types[i];
    if (!AIAirport.IsValidAirportType(type)) continue;
    local w = AIAirport.GetAirportWidth(type);
    local h = AIAirport.GetAirportHeight(type);
    if (w * h <= oldTiles || !OpexAirAirportAcceptsPlane(type, AIAirport.PT_BIG_PLANE)) continue;
    out.append({ type = type, width = w, height = h });
  }
  return out;
}

/* anchor == -1 : la gare vit encore mais son aeroport est demoli. */
function OpexAirUpgradeStation(sid)
{
  if (!AIStation.IsValidStation(sid)) return null;
  local townId = AIStation.GetNearestTown(sid);
  if (!AITown.IsValidTown(townId)) return null;
  local field = AITileList_StationType(sid, AIStation.STATION_AIRPORT);
  local x = AIMap.GetMapSizeX();
  local y = AIMap.GetMapSizeY();
  for (local t = field.Begin(); !field.IsEnd(); t = field.Next()) {
    if (AIMap.GetTileX(t) < x) x = AIMap.GetTileX(t);
    if (AIMap.GetTileY(t) < y) y = AIMap.GetTileY(t);
  }
  local anchor = field.IsEmpty() ? -1 : AIMap.GetTileIndex(x, y);
  local type = anchor < 0 ? -1 : AIAirport.GetAirportType(anchor);
  local pieces = [];
  local all = AITileList_StationType(sid, AIStation.STATION_ANY);
  for (local t = all.Begin(); !all.IsEnd(); t = all.Next()) {
    if (!field.HasItem(t)) pieces.append(t);
  }
  return { sid = sid, town = { id = townId, tile = AITown.GetLocation(townId) },
           anchor = anchor, x = x, y = y, type = type, pieces = pieces,
           width = anchor < 0 ? 0 : AIAirport.GetAirportWidth(type),
           height = anchor < 0 ? 0 : AIAirport.GetAirportHeight(type) };
}

/* Ancres que l'etalement permet quand les pieces jointes restent. null : aucune contrainte. */
function OpexAirUpgradeKeepBox(station, airport, spread)
{
  if (station.pieces.len() == 0) return null;
  local x0 = AIMap.GetMapSizeX();
  local y0 = AIMap.GetMapSizeY();
  local x1 = 0;
  local y1 = 0;
  for (local i = 0; i < station.pieces.len(); i++) {
    local x = AIMap.GetTileX(station.pieces[i]);
    local y = AIMap.GetTileY(station.pieces[i]);
    if (x < x0) x0 = x;
    if (x > x1) x1 = x;
    if (y < y0) y0 = y;
    if (y > y1) y1 = y;
  }
  return { minX = x1 - spread + 1, maxX = x0 + spread - airport.width,
           minY = y1 - spread + 1, maxY = y0 + spread - airport.height };
}

function OpexAirUpgradeInBox(tile, box)
{
  if (box == null) return true;
  local x = AIMap.GetTileX(tile);
  local y = AIMap.GetTileY(tile);
  return x >= box.minX && x <= box.maxX && y >= box.minY && y <= box.maxY;
}

/* AddRectangle et RemoveRectangle ne font rien des qu'un coin sort de la carte. */
function OpexAirUpgradeRect(list, x0, y0, x1, y1, add)
{
  local lastX = AIMap.GetMapSizeX() - AIR_UPGRADE_MAP_INSET;
  local lastY = AIMap.GetMapSizeY() - AIR_UPGRADE_MAP_INSET;
  if (x0 < 1) x0 = 1;
  if (y0 < 1) y0 = 1;
  if (x1 > lastX) x1 = lastX;
  if (y1 > lastY) y1 = lastY;
  if (x0 > x1 || y0 > y1) return;
  if (add) list.AddRectangle(AIMap.GetTileIndex(x0, y0), AIMap.GetTileIndex(x1, y1));
  else list.RemoveRectangle(AIMap.GetTileIndex(x0, y0), AIMap.GetTileIndex(x1, y1));
}

/* ScriptAirport::BuildAirport passes allow_adjacent for an explicit station ID.
 * FindJoiningBaseStation skips the surrounding ring. The footprint itself,
 * station spread and the resulting ID remain checked separately. */
function OpexAirUpgradeExplicitJoin(tile, airport, sid)
{
  return true;
}

/* Historical mode excludes contact, even at a corner. */
function OpexAirUpgradeApart(tile, airport, sid)
{
  local x0 = AIMap.GetTileX(tile) - 1;
  local y0 = AIMap.GetTileY(tile) - 1;
  local x1 = x0 + airport.width + 1;
  local y1 = y0 + airport.height + 1;
  for (local y = y0; y <= y1; y++) {
    local step = y == y0 || y == y1 ? 1 : x1 - x0;
    for (local x = x0; x <= x1; x += step) {
      if (x < 0 || y < 0) continue;
      local id = AIStation.GetStationID(AIMap.GetTileIndex(x, y));
      if (id != sid && AIStation.IsValidStation(id)) return false;
    }
  }
  return true;
}

/* Tuiles de area qui refusent un aeroport pose a la hauteur z, un niveau a reprendre admis. */
function OpexAirUpgradeBad(area, z)
{
  local bad = AITileList();
  local part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.IsBuildable);
  part.KeepValue(0);
  bad.AddList(part);
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.IsCoastTile);
  part.KeepValue(1);
  bad.AddList(part);
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.GetMaxHeight);
  part.KeepAboveValue(z + 1);
  bad.AddList(part);
  part = AITileList();
  part.AddList(area);
  part.Valuate(AITile.GetMinHeight);
  part.KeepBelowValue(z - 1);
  bad.AddList(part);
  return bad;
}

/* Ancres a l'ecart de l'ancien aeroport. Sans arret joint : celles du planificateur, autour de la
 * ville. Avec : toutes celles que l'etalement permet autour des arrets, qui restent. */
function OpexAirUpgradeApartTiles(station, airport, box, pax)
{
  if (box == null) {
    local ranked = OpexAirRankedTiles(station.town, airport, station.town.id, pax, 0, AIR_SITE_RADIUS, {});
    return ranked != null ? ranked.tiles : AITileList();
  }
  local tiles = AITileList();
  OpexAirUpgradeRect(tiles, box.minX, box.minY, box.maxX, box.maxY, true);
  tiles.Valuate(AITile.IsBuildableRectangle, airport.width, airport.height);
  tiles.KeepValue(1);
  return tiles;
}

/* Ancres qui recouvrent l'ancien aeroport. Le moteur ne sait pas les essayer avant la demolition :
 * elles sont jugees tuile par tuile, a la hauteur de l'ancien. */
function OpexAirUpgradeOverTiles(station, airport, box)
{
  local tiles = AITileList();
  if (station.anchor < 0 || AIGameSettings.GetValue("economy.station_noise_level") != 0
      || AIGameSettings.GetValue("construction.build_on_slopes") == 0) return tiles;
  local x0 = station.x - airport.width + 1;
  local y0 = station.y - airport.height + 1;
  local x1 = station.x + station.width - 1;
  local y1 = station.y + station.height - 1;
  local lastX = AIMap.GetMapSizeX() - 1 - airport.width;
  local lastY = AIMap.GetMapSizeY() - 1 - airport.height;
  OpexAirUpgradeRect(tiles, x0, y0, x1 < lastX ? x1 : lastX, y1 < lastY ? y1 : lastY, true);
  if (box != null) {
    local keep = AITileList();
    OpexAirUpgradeRect(keep, box.minX, box.minY, box.maxX, box.maxY, true);
    tiles.KeepList(keep);
  }
  if (tiles.IsEmpty()) return tiles;
  local area = AITileList();
  OpexAirUpgradeRect(area, x0, y0, x1 + airport.width - 1, y1 + airport.height - 1, true);
  OpexAirUpgradeRect(area, station.x, station.y, x1, y1, false);
  local bad = OpexAirUpgradeBad(area, AITile.GetMaxHeight(station.anchor));
  // bad is a subset of the clipped area: t is already a valid far corner.
  local dx = airport.width - 1;
  local dy = airport.height - 1;
  for (local t = bad.Begin(); !bad.IsEnd(); t = bad.Next()) {
    local x = AIMap.GetTileX(t);
    local y = AIMap.GetTileY(t);
    tiles.RemoveRectangle(AIMap.GetTileIndex(x > dx ? x - dx : 1, y > dy ? y - dy : 1), t);
  }
  return tiles;
}

/* Un arret joint fait accepter les passagers a la gare entiere : l'aeroport peut etre sans maison. */
function OpexAirUpgradeStopsAccept(station, pax)
{
  local reach = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  for (local i = 0; i < station.pieces.len(); i++) {
    if (AITile.GetCargoAcceptance(station.pieces[i], pax, 1, 1, reach) > AIR_UPGRADE_LAST_PARTIAL) return true;
  }
  return false;
}

/* Valeur de chaque ancre : maisons de la ville que l'aeroport ajoute a celles des arrets joints, comme
 * les compte OpexAirTownUnionMonthly. Une maison sert un rectangle d'ancres, soit quatre coins dans un
 * tableau de differences, puis une seule somme cumulee. */
function OpexAirUpgradeWeigh(station, airport, tiles, pax)
{
  tiles.Valuate(AIMap.GetTileX);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local wide = tiles.GetValue(tiles.Begin()) + 1;
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local minX = tiles.GetValue(tiles.Begin());
  wide -= minX;
  tiles.Valuate(AIMap.GetTileY);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local high = tiles.GetValue(tiles.Begin()) + 1;
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_ASCENDING);
  local minY = tiles.GetValue(tiles.Begin());
  high -= minY;
  local reach = AIAirport.GetAirportCoverageRadius(airport.type);
  local backX = airport.width - 1 + reach;
  local backY = airport.height - 1 + reach;
  local houses = AITileList();
  OpexAirUpgradeRect(houses, minX - reach, minY - reach, minX + wide - 1 + backX, minY + high - 1 + backY, true);
  local near = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  for (local i = 0; i < station.pieces.len(); i++) {
    local x = AIMap.GetTileX(station.pieces[i]);
    local y = AIMap.GetTileY(station.pieces[i]);
    OpexAirUpgradeRect(houses, x - near, y - near, x + near, y + near, false);
  }
  houses.Valuate(AITile.GetCargoProduction, pax, 1, 1, 0);
  houses.KeepAboveValue(0);
  local own = AITileList();
  own.AddList(houses);
  own.Valuate(AITile.GetClosestTown);
  own.KeepValue(station.town.id);
  houses.KeepList(own);
  local sum = [];
  for (local y = 0; y <= high; y++) sum.append(array(wide + 1, 0));
  for (local t = houses.Begin(); !houses.IsEnd(); t = houses.Next()) {
    local value = houses.GetValue(t);
    local x = AIMap.GetTileX(t) - minX;
    local y = AIMap.GetTileY(t) - minY;
    local x0 = x > backX ? x - backX : 0;
    local y0 = y > backY ? y - backY : 0;
    local x1 = x + reach < wide ? x + reach + 1 : wide;
    local y1 = y + reach < high ? y + reach + 1 : high;
    sum[y0][x0] += value;
    sum[y0][x1] -= value;
    sum[y1][x0] -= value;
    sum[y1][x1] += value;
  }
  for (local y = 0; y < high; y++) {
    local row = sum[y];
    local above = y > 0 ? sum[y - 1] : null;
    local run = 0;
    for (local x = 0; x < wide; x++) {
      run += row[x];
      row[x] = above != null ? above[x] + run : run;
    }
  }
  tiles.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    tiles.SetValue(t, sum[AIMap.GetTileY(t) - minY][AIMap.GetTileX(t) - minX]);
  }
}

/* Une tuile occupee du dehors n'admet la pente que si son plus haut coin ne change pas. Les coins sont essayes
 * un par un par le moteur : seul ce compte voit l'effet de deux coins voisins. */
function OpexAirUpgradeBorder(x0, y0, airport, grid)
{
  for (local y = -1; y <= airport.height; y++) {
    local step = y < 0 || y == airport.height ? 1 : airport.width + 1;
    for (local x = -1; x <= airport.width; x += step) {
      local tile = AIMap.GetTileIndex(x0 + x, y0 + y);
      if (!AIMap.IsValidTile(tile) || AITile.IsBuildable(tile)) continue;
      local top = 0;
      for (local k = 0; k < AIR_UPGRADE_CORNERS; k++) {
        local cx = x + k % AIR_UPGRADE_CORNER_STRIDE;
        local cy = y + k / AIR_UPGRADE_CORNER_STRIDE;
        local high = cx >= 0 && cy >= 0 && cx <= airport.width && cy <= airport.height ? grid[cy][cx]
            : AITile.GetCornerHeight(AIMap.GetTileIndex(x0 + cx, y0 + cy), AITile.CORNER_N);
        if (high > top) top = high;
      }
      if (top != AITile.GetMaxHeight(tile)) return false;
    }
  }
  return true;
}

/* Coins a bouger d'un niveau pour que chaque tuile de l'emprise culmine a z ; les fondations rattrapent
 * le reste. Un coin trop haut descend. Une tuile trop basse monte par un coin interieur : aucune tuile du
 * dehors n'est touchee, donc ni route ni maison n'y fait obstacle. z < 0 : le plus haut coin, ne faire que
 * monter. null : plus d'un niveau a reprendre. */
function OpexAirUpgradeCorners(tile, airport, z)
{
  local x0 = AIMap.GetTileX(tile);
  local y0 = AIMap.GetTileY(tile);
  local grid = [];
  local top = 0;
  for (local y = 0; y <= airport.height; y++) {
    local row = [];
    for (local x = 0; x <= airport.width; x++) {
      local high = AITile.GetCornerHeight(AIMap.GetTileIndex(x0 + x, y0 + y), AITile.CORNER_N);
      if (high > top) top = high;
      row.append(high);
    }
    grid.append(row);
  }
  if (z < 0) z = top;
  local out = [];
  for (local y = 0; y <= airport.height; y++) {
    for (local x = 0; x <= airport.width; x++) {
      if (grid[y][x] > z + 1 || grid[y][x] < z - 1) return null;
      if (grid[y][x] <= z) continue;
      grid[y][x] = z;
      out.append({ tile = AIMap.GetTileIndex(x0 + x, y0 + y), up = false });
    }
  }
  if (out.len() > 0 && !OpexAirUpgradeBorder(x0, y0, airport, grid)) return null;
  for (local y = 0; y < airport.height; y++) {
    for (local x = 0; x < airport.width; x++) {
      if (grid[y][x] == z || grid[y][x + 1] == z || grid[y + 1][x] == z || grid[y + 1][x + 1] == z) continue;
      local cx = x + 1 < airport.width ? x + 1 : x;
      local cy = y + 1 < airport.height ? y + 1 : y;
      grid[cy][cx] = z;
      out.append({ tile = AIMap.GetTileIndex(x0 + cx, y0 + cy), up = true });
    }
  }
  return out;
}

function OpexAirUpgradeMove(corner)
{
  return corner.up ? AITile.RaiseTile(corner.tile, AITile.SLOPE_N) : AITile.LowerTile(corner.tile, AITile.SLOPE_N);
}

/* Prix du terrassement, chaque coin essaye par le moteur. null : impossible. AIAccounting compte aussi le
 * mode test. */
function OpexAirUpgradeLevelCost(tile, airport, z)
{
  local corners = OpexAirUpgradeCorners(tile, airport, z);
  if (corners == null) return null;
  local costs = AIAccounting();
  local test = AITestMode();
  for (local i = 0; i < corners.len(); i++) {
    if (!OpexAirUpgradeMove(corners[i])) return null;
  }
  return costs.GetCosts();
}

/* Le terrassement lui-meme. Un coin refuse laisse l'emprise en pente : c'est elle qui tranche. */
function OpexAirUpgradeShape(tile, airport, z)
{
  local corners = OpexAirUpgradeCorners(tile, airport, z);
  for (local i = 0; corners != null && i < corners.len(); i++) {
    if (!OpexAirUpgradeCanJoin()) return false;
    OpexAirUpgradeMove(corners[i]);
  }
  return OpexAirRankedFlat(tile, airport);
}

/* Emplacement de la plus forte production, dans la ville de la gare. A production egale, un terrain
 * plat et a l'ecart de l'ancien aeroport passe devant : le moteur sait l'essayer d'avance. Par-dessus
 * l'ancien, z est sa hauteur ; ailleurs elle est libre (-1). */
/* Meme domaine que la recherche normale, avant le filtre de terrain. */
function OpexAirPlaceAnchors(s, a, box, pax)
{
  local tiles = AITileList();
  local mx = AIMap.GetMapSizeX();
  local my = AIMap.GetMapSizeY();
  local x = AIMap.GetTileX(s.town.tile);
  local y = AIMap.GetTileY(s.town.tile);
  if (box == null) {
    local b = OpexAirRankedBox(x, y, a.width - 1, a.height - 1, mx, my, AIR_SITE_RADIUS);
    if (b != null) b = OpexAirRankedInsetVoid(b, mx, my);
    if (b != null) {
      OpexAirUpgradeRect(tiles, b.minX, b.minY, b.maxX, b.maxY, true);
      OpexAirRankedClipDistance(tiles, x, y, b.minX, b.minY, b.maxX, b.maxY, a.width, a.height);
    }
    OpexAirUpgradeRect(tiles, s.x - a.width + 1, s.y - a.height + 1,
        s.x + s.width - 1, s.y + s.height - 1, true);
  } else OpexAirUpgradeRect(tiles, box.minX, box.minY, box.maxX, box.maxY, true);
  OpexAirUpgradeRect(tiles, mx - a.width, 1, mx, my, false);
  OpexAirUpgradeRect(tiles, 1, my - a.height, mx, my, false);
  tiles.Valuate(AITile.GetClosestTown);
  tiles.KeepValue(s.town.id);
  if (!OpexAirUpgradeStopsAccept(s, pax)) {
    local reach = AIAirport.GetAirportCoverageRadius(a.type);
    tiles.Valuate(AITile.GetCargoAcceptance, pax, a.width, a.height, reach);
    tiles.KeepAboveValue(AIR_UPGRADE_LAST_PARTIAL);
  }
  return tiles;
}

function OpexAirPlaceArea(s, a, tile)
{
  local area = AITileList();
  area.AddRectangle(tile, tile + AIMap.GetTileIndex(a.width - 1, a.height - 1));
  OpexAirUpgradeRect(area, s.x, s.y, s.x + s.width - 1, s.y + s.height - 1, false);
  return area;
}

/* IsBuildable admet aussi les impasses et les cotes. */
function OpexAirPlaceBusy(area)
{
  local busy = AITileList();
  busy.AddList(area);
  busy.Valuate(AITile.IsBuildable);
  busy.KeepValue(0);
  local roads = AITileList();
  roads.AddList(area);
  roads.Valuate(AIRoad.IsRoadTile);
  roads.KeepValue(1);
  busy.AddList(roads);
  local coast = AITileList();
  coast.AddList(area);
  coast.Valuate(AITile.IsCoastTile);
  coast.KeepValue(1);
  busy.AddList(coast);
  return busy;
}

function OpexAirPlaceDetail(s, a, best, pax)
{
  if (best == null) return " tile=-1";
  local n = { house = 0, road = 0, own = 0, stop = 0, rail = 0, rival = 0, industry = 0, water = 0, other = 0 };
  local units = 0;
  local ok = 0;
  local costs = AIAccounting();
  local test = AITestMode();
  local busy = best.busy;
  for (local t = busy.Begin(); !busy.IsEnd(); t = busy.Next()) {
    local owner = AITile.GetOwner(t);
    if (AITile.IsHouseTile(t)) {
      n.house++;
      units += AITile.GetCargoProduction(t, pax, 1, 1, 0);
    } else if (owner != AICompany.COMPANY_INVALID && !AICompany.IsMine(owner)) n.rival++;
    else if (AITile.IsStationTile(t)) n.stop++;
    else if (AIRail.IsRailTile(t)) n.rail++;
    else if (AIRoad.IsRoadTile(t)) {
      if (AICompany.IsMine(owner)) n.own++;
      else n.road++;
    } else if (AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(t))) n.industry++;
    else if (AITile.IsWaterTile(t) || AITile.IsCoastTile(t)) n.water++;
    else n.other++;
    if (AITile.DemolishTile(t)) ok++;
  }
  local area = OpexAirPlaceArea(s, a, best.tile);
  area.Valuate(AITile.GetMaxHeight);
  area.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  local z = best.over ? AITile.GetMaxHeight(s.anchor) : area.GetValue(area.Begin());
  local relief = 0;
  for (local t = area.Begin(); !area.IsEnd(); t = area.Next()) {
    if (area.GetValue(t) > z + 1 || AITile.GetMinHeight(t) < z - 1) relief++;
  }
  local demand = OpexAirTownUnionMonthly(s.town, best.tile, a.type, pax, [], s.sid);
  local lost = demand.townTiles > 0 ? demand.produced * units / demand.townTiles : 0;
  return " tile=" + best.tile + " busy=" + busy.Count() + " house=" + n.house + " road=" + n.road
      + " own=" + n.own + " stop=" + n.stop + " rail=" + n.rail + " rival=" + n.rival
      + " industry=" + n.industry + " water=" + n.water + " other=" + n.other + " relief=" + relief
      + " ok=" + ok + " cost=" + costs.GetCosts() + " pax=" + lost;
}

/* Une seule lecture du terrain commun aux emprises voisines. Les bornes
 * viennent des ancres retenues, y compris si la gare est loin du centre. */
function OpexAirPlaceMask(tiles, a)
{
  local area = AITileList();
  if (tiles.IsEmpty()) return area;
  local left = AIMap.GetMapSizeX();
  local top = AIMap.GetMapSizeY();
  local right = 0;
  local bottom = 0;
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    local x = AIMap.GetTileX(t);
    local y = AIMap.GetTileY(t);
    if (x < left) left = x;
    if (x > right) right = x;
    if (y < top) top = y;
    if (y > bottom) bottom = y;
  }
  OpexAirUpgradeRect(area, left, top, right + a.width - 1, bottom + a.height - 1, true);
  return OpexAirPlaceBusy(area);
}

function OpexAirPlaceLog(s, a, box, pax)
{
  local tiles = OpexAirPlaceAnchors(s, a, box, pax);
  local mask = OpexAirPlaceMask(tiles, a);
  local best = [null, null];
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    local area = OpexAirPlaceArea(s, a, t);
    local over = area.Count() < a.width * a.height;
    local i = over ? 0 : 1;
    if (best[i] != null && best[i].busy.IsEmpty()) continue;
    local busy = area;
    busy.KeepList(mask);
    if (best[i] != null && busy.Count() >= best[i].busy.Count()) continue;
    if (t in AIR_UPGRADE.refused || !OpexAirUpgradeApart(t, a, s.sid)) continue;
    best[i] = { tile = t, over = over, busy = busy };
  }
  OpexDecide("AIR_UPGRADE_BLOCK", "station=" + s.sid + " town=" + s.town.id + " type=" + a.type
      + " stops=" + s.pieces.len() + " rating=" + AITown.GetRating(s.town.id, AICompany.COMPANY_SELF)
      + " over" + OpexAirPlaceDetail(s, a, best[0], pax) + " apart" + OpexAirPlaceDetail(s, a, best[1], pax));
}

function OpexAirUpgradeSite(station, airport, pax)
{
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (airport.width > spread || airport.height > spread) return null;
  local box = OpexAirUpgradeKeepBox(station, airport, spread);
  local over = OpexAirUpgradeOverTiles(station, airport, box);
  local tiles = OpexAirUpgradeApartTiles(station, airport, box, pax);
  local apart = tiles.Count();
  tiles.AddList(over);
  // Neither terrain scan found an anchor: skip town, stops and sorting.
  if (!tiles.IsEmpty()) {
    tiles.Valuate(AITile.GetClosestTown);
    tiles.KeepValue(station.town.id);
    if (!OpexAirUpgradeStopsAccept(station, pax)) {
      local reach = AIAirport.GetAirportCoverageRadius(airport.type);
      tiles.Valuate(AITile.GetCargoAcceptance, pax, airport.width, airport.height, reach);
      tiles.KeepAboveValue(AIR_UPGRADE_LAST_PARTIAL);
    }
    if (!tiles.IsEmpty()) OpexAirUpgradeWeigh(station, airport, tiles, pax);
    if (station.pieces.len() == 0) tiles.KeepAboveValue(0);
    tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  }
  local found = null;
  for (local t = tiles.Begin(); !tiles.IsEnd(); t = tiles.Next()) {
    if (found != null && tiles.GetValue(t) < found.value) break;
    local flat = OpexAirRankedFlat(t, airport);
    local inside = over.HasItem(t);
    local plain = flat && !inside;
    if ((found != null && !plain) || (t in AIR_UPGRADE.refused)
        || !OpexAirUpgradeApart(t, airport, station.sid)) continue;
    if (!inside && !OpexAirFootprintCheapOkNative(t, airport)) continue;
    local z = inside ? AITile.GetMaxHeight(station.anchor) : -1;
    local cost = flat ? 0 : OpexAirUpgradeLevelCost(t, airport, z);
    if (cost == null) continue;
    found = { tile = t, over = inside, level = !flat, z = z, cost = cost, value = tiles.GetValue(t) };
    if (plain) break;
  }
  if (found == null && DECISION_LOG) {
    OpexAirPlaceLog(station, airport, box, pax);
    OpexDecide("AIR_UPGRADE_NOSITE", "station=" + station.sid
      + " town=" + station.town.id + " type=" + airport.type + " stops=" + station.pieces.len()
      + " apart=" + apart + " over=" + over.Count() + " kept=" + tiles.Count());
  }
  return found;
}

/* Essais du moteur, sans depense. null : demolition refusee, un avion est au sol ou un vehicule sur un arret. */
function OpexAirUpgradeClearCost(anchor, stops)
{
  local costs = AIAccounting();
  local test = AITestMode();
  if (!AIAirport.RemoveAirport(anchor)) return null;
  for (local i = 0; i < stops.len(); i++) {
    if (!AIRoad.RemoveRoadStation(stops[i])) return null;
  }
  return costs.GetCosts();
}

function OpexAirUpgradeTry(tile, type, sid)
{
  local shield = AIAccounting();
  local test = AITestMode();
  return AIAirport.BuildAirport(tile, type, sid) ? 0 : AIError.GetLastError();
}

/* Chaque tuile a prendre se deblaie : route de la ville comprise, que la mairie peut refuser. */
function OpexAirUpgradeClears(area)
{
  local shield = AIAccounting();
  local test = AITestMode();
  for (local t = area.Begin(); !area.IsEnd(); t = area.Next()) {
    if (!AITile.DemolishTile(t)) return false;
  }
  return true;
}

/* Devis ---------------------------------------------------------------------------------- */

/* Un bout de ligne : l'aeroport en place (done) ou un emplacement propose. stops : arrets joints comptes.
 * bare : les arrets de captage partent avec l'ancien aeroport et de neufs les remplacent. */
function OpexAirUpgradeEnd(type, width, height, tile, stops)
{
  return { type = type, width = width, height = height, tile = tile, stops = stops, bare = false,
           over = false, level = false, z = -1, done = false, cost = 0, yearly = 0,
           pax = 0, all = false, paxRivals = null, mail = 0, mailRivals = null };
}

/* Production mensuelle captee et concurrence, arrets joints compris. En place, la geometrie vient
 * de la gare elle-meme : un type retire rendrait une liste vide. */
function OpexAirUpgradeDemand(station, end, real, catalog)
{
  local geometry = OpexAirTownCoverageTiles(station.town, end.tile, end.type, end.stops,
      real ? station.sid : -1);
  local pax = OpexAirTownUnionMonthly(station.town, end.tile, end.type, catalog.paxCargo,
      end.stops, station.sid, geometry);
  end.pax = pax.monthly;
  end.all = pax.monthly >= pax.produced; // toute la ville est a portee
  end.paxRivals = pax.competition;
  local mailCargo = ("mailCargo" in catalog) ? catalog.mailCargo : -1;
  local mail = OpexAirTownUnionMonthly(station.town, end.tile, end.type, mailCargo,
      end.stops, station.sid, geometry);
  end.mail = mail.monthly;
  end.mailRivals = mail.competition;
}

/* Arrets joints partages en deux, une fois par lecture de la gare. leave : arrets traversants qui ne servent
 * qu'au captage, ils peuvent partir avec l'aeroport. keep : tout le reste, dont l'arret ou arrive chaque ligne de
 * bus ou de camions. Leurs ordres designent la gare et non l'arret : il suffit que le leur reste, avec sa route.
 * Un vehicule qu'aucune ligne n'explique garde tout en place. */
function OpexAirUpgradeSplitStops(owner, station)
{
  if ("leave" in station) return;
  station.leave <- [];
  station.keep <- station.pieces;
  if (station.pieces.len() == 0) return;
  local held = {};
  for (local i = 0; i < station.pieces.len(); i++)
    held.rawset(station.pieces[i], !AIRoad.IsDriveThroughRoadStationTile(station.pieces[i]));
  local users = AIVehicleList_Station(station.sid);
  users.Valuate(AIVehicle.GetVehicleType);
  users.RemoveValue(AIVehicle.VT_AIR);
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if (typeof line != "table" || !("mode" in line) || line.mode == "air" || !("stationA" in line)
        || !("stationB" in line)) continue;
    local atA = line.stationA in held;
    local atB = line.stationB in held;
    if (!atA && !atB) continue;
    if (atA) held[line.stationA] = true;
    if (atB) held[line.stationB] = true;
    OpexAirUpgradeCrew(line, "vehicles", users);
    OpexAirUpgradeCrew(line, "scrapVehicles", users);
  }
  for (local v = users.Begin(); !users.IsEnd(); v = users.Next()) { // un vehicule en retrait n'y va plus
    if (owner._vehiclesToRetire == null || !(v in owner._vehiclesToRetire)) return;
  }
  local keep = [];
  for (local i = 0; i < station.pieces.len(); i++) {
    if (held[station.pieces[i]]) keep.append(station.pieces[i]);
    else station.leave.append(station.pieces[i]);
  }
  station.keep = keep;
}

function OpexAirUpgradeCrew(line, key, users)
{
  if (!(key in line) || typeof line[key] != "array") return;
  for (local i = 0; i < line[key].len(); i++) users.RemoveItem(line[key][i]);
}

/* Arrets de la gare apres l'echange : ceux qui restent, puis les neufs que l'etalement permet avec eux. */
function OpexAirUpgradeStopsAfter(station, airport, tile, pax)
{
  local fresh = OpexAirPredictJoinedStops({ anchor = tile }, airport, station.town, pax);
  if (station.keep.len() == 0) return fresh;
  local spread = AIGameSettings.GetValue("station.station_spread");
  local x0 = AIMap.GetTileX(tile);
  local y0 = AIMap.GetTileY(tile);
  local x1 = x0 + airport.width - 1;
  local y1 = y0 + airport.height - 1;
  local out = [];
  for (local i = 0; i < station.keep.len() + fresh.len(); i++) {
    local stop = i < station.keep.len() ? station.keep[i] : fresh[i - station.keep.len()];
    local x = AIMap.GetTileX(stop);
    local y = AIMap.GetTileY(stop);
    local left = x < x0 ? x : x0;
    local right = x > x1 ? x : x1;
    local top = y < y0 ? y : y0;
    local bottom = y > y1 ? y : y1;
    if (right - left >= spread || bottom - top >= spread) continue;
    x0 = left;
    x1 = right;
    y0 = top;
    y1 = bottom;
    out.append(stop);
  }
  return out;
}

/* Offre d'un type : l'emplacement qui garde tous les arrets joints ; s'il n'y en a pas, ou s'il capte moins
 * qu'aujourd'hui, celui d'un aeroport neuf avec des arrets neufs, ou seuls restent ceux qui servent. La
 * meilleure des deux par ses passagers. */
function OpexAirUpgradeOffer(owner, station, now, airport, catalog)
{
  local best = null;
  for (local bare = 0; bare < AIR_UPGRADE_STOP_LAYOUTS; bare++) {
    local ground = station;
    if (bare == 1) {
      if (station.pieces.len() == 0 || (best != null && best.pax >= now.pax)) break;
      OpexAirUpgradeSplitStops(owner, station);
      if (station.leave.len() == 0) break;
      ground = clone station;
      ground.pieces = station.keep;
    }
    local site = OpexAirUpgradeSite(ground, airport, catalog.paxCargo);
    if (site == null) continue;
    local end = OpexAirUpgradeEnd(airport.type, airport.width, airport.height, site.tile, bare == 0 ? station.pieces
        : OpexAirUpgradeStopsAfter(station, airport, site.tile, catalog.paxCargo));
    end.bare = bare == 1;
    end.over = site.over;
    end.level = site.level;
    end.z = site.z;
    end.cost = AIAirport.GetPrice(airport.type) + site.cost;
    OpexAirUpgradeDemand(station, end, false, catalog);
    if (best == null || end.pax > best.pax) best = end;
  }
  return best;
}

function OpexAirUpgradeRecord(owner, sid)
{
  local station = OpexAirUpgradeStation(sid);
  if (station == null || station.anchor < 0) return null;
  local catalog = owner._catalog;
  local now = OpexAirUpgradeEnd(station.type, station.width, station.height, station.anchor, station.pieces);
  now.done = true;
  OpexAirUpgradeDemand(station, now, true, catalog);
  local record = { station = station, now = now, options = [] };
  /* Un aeroport ouvert aux gros avions n'a plus que des passagers a gagner. */
  local open = OpexAirAirportAcceptsPlane(station.type, AIAirport.PT_BIG_PLANE);
  if (OpexAirRecoveryOwnsAirport(station.anchor) || (open && now.all)) return record;
  local upkeep = AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0;
  local types = OpexAirUpgradeTypes(station.type);
  for (local i = 0; i < types.len(); i++) {
    local end = OpexAirUpgradeOffer(owner, station, now, types[i], catalog);
    if (end == null || (open && end.pax <= now.pax)) continue;
    if (upkeep) end.yearly = AIR_MAIL_MONTHS_PER_YEAR * (AIAirport.GetMonthlyMaintenanceCost(end.type)
        - AIAirport.GetMonthlyMaintenanceCost(station.type));
    record.options.append(end);
  }
  return record;
}

/* Meme fiche que le catalogue, lue le jour meme : ses choix restent figes des annees en multimodal. */
function OpexAirUpgradePlane(e)
{
  local planeType = AIEngine.GetPlaneType(e);
  return { id = e, defaultCargo = AIEngine.GetCargoType(e), capacity = AIEngine.GetCapacity(e),
    speed = AIEngine.GetMaxSpeed(e), price = AIEngine.GetPrice(e), runningCost = AIEngine.GetRunningCost(e),
    maxOrderDistance = AIEngine.GetMaximumOrderDistance(e), planeType = planeType,
    isBig = planeType == AIAirport.PT_BIG_PLANE, ageYears = AIEngine.GetMaxAge(e) / AIR_UPGRADE_DAYS_PER_YEAR, mailCapacity = -1 };
}

function OpexAirUpgradeEngines(pax)
{
  local out = [];
  local engines = AIEngineList(AIVehicle.VT_AIR);
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    if (!AIEngine.IsBuildable(e) || !AIEngine.CanRefitCargo(e, pax)) continue;
    local plane = OpexAirUpgradePlane(e);
    if (plane.capacity <= 0 || (!plane.isBig && plane.planeType != AIAirport.PT_SMALL_PLANE)) continue;
    out.append(plane);
  }
  return out;
}

/* Avions passagers vivants de la ligne, hors retraits en cours. seen et revenue : ceux presents
 * toute l'annee finie, dont GetProfitLastYear decrit une annee pleine. */
function OpexAirUpgradeFleet(owner, line, pax)
{
  local today = AIDate.GetCurrentDate();
  local whole = today - AIDate.GetDate(AIDate.GetYear(today) - 1, 1, 1);
  local out = { planes = [], engines = [], seen = 0, revenue = 0, running = 0, resale = 0 };
  for (local i = 0; i < line.vehicles.len(); i++) {
    local v = line.vehicles[i];
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
        || AIVehicle.GetCapacity(v, pax) <= 0
        || (owner._vehiclesToRetire != null && (v in owner._vehiclesToRetire))
        || (("airMailAction" in line) && line.airMailAction != null && line.airMailAction.vehicle == v)) continue;
    local engine = AIVehicle.GetEngineType(v);
    local running = AIVehicle.GetRunningCost(v);
    local value = AIVehicle.GetCurrentValue(v);
    out.planes.append(v);
    out.running += running;
    out.resale += value;
    if (AIVehicle.GetAge(v) >= whole) {
      out.seen++;
      out.revenue += AIVehicle.GetProfitLastYear(v) + running;
    }
    local k = 0;
    while (k < out.engines.len() && out.engines[k].id != engine) k++;
    if (k == out.engines.len()) out.engines.append({ id = engine, count = 0, resale = 0 });
    out.engines[k].count++;
    out.engines[k].resale += value;
  }
  return out;
}

function OpexAirUpgradeOthers(owner, line)
{
  local out = [];
  for (local i = 0; i < owner._lines.len(); i++) {
    if (owner._lines[i] != line) out.append(owner._lines[i]);
  }
  return out;
}

/* Etat de la ligne entre deux aeroports existants ou proposes. PrepareEngineStatic lit le type
 * pose a l'ancre : celui d'un emplacement propose est donc corrige ici. Le trafic des autres
 * lignes de la gare ne depend pas de notre devis et reste celui d'aujourd'hui. Le modele ne borne
 * que la piste du grand aeroport : un type sans borne garde celle d'aujourd'hui, sinon la place
 * gagnee serait comptee comme recette sans demande supplementaire. */
function OpexAirUpgradePlan(ctx, a, b)
{
  local plan = {
    arm = ctx.arm, distance = OpexFlightDistance(a.tile, b.tile),
    airport = { type = a.type, price = 0, maintenance = 0 },
    siteA = { anchor = a.tile, stationId = ctx.stationA.sid, town = ctx.stationA.town },
    siteB = { anchor = b.tile, stationId = ctx.stationB.sid, town = ctx.stationB.town },
    reuseA = true, reuseB = true,
    airStationServiceA = ctx.serviceA, airStationServiceB = ctx.serviceB,
    airRouteDemand = {
      paxA = a.pax, paxB = b.pax, mailA = a.mail, mailB = b.mail,
      paxRawA = a.pax, paxRawB = b.pax, mailRawA = a.mail, mailRawB = b.mail,
      currentPaxRatingA = ctx.paxA, currentPaxRatingB = ctx.paxB,
      currentMailRatingA = ctx.mailA, currentMailRatingB = ctx.mailB,
      paxCompetitionA = a.paxRivals, paxCompetitionB = b.paxRivals,
      mailCompetitionA = a.mailRivals, mailCompetitionB = b.mailRivals
    }
  };
  local state = OpexAirPrepareEngineStatic(ctx.catalog, plan);
  local daysA = OpexAirRunwayServiceDays(a.type);
  local daysB = OpexAirRunwayServiceDays(b.type);
  if (ctx.first != null && daysA <= 0.0) daysA = ctx.first.runwayServiceDaysA;
  if (ctx.first != null && daysB <= 0.0) daysB = ctx.first.runwayServiceDaysB;
  state.airportTypeA = a.type;
  state.airportTypeB = b.type;
  state.runwayServiceDaysA = daysA;
  state.runwayServiceDaysB = daysB;
  state.runwayRateA = daysA > 0.0 ? 1.0 / daysA : 0.0;
  state.runwayRateB = daysB > 0.0 ? 1.0 / daysB : 0.0;
  state.maneuverGroundTiles = (a.width + a.height + b.width + b.height) * AIR_UPGRADE_GROUND_NUM / AIR_UPGRADE_GROUND_DEN;
  if (ctx.first == null) ctx.first = state; // le premier plan est l'etat actuel
  else {
    state.existingPaxBeforeA = ctx.first.existingPaxBeforeA;
    state.existingPaxBeforeB = ctx.first.existingPaxBeforeB;
    state.existingMailBeforeA = ctx.first.existingMailBeforeA;
    state.existingMailBeforeB = ctx.first.existingMailBeforeB;
  }
  return plan;
}

/* Le bout recoit les gros avions, tout de suite ou une fois agrandi. */
function OpexAirUpgradeOpens(record)
{
  return record.options.len() > 0 || OpexAirAirportAcceptsPlane(record.now.type, AIAirport.PT_BIG_PLANE);
}

/* Meilleur moteur de ce plan a nombre d'avions egal ; works : un aeroport change, pour un gros avion
 * seulement, les autres volent deja sur l'ancien. Une ligne a plancher (ctx.floor) ne descend jamais
 * dessous et, sans travaux, ne change que pour un modele plus recent. Gain annuel contre la flotte
 * actuelle : recette ramenee au reel, exploitation, entretien, et capital net des reventes amorti sur la
 * vie de l'avion. Les avions deja du bon modele restent. */
function OpexAirUpgradeBest(ctx, plan, a, b, works)
{
  local n = ctx.fleet.planes.len();
  local best = null;
  for (local i = 0; i < AIR_UPGRADE.engines.len(); i++) {
    local plane = AIR_UPGRADE.engines[i];
    if ((works && !plane.isBig) || !AIEngine.IsBuildable(plane.id)
        || (ctx.floor != null && !OpexAirUpgradeFits(plane, ctx.floor, !works))
        || !OpexAirAirportAcceptsPlane(a.type, plane.planeType)
        || !OpexAirAirportAcceptsPlane(b.type, plane.planeType)
        || !OpexAirPlaneInRange(plane, plan.distance)) continue;
    // Meme plan sans travaux, meme flotte et meme tarif. Le catalogue annuel
    // peut dater : comparer aussi le moteur relu sur les avions en service.
    local eco = null;
    if (!works && plane.id in ctx.current && ctx.date == AIDate.GetCurrentDate()) {
      local entry = ctx.current[plane.id];
      eco = entry.eco;
      foreach (key, value in entry.plane) {
        if (plane[key] != value) { eco = null; break; }
      }
    }
    if (eco == null) eco = OpexAirEngineEconomics(ctx.catalog, plan, plane, n, true);
    if (eco == null) continue;
    local kept = 0;
    local keptValue = 0;
    for (local k = 0; k < ctx.fleet.engines.len(); k++) {
      if (ctx.fleet.engines[k].id != plane.id) continue;
      kept = ctx.fleet.engines[k].count;
      keptValue = ctx.fleet.engines[k].resale;
    }
    local capital = (n - kept) * plane.price + a.cost + b.cost - (ctx.fleet.resale - keptValue);
    local gain = ctx.ratio * (eco.rawRevenueAnnual - eco.rawCannibalLossAnnual - ctx.net)
        - (n * plane.runningCost - ctx.fleet.running) - a.yearly - b.yearly
        - capital.tofloat() / OpexAirPlaneLifeYears(plane);
    if (best == null || gain > best.gain) {
      best = { plane = plane, gain = gain, capital = capital, fresh = n - kept };
    }
  }
  return best;
}

/* Le plus fort de la flotte d'une ligne reequipee ici, vitesse, places et courrier, et la date de son plus vieux
 * modele, car un echange interrompu reprend. Le renouvellement normal ignore cette ligne dont airMonthlyPax est nul
 * (OpexAirUpgradeRefresh) : c'est le devis qui la modernise, sans jamais lui rendre un avion plus lent ou plus
 * petit. null laisse la ligne au renouvellement normal. */
function OpexAirUpgradeFloor(line, catalog)
{
  if ((("airMonthlyPax" in line) && line.airMonthlyPax > 0) || !OpexAirUpgradeGrown(line)) return null;
  local mailCargo = ("mailCargo" in catalog) ? catalog.mailCargo : -1;
  local floor = { speed = 0, capacity = 0, mail = 0, date = 0, known = {} };
  for (local i = 0; i < line.vehicles.len(); i++) {
    local v = line.vehicles[i];
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, catalog.paxCargo) <= 0) continue;
    local e = AIVehicle.GetEngineType(v);
    if (e in floor.known) continue;
    local mail = mailCargo >= 0 ? AIVehicle.GetCapacity(v, mailCargo) : 0;
    floor.known.rawset(e, mail);
    if (mail > floor.mail) floor.mail = mail;
    if (AIEngine.GetMaxSpeed(e) > floor.speed) floor.speed = AIEngine.GetMaxSpeed(e);
    if (AIEngine.GetCapacity(e) > floor.capacity) floor.capacity = AIEngine.GetCapacity(e);
    local date = AIEngine.GetDesignDate(e);
    if (floor.known.len() == 1 || date < floor.date) floor.date = date;
  }
  return floor;
}

/* Gros avion au moins aussi rapide et aussi grand que ce plancher ; newer : et plus recent que le plus vieux
 * modele. Comme pour une ouverture, on estime la soute postale d'un modele jamais achete. */
function OpexAirUpgradeFits(plane, floor, newer)
{
  if (!plane.isBig || plane.speed < floor.speed || plane.capacity < floor.capacity
      || (newer && AIEngine.GetDesignDate(plane.id) <= floor.date)) return false;
  local mail = OpexAirColdStartMailCapacity(plane.capacity);
  if (plane.id in floor.known) mail = floor.known[plane.id];
  else if (plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED) mail = OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id].mail;
  return mail >= floor.mail;
}

/* Un modele arrive en vente apres l'annee since peut moderniser la ligne qui a ce plancher. */
function OpexAirUpgradeNewer(floor, since)
{
  for (local i = 0; floor != null && i < AIR_UPGRADE.engines.len(); i++) {
    local plane = AIR_UPGRADE.engines[i];
    if (AIR_UPGRADE.onSale[plane.id] > since && OpexAirUpgradeFits(plane, floor, true)) return true;
  }
  return false;
}

/* Meilleur echange de la ligne, meme perdant, ou null s'il n'y en a aucun. Le modele est ramene a la
 * recette reelle de l'an dernier, jamais au-dessus de lui-meme ; line.airMonthlyPax, fige a la
 * construction, n'est pas lu. Le renouvellement sur place ou le plancher de la ligne servent de reference. Seul
 * compte le gain au-dela de lui. */
function OpexAirUpgradeQuote(owner, line, recA, recB)
{
  if (recA == null || recB == null || !OpexAirUpgradeOpens(recA) || !OpexAirUpgradeOpens(recB)) return null;
  local catalog = owner._catalog;
  local pax = catalog.paxCargo;
  local mail = ("mailCargo" in catalog) ? catalog.mailCargo : -1;
  local fleet = OpexAirUpgradeFleet(owner, line, pax);
  local n = fleet.planes.len();
  local waits = OpexAirUpgradeWaitsFleet(line);
  local floor = waits ? null : OpexAirUpgradeFloor(line, catalog);
  if (n == 0 || fleet.seen == 0 || (recA.options.len() == 0 && recB.options.len() == 0 && !waits
      && !OpexAirUpgradeNewer(floor, -1))) return null;
  local others = OpexAirUpgradeOthers(owner, line);
  local siteA = { anchor = recA.now.tile, stationId = recA.station.sid };
  local siteB = { anchor = recB.now.tile, stationId = recB.station.sid };
  local ctx = {
    catalog = catalog, arm = ("airRouteKind" in line) ? line.airRouteKind : "hubhub",
    stationA = recA.station, stationB = recB.station, fleet = fleet, floor = floor,
    first = null, ratio = 1.0, net = 0.0, current = {}, date = AIDate.GetCurrentDate(),
    serviceA = OpexAirExistingStationService(catalog, siteA, others),
    serviceB = OpexAirExistingStationService(catalog, siteB, others),
    paxA = OpexAirExistingStationRating(siteA, true, pax), paxB = OpexAirExistingStationRating(siteB, true, pax),
    mailA = OpexAirExistingStationRating(siteA, true, mail), mailB = OpexAirExistingStationRating(siteB, true, mail)
  };
  local now = OpexAirUpgradePlan(ctx, recA.now, recB.now);
  local revenue = 0.0;
  local net = 0.0;
  for (local k = 0; k < fleet.engines.len(); k++) {
    local plane = OpexAirUpgradePlane(fleet.engines[k].id);
    local eco = OpexAirEngineEconomics(catalog, now, plane, n, true);
    ctx.current.rawset(plane.id, { plane = plane, eco = eco });
    if (eco == null) return null;
    revenue += eco.rawRevenueAnnual.tofloat() * fleet.engines[k].count / n;
    net += (eco.rawRevenueAnnual - eco.rawCannibalLossAnnual).tofloat() * fleet.engines[k].count / n;
  }
  if (revenue <= 0.0) return null;
  local ratio = fleet.revenue.tofloat() * n / (fleet.seen * revenue);
  if (ratio <= 0.0) return null;
  ctx.ratio = ratio > 1.0 ? 1.0 : ratio;
  ctx.net = net;
  local stay = OpexAirUpgradeBest(ctx, now, recA.now, recB.now, false);
  local stayGain = stay != null && stay.gain > 0 ? stay.gain : 0;
  local stayCapital = stay != null && stay.gain > 0 ? stay.capital : 0;
  local best = null;
  for (local i = -1; i < recA.options.len(); i++) {
    local a = i < 0 ? recA.now : recA.options[i];
    if (!OpexAirAirportAcceptsPlane(a.type, AIAirport.PT_BIG_PLANE)) continue;
    for (local j = -1; j < recB.options.len(); j++) {
      local b = j < 0 ? recB.now : recB.options[j];
      if (!OpexAirAirportAcceptsPlane(b.type, AIAirport.PT_BIG_PLANE)) continue;
      local works = i >= 0 || j >= 0;
      if (!works && ((!waits && floor == null) || stay == null || !stay.plane.isBig)) continue;
      local found = works ? OpexAirUpgradeBest(ctx, OpexAirUpgradePlan(ctx, a, b), a, b, true) : stay;
      if (found == null) continue;
      local gain = works ? found.gain - stayGain : found.gain;
      if (best != null && gain <= best.gain) continue;
      best = { found = found, gain = gain, capital = works ? found.capital - stayCapital : found.capital,
               a = i < 0 ? null : a, b = j < 0 ? null : b };
    }
  }
  if (best == null) return null;
  local cost = (best.a != null ? best.a.cost : 0) + (best.b != null ? best.b.cost : 0);
  local quote = {
    lineId = line.lineId, month = OpexAirUpgradeMonth(), side = 0,
    to = [best.a != null ? clone best.a : null, best.b != null ? clone best.b : null],
    plane = best.found.plane, planes = best.found.fresh, gain = best.gain, capital = best.capital,
    outlay = cost + best.found.fresh * best.found.plane.price, score = 0
  };
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_QUOTE", "line=" + line.lineId + " sa=" + siteA.stationId + " sb=" + siteB.stationId
      + " n=" + n + " seen=" + fleet.seen + " ratio=" + ratio + " stay=" + stayGain + " gain=" + best.gain
      + " capital=" + best.capital + " outlay=" + quote.outlay
      + " engine=" + quote.plane.id + " type_a=" + (best.a != null ? best.a.type : -1)
      + " type_b=" + (best.b != null ? best.b.type : -1)
      + " pax=" + (best.a != null ? best.a : recA.now).pax + "/" + (best.b != null ? best.b : recB.now).pax
      + " was=" + recA.now.pax + "/" + recB.now.pax + " bare=" + (best.a != null && best.a.bare ? 1 : 0)
      + "/" + (best.b != null && best.b.bare ? 1 : 0) + " floor=" + (floor != null ? floor.capacity : -1));
  return quote;
}

/* Lecture annuelle ------------------------------------------------------------------------ */

function OpexAirUpgradeEligible(line)
{
  return line != null && ("mode" in line) && line.mode == "air" && ("lineId" in line)
      && ("vehicles" in line) && line.vehicles != null && line.vehicles.len() > 0
      && !(("scrapping" in line) && line.scrapping) && !(line in AIR_PICKUP_ARMED)
      && AIAirport.IsAirportTile(line.stationA) && AIAirport.IsAirportTile(line.stationB);
}

function OpexAirUpgradeGrown(line)
{
  return (OpexAirLineStationId(line, 0) in AIR_UPGRADE.grown) || (OpexAirLineStationId(line, 1) in AIR_UPGRADE.grown);
}

/* Une gare agrandie ici a laisse a la ligne ses avions lents : elle passe d'un coup aux gros. Entre deux
 * aeroports deja grands, le renouvellement normal choisit sinon le modele. */
function OpexAirUpgradeWaitsFleet(line)
{
  if (!OpexAirUpgradeGrown(line)) return false;
  for (local i = 0; i < line.vehicles.len(); i++) {
    if (AIVehicle.IsValidVehicle(line.vehicles[i])
        && AIEngine.GetPlaneType(AIVehicle.GetEngineType(line.vehicles[i])) != AIAirport.PT_BIG_PLANE) return true;
  }
  return false;
}

function OpexAirUpgradeTypeInfo(memo, tile)
{
  local type = AIAirport.GetAirportType(tile);
  if (!(type in memo)) memo.rawset(type, {
    big = OpexAirAirportAcceptsPlane(type, AIAirport.PT_BIG_PLANE),
    larger = OpexAirUpgradeTypes(type).len() > 0 });
  return memo[type];
}

/* File de l'annee : lignes a agrandir, a finir ou a moderniser. Une ligne a moderniser dont le devis a perdu
 * attend un modele arrive depuis. Vide, sans rien lire de plus, tant qu'aucun gros avion n'existe. */
function OpexAirUpgradeOpenYear(owner, year)
{
  local st = AIR_UPGRADE;
  st.year = year;
  st.renew = -1;
  st.queue = [];
  st.sites = {};
  st.quotes = [];
  st.refused = {};
  st.engines = OpexAirUpgradeEngines(owner._catalog.paxCargo);
  local big = false;
  for (local i = 0; i < st.engines.len(); i++) {
    if (st.engines[i].isBig) big = true;
    if (!(st.engines[i].id in st.onSale)) st.onSale.rawset(st.engines[i].id, year);
  }
  if (!big) return;
  local memo = {};
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if (!OpexAirUpgradeEligible(line)) continue;
    local a = OpexAirUpgradeTypeInfo(memo, line.stationA);
    local b = OpexAirUpgradeTypeInfo(memo, line.stationB);
    if ((a.big || a.larger) && (b.big || b.larger)
        && (a.larger || b.larger || OpexAirUpgradeWaitsFleet(line)
            || OpexAirUpgradeNewer(OpexAirUpgradeFloor(line, owner._catalog),
                line.lineId in st.judged ? st.judged[line.lineId] : -1))) st.queue.append(line.lineId);
  }
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_OPEN", "year=" + year + " lines=" + st.queue.len()
      + " engines=" + st.engines.len());
}

/* Fiche de gare perimee : aeroport change, terrain nivele ou emplacement perdu. */
function OpexAirUpgradeReread(sid)
{
  if (sid in AIR_UPGRADE.sites) delete AIR_UPGRADE.sites[sid];
}

/* Remettre une ligne a chiffrer, sur les fiches de gare encore justes. */
function OpexAirUpgradeRequeue(line, first = false, removed = false)
{
  local st = AIR_UPGRADE;
  // One quote per line. Choose has already removed the stale winner.
  if (!removed) for (local i = st.quotes.len() - 1; i >= 0; i--) {
    if (st.quotes[i].lineId == line.lineId) st.quotes.remove(i);
  }
  if (!OpexAirUpgradeEligible(line)) return;
  for (local i = 0; i < st.queue.len(); i++) {
    if (st.queue[i] != line.lineId) continue;
    if (!first) return;
    st.queue.remove(i);
    break;
  }
  if (first) {
    st.renew = line.lineId;
    st.queue.insert(0, line.lineId);
  } else st.queue.append(line.lineId);
}

/* Une gare (1) ou un devis (2) par passe. */
function OpexAirUpgradeScan(owner)
{
  local st = AIR_UPGRADE;
  local line = owner._findLineById(st.queue[0]);
  if (!OpexAirUpgradeEligible(line)) {
    st.renew = -1;
    st.queue.remove(0);
    return AIR_UPGRADE_IDLE;
  }
  local records = [];
  for (local side = 0; side < AIR_UPGRADE_ENDS; side++) {
    local sid = OpexAirLineStationId(line, side);
    if (!(sid in st.sites)) {
      st.sites.rawset(sid, OpexAirUpgradeRecord(owner, sid));
      return AIR_UPGRADE_SITE;
    }
    records.append(st.sites[sid]);
  }
  st.renew = -1;
  st.queue.remove(0);
  local quote = OpexAirUpgradeQuote(owner, line, records[0], records[1]);
  if (quote != null && quote.gain > 0) {
    st.quotes.append(quote);
    if (st.retry) st.choose = true; // apres refus seulement, jamais apres un choix
  }
  else if (quote != null) st.judged.rawset(line.lineId, st.year);
  if (quote == null && DECISION_LOG) OpexDecide("AIR_UPGRADE_NONE", "line=" + line.lineId
      + " sites=" + (records[0] != null ? records[0].options.len() : -1)
      + "/" + (records[1] != null ? records[1].options.len() : -1)
      + " sa=" + OpexAirLineStationId(line, 0) + " sb=" + OpexAirLineStationId(line, 1)
      + " seen=" + OpexAirUpgradeFleet(owner, line, owner._catalog.paxCargo).seen
      + " age=" + (("year" in line) ? AIDate.GetYear(AIDate.GetCurrentDate()) - line.year : -1)
      + " type_a=" + AIAirport.GetAirportType(line.stationA) + " type_b=" + AIAirport.GetAirportType(line.stationB));
  return AIR_UPGRADE_QUOTE;
}

/* Devis d'un mois passe : la caisse et la flotte ont bouge, le refaire. Ses gares ne sont relues que
 * si leur emplacement ne tient plus. */
function OpexAirUpgradeRenew(owner, line, quote)
{
  for (local side = 0; side < AIR_UPGRADE_ENDS; side++) {
    local to = quote.to[side];
    if (to == null) continue;
    local sid = OpexAirLineStationId(line, side);
    local station = OpexAirUpgradeStation(sid);
    if (to.level || station == null || station.anchor < 0
        || OpexAirUpgradeProof(owner, station, to) != null) OpexAirUpgradeReread(sid);
  }
  OpexAirUpgradeRequeue(line, AIR_UPGRADE.early, true);
}

/* Choix du mois : le meilleur devis que paie la caisse laissee par les projets, un mois de charges
 * garde. Les devis ont des ages differents : tous sont classes sur l'echelle des projets du jour. Rien
 * n'est lance tant que la compagnie economise pour un projet mieux classe. */
function OpexAirUpgradeChoose(owner)
{
  local st = AIR_UPGRADE;
  local purse = OpexIdlePurse(owner);
  local reserves = {};
  local kDec = OpexGetCachedDiscountFactor();
  if (kDec < 1) kDec = 1;
  local best = null;
  local at = -1;
  // No queue mutation before the winner is known.
  local quotes = st.quotes;
  local count = purse == null ? 0 : quotes.len();
  for (local i = 0; i < count; i++) {
    local quote = quotes[i];
    local engine = quote.plane.id;
    if (!(engine in reserves)) {
      if (quote.outlay > purse) continue;
      reserves.rawset(engine, OpexCityFeederCashReserve(engine));
    }
    if (quote.outlay + reserves[engine] > purse) continue;
    quote.score = OpexProjectScore(quote.gain, quote.capital > kDec ? quote.capital : kDec);
    if (best != null && (quote.score < best.score
        || (quote.score == best.score && quote.lineId > best.lineId))) continue;
    best = quote;
    at = i;
  }
  if (best != null && best.month != OpexAirUpgradeMonth()) {
    local line = owner._findLineById(best.lineId);
    st.quotes.remove(at);
    if (OpexAirUpgradeEligible(line)) OpexAirUpgradeRenew(owner, line, best);
    return;
  }
  st.choose = false;
  st.retry = false;
  local reason = null;
  if (best == null) reason = purse == null ? "unknown" : (st.quotes.len() == 0 ? "none" : "idle");
  else if (!OpexVehicleSlotAvailable(AIVehicle.VT_AIR, best.planes)) reason = "slots";
  else if (OpexIdleAwaited(owner, purse, best.score)) reason = "project";
  if (reason != null) {
    st.retry = st.early;
    if (DECISION_LOG) OpexDecide("AIR_UPGRADE_SKIP", "reason=" + reason + " quotes=" + st.quotes.len()
        + " purse=" + purse + (best != null ? " line=" + best.lineId + " outlay=" + best.outlay : ""));
    return;
  }
  st.quotes.remove(at);
  st.work = best;
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_PICK", "line=" + best.lineId + " engine=" + best.plane.id
      + " planes=" + best.planes + " outlay=" + best.outlay + " gain=" + best.gain + " score=" + best.score
      + " purse=" + purse);
}

/* Chantier ------------------------------------------------------------------------------- */

/* Argent de tout ce qui reste, un mois de charges garde. Au plus un refus par jour. */
function OpexAirUpgradePayable(owner, amount, engine)
{
  local today = AIDate.GetCurrentDate();
  if (AIR_UPGRADE.brokeDay == today) return false;
  local cash = OpexIdlePurse(owner); // le renouvellement a pu depenser depuis le choix
  if (cash != null && cash >= amount && cash >= amount + OpexCityFeederCashReserve(engine)) return true;
  AIR_UPGRADE.brokeDay = today;
  return false;
}

function OpexAirUpgradeRest(work)
{
  local rest = work.planes * work.plane.price;
  for (local i = 0; i < AIR_UPGRADE_ENDS; i++) {
    if (work.to[i] != null && !work.to[i].done) rest += work.to[i].cost;
  }
  return rest;
}

function OpexAirUpgradeNextEnd(work)
{
  for (local i = 0; i < AIR_UPGRADE_ENDS; i++) {
    if (work.to[i] != null && !work.to[i].done) return i;
  }
  return -1;
}

/* Abandon du chantier : ses aeroports deja faits restent, la ligne est rechiffree. */
function OpexAirUpgradeDrop(owner, reason)
{
  local st = AIR_UPGRADE;
  if (st.work == null) return;
  local lineId = st.work.lineId;
  local line = owner._findLineById(lineId);
  st.work = null;
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_DROP", "line=" + lineId + " reason=" + reason
      + (reason == "authority" && "authorityLog" in st ? st.authorityLog : "")
      + (reason == "road" && "roadLog" in st ? st.roadLog : ""));
  if (line != null) OpexAirUpgradeRequeue(line);
}

/* Preuve refusee avant la demolition : l'emplacement, ou la gare entiere si c'est la mairie qui
 * refuse ou un avion qui ne part pas, est ecarte pour l'annee. Rien d'autre n'est lance ce mois-ci :
 * des refus en serie ne coutent qu'une relecture par mois. */
function OpexAirUpgradeRefuse(owner, reason, sid, tile)
{
  OpexAirUpgradeDrop(owner, reason);
  OpexAirUpgradeReread(sid);
  if (reason == "authority" || reason == "month") AIR_UPGRADE.sites.rawset(sid, null);
  else AIR_UPGRADE.refused.rawset(tile, true);
}

/* Un aeroport charge a presque toujours un avion au sol : ferme, il n'en recoit plus et se vide.
 * L'etat est note avant la commande et oublie apres : une sauvegarde peut tomber pendant son attente. */
function OpexAirUpgradeClose(sid)
{
  AIR_UPGRADE.closed = sid;
  if (!AIStation.IsAirportClosed(sid)) AIStation.OpenCloseAirport(sid);
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_CLOSE", "line=" + AIR_UPGRADE.work.lineId + " station=" + sid);
}

/* Sans effet sur un aeroport neuf, ouvert, ni sur une gare qui n'en a plus. */
function OpexAirUpgradeReopen()
{
  if (AIR_UPGRADE.closed < 0) return;
  if (AIStation.IsAirportClosed(AIR_UPGRADE.closed) && !AIStation.OpenCloseAirport(AIR_UPGRADE.closed)) return;
  AIR_UPGRADE.closed = -1;
}

// CmdBuildAirport checks every explicit station ID, even on the old site.
function OpexAirUpgradeCanJoin()
{
  return AIGameSettings.GetValue("station.distant_join_stations") != 0;
}

function OpexAirUpgradeWork(owner)
{
  local work = AIR_UPGRADE.work;
  local line = owner._findLineById(work.lineId);
  if (!OpexAirUpgradeEligible(line)) {
    OpexAirUpgradeDrop(owner, "line");
    return;
  }
  // Un devis anterieur a la vente peut encore viser le hangar de retour.
  if (AIR_CAP_TURNOVER && OpexAirTurnoverLanding(owner)) {
    OpexAirUpgradeReopen();
    OpexAirUpgradeDrop(owner, "turnover");
    return;
  }
  // A depot order may still replace a plane between two work steps.
  if (OPEX_IDLE.scan != null) foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && OpexRenewPending(v)) return;
  }
  for (local i = 0; i < AIR_UPGRADE_ENDS; i++) { // tous les nivellements avant la premiere demolition
    if (work.to[i] == null || work.to[i].done || !work.to[i].level) continue;
    OpexAirUpgradeLevel(owner, work.to[i], OpexAirLineStationId(line, i));
    return;
  }
  local side = OpexAirUpgradeNextEnd(work);
  if (side >= 0) OpexAirUpgradeSwapStep(owner, line, side);
  else OpexAirUpgradeBuy(owner, line);
}

function OpexAirUpgradeLevel(owner, to, sid)
{
  local work = AIR_UPGRADE.work;
  if (!OpexAirUpgradePayable(owner, OpexAirUpgradeRest(work), work.plane.id)) return;
  local costs = AIAccounting();
  OpexAirInvalidateSiteValidity();
  local ok = OpexAirUpgradeShape(to.tile, to, to.z);
  OpexIdleSpent(costs.GetCosts());
  to.level = false;
  to.cost = AIAirport.GetPrice(to.type);
  OpexAirUpgradeReread(sid);
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_LEVEL", "line=" + work.lineId + " tile=" + to.tile
      + " ok=" + (ok ? 1 : 0) + " cost=" + costs.GetCosts()
      + ("ratingLog" in AIR_UPGRADE ? AIR_UPGRADE.ratingLog
        + " after=" + AITown.GetRating(AIStation.GetNearestTown(sid), AICompany.COMPANY_SELF) : "")
      + ("roadsBefore" in to ? OpexUpgradeRoadsRemoved(to) : ""));
  if (!ok) OpexAirUpgradeRefuse(owner, "level", sid, to.tile);
}

/* Argent, puis preuve des deux bouts : alors seulement l'aeroport ferme s'il a un avion au sol, et
 * l'echange, sur les memes preuves refaites, des qu'il n'en a plus. */
function OpexAirUpgradeSwapStep(owner, line, side)
{
  local work = AIR_UPGRADE.work;
  local clear = OpexAirUpgradeClearCost(side == 0 ? line.stationA : line.stationB, []);
  if (clear == null && AIR_UPGRADE.closed >= 0) return;
  if (!OpexAirUpgradePayable(owner, (clear != null ? clear : 0) + OpexAirUpgradeRest(work), work.plane.id)) {
    OpexAirUpgradeReopen();
    return;
  }
  local station = null;
  local beforeProof = OPEX_IDLE.purse;
  for (local i = 0; i < AIR_UPGRADE_ENDS; i++) {
    local to = work.to[i];
    if (to == null || to.done) continue;
    local sid = OpexAirLineStationId(line, i);
    local record = OpexAirUpgradeStation(sid);
    if (record == null || record.anchor < 0) {
      OpexAirUpgradeReread(sid);
      OpexAirUpgradeDrop(owner, "station");
      return;
    }
    local reason = OpexAirUpgradeProof(owner, record, to);
    if (reason != null) {
      OpexAirUpgradeRefuse(owner, reason, sid, to.tile);
      return;
    }
    if (i == side) station = record;
  }
  if (clear == null) {
    if (OpexAirUpgradeCanJoin()) OpexAirUpgradeClose(station.sid);
    return;
  }
  if (work.to[side].bare) clear = OpexAirUpgradeClearCost(station.anchor, station.leave);
  if (clear != null && (work.to[side].bare || beforeProof != OPEX_IDLE.purse)
      && !OpexAirUpgradePayable(owner, clear + OpexAirUpgradeRest(work), work.plane.id)) {
    OpexAirUpgradeReopen();
    return;
  }
  if (clear != null) OpexAirUpgradeSwap(owner, station, work.to[side]);
}

/* null : l'emplacement est prouve, l'ancien aeroport etant encore debout. Le moteur refuse alors
 * toujours ; la cause dit jusqu'ou il est alle (CmdBuildAirport : mairie, type, terrain, voisinage,
 * etalement). Le reste est verifie ici. */
function OpexAirUpgradeProof(owner, station, to)
{
  local ground = station;
  if (to.bare) {
    OpexAirUpgradeSplitStops(owner, station);
    ground = { pieces = station.keep }; // une desserte ouverte depuis le devis compte aussi
  }
  if (!OpexAirUpgradeInBox(to.tile, OpexAirUpgradeKeepBox(ground, to,
      AIGameSettings.GetValue("station.station_spread")))) return "spread";
  if (AITile.GetClosestTown(to.tile) != station.town.id) return "town";
  if (!OpexAirUpgradeApart(to.tile, to, station.sid)) return "contact";
  if (to.over) {
    local area = AITileList();
    local x = AIMap.GetTileX(to.tile);
    local y = AIMap.GetTileY(to.tile);
    OpexAirUpgradeRect(area, x, y, x + to.width - 1, y + to.height - 1, true);
    OpexAirUpgradeRect(area, station.x, station.y,
        station.x + station.width - 1, station.y + station.height - 1, false);
    if (!OpexAirUpgradeBad(area, AITile.GetMaxHeight(station.anchor)).IsEmpty()
        || !OpexAirRankedFlat(to.tile, to) || !OpexAirUpgradeClears(area)) return "ground";
  }
  local answer = OpexAirUpgradeTry(to.tile, to.type, station.sid);
  if (answer == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
    local trees = AIAccounting();
    OpexBoostTownRating(station.town.id, AIR_UPGRADE_TREE_TARGET, AIR_UPGRADE_TREE_BUDGET);
    OpexIdleSpent(trees.GetCosts());
    answer = OpexAirUpgradeTry(to.tile, to.type, station.sid);
  }
  if (answer == AIError.ERR_LOCAL_AUTHORITY_REFUSES) return "authority";
  if (to.over) return answer == AIError.ERR_AREA_NOT_CLEAR || answer == AIError.ERR_VEHICLE_IN_THE_WAY
      ? null : "engine_" + answer; // l'ancien aeroport, ou l'avion qui s'y trouve
  if (answer == AIStation.ERR_STATION_TOO_CLOSE_TO_ANOTHER_STATION
      || answer == AIError.ERR_STATION_TOO_SPREAD_OUT
      || (answer == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN
          && AIGameSettings.GetValue("economy.station_noise_level") == 0)) return null;
  return "engine_" + answer;
}

/* Echange : le ticket d'abord, une sauvegarde peut tomber entre deux commandes. */
function OpexAirUpgradeSwap(owner, station, to)
{
  local st = AIR_UPGRADE;
  local tick = AIController.GetTick();
  st.ticket = { sid = station.sid, from = station.anchor, fromType = station.type, to = to.tile, type = to.type,
    bare = to.bare ? 1 : 0 };
  local costs = AIAccounting();
  local bared = true;
  for (local i = 0; to.bare && bared && i < station.leave.len(); i++)
    bared = OpexAirUpgradeCanJoin() && AIRoad.RemoveRoadStation(station.leave[i]);
  if (bared && OpexAirUpgradeCanJoin()) AIAirport.RemoveAirport(station.anchor);
  if (AIAirport.IsAirportTile(station.anchor)) { // un avion vient de se poser, ou un vehicule occupe un arret
    OpexIdleSpent(costs.GetCosts()); // arrets deja retires
    OpexAirUpgradeStops(owner, station);
    st.ticket = null;
    return;
  }
  local built = OpexAirUpgradeBuild(station.sid, to.tile, to.type);
  local paid = costs.GetCosts(); // terrain et fondations compris
  OpexIdleSpent(paid);
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_SWAP", "line=" + st.work.lineId + " station=" + station.sid
      + " town=" + station.town.id + " from=" + station.anchor + " old=" + station.type + " to=" + to.tile
      + " type=" + to.type + " over=" + (to.over ? 1 : 0) + " bare=" + (to.bare ? station.leave.len() : -1)
      + " kept=" + (to.bare ? station.keep.len() : station.pieces.len())
      + " ok=" + (built ? 1 : 0)
      + " cost=" + paid + " ticks=" + (AIController.GetTick() - tick)
      + ("roadsBefore" in to ? OpexUpgradeRoadsRemoved(to) : ""));
  if (!built) {
    if ("remove" in st.ticket) {
      st.ticket.since <- OpexAirUpgradeMonth();
      st.ticket.tried <- st.ticket.since;
    }
    st.refused.rawset(to.tile, true);
    OpexAirUpgradeRescue(owner, owner._lines, false);
    return;
  }
  to.done = true;
  st.work.month = OpexAirUpgradeMonth();
  OpexAirUpgradeRelink(owner, owner._lines);
}

function OpexAirUpgradeBuild(sid, tile, type)
{
  local ticket = AIR_UPGRADE.ticket;
  if (!OpexAirUpgradeCanJoin() || "remove" in ticket || AIAirport.IsAirportTile(tile)) return false;
  // Save peut intervenir pendant la commande, avant la lecture de la gare.
  ticket.placing <- tile;
  local built = AIAirport.BuildAirport(tile, type, sid);
  if (!built && AIError.GetLastError() == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
    OpexBoostTownRating(AIStation.GetNearestTown(sid), AIR_UPGRADE_TREE_TARGET, AIR_UPGRADE_TREE_BUDGET);
    built = AIAirport.BuildAirport(tile, type, sid);
  }
  if (!built || !AIAirport.IsAirportTile(tile)) { delete ticket.placing; return false; }
  if (AIStation.GetStationID(tile) == sid) { delete ticket.placing; return true; }
  OpexAirUpgradeUndo(ticket);
  return false;
}

function OpexAirUpgradeUndo(ticket)
{
  if ("placing" in ticket) {
    local tile = ticket.placing;
    if (AIAirport.IsAirportTile(tile) && AIStation.GetStationID(tile) != ticket.sid
        && AICompany.IsMine(AITile.GetOwner(tile))) {
      ticket.remove <- tile;
      ticket.wrong <- AIStation.GetStationID(tile);
    }
    delete ticket.placing;
  }
  if (!("remove" in ticket)) return true;
  local tile = ticket.remove;
  if (AIAirport.IsAirportTile(tile)) {
    if (AIStation.GetStationID(tile) != ticket.wrong || !AICompany.IsMine(AITile.GetOwner(tile))) return false;
    AIAirport.RemoveAirport(tile);
    if (AIAirport.IsAirportTile(tile)) return false;
  }
  delete ticket.remove;
  delete ticket.wrong;
  return true;
}

/* Arrets joints neufs autour de l'aeroport de la gare, choisis comme ceux d'une ligne neuve, quand
 * l'echange ouvert a enleve les anciens. Batir sur un terrain boise a pu nous faire mal voir de la mairie :
 * le choix des arrets les essaie d'abord, et une mairie qui refuse l'essai n'en laisserait aucun. */
function OpexAirUpgradeStops(owner, station)
{
  if (AIR_UPGRADE.ticket.bare == 0 || !OpexAirUpgradeCanJoin()) return;
  local costs = AIAccounting();
  local rating = AITown.GetRating(station.town.id, AICompany.COMPANY_SELF);
  if (rating == AITown.TOWN_RATING_APPALLING || rating == AITown.TOWN_RATING_VERY_POOR)
    OpexBoostTownRating(station.town.id, AIR_UPGRADE_TREE_TARGET, AIR_UPGRADE_TREE_BUDGET);
  local catalog = owner._catalog;
  OpexAirBuildJoinedStops(station.anchor, station.sid, station, station.town,
      catalog.paxCargo >= 0 ? catalog.paxCargo : OpexAirDemandPaxCargo());
  if ("_idleBaseOutcome" in OpexAI) OpexIdleSpent(costs.GetCosts());
}

/* Une tuile de l'ancien aeroport, telle que les lignes la designent. */
function OpexAirUpgradeInside(tile, ticket)
{
  if (typeof tile != "integer" || !AIMap.IsValidTile(tile)) return false;
  local dx = AIMap.GetTileX(tile) - AIMap.GetTileX(ticket.from);
  local dy = AIMap.GetTileY(tile) - AIMap.GetTileY(ticket.from);
  return dx >= 0 && dy >= 0 && dx < AIAirport.GetAirportWidth(ticket.fromType)
      && dy < AIAirport.GetAirportHeight(ticket.fromType);
}

/* Lignes de tout mode qui designent l'ancien aeroport : les lignes aeriennes par stationA et
 * stationB, les dessertes de bus par originB. */
function OpexAirUpgradeTouched(lines, ticket)
{
  local out = [];
  local keys = ["stationA", "stationB", "originA", "originB"];
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (typeof line != "table") continue;
    for (local k = 0; k < keys.len(); k++) {
      if (!(keys[k] in line) || !OpexAirUpgradeInside(line[keys[k]], ticket)) continue;
      out.append(line);
      break;
    }
  }
  return out;
}

/* La gare a un aeroport : les lignes suivent sa nouvelle tuile, les caches oublient l'ancienne. */
function OpexAirUpgradeRelink(owner, lines)
{
  local st = AIR_UPGRADE;
  local ticket = st.ticket;
  local live = lines == owner._lines;
  local station = OpexAirUpgradeStation(ticket.sid);
  local anchor = station.anchor;
  local touched = OpexAirUpgradeTouched(lines, ticket);
  local keys = ["stationA", "stationB", "originA", "originB"];
  for (local i = 0; i < touched.len(); i++) {
    local line = touched[i];
    if (live) OpexDropFleetProjection(owner, line);
    for (local k = 0; k < keys.len(); k++) {
      if ((keys[k] in line) && OpexAirUpgradeInside(line[keys[k]], ticket)) line[keys[k]] = anchor;
    }
    if (("mode" in line) && line.mode == "air") line.distance <- OpexFlightDistance(line.stationA, line.stationB);
  }
  OpexAirUpgradeStops(owner, station);
  st.ticket = null; // une sauvegarde trouve desormais des lignes a jour
  OpexAirUpgradeReopen();
  if (station.type != ticket.fromType) st.grown.rawset(ticket.sid, true);
  if (!live) return;
  OpexAirUpgradeReread(ticket.sid);
  for (local i = 0; i < touched.len(); i++) { // une voisine de la gare gagne un bout deja grand
    if (OpexAirUpgradeEligible(touched[i]) && (st.work == null || st.work.lineId != touched[i].lineId))
      OpexAirUpgradeRequeue(touched[i]);
  }
  OPEX_AIR_CAT_STATION_REV.rawset(ticket.sid,
      (ticket.sid in OPEX_AIR_CAT_STATION_REV ? OPEX_AIR_CAT_STATION_REV[ticket.sid] : 0) + 1);
  if (ticket.sid in OPEX_AIR_HUB_DELAY_STATE) delete OPEX_AIR_HUB_DELAY_STATE[ticket.sid];
  OpexAirInvalidateEndpointGeo();
  OpexAirInvalidateSiteValidity();
  OpexAirServedInvalidate();
  ::AIR_CADENCE_SUM_INDEX = null;
  if (LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
  if (owner._projects != null) owner._projects.rawset("selectionStale", true);
  owner._bumpLayerRevision("lines", false);
}

/* Repli ---------------------------------------------------------------------------------- */

/* Un essai par jour jusqu'a la fin du mois suivant.
 * Une gare vide peut disparaitre avant cette derniere chance. */
const AIR_UPGRADE_RETRY_MONTHS = 1;

function OpexAirUpgradeRescue(owner, lines, loading)
{
  local st = AIR_UPGRADE;
  local ticket = st.ticket;
  if ("oldStop" in ticket && AIStation.GetStationID(ticket.oldStop) == ticket.sid) {
    OpexAirFollowWait(owner, ticket, loading);
    return;
  }
  local day = AIDate.GetCurrentDate();
  if ("triedDay" in ticket && ticket.triedDay == day && ("remove" in ticket || AIStation.IsValidStation(ticket.sid))) return;
  local month = AIDate.GetYear(day) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(day);
  if (!("since" in ticket)) ticket.since <- month;
  local station = OpexAirUpgradeStation(ticket.sid);
  /* Sauvegarde pendant la repose des arrets : les lignes peuvent deja
   * pointer sur le nouvel aeroport, hors de l'ancienne emprise. */
  local rebuilt = loading && station != null && station.anchor == ticket.to && station.type == ticket.type;
  if ("placing" in ticket || "remove" in ticket) {
    local undo = AIAccounting();
    local clear = OpexAirUpgradeUndo(ticket);
    if ("_idleBaseOutcome" in OpexAI) OpexIdleSpent(undo.GetCosts());
    if (!clear) {
      ticket.triedDay <- day;
      if (!loading && !("abandoned" in ticket) && (station == null || month > ticket.since + AIR_UPGRADE_RETRY_MONTHS))
        OpexAirUpgradeAbandon(owner, lines);
      return;
    }
    if ("abandoned" in ticket) { st.ticket = null; return; }
  }
  if (station == null || (!rebuilt && OpexAirUpgradeOrphaned(lines, ticket)) || (station.anchor < 0 && month > ticket.since + AIR_UPGRADE_RETRY_MONTHS)) {
    if (!loading) OpexAirUpgradeAbandon(owner, lines);
    return;
  }
  if (station.anchor < 0) {
    // A switch after demolition also rules out the fallback sites.
    if (!OpexAirUpgradeCanJoin()) { ticket.triedDay <- day; return; }
    // Une autre construction a pu occuper le creneau pendant la panne.
    local airports = AIStationList(AIStation.STATION_AIRPORT);
    for (local sid = airports.Begin(); !airports.IsEnd(); sid = airports.Next()) {
      if (AIStation.GetNearestTown(sid) != station.town.id) continue;
      ticket.triedDay <- day;
      return;
    }
    local costs = AIAccounting();
    OpexAirInvalidateSiteValidity();
    local ok = OpexAirUpgradeBuild(ticket.sid, ticket.to, ticket.type);
    if (!ok && !("remove" in ticket) && AIAirport.IsValidAirportType(ticket.fromType))
      ok = OpexAirUpgradeBuild(ticket.sid, ticket.from, ticket.fromType);
    if (!ok && !("remove" in ticket)) ok = OpexAirUpgradeAnywhere(owner, station, ticket, month);
    if ("_idleBaseOutcome" in OpexAI) OpexIdleSpent(costs.GetCosts());
    if (DECISION_LOG) OpexDecide("AIR_UPGRADE_RESCUE", "station=" + ticket.sid + " ok=" + (ok ? 1 : 0)
        + " loading=" + (loading ? 1 : 0) + " cost=" + costs.GetCosts());
    if (!ok) { ticket.triedDay <- day; return; }
  }
  OpexAirUpgradeRelink(owner, lines);
  // Reprendre uniquement le devis dont le bout a effectivement ete pose.
  if (loading && st.work != null && AIAirport.IsAirportTile(ticket.to)
      && AIStation.GetStationID(ticket.to) == ticket.sid && AIAirport.GetAirportType(ticket.to) == ticket.type) {
    foreach (end in st.work.to) if (end != null && end.tile == ticket.to) {
      end.done = true;
      st.work.month = OpexAirUpgradeMonth();
      return;
    }
  }
  OpexAirUpgradeDrop(owner, "rescue");
}

function OpexAirUpgradeAnywhere(owner, station, ticket, month)
{
  local catalog = owner._catalog;
  local pax = catalog.paxCargo >= 0 ? catalog.paxCargo : OpexAirDemandPaxCargo();
  // Cache reconstructible, hors sauvegarde. Ne pas rescanner la ville pour
  // detecter les changements de terrain. Les deux poses directes restent quotidiennes.
  local spread = AIGameSettings.GetValue("station.station_spread");
  local memo = "fallback" in AIR_UPGRADE ? AIR_UPGRADE.fallback : null;
  local pieces = station.pieces;
  if (memo != null && memo.ticket == ticket && memo.month == month && memo.pax == pax
      && memo.town == station.town.id && memo.spread == spread && memo.pieces.len() == pieces.len()) {
    foreach (i, tile in pieces) if (tile != memo.pieces[i]) { memo = null; break; }
  } else memo = null;
  if (memo == null) {
    memo = { ticket = ticket, month = month, pax = pax, town = station.town.id,
             spread = spread, pieces = pieces, sites = {} };
    AIR_UPGRADE.fallback <- memo;
  }
  local types = OpexAirUpgradeTypes(ticket.fromType);
  if (AIAirport.IsValidAirportType(ticket.fromType)) types.append({ type = ticket.fromType,
      width = AIAirport.GetAirportWidth(ticket.fromType), height = AIAirport.GetAirportHeight(ticket.fromType) });
  for (local i = 0; i < types.len(); i++) {
    local airport = types[i];
    local type = airport.type;
    if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < AIAirport.GetPrice(type)) continue;
    // Un type nouvellement disponible ou payable a droit a sa premiere recherche.
    local cached = type in memo.sites;
    if (!cached) memo.sites.rawset(type, OpexAirUpgradeSite(station, airport, pax));
    local site = memo.sites[type];
    if (site == null) continue;
    if (cached && (!OpexAirUpgradeApart(site.tile, airport, station.sid)
        || !OpexAirFootprintCheapOkNative(site.tile, airport))) continue;
    if ((!site.level || OpexAirUpgradeShape(site.tile, airport, site.z))
        && OpexAirUpgradeBuild(station.sid, site.tile, type)) return true;
    // La prochaine recherche doit exclure cette tuile. Seul un echec de recherche reste en cache.
    delete memo.sites[type];
    if ("remove" in ticket) return false;
    AIR_UPGRADE.refused.rawset(site.tile, true);
  }
  return false;
}

/* Une gare effacee perd ses ordres, et son numero peut resservir : aucun avion vivant de ses lignes
 * n'a plus deux ordres. */
function OpexAirUpgradeOrphaned(lines, ticket)
{
  local touched = OpexAirUpgradeTouched(lines, ticket);
  for (local i = 0; i < touched.len(); i++) {
    local line = touched[i];
    if (!("mode" in line) || line.mode != "air" || !("vehicles" in line) || line.vehicles == null) continue;
    for (local k = 0; k < line.vehicles.len(); k++) {
      if (AIVehicle.IsValidVehicle(line.vehicles[k]) && AIOrder.GetOrderCount(line.vehicles[k]) > 1) return false;
    }
  }
  return true;
}

function OpexAirUpgradeAbandon(owner, lines)
{
  local st = AIR_UPGRADE;
  local touched = OpexAirUpgradeTouched(lines, st.ticket);
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_ABANDON", "station=" + st.ticket.sid + " lines=" + touched.len()
      + " loading=0");
  foreach (line in touched) {
    line.airSwapFailed <- true;
    owner._triggerScrapLine(line, "airport_upgrade");
  }
  if ("remove" in st.ticket) st.ticket.abandoned <- true;
  else st.ticket = null;
  st.work = null;
}

/* Flotte --------------------------------------------------------------------------------- */

/* Les deux bouts acceptent le nouvel avion : un neuf par passe, et l'ancien qu'il remplace decharge
 * puis part a la vente. Hangars A et B en alternance. */
function OpexAirUpgradeBuy(owner, line)
{
  local st = AIR_UPGRADE;
  local work = st.work;
  local engine = work.plane.id;
  local pax = owner._catalog.paxCargo;
  local fleet = OpexAirUpgradeFleet(owner, line, pax);
  // Seul le premier ancien et le dernier jumeau servent au remplacement.
  local old = -1;
  local twin = -1;
  foreach (v in fleet.planes) {
    if (AIVehicle.GetEngineType(v) == engine) twin = v;
    else if (old < 0) old = v;
  }
  if (old < 0 || !AIEngine.IsBuildable(engine)) {
    if (twin >= 0) OpexAirUpgradeRefresh(owner, line, fleet.planes, twin, work.plane);
    if (old >= 0) OpexAirUpgradeDrop(owner, "engine");
    st.work = null;
    return;
  }
  local price = AIEngine.GetPrice(engine);
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1) || !OpexAirUpgradePayable(owner, price, engine)) {
    // Same grace period as the works. A permanent fleet limit must not
    // monopolise the only work slot after both airports have reopened.
    if (st.month > work.month + 1) OpexAirUpgradeDrop(owner, "fleet_wait");
    return;
  }
  local side = work.side;
  work.side = 1 - side;
  local costs = AIAccounting();
  local plane = AIVehicle.BuildVehicleWithRefit(
      AIAirport.GetHangarOfAirport(side == 0 ? line.stationA : line.stationB), engine, pax);
  if (!AIVehicle.IsValidVehicle(plane)) {
    OpexAirUpgradeDrop(owner, "plane");
    return;
  }
  OpexIdleTrack(owner, plane);
  local model = AIR_HANGAR_ORDERS && OpexAhoRoute(old) ? old : twin;
  local ok = model >= 0 ? AIOrder.ShareOrders(plane, model) : OpexAirPickupOrdinaryOrders(plane, line);
  if (ok && side == 1) AIOrder.SkipToOrder(plane, 1);
  if (!ok || !AIVehicle.StartStopVehicle(plane)) {
    OpexIdleDiscard(owner, plane);
    OpexIdleSpent(costs.GetCosts());
    OpexAirUpgradeDrop(owner, "orders");
    return;
  }
  OpexIdleSpent(costs.GetCosts());
  local today = AIDate.GetCurrentDate();
  OpexDropFleetProjection(owner, line);
  local vehicles = line.vehicles;
  vehicles.append(plane);
  work.month = OpexAirUpgradeMonth();
  for (local i = 0; i < vehicles.len(); i++) {
    if (vehicles[i] != old) continue;
    vehicles.remove(i);
    break;
  }
  if (("vehicle" in line) && line.vehicle == old) line.vehicle = plane;
  line.refleetEngine <- engine;
  line.lastAirFleetDate <- today;
  delete owner._vehiclesToRetire[plane];
  owner._vehiclesToRetire.rawset(old,
      { lineId = line.lineId, mandatory = true, startedDate = today, lastSendDate = today, attempts = 1 });
  OpexAirUnloadBeforeHangar(line, old);
  /* Ordres de vidage refuses : l'envoyer tel quel. Sans effet s'il est deja en route. */
  if (AIOrder.GetOrderCount(old) < AIR_UPGRADE_RETIRE_ORDERS) OpexLineHealthSendToDepot(old);
}

/* La ligne a change d'avion, d'aeroports et de distance : la chiffrer comme une ligne neuve, sinon
 * Le renouvellement et les renforts la jugent sur l'ancien avion. L'annee de l'echange, entamee, n'est pas
 * apprise : year et trains0 sont ceux d'une ligne construite aujourd'hui. */
function OpexAirUpgradeRefresh(owner, line, planes, twin, plane)
{
  local catalog = owner._catalog;
  local n = planes.len();
  local index = OpexAirBuildRoutesIndex(owner._lines);
  local sites = [];
  for (local side = 0; side < AIR_UPGRADE_ENDS; side++) {
    local sid = OpexAirLineStationId(line, side);
    local townId = AIStation.GetNearestTown(sid);
    local routes = (sid in index) ? index[sid] - 1 : 0;
    sites.append({ anchor = side == 0 ? line.stationA : line.stationB, stationId = sid,
      town = { id = townId, tile = AITown.GetLocation(townId) }, routes = routes > 0 ? routes : 0 });
  }
  local type = AIAirport.GetAirportType(line.stationA);
  local plan = { arm = ("airRouteKind" in line) ? line.airRouteKind : "hubhub", distance = line.distance,
    plane = plane, planes = n, monthlyPax = 0,
    airport = { type = type, width = AIAirport.GetAirportWidth(type), height = AIAirport.GetAirportHeight(type),
                price = 0, maintenance = 0 },
    siteA = sites[0], siteB = sites[1], reuseA = true, reuseB = true };
  OpexAirPrepareDemandShadow(catalog, plan, OpexAirUpgradeOthers(owner, line));
  OpexAirPrepareEngineStatic(catalog, plan);
  local result = { vehicle = twin, vehicles = planes, stationA = line.stationA, stationB = line.stationB };
  OpexAirMeasureBuiltEconomics(catalog, plan, result);
  OpexDropFleetProjection(owner, line);
  OpexAirAttachLineEconShadow(line, line.lineId, plan, result);
  local actual = ("builtAirEconomics" in result) ? result.builtAirEconomics : null;
  if (actual != null) {
    line.predicted <- actual.profitAnnual;
    line.predRevenue <- actual.revenueAnnual;
    line.predRunning <- actual.runningAnnual;
    line.predVehicleRunning <- n * plane.runningCost;
    line.predAmort <- actual.amortAnnual;
    line.predCarried <- actual.carried;
    line.predOneWayDays <- actual.oneWayDays;
  }
  line.predTrains <- n;
  line.planeCapacity <- plane.capacity;
  line.planeId <- plane.id;
  /* En l'absence de demande connue, le renouvellement garde le modele. OpexAirUpgradeFloor prend la suite. Son trafic par ligne,
   * le bassin divise par les lignes de la gare, lui faisait racheter un avion de 30 places lent a la place d'un
   * rapide de 200 lors du renouvellement annuel. */
  line.airMonthlyPax <- 0;
  line.targetAirPlanes <- ("plannedAirPlanes" in line) ? line.plannedAirPlanes : n;
  line.year <- AIDate.GetYear(AIDate.GetCurrentDate());
  line.trains0 <- n;
  line.trains <- n;
  line.vehCount <- n;
  line.lastLiveVehicles <- n;
  /* Observation marginale ouverte sur l'ancien avion. */
  local observed = ["profitBeforeAirGrowth", "revenueBeforeAirGrowth",
      "planesBeforeAirGrowth", "airGrowthReviewYear"];
  for (local i = 0; i < observed.len(); i++) {
    if (observed[i] in line) delete line[observed[i]];
  }
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_FLEET", "line=" + line.lineId + " engine=" + plane.id
      + " planes=" + n + " target=" + line.targetAirPlanes + " dist=" + line.distance
      + " monthly=" + (plan.airRouteDemand.paxA + plan.airRouteDemand.paxB)
      + " pred=" + (actual != null ? actual.profitAnnual : -1));
}

/* Passe ----------------------------------------------------------------------------------- */

/* Rend la nature de la passe : 1 fiche de gare, 2 devis, 3 chantier, 4 choix, 0 le reste. */
function OpexAirUpgradeStep(owner)
{
  local st = AIR_UPGRADE;
  local month = OpexAirUpgradeMonth();
  if (month != st.month) {
    if (DECISION_LOG) OpexDecide("AIR_UPGRADE_OPS",
        "ops=" + (st.ops[AIR_UPGRADE_IDLE] + st.ops[AIR_UPGRADE_SITE] + st.ops[AIR_UPGRADE_QUOTE] + st.ops[AIR_UPGRADE_WORK] + st.ops[AIR_UPGRADE_CHOICE])
        + " stations=" + st.steps[AIR_UPGRADE_SITE] + " station_ops=" + st.ops[AIR_UPGRADE_SITE]
        + " quotes=" + st.steps[AIR_UPGRADE_QUOTE] + " quote_ops=" + st.ops[AIR_UPGRADE_QUOTE]
        + " works=" + st.steps[AIR_UPGRADE_WORK] + " work_ops=" + st.ops[AIR_UPGRADE_WORK] + " choose_ops=" + st.ops[AIR_UPGRADE_CHOICE]
        + " queue=" + st.queue.len() + " pending=" + st.quotes.len() + " idle=" + st.steps[AIR_UPGRADE_IDLE]);
    st.ops = array(AIR_UPGRADE_PHASES, 0);
    st.steps = array(AIR_UPGRADE_PHASES, 0);
    st.month = month;
    st.choose = true;
    OpexIdlePurse(owner); // la caisse du mois s'ouvre meme quand rien n'est choisi
    /* Un mois entier sans echange : un avion ne part pas, et sa gare attend l'annee suivante, ou
     * l'argent manque, et la ligne est rechiffree. Les achats d'avions, eux, continuent. */
    if (st.work != null && st.ticket == null && OpexAirUpgradeNextEnd(st.work) >= 0 && month > st.work.month + 1) {
      if (st.closed >= 0) OpexAirUpgradeRefuse(owner, "month", st.closed, -1);
      else OpexAirUpgradeDrop(owner, "month");
    }
  }
  if (st.ticket != null) {
    OpexAirUpgradeRescue(owner, owner._lines, false);
    return AIR_UPGRADE_WORK;
  }
  if (st.work != null) {
    // Both ends are checked on each pass. Finish a fleet already on new airports.
    if (!OpexAirUpgradeCanJoin() && OpexAirUpgradeNextEnd(st.work) >= 0) {
      OpexAirUpgradeReopen();
      OpexAirUpgradeDrop(owner, "join");
      return AIR_UPGRADE_IDLE;
    }
    OpexAirUpgradeWork(owner);
    return AIR_UPGRADE_WORK;
  }
  OpexAirUpgradeReopen(); // chantier fini, abandonne ou en panne
  if (st.closed >= 0) return AIR_UPGRADE_IDLE; // conserver la gare a rouvrir avant un autre chantier
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if (year == st.year && st.queue.len() == 0 && !st.choose) return AIR_UPGRADE_IDLE;
  if (!OpexAirUpgradeCanJoin()) return AIR_UPGRADE_IDLE;
  if (year != st.year) OpexAirUpgradeOpenYear(owner, year);
  // Ne pas depiler les autres devis perimes pendant la relecture du meilleur.
  else if (st.queue.len() > 0 && !(st.early && st.choose && st.quotes.len() > 0
      && st.queue[0] != st.renew)) return OpexAirUpgradeScan(owner);
  else if (st.choose) {
    OpexAirUpgradeChoose(owner);
    return AIR_UPGRADE_CHOICE;
  }
  return AIR_UPGRADE_IDLE;
}

/* La passe du planificateur est hors de la garde des taches : une erreur ici arrete le module pour
 * l'annee, jamais l'IA. Seul le repli d'un echange ouvert continue. */
function OpexRunNextTaskWithSlackLedgerAirUpgrade()
{
  local st = AIR_UPGRADE;
  if (this._lines != null && (st.ticket != null || (MODE_AIR && this._catalog != null))) {
    local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
    local kind = AIR_UPGRADE_IDLE;
    try {
      kind = OpexAirUpgradeStep(this);
    } catch (e) {
      AILog.Error("air_airport_upgrade : " + e);
      if (st.ticket != null && "oldStop" in st.ticket) OpexAirFollowRelink(this, this._lines, st.ticket);
      st.work = null;
      st.queue = [];
      st.quotes = [];
      st.choose = false;
    }
    if (mark != null) {
      st.ops[kind] += OpexOpsMeasureEnd(mark);
      st.steps[kind]++;
    }
  }
  return this._airUpgradeBasePass();
}

/* Sauvegarde ------------------------------------------------------------------------------ */

function OpexAirUpgradeTicket(data)
{
  if (typeof data != "table" || !("airAirportUpgrade" in data) || typeof data.airAirportUpgrade != "table") return null;
  local keys = ["sid", "from", "fromType", "to", "type", "bare"];
  for (local i = 0; i < keys.len(); i++) {
    if (!(keys[i] in data.airAirportUpgrade) || typeof data.airAirportUpgrade[keys[i]] != "integer") return null;
  }
  return data.airAirportUpgrade;
}

function OpexSaveAirUpgrade()
{
  local data = this._saveBeforeAirUpgrade();
  // Le gain et les etudes de demande contiennent des flottants. Ne garder
  // que les commandes a prouver de nouveau et la provision correspondante.
  local work = AIR_UPGRADE.work;
  if (work != null && (OpexAirUpgradeNextEnd(work) >= 0 || "inPlace" in work)) {
    local ends = [];
    foreach (end in work.to) {
      ends.append(end == null || end.done ? null : {
        tile = end.tile, type = end.type, width = end.width, height = end.height,
        cost = end.cost, bare = end.bare, over = end.over, level = end.level, z = end.z, done = false });
      if (end != null && !end.done && "moves" in end) ends.top().moves <- end.moves;
    }
    data.airAirportWork <- { lineId = work.lineId, month = work.month, side = work.side,
      plane = work.plane, planes = work.planes, to = ends };
    // Only the identities let us detect a broken order after Load.
    if ("inPlace" in work) data.airAirportWork.inPlace <- work.inPlace;
  }
  local t = AIR_UPGRADE.ticket;
  if (t != null) data.airAirportUpgrade <- clone t;
  if (AIR_UPGRADE.closed >= 0) data.airAirportClosed <- AIR_UPGRADE.closed;
  if (AIR_UPGRADE.grown.len() > 0) data.airAirportGrown <- AIR_UPGRADE.grown;
  return data;
}

function OpexLoadAirUpgrade(version, data)
{
  this._loadBeforeAirUpgrade(version, data);
  OpexAirUpgradeRead(data);
  // Apres Load, seul le secours passe avant la premiere lecture des voyageurs.
  if ("step" in AIR_UPGRADE) return;
  AIR_UPGRADE.step <- OpexAirUpgradeStep;
  ::OpexAirUpgradeStep = function(owner) {
    local step = AIR_UPGRADE.step;
    if (owner._catalog.paxCargo >= 0) {
      ::OpexAirUpgradeStep = step;
      delete AIR_UPGRADE.step;
    } else if (AIR_UPGRADE.ticket == null) return AIR_UPGRADE_IDLE;
    return step(owner);
  };
}

function OpexAirUpgradeRead(data)
{
  AIR_UPGRADE.ticket = OpexAirUpgradeTicket(data);
  if (AIR_AIRPORT_UPGRADE && typeof data == "table" && "airAirportWork" in data
      && typeof data.airAirportWork == "table"
      && (!("inPlace" in data.airAirportWork) || "resumeInPlace" in AIR_UPGRADE)) AIR_UPGRADE.work = data.airAirportWork;
  if (typeof data == "table" && ("airAirportClosed" in data) && typeof data.airAirportClosed == "integer")
    AIR_UPGRADE.closed = data.airAirportClosed;
  if (typeof data == "table" && ("airAirportGrown" in data) && typeof data.airAirportGrown == "table")
    AIR_UPGRADE.grown = data.airAirportGrown;
}

/* Avant le filtre des lignes : il jette celles dont la tuile n'est plus un aeroport a nous. */
function OpexAirUpgradeResume(owner)
{
  local st = AIR_UPGRADE;
  if (st.ticket != null && typeof owner._pendingLines == "array") {
    // Coupure au milieu des commandes routieres : l'aeroport est encore debout.
    if ("oldStop" in st.ticket) {
      if (AIStation.GetStationID(st.ticket.oldStop) == st.ticket.sid) {
        OpexAirFollowWait(owner, st.ticket, true);
        return;
      }
      OpexAirFollowRelink(owner, owner._pendingLines, st.ticket);
      st.work = null;
    }
    OpexAirUpgradeRescue(owner, owner._pendingLines, true);
  }
  OpexAirUpgradeReopen();
}

// Reglage coupe apres sauvegarde : ne reprendre que la reparation.
function OpexAirUpgradeFinishPass()
{
  if (AIR_UPGRADE.ticket != null) OpexAirUpgradeRescue(this, this._lines, false);
  if (AIR_UPGRADE.ticket == null) {
    OpexAirUpgradeReopen();
    if (AIR_UPGRADE.closed < 0) this._runNextTaskWithSlackLedger = this._airportOriginalPass;
  }
  return this._airportOriginalPass();
}

function OpexReconcileAfterLoadAirUpgrade()
{
  OpexAirUpgradeResume(this);
  return this._reconcileAfterLoadBeforeAirUpgrade();
}

// En reprise seule la classe est deja verrouillee.
if (AIR_AIRPORT_UPGRADE) {
  OPEX_IDLE.upgrade <- AIR_UPGRADE;
  OpexAI._airUpgradeBasePass <- OpexAI._runNextTaskWithSlackLedger;
  OpexAI._runNextTaskWithSlackLedger <- OpexRunNextTaskWithSlackLedgerAirUpgrade;
  OpexAI._saveBeforeAirUpgrade <- OpexAI.Save;
  OpexAI.Save <- OpexSaveAirUpgrade;
  OpexAI._loadBeforeAirUpgrade <- OpexAI.Load;
  OpexAI.Load <- OpexLoadAirUpgrade;
  OpexAI._reconcileAfterLoadBeforeAirUpgrade <- OpexAI._reconcileAfterLoad;
  OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadAirUpgrade;
}

/* Regles de niveau de difficulty.nut, appliquees par OpexLoadSettings des que le niveau est connu,
 * avant toute reprise de sauvegarde : un crochet est pose ou ne l'est pas, aucune passe ne relit le
 * niveau. Comme partout ailleurs, le niveau n'est relu qu'au chargement d'une partie.
 * - Bit 4 seulement si drive_through_road_stops : l'arret qui suit est un arret traversant. Aux niveaux
 *   0 et 1 un grand aeroport qui ne tient pas avec la baie en place n'est donc pas propose, comme sans
 *   ce bit. Un deplacement sauve a un niveau plus haut est annule a la reprise tant que l'ancien arret
 *   existe (OpexAirFollowWait) ; s'il est deja depose, la ligne suit le quai pose.
 * - Si airport_rival_town est refuse : OpexAirRivalTownInstall.
 * Start peut etre rejoue dans une meme VM (tests) : chaque crochet n'est pose qu'une fois. */
function OpexAirUpgradeDifficultyHooks()
{
  local st = AIR_UPGRADE;
  if (st.follow && !("offer" in st) && OpexLevelAllows("drive_through_road_stops")) OpexAirFollowInstall();
  if (!OpexLevelAllows("airport_rival_town") && !("rivalOffer" in st)) OpexAirRivalTownInstall();
}

/* L'echange pose un aeroport neuf dans la ville de la gare. Meme regle que pour une ligne neuve
 * (OpexTownAirportAllowedByLevel) : aucune offre dans une ville ou un concurrent a deja un aeroport,
 * et la preuve, refaite juste avant la demolition, refuse si un concurrent y est arrive depuis le
 * devis. Le repli d'un echange deja engage (OpexAirUpgradeRescue) n'est pas concerne : l'ancien
 * aeroport est deja demoli et la gare doit en retrouver un. Pose au niveau 0 seulement ; la lecture de
 OPEX_LEVEL_LIMITS suit la convention de tous les appels de la regle. */
function OpexAirRivalTownInstall()
{
  AIR_UPGRADE.rivalOffer <- OpexAirUpgradeOffer;
  AIR_UPGRADE.rivalProof <- OpexAirUpgradeProof;
  ::OpexAirUpgradeOffer = OpexAirUpgradeOfferRivalTown;
  ::OpexAirUpgradeProof = OpexAirUpgradeProofRivalTown;
}

function OpexAirUpgradeOfferRivalTown(owner, station, now, airport, catalog)
{
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(station.town)) return null;
  local end = AIR_UPGRADE.rivalOffer(owner, station, now, airport, catalog);
  return end;
}

function OpexAirUpgradeProofRivalTown(owner, station, to)
{
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(station.town)) return "level";
  local reason = AIR_UPGRADE.rivalProof(owner, station, to);
  return reason;
}

/* Bit 4. Garder les chemins ordinaires intacts. Le nouveau quai doit
 * pouvoir coexister avec toute la gare actuelle ET avec le futur aeroport. */
function OpexAirFollowInstall()
{
  AIR_UPGRADE.misses <- {};
  AIR_UPGRADE.fees <- {};
  AIR_UPGRADE.level <- OpexAirUpgradeLevel;
  ::OpexAirUpgradeLevel = OpexAirUpgradeLevelFollow;
  AIR_UPGRADE.offer <- OpexAirUpgradeOffer;
  AIR_UPGRADE.proof <- OpexAirUpgradeProof;
  AIR_UPGRADE.swap <- OpexAirUpgradeSwap;
  ::OpexAirUpgradeOffer = OpexAirUpgradeOfferFollow;
  ::OpexAirUpgradeProof = OpexAirUpgradeProofFollow;
  ::OpexAirUpgradeSwap = OpexAirUpgradeSwapFollow;
}

function OpexAirUpgradeLevelFollow(owner, to, sid)
{
  AIR_UPGRADE.level(owner, to, sid);
  if (!to.level && "moves" in to) foreach (move in to.moves) to.cost += move.cost;
}

function OpexAirUpgradeOfferFollow(owner, station, now, airport, catalog)
{
  local end = AIR_UPGRADE.offer(owner, station, now, airport, catalog);
  // Identite des tableaux : SplitStops a renonce devant un usager inconnu.
  if (end != null || !("keep" in station) || station.keep == station.pieces || station.keep.len() == 0) return end;
  return OpexAirFollowSearch(owner, station, airport, catalog);
}

// Une rue doit tenir avec toute la gare actuelle, puis avec la nouvelle emprise.
// Garder les rectangles individuels pour exclure les trous de leur enveloppe.
function OpexAirFollowStreets(station, airport, spread, road)
{
  local pieces = clone station.pieces;
  pieces.append(station.anchor);
  pieces.append(station.anchor + station.width - 1 + (station.height - 1) * AIMap.GetMapSizeX());
  local box = OpexAirUpgradeKeepBox({ pieces = pieces }, { width = 1, height = 1 }, spread);
  local streets = [];
  local bounds = null;
  local key = station.anchor + "/" + spread + "/" + road;
  foreach (piece in station.pieces) key += ":" + piece;
  foreach (stop in station.keep) key += "/" + stop;
  for (local y = box.minY; y <= box.maxY; y++) {
    if (y < 0 || y >= AIMap.GetMapSizeY()) continue;
    for (local x = box.minX; x <= box.maxX; x++) {
      if (x < 0 || x >= AIMap.GetMapSizeX()) continue;
      local t = AIMap.GetTileIndex(x, y);
      if (!AIMap.IsValidTile(t) || !AIRoad.IsRoadTile(t) || AIRoad.IsRoadStationTile(t)
          || !AIRoad.HasRoadType(t, road)) continue;
      local area = { minX = x - spread + 1, minY = y - spread + 1,
                     maxX = x + spread - airport.width, maxY = y + spread - airport.height };
      streets.append(area);
      key += "." + t;
      if (bounds == null) bounds = clone area;
      if (area.minX < bounds.minX) bounds.minX = area.minX;
      if (area.minY < bounds.minY) bounds.minY = area.minY;
      if (area.maxX > bounds.maxX) bounds.maxX = area.maxX;
      if (area.maxY > bounds.maxY) bounds.maxY = area.maxY;
    }
  }
  return { streets = streets, box = bounds, key = key };
}

// Pour deborder en largeur tout en recouvrant l'ancien, il faut au moins
// une case constructible contre son bord est ou ouest. Idem en hauteur.
function OpexAirFollowEdge(anchor, length, step, across, span)
{
  for (local i = 0; i < length; i++) {
    local t = anchor + i * step;
    if (AITile.IsBuildable(t - across) || AITile.IsBuildable(t + span * across)) return true;
  }
  return false;
}

function OpexAirFollowRank(station, airport, zone, pax)
{
  local box = zone.box;
  local width = AIMap.GetMapSizeX();
  local over = AITileList();
  if ((airport.width <= station.width || OpexAirFollowEdge(station.anchor, station.height, width, 1, station.width))
      && (airport.height <= station.height || OpexAirFollowEdge(station.anchor, station.width, 1, width, station.height)))
    over = OpexAirUpgradeOverTiles(station, airport, box);
  local cx = AIMap.GetTileX(station.town.tile);
  local cy = AIMap.GetTileY(station.town.tile);
  local b = OpexAirRankedBox(cx, cy, airport.width - 1, airport.height - 1, width, AIMap.GetMapSizeY(), AIR_SITE_RADIUS);
  local apart = AITileList();
  if (b != null) {
    if (b.minX < box.minX) b.minX = box.minX;
    if (b.minY < box.minY) b.minY = box.minY;
    if (b.maxX > box.maxX) b.maxX = box.maxX;
    if (b.maxY > box.maxY) b.maxY = box.maxY;
    b = OpexAirRankedInsetVoid(b, width, AIMap.GetMapSizeY());
    if (b != null) {
      apart = OpexAirUpgradeApartTiles(station, airport, b, pax);
      OpexAirRankedClipDistance(apart, cx, cy, b.minX, b.minY, b.maxX, b.maxY, airport.width, airport.height);
    }
  }
  local radius = AIAirport.GetAirportCoverageRadius(airport.type);
  local tiles = AITileList();
  apart.AddList(over);
  for (local t = apart.Begin(); !apart.IsEnd(); t = apart.Next()) {
    if (t in AIR_UPGRADE.refused || AITile.GetClosestTown(t) != station.town.id) continue;
    if (!over.HasItem(t) && (AITile.IsWaterTile(t) || AITile.IsCoastTile(t)
        || AIAirport.GetNearestTown(t, airport.type) != station.town.id
        || AITile.GetCargoProduction(t, pax, airport.width, airport.height, radius) <= 0)) continue;
    local count = 0;
    for (local i = 0; i < zone.streets.len() && count < station.keep.len(); i++)
      if (OpexAirUpgradeInBox(t, zone.streets[i])) count++;
    if (count < station.keep.len() ||
        AITile.GetCargoAcceptance(t, pax, airport.width, airport.height, radius) <= AIR_UPGRADE_LAST_PARTIAL) continue;
    tiles.AddItem(t, 0);
  }
  if (tiles.IsEmpty()) return null;
  OpexAirUpgradeWeigh({ pieces = [], town = station.town }, airport, tiles, pax);
  tiles.KeepAboveValue(0);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);
  return { tiles = tiles, over = over };
}

// A production egale les terrains plats hors emprise passent avant les autres.
function OpexAirFollowPick(owner, station, airport, ranked)
{
  local tiles = ranked.tiles;
  // Imputer une exploration routiere pleine a chaque plan, meme avorte.
  local budget = AIR_MAX_SITE_PROBES;
  local deferred = [];
  local t = tiles.Begin();
  while (!tiles.IsEnd()) {
    local value = tiles.GetValue(t);
    deferred.clear();
    while (!tiles.IsEnd() && tiles.GetValue(t) == value) {
      local tile = t;
      t = tiles.Next();
      if (!OpexAirUpgradeApart(tile, airport, station.sid)) continue;
      local inside = ranked.over.HasItem(tile);
      if (!inside && !OpexAirFootprintCheapOkNative(tile, airport)) continue;
      local flat = OpexAirRankedFlat(tile, airport);
      local site = { tile = tile, over = inside, level = !flat,
          z = inside ? AITile.GetMaxHeight(station.anchor) : -1, cost = 0 };
      if (inside || !flat) { deferred.append(site); continue; }
      budget -= OPEX_AIRPORT_FEEDER_MAX_BFS;
      site.moves <- OpexAirFollowPlan(owner, station, airport, tile);
      if (site.moves != null) return site;
      if (budget < OPEX_AIRPORT_FEEDER_MAX_BFS) return null;
    }
    foreach (site in deferred) {
      if (site.level) site.cost = OpexAirUpgradeLevelCost(site.tile, airport, site.z);
      if (site.cost == null) continue;
      budget -= OPEX_AIRPORT_FEEDER_MAX_BFS;
      site.moves <- OpexAirFollowPlan(owner, station, airport, site.tile);
      if (site.moves != null) return site;
      if (budget < OPEX_AIRPORT_FEEDER_MAX_BFS) return null;
    }
  }
  return null;
}

function OpexAirFollowSearch(owner, station, airport, catalog)
{
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (airport.width > spread || airport.height > spread) return null;
  AIRoad.SetCurrentRoadType(catalog.roadType);
  local zone = OpexAirFollowStreets(station, airport, spread, catalog.roadType);
  if (zone.streets.len() < station.keep.len()) return null;
  local stamp = OpexAirEndpointCacheStamp(station.town.id, station.sid);
  local misses = AIR_UPGRADE.misses;
  local id = station.sid + "/" + airport.type;
  local key = zone.key + "/" + AITown.GetPopulation(station.town.id) + "/" + AIR_UPGRADE.refused.len();
  if (id in misses && misses[id].key == key && OpexAirEndpointCacheFresh(misses[id], stamp)) return null;
  local ranked = OpexAirFollowRank(station, airport, zone, catalog.paxCargo);
  local site = ranked == null ? null : OpexAirFollowPick(owner, station, airport, ranked);
  if (site == null) {
    misses.rawset(id, { key = key, catalogStamp = stamp });
    return null;
  }
  if (id in misses) delete misses[id];
  local moves = site.moves;
  local ground = clone station;
  ground.pieces = [];
  foreach (move in moves) ground.pieces.append(move.stop);
  ground.keep = ground.pieces;
  local end = OpexAirUpgradeEnd(airport.type, airport.width, airport.height, site.tile,
      OpexAirUpgradeStopsAfter(ground, airport, site.tile, catalog.paxCargo));
  end.bare = true;
  end.over = site.over;
  end.level = site.level;
  end.z = site.z;
  end.moves <- moves;
  end.cost = AIAirport.GetPrice(airport.type) + site.cost;
  foreach (move in moves) end.cost += move.cost;
  OpexAirUpgradeDemand(station, end, false, catalog);
  return end;
}

/* Deux sens, meme borne que pour ouvrir une desserte. Une baie n'est pas
 * traversable. Sa rue d'acces reste en place apres la depose. */
function OpexAirFollowPlan(owner, station, airport, tile)
{
  if (station.keep == station.pieces || station.keep.len() == 0) return null;
  local sources = {};
  foreach (old in station.keep) sources.rawset(old, []);
  foreach (line in owner._lines) {
    if (typeof line != "table" || !("mode" in line) || line.mode == "air"
        || !("stationA" in line) || !("stationB" in line)) continue;
    if (line.stationA in sources) return null;
    if (!(line.stationB in sources)) continue;
    if (line.mode != "road" || ("busTourStops" in line)
        || !AIRoad.IsRoadStationTile(line.stationA)) return null;
    sources[line.stationB].append(line.stationA);
  }
  local buses = AITileList_StationType(station.sid, AIStation.STATION_BUS_STOP);
  local trucks = AITileList_StationType(station.sid, AIStation.STATION_TRUCK_STOP);
  local moves = [];
  local spread = AIGameSettings.GetValue("station.station_spread");
  local road = owner._catalog.roadType;
  AIRoad.SetCurrentRoadType(road);
  // Boite inverse : points qui tiennent avec les deux coins opposes.
  local far = tile + airport.width - 1 + (airport.height - 1) * AIMap.GetMapSizeX();
  local box = OpexAirUpgradeKeepBox({ pieces = [tile, far] }, { width = 1, height = 1 }, spread);
  foreach (old in station.keep) {
    if (sources[old].len() == 0 || (!buses.HasItem(old) && !trucks.HasItem(old))) return null;
    local kind = buses.HasItem(old) ? AIRoad.ROADVEHTYPE_BUS : AIRoad.ROADVEHTYPE_TRUCK;
    local move = null;
    if ("moves" in airport) foreach (prior in airport.moves) {
      if ("done" in prior && prior.stop == old && prior.kind == kind) move = prior;
    }
    if (move == null) move = OpexAirFollowFind(station.sid, old, kind, road, box, spread, moves, sources[old]);
    if (move == null) return null;
    foreach (source in sources[old]) {
      if (!OpexAirportFeederRoadReachable(source, move.stop, road, OPEX_AIRPORT_FEEDER_MAX_BFS)
          || !OpexAirportFeederRoadReachable(move.stop, source, road, OPEX_AIRPORT_FEEDER_MAX_BFS)) return null;
    }
    moves.append(move);
  }
  return moves;
}

function OpexAirFollowFind(sid, old, kind, road, box, spread, moves, sources)
{
  local width = AIMap.GetMapSizeX();
  local dirs = [1, -1, width, -width];
  local queue = [AIRoad.IsDriveThroughRoadStationTile(old) ? old : AIRoad.GetRoadStationFrontTile(old)];
  if (!AIMap.IsValidTile(queue[0])) return null;
  local seen = {};
  seen.rawset(queue[0], true);
  local test = AITestMode();
  local remove = AIAccounting();
  local fees = AIR_UPGRADE.fees;
  local through = AIRoad.IsDriveThroughRoadStationTile(old);
  local key = road + "/" + kind + (through ? "/through" : "/bay");
  local fee = null;
  if (AIRoad.RemoveRoadStation(old)) fee = remove.GetCosts();
  else {
    if (AIError.GetLastError() != AIError.ERR_VEHICLE_IN_THE_WAY) return null;
    // Meme service et meme type de quai. A defaut, provisionner une pose.
    if (key in fees) fee = fees[key];
    else foreach (source in sources) {
      if (AIRoad.IsDriveThroughRoadStationTile(source) == through
          && AIRoad.RemoveRoadStation(source)) {
        fee = remove.GetCosts();
        break;
      }
    }
  }
  if (fee != null) fees.rawset(key, fee);
  for (local head = 0; head < queue.len() && head < OPEX_AIRPORT_FEEDER_MAX_BFS; head++) {
    local t = queue[head];
    foreach (d in dirs) {
      local next = t + d;
      if (next in seen || !AIMap.IsValidTile(next) || !AIRoad.IsRoadTile(next)
          || !AIRoad.HasRoadType(next, road) || !AIRoad.AreRoadTilesConnected(t, next)
          || !AIRoad.AreRoadTilesConnected(next, t)) continue;
      seen.rawset(next, true);
      queue.append(next);
      if (AIRoad.IsRoadStationTile(next) || !OpexAirUpgradeInBox(next, box)) continue;
      local fits = true;
      foreach (other in moves) {
        if (other.stop == next || AIMap.DistanceMax(other.stop, next) >= spread) fits = false;
      }
      if (!fits || !AIMap.IsValidTile(next + d) || !AIRoad.AreRoadTilesConnected(next, next + d)
          || !AIRoad.AreRoadTilesConnected(next + d, next)) continue;
      local cost = AIAccounting();
      if (AIRoad.BuildDriveThroughRoadStation(next, t, kind, sid))
        return { old = old, stop = next, front = t, kind = kind, cost = (fee == null ? cost.GetCosts() : fee) + cost.GetCosts() };
    }
  }
  return null;
}

function OpexAirUpgradeProofFollow(owner, station, to)
{
  if ("moves" in to) {
    OpexAirUpgradeSplitStops(owner, station);
    local moves = OpexAirFollowPlan(owner, station, to, to.tile);
    if (moves == null || moves.len() != to.moves.len()) return "road";
    local keep = [];
    foreach (i, move in moves) {
      local quoted = null;
      foreach (item in to.moves) if (item.old == move.old) quoted = item;
      if (quoted == null) return "road";
      if (move.old != quoted.old || move.stop != quoted.stop || move.kind != quoted.kind
          || move.front != quoted.front || move.cost > quoted.cost) return "road";
      keep.append(move.stop);
    }
    station.keep = keep;
  }
  return AIR_UPGRADE.proof(owner, station, to);
}

/* La sauvegarde peut tomber pendant chacune des deux commandes. Tant que
 * l'ancien quai existe il reste la reference, sinon la ligne suit son ordre. */
function OpexAirFollowRelink(owner, lines, ticket)
{
  if (AIStation.GetStationID(ticket.oldStop) == ticket.sid ||
      AIStation.GetStationID(ticket.newStop) != ticket.sid) return;
  foreach (line in lines) {
    if (typeof line != "table" || !("stationB" in line) || line.stationB != ticket.oldStop) continue;
    if (lines == owner._lines) OpexDropFleetProjection(owner, line);
    line.stationB = ticket.newStop;
    line.distance <- AIMap.DistanceManhattan(line.stationA, line.stationB);
  }
}

function OpexAirFollowMove(owner, ticket, move)
{
  if (!OpexAirUpgradeCanJoin()) return false;
  ticket.oldStop <- move.old;
  ticket.newStop <- move.stop;
  if (!("placed" in ticket) && !AIRoad.BuildDriveThroughRoadStation(move.stop, move.front, move.kind, ticket.sid)) return false;
  local back = move.stop + (move.stop - move.front);
  local linked = OpexAirUpgradeCanJoin() && AIStation.GetStationID(move.stop) == ticket.sid
      && AIRoad.AreRoadTilesConnected(move.stop, move.front) && AIRoad.AreRoadTilesConnected(move.front, move.stop)
      && AIRoad.AreRoadTilesConnected(move.stop, back) && AIRoad.AreRoadTilesConnected(back, move.stop);
  if (!linked || !AIRoad.RemoveRoadStation(move.old)) {
    if (linked && AIError.GetLastError() == AIError.ERR_VEHICLE_IN_THE_WAY) return null;
    if ("placed" in ticket) return false;
    // Si la depose echoue aussi, l'ancien reste actif et les ordres sont intacts.
    if (AICompany.IsMine(AITile.GetOwner(move.stop))) AIRoad.RemoveRoadStation(move.stop);
    return false;
  }
  OpexAirFollowRelink(owner, owner._lines, ticket);
  return true;
}

// Les deux quais existent. Garder le ticket tant que la depose reste impossible.
function OpexAirFollowWait(owner, ticket, loading)
{
  local st = AIR_UPGRADE;
  local work = st.work;
  local move = null;
  local target = null;
  if ("offer" in st && work != null && OpexAirUpgradeCanJoin() && OpexAirUpgradeMonth() <= work.month + 1) {
    foreach (end in work.to) if (end != null && "moves" in end)
      foreach (item in end.moves) if (item.old == ticket.oldStop && item.stop == ticket.newStop) { move = item; target = end; }
  }
  local placed = AIStation.GetStationID(ticket.newStop) == ticket.sid;
  if (loading && move != null && placed) return;
  local costs = AIAccounting();
  if (placed && move != null && !("cancel" in ticket)) {
    ticket.placed <- true;
    local ok = OpexAirFollowMove(owner, ticket, move);
    if (ok == null) return;
    if (ok) {
      OpexIdleSpent(costs.GetCosts());
      target.cost -= move.cost;
      move.done <- true;
      st.ticket = null;
      return;
    }
    ticket.cancel <- true;
  }
  OpexAirUpgradeReopen();
  if (placed && !AIRoad.RemoveRoadStation(ticket.newStop)) return;
  if ("_idleBaseOutcome" in OpexAI) OpexIdleSpent(costs.GetCosts());
  st.ticket = null;
  if (loading) st.work = null;
  else if ("cancel" in ticket) OpexAirUpgradeRefuse(owner, "road", ticket.sid, ticket.to);
  else OpexAirUpgradeDrop(owner, "occupied");
}

function OpexAirUpgradeSwapFollow(owner, station, to)
{
  if ("moves" in to) {
    local st = AIR_UPGRADE;
    st.ticket = { sid = station.sid, from = station.anchor, fromType = station.type,
                  to = to.tile, type = to.type, bare = 0 };
    local costs = AIAccounting();
    // Le devis partage ses mouvements avec la fiche. Isoler l'etat du chantier.
    to.moves = clone to.moves;
    foreach (index, item in to.moves) {
      if ("done" in item) continue;
      local move = clone item;
      to.moves[index] = move;
      local ok = OpexAirFollowMove(owner, st.ticket, move);
      if (ok == null) {
        OpexIdleSpent(costs.GetCosts());
        return;
      }
      if (!ok) {
        OpexIdleSpent(costs.GetCosts());
        st.ticket = null;
        OpexAirUpgradeReopen();
        OpexAirUpgradeRefuse(owner, "road", station.sid, to.tile);
        return;
      }
      to.cost -= move.cost;
      move.done <- true;
    }
    OpexIdleSpent(costs.GetCosts());
  }
  AIR_UPGRADE.swap(owner, station, to);
}
