// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Decision prise au premier arbitrage air-rail et conservee au chargement. */
V275_CHOICE <- -1; // -1 attend la premiere observation, 0 conserve, 1 active

function OpexV275Save()
{
  local data = this._v275Save();
  data.v275Choice <- V275_CHOICE;
  return data;
}

function OpexV275Load(version, data)
{
  this._v275Load(version, data);
  /* Une ancienne sauvegarde n'est pas une nouvelle partie sans observation. */
  V275_CHOICE = data != null && ("v275Choice" in data) ? data.v275Choice : 0;
}

/* Meme perimetre qu'OpexPaxCandidates : tuiles des deux villes cibles. */
function OpexV275AirTowns(lines)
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

function OpexV275Touches(p, towns)
{
  return (p.src in towns) || (p.dst in towns);
}

/* L'index est reconstruit sur les lignes vivantes pour chaque publication
 * EB14 (bande puis fusion finale) et chaque mise a jour incrementale. */
function OpexV275Valid(p, lines, abandoned = null, ctx = null)
{
  if (p != null && p.mode == "rail" && p.kind == "pax") {
    if (ctx != null && !("v275Towns" in ctx)) ctx.v275Towns <- OpexV275AirTowns(lines);
    if (OpexV275Touches(p, ctx == null ? OpexV275AirTowns(lines) : ctx.v275Towns)) return false;
  }
  if (ctx != null) return OpexV275OriginalIndexed(p, lines, abandoned, ctx);
  return OpexV275OriginalValid(p, lines, abandoned);
}

/* Le stock peut aussi reintroduire une paire absente des groupes. Retirer
 * le trace devenu inutile et filtrer aussi les groupes deja publies. */
function OpexV275Merge(alternatives, stock)
{
  if (alternatives == null) return null;
  local towns = OpexV275AirTowns(this._lines);
  if (towns.len() == 0) return OpexV275OriginalMerge(alternatives, stock);
  /* delete peut reordonner la table en cours de parcours. */
  if (stock != null && stock.len() > 0) foreach (key, entry in clone stock) {
    if (entry != null && ("project" in entry) && entry.project != null
        && entry.project.kind == "pax" && OpexV275Touches(entry.project, towns))
      delete stock[key];
  }
  for (local i = alternatives.len() - 1; i >= 0; i--) {
    local p = alternatives[i];
    if (p != null && p.mode == "rail" && p.kind == "pax" && OpexV275Touches(p, towns))
      alternatives.remove(i);
  }
  return OpexV275OriginalMerge(alternatives, stock);
}

/* Point commun aux traces prets et a la reprise d'A*. STALE n'inscrit
 * aucun abandon de paire ni echec de geometrie. */
function OpexV275Execute(catalog, budget, candidate, plan)
{
  if (candidate.kind == "pax" && OpexV275Touches(candidate, OpexV275AirTowns(this._lines)))
    return { ok = false, reason = "STALE", iterations = plan.iterations, opcodes = plan.opcodes, error = 0 };
  return OpexV275OriginalExecute(catalog, budget, candidate, plan);
}

function OpexV275Apply()
{
  if (V275_CHOICE == 1) {
    /* Paquet V275/V207 mesure ensemble le 12/12, comme le rail sans AIR. */
    V275_RAIL_PAX_MM = 7;
    V207_RAIL_PAX_SHARE_PCT = 40;
    V207_RAIL_MAIL = true;
    V207_RAIL_PAX_JOINED_STOPS = 2;
  }
  if (!(V275_RAIL_PAX_MM & 1)) return;
  /* Capturer apres les surcharges bus et rail_repair_site. Lier l'instance,
   * jamais une copie de _lines que la reconciliation peut remplacer. */
  if (OpexV275OriginalExecute == null) {
    ::OpexV275OriginalIndexed <- OpexCandidateStillValidIndexed;
    ::OpexV275OriginalValid <- OpexCandidateStillValid;
    OpexV275OriginalExecute = OpexExecuteRailPlan;
  }
  ::OpexCandidateStillValidIndexed = OpexV275Valid;
  ::OpexCandidateStillValid = OpexV275Valid;
  ::OpexRailPrepMergeAlternatives = OpexV275Merge.bindenv(this);
  ::OpexExecuteRailPlan = OpexV275Execute.bindenv(this);
}

/* Premier passage UNSEEN -> AIR ou PENDING : RA vient d'etre fixe, avant
 * toute seconde passe qui pourrait le relever. 1000 convertit les pour mille. */
function OpexV275Set(state, reason, railReturn, capitalBudget)
{
  if (MODE_PRIO_STATE == MODE_PRIO_UNSEEN && V275_CHOICE == -1) {
    local q = (MODE_PRIO_RA / 1000.0) * MODE_PRIO_WAIT_YEARS;
    V275_CHOICE = q < 1 && !V275_MANUAL ? 1 : 0;
    OpexDiagLog("V275_AUTO q=" + q + " bestAir=" + MODE_PRIO_RA
        + " decision=" + (V275_MANUAL ? "manual" : (V275_CHOICE ? "package" : "keep")));
    if (V275_CHOICE == 1) {
      /* La premiere passe ne produit que l'air. La seconde reconstruit le
       * vivier, sans prior (bootstrap par etapes exclu par mode_prio). */
      this._railReadyStock.clear();
      this._c121RailPrepCandidates = null;
      this._c121RailPrepHold = false;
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
      if (this._po01cJob != null) {
        if (DECISION_LOG) OpexPO01CLog(this, this._po01cJob, "cancel", "v275");
        this._po01cJob = null;
        this._po01cPending = true;
        this._eb14RepublishWait = false;
      }
      PO02_RETRY = null;
      OpexV275Apply();
    }
  }
  OpexV275OriginalSet(state, reason, railReturn, capitalBudget);
}

function OpexV275Settings()
{
  OpexV275OriginalSettings();
  if (!MODE_AIR || !MODE_RAIL) return;
  V275_MANUAL = V275_MANUAL || OpexV207Active();
  if (V275_MANUAL && V275_CHOICE == 1) V275_CHOICE = 0;
  if (V275_CHOICE == -1) ::OpexModePrioSet = OpexV275Set.bindenv(this);
  OpexV275Apply();
}

OpexV275OriginalSettings <- OpexLoadSettings;
OpexV275OriginalSet <- OpexModePrioSet;
OpexV275OriginalMerge <- OpexRailPrepMergeAlternatives;
OpexV275OriginalExecute <- null;
OpexLoadSettings = OpexV275Settings;
OpexAI._v275Save <- OpexAI.Save;
OpexAI._v275Load <- OpexAI.Load;
OpexAI.Save <- OpexV275Save;
OpexAI.Load <- OpexV275Load;

/* Conserver les arguments des deux appels, sans commande. Les poses
 * peuvent suspendre seulement apres inscription du courrier et du prochain ID. */
function OpexV275DeferStops(platform, station, town, cargo, limit)
{
  if (OpexLevelAllows("drive_through_road_stops"))
    V275_STOPS.append([platform, station, town, cargo, limit]);
}

function OpexV275Record(candidate, result, posPacked, year, railPlan = null)
{
  local built = this._v275Record(candidate, result, posPacked, year, railPlan);
  foreach (s in V275_STOPS) OpexV275OriginalStops(s[0], s[1], s[2], s[3], s[4]);
  V275_STOPS.clear();
  return built;
}

V275_STOPS <- [];
OpexV275OriginalStops <- OpexV207RailBuildJoinedStops;
OpexV207RailBuildJoinedStops = OpexV275DeferStops;
OpexAI._v275Record <- OpexAI._recordRailAttempt;
OpexAI._recordRailAttempt <- OpexV275Record;
