// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Corridor exclusivity check shared with rail_densify (retained after PUB-25 lot 3). */

/* A different line may reuse a physical section without sharing stations.
 * Changing its PBS signals while our first locomotive is parked would be
 * destructive. Reject the entire upgrade BEFORE laying the first rail. */
function OpexSidingCorridorExclusive(owner,line,route)
{
  local used={},reach=null,reachDone=false;
  foreach(t in route) used.rawset(t,true);
  foreach(other in owner._lines) {
    if(other==line || !("mode" in other) || other.mode!="rail") continue;
    if(("depot" in other) && ("depot" in line) && other.depot==line.depot) return false;
    /* One corridor-side flood per decision, recomputed at every call: no
     * state survives a build, removal, ownership change or Save/Load. */
    if(!reachDone) {reach=OpexSidingCorridorReach(used);reachDone=true;}
    /* A foreign-service train on the corridor, or on a branch really
     * connected to it, vetoes even when that service's nominal route traces
     * as disjoint (the trace fallback below cannot see a stranded train). */
    if(("vehicles" in other) && other.vehicles!=null)
      foreach(v in other.vehicles) {
        if(!AIVehicle.IsValidVehicle(v)) continue;
        local at=AIVehicle.GetLocation(v);
        if(at in used || (reach!=null && at in reach)) return false;
      }
    /* The reach proof subsumes the trace: a traced route starts on the
     * service's station tile and follows the same symmetric triples, so a
     * shared tile would put that station tile in `reach`. Tracing 45 services
     * cost 587 655 opcodes natively; trace only when the proof is unavailable
     * (unsupported layout, flood refused) or negative. */
    if(OpexSidingNetworkDisjoint(other,used,reach)) continue;
    /* A primary-route fallback cannot certify a DOUBLE service's second
     * lane. Any unknown or connected secondary witness remains a veto. */
    if(("doubleTrack" in other) && other.doubleTrack!=0) return false;
    local otherRoute=OpexRailGrowTraceTrack(other);
    /* A branched line can share track in the MIDDLE even when its stations
     * and current vehicles are elsewhere. Untraceable != disjoint. */
    if(otherRoute==null) return false;
    foreach(t in otherRoute) if(t in used) return false;
  }
  return true;
}
