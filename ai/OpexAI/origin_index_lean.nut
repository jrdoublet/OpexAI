// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Line origins and mode are fixed when a line is created. The live
// list can grow, shrink, reorder or replace a recovery ticket between
// slices. Reuse an ordered prefix only after checking every reference.
// Never store a station id: the service predicate still queries both ends.
function OpexOriginPairPassIndexed(s, u, a, b, lines)
{
  local c = s.context;
  local saved = ("originIndex" in c) ? c.originIndex : null;
  local n = lines.len();
  if (saved != null && saved.lines == lines && saved.refs.len() <= n && saved.pax == u.pax) {
    foreach (i, ref in saved.refs) {
      if (lines[i] != ref) { saved = null; break; }
    }
  } else saved = null;
  if (saved == null) {
    saved = { refs = [], lines = lines, pax = u.pax, exact = true, buckets = {} };
    c.originIndex <- saved;
  }
  local buckets = saved.buckets;
  local map = AIMap;
  for (local i = saved.refs.len(); i < n; i++) {
    local line = lines[i];
    if (!("mode" in line) || line.mode == "rail" || (u.pax && line.mode == "road")) {
      local x = line.originA, y = line.originB;
      if (typeof x != "integer" || typeof y != "integer" || !map.IsValidTile(x) || !map.IsValidTile(y)) return null;
      if (!(x in buckets)) buckets[x] <- [line];
      else buckets[x].append(line);
      if (y != x) {
        if (!(y in buckets)) buckets[y] <- [line];
        else buckets[y].append(line);
      }
    }
    saved.refs.append(line);
  }
  return saved;
}
::OpexOriginPairPass = OpexOriginPairPassIndexed;
