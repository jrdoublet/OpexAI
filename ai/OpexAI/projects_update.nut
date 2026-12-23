// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Extrait de projects.nut (R14) : Mise a jour incrementale du cache de candidats et injection flotte. Requis depuis projects.nut. */

/* C80 fleet inject : injecte les opportunites mures de flotte directement dans
 * candidateGroups, sans recalculer les plans aeriens. */
function OpexInjectFleetProjects(projects, fleetPlan, abandonedPairs = null, capitalBudget = null, lines = null)
{
  if (projects == null || !(("candidateGroups" in projects)) || projects.candidateGroups == null) {
    return projects;
  }
  if (capitalBudget == null) capitalBudget = OpexAvailableCapital();

  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };

  /* 1. Retirer les anciens projets de mode fleet et filtrer les paires abandonnees */
  foreach (groupKey, entry in projects.candidateGroups) {
    local list = (typeof entry == "array") ? entry : [entry];
    foreach (project in list) {
      if (project == null) continue;
      if (project.mode == "fleet") continue;
      if (abandonedPairs != null && OpexCandidateIsAbandoned(project, abandonedPairs)) continue;
      OpexProjectRememberAll(winners, project, scratch);
    }
  }

  /* 2. Injecter les opportunites de flotte fraiches */
  if (fleetPlan != null) {
    foreach (entry in fleetPlan) {
      local p = OpexProjectFromFleet(entry);
      if (p != null) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("fleet", 1, 1);
        OpexProjectRememberAll(winners, p, scratch);
      } else if (PROBE_BOTTLENECK_ENABLED) {
        OpexPoolPipelineRecordReject("fleet", "profit_nonpositive", 1);
      }
    }
  }

  projects.candidateGroups = winners;
  OpexProjectsRecountGroups(projects);
  return OpexReselectProjects(projects, capitalBudget, abandonedPairs, lines);
}

/* Un plan AIR touche-t-il une ville de l'ensemble fourni ? Un payload inconnu
 * est traite conservativement comme concerne. */
function OpexAirPlanTouchesTowns(project, towns)
{
  if (towns == null || !("payload" in project) || project.payload == null) return true;
  local plan = project.payload;
  if (("siteA" in plan) && plan.siteA != null && ("town" in plan.siteA)
      && (plan.siteA.town.id in towns)) return true;
  if (("siteB" in plan) && plan.siteB != null && ("town" in plan.siteB)
      && (plan.siteB.town.id in towns)) return true;
  return false;
}

/* C36.1 : mise a jour du vivier post-chantier. Construit les index utiles, revalide
 * les candidats existants, renouvelle les opportunites concernees et rejoue la selection
 * avec le capital restant. Son cout depend du vivier ; aucune borne de 500 opcodes n'est garantie. */
function OpexIncrementalUpdateProjects(projects, catalog, budget, lines, capitalBudget, fleetPlan = null, abandonedPairs = null, airTouchedTowns = null, railReadyStock = null)
{
  local spIncr = PROBE_SPAN_TRACE ? OpexSpanBegin("select.incremental") : null;
  local airBuilt = airTouchedTowns != null && airTouchedTowns.len() > 0;
  local b6BudgetDate = AIDate.GetCurrentDate();
  local stats = {
    odProjects = 0,
    modeCandidates = 0,
    modeAlternatives = 0,
    modeReplaced = 0,
    poolInfundable = 0,
    budgetConsidered = 0,
    budgetSelected = 0,
    budgetRejected = 0,
    selectedRevenue = 0,
    selectedCapital = 0,
    selectionPoolCapital = 0,
    nextProjectCapital = 0,
    knapsackNodes = 0,
    knapsackExact = false,
  };

  local newWinners = {};
  local recycledKeys = {};
  local cacheScanned = 0;
  local cacheRetained = 0;
  local abandonFiltered = 0;
  local ctx = OpexIncrRevalidateIndexContext(lines);

  /* 1. Filtrer les candidats existants du vivier */
  if (("candidateGroups" in projects) && projects.candidateGroups != null) {
    foreach (key, entry in projects.candidateGroups) {
      local list = (typeof entry == "array") ? entry : [entry];
      foreach (p in list) {
        cacheScanned++;
        if (p == null) continue;
        /* La flotte est regeneree fraiche ci-dessous. */
        if (p.mode == "fleet" && fleetPlan != null) continue;
        /* Early-slot est une priorite transitoire. Apres chaque chantier, le
         * nombre de villes deja securisees peut changer ; un ancien plan air ne
         * doit donc jamais conserver un bonus devenu perime. Les plans air sont
         * regeneres frais un peu plus bas dans cette meme passe. */
        /* Sans chantier aerien dans la passe, les plans air sont gardes
         * (le bonus early slot est recalcule a la selection, OpexProjectRefreshEarlySlot) ; apres un
         * chantier aerien, comportement historique : tout jeter puis tout replanifier. */
        if (airBuilt && p.mode == "air") {
          /* C121 catalogue incremental : ne jeter que les plans qui touchent une ville du
           * chantier ; les autres restent (bonus early slot recalcule a la selection) et le
           * catalogue decoupe ajoutera les nouvelles paires par tranches. */
          if (OpexAirPlanTouchesTowns(p, airTouchedTowns)) continue;
        }

        if (OpexCandidateIsAbandoned(p, abandonedPairs)) {
          abandonFiltered++;
          continue;
        }
        local isValid = true;
        {
          isValid = OpexCandidateStillValidIndexed(p, lines, abandonedPairs, ctx);
        }
        if (!isValid) continue;
        local recycledKey = OpexProjectAttemptKey(p);
        if (!(recycledKey in recycledKeys)) recycledKeys[recycledKey] <- true;
        /* B6/06.11 mesure seulement : marquer les objets qui traversent REELLEMENT
         * le replay incremental. Le champ n'est jamais lu hors du diagnostic. */
        if (DECISION_LOG) p.b6RecycledSinceFresh <- true;
        OpexProjectRememberAll(newWinners, p, stats);
        cacheRetained++;
      }
    }
  }

  /* 2. Injection des projets de croissance de flotte (refleet) frais */
  if (fleetPlan != null) {
    foreach (entry in fleetPlan) {
      local p = OpexProjectFromFleet(entry);
      if (p != null) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("fleet", 1, 1);
        OpexProjectRememberAll(newWinners, p, stats);
      } else if (PROBE_BOTTLENECK_ENABLED) {
        OpexPoolPipelineRecordReject("fleet", "profit_nonpositive", 1);
      }
    }
  }

  /* 4. Apres construction AIR, differer la regeneration au catalogue decoupe.
   * Le second test airBuilt identique ci-dessous est inatteignable ; aucune
   * injection AIR synchrone ne passe par cette branche. */
  if (((catalog.airCombos != null && catalog.airCombos.len() > 0) || catalog.airport != null)) {
    if (airBuilt) {
      /* Replanification AIR differee au catalogue decoupe (couche C76 lines non acquittee
       * par l'appelant) : plus de OpexAirPlans synchrone de 4 a 18 M opcodes ici. */
      if (PROBE_BOTTLENECK_ENABLED) OpexRecordAirRebuildCount("deferred");
    } else {
      if (PROBE_BOTTLENECK_ENABLED) OpexRecordAirRebuildCount("none");
    }
  }

  /* 5. Selection du portefeuille sur le capital restant */
  local funded = null;
  local opsMark = OpexOpsMeasureBegin();
  local alternatives = [];
  foreach (key, list in newWinners) {
    stats.odProjects++;
    foreach (project in list) alternatives.push(project);
  }
  if ((MODE_AIR && MODE_RAIL) && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    if (railReadyStock == null && ("railReadyStock" in projects) && projects.railReadyStock != null)
      railReadyStock = projects.railReadyStock;
    alternatives = OpexRailPrepMergeAlternatives(alternatives, railReadyStock);
  }
  local extValidity = (INCR_REVALIDATE_INDEX == 1 && ctx != null) ? ctx.airSiteValidity : null;
  local extTownLim = (INCR_REVALIDATE_INDEX == 1 && ctx != null) ? ctx.stationLimitedTowns : null;
  alternatives = OpexFilterAirAlternativesStillValid(alternatives, abandonedPairs, lines, extValidity, extTownLim);
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local airOnly = [];
    foreach (project in alternatives) if (project.mode == "air") airOnly.append(project);
    alternatives = airOnly;
  }
  if (OpexModePrioHoldsAir()) alternatives = OpexModePrioWithoutAir(alternatives);
  funded = OpexProjectSelectAffordable(alternatives, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  if (RAIL_FAILURE_AUDIT) OpexRailPortfolioAudit("incremental", alternatives, funded,
      capitalBudget, 0, 0);
  stats.budgetConsidered = alternatives.len();
  stats.budgetSelected = funded.len();
  stats.budgetRejected = alternatives.len() - funded.len();
  stats.knapsackNodes = 0;
  stats.knapsackExact = false;
  stats.selectionOpcodes <- OpexOpsMeasureEnd(opsMark);
  OpexLogPoolSelectionCausality("incremental", alternatives, funded, capitalBudget, b6BudgetDate,
                             recycledKeys);
  if (ESTIMATOR_SCORES_PROBE) OpexEstProbeLogSelection("incremental", alternatives, funded, capitalBudget);
  OpexLogRepricedFreightTop(catalog, lines, funded, recycledKeys, capitalBudget);

  /* 6. Cloture des statistiques et du capital restant */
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

  local stampExtras = {
    abandonFiltered = abandonFiltered,
    abandonedPairsCount = (abandonedPairs != null) ? abandonedPairs.len() : 0,
    cacheScanned = cacheScanned,
    cacheRetained = cacheRetained
  };
  OpexProjectsStampSelectionStats(stats, projects, alternatives, funded, capitalBudget, stampExtras);

  if (DECISION_LOG) {
    local vivierPool = [];
    foreach (key, list in newWinners) {
      foreach (project in list) vivierPool.push(project);
    }
    OpexLogVivier("incremental", vivierPool, stats, capitalBudget, remaining);
  }

  if (OpexProbeText()) {
    OpexDiagLog("[PORTFOLIO_CACHE] incremental: candidates=" + stats.modeCandidates + " od=" + stats.odProjects + " selected=" + stats.budgetSelected + " remaining=" + remaining);
  }

  projects.all = stats.odProjects;
  projects.best = funded;
  if ("selectionStale" in projects) projects.selectionStale = false;
  if (PROBE_BOTTLENECK_ENABLED) {
    projects.c69Best <- ::BOTTLENECK_LAST_AFFORDABLE;
    projects.c69KDecData <- ::DISCOUNT_LAST_COMPUTED_DATA;
  }
  projects.stats = stats;
  projects.capitalBudget = capitalBudget;
  projects.capitalRemaining = remaining;
  projects.candidateGroups = newWinners;
  if ((MODE_AIR && MODE_RAIL) && railReadyStock != null) {
    if ("railReadyStock" in projects) projects.railReadyStock = railReadyStock;
    else projects.railReadyStock <- railReadyStock;
  }

  if (spIncr != null) OpexSpanEnd(spIncr);
  return projects;
}

/* Eau et flotte sont memorises apres l'air. Une subvention a souvent le mode
 * route, mais sa cle n'est creee qu'apres l'air : la traiter comme la route
 * la ferait passer devant les plans neufs au departage. */
function OpexAirLatePriorityKey(key)
{
  if (typeof key != "string") return false;
  return (key.len() >= 8 && key.slice(0, 8) == "subsidy|")
      || (key.len() >= 6 && key.slice(0, 6) == "fleet|");
}

function OpexAirLatePriorityMode(project)
{
  if (project == null || !("mode" in project)) return false;
  return project.mode == "water" || project.mode == "fleet";
}

/* OpexProjectInsertDefensive garde le projet deja present quand le score est
 * egal et que son revenu est >= (`prior.revenueAnnual >= project.revenueAnnual`).
 * L'ordre d'emission doit donc suivre OpexBuildProjects : rail, route, air deja
 * publie, air neuf, puis eau et flotte. */
function OpexAirInsertPlanGroup(others, airBlock)
{
  local out = [];
  local inserted = false;
  foreach (project in others) {
    if (!inserted && OpexAirLatePriorityMode(project)) {
      foreach (airProject in airBlock) out.append(airProject);
      inserted = true;
    }
    out.append(project);
  }
  if (!inserted) {
    foreach (airProject in airBlock) out.append(airProject);
  }
  return out;
}

/* Champs que OpexProjectFromAir reecrit sans relire l'economie du plan :
 * planningOpcodes (airOps / N, pas opcodeScore), economicsDate, cargo.
 * budgetScore / opcodeScore / capital viennent du payload. */
function OpexAirPublishedPlanValid(payload)
{
  if (payload == null || !("economics" in payload)) return false;
  local economics = payload.economics;
  if (economics.profitAnnual <= 0 || economics.revenueAnnual <= 0 ||
      economics.capital <= 0) return false;
  local decisionEconomics = (("decisionEconomics" in payload)
      && payload.decisionEconomics != null) ? payload.decisionEconomics : economics;
  if (decisionEconomics.profitAnnual <= 0 || decisionEconomics.revenueAnnual <= 0 ||
      decisionEconomics.capital <= 0) return false;
  return true;
}

/* EB-14 : un projet deja publie ne doit jamais obtenir une date economique
 * neuve sans un nouveau calcul C121. Reevaluer seulement au debut d'une
 * nouvelle serie AIR ; les appels suivants republient le meme prefixe.
 * Copie de plan, car une erreur de calcul ne doit pas muter l'ancien projet. */
function OpexAirRepricePublishedPlan(catalog, project, lines, planningOps)
{
  if (project == null || !("payload" in project) || project.payload == null) return null;
  local plan = clone project.payload;
  if (!("siteA" in plan) || !("siteB" in plan) || !("airport" in plan)
      || !("arm" in plan) || plan.siteA == null || plan.siteB == null
      || plan.airport == null) return null;
  local choice = OpexAirCatalogChoice(catalog, plan, lines);
  if (choice == null || !("plane" in choice) || choice.plane == null
      || !("economics" in choice) || choice.economics == null) return null;
  plan.plane = choice.plane;
  plan.economics = choice.economics;
  plan.planes = choice.economics.planes;
  plan.capital = choice.economics.capital;
  if ("decisionEconomics" in plan) delete plan.decisionEconomics;
  if ("portfolioEconomics" in plan) delete plan.portfolioEconomics;
  if (("decisionEconomics" in choice) && choice.decisionEconomics != null)
    plan.decisionEconomics <- choice.decisionEconomics;
  if (("portfolioEconomics" in choice) && choice.portfolioEconomics != null)
    plan.portfolioEconomics <- choice.portfolioEconomics;
  if (("targetPlanes" in choice)) {
    if ("targetPlanes" in plan) plan.targetPlanes = choice.targetPlanes;
    else plan.targetPlanes <- choice.targetPlanes;
  }
  return OpexProjectFromAir(catalog, plan, planningOps);
}

/* Des revues successives peuvent publier le meme avion/site plusieurs fois.
 * L'identite d'une alternative doit inclure bras, sites, aeroport et moteur.
 * Le dernier plan revalue (nouveau scan) l'emporte, sans fusionner des
 * alternatives distinctes ou supprimer les projets d'autres modes. */
function OpexAirDedupPublishedBlock(airBlock)
{
  local seen = {}, reversed = [];
  for (local i = airBlock.len() - 1; i >= 0; i--) {
    local project = airBlock[i];
    local plan = (project != null && ("payload" in project)) ? project.payload : null;
    if (plan != null && ("arm" in plan) && ("airport" in plan)
        && ("plane" in plan) && ("siteA" in plan) && ("siteB" in plan)
        && plan.airport != null && plan.plane != null
        && plan.siteA != null && plan.siteB != null) {
      local identity = plan.arm + "|" + plan.siteA.anchor + "|" + plan.siteB.anchor
          + "|" + plan.airport.type + "|" + plan.plane.id
          + "|" + (("reuseA" in plan) && plan.reuseA ? 1 : 0)
          + "|" + (("reuseB" in plan) && plan.reuseB ? 1 : 0);
      if (identity in seen) continue;
      seen.rawset(identity, true);
    }
    reversed.append(project);
  }
  local distinct = [];
  for (local i = reversed.len() - 1; i >= 0; i--) distinct.append(reversed[i]);
  return distinct;
}

/* Ajouter les nouveaux plans au portefeuille. Les anciens projets AIR
 * sont reevalues au debut du scan, puis seuls leurs couts de planification
 * evoluent. Un retour null impose une reconstruction par l'appelant. */
function OpexAirPublishIncremental(owner, scanPlans, publishedCount, airOps, bestPlan)
{
  /* EB-14 : le tout premier lot d'une nouvelle revision est egalement
   * additif des qu'un portefeuille existe ; evite un rebuild multimodal
   * synchrone pour chaque nouvelle serie de paires AIR. */
  if (owner == null || scanPlans == null) return null;
  if (owner._projects == null || owner._catalog == null) return null;
  local projects = owner._projects;
  if (!("candidateGroups" in projects) || projects.candidateGroups == null) return null;
  if (!("stats" in projects) || projects.stats == null) return null;

  local catalog = owner._catalog;
  /* L'amorcage plat ne conserve aucune queue heritee. Garder les marqueurs
   * de sonde pub.prior pour les lecteurs de traces existants. */
  local spPubPrior = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.prior") : null;
  if (spPubPrior != null) OpexSpanEnd(spPubPrior);

  /* Meme denominateur que OpexBuildProjects : tous les plans du lot, y compris
   * ceux que OpexProjectFromAir refusera. */
  local spPubNew = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.new_plans") : null;
  local airOpsPerPlan = (scanPlans.len() > 0) ? airOps / scanPlans.len() : airOps;
  local added = 0;
  local reconverted = 0;
  local invalidated = 0;
  local refreshedCount = 0;
  local freshKey = null;
  local pendingNew = {};
  local newKeyOrder = [];
  local newPlans = (publishedCount < scanPlans.len()) ? scanPlans.slice(publishedCount) : [];
  foreach (plan in newPlans) {
    local created = OpexProjectFromAir(catalog, plan, airOpsPerPlan);
    if (created == null) {
      invalidated++;
      continue;
    }
    if (OPEX_AIR_FAST_PUBLISH_MODE >= 1 && !OpexAirPublishedPlanValid(created.payload)) {
      invalidated++;
      continue;
    }
    local createdKey = OpexProjectKeyFor(created);
    if (!(createdKey in pendingNew)) {
      pendingNew.rawset(createdKey, []);
      newKeyOrder.append(createdKey);
    }
    pendingNew[createdKey].append(created);
    added++;
  }
  if (spPubNew != null) OpexSpanEnd(spPubNew);

  local spPubFilter = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.filter") : null;
  local keptAir = {};
  local movedAir = {};
  local othersByKey = {};
  foreach (slotKey, entry in projects.candidateGroups) {
    local list = (typeof entry == "array") ? entry : [entry];
    local others = [];
    local kept = [];
    foreach (project in list) {
      if (project == null) continue;
      if (!(("mode" in project) && project.mode == "air")) {
        others.append(project);
        continue;
      }
      local payload = ("payload" in project) ? project.payload : null;
      /* Pas un plan aerien : le laisser en place plutot que d'appeler
       * OpexProjectFromAir sur un payload sans sites. */
      if (payload == null || !("economics" in payload) || !("siteA" in payload)
          || !("siteB" in payload) || payload.siteA == null || payload.siteB == null) {
        kept.append(project);
        continue;
      }
      {
        if (!OpexAirPublishedPlanValid(payload)) {
          invalidated++;
          continue;
        }
        if (publishedCount <= 0) {
          local repriced = OpexAirRepricePublishedPlan(catalog, project,
              owner._lines, airOpsPerPlan);
          if (repriced == null) {
            invalidated++;
            continue;
          }
          project = repriced;
        } else {
          /* Meme scan, aucune modification d'economicsDate sans C121. */
          project.planningOpcodes = airOpsPerPlan;
        }
        refreshedCount++;
        freshKey = OpexProjectKeyFor(project);
        if (freshKey == slotKey) {
          kept.append(project);
        } else {
          if (!(freshKey in movedAir)) movedAir.rawset(freshKey, []);
          movedAir[freshKey].append(project);
        }
        continue;
      }

    }
    othersByKey.rawset(slotKey, others);
    if (kept.len() > 0) keptAir.rawset(slotKey, kept);
  }
  if (spPubFilter != null) OpexSpanEnd(spPubFilter);

  local spPubPart = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.partition") : null;
  local preKeys = [];
  local postKeys = [];
  local preMark = {};
  foreach (slotKey, entry in projects.candidateGroups) {
    local hasRailRoad = false;
    local lane = othersByKey[slotKey];
    foreach (project in lane) {
      if (("mode" in project) && (project.mode == "rail" || project.mode == "road")) {
        hasRailRoad = true;
        break;
      }
    }
    local hasKept = (slotKey in keptAir);
    local hasIncoming = (slotKey in pendingNew) || (slotKey in movedAir);
    if (!OpexAirLatePriorityKey(slotKey) && (hasRailRoad || hasKept)) {
      preKeys.append(slotKey);
      preMark.rawset(slotKey, true);
    } else if (!hasIncoming && (lane.len() > 0 || hasKept)) {
      postKeys.append(slotKey);
    }
  }

  local deferred = [];
  foreach (addedKey in newKeyOrder) {
    if (addedKey in preMark) continue;
    deferred.append(addedKey);
  }
  foreach (movedKey, movedList in movedAir) {
    if (movedKey in preMark) continue;
    if (movedKey in pendingNew) continue;
    if (movedList == null) continue;
    deferred.append(movedKey);
  }
  if (spPubPart != null) OpexSpanEnd(spPubPart);

  local spPubInsert = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.insert") : null;
  local rebuilt = {};
  local emitOrder = [];
  foreach (slotKey in preKeys) emitOrder.append(slotKey);
  foreach (slotKey in deferred) emitOrder.append(slotKey);
  foreach (slotKey in postKeys) emitOrder.append(slotKey);
  foreach (slotKey in emitOrder) {
    local row = (slotKey in othersByKey) ? othersByKey[slotKey] : [];
    local airBlock = [];
    if (slotKey in keptAir) {
      foreach (project in keptAir[slotKey]) airBlock.append(project);
    }
    if (slotKey in movedAir) {
      foreach (project in movedAir[slotKey]) airBlock.append(project);
    }
    if (slotKey in pendingNew) {
      foreach (project in pendingNew[slotKey]) airBlock.append(project);
    }
    airBlock = OpexAirDedupPublishedBlock(airBlock);
    local spliced = OpexAirInsertPlanGroup(row, airBlock);
    if (spliced.len() > 0) rebuilt.rawset(slotKey, spliced);
  }
  if (spPubInsert != null) OpexSpanEnd(spPubInsert);

  local spPubStore = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.store") : null;
  local storedPlans = [];
  foreach (plan in scanPlans) storedPlans.append(plan);
  projects.candidateGroups = rebuilt;
  projects.airPlans = storedPlans;
  projects.airPlanningOpcodes = airOps;
  if (OPEX_AIR_FAST_PUBLISH_MODE >= 1) {
    projects.airOpsPerPlan <- airOpsPerPlan;
    projects.airEconomicsDate <- AIDate.GetCurrentDate();
  }
  if ("airPlan" in projects) {
    projects.airPlan = bestPlan;
  } else {
    projects.airPlan <- bestPlan;
  }
  if (spPubStore != null) OpexSpanEnd(spPubStore);
  local spPubRecount = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.recount") : null;
  OpexProjectsRecountGroups(projects);
  if (spPubRecount != null) OpexSpanEnd(spPubRecount);
  /* V158 : selection paresseuse. Si active, on pose selectionStale et differe la reelection. */
  if ("_lazyPubsYear" in owner) owner._lazyPubsYear++;
  {
    if ("selectionStale" in projects) projects.selectionStale = true;
    else projects.selectionStale <- true;
    if ("_lazyDeferredYear" in owner) owner._lazyDeferredYear++;
  }
  return { added = added, reconverted = reconverted, invalidated = invalidated,
      refreshed = refreshedCount };
}
