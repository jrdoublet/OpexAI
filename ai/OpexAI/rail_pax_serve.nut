// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Transient observations only. A fresh VM (including Load) starts empty.
function OpexPaxServeStats()
{
  return { passes = 0, empty = 0, reads = 0, single = 0, multi = 0, skips = 0,
    overruns = 0, closed = 0, closedFleet = 0, closedRemoved = 0,
    unsaturated = 0, wait = 0, reject = 0, admit = 0 };
}

PAX_SERVE <- {
  finish = null, confirm = null, head = null,
  cards = {}, cursors = [0, 0], year = null, stats = OpexPaxServeStats(),
  peak = { read = 0, skip = 0, watch = 0, pass = 0, year = 0, calendar = 0 },
  waits = { growth_reserved = true, cooldown = true, pending = true, in_depot = true,
    slot = true, loop_busy = true, rsr_wait = true, fleet_changed = true },
  open = 0, ready = 0, due = 0, day = null, deadlines = {}, expiry = {},
  rotations = {}, firstDue = null, lastDue = null, scanNext = false,
  watches = [], cursor = 0, singles = {}, dueSingle = 0, size = 0, swept = 0,
  audit = [], check = 0, visits = 0, deferred = 0, priced = false,
  // Reminders of cards with a first date under this bound are dropped.
  dropBelow = 0,
  minimum = IDLE_SLACK_OPCODE_RESERVE + IDLE_TOWN_MARGIN
};

function OpexPaxServeLog(fields)
{
  // Do not flush the current task through OpexDecide.
  local d = AIDate.GetCurrentDate();
  OpexDiagLog("OPEX " + AIDate.GetYear(d) + "-" + AIDate.GetMonth(d) + "-"
    + AIDate.GetDayOfMonth(d) + " PAX_SERVE " + fields);
}

function OpexPaxServeBound(kind)
{
  local peak = PAX_SERVE.peak[kind];
  return peak > 0 ? peak : IDLE_SLACK_OPCODE_RESERVE;
}

function OpexPaxServeEnd(mark, kind)
{
  local b = PAX_SERVE;
  local cost = OpexOpsMeasureEnd(mark);
  if (cost > b.peak[kind]) b.peak[kind] = cost;
  if (AIController.GetTick() != mark.tick) {
    b.stats.overruns++;
    if (DECISION_LOG && !FAIR_PLAY_COURTESY)
      OpexPaxServeLog("action=overrun step=" + kind + " ops=" + cost + " left=" + mark.left);
  }
}

function OpexPaxServeFinance(owner)
{
  local p = owner._projects;
  local present = p != null && ("stats" in p) && p.stats != null && ("nextProjectCapital" in p.stats)
    && ("best" in p) && p.best != null;
  return { cash = OpexAvailableCapital(), debt = AICompany.GetLoanAmount(),
    portfolio = present ? 1 : 0, unpaid = present ? p.stats.nextProjectCapital : -1,
    head = present && p.best.len() ? OpexProjectFinanceCapital(p.best[0]) : 0 };
}

function OpexPaxServeFunds(f)
{
  return " cash=" + f.cash + " debt=" + f.debt + " head=" + f.head
    + " unpaid=" + f.unpaid + " portfolio=" + f.portfolio;
}

function OpexPaxServeClass(owner, line, reason)
{
  if (reason == "") return "admit";
  if (reason in PAX_SERVE.waits) return "wait";
  if (reason == "no_path" && OpexRailGrowBusy(owner)
      && owner._trainGrowthState.pending.lineId != line.lineId
      && (!("railLoopTrack2" in line) || line.railLoopTrack2 == null)
      && !("railDensifySidingTried" in line)) return "wait";
  return "reject";
}

// Calendar buckets keep pass and year totals independent of fleet size.
function OpexPaxServeAdd(bucket, day)
{
  bucket.rawset(day, (day in bucket) ? bucket[day] + 1 : 1);
}

function OpexPaxServeRelease(b, d)
{
  if (d in b.rotations) {
    local bucket = b.rotations[d];
    if (b.lastDue == null) b.firstDue = bucket.first;
    else b.lastDue.next = bucket.first;
    b.lastDue = bucket.last;
    delete b.rotations[d];
  }
}

function OpexPaxServeAdvance(b)
{
  local d = ++b.day;
  OpexPaxServeRelease(b, d);
  if (d in b.deadlines) {
    b.due += b.deadlines[d];
    delete b.deadlines[d];
  }
  if (d in b.singles) {
    b.dueSingle += b.singles[d];
    delete b.singles[d];
    if (b.head != null) {
      b.head.days.pop();
      OpexPaxServeRelease(b.head, d);
    }
  }
  if (d in b.expiry) {
    b.ready -= b.expiry[d];
    delete b.expiry[d];
  }
}

// Only an open, unconfirmed card gets priority. In the head variant,
// keep the positions of other singles in a separate queue. This saves
// a full scan on every rotation without delaying priority reminders.
function OpexPaxServeSchedule(b, c)
{
  if (c.first < 0 || c.ready) {
    if (b.head == null || !c.single) return;
    b = b.head;
  }
  local entry = { card = c, day = c.until, next = null };
  if (c.until in b.rotations) {
    local bucket = b.rotations[c.until];
    bucket.last.next = entry;
    bucket.last = entry;
  } else b.rotations[c.until] <- { first = entry, last = entry };
}

// One old entry per priority step. A removed line may survive one full
// rotation of the cursor, but cannot block the secondary cursor forever.
function OpexPaxServeAudit(b, now)
{
  b.visits++;
  if (!b.audit.len()) return;
  local i = b.check % b.audit.len();
  local c = b.audit[i];
  // A shorter list is not proof of removal. Give the primary cursor
  // one pass at the new size before discarding an observation.
  if (b.visits - c.seen <= b.size || (b.head != null && b.visits <= b.head.changed + b.size)) {
    b.check = i + 1;
    return;
  }
  if (c.first >= 0) {
    b.open--;
    b.stats.closedRemoved++;
  }
  if (c.ready && now < c.expires) {
    b.ready--;
    b.expiry[c.expires]--;
  }
  c.ready = false;
  if (now >= c.until) {
    b.due--;
    if (c.single) b.dueSingle--;
  } else {
    b.deadlines[c.until]--;
    if (c.single) b.singles[c.until]--;
  }
  delete b.cards[c.id];
  b.audit[i] = b.audit.top();
  b.audit.pop();
  b.check = i;
}

// One entry per distinct day in singles, earliest last. The common idle
// test is constant time, including on days with no slack at all.
function OpexPaxServeDay(days, day)
{
  local lo = 0, hi = days.len();
  while (lo < hi) {
    local mid = (lo + hi) / 2;
    if (days[mid] > day) lo = mid + 1;
    else hi = mid;
  }
  days.insert(lo, day);
}

function OpexPaxServeUntil(now, cycle)
{
  return now + cycle.tointeger() + (cycle > cycle.tointeger() ? 1 : 0);
}

function OpexPaxServeNext(b, c, now, single, cycle)
{
  b.due--;
  if (c.single) b.dueSingle--;
  c.until = OpexPaxServeUntil(now, cycle);
  OpexPaxServeAdd(b.deadlines, c.until);
  c.single = single;
  if (c.single) {
    if (b.head != null && !(c.until in b.singles)) OpexPaxServeDay(b.head.days, c.until);
    OpexPaxServeAdd(b.singles, c.until);
  } else if (b.head != null && (b.head.fleet == null || c.until < b.head.fleet)) b.head.fleet = c.until;
}

function OpexPaxServeCard(line, live, now, category)
{
  local b = PAX_SERVE;
  local c = b.cards[line.lineId];
  local cycle = OpexRailServiceRatingCycleDays(line);
  OpexPaxServeNext(b, c, now, live.len() == 1, cycle);
  c.last = now;
  if (c.ready && now >= c.expires) c.ready = false;
  // Two different trains cannot supply the two observations of one cycle.
  if (live.len() != 1 || category == "reject" || (c.first >= 0 && c.vehicle != live[0])) {
    if (c.first >= 0) {
      b.open--;
      if (live.len() != 1) b.stats.closedFleet++;
      else b.stats.closed++;
    }
    if (c.ready) {
      b.ready--;
      b.expiry[c.expires]--;
    }
    c.first = -1;
    c.admitted = -1;
    c.ready = false;
  }
  if (live.len() == 1 && category == "admit") {
    if (c.first < 0) {
      c.first = now;
      b.open++;
    } else if (now - c.first >= cycle) {
      if (c.ready) b.expiry[c.expires]--;
      else b.ready++;
      c.ready = true;
      c.expires = now + cycle.tointeger() + 1;
      OpexPaxServeAdd(b.expiry, c.expires);
      if (!c.listed) {
        b.watches.append(c);
        c.listed = true;
      }
    }
    c.admitted = now;
    c.vehicle = live[0];
  }
  if (b.head != null || (c.first >= 0 && !c.ready)) OpexPaxServeSchedule(b, c);
  return c.ready ? "ready" : (c.first >= 0 ? "open" : "closed");
}

function OpexPaxServeRating(station, cargo)
{
  return AIStation.HasCargoRating(station, cargo) ? AIStation.GetCargoRating(station, cargo) : -1;
}

// ScreenDirect also reports "shape" while a new line is too young.
// Only remember a physical refusal. A borrowed growth slot is a wait.
function OpexPaxServeSite(line, reason)
{
  if (reason != "shape") return reason == "no_path";
  return (("doubleTrack" in line) && line.doubleTrack != 0)
      || (("tandemTrains" in line) && line.tandemTrains)
      || !("platformA" in line) || line.platformA == null
      || !("platformB" in line) || line.platformB == null
      || !("depot" in line) || line.depot == null || !AIRail.IsRailDepotTile(line.depot);
}

function OpexPaxServeRead(owner, line, live, now, f, mark)
{
  local n = live.len();
  local reason = "";
  local quote = -1;
  local siding = false;
  if ("railRsrNeed" in line) reason = "rsr_wait";
  else if (("railDensifyN" in line) && line.railDensifyN > 0 && line.railDensifyN != n)
    reason = "fleet_changed";
  else {
    local screen = OpexRailServiceRatingScreenDirect(owner, line, now, true);
    reason = screen.reason;
    siding = reason == "" && screen.kind == "siding";
    if (reason == "" && (!("station_exit" in line.platformA) || !("lead" in line.platformA)
        || !("station_exit" in line.platformB) || !("lead" in line.platformB))) reason = "platform";
    if (reason == "") {
      local ev = OpexRailServiceRatingPaxEvalDirect(line, live, screen.waiting);
      reason = ev.reason;
      if (reason == "") quote = ev.capex + OpexRailServiceRatingReserve(line);
    }
  }
  local category = OpexPaxServeClass(owner, line, reason);
  if (category == "admit") PAX_SERVE.priced = true;
  local stats = PAX_SERVE.stats;
  stats.reads++;
  if (n == 1) stats.single++;
  else stats.multi++;
  stats[category]++;
  if (reason == "unsaturated") stats.unsaturated++;
  local state = OpexPaxServeCard(line, live, now, category);
  if (PAX_SERVE.head != null) {
    PAX_SERVE.head.read = mark.tick;
    if (category == "reject" && OpexPaxServeSite(line, reason))
      PAX_SERVE.cards[line.lineId].site <- OpexRailServiceRatingLineSig(owner, line);
  }
  local read = true;
  if (siding && category == "admit" && state == "ready" && PAX_SERVE.confirm != null)
    read = { line = line, card = PAX_SERVE.cards[line.lineId], quote = quote, funds = f };
  if (!DECISION_LOG || FAIR_PLAY_COURTESY) return read;
  local a = AIStation.GetStationID(line.stationA);
  local b = AIStation.GetStationID(line.stationB);
  local cargo = line.cargo;
  local stockA = AIStation.GetCargoWaiting(a, cargo);
  local stockB = AIStation.GetCargoWaiting(b, cargo);
  local ratingA = OpexPaxServeRating(a, cargo);
  local ratingB = OpexPaxServeRating(b, cargo);
  local v = live[0];
  local seats = AIVehicle.GetCapacity(v, cargo);
  local status = AIVehicle.GetState(v);
  local load = AIVehicle.GetCargoLoad(v, cargo);
  local tile = AIVehicle.GetLocation(v);
  local da = AIMap.DistanceManhattan(tile, line.stationA);
  local db = AIMap.DistanceManhattan(tile, line.stationB);
  local clear = quote >= 0 && f.portfolio && f.unpaid < 0;
  local free = clear && f.cash - quote >= f.head;
  local money = clear && f.cash - f.debt - quote >= f.head;
  local fields = "action=read line=" + line.lineId + " live=" + n + " seats=" + seats
    + " stock_a=" + stockA + " stock_b=" + stockB + " rating_a=" + ratingA + " rating_b=" + ratingB
    + " state=" + status + " load=" + load + " dist_a=" + da + " dist_b=" + db
    + " reason=" + (reason == "" ? "ok" : reason) + " class=" + category + " card=" + state
    + " quote=" + quote + OpexPaxServeFunds(f) + " money=" + (money ? 1 : 0) + " free=" + (free ? 1 : 0)
    + " vehicle=" + v + " cycle=" + (PAX_SERVE.cards[line.lineId].until - now)
    + " recall=" + (PAX_SERVE.scanNext ? 1 : 0);
  OpexPaxServeLog(fields + " ops=" + OpexOpsMeasureEnd(mark));
  return read;
}

function OpexPaxServeVisit(owner, now, index, f, mark)
{
  local b = PAX_SERVE;
  local pos;
  local recall = b.firstDue != null && !b.scanNext;
  b.scanNext = recall;
  local queue = b;
  if (!recall && b.head != null && b.head.firstDue != null && (!b.head.unseen || !b.head.discover))
    queue = b.head;
  if (recall || queue != b) {
    if (!recall) queue.discover = true;
    local entry = queue.firstDue;
    queue.firstDue = entry.next;
    if (queue.firstDue == null) queue.lastDue = null;
    local card = entry.card;
    // A refused job closes a card still queued as a reminder. The sweep of
    // the slack variant rereads that line, the head has only this entry.
    // New lines are appended. A removal can only shift this line to
    // the left. Repair one position per turn, behind other due cards.
    if ((recall && card.first < b.dropBelow) || card.until != entry.day || !(card.id in b.cards)
        || b.cards[card.id] != card) return false;
    pos = card.pos < b.size ? card.pos : b.size - 1;
    local at = owner._lines[pos];
    if (at == null || !("lineId" in at) || at.lineId != card.id) {
      if (pos > 0) {
        card.pos = pos - 1;
        entry.next = null;
        if (queue.lastDue == null) queue.firstDue = entry;
        else queue.lastDue.next = entry;
        queue.lastDue = entry;
      }
      return false;
    }
    index = 0;
  } else {
    if (index == 0) {
      OpexPaxServeAudit(b, now);
      if (b.head != null) {
        b.head.discover = false;
        if (b.head.unseen > 0) b.head.unseen--;
      }
    }
    pos = b.cursors[index] % owner._lines.len();
    b.cursors[index] = pos + 1;
    b.swept = (b.swept + 1) % (2 * b.size);
  }
  local line = owner._lines[pos];
  if (line == null || !("mode" in line) || line.mode != "rail" || !("kind" in line)
      || line.kind != "pax" || !("lineId" in line) || !("cargo" in line)
      || !("stationA" in line) || !("stationB" in line)) return false;
  local c = (line.lineId in b.cards) ? b.cards[line.lineId] : null;
  if (c != null) c.pos = pos;
  if (c != null && now < c.until) {
    c.seen = b.visits;
    if (b.head != null && !c.single && (b.head.fleet == null || c.until < b.head.fleet)) b.head.fleet = c.until;
    return false;
  }
  local live = OpexRailLoopLiveVehicles(line);
  if (b.head != null && live.len() != 1 && index == 0) {
    // A once-multiple line can become a single without a list resize.
    // Check its fleet on the next rotation, without reading either stock.
    local day = OpexPaxServeUntil(now, OpexRailServiceRatingCycleDays(line));
    if (b.head.fleet == null || day < b.head.fleet) b.head.fleet = day;
  }
  if (!live.len()) return false;
  if (c == null) {
    // Include discovered multi-train lines even before the second sweep.
    c = { last = -1, until = -1, first = -1, admitted = -1, ready = false,
      expires = -1, vehicle = -1, listed = false, id = line.lineId, pos = pos, single = false, seen = b.visits };
    b.cards[line.lineId] <- c;
    b.audit.append(c);
    b.due++;
  }
  c.seen = b.visits;
  if (c.single != (live.len() == 1)) {
    c.single = live.len() == 1;
    b.dueSingle += c.single ? 1 : -1;
  }
  if ((live.len() == 1) != (index == 0)) return false;
  if (b.head != null && c.single && c.last >= 0) {
    // A slower replacement can lengthen the rotation since the last read.
    local cycle = OpexRailServiceRatingCycleDays(line);
    if (now - c.last < cycle) {
      OpexPaxServeNext(b, c, c.last, true, cycle);
      OpexPaxServeSchedule(b, c);
      return false;
    }
  }
  if ("site" in c) {
    if (c.site == OpexRailServiceRatingLineSig(owner, line)) {
      OpexPaxServeNext(b, c, now, c.single, OpexRailServiceRatingCycleDays(line));
      OpexPaxServeSchedule(b, c);
      return false;
    }
    delete c.site;
  }
  if (f == null) f = OpexPaxServeFinance(owner);
  return OpexPaxServeRead(owner, line, live, now, f, mark);
}

function OpexPaxServeWatch(b, now, result)
{
  local list = b.watches;
  local i = b.cursor % list.len();
  local c = list[i];
  if (!c.ready || now >= c.expires) {
    c.listed = false;
    c.ready = false;
    list[i] = list.top();
    list.pop();
    b.cursor = i;
    return;
  }
  b.cursor = i + 1;
  if (!AIVehicle.IsValidVehicle(c.vehicle)) return;
  result.checked++;
  if (AIVehicle.GetState(c.vehicle) == AIVehicle.VS_AT_STATION)
    result.docked += (result.docked == "" ? "" : ",") + c.id;
}

function OpexPaxServeYear(b, year)
{
  local s = b.stats;
  local p = b.peak;
  if (DECISION_LOG && !FAIR_PLAY_COURTESY)
    OpexPaxServeLog("action=year year=" + b.year + " passes=" + s.passes + " empty=" + s.empty
      + " reads=" + s.reads + " single=" + s.single + " multi=" + s.multi + " skips=" + s.skips
      + " max_read=" + p.read + " max_skip=" + p.skip + " max_watch=" + p.watch
      + " max_pass=" + p.pass + " max_year=" + p.year + " overruns=" + s.overruns
      + " ready=" + b.ready + " open=" + b.open + " closed=" + s.closed + " wait=" + s.wait
      + " closed_fleet=" + s.closedFleet + " closed_removed=" + s.closedRemoved
      + " reject=" + s.reject + " admit=" + s.admit + " unsaturated=" + s.unsaturated + " due=" + b.due);
  b.stats = OpexPaxServeStats();
  b.year = year;
}

function OpexPaxServeSize(b, lines)
{
  local size = lines == null ? 0 : lines.len();
  if (b.head != null) {
    // New lines are appended, possibly in the same pass as a removal.
    local tail = size ? lines.top() : null;
    if (size == b.size && tail == b.head.tail) return size;
    if (size > b.size && b.size && !b.head.unseen && lines[b.size - 1] == b.head.tail) {
      b.cursors[0] = b.size;
      b.head.unseen = size - b.size;
    } else b.head.unseen = size;
    b.head.tail = tail;
    b.head.changed = b.visits;
  } else if (size == b.size) return size;
  b.swept = 0;
  b.size = size;
  return size;
}

// The air catalogue can call the orchestrator again in the same tick.
// Advance the shared calendar and primary cursor only as far as the first
// due single. Leave the secondary cursor and all construction for slack.
function OpexPaxServeHead(owner, b)
{
  local h = b.head;
  local tick = AIController.GetTick();
  if (tick == h.tick || tick == h.read || PAX_SERVICE.urgent || owner._lines == null) return;
  h.tick = tick;
  local size = OpexPaxServeSize(b, owner._lines);
  if (!size) return;
  local now = AIDate.GetCurrentDate();
  if (h.fleet != null && now >= h.fleet) {
    h.fleet = null;
    h.unseen = size;
  }
  if (!h.unseen && !b.dueSingle && b.firstDue == null && (!h.days.len() || now < h.days.top())) return;
  // Keep the original reading allowance even after a cheap first rejection.
  // One margin pays for confirmation, the other for the wrapper and return.
  local reserve = b.peak.read > IDLE_SLACK_OPCODE_RESERVE ? b.peak.read : IDLE_SLACK_OPCODE_RESERVE;
  reserve += IDLE_TOWN_MARGIN * 2;
  if (AIController.GetOpsTillSuspend() < reserve) return;
  local year = AIDate.GetYear(now);
  if (b.year == null) b.year = year;
  if (b.year != year) OpexPaxServeYear(b, year);
  if (b.day == null) b.day = now;
  while (b.day < now) {
    if (AIController.GetOpsTillSuspend() < reserve) return;
    OpexPaxServeAdvance(b);
  }
  // An obsolete position in either queue is not a visit to a new line.
  local stop = b.visits + size;
  while (b.visits < stop && (h.unseen || b.dueSingle || b.firstDue != null)) {
    if (AIController.GetOpsTillSuspend() < reserve || AIController.GetTick() != tick) return;
    b.scanNext = false;
    local mark = OpexOpsMeasureBegin();
    local read = OpexPaxServeVisit(owner, now, 0, null, mark);
    OpexPaxServeEnd(mark, read ? "read" : "skip");
    if (!read) { b.stats.skips++; continue; }
    if (typeof read == "table" && AIController.GetTick() == tick
        && AIController.GetOpsTillSuspend() >= IDLE_TOWN_MARGIN * 2)
      b.confirm(owner, read.line, read.card, now, read.quote, read.funds);
    return;
  }
}

// The orchestrator calls this step just after the rail catalogue slice.
// The slice keeps its place and its threshold, the reading takes the rest.
function OpexRailGrowTickServe(owner)
{
  OpexPaxServeHead(owner, PAX_SERVE);
  return OpexRailGrowTickBeforeServe(owner);
}

// Journal only. Count the turns which leave a due reading for want of
// opcodes, against the same allowance. An urgent train is not a refusal.
function OpexPaxServeHeadCounted(owner, b)
{
  local h = b.head;
  local last = h.tick;
  OpexPaxServeHeadUncounted(owner, b);
  if (h.tick == last || h.read == h.tick) return;
  if (!b.dueSingle && b.firstDue == null
      && (!h.days.len() || AIDate.GetCurrentDate() < h.days.top())) return;
  local reserve = b.peak.read > IDLE_SLACK_OPCODE_RESERVE ? b.peak.read : IDLE_SLACK_OPCODE_RESERVE;
  if (AIController.GetOpsTillSuspend() < reserve + IDLE_TOWN_MARGIN * 2) h.missed++;
}

// The count follows the last field of the existing yearly line.
function OpexPaxServeYearCounted(b, year)
{
  local due = b.due;
  b.due = due + " missed=" + b.head.missed;
  b.head.missed = 0;
  OpexPaxServeYearUncounted(b, year);
  b.due = due;
}

function OpexPaxServeInstallCount()
{
  ::OpexPaxServeHeadUncounted <- OpexPaxServeHead;
  ::OpexPaxServeHead = OpexPaxServeHeadCounted;
  ::OpexPaxServeYearUncounted <- OpexPaxServeYear;
  ::OpexPaxServeYear = OpexPaxServeYearCounted;
}

function OpexPaxServeSlack()
{
  this._refreshTownPopulationBeforeServe();
  local left = AIController.GetOpsTillSuspend();
  local b = PAX_SERVE;
  if (left < b.minimum) {
    b.stats.passes++;
    b.stats.empty++;
    return;
  }
  local now = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(now);
  if (b.year == null) b.year = year;
  if (b.day == null) b.day = now;
  local mark;
  if (b.year != year) {
    if (AIController.GetOpsTillSuspend() < OpexPaxServeBound("year") + IDLE_TOWN_MARGIN) {
      b.deferred++;
      return;
    }
    mark = OpexOpsMeasureBegin();
    OpexPaxServeYear(b, year);
    OpexPaxServeEnd(mark, "year");
  }
  local s = b.stats;
  s.passes += 1 + b.deferred;
  s.empty += b.deferred;
  b.deferred = 0;
  local reserve = b.minimum;
  if (AIController.GetOpsTillSuspend() < reserve) { s.empty++; return; }
  local before = s.reads;
  local skipped = s.skips;
  local f = OpexPaxServeFinance(this);
  local result = { checked = 0, docked = "" };
  local size = OpexPaxServeSize(b, this._lines);
  while (b.day < now && AIController.GetOpsTillSuspend() >= reserve + OpexPaxServeBound("calendar")) {
    mark = OpexOpsMeasureBegin();
    OpexPaxServeAdvance(b);
    OpexPaxServeEnd(mark, "calendar");
  }
  // Prime the watch bound before scanning. After a read the remaining
  // budget might never reach the initial reserve on a large network.
  if (!b.peak.watch && b.watches.len() && AIController.GetOpsTillSuspend() >= reserve + OpexPaxServeBound("watch")) {
    mark = OpexOpsMeasureBegin();
    OpexPaxServeWatch(b, now, result);
    OpexPaxServeEnd(mark, "watch");
  }
  // Carry the sweep across passes. An expired single preempts the next
  // secondary step even if it was not due when we passed its position.
  for (local i = 0; b.day == now && i < size * 2; i++) {
    if (b.head != null) {
      if (PAX_SERVICE.urgent || b.head.read == AIController.GetTick()) break;
      b.scanNext = false;
    }
    local need = OpexPaxServeBound("read");
    // A cheap rejection does not bound a first admission with a full consist.
    if (!b.priced && need < IDLE_SLACK_OPCODE_RESERVE) need = IDLE_SLACK_OPCODE_RESERVE;
    if (b.peak.skip > need) need = b.peak.skip;
    // Keep an eligible reminder at the front until its booking also fits.
    // An allowance for an existing job already covers that booking.
    if (b.firstDue != null && !b.scanNext && b.confirm != null
        && reserve == b.peak.pass + IDLE_TOWN_MARGIN) need += IDLE_TOWN_MARGIN;
    if (AIController.GetOpsTillSuspend() < reserve + need) break;
    mark = OpexOpsMeasureBegin();
    if (b.dueSingle && b.swept >= size) b.swept = 0;
    local read = OpexPaxServeVisit(this, now, b.swept < size ? 0 : 1, f, mark);
    if (!read) s.skips++;
    OpexPaxServeEnd(mark, read ? "read" : "skip");
    // Booking fits in one town margin (test_confirm_without_scan_or_command).
    // Keep the normal margin for logging, returning and sleeping. If only
    // that remains, the ordinary picker retains the confirmed card.
    if (typeof read == "table" && AIController.GetTick() == mark.tick
        && AIController.GetOpsTillSuspend() >= IDLE_TOWN_MARGIN + b.peak.pass + IDLE_TOWN_MARGIN) {
      b.confirm(this, read.line, read.card, now, read.quote, f);
      if (AIController.GetOpsTillSuspend() < IDLE_TOWN_MARGIN + b.peak.pass) break;
    }
  }
  for (local i = b.watches.len() - result.checked; i > 0 && b.watches.len(); i--) {
    if (AIController.GetOpsTillSuspend() < reserve + OpexPaxServeBound("watch")) break;
    mark = OpexOpsMeasureBegin();
    OpexPaxServeWatch(b, now, result);
    OpexPaxServeEnd(mark, "watch");
  }
  if (AIController.GetOpsTillSuspend() < OpexPaxServeBound("pass")) return;
  mark = OpexOpsMeasureBegin();
  if (DECISION_LOG && !FAIR_PLAY_COURTESY)
    OpexPaxServeLog("action=pass left=" + left + " ops=" + (left - AIController.GetOpsTillSuspend())
      + " reads=" + (s.reads - before) + " skips=" + (s.skips - skipped) + OpexPaxServeFunds(f)
      + " ready=" + b.ready + " checked=" + result.checked + " docked=" + result.docked);
  OpexPaxServeEnd(mark, "pass");
  b.minimum = OpexPaxServeBound("pass") + IDLE_TOWN_MARGIN;
}

function OpexRailPaxServeInstall(mask)
{
  if (mask != 1 && mask != 3 && mask != 7) return;
  OpexAI._refreshTownPopulationBeforeServe <- OpexAI._refreshTownPopulationDuringSlack;
  OpexAI._refreshTownPopulationDuringSlack <- OpexPaxServeSlack;
  if (mask == 7) {
    PAX_SERVE.head = { tick = null, read = null, unseen = 0, days = [], fleet = null, tail = null,
      changed = 0, rotations = {}, firstDue = null, lastDue = null, discover = false, missed = 0 };
    // A closed card has -1 as its first date, so the head drops none.
    PAX_SERVE.dropBelow = -1;
    ::OpexRailGrowTickBeforeServe <- OpexRailGrowTick;
    ::OpexRailGrowTick = OpexRailGrowTickServe;
  }
}

// Both loops call Sleep(1) immediately after the slack hook. Only the
// service instance sees this controller. Consume the hook before stepping:
// an ordinary sleep (including the fallback in _finishPass) stays native.
function OpexPaxServeInstallSleep()
{
  OpexAI.AIController <- class extends AIController {
    static function Sleep(ticks) {
      local owner = ::PAX_SERVE.finish;
      if (owner == null || ticks != 1) return ::AIController.Sleep(ticks);
      ::PAX_SERVE.finish = null;
      owner._finishPass();
    }
  };
}
