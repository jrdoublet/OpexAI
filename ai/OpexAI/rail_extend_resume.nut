// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_extend_resume bit 1 (defaut 0) : la recherche de place d'un evitement de plus va jusqu'au bout.
 * OpexRailDensifyExtendPlan lit les places dans la garde SIDING_TOTAL_OPS, puis refuse la ligne tant
 * que ni ses rames ni le terrain ne changent, meme quand la garde a coupe avant les dernieres places.
 * Le premier evitement, lui, reprend ou la garde l'a coupe (OpexSidingShapeResume) : meme reprise ici.
 * line.railExtendSeek : une entree par recherche, nommee par ce qui la definit (cases de la voie,
 * longueur de la rame, premiere et derniere place). Valeur : position de reprise, -1 si la recherche
 * est finie sans place. La table part avec la sauvegarde et disparait des que l'essai aboutit, a un
 * plan ou a un refus complet. */
RAIL_EXTEND_SEARCH <- { seek = null, cut = false, turn = -1 };  // etat d'un essai, et rang de la derniere ligne reprise

/* OpexSidingShapeWindow, appele par OpexRailDensifyExtendPlan seul. Une place trouvee garde le depart
 * de sa tranche : si un autre troncon demande une tranche de plus, elle y est retrouvee. */
function OpexSidingShapeWindowResumed(line, route, length, minFirst, maxFirst, rejects, budget, stats)
{
  local search = RAIL_EXTEND_SEARCH;
  local key = route.len() + ":" + length + ":" + minFirst + ":" + maxFirst;
  local at = (key in search.seek) ? search.seek[key] : 0;
  if (at < 0) return null;
  stats.rawset("cursor", at);
  local window = OpexSidingShapeResume(line, route, length, minFirst, maxFirst, rejects, budget, stats);
  search.seek.rawset(key, window != null ? stats.start : stats.next);
  if (window != null) return window;
  if (stats.next >= 0) search.cut = true;
  rejects.rawset("cursor", stats.start);  // journal du refus, comme pour le premier evitement
  rejects.rawset("next", stats.next);
  return null;
}

function OpexRailDensifyExtendPlanResumed(owner, line, trainLength16, trains, oneWayDays, cycleDays, oldPlan)
{
  local search = RAIL_EXTEND_SEARCH;
  if (!("railExtendSeek" in line)) line.railExtendSeek <- {};
  search.seek = line.railExtendSeek;
  local plan = OpexRailDensifyExtendPlanBeforeResumed(owner, line, trainLength16, trains, oneWayDays, cycleDays, oldPlan);
  search.seek = null;
  if (plan != null) search.cut = false;
  if (!search.cut) line.rawdelete("railExtendSeek");
  OpexSaveProjectionDrop(owner, line);
  return plan;
}

/* Une recherche coupee n'est pas un refus : ni essai consomme, ni attente d'un an (reponse du premier
 * evitement, lue par OpexRailServiceRatingApplyDirect). */
function OpexRailServiceRatingBeginDirectResume(owner, line, vehicle, waiting, ev)
{
  RAIL_EXTEND_SEARCH.cut = false;
  local why = OpexRailServiceRatingBeginPreResume(owner, line, vehicle, waiting, ev);
  return why == "geometry" && RAIL_EXTEND_SEARCH.cut ? "geometry_resume" : why;
}

/* Une ligne en attente passe encore le crible du selecteur ce jour, sinon null : elle garde sa table. */
function OpexRailExtendPick(owner, line, now, limit)
{
  local screen = OpexRailDensifyScreen(owner, line, now, true);
  local wait = screen.reason;
  if (wait == "" && !(("extend" in screen) && screen.extend)) wait = "kind";
  local ev = null;
  if (wait == "") {
    ev = OpexRailDensifyPaxEval(line, screen.live, screen.waiting);
    wait = ev.reason;
    if (wait == "" && ev.capex > limit) wait = "cash";
  }
  if (wait != "") {
    if (DECISION_LOG) OpexRailDensifyLog(line, "extend_resume_wait", "reason=" + wait);
    return null;
  }
  ev.extend <- true;
  return { line = line, ev = ev, waiting = screen.waiting, model = screen.live[0] };
}

/* Apres la passe voyageurs, qui garde la priorite : une tranche pour une seule ligne en attente, a tour
 * de role. Memes gardes que la passe (OpexPaxFirstScan), sauf sa date. */
function OpexRailDensifyPaxSelectResumed(owner, year)
{
  if (OpexRailDensifyPaxSelectBeforeResumed(owner, year)) return true;
  if (!MODE_RAIL || owner == null || owner._lines == null) return false;
  if (OpexRailGrowBusy(owner) || owner._v257Pending != null || owner._railExpansion != null
      || (owner._railSearch != null && ("kind" in owner._railSearch) && owner._railSearch.kind == "upgrade"))
    return false;
  local lines = owner._lines, count = lines.len();
  local now = AIDate.GetCurrentDate(), surplus = null;
  for (local i = 1; i <= count; i++) {
    local at = (RAIL_EXTEND_SEARCH.turn + i) % count;
    local line = lines[at];
    if (line == null || !("railExtendSeek" in line)) continue;
    if (surplus == null) surplus = OpexAvailableCapital() - RAIL_FILL_RESERVE;
    if (surplus <= 0) return false;
    local pick = OpexRailExtendPick(owner, line, now, surplus);
    if (pick == null) continue;
    RAIL_EXTEND_SEARCH.turn = at;
    if (DECISION_LOG) OpexRailDensifyLog(line, "extend_resume", "surplus=" + surplus + " searches=" + line.railExtendSeek.len());
    return OpexRailDensifyApply(owner, pick, surplus, now);
  }
  return false;
}

OpexRailDensifyExtendPlanBeforeResumed <- OpexRailDensifyExtendPlan;
OpexRailServiceRatingBeginPreResume <- OpexRailServiceRatingBeginDirect;
OpexRailDensifyPaxSelectBeforeResumed <- OpexRailDensifyPaxSelect;
::OpexSidingShapeWindow = OpexSidingShapeWindowResumed;
::OpexRailDensifyExtendPlan = OpexRailDensifyExtendPlanResumed;
::OpexRailServiceRatingBeginDirect = OpexRailServiceRatingBeginDirectResume;
::OpexRailDensifyPaxSelect = OpexRailDensifyPaxSelectResumed;
