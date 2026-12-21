// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 passe 2 : globales du bloc APRES require(builder_road.nut),
 * donc apres TOP_K de candidates.nut. */
/* Borne historique TOP_K des classements de candidats, reprise de candidates.nut.
 * Elle reste distincte de PROJECT_TOP_K = 64, borne du portefeuille finance ; ces 20
 * entrees ne limitent donc pas a elles seules tous les examens d'une annee de jeu. */
TOP_K <- 20;
/* Plancher de caisse du remboursement mensuel (capital.nut, _dispatchRepay).
 * Les 300000 GBP sont la valeur historique figee par V236 (a46f3d20) ; ce n'est plus un
 * reglage relu dans Start(). Le seuil ne derive ni du devis de tete ni du capital engage et
 * ne suit pas l'inflation (revue 07/12, 02 P3-1/P3-5). */
LOAN_REPAY_FLOOR <- 300000;
/* Le chemin rail courant est segmente et reprenable (builder_rail.nut, rail_path/) ;
 * les anciens interrupteurs resumable/segmented ne sont plus exposes. */
/* Journalisation structuree : initialisation fausse ; OpexLoadSettings lit probes & 508.
 * probes vaut 0 au defaut. decision_log n'est plus un reglage. */
DECISION_LOG <- false;
_lastProjectScanMonth <- -1;
/* Sonde ESTIM decision : etat transitoire, sans sauvegarde ni allocation OFF. */
ESTIM_DTRACE_LAST_MONTH <- -1;
ESTIM_DTRACE_OUT_MONTH <- -1;
ESTIM_DTRACE_OUT_COUNT <- 0;
/* C33.3 : base historique d'une annee conventionnelle pour le delai d'abandon (365 jours).
 * _pruneAbandonedPairs multiplie par le nombre d'echecs et borne a 1825 jours ; les entrees
 * sans date restent intactes. abandon_memory n'est plus un reglage. */
ABANDON_COOLDOWN_DAYS <- 365;
/* Les filtres d'abandon et de site sont dans candidates.nut ; la reconstitution de flotte
 * routiere est dans task_road.nut. Les anciens switches origin_sitable/road_refleet ont
 * disparu ; leurs commentaires d'ablation ne decrivent plus des options de Start(). */
/* Valeur interne historique, egalement fixee a 1 par settings.nut ; portfolio_max_batch
 * n'est plus expose. La poursuite des chantiers releve de la passe C75 dans task_projects.nut. */
PORTFOLIO_MAX_BATCH <- 1;
/* Les anciennes variantes de batch C38/P2 ne sont plus des switches dans ce bloc. */
/* C43/E3 famille 2 : PORTFOLIO_REFRESH_MIN_GAIN mord-il independamment du doublement (l'autre
 * moitie de la condition ET) ? Compteurs cumulatifs, publies en delta annuel par la tache
 * "report". */
PORTFOLIO_REFRESH_PROBE <- false;
PORTFOLIO_REFRESH_PROBE_CHECKS <- 0;
PORTFOLIO_REFRESH_PROBE_GAIN_OK <- 0;
PORTFOLIO_REFRESH_PROBE_DOUBLE_OK <- 0;
PORTFOLIO_REFRESH_PROBE_DOUBLE_ONLY <- 0;
/* Mesure autonome du cout de OpexCatalog.refresh par OpexOpsMeasureBegin/End (budget.nut).
 * OpexBudget.begin/end gere maintenant l'imbrication par _depth ; un end imbrique rend 0
 * et laisse l'attribution a la mesure externe. Ce marqueur autonome evite cette attribution. */
PORTFOLIO_REFRESH_PROBE_REFRESH_OPS <- 0;
PORTFOLIO_REFRESH_PROBE_REFRESH_COUNT <- 0;
/* Heritage du plancher relatif : valeur interne fixee a 0 ici et par settings.nut ; le
 * reglage portfolio_floor_pct a disparu. Le rejet du profit calibre non positif est
 * distinct et permanent dans OpexProjectSelectAffordable (revue 07/12 P0-1, ancien
 * profit_floor_fix fige a 3). */
PORTFOLIO_FLOOR_PCT <- 0;
/* Les anciennes ablations de marge AIR, de memoire d'abandon, economy_fix et pricing_fix
 * ne sont plus exposees. Les marges et facteurs effectivement utilises se lisent dans
 * projects_finance.nut, economy.nut et air_economics_c121.nut.
 * Les mesures de septembre 2026 precedant le 09/09 restent dans les archives ; elles ne
 * constituent pas une qualification du code courant. */
/* L'ancien air_roi_order est devenu le tri permanent OpexAirFleetSortSelect :
 * _resizeAirFleets trie une copie de references aux lignes, apres le filtre de cadence,
 * sans changer l'ordre de _lines. Aucun interrupteur ne retablit l'ordre de construction. */
