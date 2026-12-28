// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* idle_awaited_lean (0 ou 1, defaut 0) : meme reponse qu'OpexIdleAwaited (idle_cash.nut), moins
 * d'opcodes. Seul compte un projet valide, mieux classe et plus cher que la bourse. Le rang et le devis
 * se lisent dans le projet ; la validite parcourt toutes nos lignes. L'origine valide donc chaque projet
 * mieux classe avant d'en regarder le prix, a chaque avion propose. Ici, rang et prix d'abord, puis
 * arret au premier projet valide. */
function OpexIdleHolds(owner, project, purse, score, kDec)
{
  if (project == null || !("profitAnnual" in project) || project.profitAnnual <= 0) return false;
  if (OpexSelectRejectScore(project, kDec) <= score) return false;
  if (OpexCityFeederFullQuote(owner._projects, project) <= purse) return false;
  local ahead = {};
  OpexCityFeederRankAhead(owner, project, score, kDec, ahead);
  return ahead.len() > 0;
}

function OpexIdleAwaitedLean(owner, purse, score)
{
  OpexEnsureSelection(owner);
  local projects = owner._projects;
  if (projects == null) return true;
  local kDec = OpexGetCachedDiscountFactor();
  if (("best" in projects) && projects.best != null)
    foreach (project in projects.best) if (OpexIdleHolds(owner, project, purse, score, kDec)) return true;
  if (("candidateGroups" in projects) && projects.candidateGroups != null)
    foreach (key, group in projects.candidateGroups)
      foreach (project in group) if (OpexIdleHolds(owner, project, purse, score, kDec)) return true;
  return false;
}

::OpexIdleAwaited = OpexIdleAwaitedLean;
