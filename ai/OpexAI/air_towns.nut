// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut (R11) : selection des villes, creneaux C83/V95 et hygiene des candidats. */
/* Les plus grosses villes, sans trier le catalogue lui-meme. L'insertion est deterministe et
 * garde l'ordre d'enumeration d'OpenTTD en cas d'egalite de population. */
function OpexAirSortedTowns(towns)
{
  local out = [];
  foreach (town in towns) {
    local pos = out.len();
    while (pos > 0 && out[pos - 1].pop < town.pop) pos--;
    out.insert(pos, town);
  }
  return out;
}

/* Lot O, bit 524288. Borne superieure : l'insertion suit toutes les villes
 * aussi peuplees. Conserver le chemin constant du catalogue deja trie. */
function OpexAirSortedTownsBinary(towns)
{
  local out = [];
  foreach (town in towns) {
    local hi = out.len();
    if (hi == 0 || out[hi - 1].pop >= town.pop) {
      out.append(town);
      continue;
    }
    local lo = 0;
    hi--;
    while (lo < hi) {
      local mid = (lo + hi) / 2;
      if (out[mid].pop < town.pop) hi = mid;
      else lo = mid + 1;
    }
    out.insert(lo, town);
  }
  return out;
}

/* Origines fixes pendant UN appel synchrone. Ne jamais figer le memo
 * mensuel : il peut expirer entre deux questions. Une recherche interrompue
 * par PO01C n'entre pas dans cette portee. */
function OpexAirTownServedCatchmentIndexed(town, lines)
{
  local scope = OPEX_AIR_ORIGINS;
  if (scope == null || scope.lines != lines || lines == null || town == null
      || !("tile" in town) || town.tile == null)
    return OpexAirTownServedCatchmentBeforeIndexed(town, lines);
  if (scope.tiles == null) {
    local tiles = {};
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("originA" in line) && line.originA != null) tiles.rawset(line.originA, true);
      if (("originB" in line) && line.originB != null) tiles.rawset(line.originB, true);
    }
    scope.tiles = tiles;
  }
  if (town.tile in scope.tiles) return true;
  local memo = OpexAirServedMemo();
  return (town.tile in memo.tiles) || (("id" in town) && (town.id in memo.towns));
}

function OpexAirPlansDiscoverHubsIndexed(ctx, combo, airport, plane)
{
  local previous = OPEX_AIR_ORIGINS;
  OPEX_AIR_ORIGINS = { lines = ctx.lines, tiles = null };
  try {
    OpexAirPlansDiscoverHubsBeforeIndexed(ctx, combo, airport, plane);
  } catch (error) {
    OPEX_AIR_ORIGINS = previous;
    throw error;
  }
  OPEX_AIR_ORIGINS = previous;
}

function OpexAirPlansFindSitesIndexed(ctx, comboIndex, combo, airport, plane, resumingCombo)
{
  // La recherche tranchee peut s'arreter apres une seule ville.
  if (ctx.sliced) return OpexAirPlansFindSitesBeforeIndexed(ctx, comboIndex, combo, airport, plane, resumingCombo);
  local previous = OPEX_AIR_ORIGINS;
  OPEX_AIR_ORIGINS = { lines = ctx.lines, tiles = null };
  local result = null;
  try {
    result = OpexAirPlansFindSitesBeforeIndexed(ctx, comboIndex, combo, airport, plane, resumingCombo);
  } catch (error) {
    OPEX_AIR_ORIGINS = previous;
    throw error;
  }
  OPEX_AIR_ORIGINS = previous;
  return result;
}

function OpexInstallAirOrigins()
{
  ::OPEX_AIR_ORIGINS <- null;
  ::OpexAirPlansDiscoverHubsBeforeIndexed <- OpexAirPlansDiscoverHubs;
  ::OpexAirPlansFindSitesBeforeIndexed <- OpexAirPlansFindSites;
  ::OpexAirTownServedCatchmentBeforeIndexed <- OpexAirTownServedCatchment;
  ::OpexAirTownServedCatchment = OpexAirTownServedCatchmentIndexed;
  ::OpexAirPlansDiscoverHubs = OpexAirPlansDiscoverHubsIndexed;
  ::OpexAirPlansFindSites = OpexAirPlansFindSitesIndexed;
  ::OpexAirSortedTowns = OpexAirSortedTownsBinary;
}

/* C78.3 : le vivier aerien n'a plus de plafond arbitraire en nombre de villes.
 * La capacite spatiale garde le plafond en cellules utile aux petites cartes,
 * puis ajoute une borne lineaire en perimetre pour eviter O(n^2) sur 1024+. */
function OpexAirTownPoolLimit(towns)
{
  if (towns == null || towns.len() == 0) return 0;
  local minDistance = AIR_TOWN_MIN_DISTANCE > 0 ? AIR_TOWN_MIN_DISTANCE : 1;
  local cellsX = (AIMap.GetMapSizeX() + minDistance - 1) / minDistance;
  local cellsY = (AIMap.GetMapSizeY() + minDistance - 1) / minDistance;
  local gridCapacity = cellsX * cellsY;
  local perimeterCapacity = 4 * (cellsX + cellsY);
  local spatialCapacity = gridCapacity < perimeterCapacity ? gridCapacity : perimeterCapacity;
  if (spatialCapacity < 2 && towns.len() >= 2) spatialCapacity = 2;
  return towns.len() < spatialCapacity ? towns.len() : spatialCapacity;
}

/* AIR-RAYON-15 (air_served_catchment = 1). Une ville est servie si elle est ville d'origine d'une
 * ligne aerienne d'OpexAI, ou ville de rattachement d'un de ses aeroports (AIStation.GetNearestTown,
 * st->town, celle que compte le moteur), ou si son centre est dans le captage reel d'une de ses gares
 * aeriennes (AITileList_StationCoverage : emprise et rayon du type, modified_catchment, pieces
 * jointes). Tous les aeroports de la societe comptent (AIStationList), y compris ceux qui ne sont
 * plus dans les lignes : orphelin conserve, ligne ferraillee, rollback differe, Load court.
 * Pas de second aeroport dans une ville deja servie (decision utilisateur du 07/12) ; la garde de
 * construction par ancre (ClosestTown) est celle de la branche second-airport-level3.
 * La table des aeroports est reconstruite au premier appel de chaque mois (pieces jointes posees
 * apres coup) et apres toute construction ou demolition d'aeroport (OpexAirServedInvalidate). */
AIR_SERVED_MEMO <- null;

function OpexAirServedInvalidate()
{
  AIR_SERVED_MEMO = null;
}

function OpexAirServedMemo()
{
  local date = AIDate.GetCurrentDate();
  local memo = AIR_SERVED_MEMO;
  if (memo != null && date < memo.expires) return memo;
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  memo = { expires = month == 12 ? AIDate.GetDate(year + 1, 1, 1) : AIDate.GetDate(year, month + 1, 1),
           towns = {}, tiles = {} };
  local airports = AIStationList(AIStation.STATION_AIRPORT);
  local centres = null;
  for (local station = airports.Begin(); !airports.IsEnd(); station = airports.Next()) {
    local nearest = AIStation.GetNearestTown(station);
    if (AITown.IsValidTown(nearest)) memo.towns.rawset(nearest, true);
    if (centres == null) {
      centres = AIList();
      local towns = AITownList();
      for (local townId = towns.Begin(); !towns.IsEnd(); townId = towns.Next())
        centres.AddItem(AITown.GetLocation(townId), townId);
    }
    local covered = AITileList_StationCoverage(station);
    covered.KeepList(centres);
    for (local tile = covered.Begin(); !covered.IsEnd(); tile = covered.Next())
      memo.tiles.rawset(tile, true);
  }
  AIR_SERVED_MEMO = memo;
  return memo;
}

function OpexAirTownServedCatchment(town, lines)
{
  if (town == null || !("tile" in town)) return false;
  if (lines != null) {
    foreach (line in lines) {
      if (!("mode" in line) || line.mode != "air") continue;
      if (("originA" in line) && line.originA == town.tile) return true;
      if (("originB" in line) && line.originB == town.tile) return true;
    }
  }
  local memo = OpexAirServedMemo();
  return (town.tile in memo.tiles) || (("id" in town) && (town.id in memo.towns));
}

function OpexAirTownServed(town, lines, diag = null)
{
  local served = OpexAirTownServedCatchment(town, lines);
  if (DECISION_LOG && diag != null) {
    if (lines == null) diag.nullCalls++;
    else if (lines.len() == 0) diag.emptyCalls++;
    else diag.nonemptyCalls++;
    if (served) {
      diag.trueCalls++;
    } else {
      diag.falseCalls++;
      if (!(town.id in diag.loggedFalseTowns)) {
        diag.loggedFalseTowns[town.id] <- true;
        diag.loggedFalseCount++;
        local memo = OpexAirServedMemo();
        OpexDecide("AIR_TOWN_SERVED", "scan=" + diag.scan + " town_id=" + town.id
                   + " town_tile=" + town.tile + " rule=catchment"
                   + " line_count=" + (lines == null ? 0 : lines.len())
                   + " own_towns=" + memo.towns.len() + " covered_centres=" + memo.tiles.len()
                   + " verdict=0");
      }
    }
  }
  return served;
}

/* C83.1 : avec la limite historique de deux aeroports par ville, ce signal
 * donne directement le nombre de slots restants. Il n'est valable que lorsque
 * la regle de bruit est desactivee et que le conseil municipal n'est pas en
 * mode permissif (qui leve la limite). */
function OpexAirSlotSignalEnabled()
{
  return AIGameSettings.IsValid("economy.station_noise_level")
      && AIGameSettings.GetValue("economy.station_noise_level") == 0
      && AIGameSettings.IsValid("difficulty.town_council_tolerance")
      && AIGameSettings.GetValue("difficulty.town_council_tolerance") != 3;
}

function OpexAirSecondSlotOpen(town)
{
  /* Second aeroport dans une ville deja servie : niveau 2 seulement (difficulty.nut). */
  if (!OpexLevelAllows("second_airport_same_town")) return false;
  if (!OpexAirSlotSignalEnabled() || town == null
      || !("id" in town) || !AITown.IsValidTown(town.id)) return false;
  if (AITown.GetPopulation(town.id) < AIR_EARLY_SLOT_MIN_POP) return false;
  return AITown.GetAllowedNoise(town.id) == 1;
}

/* Ville debitee par le moteur pour un aeroport : ClosestTown de l'ancre
 * (CmdBuildAirport), pas GetNearestTown ni la ville commerciale du site. */
function OpexAirSlotTownId(anchor)
{
  if (anchor == null || !AIMap.IsValidTile(anchor)) return -1;
  local townId = AITile.GetClosestTown(anchor);
  if (townId >= 0 && AITown.IsValidTown(townId)) return townId;
  return -1;
}

/* Garde de construction (second_airport_same_town) : premiere ville de rattachement d'un
 * aeroport NEUF du plan ou Opex a deja un aeroport, -1 sinon. Ville d'un aeroport existant :
 * AIStation.GetNearestTown (st->town, celle que compte le moteur) ; ville d'une ancre neuve :
 * OpexAirSlotTownId (ClosestTown, celle que CmdBuildAirport donnera a la station). Deux ancres
 * neuves dans la meme ville comptent aussi. Un aeroport reutilise (hub) n'en ajoute aucun. */
function OpexAirPlanOwnTownTaken(plan)
{
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  local townA = (!reuseA && ("siteA" in plan) && plan.siteA != null && ("anchor" in plan.siteA))
      ? OpexAirSlotTownId(plan.siteA.anchor) : -1;
  local townB = (!reuseB && ("siteB" in plan) && plan.siteB != null && ("anchor" in plan.siteB))
      ? OpexAirSlotTownId(plan.siteB.anchor) : -1;
  if (townA < 0 && townB < 0) return -1;
  if (townA >= 0 && townA == townB) return townA;
  local ownAirports = AIStationList(AIStation.STATION_AIRPORT);
  for (local st = ownAirports.Begin(); !ownAirports.IsEnd(); st = ownAirports.Next()) {
    local ownTown = AIStation.GetNearestTown(st);
    if (ownTown < 0) continue;
    if (ownTown == townA || ownTown == townB) return ownTown;
  }
  return -1;
}

/* Garde de construction du niveau Easy : ville d'un aeroport NEUF du bout `end` ("A" ou "B")
 * que la regle du niveau (OpexTownAirportAllowedByLevel) refuse, -1 sinon. Deux villes quand elles
 * different : celle du projet (plan.siteX.town, celle de la recherche) et celle que le moteur
 * donnera a la station (OpexAirSlotTownId). Un aeroport reutilise (hub) n'est pas controle.
 * La regle est lue sur les populations du jour : une table sans `pop` et aucun catalogue. Le
 * releve du catalogue peut dater de plusieurs semaines, et une ville a la limite du quart
 * superieur peut avoir change de rang depuis. `catalog` reste dans la signature pour les
 * appelants ; il n'est plus lu ici. */
function OpexAirPlanEndLevelRefusedTown(plan, end, catalog)
{
  local reuseKey = "reuse" + end;
  if ((reuseKey in plan) && plan[reuseKey]) return -1;
  local siteKey = "site" + end;
  local site = (siteKey in plan) ? plan[siteKey] : null;
  if (site == null) return -1;
  local town = ("town" in site) ? site.town : null;
  local townId = (town != null && ("id" in town)) ? town.id : -1;
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel({ id = townId })) return townId;
  local slotTownId = ("anchor" in site) ? OpexAirSlotTownId(site.anchor) : -1;
  if (slotTownId < 0 || slotTownId == townId) return -1;
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel({ id = slotTownId })) return slotTownId;
  return -1;
}

function OpexAirOwnSlotTownCounts()
{
  local counts = {};
  local ownAirports = AIStationList(AIStation.STATION_AIRPORT);
  for (local st = ownAirports.Begin(); !ownAirports.IsEnd(); st = ownAirports.Next()) {
    local townId = OpexAirSlotTownId(AIStation.GetLocation(st));
    if (townId < 0) continue;
    local n = (townId in counts) ? counts[townId] : 0;
    counts.rawset(townId, n + 1);
  }
  return counts;
}

function OpexAirNoteNoSiteReason(probes, reason)
{
  if (!PROBE_BOTTLENECK_ENABLED || probes == null) return;
  if ("airSiteRejection" in probes) probes.airSiteRejection = reason;
  else probes.airSiteRejection <- reason;
}

/* C83.1 : petit ensemble surveille par la course reactive. Contrairement a
 * OpexAirSortedTowns, ce helper ne trie jamais tout le catalogue : il maintient
 * seulement les K plus grandes villes, donc O(n*K) avec K=6 au defaut. */
function OpexAirWatchTownSlots(towns)
{
  local best = [];
  if (!OpexAirSlotSignalEnabled() || towns == null || OPEX_AIR_SLOT_TARGET_TOWNS <= 0) {
    return best;
  }
  foreach (town in towns) {
    if (town == null || !("id" in town) || !AITown.IsValidTown(town.id)) continue;
    local pop = AITown.GetPopulation(town.id);
    if (pop < AIR_EARLY_SLOT_MIN_POP) continue;
    local item = { town = town, pop = pop };
    local pos = best.len();
    while (pos > 0 && best[pos - 1].pop < pop) pos--;
    if (pos >= OPEX_AIR_SLOT_TARGET_TOWNS) continue;
    best.insert(pos, item);
    if (best.len() > OPEX_AIR_SLOT_TARGET_TOWNS) best.pop();
  }
  local out = [];
  foreach (item in best) out.append(item.town);
  return out;
}

/* [!] Une ligne aerienne stocke des TUILES d'aeroport dans stationA/stationB, malgre leur nom :
 * OpexBuildAirRoute calcule bien les StationID (`:831-832`) puis rend `result.stationA = airportA`,
 * la tuile. main.nut lit ces champs comme des tuiles partout (`GetStationID(line.stationA)` en
 * :1046, :1319, :2034) -- la convention "tuile" est donc la bonne. Seul le code de hub ci-dessous
 * les prenait pour des StationID deja resolus, avec trois consequences mesurees le 2026-09-03 :
 *   1. la garde `alreadyConnected` comparait un StationID a une tuile : TOUJOURS fausse, d'ou
 * plusieurs liaisons inutiles entre les memes villes,
 *   2. la decouverte de hub testait `IsAirportTile()` sur un CENTRE-VILLE : toujours fausse, donc
 *      tous les aeroports tombaient dans le repli "orphelins" avec `routes = 0` code en dur ;
 *   3. `routes = 0` rendait le plafond `maxRoutes` inoperant ET annulait la decote de saturation
 *      `hubMonthly / (routes + 1)`, qui divisait donc toujours par 1.
 * Resoudre la tuile en StationID repare les trois d'un coup. */
function OpexAirLineStationId(line, which)
{
  local tile = (which == 0) ? line.stationA : line.stationB;
  if (tile == null || !AIMap.IsValidTile(tile)) return -1;
  return AIStation.GetStationID(tile);
}

/* Levier A : calcul du seuil de population pour le quart superieur de la carte (top 25%). */
function OpexTownPopulationTopQuartileThreshold(catalog = null)
{
  local pops = [];
  if (catalog != null && ("towns" in catalog) && catalog.towns != null && catalog.towns.len() > 0) {
    foreach (t in catalog.towns) pops.append(t.pop);
  } else {
    local towns = AITownList();
    for (local t = towns.Begin(); !towns.IsEnd(); t = towns.Next()) {
      pops.append(AITown.GetPopulation(t));
    }
  }
  if (pops.len() == 0) return 0;
  pops.sort();
  return pops[pops.len() * 3 / 4];
}

/* Levier A : nombre d'aeroports rivaux dans une ville. */
function OpexTownRivalAirports(townId, ownCounts = null)
{
  if (!AITown.IsValidTown(townId)) return 0;
  local own = 0;
  if (ownCounts != null && (townId in ownCounts)) own = ownCounts[townId];
  else {
    local counts = OpexAirOwnSlotTownCounts();
    if (townId in counts) own = counts[townId];
  }
  if (OpexAirSlotSignalEnabled()) {
    local noise = AITown.GetAllowedNoise(townId);
    local rivals = 2 - noise - own;
    return rivals > 0 ? rivals : 0;
  }
  local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local center = AITown.GetLocation(townId);
  if (!AIMap.IsValidTile(center)) return 0;
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local radius = STATION_SEARCH_RADIUS;
  local minX = cx - radius < 1 ? 1 : cx - radius;
  local minY = cy - radius < 1 ? 1 : cy - radius;
  local maxX = cx + radius > AIMap.GetMapSizeX() - 2 ? AIMap.GetMapSizeX() - 2 : cx + radius;
  local maxY = cy + radius > AIMap.GetMapSizeY() - 2 ? AIMap.GetMapSizeY() - 2 : cy + radius;
  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(minX, minY), AIMap.GetTileIndex(maxX, maxY));
  tiles.Valuate(AITile.IsStationTile);
  tiles.KeepValue(1);
  local rivals = 0;
  local seenStations = {};
  foreach (tile, _ in tiles) {
    local owner = AITile.GetOwner(tile);
    if (owner != me && AICompany.ResolveCompanyID(owner) != AICompany.COMPANY_INVALID && AIAirport.IsAirportTile(tile)) {
      if (AITile.GetClosestTown(tile) == townId) {
        local stId = AIStation.GetStationID(tile);
        if (!(stId in seenStations)) {
          seenStations.rawset(stId, true);
          rivals++;
        }
      }
    }
  }
  return rivals;
}

/* Levier A : verification d'autorisation d'un aeroport dans une ville selon le niveau actif.
 * Niveau 0 : jamais d'aeroport dans une ville ou un concurrent a deja un aeroport.
 * Ancien Medium (garde masquee en Easy) : ne jamais prendre le dernier creneau d'une ville ou un concurrent est seul
 *            (1 rival, 0 a nous), sauf si la population est dans le quart superieur.
 * Medium et Hard : retour avant le scan. */
function OpexTownAirportAllowedByLevel(town, ownCounts = null, topPopThreshold = -1, catalog = null)
{
  local allowRivalTown = OpexLevelAllows("airport_rival_town");
  local allowPreemptLast = OpexLevelAllows("preempt_last_airport_slot");
  if (allowRivalTown && allowPreemptLast) return true;

  if (town == null || !("id" in town) || !AITown.IsValidTown(town.id)) return true;

  local rivals = OpexTownRivalAirports(town.id, ownCounts);

  /* Niveau 0 : refus si un rival est present */
  if (!allowRivalTown && rivals > 0) {
    if (DECISION_LOG) {
      OpexDecide("LEVEL_SKIP", "feature=airport_rival_town town=" + town.id + " rivals=" + rivals);
    }
    return false;
  }

  /* Si la ville rivale est permise : refus si dernier creneau pris a un rival seul hors quart superieur */
  if (!allowPreemptLast) {
    local own = 0;
    if (ownCounts != null && (town.id in ownCounts)) own = ownCounts[town.id];
    else {
      local counts = OpexAirOwnSlotTownCounts();
      if (town.id in counts) own = counts[town.id];
    }
    if (own == 0 && rivals == 1) {
      local isLastSlot = (AITown.GetAllowedNoise(town.id) == 1);
      if (isLastSlot) {
        local pop = ("pop" in town) ? town.pop : AITown.GetPopulation(town.id);
        if (topPopThreshold < 0) {
          topPopThreshold = OpexTownPopulationTopQuartileThreshold(catalog);
        }
        if (pop < topPopThreshold) {
          if (DECISION_LOG) {
            OpexDecide("LEVEL_SKIP", "feature=preempt_last_airport_slot town=" + town.id + " pop=" + pop + " top_pop=" + topPopThreshold);
          }
          return false;
        }
      }
    }
  }

  return true;
}
