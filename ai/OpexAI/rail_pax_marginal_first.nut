// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* En densification voyageurs, ESTIM finance la deuxieme rame et son
 * evitement au devis complet. Les extensions gardent le plancher de flotte. */
OpexPaxFirstScan <- OpexRailDensifyPaxSelect;
OpexPaxFirstFunds <- OpexRailDensifyFunds;

function OpexRailPaxFirstFunds(owner, line, cost)
{
  if (line == null
      || !("kind" in line) || line.kind != "pax" || OpexRailLoopLiveVehicles(line).len() != 1
      || (line.lineId in owner._v284State.loops))
    return ::OpexPaxFirstFunds(owner, line, cost);
  local cash = ::OpexAvailableCapital();
  local ok = cost >= 0 && cash >= cost;
  if (DECISION_LOG)
    OpexRailDensifyLog(line, "pax_first_quote", "stage=" + (OpexV284Busy(owner) ? "depot" : "begin")
        + " cash=" + cash + " cost=" + cost + " ok=" + (ok ? 1 : 0)
        + " released=" + (ok && cash < cost + ::RAIL_FILL_RESERVE ? 1 : 0));
  return ok;
}

/* Memoriser le plafond exact lu par le selecteur, y compris si le tick
 * change pendant le crible. La caisse renvoyee est inchangee. */
function OpexRailPaxFirstCash()
{
  local cash = ::OpexAvailableCapital();
  this.limit = cash - ::RAIL_FILL_RESERVE;
  return cash;
}

function OpexRailPaxFirstEval(line, live, waiting)
{
  local ev = ::OpexRailDensifyPaxEval(line, live, waiting);
  if (ev.n != 1 && ev.reason == "" && ev.capex > this.limit) ev.reason = "cash";
  return ev;
}

function OpexRailPaxFirstScan(owner, year)
{
  // Masquer la reserve dans cette passe seulement. Eval la retablit pour les
  // extensions avant classement, meme si le crible est suspendu.
  local scan = { run = OpexPaxFirstScan, limit = null,
      OpexAvailableCapital = OpexRailPaxFirstCash,
      OpexRailDensifyPaxEval = OpexRailPaxFirstEval,
      RAIL_FILL_RESERVE = 0 };
  return scan.run(owner, year);
}

OpexRailDensifyPaxSelect = OpexRailPaxFirstScan;
OpexRailDensifyFunds = OpexRailPaxFirstFunds;
