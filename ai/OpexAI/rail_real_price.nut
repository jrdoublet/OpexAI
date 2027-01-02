// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Rejeu du 31/12, 1930 sur 1024^2 (TRACE-EVOLUTIF, docs/taches.md).
 * Ecart d'operations puis de prix face a la recherche sans prix. */
const RAIL_REAL_NEW_WEIGHT = 800;    // 211 paires, +1 %, -9.1 %
const RAIL_REAL_SECOND_WEIGHT = 800; // 226 paires, -4 %, -6.8 %
const RAIL_REAL_LOOP_WEIGHT = 400;   // 100 paires, -2 %, -18.1 %, un trace perdu

RAIL_REAL_CONTEXT <- null;

/* _startRailSearch, _startRailStockSearch (reparation comprise) et
 * _startRailUpgradeSearch posent kind avant la premiere tranche. Seul
 * le segment concerne porte le type, jamais la ligne ou le candidat. */
function OpexContinueRailRealPrice()
{
  local task = this._railSearch;
  if (task != null && task.phase == "search" && ("segmented" in task) && task.segmented != null)
    task.segmented.realPriceKind <- task.kind;
  this._continueRailSearchBeforeRealPrice();
}

/* Borner le contexte a la tranche, pas au traitement de son resultat :
 * celui-ci peut lancer une autre recherche. Pas de cadre natif (call). */
function OpexAdvanceRealPrice(state, sliceIters, deadlineTick)
{
  local kind = ("realPriceKind" in state) ? state.realPriceKind : null;
  local weight = 0;
  if (kind == "primary" && (RAIL_REAL_PRICE & 1)) weight = RAIL_REAL_NEW_WEIGHT;
  if (kind == "upgrade" && (RAIL_REAL_PRICE & 2)) weight = RAIL_REAL_SECOND_WEIGHT;
  local previous = RAIL_REAL_CONTEXT;
  RAIL_REAL_CONTEXT = weight ? { state = state, weight = weight, apply = false } : null;
  local result;
  try {
    result = OpexAdvanceBeforeRealPrice(state, sliceIters, deadlineTick);
  } catch (error) {
    RAIL_REAL_CONTEXT = previous;
    throw error;
  }
  RAIL_REAL_CONTEXT = previous;
  return result;
}

/* Si elle reussit, cette sonde fournit directement la ligne neuve :
 * _startRailSearch ne lance alors aucune recherche segmentee. */
function OpexReverseRealPrice(plansA, plansB, clearanceTiles, searchWeight, candidate, iterationCap)
{
  local previous = RAIL_REAL_CONTEXT;
  RAIL_REAL_CONTEXT = { state = null, weight = RAIL_REAL_NEW_WEIGHT, apply = false };
  local result;
  try {
    result = OpexReverseBeforeRealPrice(plansA, plansB, clearanceTiles, searchWeight, candidate, iterationCap);
  } catch (error) {
    RAIL_REAL_CONTEXT = previous;
    throw error;
  }
  RAIL_REAL_CONTEXT = previous;
  return result;
}

/* Seul rail_loop utilise cet alias. Les evitements continuent a appeler
 * directement OpexCreateRailPathfinder. */
function OpexCreateRealPriceLoop(plansA, plansB, ignoredTiles = null, weight = null,
                                 outwardSide = null, guideTiles = null, engine = null)
{
  local previous = RAIL_REAL_CONTEXT;
  RAIL_REAL_CONTEXT = { state = null, weight = RAIL_REAL_LOOP_WEIGHT, apply = false };
  local finder;
  try {
    finder = OpexCreateRailPathfinder(plansA, plansB, ignoredTiles, weight, outwardSide, guideTiles, engine);
  } catch (error) {
    RAIL_REAL_CONTEXT = previous;
    throw error;
  }
  RAIL_REAL_CONTEXT = previous;
  return finder;
}

/* Meme test de caisse que la fabrique ordinaire, a chaque nouveau segment.
 * Sous la dette, conserver la classe tarifee ET le poids d'origine.
 * rail_back_free enveloppe ensuite la classe choisie ici. */
function OpexNewRailRealPrice()
{
  local ctx = RAIL_REAL_CONTEXT;
  if (ctx == null) return OpexNewBeforeRealPrice();
  ctx.apply = false;
  if (RAIL_BRIDGE_CROSS_TILES != null) return OpexNewBeforeRealPrice();
  ctx.apply = OpexAvailableCapital() >= AICompany.GetLoanAmount();
  if (RAIL_WEAK_SLOPE & 2) return OpexRailWeakSlopeTerrainPath();
  return OpexRailPricedClass();
}

/* Comme au rejeu, corriger la copie du poids avant InitializePath.
 * Le pilote garde ses poids de reprise, ses paliers et son plafond. */
function OpexApplyRealPriceCosts(pathfinder, engine)
{
  OpexCostsBeforeRealPrice(pathfinder, engine);
  local ctx = RAIL_REAL_CONTEXT;
  if (ctx == null || !ctx.apply) return;
  local tier = ctx.state == null ? 0 : ctx.state.searchWeightTier;
  if (tier == 0 || (tier == 1 && ctx.weight < pathfinder.cost.astar_weight_pct))
    pathfinder.cost.astar_weight_pct = ctx.weight;
}

function OpexRailRealPriceInstall(mask)
{
  if (mask & 3) {
    OpexAI._continueRailSearchBeforeRealPrice <- OpexAI._continueRailSearch;
    OpexAI._continueRailSearch <- OpexContinueRailRealPrice;
    ::OpexAdvanceBeforeRealPrice <- ::OpexAdvanceSegmentedSearch;
    ::OpexAdvanceSegmentedSearch = OpexAdvanceRealPrice;
  }
  if (mask & 1) {
    ::OpexReverseBeforeRealPrice <- ::OpexRailProbeReverseEndpoint;
    ::OpexRailProbeReverseEndpoint = OpexReverseRealPrice;
  }
  if (mask & 4) {
    ::OpexCreateRailLoopFinder = OpexCreateRealPriceLoop;
  }
  ::OpexNewBeforeRealPrice <- ::OpexNewRailPathfinder;
  ::OpexNewRailPathfinder = OpexNewRailRealPrice;
  ::OpexCostsBeforeRealPrice <- ::OpexRailApplyPathfinderCosts;
  ::OpexRailApplyPathfinderCosts = OpexApplyRealPriceCosts;
}
