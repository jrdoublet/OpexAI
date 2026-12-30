// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* droits de transport exclusifs (AITown.TOWN_ACTION_BUY_RIGHTS).
 * Hard uniquement. Un achat couvre douze mois economiques.
 * L'echeance est relue via IsActionAvailable (exclusive_counter != 0 refuse
 * l'achat, town_cmd.cpp). GetExclusiveRightsCompany / Duration existent en
 * API 15 mais le mode compagnie de la premiere rend une date sauvee inutile.
 * Villes ou un rival a une note de ville et nous aucune (monopole
 *     rival), puis villes ou les deux en ont une et dont la population est dans
 *     le quart superieur de la carte.
 * Achat permis seulement si notre valeur d'entreprise reste
 *     superieure a celle du meilleur rival une fois le prix paye (decision
 *     utilisateur du 16/12 ; en octobre, sans cette garde, le mode 4 coutait 52 %
 *     de notre valeur).
 * Un creneau libere (bruit >= 1, y compris un saut 0 -> 2) est seulement
 * journalise : le suivi des creneaux reagit deja a GetAllowedNoise == 1. Seules les villes
 * saturees a l'achat (marque 1) sont suivies ; marque 2 = ville non saturee. */

/* Cout que PerformTownAction paierait. AITestMode n'achete rien.
 * AIAccounting imbriquee isole le cout simule du compteur de la compagnie. */
function OpexRightsMeasureCost(townId)
{
  local account = AIAccounting();
  {
    local test = AITestMode();
    AITown.PerformTownAction(townId, AITown.TOWN_ACTION_BUY_RIGHTS);
  }
  return account.GetCosts();
}

/* Vrai si notre valeur, une fois cost paye, depasse strictement celle de chaque
 * rival. CURRENT_QUARTER est recalcule par le moteur a chaque appel : les achats
 * deja faits dans la passe sont donc comptes. */
function OpexRightsHasValueLead(cost)
{
  local me = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local left = AICompany.GetQuarterlyCompanyValue(me, AICompany.CURRENT_QUARTER) - cost;
  for (local c = AICompany.COMPANY_FIRST; c <= AICompany.COMPANY_LAST; c++) {
    local id = AICompany.ResolveCompanyID(c);
    if (id == AICompany.COMPANY_INVALID || id == me) continue;
    local value = AICompany.GetQuarterlyCompanyValue(id, AICompany.CURRENT_QUARTER);
    if (left <= value) {
      if (DECISION_LOG) OpexDecide("V250_BEHIND", "left=" + left + " rival=" + value + " cost=" + cost);
      return false;
    }
  }
  return true;
}

/* 1 achete, 0 indisponible ou refus, -1 caisse ou valeur insuffisante (arreter la passe). */
function OpexRightsBuyForTown(ai, townId, pop, mark = 1)
{
  if (!AITown.IsValidTown(townId)) return 0;
  if (!AITown.IsActionAvailable(townId, AITown.TOWN_ACTION_BUY_RIGHTS)) return 0;
  local cost = OpexRightsMeasureCost(townId);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (cost <= 0 || cash < cost) return -1;
  if (!OpexRightsHasValueLead(cost)) return -1;
  local bought = AITown.PerformTownAction(townId, AITown.TOWN_ACTION_BUY_RIGHTS);
  if (!bought) return 0;
  if (ai._rightsTargetsByTown != null && !(townId in ai._rightsTargetsByTown)) ai._rightsTargetsByTown.rawset(townId, mark);
  local noise = AITown.GetAllowedNoise(townId);
  if (DECISION_LOG) OpexDecide("V250_RIGHTS", "town=" + townId + " cost=" + cost + " mode=4 pop=" + pop + " noise=" + noise);
  return 1;
}

/* Un achat = un an de droits. N est le nombre de villes que la caisse
 * peut tenir une annee, pas un constant de carte. */
function OpexRightsAffordableTownSlots(cash, cost)
{
  if (cost <= 0) return 0;
  if (cash < cost) return 0;
  return (cash / cost).tointeger();
}

/* Population decroissante, puis identifiant croissant. */
function OpexRightsInsertTownByPop(ordered, townId, pop)
{
  local pos = ordered.len();
  while (pos > 0) {
    local cur = ordered[pos - 1];
    if (cur.pop > pop) break;
    if (cur.pop == pop && cur.id < townId) break;
    pos--;
  }
  ordered.insert(pos, { id = townId, pop = pop });
}

function OpexRightsFirstAvailableTownId(ordered)
{
  foreach (item in ordered) {
    if (AITown.IsActionAvailable(item.id, AITown.TOWN_ACTION_BUY_RIGHTS)) return item.id;
  }
  return -1;
}

function OpexRightsCountTargets(ai)
{
  if (ai == null || ai._rightsTargetsByTown == null) return 0;
  return ai._rightsTargetsByTown.len();
}

function OpexRightsWatchTownSlot(ai, townId, date, ownCounts)
{
  if (!AITown.IsValidTown(townId)) return;
  local noise = AITown.GetAllowedNoise(townId);
  local own = 0;
  if (ownCounts != null && (townId in ownCounts)) own = ownCounts[townId];
  if (DECISION_LOG) OpexDecide("V250_WATCH", "town=" + townId + " noise=" + noise + " own=" + own);
  if (noise >= 1 && (ai._freedRightsTowns == null || !(townId in ai._freedRightsTowns))) {
    if (ai._freedRightsTowns == null) ai._freedRightsTowns = {};
    ai._freedRightsTowns.rawset(townId, 1);
    if (DECISION_LOG) OpexDecide("V250_SLOT_FREED", "town=" + townId + " date=" + date);
  }
}

function OpexRightsWatchTowns(ai, date, ownCounts)
{
  if (ai._rightsTargetsByTown == null) return;
  foreach (townId, mark in ai._rightsTargetsByTown) {
    if (mark == 1) OpexRightsWatchTownSlot(ai, townId, date, ownCounts);
  }
}

/* Une note de ville existe des qu'une compagnie a une gare dans la zone
 * d'influence (have_ratings) : c'est la presence lisible d'un rival. */
function OpexRightsRankTargetTowns()
{
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  local rivals = [];
  for (local c = AICompany.COMPANY_FIRST; c <= AICompany.COMPANY_LAST; c++) {
    if (c == self || AICompany.ResolveCompanyID(c) == AICompany.COMPANY_INVALID) continue;
    rivals.append(c);
  }
  local pops = [];
  local towns = AITownList();
  for (local townId = towns.Begin(); !towns.IsEnd(); townId = towns.Next()) pops.append(AITown.GetPopulation(townId));
  pops.sort();
  local bigPop = pops.len() > 0 ? pops[pops.len() * 3 / 4] : 0;
  local monopoly = [];
  local contested = [];
  for (local townId = towns.Begin(); !towns.IsEnd(); townId = towns.Next()) {
    local rival = false;
    foreach (c in rivals) {
      if (AITown.GetRating(townId, c) != AITown.TOWN_RATING_NONE) { rival = true; break; }
    }
    if (!rival) continue;
    local pop = AITown.GetPopulation(townId);
    if (AITown.GetRating(townId, self) == AITown.TOWN_RATING_NONE) OpexRightsInsertTownByPop(monopoly, townId, pop);
    else if (pop >= bigPop) OpexRightsInsertTownByPop(contested, townId, pop);
  }
  foreach (item in contested) monopoly.append(item);
  return monopoly;
}

/* Rachat des villes tenues, puis nouvelles villes dans l'ordre donne, tant
 * qu'une annee de droits tient dans la caisse. */
function OpexRightsBuyOrderedTowns(ai, date, ordered, ownCounts)
{
  /* Une ville sortie de la cible (nous y sommes venus, ou elle a
   * quitte le quart superieur) n'est plus rachetee. */
  if (ai._rightsTargetsByTown != null) {
    local keep = {};
    foreach (item in ordered) keep[item.id] <- 1;
    local drop = [];
    foreach (townId, mark in ai._rightsTargetsByTown) if (!(townId in keep)) drop.append(townId);
    foreach (townId in drop) ai._rightsTargetsByTown.rawdelete(townId);
  }
  local renew = [];
  if (ai._rightsTargetsByTown != null) {
    foreach (townId, mark in ai._rightsTargetsByTown) {
      if (!AITown.IsValidTown(townId)) continue;
      if (ai._freedRightsTowns != null && (townId in ai._freedRightsTowns)) continue;
      OpexRightsInsertTownByPop(renew, townId, AITown.GetPopulation(townId));
    }
  }

  local sample = OpexRightsFirstAvailableTownId(ordered);
  if (sample < 0) sample = OpexRightsFirstAvailableTownId(renew);
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local cost = sample >= 0 ? OpexRightsMeasureCost(sample) : 0;
  local slots = OpexRightsAffordableTownSlots(cash, cost);

  local kept = 0;
  foreach (item in renew) {
    if (kept >= slots) break;
    kept++;
    if (!AITown.IsActionAvailable(item.id, AITown.TOWN_ACTION_BUY_RIGHTS)) continue;
    if (OpexRightsBuyForTown(ai, item.id, item.pop) < 0) break;
  }
  foreach (item in ordered) {
    if (OpexRightsCountTargets(ai) >= slots) break;
    if (ai._rightsTargetsByTown != null && (item.id in ai._rightsTargetsByTown)) continue;
    local saturated = AITown.GetAllowedNoise(item.id) == 0
        && !(item.id in ownCounts && ownCounts[item.id] > 0);
    local bought = OpexRightsBuyForTown(ai, item.id, item.pop, saturated ? 1 : 2);
    if (bought < 0) break;
    if (bought > 0 && saturated) OpexRightsWatchTownSlot(ai, item.id, date, ownCounts);
  }
  return true;
}

function OpexAI::_dispatchExclusiveRights(task, year)
{
  if (!OpexLevelAllows("exclusive_rights")) return false;
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  if (this._lastRightsCheckMonth == ym) return false;
  this._lastRightsCheckMonth = ym;
  if (!OpexRightsHasValueLead(0)) return true;
  if (this._rightsTargetsByTown == null) this._rightsTargetsByTown = {};
  if (this._freedRightsTowns == null) this._freedRightsTowns = {};
  local ownCounts = OpexAirOwnSlotTownCounts();
  OpexRightsWatchTowns(this, date, ownCounts);
  return OpexRightsBuyOrderedTowns(this, date, OpexRightsRankTargetTowns(), ownCounts);
}
