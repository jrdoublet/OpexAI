// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// air_scan_fix bit 32. Meme acquittement que _dispatchCatalog a l'entree
// d'un scan en cours. Aucun curseur avance et aucun projet publie ici.
function OpexPortfolioPublished(owner)
{
  local task = owner._taskQueue[0];
  return ("airRebuildState" in task) && task.airRebuildState != null && task.airRebuildState.published;
}

function OpexDispatchProjectsPublished(task, year)
{
  if (this._portfolioInvalidated && OpexPortfolioPublished(this)) {
    if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=lower site=projects was=1");
    this._portfolioInvalidated = false;
  }
  return this._dispatchProjectsBeforePublished(task, year);
}

OpexAI._dispatchProjectsBeforePublished <- OpexAI._dispatchProjects;
OpexAI._dispatchProjects <- OpexDispatchProjectsPublished;
