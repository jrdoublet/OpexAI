// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// One opening only. The four-stop service has its own ledger, never a pair
// in _lines: a two-terminal repair or extension would destroy its orders.
FLOOP_STATE <- { phase = "new" };
FLOOP_OWNER <- null;
FLOOP_BILL <- null;

function OpexFloopInit()
{
  this._floopInitBase();
  ::FLOOP_OWNER = this;
  // Install after the catalogue and billing wrappers chosen by LoadSettings.
  if (OpexBuildLine != OpexFloopLine) {
    ::OpexFloopLineBase <- OpexBuildLine;
    ::OpexBuildLine = OpexFloopLine;
  }
  if (!MODE_RAIL) {
    if (FLOOP_STATE.phase != "new") OpexFloopClose(FLOOP_STATE);
    return;
  }
  if (FLOOP_STATE.phase != "new") return;
  local choices = OpexFloopChoices();
  // NoAI saves integers, not floats. Publish only after projection, so a
  // save interrupting the initial scan will rerun the scan on load.
  foreach (row in choices) {
    delete row.roi;
    row.price = row.price.tointeger();
    row.profit = row.profit.tointeger();
  }
  ::FLOOP_STATE = { phase = choices.len() ? "ready" : "done", choices = choices };
  if (!choices.len()) OpexFloopLog("fail=no_choice");
}

// Everything the company can spend today, loan included.
function OpexFloopFunds()
{
  return AICompany.GetBankBalance(AICompany.COMPANY_SELF)
      + AICompany.GetMaxLoanAmount() - AICompany.GetLoanAmount();
}

function OpexFloopByReturn(a, b)
{
  local gap = b.profit * a.cost - a.profit * b.cost;
  return gap < 0 ? -1 : (gap > 0 ? 1 : 0);
}

// The ordinary list, best annual return first. Before the first list, months
// into the game, nothing competes for the purse and the loan would stay idle:
// the loop then only has to be worth its price.
function OpexFloopRivals(owner)
{
  local rows = [];
  OpexEnsureSelection(owner);
  local best = owner == null || owner._projects == null ? null : owner._projects.best;
  if (best == null) return rows;
  for (local i = 0; i < best.len(); i++) {
    local cost = best[i] == null ? 0 : OpexProjectFinanceCapital(best[i]);
    if (cost > 0 && best[i].profitAnnual > 0) rows.append({ profit = best[i].profitAnnual, cost = cost });
  }
  rows.sort(OpexFloopByReturn);
  return rows;
}

// Annual profit of the projects that this price pushes out of the purse. One
// small project with a better return is no reason to refuse the loop when the
// purse pays for both; a purse larger than the list loses nothing.
function OpexFloopLost(rows, purse, price)
{
  local left = purse - price;
  local lost = 0.0;
  for (local i = 0; i < rows.len() && purse > 0; i++) {
    local cost = rows[i].cost;
    local taken = cost < purse ? cost : purse;
    local kept = left <= 0 ? 0 : (cost < left ? cost : left);
    lost += rows[i].profit.tofloat() * (taken - kept) / cost;
    purse -= taken;
    left -= kept;
  }
  return lost;
}

function OpexFloopDecide(owner)
{
  local s = FLOOP_STATE;
  if (s.phase != "ready") return false;
  local rows = OpexFloopRivals(owner);
  local funds = OpexFloopFunds();
  local eligible = [];
  for (local i = 0; i < s.choices.len(); i++) {
    local row = s.choices[i];
    if (row.price <= funds && row.profit > OpexFloopLost(rows, funds, row.price)) eligible.append(row);
  }
  local best = s.choices[0];
  if (DECISION_LOG) {
    local cost = 0;
    for (local i = 0; i < rows.len(); i++) cost += rows[i].cost;
    OpexFloopLog("compare=" + best.profit + "/" + best.price + " lost=" + OpexFloopLost(rows, funds, best.price)
        + " rivals=" + rows.len() + "/" + cost + " funds=" + funds + " eligible=" + eligible.len());
  }
  if (!eligible.len()) {
    OpexFloopLog(best.price > funds ? "fail=funds" : "fail=return");
    ::FLOOP_STATE = { phase = "done" };
    return false;
  }
  ::FLOOP_STATE = { phase = "plan", choices = eligible, row = eligible[0], index = 0, spent = 0 };
  return true;
}

function OpexFloopFinance(price)
{
  local s = FLOOP_STATE;
  if (s.row.profit <= OpexFloopLost(OpexFloopRivals(FLOOP_OWNER), OpexFloopFunds(), price)) {
    OpexFloopLog("fail=quote_return price=" + price);
    return false;
  }
  return OpexFloopBorrow(price);
}

function OpexFloopBorrow(price)
{
  local gap = price - AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (gap <= 0) return true;
  local loan = AICompany.GetLoanAmount() + gap;
  return loan <= AICompany.GetMaxLoanAmount() && AICompany.SetMinimumLoanAmount(loan);
}

// Terrain or a bridge can exceed the base price. The failed test mode
// has gone out of scope before requesting credit for a second estimate.
function OpexFloopFundRetry()
{
  if (AIError.GetLastError() != AIError.ERR_NOT_ENOUGH_CASH) return false;
  local target = min(OpexFloopFunds(), FLOOP_STATE.row.price);
  return AICompany.GetBankBalance(AICompany.COMPANY_SELF) < target && OpexFloopBorrow(target);
}

function OpexFloopBuilding(s)
{
  return s.phase == "plan" || s.phase == "route" || s.phase == "lay"
      || s.phase == "buy" || s.phase == "start" || s.phase == "rollback";
}

// Repayment uses the raw balance, bypassing the portfolio reservation.
// Only keep a loan outstanding if the normal repayment could spend the quote.
function OpexFloopRepay(year)
{
  local s = FLOOP_STATE;
  if ((s.phase == "lay" || s.phase == "buy") && s.quote - s.spent > LOAN_REPAY_FLOOR) return;
  return this._floopRepayBase(year);
}

function OpexFloopCapital()
{
  local cash = OpexFloopCapitalBase();
  local s = FLOOP_STATE;
  if (!OpexFloopBuilding(s)) return cash;
  local price = s.phase == "plan" || !("quote" in s) ? s.choices[s.index].price : s.quote;
  local left = price - s.spent;
  if (left <= 0) return cash;
  return cash > left ? cash - left : 0;
}

// Only the executor knows that all its preliminary checks passed. Intercept
// both exits: search from scratch and immediate execution of a prepared plan.
function OpexFloopSearch(candidate, ratio, cap, pos)
{
  if (OpexFloopDecide(this)) return { pending = true };
  return this._floopSearchBase(candidate, ratio, cap, pos);
}

function OpexFloopLine(catalog, budget, candidate, ratio, cap = null)
{
  // CASH leaves the prepared plan intact. The outer pass translates this
  // transient refusal (or pending above) to deferred for the portfolio.
  if (OpexFloopDecide(FLOOP_OWNER)) return { ok = false, reason = "CASH" };
  if (cap == null) return OpexFloopLineBase(catalog, budget, candidate, ratio);
  return OpexFloopLineBase(catalog, budget, candidate, ratio, cap);
}

function OpexFloopAttempt(year, project, rank, built, discards, anchor, yy)
{
  if (OpexFloopBuilding(FLOOP_STATE) || (project != null && OpexFloopTaken(project)))
    return { outcome = "deferred", discards = discards };
  local n = discards.len();
  local result = this._floopAttemptBase(year, project, rank, built, discards, anchor, yy);
  if (!OpexFloopBuilding(FLOOP_STATE)) return result;
  if (result.discards.len() > n) result.discards.resize(n);
  return { outcome = "deferred", discards = result.discards };
}

function OpexFloopTick()
{
  if (FLOOP_STATE.phase == "ready") OpexFloopDecide(this);
  local s = FLOOP_STATE;
  if (s.phase == "live") {
    if (!("lineId" in s)) {
      s.lineId <- this._nextLineId++;
      OpexFloopLog("line=" + s.lineId + " group=" + s.group + " spent=" + s.spent);
    }
    OpexFloopLife(s);
  }
  else if (OpexFloopBuilding(s)) {
    if (s.phase == "lay" || s.phase == "buy")
      ::FLOOP_BILL = { before = s.spent, meter = AIAccounting() };
    OpexFloopBuild(s);
    if (FLOOP_BILL != null) {
      s.spent = FLOOP_BILL.before + FLOOP_BILL.meter.GetCosts();
      ::FLOOP_BILL = null;
    }
    if (s.phase == "failed") ::FLOOP_STATE = { phase = "failed" };
    if (s.phase == "live") {
      s.choices = [s.row];
      s.index = 0;
    }
  }
  return this._floopTickBase();
}

function OpexFloopSave()
{
  local data = this._floopSaveBase();
  // A suspended command may have charged us already. Snapshot the bill
  // without saving the accounting instance or billing the running AI twice.
  local s = FLOOP_STATE;
  if (FLOOP_BILL != null) {
    s = clone s;
    s.spent = FLOOP_BILL.before + FLOOP_BILL.meter.GetCosts();
  }
  data.firstFreightLoop <- s;
  return data;
}

function OpexFloopLoad(version, data)
{
  this._floopLoadBase(version, data);
  // An old save has no proof that the first rail opportunity is still open.
  ::FLOOP_STATE = { phase = "done" };
  if (typeof data != "table" || !("firstFreightLoop" in data)) return;
  local s = data.firstFreightLoop;
  if (typeof s == "table" && "phase" in s) {
    if (s.phase == "lay" || s.phase == "buy") s.recheck <- true;
    ::FLOOP_STATE = s;
  }
}

OpexFloopCapitalBase <- OpexAvailableCapital;
::OpexAvailableCapital = OpexFloopCapital;
OpexAI._floopRepayBase <- OpexAI._tryRepayLoan;
OpexAI._tryRepayLoan <- OpexFloopRepay;
OpexAI._floopInitBase <- OpexAI._initRailSearchSlots;
OpexAI._initRailSearchSlots <- OpexFloopInit;
OpexAI._floopSearchBase <- OpexAI._startRailSearch;
OpexAI._startRailSearch <- OpexFloopSearch;
OpexAI._floopAttemptBase <- OpexAI._tryBuildRailProject;
OpexAI._tryBuildRailProject <- OpexFloopAttempt;
OpexAI._floopTickBase <- OpexAI._runOrchestratorTick;
OpexAI._runOrchestratorTick <- OpexFloopTick;
OpexAI._floopSaveBase <- OpexAI.Save;
OpexAI.Save <- OpexFloopSave;
OpexAI._floopLoadBase <- OpexAI.Load;
OpexAI.Load <- OpexFloopLoad;

// A road or ship offer published before the choice can still be in the
// current pass. Both executors use raw bank balance for their last check.
function OpexFloopHold(project)
{
  return OpexFloopTaken(project) || (OpexFloopBuilding(FLOOP_STATE)
      && OpexProjectFinanceCapital(project) > OpexAvailableCapital());
}

function OpexFloopRoad(year, project, rank, discards, anchor, yy)
{
  if (OpexFloopHold(project)) return { outcome = "deferred", discards = discards };
  return this._floopRoadBase(year, project, rank, discards, anchor, yy);
}

function OpexFloopWater(year, project, rank, built, discards, anchor, yy)
{
  if (OpexFloopHold(project)) return { outcome = "deferred", discards = discards };
  return this._floopWaterBase(year, project, rank, built, discards, anchor, yy);
}

OpexAI._floopRoadBase <- OpexAI._tryBuildRoadProject;
OpexAI._tryBuildRoadProject <- OpexFloopRoad;
OpexAI._floopWaterBase <- OpexAI._tryBuildWaterProject;
OpexAI._tryBuildWaterProject <- OpexFloopWater;

// The class is still open only at initial module installation.
OpexAI._floopLostBase <- OpexAI._onVehicleLost;
OpexAI._onVehicleLost <- OpexFloopVehicleLost;
OpexAI._floopCrashBase <- OpexAI._onVehicleCrashed;
OpexAI._onVehicleCrashed <- OpexFloopVehicleCrashed;
::OpexValidBeforeFloop <- OpexCandidateStillValid;
::OpexCandidateStillValid = OpexFloopValid;
::OpexValidIndexedBeforeFloop <- OpexCandidateStillValidIndexed;
::OpexCandidateStillValidIndexed = OpexFloopValidIndexed;
