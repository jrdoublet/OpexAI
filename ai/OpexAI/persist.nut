// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Decision prise au premier arbitrage air-rail et conservee au chargement. */
OPEX_AIR_RAIL_ARBITRAGE_CHOICE <- -1; // -1 attend la premiere observation, 0 conserve, 1 active

/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
function OpexSaveReactiveQueue(queue)
{
  /* Payload integral : inclut firstDeferralDate (date entiere du premier report), sans whitelist.
   * Le format court n'enregistre ni file ni date ; il ne restaure donc aucune attente de subvention. */
  if (queue == null) return [];
  // OpexReactiveQueue produit deja les cinq champs du format. Copier
  // chaque fiche une fois dans l'ordre FIFO, sans recreer le tableau intermediaire.
  if (typeof queue == "instance" && "_order" in queue && "_items" in queue && "_head" in queue) {
    local items = queue._items;
    local saved = [];
    if (items.len() == 0) return saved;
    // pop() peut etre suspendu apres compaction mais avant de remettre
    // _head a zero. La cle depilee est encore dans items, plus dans _order.
    local head = items.len() > queue._order.len() ? 0 : queue._head;
    foreach (key in queue._order.slice(head)) {
      if (key in items) saved.append(clone items[key]);
    }
    return saved;
  }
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
  // Reutiliser la forme courante. Comme restoreItem, garder la premiere
  // intention et cumuler les comptes du balayage et des deux files.
  local direct = typeof q == "instance" && "_items" in q && "_order" in q;
  local items = direct ? q._items : null;
  local order = direct ? q._order : null;
  foreach (item in data) {
    if (item == null || typeof item != "table") continue;
    if (!("key" in item) || !("kind" in item)) continue;
    local key = item.key;
    if (direct && key in items) {
      items[key].count += "count" in item ? item.count : 1;
      continue;
    }
    if (direct && "enqueuedDate" in item && "count" in item && "payload" in item) {
      items[key] <- clone item;
      order.append(key);
      continue;
    }
    local enqueuedDate = ("enqueuedDate" in item) ? item.enqueuedDate : AIDate.GetCurrentDate();
    local count = ("count" in item) ? item.count : 1;
    local payload = ("payload" in item) ? item.payload : null;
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
  /* Repartir en observation si les donnees n'ont pas passe la validation. */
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
  plannedAirProfitAnnual = true, plannedAirPlanes = true,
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
  if (typeof kind != "string" || (kind != "pax" && kind != "freight" && kind != "long_goods")
      || typeof cargo != "integer" || cargo < 0
      || typeof low != "integer" || low < 0
      || typeof high != "integer" || high < low) return null;
  local key = kind + "|" + cargo + "|" + low + "|" + high;
  return key.len() <= RAIL_BAND_JOURNAL_MAX_KEY ? key : null;
}

/* Each checkpoint records only a FINISHED band and the layer snapshot at which
 * it was scanned; never the coroutine, candidate payloads, current selection,
 * or a claimed resume cursor. This hook can run after a rail band finishes. */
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

// The founding aircraft may have copied its orders from a peer.
function OpexAirPickupReleaseValid(line)
{
  if (typeof line != "table" || !("vehicles" in line) || typeof line.vehicles != "array"
      || !("lineId" in line) || typeof line.lineId != "integer"
      || !("cargo" in line) || typeof line.cargo != "integer"
      || !("airPickup" in line) || typeof line.airPickup != "table") return false;
  local p = line.airPickup;
  if (!("stations" in p) || typeof p.stations != "array" || p.stations.len() != 2
      || !("order" in p) || typeof p.order != "integer" || p.order < 0 || p.order >= p.stations.len()
      || !("plane" in p) || typeof p.plane != "integer"
      || (("peer" in p) && typeof p.peer != "integer")) return false;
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
  if (!MODE_AIR || !OpexAirPickupReleaseValid(line)
      || !("clearing" in p) || typeof p.clearing != "bool"
      || !("waitDays" in p) || typeof p.waitDays != "integer" || p.waitDays < 0
      || !("deadline" in p) || typeof p.deadline != "integer"
      || OpexAirPickupReserved(p.stations[p.order]))
    OpexAirPickupQueueRelease(line);
  else OpexAirPickupArm(owner, line);
}

function OpexAI::Save()
{
  if (ASYNC_REGEN_ENABLED && DECISION_LOG && this._asyncGenerationJob != null)
    OpexAsyncRegenLogBatch(this, this._asyncGenerationJob, "save_pending");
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

  local abandoned = this._abandonedPairs ? clone this._abandonedPairs : {};

  local taskDue = this._reloadTaskDue;
  if (taskDue == null) {
    taskDue = {};
    if (this._taskQueue != null)
      foreach (task in this._taskQueue) taskDue[task.name] <- task.dueCycle;
  }
  // Le travail obligatoire des files passe avant la reconstruction
  // facultative des lignes. Le seuil de secours voit ainsi le budget reel.
  local intentions = OpexSaveReactiveQueue(this._reactiveQueue);
  local bridges = null;
  if (BRIDGE_RENEW_MODE != 0) {
    bridges = OpexBridgeRenewSaveQueue(
      this._bridgeReviewQueue != null && this._bridgeQueueIndex < this._bridgeReviewQueue.len()
        ? this._bridgeReviewQueue.slice(this._bridgeQueueIndex) : []);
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
      // One append may precede the corresponding call to _bumpLayerRevision.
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
    railSearchPending = this._railSearch != null,
    stateVersion = 2,
  };
  saveObj.savedReactiveQueue <- intentions;
  saveObj.savedActiveWorker <- OpexSaveActiveWorker(this._activeWorker);
  {
    saveObj.savedLayerRevisions <- this._saveLayerRevisions();
  }
  if (this._rightsTargetsByTown != null) OpexSaveExclusiveRights(saveObj, this);

  /* Hors projection mensuelle : la transaction et le curseur doivent etre exacts. */
  saveObj.locomotiveRenewalState <- { cursor = this._locoReplaceCursor, state = this._locoReplaceStates,
    pending = this._locoReplacePending, engineRevision = this._locoReplaceEngineRevision,
    priorityRemaining = this._locoReplacePriorityRemaining };
  saveObj.trainGrowthState <- this._trainGrowthState;
  saveObj.longGoodsState <- LONG_GOODS_STATE;

  OpexSaveAirStrategy(saveObj);
  if (OPEX_AIR_ROLLBACKS.len() > 0) saveObj.airRollbacks <- OPEX_AIR_ROLLBACKS;
  if (AIR_PICKUP_RELEASE.len() > 0) saveObj.airPickupRelease <- AIR_PICKUP_RELEASE;
  if (BRIDGE_RENEW_MODE != 0) {
    saveObj.knownBridgeCount <- this._knownBridgeCount;
    saveObj.bridgeRenewalQueue <- bridges;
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
    if (this._loadedLongGoodsState != null) saveObj.longGoodsState = this._loadedLongGoodsState;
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
      if (typeof this._loadedBridgeQueue == "array")
        saveObj.bridgeRenewalQueue = this._loadedBridgeQueue;
    }
  }
  return saveObj;
}
// Finish a postal purge interrupted by the save, before identity repair can
// adopt other aircraft. A second Save here can safely repeat the calculation.
function OpexFinishMailPurges(lines)
{
  if (typeof lines != "array") return;
  foreach (line in lines) {
    if (typeof line != "table" || !("mailPurgeTotal" in line)) continue;
    line.airMailReplace = line.mailPurgeTotal - line.mailPlanes.len();
    delete line.mailPurgeTotal;
  }
}

// VM 15.3, 300 lignes : 32 retraits (un vehicule, deux aeroports) et
// 32 levees ajoutent 9 381 opcodes a Load, moins d'un tour de 10 000.
// Au-dela, garder le tableau brut jusqu'a la fin de la validation dans Start.
AIR_QUEUE_LOAD_LIMIT <- 32;

function OpexAI::Load(version, data)
{
  OPEX_RELOAD_LEVEL = OpexRestoreLevel(data);
  this._failedTasks = data != null && ("failedTasks" in data) && typeof data.failedTasks == "table"
      ? clone data.failedTasks : {};
  /* Save can interrupt the catalog error handler before it clears the failure. */
  if ("catalog" in this._failedTasks) delete this._failedTasks.catalog;
  LONG_GOODS_STATE = null;
  this._loadedLongGoodsState = null;
  this._asyncGenerationJob = null;
  this._asyncGenerationPending = false;
  this._asyncLineSnapshot = null;
  this._lastAsyncGenerationTick = -1;
  RAIL_BAND_JOURNAL_STATE = RAIL_BAND_JOURNAL_RELOAD = null;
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
  RAIL_BAND_JOURNAL_RELOAD = ("railBandJournal" in data) ? data.railBandJournal : null;
  // SQClass is locked after construction. If the setting was switched
  // off, install global callbacks only until the last train is sold.
  if ("firstFreightLoop" in data && !("_floopLoadBase" in OpexAI)) {
    local s = data.firstFreightLoop;
    if (typeof s == "table" && "phase" in s && (s.phase == "live" || s.phase == "start"
        || s.phase == "lay" || s.phase == "buy" || s.phase == "rollback")) {
      require("floop_build.nut");
      require("floop_life.nut");
      ::FLOOP_STATE <- s;
      OpexFloopClose(s);
      ::OpexFloopSaveBeforeClose <- OpexSaveAirStrategy;
      ::OpexSaveAirStrategy = OpexFloopSaveClosing;
      ::OpexFloopTickBeforeClose <- OpexLongGoodsTick;
      ::OpexLongGoodsTick = OpexFloopTickClosing;
    }
  }
  if (("longGoodsState" in data) && typeof data.longGoodsState == "table")
    this._loadedLongGoodsState = data.longGoodsState;
  if ("airRollbacks" in data && typeof data.airRollbacks == "array"
      && data.airRollbacks.len() > AIR_QUEUE_LOAD_LIMIT) OPEX_AIR_ROLLBACKS = data.airRollbacks;
  else if ("airRollbacks" in data) OPEX_AIR_ROLLBACKS = OpexLoadAirRollbacks(data.airRollbacks);
  if (("airPickupRelease" in data) && typeof data.airPickupRelease == "array") {
    if (data.airPickupRelease.len() > AIR_QUEUE_LOAD_LIMIT) AIR_PICKUP_RELEASE = data.airPickupRelease;
    else foreach (record in data.airPickupRelease)
      if (OpexAirPickupReleaseValid(record)) AIR_PICKUP_RELEASE.append(record);
  }
  if ("airStrategyState" in data) OPEX_RELOAD_AIR_STRATEGY = OpexLoadAirStrategy(data.airStrategyState);
  if ("generationStage" in data) this._generationStage = data.generationStage;
  if ("generationStageMonth" in data) this._generationStageMonth = data.generationStageMonth;
  if ("lastFreightCargo" in data) this._lastFreightCargo = data.lastFreightCargo;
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
    this._abandonedPairs = clone data.abandonedPairs;
  }
  /* La table publiee par les deux formats contient les cinq modes. */
  if (("lastPublicationByMode" in data) && typeof data.lastPublicationByMode == "table") {
    local src = data.lastPublicationByMode;
    if (("air" in src) && typeof src.air == "integer" && ("rail" in src) && typeof src.rail == "integer"
        && ("road" in src) && typeof src.road == "integer" && ("water" in src) && typeof src.water == "integer"
        && ("fleet" in src) && typeof src.fleet == "integer") ASYNC_LAST_PUBLISH_DATE = clone src;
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
  if ("abandonCounts" in data && data.abandonCounts != null) this._abandonCounts = data.abandonCounts;
  if ("lastRepayMonth" in data) this._lastRepayMonth = data.lastRepayMonth;
  if ("taskCycle" in data) this._taskCycle = data.taskCycle;
  if ("taskCursor" in data) this._taskCursor = data.taskCursor;
  if ("locomotiveRenewalState" in data && typeof data.locomotiveRenewalState == "table") {
    local railRefresh = data.locomotiveRenewalState;
    this._locoReplaceCursor = ("cursor" in railRefresh && typeof railRefresh.cursor == "integer") ? railRefresh.cursor : 0;
    this._locoReplaceStates = ("state" in railRefresh && typeof railRefresh.state == "table") ? railRefresh.state : null;
    this._locoReplacePending = ("pending" in railRefresh && typeof railRefresh.pending == "table") ? railRefresh.pending : null;
    this._locoReplaceEngineRevision = ("engineRevision" in railRefresh) ? railRefresh.engineRevision : -1;
    this._locoReplacePriorityRemaining = ("priorityRemaining" in railRefresh) ? railRefresh.priorityRemaining : 0;
  }
  if ("vehiclesToRetire" in data && data.vehiclesToRetire != null) this._vehiclesToRetire = data.vehiclesToRetire;
  if ("unprofitableStreaks" in data && data.unprofitableStreaks != null) this._unprofitableStreaks = data.unprofitableStreaks;
  if ("activeSubsidies" in data && data.activeSubsidies != null) this._activeSubsidies = data.activeSubsidies;
  /* Aucune lecture du monde ici. Les validations VehicleID/LineID attendent
   * _reconcileAfterLoad(), appele depuis Start() apres OpexLoadSettings(). */
  /* Load precede OpexLoadSettings : ne pas tester la globale encore a 0 ici. */
  if (("trainGrowthState" in data) && typeof data.trainGrowthState == "table") {
    this._trainGrowthState = data.trainGrowthState;
    this._coachRecovery = ("pending" in data.trainGrowthState) && data.trainGrowthState.pending != null
        && ("coach" in data.trainGrowthState.pending);
  }
  this._reloadDroppedRailSearch = ("railSearchPending" in data) && data.railSearchPending;
  /* Les taches ajoutees dans Start reprendront leurs echeances par nom. */
  if ("taskDue" in data && typeof data.taskDue == "table" && this._taskQueue != null) {
    this._reloadTaskDue = data.taskDue;
    foreach (task in this._taskQueue) {
      local key = task.name;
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
    /* Sans lignes, les historiques de cadence repartent a vide. */
    this._loadedBuildDates = null;
    this._loadedBuildPassDates = null;
  }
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

// The inventory opens the adoption pass. Earlier route checks must still
// see all vehicles when rejecting a saved but foreign assignment.
function OpexRecoveryFleet()
{
  this.adopting = true;
  return ::AIVehicleList();
}

function OpexRecoveryRoute(v)
{
  local key = ::OpexIdentityRoute(v);
  if (this.adopting && key != null && key in this.ambiguous) return null;
  if (this.adopting && this.siding != null && key == this.siding
      && AIVehicle.IsStoppedInDepot(v) && AIVehicle.GetLocation(v) == this.job.depot
      && !OpexWaterContains(this.job.before, v)) return null;
  return key;
}

function OpexRepairSavedFleet(owner, lines)
{
  local state = owner._trainGrowthState;
  local job = state != null && "pending" in state ? state.pending : null;
  local view = { repair = OpexRepairBeforeRecovery, OpexIdentityRoute = OpexRecoveryRoute,
      AIVehicleList = OpexRecoveryFleet, adopting = false, siding = null, job = job };
  if (job != null && "densify" in job && job.densify && job.add && job.before != null
      && (job.phase == "building" || job.phase == "starting" || job.phase == "rollback")) {
    foreach (line in lines) {
      if (typeof line != "table" || !("lineId" in line) || line.lineId != job.lineId
          || !("stationA" in line) || !("stationB" in line)) continue;
      view.siding = OpexIdentityKey(AIVehicle.VT_RAIL, AIStation.GetStationID(line.stationA),
          AIStation.GetStationID(line.stationB));
      break;
    }
  }
  view.ambiguous <- {};
  foreach (line in lines) {
    if (typeof line != "table" || !("airDelivery" in line) || line.airDelivery.vehicle != null
        || !line.airDelivery.shared || !("stationA" in line) || !("stationB" in line)) continue;
    local key = OpexIdentityKey(AIVehicle.VT_AIR, AIStation.GetStationID(line.stationA),
        AIStation.GetStationID(line.stationB));
    if (key != null) view.ambiguous[key] <- true;
  }
  view.repair(owner, lines);
  // After removing foreign or duplicate assignments, an owned wreck
  // can replace the crash event that the game loses across a reload.
  foreach (line in lines) {
    if (typeof line != "table" || !("mode" in line) || line.mode != "air"
        || !("vehicles" in line) || typeof line.vehicles != "array" || !("cargo" in line)) continue;
    for (local i = line.vehicles.len() - 1; i >= 0; i--) {
      local v = line.vehicles[i];
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) == AIVehicle.VS_CRASHED
          && AIVehicle.IsPrimaryVehicle(v) && AIVehicle.GetCapacity(v, line.cargo) > 0
          && OpexPendingSaleMatches(line, line.vehicles, v, AIVehicle.VT_AIR))
        OpexAirRecordCrash(owner, line, v);
    }
  }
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
      foreach (townId, mark in this._loadedRightsTargets) this._rightsTargetsByTown.rawset(townId, mark);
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
      /* Les deux terminus d'origine valides suffisent pour
       * conserver la ligne. Un arret A1 disparu, corrompu ou joint a une
       * ancienne gare ne doit PAS faire perdre la ligne ni provoquer des
       * commandes monde pendant la reconciliation. task_road effectuera la
       * reparation des ordres plus tard, hors Load. Chemin sans tour intact. */
      if (("mode" in line) && line.mode == "road" &&
          ("kind" in line) && line.kind == "pax" &&
          ("busTourActive" in line) && line.busTourActive) {
        local tourValid = ("busTourStops" in line) &&
            typeof line.busTourStops == "array" &&
            line.busTourStops.len() == 4;
        local tourReason = "SHAPE";
        if (tourValid) {
          foreach (tourTile in line.busTourStops) {
            if (typeof tourTile != "integer") {
              tourValid = false;
              tourReason = "TYPE";
              break;
            }
          }
        }
        if (tourValid && (line.busTourStops[0] != line.stationA ||
            line.busTourStops[1] != line.stationB ||
            line.busTourStops[3] != line.stationB ||
            line.busTourStops[2] == line.stationA ||
            line.busTourStops[2] == line.stationB)) {
          tourValid = false;
          tourReason = "ORDERS";
        }
        if (tourValid) {
          local tourTileA1 = line.busTourStops[2];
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
        if ("busTourNeedsRepair" in line) line.busTourNeedsRepair = !tourValid;
        else line.busTourNeedsRepair <- !tourValid;
        if (!tourValid && DECISION_LOG) {
          OpexDecide("ROAD100_TOUR", "phase=load_repair line=" +
              (("lineId" in line) ? line.lineId : -1) +
              " reason=" + tourReason);
        }
      }
      /* Reconciliation des arrets satellites du portefeuille au chargement.
       * Si un quai satellite a ete detruit hors jeu, recalculer nStopsA/B
       * et nettoyer la liste des tuiles pour ne laisser aucun plafond fantome. */
      if (("mode" in line) && line.mode == "road" &&
          ("busSatelliteStops" in line) &&
          line.busSatelliteStops != null) {
        local portValid = typeof line.busSatelliteStops == "table";
        if (!portValid) {
          line.nStopsA = 1;
          line.nStopsB = 1;
          line.busSatelliteStops = null;
        } else {
          local port = line.busSatelliteStops;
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
      /* Les camions sont identifies par leurs ordres. */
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
        // The replacement can be published before the fleet project
        // updates its counters. At this point the receipt is already gone.
        if ("mode" in line && line.mode == "air" && "airCrash" in line) {
          if ("vehCount" in line && line.vehCount < liveVehicles.len()) line.vehCount = liveVehicles.len();
          if ("trains" in line && line.trains < liveVehicles.len()) line.trains = liveVehicles.len();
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
  if (typeof this._pendingLines == "array" && this._pendingLines.len()
      && typeof this._pendingLines[0] == "table" && "manualHubs" in this._pendingLines[0]) {
    local stations = {};
    foreach (hub in this._pendingLines[0].manualHubs) foreach (side in hub.sides) {
      if (!(side.id in stations)) stations.rawset(side.id, []);
      stations[side.id].append(hub.station);
    }
    foreach (line in liveLines) {
      if (!("lineId" in line) || !(line.lineId in stations) || !("vehicles" in line) || line.vehicles == null) continue;
      foreach (v in line.vehicles) {
        if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL) continue;
        local n = AIOrder.GetOrderCount(v);
        for (local pos = 0; pos < n; pos++) {
          if (!AIOrder.IsGotoStationOrder(v, pos)) continue;
          local station = AIStation.GetStationID(AIOrder.GetOrderDestination(v, pos));
          foreach (h in stations[line.lineId]) {
            if (h != station) continue;
            local old = AIOrder.GetOrderFlags(v, pos);
            if (old == AIOrder.OF_INVALID || (old & (AIOrder.OF_NO_LOAD | AIOrder.OF_NO_UNLOAD | AIOrder.OF_TRANSFER))) continue;
            local flags = old & ~(AIOrder.OF_UNLOAD | AIOrder.OF_FULL_LOAD_ANY);
            if ((line.vehicles.len() == 1 || (("doubleTrack" in line) && line.doubleTrack))
                && AICargo.GetDistributionType(line.cargo) == AICargo.DT_MANUAL
                && AIStation.GetCargoPlanned(h, line.cargo) == 0) flags = flags | AIOrder.OF_FULL_LOAD_ANY;
            if (old != flags && !AIOrder.SetOrderFlags(v, pos, flags))
              AILog.Warning("PAX_LINK manual order failed train=" + v + " h=" + h);
          }
        }
      }
    }
    delete this._pendingLines[0].manualHubs;
  }
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  if (LARGE_MAP_SITE_CACHE) OPEX_AIR_ROLLBACK_REVISION++;
  // Des ici Save() projette _lines : la suite peut y ecrire des flottants.
  this._pendingLines = null;
  this._reconcileRailBandJournal();
  OpexLocoReplaceReconcile(this);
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
      this._bridgeQueueIndex = 0;
      this._bridgeReviewQueue = OpexBridgeRenewLoadQueue(this._loadedBridgeQueue, this._lines);
    }
  }
  this._loadedBridgeCount = null;
  this._loadedBridgeQueue = null;

  /* Un script de jeu peut arreter une rame hors depot, meme sans
   * conversion en cours. Reprendre cet arret avant les autres travaux. */
  OpexRailDoubleLinkThawAfterLoad(this._lines);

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
             + " rail_expansion_restored=0 rail_expansion_completed=0 rail_expansion_dropped=0"
             + " rail_expansion_promoted=0 rail_expansion_pending_recovered=0 rail_expansion_ambiguous_aborted=0"
             + " rail_search_dropped=" + droppedRailSearch
             + " rail_signal_queue=0 rail_junction_queue=0");

  /* Restaurer les arrets apres la validation des lignes et avant la revue. */
  foreach (line in this._lines) {
    if (!("catchmentStopsA" in line)) continue;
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
    if (ROAD_BUS_EXTRA_STOPS_MAX > 0 || ("extraRoadStops" in line) || ("extraStopToRemove" in line)) {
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
