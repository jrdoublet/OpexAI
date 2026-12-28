// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* ARBITRAGE GLOBAL (reglage invest_arbitrage, defaut 0) : patienter pour un projet plus rentable
 * que la caisse ne couvre pas encore. Conception et mesures :
 * docs/journaux/arbitrage_global_conception_20261215.md.
 *
 * Constat (multimodal 1930, graines 42, 12345 et 723002) : la selection ecarte ce que la caisse
 * ne couvre pas avant de classer, donc le meilleur projet payable passe devant un projet plus
 * rentable qui attend sa caisse ; les taches mensuelles depensent sans regarder ce projet des que
 * la garde du pret ne les retient plus.
 *
 * Projet attendu A : meilleur score parmi les alternatives non payables, a profit calibre
 * positif. Pour un projet payable B, avec la caisse C et le flux d'exploitation net f mesure
 * (OpexComputeOperatingCashFlow), deux ordres menent aux deux projets :
 *   patienter : A a tA_w = max(0, K_A - C) / f, puis B a tB_w = tA_w + max(0, K_B - reste) / (f + a) ;
 *   B d'abord : B a tB_n = max(0, K_B - C) / f, puis A a tA_n = tB_n + max(0, K_A - reste) / (f + b).
 * On patiente si a * (tA_n - tA_w) > b * (tB_w - tB_n) : ce que A perd a passer second depasse ce
 * que B perd a passer second. a, b : profits calibres par jour ; aucun taux, aucun seuil choisi.
 *
 * Petites depenses tant qu'un projet est attendu : l'avion postal passe par le meme critere ;
 * campagnes, statues et V252 suspendent leur passe ; le feeder de centre reserve K_A.
 *
 * Echeance : la date de paiement estimee a la premiere attente borne l'attente. Depassee, le
 * projet n'est plus jamais attendu. Etat sauvegarde par les enveloppes de Save et Load. */

/* Projet attendu courant : cle de tentative, capital a decaisser, profit calibre annuel. */
ARB_STATE <- { key = "", need = 0, profit = 0 };
/* Cle -> [date de debut d'attente, echeance]. Une cle echue reste : elle n'est plus attendue. */
ARB_WAITS <- {};
/* Journal seulement : tache -> mois du dernier message. */
ARB_TASK_LOGGED <- {};

function OpexArbYearDays(now)
{
  local year = AIDate.GetYear(now);
  return (AIDate.GetDate(year + 1, 1, 1) - AIDate.GetDate(year, 1, 1)).tofloat();
}

/* Dates de mise en service de deux achats faits dans cet ordre, en jours. */
function OpexArbSchedule(cash, flow, costFirst, gainFirst, costSecond)
{
  local first = costFirst > cash ? (costFirst - cash) / flow : 0.0;
  local left = cash > costFirst ? cash - costFirst : 0.0;
  local second = first;
  if (costSecond > left) {
    local after = flow + gainFirst;
    /* Le premier achat ne laisse aucun flux : le second n'arrive jamais. */
    if (after <= 0.0) return { first = first, second = null };
    second = first + (costSecond - left) / after;
  }
  return { first = first, second = second };
}

/* Vrai : patienter pour A plutot que construire B. Flux et gains par jour. */
function OpexArbWaits(cash, flow, costA, gainA, costB, gainB)
{
  if (flow <= 0.0 || gainA <= 0.0) return false;
  local wait = OpexArbSchedule(cash, flow, costA, gainA, costB);
  local build = OpexArbSchedule(cash, flow, costB, gainB, costA);
  if (build.second == null) return true;
  if (wait.second == null) return false;
  return gainA * (build.second - wait.first) > gainB * (wait.second - build.first);
}

/* Capital que le classement retient pour le decaissement : devis reel ou modele de
 * financement, corrige pour un rail sans trace (OpexEstimRailScoreCapital). */
function OpexArbCost(project)
{
  return OpexEstimRailScoreCapital(project, OpexProjectFinanceCapital(project));
}

/* Candidature au role de projet attendu, ou null. Meme score que le classement. Les sorties
 * les moins cheres d'abord : la plupart des alternatives sont payables ou sans gain. */
function OpexArbCandidate(project, budget, kDec)
{
  if (project == null || !("mode" in project)) return null;
  local finance = OpexProjectFinanceCapital(project);
  local fleet = project.mode == "fleet";
  if (!fleet && finance <= budget) return null;
  local gain = OpexProjectFundProfit(project).tointeger();
  if (gain <= 0) return null;
  local count = 1;
  if (fleet) {
    /* Une tranche d'un avion, comme OpexProjectFitFleetToBudget. */
    local entry = project.payload;
    if (entry == null || entry.want <= 0 || entry.planePrice <= 0) return null;
    local line = entry.line;
    if (line == null || (("scrapping" in line) && line.scrapping)) return null;
    local have = ("vehCount" in line) ? line.vehCount : line.vehicles.len();
    if (("baseVehicles" in entry) && have != entry.baseVehicles) return null;
    finance = finance / entry.want;
    gain = gain / entry.want;
    if (finance <= budget || gain <= 0) return null;
  } else {
    count = OpexTensionProjectVehicleCount(project);
  }
  local cost = fleet ? finance : OpexArbCost(project);
  local denom = cost;
  if (project.mode == "air" && ("decisionFinanceCapital" in project)
      && project.decisionFinanceCapital > 0)
    denom = project.decisionFinanceCapital;
  local exempt = fleet && !OpexAirProjectUsesRealization(project)
      && !(("v161NetMarginalModeled" in project) && project.v161NetMarginalModeled);
  if (kDec > denom && !exempt) denom = kDec;
  return { project = project, cost = cost, gain = gain, score = OpexProjectScore(gain, denom),
           count = count, key = null };
}

/* Jamais retenus : creneau perissable, prime de creneau precoce, subvention ou extension,
 * chantier deja trace et chiffre. */
function OpexArbExempt(project)
{
  if (OpexProjectDefensiveAirPriority(project) > 0) return true;
  if (("earlySlotBonusPct" in project) && project.earlySlotBonusPct > 0) return true;
  if (OpexProjectIsPersistentSpecial(project)) return true;
  if (("capitalIsActual" in project) && project.capitalIsActual) return true;
  return ("payload" in project) && project.payload != null
      && ("capitalIsActual" in project.payload) && project.payload.capitalIsActual;
}

function OpexArbExpired(key, now)
{
  return (key in ARB_WAITS) && now > ARB_WAITS[key][1];
}

/* Meilleur projet non payable encore attendable. A score egal, la plus petite cle. */
function OpexArbBest(alternatives, budget, kDec, now)
{
  local best = null;
  foreach (project in alternatives) {
    local cand = OpexArbCandidate(project, budget, kDec);
    if (cand == null || (best != null && cand.score < best.score)) continue;
    cand.key = OpexProjectAttemptKey(project);
    if (OpexArbExpired(cand.key, now)) continue;
    if (best != null && cand.score == best.score && cand.key > best.key) continue;
    /* Plafond de vehicules du mode : lu seulement pour un candidat qui prendrait la tete. */
    if (!OpexModeVehicleRoom(project.mode, cand.count)) continue;
    best = cand;
  }
  return best;
}

/* Suit le projet attendu d'une selection a l'autre et note son echeance. Une echeance n'est
 * jamais renouvelee tant que le projet reste au vivier : redevenu impayable, il garde la sienne. */
function OpexArbTrack(best, affordable, alternatives, cash, flow, now)
{
  local st = ARB_STATE;
  if (st.key != "" && (best == null || best.key != st.key)) {
    local outcome = OpexArbExpired(st.key, now) ? "expired" : "left";
    if (outcome == "left") {
      foreach (project in affordable) {
        if (OpexProjectAttemptKey(project) != st.key) continue;
        outcome = "payable";
        break;
      }
    }
    local wait = (st.key in ARB_WAITS) ? ARB_WAITS[st.key] : [now, now];
    if (DECISION_LOG) OpexDecide("ARB_DONE", "key=" + st.key + " outcome=" + outcome
        + " waited=" + (now - wait[0]) + " estimated=" + (wait[1] - wait[0])
        + " need=" + st.need + " cash=" + cash);
    st.key = "";
    st.need = 0;
    st.profit = 0;
    /* Les projets sortis du vivier (batis, perimes) rendent leur echeance. */
    local live = {};
    foreach (project in alternatives)
      if (project != null) live[OpexProjectAttemptKey(project)] <- true;
    local gone = [];
    foreach (key, dates in ARB_WAITS)
      if (!(key in live)) gone.append(key);
    foreach (key in gone) delete ARB_WAITS[key];
  }
  if (best == null) return;
  st.need = best.cost;
  st.profit = best.gain;
  if (st.key == best.key) return;
  st.key = best.key;
  if (!(best.key in ARB_WAITS)) {
    local days = ((best.cost - cash) / flow).tointeger() + 1;
    ARB_WAITS[best.key] <- [now, now + days];
  }
  if (DECISION_LOG) OpexDecide("ARB_AWAIT", "key=" + best.key + " mode=" + best.project.mode
      + " need=" + best.cost + " gain=" + best.gain + " score=" + best.score + " cash=" + cash
      + " flow_year=" + (flow * OpexArbYearDays(now)).tointeger()
      + " since=" + ARB_WAITS[best.key][0] + " due=" + ARB_WAITS[best.key][1] + " now=" + now);
}

/* Remplace OpexProjectSelectAffordable. Le rejeu des sondes (realSelection faux) garde la
 * liste d'origine : il ne doit ni retenir ni changer l'etat. */
function OpexProjectSelectAffordableWeighed(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  local affordable = OpexProjectSelectAffordableBeforeWeighed(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
  if (!realSelection) return affordable;
  local now = AIDate.GetCurrentDate();
  local kDecData = OpexComputeDiscountFactor();
  local flow = kDecData.F;
  local best = flow > 0.0 ? OpexArbBest(alternatives, capitalBudget, kDecData.K_dec, now) : null;
  OpexArbTrack(best, affordable, alternatives, capitalBudget, flow, now);
  if (best == null) return affordable;

  local yearDays = OpexArbYearDays(now);
  local gainA = best.gain / yearDays;
  local costA = best.cost.tofloat();
  local cash = capitalBudget.tofloat();
  local kept = [];
  local held = 0;
  local heldCapital = 0;
  local exempted = 0;
  local first = null;
  foreach (project in affordable) {
    local cost = OpexArbCost(project);
    local gain = OpexProjectFundProfit(project);
    local exempt = OpexArbExempt(project);
    if (!exempt && OpexArbWaits(cash, flow, costA, gainA, cost.tofloat(), gain / yearDays)) {
      held++;
      heldCapital += cost;
      if (first == null) first = { project = project, cost = cost, gain = gain, cash = cash, flow = flow };
      continue;
    }
    if (exempt) exempted++;
    kept.append(project);
    cash -= cost;
    if (gain > 0) flow += gain / yearDays;
  }
  if (DECISION_LOG) {
    local fields = "await=" + best.key + " need=" + best.cost + " gain=" + best.gain
        + " cash=" + capitalBudget + " flow_year=" + (kDecData.F * yearDays).tointeger()
        + " kept=" + kept.len() + " held=" + held + " exempt=" + exempted
        + " held_capital=" + heldCapital;
    if (first != null) fields += " hold_key=" + OpexProjectAttemptKey(first.project)
        + " hold_mode=" + first.project.mode + " hold_cost=" + first.cost + " hold_gain=" + first.gain
        + " hold_cash=" + first.cash.tointeger() + " hold_flow_year=" + (first.flow * yearDays).tointeger();
    OpexDecide("ARB_SELECT", fields);
  }
  return kept;
}

/* Capital reserve au projet attendu, 0 si aucun ou si son echeance est passee. */
function OpexArbAwaited()
{
  local st = ARB_STATE;
  if (st.key == "" || !(st.key in ARB_WAITS)) return 0;
  if (AIDate.GetCurrentDate() > ARB_WAITS[st.key][1]) return 0;
  return st.need;
}

function OpexArbTaskLog(name, need, detail)
{
  if (!DECISION_LOG) return;
  local now = AIDate.GetCurrentDate();
  local month = AIDate.GetDate(AIDate.GetYear(now), AIDate.GetMonth(now), 1);
  if ((name in ARB_TASK_LOGGED) && ARB_TASK_LOGGED[name] == month) return;
  ARB_TASK_LOGGED[name] <- month;
  OpexDecide("ARB_TASK", "task=" + name + " await=" + ARB_STATE.key + " need=" + need
      + " cash=" + OpexAvailableCapital() + detail);
}

/* Vrai : un projet est attendu, la tache mensuelle ne depense pas. */
function OpexArbTaskHeld(name)
{
  local need = OpexArbAwaited();
  if (need <= 0) return false;
  OpexArbTaskLog(name, need, "");
  return true;
}

function OpexDispatchTownStatueWeighed(task, year)
{
  if (OpexArbTaskHeld("statue")) return false;
  return this._dispatchTownStatueBeforeWeighed(task, year);
}

function OpexDispatchAirFleetRenewWeighed(task, year)
{
  if (OpexArbTaskHeld("v252")) return false;
  return this._dispatchAirFleetRenewBeforeWeighed(task, year);
}

/* Une passe commencee se termine : ses achats sont retenus ville par ville. */
function OpexDispatchPubCampaignWeighed(task, year)
{
  if (this._pubCampaignWork == null && OpexArbTaskHeld("pub")) return false;
  return this._dispatchPubCampaignBeforeWeighed(task, year);
}

function OpexPubEvaluateTownWeighed(ai, work, entry)
{
  if (OpexArbTaskHeld("pub")) return;
  OpexPubEvaluateTownBeforeWeighed(ai, work, entry);
}

/* Le plus grand des deux besoins, pas leur somme : les offres air de la reserve d'origine et
 * le projet attendu ne se reservent pas deux fois. */
function OpexCityFeederCentreReserveWeighed(owner)
{
  local need = OpexCityFeederCentreReserveBeforeWeighed(owner);
  local awaited = OpexArbAwaited();
  if (awaited <= 0 || owner == null) return need;
  local mine = OpexCityFeederEngagedCapital(owner) + awaited;
  if (mine <= need) return need;
  OpexArbTaskLog("centre", awaited, " reserve=" + mine + " base=" + need);
  return mine;
}

/* Meme critere que les projets du portefeuille. Un remplacement apres accident passe. */
function OpexAirMailAddWeighed(line, candidate, mail)
{
  local need = line.airMailReplace > 0 ? 0 : OpexArbAwaited();
  if (need > 0) {
    local now = AIDate.GetCurrentDate();
    local yearDays = OpexArbYearDays(now);
    local cost = ("finance" in candidate) ? candidate.finance : AIEngine.GetPrice(candidate.engine);
    if (OpexArbWaits(OpexAvailableCapital().tofloat(), OpexComputeOperatingCashFlow(now).F,
        need.tofloat(), ARB_STATE.profit / yearDays, cost.tofloat(), candidate.deltaP / yearDays)) {
      OpexArbTaskLog("mail", need, " cost=" + cost + " gain=" + candidate.deltaP);
      return "arbitrage";
    }
  }
  return OpexAirMailAddBeforeWeighed(line, candidate, mail);
}

function OpexSaveWeighed()
{
  local data = this._saveBeforeWeighed();
  data.arbState <- ARB_STATE;
  data.arbWaits <- ARB_WAITS;
  return data;
}

/* Une sauvegarde sans ces champs (reglage a 0 jusque-la) repart sans projet attendu. */
function OpexLoadWeighed(version, data)
{
  this._loadBeforeWeighed(version, data);
  if (("arbState" in data) && typeof data.arbState == "table" && ("key" in data.arbState)
      && typeof data.arbState.key == "string" && ("need" in data.arbState)
      && typeof data.arbState.need == "integer" && ("profit" in data.arbState)
      && typeof data.arbState.profit == "integer") {
    ARB_STATE.key = data.arbState.key;
    ARB_STATE.need = data.arbState.need;
    ARB_STATE.profit = data.arbState.profit;
  }
  if (("arbWaits" in data) && typeof data.arbWaits == "table") {
    foreach (key, wait in data.arbWaits) {
      if (typeof key != "string" || typeof wait != "array" || wait.len() != 2
          || typeof wait[0] != "integer" || typeof wait[1] != "integer") continue;
      ARB_WAITS[key] <- [wait[0], wait[1]];
    }
  }
}

/* Installe une fois, apres tous les autres modules optionnels et avant toute instance : les
 * enveloppes reprennent les fonctions liees a ce moment (loan_gate_off compris). */
::OpexProjectSelectAffordableBeforeWeighed <- OpexProjectSelectAffordable;
::OpexProjectSelectAffordable = OpexProjectSelectAffordableWeighed;
::OpexAirMailAddBeforeWeighed <- OpexAirMailAdd;
::OpexAirMailAdd = OpexAirMailAddWeighed;
::OpexCityFeederCentreReserveBeforeWeighed <- OpexCityFeederCentreReserve;
::OpexCityFeederCentreReserve = OpexCityFeederCentreReserveWeighed;
::OpexPubEvaluateTownBeforeWeighed <- OpexPubEvaluateTown;
::OpexPubEvaluateTown = OpexPubEvaluateTownWeighed;
OpexAI._dispatchPubCampaignBeforeWeighed <- OpexAI._dispatchPubCampaign;
OpexAI._dispatchPubCampaign <- OpexDispatchPubCampaignWeighed;
OpexAI._dispatchTownStatueBeforeWeighed <- OpexAI._dispatchTownStatue;
OpexAI._dispatchTownStatue <- OpexDispatchTownStatueWeighed;
OpexAI._dispatchAirFleetRenewBeforeWeighed <- OpexAI._dispatchAirFleetRenew;
OpexAI._dispatchAirFleetRenew <- OpexDispatchAirFleetRenewWeighed;
OpexAI._saveBeforeWeighed <- OpexAI.Save;
OpexAI._loadBeforeWeighed <- OpexAI.Load;
OpexAI.Save <- OpexSaveWeighed;
OpexAI.Load <- OpexLoadWeighed;
