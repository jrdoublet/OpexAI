// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Avant de chercher le premier evitement voyageurs, chiffrer la voie
// droite que le constructeur essaie en premier. Le devis du terrain
// reste obligatoire avant de commencer les travaux.
function OpexFirstSidingQuote(line)
{
  if (!("kind" in line) || line.kind != "pax" || !("platformLength" in line))
    return OpexSidingFlatQuote(line);
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() != 1) return OpexSidingFlatQuote(line);
  local train = AIVehicle.GetLength(live[0]);
  local length = OpexRailGrowMaxTrainLength(line);
  if (train <= 0 || length <= 0) return OpexSidingFlatQuote(line);
  // La longueur du train est en seiziemes de case. Comme le constructeur,
  // viser le quai entier sauf si la recherche a deja du se rabattre sur la rame.
  local occupied = (train - 1) / 16 + 1;
  if (occupied > length || line.lineId in SIDING_FULL_FALLBACK) length = occupied;
  local rail = AIRail.GetRailType(line.depot);
  local track = AIRail.GetBuildCost(rail, AIRail.BT_TRACK);
  local signal = AIRail.GetBuildCost(rail, AIRail.BT_SIGNAL);
  if (track <= 0 || signal < 0) return OpexSidingFlatQuote(line);
  // OpexSidingShapeLast espace les aiguilles de la longueur utile plus
  // quatre cases. La voie parallele va d'un bout a l'autre, bouts inclus.
  // Ajouter les deux aiguilles et un signal par sens.
  local span = length + 4;
  local parallel = span + 1;
  return (parallel + 2) * track + 2 * signal;
}

::OpexSidingFlatQuote <- OpexRailDensifySidingInfra;
::OpexRailDensifySidingInfra = OpexFirstSidingQuote;
