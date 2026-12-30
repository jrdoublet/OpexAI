// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// OpexEvaluateCandidatePair constructs a micro-catalogue containing only
// these two origins. With separation one they can share the same ordered
// subset. OpexOriginService and OpexOriginServed still apply their own
// mode and distance checks. Never cache station IDs or keep a subset across
// evaluations. Invalid origins must go through the full scan (distance -1).
function OpexOriginPairPass(s, u, a, b, lines)
{
  local c = s.context;
  local src = u.pax ? c.towns[a].tile : s.catalog.industries[c.sources[a]].tile;
  local dst = c.destinations[b].tile;
  // Only the passenger generator calls OpexOriginServed with includeRoad.
  local passenger = u.pax, map = AIMap;
  local nearby = [];
  foreach (line in lines) {
    if (("mode" in line) && line.mode != "rail" && (!passenger || line.mode != "road")) continue;
    local x = line.originA, y = line.originB;
    if (typeof x != "integer" || typeof y != "integer" || !map.IsValidTile(x) || !map.IsValidTile(y)) return null;
    if (x == src || y == src || x == dst || y == dst) nearby.append(line);
  }
  local buckets = {};
  buckets.rawset(src, nearby);
  buckets.rawset(dst, nearby);
  return { lines = lines, exact = true, buckets = buckets };
}

function OpexEvaluateCandidatePairNearby(s, u, a, b, lines, abandonedPairs, budget)
{
  if (u.mode != "rail" || !MODE_RAIL || lines == null || ORIGIN_SEPARATION != 1 || OPEX_ORIGIN_PASS != null)
    return OpexOriginBeforePair(s, u, a, b, lines, abandonedPairs, budget);
  // A partial line can lack an origin never visited by the short scan.
  // Discard only the optional index on failure, never an evaluator error.
  local pass = null;
  try {
    pass = OpexOriginPairPass(s, u, a, b, lines);
  } catch (missing) {
    return OpexOriginBeforePair(s, u, a, b, lines, abandonedPairs, budget);
  }
  local result = null;
  try {
    ::OPEX_ORIGIN_PASS = pass;
    result = OpexOriginBeforePair(s, u, a, b, lines, abandonedPairs, budget);
  } catch (error) {
    ::OPEX_ORIGIN_PASS = null;
    throw error;
  }
  ::OPEX_ORIGIN_PASS = null;
  return result;
}

// Same installation guard as OpexInstallOriginIndex in settings.nut.
if (OPMAGIC_FIX & 4194304) {
  ::OpexOriginBeforePair <- OpexEvaluateCandidatePair;
  ::OpexEvaluateCandidatePair = OpexEvaluateCandidatePairNearby;
}
