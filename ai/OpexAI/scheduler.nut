// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
/* enveloppe strictement observatoire. Si la tranche A* est mesuree dans le registre rail,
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
  if (ESTIMATOR_SCORES_PROBE) OpexEstProbeMonthlyTick();
  if (RIVALS_OBSERVER_PROBE) OpexRivalsObserveQuarter();
  if (DECISION_LOG) OpexOrphanSurveyPass(this._lines);
  this._refillRailFromAirHubs();
  if (BRIDGE_RENEW_MODE > 0) this._bridgeRenewScanTypes();
  if ((!LEDGER_SLACK_ENABLED && !LEDGER_MONTHLY_BUSY_ENABLED && !LEDGER_OPPORTUNITY_ENABLED && !LEDGER_ADMISSION_ENABLED
       && !LEDGER_RAIL_SLICE_ENABLED && !LEDGER_PASS_CLOCK_ENABLED)
      || this._taskSlackLedger == null) {
    local res = this._runNextTask();
    this._railWorkerSteppedThisTick = false;
    return res;
  }
  if (LEDGER_MONTHLY_BUSY_ENABLED) {
    local date = AIDate.GetCurrentDate();
    local ym = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
    if (this._taskLoadMonth != ym) {
      if (this._taskLoadMonth >= 0) this._logMonthlyBusyLedger();
      this._taskLoadMonth = ym;
      this._monthlyTaskLoadLedger = {};
    }
  }
  local mark = OpexOpsMeasureBegin();
  /* date AVANT l'appel mesure, pour le delta jours de la passe entiere. mark.tick sert
   * aussi de tick de depart : pas de second AIController.GetTick(), c'est deja celui capture par
   * OpexOpsMeasureBegin() ci-dessus. */
  local passStartDate = LEDGER_PASS_CLOCK_ENABLED ? AIDate.GetCurrentDate() : -1;
  local continuationCategory = null;
  if (this._railExpansion != null && this._railSearch != null) {
    continuationCategory = "rail_expansion+rail_search";
  } else if (this._railSearch != null) {
    continuationCategory = "rail_search";
  } else if (this._railExpansion != null) {
    continuationCategory = "rail_expansion";
  }
  if (LEDGER_SCHED_IDLE_ENABLED) {
    this._schedIdlePreDispatch();
  }
  local ran = this._runNextTask();
  local ops = OpexOpsMeasureEnd(mark);
  if (this._railWorkerSteppedThisTick) {
    if (this._lastRailSliceOps >= 0) {
      ops += this._lastRailSliceOps;
    } else if (LEDGER_PASS_CLOCK_ENABLED && this._passRailSliceOps >= 0) {
      ops += this._passRailSliceOps;
    }
  }
  if (LEDGER_SLACK_ENABLED || LEDGER_MONTHLY_BUSY_ENABLED) {
    local category = continuationCategory != null ? continuationCategory : this._lastDispatchedTaskName;
    if (category == null) category = "idle";
    local portions = [{ category = category, ops = ops, ran = ran, available = mark.left }];
    if (LEDGER_RAIL_SLICE_ENABLED && this._lastRailSliceOps >= 0) {
      local taskOps = ops - this._lastRailSliceOps;
      if (taskOps < 0) taskOps = 0;
      /* La difference conserve le total meme si la mesure interne depasse la mesure externe. */
      local continuationOps = ops - taskOps;
      local continuationSlack = continuationOps < mark.left ? continuationOps : mark.left;
      local taskCategory = this._lastDispatchedTaskName != null ? this._lastDispatchedTaskName : "idle";
      /* Le travailleur peut avoir termine la recherche avant la photographie des etats. */
      local sliceCategory = continuationCategory != null ? continuationCategory : "rail_search";
      portions = [
        { category = sliceCategory, ops = continuationOps, ran = false, available = continuationSlack },
        { category = taskCategory, ops = taskOps, ran = ran, available = mark.left - continuationSlack }
      ];
    }
    foreach (portion in portions) {
      if (LEDGER_SLACK_ENABLED) {
        local entry = (portion.category in this._taskSlackLedger) ? this._taskSlackLedger[portion.category]
            : { calls = 0, ran = 0, ops = 0, slackAvailable = 0, slackUsed = 0, slackLeft = 0 };
        entry.calls++;
        if (portion.ran) entry.ran++;
        entry.ops += portion.ops;
        entry.slackAvailable += portion.available;
        entry.slackUsed += portion.ops < portion.available ? portion.ops : portion.available;
        entry.slackLeft += portion.ops < portion.available ? portion.available - portion.ops : 0;
        this._taskSlackLedger.rawset(portion.category, entry);
      }
      if (LEDGER_MONTHLY_BUSY_ENABLED) {
        local entry = (portion.category in this._monthlyTaskLoadLedger) ? this._monthlyTaskLoadLedger[portion.category]
            : { calls = 0, ran = 0, ops = 0 };
        entry.calls++;
        if (portion.ran) entry.ran++;
        entry.ops += portion.ops;
        this._monthlyTaskLoadLedger.rawset(portion.category, entry);
      }
    }
  }
  /* this._lastRailSliceOps a ete mesure INDEPENDAMMENT dans _runNextTask, pendant le
   * meme appel que `ops` ci-dessus (OpexOpsMeasureBegin/End ne partagent aucun etat -- imbrication
   * sure, voir budget.nut). Sentinelle -1 = aucune tranche A* cette passe. La difference donne les
   * opcodes de la tache de file jouee dans la MEME passe, jamais mesures separement jusqu'ici. */
  if (LEDGER_RAIL_SLICE_ENABLED && this._lastRailSliceOps >= 0) {
    local taskOps = ops - this._lastRailSliceOps;
    if (taskOps < 0) taskOps = 0;
    this._recordRailSliceOpsLedger(this._lastRailSliceOps, taskOps,
                                   this._lastRailSliceIterations, this._lastRailSliceFinished);
  }
  /* this._passRailSlice{Days,Ticks,Ops} ont ete mesures INDEPENDAMMENT dans
   * _runNextTask, pendant le meme appel que `ops`/`passStartDate` ci-dessus (meme garantie de
   * non-partage d'etat que le registre rail). Sentinelle -1 sur _passRailSliceOps = aucune tranche A*
   * cette passe -- la cle "|slice" contre "|noslice" porte cette information, les trois champs
   * slice_* valent alors 0. La cle est this._lastDispatchedTaskName ("idle" si nul), sans categorie de
   * continuation : ici la tranche est deja portee separement par la cle slice/noslice et on veut
   * le nom de la VRAIE tache de file. La boucle
   * principale fait un Sleep(1) APRES cet appel mesure : ce
   * Sleep n'est donc jamais compte dans days/ticks. GetTick compte des tours IA, dont la
   * cadence depend de competitor_speed, pas les 74 ticks de jeu par jour (budget.nut).
   * Le temps en jours est lu par les dates pour inclure les suspensions. */
  if (LEDGER_PASS_CLOCK_ENABLED) {
    local passDays = AIDate.GetCurrentDate() - passStartDate;
    local passTicks = AIController.GetTick() - mark.tick;
    if (this._railWorkerSteppedThisTick) {
      if (this._passRailSliceTicks >= 0) passTicks += this._passRailSliceTicks;
      if (this._passRailSliceDays >= 0) passDays += this._passRailSliceDays;
    }
    local hasSlice = this._passRailSliceOps >= 0;
    local taskName = this._lastDispatchedTaskName != null ? this._lastDispatchedTaskName : "idle";
    local passDurationKey = taskName + "|" + (hasSlice ? "slice" : "noslice");
    this._recordPassClockLedger(passDurationKey, passDays, passTicks, ops,
        hasSlice ? this._passRailSliceDays : 0,
        hasSlice ? this._passRailSliceTicks : 0,
        hasSlice ? this._passRailSliceOps : 0);
    if (LEDGER_SCHED_IDLE_ENABLED) {
      local taskOps = ops;
      if (hasSlice && this._lastRailSliceOps >= 0) {
        taskOps = ops - this._lastRailSliceOps;
        if (taskOps < 0) taskOps = 0;
      }
      this._schedIdlePostDispatch(taskName, ran, taskOps, passDays, passTicks);
    }
  }
  /* apres la tache historique, seules les couches encore sales sont admissibles au
   * delestage. Une meme tranche peut etre une opportunite pour plusieurs couches : le total par
   * couche n'est donc volontairement pas un budget global, mais une borne superieure par choix. */
  this._recordStaleLayerOpportunity(ops < mark.left ? mark.left - ops : 0);
  this._railWorkerSteppedThisTick = false;
  return ran;
}
/* File CONTINUE : le scan reprend apres la derniere tache choisie, meme si un A* a franchi le
 * changement d'annee. Le calendrier ne decide plus RIEN : quand le suffixe de la table est fini,
 * _taskCycle avance et le scan repart a zero. Chaque tache se reporte par dueCycle, donc aucun
 * item ne peut affamer ceux places apres lui et le dernier rend litteralement la main au premier. */
function OpexAI::_runNextTask()
{
  if (LEDGER_SLACK_ENABLED || LEDGER_MONTHLY_BUSY_ENABLED || LEDGER_OPPORTUNITY_ENABLED || LEDGER_ADMISSION_ENABLED || LEDGER_PASS_CLOCK_ENABLED) this._lastDispatchedTaskName = "idle";
  if (!this._railWorkerSteppedThisTick) {
    /* sentinelle -1 = aucune tranche A* mesuree cette passe. Remise a chaque passage,
     * lue par _runNextTaskWithSlackLedger juste apres le retour de cette fonction. */
    if (LEDGER_RAIL_SLICE_ENABLED) this._lastRailSliceOps = -1;
    /* meme patron, scratch INDEPENDANT des champs _lastRailSlice* ci-dessus. */
    if (LEDGER_PASS_CLOCK_ENABLED) {
      this._passRailSliceDays = -1;
      this._passRailSliceTicks = -1;
      this._passRailSliceOps = -1;
    }
  }
  if (DECISION_LOG) {
    _currentTaskName = null;
    _currentTaskLogged = false;
  }
  if (PROBE_ROAD_PAX_TRACE) {
    local now = AIDate.GetCurrentDate();
    local curY = AIDate.GetYear(now);
    local curM = AIDate.GetMonth(now);
    local curD = AIDate.GetDayOfMonth(now);
    if (this._lastPassengerTraceYear < 0) {
      this._lastPassengerTraceYear = curY;
    } else if (curY > this._lastPassengerTraceYear) {
      this._logRoadPaxTraceLedger(this._lastPassengerTraceYear);
      this._lastPassengerTraceYear = curY;
      this._lastPassengerTraceFlushYear = -1;
    } else if (curM == 12 && curD >= 28 && this._lastPassengerTraceFlushYear != curY) {
      this._lastPassengerTraceFlushYear = curY;
      this._logRoadPaxTraceLedger(curY);
    }
  }
  if (PROBE_INVEST_LEDGER_ENABLED && INVEST_OPPORTUNITY_LEDGER != null) {
    OpexInvestLedgerEnsureYear(AIDate.GetYear(AIDate.GetCurrentDate()));
  }
  if (this._taskQueue == null || this._taskQueue.len() == 0) return false;
  /* Sonder d'abord la transaction, puis CONTINUER la file dans le meme passage. Retourner ici
   * affamait de nouveau le scheduler pendant tout le trajet vers le depot (jusqu'a un an mesure),
   * alors que ce trajet ne consomme aucun opcode de l'IA. */
  if (PROBE_TASK_DISPATCH_TRACE) this._trackRailSearchDays(AIDate.GetCurrentDate());
  if (this._railExpansion != null && !this._railWorkerSteppedThisTick) this._continueRailExpansion();
  if (this._railLoopState != null) OpexRailLoopStep(this);
  /* avancer l'A* d'une tranche PUIS continuer la file, comme _railExpansion. Retourner
   * ici sans encherner les autres taches reconstituerait le gel (rien d'autre ne tourne tant
   * que la recherche n'a pas fini).
   * Si un travailleur a deja avance la recherche, _railWorkerSteppedThisTick evite de
   * repeter cette tranche. Le debit opportuniste ajoute ensuite des tranches selon les opcodes
   * disponibles, sans ancien reglage d'activation. */
  if (this._railSearch != null && !this._railWorkerSteppedThisTick
      && !((MODE_AIR && MODE_RAIL) && this._railPrepOnHold)) {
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
  if (LEDGER_SLACK_ENABLED || LEDGER_MONTHLY_BUSY_ENABLED || LEDGER_OPPORTUNITY_ENABLED || LEDGER_ADMISSION_ENABLED || LEDGER_PASS_CLOCK_ENABLED) this._lastDispatchedTaskName = OpexTaskExternalName(task);

  /* Defaut : exactement une execution par tour continu. Une tache inutile peut choisir plus loin. */
  task.dueCycle = this._taskCycle + 1;
  if (DECISION_LOG) {
    _currentTaskName = OpexTaskExternalName(task);
    _currentTaskLogged = false;
  }
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("TASK_ENTER", OpexTaskExternalName(task), this._taskCycle);
  if (PROBE_CHRONOLOGY_ENABLED) this._checkMonthlyTreasuryProbe(year);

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
  if (task.name == "reserved_water") return false;
  if (this._projects == null) {
    /* `_taskCycle` (et non `+ 1`) laissait la tache due au cycle COURANT. Or le cycle n'avance que
     * lorsque le balayage depuis _taskCursor ne trouve plus rien de du : une tache qui reste
     * eternellement due empeche donc `_taskCycle` d'avancer, et `catalog` -- differe a
     * `_taskCycle + 1` -- ne tourne plus JAMAIS. L'IA tournerait alors a vide pour le reste de la
     * partie avec `_projects` null a jamais. Inatteignable aujourd'hui puisque OpexBuildProjects
     * ne rend jamais null, mais un seul `return` ajoute la-bas suffirait a bloquer
     * la progression de la file. */
    task.dueCycle = this._taskCycle + 1;
    if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("TASK_EXIT", OpexTaskExternalName(task), this._taskCycle);
    return false;
  }
  if (task.name == "repair_rail_signals") return this._dispatchLostRailSignalRepair(task, year);
  if (task.name == "repair_rail_junction") return this._dispatchLostRailJunctionHeal(task, year);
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
  if (task.name == "town_statue") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v249_statue") : null;
    ranTask = this._dispatchTownStatue(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "renew_aircraft") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v252_air_engine_refresh") : null;
    ranTask = this._dispatchAirFleetRenew(task, year);
    if (spTask != null) OpexSpanEnd(spTask);
    return ranTask;
  }
  if (task.name == "buy_exclusive_rights") {
    spTask = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v250_rights") : null;
    ranTask = this._dispatchExclusiveRights(task, year);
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
  if (PROBE_TASK_DISPATCH_TRACE) OpexLogTaskDispatchTrace("TASK_EXIT", task.name, this._taskCycle);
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
    IN_CATALOG_PHASE_DISPATCH = false;
    if ("c78AirRebuild" in catalog) delete catalog.c78AirRebuild;
    OpexAirPhaseArm(this);
  }
  return false;
}

/* avance d'une tranche A* avec les ledgers de la recherche et de la passe.
 * Partage entre le travailleur "rail_search" (orchestrateur) et le chemin legacy. */
function OpexAI::_advanceRailSearchSliceWithLedgers()
{

  if (this._railSearch == null) return;
  /* ON seulement: un upgrade calcule ne depense pas avant la passe projects
   * si une nouvelle ligne rail reste financable dans le portefeuille courant.
   * Celle-ci annulera proprement l'upgrade APRES ses gardes habituelles. */
  local spanSlice = null;
  /* n'encadrer que les passes qui font REELLEMENT avancer l'A* -- phase == "search".
   * phase == "build" retourne immediatement pour kind == "primary" (le cout reel est ailleurs,
   * dans _consumeRailSearch via la tache "projects") ou execute _consumeRailUpgrade() pour
   * kind == "upgrade", qui n'est pas une tranche de recherche. Aucun des deux n'est comptabilise
   * dans ce ledger : le confondre fausserait "iterations cumulees" et "tranches non terminees". */
  if ((LEDGER_RAIL_SLICE_ENABLED || LEDGER_PASS_CLOCK_ENABLED) && this._railSearch.phase == "search") {
    local sliceState = this._railSearch;
    local spentBefore = sliceState.spent;
    /* date/tick AVANT l'appel, pour le delta de la SEULE tranche. sliceMark.tick sert
     * de tick de depart -- pas de second AIController.GetTick(). */
    local railSliceStartDate = LEDGER_PASS_CLOCK_ENABLED ? AIDate.GetCurrentDate() : -1;
    local sliceMark = OpexOpsMeasureBegin();
    spanSlice = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    this._continueRailSearch();
    /* Le bilan de passe reutilise ce MEME sliceOps que le registre rail -- pas de second begin()/end() pour la meme
     * tranche, les deux sondes partagent la seule mesure d'opcodes necessaire. */
    local sliceOps = OpexOpsMeasureEnd(sliceMark);
    /* Marge +500 et plancher 1500 historiques, egalement dans le chemin sans ledger.
     * Leur distribution reste a mesurer. */
    if (sliceOps > 0) {
      local nextEst = sliceOps + 500;
      if (nextEst < 1500) nextEst = 1500;
      this._estimatedRailSliceOps = nextEst;
    }
    if (LEDGER_RAIL_SLICE_ENABLED) {
      this._lastRailSliceOps = sliceOps;
      this._lastRailSliceIterations = sliceState.spent - spentBefore;
      /* sliceState reste la MEME table (mutee en place par _continueRailSearch) : phase !=
       * "search" signifie que cette tranche a atteint slice.done et fait basculer la recherche
       * en "build". */
      this._lastRailSliceFinished = (sliceState.phase != "search");
    }
    if (LEDGER_PASS_CLOCK_ENABLED) {
      this._passRailSliceDays = AIDate.GetCurrentDate() - railSliceStartDate;
      this._passRailSliceTicks = AIController.GetTick() - sliceMark.tick;
      this._passRailSliceOps = sliceOps;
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
        this._estimatedRailSliceOps = nextEst;
      }
    }
  }
  if (spanSlice != null) OpexSpanAgg("astar.slice", spanSlice);
  if (PROBE_SPAN_TRACE && this._railSearch != null && this._railSearch.phase == "build") {
    OpexSpanEvent("astar_ready", "kind=" + this._railSearch.kind);
  }

}

/* suivi passif des jours de jeu passes avec une recherche en phase "search". */
function OpexAI::_trackRailSearchDays(now)
{
  if (this._lastSearchSampleDate < 0) {
    this._lastSearchSampleDate = now;
    return;
  }
  if (now > this._lastSearchSampleDate) {
    local deltaDays = now - this._lastSearchSampleDate;
    if (this._railSearch != null && this._railSearch.phase == "search") {
      this._railSearchDaysThisYear += deltaDays;
    }
    this._lastSearchSampleDate = now;
  }
}

/* journalise le bilan annuel A* rail sous probes bit 20 ou groupe 128 (PROBE_TASK_DISPATCH_TRACE). */
function OpexAI::_logAnnualRailSearchOps(year)
{
  if (!PROBE_TASK_DISPATCH_TRACE) return;
  local activeSearch = (this._railSearch != null && this._railSearch.phase == "search") ? 1 : 0;
  OpexLogTaskDispatchTrace("RAIL_ANNUAL", "rail", this._taskCycle,
                 "year=" + year + " year_iters=" + this._railIterationsThisYear
                 + " year_slices=" + this._railSlicesThisYear
                 + " search_days=" + this._railSearchDaysThisYear
                 + " active_search=" + activeSearch + " est_slice_ops=" + this._estimatedRailSliceOps);
  this._railIterationsThisYear = 0;
  this._railSlicesThisYear = 0;
  this._railSearchDaysThisYear = 0;
}

/* debit de recherche A* rail opportuniste.
 * Avance des tranches supplementaires tant que GetOpsTillSuspend() depasse le cout estime
 * d'une tranche. Les echeances sont celles du constructeur courant, sans ancien
 * interrupteur RAIL_MICRO_DEADLINE. */
function OpexAI::_advanceRailSearchThroughput(maxSlices = -1)
{
  if (this._railSearch == null || this._railSearch.phase != "search") return 0;
  /* Hold pose seulement par la preparation rail de premiere annee quand l'AIR est financable.
   * Sans recherche en cours, la ligne precedente a deja rendu la main. */
  if ((MODE_AIR && MODE_RAIL) && this._railPrepOnHold) return 0;
  local spThru = PROBE_SPAN_TRACE ? OpexSpanBegin("astar.throughput") : null;

  local slicesRan = 0;
  local minThreshold = (this._estimatedRailSliceOps > 1500) ? this._estimatedRailSliceOps : 1500;
  while (this._railSearch != null && this._railSearch.phase == "search"
         && AIController.GetOpsTillSuspend() >= minThreshold) {
    if (maxSlices > 0 && slicesRan >= maxSlices) break;
    this._advanceRailSearchSliceWithLedgers();
    slicesRan++;
    minThreshold = (this._estimatedRailSliceOps > 1500) ? this._estimatedRailSliceOps : 1500;
  }
  if (spThru != null) OpexSpanEnd(spThru);
  return slicesRan;
}

/* tranche de travail de fond exploitant le reliquat de tick (slack)
 * avant AIController.Sleep(1) avec garde stricte de reserve IDLE1_SLACK_RESERVE.
 * La marge supplementaire de 500 est historique, sans mesure du cout minimal
 * de mise a jour. */
const IDLE_TOWN_MARGIN = 500;
function OpexAI::_refreshTownPopulationDuringSlack()
{
  OpexCityFeederObserve(this._lines, this._catalog, this);
  this._refreshIdleTown();
  OpexCityFeederScanAdvance(this);
}

function OpexAI::_refreshIdleTown()
{
  if (AIController.GetOpsTillSuspend() < IDLE_SLACK_OPCODE_RESERVE + IDLE_TOWN_MARGIN) return;
  if (this._catalog == null || !("towns" in this._catalog) || this._catalog.towns == null
      || this._catalog.towns.len() == 0) return;
  if (IDLE_TOWN_SCAN_CURSOR >= this._catalog.towns.len()) {
    IDLE_TOWN_SCAN_CURSOR = 0;
  }
  local t = this._catalog.towns[IDLE_TOWN_SCAN_CURSOR];
  IDLE_TOWN_SCAN_CURSOR++;
  if (t != null && ("id" in t) && AITown.IsValidTown(t.id)) {
    t.pop = AITown.GetPopulation(t.id);
  }
}

// Les sauvegardes et les outils de mesure partagent les cles historiques.
function OpexTaskExternalName(task)
{
  return ("externalName" in task) ? task.externalName : task.name;
}
