// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Meme perimetre qu'OpexPaxCandidates : tuiles des deux villes cibles. */
function OpexArbitrageAirTowns(lines)
{
  local towns = {};
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || (("scrapping" in line) && line.scrapping)) continue;
    towns.rawset(line.originA, true);
    towns.rawset(line.originB, true);
  }
  return towns;
}

function OpexArbitrageTouchesAirTown(p, towns)
{
  return (p.src in towns) || (p.dst in towns);
}

/* L'index est reconstruit sur les lignes vivantes pour chaque publication
 * par bandes de rail (bande puis fusion finale) et chaque mise a jour incrementale. */
function OpexCandidateStillValidArbitrated(p, lines, abandoned = null, ctx = null)
{
  if (p != null && p.mode == "rail" && p.kind == "pax") {
    if (ctx != null && !("servedAirTowns" in ctx)) ctx.servedAirTowns <- OpexArbitrageAirTowns(lines);
    if (OpexArbitrageTouchesAirTown(p, ctx == null ? OpexArbitrageAirTowns(lines) : ctx.servedAirTowns)) return false;
  }
  if (ctx != null) return OpexCandidateStillValidIndexedPreAirRail(p, lines, abandoned, ctx);
  return OpexCandidateStillValidBeforeArbitrated(p, lines, abandoned);
}

/* Le stock peut aussi reintroduire une paire absente des groupes. Retirer
 * le trace devenu inutile et filtrer aussi les groupes deja publies. */
function OpexArbitrageMergeStock(alternatives, stock)
{
  if (alternatives == null) return null;
  local towns = OpexArbitrageAirTowns(this._lines);
  if (towns.len() == 0) return OpexArbitrageDirectMerge(alternatives, stock);
  /* delete peut reordonner la table en cours de parcours. */
  if (stock != null && stock.len() > 0) foreach (key, entry in clone stock) {
    if (entry != null && ("project" in entry) && entry.project != null
        && entry.project.kind == "pax" && OpexArbitrageTouchesAirTown(entry.project, towns))
      delete stock[key];
  }
  for (local i = alternatives.len() - 1; i >= 0; i--) {
    local p = alternatives[i];
    if (p != null && p.mode == "rail" && p.kind == "pax" && OpexArbitrageTouchesAirTown(p, towns))
      alternatives.remove(i);
  }
  return OpexArbitrageDirectMerge(alternatives, stock);
}

/* Point commun aux traces prets et a la reprise d'A*. STALE n'inscrit
 * aucun abandon de paire ni echec de geometrie. */
function OpexExecuteRailPlanArbitrated(catalog, budget, candidate, plan)
{
  if (candidate.kind == "pax" && OpexArbitrageTouchesAirTown(candidate, OpexArbitrageAirTowns(this._lines)))
    return { ok = false, reason = "STALE", iterations = plan.iterations, opcodes = plan.opcodes, error = 0 };
  return OpexArbitrageDirectExecute(catalog, budget, candidate, plan);
}

function OpexArbitrageApplyChoice()
{
  if (OPEX_AIR_RAIL_ARBITRAGE_CHOICE == 1) {
    /* Combiner arbitrage train-avion et desserte ferroviaire des voyageurs comme en rail seul. */
    RAIL_PAX_ARBITRAGE_MASK = 7;
    RAIL_PAX_CATCHMENT_PCT = RAIL_PAX_CATCHMENT_NO_AIR_PCT;
    RAIL_PAX_WITH_MAIL = true;
    RAIL_PAX_JOINED_STOPS_MAX = RAIL_PAX_JOINED_STOPS_NO_AIR;
  }
  if (!(RAIL_PAX_ARBITRAGE_MASK & 1)) return;
  /* Capturer apres les surcharges bus et rail_repair_site. Lier l'instance,
   * jamais une copie de _lines que la reconciliation peut remplacer. */
  if (OpexArbitrageDirectExecute == null) {
    ::OpexCandidateStillValidIndexedPreAirRail <- OpexCandidateStillValidIndexed;
    ::OpexCandidateStillValidBeforeArbitrated <- OpexCandidateStillValid;
    OpexArbitrageDirectExecute = OpexExecuteRailPlan;
  }
  ::OpexCandidateStillValidIndexed = OpexCandidateStillValidArbitrated;
  ::OpexCandidateStillValid = OpexCandidateStillValidArbitrated;
  ::OpexRailPrepMergeAlternatives = OpexArbitrageMergeStock.bindenv(this);
  ::OpexExecuteRailPlan = OpexExecuteRailPlanArbitrated.bindenv(this);
}

/* Premier passage UNSEEN -> AIR ou PENDING : RA vient d'etre fixe, avant
 * toute seconde passe qui pourrait le relever. 1000 convertit les pour mille. */
function OpexModePrioSetArbitrated(state, reason, railReturn, capitalBudget)
{
  if (MODE_PRIO_STATE == MODE_PRIO_UNSEEN && OPEX_AIR_RAIL_ARBITRAGE_CHOICE == -1) {
    local q = (MODE_PRIO_RA / 1000.0) * MODE_PRIO_WAIT_YEARS;
    OPEX_AIR_RAIL_ARBITRAGE_CHOICE = q < 1 && !OPEX_AIR_RAIL_ARBITRAGE_MANUAL ? 1 : 0;
    OpexDiagLog("V275_AUTO q=" + q + " bestAir=" + MODE_PRIO_RA
        + " decision=" + (OPEX_AIR_RAIL_ARBITRAGE_MANUAL ? "manual" : (OPEX_AIR_RAIL_ARBITRAGE_CHOICE ? "package" : "keep")));
    if (OPEX_AIR_RAIL_ARBITRAGE_CHOICE == 1) {
      /* La premiere passe ne produit que l'air. La seconde reconstruit le
       * vivier, sans prior (bootstrap par etapes exclu par mode_prio). */
      this._railReadyStock.clear();
      this._rankedRailPrepCandidates = null;
      this._railPrepOnHold = false;
      this._ranked = null;
      if (this._railSearch != null && this._railSearch.kind == "primary"
          && this._railSearch.candidate.kind == "pax") {
        if (this._activeWorker != null && (this._activeWorker.kind == "rail_stock"
            || this._activeWorker.kind == "rail_search")) {
          OpexWorkerCancel(this._activeWorker);
          this._activeWorker = null;
        }
        this._railSearch = null;
      }
      if (this._asyncGenerationJob != null) {
        if (DECISION_LOG) OpexAsyncRegenLogBatch(this, this._asyncGenerationJob, "cancel", "air_rail_arbitration");
        this._asyncGenerationJob = null;
        this._asyncGenerationPending = true;
        this._waitingForRailPublication = false;
      }
      ASYNC_DEFER_RETRY_STATE = null;
      OpexArbitrageApplyChoice();
    }
  }
  OpexModePrioSetBeforeArbitrated(state, reason, railReturn, capitalBudget);
}

OpexModePrioSetBeforeArbitrated <- OpexModePrioSet;
OpexArbitrageDirectMerge <- OpexRailPrepMergeAlternatives;
OpexArbitrageDirectExecute <- null;

ARBITRAGE_DEFERRED_STOPS <- [];
