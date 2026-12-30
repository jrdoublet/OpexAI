// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Une seule reserve. La selection est rafraichie avant le premier acces.
// Un doute (tuile occupee ou ligne mal formee) laisse le parcours complet.
function OpexFeederOriginsAbsent(lines, a, b)
{
  if (typeof a != "integer" || typeof b != "integer"
      || !AIMap.IsValidTile(a) || !AIMap.IsValidTile(b)) return false;
  if (this.origins == null) {
    local tiles = {};
    foreach (line in lines) {
      if (!("originA" in line) || !("originB" in line)
          || typeof line.originA != "integer" || typeof line.originB != "integer"
          || !AIMap.IsValidTile(line.originA) || !AIMap.IsValidTile(line.originB)) {
        this.origins = false;
        return false;
      }
      tiles.rawset(line.originA, true);
      tiles.rawset(line.originB, true);
    }
    this.origins = tiles;
  }
  return this.origins != false && !(a in this.origins) && !(b in this.origins);
}

// A distance strictement inferieure a une case, ni doublon, ni origine
// desservie, ni arbitrage avec une ville AIR. Les bus testent aussi la ville.
function OpexFeederCheckSurface(p, lines, abandoned)
{
  if (ORIGIN_SEPARATION == 1 && !PROBE_ROAD_ORIGIN_RELAX
      && (p.mode == "rail" || p.kind == "freight")
      && this.absent(lines, p.src, p.dst)) lines = [];
  return ::OpexCandidateStillValid(p, lines, abandoned);
}

// Seulement les ouvertures ordinaires. Le memo mensuel des aeroports
// reste lu dans le meme ordre, y compris si la VM a suspendu.
function OpexFeederCheckAir(a, b, lines)
{
  return ::OpexAirUnservedPair(a, b, this.absent(lines, a.tile, b.tile) ? [] : lines);
}

function OpexCityFeederPriorityCapitalByOrigin(owner, score)
{
  local env = {origins=null, absent=OpexFeederOriginsAbsent,
      OpexCandidateStillValid=OpexFeederCheckSurface, OpexAirUnservedPair=OpexFeederCheckAir};
  env.OpexAirBatchPlanStillLive <- OpexAirBatchPlanStillLive.bindenv(env);
  env.OpexCityFeederRankAhead <- OpexCityFeederRankAhead.bindenv(env);
  if (SCALE_FIX & 4)
    env.OpexCityFeederRankAheadBeforeScaled <- OpexCityFeederRankAheadBeforeScaled.bindenv(env);
  local need = OpexCityFeederPriorityCapitalPreByOrigin.bindenv(env)(owner, score);
  return need;
}

::OpexCityFeederPriorityCapitalPreByOrigin <- OpexCityFeederPriorityCapitalImpl;
::OpexCityFeederPriorityCapitalImpl = OpexCityFeederPriorityCapitalByOrigin;
