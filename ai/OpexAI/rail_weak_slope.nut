// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_weak_slope (25/12, diagnostic, defaut 0) : cout de pente des locomotives faibles dans la
 * recherche de voie. V294j (OpexRailApplySlopeEngineCosts, builder_rail.nut) passe la pente a 1500 et
 * le virage a 100 pour une locomotive faible ; ce module ne change ni ce test ni ces valeurs.
 * Bit 1, l'ablation : pour une locomotive faible, la recherche garde les couts de pente et de virage
 * poses avant l'appel (ceux de la base). Bit 2, la regle d'application d'AAAHogEx : la pente relevee
 * n'est payee qu'aux pas ou AAAHogEx la paie (rail_weak_slope_generated.nut), et seulement a l'aller ;
 * la seconde voie d'une ligne garde la pente de la base (AAAHogEx, pathfinder.nut:176-178). Le bit 1
 * l'emporte sur le bit 2 (le chargeur eteint le 2). Bit 4, la trace : une ligne RAIL_WEAK_SLOPE par
 * recherche, sous journal de decision seulement (le chargeur eteint le bit sans journal).
 * Charge par OpexLoadRailWeakSlope (settings.nut) seulement si un bit utile est allume.
 * Aucun etat sauvegarde : une recherche de voie ne survit pas a un chargement (persist.nut). */

/* Etat de la recherche segmentee dont une tranche avance (OpexAdvanceSegmentedSearch), null hors
 * d'une tranche : les segments y creent leur pathfinder. */
RAIL_WEAK_SLOPE_CONTEXT <- null;
/* Vrai pendant OpexAI::_startRailUpgradeSearch : la recherche de la seconde voie d'une ligne. */
RAIL_WEAK_SLOPE_UPGRADE <- false;

/* _max_slope d'AAAHogEx (ai/AAAHogEx-115/pathfinder.nut:166-172), repris tels quels, a justifier par le
 * jeu avant tout defaut : 2 niveaux quand l'effort de traction est faible, 5 quand c'est la puissance sur
 * carte montagneuse. Le facteur d'effort est celui de V294j (builder_rail.nut, te < slope * 50), lui-meme
 * celui d'AAAHogEx (pathfinder.nut:167) : il ne sert ici qu'a dire laquelle des deux branches a joue. */
const RAIL_WEAK_SLOPE_TRACTION_LEVELS = 2;
const RAIL_WEAK_SLOPE_POWER_LEVELS = 5;
const RAIL_WEAK_SLOPE_TRACTION_FACTOR = 50;

function OpexWeakSlopeInstall(mask)
{
  ::OpexRailApplyPathfinderCostsPreWeakSlope <- ::OpexRailApplyPathfinderCosts;
  ::OpexRailApplyPathfinderCosts = OpexRailApplyPathfinderCostsWeakSlope;
  if ((mask & 2) != 0) {
    ::OpexCreateRailPathfinderBeforeWeakSlope <- ::OpexNewRailPathfinder;
    ::OpexNewRailPathfinder = OpexCreateRailPathfinderWeakSlope;
  }
  if ((mask & 6) == 0) return;
  ::OpexAdvanceSegmentedSearchPreWeakSlope <- ::OpexAdvanceSegmentedSearch;
  ::OpexAdvanceSegmentedSearch = OpexAdvanceSegmentedSearchWeakSlope;
  OpexAI._startRailUpgradeSearchBeforeWeakSlope <- OpexAI._startRailUpgradeSearch;
  OpexAI._startRailUpgradeSearch <- OpexStartRailUpgradeSearchWeakSlope;
}

/* Fabrique d'OpexNewRailPathfinder (rail_path.nut), memes conditions dans le meme ordre : les deux
 * classes de la recherche ordinaire sont remplacees par leurs copies du bit 2, qui sont la classe mere
 * tant que _wsMax vaut 0. La voie secondaire des biens longs garde la sienne : la fabrique de la base
 * la rend (rail_second_track_bridge.nut). */
function OpexCreateRailPathfinderWeakSlope()
{
  local pathfinder = null;
  if (RAIL_BRIDGE_CROSS_TILES != null) pathfinder = OpexCreateRailPathfinderBeforeWeakSlope();
  else if (OpexAvailableCapital() >= AICompany.GetLoanAmount()) pathfinder = OpexRailWeakSlopePath();
  else pathfinder = OpexRailWeakSlopeTerrainPath();
  return pathfinder;
}

/* Branche du test de V294j qui a juge la locomotive faible : effort de traction, sinon puissance. */
function OpexWeakSlopeLevels(engine)
{
  if (AIEngine.GetMaxTractiveEffort(engine) < OpexTrainSlopeSteepness() * RAIL_WEAK_SLOPE_TRACTION_FACTOR) {
    return RAIL_WEAK_SLOPE_TRACTION_LEVELS;
  }
  return RAIL_WEAK_SLOPE_POWER_LEVELS;
}

/* Enveloppe d'OpexRailApplyPathfinderCosts : la base d'abord, entiere (memes appels au jeu, donc meme
 * tirage d'OpexIsMountainousMap). Faible = la base a change la pente ou le virage. Le bit 1 rend la
 * pente et le virage d'avant l'appel. Le bit 2 rend la pente de la base aux pieces et garde la pente
 * relevee pour les pas de la regle d'AAAHogEx, a l'aller seulement ; le virage de V294j reste (AAAHogEx
 * le pose aussi sans condition de sens, pathfinder.nut:179). Pour une locomotive forte ou absente, la
 * base ne touche a rien : ni remise ni regle. */
function OpexRailApplyPathfinderCostsWeakSlope(pathfinder, engine)
{
  local slope = pathfinder.cost.slope;
  local turn = pathfinder.cost.turn;
  OpexRailApplyPathfinderCostsPreWeakSlope(pathfinder, engine);
  local weak = pathfinder.cost.slope != slope || pathfinder.cost.turn != turn;
  local rule = "base";
  if ((RAIL_WEAK_SLOPE & 1) != 0) {
    pathfinder.cost.slope = slope;
    pathfinder.cost.turn = turn;
    if (weak) rule = "ablation";
  } else if (weak && (RAIL_WEAK_SLOPE & 2) != 0) {
    local raised = pathfinder.cost.slope;
    pathfinder.cost.slope = slope;
    local context = ::RAIL_WEAK_SLOPE_CONTEXT;
    if ((context != null && ("weakSlopeReturn" in context)) || !("_wsMax" in pathfinder)) {
      rule = "aaa_return";
    } else {
      pathfinder._wsMax = OpexWeakSlopeLevels(engine);
      pathfinder._wsCost = raised;
      pathfinder._wsH = {};
      rule = "aaa";
    }
  }
  if ((RAIL_WEAK_SLOPE & 4) != 0 && DECISION_LOG) OpexWeakSlopeTrace(pathfinder, engine, weak, rule);
}

/* Une ligne par recherche : un pathfinder seul (sonde inverse, autopsie, densification, boucle), ou
 * le premier segment d'une recherche segmentee. Aucun appel qui tire au hasard : la carte montagneuse
 * est lue dans le cache de la base (- tant qu'il n'est pas rempli). */
function OpexWeakSlopeTrace(pathfinder, engine, weak, rule)
{
  local context = ::RAIL_WEAK_SLOPE_CONTEXT;
  if (context != null && context.segments != 1) return;
  local id = -1;
  local te = -1;
  local power = -1;
  if (engine != null && AIEngine.IsValidEngine(engine)) {
    id = engine;
    te = AIEngine.GetMaxTractiveEffort(engine);
    power = AIEngine.GetPower(engine);
  }
  local mountain = ::OpexMountainousMapCache == null ? "-" : (::OpexMountainousMapCache ? "1" : "0");
  local track = (context != null && ("weakSlopeReturn" in context)) ? "return" : "out";
  OpexDecide("RAIL_WEAK_SLOPE", "engine=" + id + " te=" + te + " power=" + power
      + " steepness=" + OpexTrainSlopeSteepness() + " weak=" + (weak ? 1 : 0) + " mountain=" + mountain
      + " slope=" + pathfinder.cost.slope + " turn=" + pathfinder.cost.turn
      + " raised=" + (("_wsMax" in pathfinder) ? pathfinder._wsCost : 0)
      + " levels=" + (("_wsMax" in pathfinder) ? pathfinder._wsMax : 0) + " rule=" + rule
      + " track=" + track + " search=" + (context == null ? "single" : "segmented"));
}

/* Enveloppe d'OpexAdvanceSegmentedSearch : rend l'etat visible aux segments qu'elle cree ; marque la
 * recherche de la seconde voie lancee par OpexAI::_startRailUpgradeSearch (champ de l'etat vivant,
 * jamais sauvegarde : une recherche ne survit pas a un chargement). */
function OpexAdvanceSegmentedSearchWeakSlope(state, sliceIters, deadlineTick)
{
  if (::RAIL_WEAK_SLOPE_UPGRADE && !("weakSlopeReturn" in state)) state.weakSlopeReturn <- true;
  ::RAIL_WEAK_SLOPE_CONTEXT = state;
  local result = OpexAdvanceSegmentedSearchPreWeakSlope(state, sliceIters, deadlineTick);
  ::RAIL_WEAK_SLOPE_CONTEXT = null;
  return result;
}

function OpexStartRailUpgradeSearchWeakSlope(line, prep)
{
  ::RAIL_WEAK_SLOPE_UPGRADE = true;
  this._startRailUpgradeSearchBeforeWeakSlope(line, prep);
  ::RAIL_WEAK_SLOPE_UPGRADE = false;
}
