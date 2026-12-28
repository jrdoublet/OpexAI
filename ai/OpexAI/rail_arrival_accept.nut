// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_arrival_accept, bit 1. Avant les plans de quai d'une ligne de fret neuve, une lecture du
 * jeu prouve qu'aucun quai d'arrivee ne peut accepter le cargo : le couple est alors ecarte comme
 * par un echec SITEB, sans payer le balayage.
 *
 * Preuve. Les plans (OpexStationPlans dans ses quatre parcours : l'historique de builder_rail.nut
 * et les trois de opmagic_station_generated.nut ; puis le devis EB6) ne gardent un quai d'arrivee
 * de fret que si AITile.GetCargoAcceptance, au rayon de captage du catalogue, atteint
 * ROAD_ACCEPTANCE_FULL_UNIT : lue tuile par tuile du quai, maximum garde
 * (OpexRailPlatformCargoValue), ou sur le rectangle du quai (devis EB6). Le jeu somme cette valeur
 * sur le rectangle etendu, tuile par tuile, et chaque terme est positif ou nul. Toute tuile de quai
 * essayee est a `reach` cases au plus de l'arrivee, en index : base du balayage dans
 * STATION_SEARCH_RADIUS, ou ancre du devis a coverage + length - 1, puis length - 1 cases de quai.
 * Le balayage avance par index (center + GetTileIndex(dx, dy)) : au-dela du bord ouest, l'index
 * revient au bord est une ligne plus haut ; au-dela du bord est, au bord ouest une ligne plus bas.
 * Le devis ne replie pas (OpexLongGoodsOffsetTile borne x et y). La zone est donc le rectangle
 * autour de l'arrivee, plus les bandes repliees de l'autre bord. Les rectangles lus, etendus par le
 * jeu du meme rayon que les lectures des plans, contiennent le captage de chaque quai essaye : leur
 * somme majore chacune de ces lectures. Sous le seuil, aucun quai n'est garde.
 *
 * Portee. La preuve vaut pour la carte au moment de la lecture : une acceptation qui apparait
 * pendant les jours qu'aurait pris le balayage n'est pas vue, et le couple ne revient qu'apres son
 * refroidissement. Elle ne vaut que dans un sens : une zone au seuil ou au-dessus ne garantit aucun
 * quai ; les plans decident alors comme aujourd'hui.
 *
 * Charge seulement si le bit est allume (OpexLoadRailArrivalAccept, settings.nut). Rien n'est
 * sauvegarde : un refus laisse la memoire d'un SITEB (couple abandonne, memoire d'arrivee), aux
 * ecarts pres que le rapport du lot decrit (docs/journaux/arrivee_sans_acceptation_20261224.md). */

/* Longueur de quai la plus grande que les plans essaieront pour ce candidat. */
function OpexArrivalAcceptLength(catalog, candidate)
{
  local length = candidate.platformLength;
  if (length > catalog.platformLength) length = catalog.platformLength;
  if (("joinPlatform" in candidate) && candidate.joinPlatform != null
      && candidate.joinPlatform.length > length) length = candidate.joinPlatform.length;
  return length;
}

/* Un rectangle de la zone, coupe aux colonnes 1 a lastX et aux lignes 1 a lastY. La derniere
 * colonne et la derniere ligne de la carte sont toujours vides (MP_VOID) : aucun quai n'y tient.
 * Avec construction.freeform_edges, la colonne 0 et la ligne 0 aussi ; sans lui, un quai peut y
 * tenir, mais le jeu etend le rectangle coupe du rayon de captage, qui les atteint. Un seul appel
 * pour le rectangle : le jeu l'etend du rayon passe sous station.modified_catchment, de
 * CA_UNMODIFIED sinon, comme pour les lectures des plans. */
function OpexArrivalAcceptRead(cargo, coverage, x0, y0, x1, y1, lastX, lastY)
{
  if (x0 < 1) x0 = 1;
  if (x0 > lastX) x0 = lastX;
  if (x1 < 1) x1 = 1;
  if (x1 > lastX) x1 = lastX;
  if (y0 < 1) y0 = 1;
  if (y0 > lastY) y0 = lastY;
  if (y1 < 1) y1 = 1;
  if (y1 > lastY) y1 = lastY;
  local value = AITile.GetCargoAcceptance(AIMap.GetTileIndex(x0, y0), cargo,
      x1 - x0 + 1, y1 - y0 + 1, coverage);
  return value;
}

/* Hors champ, null sans aucune lecture : voyageurs (l'arrivee se juge a la production), biens
 * longs (leur propre planificateur), trace pret (aucun plan), devis EB6 en memoire, quai joint a
 * l'arrivee (aucun test d'acceptation dans les plans joints). Sinon la valeur lue, -1 compris. */
function OpexArrivalAcceptZone(catalog, candidate)
{
  if (candidate.kind != "freight" || OpexIsLongGoodsCandidate(candidate)) return null;
  if (("railPlan" in candidate) && candidate.railPlan != null) return null;
  /* Un devis EB6 en memoire (STNFAIL ou admission) porte deja son quai d'arrivee, d'une longueur
   * passee : les plans le revalident avant tout balayage. */
  local repairKey = OpexRailSiteRepairKey(candidate);
  if ((repairKey in RAIL_SITE_REPAIR_CACHE) && RAIL_SITE_REPAIR_CACHE[repairKey] != null) return null;
  if (("joinPlatform" in candidate) && candidate.joinPlatform != null
      && ("joinEnd" in candidate) && candidate.joinEnd == "B") return null;
  local coverage = catalog.railCoverage;
  local length = OpexArrivalAcceptLength(catalog, candidate);
  local reach = STATION_SEARCH_RADIUS;
  local repair = coverage + length - 1;
  if (repair > reach) reach = repair;
  reach += length - 1;
  local x = AIMap.GetTileX(candidate.dst);
  local y = AIMap.GetTileY(candidate.dst);
  local width = AIMap.GetMapSizeX();
  local lastX = width - 2;
  local lastY = AIMap.GetMapSizeY() - 2;
  /* L'index ferait plus d'un tour de carte d'un cote de l'arrivee : aucun certificat. En deca, une
   * zone plus large que la carte lit ses trois rectangles, qui se chevauchent : la somme compte des
   * tuiles deux fois, ce qui la majore seulement (aucun faux refus, une lecture de plus). */
  if (x - reach + width < 0 || x + reach - width >= width) return null;
  local zone = OpexArrivalAcceptRead(candidate.cargo, coverage, x - reach, y - reach, x + reach, y + reach,
      lastX, lastY);
  if (zone < 0) return zone;
  if (x - reach < 0) {
    local west = OpexArrivalAcceptRead(candidate.cargo, coverage, x - reach + width, y - reach - 1,
        width - 1, y + reach - 1, lastX, lastY);
    if (west < 0) return west;
    zone += west;
  }
  if (x + reach >= width) {
    local east = OpexArrivalAcceptRead(candidate.cargo, coverage, 0, y - reach + 1,
        x + reach - width, y + reach + 1, lastX, lastY);
    if (east < 0) return east;
    zone += east;
  }
  return zone;
}

/* Journal seul : nature de l'arrivee, par la regle de la cle du couple (OpexAbandonedPairKey) :
 * industrie valide sur la tuile ; sinon ville du generateur ; sinon industrie vivante du catalogue
 * dont l'emplacement est cette tuile (disposition sans tuile en (0, 0) : GetIndustryID y rend
 * l'identifiant invalide) ; sinon disparue. */
function OpexArrivalAcceptNature(catalog, candidate, industry)
{
  if (AIIndustry.IsValidIndustry(industry)) return "industry";
  if (("dstTown" in candidate) && candidate.dstTown >= 0) return "town";
  if (!("industries" in catalog) || catalog.industries == null) return "gone";
  local list = catalog.industries;
  for (local i = 0; i < list.len(); i++) {
    if (list[i].tile == candidate.dst && AIIndustry.IsValidIndustry(list[i].id)) return "industry";
  }
  return "gone";
}

/* Journal seul : une ligne par lecture. verdict=too_close : la zone est sous le seuil, mais le
 * couple est trop proche d'une de nos gares et l'appelant l'ecarte ensuite comme aujourd'hui.
 * industry= garde l'identifiant lu sur la tuile ; arrival= dit la nature de l'arrivee. */
function OpexArrivalAcceptLog(owner, candidate, zone, verdict)
{
  local industry = AIIndustry.GetIndustryID(candidate.dst);
  local arrival = OpexArrivalAcceptNature(owner._catalog, candidate, industry);
  OpexDecide("RAIL_ARRIVAL_ACCEPT", "src=" + candidate.src + " dst=" + candidate.dst
      + " cargo=" + candidate.cargo + " accept=" + zone
      + " length=" + OpexArrivalAcceptLength(owner._catalog, candidate)
      + " industry=" + industry + " arrival=" + arrival + " verdict=" + verdict);
}

/* Enveloppe d'OpexRailMemPreCheck : meme arite, meme retour (null ou { cause, key, entry }). La
 * memoire existante passe d'abord : un refus deja memorise ne coute aucun appel au jeu. Un couple
 * trop proche n'est pas refuse ici : l'appelant l'ecarte par too_close_*, dans l'etat
 * d'aujourd'hui, sans memoire d'arrivee. */
function OpexArrivalAcceptPreCheck(owner, candidate, pairKey)
{
  local remembered = OpexRailMemPreCheckBeforeArrival(owner, candidate, pairKey);
  if (remembered != null) return remembered;
  local zone = OpexArrivalAcceptZone(owner._catalog, candidate);
  if (zone == null) return null;
  if (zone < 0 || zone >= ROAD_ACCEPTANCE_FULL_UNIT) {
    if (DECISION_LOG) OpexArrivalAcceptLog(owner, candidate, zone, "pass");
    return null;
  }
  local close = owner._tooClose(candidate);
  if (close.hard >= 0 || close.blocking >= 0) {
    if (DECISION_LOG) OpexArrivalAcceptLog(owner, candidate, zone, "too_close");
    return null;
  }
  if (DECISION_LOG) OpexArrivalAcceptLog(owner, candidate, zone, "refuse");
  owner._markPairAbandoned(pairKey);
  OpexRailMemRecord(owner, candidate, "SITEB", null);
  /* L'appelant herite ensuite le couple (OpexRailMemInheritPair, meme cle, meme date, meme
   * compteur), qui avance aussi la revision des abandons sur grande carte : celle de
   * _markPairAbandoned est retiree, une seule avance par refus comme pour un SITEB. */
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION--;
  local refusal = { cause = "no_acceptance", key = "zone|" + candidate.dst, entry = owner._abandonedPairs[pairKey] };
  return refusal;
}

/* Au chargement du fichier, apres lines.nut : OpexRailMemPreCheckBeforeArrival garde l'objet
 * d'aujourd'hui. */
function OpexArrivalAcceptInstall()
{
  ::OpexRailMemPreCheckBeforeArrival <- ::OpexRailMemPreCheck;
  ::OpexRailMemPreCheck = OpexArrivalAcceptPreCheck;
}
