// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_back_free (27/12, defaut 0) : ligne de fret neuve, quai dont la case de derriere est libre et plate
 * prefere aux autres. La boucle (rail_loop.nut) part de l'arriere des deux quais : une ligne nee avec un bout
 * bouche n'en aura pas, et rien ne le regardait (journal du 26/12 : six lignes de fret sur dix).
 * La recherche de voie choisit les quais en meme temps que le trace, guidee par la distance qui reste (poids
 * RAIL_PATH_ADAPT_WEIGHT_PCT) : un quai bouche y compte donc comme s'il etait plus loin, au depart comme a
 * l'arrivee. Valeur 1 : moins d'une demi-case, ce qui departage les quais au meme prix. Valeur n : n - 1 cases.
 * Tous les quais restent candidats, aucune ligne n'est perdue, et le prix rendu reste celui du trace. Rien si
 * l'un des deux bouts n'a que des quais bouches : la boucle y serait impossible.
 * Charge par OpexLoadRailBackFree (settings.nut) apres les autres variantes de la recherche de voie. */

RAIL_BACK_FREE_TILES <- 0;       // cases ajoutees a la distance restante d'un quai bouche
RAIL_BACK_FREE_AXIS <- 0;        // meme chose sur le plus grand cote (nul a la valeur 1)
RAIL_BACK_FREE_NEXT <- null;     // { plans, marks } de la derniere route preparee
RAIL_BACK_FREE_CONTEXT <- null;  // marques de la recherche dont une tranche avance
RAIL_BACK_FREE_CLASSES <- {};    // classe de recherche -> meme classe avec le supplement

/* Case de derriere d'un quai qui n'est pas encore pose, meme regle qu'OpexRailLoopBackPlan. */
function OpexRailBackFreeOpen(plan)
{
  if (plan.length < 2) return false;
  local far = plan.anchor + plan.step * (plan.length - 1);
  local atFar = plan.station_exit == far;
  local exit = atFar ? plan.anchor : far;
  local lead = atFar ? exit - plan.step : exit + plan.step;
  return AIMap.IsValidTile(lead) && AIMap.DistanceManhattan(exit, lead) == 1
      && AITile.IsBuildable(lead) && AITile.GetSlope(lead) == AITile.SLOPE_FLAT;
}

/* Un quai est designe par sa sortie et la case devant : une meme sortie sert a plusieurs quais. */
function OpexRailBackFreeKey(exit, lead)
{
  return exit * AIMap.GetMapSize() + lead;
}

/* Marque les quais bouches d'un bout ; rend le nombre de quais libres. */
function OpexRailBackFreeMark(plans, marks)
{
  local open = 0;
  foreach (plan in plans) {
    if (OpexRailBackFreeOpen(plan)) open++;
    else marks[OpexRailBackFreeKey(plan.station_exit, plan.lead)] <- true;
  }
  return open;
}

function OpexRailBackFreePrepare(catalog, budget, candidate, alternativeRatio, hardCap = 10000)
{
  RAIL_BACK_FREE_NEXT = null;
  local plan = OpexRailBackFreeBasePrepare(catalog, budget, candidate, alternativeRatio, hardCap);
  if (plan.plansA == null || candidate.kind != "freight" || OpexIsLongGoodsCandidate(candidate)) return plan;
  local marks = {};
  local openA = OpexRailBackFreeMark(plan.plansA, marks);
  local openB = OpexRailBackFreeMark(plan.plansB, marks);
  if (DECISION_LOG)
    OpexDecide("RAIL_BACK_FREE", "phase=plans src=" + candidate.src + " dst=" + candidate.dst + " cargo=" + candidate.cargo
        + " a=" + openA + "/" + plan.plansA.len() + " b=" + openB + "/" + plan.plansB.len());
  if (openA > 0 && openB > 0 && marks.len() > 0) RAIL_BACK_FREE_NEXT = { plans = plan.plansA, marks = marks };
  return plan;
}

function OpexRailBackFreeCreate(plansA, plansB, iterationBudget, ignoredTiles = null, weight = null, outwardSide = null,
                                guideTiles = null, engine = null)
{
  local state = OpexRailBackFreeBaseCreate(plansA, plansB, iterationBudget, ignoredTiles, weight, outwardSide,
      guideTiles, engine);
  local next = RAIL_BACK_FREE_NEXT;
  if (state != null && next != null && next.plans == plansA) state.backMarks <- next.marks;
  return state;
}

function OpexRailBackFreeAdvance(state, sliceIters, deadlineTick)
{
  RAIL_BACK_FREE_CONTEXT = ("backMarks" in state) ? state.backMarks : null;
  local result = OpexRailBackFreeBaseAdvance(state, sliceIters, deadlineTick);
  RAIL_BACK_FREE_CONTEXT = null;
  return result;
}

/* Essai court depuis l'arrivee, tente avant la recherche principale (_startRailSearch). */
function OpexRailBackFreeReverse(plansA, plansB, clearanceTiles, searchWeight, candidate, iterationCap)
{
  local next = RAIL_BACK_FREE_NEXT;
  RAIL_BACK_FREE_CONTEXT = (next != null && next.plans == plansA) ? next.marks : null;
  local result = OpexRailBackFreeBaseReverse(plansA, plansB, clearanceTiles, searchWeight, candidate, iterationCap);
  RAIL_BACK_FREE_CONTEXT = null;
  return result;
}

/* La classe que la fabrique aurait choisie, avec le supplement. */
function OpexRailBackFreeNew()
{
  local pathfinder = OpexRailBackFreeBaseNew();
  if (RAIL_BACK_FREE_CONTEXT == null) return pathfinder;
  local kind = pathfinder.getclass();
  if (!(kind in RAIL_BACK_FREE_CLASSES)) RAIL_BACK_FREE_CLASSES[kind] <- OpexRailBackFreeClass(kind);
  pathfinder = RAIL_BACK_FREE_CLASSES[kind]();
  pathfinder._backMarks = RAIL_BACK_FREE_CONTEXT;
  return pathfinder;
}

function OpexRailBackFreeClass(kind)
{
  return class extends kind {
    _backMarks = null;   // quais bouches des deux bouts
    _backFar = null;     // par lead d'arrivee : tous ses quais sont-ils bouches ?
    _backWeight = 0;     // supplement dans la priorite de la file, memes poids que la distance restante

    /* Alias des methodes de la classe mere : sous "call", cadre natif, le jeu refuse les poses d'essai (price.nut). */
    _BackInit = kind._Init;
    _BackExits = kind._PushExits;

    function _Init()
    {
      this._backFar = null;
      this._BackInit();
      this._backWeight = RAIL_BACK_FREE_TILES * this._aW + RAIL_BACK_FREE_AXIS * this._bW;
      local open = this._open;
      local shut = [];
      foreach (id, unused in open) {
        if (OpexRailBackFreeKey(this._tile[this._par[-id]], this._tile[-id]) in this._backMarks) shut.push(id);
      }
      foreach (id in shut) open.SetValue(id, open.GetValue(id) + this._backWeight);
    }

    function _BackShut()
    {
      local far = [];
      foreach (i, x in this._gx) {
        local lead = this._gy[i] * this._mx + x;
        local exits = this._goalExits[lead];
        local shut = true;
        for (local j = 0; j < exits.len() && shut; j += 2) shut = OpexRailBackFreeKey(exits[j], lead) in this._backMarks;
        far.push(shut);
      }
      this._backFar = far;
      return far;
    }

    function _CellMin(xc, yc)
    {
      local far = this._backFar != null ? this._backFar : this._BackShut();
      local gy = this._gy;
      local best = -1;
      foreach (i, x in this._gx) {
        local d = abs(xc - x) + abs(yc - gy[i]);
        if (far[i]) d += RAIL_BACK_FREE_TILES;
        if (best < 0 || d < best) best = d;
      }
      return best;
    }

    function _AxisMin(coords, v)
    {
      local far = this._backFar != null ? this._backFar : this._BackShut();
      local best = -1;
      foreach (i, x in coords) {
        local d = abs(v - x);
        if (far[i]) d += RAIL_BACK_FREE_AXIS;
        if (best < 0 || d < best) best = d;
      }
      return best;
    }

    /* Un quai bouche atteint attend dans la file autant qu'il comptait dans la distance restante. */
    function _PushExits(n, t, c, g, free, pt, extra, extraStraight)
    {
      local from = this._tile.len();
      this._BackExits(n, t, c, g, free, pt, extra, extraStraight);
      for (local m = from; m < this._tile.len(); m++) {
        if (OpexRailBackFreeKey(this._tile[m], t) in this._backMarks)
          this._open.SetValue(-m, this._g[m] + this._backWeight);
      }
    }
  };
}

function OpexRailBackFreeInstall(value)
{
  RAIL_BACK_FREE_TILES = value == 1 ? 1 : value - 1;
  RAIL_BACK_FREE_AXIS = value - 1;
  ::OpexRailBackFreeBasePrepare <- ::OpexPrepareRailRoute;
  ::OpexPrepareRailRoute = OpexRailBackFreePrepare;
  ::OpexRailBackFreeBaseCreate <- ::OpexCreateSegmentedSearch;
  ::OpexCreateSegmentedSearch = OpexRailBackFreeCreate;
  ::OpexRailBackFreeBaseAdvance <- ::OpexAdvanceSegmentedSearch;
  ::OpexAdvanceSegmentedSearch = OpexRailBackFreeAdvance;
  ::OpexRailBackFreeBaseReverse <- ::OpexRailProbeReverseEndpoint;
  ::OpexRailProbeReverseEndpoint = OpexRailBackFreeReverse;
  ::OpexRailBackFreeBaseNew <- ::OpexNewRailPathfinder;
  ::OpexNewRailPathfinder = OpexRailBackFreeNew;
}
