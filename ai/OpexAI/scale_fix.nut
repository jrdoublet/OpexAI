// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* GRANDES-CARTES (reglage scale_fix, masque, defaut 133095 depuis le 31/12 ; a 0, module non charge).
 *
 * Les recherches de sites et le calcul des projets peuvent occuper la boucle
 * pendant des mois sur une grande carte. Leur cout augmente avec le nombre
 * de villes et d'industries. Les decouper laisse du temps a la construction.
 *   bit 1. Le balayage aerien apres une alerte de creneau libere _activeWorker, qui
 *           suspendait taches de fond, chantiers et catalogue jusqu'a sa fin ;
 *   bit 2. La preparation des projets ferroviaires se fait par tranches, et sa liste est
 *           datee de sa fin et non du mois de son debut ;
 *   bit 4 : la priorite des feeders de ville compare le rang avant de revalider le projet ;
 *   bit 8 : sans bus en vente, l'horizon routier vient du meilleur camion ;
 *   bit 16. Sans emprunt, le plancher marginal ne demande qu'un profit positif.
 *
 * Partage du temps, bits 1 et 2. Une tranche dure au plus autant de ticks que le reste de la
 * boucle en a pris depuis la tranche precedente. Le travail avance donc aussi vite que la
 * boucle le permet et ne la ralentit pas de plus d'un facteur constant, quelle que soit la
 * carte : ni budget choisi, ni seuil de taille. Une unite qui deborde de sa part (un site, une
 * paire) est rendue sur les tours suivants : la date de reprise est repoussee d'autant. */

/* Travail : { worker, key, date, tick, mark, wait, ticks, slices, running, hubs }. Jamais
 * sauvegarde tel quel : Save remet l'intention en file et le balayage repart de son debut, comme le
 * travailleur regen_candidates (persist.nut). */
SCALE_SCAN <- null;
SCALE_QUEUE <- null; // balayages cibles en attente, repris par la file au chargement
/* Travail rail et datation de la derniere liste complete. Transitoires, comme le stock et
 * la liste de rail_air_year_prep.nut. Load les recalcule. */
SCALE_RAIL <- null;
SCALE_RAIL_DONE <- null;

function OpexScaleMark(from, share)
{
  local now = AIController.GetTick(), over = now - from - share;
  return over > 0 ? now + over : now;
}

/* ------------------------------------------------------------------ bit 1 */

/* Seul le mode AIR sait reprendre a son curseur ; les autres modes gardent leur chemin. */
function OpexScaleAirOnly(payload)
{
  return payload != null && typeof payload == "table" && ("modes" in payload)
      && payload.modes != null && payload.modes.len() == 1 && payload.modes[0] == "air";
}

function OpexScaleScanTake(ai, key, payload)
{
  local tick = AIController.GetTick();
  SCALE_SCAN = { worker = { kind = "regen_candidates", state = payload, ai = ai }, key = key,
      date = AIDate.GetCurrentDate(), tick = tick, mark = tick, wait = false,
      ticks = 0, slices = 0, running = false, hubs = null };
}

/* Un balayage a la fois ; les suivants attendent ici et non dans la file des intentions, ou
 * chacun serait repris et remis a chaque tour devant les chantiers. */
function OpexDispatchReactiveIntentionScaled(intention)
{
  if (intention == null || intention.kind != "refresh_entity" || !OpexScaleAirOnly(intention.payload))
    return this._dispatchReactiveIntentionBeforeScaled(intention);
  if (SCALE_QUEUE == null) SCALE_QUEUE = OpexReactiveQueue();
  SCALE_QUEUE.enqueue(intention.key, intention.kind, intention.payload);
  return false;
}

function OpexScaleScanStep(ai)
{
  local scan = SCALE_SCAN, tick = AIController.GetTick();
  /* Le premier portefeuille appartient a catalog (OpexWorkerRegenCandidatesCatalogStep) :
   * attendre sa publication complete, sans faire tourner la file de fond a sa place. */
  if (ai._projects == null) scan.wait = true;
  if (scan.wait) {
    local catalog = ai._taskQueue[0];
    if (ai._projects == null || (("airRebuildState" in catalog) && catalog.airRebuildState != null)) {
      scan.mark = tick;
      return;
    }
    scan.wait = false;
  }
  local share = tick - scan.mark;
  if (share <= 0) return;
  scan.running = true;
  local outcome = OpexTraceWorkerStep(scan.worker, share * OPS_PER_TICK, tick + share);
  scan.running = false;
  scan.mark = OpexScaleMark(tick, share);
  scan.ticks += AIController.GetTick() - tick;
  scan.slices++;
  if (outcome == "running") return;
  SCALE_SCAN = null;
  if (DECISION_LOG) OpexDecide("SCALE_SCAN", "key=" + scan.key + " outcome=" + outcome
      + " days=" + (AIDate.GetCurrentDate() - scan.date) + " ticks=" + scan.ticks
      + " elapsed=" + (AIController.GetTick() - scan.tick) + " slices=" + scan.slices);
}

/* La phase des hubs (air_planning.nut) repart de zero quand le nombre de lignes ou d'aeroports
 * change. Le balayage d'un seul bloc ne le voyait jamais ; en tranches, chaque chantier
 * l'effacait. La signature lue a l'entree vaut pour tout le balayage : la reprise revalide
 * chaque hub et chaque site, et le chantier revalide le projet. */
function OpexAirHubTopologySignatureScaled(lines)
{
  if (SCALE_SCAN == null || !SCALE_SCAN.running) return OpexAirHubTopologySignatureBeforeScaled(lines);
  if (SCALE_SCAN.hubs == null) SCALE_SCAN.hubs = OpexAirHubTopologySignatureBeforeScaled(lines);
  return SCALE_SCAN.hubs;
}

/* L'appelant ecarte juste apres les paires hors de la ville visee : les ecarter avant evite
 * de revalider leur hub et leur site a chaque reprise. */
function OpexAirSkipRestoredHubPairScaled(ctx, airport, arm, hubA, hubB, site, plane)
{
  local town = ctx.targetTownId;
  if (town >= 0 && hubA.town.id != town && (site != null ? site : hubB).town.id != town) return true;
  return OpexAirSkipRestoredHubPairBeforeScaled(ctx, airport, arm, hubA, hubB, site, plane);
}

/* Meme format que la file, balayage en cours d'abord : la sauvegarde se relit avec ou sans le
 * reglage, et restoreItem fusionne une cle deja en file. */
function OpexSaveReactiveQueueScaled(queue)
{
  local out = [];
  if (SCALE_SCAN != null) {
    local saved = OpexSaveActiveWorker(SCALE_SCAN.worker);
    if (saved != null) out.append({ key = SCALE_SCAN.key, kind = "refresh_entity",
        payload = saved.state, enqueuedDate = SCALE_SCAN.date, count = 1 });
  }
  out.extend(OpexSaveReactiveQueueBeforeScaled(queue));
  if (SCALE_QUEUE != null) out.extend(OpexSaveReactiveQueueBeforeScaled(SCALE_QUEUE));
  return out;
}

/* ------------------------------------------------------------------ bit 2 */

/* Memes paires et memes estimateurs que OpexBuildCandidates : le balayage reprenable du
 * vivier rail (async_regen.nut), borne a railMax comme la version d'un seul bloc, sur une
 * copie du catalogue et des lignes. */
function OpexScaleRailStart(ai)
{
  local catalog = clone ai._catalog;
  catalog.bounds = OpexCatalogBounds(ai._catalog);
  local far = catalog.bounds.railMax, units = [];
  foreach (unit in OpexAsyncBuildRailUnits(ai._catalog)) {
    if (unit.kind == "long_goods" || unit.low > far) continue;
    if (unit.high > far) unit.high = far;
    units.append(unit);
  }
  ::OpexSitableCache = {};
  local tick = AIController.GetTick();
  local job = { railScanCatalog = catalog, lines = OpexAsyncSnapshotLines(ai._lines),
      abandoned = clone ai._abandonedPairs, paxDiagnostics = null, paxMode = RAIL_PAX_ARBITRAGE_MASK,
      units = units, stats = OpexRailCandidateStats(), top = [], bands = 0, partial = false,
      iterator = null, date = AIDate.GetCurrentDate(), mark = tick, ticks = 0, slices = 0 };
  job.iterator = OpexScaleRailScan(job);
  return job;
}

/* Les k premiers d'une union sont parmi les k premiers de chaque part : garder TOP_K
 * candidats par bande suffit et borne la memoire. */
function OpexScaleRailScan(job)
{
  foreach (unit in job.units) {
    local found = clone job.top;
    local child = OpexAsyncScanRailBand(job, unit, found, job.stats);
    while (child.getstatus() != "dead") { resume child; yield null; }
    // Taille du vivier selon la proportion de candidats menant a un trace.
    job.top = OpexTopK(found, TOP_K);
    job.bands++;
    yield null;
  }
}

function OpexScaleRailStep(ai)
{
  local job = SCALE_RAIL, tick = AIController.GetTick();
  /* La preparation ne sert que l'annee AIR, et la liste depend du partage rail-AIR des villes. */
  if (!OPEX_AIR_CAT_FIRST_YEAR_ACTIVE || job.paxMode != RAIL_PAX_ARBITRAGE_MASK) {
    job.iterator = null; // cycle job - generateur
    SCALE_RAIL = null;
    return;
  }
  /* Memes conditions que le depart d'un trace : sinon le travail attend, sans se perdre. */
  // Stock cible selon le rythme de consommation et le delai de preparation des traces.
  if (!ai._airYearPrepTrigger() || (ai._railReadyStock != null
      && ai._railReadyStock.len() >= OPEX_AIR_YEAR_RAIL_PREP_MAX)) {
    job.mark = tick;
    return;
  }
  local share = tick - job.mark;
  if (share <= 0) return;
  local mark = OpexOpsMeasureBegin(), budget = share * OPS_PER_TICK;
  do {
    ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
    resume job.iterator;
  } while (job.iterator.getstatus() != "dead" && OpexOpsMeasureEnd(mark) < budget);
  job.mark = OpexScaleMark(tick, share);
  job.ticks += AIController.GetTick() - tick;
  job.slices++;
  if (job.iterator.getstatus() != "dead") return;
  job.iterator = null;
  local now = AIDate.GetCurrentDate();
  ai._rankedRailPrepCandidates = job.top;
  SCALE_RAIL_DONE = { date = now, days = now - job.date };
  SCALE_RAIL = null;
  if (DECISION_LOG) OpexDecide("SCALE_RAIL", "phase=done pairs=" + job.stats.pairsTotal
      + " kept=" + job.top.len() + " days=" + (now - job.date) + " ticks=" + job.ticks
      + " slices=" + job.slices);
}

/* Remplace _airYearPrepMaybeCatalog. Une liste vaut jusqu'a la fin du mois ou elle s'acheve,
 * et au moins le temps qu'elle a pris ; la precedente sert pendant que la suivante se fait. */
function OpexAirYearPrepMaybeCatalogScaled()
{
  if (CANDIDATE_SLICES_MODE > 0) return this._airYearPrepMaybeCatalogBeforeScaled();
  if (!this._airYearPrepTrigger() || this._catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (SCALE_RAIL != null) {
    /* Au rythme mesure, le balayage finirait apres l'annee qu'il sert : les bandes lues,
     * les plus fortes d'abord, valent mieux que rien. */
    local job = SCALE_RAIL;
    if (job.bands > 0 && (this._rankedRailPrepCandidates == null || job.partial)) {
      local left = AIDate.GetDate(AIDate.GetYear(now) + 1, 1, 1) - now;
      if ((now - job.date) * (job.units.len() - job.bands) > left * job.bands) {
        job.partial = true;
        this._rankedRailPrepCandidates = job.top;
      }
    }
    return;
  }
  if (this._rankedRailPrepCandidates != null && SCALE_RAIL_DONE != null) {
    local end = SCALE_RAIL_DONE.date;
    if (now - end < SCALE_RAIL_DONE.days || (AIDate.GetMonth(now) == AIDate.GetMonth(end)
        && AIDate.GetYear(now) == AIDate.GetYear(end))) return;
  }
  SCALE_RAIL = OpexScaleRailStart(this);
}

/* ------------------------------------------------------------- bits 1 et 2 */

function OpexRunOrchestratorTickScaled()
{
  if (SCALE_FIX & 1) {
    /* Travailleur relu d'une sauvegarde prise sans le reglage. */
    local worker = this._activeWorker;
    if (worker != null && SCALE_SCAN == null && worker.kind == "regen_candidates"
        && OpexScaleAirOnly(worker.state)) {
      this._activeWorker = null;
      OpexScaleScanTake(this, "reactive|save", worker.state);
    }
    if (SCALE_SCAN == null && SCALE_QUEUE != null) {
      local next = SCALE_QUEUE.pop();
      if (next != null) OpexScaleScanTake(this, next.key, next.payload);
    }
    if (SCALE_SCAN != null) OpexScaleScanStep(this);
  }
  if (SCALE_RAIL != null) OpexScaleRailStep(this);
  return this._runOrchestratorTickBeforeScaled();
}

/* ------------------------------------------------------------------ bit 4 */

/* Les filtres d'OpexCityFeederRankAhead sont des lectures cumulees : leur ordre ne change
 * pas le resultat. Le rang se lit dans le projet, la revalidation parcourt toutes les
 * lignes : comparer le rang d'abord ne paie la seconde que pour les projets devant. */
function OpexCityFeederRankAheadScaled(owner, project, score, kDec, ahead)
{
  if (project == null || !("profitAnnual" in project) || project.profitAnnual <= 0) return;
  if (OpexSelectRejectScore(project, kDec) <= score) return;
  OpexCityFeederRankAheadBeforeScaled(owner, project, score, kDec, ahead);
}

/* ------------------------------------------------------------------ bit 8 */

/* OpexRefreshEpochBounds n'elargit la fenetre routiere que sur le temps de transit d'un bus.
 * Sans bus en vente, meme formule avec le meilleur camion de chaque cargo. */
function OpexRefreshEpochBoundsScaled(catalog)
{
  OpexRefreshEpochBoundsBeforeScaled(catalog);
  if (catalog == null || OpexGetEpochVehicle(AIVehicle.VT_ROAD, catalog.paxCargo) != null) return;
  local bounds = catalog.bounds, reach = 0, cargos = AICargoList();
  for (local cargo = cargos.Begin(); !cargos.IsEnd(); cargo = cargos.Next()) {
    local truck = OpexGetEpochVehicle(AIVehicle.VT_ROAD, cargo);
    if (truck == null) continue;
    local tau = OpexDaysPerTile(AIEngine.GetMaxSpeed(truck).tofloat() * 0.8, bounds.ticksPerDay);
    if (tau <= 0.0) continue;
    local tiles = ((OpexCargoTransitHorizon(cargo, 25).tofloat() * 2.5) / tau).tointeger();
    if (tiles > reach) reach = tiles;
  }
  if (reach > bounds.railMax) reach = bounds.railMax;
  if (reach <= bounds.roadGenMax) return;
  if (DECISION_LOG) OpexDecide("SCALE_TRUCK", "roadGen=" + bounds.roadGenMax + " to=" + reach);
  bounds.roadGenMax = reach;
}

/* ----------------------------------------------------------------- bit 16 */

/* Le filtre ecarte les projets dont le profit par vehicule est sous la moyenne du mode, le
 * prix d'une place de vehicule, ou de l'argent, quand l'un des deux manque. Sans emprunt, rien
 * n'attend cet argent (l'ordre du portefeuille a deja classe les projets) et les places libres
 * sont verifiees a la selection : seul un profit prevu positif compte. */
function OpexFloorScanScaled(lines, project)
{
  if (project != null && AICompany.GetLoanAmount() <= 0) return OpexCalibratedProfit(project) <= 0;
  return OpexFloorScanBeforeScaled(lines, project);
}

/* -------------------------------------------------------------- installation */

/* Apres city_feeder.nut et air_rail_arbitrage.nut, avant la creation de l'instance. */
function OpexScaleInstall()
{
  if (SCALE_FIX & 3) {
    OpexAI._runOrchestratorTickBeforeScaled <- OpexAI._runOrchestratorTick;
    OpexAI._runOrchestratorTick <- OpexRunOrchestratorTickScaled;
  }
  if (SCALE_FIX & 1) {
    OpexAI._dispatchReactiveIntentionBeforeScaled <- OpexAI._dispatchReactiveIntention;
    OpexAI._dispatchReactiveIntention <- OpexDispatchReactiveIntentionScaled;
    ::OpexSaveReactiveQueueBeforeScaled <- OpexSaveReactiveQueue;
    ::OpexSaveReactiveQueue = OpexSaveReactiveQueueScaled;
    ::OpexAirHubTopologySignatureBeforeScaled <- OpexAirHubTopologySignature;
    ::OpexAirHubTopologySignature = OpexAirHubTopologySignatureScaled;
    ::OpexAirSkipRestoredHubPairBeforeScaled <- OpexAirSkipRestoredHubPair;
    ::OpexAirSkipRestoredHubPair = OpexAirSkipRestoredHubPairScaled;
  }
  if (SCALE_FIX & 2) {
    OpexAI._airYearPrepMaybeCatalogBeforeScaled <- OpexAI._airYearPrepMaybeCatalog;
    OpexAI._airYearPrepMaybeCatalog <- OpexAirYearPrepMaybeCatalogScaled;
  }
  if (SCALE_FIX & 4) {
    ::OpexCityFeederRankAheadBeforeScaled <- OpexCityFeederRankAhead;
    ::OpexCityFeederRankAhead = OpexCityFeederRankAheadScaled;
  }
  if (SCALE_FIX & 8) {
    ::OpexRefreshEpochBoundsBeforeScaled <- OpexRefreshEpochBounds;
    ::OpexRefreshEpochBounds = OpexRefreshEpochBoundsScaled;
  }
  if (SCALE_FIX & 16) {
    ::OpexFloorScanBeforeScaled <- OpexFloorScan;
    ::OpexFloorScan = OpexFloorScanScaled;
  }
}
OpexScaleInstall();
