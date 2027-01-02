// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Defer substitutions until the lean selection and fleet modules are bound.
// Preserve the loader chain, including the optional rail lot wrappers.
function OpexJeuAirRouteInstall()
{
  OpexJeuAirRouteBase();
  if (ESTIM_JEU & 32) require("estim_jeu_route.nut");
  if (ESTIM_JEU & 64) require("estim_jeu_avion.nut");
  if (ESTIM_JEU & 128) require("estim_jeu_depart.nut");
}

::OpexJeuAirRouteBase <- OpexLoadRailListFirst;
::OpexLoadRailListFirst = OpexJeuAirRouteInstall;
