// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
require("air_fleet_shadow_probe.nut");
/* Tous les appels ci-dessous sont sous R1_R3_TEST_ONLY, declare dans le module
 * de selection deja charge. Aucun nouveau membre de classe ni reglage commun. */
function OpexSelectTraceFleet(ai, project, rank, phase, reason, added = "unknown", replaced = "unknown")
{
  local entry = project.payload;
  local line = entry.line;
  local ids = "";
  local valid = 0;
  if (line != null && ("vehicles" in line)) {
    foreach (vehicle in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(vehicle) || !AIVehicle.IsPrimaryVehicle(vehicle)) continue;
      if (ids != "") ids += ",";
      ids += vehicle;
      valid++;
    }
  }
  OpexSelectTraceLog("mechanism=R1 phase=" + phase
      + " id=" + (("selectionTraceId" in project) ? project.selectionTraceId : "unknown")
      + " pass=" + SELECT_TRACE_PASS + " cycle=" + ai._taskCycle + " rank=" + rank
      + " line=" + (line != null && ("lineId" in line) ? line.lineId : -1)
      + " reason=" + reason + " want=" + entry.want
      + " base=" + (("baseVehicles" in entry) ? entry.baseVehicles : "unknown")
      + " inventory=" + (line != null && ("vehicles" in line) ? valid : "unknown")
      + " vehicles=" + (ids != "" ? ids : "none")
      + " cached=" + (line != null && ("vehCount" in line) ? line.vehCount : "unknown")
      + " added=" + added + " replaced=" + replaced + " price=" + entry.planePrice
      + " buffer=1000"
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
}

function OpexSelectTraceAir(ai, project, rank, phase, reason, before, after,
    built, threshold, finance = null, available = null, extra = "")
{
  local plan = project.payload;
  OpexSelectTraceLog("mechanism=R3 phase=" + phase + " pass=" + SELECT_TRACE_PASS
      + " cycle=" + ai._taskCycle + " rank=" + rank
      + " id=" + OpexProjectAttemptKey(project)
      + " src=" + plan.siteA.town.tile + " dst=" + plan.siteB.town.tile
      + " anchor_a=" + plan.siteA.anchor + " anchor_b=" + plan.siteB.anchor
      + " reason=" + reason + " built=" + built
      + " finance=" + (finance != null ? finance : OpexProjectFinanceCapital(project))
      + " available=" + (available != null ? available : OpexAvailableCapital())
      + " threshold=" + threshold + " bypass_before=" + (before ? 1 : 0)
      + " bypass_after=" + (after ? 1 : 0) + extra);
}

function OpexAI::_recordInvestPassAndProbe(builtCount, best, passDiscards, railSearching)
{
  if (!PROBE_INVEST_LEDGER_ENABLED) return;
  OpexInvestLedgerNotePass(builtCount, best, passDiscards, railSearching, this._projects);
  local kind = (INVEST_OPPORTUNITY_LEDGER != null) ? INVEST_OPPORTUNITY_LEDGER.lastKind : "";
  local emptyNow = (kind == "absent" || kind == "unaffordable");
  if (emptyNow && this._projects != null) {
    local curDate = AIDate.GetCurrentDate();
    local curMonth = AIDate.GetYear(curDate) * 12 + AIDate.GetMonth(curDate);
    if (this._lastBestCount > 0 || curMonth != this._lastEmptyProbeMonth) {
      this._lastEmptyProbeMonth = curMonth;
      local stage = ("generationStage" in this._projects && this._projects.generationStage != null)
          ? this._projects.generationStage : this._generationStage;
      local cargo = ("freightCargo" in this._projects && this._projects.freightCargo != null)
          ? this._projects.freightCargo : -1;
      OpexInvestLedgerRecordEmpty(this._projects, stage, cargo, this._abandonedPairs);
    }
  }
  this._lastBestCount = emptyNow ? 0 : 1;
}

function OpexAI::_recordMonthlyFunnelPass(builtCount, best, passDiscards, attempted)
{
  if (!MONTHLY_FUNNEL) return;
  local considered = -1;
  local accepted = 0;
  if (this._projects != null) {
    if (("stats" in this._projects) && this._projects.stats != null
        && ("budgetConsidered" in this._projects.stats)) {
      considered = this._projects.stats.budgetConsidered;
    }
    if (("best" in this._projects) && this._projects.best != null) {
      accepted = this._projects.best.len();
    } else if (best != null) {
      accepted = best.len();
    }
  } else if (best != null) {
    accepted = best.len();
  }
  local rejectFields = "";
  local cashRejects = 0;
  local rejectDetails = {};
  if (passDiscards != null) {
    local counts = {};
    for (local k = 0; k < passDiscards.len(); k++) {
      local reason = ("reason" in passDiscards[k]) ? passDiscards[k].reason : "unknown";
      if (reason == null || reason == "") reason = "unknown";
      if (reason in counts) counts[reason]++;
      else counts[reason] <- 1;
      if (reason == "insufficient_cash" || reason == "cash_at_build") cashRejects++;
      if ((reason == "build_failed" || reason == "plan_failed")
          && ("detail" in passDiscards[k]) && passDiscards[k].detail != null
          && passDiscards[k].detail != "") {
        local mode = ("mode" in passDiscards[k]) ? passDiscards[k].mode : "unknown";
        local detailKey = reason + "_" + mode + "_" + passDiscards[k].detail;
        if (detailKey in rejectDetails) rejectDetails[detailKey]++;
        else rejectDetails[detailKey] <- 1;
      }
      if (reason == "build_failed" && ("error" in passDiscards[k])
          && passDiscards[k].error != null && passDiscards[k].error != 0) {
        local mode = ("mode" in passDiscards[k]) ? passDiscards[k].mode : "unknown";
        local errorKey = "build_error_" + mode + "_" + passDiscards[k].error;
        if (errorKey in rejectDetails) rejectDetails[errorKey]++;
        else rejectDetails[errorKey] <- 1;
        /* en duel partage, 771 == ERR_STATION_TOO_MANY_STATIONS_IN_TOWN.
         * Pour l'air, OpenTTD rattache la limite a la ville la plus proche de l'ANCRE physique
         * de l'aeroport, pas necessairement a la ville cible du plan. task_air calcule donc
         * error_town depuis siteA/siteB.anchor. Sonde pure, sous MONTHLY_FUNNEL. */
        if (mode == "air" && passDiscards[k].error == AIStation.ERR_STATION_TOO_MANY_STATIONS_IN_TOWN
            && ("detail" in passDiscards[k])) {
          local ownAirports = ("error_own_airports" in passDiscards[k])
              ? passDiscards[k].error_own_airports : -1;
          if (ownAirports >= 0) {
            local ownKey = "build_error_air_own_airports_" + ownAirports;
            if (ownKey in rejectDetails) rejectDetails[ownKey]++;
            else rejectDetails[ownKey] <- 1;
          }
          local townTile = null;
          if (passDiscards[k].detail == "AFAIL" || passDiscards[k].detail == "PREA") {
            townTile = passDiscards[k].src;
          } else if (passDiscards[k].detail == "BFAIL" || passDiscards[k].detail == "PREB") {
            townTile = passDiscards[k].dst;
          }
          if (townTile != null) {
            local townKey = "build_error_air_town_limit_" + townTile;
            if (townKey in rejectDetails) rejectDetails[townKey]++;
            else rejectDetails[townKey] <- 1;
            local townId = ("error_town" in passDiscards[k]) ? passDiscards[k].error_town : -1;
            if (townId < 0) townId = AITile.GetClosestTown(townTile);
            if (townId >= 0) {
              local townIdKey = "build_error_air_town_id_" + townId;
              if (townIdKey in rejectDetails) rejectDetails[townIdKey]++;
              else rejectDetails[townIdKey] <- 1;
            }
          }
        }
      }
    }
    foreach (reason, n in counts) {
      rejectFields += " r_" + reason + "=" + n;
    }
    foreach (reason, n in rejectDetails) {
      rejectFields += " r_" + reason + "=" + n;
    }
  }
  local funded = attempted - cashRejects;
  if (funded < 0) funded = 0;
  OpexMonthlyFunnelLog("considered=" + considered + " accepted=" + accepted
      + " funded=" + funded + " attempted=" + attempted + " built=" + builtCount
      + rejectFields);
}

/* Purge immediate d'un projet de subvention devenu invalide dans this._projects */
function OpexAI::_purgeSubsidyFromProjects(subId)
{
  if (subId == null || subId < 0) return 0;
  if (this._projects == null) return 0;
  this._ensureSelection();
  local removed = 0;
  if (("best" in this._projects) && this._projects.best != null) {
    for (local i = this._projects.best.len() - 1; i >= 0; i--) {
      local p = this._projects.best[i];
      if (p != null && ("payload" in p) && p.payload != null &&
          ("isSubsidy" in p.payload) && p.payload.isSubsidy &&
          ("subsidyId" in p.payload) && p.payload.subsidyId == subId) {
        this._projects.best.remove(i);
        removed++;
      }
    }
  }
  if (("road" in this._projects) && this._projects.road != null &&
      ("best" in this._projects.road) && this._projects.road.best != null) {
    for (local i = this._projects.road.best.len() - 1; i >= 0; i--) {
      local p = this._projects.road.best[i];
      if (p != null && ("payload" in p) && p.payload != null &&
          ("isSubsidy" in p.payload) && p.payload.isSubsidy &&
          ("subsidyId" in p.payload) && p.payload.subsidyId == subId) {
        this._projects.road.best.remove(i);
        removed++;
      }
    }
  }
  if (("candidateGroups" in this._projects) && this._projects.candidateGroups != null) {
    local key = "subsidy|" + subId;
    if (key in this._projects.candidateGroups) {
      local entry = this._projects.candidateGroups[key];
      local count = (typeof entry == "array") ? entry.len() : (entry != null ? 1 : 0);
      delete this._projects.candidateGroups[key];
      removed += count;
    }
  }
  return removed;
}
/* une croissance de flotte est une tentative synchrone de portefeuille. */
function OpexAI::_tryBuildFleetProject(year, project, rank, discards, builtKeys = null)
{
  local pass = OPEX_FLOOR_PASS;
  local line = project != null ? project.payload.line : null;
  if (pass == null || line == null || !(line in pass.members))
    return this._buildFleetUnits(year, project, rank, discards, builtKeys);
  local before = "vehCount" in line ? line.vehCount : 0;
  local result = this._buildFleetUnits(year, project, rank, discards, builtKeys);
  local after = "vehCount" in line ? line.vehCount : 0;
  if (before != after) {
    // Rebuild on an eligibility change to keep profit additions in line order.
    if (before <= 0 || after <= 0) OPEX_FLOOR_PASS = null;
    else pass.totals[line.mode][0].vehCount += (after - before) * pass.members[line];
  }
  return result;
}

function OpexAI::_buildFleetUnits(year, project, rank, passDiscards, builtKeys = null)
{
  if (project == null) return { outcome = "no_candidate", discards = passDiscards };
  local i = rank;
  /* les gardes de refus ont deja ete franchies en mode a blanc ; il ne reste que le
   * test de tresorerie du portefeuille, sans droit de tirage anticipe. */
  local entry = project.payload;
  local line = entry.line;
  if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceFleet(this, project, i, "execute", "entry");
  /* un projet flotte peut devenir stale entre son calcul (ou un cache portefeuille)
   * et son execution. Revalider ici, au dernier site avant OpexAirAddPlane, garantit qu'aucun
   * capital n'est depense sur une ligne qui a entre-temps commence sa liquidation. */
  if (line == null || (("scrapping" in line) && line.scrapping)) {
    if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceFleet(this, project, i, "result", "line_scrapping", 0, 0);
    if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) {
      passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst,
                            reason = "line_scrapping", extra = "" });
    }
    if (DECISION_LOG) {
      OpexDecide("FLEET_PROJECT", "action=refuse line="
                 + ((line != null && ("lineId" in line)) ? line.lineId : -1)
                 + " reason=scrapping");
    }
    return { outcome = "rejected", discards = passDiscards };
  }
  /* une autre tranche/copie de ce besoin peut avoir deja ete executee.
   * Refuser le snapshot caduc plutot que financer deux fois sa demande. */
  local liveCount = ("vehCount" in line) ? line.vehCount : line.vehicles.len();
  if (("baseVehicles" in entry) && liveCount != entry.baseVehicles) {
    if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceFleet(this, project, i, "result", "fleet_stale", 0, 0);
    if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
      passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst,
                            reason = "fleet_stale", extra = "" });
    return { outcome = "rejected", discards = passDiscards };
  }
  /* air_mail_planes : un avion postal ajoute depuis le calcul occupe un creneau du plafond. */
  local mailPlanes = OpexAirMailCount(line);
  local mailRoutes = mailPlanes > 0 ? OpexAirBuildRoutesIndex(this._lines) : null;
  local mailCap = mailPlanes > 0 ? OpexAirCadenceCap(line, this._catalog, this._lines, mailRoutes) : 0;
  if (mailPlanes > 0 && liveCount + mailPlanes >= mailCap) {
    /* Le portefeuille a retenu ce renfort pax : demander la vente d'un postal. */
    OpexAirMailPaxBlocked(line, this._catalog, mailRoutes, liveCount, mailCap);
    if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
      passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst,
                            reason = "air_mail_cap", extra = "" });
    return { outcome = "rejected", discards = passDiscards };
  }
  /* Le projet peut attendre dans le vivier. Reprendre le rendement marginal
   * du prochain avion avec la flotte, la concurrence et le prix courants,
   * avant tout debit. Aucun achat sur une estimation devenue obsolete. */
  local crashReplacement = "crashEngine" in entry;
  if (crashReplacement && !OpexAirCrashStillFundable(this, line, entry, mailPlanes, liveCount))
    return { outcome = "rejected", discards = passDiscards };
  if (("marginalFleetSize" in entry)) {
    local liveIndex = OpexAirBuildRoutesIndex(this._lines);
    local currentMargin = OpexAirMarginalNextPlane(line, this._catalog, liveCount,
        OpexAirHubNeighbourCount(line, liveIndex));
    if (currentMargin == null || currentMargin.engine != entry.marginalAircraftEngine
        || currentMargin.price != entry.planePrice
        || currentMargin.profit != entry.marginalAirProfit
        || currentMargin.revenue != entry.marginalRevenueGain
        || currentMargin.running != entry.marginalRunningCost
        || currentMargin.amort != entry.marginalAmortization) {
      if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
        passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst,
                              reason = "fleet_marginal_stale", extra = "" });
      return { outcome = "rejected", discards = passDiscards };
    }
  }
  /* A listed fleet project can outlive its load observation: revalidate at purchase. */
  /* Revalidation au dernier instant : projet cache, nouvelle fenetre de mesure du trafic,
   * changement d'avion ou disparition de la preuve ne doivent pas produire
   * un veto base sur un ancien instantane. Inconnu = comportement historique. */
  local need = entry.planePrice;
  /* Une rame a pu engager sa reserve depuis la selection. */
  local money = OpexAvailableCapital();
  if (money < need) {
    if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceFleet(this, project, i, "result", "insufficient_cash", 0, 0);
    if (PROBE_CHRONOLOGY_ENABLED) this._logDedupedCashRefusal("fleet", i, project.capital, project.profitAnnual, project.roi, project.src, project.dst, need, money);
    if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst, reason = "insufficient_cash", extra = "" });
    return { outcome = "rejected", discards = passDiscards };
  }
  local plannedFull = ("capital" in project && project.capital > 0)
      ? project.capital : (entry.planePrice * entry.want);
  local costs = null;
  if (PROBE_INVEST_LEDGER_ENABLED) {
    costs = AIAccounting();
    // Save peut lire le debit en cours sans prolonger la vie du compteur.
    ::OPEX_AIR_FLEET_ACCOUNT = costs.weakref();
  }
  local planesBeforeGrowth = ("vehCount" in line) ? line.vehCount
      : (("vehicles" in line) ? line.vehicles.len() : 0);
  local trackMarginalGrowth = ("targetAirPlanes" in line)
      && line.targetAirPlanes > planesBeforeGrowth
      && ("lastProfit" in line) && ("lastRevenue" in line);
  local profitBeforeGrowthGBP = trackMarginalGrowth ? line.lastProfit : 0;
  local revenueBeforeGrowthGBP = trackMarginalGrowth ? line.lastRevenue : 0;
  local added = 0;
  /* Un REPLACE consomme un achat mais ne fait pas croitre la flotte :
   * compte separe, aligne sur task_air.nut (pas de added). */
  local replaced = 0;
  /* Sonde passive uniquement si probes bit 23, apres les gardes de caisse
   * et juste avant l'achat (pas de selection/revalidation supplementaire). */
  local fleetShadowEvent = OPEX_AIR_FLEET_SHADOW_PROBE
      ? OpexAirFleetShadowBefore(this, "reinforce", line.lineId, entry.planePrice,
                        project, i, -1, -1, builtKeys) : null;
  if (fleetShadowEvent != null) OpexAirFleetShadowReady(fleetShadowEvent);
  // Le meme achat publie les identifiants, les compteurs et la marge.
  if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
  for (local k = 0; k < entry.want; k++) {
    /* The revalidated marginal quote explicitly names its live engine. */
    local locked = ("marginalAircraftEngine" in entry) ? entry.marginalAircraftEngine : null;
    local grown = OpexAirBuyFleetUnit(this, line, entry, locked);
    if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceLog("mechanism=R1 phase=api_result id="
        + (("selectionTraceId" in project) ? project.selectionTraceId : "unknown")
        + " pass=" + SELECT_TRACE_PASS + " cycle=" + this._taskCycle + " rank=" + i
        + " unit=" + k + " added=" + grown.added
        + " reason=" + (("reason" in grown) ? grown.reason : "unknown"));
    if (("reason" in grown) && (grown.reason == "REEEQUIP_WAIT" || grown.reason == "REPLACE" || grown.reason == "REEEQUIP_FAIL" || grown.reason == "REEEQUIP_ABORT")) {
      if (grown.reason == "REPLACE" && ("vehCount" in grown)) {
        line.vehCount <- grown.vehCount;
        line.trains = grown.vehCount;
        replaced += 1;
      }
      break;
    }
    if (grown.added <= 0) break;
    if (DECISION_LOG && line.vehicles.len() > 0) {
      local delivered = line.vehicles.top();
      if (AIVehicle.IsValidVehicle(delivered)) OpexDecide("AIR_FLEET_DELIVERY",
          "line=" + line.lineId + " veh=" + delivered + " engine=" + AIVehicle.GetEngineType(delivered)
          + " planes=" + line.vehicles.len() + " crash=" + ("crashEngine" in entry));
    }
    added += grown.added;
    local haveNow = (("vehCount" in line) ? line.vehCount : 0) + grown.added;
    line.vehCount <- haveNow;
    line.trains = haveNow;
    if (k + 1 < entry.want && OpexAvailableCapital() < need) break;
  }
  local actual = (costs != null) ? costs.GetCosts() : 0;
  if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceFleet(this, project, i, "result",
      added + replaced > 0 ? "built" : "fleet_grow_failed", added, replaced);
  if (added + replaced <= 0) {
    if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "failed", added, replaced);
    if (PROBE_INVEST_LEDGER_ENABLED) OpexInvestLedgerRecordSpend("fleet", plannedFull, actual, false);
    if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) {
      passDiscards.append({ rank = i, mode = "fleet", src = project.src, dst = project.dst, reason = "fleet_grow_failed", extra = "" });
    }
    return { outcome = "rejected", discards = passDiscards };
  }
  if (fleetShadowEvent != null) OpexAirFleetShadowAfter(fleetShadowEvent, "built", added, replaced);
  if (added > 0 || replaced > 0) {
    local plannedAdded = entry.planePrice * (added + replaced);
    OpexRecordCapexSpend("air", "vehBuy", plannedAdded);
  }
  if (PROBE_INVEST_LEDGER_ENABLED) {
    local plannedAdded = entry.planePrice * (added + replaced);
    if (plannedAdded > plannedFull) plannedAdded = plannedFull;
    OpexInvestLedgerRecordSpend("fleet", plannedAdded, actual, true);
    local missed = plannedFull - plannedAdded;
    if (missed > 0) OpexInvestLedgerRecordSpend("fleet", missed, 0, false);
  }

  // The purchase can finish in a later year than the project pass.
  line.lastAirFleetDate <- AIDate.GetCurrentDate();
  year = AIDate.GetYear(line.lastAirFleetDate);
  line.lastAirFleetYear <- year;
  if (!crashReplacement && trackMarginalGrowth && line.vehCount > planesBeforeGrowth) {
    line.profitBeforeAirGrowth <- profitBeforeGrowthGBP;
    line.revenueBeforeAirGrowth <- revenueBeforeGrowthGBP;
    line.planesBeforeAirGrowth <- planesBeforeGrowth;
    /* task_report(year) publie le profit de year-1. Un renfort pose pendant
     * year ne dispose donc d'une annee civile complete post-renfort qu'au
     * report year+2. */
    line.airGrowthReviewYear <- year + 2;
  }
  if (PROBE_CHRONOLOGY_ENABLED) {
    OpexLogChronologyProbe("phase=fleet_built mode=air line=" + line.lineId
        + " added=" + added + " total=" + line.vehCount + " want=" + entry.want
        + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
  }
  if (DECISION_LOG) {
    OpexDecide("FLEET_PROJECT", "action=grow line=" + line.lineId + " added=" + added
               + " want=" + entry.want + " price=" + entry.planePrice
               + " profit=" + project.profitAnnual + " roi=" + project.roi
               + (("marginalAirSource" in project) ? " marginal_air_source=" + project.marginalAirSource
                  + " profit_per_plane=" + project.modeledProfitPerPlane : ""));
  }
  if (OpexProbeText()) {
    OpexDiagLog("[FLEET_PROJECT] line=" + line.lineId + " added=" + added + " replaced=" + replaced);
  }
  return { outcome = "built", discards = passDiscards };
}

/* conserve, par cle stable, le premier jour de la fenetre courante ou un projet du
 * vivier est financable. La table neuve purge les projets sortis du vivier et borne la memoire.
 *
 * chaque valeur est desormais une table {since, topSince, turns, topTurns} au lieu
 * d'une date seule, pour separer les trois causes du delai (cadence / file par rang /
 * concurrence caisse) :
 *   - since    : date du premier jour financable (comportement d'origine, inchange) ;
 *   - topSince : date du premier jour ou ce projet etait le MEILLEUR projet financable, i.e. le
 *                premier du classement best du portefeuille (indice le plus bas) dont capital <= available ;
 *                -1 tant qu'il ne l'a jamais ete. Meme definition que bestRank du suivi des recherches
 *                (PROBE_RAIL_DOMINATION) : rester comparable entre les deux sondes ;
 *   - turns / topTurns : nombre de dispatches de la tache `projects` observes depuis since /
 *                topSince. Incrementes uniquement quand isProjectsTurn est vrai, pour ne compter
 *                que les tours de `projects` et pas l'appel fait depuis la tache `catalog`
 *                (qui, lui, ne fait qu'horodater since/topSince avant le premier tour utile).
 *
 * capital : optionnel. L'appelant du site de dispatch de `projects` a deja calcule
 * OpexAvailableCapital() pour sa propre ligne de journal (capital=) ; le lui laisser passer evite
 * de le recalculer ici. L'appel depuis la tache `catalog` (qui n'emet aucun log) continue de le
 * calculer lui-meme en laissant capital a null. */
function OpexAI::_stampProjectsFinanceable(capital = null, isProjectsTurn = false)
{
  if (!PROBE_PROJECTS_CADENCE) return 0;
  local available = (capital != null) ? capital : OpexAvailableCapital();
  local date = AIDate.GetCurrentDate();
  local stamped = {};
  local topFound = false;
  if (this._projects != null && this._projects.best != null) {
    local limit = this._projects.best.len() < 64 ? this._projects.best.len() : 64;
    for (local i = 0; i < limit; i++) {
      local project = this._projects.best[i];
      if (project == null || project.capital > available) continue;
      local isTop = !topFound;
      topFound = true;
      local key = OpexProjectAttemptKey(project);
      local prev = (key in this._fundableSinceByProject) ? this._fundableSinceByProject[key] : null;
      local since = (prev != null) ? prev.since : date;
      local topSince = (prev != null) ? prev.topSince : -1;
      if (isTop && topSince == -1) topSince = date;
      local turns = (prev != null) ? prev.turns : 0;
      local topTurns = (prev != null) ? prev.topTurns : 0;
      if (isProjectsTurn) {
        turns++;
        if (isTop) topTurns++;
      }
      stamped[key] <- { since = since, topSince = topSince, turns = turns, topTurns = topTurns };
    }
  }
  this._fundableSinceByProject = stamped;
  return stamped.len();
}

/* Classement parallele : projet encore finance et constructible, mais uniquement
 * sous la sonde et en retournant le projet/rang pour expliquer la decision locale.
 * Aucun scan carte : au plus PROJECT_TOP_K projets deja finances et leurs ancres
 * physiques deja calculees. */
function OpexAirThreatFundedMatch(projects, lines, townId)
{
  if (!OPEX_AIR_THREAT_PROBE || projects == null || !("best" in projects)
      || projects.best == null || lines == null) return null;
  local limit = projects.best.len() < PROJECT_TOP_K ? projects.best.len() : PROJECT_TOP_K;
  for (local i = 0; i < limit; i++) {
    local project = projects.best[i];
    if (project == null || !("mode" in project) || project.mode != "air") continue;
    if (!("profitAnnual" in project) || project.profitAnnual <= 0) continue;
    if (OpexProjectFinanceCapital(project) > OpexAvailableCapital()) continue;
    if (!("payload" in project) || project.payload == null) continue;
    local plan = project.payload;
    if (!("siteA" in plan) || plan.siteA == null || !("siteB" in plan) || plan.siteB == null) continue;
    if (!OpexAirBatchPlanStillLive(plan, lines)) continue;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local hits = (!reuseA && ("anchor" in plan.siteA)
        && OpexAirSlotTownId(plan.siteA.anchor) == townId)
        || (!reuseB && ("anchor" in plan.siteB)
        && OpexAirSlotTownId(plan.siteB.anchor) == townId);
    if (hits) return { project = project, rank = i };
  }
  return null;
}

function OpexAirThreatLog(fields)
{
  if (!OPEX_AIR_THREAT_PROBE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("C1224_THREAT date=" + date + " " + fields);
}

function OpexAirThreatRegister(ai, townId, previous)
{
  if (!OPEX_AIR_THREAT_PROBE || ai == null || townId < 0) return;
  if (townId in OPEX_AIR_THREAT_WATCH) return;
  local match = OpexAirThreatFundedMatch(ai._projects, ai._lines, townId);
  local head = (ai._projects != null && ("best" in ai._projects)
      && ai._projects.best != null && ai._projects.best.len() > 0)
      ? ai._projects.best[0] : null;
  local rank = match != null ? match.rank : -1;
  local project = match != null ? match.project : null;
  local projectKey = project != null ? OpexProjectAttemptKey(project) : "none";
  local blocker = (rank > 0) ? head : null;
  local blockerKey = blocker != null ? OpexProjectAttemptKey(blocker) : "none";
  local blockerMode = (blocker != null && ("mode" in blocker)) ? blocker.mode : "none";
  local projectScore = (project != null && ("fundScore" in project)) ? project.fundScore : 0.0;
  local blockerScore = (blocker != null && ("fundScore" in blocker)) ? blocker.fundScore : 0.0;
  local finance = project != null ? OpexProjectFinanceCapital(project) : -1;
  local today = AIDate.GetCurrentDate();
  OPEX_AIR_THREAT_SEQ++;
  OPEX_AIR_THREAT_WATCH.rawset(townId, {
    seq = OPEX_AIR_THREAT_SEQ,
    detected = today,
    rank = rank,
    projectKey = projectKey,
    blockerKey = blockerKey,
    blockerMode = blockerMode,
    funded = match != null,
    attempts = 0,
  });
  OpexAirThreatLog("phase=detected seq=" + OPEX_AIR_THREAT_SEQ
      + " town=" + townId + " previous=" + previous + " remaining=1"
      + " funded=" + (match != null ? 1 : 0) + " rank=" + rank
      + " project=" + projectKey + " finance=" + finance
      + " available=" + OpexAvailableCapital() + " project_score=" + projectScore
      + " blocker_mode=" + blockerMode + " blocker=" + blockerKey
      + " blocker_score=" + blockerScore);
}

/* La menace peut preceder la regeneration reactive qui cree le projet actionnable.
 * Rejouer seulement PROJECT_TOP_K permet de dater cette transition sans scan
 * carte/site/moteur et sans modifier l'ordre du portefeuille. */
function OpexAirThreatRefreshFunded(ai, townId)
{
  if (!OPEX_AIR_THREAT_PROBE || ai == null || !(townId in OPEX_AIR_THREAT_WATCH)) return;
  local watch = OPEX_AIR_THREAT_WATCH[townId];
  if (watch.funded) return;
  local match = OpexAirThreatFundedMatch(ai._projects, ai._lines, townId);
  if (match == null) return;
  local project = match.project;
  local head = (ai._projects != null && ("best" in ai._projects)
      && ai._projects.best != null && ai._projects.best.len() > 0)
      ? ai._projects.best[0] : null;
  local blocker = match.rank > 0 ? head : null;
  watch.funded = true;
  watch.rank = match.rank;
  watch.projectKey = OpexProjectAttemptKey(project);
  watch.blockerKey = blocker != null ? OpexProjectAttemptKey(blocker) : "none";
  watch.blockerMode = (blocker != null && ("mode" in blocker)) ? blocker.mode : "none";
  local today = AIDate.GetCurrentDate();
  OpexAirThreatLog("phase=funded seq=" + watch.seq + " town=" + townId
      + " days=" + (today - watch.detected) + " rank=" + match.rank
      + " project=" + watch.projectKey + " finance=" + OpexProjectFinanceCapital(project)
      + " available=" + OpexAvailableCapital()
      + " project_score=" + (("fundScore" in project) ? project.fundScore : 0.0)
      + " blocker_mode=" + watch.blockerMode + " blocker=" + watch.blockerKey
      + " blocker_score=" + ((blocker != null && ("fundScore" in blocker)) ? blocker.fundScore : 0.0));
}

function OpexAirThreatClose(townId, previous, ownPresent, ownCount)
{
  if (!OPEX_AIR_THREAT_PROBE || !(townId in OPEX_AIR_THREAT_WATCH)) return;
  local watch = OPEX_AIR_THREAT_WATCH[townId];
  local today = AIDate.GetCurrentDate();
  local claimed = (previous == 11) ? (ownCount >= 2) : ownPresent;
  OpexAirThreatLog("phase=closed seq=" + watch.seq + " town=" + townId
      + " result=" + (claimed ? "opex_claimed" : "competitor_monopoly")
      + " previous=" + previous + " remaining=0 own=" + (ownPresent ? 1 : 0)
      + " days=" + (today - watch.detected) + " funded=" + (watch.funded ? 1 : 0)
      + " rank=" + watch.rank + " project=" + watch.projectKey
      + " attempts=" + watch.attempts + " retries=0"
      + " blocker_mode=" + watch.blockerMode + " blocker=" + watch.blockerKey);
  delete OPEX_AIR_THREAT_WATCH[townId];
}

function OpexAirThreatCancel(townId, reason)
{
  if (!OPEX_AIR_THREAT_PROBE || !(townId in OPEX_AIR_THREAT_WATCH)) return;
  local watch = OPEX_AIR_THREAT_WATCH[townId];
  local today = AIDate.GetCurrentDate();
  OpexAirThreatLog("phase=closed seq=" + watch.seq + " town=" + townId
      + " result=" + reason + " days=" + (today - watch.detected)
      + " funded=" + (watch.funded ? 1 : 0) + " rank=" + watch.rank
      + " attempts=" + watch.attempts + " retries=0 project=" + watch.projectKey
      + " blocker_mode=" + watch.blockerMode + " blocker=" + watch.blockerKey);
  delete OPEX_AIR_THREAT_WATCH[townId];
}

function OpexAirThreatProjectTowns(project)
{
  local towns = [];
  if (!OPEX_AIR_THREAT_PROBE || project == null || !("mode" in project)
      || project.mode != "air" || !("payload" in project) || project.payload == null) return towns;
  local plan = project.payload;
  local reuseA = ("reuseA" in plan) && plan.reuseA;
  local reuseB = ("reuseB" in plan) && plan.reuseB;
  if (("siteA" in plan) && plan.siteA != null && !reuseA
      && ("anchor" in plan.siteA)) {
    local townA = OpexAirSlotTownId(plan.siteA.anchor);
    if (townA in OPEX_AIR_THREAT_WATCH) towns.append(townA);
  }
  if (("siteB" in plan) && plan.siteB != null && !reuseB
      && ("anchor" in plan.siteB)) {
    local townB = OpexAirSlotTownId(plan.siteB.anchor);
    if (townB in OPEX_AIR_THREAT_WATCH) {
      local duplicate = false;
      foreach (id in towns) if (id == townB) duplicate = true;
      if (!duplicate) towns.append(townB);
    }
  }
  return towns;
}

function OpexAirThreatNoteAttempt(project, rank, builtBefore)
{
  if (!OPEX_AIR_THREAT_PROBE) return;
  local towns = OpexAirThreatProjectTowns(project);
  foreach (townId in towns) {
    local watch = OPEX_AIR_THREAT_WATCH[townId];
    watch.attempts++;
    OpexAirThreatLog("phase=attempt seq=" + watch.seq + " town=" + townId
        + " rank=" + rank + " built_before=" + builtBefore
        + " attempt=" + watch.attempts + " project=" + OpexProjectAttemptKey(project)
        + " finance=" + OpexProjectFinanceCapital(project)
        + " available=" + OpexAvailableCapital());
  }
}

function OpexAirThreatNoteOutcome(project, rank, attempt)
{
  if (!OPEX_AIR_THREAT_PROBE) return;
  local reason = "none";
  local detail = "";
  local error = 0;
  if (("discards" in attempt) && attempt.discards != null) {
    for (local i = attempt.discards.len() - 1; i >= 0; i--) {
      local discard = attempt.discards[i];
      if (discard == null || !("mode" in discard) || discard.mode != "air"
          || !("rank" in discard) || discard.rank != rank) continue;
      reason = ("reason" in discard) ? discard.reason : "unknown";
      detail = ("detail" in discard) ? discard.detail : "";
      error = ("error" in discard) ? discard.error : 0;
      break;
    }
  }
  local towns = OpexAirThreatProjectTowns(project);
  foreach (townId in towns) {
    local watch = OPEX_AIR_THREAT_WATCH[townId];
    OpexAirThreatLog("phase=outcome seq=" + watch.seq + " town=" + townId
      + " rank=" + rank + " outcome=" + attempt.outcome
        + " reason=" + reason + " detail=" + detail + " error=" + error
        + " project=" + OpexProjectAttemptKey(project)
        + " available=" + OpexAvailableCapital());
  }
}

/* Trace rare, commune aux deux bras, independante des sondes portefeuille
 * couteuses. --script-debug permet de collecter les intentions et les
 * suppressions ; aucune nouvelle horloge, file ou donnee de Save/Load. */
function OpexAirSlotReactionLog(townId, action)
{
  if (!OpexProbeText()) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
      + AIDate.GetDayOfMonth(date) + " C83_REACTION enabled=1"
      + " town=" + townId + " action=" + action);
}

/* equivalent d'un evenement "un concurrent vient de prendre le premier
 * slot", absent de NoAI. On ne surveille que les K grandes villes early-slot et
 * GetAllowedNoise est O(1). Le cache encode (slots restants + 10 si Opex y est
 * deja present), afin de reagir aussi si notre aeroport disparait alors que le
 * total reste a un slot. La regeneration reactive est ciblee sur UNE ville et sa cle
 * reactive assure la coalescence. */
function OpexAI::_watchAirSlotTransitions()
{
  if (this._catalog == null || !OpexAirSlotSignalEnabled()) return 0;
  if (this._watchedAirportSlots == null || typeof this._watchedAirportSlots != "table") {
    this._watchedAirportSlots = {};
  }

  local enqueued = 0;
  local watched = OpexAirWatchTownSlots(this._catalog.towns);
  local watchedIds = {};
  /* "present" doit signifier qu'Opex occupe physiquement un slot de
   * CETTE ville, pas seulement qu'une origine commerciale de ligne est proche.
   * OpexAirTownServed() est volontairement plus large (<15 Manhattan autour des
   * originA/B) et peut donc masquer a tort l'arrivee du premier aeroport adverse.
   * Construire l'ensemble une fois par passage garde le cout O(nb aeroports),
   * au lieu de reparcourir toutes les lignes pour chacune des K villes suivies. */
  local ownAirportTowns = {};
  local ownAirports = AIStationList(AIStation.STATION_AIRPORT);
  for (local st = ownAirports.Begin(); !ownAirports.IsEnd(); st = ownAirports.Next()) {
    local ownLoc = AIStation.GetLocation(st);
    local ownTownId = AIMap.IsValidTile(ownLoc) ? AITile.GetClosestTown(ownLoc) : -1;
    if (ownTownId >= 0 && AITown.IsValidTown(ownTownId)) ownAirportTowns.rawset(ownTownId, true);
  }
  foreach (town in watched) {
    watchedIds.rawset(town.id, true);
    local remaining = AITown.GetAllowedNoise(town.id);
    local ownPresent = town.id in ownAirportTowns;
    local state = remaining + (ownPresent ? 10 : 0);
    local previous = (town.id in this._watchedAirportSlots) ? this._watchedAirportSlots[town.id] : 2;
    this._watchedAirportSlots.rawset(town.id, state);

    if (previous == 1 && remaining > 1) OpexAirThreatCancel(town.id, "threat_cleared");
    else if (previous == 1 && ownPresent && remaining > 0) OpexAirThreatCancel(town.id, "opex_served");

    if (previous == 1 && remaining == 0 && PROBE_AIR_SLOT_INTERCEPT) {
      OpexLogAirSlotEvent("phase=" + (ownPresent ? "air_slot_claimed" : "air_slot_lost")
          + " town=" + town.id + " previous=1 remaining=0 own=" + (ownPresent ? 1 : 0));
    } else if (PROBE_AIR_SLOT_INTERCEPT && remaining == 0 && (previous == 11 || previous == 2)) {
      local ownCount = ownPresent ? 1 : 0;
      if (previous == 11) {
        local closureCounts = OpexAirOwnSlotTownCounts();
        ownCount = (town.id in closureCounts) ? closureCounts[town.id] : 0;
      }
      local claimed = (previous == 11) ? (ownCount >= 2) : ownPresent;
      local jump = (previous == 2) ? " jump=1" : "";
      OpexLogAirSlotEvent("phase=" + (claimed ? "air_slot_claimed" : "air_slot_lost")
          + " town=" + town.id + " previous=" + previous + " remaining=0 own=" + (ownPresent ? 1 : 0) + jump);
    }

    if (remaining == 0 && (previous == 1 || previous == 11 || previous == 2)) {
      local ownCountForThreat = ownPresent ? 1 : 0;
      if (previous == 11) {
        local threatClosureCounts = OpexAirOwnSlotTownCounts();
        ownCountForThreat = (town.id in threatClosureCounts) ? threatClosureCounts[town.id] : 0;
      }
      OpexAirThreatClose(town.id, previous, ownPresent, ownCountForThreat);
    }

    if (state == 1) {
      OpexAirThreatRegister(this, town.id, previous);
      OpexAirThreatRefreshFunded(this, town.id);
    }
    if (state != 1 || previous == 1) continue;
    local alreadyFunded = false;
    if (this._projects != null && ("best" in this._projects) && this._projects.best != null) {
      local limit = this._projects.best.len() < PROJECT_TOP_K ? this._projects.best.len() : PROJECT_TOP_K;
      for (local i = 0; i < limit; i++) {
        local project = this._projects.best[i];
        if (project == null || !("mode" in project) || project.mode != "air") continue;
        if (!("profitAnnual" in project) || project.profitAnnual <= 0) continue;
        if (OpexProjectFinanceCapital(project) > OpexAvailableCapital()) continue;
        if (OpexProjectTouchesEntity(project, "town", town.id)) {
          alreadyFunded = true;
          break;
        }
      }
    }
    if (alreadyFunded) {
      if (PROBE_AIR_SLOT_INTERCEPT) {
        OpexLogAirSlotEvent("phase=air_slot_watch town=" + town.id
            + " previous=" + previous + " remaining=1 action=already_funded");
      }
      continue;
    }
    if (this._enqueueEntityRefresh(["air"], "town", town.id, true, "air_slot_race")) {
      OpexAirSlotReactionLog(town.id, "enqueued");
      enqueued++;
      if (PROBE_AIR_SLOT_INTERCEPT) {
        OpexLogAirSlotEvent("phase=air_slot_watch town=" + town.id
            + " previous=" + previous + " remaining=1 action=targeted_regen");
      }
    } else {
      OpexAirSlotReactionLog(town.id, "enqueue_failed");
      if (PROBE_AIR_SLOT_INTERCEPT) {
        OpexLogAirSlotEvent("phase=air_slot_watch town=" + town.id
            + " previous=" + previous + " remaining=1 action=enqueue_failed");
      }
    }
  }
  /* Une ville sortie du top K ne doit pas conserver une transition ancienne. */
  local departed = [];
  foreach (townId, state in this._watchedAirportSlots) {
    if (!(townId in watchedIds)) departed.append(townId);
  }
  foreach (townId in departed) {
    OpexAirThreatCancel(townId, "left_top_k");
    delete this._watchedAirportSlots[townId];
  }
  return enqueued;
}

/* journalisation passive d'une tentative de construction d'un projet. */
function OpexAirSlotLogBuildAttempt(year, rank, mode, project, attempt, passDiscards, discardsLenBefore)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  local outcome = (attempt != null && ("outcome" in attempt)) ? attempt.outcome : "-";
  local reason = "-";
  local detail = "-";
  local error = "-";
  if (passDiscards != null && passDiscards.len() > discardsLenBefore) {
    local lastEntry = passDiscards[passDiscards.len() - 1];
    if (("reason" in lastEntry) && lastEntry.reason != null && lastEntry.reason != "") {
      reason = lastEntry.reason;
    }
    /* Code du constructeur (PREA, AFAIL...) et erreur de l'API, quand l'entree les porte. */
    if (("detail" in lastEntry) && lastEntry.detail != null && lastEntry.detail != "") detail = lastEntry.detail;
    if (("error" in lastEntry) && lastEntry.error != null) error = lastEntry.error;
  } else if (attempt != null && ("reason" in attempt) && attempt.reason != null && attempt.reason != "") {
    reason = attempt.reason;
  }
  local towns = OpexAirSlotProjectTowns(project);
  local pP = (project != null && ("profitAnnual" in project)) ? project.profitAnnual : 0;
  local pC = (project != null) ? OpexProjectFinanceCapital(project) : 0;
  local fields = "year=" + year + " rank=" + rank + " mode=" + mode
               + " townA=" + towns.townA + " townB=" + towns.townB
               + " indA=" + towns.indA + " indB=" + towns.indB
               + " P=" + pP + " C=" + pC
               + " outcome=" + outcome + " reason=" + reason
               + " detail=" + detail + " error=" + error;
  OpexLogAirSlotProbe("C78_BUILD", fields);
}

/* seuls les modes qui ouvrent une ligne sont eligibles. La liste
 * explicite evite qu'un futur mode de maintenance beneficie du bypass par defaut. */
function OpexChainBypassIsLineOpening(project)
{
  if (project == null || !("mode" in project)) return false;
  return project.mode == "air" || project.mode == "rail"
      || project.mode == "road" || project.mode == "water";
}

/* helpers extraits de _tryBuildProjects, sans changement de comportement.
 * Les etats de passe restent des locaux de l'orchestrateur, passes explicitement. */

/* Rang d'une cle de tentative dans le portefeuille courant, -1 si absente. */
function OpexAI::_projectsRankOfAttemptKey(key)
{
  if (this._projects != null && this._projects.best != null) {
    for (local i = 0; i < this._projects.best.len(); i++) {
      local project = this._projects.best[i];
      if (project != null && OpexProjectAttemptKey(project) == key) return i;
    }
  }
  return -1;
}

/* entry porte since/topSince/turns/topTurns (voir _stampProjectsFinanceable) au lieu
 * d'une date seule, pour separer cadence, file d'attente par rang et concurrence caisse.
 * L'appelant garde PROBE_PROJECTS_CADENCE. */
function OpexAI::_logProjectBuildLatency(key, mode, rank, railSearchFlag)
{
  local entry = (key in this._fundableSinceByProject) ? this._fundableSinceByProject[key] : null;
  local daysSinceFinanceable = (entry != null)
      ? AIDate.GetCurrentDate() - entry.since : -1;
  local daysSinceTop = (entry != null && entry.topSince != -1)
      ? AIDate.GetCurrentDate() - entry.topSince : -1;
  local turnsSinceFinanceable = (entry != null) ? entry.turns : -1;
  local turnsSinceTop = (entry != null && entry.topSince != -1) ? entry.topTurns : -1;
  OpexLogProjectsCadenceProbe("phase=built mode=" + mode + " rank=" + rank
      + " days_since_financeable=" + daysSinceFinanceable + " days_since_top=" + daysSinceTop
      + " turns_since_financeable=" + turnsSinceFinanceable + " turns_since_top=" + turnsSinceTop
      + " rail_search=" + railSearchFlag + " capital_after=" + OpexAvailableCapital());
}

/* Traitement commun apres succes d'un projet du portefeuille (fleet/air/road/rail/water) :
 * journaux de cadence et de caisse puis suivi des seuils. builtCount++ et l'arret du batch restent dans la
 * boucle appelante (break/continue non deplaces). Appele une fois par construction. */
function OpexAI::_recordPortfolioProjectBuilt(project, rank, builtProjectKeys, projectsBuiltThisPass)
{
  if (DECISION_LOG && project != null && project.mode == "rail")
    OpexAsyncLogBandProject(project, "built", rank, this._nextLineId - 1);
  /* Diagnostic aerien : tracer UNE premiere construction de nouvelle ligne AIR,
   * uniquement APRES son succes physique. Ainsi aucune allocation, boucle ou chaine de
   * diagnostic ne peut modifier la decision que ce snapshot cherche a expliquer. Les
   * consequences futures sont mesurees dans le jumeau non instrumente. */
  if (OPEX_AIR_AUTOPSY_TEST_ONLY && !OPEX_AIR_AUTOPSY_DONE && project != null && project.mode == "air") {
    OPEX_AIR_AUTOPSY_DONE = true;
    OPEX_AIR_AUTOPSY_SELECT_SEQ++;
    local autopsySeq = OPEX_AIR_AUTOPSY_SELECT_SEQ;
    OpexAirAutopsyLog("BUILD_SNAPSHOT", "seq=" + autopsySeq + " rank=" + rank
        + " key=" + OpexProjectAttemptKey(project) + " line=" + (this._nextLineId - 1)
        + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
        + " available_after=" + OpexAvailableCapital()
        + " portfolio_len=" + ((this._projects != null && "best" in this._projects)
            ? this._projects.best.len() : -1));
    if (this._projects != null && "best" in this._projects && this._projects.best != null) {
      local autopsyN = this._projects.best.len() < 8 ? this._projects.best.len() : 8;
      for (local autopsyI = 0; autopsyI < autopsyN; autopsyI++) {
        OpexAirAutopsyLog("POST_CAND",
            OpexAirAutopsyProjectFields(this._projects.best[autopsyI], autopsyI, autopsySeq));
      }
    }
  }
  if (PROBE_PROJECTS_CADENCE) {
    this._logProjectBuildLatency(OpexProjectAttemptKey(project), project.mode, rank,
                             this._railSearch != null ? 1 : 0);
  }
  if (PROBE_CHRONOLOGY_ENABLED) {
    local lineId;
    if (project.mode == "fleet") {
      lineId = ("payload" in project && "line" in project.payload && "lineId" in project.payload.line) ? project.payload.line.lineId : -1;
    } else {
      lineId = this._nextLineId - 1;
    }
    OpexLogChronologyProbe("phase=project_built mode=" + project.mode + " rank=" + rank + " line=" + lineId
        + " cost=" + project.capital + " profit=" + project.profitAnnual + " roi=" + project.roi
        + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
        + " available=" + OpexAvailableCapital());
  }
  builtProjectKeys[OpexCandidateOrProjectKey(project)] <- true;
  projectsBuiltThisPass.append(project);
}

/* ligne commune air_attempt/air_outcome ; l'appelant gardu catalogue aerien_SLOT_INTERCEPT_PROBE. */
function OpexAI::_logAirSlotAttemptLine(phase, project, rank, tail)
{
  local attemptedAirPlan = project.payload;
  local attemptedAirportType = (("airport" in attemptedAirPlan) && attemptedAirPlan.airport != null
      && ("type" in attemptedAirPlan.airport)) ? attemptedAirPlan.airport.type : -1;
  OpexLogAirSlotEvent("phase=" + phase + " pass=" + OPEX_AIR_SLOT_PROBE_PASSES
      + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
      + " rank=" + rank + " townA=" + OpexAirSlotEffectiveTown(attemptedAirPlan.siteA, attemptedAirportType)
      + " townB=" + OpexAirSlotEffectiveTown(attemptedAirPlan.siteB, attemptedAirportType)
      + " closestA=" + OpexAirSlotPhysicalTown(attemptedAirPlan.siteA)
      + " closestB=" + OpexAirSlotPhysicalTown(attemptedAirPlan.siteB)
      + " src=" + project.src + " dst=" + project.dst
      + " defensive_claims=" + (("defensiveSlotClaims" in project) ? project.defensiveSlotClaims : -1)
      + " defensive_competitor_claims=" + (("defensiveCompetitorClaims" in project) ? project.defensiveCompetitorClaims : -1)
      + " defensive_own_claims=" + (("defensiveOwnClaims" in project) ? project.defensiveOwnClaims : -1)
      + tail);
}

/* consomme l'A* rail reprenable termine au tour precedent. Retourne true si une
 * ligne a ete construite ; l'appelant incremente builtCount/funnelAttempted. Les tables
 * passDiscards, builtProjectKeys, projectsBuiltThisPass et builtProjectRanks sont mutees en place. */
function OpexAI::_consumeResumableRailAtPassStart(year, passDiscards, rankedProjectsBeforePass, builtProjectRanks,
                                                  builtProjectKeys, projectsBuiltThisPass)
{
  /* Un A* de preparation depose son trace dans le stock. Le consommer ici
   * construirait le rail, y compris pendant l'annee reservee a l'AIR. */
  if ((MODE_AIR && MODE_RAIL) && this._railSearch != null
      && ("isAirYearRailPrep" in this._railSearch) && this._railSearch.isAirYearRailPrep) {
    if (this._railSearch.phase == "build") this._handleRailStockSearchCompleted();
    return false;
  }
  local railCandidate = this._railSearch.candidate;
  local discardCountBeforeRail = (PROBE_BOTTLENECK_ENABLED && passDiscards != null) ? passDiscards.len() : 0;
  local dtraceRail = DECISION_LOG && OpexEstimDTraceActive();
  local dtraceRailCash = dtraceRail ? AICompany.GetBankBalance(AICompany.COMPANY_SELF) : -1;
  local railResult = this._consumeRailSearch(year);
  local outcome = railResult.outcome;
  if (dtraceRail) {
    local key = "rail|" + railCandidate.src + "|" + railCandidate.dst + "|"
        + railCandidate.cargo + "|" + railCandidate.kind;
    local project = null;
    local rank = this._projectsRankOfAttemptKey(key);
    if (rank >= 0 && this._projects != null && this._projects.best != null)
      project = this._projects.best[rank];
    if (project == null) {
      project = { mode = "rail", kind = railCandidate.kind, cargo = railCandidate.cargo,
          src = railCandidate.src, dst = railCandidate.dst, payload = railCandidate,
          distance = railCandidate.distance, capital = railCandidate.capital,
          budgetCapital = railCandidate.capital, profitAnnual = railCandidate.profitAnnual,
          revenueAnnual = railCandidate.revenueAnnual };
    }
    OpexEstimDTraceOutcome(project, rank, outcome, railResult.reason,
        -1, dtraceRailCash,
        AICompany.GetBankBalance(AICompany.COMPANY_SELF), OpexAvailableCapital(),
        outcome == "built" ? this._nextLineId - 1 : -1);
  }
  if ((outcome == "failed" || outcome == "cash")
      && (DECISION_LOG || LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)) {
    local failKey = "rail|" + railCandidate.src + "|" + railCandidate.dst + "|"
        + railCandidate.cargo + "|" + railCandidate.kind;
    local failRank = this._projectsRankOfAttemptKey(failKey);
    passDiscards.append({ rank = failRank, mode = "rail", src = railCandidate.src,
                          dst = railCandidate.dst, reason = railResult.reason,
                          extra = "", error = railResult.error });
  }
  if (PROBE_BOTTLENECK_ENABLED) {
    /* rang et projet du classement, recherches sous sonde seulement. */
    local tracedRailRank = -1;
    local tracedRailProject = null;
    if (this._projects != null && this._projects.best != null) {
      local railAttemptKey = "rail|" + railCandidate.src + "|" + railCandidate.dst + "|"
          + railCandidate.cargo + "|" + railCandidate.kind;
      for (local i = 0; i < this._projects.best.len(); i++) {
        local project = this._projects.best[i];
        if (project != null && OpexProjectAttemptKey(project) == railAttemptKey) {
          tracedRailRank = i;
          tracedRailProject = project;
          break;
        }
      }
    }
    local projToLog = (tracedRailProject != null) ? tracedRailProject : { mode = "rail", payload = railCandidate, profitAnnual = (("profitAnnual" in railCandidate) ? railCandidate.profitAnnual : 0), budgetCapital = (("capital" in railCandidate) ? railCandidate.capital : 0) };
    OpexAirSlotLogBuildAttempt(year, tracedRailRank, "rail", projToLog, railResult, passDiscards, discardCountBeforeRail);
  }
  if (outcome == "cash") return false;
  if (PROBE_PROJECTS_CADENCE && outcome == "built") {
    /* railCandidate est le payload brut, pas le projet : il n'a pas de slot mode, donc
     * OpexProjectAttemptKey() produirait la cle incompatible unknown|... au lieu de rail|.... */
    local key = "rail|" + railCandidate.src + "|" + railCandidate.dst + "|"
        + railCandidate.cargo + "|" + railCandidate.kind;
    local railRank = this._projectsRankOfAttemptKey(key);
    /* meme forme d'entry que les 5 sites generiques ; la cle reste construite a la
     * main (commentaire ci-dessus), seul le contenu lu change. */
    this._logProjectBuildLatency(key, "rail", railRank, 1);
  }
  this._railSearch = null;
  if (outcome != "built") return false;
  if (DECISION_LOG && railCandidate != null
      && ("railBandMinTiles" in railCandidate)) {
    local railBandTraceProject = { payload = railCandidate };
    OpexAsyncLogBandProject(railBandTraceProject, "built", -1, this._nextLineId - 1);
  }
  builtProjectKeys[OpexCandidateOrProjectKey(railCandidate)] <- true;
  projectsBuiltThisPass.append(railCandidate);
  if (PROBE_CHRONOLOGY_ENABLED && railCandidate != null) {
    local railRank = this._projectsRankOfAttemptKey("rail|" + railCandidate.src + "|"
        + railCandidate.dst + "|" + railCandidate.cargo + "|" + railCandidate.kind);
    local railCost = ("capital" in railCandidate) ? railCandidate.capital : 0;
    local railProf = ("profitAnnual" in railCandidate) ? railCandidate.profitAnnual : 0;
    local railRoi = ("roi" in railCandidate) ? railCandidate.roi : 0;
    OpexLogChronologyProbe("phase=project_built mode=rail rank=" + railRank + " line=" + (this._nextLineId - 1)
        + " cost=" + railCost + " profit=" + railProf + " roi=" + railRoi
        + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
        + " available=" + OpexAvailableCapital());
  }
  if (LEDGER_SCARCITY_ENABLED && rankedProjectsBeforePass != null) {
    for (local i = 0; i < rankedProjectsBeforePass.len(); i++) {
      local project = rankedProjectsBeforePass[i];
      if (project != null && project.mode == "rail" && project.payload.src == railCandidate.src
          && project.payload.dst == railCandidate.dst && project.payload.cargo == railCandidate.cargo
          && project.payload.kind == railCandidate.kind) {
        builtProjectRanks.rawset(i, true);
        break;
      }
    }
  }
  return true;
}

/* Diagnostics communs de fin de passe (rarete, refus, capital puis entonnoir mensuel).
 * logBuildPassExit ajoute les journaux des creneaux de sortie normale, absents du retour rail pending. */
function OpexAI::_finalizeProjectsPassDiagnostics(builtCount, rankedProjectsBeforePass, builtProjectRanks,
    attemptedProjectRanks, passDiscards, cashAtPassStartGBP, availableCapitalAtPassGBP, funnelAttempted, logBuildPassExit,
    chainStopReason)
{
  if (LEDGER_SCARCITY_ENABLED) this._recordCapitalScarcityPass(rankedProjectsBeforePass, builtProjectRanks, attemptedProjectRanks, passDiscards);
  if (PROBE_INVEST_LEDGER_ENABLED) {
    local railSearching = this._railSearch != null && this._railSearch.phase == "search";
    this._recordInvestPassAndProbe(builtCount, rankedProjectsBeforePass, passDiscards, railSearching);
  }
  if (PROBE_BOTTLENECK_ENABLED) {
    local built = builtCount > 0;
    local empty = (rankedProjectsBeforePass == null || rankedProjectsBeforePass.len() == 0);
    OpexPoolPipelineRecordPass(built, empty, cashAtPassStartGBP, availableCapitalAtPassGBP);
    if (logBuildPassExit && PROBE_AIR_SLOT_INTERCEPT) {
      local buildPassExitReason = chainStopReason;
      if (buildPassExitReason == null && builtCount > 0) {
        buildPassExitReason = "list_end";
      }
      OpexLogAirSlotEvent("phase=projects_exit pass=" + OPEX_AIR_SLOT_PROBE_PASSES
          + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
          + " built_count=" + builtCount
          + " stop=" + (buildPassExitReason != null ? buildPassExitReason : "none"));
    }
    if (logBuildPassExit && PROBE_AIR_SLOT_INTERCEPT && builtCount > 0) {
      OpexLogAirSlotEvent("phase=build pass=" + OPEX_AIR_SLOT_PROBE_PASSES
          + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
          + " built_count=" + builtCount);
    }
  }
  this._recordMonthlyFunnelPass(builtCount, rankedProjectsBeforePass, passDiscards, funnelAttempted);
}

/* resout le motif d'arret de fin de passe, alimente les registres de rarete et d'arret et le retourne
 * (il sert ensuite a la sonde PROJECTS_COST). */
function OpexAI::_finalizeChainBuildPass(year, builtCount, chainBuildFactor, chainStopReason,
                                         discardedInPass)
{
  if (builtCount > 0 && chainStopReason == null) {
    if (discardedInPass > 0) {
      chainStopReason = "marginal_floor";
    } else {
      chainStopReason = "list_end";
    }
  }
  // Apres un achat, seul ce bilan compte le motif. Sans achat, le retour immediat le fait.
  if (LEDGER_SCARCITY_ENABLED && this._resourceScarcityLedger != null && builtCount > 0) {
    if (chainStopReason == "k_pass") this._resourceScarcityLedger.stop_k_pass++;
    else if (chainStopReason == "cash") this._resourceScarcityLedger.stop_cash++;
    else if (chainStopReason == "rail_search") this._resourceScarcityLedger.stop_rail_search++;
    else if (chainStopReason == "list_end") this._resourceScarcityLedger.stop_list_end++;
    else this._resourceScarcityLedger.stop_other++;
  }
  if (builtCount > 0) OpexChainBypassRecordStop(chainStopReason);
  OpexChainBuildRecordOutcome(year, builtCount, chainBuildFactor, chainStopReason);
  if (chainStopReason == "cash") ::STATUE_CASH_STOP_ACTIVE = true;
  if (chainStopReason == "cash") ::OPEX_AIR_RENEW_CASH_STOP = true;
  if (chainStopReason == "cash") ::PUB_CASH_STOP = true;
  OpexLogMonthlyCapexReport();
  return chainStopReason;
}

/* Materialise la selection si elle a ete differee par air_publish_lazy_select. */
function OpexAI::_ensureSelection()
{
  OpexEnsureSelection(this);
}

/* L'index de profit ne doit retenir aucune ligne au-dela de la passe,
 * meme en cas d'erreur dans le constructeur ou dans la politique de cadence. */
function OpexAI::_tryBuildProjects(year)
{
  OPEX_FLOOR_PASS = null;
  try {
    local result = this._floorProjects(year);
    OPEX_FLOOR_PASS = null;
    return result;
  } catch (error) {
    OPEX_FLOOR_PASS = null;
    throw error;
  }
}

function OpexAI::_floorProjects(year)
{
  local spPass = PROBE_SPAN_TRACE ? OpexSpanBegin("projects.pass") : null;
  this._ensureSelection();
  if (SELECT_TRACE_TEST_ONLY) SELECT_TRACE_PASS++;
  local chainBuildFactor = null;
  local chainStopReason = null;
  local builtProjectKeys = {};
  local passBypassUsed = false;
  local firstYearAircraftBatch = MODE_AIR
      && this._generationStageMonth >= 0
      && year == (this._generationStageMonth - 1) / 12;
  local firstYearAirBuildCount = 0;
  local chainedAirBuildCount = 0;
  local skippedDeadAirProjects = 0;
  OpexChainBypassEnsureYear(year);
  {
    local now = AIDate.GetCurrentDate();
    OpexChainBuildRecordPassDate(now);
    chainBuildFactor = OpexComputeChainBuildFactor(now);
    if (CHAIN_BUILD_YEAR_LEDGER != null) CHAIN_BUILD_YEAR_LEDGER.passes++;
  }
  if (spPass != null) {
    local beginCash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    local beginAvail = OpexAvailableCapital();
    local beginK = (chainBuildFactor != null && ("K_pass" in chainBuildFactor)) ? chainBuildFactor.K_pass : -1;
    local beginPool = (this._projects != null && this._projects.best != null) ? this._projects.best.len() : 0;
    OpexSpanEvent("projects_begin", "cash=" + beginCash + " avail=" + beginAvail + " k_pass=" + beginK + " pool=" + beginPool);
  }
  local discardedInPass = 0;

  /* detecter d'abord une transition de slot qui exige un candidat absent,
   * puis reevaluer le petit portefeuille deja finance avant toute depense. */
  if (this._projects != null) {
    local targetedRefreshCount = 0;
    targetedRefreshCount = this._watchAirSlotTransitions();
    if (spPass != null && targetedRefreshCount > 0) {
      OpexSpanEvent("projects_stop", "reason=air_slot_preempt");
      OpexSpanEnd(spPass);
    }
    if (targetedRefreshCount > 0) return true;
    OpexPromoteLiveDefensiveAir(this._projects, OpexAvailableCapital());
  }

  local cashAtPassStartGBP = 0;
  local availableCapitalAtPassGBP = 0;
  if (PROBE_BOTTLENECK_ENABLED) {
    cashAtPassStartGBP = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    availableCapitalAtPassGBP = OpexAvailableCapital();
    if (PROBE_AIR_SLOT_INTERCEPT) this._probeAirSlotOnPass();
  }
  local rankedProjectsBeforePass = null;
  local builtProjectRanks = null;
  local attemptedProjectRanks = null;
  /* le drapeau peut etre pose entre deux passes par _consumeRailSearch.
   * Ne pas le remettre a zero ici : la passe suivante doit alors re-elire le
   * portefeuille avec la nouvelle memoire d'abandon. */
  rankedProjectsBeforePass = (this._projects != null && this._projects.best != null) ? this._projects.best : null;
  if (LEDGER_SCARCITY_ENABLED) {
    builtProjectRanks = {};
    attemptedProjectRanks = {};
  }
  local anchor = AIMap.GetTileIndex(1, 1);
  local yy = year % 100;
  local builtCount = 0;
  if (OPEX_AIR_FLEET_SHADOW_PROBE) OPEX_AIR_FLEET_SHADOW_RAIL = {};
  local funnelAttempted = 0;
  local passDiscards = [];
  local projectsBuiltThisPass = [];
  local passRankingSnapshot = null;
  if (PROBE_BOTTLENECK_ENABLED && this._projects != null) {
    /* Instantane : OpexReselectProjects remplace projects.best en place pendant la passe. */
    passRankingSnapshot = {
      best = ("best" in this._projects) ? this._projects.best : null,
      bestAffordableProjects = ("bestAffordableProjects" in this._projects) ? this._projects.bestAffordableProjects : null,
      capitalDiscountInputs = ("capitalDiscountInputs" in this._projects) ? this._projects.capitalDiscountInputs : null
    };
  }
  /* Les candidats suivants sont revalides par leur mode contre les lignes, la carte
   * et la caisse vivantes. Cette boucle ne lit plus PORTFOLIO_MAX_BATCH. */

  /* meme garde que le suivi des recherches (kind=="primary", phase=="search") -- la sonde ne regarde
   * que la fenetre ou l'A* rail est en vol, pas la phase "build" (deja couverte par
   * _consumeRailSearch) ni un upgrade. Rien n'est coupe : fallthroughAttempted/Built
   * comptent ce que la boucle ci-dessous fait DEJA des candidats non-rail. */
  local fallthroughProbeActive = PROBE_PROJECTS_FALLTHROUGH && this._railSearch != null
      && this._railSearch.kind == "primary" && this._railSearch.phase == "search";
  local fallthroughAttempted = 0;
  local fallthroughBuilt = 0;
  if (fallthroughProbeActive) {
    OpexLogProjectsFallthrough("phase=entry invalidated="
        + (this._portfolioInvalidated ? 1 : 0) + " best_len="
        + ((this._projects != null) ? this._projects.best.len() : -1));
  }

  /* Course defensive : le selecteur place un AIR rentable et financable
   * touchant une grande ville encore prenable en tete. Si un A* rail a deja fini
   * son calcul, lui laisser consommer la caisse ici annulerait cette priorite
   * avant meme la boucle portefeuille. Il cede exactement une passe ; le marqueur
   * vit seulement dans _railSearch (etat deja transitoire et non serialise). */
  local defensiveHeadProject = null;
  if (this._projects != null && this._projects.best != null && this._projects.best.len() > 0) {
    local head = this._projects.best[0];
    if (OpexProjectDefensiveAirPriority(head) > 0
        && OpexProjectFinanceCapital(head) <= OpexAvailableCapital()) {
      defensiveHeadProject = head;
    }
  }
  local deferReadyRailForDefense = defensiveHeadProject != null && this._railSearch != null
      && this._railSearch.kind == "primary" && this._railSearch.phase == "build"
      && !("deferredForDefensiveBuild" in this._railSearch);
  if (deferReadyRailForDefense) {
    this._railSearch.deferredForDefensiveBuild <- true;
    if (PROBE_AIR_SLOT_INTERCEPT) {
      OpexLogAirSlotEvent("phase=defensive_priority pass=" + OPEX_AIR_SLOT_PROBE_PASSES
          + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
          + " action=defer_rail finance=" + OpexProjectFinanceCapital(defensiveHeadProject)
          + " available=" + OpexAvailableCapital());
    }
  }

  /* La preparation rail cede la passe si l'AIR est financable, et depose un A*
   * termine avant que la consommation historique ne le construise. */
  if ((MODE_AIR && MODE_RAIL)) this._airYearPrepOnPassStart();

  {
    /* un A* termine au tour precedent a depose un railPlan sur le candidat stocke. On le
     * consomme AVANT le balayage du portefeuille, qui a pu etre regenere entre-temps. */
    if (this._railSearch != null &&
        this._railSearch.kind == "primary" && this._railSearch.phase == "build"
        && !deferReadyRailForDefense) {
      local spAstarBuild = PROBE_SPAN_TRACE ? OpexSpanBegin("astar.build") : null;
      local railBuilt = this._consumeResumableRailAtPassStart(year, passDiscards, rankedProjectsBeforePass,
          builtProjectRanks, builtProjectKeys, projectsBuiltThisPass);
      if (spAstarBuild != null) OpexSpanEnd(spAstarBuild);
      if (railBuilt && PROBE_SPAN_TRACE) OpexSpanEvent("line_built", "mode=rail built=1");
      if (MONTHLY_FUNNEL) funnelAttempted++;
      if (railBuilt) builtCount++;
    }
  }

  local airTouchedTowns = null;
  if (this._projects != null && this._projects.best.len() > 0) {
  local logDiscardsThisPass = false;
  /* Le calcul du mois courant coute DEUX appels d'API et tournait a chaque passage, reglage
   * eteint compris. Ici le comportement depend des opcodes consommes : tout ce qui ne sert
   * qu'a journaliser doit vivre DANS la garde, pas seulement l'appel a OpexDecide. */
  if (DECISION_LOG) {
    local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    if (_lastProjectScanMonth != ym) {
      _lastProjectScanMonth = ym;
      logDiscardsThisPass = true;
    }
  }
  for (local i = 0; i < this._projects.best.len(); i++) {
    local project = this._projects.best[i];
    if (project == null) continue;
    local liveAirOpportunity = null;
    if ((OpexCandidateOrProjectKey(project) in builtProjectKeys)) {
      if (DECISION_LOG) OpexEstimDTraceSkip(project, i, "already_built_in_pass");
      if (OPEX_AIR_FLEET_SHADOW_PROBE && project.mode == "rail")
        OpexAirFleetShadowRailPath(project, i, "skipped", "already_built_in_pass");
      continue;
    }
    // pas de chantier dont les vehicules ne tiendraient pas sous le plafond.
    if (!OpexModeVehicleRoom(project.mode, OpexTensionProjectVehicleCount(project))) {
      if (DECISION_LOG) OpexEstimDTraceSkip(project, i, "mode_vehicle_limit");
      if (OPEX_AIR_FLEET_SHADOW_PROBE && project.mode == "rail")
        OpexAirFleetShadowRailPath(project, i, "skipped", "mode_vehicle_limit");
      continue;
    }
    local bypassBeforeSelection = false;
    local passBuildLimit = 0;
    if (SELECT_TRACE_TEST_ONLY && project.mode == "air") {
      bypassBeforeSelection = passBypassUsed;
      passBuildLimit = chainBuildFactor != null ? chainBuildFactor.K_pass : 0;
      OpexSelectTraceAir(this, project, i, "examine", "entry", bypassBeforeSelection,
          bypassBeforeSelection, builtCount, passBuildLimit);
    }

    /* Un site pris par un chantier precedent rend les autres plans de ce
     * portefeuille caducs. Les ecarter avant K_pass et son bypass aussi
     * au defaut, pas uniquement dans le batch aerien de premiere annee. */
    if (project.mode == "air"
        && !OpexAirBatchPlanStillLive(project.payload, this._lines)) {
      if (DECISION_LOG) OpexEstimDTraceSkip(project, i, "batch_plan_dead");
      if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceAir(this, project, i, "reject", "batch_plan_dead",
          bypassBeforeSelection, bypassBeforeSelection, builtCount, passBuildLimit);
      if (firstYearAircraftBatch) skippedDeadAirProjects++;
      if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL || PROBE_AIR_SLOT_INTERCEPT
          || OPEX_AIR_THREAT_PROBE) {
        local plan = project.payload;
        passDiscards.append({ rank = i, mode = "air", src = plan.siteA.town.tile,
                              dst = plan.siteB.town.tile, reason = "batch_plan_dead", extra = "" });
      }
      continue;
    }

    local chainedAirAttempt = false;
    if (builtCount > 0) {
      local projCap = OpexProjectFinanceCapital(project);
      local passCapitalThresholdGBP = (chainBuildFactor != null) ? chainBuildFactor.K_pass : 0;
      local availCap = -1;
      if (projCap >= passCapitalThresholdGBP) {
        local bypassForThisProject = false;
        if (firstYearAircraftBatch && project.mode == "air") {
          availCap = OpexAvailableCapital();
          if (projCap <= availCap) {
            bypassForThisProject = true;
            chainedAirAttempt = true;
          }
        } else if (OpexChainBypassIsLineOpening(project)) {
          availCap = OpexAvailableCapital();
          if (projCap <= availCap) {
            OpexChainBypassRecordEligible(year, project, projCap, availCap, passCapitalThresholdGBP,
                                        builtCount, passBypassUsed);
            if (!passBypassUsed) {
              bypassForThisProject = true;
              passBypassUsed = CHAIN_SINGLE_BYPASS;
              if (SELECT_TRACE_TEST_ONLY && project.mode == "air") OpexSelectTraceAir(this, project, i,
                "consume", "eligible", false, passBypassUsed, builtCount, passCapitalThresholdGBP, projCap, availCap);
              OpexChainBypassRecordConsumed(year, project, projCap, availCap, passCapitalThresholdGBP, builtCount);
            }
          }
        }
          if (!bypassForThisProject) {
            chainStopReason = (availCap >= 0 && projCap > availCap) ? "cash" : "k_pass";
            if (DECISION_LOG) OpexEstimDTraceSkip(project, i, chainStopReason);
            if (SELECT_TRACE_TEST_ONLY && project.mode == "air") OpexSelectTraceAir(this, project, i,
              "stop", chainStopReason, passBypassUsed, passBypassUsed,
              builtCount, passCapitalThresholdGBP, projCap, availCap >= 0 ? availCap : null);
          if (PROBE_AIR_SLOT_INTERCEPT) {
            OpexLogAirSlotEvent("phase=pass_stop pass=" + OPEX_AIR_SLOT_PROBE_PASSES
                + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
                + " reason=" + chainStopReason + " next_rank=" + i + " next_mode=" + project.mode
                + " finance=" + projCap + " threshold=" + passCapitalThresholdGBP
                + (availCap >= 0 ? " available=" + availCap : ""));
          }
          break;
        }
      }
      if (availCap < 0) availCap = OpexAvailableCapital();
      if (projCap > availCap) {
        chainStopReason = "cash";
        if (SELECT_TRACE_TEST_ONLY && project.mode == "air") OpexSelectTraceAir(this, project, i,
            "cash_note", "cash", passBypassUsed, passBypassUsed,
            builtCount, passCapitalThresholdGBP, projCap, availCap);
        if (PROBE_AIR_SLOT_INTERCEPT) {
          OpexLogAirSlotEvent("phase=pass_stop pass=" + OPEX_AIR_SLOT_PROBE_PASSES
              + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
              + " reason=cash next_rank=" + i + " next_mode=" + project.mode
              + " finance=" + projCap + " available=" + availCap);
        }
      }
      {
        if (OpexProjectBelowMarginalFloor(this._lines, project)) {
          if (DECISION_LOG) OpexEstimDTraceSkip(project, i, "marginal_profit_floor");
          discardedInPass++;
          if (PROBE_BOTTLENECK_ENABLED) {
            OpexRecordMarginalFloorDiscard(year, i, project);
          }
          continue;
        }
      }
    }

    local mode = project.mode;
    local modeChar = mode == "rail" ? "T" : (mode == "road" ? "R" : (mode == "air" ? "A" : "W"));
    local liveBuiltCount = builtCount;
    local dtraceActive = DECISION_LOG && OpexEstimDTraceActive()
        && (mode == "air" || mode == "rail" || mode == "fleet");
    local dtraceCash = dtraceActive ? AICompany.GetBankBalance(AICompany.COMPANY_SELF) : -1;
    if (MONTHLY_FUNNEL) funnelAttempted++;

    if (mode == "fleet") {
      if (LEDGER_SCARCITY_ENABLED) attemptedProjectRanks.rawset(i, true);
      local discardCountBeforeAttempt = (PROBE_BOTTLENECK_ENABLED && passDiscards != null) ? passDiscards.len() : 0;
      local attempt = this._tryBuildFleetProject(year, project, i, passDiscards, builtProjectKeys);
      passDiscards = attempt.discards;
      if (dtraceActive) OpexEstimDTraceAttempt(project, i, attempt, passDiscards,
          -1, dtraceCash, project.payload.line.lineId);
      if (PROBE_BOTTLENECK_ENABLED) OpexAirSlotLogBuildAttempt(year, i, mode, project, attempt, passDiscards, discardCountBeforeAttempt);
      if (LEDGER_SCARCITY_ENABLED && attempt.outcome == "built") builtProjectRanks.rawset(i, true);
      if (fallthroughProbeActive) {
        fallthroughAttempted++;
        if (attempt.outcome == "built") fallthroughBuilt++;
      }
      if (attempt.outcome == "pending") {
        if (LEDGER_SCARCITY_ENABLED && builtCount == 0 && this._resourceScarcityLedger != null) {
          this._resourceScarcityLedger.stop_rail_search++;
        }
        if (PROBE_AIR_SLOT_INTERCEPT) {
          OpexLogAirSlotEvent("phase=pass_stop pass=" + OPEX_AIR_SLOT_PROBE_PASSES
              + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
              + " reason=rail_search blocker_rank=" + i + " blocker_mode=fleet"
              + " built_before=" + builtCount);
        }
        /* Le creneau de recherche est pris. Une passe deja productive regenere
         * d'abord ; sinon on rend la main tout de suite, comme une ligne neuve. */
        if (builtCount > 0) {
          chainStopReason = "rail_search";
          break;
        }
        this._finalizeProjectsPassDiagnostics(builtCount, rankedProjectsBeforePass, builtProjectRanks,
            attemptedProjectRanks, passDiscards, cashAtPassStartGBP, availableCapitalAtPassGBP, funnelAttempted, false,
            chainStopReason);
        if (builtCount > 0) {
          OpexChainBypassRecordStop("rail_search");
          OpexChainBuildRecordOutcome(year, builtCount, chainBuildFactor, "rail_search");
        }
        if (spPass != null) {
          OpexSpanEvent("projects_stop", "reason=rail_search");
          OpexSpanEnd(spPass);
        }
        /* Parentheses : le diagnostic post-build ancre l'unique retour rail. */
        return  true;
      }
      if (attempt.outcome == "built") {
        this._recordPortfolioProjectBuilt(project, i, builtProjectKeys, projectsBuiltThisPass);
        builtCount++;

      }
      continue;
    }

    if (mode == "air") {
      if (LEDGER_SCARCITY_ENABLED) attemptedProjectRanks.rawset(i, true);
      local firstAttemptDiscardIndex = PROBE_AIR_SLOT_INTERCEPT ? passDiscards.len() : 0;
      local discardCountBeforeAttempt = (PROBE_BOTTLENECK_ENABLED && passDiscards != null) ? passDiscards.len() : 0;
      if (PROBE_AIR_SLOT_INTERCEPT) {
        this._logAirSlotAttemptLine("air_attempt", project, i,
            " finance=" + OpexProjectFinanceCapital(project)
            + " available=" + OpexAvailableCapital() + " built_before=" + liveBuiltCount);
      }
      OpexAirThreatNoteAttempt(project, i, liveBuiltCount);
      local firstAttemptDiscard = SELECT_TRACE_TEST_ONLY ? passDiscards.len() : 0;
      local lineCountBeforeAttempt = SELECT_TRACE_TEST_ONLY ? this._lines.len() : 0;
      if (SELECT_TRACE_TEST_ONLY) OpexSelectTraceAir(this, project, i, "attempt", "executor",
          passBypassUsed, passBypassUsed, liveBuiltCount, passBuildLimit);
      local attempt = this._tryBuildAirProject(year, project, i, liveBuiltCount, passDiscards,
                                                anchor, yy);
      if (SELECT_TRACE_TEST_ONLY) {
        local reason = attempt.outcome;
        local error = "unknown";
        local detail = "unknown";
        for (local k = firstAttemptDiscard; k < attempt.discards.len(); k++) {
          local discard = attempt.discards[k];
          if (discard.mode != "air" || discard.rank != i) continue;
          reason = discard.reason;
          if ("error" in discard) error = discard.error;
          if ("detail" in discard) detail = discard.detail;
        }
        OpexSelectTraceAir(this, project, i, "result", reason,
            passBypassUsed, passBypassUsed, liveBuiltCount, passBuildLimit, null, null,
            " outcome=" + attempt.outcome + " error=" + error + " detail=" + detail
            + " lines_before=" + lineCountBeforeAttempt + " lines_after=" + this._lines.len());
      }
      OpexAirThreatNoteOutcome(project, i, attempt);
      passDiscards = attempt.discards;
      if (dtraceActive) OpexEstimDTraceAttempt(project, i, attempt, passDiscards,
          -1, dtraceCash, attempt.outcome == "built" ? this._nextLineId - 1 : -1);
      if (PROBE_BOTTLENECK_ENABLED) OpexAirSlotLogBuildAttempt(year, i, mode, project, attempt, passDiscards, discardCountBeforeAttempt);
      if (PROBE_AIR_SLOT_INTERCEPT) {
        local buildAttemptReason = (attempt.outcome == "built") ? "built" : "unknown";
        local discardDetail = "";
        local discardErrorCode = 0;
        for (local k = firstAttemptDiscardIndex; k < passDiscards.len(); k++) {
          local d = passDiscards[k];
          if (d != null && d.mode == "air" && d.rank == i) {
            buildAttemptReason = d.reason;
            discardDetail = ("detail" in d) ? d.detail : "";
            discardErrorCode = ("error" in d) ? d.error : 0;
          }
        }
        this._logAirSlotAttemptLine("air_outcome", project, i,
            " outcome=" + attempt.outcome + " reason=" + buildAttemptReason
            + " detail=" + discardDetail + " error=" + discardErrorCode);
      }
      if (LEDGER_SCARCITY_ENABLED && attempt.outcome == "built") builtProjectRanks.rawset(i, true);
      if (fallthroughProbeActive) {
        fallthroughAttempted++;
        if (attempt.outcome == "built") fallthroughBuilt++;
      }
      if (attempt.outcome == "built") {
        {
          local spent = ("actualCost" in attempt) ? attempt.actualCost : (("capital" in project) ? project.capital : 0);
          OpexRecordCapexSpend("air", "capex", spent);
        }
        if (firstYearAircraftBatch) {
          firstYearAirBuildCount++;
          if (chainedAirAttempt) chainedAirBuildCount++;
        }
        this._recordPortfolioProjectBuilt(project, i, builtProjectKeys, projectsBuiltThisPass);
        builtCount++;
        if (airTouchedTowns == null) airTouchedTowns = {};
        local plan = project.payload;
        local tA = ("siteA" in plan && "town" in plan.siteA && "id" in plan.siteA.town) ? plan.siteA.town.id : -1;
        local tB = ("siteB" in plan && "town" in plan.siteB && "id" in plan.siteB.town) ? plan.siteB.town.id : -1;
        if (tA >= 0) airTouchedTowns.rawset(tA, true);
        if (tB >= 0) airTouchedTowns.rawset(tB, true);
        if (PROBE_SPAN_TRACE) {
          local airPlanes = ("planes" in plan) ? plan.planes : 0;
          /* task_air emet deja line_built ; ici, le capital de financement de la passe. */
          OpexSpanEvent("air_pass_built", "towns=" + tA + "," + tB
              + " finance=" + OpexProjectFinanceCapital(project) + " planes=" + airPlanes);
        }

      }
    } else if (mode == "road") {
      if (LEDGER_SCARCITY_ENABLED) attemptedProjectRanks.rawset(i, true);
      local discardCountBeforeAttempt = (PROBE_BOTTLENECK_ENABLED && passDiscards != null) ? passDiscards.len() : 0;
      local attempt = this._tryBuildRoadProject(year, project, i, passDiscards, anchor, yy);
      passDiscards = attempt.discards;
      if (PROBE_BOTTLENECK_ENABLED) OpexAirSlotLogBuildAttempt(year, i, mode, project, attempt, passDiscards, discardCountBeforeAttempt);
      if (LEDGER_SCARCITY_ENABLED && attempt.outcome == "built") builtProjectRanks.rawset(i, true);
      if (fallthroughProbeActive) {
        fallthroughAttempted++;
        if (attempt.outcome == "built") fallthroughBuilt++;
      }
      if (attempt.outcome == "built") {
        {
          local spent = ("actualCost" in attempt) ? attempt.actualCost : (("capital" in project) ? project.capital : 0);
          OpexRecordCapexSpend("road", "capex", spent);
        }
        if (PROBE_SPAN_TRACE) OpexSpanEvent("line_built", "mode=road built=1");
        this._recordPortfolioProjectBuilt(project, i, builtProjectKeys, projectsBuiltThisPass);
        builtCount++;

      }
    } else if (mode == "rail") {
      if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "attempt", "entered_executor");
      if (LEDGER_SCARCITY_ENABLED) attemptedProjectRanks.rawset(i, true);
      local discardCountBeforeAttempt = (PROBE_BOTTLENECK_ENABLED && passDiscards != null) ? passDiscards.len() : 0;
      local attempt = this._tryBuildRailProject(year, project, i, liveBuiltCount, passDiscards,
                                                 anchor, yy);
      passDiscards = attempt.discards;
      /* Bit 4 : cle pas encore republiee. Ni abandon, ni audit d'echec. */
      if (attempt.outcome == "deferred") continue;
      if (dtraceActive) OpexEstimDTraceAttempt(project, i, attempt, passDiscards,
          -1, dtraceCash, attempt.outcome == "built" ? this._nextLineId - 1 : -1);
      if (OPEX_AIR_FLEET_SHADOW_PROBE) {
        local fleetShadowOutcome = attempt.outcome;
        if (attempt.outcome == "rejected" && passDiscards != null && passDiscards.len() > 0) {
          local d = passDiscards[passDiscards.len() - 1];
          if (d != null && d.mode == "rail" && d.src == project.src && d.dst == project.dst)
            fleetShadowOutcome = d.reason;
        }
        local fleetShadowAttemptKey = OpexProjectAttemptKey(project);
        local fleetShadowRejected = attempt.outcome == "rejected"
            && OPEX_AIR_FLEET_SHADOW_RAIL != null
            && fleetShadowAttemptKey in OPEX_AIR_FLEET_SHADOW_RAIL
            && OPEX_AIR_FLEET_SHADOW_RAIL[fleetShadowAttemptKey].stage == "rejected";
        if (!fleetShadowRejected)
          OpexAirFleetShadowRailPath(project, i, "outcome", fleetShadowOutcome);
      }
      if (RAIL_FAILURE_AUDIT) {
        local outcomeReason = attempt.outcome;
        if (attempt.outcome == "rejected" && passDiscards != null && passDiscards.len() > 0) {
          local lastDiscard = passDiscards[passDiscards.len() - 1];
          if (lastDiscard != null && lastDiscard.mode == "rail"
              && lastDiscard.src == project.payload.src
              && lastDiscard.dst == project.payload.dst) {
            outcomeReason = lastDiscard.reason;
          }
        }
        OpexRailFailureAudit("dispatch", project.payload, outcomeReason,
            (attempt.outcome == "built" ? 1 : 0), 0, 0, i);
      }
      if (PROBE_BOTTLENECK_ENABLED) OpexAirSlotLogBuildAttempt(year, i, mode, project, attempt, passDiscards, discardCountBeforeAttempt);
      if (LEDGER_SCARCITY_ENABLED && attempt.outcome == "built") builtProjectRanks.rawset(i, true);
      if (attempt.outcome == "pending") {
        if (LEDGER_SCARCITY_ENABLED && builtCount == 0 && this._resourceScarcityLedger != null) {
          this._resourceScarcityLedger.stop_rail_search++;
        }
        if (PROBE_AIR_SLOT_INTERCEPT) {
          OpexLogAirSlotEvent("phase=pass_stop pass=" + OPEX_AIR_SLOT_PROBE_PASSES
              + " cycle=" + this._taskCycle + " tick=" + AIController.GetTick()
              + " reason=rail_search blocker_rank=" + i + " blocker_mode=rail"
              + " built_before=" + builtCount);
        }
        /* En batch historique > 1, le portefeuille doit etre regenere avant de reprendre un
         * A* suspendu. Le defaut unitaire conserve le retour immediat d'origine. */
        if (builtCount > 0) {
          chainStopReason = "rail_search";
          break;
        }
        this._finalizeProjectsPassDiagnostics(builtCount, rankedProjectsBeforePass, builtProjectRanks,
            attemptedProjectRanks, passDiscards, cashAtPassStartGBP, availableCapitalAtPassGBP, funnelAttempted, false,
            chainStopReason);
        if (builtCount > 0) {
          OpexChainBypassRecordStop("rail_search");
          OpexChainBuildRecordOutcome(year, builtCount, chainBuildFactor, "rail_search");
        }
        if (spPass != null) {
          OpexSpanEvent("projects_stop", "reason=rail_search");
          OpexSpanEnd(spPass);
        }
        return true;
      }
      if (attempt.outcome == "built") {
        if (PROBE_SPAN_TRACE) OpexSpanEvent("line_built", "mode=rail built=1");
        this._recordPortfolioProjectBuilt(project, i, builtProjectKeys, projectsBuiltThisPass);
        builtCount++;

      }
    } else if (mode == "water") {
      if (LEDGER_SCARCITY_ENABLED) attemptedProjectRanks.rawset(i, true);
      local attempt = this._tryBuildWaterProject(year, project, i, liveBuiltCount, passDiscards,
                                                  anchor, yy);
      passDiscards = attempt.discards;
      if (LEDGER_SCARCITY_ENABLED && attempt.outcome == "built") builtProjectRanks.rawset(i, true);
      if (fallthroughProbeActive) {
        fallthroughAttempted++;
        if (attempt.outcome == "built") fallthroughBuilt++;
      }
      if (attempt.outcome == "built") {
        if (PROBE_SPAN_TRACE) OpexSpanEvent("line_built", "mode=water built=1");
        this._recordPortfolioProjectBuilt(project, i, builtProjectKeys, projectsBuiltThisPass);
        builtCount++;

      }
    }
    this._advanceRailSearchThroughput();
  }
  this._advanceRailSearchThroughput();
  if (fallthroughProbeActive) {
    OpexLogProjectsFallthrough("phase=exit invalidated="
        + (this._portfolioInvalidated ? 1 : 0) + " attempted=" + fallthroughAttempted
        + " built=" + fallthroughBuilt);
  }
  if (DECISION_LOG && builtCount == 0 && logDiscardsThisPass && passDiscards.len() > 0) {
    local maxLog = passDiscards.len() < 3 ? passDiscards.len() : 3;
    for (local k = 0; k < maxLog; k++) {
      local d = passDiscards[k];
      OpexDecide("PROJECT_DISCARD", "rank=" + d.rank + " mode=" + d.mode + " src=" + d.src + " dst=" + d.dst + " reason=" + d.reason + (d.extra != "" ? " " + d.extra : ""));
    }
  }
  }

  this._finalizeProjectsPassDiagnostics(builtCount, rankedProjectsBeforePass, builtProjectRanks,
      attemptedProjectRanks, passDiscards, cashAtPassStartGBP, availableCapitalAtPassGBP, funnelAttempted, true,
      chainStopReason);
  if (builtCount > 0) {
    this._recordDiscountBuildPass(year, passRankingSnapshot != null ? passRankingSnapshot : this._projects, projectsBuiltThisPass);
  }
  {
    chainStopReason = this._finalizeChainBuildPass(year, builtCount, chainBuildFactor,
        chainStopReason, discardedInPass);
  }

  /* l'ancien chemin deduisait hadAbandons de passDiscards, dont le remplissage
   * est garde par DECISION_LOG (defaut 0). Le drapeau _hadAbandonsThisPass est pose
   * directement par _markPairAbandoned, couvrant tous les chemins (air, route, rail
   * bloquant et reprenable via _consumeRailSearch). */
  local hadAbandons = this._hadAbandonsThisPass;
  /* rail_search_pool_hold bit 2 : sans ligne construite dans la passe, la mise
   * a jour incrementale d'abandon attend la fin de l'A* de ligne neuve et sa
   * pose. _hadAbandonsThisPass reste pose : la premiere passe suivante la fait.
   * D'ici la, _tryBuildRailProject ecarte la paire abandonnee par sa cle. */
  if ((RAIL_SEARCH_POOL_HOLD & 2) != 0 && builtCount == 0 && hadAbandons
      && OpexRailSearchHoldsPool(this, 2)) {
    if (DECISION_LOG) OpexDecide("POOL_HOLD", "work=incremental phase=" + this._railSearch.phase
        + " spent=" + this._railSearch.spent);
    hadAbandons = false;
  }
  if (builtCount > 0 || hadAbandons) {
    local fleetPlan = null;
    {
      /* Mode a blanc : meme decision que la tache air_fleet, sans achat ni test de tresorerie. */
      fleetPlan = [];
      this._resizeAirFleets(AIDate.GetYear(AIDate.GetCurrentDate()), fleetPlan);
    }
    local spPost = null;
    if (this._projects != null && ("candidateGroups" in this._projects)) {
      local budgetNow = OpexAvailableCapital();
      local invalidationCostMark = PROBE_POOL_INVALIDATION ? OpexOpsMeasureBegin() : null;
      spPost = PROBE_SPAN_TRACE ? OpexSpanBegin("projects.post_regen.incremental") : null;
      if ((MODE_AIR && MODE_RAIL)) {
        this._projects = OpexIncrementalUpdateProjects(this._projects, this._catalog, this._budget, this._lines, budgetNow, fleetPlan, this._abandonedPairs, airTouchedTowns, this._railReadyStock);
      } else {
        this._projects = OpexIncrementalUpdateProjects(this._projects, this._catalog, this._budget, this._lines, budgetNow, fleetPlan, this._abandonedPairs, airTouchedTowns);
      }
      if (spPost != null) OpexSpanEnd(spPost);
      if (PROBE_SPAN_TRACE && airTouchedTowns != null && airTouchedTowns.len() > 0) {
        OpexSpanEvent("deferred_air_regeneration", "towns=" + airTouchedTowns.len());
      }
      if (PROBE_POOL_INVALIDATION) {
        local measuredRegenOps = OpexOpsMeasureEnd(invalidationCostMark);
        local estimatedRegenDays = (measuredRegenOps + 93000) / 186000;
        this._recordLayerRegenMetric("incremental", measuredRegenOps, estimatedRegenDays, year, "post_build");
      }
      /* la mise a jour incrementale vient d'integrer la ligne construite ; acquitter la
       * couche `lines` evite qu'elle declenche a elle seule une regeneration complete au tour
       * suivant (mesure : 109 regenerations "layers" sur 133). Les autres couches restent dues. */
      if (this._acknowledgedLayerRevisions != null && this._layerRevisions != null && !(airTouchedTowns != null && airTouchedTowns.len() > 0)) {
        this._acknowledgedLayerRevisions.lines = this._layerRevisions.lines;
        if (ASYNC_ABANDON_SKIP_BUMP && this._revisionsUsedByMode != null) {
          local ackLines = this._layerRevisions.lines;
          foreach (mode, layers in this._revisionsUsedByMode) {
            if (layers == null || !("lines" in layers) || layers["lines"] >= ackLines) continue;
            layers.rawset("lines", ackLines);
            if (this._revisionSumByMode != null) {
              local sumRev = 0;
              foreach (_k, rev in layers) sumRev += rev;
              this._revisionSumByMode.rawset(mode, sumRev);
            }
          }
          if (ASYNC_REGEN_ENABLED) this._asyncLineSnapshot = OpexAsyncCaptureLineState(this._lines);
        }
      }
    } else {
      local invalidationCostMark = PROBE_POOL_INVALIDATION ? OpexOpsMeasureBegin() : null;
      spPost = PROBE_SPAN_TRACE ? OpexSpanBegin("projects.post_regen.full") : null;
      this._rebuildProjects(fleetPlan);
      if (spPost != null) OpexSpanEnd(spPost);
      if (PROBE_POOL_INVALIDATION) {
        local measuredRegenOps = OpexOpsMeasureEnd(invalidationCostMark);
        local estimatedRegenDays = (measuredRegenOps + 93000) / 186000;
        this._recordLayerRegenMetric("full", measuredRegenOps, estimatedRegenDays, year, "post_build");
      }
    }
    this._ranked = this._projects.rail;
    if (PORTFOLIO_LOG) OpexLogPortfolioRank(this._projects);
    /* Champ knapsackExact legacy : aucun solveur knapsack/B&B n'existe encore. projects.nut
     * le force donc a false afin que ce panneau ne publie jamais un " optimum prouve " fictif.
     * Le slot est conserve pour compatibilite des parseurs de panneaux existants. */
    /* Meme format IG que dans l'ordonnanceur. Le cout de selection est
     * publie en milliers d'opcodes, sans nouveau panneau. */
    OpexSign(anchor, "IG|" + yy + "|" + this._projects.stats.modeCandidates + "|"
             + this._projects.stats.odProjects + "|" + this._projects.stats.budgetSelected
             + "|" + (this._projects.stats.knapsackExact ? 0 : 1)
             + "|" + this._budget.nested + "|" + (this._projects.stats.selectionOpcodes / 1000));
    /* le 3e champ historique est le capital du POOL de selection (jusqu'a PROJECT_TOP_K),
     * pas un engagement de depense. Sa position reste intacte pour les parseurs historiques.
     * B est le nombre reellement construit dans CE passage. */
    OpexSign(anchor, "IB|" + yy + "|" + this._projects.capitalBudget + "|"
             + this._projects.stats.selectedCapital + "|B" + builtCount);
    /* L'abandon a maintenant ete consomme par la reelection/reconstruction. */
    if (hadAbandons) this._hadAbandonsThisPass = false;
    if (spPass != null) {
      local stopTok = chainStopReason != null ? chainStopReason : (builtCount > 0 ? "built" : "list_end");
      OpexSpanEvent("projects_stop", "reason=" + stopTok);
      OpexSpanEnd(spPass);
    }
    if ((MODE_AIR && MODE_RAIL)) {
      local spPrep = PROBE_SPAN_TRACE ? OpexSpanBegin("railprep.after_pass") : null;
      this._airYearPrepAfterPass();
      if (spPrep != null) OpexSpanEnd(spPrep);
    }
    return true;
  }
  if (spPass != null) {
    local stopTokIdle = chainStopReason != null ? chainStopReason : (builtCount > 0 ? "built" : "list_end");
    OpexSpanEvent("projects_stop", "reason=" + stopTokIdle);
    OpexSpanEnd(spPass);
  }
  if ((MODE_AIR && MODE_RAIL)) {
    local spPrep = PROBE_SPAN_TRACE ? OpexSpanBegin("railprep.after_pass") : null;
    this._airYearPrepAfterPass();
    if (spPrep != null) OpexSpanEnd(spPrep);
  }
  return false;
}
/* l'annee AIR seule suppose qu'un avion existe. Avant ~1928 (table/engines.h)
 * aucun ne l'est : sans cette garde, un depart en 1925 gelait toute la premiere annee
 * (BOOTSTRAP_STAGE air=1 seul, 0 vehicule jusqu'a mi-1926). L'evaluation n'a lieu que
 * pendant la premiere annee, grace au court-circuit de l'appelant. */
function OpexAnyAirEngineBuildable()
{
  local engines = AIEngineList(AIVehicle.VT_AIR);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  return !engines.IsEmpty();
}
function OpexAI::_rebuildProjects(fleetPlan, airOverride = null, advanceStage = true)
{
  if (MODE_AIR) {
    local yearNow = AIDate.GetYear(AIDate.GetCurrentDate());
    if (this._generationStageMonth < 0)
      this._generationStageMonth = yearNow * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    OPEX_AIR_CAT_FIRST_YEAR_ACTIVE = yearNow == (this._generationStageMonth - 1) / 12
        && OpexAnyAirEngineBuildable()
        && (!this._airBuilt || MODE_ROAD)
        && !OpexModePrioRailFirst();
  }
  /* conserver le vivier cache uniquement comme oracle passif. Le
   * rebuild normal reste l'unique producteur du nouveau portefeuille. */
  local stalePortfolioProjects = (DECISION_LOG) ? this._projects : null;
  local stalePortfolioDate = AIDate.GetCurrentDate();
  /* pendant un parcours AIR grande carte encore actif, un rebuild
   * post-chantier ne doit jamais retomber dans OpexAirPlans synchrone. Recycler
   * le lot AIR du portefeuille courant pendant que le curseur catalogue produit
   * le prochain lot en prive. La rotation du fret attend la fin du scan. */
  if (airOverride == null && this._catalog != null && ("towns" in this._catalog)
      && this._catalog.towns != null
      && (CANDIDATE_SLICES_MODE > 0 || OpexAirTownPoolLimit(this._catalog.towns) > 64)
      && (CANDIDATE_SLICES_MODE <= 0 || MODE_AIR)
      && this._projects != null && this._taskQueue != null) {
    local airRebuildPending = false;
    foreach (task in this._taskQueue) {
      if (task != null && ("name" in task) && task.name == "catalog"
          && ("airRebuildState" in task) && task.airRebuildState != null) {
        airRebuildPending = true;
        break;
      }
    }
    if (airRebuildPending || CANDIDATE_SLICES_MODE > 0) {
      airOverride = {
        complete = true,
        airPlan = ("airPlan" in this._projects) ? this._projects.airPlan : null,
        airPlans = ("airPlans" in this._projects) ? this._projects.airPlans : [],
        airOps = ("airPlanningOpcodes" in this._projects) ? this._projects.airPlanningOpcodes : 0,
      };
      if (airRebuildPending) advanceStage = false;
    }
  }
  local freightCargo = null;
  local freightCargos = OpexFreightCargoOrder(this._catalog);
  if (freightCargos.len() > 0) {
    local nextCargo = 0;
    if (this._lastFreightCargo >= 0) {
      for (local i = 0; i < freightCargos.len(); i++) {
        if (freightCargos[i] == this._lastFreightCargo) {
          nextCargo = (i + 1) % freightCargos.len();
          break;
        }
      }
    }
    freightCargo = freightCargos[nextCargo];
  }
  /* tous les cargos fret dans la meme passe (null = pas de filtre de cargo). */
  if ((MODE_AIR && MODE_RAIL)) {
    this._projects = OpexBuildProjects(this._catalog, this._budget, this._lines,
        fleetPlan, this._abandonedPairs,
        freightCargo, freightCargos, this._activeSubsidies,
        airOverride, this._railReadyStock);
  } else {
    this._projects = OpexBuildProjects(this._catalog, this._budget, this._lines,
        fleetPlan, this._abandonedPairs,
        freightCargo, freightCargos, this._activeSubsidies,
        airOverride);
  }
  /* MODE-PRIORITAIRE : un projet air est payable mais ne se rembourse pas avant que le
   * rail soit deploye. La passe ci-dessus n'a genere que l'air (premiere annee) : la
   * relancer avec le vivier rail, l'air deja calcule repris tel quel. La decision est
   * prise dans cette seconde passe, avant sa selection. */
  if (OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && this._projects != null
      && OpexModePrioAwaitsRailPool()) {
    local poolAir = airOverride;
    if (poolAir == null || !("complete" in poolAir) || !poolAir.complete) {
      poolAir = {
        complete = true,
        airPlan = ("airPlan" in this._projects) ? this._projects.airPlan : null,
        airPlans = ("airPlans" in this._projects) ? this._projects.airPlans : [],
        airOps = ("airPlanningOpcodes" in this._projects) ? this._projects.airPlanningOpcodes : 0,
      };
    }
    OpexModePrioPoolPassBegin();
    this._projects = OpexBuildProjects(this._catalog, this._budget, this._lines,
        fleetPlan, this._abandonedPairs,
        freightCargo, freightCargos, this._activeSubsidies,
        poolAir, this._railReadyStock);
    OpexModePrioPoolPassEnd();
  }
  if (stalePortfolioProjects != null) {
    OpexLogFreshPoolEquivalence(stalePortfolioProjects, this._projects, stalePortfolioDate);
  }
  local actualFreightCargo = (this._projects != null && ("freightCargo" in this._projects))
      ? this._projects.freightCargo : freightCargo;
  /* Chaque passe complete avance au cargo reellement retenu. Une publication
   * La publication partielle garde advanceStage=false pour attendre la fin du scan. */
  if (advanceStage && freightCargos.len() > 0) {
    if (actualFreightCargo != null) this._lastFreightCargo = actualFreightCargo;
  }
}
