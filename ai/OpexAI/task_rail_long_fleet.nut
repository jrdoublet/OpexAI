// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* RAIL-LONG v2 (reglage retire le 18/11) : une transaction V284 de croissance v2 restauree
 * d'une ancienne sauvegarde reste reconnue pour etre annulee proprement. */

function OpexRailLongFleetPending(owner)
{
  return owner != null && owner._trainGrowthState != null
      && ("pending" in owner._trainGrowthState) && owner._trainGrowthState.pending != null
      && ("railLongV2" in owner._trainGrowthState.pending)
      && owner._trainGrowthState.pending.railLongV2;
}

