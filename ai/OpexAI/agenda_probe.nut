// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Sonde de la file des taches (reglage probes_more, bit 1).
 *
 * Elle observe la file (OpexAI._runNextTask), la garde de la tache que la file lance
 * (OpexAI._dispatchTaskGuarded) et l'orchestrateur (OpexAI._runOrchestratorTick), et
 * calcule a blanc ce qu'un agenda des items dates aurait servi dans le meme appel, avant la tache :
 * un item (bilan, statues, renouvellement) est du si sa marque n'est pas la periode courante, en retard
 * si le dernier cycle mesure de la file dure plus que les jours qui restent au mois. Elle ne change
 * aucune decision : chaque enveloppe lit des champs, appelle une fois la fonction enveloppee et rend son
 * resultat ; seul son propre etat (AGENDA_PROBE, transitoire, jamais sauve) est ecrit. Lignes AGENDA_*
 * par AILog.Info, au format d'OpexDecide, sans passer par lui (il ecrirait d'abord une ligne TASK).
 * Charge au niveau du fichier, apres toutes les autres enveloppes des deux fonctions. */

AGENDA_PROBE <- null;
// Lus au chargement : scale_pace.nut et scale_fix.nut sont charges avant, ou jamais.
AGENDA_PROBE_PACE <- "SCALE_BUILD" in this;
AGENDA_PROBE_SCAN <- "SCALE_SCAN" in this;
// Items dates, et leur marque reelle. yearly : periode annuelle (le bilan), sinon le mois.
// renew : le renouvellement, seul item dont la visite a sa ligne (AGENDA_RENEW).
AGENDA_PROBE_ITEMS <- [
  { key = "report", task = "report", field = "_lastReportYear", yearly = true, renew = false },
  { key = "statue", task = "town_statue", field = "_lastStatueMonth", yearly = false, renew = false },
  { key = "renew", task = "renew_aircraft", field = "_lastAirRenewalReviewMonth", yearly = false, renew = true }
];
foreach (i, item in AGENDA_PROBE_ITEMS) item.id <- i;

function OpexAgendaProbeLog(date, kind, fields)
{
  if (FAIR_PLAY_COURTESY) return;
  OpexDiagLog("OPEX " + AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-"
             + AIDate.GetDayOfMonth(date) + " " + kind + " " + fields);
}

function OpexAgendaProbeZeros()
{
  local out = array(AGENDA_PROBE_ITEMS.len(), 0);
  return out;
}

function OpexAgendaProbeNoDays()
{
  local out = array(AGENDA_PROBE_ITEMS.len(), -1);
  return out;
}

function OpexAgendaProbeMonthCounters()
{
  return { points = 0, repasses = 0, vides = 0, span = null, would = OpexAgendaProbeZeros(),
    wouldDay = OpexAgendaProbeNoDays(), visitDay = OpexAgendaProbeNoDays() };
}

function OpexAgendaProbeYearCounters(width)
{
  local y = { kinds = { file = 0, repasse = 0, vide = 0 }, origins = { queue = 0, worker = 0, outside = 0 },
    calls = { reactive = [0, 0], worker = [0, 0], hold = [0, 0], file = [0, 0], worker_file = [0, 0] },
    cycles = 0, repasseTicks = 0, headTicks = 0, headOps = 0, errors = 0, lines = 0, price = 0, unpriced = 0,
    probeOps = 0,
    would = OpexAgendaProbeZeros(), visits = OpexAgendaProbeZeros(), taskN = [], taskTicks = [], taskOps = [] };
  y.taskN.resize(width, 0);
  y.taskTicks.resize(width, 0);
  y.taskOps.resize(width, 0);
  return y;
}

function OpexAgendaProbeNew(owner)
{
  local st = { owner = owner, depth = 0, inTick = false, fileCalled = false, fromWorker = false, exit = null,
    task = null, taskAt = -1, taskTicks = 0, taskOps = 0, guardOps = 0, purse = null, cashStop = null,
    queue = null, queueLen = -1, projectsAt = -1, items = [], itemAt = [], due = [],
    incDate = -1, incTick = -1, cycleDays = -1, cycleTicks = -1, ghost = OpexAgendaProbeNoDays(),
    useful = OpexAgendaProbeNoDays(), lastEnd = -1, month = -1, yearTick = -1, span = null,
    m = OpexAgendaProbeMonthCounters(), y = OpexAgendaProbeYearCounters(0) };
  return st;
}

/* Etat de l'instance courante : une autre instance (chargement) repart a vide. */
function OpexAgendaProbeState(owner)
{
  local st = AGENDA_PROBE;
  if (st != null && st.owner == owner) return st;
  st = OpexAgendaProbeNew(owner);
  ::AGENDA_PROBE = st;
  return st;
}

/* Index des items et de projects dans la file, refait quand la file change. */
function OpexAgendaProbeIndex(st, queue)
{
  local n = queue.len();
  st.queue = queue;
  st.queueLen = n;
  st.projectsAt = -1;
  st.items = [];
  st.itemAt = [];
  st.due.resize(n, 0);
  if (st.y.taskN.len() < n) {
    st.y.taskN.resize(n, 0);
    st.y.taskTicks.resize(n, 0);
    st.y.taskOps.resize(n, 0);
  }
  for (local i = 0; i < n; i++) {
    local name = queue[i].name;
    local found = null;
    if (name == "projects") st.projectsAt = i;
    foreach (item in AGENDA_PROBE_ITEMS) if (item.task == name) found = item;
    st.itemAt.append(found);
    if (found != null) st.items.append({ item = found, at = i });
  }
}

function OpexAgendaProbeMonthOf(date)
{
  local month = AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  return month;
}

function OpexAgendaProbeYearOfMonth(ym)
{
  return (ym - 1) / AIR_MAIL_MONTHS_PER_YEAR;
}

// Jours avant le premier du mois suivant (calendrier du jeu).
function OpexAgendaProbeLeftDays(date)
{
  local year = AIDate.GetYear(date);
  local month = AIDate.GetMonth(date);
  local end = month == AIR_MAIL_MONTHS_PER_YEAR ? AIDate.GetDate(year + 1, 1, 1) : AIDate.GetDate(year, month + 1, 1);
  return end - date;
}

function OpexAgendaProbePeriod(item, date)
{
  local period = item.yearly ? AIDate.GetYear(date) : OpexAgendaProbeMonthOf(date);
  return period;
}

function OpexAgendaProbeAge(period, mark)
{
  if (mark < 0) return "none";
  return "" + (period - mark);
}

function OpexAgendaProbeCounts(values)
{
  local out = "";
  foreach (item in AGENDA_PROBE_ITEMS) out += (item.id ? "," : "") + item.key + ":" + values[item.id];
  return out;
}

function OpexAgendaProbePair(pair)
{
  return pair[0] + "/" + pair[1];
}

/* Bourse connue, sans OpexIdlePurse (qui ouvre le mois) : celle du mois ouvert, ou le plus bas solde du
 * mois precedent, que la premiere demande du mois prendra. Sans idle_cash.nut : none. */
function OpexAgendaProbePurse(date)
{
  if (!("_idleBaseOutcome" in OpexAI)) return "none";
  local month = OpexAgendaProbeMonthOf(date);
  local idle = OPEX_IDLE;
  if (idle.month == month && idle.purse != null) return "" + idle.purse;
  if (idle.month == month - 1 && idle.low != null) return "" + idle.low;
  return "none";
}

function OpexAgendaProbeCashStop()
{
  return (OPEX_AIR_RENEW_CASH_STOP ? "1" : "0") + "/" + (STATUE_CASH_STOP_ACTIVE ? "1" : "0");
}

/* Contexte d'une decision a blanc, lu avant l'appel. Aucun appel a effet : OpexAsyncRepublishHoldsBuild
 * et ses deux sous-fonctions ne font que lire. */
function OpexAgendaProbeContext(owner, tick, date)
{
  local out = "";
  if (AGENDA_PROBE_PACE && SCALE_BUILD != null) {
    out += "build_due=" + (SCALE_BUILD.due ? 1 : 0) + " build_credit=" + (tick - SCALE_BUILD.mark)
        + " build_turn=" + (SCALE_BUILD.turn ? 1 : 0);
  } else out += "build_due=- build_credit=- build_turn=-";
  local worker = owner._activeWorker;
  local writer = worker != null && worker.kind == "regen_candidates";
  if (AGENDA_PROBE_SCAN && SCALE_SCAN != null) writer = true;
  local projects = owner._projects;
  local stale = projects != null && ("selectionStale" in projects) && projects.selectionStale;
  local hold = OpexAsyncRepublishHoldsBuildBeforeAgenda(owner);
  out += " purse=" + OpexAgendaProbePurse(date) + " cash_stop=" + OpexAgendaProbeCashStop()
      + " stale=" + (stale ? 1 : 0) + " writer=" + (writer ? 1 : 0) + " hold=" + (hold ? 1 : 0);
  return out;
}

/* Mois et annees finis : une ligne par mois, mois sans appel compris, puis une par annee. */
function OpexAgendaProbeRoll(st, owner, date)
{
  local ym = OpexAgendaProbeMonthOf(date);
  if (st.month == ym) return;
  if (st.month < 0) {
    st.month = ym;
    st.yearTick = AIController.GetTick();
    return;
  }
  while (st.month < ym) {
    local closed = st.month;
    OpexAgendaProbeMonthLine(st, owner, closed, date);
    st.m = OpexAgendaProbeMonthCounters();
    st.m.span = st.span;
    st.month = closed + 1;
    local year = OpexAgendaProbeYearOfMonth(closed);
    if (OpexAgendaProbeYearOfMonth(st.month) != year) {
      OpexAgendaProbeYearLine(st, year, date);
      st.y = OpexAgendaProbeYearCounters(st.queueLen > 0 ? st.queueLen : 0);
    }
  }
  st.m.span = null;
  st.span = null;
}

function OpexAgendaProbeMonthLine(st, owner, ym, date)
{
  local m = st.m;
  local year = OpexAgendaProbeYearOfMonth(ym);
  local fields = "month=" + year + "-" + (ym - year * AIR_MAIL_MONTHS_PER_YEAR) + " points=" + m.points
      + " repasses=" + m.repasses + " vides=" + m.vides + " cycle_days=" + st.cycleDays;
  foreach (item in AGENDA_PROBE_ITEMS) {
    local period = item.yearly ? year : ym;
    local real = owner[item.field];
    local ghost = st.ghost[item.id] > real ? st.ghost[item.id] : real;
    fields += " " + item.key + "_age=" + OpexAgendaProbeAge(period, real) + " " + item.key + "_ghost_age="
        + OpexAgendaProbeAge(period, ghost);
  }
  local review = owner._trainGrowthState;
  local expand = (review != null && ("nextDate" in review)) ? "" + (review.nextDate - date) : "none";
  local visits = "";
  local first = "";
  foreach (item in AGENDA_PROBE_ITEMS) {
    visits += (item.id ? "," : "") + item.key + ":" + m.visitDay[item.id];
    first += (item.id ? "," : "") + item.key + ":" + m.wouldDay[item.id];
  }
  fields += " health_age=" + OpexAgendaProbeAge(ym, RAIL_LINE_HEALTH_MONTH) + " expand_due=" + expand
      + " span=" + (m.span != null ? m.span : "-") + " would=" + OpexAgendaProbeCounts(m.would)
      + " would_day=" + first + " visit_day=" + visits;
  OpexAgendaProbeLog(date, "AGENDA_MONTH", fields);
}

function OpexAgendaProbeYearLine(st, year, date)
{
  local y = st.y;
  local tasks = "";
  local queue = st.queue;
  for (local i = 0; i < y.taskN.len(); i++) {
    if (y.taskN[i] == 0 || queue == null || i >= queue.len()) continue;
    tasks += (tasks.len() ? "," : "") + OpexTaskExternalName(queue[i]) + ":" + y.taskN[i] + "/" + y.taskTicks[i] + "/" + y.taskOps[i];
  }
  // Tours du script ecoules depuis la ligne precedente (ou depuis le premier appel observe).
  local tick = AIController.GetTick();
  local ticks = tick - st.yearTick;
  st.yearTick = tick;
  OpexAgendaProbeLog(date, "AGENDA_YEAR", "year=" + year + " ticks=" + ticks + " calls=file:" + y.kinds.file + ",repasse:" + y.kinds.repasse
      + ",vide:" + y.kinds.vide + " origin=queue:" + y.origins.queue + ",worker:" + y.origins.worker
      + ",outside:" + y.origins.outside + " cycles=" + y.cycles + " repasse_ticks=" + y.repasseTicks
      + " head=" + y.headTicks + "/" + y.headOps
      + " notask=reactive:" + OpexAgendaProbePair(y.calls.reactive) + ",worker:" + OpexAgendaProbePair(y.calls.worker)
      + ",hold:" + OpexAgendaProbePair(y.calls.hold) + " withtask=file:" + OpexAgendaProbePair(y.calls.file)
      + ",worker_file:" + OpexAgendaProbePair(y.calls.worker_file) + " errors=" + y.errors
      + " tasks=" + (tasks.len() ? tasks : "-") + " would=" + OpexAgendaProbeCounts(y.would)
      + " visits=" + OpexAgendaProbeCounts(y.visits) + " would_lines=" + y.lines + " price_ticks=" + y.price
      + " unpriced=" + y.unpriced + " probe_ops=" + y.probeOps);
}

/* Etat avant l'appel de la file. Les items qui passeraient a blanc sont choisis ici ; ils ne passent
 * qu'apres l'appel, si celui-ci n'etait pas une repasse. */
function OpexAgendaProbeBefore(st, owner)
{
  local now = AIDate.GetCurrentDate();
  OpexAgendaProbeRoll(st, owner, now);
  local pre = { now = now, tick = AIController.GetTick(), origin = "outside", cycle = owner._taskCycle,
    cursor = owner._taskCursor, len = 0, turn = false, marks = [], items = null, left = -1, ctx = null,
    ahead = st.lastEnd >= 0 ? AIController.GetTick() - st.lastEnd : -1, projects = owner._projects != null };
  if (st.inTick) {
    st.fileCalled = true;
    local worker = owner._activeWorker;
    if (worker != null && worker.kind != "rail_search" && worker.kind != "rail_stock") {
      pre.origin = "worker";
      st.fromWorker = true;
    } else pre.origin = "queue";
  }
  local queue = owner._taskQueue;
  if (queue != null) {
    local n = queue.len();
    if (queue != st.queue || n != st.queueLen) OpexAgendaProbeIndex(st, queue);
    // Lus par OpexAgendaProbeQueuePick seulement, dans son seul cas : projects en dernier, curseur en tete.
    if (st.projectsAt == n - 1 && pre.cursor == 0) {
      local due = st.due;
      for (local i = 0; i < n; i++) due[i] = queue[i].dueCycle;
    }
    pre.len = n;
  }
  if (AGENDA_PROBE_PACE && SCALE_BUILD != null) pre.turn = SCALE_BUILD.turn;
  foreach (item in AGENDA_PROBE_ITEMS) pre.marks.append(owner[item.field]);
  if (queue == null || !pre.projects || st.cycleDays < 0) return pre;
  local left = OpexAgendaProbeLeftDays(now);
  if (st.cycleDays <= left) return pre;
  local items = [];
  local failed = owner._failedTasks;
  foreach (entry in st.items) {
    local item = entry.item;
    local task = queue[entry.at];
    if (!task.enabled || (failed != null && (task.name in failed))) continue;
    local mark = pre.marks[item.id];
    if (st.ghost[item.id] > mark) mark = st.ghost[item.id];
    if (mark != OpexAgendaProbePeriod(item, now)) items.append(item);
  }
  if (items.len() == 0) return pre;
  pre.items = items;
  pre.left = left;
  pre.ctx = OpexAgendaProbeContext(owner, pre.tick, now);
  return pre;
}

/* Une passe de projects sans que le curseur bouge est la repasse, sauf si la file l'aurait choisie
 * elle-meme : projects en dernier, curseur en tete, aucune autre tache due avant l'appel. */
function OpexAgendaProbeQueuePick(st, owner, pre)
{
  if (st.projectsAt != pre.len - 1 || pre.cursor != 0) return false;
  local queue = owner._taskQueue;
  for (local i = 0; i < st.projectsAt; i++)
    if (queue[i].enabled && st.due[i] <= pre.cycle) return false;
  return true;
}

/* Index dans la file de la tache que la garde lance. La file vient d'avancer le curseur juste apres elle ;
 * sinon (curseur deplace depuis), on la cherche. -1 : hors de la file indexee avant l'appel. */
function OpexAgendaProbeTaskAt(st, owner, task)
{
  local queue = owner._taskQueue;
  local n = st.queueLen;
  if (queue != st.queue || n <= 0) return -1;
  local at = (owner._taskCursor + n - 1) % n;
  if (at < queue.len() && queue[at] == task) return at;
  for (local i = 0; i < n; i++) if (queue[i] == task) return i;
  return -1;
}

/* Genre de l'appel. La garde dit si une tache a tourne, et laquelle. Une passe de projects avec curseur
 * et cycle inchanges, pendant que SCALE_BUILD.turn passe a vrai, est la repasse de scale_pace. */
function OpexAgendaProbeAfter(st, owner, pre, ops)
{
  local now = AIDate.GetCurrentDate();
  local tick = AIController.GetTick();
  local ticks = tick - pre.tick;
  local cycle = owner._taskCycle;
  local cursor = owner._taskCursor;
  local task = st.task;
  local at = task != null ? st.taskAt : -1;
  local kind = task != null ? "file" : "vide";
  local pass = AGENDA_PROBE_PACE && !pre.turn && SCALE_BUILD != null && SCALE_BUILD.turn;
  if (task != null && pass && cycle == pre.cycle && cursor == pre.cursor && at == st.projectsAt
      && !OpexAgendaProbeQueuePick(st, owner, pre)) kind = "repasse";
  local y = st.y;
  local m = st.m;
  y.kinds[kind]++;
  y.origins[pre.origin]++;
  // Tete de l'appel : tout ce qui n'est pas la garde (tranche A*, trace de scale_pace, rail).
  y.headTicks += task != null ? ticks - st.taskTicks : ticks;
  y.headOps += task != null ? ops - st.guardOps : ops;
  if (kind == "file") {
    m.points++;
    if (at >= 0) {
      y.taskN[at]++;
      y.taskTicks[at] += st.taskTicks;
      y.taskOps[at] += st.taskOps;
      local item = st.itemAt[at];
      if (item != null && owner[item.field] != pre.marks[item.id]) {
        st.useful[item.id] = st.taskTicks;
        y.visits[item.id]++;
        if (m.visitDay[item.id] < 0) m.visitDay[item.id] = AIDate.GetDayOfMonth(pre.now);
        if (item.renew) OpexAgendaProbeLog(pre.now, "AGENDA_RENEW", "purse=" + st.purse + " cash_stop=" + st.cashStop
            + " ticks=" + st.taskTicks + " ops=" + st.taskOps + " head_ticks=" + (ticks - st.taskTicks)
            + " month_crossed=" + (OpexAgendaProbeMonthOf(now) != OpexAgendaProbeMonthOf(pre.now) ? 1 : 0));
      }
    }
  } else if (kind == "repasse") {
    m.repasses++;
    y.repasseTicks += st.taskTicks;
  } else m.vides++;
  if (pre.items != null && kind != "repasse") OpexAgendaProbeWould(st, pre, task != null ? OpexTaskExternalName(task) : kind);
  // La date et le tick d'un increment sont ceux du point de choix : la file avance au debut de l'appel.
  if (cycle != pre.cycle) {
    y.cycles++;
    if (st.incDate >= 0) {
      st.cycleDays = pre.now - st.incDate;
      st.cycleTicks = pre.tick - st.incTick;
    }
    st.incDate = pre.now;
    st.incTick = pre.tick;
  }
  if (OpexAgendaProbeMonthOf(now) != OpexAgendaProbeMonthOf(pre.now)) {
    st.span = task != null ? OpexTaskExternalName(task) : kind;
    m.span = st.span;
  }
  st.lastEnd = tick;
}

/* Decision a blanc : tous les items dus et en retard passent, dans l'ordre de la file, au prix de leur
 * derniere visite reelle ; leur marque fantome prend la periode courante. */
function OpexAgendaProbeWould(st, pre, next)
{
  local names = "";
  local price = 0;
  local unpriced = 0;
  local y = st.y;
  local m = st.m;
  local day = AIDate.GetDayOfMonth(pre.now);
  foreach (item in pre.items) {
    names += (names.len() ? "," : "") + item.key;
    st.ghost[item.id] = OpexAgendaProbePeriod(item, pre.now);
    y.would[item.id]++;
    m.would[item.id]++;
    if (m.wouldDay[item.id] < 0) m.wouldDay[item.id] = day;
    if (st.useful[item.id] >= 0) price += st.useful[item.id];
    else unpriced++;
  }
  y.price += price;
  y.unpriced += unpriced;
  y.lines++;
  OpexAgendaProbeLog(pre.now, "AGENDA_WOULD", "items=" + names + " price_ticks=" + price + " unpriced=" + unpriced
      + " cycle_days=" + st.cycleDays + " left_days=" + pre.left + " next=" + next + " " + pre.ctx
      + " ahead_ticks=" + pre.ahead);
}

/* ---- Enveloppes ---- */

/* Les opcodes de la sonde sont ceux de l'enveloppe entiere moins ceux de la fonction enveloppee : les
 * mesures elles-memes y entrent. Restent hors compte l'appel de l'enveloppe, sa derniere addition et son
 * retour, et les deux enveloppes globales, qui ne mesurent rien. */
function OpexRunNextTaskAgenda()
{
  local mark = OpexOpsMeasureBegin();
  local st = OpexAgendaProbeState(this);
  if (st.depth > 0) {
    local inner = this._runNextTaskBeforeAgenda();
    return inner;
  }
  local pre = OpexAgendaProbeBefore(st, this);
  st.task = null;
  st.depth++;
  local call = OpexOpsMeasureBegin();
  local ran = false;
  try {
    ran = this._runNextTaskBeforeAgenda();
  } catch (error) {
    st.depth--;
    st.task = null;
    // Sous l'orchestrateur, son enveloppe la compte.
    if (!st.inTick) st.y.errors++;
    throw error;
  }
  local ops = OpexOpsMeasureEnd(call);
  st.depth--;
  OpexAgendaProbeAfter(st, this, pre, ops);
  st.task = null;
  st.y.probeOps += OpexOpsMeasureEnd(mark) - ops;
  return ran;
}

/* La garde de la tache que la file lance (scheduler.nut : _runNextTask l'appelle, une fois, avec la tache
 * choisie) : quelle tache, ses ticks et ses opcodes seuls. Toute autre garde (hors de la file, ou appelee
 * dans une tache) passe sans rien noter. */
function OpexDispatchTaskGuardedAgenda(task, year, dispatch)
{
  local st = AGENDA_PROBE;
  if (st == null || st.depth != 1 || st.task != null || st.owner != this) {
    local inner = this._dispatchTaskGuardedBeforeAgenda(task, year, dispatch);
    return inner;
  }
  local mark = OpexOpsMeasureBegin();
  st.task = task;
  local at = OpexAgendaProbeTaskAt(st, this, task);
  st.taskAt = at;
  // Une visite du renouvellement remet cash_stop a faux et ouvre la bourse : les lire juste avant.
  if (at >= 0 && st.itemAt[at] != null && st.itemAt[at].renew) {
    st.purse = OpexAgendaProbePurse(AIDate.GetCurrentDate());
    st.cashStop = OpexAgendaProbeCashStop();
  }
  local call = OpexOpsMeasureBegin();
  local ran = this._dispatchTaskGuardedBeforeAgenda(task, year, dispatch);
  local ops = OpexOpsMeasureEnd(call);
  st.taskTicks = AIController.GetTick() - call.tick;
  st.taskOps = ops;
  st.guardOps = OpexOpsMeasureEnd(mark);
  st.y.probeOps += st.guardOps - ops;
  return ran;
}

/* Un appel sans tache : intention reactive servie, retenue de la republication (relevees par les deux
 * enveloppes ci-dessous), sinon tranche d'un travailleur autre que le rail, seule autre sortie. */
function OpexRunOrchestratorTickAgenda()
{
  local mark = OpexOpsMeasureBegin();
  local st = OpexAgendaProbeState(this);
  if (st.inTick) {
    local inner = this._runOrchestratorTickBeforeAgenda();
    return inner;
  }
  OpexAgendaProbeRoll(st, this, AIDate.GetCurrentDate());
  st.inTick = true;
  st.fileCalled = false;
  st.fromWorker = false;
  st.exit = null;
  local call = OpexOpsMeasureBegin();
  local result = null;
  try {
    result = this._runOrchestratorTickBeforeAgenda();
  } catch (error) {
    st.inTick = false;
    st.y.errors++;
    throw error;
  }
  local ops = OpexOpsMeasureEnd(call);
  st.inTick = false;
  local cause = "worker";
  if (st.fileCalled) cause = st.fromWorker ? "worker_file" : "file";
  else if (st.exit != null) cause = st.exit;
  local pair = st.y.calls[cause];
  pair[0]++;
  pair[1] += AIController.GetTick() - call.tick;
  // La sonde de la file, appelee dedans, a compte ses propres opcodes.
  st.y.probeOps += OpexOpsMeasureEnd(mark) - ops;
  return result;
}

function OpexTraceDispatchReactiveAgenda(owner, intention)
{
  local dispatched = OpexTraceDispatchReactiveBeforeAgenda(owner, intention);
  local st = AGENDA_PROBE;
  if (dispatched && st != null && st.inTick && st.depth == 0) st.exit = "reactive";
  return dispatched;
}

function OpexAsyncRepublishHoldsBuildAgenda(owner)
{
  local held = OpexAsyncRepublishHoldsBuildBeforeAgenda(owner);
  local st = AGENDA_PROBE;
  if (held && st != null && st.inTick && st.depth == 0) st.exit = "hold";
  return held;
}

::OpexTraceDispatchReactiveBeforeAgenda <- OpexTraceDispatchReactive;
::OpexTraceDispatchReactive = OpexTraceDispatchReactiveAgenda;
::OpexAsyncRepublishHoldsBuildBeforeAgenda <- OpexAsyncRepublishHoldsBuild;
::OpexAsyncRepublishHoldsBuild = OpexAsyncRepublishHoldsBuildAgenda;
OpexAI._runNextTaskBeforeAgenda <- OpexAI._runNextTask;
OpexAI._runNextTask <- OpexRunNextTaskAgenda;
OpexAI._runOrchestratorTickBeforeAgenda <- OpexAI._runOrchestratorTick;
OpexAI._runOrchestratorTick <- OpexRunOrchestratorTickAgenda;
// Par-dessus loop_counters.nut et loop_wait.nut (OpexLoadBusDistrictSettings, charge avant) : sous F1 et F2,
// le prix d'une tache comprend leur journal, et leurs lignes ne voient pas la sonde.
OpexAI._dispatchTaskGuardedBeforeAgenda <- OpexAI._dispatchTaskGuarded;
OpexAI._dispatchTaskGuarded <- OpexDispatchTaskGuardedAgenda;
