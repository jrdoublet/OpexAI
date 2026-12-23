// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Portefeuille de projets multimodaux : assemblage, financement et selection.
 *
 * OpexProjectSelectAffordable ecarte les projets dont le capital financable depasse la caisse.
 * Au defaut, fundScore = 1000 * profit calibre / max(K_dec, capital de classement) ; ce dernier
 * tient compte du devis de decision AIR et du profil de cout RAIL ESTIM. Le financement compare
 * a la caisse le devis de la flotte reellement commandee (projects_finance.nut).
 * La classe defensive C77 precede le score ; l'air peut recevoir la prime early-slot, puis la
 * recette annuelle departage les egalites. expectedOpcodes/opcodeScore restent diagnostiques.
 *
 * Les chantiers sont indivisibles ; un renfort AIR peut etre reduit avant classement. Apres un
 * succes, le vivier est revalide et reclasse contre la caisse vivante ; ses familles sont
 * regenerees par leurs producteurs. Les gardes de premiere annee et MODE-PRIORITAIRE peuvent
 * restreindre les modes admis avant cette selection (projects_selection.nut, mode_prio.nut).
 */

/* Les etapes historiques 0 a 3 d'une vieille sauvegarde restent des nombres sans nom.
 * COMPLETE decrit le portefeuille courant et ses traces, sans selection d'etape. */
const OPEX_STAGE_COMPLETE = 4;
/* C43/E3 : limite interne du portefeuille finance, actuellement 64. L'essai historique
 * 32 contre 64 exposait cette valeur (6ae5683f) ; aucun reglage project_top_k ne subsiste. Les mesures
 * VIVIER du 08/09 expliquent cet historique, pas la performance du code courant. */
PROJECT_TOP_K <- 64;

/* Estimations historiques pour expectedOpcodes/opcodeScore, pas pour fundScore. La partie
 * plan des modes non rail est mesuree pendant la generation ; les forfaits ci-dessous
 * representent le travail transactionnel restant. Leur calibration n'est pas une mesure
 * du code courant. Le coefficient rail reprend la mediane de 3 105 opcodes par iteration
 * (archive des taches, S3 octies/C3) ; il n'est pas le cout de chaque iteration actuelle. */
const PROJECT_RAIL_OPS_PER_ITERATION = 3105;
const PROJECT_RAIL_TRANSACTION_OPS = 200000;
const PROJECT_ROAD_TRANSACTION_OPS = 287000;
const PROJECT_AIR_TRANSACTION_OPS = 100000;
const PROJECT_WATER_TRANSACTION_OPS = 100000;

/* R14 : etapes du portefeuille, chargees dans l'ordre historique de definition. */
require("projects_rank_log.nut");
require("projects_models.nut");
require("projects_finance.nut");
require("projects_builders.nut");
require("projects_selection.nut");
require("projects_generation.nut");
require("projects_diagnostics.nut");
require("projects_update.nut");

function OpexProjectEmptyRoad()
{
  return {
    all = 0, candidates = [], best = [],
    stats = { pairsInBand = 0, noMonthly = 0, noEngine = 0, townRejected = 0,
              economicsUnavailable = 0, profitTooLow = 0, profitNonPositive = 0,
              profitBelowFloorKept = 0, accepted = 0,
              roadDistanceShort = 0, roadDistanceLong = 0 },
    opcodes = 0,
  };
}

function OpexEmptyRailCandidates()
{
  return {
    all = 0, candidates = [], best = [], bands = [0, 0, 0, 0],
    stats = {
      townsServed = 0, townsUnserved = 0, industriesServed = 0, industriesUnserved = 0,
      pairsTotal = 0, pairsOriginServed = 0,
      noMonthly = 0, unsitable = 0,
      distanceShort = 0, distanceLong = 0, economicsUnavailable = 0,
      profitNonPositive = 0, ratioTooLow = 0, accepted = 0, topKOmitted = 0,
    },
    opcodes = 0, profile = null,
  };
}

/* V276 conserve les familles deja generees entre deux tranches. Leur validation
 * evite de reinjecter une paire desservie par une construction intermediaire. */
function OpexStagedCandidateStillValid(candidate, lines, abandonedPairs = null)
{
  if (candidate == null) return false;
  local project = OpexProjectFromCandidate(candidate);
  return project != null && OpexIncrementalCandidateStillValid(project, lines, abandonedPairs);
}

function OpexMergeRailCandidateSet(base, extra)
{
  if (base == null) return extra;
  if (extra == null) return base;
  foreach (candidate in extra.candidates) base.candidates.append(candidate);
  base.all = base.candidates.len();
  base.best = OpexTopK(base.candidates, TOP_K);
  base.bands = OpexBands(base.candidates);
  base.opcodes += extra.opcodes;
  if (("stats" in base) && base.stats != null && ("stats" in extra) && extra.stats != null) {
    foreach (key, value in extra.stats) {
      local valueType = typeof value;
      if ((valueType == "integer" || valueType == "float") && (key in base.stats)) {
        base.stats[key] += value;
      }
    }
  }
  return base;
}

function OpexBuildProjects(catalog, budget, lines, fleetPlan = null, abandonedPairs = null,
                           freightCargo = null, freightCargoOrder = null,
                           activeSubsidies = null, airOverride = null,
                           railReadyStock = null)
{
  if (CANDIDATE_SLICES_MODE > 0) OpexRequestCandidateSlices(catalog);
  local doFreight = true;
  local doPaxRail = true;
  local doRoad = true;
  local doAir = true;
  local doWater = true;
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    doFreight = false;
    doPaxRail = false;
    doRoad = false;
    doWater = false;
    doAir = true;
  }
  /* V166 : les sources sont deja coupees (catalogue, ROAD_BUILD_ENABLED, generateur rail) ;
   * masquer aussi les drapeaux garde la trace BOOTSTRAP_STAGE fidele. */
  if (!MODE_RAIL) {
    doFreight = false;
    doPaxRail = false;
  }
  if (!MODE_ROAD) doRoad = false;
  if (!MODE_AIR) doAir = false;
  if (!MODE_WATER) doWater = false;
  local paxBand = PAX_BAND_ALL;
  local airBand = PAX_BAND_ALL;
  if (DECISION_LOG) {
    OpexDecide("BOOTSTRAP_STAGE", "stage=" + OPEX_STAGE_COMPLETE
               + " freight=" + (doFreight ? 1 : 0) + " pax_rail=" + (doPaxRail ? 1 : 0)
               + " road=" + (doRoad ? 1 : 0) + " air=" + (doAir ? 1 : 0)
               + " freight_cargo=" + (freightCargo != null ? freightCargo : -1)
               + " freight_label=" + (freightCargo != null ? AICargo.GetCargoLabel(freightCargo) : "none")
               + " freight_price=" + (freightCargo != null ? AICargo.GetCargoIncome(freightCargo, 20, 0) : 0));
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "c56_stage_rail", "-");
  /* C41.22 : intervalles disjoints du chemin rail historique. */
  local railProfile = PROFILE_RAIL_PORTFOLIO
      ? { generationOps = 0, generationCandidates = 0, topKCandidates = 0,
          insertOps = 0, insertedProjects = 0 } : null;
  local railGenerationMark = railProfile != null ? OpexOpsMeasureBegin() : null;
  local railCandidateProfile = (PROFILE_RAIL_CANDIDATES || PROFILE_RAIL_PAX || PROFILE_RAIL_PAX_CANDIDATE || PROFILE_RAIL_PAX_ECON || PROFILE_RAIL_PAX_SPEED || PROFILE_RAIL_PAX_SPEED_DETAIL || PROFILE_RAIL_PAX_CRUISE || PROFILE_RAIL_FREIGHT || PROFILE_RAIL_FREIGHT_CANDIDATE || PROFILE_RAIL_FREIGHT_ECON || PROFILE_RAIL_FREIGHT_ECON_DETAIL || PROFILE_RAIL_FREIGHT_ECON_SETUP || PROFILE_RAIL_FREIGHT_CONSIST || PROFILE_RAIL_FREIGHT_CRUISE || PROFILE_RAIL_FREIGHT_SPEED_DET || PROFILE_RAIL_FREIGHT_EFF_SPEED || PROFILE_RAIL_FREIGHT_GUARDS)
      ? { paxOps = 0, freightOps = 0, topKOps = 0,
          paxPreparationOps = 0, paxPairTotalOps = 0, paxCandidateOps = 0,
          paxPairsScanned = 0, paxCandidateCalls = 0,
          paxSitableOps = 0, paxSitableCalls = 0, paxEconomicsOps = 0, paxEconomicsCalls = 0,
          paxEconomicsSetupOps = 0, paxEconomicsLoopOps = 0, paxEconomicsLoopCalls = 0,
          paxEconomicsPostOps = 0, paxSpeedOps = 0, paxSpeedCalls = 0,
          paxCorrectedSpeedCalls = 0, paxCruiseOps = 0, paxAccelerationOps = 0,
          paxIntegrationOps = 0, paxSpeedKeys = {}, paxSpeedUniqueKeys = 0,
          paxSpeedCacheableHits = 0, paxCruiseKeys = {}, paxCruiseCalls = 0,
          paxCruiseUniqueKeys = 0, paxCruiseCacheableHits = 0,
          freightPreparationOps = 0, freightIndustryOps = 0, freightTownOps = 0, freightTownGuardsOps = 0, freightTownGuardsCalls = 0, freightTownServiceOps = 0, freightTownServiceCalls = 0,
          freightIndustryCandidateOps = 0, freightIndustryCandidateCalls = 0,
          freightTownCandidateOps = 0, freightTownCandidateCalls = 0,
          freightEconomicsOps = 0, freightEconomicsCalls = 0,
          /* C41.34 : les trois phases de OpexLineEconomics, mais uniquement pour fret.
           * Ne pas reutiliser les compteurs pax : le meme helper sert aux deux familles. */
          freightEconomicsSetupOps = 0, freightEconomicsSetupCalls = 0,
          freightEconomicsLoopOps = 0, freightEconomicsLoopCalls = 0,
          freightEconomicsPostOps = 0, freightEconomicsPostCalls = 0,
          freightEconomicsReferenceOps = 0, freightEconomicsReferenceCalls = 0,
          freightEconomicsConsistOps = 0, freightEconomicsConsistCalls = 0,
          freightEconomicsCapitalOps = 0, freightEconomicsCapitalCalls = 0,
          freightEconomicsConsistInitialSpeedOps = 0, freightEconomicsConsistInitialSpeedCalls = 0,
          freightEconomicsConsistCorrectedSpeedOps = 0, freightEconomicsConsistCorrectedSpeedCalls = 0,
          freightCruiseKeys = {}, freightCruiseCalls = 0, freightCruiseUniqueKeys = 0,
          freightCruiseCacheableHits = 0,
          freightAccelerationOps = 0, freightAccelerationCalls = 0,
          freightIntegrationOps = 0, freightIntegrationCalls = 0,
          freightSpeedKeys = {}, freightSpeedCalls = 0, freightSpeedUniqueKeys = 0,
          freightSpeedCacheableHits = 0 } : null;
  local railPaxProfile = PROFILE_RAIL_PAX ? railCandidateProfile : null;
  local railPaxCandidateProfile = (PROFILE_RAIL_PAX_CANDIDATE || PROFILE_RAIL_PAX_ECON || PROFILE_RAIL_PAX_SPEED || PROFILE_RAIL_PAX_SPEED_DETAIL || PROFILE_RAIL_PAX_CRUISE || PROFILE_RAIL_FREIGHT_ECON || PROFILE_RAIL_FREIGHT_ECON_DETAIL || PROFILE_RAIL_FREIGHT_ECON_SETUP || PROFILE_RAIL_FREIGHT_CONSIST)
      ? railCandidateProfile : null;
  /* C41.30/C41.38 : caches epuises apres cette generation ; aucun moteur/cargo/terrain d'une
   * passe suivante ne peut reutiliser une valeur ancienne. Les tables pax/fret sont separees :
   * l'AB fret ne change donc pas la cadence pax. */
  local railPaxCruiseCache = {};
  local railFreightCruiseCache = {};
  local rail;
  if (doPaxRail || doFreight) {
    local spRail = PROBE_SPAN_TRACE ? OpexSpanBegin("build.rail") : null;
    rail = OpexBuildCandidates(catalog, budget, lines, abandonedPairs, railCandidateProfile,
        railPaxProfile, railPaxCandidateProfile, railPaxCruiseCache, railFreightCruiseCache,
        doPaxRail, doFreight, paxBand, freightCargo, null, -1);
    if (spRail != null) OpexSpanEnd(spRail);
  } else {
    rail = OpexEmptyRailCandidates();
  }
  /* Un cargo actif peut encore ne produire aucun candidat admissible (aucun
   * puits, distance, economie ou site). Essayer les cargos suivants par prix,
   * sans regenerer le pax
   * ni l'air deja calcules. Le premier lot fret non vide devient le lot reel
   * de ce portefeuille. */
  if (doFreight && freightCargo != null && freightCargoOrder != null
      && freightCargoOrder.len() > 1) {
    local hasFreight = false;
    foreach (candidate in rail.candidates) {
      if (candidate.kind == "freight") { hasFreight = true; break; }
    }
    if (!hasFreight) {
      local start = -1;
      for (local i = 0; i < freightCargoOrder.len(); i++) {
        if (freightCargoOrder[i] == freightCargo) { start = i; break; }
      }
      local tried = 1;
      for (local offset = 1; offset < freightCargoOrder.len(); offset++) {
        local idx = start >= 0 ? (start + offset) % freightCargoOrder.len() : offset - 1;
        local nextCargo = freightCargoOrder[idx];
        local spRailFb = PROBE_SPAN_TRACE ? OpexSpanBegin("build.rail") : null;
        local extraFreight = OpexBuildCandidates(catalog, budget, lines, abandonedPairs,
            railCandidateProfile, null, null, null, railFreightCruiseCache,
            false, true, PAX_BAND_ALL, nextCargo, null, -1);
        if (spRailFb != null) OpexSpanEnd(spRailFb);
        tried++;
        if (extraFreight.candidates.len() == 0) continue;
        rail = OpexMergeRailCandidateSet(rail, extraFreight);
        local previousCargo = freightCargo;
        freightCargo = nextCargo;
        hasFreight = true;
        if (DECISION_LOG) {
          OpexDecide("FREIGHT_CARGO_FALLBACK", "from=" + previousCargo
                     + " to=" + freightCargo + " label=" + AICargo.GetCargoLabel(freightCargo)
                     + " tried=" + tried + " candidates=" + extraFreight.candidates.len());
        }
        break;
      }
      if (!hasFreight && DECISION_LOG) {
        OpexDecide("FREIGHT_CARGO_FALLBACK", "from=" + freightCargo
                   + " to=none tried=" + tried + " candidates=0");
      }
    }
  }
  if (railProfile != null) {
    railProfile.generationOps = OpexOpsMeasureEnd(railGenerationMark);
    railProfile.generationCandidates = rail.candidates.len();
    railProfile.topKCandidates = rail.best.len();
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "c56_stage_rail", "-");
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "c56_stage_road", "-");
  /* C41.16/C41.17 : mesure seulement les etapes de generation route pendant la passe historique. */
  local roadProfile = (PROFILE_ROAD_CANDIDATES || PROFILE_ROAD_FREIGHT || PROFILE_ROAD_FREIGHT_TOWN)
      ? { paxOps = 0, freightOps = 0, topKOps = 0,
          freightPreparationOps = 0, freightIndustryOps = 0, freightTownOps = 0,
          freightTownScanned = 0, freightTownAcceptanceHits = 0, freightTownAcceptanceMisses = 0,
          freightTownAcceptanceOps = 0, freightTownAcceptedPairs = 0, freightTownCandidateOps = 0 } : null;
  local road;
  if (doRoad && ROAD_BUILD_ENABLED) {
    local spRoad = PROBE_SPAN_TRACE ? OpexSpanBegin("build.road") : null;
    road = OpexBuildRoadCandidates(catalog, budget, lines, abandonedPairs, roadProfile, freightCargo);
    if (spRoad != null) OpexSpanEnd(spRoad);
  } else {
    road = OpexProjectEmptyRoad();
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "c56_stage_road", "-");

  local spCapital = PROBE_SPAN_TRACE ? OpexSpanBegin("build.capital") : null;
  local capitalBudget = OpexAvailableCapital();
  if (spCapital != null) OpexSpanEnd(spCapital);
  local capitalBudgetDate = AIDate.GetCurrentDate();

  local airPlan = null;
  local airPlans = [];
  local airOps = 0;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "c56_stage_air", "-");
  if (doAir && ((catalog.airCombos != null && catalog.airCombos.len() > 0) || catalog.airport != null)) {
    if (airOverride != null && typeof airOverride == "table"
        && ("complete" in airOverride) && airOverride.complete) {
      airPlan = ("airPlan" in airOverride) ? airOverride.airPlan : null;
      if (("airPlans" in airOverride) && airOverride.airPlans != null) {
        foreach (plan in airOverride.airPlans) airPlans.append(plan);
      }
      airOps = ("airOps" in airOverride) ? airOverride.airOps : 0;
    } else {
      budget.begin();


      airPlan = OpexAirPlans(catalog, lines, 0, airPlans, abandonedPairs, airBand);

      airOps = budget.end("project_air");
    }
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "c56_stage_air", "-");

  local waterPlan = null;
  local waterPlans = [];
  local waterOps = 0;
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "c56_stage_water", "-");
  if (doWater && catalog.ships.len() > 0 && catalog.paxCargo >= 0) {
    budget.begin();
    local spWater = PROBE_SPAN_TRACE ? OpexSpanBegin("build.water") : null;
    waterPlan = OpexWaterPlans(catalog, lines, waterPlans, null, null);
    if (spWater != null) OpexSpanEnd(spWater);
    waterOps = budget.end("project_water");
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "c56_stage_water", "-");

  local stats = {
    modeCandidates = 0, modeAlternatives = 0, modeReplaced = 0,
    odProjects = 0, budgetConsidered = 0, budgetSelected = 0,
    budgetRejected = 0, selectedRevenue = 0, selectedCapital = 0,
    selectionPoolCapital = 0, nextProjectCapital = 0,
    knapsackNodes = 0, knapsackExact = false, poolInfundable = 0,
  };
  if (railProfile != null) stats.railProfile <- railProfile;
  /* Branchement explicite plutot qu'une fonction passee dans un local : ce depot a deja paye
   * plusieurs echecs Squirrel silencieux, et ici une IA morte ressemblerait exactement a une IA
   * nulle au banc. */
  /* Le cout de decouverte mesure couvre TOUT le balayage (OpexAirPlans / OpexWaterPlans), pas un
   * plan en particulier. Le passer tel quel a chaque plan faisait rapporter N fois le meme cout
   * dans planningOpcodes, donc dans les panneaux OA| et eau : surestimation d'un facteur N, et
   * corruption de la mesure meme qui servirait a pricer la decouverte aerienne
   * (docs/taches.md S0 septies). On repartit desormais la depense entre les plans qu'elle a
   * produits. */
  local airOpsPerPlan = (airPlans.len() > 0) ? airOps / airPlans.len() : airOps;
  local waterOpsPerPlan = (waterPlans.len() > 0) ? waterOps / waterPlans.len() : waterOps;

  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_ENTER", "c56_stage_assembly", "-");
  local spAssembly = PROBE_SPAN_TRACE ? OpexSpanBegin("build.assembly") : null;
  local winners = {};
  local abandonFiltered = 0;
    local railInsertMark = railProfile != null ? OpexOpsMeasureBegin() : null;
    local railProjectsBefore = stats.modeCandidates;
    foreach (candidate in rail.candidates) {
      if (abandonedPairs != null && (OpexAbandonedPairKey(candidate) in abandonedPairs)) {
        abandonFiltered++;
        continue;
      }
      OpexProjectRememberAll(winners, OpexProjectFromCandidate(candidate), stats);
    }
    if (railProfile != null) {
      railProfile.insertOps = OpexOpsMeasureEnd(railInsertMark);
      railProfile.insertedProjects = stats.modeCandidates - railProjectsBefore;
    }
    foreach (candidate in road.candidates) {
      if (abandonedPairs != null && (OpexAbandonedPairKey(candidate) in abandonedPairs)) {
        abandonFiltered++;
        continue;
      }
      OpexProjectRememberAll(winners, OpexProjectFromCandidate(candidate), stats);
    }

    foreach (plan in airPlans) {
      OpexProjectRememberAll(winners, OpexProjectFromAir(catalog, plan, airOpsPerPlan), stats);
    }
    foreach (plan in waterPlans) {
      OpexProjectRememberAll(winners, OpexProjectFromWater(catalog, plan, waterOpsPerPlan), stats);
    }
    if (fleetPlan != null) {
      foreach (entry in fleetPlan) {
        local p = OpexProjectFromFleet(entry);
        if (p != null) {
          if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("fleet", 1, 1);
          OpexProjectRememberAll(winners, p, stats);
        } else if (PROBE_BOTTLENECK_ENABLED) {
          OpexPoolPipelineRecordReject("fleet", "profit_nonpositive", 1);
        }
      }
    }
    /* C77 : une regeneration complete (celle de C76 comprise) recree les candidats des offres de
     * subvention suivies, sinon elle effacerait ceux que l'offre avait injectes. L'appelant ne
     * transmet activeSubsidies que sous C77. */
    if (activeSubsidies != null && activeSubsidies.len() > 0
        && !(MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE)) {
      foreach (candidate in OpexGenerateSubsidyCandidates(catalog, lines, activeSubsidies, stats, abandonedPairs)) {
        if (abandonedPairs != null && (OpexAbandonedPairKey(candidate) in abandonedPairs)) {
          abandonFiltered++;
          continue;
        }
        OpexProjectRememberAll(winners, OpexProjectFromCandidate(candidate), stats);
      }
    }
  if (spAssembly != null) OpexSpanEnd(spAssembly);

  local funded = null;
  local opsMark = OpexOpsMeasureBegin();
  /* Toutes les alternatives de tous les couples, aplaties : c'est le test de capital qui
   * tranchera, pas une election modale prealable au ratio. */
  local alternatives = [];
  foreach (key, list in winners) {
    stats.odProjects++;
    foreach (project in list) alternatives.push(project);
  }
  if ((MODE_AIR && MODE_RAIL) && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    alternatives = OpexRailPrepMergeAlternatives(alternatives, railReadyStock);
  }
  alternatives = OpexFilterAirAlternativesStillValid(alternatives, abandonedPairs, lines);
  /* MODE-PRIORITAIRE : rendements lus sur les projets encore valides, avant les filtres de
   * mode. Si l'air l'emporte pendant la passe du vivier rail, le filtre air seul ci-dessous
   * ecarte le rail fusionne ci-dessus. */
  OpexModePrioObserve(alternatives, capitalBudget, doPaxRail || doFreight);
  /* EB-3 publie le RAIL durant le bootstrap, mais la premiere annee AIR
   * conserve strictement la priorite de financement du mode AIR. */
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local airOnly = [];
    foreach (project in alternatives) if (project.mode == "air") airOnly.append(project);
    alternatives = airOnly;
  }
  if (OpexModePrioHoldsAir()) alternatives = OpexModePrioWithoutAir(alternatives);
  funded = OpexProjectSelectAffordable(alternatives, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  if (RAIL_FAILURE_AUDIT) OpexRailPortfolioAudit("full", alternatives, funded, capitalBudget);
  stats.budgetConsidered = alternatives.len();
  stats.budgetSelected = funded.len();
  stats.budgetRejected = alternatives.len() - funded.len();
  stats.knapsackNodes = 0;
  stats.knapsackExact = false;
  stats.selectionOpcodes <- OpexOpsMeasureEnd(opsMark);
  OpexLogPoolSelectionCausality("build", alternatives, funded, capitalBudget, capitalBudgetDate);
  if (ESTIMATOR_SCORES_PROBE) OpexEstProbeLogSelection("build", alternatives, funded, capitalBudget);

  local selectedRev = 0;
  local selectedCap = 0;
  foreach (p in funded) {
    selectedRev += p.revenueAnnual;
    selectedCap += OpexProjectFinanceCapital(p);
  }
  stats.selectedRevenue = selectedRev;
  stats.selectedCapital = selectedCap;
  stats.selectionPoolCapital = selectedCap;
  stats.nextProjectCapital = funded.len() > 0 ? OpexProjectFinanceCapital(funded[0]) : 0;
  local remaining = capitalBudget - selectedCap;
  if (remaining < 0) remaining = 0;

  local stampProjects = {
    rail = rail, road = road, airPlans = airPlans, waterPlans = waterPlans
  };
  local stampExtras = {
    abandonFiltered = abandonFiltered,
    abandonedPairsCount = (abandonedPairs != null) ? abandonedPairs.len() : 0,
    cacheScanned = 0,
    cacheRetained = 0
  };
  OpexProjectsStampSelectionStats(stats, stampProjects, alternatives, funded, capitalBudget, stampExtras);

  if (DECISION_LOG) {
    local vivierPool = [];
    foreach (key, list in winners) {
      foreach (project in list) vivierPool.push(project);
    }
    OpexLogVivier("build", vivierPool, stats, capitalBudget, remaining);
  }

  /* Le vivier est conserve en permanence par le chemin incremental adopte. */
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("STAGE_EXIT", "c56_stage_assembly", "-");
  local ret = {
    all = stats.odProjects, best = funded, stats = stats,
    capitalBudget = capitalBudget, capitalRemaining = remaining,
    candidateGroups = winners,
    rail = rail, road = road, airPlan = airPlan, waterPlan = waterPlan,
    airPlans = airPlans, waterPlans = waterPlans,
    airPlanningOpcodes = airOps, waterPlanningOpcodes = waterOps,
    generationStage = OPEX_STAGE_COMPLETE,
    freightCargo = freightCargo,
  };
  if ((MODE_AIR && MODE_RAIL) && railReadyStock != null) ret.railReadyStock <- railReadyStock;
  if (PROBE_BOTTLENECK_ENABLED) {
    ret.c69Best <- ::BOTTLENECK_LAST_AFFORDABLE;
    ret.c69KDecData <- ::DISCOUNT_LAST_COMPUTED_DATA;
  }
  return ret;
}
