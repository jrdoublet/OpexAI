// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Evaluate an upgrade on the same site even when no extra airport slot is available.
function OpexAirUpgradeChooseInPlace(owner)
{
  local st = AIR_UPGRADE;
  local purse = OpexIdlePurse(owner);
  local reserves = {};
  local kDec = OpexGetCachedDiscountFactor();
  if (kDec < 1) kDec = 1;
  local best = null;
  local at = -1;
  // No queue mutation before the winner is known.
  local quotes = st.quotes;
  local count = purse == null ? 0 : quotes.len();
  for (local i = 0; i < count; i++) {
    local quote = quotes[i];
    local engine = quote.plane.id;
    if (!(engine in reserves)) {
      if (quote.outlay > purse) continue;
      reserves.rawset(engine, OpexCityFeederCashReserve(engine));
    }
    if (quote.outlay + reserves[engine] > purse) continue;
    quote.score = OpexProjectScore(quote.gain, quote.capital > kDec ? quote.capital : kDec);
    if (best != null && (quote.score < best.score
        || (quote.score == best.score && quote.lineId > best.lineId))) continue;
    best = quote;
    at = i;
  }
  if (best != null && best.month != OpexAirUpgradeMonth()) {
    local line = owner._findLineById(best.lineId);
    st.quotes.remove(at);
    if (OpexAirUpgradeEligible(line)) OpexAirUpgradeRenew(owner, line, best);
    return;
  }
  st.choose = false;
  st.retry = false;
  local reason = null;
  if (best == null) reason = purse == null ? "unknown" : (st.quotes.len() == 0 ? "none" : "idle");
  else if (OpexIdleAwaited(owner, purse, best.score)) reason = "project";
  if (reason != null) {
    st.retry = st.early;
    if (DECISION_LOG) OpexDecide("AIR_UPGRADE_SKIP", "reason=" + reason + " quotes=" + st.quotes.len()
        + " purse=" + purse + (best != null ? " line=" + best.lineId + " outlay=" + best.outlay : ""));
    return;
  }
  st.quotes.remove(at);
  st.work = best;
  if (DECISION_LOG) OpexDecide("AIR_UPGRADE_PICK", "line=" + best.lineId + " engine=" + best.plane.id
      + " planes=" + best.planes + " outlay=" + best.outlay + " gain=" + best.gain + " score=" + best.score
      + " purse=" + purse);
}

function OpexAirUpgradeInPlaceGrace(owner, st, work)
{
  if (st.month > work.month + 1) OpexAirUpgradeDrop(owner, "fleet_wait");
}
