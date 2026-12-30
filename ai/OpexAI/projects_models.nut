// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Extrait de projects.nut : cles, facteurs de realisation par mode et par type de liaison aerienne, calibration ESTIM et scores. Requis depuis projects.nut. */

/* Cle stable d'un projet dans candidateGroups. */
function OpexProjectKeyFor(project)
{
  if (project.mode == "fleet") {
    /* un achat d'avion n'a pas d'origine-destination -- il appartient a UNE ligne. */
    local lid = (("payload" in project) && project.payload != null
                 && ("line" in project.payload) && ("lineId" in project.payload.line))
                ? project.payload.line.lineId : -1;
    return "fleet|" + lid;
  }
  if (("payload" in project) && project.payload != null
      && ("isSubsidy" in project.payload) && project.payload.isSubsidy) {
    return "subsidy|" + project.payload.subsidyId;
  }
  /* Garde de forme conservee pour le cout d'opcodes historique. La generation d'extensions
   * route a disparu, mais retirer ces tests de table deplace les frontieres de suspension NoAI
   * et peut changer le deroulement de la partie a graine identique. */
  if (("payload" in project) && project.payload != null
      && ("isRoadExtension" in project.payload) && project.payload.isRoadExtension) {
    return "road_extension|" + project.payload.targetLineId + "|"
           + project.payload.extensionTown;
  }
  return OpexProjectPairKey(project.kind, project.cargo, project.src, project.dst);
}

function OpexProjectPairKey(kind, cargo, src, dst)
{
  if (kind == "pax" && src > dst) {
    local swap = src;
    src = dst;
    dst = swap;
  }
  return kind + "|" + cargo + "|" + src + "|" + dst;
}

/* facteurs par mode recalcules depuis les cumuls par ligne (sauvegardes avec les lignes).
 * Meme formule que le rapport annuel (task_report.nut) : pseudo-ligne a 1. Appele au chargement
 * pour ne pas repartir de k = 1 jusqu'au rapport suivant. */
function OpexRealizationRecomputeAll(lines)
{
  local sums = { rail = [0.0, 0], road = [0.0, 0], air = [0.0, 0], water = [0.0, 0] };
  if (lines != null) {
    foreach (line in lines) {
      if (line == null || !("mode" in line) || !(line.mode in sums)) continue;
      if (!("cumulativePredictedProfit" in line) || !("cumulativeRealizedProfit" in line) || line.cumulativePredictedProfit <= 0) continue;
      sums[line.mode][0] += line.cumulativeRealizedProfit.tofloat() / line.cumulativePredictedProfit.tofloat();
      sums[line.mode][1]++;
    }
  }
  foreach (m, acc in sums) {
    MODE_REALIZATION_FACTOR[m] = (acc[0] + 1.0) / (acc[1] + 1).tofloat();
    OpexLogBottleneckProbe("phase=c70_reload mode=" + m + " lines=" + acc[1] + " k=" + MODE_REALIZATION_FACTOR[m]);
  }
}

/* Le modele emploie le meme facteur de recette AIR pour toutes les liaisons. */
function OpexAirRealizationArmFactor(plan)
{
  return ESTIM_K_R.air;
}

function OpexAirInitRealizationSums()
{
  return { newpair = [0, 0], hubsite = [0, 0], hubhub = [0, 0] };
}

function OpexAirApplyRealizationSums(sums, year, phase)
{
  OPEX_AIR_DIRECT_REAL_ACTIVE = false;
  foreach (arm, acc in sums) {
    local n = acc[1];
    local factor = 1.0;
    if (n >= OPEX_AIR_REALIZATION_MIN_LINES) {
      factor = (acc[0].tofloat() + 1000.0) / ((n + 1).tofloat() * 1000.0);
    }
    local oldFactor = OPEX_AIR_REALIZATION_FACTOR[arm];
    OPEX_AIR_REALIZATION_FACTOR[arm] = factor;
    local directChanged = false;
    if ((arm == "hubsite" || arm == "hubhub")) {
      local direct = n > 0 ? acc[0].tofloat() / (n.tofloat() * 1000.0) : 1.0;
      directChanged = OPEX_AIR_DIRECT_REAL_FACTOR[arm] != direct;
      OPEX_AIR_DIRECT_REAL_FACTOR[arm] = direct;
      if (direct != 1.0) OPEX_AIR_DIRECT_REAL_ACTIVE = true;
    }
    if ((oldFactor != factor || directChanged))
      OPEX_AIR_CAT_ARM_LEARN_REV.rawset(arm,
        (arm in OPEX_AIR_CAT_ARM_LEARN_REV ? OPEX_AIR_CAT_ARM_LEARN_REV[arm] : 0) + 1);
    if (OpexProbeText()) {
      OpexDiagLog("C121_REALIZATION phase=" + phase + " year=" + year
          + " arm=" + arm + " lines=" + n + " factor=" + factor);
    }
  }
}

function OpexAirRecomputeRealization(lines)
{
  local sums = OpexAirInitRealizationSums();
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if (lines != null) {
    foreach (line in lines) {
      if (line == null || !("mode" in line) || line.mode != "air"
          || !("airRouteKind" in line) || !(line.airRouteKind in sums)
          || !("airRevenueRatioPermille" in line) || !("airRevenueRatioYear" in line)
          || line.airRevenueRatioYear < year - 1) continue;
      sums[line.airRouteKind][0] += line.airRevenueRatioPermille;
      sums[line.airRouteKind][1]++;
    }
  }
  OpexAirApplyRealizationSums(sums, year, "reload");
}

function OpexAirProjectUsesRealization(project)
{
  if (project == null || !("mode" in project)
      || !("payload" in project) || project.payload == null) return false;
  if (project.mode == "air") {
    return ("economics" in project.payload) && project.payload.economics != null
        && ("airRealizationApplied" in project.payload.economics)
        && project.payload.economics.airRealizationApplied;
  }
  if (project.mode == "fleet" && ("line" in project.payload) && project.payload.line != null) {
    local line = project.payload.line;
    return ("extraPlaneProfit" in line) && ("extraPlaneRevenue" in line);
  }
  return false;
}

/* facteur du mode d'un projet. Un projet de flotte ajoute des avions a une ligne aerienne. */
function OpexRealizationModeFactor(project)
{
  local mode = ("mode" in project) ? project.mode : "unknown";
  if (mode == "fleet") {
    mode = "air";
  }
  return (mode in MODE_REALIZATION_FACTOR) ? MODE_REALIZATION_FACTOR[mode] : 1.0;
}

/* Repli pour les observations, la flotte et les projets sans recette. */
function OpexRealizationAdjustedProfit(project)
{
  /* la recette marginale est deja calibree (modele aerien ou estimation), la perte
   * des voisines et les couts sont decomptes ; ne pas recalibrer le profit. */
  if (project != null && ("hasModeledNetMargin" in project)
      && project.hasModeledNetMargin) return project.profitAnnual;
  if (project != null
      && ("estimMarginalModeled" in project) && project.estimMarginalModeled)
    return project.profitAnnual;
  /* une observation n'est pas une prediction a recalibrer. Le marqueur
   * vient de la branche qui a fourni profitAnnual, pas de l'etat actuel de la ligne. */
  if (project != null && ("profitIsObserved" in project) && project.profitIsObserved)
    return project.profitAnnual;
  /* Eviter une seconde calibration par mode apres une correction aerienne non neutre. */
  if (OPEX_AIR_DIRECT_REAL_ACTIVE && project != null && ("mode" in project)
      && project.mode == "air" && OpexAirProjectUsesRealization(project)
      && ("realizationFactor" in project.payload.economics)
      && project.payload.economics.realizationFactor != 1.0)
    return project.profitAnnual;
  /* Dans ce chemin de calibration, une flotte portant deja sa realisation aerienne conserve sa marge.
   * Les autres projets qui atteignent le retour final recoivent le facteur de leur mode. */
  if (project != null && ("mode" in project) && project.mode == "fleet"
      && OpexAirProjectUsesRealization(project)) return project.profitAnnual;

  return project.profitAnnual * OpexRealizationModeFactor(project);
}

/* ESTIM-1 : multiplier le profil fixe de distance par le niveau rail
 * appris (rapport de sommes retreci vers le prior 0.92). Valeur 0.92 au centre
 * de la population de calibration ; aucun apprentissage d'une pente sur quelques lignes. */
function OpexEstimRailRevenueFactor(distance)
{
  if (distance <= 0) return ESTIM_K_R.rail;
  /* Le corpus DUEL couvre 15..250 tuiles. Conserver le dernier niveau observe
   * hors de cette plage, sans extrapoler une pente a tres grande distance. */
  local calibratedDistance = distance;
  if (calibratedDistance < 15) calibratedDistance = 15;
  if (calibratedDistance > 250) calibratedDistance = 250;
  local profile = ESTIM_RAIL_KR_PROFILE_A + ESTIM_RAIL_KR_PROFILE_B * calibratedDistance;
  if (profile < 0.05) profile = 0.05;
  return ESTIM_K_R.rail * profile / 0.92; /* Le profil DUEL est centre sur 0.92 (ESTIM_RAIL_KR_PROFILE_CENTER), meme si le prior experimental change. */
}

/* ESTIM-1 : corriger le capital RAIL pour le seul classement des
 * candidats non traces. Un devis physique issu d'A* reste facteur 1.
 * Le cout estime ne doit jamais modifier la garde de financement. */
function OpexEstimRailScoreCapital(project, decisionFinanceCapital)
{
  if (project == null
      || !("mode" in project) || project.mode != "rail"
      || !("distance" in project) || project.distance <= 0
      || !("capital" in project) || project.capital <= 0) return decisionFinanceCapital;
  if ((("capitalIsActual" in project) && project.capitalIsActual)
      || (("payload" in project) && project.payload != null
          && ("capitalIsActual" in project.payload) && project.payload.capitalIsActual))
    return decisionFinanceCapital;
  local calibratedDistance = project.distance;
  if (calibratedDistance < 15) calibratedDistance = 15;
  if (calibratedDistance > 250) calibratedDistance = 250;
  local factor = ESTIM_RAIL_KC_A + ESTIM_RAIL_KC_B * calibratedDistance;
  local extra = decisionFinanceCapital - project.capital;
  if (extra < 0) extra = 0;
  return (project.capital.tofloat() * factor + 0.5).tointeger() + extra;
}

/* ESTIM-1 : P = P_modele - (1 - k_R) * R. Le facteur corrige la recette, jamais le
 * profit : un projet a faible marge peut devenir negatif. AIR porte deja k_R dans son
 * economie (OpexAirRealizationArmFactor). La flotte et les observations gardent leur calcul. */
function OpexEstimProfit(project)
{
  if (project != null && ("hasModeledNetMargin" in project)
      && project.hasModeledNetMargin) return project.profitAnnual;
  if (project != null
      && ("estimMarginalModeled" in project) && project.estimMarginalModeled)
    return project.profitAnnual;
  if (project == null || !("mode" in project) || !(project.mode in ESTIM_K_R)
      || (("profitIsObserved" in project) && project.profitIsObserved)
      || !("revenueAnnual" in project) || project.revenueAnnual <= 0)
    return OpexRealizationAdjustedProfit(project);
  if (project.mode == "air" && OpexAirProjectUsesRealization(project))
    return project.profitAnnual;
  local kR = (project.mode == "rail") ? OpexEstimRailRevenueFactor(
      ("distance" in project) ? project.distance : 0) : ESTIM_K_R[project.mode];
  return (project.profitAnnual - (1.0 - kR) * project.revenueAnnual).tointeger();
}

/* ESTIM-1 : cumul par ligne, annees pleines (age >= 2) a flotte de construction, sans
 * normalisation par la flotte. Recette predite brute : AIR = recette aerienne avant facteur. */
function OpexEstimAccumulateLine(line, year, vehCount, currentRevenue, sums)
{
  local mode = ("mode" in line) ? line.mode : "unknown";
  if (!(mode in sums)) return;
  /* predRevenue AIR contient deja k_R. Quand le calcul parallele n'a
   * pas pu fournir la recette brute, ne jamais apprendre sur cette valeur
   * deja calibree (ce qui ferait artificiellement tendre k_R vers 1). */
  if (mode == "air" && (!("rawAirRevenueAnnual" in line)
      || line.rawAirRevenueAnnual <= 0)) return;
  local age = ("year" in line) ? year - line.year : -1;
  local n0 = ("trains0" in line) ? line.trains0 : 0;
  local pred = mode == "air" ? line.rawAirRevenueAnnual
      : (("predRevenue" in line) ? line.predRevenue : 0);
  if (age >= 2 && n0 > 0 && vehCount == n0 && pred > 0
      && (!("initialRailWagons" in line) || (RAIL_BUILD_OPTIONS_MASK & 128) == 0
          || line.wagons + (("wagons2" in line) ? line.wagons2 : 0) <= line.initialRailWagons)) {
    if (!("estimRevPred" in line)) { line.estimRevReal <- 0; line.estimRevPred <- 0; line.estimRevN <- 0; }
    line.estimRevReal += currentRevenue > 0 ? currentRevenue.tointeger() : 0;
    line.estimRevPred += pred.tointeger();
    line.estimRevN++;
  }
  if (("estimRevPred" in line) && line.estimRevPred > 0) {
    sums[mode][0] += line.estimRevReal.tofloat();
    sums[mode][1] += line.estimRevPred.tofloat();
    sums[mode][2] += line.estimRevN;
  }
}

function OpexEstimRevenueSums()
{
  return { rail = [0.0, 0.0, 0], road = [0.0, 0.0, 0], air = [0.0, 0.0, 0], water = [0.0, 0.0, 0] };
}

/* magic_fix bit 16 : a priori sans valeur choisie. Les trois valeurs de
 * globals_pre.nut (AIR 2,00, RAIL 0,75, poids 15) sont le point gagnant d'une
 * grille 1970, pas une mesure. Ici le facteur
 * d'avant toute observation est l'identite du modele : AIR 1 (la recette aerienne telle que
 * calculee), RAIL le centre du profil mesure (OpexEstimRailRevenueFactor rend alors le profil
 * lui-meme). Le poids est celui d'une seule observation (a priori d'information unitaire) :
 * une annee-ligne, l'unite de n. k_R rejoint ensuite le rapport mesure en partie, a toute
 * epoque. ROUTE garde 0,57, mesure. */
function OpexEstimNeutralPriors()
{
  ESTIM_K_R_PRIOR.air = 1.0;
  ESTIM_K_R_PRIOR.rail = ESTIM_RAIL_KR_PROFILE_CENTER;
  ESTIM_K_R_PRIOR_WEIGHT = 1.0;
  foreach (m, k in ESTIM_K_R_PRIOR) ESTIM_K_R[m] = k;
}

/* k = (n * rho + w0 * k0) / (n + w0) : rho rapport des sommes, n annees-lignes. */
function OpexEstimPublishRevenueFactors(sums, year, phase)
{
  local w0 = ESTIM_K_R_PRIOR_WEIGHT;
  local airChanged = false;
  foreach (m, acc in sums) {
    local n = acc[2].tofloat();
    local k = ESTIM_K_R_PRIOR[m];
    if (n > 0 && acc[1] > 0) k = (n * acc[0] / acc[1] + w0 * k) / (n + w0);
    local changed = ESTIM_K_R[m] != k;
    ESTIM_K_R[m] = k;
    if (m == "air" && changed) airChanged = true;
    /* Le catalogue aerien met en cache l'economie par bras : invalider quand k_R AIR change. */
    if (m == "air" && changed) {
      foreach (arm in ["newpair", "hubsite", "hubhub"])
        OPEX_AIR_CAT_ARM_LEARN_REV.rawset(arm,
          (arm in OPEX_AIR_CAT_ARM_LEARN_REV ? OPEX_AIR_CAT_ARM_LEARN_REV[arm] : 0) + 1);
    }
    if (OpexProbeText()) {
      OpexDiagLog("ESTIM_KR phase=" + phase + " year=" + year + " mode=" + m
          + " line_years=" + acc[2] + " real=" + acc[0].tointeger() + " pred=" + acc[1].tointeger()
          + " k=" + k);
    }
  }
  return airChanged;
}

function OpexEstimRecomputeRevenueFactors(lines)
{
  local sums = OpexEstimRevenueSums();
  if (lines != null) {
    foreach (line in lines) {
      if (line == null || !("mode" in line) || !(line.mode in sums)
          || !("estimRevPred" in line) || line.estimRevPred <= 0) continue;
      sums[line.mode][0] += line.estimRevReal.tofloat();
      sums[line.mode][1] += line.estimRevPred.tofloat();
      sums[line.mode][2] += line.estimRevN;
    }
  }
  OpexEstimPublishRevenueFactors(sums, AIDate.GetYear(AIDate.GetCurrentDate()), "reload");
}

OpexCalibratedProfit <- OpexEstimProfit;

function OpexProjectScore(value, cost)
{
  if (value <= 0 || cost <= 0) return 0.0;
  return (value.tofloat() * 1000.0) / cost;
}
