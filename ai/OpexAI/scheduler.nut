// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 : deplace depuis main.nut (passe 1, deplacement pur, aucun corps retouche). */
/* C41.11 : enveloppe strictement observatoire. Si la tranche A* est mesuree comme en C41.46,
 * Q = max(ops - tranche, 0) revient a la tache de file et C = ops - Q a la continuation.
 * `calls` compte les contributions : une pour la tranche, une pour la tache, meme a zero ops ;
 * `ran` ne compte que sur la tache. Pour L = mark.left et U = min(C, L), la continuation recoit
 * (slackAvailable, slackUsed, slackLeft) = (U, U, 0), puis la tache recoit le reliquat L - U.
 * Les sommes restent donc L, min(ops, L), max(L - ops, 0), sans slack retroactif entre ticks.
 * Sans mesure (sentinelle -1, notamment extension seule), garder l'unique contribution
 * historique, avec ran et toute la marge. Une categorie jointe conserve les deux etats rail.
 * Tout ce traitement reste APRES le retour sans sonde, dont le chemin execute est inchange. */
function OpexAI::_runNextTaskWithSlackLedger()
{
  if (V216_PROBE) OpexV216MonthlyTick();
  if (V211_RIVALS) OpexV211QuarterlyTick();
  if (DECISION_LOG) OpexV262OrphanSurvey(this._lines);
  this._v217RailRefill();
  if (V259_BRIDGE_RENEW > 0) this._v259CheckNewBridges();
  if ((!C41_SLACK_LEDGER && !C41_MONTHLY_BUSY_LEDGER && !C41_OPPORTUNITY_LEDGER && !C41_ADMISSION_LEDGER
       && !C41_RAIL_SLICE_LEDGER && !C39_PASS_CLOCK_LEDGER)
      || this._c41SlackLedger == null) {
    local res = this._runNextTask();
    this._railWorkerSteppedThisTick = false;
    return res;
  }
  if (C41_MONTHLY_BUSY_LEDGER) {
    local date = AIDate.GetCurrentDate();
    local ym = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
    if (this._c41MonthlyBusyMonth != ym) {
      if (this._c41MonthlyBusyMonth >= 0) this._logC41MonthlyBusyLedger();
      this._c41MonthlyBusyMonth = ym;
      this._c41MonthlyBusyLedger = {};
    }
  }
  local mark = OpexOpsMeasureBegin();
  /* C39.6 : date AVANT l'appel mesure, pour le delta jours de la passe entiere. mark.tick sert
   * aussi de tick de depart : pas de second AIController.GetTick(), c'est deja celui capture par
   * OpexOpsMeasureBegin() ci-dessus. */
  local c39DateBefore = C39_PASS_CLOCK_LEDGER ? AIDate.GetCurrentDate() : -1;
  local continuationCategory = null;
  if (this._railExpansion != null && this._railSearch != null) {
    continuationCategory = "rail_expansion+rail_search";
  } else if (this._railSearch != null) {
    continuationCategory = "rail_search";
  } else if (this._railExpansion != null) {
    continuationCategory = "rail_expansion";
  }
  if (V95_SCHED_IDLE_LEDGER) {
    this._schedIdlePreDispatch();
  }
  local ran = this._runNextTask();
  local ops = OpexOpsMeasureEnd(mark);
  if (this._railWorkerSteppedThisTick) {
    if (this._c41RailSliceLastOps >= 0) {
      ops += this._c41RailSliceLastOps;
    } else if (C39_PASS_CLOCK_LEDGER && this._c39PassClockSliceOps >= 0) {
      ops += this._c39PassClockSliceOps;
    }
  }
  if (C41_SLACK_LEDGER || C41_MONTHLY_BUSY_LEDGER) {
    local category = continuationCategory != null ? continuationCategory : this._c41LastTaskName;
    if (category == null) category = "idle";
    local portions = [{ category = category, ops = ops, ran = ran, available = mark.left }];
    if (C41_RAIL_SLICE_LEDGER && this._c41RailSliceLastOps >= 0) {
      local taskOps = ops - this._c41RailSliceLastOps;
      if (taskOps < 0) taskOps = 0;
      /* La difference conserve le total meme si la mesure interne depasse la mesure externe. */
      local continuationOps = ops - taskOps;
      local continuationSlack = continuationOps < mark.left ? continuationOps : mark.left;
      local taskCategory = this._c41LastTaskName != null ? this._c41LastTaskName : "idle";
      /* Le travailleur peut avoir termine la recherche avant la photographie des etats. */
      local sliceCategory = continuationCategory != null ? continuationCategory : "rail_search";
      portions = [
        { category = sliceCategory, ops = continuationOps, ran = false, available = continuationSlack },
        { category = taskCategory, ops = taskOps, ran = ran, available = mark.left - continuationSlack }
      ];
    }
    foreach (portion in portions) {
      if (C41_SLACK_LEDGER) {
        local entry = (portion.category in this._c41SlackLedger) ? this._c41SlackLedger[portion.category]
            : { calls = 0, ran = 0, ops = 0, slackAvailable = 0, slackUsed = 0, slackLeft = 0 };
        entry.calls++;
        if (portion.ran) entry.ran++;
        entry.ops += portion.ops;
        entry.slackAvailable += portion.available;
        entry.slackUsed += portion.ops < portion.available ? portion.ops : portion.available;
        entry.slackLeft += portion.ops < portion.available ? portion.available - portion.ops : 0;
        this._c41SlackLedger.rawset(portion.category, entry);
      }
      if (C41_MONTHLY_BUSY_LEDGER) {
        local entry = (portion.category in this._c41MonthlyBusyLedger) ? this._c41MonthlyBusyLedger[portion.category]
            : { calls = 0, ran = 0, ops = 0 };
        entry.calls++;
        if (portion.ran) entry.ran++;
        entry.ops += portion.ops;
        this._c41MonthlyBusyLedger.rawset(portion.category, entry);
      }
    }
  }
  /* C41.46 : this._c41RailSliceLastOps a ete mesure INDEPENDAMMENT dans _runNextTask, pendant le
   * meme appel que `ops` ci-dessus (OpexOpsMeasureBegin/End ne partagent aucun etat -- imbrication
   * sure, voir budget.nut). Sentinelle -1 = aucune tranche A* cette passe. La difference donne les
   * opcodes de la tache de file jouee dans la MEME passe, jamais mesures separement jusqu'ici. */
  if (C41_RAIL_SLICE_LEDGER && this._c41RailSliceLastOps >= 0) {
    local taskOps = ops - this._c41RailSliceLastOps;
    if (taskOps < 0) taskOps = 0;
    this._recordC41RailSliceLedger(this._c41RailSliceLastOps, taskOps,
                                   this._c41RailSliceLastIterDelta, this._c41RailSliceLastDone);
  }
  /* C39.6 : this._c39PassClockSlice{Days,Ticks,Ops} ont ete mesures INDEPENDAMMENT dans
   * _runNextTask, pendant le meme appel que `ops`/`c39DateBefore` ci-dessus (meme garantie de
   * non-partage d'etat que C41.46). Sentinelle -1 sur _c39PassClockSliceOps = aucune tranche A*
   * cette passe -- la cle "|slice" contre "|noslice" porte cette information, les trois champs
   * slice_* valent alors 0. La cle est this._c41LastTaskName ("idle" si nul), sans categorie de
   * continuation : ici la tranche est deja portee separement par la cle slice/noslice et on veut
   * le nom de la VRAIE tache de file. La boucle
   * principale fait un Sleep(1) APRES cet appel mesure : ce
   * Sleep n'est donc jamais compte dans days/ticks. GetTick compte des tours IA, dont la
   * cadence depend de competitor_speed, pas les 74 ticks de jeu par jour (budget.nut).
   * Le temps en jours est lu par les dates ; voir docs/05_cadence_projects_rail_search.md S4.3. */
  if (C39_PASS_CLOCK_LEDGER) {
    local passDays = AIDate.GetCurrentDate() - c39DateBefore;
    local passTicks = AIController.GetTick() - mark.tick;
    if (this._railWorkerSteppedThisTick) {
      if (this._c39PassClockSliceTicks >= 0) passTicks += this._c39PassClockSliceTicks;
      if (this._c39PassClockSliceDays >= 0) passDays += this._c39PassClockSliceDays;
    }
    local hasSlice = this._c39PassClockSliceOps >= 0;
    local taskName = this._c41LastTaskName != null ? this._c41LastTaskName : "idle";
    local c39Key = taskName + "|" + (hasSlice ? "slice" : "noslice");
    this._recordC39PassClockLedger(c39Key, passDays, passTicks, ops,
        hasSlice ? this._c39PassClockSliceDays : 0,
        hasSlice ? this._c39PassClockSliceTicks : 0,
        hasSlice ? this._c39PassClockSliceOps : 0);
    if (V95_SCHED_IDLE_LEDGER) {
      local taskOps = ops;
      if (hasSlice && this._c41RailSliceLastOps >= 0) {
        taskOps = ops - this._c41RailSliceLastOps;
        if (taskOps < 0) taskOps = 0;
      }
      this._schedIdlePostDispatch(taskName, ran, taskOps, passDays, passTicks);
    }
  }
  /* C41.13 : apres la tache historique, seules les couches encore sales sont admissibles au
   * delestage. Une meme tranche peut etre une opportunite pour plusieurs couches : le total par
   * couche n'est donc volontairement pas un budget global, mais une borne superieure par choix. */
  this._recordC41StaleOpportunity(ops < mark.left ? mark.left - ops : 0);
  this._railWorkerSteppedThisTick = false;
  return ran;
}
/* File CONTINUE : le scan reprend apres la derniere tache choisie, meme si un A* a franchi le
 * changement d'annee. Le calendrier ne decide plus RIEN : quand le suffixe de la table est fini,
 * _taskCycle avance et le scan repart a zero. Chaque tache se reporte par dueCycle, donc aucun
 * item ne peut affamer ceux places apres lui et le dernier rend litteralement la main au premier. */
function OpexAI::_runNextTask()
{
  if (C41_SLACK_LEDGER || C41_MONTHLY_BUSY_LEDGER || C41_OPPORTUNITY_LEDGER || C41_ADMISSION_LEDGER || C39_PASS_CLOCK_LEDGER) this._c41LastTaskName = "idle";
  if (!this._railWorkerSteppedThisTick) {
    /* C41.46 : sentinelle -1 = aucune tranche A* mesuree cette passe. Remise a chaque passage,
     * lue par _runNextTaskWithSlackLedger juste apres le retour de cette fonction. */
    if (C41_RAIL_SLICE_LEDGER) this._c41RailSliceLastOps = -1;
    /* C39.6 : meme patron, scratch INDEPENDANT des champs _c41RailSliceLast* ci-dessus. */
    if (C39_PASS_CLOCK_LEDGER) {
      this._c39PassClockSliceDays = -1;
      this._c39PassClockSliceTicks = -1;
      this._c39PassClockSliceOps = -1;
    }
  }
  if (DECISION_LOG) {
    _currentTaskName = null;
    _currentTaskLogged = false;
  }
  if (C55_PAX_TRACE_PROBE) {
    local now = AIDate.GetCurrentDate();
    local curY = AIDate.GetYear(now);
    local curM = AIDate.GetMonth(now);
    local curD = AIDate.GetDayOfMonth(now);
    if (this._c55PaxLastYear < 0) {
      this._c55PaxLastYear = curY;
    } else if (curY > this._c55PaxLastYear) {
      this._logC55PaxTraceLedger(this._c55PaxLastYear);
      this._c55PaxLastYear = curY;
      this._c55PaxLastFlushedYear = -1;
    } else if (curM == 12 && curD >= 28 && this._c55PaxLastFlushedYear != curY) {
      this._c55PaxLastFlushedYear = curY;
      this._logC55PaxTraceLedger(curY);
    }
  }
  if (C63_INVEST_PROBE && C63_INVEST_LEDGER != null) {
    OpexC63EnsureYear(AIDate.GetYear(AIDate.GetCurrentDate()));
  }
  if (this._taskQueue == null || this._taskQueue.len() == 0) return false;
  /* Sonder d'abord la transaction, puis CONTINUER la file dans le meme passage. Retourner ici
   * affamait de nouveau le scheduler pendant tout le trajet vers le depot (jusqu'a un an mesure),
   * alors que ce trajet ne consomme aucun opcode de l'IA. */
  if (C56_TASK_TRACE) this._v89TrackSearchDays(AIDate.GetCurrentDate());
  if (this._railExpansion != null && !this._railWorkerSteppedThisTick) this._continueRailExpansion();
  if (this._railLoopState != null) OpexRailLoopStep(this);
  /* A4 : avancer l'A* d'une tranche PUIS continuer la file, comme _railExpansion. Retourner
   * ici sans encherner les autres taches reconstituerait le gel (rien d'autre ne tourne tant
   * que la recherche n'a pas fini).
   * Si un travailleur a deja avance la recherche, _railWorkerSteppedThisTick evite de
   * repeter cette tranche. Le debit V89 ajoute ensuite des tranches selon les opcodes
   * disponibles, sans ancien reglage d'activation. */
  if (this._railSearch != null && !this._railWorkerSteppedThisTick
      && !((MODE_AIR && MODE_RAIL) && this._c121RailPrepHold)) {
    this._advanceRailSearchSliceWithLedgers();
    this._advanceRailSearchThroughput();
  }
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  local task = null;
  local taskIndex = -1;
  /* Scan suffixe puis file entiere au cycle suivant. */
  for (local index = this._taskCursor; index < this._taskQueue.len(); index++) {
    local candidate = this._taskQueue[index];
    if (candidate.enabled && candidate.dueCycle <= this._taskCycle) {
      task = candidate;
      taskIndex = index;
      break;
    }
  }
  if (task == null) {
    this._taskCycle++;
    this._taskCursor = 0;
    for (local index = 0; index < this._taskQueue.len(); index++) {
      local candidate = this._taskQueue[index];
      if (candidate.enabled && candidate.dueCycle <= this._taskCycle) {
        task = candidate;
        taskIndex = index;
        break;
      }
    }
  }
  if (task == null) return false;
  this._taskCursor = (taskIndex + 1) % this._taskQueue.len();
  if (task.name in this._failedTasks) {
    task.enabled = false;
    return false;
  }
  if (C41_SLACK_LEDGER || C41_MONTHLY_BUSY_LEDGER || C41_OPPORTUNITY_LEDGER || C41_ADMISSION_LEDGER || C39_PASS_CLOCK_LEDGER) this._c41LastTaskName = task.name;

  /* Defaut : exactement une execution par tour continu. Une tache inutile peut choisir plus loin. */
  task.dueCycle = this._taskCycle + 1;
  if (DECISION_LOG) {
    _currentTaskName = task.name;
    _currentTaskLogged = false;
  }
  if (C56_TASK_TRACE) OpexC56TaskLog("TASK_ENTER", task.name, this._taskCycle);
  if (C50_CHRONOLOGY_PROBE) this._checkC50MonthlyTreasury(year);

  return this._dispatchTaskGuarded(task, year, OpexDispatchSelectedTask);
}

function OpexDispatchSelectedTask(task, year)
{
  local spTask = null;
  local ranTask = false;
  if (task.name == "catalog") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.catalog") : null;
    ranTask = this._dispatchCatalog(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "air_cat_scan" || task.name == "air_cat_publish" || task.name == "air_cat_apply") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.catalog") : null;
    ranTask = this._dispatchAirCatalogPhase(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "c41_water") return false;
  if (this._projects == null) {
    /* `_taskCycle` (et non `+ 1`) laissait la tache due au cycle COURANT. Or le cycle n'avance que
     * lorsque le balayage depuis _taskCursor ne trouve plus rien de du : une tache qui reste
     * eternellement due empeche donc `_taskCycle` d'avancer, et `catalog` -- differe a
     * `_taskCycle + 1` -- ne tourne plus JAMAIS. L'IA tournerait alors a vide pour le reste de la
     * partie avec `_projects` null a jamais. Inatteignable aujourd'hui puisque OpexBuildProjects
     * ne rend jamais null, mais un seul `return` ajoute la-bas gelait l'IA (docs/taches.md
     * S0 sexies). */
    task.dueCycle = this._taskCycle + 1;
    if (C56_TASK_TRACE) OpexC56TaskLog("TASK_EXIT", task.name, this._taskCycle);
    return false;
  }
  if (task.name == "c41_rail_signals") return this._dispatchC41RailSignals(task, year);
  if (task.name == "c41_rail_junction") return this._dispatchC41RailJunction(task, year);
  if (task.name == "report") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.report") : null;
    ranTask = this._dispatchReport(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "scrap") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.scrap") : null;
    ranTask = this._dispatchScrap(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "air") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.air") : null;
    ranTask = this._dispatchAir(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "air_fleet") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.air_fleet") : null;
    ranTask = this._dispatchAirFleet(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "projects") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.projects") : null;
    ranTask = this._dispatchProjects(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "expand") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.expand") : null;
    ranTask = this._dispatchExpand(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "refleet") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.refleet") : null;
    ranTask = this._dispatchRefleet(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }

  if (task.name == "repay") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.repay") : null;
    ranTask = this._dispatchRepay(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "v249_statue") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v249_statue") : null;
    ranTask = this._dispatchV249Statue(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "v252_air_engine_refresh") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v252_air_engine_refresh") : null;
    ranTask = this._dispatchV252AirEngineRefresh(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "v250_rights") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v250_rights") : null;
    ranTask = this._dispatchV250Rights(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "pub_campaign") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.pub_campaign") : null;
    ranTask = this._dispatchPubCampaign(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  AILog.Error("Unknown scheduler task name: " + task.name);
  task.enabled = false;
  if (C56_TASK_TRACE) OpexC56TaskLog("TASK_EXIT", task.name, this._taskCycle);
  return false;
}

function OpexAI::_dispatchTaskTracked(task, year, dispatch)
{
  /* A live frame keeps the token alive even during a suspended game command.
   * A normal return clears the marker. Only unwinding leaves an expired token. */
  local frame = {};
  this._guardActiveTask = {name = task.name, frame = frame.weakref()};
  local result = dispatch(task, year);
  this._guardActiveTask = null;
  return result;
}

function OpexAI::_dispatchTaskGuarded(task, year, dispatch)
{
  local failures = this._failedTasks;
  local name = task.name;
  local failed = true;
  try {
    return this._dispatchTaskTracked(task, year, dispatch);
  } catch (error) {
    failures[name] <- failed;
    this._guardActiveTask = null;
    return this._handleTaskError(task, error);
  }
}

function OpexAI::_handleTaskError(task, error)
{
  if (task.name == "catalog") {
    /* All other ordinary tasks wait for its first portfolio. Retry at the
     * next queue cycle, even if the interrupted catalog had moved its cursor. */
    delete this._failedTasks.catalog;
    AILog.Error("Scheduler will retry catalog: " + error);
  } else {
    task.enabled = false;
    AILog.Error("Scheduler disabled task " + task.name + ": " + error);
  }
  this._budget.discardOpenMeasurement();
  if (task.name == "catalog" || task.name == "air_cat_scan"
      || task.name == "air_cat_publish" || task.name == "air_cat_apply") {
    local catalog = this._taskQueue[0];
    OpexScheduleCatalogRetry(this);
    V147_IN_PHASE = false;
    if ("c78AirRebuild" in catalog) delete catalog.c78AirRebuild;
    OpexV147ArmPhases(this);
  }
  return false;
}

/* C80 tranche 1 : avance d'une tranche A* avec les ledgers C41.46 et C39.6.
 * Partage entre le travailleur "rail_search" (orchestrateur) et le chemin legacy. */
function OpexAI::_advanceRailSearchSliceWithLedgers()
{

  if (this._railSearch == null) return;
  /* ON seulement: un upgrade calcule ne depense pas avant la passe projects
   * si une nouvelle ligne rail reste financable dans le portefeuille courant.
   * Celle-ci annulera proprement l'upgrade APRES ses gardes habituelles. */
  local spanSlice = null;
  /* C41.46 : n'encadrer que les passes qui font REELLEMENT avancer l'A* -- phase == "search".
   * phase == "build" retourne immediatement pour kind == "primary" (le cout reel est ailleurs,
   * dans _consumeRailSearch via la tache "projects") ou execute _consumeRailUpgrade() pour
   * kind == "upgrade", qui n'est pas une tranche de recherche. Aucun des deux n'est comptabilise
   * dans ce ledger : le confondre fausserait "iterations cumulees" et "tranches non terminees". */
  if ((C41_RAIL_SLICE_LEDGER || C39_PASS_CLOCK_LEDGER) && this._railSearch.phase == "search") {
    local sliceState = this._railSearch;
    local spentBefore = sliceState.spent;
    /* C39.6 : date/tick AVANT l'appel, pour le delta de la SEULE tranche. sliceMark.tick sert
     * de tick de depart -- pas de second AIController.GetTick(). */
    local c39SliceDateBefore = C39_PASS_CLOCK_LEDGER ? AIDate.GetCurrentDate() : -1;
    local sliceMark = OpexOpsMeasureBegin();
    spanSlice = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    this._continueRailSearch();
    /* C39.6 reutilise ce MEME sliceOps que C41.46 -- pas de second begin()/end() pour la meme
     * tranche, les deux sondes partagent la seule mesure d'opcodes necessaire. */
    local sliceOps = OpexOpsMeasureEnd(sliceMark);
    /* Marge +500 et plancher 1500 historiques, egalement dans le chemin sans ledger.
     * La revue du 07/12 (rapport 02, P3-5) ne cite pas de calibration de leur distribution. */
    if (sliceOps > 0) {
      local nextEst = sliceOps + 500;
      if (nextEst < 1500) nextEst = 1500;
      this._v89EstimatedSliceOps = nextEst;
    }
    if (C41_RAIL_SLICE_LEDGER) {
      this._c41RailSliceLastOps = sliceOps;
      this._c41RailSliceLastIterDelta = sliceState.spent - spentBefore;
      /* sliceState reste la MEME table (mutee en place par _continueRailSearch) : phase !=
       * "search" signifie que cette tranche a atteint slice.done et fait basculer la recherche
       * en "build". */
      this._c41RailSliceLastDone = (sliceState.phase != "search");
    }
    if (C39_PASS_CLOCK_LEDGER) {
      this._c39PassClockSliceDays = AIDate.GetCurrentDate() - c39SliceDateBefore;
      this._c39PassClockSliceTicks = AIController.GetTick() - sliceMark.tick;
      this._c39PassClockSliceOps = sliceOps;
    }
  } else {
    local sliceMark = (this._railSearch.phase == "search")
        ? OpexOpsMeasureBegin() : null;
    if (this._railSearch.phase == "search") spanSlice = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    this._continueRailSearch();
    if (sliceMark != null) {
      local sliceOps = OpexOpsMeasureEnd(sliceMark);
      if (sliceOps > 0) {
        local nextEst = sliceOps + 500;
        if (nextEst < 1500) nextEst = 1500;
        this._v89EstimatedSliceOps = nextEst;
      }
    }
  }
  if (spanSlice != null) OpexSpanAgg("astar.slice", spanSlice);
  if (PROBE_SPAN_TRACE && this._railSearch != null && this._railSearch.phase == "build") {
    OpexSpanEvent("astar_ready", "kind=" + this._railSearch.kind);
  }

}

/* V89 : suivi passif des jours de jeu passes avec une recherche en phase "search". */
function OpexAI::_v89TrackSearchDays(now)
{
  if (this._v89LastDay < 0) {
    this._v89LastDay = now;
    return;
  }
  if (now > this._v89LastDay) {
    local deltaDays = now - this._v89LastDay;
    if (this._railSearch != null && this._railSearch.phase == "search") {
      this._v89SearchDaysThisYear += deltaDays;
    }
    this._v89LastDay = now;
  }
}

/* V89 : journalise le bilan annuel A* rail sous probes bit 20 ou groupe 128 (C56_TASK_TRACE). */
function OpexAI::_logC89AnnualRail(year)
{
  if (!C56_TASK_TRACE) return;
  local activeSearch = (this._railSearch != null && this._railSearch.phase == "search") ? 1 : 0;
  OpexC56TaskLog("RAIL_ANNUAL", "rail", this._taskCycle,
                 "year=" + year + " year_iters=" + this._v89YearIters
                 + " year_slices=" + this._v89YearSlices
                 + " search_days=" + this._v89SearchDaysThisYear
                 + " active_search=" + activeSearch + " est_slice_ops=" + this._v89EstimatedSliceOps);
  this._v89YearIters = 0;
  this._v89YearSlices = 0;
  this._v89SearchDaysThisYear = 0;
}

/* V89 : debit de recherche A* rail opportuniste.
 * Avance des tranches supplementaires tant que GetOpsTillSuspend() depasse le cout estime
 * d'une tranche. Les echeances sont celles du constructeur courant, sans ancien
 * interrupteur RAIL_MICRO_DEADLINE. */
function OpexAI::_advanceRailSearchThroughput(maxSlices = -1)
{
  if (this._railSearch == null || this._railSearch.phase != "search") return 0;
  /* Hold pose seulement par la preparation C121 quand l'AIR est financable.
   * Sans recherche en cours, la ligne precedente a deja rendu la main. */
  if ((MODE_AIR && MODE_RAIL) && this._c121RailPrepHold) return 0;
  local spThru = PROBE_SPAN_TRACE ? OpexSpanBegin("astar.throughput") : null;

  local slicesRan = 0;
  local minThreshold = (this._v89EstimatedSliceOps > 1500) ? this._v89EstimatedSliceOps : 1500;
  while (this._railSearch != null && this._railSearch.phase == "search"
         && AIController.GetOpsTillSuspend() >= minThreshold) {
    if (maxSlices > 0 && slicesRan >= maxSlices) break;
    this._advanceRailSearchSliceWithLedgers();
    slicesRan++;
    minThreshold = (this._v89EstimatedSliceOps > 1500) ? this._v89EstimatedSliceOps : 1500;
  }
  if (spThru != null) OpexSpanEnd(spThru);
  return slicesRan;
}

/* IDLE-1 : tranche de travail de fond exploitant le reliquat de tick (slack)
 * avant AIController.Sleep(1) avec garde stricte de reserve IDLE1_SLACK_RESERVE.
 * La marge supplementaire de 500 est historique, sans cout minimal mesure cite par
 * la revue du 07/12 (rapport 02, P3-5). */
function OpexAI::_idle1SlackStep()
{
  if (AIController.GetOpsTillSuspend() < IDLE1_SLACK_RESERVE + 500) return;
  if (this._catalog == null || !("towns" in this._catalog) || this._catalog.towns == null
      || this._catalog.towns.len() == 0) return;
  if (IDLE1_TOWN_CURSOR >= this._catalog.towns.len()) {
    IDLE1_TOWN_CURSOR = 0;
  }
  local t = this._catalog.towns[IDLE1_TOWN_CURSOR];
  IDLE1_TOWN_CURSOR++;
  if (t != null && ("id" in t) && AITown.IsValidTown(t.id)) {
    t.pop = AITown.GetPopulation(t.id);
  }
}
