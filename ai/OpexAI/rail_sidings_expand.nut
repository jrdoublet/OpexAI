// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* GetIndustryID(tile) only recognises certain tiles of a multi-tile mine.
 * Existing rail lines persist AIIndustry.GetLocation(), which can be a
 * different footprint tile: the site123 native SAV exhibited exactly this
 * mismatch (line.originA=22021, direct ID invalid, active coal production).
 * Recover solely by an EXACT unique saved industry location, live positive
 * production of the correct cargo, and the owned source station nearby.
 * Never use a nearest-neighbour industry or a cargo-stock guess. */
function OpexSidingOriginIndustry(line)
{
  if(!("originA" in line) || !AIMap.IsValidTile(line.originA)
      || !("stationA" in line) || !AIMap.IsValidTile(line.stationA)
      || !("cargo" in line)) return -1;
  local direct=AIIndustry.GetIndustryID(line.originA);
  if(AIIndustry.IsValidIndustry(direct)) return direct;
  /* 12 tiles: historical proximity bound, not derived from rail catchment
   * or industry size (review 2026-12-07, step 27 P3-4). */
  if(AIMap.DistanceManhattan(line.originA,line.stationA)>12
      || !AIStation.IsValidStation(AIStation.GetStationID(line.stationA))
      || !AICompany.IsMine(AITile.GetOwner(line.stationA))) return -1;
  local candidate=-1,matches=0,examined=0;
  foreach(id,_ in AIIndustryList()) {
    examined++;
    /* Historical scan cap 1024, not the current industry count; no measured
     * derivation cited in review 2026-12-07, step 27 P3-4. */
    if(examined>1024) return -1;
    if(!AIIndustry.IsValidIndustry(id)
        || AIIndustry.GetLocation(id)!=line.originA
        || AIIndustry.GetLastMonthProduction(id,line.cargo)<=0) continue;
    candidate=id;matches++;
    if(matches>1) return -1;
  }
  if(matches!=1) return -1;
  if(DECISION_LOG) OpexDiagLog("RS_SOURCE_RECOVER line="+line.lineId
      +" origin="+line.originA+" industry="+candidate
      +" examined="+examined+" matching="+matches);
  return candidate;
}
