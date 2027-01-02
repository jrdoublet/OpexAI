// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le jeu accepte la cargaison des que les fractions des maisons font une unite.
function OpexCentreFullUnitSite(ring, cargo, vehType, radius, roadType, used, legacyLimit)
{
  // Ne pas remplacer un site deja utilisable par un 8/8 qui pourrait
  // etre isole du reseau. Elargir seulement si la recherche echoue.
  local existing = OpexCentreSearchSite(ring, cargo, vehType, radius, roadType, used, legacyLimit);
  if (existing != null) return existing;
  return OpexCentreSearchSite(ring, cargo, vehType, radius, roadType, used, ROAD_ACCEPTANCE_FULL_UNIT - 1);
}

::OpexCentreSearchSite <- OpexCityFeederCentreSite;
::OpexCityFeederCentreSite = OpexCentreFullUnitSite;

// La couronne est locale a la paire. Exclure aussi un premier arret
// deja construit avant de noter les candidats au second emplacement.
function OpexCentreDistinctSecondRing(ring, first)
{
  ring.RemoveItem(first);
  return OpexCentreRankSecond(ring, first);
}

::OpexCentreRankSecond <- OpexCityFeederCentreSecondRing;
::OpexCityFeederCentreSecondRing = OpexCentreDistinctSecondRing;
