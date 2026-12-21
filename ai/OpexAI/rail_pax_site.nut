// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_pax_site (GARES-LOIN, 17/12) : gares voyageurs dans l'autorite de leur ville.
 *
 * Constat (#66, 12 graines mm1930 sur 10 ans, docs/journaux/gares_loin_20261217.md) : sur
 * 383 gares voyageurs distinctes, 23 ont leur tuile nord gouvernee par une AUTRE ville que la
 * ville servie (AITile.GetTownAuthority) ; 14 d'entre elles sont des bouts faibles, contre 2
 * sur les 360 gouvernees par la ville servie. Aucun bout faible n'a d'arret joint.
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
 * Valider l'industrie du centre pour le filtre rival et V307S_PLANS.
 * Liberer le marqueur de ville meme si la recherche leve une erreur.
 * Meme autorite pour les sites de reparation EB6.
 */

/* town.h:217 : TOWN_COUNCIL_PERMISSIVE. Sous cette attitude, CheckIfAuthorityAllowsNewStation
 * accepte toute gare (town_cmd.cpp:3923) : aucune mairie ne refuse. */
const RPS_COUNCIL_PERMISSIVE = 3;

RPS_TOWN <- null;   // ville servie pendant une recherche voyageurs filtree, sinon null
RPS_OUTSIDE <- 0;   // rectangles ecartes hors de son autorite pendant cette recherche (journal)

/* Une seule valeur err=, priorite a A si les deux poses echouent. V190 peut tenter
 * les paires avant les poses simples. Un refus de garde n'a lance aucune commande de gare. */
function OpexRpsStationError(errors, okA)
{
  local side = okA ? "B" : "A";
  if (side in errors) return errors[side];
  local pair = okA ? "stn_b2" : "stn_a2";
  return pair in errors ? errors[pair] : AIError.ERR_PRECONDITION_FAILED;
}

/* Plus grande distance de Manhattan gouvernee : ClosestTownFromTile(tile, threshold) exige une
 * distance strictement inferieure au reglage. -1 si le reglage est illisible. */
function OpexRpsReach()
{
  local dist = AIGameSettings.GetValue("economy.dist_local_authority");
  return dist > 0 ? dist - 1 : -1;
}

/* Meme verdict que CheckIfAuthorityAllowsNewStation pour une gare gouvernee par `town` :
 * GetRating rend un echelon, APPALLING et VERY_POOR sont exactement les notes <= -200.
 * TOWN_RATING_NONE : note initiale RATING_INITIAL (500), acceptee. */
function OpexRpsRefuses(town)
{
  if (AIGameSettings.GetValue("difficulty.town_council_tolerance") == RPS_COUNCIL_PERMISSIVE) return false;
  local rating = AITown.GetRating(town, AICompany.COMPANY_SELF);
  return rating == AITown.TOWN_RATING_APPALLING || rating == AITown.TOWN_RATING_VERY_POOR;
}

/* Ville servie par une recherche de gare voyageurs : le centre d'un candidat voyageurs est la
 * tuile de sa ville. Rend null pour le fret, le courrier seul ou un centre industriel. */
function OpexRpsServedTown(center, cargo)
{
  if (AICargo.GetTownEffect(cargo) != AICargo.TE_PASSENGERS) return null;
  local town = AITile.GetClosestTown(center);
  if (!AITown.IsValidTown(town) || AITown.GetLocation(town) != center) return null;
  return town;
}

/* Tuile nue : herbe, terrain accidente, neige, desert ou cote. Planter y donne +7 a la ville
 * d'autorite (tree_cmd.cpp:589-592). Exclus : arbres (un arbre de plus au double du prix, sans
 * note, tree_cmd.cpp:520-540), routes, champs et rochers (deblayes a nos frais avant plantation). */
function OpexRpsBare(tile)
{
  return AITile.IsBuildable(tile) && !AITile.HasTreeOnTile(tile) && !AIRoad.IsRoadTile(tile)
      && !AITile.IsFarmTile(tile) && !AITile.IsRockTile(tile);
}

/* Echelon au plus VERY_POOR, NONE compris (sans note, la premiere plantation la cree). */
function OpexRpsLow(town)
{
  local rating = AITown.GetRating(town, AICompany.COMPANY_SELF);
  return rating >= AITown.TOWN_RATING_NONE && rating <= AITown.TOWN_RATING_VERY_POOR;
}

/* Plante sur les tuiles nues gouvernees par `town`, du bord de son autorite vers le centre : les
 * gares et aeroports se posent pres du centre, ou un arbre serait deblaye a -35. S'arrete des que
 * la mairie accepte ou faute de caisse. Rend le nombre d'arbres plantes. */
function OpexRpsPlant(town)
{
  local reach = OpexRpsReach();
  if (reach < 0 || !OpexRpsLow(town)) return 0;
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
        if (!OpexRpsBare(tile) || AITile.GetTownAuthority(tile) != town) continue;
        if (!AITile.PlantTree(tile)) {
          if (AIError.GetLastError() == AIError.ERR_NOT_ENOUGH_CASH) return planted;
          continue;
        }
        /* En mode test la commande reussit sans arbre ni note : rien a attendre de la suite. */
        if (!AITile.HasTreeOnTile(tile)) return planted;
        planted++;
        if (!OpexRpsLow(town)) return planted;
      }
    }
  }
  return planted;
}

/* Ramener la mairie juste au-dessus du refus (echelon > VERY_POOR). */
function OpexRpsRestore(town, where)
{
  local before = AITown.GetRating(town, AICompany.COMPANY_SELF);
  local planted = OpexRpsPlant(town);
  if (DECISION_LOG)
    OpexDecide("RAIL_PAX_SITE", "phase=restore where=" + where + " town=" + town + " before=" + before
        + " after=" + AITown.GetRating(town, AICompany.COMPANY_SELF) + " planted=" + planted);
  return planted;
}

/* Enveloppe d'OpexStationPlans, meme arite (12). */
function OpexRpsStationPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                             wantProduction, stats = null, requireDouble = false, exactCargo = false,
                             workMark = null)
{
  local town = OpexRpsServedTown(center, cargo);
  if (town != null && OpexRpsRefuses(town)) OpexRpsRestore(town, "site");
  if (town == null)
    return OpexRpsPlansBase(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                            wantProduction, stats, requireDouble, exactCargo, workMark);
  if (OpexRpsRefuses(town)) {
    if (DECISION_LOG)
      OpexDecide("RAIL_PAX_SITE", "phase=skip town=" + town + " center=" + center + " len=" + length
          + " rating=" + AITown.GetRating(town, AICompany.COMPANY_SELF));
    return [];
  }
  /* La tuile de base parcourt l'anneau de Chebyshev r ; l'ancre (tuile nord, celle que juge la
   * mairie) recule au plus de length - 1 vers -x ou -y. Au-dela de reach + length - 1, aucune
   * ancre n'est a moins de dist_local_authority du centre : rien a gouverner. */
  local reach = OpexRpsReach();
  if (reach >= 0 && length > 0 && radius > reach + length - 1) radius = reach + length - 1;
  RPS_TOWN = town;
  RPS_OUTSIDE = 0;
  local plans = OpexRpsPlansBase(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                                 wantProduction, stats, requireDouble, exactCargo, workMark);
  RPS_TOWN = null;
  if (DECISION_LOG)
    OpexDecide("RAIL_PAX_SITE", "phase=gate town=" + town + " center=" + center + " len=" + length
        + " radius=" + radius + " plans=" + plans.len() + " outside=" + RPS_OUTSIDE);
  return plans;
}

/* Le chemin normal libere deja RPS_TOWN. Installer le rattrapage autour de
 * l'enveloppe pour couvrir aussi le remplacement ulterieur de sa base par l'anneau. */
function OpexRpsGuardedPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                             wantProduction, stats = null, requireDouble = false, exactCargo = false,
                             workMark = null)
{
  try {
    return OpexRpsStationPlans(center, otherCenter, radius, length, maxPlans, cargo, coverage,
                               wantProduction, stats, requireDouble, exactCargo, workMark);
  } catch (err) {
    RPS_TOWN = null;
    throw err;
  }
}

/* Premier filtre par rectangle de quai de la spirale (seul appelant : OpexStationPlans).
 * Un rectangle hors de l'autorite de la ville servie compte comme sans cargo : la spirale passe
 * au suivant, exactement comme si le filtre etait dans sa boucle. Meme arite (6). */
function OpexRpsCargoValue(anchor, step, length, cargo, coverage, wantProduction)
{
  if (RPS_TOWN != null && AITile.GetTownAuthority(anchor) != RPS_TOWN) {
    RPS_OUTSIDE++;
    return 0;
  }
  return OpexRpsCargoValueBase(anchor, step, length, cargo, coverage, wantProduction);
}

/* Bit 2 : OpexRailDemolish ne deboise que des empreintes de gare avant BuildRailStation
 * (execution, V190, doublement, V233L) ; ses retours arriere ne retirent que nos voies, sans
 * arbre. Apres le deboisement d'une tuile boisee, si sa ville d'autorite refuse desormais, la
 * ramener avant la pose. Meme arite (2). */
function OpexRpsDemolish(tile, where)
{
  local town = AITile.HasTreeOnTile(tile) ? AITile.GetTownAuthority(tile) : null;
  local done = OpexRpsDemolishBase(tile, where);
  if (town != null && AITown.IsValidTown(town) && OpexRpsRefuses(town)) OpexRpsRestore(town, where);
  return done;
}

/* Avant les arrets joints d'une gare voyageurs, la mairie doit accepter ; leur test en
 * mode test devance le recours OpexBoostTownRating, jamais atteint. Meme arite (5). */
function OpexRpsStops(platform, stationId, townId, paxCargo, maxStops)
{
  if (maxStops > 0 && AITown.IsValidTown(townId) && OpexRpsRefuses(townId)) OpexRpsRestore(townId, "stops");
  return OpexRpsStopsBase(platform, stationId, townId, paxCargo, maxStops);
}

function OpexRpsInstall()
{
  ::OpexRpsPlansBase <- OpexStationPlans;
  ::OpexStationPlans = OpexRpsGuardedPlans;
  ::OpexRpsCargoValueBase <- OpexRailPlatformCargoValue;
  ::OpexRailPlatformCargoValue = OpexRpsCargoValue;
  ::OpexRpsDemolishBase <- OpexRailDemolish;
  ::OpexRailDemolish = OpexRpsDemolish;
  /* v275_auto.nut (requis avant ce chargeur) differe les arrets puis appelle
   * OpexV275OriginalStops : c'est elle qui pose. Sans V275, la fonction V207 pose
   * directement. La VM d'OpenTTD n'expose pas la table racine : d'ou le try. */
  try {
    ::OpexRpsStopsBase <- OpexV275OriginalStops;
    ::OpexV275OriginalStops = OpexRpsStops;
  } catch (missing) {
    ::OpexRpsStopsBase <- OpexV207RailBuildJoinedStops;
    ::OpexV207RailBuildJoinedStops = OpexRpsStops;
  }
}
