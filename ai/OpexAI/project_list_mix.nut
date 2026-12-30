// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bind to the controller, not to an array that reconciliation can replace.
const MIX_YEAR_DAYS = 365;
function OpexMixLaid()
{
  local cutoff = AIDate.GetCurrentDate() - MIX_YEAR_DAYS;
  local laid = 0;
  if (this._lines != null) foreach (line in this._lines)
    if (line.mode == "rail" && ("buildDate" in line) && line.buildDate > cutoff) laid++;
  return laid;
}

function OpexLoadSettingsMixed()
{
  ::OpexMixLaid = OpexMixLaid.bindenv(this);
  OpexLoadSettingsBeforeMixed();
  // Factory insertion is bound to the current controller during settings.
  ::OpexInsertBeforeMix = OpexProjectInsertDefensive;
}

// Observe actual admissions, including fitted fleet copies. A fundScore on
// an alternative alone can be stale or belong to a rejected project.
MIX_OFFERS <- null;
function OpexMixInsert(best, p, field, limit, early = false, historic = false)
{
  if (field == "fundScore" && p.mode != "rail" && limit == PROJECT_TOP_K)
    MIX_OFFERS.append(p);
  OpexInsertBeforeMix(best, p, field, limit, early, historic);
}

// Only outsiders compete here. A defensive tier above zero would already
// precede every rail. Keep the original insertion order on exact ties.
function OpexMixAhead(a, b)
{
  if (a.score != b.score) return a.score > b.score;
  if (a.revenue != b.revenue) return a.revenue > b.revenue;
  return a.index < b.index;
}

function OpexMixSift(heap, i)
{
  local item = heap[i];
  while (true) {
    local child = i * 2 + 1;
    if (child >= heap.len()) break;
    if (child + 1 < heap.len() && OpexMixAhead(heap[child + 1], heap[child])) child++;
    if (!OpexMixAhead(heap[child], item)) break;
    heap[i] = heap[child];
    i = child;
  }
  heap[i] = item;
}

function OpexMixList(best, offers, budget)
{
  if (best.len() != PROJECT_TOP_K || offers.len() == 0) return best;
  // A leading aircraft already has priority, whatever the calendar year.
  if (best[0].mode == "air" || best[0].mode == "fleet") return best;
  local rails = 0;
  local present = {};
  foreach (p in best) {
    if (p.mode == "rail") rails++;
    else present.rawset(p, true);
  }
  if (rails <= 1 || offers.len() == best.len() - rails) return best;
  local keep = OpexMixLaid() + 1;
  if (rails <= keep) return best;

  // Already ranked non-rail projects keep their places and cost. Never
  // displace one in favour of a cheaper, lower-ranked project.
  local cash = budget;
  local seen = 0;
  foreach (p in best) {
    if (p.mode == "rail" && ++seen > keep) continue;
    cash -= OpexProjectFinanceCapital(p);
    if (cash <= 0) return best;
  }

  local heap = [];
  foreach (index, p in offers) {
    if (p in present) continue;
    local cost = OpexProjectFinanceCapital(p);
    if (cost > cash) continue;
    heap.append({ p = p, cost = cost, index = index,
        score = OpexProjectSelectionScore(p, "fundScore"),
        revenue = ("revenueAnnual" in p) ? p.revenueAnnual : 0 });
  }
  for (local i = heap.len() / 2 - 1; i >= 0; i--) OpexMixSift(heap, i);
  local added = [];
  while (heap.len() && added.len() < rails - keep) {
    local top = heap[0];
    if (top.cost <= cash) {
      added.append(top.p);
      cash -= top.cost;
    }
    local last = heap.pop();
    if (heap.len()) {
      heap[0] = last;
      OpexMixSift(heap, 0);
    }
  }
  if (added.len() == 0) return best;

  // Backfill with the next rails in original order. As in the original
  // list these are alternatives, not simultaneous commitments.
  // Compact in place. The write index never exceeds the read index.
  // Keep the funded array paired with its quotes until stats are stamped.
  local next = 0;
  local remaining = rails - added.len();
  foreach (p in best) {
    if (p.mode == "rail" && --remaining < 0) continue;
    best[next++] = p;
  }
  foreach (p in added) best[next++] = p;
  if (DECISION_LOG) {
    local counts = { air = 0, fleet = 0, road = 0, water = 0 };
    foreach (p in added) counts[p.mode]++;
    OpexDecide("PROJECT_LIST_MIX", "kept=" + (rails - added.len()) + " removed=" + added.len()
        + " protected=" + keep + " air=" + counts.air + " fleet=" + counts.fleet
        + " road=" + counts.road + " water=" + counts.water
        + " cash_before=" + budget + " cash_after=" + cash);
  }
  return best;
}

function OpexProjectSelectAffordableMixed(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  if (!realSelection || limit != PROJECT_TOP_K || alternatives.len() <= limit
      || !MODE_RAIL || OpexModePrioHoldsAir())
    return OpexProjectSelectAffordableBeforeMixed(alternatives, capitalBudget, limit, realSelection, abandonedPairs);

  local offers = [];
  local best = null;
  ::MIX_OFFERS = offers;
  ::OpexProjectInsertDefensive = OpexMixInsert;
  try {
    best = OpexProjectSelectAffordableBeforeMixed(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
  } catch (error) {
    ::OpexProjectInsertDefensive = OpexInsertBeforeMix;
    ::MIX_OFFERS = null;
    throw error;
  }
  ::OpexProjectInsertDefensive = OpexInsertBeforeMix;
  ::MIX_OFFERS = null;
  return OpexMixList(best, offers, capitalBudget);
}

OpexLoadSettingsBeforeMixed <- OpexLoadSettings;
::OpexLoadSettings = OpexLoadSettingsMixed;
OpexInsertBeforeMix <- OpexProjectInsertDefensive;
OpexProjectSelectAffordableBeforeMixed <- OpexProjectSelectAffordable;
::OpexProjectSelectAffordable = OpexProjectSelectAffordableMixed;
