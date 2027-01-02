// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le moteur peut reveiller la campagne classique plusieurs fois par an.
AIR_TURNOVER.weakYear <- -1;

function OpexTurnoverAvailable(line)
{
  return ("scrapping" in line) && !("airCrash" in line && (line.airCrash.missing > 0 || "loss" in line.airCrash))
      && !("airMailReplace" in line && line.airMailReplace > 0);
}

function OpexTurnoverRecentFirst(a, b)
{
  return b.line.lineId - a.line.lineId;
}

function OpexTurnoverRecentPrice(owner, market, year)
{
  if (market.rows.len() == 0 || market.actual <= 0 || market.forecast <= 0) return false;
  market.all.sort(OpexTurnoverRecentFirst);
  local seen = 0, earned = 0;
  local engines = {};
  for (local i = 0; i < market.all.len() && seen < market.peak; i++) {
    local row = market.all[i];
    seen += row.count;
    earned += row.profit;
    foreach (e, x in row.engines) {
      if (!(e in engines)) engines.rawset(e, 0);
      engines[e] += row.count;
    }
  }
  local best = 0;
  foreach (e, n in engines) {
    if (n > best && AIEngine.IsBuildable(e)) {
      best = n;
      market.engine = e;
    }
  }
  if (seen == 0 || market.engine < 0) return false;
  local airport = AIAirport.GetAirportType(market.all[0].line.stationA);
  if (!AIAirport.IsValidAirportType(airport)) return false;
  market.price = earned / seen;
  market.capital = AIEngine.GetPrice(market.engine) + 2 * AIAirport.GetPrice(airport);
  if (!market.sorted) market.rows.sort(OpexAirTurnoverBefore);
  market.floor = OpexAirTurnoverFloor(owner, year, market.peak);
  return true;
}

// Pendant une commande Save voit le nouveau lot des que scrapping est publie.
function OpexTurnoverSellBatch(owner, market, rows, year, limit, weak)
{
  local st = clone AIR_TURNOVER;
  st.limit = limit;
  st.market = { price = market.price, actual = market.actual, forecast = market.forecast };
  local surplus = OpexTurnoverSurplus();
  st.first = owner._nextLineId;
  st.sold = {};
  st.slots = 0;
  st.profit = 0;
  st.drain = true;
  st.refill = true;
  local whole = AIDate.GetCurrentDate() - AIDate.GetDate(year - 1, 1, 1);
  for (local i = 0; i < rows.len(); i++) {
    local row = rows[i];
    local lost = row.profit + row.running;
    if (lost < 0) lost = 0;
    if (lost > surplus) continue;
    local slots = st.slots + row.count;
    if (slots > market.peak) continue;
    local gain = market.price * row.count - row.profit;
    local cost = market.capital * row.count - row.resale;
    if (gain <= market.floor * row.count || gain * row.days <= cost * AIR_TURNOVER_YEAR) continue;
    if (slots * market.capital > OpexAvailableCapital()) continue;
    local line = row.line;
    if (AIDate.GetYear(AIDate.GetCurrentDate()) != year || OpexTurnoverLimit() != limit) break;
    if ("airPickup" in line && !OpexAirPickupClear(line)) continue;
    local now = ::OpexAirTurnoverFleet(owner, line, whole);
    if (now == null || line.scrapping || !OpexTurnoverAvailable(line)
        || gain * now.days <= (market.capital * row.count - now.resale) * AIR_TURNOVER_YEAR) continue;
    local next = clone st;
    next.slots = slots;
    next.profit += row.profit;
    if (!weak) {
      next.sold = clone st.sold;
      foreach (e, x in row.sold) next.sold.rawset(e, true);
    }
    if (!AIEngine.IsBuildable(market.engine) || slots * market.capital > OpexAvailableCapital()
        || OpexTurnoverRoom() != 0 || OpexTurnoverLimit() != limit
        || AIDate.GetYear(AIDate.GetCurrentDate()) != year) break;
    AIR_TURNOVER_PENDING = { line = line, state = next };
    if (OpexTurnoverScrap(owner, line, limit)) {
      surplus -= lost;
      st = next;
      AIR_TURNOVER = st;
    }
    AIR_TURNOVER_PENDING = null;
  }
  if (DECISION_LOG) OpexDecide("AIR_TURNOVER", "action=start weak=" + (weak ? 1 : 0)
      + " engine=" + market.engine + " price=" + market.price + " peak=" + market.peak
      + " slots=" + st.slots + " profit=" + st.profit);
}

function OpexTurnoverWeakStart(owner, year)
{
  local limit = OpexTurnoverLimit();
  local cash = OpexAvailableCapital();
  local recent = AIR_TURNOVER.weakYear == year ? null :
      { all = [], rows = [], sorted = false, peak = 0, actual = 0, forecast = 0, engine = -1, price = 0, capital = 0, floor = 0 };
  local market = ::OpexAirTurnoverMarket(owner, cash, recent);
  local quote = OpexAirTurnoverQuote(market, cash);
  if (OpexTurnoverRoom() != 0 || OpexTurnoverLimit() != limit || AIDate.GetYear(AIDate.GetCurrentDate()) != year) return;
  AIR_TURNOVER_PENDING = null;
  if (quote != null) OpexTurnoverSellBatch(owner, market, quote.rows, year, limit, false);
  if (AIR_TURNOVER.refill || recent == null) return;
  AIR_TURNOVER.weakYear = year;
  if (OpexTurnoverRecentPrice(owner, recent, year))
    OpexTurnoverSellBatch(owner, recent, recent.rows, year, limit, true);
}

// Rejouer un bilan interrompu. Ne jamais valider deux exercices melanges.
function OpexTurnoverWeakReview(owner, today)
{
  local st = AIR_TURNOVER;
  AIR_TURNOVER_PENDING = { line = null, state = clone st };
  OpexTurnoverReviewBeforeWeak(owner, today);
  if (OpexTurnoverLimit() != st.limit) {
    st.blocked = true;
    st.review = false;
  } else if (AIDate.GetYear(AIDate.GetCurrentDate()) != AIDate.GetYear(today)) {
    st.review = true;
    st.blocked = false;
  }
}

function OpexTurnoverWeakStep(owner, today)
{
  local st = AIR_TURNOVER;
  if (st.refill || st.review) {
    AIR_TURNOVER_PENDING = { line = null, state = clone st };
    if (OpexTurnoverLimit() != st.limit) {
      st.refill = false;
      if ("sampleDue" in st) delete st.sampleDue;
      if ("vacant" in st) delete st.vacant;
      st.review = false;
      st.market = null;
      st.blocked = true;
      if (owner._layerRevisions != null) st.engines = owner._layerRevisions.engines.air;
    }
  }
  try {
    ::OpexTurnoverStepBeforeWeak(owner, today);
  } catch (error) {
    AIR_TURNOVER_PENDING = null;
    throw error;
  }
  AIR_TURNOVER_PENDING = null;
}

::OpexTurnoverStepBeforeWeak <- OpexTurnoverStep;
::OpexTurnoverStep = OpexTurnoverWeakStep;
::OpexTurnoverReviewBeforeWeak <- OpexTurnoverReview;
::OpexTurnoverReview = OpexTurnoverWeakReview;
::OpexTurnoverStart = OpexTurnoverWeakStart;
