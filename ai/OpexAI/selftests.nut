// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* OpexAI -- selftests.nut
 * Autotests de la file et les revisions extraits de orchestrator.nut, corps inchanges.
 * Requis apres la classe OpexAI ; appeles depuis OpexAI::Start sous les memes gardes. */

/* Test du registre d'execution :
 * Declenche une seule fois au demarrage.
 * 1. Enfile deux intentions de meme cle (verifie la coalescence).
 * 2. Enregistre le travailleur "noop" qui se termine en 3 etapes, verifie les transitions.
 * 3. Vide tout et verifie qu'aucun etat ne subsiste.
 * AILog.Info journalise le succes du test interne ou la cause de l'echec.
 */
function OpexAI::_runReactiveQueueSelfTest()
{
  /* les sous-tests mutent les files et workers vivants. Au reload, ne
   * toucher a aucun etat restaure, meme si la file est vide mais un worker vit. */
  if (this._loadedFromSave) {
    OpexDiagLog("C80 selftest skipped: loaded game");
    return true;
  }
  // 1. Enfiler deux intentions de meme cle et verifier la coalescence
  local testKey = "queue_test";
  local item1 = this._enqueueReactive(testKey, "noop", { step = 1 });
  if (item1 == null || item1.count != 1) {
    OpexDiagLog("C80 selftest FAIL initial enqueue failed");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  local item2 = this._enqueueReactive(testKey, "noop", { step = 2 });
  if (item2 == null || item2.count != 2) {
    local gotCount = (item2 != null) ? item2.count : "null";
    OpexDiagLog("C80 selftest FAIL coalesce count expected 2, got " + gotCount);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  if (this._reactiveQueue.len() != 1) {
    OpexDiagLog("C80 selftest FAIL queue length expected 1, got " + this._reactiveQueue.len());
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  // 2. Enregistrer le travailleur "noop" et verifier les 3 etapes
  local worker = {
    kind = "noop",
    state = {
      stepCount = 0,
      targetSteps = 3
    }
  };
  this._activeWorker = worker;

  local budgetOps = 10000;
  local deadlineTick = AIController.GetTick() + 100;

  local r1 = OpexWorkerStep(this._activeWorker, budgetOps, deadlineTick);
  if (r1 != "running") {
    OpexDiagLog("C80 selftest FAIL step 1 expected running, got " + r1);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  local r2 = OpexWorkerStep(this._activeWorker, budgetOps, deadlineTick);
  if (r2 != "running") {
    OpexDiagLog("C80 selftest FAIL step 2 expected running, got " + r2);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  local r3 = OpexWorkerStep(this._activeWorker, budgetOps, deadlineTick);
  if (r3 != "done") {
    OpexDiagLog("C80 selftest FAIL step 3 expected done, got " + r3);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  // 3. Vider tout
  local popped = this._popReactive();
  if (popped == null || popped.key != testKey || popped.count != 2) {
    OpexDiagLog("C80 selftest FAIL pop coalesced item failed");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  this._clearReactiveQueue();
  this._activeWorker = null;

  if (this._reactiveQueue.len() != 0 || this._activeWorker != null) {
    OpexDiagLog("C80 selftest FAIL state not clean after selftest");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  // 4. Test d'intercalation (Tranche 1) :
  // Verifier qu'une intention reactive s'intercale AVANT la tranche suivante
  // d'un travailleur actif, et que le travailleur reprend ensuite.
  local interWorker = {
    kind = "noop",
    state = {
      stepCount = 0,
      targetSteps = 2
    }
  };
  this._activeWorker = interWorker;

  local ir1 = OpexWorkerStep(this._activeWorker, budgetOps, deadlineTick);
  if (ir1 != "running" || interWorker.state.stepCount != 1) {
    OpexDiagLog("C80 selftest FAIL interleaving worker initial step failed");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  local interKey = "interleaving_test";
  this._enqueueReactive(interKey, "noop", { test = true });

  local tickResult = this._runOrchestratorTick();
  if (!tickResult) {
    OpexDiagLog("C80 selftest FAIL interleaving tick returned false");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }
  if (this._reactiveQueue.has(interKey)) {
    OpexDiagLog("C80 selftest FAIL reactive intention was not processed first");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }
  if (this._activeWorker == null || this._activeWorker.state.stepCount != 1) {
    local sc = (this._activeWorker != null) ? this._activeWorker.state.stepCount : "null";
    OpexDiagLog("C80 selftest FAIL worker advanced during reactive tick, stepCount=" + sc);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  local ir2 = OpexWorkerStep(this._activeWorker, budgetOps, deadlineTick);
  if (ir2 != "done" || interWorker.state.stepCount != 2) {
    local sc = interWorker.state.stepCount;
    OpexDiagLog("C80 selftest FAIL worker resume failed, got " + ir2 + " stepCount=" + sc);
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }
  this._activeWorker = null;

  this._clearReactiveQueue();
  this._activeWorker = null;

  if (this._reactiveQueue.len() != 0 || this._activeWorker != null) {
    OpexDiagLog("C80 selftest FAIL state not clean after interleaving test");
    this._clearReactiveQueue();
    this._activeWorker = null;
    return false;
  }

  // 6. Test (a) Aller-retour Save/Load en memoire de la file reactive et d'un travailleur regen_candidates
  local savedOrigQueue = (this._reactiveQueue != null) ? OpexSaveReactiveQueue(this._reactiveQueue) : null;
  local savedOrigWorker = this._activeWorker;

  this._clearReactiveQueue();
  this._enqueueReactive("test_regen", "regen", null);
  this._enqueueReactive("test_entity", "refresh_entity", {
    modes = ["air", "rail"], cursor = 0, targeted = true,
    entityKind = "town", entityId = 10, buildAfter = true, reason = "event"
  });
  this._enqueueReactive("test_subsidy", "evaluate_subsidy", { subsidyId = 7 });
  this._enqueueReactive("test_build", "build_after_refresh", { reason = "subsidy_offer" });
  this._enqueueReactive("test_noop", "noop", { step = 1 });
  // Coalescence : re-enfiler test_regen pour verifier count = 2
  this._enqueueReactive("test_regen", "regen", null);

  local testRegenWorker = {
    kind = "regen_candidates",
    state = {
      modes = ["air", "rail", "road"],
      cursor = 1,
      targeted = true,
      entityKind = "town",
      entityId = 10,
      buildAfter = true,
      reason = "event"
    },
    ai = this
  };

  local savedQData = OpexSaveReactiveQueue(this._reactiveQueue);
  local savedWData = OpexSaveActiveWorker(testRegenWorker);

  local hasFloat = function(val, rec) {
    if (typeof val == "float") return true;
    if (typeof val == "table") {
      foreach (k, v in val) {
        if (typeof k == "float") return true;
        if (rec(v, rec)) return true;
      }
    } else if (typeof val == "array") {
      foreach (v in val) {
        if (rec(v, rec)) return true;
      }
    }
    return false;
  };

  if (hasFloat(savedQData, hasFloat)) {
    OpexDiagLog("C80 selftest FAIL reactive queue save contains float");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (hasFloat(savedWData, hasFloat)) {
    OpexDiagLog("C80 selftest FAIL active worker save contains float");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local loadedQ = OpexLoadReactiveQueue(savedQData);
  local loadedW = OpexLoadActiveWorker(savedWData);

  if (loadedQ.len() != 5) {
    OpexDiagLog("C80 selftest FAIL loaded queue len expected 5, got " + loadedQ.len());
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local qItem1 = loadedQ.pop();
  if (qItem1 == null || qItem1.key != "test_regen" || qItem1.kind != "regen" || qItem1.count != 2) {
    OpexDiagLog("C80 selftest FAIL loaded queue item 1 mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local qItem2 = loadedQ.pop();
  if (qItem2 == null || qItem2.key != "test_entity" || qItem2.kind != "refresh_entity" || qItem2.count != 1
      || qItem2.payload == null || qItem2.payload.entityId != 10) {
    OpexDiagLog("C80 selftest FAIL loaded queue item 2 mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local qItem3 = loadedQ.pop();
  if (qItem3 == null || qItem3.key != "test_subsidy" || qItem3.kind != "evaluate_subsidy" || qItem3.count != 1
      || qItem3.payload == null || qItem3.payload.subsidyId != 7) {
    OpexDiagLog("C80 selftest FAIL loaded queue item 3 mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local qItem4 = loadedQ.pop();
  if (qItem4 == null || qItem4.key != "test_build" || qItem4.kind != "build_after_refresh" || qItem4.count != 1
      || qItem4.payload == null || qItem4.payload.reason != "subsidy_offer") {
    OpexDiagLog("C80 selftest FAIL loaded queue item 4 mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  local qItem5 = loadedQ.pop();
  if (qItem5 == null || qItem5.key != "test_noop" || qItem5.kind != "noop" || qItem5.count != 1
      || qItem5.payload == null || qItem5.payload.step != 1) {
    OpexDiagLog("C80 selftest FAIL loaded queue item 5 mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (!loadedQ.isEmpty()) {
    OpexDiagLog("C80 selftest FAIL loaded queue not empty after popping all items");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (loadedW == null || loadedW.kind != "regen_candidates" || loadedW.state == null) {
    OpexDiagLog("C80 selftest FAIL loaded worker header mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (loadedW.state.cursor != 1 || loadedW.state.modes.len() != 3 || loadedW.state.modes[0] != "air"
      || loadedW.state.targeted != true || loadedW.state.entityKind != "town" || loadedW.state.entityId != 10
      || loadedW.state.buildAfter != true || loadedW.state.reason != "event") {
    OpexDiagLog("C80 selftest FAIL loaded worker state mismatch");
    if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
    else this._clearReactiveQueue();
    this._activeWorker = savedOrigWorker;
    return false;
  }

  // Nettoyage etape 6
  if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
  else this._clearReactiveQueue();
  this._activeWorker = savedOrigWorker;

  /* Le test mutateur regen est exclu : il lance une vraie regeneration complete
   * que la restauration du selftest ne peut pas defaire. */

  // 8. Test (c) Cycle de vie d'une subvention differee (chemins purs sans creation d'objets de jeu)
  local savedProjectsForSub = this._projects;
  local savedSubsidies = this._activeSubsidies;

  // Premier cas sans effets de bord. Sans vivier, _injectSubsidyCandidate doit renvoyer false sans erreur.
  this._projects = null;
  local injectNullResult = this._injectSubsidyCandidate(999);
  if (injectNullResult != false) {
    OpexDiagLog("C80 selftest FAIL inject subsidy without projects expected false");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  // Chemin pur 2 : purge _purgeSubsidyFromProjects sur un vivier factice
  local dummySubProject1 = {
    payload = { isSubsidy = true, subsidyId = 77 }
  };
  local dummyNormalProject = {
    payload = { isSubsidy = false, subsidyId = -1 }
  };
  local dummySubProject2 = {
    payload = { isSubsidy = true, subsidyId = 88 }
  };
  local dummyRoadSubProject = {
    payload = { isSubsidy = true, subsidyId = 77 }
  };
  local dummyRoadNormalProject = {
    payload = { isSubsidy = false, subsidyId = -1 }
  };

  this._projects = {
    best = [dummySubProject1, dummyNormalProject, dummySubProject2],
    road = {
      best = [dummyRoadSubProject, dummyRoadNormalProject]
    },
    candidateGroups = {
      ["subsidy|77"] = dummySubProject1,
      ["subsidy|88"] = dummySubProject2,
      ["other|normal"] = dummyNormalProject
    }
  };

  this._purgeSubsidyFromProjects(77);

  if (this._projects.best.len() != 2) {
    OpexDiagLog("C80 selftest FAIL purge subsidy best len expected 2, got " + this._projects.best.len());
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (this._projects.best[0].payload.subsidyId == 77 || this._projects.best[1].payload.subsidyId == 77) {
    OpexDiagLog("C80 selftest FAIL purge subsidy did not remove subsidy 77 from best");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (this._projects.road.best.len() != 1 || this._projects.road.best[0].payload.subsidyId == 77) {
    OpexDiagLog("C80 selftest FAIL purge subsidy did not remove subsidy 77 from road.best");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if ("subsidy|77" in this._projects.candidateGroups) {
    OpexDiagLog("C80 selftest FAIL purge subsidy did not delete candidateGroups entry");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  if (!("subsidy|88" in this._projects.candidateGroups) || !("other|normal" in this._projects.candidateGroups)) {
    OpexDiagLog("C80 selftest FAIL purge subsidy deleted unrelated candidateGroups entries");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  // Purge avec des entrees neutralisees (null, negatif, id inexistant)
  this._purgeSubsidyFromProjects(-1);
  this._purgeSubsidyFromProjects(null);
  this._purgeSubsidyFromProjects(999);
  if (this._projects.best.len() != 2 || this._projects.road.best.len() != 1) {
    OpexDiagLog("C80 selftest FAIL purge subsidy with neutral inputs corrupted projects");
    this._projects = savedProjectsForSub;
    this._activeSubsidies = savedSubsidies;
    this._activeWorker = savedOrigWorker;
    return false;
  }

  // Restauration complete de l'etat
  this._projects = savedProjectsForSub;
  this._activeSubsidies = savedSubsidies;
  this._activeWorker = savedOrigWorker;
  if (savedOrigQueue != null) this._reactiveQueue = OpexLoadReactiveQueue(savedOrigQueue);
  else this._clearReactiveQueue();

  OpexDiagLog("C80 selftest ok");
  return true;
}

/* Simuler aussi la fin de la recherche differee, sans publier de projets
 * ni modifier les dates de publication du jeu. */
function OpexSelfTestAcknowledge(owner)
{
  // L'acquittement normal date les modes publies, leve leurs reports et
  // photographie les lignes. Le test doit travailler sur son propre etat.
  local dates = ASYNC_LAST_PUBLISH_DATE;
  local deferred = ASYNC_DEFER_SINCE_DATE;
  local retry = ASYNC_DEFER_RETRY_STATE;
  local lines = owner._asyncLineSnapshot;
  ASYNC_LAST_PUBLISH_DATE = clone dates;
  ASYNC_DEFER_SINCE_DATE = clone deferred;
  owner._acknowledgeAllLayers();
  ASYNC_LAST_PUBLISH_DATE = dates;
  ASYNC_DEFER_SINCE_DATE = deferred;
  ASYNC_DEFER_RETRY_STATE = retry;
  owner._asyncLineSnapshot = lines;
  if (CANDIDATE_SLICES_MODE <= 0) return;
  foreach (mode in ["rail", "rail_pax", "rail_freight", "road", "road_pax", "road_freight"]) {
    if (!OpexIsSlicedCandidateMode(mode)) continue;
    local consumed = {}, total = 0;
    foreach (layer in owner._getModeLayerDeps(mode)) {
      local rev = owner._getLayerRevision(layer);
      consumed.rawset(layer, rev);
      total += rev;
    }
    owner._revisionsUsedByMode.rawset(mode, consumed);
    owner._revisionSumByMode.rawset(mode, total);
  }
}

function OpexAI::_runLayerRegenSelfTest()
{
  /* ce test efface aussi la file reactive, independamment du test du registre. */
  if (this._loadedFromSave) {
    OpexDiagLog("C76 selftest skipped: loaded game");
    return true;
  }
  local savedRevs = this._saveLayerRevisions();
  local savedForceReload = this._regenerateAfterLoad;
  // Bit 8 : retirer les consommations du test avant le chargeur qui fusionne les registres.

  // Reinitialiser a un etat neutre
  this._layerRevisions = {
    towns = 0,
    industries = 0,
    lines = 0,
    engines = { rail = 0, road = 0, air = 0, water = 0 }
  };
  this._acknowledgedLayerRevisions = {
    towns = 0,
    industries = 0,
    lines = 0,
    engines = { rail = 0, road = 0, air = 0, water = 0 }
  };
  this._revisionsUsedByMode = {};
  this._revisionSumByMode = {};
  OpexSelfTestAcknowledge(this);
  this._regenerateAfterLoad = false;

  // 1. Aucune couche incrementee -> regeneration evitee
  if (this._anyLayerChanged()) {
    OpexDiagLog("C76 selftest FAIL: initial state reports layer changed");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (this._modeNeedsRegen("air") || this._modeNeedsRegen("water") || this._modeNeedsRegen("rail_pax")) {
    OpexDiagLog("C76 selftest FAIL: initial state reports mode needs regen");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }

  // 2. Increment de la couche towns -> regeneration demandee pour air/rail_pax/water
  this._bumpLayerRevision("towns", false);
  if (!this._anyLayerChanged()) {
    OpexDiagLog("C76 selftest FAIL: towns bump did not mark any layer changed");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (!this._modeNeedsRegen("air")) {
    OpexDiagLog("C76 selftest FAIL: air did not need regen after towns bump");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (!this._modeNeedsRegen("water")) {
    OpexDiagLog("C76 selftest FAIL: water did not need regen after towns bump");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }

  // 3. Acquittement complet -> regeneration evitee a nouveau
  OpexSelfTestAcknowledge(this);
  if (this._anyLayerChanged()) {
    OpexDiagLog("C76 selftest FAIL: layers still changed after acknowledge");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (this._modeNeedsRegen("air")) {
    OpexDiagLog("C76 selftest FAIL: air still needs regen after acknowledge");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }

  // 4. Increment de industries -> rail_freight demande regen, air et water non
  this._bumpLayerRevision("industries", false);
  if (!this._anyLayerChanged()) {
    OpexDiagLog("C76 selftest FAIL: industries bump did not mark layer changed");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (this._modeNeedsRegen("water")) {
    OpexDiagLog("C76 selftest FAIL: water needed regen after industries bump (unexpected)");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  if (this._modeNeedsRegen("air")) {
    OpexDiagLog("C76 selftest FAIL: air needed regen after industries bump (unexpected)");
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }

  // 5. Test de la file reactive
  this._clearReactiveQueue();
  this._bumpLayerRevision("towns", true); // isEvent = true
  if (!this._hasReactiveIntentions()) {
    OpexDiagLog("C76 selftest FAIL: event bump did not enqueue reactive regen");
    this._clearReactiveQueue();
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  local popped = this._popReactive();
  if (popped == null || popped.key != "regen") {
    local pk = (popped != null) ? popped.key : "null";
    OpexDiagLog("C76 selftest FAIL: expected key regen, got " + pk);
    this._clearReactiveQueue();
    if ((SAVE_REVIEW_FIX & 8) != 0) {
      this._revisionsUsedByMode = {};
      this._revisionSumByMode = {};
    }
    this._loadLayerRevisions(savedRevs);
    this._regenerateAfterLoad = savedForceReload;
    return false;
  }
  this._clearReactiveQueue();

  // Restauration propre de l'etat
  if ((SAVE_REVIEW_FIX & 8) != 0) {
    this._revisionsUsedByMode = {};
    this._revisionSumByMode = {};
  }
  this._loadLayerRevisions(savedRevs);
  this._regenerateAfterLoad = savedForceReload;

  OpexDiagLog("C76 selftest ok");
  return true;
}
