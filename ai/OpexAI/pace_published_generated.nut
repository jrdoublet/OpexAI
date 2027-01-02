// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Pace the next scan from the most recent catalogue publication.
function OpexRunNextTaskPublished()
{
  local tick = AIController.GetTick();
  if (SCALE_BUILD == null) SCALE_BUILD = { mark = tick, due = false, turn = false, track = null, rich = false };
  local build = SCALE_BUILD;
  if (OPEX_AIR_CAT_FIRST_YEAR_ACTIVE || this._projects == null) {
    build.mark = tick;
    return this._runNextTaskBeforePaced();
  }
  // Une seconde voie se cherche hors des passes : la prendre des le tour suivant.
  if (build.track == null && (SCALE_FIX & 131072)) build.track = OpexPaceTrack(this);
  local track = build.track;
  if (track != null) {
    while (track == this._railSearch && track.phase == "search"
        && AIController.GetTick() - tick < tick - build.mark) this._advanceRailSearchSliceWithLedgers();
    build.mark += BUILD_TIME_FACTOR * (AIController.GetTick() - tick);
    /* Trouve, la ligne est a poser ; sinon, la place de recherche est libre. */
    if (track != this._railSearch || track.phase != "search") {
      build.track = null;
      build.due = true;
    }
  } else if (!build.due && build.mark < tick) {
    build.mark = tick;
  }
  // Un portefeuille a refaire rendrait la main sans passer : le credit attend.
  if (build.due && !build.turn && (!this._portfolioInvalidated || OpexPortfolioPublished(this)) && AIController.GetTick() > build.mark) {
    for (local index = 0; index < this._taskQueue.len(); index++) {
      local task = this._taskQueue[index];
      if (task.name != "projects") continue;
      if (!task.enabled || (task.name in this._failedTasks)) break;
      if (DECISION_LOG) OpexDecide("SCALE_BUILD", "credit=" + (AIController.GetTick() - build.mark));
      local cursor = this._taskCursor, due = task.dueCycle;
      task.dueCycle = this._taskCycle;
      this._taskCursor = index;
      local ran = false;
      try {
        ran = this._runNextTaskBeforePaced();
      } catch (error) {
        this._taskCursor = cursor;
        task.dueCycle = due;
        throw error;
      }
      this._taskCursor = cursor;
      build.turn = true;
      return ran;
    }
  }
  build.turn = false;
  return this._runNextTaskBeforePaced();
}
