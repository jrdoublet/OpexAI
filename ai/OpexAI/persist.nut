// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Decision prise au premier arbitrage air-rail et conservee au chargement. */
OPEX_AIR_RAIL_ARBITRAGE_CHOICE <- -1; // -1 attend la premiere observation, 0 conserve, 1 active

/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
function OpexSaveRailExpansion(state)
{
  if (state == null || typeof state != "table") return null;
  /* Le format de sauvegarde NoAI refuse les floats. _continueRailExpansion() n'a besoin
   * que de ces champs ; newSpeed/newOneWayDays sont donc conserves en milli-unites entieres. */
  return {
    lineId = state.lineId,
    vehicle = state.vehicle,
    wagonId = state.wagonId,
    oldWagons = ("oldWagons" in state) ? state.oldWagons : (state.newWagons - 1),
    newWagons = state.newWagons,
    oldTrainLength = ("oldTrainLength" in state) ? state.oldTrainLength : -1,
    oldExpansionCount = ("oldExpansionCount" in state) ? state.oldExpansionCount : 0,
    decisionYear = ("decisionYear" in state) ? state.decisionYear : -1,
    newSpeedMilli = (state.newSpeed * 1000).tointeger(),
    newOneWayMilliDays = (state.newOneWayDays * 1000).tointeger(),
    decisionDate = state.decisionDate,
    waitDays = state.waitDays,
    startDate = state.startDate,
    phase = state.phase,
    dispatchAttempts = state.dispatchAttempts,
    resumeAttempts = ("resumeAttempts" in state) ? state.resumeAttempts : 0,
    temporaryOrder = state.temporaryOrder,
    temporaryOrderPosition = state.temporaryOrderPosition,
    commitStage = ("commitStage" in state) ? state.commitStage : "idle",
    pendingWagon = ("pendingWagon" in state) ? state.pendingWagon : -1,
    ops = state.ops,
    cost = state.cost,
  };
}

function OpexLoadRailExpansion(data)
{
  if (data == null || typeof data != "table") return null;
  local required = ["lineId", "vehicle", "wagonId", "oldWagons", "newWagons",
                    "oldTrainLength", "oldExpansionCount", "decisionYear",
                    "newSpeedMilli", "newOneWayMilliDays", "decisionDate", "waitDays",
                    "startDate", "phase", "dispatchAttempts", "temporaryOrder",
                    "temporaryOrderPosition", "commitStage", "pendingWagon", "ops", "cost"];
  foreach (key in required) {
    if (!(key in data)) return null;
  }
  return {
    lineId = data.lineId,
    vehicle = data.vehicle,
    wagonId = data.wagonId,
    oldWagons = data.oldWagons,
    newWagons = data.newWagons,
    oldTrainLength = data.oldTrainLength,
    oldExpansionCount = data.oldExpansionCount,
    decisionYear = data.decisionYear,
    newSpeed = data.newSpeedMilli.tofloat() / 1000.0,
    newOneWayDays = data.newOneWayMilliDays.tofloat() / 1000.0,
    decisionDate = data.decisionDate,
    waitDays = data.waitDays,
    startDate = data.startDate,
    phase = data.phase,
    dispatchAttempts = data.dispatchAttempts,
    resumeAttempts = ("resumeAttempts" in data) ? data.resumeAttempts : 0,
    temporaryOrder = data.temporaryOrder,
    temporaryOrderPosition = data.temporaryOrderPosition,
    commitStage = data.commitStage,
    pendingWagon = data.pendingWagon,
    ops = data.ops,
    cost = data.cost,
  };
}

function OpexCopyBoolTable(source)
{
  local out = {};
  if (source == null) return out;
  foreach (key, val in source) out.rawset(key, val ? true : false);
  return out;
}

function OpexSaveReactiveQueue(queue)
{
  /* Payload integral : inclut firstDeferralDate (date entiere du premier report), sans whitelist.
   * Le format court n'enregistre ni file ni date ; il ne restaure donc aucune attente de subvention. */
  if (queue == null) return [];
  local rawList = (typeof queue == "instance" && ("toArray" in queue)) ? queue.toArray() : queue;
  if (rawList == null || typeof rawList != "array") return [];
  local out = [];
  foreach (item in rawList) {
    if (item == null || typeof item != "table") continue;
    if (!("key" in item) || !("kind" in item)) continue;
    out.append({
      key = item.key,
      kind = item.kind,
      payload = ("payload" in item) ? item.payload : null,
      enqueuedDate = ("enqueuedDate" in item) ? item.enqueuedDate : 0,
      count = ("count" in item) ? item.count : 1
    });
  }
  return out;
}

function OpexLoadReactiveQueue(data)
{
  local q = OpexReactiveQueue();
  if (data == null || typeof data != "array") return q;
  foreach (item in data) {
    if (item == null || typeof item != "table") continue;
    if (!("key" in item) || !("kind" in item)) continue;
    local enqueuedDate = ("enqueuedDate" in item) ? item.enqueuedDate : AIDate.GetCurrentDate();
    local count = ("count" in item) ? item.count : 1;
    local payload = ("payload" in item) ? item.payload : null;
    local oldDate = "c77DeferDate";
    if (typeof payload == "table" && oldDate in payload) {
      if (!("firstDeferralDate" in payload)) payload.firstDeferralDate <- payload[oldDate];
      delete payload[oldDate];
    }
    q.restoreItem(item.key, item.kind, payload, enqueuedDate, count);
  }
  return q;
}

function OpexSaveActiveWorker(worker)
{
  if (worker == null || typeof worker != "table") return null;
  if (!("kind" in worker) || !("state" in worker) || worker.state == null || typeof worker.state != "table") return null;
  if (worker.kind == "rail_search" || worker.kind == "rail_stock") {
    /* _railSearch contient un pathfinder C++ non serialisable.
     * On ne sauvegarde pas le pathfinder dans le savegame. */
    return {
      kind = worker.kind,
      state = {}
    };
  }

  if (worker.kind == "regen_candidates") {
    /* la tranche AIR contient temporairement des plans/economics avec
     * des flottants, interdits par le format de sauvegarde. Rien n'est publie
     * dans candidateGroups avant DONE : on peut donc jeter uniquement la
     * tranche AIR en cours et reprendre ce mode depuis son debut apres Load. */
    local s = worker.state;
    local modesCopy = [];
    if (("modes" in s) && s.modes != null && typeof s.modes == "array") {
      foreach (mode in s.modes) modesCopy.append(mode);
    }
    return {
      kind = worker.kind,
      state = {
        modes = modesCopy,
        cursor = ("cursor" in s) ? s.cursor : 0,
        targeted = ("targeted" in s) ? s.targeted : false,
        entityKind = ("entityKind" in s) ? s.entityKind : null,
        entityId = ("entityId" in s) ? s.entityId : -1,
        buildAfter = ("buildAfter" in s) ? s.buildAfter : false,
        reason = ("reason" in s) ? s.reason : "event",
      }
    };
  }
  return {
    kind = worker.kind,
    state = worker.state
  };
}

function OpexLoadActiveWorker(data)
{
  if (data == null || typeof data != "table") return null;
  if (!("kind" in data) || !("state" in data) || data.state == null || typeof data.state != "table") return null;
  local kind = data.kind;
  /* Legacy saves may contain the retired urban worker; never resume it. */
  if (kind == "town_growth") return null;
  if (!(kind in OPEX_WORKER_REGISTRY)) {
    AILog.Warning("C80: dropped active worker of unknown kind: " + kind);
    return null;
  }
  return {
    kind = kind,
    state = data.state
  };
}

function OpexAI::_railLineHasVehicle(line, vehicle)
{
  if (line == null || typeof line != "table" || !("vehicles" in line) || line.vehicles == null) return false;
  foreach (known in line.vehicles) {
    if (known == vehicle) return true;
  }
  return false;
}

function OpexAI::_removePersistedRailTemporaryOrder(state, line)
{
  if (state == null || !("temporaryOrder" in state) || !state.temporaryOrder ||
      !AIVehicle.IsValidVehicle(state.vehicle)) return true;
  local pos = state.temporaryOrderPosition;
  if (pos < 0 || !AIOrder.IsValidVehicleOrder(state.vehicle, pos) ||
      !AIOrder.IsGotoDepotOrder(state.vehicle, pos)) {
    state.temporaryOrder = false;
    state.temporaryOrderPosition = -1;
    return false;
  }
  if (line != null && ("depot" in line) &&
      AIOrder.GetOrderDestination(state.vehicle, pos) != line.depot) {
    state.temporaryOrder = false;
    state.temporaryOrderPosition = -1;
    return false;
  }
  if (!AIOrder.RemoveOrder(state.vehicle, pos)) return false;
  state.temporaryOrder = false;
  state.temporaryOrderPosition = -1;
  return true;
}

function OpexAI::_commitPersistedRailExpansionMetadata(line, state)
{
  /* Idempotent : utiliser l'ancien compteur memorise plutot que += 1 empeche un double comptage
   * si le save tombe sur la frontiere physique/metadata de la transaction. */
  line.wagons = state.newWagons;
  line.wagonId <- state.wagonId;
  line.effectiveSpeed = state.newSpeed;
  line.predOneWayDays = state.newOneWayDays;
  line.headwayDays = 2 * state.newOneWayDays;
  line.expandStreak <- 0;
  line.railExpansions <- state.oldExpansionCount + 1;
  line.lastExpansionYear <- state.decisionYear;
}

function OpexAI::_abortPersistedRailExpansion(state, line)
{
  if (state != null && ("pendingWagon" in state) && state.pendingWagon >= 0 &&
      AIVehicle.IsValidVehicle(state.pendingWagon) &&
      !AIVehicle.IsPrimaryVehicle(state.pendingWagon)) {
    AIVehicle.SellVehicle(state.pendingWagon);
    state.pendingWagon = -1;
  }
  if (state != null && ("vehicle" in state) && AIVehicle.IsValidVehicle(state.vehicle)) {
    local hadTemporaryOrder = ("temporaryOrder" in state) && state.temporaryOrder;
    this._removePersistedRailTemporaryOrder(state, line);
    if (AIVehicle.IsStoppedInDepot(state.vehicle)) {
      AIVehicle.StartStopVehicle(state.vehicle);
    } else if (!hadTemporaryOrder && line != null && ("depot" in line)) {
      /* SendVehicleToDepot est un toggle : ne l'utiliser comme annulation que si l'ordre courant
       * est bien NOTRE diversion vers ce depot. */
      local pos = AIOrder.ResolveOrderPosition(state.vehicle, AIOrder.ORDER_CURRENT);
      if (pos != AIOrder.ORDER_INVALID && AIOrder.IsValidVehicleOrder(state.vehicle, pos) &&
          AIOrder.IsGotoDepotOrder(state.vehicle, pos) &&
          AIOrder.GetOrderDestination(state.vehicle, pos) == line.depot) {
        /* Ligne convertie (rail_double_link) : seulement un arret au depot est annule. */
        OpexRailDoubleLinkCancel(line, state.vehicle, "expand_load");
      }
    }
  }
  if (line != null) {
    line.expandStreak <- 0;
    line.expandRetryCycle <- this._taskCycle + 3;
  }
  this._railExpansion = null;
}

function OpexAI::_reconcileRailExpansionAfterLoad()
{
  local result = { restored = 0, completed = 0, dropped = 0, promoted = 0,
                   pending_recovered = 0, ambiguous_aborted = 0 };
  if (this._railExpansion == null) return result;
  local state = this._railExpansion;
  local line = ("lineId" in state) ? this._findLineById(state.lineId) : null;
  local vehicleValid = ("vehicle" in state) && AIVehicle.IsValidVehicle(state.vehicle) &&
      AIVehicle.IsPrimaryVehicle(state.vehicle) &&
      AIVehicle.GetVehicleType(state.vehicle) == AIVehicle.VT_RAIL;
  local phaseValid = ("phase" in state) &&
      (state.phase == "approach" || state.phase == "depot" || state.phase == "resume");
  local stageValid = ("commitStage" in state) &&
      (state.commitStage == "idle" || state.commitStage == "build_started" ||
       state.commitStage == "wagon_built" || state.commitStage == "wagon_moved" ||
       state.commitStage == "metadata_done");
  local shapeValid = ("oldWagons" in state) && ("newWagons" in state) &&
      state.newWagons == state.oldWagons + 1;
  local lineValid = line != null && typeof line == "table" && ("mode" in line) && line.mode == "rail" &&
      this._railLineHasVehicle(line, state.vehicle);
  local depotValid = lineValid && ("depot" in line) && AIMap.IsValidTile(line.depot) &&
      AIRail.IsRailDepotTile(line.depot);

  if (!vehicleValid || !phaseValid || !stageValid || !shapeValid || !lineValid ||
      (state.phase != "resume" && !depotValid)) {
    /* Nettoyage best-effort : ne pas laisser notre ordre temporaire ni une rame arretee si le
     * descriptor n'est plus reconciliable avec le monde charge. */
    this._abortPersistedRailExpansion(state, line);
    result.dropped++;
    return result;
  }

  local currentLength = AIVehicle.GetLength(state.vehicle);
  local physicalCommitted =
      (("wagons" in line) && line.wagons == state.newWagons) ||
      (state.oldTrainLength >= 0 && currentLength > state.oldTrainLength);

  if (!physicalCommitted && state.commitStage == "wagon_built") {
    local pending = state.pendingWagon;
    local pendingValid = pending >= 0 && AIVehicle.IsValidVehicle(pending) &&
        !AIVehicle.IsPrimaryVehicle(pending) &&
        AIVehicle.GetVehicleType(pending) == AIVehicle.VT_RAIL &&
        AIVehicle.GetEngineType(pending) == state.wagonId &&
        AIVehicle.GetLocation(pending) == line.depot;
    local fits = pendingValid &&
        AIVehicle.GetLength(state.vehicle) + AIVehicle.GetLength(pending) <= line.platformLength * 16;
    if (fits && AIVehicle.MoveWagon(pending, 0, state.vehicle, 0)) {
      state.pendingWagon = -1;
      state.commitStage = "wagon_moved";
      currentLength = AIVehicle.GetLength(state.vehicle);
      physicalCommitted = state.oldTrainLength < 0 || currentLength > state.oldTrainLength;
      result.pending_recovered++;
    } else {
      this._abortPersistedRailExpansion(state, line);
      result.dropped++;
      return result;
    }
  }

  if (!physicalCommitted && state.commitStage == "build_started") {
    /* Etat ambigu : la commande peut avoir ete executee sans que son VehicleID ait encore ete
     * stocke. Ne jamais relancer BuildVehicle au reload, donc jamais de double wagon. */
    this._abortPersistedRailExpansion(state, line);
    result.dropped++;
    result.ambiguous_aborted++;
    return result;
  }

  if (!physicalCommitted &&
      (state.commitStage == "wagon_moved" || state.commitStage == "metadata_done")) {
    this._abortPersistedRailExpansion(state, line);
    result.dropped++;
    return result;
  }

  if (physicalCommitted) {
    this._commitPersistedRailExpansionMetadata(line, state);
    state.pendingWagon = -1;
    state.commitStage = "metadata_done";
    state.phase = "resume";
    result.promoted++;
    /* Si la rame a deja quitte le depot, la reprise a donc deja reussi : surtout ne pas
     * rappeler StartStopVehicle(), qui la stopperait a nouveau. */
    if (!AIVehicle.IsStoppedInDepot(state.vehicle)) {
      this._removePersistedRailTemporaryOrder(state, line);
      this._railExpansion = null;
      result.completed++;
      return result;
    }
    this._removePersistedRailTemporaryOrder(state, line);
    result.restored++;
    return result;
  }

  /* Une sauvegarde prise entre l'insertion de l'ordre depot et l'affectation phase="depot" est
   * improbable (le callback script est atomique), mais cette normalisation rend la reprise sure
   * meme dans ce cas. */
  if (state.temporaryOrder) {
    local pos = state.temporaryOrderPosition;
    local orderValid = pos >= 0 && AIOrder.IsValidVehicleOrder(state.vehicle, pos) &&
        AIOrder.IsGotoDepotOrder(state.vehicle, pos) &&
        AIOrder.GetOrderDestination(state.vehicle, pos) == line.depot;
    if (orderValid) {
      state.phase = "depot";
    } else {
      state.temporaryOrder = false;
      state.temporaryOrderPosition = -1;
      state.phase = "approach";
    }
  }
  result.restored++;
  return result;
}

function OpexAI::_filterPersistedRailRepairQueue(source)
{
  local out = {};
  if (source == null) return out;
  foreach (key, ignored in source) {
    local lineId = key.tointeger();
    local line = this._findLineById(lineId);
    if (line != null && typeof line == "table" && ("mode" in line) && line.mode == "rail" &&
        ("doubleTrack" in line) && line.doubleTrack == 1) {
      out.rawset("" + lineId, true);
    }
  }
  return out;
}

function OpexAI::_rearmPersistedRailRepairTasks()
{
  if (this._taskQueue == null) return;
  foreach (task in this._taskQueue) {
    if (task.name == "repair_rail_signals") {
      local active = RAIL_LOST_SIGNAL_REPAIR && this._signalRepairLines != null &&
          this._signalRepairLines.len() > 0;
      task.enabled = active;
      task.dueCycle = active ? this._taskCycle : 2147483647;
    } else if (task.name == "repair_rail_junction") {
      local active = RAIL_LOST_JUNCTION_REPAIR && this._junctionRepairLines != null &&
          this._junctionRepairLines.len() > 0;
      task.enabled = active;
      task.dueCycle = active ? this._taskCycle : 2147483647;
    }
  }
}

/* Cles ajoutees seulement en Hard. Sinon, Save() ne gagne
 * aucun champ. L'echeance reste dans le monde (GetExclusiveRightsDuration) :
 * on ne sauve que les villes suivies et celles dont le creneau a deja ete note. */
function OpexSaveExclusiveRights(saveObj, ai)
{
  if (saveObj == null || ai == null) return;
  local targets = {};
  if (ai._rightsTargetsByTown != null) {
    foreach (townId, mark in ai._rightsTargetsByTown) targets.rawset(townId, mark);
  }
  local freed = {};
  if (ai._freedRightsTowns != null) {
    foreach (townId, mark in ai._freedRightsTowns) freed.rawset(townId, 1);
  }
  saveObj.exclusiveRightsTargets <- targets;
  saveObj.townsFreedFromRights <- freed;
}

/* Load precede les reglages. Tampon prive a la persistance, consomme
 * par _reconcileAfterLoad ; ni cache catalogue ni nouveau reglage public. */
OPEX_RELOAD_AIR_STRATEGY <- null;

function OpexSaveAirStrategy(saveObj)
{
  local accum = null;
  if (OPEX_AIR_PRESSURE_ACCUM != null) {
    /* Copie native du seul historique utile : TownID -> minimum de slots.
     * Toutes les valeurs produites par le collecteur sont entieres. */
    accum = {
      year = OPEX_AIR_PRESSURE_ACCUM.year,
      samples = OPEX_AIR_PRESSURE_ACCUM.samples,
      towns = clone OPEX_AIR_PRESSURE_ACCUM.towns,
    };
  }
  saveObj.airStrategyState <- {
    version = 1,
    regime = OPEX_AIR_REAL_REGIME,
    yearsObserved = OPEX_AIR_REAL_YEARS_OBSERVED,
    accum = accum,
    previous = OPEX_AIR_PRESSURE_PREV != null ? clone OPEX_AIR_PRESSURE_PREV : null,
  };
}

/* Validation sans API monde ni drapeaux runtime (Load est trop tot).
 * Refuser le bloc entier si incomplet/incompatible, sans demi-restauration. */
function OpexLoadAirStrategy(data)
{
  if (data == null || typeof data != "table") return null;
  foreach (key in ["version", "regime", "yearsObserved"]) {
    if (!(key in data) || typeof data[key] != "integer") return null;
  }
  if (data.version != 1 || data.regime < -1 || data.regime > 1
      || data.yearsObserved < 0 || !("accum" in data) || !("previous" in data)) return null;
  local accum = null;
  if (data.accum != null) {
    local a = data.accum;
    if (typeof a != "table") return null;
    foreach (key in ["year", "samples"]) {
      if (!(key in a) || typeof a[key] != "integer" || a[key] < 0) return null;
    }
    if (!("towns" in a) || typeof a.towns != "table") return null;
    local towns = {};
    foreach (townId, remaining in a.towns) {
      if (typeof townId != "integer" || townId < 0
          || typeof remaining != "integer" || remaining < -1) return null;
      /* Un TownID historique n'est pas filtre selon le monde actuel : il fait
       * partie de l'observation deja utilisee par le classifieur. */
      towns.rawset(townId, remaining);
    }
    accum = { year = a.year, samples = a.samples, towns = towns };
  }
  local previous = null;
  if (data.previous != null) {
    local p = data.previous;
    if (typeof p != "table") return null;
    previous = {};
    foreach (key in ["year", "open", "competitor", "locked", "other",
                    "uniqueTowns", "samples", "pressured"]) {
      if (!(key in p) || typeof p[key] != "integer" || p[key] < 0) return null;
      previous.rawset(key, p[key]);
    }
    foreach (key in ["contestablePermille", "openPermille"]) {
      if (!(key in p) || typeof p[key] != "integer" || p[key] < -1 || p[key] > 1000) return null;
      previous.rawset(key, p[key]);
    }
  }
  return { version = 1, regime = data.regime, yearsObserved = data.yearsObserved,
           accum = accum, previous = previous };
}

function OpexRestoreAirStrategy(data)
{
  /* Migration ancienne sauvegarde : nouvelle observation, jamais un verrou
   * invente a partir de la carte actuelle. Les caches restent reconstructibles. */
  OPEX_AIR_REAL_REGIME = -1;
  OPEX_AIR_REAL_YEARS_OBSERVED = 0;
  OPEX_AIR_PRESSURE_ACCUM = null;
  OPEX_AIR_PRESSURE_PREV = null;
  if (data == null) {
    OpexDiagLog("C121_STRATEGY_RELOAD observation_restart: missing_or_invalid_state");
    return;
  }
  OPEX_AIR_REAL_REGIME = data.regime;
  OPEX_AIR_REAL_YEARS_OBSERVED = data.yearsObserved;
  OPEX_AIR_PRESSURE_ACCUM = data.accum;
  OPEX_AIR_PRESSURE_PREV = data.previous;
  OpexDiagLog("C121_STRATEGY_RELOAD regime=" + data.regime
      + " observed_years=" + data.yearsObserved
      + " accum_year=" + (data.accum != null ? data.accum.year : -1));
  /* Ne pas appeler PressureAdvanceYear ici : le prochain scoring cloture
   * normalement l'annee et respecte un regime deja verrouille. */
}

/* aerien : les snapshots actual/target/capacite/opcodes servent uniquement aux
 * probes de la partie courante. Les recopier pour 100+ lignes dans Save()
 * finit par depasser le budget NoAI. Conserver en revanche les petits
 * scalaires necessaires aux decisions apres reload (marginal*, arm,
 * rawRevenue, realization, amortissement, targetAirPlanes historique). */
OPEX_SAVE_LINE_SKIP <- {
  aircraftPassengerCapacity = true, aircraftMailCapacity = true,
  airDemandEstimateOps = true, airDemandEstimateTicks = true,
  airBuildEstimateOps = true, airBuildEstimateTicks = true,
  builtAirCarriedPax = true, builtAirCarriedMail = true,
  builtAirCarried = true, builtAirRevenueAnnual = true,
  builtAirProfitAnnual = true, builtAirRunningAnnual = true,
  builtAirVehicleRunningAnnual = true, builtAirAmortAnnual = true,
  builtAirPlanes = true, builtAirOneWayDays = true,
  builtAirHeadwayDays = true, builtAirStationRating = true,
  plannedAirCarriedPax = true, plannedAirCarriedMail = true,
  plannedAirCarried = true, plannedAirRevenueAnnual = true,
  plannedAirProfitAnnual = true, c121TargetPlanes = true,
};

/* Copie serialisable d'une ligne. `clone` copie la table en natif ; on ne
 * touche ensuite qu'aux exceptions : diagnostics aeriens, floats a scalariser et
 * types non serialisables. La copie est superficielle : tableaux et tables
 * imbriques restent partages avec la ligne vivante. */
OPEX_SAVE_TYPES <- { integer = true, string = true, bool = true,
    ["null"] = true, array = true, table = true };

function OpexSaveProjectLine(line)
{
  local serializableLine = clone line;
  local skip = OPEX_SAVE_LINE_SKIP;
  local accepted = OPEX_SAVE_TYPES;
  foreach (key, val in line) {
    if (key in skip) {
      delete serializableLine[key];
      continue;
    }
    local kind = typeof val;
    if (kind in accepted) continue;
    if (kind == "float") serializableLine[key] = val.tointeger();
    else delete serializableLine[key];
  }
  return serializableLine;
}

/* Projection mensuelle des lignes hors de Save(). Save() s'execute sous un
 * plafond fixe de 100k opcodes ; recopier champ par champ ~150 lignes l'a
 * depasse, avec pour effet l'arret du script pendant la sauvegarde. Les calculs
 * de projection et les invalidations peuvent chevaucher plusieurs ticks. Sous
 * SAVE_PROJECTION_MIN_LINES lignes, rien ne change : Save() projette tout. Les
 * scalaires d'une ligne peuvent dater d'au plus un mois au rechargement. */
SAVE_PROJECTION_MIN_LINES <- 64;
/* OpenTTD 15.3: src/script/script_info.hpp:19 defines MAX_SL_OPS;
 * src/script/script_instance.cpp:537 applies it to the call to Save(). */
const SAVE_OPS_BUDGET = 100000;
/* Opcodes gardes en fin de Save() (budget 100 k) pour le reste de l'objet. */
SAVE_OPS_RESERVE <- 30000;

/* The table remains keyed by live line (shared nested data, airCrash and
 * railGrowSample). Its array is in _lines order. Never enumerate object keys.
 * Publish both together: Save can interrupt even a projection in progress. */
function OpexSaveProjectionBuild(owner, reuse, loadedLines = null, pending = null)
{
  local lines = loadedLines != null ? loadedLines : owner._lines;
  local cache = { lines = lines, list = [], index = {}, dirty = [], removing = null,
    first = lines[0], last = lines.top(), bumping = false,
    rev = ("_layerRevisions" in owner && owner._layerRevisions != null)
        ? owner._layerRevisions.lines : -1 };
  foreach (i, line in lines) {
    local copy = line;
    if (typeof line == "table") {
      cache.index[line] <- i;
      if (line == pending) {
        cache.dirty.append(line);
        copy = null;
      } else {
        // Filtered Load data is already serializable, before reconciliation.
        if (loadedLines != null) copy = clone line;
        else if (reuse != null && (line in reuse)) copy = reuse[line];
        else copy = OpexSaveProjectLine(line);
        cache[line] <- copy;
      }
    }
    cache.list.append(copy);
  }
  return cache;
}

// Save peut interrompre le bilan entre deux opcodes. Tant que le nouveau
// cache ET son annee ne sont pas publies, rendre le bilan precedent entier.
// Les lignes du cache sont deja serialisables. Isoler aussi les credits
// consommes en place et les rejets de villes. Le weakref expire sur exception.
function OpexBeginReport(owner)
{
  local cache = owner._saveProjection;
  local lines = [];
  foreach (line in owner._lines) {
    local copy = cache != null && (line in cache) ? cache[line] : OpexSaveProjectLine(line);
    if ("replacedProfit" in line) {
      copy = clone copy;
      copy.replacedProfit <- clone line.replacedProfit;
    }
    // The annual bridge totals are written separately on the first span.
    // Keep the pre-report values even when the projection shares the array.
    if (BRIDGE_RENEW_MODE != 0 && "bridges" in line && line.bridges != null
        && line.bridges.len() > 0 && "mode" in line && line.mode == "rail") {
      copy = clone copy;
      copy.bridges <- clone line.bridges;
      copy.bridges[0] = clone line.bridges[0];
    }
    lines.append(copy);
  }
  local before = { lines = lines, year = owner._lastReportYear,
    abandoned = owner._abandonedPairs != null ? clone owner._abandonedPairs : {},
    counts = owner._abandonCounts != null ? clone owner._abandonCounts : {} };
  owner._reportBefore = before.weakref();
  return before;
}

// _scrapDeadLines can remove many lines in descending index order. Mirror
// each completed removal before announcing the next. Save can observe
// either side of the native remove. Rebuild the index once at the layer bump.
function OpexAI::_prepareSaveRemoval(i)
{
  local cache = this._saveProjection;
  if (cache == null || !("list" in cache)) return;
  if (cache.removing == null) {
    foreach (line in cache.dirty) {
      if (!(line in cache)) cache[line] <- OpexSaveProjectLine(line);
      cache.list[cache.index[line]] = cache[line];
    }
    cache.dirty.clear();
  } else if (cache.list.len() > this._lines.len()) {
    cache.list.remove(cache.removing);
  }
  cache.removing = i;
}

/* Rail transactions request a full refresh on the next loop. Give their
 * changed line priority even if Save interrupts the transaction. Repeated
 * requests in the same scan must not rebuild the whole fleet each time.
 * Only a caller with no identified line needs the synchronous rebuild. */
function OpexSaveProjectionInvalidate(owner, line = null)
{
  if (owner != null && line != null && owner._saveProjection != null
      && ("list" in owner._saveProjection)) {
    OpexSaveProjectionDrop(owner, line);
    return;
  }
  // Projection precedente seule, ou invalidation de toute la liste.
  if (owner == null) return;
  if (line != null && owner._saveProjectionPrev != null && ("list" in owner._saveProjectionPrev)) {
    OpexSaveProjectionDrop(owner, line);
    owner._saveProjectionMonth = -1;
    return;
  }
  if (owner._saveProjection == null) return;
  owner._saveProjectionPrev = owner._saveProjection;
  owner._saveProjection = null;
  if (("list" in owner._saveProjectionPrev) && owner._lines.len() > 0) {
    owner._saveProjection = OpexSaveProjectionBuild(owner, null);
    owner._saveProjectionPrev = null;
  }
}

// A previous-month fallback can be read under opcode pressure as well.
function OpexDropFleetProjection(owner, line)
{
  OpexSaveProjectionDrop(owner, line);
  if (owner != null && owner._saveProjectionPrev != null && line in owner._saveProjectionPrev)
    delete owner._saveProjectionPrev[line];
}

/* Some writers invalidate BEFORE a command or a scalar change. Keep the
 * last touched line live until the next distinct Drop or loop, never an old
 * copy of it. During that handover Save can see both entries. The map can
 * also be refilled by a road writer after its last command. */
function OpexSaveProjectionDrop(owner, line)
{
  if (owner == null || line == null) return;
  local cache = owner._saveProjection;
  if (cache == null && ("_saveProjectionPrev" in owner)) cache = owner._saveProjectionPrev;
  if (cache == null) return;
  if (!("list" in cache)) {
    if (line in cache) delete cache[line];
    return;
  }
  if (!(line in cache.index) || cache.lines != owner._lines ||
      cache.list.len() != owner._lines.len() || owner._lines[cache.index[line]] != line) {
    // Includes promotion of a recovery ticket at an unchanged array length.
    if (owner._lines.len() == 0) return;
    if (line in cache) delete cache[line];
    cache = OpexSaveProjectionBuild(owner, cache, null, line);
    if (owner._saveProjection != null) owner._saveProjection = cache;
    else owner._saveProjectionPrev = cache;
    return;
  }
  local dirty = cache.dirty;
  if (dirty.len() == 0 || dirty.top() != line) dirty.append(line);
  if (line in cache) delete cache[line];
  if (dirty.len() > 1) {
    local prior = dirty[0];
    if (!(prior in cache)) cache[prior] <- OpexSaveProjectLine(prior);
    cache.list[cache.index[prior]] = cache[prior];
    dirty.remove(0);
  }
}

function OpexAI::_refreshSaveProjection()
{
  if (!SAVE_FULL_STATE || this._lines == null || this._lines.len() < SAVE_PROJECTION_MIN_LINES) {
    this._saveProjection = null;
    this._saveProjectionPrev = null;
    return;
  }
  local today = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(today) * 12 + AIDate.GetMonth(today);
  local cache = null;
  if (month == this._saveProjectionMonth && this._saveProjection != null) {
    cache = this._saveProjection;
    if (("list" in cache) && cache.removing == null && cache.lines == this._lines && cache.list.len() == this._lines.len()
        && cache.first == this._lines[0] && cache.last == this._lines.top()
        && cache.rev == (("_layerRevisions" in this && this._layerRevisions != null)
            ? this._layerRevisions.lines : -1)) {
      if (cache.dirty.len() == 0) return;
      local line = cache.dirty.top();
      if (!(line in cache)) cache[line] <- OpexSaveProjectLine(line);
      cache.list[cache.index[line]] = cache[line];
      cache.dirty.clear();
      return;
    }
  }
  cache = OpexSaveProjectionBuild(this, cache);
  this._saveProjection = cache;
  this._saveProjectionPrev = null;
  this._saveProjectionMonth = month;
}

/* completed RAIL bands are useful evidence, but their projects live only
 * in _projects (which Save never serializes). Never use this journal to skip a
 * producer after Load: published opportunities MUST be re-estimated first.
 * All work needed to build this small, bounded table happens outside Save(). */
const RAIL_BAND_JOURNAL_VERSION = 1;
const RAIL_BAND_JOURNAL_MAX_UNITS = 128;
const RAIL_BAND_JOURNAL_MAX_KEY = 96;
/* As with OPEX_RELOAD_AIR_STRATEGY above, the NoAI process owns one AI. Keep
 * these slots here so the frozen main.nut path remains byte-identical. */
RAIL_BAND_JOURNAL_STATE <- null;
RAIL_BAND_JOURNAL_RELOAD <- null;

function OpexRailBandJournalInit()
{
  return { version = RAIL_BAND_JOURNAL_VERSION, diagnosticOnly = true,
      observed = {}, dropped = 0 };
}

function OpexRailBandJournalUnitKey(kind, cargo, low, high)
{
  if (typeof kind != "string" || (kind != "pax" && kind != "freight" && kind != "v233")
      || typeof cargo != "integer" || cargo < 0
      || typeof low != "integer" || low < 0
      || typeof high != "integer" || high < low) return null;
  local key = kind + "|" + cargo + "|" + low + "|" + high;
  return key.len() <= RAIL_BAND_JOURNAL_MAX_KEY ? key : null;
}

/* Each checkpoint records only a FINISHED band and the layer snapshot at which
 * it was scanned; never the coroutine, candidate payloads, current selection,
 * or a claimed resume cursor. This hook may be called after EB14_RAIL band_done. */
function OpexRailBandJournalRecord(owner, unit, snapshot, produced, admitted)
{
  if (owner == null || unit == null || snapshot == null
      || typeof unit != "table" || typeof snapshot != "table"
      || !("kind" in unit) || !("cargo" in unit) || !("low" in unit)
      || !("high" in unit) || typeof produced != "integer" || produced < 0
      || typeof admitted != "integer" || admitted < 0 || admitted > produced) return false;
  local key = OpexRailBandJournalUnitKey(unit.kind, unit.cargo, unit.low, unit.high);
  if (key == null) return false;
  local rev = [];
  foreach (field in ["towns", "industries", "lines", "engines_rail", "engines_road",
                     "engines_air", "engines_water"]) {
    if (!(field in snapshot) || typeof snapshot[field] != "integer"
        || snapshot[field] < 0) return false;
    rev.append(snapshot[field]);
  }
  if (RAIL_BAND_JOURNAL_STATE == null) RAIL_BAND_JOURNAL_STATE = OpexRailBandJournalInit();
  local journal = RAIL_BAND_JOURNAL_STATE;
  if (!(key in journal.observed) && journal.observed.len() >= RAIL_BAND_JOURNAL_MAX_UNITS) {
    if (journal.dropped < 2147483647) journal.dropped++;
    return false;
  }
  local prior = key in journal.observed ? journal.observed[key] : null;
  local count = prior == null ? 1
      : (prior.scans >= 2147483647 ? 2147483647 : prior.scans + 1);
  journal.observed.rawset(key, { kind = unit.kind, cargo = unit.cargo,
      low = unit.low, high = unit.high, date = AIDate.GetCurrentDate(),
      produced = produced, admitted = admitted, scans = count, revisions = rev });
  return true;
}

/* Load() precedes OpexLoadSettings() and forbids world checks. Strictly
 * validate/copy the complete primitive graph here; reject malformed saves
 * atomically and let asynchrones regenerate from scratch. */
function OpexRailBandJournalDecode(data)
{
  if (data == null || typeof data != "table"
      || !("version" in data) || data.version != RAIL_BAND_JOURNAL_VERSION
      || !("diagnosticOnly" in data) || data.diagnosticOnly != true
      || !("observed" in data) || typeof data.observed != "table"
      || data.observed.len() > RAIL_BAND_JOURNAL_MAX_UNITS
      || !("dropped" in data) || typeof data.dropped != "integer"
      || data.dropped < 0) return null;
  local journal = OpexRailBandJournalInit();
  journal.dropped = data.dropped;
  foreach (key, row in data.observed) {
    if (typeof key != "string" || key.len() > RAIL_BAND_JOURNAL_MAX_KEY
        || typeof row != "table") return null;
    foreach (field in ["kind", "cargo", "low", "high", "date", "produced",
                       "admitted", "scans", "revisions"])
      if (!(field in row)) return null;
    if (OpexRailBandJournalUnitKey(row.kind, row.cargo, row.low, row.high) != key
        || typeof row.date != "integer" || row.date < 0
        || typeof row.produced != "integer" || row.produced < 0
        || typeof row.admitted != "integer" || row.admitted < 0
        || row.admitted > row.produced
        || typeof row.scans != "integer" || row.scans < 1
        || typeof row.revisions != "array" || row.revisions.len() != 7) return null;
    local copyRev = [];
    foreach (revision in row.revisions) {
      if (typeof revision != "integer" || revision < 0) return null;
      copyRev.append(revision);
    }
    journal.observed.rawset(key, { kind = row.kind, cargo = row.cargo,
        low = row.low, high = row.high, date = row.date,
        produced = row.produced, admitted = row.admitted, scans = row.scans,
        revisions = copyRev });
  }
  return journal;
}

function OpexAI::_reconcileRailBandJournal()
{
  local raw = RAIL_BAND_JOURNAL_RELOAD;
  RAIL_BAND_JOURNAL_STATE = OpexRailBandJournalDecode(raw);
  RAIL_BAND_JOURNAL_RELOAD = null;
  if (RAIL_BAND_JOURNAL_STATE == null) RAIL_BAND_JOURNAL_STATE = OpexRailBandJournalInit();
  /* No published project/ticket is recovered by this schema. All rail units
   * remain due; the historical asynchronous layer-based reload reconstruction stays enabled. */
  if (DECISION_LOG) OpexDecide("EB14_RELOAD",
      "journal_units=" + RAIL_BAND_JOURNAL_STATE.observed.len()
      + " dropped=" + RAIL_BAND_JOURNAL_STATE.dropped + " replay_required=1");
}

// Compact saves and discarded lines still own a scheduled full-load order.
// Only keep the fields needed to identify and release it after reload.
function OpexAirPickupReleaseRecord(line)
{
  return { lineId = line.lineId, cargo = line.cargo,
      vehicles = line.vehicles, airPickup = line.airPickup };
}

// Compact saves can contain either the original shared hold or a private one.
function OpexAirPickupReleaseValid(line)
{
  if (typeof line != "table" || !("vehicles" in line) || typeof line.vehicles != "array"
      || !("lineId" in line) || typeof line.lineId != "integer"
      || !("cargo" in line) || typeof line.cargo != "integer"
      || !("airPickup" in line) || typeof line.airPickup != "table") return false;
  local p = line.airPickup;
  if (!("stations" in p) || typeof p.stations != "array" || p.stations.len() != 2
      || !("order" in p) || typeof p.order != "integer" || p.order < 0 || p.order >= p.stations.len()
      || (("plane" in p) && typeof p.plane != "integer")
      || (("peer" in p) && (!("plane" in p) || typeof p.peer != "integer"))) return false;
  foreach (st in p.stations) if (typeof st != "integer" || st < 0) return false;
  foreach (v in line.vehicles) if (typeof v != "integer") return false;
  return true;
}

function OpexAirPickupQueueRelease(line)
{
  if (OpexAirPickupReleaseValid(line)) AIR_PICKUP_RELEASE.append(OpexAirPickupReleaseRecord(line));
  if (line in AIR_PICKUP_ARMED) OpexAirPickupDisarm(line);
  delete line.airPickup;
}

function OpexAirPickupRestore(owner, line)
{
  local p = line.airPickup;
  // Pre-fix holds (shared, or carrying an absolute expiry) could be on rated hubs.
  if (!MODE_AIR || !OpexAirPickupReleaseValid(line)
      || !("plane" in p) || ("expires" in p) || !("clearing" in p) || typeof p.clearing != "bool"
      || !("waitDays" in p) || typeof p.waitDays != "integer" || p.waitDays < 0
      || !("deadline" in p) || typeof p.deadline != "integer"
      || OpexAirPickupReserved(p.stations[p.order]))
    OpexAirPickupQueueRelease(line);
  else OpexAirPickupArm(owner, line);
}

function OpexAI::Save()
{
  if (ASYNC_REGEN_ENABLED && DECISION_LOG && this._po01cJob != null)
    OpexAsyncRegenLogBatch(this, this._po01cJob, "save_pending");
  local startOps = null;
  if (DECISION_LOG) startOps = AIController.GetOpsTillSuspend();

  /* A 0, conserver exactement le format historique : la charge complete est experimentale et
   * le serialiseur execute Save() sous budget d'opcodes. _abandonedPairs n'a que des cles
   * chaine et des tables plates d'entiers ou de chaines : { date, count } entiers pour un couple
   * (et rail_upgrade|, railmem|geo|), et sous rail_fail_memory=1 { date, count, floor } entiers
   * pour un site railmem|src| ou railmem|dst|, { sig, reason } chaines pour railmem|sig|, plus
   * l'entier at (date du marquage) quand le bit 2 de rail_fail_memory a retenu un DOUBLEFAIL. Le
   * rendre directement conserve exactement le meme graphe serialisable sans recopier
   * potentiellement des milliers d'entrees en Squirrel avant le retour. Load() reconstruit
   * deja sa propre table, donc aucune alias mutable ne survit au rechargement. */
  if (!SAVE_FULL_STATE) {
    local shortSave = {
      level = OpexResolveDifficulty(),
      version = 1,
      generationStage = this._generationStage,
      generationStageMonth = this._generationStageMonth,
      lastFreightCargo = this._lastFreightCargo,
      bootstrapFreightCargo = this._bootstrapFreightCargo,
      nextLineId = this._nextLineId,
      lastCatalogMonth = this._lastCatalogMonth,
      lastReportYear = this._lastReportYear,
      startYear = this._startYear,
      abandonedPairs = this._abandonedPairs ? this._abandonedPairs : {},
      airBuilt = this._airBuilt,
      waterBuilt = this._waterBuilt,
    };
    if (this._pendingLines) shortSave.lines <- this._pendingLines;
    {
      shortSave.savedLayerRevisions <- this._saveLayerRevisions();
    }
    if (this._rightsTargetsByTown != null) OpexSaveExclusiveRights(shortSave, this);
    OpexSaveAirStrategy(shortSave);
    if (OPEX_AIR_ROLLBACKS.len() > 0) shortSave.airRollbacks <- OPEX_AIR_ROLLBACKS;
    if (AIR_PICKUP_ARMED.len() > 0 || AIR_PICKUP_RELEASE.len() > 0) {
      local release = AIR_PICKUP_RELEASE.slice(0);
      foreach (line in AIR_PICKUP_ORDER) release.append(OpexAirPickupReleaseRecord(line));
      if (release.len() > 0) shortSave.airPickupRelease <- release;
    }
    if (BRIDGE_RENEW_MODE != 0) {
      shortSave.knownBridgeCount <- this._knownBridgeCount;
      // Rebase the unprocessed suffix before LoadQueue filters vanished bridges.
      shortSave.bridgeQueueIndex <- 0;
      shortSave.bridgeRenewalQueue <- OpexBridgeRenewSaveQueue(
        this._bridgeReviewQueue != null && this._bridgeQueueIndex < this._bridgeReviewQueue.len()
          ? this._bridgeReviewQueue.slice(this._bridgeQueueIndex) : []);
    }
    if (this._lastHeadquartersAttemptYear >= 0) shortSave.lastHeadquartersAttemptYear <- this._lastHeadquartersAttemptYear;
    if (this._lastStatueMonth >= 0) shortSave.lastStatueReviewMonth <- this._lastStatueMonth;
    // -1 is the initial month sentinel (main.nut): unfinished PUB work is rebuilt after Load.
    shortSave.pubCampaignMonth <- this._pubCampaignWork == null ? this._pubCampaignMonth : -1;
    if (this._lastAirRenewalReviewMonth >= 0) shortSave.lastAirRenewalReviewMonth <- this._lastAirRenewalReviewMonth;
    if (RAIL_BAND_JOURNAL_STATE != null)
      shortSave.railBandJournal <- RAIL_BAND_JOURNAL_STATE;
    shortSave.lastPublicationByMode <- ASYNC_LAST_PUBLISH_DATE;
    shortSave.generationDeferredSince <- ASYNC_DEFER_SINCE_DATE;
    shortSave.capitalSpendLedger <- CAPEX_SPEND_LEDGER;
    local failures = this._failedTasks;
    local active = this._guardActiveTask;
    /* The VM can stop on the very first catch opcode. Unwinding has already
     * released the frame's token, even before the handler writes the name. */
    if (active != null && active.frame == null) {
      failures = failures != null ? clone failures : {};
      failures[active.name] <- true;
    }
    if (failures != null && failures.len() > 0) shortSave.failedTasks <- failures;
    if (DECISION_LOG && startOps != null) {
      local endOps = AIController.GetOpsTillSuspend();
      local opsSpent = startOps - endOps;
      if (opsSpent < 0) opsSpent = 0;
      local lCount = (this._lines != null) ? this._lines.len() : 0;
      local aCount = (this._abandonedPairs != null) ? this._abandonedPairs.len() : 0;
      local hCount = (this._abandonCounts != null) ? this._abandonCounts.len() : 0;
      local tCount = (this._taskQueue != null) ? this._taskQueue.len() : 0;
      OpexDecide("V262_SAVE", "ops=" + opsSpent + " budget=" + SAVE_OPS_BUDGET + " lines=" + lCount + " abandons=" + aCount + " abandonCounts=" + hCount + " tasks=" + tCount + " full=0");
    }
    shortSave.airRailArbitrationChoice <- OPEX_AIR_RAIL_ARBITRAGE_CHOICE;
    return shortSave;
  }

  local abandoned = {};
  if (this._abandonedPairs) {
    foreach (key, val in this._abandonedPairs) abandoned[key] <- val;
  }

  local taskDue = this._reloadTaskDue;
  if (taskDue == null) {
    taskDue = {};
    if (this._taskQueue != null)
      foreach (task in this._taskQueue) taskDue[OpexTaskExternalName(task)] <- task.dueCycle;
  }
  /* Certains modeles economiques (surtout air) laissent des flottants dans des metriques
   * predites, type que le format de sauvegarde OpenTTD refuse. Toujours projeter chaque ligne
   * en UN SEUL passage : l'ancien probe "faut-il projeter ?" reparcourait ensuite presque toutes
   * les lignes et finissait par epuiser le budget de 100k opcodes de Save() sur les grosses
   * flottes. Les champs scalarises restants sont serialisables; les tableaux (VehicleID) et
   * tables des lignes actuelles ne contiennent que des entiers/booleens/null. */
  // Tant que le filtrage du Load n'est pas fini, _lines est encore vide.
  // Les lignes chargees sont deja serialisables, sans nouvelle projection.
  local saveLines = this._pendingLines;
  local before = this._reportBefore;
  if (before != null) saveLines = before.lines;
  if (saveLines == null && this._lines) {
    /* Les lignes deja projetees par _refreshSaveProjection sont reprises telles
     * quelles : Save() ne fait plus qu'une recherche par ligne. Seules les lignes
     * apparues depuis le dernier passage sont projetees ici. */
    local cache = this._saveProjection;
    local prev = this._saveProjectionPrev;
    local ordered = cache != null ? cache : prev;
    local projectedLines = [];
    if (ordered != null && ("list" in ordered) && ordered.lines == this._lines
        && (ordered.removing != null ||
            (ordered.list.len() <= this._lines.len() && ordered.first == this._lines[0]
            && ordered.last == this._lines[ordered.list.len() - 1]
            && (ordered.bumping || ordered.rev == (("_layerRevisions" in this && this._layerRevisions != null)
                ? this._layerRevisions.lines : -1))))) {
      // Native slice copies references without a Squirrel loop. Never change
      // the suspended writer's array or consume an outstanding invalidation.
      projectedLines = ordered.list.slice(0);
      if (ordered.removing != null && projectedLines.len() > this._lines.len())
        projectedLines.remove(ordered.removing);
      if (cache == null) {
        // Interrupted whole-cache rebuild. As before, only under pressure
        // may a previous projection survive. Dirty fleet entries win below.
        for (local i = 0; i < projectedLines.len(); i++) {
          if (AIController.GetOpsTillSuspend() < SAVE_OPS_RESERVE) break;
          local line = this._lines[i];
          if (typeof line == "table") projectedLines[i] = OpexSaveProjectLine(line);
        }
      }
      foreach (line in ordered.dirty) {
        local idx = ordered.index[line];
        local current = this._lines[idx];
        projectedLines[idx] = (current in ordered) ? ordered[current] : OpexSaveProjectLine(current);
      }
      // One append may precede the corresponding _c76BumpLayer.
      for (local i = projectedLines.len(); i < this._lines.len(); i++)
        projectedLines.append(OpexSaveProjectLine(this._lines[i]));
    } else {
      // Small fleets and structural changes not yet published by the writer.
      foreach (line in this._lines) {
        if (typeof line != "table") {
          projectedLines.append(line);
          continue;
        }
        if (cache != null && (line in cache)) {
          projectedLines.append(cache[line]);
          continue;
        }
        if (prev != null && (line in prev)
            && AIController.GetOpsTillSuspend() < SAVE_OPS_RESERVE) {
          projectedLines.append(prev[line]);
          continue;
        }
        projectedLines.append(OpexSaveProjectLine(line));
      }
    }
    saveLines = projectedLines;
  }
  local saveObj = {
    level = OpexResolveDifficulty(),
    version = 1,
    /* sans ces dates, tau repart de 0 chantier sur une fenetre de 365 jours et K_dec /
     * K_pass explosent pendant un an apres chargement. Entiers. */
    discountBuildDates = DISCOUNT_BUILD_DATES,
    chainBuildPassDates = CHAIN_BUILD_PASS_DATES,
    generationStage = this._generationStage,
    generationStageMonth = this._generationStageMonth,
    lastFreightCargo = this._lastFreightCargo,
    bootstrapFreightCargo = this._bootstrapFreightCargo,
    nextLineId = this._nextLineId,
    lastCatalogMonth = this._lastCatalogMonth,
    lastReportYear = before != null ? before.year : this._lastReportYear,
    startYear = this._startYear,
    abandonedPairs = before != null ? before.abandoned : abandoned,
    airBuilt = this._airBuilt,
    modePrioState = MODE_PRIO_STATE,
    modePrioRa = MODE_PRIO_RA,
    waterBuilt = this._waterBuilt,
    lines = saveLines,
    abandonCounts = before != null ? before.counts : this._abandonCounts,
    lastRepayMonth = this._lastRepayMonth,
    taskCycle = this._taskCycle,
    taskCursor = this._taskCursor,
    vehiclesToRetire = this._vehiclesToRetire,
    unprofitableStreaks = this._unprofitableStreaks,
    activeSubsidies = this._activeSubsidies,
    taskDue = taskDue,
    railExpansion = OpexSaveRailExpansion(this._railExpansion),
    railSearchPending = this._railSearch != null,
    signalRepairLines = OpexCopyBoolTable(this._signalRepairLines),
    junctionRepairLines = OpexCopyBoolTable(this._junctionRepairLines),
    stateVersion = 2,
  };
  saveObj.savedReactiveQueue <- OpexSaveReactiveQueue(this._reactiveQueue);
  saveObj.savedActiveWorker <- OpexSaveActiveWorker(this._activeWorker);
  {
    saveObj.savedLayerRevisions <- this._saveLayerRevisions();
  }
  if (this._rightsTargetsByTown != null) OpexSaveExclusiveRights(saveObj, this);

  /* Hors projection mensuelle : la transaction et le curseur doivent etre exacts. */
  saveObj.locomotiveRenewalState <- { cursor = this._v257Cursor, state = this._v257State,
    pending = this._v257Pending, engineRevision = this._v257EngineRevision,
    priorityRemaining = this._v257PriorityRemaining };
  saveObj.trainGrowthState <- this._trainGrowthState;
  if (this._railLongV2Pending != null)
    saveObj.railLongV2Upgrade <- this._railLongV2Pending;
  saveObj.v233LongGood <- LONG_GOODS_STATE;

  OpexSaveAirStrategy(saveObj);
  if (OPEX_AIR_ROLLBACKS.len() > 0) saveObj.airRollbacks <- OPEX_AIR_ROLLBACKS;
  if (AIR_PICKUP_RELEASE.len() > 0) saveObj.airPickupRelease <- AIR_PICKUP_RELEASE;
  if (BRIDGE_RENEW_MODE != 0) {
    saveObj.knownBridgeCount <- this._knownBridgeCount;
    // Same suffix and zero-based cursor as the compact save.
    saveObj.bridgeQueueIndex <- 0;
    saveObj.bridgeRenewalQueue <- OpexBridgeRenewSaveQueue(
      this._bridgeReviewQueue != null && this._bridgeQueueIndex < this._bridgeReviewQueue.len()
        ? this._bridgeReviewQueue.slice(this._bridgeQueueIndex) : []);
  }
  if (this._lastHeadquartersAttemptYear >= 0) saveObj.lastHeadquartersAttemptYear <- this._lastHeadquartersAttemptYear;
  if (this._lastStatueMonth >= 0) saveObj.lastStatueReviewMonth <- this._lastStatueMonth;
  saveObj.pubCampaignMonth <- this._pubCampaignWork == null ? this._pubCampaignMonth : -1;
  if (this._lastAirRenewalReviewMonth >= 0) saveObj.lastAirRenewalReviewMonth <- this._lastAirRenewalReviewMonth;
  if (RAIL_BAND_JOURNAL_STATE != null)
    saveObj.railBandJournal <- RAIL_BAND_JOURNAL_STATE;
  saveObj.lastPublicationByMode <- ASYNC_LAST_PUBLISH_DATE;
  saveObj.generationDeferredSince <- ASYNC_DEFER_SINCE_DATE;
  saveObj.capitalSpendLedger <- CAPEX_SPEND_LEDGER;
  local failures = this._failedTasks;
  local active = this._guardActiveTask;
  /* The VM can stop on the very first catch opcode. Unwinding has already
   * released the frame's token, even before the handler writes the name. */
  if (active != null && active.frame == null) {
    failures = failures != null ? clone failures : {};
    failures[active.name] <- true;
  }
  if (failures != null && failures.len() > 0) saveObj.failedTasks <- failures;
  if (DECISION_LOG && startOps != null) {
    local endOps = AIController.GetOpsTillSuspend();
    local opsSpent = startOps - endOps;
    if (opsSpent < 0) opsSpent = 0;
    local lCount = (this._lines != null) ? this._lines.len() : 0;
    local aCount = (this._abandonedPairs != null) ? this._abandonedPairs.len() : 0;
    local hCount = (this._abandonCounts != null) ? this._abandonCounts.len() : 0;
    local tCount = (this._taskQueue != null) ? this._taskQueue.len() : 0;
    OpexDecide("V262_SAVE", "ops=" + opsSpent + " budget=" + SAVE_OPS_BUDGET + " lines=" + lCount + " abandons=" + aCount + " abandonCounts=" + hCount + " tasks=" + tCount + " full=1");
  }
  saveObj.airRailArbitrationChoice <- OPEX_AIR_RAIL_ARBITRAGE_CHOICE;
  local loopWork = OpexRailLoopSaved(this);
  if (loopWork != null) saveObj.railLoopWork <- loopWork;
  saveObj.railPriceHistory <- OPEX_PRICE_HISTORY;
  // Start peut prendre plusieurs tours. Jusqu'a publication de chaque registre,
  // conserver sa source de Load, meme si les lignes sont deja publiees.
  if (this._loadedFromSave) {
    if (OPEX_RELOAD_AIR_STRATEGY != null) saveObj.airStrategyState = OPEX_RELOAD_AIR_STRATEGY;
    if (typeof this._loadedBuildDates == "array") saveObj.discountBuildDates = this._loadedBuildDates;
    if (typeof this._loadedBuildPassDates == "array") saveObj.chainBuildPassDates = this._loadedBuildPassDates;
    if (this._loadedLongGoodsState != null) saveObj.v233LongGood = this._loadedLongGoodsState;
    if (this._reloadDroppedRailSearch) saveObj.railSearchPending = true;
    if (typeof RAIL_BAND_JOURNAL_RELOAD == "table") saveObj.railBandJournal <- RAIL_BAND_JOURNAL_RELOAD;
    if ((this._loadedRightsTargets != null || this._loadedFreedTowns != null)
        && OpexSavedRightsAllowed(saveObj.level)) {
      if (typeof this._loadedRightsTargets == "table") saveObj.exclusiveRightsTargets <- this._loadedRightsTargets;
      if (typeof this._loadedFreedTowns == "table") saveObj.townsFreedFromRights <- this._loadedFreedTowns;
    }
    if (BRIDGE_RENEW_MODE != 0) {
      if (typeof this._loadedBridgeCount == "integer")
        saveObj.knownBridgeCount = this._loadedBridgeCount;
      if (typeof this._loadedBridgeQueue == "array") {
        saveObj.bridgeRenewalQueue = this._loadedBridgeQueue;
        if (typeof this._loadedBridgeQueueIndex == "integer") saveObj.bridgeQueueIndex = this._loadedBridgeQueueIndex;
      }
    }
  }
  return saveObj;
}
// Les grandes flottes peuvent depasser le temps accorde a Load. Renommer les
// champs au debut de Start, avant toute reparation. Si le jeu sauvegarde au
// milieu de la reprise, la valeur existe toujours sous au moins un des noms.
function OpexRestoreLineFieldNames(lines)
{
  if (typeof lines != "array") return;
  local previousNames = {
    airRouteKind = "c121Arm",
    lastExtraPlaneProfit = "c121LastMarginalProfit",
    lastExtraPlaneRevenue = "c121LastMarginalRevenue",
    extraPlaneDepreciation = "c121MarginalAmort",
    extraPlaneQuoteFleetSize = "c121MarginalBaseVehicles",
    profitBeforeAirGrowth = "c121MarginalBaselineProfit",
    revenueBeforeAirGrowth = "c121MarginalBaselineRevenue",
    planesBeforeAirGrowth = "c121MarginalBaselineVehicles",
    airGrowthReviewYear = "c121MarginalObserveYear",
    extraPlaneProfit = "c121MarginalProfit",
    extraPlaneRevenue = "c121MarginalRevenue",
    extraPlaneRunningCost = "c121MarginalRunning",
    airGrowthSampleCount = "c121MarginalSamples",
    rawAirRevenueAnnual = "c121RawRevenueAnnual",
    airRevenueRatioPermille = "c121RealizationPm",
    openingAirRevenueRatioPermille = "c121RealizationPmAtBuild",
    airRevenueRatioYear = "c121RealizationYear",
    depreciationPerPlane = "c121VehicleAmortPerPlane",
    railCashRefusalMonth = "c50_rail_cash_ym",
    roadReviewCountedMonth = "c50_road_ym",
    airDemandCountedMonth = "c50_want_ym",
    cumulativePredictedProfit = "c70Pred",
    cumulativeRealizedProfit = "c70Real",
    railSiteRepaired = "eb6Repaired",
    directionalRailLine = "v190Directional",
    sharedFreightStationId = "v233SharedStationId",
    tandemTrains = "v271Tandem",
  };
  foreach (line in lines) {
    if (typeof line != "table") continue;
    // Finish an interrupted postal purge before identity repair can adopt
    // other aircraft. A second Save here can safely repeat the same calculation.
    if ("mailPurgeTotal" in line) {
      line.airMailReplace = line.mailPurgeTotal - line.mailPlanes.len();
      delete line.mailPurgeTotal;
    }
    foreach (current, previous in previousNames) {
      if (!(previous in line)) continue;
      if (!(current in line)) line[current] <- line[previous];
      delete line[previous];
    }
  }
}

function OpexAI::Load(version, data)
{
  // Anciennes parties : lire aussi les noms employes jusqu'a la version 1.0.3.
  // Une valeur deja enregistree sous le nouveau nom a priorite, meme si elle vaut zero.
  if (typeof data == "table") {
    local previousNames = {
      airStrategyState = "c121Strategy",
      junctionRepairLines = "c41RailJunctionLines",
      signalRepairLines = "c41RailSignalLines",
      discountBuildDates = "c69BuildDates",
      chainBuildPassDates = "c75PassDates",
      savedLayerRevisions = "c76Revisions",
      savedActiveWorker = "c80ActiveWorker",
      savedReactiveQueue = "c80ReactiveQueue",
      railBandJournal = "eb14RailJournal",
      capitalSpendLedger = "eb7Ledger",
      generationDeferredSince = "po02DeferSince",
      lastPublicationByMode = "po02LastPublishDate",
      lastStatueReviewMonth = "v249StatueMonth",
      townsFreedFromRights = "v250Freed",
      exclusiveRightsTargets = "v250Targets",
      lastAirRenewalReviewMonth = "v252RefreshMonth",
      locomotiveRenewalState = "v257RailRefresh",
      bridgeQueueIndex = "v259Cursor",
      knownBridgeCount = "v259KnownBridgesCount",
      bridgeRenewalQueue = "v259Queue",
      airRailArbitrationChoice = "v275Choice",
      trainGrowthState = "v284Growth",
      lastHeadquartersAttemptYear = "v292LastHqTryYear",
    };
    foreach (current, previous in previousNames) {
      if (!(current in data) && previous in data) data[current] <- data[previous];
    }
  }

  OPEX_RELOAD_LEVEL = OpexRestoreLevel(version, data);
  this._failedTasks = data != null && ("failedTasks" in data) && typeof data.failedTasks == "table"
      ? clone data.failedTasks : {};
  // Une tache arretee apres une erreur doit le rester, meme si la partie
  // enregistree l'inscrit encore sous son ancien nom.
  if (this._failedTasks.len() > 0) {
    local previousTasks = {
      repair_rail_signals = "c41_rail_signals",
      repair_rail_junction = "c41_rail_junction",
      town_statue = "v249_statue",
      buy_exclusive_rights = "v250_rights",
      renew_aircraft = "v252_air_engine_refresh",
    };
    foreach (current, previous in previousTasks) {
      if (!(previous in this._failedTasks)) continue;
      this._failedTasks[current] <- this._failedTasks[previous];
      delete this._failedTasks[previous];
    }
  }
  /* The first portfolio needs catalog even if an older save quarantined it. */
  if ("catalog" in this._failedTasks) delete this._failedTasks.catalog;
  LONG_GOODS_STATE = null;
  this._loadedLongGoodsState = null;
  this._po01cJob = null;
  this._po01cPending = false;
  this._asyncLineSnapshot = null;
  this._lastAsyncGenerationTick = -1;
  RAIL_BAND_JOURNAL_STATE = null;
  /* Settings are not loaded yet: defer the band ON/OFF decision until Start(). */
  RAIL_BAND_JOURNAL_RELOAD = data != null && ("railBandJournal" in data)
      ? data.railBandJournal : null;
  CANDIDATE_SLICE_TASK = null;
  if (this._taskQueue != null) foreach (task in this._taskQueue) {
    if ("candidateSliceState" in task) delete task.candidateSliceState;
    if ("candidateSliceRequest" in task) delete task.candidateSliceRequest;
    if ("slicedRailCandidates" in task) delete task.slicedRailCandidates;
    if ("slicedRoadCandidates" in task) delete task.slicedRoadCandidates;
    if ("slicedCandidateBatches" in task) delete task.slicedCandidateBatches;
  }
  this._loadedFromSave = true;
  this._reloadTaskDue = null;
  OPEX_RELOAD_AIR_STRATEGY = null;
  OPEX_AIR_ROLLBACKS = [];
  AIR_PICKUP_RELEASE = [];
  AIR_PICKUP_ARMED = {};
  AIR_PICKUP_ORDER = [];
  ASYNC_DEFER_SINCE_DATE = { road = 0, water = 0, fleet = 0 };
  ASYNC_DEFER_RETRY_STATE = null;
  if (data == null) { OPEX_AIR_RAIL_ARBITRAGE_CHOICE = 0; return; }
  if (("v233LongGood" in data) && typeof data.v233LongGood == "table")
    this._loadedLongGoodsState = data.v233LongGood;
  if ("airRollbacks" in data) OPEX_AIR_ROLLBACKS = OpexLoadAirRollbacks(data.airRollbacks);
  if (("airPickupRelease" in data) && typeof data.airPickupRelease == "array") {
    foreach (record in data.airPickupRelease)
      if (OpexAirPickupReleaseValid(record)) AIR_PICKUP_RELEASE.append(record);
  }
  if ("airStrategyState" in data) OPEX_RELOAD_AIR_STRATEGY = OpexLoadAirStrategy(data.airStrategyState);
  if ("generationStage" in data) this._generationStage = data.generationStage;
  if ("generationStageMonth" in data) this._generationStageMonth = data.generationStageMonth;
  if ("lastFreightCargo" in data) this._lastFreightCargo = data.lastFreightCargo;
  if ("bootstrapFreightCargo" in data) this._bootstrapFreightCargo = data.bootstrapFreightCargo;
  if ("nextLineId" in data) this._nextLineId = data.nextLineId;
  if ("lastCatalogMonth" in data) this._lastCatalogMonth = data.lastCatalogMonth;
  if ("lastReportYear" in data) this._lastReportYear = data.lastReportYear;
  if ("startYear" in data) this._startYear = data.startYear;
  if ("airBuilt" in data) this._airBuilt = data.airBuilt;
  /* Globales que ni OpexLoadSettings ni Start() ne remettent a zero. */
  if ("modePrioState" in data) MODE_PRIO_STATE = data.modePrioState;
  if ("modePrioRa" in data) MODE_PRIO_RA = data.modePrioRa;
  if ("waterBuilt" in data) this._waterBuilt = data.waterBuilt;
  if ("abandonedPairs" in data && data.abandonedPairs != null) {
    this._abandonedPairs = {};
    foreach (key, val in data.abandonedPairs) this._abandonedPairs[key] <- val;
  }
  /* Copier les cinq slots pour qu'une sauvegarde sans fleet
   * ne reintroduise pas l'index manquant. */
  if (("lastPublicationByMode" in data) && typeof data.lastPublicationByMode == "table") {
    local src = data.lastPublicationByMode;
    local restored = { air = 0, rail = 0, road = 0, water = 0, fleet = 0 };
    if (("air" in src) && typeof src.air == "integer") restored.air = src.air;
    if (("rail" in src) && typeof src.rail == "integer") restored.rail = src.rail;
    if (("road" in src) && typeof src.road == "integer") restored.road = src.road;
    if (("water" in src) && typeof src.water == "integer") restored.water = src.water;
    if (("fleet" in src) && typeof src.fleet == "integer") restored.fleet = src.fleet;
    ASYNC_LAST_PUBLISH_DATE = restored;
  }
  // Load runs before settings; accept only known, non-negative integer dates.
  if (("generationDeferredSince" in data) && typeof data.generationDeferredSince == "table") {
    foreach (mode in ["road", "water", "fleet"]) {
      if ((mode in data.generationDeferredSince) && typeof data.generationDeferredSince[mode] == "integer"
          && data.generationDeferredSince[mode] >= 0) ASYNC_DEFER_SINCE_DATE[mode] = data.generationDeferredSince[mode];
    }
  }
  if (("capitalSpendLedger" in data) && typeof data.capitalSpendLedger == "table")
    CAPEX_SPEND_LEDGER = data.capitalSpendLedger;
  /* Load s'execute avant les reglages : restaurer la transaction physique
   * d'agrandissement de quais (moteur partage avec INVEST-STALL). */
  if (("railLongV2Upgrade" in data) && typeof data.railLongV2Upgrade == "table")
    this._railLongV2Pending = data.railLongV2Upgrade;
  if ("abandonCounts" in data && data.abandonCounts != null) this._abandonCounts = data.abandonCounts;
  if ("lastRepayMonth" in data) this._lastRepayMonth = data.lastRepayMonth;
  if ("taskCycle" in data) this._taskCycle = data.taskCycle;
  if ("taskCursor" in data) this._taskCursor = data.taskCursor;
  if ("locomotiveRenewalState" in data && typeof data.locomotiveRenewalState == "table") {
    local railRefresh = data.locomotiveRenewalState;
    this._v257Cursor = ("cursor" in railRefresh && typeof railRefresh.cursor == "integer") ? railRefresh.cursor : 0;
    this._v257State = ("state" in railRefresh && typeof railRefresh.state == "table") ? railRefresh.state : null;
    this._v257Pending = ("pending" in railRefresh && typeof railRefresh.pending == "table") ? railRefresh.pending : null;
    this._v257EngineRevision = ("engineRevision" in railRefresh) ? railRefresh.engineRevision : -1;
    this._v257PriorityRemaining = ("priorityRemaining" in railRefresh) ? railRefresh.priorityRemaining : 0;
  }
  if ("vehiclesToRetire" in data && data.vehiclesToRetire != null) this._vehiclesToRetire = data.vehiclesToRetire;
  if ("unprofitableStreaks" in data && data.unprofitableStreaks != null) this._unprofitableStreaks = data.unprofitableStreaks;
  if ("activeSubsidies" in data && data.activeSubsidies != null) this._activeSubsidies = data.activeSubsidies;
  /* 11.6/11.7 : aucune lecture du monde ici. Les validations VehicleID/LineID attendent
   * _reconcileAfterLoad(), appele depuis Start() apres OpexLoadSettings(). Les sauvegardes
   * stateVersion=1 n'ont simplement pas ces champs et gardent les valeurs constructeur. */
  if ("railExpansion" in data) this._railExpansion = OpexLoadRailExpansion(data.railExpansion);
  /* Load precede OpexLoadSettings : ne pas tester la globale encore a 0 ici. */
  if (("trainGrowthState" in data) && typeof data.trainGrowthState == "table") {
    this._trainGrowthState = data.trainGrowthState;
    local oldInput = "v233Input";
    if ("pending" in this._trainGrowthState && typeof this._trainGrowthState.pending == "table") {
      local pending = this._trainGrowthState.pending;
      if (oldInput in pending) {
        if (!("checksGoodsInput" in pending)) pending.checksGoodsInput <- pending[oldInput];
        delete pending[oldInput];
      }
    }
    this._coachRecovery = ("pending" in data.trainGrowthState) && data.trainGrowthState.pending != null
        && ("coach" in data.trainGrowthState.pending);
  }
  this._reloadDroppedRailSearch = ("railSearchPending" in data) && data.railSearchPending;
  if (("dynamicBatchPending" in data) && data.dynamicBatchPending) {
    this._projects = null;
    this._ranked = null;
    this._portfolioInvalidated = true;
  }
  if ("signalRepairLines" in data && data.signalRepairLines != null) {
    this._signalRepairLines = OpexCopyBoolTable(data.signalRepairLines);
  }
  if ("junctionRepairLines" in data && data.junctionRepairLines != null) {
    this._junctionRepairLines = OpexCopyBoolTable(data.junctionRepairLines);
  }
  /* Cle par nom : l'ordre de la file peut evoluer entre deux versions de l'IA. */
  if ("taskDue" in data && typeof data.taskDue == "table" && this._taskQueue != null) {
    this._reloadTaskDue = data.taskDue;
    foreach (task in this._taskQueue) {
      local key = OpexTaskExternalName(task);
      if (key in data.taskDue && typeof data.taskDue[key] == "integer")
        task.dueCycle = data.taskDue[key];
    }
  }
  /* Load() precede OpexLoadSettings() : ne jamais conditionner la restauration
   * la file et les revisions aux drapeaux runtime, encore a leurs valeurs globales false ici. */
  if ("savedReactiveQueue" in data && data.savedReactiveQueue != null) {
    this._reactiveQueue = OpexLoadReactiveQueue(data.savedReactiveQueue);
  }
  if ("savedActiveWorker" in data && data.savedActiveWorker != null) {
    this._activeWorker = OpexLoadActiveWorker(data.savedActiveWorker);
  }
  if ("savedLayerRevisions" in data && data.savedLayerRevisions != null) {
    this._loadLayerRevisions(data.savedLayerRevisions);
  }
  if ("exclusiveRightsTargets" in data) this._loadedRightsTargets = data.exclusiveRightsTargets;
  if ("townsFreedFromRights" in data) this._loadedFreedTowns = data.townsFreedFromRights;
  if ("knownBridgeCount" in data) this._loadedBridgeCount = data.knownBridgeCount;
  if ("bridgeQueueIndex" in data) this._loadedBridgeQueueIndex = data.bridgeQueueIndex;
  if ("bridgeRenewalQueue" in data) this._loadedBridgeQueue = data.bridgeRenewalQueue;
  this._lastHeadquartersAttemptYear = ("lastHeadquartersAttemptYear" in data) ? data.lastHeadquartersAttemptYear : -1;
  this._lastStatueMonth = ("lastStatueReviewMonth" in data) ? data.lastStatueReviewMonth : -1;
  this._pubCampaignMonth = ("pubCampaignMonth" in data) ? data.pubCampaignMonth : -1;
  this._lastAirRenewalReviewMonth = ("lastAirRenewalReviewMonth" in data) ? data.lastAirRenewalReviewMonth : -1;
  /* memoire transitoire du seuil de selection du stock rail, remise a 0 au rechargement. */
  this._railStockLastFundedScore = 0.0;
  this._railStockLastFundedDate = -1;
  /* Full saves have a lines slot even before the first line is built. */
  if ("lines" in data) {
    this._pendingLines = data.lines;
    this._loadedBuildDates = ("discountBuildDates" in data) ? data.discountBuildDates : null;
    this._loadedBuildPassDates = ("chainBuildPassDates" in data) ? data.chainBuildPassDates : null;
  } else {
    /* Ignore legacy cadence histories in compact saves. */
    this._loadedBuildDates = null;
    this._loadedBuildPassDates = null;
  }
  /* Une ancienne sauvegarde n'est pas une nouvelle partie sans observation. */
  OPEX_AIR_RAIL_ARBITRAGE_CHOICE = ("airRailArbitrationChoice" in data) ? data.airRailArbitrationChoice : 0;
  RAIL_LOOP_WORK = ("railLoopWork" in data) ? data.railLoopWork : null;
  if ("railPriceHistory" in data) OPEX_PRICE_HISTORY = data.railPriceHistory;
}
/* Load tourne trop tot et sous DisableDoCommandScope : la verification du monde est donc faite
 * ici, apres les reglages. Les stationA/stationB sont des TUILES, jamais des StationID. */
function OpexAirportAwaitingRepair(line)
{
  return "AIR_UPGRADE" in this && AIR_UPGRADE.ticket != null
      && OpexAirUpgradeTouched([line], AIR_UPGRADE.ticket).len() > 0;
}

function OpexAI::_reconcileAfterLoad()
{
  /* appliquer seulement apres OpexLoadSettings, qui efface la pression. */
  OpexRestoreAirStrategy(OPEX_RELOAD_AIR_STRATEGY);
  OPEX_RELOAD_AIR_STRATEGY = null;
  if ("_renewOffResume" in this && !this._renewOffResume()) OpexRenewRetryInstall(this);
  OpexAirReconcileRollbacks();
  /* Restaurer les dates et facteurs APRES OpexLoadSettings() et les remises a zero de Start(). */
  if (this._loadedBuildDates != null && typeof this._loadedBuildDates == "array") {
    DISCOUNT_BUILD_DATES = this._loadedBuildDates;
  }
  if (this._loadedBuildPassDates != null && typeof this._loadedBuildPassDates == "array") {
    CHAIN_BUILD_PASS_DATES = this._loadedBuildPassDates;
  }
  if (this._rightsTargetsByTown != null) {
    if (this._loadedRightsTargets != null && typeof this._loadedRightsTargets == "table") {
      this._rightsTargetsByTown = {};
      foreach (townId, mark in this._loadedRightsTargets) this._rightsTargetsByTown.rawset(townId, typeof mark == "integer" ? mark : 1);
    }
    if (this._loadedFreedTowns != null && typeof this._loadedFreedTowns == "table") {
      this._freedRightsTowns = {};
      foreach (townId, mark in this._loadedFreedTowns) this._freedRightsTowns.rawset(townId, 1);
    }
  }
  this._loadedRightsTargets = null;
  this._loadedFreedTowns = null;
  this._loadedBuildDates = null;
  this._loadedBuildPassDates = null;

  local saved = 0;
  local kept = 0;
  local dropped = 0;
  local purgedVehicles = 0;
  local liveLines = [];
  if (this._pendingLines != null) {
    if (typeof this._pendingLines != "array") {
      AILog.Warning("OpexAI: loaded lines is not an array (got " + typeof this._pendingLines + "), ignoring.");
    } else {
      foreach (line in this._pendingLines) {
        saved++;
        if (typeof line != "table") {
          dropped++;
          AILog.Warning("OpexAI: invalid line entry in savegame (expected table, got " + typeof line + "), skipping.");
          continue;
        }
        // Repair legacy counters in the resumable pass. Load has MAX_SL_OPS
        // for the entire fleet, even when the game allows longer ticks.
        /* Older saves could publish either year before its counters. */
        if ("cityStatsYear" in line) {
          if (!("cityStatsLegs" in line)) line.cityStatsLegs <- 0;
          if (!("cityStatsTransfer" in line)) line.cityStatsTransfer <- false;
        }
        /* A year without its counters proves nothing. Never guess an interrupted
         * rollover: master and current saves are ambiguous there. Redoing it may
         * archive 0 legs, which only skips one yearly review. */
        if (("cityLastStatsYear" in line)
            && (!("cityLastStatsLegs" in line) || !("cityLastStatsTransfer" in line)))
          delete line.cityLastStatsYear;
        if (!("stationA" in line) || !("stationB" in line) ||
            !AIMap.IsValidTile(line.stationA) || !AIMap.IsValidTile(line.stationB)) {
          if ("airPickup" in line) OpexAirPickupQueueRelease(line);
          dropped++;
          continue;
        }
      local stationA = AIStation.GetStationID(line.stationA);
      local stationB = AIStation.GetStationID(line.stationB);
      if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB) ||
          !AICompany.IsMine(AITile.GetOwner(line.stationA)) ||
          !AICompany.IsMine(AITile.GetOwner(line.stationB))) {
        if (!("airSwapFailed" in line) && !::OpexAirportAwaitingRepair(line)) {
          if ("airPickup" in line) OpexAirPickupQueueRelease(line);
          dropped++;
          continue;
        }
      }
      /* ROAD100-14 : les deux terminus historiques valides suffisent pour
       * conserver la ligne. Un arret A1 disparu, corrompu ou joint a une
       * ancienne gare ne doit PAS faire perdre la ligne ni provoquer des
       * commandes monde pendant la reconciliation. task_road effectuera la
       * reparation des ordres plus tard, hors Load. Chemin sans tour intact. */
      if (("mode" in line) && line.mode == "road" &&
          ("kind" in line) && line.kind == "pax" &&
          ("road100TourActive" in line) && line.road100TourActive) {
        local tourValid = ("road100TourStops" in line) &&
            typeof line.road100TourStops == "array" &&
            line.road100TourStops.len() == 4;
        local tourReason = "SHAPE";
        if (tourValid) {
          foreach (tourTile in line.road100TourStops) {
            if (typeof tourTile != "integer") {
              tourValid = false;
              tourReason = "TYPE";
              break;
            }
          }
        }
        if (tourValid && (line.road100TourStops[0] != line.stationA ||
            line.road100TourStops[1] != line.stationB ||
            line.road100TourStops[3] != line.stationB ||
            line.road100TourStops[2] == line.stationA ||
            line.road100TourStops[2] == line.stationB)) {
          tourValid = false;
          tourReason = "ORDERS";
        }
        if (tourValid) {
          local tourTileA1 = line.road100TourStops[2];
          if (!AIMap.IsValidTile(tourTileA1) ||
              !AIRoad.IsRoadStationTile(tourTileA1)) {
            tourValid = false;
            tourReason = "TILE";
          } else {
            local tourStationA1 = AIStation.GetStationID(tourTileA1);
            if (!AIStation.IsValidStation(tourStationA1) ||
                tourStationA1 == stationA || tourStationA1 == stationB ||
                !AICompany.IsMine(AITile.GetOwner(tourTileA1))) {
              tourValid = false;
              tourReason = "STATION";
            }
          }
        }
        if ("road100TourNeedsRepair" in line) line.road100TourNeedsRepair = !tourValid;
        else line.road100TourNeedsRepair <- !tourValid;
        if (!tourValid && DECISION_LOG) {
          OpexDecide("ROAD100_TOUR", "phase=load_repair line=" +
              (("lineId" in line) ? line.lineId : -1) +
              " reason=" + tourReason);
        }
      }
      /* ROAD100-20 : reconciliation des satellites PORTFOLIO au chargement.
       * Si un quai satellite a ete detruit hors jeu, recalculer nStopsA/B
       * et nettoyer la liste des tuiles pour ne laisser aucun plafond fantome. */
      if (("mode" in line) && line.mode == "road" &&
          ("road100PaxPortfolio" in line) &&
          line.road100PaxPortfolio != null) {
        local portValid = typeof line.road100PaxPortfolio == "table";
        if (!portValid) {
          line.nStopsA = 1;
          line.nStopsB = 1;
          line.road100PaxPortfolio = null;
        } else {
          local port = line.road100PaxPortfolio;
          local roots = [line.stationA, line.stationB];
          local ids = [
            ("stationA" in port && port.stationA != null) ? port.stationA : stationA,
            ("stationB" in port && port.stationB != null) ? port.stationB : stationB
          ];
          local stopsArrays = [
            ("stopsA" in port && typeof port.stopsA == "array") ? port.stopsA : null,
            ("stopsB" in port && typeof port.stopsB == "array") ? port.stopsB : null
          ];
          for (local side = 0; side < 2; side++) {
            local root = roots[side];
            local rootId = ids[side];
            local rootOk = typeof root == "integer" && AIMap.IsValidTile(root)
                && AIRoad.IsRoadStationTile(root)
                && AICompany.IsMine(AITile.GetOwner(root))
                && rootId >= 0 && AIStation.IsValidStation(rootId)
                && AIStation.GetStationID(root) == rootId;
            local remaining = [];
            if (rootOk && stopsArrays[side] != null) {
              foreach (sat in stopsArrays[side]) {
                if (typeof sat == "integer" && AIMap.IsValidTile(sat)
                    && AIRoad.IsRoadStationTile(sat)
                    && AICompany.IsMine(AITile.GetOwner(sat))
                    && AIStation.GetStationID(sat) == rootId) {
                  remaining.append(sat);
                }
              }
            }
            if (side == 0) {
              port.stopsA = remaining;
              line.nStopsA = 1 + remaining.len();
            } else {
              port.stopsB = remaining;
              line.nStopsB = 1 + remaining.len();
            }
          }
        }
      }
      /* Les camions sont identifies par leurs ordres : ne pas reecrire le champ vehicles d'une
       * ligne route, meme si une ancienne version l'a laisse dans la table. */
      if ((!("mode" in line) || line.mode != "road") && ("vehicles" in line) && line.vehicles != null) {
        local liveVehicles = [];
        foreach (vehicle in line.vehicles) {
          if (AIVehicle.IsValidVehicle(vehicle)) liveVehicles.append(vehicle);
          else purgedVehicles++;
        }
        /* Un compte reste trop haut fait refuser toute croissance a la ligne jusqu'au prochain achat. */
        if (liveVehicles.len() != line.vehicles.len()) {
          if ("vehCount" in line) line.vehCount = liveVehicles.len();
          // Le premier numero a pu disparaitre. S'il est reattribue, la
          // recherche par line.vehicle ne doit pas voler la nouvelle ligne.
          if (("vehicle" in line) && line.vehicle >= 0 && !AIVehicle.IsValidVehicle(line.vehicle))
            line.vehicle = liveVehicles.len() > 0 ? liveVehicles[0] : -1;
        }
        line.vehicles = liveVehicles;
      }
      /* air_mail_planes : meme purge du registre postal ; un avion disparu pendant la
       * suspension ouvre un droit de remplacement, comme un crash vu par la revue. */
      if (("mailPlanes" in line) && line.mailPlanes != null) {
        local liveMail = [];
        foreach (vehicle in line.mailPlanes)
          if (AIVehicle.IsValidVehicle(vehicle)) liveMail.append(vehicle);
        local lost = line.mailPlanes.len() - liveMail.len();
        // Keep the same invariant as OpexAirMailPurge across another Save.
        local credit = lost > 0 && ("airMailReplace" in line);
        if (credit) line.rawset("mailPurgeTotal", line.mailPlanes.len() + line.airMailReplace);
        line.mailPlanes = liveMail;
        if (credit) {
          line.airMailReplace += lost;
          delete line.mailPurgeTotal;
        }
      }
      /* Les sauvegardes anciennes ne portent pas le moteur de secours.
       * Tant qu'un appareil/navire vit encore, migrer cette metadonnee ici pour
       * qu'un prochain crash puisse etre reconstruit sans template. */
      if ((("mode" in line) && (line.mode == "air" || line.mode == "water")) &&
          !(("refleetEngine" in line) && line.refleetEngine >= 0)) {
        local template = null;
        if (("vehicles" in line) && line.vehicles != null) {
          foreach (vehicle in line.vehicles) {
            if (AIVehicle.IsValidVehicle(vehicle)) { template = vehicle; break; }
          }
        }
        if (template == null && ("vehicle" in line) && AIVehicle.IsValidVehicle(line.vehicle)) {
          template = line.vehicle;
        }
        if (template != null) line.refleetEngine <- AIVehicle.GetEngineType(template);
      }
      /* ROAD1Y mail_pax: clone in OpexSaveProjectLine already keeps kind,
       * parentLineId, mailChildLineId and road1yMailTryMonth. Old saves omit them. */
      if (("mode" in line) && line.mode == "road") {
        if (!("parentLineId" in line)) line.parentLineId <- -1;
        if (!("mailChildLineId" in line)) line.mailChildLineId <- -1;
        if (!("road1yMailTryMonth" in line)) line.road1yMailTryMonth <- -1;
      }
      if ("airPickup" in line) OpexAirPickupRestore(this, line);
      liveLines.append(line);
      kept++;
    }
  }
  }
  // Save can interrupt reconciliation before the first main loop.
  if (SAVE_FULL_STATE && liveLines.len() >= SAVE_PROJECTION_MIN_LINES)
    this._saveProjectionPrev = OpexSaveProjectionBuild(this, null, liveLines);
  /* Load precede OpexLoadSettings : notifier les revisions du filtre ici apres OpexLoadSettings(). */
  this._lines = liveLines;
  if (LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  if (LARGE_MAP_SITE_CACHE) OPEX_AIR_ROLLBACK_REVISION++;
  // Des ici Save() projette _lines : la suite peut y ecrire des flottants.
  this._pendingLines = null;
  this._reconcileRailBandJournal();
  OpexLocoReplaceReconcile(this);
  if (this._railLongV2Pending != null) OpexRailLongReconcile(this);
  OpexRailGrowReconcile(this);
  if (this._trainGrowthState != null && ("crowdParked" in this._trainGrowthState)) OpexReloadRailPaxCrowd(this);
  OpexLongGoodsReconcileGrowth(this);
  /* recalcul des facteurs APRES la reconstitution de this._lines. Appele plus haut, il
   * tournait sur la liste encore vide et remettait tous les facteurs a 1 (mesure 2026-09-22). */
  OpexRealizationRecomputeAll(this._lines);
  OpexAirRecomputeRealization(this._lines);
  OpexEstimRecomputeRevenueFactors(this._lines);

  local selfComp = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  foreach (line in this._lines) {
    if (line == null || typeof line != "table") continue;
    if (!("bridges" in line) || line.bridges == null || typeof line.bridges != "array") {
      line.bridges <- [];
    } else {
      local liveBridges = [];
      foreach (b in line.bridges) {
        if (b != null && typeof b == "table" && ("start" in b) && ("end" in b) &&
            AIBridge.IsBridgeTile(b.start) && AIBridge.GetOtherBridgeEnd(b.start) == b.end &&
            AITile.GetOwner(b.start) == selfComp) {
          liveBridges.append(b);
        }
      }
      line.bridges = liveBridges;
    }
  }

  if (BRIDGE_RENEW_MODE != 0) {
    if (this._loadedBridgeCount != null) this._knownBridgeCount = this._loadedBridgeCount;
    if (this._loadedBridgeQueue != null) {
      // Legacy saves kept a cursor into the unfiltered list. Slice before filtering.
      local pending = this._loadedBridgeQueue;
      if (this._loadedBridgeQueueIndex != null && this._loadedBridgeQueueIndex > 0)
        pending = this._loadedBridgeQueueIndex < pending.len() ? pending.slice(this._loadedBridgeQueueIndex) : [];
      this._bridgeQueueIndex = 0;
      this._bridgeReviewQueue = OpexBridgeRenewLoadQueue(pending, this._lines);
    }
  }
  this._loadedBridgeCount = null;
  this._loadedBridgeQueue = null;
  this._loadedBridgeQueueIndex = null;

  /* rail_double_link : rames arretees a quai par une conversion en attente (etat non sauvegarde) relancees, tout reglage. */
  OpexRailDoubleLinkThawAfterLoad(this._lines);
  local railExpansion = this._reconcileRailExpansionAfterLoad();

  /* _railSearch contient un pathfinder/segmented search vivant, qui n'est pas persiste.
   * Si Save() l'a vu actif, abandon explicite puis reconstruction immediate du portefeuille. */
  local droppedRailSearch = this._reloadDroppedRailSearch ? 1 : 0;
  if (this._reloadDroppedRailSearch) {
    this._railSearch = null;

    this._projects = null;
    this._ranked = null;
    if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=raise site=reconcile_after_load was=" + (this._portfolioInvalidated ? 1 : 0));
    this._portfolioInvalidated = true;
    if (this._taskQueue != null) {
      foreach (task in this._taskQueue) {
        if (task.name == "catalog") {
          task.enabled = true;
          task.dueCycle = this._taskCycle;
          break;
        }
      }
    }
  }
  this._reloadDroppedRailSearch = false;
  this._initRailSearchSlots();

  /* au rechargement, un travailleur "rail_search" ou "rail_stock" restaure sans
   * _railSearch (qui n'est pas sauvegarde) doit etre abandonne proprement. */
  if (this._activeWorker != null && (this._activeWorker.kind == "rail_search" || this._activeWorker.kind == "rail_stock") && this._railSearch == null) {
    OpexWorkerCancel(this._activeWorker);
    this._activeWorker = null;
  }

  /* le stock de traces rail est reconstructible / transitoire (non persiste). */
  this._railReadyStock = {};
  /* la table de retrait temporaire des paires est reconstructible. */
  this._railStockCooldown = {};
  /* aerien : la liste de preparation et l'A* en cours ne sont pas sauves. On recalcule. */
  this._rankedRailPrepCandidates = null;
  this._railPrepRankingMonth = -1;
  this._railPrepOnHold = false;
  this._railPrepYieldLogged = false;
  this._cheapestLiveAirCapitalGBP = -1;

  /* le travailleur regen_candidates retrouve son instance (non sauvegardee). */
  if (this._activeWorker != null && this._activeWorker.kind == "regen_candidates") {
    this._activeWorker.ai <- this;
  }

  this._signalRepairLines = this._filterPersistedRailRepairQueue(this._signalRepairLines);
  this._junctionRepairLines = this._filterPersistedRailRepairQueue(this._junctionRepairLines);
  this._rearmPersistedRailRepairTasks();

  this._purgeUnprofitableStreaks();
  if (this._vehiclesToRetire != null) {
    local staleRetireTickets = [];
    foreach (vehicle, ignored in this._vehiclesToRetire) {
      if (!AIVehicle.IsValidVehicle(vehicle)) staleRetireTickets.append(vehicle);
    }
    foreach (vehicle in staleRetireTickets) {
      if (vehicle in this._vehiclesToRetire) delete this._vehiclesToRetire[vehicle];
    }
  }
  {
    this._regenerateAfterLoad = true;
  }
  if (FAIR_PLAY_COURTESY && _budgetSignIds != null) {
    OpexClearBudgetSigns(_budgetSignIds);
  }
  /* Sans sonde : cette unique preuve doit toujours accompagner un rechargement, jamais une partie neuve. */
  OpexDecide("LOAD_RECONCILE", "saved=" + saved + " kept=" + kept + " dropped=" + dropped
             + " vehicles_purged=" + purgedVehicles
             + " rail_expansion_restored=" + railExpansion.restored
             + " rail_expansion_completed=" + railExpansion.completed
             + " rail_expansion_dropped=" + railExpansion.dropped
             + " rail_expansion_promoted=" + railExpansion.promoted
             + " rail_expansion_pending_recovered=" + railExpansion.pending_recovered
             + " rail_expansion_ambiguous_aborted=" + railExpansion.ambiguous_aborted
             + " rail_search_dropped=" + droppedRailSearch
             + " rail_signal_queue=" + this._signalRepairLines.len()
             + " rail_junction_queue=" + this._junctionRepairLines.len());

  /* Restaurer les arrets apres la validation des lignes et avant la revue. */
  foreach (line in this._lines) {
    if (!("road1ySpreadA" in line)) continue;
    OpexRoadSpreadCountStops(line);
    if (this._saveProjection != null) {
      OpexSaveProjectionDrop(this, line);
      this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
  }
  ROAD_BUS_SITE_CACHE.clear();
  ROAD_SAVED_STOPS_ACTIVE = false;
  foreach (line in this._lines) {
    if (!("mode" in line) || line.mode != "road") continue;
    if ((("kind" in line) && line.kind == "mail_pax")
        || (("mailChildLineId" in line) && line.mailChildLineId >= 0)) {
      ROAD_SAVED_STOPS_ACTIVE = true;
    }
    if (ROAD_BUS_EXTRA_STOPS_MAX > 0 || ("road1yExtraStops" in line) || ("road1yExtraPending" in line)) {
      ROAD_SAVED_STOPS_ACTIVE = true;
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexBusDistrictCleanupExtraStop(line);
      OpexBusDistrictReconcileStops(line);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
  }
  OpexRailLoopAfterLoad(this);
}

// Un ID recycle peut deja appartenir a une autre ligne. Le repli de
// OpexFindLineForVehicle sur une seule gare confond les lignes d'un meme hub.
function OpexReviewFleetVehicle(lines, source, v)
{
  if (typeof v != "integer" || !AIVehicle.IsValidVehicle(v) || !AIVehicle.IsPrimaryVehicle(v)) return false;
  local kind = AIVehicle.GetVehicleType(v);
  if (kind != OpexLineVehicleType(source)) return false;
  foreach (line in lines) {
    if (line == source) continue;
    if ("vehicle" in line && line.vehicle == v) return false;
    foreach (field in ["vehicles", "scrapVehicles", "mailPlanes"]) {
      if (!(field in line) || typeof line[field] != "array") continue;
      foreach (known in line[field]) if (known == v) return false;
    }
    // Notamment les lignes routieres sans inventaire.
    if (OpexLineVehicleType(line) == kind
        && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationA))
        && OpexVehicleServesStation(v, AIStation.GetStationID(line.stationB))) return false;
  }
  return true;
}

function OpexReviewRetireDropped(owner, pending)
{
  // La reconciliation conserve les tables des lignes retenues par identite.
  // Le scalaire vehicle de la projection peut dater d'avant un renouvellement.
  local kept = {};
  foreach (line in owner._lines) kept.rawset(line, true);
  local now = AIDate.GetCurrentDate();
  foreach (line in pending) {
    if (typeof line != "table" || line in kept) continue;
    // Bit 4 seul : si une gare a disparu, seule la file de ferraillage est reprise.
    local fields = ["vehicles", "scrapVehicles", "mailPlanes"];
    if ((SAVE_REVIEW_FIX & 1) == 0) {
      if (!("scrapping" in line) || !line.scrapping) continue;
      fields = ["scrapVehicles"];
    }
    foreach (field in fields) {
      if (!(field in line) || typeof line[field] != "array") continue;
      foreach (v in line[field]) {
        if (!OpexReviewFleetVehicle(owner._lines, line, v) || v in owner._vehiclesToRetire) continue;
        owner._vehiclesToRetire.rawset(v, { lineId = -1, startedDate = now, lastSendDate = -1, attempts = 0 });
      }
    }
  }
}

function OpexReconcileAfterLoadReviewed()
{
  local pending = this._pendingLines;
  this._reconcileAfterLoadBeforeReviewed();
  if (typeof pending == "array" && pending.len() != this._lines.len())
    OpexReviewRetireDropped(this, pending);

  // Start, apres le retour de la surcharge bus et la publication des retraites.
  // Save peut retomber pendant chaque commande. Un ordre d'arret actif reste intact.
  if ((SAVE_REVIEW_FIX & 4) == 0) return;
  // La premiere boucle mensuelle n'a pas encore prepare le cache des grandes flottes.
  if (this._lines.len() >= SAVE_PROJECTION_MIN_LINES) this._refreshSaveProjection();
  foreach (line in this._lines) {
    if (!("scrapping" in line) || !line.scrapping || !("scrapVehicles" in line)
        || typeof line.scrapVehicles != "array") continue;
    foreach (v in line.scrapVehicles) {
      if (!OpexReviewFleetVehicle(this._lines, line, v)) continue;
      if (("mode" in line) && line.mode == "air") {
        OpexDropFleetProjection(this, line);
        line.airScrapUnload <- true;
        OpexAirUnloadBeforeHangar(line, v);
      } else OpexLineHealthSendToDepot(v, line, "scrap_resend");
    }
  }
}
