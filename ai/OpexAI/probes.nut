// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Instrumentation et helpers partages : journaux, ledgers C69/C75, observations C117/C121
 * et repartiteurs de boucle. Certains helpers sont aussi appeles par les decisions sans sonde. */
function OpexResetNonExpansionLedger()
{
  CHRONO_NON_EXPANSION_LEDGER = {
    air = {
      want_sum = 0,
      ref_Y = 0,
      ref_V = 0,
      ref_D = 0,
      ref_L = 0,
      ref_C = 0,
      ref_S = 0,
      ref_W = 0,
      ref_M = 0,
      ref_X = 0,
      ref_R = 0
    },
    rail = {
      cash_refused = 0,
      prep_failed = 0,
      upgrade_failed = 0,
      second_built = 0,
      double_built = 0
    },
    road = {
      physical_cap_hit = 0,
      congestion_hit = 0,
      no_demand = 0,
      loss_hit = 0,
      cash_refused = 0,
      other_refused = 0,
      refill_built = 0
    }
  };
}
/* Le masque panneaux seul sert aux portes. Les combinaisons de sondes
 * conservent les diagnostics complets, notamment le profil de boucle. */
function OpexBenchSignsOnly()
{
  return OPEX_PROBE_MASK == 2;
}

/* Lecteurs de SIGN dans sweeps, hors detail annuel par ligne.
 * OB et OE ont aussi une variante annuelle sans lecteur. */
function OpexBenchSignRead(name)
{
  /* Deux lettres, sauf les trois variantes C7. Verifier le separateur
   * pour ne pas accepter un futur prefixe plus long par accident. */
  local width = "OP".len();
  if (name == null || name.len() <= width) return false;
  if (name.slice(0, width) == "C7") width++;
  if (name.len() <= width || name.slice(width, width + 1) != "|") return false;
  local prefix = name.slice(0, width);
  switch (prefix) {
    case "OB": case "OE":
      return name.len() >= "OB|A|".len() && name.slice(width, "OB|A|".len()) == "|A|";
    case "OP": case "OS": // activite annuelle (game_health)
    case "IG": case "IB": case "IP":
    case "OR": case "PS": case "OA": case "SK": case "SB":
    case "RA": case "RB": case "OM": case "ON":
    case "C7C": case "C7Y": case "C7S":
    case "OX": case "TV": case "OW":
    case "CG": case "CR": case "CD": case "CE": case "CK":
    case "RX": case "DL": case "XC":
    case "LB": case "LF": case "LR":
    case "UC": case "UP": case "UR": case "US": case "UT": case "UB":
    case "OF": case "OJ": case "OK": case "OQ": case "OT":
    case "PK": case "PC": case "PL": case "PT": case "PD": case "DC":
    case "AC": case "AF": case "AH": case "RC": case "PM":
    case "EU": case "EX": case "RU": case "RF":
    case "OL": return true;
  }
  return false;
}
function OpexSign(anchor, name)
{
  if (!DEBUG_SIGNS) return;
  if (!OpexSignAllowed("debug_signs")) return;
  if (OpexBenchSignsOnly() && !OpexBenchSignRead(name)) return;
  if (name != null && name.len() > 31) name = name.slice(0, 31);
  AISign.BuildSign(anchor, name);
}
function OpexDecide(kind, fields)
{
  if (FAIR_PLAY_COURTESY && kind != "LOAD_RECONCILE") return;
  local date = AIDate.GetCurrentDate();
  if (_currentTaskName != null && !_currentTaskLogged && kind != "TASK") {
    _currentTaskLogged = true;
    local cur = _currentTaskName;
    _currentTaskName = null;
    OpexDecide("TASK", "name=" + cur);
    _currentTaskName = cur;
  }
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
/* ESTIM-1 diagnostic 1973-1975. Le journal DECISION_LOG est deja un canal
 * opt-in (probes=256, ajouter 2 pour conserver les panneaux du banc).
 * Les compteurs temporaires ne sont alloues que dans la branche instrumentee. */
function OpexEstimDTraceActive()
{
  if (!DECISION_LOG) return false;
  local yr = AIDate.GetYear(AIDate.GetCurrentDate());
  return yr >= 1973 && yr <= 1975;
}

function OpexEstimDTraceProject(project, rank, stage, reason, kDec, available)
{
  if (project == null) return;
  local mode = project.mode;
  if (mode != "air" && mode != "rail" && mode != "fleet") return;
  local key = OpexProjectAttemptKey(project);
  local raw = ("revenueAnnual" in project) ? project.revenueAnnual : -1;
  local calibrated = ("deltaR" in project) ? project.deltaR : raw;
  local kR = 1.0;
  if (mode == "rail")
    kR = OpexEstimRailRevenueFactor(project.distance);
  else if (mode in ESTIM_K_R)
    kR = ESTIM_K_R[mode];
  else if (mode == "fleet")
    kR = ESTIM_K_R.air;
  local p = ("profitAnnual" in project) ? project.profitAnnual : -1;
  local payload = ("payload" in project) ? project.payload : null;
  local economics = payload != null && ("economics" in payload) ? payload.economics : null;
  local e = ("deltaE" in project) ? project.deltaE
      : (payload != null && ("runningAnnual" in payload) ? payload.runningAnnual
          : (economics != null && ("runningAnnual" in economics) ? economics.runningAnnual : -1));
  local a = ("deltaA" in project) ? project.deltaA
      : (payload != null && ("amortAnnual" in payload) ? payload.amortAnnual
          : (economics != null && ("amortAnnual" in economics) ? economics.amortAnnual : -1));
  local c = ("capital" in project) ? project.capital : -1;
  local scoreC = (mode == "air" && ("decisionFinanceCapital" in project)
      && project.decisionFinanceCapital > 0) ? project.decisionFinanceCapital
      : OpexProjectFinanceCapital(project);
  scoreC = OpexEstimRailScoreCapital(project, scoreC);
  local fleetExempt = mode == "fleet" && !OpexAirProjectUsesRealization(project);
  local denominator = kDec > scoreC && !fleetExempt ? kDec : scoreC;
  local score = ("fundScore" in project) ? project.fundScore : -1;
  local subtype = mode == "fleet" ? "reinforce_or_replace" : "open";
  OpexDecide("ESTIM_DECISION", "stage=" + stage + " mode=" + mode + " type=" + subtype
      + " id=" + key + " rank=" + rank + " dist=" + (("distance" in project) ? project.distance : -1)
      + " raw_r=" + raw + " k_r=" + kR + " r=" + calibrated
      + " raw_scope=" + (mode == "air" ? "post_c121" : "pre_estim")
      + " e=" + e + " a=" + a + " c_quote=" + c
      + " c_score=" + denominator + " p=" + p + " p_score=" + OpexProjectFundProfit(project)
      + " k_dec=" + kDec
      + " score=" + score + " finance=" + OpexProjectFinanceCapital(project)
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
      + " available=" + available + " reason=" + reason);
}

/* Premier classement reel de chaque mois : candidats classes tous modes et
 * dix meilleures offres par mode, meme si elles ont ete retirees par cash.
 * Le rang global -1 signifie absent de la liste finale, et non score nul. */
function OpexEstimDTraceTopK(alternatives, affordable, budget, kDec, realSelection)
{
  if (!realSelection || !OpexEstimDTraceActive()) return;
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  if (ESTIM_DTRACE_LAST_MONTH == month) return;
  ESTIM_DTRACE_LAST_MONTH = month;
  OpexDecide("ESTIM_PASS", "month=" + month + " budget=" + budget
      + " k_dec=" + kDec + " alternatives=" + alternatives.len()
      + " selected=" + affordable.len() + " top_k=10");
  for (local i = 0; i < affordable.len() && i < 10; i++)
    OpexEstimDTraceProject(affordable[i], i, "selected", "ranked", kDec, budget);
  foreach (mode in ["air", "rail", "fleet"]) {
    local top = [];
    foreach (project in alternatives) {
      if (project == null || project.mode != mode) continue;
      local score = ("fundScore" in project) ? project.fundScore
          : OpexSelectRejectScore(project, kDec);
      local pos = 0;
      while (pos < top.len() && top[pos].score >= score) pos++;
      if (pos >= 10) continue;
      top.insert(pos, { candidate = project, score = score });
      if (top.len() > 10) top.pop();
    }
    for (local n = 0; n < top.len(); n++) {
      local candidate = top[n].candidate;
      local rank = -1;
      for (local j = 0; j < affordable.len(); j++) {
        if (affordable[j] == candidate) { rank = j; break; }
      }
      local reason = rank >= 0 ? "ranked"
          : (OpexProjectFinanceCapital(candidate) > budget ? "cash_selection"
          : "excluded_or_topk");
      OpexEstimDTraceProject(candidate, rank, "mode_top_" + n, reason, kDec, budget);
    }
  }
}

/* Toute tentative executee est horodatee ; limite mensuelle a 60 evenements.
 * Cout constructeur exact sur ESTIM_SPEND (AIR/RAIL); le delta de caisse
 * reste un indicateur pour le renfort. -1 = montant non mesure. */
function OpexEstimDTraceOutcome(project, rank, outcome, reason, paidAccounting,
    cashBefore, cashAfter, available, lineId = -1)
{
  if (!OpexEstimDTraceActive() || project == null) return;
  if (project.mode != "air" && project.mode != "rail" && project.mode != "fleet") return;
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  if (ESTIM_DTRACE_OUT_MONTH != month) {
    ESTIM_DTRACE_OUT_MONTH = month;
    ESTIM_DTRACE_OUT_COUNT = 0;
  }
  if (ESTIM_DTRACE_OUT_COUNT >= 60) return;
  ESTIM_DTRACE_OUT_COUNT++;
  OpexDecide("ESTIM_OUTCOME", "id=" + OpexProjectAttemptKey(project)
      + " mode=" + project.mode + " rank=" + rank + " line=" + lineId
      + " outcome=" + outcome + " reason=" + reason
      + " finance=" + OpexProjectFinanceCapital(project)
      + " available=" + available + " cash_before=" + cashBefore
      + " cash_after=" + cashAfter + " paid_cash_delta=" + (cashBefore - cashAfter)
      + " paid_accounting=" + paidAccounting);
}

function OpexEstimDTraceAttempt(project, rank, attempt, discards, paid, cashBefore, lineId = -1)
{
  if (!OpexEstimDTraceActive()) return;
  local reason = ("reason" in attempt) ? attempt.reason : attempt.outcome;
  if (discards != null) {
    for (local d = discards.len() - 1; d >= 0; d--) {
      if (discards[d] != null && discards[d].rank == rank
          && discards[d].mode == project.mode
          && discards[d].src == project.src && discards[d].dst == project.dst) {
        reason = discards[d].reason;
        break;
      }
    }
  }
  OpexEstimDTraceOutcome(project, rank, attempt.outcome, reason, paid, cashBefore,
      AICompany.GetBankBalance(AICompany.COMPANY_SELF), OpexAvailableCapital(), lineId);
}

function OpexEstimDTraceSkip(project, rank, reason)
{
  if (!OpexEstimDTraceActive()) return;
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  OpexEstimDTraceOutcome(project, rank, "skipped", reason, -1, cash, cash,
      OpexAvailableCapital());
}
/* V251 etape 1 : etiquettes de cargo d'une AIList, separees par des virgules. */
function OpexFormatCargoLabels(list)
{
  local out = "";
  if (list == null) return "-";
  for (local c = list.Begin(); !list.IsEnd(); c = list.Next()) {
    if (out != "") out += ",";
    out += AICargo.IsValidCargo(c) ? AICargo.GetCargoLabel(c) : ("" + c);
  }
  if (out == "") out = "-";
  return out;
}
/* V251 etape 1 : inventaire lecture seule des types d'industrie financables.
 * Une passe au demarrage, uniquement sous DECISION_LOG. Aucun achat. */
function OpexLogIndustryTypesOnce()
{
  if (!DECISION_LOG) return;
  local rawValid = AIGameSettings.IsValid("construction.raw_industry_construction") ? 1 : 0;
  local rawVal = rawValid != 0
      ? AIGameSettings.GetValue("construction.raw_industry_construction") : -1;
  if (DECISION_LOG) OpexDecide("V251_INDUSTRY_TYPE",
      "scope=setting raw_industry_construction=" + rawVal + " valid=" + rawValid);
  local types = AIIndustryTypeList();
  for (local type = types.Begin(); !types.IsEnd(); type = types.Next()) {
    if (!AIIndustryType.IsValidIndustryType(type)) continue;
    local rawName = AIIndustryType.GetName(type);
    local name = "";
    if (rawName != null) {
      local ni = 0;
      while (ni < rawName.len()) {
        local ch = rawName.slice(ni, ni + 1);
        name += (ch == " ") ? "_" : ch;
        ni++;
      }
    }
    if (name == "") name = "-";
    local canBuild = AIIndustryType.CanBuildIndustry(type) ? 1 : 0;
    local canProspect = AIIndustryType.CanProspectIndustry(type) ? 1 : 0;
    local cost = AIIndustryType.GetConstructionCost(type);
    local isRaw = AIIndustryType.IsRawIndustry(type) ? 1 : 0;
    local isProc = AIIndustryType.IsProcessingIndustry(type) ? 1 : 0;
    local produced = OpexFormatCargoLabels(AIIndustryType.GetProducedCargo(type));
    local accepted = OpexFormatCargoLabels(AIIndustryType.GetAcceptedCargo(type));
    if (DECISION_LOG) OpexDecide("V251_INDUSTRY_TYPE",
        "scope=type type=" + type
        + " name=" + name
        + " can_build=" + canBuild
        + " can_prospect=" + canProspect
        + " cost=" + cost
        + " raw=" + isRaw
        + " proc=" + isProc
        + " produced=" + produced
        + " accepted=" + accepted
        + " raw_industry_construction=" + rawVal);
  }
}
/* Evenement leger et unique par tentative, ou par passage devant _tooClose.
 * Ne pas passer par OpexDecide : son logging de TASK ajoute d'autres evenements. */
function OpexRailFailureAudit(stage, candidate, reason, ok, actual, opcodes, rank = -1)
{
  if (!RAIL_FAILURE_AUDIT) return;
  if (candidate == null) return;
  local cargo = ("cargo" in candidate) && AICargo.IsValidCargo(candidate.cargo)
      ? AICargo.GetCargoLabel(candidate.cargo) : "-";
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
      + AIDate.GetDayOfMonth(date) + " RAIL_AUDIT stage=" + stage
      + " kind=" + (("kind" in candidate) ? candidate.kind : "-")
      + " cargo=" + cargo + " src=" + candidate.src + " dst=" + candidate.dst
      + " reason=" + reason + " ok=" + ok + " actual=" + actual + " ops=" + opcodes
      + " rank=" + rank);
}
/* Origine du verrou A* : une recherche primaire ou un upgrade peut occuper
 * le meme slot, meme si des projets voyageurs sont prets et financables. */
function OpexRailSearchBlockerAudit(candidate, state, project = null, rank = -1)
{
  if (!RAIL_FAILURE_AUDIT || candidate == null || state == null) return;
  local blockKind = ("kind" in state) ? state.kind : "-";
  local blockPhase = ("phase" in state) ? state.phase : "-";
  local age = ("startDate" in state) ? AIDate.GetCurrentDate() - state.startDate : -1;
  local spent = ("spent" in state) ? state.spent : -1;
  local budget = ("iterationBudget" in state) ? state.iterationBudget : -1;
  local blockSrc = ("candidate" in state) && state.candidate != null ? state.candidate.src : -1;
  local blockDst = ("candidate" in state) && state.candidate != null ? state.candidate.dst : -1;
  /* Les valeurs ci-dessous existent DEJA dans le projet classe. Pas de devis,
   * nouveau score, API carte ou appel au selecteur en mode diagnostic. */
  local score = project != null && ("fundScore" in project) ? project.fundScore : -1;
  local profit = project != null && ("profitAnnual" in project) ? project.profitAnnual : -1;
  local financeHint = project != null && ("budgetCapital" in project) ? project.budgetCapital : -1;
  local destination = candidate.kind == "pax" ? "town" :
      (("dstTown" in candidate) && candidate.dstTown >= 0 ? "town" : "industry");
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
      + AIDate.GetDayOfMonth(date) + " RAIL_BLOCKER requested_kind=" + candidate.kind
      + " requested_src=" + candidate.src + " requested_dst=" + candidate.dst
      + " blocker=" + blockKind + " phase=" + blockPhase
      + " src=" + blockSrc + " dst=" + blockDst
      + " age_days=" + age + " spent=" + spent + " budget=" + budget
      + " requested_rank=" + rank + " fund_score=" + score
      + " pred_profit=" + profit + " budget_capital=" + financeHint
      + " destination=" + destination);
}
/* Compte de portefeuille, une ligne PAR selection (et non par candidat).
 * La mesure a lieu apres les decisions : pas de recalcul des scores ni de tri. */
function OpexRailPortfolioAudit(phase, alternatives, funded, capitalBudget, removedPax = 0, removedFreight = 0)
{
  if (!RAIL_FAILURE_AUDIT) return;
  local railPax = 0, railFreight = 0, fundedPax = 0, fundedFreight = 0;
  local affordablePax = 0, affordableFreight = 0;
  local fundedAir = 0, fundedFleet = 0;
  foreach (project in alternatives) {
    if (project == null || project.mode != "rail") continue;
    local isPax = project.kind == "pax";
    if (isPax) railPax++;
    else if (project.kind == "freight") railFreight++;
    if (OpexProjectFinanceCapital(project) <= capitalBudget) {
      if (isPax) affordablePax++;
      else if (project.kind == "freight") affordableFreight++;
    }
  }
  foreach (project in funded) {
    if (project == null) continue;
    if (project.mode == "rail") {
      if (project.kind == "pax") fundedPax++;
      else if (project.kind == "freight") fundedFreight++;
    } else if (project.mode == "air") fundedAir++;
    else if (project.mode == "fleet") fundedFleet++;
  }
  local headMode = funded.len() > 0 ? funded[0].mode : "-";
  local headKind = funded.len() > 0 ? funded[0].kind : "-";
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
      + AIDate.GetDayOfMonth(date) + " RAIL_POOL_AUDIT phase=" + phase
      + " pax=" + railPax + " freight=" + railFreight
      + " affordable_pax=" + affordablePax + " affordable_freight=" + affordableFreight
      + " selected_pax=" + fundedPax + " selected_freight=" + fundedFreight
      + " selected_air=" + fundedAir + " selected_fleet=" + fundedFleet
      + " dropped_pax=" + removedPax + " dropped_freight=" + removedFreight
      + " head_mode=" + headMode + " head_kind=" + headKind);
}
/* B9/G4 : gate dedie au diagnostic catchment. Ne pas reutiliser DECISION_LOG :
 * il instrumente toute l'IA et son cout a deja ete mesure comme perturbant. */
function OpexAirCatchmentLog(kind, fields)
{
  if (!AIR_CATCHMENT_PROBE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}

function OpexAirHubDelayLog(fields)
{
  if (!OpexProbeText()) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
      + AIDate.GetDayOfMonth(date) + " C121_HUB_DELAY " + fields);
}

/* C121 : physique C117 mise en cache au changement de moteur. Le calcul couteux
 * (vitesse/type aeroport) ne doit pas etre refait a chaque transition d'ordre. */
function OpexAirProbePhysicalOneWay(line, engine)
{
  if (line == null || !AIEngine.IsValidEngine(engine)) return -1.0;
  local distance = ("distance" in line) ? line.distance : 0;
  if (distance <= 0 && ("stationA" in line) && ("stationB" in line)
      && AIMap.IsValidTile(line.stationA) && AIMap.IsValidTile(line.stationB)) {
    distance = OpexFlightDistance(line.stationA, line.stationB);
  }
  if (distance <= 0) return -1.0;
  local typeA = (("stationA" in line) && AIAirport.IsAirportTile(line.stationA))
      ? AIAirport.GetAirportType(line.stationA) : AIAirport.AT_SMALL;
  local typeB = (("stationB" in line) && AIAirport.IsAirportTile(line.stationB))
      ? AIAirport.GetAirportType(line.stationB) : AIAirport.AT_SMALL;
  local physical = OpexAirPhysicalOneWayDays(distance, engine, typeA, typeB);
  return physical != null ? physical.oneWayDays : -1.0;
}

/* C121 : fusion d'un lot de residus deja mesures par C117. Les residus restent
 * signes jusqu'a la publication pour ne pas biaiser la quantification a 2 jours. */
function OpexAirHubDelayObserveBatch(stationId, residualSum, residualSq, residualN,
                                      windowStart, now)
{
  if (!AIStation.IsValidStation(stationId) || residualN <= 0) return null;
  local state = (stationId in OPEX_AIR_HUB_DELAY_STATE) ? OPEX_AIR_HUB_DELAY_STATE[stationId] : null;
  if (state == null) {
    state = {
      days = 0.0, rawDays = 0.0, variance = 0.0,
      observations = 0, lastWindowN = 0, lastUpdate = -1,
      windowStart = windowStart, windowSum = 0.0, windowSq = 0.0, windowN = 0,
    };
    OPEX_AIR_HUB_DELAY_STATE.rawset(stationId, state);
  }
  local published = null;
  if (state.windowN > 0 && now - state.windowStart >= OPEX_AIR_HUB_DELAY_WINDOW_DAYS) {
    local n = state.windowN;
    local mean = state.windowSum / n.tofloat();
    local variance = state.windowSq / n.tofloat() - mean * mean;
    if (variance < 0.0) variance = 0.0;
    if (n >= OPEX_AIR_HUB_DELAY_MIN_OBS) {
      state.rawDays = mean;
      state.days = mean > 0.0 ? mean : 0.0;
      state.variance = variance;
      state.lastWindowN = n;
      state.lastUpdate = now;
      OPEX_AIR_CAT_HUB_LEARN_REV.rawset(stationId,
          (stationId in OPEX_AIR_CAT_HUB_LEARN_REV
              ? OPEX_AIR_CAT_HUB_LEARN_REV[stationId] : 0) + 1);
      published = {
        station = stationId, days = state.days, rawDays = mean,
        variance = variance, windowN = n, observations = state.observations,
        lastUpdate = now,
      };
    }
    state.windowStart = now;
    state.windowSum = 0.0;
    state.windowSq = 0.0;
    state.windowN = 0;
  }
  state.windowSum += residualSum;
  state.windowSq += residualSq;
  state.windowN += residualN;
  state.observations += residualN;
  return published;
}

function OpexAirHubDelayFlushLine(line, state)
{
  if (line == null || state == null) return;
  local totalN = state.hubResidualAN + state.hubResidualBN;
  if (totalN <= 0) return;
  local tick0 = AIController.GetTick();
  local ops0 = AIController.GetOpsTillSuspend();
  local stationA = OpexAirLineStationId(line, 0);
  local stationB = OpexAirLineStationId(line, 1);
  local publishedA = OpexAirHubDelayObserveBatch(
      stationA, state.hubResidualASum, state.hubResidualASq, state.hubResidualAN,
      state.startDate, state.lastDate);
  local publishedB = OpexAirHubDelayObserveBatch(
      stationB, state.hubResidualBSum, state.hubResidualBSq, state.hubResidualBN,
      state.startDate, state.lastDate);
  OPEX_AIR_HUB_DELAY_UPDATE_OPS += OpexAirCalcDeltaOps(tick0, ops0);
  OPEX_AIR_HUB_DELAY_SAMPLES += totalN;
  foreach (published in [publishedA, publishedB]) {
    if (published == null || !OpexProbeText()) continue;
    OpexAirHubDelayLog("station=" + published.station
        + " days=" + published.days + " raw_days=" + published.rawDays
        + " window_n=" + published.windowN
        + " observations=" + published.observations
        + " variance=" + published.variance
        + " last_update=" + published.lastUpdate
        + " update_ops_total=" + OPEX_AIR_HUB_DELAY_UPDATE_OPS
        + " update_samples=" + OPEX_AIR_HUB_DELAY_SAMPLES
        + " update_ops_mean=" + (OPEX_AIR_HUB_DELAY_SAMPLES > 0
            ? OPEX_AIR_HUB_DELAY_UPDATE_OPS.tofloat()
                / OPEX_AIR_HUB_DELAY_SAMPLES.tofloat() : 0.0));
  }
}

function OpexAirThroughputInitLine(bucket, startDate)
{
  local state = {
    bucket = bucket, startDate = startDate, lastDate = startDate,
    pax = 0, seatLegs = 0,
    trips = 0, tripsA = 0, tripsB = 0,
    hubResidualASum = 0.0, hubResidualASq = 0.0, hubResidualAN = 0,
    hubResidualBSum = 0.0, hubResidualBSq = 0.0, hubResidualBN = 0,
    profit = 0,
    samples = 0,
    waitASum = 0, waitAN = 0, waitBSum = 0, waitBN = 0,
    lastLive = 0, lastCap = 0,
  };
  return state;
}

function OpexAirFirstLiveAggregate(history, count)
{
  if (history == null || count <= 0 || history.len() < count) return null;
  local start = history.len() - count;
  local days = 0;
  local trips = 0;
  local tripsA = 0;
  local tripsB = 0;
  local profit = 0;
  local pax = 0;
  local seats = 0;
  local waitASum = 0;
  local waitAN = 0;
  local waitBSum = 0;
  local waitBN = 0;
  for (local i = start; i < history.len(); i++) {
    local w = history[i];
    days += w.days;
    trips += w.trips;
    tripsA += w.tripsA;
    tripsB += w.tripsB;
    profit += w.profit;
    pax += w.pax;
    seats += w.seats;
    waitASum += w.waitASum;
    waitAN += w.waitAN;
    waitBSum += w.waitBSum;
    waitBN += w.waitBN;
  }
  local load = seats > 0 ? pax.tofloat() / seats.tofloat() : -1.0;
  local waitA = waitAN > 0 ? waitASum.tofloat() / waitAN.tofloat() : -1.0;
  local waitB = waitBN > 0 ? waitBSum.tofloat() / waitBN.tofloat() : -1.0;
  local cap = history[history.len() - 1].cap;
  local maxWait = waitA > waitB ? waitA : waitB;
  local waitNorm = cap > 0 && maxWait >= 0.0 ? maxWait / cap.tofloat() : -1.0;
  return {
    days = days, trips = trips, tripsA = tripsA, tripsB = tripsB,
    profit = profit,
    profitPm = days > 0 ? profit.tofloat() * 30.4 / days.tofloat() : 0.0,
    load = load, waitA = waitA, waitB = waitB, waitNorm = waitNorm,
    cap = cap,
  };
}

/* C121 cadence : reutilise les fenetres mensuelles deja produites par C117.
 * Aucun scan vehicule supplementaire, aucune lecture par le portefeuille et
 * aucune mutation de ligne : uniquement trois petits snapshots par LineID. */
function OpexAirFirstLiveObserve(line, state, ageDays)
{
  // 1cf39822 : annee conventionnelle (OpenTTD 15.3, timer_game_common.h:149).
  const OPEX_AIR_FIRST_LIVE_DAYS = 365;
  if (line == null || state == null || !("lineId" in line)) return;
  local key = line.lineId;
  if (state.lastLive != 1 || ageDays < 0 || ageDays > OPEX_AIR_FIRST_LIVE_DAYS
      || ("lastAirFleetYear" in line)) {
    if (key in OPEX_AIR_FIRST_LIVE_STATE) delete OPEX_AIR_FIRST_LIVE_STATE[key];
    return;
  }
  local targetN = ("c121TargetPlanes" in line) ? line.c121TargetPlanes : -1;
  if (targetN >= 0 && targetN <= 1) {
    if (key in OPEX_AIR_FIRST_LIVE_STATE) delete OPEX_AIR_FIRST_LIVE_STATE[key];
    return;
  }

  local holder = (key in OPEX_AIR_FIRST_LIVE_STATE)
      ? OPEX_AIR_FIRST_LIVE_STATE[key] : { history = [] };
  holder.history.append({
    date = state.lastDate,
    days = state.lastDate - state.startDate > 0 ? state.lastDate - state.startDate : 1,
    trips = state.trips, tripsA = state.tripsA, tripsB = state.tripsB,
    profit = state.profit, pax = state.pax, seats = state.seatLegs,
    waitASum = state.waitASum, waitAN = state.waitAN,
    waitBSum = state.waitBSum, waitBN = state.waitBN,
    cap = state.lastCap,
  });
  while (holder.history.len() > 3) holder.history.remove(0);
  OPEX_AIR_FIRST_LIVE_STATE.rawset(key, holder);

  if (ageDays < 60) return;
  local r60 = OpexAirFirstLiveAggregate(holder.history, 2);
  local r90 = OpexAirFirstLiveAggregate(holder.history, 3);
  local balanced60 = r60 != null && r60.days >= 45 && r60.trips >= 2
      && r60.profit > 0 && (r60.load >= 0.40 || r60.waitNorm >= 0.50);
  local balanced90 = r90 != null && r90.days >= 50 && r90.trips >= 2
      && r90.profit > 0 && (r90.load >= 0.40 || r90.waitNorm >= 0.50);
  local strict90 = ageDays >= 75 && r90 != null && r90.days >= 60 && r90.trips >= 2
      && r90.tripsA >= 1 && r90.tripsB >= 1 && r90.profit > 0
      && (r90.load >= 0.55 || r90.waitNorm >= 0.75);
  local dual90 = r90 != null && r90.days >= 50 && r90.trips >= 2
      && r90.profit > 0 && r90.load >= 0.30 && r90.waitNorm >= 0.25;
  if ("balanced90" in holder) holder.balanced90 = balanced90;
  else holder.balanced90 <- balanced90;
  if ("lastEvidenceDate" in holder) holder.lastEvidenceDate = state.lastDate;
  else holder.lastEvidenceDate <- state.lastDate;
  OPEX_AIR_FIRST_LIVE_STATE.rawset(key, holder);
}

function OpexAirFirstLiveBalanced(line)
{
  if (line == null || !("lineId" in line)) return false;
  local key = line.lineId;
  if (!(key in OPEX_AIR_FIRST_LIVE_STATE)) return false;
  local holder = OPEX_AIR_FIRST_LIVE_STATE[key];
  return ("balanced90" in holder) && holder.balanced90;
}

function OpexAirThroughputFlushLine(line, state)
{
  if (state == null || state.samples <= 0) return;
  local flushMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  OpexAirHubDelayFlushLine(line, state);
  local ageDaysLean = ("buildDate" in line) ? (state.lastDate - line.buildDate) : -1;
  OpexAirFirstLiveObserve(line, state, ageDaysLean);
  if (flushMark != null) OpexSpanAgg("loop.c117.flush", flushMark);
}

function OpexAirThroughputStep(lines, catalog)
{
  // 43ce48b0 : fenetre fixe = 365 / 12 entier (15.3, timer_game_common.h:149-151).
  const OPEX_AIR_THROUGHPUT_BUCKET_DAYS = 30;
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (OPEX_AIR_THROUGHPUT_LAST_DATE >= 0 && now - OPEX_AIR_THROUGHPUT_LAST_DATE < OPEX_AIR_THROUGHPUT_STEP_DAYS) return;
  OPEX_AIR_THROUGHPUT_LAST_DATE = now;
  local nowYear = AIDate.GetYear(now);

  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || !("lineId" in line) || !("buildDate" in line)) continue;
    local ageDays = now - line.buildDate;
    if (ageDays < 0) continue;
    local bucket = ageDays / OPEX_AIR_THROUGHPUT_BUCKET_DAYS;
    local lineKey = line.lineId;
    local state = (lineKey in OPEX_AIR_THROUGHPUT_LINE_STATE) ? OPEX_AIR_THROUGHPUT_LINE_STATE[lineKey] : null;
    if (state == null) {
      state = OpexAirThroughputInitLine(bucket, now);
      OPEX_AIR_THROUGHPUT_LINE_STATE.rawset(lineKey, state);
    } else if (state.bucket != bucket) {
      local bridgeStart = state.lastDate;
      OpexAirThroughputFlushLine(line, state);
      state = OpexAirThroughputInitLine(bucket, bridgeStart);
      OPEX_AIR_THROUGHPUT_LINE_STATE.rawset(lineKey, state);
    }

    local live = 0;
    local totalCap = 0;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (v in line.vehicles) {
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
        live++;
        local engine = AIVehicle.GetEngineType(v);
        local cap = AIVehicle.GetCapacity(v, line.cargo);
        if (cap < 0) cap = 0;
        totalCap += cap;
        local load = cap > 0 ? AIVehicle.GetCargoLoad(v, line.cargo) : 0;
        local inOrderList = AIOrder.IsCurrentOrderPartOfOrderList(v);
        local curOrder = inOrderList
            ? AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) : AIOrder.ORDER_INVALID;
        // Un hangar appartient au trajet vers son aeroport, des le premier releve.
        if (curOrder > 1 && AIR_HANGAR_ORDERS) curOrder = OpexAhoLeg(v, curOrder);
        local vehicleRunning = AIVehicle.GetState(v) == AIVehicle.VS_RUNNING;
        local thisProfit = AIVehicle.GetProfitThisYear(v);
        local vehicleState = (v in OPEX_AIR_THROUGHPUT_VEH_STATE) ? OPEX_AIR_THROUGHPUT_VEH_STATE[v] : null;
        if (vehicleState == null || vehicleState.lineId != line.lineId
            || vehicleState.engine != engine) {
          local c121PhysicalOneWay = OpexAirProbePhysicalOneWay(line, engine);
          OPEX_AIR_THROUGHPUT_VEH_STATE.rawset(v, {
            lineId = line.lineId, engine = engine, order = curOrder,
            legPaxMax = vehicleRunning ? load : 0, legCap = vehicleRunning ? cap : 0,
            legMoving = vehicleRunning, legStartDate = now, seenTransition = false,
            c121PhysicalOneWay = c121PhysicalOneWay,
            profitYear = nowYear, profitThisYear = thisProfit, lastDate = now
          });
          continue;
        }

        local deltaDays = now - vehicleState.lastDate;
        if (deltaDays > 0) {
          local profitDelta = 0;
          if (vehicleState.profitYear == nowYear) {
            profitDelta = thisProfit - vehicleState.profitThisYear;
          } else if (vehicleState.profitYear + 1 == nowYear) {
            profitDelta = (AIVehicle.GetProfitLastYear(v) - vehicleState.profitThisYear) + thisProfit;
          }
          state.profit += profitDelta;

        }
        vehicleState.profitYear = nowYear;
        vehicleState.profitThisYear = thisProfit;
        vehicleState.lastDate = now;

        // Seules les positions 0 et 1 sont des etapes, ORDER_INVALID est hors de cette paire.
        if (curOrder & ~1) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }
        if (vehicleState.order == AIOrder.ORDER_INVALID || vehicleState.order < 0
            || vehicleState.order > 1) {
          vehicleState.order = curOrder;
          vehicleState.legPaxMax = vehicleRunning ? load : 0;
          vehicleState.legCap = vehicleRunning ? cap : 0;
          vehicleState.legMoving = vehicleRunning;
          vehicleState.legStartDate = now;
          vehicleState.seenTransition = false;
          continue;
        }
        if (curOrder == vehicleState.order) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }

        if (vehicleState.legMoving) {
          state.pax += vehicleState.legPaxMax;
          state.seatLegs += vehicleState.legCap;
          state.trips++;
          if (vehicleState.order == 0) {
            state.tripsA++;
          } else if (vehicleState.order == 1) {
            state.tripsB++;
          }

          if (vehicleState.seenTransition) {
            local legDays = now - vehicleState.legStartDate;
            if (legDays > 0) {
              local physical = ("c121PhysicalOneWay" in vehicleState)
                  ? vehicleState.c121PhysicalOneWay : -1.0;
              if (physical > 0.0) {
                local residual = legDays.tofloat() - physical;
                if (vehicleState.order == 0) {
                  state.hubResidualASum += residual;
                  state.hubResidualASq += residual * residual;
                  state.hubResidualAN++;

                } else if (vehicleState.order == 1) {
                  state.hubResidualBSum += residual;
                  state.hubResidualBSq += residual * residual;
                  state.hubResidualBN++;

                }
              }
            }
          }
        }
        vehicleState.order = curOrder;
        vehicleState.legPaxMax = vehicleRunning ? load : 0;
        vehicleState.legCap = vehicleRunning ? cap : 0;
        vehicleState.legMoving = vehicleRunning;
        vehicleState.legStartDate = now;
        vehicleState.seenTransition = true;
      }
    }

    state.samples++;
    state.lastLive = live;
    state.lastCap = totalCap;
    state.lastDate = now;

    local stationA = OpexAirLineStationId(line, 0);
    local stationB = OpexAirLineStationId(line, 1);
    if (AIStation.IsValidStation(stationA)) {
      local waitA = AIStation.GetCargoWaiting(stationA, line.cargo);
      if (waitA >= 0) {
        state.waitASum += waitA;
        state.waitAN++;

      }
    }
    if (AIStation.IsValidStation(stationB)) {
      local waitB = AIStation.GetCargoWaiting(stationB, line.cargo);
      if (waitB >= 0) {
        state.waitBSum += waitB;
        state.waitBN++;

      }
    }
  }
  if (AIR_PICKUP_ARMED.len() > 0) OpexAirPickupStep(now);
}
/* C39.0 : le journal de la sonde est independant de DECISION_LOG. Ce dernier instrumente toute
 * l'IA et change son budget d'opcodes ; C39 doit pouvoir observer le seul routeur passif. */
function OpexLogCatalogueProbe(kind, fields)
{
  if (!PROBE_POOL_INVALIDATION) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
/* C41.11 reste lisible sans activer le bus C39 : il mesure le scheduler historique lui-meme. */
function OpexLogSchedulerProbe(kind, fields)
{
  if (!LEDGER_SLACK_ENABLED && !LEDGER_MONTHLY_BUSY_ENABLED
      && !LEDGER_OPPORTUNITY_ENABLED && !LEDGER_ADMISSION_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
/* C41.46 : sonde independante de la famille C41.11/13/14 -- son propre gate, comme les sondes
 * rail-lost ci-dessous. OpexC41SchedulerLog aurait silencieusement avale ces lignes tant qu'aucun
 * des trois autres flags n'est actif (piege trouve au premier smoke test). */
function OpexLogRailSliceProbe(fields)
{
  if (!LEDGER_RAIL_SLICE_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_SLICE_LEDGER " + fields);
}
/* C49 : gate dedie. Ne jamais reutiliser celui de C48/C39/C41 : armer seulement cette sonde
 * doit suffire a publier ses lignes. */
function OpexLogCapitalScarcityProbe(fields)
{
  if (!LEDGER_SCARCITY_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C49_SCARCITY " + fields);
}
/* C69 : gate dedie sous probe_portfolio. */
function OpexLogBottleneckProbe(fields)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C69_BOTTLENECK " + fields);
}
/* C78 etape 2 : journalisation passive sous probe_portfolio. */
function OpexLogAirSlotProbe(tag, fields)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + tag + " " + fields);
}

function OpexLogAirSlotCandidate(fields)
{
  OpexLogAirSlotProbe("C78_CAND", fields);
}

/* C78 : sonde dediee a la course aux deux slots aeroportuaires d'une ville.
 * AIStation ne permet pas d'inventorier directement les stations adverses. Le chemin fonctionnel
 * C77 utilise AITown.GetAllowedNoise()==1 sous station_noise_level=0 pour savoir qu'un des deux
 * slots est deja occupe ; le harnais shared garde l'inventaire/build_date AAA pour la chronologie.
 * Cette sonde publie l'etat du vivier AIR sans modifier decision ni cadence. */
function OpexLogAirSlotEvent(fields)
{
  if (!PROBE_AIR_SLOT_INTERCEPT) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C78_SLOT " + fields);
}

function OpexAirSlotPhysicalTown(site)
{
  if (site == null) return -1;
  if (("anchor" in site) && AIMap.IsValidTile(site.anchor)) {
    local townId = AITile.GetClosestTown(site.anchor);
    if (townId >= 0) return townId;
  }
  if (("town" in site) && site.town != null) {
    if (typeof site.town == "table" && ("id" in site.town)) return site.town.id;
    if (typeof site.town == "integer") return site.town;
  }
  return -1;
}

/* C83.1 : avec station_noise_level=0, la limite historique de deux aeroports
 * est portee par la ville de la tuile d'ancrage (ClosestTownFromTile dans
 * CmdBuildAirport), pas par la ville de bruit de l'emprise aeroportuaire. */
function OpexAirSlotEffectiveTown(site, airportType)
{
  return OpexAirSlotPhysicalTown(site);
}

function OpexAirSlotFundedRank(projects, project)
{
  if (projects == null || !("best" in projects) || projects.best == null) return -1;
  local key = OpexProjectAttemptKey(project);
  for (local i = 0; i < projects.best.len(); i++) {
    local fundedProject = projects.best[i];
    if (fundedProject != null && OpexProjectAttemptKey(fundedProject) == key) return i;
  }
  return -1;
}

function OpexAI::_probeAirSlotOnPass()
{
  if (!PROBE_AIR_SLOT_INTERCEPT) return;
  OPEX_AIR_SLOT_PROBE_PASSES++;
  local passId = OPEX_AIR_SLOT_PROBE_PASSES;
  local cycle = this._taskCycle;
  local tick = AIController.GetTick();
  local available = OpexAvailableCapital();
  local airCandidates = 0;
  local affordable = 0;
  local funded = 0;

  if (this._projects == null || !("candidateGroups" in this._projects)
      || this._projects.candidateGroups == null) {
    OpexLogAirSlotEvent("phase=projects_pass pass=" + passId
        + " cycle=" + cycle + " tick=" + tick
        + " state=no_projects air_candidates=0 affordable=0 funded=0"
        + " available=" + available);
    return;
  }

  foreach (groupKey, entry in this._projects.candidateGroups) {
    local list = (typeof entry == "array") ? entry : [entry];
    foreach (project in list) {
      if (project == null || !("mode" in project) || project.mode != "air"
          || !("payload" in project) || project.payload == null) continue;
      local plan = project.payload;
      if (!("siteA" in plan) || !("siteB" in plan)) continue;

      local airportType = (("airport" in plan) && plan.airport != null && ("type" in plan.airport))
          ? plan.airport.type : -1;
      local townA = OpexAirSlotEffectiveTown(plan.siteA, airportType);
      local townB = OpexAirSlotEffectiveTown(plan.siteB, airportType);
      local closestTownA = OpexAirSlotPhysicalTown(plan.siteA);
      local closestTownB = OpexAirSlotPhysicalTown(plan.siteB);
      local capital = ("budgetCapital" in project) ? project.budgetCapital : 0;
      local finance = OpexProjectFinanceCapital(project);
      local isAffordable = finance <= available;
      local rank = OpexAirSlotFundedRank(this._projects, project);
      local score = ("fundScore" in project)
          ? OpexProjectSelectionScore(project, "fundScore") : -1;
      local defensiveClaims = ("defensiveSlotClaims" in project)
          ? project.defensiveSlotClaims : -1;
      local defensiveCompetitorClaims = ("defensiveCompetitorClaims" in project)
          ? project.defensiveCompetitorClaims : -1;
      local defensiveOwnClaims = ("defensiveOwnClaims" in project)
          ? project.defensiveOwnClaims : -1;
      local age = ("economicsDate" in project)
          ? AIDate.GetCurrentDate() - project.economicsDate : -1;

      airCandidates++;
      if (isAffordable) affordable++;
      if (rank >= 0) funded++;

      OpexLogAirSlotEvent("phase=project_candidate pass=" + passId
          + " cycle=" + cycle + " tick=" + tick
          + " townA=" + townA + " townB=" + townB
          + " closestA=" + closestTownA + " closestB=" + closestTownB
          + " rank=" + rank + " affordable=" + (isAffordable ? 1 : 0)
          + " profit=" + project.profitAnnual + " capital=" + capital + " finance=" + finance
          + " roi=" + project.roi + " score=" + score + " defensive_claims=" + defensiveClaims
          + " defensive_competitor_claims=" + defensiveCompetitorClaims
          + " defensive_own_claims=" + defensiveOwnClaims
          + " age_days=" + age
          + " src=" + project.src + " dst=" + project.dst);
    }
  }

  OpexLogAirSlotEvent("phase=projects_pass pass=" + passId
      + " cycle=" + cycle + " tick=" + tick
      + " state=ok air_candidates=" + airCandidates
      + " affordable=" + affordable + " funded=" + funded + " available=" + available);
}

/* Tunnel mensuel : gate dedie, independant de C63/C48/decision_log. Un AILog par passe
 * pour ne pas perdre le mois courant (le jeu s'arrete souvent au 1er decembre). */
function OpexMonthlyFunnelLog(fields)
{
  if (!MONTHLY_FUNNEL) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " MONTHLY_FUNNEL " + fields);
}

/* C63+C58 : gate dedie. Compteurs memoire en boucle chaude, AILog seulement au flush annuel. */
function OpexLogInvestLedgerProbe(fields)
{
  if (!PROBE_INVEST_LEDGER_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C63_INVEST " + fields);
}

function OpexInvestLedgerInitModeSpend()
{
  return { planned_ok = 0, actual_ok = 0, n_ok = 0, planned_fail = 0, actual_fail = 0, n_fail = 0 };
}

function OpexInvestLedgerInitOppBucket()
{
  return { n = 0, days = 0 };
}

function OpexInvestLedgerReset()
{
  INVEST_OPPORTUNITY_LEDGER = {
    spend = {
      rail = OpexInvestLedgerInitModeSpend(), road = OpexInvestLedgerInitModeSpend(),
      air = OpexInvestLedgerInitModeSpend(), water = OpexInvestLedgerInitModeSpend(), fleet = OpexInvestLedgerInitModeSpend()
    },
    opp = {
      absent = OpexInvestLedgerInitOppBucket(), invalid = OpexInvestLedgerInitOppBucket(),
      unaffordable = OpexInvestLedgerInitOppBucket(), demand = OpexInvestLedgerInitOppBucket(),
      waiting_compute = OpexInvestLedgerInitOppBucket(), launched = OpexInvestLedgerInitOppBucket()
    },
    absent_causes = {
      empty_pool = OpexInvestLedgerInitOppBucket(),
      unprofitable = OpexInvestLedgerInitOppBucket(),
      already_served = OpexInvestLedgerInitOppBucket(),
      no_site = OpexInvestLedgerInitOppBucket(),
      mode_cargo_filter = OpexInvestLedgerInitOppBucket(),
      selection_empty = OpexInvestLedgerInitOppBucket(),
      stage_empty = OpexInvestLedgerInitOppBucket(),
      cache_exhausted = OpexInvestLedgerInitOppBucket(),
      abandon_filtered = OpexInvestLedgerInitOppBucket()
    },
    lastDate = -1,
    lastKind = "",
    lastAbsentCause = "",
    ledgerYear = -1,
    flushedYear = -1,
    cachedTick = -1,
    cachedDate = -1,
    cachedAvailable = 0,
    lines = []
  };
}

function OpexInvestLedgerSpendSlot(mode)
{
  if (INVEST_OPPORTUNITY_LEDGER == null || INVEST_OPPORTUNITY_LEDGER.spend == null) return null;
  if (mode in INVEST_OPPORTUNITY_LEDGER.spend) return INVEST_OPPORTUNITY_LEDGER.spend[mode];
  return INVEST_OPPORTUNITY_LEDGER.spend.fleet;
}

function OpexInvestLedgerRecordSpend(mode, planned, actual, ok)
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null) return;
  OpexInvestLedgerEnsureYear(AIDate.GetYear(AIDate.GetCurrentDate()));
  local slot = OpexInvestLedgerSpendSlot(mode);
  if (slot == null) return;
  if (ok) {
    slot.planned_ok += planned;
    slot.actual_ok += actual;
    slot.n_ok++;
  } else {
    slot.planned_fail += planned;
    slot.actual_fail += actual;
    slot.n_fail++;
  }
}

function OpexInvestLedgerChildLen(root, key, inner)
{
  if (root == null || !(key in root) || root[key] == null) return -1;
  local node = root[key];
  if (inner == null || inner == "") {
    return node.len();
  }
  if (!(inner in node) || node[inner] == null) return -1;
  return node[inner].len();
}

function OpexInvestLedgerStatCount(st, key, fallback)
{
  if (st != null && (key in st) && st[key] != null) return st[key];
  return fallback;
}

function OpexInvestLedgerClassifyAbsent(projects)
{
  if (projects == null) return "empty_pool";
  local st = ("stats" in projects) ? projects.stats : null;
  if (st != null && ("emptyCause" in st) && st.emptyCause != null && st.emptyCause != "" && st.emptyCause != "all_unaffordable") {
    return st.emptyCause;
  }
  local considered = (st != null && ("budgetConsidered" in st)) ? st.budgetConsidered : 0;
  if (considered > 0) return "selection_empty";

  if (st != null) {
    local cacheScanned = OpexInvestLedgerStatCount(st, "cacheScanned", -1);
    local cacheRetained = OpexInvestLedgerStatCount(st, "cacheRetained", -1);
    if (cacheScanned > 0 && cacheRetained == 0) {
      return "cache_exhausted";
    }
    local abandonFiltered = OpexInvestLedgerStatCount(st, "abandonFiltered", -1);
    local modeCandidates = OpexInvestLedgerStatCount(st, "modeCandidates", -1);
    if (abandonFiltered > 0 && modeCandidates == 0) {
      return "abandon_filtered";
    }
    local railC = OpexInvestLedgerStatCount(st, "railCandidates", OpexInvestLedgerChildLen(projects, "rail", "candidates"));
    local roadC = OpexInvestLedgerStatCount(st, "roadCandidates", OpexInvestLedgerChildLen(projects, "road", "candidates"));
    local airP = OpexInvestLedgerStatCount(st, "airPlansCount", OpexInvestLedgerChildLen(projects, "airPlans", ""));
    local waterP = OpexInvestLedgerStatCount(st, "waterPlansCount", OpexInvestLedgerChildLen(projects, "waterPlans", ""));
    if (railC == 0 && roadC == 0 && airP == 0 && waterP == 0) {
      return "stage_empty";
    }
  }

  local unprofitable = 0;
  local alreadyServed = 0;
  local noSite = 0;
  local modeCargoFilter = 0;
  local pairsTotal = 0;

  if (("rail" in projects) && projects.rail != null && ("stats" in projects.rail) && projects.rail.stats != null) {
    local rst = projects.rail.stats;
    if ("pairsTotal" in rst) pairsTotal += rst.pairsTotal;
    if ("profitNonPositive" in rst) unprofitable += rst.profitNonPositive;
    if ("ratioTooLow" in rst) unprofitable += rst.ratioTooLow;
    if ("pairsOriginServed" in rst) alreadyServed += rst.pairsOriginServed;
    if ("unsitable" in rst) noSite += rst.unsitable;
    if ("distanceShort" in rst) modeCargoFilter += rst.distanceShort;
    if ("distanceLong" in rst) modeCargoFilter += rst.distanceLong;
  }

  if (("road" in projects) && projects.road != null && ("stats" in projects.road) && projects.road.stats != null) {
    local rdst = projects.road.stats;
    if ("pairsInBand" in rdst) pairsTotal += rdst.pairsInBand;
    /* M1 : un candidat positif sous le repere ROAD_MIN_PROFIT_ANNUAL est conserve,
     * donc il ne doit pas expliquer un vivier vide comme "unprofitable". */
    if ("profitNonPositive" in rdst) unprofitable += rdst.profitNonPositive;
    else if ("profitTooLow" in rdst) unprofitable += rdst.profitTooLow; // vieille forme de sauvegarde
    if ("townRejected" in rdst) alreadyServed += rdst.townRejected;
    if ("roadDistanceShort" in rdst) modeCargoFilter += rdst.roadDistanceShort;
    if ("roadDistanceLong" in rdst) modeCargoFilter += rdst.roadDistanceLong;
  }

  if (pairsTotal == 0) return "empty_pool";

  local maxCount = unprofitable;
  local bestReason = "unprofitable";
  if (alreadyServed > maxCount) {
    maxCount = alreadyServed;
    bestReason = "already_served";
  }
  if (noSite > maxCount) {
    maxCount = noSite;
    bestReason = "no_site";
  }
  if (modeCargoFilter > maxCount) {
    maxCount = modeCargoFilter;
    bestReason = "mode_cargo_filter";
  }
  if (maxCount == 0) return "empty_pool";
  return bestReason;
}

function OpexInvestLedgerClassifyOpp(reason, available, need, railSearch)
{
  if (railSearch) return "waiting_compute";
  if (need > available) return "unaffordable";
  if (reason == "insufficient_cash" || reason == "cash_at_build") return "unaffordable";
  if (reason == "search_in_progress") return "waiting_compute";
  if (reason == "line_cap_reached" || reason == "town_road_line_cap" || reason == "no_demand") return "demand";
  if (reason == null || reason == "") return "invalid";
  return "invalid";
}

function OpexInvestLedgerRecordOpp(kind, daysForKind, absentCause = "")
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null) return;
  if (!(kind in INVEST_OPPORTUNITY_LEDGER.opp)) return;
  INVEST_OPPORTUNITY_LEDGER.opp[kind].n++;
  if (kind == "absent" && absentCause != "" && ("absent_causes" in INVEST_OPPORTUNITY_LEDGER)
      && (absentCause in INVEST_OPPORTUNITY_LEDGER.absent_causes)) {
    INVEST_OPPORTUNITY_LEDGER.absent_causes[absentCause].n++;
  }
  OpexInvestLedgerAddOppDays(kind, daysForKind, absentCause);
}

/* Les observations et le temps passe ne sont pas la meme grandeur. Une nouvelle passe compte
 * l'etat observe MAINTENANT, mais l'intervalle depuis la passe precedente appartient a l'etat
 * precedent. Cette fonction ajoute donc uniquement une duree, sans fabriquer un compteur n. */
function OpexInvestLedgerAddOppDays(kind, daysForKind, absentCause = "")
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null || daysForKind <= 0) return;
  if (!(kind in INVEST_OPPORTUNITY_LEDGER.opp)) return;
  INVEST_OPPORTUNITY_LEDGER.opp[kind].days += daysForKind;
  if (kind == "absent" && absentCause != "" && ("absent_causes" in INVEST_OPPORTUNITY_LEDGER)
      && (absentCause in INVEST_OPPORTUNITY_LEDGER.absent_causes)) {
    INVEST_OPPORTUNITY_LEDGER.absent_causes[absentCause].days += daysForKind;
  }
}

function OpexInvestLedgerLogLine(mode, age, predProfit, realProfit, predRev, realRev, vehCount, lineId, year)
{
  if (!PROBE_INVEST_LEDGER_ENABLED) return;
  OpexLogInvestLedgerProbe("phase=line year=" + year + " line=" + lineId + " mode=" + mode
      + " age=" + age + " pred_p=" + predProfit + " real_p=" + realProfit
      + " pred_r=" + predRev + " real_r=" + realRev + " vehs=" + vehCount);
}

function OpexInvestLedgerRecordResult(mode, result, plannedFallback)
{
  if (!PROBE_INVEST_LEDGER_ENABLED || result == null) return;
  local planned = plannedFallback;
  if ("plannedCapital" in result) planned = result.plannedCapital;
  else if ("capital" in result) planned = result.capital;
  local actual = ("actualCost" in result) ? result.actualCost : 0;
  OpexInvestLedgerRecordSpend(mode, planned, actual, result.ok);
}

function OpexInvestLedgerCachedCash()
{
  local today = AIDate.GetCurrentDate();
  if (INVEST_OPPORTUNITY_LEDGER.cachedDate == today) return INVEST_OPPORTUNITY_LEDGER.cachedAvailable;
  local available = OpexAvailableCapital();
  INVEST_OPPORTUNITY_LEDGER.cachedDate = today;
  INVEST_OPPORTUNITY_LEDGER.cachedAvailable = available;
  return available;
}

function OpexInvestLedgerYearStartDate(year)
{
  return AIDate.GetDate(year, 1, 1);
}

function OpexInvestLedgerEnsureYear(nowYear)
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null) return;
  if (nowYear < OPEX_START_YEAR) return;
  if (INVEST_OPPORTUNITY_LEDGER.ledgerYear < 0) {
    INVEST_OPPORTUNITY_LEDGER.ledgerYear = nowYear;
    return;
  }
  while (INVEST_OPPORTUNITY_LEDGER.ledgerYear < nowYear) {
    local oldYear = INVEST_OPPORTUNITY_LEDGER.ledgerYear;
    local nextStart = OpexInvestLedgerYearStartDate(oldYear + 1);
    local carryKind = INVEST_OPPORTUNITY_LEDGER.lastKind;
    local carryAbsentCause = INVEST_OPPORTUNITY_LEDGER.lastAbsentCause;
    if (INVEST_OPPORTUNITY_LEDGER.lastDate >= 0 && INVEST_OPPORTUNITY_LEDGER.lastKind != "") {
      local tail = nextStart - INVEST_OPPORTUNITY_LEDGER.lastDate - 1;
      if (tail > 0) OpexInvestLedgerAddOppDays(INVEST_OPPORTUNITY_LEDGER.lastKind, tail, INVEST_OPPORTUNITY_LEDGER.lastAbsentCause);
    }
    OpexInvestLedgerFlushYear(oldYear);
    if (INVEST_OPPORTUNITY_LEDGER.ledgerYear <= oldYear) INVEST_OPPORTUNITY_LEDGER.ledgerYear = oldYear + 1;
    INVEST_OPPORTUNITY_LEDGER.lastDate = nextStart;
    INVEST_OPPORTUNITY_LEDGER.lastKind = carryKind;
    INVEST_OPPORTUNITY_LEDGER.lastAbsentCause = carryAbsentCause;
  }
}

function OpexInvestLedgerNotePass(builtCount, best, passDiscards, railSearching, projects = null)
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null) return;
  local now = AIDate.GetCurrentDate();
  local nowYear = AIDate.GetYear(now);
  OpexInvestLedgerEnsureYear(nowYear);
  local days = 0;
  if (INVEST_OPPORTUNITY_LEDGER.lastDate >= 0 && now >= INVEST_OPPORTUNITY_LEDGER.lastDate) {
    days = now - INVEST_OPPORTUNITY_LEDGER.lastDate;
  }
  local previousKind = INVEST_OPPORTUNITY_LEDGER.lastKind;
  local previousAbsentCause = INVEST_OPPORTUNITY_LEDGER.lastAbsentCause;
  local kind;
  local absentCause = "";
  if (builtCount > 0) kind = "launched";
  else if (best == null || best.len() == 0) {
    local st = (projects != null && ("stats" in projects)) ? projects.stats : null;
    local considered = (st != null && ("budgetConsidered" in st)) ? st.budgetConsidered : 0;
    local minCap = (st != null && ("minCapital" in st)) ? st.minCapital : -1;
    local avail = OpexInvestLedgerCachedCash();

    if (considered > 0 && minCap > 0 && minCap > avail) {
      kind = "unaffordable";
      absentCause = "";
    } else {
      kind = "absent";
      absentCause = OpexInvestLedgerClassifyAbsent(projects);
    }
  } else {
    local target = null;
    local leftoverRank = -1;
    for (local i = 0; i < best.len(); i++) {
      if (best[i] != null) { leftoverRank = i; target = best[i]; break; }
    }
    if (target == null) {
      local st = (projects != null && ("stats" in projects)) ? projects.stats : null;
      local considered = (st != null && ("budgetConsidered" in st)) ? st.budgetConsidered : 0;
      local minCap = (st != null && ("minCapital" in st)) ? st.minCapital : -1;
      local avail = OpexInvestLedgerCachedCash();
      if (considered > 0 && minCap > 0 && minCap > avail) {
        kind = "unaffordable";
        absentCause = "";
      } else {
        kind = "absent";
        absentCause = OpexInvestLedgerClassifyAbsent(projects);
      }
    } else {
      local reason = "";
      if (passDiscards != null) {
        for (local k = 0; k < passDiscards.len(); k++) {
          if (("rank" in passDiscards[k]) && passDiscards[k].rank == leftoverRank) {
            reason = passDiscards[k].reason;
            break;
          }
        }
        if (reason == "" && passDiscards.len() > 0) reason = passDiscards[0].reason;
      }
      local waitingOnly = railSearching && (reason == "" || reason == "search_in_progress");
      local need = ("capital" in target) ? target.capital : 0;
      kind = OpexInvestLedgerClassifyOpp(reason, OpexInvestLedgerCachedCash(), need, waitingOnly);
    }
  }
  /* 02.1 : days decrit le temps ecoule AVANT cette observation. Le crediter au nouvel etat
   * decalait tout le ledger d'une passe (absent -> launched devenait du temps launched, etc.).
   * Compter l'observation courante sans duree, puis attribuer l'intervalle a l'etat precedent. */
  OpexInvestLedgerRecordOpp(kind, 0, absentCause);
  if (previousKind != "") OpexInvestLedgerAddOppDays(previousKind, days, previousAbsentCause);
  INVEST_OPPORTUNITY_LEDGER.lastDate = now;
  INVEST_OPPORTUNITY_LEDGER.lastKind = kind;
  INVEST_OPPORTUNITY_LEDGER.lastAbsentCause = absentCause;
}

function OpexInvestLedgerRecordEmpty(projects, stage, freightCargo, abandonedPairs)
{
  if (!PROBE_INVEST_LEDGER_ENABLED) return;
  if (projects == null) return;
  local st = ("stats" in projects) ? projects.stats : null;
  local railCand = OpexInvestLedgerStatCount(st, "railCandidates", OpexInvestLedgerChildLen(projects, "rail", "candidates"));
  local roadCand = OpexInvestLedgerStatCount(st, "roadCandidates", OpexInvestLedgerChildLen(projects, "road", "candidates"));
  local airPlans = OpexInvestLedgerStatCount(st, "airPlansCount", OpexInvestLedgerChildLen(projects, "airPlans", ""));
  local waterPlans = OpexInvestLedgerStatCount(st, "waterPlansCount", OpexInvestLedgerChildLen(projects, "waterPlans", ""));
  local modeCand = OpexInvestLedgerStatCount(st, "modeCandidates", -1);
  local considered = OpexInvestLedgerStatCount(st, "budgetConsidered", -1);
  local selected = OpexInvestLedgerStatCount(st, "budgetSelected", -1);
  local minCap = OpexInvestLedgerStatCount(st, "minCapital", -1);
  local availCap = OpexAvailableCapital();
  local cacheScanned = OpexInvestLedgerStatCount(st, "cacheScanned", -1);
  local cacheRetained = OpexInvestLedgerStatCount(st, "cacheRetained", -1);
  local abandonFiltered = OpexInvestLedgerStatCount(st, "abandonFiltered", -1);
  local abandonPairs = (abandonedPairs != null) ? abandonedPairs.len() : 0;
  local emptyCause = "";
  if (st != null && ("emptyCause" in st) && st.emptyCause != null && st.emptyCause != "") {
    emptyCause = st.emptyCause;
  } else {
    emptyCause = OpexInvestLedgerClassifyAbsent(projects);
  }

  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  OpexLogInvestLedgerProbe("phase=empty_probe year=" + year + " stage=" + stage + " cargo=" + freightCargo
      + " rail_c=" + railCand + " road_c=" + roadCand + " air_p=" + airPlans + " water_p=" + waterPlans
      + " mode_c=" + modeCand + " considered=" + considered + " selected=" + selected
      + " min_cap=" + minCap + " avail_cap=" + availCap
      + " cache_scanned=" + cacheScanned + " cache_retained=" + cacheRetained
      + " abandon_filtered=" + abandonFiltered + " abandon_pairs=" + abandonPairs
      + " cause=" + emptyCause);
}

function OpexInvestLedgerFlushYear(year)
{
  if (!PROBE_INVEST_LEDGER_ENABLED || INVEST_OPPORTUNITY_LEDGER == null) return;
  if (year < OPEX_START_YEAR) return;
  if (INVEST_OPPORTUNITY_LEDGER.flushedYear == year) return;
  foreach (mode, slot in INVEST_OPPORTUNITY_LEDGER.spend) {
    OpexLogInvestLedgerProbe("phase=spend year=" + year + " mode=" + mode
        + " planned_ok=" + slot.planned_ok + " actual_ok=" + slot.actual_ok + " n_ok=" + slot.n_ok
        + " planned_fail=" + slot.planned_fail + " actual_fail=" + slot.actual_fail
        + " n_fail=" + slot.n_fail);
  }
  local o = INVEST_OPPORTUNITY_LEDGER.opp;
  OpexLogInvestLedgerProbe("phase=opp year=" + year
      + " absent_n=" + o.absent.n + " absent_d=" + o.absent.days
      + " invalid_n=" + o.invalid.n + " invalid_d=" + o.invalid.days
      + " unaffordable_n=" + o.unaffordable.n + " unaffordable_d=" + o.unaffordable.days
      + " demand_n=" + o.demand.n + " demand_d=" + o.demand.days
      + " waiting_compute_n=" + o.waiting_compute.n + " waiting_compute_d=" + o.waiting_compute.days
      + " launched_n=" + o.launched.n + " launched_d=" + o.launched.days);
  if ("absent_causes" in INVEST_OPPORTUNITY_LEDGER) {
    local ac = INVEST_OPPORTUNITY_LEDGER.absent_causes;
    OpexLogInvestLedgerProbe("phase=opp_absent year=" + year
        + " empty_pool_n=" + ac.empty_pool.n + " empty_pool_d=" + ac.empty_pool.days
        + " unprofitable_n=" + ac.unprofitable.n + " unprofitable_d=" + ac.unprofitable.days
        + " already_served_n=" + ac.already_served.n + " already_served_d=" + ac.already_served.days
        + " no_site_n=" + ac.no_site.n + " no_site_d=" + ac.no_site.days
        + " mode_cargo_filter_n=" + ac.mode_cargo_filter.n + " mode_cargo_filter_d=" + ac.mode_cargo_filter.days
        + " selection_empty_n=" + ac.selection_empty.n + " selection_empty_d=" + ac.selection_empty.days
        + " stage_empty_n=" + ac.stage_empty.n + " stage_empty_d=" + ac.stage_empty.days
        + " cache_exhausted_n=" + ac.cache_exhausted.n + " cache_exhausted_d=" + ac.cache_exhausted.days
        + " abandon_filtered_n=" + ac.abandon_filtered.n + " abandon_filtered_d=" + ac.abandon_filtered.days);
  }
  OpexInvestLedgerReset();
  INVEST_OPPORTUNITY_LEDGER.flushedYear = year;
  INVEST_OPPORTUNITY_LEDGER.ledgerYear = year + 1;
  INVEST_OPPORTUNITY_LEDGER.lastDate = OpexInvestLedgerYearStartDate(year + 1);
  INVEST_OPPORTUNITY_LEDGER.lastKind = "";
  INVEST_OPPORTUNITY_LEDGER.lastAbsentCause = "";
}

/* C50 : gate dedie pour la sonde chronologique legere (tresorerie, profit par ligne,
 * projets batis avec cout/ROI, projets refuses pour tresorerie avec ROI).
 * Autonome : fonctionne avec decision_log=0. */
function OpexLogChronologyProbe(fields)
{
  if (!PROBE_CHRONOLOGY_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C50_CHRONO " + fields);
}
/* C50 : enregistrement deduplique des refus de tresorerie (au plus un log par mois calendaire et par candidat). */
function OpexLogChronoCashRefusal(mode, rank, cost, profit, roi, src, dst, need, money)
{
  if (!PROBE_CHRONOLOGY_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  local key = mode + "|" + src + "|" + dst;
  if ((key in CHRONO_REFUSE_DEDUP_CACHE) && CHRONO_REFUSE_DEDUP_CACHE[key] == ym) return;
  CHRONO_REFUSE_DEDUP_CACHE[key] <- ym;

  local available = OpexAvailableCapital();
  local loan = AICompany.GetLoanAmount();
  OpexLogChronologyProbe("phase=refused_cash mode=" + mode + " rank=" + rank
      + " cost=" + cost + " profit=" + profit + " roi=" + roi
      + " need=" + need + " cash=" + money + " loan=" + loan + " available=" + available);
}
/* C55 : gate dedie et autonome. Ne jamais reutiliser le gate C49 : la sonde doit publier seule. */
function OpexLogRoadOriginRelaxProbe(fields)
{
  if (!PROBE_ROAD_ORIGIN_RELAX) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C55_ORIGIN_RELAX " + fields);
}
/* C55 : gate autonome pour la tracabilite causale PAX. */
function OpexLogRoadPaxTraceProbe(kind, fields)
{
  if (!PROBE_ROAD_PAX_TRACE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
/* C56 : gate dedie et autonome. Lecture des traces :
 * - dernier TASK_ENTER name=X sans TASK_EXIT name=X : X ne rend pas la main, blocage dedans ;
 * - dernier STAGE_ENTER name=c56_stage_X sans STAGE_EXIT : blocage dans cette phase du portefeuille ;
 * - les phases sautees emettent aussi STAGE_EXIT : un jalon manquant signifie toujours un blocage ;
 * - TASK_ENTER/TASK_EXIT apparies jusqu'au bout puis plus rien : blocage hors tache ;
 * - LOOP_TICK continu sans TASK_ENTER : boucle active, ordonnanceur sans selection ;
 * - plus aucune trace : script lui-meme plus execute par le moteur. */
function OpexLogTaskDispatchTrace(kind, name, cycle, extra = null)
{
  if (!PROBE_TASK_DISPATCH_TRACE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C56_TASK " + kind + " name=" + name
             + " cycle=" + cycle + " tick=" + AIController.GetTick()
             + " opsclk=" + OpexOpsClock() + (extra != null ? " " + extra : ""));
}
/* C56 : intention reactive de l'orchestrateur, bornee par INTENT_ENTER/INTENT_EXIT. */
function OpexTraceDispatchReactive(owner, intention)
{
  if (!PROBE_TASK_DISPATCH_TRACE) return owner._dispatchReactiveIntention(intention);
  local kind = (("kind" in intention) && intention.kind != null) ? intention.kind : "unknown";
  OpexLogTaskDispatchTrace("INTENT_ENTER", kind, "-");
  local dispatched = owner._dispatchReactiveIntention(intention);
  OpexLogTaskDispatchTrace("INTENT_EXIT", kind, "-", "dispatched=" + (dispatched ? 1 : 0));
  return dispatched;
}
/* C56 : tranche de travailleur. Une trace par travailleur (WORKER_ENTER a la premiere tranche,
 * WORKER_EXIT a la derniere) et non par tranche : un A* rail en compte des milliers. Les tranches
 * s'intercalent avec la file de fond, d'ou le cumul `step_ops` propre au travailleur. */
function OpexTraceWorkerStep(worker, opsBudget, deadlineTick)
{
  if (!PROBE_TASK_DISPATCH_TRACE) return OpexWorkerStep(worker, opsBudget, deadlineTick);
  if (TASK_TRACE_WORKER_ACC == null || TASK_TRACE_WORKER_ACC.worker != worker) {
    ::TASK_TRACE_WORKER_ACC = { worker = worker, kind = worker.kind, steps = 0, ops = 0 };
    OpexLogTaskDispatchTrace("WORKER_ENTER", worker.kind, "-");
  }
  local acc = TASK_TRACE_WORKER_ACC;
  local mark = OpexOpsMeasureBegin();
  local outcome = OpexWorkerStep(worker, opsBudget, deadlineTick);
  acc.ops += OpexOpsMeasureEnd(mark);
  acc.steps++;
  if (outcome == "done" || outcome == "cancelled") {
    OpexLogTaskDispatchTrace("WORKER_EXIT", acc.kind, "-", "outcome=" + outcome + " steps=" + acc.steps
                   + " step_ops=" + acc.ops);
    ::TASK_TRACE_WORKER_ACC = null;
  }
  return outcome;
}
/* Horloge d'opcodes monotone, meme convention qu'OpexOpsMeasureEnd : un tick franchi compte pour
 * OPS_PER_TICK. La difference entre deux traces C56 donne le cout d'une etape. */
function OpexOpsClock()
{
  return AIController.GetTick() * OPS_PER_TICK + (OPS_PER_TICK - AIController.GetOpsTillSuspend());
}
/* C52 : gate dedie et autonome. La sonde observe aussi quand la reparation est desarmee. */
function OpexLogAutoreplaceProbe(fields)
{
  if (!PROBE_AUTOREPLACE_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C52_AUTOREPLACE " + fields);
}
/* C52 : gate dedie et autonome. La sonde ne publie que son propre ledger annuel. */
function OpexLogEventExposureProbe(fields)
{
  if (!PROBE_EVENT_EXPOSURE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C52_EVENT_EXPOSURE " + fields);
}
/* Observe une paire au point meme ou le filtre d'origine route la voit. Cette fonction ne
 * retourne rien et n'ecrit que le ledger de sonde ; elle ne participe a aucun predicat. */
function OpexObserveRoadOriginRelax(kind, lines, src, dst, srcServed, dstServed)
{
  if (!PROBE_ROAD_ORIGIN_RELAX || LEDGER_ROAD_ORIGIN_RELAX == null) return;
  LEDGER_ROAD_ORIGIN_RELAX.candidates_seen++;
  if (!srcServed && !dstServed) return;
  LEDGER_ROAD_ORIGIN_RELAX.rejected_total++;
  if (srcServed && dstServed) {
    LEDGER_ROAD_ORIGIN_RELAX.both_served++;
    return;
  }
  LEDGER_ROAD_ORIGIN_RELAX.one_served++;
  if (kind == "pax") LEDGER_ROAD_ORIGIN_RELAX.one_served_pax++;
  else LEDGER_ROAD_ORIGIN_RELAX.one_served_freight++;
  /* Cle disponible ici : meme paire geometrique, dans un sens ou dans l'autre, a moins de
   * ORIGIN_SEPARATION des deux originA/originB d'une ligne route existante. */
  if (OpexRoadPairServed(lines, src, dst)) LEDGER_ROAD_ORIGIN_RELAX.duplicate_exact++;
}
/* C55 : observateur des revalidations PAX bloquees par une origine deja servie. */
function OpexObserveRoadPaxRevalidated(isOriginBlocked)
{
  if (!PROBE_ROAD_PAX_TRACE || LEDGER_ROAD_PAX_TRACE == null) return;
  LEDGER_ROAD_PAX_TRACE.revalidated++;
  if (isOriginBlocked) LEDGER_ROAD_PAX_TRACE.origin_blocked++;
}
function OpexScarcityModeVehicleType(mode)
{
  if (mode == "rail") return AIVehicle.VT_RAIL;
  if (mode == "road") return AIVehicle.VT_ROAD;
  if (mode == "air" || mode == "fleet") return AIVehicle.VT_AIR;
  if (mode == "water") return AIVehicle.VT_WATER;
  return -1;
}
function OpexScarcityIsMapFailure(passDiscards, rank)
{
  foreach (discard in passDiscards) {
    if (discard.rank != rank) continue;
    if (discard.reason == "build_failed" || discard.reason == "plan_failed"
        || discard.reason == "too_close" || discard.reason == "too_close_hard"
        || discard.reason == "too_close_no_join") return true;
  }
  return false;
}
/* C41.47 : un evenement par liberation, pas un accumulateur annuel -- les liberations sont
 * rares (motif observe : quelques par partie), la mesure interessante est LEQUEL candidat et
 * QUAND, pas un total. */
function OpexLogRailCashRelease(fields)
{
  if (!PROBE_RAIL_DOMINATION) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_CASH_RELEASE " + fields);
}
/* C41.48 : un evenement par frontiere de tranche -- la frequence de declenchement EST la
 * mesure (repond a "sur combien de frontieres le test C41.49 aurait-il seulement l'occasion
 * de s'appliquer ?"), donc pas d'agregat qui la masquerait. */
function OpexLogRailDominationProbe(fields)
{
  if (!PROBE_RAIL_DOMINATION) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_DOMINATION_PROBE " + fields);
}
/* C41.49 : son propre gate, comme C41.46/C41.47/C41.48 -- OpexC41SchedulerLog et
 * OpexC41RailDominationLog l'auraient sinon silencieusement avale (piege deja trouve trois fois). */
function OpexLogProjectsFallthrough(fields)
{
  if (!PROBE_PROJECTS_FALLTHROUGH) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_PROJECTS_FALLTHROUGH_PROBE " + fields);
}
/* C39.5 : gate propre -- ne jamais reutiliser celui d'une autre sonde, sinon armer seulement
 * c39_projects_cadence_probe rendrait le canal silencieux. */
function OpexLogProjectsCadenceProbe(fields)
{
  if (!PROBE_PROJECTS_CADENCE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C39_PROJECTS_CADENCE " + fields);
}
/* C39.6 : gate propre, INDEPENDANT de C39_PROJECTS_CADENCE_PROBE et de C41_RAIL_SLICE_LEDGER --
 * ne jamais reutiliser le gate d'une autre sonde (piege deja trouve trois fois dans ce depot :
 * un canal reutilise reste silencieux tant que SA propre variante n'est pas armee). */
function OpexLogPassClockProbe(fields)
{
  if (!LEDGER_PASS_CLOCK_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C39_PASS_CLOCK " + fields);
}
/* V95 item 1 : gate propre sous probe_scheduler. Ne pas reutiliser OpexC41SchedulerLog :
 * ce dernier reste silencieux si seuls certains flags C41 sont actifs. */
function OpexSchedIdleLog(kind, fields)
{
  if (!LEDGER_SCHED_IDLE_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
function OpexLogLayerStalenessProbe(kind, fields)
{
  if (!LEDGER_STALENESS_ENABLED) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
/* Contrat C41.14 : le hint est une borne prudente d'admission, pas une moyenne ni un budget
 * reserve. Le scheduler ne le lit pas encore pour executer : cette phase mesure seulement si le
 * point d'entree cible pourrait tenir dans le reliquat du tick courant. */
function OpexGetMicrotaskOpsHint(layer)
{
  if (layer == "catalog.water") return 350;
  return -1;
}
/* C41.4 reste observable sans armer C39 : c'est un inventaire de l'evenement, pas une
 * invalidation de catalogue. */
function OpexLogVehicleLostProbe(fields)
{
  if (!PROBE_VEHICLE_LOST) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_VEHICLE_LOST " + fields);
}
function OpexLogRailLostDetailProbe(fields)
{
  if (!PROBE_RAIL_LOST_DETAIL) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_LOST " + fields);
}
/* Gate C54 autonome : AIDate et AILog ne sont atteignables que si le reglage C54 est actif. */
function OpexLogVehicleOrdersProbe(fields)
{
  if (!PROBE_VEHICLE_ORDERS) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C54_VEHICLE_ORDERS " + fields);
}
function OpexLogRailLostTopology(fields)
{
  if (!PROBE_RAIL_LOST_TOPOLOGY) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_LOST_TOPOLOGY " + fields);
}
function OpexLogRailLostPhysical(fields)
{
  if (!PROBE_RAIL_LOST_PHYSICAL) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_LOST_PHYSICAL " + fields);
}
function OpexLogRailSignalRepair(kind, fields)
{
  if (!RAIL_LOST_SIGNAL_REPAIR) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
function OpexLogRailLostConnectivity(fields)
{
  if (!PROBE_RAIL_LOST_CONNECTIVITY) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C41_RAIL_LOST_CONNECTIVITY " + fields);
}
function OpexLogRailJunctionRepair(kind, fields)
{
  if (!RAIL_LOST_JUNCTION_REPAIR) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}
function OpexFormatBestProjectSig(projects)
{
  if (projects == null || !("best" in projects) || projects.best == null || projects.best.len() == 0) {
    return "none";
  }
  local project = projects.best[0];
  return project.mode + ":" + project.src + ":" + project.dst;
}
function OpexFormatLayerRevisions(revisions)
{
  return "c=" + revisions.catalog.cargos + "," + revisions.catalog.towns + ","
         + revisions.catalog.industries + "," + revisions.catalog.rail + ","
         + revisions.catalog.road + "," + revisions.catalog.air + ","
         + revisions.catalog.water + " d=" + revisions.candidates.rail + ","
         + revisions.candidates.road + "," + revisions.candidates.air + ","
         + revisions.candidates.water + " p=" + revisions.portfolio + " s="
         + revisions.selection;
}
/* Le moteur a-t-il survecu au filtre propre a son mode ? Ce n'est pas une decision de
 * construction : C39.3 mesure precisement si le catalogue aurait une raison de propager l'event. */
function OpexCatalogContainsEngine(catalog, engine, mode)
{
  if (catalog == null) return false;
  if (mode == "rail") {
    if (catalog.railLocos != null) foreach (loco in catalog.railLocos) if (loco.id == engine) return true;
    if (catalog.wagonByCargo != null) foreach (cargo, wagon in catalog.wagonByCargo) if (wagon.id == engine) return true;
  } else if (mode == "road") {
    if (catalog.roadEngineByCargo != null) foreach (cargo, vehicle in catalog.roadEngineByCargo) if (vehicle.id == engine) return true;
  } else if (mode == "air") {
    if (catalog.plane != null && catalog.plane.id == engine) return true;
    if (catalog.airCombos != null) foreach (combo in catalog.airCombos) if (combo.plane.id == engine) return true;
  } else if (mode == "water") {
    if (catalog.ships != null) foreach (ship in catalog.ships) if (ship.id == engine) return true;
  }
  return false;
}
/* `retained=0` air signifie seulement que le moteur n'est pas le gagnant de `airCombos`.
 * Cette sonde separe les filtres eliminatoires de la domination capacite/vitesse, sans modifier
 * l'algorithme de selection. */
function OpexDiagnoseUnusedAirEngine(catalog, engine)
{
  if (catalog == null || !AIEngine.IsValidEngine(engine)) return "invalid";
  if (!AIEngine.IsBuildable(engine)) return "not_buildable";
  if (catalog.paxCargo < 0 || !AIEngine.CanRefitCargo(engine, catalog.paxCargo)) return "no_pax_refit";
  local planeType = AIEngine.GetPlaneType(engine);
  if (planeType != AIAirport.PT_SMALL_PLANE && planeType != AIAirport.PT_BIG_PLANE) return "unsupported_type";
  if (AIEngine.GetCapacity(engine) <= 0) return "zero_capacity";
  if (OpexCatalogContainsEngine(catalog, engine, "air")) return "selected";
  return "dominated";
}
function OpexPortfolioRefreshProbeLog(fields)
{
  if (!PORTFOLIO_REFRESH_PROBE) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " PORTFOLIO_REFRESH_PROBE " + fields);
}

/* C69 : cle d'identite stable d'un candidat ou projet construit */
function OpexCandidateOrProjectKey(p)
{
  if (p == null) return "none";
  if (!("mode" in p) && ("src" in p) && ("dst" in p) && ("cargo" in p) && ("kind" in p)) {
    return "rail|" + p.src + "|" + p.dst + "|" + p.cargo + "|" + p.kind;
  }
  return OpexProjectAttemptKey(p);
}

/* C69 : somme GetProfitLastYear de l'ensemble des vehicules de la compagnie (controle F_veh) */
function OpexSumCompanyFleetLastProfit()
{
  local total = 0;
  local vl = AIVehicleList();
  foreach (v, _ in vl) {
    if (AIVehicle.IsValidVehicle(v)) {
      total += AIVehicle.GetProfitLastYear(v);
    }
  }
  return total;
}

/* C69 : mediane d'une liste de nombres reels sans mutation */
function OpexMedianFloat(values)
{
  local n = values.len();
  if (n == 0) return 0.0;
  local copy = [];
  foreach (v in values) copy.append(v);
  for (local i = 1; i < n; i++) {
    local v = copy[i];
    local j = i;
    while (j > 0 && copy[j - 1] > v) {
      copy[j] = copy[j - 1];
      j--;
    }
    copy[j] = v;
  }
  if (n % 2 == 1) return copy[n / 2];
  return (copy[n / 2 - 1] + copy[n / 2]) / 2.0;
}

/* C69/C75 : calcul factorise du flux d'exploitation journalier F sur les 4 derniers trimestres complets */
function OpexComputeOperatingCashFlow(now = null)
{
  if (now == null) now = AIDate.GetCurrentDate();
  local curYear = AIDate.GetYear(now);
  local curMonth = AIDate.GetMonth(now);
  local curQuarterIdx = (curMonth - 1) / 3;
  local totalCompletedQuarters = (curYear - OPEX_START_YEAR) * 4 + curQuarterIdx;

  local F = 0.0;
  local daysCovered = 0;
  if (totalCompletedQuarters > 0) {
    local numQ = totalCompletedQuarters < 4 ? totalCompletedQuarters : 4;
    local curQuarterStartMonth = curQuarterIdx * 3 + 1;
    local curQuarterStartDate = AIDate.GetDate(curYear, curQuarterStartMonth, 1);
    local T = totalCompletedQuarters;
    local windowStartQuarter = T - numQ;
    local windowStartYear = OPEX_START_YEAR + (windowStartQuarter / 4);
    local windowStartMonth = (windowStartQuarter % 4) * 3 + 1;
    local windowStartDate = AIDate.GetDate(windowStartYear, windowStartMonth, 1);
    daysCovered = curQuarterStartDate - windowStartDate;

    if (daysCovered > 0) {
      local sumNet = 0.0;
      for (local q = 1; q <= numQ; q++) {
        local inc = AICompany.GetQuarterlyIncome(AICompany.COMPANY_SELF, q);
        local exp = AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, q);
        sumNet += (inc.tofloat() + exp);
      }
      /* GetQuarterlyIncome + GetQuarterlyExpenses excluent construction et achats de vehicules
       * (mesure C69 : -3,7 kGBP de depenses pour 278 kGBP investis au meme trimestre) : sumNet est
       * deja le flux d'exploitation. Ajouter I le compterait deux fois. */
      local numerator = sumNet;
      if (numerator > 0.0) {
        F = numerator / daysCovered.tofloat();
      }
    }
  }

  return {
    F = F,
    daysCovered = daysCovered
  };
}

function OpexBuildWindowDays(now)
{
  const BUILD_WINDOW_YEAR_DAYS = 365;
  local days = now - AIDate.GetDate(OPEX_START_YEAR, 1, 1);
  if (days < 1) return 1;
  return days < BUILD_WINDOW_YEAR_DAYS ? days : BUILD_WINDOW_YEAR_DAYS;
}

/* Deux producteurs, uniquement par ajout en queue. Un nouveau tableau (chargement,
 * remise a zero ou restauration de diagnostic) est reverifie en entier. Si les
 * dates reculent, conserver le filtre historique jusqu'au retour a l'ordre.
 * slice laisse intact le tableau garde par le diagnostic de selection. */
function OpexBuildWindowDates(dates, cutoff, order)
{
  local n = dates.len();
  local i = order.dates == dates && order.checked <= n ? order.checked : 0;
  if (i == 0) i = 1;
  for (; i < n; i++) {
    if (dates[i] >= dates[i - 1]) continue;
    local kept = [];
    for (local j = 0; j < n; j++)
      if (dates[j] >= cutoff) kept.append(dates[j]);
    return kept;
  }
  local first = 0;
  while (first < n && dates[first] < cutoff) first++;
  if (first > 0) dates = dates.slice(first);
  order.dates = dates;
  order.checked = n - first;
  return dates;
}

/* C69 : calcul unique de F, tau et K_dec par appel de selection */
function OpexComputeDiscountFactor()
{
  local now = AIDate.GetCurrentDate();
  local flow = OpexComputeOperatingCashFlow(now);
  local F = flow.F;
  local daysCovered = flow.daysCovered;

  local D = OpexBuildWindowDays(now);

  local N = 0;
  if (DISCOUNT_BUILD_DATES != null) {
    DISCOUNT_BUILD_DATES = OpexBuildWindowDates(DISCOUNT_BUILD_DATES, now - D, DISCOUNT_BUILD_ORDER);
    N = DISCOUNT_BUILD_DATES.len();
  }

  local tau = 0.0;
  local K_dec = 0;
  if (N > 0 && F > 0.0) {
    tau = D.tofloat() / N.tofloat();
    K_dec = (F * tau).tointeger();
    if (K_dec < 0) K_dec = 0;
  }

  return {
    F = F,
    tau = tau,
    K_dec = K_dec,
    D = D,
    N = N,
    daysCovered = daysCovered
  };
}

/* C75 : enregistre la date d'une passe de _tryBuildProjects et purge au-dela de la fenetre */
function OpexChainBuildRecordPassDate(now = null)
{

  if (CHAIN_BUILD_PASS_DATES == null) CHAIN_BUILD_PASS_DATES = [];
  if (now == null) now = AIDate.GetCurrentDate();
  CHAIN_BUILD_PASS_DATES.append(now);

  local D = OpexBuildWindowDays(now);

  CHAIN_BUILD_PASS_DATES = OpexBuildWindowDates(CHAIN_BUILD_PASS_DATES, now - D, CHAIN_BUILD_PASS_ORDER);
}

/* C75 : calcul de K_pass = F * tau_pass sur la fenetre glissante min(365, jours depuis debut).
 * Moins de 2 passes dans la fenetre => K_pass = 0. */
function OpexComputeChainBuildFactor(now = null)
{
  if (now == null) now = AIDate.GetCurrentDate();
  local flow = OpexComputeOperatingCashFlow(now);
  local F = flow.F;

  local D = OpexBuildWindowDays(now);

  local N = 0;
  if (CHAIN_BUILD_PASS_DATES != null) {
    CHAIN_BUILD_PASS_DATES = OpexBuildWindowDates(CHAIN_BUILD_PASS_DATES, now - D, CHAIN_BUILD_PASS_ORDER);
    N = CHAIN_BUILD_PASS_DATES.len();
  }

  local tau_pass = 0.0;
  local K_pass = 0;
  if (N >= 2 && F > 0.0) {
    tau_pass = D.tofloat() / N.tofloat();
    K_pass = (F * tau_pass).tointeger();
    if (K_pass < 0) K_pass = 0;
  }

  return {
    F = F,
    tau_pass = tau_pass,
    K_pass = K_pass,
    D = D,
    N = N,
    daysCovered = flow.daysCovered
  };
}

/* C75 : reinitialise le registre annuel de passes et chantiers */
function OpexChainBuildResetLedger()
{
  /* C75_PASS_DATES et K_pass restent decisionnels. Les compteurs annuels ne
   * servent qu'aux consommateurs de diagnostic C49/UB et C69/c75_year :
   * sans eux, aucun lecteur, donc aucun compteur (PUB-25, 04/12). */
  if (!LEDGER_SCARCITY_ENABLED && !PROBE_BOTTLENECK_ENABLED) {
    CHAIN_BUILD_YEAR_LEDGER = null;
    return;
  }
  CHAIN_BUILD_YEAR_LEDGER = {
    passes = 0,
    builds = 0,
    multi_passes = 0
  };
}

/* C75 bis : registre separe pour que le chemin c75_kpass_bypass=0 ne fasse
 * aucun comptage supplementaire a chaque passe. */
function OpexChainBypassResetLedger(year = -1)
{
  /* Le registre n'est lu que par ses emetteurs C75_BYPASS et panneaux C7*.
   * Les decisions utilisent c75BypassConsumed local, pas ce registre.
   * Ne jamais retirer les traces sous DEBUG_SIGNS/DECISION_LOG ; sans eux,
   * aucun lecteur, donc aucun registre (PUB-25, 04/12). */
  if (!DEBUG_SIGNS && !DECISION_LOG) {
    CHAIN_BUILD_BYPASS_LEDGER = null;
    CHAIN_BUILD_BYPASS_YEAR = -1;
    return;
  }
  CHAIN_BUILD_BYPASS_LEDGER = {
    eligible = 0,
    consumed = 0,
    fleet_consumed = 0,
    stop_k_pass = 0,
    stop_cash = 0,
    stop_rail_search = 0,
    stop_list_end = 0,
    stop_other = 0
  };
  CHAIN_BUILD_BYPASS_YEAR = year;
}

function OpexChainBypassEnsureYear(year)
{
  if (!DEBUG_SIGNS && !DECISION_LOG) return;
  if (CHAIN_BUILD_BYPASS_LEDGER == null) {
    OpexChainBypassResetLedger(year);
    return;
  }
  if (CHAIN_BUILD_BYPASS_YEAR < 0) {
    CHAIN_BUILD_BYPASS_YEAR = year;
    return;
  }
  if (CHAIN_BUILD_BYPASS_YEAR != year) {
    OpexChainBypassFlushYear(CHAIN_BUILD_BYPASS_YEAR);
    CHAIN_BUILD_BYPASS_YEAR = year;
  }
}

function OpexChainBypassProjectKind(project)
{
  if (project == null) return "unknown";
  if (("kind" in project) && project.kind != null) return project.kind;
  if (("payload" in project) && project.payload != null &&
      ("kind" in project.payload) && project.payload.kind != null) return project.payload.kind;
  return "unknown";
}

function OpexChainBypassModeCode(project)
{
  if (project == null || !("mode" in project)) return "?";
  if (project.mode == "air") return "A";
  if (project.mode == "rail") return "T";
  if (project.mode == "road") return "R";
  if (project.mode == "water") return "W";
  if (project.mode == "fleet") return "F";
  return "?";
}

function OpexChainBypassKindCode(project)
{
  local kind = OpexChainBypassProjectKind(project);
  if (kind == "pax") return "P";
  if (kind == "freight") return "F";
  if (kind == "fleet") return "L";
  return "U";
}

function OpexChainBypassRecordEligible(year, project, financeCapital, availableCapital, kPass, builtBefore, alreadyConsumed)
{
  if (!DEBUG_SIGNS && !DECISION_LOG) return;
  if (CHAIN_BUILD_BYPASS_LEDGER == null) OpexChainBypassResetLedger();
  local mode = (project != null && ("mode" in project)) ? project.mode : "unknown";
  local isFleet = mode == "fleet" ? 1 : 0;
  CHAIN_BUILD_BYPASS_LEDGER.eligible++;
  OpexDiagLog("C75_BYPASS phase=eligible year=" + year
      + " mode=" + mode
      + " kind=" + OpexChainBypassProjectKind(project)
      + " capital=" + financeCapital
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
      + " available=" + availableCapital
      + " k_pass=" + kPass + " built_before=" + builtBefore
      + " already_consumed=" + (alreadyConsumed ? 1 : 0)
      + " fleet=" + isFleet);
}

function OpexChainBypassRecordConsumed(year, project, financeCapital, availableCapital, kPass, builtBefore)
{
  if (!DEBUG_SIGNS && !DECISION_LOG) return;
  if (CHAIN_BUILD_BYPASS_LEDGER == null) OpexChainBypassResetLedger();
  local mode = (project != null && ("mode" in project)) ? project.mode : "unknown";
  local isFleet = mode == "fleet" ? 1 : 0;
  CHAIN_BUILD_BYPASS_LEDGER.consumed++;
  CHAIN_BUILD_BYPASS_LEDGER.fleet_consumed += isFleet;
  OpexDiagLog("C75_BYPASS phase=consumed year=" + year
      + " mode=" + mode
      + " kind=" + OpexChainBypassProjectKind(project)
      + " capital=" + financeCapital
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF)
      + " available=" + availableCapital
      + " k_pass=" + kPass + " built_before=" + builtBefore
      + " fleet=" + isFleet);
  /* Le defaut skip=0 conserve le journal. Le panneau est deja jete par
   * OpexSign quand le bit 2 est eteint : ne pas payer la chaine avant. */
  if (DEBUG_SIGNS) {
    local modeChar = OpexChainBypassModeCode(project);
    local kindChar = OpexChainBypassKindCode(project);
    OpexSign(AIMap.GetTileIndex(3, 7), "C7C|" + (year % 100) + "|" + modeChar + "|" + kindChar
        + "|" + (financeCapital / 1000) + "|" + (availableCapital / 1000)
        + "|" + (kPass / 1000));
  }
}

function OpexChainBypassRecordStop(stopReason)
{
  if (CHAIN_BUILD_BYPASS_LEDGER == null || stopReason == null) return;
  if (stopReason == "k_pass") CHAIN_BUILD_BYPASS_LEDGER.stop_k_pass++;
  else if (stopReason == "cash") CHAIN_BUILD_BYPASS_LEDGER.stop_cash++;
  else if (stopReason == "rail_search") CHAIN_BUILD_BYPASS_LEDGER.stop_rail_search++;
  else if (stopReason == "list_end") CHAIN_BUILD_BYPASS_LEDGER.stop_list_end++;
  else CHAIN_BUILD_BYPASS_LEDGER.stop_other++;
}

function OpexChainBypassFlushYear(year)
{
  if (CHAIN_BUILD_BYPASS_LEDGER == null) return;
  OpexDiagLog("C75_BYPASS phase=year year=" + year
      + " eligible=" + CHAIN_BUILD_BYPASS_LEDGER.eligible
      + " consumed=" + CHAIN_BUILD_BYPASS_LEDGER.consumed
      + " fleet_consumed=" + CHAIN_BUILD_BYPASS_LEDGER.fleet_consumed
      + " stop_k_pass=" + CHAIN_BUILD_BYPASS_LEDGER.stop_k_pass
      + " stop_cash=" + CHAIN_BUILD_BYPASS_LEDGER.stop_cash
      + " stop_rail_search=" + CHAIN_BUILD_BYPASS_LEDGER.stop_rail_search
      + " stop_list_end=" + CHAIN_BUILD_BYPASS_LEDGER.stop_list_end
      + " stop_other=" + CHAIN_BUILD_BYPASS_LEDGER.stop_other);
  if (DEBUG_SIGNS) {
    OpexSign(AIMap.GetTileIndex(3, 8), "C7Y|" + (year % 100)
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.eligible
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.consumed
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.fleet_consumed);
    OpexSign(AIMap.GetTileIndex(3, 9), "C7S|" + (year % 100)
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.stop_k_pass
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.stop_cash
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.stop_rail_search
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.stop_list_end
        + "|" + CHAIN_BUILD_BYPASS_LEDGER.stop_other);
  }
  OpexChainBypassResetLedger();
}

/* C75 : enregistre le resultat d'une passe et publie phase=c75_pass si au moins 1 chantier */
function OpexChainBuildRecordOutcome(year, builtCount, c75KPassData, stopReason)
{

  if (CHAIN_BUILD_YEAR_LEDGER != null) {
    CHAIN_BUILD_YEAR_LEDGER.builds += builtCount;
    if (builtCount > 1) CHAIN_BUILD_YEAR_LEDGER.multi_passes++;
  }
  if (builtCount > 0 && PROBE_BOTTLENECK_ENABLED) {
    local kPass = (c75KPassData != null) ? c75KPassData.K_pass : 0;
    local tauPass = (c75KPassData != null) ? c75KPassData.tau_pass : 0.0;
    local fVal = (c75KPassData != null) ? c75KPassData.F : 0.0;
    local reason = (stopReason != null) ? stopReason : "list_end";
    OpexLogBottleneckProbe("phase=c75_pass year=" + year + " built=" + builtCount
        + " k_pass=" + kPass + " tau_pass=" + tauPass + " F=" + fVal
        + " stop=" + reason);
  }
}

/* C80 tache 5 : sonde passive sous probe_portfolio comptant les projets rejetes par le filtre marginal */
function OpexRecordMarginalFloorDiscard(year, rank, project)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  local predProfit = (project != null && ("profitAnnual" in project)) ? project.profitAnnual : 0;
  local calibProfit = (project != null) ? OpexCalibratedProfit(project) : predProfit;
  if (MARGINAL_FLOOR_LEDGER != null) {
    MARGINAL_FLOOR_LEDGER.discards++;
    MARGINAL_FLOOR_LEDGER.discard_profit += predProfit;
  }
  local mode = (project != null && ("mode" in project)) ? project.mode : "unknown";
  local financeCap = (project != null) ? OpexProjectFinanceCapital(project) : 0;
  local vehs = OpexProjectVehicleCount(project);
  local calibInt = (calibProfit != null && typeof(calibProfit) == "float") ? calibProfit.tointeger() : calibProfit;
  OpexLogBottleneckProbe("phase=marginal_discard year=" + year + " rank=" + rank + " mode=" + mode
      + " P=" + predProfit + " P_calib=" + calibInt
      + " vehs=" + vehs + " C=" + financeCap
      + " tot_discards=" + (MARGINAL_FLOOR_LEDGER != null ? MARGINAL_FLOOR_LEDGER.discards : 0)
      + " tot_discard_profit=" + (MARGINAL_FLOOR_LEDGER != null ? MARGINAL_FLOOR_LEDGER.discard_profit : 0));
}

/* C75 : publication annuelle du registre de passes et chantiers */
function OpexChainBuildFlushYear(year)
{
  if (!PROBE_BOTTLENECK_ENABLED || CHAIN_BUILD_YEAR_LEDGER == null) return;
  if (year < OPEX_START_YEAR) return;

  OpexLogBottleneckProbe("phase=c75_year year=" + year + " passes=" + CHAIN_BUILD_YEAR_LEDGER.passes
      + " builds=" + CHAIN_BUILD_YEAR_LEDGER.builds + " multi_passes=" + CHAIN_BUILD_YEAR_LEDGER.multi_passes);

  if (MARGINAL_FLOOR_LEDGER != null && MARGINAL_FLOOR_LEDGER.discards > 0) {
    OpexLogBottleneckProbe("phase=c80_marginal_year year=" + year
        + " discards=" + MARGINAL_FLOOR_LEDGER.discards
        + " discard_profit=" + MARGINAL_FLOOR_LEDGER.discard_profit);
    MARGINAL_FLOOR_LEDGER.discards = 0;
    MARGINAL_FLOOR_LEDGER.discard_profit = 0;
  }

  OpexChainBuildResetLedger();
}

/* C72 : cache journalier de K_dec, utilise par les decisions C121 et les feeders,
 * ainsi que par les sondes du choix d'avion. */
function OpexGetCachedDiscountFactor()
{
  local today = AIDate.GetCurrentDate();
  if (DISCOUNT_CACHED_DATE == today) return DISCOUNT_CACHED_VALUE;
  local data = OpexComputeDiscountFactor();
  DISCOUNT_CACHED_DATE = today;
  DISCOUNT_CACHED_VALUE = data.K_dec;
  return DISCOUNT_CACHED_VALUE;
}

/* C73 : sonde passive vivier et passes du portefeuille (C69 etape 1) */
function OpexPoolStatsInitMode()
{
  return {
    examined = 0,
    rejections = {},
    produced = 0,
    after_topk = 0,
    to_select = 0,
    affordable = 0,
    selected = 0
  };
}

function OpexPoolPipelineResetLedger()
{
  POOL_PIPELINE_LEDGER = {
    flushedYear = -1,
    passes = {
      count = 0,
      empty = 0,
      built = 0,
      sum_cash = 0.0,
      sum_avail = 0.0
    },
    modes = {
      rail = OpexPoolStatsInitMode(),
      road = OpexPoolStatsInitMode(),
      air = OpexPoolStatsInitMode(),
      water = OpexPoolStatsInitMode(),
      fleet = OpexPoolStatsInitMode()
    }
  };
}

function OpexPoolPipelineRecordExamined(mode, count = 1)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  if (!(mode in POOL_PIPELINE_LEDGER.modes)) return;
  POOL_PIPELINE_LEDGER.modes[mode].examined += count;
}

function OpexPoolPipelineRecordReject(mode, reason, count = 1)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  if (!(mode in POOL_PIPELINE_LEDGER.modes)) return;
  local m = POOL_PIPELINE_LEDGER.modes[mode];
  if (reason in m.rejections) {
    m.rejections[reason] += count;
  } else {
    m.rejections[reason] <- count;
  }
}

function OpexPoolPipelineRecordProduced(mode, produced, afterTopK)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  if (!(mode in POOL_PIPELINE_LEDGER.modes)) return;
  POOL_PIPELINE_LEDGER.modes[mode].produced += produced;
  POOL_PIPELINE_LEDGER.modes[mode].after_topk += afterTopK;
}

function OpexPoolPipelineRecordSelect(toSelectCounts, affordableCounts, selectedCounts)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  foreach (mode, m in POOL_PIPELINE_LEDGER.modes) {
    if (mode in toSelectCounts) m.to_select += toSelectCounts[mode];
    if (mode in affordableCounts) m.affordable += affordableCounts[mode];
    if (mode in selectedCounts) m.selected += selectedCounts[mode];
  }
}

function OpexPoolPipelineRecordPass(built, empty, cash, avail)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  local p = POOL_PIPELINE_LEDGER.passes;
  p.count++;
  if (built) p.built++;
  if (empty) p.empty++;
  p.sum_cash += cash.tofloat();
  p.sum_avail += avail.tofloat();
}

function OpexPoolPipelineFlushLedger(year)
{
  if (!PROBE_BOTTLENECK_ENABLED || POOL_PIPELINE_LEDGER == null) return;
  if (year < OPEX_START_YEAR) return;
  if (POOL_PIPELINE_LEDGER.flushedYear == year) return;

  local modeOrder = ["rail", "road", "air", "water", "fleet"];
  foreach (mode in modeOrder) {
    local m = POOL_PIPELINE_LEDGER.modes[mode];
    local line = "phase=vivier_year year=" + year + " mode=" + mode + " examined=" + m.examined;
    foreach (reason, cnt in m.rejections) {
      line += " rej_" + reason + "=" + cnt;
    }
    line += " produced=" + m.produced + " after_topk=" + m.after_topk
          + " to_select=" + m.to_select + " affordable=" + m.affordable + " selected=" + m.selected;
    OpexLogBottleneckProbe(line);
  }

  local p = POOL_PIPELINE_LEDGER.passes;
  local avgCash = p.count > 0 ? (p.sum_cash / p.count).tointeger() : 0;
  local avgAvail = p.count > 0 ? (p.sum_avail / p.count).tointeger() : 0;
  OpexLogBottleneckProbe("phase=passes_year year=" + year + " passes=" + p.count + " empty=" + p.empty
      + " built=" + p.built + " avg_cash=" + avgCash + " avg_avail=" + avgAvail);

  OpexPoolPipelineResetLedger();
  POOL_PIPELINE_LEDGER.flushedYear = year;
}

/* C80 : sonde incrementale air sous probe_portfolio */
function OpexRecordAirRebuildCount(kind)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  // La sonde peut etre activee sans passer par OpexLoadSettings.
  if (!("deferred" in OPEX_AIR_INC_REBUILD_COUNTS)) OPEX_AIR_INC_REBUILD_COUNTS.deferred <- 0;
  if (kind in OPEX_AIR_INC_REBUILD_COUNTS) {
    OPEX_AIR_INC_REBUILD_COUNTS[kind]++;
  }
}

function OpexFlushAirRebuildCounts(year)
{
  if (!PROBE_BOTTLENECK_ENABLED) return;
  if (!("deferred" in OPEX_AIR_INC_REBUILD_COUNTS)) OPEX_AIR_INC_REBUILD_COUNTS.deferred <- 0;
  OpexLogBottleneckProbe("phase=air_incremental_year year=" + year
      + " full=" + OPEX_AIR_INC_REBUILD_COUNTS.full
      + " targeted=" + OPEX_AIR_INC_REBUILD_COUNTS.targeted
      + " none=" + OPEX_AIR_INC_REBUILD_COUNTS.none
      + " deferred=" + OPEX_AIR_INC_REBUILD_COUNTS.deferred);
  OPEX_AIR_INC_REBUILD_COUNTS.full = 0;
  OPEX_AIR_INC_REBUILD_COUNTS.targeted = 0;
  OPEX_AIR_INC_REBUILD_COUNTS.none = 0;
  OPEX_AIR_INC_REBUILD_COUNTS.deferred = 0;
}

/* C76 : sonde passive sous C39_INVALIDATION_PROBE (probe_catalogue). */
function OpexLogLayerRegenProbe(fields)
{
  if (!PROBE_POOL_INVALIDATION) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " C76_REGEN " + fields);
}

function OpexLayerRegenProbeReset()
{
  LAYER_REGEN_PREV_STATE = null;
  LAYER_REGEN_YEAR_LEDGER = {};
  LAYER_REGEN_PENDING_EVENTS = { total = 0, by_type = {} };
}

function OpexLayerRegenObserveEvent(eventType)
{
  if (!PROBE_POOL_INVALIDATION || LAYER_REGEN_PENDING_EVENTS == null) return;
  LAYER_REGEN_PENDING_EVENTS.total++;
  local typeName = "other";
  if (eventType == AIEvent.ET_ENGINE_AVAILABLE || eventType == AIEvent.ET_ENGINE_PREVIEW) typeName = "engine";
  else if (eventType == AIEvent.ET_INDUSTRY_OPEN) typeName = "ind_open";
  else if (eventType == AIEvent.ET_INDUSTRY_CLOSE) typeName = "ind_close";
  else if (eventType == AIEvent.ET_TOWN_FOUNDED) typeName = "town_founded";
  else if (eventType == AIEvent.ET_SUBSIDY_OFFER || eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED
           || eventType == AIEvent.ET_SUBSIDY_AWARDED || eventType == AIEvent.ET_SUBSIDY_EXPIRED) typeName = "subsidy";
  else if (eventType == AIEvent.ET_VEHICLE_CRASHED || eventType == AIEvent.ET_VEHICLE_LOST
           || eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT || eventType == AIEvent.ET_VEHICLE_UNPROFITABLE
           || eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) typeName = "vehicle";
  else if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) typeName = "station";

  if (typeName in LAYER_REGEN_PENDING_EVENTS.by_type) {
    LAYER_REGEN_PENDING_EVENTS.by_type[typeName]++;
  } else {
    LAYER_REGEN_PENDING_EVENTS.by_type.rawset(typeName, 1);
  }
}

function OpexFormatDeltaPct(curr, prev)
{
  if (prev == null || prev == 0) return "0.00";
  local delta = (curr.tofloat() - prev.tofloat()) * 100.0 / prev.tofloat();
  local sign = "";
  if (delta < 0.0) {
    sign = "-";
    delta = -delta;
  }
  local whole = delta.tointeger();
  local frac = ((delta - whole) * 100.0 + 0.5).tointeger();
  if (frac >= 100) {
    whole += 1;
    frac -= 100;
  }
  local fracStr = frac < 10 ? "0" + frac : "" + frac;
  return sign + whole + "." + fracStr;
}

function OpexFormatRatioPct(num, den)
{
  if (den == null || den <= 0) return (num == 0) ? "100.00" : "0.00";
  local pct = (num.tofloat() * 100.0) / den.tofloat();
  if (pct > 100.0) pct = 100.0;
  if (pct < 0.0) pct = 0.0;
  local whole = pct.tointeger();
  local frac = ((pct - whole) * 100.0 + 0.5).tointeger();
  if (frac >= 100) {
    whole += 1;
    frac -= 100;
  }
  local fracStr = frac < 10 ? "0" + frac : "" + frac;
  return "" + whole + "." + fracStr;
}

function OpexListBuildableEngineIds(vehicleType)
{
  local res = {};
  local list = AIEngineList(vehicleType);
  for (local e = list.Begin(); !list.IsEnd(); e = list.Next()) {
    if (AIEngine.IsBuildable(e)) {
      res.rawset(e, true);
    }
  }
  return res;
}

function OpexCountAddedBuildableEngines(curr, prev)
{
  if (prev == null) return 0;
  local count = 0;
  foreach (e, _ in curr) {
    if (!(e in prev)) count++;
  }
  foreach (e, _ in prev) {
    if (!(e in curr)) count++;
  }
  return count;
}

function OpexLayerRegenProbeFlushYear(year)
{
  if (!PROBE_POOL_INVALIDATION || LAYER_REGEN_YEAR_LEDGER == null) return;
  if (year < OPEX_START_YEAR) return;
  local rec = (year in LAYER_REGEN_YEAR_LEDGER) ? LAYER_REGEN_YEAR_LEDGER[year] : {
    full = 0, incremental = 0, avoided = 0, ops_total = 0, days_total = 0,
    unchanged_deps = 0, top1_unchanged = 0, reasons = {}
  };
  local avoided = ("avoided" in rec) ? rec.avoided : 0;
  local reasonsStr = "";
  if ("reasons" in rec && typeof rec.reasons == "table") {
    local rList = [];
    foreach (r, count in rec.reasons) {
      rList.append(r + ":" + count);
    }
    if (rList.len() > 0) {
      reasonsStr = " reasons=" + rList[0];
      for (local i = 1; i < rList.len(); i++) {
        reasonsStr += "," + rList[i];
      }
    }
  }
  OpexLogLayerRegenProbe("phase=regen_year year=" + year
             + " full=" + rec.full
             + " avoided=" + avoided
             + " incremental=" + rec.incremental
             + " ops_total=" + rec.ops_total
             + " days_total=" + rec.days_total
             + " unchanged_deps=" + rec.unchanged_deps
             + " top1_unchanged=" + rec.top1_unchanged
             + reasonsStr);
}

/* V286 : releves RAIL echelonnes, avec au moins 30 jours de jeu entre les debuts
 * de passe. Le curseur parcourt au plus 16 entrees du tableau de lignes par passe,
 * tous modes compris ; seules les lignes rail valides produisent des releves.
 * Pour chaque cargo, seules les 4 premieres rames valides de capacite positive
 * sont relevees. Origine des bornes 30 jours, 16 entrees et 4 rames : commit
 * 0b33efba4588dac625fe7c43e1c29276b03de9d1 (26/10/2026), introduction de V286.
 * Au-dela de 16 entrees, parcourir le tableau demande plusieurs passes et peut
 * couvrir plusieurs mois. Le champ day est la date au debut de la passe : les
 * lectures sequentielles ne constituent pas un instantane atomique du reseau.
 * Les files en gare, charges et capacites sont lues pendant la passe ; la
 * production et le transport industriels portent sur le dernier mois. Le
 * transport industriel couvre toutes les compagnies, pas cette seule ligne.
 * Ni age des stocks, ni livraisons entre deux releves ne sont exposes ici.
 * Une valeur numerique absente vaut -1, pas zero.
 * Toutes les donnees sont transitoires : apres Load un echantillon repart de zero. */
function OpexSampleRailFlowSnapshots(lines)
{
  if (!RAIL_FLOW_PROBE_ENABLED || lines == null || lines.len() == 0) return;
  local day = AIDate.GetCurrentDate();
  if (RAIL_FLOW_LAST_DAY >= 0 && day - RAIL_FLOW_LAST_DAY < 30) return;
  RAIL_FLOW_LAST_DAY = day;

  /* Mesurer le cout reel de la passe ON, y compris lectures API et journaux
   * FLOW/VEH. V286_SAMPLE lui-meme est publie hors intervalle mesure. */
  local opsMark = OpexOpsMeasureBegin();
  local examined = 0;
  local railLines = 0;
  local cargoSamples = 0;
  local vehicleSamples = 0;
  local total = lines.len();
  if (RAIL_FLOW_CURSOR < 0 || RAIL_FLOW_CURSOR >= total) RAIL_FLOW_CURSOR = 0;
  local batch = total < 16 ? total : 16;
  for (local step = 0; step < batch; step++) {
    examined++;
    local index = (RAIL_FLOW_CURSOR + step) % total;
    local line = lines[index];
    if (line == null || !("mode" in line) || line.mode != "rail"
        || !("cargo" in line) || !AICargo.IsValidCargo(line.cargo)) continue;
    railLines++;
    local stA = ("stationA" in line) ? AIStation.GetStationID(line.stationA) : -1;
    local stB = ("stationB" in line) ? AIStation.GetStationID(line.stationB) : -1;
    local validA = AIStation.IsValidStation(stA);
    local validB = AIStation.IsValidStation(stB);
    local src = ("srcIndustry" in line) ? line.srcIndustry : -1;
    local validSrc = src != null && src >= 0 && AIIndustry.IsValidIndustry(src);
    local lineId = ("lineId" in line) ? line.lineId : -1;
    local cargos = [line.cargo];
    if (("cargo2" in line) && AICargo.IsValidCargo(line.cargo2)
        && line.cargo2 != line.cargo) cargos.append(line.cargo2);
    foreach (cargo in cargos) {
      cargoSamples++;
      local waitingA = validA ? AIStation.GetCargoWaiting(stA, cargo) : -1;
      local waitingB = validB ? AIStation.GetCargoWaiting(stB, cargo) : -1;
      local prod = validSrc ? AIIndustry.GetLastMonthProduction(src, cargo) : -1;
      /* Quantite en unites transportee depuis l'industrie par TOUTES compagnies,
       * jamais un delivre de notre ligne, ni un volume capte OpexAI. */
      local transportedAll = validSrc ? AIIndustry.GetLastMonthTransported(src, cargo) : -1;
      local pct = validSrc ? AIIndustry.GetLastMonthTransportedPercentage(src, cargo) : -1;
      OpexDiagLog("V286_FLOW day=" + day + " line=" + lineId + " cargo=" + AICargo.GetCargoLabel(cargo)
          + " station_a=" + stA + " station_b=" + stB + " wait_a=" + waitingA
          + " wait_b=" + waitingB + " source=" + src + " src_prod_last_month=" + prod
          + " src_transported_last_month_all=" + transportedAll
          + " src_transport_pct_all_companies=" + pct + " delivered_by_line=unknown stock_age=unknown");
      if (!("vehicles" in line) || line.vehicles == null) continue;
      local inspected = 0;
      foreach (v in line.vehicles) {
        if (inspected >= 4) break;
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) continue;
        local cap = AIVehicle.GetCapacity(v, cargo);
        if (cap <= 0) continue;
        inspected++;
        vehicleSamples++;
        local load = AIVehicle.GetCargoLoad(v, cargo);
        local fillPct = load >= 0 ? (100 * load / cap) : -1;
        local fillState = (load < 0) ? "unknown" : (load == 0 ? "empty" : (load >= cap ? "full" : "partial"));
        OpexDiagLog("V286_VEH day=" + day + " line=" + lineId + " cargo=" + AICargo.GetCargoLabel(cargo)
            + " vehicle=" + v + " capacity=" + cap + " load=" + load
            + " fill_pct=" + fillPct + " state=" + fillState);
      }
    }
  }
  RAIL_FLOW_CURSOR = (RAIL_FLOW_CURSOR + batch) % total;
  local measuredOps = OpexOpsMeasureEnd(opsMark);
  OpexDiagLog("V286_SAMPLE day=" + day + " ops=" + measuredOps
      + " total_lines=" + total + " examined=" + examined + " rail=" + railLines
      + " cargo=" + cargoSamples + " vehicles_cargo=" + vehicleSamples);
}

/* V309 : observation passive des tours et de leur budget d'opcodes. La mesure
 * n'est allouee qu'avec v309_idle_probe=1 ; sans decision_log, aucun journal.
 * L'identite du projet est stable entre regenerations, jamais celle du payload. */
function OpexIdleProbeRevisionKey(ai)
{
  local r = ai._c76Revisions;
  if (r == null || r.engines == null) return null;
  return r.towns + "|" + r.industries + "|" + r.lines + "|"
      + r.engines.rail + "|" + r.engines.road + "|" + r.engines.air + "|"
      + r.engines.water + "|" + OPEX_LINES_REVISION + "|" + OPEX_ABANDON_REVISION
      + "|" + OPEX_AIR_SITE_EPOCH + "|" + OPEX_AIR_ROLLBACK_REVISION;
}

/* Le selecteur conserve dans stats le prochain prix refuse par manque de
 * capital. Lire ce prix quand best est vide ; ne pas inventer son identite.
 * Le parcours de best (jusqu'a 64 entrees) n'est refait qu'au changement
 * d'estampille, d'array, de longueur ou de statistique de financement. */
function OpexIdleProbeInspectPool(ai, state)
{
  local portfolio = ai._projects;
  local best = portfolio != null && ("best" in portfolio) ? portfolio.best : null;
  local count = best != null ? best.len() : 0;
  local head = count > 0 ? best[0] : null;
  local nextCost = -1;
  local minCost = -1;
  if (portfolio != null && ("stats" in portfolio) && portfolio.stats != null) {
    local stats = portfolio.stats;
    if ("nextProjectCapital" in stats) nextCost = stats.nextProjectCapital;
    if ("minCapital" in stats) minCost = stats.minCapital;
  }
  if (state.cachedPortfolio == portfolio && state.cachedBest == best
      && state.cachedBestCount == count && state.cachedHead == head
      && state.cachedSelectStamp == SELECT_BISECT_STAMP
      && state.cachedNextCost == nextCost && state.cachedMinCost == minCost)
    return state.cachedProject;

  local bestKey = null;
  local minimumCost = null;
  local source = "unknown";
  if (best != null) {
    foreach (p in best) {
      if (p == null) continue;
      if (bestKey == null) bestKey = OpexCandidateOrProjectKey(p);
      local cost = OpexProjectFinanceCapital(p);
      if (cost <= 0) continue;
      if (minimumCost == null || cost < minimumCost) minimumCost = cost;
    }
    if (minimumCost != null) source = "funded";
  }
  if (minimumCost == null && count == 0) {
    if (nextCost > 0) minimumCost = nextCost;
    else if (minCost > 0 && portfolio != null && ("capitalBudget" in portfolio)
        && minCost > portfolio.capitalBudget) minimumCost = minCost;
    if (minimumCost != null) source = "unfunded_snapshot";
  }
  local result = { key = bestKey, cost = minimumCost, source = source };
  state.cachedPortfolio = portfolio;
  state.cachedBest = best;
  state.cachedBestCount = count;
  state.cachedHead = head;
  state.cachedSelectStamp = SELECT_BISECT_STAMP;
  state.cachedNextCost = nextCost;
  state.cachedMinCost = minCost;
  state.cachedProject = result;
  return result;
}

/* Dernier rapport comptable clos (trimestre 1), ramene a 30 jours par mois.
 * Avant le premier trimestre complet, la vitesse de financement est inconnue.
 * Les depenses trimestrielles de NoAI sont signees negativement. */
function OpexIdleProbeLastQuarterMonthlyNet()
{
  local date = AIDate.GetCurrentDate();
  local quarters = (AIDate.GetYear(date) - OPEX_START_YEAR) * 4
      + (AIDate.GetMonth(date) - 1) / 3;
  if (quarters <= 0) return null;
  return (AICompany.GetQuarterlyIncome(AICompany.COMPANY_SELF, 1).tofloat()
      + AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, 1).tofloat()) / 3.0;
}

function OpexIdleProbeFlushYear(state)
{
  if (!DECISION_LOG || state.loops <= 0) return;
  local blockBudget = state.uselessOps + state.sleepOps;
  local blocks = (blockBudget > 0) ? blockBudget / 430 : 0;
  local reportDate = AIDate.GetDate(state.year, state.month, 1);
  OpexDiagLog("OPEX " + state.year + "-" + state.month + "-"
      + AIDate.GetDayOfMonth(reportDate) + " V309_IDLE loops=" + state.loops
      + " useless=" + state.useless + " useless_ops=" + state.uselessOps
      + " sleep_ops=" + state.sleepOps + " wait_days=" + state.waitDays
      + " blocks=" + blocks + " cash_below=" + state.cashBelow
      + " cash_below_days=" + state.cashBelowDays
      + " unknown_cost_loops=" + state.unknownCostLoops
      + " unfunded_cost_loops=" + state.unfundedCostLoops
      + " stable_unfunded_loops=" + state.stableUnfundedLoops
      + " stable_unfunded_ops=" + state.stableUnfundedOps
      + " cost_source=" + state.costSource + " wait_capped=" + state.waitCapped
      + " money=" + state.cash + " min_cost=" + state.minCost
      + " net_month=" + state.netMonth);
}

function OpexIdleProbeLoopBegin()
{
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date), month = AIDate.GetMonth(date);
  local state = SCHED_IDLE_PROBE_STATE;
  if (state == null || state.year != year || state.month != month) {
    if (state != null) OpexIdleProbeFlushYear(state);
    state = { year = year, month = month, loops = 0, useless = 0,
        uselessOps = 0, sleepOps = 0, waitDays = -1, cashBelow = 0,
        cashBelowDays = 0, lastCashDate = -1, unknownCostLoops = 0,
        unfundedCostLoops = 0, costSource = "unknown", waitCapped = 0,
        stableUnfundedLoops = 0, stableUnfundedOps = 0,
        cash = -1, minCost = -1, netMonth = -1, netMeasured = false,
        priorRevision = state != null ? state.priorRevision : null,
        priorBest = state != null ? state.priorBest : null, mark = null,
        priorCost = state != null ? state.priorCost : null,
        priorSource = state != null ? state.priorSource : "unknown",
        cachedPortfolio = null, cachedBest = null, cachedBestCount = -1,
        cachedHead = null,
        cachedSelectStamp = -1, cachedNextCost = -1, cachedMinCost = -1,
        cachedProject = null };
    SCHED_IDLE_PROBE_STATE = state;
  }
  state.mark = OpexOpsMeasureBegin();
}

function OpexIdleProbeLoopEnd(ai)
{
  local state = SCHED_IDLE_PROBE_STATE;
  if (state == null || state.mark == null) return;
  local usedOps = OpexOpsMeasureEnd(state.mark);
  if (usedOps < 0) usedOps = 0;
  local revision = OpexIdleProbeRevisionKey(ai);
  local projects = OpexIdleProbeInspectPool(ai, state);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local below = projects.cost != null && cash < projects.cost;
  local idle = below && revision != null && state.priorRevision != null
      && revision == state.priorRevision && projects.key != null
      && projects.key == state.priorBest;
  if (idle) {
    state.useless++;
    state.uselessOps += usedOps;
  }
  /* Une selection vide par manque de capital n'a pas de meilleur projet
   * identifiable : mesurer sa stabilite separement, sans la declarer inutile.
   * Le prix publie peut etre perime tant que le selecteur n'est pas relance. */
  if (projects.source == "unfunded_snapshot" && projects.cost != null
      && state.priorSource == "unfunded_snapshot" && projects.cost == state.priorCost
      && revision != null && revision == state.priorRevision) {
    state.stableUnfundedLoops++;
    state.stableUnfundedOps += usedOps;
  }
  if (below) {
    state.cashBelow++;
    local date = AIDate.GetCurrentDate();
    if (state.lastCashDate != date) {
      state.cashBelowDays++;
      state.lastCashDate = date;
    }
  }
  state.loops++;
  if (projects.source == "unknown") state.unknownCostLoops++;
  if (projects.source == "unfunded_snapshot") state.unfundedCostLoops++;
  state.priorRevision = revision;
  state.priorBest = projects.key;
  state.priorCost = projects.cost;
  state.priorSource = projects.source;
  state.costSource = projects.source;
  state.cash = cash;
  state.minCost = (projects.cost != null) ? projects.cost : -1;
  if (!state.netMeasured) {
    local net = OpexIdleProbeLastQuarterMonthlyNet();
    state.netMonth = (net != null) ? net : -1;
    state.netMeasured = true;
  }
  state.waitDays = -1;
  state.waitCapped = 0;
  if (projects.cost != null) {
    if (!below) state.waitDays = 0;
    else if (state.netMonth > 0) {
      /* Convertir avant la soustraction : un gros solde/cout peut saturer
       * l'entier signe 32 bits alors que la difference reste representable. */
      local days = ((projects.cost.tofloat() - cash.tofloat()) * 30.0) / state.netMonth;
      if (days > 36500.0) {
        state.waitDays = 36500;
        state.waitCapped = 1;
      } else {
        state.waitDays = days.tointeger();
        if (state.waitDays < days) state.waitDays++;
      }
    }
  }
  /* Observer le reliquat au plus pres du Sleep, apres le cout propre de V309. */
  state.sleepOps += AIController.GetOpsTillSuspend();
}

/* Sonde probe_loop_ops (diagnostic, defaut 0) : agregats annuels de la boucle principale.
 * ops = formule OpexOpsMeasureEnd : un tick traverse compte 10 000 opcodes, y compris un tick
 * passe a attendre une commande de construction. tk = ticks traverses, pour le distinguer.
 * sleep_left = opcodes restants du tick au moment du Sleep(1), donc perdus. */
// Count sign requests inside each span, including nested spans. A tick
// crossing cannot be priced without knowing why the VM suspended.
// Cumulative across years: only differences within a span are reported.
OpexLoopSignCount <- 0;

function OpexLoopBegin()
{
  local api = AIController;
  return { signs = OpexLoopSignCount, tick = api.GetTick(), left = api.GetOpsTillSuspend() };
}

function OpexLoopProfAddRaw(post, ops, ticks, mark = null)
{
  local rows = OPEX_LOOP_PROF;
  if (rows == null) rows = OPEX_LOOP_PROF = {};
  local e;
  if (post in rows) e = rows[post];
  else {
    e = { n = 0, ops = 0, ticks = 0, max = 0, peak = 0, same = 0, exact = 0, signs = 0 };
    rows.rawset(post, e);
  }
  if (mark != null) {
    if (ticks == 0) {
      e.same++;
      e.exact += ops;
    }
    if (mark.signs != OpexLoopSignCount) e.signs += OpexLoopSignCount - mark.signs;
  } else if (post == "sign") OpexLoopSignCount++;
  e.n++;
  e.ops += ops;
  if (ticks) {
    e.ticks += ticks;
    if (ticks > e.peak) e.peak = ticks;
  }
  if (ops > e.max) e.max = ops;
}

function OpexLoopProfAdd(post, mark)
{
  // One clock sample for both counters, including a suspension at the boundary.
  local api = AIController;
  local ops = mark.left - api.GetOpsTillSuspend();
  local ticks = api.GetTick() - mark.tick;
  if (ticks > 0) ops += ticks * OPS_PER_TICK;
  OpexLoopProfAddRaw(post, ops, ticks, mark);
}

function OpexLoopProfFlushIfNewYear()
{
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  if (OPEX_LOOP_PROF_YEAR < 0) {
    OpexLoopSnapshotMonth = month;
    OPEX_LOOP_PROF_YEAR = year;
    OPEX_LOOP_PROF_START_TICK = AIController.GetTick();
    return;
  }
  local partial = year == OPEX_LOOP_PROF_YEAR;
  if (partial && month == OpexLoopSnapshotMonth) return;
  OpexLoopSnapshotMonth = month;
  local prefix = "LOOP_CURRENT m=" + month;
  local opsTag = partial ? prefix : "LOOP_OPS";
  local tick = AIController.GetTick();
  OpexDiagLog(opsTag + " y=" + OPEX_LOOP_PROF_YEAR + " post=_year n=1 ops=0 tk="
      + (tick - OPEX_LOOP_PROF_START_TICK) + (partial ? " max=0 peak=0" : " max=0"));
  if (OPEX_LOOP_PROF != null) {
    foreach (post, e in OPEX_LOOP_PROF) {
      // Keep overlapping counters out of the disjoint LOOP_OPS sums.
      local detail = (post.len() >= 5 && post.slice(0, 5) == "task.")
          || post == "sign" || post == "report_lines"
          || post == "mail" || post == "sample_only" || post == "skip_only"
          || post == "resume_orch" || post == "resume_air" || post == "turn" || post == "annual"
          || post == "feeder" || post == "rail_attempt" || post == "rail_search" || post == "po01c";
      OpexDiagLog((detail && !partial ? "LOOP_TICKS" : opsTag) + " y=" + OPEX_LOOP_PROF_YEAR + " post=" + post + " n=" + e.n
          + " ops=" + e.ops + " tk=" + e.ticks + " max=" + e.max + " peak=" + e.peak
          + " same_n=" + e.same + " same_ops=" + e.exact + " sign_n=" + e.signs);
    }
  }
  if (partial) {
    OpexDiagLog(prefix + " y=" + year + " end");
    return;
  }
  OPEX_LOOP_PROF = {};
  OPEX_LOOP_PROF_YEAR = year;
  OPEX_LOOP_PROF_START_TICK = tick;
}

/* Copie instrumentee de la boucle de main.nut, appelee
 * uniquement sous probe_loop_ops=1 : le chemin par defaut reste celui de main.nut. */
function OpexAI::_mainLoopProfiled()
{
  while (true) {
    if (RAIL_NET_PROBE) OpexRailNetProbeStep(this);
    if (SCHED_IDLE_PROBE_ENABLED) OpexIdleProbeLoopBegin();
    OpexLoopProfFlushIfNewYear();
    OpexLoopProfAddRaw("turn", 0, 0);
    if (ASYNC_REGEN_ENABLED && (this._po01cPending || this._po01cJob != null || OpexAsyncHasDeferredModeDue())) OpexAsyncRegenStep(this);
    if (PROBE_SPAN_TRACE) {
      OpexSpanRescueOrphans();
      OpexSpanYearRoll();
    }
    if (PROBE_TASK_DISPATCH_TRACE) {
      TASK_TRACE_LOOP_TICK_COUNT++;
      if (TASK_TRACE_LOOP_TICK_COUNT % 200 == 0) {
        OpexLogTaskDispatchTrace("LOOP_TICK", "-", this._taskCycle);
      }
    }
    local mark = OpexLoopBegin();
    local spEvents = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.events") : null;
    this._processEvents();
    if (TERRAIN_BLOCKS_PROBE_MASK > 0) OpexTerrainProbeRunOnce(this._loadedFromSave);
    if (spEvents != null) OpexSpanEnd(spEvents);
    OpexLoopProfAdd("events", mark);
    mark = OpexLoopBegin();
    if (this._lines != null && this._lines.len() >= SAVE_PROJECTION_MIN_LINES) {
      local spSave = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.save_projection") : null;
      this._refreshSaveProjection();
      if (spSave != null) OpexSpanEnd(spSave);
    } else if (this._saveProjection != null) this._saveProjection = null;
    OpexLoopProfAdd("save_projection", mark);
    local before = OPEX_AIR_THROUGHPUT_LAST_DATE;
    mark = OpexLoopBegin();
    local spC117 = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.c117") : null;
    OpexAirThroughputStep(this._lines, this._catalog);
    if (spC117 != null) OpexSpanEnd(spC117);
    OpexLoopProfAdd(OPEX_AIR_THROUGHPUT_LAST_DATE != before ? "sample_only" : "skip_only", mark);
    local mailMark = OpexLoopBegin();
    if (MODE_AIR) OpexAirMailStep(this);
    OpexLoopProfAdd("mail", mailMark);
    if (RAIL_FLOW_PROBE_ENABLED) OpexSampleRailFlowSnapshots(this._lines);
    OpexLoopProfAdd(OPEX_AIR_THROUGHPUT_LAST_DATE != before ? "c117_sample" : "c117_skip", mark);
    if (PROBE_TASK_DISPATCH_TRACE) this._trackRailSearchDays(AIDate.GetCurrentDate());
    mark = OpexLoopBegin();
    local spOrch = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch") : null;
    this._runOrchestratorTick();
    if (spOrch != null) OpexSpanEnd(spOrch);
    OpexLoopProfAdd("orchestrator", mark);
    if (CANDIDATE_SLICES_MODE > 0) {
      mark = OpexLoopBegin();
      local spV276 = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.v276") : null;
      OpexStepCandidateSlices(this);
      if (spV276 != null) OpexSpanEnd(spV276);
      OpexLoopProfAdd("v276", mark);
    }
    {
      mark = OpexLoopBegin();
      local continued = false;
      local spResume = null;
      local catalogPending = true;
      local continuationTick = AIController.GetTick();
      while (catalogPending && OpexAirCatalogCanContinue(this, continuationTick)) {
        catalogPending = false;
        foreach (queuedTask in this._taskQueue) {
          if (queuedTask.name == "catalog" && ("c78AirRebuild" in queuedTask)
              && queuedTask.c78AirRebuild != null) {
            if (spResume == null && PROBE_SPAN_TRACE) spResume = OpexSpanBegin("loop.c121_catalog_resume");
            catalogPending = true;
            continued = true;
            local airMark = OpexLoopBegin();
            local spCat = PROBE_SPAN_TRACE ? OpexSpanBegin("task.catalog") : null;
            {
              local phaseTask = OpexAirPhaseActiveTask(this);
              if (phaseTask != null) this._continueAirCatalogPhase(phaseTask, AIDate.GetYear(AIDate.GetCurrentDate()));
            }
            if (spCat != null) OpexSpanEnd(spCat);
            OpexLoopProfAdd("resume_air", airMark);
            break;
          }
        }
        if (catalogPending) {
          local midMark = OpexLoopBegin();
          local spMid = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch") : null;
          this._runOrchestratorTick();
          if (spMid != null) OpexSpanEnd(spMid);
          OpexLoopProfAdd("resume_orch", midMark);
        }
      }
      if (spResume != null) OpexSpanEnd(spResume);
      OpexLoopProfAdd(continued ? "catalog_continuation" : "catalog_continuation_check", mark);
    }
    mark = OpexLoopBegin();
    local spAstar = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.astar_v89") : null;
    this._advanceRailSearchThroughput();
    if (spAstar != null) OpexSpanEnd(spAstar);
    OpexLoopProfAdd("rail_throughput", mark);
    if (WATER_EXPOSURE_SLACK_HOOK) {
      mark = OpexLoopBegin();
      local spC67 = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.c67") : null;
      this._stepWaterExposureSlack();
      if (spC67 != null) OpexSpanEnd(spC67);
      OpexLoopProfAdd("c67_hook", mark);
    }
    OpexLoopProfAddRaw("sleep_left", AIController.GetOpsTillSuspend(), 0);
    if (SCHED_IDLE_PROBE_ENABLED) OpexIdleProbeLoopEnd(this);
    this._refreshTownPopulationDuringSlack();
    local spSleep = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.sleep") : null;
    AIController.Sleep(1);
    if (spSleep != null) OpexSpanEnd(spSleep);
  }
}

/* probe_span_trace (defaut 0). Jeton = entier >= 1, jamais un objet : pas de
 * destructeur Squirrel. Le parent inclut les opcodes des enfants, y compris
 * les ticks passes a attendre une commande. Eteint : les sites lisent seulement
 * le global. Les tables ne sont pas sauvees sur l'instance. */
function OpexSpanDateText(date)
{
  return AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-" + AIDate.GetDayOfMonth(date);
}

function OpexSpanEventKind(eventType)
{
  if (eventType == AIEvent.ET_VEHICLE_CRASHED) return "event.vehicle_crashed";
  if (eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT) return "event.vehicle_waiting";
  if (eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) return "event.vehicle_autoreplaced";
  if (eventType == AIEvent.ET_VEHICLE_UNPROFITABLE) return "event.vehicle_unprofitable";
  if (eventType == AIEvent.ET_INDUSTRY_CLOSE) return "event.industry_close";
  if (eventType == AIEvent.ET_SUBSIDY_OFFER) return "event.subsidy_offer";
  if (eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED) return "event.subsidy_offer_expired";
  if (eventType == AIEvent.ET_SUBSIDY_AWARDED) return "event.subsidy_awarded";
  if (eventType == AIEvent.ET_SUBSIDY_EXPIRED) return "event.subsidy_expired";
  if (eventType == AIEvent.ET_VEHICLE_LOST) return "event.vehicle_lost";
  if (eventType == AIEvent.ET_INDUSTRY_OPEN) return "event.industry_open";
  if (eventType == AIEvent.ET_TOWN_FOUNDED) return "event.town_founded";
  if (eventType == AIEvent.ET_ENGINE_AVAILABLE) return "event.engine_available";
  if (eventType == AIEvent.ET_ENGINE_PREVIEW) return "event.engine_preview";
  if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) return "event.station_first_vehicle";
  return "event.type_" + eventType;
}

function OpexSpanFlushAgg(rec)
{
  if (rec == null || rec.agg == null) return;
  local date = AIDate.GetCurrentDate();
  local head = "OPEX " + OpexSpanDateText(date) + " SPAN_AGG par=" + rec.id + " ";
  foreach (name, bucket in rec.agg) {
    OpexDiagLog(head + "n=" + name + " cnt=" + bucket.cnt + " tk=" + bucket.tk + " op=" + bucket.op);
    SPAN_AGG_LINES = SPAN_AGG_LINES + 1;
  }
  rec.agg = null;
}

function OpexSpanEmit(rec, extra)
{
  local op = OpexOpsMeasureEnd(rec.mark);
  local tk = AIController.GetTick() - rec.tick;
  local line = "OPEX " + OpexSpanDateText(AIDate.GetCurrentDate())
      + " SPAN id=" + rec.id
      + " par=" + rec.parentId
      + " dep=" + rec.depth
      + " n=" + rec.name
      + " ds=" + OpexSpanDateText(rec.date)
      + " t0=" + rec.tick
      + " tk=" + tk
      + " op=" + op;
  if (extra != null && extra != "") line = line + " " + extra;
  OpexDiagLog(line);
  SPAN_LINES = SPAN_LINES + 1;
  OpexSpanFlushAgg(rec);
}

function OpexSpanBegin(name)
{
  if (SPAN_STACK == null) SPAN_STACK = [];
  if (SPAN_BY_ID == null) SPAN_BY_ID = {};
  local parentId = 0;
  local depth = 0;
  if (SPAN_STACK.len() > 0) {
    local top = SPAN_STACK[SPAN_STACK.len() - 1];
    parentId = top.id;
    depth = top.depth + 1;
  }
  local id = SPAN_NEXT_ID;
  SPAN_NEXT_ID = id + 1;
  if (SPAN_NEXT_ID < 1) SPAN_NEXT_ID = 1;
  local rec = {
    id = id,
    parentId = parentId,
    depth = depth,
    name = name,
    date = AIDate.GetCurrentDate(),
    tick = AIController.GetTick(),
    mark = OpexOpsMeasureBegin(),
    agg = null,
    closed = false
  };
  SPAN_STACK.append(rec);
  SPAN_BY_ID.rawset(id, rec);
  return id;
}

function OpexSpanEnd(token, extra = "")
{
  if (token == null || SPAN_BY_ID == null || !(token in SPAN_BY_ID)) return;
  local rec = SPAN_BY_ID[token];
  if (rec.closed) return;
  if (SPAN_STACK != null) {
    while (SPAN_STACK.len() > 0) {
      local top = SPAN_STACK[SPAN_STACK.len() - 1];
      if (top.id == token) break;
      SPAN_STACK.pop();
      if (!top.closed) {
        top.closed = true;
        OpexSpanEmit(top, "orphan=1");
      }
      delete SPAN_BY_ID[top.id];
    }
    if (SPAN_STACK.len() > 0 && SPAN_STACK[SPAN_STACK.len() - 1].id == token) SPAN_STACK.pop();
  }
  rec.closed = true;
  OpexSpanEmit(rec, extra);
  delete SPAN_BY_ID[token];
}

function OpexSpanRescueOrphans()
{
  if (!PROBE_SPAN_TRACE) return;
  if (SPAN_STACK != null) {
    while (SPAN_STACK.len() > 0) {
      local top = SPAN_STACK[SPAN_STACK.len() - 1];
      OpexSpanEnd(top.id, "orphan=1");
    }
  }
  if (SPAN_ROOT_AGG != null) {
    OpexSpanFlushAgg({ id = 0, agg = SPAN_ROOT_AGG });
    SPAN_ROOT_AGG = null;
  }
}

function OpexSpanAgg(name, mark)
{
  if (!PROBE_SPAN_TRACE || mark == null) return;
  local ops = OpexOpsMeasureEnd(mark);
  local tk = AIController.GetTick() - mark.tick;
  local ownerAgg = null;
  if (SPAN_STACK != null && SPAN_STACK.len() > 0) {
    local top = SPAN_STACK[SPAN_STACK.len() - 1];
    if (top.agg == null) top.agg = {};
    ownerAgg = top.agg;
  } else {
    if (SPAN_ROOT_AGG == null) SPAN_ROOT_AGG = {};
    ownerAgg = SPAN_ROOT_AGG;
  }
  local bucket = (name in ownerAgg) ? ownerAgg[name] : null;
  if (bucket == null) {
    bucket = { cnt = 0, tk = 0, op = 0 };
    ownerAgg.rawset(name, bucket);
  }
  bucket.cnt = bucket.cnt + 1;
  bucket.tk = bucket.tk + tk;
  bucket.op = bucket.op + ops;
}

function OpexSpanEvent(kind, fields)
{
  if (!PROBE_SPAN_TRACE) return;
  local line = "OPEX " + OpexSpanDateText(AIDate.GetCurrentDate())
      + " EVT k=" + kind + " t0=" + AIController.GetTick();
  if (fields != null && fields != "") line = line + " " + fields;
  OpexDiagLog(line);
}

function OpexSpanYearRoll()
{
  if (!PROBE_SPAN_TRACE) return;
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if (SPAN_YEAR < 0) {
    SPAN_YEAR = year;
    return;
  }
  if (year == SPAN_YEAR) return;
  OpexDiagLog("OPEX " + OpexSpanDateText(AIDate.GetCurrentDate())
      + " SPAN_SELF lines=" + SPAN_LINES + " agg_lines=" + SPAN_AGG_LINES);
  SPAN_LINES = 0;
  SPAN_AGG_LINES = 0;
  SPAN_YEAR = year;
}

