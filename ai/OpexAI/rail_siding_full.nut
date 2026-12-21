// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* H6 : dimensionner le premier evitement voyageurs pour les voitures que
 * le quai existant peut accueillir. V284 reprend clearTiles aux extensions.
 * Seul le curseur de la geometrie appartient a la ligne. Ces deux tables
 * transitoires indiquent a quelle recherche il appartient entre deux tours. */
SIDING_FULL_TRY <- {};
SIDING_FULL_FALLBACK <- {};

function OpexSidingFullApplies(line)
{
  return line != null && ("kind" in line) && line.kind == "pax";
}

function OpexSidingFullPlan(owner, line, trainLength)
{
  if (!OpexSidingFullApplies(line))
    return OpexSidingFullBase(owner, line, trainLength);

  // GetLength compte en seiziemes de case, comme dans OpexRailDensifySidingPlan.
  local currentTiles = (trainLength + 15) / 16;
  local maxTiles = OpexV284Limit(line);
  local id = line.lineId;
  local plan = null;
  local fallback = false;
  if (maxTiles <= currentTiles) {
    if (id in SIDING_FULL_TRY) delete SIDING_FULL_TRY[id];
    if (id in SIDING_FULL_FALLBACK) delete SIDING_FULL_FALLBACK[id];
    plan = OpexSidingFullBase(owner, line, trainLength);
  } else if (id in SIDING_FULL_FALLBACK) {
    fallback = true;
  } else {
    // Apres Load, un curseur sans temoin peut viser une rame plus courte.
    if (("railDensifyShapeCursor" in line) && !(id in SIDING_FULL_TRY))
      line.rawdelete("railDensifyShapeCursor");
    plan = OpexSidingFullBase(owner, line, maxTiles * 16);
    if ("railDensifyShapeCursor" in line) {
      SIDING_FULL_TRY[id] <- true;
    } else {
      if (id in SIDING_FULL_TRY) delete SIDING_FULL_TRY[id];
      fallback = plan == null;
    }
  }
  // Un echec definitif consomme le curseur. Le repli commence au rang zero.
  if (fallback) {
    plan = OpexSidingFullBase(owner, line, trainLength);
    if ("railDensifyShapeCursor" in line) SIDING_FULL_FALLBACK[id] <- true;
    else if (id in SIDING_FULL_FALLBACK) delete SIDING_FULL_FALLBACK[id];
  }
  // Decision de recherche seulement. La pose effective est confirmee par siding_done.
  if (DECISION_LOG) {
    local result = ("railDensifyShapeCursor" in line) ? "resume" : (fallback ? "fallback" : "full");
    OpexRailDensifyLog(line, "siding_full", "full=" + maxTiles + " current=" + currentTiles + " result=" + result);
  }
  return plan;
}

function OpexSidingFullInstall()
{
  ::OpexSidingFullBase <- OpexRailDensifySidingPlan;
  ::OpexRailDensifySidingPlan = OpexSidingFullPlan;
}
