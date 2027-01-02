// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* rail_estim_vivier (masque, defaut 123). Module charge seulement si le masque
 * est non nul : a zero, aucune substitution et aucun cout.
 * Bit 1 : facteur de recette du rail voyageurs appris en partie, par distance,
 *         separe du fret.
 * Bit 2 : vivier voyageurs ouvert (noeuds et separation de rail_pax_hub) et
 *         villes aeriennes rouvertes sur leur demande residuelle (volume net
 *         de la compagnie selon le partage du jeu).
 * Bit 4 : bout faible. Une gare voyageurs dont le captage reel couvre moins
 *         de maisons que la part de la ville creditee par le modele, et dont
 *         la mairie refuse les arrets joints, retrouve la note de la ville
 *         puis repose ses arrets : le recours du constructeur, que son essai
 *         en mode test rend inatteignable (mesure du 16/12 : ces lignes
 *         rapportent 45 % de leur prevision, les autres 82 % ; la mairie
 *         refuse dans 21 poses nulles sur 29, 1 pose reussie sur 321).
 * Bit 8 : capital de classement appris des devis avant A* et des couts
 *         de construction, par classe et distance, sans effet sur la caisse.
 * Bit 16 avec le bit 2, limiter le releve de couverture aux extremites voyageurs
 *          des groupes et du stock. Seul, ce bit ne charge pas le module.
 * Bit 32 : meme apprentissage que le bit 1, sur le seul fret.
 * Bit 64 : avec le bit 32, l'a priori du fret est le profil reel/prevu mesure
 * par distance (ESTIM_RAIL_KR_PROFILE_*), plus l'identite,
 *          les bandes apprennent l'ecart des lignes de la partie a ce profil.
 *          Seul, ce bit ne charge pas le module.
 * Bit 128 : un projet de rail est classe sur ce que la societe gagne pendant sa
 *           pose, au lieu de l'intervalle moyen entre deux ouvertures (K_dec).
 * Les facteurs des bits 1, 8 et 32 se recalculent depuis les lignes sauvegardees,
 * le bit 2 depuis l'etat du jeu, le bit 4 agit a la pose des arrets joints. */

/* ------------------------------------------------------------------ bit 1 */

RAIL_POOL_ESTIMATE_OBS <- [];          // [distance, recette reelle, recette predite, lineId] par ligne voyageurs mure
RAIL_POOL_ESTIMATE_PENDING <- [];      // meme forme, cumul du rapport annuel ou du rechargement en cours
RAIL_POOL_ESTIMATE_PENDING_AT <- {};   // lineId -> rang dans REV_PENDING (une ligne compte une fois)
RAIL_POOL_ESTIMATE_MEMO <- {};         // distance -> facteur, vide a chaque publication
/* Poids de l'a priori : une ligne, l'unite de comptage des bandes (a priori
 * d'information unitaire, comme OpexEstimNeutralPriors). Les annees d'une
 * meme ligne sont correlees : l'unite independante est la ligne. */
RAIL_POOL_ESTIMATE_PRIOR_LINES <- 1.0;

RAIL_POOL_ESTIMATE_REVENUE_MASK <- 0;
RAIL_POOL_ESTIMATE_FREIGHT <- { obs = [], memo = {}, pending = [], at = {} };

function OpexRailPoolEstimateEnabled(line)
{
  if (!("mode" in line) || line.mode != "rail" || !("kind" in line)) return false;
  return (line.kind == "pax" && (RAIL_POOL_ESTIMATE_REVENUE_MASK & 1))
      || (line.kind == "freight" && (RAIL_POOL_ESTIMATE_REVENUE_MASK & 32));
}

/* Memes delegations qu'OpexEstimProfit : flotte marginale, observation et
 * recette nulle gardent le chemin d'origine. Les cinq composantes d'ESTIM
 * sont toujours actives pour tous les modes. */
function OpexRailPoolEstimatePriced(project)
{
  return project != null && OpexRailPoolEstimateEnabled(project)
      && !(("hasModeledNetMargin" in project) && project.hasModeledNetMargin)
      && !(("estimMarginalModeled" in project) && project.estimMarginalModeled)
      && !(("profitIsObserved" in project) && project.profitIsObserved)
      && ("revenueAnnual" in project) && project.revenueAnnual > 0 && ("distance" in project);
}

/* Bandes dyadiques de l'envergure de la carte (plus grande distance de
 * Manhattan possible), raffinees seulement la ou les observations les
 * separent. Chaque bande est retrecie vers sa bande mere :
 * k = (m * rho + w0 * k_mere) / (m + w0), rho rapport des sommes reel/predit,
 * m lignes de la bande. La racine part du modele sans observation (1 pour
 * la recette, droite historique pour le capital). Une bande doit isoler au
 * moins deux lignes (une seule ne separe pas la distance de la ligne) et
 * moins de lignes que sa mere (sinon elle n'apprend rien de plus). */
function OpexRailPoolEstimateBandFactor(distance, obs, k)
{
  local lo = 0, hi = OpexMapManhattanSpan();
  local measured = -1;
  while (obs.len() > 0) {
    local real = 0.0, pred = 0.0, inside = [];
    foreach (o in obs) {
      if (o[0] < lo || o[0] >= hi) continue;
      real += o[1];
      pred += o[2];
      inside.append(o);
    }
    local m = inside.len();
    if (m == 0 || pred <= 0) break;
    if (measured < 0 || (m >= 2 && m < measured)) {
      k = (m * real / pred + RAIL_POOL_ESTIMATE_PRIOR_LINES * k) / (m + RAIL_POOL_ESTIMATE_PRIOR_LINES);
      measured = m;
    }
    if (m < 2 || hi - lo < 2) break;
    local mid = (lo + hi) / 2;
    if (distance < mid) hi = mid; else lo = mid;
    obs = inside;
  }
  return k;
}

/* Bit 64. Avant toute ligne mure, une bande courte herite du niveau de sa mere,
 * alors que le rapport entre recettes reelles et prevues du fret peut
 * augmenter avec la distance. Conserver cette variation tant que le
 * trafic observe ne permet pas de l'estimer. Le profil de distance
 * porte cette pente : OpexEstimRailRevenueFactor le rend multiplie par le niveau
 * global ESTIM_K_R.rail et divise par son centre, que l'on retire ici pour ne
 * garder que la droite mesuree et sa plage de distances. */
function OpexRailPoolEstimateFreightPrior(distance)
{
  if (ESTIM_K_R.rail <= 0) return 1.0;
  return OpexEstimRailRevenueFactor(distance) * ESTIM_RAIL_KR_PROFILE_CENTER / ESTIM_K_R.rail;
}

function OpexRailPoolEstimateFactor(distance, kind = "pax")
{
  local freight = kind == "freight";
  local memo = freight ? RAIL_POOL_ESTIMATE_FREIGHT.memo : RAIL_POOL_ESTIMATE_MEMO;
  if (distance in memo) return memo[distance];
  local k = OpexRailPoolEstimateBandFactor(distance, freight ? RAIL_POOL_ESTIMATE_FREIGHT.obs : RAIL_POOL_ESTIMATE_OBS, 1.0);
  /* Les observations du fret sont deja rapportees au profil (OpexRevObserve). */
  if (freight && (RAIL_POOL_ESTIMATE_REVENUE_MASK & 64)) k *= OpexRailPoolEstimateFreightPrior(distance);
  memo.rawset(distance, k);
  return k;
}

function OpexCalibratedProfitPool(project)
{
  if (!OpexRailPoolEstimatePriced(project)) return OpexEstimProfitBeforePool(project);
  return (project.profitAnnual - (1.0 - OpexRailPoolEstimateFactor(project.distance, project.kind)) * project.revenueAnnual).tointeger();
}

function OpexEstimAttachProjectComponentsPool(project, revenue, running, amort)
{
  OpexEstimAttachProjectComponentsPrePool(project, revenue, running, amort);
  if (project == null || !OpexRailPoolEstimateEnabled(project) || !("distance" in project)) return;
  local dR = (revenue.tofloat() * OpexRailPoolEstimateFactor(project.distance, project.kind)).tointeger();
  project.deltaR = dR;
  project.deltaP = dR - running - amort;
}

function OpexRailPoolEstimateResetPending()
{
  RAIL_POOL_ESTIMATE_FREIGHT.pending = [];
  RAIL_POOL_ESTIMATE_FREIGHT.at = {};
  RAIL_POOL_ESTIMATE_PENDING = [];
  RAIL_POOL_ESTIMATE_PENDING_AT = {};
}

/* Lire les cumuls de realisation de la ligne (annees pleines, flotte de
 * construction). Sous estim_age bit 2, la prevision de chaque exercice
 * est normalisee avant son ajout. Ne jamais vieillir le cumul a la relecture. */
function OpexRailPoolEstimateObserve(line)
{
  if (!("estimRevPred" in line) || line.estimRevPred <= 0 || !("distance" in line)) return;
  local freight = line.kind == "freight";
  local pending = freight ? RAIL_POOL_ESTIMATE_FREIGHT.pending : RAIL_POOL_ESTIMATE_PENDING;
  local index = freight ? RAIL_POOL_ESTIMATE_FREIGHT.at : RAIL_POOL_ESTIMATE_PENDING_AT;
  local id = ("lineId" in line) ? line.lineId : -1 - pending.len();
  local o = [line.distance, line.estimRevReal.tofloat(), line.estimRevPred.tofloat(), id];
  if (freight && (RAIL_POOL_ESTIMATE_REVENUE_MASK & 64)) o[2] *= OpexRailPoolEstimateFreightPrior(line.distance);
  if (id in index) pending[index[id]] = o;
  else {
    index.rawset(id, pending.len());
    pending.append(o);
  }
}

/* Le facteur appris remplace tout le produit ESTIM_K_R.rail * profil
 * normalise. Seules les classes non activees alimentent le cumul global. */
function OpexEstimAccumulateLinePool(line, year, vehCount, currentRevenue, sums)
{
  if (!OpexRailPoolEstimateEnabled(line)) return OpexEstimAccumulateLineBeforePool(line, year, vehCount, currentRevenue, sums);
  OpexEstimAccumulateLineBeforePool(line, year, vehCount, currentRevenue, OpexEstimRevenueSums());
  OpexRailPoolEstimateObserve(line);
}

function OpexEstimPublishRevenueFactorsPool(sums, year, phase)
{
  RAIL_POOL_ESTIMATE_FREIGHT.obs = RAIL_POOL_ESTIMATE_FREIGHT.pending;
  RAIL_POOL_ESTIMATE_FREIGHT.memo = {};
  RAIL_POOL_ESTIMATE_OBS = RAIL_POOL_ESTIMATE_PENDING;
  OpexRailPoolEstimateResetPending();
  RAIL_POOL_ESTIMATE_MEMO = {};
  if (OpexProbeText()) {
    local real = 0.0, pred = 0.0;
    foreach (o in RAIL_POOL_ESTIMATE_OBS) { real += o[1]; pred += o[2]; }
    OpexDiagLog("REV_KR phase=" + phase + " year=" + year + " lines=" + RAIL_POOL_ESTIMATE_OBS.len()
        + " real=" + real.tointeger() + " pred=" + pred.tointeger());
  }
  if (DECISION_LOG) foreach (o in RAIL_POOL_ESTIMATE_OBS)
    OpexDecide("RAIL_ESTIM_VIVIER", "phase=kr year=" + year + " line=" + o[3] + " dist=" + o[0]
        + " real=" + o[1].tointeger() + " pred=" + o[2].tointeger() + " k=" + OpexRailPoolEstimateFactor(o[0]));
  return OpexEstimPublishRevenueFactorsBeforePool(sums, year, phase);
}

/* Rechargement : memes cumuls par ligne que le rapport annuel. */
function OpexEstimRecomputeRevenueFactorsPool(lines)
{
  OpexRailPoolEstimateResetPending();
  local others = [];
  if (lines != null) foreach (line in lines) {
    if (line != null && OpexRailPoolEstimateEnabled(line)) OpexRailPoolEstimateObserve(line);
    else others.append(line);
  }
  OpexEstimRecomputeRevenueFactorsPrePool(others);
}

/* ------------------------------------------------------------------ bit 8 */

/* OpexPrepareRailRoute recalcule le capital selon les quais, puis A* et
 * OpexApplyRailActualCapital le remplacent encore. Conserver le premier
 * devis papier, comme RAIL_ATTEMPT.pre, y compris sans journal et pour les
 * traces prepares en avance. Une reprise ne doit pas ecraser ce devis. */
function OpexPrepareRailRoutePool(catalog, budget, candidate, alternativeRatio, hardCap = null)
{
  if (!("preCapital" in candidate) && !(("capitalIsActual" in candidate) && candidate.capitalIsActual))
    candidate.preCapital <- candidate.capital;
  if (hardCap == null) return OpexPrepareRailRouteBeforePool(catalog, budget, candidate, alternativeRatio);
  return OpexPrepareRailRouteBeforePool(catalog, budget, candidate, alternativeRatio, hardCap);
}

function OpexRailPoolEstimateCapitalObserve(line)
{
  if (line == null || !("estimCostPaid" in line) || line.estimCostPaid <= 0
      || !("estimCostQuote" in line) || line.estimCostQuote <= 0
      || !("distance" in line) || line.distance <= 0 || !("mode" in line) || line.mode != "rail"
      || !("kind" in line) || !(line.kind in RAIL_POOL_ESTIMATE_CAPITAL)) return;
  local group = RAIL_POOL_ESTIMATE_CAPITAL[line.kind];
  group.obs.append([line.distance, line.estimCostPaid.tofloat(), line.estimCostQuote.tofloat()]);
  group.memo.clear();
}

/* _arbitrageRecordAttempt enregistre la tentative dans les deux parcours, immediat
 * et reprenable. Renseigner la ligne avant les commandes differees de l'arbitrage air-rail.
 * result.actualCost est le cumul AIAccounting du builder (voies, gares et
 * materiel initial, hors arrets joints ulterieurs), aussi publie en RAIL_BUILD.
 * _bumpLayerRevision a pu projeter la ligne avant l'ajout des deux entiers. */
function OpexArbitrageRecordAttemptPool(candidate, result, posPacked, year, railPlan = null)
{
  local built = this._arbitrageRecordAttemptBeforePool(candidate, result, posPacked, year, railPlan);
  if (built && ("preCapital" in candidate) && candidate.preCapital > 0
      && ("actualCost" in result) && result.actualCost > 0) {
    local line = this._lines.top();
    line.estimCostQuote <- candidate.preCapital.tointeger();
    line.estimCostPaid <- result.actualCost.tointeger();
    OpexDropFleetProjection(this, line);
    OpexRailPoolEstimateCapitalObserve(line);
  }
  return built;
}

/* Une observation par ligne en service. Une projection prise avant la
 * publication du devis ne contribue pas. Apres retrait ou rechargement, repartir du
 * meme ensemble de lignes vivantes et du meme ordre de sommation. */
function OpexRailPoolEstimateCapitalRebuild(lines)
{
  ::RAIL_POOL_ESTIMATE_CAPITAL <- { pax = { obs = [], memo = {} }, freight = { obs = [], memo = {} } };
  if (lines != null) foreach (line in lines) OpexRailPoolEstimateCapitalObserve(line);
}

function OpexOpcodeScrapLinesPool(year)
{
  local count = this._lines.len();
  this._opcodeScrapLinesBeforePool(year);
  if (count != this._lines.len()) OpexRailPoolEstimateCapitalRebuild(this._lines);
}

function OpexEstimRecomputeRevenueFactorsCapital(lines)
{
  OpexRailPoolEstimateCapitalRebuild(lines);
  return OpexEstimRecomputeFactorsPreCapital(lines);
}

/* Utiliser la droite de OpexEstimRailScoreCapital entre 15 et 250 tuiles.
 * La distance reste non bornee pour le choix de la bande. */
function OpexRailPoolEstimateCapitalPrior(distance)
{
  if (distance < 15) distance = 15;
  if (distance > 250) distance = 250;
  return ESTIM_RAIL_KC_A + ESTIM_RAIL_KC_B * distance;
}

function OpexEstimRailScoreCapitalPool(project, decisionFinanceCapital)
{
  if (project == null || !("mode" in project) || project.mode != "rail"
      || !("distance" in project) || project.distance <= 0
      || !("capital" in project) || project.capital <= 0
      || (("capitalIsActual" in project) && project.capitalIsActual)
      || (("payload" in project) && project.payload != null
          && ("capitalIsActual" in project.payload) && project.payload.capitalIsActual))
    return decisionFinanceCapital;
  if (!("kind" in project) || !(project.kind in RAIL_POOL_ESTIMATE_CAPITAL))
    return OpexEstimRailScoreCapitalBeforePool(project, decisionFinanceCapital);
  local group = RAIL_POOL_ESTIMATE_CAPITAL[project.kind], d = project.distance;
  if (!(d in group.memo))
    group.memo.rawset(d, OpexRailPoolEstimateBandFactor(d, group.obs, OpexRailPoolEstimateCapitalPrior(d)));
  /* Comme dans OpexEstimRailScoreCapital, arrondir a la livre et laisser
   * hors du multiplicateur le supplement de financement (immobilise). */
  local extra = decisionFinanceCapital - project.capital;
  return (project.capital.tofloat() * group.memo[d] + 0.5).tointeger() + (extra > 0 ? extra : 0);
}

/* ------------------------------------------------------------------ bit 2 */

RAIL_POOL_ESTIMATE_OPEN <- {};                            // tuile de ville -> gain net en %, balayage en cours
RAIL_POOL_ESTIMATE_AIR_MONTH <- { ym = -1, towns = {} };  // memo du mois : tuile -> gain net en %, 0 = fermee

/* Une ville aerienne est rouverte au rail si une gare a son centre ajoute
 * du volume net a la compagnie selon le partage de MoveGoodsToStation
 * (maisons libres ou deja couvertes par nos gares avec une note inferieure a la
 * note rail prevue). L'aeroport doit deja avoir une note voyageurs : sans
 * elle, le calcul du captage traiterait ses maisons comme libres. Sinon la ville reste
 * fermee au rail, qui n'y prendrait que ce que nos avions et
 * leurs bus transportent deja. Lu une fois par ville et par mois, la cadence
 * a laquelle le cache de couverture de nos gares est relu (CATCHMENT_COVER_STATE.ownMonth). */
function OpexRailPoolEstimateAirGain(tile, line)
{
  local station = OpexLineStationId(line, line.originA == tile ? "A" : "B");
  local cargo = ("cargo" in line) ? line.cargo : -1;
  local rated = AICargo.IsValidCargo(cargo) && AIStation.IsValidStation(station)
      && AIStation.HasCargoRating(station, cargo);
  local gain = rated ? OpexCatchmentEndPct(tile, cargo, AIStation.GetCoverageRadius(AIStation.STATION_TRAIN)) : 0;
  RAIL_POOL_ESTIMATE_AIR_MONTH.towns.rawset(tile, gain);
  if (DECISION_LOG) {
    local town = AITile.GetClosestTown(tile);
    OpexDecide("RAIL_ESTIM_VIVIER", "phase=air_town tile=" + tile + " town=" + town + " station=" + station
        + " rated=" + (rated ? 1 : 0) + " production=" + (rated ? AITown.GetLastMonthProduction(town, cargo) : -1)
        + " supplied=" + (rated ? AITown.GetLastMonthSupplied(town, cargo) : -1) + " gain_pct=" + gain);
  }
  return gain;
}

/* L'arbitrage air-rail examine les tuiles des villes de nos lignes aeriennes en
 * service. Rend toutes les villes (tuile -> gain net, 0 = fermee) et leur
 * partage en fermees et rouvertes. */
function OpexRailPoolEstimateAirTowns(lines, needed = null)
{
  local split = { all = {}, closed = {}, open = {} };
  if (!(RAIL_PAX_ARBITRAGE_MASK & 1)) return split;
  local now = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1;
  if (RAIL_POOL_ESTIMATE_AIR_MONTH.ym != ym) {
    RAIL_POOL_ESTIMATE_AIR_MONTH.ym = ym;
    RAIL_POOL_ESTIMATE_AIR_MONTH.towns = {};
  }
  local known = RAIL_POOL_ESTIMATE_AIR_MONTH.towns, all = split.all;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || (("scrapping" in line) && line.scrapping)) continue;
    local tile = line.originA;
    if ((needed == null || (tile in needed)) && !(tile in all)) {
      local gain = (tile in known) ? known[tile] : OpexRailPoolEstimateAirGain(tile, line);
      all.rawset(tile, gain);
      if (gain > 0) split.open.rawset(tile, gain);
      else split.closed.rawset(tile, true);
    }
    tile = line.originB;
    if ((needed == null || (tile in needed)) && !(tile in all)) {
      local gain = (tile in known) ? known[tile] : OpexRailPoolEstimateAirGain(tile, line);
      all.rawset(tile, gain);
      if (gain > 0) split.open.rawset(tile, gain);
      else split.closed.rawset(tile, true);
    }
  }
  return split;
}

/* Le modele de captage multiplie la demande de la paire par la moyenne simple des gains
 * nets des deux extremites : exact pour deux villes de meme production,
 * mais une ville aerienne est la grande ville de la paire et sa part deja
 * captee serait creditee au rail. Pour une paire touchant une ville
 * rouverte, chaque extremite pese sa production (AITown, mois precedent) :
 * la demande creditee est le volume net de la compagnie, extremite par
 * extremite. Sans gain net a l'extremite rouverte, pas de candidat. */
function OpexRailPoolEstimateNet(src, dst, cargo, monthly, open, ga, gb)
{
  if (((src in open) && ga <= 0) || ((dst in open) && gb <= 0)) return 0;
  local pa = AITown.GetLastMonthProduction(AITile.GetClosestTown(src), cargo);
  local pb = AITown.GetLastMonthProduction(AITile.GetClosestTown(dst), cargo);
  if (pa < 0) pa = 0;
  if (pb < 0) pb = 0;
  local pct = pa + pb > 0 ? (pa * ga + pb * gb) / (pa + pb) : (ga + gb) / 2;
  return pct >= 100 ? monthly : (monthly * pct) / 100;
}

/* Remplace OpexCatchmentScaleDemand pour tenir compte des villes rouvertes. */
function OpexCatchmentScaleDemandPool(src, dst, cargo, monthly)
{
  local open = RAIL_POOL_ESTIMATE_OPEN;
  if (!(src in open) && !(dst in open)) return OpexCatchmentScaleDemandBeforePool(src, dst, cargo, monthly);
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  return OpexRailPoolEstimateNet(src, dst, cargo, monthly, open,
      OpexCatchmentEndPct(src, cargo, radius), OpexCatchmentEndPct(dst, cargo, radius));
}

function OpexRailPoolEstimateScaleOpen(box, context, src, dst, cargo, monthly, open)
{
  local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local a = { value = null }, b = { value = null };
  local child = OpexAsyncCatchmentEndPct(a, context, src, cargo, radius);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  child = OpexAsyncCatchmentEndPct(b, context, dst, cargo, radius);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  box.value = OpexRailPoolEstimateNet(src, dst, cargo, monthly, open, a.value, b.value);
}

/* Remplace OpexAsyncCatchmentScaleDemand et rend le generateur d'origine pour
 * une paire sans ville rouverte, sans couche supplementaire. */
function OpexAsyncCatchmentScaleDemandPool(box, context, src, dst, cargo, monthly)
{
  local open = RAIL_POOL_ESTIMATE_OPEN;
  if (!(src in open) && !(dst in open)) return OpexAsyncCatchmentScaleDemandBeforePool(box, context, src, dst, cargo, monthly);
  return OpexRailPoolEstimateScaleOpen(box, context, src, dst, cargo, monthly, open);
}

/* Remplace OpexHubAirTowns : seules les villes fermees excluent la paire. */
function OpexHubAirTownsPool(lines)
{
  local split = OpexRailPoolEstimateAirTowns(lines);
  RAIL_POOL_ESTIMATE_OPEN = split.open;
  return split.closed;
}

/* Only the estimator installs this merge, before air-rail arbitration binds it. */
function OpexArbitrageMergeStockPool(alternatives, stock)
{
  if (alternatives == null) return null;
  local needed = {};
  foreach (p in alternatives) {
    if (p == null || p.mode != "rail" || p.kind != "pax") continue;
    needed.rawset(p.src, true);
    needed.rawset(p.dst, true);
  }
  if (stock != null) foreach (key, entry in stock) {
    if (entry == null || !("project" in entry) || entry.project == null
        || entry.project.kind != "pax") continue;
    needed.rawset(entry.project.src, true);
    needed.rawset(entry.project.dst, true);
  }
  if (needed.len() == 0) return OpexArbitrageDirectMerge(alternatives, stock);
  local towns = OpexRailPoolEstimateAirTowns(this._lines, needed).all;
  if (towns.len() == 0) return OpexArbitrageDirectMerge(alternatives, stock);
  if (stock != null) foreach (key, entry in clone stock) {
    if (entry != null && ("project" in entry) && entry.project != null
        && entry.project.kind == "pax" && OpexArbitrageTouchesAirTownPool(entry.project, towns))
      delete stock[key];
  }
  for (local i = alternatives.len() - 1; i >= 0; i--) {
    local p = alternatives[i];
    if (p != null && p.mode == "rail" && p.kind == "pax" && OpexArbitrageTouchesAirTownPool(p, towns))
      alternatives.remove(i);
  }
  return OpexArbitrageDirectMerge(alternatives, stock);
}

/* OpexArbitrageAirTowns associe a chaque tuile son gain net, nul pour une ville fermee. */
function OpexArbitrageAirTownsPool(lines)
{
  return OpexRailPoolEstimateAirTowns(lines).all;
}

/* Remplace OpexArbitrageTouchesAirTown. Une paire vers une ville rouverte n'est admise
 * que si son candidat a ete chiffre sur le volume net de cette ville : un
 * candidat anterieur a l'aeroport est perime. */
function OpexArbitrageTouchesAirTownPool(p, towns)
{
  local c = ("payload" in p) && p.payload != null ? p.payload : p;
  return ((p.src in towns) && (towns[p.src] <= 0 || !("revAirA" in c)))
      || ((p.dst in towns) && (towns[p.dst] <= 0 || !("revAirB" in c)));
}

function OpexRailPoolEstimateTag(out, first, open)
{
  for (local i = first; i < out.len(); i++) {
    local c = out[i];
    if (c == null || !("kind" in c) || c.kind != "pax") continue;
    local a = c.src in open, b = c.dst in open;
    if (!a && !b) continue;
    if (a) c.revAirA <- open[c.src];
    if (b) c.revAirB <- open[c.dst];
    if (DECISION_LOG) OpexDecide("RAIL_ESTIM_VIVIER", "phase=air_emit src=" + c.src + " dst=" + c.dst
        + " gain_a=" + (a ? open[c.src] : -1) + " gain_b=" + (b ? open[c.dst] : -1)
        + " monthly=" + c.monthly + " dist=" + c.distance);
  }
}

/* Sonde, sous journal de decision seulement (sans lui, ni substitution ni
 * cout) : motif du rejet d'une paire touchant une ville rouverte, lu sur le
 * compteur de rejet qui a avance, une ligne par paire et par motif. */
RAIL_POOL_ESTIMATE_DIAG <- null;       // null = sonde non installee ; sinon "src|dst" -> dernier motif journalise
RAIL_POOL_ESTIMATE_DIAG_WHY <- ["noMonthly", "distanceShort", "distanceLong", "unsitable", "economicsUnavailable",
                 "profitNonPositive", "ratioTooLow"];

function OpexRailPoolEstimateDiagCounts(stats)
{
  local counts = [];
  foreach (name in RAIL_POOL_ESTIMATE_DIAG_WHY) counts.append((name in stats) ? stats[name] : 0);
  return counts;
}

function OpexRailPoolEstimateDiagNote(src, dst, monthly, open, before, stats, catalog = null, cargo = -1, secondary = null)
{
  local why = "other";
  foreach (i, name in RAIL_POOL_ESTIMATE_DIAG_WHY) {
    if ((name in stats) && stats[name] > before[i]) { why = name; break; }
  }
  local key = src + "|" + dst;
  if ((key in RAIL_POOL_ESTIMATE_DIAG) && RAIL_POOL_ESTIMATE_DIAG[key] == why) return;
  RAIL_POOL_ESTIMATE_DIAG.rawset(key, why);
  OpexDecide("RAIL_ESTIM_VIVIER", "phase=air_pair src=" + src + " dst=" + dst
      + " gain_a=" + ((src in open) ? open[src] : -1) + " gain_b=" + ((dst in open) ? open[dst] : -1)
      + " monthly=" + monthly + " dist=" + AIMap.DistanceManhattan(src, dst) + " reason=" + why
      + OpexRailPoolEstimateDiagEconomics(catalog, cargo, src, dst, monthly, secondary));
}

/* Sonde seulement : demande nette de la paire rejetee et son economie au
 * quai voulu, recalculees comme OpexMakeCandidate les calcule. La demande
 * passe par OpexRevScale, la fonction que le bit 2 a mise en place : la
 * correction de captage garde son seul site d'appel dans candidates.nut. */
function OpexRailPoolEstimateDiagEconomics(catalog, cargo, src, dst, monthly, secondary)
{
  if (catalog == null || !AICargo.IsValidCargo(cargo)) return "";
  local net = OpexCatchmentScaleDemandPool(src, dst, cargo, monthly);
  local text = " net=" + net;
  if (net <= 0) return text;
  local second = null;
  if (secondary != null && ("cargo" in secondary) && ("monthly" in secondary))
    second = { cargo = secondary.cargo,
               monthly = OpexCatchmentScaleDemandPool(src, dst, secondary.cargo, secondary.monthly) };
  local e = OpexLineEconomics(catalog, cargo, AIMap.DistanceManhattan(src, dst), net, "pax", 0,
      null, null, null, null, null, second);
  if (e == null) return text + " econ=0";
  return text + " econ=1 revenue=" + e.revenueAnnual + " profit=" + e.profitAnnual
      + " capital=" + e.capital + " roi=" + e.roi + " trains=" + e.trains + " wagons=" + e.wagons;
}

function OpexRailPoolEstimateDiagMake(catalog, kind, cargo, src, dst, monthly, served, stats, isTransformer = false,
                         profile = null, cruise = null, secondary = null, longGood = false)
{
  local open = RAIL_POOL_ESTIMATE_OPEN;
  if (kind != "pax" || !((src in open) || (dst in open)))
    return OpexRailPoolEstimateDirectMake(catalog, kind, cargo, src, dst, monthly, served, stats, isTransformer,
        profile, cruise, secondary, longGood);
  local before = OpexRailPoolEstimateDiagCounts(stats);
  local c = OpexRailPoolEstimateDirectMake(catalog, kind, cargo, src, dst, monthly, served, stats, isTransformer,
      profile, cruise, secondary, longGood);
  if (c == null) OpexRailPoolEstimateDiagNote(src, dst, monthly, open, before, stats, catalog, cargo, secondary);
  return c;
}

function OpexRailPoolEstimateDiagWatch(box, cache, context, catalog, kind, cargo, src, dst, monthly, served, stats,
                          isTransformer, profile, cruise, secondary, longGood, open)
{
  local before = OpexRailPoolEstimateDiagCounts(stats);
  local child = OpexRailPoolEstimateDirectSliced(box, cache, context, catalog, kind, cargo, src, dst, monthly, served,
      stats, isTransformer, profile, cruise, secondary, longGood);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  if (box.value == null) OpexRailPoolEstimateDiagNote(src, dst, monthly, open, before, stats, catalog, cargo, secondary);
}

function OpexRailPoolEstimateDiagSliced(box, cache, context, catalog, kind, cargo, src, dst, monthly, served, stats,
                           isTransformer = false, profile = null, cruise = null, secondary = null,
                           longGood = false)
{
  local open = RAIL_POOL_ESTIMATE_OPEN;
  if (!(src in open) && !(dst in open))
    return OpexRailPoolEstimateDirectSliced(box, cache, context, catalog, kind, cargo, src, dst, monthly, served,
        stats, isTransformer, profile, cruise, secondary, longGood);
  return OpexRailPoolEstimateDiagWatch(box, cache, context, catalog, kind, cargo, src, dst, monthly, served,
      stats, isTransformer, profile, cruise, secondary, longGood, open);
}

/* Au premier balayage : DECISION_LOG n'est connu qu'apres OpexLoadSettings,
 * donc apres OpexRevInstall. */
function OpexRailPoolEstimateDiagInstall()
{
  RAIL_POOL_ESTIMATE_DIAG = {};
  ::OpexRailPoolEstimateDirectMake <- OpexMakeCandidate;
  ::OpexRailPoolEstimateDirectSliced <- OpexAsyncMakeRailPaxCandidate;
  ::OpexMakeCandidate = OpexRailPoolEstimateDiagMake;
  ::OpexAsyncMakeRailPaxCandidate = OpexRailPoolEstimateDiagSliced;
}

function OpexPaxCandidatesPool(catalog, lines, out, stats, abandoned = null, profile = null, cp = null,
                    cruise = null, band = PAX_BAND_ALL, target = null, id = -1)
{
  if (DECISION_LOG && RAIL_POOL_ESTIMATE_DIAG == null) OpexRailPoolEstimateDiagInstall();
  local first = out.len();
  RAIL_POOL_ESTIMATE_OPEN = {};
  OpexPaxCandidatesBeforePool(catalog, lines, out, stats, abandoned, profile, cp, cruise, band, target, id);
  OpexRailPoolEstimateTag(out, first, RAIL_POOL_ESTIMATE_OPEN);
}

/* Le balayage par tranches lit REV_OPEN a chaque reprise : lui rendre
 * l'instantane de SON premier pas, qu'un autre balayage ou une verification
 * de construction a pu remplacer entre deux tranches. */
function OpexRailPoolEstimateDrain(scan, out, first)
{
  local open = null;
  while (scan.getstatus() != "dead") {
    RAIL_POOL_ESTIMATE_OPEN = open != null ? open : {};
    resume scan;
    if (open == null) open = RAIL_POOL_ESTIMATE_OPEN;
    if (scan.getstatus() != "dead") yield null;
  }
  if (open != null) OpexRailPoolEstimateTag(out, first, open);
}

/* Le balayage du rail avance par bandes. Seules ses bandes voyageurs
 * passent par OpexHubScan et ont un instantane de villes a conserver. */
function OpexAsyncScanRailBandPool(s, unit, out, stats)
{
  if (unit.kind != "pax") return OpexAsyncScanRailBandBeforePool(s, unit, out, stats);
  if (DECISION_LOG && RAIL_POOL_ESTIMATE_DIAG == null) OpexRailPoolEstimateDiagInstall();
  return OpexRailPoolEstimateDrain(OpexAsyncScanRailBandBeforePool(s, unit, out, stats), out, out.len());
}

/* ------------------------------------------------------------------ bit 4 */

/* Tuiles productrices du cargo dans le captage reel de la gare : quai rail
 * puis arrets de bus joints, chaque tuile de gare avec le rayon de son type
 * (union de carres, comme Station::RecomputeCatchment). Rend [quai seul,
 * gare entiere]. AITile.GetCargoProduction compte une tuile par maison
 * peuplee, l'unite d'AITown.GetHouseCount. */
function OpexRailPoolEstimateSiteCover(station, cargo)
{
  local seen = {};
  local counts = [0, 0];
  local total = 0;
  local maxX = AIMap.GetMapSizeX() - 2, maxY = AIMap.GetMapSizeY() - 2;
  foreach (rank, type in [AIStation.STATION_TRAIN, AIStation.STATION_BUS_STOP]) {
    if (AIStation.HasStationType(station, type)) {
      local r = AIStation.GetCoverageRadius(type);
      foreach (tile, tv in AITileList_StationType(station, type)) {
        local cx = AIMap.GetTileX(tile), cy = AIMap.GetTileY(tile);
        for (local x = cx - r; x <= cx + r; x++) {
          if (x < 1 || x > maxX) continue;
          for (local y = cy - r; y <= cy + r; y++) {
            if (y < 1 || y > maxY) continue;
            local t = AIMap.GetTileIndex(x, y);
            if (t in seen) continue;
            seen.rawset(t, true);
            if (AITile.GetCargoProduction(t, cargo, 1, 1, 0) > 0) total++;
          }
        }
      }
    }
    counts[rank] = total;
  }
  return counts;
}

/* Part de la ville que le modele credite a une ligne voyageurs
 * (candidates.nut, generation des paires). */
function OpexRailPoolEstimateCreditedPct()
{
  return RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
}

/* Bout faible : la gare couvre moins de maisons que la part creditee. */
function OpexRailPoolEstimateWeakEnd(cover, houses)
{
  return houses > 0 && cover * 100 < OpexRailPoolEstimateCreditedPct() * houses;
}

/* La mairie refuse toute gare quand la note brute de la compagnie est au
 * plus RATING_VERYPOOR (station_cmd.cpp, CheckIfAuthorityAllowsNewStation ;
 * town.h : -200) : les echelons APPALLING et VERY_POOR de l'API
 * (script_town.cpp). Une ville sans note (NONE) ne refuse pas. */
function OpexRailPoolEstimateAuthorityRefuses(town)
{
  local rating = AITown.GetRating(town, AICompany.COMPANY_SELF);
  return rating == AITown.TOWN_RATING_APPALLING || rating == AITown.TOWN_RATING_VERY_POOR;
}

/* Arbres par appel, selon le nombre utilise en recours par OpexRailBuildJoinedBusStops
 * (builder_rail.nut), repris tel quel. */
RAIL_POOL_ESTIMATE_TREES <- 40;

/* Recours du constructeur : replanter jusqu'a ce que la mairie accepte.
 * Borne par la regle du jeu : un arbre rend RATING_TREE_UP_STEP = 7
 * (tree_cmd.cpp), la note part au pire de RATING_MINIMUM = -1000 et le refus
 * cesse au-dessus de -200, soit (1000 - 200) / 7 arbres au plus. Rend le
 * nombre d'appels. */
function OpexRailPoolEstimateRestoreRating(town)
{
  local calls = 0;
  local most = (1000 - 200) / 7 / RAIL_POOL_ESTIMATE_TREES + 1;
  while (calls < most && OpexRailPoolEstimateAuthorityRefuses(town)) {
    OpexBoostTownRating(town, 800, RAIL_POOL_ESTIMATE_TREES);
    calls++;
  }
  return calls;
}

/* Apres la pose des arrets joints d'un bout (meme signature que
 * OpexRailBuildJoinedBusStops), mesurer le captage reel. Sous le bit 4, un
 * bout faible que la mairie refuse retrouve sa note, puis les arrets
 * manquants sont reposes par le constructeur d'origine. Sous journal de
 * decision, une ligne par bout, avec ou sans bit 4. */
function OpexArbitrageDirectJoinedStopsPool(platform, station, town, cargo, limit)
{
  local built = OpexArbitrageDirectJoinedStopsBeforePool(platform, station, town, cargo, limit);
  /* Sans journal ni bit 4, rien n'est lu : la mesure du site ne coute rien aux masques 1 a 3. */
  if (!DECISION_LOG && (RAIL_ESTIM_VIVIER & 4) == 0) return built;
  if (platform == null || !("anchor" in platform)) return built;
  if (!AIStation.IsValidStation(station)) station = AIStation.GetStationID(platform.anchor);
  if (!AIStation.IsValidStation(station) || !AITown.IsValidTown(town)) return built;
  local refused = OpexRailPoolEstimateAuthorityRefuses(town);
  /* Sans journal, le captage n'est mesure que la ou le bit 4 peut agir. */
  if (!DECISION_LOG && !(refused && built < limit)) return built;
  local cover = OpexRailPoolEstimateSiteCover(station, cargo);
  local houses = AITown.GetHouseCount(town);
  local weak = OpexRailPoolEstimateWeakEnd(cover[1], houses);
  local first = cover[1];
  local boosts = 0;
  local again = 0;
  if (weak && refused && built < limit && (RAIL_ESTIM_VIVIER & 4) != 0) {
    boosts = OpexRailPoolEstimateRestoreRating(town);
    if (!OpexRailPoolEstimateAuthorityRefuses(town)) {
      again = OpexArbitrageDirectJoinedStopsBeforePool(platform, station, town, cargo, limit - built);
      if (again > 0) {
        built += again;
        cover = OpexRailPoolEstimateSiteCover(station, cargo);
        weak = OpexRailPoolEstimateWeakEnd(cover[1], houses);
      }
    }
  }
  if (DECISION_LOG) OpexDecide("RAIL_ESTIM_VIVIER", "phase=site station=" + station + " town=" + town
      + " town_tile=" + AITown.GetLocation(town) + " anchor=" + platform.anchor
      + " cover=" + cover[1] + " platform=" + cover[0] + " houses=" + houses
      + " credited_pct=" + OpexRailPoolEstimateCreditedPct()
      + " joined=" + (AIStation.HasStationType(station, AIStation.STATION_BUS_STOP) ? 1 : 0)
      + " production=" + AITown.GetLastMonthProduction(town, cargo)
      + " weak=" + (weak ? 1 : 0) + " refused=" + (refused ? 1 : 0) + " first_cover=" + first
      + " boosts=" + boosts + " retried=" + again);
  return built;
}

/* ------------------------------------------------------------ installation */

/* Ordre d'installation. OpexLoadRailEstimVivier est appele dans main.nut
 * apres air_rail_arbitrage.nut (dont le module enveloppe les aides et le constructeur
 * d'arrets joints) et APRES le chargeur de la note de gare prevue du rail
 * dans main.nut. Ce module enchaine toujours sur les fonctions
 * OpexCatchmentScaleDemand et OpexAsyncCatchmentScaleDemand en place au moment de
 * son installation : le bit 2 garde leur calcul pour une paire sans ville
 * rouverte, et chiffre une paire touchant une ville rouverte sur son volume
 * net selon la note prevue de la gare. L'ancien bit 8 de la note de gare, qui les
 * remplacait sans enchainer, est retire depuis le 20/12.
 *
 * Le bit 2 reutilise les deux entrees de rail_pax_hub : OpexPaxCandidates
 * (y compris les paires par tranches) et OpexAsyncScanRailBand. Comme dans l'arbitrage air-rail, le
 * producteur commun OpexHubScan appelle ses aides par leur nom global.
 *
 * Charge apres air_estim_ligne : OpexAelPublishRevenueFactors appelle sa base
 * deux fois (autres modes, puis air) et OpexRevPublish vide sa file a chaque
 * appel ; c'est donc ce module qui doit envelopper l'estimateur air. */
function OpexRailPoolEstimateInstall(mask)
{
  RAIL_POOL_ESTIMATE_REVENUE_MASK = mask & (1 | 32);
  if (RAIL_POOL_ESTIMATE_REVENUE_MASK & 32) RAIL_POOL_ESTIMATE_REVENUE_MASK = mask & (1 | 32 | 64);
  if (RAIL_POOL_ESTIMATE_REVENUE_MASK) {
    ::OpexEstimProfitBeforePool <- OpexEstimProfit;
    ::OpexEstimAttachProjectComponentsPrePool <- OpexEstimAttachProjectComponents;
    ::OpexEstimAccumulateLineBeforePool <- OpexEstimAccumulateLine;
    ::OpexEstimPublishRevenueFactorsBeforePool <- OpexEstimPublishRevenueFactors;
    ::OpexEstimRecomputeRevenueFactorsPrePool <- OpexEstimRecomputeRevenueFactors;
    ::OpexEstimProfit = OpexCalibratedProfitPool;
    /* projects_models lie le classement avant les chargeurs. */
    ::OpexCalibratedProfit = OpexCalibratedProfitPool;
    ::OpexEstimAttachProjectComponents = OpexEstimAttachProjectComponentsPool;
    ::OpexEstimAccumulateLine = OpexEstimAccumulateLinePool;
    ::OpexEstimPublishRevenueFactors = OpexEstimPublishRevenueFactorsPool;
    ::OpexEstimRecomputeRevenueFactors = OpexEstimRecomputeRevenueFactorsPool;
  }
  if (mask & 2) {
    ::OpexCatchmentScaleDemandBeforePool <- OpexCatchmentScaleDemand;
    ::OpexAsyncCatchmentScaleDemandBeforePool <- OpexAsyncCatchmentScaleDemand;
    ::OpexPaxCandidatesBeforePool <- OpexPaxCandidates;
    ::OpexAsyncScanRailBandBeforePool <- OpexAsyncScanRailBand;
    ::OpexCatchmentScaleDemand = OpexCatchmentScaleDemandPool;
    ::OpexAsyncCatchmentScaleDemand = OpexAsyncCatchmentScaleDemandPool;
    ::OpexHubAirTowns = OpexHubAirTownsPool;
    ::OpexPaxCandidates = OpexPaxCandidatesPool;
    ::OpexAsyncScanRailBand = OpexAsyncScanRailBandPool;
    /* air_rail_arbitrage.nut est toujours charge. Ses deux aides
     * suivent le partage des villes aeriennes. Quand cet arbitrage est inactif
     * (bit 1 de RAIL_PAX_ARBITRAGE_MASK a zero), OpexArbitrageAirTownsPool ne rend aucune ville. */
    if (mask & 16) ::OpexArbitrageMergeStock = OpexArbitrageMergeStockPool;
    ::OpexArbitrageAirTowns = OpexArbitrageAirTownsPool;
    ::OpexArbitrageTouchesAirTown = OpexArbitrageTouchesAirTownPool;
  }
  if (mask & 8) {
    OpexRailPoolEstimateCapitalRebuild(null);
    ::OpexEstimRailScoreCapitalBeforePool <- OpexEstimRailScoreCapital;
    ::OpexPrepareRailRouteBeforePool <- OpexPrepareRailRoute;
    ::OpexEstimRecomputeFactorsPreCapital <- OpexEstimRecomputeRevenueFactors;
    ::OpexEstimRailScoreCapital = OpexEstimRailScoreCapitalPool;
    ::OpexPrepareRailRoute = OpexPrepareRailRoutePool;
    ::OpexEstimRecomputeRevenueFactors = OpexEstimRecomputeRevenueFactorsCapital;
    OpexAI._arbitrageRecordAttemptBeforePool <- OpexAI._arbitrageRecordAttempt;
    OpexAI._arbitrageRecordAttempt <- OpexArbitrageRecordAttemptPool;
    OpexAI._opcodeScrapLinesBeforePool <- OpexAI._opcodeScrapLines;
    OpexAI._opcodeScrapLines <- OpexOpcodeScrapLinesPool;
  }
  /* L'arbitrage entre avion et train differe la pose des arrets joints et garde le
   * constructeur d'origine dans OpexArbitrageDirectJoinedStops. C'est ce maillon
   * qu'il faut envelopper, apres la pose reelle. Sonde de site sous tout
   * masque non nul (une ligne de journal par bout), action sous le bit 4. */
  ::OpexArbitrageDirectJoinedStopsBeforePool <- OpexArbitrageDirectJoinedStops;
  ::OpexArbitrageDirectJoinedStops = OpexArbitrageDirectJoinedStopsPool;
}
