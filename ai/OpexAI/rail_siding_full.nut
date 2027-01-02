// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Dimensionner le premier evitement voyageurs pour les voitures que
 * le quai existant peut accueillir. La croissance de la rame reprend clearTiles aux extensions.
 * Seul le curseur de la geometrie appartient a la ligne. Ces deux tables
 * transitoires indiquent a quelle recherche il appartient entre deux tours. */
SIDING_FULL_TRY <- {};
SIDING_FULL_FALLBACK <- {};

function OpexSidingFullApplies(line)
{
  return line != null && ("kind" in line) && line.kind == "pax";
}

function OpexRailDensifySidingPlan(owner, line, trainLength)
{
  if (!OpexSidingFullApplies(line))
    return OpexRailFindSidingForLength(owner, line, trainLength);

  // AIVehicle.GetLength compte en seiziemes de case. Pour arrondir au
  // dessus par division entiere, ajouter une case moins une unite.
  const TRAIN_LENGTH_UNITS_PER_TILE = 16;
  const TRAIN_LENGTH_CEILING_OFFSET = 15;
  local currentTiles = (trainLength + TRAIN_LENGTH_CEILING_OFFSET) / TRAIN_LENGTH_UNITS_PER_TILE;
  local maxTiles = OpexRailGrowMaxTrainLength(line);
  local id = line.lineId;
  local plan = null;
  local fallback = false;
  if (maxTiles <= currentTiles) {
    if (id in SIDING_FULL_TRY) delete SIDING_FULL_TRY[id];
    if (id in SIDING_FULL_FALLBACK) delete SIDING_FULL_FALLBACK[id];
    plan = OpexRailFindSidingForLength(owner, line, trainLength);
  } else if (id in SIDING_FULL_FALLBACK) {
    fallback = true;
  } else {
    // Apres Load, un curseur sans temoin peut viser une rame plus courte.
    if (("railDensifyShapeCursor" in line) && !(id in SIDING_FULL_TRY))
      line.rawdelete("railDensifyShapeCursor");
    plan = OpexRailFindSidingForLength(owner, line, maxTiles * TRAIN_LENGTH_UNITS_PER_TILE);
    if ("railDensifyShapeCursor" in line) {
      SIDING_FULL_TRY[id] <- true;
    } else {
      if (id in SIDING_FULL_TRY) delete SIDING_FULL_TRY[id];
      fallback = plan == null;
    }
  }
  // Un echec definitif consomme le curseur. Le repli commence au rang zero.
  if (fallback) {
    plan = OpexRailFindSidingForLength(owner, line, trainLength);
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
