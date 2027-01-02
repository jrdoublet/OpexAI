// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_site_lean 1 : chercher les quais qui captent, compter tous les quais libres.
// Avec 2 : partager la lecture des deux zones entre longueurs du meme projet.
RAIL_SITE_LEAN_CONTEXT <- null;
RAIL_SITE_LEAN_DIRECT <- null;
RAIL_SITE_LEAN_PLATFORM <- null;

function OpexRailSiteLeanInstall()
{
  if (OpexRailPassengerSitePlansDirect != OpexRailSiteLeanDirect) {
    RAIL_SITE_LEAN_DIRECT = OpexRailPassengerSitePlansDirect;
    ::OpexRailPassengerSitePlansDirect = OpexRailSiteLeanDirect;
  }
  if ((RAIL_SITE_LEAN & 2) && OpexRailPlatformPlans != OpexRailSiteLeanPlatform) {
    RAIL_SITE_LEAN_PLATFORM = OpexRailPlatformPlans;
    ::OpexRailPlatformPlans = OpexRailSiteLeanPlatform;
  }
}

function OpexRailSiteLeanPlatform(catalog, candidate)
{
  local previous = RAIL_SITE_LEAN_CONTEXT;
  RAIL_SITE_LEAN_CONTEXT = { zones = [], near = [], catalog = catalog, candidate = candidate };
  try {
    local result = RAIL_SITE_LEAN_PLATFORM(catalog, candidate);
    RAIL_SITE_LEAN_CONTEXT = previous;
    return result;
  } catch (err) {
    RAIL_SITE_LEAN_CONTEXT = previous;
    throw err;
  }
}

// Une ligne comprend les bases et les deux marges (jusqu'au lead inclus).
// Deux mots de 63 bits positifs evitent toute extension du signe au decalage.
function OpexRailSiteLeanRows(list, first, stride, height)
{
  local lo = array(height, 0), hi = array(height, 0);
  foreach (tile, value in list) {
    local offset = tile - first;
    local row = offset / stride;
    local col = offset % stride;
    if (col < 63) lo[row] = lo[row] | (1 << col);
    else hi[row] = hi[row] | (1 << (col - 63));
  }
  return [lo, hi];
}

// Meme addition d'indices que la spirale. Le debord en x se retrouve
// sur la ligne voisine. La bordure zero est valide sans freeform_edges.
function OpexRailSiteLeanRectangle(values, free, center, reach, stride)
{
  local x = AIMap.GetTileX(center), y = AIMap.GetTileY(center);
  local edge = AIMap.IsValidTile(0) ? 0 : 1;
  local bottom = AIMap.GetMapSizeY() - 2;
  for (local wrap = -1; wrap <= 1; wrap++) {
    local left = x - reach - wrap * stride, right = x + reach - wrap * stride;
    local top = y - reach + wrap, last = y + reach + wrap;
    if (left < edge) left = edge;
    if (right > stride - 2) right = stride - 2;
    if (top < edge) top = edge;
    if (last > bottom) last = bottom;
    if (left > right || top > last) continue;
    local a = top * stride + left, b = last * stride + right;
    values.AddRectangle(a, b);
    free.AddRectangle(a, b);
  }
}

function OpexRailSiteLeanRead(center, radius, length, cargo, coverage, wantProduction, stride, stats, near)
{
  // Un essai joint plus court peut preceder la descente depuis le maximum.
  if (RAIL_SITE_LEAN_CONTEXT != null) {
    local wanted = RAIL_SITE_LEAN_CONTEXT.candidate.platformLength;
    local limit = RAIL_SITE_LEAN_CONTEXT.catalog.platformLength;
    if (wanted > limit) wanted = limit;
    if (wanted > length && 2 * wanted < 63 && 2 * (radius + wanted) < stride) length = wanted;
  }
  local reach = radius + length;
  local first = center - reach * (stride + 1);
  local values = AITileList();
  local free = AITileList();
  OpexRailSiteLeanRectangle(values, free, center, reach, stride);
  // Ne jamais relire les cases du parcours direct, meme au changement de longueur.
  foreach (tile, v in near) {
    values.RemoveItem(tile);
    free.RemoveItem(tile);
  }
  if (wantProduction) values.Valuate(AITile.GetCargoProduction, cargo, 1, 1, coverage);
  else values.Valuate(AITile.GetCargoAcceptance, cargo, 1, 1, coverage);
  local known = [];
  foreach (tile, v in near) {
    if (v == null) continue;
    local offset = tile - first;
    if (offset < 0 || offset / stride > 2 * reach || offset % stride > 2 * reach) continue;
    known.push(tile);
    values.AddItem(tile, v);
  }
  values.KeepAboveValue(wantProduction ? 0 : 7);
  // Sans diagnostic, aucune raison de lire le relief si rien ne capte.
  if (!values.Count() && stats == null) return null;
  free.Valuate(AITile.IsBuildable);
  free.KeepValue(1);
  free.Valuate(AITile.GetSlope);
  free.KeepValue(AITile.SLOPE_FLAT);
  foreach (tile in known) free.AddItem(tile, 0);
  local height = 2 * reach + 1;
  local zone = { center = center, radius = radius, margin = length, cargo = cargo,
      coverage = coverage, production = wantProduction, values = values,
      terrain = OpexRailSiteLeanRows(free, first, stride, height),
      hits = OpexRailSiteLeanRows(values, first, stride, height) };
  if (RAIL_SITE_LEAN_CONTEXT != null) RAIL_SITE_LEAN_CONTEXT.zones.push(zone);
  return zone;
}

// Pour chaque position, intersection du terrain du quai ET de son approche,
// union du captage du quai SEUL. Les bits hors du carre des bases sont ignores.
// La file decroissante recoit l'oppose du rang lexicographique (r,x,y,axe/sens).
function OpexRailSiteLeanQueue(zone, length, prefix, clear)
{
  local radius = zone.radius, margin = zone.margin;
  local width = 2 * radius + 1;
  local full = (1 << width) - 1;
  local inner = prefix < 0 ? 0 : ((1 << (2 * prefix + 1)) - 1) << (radius - prefix);
  local terrain = zone.terrain, hits = zone.hits;
  local queue = AIList();
  local columns = {};
  for (local x = 0; x < width; x++) columns[1 << x] <- x;
  for (local y = 0; y < width; y++) {
    local ay = abs(y - radius);
    local outside = ay > prefix ? full : full & ~inner;
    for (local k = 0; k < 4; k++) {
      local sign = (k & 1) ? 1 : -1;
      local dx = k < 2 ? sign : 0, dy = k < 2 ? 0 : sign;
      local row = y + margin, shift = margin;
      local usable = outside, caught = 0;
      for (local i = 0; i <= length && usable; i++) {
        usable = usable & ((terrain[0][row] >> shift) | (terrain[1][row] << (63 - shift)));
        if (i < length)
          caught = caught | (hits[0][row] >> shift) | (hits[1][row] << (63 - shift));
        row += dy;
        shift += dx;
      }
      clear.push(usable);
      local eligible = usable & caught;
      while (eligible) {
        local x = columns[eligible & -eligible];
        local ax = abs(x - radius);
        local ring = ax > ay ? ax : ay;
        local key = ((ring * width + x) * width + y) * 4 + k;
        queue.AddItem(key, -key);
        eligible = eligible & (eligible - 1);
      }
    }
  }
  return queue;
}

// PS et RAIL_SITE_DIAG lisent nClear meme sans cargo. Si le plafond est atteint,
// ne compter que les positions visitees jusqu'au dernier plan, sens compris.
function OpexRailSiteLeanCount(clear, stats, radius, stop)
{
  local width = 2 * radius + 1;
  local ring = stop < 0 ? radius + 1 : stop / 4 / width / width;
  local count = 0;
  for (local y = 0; y < width; y++) {
    local ay = abs(y - radius);
    if (ay > ring) continue;
    for (local k = 0; k < 4; k++) {
      local bits = clear[y * 4 + k];
      if (stop >= 0) {
        local left = radius - ring, right = radius + ring;
        local through = ((stop / 4 / width) % width);
        if (y * 4 + k > stop % (width * 4)) through--;
        local outer = ((1 << (through + 1)) - 1) & ~((1 << left) - 1);
        if (ay < ring) outer = outer | (((1 << right) - 1) & ~((1 << (left + 1)) - 1));
        bits = bits & outer;
      }
      // Addition parallele par groupes de 2, 4 puis 8 bits (popcount).
      if (!bits) continue;
      bits -= (bits >> 1) & 0x5555555555555555;
      bits = (bits & 0x3333333333333333) + ((bits >> 2) & 0x3333333333333333);
      bits = (bits + (bits >> 4)) & 0x0f0f0f0f0f0f0f0f;
      bits += bits >> 8;
      bits += bits >> 16;
      count += (bits + (bits >> 32)) & 63;
    }
  }
  stats.nClear += count;
}

// Les premiers anneaux s'arretent souvent a douze plans. Les traiter directement
// jusqu'au rayon de captage augmente du recul possible de l'ancre.
// Comme pour le devis, un quai qui capte la tuile centrale y a sa base.
function OpexRailSiteLeanDirect(center, otherCenter, radius, length, maxPlans, cargo, coverage,
    wantProduction, stats = null, requireDouble = false, exactCargo = false, workMark = null)
{
  local map = AIMap, land = AITile;
  local stride = map.GetMapSizeX();
  local reach = radius + length;
  // Un mot positif pour les bases et deux pour la ligne avec marges.
  // Sur une carte trop etroite, plusieurs positions portent le meme indice.
  // Garder aussi le parcours original pour le compteur des mairies et les tranches.
  if (exactCargo || workMark != null || RAIL_PASSENGER_SITE_TOWN != null ||
      length <= 0 || 2 * length >= 63 || radius <= coverage || 2 * radius + 1 >= 63 || coverage < 0 ||
      maxPlans <= 0 || !map.IsValidTile(center) || 2 * reach >= stride)
    return RAIL_SITE_LEAN_DIRECT(center, otherCenter, radius, length, maxPlans, cargo, coverage,
        wantProduction, stats, requireDouble, exactCargo, workMark);
  if (OPEX_LEVEL_LIMITS && wantProduction) {
    local indId = AIIndustry.GetIndustryID(center);
    if (AIIndustry.IsValidIndustry(indId) && OpexIndustryPrimaryRivalServed(indId, center, coverage)) return [];
  }
  local opsAtStart = DECISION_LOG ? OpexOpsClock() : 0;
  local plans = [];
  local zone = null;
  if (RAIL_SITE_LEAN_CONTEXT != null) {
    foreach (z in RAIL_SITE_LEAN_CONTEXT.zones) {
      if (z.center == center && z.radius == radius && z.margin >= length && z.cargo == cargo &&
          z.coverage == coverage && z.production == wantProduction) {
        zone = z;
        break;
      }
    }
  }
  local prefix = zone == null ? coverage + length - 1 : -1;
  if (prefix > radius) prefix = radius;
  local near = null;
  if (prefix >= 0 && RAIL_SITE_LEAN_CONTEXT != null) {
    foreach (z in RAIL_SITE_LEAN_CONTEXT.near) {
      if (z.center == center && z.cargo == cargo && z.coverage == coverage && z.production == wantProduction) {
        near = z.tiles;
        break;
      }
    }
    if (near == null) {
      near = {};
      RAIL_SITE_LEAN_CONTEXT.near.push({ center = center, cargo = cargo, coverage = coverage,
          production = wantProduction, tiles = near });
    }
  }
  if (near == null) near = {};
  local readCargo = wantProduction ? land.GetCargoProduction : land.GetCargoAcceptance;
  local flat = land.SLOPE_FLAT;
  local threshold = wantProduction ? 1 : 8;
  local axes = [];
  foreach (step in [1, stride]) {
    local span = (length - 1) * step;
    local direction = step == 1 ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE;
    axes.push([direction, step, -span, -span, -span - step, -step]);
    axes.push([direction, step, 0, span, span + step, step]);
  }
  for (local r = 0; r <= prefix; r++) {
    for (local dx = -r; dx <= r; dx++) {
      local dyStep = (dx == -r || dx == r) ? 1 : 2 * r;
      for (local dy = -r; dy <= r; dy += dyStep) {
        local base = center + dx + dy * stride;
        // null = obstacle, zero = libre sans captage. Une tuile peut
        // etre le lead maintenant et appartenir au quai suivant.
        if (!(base in near))
          near[base] <- land.IsBuildable(base) && land.GetSlope(base) == flat
              ? readCargo(base, cargo, 1, 1, coverage) : null;
        local initial = near[base];
        if (initial == null) continue;
        foreach (axis in axes) {
          local lead = base + axis[4];
          local advance = axis[5];
          local value = initial;
          local tile = base;
          while (true) {
            tile += advance;
            if (!(tile in near))
              near[tile] <- land.IsBuildable(tile) && land.GetSlope(tile) == flat
                  ? readCargo(tile, cargo, 1, 1, coverage) : null;
            local v = near[tile];
            if (v == null || tile == lead) break;
            if (v > value) value = v;
          }
          if (tile != lead || near[lead] == null) continue;
          if (stats != null) stats.nClear++;
          if (value < threshold) continue;
          OpexRailSiteLeanTry(plans, stats, base, axis, length, value, coverage, requireDouble);
          if (plans.len() >= maxPlans) break;
        }
        if (plans.len() >= maxPlans) break;
      }
      if (plans.len() >= maxPlans) break;
    }
    if (plans.len() >= maxPlans) break;
  }
  if (plans.len() < maxPlans && prefix < radius) {
    if (zone == null)
      zone = OpexRailSiteLeanRead(center, radius, length, cargo, coverage, wantProduction, stride, stats, near);
    if (zone != null) {
      local clear = [];
      local queue = OpexRailSiteLeanQueue(zone, length, prefix, clear);
      local stop = -1;
      local width = 2 * radius + 1;
      foreach (key, rank in queue) {
        local base = center + (key / 4 / width % width - radius) + (key / 4 % width - radius) * stride;
        local axis = axes[key % 4];
        local anchor = base + axis[2];
        local step = axis[1];
        local value = 0;
        for (local i = 0; i < length; i++) {
          local v = zone.values.GetValue(anchor + i * step);
          if (v > value) value = v;
        }
        OpexRailSiteLeanTry(plans, stats, base, axis, length, value, coverage, requireDouble);
        if (plans.len() >= maxPlans) {
          stop = key;
          break;
        }
      }
      if (stats != null) OpexRailSiteLeanCount(clear, stats, radius, stop);
    }
  }
  if (DECISION_LOG) {
    local usedOctants = [0, 0, 0, 0, 0, 0, 0, 0];
    foreach (p in plans) {
      local o = OpexRailSiteOctantIndex(AIMap.GetTileX(p.anchor) - AIMap.GetTileX(center),
                                  AIMap.GetTileY(p.anchor) - AIMap.GetTileY(center));
      if (o >= 0) usedOctants[o]++;
    }
    // Une ville peut aussi recevoir des marchandises : le centre seul ne suffit pas.
    local industry = AIIndustry.GetIndustryID(center);
    local freight = AIIndustry.IsValidIndustry(industry)
        || AICargo.GetTownEffect(cargo) != AICargo.TE_PASSENGERS;
    OpexDecide("V307S_PLANS", "mode=" + (freight ? "freight" : "pax")
      + " side=" + (wantProduction ? "A" : "B") + " center=" + center
      + " oct_n=" + OpexRailCountActiveOctants(usedOctants)
      + " plans=" + plans.len() + " ops=" + (OpexOpsClock() - opsAtStart) + " v=0");
  }
  return plans;
}

function OpexRailSiteLeanTry(plans, stats, base, axis, length, cargoValue, coverage, requireDouble)
{
  local step = axis[1], anchor = base + axis[2], stationExit = base + axis[3], lead = base + axis[4];
  if (stats != null) stats.nCargo++;
  /* Levier B, Niveau 0 : rejet si le rayon de captage chevauche celui d'une gare rivale */
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
    local endTile = anchor + step * (length - 1);
    local x1 = AIMap.GetTileX(anchor), y1 = AIMap.GetTileY(anchor);
    local x2 = AIMap.GetTileX(endTile), y2 = AIMap.GetTileY(endTile);
    local minX = x1 < x2 ? x1 : x2, maxX = x1 > x2 ? x1 : x2;
    local minY = y1 < y2 ? y1 : y2, maxY = y1 > y2 ? y1 : y2;
    if (OpexStationEncroachesRival(minX, minY, maxX, maxY, coverage)) return;
  }
  local stationOk = false;
  {
    local probe = AITestMode();
    stationOk = AIRail.BuildRailStation(anchor, axis[0], 1, length, AIStation.STATION_NEW);
  }
  if (stationOk) {
    local parallels = null;
    if (requireDouble) {
      parallels = OpexRailFindParallelPlatforms({
        anchor = anchor, direction = axis[0], step = step, length = length,
        station_exit = stationExit, lead = lead
      });
      if (parallels.len() == 0) return;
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
}

// Le choix definitif du parcours se fait dans Start. Ne payer aucune
// garde dans Start ni dans les recherches quand le module est eteint.
function OpexRailSiteLeanSettings()
{
  OpexLoadSettingsBeforeSiteLean();
  OpexRailSiteLeanInstall();
}

function OpexRailSiteLeanBind()
{
  ::OpexLoadSettingsBeforeSiteLean <- OpexLoadSettings;
  ::OpexLoadSettings = OpexRailSiteLeanSettings;
}
