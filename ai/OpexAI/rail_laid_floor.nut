// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Only the measured search-to-opening share of K_dec scales with distance.
RAIL_LAID <- { lines = [], sum = 0, days = 0, part = 0.0, factor = 0, started = -1 }; // lines : [date, cases, jours propres], du plus ancien au plus recent

function OpexRailLaidOpen(date, tiles, days = 0)
{
  RAIL_LAID.lines.append([date, tiles, days]);
  RAIL_LAID.sum += tiles;
  RAIL_LAID.days += days;
}

/* Les ouvertures sortent avec la fenetre de K_dec, que la selection calcule juste avant de noter. */
function OpexComputeDiscountFactorLaid()
{
  local data = OpexComputeDiscountFactorBeforeLaid();
  local lines = RAIL_LAID.lines, cutoff = AIDate.GetCurrentDate() - data.D;
  while (lines.len() > 0 && lines[0][0] < cutoff) {
    local gone = lines.remove(0);
    RAIL_LAID.sum -= gone[1];
    RAIL_LAID.days -= gone[2];
  }
  RAIL_LAID.factor = data.K_dec;
  RAIL_LAID.part = RAIL_LAID.days >= data.D ? 1.0 : RAIL_LAID.days.tofloat() / data.D;
  return data;
}

function OpexRailLaidFloor(project, kDec)
{
  if (RAIL_LAID.sum <= 0 || !("distance" in project) || project.distance <= 0) return kDec;
  local ratio = project.distance.tofloat() * RAIL_LAID.lines.len() / RAIL_LAID.sum;
  local own = kDec * (1 + RAIL_LAID.part * (ratio - 1));
  // Un trace deja calcule a paye sa recherche : sa longueur ne le penalise plus.
  if (own > kDec && ((("capitalIsActual" in project) && project.capitalIsActual)
      || (("payload" in project) && project.payload != null
          && ("capitalIsActual" in project.payload) && project.payload.capitalIsActual))) return kDec;
  return own;
}

function OpexCandidatePortfolioKeyLaid(candidate, kDec)
{
  return OpexCandidatePortfolioKeyBeforeLaid(candidate, OpexRailLaidFloor(candidate, kDec));
}

/* La selection divise ensuite par max(capital, K_dec) : corriger le profit du rapport des deux
 * denominateurs donne profit / max(capital, plancher de la ligne). */
function OpexProjectFundProfitLaid(project)
{
  local profit = OpexProjectFundProfitBeforeLaid(project);
  if (profit <= 0 || !("mode" in project) || project.mode != "rail") return profit;
  local common = RAIL_LAID.factor;
  local own = OpexRailLaidFloor(project, common);
  if (own == common) return profit;
  local capital = OpexEstimRailScoreCapital(project, OpexProjectFinanceCapital(project));
  return profit * (common > capital ? common : capital).tofloat() / (own > capital ? own : capital);
}

/* Une seule ligne neuve se cherche a la fois : son temps propre part d'ici. */
function OpexStartRailSearchLaid(candidate, alternativeRatio, hardCap, posPacked)
{
  RAIL_LAID.started = AIDate.GetCurrentDate();
  return this._startRailSearchBeforeLaid(candidate, alternativeRatio, hardCap, posPacked);
}

function OpexArbitrageRecordAttemptLaid(candidate, result, posPacked, year, railPlan = null)
{
  local built = this._arbitrageRecordAttemptBeforeLaid(candidate, result, posPacked, year, railPlan);
  local now = AIDate.GetCurrentDate();
  // Un trace pris au stock n'a pas de recherche a lui.
  if (built) OpexRailLaidOpen(now, this._lines.top().distance, RAIL_LAID.started < 0 ? 0 : now - RAIL_LAID.started);
  RAIL_LAID.started = -1;
  return built;
}

function OpexRailLaidByDate(a, b)
{
  return a[0] - b[0];
}

/* Rechargement : la meme fenetre, relue dans les lignes. Leur temps propre n'est pas sauvegarde : la part
 * repart de zero et revient avec les ouvertures. */
function OpexEstimRecomputeRevenueFactorsLaid(lines)
{
  RAIL_LAID.lines = [];
  RAIL_LAID.sum = 0;
  RAIL_LAID.days = 0;
  RAIL_LAID.started = -1;
  if (lines != null) foreach (line in lines)
    if (line != null && ("mode" in line) && line.mode == "rail" && ("buildDate" in line))
      OpexRailLaidOpen(line.buildDate, line.distance);
  RAIL_LAID.lines.sort(OpexRailLaidByDate);
  return OpexEstimRecomputeFactorsPreLaid(lines);
}

::OpexComputeDiscountFactorBeforeLaid <- OpexComputeDiscountFactor;
::OpexCandidatePortfolioKeyBeforeLaid <- OpexCandidatePortfolioKey;
::OpexProjectFundProfitBeforeLaid <- OpexProjectFundProfit;
::OpexEstimRecomputeFactorsPreLaid <- OpexEstimRecomputeRevenueFactors;
::OpexComputeDiscountFactor = OpexComputeDiscountFactorLaid;
::OpexCandidatePortfolioKey = OpexCandidatePortfolioKeyLaid;
::OpexProjectFundProfit = OpexProjectFundProfitLaid;
::OpexEstimRecomputeRevenueFactors = OpexEstimRecomputeRevenueFactorsLaid;
OpexAI._arbitrageRecordAttemptBeforeLaid <- OpexAI._arbitrageRecordAttempt;
OpexAI._arbitrageRecordAttempt <- OpexArbitrageRecordAttemptLaid;
OpexAI._startRailSearchBeforeLaid <- OpexAI._startRailSearch;
OpexAI._startRailSearch <- OpexStartRailSearchLaid;
