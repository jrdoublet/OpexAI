// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* En densification voyageurs, ESTIM finance la deuxieme rame et son
 * evitement au devis complet. Les extensions gardent le plancher de flotte. */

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

function OpexRailDensifyPaxSelect(owner, year)
{
  // Masquer la reserve dans cette passe seulement. Eval la retablit pour les
  // extensions avant classement, meme si le crible est suspendu.
  local scan = { run = OpexPaxFirstScan, limit = null,
      OpexAvailableCapital = OpexRailPaxFirstCash,
      OpexRailDensifyPaxEval = OpexRailPaxFirstEval,
      RAIL_FILL_RESERVE = 0 };
  return scan.run(owner, year);
}
