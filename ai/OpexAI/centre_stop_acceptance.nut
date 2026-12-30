// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le jeu accepte la cargaison des que les fractions des maisons font une unite.
function OpexCentreFullUnitSite(ring, cargo, vehType, radius, roadType, used, legacyLimit)
{
  return OpexCentreSearchSite(ring, cargo, vehType, radius, roadType, used, ROAD_ACCEPTANCE_FULL_UNIT - 1);
}

::OpexCentreSearchSite <- OpexCityFeederCentreSite;
::OpexCityFeederCentreSite = OpexCentreFullUnitSite;
