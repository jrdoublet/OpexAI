// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_pax_site (GARES-LOIN, 17/12) : gares voyageurs dans l'autorite de leur ville.
 *
 * L'autorite qui decide du chantier peut etre celle d'une ville voisine.
 * AITile.GetTownAuthority tient compte de la tuile nord de la gare.
 * Verifier sa ville avant de retenir un emplacement evite de perdre la
 * desserte du centre lorsque la gare se trouve entre deux villes.
 *
 * Mecanisme (town_cmd.cpp:3920, OpenTTD 15.3) : CheckIfAuthorityAllowsNewStation refuse toute
 * gare dont la tuile nord a pour ville d'autorite (ClosestTownFromTile, distance de Manhattan
 * < economy.dist_local_authority) une ville dont notre note est <= RATING_VERYPOOR (-200).
 * Une mairie hostile, souvent par nos propres deboisements (-35 par tuile boisee, tree_cmd.cpp
 * :718-733), refuse donc tout le centre ; la spirale d'OpexStationPlans ne garde que des plans
 * hors de sa portee, l'A* choisit le plus proche de l'autre bout, et la gare ne couvre ni la
 * ville ni aucune route ou poser un arret joint.
 *
 * Un plan voyageurs n'est garde que si sa tuile nord est gouvernee par la ville
 *   servie ; tant que la mairie refuse, la recherche rend vide sans balayer (meme
 *   verdict que le moteur, sans la spirale de 0,2 a 1,1 M d'opcodes des gares lointaines).
 * Quand la mairie de la ville servie refuse (avant la recherche, apres notre propre
 *   deboisement de l'empreinte d'une gare a l'execution, avant les arrets joints), planter
 *   sur ses tuiles nues du bord de l'autorite vers le centre jusqu'a ce qu'elle accepte.
 * Garder l'erreur de la commande de gare qui echoue (journal des deux executeurs).
 * Valider l'industrie du centre pour le filtre rival et la sonde de plans de gare.
 * Liberer le marqueur de ville meme si la recherche leve une erreur.
 * Meme autorite pour les sites de reparation ferroviaire.
 */

/* town.h:217 : TOWN_COUNCIL_PERMISSIVE. Sous cette attitude, CheckIfAuthorityAllowsNewStation
 * accepte toute gare (town_cmd.cpp:3923) : aucune mairie ne refuse. */
const RAIL_PASSENGER_SITE_COUNCIL_PERMISSIVE = 3;

RAIL_PASSENGER_SITE_TOWN <- null;   // ville servie pendant une recherche voyageurs filtree, sinon null
RAIL_PASSENGER_SITE_OUTSIDE <- 0;   // rectangles ecartes hors de son autorite pendant cette recherche (journal)

/* Une seule valeur err=, priorite a A si les deux poses echouent. La double voie peut tenter
 * les paires avant les poses simples. Un refus de garde n'a lance aucune commande de gare. */
function OpexRailPassengerSiteStationError(errors, okA)
{
  local side = okA ? "B" : "A";
  if (side in errors) return errors[side];
  local pair = okA ? "stn_b2" : "stn_a2";
  return pair in errors ? errors[pair] : AIError.ERR_PRECONDITION_FAILED;
}

/* Plus grande distance de Manhattan gouvernee : ClosestTownFromTile(tile, threshold) exige une
 * distance strictement inferieure au reglage. -1 si le reglage est illisible. */
function OpexRailPassengerSiteReach()
{
  local dist = AIGameSettings.GetValue("economy.dist_local_authority");
  return dist > 0 ? dist - 1 : -1;
}

/* Meme verdict que CheckIfAuthorityAllowsNewStation pour une gare gouvernee par `town` :
 * GetRating rend un echelon, APPALLING et VERY_POOR sont exactement les notes <= -200.
 * TOWN_RATING_NONE : note initiale RATING_INITIAL (500), acceptee. */
function OpexRailPassengerSiteRefuses(town)
{
  if (AIGameSettings.GetValue("difficulty.town_council_tolerance") == RAIL_PASSENGER_SITE_COUNCIL_PERMISSIVE) return false;
  local rating = AITown.GetRating(town, AICompany.COMPANY_SELF);
  return rating == AITown.TOWN_RATING_APPALLING || rating == AITown.TOWN_RATING_VERY_POOR;
}

/* Ville servie par une recherche de gare voyageurs : le centre d'un candidat voyageurs est la
 * tuile de sa ville. Rend null pour le fret, le courrier seul ou un centre industriel. */
function OpexRailPassengerSiteServedTown(center, cargo)
{
  if (AICargo.GetTownEffect(cargo) != AICargo.TE_PASSENGERS) return null;
  local town = AITile.GetClosestTown(center);
  if (!AITown.IsValidTown(town) || AITown.GetLocation(town) != center) return null;
  return town;
}

/* Tuile nue : herbe, terrain accidente, neige, desert ou cote. Planter y donne +7 a la ville
 * d'autorite (tree_cmd.cpp:589-592). Exclus : arbres (un arbre de plus au double du prix, sans
 * note, tree_cmd.cpp:520-540), routes, champs et rochers (deblayes a nos frais avant plantation). */
function OpexRailPassengerSiteBare(tile)
{
  return AITile.IsBuildable(tile) && !AITile.HasTreeOnTile(tile) && !AIRoad.IsRoadTile(tile)
      && !AITile.IsFarmTile(tile) && !AITile.IsRockTile(tile);
}

/* Echelon au plus VERY_POOR, NONE compris (sans note, la premiere plantation la cree). */
function OpexRailPassengerSiteLow(town)
{
  local rating = AITown.GetRating(town, AICompany.COMPANY_SELF);
  return rating >= AITown.TOWN_RATING_NONE && rating <= AITown.TOWN_RATING_VERY_POOR;
}

/* Plante sur les tuiles nues gouvernees par `town`, du bord de son autorite vers le centre : les
 * gares et aeroports se posent pres du centre, ou un arbre serait deblaye a -35. S'arrete des que
 * la mairie accepte ou faute de caisse. Rend le nombre d'arbres plantes. */
function OpexRailPassengerSitePlant(town)
{
  local reach = OpexRailPassengerSiteReach();
  if (reach < 0 || !OpexRailPassengerSiteLow(town)) return 0;
  local planted = 0;
  local center = AITown.GetLocation(town);
  local cx = AIMap.GetTileX(center);
  local cy = AIMap.GetTileY(center);
  local sizeX = AIMap.GetMapSizeX();
  local sizeY = AIMap.GetMapSizeY();
  for (local d = reach; d >= 0; d--) {
    for (local dx = -d; dx <= d; dx++) {
      local x = cx + dx;
      if (x < 0 || x >= sizeX) continue;
      local rest = d - abs(dx);
      local stride = rest > 0 ? 2 * rest : 1;
      for (local dy = -rest; dy <= rest; dy += stride) {
        local y = cy + dy;
        if (y < 0 || y >= sizeY) continue;
        local tile = AIMap.GetTileIndex(x, y);
        if (!OpexRailPassengerSiteBare(tile) || AITile.GetTownAuthority(tile) != town) continue;
        if (!AITile.PlantTree(tile)) {
          if (AIError.GetLastError() == AIError.ERR_NOT_ENOUGH_CASH) return planted;
          continue;
        }
        /* En mode test la commande reussit sans arbre ni note : rien a attendre de la suite. */
        if (!AITile.HasTreeOnTile(tile)) return planted;
        planted++;
        if (!OpexRailPassengerSiteLow(town)) return planted;
      }
    }
  }
  return planted;
}

/* Ramener la mairie juste au-dessus du refus (echelon > VERY_POOR). */
function OpexRailPassengerSiteRestore(town, where, reserve = null)
{
  local before = AITown.GetRating(town, AICompany.COMPANY_SELF);
  local planted = reserve == null ? OpexRailPassengerSitePlant(town) : OpexRailPassengerSitePlantRows(town, reserve);
  if (DECISION_LOG)
    OpexDecide("RAIL_PAX_SITE", "phase=restore where=" + where + " town=" + town + " before=" + before
        + " after=" + AITown.GetRating(town, AICompany.COMPANY_SELF) + " planted=" + planted);
  return planted;
}

/* Enveloppe d'OpexStationPlans, meme arite (12). */
function OpexRailPassengerSiteStationPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                             wantProduction, stats = null, requireDouble = false, exactCargo = false,
                             workMark = null)
{
  local town = OpexRailPassengerSiteServedTown(center, cargo);
  if (town != null && OpexRailPassengerSiteRefuses(town)) OpexRailPassengerSiteRestore(town, "site");
  if (town == null)
    return OpexRailPassengerSitePlansDirect(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                            wantProduction, stats, requireDouble, exactCargo, workMark);
  if (OpexRailPassengerSiteRefuses(town)) {
    if (DECISION_LOG)
      OpexDecide("RAIL_PAX_SITE", "phase=skip town=" + town + " center=" + center + " len=" + length
          + " rating=" + AITown.GetRating(town, AICompany.COMPANY_SELF));
    return [];
  }
  /* La tuile de base parcourt l'anneau de Chebyshev r ; l'ancre (tuile nord, celle que juge la
   * mairie) recule au plus de length - 1 vers -x ou -y. Au-dela de reach + length - 1, aucune
   * ancre n'est a moins de dist_local_authority du centre : rien a gouverner. */
  local reach = OpexRailPassengerSiteReach();
  if (reach >= 0 && length > 0 && radius > reach + length - 1) radius = reach + length - 1;
  RAIL_PASSENGER_SITE_TOWN = town;
  RAIL_PASSENGER_SITE_OUTSIDE = 0;
  local plans = OpexRailPassengerSitePlansDirect(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                                 wantProduction, stats, requireDouble, exactCargo, workMark);
  RAIL_PASSENGER_SITE_TOWN = null;
  if (DECISION_LOG)
    OpexDecide("RAIL_PAX_SITE", "phase=gate town=" + town + " center=" + center + " len=" + length
        + " radius=" + radius + " plans=" + plans.len() + " outside=" + RAIL_PASSENGER_SITE_OUTSIDE);
  return plans;
}

/* Le chemin normal libere deja RPS_TOWN. Installer le rattrapage autour de
 * l'enveloppe pour couvrir aussi le remplacement ulterieur de sa base par l'anneau. */
function OpexStationPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                             wantProduction, stats = null, requireDouble = false, exactCargo = false,
                             workMark = null)
{
  try {
    return OpexRailPassengerSiteStationPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                               wantProduction, stats, requireDouble, exactCargo, workMark);
  } catch (err) {
    RAIL_PASSENGER_SITE_TOWN = null;
    throw err;
  }
}

// NoAI reports both town and unowned roads as COMPANY_INVALID. A council
// refusing stations also refuses clearing its own roads (road_cmd.cpp:264).
function OpexStopRoadForTrees(tile, town)
{
  if (AITile.GetTownAuthority(tile) != town || AIRail.IsLevelCrossingTile(tile)) return false;
  local owner = AITile.GetOwner(tile);
  if (owner != AICompany.COMPANY_INVALID)
    return AICompany.IsMine(owner) || AIGameSettings.GetValue("construction.road_stop_on_competitor_road") != 0;
  local shield = AIAccounting();
  local test = AITestMode();
  local clear = AITile.DemolishTile(tile);
  return clear;
}

// Same spread, coverage and production filters as OpexPlaceJoinedStops.
function OpexRailStopForTrees(platform, town, cargo)
{
  if (platform == null) return false;
  local a = platform.anchor;
  local b = "length" in platform && "step" in platform ? a + (platform.length - 1) * platform.step : a;
  if (b < a) { local tmp = a; a = b; b = tmp; }
  local spread = AIGameSettings.GetValue("station.station_spread");
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_BUS_STOP);
  local rail = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local x0 = AIMap.GetTileX(a), x1 = AIMap.GetTileX(b);
  local y0 = AIMap.GetTileY(a), y1 = AIMap.GetTileY(b);
  local width = AIMap.GetMapSizeX(), height = AIMap.GetMapSizeY();
  for (local y = y1 - spread + 1; y < y0 + spread; y++) {
    if (y < 1 || y >= height - 1) continue;
    for (local x = x1 - spread + 1; x < x0 + spread; x++) {
      if (x < 1 || x >= width - 1) continue;
      local t = AIMap.GetTileIndex(x, y);
      if (!AIRoad.IsRoadTile(t) || AITile.IsStationTile(t)) continue;
      local dx = x < x0 ? x0 - x : (x > x1 ? x - x1 : 0);
      local dy = y < y0 ? y0 - y : (y > y1 ? y - y1 : 0);
      if (dx + dy <= rail || AITile.GetCargoProduction(t, cargo, 1, 1, radius) <= 0) continue;
      foreach (step in [1, -1, width, -width])
        if (AIRoad.IsRoadTile(t + step) && AIRoad.AreRoadTilesConnected(t, t + step)) {
          if (OpexStopRoadForTrees(t, town)) return true;
          break;
        }
    }
  }
  return false;
}

/* Avant les arrets joints d'une gare voyageurs, la mairie doit accepter ; leur test en
 * mode test devance le recours OpexBoostTownRating, jamais atteint. Meme arite (5). */
function OpexArbitrageDirectJoinedStops(platform, stationId, townId, paxCargo, maxStops)
{
  if (maxStops > 0 && AITown.IsValidTown(townId) && OpexRailPassengerSiteRefuses(townId)
      && (AIGameSettings.GetValue("construction.road_stop_on_town_road") != 0
          || OpexRailStopForTrees(platform, townId, paxCargo)))
    OpexRailPassengerSiteRestore(townId, "stops");
  return OpexPlaceJoinedStops(platform, stationId, townId, paxCargo, maxStops);
}
