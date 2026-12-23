// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* MODE-PRIORITAIRE : en multimodal air + rail, l'annee de depart ne
 * revient plus d'office a l'air. Le capital de depart va au mode qui le rend le mieux.
 *
 * Base de comparaison : le rendement annuel du meilleur projet payable de chaque mode, a
 * facteur de recette neutre (1) pour les deux. Les facteurs de recette par mode ne sont
 * pas encore mesures a ce moment de la partie : ce ne sont que leurs a priori.
 *
 * Regle d'attente. Une livre placee en air rapporte r_a par an des maintenant et s'est
 * remboursee au bout de 1 / r_a. Une livre gardee pour le rail attend T puis rapporte r_r
 * par an. Au moment ou l'air s'est rembourse, le rail a rendu davantage si
 *   r_r * (1 / r_a - T) > 1, soit r_r - r_a > r_a * r_r * T.
 * Si r_a * T >= 1, l'air s'est rembourse avant que le rail ne soit deploye : aucun r_r ne
 * peut l'emporter, la decision se prend sans attendre le vivier rail.
 *
 * T = 1/2 an : le rail absorbe le capital de depart au fil de l'annee de depart (mesure en
 * rail seul : 212 a 300 k sur 300 k, docs/journaux/mode_prioritaire_mesures_20261205.md,
 * section 10) ; absorbe a rythme constant, il attend en moyenne la moitie de cette annee.
 *
 * Etats (MODE_PRIO_STATE, sauvegarde) :
 *   0 = aucun projet air payable vu : regime historique ;
 *   3 = air vu, r_a * T < 1 : la regeneration en cours relance sa passe avec le vivier
 *       rail (la premiere annee ne genere que l'air) et tranche avant de selectionner ;
 *       l'etat ne survit a la regeneration que par une sauvegarde prise en son milieu ;
 *   1 = air prioritaire : financement de premiere annee reserve a l'air ; si la decision
 *       suit l'etat 3, un second appel a OpexBuildProjects a deja genere le vivier rail
 *       avec les plans AIR reutilises (task_projects.nut). Ce travail a deja consomme des
 *       opcodes : la decision AIR seule ne garantit pas une trajectoire identique ;
 *   2 = rail prioritaire : l'air est retenu jusqu'a la fin de l'annee de depart, le rail
 *       est finance comme hors premiere annee.
 * La decision est prise une fois ; rien ne change apres l'annee de depart. */
MODE_PRIO_UNSEEN <- 0;
MODE_PRIO_AIR <- 1;
MODE_PRIO_RAIL <- 2;
MODE_PRIO_PENDING <- 3;
MODE_PRIO_WAIT_YEARS <- 0.5;
/* Vrai pendant la seconde passe d'une regeneration, celle qui genere le vivier rail. */
MODE_PRIO_POOL_PASS <- false;

function OpexModePrioEnabled()
{
  /* Le vivier en tranches (grandes cartes) ne livre pas le vivier rail dans
   * la passe qui le demande. */
  return MODE_AIR && MODE_RAIL
      && CANDIDATE_SLICES_MODE <= 0;
}

function OpexModePrioStartYear()
{
  return AIDate.GetYear(AIDate.GetCurrentDate()) == OPEX_START_YEAR;
}

/* Rail prioritaire, ou decision en attente du vivier rail. */
function OpexModePrioHoldsAir()
{
  return (MODE_PRIO_STATE == MODE_PRIO_RAIL || MODE_PRIO_STATE == MODE_PRIO_PENDING)
      && OpexModePrioEnabled() && OpexModePrioStartYear();
}

function OpexModePrioRailFirst()
{
  return MODE_PRIO_STATE == MODE_PRIO_RAIL && OpexModePrioEnabled() && OpexModePrioStartYear();
}

function OpexModePrioAwaitsRailPool()
{
  return MODE_PRIO_STATE == MODE_PRIO_PENDING && OpexModePrioEnabled() && OpexModePrioStartYear();
}

/* Seconde passe d'une regeneration de premiere annee : le drapeau de premiere annee est
 * leve pour que la passe genere le rail. OpexModePrioSet le repose si l'air l'emporte. */
function OpexModePrioPoolPassBegin()
{
  MODE_PRIO_POOL_PASS = true;
  OPEX_AIR_CAT_FIRST_YEAR_ACTIVE = false;
}

/* La passe s'est terminee sans trancher (aucune selection atteinte) : regime historique. */
function OpexModePrioPoolPassEnd()
{
  if (MODE_PRIO_STATE == MODE_PRIO_PENDING)
    OpexModePrioSet(MODE_PRIO_AIR, "no_rail_pool", 0, OpexAvailableCapital());
  MODE_PRIO_POOL_PASS = false;
}

/* Rendement annuel en pour mille, a facteur de recette neutre, sur le capital que le
 * classement du portefeuille retient pour ce projet. AIR C121 porte deja son facteur k
 * dans la recette (recette = brute * k) : la part (k - 1) / k en est retiree. Le rail porte
 * le profit brut du modele. */
function OpexModePrioReturn(project)
{
  local profit = project.profitAnnual;
  local capital = OpexProjectFinanceCapital(project);
  if (project.mode == "air") {
    if (OpexAirProjectUsesRealization(project) && ESTIM_K_R.air > 0 && ("revenueAnnual" in project))
      profit = (profit - project.revenueAnnual * (ESTIM_K_R.air - 1.0) / ESTIM_K_R.air).tointeger();
    if (("decisionFinanceCapital" in project) && project.decisionFinanceCapital > 0)
      capital = project.decisionFinanceCapital;
  } else {
    capital = OpexEstimRailScoreCapital(project, capital);
  }
  if (capital <= 0) return 0;
  return (profit.tofloat() * 1000.0 / capital).tointeger();
}

function OpexModePrioSet(state, reason, railReturn, capitalBudget)
{
  MODE_PRIO_STATE = state;
  /* Meme transition que la premiere liaison AIR sous EB-14 (task_air.nut) : le rail
   * redevient finance au passage en cours. */
  if (state == MODE_PRIO_RAIL) OPEX_AIR_CAT_FIRST_YEAR_ACTIVE = false;
  /* L'air l'emporte pendant la passe du vivier rail : la premiere annee AIR reprend, la
   * selection de cette passe ne finance que l'air. */
  if (state == MODE_PRIO_AIR && MODE_PRIO_POOL_PASS) OPEX_AIR_CAT_FIRST_YEAR_ACTIVE = true;
  if (FAIR_PLAY_COURTESY) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " MODE_PRIO decision="
             + (state == MODE_PRIO_RAIL ? "rail" : (state == MODE_PRIO_AIR ? "air" : "pending"))
             + " reason=" + reason + " r_air=" + MODE_PRIO_RA + " r_rail=" + railReturn
             + " cap=" + capitalBudget);
}

/* A appeler sur la liste aplatie des alternatives d'une regeneration, avant tout filtre de
 * mode. railPool : cette passe a genere le vivier rail. Sans effet une fois la decision
 * prise, l'annee de depart passee, ou hors premiere annee AIR (rien a arbitrer). */
function OpexModePrioObserve(alternatives, capitalBudget, railPool)
{
  if (MODE_PRIO_STATE == MODE_PRIO_AIR || MODE_PRIO_STATE == MODE_PRIO_RAIL) return;
  if (!OpexModePrioEnabled() || !OpexModePrioStartYear()) return;
  if (!OPEX_AIR_CAT_FIRST_YEAR_ACTIVE && !MODE_PRIO_POOL_PASS) return;
  local bestAir = -1;
  local bestRail = 0;
  foreach (project in alternatives) {
    if (project == null || !("mode" in project)) continue;
    if (project.mode != "air" && project.mode != "rail") continue;
    if (OpexProjectFinanceCapital(project) > capitalBudget) continue;
    local r = OpexModePrioReturn(project);
    if (project.mode == "air") {
      if (r > bestAir) bestAir = r;
    } else if (r > bestRail) bestRail = r;
  }
  if (MODE_PRIO_STATE == MODE_PRIO_UNSEEN) {
    if (bestAir < 0) return;
    MODE_PRIO_RA = bestAir;
    if (bestAir * MODE_PRIO_WAIT_YEARS >= 1000) {
      OpexModePrioSet(MODE_PRIO_AIR, "air_repaid_before_rail", 0, capitalBudget);
      return;
    }
    OpexModePrioSet(MODE_PRIO_PENDING, "wait_rail_pool", 0, capitalBudget);
  }
  /* Le meilleur rail se lit sur le vivier entier : une premiere bande de distance n'en
   * donne pas le sommet. Vivier vide : r_r = 0, l'air l'emporte. */
  if (!railPool || !MODE_PRIO_POOL_PASS) return;
  if (bestAir > MODE_PRIO_RA) MODE_PRIO_RA = bestAir;
  local railWins = (bestRail - MODE_PRIO_RA) * 1000.0
      > MODE_PRIO_RA.tofloat() * bestRail * MODE_PRIO_WAIT_YEARS;
  OpexModePrioSet(railWins ? MODE_PRIO_RAIL : MODE_PRIO_AIR, "wait_rule", bestRail, capitalBudget);
}

function OpexModePrioWithoutAir(alternatives)
{
  local kept = [];
  foreach (project in alternatives)
    if (project == null || !("mode" in project) || project.mode != "air") kept.append(project);
  return kept;
}
