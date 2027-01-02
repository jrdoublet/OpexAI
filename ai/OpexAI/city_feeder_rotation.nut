// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// The first possible line id is inclusive. If B's parent disappeared,
// resume at A of its successor. Use the ordered view after a repair.
// Never save an index.
OPEX_CITY_FEEDER_CENTRE.nextId <- -1;
OPEX_CITY_FEEDER_CENTRE.nextB <- false;

function OpexFeederFirstLine(lines, id)
{
  local lo = 0;
  local hi = lines.len();
  while (lo < hi) {
    local mid = (lo + hi) / 2;
    local line = lines[mid];
    if (!line || !("lineId" in line)) {
      // Older lists may contain entries without an id.
      for (local i = lo; i < hi; i++) {
        local item = lines[i];
        if (item && ("lineId" in item) && item.lineId >= id) return i;
      }
      lo = hi;
    } else if (line.lineId < id) lo = mid + 1;
    else hi = mid;
  }
  return lo == lines.len() ? 0 : lo;
}

// Keep recovery and the monthly fleet pass ahead of the same single-town
// allowance as OpexCityFeederCentreRun. Both journal modes use this body.
function OpexCityFeederCentreRunRotating(owner, year, now, month)
{
  if (!OpexCityFeederEnabled() || owner == null || owner._lines == null
      || owner._catalog == null) return false;
  local st = OPEX_CITY_FEEDER_CENTRE;
  local lines = owner._lines;
  st.broke = null;
  st.backlog = 0;
  st.units = 0;
  st.fleet = 0;
  st.due = 0;
  st.towns = 0;
  st.deferred = 0;
  if (st.recovered != month) {
    if (OpexAirportFeederRecover(owner)) {
      st.month = month;
      st.outcome = "recover";
      return false;
    }
    st.recovered = month;
  }
  local changed = false;
  if (st.fleetMonth != month) {
    st.fleetMonth = month;
    for (local i = 0; i < lines.len(); i++) {
      local line = lines[i];
      if (!line || !("centre" in line) || !line.centre || !("purpose" in line)
          || line.purpose != "city_feeder" || line.scrapping) continue;
      st.fleet++;
      if (OpexCityFeederCentreFleet(owner, line, year)) changed = true;
    }
  }
  // A search appends only road lines. Freeze the length so wraparound
  // visits the original parents once, including A after a start on B.
  if (("reordered" in st) && OpexFeederNeedsOrder(lines, st))
    lines = OpexOrderedFeederLines(lines);
  local n = lines.len();
  local start = OpexFeederFirstLine(lines, st.nextId);
  local first = st.nextB && n && lines[start] && ("lineId" in lines[start])
      && lines[start].lineId == st.nextId ? 1 : 0;
  local count = n + first;
  for (local i = 0; i < count; i++) {
    local line = lines[(start + i) % n];
    if (!line || !("mode" in line)
        || !((line.mode == "air" && MODE_AIR) || (line.mode == "rail" && MODE_RAIL))
        || !("lineId" in line) || !("stationA" in line) || !("stationB" in line)
        || (("scrapping" in line) && line.scrapping)) continue;
    local begin = i == 0 ? first : 0;
    local limit = i == n ? first : CENTRE_LINE_ENDS;
    st.units += limit - begin;
    for (local end = begin; end < limit; end++) {
      local endB = end != 0;
      if (!OpexCityFeederCentreEndDue(line, endB, now)) continue;
      st.due++;
      if (st.broke != null) {
        // The fleet may have exhausted the reserve before the first hub.
        if (!st.deferred) {
          st.nextId = line.lineId;
          st.nextB = endB;
        }
        st.deferred++;
        continue;
      }
      if (st.towns > 0) { st.backlog++; continue; }
      local status = OpexCityFeederCentreHub(owner, line, endB, year, now);
      if (status == "defer") {
        // Even a partially served hub keeps priority for its unpaid cargo.
        st.nextId = line.lineId;
        st.nextB = endB;
        st.deferred++;
      } else {
        st.nextId = endB ? line.lineId + 1 : line.lineId;
        st.nextB = !endB;
      }
      if (st.worked) st.towns++;
      if (DECISION_LOG) OpexDecide("CENTRE_FEEDER", "action=visit line=" + line.lineId
          + " end=" + (endB ? "B" : "A") + " status=" + status);
    }
  }
  st.month = month;
  st.outcome = st.backlog > 0 ? "backlog" : "end";
  return changed || st.towns > 0;
}

::OpexCityFeederCentreRun = OpexCityFeederCentreRunRotating;
::OpexCityFeederCentreRunLogged = OpexCityFeederCentreRunRotating;
