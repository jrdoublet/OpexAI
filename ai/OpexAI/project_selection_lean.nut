// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Loaded once, only for project_selection_lean=1. Read each quote from
// the current project, including changes made between two selections.
function OpexProjectFinanceCapitalQuoted(project)
{
  if (project == null || !("budgetCapital" in project)) return 0;
  local mode = ("mode" in project) ? project.mode : "unknown";
  local plan = ("payload" in project) ? project.payload : null;
  local actual = ("capitalIsActual" in project) && project.capitalIsActual;
  local immobilise = 0;
  if (plan != null) {
    if (!actual && ("capitalIsActual" in plan)) actual = plan.capitalIsActual;
    local econ = ("economics" in plan) ? plan.economics : null;
    if (econ != null && ("immobilise" in econ)) immobilise = econ.immobilise;
    else if ("immobilise" in plan) immobilise = plan.immobilise;
  }
  local capital;
  if (actual && plan != null && ("capital" in plan) && plan.capital > 0) capital = plan.capital;
  else if (("deltaC" in project) && project.deltaC > 0) capital = project.deltaC;
  else capital = ("capital" in project) ? project.capital : project.budgetCapital;
  local distance = ("distance" in project) ? project.distance : 0;
  return OpexEstimFinanceCapital(mode, capital, distance, actual, immobilise);
}

OpexProjectFinanceCapital = OpexProjectFinanceCapitalQuoted;

// Capture the raw minimum before the fleet adjustment used for nextCap.
// Selection has already finished, and the quote only reads project data.
// The test checks the rest of the publication against projects_selection.
function OpexProjectsStampSelectionStatsMin(stats, projects, alternatives, funded, capitalBudget, extras)
{
  if (funded.len() != 0) return OpexProjectsStampSelectionStatsBeforeMin(stats, projects, alternatives, funded, capitalBudget, extras);
  local minCap = -1;
  local nextCap = -1;
  foreach (p in alternatives) {
    local cap = OpexProjectFinanceCapital(p);
    if (minCap < 0 || cap < minCap) minCap = cap;
    if (("mode" in p) && p.mode == "fleet" && ("payload" in p) && p.payload != null
        && ("planePrice" in p.payload) && p.payload.planePrice > 0) {
      local planePrice = p.payload.planePrice;
      local want = ("want" in p.payload) ? p.payload.want : 1;
      local fitQty = (capitalBudget / planePrice).tointeger();
      if (fitQty < 0) fitQty = 0;
      if (fitQty < want) cap = (fitQty + 1) * planePrice;
    }
    if (cap > capitalBudget && (nextCap < 0 || cap < nextCap)) nextCap = cap;
  }
  stats.nextProjectCapital = nextCap;
  stats.minCapital <- minCap;
  stats.railCandidates <- (("rail" in projects) && projects.rail != null && ("candidates" in projects.rail) && projects.rail.candidates != null) ? projects.rail.candidates.len() : 0;
  stats.roadCandidates <- (("road" in projects) && projects.road != null && ("candidates" in projects.road) && projects.road.candidates != null) ? projects.road.candidates.len() : 0;
  stats.airPlansCount <- (("airPlans" in projects) && projects.airPlans != null) ? projects.airPlans.len() : 0;
  stats.waterPlansCount <- (("waterPlans" in projects) && projects.waterPlans != null) ? projects.waterPlans.len() : 0;
  if (extras != null) {
    stats.abandonFiltered <- ("abandonFiltered" in extras) ? extras.abandonFiltered : 0;
    stats.abandonedPairsCount <- ("abandonedPairsCount" in extras) ? extras.abandonedPairsCount : 0;
    stats.cacheScanned <- ("cacheScanned" in extras) ? extras.cacheScanned : 0;
    stats.cacheRetained <- ("cacheRetained" in extras) ? extras.cacheRetained : 0;
  } else {
    if (!("abandonFiltered" in stats)) stats.abandonFiltered <- 0;
    if (!("abandonedPairsCount" in stats)) stats.abandonedPairsCount <- 0;
    if (!("cacheScanned" in stats)) stats.cacheScanned <- 0;
    if (!("cacheRetained" in stats)) stats.cacheRetained <- 0;
  }
  local emptyCause = "";
  if (funded.len() == 0) {
    if (alternatives.len() == 0) {
      local cacheScanned = stats.cacheScanned;
      local cacheRetained = stats.cacheRetained;
      local abandonFiltered = stats.abandonFiltered;
      local modeC = ("modeCandidates" in stats) ? stats.modeCandidates : 0;
      if (cacheScanned > 0 && cacheRetained == 0) {
        emptyCause = (abandonFiltered > 0) ? "abandon_filtered" : "cache_exhausted";
      } else if (abandonFiltered > 0 && modeC == 0) {
        emptyCause = "abandon_filtered";
      } else if (modeC == 0) {
        emptyCause = "stage_empty";
      } else {
        emptyCause = "empty_pool";
      }
    } else if (minCap > capitalBudget) {
      emptyCause = "all_unaffordable";
    } else {
      emptyCause = "selection_empty";
    }
  }
  stats.emptyCause <- emptyCause;
}

OpexProjectsStampSelectionStatsBeforeMin <- OpexProjectsStampSelectionStats;
OpexProjectsStampSelectionStats = OpexProjectsStampSelectionStatsMin;

// Project records are plain tables. The newslot operator adds or replaces
// each field, in the same order as OpexProjectSetEarlySlotField.
// Keep the slot checks in the same order as in projects_selection.nut.
function OpexProjectRefreshEarlySlotDirect(project, state)
{
  if (project == null || state == null) return;

  local physicalClaims = 0;
  local bonusClaims = 0;
  local claimPopulation = 0;
  local townA = -1;
  local townB = -1;
  local popA = -1;
  local popB = -1;

  if (("mode" in project) && project.mode == "air" && ("payload" in project) && project.payload != null && state.servedCount < AIR_EARLY_SLOT_TARGET_TOWNS) {
    local plan = project.payload;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local claimedTowns = {};

    if (("siteA" in plan) && plan.siteA != null && ("town" in plan.siteA)) {
      townA = AITile.GetClosestTown(plan.siteA.anchor);
      if (townA < 0) townA = plan.siteA.town.id;
      if (townA >= 0 && AITown.IsValidTown(townA)) popA = AITown.GetPopulation(townA);
      if (!reuseA && popA >= AIR_EARLY_SLOT_MIN_POP
          && !(townA in state.servedTowns) && !(townA in claimedTowns)) {
        claimedTowns.rawset(townA, true);
        physicalClaims++;
        claimPopulation += popA;
      }
    }

    if (("siteB" in plan) && plan.siteB != null && ("town" in plan.siteB)) {
      townB = AITile.GetClosestTown(plan.siteB.anchor);
      if (townB < 0) townB = plan.siteB.town.id;
      if (townB >= 0 && AITown.IsValidTown(townB)) popB = AITown.GetPopulation(townB);
      if (!reuseB && popB >= AIR_EARLY_SLOT_MIN_POP
          && !(townB in state.servedTowns) && !(townB in claimedTowns)) {
        claimedTowns.rawset(townB, true);
        physicalClaims++;
        claimPopulation += popB;
      }
    }

    local remaining = AIR_EARLY_SLOT_TARGET_TOWNS - state.servedCount;
    bonusClaims = physicalClaims;
    if (bonusClaims > remaining) bonusClaims = remaining;
  }

  /* Les claims physiques decrivent ce que le chantier securisera reellement.
   * Les bonus claims sont bornes par la cible et seuls eux pilotent la prime. */
  project.earlySlotClaims <- physicalClaims;
  project.earlySlotBonusClaims <- bonusClaims;
  project.earlySlotClaimPopulation <- claimPopulation;
  project.earlySlotServedBefore <- state.servedCount;
  project.earlySlotBonusPct <- AIR_EARLY_SLOT_BONUS_PCT * bonusClaims;
  project.earlySlotTownA <- townA;
  project.earlySlotTownB <- townB;
  project.earlySlotPopA <- popA;
  project.earlySlotPopB <- popB;
}

OpexProjectRefreshEarlySlot = OpexProjectRefreshEarlySlotDirect;

function OpexProjectRefreshDefensiveSlotDirect(project, state)
{
  if (project == null || state == null) return;

  local claims = 0;
  local competitorClaims = 0;
  local ownClaims = 0;
  local newTownClaims = 0;
  local observeNewTowns = OPEX_AIR_REGIME_SHADOW_PROBE;
  local townA = -1;
  local townB = -1;
  if (("mode" in project) && project.mode == "air"
      && ("payload" in project) && project.payload != null) {
    local plan = project.payload;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local ownSecondA = ("secondAirportSlotA" in plan) && plan.secondAirportSlotA;
    local ownSecondB = ("secondAirportSlotB" in plan) && plan.secondAirportSlotB;
    local claimedTowns = {};
    local newTowns = observeNewTowns ? {} : null;

    if (("siteA" in plan) && plan.siteA != null && ("town" in plan.siteA)) {
      if (("anchor" in plan.siteA) && AIMap.IsValidTile(plan.siteA.anchor)) {
        townA = AITile.GetClosestTown(plan.siteA.anchor);
      }
      if (townA < 0) townA = plan.siteA.town.id;
      if (!reuseA && townA >= 0 && AITown.IsValidTown(townA)
          && AITown.GetPopulation(townA) >= AIR_EARLY_SLOT_MIN_POP
          && !(townA in claimedTowns)) {
        if (observeNewTowns
            && !(townA in state.servedTowns) && !(townA in newTowns)) {
          newTowns.rawset(townA, true);
          newTownClaims++;
        }
        if (ownSecondA && (townA in state.servedTowns)
            && OpexAirTownSlotsRemaining(townA, state) == 1) {
          claimedTowns.rawset(townA, true);
          claims++;
          ownClaims++;
        } else if (!(townA in state.servedTowns)
            && OpexTownHasOneAirSlotLeft(townA, state)) {
          claimedTowns.rawset(townA, true);
          claims++;
          competitorClaims++;
        }
      }
    }

    if (("siteB" in plan) && plan.siteB != null && ("town" in plan.siteB)) {
      if (("anchor" in plan.siteB) && AIMap.IsValidTile(plan.siteB.anchor)) {
        townB = AITile.GetClosestTown(plan.siteB.anchor);
      }
      if (townB < 0) townB = plan.siteB.town.id;
      if (!reuseB && townB >= 0 && AITown.IsValidTown(townB)
          && AITown.GetPopulation(townB) >= AIR_EARLY_SLOT_MIN_POP
          && !(townB in claimedTowns)) {
        if (observeNewTowns
            && !(townB in state.servedTowns) && !(townB in newTowns)) {
          newTowns.rawset(townB, true);
          newTownClaims++;
        }
        if (ownSecondB && (townB in state.servedTowns)
            && OpexAirTownSlotsRemaining(townB, state) == 1) {
          claimedTowns.rawset(townB, true);
          claims++;
          ownClaims++;
        } else if (!(townB in state.servedTowns)
            && OpexTownHasOneAirSlotLeft(townB, state)) {
          claimedTowns.rawset(townB, true);
          claims++;
          competitorClaims++;
        }
      }
    }

  }

  project.defensiveSlotClaims <- claims;
  project.defensiveCompetitorClaims <- competitorClaims;
  project.defensiveOwnClaims <- ownClaims;
  if (observeNewTowns) {
    project.defensiveNewTownClaims <- newTownClaims;
  }
  project.defensiveSlotTownA <- townA;
  project.defensiveSlotTownB <- townB;
}

OpexProjectRefreshDefensiveSlot = OpexProjectRefreshDefensiveSlotDirect;

// Same binary search and stamp checks. On project tables, direct writes
// preserve the six fields even when the candidate falls outside the top K.
// Read the next tie-break only if needed. Keep the shadow trace untouched.
function OpexProjectInsertDefensiveRanked(best, project, field, limit, applyEarlySlot = false, forceHistoric = false)
{
  if (forceHistoric || (OPEX_AIR_REGIME_SHADOW_PROBE && OPEX_AIR_REAL_REGIME == 0))
    return OpexProjectInsertDefensiveBeforeRanked(best, project, field, limit, applyEarlySlot, forceHistoric);

  local stamp = SELECT_BISECT_STAMP;
  local tier = OpexProjectDefensiveAirPriority(project);
  local score = applyEarlySlot ? OpexProjectSelectionScore(project, field) : project[field];
  local revenue = ("revenueAnnual" in project) ? project.revenueAnnual : 0;
  project._bsTier <- tier;
  project._bsScore <- score;
  project._bsRevenue <- revenue;
  project._bsField <- field;
  project._bsEarly <- applyEarlySlot;
  project._bsStamp <- stamp;

  local pos = 0;
  local hi = best.len();
  while (pos < hi) {
    local mid = (pos + hi) / 2;
    local prior = best[mid];
    if (!("_bsStamp" in prior) || prior._bsStamp != stamp
        || prior._bsField != field || prior._bsEarly != applyEarlySlot) {
      prior._bsTier <- OpexProjectDefensiveAirPriority(prior);
      prior._bsScore <- applyEarlySlot ? OpexProjectSelectionScore(prior, field) : prior[field];
      prior._bsRevenue <- ("revenueAnnual" in prior) ? prior.revenueAnnual : 0;
      prior._bsField <- field;
      prior._bsEarly <- applyEarlySlot;
      prior._bsStamp <- stamp;
    }
    local oldTier = prior._bsTier;
    if (oldTier > tier || (oldTier == tier && (prior._bsScore > score
        || (prior._bsScore == score && OpexKeepPriorRevenue(prior._bsRevenue, revenue)))))
      pos = mid + 1;
    else hi = mid;
  }
  best.insert(pos, project);
  if (best.len() > limit) {
    local dropped = best.pop();
    if (PROBE_SELECT_REJECT && limit > 1 && ("mode" in dropped) && dropped.mode == "air")
      OpexSelectRejectLogTopK(dropped, best, limit);
  }
}

OpexProjectInsertDefensiveBeforeRanked <- OpexProjectInsertDefensive;
OpexProjectInsertDefensive = OpexProjectInsertDefensiveRanked;
