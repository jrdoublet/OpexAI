// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Etage 3 : construire une ligne rail, sous budget d'opcodes explicite.
 *
 * Reprend les correctifs durement gagnes de ai/TrainLineAI (chacun a coute une session) :
 *  - les plans de quai sont VALIDES avant tout (tuiles constructibles et plates, plus une tuile
 *    de sortie), et le pathfinder choisit lui-meme le couple de plans en cherchant depuis
 *    plusieurs sources vers plusieurs buts. C'est ce qui a supprime le facteur x24 d'une
 *    recherche par combinaison de quais, et c'est aussi ce qui evite qu'un quai avale un virage ;
 *  - la convention [lead, station_exit] des sources/buts : la bibliotheque traite node[0] comme
 *    la vraie case de depart et node[1] comme un predecesseur virtuel, et elle AJOUTE goal[1]
 *    apres avoir atteint goal[0]. Se tromper d'ordre fait chercher depuis le quai lui-meme ;
 *  - le depot : on pose l'aiguillage AVANT le batiment et on verifie AIRail.AreTilesConnected a
 *    chaque etape. Un appel de construction qui renvoie "reussi" ne prouve PAS que le resultat
 *    est fonctionnellement raccorde.
 *
 * Ce qui est NOUVEAU ici, et propre a OpexAI : la recherche a un budget d'iterations calcule, pas
 * une constante. Voir OpexIterationBudget().
 */

/* La longueur n'est PAS une constante : catalog.nut lit `station.station_spread` chaque annee,
 * puis OpexStationPlans appelle le vrai BuildRailStation sous AITestMode avant de proposer un
 * plan. Le jeu, et non une valeur supposee, reste donc l'autorite sur le maximum utilisable. */
/* Classement natif partage des ponts : priorite vitesse, meme departage AIList. */
function OpexBridgeSortBySpeed(bridges)
{
  bridges.Valuate(AIBridge.GetMaxSpeed);
  bridges.Sort(AIList.SORT_BY_VALUE, false);
}

/* Bornes historiques de recherche (rayon 30, 12 plans) : aucune mesure de leur
 * dimensionnement n'est citee dans la revue du 07/12, etape 22 P3-7. */
const STATION_SEARCH_RADIUS = 30;
const MAX_STATION_PLANS = 12;
/* V307S=3 : complement d'octants plafonne a ce pourcentage des opcodes de la spirale du
 * meme appel (critere pre-enregistre du 22/10 : ops medianes <= 1,5 x la spirale). */
const SITE_OCTANT_BUDGET_PCT = 60;
/* v1 reste un parallele dedie, pas l'enveloppe spread. Offset 1 est le colle d'origine ;
 * 2-4 sautent la sortie/voie qui occupe le voisin. 4 x 2 x 2 = 16 sondes, rien a cote d'A*.
 * Mesure 2026-08-30 : 658/692 SITE a nClear=0, 100 % du pax. */
const JOIN_PARALLEL_MAX_SIDE = 4;
/* 50 iterations : decoupage historique de PATH_CHUNK et RAIL_SEARCH_SLICE,
 * sans calibration d'opcodes par iteration citee en revue 22 P3-7. */
const PATH_CHUNK = 50;
/* PUB-05b : taille d'un groupe FindPath(n) de la recherche segmentee. La file native ne garde
 * aucun etat entre deux appels : n ne change que la frequence de relecture de l'echeance. */
const RAIL_PATH_BATCH_ITERS = 100;
/* Plafond de cout A* historique ; aucune derivation mesuree des 200000
 * n'est citee en revue du 07/12, etape 22 P3-7. */
const PATHFINDER_MAX_COST = 200000;
/* Une tranche = un chunk de la bibliotheque. PATH_CHUNK=50 rend deja la main au moteur ;
 * c'est le rebouclage while dans OpexSearchPath qui confisquait la file (7 mois sans panneau,
 * docs/taches.md S0 undecies ter, 2026-09-03). Un seul chunk par tour, puis l'ordonnanceur
 * reprend les autres taches. */
/* [!] LITTERAL OBLIGATOIRE : `const` n'accepte en Squirrel qu'un scalaire litteral. Ni
 * `= PATH_CHUNK` (reference a une autre constante) ni `= 74 * 365 * 2` (expression) ne
 * compilent -- " scalar expected : integer,float or string ", et le fichier entier echoue a
 * la compilation, donc l'IA meurt au demarrage sur TOUS les bras, y compris le defaut.
 * Doit rester egal a PATH_CHUNK ci-dessus. */
const RAIL_SEARCH_SLICE = 50;

/* Pathfinding segmente (docs/taches.md A5), porte tel quel depuis
 * TrainLineAI::_segmentedPath (ai/TrainLineAI-segmented/main.nut:511).
 *
 * POURQUOI MAINTENANT. Sonde 2026-09-03 : 4 tentatives rail sur 10 meurent en ABND
 * (budget epuise sans chemin) -- une a 10 000 (plafond dur A3), trois a 5 000
 * (budget dynamique). Le prototype gagnait 1,7x a 3x d'iterations, mais 98 % de
 * ce gain venait des cas a 36k-95k, que A3 tronque desormais. L'objectif n'est
 * donc plus d'aller plus vite sur ce qui marche, c'est de trouver un chemin
 * sous le budget A3 d'alors (5 000-10 000 iterations). La tentative ordinaire
 * est maintenant bornee a 2 000-5 000 par ATTEMPT_FLOOR et HARD_ITERATION_CAP.
 * Segment 2000, frontiere 3 et 4 retours restent les valeurs du prototype,
 * sans nouvelle mesure citee sous ce plafond (revue 22 P3-3/P3-7).
 *
 * [!] LITTERAUX OBLIGATOIRES : `const` n'accepte qu'un scalaire litteral
 * (tache A4, " scalar expected " tuait l'IA au demarrage sur TOUS les bras). */
const SEGMENTED_SEGMENT_ITERS = 2000;
const SEGMENTED_RECOVERY_ITERS = 10000;
/* Une source A* oriente le segment par les deux dernieres cases du precedent. */
const SEGMENTED_OVERLAP = 2;
const SEGMENTED_FRONTIER_WIDTH = 3;
const SEGMENTED_MAX_BACKTRACKS = 4;
/* Garde-fou historique du prototype (50 000). La tentative ordinaire vaut
 * 2k-5k : timeSafe = min(50 000, iterationBudget) y reste egal au budget. */
const SEGMENTED_TIME_SAFE_ITERS = 50000;
/* 3 : longueur minimale d'un pont, tetes comprises. 20 recopie la borne
 * historique V294_RAIL_BRIDGE_LEN ; ce n'est pas le maximum lu dans l'API. */
const SEGMENTED_BRIDGE_MIN_LEN = 3;
const SEGMENTED_BRIDGE_MAX_LEN = 20;

/* Le plafond courant des tentatives ordinaires est HARD_ITERATION_CAP,
 * declare dans globals_pre.nut et passe par task_rail.nut. */

/* Le budget derive du rapport est AMORTI (iterations par ligne REUSSIE) ; une tentative
 * INDIVIDUELLE en demande plus, queue asymetrique. 227 tentatives 15.3 : p95(iter OK) /
 * amort <= 2,7 sur toutes les bandes, donc 4x couvre la queue. Le plancher 2000 absorbe
 * le court une fois les noeuds v2 a 310 (4*310=1240 < 2000). Mesure du 2026-08-28 : sans
 * ce facteur, 60 tentatives sur 5 ans, budgets de 50 a 400, zero ligne. Ne PAS baisser
 * M en meme temps que les noeuds. */
const ATTEMPT_MULTIPLIER = 4;
const ATTEMPT_FLOOR = 2000;

/* LA regle d'arret optimal.
 *
 * Le budget d'opcodes est un debit non reportable : la seule question est de savoir a quel
 * candidat va le prochain tick. On continue donc a chercher cette ligne-ci tant qu'elle bat
 * encore l'alternative -- c'est-a-dire tant que son rapport, recalcule sur les iterations
 * REELLEMENT depensees, reste au-dessus du rapport du meilleur candidat non essaye.
 *
 * Le seuil a une forme fermee. Avec ratio = profit * 1000 / iterations, la ligne cesse de battre
 * l'alternative des que :
 *     profit * 1000 / (depense + reste_minimal) < ratio_alternative
 * d'ou le budget maximal ci-dessous. Aucune constante magique : le seuil est le rapport du
 * candidat suivant. Pour le dernier, l'appelant fournit MIN_RATIO, le plus petit rapport encore
 * acceptable au prochain classement annuel. Le cas <=0 reste seulement un garde-fou defensif.
 */

function OpexIterationBudget(profitAnnual, alternativeRatio, hardCap = 10000)
{
  /* Le chemin est retourne avec le budget pour l'instrumentation : Z = pas d'alternative,
   * F = plancher de tentative, C = plafond dur, N = forme fermee non bornee. */
  if (alternativeRatio <= 0) return { budget = hardCap, path = "Z" };
  local budget = ATTEMPT_MULTIPLIER * (profitAnnual * 1000) / alternativeRatio;
  if (budget < ATTEMPT_FLOOR) return { budget = ATTEMPT_FLOOR, path = "F" };
  if (budget > hardCap) return { budget = hardCap, path = "C" };
  return { budget = budget, path = "N" };
}

/* Plans de quai autour d'un centre, generes dans les deux sens de chaque axe.
 * otherCenter n'oriente pas l'enumeration : ce parametre n'est pas lu.
 * Porte de TrainLineAI::_makeStationPlans. */
/* Une gare rail peut etre parfaitement plate, acceptee par BuildRailStation et pourtant ne servir
 * AUCUN cargo : le smoke traction 42 a construit ainsi 5 lignes fret a note -1 permanente. Les
 * trois trains etaient en VS_AT_STATION a l'ordre source, vitesse et chargement nuls, alors que
 * l'industrie produisait encore 135 unites/mois. La commande et la voie etaient donc innocente ;
 * l'empreinte du quai etait hors du bassin de l'industrie.
 *
 * GetCargoProduction/Acceptance est la sonde exacte deja utilisee par builder_road.nut. On la
 * consulte pour chacune des `length` tuiles : une seule partie de gare dans le rayon suffit au
 * moteur. 8 est le seuil documente de l'acceptation complete (en huitiemes), pas un rendement
 * suppose. Ce preflight epargne une voie, un depot et 1 a 8 locomotives a une ligne qui ne pourra
 * jamais charger. */
/* Premier filtre par rectangle de quai de la spirale (seul appelant : OpexStationPlans).
 * Un rectangle hors de l'autorite de la ville servie compte comme sans cargo : la spirale passe
 * au suivant, exactement comme si le filtre etait dans sa boucle. Meme arite (6). */
function OpexRailPlatformCargoValue(anchor, step, length, cargo, coverage, wantProduction)
{
  if (RAIL_PASSENGER_SITE_TOWN != null && AITile.GetTownAuthority(anchor) != RAIL_PASSENGER_SITE_TOWN) {
    RAIL_PASSENGER_SITE_OUTSIDE++;
    return 0;
  }
  local best = 0;
  for (local i = 0; i < length; i++) {
    local tile = anchor + step * i;
    local value = wantProduction
        ? AITile.GetCargoProduction(tile, cargo, 1, 1, coverage)
        : AITile.GetCargoAcceptance(tile, cargo, 1, 1, coverage);
    if (value > best) best = value;
  }
  return best;
}

/* V190 : Recherche les quais paralleles candidats pour un plan de quai avant construction de la gare. */
function OpexRailFindParallelPlatforms(platform, allowSlopes = false, maxSide = JOIN_PARALLEL_MAX_SIDE)
{
  local length = platform.length;
  local plans = [];
  local sideways = platform.direction == AIRail.RAILTRACK_NE_SW
      ? AIMap.GetTileIndex(0, 1) : AIMap.GetTileIndex(1, 0);
  local existingStId = ("stationId" in platform) ? platform.stationId
      : (AIMap.IsValidTile(platform.anchor) ? AIStation.GetStationID(platform.anchor) : AIStation.STATION_INVALID);

  for (local dist = 1; dist <= maxSide; dist++) {
    for (local flip = -1; flip <= 1; flip += 2) {
      local anchor2 = platform.anchor + sideways * (dist * flip);
      local farExit = (platform.station_exit != platform.anchor) ? 1 : 0;
      local stationExit2 = farExit != 0 ? anchor2 + platform.step * (length - 1) : anchor2;
      local lead2 = farExit != 0 ? stationExit2 + platform.step : stationExit2 - platform.step;

      local usable = AIMap.IsValidTile(lead2) && AITile.IsBuildable(lead2) &&
          (allowSlopes || AITile.GetSlope(lead2) == AITile.SLOPE_FLAT);
      for (local i = 0; i < length && usable; i++) {
        local tile = anchor2 + platform.step * i;
        usable = AIMap.IsValidTile(tile) && AITile.IsBuildable(tile) &&
            (allowSlopes || AITile.GetSlope(tile) == AITile.SLOPE_FLAT);
      }
      if (!usable) continue;

      local joins = false;
      {
        local probe = AITestMode();
        if (AIStation.IsValidStation(existingStId)) {
          joins = AIRail.BuildRailStation(anchor2, platform.direction, 1, length, existingStId);
        } else if (dist == 1) {
          local testAnchor = (flip > 0) ? platform.anchor : anchor2;
          joins = AIRail.BuildRailStation(testAnchor, platform.direction, 2, length, AIStation.STATION_NEW);
        } else {
          local ok1 = AIRail.BuildRailStation(platform.anchor, platform.direction, 1, length, AIStation.STATION_NEW);
          if (ok1) {
            local testStId = AIStation.GetStationID(platform.anchor);
            if (AIStation.IsValidStation(testStId)) {
              joins = AIRail.BuildRailStation(anchor2, platform.direction, 1, length, testStId);
            }
          }
        }
      }
      if (joins) {
        plans.push({ anchor = anchor2, station_exit = stationExit2, lead = lead2,
                     direction = platform.direction, step = platform.step, length = length });
      }
    }
  }
  return plans;
}

/* V190 : Collecte les tuiles de quai et de sortie (lead) reservees pour la seconde voie. */
function OpexRailCollectParallelTiles(plansA, plansB)
{
  local reserved = {};
  local allPlans = [];
  if (plansA != null) { foreach (p in plansA) if (p != null) allPlans.push(p); }
  if (plansB != null) { foreach (p in plansB) if (p != null) allPlans.push(p); }

  foreach (plan in allPlans) {
    local parallels = null;
    if (("parallels" in plan) && plan.parallels != null) {
      parallels = plan.parallels;
    } else {
      parallels = OpexRailFindParallelPlatforms(plan);
    }
    if (parallels != null) {
      foreach (p2 in parallels) {
        if (AIMap.IsValidTile(p2.lead)) reserved[p2.lead] <- true;
        for (local i = 0; i < p2.length; i++) {
          local t = p2.anchor + p2.step * i;
          if (AIMap.IsValidTile(t)) reserved[t] <- true;
        }
      }
    }
  }
  // Ne jamais interdire la sortie ou le lead d'un quai primaire de plansA ou plansB
  foreach (plan in allPlans) {
    if (("lead" in plan) && (plan.lead in reserved)) delete reserved[plan.lead];
    if (("station_exit" in plan) && (plan.station_exit in reserved)) delete reserved[plan.station_exit];
  }
  return reserved;
}

/* V190 : Fusionne les tuiles interdites d'urbanisme (clearance) et les tuiles reservees pour le quai 2. */
function OpexRailMergeIgnoredTiles(clearanceTiles, plansA, plansB)
{
  local reserved = OpexRailCollectParallelTiles(plansA, plansB);
  if (clearanceTiles == null || clearanceTiles.len() == 0) {
    local list = [];
    foreach (tile, _ in reserved) list.push(tile);
    return list;
  }
  local merged = {};
  foreach (tile in clearanceTiles) merged[tile] <- true;
  foreach (tile, _ in reserved) merged[tile] <- true;
  local list = [];
  foreach (tile, _ in merged) list.push(tile);
  return list;
}

/* V307S 1.8 : directions E, SE, S, SW, W, NW, N, NE.
 * Le calcul ne depend pas des sondes V307 longue distance. */
function OpexRailSiteOctantIndex(dx, dy)
{
  if (dx == 0 && dy == 0) return -1;
  local ax = abs(dx), ay = abs(dy);
  if (ax > 2 * ay) return dx > 0 ? 0 : 4;
  if (ay > 2 * ax) return dy > 0 ? 2 : 6;
  if (dx > 0) return dy > 0 ? 1 : 7;
  return dy > 0 ? 3 : 5;
}

function OpexRailCountActiveOctants(counts)
{
  local n = 0;
  for (local i = 0; i < 8; i++) if (counts[i] > 0) n++;
  return n;
}

function OpexRailPassengerSitePlansDirect(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                          wantProduction, stats = null, requireDouble = false, exactCargo = false, workMark = null)
{
  if (OPEX_LEVEL_LIMITS && wantProduction) {
    local indId = AIIndustry.GetIndustryID(center);
    if (AIIndustry.IsValidIndustry(indId) && OpexIndustryPrimaryRivalServed(indId, center, coverage)) return [];
  }
  local opsAtStart = DECISION_LOG ? OpexOpsClock() : 0;

  local plans = [];
  local axes = [
    [AIRail.RAILTRACK_NE_SW, AIMap.GetTileIndex(1, 0)],
    [AIRail.RAILTRACK_NW_SE, AIMap.GetTileIndex(0, 1)],
  ];
  for (local r = 0; r <= radius && plans.len() < maxPlans; r++) {
    for (local dx = -r; dx <= r && plans.len() < maxPlans; dx++) {
      for (local dy = -r; dy <= r && plans.len() < maxPlans; dy++) {
        if (exactCargo && workMark != null && OpexOpsMeasureEnd(workMark) >= LONG_GOODS_SLICE_OPS) return plans;
        if (abs(dx) != r && abs(dy) != r) continue;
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
                  ? OpexLongGoodsPlatformCargo(anchor, step, length, cargo, coverage, wantProduction)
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
                  parallels = OpexRailFindParallelPlatforms({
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

/* Un raccordement v1 ne melange jamais deux circulations sur le meme quai : on ajoute un quai
 * parallele, joint au meme StationID mais avec sa propre entree. AIRail.BuildRailStation accepte
 * bien un StationID existant (api/script_rail.hpp), mais ne sait pas "agrandir" abstraitement une
 * gare : ce quai explicite est donc l'unite atomique, et l'absence d'aiguillage protege la voie
 * voisine du bouchon a une voie mesure le 2026-08-28.
 *
 * platform est le plan que nous avions nous-memes pose pour la ligne voisine. On ne cherche pas a
 * inferer une gare generique (aeroport, dock, ou gare humaine) : cette tranche n'est autorisee a
 * toucher que la geometrie dont elle connait l'origine. Les deux choix d'extremite donnent au
 * pathfinder une entree dediee sans avoir a raccorder la voie ancienne.
 *
 * L'offset 1 d'origine laissait les deux cotes bloques par la sortie, un depot ou un quai deja
 * joint. On elargit PERPENDICULAIREMENT seulement, meme orientation, meme longueur : ce n'est
 * pas le scan d'enveloppe de AAAHogEx. stats recoit nClear / nCargo (= nClear, le cargo n'est
 * pas un filtre ici) / nCmd, pour que PS ne reste plus a 0,0,0 sur un echec de quai joint. */
function OpexJoinPlatformPlans(platform, stationId, stats = null)
{
  local length = platform.length;
  local plans = [];
  local sideways = platform.direction == AIRail.RAILTRACK_NE_SW
      ? AIMap.GetTileIndex(0, 1) : AIMap.GetTileIndex(1, 0);
  for (local dist = 1; dist <= JOIN_PARALLEL_MAX_SIDE; dist++) {
    for (local flip = -1; flip <= 1; flip += 2) {
      local anchor = platform.anchor + sideways * (dist * flip);
      for (local farExit = 0; farExit <= 1; farExit++) {
        local stationExit = farExit != 0 ? anchor + platform.step * (length - 1) : anchor;
        local lead = farExit != 0 ? stationExit + platform.step : stationExit - platform.step;
        local usable = AIMap.IsValidTile(lead) && AITile.IsBuildable(lead) &&
            AITile.GetSlope(lead) == AITile.SLOPE_FLAT;
        for (local i = 0; i < length && usable; i++) {
          local tile = anchor + platform.step * i;
          usable = AIMap.IsValidTile(tile) && AITile.IsBuildable(tile) &&
              AITile.GetSlope(tile) == AITile.SLOPE_FLAT;
        }
        if (!usable) continue;
        /* v233l_foreign_platform bit 2 : le bout oppose a l'amorce ne prolonge rien a nous. */
        {
          local foreign = OpexForeignPlatformBack(anchor, length, platform.direction, farExit != 0);
          if (foreign != null) {
            if (DECISION_LOG) OpexDecide("FOREIGN_PLATFORM", "where=join anchor=" + anchor
                + " station=" + stationId + " back=" + foreign.back + " kind=" + foreign.kind);
            continue;
          }
        }
        if (stats != null) {
          stats.nClear++;
          stats.nCargo++;
        }

        /* Le test inclut les regles de jointure et de taille de gare du moteur. Une reussite de
         * BuildRailStation ne suffit toujours pas pour la VOIE : elle sera controlee plus bas par
         * AreTilesConnected apres chaque pose. */
        local joins = false;
        {
          local probe = AITestMode();
          joins = AIRail.BuildRailStation(anchor, platform.direction, 1, length, stationId);
        }
        if (joins) {
          if (stats != null) stats.nCmd++;
          plans.push({ anchor = anchor, station_exit = stationExit, lead = lead,
                       direction = platform.direction, step = platform.step, length = length });
        }
      }
    }
  }
  return plans;
}

/* V264 : boite inclusive des tuiles train de la gare (AITileList_StationType). */
function OpexRailStationTileBox(stationId)
{
  local tiles = AITileList_StationType(stationId, AIStation.STATION_TRAIN);
  local x0 = -1;
  local y0 = -1;
  local x1 = -1;
  local y1 = -1;
  for (local tile = tiles.Begin(); !tiles.IsEnd(); tile = tiles.Next()) {
    local x = AIMap.GetTileX(tile);
    local y = AIMap.GetTileY(tile);
    if (x0 < 0 || x < x0) x0 = x;
    if (y0 < 0 || y < y0) y0 = y;
    if (x > x1) x1 = x;
    if (y > y1) y1 = y;
  }
  if (x0 < 0) return null;
  return { x0 = x0, y0 = y0, x1 = x1, y1 = y1 };
}

/* Distance de Tchebychev d'une ancre a un rectangle inclusif. 0 = dans le rectangle. */
function OpexRailChebyshevToRect(ax, ay, x0, y0, x1, y1)
{
  local dx = 0;
  if (ax < x0) dx = x0 - ax;
  else if (ax > x1) dx = ax - x1;
  local dy = 0;
  if (ay < y0) dy = y0 - ay;
  else if (ay > y1) dy = ay - y1;
  return dx > dy ? dx : dy;
}

/* Union du quai neuf avec la gare : largeur et hauteur <= station.station_spread.
 * station_cmd.cpp CanExpandRailStation (~1204) et w_org/h_org (~1471).
 * script_rail.cpp:162 : NE_SW = AXIS_X (longueur en X), NW_SE = AXIS_Y.
 * alongX vrai : quai de `length` tuiles en X et 1 en Y. */
function OpexRailStationSpreadWindow(box, spread, length, alongX)
{
  local ax0;
  local ax1;
  local ay0;
  local ay1;
  if (alongX) {
    ax0 = box.x1 - spread + 1;
    ax1 = box.x0 + spread - length;
    ay0 = box.y1 - spread + 1;
    ay1 = box.y0 + spread - 1;
  } else {
    ax0 = box.x1 - spread + 1;
    ax1 = box.x0 + spread - 1;
    ay0 = box.y1 - spread + 1;
    ay1 = box.y0 + spread - length;
  }
  return { ax0 = ax0, ax1 = ax1, ay0 = ay0, ay1 = ay1 };
}

function OpexRailAnchorInSpreadWindow(win, ax, ay)
{
  return ax >= win.ax0 && ax <= win.ax1 && ay >= win.ay0 && ay <= win.ay1;
}

/* Ancres deja sondees par OpexJoinPlatformPlans : meme axe, offset perpendiculaire
 * 1..JOIN_PARALLEL_MAX_SIDE. NE_SW decale en Y, sinon en X
 * (OpexJoinPlatformPlans, sideways). */
function OpexRailIsParallelJoinAnchor(platform, ax, ay)
{
  local px = AIMap.GetTileX(platform.anchor);
  local py = AIMap.GetTileY(platform.anchor);
  local sx = 1;
  local sy = 0;
  if (platform.direction == AIRail.RAILTRACK_NE_SW) {
    sx = 0;
    sy = 1;
  }
  local dx = ax - px;
  local dy = ay - py;
  if (sx == 0) {
    if (dx != 0 || dy == 0) return false;
    local ady = dy < 0 ? -dy : dy;
    return ady >= 1 && ady <= JOIN_PARALLEL_MAX_SIDE;
  }
  if (dy != 0 || dx == 0) return false;
  local adx = dx < 0 ? -dx : dx;
  return adx >= 1 && adx <= JOIN_PARALLEL_MAX_SIDE;
}

/* Un quai, deux sorties, meme contrat que OpexJoinPlatformPlans. Longueur unique :
 * platform.length, celle que OpexBuildTrains lit sur le candidat. */
function OpexRailTrySpreadJoinAnchor(plans, stationId, stats, length, ax, ay, direction, step)
{
  if (plans.len() >= MAX_STATION_PLANS) return;
  local anchor = AIMap.GetTileIndex(ax, ay);
  for (local farExit = 0; farExit <= 1; farExit++) {
    if (plans.len() >= MAX_STATION_PLANS) return;
    local stationExit = farExit != 0 ? anchor + step * (length - 1) : anchor;
    local lead = farExit != 0 ? stationExit + step : stationExit - step;
    local usable = AIMap.IsValidTile(lead) && AITile.IsBuildable(lead) &&
        AITile.GetSlope(lead) == AITile.SLOPE_FLAT;
    for (local i = 0; i < length && usable; i++) {
      local tile = anchor + step * i;
      usable = AIMap.IsValidTile(tile) && AITile.IsBuildable(tile) &&
          AITile.GetSlope(tile) == AITile.SLOPE_FLAT;
    }
    if (!usable) continue;
    /* v233l_foreign_platform bit 2 : un quai en ligne avec un quai de la gare (meme axe,
     * bout a bout) rendrait ce quai traversant ; idem voie, depot, pont/tunnel a nous. */
    {
      local foreign = OpexForeignPlatformBack(anchor, length, direction, farExit != 0);
      if (foreign != null) {
        if (DECISION_LOG) OpexDecide("FOREIGN_PLATFORM", "where=spread anchor=" + anchor
            + " station=" + stationId + " back=" + foreign.back + " kind=" + foreign.kind);
        continue;
      }
    }
    if (stats != null) {
      stats.nClear++;
      stats.nCargo++;
    }
    local joins = false;
    {
      local probe = AITestMode();
      joins = AIRail.BuildRailStation(anchor, direction, 1, length, stationId);
    }
    if (!joins) continue;
    if (stats != null) stats.nCmd++;
    /* stationId est pose par l'appelant avec <- : le slot ne doit pas deja exister. */
    local built = { anchor = anchor, station_exit = stationExit, lead = lead,
                    direction = direction, step = step, length = length };
    plans.push(built);
  }
}

function OpexRailVisitSpreadJoinAnchor(plans, platform, stationId, stats, length, ax, ay, scan, dist)
{
  if (plans.len() >= MAX_STATION_PLANS) return;
  if (ax < 0 || ay < 0 || ax >= scan.mapX || ay >= scan.mapY) return;
  if (OpexRailChebyshevToRect(ax, ay, scan.x0, scan.y0, scan.x1, scan.y1) != dist) return;
  if (OpexRailAnchorInSpreadWindow(scan.winX, ax, ay)) {
    if (platform.direction != AIRail.RAILTRACK_NE_SW || !OpexRailIsParallelJoinAnchor(platform, ax, ay)) {
      OpexRailTrySpreadJoinAnchor(plans, stationId, stats, length, ax, ay,
                              AIRail.RAILTRACK_NE_SW, scan.stepX);
    }
  }
  if (plans.len() >= MAX_STATION_PLANS) return;
  if (OpexRailAnchorInSpreadWindow(scan.winY, ax, ay)) {
    if (platform.direction != AIRail.RAILTRACK_NW_SE || !OpexRailIsParallelJoinAnchor(platform, ax, ay)) {
      OpexRailTrySpreadJoinAnchor(plans, stationId, stats, length, ax, ay,
                              AIRail.RAILTRACK_NW_SE, scan.stepY);
    }
  }
}

/* Anneau de Tchebychev autour du rectangle existant. Le proche (1..JOIN_PARALLEL_MAX_SIDE)
 * passe avant le reste de la boite, pour qu'un quai perpendiculaire adjacent ne balaie
 * pas toute l'emprise. Plafond MAX_STATION_PLANS. */
function OpexRailScanSpreadJoinRing(plans, platform, stationId, stats, box, spread, length, distMin, distMax)
{
  local scan = {
    mapX = AIMap.GetMapSizeX(),
    mapY = AIMap.GetMapSizeY(),
    x0 = box.x0, y0 = box.y0, x1 = box.x1, y1 = box.y1,
    winX = OpexRailStationSpreadWindow(box, spread, length, true),
    winY = OpexRailStationSpreadWindow(box, spread, length, false),
    stepX = AIMap.GetTileIndex(1, 0),
    stepY = AIMap.GetTileIndex(0, 1)
  };
  for (local dist = distMin; dist <= distMax; dist++) {
    if (plans.len() >= MAX_STATION_PLANS) return;
    local xLo = box.x0 - dist;
    local xHi = box.x1 + dist;
    local yNorth = box.y0 - dist;
    local ySouth = box.y1 + dist;
    for (local ax = xLo; ax <= xHi; ax++) {
      if (plans.len() >= MAX_STATION_PLANS) return;
      OpexRailVisitSpreadJoinAnchor(plans, platform, stationId, stats, length, ax, yNorth, scan, dist);
      if (ySouth != yNorth) {
        OpexRailVisitSpreadJoinAnchor(plans, platform, stationId, stats, length, ax, ySouth, scan, dist);
      }
    }
    local yLo = box.y0 - dist + 1;
    local yHi = box.y1 + dist - 1;
    for (local ay = yLo; ay <= yHi; ay++) {
      if (plans.len() >= MAX_STATION_PLANS) return;
      OpexRailVisitSpreadJoinAnchor(plans, platform, stationId, stats, length, xLo, ay, scan, dist);
      if (xHi != xLo) {
        OpexRailVisitSpreadJoinAnchor(plans, platform, stationId, stats, length, xHi, ay, scan, dist);
      }
    }
  }
}

/* V264 : quai joint hors du parallele, dans l'emprise moteur. Une seule longueur,
 * celle du quai deja pose. Echec = liste vide (pas de seconde gare, pas de quai plus court).
 * Aucun seuil de caisse supplementaire ajoute.
 * station.distant_join_stations (game_settings.ini:136, defaut vrai) et
 * station.station_spread (game_settings.ini:108, defaut 12, min 4, max 64).
 * Un spread < 4 est refuse : c'est le minimum moteur, sans repli a 12. */
function OpexRailFindSpreadJoinPlans(platform, stationId, stats = null)
{
  if (platform == null) return [];
  if (!("length" in platform) || !("anchor" in platform)
      || !("direction" in platform) || !("step" in platform)) return [];
  local length = platform.length;
  if (length < 1) return [];
  if (!AIStation.IsValidStation(stationId)) return [];
  if (!AIStation.HasStationType(stationId, AIStation.STATION_TRAIN)) return [];
  if (!AIGameSettings.GetValue("station.distant_join_stations")) return [];
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread == null || spread < 4) return [];
  if (length > spread) return [];
  local box = OpexRailStationTileBox(stationId);
  if (box == null) return [];
  local plans = [];
  OpexRailScanSpreadJoinRing(plans, platform, stationId, stats, box, spread, length, 1, JOIN_PARALLEL_MAX_SIDE);
  if (plans.len() < MAX_STATION_PLANS) {
    OpexRailScanSpreadJoinRing(plans, platform, stationId, stats, box, spread, length,
                       JOIN_PARALLEL_MAX_SIDE + 1, spread);
  }
  return plans;
}

/* Un couple de plans a une longueur donnee. Rend nA/nB meme en echec : c'est ce qui permet de
 * distinguer SITEA, SITEB et SITEAB, au lieu du seau unique NOPLAN. Les closures Squirrel de
 * cet environnement ne capturent pas les locaux englobants -- d'ou une fonction libre. */
function OpexRailTryPlatformLength(catalog, candidate, length, statsA, statsB)
{
  local plansA = OpexStationPlans(candidate.src, candidate.dst, STATION_SEARCH_RADIUS, length,
                                  MAX_STATION_PLANS, candidate.cargo, catalog.railCoverage, true,
                                  statsA);
  if (plansA.len() == 0) {
    return { ok = false, nA = 0, nB = -1, plansA = plansA, plansB = [] };
  }
  local plansB = OpexStationPlans(candidate.dst, candidate.src, STATION_SEARCH_RADIUS, length,
                                  MAX_STATION_PLANS, candidate.cargo, catalog.railCoverage,
                                  candidate.kind == "pax", statsB);
  if (plansB.len() == 0) {
    return { ok = false, nA = plansA.len(), nB = 0, plansA = plansA, plansB = plansB };
  }
  return { ok = true, nA = plansA.len(), nB = plansB.len(), plansA = plansA, plansB = plansB };
}

function OpexRailSiteReason(sawA, sawB)
{
  if (!sawA && !sawB) return "SITEAB";
  if (!sawA) return "SITEA";
  return "SITEB";
}

/* RAIL-OPEN : cache volontairement transitoire et borne des ECHOUEMENTS de quai joint.
 * Un refus n'est pas un abandon de la paire : pendant 45 jours, eviter de recommencer
 * la meme recherche de site et essayer directement le repli si la caisse le permet.
 * Pas de memorisation sous rail_open=0 ; Save/Load reconstruira ce cache opportuniste. */
RAIL_OPEN_JOIN_FAILURES <- {};
/* Delai 45 jours et plafond 128 echecs : bornes historiques, sans mesure
 * de peremption ou de taille citee en revue du 07/12, etape 22 P3-7. */
const RAIL_OPEN_JOIN_RETRY_DAYS = 45;
const RAIL_OPEN_JOIN_FAILURE_LIMIT = 128;

function OpexRailOpenJoinKey(candidate, joinedLength)
{
  local endName = (("joinEnd" in candidate) && candidate.joinEnd == "B") ? "B" : "A";
  return endName + "|" + candidate.joinStationId + "|" + candidate.src + "|"
      + candidate.dst + "|" + candidate.cargo + "|" + joinedLength;
}

function OpexRailOpenJoinCooling(key)
{
  if (!(key in RAIL_OPEN_JOIN_FAILURES)) return false;
  local age = AIDate.GetCurrentDate() - RAIL_OPEN_JOIN_FAILURES[key];
  if (age >= 0 && age < RAIL_OPEN_JOIN_RETRY_DAYS) return true;
  delete RAIL_OPEN_JOIN_FAILURES[key];
  return false;
}

function OpexRailOpenRememberJoinFailure(key)
{
  if (RAIL_OPEN_JOIN_FAILURES.len() >= RAIL_OPEN_JOIN_FAILURE_LIMIT)
    RAIL_OPEN_JOIN_FAILURES = {};
  RAIL_OPEN_JOIN_FAILURES[key] <- AIDate.GetCurrentDate();
}

/* Adapter le scan V264 sans modifier son chemin historique B : la sonde sibling
 * part de A, tandis que les tests V264 garantissent parallel->spread pour B. */
function OpexRailOpenSiblingSpreadPlans(candidate, statsA)
{
  return OpexRailFindSpreadJoinPlans(candidate.joinPlatform, candidate.joinStationId, statsA);
}

/* EB2 a perdu sa porte A : le nouveau fallback n'est permis que par RAIL-OPEN
 * et avec du vrai cash au-dela du capital estime. La garde centrale de
 * worker-1 (MIN_CASH et HEADROOM) s'applique aussi : on prefinance en plus
 * un quai COMPLET de longueur identique et deux tuiles de raccordement.
 * Ce n'est pas un devis : le devis exact et CASH sont testes avant toute pose. */
function OpexRailOpenNewStationFunded(catalog, candidate, joinedLength)
{
  if (candidate.kind != "freight"
      || !("capital" in candidate) || candidate.capital <= 0
      || !("profitAnnual" in candidate) || candidate.profitAnnual <= 0
      || joinedLength <= 0 || catalog.costStation <= 0) return false;
  local extra = catalog.costStation * joinedLength + 2 * catalog.costTrackPerTile;
  if (extra <= 0) return false;
  return OpexRailOpenCashReady(candidate.capital + extra);
}

/* Source par cargo : quai NEUF qui ne touche, ni par
 * chevauchement ni en diagonale, aucune gare, et dont les tuiles d'approche sont libres. */
function OpexRailNewStationNoContact(plan)
{
  if (plan == null
      || !("anchor" in plan) || !("length" in plan) || !("step" in plan)
      || plan.length <= 0 || (("stationId" in plan)
          && plan.stationId != AIStation.STATION_NEW)) return false;
  local width = AIMap.GetMapSizeX();
  local height = AIMap.GetMapSizeY();
  for (local i = 0; i < plan.length; i++) {
    local tile = plan.anchor + plan.step * i;
    if (!AIMap.IsValidTile(tile) || !AITile.IsBuildable(tile)) return false;
    local x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile);
    for (local dx = -1; dx <= 1; dx++) {
      for (local dy = -1; dy <= 1; dy++) {
        local nx = x + dx, ny = y + dy;
        if (nx < 0 || nx >= width || ny < 0 || ny >= height) return false;
        if (AITile.IsStationTile(AIMap.GetTileIndex(nx, ny))) return false;
      }
    }
  }
  /* La gare neuve ne doit pas relier une voie preexistante de la gare mere
   * par son extremite libre. Le chemin A* est controle separement et ne
   * couvre pas cette tuile, qui peut connecter physiquement deux reseaux. */
  local first = plan.anchor;
  local last = plan.anchor + plan.step * (plan.length - 1);
  local approaches = [first - plan.step, last + plan.step];
  foreach (approach in approaches) {
    local end = approach == first - plan.step ? first : last;
    if (!AIMap.IsValidTile(approach)
        || AIMap.DistanceManhattan(approach, end) != 1) return false;
    if (AIRail.IsRailTile(approach) || AIRail.IsRailDepotTile(approach)
        || AIRail.IsRailStationTile(approach) || AITile.IsStationTile(approach)
        || AIBridge.IsBridgeTile(approach) || AITunnel.IsTunnelTile(approach))
      return false;
  }
  local test = AITestMode();
  return AIRail.BuildRailStation(plan.anchor, plan.direction, 1, plan.length,
                                 AIStation.STATION_NEW);
}

/* Cherche les deux extremites a la meme longueur, du quai economiquement voulu vers le plancher
 * d'une locomotive et un wagon. Le test de chaque longueur reste celui de OpexStationPlans :
 * plat, constructible, cargo dans le rayon et BuildRailStation en AITest. Une longueur plus
 * courte est donc un vrai plan constructible, pas une approximation geometrique.
 *
 * Le seau NOPLAN est eclate : SITEA / SITEB / SITEAB. La cause mesuree du 50 % restant n'etait
 * pas le site search -- c'etaient des origines fret sans tuile de terre dans le bassin
 * (OpexRailOriginSitable, candidates.nut).
 */
function OpexRailPlatformPlans(catalog, candidate)
{
  if (OpexIsLongGoodsCandidate(candidate)) return OpexLongGoodsPlatformPlans(catalog, candidate);
  local statsA = { nClear = 0, nCargo = 0, nCmd = 0 };
  local statsB = { nClear = 0, nCargo = 0, nCmd = 0 };

  local floor = OpexRailMinimumPlatformLength();
  local wanted = candidate.platformLength;
  if (wanted > catalog.platformLength) wanted = catalog.platformLength;
  local sawA = false;
  local sawB = false;

  /* V88 / V178 : si le candidat dispose d'un quai joint a une gare existante.
   * Historiquement V88 joint toujours A. `joinEnd=B` (V178, destination partagee) joint B
   * sans inverser src/dst (interdit pour le fret). */
  if (("joinPlatform" in candidate) && candidate.joinPlatform != null &&
      ("joinStationId" in candidate) && candidate.joinStationId >= 0) {
    local joinB = ("joinEnd" in candidate) && candidate.joinEnd == "B";
    local jointLength = candidate.joinPlatform.length;
    local joinHasA = false;
    local joinHasB = false;
    local railOpenSibling = !joinB
        && ("railOpen" in candidate) && candidate.railOpen
        && ("sibling_src" in candidate) && candidate.sibling_src;
    local railOpenB = joinB
        && ((("shared_dest" in candidate) && candidate.shared_dest)
            || (("convergent_dest" in candidate) && candidate.convergent_dest));
    local railOpenJoin = railOpenSibling || railOpenB;
    local railOpenKey = railOpenJoin ? OpexRailOpenJoinKey(candidate, jointLength) : null;
    local railOpenCooldown = railOpenJoin && OpexRailOpenJoinCooling(railOpenKey);
    /* V178 : un rattachement a une destination partagee n'est PAS un simple indice de placement,
     * c'est le contrat physique du candidat. Sans ce garde, tomber dans la recherche libre plus
     * bas tout en gardant joinLineId fait ignorer la ligne existante dans _tooClose et permet de
     * contourner ORIGIN_SEPARATION avec une seconde gare. V88 conserve son fallback historique. */
    local strictOriginReuseJoin = (("shared_dest" in candidate) && candidate.shared_dest)
        || (("convergent_dest" in candidate) && candidate.convergent_dest)
        || (("sibling_src" in candidate) && candidate.sibling_src);
    if (!joinB) {
      local jointPlansA = railOpenCooldown ? []
          : OpexJoinPlatformPlans(candidate.joinPlatform, candidate.joinStationId, statsA);
      if (railOpenSibling && jointPlansA.len() == 0 && !railOpenCooldown)
        jointPlansA = OpexRailOpenSiblingSpreadPlans(candidate, statsA);
      joinHasA = jointPlansA.len() > 0;
      if (jointPlansA.len() > 0) {
        foreach (p in jointPlansA) {
          p.stationId <- candidate.joinStationId;
        }
        local plansB = OpexStationPlans(candidate.dst, candidate.src, STATION_SEARCH_RADIUS, jointLength,
                                        MAX_STATION_PLANS, candidate.cargo, catalog.railCoverage,
                                        candidate.kind == "pax", statsB);
        joinHasB = plansB.len() > 0;
        if (plansB.len() > 0) {
          if (DECISION_LOG && railOpenSibling)
            OpexDecide("RAIL_OPEN_SITE", "phase=joint_plan end=A src=" + candidate.src
                + " dst=" + candidate.dst + " station=" + candidate.joinStationId
                + " plans=" + jointPlansA.len());
          return { plansA = jointPlansA, plansB = plansB, length = jointLength,
                   slopeRelaxed = 0, reason = "OK", statsA = statsA, statsB = statsB };
        }
        sawA = true;
      }
    } else {
      local jointPlansB = railOpenCooldown ? []
          : OpexJoinPlatformPlans(candidate.joinPlatform, candidate.joinStationId, statsB);
      if ((("convergent_dest" in candidate) && candidate.convergent_dest == 1) || railOpenB) {
        local joinMode = "parallel";
        if (jointPlansB.len() == 0) {
          if (!railOpenCooldown) {
            jointPlansB = OpexRailFindSpreadJoinPlans(candidate.joinPlatform, candidate.joinStationId, statsB);
            joinMode = "spread";
          } else {
            joinMode = "cooldown";
          }
        }
        if (DECISION_LOG) {
          if (("convergent_dest" in candidate) && candidate.convergent_dest == 1) {
            local joinedLength = jointPlansB.len() > 0 ? jointPlansB[0].length : 0;
            OpexDecide("V264_JOIN", "mode=" + joinMode + " n=" + jointPlansB.len()
                + " len=" + joinedLength + " station=" + candidate.joinStationId
                + " src=" + candidate.src + " dst=" + candidate.dst);
          }
        }
      }
      joinHasB = jointPlansB.len() > 0;
      if (jointPlansB.len() > 0) {
        foreach (p in jointPlansB) {
          p.stationId <- candidate.joinStationId;
        }
        /* A reste toujours l'origine productrice, y compris quand B reutilise une gare existante.
         * L'ancien `candidate.kind == "pax"` passait false pour le fret et testait donc
         * l'ACCEPTATION du cargo sur la source : faux SITEA systematique des extensions fret B. */
        local plansA = OpexStationPlans(candidate.src, candidate.dst, STATION_SEARCH_RADIUS, jointLength,
                                        MAX_STATION_PLANS, candidate.cargo, catalog.railCoverage,
                                        true, statsA);
        joinHasA = plansA.len() > 0;
        if (plansA.len() > 0) {
          if (DECISION_LOG && railOpenB)
            OpexDecide("RAIL_OPEN_SITE", "phase=joint_plan end=B src=" + candidate.src
                + " dst=" + candidate.dst + " station=" + candidate.joinStationId
                + " plans=" + jointPlansB.len());
          return { plansA = plansA, plansB = jointPlansB, length = jointLength,
                   slopeRelaxed = 0, reason = "OK", statsA = statsA, statsB = statsB };
        }
        sawB = true;
      }
    }
    if (railOpenJoin) {
      local joinedFound = joinB ? joinHasB : joinHasA;
      if (!joinedFound && !railOpenCooldown) OpexRailOpenRememberJoinFailure(railOpenKey);
      if (DECISION_LOG) {
        OpexDecide("RAIL_OPEN_SITE", "phase=join end=" + (joinB ? "B" : "A")
            + " src=" + candidate.src + " dst=" + candidate.dst
            + " station=" + candidate.joinStationId + " found=" + (joinedFound ? 1 : 0)
            + " cooldown=" + (railOpenCooldown ? 1 : 0));
      }
    }
    if (strictOriginReuseJoin) {
      local railOpenFallback = railOpenJoin
          && OpexRailOpenNewStationFunded(catalog, candidate, jointLength);
      if (!railOpenFallback) {
        if (DECISION_LOG && railOpenJoin)
          OpexDecide("RAIL_OPEN_SITE", "phase=skip_fallback reason=cash_or_profit"
              + " src=" + candidate.src + " dst=" + candidate.dst
              + " station=" + candidate.joinStationId);
        return { plansA = null, plansB = null, length = jointLength,
                 slopeRelaxed = 0, reason = OpexRailSiteReason(joinHasA, joinHasB),
                 statsA = statsA, statsB = statsB };
      }
      if (DECISION_LOG && railOpenFallback) {
        OpexDecide("RAIL_OPEN_SITE", "phase=new_station end=" + (joinB ? "B" : "A")
            + " src=" + candidate.src + " dst=" + candidate.dst
            + " station=" + candidate.joinStationId + " cash="
            + OpexAvailableCapital() + " capital=" + candidate.capital);
      } else if (DECISION_LOG) {
        OpexDecide("EB2_FALLBACK", "src=" + candidate.src + " dst=" + candidate.dst
                   + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
                   + " joint_len=" + jointLength);
      }
    }
  }

  for (local length = wanted; length >= floor; length--) {
    local found = OpexRailTryPlatformLength(catalog, candidate, length, statsA, statsB);
    if (found.nA > 0) sawA = true;
    if (found.nB > 0) sawB = true;
    if (found.ok) {
      return { plansA = found.plansA, plansB = found.plansB, length = length,
               slopeRelaxed = 0, reason = "OK", statsA = statsA, statsB = statsB };
    }
  }
  if (!sawA) {
    local plansB = OpexStationPlans(candidate.dst, candidate.src, STATION_SEARCH_RADIUS, floor,
                                    MAX_STATION_PLANS, candidate.cargo, catalog.railCoverage,
                                    candidate.kind == "pax", statsB);
    if (plansB.len() > 0) sawB = true;
  }
  return { plansA = null, plansB = null, length = 0, slopeRelaxed = 0,
           reason = OpexRailSiteReason(sawA, sawB), statsA = statsA, statsB = statsB };
}

/* V129 : cumule les opcodes de la phase de recherche A* sur le candidat (lu par RAIL_ATTEMPT). */
function OpexAddRailSearchOps(candidate, ops)
{
  if ("searchOps" in candidate) candidate.searchOps += ops;
  else candidate.searchOps <- ops;
}

/* V294c : poids heuristique A* rail unifie a toutes les distances (AAA : 200), fige le 18/11.
 * Les poids V91/V172 selon la distance ne sont plus lus. */
function OpexRailAstarWeight(dist = null)
{
  return RAIL_PATH_WEIGHT_PCT;
}

/* V294j : cache carte montagneuse (>= 30 de hauteur max sur 100 tuiles sonder, aligne sur AAA main.nut:3625). */
::OpexMountainousMapCache <- null;

function OpexIsMountainousMap()
{
  if (::OpexMountainousMapCache != null) return ::OpexMountainousMapCache;
  local mapSize = AIMap.GetMapSize();
  local maxH = 0;
  for (local i = 0; i < 100; ++i) {
    local tile = AIBase.RandRange(mapSize);
    local h = AITile.GetMaxHeight(tile);
    if (h > maxH) maxH = h;
  }
  ::OpexMountainousMapCache = (maxH >= 30);
  return ::OpexMountainousMapCache;
}

function OpexTrainSlopeSteepness()
{
  if (AIGameSettings.IsValid("vehicle.train_slope_steepness")) {
    return AIGameSettings.GetValue("vehicle.train_slope_steepness");
  }
  if (AIGameSettings.IsValid("train_slope_steepness")) {
    return AIGameSettings.GetValue("train_slope_steepness");
  }
  return 3;
}

/* V294j : adaptation des couts de pente et virage si la locomotive est trop faible.
 * Si la locomotive n'est pas connue a la creation (engine == null), rien n'est applique. */
function OpexRailApplySlopeEngineCosts(pathfinder, engine)
{
  if (engine == null) return;
  if (!AIEngine.IsValidEngine(engine)) return;

  local slope = OpexTrainSlopeSteepness();
  local te = AIEngine.GetMaxTractiveEffort(engine);
  local isWeak = false;
  if (te < slope * 50) {
    isWeak = true;
  } else if (OpexIsMountainousMap() && AIEngine.GetPower(engine) < slope * 600) {
    isWeak = true;
  }

  if (isWeak) {
    pathfinder.cost.slope = 1500;
    pathfinder.cost.turn = 100;
  }
}

/* V294j : locomotive d'un candidat ou d'une ligne (entree de catalogue {id=...} ou identifiant
 * brut), null si inconnue. */
function OpexRailEngineOf(obj)
{
  if (obj == null || !("loco" in obj) || obj.loco == null) return null;
  if (typeof(obj.loco) == "table") return ("id" in obj.loco) ? obj.loco.id : null;
  if (typeof(obj.loco) == "integer") return obj.loco;
  return null;
}

/* V294a/d/j : options de l'A* rail, appliquees a la creation du pathfinder et a chaque
 * segment de la recherche segmentee (adoptees le 21/10, figees le 18/11). */
function OpexRailApplyPathfinderCosts(pathfinder, engine)
{
  pathfinder.cost.max_bridge_length = RAIL_MAX_BRIDGE_TUNNEL_LEN;
  pathfinder.cost.max_tunnel_length = RAIL_MAX_BRIDGE_TUNNEL_LEN;
  /* Table d'AAAHogEx (pathfinder.nut:102-185) ; surcouts des ouvrages au-dela de 7 et 11 tuiles. */
  pathfinder.cost.diagonal_tile = 67;
  pathfinder.cost.bridge_per_tile = 100;
  pathfinder.cost.tunnel_per_tile = 0;
  pathfinder.cost.level_crossing = 900;
  pathfinder.cost.bridge_per_tile_ex = 200;
  pathfinder.cost.bridge_per_tile_ex2 = 400;
  pathfinder.cost.tunnel_per_tile_ex = 200;
  pathfinder.cost.tunnel_per_tile_ex2 = 300;
  if (engine != null) OpexRailApplySlopeEngineCosts(pathfinder, engine);
}

/* Cree le pathfinder. L'objet doit survivre entre les tours (stocke sur this._railSearch) :
 * FindPath(PATH_CHUNK) reprend exactement ou il s'etait arrete. Ne pas recreer a chaque tranche. */
function OpexCreateRailPathfinder(plansA, plansB, ignoredTiles = null, weight = null, outwardSide = null, guideTiles = null, engine = null)
{
  local sources = [];
  local goals = [];
  /* Convention [lead, station_exit] aux deux bouts : node[0] est le vrai depart, node[1] le
   * predecesseur virtuel ; a l'arrivee la bibliotheque ajoute goal[1] apres goal[0]. */
  foreach (plan in plansA) {
    if (("approach" in plan) && plan.approach != null)
      sources.push([plan.lead, plan.station_exit, plan.approach]);
    else sources.push([plan.lead, plan.station_exit]);
  }
  foreach (plan in plansB) goals.push([plan.lead, plan.station_exit]);
  if (sources.len() == 0 || goals.len() == 0) return null;
  if (weight == null) {
    local dist = 0;
    if (plansA.len() > 0 && plansB.len() > 0) {
      dist = AIMap.DistanceManhattan(plansA[0].lead, plansB[0].lead);
    }
    weight = OpexRailAstarWeight(dist);
  }
  /* PUB-05b : A* rail neuf (rail_path/rail_path.nut). outwardSide n'a plus d'effet : aucun
   * appelant ne le renseigne depuis le retrait de V197 ; le parametre reste pour la signature. */
  local pathfinder;
  pathfinder = OpexNewRailPathfinder();
  pathfinder.cost.max_cost = PATHFINDER_MAX_COST;
  if (weight != null) {
    pathfinder.cost.astar_weight_pct = weight;
  }
  OpexRailApplyPathfinderCosts(pathfinder, engine);
  if (guideTiles != null) pathfinder.SetGuide(guideTiles);
  pathfinder.InitializePath(sources, goals, ignoredTiles == null ? [] : ignoredTiles);
  return pathfinder;
}

/* REPAIR-ASTAR : le premier A* multi-source a deja vu tous les quais. Un autre
 * sens identique (V307) ou une hausse de son plafond n'est pas une alternative.
 * Choisir une seule paire dont l'approche physique est differente de la premiere
 * interface, proche du trajet le plus direct ; le depart directionnel change,
 * et le nouvel A* ne disperse plus ses opcodes sur tous les quais.
 * Aucun site fictif : tous les plans viennent du prefiltre BuildRailStation. */
/* V294f : sonde inverse bornee a iterationCap iterations (sources = plansB, buts = plansA).
 * Si un chemin est trouve, il est retourne inverse au format attendu par la pose. */
function OpexRailProbeReverseEndpoint(plansA, plansB, clearanceTiles, searchWeight, candidate, iterationCap)
{
  local engine = OpexRailEngineOf(candidate);
  local revPf = OpexCreateRailPathfinder(plansB, plansA, clearanceTiles, searchWeight, null, null, engine);
  /* Relu a l'envers, un ouvrage partant d'un lead source deviendrait un saut d'arrivee
   * (end_jump, OpexRailPathGeometryIssue) : aucun ouvrage depuis les leads de plansB. */
  if (revPf != null) revPf._sourceStructs = false;
  if (revPf == null) {
    if (DECISION_LOG) {
      local manh = (candidate != null && ("distance" in candidate)) ? candidate.distance :
                   (plansA.len() > 0 && plansB.len() > 0 ? AIMap.DistanceManhattan(plansA[0].lead, plansB[0].lead) : 0);
      OpexDecide("V294F_PROBE", "ok=0 iters=0 manh=" + manh + " end=none restarts=0");
    }
    return null;
  }
  local revRes = revPf.FindPath(iterationCap);
  local iters = revPf.LastConsumed();
  /* Relance de l'A* (piece refusee sur sol plat, rail_path.nut point 6) : FindPath s'arrete
   * avant le plafond sans resultat ; le reste du plafond poursuit la recherche relancee. */
  while (revRes == false && iters < iterationCap) {
    revRes = revPf.FindPath(iterationCap - iters);
    local used = revPf.LastConsumed();
    if (used == 0) break;
    iters += used;
  }
  local ok = (revRes != null && revRes != false);
  if (DECISION_LOG) {
    local manh = (candidate != null && ("distance" in candidate)) ? candidate.distance :
                 (plansA.len() > 0 && plansB.len() > 0 ? AIMap.DistanceManhattan(plansA[0].lead, plansB[0].lead) : 0);
    /* end : found = chemin rendu ; empty = file videe (FindPath rend null : tout l'atteignable
     * sous max_cost ferme sans sortie de quai retiree) ; cap = plafond atteint (FindPath rend
     * false) ; stop = relance qui n'a plus rien consomme avant le plafond. restarts = relances
     * sur piece refusee (rail_path.nut point 6). */
    local endMode = ok ? "found" : (revRes == null ? "empty" : (iters >= iterationCap ? "cap" : "stop"));
    OpexDecide("V294F_PROBE", "ok=" + (ok ? 1 : 0) + " iters=" + iters + " manh=" + manh
        + " end=" + endMode + " restarts=" + revPf._restarts);
  }
  if (!ok) return null;
  local revTiles = OpexPathTiles(revRes);
  revTiles.reverse();
  return {
    path = revRes,
    tiles = revTiles,
    structures = [],
    iterations = iters,
    stop = "OK",
    done = true,
    segments = 1,
    backtracks = 0,
    localChoices = 0,
  };
}

/* Une tranche d'A*. `spent` est le cumul DEJA consomme (denominateur du classement : mesurer,
 * pas estimer, et surtout pas remettre a zero d'une tranche a l'autre). `sliceIters` borne
 * CETTE tranche ; passer iterationBudget reconstitue la boucle bloquante historique.
 * L'appelant fournit deadlineTick (OPEX_TICK_NEVER pour laisser les budgets d'iterations
 * et de tranche borner seuls la boucle). */
function OpexAdvanceRailPathfinder(pathfinder, spent, iterationBudget, deadlineTick, sliceIters)
{
  local path = false;
  local sliceSpent = 0;
  /* Aucun Sleep entre les chunks : AAAHogEx ne dort pas non plus (V236 a retire
   * pathfinder_sleep_ticks, toujours a 0). */
  while (path == false && spent < iterationBudget && sliceSpent < sliceIters
         && AIController.GetTick() < deadlineTick) {
    path = pathfinder.FindPath(PATH_CHUNK);
    /* Iterations reellement consommees : moins que PATH_CHUNK quand le chemin est trouve. */
    local used = pathfinder.LastConsumed();
    spent += used;
    sliceSpent += used;
    if (used == 0) break;
  }

  /* Codes courts : un nom de panneau accepte au plus 31 caracteres et echoue SILENCIEUSEMENT
   * au-dela (verifie sur TrainLineAI). ABND = budget d'iterations epuise, c'est-a-dire l'arret
   * optimal qui a joue ; DEAD = fenetre de temps epuisee ; NOPA = file vide, aucun chemin.
   * CONT = tranche epuisee, la recherche n'est pas finie -- ne jamais rapporter ce code au
   * classement, seulement reprendre au tour suivant. */
  local stop = "OK";
  local done = true;
  if (path == false) {
    /* Meme priorite que l'historique : DEAD gagne si les deux bornes sont franchies. */
    if (AIController.GetTick() >= deadlineTick) stop = "DEAD";
    else if (spent >= iterationBudget) stop = "ABND";
    else { stop = "CONT"; done = false; }
  } else if (path == null) {
    stop = "NOPA";
  }
  return { path = path, iterations = spent, stop = stop, done = done };
}

/* Convertit une chaine AyStar en ordre de construction. Copie obligatoire : le segment suivant
 * repart d'un RailPathFinder neuf, et les noeuds du segment precedent meurent avec FindPath. */
function OpexSegmentTiles(node)
{
  local tiles = [];
  while (node != null) {
    tiles.push(node.GetTile());
    node = node.GetParent();
  }
  tiles.reverse();
  local simplified = [];
  foreach (tile in tiles) {
    if (simplified.len() >= 2 && simplified[simplified.len() - 2] == tile) {
      simplified.pop();
    } else if (simplified.len() == 0 || simplified[simplified.len() - 1] != tile) {
      simplified.push(tile);
    }
  }
  return simplified;
}

/* Squirrel 3.0 ne capture pas les locales englobantes. clone() est refuse ; une copie
 * explicite rend les checkpoints de retour arriere independants. */
function OpexCopySegmentTiles(tiles)
{
  local copied = [];
  foreach (tile in tiles) copied.push(tile);
  return copied;
}

/* Une paire de tuiles eloignees peut etre un pont OU l'entree d'un tunnel naturel.
 * GetOtherTunnelEnd au moment de poser a produit TRKFAIL (prototype 4/9 -> 7/9,
 * 2026-09-03). Le kind retenu sous AITestMode doit voyager jusqu'a la construction. */
function OpexCopySegmentStructures(structures)
{
  local copied = [];
  foreach (structure in structures) {
    copied.push({ from = structure.from, to = structure.to, kind = structure.kind,
        length = structure.length });
  }
  return copied;
}

function OpexPlannedStructureKind(structures, fromTile, toTile)
{
  if (structures == null) return null;
  foreach (structure in structures) {
    if (structure.from == fromTile && structure.to == toTile) return structure.kind;
  }
  return null;
}

/* Un nouveau segment a un closed set vide. Sans ce garde, il reentre le prefixe deja
 * planifie et la pose boucle (TRKFAIL). Les deux dernieres cases restent autorisees :
 * elles sont la source directionnelle du segment. */
function OpexCanAppendSegment(prefix, tail)
{
  if (prefix == null) return true;
  local seen = {};
  /* tail[0..1] sont les deux cases directionnelles deja presentes dans prefix ; elles ne sont
   * jamais testees ci-dessous. Toute REAPPARITION ulterieure, y compris sur ces deux cases, est
   * une vraie boucle et doit etre refusee. Ajouter aussi chaque tuile du tail au fur et a mesure
   * ferme les boucles internes d'un segment. */
  for (local i = 0; i < prefix.len(); i++) seen[prefix[i]] <- true;
  for (local i = 2; i < tail.len(); i++) {
    if (tail[i] in seen) return false;
    seen[tail[i]] <- true;
  }
  return true;
}

/* Tuiles interdites au NOUVEAU segment A*. Les deux dernieres cases du prefix sont precisement
 * sa source directionnelle [front, previous] et ne doivent pas etre fermees avant InitializePath.
 * Le garde OpexCanAppendSegment ci-dessus interdit quand meme d'y revenir plus tard dans le tail.
 * Fusionner plutot que remplacer les ignoredTiles du caller conserve les autres contraintes. */
function OpexSegmentIgnoredTiles(state)
{
  local merged = [];
  local seen = {};
  if (state.ignoredTiles != null) {
    foreach (tile in state.ignoredTiles) {
      if (tile in seen) continue;
      seen[tile] <- true;
      merged.push(tile);
    }
  }
  if (state.prefix != null) {
    local limit = state.prefix.len() - 2;
    if (limit < 0) limit = 0;
    for (local i = 0; i < limit; i++) {
      local tile = state.prefix[i];
      if (tile in seen) continue;
      seen[tile] <- true;
      merged.push(tile);
    }
  }
  return merged;
}

function OpexSegmentPrefixContains(prefix, tile)
{
  if (prefix == null) return false;
  foreach (known in prefix) {
    if (known == tile) return true;
  }
  return false;
}

/* Source du segment suivant : [front, previous] et, pour la direction seulement, les deux cases
 * d'avant (OpexRailPath ne les rend pas). Sans elles, un segment coupe juste apres un virage
 * repartait comme d'une ligne droite : virage a 90 degres possible a la couture, coude serre
 * ignore (revue PUB-05b, D4). Un saut d'ouvrage parmi ces cases rend la direction droite. */
function OpexSegmentSource(prefix)
{
  local n = prefix.len();
  local source = [prefix[n - 1], prefix[n - 2]];
  if (n >= 3) {
    source.push(prefix[n - 3]);
    source.push(true);
    source.push(n >= 4 ? prefix[n - 4] : null);
  }
  return source;
}

/* Meilleurs noeuds ouverts distincts, sans retrait : l'A* les lit dans sa file native
 * (OpexRailPath.FrontierAlternatives), un par (tuile, pas d'entree). */
function OpexFrontierAlternatives(pathfinder, maxAlternatives)
{
  return pathfinder.FrontierAlternatives(maxAlternatives);
}

/* Centre des station_exit de plansB : OpexAI a plusieurs buts, pas un centre-ville. */
function OpexDestinationCenter(plansB)
{
  local sumX = 0;
  local sumY = 0;
  local n = 0;
  foreach (plan in plansB) {
    sumX += AIMap.GetTileX(plan.station_exit);
    sumY += AIMap.GetTileY(plan.station_exit);
    n++;
  }
  if (n <= 0) return 0;
  return AIMap.GetTileIndex(sumX / n, sumY / n);
}

/* Ponts 3-20 et tunnels, sous AITestMode, UNIQUEMENT si le rail ne peut pas
 * continuer dans l'axe. Sonder 18 ponts a chaque coupure sans obstacle epuisait
 * la fenetre et mourait sans exception (piege 1 du prototype). */
function OpexLocalStructureChoices(front, previous, destinationCenter, state)
{
  local choices = [];
  local distance = AIMap.DistanceManhattan(front, previous);
  if (distance <= 0) return choices;
  local step = (front - previous) / distance;
  local before = AIMap.DistanceManhattan(front, destinationCenter);
  local next = front + step;
  if (!AIMap.IsValidTile(next)) return choices;

  local canContinue = false;
  {
    local testMode = AITestMode();
    canContinue = AIRail.BuildRail(previous, front, next);
  }
  if (canContinue) return choices;

  for (local length = SEGMENTED_BRIDGE_MIN_LEN; length <= SEGMENTED_BRIDGE_MAX_LEN; length++) {
    local target = front + (length - 1) * step;
    if (!AIMap.IsValidTile(target) || AIMap.DistanceManhattan(target, destinationCenter) >= before) {
      continue;
    }
    local bridges = AIBridgeList_Length(length);
    if (bridges.IsEmpty()) continue;
    OpexBridgeSortBySpeed(bridges);
    local usable = false;
    {
      local testMode = AITestMode();
      usable = AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), front, target);
    }
    if (usable) {
      choices.push({ to = target, kind = "bridge", length = length });
      state.bridgeTests++;
    }
  }

  local tunnelEnd = AITunnel.GetOtherTunnelEnd(front);
  if (AIMap.IsValidTile(tunnelEnd)) {
    local tunnelDistance = AIMap.DistanceManhattan(front, tunnelEnd);
    if (tunnelDistance >= 2 && tunnelDistance + 1 <= SEGMENTED_BRIDGE_MAX_LEN &&
        (tunnelEnd - front) / tunnelDistance == step &&
        AIMap.DistanceManhattan(tunnelEnd, destinationCenter) < before) {
      local usable = false;
      {
        local testMode = AITestMode();
        usable = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, front);
      }
      if (usable) {
        choices.push({ to = tunnelEnd, kind = "tunnel", length = tunnelDistance + 1 });
        state.tunnelTests++;
      }
    }
  }
  return choices;
}

function OpexSegmentedResult(state, path, stop, done)
{
  local tiles = null;
  local structures = null;
  if (stop == "OK") {
    tiles = state.prefix;
    structures = state.structures;
  }
  return {
    path = path,
    tiles = tiles,
    structures = structures,
    iterations = state.iterations,
    stop = stop,
    done = done,
    segments = state.segments,
    backtracks = state.backtracks,
    localChoices = state.localChoices,
  };
}

/* V294c : le but A* est goal[0] (lead), goal[1] etant le voisin de gare
 * ajoute une fois le but atteint. Plusieurs quais B sont possibles. */
function OpexRailMinDistToGoals(state, tile)
{
  local nearest = null;
  foreach (goal in state.goals) {
    local dist = AIMap.DistanceManhattan(tile, goal[0]);
    if (nearest == null || dist < nearest) nearest = dist;
  }
  return nearest == null ? 0 : nearest;
}

function OpexRailMinDistToSources(state)
{
  local nearest = null;
  foreach (source in state.activeSources) {
    local dist = OpexRailMinDistToGoals(state, source[0]);
    if (nearest == null || dist < nearest) nearest = dist;
  }
  return nearest == null ? 0 : nearest;
}

/* Test de stagnation V294c, seul lieu du seuil : le segment qui vient d'etre coupe a
 * rapproche du but de moins de 10 % de la distance au depart du segment (lastDist).
 * Partage par le changement de poids et par rail_stall_stop. Source historique :
 * V294c adopte avec sa porte B du 21/10, rappelee en revue du 07/12, etape 22 P3-7. */
function OpexRailIsSearchStalled(lastDist, remaining)
{
  local progress = lastDist - remaining;
  return progress * 10 < lastDist;
}

/* 0 = poids N, 1 = poids V172 historique, 2 = A* standard a 100 %.
 * Toute progression >= 10 % de la distance au depart du segment remet N. */
function OpexRailSelectSearchWeightMode(state, stalled, remaining)
{
  if (stalled) {
    if (state.searchWeightTier < 2) state.searchWeightTier++;
  } else {
    state.searchWeightTier = 0;
  }
  local nextWeight = RAIL_PATH_ADAPT_WEIGHT_PCT;
  if (state.searchWeightTier == 1) nextWeight = state.weight;
  else if (state.searchWeightTier == 2) nextWeight = 100;
  if (nextWeight != state.currentSearchWeight) {
    state.searchWeightChanges++;
    if (nextWeight < state.lowestSearchWeight) state.lowestSearchWeight = nextWeight;
    if (DECISION_LOG) {
      OpexDecide("V294C", "event=weight from=" + state.currentSearchWeight + " to=" + nextWeight
          + " seg=" + state.segments + " remaining=" + remaining);
    }
  }
  state.currentSearchWeight = nextWeight;
}

/* NOPA local : une derniere exploration plus large n'est possible que tant
 * qu'il reste du budget et un niveau de repli. Ne jamais remettre les compteurs
 * d'iterations a zero. */
function OpexRailRetrySearchIfStalled(state, deadlineTick)
{
  if (state.searchWeightTier >= 2 || state.iterations >= state.iterationBudget ||
      state.iterations >= state.timeSafe || AIController.GetTick() >= deadlineTick) return false;
  /* Un palier de meme poids rejouerait exactement la meme recherche : passer au suivant. */
  local before = state.currentSearchWeight;
  local remaining = OpexRailMinDistToSources(state);
  while (state.searchWeightTier < 2 && state.currentSearchWeight == before) OpexRailSelectSearchWeightMode(state, true, remaining);
  if (state.currentSearchWeight == before) return false;
  state.pathfinder = null;
  state.segmentPath = false;
  state.segmentUsed = 0;
  return true;
}

function OpexTrySegmentedBacktrack(state)
{
  if (state.alternatives.len() > 0 && state.backtracks < SEGMENTED_MAX_BACKTRACKS) {
    local alternative = state.alternatives.pop();
    /* Chaque push construit ses propres tableaux. Le pop en transfere la propriete. */
    state.prefix = alternative.prefix;
    state.structures = alternative.structures;
    state.activeSources = alternative.sources;
    OpexRailSelectSearchWeightMode(state, true, OpexRailMinDistToSources(state));
    state.backtracks++;
    state.nextSegmentLimit = SEGMENTED_RECOVERY_ITERS;
    state.pathfinder = null;
    state.segmentPath = false;
    state.segmentUsed = 0;
    return true;
  }
  return false;
}

/* Cree l'etat d'une recherche segmentee. Table passee en parametre : Squirrel ici
 * ne capture pas les locales englobantes (piege 6). pathfinder reste null jusqu'au
 * premier segment : le closed set ne survit jamais d'un segment a l'autre. */
function OpexCreateSegmentedSearch(plansA, plansB, iterationBudget, ignoredTiles = null, weight = null, outwardSide = null, guideTiles = null, engine = null)
{
  local sources = [];
  local goals = [];
  foreach (plan in plansA) {
    if (("approach" in plan) && plan.approach != null)
      sources.push([plan.lead, plan.station_exit, plan.approach]);
    else sources.push([plan.lead, plan.station_exit]);
  }
  foreach (plan in plansB) goals.push([plan.lead, plan.station_exit]);
  if (sources.len() == 0 || goals.len() == 0) return null;

  /* timeSafe = min(50 000, budget). Les tentatives ordinaires a 2k-5k restent
   * bornees par iterationBudget ; le plafond historique couvre aussi les autres appels. */
  local timeSafe = SEGMENTED_TIME_SAFE_ITERS;
  if (iterationBudget < timeSafe) timeSafe = iterationBudget;

  if (weight == null) {
    local dist = 0;
    if (plansA.len() > 0 && plansB.len() > 0) {
      dist = AIMap.DistanceManhattan(plansA[0].lead, plansB[0].lead);
    }
    weight = OpexRailAstarWeight(dist);
  }

  local state = {
    activeSources = sources,
    goals = goals,
    ignoredTiles = ignoredTiles == null ? [] : ignoredTiles,
    destinationCenter = OpexDestinationCenter(plansB),
    prefix = null,
    structures = [],
    alternatives = [],
    nextSegmentLimit = SEGMENTED_SEGMENT_ITERS,
    currentSegmentLimit = SEGMENTED_SEGMENT_ITERS,
    pathfinder = null,
    segmentPath = false,
    segmentUsed = 0,
    iterations = 0,
    iterationBudget = iterationBudget,
    timeSafe = timeSafe,
    segments = 0,
    backtracks = 0,
    localChoices = 0,
    bridgeTests = 0,
    tunnelTests = 0,
    weight = weight,
    bridgeLen = RAIL_MAX_BRIDGE_TUNNEL_LEN,
    outwardSide = outwardSide,
    guideTiles = guideTiles,
    engine = engine,
  };
  state.currentSearchWeight <- RAIL_PATH_ADAPT_WEIGHT_PCT;
  state.searchWeightTier <- 0;
  /* RAIL_ABND_PROBE : une table pour tous les segments et retours arriere. */
  state.abndProbe <- DECISION_LOG ? OpexRailAbndProbeNew(sources, goals) : null;
  if (state.abndProbe != null) {
    /* Quai joint : le plan porte la station existante (stationId, OpexRailStationPlans). */
    state.abndProbe.joinA = 0;
    foreach (plan in plansA) if ("stationId" in plan) { state.abndProbe.joinA = 1; break; }
    state.abndProbe.joinB = 0;
    foreach (plan in plansB) if ("stationId" in plan) { state.abndProbe.joinB = 1; break; }
    /* RAIL-JOURNAL : sorties des deux cotes (lead et station_exit de chaque plan), pour la
     * distance de la meilleure tuile au depart et a l'arrivee (OpexRailSearchBestFields). */
    state.abndProbe.endsA <- [];
    foreach (src in sources) { state.abndProbe.endsA.push(src[0]); state.abndProbe.endsA.push(src[1]); }
    state.abndProbe.endsB <- [];
    foreach (goal in goals) { state.abndProbe.endsB.push(goal[0]); state.abndProbe.endsB.push(goal[1]); }
  }
  state.segmentStartDistance <- OpexRailMinDistToSources(state);
  state.lowestSearchWeight <- RAIL_PATH_ADAPT_WEIGHT_PCT;
  state.searchWeightChanges <- 0;
  if (DECISION_LOG && state.currentSearchWeight != state.weight) {
    OpexDecide("V294C", "event=weight from=" + state.weight + " to=" + state.currentSearchWeight
        + " seg=0 remaining=" + state.segmentStartDistance);
  }
  return state;
}

/* Une tranche de recherche segmentee. `state.iterations` est le denominateur du
 * classement : uniquement les vrais FindPath(1), cumules sur TOUS les segments et
 * TOUS les retours arriere, jamais remis a zero (piege 4).
 *
 * Slice : si FindPath s'arrete parce que sliceIters est epuise ALORS que le
 * segment court encore et que budget/deadline restent, CONT + garder le meme
 * pathfinder, SANS traiter la frontiere. Un segment fini (null ou 2000) est
 * traite comme le prototype, meme en mode reprenable. */
function OpexAdvanceSegmentedSearch(state, sliceIters, deadlineTick)
{
  local sliceSpent = 0;

  while (state.iterations < state.iterationBudget &&
         state.iterations < state.timeSafe &&
         AIController.GetTick() < deadlineTick &&
         sliceSpent < sliceIters) {
    if (state.pathfinder == null) {
      state.segments++;
      state.currentSegmentLimit = state.nextSegmentLimit;
      state.nextSegmentLimit = SEGMENTED_SEGMENT_ITERS;
      state.segmentStartDistance = OpexRailMinDistToSources(state);
      local pathfinder;
      pathfinder = OpexNewRailPathfinder();
      /* Table de cout inchangee : seulement max_cost, comme l'A* classique. */
      pathfinder.cost.max_cost = PATHFINDER_MAX_COST;
      pathfinder.cost.astar_weight_pct = state.currentSearchWeight;
      OpexRailApplyPathfinderCosts(pathfinder, ("engine" in state) ? state.engine : null);
      if (("guideTiles" in state) && state.guideTiles != null) pathfinder.SetGuide(state.guideTiles);
      if (("abndProbe" in state) && state.abndProbe != null) pathfinder._dbg = state.abndProbe;
      /* V214 : le coude serre ramene a 100 sous 40 tuiles se juge sur le trajet complet, pas sur
       * les sources intermediaires d'un segment. */
      if (RAIL_PATH_TIGHT_TURN_COST > 0 && ("_fullRouteDistance" in pathfinder)) {
        if (!("fullRouteDistance" in state)) state.fullRouteDistance <- OpexRailRouteSpanDistance(state.activeSources, state.goals);
        pathfinder._fullRouteDistance = state.fullRouteDistance;
      }
      local ignored = OpexSegmentIgnoredTiles(state);
      pathfinder.InitializePath(state.activeSources, state.goals, ignored);
      state.pathfinder = pathfinder;
      state.segmentPath = false;
      state.segmentUsed = 0;
    }

    {
      /* FindPath(n) groupe. n est borne par TOUTES les limites de la boucle (segment, budget,
       * timeSafe, tranche) et le nombre d'iterations reellement consommees est relu
       * (LastConsumed) : memes totaux et meme point d'arret qu'iteration par iteration. Seule
       * l'echeance au tick, relue entre deux groupes, peut depasser de n-1 iterations au plus. */
      while (state.segmentPath == false &&
             state.segmentUsed < state.currentSegmentLimit &&
             state.iterations < state.iterationBudget &&
             state.iterations < state.timeSafe &&
             AIController.GetTick() < deadlineTick &&
             sliceSpent < sliceIters) {
        local n = RAIL_PATH_BATCH_ITERS;
        if (state.currentSegmentLimit - state.segmentUsed < n) n = state.currentSegmentLimit - state.segmentUsed;
        if (state.iterationBudget - state.iterations < n) n = state.iterationBudget - state.iterations;
        if (state.timeSafe - state.iterations < n) n = state.timeSafe - state.iterations;
        if (sliceIters - sliceSpent < n) n = sliceIters - sliceSpent;
        state.segmentPath = state.pathfinder.FindPath(n);
        local used = state.pathfinder.LastConsumed();
        state.segmentUsed += used;
        state.iterations += used;
        sliceSpent += used;
        if (used == 0) break;
      }
    }

    local path = state.segmentPath;
    if (path != false && path != null) {
      local tail = OpexSegmentTiles(path);
      /* Le dernier segment etait le seul a echapper au garde anti-reentree applique aux coupures
       * intermediaires. Il pouvait donc revenir sur une tuile du prefixe, passer le devis en
       * AITestMode (les poses simulees ne persistent pas), puis casser la pose reelle quand la
       * meme tuile etait rencontree une seconde fois. Meme contrat que les segments intermediaires :
       * tenter d'abord un checkpoint de backtrack, sinon aucun chemin valide pour ce search. */
      if (state.prefix != null && !OpexCanAppendSegment(state.prefix, tail)) {
        state.pathfinder = null;
        state.segmentPath = false;
        if (OpexTrySegmentedBacktrack(state)) continue;
        if (OpexRailRetrySearchIfStalled(state, deadlineTick)) continue;
        return OpexSegmentedResult(state, null, "NOPA", true);
      }
      if (state.prefix == null) state.prefix = tail;
      else for (local i = SEGMENTED_OVERLAP; i < tail.len(); i++) state.prefix.push(tail[i]);
      state.pathfinder = null;
      return OpexSegmentedResult(state, path, "OK", true);
    }

    if (path == null) {
      state.pathfinder = null;
      if (OpexTrySegmentedBacktrack(state)) continue;
      /* V294c : pas de reprise a poids plus bas ici. Le tas s'est vide : tout ce qui est
       * atteignable sous max_cost a ete ferme, et max_cost elague sur g (v129.nut:649), pas sur
       * f ; le poids ne change que l'ordre d'exploration, la reprise repaierait la recherche. */
      return OpexSegmentedResult(state, null, "NOPA", true);
    }

    /* path == false : le segment n'a pas abouti. */
    if (state.segmentUsed < state.currentSegmentLimit) {
      /* Segment encore en cours : slice, budget ou deadline. */
      if (state.iterations < state.iterationBudget &&
          state.iterations < state.timeSafe &&
          AIController.GetTick() < deadlineTick) {
        return OpexSegmentedResult(state, false, "CONT", false);
      }
      if (AIController.GetTick() >= deadlineTick) {
        return OpexSegmentedResult(state, false, "DEAD", true);
      }
      return OpexSegmentedResult(state, false, "ABND", true);
    }

    /* Coupure a 2000 (ou 10000 en reprise). Empiler 3 alternatives a CHAQUE
     * coupure, pas seulement aux obstacles : sinon la pile reste vide et
     * backtracks=0 / local_choices=0 (piege 3, echec initial du prototype). */
    /* OpexRailPath filtre deja sources, sorties d'ouvrage, boucles et pieces refusees : une
     * alternative de marge suffit, chaque chaine rendue est materialisee (opcodes). */
    local frontier = OpexFrontierAlternatives(state.pathfinder, SEGMENTED_FRONTIER_WIDTH + 1);
    state.pathfinder = null;
    local usable = [];
    foreach (node in frontier) {
      local candidateTail = OpexSegmentTiles(node);
      if (candidateTail.len() <= SEGMENTED_OVERLAP || !OpexCanAppendSegment(state.prefix, candidateTail)) continue;
      usable.push({ tail = candidateTail });
      if (usable.len() >= SEGMENTED_FRONTIER_WIDTH) break;
    }
    if (DECISION_LOG && ("abndProbe" in state) && state.abndProbe != null) state.abndProbe.cuts++;
    if (DECISION_LOG && usable.len() == 0) {
      /* Coupure sans suite utilisable : pas de queue, donc pas de distance restante. */
      OpexDecide("V294C", "event=cut seg=" + state.segments + " usable=0 remaining=-1 last="
          + state.segmentStartDistance + " iters=" + state.iterations);
    }
    if (usable.len() == 0) {
      if (OpexTrySegmentedBacktrack(state)) continue;
      if (OpexRailRetrySearchIfStalled(state, deadlineTick)) continue;
      return OpexSegmentedResult(state, null, "NOPA", true);
    }

    local tail = usable[0].tail;
    local remaining = OpexRailMinDistToGoals(state, tail[tail.len() - 1]);
    if (DECISION_LOG) {
      OpexRailBillCut(state, frontier);
      /* RAIL_PATH out=CUT (rail_path.nut) ignore la distance au but : elle n'est connue qu'ici. */
      OpexDecide("V294C", "event=cut seg=" + state.segments + " usable=" + usable.len()
          + " remaining=" + remaining + " last=" + state.segmentStartDistance + " iters=" + state.iterations);
    }
    local stalled = OpexRailIsSearchStalled(state.segmentStartDistance, remaining);
    /* rail_stall_stop : ce test n'a lieu qu'a une coupure, donc apres au moins une coupure.
     * La recherche rend ABND (meme motif que le budget epuise) au lieu de baisser le poids ;
     * le pathfinder est deja libere et aucune alternative n'est empilee. */
    if (stalled) {
      if (DECISION_LOG) {
        OpexDecide("RAIL_STALL_STOP", "seg=" + state.segments + " remaining=" + remaining
            + " last=" + state.segmentStartDistance + " iters=" + state.iterations
            + " budget=" + state.iterationBudget + " weight=" + state.currentSearchWeight);
      }
      return OpexSegmentedResult(state, false, "ABND", true);
    }
    OpexRailSelectSearchWeightMode(state, stalled, remaining);
    /* Moins bon -> meilleur : Pop() essaie le deuxieme noeud tout de suite. */
    for (local i = usable.len() - 1; i >= 1; i--) {
      local alternativeTail = usable[i].tail;
      local alternativePrefix = state.prefix == null ? OpexCopySegmentTiles(alternativeTail) :
          OpexCopySegmentTiles(state.prefix);
      if (state.prefix != null) {
        for (local j = SEGMENTED_OVERLAP; j < alternativeTail.len(); j++) alternativePrefix.push(alternativeTail[j]);
      }
      if (alternativePrefix.len() < SEGMENTED_OVERLAP) continue;
      state.alternatives.push({ prefix = alternativePrefix,
          structures = OpexCopySegmentStructures(state.structures),
          sources = [OpexSegmentSource(alternativePrefix)] });
    }

    if (state.prefix == null) state.prefix = tail;
    else for (local i = SEGMENTED_OVERLAP; i < tail.len(); i++) state.prefix.push(tail[i]);

    local front = state.prefix[state.prefix.len() - 1];
    local previous = state.prefix[state.prefix.len() - 2];
    local choices = OpexLocalStructureChoices(front, previous, state.destinationCenter, state);
    local nonLoopChoices = [];
    /* L'arrivee de l'ouvrage devient la source du segment suivant, que l'A* exempte de la liste
     * interdite : l'ecarter ici. Le survol d'une case interdite reste permis. */
    foreach (choice in choices) {
      if (!OpexSegmentPrefixContains(state.prefix, choice.to)
          && !OpexSegmentPrefixContains(state.ignoredTiles, choice.to)) nonLoopChoices.push(choice);
    }
    if (nonLoopChoices.len() > 0) {
      for (local i = nonLoopChoices.len() - 1; i >= 1; i--) {
        local alternativePrefix = OpexCopySegmentTiles(state.prefix);
        alternativePrefix.push(nonLoopChoices[i].to);
        local alternativeStructures = OpexCopySegmentStructures(state.structures);
        alternativeStructures.push({ from = front, to = nonLoopChoices[i].to,
            kind = nonLoopChoices[i].kind, length = nonLoopChoices[i].length });
        state.alternatives.push({ prefix = alternativePrefix, structures = alternativeStructures,
            sources = [[nonLoopChoices[i].to, front]] });
      }
      state.prefix.push(nonLoopChoices[0].to);
      state.structures.push({ from = front, to = nonLoopChoices[0].to,
          kind = nonLoopChoices[0].kind, length = nonLoopChoices[0].length });
      state.activeSources = [[nonLoopChoices[0].to, front]];
      state.localChoices++;
    } else {
      state.activeSources = [OpexSegmentSource(state.prefix)];
    }
  }

  if (AIController.GetTick() >= deadlineTick) {
    return OpexSegmentedResult(state, false, "DEAD", true);
  }
  if (state.iterations >= state.timeSafe || state.iterations >= state.iterationBudget) {
    return OpexSegmentedResult(state, false, "ABND", true);
  }
  return OpexSegmentedResult(state, false, "CONT", false);
}

/* Recherche de chemin sous budget d'iterations. Rend une table avec le chemin brut et le compte
 * d'iterations reellement consommees -- ce compte est le DENOMINATEUR du classement, il doit etre
 * mesure, pas estime.
 *
 * Recherche segmentee executee d'un bloc jusqu'au chemin ou a une borne d'arret.
 * OpexAI::_continueRailSearch utilise le meme etat segmente par tranches de l'ordonnanceur.
 * Les anciens reglages rail_search_resumable et rail_segmented_search sont retires. */
function OpexSearchPath(plansA, plansB, iterationBudget, deadlineTick, ignoredTiles = null, weight = null, outwardSide = null, guideTiles = null)
{
  local res;
  {
    local state = OpexCreateSegmentedSearch(plansA, plansB, iterationBudget, ignoredTiles, weight, outwardSide, guideTiles);
    if (state == null) {
      if (DECISION_LOG) OpexDecide("RAIL_SEARCH", "type=blocking outcome=NOPA iters=0 budget=" + iterationBudget
          + OpexRailSearchBestFields(null));
      return { path = null, iterations = 0, stop = "NOPA" };
    }
    /* sliceIters = iterationBudget : une seule avancee jusqu'au chemin / ABND / DEAD / NOPA. */
    res = OpexAdvanceSegmentedSearch(state, iterationBudget, deadlineTick);
    if (DECISION_LOG && res.stop == "ABND") OpexRailAbndProbeLog(-1, -1, state);
    if (DECISION_LOG) {
      OpexDecide("RAIL_SEARCH", "type=blocking outcome=" + res.stop + " iters=" + res.iterations + " budget=" + iterationBudget
          + ((res.stop == "NOPA" || res.stop == "ABND") ? OpexRailSearchBestFields(state) : ""));
    }
  }
  return res;
}

/* RAIL_ABND_PROBE : une recherche segmentee finie en ABND (budget d'iterations epuise).
 * manh = Manhattan du premier lead source au lead d'arrivee le plus proche ; best/best_tile
 * = plus petite Manhattan au but d'un noeud developpe ; open = taille de la file du
 * segment courant (AIList.Count, cout constant ; -1 sans segment ouvert) ; weight = poids
 * A* du segment courant. src/dst = -1 hors candidat (recherche bloquante).
 * start/goal = couple (lead source, lead d'arrivee) le plus proche, manh sa Manhattan ;
 * best_iter = iteration cumulee du meilleur point ; cuts / backtracks = coupures et retours
 * arriere ; plans_b = plans d'arrivee ; join_a / join_b = 1 si un plan est un quai joint.
 * Raisons de non-conclusion (OpexRailAbndProbeNew, rail_path.nut) : g_closed, g_loop,
 * g_exp, g_struct, x_trans, x_build, x_cost, x_push, x_pop, x_restart. */
function OpexRailAbndProbeLog(src, dst, segmented)
{
  if (!DECISION_LOG || segmented == null) return;
  local probe = ("abndProbe" in segmented) ? segmented.abndProbe : null;
  if (probe == null) return;
  local pf = segmented.pathfinder;
  local open = (pf != null && pf._open != null) ? pf._open.Count() : -1;
  local weight = (pf != null) ? pf.cost.astar_weight_pct : segmented.currentSearchWeight;
  OpexDecide("RAIL_ABND_PROBE", "src=" + src + " dst=" + dst + " start=" + probe.start
      + " goal=" + probe.goal + " manh=" + probe.manh + " best=" + probe.near
      + " best_tile=" + probe.tile + " open=" + open + " weight=" + weight
      + " iters=" + segmented.iterations + " budget=" + segmented.iterationBudget
      + " best_iter=" + probe.nearIter + " cuts=" + probe.cuts + " backtracks=" + segmented.backtracks
      + " plans_b=" + probe.plansB + " join_a=" + probe.joinA + " join_b=" + probe.joinB
      + " g_closed=" + probe.gClosed + " g_loop=" + probe.gLoop + " g_exp=" + probe.gExp
      + " g_struct=" + probe.gStruct + " x_trans=" + probe.xTrans + " x_build=" + (probe.xSeen - probe.xTrans - probe.xCost - probe.xPush)
      + " x_cost=" + probe.xCost + " x_push=" + probe.xPush + " x_pop=" + probe.xPop
      + " x_restart=" + probe.xRestart
      + " best_dist_a=" + OpexRailProbeEndDist(probe, true)
      + " best_dist_b=" + OpexRailProbeEndDist(probe, false));
  OpexRailAbndLeadBLog(src, dst, segmented, probe);
}

/* RAIL-JOURNAL (journal seul, decision_log) : Manhattan de la meilleure tuile (probe.tile)
 * a la sortie la plus proche du depart (sideA, leads et station_exit des plans A) ou de
 * l'arrivee (plans B). -1 si aucune tuile developpee ou sorties inconnues. */
function OpexRailProbeEndDist(probe, sideA)
{
  if (probe == null || probe.tile < 0) return -1;
  local key = sideA ? "endsA" : "endsB";
  if (!(key in probe)) return -1;
  local best = -1;
  foreach (t in probe[key]) {
    local d = AIMap.DistanceManhattan(probe.tile, t);
    if (best < 0 || d < best) best = d;
  }
  return best;
}

/* RAIL-JOURNAL : champs ajoutes en fin de RAIL_SEARCH pour une recherche finie en NOPA ou
 * ABND. La table RAIL_ABND_PROBE (state.abndProbe) vit sur l'etat segmente pendant toute la
 * recherche, segments et retours arriere compris : elle est encore la quand la file se vide.
 * best/best_tile = plus petite Manhattan au but d'un noeud developpe et sa tuile ;
 * best_dist_a/best_dist_b = OpexRailProbeEndDist. -1 partout sans etat segmente (NOPA avant
 * toute recherche, faute de plans). Appeler sous DECISION_LOG seulement. */
function OpexRailSearchBestFields(segmented)
{
  local probe = (segmented != null && ("abndProbe" in segmented)) ? segmented.abndProbe : null;
  if (probe == null) return " best=-1 best_tile=-1 best_dist_a=-1 best_dist_b=-1";
  return " best=" + probe.near + " best_tile=" + probe.tile
      + " best_dist_a=" + OpexRailProbeEndDist(probe, true)
      + " best_dist_b=" + OpexRailProbeEndDist(probe, false);
}

/* RAIL-JOURNAL : pour un TRK2FAIL, longueur de la voie 2 et position de l'echec.
 * len2 = tuiles du trace 2 (entrees de tiles2) ; run2 = longueur le long du trace (somme des
 * Manhattan entre tuiles successives : un pont ou un tunnel compte sa portee) ;
 * fail_from_a / fail_to_b = longueur le long du trace de tiles2[0] a tiles2[idx] et de
 * tiles2[idx] au dernier, idx = indice du premier echec de OpexBuildTrack. -1 quand l'indice
 * est inconnu (echec de raccord CONN_EXIT_A2/B2, sans pose refusee). Sous DECISION_LOG. */
function OpexRailSecondTrackFailFields(tiles2, failure)
{
  if (tiles2 == null) return " len2=-1 run2=-1 fail_from_a=-1 fail_to_b=-1";
  local idx = (failure != null && ("index" in failure)) ? failure.index : -1;
  local run = 0;
  local fromA = -1;
  for (local k = 0; k < tiles2.len(); k++) {
    if (k == idx) fromA = run;
    if (k + 1 < tiles2.len()) run += AIMap.DistanceManhattan(tiles2[k], tiles2[k + 1]);
  }
  local toB = (fromA >= 0) ? run - fromA : -1;
  return " len2=" + tiles2.len() + " run2=" + run + " fail_from_a=" + fromA + " fail_to_b=" + toB;
}

/* RAIL_ABND_LEADB (mesure seule, decision_log) : les quatre voisines du lead d'arrivee le
 * plus proche (probe.goal), pour lire les ABND dont best est petit. Par voisine :
 * - res=1 : tuile interdite par l'appelant (ignoredTiles : reserve de voie 2 V233L, bouts de
 *   quai), que l'A* code OPEX_RP_FORBID ;
 * - occ=1 : ni constructible ni route (classe 0 de _Probe : rail, gare, maison, eau...) ;
 * - slope = AITile.GetSlope, steep = AITile.IsSteepSlope ;
 * - tab = classe de la table de l'A* (bits jusqu'a OPEX_RP_FORBID inclus, sous les bits
 *   OPEX_RP_CLOSED qui commencent juste apres), -1 si jamais sondee ; dev=1 si un
 *   etat y a ete developpe (bits OPEX_RP_CLOSED).
 * Aucune decision n'en depend. */
function OpexRailAbndLeadBLog(src, dst, segmented, probe)
{
  if (!DECISION_LOG || probe == null || probe.goal < 0) return;
  local ignored = {};
  if (("ignoredTiles" in segmented) && segmented.ignoredTiles != null)
    foreach (t in segmented.ignoredTiles) ignored[t] <- true;
  local pf = segmented.pathfinder;
  local tab = (pf != null && ("_tab" in pf)) ? pf._tab : null;
  local parts = "";
  foreach (d in [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
      -AIMap.GetTileIndex(1, 0), -AIMap.GetTileIndex(0, 1)]) {
    local n = probe.goal + d;
    if (!AIMap.IsValidTile(n)) { parts += " " + n + ":edge"; continue; }
    local occ = (!AITile.IsBuildable(n) && !AIRoad.IsRoadTile(n)) ? 1 : 0;
    local e = (tab != null && (n in tab)) ? tab[n] : -1;
    parts += " " + n + ":res=" + ((n in ignored) ? 1 : 0) + ",occ=" + occ
        + ",slope=" + AITile.GetSlope(n) + ",steep=" + (AITile.IsSteepSlope(AITile.GetSlope(n)) ? 1 : 0)
        + ",tab=" + (e < 0 ? -1 : (e & (OPEX_RP_FORBID * 2 - 1)))
        + ",dev=" + ((e >= 0 && (e & OPEX_RP_CLOSED) != 0) ? 1 : 0);
  }
  OpexDecide("RAIL_ABND_LEADB", "src=" + src + " dst=" + dst + " goal=" + probe.goal
      + " best=" + probe.near + " best_tile=" + probe.tile + parts);
}

/* Deplie le chemin en liste de tuiles, en supprimant les allers-retours d'une tuile que le
 * pathfinder produit quand plusieurs directions d'entree sont proposees. */
function OpexPathTiles(path)
{
  local tiles = [];
  local node = path;
  while (node != null) {
    tiles.push(node.GetTile());
    node = node.GetParent();
  }
  tiles.reverse();
  local simplified = [];
  foreach (tile in tiles) {
    if (simplified.len() >= 2 && simplified[simplified.len() - 2] == tile) {
      simplified.pop();
      continue;
    }
    if (simplified.len() == 0 || simplified[simplified.len() - 1] != tile) simplified.push(tile);
  }
  return simplified;
}

/* V214 : distance Manhattan minimale entre sources et buts d'une recherche ([tuile, voisine]). */
function OpexRailRouteSpanDistance(sources, goals)
{
  local best = -1;
  foreach (s in sources) {
    foreach (g in goals) {
      local d = AIMap.DistanceManhattan(s[0], g[0]);
      if (best < 0 || d < best) best = d;
    }
  }
  return best;
}

/* V214 : geometrie d'un trace trouve, sur les pas unitaires (un pont ou un tunnel coupe la
 * fenetre). turns = changements de 45 degres (regle historique : 50 chacun), exits = sorties de
 * diagonale (regle AAA), tight = coudes de 90 degres pris sur une seule tuile. */
function OpexRailComputePathGeometry(tiles)
{
  local steps = 0;
  local turns = 0;
  local exits = 0;
  local tight = 0;
  local n = tiles.len();
  for (local i = 0; i + 1 < n; i++) {
    if (AIMap.DistanceManhattan(tiles[i], tiles[i + 1]) == 1) steps++;
  }
  for (local i = 0; i + 3 < n; i++) {
    if (AIMap.DistanceManhattan(tiles[i], tiles[i + 3]) != 3) continue;
    local s0 = tiles[i + 1] - tiles[i];
    local s1 = tiles[i + 2] - tiles[i + 1];
    local s2 = tiles[i + 3] - tiles[i + 2];
    if (s0 != s2) {
      turns++;
      if (s1 != s0) exits++;
    }
    if (i + 4 < n && AIMap.DistanceManhattan(tiles[i], tiles[i + 4]) == 4) {
      local s3 = tiles[i + 4] - tiles[i + 3];
      if (s0 == s1 && s2 == s3 && s1 != s2) tight++;
    }
  }
  return { steps = steps, turns = turns, exits = exits, tight = tight };
}

/* Un succes segmente porte `tiles` (prefixe complet, y compris ponts/tunnels locaux)
 * et pas seulement le dernier noeud AyStar. L'A* classique n'a pas ce champ. */
function OpexResolveSearchTiles(search)
{
  if (("tiles" in search) && search.tiles != null) return search.tiles;
  if (search.path == false || search.path == null) return [];
  return OpexPathTiles(search.path);
}

function OpexResolveSearchStructures(search)
{
  if (("structures" in search) && search.structures != null) return search.structures;
  return [];
}

function OpexMatchPlan(plans, tile)
{
  foreach (plan in plans) {
    if (plan.station_exit == tile) return plan;
  }
  return null;
}

/* Version stricte du trace neuf (garde geometrique adoptee le 20/11). Plusieurs plans peuvent partager
 * station_exit avec une orientation/lead differents. Le pathfinder choisit la paire complete
 * [lead, station_exit] : la reconstruction doit conserver cette identite. */
function OpexMatchPlanExact(plans, tile, lead)
{
  foreach (plan in plans) {
    if (plan.station_exit == tile && ("lead" in plan) && plan.lead == lead) return plan;
  }
  return null;
}

/* Recalcule uniquement la GEOMETRIE DE QUAI autour d'un chemin A* deja paye. Le chemin definit
 * l'interface physique [lead, station_exit] aux deux bouts ; une nouvelle implantation n'est
 * acceptable que si elle expose exactement la meme interface et conserve la meme longueur de
 * quai, donc les memes hypotheses economiques. Aucun pathfinder n'est appele ici. */
function OpexRailRefreshExactPlatforms(catalog, candidate, plan)
{
  if (plan == null || !("tiles" in plan) || plan.tiles == null || plan.tiles.len() < 3) {
    return { ok = false, reason = "invalid_plan" };
  }
  local fresh = OpexRailPlatformPlans(catalog, candidate);
  if (fresh.plansA == null || fresh.reason != "OK") {
    return { ok = false, reason = fresh.reason };
  }
  if (fresh.length != plan.length) {
    return { ok = false, reason = "length_changed" };
  }
  local tiles = plan.tiles;
  local last = tiles.len() - 1;
  local planA = OpexMatchPlanExact(fresh.plansA, tiles[0], tiles[1]);
  local planB = OpexMatchPlanExact(fresh.plansB, tiles[last], tiles[last - 1]);
  if (planA == null || planB == null) {
    return { ok = false, reason = "exact_interface_missing" };
  }
  local geometryIssue = OpexRailPathGeometryIssue(tiles, planA, planB);
  if (geometryIssue != null) {
    return { ok = false, reason = "geometry_" + geometryIssue.kind };
  }
  plan.plansA = fresh.plansA;
  plan.plansB = fresh.plansB;
  plan.planA = planA;
  plan.planB = planB;
  return { ok = true, reason = "ok" };
}

function OpexRailPlanContainsTile(plan, tile)
{
  if (plan == null || !("anchor" in plan) || !("step" in plan) || !("length" in plan)) return false;
  for (local i = 0; i < plan.length; i++) {
    if (plan.anchor + plan.step * i == tile) return true;
  }
  return false;
}

/* V153 : connectivite terminale rail supportant un saut (pont/tunnel) vers le lead.
 * outer : tuile de sortie de gare (plan.station_exit)
 * lead : tuile d'approche / tete de pont (tiles[1] cote A, tiles[last-1] cote B)
 * inner : tuile adjacente au trace (tiles[2] cote A, tiles[last-2] cote B) */
function OpexRailEndConnected(outer, lead, inner, side = null)
{
  if (AIMap.DistanceManhattan(lead, inner) <= 1) {
    return AIRail.AreTilesConnected(outer, lead, inner);
  }

  local kind = "none";
  if (AIBridge.IsBridgeTile(lead) && AIBridge.GetOtherBridgeEnd(lead) == inner) {
    kind = "bridge";
  } else if (AITunnel.IsTunnelTile(lead) && AITunnel.GetOtherTunnelEnd(lead) == inner) {
    kind = "tunnel";
  }

  local ok = false;
  if (kind != "none") {
    local d = AIMap.DistanceManhattan(lead, inner);
    local unit = (lead - inner) / d;
    if (outer == lead + unit) {
      local nextTile = outer + unit;
      if (AIMap.IsValidTile(nextTile)) {
        ok = AIRail.AreTilesConnected(lead, outer, nextTile);
      } else {
        ok = AIRail.IsRailTile(outer);
      }
    }
  }

  if (DECISION_LOG) {
    local sideStr = (side != null) ? side : "none";
    OpexDecide("RAIL_END_JUMP", "side=" + sideStr + " ok=" + (ok ? 1 : 0)
        + " kind=" + kind + " lead=" + lead + " inner=" + inner + " outer=" + outer);
  }

  return ok;
}

/* Invariants geometriques verifies APRES l'A* mais AVANT tout devis/terrassement reel.
 * 1) le lead choisi par le chemin ne doit appartenir a aucune des deux emprises de gare qui
 *    seront effectivement construites ;
 * 2) a l'arrivee B, un saut pont/tunnel vers le lead fait entrer OpexBuildTrack dans la branche
 *    "autre bout d'un franchissement deja pose" au dernier i : la transition lead->gare est alors
 *    ni posee ni verifiee. Cote A, le lead est traite AVANT le saut et ce skip n'existe pas ; ne
 *    pas bannir symetriquement un cas potentiellement constructible sans preuve. */
function OpexRailPathGeometryIssue(tiles, planA, planB)
{
  if (tiles == null || tiles.len() < 3 || planA == null || planB == null) return null;
  local last = tiles.len() - 1;
  local leadA = tiles[1];
  local leadB = tiles[last - 1];
  if (OpexRailPlanContainsTile(planA, leadA) || OpexRailPlanContainsTile(planB, leadA)) {
    return { kind = "lead_a_station", tile = leadA };
  }
  if (OpexRailPlanContainsTile(planA, leadB) || OpexRailPlanContainsTile(planB, leadB)) {
    return { kind = "lead_b_station", tile = leadB };
  }
  if (AIMap.DistanceManhattan(tiles[last - 2], tiles[last - 1]) > 1) {
    return { kind = "end_jump", tile = leadB };
  }
  return null;
}

/* Fallback apres pose : ne classe persistant que la signature instrumentee le 03/10,
 * ERR_AREA_NOT_CLEAR sur le lead devenu NOTRE tuile de gare. Un TRKFAIL generique, une erreur
 * vehicule ou une autre occupation ne sont pas memorises par ce garde. */
function OpexRailTrackFailureIsPersistentGeometry(failure, planA, planB)
{
  if (failure == null || !("error" in failure) || !("tile" in failure)) return false;
  if (failure.error != AIError.ERR_AREA_NOT_CLEAR) return false;
  if (!("is_station" in failure) || failure.is_station != 1) return false;
  if (!("owner_self" in failure) || failure.owner_self != 1) return false;
  local leadA = (planA != null && ("lead" in planA)) ? planA.lead : null;
  local leadB = (planB != null && ("lead" in planB)) ? planB.lead : null;
  return failure.tile == leadA || failure.tile == leadB;
}

/* Une voie parallele d'upgrade doit rester une branche independante. Le pathfinder peut donner
 * un cout faible a un rail deja pose ; l'accepter fabriquerait un aiguillage implicite que le
 * rollback ne pourrait pas restaurer. Les deux sorties de quai (indices 0 et last) sont exclues. */
function OpexJoinPathIsDedicated(tiles)
{
  for (local i = 1; i < tiles.len() - 1; i++) {
    local tile = tiles[i];
    if (AIRail.IsRailTile(tile) || AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile)) {
      return false;
    }
  }
  return true;
}

function OpexPlanHitsSet(plan, forbidden)
{
  if (plan.lead in forbidden) return true;
  for (local i = 0; i < plan.length; i++) {
    if ((plan.anchor + plan.step * i) in forbidden) return true;
  }
  return false;
}

function OpexSameStationEnd(plan, original)
{
  return (plan.station_exit != plan.anchor) == (original.station_exit != original.anchor);
}

/* Deuxieme voie dediee, un train par voie. Jamais deux convois sur les memes tuiles :
 * le pathfinder ignore la premiere voie, le depot 2 n'y touche pas, et si la pose
 * echoue on garde la ligne a UN train. skip : 2=pas de quai, 3=pas de chemin, 4=voie,
 * 5=gare, 6=depot, 7=cash, 8=chevauchement, 9=court. */
function OpexTryDoubleTrack(catalog, planA, planB, tiles, depot, iterationBudget, deadlineTick, extraForbidden = null)
{
  local acc = { ok = false, skip = 2, tiles = null, planA = null, planB = null, depot = null,
                iterations = 0, actualCost = 0, structures = null };
  local stationIdA = AIStation.GetStationID(planA.anchor);
  local stationIdB = AIStation.GetStationID(planB.anchor);
  if (!AIStation.IsValidStation(stationIdA) || !AIStation.IsValidStation(stationIdB)) return acc;

  local forbidden = {};
  foreach (tile in tiles) forbidden[tile] <- true;
  for (local i = 0; i < planA.length; i++) forbidden[planA.anchor + planA.step * i] <- true;
  for (local i = 0; i < planB.length; i++) forbidden[planB.anchor + planB.step * i] <- true;
  forbidden[depot] <- true;
  local depotFront = AIRail.GetRailDepotFrontTile(depot);
  if (AIMap.IsValidTile(depotFront)) forbidden[depotFront] <- true;
  if (extraForbidden != null) {
    foreach (tile in extraForbidden) forbidden[tile] <- true;
  }

  local dualA = [];
  foreach (plan in OpexJoinPlatformPlans(planA, stationIdA)) {
    if (OpexSameStationEnd(plan, planA) && !OpexPlanHitsSet(plan, forbidden)) dualA.append(plan);
  }
  local dualB = [];
  foreach (plan in OpexJoinPlatformPlans(planB, stationIdB)) {
    if (OpexSameStationEnd(plan, planB) && !OpexPlanHitsSet(plan, forbidden)) dualB.append(plan);
  }
  if (dualA.len() == 0 || dualB.len() == 0) return acc;

  local ignored = [];
  foreach (tile, ignoredVal in forbidden) ignored.append(tile);
  local search = OpexSearchPath(dualA, dualB, iterationBudget, deadlineTick, ignored);
  acc.iterations = search.iterations;
  if (search.path == false || search.path == null) { acc.skip = 3; return acc; }

  local tiles2 = OpexResolveSearchTiles(search);
  local structures2 = OpexResolveSearchStructures(search);
  if (tiles2.len() < 3) { acc.skip = 9; return acc; }
  local planA2 = OpexMatchPlan(dualA, tiles2[0]);
  local planB2 = OpexMatchPlan(dualB, tiles2[tiles2.len() - 1]);
  if (planA2 == null || planB2 == null) { acc.skip = 9; return acc; }
  if (!OpexJoinPathIsDedicated(tiles2)) { acc.skip = 8; return acc; }
  for (local i = 1; i < tiles2.len() - 1; i++) {
    if (tiles2[i] in forbidden) { acc.skip = 8; return acc; }
  }

  local depotCost = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_DEPOT);
  local extra = tiles2.len() * catalog.costTrackPerTile
      + (planA2.length + planB2.length) * catalog.costStation + depotCost;
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < extra) {
    acc.skip = 7;
    return acc;
  }

  local costs = AIAccounting();
  OpexAirInvalidateSiteValidity();
  RAIL_DEMOLISH_REFUSED = 0;
  for (local i = 0; i < planA2.length; i++) OpexRailDemolish(planA2.anchor + planA2.step * i, "dbl_try_a2");
  local refusedA = RAIL_DEMOLISH_REFUSED;
  for (local i = 0; i < planB2.length; i++) OpexRailDemolish(planB2.anchor + planB2.step * i, "dbl_try_b2");
  local abortA = OpexRailDemolishAbort("dbl_try_a2", refusedA);
  local abortB = OpexRailDemolishAbort("dbl_try_b2", RAIL_DEMOLISH_REFUSED - refusedA);
  local okA = !abortA;
  local okB = !abortB;
  if (!abortA && !abortB) {
    okA = AIRail.BuildRailStation(planA2.anchor, planA2.direction, 1, planA2.length, stationIdA);
    okB = AIRail.BuildRailStation(planB2.anchor, planB2.direction, 1, planB2.length, stationIdB);
  }
  local joinedA = AIStation.GetStationID(planA2.anchor) == stationIdA;
  local joinedB = AIStation.GetStationID(planB2.anchor) == stationIdB;
  if (!okA || !okB || !joinedA || !joinedB) {
    OpexRollback(null, planA2, planB2, null, null, "OpexTryDoubleTrack.1");
    acc.skip = 5;
    return acc;
  }

  local trackFailed = OpexBuildTrack(tiles2, structures2);
  local last = tiles2.len() - 1;
  local connected = trackFailed == 0 &&
      AIRail.AreTilesConnected(planA2.station_exit, tiles2[1], tiles2[2]) &&
      AIRail.AreTilesConnected(tiles2[last - 2], tiles2[last - 1], planB2.station_exit);
  if (!connected) {
    OpexRollback(tiles2, planA2, planB2, null, null, "OpexTryDoubleTrack.2");
    acc.skip = 4;
    return acc;
  }

  local depotOpt2 = null;
  local forb2 = forbidden;
  if ((RAIL_DEPOT_PLACE & 1) != 0) {
    local clear2A = OpexRailDepotThroatClearance(planA2.length, true);
    local clear2B = OpexRailDepotThroatClearance(planB2.length, true);
    local track1SideA2 = OpexRailDepotResolveSecondSide(planA2, planA, false, 0);
    local track1SideB2 = OpexRailDepotResolveSecondSide(planB2, planB, true, track1SideA2);
    local corridor2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, planA, planB, tiles, track1SideA2, track1SideB2);
    forb2 = {};
    foreach (fk, fv in forbidden) forb2[fk] <- fv;
    foreach (ck, cv in corridor2) forb2[ck] <- cv;
    OpexRailDepotProtectCrossovers(tiles2, forb2, clear2A, clear2B, null);
    depotOpt2 = { clearance = clear2A, clearanceB = clear2B, isDouble = true,
                  wantSide = -track1SideA2, otherTiles = tiles, corridor = corridor2 };
  }
  local depot2 = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexBuildDepot(tiles2, forb2, depotOpt2)
      : OpexBuildDepot(tiles2, forbidden);
  if (depot2 == null) {
    OpexRollback(tiles2, planA2, planB2, null, null, "OpexTryDoubleTrack.3");
    acc.skip = 6;
    return acc;
  }

  acc.ok = true;
  acc.skip = 0;
  acc.tiles = tiles2;
  acc.planA = planA2;
  acc.planB = planB2;
  acc.depot = depot2;
  acc.structures = structures2;
  acc.actualCost = costs.GetCosts();
  return acc;
}

/* V190 : Calcule une tuile decalee de (px, py) avec validation des bornes de carte. */
function OpexRailOffsetTileChecked(origTile, px, py)
{
  local x = AIMap.GetTileX(origTile) + px;
  local y = AIMap.GetTileY(origTile) + py;
  if (x < 0 || y < 0 || x >= AIMap.GetMapSizeX() || y >= AIMap.GetMapSizeY()) return null;
  local t = AIMap.GetTileIndex(x, y);
  if (!AIMap.IsValidTile(t)) return null;
  return t;
}

/* V190 : Vecteur perpendiculaire normalise pour la direction (dx, dy) selon le cote side (+1 ou -1). */
function OpexRailUnitPerpendicular(dx, dy, side)
{
  return { x = -side * dy, y = side * dx };
}

/* V190 : Trace la seconde voie par decalage parallele adjacent continu de la premiere voie.
 * Gere les virages interieurs (coupe d'angle), virages exterieurs (contournement continu),
 * et les ponts/tunnels paralleles avec verification sous AITestMode. */
function OpexRailTraceParallelTrack(tiles1, planA, planB, planA2, planB2, side, structures1 = null, longGoodsContext = null)
{
  local n1 = tiles1.len();
  if (n1 < 3) return null;

  local tiles2 = [];
  local structures2 = [];
  local hitSet = {};

  tiles2.append(planA2.station_exit);
  hitSet[planA2.station_exit] <- true;
  tiles2.append(planA2.lead);
  hitSet[planA2.lead] <- true;

  for (local i = 1; i < n1 - 1; i++) {
    local prev1 = tiles1[i - 1];
    local cur1 = tiles1[i];
    local next1 = tiles1[i + 1];

    local manhNext = AIMap.DistanceManhattan(cur1, next1);
    if (manhNext > 1) {
      // Franchissement (pont ou tunnel)
      local dx = AIMap.GetTileX(next1) - AIMap.GetTileX(cur1);
      local dy = AIMap.GetTileY(next1) - AIMap.GetTileY(cur1);
      local udx = (dx != 0) ? (dx > 0 ? 1 : -1) : 0;
      local udy = (dy != 0) ? (dy > 0 ? 1 : -1) : 0;
      local perp = OpexRailUnitPerpendicular(udx, udy, side);
      local start2 = OpexRailOffsetTileChecked(cur1, perp.x, perp.y);
      local end2 = OpexRailOffsetTileChecked(next1, perp.x, perp.y);
      if (start2 == null || end2 == null) return null;

      if (tiles2.top() != start2) {
        if (AIMap.DistanceManhattan(tiles2.top(), start2) != 1) return null;
        tiles2.append(start2);
        hitSet[start2] <- true;
      }

      local plannedKind = OpexPlannedStructureKind(structures1, cur1, next1);
      local structKind = plannedKind;
      if (longGoodsContext != null) {
        /* Ne pas jeter le trace au premier ouvrage refuse : la verification
         * V233L essaie le pont natif puis un detour local, sans pose partielle. */
        structKind = plannedKind == "tunnel" || (plannedKind == null
            && AITunnel.GetOtherTunnelEnd(start2) == end2) ? "tunnel" : "bridge";
      } else {
        local testMode = AITestMode();
        if (plannedKind == "tunnel" || (plannedKind == null && AITunnel.GetOtherTunnelEnd(start2) == end2)) {
          if (!AITunnel.BuildTunnel(AIVehicle.VT_RAIL, start2)) {
            if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "TUNNEL_NATIVE", start2, AIError.GetLastError());
            return null;
          }
          structKind = "tunnel";
        } else {
          local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(start2, end2) + 1);
          OpexBridgeSortBySpeed(bridges);
          if (bridges.IsEmpty()) {
            if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "NO_BRIDGE_TYPE", start2);
            return null;
          }
          if (!AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), start2, end2)) {
            if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "BRIDGE_NATIVE", start2, AIError.GetLastError());
            return null;
          }
          structKind = "bridge";
        }
      }
      if (longGoodsContext != null) {
        structures2.append({ from = start2, to = end2, kind = structKind,
          length = AIMap.DistanceManhattan(start2, end2) });
      } else structures2.append({ start = start2, end = end2, kind = structKind });
      tiles2.append(end2);
      hitSet[end2] <- true;
      continue;
    }

    local manhPrev = AIMap.DistanceManhattan(prev1, cur1);
    local udx_in = 0;
    local udy_in = 0;
    if (manhPrev > 1) {
      local dx_in = AIMap.GetTileX(cur1) - AIMap.GetTileX(prev1);
      local dy_in = AIMap.GetTileY(cur1) - AIMap.GetTileY(prev1);
      udx_in = (dx_in != 0) ? (dx_in > 0 ? 1 : -1) : 0;
      udy_in = (dy_in != 0) ? (dy_in > 0 ? 1 : -1) : 0;
    } else {
      udx_in = AIMap.GetTileX(cur1) - AIMap.GetTileX(prev1);
      udy_in = AIMap.GetTileY(cur1) - AIMap.GetTileY(prev1);
    }

    local udx_out = AIMap.GetTileX(next1) - AIMap.GetTileX(cur1);
    local udy_out = AIMap.GetTileY(next1) - AIMap.GetTileY(cur1);

    local perp_in = OpexRailUnitPerpendicular(udx_in, udy_in, side);
    local perp_out = OpexRailUnitPerpendicular(udx_out, udy_out, side);

    if (udx_in == udx_out && udy_in == udy_out) {
      local p = OpexRailOffsetTileChecked(cur1, perp_in.x, perp_in.y);
      if (p == null) return null;
      if (tiles2.top() != p) {
        if (AIMap.DistanceManhattan(tiles2.top(), p) != 1) return null;
        tiles2.append(p);
        hitSet[p] <- true;
      }
    } else {
      local cross = udx_in * udy_out - udy_in * udx_out;
      if (cross == side) {
        // Virage interieur : point de coupe d'angle
        local p = OpexRailOffsetTileChecked(cur1, perp_in.x + perp_out.x, perp_in.y + perp_out.y);
        if (p == null) return null;
        if (tiles2.top() != p) {
          if (AIMap.DistanceManhattan(tiles2.top(), p) != 1) return null;
          tiles2.append(p);
          hitSet[p] <- true;
        }
      } else {
        // Virage exterieur : contournement continu sans coupure
        local p1 = OpexRailOffsetTileChecked(cur1, perp_in.x, perp_in.y);
        local p2 = OpexRailOffsetTileChecked(cur1, perp_in.x + perp_out.x, perp_in.y + perp_out.y);
        local p3 = OpexRailOffsetTileChecked(cur1, perp_out.x, perp_out.y);
        if (p1 == null || p2 == null || p3 == null) return null;
        local pts = [p1, p2, p3];
        foreach (pt in pts) {
          if (tiles2.top() != pt) {
            if (AIMap.DistanceManhattan(tiles2.top(), pt) != 1) return null;
            tiles2.append(pt);
            hitSet[pt] <- true;
          }
        }
      }
    }
  }

  // Raccordement gare B (lead puis station_exit)
  if (tiles2.top() != planB2.lead) {
    if (AIMap.DistanceManhattan(tiles2.top(), planB2.lead) != 1) return null;
    tiles2.append(planB2.lead);
    hitSet[planB2.lead] <- true;
  }
  if (tiles2.top() != planB2.station_exit) {
    if (AIMap.DistanceManhattan(tiles2.top(), planB2.station_exit) != 1) return null;
    tiles2.append(planB2.station_exit);
    hitSet[planB2.station_exit] <- true;
  }

  return { tiles = tiles2, structures = structures2 };
}

/* Meme predicat que OpexBuildTrack pour classer un saut
 * (structure planifiee, sinon GetOtherTunnelEnd(cur) == next). Les deux formes
 * de structure, {from,to} et {start,end}, sont lues. */
function OpexRailStructIsTunnel(structures, cur, next)
{
  if (structures != null) {
    foreach (s in structures) {
      local a = ("from" in s) ? s.from : (("start" in s) ? s.start : null);
      local b = ("to" in s) ? s.to : (("end" in s) ? s.end : null);
      if (a == cur && b == next && ("kind" in s) && s.kind != null) return s.kind == "tunnel";
    }
  }
  return AITunnel.GetOtherTunnelEnd(cur) == next;
}

/* Tuiles strictement entre deux tetes alignees ; vide si l'ouvrage n'est pas droit. */
function OpexRailSpanTiles(cur, next)
{
  local span = [];
  local cx = AIMap.GetTileX(cur);
  local cy = AIMap.GetTileY(cur);
  local nx = AIMap.GetTileX(next);
  local ny = AIMap.GetTileY(next);
  if (cx != nx && cy != ny) return span;
  local ux = (nx > cx) ? 1 : ((nx < cx) ? -1 : 0);
  local uy = (ny > cy) ? 1 : ((ny < cy) ? -1 : 0);
  local n = AIMap.DistanceManhattan(cur, next);
  for (local k = 1; k < n; k++) span.append(AIMap.GetTileIndex(cx + ux * k, cy + uy * k));
  return span;
}

/* Portee des ponts d'un trace : tuiles sous tablier. Les tunnels sont exclus,
 * leur surface reste libre et leurs portails sont deja dans le trace. */
function OpexRailBridgeDecks(tiles, structures)
{
  local decks = {};
  if (tiles == null) return decks;
  for (local i = 1; i < tiles.len() - 1; i++) {
    local prev = tiles[i - 1];
    local cur = tiles[i];
    local next = tiles[i + 1];
    if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) continue;
    if (AIMap.DistanceManhattan(cur, next) <= 1) continue;
    if (OpexRailStructIsTunnel(structures, cur, next)) continue;
    foreach (t in OpexRailSpanTiles(cur, next)) if (!(t in decks)) decks[t] <- true;
  }
  return decks;
}

/* V190 : Planifie la seconde voie d'une ligne neuve SANS modifier la carte.
 * Tente d'abord le trace parallele direct (0 opcode de recherche, alignement garanti).
 * En cas d'obstacle infranchissable en parallele direct, bascule sur recherche A*. */
function OpexRailPlanDoubleTrack(catalog, planA, planB, tiles, iterationBudget, deadlineTick, structures = null, longGoodsContext = null)
{
  local acc = { ok = false, skip = 2, reason = "NOPARALLEL", step = "NONE", tiles = null, planA = null, planB = null,
                iterations = 0, structures = null };

  local forbidden = {};
  foreach (tile in tiles) forbidden[tile] <- true;
  for (local i = 0; i < planA.length; i++) forbidden[planA.anchor + planA.step * i] <- true;
  for (local i = 0; i < planB.length; i++) forbidden[planB.anchor + planB.step * i] <- true;

  local dualA = [];
  local candsA = (("parallels" in planA) && planA.parallels != null && planA.parallels.len() > 0)
      ? planA.parallels : OpexRailFindParallelPlatforms(planA);
  foreach (p in candsA) {
    if ((longGoodsContext != null ? OpexLongGoodsMatchesPrimaryEnd(p, planA) : OpexSameStationEnd(p, planA)) && !OpexPlanHitsSet(p, forbidden)) dualA.append(p);
  }
  local dualB = [];
  local candsB = (("parallels" in planB) && planB.parallels != null && planB.parallels.len() > 0)
      ? planB.parallels : OpexRailFindParallelPlatforms(planB);
  foreach (p in candsB) {
    if ((longGoodsContext != null ? OpexLongGoodsMatchesPrimaryEnd(p, planB) : OpexSameStationEnd(p, planB)) && !OpexPlanHitsSet(p, forbidden)) dualB.append(p);
  }
  if (dualA.len() == 0 || dualB.len() == 0) {
    acc.skip = 2;
    acc.reason = (dualA.len() == 0 && dualB.len() == 0) ? "NOPLATFORM_AB"
               : (dualA.len() == 0 ? "NOPLATFORM_A" : "NOPLATFORM_B");
    acc.step = (dualA.len() == 0 && dualB.len() == 0) ? "NO_DUAL_AB"
             : (dualA.len() == 0 ? "NO_DUAL_A" : "NO_DUAL_B");
    return acc;
  }

  // 1. Essai du trace parallele direct
  local bestTrace = null;
  local bestPlanA2 = null;
  local bestPlanB2 = null;

  local dxA = 0, dyA = 0, dxB = 0, dyB = 0;
  if (longGoodsContext == null) {
    local dirA = planA.lead - planA.station_exit;
    dxA = AIMap.GetTileX(dirA);
    dyA = AIMap.GetTileY(dirA);
    local dirB = planB.lead - planB.station_exit;
    dxB = AIMap.GetTileX(dirB);
    dyB = AIMap.GetTileY(dirB);
  }

  foreach (pA in dualA) {
    local side = 0;
    if (longGoodsContext == null) {
      local offA = pA.station_exit - planA.station_exit;
      local oxA = AIMap.GetTileX(offA);
      local oyA = AIMap.GetTileY(offA);
      side = dxA * oyA - dyA * oxA;
      if (side != 1 && side != -1) continue;
    }

    local targetOxB = -side * dyB;
    local targetOyB = side * dxB;

    foreach (pB in dualB) {
      if (longGoodsContext != null) {
        side = OpexLongGoodsComputeParallelSide(planA, planB, pA, pB);
        if (side == 0) {
          OpexLongGoodsLogDoubleTrace(longGoodsContext, "HEAD_ALIGNMENT");
          continue;
        }
      } else {
        local offB = pB.station_exit - planB.station_exit;
        local oxB = AIMap.GetTileX(offB);
        local oyB = AIMap.GetTileY(offB);
        if (oxB != targetOxB || oyB != targetOyB) continue;
      }

      local trace = longGoodsContext != null
          ? OpexRailTraceParallelTrack(tiles, planA, planB, pA, pB, side, structures, longGoodsContext)
          : OpexRailTraceParallelTrack(tiles, planA, planB, pA, pB, side, structures);
      if (trace == null) {
        if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "TRACE_GEOMETRY_OR_STRUCTURE");
        continue;
      }

      if (longGoodsContext != null) {
        /* Part historique de moitie pour la reparation parallele ; aucune mesure
         * de cette repartition n'est citee en revue du 07/12, etape 24 P3-4. */
        local repaired = OpexLongGoodsRepairParallelTrack(longGoodsContext, trace, forbidden, pA, pB,
            (iterationBudget / 2) - acc.iterations, deadlineTick);
        acc.iterations += repaired.iterations;
        trace = repaired.trace;
        if (trace == null) continue;
      }
      local candidateTiles = trace.tiles;
      local candidateStructures = trace.structures;
      if (candidateTiles.len() < 3) continue;
      if (longGoodsContext != null && !OpexLongGoodsValidTurnGeometry(longGoodsContext, candidateTiles)) continue;

      // Verification collision avec forbidden (voie 1 et quais)
      local hit = false;
      for (local i = 1; i < candidateTiles.len() - 1; i++) {
        if (candidateTiles[i] in forbidden) { hit = true; break; }
      }
      if (hit) {
        if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "PRIMARY_COLLISION");
        continue;
      }
      /* RAIL-TRACK2-DECK-GUARD : un tablier au-dessus d'un quai ou d'un pont de voie 1. */
      {
        local deckIssue = OpexRailDeckPlanIssue(tiles, structures, planA, planB,
            candidateTiles, candidateStructures, pA, pB);
        if (deckIssue != null) {
          if (DECISION_LOG) OpexDecide("RAIL_DECK", "phase=plan step=parallel outcome=reject track="
              + deckIssue.track + " kind=" + deckIssue.kind + " tile=" + deckIssue.tile
              + " idx=" + deckIssue.index + " from=" + deckIssue.from + " to=" + deckIssue.to);
          continue;
        }
      }

      if (!OpexJoinPathIsDedicated(candidateTiles)) {
        if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "NOT_DEDICATED");
        continue;
      }

      // Verification constructibilite complete sous AITestMode
      local testFails = OpexTestRailTrack(candidateTiles, candidateStructures);
      local failed = longGoodsContext != null ? testFails.failed : testFails;
      if (failed > 0) {
        if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "NATIVE_TRACK", testFails.firstTile);
        continue;
      }

      local lastIdx = candidateTiles.len() - 1;
      if (longGoodsContext != null) {
        /* Les rails sont encore virtuels : AreTilesConnected ne peut pas
         * certifier un trace sous AITestMode. Geometrie puis commande native
         * ci-dessus ; connectivite reelle toujours obligatoire apres pose. */
        local issue = OpexRailPathGeometryIssue(candidateTiles, pA, pB);
        if (issue != null) {
          OpexLongGoodsLogDoubleTrace(longGoodsContext, issue.kind, issue.tile);
          continue;
        }
      } else {
        if (!OpexRailEndConnected(pA.station_exit, candidateTiles[1], candidateTiles[2], "A")) continue;
        if (!OpexRailEndConnected(pB.station_exit, candidateTiles[lastIdx - 1], candidateTiles[lastIdx - 2], "B")) continue;
      }

      /* Verification sous AITestMode. Fenetres de 6 cases : borne historique,
       * non derivee de la rame ou de la gorge (revue 24 P3-4). */
      local swOutA = false;
      local swOutB = false;
      {
        local testMode = AITestMode();
        for (local i2 = 1; i2 <= 6 && i2 < candidateTiles.len() - 2; i2++) {
          for (local i1 = 1; i1 <= 6 && i1 < tiles.len() - 2; i1++) {
            if (OpexRailTryBuildLoopSwitch(candidateTiles[i2 - 1], candidateTiles[i2], tiles[i1], tiles[i1 + 1], null, true)) {
              swOutA = true; break;
            }
          }
          if (swOutA) break;
        }
        for (local d1 = 1; d1 <= 6; d1++) {
          local i1 = tiles.len() - 1 - d1;
          if (i1 <= 1) continue;
          for (local d2 = 1; d2 <= 6; d2++) {
            local i2 = candidateTiles.len() - 1 - d2;
            if (i2 <= 1) continue;
            if (OpexRailTryBuildLoopSwitch(tiles[i1 + 1], tiles[i1], candidateTiles[i2], candidateTiles[i2 - 1], null, true)) {
              swOutB = true; break;
            }
          }
          if (swOutB) break;
        }
      }
      if (!swOutA || !swOutB) {
        if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext,
            !swOutA && !swOutB ? "SWITCH_AB" : (!swOutA ? "SWITCH_A" : "SWITCH_B"));
        continue;
      }

      bestTrace = trace;
      bestPlanA2 = pA;
      bestPlanB2 = pB;
      break;
    }
    if (bestTrace != null) break;
  }

  if (bestTrace != null) {
    if (longGoodsContext != null) OpexLongGoodsLogDoubleTrace(longGoodsContext, "OK");
    acc.ok = true;
    acc.skip = 0;
    acc.reason = "OK";
    acc.step = "PARALLEL_TRACE_OK";
    acc.tiles = bestTrace.tiles;
    acc.planA = bestPlanA2;
    acc.planB = bestPlanB2;
    acc.structures = bestTrace.structures;
    return acc;
  }

  // 2. Repli : recherche A*
  local ignored = [];
  foreach (tile, ignoredVal in forbidden) ignored.append(tile);
  local searchWeight = OpexRailAstarWeight(AIMap.DistanceManhattan(planA.station_exit, planB.station_exit));
  if (longGoodsContext != null) {
    iterationBudget -= acc.iterations;
    dualA = OpexLongGoodsPreferOpenExits(dualA, longGoodsContext);
    dualB = OpexLongGoodsPreferOpenExits(dualB, longGoodsContext);
    if (dualA.len() == 0 || dualB.len() == 0) {
      acc.skip = 3;
      acc.reason = "NOPATH2";
      acc.step = "SEARCH_NOPA";
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + longGoodsContext.src + " dst=" + longGoodsContext.dst
          + " phase=search reason=SKIP_ENCLOSED budget=" + iterationBudget
          + " a=" + dualA.len() + " b=" + dualB.len());
      return acc;
    }
    foreach (p in dualA) OpexLongGoodsLogExitProbe(longGoodsContext, p, "A", forbidden);
    foreach (p in dualB) OpexLongGoodsLogExitProbe(longGoodsContext, p, "B", forbidden);
    /* Sonde consultative en mode diagnostic : ne retire rien avant l'A*. */
    if (DECISION_LOG) OpexLongGoodsProbeCandidateHeads(longGoodsContext, dualA, dualB, forbidden, deadlineTick);
    dualA = OpexLongGoodsPreferOpenExits(dualA, longGoodsContext);
    dualB = OpexLongGoodsPreferOpenExits(dualB, longGoodsContext);
    if (dualA.len() == 0 || dualB.len() == 0) {
      acc.skip = 3;
      acc.reason = "NOPATH2";
      acc.step = "SEARCH_NOPA";
      if (DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + longGoodsContext.src + " dst=" + longGoodsContext.dst
          + " phase=search reason=SKIP_POCKET budget=" + iterationBudget
          + " a=" + dualA.len() + " b=" + dualB.len());
      return acc;
    }
  }
  if (longGoodsContext != null && DECISION_LOG) OpexLongGoodsLog("DOUBLE", "src=" + longGoodsContext.src + " dst=" + longGoodsContext.dst
      + " phase=search reason=BEGIN budget=" + iterationBudget + " ticks_left=" + (deadlineTick - AIController.GetTick())
      + " a=" + dualA.len() + " b=" + dualB.len());
  local search = OpexSearchPath(dualA, dualB, iterationBudget, deadlineTick, ignored, searchWeight, null, null);
  if (longGoodsContext != null) acc.iterations += search.iterations;
  else acc.iterations = search.iterations;
  if (search.path == false || search.path == null) {
    acc.skip = 3;
    acc.reason = "NOPATH2";
    acc.step = ("stop" in search) ? ("SEARCH_" + search.stop) : "SEARCH_NOPATH";
    return acc;
  }

  local tiles2 = OpexResolveSearchTiles(search);
  local structures2 = OpexResolveSearchStructures(search);
  if (tiles2.len() < 3) {
    acc.skip = 9;
    acc.reason = "SHORT2";
    acc.step = "SHORT2";
    return acc;
  }
  local planA2 = OpexMatchPlan(dualA, tiles2[0]);
  local planB2 = OpexMatchPlan(dualB, tiles2[tiles2.len() - 1]);
  if (planA2 == null || planB2 == null) {
    acc.skip = 9;
    acc.reason = "NOMATCH2";
    acc.step = (planA2 == null && planB2 == null) ? "NOMATCH_AB" : (planA2 == null ? "NOMATCH_A" : "NOMATCH_B");
    return acc;
  }
  if (!OpexJoinPathIsDedicated(tiles2)) {
    acc.skip = 8;
    acc.reason = "NOTDEDICATED2";
    acc.step = "NOT_DEDICATED";
    return acc;
  }
  for (local i = 1; i < tiles2.len() - 1; i++) {
    if (tiles2[i] in forbidden) {
      acc.skip = 8;
      acc.reason = "HITFORBIDDEN2";
      acc.step = "HIT_FORBIDDEN_idx" + i;
      return acc;
    }
  }
  {
    local deckIssue = OpexRailDeckPlanIssue(tiles, structures, planA, planB, tiles2, structures2, planA2, planB2);
    if (deckIssue != null) {
      if (DECISION_LOG) OpexDecide("RAIL_DECK", "phase=plan step=search outcome=reject track="
          + deckIssue.track + " kind=" + deckIssue.kind + " tile=" + deckIssue.tile
          + " idx=" + deckIssue.index + " from=" + deckIssue.from + " to=" + deckIssue.to);
      acc.skip = 8;
      acc.reason = "DECK2";
      acc.step = "DECK_" + deckIssue.kind + "_idx" + deckIssue.index;
      return acc;
    }
  }

  acc.ok = true;
  acc.skip = 0;
  acc.reason = "OK";
  acc.step = "OK";
  acc.tiles = tiles2;
  acc.planA = planA2;
  acc.planB = planB2;
  acc.structures = structures2;
  return acc;
}

/* Capture commune du premier echec : l'appelant garde failure et lit GetLastError
 * avant les distances et le kind. Ce helper ne pose rien et ne relit pas l'erreur. */
function OpexRailCaptureTrackFailure(failure, tiles, i, cur, kind, err, manhPrev, manhNext)
{
  failure.index <- i;
  failure.tile <- cur;
  failure.kind <- kind;
  failure.error <- err;
  failure.manh_prev <- manhPrev;
  failure.manh_next <- manhNext;
  /* Apres GetLastError : les lectures suivantes ne doivent pas ecraser err. */
  failure.is_buildable <- AITile.IsBuildable(cur) ? 1 : 0;
  failure.is_rail <- AIRail.IsRailTile(cur) ? 1 : 0;
  failure.is_station <- AIRail.IsRailStationTile(cur) ? 1 : 0;
  failure.is_road <- AIRoad.IsRoadTile(cur) ? 1 : 0;
  failure.is_water <- AITile.IsWaterTile(cur) ? 1 : 0;
  failure.owner_self <- (AITile.GetOwner(cur) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) ? 1 : 0;
  failure.slope <- AITile.GetSlope(cur);
  local dupIndex = -1;
  for (local j = 0; j < i; j++) {
    if (tiles[j] == cur) {
      dupIndex = j;
      break;
    }
  }
  failure.dup_index <- dupIndex;
}

/* Pose la voie sur les cases intermediaires. Les extremites sont les sorties de quai.
 * `structures` propage le kind retenu sous AITestMode : GetOtherTunnelEnd sur une paire
 * eloignee a pris un tunnel naturel a la place d'un pont (TRKFAIL, prototype 4/9 -> 7/9).
 * Tableau vide ou null = deduction classique, A* inchange.
 * `failure` optionnel : null (defaut) n'ecrit rien. Sinon, au premier segment refuse
 * seulement (cles neuves en <-) : index, tile, kind (rail|bridge|tunnel|connect),
 * error, manh_prev, manh_next, puis l'etat de `cur` apres l'echec
 * (is_buildable, is_rail, is_station, is_road, is_water, owner_self, slope,
 * dup_index). Ces lectures restent dans le `if` deja garde : sonde eteinte ou
 * echec deja enregistre, aucun appel. connect = BuildRail vrai mais
 * AreTilesConnected faux.
 * `options` optionnel (V199) : isDouble, trainLength, initialBudget, accounting, retrySearchCost. */
/* V296a : chaque commande reelle suspend le script au moins un tick ; poser tuile par tuile coutait
 * ~1 tick par tuile (1,36 M d'opcodes hors A* par ligne posee, 20/10). AIRail.BuildRail(from, tile, to)
 * pose d'une seule commande tout un alignement droit ou diagonal (CmdBuildRailroadTrack, qui fait le
 * meme CMD_BUILD_SINGLE_RAIL par tuile ; en mode test il echoue en bloc sur le premier obstacle, et un
 * echec ne suspend pas). Rend le dernier indice k >= i tel que tiles[i..k] forme un tel alignement avec
 * tiles[i - 1] et tiles[k + 1] (k <= len - 2 : ni la premiere ni la derniere tuile ne sont posees),
 * ou i si aucun alignement de 2 tuiles ou plus. Une tuile deja en rail coupe l'alignement : la pose
 * unitaire y echoue (ALREADY_BUILT) alors que la pose groupee la sauterait. */
function OpexRailTrackRunLastIndex(tiles, i)
{
  local n = tiles.len();
  if (i + 1 > n - 2) return i;
  local s1 = tiles[i] - tiles[i - 1];
  local s2 = tiles[i + 1] - tiles[i];
  if (s2 == -s1) return i;
  if (AIMap.DistanceManhattan(tiles[i - 1], tiles[i]) != 1 ||
      AIMap.DistanceManhattan(tiles[i], tiles[i + 1]) != 1) return i;
  if (AIRail.IsRailTile(tiles[i])) return i;
  // Chaque paire de pas vaut s1 + s2. Le pas precedent impose donc
  // le suivant, aussi bien en ligne droite que sur une diagonale.
  local pair = s1 + s2;
  local last = i;
  local limit = n - 1;
  for (local k = i + 1; k < limit; k++) {
    if (tiles[k + 1] - tiles[k - 1] != pair) break;
    if (AIRail.IsRailTile(tiles[k])) break;
    last = k;
  }
  return last;
}

function OpexRailLogTrackBatch(batch)
{
  if (batch == null || !DECISION_LOG || (batch.runs + batch.fallbacks + batch.mismatch) == 0) return;
  OpexDecide("V296A", "runs=" + batch.runs + " tiles=" + batch.tiles + " single=" + batch.single
             + " fallbacks=" + batch.fallbacks + " mismatch=" + batch.mismatch);
}

/* Diagnostic seulement : les appelants sont deja sous DECISION_LOG. Lire la
 * capture AVANT rollback, sans nouvelle commande ni lecture de GetLastError. */
function OpexRailPoseFailureFields(failure, tiles, planA, planB)
{
  local fields = " phase=build quote_passed=1";
  if (!("index" in failure)) return fields + " cmd=none";
  local i = failure.index;
  if (i < 1 || i + 1 >= tiles.len()) return fields + " cmd=unknown";
  local cmd = "BuildRail";
  if (failure.kind == "bridge") cmd = "BuildBridge";
  else if (failure.kind == "tunnel") cmd = "BuildTunnel";
  else if (failure.kind == "connect") cmd = "AreTilesConnected";
  return fields + " cmd=" + cmd
      + " prev=" + tiles[i - 1] + " cur=" + tiles[i] + " next=" + tiles[i + 1]
      + " lead_a=" + (tiles[i] == planA.lead ? 1 : 0)
      + " lead_b=" + (tiles[i] == planB.lead ? 1 : 0);
}

/* Journal d'un ouvrage de la voie 2 refuse a la pose (appele sous DECISION_LOG
 * seulement, erreur lue par l'appelant). ERR_AREA_NOT_CLEAR regroupe plusieurs
 * refus : par case de portee, span= donne occupant.proprietaire.drapeaux.hauteur
 * (proprietaire self / other / none ; drapeaux S signal, D depot, T gare,
 * B tete de pont, N tunnel, G voie 1 au sol, K sous un tablier de la voie 1,
 * - aucun) ; head_h : hauteurs max des deux tetes. */
function OpexRailSecondTrackPoseFailLog(ctx, tiles, structures, i, err)
{
  local candidate = ("candidate" in ctx) ? ctx.candidate : null;
  if (candidate == null) return;
  local cur = tiles[i];
  local next = tiles[i + 1];
  local ground = {};
  local decks = {};
  if (("primary" in ctx) && ctx.primary != null) {
    foreach (t in ctx.primary) ground[t] <- true;
    decks = OpexRailBridgeDecks(ctx.primary, null);
  }
  local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local kinds = "";
  local cells = "";
  local inT1 = 0;
  foreach (t in OpexRailSpanTiles(cur, next)) {
    local kind = OpexLongGoodsTileOccupantKind(t);
    kinds += (kinds == "" ? "" : ",") + kind;
    local owner = AITile.GetOwner(t);
    local who = (owner == me) ? "self" : ((owner < 0 || owner == AICompany.COMPANY_INVALID) ? "none" : "other");
    local flags = "";
    local tx = AIMap.GetTileX(t);
    local ty = AIMap.GetTileY(t);
    local around = [[1, 0], [-1, 0], [0, 1], [0, -1]];
    foreach (d in around) {
      local nx = tx + d[0];
      local ny = ty + d[1];
      if (nx < 0 || ny < 0 || nx >= AIMap.GetMapSizeX() || ny >= AIMap.GetMapSizeY()) continue;
      if (AIRail.GetSignalType(t, AIMap.GetTileIndex(nx, ny)) != AIRail.SIGNALTYPE_NONE) { flags += "S"; break; }
    }
    if (AIRail.IsRailDepotTile(t)) flags += "D";
    if (AIRail.IsRailStationTile(t)) flags += "T";
    if (AIBridge.IsBridgeTile(t)) flags += "B";
    if (AITunnel.IsTunnelTile(t)) flags += "N";
    if (t in ground) flags += "G";
    if (t in decks) flags += "K";
    if (flags == "") flags = "-";
    if ((t in ground) || (t in decks)) inT1++;
    cells += (cells == "" ? "" : ",") + kind + "." + who + "." + flags + ".h" + AITile.GetMaxHeight(t);
  }
  local headsInT1 = (((cur in ground) || (cur in decks)) ? 1 : 0) + (((next in ground) || (next in decks)) ? 1 : 0);
  local structKind = OpexRailStructIsTunnel(structures, cur, next) ? "tunnel" : "bridge";
  OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
      + " phase=pose_fail idx=" + i + " len2=" + tiles.len() + " from=" + cur + " to=" + next
      + " kind=" + structKind + " error=" + err + " span_kinds=" + (kinds == "" ? "none" : kinds)
      + " span_in_t1=" + inT1 + " heads_in_t1=" + headsInT1
      + " head_owner=" + AITile.GetOwner(cur) + "," + AITile.GetOwner(next)
      + " head_h=" + AITile.GetMaxHeight(cur) + "," + AITile.GetMaxHeight(next)
      + " span=" + (cells == "" ? "none" : cells));
}

/* rail_cross_guard : seule piece qui ne partage aucun bord de tuile avec `track`.
 * Table des bords : le nom de chaque RAILTRACK_<bord>_<bord> de l'API (ai_rail.hpp, TRACK_BIT_*
 * de track_type.h) donne les deux bords que la piece relie : X = NE,SW ; Y = NW,SE ;
 * UPPER = NW,NE ; LOWER = SW,SE ; LEFT = NW,SW ; RIGHT = NE,SE. Deux pieces sans bord commun
 * ne se relient pas ; les seules paires a bords disjoints sont X/Y, UPPER/LOWER et LEFT/RIGHT.
 * Toute autre piece partage un bord avec `track`. 0 si `track` n'est pas une piece unique. */
function OpexRailTrackDisjointPartner(track)
{
  if (track == AIRail.RAILTRACK_NE_SW) return AIRail.RAILTRACK_NW_SE;
  if (track == AIRail.RAILTRACK_NW_SE) return AIRail.RAILTRACK_NE_SW;
  if (track == AIRail.RAILTRACK_NW_NE) return AIRail.RAILTRACK_SW_SE;
  if (track == AIRail.RAILTRACK_SW_SE) return AIRail.RAILTRACK_NW_NE;
  if (track == AIRail.RAILTRACK_NW_SW) return AIRail.RAILTRACK_NE_SE;
  if (track == AIRail.RAILTRACK_NE_SE) return AIRail.RAILTRACK_NW_SW;
  return 0;
}

/* rail_cross_guard : la piece prev-cur-next (trois cases adjacentes) poserait-elle un
 * aiguillage sur un rail deja present ? Elle en pose un des qu'elle partage un bord avec une
 * piece deja presente sur la tuile, c.-a-d. des que la tuile porte une piece autre que la
 * voulue et sa partenaire a bords disjoints (OpexRailTrackDisjointPartner) : X sur Y, UPPER
 * sur LOWER, LEFT sur RIGHT restent permis ; sur une tuile qui porte deja deux pieces, toute
 * troisieme est refusee (les deux couvrent alors les quatre bords). Une piece deja presente
 * n'ajoute rien (issue de pose inchangee). Un seul GetRailTracks, sur une tuile de rail. */
function OpexRailCrossGuardPiece(prev, cur, next)
{
  if (!AIRail.IsRailTile(cur)) return false;
  local tracks = AIRail.GetRailTracks(cur);
  if (tracks == AIRail.RAILTRACK_INVALID) return false;
  local want = OpexRailDirTrackBit(prev, cur, next);
  if (want == 0 || (tracks & want) != 0) return false;
  return (tracks & ~(want | OpexRailTrackDisjointPartner(want))) != 0;
}

/* Meme garde sur tiles[i], sauf si le meme trace passe deja par cette tuile (bouts du trace,
 * tuile posee plus tot par cet appel, regreffe V233L) : c'est alors la ligne en cours.
 * Le parcours du trace n'a lieu que sur une piece refusee, donc rarement. */
function OpexRailCrossGuardBlocks(tiles, i)
{
  local cur = tiles[i];
  if (!OpexRailCrossGuardPiece(tiles[i - 1], cur, tiles[i + 1])) return false;
  if (tiles[0] == cur || tiles[tiles.len() - 1] == cur) return false;
  for (local k = 1; k < i; k++) {
    if (tiles[k] == cur) return false;
  }
  return true;
}

function OpexRailCrossGuardLog(where, tiles, i)
{
  if (!DECISION_LOG) return;
  local cur = tiles[i];
  OpexDecide("RAIL_CROSS_GUARD", "where=" + where + " action=refuse tile=" + AIMap.GetTileX(cur) + "," + AIMap.GetTileY(cur)
      + " tracks=" + AIRail.GetRailTracks(cur)
      + " want=" + OpexRailDirTrackBit(tiles[i - 1], cur, tiles[i + 1])
      + " owner=" + AITile.GetOwner(cur) + " index=" + i + " len=" + tiles.len());
}

function OpexBuildTrack(tiles, structures = null, failure = null, options = null)
{
  local failed = 0;
  // Voie 1 seulement. Lire le compteur du chantier sans en ouvrir un autre.
  // Transferer la reference pour que costs = null ferme bien le compteur avant la voie 2.
  local bill = failure != null && ("priceBill" in failure) ? (delete failure.priceBill) : null;
  local isDouble = (options != null && ("isDouble" in options)) ? options.isDouble : false;
  local batch = (!RAIL_BATCH_TRACE_MISMATCH)
      ? { runs = 0, tiles = 0, single = 0, fallbacks = 0, mismatch = 0, skipUntil = 0 } : null;
  /* rail_track_guard bit 1 : ce que la pose trouve deja a nous et ce qu'elle pose. */
  local guard = OpexRailTrackGuardOpen(tiles);
  local own = guard != null ? AICompany.ResolveCompanyID(AICompany.COMPANY_SELF) : null;

  local stop = tiles.len() - 1;
  for (local i = 1; i < stop; i++) {
    local prev = tiles[i - 1];
    local cur = tiles[i];
    local next = tiles[i + 1];
    local ok = false;
    /* rail_cross_guard : refus sans appel d'API, l'erreur du moteur serait celle d'un appel anterieur. */
    local crossRefused = false;
    if (batch != null && i > batch.skipUntil) {
      local last = OpexRailTrackRunLastIndex(tiles, i);
      if (last > i) {
        local to = tiles[last + 1];
        local hadRun = [];
        if (guard != null) {
          for (local k = i; k <= last; k++) hadRun.append(OpexRailTrackGuardBefore(guard, tiles, k, own));
        }
        if (AIRail.BuildRail(prev, cur, to)) {
          local k = i;
          while (k <= last && AIRail.AreTilesConnected(tiles[k - 1], tiles[k], tiles[k + 1])) k++;
          if (k > last) {
            if (guard != null) {
              for (local m = i; m <= last; m++) OpexRailTrackGuardAfter(guard, tiles, m, own, hadRun[m - i], true);
            }
            batch.runs++;
            batch.tiles += last - i + 1;
            i = last;
            continue;
          }
          /* Trace different du trace prevu : on defait la meme commande et on ne groupe plus. */
          AIRail.RemoveRail(prev, cur, to);
          batch.mismatch++;
          RAIL_BATCH_TRACE_MISMATCH = true;
          OpexRailLogTrackBatch(batch);
          batch = null;
        } else {
          /* Obstacle, argent, pente : la pose unitaire rejoue l'alignement et garde la gestion
           * d'echec existante (V199, capture de l'erreur). */
          batch.fallbacks++;
          batch.skipUntil = last;
        }
      } else {
        batch.single++;
      }
    }
    local had = guard != null ? OpexRailTrackGuardBefore(guard, tiles, i, own) : false;
    if (prev == next) {
      if (bill != null) bill.ordinary--;
      ok = true;                                   // aller-retour, rien a poser
    } else if (AIMap.DistanceManhattan(prev, cur) > 1) {
      ok = true;                                   // autre bout d'un franchissement deja pose
    } else if (AIMap.DistanceManhattan(cur, next) > 1) {
      local start = bill != null ? bill.meter.GetCosts() : 0;
      local plannedKind = OpexPlannedStructureKind(structures, cur, next);
      if (plannedKind == "tunnel" ||
          (plannedKind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
        ok = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
      } else {
        local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(cur, next) + 1);
        OpexBridgeSortBySpeed(bridges);
        ok = !bridges.IsEmpty() && AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
      }
      if (bill != null && ok) {
        bill.ordinary -= 2; // Les deux tetes figurent deja dans tiles.
        bill.span += AIMap.DistanceManhattan(cur, next) + 1;
        bill.works += bill.meter.GetCosts() - start;
      }
    } else if (OpexRailCrossGuardBlocks(tiles, i)) {
      /* Plan stocke ou carte changee depuis la recherche : pas d'aiguillage implicite sur un
       * rail deja la. Issue d'echec existante (V233L, capture, rollback de l'appelant). */
      OpexRailCrossGuardLog("pose", tiles, i);
      ok = false;
      crossRefused = true;
    } else {
      ok = AIRail.BuildRail(prev, cur, next);
      /* BuildRail peut repondre vrai sans dessiner la transition attendue. Pour les trois cases
       * adjacentes ou l'API autorise le predicat, la verification est immediate plutot que
       * reportee au seul test des sorties de gare. Ponts et tunnels n'acceptent pas ce predicat
       * (precondition de voisinage) et restent controles par les deux segments voisins. */
      if (ok && AIMap.DistanceManhattan(prev, cur) == 1 &&
          AIMap.DistanceManhattan(cur, next) == 1 &&
          !AIRail.AreTilesConnected(prev, cur, next)) {
        ok = false;
        /* failure null : un test, aucun appel en plus. L'erreur est lue avant Manhattan. */
        if (failure != null && !("index" in failure)) {
          local err = AIError.GetLastError();
          local manhPrev = AIMap.DistanceManhattan(prev, cur);
          local manhNext = AIMap.DistanceManhattan(cur, next);
          OpexRailCaptureTrackFailure(failure, tiles, i, cur, "connect", err, manhPrev, manhNext);
        }
      }
    }
    if (guard != null) OpexRailTrackGuardAfter(guard, tiles, i, own, had, ok);

    if (!ok) {
      /* V233L : un obstacle local sur la voie 2 ne jette pas la ligne.
       * Le detour reprend la meme greffe que le plan ; trois fois au plus.
       * Sans contexte, le comptage historique. */
      local repairAbandoned = false;
      local errNow = 0;
      local repairAllowed = options != null
          && ("repairContext" in options) && options.repairContext != null;
      if (repairAllowed) {
        errNow = crossRefused ? AIError.ERR_PRECONDITION_FAILED : AIError.GetLastError();
        /* Journal apres la lecture de l'erreur : la reparation recoit la meme erreur. */
        if (DECISION_LOG && prev != next && AIMap.DistanceManhattan(prev, cur) <= 1
            && AIMap.DistanceManhattan(cur, next) > 1) OpexRailSecondTrackPoseFailLog(options.repairContext, tiles, structures, i, errNow);
        local repaired = OpexLongGoodsRepairPoseFailure(options.repairContext, tiles, structures, i, cur, errNow);
        if (repaired != null && ("tiles" in repaired) && repaired.tiles != null) {
          local nextTiles = repaired.tiles;
          tiles.clear();
          foreach (t in nextTiles) tiles.append(t);
          stop = tiles.len() - 1;
          if (structures != null && ("structures" in repaired) && repaired.structures != null) {
            local nextStructs = repaired.structures;
            structures.clear();
            foreach (s in nextStructs) structures.append(s);
          }
          if (failure != null && ("index" in failure)) delete failure.index;
          i = repaired.restart - 1;
          if (batch != null) batch.skipUntil = i;
          continue;
        }
        if (repaired != null && ("giveUp" in repaired) && repaired.giveUp) repairAbandoned = true;
      }
      failed++;
      if (failure != null && !("index" in failure)) {
        local err = crossRefused ? AIError.ERR_PRECONDITION_FAILED : AIError.GetLastError();
        if (repairAbandoned) err = errNow;
        local manhPrev = AIMap.DistanceManhattan(prev, cur);
        local manhNext = AIMap.DistanceManhattan(cur, next);
        /* Meme predicat que la branche de pose, apres la capture de l'erreur. */
        local segmentKind = "rail";
        if (manhNext > 1) {
          local gapKind = OpexPlannedStructureKind(structures, cur, next);
          if (gapKind == "tunnel" ||
              (gapKind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
            segmentKind = "tunnel";
          } else {
            segmentKind = "bridge";
          }
        }
        OpexRailCaptureTrackFailure(failure, tiles, i, cur, segmentKind, err, manhPrev, manhNext);
      }
      // Tous les appelants refusent la pose des le premier echec non repare.
      if (repairAbandoned || (RAIL_BUILD_OPTIONS_MASK & 4) != 0) {
        OpexRailLogTrackBatch(batch);
        return failed;
      }
    }
  }

  if (bill != null && failed == 0) OpexRailPriceRecord(bill);
  OpexRailLogTrackBatch(batch);
  return failed;
}

/* C80 : Re-verification d'un trace de voie sous AITestMode pour le stock de traces.
 * Meme parcours que OpexBuildTrack mais SANS le controle AreTilesConnected,
 * car sous mode test les voies ne sont pas reellement posees sur la carte. */
function OpexTestRailTrack(tiles, structures = null)
{
  local testMode = AITestMode();
  local failed = 0;
  local firstSegment = null;
  local firstTile = null;
  for (local i = 1; i < tiles.len() - 1; i++) {
    local prev = tiles[i - 1];
    local cur = tiles[i];
    local next = tiles[i + 1];
    local ok = false;
    if (prev == next) {
      ok = true;                                   // aller-retour, rien a poser
    } else if (AIMap.DistanceManhattan(prev, cur) > 1) {
      ok = true;                                   // autre bout d'un franchissement deja pose
    } else if (AIMap.DistanceManhattan(cur, next) > 1) {
      local plannedKind = OpexPlannedStructureKind(structures, cur, next);
      if (plannedKind == "tunnel" ||
          (plannedKind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
        ok = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
      } else {
        local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(cur, next) + 1);
        OpexBridgeSortBySpeed(bridges);
        ok = !bridges.IsEmpty() && AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
      }
    } else if (OpexRailCrossGuardBlocks(tiles, i)) {
      OpexRailCrossGuardLog("stock_test", tiles, i);
      ok = false;
    } else {
      ok = AIRail.BuildRail(prev, cur, next);
    }
    if (!ok) {
      failed++;
      if (firstSegment == null) {
        firstTile = cur;
        firstSegment = prev + "-" + cur + "-" + next;
      }
    }
  }
  return { failed = failed, firstSegment = firstSegment, firstTile = firstTile };
}

/* Pose reelle seulement. Alias direct de meme cout que AIRail, surcharge
 * locale au doublement dans rail_second_depot.nut. AITestMode reste direct. */
OpexDepotPlacement <- AIRail;

/* Depot pres du depart. On pose l'aiguillage AVANT le batiment et on verifie la connectivite a
 * chaque etape : un appel qui renvoie "reussi" ne prouve pas que le resultat est raccorde. */
function OpexBuildDepot(tiles, forbidden = null, opt = null)
{
  if ((RAIL_DEPOT_PLACE & 1) != 0) return OpexRailTrackGuardNoteDepot(tiles, OpexBuildDepotPlaced(tiles, forbidden, opt));
  local res = OpexRailDepotLegacyFallback(tiles, forbidden, null, false);
  return OpexRailTrackGuardNoteDepot(tiles, res == null ? null : res.tile);
}

/* RAIL-TRACK2-DECK-GUARD (rail_track2_deck_guard, defaut 1). Ponts d'un trace : segments
 * tiles[i] -> tiles[i + 1] plus longs qu'une case et qui ne sont pas un tunnel, meme
 * predicat que OpexBuildTrack. Chaque pont rend ses cases sous le tablier (`deck`, sans les
 * tetes) et son axe. */
function OpexRailBridgeSegments(tiles, structures)
{
  local out = [];
  if (tiles == null) return out;
  for (local i = 0; i < tiles.len() - 1; i++) {
    local cur = tiles[i];
    local next = tiles[i + 1];
    local dist = AIMap.DistanceManhattan(cur, next);
    if (dist <= 1) continue;
    local kind = OpexPlannedStructureKind(structures, cur, next);
    if (kind == "tunnel" || (kind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) continue;
    local step = (next - cur) / dist;
    local deck = [];
    for (local k = 1; k < dist; k++) deck.append(cur + step * k);
    out.append({ index = i, from = cur, to = next, axisX = AIMap.GetTileY(cur) == AIMap.GetTileY(next),
                 deck = deck });
  }
  return out;
}

/* Cases qu'OpenTTD 15 refuse sous un tablier (CmdBuildBridge, CheckBuildAbove) parmi celles
 * que la ligne posera : quai (gare, hauteur pontable nulle par defaut), depot, tablier d'un
 * autre pont (IsBridgeAbove) et tete de pont de meme axe. La voie simple et l'entree de tunnel
 * restent permises. Valeur : "station", "depot", "deck", "head_x" ou "head_y". */
function OpexRailDeckBelowAdd(below, tiles, structures, plans, depot)
{
  foreach (p in plans) {
    if (p == null) continue;
    for (local i = 0; i < p.length; i++) below[p.anchor + p.step * i] <- "station";
  }
  foreach (seg in OpexRailBridgeSegments(tiles, structures)) {
    foreach (t in seg.deck) below[t] <- "deck";
    local head = seg.axisX ? "head_x" : "head_y";
    if (!(seg.from in below)) below[seg.from] <- head;
    if (!(seg.to in below)) below[seg.to] <- head;
  }
  if (depot != null) below[depot] <- "depot";
  return below;
}

/* Premier tablier de `segments` au-dessus d'une case refusee de `below`, ou null. */
function OpexRailDeckClash(segments, below)
{
  foreach (seg in segments) {
    foreach (t in seg.deck) {
      if (!(t in below)) continue;
      local kind = below[t];
      if ((kind == "head_x" && !seg.axisX) || (kind == "head_y" && seg.axisX)) continue;
      return { tile = t, kind = kind, index = seg.index, from = seg.from, to = seg.to };
    }
  }
  return null;
}

/* Controle de plan : tabliers de voie 2 au-dessus des quais A, B, A2, B2, des ponts de voie 1
 * ou du depot connu, et tabliers de voie 1 au-dessus des quais A2, B2 (poses apres eux). */
function OpexRailDeckPlanIssue(tiles, structures, planA, planB, tiles2, structures2, planA2, planB2, depot = null)
{
  local below = OpexRailDeckBelowAdd({}, tiles, structures, [planA, planB, planA2, planB2], depot);
  local clash = OpexRailDeckClash(OpexRailBridgeSegments(tiles2, structures2), below);
  if (clash != null) {
    clash.track <- 2;
    return clash;
  }
  local under2 = OpexRailDeckBelowAdd({}, null, null, [planA2, planB2], null);
  clash = OpexRailDeckClash(OpexRailBridgeSegments(tiles, structures), under2);
  if (clash != null) clash.track <- 1;
  return clash;
}

/* Controle (b) sur la carte reelle apres voie 1 et depot 1, avant l'achat des trains : chaque
 * pont et tunnel de voie 2 sous AITestMode, meme selection que OpexBuildTrack, puis le controle
 * de plan pour les quais A2/B2 encore virtuels. AIAccounting local : le cout simule ne compte
 * pas. Null si tout passe. */
function OpexRailFindSecondTrackStructureIssue(tiles, structures, planA, planB, tiles2, structures2, planA2, planB2, depot)
{
  {
    local shield = AIAccounting();
    local test = AITestMode();
    for (local i = 0; i < tiles2.len() - 1; i++) {
      local cur = tiles2[i];
      local next = tiles2[i + 1];
      local dist = AIMap.DistanceManhattan(cur, next);
      if (dist <= 1) continue;
      local kind = OpexPlannedStructureKind(structures2, cur, next);
      local ok = false;
      if (kind == "tunnel" || (kind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
        kind = "tunnel";
        ok = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
      } else {
        kind = "bridge";
        local bridges = AIBridgeList_Length(dist + 1);
        OpexBridgeSortBySpeed(bridges);
        ok = !bridges.IsEmpty() && AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
      }
      if (ok) continue;
      local error = AIError.GetLastError();
      /* L'argent manquant n'est pas un obstacle : la pose reelle suit le financement de la ligne. */
      if (error == AIError.ERR_NOT_ENOUGH_CASH) continue;
      return { track = 2, index = i, from = cur, to = next, kind = kind, error = error, tile = -1 };
    }
  }
  local clash = OpexRailDeckPlanIssue(tiles, structures, planA, planB, tiles2, structures2, planA2, planB2, depot);
  if (clash != null) clash.error <- -1;
  return clash;
}

/* Occupants des cases sous le tablier d'un pont de voie 2 (journal seul, DECISION_LOG) :
 * genre lu par OpexV233LOccupantKind, depot, quai, pont, et le depot 1 de la ligne. */
function OpexRailDeckOccupants(from, to, depot)
{
  local dist = AIMap.DistanceManhattan(from, to);
  if (dist <= 1) return "";
  local step = (to - from) / dist;
  local out = "";
  for (local k = 1; k < dist; k++) {
    local t = from + step * k;
    out += " t" + k + "=" + t + ":" + OpexLongGoodsTileOccupantKind(t)
        + ":dep" + (AIRail.IsRailDepotTile(t) ? 1 : 0)
        + ":stn" + (AIRail.IsRailStationTile(t) ? 1 : 0)
        + ":brg" + (AIBridge.IsBridgeTile(t) ? 1 : 0)
        + ":own" + ((AITile.GetOwner(t) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) ? 1 : 0)
        + ":dep1" + ((depot != null && t == depot) ? 1 : 0)
        + ":sig" + OpexRailDeckSignalCount(t)
        + ":trk" + AIRail.GetRailTracks(t)
        + ":slope" + AITile.GetSlope(t)
        + ":h" + AITile.GetMinHeight(t) + "-" + AITile.GetMaxHeight(t)
        + OpexRailDeckAboveLog(OpexRailDeckAbove(t));
  }
  out += " hfrom=" + AITile.GetMinHeight(from) + "-" + AITile.GetMaxHeight(from)
      + " hto=" + AITile.GetMinHeight(to) + "-" + AITile.GetMaxHeight(to);
  return out;
}

/* Journal seul : nombre de cotes de la case portant un signal. Un signal n'empeche pas un pont :
 * dans OpenTTD 15, CheckBuildAbove_Track accepte IsPlainRail, qui couvre RAIL_TILE_NORMAL et
 * RAIL_TILE_SIGNALS (mesure du rejeu 1337 : cases signalees acceptees au plan sous AITestMode).
 * Le refus err260 sous un tablier vient d'IsBridgeAbove (OpexRailDeckAbove). Les quatre voisins
 * sont les seuls fronts possibles d'un signal. */
function OpexRailDeckSignalCount(t)
{
  if (!AIRail.IsRailTile(t)) return 0;
  local n = 0;
  foreach (d in [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()]) {
    local front = t + d;
    if (!AIMap.IsValidTile(front)) continue;
    if (AIRail.GetSignalType(t, front) != AIRail.SIGNALTYPE_NONE) n++;
  }
  return n;
}

/* Journal seul : tete du tablier qui passe deja au-dessus de la case, ou null. CmdBuildBridge
 * refuse une case sous un autre tablier (IsBridgeAbove, ponts croises interdits) par
 * STR_ERROR_MUST_DEMOLISH_BRIDGE_FIRST, rendu en ERR_AREA_NOT_CLEAR (260) : c'est l'obstacle
 * nomme au rejeu 1337. Une tete de pont dont la portee couvre la case est au plus a
 * construction.max_bridge_length cases, sur l'un des deux axes (reglage du jeu). La recherche
 * continue apres une tete qui ne couvre pas la case : une tete d'axe croise peut etre dessous. */
function OpexRailDeckAbove(t)
{
  local maxLen = AIGameSettings.GetValue("construction.max_bridge_length");
  foreach (d in [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()]) {
    local cur = t;
    for (local k = 1; k <= maxLen; k++) {
      cur += d;
      if (!AIMap.IsValidTile(cur)) break;
      if (!AIBridge.IsBridgeTile(cur)) continue;
      local other = AIBridge.GetOtherBridgeEnd(cur);
      local span = AIMap.DistanceManhattan(cur, other);
      if (AIMap.DistanceManhattan(cur, t) < span && AIMap.DistanceManhattan(other, t) < span
          && AIMap.DistanceManhattan(cur, t) + AIMap.DistanceManhattan(other, t) == span) return cur;
    }
  }
  return null;
}

/* Journal seul : above, aboveHead (tete trouvee) et aboveOwn (proprietaire de la tete). */
function OpexRailDeckAboveLog(head)
{
  if (head == null) return ":above0";
  return ":above1:aboveHead" + head + ":aboveOwn" + AITile.GetOwner(head);
}

/* (b) Replanification unique de la voie 2 d'une ligne V233L apres un controle echoue, voie 1 et
 * depot 1 poses. Les quais A2/B2 restent ceux du premier plan, le depot 1 ayant ete place
 * hors de leurs couloirs. Remplace le trace si la seconde voie est valide et ne touche
 * pas le depot. */
function OpexRailDeckReplan(catalog, candidate, plan, depot)
{
  local planA = plan.planA;
  local planB = plan.planB;
  local remain = plan.iterationBudget - plan.iterations;
  if (remain < ATTEMPT_FLOOR) remain = ATTEMPT_FLOOR;
  local deadline = OPEX_TICK_NEVER;
  local saved = [];
  foreach (pair in [[planA, plan.planA2], [planB, plan.planB2]]) {
    local p = pair[0];
    saved.append({ had = ("parallels" in p), parallels = ("parallels" in p) ? p.parallels : null,
                   pending = ("pendingReturnEnd" in p) ? p.pendingReturnEnd : null });
    p.parallels <- [pair[1]];
    if ("pendingReturnEnd" in p) p.pendingReturnEnd = null;
  }
  local dual = OpexRailPlanLongDoubleTrack(catalog, candidate, planA, planB, plan.tiles, remain, deadline, plan.structures);
  local k = 0;
  foreach (p in [planA, planB]) {
    local s = saved[k++];
    if (s.had) p.parallels = s.parallels; else delete p.parallels;
    if ("pendingReturnEnd" in p) p.pendingReturnEnd = s.pending;
  }
  plan.iterations += dual.iterations;
  if (!dual.ok) return false;
  foreach (p in [dual.planA, dual.planB]) {
    if (p.station_exit == depot || p.lead == depot) return false;
    for (local i = 0; i < p.length; i++) if (p.anchor + p.step * i == depot) return false;
  }
  plan.tiles2 = dual.tiles;
  plan.planA2 = dual.planA;
  plan.planB2 = dual.planB;
  plan.structures2 = dual.structures;
  plan.doubleTiles = dual.tiles.len();
  return true;
}

/* rail_demolish_guard : ClearTile_Station appelle RemoveRailStation, qui retire TOUTE la partie
 * rail de la gare et non la seule tuile visee. Sous le reglage, une tuile de quai a nous n'est
 * jamais demolie : refus journalise, tuile notee dans RAIL_DEMOLISH_KEPT (deja la avant la
 * transaction) pour que le rollback ne la retire pas. */
/* Bit 2 : OpexRailDemolish ne deboise que des empreintes de gare avant BuildRailStation
 * (execution, V190, doublement, V233L) ; ses retours arriere ne retirent que nos voies, sans
 * arbre. Apres le deboisement d'une tuile boisee, si sa ville d'autorite refuse desormais, la
 * ramener avant la pose. Meme arite (2). */
function OpexRailDemolish(tile, where)
{
  local town = AITile.HasTreeOnTile(tile) ? AITile.GetTownAuthority(tile) : null;
  local done = OpexRailDemolishGuarded(tile, where);
  if (town != null && AITown.IsValidTown(town) && OpexRailPassengerSiteRefuses(town)) OpexRailPassengerSiteRestore(town, where);
  return done;
}

function OpexRailDemolishGuarded(tile, where)
{
  if (AIRail.IsRailStationTile(tile)
      && AITile.GetOwner(tile) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) {
    local station = AIStation.GetStationID(tile);
    RAIL_DEMOLISH_KEPT[tile] <- station;
    RAIL_DEMOLISH_REFUSED++;
    if (DECISION_LOG) OpexDecide("RAIL_DEMOLISH_GUARD", "where=" + where + " tile=" + tile + " station=" + station);
    return false;
  }
  /* Tuile qui n'est plus un quai a nous : une note ancienne ne doit pas proteger un quai futur. */
  if (tile in RAIL_DEMOLISH_KEPT) delete RAIL_DEMOLISH_KEPT[tile];
  return AITile.DemolishTile(tile);
}

/* rail_demolish_guard : un refus de la garde signale un plan perime (une case du plan est deja
 * un quai a nous). Le poseur ne tente alors pas BuildRailStation, qui construirait par-dessus
 * le quai d'une autre ligne, et prend son chemin d'echec de gare. Vrai si refus. */
function OpexRailDemolishAbort(where, refused)
{
  if (refused <= 0) return false;
  if (DECISION_LOG) OpexDecide("RAIL_DEMOLISH_GUARD", "where=" + where + " refused=" + refused + " action=abort");
  return true;
}

/* rail_demolish_guard : quai pose sans DemolishTile prealable (paire V233L posee d'un bloc) ;
 * noter ses tuiles de quai deja a nous avant la pose, pour le rollback. Rend leur nombre
 * : l'appelant le traite comme des refus de la garde. */
function OpexRailDemolishNotePlatform(platform)
{
  if (platform == null) return 0;
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local found = 0;
  for (local i = 0; i < platform.length; i++) {
    local t = platform.anchor + platform.step * i;
    if (AIRail.IsRailStationTile(t) && AITile.GetOwner(t) == own) {
      RAIL_DEMOLISH_KEPT[t] <- AIStation.GetStationID(t);
      found += 1;
    }
    else if (t in RAIL_DEMOLISH_KEPT) delete RAIL_DEMOLISH_KEPT[t];
  }
  return found;
}

/* Rollback d'une tuile de quai. Une tuile notee deja la avant la transaction (meme gare)
 * appartient a une autre ligne : elle reste (rail_demolish_guard). */
function OpexRailRollbackStationTile(t, where)
{
  if ((t in RAIL_DEMOLISH_KEPT)
      && AIStation.GetStationID(t) == RAIL_DEMOLISH_KEPT[t]) {
    if (DECISION_LOG) OpexDecide("RAIL_DEMOLISH_GUARD", "where=" + where + " tile=" + t
        + " station=" + RAIL_DEMOLISH_KEPT[t] + " rollback=keep");
    return false;
  }
  return AIRail.RemoveRailStationTileRectangle(t, t, false);
}

/* rail_track_guard bit 1 : registre de pose d'un chemin, cle faible du tableau `tiles` (le
 * registre ne retient pas le chemin ; deux poses qui se recouvrent dans le temps ont chacune le
 * sien, la reprise V233L modifie le tableau en place et garde le sien). Toujours tenu depuis
 * le 20/12 (rail_track_guard fige a 3). pre : tuile -> ce qu'elle portait deja a nous avant la pose ;
 * laid : tuiles posees par la transaction ; pieces : tuile deja la -> pieces [prev, next]
 * ajoutees par la transaction ; depots : depots construits par la transaction. */
function OpexRailTrackGuardRec(tiles)
{
  if (tiles == null) return null;
  foreach (e in RAIL_TRACK_TX) if (e.w == tiles) return e.rec;
  return null;
}

/* Nouveau registre pour une pose qui commence : celui d'une pose ancienne du meme chemin ne
 * doit pas faire passer pour neuve une voie devenue celle d'une ligne en service. Les
 * registres dont le chemin n'existe plus sont purges ici. Une reference faible relue dans un
 * conteneur est dereferencee par la VM (null une fois le chemin libere) : elle ne peut donc
 * pas servir de cle de table, d'ou une liste d'entrees { w = reference faible, rec }. */
function OpexRailTrackGuardOpen(tiles)
{
  local live = [];
  foreach (e in RAIL_TRACK_TX) if (e.w != null && e.w != tiles) live.append(e);
  RAIL_TRACK_TX.clear();
  RAIL_TRACK_TX.extend(live);
  local rec = { pre = {}, laid = {}, pieces = {}, depots = {} };
  RAIL_TRACK_TX.append({ w = tiles.weakref(), rec = rec });
  return rec;
}

/* Ce que la tuile porte a nous (rail, pont, tunnel, depot, gare), null sinon. */
function OpexRailTrackGuardKind(t, own)
{
  if (!AIMap.IsValidTile(t) || AITile.GetOwner(t) != own) return null;
  if (AIBridge.IsBridgeTile(t)) return "bridge";
  if (AITunnel.IsTunnelTile(t)) return "tunnel";
  if (AIRail.IsRailDepotTile(t)) return "depot";
  if (AIRail.IsRailStationTile(t)) return "station";
  if (AIRail.IsRailTile(t)) return "rail";
  return null;
}

function OpexRailTrackGuardNotePre(rec, t, own)
{
  if ((t in rec.laid) || (t in rec.pre)) return;
  local kind = OpexRailTrackGuardKind(t, own);
  if (kind != null) rec.pre[t] <- kind;
}

/* Avant la pose a l'index i. Rend vrai si la piece prev-cur-next etait deja la. */
function OpexRailTrackGuardBefore(rec, tiles, i, own)
{
  local prev = tiles[i - 1];
  local cur = tiles[i];
  local next = tiles[i + 1];
  if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) return false;
  OpexRailTrackGuardNotePre(rec, cur, own);
  if (AIMap.DistanceManhattan(cur, next) > 1) {
    OpexRailTrackGuardNotePre(rec, next, own);
    return false;
  }
  return (cur in rec.pre) && rec.pre[cur] == "rail" && AIRail.AreTilesConnected(prev, cur, next);
}

/* Apres la pose a l'index i (ok : la pose a reussi). */
function OpexRailTrackGuardAfter(rec, tiles, i, own, had, ok)
{
  local prev = tiles[i - 1];
  local cur = tiles[i];
  local next = tiles[i + 1];
  if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) return;
  if (AIMap.DistanceManhattan(cur, next) > 1) {
    if (!ok || (cur in rec.pre) || (next in rec.pre)) return;
    rec.laid[cur] <- true;
    rec.laid[next] <- true;
    return;
  }
  if (cur in rec.pre) {
    if (had || !AIRail.AreTilesConnected(prev, cur, next)) return;
    if (!(cur in rec.pieces)) rec.pieces[cur] <- [];
    rec.pieces[cur].append([prev, next]);
    return;
  }
  if (ok || OpexRailTrackGuardKind(cur, own) != null) rec.laid[cur] <- true;
}

function OpexRailTrackGuardLog(where, tile, kind, seen, action, removed = 0)
{
  if (!DECISION_LOG) return;
  OpexDecide("RAIL_TRACK_GUARD", "where=" + where + " tile=" + tile + " kind=" + kind
      + " seen=" + seen + " action=" + action + " removed=" + removed);
}


/* Une voie a nous en dehors de la transaction rejoint-elle encore la tete d'ouvrage `head` par
 * la case d'approche `a` ? Les gares sont exclues : un ouvrage qui part d'un quai le touche. */
function OpexRailTrackGuardJoined(a, head, own)
{
  if (!AIMap.IsValidTile(a) || AITile.GetOwner(a) != own || !AIRail.IsRailTile(a)
      || AIRail.IsRailStationTile(a)) return false;
  foreach (d in [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
                 AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)]) {
    local from = a + d;
    if (from != head && AIMap.IsValidTile(from) && AIRail.AreTilesConnected(from, a, head)) return true;
  }
  return false;
}

/* rail_track_guard bit 1 : retour arriere d'un chemin limite a la transaction. Tuile deja a nous
 * avant la pose : jamais demolie, seules les pieces ajoutees par la transaction sont retirees.
 * Tuile posee par la transaction : sa piece seule est retiree (RemoveRail, une piece posee
 * depuis par une autre ligne reste). Tuile jamais atteinte : intacte. Ouvrage : une tete deja la
 * protege tout l'ouvrage ; un ouvrage de la transaction qu'une autre voie rejoint reste aussi.
 * skip : tuiles a ne pas toucher (voie 1 protegee). given : registre du chemin quand `tiles` en
 * est une fenetre (reprise V233L). Sans registre : rien n'est touche. */
function OpexRailTrackGuardUndo(tiles, where, skip = null, given = null)
{
  if (tiles == null) return;
  local n = tiles.len();
  local rec = given != null ? given : OpexRailTrackGuardRec(tiles);
  if (rec == null) {
    if (DECISION_LOG) OpexDecide("RAIL_TRACK_GUARD", "where=" + where + " tiles=" + n + " action=norecord");
    return;
  }
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local heads = [];
  for (local i = 1; i < n - 1; i++) {
    local prev = tiles[i - 1];
    local cur = tiles[i];
    local next = tiles[i + 1];
    if (skip != null && (cur in skip)) continue;
    if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) continue;
    if (AIMap.DistanceManhattan(cur, next) > 1) {
      heads.append(i);
      continue;
    }
    local removed = 0;
    if (cur in rec.pieces) {
      foreach (p in rec.pieces[cur]) if (AIRail.RemoveRail(p[0], cur, p[1])) removed++;
      delete rec.pieces[cur];
    }
    if (cur in rec.laid) {
      AIRail.RemoveRail(prev, cur, next);
      delete rec.laid[cur];
      continue;
    }
    local kind = (cur in rec.pre) ? rec.pre[cur] : OpexRailTrackGuardKind(cur, own);
    if (kind == null) continue;
    if (kind != "station") OpexRailTrackGuardLog(where, cur, kind, (cur in rec.pre) ? "pre" : "unreached", "spare", removed);
  }
  foreach (i in heads) {
    local cur = tiles[i];
    local far = tiles[i + 1];
    local kind = OpexRailTrackGuardKind(cur, own);
    if (kind == null) continue;
    local preHead = (cur in rec.pre) || (far in rec.pre);
    if (preHead || !(cur in rec.laid)) {
      OpexRailTrackGuardLog(where, cur, kind, preHead ? "pre" : "unreached", "spare");
      continue;
    }
    if (OpexRailTrackGuardJoined(tiles[i - 1], cur, own)
        || (i + 2 < n && OpexRailTrackGuardJoined(tiles[i + 2], far, own))) {
      OpexRailTrackGuardLog(where, cur, kind, "joined", "spare");
      continue;
    }
    OpexRailDemolish(cur, where);
    delete rec.laid[cur];
    if (far in rec.laid) delete rec.laid[far];
  }
}

/* Depot rendu par OpexBuildDepot : construit par la transaction du chemin `tiles`. */
function OpexRailTrackGuardNoteDepot(tiles, depot)
{
  if (depot == null || tiles == null) return depot;
  local rec = OpexRailTrackGuardRec(tiles);
  if (rec == null) rec = OpexRailTrackGuardOpen(tiles);
  rec.depots[depot] <- true;
  /* Le raccord du depot sur sa case de devant est une piece de la transaction, d'un cote ou de
   * l'autre du trace : retirer une piece absente echoue sans effet. */
  local front = AIRail.GetRailDepotFrontTile(depot);
  for (local k = 1; k < tiles.len() - 1; k++) {
    if (tiles[k] != front) continue;
    if (!(front in rec.pieces)) rec.pieces[front] <- [];
    rec.pieces[front].append([tiles[k - 1], depot]);
    rec.pieces[front].append([depot, tiles[k + 1]]);
    break;
  }
  return depot;
}

/* Rollback d'un depot : sous le bit 1, seul un depot construit par la transaction du chemin
 * `tiles` est demoli. Vrai si l'appelant peut le demolir. */
function OpexRailTrackGuardDepotOk(tiles, depot, where)
{
  local rec = OpexRailTrackGuardRec(tiles);
  if (rec != null && (depot in rec.depots)) {
    delete rec.depots[depot];
    return true;
  }
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local mine = AIRail.IsRailDepotTile(depot) && AITile.GetOwner(depot) == own;
  if (mine) OpexRailTrackGuardLog(where, depot, "depot", rec == null ? "norecord" : "pre", "spare");
  return false;
}

/* Une tentative ratee apres la pose ne doit RIEN laisser sur la carte.
 *
 * Sans cela chaque echec abandonne deux gares et toute une voie : mesure du 2026-08-28, 28 gares
 * orphelines pour zero ligne. Le cout n'est pas que financier -- une gare sans transfert depuis
 * 50 jours coute -15 par mois de note d'autorite locale (docs/mecanique_jeu.md S7), donc les
 * ruines degradent activement la capacite a construire dans ces villes. */
function OpexRollback(tiles, planA, planB, depot, vehicles, site = "rollback")
{
  /* OpexBuildTrains ne demarre les convois qu'apres que TOUS leurs ordres sont poses. Si un
   * ordre echoue, ils sont donc encore vendables dans le depot et le rollback reste vraiment
   * atomique, y compris pour un nouveau quai joint. */
  if (vehicles != null) {
    foreach (vehicle in vehicles) {
      if (AIVehicle.IsValidVehicle(vehicle) && AIVehicle.IsStoppedInDepot(vehicle)) {
        AIVehicle.SellVehicle(vehicle);
      }
    }
  }
  if (depot != null && OpexRailTrackGuardDepotOk(tiles, depot, site)) AITile.DemolishTile(depot);
  if (planA != null) {
    for (local i = 0; i < planA.length; i++) {
      local t = planA.anchor + planA.step * i;
      if (AIRail.IsRailStationTile(t)) OpexRailRollbackStationTile(t, "rollback_a");
      else AITile.DemolishTile(planA.anchor + planA.step * i);
    }
    OpexLongGoodsRollbackBuiltPair(planA);
  }
  if (planB != null) {
    for (local i = 0; i < planB.length; i++) {
      local t = planB.anchor + planB.step * i;
      if (AIRail.IsRailStationTile(t)) OpexRailRollbackStationTile(t, "rollback_b");
      else AITile.DemolishTile(planB.anchor + planB.step * i);
    }
    OpexLongGoodsRollbackBuiltPair(planB);
  }
  OpexAirInvalidateSiteValidity();
  if (tiles == null) return;
  OpexRailTrackGuardUndo(tiles, site);
}

/* Journal RAIL-DEPOT uniquement sous rail_depot_place > 0 et canal journal actif (probes=258). */
function OpexRailDepotLog(lineId, tile, station, index, distPlatform, clearance, links = 2, reason = null, spacing = null, track = null)
{
  if (RAIL_DEPOT_PLACE <= 0 || !DECISION_LOG) return;
  local msg = "line=" + lineId
      + " tile=" + tile
      + " station=" + station
      + " index=" + index
      + " dist_platform=" + distPlatform
      + " clearance=" + clearance
      + " links=" + links;
  if (track != null && track != "") msg += " track=" + track;
  if (spacing != null) msg += " spacing=" + spacing;
  if (reason != null && reason != "") msg += " reason=" + reason;
  OpexDecide("RAIL_DEPOT", msg);
}

/* Journal RAIL_DEPOT_MID_SKIP lorsqu'aucun depot intermediaire n'est pose sous bit 8. */
function OpexRailDepotMidSkipLog(lineId, reason, routeLen, spacingD, track = null)
{
  if ((RAIL_DEPOT_PLACE & 8) == 0 || !DECISION_LOG) return;
  local msg = "line=" + lineId
      + " reason=" + reason
      + " len=" + routeLen
      + " D=" + spacingD;
  if (track != null && track != "") msg += " track=" + track;
  OpexDecide("RAIL_DEPOT_MID_SKIP", msg);
}

/* Degagement minimal de gorge (en tuiles depuis station_exit) :
 * - Un train tient dans platformLength tuiles (OpexBuildTrains impose trainLength <= platformLength * 16).
 * - +1 tuile simple avant l'aiguillage du depot pour le signal PBS d'approche (OpenTTD refuse un
 *   signal sur une tuile a TracksOverlap).
 * - En double voie a croisement (OpexConvertDoubleTrackToLoop) : 1 tuile de sortie droite +
 *   2 tuiles d'aiguillages (switchOut, switchIn) + 1 tuile PBS = 4 tuiles. */
function OpexRailDepotThroatClearance(platformLength, isDouble = false)
{
  local pLen = (platformLength != null && platformLength > 0) ? platformLength : 1;
  local minSingle = pLen + 1;
  local minDouble = isDouble ? (1 + 2 + 1) : 0;
  return minSingle > minDouble ? minSingle : minDouble;
}

/* Verification stricte avant tout AITile.DemolishTile sur une tuile candidate de depot :
 * ne touche jamais une maison, gare, route, voie, eau, pont ou tunnel. */
function OpexRailDepotCandidateSafe(tile)
{
  return AIMap.IsValidTile(tile)
      && AITile.IsBuildable(tile)
      && !AITile.IsHouseTile(tile)
      && !AITile.IsStationTile(tile)
      && !AITile.HasTransportType(tile, AITile.TRANSPORT_RAIL)
      && !AITile.HasTransportType(tile, AITile.TRANSPORT_ROAD)
      && !AITile.HasTransportType(tile, AITile.TRANSPORT_WATER)
      && !AIBridge.IsBridgeTile(tile)
      && !AITunnel.IsTunnelTile(tile);
}

/* Demolir uniquement des depots appartenant a la compagnie (rollback d'echec tardif). */
function OpexRailDepotDemolishExtras(depots)
{
  if (depots == null) return;
  local selfCompany = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  foreach (t in depots) {
    if (t != null && AIMap.IsValidTile(t) && AIRail.IsRailDepotTile(t)
        && AITile.GetOwner(t) == selfCompany) {
      AITile.DemolishTile(t);
    }
  }
}

/* Rayon de captage YAPF et espacement maximal continu entre depots sur voie signalisee PBS.
 * Sources OpenTTD 15.3 :
 *   YAPF_TILE_LENGTH = 100 (src/pathfinder/pathfinder_type.h:16)
 *   YAPF_TILE_CORNER_LENGTH = 71 (src/pathfinder/pathfinder_type.h:19)
 *   pf.yapf.maximum_go_to_depot_penalty, rail_curve45_penalty, rail_slope_penalty
 *   C_branch = p_curve45 + YAPF_TILE_LENGTH (un virage a 45 deg + entree sur la tuile depot)
 *   Deplacement quotidien exact (docs/mecanique_jeu.md, vehicle_base.h, train_cmd.cpp:4036-4061) :
 *     2 demi-ticks par tick * 74 ticks/jour = 148 appels/jour ;
 *     Train::GetAdvanceSpeed = floor(3 * v_max / 4) ; 16 * 192 = 3072 unites par tuile axiale.
 * Ne lit jamais vehicle.servint_trains (reglage PerCompany interdit via AIGameSettings). */
function OpexRailDepotSpacing(tiles, engineId, dir = 0)
{
  local yapfTileLength = 100; // YAPF_TILE_LENGTH (src/pathfinder/pathfinder_type.h:16)
  local yapfCornerLength = 71; // YAPF_TILE_CORNER_LENGTH (src/pathfinder/pathfinder_type.h:19)
  local pMax = AIGameSettings.IsValid("pf.yapf.maximum_go_to_depot_penalty")
      ? AIGameSettings.GetValue("pf.yapf.maximum_go_to_depot_penalty")
      : (20 * yapfTileLength);
  local pCurve45 = AIGameSettings.IsValid("pf.yapf.rail_curve45_penalty")
      ? AIGameSettings.GetValue("pf.yapf.rail_curve45_penalty")
      : yapfTileLength;
  local pSlope = AIGameSettings.IsValid("pf.yapf.rail_slope_penalty")
      ? AIGameSettings.GetValue("pf.yapf.rail_slope_penalty")
      : (2 * yapfTileLength);
  local cBranch = pCurve45 + yapfTileLength;
  local servicingOff = AIGameSettings.IsValid("difficulty.vehicle_breakdowns")
      && AIGameSettings.GetValue("difficulty.vehicle_breakdowns") == 0
      && AIGameSettings.IsValid("order.no_servicing_if_no_breakdowns")
      && AIGameSettings.GetValue("order.no_servicing_if_no_breakdowns") != 0;

  local sTiles = 0;
  local nCorners = 0;
  local nCurves = 0;
  local nSlopesAB = 0;
  local nSlopesBA = 0;
  if (tiles != null && tiles.len() >= 2) {
    local stepX = AIMap.GetTileIndex(1, 0);
    local stepY = AIMap.GetTileIndex(0, 1);
    for (local i = 1; i < tiles.len(); i++) {
      sTiles += AIMap.DistanceManhattan(tiles[i - 1], tiles[i]);
    }
    local havePrev = false;
    local prevStraight = true;
    for (local i = 1; i < tiles.len() - 1; i++) {
      local prev = tiles[i - 1];
      local cur = tiles[i];
      local next = tiles[i + 1];
      if (AIMap.DistanceManhattan(prev, cur) != 1 || AIMap.DistanceManhattan(cur, next) != 1) {
        havePrev = true;
        prevStraight = true;
        continue;
      }
      local dIn = cur - prev;
      local dOut = next - cur;
      local curStraight = (dIn == dOut);
      if (!curStraight) nCorners++;
      if (havePrev && prevStraight != curStraight) nCurves++;
      havePrev = true;
      prevStraight = curStraight;

      if (curStraight && AIRail.IsRailTile(cur)) {
        local s = AITile.GetSlope(cur);
        if (s != AITile.SLOPE_FLAT) {
          if ((dOut == stepX && s == AITile.SLOPE_SW)
              || (dOut == -stepX && s == AITile.SLOPE_NE)
              || (dOut == stepY && s == AITile.SLOPE_SE)
              || (dOut == -stepY && s == AITile.SLOPE_NW)) {
            nSlopesAB++;
          } else if ((dOut == stepX && s == AITile.SLOPE_NE)
              || (dOut == -stepX && s == AITile.SLOPE_SW)
              || (dOut == stepY && s == AITile.SLOPE_NW)
              || (dOut == -stepY && s == AITile.SLOPE_SE)) {
            nSlopesBA++;
          }
        }
      }
    }
  }
  local nSlopes = dir > 0 ? nSlopesAB : (dir < 0 ? nSlopesBA : (nSlopesAB > nSlopesBA ? nSlopesAB : nSlopesBA));
  local baseCost = yapfTileLength * sTiles - nCorners * (yapfTileLength - yapfCornerLength);
  local cMeanNum = baseCost + nCurves * pCurve45 + nSlopes * pSlope;
  local maxAxialRadius = (pMax > cBranch) ? ((pMax - cBranch) / yapfTileLength) : 0;
  local radius = (pMax > cBranch && sTiles > 0 && cMeanNum > 0)
      ? (((pMax - cBranch) * sTiles) / cMeanNum) : 0;
  if (radius > maxAxialRadius) radius = maxAxialRadius;

  local maxSpeed = (engineId != null && AIEngine.IsValidEngine(engineId))
      ? AIEngine.GetMaxSpeed(engineId) : 0;
  local progressPerDay = 2 * 74 * ((maxSpeed * 3) / 4); // 2 appels/tick * DAY_TICKS * floor(3v/4)
  local progressPerTile = 16 * 192; // TILE_SIZE * TILE_AXIAL_DISTANCE
  local dailyCeil = progressPerDay > 0
      ? ((progressPerDay + progressPerTile - 1) / progressPerTile) : 1;

  local spacingD = (radius > 0 && !servicingOff) ? (radius - dailyCeil) : 0;
  if (radius > 0 && !servicingOff && spacingD < 1) spacingD = 1;
  return { R = radius, D = spacingD, dailyCeil = dailyCeil, S = sTiles, nCorners = nCorners, nCurves = nCurves, nSlopes = nSlopes };
}

/* Recupere les quais paralleles d'un plan, sous bouclier AIAccounting car
 * OpexV190FindParallelPlatformPlans ouvre AITestMode sans bouclier. */
function OpexRailDepotFindParallels(plan)
{
  if (plan == null) return [];
  if (("parallels" in plan) && plan.parallels != null && plan.parallels.len() > 0) {
    return plan.parallels;
  }
  local cands = [];
  {
    local shield = AIAccounting();
    cands = OpexRailFindParallelPlatforms(plan);
  }
  return cands != null ? cands : [];
}

/* Cote signe (+1 ou -1) du quai plan2 par rapport au quai plan1, selon la
 * convention de OpexV190GetPerp (x = -side * dy, y = side * dx).
 * atEndB=true inverse la tangente pour obtenir le sens d'arrivee A -> B. */
function OpexRailDepotParallelSideFromPlan(plan1, plan2, atEndB = false)
{
  if (plan1 == null || plan2 == null) return 0;
  if (!("lead" in plan1) || !("station_exit" in plan1)
      || !("anchor" in plan1) || !("anchor" in plan2)) return 0;
  local dx = AIMap.GetTileX(plan1.lead) - AIMap.GetTileX(plan1.station_exit);
  local dy = AIMap.GetTileY(plan1.lead) - AIMap.GetTileY(plan1.station_exit);
  if (atEndB) {
    dx = -dx;
    dy = -dy;
  }
  local ox = AIMap.GetTileX(plan2.anchor) - AIMap.GetTileX(plan1.anchor);
  local oy = AIMap.GetTileY(plan2.anchor) - AIMap.GetTileY(plan1.anchor);
  local cross = dx * oy - dy * ox;
  return cross > 0 ? 1 : (cross < 0 ? -1 : 0);
}

/* Deduit le cote de la voie 2 depuis le plan retenu, la reservation V233L
 * (plan1.parallel) ou les quais paralleles candidats. */
function OpexRailDepotResolveSecondSide(plan1, plan2 = null, atEndB = false, preferredSide = 0)
{
  if (plan1 == null) return 0;
  if (plan2 != null) {
    local s = OpexRailDepotParallelSideFromPlan(plan1, plan2, atEndB);
    if (s != 0) return s;
  }
  if (("parallel" in plan1) && plan1.parallel != null) {
    local s = OpexRailDepotParallelSideFromPlan(plan1, plan1.parallel, atEndB);
    if (s != 0) return s;
  }
  local cands = OpexRailDepotFindParallels(plan1);
  local sameEnd = [];
  foreach (p in cands) {
    if (OpexSameStationEnd(p, plan1)) sameEnd.append(p);
  }
  local pool = sameEnd.len() > 0 ? sameEnd : cands;
  local hasPos = false;
  local hasNeg = false;
  local firstSide = 0;
  foreach (p in pool) {
    local s = OpexRailDepotParallelSideFromPlan(plan1, p, atEndB);
    if (s > 0) {
      hasPos = true;
      if (firstSide == 0) firstSide = 1;
    } else if (s < 0) {
      hasNeg = true;
      if (firstSide == 0) firstSide = -1;
    }
  }
  if (hasPos && !hasNeg) return 1;
  if (hasNeg && !hasPos) return -1;
  if (hasPos && hasNeg) return preferredSide != 0 ? preferredSide : firstSide;
  return 0;
}

/* Marque quai, sortie, lead et deux pas droits de lancement (OpexV233LCorridor). */
function OpexRailDepotMarkPlanCorridor(corridor, p2)
{
  if (p2 == null) return;
  for (local i = 0; i < p2.length; i++) {
    local t = p2.anchor + p2.step * i;
    if (AIMap.IsValidTile(t)) corridor[t] <- true;
  }
  if (("station_exit" in p2) && AIMap.IsValidTile(p2.station_exit)) {
    corridor[p2.station_exit] <- true;
  }
  if (("lead" in p2) && AIMap.IsValidTile(p2.lead)) {
    corridor[p2.lead] <- true;
    if ("station_exit" in p2) {
      local dx = AIMap.GetTileX(p2.lead) - AIMap.GetTileX(p2.station_exit);
      local dy = AIMap.GetTileY(p2.lead) - AIMap.GetTileY(p2.station_exit);
      if (dx * dx + dy * dy == 1) {
        local front = OpexRailOffsetTileChecked(p2.lead, dx, dy);
        local after = OpexRailOffsetTileChecked(p2.lead, 2 * dx, 2 * dy);
        if (front != null) corridor[front] <- true;
        if (after != null) corridor[after] <- true;
      }
    }
  }
}

/* Tuiles reservees a la voie 2 (trace existant, quais/lancements et bande
 * parallele de OpexV190TraceParallelTrack) a exclure de tout depot. */
function OpexRailDepotSecondTrackTiles(tiles, planA, planB, planA2 = null, planB2 = null, tiles2 = null, track2SideA = 0, track2SideB = 0)
{
  local corridor = {};
  if (tiles2 != null) {
    foreach (t in tiles2) {
      if (AIMap.IsValidTile(t)) corridor[t] <- true;
    }
  }
  if (planA2 != null) {
    OpexRailDepotMarkPlanCorridor(corridor, planA2);
  } else if (planA != null) {
    if (("parallel" in planA) && planA.parallel != null) {
      OpexRailDepotMarkPlanCorridor(corridor, planA.parallel);
    } else {
      foreach (p in OpexRailDepotFindParallels(planA)) {
        if (track2SideA == 0 || OpexRailDepotParallelSideFromPlan(planA, p, false) == track2SideA) {
          OpexRailDepotMarkPlanCorridor(corridor, p);
        }
      }
    }
  }
  if (planB2 != null) {
    OpexRailDepotMarkPlanCorridor(corridor, planB2);
  } else if (planB != null) {
    if (("parallel" in planB) && planB.parallel != null) {
      OpexRailDepotMarkPlanCorridor(corridor, planB.parallel);
    } else {
      foreach (p in OpexRailDepotFindParallels(planB)) {
        if (track2SideB == 0 || OpexRailDepotParallelSideFromPlan(planB, p, true) == track2SideB) {
          OpexRailDepotMarkPlanCorridor(corridor, p);
        }
      }
    }
  }
  if (tiles != null && tiles.len() >= 3) {
    local mid = tiles.len() / 2;
    for (local i = 1; i < tiles.len() - 1; i++) {
      local prev = tiles[i - 1];
      local cur = tiles[i];
      local next = tiles[i + 1];
      if (AIMap.DistanceManhattan(prev, cur) != 1 || AIMap.DistanceManhattan(cur, next) != 1) continue;
      if ((cur - prev) != (next - cur)) continue;
      local side = 0;
      if (track2SideA == track2SideB) {
        side = track2SideA;
      } else if (i <= mid) {
        side = track2SideA != 0 ? track2SideA : track2SideB;
      } else {
        side = track2SideB != 0 ? track2SideB : track2SideA;
      }
      if (side == 0) continue;
      local dx = AIMap.GetTileX(next) - AIMap.GetTileX(cur);
      local dy = AIMap.GetTileY(next) - AIMap.GetTileY(cur);
      local laneTile = OpexRailOffsetTileChecked(cur, -side * dy, side * dx);
      if (laneTile != null) corridor[laneTile] <- true;
    }
  }
  return corridor;
}

/* Protege la fenetre d'aiguillages de croisement aux deux gares (6 tuiles dans
 * OpexConvertDoubleTrackToLoop / OpexV190PlanDoubleTrack, jusqu'a 24 tuiles
 * dans OpexV233LRecoverSwitches). Ces fenetres historiques sont recopiees
 * ici pour proteger les memes sites (revue du 07/12, etape 32 P3-7). */
function OpexRailDepotProtectCrossovers(tiles, forbidden, clearA, clearB, existingDepot = null)
{
  if (tiles == null || forbidden == null || tiles.len() < 3) return;
  local last = tiles.len() - 1;
  local switchWindow = 6;   // fenetre de croisement OpexConvertDoubleTrackToLoop
  local recoverWindow = 24; // fenetre elargie OpexV233LRecoverSwitches
  local spanA = (clearA != null && clearA > switchWindow) ? clearA : switchWindow;
  local spanB = (clearB != null && clearB > switchWindow) ? clearB : switchWindow;
  if (existingDepot != null && AIMap.IsValidTile(existingDepot)) {
    local existingFront = AIRail.GetRailDepotFrontTile(existingDepot);
    local maxScan = recoverWindow < last ? recoverWindow : (last - 1);
    for (local k = 1; k <= maxScan; k++) {
      if (tiles[k] != existingFront && AIRail.IsRailTile(tiles[k]) && OpexTileTrackCount(tiles[k]) > 1) {
        if (k > spanA) spanA = k;
      }
      local idxB = last - k;
      if (idxB >= 1 && tiles[idxB] != existingFront && AIRail.IsRailTile(tiles[idxB]) && OpexTileTrackCount(tiles[idxB]) > 1) {
        if (k > spanB) spanB = k;
      }
    }
  }
  local endA = spanA < last ? spanA : (last - 1);
  for (local k = 1; k <= endA; k++) forbidden[tiles[k]] <- true;
  local startB = last - spanB;
  if (startB < 1) startB = 1;
  for (local k = startB; k < last; k++) forbidden[tiles[k]] <- true;
}

/* Determine le cote (+1 ou -1) oppose a l'autre voie sur une ancre droite.
 * Retourne 2 si les deux cotes sont bordes a distance <= 2 (portee d'aiguillage
 * OpexV181TryBuildSwitch). */
function OpexRailDepotOppositeSide(anchor, prev, next, preferredSide, otherTiles)
{
  local dx = AIMap.GetTileX(next) - AIMap.GetTileX(anchor);
  local dy = AIMap.GetTileY(next) - AIMap.GetTileY(anchor);
  if (dx * dx + dy * dy != 1) return preferredSide;
  if (otherTiles != null && otherTiles.len() > 0) {
    local pos1 = OpexRailOffsetTileChecked(anchor, -dy, dx);
    local pos2 = OpexRailOffsetTileChecked(anchor, -2 * dy, 2 * dx);
    local neg1 = OpexRailOffsetTileChecked(anchor, dy, -dx);
    local neg2 = OpexRailOffsetTileChecked(anchor, 2 * dy, -2 * dx);
    local nearPos = false;
    local nearNeg = false;
    local bestTile = null;
    local bestDist = -1;
    foreach (t in otherTiles) {
      if (t == pos1 || t == pos2) nearPos = true;
      if (t == neg1 || t == neg2) nearNeg = true;
      local d = AIMap.DistanceManhattan(anchor, t);
      if (bestDist < 0 || d < bestDist) {
        bestDist = d;
        bestTile = t;
      }
    }
    if (nearPos && nearNeg) return 2;
    if (nearPos) return -1;
    if (nearNeg) return 1;
    if (bestTile != null) {
      local ox = AIMap.GetTileX(bestTile) - AIMap.GetTileX(anchor);
      local oy = AIMap.GetTileY(bestTile) - AIMap.GetTileY(anchor);
      local cross = dx * oy - dy * ox;
      if (cross > 0) return -1;
      if (cross < 0) return 1;
    }
  }
  return preferredSide;
}

/* Vrai si la chaine de 4 tuiles adjacentes (t0, t1, t2, t3) forme un virage
 * a 90 degres entre t1 et t2 (interdit par pf.forbid_90_deg,
 * OpenTTD 15.3 src/table/track_data.h:36-43 _track_crosses_tracks).
 * Pour des pas unitaires sans demi-tour v1=t1-t0, v2=t2-t1, v3=t3-t2,
 * le croisement 90 degres equivaut exactement a v3 == -v1 (t3-t2 == t0-t1). */
function OpexRailDepotIs90Turn(t0, t1, t2, t3)
{
  if (!AIMap.IsValidTile(t0) || !AIMap.IsValidTile(t1)
      || !AIMap.IsValidTile(t2) || !AIMap.IsValidTile(t3)) return false;
  if (AIMap.DistanceManhattan(t0, t1) != 1
      || AIMap.DistanceManhattan(t1, t2) != 1
      || AIMap.DistanceManhattan(t2, t3) != 1) return false;
  if (t0 == t2 || t1 == t3) return false;
  local d01x = AIMap.GetTileX(t0) - AIMap.GetTileX(t1);
  local d01y = AIMap.GetTileY(t0) - AIMap.GetTileY(t1);
  local d23x = AIMap.GetTileX(t3) - AIMap.GetTileX(t2);
  local d23y = AIMap.GetTileY(t3) - AIMap.GetTileY(t2);
  return d01x == d23x && d01y == d23y;
}

/* rail_switch_no90=2 : vrai si toute piece deja posee qui prolonge (a -> b) forme un virage
 * a 90 degres avec (p, a, b). Gorge de terminus perpendiculaire (trains perdus de la porte B
 * multimodale du 01/12, 11 cas sur 16) : quai 2 -> tete du quai 1 par un aiguillage de
 * distance 1 (+x, -y, +x, sans 90 degres sur ses 4 tuiles), puis la voie 1 tourne aussitot
 * (+y) : -y puis +y, le quai 2 ne sort plus. Sans suite connue (voie pas encore posee,
 * pont), rien n'est refuse ; une seule suite droite suffit pour garder l'aiguillage. */
function OpexRailSwitchNextIs90(p, a, b)
{
  local found = false;
  foreach (d in [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1)]) {
    foreach (n in [b + d, b - d]) {
      if (n == a || !AIMap.IsValidTile(n)) continue;
      if (AIMap.DistanceManhattan(b, n) != 1) continue;
      if (!AIRail.AreTilesConnected(a, b, n)) continue;
      if (!OpexRailDepotIs90Turn(p, a, b, n)) return false;
      found = true;
    }
  }
  return found;
}

/* Pose un depot orthogonal sur l'ancre tiles[index], avec verification d'ancre interdite,
 * de securite terrain avant demolition, et sortie bidirectionnelle si demandee. */
function OpexRailDepotTryAtAnchor(tiles, index, routeSet, forbidden, requireStraight, requireBidirectional, enforceAnchorForbidden = true, sideOpt = null)
{
  local anchor = tiles[index];
  if (enforceAnchorForbidden && forbidden != null && (anchor in forbidden)) return null;
  if (!AIRail.IsRailTile(anchor) || AIRail.IsRailStationTile(anchor)
      || AIRail.IsRailDepotTile(anchor) || OpexTileTrackCount(anchor) != 1) return null;
  local prev = tiles[index - 1];
  local next = tiles[index + 1];
  if (AIMap.DistanceManhattan(prev, anchor) != 1 || AIMap.DistanceManhattan(anchor, next) != 1) return null;
  local straight = (anchor - prev) == (next - anchor);
  if (requireStraight && !straight) return null;
  if (!AIRail.AreTilesConnected(prev, anchor, next)) return null;
  if (AIRail.GetSignalType(anchor, prev) != AIRail.SIGNALTYPE_NONE
      || AIRail.GetSignalType(anchor, next) != AIRail.SIGNALTYPE_NONE) return null;

  local candidates = [];
  local leaveParallelFree = false;
  local wantSideResolved = 0;
  if (sideOpt != null) {
    local prefSide = ("wantSide" in sideOpt && sideOpt.wantSide != null) ? sideOpt.wantSide : 0;
    local otherTiles = ("otherTiles" in sideOpt) ? sideOpt.otherTiles : null;
    local strictSide = ("strictSide" in sideOpt && sideOpt.strictSide) ? true : false;
    leaveParallelFree = ("leaveParallelFree" in sideOpt && sideOpt.leaveParallelFree) ? true : false;
    if (straight) {
      local wantSide = OpexRailDepotOppositeSide(anchor, prev, next, prefSide, otherTiles);
      wantSideResolved = wantSide;
      if (wantSide == 2) {
        if (strictSide) return null;
      } else {
        local dx = AIMap.GetTileX(next) - AIMap.GetTileX(anchor);
        local dy = AIMap.GetTileY(next) - AIMap.GetTileY(anchor);
        local tilePos = OpexRailOffsetTileChecked(anchor, -dy, dx);
        local tileNeg = OpexRailOffsetTileChecked(anchor, dy, -dx);
        if (wantSide == 1) {
          candidates.append(tilePos);
          if (!strictSide) candidates.append(tileNeg);
        } else if (wantSide == -1) {
          candidates.append(tileNeg);
          if (!strictSide) candidates.append(tilePos);
        } else {
          candidates.append(tilePos);
          candidates.append(tileNeg);
        }
      }
    } else {
      local dxIn = AIMap.GetTileX(anchor) - AIMap.GetTileX(prev);
      local dyIn = AIMap.GetTileY(anchor) - AIMap.GetTileY(prev);
      local dxOut = AIMap.GetTileX(next) - AIMap.GetTileX(anchor);
      local dyOut = AIMap.GetTileY(next) - AIMap.GetTileY(anchor);
      local dirs = [[1, 0], [-1, 0], [0, 1], [0, -1]];
      local preferred = [];
      local other = [];
      foreach (d in dirs) {
        local cand = OpexRailOffsetTileChecked(anchor, d[0], d[1]);
        if (cand == null || cand == prev || cand == next) continue;
        local sideScore = (dxIn * d[1] - dyIn * d[0]) + (dxOut * d[1] - dyOut * d[0]);
        if (prefSide != 0 && sideScore * prefSide > 0) preferred.append(cand);
        else other.append(cand);
      }
      foreach (c in preferred) candidates.append(c);
      if (!(prefSide != 0 && strictSide)) {
        foreach (c in other) candidates.append(c);
      }
    }
  } else {
    local offsets = [
      AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
      AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1),
    ];
    foreach (offset in offsets) candidates.append(anchor + offset);
  }

  foreach (candidate in candidates) {
    if (candidate == null || !AIMap.IsValidTile(candidate) || AIMap.DistanceManhattan(anchor, candidate) != 1) continue;
    if (forbidden != null && (candidate in forbidden)) continue;
    if (routeSet != null && (candidate in routeSet)) continue;
    if (!OpexRailDepotCandidateSafe(candidate)) continue;
    if (leaveParallelFree && straight && wantSideResolved == 0) {
      local odx = AIMap.GetTileX(candidate) - AIMap.GetTileX(anchor);
      local ody = AIMap.GetTileY(candidate) - AIMap.GetTileY(anchor);
      local oppTile = OpexRailOffsetTileChecked(anchor, -odx, -ody);
      if (oppTile == null || !OpexRailDepotCandidateSafe(oppTile)) continue;
      if (routeSet != null && (oppTile in routeSet)) continue;
      if (forbidden != null && (oppTile in forbidden)) continue;
    }
    if (index >= 2 && OpexRailDepotIs90Turn(tiles[index - 2], prev, anchor, candidate)) continue;
    local nextTurn90 = (index + 2 < tiles.len())
        && OpexRailDepotIs90Turn(tiles[index + 2], next, anchor, candidate);
    if (requireBidirectional && nextTurn90) continue;
    local wantNext = (straight || requireBidirectional) && !nextTurn90;

    local testOk = false;
    {
      local shield = AIAccounting();
      local testMode = AITestMode();
      testOk = AIRail.BuildRailDepot(candidate, anchor)
          && AIRail.BuildRail(prev, anchor, candidate)
          && (!requireBidirectional || AIRail.BuildRail(next, anchor, candidate));
    }
    if (!testOk) continue;

    AITile.DemolishTile(candidate);
    local builtPrev = AIRail.BuildRail(prev, anchor, candidate)
        && AIRail.AreTilesConnected(prev, anchor, candidate);
    if (!builtPrev || !AIRail.AreTilesConnected(prev, anchor, next)) {
      AIRail.RemoveRail(prev, anchor, candidate);
      AIRail.BuildRail(prev, anchor, next);
      continue;
    }
    local builtNext = false;
    if (wantNext) {
      builtNext = AIRail.BuildRail(next, anchor, candidate)
          && AIRail.AreTilesConnected(next, anchor, candidate);
      if (requireBidirectional && !builtNext) {
        AIRail.RemoveRail(next, anchor, candidate);
        AIRail.RemoveRail(prev, anchor, candidate);
        AIRail.BuildRail(prev, anchor, next);
        continue;
      }
    }
    if (!AIRail.AreTilesConnected(prev, anchor, next)
        || !OpexDepotPlacement.BuildRailDepot(candidate, anchor)
        || AIRail.GetRailDepotFrontTile(candidate) != anchor
        || !AIRail.AreTilesConnected(prev, anchor, candidate)
        || (requireBidirectional && !AIRail.AreTilesConnected(next, anchor, candidate))) {
      if (AIRail.IsRailDepotTile(candidate)
          && AITile.GetOwner(candidate) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) {
        AITile.DemolishTile(candidate);
      }
      if (builtNext) AIRail.RemoveRail(next, anchor, candidate);
      AIRail.RemoveRail(prev, anchor, candidate);
      AIRail.BuildRail(prev, anchor, next);
      continue;
    }
    local links = (builtNext && AIRail.AreTilesConnected(next, anchor, candidate)) ? 2 : 1;
    return { tile = candidate, anchor = anchor, index = index, bidirectional = (links == 2), links = links };
  }
  return null;
}

/* P1-10 : pose directe ou repli a un raccord. Refuser les virages a 90 degres cote gare. */
function OpexRailDepotLegacyFallback(tiles, forbidden = null, reachCheck = null, fallback = true)
{
  if (tiles == null) return null;
  local tileCount = tiles.len();
  const DEPOT_MIN_ROUTE_TILES = 3; // Une ancre entre deux voisines, cote gare et cote ligne.
  if (tileCount < DEPOT_MIN_ROUTE_TILES) return null;
  local offsets = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
    AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1),
  ];
  local routeSet = {};
  foreach (routeTile in tiles) routeSet[routeTile] <- true;
  local selfCompany = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  for (local index = 1; index < tileCount - 1; index++) {
    local anchor = tiles[index];
    if (AIRail.IsRailStationTile(anchor) || !AIRail.IsRailTile(anchor)) continue;
    local stationSide = tiles[index - 1];
    local lineSide = tiles[index + 1];
    if (AIMap.DistanceManhattan(stationSide, anchor) != 1) continue;
    if (AIMap.DistanceManhattan(lineSide, anchor) != 1) continue;

    AIRail.BuildRail(stationSide, anchor, lineSide);
    if (!AIRail.AreTilesConnected(stationSide, anchor, lineSide)) continue;

    foreach (offset in offsets) {
      local candidate = anchor + offset;
      if (!AIMap.IsValidTile(candidate)) continue;
      if (forbidden != null && (candidate in forbidden)) continue;
      if (candidate in routeSet) continue;
      if (fallback ? !OpexRailDepotCandidateSafe(candidate)
                   : (AIRail.IsRailStationTile(candidate) || AIRail.IsRailDepotTile(candidate))) continue;
      // Ce depot ne raccorde que le cote gare.
      if (index >= 2 && OpexRailDepotIs90Turn(tiles[index - 2], stationSide, anchor, candidate)) continue;

      local testOk = false;
      {
        local shield = AIAccounting();
        local testMode = AITestMode();
        testOk = AIRail.BuildRailDepot(candidate, anchor);
      }
      if (!testOk) continue;

      AITile.DemolishTile(candidate);
      AIRail.BuildRail(stationSide, anchor, candidate);
      if (!AIRail.AreTilesConnected(stationSide, anchor, candidate) ||
          !AIRail.AreTilesConnected(stationSide, anchor, lineSide)) {
        AIRail.RemoveRail(stationSide, anchor, candidate);
        AIRail.BuildRail(stationSide, anchor, lineSide);
        continue;
      }
      if (!OpexDepotPlacement.BuildRailDepot(candidate, anchor) ||
          AIRail.GetRailDepotFrontTile(candidate) != anchor ||
          !AIRail.AreTilesConnected(stationSide, anchor, candidate)) {
        if (AIRail.IsRailDepotTile(candidate) && AITile.GetOwner(candidate) == selfCompany) {
          AITile.DemolishTile(candidate);
        }
        AIRail.RemoveRail(stationSide, anchor, candidate);
        AIRail.BuildRail(stationSide, anchor, lineSide);
        continue;
      }
      local legacy = { tile = candidate, anchor = anchor, index = index, bidirectional = false, links = 1 };
      if (reachCheck != null && !OpexRailDepotExitReachesBothEnds(candidate, tiles, reachCheck.other)) {
        if (DECISION_LOG) OpexDiagLog("RAIL_DEPOT_LEGACY_REACH refuse depot=" + candidate + " anchor=" + anchor);
        OpexRailDepotLegacyUndo(legacy, tiles);
        continue;
      }
      return legacy;
    }
  }
  return null;
}

/* DEPOT-LEGACY-REACH (30/11) : un depot a 1 raccord ne s'ouvre que vers stationSide. Sur une
 * seconde voie, sa sortie peut ne mener qu'a un quai en impasse : la rame doit faire demi-tour
 * et YAPF la marque perdue a chaque revision (dow35 G1 ligne 17, depot 25388).
 * Station d'un bout de ligne : celle du quai sur ou contre tiles[0] (resp. tiles[last]). */
function OpexRailDepotEndStation(endTile, innerTile)
{
  if (!AIMap.IsValidTile(endTile)) return null;
  if (AIRail.IsRailStationTile(endTile)) return AIStation.GetStationID(endTile);
  foreach (delta in [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()]) {
    local t = endTile + delta;
    if (t == innerTile || !AIMap.IsValidTile(t) || !AIRail.IsRailStationTile(t)) continue;
    if (!AICompany.IsMine(AITile.GetOwner(t))) continue;
    if (AIRail.AreTilesConnected(innerTile, endTile, t)) return AIStation.GetStationID(t);
  }
  return null;
}

/* Vrai si une rame sortant du depot entre, sans demi-tour, sur un quai de chacune des deux
 * stations de la ligne (n'importe quelle voie, traversees comprises). Stations introuvables :
 * pas de preuve possible, on garde le comportement historique (true).
 * Borne d'etats derivee du jeu : 6 pieces de voie par tuile x 2 sens, sur les tuiles des deux
 * voies (la voie parallele a au plus la longueur de `tiles` quand elle n'est pas fournie) plus
 * les quais possibles (station_spread) aux deux bouts de chaque voie. Epuisement = refus. */
function OpexRailDepotExitReachesBothEnds(depot, tiles, otherTiles = null)
{
  if (!AIMap.IsValidTile(depot) || !AIRail.IsRailDepotTile(depot)) return false;
  if (tiles == null || tiles.len() < 3) return false;
  local n = tiles.len() - 1;
  local stA = OpexRailDepotEndStation(tiles[0], tiles[1]);
  local stB = OpexRailDepotEndStation(tiles[n], tiles[n - 1]);
  if (stA == null || stB == null || stA == stB) return true;
  local orientedPieces = 6 * 2;
  local spread = AIGameSettings.IsValid("station.station_spread")
      ? AIGameSettings.GetValue("station.station_spread") : 0;
  local otherLen = (otherTiles != null) ? otherTiles.len() : tiles.len();
  local bound = orientedPieces * (tiles.len() + otherLen + 2 * 2 * spread);
  local reachedA = false, reachedB = false;
  local front = AIRail.GetRailDepotFrontTile(depot);
  local offsets = [1, -1, AIMap.GetMapSizeX(), -AIMap.GetMapSizeX()];
  local open = [{ prev = depot, cur = front, prior = 0 }], seen = {}, head = 0;
  while (head < open.len()) {
    if (head >= bound) return false;
    local s = open[head++], key = s.prev + ":" + s.cur + ":" + s.prior;
    if (key in seen) continue;
    seen.rawset(key, true);
    if (!AIMap.IsValidTile(s.cur) || !AICompany.IsMine(AITile.GetOwner(s.cur))) continue;
    if (AIRail.IsRailStationTile(s.cur)) {
      local st = AIStation.GetStationID(s.cur);
      if (st == stA) reachedA = true;
      if (st == stB) reachedB = true;
      if (reachedA && reachedB) return true;
    }
    if (AIBridge.IsBridgeTile(s.cur) || AITunnel.IsTunnelTile(s.cur)) {
      local other = AIBridge.IsBridgeTile(s.cur) ? AIBridge.GetOtherBridgeEnd(s.cur) : AITunnel.GetOtherTunnelEnd(s.cur);
      local span = AIMap.DistanceManhattan(s.cur, other);
      if (span <= 1) continue;
      local direction = (other - s.cur) / span;
      if (s.prev == s.cur - direction) open.append({ prev = s.cur, cur = other, prior = 0 });
      else if (s.prev == other) open.append({ prev = s.cur, cur = s.cur - direction, prior = 0 });
      continue;
    }
    foreach (delta in offsets) {
      local next = s.cur + delta;
      if (!AIMap.IsValidTile(next) || AIMap.DistanceManhattan(s.cur, next) != 1 || next == s.prev
          || (!AIRail.IsRailTile(next) && !AIBridge.IsBridgeTile(next) && !AITunnel.IsTunnelTile(next))) continue;
      if (!AIRail.AreTilesConnected(s.prev, s.cur, next)) continue;
      local bit = OpexSidingBit(s.prev, s.cur, next);
      if (bit == 0 || ((s.prior & 12) != 0 && (bit & 48) != 0) || ((s.prior & 48) != 0 && (bit & 12) != 0)) continue;
      open.append({ prev = s.cur, cur = next, prior = bit });
    }
  }
  return false;
}

/* Retire un depot pose par OpexRailDepotLegacyFallback et retablit la voie principale. */
function OpexRailDepotLegacyUndo(res, tiles)
{
  local stationSide = tiles[res.index - 1];
  local lineSide = tiles[res.index + 1];
  if (AIRail.IsRailDepotTile(res.tile)
      && AITile.GetOwner(res.tile) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)) {
    AITile.DemolishTile(res.tile);
  }
  AIRail.RemoveRail(stationSide, res.anchor, res.tile);
  AIRail.BuildRail(stationSide, res.anchor, lineSide);
}

function OpexBuildDepotPlaced(tiles, forbidden = null, opt = null)
{
  if (tiles == null || tiles.len() < 3) return null;
  local last = tiles.len() - 1;
  local isDouble = (opt != null && ("isDouble" in opt) && opt.isDouble) ? true : false;
  local clearance = (opt != null && ("clearance" in opt) && opt.clearance != null)
      ? opt.clearance
      : OpexRailDepotThroatClearance((opt != null && ("platformLength" in opt)) ? opt.platformLength : 1,
                                     isDouble);
  local clearanceB = (opt != null && ("clearanceB" in opt) && opt.clearanceB != null)
      ? opt.clearanceB : clearance;
  local wantSide = (opt != null && ("wantSide" in opt) && opt.wantSide != null) ? opt.wantSide : 0;
  local otherTiles = (opt != null && ("otherTiles" in opt)) ? opt.otherTiles : null;
  local corridor = (opt != null && ("corridor" in opt)) ? opt.corridor : null;

  local effForbidden = {};
  if (forbidden != null) {
    foreach (k, v in forbidden) effForbidden[k] <- v;
  }
  if (corridor != null) {
    foreach (k, v in corridor) effForbidden[k] <- v;
  }

  local routeSet = {};
  foreach (t in tiles) routeSet[t] <- true;

  local sideStrict = { wantSide = wantSide, otherTiles = otherTiles, strictSide = true };
  local sidePrefer = { wantSide = wantSide, otherTiles = otherTiles, strictSide = false };

  local res = null;
  local minIdx = clearance + 1;
  local maxIdx = last - clearanceB - 1;
  local fallbackStart = clearance < last ? clearance : (last - 1);
  local startAfterMax = (minIdx <= maxIdx) ? (maxIdx + 1) : minIdx;

  // Phase 1 : exiger deux raccords sans virage 90 deg sur toute la ligne (sideStrict puis sidePrefer).
  if (minIdx <= maxIdx) {
    for (local i = minIdx; i <= maxIdx && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, true, true, true, sideStrict);
    }
  }
  if (res == null && startAfterMax < last) {
    for (local i = startAfterMax; i < last && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, true, true, true, sideStrict);
    }
  }
  if (res == null && minIdx < last) {
    for (local i = minIdx; i < last && res == null; i++) {
      if ((tiles[i] - tiles[i - 1]) != (tiles[i + 1] - tiles[i])) {
        res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, true, true, sideStrict);
      }
    }
  }
  if (res == null) {
    for (local i = fallbackStart; i >= 1 && res == null; i--) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, true, true, sideStrict);
    }
  }
  if (res == null && minIdx <= maxIdx) {
    for (local i = minIdx; i <= maxIdx && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, true, true, true, sidePrefer);
    }
  }
  if (res == null && startAfterMax < last) {
    for (local i = startAfterMax; i < last && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, true, true, true, sidePrefer);
    }
  }
  if (res == null && minIdx < last) {
    for (local i = minIdx; i < last && res == null; i++) {
      if ((tiles[i] - tiles[i - 1]) != (tiles[i + 1] - tiles[i])) {
        res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, true, true, sidePrefer);
      }
    }
  }
  if (res == null) {
    for (local i = fallbackStart; i >= 1 && res == null; i--) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, true, true, sidePrefer);
    }
  }
  if (res == null && !isDouble) {
    for (local i = 1; i < last && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, true, false, sidePrefer);
    }
  }

  // Phase 2 : repli a 1 raccord si aucun site bidirectionnel n'existe sur la ligne.
  local fallbackReason = null;
  if (res == null && minIdx <= last - 1) {
    for (local i = minIdx; i < last && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, false, true, sidePrefer);
    }
    if (res != null && res.links == 1) fallbackReason = "no_bidir_site";
  }
  if (res == null) {
    for (local i = fallbackStart; i >= 1 && res == null; i--) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, false, true, sidePrefer);
    }
    if (res != null && res.links == 1) fallbackReason = "no_bidir_site";
  }
  if (res == null && !isDouble) {
    for (local i = 1; i < last && res == null; i++) {
      res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, effForbidden, false, false, false, sidePrefer);
    }
    if (res != null && res.links == 1) fallbackReason = "no_bidir_site";
  }
  if (res == null) {
    /* DEPOT-LEGACY-REACH : sur seconde voie, la sortie du depot doit mener aux deux bouts. */
    local reachCheck = isDouble ? { other = otherTiles } : null;
    res = OpexRailDepotLegacyFallback(tiles, effForbidden, reachCheck);
    if (res == null && !isDouble) res = OpexRailDepotLegacyFallback(tiles, forbidden);
    if (res != null) fallbackReason = "no_bidir_legacy";
  }

  if (res == null) return null;
  if (opt != null && ("out" in opt) && opt.out != null) {
    opt.out.tile <- res.tile;
    opt.out.anchor <- res.anchor;
    opt.out.index <- res.index;
    opt.out.distPlatform <- res.index;
    opt.out.clearance <- clearance;
    opt.out.links <- ("links" in res) ? res.links : (res.bidirectional ? 2 : 1);
    opt.out.reason <- fallbackReason;
  }
  return res.tile;
}

/* Retrouve l'index sur `tiles` de la tuile devant `depotTile` (utile quand le bit 1 est a 0). */
function OpexRailDepotFrontIndex(tiles, depotTile, fallbackIdx = 1)
{
  if (tiles == null || depotTile == null || !AIMap.IsValidTile(depotTile)
      || !AIRail.IsRailDepotTile(depotTile)) return fallbackIdx;
  local front = AIRail.GetRailDepotFrontTile(depotTile);
  if (!AIMap.IsValidTile(front)) return fallbackIdx;
  for (local i = 1; i < tiles.len() - 1; i++) {
    if (tiles[i] == front) return i;
  }
  return fallbackIdx;
}

/* Pose un second depot en approche de la gare B (hors gorge de B, dans la fenetre R),
 * bidirectionnel pour qu'un train arrivant de A puisse entrer sans traverser le quai B. */
function OpexBuildArrivalDepotB(tiles, forbidden, clearanceB, depotAIndex, depotATile, maxRadius, logOut = null, sideOpt = null, stationLabel = "B")
{
  if ((RAIL_DEPOT_PLACE & 2) == 0 || tiles == null || tiles.len() < 3) return null;
  local railType = AIRail.GetCurrentRailType();
  local need = AIRail.GetBuildCost(railType, AIRail.BT_DEPOT)
      + 2 * AIRail.GetBuildCost(railType, AIRail.BT_TRACK);
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < need) return null;

  local last = tiles.len() - 1;
  local startIdx = last - clearanceB - 1;
  local minIdx = (depotAIndex != null && depotAIndex >= 0) ? (depotAIndex + 1) : 1;
  if (maxRadius != null && maxRadius > 0 && startIdx - maxRadius > minIdx) {
    minIdx = startIdx - maxRadius;
  }
  if (startIdx < minIdx) return null;

  local routeSet = {};
  foreach (t in tiles) routeSet[t] <- true;
  local localForbidden = {};
  if (forbidden != null) {
    foreach (k, v in forbidden) localForbidden[k] <- v;
  }
  if (depotATile != null && AIMap.IsValidTile(depotATile)) {
    localForbidden[depotATile] <- true;
    local frontA = AIRail.GetRailDepotFrontTile(depotATile);
    if (AIMap.IsValidTile(frontA)) localForbidden[frontA] <- true;
  }
  local effSideOpt = sideOpt != null
      ? { wantSide = ("wantSide" in sideOpt ? sideOpt.wantSide : 0),
          otherTiles = ("otherTiles" in sideOpt ? sideOpt.otherTiles : null),
          strictSide = true }
      : null;

  for (local i = startIdx; i >= minIdx; i--) {
    local res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, localForbidden, true, true, true, effSideOpt);
    if (res != null) {
      if (logOut != null) {
        logOut.append({ tile = res.tile, station = stationLabel, index = res.index,
                        distPlatform = last - res.index, clearance = clearanceB,
                        links = res.links, reason = null });
      }
      return res;
    }
  }
  return null;
}

/* Verifie la presence d'un signal PBS en amont dans le rayon maxRadius sur le chemin `tiles`
 * parcouru dans le sens `dir` (+1: A->B, -1: B->A), sans PBS_ONEWAY a contre-sens entre les deux. */
function OpexRailDepotHasPrecedingPBS(tiles, index, dir, maxRadius)
{
  if (tiles == null || maxRadius <= 0 || (dir != 1 && dir != -1)) return false;
  local dist = 0;
  local s = index - dir;
  local prevTile = tiles[index];
  while (s >= 1 && s < tiles.len() - 1) {
    local cur = tiles[s];
    dist += AIMap.DistanceManhattan(prevTile, cur);
    if (dist > maxRadius) break;
    local upstream = tiles[s - dir];
    local downstream = tiles[s + dir];
    if (AIMap.DistanceManhattan(upstream, cur) == 1 && AIMap.DistanceManhattan(cur, downstream) == 1) {
      if (AIRail.GetSignalType(cur, downstream) == AIRail.SIGNALTYPE_PBS_ONEWAY) return false;
      local sig = AIRail.GetSignalType(cur, upstream);
      if (sig == AIRail.SIGNALTYPE_PBS || sig == AIRail.SIGNALTYPE_PBS_ONEWAY) return true;
    }
    prevTile = cur;
    s -= dir;
  }
  return false;
}

/* Retourne le type de signal present sur tiles[idx] (priorite a SIGNALTYPE_PBS_ONEWAY). */
function OpexRailDepotTileSignalKind(tiles, idx)
{
  if (tiles == null || idx <= 0 || idx >= tiles.len() - 1) return AIRail.SIGNALTYPE_NONE;
  local cur = tiles[idx];
  if (!AIRail.IsRailTile(cur)) return AIRail.SIGNALTYPE_NONE;
  local sigPrev = AIMap.DistanceManhattan(tiles[idx - 1], cur) == 1
      ? AIRail.GetSignalType(cur, tiles[idx - 1]) : AIRail.SIGNALTYPE_NONE;
  local sigNext = AIMap.DistanceManhattan(cur, tiles[idx + 1]) == 1
      ? AIRail.GetSignalType(cur, tiles[idx + 1]) : AIRail.SIGNALTYPE_NONE;
  if (sigPrev == AIRail.SIGNALTYPE_PBS_ONEWAY || sigNext == AIRail.SIGNALTYPE_PBS_ONEWAY) {
    return AIRail.SIGNALTYPE_PBS_ONEWAY;
  }
  if (sigPrev != AIRail.SIGNALTYPE_NONE) return sigPrev;
  if (sigNext != AIRail.SIGNALTYPE_NONE) return sigNext;
  return AIRail.SIGNALTYPE_NONE;
}

/* Refuse de placer un depot sur une tuile signalisee, a <= platformLength d'un signal,
 * dans un canton PBS_ONEWAY, ou entre un signal et sa gare / jonction protegee. */
function OpexRailDepotAnchorSafeFromSignals(tiles, index, platformLength)
{
  if (tiles == null || index <= 0 || index >= tiles.len() - 1) return false;
  if (OpexRailDepotTileSignalKind(tiles, index) != AIRail.SIGNALTYPE_NONE) return false;
  local pLen = (platformLength != null && platformLength > 0) ? platformLength : 1;
  local last = tiles.len() - 1;

  local leftKind = "station";
  local leftSigType = AIRail.SIGNALTYPE_NONE;
  local leftDist = 0;
  local prevT = tiles[index];
  for (local k = index - 1; k >= 1; k--) {
    local t = tiles[k];
    leftDist += AIMap.DistanceManhattan(prevT, t);
    prevT = t;
    local sig = OpexRailDepotTileSignalKind(tiles, k);
    if (sig != AIRail.SIGNALTYPE_NONE) {
      leftKind = "signal";
      leftSigType = sig;
      break;
    }
    if (AIRail.IsRailTile(t) && OpexTileTrackCount(t) > 1) {
      leftKind = "junction";
      break;
    }
  }

  local rightKind = "station";
  local rightSigType = AIRail.SIGNALTYPE_NONE;
  local rightDist = 0;
  prevT = tiles[index];
  for (local k = index + 1; k < last; k++) {
    local t = tiles[k];
    rightDist += AIMap.DistanceManhattan(prevT, t);
    prevT = t;
    local sig = OpexRailDepotTileSignalKind(tiles, k);
    if (sig != AIRail.SIGNALTYPE_NONE) {
      rightKind = "signal";
      rightSigType = sig;
      break;
    }
    if (AIRail.IsRailTile(t) && OpexTileTrackCount(t) > 1) {
      rightKind = "junction";
      break;
    }
  }

  if (leftKind != "signal" && rightKind != "signal") return true;
  if (leftKind == "signal" && (leftDist <= pLen || leftSigType == AIRail.SIGNALTYPE_PBS_ONEWAY)) return false;
  if (rightKind == "signal" && (rightDist <= pLen || rightSigType == AIRail.SIGNALTYPE_PBS_ONEWAY)) return false;
  if ((leftKind == "signal" && rightKind != "signal")
      || (rightKind == "signal" && leftKind != "signal")) return false;
  return true;
}

/* Vrai si la tuile d'ancre porte deja un depot orthogonal raccorde sur elle. */
function OpexRailDepotAnchorHasDepot(tile)
{
  if (!AIMap.IsValidTile(tile)) return false;
  local mapX = AIMap.GetMapSizeX();
  local offsets = [1, -1, mapX, -mapX];
  foreach (off in offsets) {
    local nb = tile + off;
    if (AIMap.IsValidTile(nb) && AIMap.DistanceManhattan(tile, nb) == 1
        && AIRail.IsRailDepotTile(nb) && AIRail.GetRailDepotFrontTile(nb) == tile) {
      return true;
    }
  }
  return false;
}

/* Pose des depots intermediaires tous les D tuiles (spacing.D) sur boucle PBS ou voie unique. */
function OpexRailDepotBuildIntermediate(tiles, dir, clearanceA, clearanceB, forbidden, spacing, depotStartIdx, depotEndIdx, logOut, lineId = -1, sideOpt = null, midOpt = null)
{
  local built = [];
  local requirePBS = (midOpt != null && ("requirePBS" in midOpt)) ? midOpt.requirePBS : true;
  local trackLabel = (midOpt != null && ("track" in midOpt)) ? midOpt.track : null;
  local pLen = (midOpt != null && ("platformLength" in midOpt) && midOpt.platformLength != null && midOpt.platformLength > 0)
      ? midOpt.platformLength : (clearanceA > 1 ? clearanceA - 1 : 1);
  local hasEndDepot = (midOpt != null && ("hasEndDepot" in midOpt)) ? midOpt.hasEndDepot : true;
  local diag = (midOpt != null && ("diag" in midOpt)) ? midOpt.diag : null;
  if (diag != null) {
    diag.reason <- "none";
    diag.existing <- 0;
  }

  if ((RAIL_DEPOT_PLACE & 8) == 0) return built;
  if (spacing == null || spacing.D <= 0 || spacing.R <= 0) {
    if (diag != null) diag.reason <- "servicing_off";
    return built;
  }
  if (tiles == null || tiles.len() < 5 || (dir != 1 && dir != -1)) {
    if (diag != null) diag.reason <- "too_short";
    return built;
  }
  local last = tiles.len() - 1;
  if (depotStartIdx < 1 || depotStartIdx >= last || depotEndIdx < 1 || depotEndIdx >= last) {
    if (diag != null) diag.reason <- "too_short";
    return built;
  }

  local cumDist = [0];
  for (local k = 1; k < tiles.len(); k++) {
    cumDist.append(cumDist[k - 1] + AIMap.DistanceManhattan(tiles[k - 1], tiles[k]));
  }
  local routeSet = {};
  foreach (t in tiles) routeSet[t] <- true;
  local localForbidden = {};
  if (forbidden != null) {
    foreach (k, v in forbidden) localForbidden[k] <- v;
  }

  local existingDists = [];
  for (local k = 1; k < last; k++) {
    if (k == depotStartIdx || k == depotEndIdx) continue;
    if (AIRail.IsRailTile(tiles[k]) && OpexTileTrackCount(tiles[k]) > 1
        && OpexRailDepotAnchorHasDepot(tiles[k])) {
      existingDists.append(cumDist[k]);
    }
  }
  if (diag != null) diag.existing <- existingDists.len();

  local wantSideA = (sideOpt != null && ("wantSide" in sideOpt) && sideOpt.wantSide != null) ? sideOpt.wantSide : 0;
  local wantSideB = (sideOpt != null && ("wantSideB" in sideOpt) && sideOpt.wantSideB != null) ? sideOpt.wantSideB : wantSideA;
  local otherTiles = (sideOpt != null && ("otherTiles" in sideOpt)) ? sideOpt.otherTiles : null;
  local leaveFree = (sideOpt != null && ("leaveParallelFree" in sideOpt) && sideOpt.leaveParallelFree) ? true : false;
  local lockedSide = 0;
  local midIdx = tiles.len() / 2;

  local railType = AIRail.GetCurrentRailType();
  local need = AIRail.GetBuildCost(railType, AIRail.BT_DEPOT)
      + 2 * AIRail.GetBuildCost(railType, AIRail.BT_TRACK);
  local lastDepotDist = cumDist[depotStartIdx];
  local endDepotDist = cumDist[depotEndIdx];
  local eligibleSlots = 0;
  local signalBlocked = 0;
  local triedAnchors = 0;
  local cashStopped = false;

  for (local i = depotStartIdx + dir; dir > 0 ? i < depotEndIdx : i > depotEndIdx; i += dir) {
    if (i <= clearanceA || i >= last - clearanceB) continue;
    local dStart = dir > 0 ? (cumDist[i] - lastDepotDist) : (lastDepotDist - cumDist[i]);
    local dEnd = dir > 0 ? (endDepotDist - cumDist[i]) : (cumDist[i] - endDepotDist);
    if (dStart < spacing.D || (hasEndDepot && dEnd < spacing.D)) continue;

    local nearExisting = false;
    foreach (ed in existingDists) {
      local gap = cumDist[i] - ed;
      if (gap < 0) gap = -gap;
      if (gap < spacing.D) {
        nearExisting = true;
        break;
      }
    }
    if (nearExisting) continue;

    eligibleSlots++;
    if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < need) {
      cashStopped = true;
      break;
    }
    if (requirePBS) {
      if (!OpexRailDepotHasPrecedingPBS(tiles, i, dir, spacing.R)) {
        signalBlocked++;
        continue;
      }
    } else {
      if (!OpexRailDepotAnchorSafeFromSignals(tiles, i, pLen)) {
        signalBlocked++;
        continue;
      }
    }
    triedAnchors++;

    local anchorWantSide = lockedSide != 0 ? lockedSide
        : ((wantSideA == wantSideB) ? wantSideA
           : (i <= midIdx ? (wantSideA != 0 ? wantSideA : wantSideB)
                          : (wantSideB != 0 ? wantSideB : wantSideA)));
    local effSideOpt = sideOpt != null
        ? { wantSide = anchorWantSide,
            otherTiles = otherTiles,
            strictSide = true,
            leaveParallelFree = (leaveFree && anchorWantSide == 0) }
        : null;

    local res = OpexRailDepotTryAtAnchor(tiles, i, routeSet, localForbidden, true, true, true, effSideOpt);
    if (res != null) {
      lastDepotDist = cumDist[i];
      if (leaveFree && lockedSide == 0) {
        local dx = AIMap.GetTileX(tiles[i + 1]) - AIMap.GetTileX(tiles[i]);
        local dy = AIMap.GetTileY(tiles[i + 1]) - AIMap.GetTileY(tiles[i]);
        local ox = AIMap.GetTileX(res.tile) - AIMap.GetTileX(tiles[i]);
        local oy = AIMap.GetTileY(res.tile) - AIMap.GetTileY(tiles[i]);
        local cross = dx * oy - dy * ox;
        if (cross > 0) lockedSide = 1;
        else if (cross < 0) lockedSide = -1;
      }
      localForbidden[res.tile] <- true;
      localForbidden[res.anchor] <- true;
      built.append(res.tile);
      local distA = res.index;
      local distB = last - res.index;
      local nearDist = distA <= distB ? distA : distB;
      local nearClear = distA <= distB ? clearanceA : clearanceB;
      if (lineId >= 0) {
        OpexRailDepotLog(lineId, res.tile, "mid", res.index, nearDist, nearClear, res.links, null, spacing.D, trackLabel);
      } else if (logOut != null) {
        logOut.append({ tile = res.tile, station = "mid", index = res.index,
                        distPlatform = nearDist, clearance = nearClear,
                        links = res.links, reason = null, spacing = spacing.D, track = trackLabel });
      }
    }
  }
  if (diag != null) {
    if (built.len() > 0) diag.reason <- "ok";
    else if (eligibleSlots == 0) diag.reason <- "too_short";
    else if (cashStopped && triedAnchors == 0 && signalBlocked == 0) diag.reason <- "cash";
    else if (triedAnchors == 0 && signalBlocked > 0) diag.reason <- requirePBS ? "no_pbs" : "signal_block";
    else diag.reason <- "no_site";
  }
  return built;
}

/* Pose un depot lateral sur un evitement (appele apres commit V284/RAIL-DENSIFY). */
function OpexRailDepotBuildOnSiding(line, sd)
{
  if ((RAIL_DEPOT_PLACE & 4) == 0 || line == null || sd == null) return false;
  if (!OpexRailDepotCandidateSafe(sd.tile)) return false;
  if (!AIRail.IsRailTile(sd.front) || AIRail.IsRailStationTile(sd.front)
      || AIRail.IsRailDepotTile(sd.front) || OpexTileTrackCount(sd.front) != 1) return false;
  local railType = AIRail.GetCurrentRailType();
  local need = AIRail.GetBuildCost(railType, AIRail.BT_DEPOT)
      + 2 * AIRail.GetBuildCost(railType, AIRail.BT_TRACK);
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < need) return false;

  local testOk = false;
  {
    local shield = AIAccounting();
    local testMode = AITestMode();
    testOk = AIRail.BuildRailDepot(sd.tile, sd.front)
        && AIRail.BuildRail(sd.prev, sd.front, sd.tile)
        && AIRail.BuildRail(sd.next, sd.front, sd.tile);
  }
  if (!testOk) return false;

  local builtOut = AIRail.BuildRail(sd.prev, sd.front, sd.tile)
      && AIRail.AreTilesConnected(sd.prev, sd.front, sd.tile);
  if (!builtOut) {
    AIRail.RemoveRail(sd.prev, sd.front, sd.tile);
    return false;
  }
  local builtIn = AIRail.BuildRail(sd.next, sd.front, sd.tile)
      && AIRail.AreTilesConnected(sd.next, sd.front, sd.tile);
  if (!builtIn) {
    AIRail.RemoveRail(sd.next, sd.front, sd.tile);
    AIRail.RemoveRail(sd.prev, sd.front, sd.tile);
    return false;
  }
  if (!AIRail.BuildRailDepot(sd.tile, sd.front)
      || AIRail.GetRailDepotFrontTile(sd.tile) != sd.front) {
    AIRail.RemoveRail(sd.next, sd.front, sd.tile);
    AIRail.RemoveRail(sd.prev, sd.front, sd.tile);
    return false;
  }
  local sidingLinks = (AIRail.AreTilesConnected(sd.prev, sd.front, sd.tile)
      && AIRail.AreTilesConnected(sd.next, sd.front, sd.tile)) ? 2 : 1;
  OpexRailDepotLog(line.lineId, sd.tile, "siding", sd.index, sd.distPlatform, sd.clearance,
      sidingLinks, sidingLinks == 1 ? "siding_unidir" : null);
  return true;
}

/* V163 : prix des wagons du second cargo d'une ligne ou d'un candidat (0 sans second cargo). */
function OpexRailSecondaryWagonsPrice(catalog, line)
{
  if (!("wagons2" in line) || line.wagons2 <= 0 || !("cargo2" in line)) return 0;
  if (!(line.cargo2 in catalog.wagonByCargo)) return 0;
  return line.wagons2 * catalog.wagonByCargo[line.cargo2].price;
}

/* V163 : (cargo2, wagons2) a passer a OpexBuildTrains pour une ligne ou un candidat. */
function OpexRailSecondaryCargo(line)
{
  return (("wagons2" in line) && line.wagons2 > 0 && ("cargo2" in line)) ? line.cargo2 : -1;
}
function OpexRailSecondaryWagons(line)
{
  return (("wagons2" in line) && line.wagons2 > 0 && ("cargo2" in line)) ? line.wagons2 : 0;
}

/* V301 : le wagon `car` (dernier de rollbackVehicles, pas encore attache) ne tient pas ; la rame
 * garde ses `kept` wagons. Le wagon isole est vendu et retire de la liste de rollback. */
function OpexRailTrimExcessWagon(car, rollbackVehicles, planned, kept, locoLength, limit)
{
  local err = AIError.GetLastError();
  if (rollbackVehicles.len() > 0 && rollbackVehicles[rollbackVehicles.len() - 1] == car) rollbackVehicles.pop();
  AIVehicle.SellVehicle(car);
  if (DECISION_LOG) {
    OpexDecide("V301_TRIM", "wagons=" + planned + "->" + kept + " loco_len=" + locoLength + " limit=" + limit
               + " err=" + err);
  }
}

function OpexBuildTrains(catalog, cargo, kind, depotTile, exitA, exitB, wanted, loco, wagons, platformLength, startVehicles = true,
                         cargo2 = -1, wagons2 = 0)
{
  local wagon = catalog.wagonByCargo[cargo];
  /* V163 : wagons du second cargo, attaches derriere ceux du premier dans la meme rame. */
  local wagon2 = (wagons2 > 0 && (cargo2 in catalog.wagonByCargo)) ? catalog.wagonByCargo[cargo2] : null;
  if (wagon2 == null) wagons2 = 0;
  local built = 0;
  local vehicles = [];          // locomotives tete : identite persistante de la ligne
  local rollbackVehicles = [];  // tete ET wagons isoles : cleanup atomique si MoveWagon echoue
  local lastError = 0;
  local diag = null;
  local measuredLength = 0;
  local measuredLocoLength = 0;
  local measuredWagonLength = 0;
  /* OpexRailNominalMaxWagons(p) = 2*p-1 donne, avec les mesures vanilla 8/16 + 8/16,
   * 8 + (2*p-1)*8 = p*16. Le constructeur applique exactement cette limite, puis mesure chaque
   * vehicule reel pour que ni une locomotive ni un wagon NewGRF plus long ne rende le modele plus
   * optimiste que le quai bati. */
  local nominalMaxWagons = OpexRailNominalMaxWagons(platformLength);
  local trainLengthLimit = platformLength * 16;
  if (wagons < 1 || wagons + wagons2 > nominalMaxWagons || trainLengthLimit < 1) {
    return { built = 0, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
             failed = true, failure = "LENGTH", error = 0, diag = diag };
  }
  /* Ordres de chargement : pour le fret (sens unique), seule la source attend le plein chargement.
   * Pour les passagers, plein chargement aux deux bouts (patron trAIns).
   * Le puits fret reste a OF_NONE : C53_ORDER_NOLOAD est fige a false. */
  local nonstopFlag = AIOrder.OF_NON_STOP_INTERMEDIATE;
  local flagsA = AIOrder.OF_FULL_LOAD_ANY | nonstopFlag;
  local flagsB = ((kind == "freight") ? AIOrder.OF_NONE : AIOrder.OF_FULL_LOAD_ANY) | nonstopFlag;
  for (local i = 0; i < wanted; i++) {
    local train = AIVehicle.BuildVehicle(depotTile, loco.id);
    if (!AIVehicle.IsValidVehicle(train)) {
      lastError = AIError.GetLastError();
      /* Diagnostic minimal au moment exact de l'echec : c'est moins cher que de deviner. */
      local testOk = 0;
      {
        /* Meme bouclier que dans OpexBuildDepot : ce sondage ne doit rien laisser dans la
         * comptabilite du caller, sans quoi un echec de convoi facturerait une loco fantome. */
        local shield = AIAccounting();
        local probe = AITestMode();
        testOk = AIVehicle.BuildVehicle(depotTile, loco.id) != null ? 1 : 0;
      }
      diag = {
        railtype = AIRail.GetCurrentRailType(),
        isDepot = AIRail.IsRailDepotTile(depotTile) ? 1 : 0,
        buildable = AIEngine.IsBuildable(loco.id) ? 1 : 0,
        canRun = AIEngine.CanRunOnRail(loco.id, AIRail.GetCurrentRailType()) ? 1 : 0,
        price = loco.price,
        cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF),
        engineRail = AIEngine.GetRailType(loco.id),
        depotRail = AIRail.GetRailType(depotTile),
        vehType = AIEngine.GetVehicleType(loco.id),
        testOk = testOk,
      };
      /* Le chemin et les convois deja poses ont une valeur : apres le premier train, garder une
       * frequence moindre est preferable a jeter l'A* et toute la ligne. Seul l'echec du tout
       * premier train laisse la ligne sans service et doit declencher le rollback. */
      if (built == 0) {
        return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
                 failed = true, failure = "VEHICLE", error = lastError, diag = diag };
      }
      break;
    }
    /* Conserver le train avant les ordres : un echec d'ordre doit aussi pouvoir le vendre dans le
     * rollback, au lieu de laisser un depot impossible a demolir. */
    vehicles.append(train);
    rollbackVehicles.append(train);
    local trainLength = AIVehicle.GetLength(train);
    measuredLocoLength = trainLength;
    for (local w = 0; w < wagons + wagons2; w++) {
      local car = AIVehicle.BuildVehicle(depotTile, w < wagons ? wagon.id : wagon2.id);
      if (AIVehicle.IsValidVehicle(car)) {
        rollbackVehicles.append(car);
        local carLength = AIVehicle.GetLength(car);
        measuredWagonLength = carLength;
        /* Aucune longueur par moteur n'existe dans NoAI 15.3 : cette mesure porte donc sur les
         * vehicules reels, dans l'unite du moteur (1/16 de tuile). Elle verifie la formule qui a
         * donne `wagons` AVANT de lancer le train ; un NewGRF plus long ne peut pas deborder
         * silencieusement du quai. */
        if (trainLength + carLength > trainLengthLimit) {
          if (w > 0) {
            OpexRailTrimExcessWagon(car, rollbackVehicles, wagons + wagons2, w, measuredLocoLength, trainLengthLimit);
            break;
          }
          return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
                   failed = true, failure = "LENGTH", error = 0, diag = diag, trainLength = trainLength,
                   locoLength = measuredLocoLength, wagonLength = measuredWagonLength };
        }
        if (!AIVehicle.MoveWagon(car, 0, train, 0)) {
          if (w > 0 && AIError.GetLastError() == AIVehicle.ERR_VEHICLE_TOO_LONG) {
            OpexRailTrimExcessWagon(car, rollbackVehicles, wagons + wagons2, w, measuredLocoLength, trainLengthLimit);
            break;
          }
          return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
                   failed = true, failure = "WAGON", error = AIError.GetLastError(), diag = diag,
                   trainLength = trainLength, locoLength = measuredLocoLength,
                   wagonLength = measuredWagonLength };
        }
        trainLength += carLength;
      } else {
        local wagonError = AIError.GetLastError();
        /* RAIL-1999 : sous journal seul. can_run=0 : le wagon du catalogue n'est pas du type de voie
         * du depot, le moteur refuse l'achat quelle que soit la caisse. */
        if (DECISION_LOG) {
          local wagonId = w < wagons ? wagon.id : wagon2.id;
          local depotRail = AIRail.GetRailType(depotTile);
          OpexDecide("RAIL_WAGON_FAIL", "wagon=" + wagonId + " cargo=" + AIEngine.GetCargoType(wagonId)
              + " wagon_rail=" + AIEngine.GetRailType(wagonId) + " depot_rail=" + depotRail
              + " can_run=" + (AIEngine.CanRunOnRail(wagonId, depotRail) ? 1 : 0) + " err=" + wagonError
              + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
        }
        return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
                 failed = true, failure = "WAGON", error = wagonError, diag = diag,
                 trainLength = trainLength, locoLength = measuredLocoLength,
                 wagonLength = measuredWagonLength };
      }
    }
    measuredLength = trainLength;
    local okA = AIOrder.AppendOrder(train, exitA, flagsA);
    if (!okA) {
      return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
               failed = true, failure = "ORDER", error = AIError.GetLastError(), diag = diag };
    }
    local okB = AIOrder.AppendOrder(train, exitB, flagsB);
    if (!okB || AIOrder.GetOrderCount(train) != 2) {
      return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
               failed = true, failure = "ORDER", error = !okB ? AIError.GetLastError() : 0, diag = diag };
    }
    built++;
  }
  /* Pas de train lance avant que la transaction entiere soit certaine : voir OpexRollback.
   * La double voie construit un convoi par depot puis les demarre ensemble. */
  if (startVehicles) {
    local started = [];
    local startFailed = false;
    foreach (train in vehicles) {
      if (!AIVehicle.StartStopVehicle(train)) {
        startFailed = true;
        break;
      }
      started.append(train);
    }
    if (startFailed) {
      foreach (train in started) {
        AIVehicle.StartStopVehicle(train);
      }
      return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
               failed = true, failure = "START", error = AIError.GetLastError(), diag = diag,
               trainLength = measuredLength, locoLength = measuredLocoLength,
               wagonLength = measuredWagonLength };
    }
  }
  return { built = built, vehicles = vehicles, rollbackVehicles = rollbackVehicles,
           failed = false, failure = "", error = lastError, diag = diag, trainLength = measuredLength,
           locoLength = measuredLocoLength, wagonLength = measuredWagonLength };
}

/* Premier signal : PBS bidirectionnel devant le quai, pas un sens unique
 * au milieu (mecanique_jeu S12.2). GetSignalType(tile, front) : front est
 * la case vers laquelle le signal REGARDE. -1 = rien a poser (pas de rail). */
function OpexTryBuildSignal(tile, front)
{
  if (!AIMap.IsValidTile(tile) || !AIMap.IsValidTile(front)) return -1;
  if (AIMap.DistanceManhattan(tile, front) != 1) return -1;
  if (AIBridge.IsBridgeTile(tile) || AITunnel.IsTunnelTile(tile)) return -1;
  if (!AIRail.IsRailTile(tile)) return -1;
  if (AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile)) return -1;
  if (AIRail.GetSignalType(tile, front) != AIRail.SIGNALTYPE_NONE) return 1;
  if (AIRail.BuildSignal(tile, front, AIRail.SIGNALTYPE_PBS)) return 1;
  if (AIRail.BuildSignal(tile, front, AIRail.SIGNALTYPE_NORMAL_TWOWAY)) return 1;
  return 0;
}

function OpexTileTrackCount(tile)
{
  if (!AIRail.IsRailTile(tile) || AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile)) {
    return 0;
  }
  local tracks = AIRail.GetRailTracks(tile);
  if (tracks == AIRail.RAILTRACK_INVALID) return 0;
  local n = 0;
  if ((tracks & AIRail.RAILTRACK_NE_SW) != 0) n++;
  if ((tracks & AIRail.RAILTRACK_NW_SE) != 0) n++;
  if ((tracks & AIRail.RAILTRACK_NW_NE) != 0) n++;
  if ((tracks & AIRail.RAILTRACK_SW_SE) != 0) n++;
  if ((tracks & AIRail.RAILTRACK_NW_SW) != 0) n++;
  if ((tracks & AIRail.RAILTRACK_NE_SE) != 0) n++;
  return n;
}

function OpexAccountSignal(built, acc)
{
  if (built == 1) acc.ok++;
  else if (built == 0) acc.fail++;
}

/* Essaie les deux orientations d'un PBS. -1 = emplacement inutilisable (pont, gare, deja pose),
 * 0 = commande refusee, 1 = pose ou deja present. */
function OpexTryBuildSignalEither(tile, a, b)
{
  local first = OpexTryBuildSignal(tile, a);
  if (first == 1) return 1;
  if (b != null && AIMap.IsValidTile(b) && b != a) {
    local second = OpexTryBuildSignal(tile, b);
    if (second == 1) return 1;
    if (second == 0) return 0;
  }
  return first;
}

/* Cherche un PBS sur une voie simple en s'eloignant d'une gare ou d'un aiguillage.
 * OpenTTD 15.3 refuse structurellement les signaux sur TracksOverlap : le filtre trackCount == 1
 * est donc une precondition moteur, pas une heuristique. */
function OpexPlacePathApproachSignal(tiles, start, step, minDistance, maxDistance, acc, kind, used)
{
  local last = tiles.len() - 1;
  for (local distance = minDistance; distance <= maxDistance; distance++) {
    local i = start + step * distance;
    if (i <= 0 || i >= last) break;
    local tile = tiles[i];
    if (tile in used || OpexTileTrackCount(tile) != 1) continue;
    local built = OpexTryBuildSignalEither(tile, tiles[i - step], tiles[i + step]);
    if (built == -1) continue;
    OpexAccountSignal(built, acc);
    if (built == 1) {
      used[tile] <- true;
    } else {
      acc.failures.append({ kind = kind, slot = i, error = AIError.GetLastError(),
                            tracks = OpexTileTrackCount(tile),
                            x = AIMap.GetTileX(tile), y = AIMap.GetTileY(tile) });
    }
    return built;
  }
  acc.skip++;
  return -1;
}

function OpexPlaceJoinSignals(planA, planB, tiles, depot)
{
  local acc = { ok = 0, fail = 0, skip = 0, junc = 0, failures = [] };
  local last = tiles.len() - 1;
  local used = {};

  /* Slot 1 est la gorge de gare et porte souvent deux tracks. La fenetre fixe 2..8
   * est historique ; elle ne lit pas la longueur du quai ou de la rame et ne prouve
   * donc pas son degagement (revue 07/12, etape 25 P3-2). */
  OpexPlacePathApproachSignal(tiles, 0, 1, 2, 8, acc, "A", used);
  OpexPlacePathApproachSignal(tiles, last, -1, 2, 8, acc, "B", used);

  /* Le depot ajoute un vrai aiguillage a la voie. Les PBS vont sur les deux approches simples,
   * jamais sur la tuile junc : CmdBuildSingleSignal refuse tout TracksOverlap. */
  if (depot != null) {
    local junc = AIRail.GetRailDepotFrontTile(depot);
    local juncIndex = -1;
    for (local i = 1; i < last; i++) {
      if (tiles[i] == junc) { juncIndex = i; break; }
    }
    if (juncIndex >= 0 && OpexTileTrackCount(junc) >= 2) {
      acc.junc++;
      OpexPlacePathApproachSignal(tiles, juncIndex, -1, 1, 8, acc, "L", used);
      OpexPlacePathApproachSignal(tiles, juncIndex, 1, 1, 8, acc, "R", used);
    }
  }
  return acc;
}

/* Quais + economie, AVANT l'A*. Separe pour que le mode reprenable puisse poser le pathfinder
 * et rendre la main sans rejouer ce travail a chaque tranche. plansA == null => echec, pas de
 * recherche a lancer. */
function OpexPrepareRailRoute(catalog, budget, candidate, alternativeRatio, hardCap = 10000)
{
  /* C67.6 rail : capital du candidat tel que finance avant A* (distance Manhattan). */
  if (DECISION_LOG && !("preCapital" in candidate)
      && !(("capitalIsActual" in candidate) && candidate.capitalIsActual))
    candidate.preCapital <- candidate.capital;
  local plan = { ok = false, reason = "", iterations = 0, opcodes = 0,
                 phaseOps = { plans = -1, search = -1, stations = -1, track = -1, trains = -1 },
                 plansA = null, plansB = null, planA = null, planB = null,
                 length = candidate.platformLength,
                 slopeRelaxed = 0, siteClear = 0, siteCargo = 0, siteCmd = 0,
                 tiles = null, depot = null, tiles2 = null, planA2 = null, planB2 = null, depot2 = null,
                 doubleTrack = 0, doubleTiles = 0, doubleDepot = null, doubleSkip = 0,
                 structures = null, structures2 = null,
                 segmentedSegments = 0, segmentedBacktracks = 0, segmentedLocalChoices = 0,
                 budgetInfo = null, iterationBudget = 0, capital = candidate.capital };
  if (OpexIsLongGoodsCandidate(candidate)) plan.longGoodsRoute <- true;

  plan.budgetInfo = OpexIterationBudget(candidate.profitAnnual, alternativeRatio, hardCap);
  plan.iterationBudget = plan.budgetInfo.budget;

  budget.begin();
  local platformPlans = OpexRailSiteRepairSites(catalog, candidate, "build");
  local plansOps = budget.end("build_plans");
  plan.opcodes += plansOps;
  if (plan.phaseOps.plans < 0) plan.phaseOps.plans = 0;
  plan.phaseOps.plans += plansOps;
  if (platformPlans.plansA == null || platformPlans.reason != "OK") {
    plan.reason = platformPlans.reason;
    local stats = platformPlans.reason == "SITEB" ? platformPlans.statsB : platformPlans.statsA;
    plan.siteClear = stats.nClear;
    plan.siteCargo = stats.nCargo;
    plan.siteCmd = stats.nCmd;
    return plan;
  }
  /* Source par cargo : la source liberee recoit une gare A neuve qui ne touche rien. */
  if (("originCargoKeep" in candidate)) {
    local apart = [];
    foreach (p in platformPlans.plansA) if (OpexRailNewStationNoContact(p)) apart.append(p);
    if (DECISION_LOG) OpexDecide("ORIGIN_CARGO_SITE", "src=" + candidate.src + " dst=" + candidate.dst
        + " cargo=" + candidate.cargo + " plans=" + platformPlans.plansA.len() + " apart=" + apart.len());
    if (apart.len() == 0) {
      plan.reason = "SITEA";
      return plan;
    }
    platformPlans.plansA = apart;
  }
  plan.plansA = platformPlans.plansA;
  plan.plansB = platformPlans.plansB;
  plan.length = platformPlans.length;
  plan.slopeRelaxed = platformPlans.slopeRelaxed ? 1 : 0;
  if (("siteRepairReason" in platformPlans)) OpexRailSiteRepairApply(candidate, plan, platformPlans);

  local economics = OpexLineEconomics(catalog, candidate.cargo, candidate.distance,
                                      candidate.monthly, candidate.kind, plan.length,
                                      null, null, null, null, null, OpexRailCandidateSecondary(candidate), OpexIsLongGoodsCandidate(candidate));
  if (economics == null) { plan.reason = "ECON"; return plan; }
  if (OpexIsLongGoodsCandidate(candidate) && economics.profitAnnual <= 0) { plan.reason = "ECON"; return plan; }
  plan.capital = economics.capital;
  OpexApplyRailEconomics(candidate, economics);
  plan.budgetInfo = OpexIterationBudget(candidate.profitAnnual, alternativeRatio, hardCap);
  plan.iterationBudget = plan.budgetInfo.budget;
  return plan;
}

/* Assemble le plan une fois l'A* termine. `search.iterations` DOIT etre le cumul de toutes
 * les tranches : c'est le denominateur du classement. */
function OpexAssembleRailRoute(catalog, candidate, plan, search)
{
  plan.iterations = search.iterations;
  if (("segments" in search)) {
    plan.segmentedSegments = search.segments;
    plan.segmentedBacktracks = search.backtracks;
    plan.segmentedLocalChoices = search.localChoices;
  }
  if (search.path == false || search.path == null) { plan.reason = search.stop; return plan; }

  local tiles = OpexResolveSearchTiles(search);
  if (tiles.len() < 3) { plan.reason = "SHORT"; return plan; }
  local last = tiles.len() - 1;
  local planA = OpexMatchPlanExact(plan.plansA, tiles[0], tiles[1]);
  local planB = OpexMatchPlanExact(plan.plansB, tiles[last], tiles[last - 1]);
  if (planA == null || planB == null) { plan.reason = "NOMATCH"; return plan; }

  local geometryIssue = OpexRailPathGeometryIssue(tiles, planA, planB);
  if (geometryIssue != null) {
    /* Conserver TRKFAIL dans la telemetrie historique, mais distinguer sa persistance pour la
     * memoire d'abandon. Aucun AITile.DemolishTile/BuildRailStation n'a encore ete execute. */
    plan.reason = "TRKFAIL";
    plan.persistentGeometry <- true;
    plan.geometryReason <- geometryIssue.kind;
    if (DECISION_LOG) {
      OpexDecide("RAIL_GEOM_REJECT", "kind=" + geometryIssue.kind + " tile=" + geometryIssue.tile
                 + " src=" + candidate.src + " dst=" + candidate.dst);
    }
    return plan;
  }

  plan.tiles = tiles;
  plan.structures = OpexResolveSearchStructures(search);
  plan.planA = planA;
  plan.planB = planB;
  if (OpexIsLongGoodsCandidate(candidate)) {
    local sourceTile = ("stationId" in planA) ? AIStation.GetLocation(planA.stationId) : planA.anchor;
    local tariffDistance = AIMap.DistanceManhattan(sourceTile, OpexLongGoodsTariffTile(planB));
    if (tariffDistance < LONG_GOODS_DISTANCE_MIN || tariffDistance > LONG_GOODS_DISTANCE_MAX) { plan.reason = "DISTANCE"; return plan; }
    candidate.distance = tariffDistance;
  }

  /* Recalibrer avec la longueur effectivement trouvee AVANT de decider si une
   * seconde voie est necessaire. Sinon un detour peut faire passer le besoin de
   * une a deux rames apres que la topologie a ete figee : le constructeur ne
   * dispose alors que du premier depot et ne livre qu'une rame. */
  local routeDistance = 0;
  for (local i = 1; i < tiles.len(); i++) {
    routeDistance += AIMap.DistanceManhattan(tiles[i - 1], tiles[i]);
  }
  if (OpexIsLongGoodsCandidate(candidate)) candidate.tracedRouteDistance <- routeDistance;
  /* Journal seulement : longueur du trace pour RAIL_ATTEMPT (detour du poids A*). */
  if (DECISION_LOG) {
    plan.pathScore <- ("pathScore" in search) ? search.pathScore : search.path.GetCost();
    if (!("routeLen" in candidate)) candidate.routeLen <- routeDistance;
    else candidate.routeLen = routeDistance;
  }
  if (routeDistance > 0) {
    local economics = OpexLineEconomics(catalog, candidate.cargo, candidate.distance,
                                        candidate.monthly, candidate.kind, plan.length,
                                        routeDistance, null, null, null, null,
                                        OpexRailCandidateSecondary(candidate), OpexIsLongGoodsCandidate(candidate));
    if (EQUIPMENT_ROI_PROBE) {
      OpexProbeRailEquipmentRoi(catalog, candidate, plan.length, routeDistance, economics);
    }
    if (economics != null) {
      if (OpexIsLongGoodsCandidate(candidate) && economics.profitAnnual <= 0) { plan.reason = "ECON"; return plan; }
      plan.capital = economics.capital;
      OpexApplyRailEconomics(candidate, economics);
    }
  }


  if (OpexIsLongGoodsCandidate(candidate) || candidate.trains > 1) {
    local remain = plan.iterationBudget - plan.iterations;
    if (remain < ATTEMPT_FLOOR) remain = ATTEMPT_FLOOR;
    /* La seconde recherche garde son seul budget d'iterations (OPEX_TICK_NEVER). V233L
     * utilise son planificateur dedie ; hors V233L, OpexTryDoubleTrack sort avant l'A*
     * pour une ligne neuve dont les gares ne sont pas encore posees. */
    local dualDeadline = OPEX_TICK_NEVER;
    local dual = null;
    if (OpexIsLongGoodsCandidate(candidate)) {
      dual = OpexRailPlanLongDoubleTrack(catalog, candidate, planA, planB, tiles, remain, dualDeadline, plan.structures);
    } else {
      dual = OpexTryDoubleTrack(catalog, planA, planB, tiles, null,
                                remain, dualDeadline, []);
    }
    /* Cumul : les iterations de la seconde voie s'ajoutent au denominateur, pas le remplacent. */
    plan.iterations += dual.iterations;
    plan.doubleSkip = dual.skip;
    plan.doubleReason <- ("reason" in dual) ? dual.reason : "";
    if ("step" in dual) plan.doubleStep <- dual.step;
    if (dual.ok) {
      plan.doubleTrack = 1;
      plan.doubleTiles = dual.tiles.len();
      plan.doubleDepot = ("depot" in dual) ? dual.depot : null;
      plan.tiles2 = dual.tiles;
      plan.planA2 = dual.planA;
      plan.planB2 = dual.planB;
      plan.depot2 = ("depot" in dual) ? dual.depot : null;
      plan.structures2 = dual.structures;
    }
  }

  if (OpexIsLongGoodsCandidate(candidate) && plan.doubleTrack != 1) {
    plan.reason = "NOPLAN2";
    if (DECISION_LOG) OpexLongGoodsLog("REJECT", "src=" + candidate.src + " dst=" + candidate.dst + " reason=second_track");
    return plan;
  }
  plan.ok = true;
  plan.reason = "OK";
  return plan;
}

function OpexCompleteRailRouteAfterSearch(catalog, candidate, plan, search)
{
  local result = OpexAssembleRailRoute(catalog, candidate, plan, search);
  if (result.reason == "NOPLAN2" && OpexIsLongGoodsCandidate(candidate))
    OpexLongGoodsAdvanceSrcSite(candidate, result.planA, catalog.railCoverage);
  /* v233l_reserve_fix : NOPA = file vide de l'A* parti des leads A, donc la composante
   * atteignable depuis ce site source est close sans le but : meme avance que NOPLAN2.
   * Les relances restent bornees par les indices du scan (OpexV233LAdvanceSourceSite). */
  else if (result.reason == "NOPA" && OpexIsLongGoodsCandidate(candidate)
      && plan != null && ("plansA" in plan) && plan.plansA != null && plan.plansA.len() > 0)
    OpexLongGoodsAdvanceSrcSite(candidate, plan.plansA[0], catalog.railCoverage);
  return result;
}

/* Precalcule le plan physique complet d'une ligne ferroviaire (quais, economie, trace A*,
 * depot, double voie eventuelle) SANS modifier la carte du jeu ni depenser de tresorerie.
 * Pilote synchrone de la recherche segmentee. Le pilote reprenable orchestre
 * Prepare / tranches / Complete depuis OpexAI::_continueRailSearch. */
function OpexPlanRailRoute(catalog, budget, candidate, alternativeRatio, hardCap = 10000)
{
  local plan = OpexPrepareRailRoute(catalog, budget, candidate, alternativeRatio, hardCap);
  if (plan.plansA == null) return plan;

  budget.begin();
  local deadlineTick = OPEX_TICK_NEVER;
  local clearanceTiles = null;
  if (OpexIsLongGoodsCandidate(candidate)) {
    clearanceTiles = OpexLongGoodsBuildDoubleEnds(candidate, plan.plansA, plan.plansB, clearanceTiles);
  }
  local search = OpexSearchPath(plan.plansA, plan.plansB, plan.iterationBudget, deadlineTick, clearanceTiles, null, null, null);
  local searchOps = budget.end("build_search");
  plan.opcodes += searchOps;
  if (plan.phaseOps.search < 0) plan.phaseOps.search = 0;
  plan.phaseOps.search += searchOps;
  if (DECISION_LOG) OpexAddRailSearchOps(candidate, searchOps);
  return OpexCompleteRailRouteAfterSearch(catalog, candidate, plan, search);
}

/* Devis reel par AITestMode + AIAccounting avant engagement (docs/taches.md S0 tervicies point 8 & C7).
 * Simule les commandes sans modifier la carte et collecte leurs couts. */
/* R23 : un echec controle, voie 1 ou voie 2, rend null, pas un devis utilisable.
 * Capturer le premier motif avant toute autre commande. L'argument diagnostic
 * est optionnel pour conserver les appelants qui ne demandent que le cout. */
function OpexRailQuoteFailure(failure, reason, tile, error)
{
  if (failure != null) {
    failure.reason <- reason;
    failure.tile <- tile;
    failure.error <- error;
  }
  return null;
}

/* Voie 2 du devis, sous le mode test de l'appelant : les controles de la voie 1 et le refus des
 * croisements de la pose. Faux au premier refus ; index2 le situe pour OpexQuoteSecondTrackDetour. */
function OpexQuoteSecondTrack(tiles, structures, failure)
{
  for (local i = 1; i < tiles.len() - 1; i++) {
    local prev = tiles[i - 1];
    local cur = tiles[i];
    local next = tiles[i + 1];
    if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) continue;
    local ok = false;
    local asked = true;                            // faux : refus sans commande, donc sans erreur du jeu
    if (AIMap.DistanceManhattan(cur, next) > 1) {
      local plannedKind = OpexPlannedStructureKind(structures, cur, next);
      if (plannedKind == "tunnel" || (plannedKind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
        ok = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
      } else {
        local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(cur, next) + 1);
        OpexBridgeSortBySpeed(bridges);
        asked = !bridges.IsEmpty();
        ok = asked && AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
      }
    } else if (OpexRailCrossGuardBlocks(tiles, i)) {
      OpexRailCrossGuardLog("quote2", tiles, i);
      asked = false;
    } else {
      ok = AIRail.BuildRail(prev, cur, next);
    }
    if (ok) continue;
    local error = asked ? AIError.GetLastError() : AIError.ERR_PRECONDITION_FAILED;
    if (error == AIError.ERR_ALREADY_BUILT && AIMap.DistanceManhattan(cur, next) == 1 && AIRail.IsRailTile(cur)
        && AITile.GetOwner(cur) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF)
        && AIRail.GetRailType(cur) == AIRail.GetCurrentRailType()
        && AIRail.AreTilesConnected(prev, cur, next)) continue;
    if (failure != null) failure.index2 <- i;
    OpexRailQuoteFailure(failure, "TRKFAIL", cur, error);
    return false;
  }
  return true;
}

/* Refus sur la voie 2 du devis : le detour local que la pose essaierait, dans les memes limites, mais
 * avant de payer la voie 1. Le trace repare remplace celui du plan ; sans detour, pas de devis. */
function OpexQuoteSecondTrackDetour(candidate, plan, failure)
{
  local ctx = { candidate = candidate, primary = plan.tiles, planA = plan.planA, planB = plan.planB,
                depot = null, repairs = 0, iterations = 0 };
  local infra = null;
  while (infra == null && ("index2" in failure)) {
    local repaired = OpexLongGoodsRepairPoseFailure(ctx, plan.tiles2, plan.structures2, delete failure.index2,
                                                    failure.tile, failure.error);
    if (repaired == null || !("tiles" in repaired)) return null;
    plan.tiles2 = repaired.tiles;
    plan.structures2 = repaired.structures;
    plan.doubleTiles = repaired.tiles.len();
    infra = OpexSimulateRailInfraCost(plan, failure);
  }
  return infra;
}

function OpexSimulateRailInfraCost(plan, failure = null)
{
  local simulatedInfra = 0;
  {
    local testMode = AITestMode();
    local accounting = AIAccounting();

    local planA = plan.planA;
    local planB = plan.planB;
    local tiles = plan.tiles;
    for (local i = 0; i < planA.length; i++) {
      local tile = planA.anchor + planA.step * i;
      if (!AITile.DemolishTile(tile)) return OpexRailQuoteFailure(failure, "STNFAIL", tile, AIError.GetLastError());
    }
    for (local i = 0; i < planB.length; i++) {
      local tile = planB.anchor + planB.step * i;
      if (!AITile.DemolishTile(tile)) return OpexRailQuoteFailure(failure, "STNFAIL", tile, AIError.GetLastError());
    }
    local stIdA = ("stationId" in planA) ? planA.stationId : AIStation.STATION_NEW;
    local stIdB = ("stationId" in planB) ? planB.stationId : AIStation.STATION_NEW;
    if (!AIRail.BuildRailStation(planA.anchor, planA.direction, 1, planA.length, stIdA)) {
      return OpexRailQuoteFailure(failure, "STNFAIL", planA.anchor, AIError.GetLastError());
    }
    if (!AIRail.BuildRailStation(planB.anchor, planB.direction, 1, planB.length, stIdB)) {
      return OpexRailQuoteFailure(failure, "STNFAIL", planB.anchor, AIError.GetLastError());
    }

    for (local i = 1; i < tiles.len() - 1; i++) {
      local prev = tiles[i - 1];
      local cur = tiles[i];
      local next = tiles[i + 1];
      local ok = false;
      if (prev == next) {
        continue;
      } else if (AIMap.DistanceManhattan(prev, cur) > 1) {
        continue;
      } else if (AIMap.DistanceManhattan(cur, next) > 1) {
        local plannedKind = OpexPlannedStructureKind(
            (("structures" in plan) ? plan.structures : null), cur, next);
        if (plannedKind == "tunnel" ||
            (plannedKind == null && AITunnel.GetOtherTunnelEnd(cur) == next)) {
          ok = AITunnel.BuildTunnel(AIVehicle.VT_RAIL, cur);
        } else {
          local bridges = AIBridgeList_Length(AIMap.DistanceManhattan(cur, next) + 1);
          OpexBridgeSortBySpeed(bridges);
          if (bridges.IsEmpty()) {
            return OpexRailQuoteFailure(failure, "TRKFAIL", cur, AIError.ERR_PRECONDITION_FAILED);
          }
          ok = AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridges.Begin(), cur, next);
        }
      } else if (OpexRailCrossGuardBlocks(tiles, i)) {
        OpexRailCrossGuardLog("quote", tiles, i);
        return OpexRailQuoteFailure(failure, "TRKFAIL", cur, AIError.ERR_PRECONDITION_FAILED);
      } else {
        ok = AIRail.BuildRail(prev, cur, next);
      }
      if (!ok) {
        local error = AIError.GetLastError();
        /* Seulement une voie DEJA presente peut etre testee par connectivite.
         * Ne jamais exiger AreTilesConnected apres une pose seulement simulee. */
        if (error == AIError.ERR_ALREADY_BUILT &&
            AIMap.DistanceManhattan(prev, cur) == 1 && AIMap.DistanceManhattan(cur, next) == 1 &&
            AIRail.IsRailTile(cur) && AITile.GetOwner(cur) == AICompany.ResolveCompanyID(AICompany.COMPANY_SELF) &&
            AIRail.GetRailType(cur) == AIRail.GetCurrentRailType() &&
            AIRail.AreTilesConnected(prev, cur, next)) continue;
        return OpexRailQuoteFailure(failure, "TRKFAIL", cur, error);
      }
    }
    if (OpexIsLongGoodsCandidate(plan) && ("doubleTrack" in plan) && plan.doubleTrack == 1
        && ("tiles2" in plan) && plan.tiles2 != null
        && ("planA2" in plan) && plan.planA2 != null
        && ("planB2" in plan) && plan.planB2 != null) {
      local pA2 = plan.planA2;
      local pB2 = plan.planB2;
      for (local i = 0; i < pA2.length; i++) {
        AITile.DemolishTile(pA2.anchor + pA2.step * i);
      }
      for (local i = 0; i < pB2.length; i++) {
        AITile.DemolishTile(pB2.anchor + pB2.step * i);
      }
      local testIdA = AIStation.GetStationID(planA.anchor);
      local testIdB = AIStation.GetStationID(planB.anchor);
      /* AITestMode ne pose pas la premiere gare : le devis V233L doit
       * quand meme payer les quais secondaires, jamais passer l'ID invalide. */
      if (OpexIsLongGoodsCandidate(plan)) {
        if (!AIStation.IsValidStation(testIdA)) testIdA = AIStation.STATION_NEW;
        if (!AIStation.IsValidStation(testIdB)) testIdB = AIStation.STATION_NEW;
      }
      /* Un quai de la voie 2 refuse a la pose fait demolir la ligne entiere : pas de devis non plus. */
      if (!AIRail.BuildRailStation(pA2.anchor, pA2.direction, 1, pA2.length, testIdA))
        return OpexRailQuoteFailure(failure, "TRKFAIL", pA2.anchor, AIError.GetLastError());
      if (!AIRail.BuildRailStation(pB2.anchor, pB2.direction, 1, pB2.length, testIdB))
        return OpexRailQuoteFailure(failure, "TRKFAIL", pB2.anchor, AIError.GetLastError());
      if (!OpexQuoteSecondTrack(plan.tiles2, (("structures2" in plan) ? plan.structures2 : null), failure)) return null;
    }
    simulatedInfra = accounting.GetCosts();
  }
  return simulatedInfra;
}

/* Capital total du devis rail utilise par le constructeur avant engagement. */
function OpexQuoteRailCapital(catalog, candidate, plan, failure = null)
{
  local realInfra = OpexSimulateRailInfraCost(plan, failure);
  if (realInfra == null) {
    if (failure != null && ("index2" in failure)) realInfra = OpexQuoteSecondTrackDetour(candidate, plan, failure);
    if (realInfra == null) return null;
  }
  if (realInfra <= 0) return 0;
  local depotCost = catalog.costRailDepot + 2 * catalog.costTrackPerTile;
  if (OpexIsLongGoodsCandidate(candidate) && ("doubleTrack" in plan) && plan.doubleTrack == 1) {
    depotCost = 2 * depotCost;
  }
  local vehicleCost = ("vehicleCost" in candidate) ? candidate.vehicleCost : 0;
  if (vehicleCost <= 0 && ("loco" in candidate) && candidate.loco != null &&
      (candidate.cargo in catalog.wagonByCargo)) {
    vehicleCost = candidate.trains * (candidate.loco.price
        + candidate.wagons * catalog.wagonByCargo[candidate.cargo].price
        + OpexRailSecondaryWagonsPrice(catalog, candidate));
  }
  return realInfra + depotCost + vehicleCost;
}

/* V262 T12/T29 : plafond du mode, une lecture par chantier (pas par tuile).
 * Caps : game_settings.ini:245-291 (defauts 500/500/200/300, bancs 500).
 * GetFreeUnitNumber refuse si group_all[type].num_vehicle >= max (vehicle.cpp:1876-1891).
 * GetNumVehicles compte les primaires (group_cmd.cpp:139, IsPrimaryVehicle).
 * IsDisabledVehicleType lit ai.ai_disable_veh_* (script_gamesettings.cpp:49-55). */
function OpexVehicleSlotAvailable(vehicleType, planned)
{
  if (planned == null || planned < 1) planned = 1;
  if (AIGameSettings.IsDisabledVehicleType(vehicleType)) return false;
  local setting = "vehicle.max_trains";
  if (vehicleType == AIVehicle.VT_ROAD) setting = "vehicle.max_roadveh";
  else if (vehicleType == AIVehicle.VT_AIR) setting = "vehicle.max_aircraft";
  else if (vehicleType == AIVehicle.VT_WATER) setting = "vehicle.max_ships";
  else if (vehicleType != AIVehicle.VT_RAIL) return true;
  if (!AIGameSettings.IsValid(setting)) return true;
  local cap = AIGameSettings.GetValue(setting);
  local used = AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, vehicleType);
  if (planned > 1) return used + planned <= cap;
  return used < cap;
}

/* M4/16.2 : ne jamais engager d'infrastructure si OpenTTD n'a plus aucun slot train.
 * Ce test est volontairement duplique au plus pres de la transaction : task_rail l'utilise avant
 * de lancer l'A*, mais une recherche reprenable peut terminer plusieurs ticks plus tard, apres
 * qu'un autre chemin a consomme le dernier slot. Corps inchange : les appels rail existants
 * gardent le predicat `used < cap` et les opcodes du chemin historique. */
function OpexRailVehicleSlotAvailable()
{
  local setting = "vehicle.max_trains";
  if (!AIGameSettings.IsValid(setting)) return true;
  local cap = AIGameSettings.GetValue(setting);
  local used = AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, AIVehicle.VT_RAIL);
  return used < cap;
}

/* Execute la construction reelle d'un plan precalcule ou valide. */
function OpexExecuteRailPlan(catalog, budget, candidate, plan)
{
  local result = { ok = false, reason = "", iterations = plan.iterations, opcodes = plan.opcodes,
                   phaseOps = { plans = plan.phaseOps.plans, search = plan.phaseOps.search,
                                stations = plan.phaseOps.stations, track = plan.phaseOps.track,
                                trains = plan.phaseOps.trains },
                   error = 0, diag = null, trains = 0, vehicles = [],
                   stationA = null, stationB = null, depot = null,
                   platformA = null, platformB = null, trainLength = 0, wagons = candidate.wagons,
                   platformLength = plan.length, locoLength = 0, wagonLength = 0,
                   wantedPlatformLength = candidate.platformLength, plansA = plan.plansA.len(),
                   plansB = plan.plansB.len(), slopeRelaxed = plan.slopeRelaxed,
                   siteClear = plan.siteClear, siteCargo = plan.siteCargo, siteCmd = plan.siteCmd,
                   siteKind = candidate.kind == "pax" ? "P" : "F",
                   capacitySignalsOk = 0, capacitySignalsFail = 0, capacitySignalSegments = 0, capacitySignalFailures = [],
                   doubleTrack = plan.doubleTrack, doubleSkip = plan.doubleSkip,
                   doubleTiles = plan.doubleTiles, doubleDepot = plan.doubleDepot,
                   capital = plan.capital, money = 0, actualCost = 0,
                   budgetInfo = plan.budgetInfo, iterationBudget = plan.iterationBudget,
                   segmentedSegments = plan.segmentedSegments,
                   segmentedBacktracks = plan.segmentedBacktracks,
                   segmentedLocalChoices = plan.segmentedLocalChoices };

  local planA = plan.planA;
  local planB = plan.planB;
  local tiles = plan.tiles;
  if (("originCargoKeep" in candidate)
      && !OpexRailNewStationNoContact(planA)) {
    if (DECISION_LOG) OpexDecide("ORIGIN_CARGO_SITE", "src=" + candidate.src + " dst=" + candidate.dst
        + " cargo=" + candidate.cargo + " phase=recheck reject=1");
    result.reason = "SITEA";
    return result;
  }
  /* V100bis : si le devis prouve que l'interface A* memorisee n'existe plus dans le
   * vivier de quais courant, ce n'est pas une impossibilite durable de la paire. Le caller
   * efface deja candidate.railPlan apres OpexBuildLine ; un motif distinct lui permet donc
   * de laisser le scheduler refaire naturellement un A* frais, sans reintroduire le vieux
   * match station_exit-only et sans lancer un second pathfinder bloquant ici. */
  local replanGeometry = false;
  /* Franchissement colle a une sortie de gare. Deux entiers sur result, lus par
   * RAIL_ATTEMPT. -1 si le trace est absent ou trop court pour l'index. Nul au defaut. */
  if (DECISION_LOG) {
    result.pathScore <- ("pathScore" in plan) ? plan.pathScore : -1;
    local crossStart = -1;
    local crossEnd = -1;
    if (tiles != null && tiles.len() >= 2) {
      crossStart = (AIMap.DistanceManhattan(tiles[0], tiles[1]) > 1) ? 1 : 0;
    }
    if (tiles != null && tiles.len() >= 3) {
      local tail = tiles.len() - 1;
      crossEnd = (AIMap.DistanceManhattan(tiles[tail - 2], tiles[tail - 1]) > 1) ? 1 : 0;
    }
    result.startx <- crossStart;
    result.endx <- crossEnd;
  }
  {
    local quoteFailure = {};
    local realCapital = OpexQuoteRailCapital(catalog, candidate, plan, quoteFailure);
    if (realCapital == null && ("reason" in quoteFailure) && quoteFailure.reason == "STNFAIL") {
      local firstError = ("error" in quoteFailure) ? quoteFailure.error : 0;
      local refresh = OpexRailRefreshExactPlatforms(catalog, candidate, plan);
      if (DECISION_LOG) {
        OpexDecide("RAIL_GEOM_REPLAN", "src=" + candidate.src + " dst=" + candidate.dst
                   + " refreshed=" + (refresh.ok ? 1 : 0) + " reason=" + refresh.reason
                   + " first_err=" + firstError);
      }
      if (refresh.ok) {
        planA = plan.planA;
        planB = plan.planB;
        result.plansA = plan.plansA.len();
        result.plansB = plan.plansB.len();
        quoteFailure = {};
        realCapital = OpexQuoteRailCapital(catalog, candidate, plan, quoteFailure);
        if (DECISION_LOG) {
          OpexDecide("RAIL_GEOM_REPLAN_QUOTE", "src=" + candidate.src + " dst=" + candidate.dst
                     + " ok=" + (realCapital != null ? 1 : 0)
                     + " reason=" + (realCapital == null && ("reason" in quoteFailure)
                                     ? quoteFailure.reason : "OK"));
        }
      } else if (refresh.reason == "exact_interface_missing") {
        replanGeometry = true;
      }
    }
    if (realCapital == null) {
      if (DECISION_LOG) {
        local failTile = ("tile" in quoteFailure) ? quoteFailure.tile : -1;
        local failError = ("error" in quoteFailure) ? quoteFailure.error : 0;
        local failReason = ("reason" in quoteFailure) ? quoteFailure.reason : "UNKNOWN";
        OpexDecide("RAIL_QUOTE_FAIL", "src=" + candidate.src + " dst=" + candidate.dst
                   + " reason=" + failReason + " err=" + failError + " tile=" + failTile
                   + " reuse=" + ((("originServed" in candidate) && candidate.originServed) ? 1 : 0)
                   + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
                   + " plan_a=" + (planA != null ? planA.anchor : -1)
                   + " plan_b=" + (planB != null ? planB.anchor : -1)
                   + " lead_a=" + (planA != null && ("lead" in planA) ? planA.lead : -1)
                   + " lead_b=" + (planB != null && ("lead" in planB) ? planB.lead : -1));
      }
      result.error = quoteFailure.error;
      result.reason = result.error == AIError.ERR_NOT_ENOUGH_CASH ? "CASH"
          : (replanGeometry ? "REPLAN_GEOM" : quoteFailure.reason);
      result.quoteFailure <- quoteFailure;
      return result;
    }
    if (realCapital > 0) {
      result.capital = realCapital;
      /* G3 : le devis est une information economique, pas uniquement un garde de cash. */
      OpexApplyRailActualCapital(candidate, realCapital);
      plan.capital = candidate.capital;
    }
  }

  result.money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local need = result.capital;
  if (result.money < need) { result.reason = "CASH"; return result; }

  /* Fail-before-spend : stations, voie, depot et terrassement commencent juste apres. */
  if (!OpexRailVehicleSlotAvailable()) {
    result.reason = "NOTRAIN";
    return result;
  }

  local costs = AIAccounting();

  budget.begin();
  OpexAirInvalidateSiteValidity();
  RAIL_DEMOLISH_REFUSED = 0;
  for (local i = 0; i < planA.length; i++) {
    OpexRailDemolish(planA.anchor + planA.step * i, "exec_pre_a");
  }
  local refusedA = RAIL_DEMOLISH_REFUSED;
  for (local i = 0; i < planB.length; i++) {
    OpexRailDemolish(planB.anchor + planB.step * i, "exec_pre_b");
  }
  local abortA = OpexRailDemolishAbort("exec_pre_a", refusedA);
  local abortB = OpexRailDemolishAbort("exec_pre_b", RAIL_DEMOLISH_REFUSED - refusedA);
  local stIdA = ("stationId" in planA) ? planA.stationId : AIStation.STATION_NEW;
  local stIdB = ("stationId" in planB) ? planB.stationId : AIStation.STATION_NEW;
  /* Refus de la garde : okA/okB disent quelle extremite est perimee (EB6 la replanifie). */
  local okA = !abortA;
  local okB = !abortB;
  local stnErrors = DECISION_LOG ? {} : null;
  if (!abortA && !abortB) {
    okA = AIRail.BuildRailStation(planA.anchor, planA.direction, 1, planA.length, stIdA);
    if (stnErrors != null && !okA) stnErrors.A <- AIError.GetLastError();
    okB = AIRail.BuildRailStation(planB.anchor, planB.direction, 1, planB.length, stIdB);
    if (stnErrors != null && !okB) stnErrors.B <- AIError.GetLastError();
  }
  if (!okA || !okB) {
    /* Avant rollback : DemolishTile ecraserait GetLastError. decision_log=0 n'entre pas. */
    if (DECISION_LOG) {
      local err = stnErrors == null ? AIError.GetLastError() : OpexRailPassengerSiteStationError(stnErrors, okA);
      OpexDecide("RAIL_STN_FAIL", "ok_a=" + (okA ? 1 : 0)
          + " ok_b=" + (okB ? 1 : 0)
          + " anchor_a=" + planA.anchor
          + " anchor_b=" + planB.anchor
          + " len_a=" + planA.length
          + " len_b=" + planB.length
          + " err=" + err);
    }
    OpexRollback(null, planA, planB, null, null, "OpexExecuteRailPlan.2");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    local stnOps = budget.end("build_stations");
    result.opcodes += stnOps;
    if (result.phaseOps.stations < 0) result.phaseOps.stations = 0;
    result.phaseOps.stations += stnOps;
    result.failedStationEnd <- okA ? "B" : (okB ? "A" : null);
    result.reason = "STNFAIL"; return result;
  }

  /* Table d'echec de pose : lue par la memoire geometrique et par decision_log. */
  local trackFailure = {};
  trackFailure.priceBill <- OpexRailPriceBegin(costs, tiles);
  local trackFailed = OpexBuildTrack(tiles, plan.structures, trackFailure, null);
  local last = tiles.len() - 1;
  local connected = trackFailed == 0 &&
      OpexRailEndConnected(planA.station_exit, tiles[1], tiles[2], "A") &&
      OpexRailEndConnected(planB.station_exit, tiles[last - 1], tiles[last - 2], "B");
  if (!connected) {
    if (trackFailed > 0 &&
        OpexRailTrackFailureIsPersistentGeometry(trackFailure, planA, planB)) {
      result.persistentGeometry <- true;
      result.error = trackFailure.error;
    }
    /* Avant rollback, et seulement ici : `connected` court-circuite les deux
     * AreTilesConnected quand trackFailed > 0. Memes indices. len < 3 : -1. */
    if (DECISION_LOG) {
      local exitA = -1;
      local exitB = -1;
      if (tiles.len() >= 3) {
        exitA = AIRail.AreTilesConnected(planA.station_exit, tiles[1], tiles[2]) ? 1 : 0;
        exitB = AIRail.AreTilesConnected(tiles[last - 2], tiles[last - 1], planB.station_exit) ? 1 : 0;
      }
      local fields = "cause=" + (trackFailed > 0 ? "track" : "connect")
          + " failed=" + trackFailed
          + " tiles=" + tiles.len()
          + " exit_a=" + exitA
          + " exit_b=" + exitB;
      if (trackFailed > 0 && trackFailure != null && ("index" in trackFailure)) {
        fields += " idx=" + trackFailure.index
            + " tile=" + trackFailure.tile
            + " kind=" + trackFailure.kind
            + " err=" + trackFailure.error
            + " mprev=" + trackFailure.manh_prev
            + " mnext=" + trackFailure.manh_next;
        /* Cles optionnelles : une cle absente leve en Squirrel. */
        if ("is_buildable" in trackFailure) fields += " bld=" + trackFailure.is_buildable;
        if ("is_rail" in trackFailure) fields += " rail=" + trackFailure.is_rail;
        if ("is_station" in trackFailure) fields += " stn=" + trackFailure.is_station;
        if ("is_road" in trackFailure) fields += " road=" + trackFailure.is_road;
        if ("is_water" in trackFailure) fields += " watr=" + trackFailure.is_water;
        if ("owner_self" in trackFailure) fields += " own=" + trackFailure.owner_self;
        if ("slope" in trackFailure) fields += " slp=" + trackFailure.slope;
        if ("dup_index" in trackFailure) fields += " dup=" + trackFailure.dup_index;
      }
      /* Identite planifiee de la gare B, toujours sous DECISION_LOG. */
      if ("lead" in planA) fields += " leada=" + planA.lead;
      if ("lead" in planB) fields += " leadb=" + planB.lead;
      if ("station_exit" in planB) fields += " exitb=" + planB.station_exit;
      /* Deux bouts du trace, y compris quand failed=0 (table failure vide).
       * len < 3 : aucun index, ces champs sont absents. */
      if (tiles.len() >= 3) {
        fields += " h0=" + tiles[0]
            + " h1=" + tiles[1]
            + " h2=" + tiles[2]
            + " d01=" + AIMap.DistanceManhattan(tiles[0], tiles[1])
            + " d12=" + AIMap.DistanceManhattan(tiles[1], tiles[2])
            + " t2=" + tiles[last - 2]
            + " t1=" + tiles[last - 1]
            + " t0=" + tiles[last]
            + " d21=" + AIMap.DistanceManhattan(tiles[last - 2], tiles[last - 1])
            + " d10=" + AIMap.DistanceManhattan(tiles[last - 1], tiles[last]);
      }
      fields += OpexRailPoseFailureFields(trackFailure, tiles, planA, planB);
      OpexDecide("RAIL_TRACK_FAIL", fields);
    }
    OpexRollback(tiles, planA, planB, null, null, "OpexExecuteRailPlan.3");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    local trkOps = budget.end("build_track");
    result.opcodes += trkOps;
    if (result.phaseOps.track < 0) result.phaseOps.track = 0;
    result.phaseOps.track += trkOps;
    result.reason = "TRKFAIL"; return result;
  }

  local depotAInfo = {};
  local forb1 = null;
  local depotOpt1 = null;
  if ((RAIL_DEPOT_PLACE & 1) != 0) {
    local clear1A = OpexRailDepotThroatClearance(planA.length, plan.doubleTrack == 1);
    local clear1B = OpexRailDepotThroatClearance(planB.length, plan.doubleTrack == 1);
    local track2SideA = OpexRailDepotResolveSecondSide(planA, plan.doubleTrack == 1 ? plan.planA2 : null, false, 0);
    local track2SideB = OpexRailDepotResolveSecondSide(planB, plan.doubleTrack == 1 ? plan.planB2 : null, true, track2SideA);
    local corridor1 = OpexRailDepotSecondTrackTiles(tiles, planA, planB,
        plan.doubleTrack == 1 ? plan.planA2 : null,
        plan.doubleTrack == 1 ? plan.planB2 : null,
        plan.doubleTrack == 1 ? plan.tiles2 : null,
        track2SideA, track2SideB);
    forb1 = {};
    foreach (ck, cv in corridor1) forb1[ck] <- cv;
    if (plan.doubleTrack == 1) OpexRailDepotProtectCrossovers(tiles, forb1, clear1A, clear1B, null);
    depotOpt1 = { clearance = clear1A, clearanceB = clear1B, isDouble = (plan.doubleTrack == 1),
                  wantSide = -track2SideA, otherTiles = (plan.doubleTrack == 1 ? plan.tiles2 : null),
                  corridor = corridor1, out = depotAInfo };
  }
  local depot = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexBuildDepot(tiles, forb1, depotOpt1)
      : OpexBuildDepot(tiles);
  local trkOps = budget.end("build_track");
  result.opcodes += trkOps;
  if (result.phaseOps.track < 0) result.phaseOps.track = 0;
  result.phaseOps.track += trkOps;
  if (depot == null) {
    OpexRollback(tiles, planA, planB, null, null, "OpexExecuteRailPlan.4");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    result.reason = "DEPFAIL"; return result;
  }

  local primaryCost = costs.GetCosts();
  costs = null;

  local tiles2 = plan.tiles2;
  local planA2 = plan.planA2;
  local planB2 = plan.planB2;
  local depot2 = plan.depot2;
  local depot2Info = {};
  local depotLogs = [];
  local extraDepots = [];
  if ((RAIL_DEPOT_PLACE & 1) != 0 && ("tile" in depotAInfo)) {
    depotLogs.append({ tile = depotAInfo.tile, station = "A", index = depotAInfo.index,
                       distPlatform = depotAInfo.distPlatform, clearance = depotAInfo.clearance,
                       links = depotAInfo.links, reason = depotAInfo.reason });
  }
  local want = 1;
  local doubleCost = 0;
  local okD = false;

  if (plan.doubleTrack == 1 && tiles2 != null && planA2 != null && planB2 != null) {
    local dCosts = AIAccounting();
    RAIL_DEMOLISH_REFUSED = 0;
    for (local i = 0; i < planA2.length; i++) OpexRailDemolish(planA2.anchor + planA2.step * i, "exec_dbl_a2");
    local refusedA2 = RAIL_DEMOLISH_REFUSED;
    for (local i = 0; i < planB2.length; i++) OpexRailDemolish(planB2.anchor + planB2.step * i, "exec_dbl_b2");
    local abortA2 = OpexRailDemolishAbort("exec_dbl_a2", refusedA2);
    local abortB2 = OpexRailDemolishAbort("exec_dbl_b2", RAIL_DEMOLISH_REFUSED - refusedA2);
    local okA2 = false;
    local okB2 = false;
    if (!abortA2 && !abortB2) {
      okA2 = AIRail.BuildRailStation(planA2.anchor, planA2.direction, 1, planA2.length,
                                     AIStation.GetStationID(planA.anchor));
      okB2 = AIRail.BuildRailStation(planB2.anchor, planB2.direction, 1, planB2.length,
                                     AIStation.GetStationID(planB.anchor));
    }
    if (okA2 && okB2) {
      local trackOpt2 = { isDouble = true, trainLength = candidate.platformLength, initialBudget = plan.iterationBudget };
      local tFail = OpexBuildTrack(tiles2, plan.structures2, null, trackOpt2);
      local l2 = tiles2.len() - 1;
      local conn2 = tFail == 0 &&
          AIRail.AreTilesConnected(planA2.station_exit, tiles2[1], tiles2[2]) &&
          AIRail.AreTilesConnected(tiles2[l2 - 2], tiles2[l2 - 1], planB2.station_exit);
      if (conn2) {
        if ((RAIL_DEPOT_PLACE & 1) != 0) {
          local forbidden2 = {};
          foreach (tile in tiles) forbidden2[tile] <- true;
          forbidden2[depot] <- true;
          local df1 = AIRail.GetRailDepotFrontTile(depot);
          if (AIMap.IsValidTile(df1)) forbidden2[df1] <- true;
          for (local i = 0; i < planA.length; i++) forbidden2[planA.anchor + planA.step * i] <- true;
          for (local i = 0; i < planB.length; i++) forbidden2[planB.anchor + planB.step * i] <- true;
          local clear2A = OpexRailDepotThroatClearance(planA2.length, true);
          local clear2B = OpexRailDepotThroatClearance(planB2.length, true);
          local track1SideA2 = OpexRailDepotResolveSecondSide(planA2, planA, false, 0);
          local track1SideB2 = OpexRailDepotResolveSecondSide(planB2, planB, true, track1SideA2);
          local corridor2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, planA, planB, tiles, track1SideA2, track1SideB2);
          foreach (ck, cv in corridor2) forbidden2[ck] <- cv;
          OpexRailDepotProtectCrossovers(tiles2, forbidden2, clear2A, clear2B, null);
          depot2 = OpexBuildDepot(tiles2, forbidden2, {
              clearance = clear2A, clearanceB = clear2B, isDouble = true,
              wantSide = -track1SideA2, otherTiles = tiles, corridor = corridor2, out = depot2Info });
        } else {
          depot2 = OpexBuildDepot(tiles2);
        }
        if (depot2 != null) {
          okD = true;
          doubleCost = dCosts.GetCosts();
          want = candidate.trains > 2 ? 2 : candidate.trains;
          if ((RAIL_DEPOT_PLACE & 1) != 0 && ("tile" in depot2Info)) {
            depotLogs.append({ tile = depot2Info.tile, station = "A2", index = depot2Info.index,
                               distPlatform = depot2Info.distPlatform, clearance = depot2Info.clearance,
                               links = depot2Info.links, reason = depot2Info.reason });
          }
        }
      }
    }
    if (!okD) {
      OpexRollback(tiles2, planA2, planB2, depot2, null, "OpexExecuteRailPlan.5");
      tiles2 = null; planA2 = null; planB2 = null; depot2 = null;
    }
  }

  local postPathCosts = AIAccounting();
  budget.begin();
  local trains = OpexBuildTrains(catalog, candidate.cargo, candidate.kind, depot,
                                 planA.station_exit, planB.station_exit, 1, candidate.loco,
                                 candidate.wagons, candidate.platformLength, false,
                                 OpexRailSecondaryCargo(candidate), OpexRailSecondaryWagons(candidate));
  if (!trains.failed && trains.built > 0 && want == 2 && depot2 != null) {
    local second = OpexBuildTrains(catalog, candidate.cargo, candidate.kind, depot2,
                                   planA2.station_exit, planB2.station_exit, 1, candidate.loco,
                                   candidate.wagons, candidate.platformLength, false,
                                   OpexRailSecondaryCargo(candidate), OpexRailSecondaryWagons(candidate));
    if (second.failed || second.built == 0) {
      foreach (vehicle in trains.rollbackVehicles) second.rollbackVehicles.append(vehicle);
      trains = second;
    } else {
      foreach (vehicle in second.vehicles) trains.vehicles.append(vehicle);
      foreach (vehicle in second.rollbackVehicles) trains.rollbackVehicles.append(vehicle);
      trains.built += second.built;
    }
  }
  local depotB = null;
  local depotB2 = null;
  local midDepots = [];
  local depotMidSkip = null;
  if (!trains.failed && trains.built > 0 && (RAIL_DEPOT_PLACE & (2 | 8)) != 0) {
    local spacing1 = OpexRailDepotSpacing(tiles, candidate.loco.id);
    local clearance1A = OpexRailDepotThroatClearance(planA.length, okD);
    local clearance1B = OpexRailDepotThroatClearance(planB.length, okD);
    local track2SideA = OpexRailDepotResolveSecondSide(planA, okD ? planA2 : null, false, 0);
    local track2SideB = OpexRailDepotResolveSecondSide(planB, okD ? planB2 : null, true, track2SideA);
    local corridorB1 = OpexRailDepotSecondTrackTiles(tiles, planA, planB,
        okD ? planA2 : null, okD ? planB2 : null, okD ? tiles2 : null,
        track2SideA, track2SideB);
    local forbiddenB1 = {};
    foreach (ck, cv in corridorB1) forbiddenB1[ck] <- cv;
    if (okD && tiles2 != null) {
      foreach (t in tiles2) forbiddenB1[t] <- true;
      if (depot2 != null) {
        forbiddenB1[depot2] <- true;
        local df2 = AIRail.GetRailDepotFrontTile(depot2);
        if (AIMap.IsValidTile(df2)) forbiddenB1[df2] <- true;
      }
      OpexRailDepotProtectCrossovers(tiles, forbiddenB1, clearance1A, clearance1B, depot);
    }
    local idxA1 = ("index" in depotAInfo) ? depotAInfo.index : OpexRailDepotFrontIndex(tiles, depot, 1);
    local resB = null;
    if ((RAIL_DEPOT_PLACE & 2) != 0) {
      resB = OpexBuildArrivalDepotB(tiles, forbiddenB1, clearance1B,
          idxA1, depot, spacing1.R, depotLogs,
          { wantSide = -track2SideB, otherTiles = (okD ? tiles2 : null), strictSide = true });
      if (resB != null) {
        depotB = resB.tile;
        extraDepots.append(depotB);
      }
    }
    local track1SideA2 = 0;
    local track1SideB2 = 0;
    local forbiddenB2 = null;
    local spacing2 = null;
    local clearance2A = 0;
    local clearance2B = 0;
    local idxA2 = 1;
    local resB2 = null;
    if (okD && tiles2 != null && depot2 != null) {
      track1SideA2 = OpexRailDepotResolveSecondSide(planA2, planA, false, 0);
      track1SideB2 = OpexRailDepotResolveSecondSide(planB2, planB, true, track1SideA2);
      local corridorB2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, planA, planB, tiles, track1SideA2, track1SideB2);
      forbiddenB2 = {};
      foreach (ck, cv in corridorB2) forbiddenB2[ck] <- cv;
      foreach (t in tiles) forbiddenB2[t] <- true;
      forbiddenB2[depot] <- true;
      local df1 = AIRail.GetRailDepotFrontTile(depot);
      if (AIMap.IsValidTile(df1)) forbiddenB2[df1] <- true;
      if (depotB != null) {
        forbiddenB2[depotB] <- true;
        local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
        if (AIMap.IsValidTile(dfB1)) forbiddenB2[dfB1] <- true;
      }
      spacing2 = OpexRailDepotSpacing(tiles2, candidate.loco.id);
      clearance2A = OpexRailDepotThroatClearance(planA2.length, true);
      clearance2B = OpexRailDepotThroatClearance(planB2.length, true);
      OpexRailDepotProtectCrossovers(tiles2, forbiddenB2, clearance2A, clearance2B, depot2);
      idxA2 = ("index" in depot2Info) ? depot2Info.index : OpexRailDepotFrontIndex(tiles2, depot2, 1);
      if ((RAIL_DEPOT_PLACE & 2) != 0) {
        resB2 = OpexBuildArrivalDepotB(tiles2, forbiddenB2, clearance2B,
            idxA2, depot2, spacing2.R, depotLogs,
            { wantSide = -track1SideB2, otherTiles = tiles, strictSide = true }, "B2");
        if (resB2 != null) {
          depotB2 = resB2.tile;
          extraDepots.append(depotB2);
        }
      }
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0) {
      local forbMid1 = {};
      foreach (fk, fv in forbiddenB1) forbMid1[fk] <- fv;
      forbMid1[depot] <- true;
      local dfA1 = AIRail.GetRailDepotFrontTile(depot);
      if (AIMap.IsValidTile(dfA1)) forbMid1[dfA1] <- true;
      if (depotB != null) {
        forbMid1[depotB] <- true;
        local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
        if (AIMap.IsValidTile(dfB1)) forbMid1[dfB1] <- true;
      }
      if (depotB2 != null) {
        forbMid1[depotB2] <- true;
        local dfB2 = AIRail.GetRailDepotFrontTile(depotB2);
        if (AIMap.IsValidTile(dfB2)) forbMid1[dfB2] <- true;
      }
      OpexRailDepotProtectCrossovers(tiles, forbMid1, clearance1A, clearance1B, depot);
      local trackLbl = okD ? "double" : "single";
      local idxB1 = resB != null ? resB.index : (tiles.len() - 1 - clearance1B);
      local diag1 = {};
      local mid1 = OpexRailDepotBuildIntermediate(tiles, 1, clearance1A, clearance1B, forbMid1,
          spacing1, idxA1, idxB1, depotLogs, -1,
          { wantSide = -track2SideA, wantSideB = -track2SideB,
            otherTiles = (okD ? tiles2 : null), strictSide = true,
            leaveParallelFree = (!okD && track2SideA == 0 && track2SideB == 0) },
          { requirePBS = false, track = trackLbl, platformLength = planA.length,
            hasEndDepot = (resB != null), diag = diag1 });
      foreach (mt in mid1) {
        midDepots.append(mt);
        extraDepots.append(mt);
        if (okD && forbiddenB2 != null) {
          forbiddenB2[mt] <- true;
          local mf = AIRail.GetRailDepotFrontTile(mt);
          if (AIMap.IsValidTile(mf)) forbiddenB2[mf] <- true;
        }
      }
      if (okD && tiles2 != null && depot2 != null && forbiddenB2 != null) {
        local forbMid2 = {};
        foreach (fk, fv in forbiddenB2) forbMid2[fk] <- fv;
        forbMid2[depot2] <- true;
        local dfA2 = AIRail.GetRailDepotFrontTile(depot2);
        if (AIMap.IsValidTile(dfA2)) forbMid2[dfA2] <- true;
        if (depotB2 != null) {
          forbMid2[depotB2] <- true;
          local dfB2 = AIRail.GetRailDepotFrontTile(depotB2);
          if (AIMap.IsValidTile(dfB2)) forbMid2[dfB2] <- true;
        }
        OpexRailDepotProtectCrossovers(tiles2, forbMid2, clearance2A, clearance2B, depot2);
        local idxB2 = resB2 != null ? resB2.index : (tiles2.len() - 1 - clearance2B);
        local diag2 = {};
        local mid2 = OpexRailDepotBuildIntermediate(tiles2, 1, clearance2A, clearance2B, forbMid2,
            spacing2, idxA2, idxB2, depotLogs, -1,
            { wantSide = -track1SideA2, wantSideB = -track1SideB2,
              otherTiles = tiles, strictSide = true },
            { requirePBS = false, track = "double", platformLength = planA2.length,
              hasEndDepot = (resB2 != null), diag = diag2 });
        foreach (mt in mid2) {
          midDepots.append(mt);
          extraDepots.append(mt);
        }
      }
      if (midDepots.len() == 0) {
        depotMidSkip = { reason = ("reason" in diag1) ? diag1.reason : "no_site",
                         len = spacing1.S, D = spacing1.D, track = trackLbl };
      }
    }
  }
  if (!trains.failed && trains.built > 0) {
    local started = [];
    local startFailed = false;
    foreach (train in trains.vehicles) {
      if (!AIVehicle.StartStopVehicle(train)) {
        startFailed = true;
        trains.failed = true;
        trains.failure = "START";
        trains.error = AIError.GetLastError();
        break;
      }
      started.append(train);
    }
    if (startFailed) {
      foreach (train in started) {
        AIVehicle.StartStopVehicle(train);
      }
    }
  }
  local trnOps = budget.end("build_trains");
  result.opcodes += trnOps;
  if (result.phaseOps.trains < 0) result.phaseOps.trains = 0;
  result.phaseOps.trains += trnOps;
  result.error = trains.error;
  result.diag = trains.diag;
  if (trains.failed || trains.built == 0) {
    if ((RAIL_DEPOT_PLACE & (2 | 8)) != 0) OpexRailDepotDemolishExtras(extraDepots);
    if (tiles2 != null) OpexRollback(tiles2, planA2, planB2, depot2, trains.rollbackVehicles, "OpexExecuteRailPlan.6");
    OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexExecuteRailPlan.7");
    result.actualCost = primaryCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
    result.reason = (trains.failed && trains.failure == "ORDER") ? "ORDFAIL" : "NOTRAIN";
    return result;
  }

  result.ok = true;
  result.reason = "OK";
  result.trains = trains.built;
  result.trainLength = trains.trainLength;
  result.locoLength = trains.locoLength;
  result.wagonLength = trains.wagonLength;
  result.vehicles = trains.vehicles;
  result.actualCost = primaryCost + doubleCost + postPathCosts.GetCosts();
  /* Les tuiles reellement payees (ponts, tunnels, demolitions, seconde voie) remplacent enfin
   * le devis avant que main.nut n'inscrive les predictions de la ligne. */
  OpexApplyRailActualCapital(candidate, result.actualCost);
  result.capital = candidate.capital;
  result.stationA = planA.station_exit;
  result.stationB = planB.station_exit;
  result.depot = depot;
  /* Le refleet est accessible avec les defauts livres : l'upgrade de seconde
   * voie relit station_exit et lead via OpexSameStationEnd. Ces metadonnees sont
   * donc un contrat de la ligne rail. */
  result.platformA = { anchor = planA.anchor, direction = planA.direction, step = planA.step,
                       length = planA.length, station_exit = planA.station_exit, lead = planA.lead };
  result.platformB = { anchor = planB.anchor, direction = planB.direction, step = planB.step,
                       length = planB.length, station_exit = planB.station_exit, lead = planB.lead };
  result.doubleTrack <- (okD ? 1 : 0);
  if (okD && depot2 != null) {
    result.depot2 <- depot2;
    result.stationA2 <- planA2.station_exit;
    result.stationB2 <- planB2.station_exit;
    result.platformA2 <- { anchor = planA2.anchor, direction = planA2.direction, step = planA2.step, length = planA2.length };
    result.platformB2 <- { anchor = planB2.anchor, direction = planB2.direction, step = planB2.step, length = planB2.length };
  }
  if ((RAIL_DEPOT_PLACE & 2) != 0) {
    if (depotB != null) result.depotB <- depotB;
    if (depotB2 != null) result.depotB2 <- depotB2;
  }
  if ((RAIL_DEPOT_PLACE & 8) != 0) {
    if (midDepots.len() > 0) result.midDepots <- midDepots;
    if (depotMidSkip != null) result.depotMidSkip <- depotMidSkip;
  }
  if (RAIL_DEPOT_PLACE > 0 && depotLogs.len() > 0) result.depotLogs <- depotLogs;
  return result;
}

/* Construit une ligne complete, en reutilisant le plan precalcule s'il est present.
 * Un railPlan non-null, y compris en echec (ABND/DEAD/SITE), est consomme tel quel : la
 * recherche reprenable a deja paye les iterations, les rejouer casserait le denominateur
 * et referait le gel. Le bras historique (railPlan absent) planifie puis construit. */
function OpexBuildLine(catalog, budget, candidate, alternativeRatio, hardCap = 10000)
{
  /* C67.6 rail : cout modele avant devis, pour mesurer l'ecart au facteur fixe 1,70.
   * Journal de decision seulement (defaut 0) : aucun effet sur la partie par defaut. */
  if (DECISION_LOG && !("modelCapital" in candidate)
      && !(("capitalIsActual" in candidate) && candidate.capitalIsActual))
    candidate.modelCapital <- candidate.capital;
  local plan = null;
  if (("railPlan" in candidate) && candidate.railPlan != null) {
    plan = candidate.railPlan;
  } else {
    plan = OpexPlanRailRoute(catalog, budget, candidate, alternativeRatio, hardCap);
  }
  if (!plan.ok) {
    local failRes = { ok = false, reason = plan.reason, iterations = plan.iterations, opcodes = plan.opcodes,
             phaseOps = (("phaseOps" in plan) && plan.phaseOps != null)
                 ? { plans = plan.phaseOps.plans, search = plan.phaseOps.search,
                     stations = plan.phaseOps.stations, track = plan.phaseOps.track,
                     trains = plan.phaseOps.trains }
                 : { plans = -1, search = -1, stations = -1, track = -1, trains = -1 },
             siteClear = plan.siteClear, siteCargo = plan.siteCargo, siteCmd = plan.siteCmd,
             siteKind = "N", error = 0, diag = null,
             persistentGeometry = (("persistentGeometry" in plan) && plan.persistentGeometry),
             trains = 0, doubleTrack = 0, doubleSkip = (("doubleSkip" in plan) ? plan.doubleSkip : 0),
             doubleReason = (("doubleReason" in plan) ? plan.doubleReason : "NONE"),
             capacitySignalSegments = 0, capacitySignalsOk = 0, capacitySignalsFail = 0,
             capacitySignalFailures = [],
             budgetInfo = plan.budgetInfo, iterationBudget = plan.iterationBudget,
             segmentedSegments = plan.segmentedSegments,
             segmentedBacktracks = plan.segmentedBacktracks,
             segmentedLocalChoices = plan.segmentedLocalChoices };
    if (DECISION_LOG) {
      if ("statsA" in plan) failRes.statsA <- plan.statsA;
      if ("statsB" in plan) failRes.statsB <- plan.statsB;
    }
    return failRes;
  }
  if (OpexIsLongGoodsCandidate(candidate))
    return OpexRailSiteRepairAfterExec(catalog, candidate, plan,
                                 OpexRailExecuteDoublePlan(catalog, budget, candidate, plan));
  return OpexExecuteRailPlan(catalog, budget, candidate, plan);
}

/* V190 : Verifie l'integrite complete de la voie primaire 1 apres repli.
 * Controle que les deux quais de gare existent et appartiennent a la compagnie,
 * que la voie est connectee de bout en bout et qu'aucun signal a sens unique ne bloque le convoi. */
function OpexRailVerifyPrimaryIntact(tiles1, planA1, planB1, depot1)
{
  local selfCompany = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);

  if (planA1 == null || planB1 == null) return false;
  for (local i = 0; i < planA1.length; i++) {
    local t = planA1.anchor + planA1.step * i;
    if (!AIRail.IsRailStationTile(t) || AITile.GetOwner(t) != selfCompany) return false;
  }
  for (local i = 0; i < planB1.length; i++) {
    local t = planB1.anchor + planB1.step * i;
    if (!AIRail.IsRailStationTile(t) || AITile.GetOwner(t) != selfCompany) return false;
  }

  if (tiles1 == null || tiles1.len() < 3) return false;
  local last1 = tiles1.len() - 1;
  if (!OpexRailEndConnected(planA1.station_exit, tiles1[1], tiles1[2], "A")) return false;
  if (!OpexRailEndConnected(planB1.station_exit, tiles1[last1 - 1], tiles1[last1 - 2], "B")) return false;

  for (local i = 1; i < last1; i++) {
    local prev = tiles1[i - 1];
    local cur = tiles1[i];
    local next = tiles1[i + 1];
    if (prev == next) continue;
    if (AIMap.DistanceManhattan(prev, cur) > 1) continue;
    if (AIMap.DistanceManhattan(cur, next) > 1) {
      if (AIBridge.IsBridgeTile(cur)) {
        if (AIBridge.GetOtherBridgeEnd(cur) != next) return false;
      } else if (AITunnel.IsTunnelTile(cur)) {
        if (AITunnel.GetOtherTunnelEnd(cur) != next) return false;
      }
    } else {
      if (!AIRail.AreTilesConnected(prev, cur, next)) return false;
    }
  }

  for (local i = 1; i < last1; i++) {
    local t = tiles1[i];
    if (AIRail.IsRailTile(t) && !AIRail.IsRailStationTile(t) && !AIRail.IsRailDepotTile(t)) {
      local sigPrev = AIRail.GetSignalType(t, tiles1[i - 1]);
      local sigNext = AIRail.GetSignalType(t, tiles1[i + 1]);
      if (sigPrev == AIRail.SIGNALTYPE_NORMAL || sigNext == AIRail.SIGNALTYPE_NORMAL) return false;
      if ("SIGNALTYPE_PBS_ONEWAY" in AIRail) {
        if (sigPrev == AIRail.SIGNALTYPE_PBS_ONEWAY || sigNext == AIRail.SIGNALTYPE_PBS_ONEWAY) return false;
      }
    }
  }

  if (depot1 != null) {
    if (!AIRail.IsRailDepotTile(depot1) || AITile.GetOwner(depot1) != selfCompany) return false;
  }

  return true;
}

/* V190-FIX historique, hors V233L : deux voies independantes, une rame sur chacune.
 * L'appelant vivant V233L conserve sa boucle V181 et ne passe pas ici.
 * La conversion historique ajoute quatre croisements et des PBS, puis fait
 * tourner une rame dans une boucle locale devant B (seed512, rame 131).
 * Avec deux stations jointes par StationID, des ordres independants et une
 * rame par voie suffisent. Verifier les deux parcours AVANT demarrage. */
function OpexRailVerifyDoubleTrackSplit(line, depot1, depot2)
{
  if (line == null || line.tiles1 == null || line.tiles2 == null
      || line.tiles1.len() < 3 || line.tiles2.len() < 3
      || depot1 == null || depot2 == null || depot1 == depot2
      || !AIRail.IsRailDepotTile(depot1) || !AIRail.IsRailDepotTile(depot2)) return false;
  if (AIStation.GetStationID(line.stationA) != AIStation.GetStationID(line.stationA2)
      || AIStation.GetStationID(line.stationB) != AIStation.GetStationID(line.stationB2)) return false;
  local firstTiles = {};
  foreach (tile in line.tiles1) firstTiles[tile] <- true;
  foreach (tile in line.tiles2) if (tile in firstTiles) return false;
  if (depot2 in firstTiles) return false;
  local secondTiles = {};
  foreach (tile in line.tiles2) secondTiles[tile] <- true;
  if (depot1 in secondTiles) return false;
  local firstPlatformTiles = {};
  foreach (p in [line.platformA, line.platformB]) {
    if (p == null) return false;
    for (local i = 0; i < p.length; i++) firstPlatformTiles[p.anchor + p.step * i] <- true;
  }
  foreach (p in [line.platformA2, line.platformB2]) {
    if (p == null) return false;
    for (local i = 0; i < p.length; i++) {
      local tile = p.anchor + p.step * i;
      if (tile in firstPlatformTiles) return false;
    }
  }
  if (!OpexRailVerifyPrimaryIntact(line.tiles1, line.platformA, line.platformB, depot1)
      || !OpexRailVerifyPrimaryIntact(line.tiles2, line.platformA2, line.platformB2, depot2)) return false;
  return true;
}

/* V190 : Repli securise de la seconde voie.
 * Ne demolit QUE ce qui a ete pose pour la voie 2 (quais 2, tuiles de tiles2, depot 2, convois 2).
 * Ne touche JAMAIS aux tuiles de la voie 1 ni de la gare primaire.
 * Verifie ensuite que la voie 1 est intacte de bout en bout. */
function OpexRailRollbackDoubleTrack(tiles1, planA1, planB1, depot1, tiles2, planA2, planB2, depot2, secondVehicles = null)
{
  local selfCompany = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);

  if (secondVehicles != null) {
    foreach (v in secondVehicles) {
      if (AIVehicle.IsValidVehicle(v)) AIVehicle.SellVehicle(v);
    }
  }

  local protectedPrimary = {};
  if (tiles1 != null) {
    foreach (t in tiles1) protectedPrimary[t] <- true;
  }
  if (planA1 != null) {
    for (local i = 0; i < planA1.length; i++) protectedPrimary[planA1.anchor + planA1.step * i] <- true;
    if ("station_exit" in planA1) protectedPrimary[planA1.station_exit] <- true;
    if ("lead" in planA1) protectedPrimary[planA1.lead] <- true;
  }
  if (planB1 != null) {
    for (local i = 0; i < planB1.length; i++) protectedPrimary[planB1.anchor + planB1.step * i] <- true;
    if ("station_exit" in planB1) protectedPrimary[planB1.station_exit] <- true;
    if ("lead" in planB1) protectedPrimary[planB1.lead] <- true;
  }
  if (depot1 != null) {
    protectedPrimary[depot1] <- true;
    local df1 = AIRail.GetRailDepotFrontTile(depot1);
    if (AIMap.IsValidTile(df1)) protectedPrimary[df1] <- true;
  }

  if (depot2 != null && AIMap.IsValidTile(depot2) && depot2 != depot1 && !(depot2 in protectedPrimary)) {
    if (AIRail.IsRailDepotTile(depot2) && AITile.GetOwner(depot2) == selfCompany
        && OpexRailTrackGuardDepotOk(tiles2, depot2, "v190_rb_depot2")) {
      AITile.DemolishTile(depot2);
    }
  }

  if (planA2 != null) {
    for (local i = 0; i < planA2.length; i++) {
      local t = planA2.anchor + planA2.step * i;
      if (!(t in protectedPrimary) && AIRail.IsRailStationTile(t) && AITile.GetOwner(t) == selfCompany) {
        OpexRailRollbackStationTile(t, "v190_rb_a2");
      }
    }
  }
  if (planB2 != null) {
    for (local i = 0; i < planB2.length; i++) {
      local t = planB2.anchor + planB2.step * i;
      if (!(t in protectedPrimary) && AIRail.IsRailStationTile(t) && AITile.GetOwner(t) == selfCompany) {
        OpexRailRollbackStationTile(t, "v190_rb_b2");
      }
    }
  }

  /* Les quais du chantier sont ceux de planA2 et planB2, retires ci-dessus : OpexBuildTrack n'en
   * pose aucun. Un autre quai sur le chemin est celui d'une ligne en service, meme si la pose
   * s'est arretee avant de l'atteindre et ne l'a donc pas note : la voie seule, par le registre. */
  if (tiles2 != null && tiles2.len() >= 3)
    OpexRailTrackGuardUndo(tiles2, "v190_rb_path2", protectedPrimary);

  if (tiles1 != null && tiles1.len() >= 3) {
    local last1 = tiles1.len() - 1;
    for (local i = 1; i < last1; i++) {
      local t = tiles1[i];
      if (AIRail.IsRailTile(t) && !AIRail.IsRailStationTile(t) && !AIRail.IsRailDepotTile(t)) {
        local sigPrev = AIRail.GetSignalType(t, tiles1[i - 1]);
        local sigNext = AIRail.GetSignalType(t, tiles1[i + 1]);
        if (sigPrev == AIRail.SIGNALTYPE_NORMAL || ("SIGNALTYPE_PBS_ONEWAY" in AIRail && sigPrev == AIRail.SIGNALTYPE_PBS_ONEWAY)) {
          AIRail.RemoveSignal(t, tiles1[i - 1]);
        }
        if (sigNext == AIRail.SIGNALTYPE_NORMAL || ("SIGNALTYPE_PBS_ONEWAY" in AIRail && sigNext == AIRail.SIGNALTYPE_PBS_ONEWAY)) {
          AIRail.RemoveSignal(t, tiles1[i + 1]);
        }
      }
    }
  }

  OpexAirInvalidateSiteValidity();

  return OpexRailVerifyPrimaryIntact(tiles1, planA1, planB1, depot1);
}

/* Construction double voie appelee par V233L, avec boucle V181 et PBS.
 * Si la seconde voie manque, V233L annule la construction (DOUBLEFAIL). */
function OpexRailExecuteDoublePlan(catalog, budget, candidate, plan)
{
  local result = { ok = false, reason = "", iterations = plan.iterations, opcodes = plan.opcodes,
                   phaseOps = { plans = plan.phaseOps.plans, search = plan.phaseOps.search,
                                stations = plan.phaseOps.stations, track = plan.phaseOps.track,
                                trains = plan.phaseOps.trains },
                   error = 0, diag = null, trains = 0, vehicles = [],
                   stationA = null, stationB = null, depot = null,
                   platformA = null, platformB = null, trainLength = 0, wagons = candidate.wagons,
                   platformLength = plan.length, locoLength = 0, wagonLength = 0,
                   wantedPlatformLength = candidate.platformLength, plansA = plan.plansA.len(),
                   plansB = plan.plansB.len(), slopeRelaxed = plan.slopeRelaxed,
                   siteClear = plan.siteClear, siteCargo = plan.siteCargo, siteCmd = plan.siteCmd,
                   siteKind = candidate.kind == "pax" ? "P" : "F",
                   capacitySignalsOk = 0, capacitySignalsFail = 0, capacitySignalSegments = 0, capacitySignalFailures = [],
                   doubleTrack = plan.doubleTrack, doubleSkip = plan.doubleSkip,
                    doubleReason = (("doubleReason" in plan) ? plan.doubleReason : "NONE"),
                   doubleTiles = plan.doubleTiles, doubleDepot = plan.doubleDepot,
                   capital = plan.capital, money = 0, actualCost = 0,
                   budgetInfo = plan.budgetInfo, iterationBudget = plan.iterationBudget,
                   segmentedSegments = plan.segmentedSegments,
                   segmentedBacktracks = plan.segmentedBacktracks,
                   segmentedLocalChoices = plan.segmentedLocalChoices };

  local planA = plan.planA;
  local planB = plan.planB;
  local tiles = plan.tiles;
  if (OpexIsLongGoodsCandidate(candidate) && !OpexLongGoodsRecheckBeforeBuild(candidate, plan)) {
    result.reason = "STALE";
    return result;
  }
  if (OpexIsLongGoodsCandidate(candidate) && !OpexVehicleSlotAvailable(AIVehicle.VT_RAIL, 2)) {
    result.reason = "NOSLOT";
    return result;
  }
  local replanGeometry = false;
  if (DECISION_LOG) {
    result.pathScore <- ("pathScore" in plan) ? plan.pathScore : -1;
    local crossStart = -1;
    local crossEnd = -1;
    if (tiles != null && tiles.len() >= 2) {
      crossStart = (AIMap.DistanceManhattan(tiles[0], tiles[1]) > 1) ? 1 : 0;
    }
    if (tiles != null && tiles.len() >= 3) {
      local tail = tiles.len() - 1;
      crossEnd = (AIMap.DistanceManhattan(tiles[tail - 2], tiles[tail - 1]) > 1) ? 1 : 0;
    }
    result.startx <- crossStart;
    result.endx <- crossEnd;
  }
  {
    local quoteFailure = {};
    local realCapital = OpexQuoteRailCapital(catalog, candidate, plan, quoteFailure);
    if (realCapital == null && ("reason" in quoteFailure) && quoteFailure.reason == "STNFAIL") {
      local firstError = ("error" in quoteFailure) ? quoteFailure.error : 0;
      local refresh = OpexRailRefreshExactPlatforms(catalog, candidate, plan);
      if (DECISION_LOG) {
        OpexDecide("RAIL_GEOM_REPLAN", "src=" + candidate.src + " dst=" + candidate.dst
                   + " refreshed=" + (refresh.ok ? 1 : 0) + " reason=" + refresh.reason
                   + " first_err=" + firstError);
      }
      if (refresh.ok) {
        planA = plan.planA;
        planB = plan.planB;
        result.plansA = plan.plansA.len();
        result.plansB = plan.plansB.len();
        quoteFailure = {};
        realCapital = OpexQuoteRailCapital(catalog, candidate, plan, quoteFailure);
        if (DECISION_LOG) {
          OpexDecide("RAIL_GEOM_REPLAN_QUOTE", "src=" + candidate.src + " dst=" + candidate.dst
                     + " ok=" + (realCapital != null ? 1 : 0)
                     + " reason=" + (realCapital == null && ("reason" in quoteFailure)
                                     ? quoteFailure.reason : "OK"));
        }
      } else if (refresh.reason == "exact_interface_missing") {
        replanGeometry = true;
      }
    }
    if (realCapital == null) {
      if (DECISION_LOG) {
        local failTile = ("tile" in quoteFailure) ? quoteFailure.tile : -1;
        local failError = ("error" in quoteFailure) ? quoteFailure.error : 0;
        local failReason = ("reason" in quoteFailure) ? quoteFailure.reason : "UNKNOWN";
        OpexDecide("RAIL_QUOTE_FAIL", "src=" + candidate.src + " dst=" + candidate.dst
                   + " reason=" + failReason + " err=" + failError + " tile=" + failTile
                   + " reuse=" + ((("originServed" in candidate) && candidate.originServed) ? 1 : 0)
                   + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
                   + " plan_a=" + (planA != null ? planA.anchor : -1)
                   + " plan_b=" + (planB != null ? planB.anchor : -1)
                   + " lead_a=" + (planA != null && ("lead" in planA) ? planA.lead : -1)
                   + " lead_b=" + (planB != null && ("lead" in planB) ? planB.lead : -1));
      }
      result.error = quoteFailure.error;
      result.reason = result.error == AIError.ERR_NOT_ENOUGH_CASH ? "CASH"
          : (replanGeometry ? "REPLAN_GEOM" : quoteFailure.reason);
      result.quoteFailure <- quoteFailure;
      return result;
    }
    if (realCapital > 0) {
      result.capital = realCapital;
      OpexApplyRailActualCapital(candidate, realCapital);
      plan.capital = candidate.capital;
    }
  }

  result.money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local need = result.capital;
  if (result.money < need) {
    result.reason = "CASH";
    return result;
  }

  if (!OpexRailVehicleSlotAvailable()) {
    result.reason = "NOTRAIN";
    return result;
  }

  local costs = AIAccounting();

  budget.begin();
  OpexAirInvalidateSiteValidity();
  RAIL_DEMOLISH_REFUSED = 0;
  for (local i = 0; i < planA.length; i++) {
    OpexRailDemolish(planA.anchor + planA.step * i, "v190_pre_a");
  }
  local refusedA = RAIL_DEMOLISH_REFUSED;
  for (local i = 0; i < planB.length; i++) {
    OpexRailDemolish(planB.anchor + planB.step * i, "v190_pre_b");
  }
  local abortA = OpexRailDemolishAbort("v190_pre_a", refusedA);
  local abortB = OpexRailDemolishAbort("v190_pre_b", RAIL_DEMOLISH_REFUSED - refusedA);
  local stIdA = ("stationId" in planA) ? planA.stationId : AIStation.STATION_NEW;
  local stIdB = ("stationId" in planB) ? planB.stationId : AIStation.STATION_NEW;
  /* Refus de la garde : ni paire ni quai pose ; okA/okB disent quelle extremite est perimee. */
  local okA = !abortA;
  local okB = !abortB;
  local stnErrors = DECISION_LOG ? {} : null;
  if (!abortA && !abortB) {
    local pairedA = 0;
    local pairedB = 0;
    if (OpexIsLongGoodsCandidate(candidate) && plan.doubleTrack == 1
        && plan.planA2 != null && plan.planB2 != null) {
      pairedA = OpexLongGoodsBuildAdjacentPair(candidate, planA, plan.planA2, "stn_a2", stnErrors);
      pairedB = OpexLongGoodsBuildAdjacentPair(candidate, planB, plan.planB2, "stn_b2", stnErrors);
    }
    okA = pairedA != 0 ? pairedA > 0
        : AIRail.BuildRailStation(planA.anchor, planA.direction, 1, planA.length, stIdA);
    if (stnErrors != null && !okA && pairedA == 0) stnErrors.A <- AIError.GetLastError();
    okB = pairedB != 0 ? pairedB > 0
        : AIRail.BuildRailStation(planB.anchor, planB.direction, 1, planB.length, stIdB);
    if (stnErrors != null && !okB && pairedB == 0) stnErrors.B <- AIError.GetLastError();
  }
  if (!okA || !okB) {
    if (DECISION_LOG) {
      local err = stnErrors == null ? AIError.GetLastError() : OpexRailPassengerSiteStationError(stnErrors, okA);
      OpexDecide("RAIL_STN_FAIL", "ok_a=" + (okA ? 1 : 0)
          + " ok_b=" + (okB ? 1 : 0)
          + " anchor_a=" + planA.anchor
          + " anchor_b=" + planB.anchor
          + " len_a=" + planA.length
          + " len_b=" + planB.length
          + " err=" + err);
    }
    if (!okB && OpexIsLongGoodsCandidate(candidate) && ("dstTown" in candidate))
      OpexLongGoodsFunnelInvalidate(candidate.dstTown, planB.anchor);
    OpexRollback(null, planA, planB, null, null, "OpexV190ExecuteRailPlan.1");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    local stnOps = budget.end("build_stations");
    result.opcodes += stnOps;
    if (result.phaseOps.stations < 0) result.phaseOps.stations = 0;
    result.phaseOps.stations += stnOps;
    result.failedStationEnd <- okA ? "B" : (okB ? "A" : null);
    result.reason = "STNFAIL"; return result;
  }

  local trackFailure = {};
  local trackOpt1 = { isDouble = (plan.doubleTrack == 1), trainLength = candidate.platformLength, initialBudget = plan.iterationBudget };
  trackFailure.priceBill <- OpexRailPriceBegin(costs, tiles);
  local trackFailed = OpexBuildTrack(tiles, plan.structures, trackFailure, trackOpt1);
  local last = tiles.len() - 1;
  local connected = trackFailed == 0 &&
      OpexRailEndConnected(planA.station_exit, tiles[1], tiles[2], "A") &&
      OpexRailEndConnected(planB.station_exit, tiles[last - 1], tiles[last - 2], "B");
  if (!connected) {
    if (trackFailed > 0 &&
        OpexRailTrackFailureIsPersistentGeometry(trackFailure, planA, planB)) {
      result.persistentGeometry <- true;
      result.error = trackFailure.error;
    }
    if (DECISION_LOG) {
      local exitA = -1;
      local exitB = -1;
      if (tiles.len() >= 3) {
        exitA = AIRail.AreTilesConnected(planA.station_exit, tiles[1], tiles[2]) ? 1 : 0;
        exitB = AIRail.AreTilesConnected(tiles[last - 2], tiles[last - 1], planB.station_exit) ? 1 : 0;
      }
      local fields = "cause=" + (trackFailed > 0 ? "track" : "connect")
          + " failed=" + trackFailed + " exit_a=" + exitA + " exit_b=" + exitB
          + " tiles=" + tiles.len();
      if ("index" in trackFailure) {
        fields += " idx=" + trackFailure.index + " tile=" + trackFailure.tile
            + " kind=" + trackFailure.kind + " err=" + trackFailure.error
            + " mprev=" + trackFailure.manh_prev + " mnext=" + trackFailure.manh_next
            + " bld=" + trackFailure.is_buildable + " rail=" + trackFailure.is_rail
            + " stn=" + trackFailure.is_station + " own=" + trackFailure.owner_self
            + " slp=" + trackFailure.slope + " dup=" + trackFailure.dup_index;
      }
      fields += OpexRailPoseFailureFields(trackFailure, tiles, planA, planB);
      OpexDecide("RAIL_TRACK_FAIL", fields);
    }
    OpexRollback(tiles, planA, planB, null, null, "OpexV190ExecuteRailPlan.2");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    local trkOps = budget.end("build_track");
    result.opcodes += trkOps;
    if (result.phaseOps.track < 0) result.phaseOps.track = 0;
    result.phaseOps.track += trkOps;
    result.reason = "TRKFAIL"; return result;
  }

  local tiles2 = plan.tiles2;
  local planA2 = plan.planA2;
  local planB2 = plan.planB2;

  local clear1A = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexRailDepotThroatClearance(planA.length, plan.doubleTrack == 1) : 4;
  local clear1B = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexRailDepotThroatClearance(planB.length, plan.doubleTrack == 1) : 4;
  local forbiddenDepot1 = {};
  if (plan.doubleTrack == 1 && tiles2 != null) {
    foreach (tile in tiles2) forbiddenDepot1[tile] <- true;
    if (planA2 != null) {
      for (local i = 0; i < planA2.length; i++) forbiddenDepot1[planA2.anchor + planA2.step * i] <- true;
      if ("station_exit" in planA2) forbiddenDepot1[planA2.station_exit] <- true;
      if ("lead" in planA2) forbiddenDepot1[planA2.lead] <- true;
    }
    if (planB2 != null) {
      for (local i = 0; i < planB2.length; i++) forbiddenDepot1[planB2.anchor + planB2.step * i] <- true;
      if ("station_exit" in planB2) forbiddenDepot1[planB2.station_exit] <- true;
      if ("lead" in planB2) forbiddenDepot1[planB2.lead] <- true;
    }
    // Degagement des aiguillages de croisement aux deux gares
    for (local k = 1; k <= clear1A && k < tiles.len() - 1; k++) forbiddenDepot1[tiles[k]] <- true;
    for (local k = tiles.len() - 2; k >= tiles.len() - 1 - clear1B && k >= 1; k--) forbiddenDepot1[tiles[k]] <- true;
    /* RAIL-TRACK2-DECK-GUARD : pas de depot 1 sous un tablier de voie 2. Une case de voie 1
     * sous le tablier reste un ancrage d'aiguillage permis (voie simple sous un pont). */
    {
      local track1 = {};
      foreach (t in tiles) track1[t] <- true;
      foreach (seg in OpexRailBridgeSegments(tiles2, plan.structures2)) {
        foreach (t in seg.deck) if (!(t in track1)) forbiddenDepot1[t] <- true;
      }
    }
  }

  local depotAInfo = {};
  local depotOpt1 = null;
  if ((RAIL_DEPOT_PLACE & 1) != 0) {
    local track2SideA = OpexRailDepotResolveSecondSide(planA, plan.doubleTrack == 1 ? planA2 : null, false, 0);
    local track2SideB = OpexRailDepotResolveSecondSide(planB, plan.doubleTrack == 1 ? planB2 : null, true, track2SideA);
    local corridor1 = OpexRailDepotSecondTrackTiles(tiles, planA, planB,
        plan.doubleTrack == 1 ? planA2 : null,
        plan.doubleTrack == 1 ? planB2 : null,
        plan.doubleTrack == 1 ? tiles2 : null,
        track2SideA, track2SideB);
    foreach (ck, cv in corridor1) forbiddenDepot1[ck] <- cv;
    if (plan.doubleTrack == 1) OpexRailDepotProtectCrossovers(tiles, forbiddenDepot1, clear1A, clear1B, null);
    depotOpt1 = { clearance = clear1A, clearanceB = clear1B, isDouble = (plan.doubleTrack == 1),
                  wantSide = -track2SideA, otherTiles = (plan.doubleTrack == 1 ? tiles2 : null),
                  corridor = corridor1, out = depotAInfo };
  }
  local depot = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexBuildDepot(tiles, forbiddenDepot1, depotOpt1)
      : OpexBuildDepot(tiles, forbiddenDepot1);
  local trkOps = budget.end("build_track");
  result.opcodes += trkOps;
  if (result.phaseOps.track < 0) result.phaseOps.track = 0;
  result.phaseOps.track += trkOps;
  if (depot == null) {
    OpexRollback(tiles, planA, planB, null, null, "OpexV190ExecuteRailPlan.3");
    result.actualCost = costs != null ? costs.GetCosts() : 0;
    result.reason = "DEPFAIL"; return result;
  }

  local primaryCost = costs.GetCosts();
  costs = null;

  /* RAIL-TRACK2-DECK-GUARD (b) : ponts et tunnels de voie 2 sur la carte reelle, apres voie 1
   * et depot 1, avant l'achat des trains. Echec : une replanification (V233L), puis simple voie
   * si permise, sinon annulation sans train. */
  if (plan.doubleTrack == 1 && tiles2 != null && planA2 != null && planB2 != null) {
    local deckCheck = OpexRailFindSecondTrackStructureIssue(tiles, plan.structures, planA, planB,
        tiles2, plan.structures2, planA2, planB2, depot);
    if (deckCheck != null) {
      local deckFirst = deckCheck;
      local deckOutcome = "rollback";
      if (DECISION_LOG) OpexDecide("RAIL_DECK", "phase=check outcome=fail src=" + candidate.src
          + " dst=" + candidate.dst + " track=" + deckCheck.track + " kind=" + deckCheck.kind
          + " idx=" + deckCheck.index + " from=" + deckCheck.from + " to=" + deckCheck.to
          + " tile=" + deckCheck.tile + " err=" + deckCheck.error
          + OpexRailDeckOccupants(deckCheck.from, deckCheck.to, depot));
      if (OpexIsLongGoodsCandidate(candidate) && OpexRailDeckReplan(catalog, candidate, plan, depot)) {
        tiles2 = plan.tiles2;
        planA2 = plan.planA2;
        planB2 = plan.planB2;
        deckCheck = OpexRailFindSecondTrackStructureIssue(tiles, plan.structures, planA, planB,
            tiles2, plan.structures2, planA2, planB2, depot);
        if (deckCheck == null) deckOutcome = "replan_ok";
      }
      if (deckCheck != null) {
        plan.doubleTrack = 0;
        plan.doubleTiles = 0;
        plan.tiles2 = null;
        plan.planA2 = null;
        plan.planB2 = null;
        plan.structures2 = null;
        plan.doubleReason <- "DECK2";
        plan.doubleSkip = 4;
        plan.doubleStep <- "DECK_" + deckFirst.kind + "_idx" + deckFirst.index;
        tiles2 = null;
        planA2 = null;
        planB2 = null;
        deckOutcome = OpexIsLongGoodsCandidate(candidate) ? "rollback" : "single";
      }
      if (DECISION_LOG) OpexDecide("RAIL_DECK", "phase=check outcome=" + deckOutcome + " src=" + candidate.src
          + " dst=" + candidate.dst + " kind=" + deckFirst.kind + " idx=" + deckFirst.index);
      if (deckOutcome == "rollback") {
        local rollbackCosts = AIAccounting();
        OpexRollback(tiles, planA, planB, depot, null, "OpexV190ExecuteRailPlan.10");
        result.actualCost = primaryCost + rollbackCosts.GetCosts();
        result.doubleReason = "DECK2";
        result.doubleSkip = 4;
        result.doubleStep <- plan.doubleStep;
        result.reason = "DOUBLEFAIL";
        if (DECISION_LOG) {
          OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
              + " phase=build reason=DECK2 step=" + plan.doubleStep + " ok=0 trains=0 rollback=1");
          OpexLongGoodsLog("REJECT", "src=" + candidate.src + " dst=" + candidate.dst + " reason=double_rollback");
        }
        return result;
      }
    }
  }

  local depot2 = null;
  local depot2Info = {};
  local depotLogs = [];
  local extraDepots = [];
  if ((RAIL_DEPOT_PLACE & 1) != 0 && ("tile" in depotAInfo)) {
    depotLogs.append({ tile = depotAInfo.tile, station = "A", index = depotAInfo.index,
                       distPlatform = depotAInfo.distPlatform, clearance = depotAInfo.clearance,
                       links = depotAInfo.links, reason = depotAInfo.reason });
  }
  local doubleCost = 0;
  local okD = false;

  local postPathCosts = AIAccounting();
  budget.begin();

  /* v233l_loop_depot : la conversion en boucle rend la voie 1 a sens unique
   * A->B. Le depot de voie 1 ne sort vers A qu'a contresens ; le train 1,
   * dont le premier ordre est A, y naissait perdu. Le train 1 nait donc au
   * depot de voie 2 (sens B->A, sortie garantie cote A), construit apres
   * lui ; s'il n'y a pas de boucle, il nait au depot 1 apres l'echec. */
  local loopDepot = (OpexIsLongGoodsCandidate(candidate)
      && plan.doubleTrack == 1 && tiles2 != null && planA2 != null && planB2 != null);
  local trains = loopDepot
      ? { built = 0, vehicles = [], rollbackVehicles = [], failed = false, failure = null, error = 0, diag = null }
      : OpexBuildTrains(catalog, candidate.cargo, candidate.kind, depot,
                        planA.station_exit, planB.station_exit, 1, candidate.loco,
                        candidate.wagons, candidate.platformLength, false,
                        -1, 0);
  if (!loopDepot && (trains.failed || trains.built == 0)) {
    local trnOps = budget.end("build_trains");
    result.opcodes += trnOps;
    if (result.phaseOps.trains < 0) result.phaseOps.trains = 0;
    result.phaseOps.trains += trnOps;
    result.error = trains.error;
    result.diag = trains.diag;
    OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.4");
    result.actualCost = primaryCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
    result.reason = (trains.failed && trains.failure == "ORDER") ? "ORDFAIL" : "NOTRAIN";
    return result;
  }

  if (plan.doubleTrack == 1 && tiles2 != null && planA2 != null && planB2 != null) {
    /* V233L : postPathCosts est encore ouvert. Un second AIAccounting
     * en restaurerait l'instantane et perdrait le cout de la voie 2. */
    local dCosts = null;
    if (!OpexIsLongGoodsCandidate(candidate)) dCosts = AIAccounting();
    local stIdA_exist = AIStation.GetStationID(planA.anchor);
    local stIdB_exist = AIStation.GetStationID(planB.anchor);
    local okA2 = false;
    local okB2 = false;
    if (OpexIsLongGoodsCandidate(candidate)) {
      okA2 = OpexLongGoodsBuildSinglePlatform(candidate, planA2, stIdA_exist, "stn_a2");
      okB2 = OpexLongGoodsBuildSinglePlatform(candidate, planB2, stIdB_exist, "stn_b2");
    } else {
      RAIL_DEMOLISH_REFUSED = 0;
      for (local i = 0; i < planA2.length; i++) OpexRailDemolish(planA2.anchor + planA2.step * i, "v190_dbl_a2");
      local refusedA2 = RAIL_DEMOLISH_REFUSED;
      for (local i = 0; i < planB2.length; i++) OpexRailDemolish(planB2.anchor + planB2.step * i, "v190_dbl_b2");
      local abortA2 = OpexRailDemolishAbort("v190_dbl_a2", refusedA2);
      local abortB2 = OpexRailDemolishAbort("v190_dbl_b2", RAIL_DEMOLISH_REFUSED - refusedA2);
      /* Refus de la garde : okA2/okB2 disent quelle extremite est perimee (STN_A2/STN_B2). */
      okA2 = !abortA2;
      okB2 = !abortB2;
      if (!abortA2 && !abortB2) {
        okA2 = AIRail.BuildRailStation(planA2.anchor, planA2.direction, 1, planA2.length, stIdA_exist);
        okB2 = AIRail.BuildRailStation(planB2.anchor, planB2.direction, 1, planB2.length, stIdB_exist);
      }
    }
    local tFail = -1;
    local conn2 = false;
    local connExitA2 = false;
    local connExitB2 = false;
    local trackFailure2 = {};
    local loopDiag = {};
    local secondRollbackVehicles = null;
    if (okA2 && okB2) {
      local trackOpt2 = { isDouble = true, trainLength = candidate.platformLength, initialBudget = plan.iterationBudget };
      if (OpexIsLongGoodsCandidate(candidate)) trackOpt2.repairContext <- {
        candidate = candidate, primary = tiles, planA = planA, planB = planB,
        depot = depot, repairs = 0, iterations = 0
      };
      tFail = OpexBuildTrack(tiles2, plan.structures2, trackFailure2, trackOpt2);
      local l2 = tiles2.len() - 1;
      connExitA2 = AIRail.AreTilesConnected(planA2.station_exit, tiles2[1], tiles2[2]);
      connExitB2 = AIRail.AreTilesConnected(tiles2[l2 - 2], tiles2[l2 - 1], planB2.station_exit);
      conn2 = (tFail == 0 && connExitA2 && connExitB2);
      if (conn2) {
        local forbiddenD = {};
        foreach (tile in tiles) forbiddenD[tile] <- true;
        forbiddenD[depot] <- true;
        local depotFront = AIRail.GetRailDepotFrontTile(depot);
        if (AIMap.IsValidTile(depotFront)) forbiddenD[depotFront] <- true;
        if (planA != null) {
          for (local i = 0; i < planA.length; i++) forbiddenD[planA.anchor + planA.step * i] <- true;
          if ("station_exit" in planA) forbiddenD[planA.station_exit] <- true;
          if ("lead" in planA) forbiddenD[planA.lead] <- true;
        }
        if (planB != null) {
          for (local i = 0; i < planB.length; i++) forbiddenD[planB.anchor + planB.step * i] <- true;
          if ("station_exit" in planB) forbiddenD[planB.station_exit] <- true;
          if ("lead" in planB) forbiddenD[planB.lead] <- true;
        }
        local clear2A = (RAIL_DEPOT_PLACE & 1) != 0
            ? OpexRailDepotThroatClearance(planA2.length, true) : 4;
        local clear2B = (RAIL_DEPOT_PLACE & 1) != 0
            ? OpexRailDepotThroatClearance(planB2.length, true) : 4;
        for (local k = 1; k <= clear2A && k < tiles2.len() - 1; k++) forbiddenD[tiles2[k]] <- true;
        for (local k = tiles2.len() - 2; k >= tiles2.len() - 1 - clear2B && k >= 1; k--) forbiddenD[tiles2[k]] <- true;
        local depotOpt2 = null;
        if ((RAIL_DEPOT_PLACE & 1) != 0) {
          local track1SideA2 = OpexRailDepotResolveSecondSide(planA2, planA, false, 0);
          local track1SideB2 = OpexRailDepotResolveSecondSide(planB2, planB, true, track1SideA2);
          local corridor2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, planA, planB, tiles, track1SideA2, track1SideB2);
          foreach (ck, cv in corridor2) forbiddenD[ck] <- cv;
          OpexRailDepotProtectCrossovers(tiles2, forbiddenD, clear2A, clear2B, null);
          depotOpt2 = { clearance = clear2A, clearanceB = clear2B, isDouble = true,
                        wantSide = -track1SideA2, otherTiles = tiles, corridor = corridor2, out = depot2Info };
        }
        depot2 = (RAIL_DEPOT_PLACE & 1) != 0
            ? OpexBuildDepot(tiles2, forbiddenD, depotOpt2)
            : OpexBuildDepot(tiles2, forbiddenD);
        local trainDepot = (depot2 != null) ? depot2 : depot;
        local first = null;
        if (loopDepot && depot2 != null) {
          first = OpexBuildTrains(catalog, candidate.cargo, candidate.kind, depot2,
                                  planA.station_exit, planB.station_exit, 1, candidate.loco,
                                  candidate.wagons, candidate.platformLength, false,
                                  -1, 0);
          if (first.failed || first.built == 0) {
            OpexLongGoodsLoopDepotLog(candidate, 1, depot2, "track2", "build_fail");
            secondRollbackVehicles = first.rollbackVehicles;
            first = null;
          }
        }
        local second = (loopDepot && first == null)
            ? { built = 0, vehicles = [], rollbackVehicles = [], failed = true, failure = "LOOP_DEPOT", error = 0, diag = null }
            : OpexBuildTrains(catalog, candidate.cargo, candidate.kind, trainDepot,
                              planA2.station_exit, planB2.station_exit, 1, candidate.loco,
                              candidate.wagons, candidate.platformLength, false);
        if (first != null) {
          if (secondRollbackVehicles == null) secondRollbackVehicles = [];
          foreach (vehicle in first.rollbackVehicles) secondRollbackVehicles.append(vehicle);
          if (second.failed || second.built == 0)
            foreach (vehicle in second.rollbackVehicles) secondRollbackVehicles.append(vehicle);
        }
        if (!second.failed && second.built > 0) {
            if (first != null) {
              foreach (vehicle in second.rollbackVehicles) secondRollbackVehicles.append(vehicle);
            } else {
              secondRollbackVehicles = second.rollbackVehicles;
            }
            local firstHead = (first != null) ? first.vehicles[0] : trains.vehicles[0];
            local loopLine = {
              mode = "rail",
              doubleTrack = 1,
              lineId = candidate.src,
              stationA = planA.station_exit,
              stationB = planB.station_exit,
              stationA2 = planA2.station_exit,
              stationB2 = planB2.station_exit,
              platformA = { anchor = planA.anchor, direction = planA.direction, step = planA.step, length = planA.length, station_exit = planA.station_exit, lead = planA.lead },
              platformB = { anchor = planB.anchor, direction = planB.direction, step = planB.step, length = planB.length, station_exit = planB.station_exit, lead = planB.lead },
              platformA2 = { anchor = planA2.anchor, direction = planA2.direction, step = planA2.step, length = planA2.length, station_exit = planA2.station_exit, lead = planA2.lead },
              platformB2 = { anchor = planB2.anchor, direction = planB2.direction, step = planB2.step, length = planB2.length, station_exit = planB2.station_exit, lead = planB2.lead },
              vehicles = [firstHead, second.vehicles[0]],
              tiles1 = tiles,
              tiles2 = tiles2,
              diag = loopDiag,
              isLongGoods = OpexIsLongGoodsCandidate(candidate) ? 1 : 0
            };
            /* V233L conserve sa boucle historique. V190-FIX1 reste en deux
             * voies isolees. */
            local networkOk = OpexIsLongGoodsCandidate(candidate)
                ? OpexConvertDoubleTrackToLoop(loopLine, loopDiag)
                : OpexRailVerifyDoubleTrackSplit(loopLine, depot, depot2);
            if (!networkOk && !OpexIsLongGoodsCandidate(candidate) && loopDiag != null)
              loopDiag.step <- "INDEPENDENT_TRACK_CHECK";
            if (networkOk) {
              if (first != null) {
                foreach (vehicle in first.vehicles) trains.vehicles.append(vehicle);
                foreach (vehicle in first.rollbackVehicles) trains.rollbackVehicles.append(vehicle);
                trains.built += first.built;
                /* Le gabarit de depart n'a pas les longueurs mesurees : elles viennent
                 * du train 1, lues plus bas pour result.trainLength et suivants. */
                trains.trainLength <- first.trainLength;
                trains.locoLength <- first.locoLength;
                trains.wagonLength <- first.wagonLength;
                trains.error = first.error;
                trains.diag = first.diag;
                OpexLongGoodsLoopDepotLog(candidate, 1, depot2, "track2", "first_order_A_with_flow");
                OpexLongGoodsLoopDepotLog(candidate, 2, depot2, "track2", "first_order_A_with_flow");
              }
              foreach (vehicle in second.vehicles) trains.vehicles.append(vehicle);
              foreach (vehicle in second.rollbackVehicles) trains.rollbackVehicles.append(vehicle);
              trains.built += second.built;
              okD = true;
              if (!OpexIsLongGoodsCandidate(candidate)) result.independentTracks <- true;
              if (dCosts != null) doubleCost = dCosts.GetCosts();
            }
          }
        }
      }
    if (!okD) {
      local failReason = (!okA2 || !okB2) ? "STN2FAIL" : (tFail != 0 || !conn2 ? "TRK2FAIL" : (depot2 == null ? "DEP2FAIL" : "LOOPFAIL"));
      local failDetail = "NONE";
      local trk2Fields = "";
      if (failReason == "STN2FAIL") {
        failDetail = (!okA2 ? "STN_A2" : "STN_B2");
        if (!okB2 && OpexIsLongGoodsCandidate(candidate) && ("dstTown" in candidate))
          OpexLongGoodsFunnelInvalidate(candidate.dstTown, planB.anchor);
      } else if (failReason == "TRK2FAIL") {
        if (tFail != 0) {
          local err = ("error" in trackFailure2) ? trackFailure2.error : 0;
          local idxFail = ("index" in trackFailure2) ? trackFailure2.index : -1;
          failDetail = "TRACK_FAIL_idx" + idxFail + "_err" + err;
          /* Occupant sous le tablier du pont refuse : journal seul, sous DECISION_LOG et hors
           * de rail_track2_deck_guard, pour que le bras de reference le nomme aussi. */
          if (DECISION_LOG && idxFail >= 0 && idxFail + 1 < tiles2.len()
              && ("kind" in trackFailure2) && trackFailure2.kind == "bridge") {
            OpexDecide("RAIL_DECK", "phase=trk2fail src=" + candidate.src + " dst=" + candidate.dst
                + " idx=" + idxFail + " err=" + err + " from=" + tiles2[idxFail] + " to=" + tiles2[idxFail + 1]
                + " depot1=" + depot + " guard=1"
                + OpexRailDeckOccupants(tiles2[idxFail], tiles2[idxFail + 1], depot));
          }
        } else if (!connExitA2) {
          failDetail = "CONN_EXIT_A2";
        } else {
          failDetail = "CONN_EXIT_B2";
        }
        /* RAIL-JOURNAL : avant le retour arriere qui remet tiles2 a null. */
        if (DECISION_LOG) trk2Fields = OpexRailSecondTrackFailFields(tiles2, trackFailure2);
      } else if (failReason == "DEP2FAIL") {
        failDetail = "DEPOT2_BUILD";
      } else if (failReason == "LOOPFAIL") {
        failDetail = ("step" in loopDiag) ? loopDiag.step : "CONVERT_FAIL";
      }

      local primaryIntact = OpexRailRollbackDoubleTrack(tiles, planA, planB, depot,
                                                         tiles2, planA2, planB2, depot2,
                                                         secondRollbackVehicles);
      tiles2 = null; planA2 = null; planB2 = null; depot2 = null;

      if (!primaryIntact) {
        failReason = "PRIMARY_BROKEN";
        result.doubleReason = failReason;
        result.doubleSkip = 4;
        result.doubleStep <- failDetail;
        if (DECISION_LOG) {
          OpexDecide("V190", "action=fallback_single line=" + candidate.src + "->" + candidate.dst + " trains=0 reason=" + failReason + " step=" + failDetail + " skip=4" + trk2Fields);
        }
        OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.5");
        result.actualCost = primaryCost + doubleCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
        result.reason = "PRIMARY_BROKEN";
        result.ok = false;
        return result;
      }

      result.doubleReason = failReason;
      result.doubleSkip = 4;
      result.doubleStep <- failDetail;
      if (DECISION_LOG) {
        OpexDecide("V190", "action=fallback_single line=" + candidate.src + "->" + candidate.dst + " trains=1 reason=" + failReason + " step=" + failDetail + " skip=4" + trk2Fields);
      }
    }
  } else {
    local skipVal = (("doubleSkip" in plan) ? plan.doubleSkip : -1);
    local reasonVal = (("doubleReason" in plan) ? plan.doubleReason : "NOPLAN2");
    local stepVal = (("doubleStep" in plan) ? plan.doubleStep : "PLANNING");
    result.doubleReason = reasonVal;
    result.doubleSkip = skipVal;
    result.doubleStep <- stepVal;
    if (DECISION_LOG) {
      OpexDecide("V190", "action=fallback_single line=" + candidate.src + "->" + candidate.dst + " trains=1 reason=" + reasonVal + " step=" + stepVal + " skip=" + skipVal);
    }
  }

  if (OpexIsLongGoodsCandidate(candidate) && !okD) {
    OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.6");
    result.actualCost = primaryCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
    result.reason = "DOUBLEFAIL";
    if (DECISION_LOG) {
      OpexLongGoodsLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
          + " phase=build reason=" + result.doubleReason
          + " step=" + (("doubleStep" in result) ? result.doubleStep : "NONE") + " ok=0"
          + " trains=0 rollback=1");
      OpexLongGoodsLog("REJECT", "src=" + candidate.src + " dst=" + candidate.dst + " reason=double_rollback");
    }
    return result;
  }
  if (loopDepot && trains.built == 0) {
    /* Repli mono sans boucle : aucune signalisation a sens unique, le depot
     * de voie 1 dessert A sans contresens. */
    trains = OpexBuildTrains(catalog, candidate.cargo, candidate.kind, depot,
                             planA.station_exit, planB.station_exit, 1, candidate.loco,
                             candidate.wagons, candidate.platformLength, false,
                             -1, 0);
    if (trains.failed || trains.built == 0) {
      local trnOps = budget.end("build_trains");
      result.opcodes += trnOps;
      if (result.phaseOps.trains < 0) result.phaseOps.trains = 0;
      result.phaseOps.trains += trnOps;
      result.error = trains.error;
      result.diag = trains.diag;
      OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.7");
      result.actualCost = primaryCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
      result.reason = (trains.failed && trains.failure == "ORDER") ? "ORDFAIL" : "NOTRAIN";
      return result;
    }
    OpexLongGoodsLoopDepotLog(candidate, 1, depot, "track1", "mono_no_oneway");
  }
  local depotB = null;
  local depotB2 = null;
  local midDepots = [];
  local depotMidSkip = null;
  if ((RAIL_DEPOT_PLACE & 1) != 0 && okD && depot2 != null && ("tile" in depot2Info)) {
    depotLogs.append({ tile = depot2Info.tile, station = "A2", index = depot2Info.index,
                       distPlatform = depot2Info.distPlatform, clearance = depot2Info.clearance,
                       links = depot2Info.links, reason = depot2Info.reason });
  }
  if ((RAIL_DEPOT_PLACE & (2 | 8)) != 0) {
    local spacing1 = OpexRailDepotSpacing(tiles, candidate.loco.id, okD && OpexIsLongGoodsCandidate(candidate) ? 1 : 0);
    local clearA1 = OpexRailDepotThroatClearance(planA.length, okD);
    local clearB1 = OpexRailDepotThroatClearance(planB.length, okD);
    local track2SideA = OpexRailDepotResolveSecondSide(planA, okD ? planA2 : null, false, 0);
    local track2SideB = OpexRailDepotResolveSecondSide(planB, okD ? planB2 : null, true, track2SideA);
    local corridorB1 = OpexRailDepotSecondTrackTiles(tiles, planA, planB,
        okD ? planA2 : null, okD ? planB2 : null, okD ? tiles2 : null,
        track2SideA, track2SideB);
    local forbB1 = {};
    foreach (fk, fv in forbiddenDepot1) forbB1[fk] <- fv;
    foreach (ck, cv in corridorB1) forbB1[ck] <- cv;
    forbB1[depot] <- true;
    local dfA1 = AIRail.GetRailDepotFrontTile(depot);
    if (AIMap.IsValidTile(dfA1)) forbB1[dfA1] <- true;
    if (okD && tiles2 != null) {
      foreach (t in tiles2) forbB1[t] <- true;
      if (depot2 != null) {
        forbB1[depot2] <- true;
        local dfA2 = AIRail.GetRailDepotFrontTile(depot2);
        if (AIMap.IsValidTile(dfA2)) forbB1[dfA2] <- true;
      }
      OpexRailDepotProtectCrossovers(tiles, forbB1, clearA1, clearB1, depot);
    }
    local idxA1 = ("index" in depotAInfo) ? depotAInfo.index : OpexRailDepotFrontIndex(tiles, depot, 1);
    local resB1 = null;
    if ((RAIL_DEPOT_PLACE & 2) != 0) {
      resB1 = OpexBuildArrivalDepotB(tiles, forbB1, clearB1, idxA1, depot, spacing1.R, depotLogs,
          { wantSide = -track2SideB, otherTiles = (okD ? tiles2 : null), strictSide = true });
      if (resB1 != null) {
        depotB = resB1.tile;
        extraDepots.append(depotB);
      }
    }
    if (okD && tiles2 != null && depot2 != null) {
      local track1SideA2 = OpexRailDepotResolveSecondSide(planA2, planA, false, 0);
      local track1SideB2 = OpexRailDepotResolveSecondSide(planB2, planB, true, track1SideA2);
      local corridorB2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, planA, planB, tiles, track1SideA2, track1SideB2);
      local forbB2 = {};
      foreach (ck, cv in corridorB2) forbB2[ck] <- cv;
      foreach (t in tiles) forbB2[t] <- true;
      forbB2[depot] <- true;
      if (AIMap.IsValidTile(dfA1)) forbB2[dfA1] <- true;
      if (depotB != null) {
        forbB2[depotB] <- true;
        local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
        if (AIMap.IsValidTile(dfB1)) forbB2[dfB1] <- true;
      }
      local spacing2 = OpexRailDepotSpacing(tiles2, candidate.loco.id, OpexIsLongGoodsCandidate(candidate) ? -1 : 0);
      local clearA2 = OpexRailDepotThroatClearance(planA2.length, true);
      local clearB2 = OpexRailDepotThroatClearance(planB2.length, true);
      OpexRailDepotProtectCrossovers(tiles2, forbB2, clearA2, clearB2, depot2);
      local idxA2 = ("index" in depot2Info) ? depot2Info.index : OpexRailDepotFrontIndex(tiles2, depot2, 1);
      local resB2 = null;
      if ((RAIL_DEPOT_PLACE & 2) != 0) {
        resB2 = OpexBuildArrivalDepotB(tiles2, forbB2, clearB2, idxA2, depot2, spacing2.R, depotLogs,
            { wantSide = -track1SideB2, otherTiles = tiles, strictSide = true }, "B2");
        if (resB2 != null) {
          depotB2 = resB2.tile;
          extraDepots.append(depotB2);
        }
      }
      /* Sur une boucle convertie par OpexConvertDoubleTrackToLoop (PBS_ONEWAY poses sur
       * tiles et tiles2), poser les depots intermediaires tous les D tuiles. */
      if ((RAIL_DEPOT_PLACE & 8) != 0 && OpexIsLongGoodsCandidate(candidate)) {
        if (depotB != null) {
          forbB1[depotB] <- true;
          local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
          if (AIMap.IsValidTile(dfB1)) forbB1[dfB1] <- true;
        }
        if (depotB2 != null) {
          forbB1[depotB2] <- true;
          forbB2[depotB2] <- true;
          local dfB2 = AIRail.GetRailDepotFrontTile(depotB2);
          if (AIMap.IsValidTile(dfB2)) {
            forbB1[dfB2] <- true;
            forbB2[dfB2] <- true;
          }
        }
        local idxB1 = resB1 != null ? resB1.index : (tiles.len() - 1 - clearB1);
        local diag1 = {};
        local mid1 = OpexRailDepotBuildIntermediate(tiles, 1, clearA1, clearB1, forbB1,
            spacing1, idxA1, idxB1, depotLogs, -1,
            { wantSide = -track2SideA, otherTiles = tiles2, strictSide = true },
            { requirePBS = true, track = "double", platformLength = planA.length,
              hasEndDepot = true, diag = diag1 });
        foreach (mt in mid1) {
          midDepots.append(mt);
          extraDepots.append(mt);
          forbB2[mt] <- true;
          local mf = AIRail.GetRailDepotFrontTile(mt);
          if (AIMap.IsValidTile(mf)) forbB2[mf] <- true;
        }
        local idxB2 = resB2 != null ? resB2.index : (tiles2.len() - 1 - clearB2);
        local diag2 = {};
        local mid2 = OpexRailDepotBuildIntermediate(tiles2, -1, clearA2, clearB2, forbB2,
            spacing2, idxB2, idxA2, depotLogs, -1,
            { wantSide = -track1SideA2, otherTiles = tiles, strictSide = true },
            { requirePBS = true, track = "double", platformLength = planA2.length,
              hasEndDepot = true, diag = diag2 });
        foreach (mt in mid2) {
          midDepots.append(mt);
          extraDepots.append(mt);
        }
        if (midDepots.len() == 0) {
          depotMidSkip = { reason = ("reason" in diag1) ? diag1.reason : "no_site",
                           len = spacing1.S, D = spacing1.D, track = "double" };
        }
      } else if ((RAIL_DEPOT_PLACE & 8) != 0) {
        if (depotB != null) {
          forbB1[depotB] <- true;
          local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
          if (AIMap.IsValidTile(dfB1)) forbB1[dfB1] <- true;
        }
        forbB2[depot2] <- true;
        local dfA2 = AIRail.GetRailDepotFrontTile(depot2);
        if (AIMap.IsValidTile(dfA2)) forbB2[dfA2] <- true;
        if (depotB2 != null) {
          forbB1[depotB2] <- true;
          forbB2[depotB2] <- true;
          local dfB2 = AIRail.GetRailDepotFrontTile(depotB2);
          if (AIMap.IsValidTile(dfB2)) {
            forbB1[dfB2] <- true;
            forbB2[dfB2] <- true;
          }
        }
        local idxB1 = resB1 != null ? resB1.index : (tiles.len() - 1 - clearB1);
        local diag1 = {};
        local mid1 = OpexRailDepotBuildIntermediate(tiles, 1, clearA1, clearB1, forbB1,
            spacing1, idxA1, idxB1, depotLogs, -1,
            { wantSide = -track2SideA, wantSideB = -track2SideB,
              otherTiles = tiles2, strictSide = true },
            { requirePBS = false, track = "double", platformLength = planA.length,
              hasEndDepot = (resB1 != null), diag = diag1 });
        foreach (mt in mid1) {
          midDepots.append(mt);
          extraDepots.append(mt);
          forbB2[mt] <- true;
          local mf = AIRail.GetRailDepotFrontTile(mt);
          if (AIMap.IsValidTile(mf)) forbB2[mf] <- true;
        }
        local idxB2 = resB2 != null ? resB2.index : (tiles2.len() - 1 - clearB2);
        local diag2 = {};
        local mid2 = OpexRailDepotBuildIntermediate(tiles2, 1, clearA2, clearB2, forbB2,
            spacing2, idxA2, idxB2, depotLogs, -1,
            { wantSide = -track1SideA2, wantSideB = -track1SideB2,
              otherTiles = tiles, strictSide = true },
            { requirePBS = false, track = "double", platformLength = planA2.length,
              hasEndDepot = (resB2 != null), diag = diag2 });
        foreach (mt in mid2) {
          midDepots.append(mt);
          extraDepots.append(mt);
        }
        if (midDepots.len() == 0) {
          depotMidSkip = { reason = ("reason" in diag1) ? diag1.reason : "no_site",
                           len = spacing1.S, D = spacing1.D, track = "double" };
        }
      }
    } else if ((RAIL_DEPOT_PLACE & 8) != 0) {
      local forbMid1 = {};
      foreach (fk, fv in forbB1) forbMid1[fk] <- fv;
      if (depotB != null) {
        forbMid1[depotB] <- true;
        local dfB1 = AIRail.GetRailDepotFrontTile(depotB);
        if (AIMap.IsValidTile(dfB1)) forbMid1[dfB1] <- true;
      }
      OpexRailDepotProtectCrossovers(tiles, forbMid1, clearA1, clearB1, depot);
      local idxB1 = resB1 != null ? resB1.index : (tiles.len() - 1 - clearB1);
      local diag1 = {};
      local mid1 = OpexRailDepotBuildIntermediate(tiles, 1, clearA1, clearB1, forbMid1,
          spacing1, idxA1, idxB1, depotLogs, -1,
          { wantSide = -track2SideA, wantSideB = -track2SideB,
            otherTiles = null, strictSide = true,
            leaveParallelFree = (track2SideA == 0 && track2SideB == 0) },
          { requirePBS = false, track = "single", platformLength = planA.length,
            hasEndDepot = (resB1 != null), diag = diag1 });
      foreach (mt in mid1) {
        midDepots.append(mt);
        extraDepots.append(mt);
      }
      if (midDepots.len() == 0) {
        depotMidSkip = { reason = ("reason" in diag1) ? diag1.reason : "no_site",
                         len = spacing1.S, D = spacing1.D, track = "single" };
      }
    }
  }
  local started = [];
  local startFailed = false;
  foreach (train in trains.vehicles) {
    if (!AIVehicle.StartStopVehicle(train)) {
      startFailed = true;
      trains.failed = true;
      trains.failure = "START";
      trains.error = AIError.GetLastError();
      break;
    }
    started.append(train);
  }
  if (startFailed) {
    foreach (train in started) {
      AIVehicle.StartStopVehicle(train);
    }
    local trnOps = budget.end("build_trains");
    result.opcodes += trnOps;
    if (result.phaseOps.trains < 0) result.phaseOps.trains = 0;
    result.phaseOps.trains += trnOps;
    result.error = trains.error;
    result.diag = trains.diag;
    if ((RAIL_DEPOT_PLACE & (2 | 8)) != 0) OpexRailDepotDemolishExtras(extraDepots);
    if (tiles2 != null) OpexRollback(tiles2, planA2, planB2, depot2, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.8");
    OpexRollback(tiles, planA, planB, depot, trains.rollbackVehicles, "OpexV190ExecuteRailPlan.9");
    result.actualCost = primaryCost + doubleCost + (postPathCosts != null ? postPathCosts.GetCosts() : 0);
    result.reason = "STARTFAIL";
    return result;
  }

  local trnOps = budget.end("build_trains");
  result.opcodes += trnOps;
  if (result.phaseOps.trains < 0) result.phaseOps.trains = 0;
  result.phaseOps.trains += trnOps;
  result.ok = true;
  result.reason = "OK";
  result.trains = trains.built;
  result.trainLength = trains.trainLength;
  result.locoLength = trains.locoLength;
  result.wagonLength = trains.wagonLength;
  result.vehicles = trains.vehicles;
  result.actualCost = primaryCost + doubleCost + postPathCosts.GetCosts();
  OpexApplyRailActualCapital(candidate, result.actualCost);
  result.capital = candidate.capital;
  result.stationA = planA.station_exit;
  result.stationB = planB.station_exit;
  result.depot = depot;
  result.platformA = { anchor = planA.anchor, direction = planA.direction, step = planA.step,
                       length = planA.length, station_exit = planA.station_exit, lead = planA.lead };
  result.platformB = { anchor = planB.anchor, direction = planB.direction, step = planB.step,
                       length = planB.length, station_exit = planB.station_exit, lead = planB.lead };
  result.doubleTrack = (okD ? 1 : 0);
  if (okD) {
    if (OpexIsLongGoodsCandidate(candidate) && DECISION_LOG) OpexLongGoodsLog("DOUBLE",
        "src=" + candidate.src + " dst=" + candidate.dst + " phase=build reason=OK ok=1 trains=" + result.trains);
    result.oneWayLoop <- !("independentTracks" in result) || !result.independentTracks;
    if (depot2 != null) {
      result.depot2 <- depot2;
      result.stationA2 <- planA2.station_exit;
      result.stationB2 <- planB2.station_exit;
      result.platformA2 <- { anchor = planA2.anchor, direction = planA2.direction, step = planA2.step, length = planA2.length };
      result.platformB2 <- { anchor = planB2.anchor, direction = planB2.direction, step = planB2.step, length = planB2.length };
    }
    if (DECISION_LOG) {
      OpexDecide("V190", "action=build_double line=" + candidate.src + "->" + candidate.dst + " trains=" + result.trains + " reason=OK");
    }
  }
  if ((RAIL_DEPOT_PLACE & 2) != 0) {
    if (depotB != null) result.depotB <- depotB;
    if (depotB2 != null) result.depotB2 <- depotB2;
  }
  if ((RAIL_DEPOT_PLACE & 8) != 0) {
    if (midDepots.len() > 0) result.midDepots <- midDepots;
    if (depotMidSkip != null) result.depotMidSkip <- depotMidSkip;
  }
  if (RAIL_DEPOT_PLACE > 0 && depotLogs.len() > 0) result.depotLogs <- depotLogs;
  return result;
}

/* Prepare la recherche de seconde voie d'une ligne existante, SANS lancer l'A*.
 * ok=false => pas de pathfinder a poser (raison dans .reason). */
function OpexPrepareUpgradeSearch(line, hardCap = 10000)
{
  local prep = { ok = false, reason = "", dualA = null, dualB = null, ignored = null,
                 forbidden = null, iterationBudget = hardCap, planA = null, planB = null,
                 stationIdA = -1, stationIdB = -1 };
  if (line == null || (("doubleTrack" in line) && line.doubleTrack == 1)) {
    prep.reason = "ALREADY_DOUBLE";
    return prep;
  }
  if (!("platformA" in line) || !("platformB" in line) || line.platformA == null || line.platformB == null) {
    prep.reason = "NOPLATFORM";
    return prep;
  }
  local stationIdA = AIStation.GetStationID(line.stationA);
  local stationIdB = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(stationIdA) || !AIStation.IsValidStation(stationIdB)) {
    prep.reason = "NOSTATION";
    return prep;
  }

  local forbidden = {};
  if (("depot" in line) && line.depot != null) {
    forbidden[line.depot] <- true;
    local df = AIRail.GetRailDepotFrontTile(line.depot);
    if (AIMap.IsValidTile(df)) forbidden[df] <- true;
  }
  if ((RAIL_DEPOT_PLACE & 2) != 0 && ("depotB" in line) && line.depotB != null
      && AIRail.IsRailDepotTile(line.depotB)) {
    forbidden[line.depotB] <- true;
    local dfB = AIRail.GetRailDepotFrontTile(line.depotB);
    if (AIMap.IsValidTile(dfB)) forbidden[dfB] <- true;
  }
  if ((RAIL_DEPOT_PLACE & 8) != 0 && ("midDepots" in line) && line.midDepots != null) {
    foreach (mt in line.midDepots) {
      if (mt != null && AIMap.IsValidTile(mt) && AIRail.IsRailDepotTile(mt)) {
        forbidden[mt] <- true;
        local mf = AIRail.GetRailDepotFrontTile(mt);
        if (AIMap.IsValidTile(mf)) forbidden[mf] <- true;
      }
    }
  }
  local planA = line.platformA;
  local planB = line.platformB;
  for (local i = 0; i < planA.length; i++) forbidden[planA.anchor + planA.step * i] <- true;
  for (local i = 0; i < planB.length; i++) forbidden[planB.anchor + planB.step * i] <- true;

  local dualA = [];
  foreach (plan in OpexJoinPlatformPlans(planA, stationIdA)) {
    if (OpexSameStationEnd(plan, planA) && !OpexPlanHitsSet(plan, forbidden)) dualA.append(plan);
  }
  local dualB = [];
  foreach (plan in OpexJoinPlatformPlans(planB, stationIdB)) {
    if (OpexSameStationEnd(plan, planB) && !OpexPlanHitsSet(plan, forbidden)) dualB.append(plan);
  }
  if (dualA.len() == 0 || dualB.len() == 0) {
    prep.reason = "NOSPOT";
    return prep;
  }
  local ignored = [];
  foreach (tile, ignoredVal in forbidden) ignored.append(tile);
  prep.ok = true;
  prep.reason = "OK";
  prep.dualA = dualA;
  prep.dualB = dualB;
  prep.ignored = ignored;
  prep.forbidden = forbidden;
  prep.planA = planA;
  prep.planB = planB;
  prep.stationIdA = stationIdA;
  prep.stationIdB = stationIdB;
  return prep;
}

/* Pose la seconde voie une fois l'A* termine. search.iterations est ignore ici
 * (l'upgrade n'entre pas dans le denominateur du classement des candidats). */
/* RAIL_UPGRADE_TRACKFAIL (mesure seule, appele sous DECISION_LOG, branche d'echec seulement) :
 * cause d'un TRACKFAIL du doublement. Multimodal 1930 au defaut du 13/12 (3 parties) : 0/10
 * doublements reussis entre 100 et 199 tuiles, 8 TRACKFAIL sans cause journalisee.
 * Le chemin reussi ne change pas d'un opcode (test_rail_second_depot fige ses couts) : la pose
 * n'a pas de capture, la sonde relit la carte avant le retour arriere, sans commande.
 * - last_err : AIError.GetLastError() a l'entree, erreur de la derniere commande de la pose :
 *   c'est celle de l'echec seulement quand la commande refusee est la derniere posee ;
 *   257 = ERR_NOT_ENOUGH_CASH (ERR_CAT_GENERAL << 8 = 256, puis NOT_ENOUGH_CASH) ; cash = caisse ;
 * - idx : premier triplet du trace qui n'est pas raccorde, en suivant les memes cas que
 *   OpexBuildTrack (aller-retour et bout de franchissement ignores ; pont ou tunnel entre cur et
 *   next lu comme ouvrage) ; -1 si tout est raccorde malgre failed > 0 (pose refusee sur une
 *   piece deja la) ;
 * - kind rail, bridge ou tunnel ; tile ; drapeaux de la tuile : buildable, rail, station,
 *   road, road_station, water, owner (self, other ou none), slope, steep ; dup = premiere
 *   occurrence anterieure de la tuile dans le trace, -1 sinon ;
 * - exit : sorties de quai A2 et B2 raccordees (1) ou non (0) ; a_exit, t0, t1 et b_exit, tn,
 *   tn1 : sorties de quai et bouts du trace, pour les echecs de sortie a voie complete ;
 *   t2 et d12 = Manhattan(t1, t2) : d12 > 1 = ouvrage partant du lead A2 (exit A toujours 0 sous
 *   AreTilesConnected, rail_upgrade_exit_fix) ;
 * - len2, run2, fail_from_a, fail_to_b : OpexRailTrack2FailFields, position de l'echec.
 * Aucune decision n'en depend. */
function OpexRailUpgradeTrackFailLog(line, tiles2, structures2, planA2, planB2, trackFailed)
{
  local lastErr = AIError.GetLastError();
  local last = tiles2.len() - 1;
  local idx = -1;
  local kind = "none";
  for (local i = 1; i < last && idx < 0; i++) {
    local prev = tiles2[i - 1];
    local cur = tiles2[i];
    local next = tiles2[i + 1];
    if (prev == next || AIMap.DistanceManhattan(prev, cur) > 1) continue;
    if (AIMap.DistanceManhattan(cur, next) > 1) {
      local planned = OpexPlannedStructureKind(structures2, cur, next);
      local tunnel = planned == "tunnel" || (planned == null && AITunnel.GetOtherTunnelEnd(cur) == next);
      local built = tunnel ? (AITunnel.IsTunnelTile(cur) && AITunnel.GetOtherTunnelEnd(cur) == next)
                           : (AIBridge.IsBridgeTile(cur) && AIBridge.GetOtherBridgeEnd(cur) == next);
      if (!built) {
        idx = i;
        kind = tunnel ? "tunnel" : "bridge";
      }
    } else if (!AIRail.AreTilesConnected(prev, cur, next)) {
      idx = i;
      kind = "rail";
    }
  }
  local exitA = AIRail.AreTilesConnected(planA2.station_exit, tiles2[1], tiles2[2]) ? 1 : 0;
  local exitB = AIRail.AreTilesConnected(tiles2[last - 2], tiles2[last - 1], planB2.station_exit) ? 1 : 0;
  local fields = "line=" + line.lineId + " cargo=" + line.cargo
      + " dist=" + (("distance" in line) ? line.distance : -1)
      + " failed=" + trackFailed + " last_err=" + lastErr
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
      + " idx=" + idx + " kind=" + kind + " exit=" + exitA + exitB
      + " a_exit=" + planA2.station_exit + " t0=" + tiles2[0] + " t1=" + tiles2[1]
      + " t2=" + tiles2[2] + " d12=" + AIMap.DistanceManhattan(tiles2[1], tiles2[2])
      + " b_exit=" + planB2.station_exit + " tn=" + tiles2[last] + " tn1=" + tiles2[last - 1]
      + OpexRailSecondTrackFailFields(tiles2, idx >= 0 ? { index = idx } : null);
  if (idx >= 0) {
    local cur = tiles2[idx];
    local owner = AITile.GetOwner(cur);
    local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
    local dup = -1;
    for (local j = 0; j < idx && dup < 0; j++) if (tiles2[j] == cur) dup = j;
    fields += " tile=" + cur + " buildable=" + (AITile.IsBuildable(cur) ? 1 : 0)
        + " rail=" + (AIRail.IsRailTile(cur) ? 1 : 0)
        + " station=" + (AITile.IsStationTile(cur) ? 1 : 0)
        + " road=" + (AIRoad.IsRoadTile(cur) ? 1 : 0)
        + " road_station=" + (AIRoad.IsRoadStationTile(cur) ? 1 : 0)
        + " water=" + (AITile.IsWaterTile(cur) ? 1 : 0)
        + " owner=" + (owner == me ? "self" : (owner == AICompany.COMPANY_INVALID ? "none" : "other"))
        + " slope=" + AITile.GetSlope(cur) + " steep=" + (AITile.IsSteepSlope(AITile.GetSlope(cur)) ? 1 : 0)
        + " dup=" + dup;
  }
  OpexDecide("RAIL_UPGRADE_TRACKFAIL", fields);
}

function OpexExecuteUpgradeAfterSearch(catalog, budget, line, search, prep)
{
  /* Les appels de methode conservent leur receveur pendant les suspensions
   * NoAI. Les surcharges restent locales a cet achat, sans .call ni echange
   * temporaire d'une fonction globale. */
  local request = {
    execute = OpexBuildUpgradeWithDepot,
    line = line, prep = prep, reuse = false,
    OpexBuildDepot = OpexSecondDepotSelect
  };
  local result = request.execute(catalog, budget, line, search, prep);
  if (request.reuse && result.ok) {
    result.depot2 = null;
    result.platformA2.reuseFirstDepot <- true;
    OpexDropFleetProjection(this, line);
  }
  return result;
}

function OpexBuildUpgradeWithDepot(catalog, budget, line, search, prep)
{
  local result = { ok = false, reason = "", cost = 0, train = null, depot2 = null,
                   stationA2 = null, stationB2 = null, platformA2 = null, platformB2 = null };
  if (search.path == false || search.path == null) {
    result.reason = "NOPATH";
    return result;
  }
  local tiles2 = OpexResolveSearchTiles(search);
  local structures2 = OpexResolveSearchStructures(search);
  if (tiles2.len() < 3) {
    result.reason = "SHORT";
    return result;
  }
  local planA2 = OpexMatchPlan(prep.dualA, tiles2[0]);
  local planB2 = OpexMatchPlan(prep.dualB, tiles2[tiles2.len() - 1]);
  if (planA2 == null || planB2 == null) {
    result.reason = "NOMATCH";
    return result;
  }
  if (!OpexJoinPathIsDedicated(tiles2)) {
    result.reason = "OVERLAP";
    return result;
  }
  for (local i = 1; i < tiles2.len() - 1; i++) {
    if (tiles2[i] in prep.forbidden) {
      result.reason = "OVERLAP";
      return result;
    }
  }

  local wagon = (line.cargo in catalog.wagonByCargo) ? catalog.wagonByCargo[line.cargo] : null;
  if (wagon == null) { result.reason = "NOWAGON"; return result; }
  local depotCost = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_DEPOT);
  local trackCost = tiles2.len() * catalog.costTrackPerTile + (planA2.length + planB2.length) * catalog.costStation + depotCost;
  /* rail_upgrade_quote : devis exact des quais A2/B2 et de la voie 2 en mode test (ponts,
   * tunnels et terrain compris), comme la pose neuve (OpexSimulateRailInfraCost). Le forfait
   * par tuile laissait la caisse s'epuiser en pleine pose : RAIL_UPGRADE_TRACKFAIL au defaut du
   * 13/12, last_err 257 (ERR_NOT_ENOUGH_CASH) et 40 a 53 pieces refusees d'affilee, puis retour
   * arriere qui demolit ce qui a ete paye. Un devis impossible rend QUOTEFAIL sans rien poser. */
  {
    local quoteA = clone planA2;
    quoteA.stationId <- prep.stationIdA;
    local quoteB = clone planB2;
    quoteB.stationId <- prep.stationIdB;
    local quoteFailure = DECISION_LOG ? {} : null;
    local infra = OpexSimulateRailInfraCost({ planA = quoteA, planB = quoteB, tiles = tiles2,
                                              structures = structures2 }, quoteFailure);
    if (DECISION_LOG) {
      OpexDecide("RAIL_UPGRADE_QUOTE", "line=" + line.lineId + " flat=" + trackCost
          + " quote=" + (infra == null ? -1 : infra + depotCost)
          + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
          + ((quoteFailure != null && ("reason" in quoteFailure))
              ? " fail=" + quoteFailure.reason + " err=" + quoteFailure.error : ""));
    }
    if (infra == null) {
      result.reason = "QUOTEFAIL";
      return result;
    }
    trackCost = infra + depotCost;
  }
  local trainCost = line.loco.price + line.wagons * wagon.price + OpexRailSecondaryWagonsPrice(catalog, line);
  local totalNeeded = trackCost + trainCost;
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < totalNeeded) {
    /* rail_upgrade_quote : _expandRailLines ne relance pas l'A* de cette ligne avant que la
     * caisse couvre ce besoin exact (18 devis refuses en 1935 sur une meme ligne sans memoire). */
    RAIL_UPGRADE_QUOTE_NEED[line.lineId] <- totalNeeded;
    result.reason = "CASH";
    return result;
  }

  local costs = AIAccounting();
  OpexAirInvalidateSiteValidity();
  RAIL_DEMOLISH_REFUSED = 0;
  for (local i = 0; i < planA2.length; i++) OpexRailDemolish(planA2.anchor + planA2.step * i, "upgrade_a2");
  local refusedA = RAIL_DEMOLISH_REFUSED;
  for (local i = 0; i < planB2.length; i++) OpexRailDemolish(planB2.anchor + planB2.step * i, "upgrade_b2");
  local abortA = OpexRailDemolishAbort("upgrade_a2", refusedA);
  local abortB = OpexRailDemolishAbort("upgrade_b2", RAIL_DEMOLISH_REFUSED - refusedA);
  local okA = !abortA;
  local okB = !abortB;
  if (!abortA && !abortB) {
    okA = AIRail.BuildRailStation(planA2.anchor, planA2.direction, 1, planA2.length, prep.stationIdA);
    okB = AIRail.BuildRailStation(planB2.anchor, planB2.direction, 1, planB2.length, prep.stationIdB);
  }
  local joinedA = AIStation.GetStationID(planA2.anchor) == prep.stationIdA;
  local joinedB = AIStation.GetStationID(planB2.anchor) == prep.stationIdB;
  if (!okA || !okB || !joinedA || !joinedB) {
    OpexRollback(null, planA2, planB2, null, null, "OpexExecuteUpgradeAfterSearch.1");
    result.reason = "STATIONFAIL";
    return result;
  }

  local trackFailed = OpexBuildTrack(tiles2, structures2);
  local last = tiles2.len() - 1;
  local connected = trackFailed == 0 &&
      AIRail.AreTilesConnected(planA2.station_exit, tiles2[1], tiles2[2]) &&
      AIRail.AreTilesConnected(tiles2[last - 2], tiles2[last - 1], planB2.station_exit);
  if (!connected) {
    /* rail_upgrade_exit_fix : l'A* peut faire partir la voie 2 du lead A2 par un pont, dans
     * l'axe du quai (ouvrage permis depuis un lead source, rail_path.nut). AreTilesConnected
     * exige une tuile centrale de rail et deux voisines a distance 1 (script_rail.cpp, OpenTTD
     * 15.3) : faux sur cette tete de pont, et le retour arriere demolissait une voie 2 complete
     * (RAIL_UPGRADE_TRACKFAIL failed=0 exit=01, 13/12). OpexRailEndConnected est le controle de
     * la voie 1 depuis V153. Cote B, aucun ouvrage n'arrive sur le lead (_PushExits). Lu dans
     * cette branche seulement : une voie 2 raccordee garde son cout en opcodes. */
    if (!(trackFailed == 0
          && OpexRailEndConnected(planA2.station_exit, tiles2[1], tiles2[2], "A2")
          && AIRail.AreTilesConnected(tiles2[last - 2], tiles2[last - 1], planB2.station_exit))) {
      /* RAIL_UPGRADE_TRACKFAIL : sonde lue avant le retour arriere, sous journal seul. */
      if (DECISION_LOG) OpexRailUpgradeTrackFailLog(line, tiles2, structures2, planA2, planB2, trackFailed);
      OpexRollback(tiles2, planA2, planB2, null, null, "OpexExecuteUpgradeAfterSearch.2");
      result.reason = "TRACKFAIL";
      return result;
    }
  }

  local depot2Info = {};
  local forb2 = prep.forbidden;
  local depotOpt2 = null;
  local track1SideA2 = 0;
  local track1SideB2 = 0;
  local corridor2 = null;
  local clear2A = 0;
  local clear2B = 0;
  if ((RAIL_DEPOT_PLACE & (1 | 2 | 8)) != 0) {
    clear2A = OpexRailDepotThroatClearance(planA2.length, true);
    clear2B = OpexRailDepotThroatClearance(planB2.length, true);
    track1SideA2 = OpexRailDepotResolveSecondSide(planA2, prep.planA, false, 0);
    track1SideB2 = OpexRailDepotResolveSecondSide(planB2, prep.planB, true, track1SideA2);
    corridor2 = OpexRailDepotSecondTrackTiles(tiles2, planA2, planB2, prep.planA, prep.planB, null, track1SideA2, track1SideB2);
    forb2 = {};
    foreach (fk, fv in prep.forbidden) forb2[fk] <- fv;
    foreach (ck, cv in corridor2) forb2[ck] <- cv;
    OpexRailDepotProtectCrossovers(tiles2, forb2, clear2A, clear2B, null);
    depotOpt2 = { clearance = clear2A, clearanceB = clear2B, isDouble = true,
                  wantSide = -track1SideA2, corridor = corridor2, out = depot2Info };
  }
  local depot2 = (RAIL_DEPOT_PLACE & 1) != 0
      ? OpexBuildDepot(tiles2, forb2, depotOpt2)
      : OpexBuildDepot(tiles2, prep.forbidden);
  if (depot2 == null) {
    OpexRollback(tiles2, planA2, planB2, null, null, "OpexExecuteUpgradeAfterSearch.3");
    result.reason = "DEPOTFAIL";
    return result;
  }

  OpexPlaceJoinSignals(planA2, planB2, tiles2, depot2);

  local depotB2 = null;
  local depotLogs = [];
  if ((RAIL_DEPOT_PLACE & 1) != 0 && ("tile" in depot2Info)) {
    depotLogs.append({ tile = depot2Info.tile, station = "A2", index = depot2Info.index,
                       distPlatform = depot2Info.distPlatform, clearance = depot2Info.clearance,
                       links = depot2Info.links, reason = depot2Info.reason });
  }

  local newTrains = OpexBuildTrains(catalog, line.cargo, line.kind, depot2,
                                    planA2.station_exit, planB2.station_exit, 1,
                                    line.loco, line.wagons, line.platformLength, true,
                                    OpexRailSecondaryCargo(line), OpexRailSecondaryWagons(line));
  if (newTrains.failed || newTrains.built == 0) {
    /* RAIL_UPGRADE_TRAINFAIL : sonde lue avant le retour arriere (qui demolit la voie 2 payee),
     * sous journal seul ; failure et error viennent d'OpexBuildTrains (VEHICLE, WAGON, ORDER,
     * START, LENGTH) ; err 257 = ERR_NOT_ENOUGH_CASH ; train = prix de la rame au devis. */
    if (DECISION_LOG) {
      OpexDecide("RAIL_UPGRADE_TRAINFAIL", "line=" + line.lineId
          + " failure=" + (("failure" in newTrains) ? newTrains.failure : "none")
          + " err=" + (("error" in newTrains) ? newTrains.error : -1)
          + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF) + " train=" + trainCost);
    }
    OpexRollback(tiles2, planA2, planB2, depot2, newTrains.rollbackVehicles, "OpexExecuteUpgradeAfterSearch.4");
    result.reason = "TRAINFAIL";
    return result;
  }

  local mid2 = [];
  local depotMidSkip = null;
  if ((RAIL_DEPOT_PLACE & (2 | 8)) != 0) {
    local spacing2 = OpexRailDepotSpacing(tiles2, line.loco.id);
    local forbB2 = {};
    foreach (fk, fv in forb2) forbB2[fk] <- fv;
    OpexRailDepotProtectCrossovers(tiles2, forbB2, clear2A, clear2B, depot2);
    local idxA2 = ("index" in depot2Info) ? depot2Info.index : OpexRailDepotFrontIndex(tiles2, depot2, 1);
    local resB2 = null;
    if ((RAIL_DEPOT_PLACE & 2) != 0) {
      resB2 = OpexBuildArrivalDepotB(tiles2, forbB2, clear2B,
          idxA2, depot2, spacing2.R, depotLogs,
          { wantSide = -track1SideB2, strictSide = true }, "B2");
      if (resB2 != null) depotB2 = resB2.tile;
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0) {
      local forbMid2 = {};
      foreach (fk, fv in forbB2) forbMid2[fk] <- fv;
      forbMid2[depot2] <- true;
      local dfA2 = AIRail.GetRailDepotFrontTile(depot2);
      if (AIMap.IsValidTile(dfA2)) forbMid2[dfA2] <- true;
      if (depotB2 != null) {
        forbMid2[depotB2] <- true;
        local dfB2 = AIRail.GetRailDepotFrontTile(depotB2);
        if (AIMap.IsValidTile(dfB2)) forbMid2[dfB2] <- true;
      }
      local idxB2 = resB2 != null ? resB2.index : (tiles2.len() - 1 - clear2B);
      local diag2 = {};
      mid2 = OpexRailDepotBuildIntermediate(tiles2, 1, clear2A, clear2B, forbMid2,
          spacing2, idxA2, idxB2, depotLogs, -1,
          { wantSide = -track1SideA2, wantSideB = -track1SideB2,
            otherTiles = null, strictSide = true,
            leaveParallelFree = (track1SideA2 == 0 && track1SideB2 == 0) },
          { requirePBS = false, track = "double", platformLength = planA2.length,
            hasEndDepot = (resB2 != null), diag = diag2 });
      if (mid2.len() == 0
          && !(("midDepots" in line) && line.midDepots != null && line.midDepots.len() > 0)) {
        depotMidSkip = { reason = ("reason" in diag2) ? diag2.reason : "no_site",
                         len = spacing2.S, D = spacing2.D, track = "double" };
      }
    }
  }

  result.ok = true;
  result.reason = "OK";
  result.depot2 = depot2;
  result.stationA2 = planA2.station_exit;
  result.stationB2 = planB2.station_exit;
  result.platformA2 = { anchor = planA2.anchor, direction = planA2.direction, step = planA2.step, length = planA2.length };
  result.platformB2 = { anchor = planB2.anchor, direction = planB2.direction, step = planB2.step, length = planB2.length };
  result.train = newTrains.vehicles[0];
  result.cost = costs.GetCosts();
  if ((RAIL_DEPOT_PLACE & 2) != 0 && depotB2 != null) result.depotB2 <- depotB2;
  if ((RAIL_DEPOT_PLACE & 8) != 0) {
    if (mid2.len() > 0) result.midDepots <- mid2;
    if (depotMidSkip != null) result.depotMidSkip <- depotMidSkip;
  }
  if (RAIL_DEPOT_PLACE > 0 && depotLogs.len() > 0) result.depotLogs <- depotLogs;
  return result;
}

/* Construit un 2e train sur une ligne deja doublee avec depot2 valide. */
function OpexBuildSecondTrain(catalog, line)
{
  local result = { ok = false, reason = "", train = null };
  /* rail_lost_guard bit 1 : pas de train sur une ligne dont un train est perdu. */
  if (OpexRailLineLostBlocked(line, "second_train")) {
    result.reason = "LOST"; return result;
  }
  if (!("depot2" in line) || line.depot2 == null || !AIRail.IsRailDepotTile(line.depot2)) {
    result.reason = "NODEPOT2"; return result;
  }
  local wagon = (line.cargo in catalog.wagonByCargo) ? catalog.wagonByCargo[line.cargo] : null;
  if (wagon == null) { result.reason = "NOWAGON"; return result; }
  local trainCost = line.loco.price + line.wagons * wagon.price + OpexRailSecondaryWagonsPrice(catalog, line);
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < trainCost) {
    result.reason = "CASH"; return result;
  }
  local stA = (("stationA2" in line) && line.stationA2 != null) ? line.stationA2 : line.stationA;
  local stB = (("stationB2" in line) && line.stationB2 != null) ? line.stationB2 : line.stationB;
  local newTrains = OpexBuildTrains(catalog, line.cargo, line.kind, line.depot2,
                                    stA, stB, 1, line.loco, line.wagons, line.platformLength, true,
                                    OpexRailSecondaryCargo(line), OpexRailSecondaryWagons(line));
  if (newTrains.failed || newTrains.built == 0) {
    OpexRollback(null, null, null, null, newTrains.rollbackVehicles, "OpexBuildSecondTrain.1");
    result.reason = "TRAINFAIL"; return result;
  }
  result.ok = true;
  result.reason = "OK";
  result.train = newTrains.vehicles[0];
  return result;
}

/* V181 : Trace les tuiles d'une voie ferree entre la sortie d'une gare et la gare destination. */
function OpexTraceTrackTiles(startStationTile, leadTile, endStationTile)
{
  if (!AIMap.IsValidTile(startStationTile) || !AIMap.IsValidTile(leadTile) ||
      !AIMap.IsValidTile(endStationTile) || !AIRail.IsRailTile(leadTile)) return null;

  local tiles = [startStationTile, leadTile];
  local cur = leadTile;
  local prev = startStationTile;
  local visited = {};
  visited[startStationTile] <- true;
  visited[leadTile] <- true;

  local xStep = AIMap.GetTileIndex(1, 0);
  local yStep = AIMap.GetTileIndex(0, 1);
  local offsets = [xStep, -xStep, yStep, -yStep];

  local limit = 2000;
  local steps = 0;
  local endStId = AIStation.GetStationID(endStationTile);

  while (cur != endStationTile && steps < limit) {
    steps++;
    if (AIBridge.IsBridgeTile(cur) && AIMap.DistanceManhattan(prev, cur) == 1) {
      local other = AIBridge.GetOtherBridgeEnd(cur);
      if (other != cur && AIMap.IsValidTile(other)) {
        prev = cur;
        cur = other;
        tiles.append(cur);
        visited[cur] <- true;
        if (cur == endStationTile) break;
      }
    } else if (AITunnel.IsTunnelTile(cur) && AIMap.DistanceManhattan(prev, cur) == 1) {
      local other = AITunnel.GetOtherTunnelEnd(cur);
      if (other != cur && AIMap.IsValidTile(other)) {
        prev = cur;
        cur = other;
        tiles.append(cur);
        visited[cur] <- true;
        if (cur == endStationTile) break;
      }
    }

    local found = null;
    foreach (off in offsets) {
      local neighbor = cur + off;
      if (!AIMap.IsValidTile(neighbor) || !AIRail.IsRailTile(neighbor)) continue;
      if (neighbor == prev) continue;
      if (AIRail.IsRailDepotTile(neighbor)) continue;

      if (AIRail.AreTilesConnected(prev, cur, neighbor)) {
        if (AIRail.IsRailStationTile(neighbor)) {
          if (neighbor != endStationTile && AIStation.GetStationID(neighbor) != endStId) {
            continue;
          }
        }
        found = neighbor;
        break;
      }
    }

    if (found == null) return null;

    prev = cur;
    cur = found;
    tiles.append(cur);
    if (cur in visited) break;
    visited[cur] <- true;
    if (cur == endStationTile || (AIRail.IsRailStationTile(cur) && AIStation.GetStationID(cur) == endStId)) {
      break;
    }
  }

  if (tiles.len() < 3) return null;
  return tiles;
}

/* V181 : Tente de poser un segment de raccord d'aiguillage sur tCur entre tPrev et tNext. */
function OpexRailTryBuildSwitchSegment(tPrev, tCur, tNext, recordList, isSimulation = false)
{
  if (!AIMap.IsValidTile(tPrev) || !AIMap.IsValidTile(tCur) || !AIMap.IsValidTile(tNext)) return false;
  if (AIMap.DistanceManhattan(tPrev, tCur) != 1 || AIMap.DistanceManhattan(tCur, tNext) != 1) return false;
  if (AIBridge.IsBridgeTile(tCur) || AITunnel.IsTunnelTile(tCur)) return false;
  if (AIRail.IsRailStationTile(tCur) || AIRail.IsRailDepotTile(tCur)) return false;

  if (!isSimulation) {
    if (AIRail.GetSignalType(tCur, tPrev) != AIRail.SIGNALTYPE_NONE) {
      AIRail.RemoveSignal(tCur, tPrev);
    }
    if (AIRail.GetSignalType(tCur, tNext) != AIRail.SIGNALTYPE_NONE) {
      AIRail.RemoveSignal(tCur, tNext);
    }
  }

  local ok = AIRail.BuildRail(tPrev, tCur, tNext);
  if (!ok) return false;

  if (!isSimulation) {
    if (!AIRail.AreTilesConnected(tPrev, tCur, tNext)) {
      AIRail.RemoveRail(tPrev, tCur, tNext);
      return false;
    }
    if (recordList != null) {
      recordList.append({ prev = tPrev, cur = tCur, next = tNext });
    }
  }
  return true;
}

/* V181 : Tente de poser un aiguillage complet entre deux voies paralleles. */
function OpexRailTryBuildLoopSwitch(tFromPrev, tFrom, tTo, tToNext, recordList, isSimulation = false)
{
  local dist = AIMap.DistanceManhattan(tFrom, tTo);
  if (dist == 1) {
    if (OpexRailDepotIs90Turn(tFromPrev, tFrom, tTo, tToNext)) return false;
    if (OpexRailSwitchNextIs90(tFrom, tTo, tToNext)
        || OpexRailSwitchNextIs90(tTo, tFrom, tFromPrev)) return false;
    local ok1 = OpexRailTryBuildSwitchSegment(tFromPrev, tFrom, tTo, recordList, isSimulation);
    if (!ok1) return false;
    local ok2 = OpexRailTryBuildSwitchSegment(tFrom, tTo, tToNext, recordList, isSimulation);
    if (!ok2) {
      if (!isSimulation && recordList != null && recordList.len() > 0) {
        local lastPlaced = recordList.pop();
        AIRail.RemoveRail(lastPlaced.prev, lastPlaced.cur, lastPlaced.next);
      }
      return false;
    }
    return true;
  } else if (dist == 2) {
    local x1 = AIMap.GetTileX(tFrom);
    local y1 = AIMap.GetTileY(tFrom);
    local x2 = AIMap.GetTileX(tTo);
    local y2 = AIMap.GetTileY(tTo);
    if (abs(x1 - x2) == 1 && abs(y1 - y2) == 1) {
      local candidates = [
        AIMap.GetTileIndex(x1, y2),
        AIMap.GetTileIndex(x2, y1)
      ];
      foreach (mid in candidates) {
        if (!AIMap.IsValidTile(mid)) continue;
        /* Case intermediaire confondue avec tFromPrev ou tToNext : le raccord rebrousse
         * (tFrom -> tToNext -> tTo -> tToNext). La pose a blanc l'accepte (la piece
         * tToNext > tTo > tToNext n'y est pas refusee), la pose reelle la refuse par
         * AreTilesConnected : les 9 poses reelles refusees de l'exposition dlink1n 1930
         * 8x10 du 09/12, toutes de cette forme. Le couple voisin a distance 1 (tFrom,
         * tToNext) n'etait alors jamais essaye. Ancien bit 2 de rail_double_link, fige le
         * 20/12 : la retouche des aiguilles est inconditionnelle. */
        if (mid == tFromPrev || mid == tToNext) continue;
        if (AIBridge.IsBridgeTile(mid) || AITunnel.IsTunnelTile(mid)) continue;
        if (AIRail.IsRailStationTile(mid) || AIRail.IsRailDepotTile(mid)) continue;
        if (AITile.GetSlope(mid) != AITile.SLOPE_FLAT) continue;
        local ownerSelf = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
        local canUseMid = AITile.IsBuildable(mid) || (AIRail.IsRailTile(mid) && AITile.GetOwner(mid) == ownerSelf);
        if (!canUseMid) continue;
        /* Chaque piece est verifiee seule par AreTilesConnected ; le virage a 90 degres
         * entre deux pieces enchainees (pas +x, +y, -x en U) ne l'est pas et donne une
         * impasse sous forbid_90_deg, ou un train perdu fait demi-tour sans fin. */
        if (OpexRailDepotIs90Turn(tFromPrev, tFrom, mid, tTo)
            || OpexRailDepotIs90Turn(tFrom, mid, tTo, tToNext)) continue;
        if (OpexRailSwitchNextIs90(mid, tTo, tToNext)
            || OpexRailSwitchNextIs90(mid, tFrom, tFromPrev)) continue;

        local subRecords = [];
        local s1 = OpexRailTryBuildSwitchSegment(tFromPrev, tFrom, mid, subRecords, isSimulation);
        if (!s1) continue;
        local s2 = OpexRailTryBuildSwitchSegment(tFrom, mid, tTo, subRecords, isSimulation);
        if (!s2) {
          if (!isSimulation) {
            foreach (rec in subRecords) AIRail.RemoveRail(rec.prev, rec.cur, rec.next);
          }
          continue;
        }
        local s3 = OpexRailTryBuildSwitchSegment(mid, tTo, tToNext, subRecords, isSimulation);
        if (!s3) {
          if (!isSimulation) {
            foreach (rec in subRecords) AIRail.RemoveRail(rec.prev, rec.cur, rec.next);
          }
          continue;
        }
        if (!isSimulation && recordList != null) {
          foreach (rec in subRecords) recordList.append(rec);
        }
        return true;
      }
    }
  }
  return false;
}

/* V181 : Tente de poser un signal a sens unique (PBS one-way ou block one-way). */
function OpexRailBuildOneWaySignal(tile, front)
{
  if (!AIMap.IsValidTile(tile) || !AIMap.IsValidTile(front)) return -1;
  if (AIMap.DistanceManhattan(tile, front) != 1) return -1;
  if (AIBridge.IsBridgeTile(tile) || AITunnel.IsTunnelTile(tile)) return -1;
  if (!AIRail.IsRailTile(tile)) return -1;
  if (AIRail.IsRailStationTile(tile) || AIRail.IsRailDepotTile(tile)) return -1;
  if (OpexTileTrackCount(tile) != 1) return -1;

  if (AIRail.GetSignalType(tile, front) != AIRail.SIGNALTYPE_NONE) {
    AIRail.RemoveSignal(tile, front);
  }
  if ("SIGNALTYPE_PBS_ONEWAY" in AIRail) {
    if (AIRail.BuildSignal(tile, front, AIRail.SIGNALTYPE_PBS_ONEWAY)) return 1;
  }
  if ("SIGNALTYPE_NORMAL" in AIRail) {
    if (AIRail.BuildSignal(tile, front, AIRail.SIGNALTYPE_NORMAL)) return 1;
  }
  if (AIRail.BuildSignal(tile, front, AIRail.SIGNALTYPE_PBS)) return 1;
  return 0;
}

/* Recherche des quatre aiguillages d'une boucle (fenetre historique de 6
 * tuiles depuis chaque bout), en mode test. Partagee par la conversion et rail_double_link.
 * window : rail_double_link bit 4 (mesure a blanc) l'elargit ; le defaut 6
 * garde a l'identique le comportement des autres appelants. */
function OpexRailFindLoopSwitches(tiles1, tiles2, window = 6)
{
  local switchOutA = null;
  local switchInA = null;
  local switchOutB = null;
  local switchInB = null;
  local last1 = tiles1.len() - 1;
  local last2 = tiles2.len() - 1;
  local testMode = AITestMode();

  // Gare A : switch outbound (Quai 2 -> Voie 1 vers B)
  for (local i2 = 1; i2 <= window && i2 < last2 - 2; i2++) {
    for (local i1 = 1; i1 <= window && i1 < last1 - 2; i1++) {
      if (OpexRailTryBuildLoopSwitch(tiles2[i2 - 1], tiles2[i2], tiles1[i1], tiles1[i1 + 1], null, true)) {
        switchOutA = { fromIdx = i2, toIdx = i1 };
        break;
      }
    }
    if (switchOutA != null) break;
  }

  // Gare A : switch inbound (Voie 2 venant de B -> Quai 1)
  if (switchOutA != null) {
    for (local i2 = 1; i2 <= window && i2 < last2 - 2; i2++) {
      if (i2 == switchOutA.fromIdx) continue;
      for (local i1 = 1; i1 <= window && i1 < last1 - 2; i1++) {
        if (i1 == switchOutA.toIdx) continue;
        if (OpexRailTryBuildLoopSwitch(tiles2[i2 + 1], tiles2[i2], tiles1[i1], tiles1[i1 - 1], null, true)) {
          switchInA = { fromIdx = i2, toIdx = i1 };
          break;
        }
      }
      if (switchInA != null) break;
    }
  }

  // Gare B : switch outbound (Quai 1 -> Voie 2 vers A)
  for (local d1 = 1; d1 <= window; d1++) {
    local i1 = last1 - d1;
    if (i1 <= 1) continue;
    for (local d2 = 1; d2 <= window; d2++) {
      local i2 = last2 - d2;
      if (i2 <= 1) continue;
      if (OpexRailTryBuildLoopSwitch(tiles1[i1 + 1], tiles1[i1], tiles2[i2], tiles2[i2 - 1], null, true)) {
        switchOutB = { fromIdx = i1, toIdx = i2 };
        break;
      }
    }
    if (switchOutB != null) break;
  }

  // Gare B : switch inbound (Voie 1 venant de A -> Quai 2)
  if (switchOutB != null) {
    for (local d1 = 1; d1 <= window; d1++) {
      local i1 = last1 - d1;
      if (i1 <= 1 || i1 == switchOutB.fromIdx) continue;
      for (local d2 = 1; d2 <= window; d2++) {
        local i2 = last2 - d2;
        if (i2 <= 1 || i2 == switchOutB.toIdx) continue;
        if (OpexRailTryBuildLoopSwitch(tiles1[i1 - 1], tiles1[i1], tiles2[i2], tiles2[i2 + 1], null, true)) {
          switchInB = { fromIdx = i1, toIdx = i2 };
          break;
        }
      }
      if (switchInB != null) break;
    }
  }
  return { outA = switchOutA, inA = switchInA, outB = switchOutB, inB = switchInB };
}

/* Diagnostic (DECISION_LOG) : premier refus de OpexV181TryBuildSwitch pour
 * un couple, dans l'ordre de ses gardes. "" si le couple passe. */
function OpexRailSwitchRefusalReason(tFromPrev, tFrom, tTo, tToNext)
{
  local dist = AIMap.DistanceManhattan(tFrom, tTo);
  local diagonal = dist == 2 && abs(AIMap.GetTileX(tFrom) - AIMap.GetTileX(tTo)) == 1;
  if (dist != 1 && !diagonal) return "dist" + dist;
  if (dist == 1) {
    if (OpexRailDepotIs90Turn(tFromPrev, tFrom, tTo, tToNext)) return "no90";
    if (OpexRailSwitchNextIs90(tFrom, tTo, tToNext)
        || OpexRailSwitchNextIs90(tTo, tFrom, tFromPrev)) return "no90_next";
  }
  local testMode = AITestMode();
  if (OpexRailTryBuildLoopSwitch(tFromPrev, tFrom, tTo, tToNext, null, true)) return "";
  return dist == 1 ? "build" : "diag_mid";
}

/* Diagnostic d'un bout sans aiguillage : ecart lateral minimal entre les
 * deux voies sur la fenetre de 6 tuiles de OpexV181FindLoopSwitches, et
 * refus du couple le plus proche, dans le sens de l'aiguillage manquant.
 * out (rail_double_link bit 4, null ailleurs) : recoit gap, refusal et les
 * rangs i1 (voie 1) et i2 (voie 2) du couple retenu, -1 sans couple. */
function OpexRailDiagnoseLoopSwitchGap(tiles1, tiles2, step, out = null)
{
  local atB = step == "NO_SW_OUT_B" || step == "NO_SW_IN_B";
  local inbound = step == "NO_SW_IN_A" || step == "NO_SW_IN_B";
  local last1 = tiles1.len() - 1;
  local last2 = tiles2.len() - 1;
  local best = -1;
  local why = "none";
  local bestI1 = -1;
  local bestI2 = -1;
  for (local d1 = 1; d1 <= 6; d1++) {
    local i1 = atB ? last1 - d1 : d1;
    if (atB ? i1 <= 1 : i1 >= last1 - 2) continue;
    for (local d2 = 1; d2 <= 6; d2++) {
      local i2 = atB ? last2 - d2 : d2;
      if (atB ? i2 <= 1 : i2 >= last2 - 2) continue;
      local gap = AIMap.DistanceManhattan(tiles1[i1], tiles2[i2]);
      if (best >= 0 && gap >= best) continue;
      best = gap;
      bestI1 = i1;
      bestI2 = i2;
      if (!atB) why = inbound ? OpexRailSwitchRefusalReason(tiles2[i2 + 1], tiles2[i2], tiles1[i1], tiles1[i1 - 1])
                              : OpexRailSwitchRefusalReason(tiles2[i2 - 1], tiles2[i2], tiles1[i1], tiles1[i1 + 1]);
      else why = inbound ? OpexRailSwitchRefusalReason(tiles1[i1 - 1], tiles1[i1], tiles2[i2], tiles2[i2 + 1])
                         : OpexRailSwitchRefusalReason(tiles1[i1 + 1], tiles1[i1], tiles2[i2], tiles2[i2 - 1]);
    }
  }
  if (out != null) {
    out.rawset("gap", best);
    out.rawset("refusal", why == "" ? "pair_taken" : why);
    out.rawset("i1", bestI1);
    out.rawset("i2", bestI2);
  }
  return "gap=" + best + " refusal=" + (why == "" ? "pair_taken" : why);
}

/* Signal a sens unique d'une boucle. Seule une pose confirmee est notee. */
function OpexRailPlaceLoopSignal(placed, tile, front)
{
  if (OpexRailBuildOneWaySignal(tile, front) == 1) placed.append({ tile = tile, front = front });
}

/* V181 : Conversion en boucle a sens unique d'une ligne ferroviaire deja doublee.
 * Pose les aiguillages de croisement devant la gare A et la gare B,
 * pose les signaux a sens unique le long des deux voies et aux entrees de gare,
 * et unifie les ordres partages de tous les trains existants. */
function OpexConvertDoubleTrackToLoop(line, diag = null)
{
  local loopDiag = diag != null ? diag : (("diag" in line) ? line.diag : null);

  if (line == null || !("mode" in line) || line.mode != "rail") {
    if (loopDiag != null) loopDiag.step <- "INVALID_LINE";
    return false;
  }
  if (!("doubleTrack" in line) || line.doubleTrack != 1) {
    if (loopDiag != null) loopDiag.step <- "NOT_DOUBLE";
    return false;
  }
  if (!("stationA" in line) || !("stationB" in line) ||
      !("stationA2" in line) || !("stationB2" in line)) {
    if (loopDiag != null) loopDiag.step <- "NO_STN_KEY";
    return false;
  }
  if (line.stationA == null || line.stationB == null ||
      line.stationA2 == null || line.stationB2 == null) {
    if (loopDiag != null) loopDiag.step <- "NULL_STN";
    return false;
  }

  local stIdA = AIStation.GetStationID(line.stationA);
  local stIdA2 = AIStation.GetStationID(line.stationA2);
  local stIdB = AIStation.GetStationID(line.stationB);
  local stIdB2 = AIStation.GetStationID(line.stationB2);

  if (!AIStation.IsValidStation(stIdA) || !AIStation.IsValidStation(stIdB)) {
    if (loopDiag != null) loopDiag.step <- "INVALID_STN_ID";
    return false;
  }
  if (stIdA != stIdA2 || stIdB != stIdB2) {
    if (loopDiag != null) loopDiag.step <- "STN_ID_MISMATCH";
    return false;
  }

  local leadA1 = OpexRailApproachLead(("platformA" in line) ? line.platformA : null, line.stationA);
  local leadB1 = OpexRailApproachLead(("platformB" in line) ? line.platformB : null, line.stationB);
  local leadA2 = OpexRailApproachLead(("platformA2" in line) ? line.platformA2 : null, line.stationA2);
  local leadB2 = OpexRailApproachLead(("platformB2" in line) ? line.platformB2 : null, line.stationB2);

  if (leadA1 == null || leadB1 == null || leadA2 == null || leadB2 == null) {
    if (loopDiag != null) loopDiag.step <- "NO_LEAD";
    return false;
  }

  local tiles1 = (("tiles1" in line) && line.tiles1 != null) ? line.tiles1 : OpexTraceTrackTiles(line.stationA, leadA1, line.stationB);
  local tiles2 = (("tiles2" in line) && line.tiles2 != null) ? line.tiles2 : OpexTraceTrackTiles(line.stationA2, leadA2, line.stationB2);

  if (tiles1 == null || tiles2 == null) {
    if (loopDiag != null) loopDiag.step <- (tiles1 == null ? "TRACE_TILES1_FAIL" : "TRACE_TILES2_FAIL");
    return false;
  }
  if (tiles1.len() < 7 || tiles2.len() < 7) {
    if (loopDiag != null) loopDiag.step <- "TOO_SHORT";
    return false;
  }
  /* rail_track_guard bit 2 : la conversion arme le sens unique sur les DEUX voies ; une voie
   * coupee (ouvrage disparu, rollback d'une autre ligne) piegerait les rames. Rien n'est encore
   * pose ici. tiles1/tiles2 peuvent venir de la sauvegarde : continuite verifiee sur la carte. */
  {
    local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
    local whole1 = OpexRailTrackInteriorWhole(tiles1, own);
    local whole2 = OpexRailTrackInteriorWhole(tiles2, own);
    if (!whole1 || !whole2) {
      if (loopDiag != null) loopDiag.step <- (whole2 ? "TRACK1_CUT" : "TRACK2_CUT");
      OpexDecide("RAIL_TRACK_GUARD", "where=v181_convert line=" + (("lineId" in line) ? line.lineId : -1)
          + " action=refuse_arm track1=" + (whole1 ? 1 : 0) + " track2=" + (whole2 ? 1 : 0));
      return false;
    }
  }

  local switchOutA = null;
  local switchInA = null;
  local switchOutB = null;
  local switchInB = null;

  // Le compteur de chantier doit ignorer aussi les essais elargis et le diagnostic.
  local switchShield = (RAIL_BUILD_OPTIONS_MASK & 8) != 0 ? AIAccounting() : null;
  // 1. Recherche et validation des aiguillages en AITestMode
  {
    local testMode = AITestMode();
    local found = OpexRailFindLoopSwitches(tiles1, tiles2);
    switchOutA = found.outA;
    switchInA = found.inA;
    switchOutB = found.outB;
    switchInB = found.inB;
  }

  /* V233L : les six dernieres tuiles ne se rejoignent pas quand la voie 2
   * arrive par l'autre bout du quai. Fenetre 24, puis leads paralleles.
   * Hors V233L, la fenetre historique de 6 reste seule. */
  if (("isLongGoods" in line) && line.isLongGoods == 1) {
    local widened = OpexLongGoodsRecoverSwitches(line, tiles1, tiles2, switchOutA, switchInA, switchOutB, switchInB);
    if (widened != null) {
      switchOutA = widened.outA;
      switchInA = widened.inA;
      switchOutB = widened.outB;
      switchInB = widened.inB;
    }
  }

  if (switchOutA == null || !("fromIdx" in switchOutA) || !("toIdx" in switchOutA) ||
      switchInA == null || !("fromIdx" in switchInA) || !("toIdx" in switchInA) ||
      switchOutB == null || !("fromIdx" in switchOutB) || !("toIdx" in switchOutB) ||
      switchInB == null || !("fromIdx" in switchInB) || !("toIdx" in switchInB)) {
    if (loopDiag != null) {
      if (switchOutA == null || !("fromIdx" in switchOutA) || !("toIdx" in switchOutA)) loopDiag.step <- "NO_SW_OUT_A";
      else if (switchInA == null || !("fromIdx" in switchInA) || !("toIdx" in switchInA)) loopDiag.step <- "NO_SW_IN_A";
      else if (switchOutB == null || !("fromIdx" in switchOutB) || !("toIdx" in switchOutB)) loopDiag.step <- "NO_SW_OUT_B";
      else loopDiag.step <- "NO_SW_IN_B";
      if (DECISION_LOG) loopDiag.switchWhy <- OpexRailDiagnoseLoopSwitchGap(tiles1, tiles2, loopDiag.step);
    }
    return false;
  }

  switchShield = null;
  // 2. Pose reelle des aiguillages avec rollback en cas d'echec
  local placedTracks = [];
  local placedSignals = [];
  local buildOk = true;

  if (("isLongGoods" in line) && line.isLongGoods == 1) {
    if (!OpexLongGoodsBuildSwitchLink(switchOutA, tiles2, tiles1, false, true, placedTracks)) {
      buildOk = false;
      if (loopDiag != null) loopDiag.step <- "BUILD_SW_OUT_A";
    }
    if (buildOk && !OpexLongGoodsBuildSwitchLink(switchInA, tiles2, tiles1, false, false, placedTracks)) {
      buildOk = false;
      if (loopDiag != null) loopDiag.step <- "BUILD_SW_IN_A";
    }
    if (buildOk && !OpexLongGoodsBuildSwitchLink(switchOutB, tiles1, tiles2, true, true, placedTracks)) {
      buildOk = false;
      if (loopDiag != null) loopDiag.step <- "BUILD_SW_OUT_B";
    }
    if (buildOk && !OpexLongGoodsBuildSwitchLink(switchInB, tiles1, tiles2, true, false, placedTracks)) {
      buildOk = false;
      if (loopDiag != null) loopDiag.step <- "BUILD_SW_IN_B";
    }
  } else if (!OpexRailTryBuildLoopSwitch(tiles2[switchOutA.fromIdx - 1], tiles2[switchOutA.fromIdx],
                              tiles1[switchOutA.toIdx], tiles1[switchOutA.toIdx + 1], placedTracks, false)) {
    buildOk = false;
    if (loopDiag != null) loopDiag.step <- "BUILD_SW_OUT_A";
  }
  if (!(("isLongGoods" in line) && line.isLongGoods == 1) && buildOk &&
      !OpexRailTryBuildLoopSwitch(tiles2[switchInA.fromIdx + 1], tiles2[switchInA.fromIdx],
                              tiles1[switchInA.toIdx], tiles1[switchInA.toIdx - 1], placedTracks, false)) {
    buildOk = false;
    if (loopDiag != null) loopDiag.step <- "BUILD_SW_IN_A";
  }
  if (!(("isLongGoods" in line) && line.isLongGoods == 1) && buildOk && !OpexRailTryBuildLoopSwitch(tiles1[switchOutB.fromIdx + 1], tiles1[switchOutB.fromIdx],
                                        tiles2[switchOutB.toIdx], tiles2[switchOutB.toIdx - 1], placedTracks, false)) {
    buildOk = false;
    if (loopDiag != null) loopDiag.step <- "BUILD_SW_OUT_B";
  }
  if (!(("isLongGoods" in line) && line.isLongGoods == 1) && buildOk &&
      !OpexRailTryBuildLoopSwitch(tiles1[switchInB.fromIdx - 1], tiles1[switchInB.fromIdx],
                              tiles2[switchInB.toIdx], tiles2[switchInB.toIdx + 1], placedTracks, false)) {
    buildOk = false;
    if (loopDiag != null) loopDiag.step <- "BUILD_SW_IN_B";
  }

  if (!buildOk) {
    foreach (rec in placedTracks) {
      AIRail.RemoveRail(rec.prev, rec.cur, rec.next);
    }
    return false;
  }

  // 3. Pose des signaux a sens unique le long des voies et entrees de gare
  local maxA1 = switchOutA.toIdx > switchInA.toIdx ? switchOutA.toIdx : switchInA.toIdx;
  local startIdx1 = maxA1 + 1;

  local minB1 = switchOutB.fromIdx < switchInB.fromIdx ? switchOutB.fromIdx : switchInB.fromIdx;
  local endIdx1 = minB1 - 1;

  local maxA2 = switchOutA.fromIdx > switchInA.fromIdx ? switchOutA.fromIdx : switchInA.fromIdx;
  local startIdx2 = maxA2 + 1;

  local minB2 = switchOutB.toIdx < switchInB.toIdx ? switchOutB.toIdx : switchInB.toIdx;
  local endIdx2 = minB2 - 1;

  if (endIdx1 >= startIdx1) {
    OpexRailPlaceLoopSignal(placedSignals, tiles1[endIdx1], tiles1[endIdx1 - 1]);
    for (local k = startIdx1; k < endIdx1; k += 7) OpexRailPlaceLoopSignal(placedSignals, tiles1[k], tiles1[k - 1]);
  }
  local signals1 = placedSignals.len();

  if (endIdx2 >= startIdx2) {
    OpexRailPlaceLoopSignal(placedSignals, tiles2[startIdx2], tiles2[startIdx2 + 1]);
    for (local k = endIdx2; k > startIdx2; k -= 7) OpexRailPlaceLoopSignal(placedSignals, tiles2[k], tiles2[k + 1]);
  }
  /* Une voie sans aucun signal pose n'a ni sens unique ni canton : les deux rames s'y feraient face.
   * Refuse comme un aiguillage manquant. */
  local failStep = (signals1 == 0 || placedSignals.len() == signals1) ? "SIGNALS" : null;

  // 4. Unification des ordres partages pour tous les trains existants
  if (failStep == null && ("vehicles" in line) && line.vehicles != null && line.vehicles.len() > 0) {
    local firstTrain = line.vehicles[0];
  if (AIVehicle.IsValidVehicle(firstTrain)) {
    for (local vIdx = 1; vIdx < line.vehicles.len(); vIdx++) {
      local otherTrain = line.vehicles[vIdx];
      if (AIVehicle.IsValidVehicle(otherTrain)) {
        local sharedOk = AIOrder.ShareOrders(otherTrain, firstTrain);
        if (!sharedOk) {
          while (AIOrder.GetOrderCount(otherTrain) > 0) {
            if (!AIOrder.RemoveOrder(otherTrain, 0)) break; // V262 : pas de boucle sans progres
          }
          sharedOk = AIOrder.ShareOrders(otherTrain, firstTrain);
          if (!sharedOk) {
            failStep = "SHARE_ORDERS";
            break;
          }
        }
      }
    }
  }
  }

  if (failStep != null) {
    if (loopDiag != null) loopDiag.step <- failStep;
    foreach (sig in placedSignals) {
      AIRail.RemoveSignal(sig.tile, sig.front);
    }
    foreach (rec in placedTracks) {
      AIRail.RemoveRail(rec.prev, rec.cur, rec.next);
    }
    return false;
  }

  line.oneWayLoop <- true;
  if (DECISION_LOG) {
    OpexDecide("RAIL_LOOP", "action=convert line=" + line.lineId + " ok=1 ga=0 gb=0 lat=0/0");
  }
  local anchor = AIMap.GetTileIndex(1, 1);
  OpexSign(anchor, "RL|" + (line.lineId % 100) + "|1");
  return true;
}

/* Ordre de la gare en aval d'un depot de boucle a sens unique (voie 1 A->B, depot
 * line.depot : gare B ; voie 2 B->A, depot line.depot2 : gare A). Seule recherche de
 * cet ordre, partagee notamment avec le renouvellement V257. L'ordre est
 * cherche par gare dans la liste du vehicule, sans indice suppose : un ordre de depot
 * ou d'evitement insere peut decaler les indices. Tout autre depot rend -1. */
function OpexRailLoopDownstreamOrder(line, vehicle, depot)
{
  if (line == null || !AIVehicle.IsValidVehicle(vehicle)) return -1;
  local downstream = null;
  if (("depot2" in line) && line.depot2 != null && depot == line.depot2) downstream = line.stationA;
  else if (("depot" in line) && line.depot != null && depot == line.depot) downstream = line.stationB;
  if (downstream == null) return -1;
  local target = AIStation.GetStationID(downstream);
  if (!AIStation.IsValidStation(target)) return -1;
  local count = AIOrder.GetOrderCount(vehicle);
  for (local i = 0; i < count; i++) {
    if (!AIOrder.IsGotoStationOrder(vehicle, i)) continue;
    if (AIStation.GetStationID(AIOrder.GetOrderDestination(vehicle, i)) == target) return i;
  }
  return -1;
}

/* rail_depot_guard : depots que la ligne a poses elle-meme (construction, voie 2,
 * depots d'arrivee et intermediaires RAIL-DEPOT). Un autre depot peut etre celui
 * d'une ligne voisine, d'ou les gares de la ligne ne sont pas joignables sans
 * rebroussement (graine 924377, ligne 97-98, depot de la ligne 103-104).
 * Sert au renouvellement V257 (bit 1) et a la croissance V284 (bit 2). */
function OpexRailLineOwnsDepot(line, depot)
{
  if (line == null || depot == null || depot < 0) return false;
  foreach (key in ["depot", "depot2", "depotB", "depotB2"]) {
    if ((key in line) && line[key] != null && line[key] == depot) return true;
  }
  if (("midDepots" in line) && line.midDepots != null) {
    foreach (tile in line.midDepots) if (tile == depot) return true;
  }
  return false;
}

/* Ordre que la construction donne a une rame nee au premier depot de la ligne
 * (line.depot) : OpexBuildTrains pose A puis B et lance la rame sur A ; sur une
 * boucle a sens unique (V181 ou ancienne boucle fret), viser la gare en aval. Cherche par gare
 * dans la liste copiee, sans indice suppose. -1 si introuvable. */
function OpexRailDepotGuardOrder(line, vehicle, depot)
{
  if (line == null || !AIVehicle.IsValidVehicle(vehicle)) return -1;
  local oneWay = (("oneWayLoop" in line) && line.oneWayLoop)
      || (("freightLoop" in line) && line.freightLoop == 3);
  if (oneWay) return OpexRailLoopDownstreamOrder(line, vehicle, depot);
  local target = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(target)) return -1;
  local count = AIOrder.GetOrderCount(vehicle);
  for (local i = 0; i < count; i++) {
    if (!AIOrder.IsGotoStationOrder(vehicle, i)) continue;
    if (AIStation.GetStationID(AIOrder.GetOrderDestination(vehicle, i)) == target) return i;
  }
  return -1;
}

/* guard : { reached = depot atteint par l'ancienne rame, depot = depot de ligne ou -1 }. */
function OpexRailDepotGuardLog(path, lineId, guard, order, outcome)
{
  if (DECISION_LOG) OpexDecide("RAIL_DEPOT_GUARD", "path=" + path + " line=" + lineId + " old_depot=" + guard.reached
      + " new_depot=" + guard.depot + " order=" + order + " outcome=" + outcome);
}

/* V207 : arrets de bus traversants joints a une gare rail passagers pour etendre son bassin de captage. */
/* Conserver les arguments des deux appels, sans commande. Les poses
 * peuvent suspendre seulement apres inscription du courrier et du prochain ID. */
function OpexRailBuildJoinedBusStops(platform, station, town, cargo, limit)
{
  if (OpexLevelAllows("drive_through_road_stops"))
    ARBITRAGE_DEFERRED_STOPS.append([platform, station, town, cargo, limit]);
}

function OpexPlaceJoinedStops(platform, stationId, townId, paxCargo, maxStops)
{
  if (maxStops <= 0 || platform == null) return 0;
  if (!AIStation.IsValidStation(stationId)) {
    if ("anchor" in platform) stationId = AIStation.GetStationID(platform.anchor);
  }
  if (!AIStation.IsValidStation(stationId)) return 0;
  if (!AITown.IsValidTown(townId)) return 0;

  local mapX = AIMap.GetMapSizeX();
  local mapY = AIMap.GetMapSizeY();
  local spread = AIGameSettings.GetValue("station.station_spread");
  if (spread < 4) spread = 12;

  /* Emprise de la gare = platform.length tuiles platform.anchor + platform.step * i */
  local pLen = ("length" in platform) ? platform.length : 1;
  local pStep = ("step" in platform) ? platform.step : 0;
  local pAnchor = platform.anchor;

  local pMinX = AIMap.GetTileX(pAnchor);
  local pMaxX = pMinX;
  local pMinY = AIMap.GetTileY(pAnchor);
  local pMaxY = pMinY;
  for (local i = 1; i < pLen; i++) {
    local t = pAnchor + pStep * i;
    local tx = AIMap.GetTileX(t);
    local ty = AIMap.GetTileY(t);
    if (tx < pMinX) pMinX = tx;
    if (tx > pMaxX) pMaxX = tx;
    if (ty < pMinY) pMinY = ty;
    if (ty > pMaxY) pMaxY = ty;
  }

  /* Boite permise par station_spread autour de l'emprise du quai */
  local minX = pMaxX - spread + 1;
  if (minX < 1) minX = 1;
  local maxX = pMinX + spread - 1;
  if (maxX >= mapX - 1) maxX = mapX - 2;

  local minY = pMaxY - spread + 1;
  if (minY < 1) minY = 1;
  local maxY = pMinY + spread - 1;
  if (maxY >= mapY - 1) maxY = mapY - 2;

  local rayonBus = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local railCoverage = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local townLocation = AITown.GetLocation(townId);

  local dirs = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
    AIMap.GetTileIndex(-1, 0), AIMap.GetTileIndex(0, -1)
  ];

  local candidates = [];
  for (local x = minX; x <= maxX; x++) {
    for (local y = minY; y <= maxY; y++) {
      local tile = AIMap.GetTileIndex(x, y);
      if (!AIMap.IsValidTile(tile)) continue;
      if (AITile.GetClosestTown(tile) != townId) continue;
      if (!AIRoad.IsRoadTile(tile)) continue;
      if (AIRoad.IsRoadStationTile(tile) || AIRoad.IsRoadDepotTile(tile) || AITile.IsStationTile(tile)) continue;

      /* Distance au rectangle du quai strictement superieure au rayon de couverture rail */
      local dx = 0;
      if (x < pMinX) dx = pMinX - x;
      else if (x > pMaxX) dx = x - pMaxX;
      local dy = 0;
      if (y < pMinY) dy = pMinY - y;
      else if (y > pMaxY) dy = y - pMaxY;
      if (dx + dy <= railCoverage) continue;

      local val = AITile.GetCargoProduction(tile, paxCargo, 1, 1, rayonBus);
      if (val <= 0) continue;

      candidates.append({ tile = tile, value = val, dist = AIMap.DistanceManhattan(tile, townLocation) });
    }
  }

  if (candidates.len() == 0) {
    if (DECISION_LOG) {
      OpexDecide("V207_STOPS", "station=" + stationId + " town=" + townId + " built=0 tried=0");
    }
    return 0;
  }

  candidates.sort(function(a, b) {
    if (a.value > b.value) return -1;
    if (a.value < b.value) return 1;
    if (a.dist < b.dist) return -1;
    if (a.dist > b.dist) return 1;
    return 0;
  });

  local builtStops = [];
  local tried = 0;
  foreach (cand in candidates) {
    if (builtStops.len() >= maxStops) break;
    tried++;

    local tooClose = false;
    foreach (prev in builtStops) {
      if (AIMap.DistanceManhattan(cand.tile, prev) <= 2 * rayonBus) {
        tooClose = true;
        break;
      }
    }
    if (tooClose) continue;

    local front = null;
    foreach (dir in dirs) {
      local tryFront = cand.tile + dir;
      if (!AIMap.IsValidTile(tryFront) || !AIRoad.IsRoadTile(tryFront)) continue;
      if (!AIRoad.AreRoadTilesConnected(cand.tile, tryFront)) continue;
      local testOk = false;
      {
        local shield = AIAccounting();
        local test = AITestMode();
        testOk = AIRoad.BuildDriveThroughRoadStation(
            cand.tile, tryFront, AIRoad.ROADVEHTYPE_BUS, stationId);
        test = null;
        shield = null;
      }
      if (testOk) {
        front = tryFront;
        break;
      }
    }
    if (front == null) continue;

    local ok = AIRoad.BuildDriveThroughRoadStation(cand.tile, front, AIRoad.ROADVEHTYPE_BUS, stationId);
    if (!ok && AIError.GetLastError() == AIError.ERR_LOCAL_AUTHORITY_REFUSES) {
      OpexBoostTownRating(townId, 800, 40);
      ok = AIRoad.BuildDriveThroughRoadStation(cand.tile, front, AIRoad.ROADVEHTYPE_BUS, stationId);
    }

    if (ok) {
      OpexAirInvalidateSiteValidity();
      builtStops.append(cand.tile);
      if (DECISION_LOG) {
        OpexDecide("V207_STOP", "station=" + stationId + " town=" + townId + " tile=" + cand.tile + " val=" + cand.value);
      }
    }
  }

  if (DECISION_LOG) {
    OpexDecide("V207_STOPS", "station=" + stationId + " town=" + townId + " built=" + builtStops.len() + " tried=" + tried);
  }

  return builtStops.len();
}

/* Revue 25 P2-1. routeSet est local a chaque recherche (A, B ou intermediaire).
 * Les seules cles de voie testees par TryAtAnchor sont des tuiles entieres.
 * La geometrie de l'autre voie est fixe pendant les passes, meme si les
 * commandes de pose echouent. Ne pas modifier les options du demandeur. */
function OpexRailDepotTryAtAnchorIndexed(tiles, index, routeSet, forbidden, requireStraight,
    requireBidirectional, enforceAnchorForbidden = true, sideOpt = null)
{
  if (routeSet != null && sideOpt != null && ("otherTiles" in sideOpt)
      && sideOpt.otherTiles != null && sideOpt.otherTiles.len() > 0) {
    if (!("depotIndex" in routeSet) || routeSet.depotIndex.tiles != sideOpt.otherTiles)
      routeSet.depotIndex <- { tiles = sideOpt.otherTiles, members = null, far = {} };
    sideOpt = clone sideOpt;
    sideOpt.otherTiles = routeSet.depotIndex;
  }
  return OpexRailDepotTryAtAnchorBeforeIndexed(tiles, index, routeSet, forbidden, requireStraight,
      requireBidirectional, enforceAnchorForbidden, sideOpt);
}

function OpexRailDepotOppositeSideIndexed(anchor, prev, next, preferredSide, other)
{
  if (typeof other != "table")
    return OpexRailDepotOppositeSideBeforeIndexed(anchor, prev, next, preferredSide, other);
  local dx = AIMap.GetTileX(next) - AIMap.GetTileX(anchor);
  local dy = AIMap.GetTileY(next) - AIMap.GetTileY(anchor);
  if (dx * dx + dy * dy != 1) return preferredSide;
  // Ne construire l'index qu'a la premiere ancre droite admissible.
  if (other.members == null) {
    other.members = {};
    foreach (tile in other.tiles) other.members[tile] <- true;
  }
  local members = other.members;
  local nearPos = (OpexRailOffsetTileChecked(anchor, -dy, dx) in members)
      || (OpexRailOffsetTileChecked(anchor, -2 * dy, 2 * dx) in members);
  local nearNeg = (OpexRailOffsetTileChecked(anchor, dy, -dx) in members)
      || (OpexRailOffsetTileChecked(anchor, 2 * dy, -2 * dx) in members);
  if (nearPos && nearNeg) return 2;
  if (nearPos) return -1;
  if (nearNeg) return 1;
  // A distance, conserver la premiere tuile a egalite dans l'ordre du trace.
  if (anchor in other.far) {
    local hit = other.far[anchor];
    if (hit.next == next && hit.preferred == preferredSide) return hit.side;
  }
  local side = OpexRailDepotOppositeSideBeforeIndexed(anchor, prev, next, preferredSide, other.tiles);
  other.far[anchor] <- { next = next, preferred = preferredSide, side = side };
  return side;
}

function OpexInstallDepotIndex()
{
  if (OpexRailDepotTryAtAnchor == OpexRailDepotTryAtAnchorIndexed) return;
  ::OpexRailDepotTryAtAnchorBeforeIndexed <- OpexRailDepotTryAtAnchor;
  ::OpexRailDepotOppositeSideBeforeIndexed <- OpexRailDepotOppositeSide;
  ::OpexRailDepotTryAtAnchor = OpexRailDepotTryAtAnchorIndexed;
  ::OpexRailDepotOppositeSide = OpexRailDepotOppositeSideIndexed;
}

/* 19/12 : journal de pose seulement. Les hooks existent deja pour le rollback
 * (RailTrackGuardOn est vrai sous DECISION_LOG). Un compteur EXTERIEUR au
 * chantier lit le compteur actif du moteur y compris sous les AIAccounting
 * de pose (OpenTTD 15.3, script_accounting.cpp). Ne jamais ouvrir de compteur
 * dans la pose : sa destruction soustrairait la facture a actualCost. */
function OpexRailBillInstall()
{
  if (OpexBuildLine == OpexBuildLineBilled) return;
  ::OPEX_RAIL_BILL <- { line = OpexBuildLine, track = OpexBuildTrack,
      before = OpexRailTrackGuardBefore, after = OpexRailTrackGuardAfter,
      segmented = OpexSegmentedResult,
      meter = null, current = null };
  ::OpexSegmentedResult = OpexSegmentedResultBilled;
  ::OpexBuildLine = OpexBuildLineBilled;
  ::OpexBuildTrack = OpexBuildTrackBilled;
  ::OpexRailTrackGuardBefore = OpexRailTrackGuardBeforeWithBill;
  ::OpexRailTrackGuardAfter = OpexRailTrackGuardAfterBilled;
}

function OpexBuildLineBilled(catalog, budget, candidate, alternativeRatio, hardCap = 10000)
{
  local b = OPEX_RAIL_BILL;
  b.meter = AIAccounting();
  b.tracks <- [];
  local result = b.line(catalog, budget, candidate, alternativeRatio, hardCap);
  b.meter = null;
  result.trackBills <- b.tracks;
  return result;
}

function OpexBuildTrackBilled(tiles, structures = null, failure = null, options = null)
{
  local b = OPEX_RAIL_BILL;
  if (b.meter == null) return b.track(tiles, structures, failure, options);
  local bill = { total = 0, works = 0, rail = 0, cells = 0, start = 0,
      unit = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_TRACK) };
  b.current = bill;
  local start = b.meter.GetCosts();
  local failed = b.track(tiles, structures, failure, options);
  bill.total = b.meter.GetCosts() - start;
  b.current = null;
  b.tracks.append(bill);
  return failed;
}

function OpexRailTrackGuardBeforeWithBill(rec, tiles, i, own)
{
  local b = OPEX_RAIL_BILL;
  if (b.current != null && AIMap.DistanceManhattan(tiles[i], tiles[i + 1]) > 1)
    b.current.start = b.meter.GetCosts();
  return b.before(rec, tiles, i, own);
}

function OpexRailTrackGuardAfterBilled(rec, tiles, i, own, had, ok)
{
  local b = OPEX_RAIL_BILL;
  b.after(rec, tiles, i, own, had, ok);
  local bill = b.current;
  if (bill == null || !ok || had || tiles[i - 1] == tiles[i + 1]
      || AIMap.DistanceManhattan(tiles[i - 1], tiles[i]) > 1) return;
  local dist = AIMap.DistanceManhattan(tiles[i], tiles[i + 1]);
  if (dist > 1) {
    bill.works += b.meter.GetCosts() - bill.start;
    bill.cells += dist + 1;
  } else {
    bill.rail += bill.unit;
    bill.cells++;
  }
}

/* Cout de la voie posee, hors gares, depots et materiel. Ouvrage avec ses
 * tetes. Sol = residu hors ouvrages, y compris fondations et reprises. */
function OpexRailBillLog(line, result)
{
  if (!("trackBills" in result)) return;
  foreach (k, bill in result.trackBills) {
    OpexDecide("RAIL_TRACK_COST", "line=" + line + " track=" + (k + 1)
        + " kept=" + ((k == 0 || result.doubleTrack == 1) ? 1 : 0)
        + " cells=" + bill.cells + " total=" + bill.total + " rail=" + bill.rail
        + " works=" + bill.works + " ground=" + (bill.total - bill.rail - bill.works)
        + " score=" + (k == 0 ? result.pathScore : -1)
        + " segments=" + result.segmentedSegments);
  }
}

/* Journal : additionner les g des seuls segments retenus, meme apres retour
 * arriere. Une jonction locale forcee n'a aucun score A*. Les deux premieres
 * cases d'une reprise sont deja dans le prefixe (OpexAdvanceSegmentedSearch). */
function OpexRailBillCut(state, frontier)
{
  if (!("scoreCuts" in state)) state.scoreCuts <- [];
  local size = state.prefix == null ? 0 : state.prefix.len();
  foreach (node in frontier) {
    state.scoreCuts.push({ size = size, tiles = OpexSegmentTiles(node), score = node.GetCost() });
  }
}

function OpexSegmentedResultBilled(state, path, stop, done)
{
  local result = OPEX_RAIL_BILL.segmented(state, path, stop, done);
  if (stop != "OK" || !("scoreCuts" in state)) return result;
  local n = state.prefix.len() - OpexSegmentTiles(path).len() + 2;
  local score = path.GetCost();
  for (local i = state.scoreCuts.len() - 1; i >= 0 && n > 2; i--) {
    local cut = state.scoreCuts[i];
    local offset = cut.size == 0 ? 0 : cut.size - 2;
    local end = offset + cut.tiles.len();
    if (end != n && !(end == n - 1 && AIMap.DistanceManhattan(state.prefix[end - 1], state.prefix[end]) > 1)) continue;
    local j = 0;
    while (j < cut.tiles.len() && cut.tiles[j] == state.prefix[offset + j]) j++;
    if (j != cut.tiles.len()) continue;
    score += cut.score;
    n = cut.size;
  }
  result.pathScore <- n <= 2 ? score : -1;
  return result;
}
