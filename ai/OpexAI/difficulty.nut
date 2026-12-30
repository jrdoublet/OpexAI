// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* difficulty.nut -- Niveaux de difficulte et table centrale des capacites.
 *
 * 0 Easy, 1 Medium (defaut), 2 Hard. 3 reserve a CargoDist, hors menu.
 * Seul Hard passe sans consulter la table. Pour les autres niveaux,
 * exiger une correspondance exacte : Custom ne doit pas heriter de Hard.
 */

OPEX_DIFFICULTY <- 1;
OPEX_RELOAD_LEVEL <- null;

/* Garde avant les scans de courtoisie (Easy ou fair_play_courtesy). */
OPEX_LEVEL_LIMITS <- false;

OPEX_DIFFICULTY_MIN_LEVEL <- {
  exclusive_rights = 2,
  water_depot_dock_front = 2,
  second_airport_same_town = 2,

  air_joined_road_stops = 1,
  drive_through_road_stops = 1,
  preempt_last_airport_slot = 1,
  airport_rival_town = 1,
  compete_primary_industry = 1,
  encroach_rival_catchment = 1,
  debug_signs = 1,
  budget_sign_overlay = 1
};

/* Consultation unique d'autorisation d'une fonctionnalite selon le niveau actif. */
function OpexLevelAllows(feature)
{
  if (OPEX_DIFFICULTY == 2) return true;
  if (feature in OPEX_DIFFICULTY_MIN_LEVEL) {
    return OPEX_DIFFICULTY == OPEX_DIFFICULTY_MIN_LEVEL[feature];
  }
  return true;
}

// Save peut interrompre Start avant la publication du niveau actif.
function OpexSavedRightsAllowed(level)
{
  return level == OPEX_DIFFICULTY_MIN_LEVEL.exclusive_rights;
}

/* Campagnes municipales dans toutes les villes en facile. */
function OpexPubCampaignEnabled()
{
  return OPEX_DIFFICULTY <= 0;
}

/* Garde universelle des panneaux sur la carte en mode courtoisie. */
function OpexSignAllowed(kind)
{
  if (FAIR_PLAY_COURTESY) return false;
  if (kind == "budget") return OpexLevelAllows("budget_sign_overlay");
  return OpexLevelAllows("debug_signs");
}

/* Nettoyage des panneaux budgetaires existants lors d'un basculement ou rechargement. */
function OpexClearBudgetSigns(budgetSignIds)
{
  if (budgetSignIds == null) return;
  foreach (k, signId in budgetSignIds) {
    if (AISign.IsValidSign(signId)) AISign.RemoveSign(signId);
  }
  budgetSignIds.clear();
}
