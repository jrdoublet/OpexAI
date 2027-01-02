// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Lignes routieres : bus ville<->ville, et camions industrie->industrie / industrie->ville.
 *
 * Une recherche complete du chemin peut absorber le budget du tour avant
 * meme la verification des arrets. Pour les liaisons simples, echantillonner
 * des sites d'arret dans le rayon de chaque extremite. Relier leurs facades
 * par un trace en L. Chaque choix du premier axe donne un coude different.
 * Essayer les deux orientations permet de contourner certains obstacles
 * en gardant un cout de recherche borne. Verifier chaque troncon avec
 * BuildRoad sous AITestMode avant de passer a la construction.
 *
 * La position de l'entree compte autant que celle de l'arret. Un vehicule
 * doit pouvoir quitter le depot, rejoindre les deux arrets et en ressortir.
 * Un depot proche mais sur une voie separee ne peut pas assurer le service.
 * Les arrets en cul-de-sac exigent aussi un materiel adapte. Le catalogue
 * ecarte les vehicules articules car ils ne peuvent pas y faire demi-tour.
 * La verification du trace porte donc sur la continuite entre les facades.
 *
 * La premiere version construisait une seule liaison voyageurs, choisie en
 * balayant toutes les paires de villes de la carte. Elle est devenue un constructeur par candidat
 * -- les alternatives naissent dans candidates.nut et la decision vit dans projects.nut ; ce
 * fichier ne fait plus que planifier et batir la paire qu'on lui donne.
 */

ROAD_MAX_TRACE_TILES <- ROAD_FREIGHT_DIST_BANDS ? 128 : 48;
ROAD_TOWN_SEARCH_RADIUS <- 16;
ROAD_INDUSTRY_SEARCH_RADIUS <- 5;
ROAD_MAX_SITE_PROBES <- 64;
ROAD_MAX_SITES_PER_END <- 4;
ROAD_MAX_TRACE_TRIALS <- 48;
ROAD_CAPITAL_MARGIN <- 1000;
ROAD_DEPOT_MIN_STOP_DISTANCE <- 3;
ROAD_PAX_VOIRIE_SAME_TOWN_MAX_DIST <- 12;
/* Pax : arrets traversants SUR la voirie existante (AAAHogEx). Le depot reste hors route.
 * Defaut 0. Ce n'est PAS le jet DT de 2026-08-28 (912 k ops en remplacement du L) : ici on
 * n'echantillonne que des IsRoadTile et on relie par BFS sur la voirie, sans scier les maisons.
 * MIN_PAIR suit la regle d'AAAHogEx. Sous 6 tuiles le depot (marge de 3) est impossible et
 * CmdBuildRoadStop rend TOO_CLOSE / BSTOP. */
ROAD_PAX_VOIRIE_MIN_PAIR <- ROAD_BUS_STOP_MIN_DISTANCE;

function OpexRoadInMap(x, y)
{
  return x >= 0 && y >= 0 && x < AIMap.GetMapSizeX() && y < AIMap.GetMapSizeY();
}

/* Un troncon peut etre constructible seul alors que le virage complet
 * echouerait avec ERR_LAND_SLOPED_WRONG (264).
 *
 * Cause : AITestMode valide chaque arete ISOLEMENT, sur la carte telle qu'elle est AVANT que nous
 * n'ayons rien pose. Or une tuile qui recoit des bits de route sur DEUX axes -- le coin du L, la
 * facade d'un arret (bit du trace + bit vers l'arret), la facade du depot (idem) -- n'est
 * constructible en deux axes que si elle est PLATE. Sur une pente, le jeu pose une fondation pour
 * un axe et refuse l'autre. Chaque arete passait donc son test isole, et la pose reelle echouait
 * des que la deuxieme direction arrivait sur la meme tuile.
 *
 * Exiger la platitude sur ces seules tuiles est volontairement conservateur : une longue portion
 * droite en pente reste acceptee (elle ne porte qu'un axe), seuls les points de jonction sont
 * contraints. Le cout d'un faux negatif est un candidat perdu ; celui d'un faux positif est une
 * transaction batie a moitie puis annulee, argent et opcodes compris. */
function OpexRoadIsFlat(tile)
{
  return AITile.GetSlope(tile) == AITile.SLOPE_FLAT;
}

/* Le type d'arret depend de la cargaison. Les bus utilisent les arrets de bus
 * et les camions les aires de chargement. Le jeu peut accepter la construction
 * d'un arret du mauvais type, puis laisser les vehicules sans chargement.
 * Choisir le type des la recherche des sites pour tester les memes contraintes
 * que celles de la construction. */
function OpexRoadStopKind(cargo)
{
  if (AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS)) {
    return { vehType = AIRoad.ROADVEHTYPE_BUS, stationType = AIStation.STATION_BUS_STOP };
  }
  return { vehType = AIRoad.ROADVEHTYPE_TRUCK, stationType = AIStation.STATION_TRUCK_STOP };
}

function OpexRoadAppendSegment(trace, from, to)
{
  local x = AIMap.GetTileX(from);
  local y = AIMap.GetTileY(from);
  local tx = AIMap.GetTileX(to);
  local ty = AIMap.GetTileY(to);
  while (x != tx) {
    local nx = x + (x < tx ? 1 : -1);
    local next = AIMap.GetTileIndex(nx, y);
    trace.append({ from = AIMap.GetTileIndex(x, y), to = next });
    x = nx;
  }
  while (y != ty) {
    local ny = y + (y < ty ? 1 : -1);
    local next = AIMap.GetTileIndex(x, ny);
    trace.append({ from = AIMap.GetTileIndex(x, y), to = next });
    y = ny;
  }
}

function OpexRoadTrace(from, to, firstHorizontal)
{
  local corner = firstHorizontal
    ? AIMap.GetTileIndex(AIMap.GetTileX(to), AIMap.GetTileY(from))
    : AIMap.GetTileIndex(AIMap.GetTileX(from), AIMap.GetTileY(to));
  /* Le coin est la seule tuile du L a porter les deux axes ; sur une pente le second est refuse
   * (cf. OpexRoadIsFlat). Un trace parfaitement droit n'a pas de coin -- corner y vaut alors l'une
   * des deux extremites, dont la platitude est deja exigee comme facade d'arret. */
  if (corner != from && corner != to && !OpexRoadIsFlat(corner)) return [];
  local out = [];
  OpexRoadAppendSegment(out, from, corner);
  OpexRoadAppendSegment(out, corner, to);
  return out;
}

/* Un retour positif de BuildRoad n'est jamais une preuve : le predicat est la connectivite.
 * AITestMode ne modifie pas la carte, donc chaque arete est evaluee independamment. C'est
 * suffisant pour un L : une arete n'a pas besoin qu'une autre ait ete posee auparavant. */
function OpexRoadTraceBuildable(trace)
{
  foreach (edge in trace) {
    if (AIRoad.AreRoadTilesConnected(edge.from, edge.to)) continue;
    local buildable = false;
    { local test = AITestMode(); buildable = AIRoad.BuildRoad(edge.from, edge.to); }
    if (!buildable) return false;
  }
  return true;
}

/* Sites d'arret candidats autour d'une extremite, testes AVANT toute mutation.
 *
 * Etre proche du centre administratif ne prouve pas qu'une maison se trouve dans le bassin : la
 * premiere sonde construisait deux arrets a note -1. GetCargoProduction (ou
 * GetCargoAcceptance a l'arrivee d'une ligne de fret) sur l'empreinte exacte de l'arret elimine
 * ces faux sites avant un seul cout.
 *
 * `townId >= 0` contraint la recherche a rester dans la ville visee ; une extremite industrielle
 * passe -1, la contrainte n'ayant alors aucun sens (une industrie appartient a la ville la plus
 * proche, qui peut etre celle de l'autre extremite).
 *
 * Auparavant, la facade devait deja comporter une route pour ancrer l'arret sur la voirie
 * municipale. Cette exigence est levee (2026-08-29) : elle rendait toute industrie non desservie
 * par une route inatteignable, c'est-a-dire la majorite d'entre elles, et le fret est precisement
 * l'objet de cette generalisation. Le trace que nous batissons relie les deux facades, donc la
 * facade n'a pas besoin de preexister -- BuildRoad(front, tile) sous AITestMode prouve deja
 * qu'elle est constructible. La preference pour une facade deja routiere reste, mais comme un
 * BONUS de classement (moins de tuiles a payer, aucune demolition), plus comme un filtre. */
/* `requireCargo = false` : accepter un emplacement qui ne produit NI n'accepte de cargo par
 * lui-meme. C'est le cas du bout HUB d'une ligne de rabattage : la gare ou l'aeroport vise n'est
 * ni une source ni un puits au sens de la carte d'acceptation -- le cargo est celui que le bus
 * apporte. Exiger une production (le defaut pax) ou une acceptation (le defaut fret) y rend
 * un refus SITEB meme si le transfert est possible. Desactiver cette exigence
 * pour l'extremite qui dessert le point de correspondance. */
function OpexRoadSites(center, townId, cargo, vehType, coverage, wantProduction, radius,
                       otherCenter, requireCargo = true, excludeTiles = null,
                       existingOnly = false)
{
  /* Levier B, Easy : pas de chargement sur industrie primaire rival-servie */
  if (OPEX_LEVEL_LIMITS && wantProduction && townId < 0) {
    local indId = AIIndustry.GetIndustryID(center);
    if (indId >= 0 && OpexIndustryPrimaryRivalServed(indId, center, coverage)) {
      return { sites = [], stats = null };
    }
  }

  /* Levier B, Niveau 0 : rejet si le rayon de captage chevauche celui d'une gare rivale */
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
    local res = OpexRoadSitesGated(center, townId, cargo, vehType, coverage, wantProduction, radius, otherCenter, requireCargo, excludeTiles, existingOnly);
    if (res != null && ("sites" in res) && res.sites != null) {
      local filtered = [];
      foreach (s in res.sites) {
        local tx = AIMap.GetTileX(s.tile);
        local ty = AIMap.GetTileY(s.tile);
        if (!OpexStationEncroachesRival(tx, ty, tx, ty, coverage)) {
          filtered.append(s);
        }
      }
      res.sites = filtered;
    }
    return res;
  }

  return OpexRoadSitesGated(center, townId, cargo, vehType, coverage, wantProduction, radius, otherCenter, requireCargo, excludeTiles, existingOnly);
}

function OpexRoadIsForbidden(tile, stopA, stopB)
{
  return tile == stopA.tile || tile == stopB.tile;
}

/* Une route qui traverse l'emplacement d'un futur arret en cul-de-sac
 * semble continue tant que le terrain est libre. AITestMode peut donc
 * valider le trace complet. Lors de la pose, BuildRoadStation remplace
 * la route par un arret accessible uniquement depuis sa facade.
 * Le bus qui rejoint cette entree ne peut alors plus poursuivre son
 * trajet vers l'autre gare. Verifier la position de chaque corps d'arret
 * avant de poser le premier troncon. Les deux facades font au contraire
 * partie du chemin et doivent rester accessibles aux vehicules venant
 * du depot ou de l'autre extremite. */
function OpexRoadTraceHitsStop(trace, stopTile)
{
  foreach (edge in trace) {
    if (edge.from == stopTile || edge.to == stopTile) return true;
  }
  return false;
}

/* Le depot est decide sur le L planifie mais pose apres lui. Il n'est pas construit dans une
 * boucle de gare : deux arrets simples suffisent a l'increment, la boucle est une amelioration de
 * capacite a mesurer plus tard, pas un pretexte a ajouter des stations.
 *
 * Bug racine du bus fige (2026-08-28, prouve dans le source du jeu, road_cmd.cpp:1151 /
 * script_road.cpp:524) : CmdBuildRoadDepot ne construit QUE sur sa propre tuile ; il ne touche
 * jamais "front". AIRoad.BuildRoadDepot(tile, front) se contente de calculer une DiagDirection a
 * partir de la geometrie tile/front et de la passer a cette commande -- "front" ne recoit donc
 * JAMAIS le bit de route perpendiculaire dont le depot a besoin, sauf si quelque chose d'autre l'a
 * deja construit. Comme "front" est ici toujours l'interieur d'un segment DROIT du trace, seuls
 * les deux bits dans l'axe du trace y existent (poses par OpexRoadBuildTrace) -- jamais le bit
 * perpendiculaire vers le depot. D'ou la mesure : bus fige EXACTEMENT sur la tuile du depot (RL),
 * vitesse qui oscille sans jamais avancer (RV/RQ) -- il ne peut litteralement pas monter sur
 * "front", quel que soit le nombre d'annees. Chaque site candidat doit donc AUSSI poser ce bit
 * manquant avec BuildRoad(front, tile) avant BuildRoadDepot -- cf. OpexBuildRoadRoute. */
function OpexRoadFindDepot(trace, stopA, stopB, driveThrough = false,
                           excludedSites = null, excludedFronts = null)
{
  local offsets = [[1, 0], [-1, 0], [0, 1], [0, -1]];
  local seen = {};
  /* [!] MESURE DU 2026-08-29 (meme campagne) : l'autre moitie des 21 echecs etait un DEPOT en
   * ERR_AREA_NOT_CLEAR (260), c'est-a-dire "il faut d'abord enlever la route". La cause est la
   * meme dissymetrie plan/pose que ci-dessus, sous un autre angle : les quatre voisins d'une
   * facade sont testes sur la carte AVANT la pose du trace, et deux d'entre eux -- ceux dans
   * l'axe -- SONT le trace. Vides et constructibles au test, ils portent une route au moment de
   * batir le depot. Ce cas passait inapercu avec une seule tentative par partie et
   * un echec s'y lisait comme "pas de site", pas comme un bug.
   *
   * Le trace est indexe une fois ici plutot que parcouru pour chaque candidat : la recherche
   * examine jusqu'a quatre voisins de chacune de ses ~25 tuiles. */
  local onTrace = {};
  foreach (edge in trace) {
    if (!(edge.from in onTrace)) onTrace.rawset(edge.from, true);
    if (!(edge.to in onTrace)) onTrace.rawset(edge.to, true);
  }
  /* Parcourir tout le trace depuis le depart. Pres d'une ville, le terrain
   * peut etre entierement occupe d'un cote et libre de l'autre. Limiter la
   * recherche a la moitie de la route proche de la destination pourrait
   * ecarter tous les emplacements de depot constructibles. */
  foreach (edge in trace) {
    local fronts = [edge.from, edge.to];
    foreach (front in fronts) {
      if (front in seen) continue;
      seen.rawset(front, true);
      if (excludedFronts != null && front in excludedFronts) continue;
      /* Le trace commence sur la facade de l'arret de depart. Le premier
       * emplacement de depot trouve risque donc de partager cette entree.
       * Decaler simplement le depot d'une case peut encore bloquer les bus
       * qui doivent tourner pour charger. Ecarter tout le voisinage des
       * deux arrets avec ROAD_DEPOT_MIN_STOP_DISTANCE. La distance s'applique
       * aux deux extremites pour laisser de la place aux manoeuvres, y compris
       * lorsque le chemin revient pres de la gare apres avoir tourne.
       * La reference choisie depend du type d'arret. */
      /* DT : l'arret EST sur le trace, stop.front aussi. Mesurer au corps (tile) sinon
       * le filet de 3 avale tout un bus intra-ville. Cul-de-sac : garder la facade. */
      local keepA = driveThrough ? stopA.tile : stopA.front;
      local keepB = driveThrough ? stopB.tile : stopB.front;
      if (AIMap.DistanceManhattan(front, keepA) < ROAD_DEPOT_MIN_STOP_DISTANCE) continue;
      if (AIMap.DistanceManhattan(front, keepB) < ROAD_DEPOT_MIN_STOP_DISTANCE) continue;
      /* La facade du depot porte elle aussi deux axes : le trace et le raccord vers le depot. */
      if (!OpexRoadIsFlat(front)) continue;
      local x = AIMap.GetTileX(front);
      local y = AIMap.GetTileY(front);
      foreach (offset in offsets) {
        local x2 = x + offset[0];
        local y2 = y + offset[1];
        if (!OpexRoadInMap(x2, y2)) continue;
        local tile = AIMap.GetTileIndex(x2, y2);
        /* Feeder-only recovery may exclude a depot whose frontage was
         * occupied when actually built. Default null keeps ROAD unchanged. */
        if (excludedSites != null && tile in excludedSites) continue;
        if (OpexRoadIsForbidden(tile, stopA, stopB)) continue;
        if (tile in onTrace) continue;      // cf. le commentaire ERR_AREA_NOT_CLEAR ci-dessus
        if (!OpexRoadIsFlat(tile)) continue;
        /* Les deux commandes doivent passer sous AITestMode : BuildRoad(front, tile) prouve que le
         * raccord manquant (cf. commentaire ci-dessus) est constructible, BuildRoadDepot(tile,
         * front) que le depot lui-meme l'est. Ni l'une ni l'autre seule ne suffit. */
        local ok = false;
        { local test = AITestMode();
          ok = AIRoad.BuildRoad(front, tile) && AIRoad.BuildRoadDepot(tile, front); }
        if (ok) return { tile = tile, front = front };
      }
    }
  }
  return null;
}

function OpexRoadTraceMulti(from, to, variant)
{
  local x1 = AIMap.GetTileX(from);
  local y1 = AIMap.GetTileY(from);
  local x2 = AIMap.GetTileX(to);
  local y2 = AIMap.GetTileY(to);

  if (variant == 0) return OpexRoadTrace(from, to, true);
  if (variant == 1) return OpexRoadTrace(from, to, false);
  if (variant == 2) {
    local xmid = (x1 + x2) / 2;
    local firstRouteTile = AIMap.GetTileIndex(xmid, y1);
    local secondRouteTile = AIMap.GetTileIndex(xmid, y2);
    if (!OpexRoadIsFlat(firstRouteTile) || !OpexRoadIsFlat(secondRouteTile)) return [];
    local out = [];
    OpexRoadAppendSegment(out, from, firstRouteTile);
    OpexRoadAppendSegment(out, firstRouteTile, secondRouteTile);
    OpexRoadAppendSegment(out, secondRouteTile, to);
    return out;
  }
  if (variant == 3) {
    local ymid = (y1 + y2) / 2;
    local firstRouteTile = AIMap.GetTileIndex(x1, ymid);
    local secondRouteTile = AIMap.GetTileIndex(x2, ymid);
    if (!OpexRoadIsFlat(firstRouteTile) || !OpexRoadIsFlat(secondRouteTile)) return [];
    local out = [];
    OpexRoadAppendSegment(out, from, firstRouteTile);
    OpexRoadAppendSegment(out, firstRouteTile, secondRouteTile);
    OpexRoadAppendSegment(out, secondRouteTile, to);
    return out;
  }
  if (variant == 4) {
    local xmid = (x1 + x2) / 2 + 1;
    if (!OpexRoadInMap(xmid, y1) || !OpexRoadInMap(xmid, y2)) return [];
    local firstRouteTile = AIMap.GetTileIndex(xmid, y1);
    local secondRouteTile = AIMap.GetTileIndex(xmid, y2);
    if (!OpexRoadIsFlat(firstRouteTile) || !OpexRoadIsFlat(secondRouteTile)) return [];
    local out = [];
    OpexRoadAppendSegment(out, from, firstRouteTile);
    OpexRoadAppendSegment(out, firstRouteTile, secondRouteTile);
    OpexRoadAppendSegment(out, secondRouteTile, to);
    return out;
  }
  if (variant == 5) {
    local ymid = (y1 + y2) / 2 + 1;
    if (!OpexRoadInMap(x1, ymid) || !OpexRoadInMap(x2, ymid)) return [];
    local firstRouteTile = AIMap.GetTileIndex(x1, ymid);
    local secondRouteTile = AIMap.GetTileIndex(x2, ymid);
    if (!OpexRoadIsFlat(firstRouteTile) || !OpexRoadIsFlat(secondRouteTile)) return [];
    local out = [];
    OpexRoadAppendSegment(out, from, firstRouteTile);
    OpexRoadAppendSegment(out, firstRouteTile, secondRouteTile);
    OpexRoadAppendSegment(out, secondRouteTile, to);
    return out;
  }
  /* Try four signed offsets from the midpoint within the rectangle.
   * Variants 0..5 remain untouched and take precedence in the planner. */
  if (variant >= 6 && variant <= 9) {
    local firstRouteTile = null;
    local secondRouteTile = null;
    if (variant == 6 || variant == 7) {
      local xmid = (x1 + x2) / 2 - (variant == 6 ? 1 : 2);
      if (xmid < (x1 < x2 ? x1 : x2) || xmid > (x1 > x2 ? x1 : x2)
        || !OpexRoadInMap(xmid, y1) || !OpexRoadInMap(xmid, y2)) return [];
      firstRouteTile = AIMap.GetTileIndex(xmid, y1);
      secondRouteTile = AIMap.GetTileIndex(xmid, y2);
    } else {
      local ymid = (y1 + y2) / 2 - (variant == 8 ? 1 : 2);
      if (ymid < (y1 < y2 ? y1 : y2) || ymid > (y1 > y2 ? y1 : y2)
        || !OpexRoadInMap(x1, ymid) || !OpexRoadInMap(x2, ymid)) return [];
      firstRouteTile = AIMap.GetTileIndex(x1, ymid);
      secondRouteTile = AIMap.GetTileIndex(x2, ymid);
    }
    if (!OpexRoadIsFlat(firstRouteTile) || !OpexRoadIsFlat(secondRouteTile)) return [];
    local out = [];
    OpexRoadAppendSegment(out, from, firstRouteTile);
    OpexRoadAppendSegment(out, firstRouteTile, secondRouteTile);
    OpexRoadAppendSegment(out, secondRouteTile, to);
    return out;
  }
  return [];
}

/* Un arret traversant n'a qu'un axe : le bus ne peut entrer/sortir que par front ou son oppose. */
function OpexRoadOnDtAxis(tile, front, other)
{
  if (front == null) return true;
  local back = tile - (front - tile);
  return other == front || other == back;
}

function OpexRoadOurBusTiles()
{
  local out = [];
  local stations = AIStationList(AIStation.STATION_BUS_STOP);
  for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
    /* GetLocation ne renvoie qu'une tuile arbitraire de la gare multimodale. Une gare peut avoir
     * plusieurs quais bus, notamment un arret joint a un aeroport : enumerer les vraies tuiles. */
    local tiles = AITileList_StationType(id, AIStation.STATION_BUS_STOP);
    for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next()) out.append(tile);
  }
  return out;
}

function OpexRoadTileTooClose(tile, others, minDist)
{
  if (others == null) return false;
  foreach (other in others) {
    if (AIMap.DistanceManhattan(tile, other) < minDist) return true;
  }
  return false;
}

function OpexRoadSiteFrontToward(site, targetTile)
{
  if (site == null) return -1;
  if (!("driveThrough" in site) || !site.driveThrough) return site.front;
  if (!("front2" in site) || site.front2 == null || site.front2 < 0) return site.front;
  if (AIMap.DistanceManhattan(site.front2, targetTile) < AIMap.DistanceManhattan(site.front, targetTile)) {
    return site.front2;
  }
  return site.front;
}

function OpexRoadBusSiteStillBuildable(site)
{
  if (site == null || !("tile" in site) || !("front" in site)) return false;
  if (!AIMap.IsValidTile(site.tile) || !AIMap.IsValidTile(site.front)) return false;
  if (AITile.IsStationTile(site.tile) || AIRoad.IsRoadDepotTile(site.tile)) return false;
  local liveBusStops = OpexRoadOurBusTiles();
  if (OpexRoadTileTooClose(site.tile, liveBusStops, ROAD_BUS_STOP_MIN_DISTANCE)) return false;
  local isDriveThrough = ("driveThrough" in site) && site.driveThrough;
  local ok = false;
  {
    local test = AITestMode();
    if (isDriveThrough) {
      ok = AIRoad.IsRoadTile(site.tile) && AIRoad.IsRoadTile(site.front)
          && AIRoad.AreRoadTilesConnected(site.tile, site.front)
          && AIRoad.BuildDriveThroughRoadStation(site.tile, site.front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
    } else {
      ok = (AIRoad.IsRoadTile(site.front) || AITile.IsBuildable(site.front))
          && AIRoad.BuildRoad(site.front, site.tile)
          && AIRoad.BuildRoadStation(site.tile, site.front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
    }
  }
  return ok;
}

/* Recherche native des sites de bus sur le modele des aeroports.
 * Valuate natifs sans boucle Squirrel sur les tuiles; budget d'opcodes borne. */
function OpexRoadFindTownBusSite(town, cargo, coverage)
{
  if (town == null || !("id" in town) || cargo < 0 || coverage < 0) return null;
  if (town.id in ROAD_BUS_SITE_CACHE) {
    local cached = ROAD_BUS_SITE_CACHE[town.id];
    if (cached != null && OpexRoadBusSiteStillBuildable(cached)) {
      return cached;
    }
    delete ROAD_BUS_SITE_CACHE[town.id];
  }

  local pop = ("pop" in town && town.pop > 0) ? town.pop : AITown.GetPopulation(town.id);
  local r = 5 + (sqrt(pop > 0 ? pop : 0) / 8).tointeger();
  if (r > 16) r = 16;
  if (r < 5) r = 5;

  local center = ("tile" in town && AIMap.IsValidTile(town.tile)) ? town.tile : AITown.GetLocation(town.id);
  if (!AIMap.IsValidTile(center)) return null;

  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local minX = cx - r; if (minX < 1) minX = 1;
  local minY = cy - r; if (minY < 1) minY = 1;
  local maxX = cx + r; if (maxX >= AIMap.GetMapSizeX() - 1) maxX = AIMap.GetMapSizeX() - 2;
  local maxY = cy + r; if (maxY >= AIMap.GetMapSizeY() - 1) maxY = AIMap.GetMapSizeY() - 2;
  if (minX > maxX || minY > maxY) {
    ROAD_BUS_SITE_CACHE[town.id] <- null;
    return null;
  }

  local tiles = AITileList();
  tiles.AddRectangle(AIMap.GetTileIndex(minX, minY), AIMap.GetTileIndex(maxX, maxY));
  tiles.Valuate(AITile.IsWaterTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.IsCoastTile);
  tiles.KeepValue(0);
  tiles.Valuate(AITile.GetClosestTown);
  tiles.KeepValue(town.id);
  tiles.Valuate(AIMap.DistanceManhattan, center);
  tiles.RemoveAboveValue(r);
  tiles.Valuate(AITile.GetCargoAcceptance, cargo, 1, 1, coverage);
  tiles.KeepAboveValue(7);

  local roadList = AITileList();
  roadList.AddList(tiles);
  roadList.Valuate(AIRoad.IsRoadTile);
  roadList.KeepValue(1);

  local buildList = AITileList();
  buildList.AddList(tiles);
  buildList.Valuate(AITile.IsBuildable);
  buildList.KeepValue(1);

  roadList.AddList(buildList);
  tiles.KeepList(roadList);

  tiles.Valuate(AITile.GetCargoProduction, cargo, 1, 1, coverage);
  tiles.KeepAboveValue(0);
  tiles.Sort(AIList.SORT_BY_VALUE, AIList.SORT_DESCENDING);

  if (tiles.Count() == 0) {
    ROAD_BUS_SITE_CACHE[town.id] <- null;
    return null;
  }

  local mapX = AIMap.GetMapSizeX();
  local offsets = [1, -1, mapX, -mapX];
  local liveBusStops = OpexRoadOurBusTiles();
  local bestSite = null;
  local probed = 0;

  for (local t = tiles.Begin(); !tiles.IsEnd() && probed < 8; t = tiles.Next()) {
    probed++;
    if (OpexRoadTileTooClose(t, liveBusStops, ROAD_BUS_STOP_MIN_DISTANCE)) continue;
    local isRoad = AIRoad.IsRoadTile(t);
    local isBuild = !isRoad && AITile.IsBuildable(t) && OpexRoadIsFlat(t);
    if (!isRoad && !isBuild) continue;

    if (isRoad) {
      local front1 = -1;
      local front2 = -1;
      foreach (offset in offsets) {
        local f = t + offset;
        if (AIMap.IsValidTile(f) && AIRoad.IsRoadTile(f) && AIRoad.AreRoadTilesConnected(t, f)) {
          if (front1 < 0) front1 = f;
          else if (front2 < 0) { front2 = f; break; }
        }
      }
      if (front1 >= 0) {
        local ok = false;
        {
          local test = AITestMode();
          ok = AIRoad.BuildDriveThroughRoadStation(t, front1, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
        }
        if (ok) {
          bestSite = {
            tile = t,
            front = front1,
            front2 = front2,
            driveThrough = true,
            townId = town.id,
            prod = tiles.GetValue(t),
            accept = AITile.GetCargoAcceptance(t, cargo, 1, 1, coverage)
          };
          break;
        }
      }
    } else {
      foreach (offset in offsets) {
        local front = t + offset;
        if (!AIMap.IsValidTile(front)) continue;
        if (!AIRoad.IsRoadTile(front) && !AITile.IsBuildable(front)) continue;
        if (!OpexRoadIsFlat(front)) continue;
        local ok = false;
        {
          local test = AITestMode();
          ok = AIRoad.BuildRoad(front, t) &&
               AIRoad.BuildRoadStation(t, front, AIRoad.ROADVEHTYPE_BUS, AIStation.STATION_NEW);
        }
        if (ok) {
          bestSite = {
            tile = t,
            front = front,
            front2 = -1,
            driveThrough = false,
            townId = town.id,
            prod = tiles.GetValue(t),
            accept = AITile.GetCargoAcceptance(t, cargo, 1, 1, coverage)
          };
          break;
        }
      }
      if (bestSite != null) break;
    }
  }

  if (bestSite != null) {
    local townProducers = AITile.GetCargoProduction(center, cargo, 1, 1, r);
    local townMonthly = AITown.GetLastMonthProduction(town.id, cargo);
    if (townMonthly <= 0 && pop > 0) townMonthly = (pop * 15) / 100;
    if (townProducers <= 0) townProducers = bestSite.prod;
    local usable = bestSite.prod;
    if (usable > townProducers) usable = townProducers;
    local siteMonthly = townProducers > 0 ? (townMonthly * usable) / townProducers : usable;
    if (siteMonthly < 1) siteMonthly = 1;
    bestSite.monthly <- siteMonthly;
    bestSite.value <- siteMonthly;
    bestSite.score <- bestSite.prod;
    ROAD_BUS_SITE_CACHE[town.id] <- bestSite;
    return bestSite;
  }

  ROAD_BUS_SITE_CACHE[town.id] <- null;
  return null;
}

/* BFS sur les tuiles de route deja connectees. Pas Pathfinder.Road.
 * srcFront/dstFront : contraindre le premier et dernier pas a l'axe DT, sinon le bus
 * sort en perpendiculaire et reste fige dans l'arret. */
function OpexRoadBfsPath(src, dst, maxNodes, srcFront = null, dstFront = null)
{
  if (src == dst) return [];
  if (!AIRoad.IsRoadTile(src) || !AIRoad.IsRoadTile(dst)) return null;
  local came = {};
  came.rawset(src, src);
  local q = [src];
  local qi = 0;
  local n = 0;
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)];
  while (qi < q.len()) {
    local cur = q[qi];
    qi++;
    n++;
    if (n > maxNodes) return null;
    foreach (d in dirs) {
      local nxt = cur + d;
      if (!AIMap.IsValidTile(nxt)) continue;
      if (nxt in came) continue;
      if (!AIRoad.IsRoadTile(nxt)) continue;
      if (!AIRoad.AreRoadTilesConnected(cur, nxt)) continue;
      if (cur == src && !OpexRoadOnDtAxis(src, srcFront, nxt)) continue;
      if (nxt == dst && !OpexRoadOnDtAxis(dst, dstFront, cur)) continue;
      came.rawset(nxt, cur);
      if (nxt == dst) {
        local edges = [];
        local t = dst;
        while (t != src) {
          local p = came[t];
          edges.insert(0, { from = p, to = t });
          t = p;
        }
        return edges;
      }
      q.append(nxt);
    }
  }
  return null;
}

/* Meme plafond de noeuds et meme ordre FIFO. Chaque
 * arete a une longueur de Manhattan de 1 (OpenTTD 15.3, script_road.cpp
 * AreRoadTilesConnected, lignes 107-114). Pour une cible a distance D,
 * il faut AU MOINS depiler un noeud de profondeur D-1. En debut de
 * couche k < D-1, tous ses noeuds sont deja en file et devront sortir,
 * puis au moins un noeud par couche jusqu'a D-1 inclus. */
function OpexRoadBfsPathBounded(src, dst, maxNodes, srcFront = null, dstFront = null)
{
  if (src == dst) return [];
  if (!AIRoad.IsRoadTile(src) || !AIRoad.IsRoadTile(dst)) return null;
  local remaining = AIMap.DistanceManhattan(src, dst) - 1;
  local came = {};
  came.rawset(src, src);
  local q = [src];
  local qi = 0, end = 0;
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)];
  while (qi < q.len() && qi < maxNodes) {
    if (qi == end && remaining > 0) {
      end = q.len();
      if (end + remaining > maxNodes) return null;
      remaining--;
    }
    local cur = q[qi++];
    foreach (d in dirs) {
      local nxt = cur + d;
      // IsRoadTile inclut IsValidTile (script_road.cpp:36-38).
      if (nxt in came || !AIRoad.IsRoadTile(nxt)) continue;
      if (!AIRoad.AreRoadTilesConnected(cur, nxt)) continue;
      if (cur == src && !OpexRoadOnDtAxis(src, srcFront, nxt)) continue;
      if (nxt == dst && !OpexRoadOnDtAxis(dst, dstFront, cur)) continue;
      came.rawset(nxt, cur);
      if (nxt == dst) {
        local edges = [];
        local t = dst;
        while (t != src) {
          local p = came[t];
          edges.insert(0, { from = p, to = t });
          t = p;
        }
        return edges;
      }
      q.append(nxt);
    }
  }
  return null;
}

/* Option de recherche a deux facades. Dans ce cas, les trois
 * planificateurs passent une longueur, pas un nombre de noeuds. Un chemin
 * de D pas peut demander de depiler le losange de rayon D-1, soit
 * 1 + somme(4*k, k=1..D-1) tuiles. Ne jamais donner moins de noeuds que
 * precedemment. Borner le surcout par le cout estime de l'ancien couloir
 * de longueur maximale, sans confondre l'estimation et un chrono reel. */
function OpexRoadBfsPathByArea(src, dst, limit, srcFront = null, dstFront = null)
{
  if (srcFront == null || dstFront == null)
    return OpexRoadBfsPathBeforeByArea(src, dst, limit, srcFront, dstFront);
  local d = AIMap.DistanceManhattan(src, dst);
  if (d < 0 || d > limit) return null;
  // Cout par arete et par noeud sur 10 a 200 elements, arrondi
  // vers le haut. Ancien couloir parcouru, nouveau quadrillage epuise.
  local opsPerEdge = 145; // (29051 - 1501) / 190
  local opsPerNode = 85;  // ceil((17352 - 1306) / 190)
  local nodes = 1 + 2 * d * (d - 1);
  local cap = limit * opsPerEdge / opsPerNode;
  if (nodes > cap) nodes = cap;
  if (nodes < limit) nodes = limit;
  local path = OpexRoadBfsPathBounded(src, dst, nodes, srcFront, dstFront);
  return path != null && path.len() > limit ? null : path;
}

/* Variante diagnostique de OpexRoadBfsPath (DECISION_LOG seulement) : distingue
 * { status = "found", path = [...] }, { status = "budget", path = null },
 * { status = "endpoint", path = null } (src ou dst n'est pas une tuile de route) et
 * { status = "network", path = null, nodes = taille de la composante routiere de src }.
 * OpexRoadBfsPath reste inchangee au defaut. */
function OpexRoadBfsPathDiag(src, dst, maxNodes, srcFront = null, dstFront = null)
{
  if (src == dst) return { status = "found", path = [] };
  if (!AIRoad.IsRoadTile(src) || !AIRoad.IsRoadTile(dst))
    return { status = "endpoint", path = null };
  local came = {};
  came.rawset(src, src);
  local q = [src];
  local qi = 0;
  local n = 0;
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)];
  while (qi < q.len()) {
    local cur = q[qi];
    qi++;
    n++;
    if (n > maxNodes) return { status = "budget", path = null };
    foreach (d in dirs) {
      local nxt = cur + d;
      if (!AIMap.IsValidTile(nxt)) continue;
      if (nxt in came) continue;
      if (!AIRoad.IsRoadTile(nxt)) continue;
      if (!AIRoad.AreRoadTilesConnected(cur, nxt)) continue;
      if (cur == src && !OpexRoadOnDtAxis(src, srcFront, nxt)) continue;
      if (nxt == dst && !OpexRoadOnDtAxis(dst, dstFront, cur)) continue;
      came.rawset(nxt, cur);
      if (nxt == dst) {
        local edges = [];
        local t = dst;
        while (t != src) {
          local p = came[t];
          edges.insert(0, { from = p, to = t });
          t = p;
        }
        return { status = "found", path = edges };
      }
      q.append(nxt);
    }
  }
  return { status = "network", path = null, nodes = n };
}

/* Sites pax : tuiles de ROUTE existantes, arret traversant. Jamais d'herbe entre les maisons.
 * Intra-ville : anneau a 3 tuiles du centre (HogEx), pas le cargo max des deux bouts
 * (sinon minD=1 et DEPOT impossible). Interurbain : encore le bord tourne vers l'autre ville. */
function OpexRoadPaxVoirieSites(center, townId, cargo, vehType, coverage, otherCenter,
                                requireCargo = true, excludeTiles = null)
{
  if (OPEX_LEVEL_LIMITS && !OpexLevelAllows("encroach_rival_catchment")) {
    local sites = OpexRoadPaxVoirieGated(center, townId, cargo, vehType, coverage, otherCenter, requireCargo, excludeTiles);
    if (sites != null) {
      local filtered = [];
      foreach (s in sites) {
        local tx = AIMap.GetTileX(s.tile);
        local ty = AIMap.GetTileY(s.tile);
        if (!OpexStationEncroachesRival(tx, ty, tx, ty, coverage)) {
          filtered.append(s);
        }
      }
      return filtered;
    }
    return sites;
  }
  return OpexRoadPaxVoirieGated(center, townId, cargo, vehType, coverage, otherCenter, requireCargo, excludeTiles);
}

/* Plusieurs gares peuvent servir la meme ville uniquement si
 * leurs aires de couverture ne partagent AUCUNE tuile (distance Chebyshev).
 * Ce filtre a lieu a la generation ET a la construction, via le meme plan. */
function OpexRoadCatchmentOverlaps(tile, existingStops, coverage)
{
  if (existingStops == null) return false;
  foreach (other in existingStops) {
    if (AIMap.DistanceMax(tile, other) <= 2 * coverage) return true;
  }
  return false;
}

function OpexRoadPlanPaxVoirie(candidate, catalog = null)
{
  local stop = OpexRoadStopKind(candidate.cargo);
  if (stop.vehType != AIRoad.ROADVEHTYPE_BUS) return null;
  local coverage = AIStation.GetCoverageRadius(stop.stationType);
  local exclude = OpexRoadOurBusTiles();
  if (("existingStops" in candidate) && candidate.existingStops != null) {
    foreach (t in candidate.existingStops) exclude.append(t);
  }
  local sitesA = OpexRoadPaxVoirieSites(candidate.src, candidate.srcTown, candidate.cargo,
                                        stop.vehType, coverage, candidate.dst, true, exclude);
  if (sitesA.len() == 0) {
    if (DECISION_LOG) OpexDecide("VOIRIE_PLAN", "fail=SITEA srcTown=" + candidate.srcTown
                                 + " dstTown=" + candidate.dstTown);
    return null;
  }
  local sitesB = OpexRoadPaxVoirieSites(candidate.dst, candidate.dstTown, candidate.cargo,
                                        stop.vehType, coverage, candidate.src, true, exclude);
  if (sitesB.len() == 0) {
    if (DECISION_LOG) OpexDecide("VOIRIE_PLAN", "fail=SITEB srcTown=" + candidate.srcTown + " dstTown=" + candidate.dstTown
                                 + " nA=" + sitesA.len());
    return null;
  }
  local minPair = ROAD_PAX_VOIRIE_MIN_PAIR;
  local pairs = [];
  local nClose = 0;
  foreach (siteA in sitesA) {
    foreach (siteB in sitesB) {
      if (siteA.tile == siteB.tile) continue;
      local d = AIMap.DistanceManhattan(siteA.tile, siteB.tile);
      if (d < minPair) { nClose++; continue; }
      pairs.append({ a = siteA, b = siteB, d = d });
    }
  }
  pairs.sort(function(x, y) {
    if (x.d < y.d) return -1;
    if (x.d > y.d) return 1;
    return 0;
  });
  local nBfs = 0;
  local nBfsNoDepot = 0;
  local nL = 0;
  local nLNoDepot = 0;
  foreach (pair in pairs) {
    local siteA = pair.a;
    local siteB = pair.b;
    local trace = OpexRoadBfsPath(siteA.tile, siteB.tile, ROAD_MAX_TRACE_TILES, siteA.front, siteB.front);
    local via = "L";
    local depot = null;
    if (trace != null) {
      nBfs++;
      depot = OpexRoadFindDepot(trace, siteA, siteB, true);
      if (depot == null) nBfsNoDepot++;
    }
    if (depot == null) {
      trace = null;
      local axisH = AIMap.GetTileX(siteA.front) != AIMap.GetTileX(siteA.tile);
      for (local k = 0; k < 2; k++) {
        local firstH = (k == 0) ? axisH : !axisH;
        local dx = AIMap.GetTileX(siteB.tile) - AIMap.GetTileX(siteA.tile);
        local dy = AIMap.GetTileY(siteB.tile) - AIMap.GetTileY(siteA.tile);
        /* Premier pas reel du L : s'il est perpendiculaire a l'axe DT, le bus ne sort pas. */
        local firstIsH = firstH ? (dx != 0) : (dy == 0);
        if (firstIsH != axisH) continue;
        local l = OpexRoadTrace(siteA.tile, siteB.tile, firstH);
        if (l.len() == 0 || l.len() > ROAD_MAX_TRACE_TILES) continue;
        if (!OpexRoadTraceBuildable(l)) continue;
        nL++;
        local dpt = OpexRoadFindDepot(l, siteA, siteB, true);
        if (dpt == null) { nLNoDepot++; continue; }
        trace = l;
        depot = dpt;
        break;
      }
    } else {
      via = "BFS";
    }
    if (trace == null || depot == null) continue;
    if (DECISION_LOG) {
      OpexDecide("VOIRIE_PLAN", "ok=1 via=" + via + " d=" + pair.d
                 + " route=" + (trace.len() > 0 ? trace.len() : 1)
                 + " nA=" + sitesA.len() + " nB=" + sitesB.len()
                 + " nClose=" + nClose);
    }
    return { stopA = siteA, stopB = siteB, trace = trace, depot = depot,
             stationType = stop.stationType, vehType = stop.vehType,
             routeDistance = trace.len() > 0 ? trace.len() : 1,
             shape = 0, trials = 1, driveThrough = true };
  }
  /* Recours facultatif apres l'echec de tous les plans BFS ou en L.
   * Ne jamais supplanter un trace historique viable, meme non rentable.
   * Les variantes 2..9 ont deux virages plats verifies par OpexRoadTraceMulti.
   * Deux couples et 250k opcodes supplementaires au maximum (borne souple :
   * une tentative indivisible peut terminer au-dela du seuil). */
  if (DECISION_LOG) {
    local minD = (pairs.len() > 0) ? pairs[0].d : -1;
    OpexDecide("VOIRIE_PLAN", "fail=" +
               ((nBfs == 0 && nL == 0) ? "NO_PATH" : "DEPOT")
               + " nA=" + sitesA.len() + " nB=" + sitesB.len()
               + " nPairs=" + pairs.len() + " minD=" + minD + " nClose=" + nClose
               + " nBfs=" + nBfs + " nBfsNoDepot=" + nBfsNoDepot
               + " nL=" + nL + " nLNoDepot=" + nLNoDepot);
  }
  return null;
}

/* Plan concret d'UN candidat routier. Le candidat porte deja la paire, le cargo et le sens ; il
 * reste a trouver deux sites d'arret reels et un trace multi-variantes qui les relie. */

function OpexRoadPlanFor(catalog, candidate)
{
  return OpexRoadPlanForActive(catalog, candidate);
}

/* La liste added ne contient que les aretes dont la connexion n'existait pas avant notre appel.
 * Le rollback ne supprime donc jamais une route de ville preexistante. */
function OpexRoadRollback(stopA, stopB, depot, vehicles, added, satellites = null)
{
  if (added != null) {
    for (local i = added.len() - 1; i >= 0; i--) {
      local edge = added[i];
      if (("bridge" in edge) && edge.bridge) {
        AIBridge.RemoveBridge(edge.from);
      }
    }
  }
  local allSold = true;
  if (vehicles != null) {
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (!AIVehicle.IsStoppedInDepot(v)) {
        AIVehicle.StartStopVehicle(v);
      }
      if (AIVehicle.IsStoppedInDepot(v)) {
        if (!AIVehicle.SellVehicle(v)) allSold = false;
      } else {
        allSold = false;
        AIVehicle.SendVehicleToDepot(v);
      }
    }
  }
  if (!allSold) return;
  /* Satellites joints aux StationID racines : les enlever AVANT les
   * racines. Le rollback ne touche que nos nouvelles stations dont
   * l'identifiant n'a pas change, jamais des routes etrangeres ni
   * des arrets appartenant a une autre compagnie. */
  if (satellites != null) {
    for (local i = satellites.len() - 1; i >= 0; i--) {
      local entry = satellites[i];
      if (!AIRoad.IsRoadStationTile(entry.tile)) continue;
      if (!AICompany.IsMine(AITile.GetOwner(entry.tile)) ||
          AIStation.GetStationID(entry.tile) != entry.id) return;
      if (!AIRoad.RemoveRoadStation(entry.tile)) return;
    }
  }
  if (depot != null && AIRoad.IsRoadDepotTile(depot)) AIRoad.RemoveRoadDepot(depot);
  if (stopB != null && AIRoad.IsRoadStationTile(stopB)) AIRoad.RemoveRoadStation(stopB);
  if (stopA != null && AIRoad.IsRoadStationTile(stopA)) AIRoad.RemoveRoadStation(stopA);
  if (added != null) {
    for (local i = added.len() - 1; i >= 0; i--) AIRoad.RemoveRoad(added[i].from, added[i].to);
  }
  OpexAirInvalidateSiteValidity();
}

/* Poser le trace routier avec ses ponts. */
function OpexRoadBuildTrace(trace, added)
{
  for (local i = 0; i < trace.len(); i++) {
    local edge = trace[i];
    if (("bridge" in edge) && edge.bridge) {
      if (!AIBridge.IsBridgeTile(edge.from) || AIBridge.GetOtherBridgeEnd(edge.from) != edge.to) {
        local ok = AIBridge.BuildBridge(AIVehicle.VT_ROAD, edge.id, edge.from, edge.to);
        if (DECISION_LOG) OpexDecide("ROAD1Y_BRIDGE", "from=" + edge.from + " to=" + edge.to
            + " len=" + edge.len + " id=" + edge.id + " price=" + edge.price + " ok=" + (ok ? 1 : 0));
        if (!ok) return false;
        added.append({ from = edge.from, to = edge.to, bridge = true });
      }
      if (i > 0) {
        local prevEdge = trace[i - 1];
        if (!("bridge" in prevEdge && prevEdge.bridge) && !AIRoad.AreRoadTilesConnected(prevEdge.from, edge.from)) {
          local okP = AIRoad.BuildRoad(prevEdge.from, edge.from);
          if (AIRoad.AreRoadTilesConnected(prevEdge.from, edge.from)) {
            if (okP) added.append({ from = prevEdge.from, to = edge.from });
          } else {
            return false;
          }
        }
      }
      if (i + 1 < trace.len()) {
        local nextEdge = trace[i + 1];
        if (!("bridge" in nextEdge && nextEdge.bridge) && !AIRoad.AreRoadTilesConnected(edge.to, nextEdge.to)) {
          local okN = AIRoad.BuildRoad(edge.to, nextEdge.to);
          if (AIRoad.AreRoadTilesConnected(edge.to, nextEdge.to)) {
            if (okN) added.append({ from = edge.to, to = nextEdge.to });
          } else {
            return false;
          }
        }
      }
      continue;
    }
    if (AIRoad.AreRoadTilesConnected(edge.from, edge.to)) continue;
    local ok = AIRoad.BuildRoad(edge.from, edge.to);
    local connected = AIRoad.AreRoadTilesConnected(edge.from, edge.to);
    if (!connected) return false;
    if (ok) added.append(edge);
  }
  return true;
}

/* La capacite du catalogue est celle du cargo D'ORIGINE du moteur ; celle qui compte est la
 * capacite APRES refit, et un NewGRF peut la faire dependre du depot. On la relit donc ici, une
 * fois le depot bati -- c'est la seule valeur qui ait une chance d'etre exacte. */
function OpexRoadRefitCapacity(depot, engine, cargo)
{
  return AIVehicle.GetBuildWithRefitCapacity(depot, engine.id, cargo);
}

/* Transaction complete. Les vehicules ne demarrent qu'apres les ordres et toutes les connexions
 * valides, donc ils peuvent toujours etre vendus dans le depot pendant le rollback. */
function OpexBuildRoadRoute(catalog, budget, plan, candidate)
{
  local result = { ok = false, reason = "", error = 0, stopA = null, stopB = null,
                   stationA = null, stationB = null, depot = null, vehicles = [], cost = 0,
                   capacity = 0, opcodes = 0, nStopsA = 1, nStopsB = 1, actualCost = 0,
                   plannedCapital = (("capital" in candidate) ? candidate.capital : 0) };
  /* road_cost_probe suit le principe de air_cost_probe (builder_air.nut) et du devis ferroviaire.
   * Tout AITestMode dans les sous-modules (satellites PORTFOLIO, JOINED_STOPS) est isole
   * sous bouclier AIAccounting imbrique afin de ne mesurer que les commandes reelles executees. */
  local costs = AIAccounting();
  AIRoad.SetCurrentRoadType(catalog.roadType);
  local balanceBefore = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local cargo = candidate.cargo;
  local added = [];
  local stopA = null;
  local stopB = null;
  local depot = null;
  local built = [];
  local portfolioSatellites = [];

  /* Revalidation transactionnelle : entre la generation (eventuellement mise en cache) et le
   * chantier, une autre ligne peut avoir pose un arret. Ne jamais engager la route dans ce cas. */
  if (AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS)) {
    local liveBusStops = OpexRoadOurBusTiles();
    if (OpexRoadTileTooClose(plan.stopA.tile, liveBusStops, ROAD_BUS_STOP_MIN_DISTANCE) ||
        OpexRoadTileTooClose(plan.stopB.tile, liveBusStops, ROAD_BUS_STOP_MIN_DISTANCE) ||
        AIMap.DistanceManhattan(plan.stopA.tile, plan.stopB.tile) < ROAD_BUS_STOP_MIN_DISTANCE) {
      result.reason = "SPACING";
      return result;
    }
  }

  /* Reverifier le plafond de vehicules routiers avant la premiere depense. */
  local plannedRoad = (("trains" in candidate) && candidate.trains > 0) ? candidate.trains : 1;
  /* Un StationID de passagers, meme muni de satellites, garde deux
   * ordres A0/B0 et au plus deux bus de quai fiables simultanement.
   * Ne jamais acheter 28 bus sur un bonus de couverture preview. */
  if (!MODE_ROAD || !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, plannedRoad)) {
    result.reason = "NOSLOT";
    OpexDecide("VEHICLE_SLOT", "mode=road planned=" + plannedRoad + " reason=NOSLOT");
    return result;
  }

  budget.begin();
  OpexAirInvalidateSiteValidity();
  if (!OpexRoadBuildTrace(plan.trace, added)) {
    result.error = AIError.GetLastError();
    result.opcodes = budget.end("build_roads");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(null, null, null, built, added); result.reason = "ROAD"; return result;
  }
  result.opcodes = budget.end("build_roads");

  budget.begin();
  /* Meme bug que le depot (cf. commentaire sur OpexRoadFindDepot et sur OpexRoadSites) :
   * CmdBuildRoadStop ne pose ni ne verifie rien sur "front". Le raccord doit donc etre construit
   * explicitement AVANT l'arret, pendant que la tuile de l'arret est encore une route ordinaire
   * clairable -- CMD_LANDSCAPE_CLEAR interne de CmdBuildRoadStop la remplace ensuite, "front"
   * garde le bit. Chaque arete n'est ajoutee a `added` que si elle est reellement connectee. */
  local driveThrough = ("driveThrough" in plan) && plan.driveThrough;
  local driveThroughA = (("driveThrough" in plan.stopA) && plan.stopA.driveThrough) || driveThrough;
  local driveThroughB = (("driveThrough" in plan.stopB) && plan.stopB.driveThrough) || driveThrough;
  local okA = false;
  if (driveThroughA) {
    okA = AIRoad.BuildDriveThroughRoadStation(plan.stopA.tile, plan.stopA.front,
                                             plan.vehType, AIStation.STATION_NEW);
  } else {
    AIRoad.BuildRoad(plan.stopA.front, plan.stopA.tile);
    local stubConnectedA = AIRoad.AreRoadTilesConnected(plan.stopA.front, plan.stopA.tile);
    if (stubConnectedA) added.append({ from = plan.stopA.front, to = plan.stopA.tile });
    okA = stubConnectedA && AIRoad.BuildRoadStation(plan.stopA.tile, plan.stopA.front,
                                                    plan.vehType, AIStation.STATION_NEW);
  }
  /* Bout en bout : GetRoadStationFrontTile, comme GetRoadDepotFrontTile, n'est que la geometrie
   * DECLAREE (station + offset), jamais une preuve de connexion reelle. Contrairement a ce que
   * supposait un commentaire precedent, AreRoadTilesConnected gere correctement les tuiles
   * MP_STATION (GetAnyRoadBits en fait un cas explicite, verifie dans road_map.cpp) : c'est donc le
   * seul predicat qui prouve que l'arret est reellement raccorde a "front", pas seulement pose. */
  if (okA && AIRoad.IsRoadStationTile(plan.stopA.tile) &&
      (driveThroughA || AIRoad.GetRoadStationFrontTile(plan.stopA.tile) == plan.stopA.front) &&
      AIRoad.AreRoadTilesConnected(plan.stopA.tile, plan.stopA.front)) stopA = plan.stopA.tile;
  if (stopA == null) {
    result.error = AIError.GetLastError(); result.opcodes += budget.end("build_road_stops");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(null, null, null, built, added); result.reason = "ASTOP"; return result;
  }
  local okB = false;
  if (driveThroughB) {
    okB = AIRoad.BuildDriveThroughRoadStation(plan.stopB.tile, plan.stopB.front,
                                             plan.vehType, AIStation.STATION_NEW);
  } else {
    AIRoad.BuildRoad(plan.stopB.front, plan.stopB.tile);
    local stubConnectedB = AIRoad.AreRoadTilesConnected(plan.stopB.front, plan.stopB.tile);
    if (stubConnectedB) added.append({ from = plan.stopB.front, to = plan.stopB.tile });
    okB = stubConnectedB && AIRoad.BuildRoadStation(plan.stopB.tile, plan.stopB.front,
                                                    plan.vehType, AIStation.STATION_NEW);
  }
  if (okB && AIRoad.IsRoadStationTile(plan.stopB.tile) &&
      (driveThroughB || AIRoad.GetRoadStationFrontTile(plan.stopB.tile) == plan.stopB.front) &&
      AIRoad.AreRoadTilesConnected(plan.stopB.tile, plan.stopB.front)) stopB = plan.stopB.tile;
  if (stopB == null) {
    result.error = AIError.GetLastError(); result.opcodes += budget.end("build_road_stops");
    OpexRoadRollback(stopA, null, null, built, added);
    result.actualCost = costs.GetCosts();
    result.reason = "BSTOP"; return result;
  }
  local stationA = AIStation.GetStationID(stopA);
  local stationB = AIStation.GetStationID(stopB);
  if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB) || stationA == stationB) {
    result.opcodes += budget.end("build_road_stops");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(stopA, stopB, null, built, added); result.reason = "STATION"; return result;
  }

  result.opcodes += budget.end("build_road_stops");

  /* PORTFOLIO : uniquement APRES les deux racines physiques, AVANT
   * depot/flotte. Une preview non reproduite ne change rien aux achats.
   * Chaque satellite effectivement joint est memorise pour rollback
   * si les etapes de depot, vehicules ou ordres echouent ensuite. */

  if (ROAD_ONLY && candidate.kind == "pax") {
    local spreadLine = { mode = "road", kind = "pax", cargo = cargo,
        lineId = ("catchmentLineId" in plan) ? plan.catchmentLineId : -1,
        stationA = stopA, stationB = stopB,
        nStopsA = result.nStopsA, nStopsB = result.nStopsB };
    OpexRoadSpreadBuildStops(catalog, spreadLine, "A");
    OpexRoadSpreadBuildStops(catalog, spreadLine, "B");
    OpexRoadSpreadMarkDone(spreadLine, AIDate.GetCurrentDate());
    OpexRoadSpreadCopyFields(spreadLine, result);
    result.nStopsA = spreadLine.nStopsA;
    result.nStopsB = spreadLine.nStopsB;
    foreach (tile in spreadLine.catchmentStopsA)
      portfolioSatellites.append({ tile = tile, id = stationA });
    foreach (tile in spreadLine.catchmentStopsB)
      portfolioSatellites.append({ tile = tile, id = stationB });
  }

  budget.begin();
  /* Le vrai bug (2026-08-28, prouve dans road_cmd.cpp:1151/script_road.cpp:524, cf. commentaire
   * sur OpexRoadFindDepot) : CmdBuildRoadDepot ne construit RIEN sur "front", seulement sur sa
   * propre tuile. Sans ce raccord explicite, "front" ne recoit jamais le bit de route
   * perpendiculaire vers le depot -- le vehicule reste physiquement incapable de monter dessus
   * (mesure : RL fige exactement sur la tuile du depot, RV/RQ oscillent sans avancer). Ce
   * BuildRoad pose ce bit manquant AVANT le depot, pendant que la tuile du depot est encore une
   * route ordinaire clairable ; BuildRoadDepot la remplace ensuite (CMD_LANDSCAPE_CLEAR interne),
   * "front" garde le bit. L'arete est ajoutee a `added` (donc demontee par le rollback) des
   * qu'elle est reellement connectee -- avant meme de savoir si le depot suivra. */
  AIRoad.BuildRoad(plan.depot.front, plan.depot.tile);
  local stubConnected = AIRoad.AreRoadTilesConnected(plan.depot.front, plan.depot.tile);
  if (stubConnected) added.append({ from = plan.depot.front, to = plan.depot.tile });
  local depotOk = stubConnected && AIRoad.BuildRoadDepot(plan.depot.tile, plan.depot.front);
  /* Comme pour le rail : un "reussi" de l'API n'est jamais une preuve de connexion. Contrairement a
   * ce que supposait un commentaire precedent, AreRoadTilesConnected gere correctement le cas
   * ROAD_TILE_DEPOT (GetAnyRoadBits renvoie DiagDirToRoadBits(GetRoadDepotDirection(tile)), verifie
   * dans road_map.cpp) : c'est donc le seul predicat qui prouve que le depot est reellement
   * raccorde au trace, pas seulement pose avec la bonne geometrie declaree
   * (IsRoadDepotTile/GetRoadDepotFrontTile). */
  if (depotOk && AIRoad.IsRoadDepotTile(plan.depot.tile) &&
      AIRoad.GetRoadDepotFrontTile(plan.depot.tile) == plan.depot.front &&
      AIRoad.AreRoadTilesConnected(plan.depot.tile, plan.depot.front)) depot = plan.depot.tile;
  result.opcodes += budget.end("build_road_depot");
  if (depot == null) {
    result.error = AIError.GetLastError(); OpexRoadRollback(stopA, stopB, null, built, added, portfolioSatellites);
    result.actualCost = costs.GetCosts();
    result.reason = "DEPOT"; return result;
  }

  budget.begin();
  local capacity = OpexRoadRefitCapacity(depot, candidate.engine, cargo);
  if (capacity <= 0 || !OpexModeAllowedByGame("road")) {
    result.opcodes += budget.end("build_road_vehicles");
    OpexRoadRollback(stopA, stopB, depot, built, added, portfolioSatellites);
    result.actualCost = costs.GetCosts();
    result.reason = capacity <= 0 ? "REFIT" : "MODE"; return result;
  }
  local first = AIVehicle.BuildVehicleWithRefit(depot, candidate.engine.id, cargo);
  if (!AIVehicle.IsValidVehicle(first)) {
    result.error = AIError.GetLastError(); result.opcodes += budget.end("build_road_vehicles");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(stopA, stopB, depot, built, added, portfolioSatellites); result.reason = "VEH"; return result;
  }
  built.append(first);
  if (AIVehicle.GetCapacity(first, cargo) <= 0 ||
      !AIRoad.RoadVehHasPowerOnRoad(AIVehicle.GetRoadType(first), catalog.roadType)) {
    result.opcodes += budget.end("build_road_vehicles");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(stopA, stopB, depot, built, added, portfolioSatellites); result.reason = "POWER"; return result;
  }

  /* Ordres. La regle du fret vient directement de l'effondrement rail du 2026-08-28 : une ligne de
   * fret est a SENS UNIQUE, donc un OF_FULL_LOAD_ANY au puits fait attendre pour toujours un
   * chargement de retour qui n'existe pas. La source, elle, garde le plein chargement : le cargo y
   * s'accumule de toute facon, et un camion qui part avec une unite paie son trajet pour rien.
   * qui attend d'etre plein detruit precisement ce que la ligne a de bon. */
  local nonstopFlag = AIOrder.OF_NON_STOP_INTERMEDIATE;
  local isFreight = (candidate.kind == "freight");
  local sourceFullLoad = isFreight || ROAD_ONLY_STARTED;
  local sourceFlags = (sourceFullLoad ? AIOrder.OF_FULL_LOAD_ANY : AIOrder.OF_NONE) | nonstopFlag;
  local orderA = AIOrder.AppendOrder(first, stopA, sourceFlags);
  local errorA = orderA ? 0 : AIError.GetLastError();
  /* Terminus : OF_NONE (ou OF_UNLOAD | OF_NO_LOAD sous ROAD_ONLY_STARTED sur fret). */
  local destFlags = (ROAD_ONLY_STARTED && isFreight) ? (AIOrder.OF_UNLOAD | AIOrder.OF_NO_LOAD) : AIOrder.OF_NONE;
  destFlags = destFlags | nonstopFlag;
  local orderB = AIOrder.AppendOrder(first, stopB, destFlags);
  local errorB = orderB ? 0 : AIError.GetLastError();
  if (!orderA || !orderB || AIOrder.GetOrderCount(first) != 2) {
    result.error = !orderA ? errorA : errorB; result.opcodes += budget.end("build_road_vehicles");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(stopA, stopB, depot, built, added, portfolioSatellites); result.reason = "ORDERS"; return result;
  }

  /* Les vehicules suivants sont CLONES du premier avec partage d'ordres : le clone reprend le
   * refit et le partage evite de reposer deux ordres par vehicule avec
   * AIOrder.ShareOrders. Un clone qui echoue n'est pas fatal. La ligne roule avec ce qu'elle a,
   * ce qui vaut mieux qu'un rollback complet pour un vehicule d'appoint.
   * [!] Le plafond vient du jeu, pas de nous : un arret n'accueille que DEUX vehicules a la fois,
   * au-dela ils font la queue sur la route et se bloquent. C'est
   * OpexRoadPhysicalVehicleCap dans economy.nut qui borne candidate.trains. */
  local want = candidate.trains;
  /* Pour le fret routier, l'estimation peut viser jusqu'a 12 camions en route seule,
   * mais l'achat initial reste borne aux quais reellement batis (2 par quai
   * au plus petit bout) : au-dela, les camions en plein chargement font la
   * file des l'ouverture. La refleet (truck_fleet ou historique) fait croitre
   * la flotte sur l'attente mesuree a la source. */
  if (ROAD_ONLY && isFreight) {
    local initialTruckLimit = OpexRoadPhysicalVehicleCap(result.nStopsA, result.nStopsB);
    if (want > initialTruckLimit) want = initialTruckLimit;
  }
  for (local i = 1; i < want; i++) {
    /* `clone` est un MOT RESERVE de Squirrel (l'operateur de copie) : le nommer ainsi fait echouer
     * la compilation du fichier entier, et l'echec est presque muet -- une seule ligne dans la
     * sortie OpenTTD, aucun panneau, une compagnie qui existe sans rien construire. */
    if (!OpexModeAllowedByGame("road")) break;
    local extra = AIVehicle.CloneVehicle(depot, first, true);
    if (!AIVehicle.IsValidVehicle(extra)) break;
    built.append(extra);
  }

  local started = [];
  local startFailed = false;
  foreach (v in built) {
    if (!AIVehicle.StartStopVehicle(v)) {
      startFailed = true;
      break;
    }
    started.append(v);
  }
  if (startFailed) {
    foreach (v in started) {
      AIVehicle.StartStopVehicle(v);
    }
    result.error = AIError.GetLastError();
    result.opcodes += budget.end("build_road_vehicles");
    result.actualCost = costs.GetCosts();
    OpexRoadRollback(stopA, stopB, depot, built, added, portfolioSatellites);
    result.reason = "START";
    return result;
  }
  result.opcodes += budget.end("build_road_vehicles");

  result.ok = true; result.reason = "OK"; result.stopA = stopA; result.stopB = stopB;
  result.stationA = stationA; result.stationB = stationB; result.depot = depot;
  result.vehicles = built;
  result.capacity = AIVehicle.GetCapacity(first, cargo);
  if (EQUIPMENT_ROI_PROBE) {
    local selectedRefit = ("defaultCargo" in candidate.engine) && candidate.engine.defaultCargo != cargo;
    OpexProbeEquipmentLog("mode=road phase=post_refit selected=" + candidate.engine.id
        + " cargo=" + cargo + " selected_refit=" + (selectedRefit ? 1 : 0)
        + " catalog_capacity=" + candidate.engine.capacity + " actual_capacity=" + result.capacity
        + " capacity_delta=" + (result.capacity - candidate.engine.capacity));
  }
  result.cost = balanceBefore - AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  result.actualCost = costs.GetCosts();

  return result;
}

/* Reconstitue la flotte d'une ligne routiere dont les vehicules ont disparu (age, destruction
 * a un passage a niveau, renouvellement qui n'a pas suivi). L'infrastructure est deja payee :
 * on ne replanifie rien. Si un vehicule reste, on le clone (ordres partages). S'il n'en reste
 * aucun, on reconstitue moteur + ordres comme a la construction. N'ajoute jamais au-dela du
 * plafond de quais de la ligne (2 x min(nStopsA, nStopsB), au moins deux vehicules).
 * Rend { added, after, reason }. */

function OpexRoadRefleet(catalog, line, have, target)
{
  local result = { added = 0, after = have, reason = "OK" };
  local missing = target - have;
  if (missing <= 0) { result.reason = "FULL"; return result; }
  if (!("depot" in line) || line.depot == null || !AIRoad.IsRoadDepotTile(line.depot)) {
    result.reason = "NODEPT"; return result;
  }
  if (!AIRoad.IsRoadStationTile(line.stationA) || !AIRoad.IsRoadStationTile(line.stationB)) {
    result.reason = "STN"; return result;
  }
  AIRoad.SetCurrentRoadType(catalog.roadType);

  local template = null;
  if (have > 0) {
    local existing = OpexLineVehicleIds(line, AIStation.GetStationID(line.stationA));
    foreach (v in existing) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_ROAD) {
        template = v;
        break;
      }
    }
  }

  local engine = (line.cargo in catalog.roadEngineByCargo) ? catalog.roadEngineByCargo[line.cargo] : null;
  local unitPrice = 0;
  if (template != null) {
    unitPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(template));
  } else if (engine != null) {
    unitPrice = engine.price;
  } else {
    result.reason = "NOENG"; return result;
  }
  if (unitPrice <= 0) { result.reason = "PRICE"; return result; }
  local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local affordable = money / unitPrice;
  if (affordable < 1) { result.reason = "CASH"; return result; }
  if (missing > affordable) missing = affordable;

  local built = [];
  if (template != null) {
    for (local i = 0; i < missing; i++) {
      if (!MODE_ROAD || !OpexModeAllowedByGame("road")) {
        if (i == 0) { result.reason = "MODE"; return result; }
        break;
      }
      local extra = AIVehicle.CloneVehicle(line.depot, template, true);
      if (!AIVehicle.IsValidVehicle(extra)) {
        if (built.len() == 0) { result.reason = "CLONE"; return result; }
        break;
      }
      built.append(extra);
    }
  } else {
    if (OpexRoadRefitCapacity(line.depot, engine, line.cargo) <= 0) {
      result.reason = "REFIT"; return result;
    }
    if (!MODE_ROAD || !OpexModeAllowedByGame("road")) { result.reason = "MODE"; return result; }
    local first = AIVehicle.BuildVehicleWithRefit(line.depot, engine.id, line.cargo);
    if (!AIVehicle.IsValidVehicle(first)) { result.reason = "VEH"; return result; }
    built.append(first);
    local nonstopFlag = AIOrder.OF_NON_STOP_INTERMEDIATE;
    local isFreight = (("kind" in line) && line.kind == "freight");
    local sourceFlags = ((isFreight || ROAD_ONLY_STARTED) ? AIOrder.OF_FULL_LOAD_ANY : AIOrder.OF_NONE) | nonstopFlag;
    local destFlags = (ROAD_ONLY_STARTED && isFreight) ? (AIOrder.OF_UNLOAD | AIOrder.OF_NO_LOAD) : AIOrder.OF_NONE;
    destFlags = destFlags | nonstopFlag;
    /* Preserver les ordres d'une ligne mail_pax existante meme apres desactivation. */
    if (("kind" in line) && line.kind == "mail_pax") {
      sourceFlags = AIOrder.OF_NONE | nonstopFlag;
      destFlags = AIOrder.OF_NONE | nonstopFlag;
    }
    /* Les ordres persistants d'une ligne convertie survivent
     * a la disparition de sa flotte. Ne pas conditionner cette reconstitution
     * au switch de CREATION : ON -> OFF ne doit pas casser une ligne payee. */
    local tourActive = ("busTourActive" in line) && line.busTourActive;
    local tourValid = false;
    local tourTile = -1;
    if (tourActive && ("busTourStops" in line)
        && typeof line.busTourStops == "array"
        && line.busTourStops.len() == 4) {
      tourTile = line.busTourStops[2];
      if (AIMap.IsValidTile(tourTile) && AIRoad.IsRoadStationTile(tourTile)
          && AICompany.IsMine(AITile.GetOwner(tourTile))) {
        local midId = AIStation.GetStationID(tourTile);
        local aId = AIStation.GetStationID(line.stationA);
        local bId = AIStation.GetStationID(line.stationB);
        tourValid = AIStation.IsValidStation(midId) && midId != aId && midId != bId;
      }
    }
    if (tourActive && !tourValid) {
      line.busTourActive = false;
      if (DECISION_LOG) OpexDecide("ROAD100_TOUR", "phase=refleet_recover line="
          + line.lineId + " reason=LOST_A1");
    }
    if (!AIOrder.AppendOrder(first, line.stationA, sourceFlags) ||
        !AIOrder.AppendOrder(first, line.stationB, destFlags) ||
        (tourValid && (!AIOrder.AppendOrder(first, tourTile, destFlags)
            || !AIOrder.AppendOrder(first, line.stationB, destFlags))) ||
        AIOrder.GetOrderCount(first) != (tourValid ? 4 : 2)) {
      AIVehicle.SellVehicle(first);
      result.reason = "ORDER"; return result;
    }
    for (local i = 1; i < missing; i++) {
      if (!OpexModeAllowedByGame("road")) break;
      local extra = AIVehicle.CloneVehicle(line.depot, first, true);
      if (!AIVehicle.IsValidVehicle(extra)) break;
      built.append(extra);
    }
  }

  foreach (v in built) {
    if (!AIVehicle.StartStopVehicle(v)) {
      if (AIVehicle.IsStoppedInDepot(v)) AIVehicle.SellVehicle(v);
      else AIVehicle.SendVehicleToDepot(v);
    } else {
      result.added++;
    }
  }
  if (result.added == 0) { result.reason = "START"; return result; }
  result.after = have + result.added;
  return result;
}
