// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* OpexAI -- orchestrator.nut
 * C80 : Orchestrateur a double registre (intentions / execution).
 * Les producteurs reactifs et les travailleurs des regenerations utilisent ce socle.
 *
 * Deux registres decouples :
 * 1. Registre des intentions :
 *    - File REACTIVE (haute priorite) : table d'intentions avec deduplication/coalescence par cle.
 *      C76, C77 et les evenements y publient les intentions a traiter.
 *    - File de FOND (periodique / maintenance) : enveloppe sans modification la file historique
 *      _taskQueue / _runNextTaskWithSlackLedger().
 * 2. Registre d'execution :
 *    - Au plus un travailleur actif (_activeWorker = { kind, state }).
 *    - Fonctions libres de pas (step) et d'annulation (cancel) dispatchees par kind.
 *    - Les travailleurs reels passent par OpexWorkerStep/OpexWorkerCancel ;
 *      "noop" sert seulement au selftest de demarrage.
 */

/* ============================================================================
 * 1. File REACTIVE (OpexReactiveQueue)
 * ============================================================================ */

class OpexReactiveQueue
{
  _items = null;  // table key -> { key, kind, payload, enqueuedDate, count }
  _order = null;  // tableau de cles dans l'ordre d'arrivee (FIFO)
  _head = 0;      // index de tete : pop amorti O(1), compaction differee

  constructor()
  {
    this._items = {};
    this._order = [];
    this._head = 0;
  }

  /* API enqueue(key, kind, payload) :
   * Si la cle existe deja, fusionne en incrementant count et mettant a jour le payload.
   * Sinon, insere en fin d'ordre d'arrivee avec count = 1. */
  function enqueue(key, kind, payload)
  {
    if (key in this._items) {
      local existing = this._items[key];
      existing.count++;
      /* Une nouvelle notification coalescee ne repousse pas l'echeance du premier report. */
      if ((existing.kind == "c77_build" || existing.kind == "c77_subsidy")
          && existing.payload != null && ("c77DeferDate" in existing.payload) && payload != null) {
        payload = clone payload;
        payload.c77DeferDate <- existing.payload.c77DeferDate;
      }
      if (payload != null) existing.payload = payload;
      return existing;
    }
    local item = {
      key = key,
      kind = kind,
      payload = payload,
      enqueuedDate = AIDate.GetCurrentDate(),
      count = 1
    };
    this._items.rawset(key, item);
    this._order.append(key);
    return item;
  }

  /* API pop() :
   * Depile et renvoie l'intention la plus ancienne dans l'ordre d'arrivee.
   * Supprime l'entree de la table des cles. */
  function pop()
  {
    if (this._head >= this._order.len()) return null;
    local key = this._order[this._head];
    this._head++;
    /* Compaction une fois la moitie consommee : cout amorti O(1). Le seuil 32 est
     * un quota historique d'allocation, sans calibration citee par la revue du 07/12. */
    if (this._head >= this._order.len()) {
      this._order = [];
      this._head = 0;
    } else if (this._head >= 32 && this._head * 2 >= this._order.len()) {
      this._order = this._order.slice(this._head);
      this._head = 0;
    }
    if (!(key in this._items)) return null;
    local item = this._items[key];
    delete this._items[key];
    return item;
  }

  function len()
  {
    return this._order.len() - this._head;
  }

  function isEmpty()
  {
    return this._order.len() <= this._head;
  }

  function clear()
  {
    this._items = {};
    this._order = [];
    this._head = 0;
  }

  function toArray()
  {
    local out = [];
    for (local i = this._head; i < this._order.len(); i++) {
      local key = this._order[i];
      if (key in this._items) {
        out.append(this._items[key]);
      }
    }
    return out;
  }

  function has(key)
  {
    return (key in this._items);
  }

  function get(key)
  {
    return (key in this._items) ? this._items[key] : null;
  }

  function restoreItem(key, kind, payload, enqueuedDate, count)
  {
    if (key in this._items) {
      local existing = this._items[key];
      existing.count += count;
      return existing;
    }
    local item = {
      key = key,
      kind = kind,
      payload = payload,
      enqueuedDate = enqueuedDate,
      count = count
    };
    this._items.rawset(key, item);
    this._order.append(key);
    return item;
  }
}

/* ============================================================================
 * 2. Registre d'EXECUTION et Travailleurs resumables
 * ============================================================================ */

/* Table de dispatch des travailleurs par kind. */
OPEX_WORKER_REGISTRY <- {};

function OpexRegisterWorker(kind, stepFn, cancelFn)
{
  OPEX_WORKER_REGISTRY.rawset(kind, {
    step = stepFn,
    cancel = cancelFn
  });
}

function OpexWorkerStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || typeof worker != "table" || !("kind" in worker)) return "cancelled";
  local kind = worker.kind;
  if (!(kind in OPEX_WORKER_REGISTRY)) {
    AILog.Warning("C80: unknown worker kind: " + kind);
    return "cancelled";
  }
  return OPEX_WORKER_REGISTRY[kind].step(worker, opsBudget, deadlineTick);
}

function OpexWorkerCancel(worker)
{
  if (worker == null || typeof worker != "table" || !("kind" in worker)) return;
  local kind = worker.kind;
  if (kind in OPEX_WORKER_REGISTRY) {
    OPEX_WORKER_REGISTRY[kind].cancel(worker);
  }
}

/* Travailleur de test "noop" pour le selftest de tranche 0.
 * Se termine en 3 etapes :
 * - appel 1 -> "running"
 * - appel 2 -> "running"
 * - appel 3 -> "done"
 */
function OpexWorkerNoopStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || !("state" in worker) || worker.state == null || typeof worker.state != "table") {
    return "cancelled";
  }
  local s = worker.state;
  if (!("stepCount" in s)) s.stepCount <- 0;
  if (!("targetSteps" in s)) s.targetSteps <- 3;
  s.stepCount++;
  if (s.stepCount >= s.targetSteps) {
    return "done";
  }
  return "running";
}

function OpexWorkerNoopCancel(worker)
{
  if (worker != null && ("state" in worker) && worker.state != null && typeof worker.state == "table") {
    worker.state.cancelled <- true;
  }
}

// Enregistrement du travailleur test noop
OpexRegisterWorker("noop", OpexWorkerNoopStep, OpexWorkerNoopCancel);

/* Travailleur "rail_search" (Tranche 1 de C80) :
 * Son state reference la recherche existante (this._railSearch reste la source de verite).
 * Step : avance d'une tranche via _advanceRailSearchSliceWithLedgers() (le meme appel
 *        _continueRailSearch avec les memes ledgers C41.46/C39.6 qu'aujourd'hui).
 *        "done" quand la recherche quitte la phase "search" ou que this._railSearch devient null.
 * Cancel : meme effet qu'un abandon actuel de recherche (reutilise le chemin existant,
 *          remet this._railSearch a null).
 */
function OpexWorkerRailSearchStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || !("state" in worker) || worker.state == null || typeof worker.state != "table") {
    return "cancelled";
  }
  local ai = ("ai" in worker.state) ? worker.state.ai : null;
  if (ai == null || ai._railSearch == null) {
    return "done";
  }
  ai._advanceRailSearchSliceWithLedgers();
  ai._advanceRailSearchThroughput();
  if (ai._railSearch == null || ai._railSearch.phase != "search") {
    return "done";
  }
  return "running";
}

function OpexWorkerRailSearchCancel(worker)
{
  if (worker == null || !("state" in worker) || worker.state == null || typeof worker.state != "table") {
    return;
  }
  local ai = ("ai" in worker.state) ? worker.state.ai : null;
  if (ai != null) {
    ai._railSearch = null;
  }
  if ("search" in worker.state) {
    worker.state.search = null;
  }
}

// Enregistrement du travailleur rail_search
OpexRegisterWorker("rail_search", OpexWorkerRailSearchStep, OpexWorkerRailSearchCancel);

/* Travailleur "rail_stock" (C80 Etape 2) :
 * Avance l'A* de recherche rail en arriere-plan par micro-tranches avec echeance locale,
 * absorbe le reliquat d'opcodes, surveille l'echeance maximale de 180 jours de jeu,
 * et depose le plan complete dans _railReadyStock. */
function OpexWorkerRailStockStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || !("state" in worker) || worker.state == null || typeof worker.state != "table") {
    return "cancelled";
  }
  local ai = ("ai" in worker.state) ? worker.state.ai : null;
  if (ai == null || ai._railSearch == null) return "done";

  /* Preparation C121, annee AIR seulement : ceder le tick si le cache de la
   * derniere passe dit qu'un AIR vivant est financable. Le hold deja pose ne
   * rescanne pas le portefeuille. Apres l'annee, le trace en vol finit. */
  local prepSearch = (MODE_AIR && MODE_RAIL)
      && ("isC121RailPrep" in ai._railSearch) && ai._railSearch.isC121RailPrep;
  if (prepSearch && ai._railSearch.phase == "search" && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    if (ai._airYearPrepCashBelowAir()) {
      if (ai._c121RailPrepHold) {
        ai._c121RailPrepHold = false;
        ai._c121RailPrepYieldLogged = false;
      }
    } else if (ai._c121RailPrepHold) {
      return "running";
    } else {
      local yieldMark = OpexOpsMeasureBegin();
      local yieldNow = ai._airYearPrepCheapFundable();
      local yieldOps = OpexOpsMeasureEnd(yieldMark);
      local yieldTicks = AIController.GetTick() - yieldMark.tick;
      if (yieldNow) {
        ai._c121RailPrepHold = true;
        ai._c121RailPrepYieldLogged = true;
        return "running";
      }
    }
  }
  if (prepSearch && ai._c121RailPrepHold) {
    ai._c121RailPrepHold = false;
    ai._c121RailPrepYieldLogged = false;
  }

  // 1. Duree maximale d'une recherche : 180 jours de jeu (stock C80 seulement)
  local curDate = AIDate.GetCurrentDate();
  local startDate = ("startDate" in ai._railSearch) ? ai._railSearch.startDate : curDate;
  if (!prepSearch && curDate - startDate > 180) {
    ai._handleRailStockSearchTimeout();
    return "done";
  }

  // 2. Premiere tranche d'A*
  ai._advanceRailSearchSliceWithLedgers();

  // 3. Debit sur reliquat tant que GetOpsTillSuspend() >= seuil estime
  local minThreshold = (ai._v89EstimatedSliceOps > 1500) ? ai._v89EstimatedSliceOps : 1500;
  while (ai._railSearch != null && ai._railSearch.phase == "search"
         && AIController.GetOpsTillSuspend() >= minThreshold) {
    if (!prepSearch) {
      curDate = AIDate.GetCurrentDate();
      if (curDate - startDate > 180) {
        ai._handleRailStockSearchTimeout();
        return "done";
      }
    }
    ai._advanceRailSearchSliceWithLedgers();
    minThreshold = (ai._v89EstimatedSliceOps > 1500) ? ai._v89EstimatedSliceOps : 1500;
  }

  if (ai._railSearch == null) return "done";

  if (ai._railSearch.phase == "build") {
    ai._handleRailStockSearchCompleted();
    return "done";
  }

  return "running";
}

function OpexWorkerRailStockCancel(worker)
{
  if (worker == null || !("state" in worker) || worker.state == null || typeof worker.state != "table") {
    return;
  }
  local ai = ("ai" in worker.state) ? worker.state.ai : null;
  if (ai != null) {
    if (ai._railSearch != null) {
      if ("pathfinder" in ai._railSearch && ai._railSearch.pathfinder != null) ai._railSearch.pathfinder = null;
      if ("segmented" in ai._railSearch && ai._railSearch.segmented != null) ai._railSearch.segmented = null;
      ai._railSearch = null;
    }
  }
}

// Enregistrement du travailleur rail_stock
OpexRegisterWorker("rail_stock", OpexWorkerRailStockStep, OpexWorkerRailStockCancel);

/* Travailleur "regen_candidates" (C77) : regenere, mode par mode, les candidats d'une entite
 * touchee par un evenement (ville, industrie) ou d'un mode dont un moteur vient d'arriver,
 * puis enfile la construction. Son state ne contient que des valeurs serialisables ;
 * l'instance vit dans worker.ai, rattachee au rechargement. */
function OpexFinishRegenEntity(owner, s)
{
  if (("buildAfter" in s) && s.buildAfter) {
    local reason = ("reason" in s) ? s.reason : "event";
    local key = "c77|build|" + reason;
    if (("targeted" in s) && s.targeted && ("entityKind" in s) && ("entityId" in s)
        && s.entityKind != null && s.entityId >= 0) {
      key = "c77|build|" + s.entityKind + "|" + s.entityId + "|" + reason;
    } else if (("subsidyId" in s) && s.subsidyId >= 0) {
      key = "c77|build|subsidy|" + s.subsidyId + "|" + reason;
    }
    local payload = { reason = reason };
    if ("entityKind" in s) payload.entityKind <- s.entityKind;
    if ("entityId" in s) payload.entityId <- s.entityId;
    if ("subsidyId" in s) payload.subsidyId <- s.subsidyId;
    owner._enqueueReactive(key, "c77_build", payload);
  }
}

/* Shadow strictement structurel des regenerations rail ciblees sur une industrie.
 * Le catalogue vient d'etre rafraichi par _c77RefreshModeCatalog("rail") : on peut donc savoir,
 * sans aucune nouvelle lecture API, si l'industrie apparait dans au moins un cartesien fret que
 * le generateur rail pourrait examiner. Le test est volontairement permissif : il ne cherche pas
 * a predire les filtres service/economie, seulement a prouver les passes sans aucune paire cible. */
function OpexRailTargetIndustryHasStructuralPair(catalog, industryId)
{
  if (catalog == null || catalog.industries == null || catalog.producers == null) return true;
  local targetIndex = -1;
  for (local i = 0; i < catalog.industries.len(); i++) {
    if (catalog.industries[i].id == industryId) { targetIndex = i; break; }
  }
  if (targetIndex < 0) return false;

  local activeCargos = OpexFreightCargoOrder(catalog);
  foreach (cargo in activeCargos) {
    if (!(cargo in catalog.producers)) continue;
    local sources = catalog.producers[cargo];
    if (sources == null || sources.len() == 0) continue;
    local targetIsSource = false;
    foreach (si in sources) {
      if (si == targetIndex) { targetIsSource = true; break; }
    }
    if (targetIsSource) {
      if (cargo in catalog.acceptors) {
        foreach (di in catalog.acceptors[cargo]) {
          if (di != targetIndex) return true;
        }
      }
      if (cargo in catalog.townAcceptors
          && catalog.townAcceptors[cargo] != null && catalog.townAcceptors[cargo].len() > 0) {
        return true;
      }
    }
    if (cargo in catalog.acceptors) {
      local targetIsSink = false;
      foreach (di in catalog.acceptors[cargo]) {
        if (di == targetIndex) { targetIsSink = true; break; }
      }
      if (targetIsSink) {
        foreach (si in sources) {
          if (si != targetIndex) return true;
        }
      }
    }
  }
  return false;
}

function OpexRailTargetIndustryHasStructuralPairForCargo(catalog, industryId, cargo)
{
  if (catalog == null || catalog.industries == null || catalog.producers == null) return true;
  if (!(cargo in catalog.producers)) return false;
  local targetIndex = -1;
  for (local i = 0; i < catalog.industries.len(); i++) {
    if (catalog.industries[i].id == industryId) { targetIndex = i; break; }
  }
  if (targetIndex < 0) return false;

  local sources = catalog.producers[cargo];
  local targetIsSource = false;
  foreach (si in sources) {
    if (si == targetIndex) { targetIsSource = true; break; }
  }
  if (targetIsSource) {
    if (cargo in catalog.acceptors) {
      foreach (di in catalog.acceptors[cargo]) {
        if (di != targetIndex) return true;
      }
    }
    if (cargo in catalog.townAcceptors
        && catalog.townAcceptors[cargo] != null && catalog.townAcceptors[cargo].len() > 0) {
      return true;
    }
  }
  if (cargo in catalog.acceptors) {
    local targetIsSink = false;
    foreach (di in catalog.acceptors[cargo]) {
      if (di == targetIndex) { targetIsSink = true; break; }
    }
    if (targetIsSink) {
      foreach (si in sources) {
        if (si != targetIndex) return true;
      }
    }
  }
  return false;
}

function OpexWorkerRegenCandidatesStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || !("state" in worker) || worker.state == null
      || typeof worker.state != "table") return "cancelled";
  local owner = ("ai" in worker) ? worker.ai : null;
  if (owner == null) return "cancelled";
  local s = worker.state;
  if (!("modes" in s) || s.modes == null || typeof s.modes != "array") return "cancelled";
  if (!("cursor" in s)) s.cursor <- 0;
  if (s.cursor >= s.modes.len()) return "done";
  local spRegen = PROBE_SPAN_TRACE ? OpexSpanBegin("regen.step") : null;
  local mode = s.modes[s.cursor];
  if (!("preparedCursor" in s) || s.preparedCursor != s.cursor) {
    owner._refreshModeCatalogNow(mode);
    s.preparedCursor <- s.cursor;
  }
  if (owner._projects == null) {
    owner._catalog.refresh(owner._budget, AIDate.GetYear(AIDate.GetCurrentDate()));
    if (CATALOG_EARLY_LAYERS != null) OpexCatalogReadComplete(owner);
    owner._rebuildProjects(null);
  } else {
    local targeted = ("targeted" in s) && s.targeted;
    local entityKind = targeted && ("entityKind" in s) ? s.entityKind : null;
    local entityId = targeted && ("entityId" in s) ? s.entityId : -1;
    if (mode == "air") {
      if (!("airState" in s) || s.airState == null || typeof s.airState != "table") {
        s.airState <- {};
      }
      local airSlice = OpexRegenerateAirProjectsSlice(owner._projects, owner._catalog, owner._budget,
          owner._lines, owner._abandonedPairs, s.airState, opsBudget, deadlineTick,
          entityKind, entityId,
          targeted && entityKind == "town" && ("reason" in s) && s.reason == "c83_slot_race");
      if (spRegen != null && !airSlice.done) OpexSpanEnd(spRegen);
      if (!airSlice.done) return "running";
      owner._projects = airSlice.projects;
      delete s.airState;
    } else {
      local irrelevantIndustryRail = DECISION_LOG && mode == "rail"
          && entityKind == "industry" && entityId >= 0
          && !OpexRailTargetIndustryHasStructuralPair(owner._catalog, entityId);
      local irrelevantMark = irrelevantIndustryRail ? OpexOpsMeasureBegin() : null;
      owner._projects = OpexRegenerateModeProjects(owner._projects, owner._catalog, owner._budget,
          owner._lines, owner._abandonedPairs, mode, null, entityKind, entityId);
      if (irrelevantMark != null) {
        local wastedOps = OpexOpsMeasureEnd(irrelevantMark);
        local wastedTicks = AIController.GetTick() - irrelevantMark.tick;
        OpexDecide("RAIL_TARGET_REGEN_SHADOW", "industry=" + entityId
                   + " structural_pair=0 ops=" + wastedOps + " ticks=" + wastedTicks
                   + " reason=" + (("reason" in s) ? s.reason : "event"));
      }
    }
  }
  if (owner._projects != null) owner._ranked = owner._projects.rail;
  if ("preparedCursor" in s) delete s.preparedCursor;
  s.cursor++;
  if (s.cursor >= s.modes.len()) {
    OpexFinishRegenEntity(owner, s);
    if (spRegen != null) OpexSpanEnd(spRegen);
    return "done";
  }
  if (spRegen != null) OpexSpanEnd(spRegen);
  return "running";
}

/* C77 opt-in : le portefeuille initial appartient a catalog, y compris apres Load.
 * Une attente sans passe de fond affamerait ses phases AIR : l'orchestrateur
 * retourne apres le worker. Le dispatch normal conserve les protections de tache
 * lorsqu'elles sont installees ; aucun rebuild direct ni acquittement ici.
 * c77AwaitInitialCatalog est transitoire : Load remet _projects a null et le
 * recree. Attendre aussi l'apply final evite de reprendre sur la publication partielle. */
function OpexWorkerRegenCandidatesCatalogStep(worker, opsBudget, deadlineTick)
{
  if (worker == null || !("state" in worker) || worker.state == null
      || typeof worker.state != "table") return "cancelled";
  local owner = ("ai" in worker) ? worker.ai : null;
  if (owner == null) return "cancelled";
  local s = worker.state;
  if (!("modes" in s) || s.modes == null || typeof s.modes != "array") return "cancelled";
  if (!("cursor" in s)) s.cursor <- 0;
  if (s.cursor >= s.modes.len()) return "done";
  if (MODE_AIR) {
    if (owner._projects == null) s.c77AwaitInitialCatalog <- true;
    if (("c77AwaitInitialCatalog" in s) && s.c77AwaitInitialCatalog) {
      local catalog = owner._taskQueue[0];
      if (owner._projects == null || (("c78AirRebuild" in catalog)
          && catalog.c78AirRebuild != null)) {
        owner._runBackgroundQueue();
        return "running";
      }
    }
  }
  if ("c77AwaitInitialCatalog" in s) delete s.c77AwaitInitialCatalog;
  return OpexWorkerRegenCandidatesStep(worker, opsBudget, deadlineTick);
}

function OpexWorkerRegenCandidatesCancel(worker)
{
  if (worker != null && ("state" in worker) && worker.state != null
      && typeof worker.state == "table") worker.state.cancelled <- true;
}

OpexRegisterWorker("regen_candidates", OpexWorkerRegenCandidatesStep, OpexWorkerRegenCandidatesCancel);

function OpexRegenEntitySync(owner, s)
{
  if (owner == null || s == null || !("modes" in s) || s.modes == null) return false;
  local dummyWorker = { state = s, ai = owner };
  /* Meme budget et echeance fraiche a chaque pas que le travailleur (tranche AIR reprenable C78.4) ;
   * borne de securite contre une tranche qui n'avancerait pas. */
  local guard = 0;
  while (guard < 10000) {
    guard++;
    local outcome = OpexWorkerRegenCandidatesStep(dummyWorker, AIR_PLAN_SLICE_OPS,
        AIController.GetTick() + BUILD_TICK_MARGIN);
    if (outcome != "running") break;
  }
  return true;
}

/* ============================================================================
 * 3. Integration dans OpexAI (File de fond, boucle ordonnancee, selftest)
 * ============================================================================ */

/* File de FOND : enveloppe l'ordonnanceur existant sans en modifier l'ordre,
 * les dueCycle, le curseur ni les compteurs de file. */
function OpexAI::_runBackgroundQueue()
{
  return this._runNextTaskWithSlackLedger();
}

function OpexAI::_enqueueReactive(key, kind, payload)
{
  if (this._reactiveQueue == null) this._reactiveQueue = OpexReactiveQueue();
  return this._reactiveQueue.enqueue(key, kind, payload);
}

function OpexAI::_popReactive()
{
  if (this._reactiveQueue == null) return null;
  return this._reactiveQueue.pop();
}

function OpexAI::_hasReactiveIntentions()
{
  return this._reactiveQueue != null && !this._reactiveQueue.isEmpty();
}

function OpexAI::_clearReactiveQueue()
{
  if (this._reactiveQueue != null) this._reactiveQueue.clear();
}

function OpexAI::enqueue(key, kind, payload)
{
  return this._enqueueReactive(key, kind, payload);
}

function OpexAI::pop()
{
  return this._popReactive();
}

function OpexAI::_dispatchReactiveIntention(intention)
{
  if (intention == null) return false;
  local sp = null;
  if (intention.key == "v259_bridge" || intention.kind == "v259_bridge") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.v259_bridge") : null;
    local res = this._bridgeRenewStepQueue();
    if (sp != null) OpexSpanEnd(sp);
    return res;
  }
  if (intention.key == "regen" || intention.kind == "regen") {
    if (OpexAirPhaseFailed(this)) {
      /* Consume the intention once. Only the protected catalog may retry the
       * full scan, including before the first portfolio after Load. */
      OpexScheduleCatalogRetry(this);
      return true;
    }
    {
      sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.regen") : null;
      local date = AIDate.GetCurrentDate();
      local year = AIDate.GetYear(date);
      local modes = (this._projects != null) ? this._modeRegenTargets() : null;
      if (modes == null) {
        /* PO01C : seule la reconstruction COMPLETE est decoupee ; une regen par mode reste
         * synchrone comme au defaut (elle est courte). Demande coalescee, jamais empilee. */
        if (ASYNC_REGEN_ENABLED && this._projects != null) this._po01cPending = true;
        else this._doFullLayerRegen("reactive", year);
      } else if (modes.len() > 0) {
        this._doTargetedModeRegen(modes, "reactive", year);
      }
      if (sp != null) OpexSpanEnd(sp);
      return true;
    }
  }
  /* C77 defer ON : intercepter avant la garde historique regen_candidates et les retries.
   * scheduler_tasks : scan AIR <= 150000 ops/pas, publication au passage suivant,
   * ou apply apres scan/fallback ; bootstrap arme au cycle courant, mais aucun delai
   * calendaire maximal garanti (taille du catalogue et budget disponible variables).
   * 365 jours est une borne de securite, pas une mesure du rebuild : elle laisse aussi une
   * marge au timeout nominal du stock rail (180 jours, hors preparation C121).
   * Une seule date entiere, conservee au Save/Load et quand la raison du blocage change.
   * false rend la main au worker/fond dans CE tour ; aucun Sleep ni boucle de depilage. */
  if (intention.kind == "c77_build" || intention.kind == "c77_subsidy") {
    local deferPayload = intention.payload != null ? clone intention.payload : {};
    local deferDate = AIDate.GetCurrentDate();
    local blocked = this._projects == null || this._activeWorker != null;
    /* C77 defer 2 : conserver l'offre pendant l'annee AIR, sans prolonger sa vie.
     * AISubsidy.GetExpireDate est le dernier jour valide de l'offre non attribuee.
     * Ne plus reenfiler des ce jour : aucun chantier ne peut alors finir a temps.
     * Verifier aussi c77_build si l'offre expire apres son injection. */
    /* EB-14 : une intention de construction peut utiliser un projet deja
     * publie et revalide pendant que le scan RAIL finit les autres bandes.
     * L'absence de portefeuille / un autre worker restent bloquants, ainsi
     * que les subventions dont les contraintes temporelles sont distinctes. */
    if (ASYNC_REGEN_ENABLED
        && (this._po01cJob != null || this._po01cPending)
        && !(intention.kind == "c77_build"
            && this._projects != null && this._activeWorker == null))
      blocked = true;
    if (("subsidyId" in deferPayload) && deferPayload.subsidyId >= 0) {
      local deferSubId = deferPayload.subsidyId;
      if (!AISubsidy.IsValidSubsidy(deferSubId) || AISubsidy.IsAwarded(deferSubId)
          || deferDate >= AISubsidy.GetExpireDate(deferSubId)) return false;
      if (intention.kind == "c77_subsidy" && MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE)
        blocked = true;
    }
    /* Fin C77 defer 2. */
    if (blocked && !("c77DeferDate" in deferPayload)) deferPayload.c77DeferDate <- deferDate;
    if (("c77DeferDate" in deferPayload)
        && deferDate - deferPayload.c77DeferDate >= INTENT_MAX_DEFER_DAYS) {
      if (DECISION_LOG) OpexDecide("C77_INTENT_EXPIRE", "kind=" + intention.kind
          + " key=" + intention.key + " first=" + deferPayload.c77DeferDate + " date=" + deferDate
          + " projects_null=" + (this._projects == null ? 1 : 0)
          + " worker=" + (this._activeWorker != null ? this._activeWorker.kind : "none"));
      return false;
    }
    if (blocked) {
      this._enqueueReactive(intention.key, intention.kind, deferPayload);
      return false;
    }
  }
  /* C77 : un travailleur regen_candidates detient le droit d'ecriture sur le vivier jusqu'a la
   * fin de sa tranche, et un seul travailleur occupe le registre : une intention C77 qui en a
   * besoin (ou qui muterait le vivier en cours) attend en file sans en ecraser un autre. */
  if (this._activeWorker != null) {
    if (this._activeWorker.kind == "regen_candidates") {
      sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.defer") : null;
      this._enqueueReactive(intention.key, intention.kind, intention.payload);
      if (sp != null) OpexSpanEnd(sp);
      return false;
    }
    if (intention.kind == "c77_entity") {
      /* Si le travailleur actif est rail_search, executer la
       * regeneration ciblee de l'entite de facon synchrone au lieu d'attendre. */
      if (this._activeWorker.kind == "rail_search") {
        sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.c77_entity") : null;
        OpexRegenEntitySync(this, intention.payload);
        if (sp != null) OpexSpanEnd(sp);
        return true;
      }
      sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.defer") : null;
      this._enqueueReactive(intention.key, intention.kind, intention.payload);
      if (sp != null) OpexSpanEnd(sp);
      return false;
    }
  }
  if (intention.kind == "c77_entity") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.c77_entity") : null;
    this._activeWorker = { kind = "regen_candidates", state = intention.payload, ai = this };
    if (sp != null) OpexSpanEnd(sp);
    return true;
  }
  if (intention.kind == "c77_subsidy") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.c77_subsidy") : null;
    if (intention.payload != null && ("subsidyId" in intention.payload)) {
      local injected = this._injectSubsidyCandidate(intention.payload.subsidyId);
      /* Au rechargement, une intention c77_subsidy echoue si
       * this._projects == null. Re-enfiler au lieu de la perdre, avec un compteur de reports
       * (N=3 reports max pour laisser le temps au vivier d'etre reconstruit par la file de fond
       * sans risquer une boucle infinie de re-enfilage si le vivier tarde). */
      if (!injected && this._projects == null) {
        local retries = ("retries" in intention.payload) ? intention.payload.retries : 0;
        if (retries < 3) {
          local retryPayload = clone intention.payload;
          retryPayload.retries <- retries + 1;
          this._enqueueReactive(intention.key, intention.kind, retryPayload);
          if (sp != null) OpexSpanEnd(sp);
          return false;
        }
      }
    }
    if (sp != null) OpexSpanEnd(sp);
    return true;
  }
  if (intention.kind == "c77_build") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch.reactive.c77_build") : null;
    /* Au rechargement, une intention c77_build est perdue si
     * this._projects == null. Re-enfiler l'intention jusqu'a 3 fois (N=3) pour laisser la file
     * de fond reinitialiser le vivier, puis abandonner si le vivier n'est toujours pas disponible. */
    if (this._projects == null) {
      local payload = (intention.payload != null) ? clone intention.payload : {};
      local retries = ("retries" in payload) ? payload.retries : 0;
      if (retries < 3) {
        payload.retries <- retries + 1;
        this._enqueueReactive(intention.key, intention.kind, payload);
        if (sp != null) OpexSpanEnd(sp);
        return false;
      }
      if (sp != null) OpexSpanEnd(sp);
      return true;
    }
    if (this._portfolioInvalidated) {
      if (sp != null) OpexSpanEnd(sp);
      return true;
    }
    this._ensureSelection();
    /* Ne lancer la construction que si le premier projet finance
     * (this._projects.best[0]) touche l'entite de l'evenement (OpexProjectTouchesEntity ; pour
     * une subvention, le projet isSubsidy de ce subsidyId) ; sinon abandonner l'intention
     * (la passe normale decidera). */
    if (this._projects.best == null || this._projects.best.len() == 0) {
      if (sp != null) OpexSpanEnd(sp);
      return true;
    }
    OpexPromoteLiveDefensiveAir(this._projects, OpexAvailableCapital());
    local head = this._projects.best[0];
    local payload = intention.payload;
    local touches = false;
    if (payload != null) {
      if (("subsidyId" in payload) && payload.subsidyId >= 0) {
        /* OpexProjectTouchesEntity ne connait que villes et industries : tester le projet de subvention. */
        touches = head != null && ("payload" in head) && head.payload != null
            && ("isSubsidy" in head.payload) && head.payload.isSubsidy
            && ("subsidyId" in head.payload) && head.payload.subsidyId == payload.subsidyId;
      } else if (("entityKind" in payload) && ("entityId" in payload)
                 && payload.entityKind != null && payload.entityId >= 0) {
        touches = OpexProjectTouchesEntity(head, payload.entityKind, payload.entityId);
      }
    }
    if (!touches) {
      if (sp != null) OpexSpanEnd(sp);
      return true;
    }
    this._tryBuildProjects(AIDate.GetYear(AIDate.GetCurrentDate()));
    if (sp != null) OpexSpanEnd(sp);
    return true;
  }
  return true;
}

function OpexAI::_enqueueEntityRefresh(modes, entityKind = null, entityId = -1, buildAfter = false,
                                   reason = "event")
{
  if (modes == null) return false;
  local targeted = entityKind != null && entityId >= 0;
  local validModes = [];
  local key = targeted ? ("c77|" + entityKind + "|" + entityId) : ("c77|" + reason);
  foreach (mode in modes) {
    if (mode != "rail" && mode != "road" && mode != "air" && mode != "water") continue;
    validModes.append(mode);
    key += "|" + mode;
  }
  if (validModes.len() == 0) return false;
  local payload = {
    modes = validModes, cursor = 0, targeted = targeted,
    entityKind = entityKind, entityId = entityId,
    buildAfter = buildAfter,
    reason = reason,
  };
  this._enqueueReactive(key, "c77_entity", payload);
  return true;
}

/* Lot O 02. Filtre large pour la seule passe mensuelle V217, sans conserver
 * d'identifiant de gare. Si dManhattan < seuil, les deux points sont dans
 * des cellules voisines pour un cote >= seuil. Les quatre positions d'une
 * ligne comptent. Le tri des indices restitue l'ordre de _lines, doublons
 * compris. _tooClose reste seul juge des exemptions et des deux distances.
 * La surcharge PAX-HUB lit aussi les lignes AIR : repli integral dans ce cas. */
function OpexReuseHubSpatialGrid(owner)
{
  if ("_tooCloseBeforeHub" in owner || owner._lines == null) return null;
  local points = [];
  foreach (i, line in owner._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (!("originA" in line) || !("originB" in line) || !("stationA" in line) || !("stationB" in line))
      return null;
    foreach (tile in [line.originA, line.originB, line.stationA, line.stationB]) {
      if (typeof tile != "integer" || !AIMap.IsValidTile(tile)) return null;
      points.append({ tile = tile, index = i });
    }
  }
  local grid = OpexSpatialGrid();
  grid.Build(points, MIN_SEPARATION > ORIGIN_SEPARATION ? MIN_SEPARATION : ORIGIN_SEPARATION);
  return { grid = grid, points = points };
}

function OpexReuseHubPairTooClose(owner, view, c)
{
  if (!AIMap.IsValidTile(c.src) || !AIMap.IsValidTile(c.dst)) return owner._tooClose(c);
  local seen = {}, indices = [];
  foreach (tile in [c.src, c.dst]) {
    foreach (point in view.grid.GetCandidatesAt(tile)) {
      local index = view.points[point].index;
      if (index in seen) continue;
      seen.rawset(index, true);
      indices.append(index);
    }
  }
  indices.sort();
  local nearby = [];
  foreach (index in indices) nearby.append(owner._lines[index]);
  return owner._tooClose.call({ _lines = nearby }, c);
}

/* V217 : tresorerie oisive et vivier rail vide. Diag rail7273 du 16/10 (20 parties x 5 ans,
 * multimodal) : le vivier rail n'est regenere qu'a la reconstruction complete (~1 par an, en
 * janvier) et pour UN cargo fret ; il est vide 32-36 % du temps en 1972-73 alors que la caisse
 * depasse 500 kGBP des 1973. Appele en tete de chaque tour de file (la branche " regeneration
 * evitee " de la tache catalogue n'est presque jamais atteinte sous AIR_EFFICIENCY_RESELECT : smoke
 * du 16/10). Au plus une fois par mois, seul le rail est regenere sur le
 * cargo fret suivant (rotation rail V217, sans la route), quand moins de
 * V217_POOL_MIN candidats rail du portefeuille peuvent demarrer (ni abandonnes ni trop
 * proches). Jamais pendant les deux premieres annees : le rail y prend le capital de l'AIR
 * (porte A V149 du 13/10). Ce remplissage ne regenere pas les voyageurs rail. */
function OpexAI::_refillRailFromAirHubs()
{
  if (this._projects == null || this._catalog == null) return;
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date);
  local ym = year * 12 + AIDate.GetMonth(date);
  if (REUSE_HUB_LAST_MONTH == ym) return;
  REUSE_HUB_LAST_MONTH = ym;
  if (year < OPEX_START_YEAR + 2) return;
  if (!("candidateGroups" in this._projects) || this._projects.candidateGroups == null) return;
  local cash = OpexAvailableCapital();
  if (cash <= REUSE_HUB_IDLE_CASH_MIN) {
    if (DECISION_LOG) OpexDecide("V217_RAIL_SKIP", "month=" + ym + " reason=cash cash=" + cash);
    return;
  }
  local startable = 0;
  foreach (key, list in this._projects.candidateGroups) {
    foreach (project in list) {
      if (project == null || project.mode != "rail" || !("payload" in project) || project.payload == null) continue;
      local c = project.payload;
      if (this._abandonedPairs != null && (OpexAbandonedPairKey(c) in this._abandonedPairs)) continue;
      local close = this._tooClose(c);
      if (close.hard >= 0 || close.blocking >= 0) continue;
      startable++;
      if (startable >= REUSE_HUB_POOL_MIN) {
        if (DECISION_LOG) OpexDecide("V217_RAIL_SKIP", "month=" + ym + " reason=pool cash=" + cash);
        return;
      }
    }
  }
  local freightCargos = OpexFreightCargoOrder(this._catalog);
  if (freightCargos.len() == 0) return;
  local nextCargo = 0;
  if (this._lastFreightCargo >= 0) {
    for (local i = 0; i < freightCargos.len(); i++) {
      if (freightCargos[i] == this._lastFreightCargo) {
        nextCargo = (i + 1) % freightCargos.len();
        break;
      }
    }
  }
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  /* La reconstruction AIR du catalogue est presque toujours en cours (smoke du 16/10) : elle
   * travaille sur son propre etat et ne lit que le catalogue, les lignes et les abandons. Ne pas
   * rafraichir le catalogue ici (son curseur parcourt les villes) ; le catalogue du jour suffit,
   * comme pour la regeneration V149. */
  this._pruneAbandonedPairs(date);
  this._projects.rawset("freightCargo", freightCargos[nextCargo]);
  REUSE_HUB_REGEN_NO_PAX = true;
  local v269Relaxed = false;
  if (RAIL_LATE_RELAX_YEARS > 0) {
    /* V269 : vivier vide et caisse oisive, N ans apres le depart. */
    RAIL_LATE_RELAX_TRIGGERED = year >= OPEX_START_YEAR + RAIL_LATE_RELAX_YEARS && cash >= RAIL_LATE_RELAX_MIN_CASH;
    if (RAIL_LATE_RELAX_TRIGGERED && !RAIL_LATE_RELAX_ACTIVE) {
      RAIL_LATE_RELAX_ACTIVE = true;
      /* V178/V179 sont figes a 1 depuis V263b : plus rien a activer ici. */
      if (DECISION_LOG) OpexDecide("V269", "action=on month=" + ym + " cash=" + cash);
    }
    v269Relaxed = RAIL_LATE_RELAX_TRIGGERED;
  }
  this._projects = OpexRegenerateModeProjects(this._projects, this._catalog, this._budget,
      this._lines, this._abandonedPairs, "rail", null, null, -1);
  REUSE_HUB_REGEN_NO_PAX = false;
  if (RAIL_LATE_RELAX_YEARS > 0) RAIL_LATE_RELAX_TRIGGERED = false;
  if (("freightCargo" in this._projects) && this._projects.freightCargo != null) {
    this._lastFreightCargo = this._projects.freightCargo;
  }
  this._ranked = this._projects.rail;
  if (mark != null) {
    local ops = OpexOpsMeasureEnd(mark);
    local n = (this._projects.rail != null && ("candidates" in this._projects.rail)
        && this._projects.rail.candidates != null) ? this._projects.rail.candidates.len() : -1;
    local cargo = (("freightCargo" in this._projects) && this._projects.freightCargo != null)
        ? AICargo.GetCargoLabel(this._projects.freightCargo) : "all";
    local v269Suffix = (RAIL_LATE_RELAX_YEARS > 0) ? (" v269=" + (v269Relaxed ? 1 : 0)) : "";
    OpexDecide("V217_RAIL_REFILL", "month=" + ym + " cash=" + cash + " startable=" + startable
        + " cargo=" + cargo + " candidates=" + n + " ops=" + ops + v269Suffix);
  }
}

function OpexAI::_refreshModeCatalogNow(mode)
{
  if (this._catalog == null) return;
  this._catalog.year = AIDate.GetYear(AIDate.GetCurrentDate());
  local sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.cargos") : null;
  this._catalog._refreshCargos();
  if (sp != null) OpexSpanEnd(sp);
  if (mode == "air") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.towns") : null;
    this._catalog._refreshTowns();
    if (sp != null) OpexSpanEnd(sp);
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.air") : null;
    this._catalog._refreshAir();
    if (sp != null) OpexSpanEnd(sp);
  } else if (mode == "rail") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.towns") : null;
    this._catalog._refreshTowns();
    if (sp != null) OpexSpanEnd(sp);
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.industries") : null;
    this._catalog._refreshIndustries();
    if (sp != null) OpexSpanEnd(sp);
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.rail") : null;
    this._catalog._refreshRail();
    if (sp != null) OpexSpanEnd(sp);
  } else if (mode == "road") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.towns") : null;
    this._catalog._refreshTowns();
    if (sp != null) OpexSpanEnd(sp);
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.industries") : null;
    this._catalog._refreshIndustries();
    if (sp != null) OpexSpanEnd(sp);
    if (ROAD_BUILD_ENABLED) {
      sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.road") : null;
      this._catalog._refreshRoad();
      if (sp != null) OpexSpanEnd(sp);
    }
  } else if (mode == "water") {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.towns") : null;
    this._catalog._refreshTowns();
    if (sp != null) OpexSpanEnd(sp);
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.water") : null;
    this._catalog._refreshWater();
    if (sp != null) OpexSpanEnd(sp);
  }
  if (this._recomputeEpochBounds) {
    sp = PROBE_SPAN_TRACE ? OpexSpanBegin("catalog.refresh.bounds") : null;
    OpexRefreshEpochBounds(this._catalog);
    if (sp != null) OpexSpanEnd(sp);
    this._recomputeEpochBounds = false;
  }
}

function OpexAI::_injectSubsidyCandidate(subId)
{
  if (this._projects == null
      || !(("candidateGroups" in this._projects)) || this._projects.candidateGroups == null) return false;
  /* Annee AIR seule : les candidats de subvention sont tous routiers. L'offre
   * reste suivie et la regeneration complete d'apres l'annee la recree. */
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) return false;
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  foreach (key, entry in this._projects.candidateGroups) {
    local list = (typeof entry == "array") ? entry : [entry];
    foreach (project in list) {
      if (!OpexProjectTouchesEntity(project, "subsidy", subId)) {
        OpexProjectRememberAll(winners, project, scratch);
      }
    }
  }
  local candidates = OpexGenerateSubsidyCandidates(this._catalog, this._lines,
      this._activeSubsidies, {}, this._abandonedPairs);
  foreach (candidate in candidates) {
    if (!(("subsidyId" in candidate)) || candidate.subsidyId != subId) continue;
    local project = OpexProjectFromCandidate(candidate);
    if (project != null) OpexProjectRememberAll(winners, project, scratch);
  }
  this._projects.candidateGroups = winners;
  OpexProjectsRecountGroups(this._projects);
  this._projects = OpexReselectProjects(
      this._projects, OpexAvailableCapital(), this._abandonedPairs, this._lines);
  this._ranked = this._projects.rail;
  local buildPayload = { reason = "subsidy_offer" };
  buildPayload.subsidyId <- subId;
  buildPayload.entityKind <- "subsidy";
  buildPayload.entityId <- subId;
  this._enqueueReactive("c77|build|subsidy|" + subId, "c77_build", buildPayload);
  return true;
}

/* BOUCLE ORDONNANCEE C80 :
 * Arbitre les intentions, le travailleur actif et la file de fond.
 * (a) Evenements : traites dans main.nut par this._processEvents() a chaque iteration (inchange).
 * (b) Une intention reactive si la file reactive n'est pas vide.
 * (c) Une tranche du travailleur actif s'il y en a un.
 * (d) Sinon la file de fond, y compris l'avancee de la recherche rail.
 *
 * ANTI-FAMINE (Contrat 18_orchestrateur_double_registre.md S3.1.3) : aucune limite N_max
 * n'est implementee. Les intentions et les travailleurs non rail peuvent reporter la file
 * de fond ; leur coalescence et leur terminaison ne sont pas une mesure de sa latence.
 */
function OpexAI::_runOrchestratorTick()
{
  OpexCityFeederObserve(this._lines, this._catalog, this);
  /* EB-14 : lancer une seule passe RAIL privee apres le premier portefeuille.
   * La regeneration initiale a deja acquitte C76 : la demande doit donc
   * partir du tick suivant, sinon elle serait effacee par l'acquittement.
   * Bit 4 (republier d'abord) l'emporte sur le bit 1 la ou ils s'opposent :
   * la valeur 5 lance la passe meme si le portefeuille contient deja du rail. */
  if (ASYNC_REGEN_ENABLED && MODE_RAIL
      && !ASYNC_INITIAL_RAIL_JOB && this._projects != null
      && this._c76Revisions != null && this._c76AckRevisions != null) {
    ASYNC_INITIAL_RAIL_JOB = true;
    if ((RAIL_BAND_GATE_MASK & (4 | 8)) == 0
        && (RAIL_BAND_GATE_MASK & 1) != 0 && OpexProjectsHasMode(this._projects, "rail")) {
      if (DECISION_LOG) OpexDecide("EB14_START", "mode=rail reason=skip_existing_pool");
    } else {
      this._bumpLayerRevision("rail");
      this._po01cPending = true;
      if ((RAIL_BAND_GATE_MASK & (4 | 8)) != 0) {
        this._eb14RepublishWait = true;
        this._eb14RepublishSince = AIDate.GetCurrentDate();
      }
      if (DECISION_LOG) OpexDecide("EB14_START", "mode=rail reason=first_portfolio");
    }
  }
  OpexLongGoodsTick(this);
  /* Shared by normal and profiled loops; once per tick, before other workers
   * consume the remaining opcodes. No queue entry and no work while idle. */
  if (ASYNC_REGEN_ENABLED && (this._po01cPending || this._po01cJob != null || OpexAsyncHasDeferredModeDue())) OpexAsyncRegenStep(this);
  this._railWorkerSteppedThisTick = false;

  /* RAIL-LONG v2 : terminer une transaction de quais meme si le reglage a
   * ete desactive apres Load. Hors pending, chemin OFF et mode 1 identiques. */
  if (this._railLongV2Pending != null) OpexRailLongStep(this);

  /* Une revision V257 par passage, hors transaction V284 ou RAIL-LONG. */
  OpexRailGrowTick(this);
  if (this._railLongV2Pending == null && !OpexRailGrowBusy(this)) this._locoReplaceReactiveStep();

  // (b) Intention reactive
  if (this._hasReactiveIntentions()) {
    local intention = this._popReactive();
    if (intention != null) {
      if (LEDGER_PASS_CLOCK_ENABLED) {
        local c39DateBefore = AIDate.GetCurrentDate();
        local mark = OpexOpsMeasureBegin();
        local dispatched = OpexTraceDispatchReactive(this, intention);
        local ops = OpexOpsMeasureEnd(mark);
        local passDays = AIDate.GetCurrentDate() - c39DateBefore;
        local passTicks = AIController.GetTick() - mark.tick;
        local kind = (("kind" in intention) && intention.kind != null) ? intention.kind : "unknown";
        this._recordPassClockLedger("reactive|" + kind, passDays, passTicks, ops, 0, 0, 0);
        if (dispatched) return true;
      } else {
        if (OpexTraceDispatchReactive(this, intention)) return true;
      }
    }
  }

  // (c) Tranche du travailleur actif s'il y en a un
  if (this._activeWorker != null) {
    if (this._activeWorker.kind == "rail_search") {
      /* Ordre d'aujourd'hui (_runNextTask) : l'extension rail avance AVANT la tranche A*. */
      if (this._railExpansion != null) this._continueRailExpansion();
      this._railWorkerSteppedThisTick = true;
      local opsBudget = AIController.GetOpsTillSuspend();
      local deadlineTick = OPEX_TICK_NEVER;
      local outcome = OpexTraceWorkerStep(this._activeWorker, opsBudget, deadlineTick);
      if (outcome == "done" || outcome == "cancelled") {
        this._activeWorker = null;
      }
      /* C39.6 : la tranche rail_search est deja reinjectee via _railWorkerSteppedThisTick et
       * _c41RailSliceLastOps / _c39PassClockSlice* dans scheduler.nut ; ne pas enregistrer
       * worker|rail_search pour eviter la double imputation. */
      // ORDRE PRESERVE (Contrat C80 tranche 1 S3) :
      // Apres la tranche du travailleur rail, on enchaine avec la file de fond
      // dans le MEME tick (pas de return true ici).
    } else if (this._activeWorker.kind == "rail_stock") {
      if (this._railExpansion != null) this._continueRailExpansion();
      this._railWorkerSteppedThisTick = true;
      local opsBudget = AIController.GetOpsTillSuspend();
      local deadlineTick = OPEX_TICK_NEVER;
      local outcome = null;
      if (LEDGER_PASS_CLOCK_ENABLED) {
        // Le stock peut ceder la main sans avancer A*. La file voit le travailleur
        // comme deja passe et ne remet donc pas ces deux mesures a zero.
        this._c41RailSliceLastOps = -1;
        this._c39PassClockSliceDays = -1;
        this._c39PassClockSliceTicks = -1;
        this._c39PassClockSliceOps = -1;
        local c39DateBefore = AIDate.GetCurrentDate();
        local mark = OpexOpsMeasureBegin();
        outcome = OpexTraceWorkerStep(this._activeWorker, opsBudget, deadlineTick);
        local ops = OpexOpsMeasureEnd(mark);
        local passDays = AIDate.GetCurrentDate() - c39DateBefore;
        local passTicks = AIController.GetTick() - mark.tick;
        this._recordPassClockLedger("worker|rail_stock", passDays, passTicks, ops, 0, 0, 0);
      } else {
        outcome = OpexTraceWorkerStep(this._activeWorker, opsBudget, deadlineTick);
      }
      if (outcome == "done" || outcome == "cancelled") {
        this._activeWorker = null;
        /* Pas d'enchainement ici : _startRailStockSearch est synchrone
         * (OpexPrepareRailRoute) et cette etape precede la file projects.
         * Le candidat suivant part dans _c121RailPrepAfterProjectsPass,
         * apres que l'AIR a eu la passe. */
      }
    } else {
      local opsBudget = AIController.GetOpsTillSuspend();
      local deadlineTick = AIController.GetTick() + BUILD_TICK_MARGIN;
      local outcome = null;
      if (LEDGER_PASS_CLOCK_ENABLED) {
        local workerKind = this._activeWorker.kind;
        local c39DateBefore = AIDate.GetCurrentDate();
        local mark = OpexOpsMeasureBegin();
        outcome = OpexTraceWorkerStep(this._activeWorker, opsBudget, deadlineTick);
        local ops = OpexOpsMeasureEnd(mark);
        local passDays = AIDate.GetCurrentDate() - c39DateBefore;
        local passTicks = AIController.GetTick() - mark.tick;
        this._recordPassClockLedger("worker|" + workerKind, passDays, passTicks, ops, 0, 0, 0);
      } else {
        outcome = OpexTraceWorkerStep(this._activeWorker, opsBudget, deadlineTick);
      }
      if (outcome == "done" || outcome == "cancelled") {
        this._activeWorker = null;
      }
      return true;
    }
  }

  // (d) Sinon file de fond = appel existant.
  /* Bit 4 : ne pas ceder ce tick a un rail deja finance avant qu'une bande
   * ait republie. Le yield null de bande et _po01cLastTick font le relais. */
  if (OpexAsyncRepublishHoldsBuild(this)) return true;
  return this._runBackgroundQueue();
}

/* ============================================================================
 * 4. C76 Etape 2 / C80 Tranche 3 : Revisions reelles et regeneration ciblee
 * ============================================================================ */

function OpexAI::_bumpLayerRevision(layer, isEvent = false)
{
  if (this._c76Revisions == null) return;
  if (layer == "towns") {
    this._c76Revisions.towns++;
  } else if (layer == "industries") {
    this._c76Revisions.industries++;
  } else if (layer == "lines") {
    // Close each structural edit before another can start. Vehicle updates
    // also bump C76, but already have the correct array and need no scan.
    local cache = ("_saveProjection" in this) ? this._saveProjection : null;
    if (cache == null && ("_refreshSaveProjection" in this) && this._saveProjectionPrev == null) {
      // Crossing the threshold in a batch must not wait for the next loop.
      this._refreshSaveProjection();
      cache = this._saveProjection;
    }
    if (cache != null && ("list" in cache)) {
      if (cache.removing != null || cache.list.len() != this._lines.len()) {
        this._refreshSaveProjection();
        cache = this._saveProjection;
      }
      if (cache != null) cache.bumping = true;
    }
    this._c76Revisions.lines++;
    if (cache != null && ("list" in cache)) {
      cache.rev = this._c76Revisions.lines;
      cache.bumping = false;
    }
    OpexAirCatalogRefreshStations(this._lines);
  } else if (layer == "engines.rail" || layer == "rail") {
    this._c76Revisions.engines.rail++;
    // Seule la demande initiale utilise cet alias. Ne jamais combler
    // un retard reel, meme si le moteur est arrive avant la demande.
    if (layer == "rail" && !isEvent && CATALOG_EARLY_LAYERS != null) {
      local ack = CATALOG_EARLY_LAYERS.ack;
      if ("engines.rail" in ack && ack["engines.rail"] == this._c76Revisions.engines.rail - 1)
        ack["engines.rail"]++;
    }
  } else if (layer == "engines.road" || layer == "road") {
    this._c76Revisions.engines.road++;
  } else if (layer == "engines.air" || layer == "air") {
    this._c76Revisions.engines.air++;
  } else if (layer == "engines.water" || layer == "water") {
    this._c76Revisions.engines.water++;
  }

  // Evenement externe : enfiler une intention reactive de cle "regen" (coalescee)
  if (isEvent) {
    this._enqueueReactive("regen", "regen", null);
  }
}

function OpexAI::_getLayerRevision(layer)
{
  if (this._c76Revisions == null) return 0;
  if (layer == "towns") return this._c76Revisions.towns;
  if (layer == "industries") return this._c76Revisions.industries;
  if (layer == "lines") return this._c76Revisions.lines;
  if (layer == "engines.rail") return this._c76Revisions.engines.rail;
  if (layer == "engines.road") return this._c76Revisions.engines.road;
  if (layer == "engines.air") return this._c76Revisions.engines.air;
  if (layer == "engines.water") return this._c76Revisions.engines.water;
  return 0;
}

function OpexAI::_getModeLayerDeps(mode)
{
  // Matrice mode <- couches selon contrat 18_orchestrateur_double_registre.md S5.2
  if (mode == "air") return ["towns", "engines.air", "lines"];
  if (mode == "rail_pax") return ["towns", "engines.rail", "lines"];
  if (mode == "rail_freight") return ["industries", "engines.rail", "lines"];
  if (mode == "road_pax") return ["towns", "engines.road", "lines"];
  if (mode == "road_freight") return ["industries", "engines.road", "lines"];
  if (mode == "water") return ["towns", "engines.water", "lines"];
  if (mode == "fleet") return ["lines", "engines.rail", "engines.road", "engines.air", "engines.water"];
  if (mode == "rail") return ["towns", "industries", "engines.rail", "lines"];
  if (mode == "road") return ["towns", "industries", "engines.road", "lines"];
  return [];
}

function OpexAI::_modeNeedsRegen(mode)
{
  if (this._c76Revisions == null) return true;
  local deps = this._getModeLayerDeps(mode);
  local consumed = (mode in this._c76ModeConsumed) ? this._c76ModeConsumed[mode] : {};
  foreach (layer in deps) {
    local cur = this._getLayerRevision(layer);
    local ack = (layer in consumed) ? consumed[layer] : -1;
    if (cur > ack) return true;
  }
  return false;
}

function OpexAI::_anyLayerChanged()
{
  if (CANDIDATE_SLICES_MODE > 0 && !OpexHasPendingCandidateSlices()) {
    if (MODE_RAIL && this._modeNeedsRegen("rail")) return true;
    if (MODE_ROAD && this._modeNeedsRegen("road")) return true;
  }
  local r = this._c76Revisions, a = this._c76AckRevisions;
  if (r == null || a == null) return false;
  if (r.towns > a.towns) return true;
  if (r.industries > a.industries) return true;
  if (r.lines > a.lines && !OpexAsyncOnlyDeferredModesDirty(this)) return true;
  local engines = r.engines, ack = a.engines;
  if (engines.rail > ack.rail) return true;
  if (engines.road > ack.road) return true;
  if (engines.air > ack.air) return true;
  if (engines.water > ack.water) return true;
  return false;
}

/* C76 et AC06 datent les memes viviers. Le producteur V276 acquitte
 * lui-meme ses modes differes au moment de leur publication effective. */
function OpexAsyncAckEnabledUnslicedModes()
{
  local now = AIDate.GetCurrentDate();
  local completed = [];
  foreach (mode in ["air", "rail", "road", "water", "fleet"]) {
    if (!OpexAsyncRegenModeEnabled(mode)) continue;
    if (CANDIDATE_SLICES_MODE > 0 && OpexIsSlicedCandidateMode(mode)) continue;
    if (mode in ASYNC_LAST_PUBLISH_DATE) ASYNC_LAST_PUBLISH_DATE[mode] = now;
    if (mode in ASYNC_DEFER_SINCE_DATE) completed.append(mode);
  }
  OpexAsyncClearModeDefer(completed);
}

function OpexAI::_acknowledgeAllLayers()
{
  if (ASYNC_REGEN_ENABLED) this._po01cLineState = OpexAsyncCaptureLineState(this._lines);
  if (this._c76Revisions == null) return;
  if (this._c76AckRevisions == null) {
    this._c76AckRevisions = {
      towns = 0, industries = 0, lines = 0,
      engines = { rail = 0, road = 0, air = 0, water = 0 }
    };
  }
  this._c76AckRevisions.towns = this._c76Revisions.towns;
  this._c76AckRevisions.industries = this._c76Revisions.industries;
  this._c76AckRevisions.lines = this._c76Revisions.lines;
  this._c76AckRevisions.engines.rail = this._c76Revisions.engines.rail;
  this._c76AckRevisions.engines.road = this._c76Revisions.engines.road;
  this._c76AckRevisions.engines.air = this._c76Revisions.engines.air;
  this._c76AckRevisions.engines.water = this._c76Revisions.engines.water;

  local modes = ["air", "rail_pax", "rail_freight", "road_pax", "road_freight", "water", "fleet", "rail", "road"];
  foreach (mode in modes) {
    if (CANDIDATE_SLICES_MODE > 0 && OpexIsSlicedCandidateMode(mode)) continue;
    local deps = this._getModeLayerDeps(mode);
    if (!(mode in this._c76ModeConsumed)) this._c76ModeConsumed.rawset(mode, {});
    local sumRev = 0;
    foreach (layer in deps) {
      local rev = this._getLayerRevision(layer);
      this._c76ModeConsumed[mode].rawset(layer, rev);
      sumRev += rev;
    }
    this._c76ModeConsumedRevision.rawset(mode, sumRev);
  }
  OpexAsyncAckEnabledUnslicedModes();
}

/* AC06 v2 adopte : la photographie C78 ne conserve que les sept compteurs
 * de revision, sans serialiser les structures Save/Load des neuf modes. */
function OpexCaptureLayerRevisions(owner)
{
  local current = owner._c76Revisions;
  return {
    towns = current.towns,
    industries = current.industries,
    lines = current.lines,
    engines_rail = current.engines.rail,
    engines_road = current.engines.road,
    engines_air = current.engines.air,
    engines_water = current.engines.water,
  };
}

/* Versions des couches couvertes au DEBUT du scan, pas a la publication.
 * La version v2 garde ce selecteur ; ne pas importer la table v3 rejetee. */
function OpexGetSnapshotLayerRev(snapshot, layer)
{
  if (layer == "towns") return snapshot.towns;
  if (layer == "industries") return snapshot.industries;
  if (layer == "lines") return snapshot.lines;
  if (layer == "engines.rail") return snapshot.engines_rail;
  if (layer == "engines.road") return snapshot.engines_road;
  if (layer == "engines.air") return snapshot.engines_air;
  if (layer == "engines.water") return snapshot.engines_water;
  return 0;
}

function OpexAckLayerSnapshot(owner, snapshot)
{
  if (owner == null || snapshot == null || owner._c76Revisions == null) return;
  local ack = owner._c76AckRevisions;
  if (ack == null) return;
  if (snapshot.towns > ack.towns) ack.towns = snapshot.towns;
  if (snapshot.industries > ack.industries) ack.industries = snapshot.industries;
  if (snapshot.lines > ack.lines) ack.lines = snapshot.lines;
  if (snapshot.engines_rail > ack.engines.rail) ack.engines.rail = snapshot.engines_rail;
  if (snapshot.engines_road > ack.engines.road) ack.engines.road = snapshot.engines_road;
  if (snapshot.engines_air > ack.engines.air) ack.engines.air = snapshot.engines_air;
  if (snapshot.engines_water > ack.engines.water) ack.engines.water = snapshot.engines_water;

  local modes = ["air", "rail_pax", "rail_freight", "road_pax", "road_freight",
      "water", "fleet", "rail", "road"];
  foreach (mode in modes) {
    if (CANDIDATE_SLICES_MODE > 0 && OpexIsSlicedCandidateMode(mode)) continue;
    local deps = owner._getModeLayerDeps(mode);
    if (!(mode in owner._c76ModeConsumed))
      owner._c76ModeConsumed.rawset(mode, {});
    local consumed = owner._c76ModeConsumed[mode];
    local sumRev = 0;
    foreach (layer in deps) {
      local covered = OpexGetSnapshotLayerRev(snapshot, layer);
      local previous = layer in consumed ? consumed[layer] : 0;
      local rev = covered > previous ? covered : previous;
      consumed.rawset(layer, rev);
      sumRev += rev;
    }
    owner._c76ModeConsumedRevision.rawset(mode, sumRev);
  }
  OpexAsyncAckEnabledUnslicedModes();
}

function OpexAI::_doFullLayerRegen(reason, year)
{
  local po01cMark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local po01cDate = DECISION_LOG ? AIDate.GetCurrentDate() : 0;
  local date = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(date);
  /* Meme unite que _dispatchCatalog : filet annuel, la variable porte l'annee. */
  local curQuarter = year;

  this._lastCatalogMonth = ym;
  this._pruneAbandonedPairs(date);

  if (PORTFOLIO_REFRESH_PROBE) {
    local refreshMark = OpexOpsMeasureBegin();
    this._catalog.refresh(this._budget, year);
    PORTFOLIO_REFRESH_PROBE_REFRESH_OPS += OpexOpsMeasureEnd(refreshMark);
    PORTFOLIO_REFRESH_PROBE_REFRESH_COUNT++;
  } else {
    this._catalog.refresh(this._budget, year);
  }
  if (CATALOG_EARLY_LAYERS != null) OpexCatalogReadComplete(this);

  local fleetPlan = null;
  {
    fleetPlan = [];
    this._resizeAirFleets(AIDate.GetYear(date), fleetPlan);
  }

  if (this._recomputeEpochBounds) {
    OpexRefreshEpochBounds(this._catalog);
    this._recomputeEpochBounds = false;
  }

  local c76Mark = PROBE_POOL_INVALIDATION ? OpexOpsMeasureBegin() : null;
  this._rebuildProjects(fleetPlan);
  if (PROBE_POOL_INVALIDATION) {
    local c76Ops = OpexOpsMeasureEnd(c76Mark);
    /* Conversion historique de sonde : 186000 opcodes par jour et arrondi a la moitie
     * (93000), non recales sur le budget moteur ou les ticks IA par jour courants.
     * Meme approximation dans _c80DoModeRegen (revue 07/12, rapport 03, P3-5). */
    local c76Days = (c76Ops + 93000) / 186000;
    this._recordLayerRegenMetric("full", c76Ops, c76Days, year, reason);
  }

  this._acknowledgeAllLayers();
  this._c76LastRegenQuarter = curQuarter;
  this._c76ForceReloadRegen = false;
  if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=lower site=do_full_layer_regen was=" + (this._portfolioInvalidated ? 1 : 0));
  this._portfolioInvalidated = false;

  if (PROBE_PROJECTS_CADENCE) this._stampProjectsFinanceable();
  if (this._catalog != null && this._catalog.bounds != null) {
    local b = this._catalog.bounds;
    OpexSign(AIMap.GetTileIndex(1, 2), "EB|" + b.roadMin + "|" + b.railMin
             + "|" + b.railAirOverlapMin + "|" + b.railMax);
  }

  this._logStalenessRefresh(reason);
  this._ranked = this._projects.rail;

  if (PORTFOLIO_LOG) {
    if (this._projects != null && this._projects.best != null && this._projects.best.len() > 0) {
      OpexLogPortfolioRank(this._projects);
    } else if (DECISION_LOG) {
      local cBudget = (this._projects != null) ? this._projects.capitalBudget : 0;
      OpexDecide("PORTFOLIO_EMPTY", "budget=" + cBudget);
    }
  }

  local anchor = AIMap.GetTileIndex(1, 1);
  local yy = year % 100;
  OpexSign(anchor, "IG|" + yy + "|" + this._projects.stats.modeCandidates + "|"
           + this._projects.stats.odProjects + "|" + this._projects.stats.budgetSelected
           + "|" + (this._projects.stats.knapsackExact ? 0 : 1)
           + "|" + this._budget.nested + "|" + (this._projects.stats.selectionOpcodes / 1000));
  OpexSign(anchor, "IB|" + yy + "|" + this._projects.capitalBudget + "|"
           + this._projects.stats.selectedCapital + "|B0");
  if (DECISION_LOG) OpexDecide("PO01C_SYNC", "reason=" + reason
      + " ops=" + OpexOpsMeasureEnd(po01cMark)
      + " ticks=" + (AIController.GetTick() - po01cMark.tick)
      + " days=" + (AIDate.GetCurrentDate() - po01cDate));
}

/* C80 tranche 4 : modes a regenerer quand seules des couches locales ont change.
 * null = regeneration complete requise (villes, lignes ou moteurs aeriens ont change : l'avion,
 * la moitie du cout d'une passe, et tous les modes en dependent) ; tableau vide = rien a faire.
 * Les industries ne nourrissent que le fret rail et route (l'eau ne planifie que des passagers). */
function OpexAI::_modeRegenTargets()
{
  if (this._c76Revisions == null || this._c76AckRevisions == null) return null;
  local r = this._c76Revisions;
  local a = this._c76AckRevisions;
  local linesChanged = r.lines > a.lines && !OpexAsyncOnlyDeferredModesDirty(this);
  if (r.towns > a.towns || linesChanged || r.engines.air > a.engines.air) return null;
  local rail = r.industries > a.industries || r.engines.rail > a.engines.rail
      || (CANDIDATE_SLICES_MODE > 0 && MODE_RAIL && this._modeNeedsRegen("rail"));
  local road = r.industries > a.industries || r.engines.road > a.engines.road
      || (CANDIDATE_SLICES_MODE > 0 && MODE_ROAD && this._modeNeedsRegen("road"));
  local modes = [];
  if (rail) modes.append("rail");
  if (road) modes.append("road");
  if (r.engines.water > a.engines.water) modes.append("water");
  return modes;
}

/* Regenere les seuls modes donnes, puis acquitte les couches qu'ils consomment : industries et
 * moteurs rail/route/eau (aucun autre mode n'en depend, `_c76GetModeDeps`). Ne touche ni au filet
 * annuel ni a la rotation du cargo fret, qui restent portes par la regeneration complete. */
function OpexAI::_doTargetedModeRegen(modes, reason, year)
{
  local mark = PROBE_POOL_INVALIDATION ? OpexOpsMeasureBegin() : null;
  this._pruneAbandonedPairs(AIDate.GetCurrentDate());
  foreach (mode in modes) {
    this._refreshModeCatalogNow(mode);
    this._projects = OpexRegenerateModeProjects(this._projects, this._catalog, this._budget,
        this._lines, this._abandonedPairs, mode, null, null, -1);
  }
  if (this._projects != null) this._ranked = this._projects.rail;
  if (PROBE_POOL_INVALIDATION) {
    local ops = OpexOpsMeasureEnd(mark);
    local label = reason;
    foreach (mode in modes) label += "_" + mode;
    this._recordLayerRegenMetric("mode", ops, (ops + 93000) / 186000, year, label);
  }
  local r = this._c76Revisions;
  local a = this._c76AckRevisions;
  a.industries = r.industries;
  a.engines.rail = r.engines.rail;
  a.engines.road = r.engines.road;
  a.engines.water = r.engines.water;
  foreach (mode, layers in this._c76ModeConsumed) {
    if (CANDIDATE_SLICES_MODE > 0 && OpexIsSlicedCandidateMode(mode)) continue;
    // Memes quatre revisions que ci-dessus. Ne pas recreer la liste ni
    // resoudre le nom de couche pour chaque consommateur et chaque alias.
    if ("industries" in layers) layers.industries = r.industries;
    if ("engines.rail" in layers) layers["engines.rail"] = r.engines.rail;
    if ("engines.road" in layers) layers["engines.road"] = r.engines.road;
    if ("engines.water" in layers) layers["engines.water"] = r.engines.water;
  }
  local completed = [];
  local now = AIDate.GetCurrentDate();
  foreach (mode in modes) {
    // V276 scheduled a producer; it has not published its output yet.
    if (CANDIDATE_SLICES_MODE > 0 && OpexIsSlicedCandidateMode(mode)) continue;
    if (mode in ASYNC_LAST_PUBLISH_DATE) ASYNC_LAST_PUBLISH_DATE[mode] = now;
    completed.append(mode);
  }
  OpexAsyncClearModeDefer(completed);
}

function OpexAI::_saveLayerRevisions()
{
  local consumedCopy = {};
  if (this._c76ModeConsumed != null) {
    foreach (mode, layers in this._c76ModeConsumed) {
      local mTable = {};
      if (typeof layers == "table") {
        foreach (layer, rev in layers) {
          mTable.rawset(layer, rev);
        }
      }
      consumedCopy.rawset(mode, mTable);
    }
  }

  local consumedRevCopy = {};
  if (this._c76ModeConsumedRevision != null) {
    foreach (mode, rev in this._c76ModeConsumedRevision) {
      consumedRevCopy.rawset(mode, rev);
    }
  }

  return {
    towns = this._c76Revisions.towns,
    industries = this._c76Revisions.industries,
    lines = this._c76Revisions.lines,
    engines_rail = this._c76Revisions.engines.rail,
    engines_road = this._c76Revisions.engines.road,
    engines_air = this._c76Revisions.engines.air,
    engines_water = this._c76Revisions.engines.water,

    ack_towns = this._c76AckRevisions.towns,
    ack_industries = this._c76AckRevisions.industries,
    ack_lines = this._c76AckRevisions.lines,
    ack_engines_rail = this._c76AckRevisions.engines.rail,
    ack_engines_road = this._c76AckRevisions.engines.road,
    ack_engines_air = this._c76AckRevisions.engines.air,
    ack_engines_water = this._c76AckRevisions.engines.water,

    modeConsumed = consumedCopy,
    modeConsumedRev = consumedRevCopy,
    lastRegenQuarter = this._c76LastRegenQuarter
  };
}

function OpexAI::_loadLayerRevisions(data)
{
  if (data == null || typeof data != "table") return;
  if ("towns" in data) this._c76Revisions.towns = data.towns;
  if ("industries" in data) this._c76Revisions.industries = data.industries;
  if ("lines" in data) this._c76Revisions.lines = data.lines;
  if ("engines_rail" in data) this._c76Revisions.engines.rail = data.engines_rail;
  if ("engines_road" in data) this._c76Revisions.engines.road = data.engines_road;
  if ("engines_air" in data) this._c76Revisions.engines.air = data.engines_air;
  if ("engines_water" in data) this._c76Revisions.engines.water = data.engines_water;

  if ("ack_towns" in data) this._c76AckRevisions.towns = data.ack_towns;
  if ("ack_industries" in data) this._c76AckRevisions.industries = data.ack_industries;
  if ("ack_lines" in data) this._c76AckRevisions.lines = data.ack_lines;
  if ("ack_engines_rail" in data) this._c76AckRevisions.engines.rail = data.ack_engines_rail;
  if ("ack_engines_road" in data) this._c76AckRevisions.engines.road = data.ack_engines_road;
  if ("ack_engines_air" in data) this._c76AckRevisions.engines.air = data.ack_engines_air;
  if ("ack_engines_water" in data) this._c76AckRevisions.engines.water = data.ack_engines_water;

  if ("modeConsumed" in data && typeof data.modeConsumed == "table") {
    foreach (mode, layers in data.modeConsumed) {
      if (!(mode in this._c76ModeConsumed)) this._c76ModeConsumed.rawset(mode, {});
      if (typeof layers == "table") {
        foreach (layer, rev in layers) {
          this._c76ModeConsumed[mode].rawset(layer, rev);
        }
      }
    }
  }
  if ("modeConsumedRev" in data && typeof data.modeConsumedRev == "table") {
    foreach (mode, rev in data.modeConsumedRev) {
      this._c76ModeConsumedRevision.rawset(mode, rev);
    }
  }
  if ("lastRegenQuarter" in data) this._c76LastRegenQuarter = data.lastRegenQuarter;

  // Point 4 : forcer la regeneration au chargement
  this._c76ForceReloadRegen = true;
}
