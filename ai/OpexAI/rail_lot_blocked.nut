// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// The proximity filter only asks whether either end blocks. An exact rail pickup of the
// same cargo at A gives distance zero, cannot be released by
// OpexOriginCargoExempt and survives the subsequent station minimum.
// Never suppress a quote: that line may disappear before the next month.
function OpexLotBlockedSources(lines)
{
  local sources = {};
  foreach (line in lines) {
    if (("mode" in line && line.mode != "rail") || !("kind" in line)
        || line.kind != "freight" || !("cargo" in line)) continue;
    sources.rawset(line.originA + "|" + line.cargo, true);
  }
  return sources;
}

// The spatial shortcut calls _tooClose with a private subset of lines.
// Keep that path intact and preserve exact distances outside the proximity filter.
function OpexTooCloseBlocked(c)
{
  if (::LOT_BLOCKED_OWNER == this && !REUSE_HUB_REGEN_NO_PAX && "originCargoKeep" in c
      && "kind" in c && c.kind == "freight" && !("joinLineId" in c)
      && !OpexIsLongGoodsCandidate(c) && ORIGIN_SEPARATION > 0) {
    if (::LOT_BLOCKED_SOURCES == null) ::LOT_BLOCKED_SOURCES = OpexLotBlockedSources(this._lines);
    if ((c.src + "|" + c.cargo) in ::LOT_BLOCKED_SOURCES) {
      if (DECISION_LOG) OpexDecide("V217_RAIL_BLOCKED", "src=" + c.src + " dst=" + c.dst + " cargo=" + c.cargo);
      return { hard = -1, blocking = 0 };
    }
  }
  if ("_tooCloseBeforeBlocked" in this) return this._tooCloseBeforeBlocked(c);
  // The grid has no controller methods and never runs with the hub.
  local view = { _lines = this._lines, check = OpexAI._tooCloseBeforeBlocked };
  return view.check(c);
}

// One synchronous pool scan. No cache crosses a task, a reload or even
// a second refill call in the same month. No index on an early return.
function OpexRefillRailFromAirHubsBlocked()
{
  ::LOT_BLOCKED_OWNER = this;
  try {
    this._refillRailFromAirHubsBeforeBlocked();
  } catch (error) {
    ::LOT_BLOCKED_OWNER = null;
    ::LOT_BLOCKED_SOURCES = null;
    throw error;
  }
  ::LOT_BLOCKED_OWNER = null;
  ::LOT_BLOCKED_SOURCES = null;
}

function OpexLoadRailListFirstBlocked()
{
  OpexLoadRailListFirstBeforeBlocked();
  OpexAI._tooCloseBeforeBlocked <- OpexAI._tooClose;
  OpexAI._tooClose <- OpexTooCloseBlocked;
  OpexAI._refillRailFromAirHubsBeforeBlocked <- OpexAI._refillRailFromAirHubs;
  OpexAI._refillRailFromAirHubs <- OpexRefillRailFromAirHubsBlocked;
}

::LOT_BLOCKED_OWNER <- null;
::LOT_BLOCKED_SOURCES <- null;
::OpexLoadRailListFirstBeforeBlocked <- OpexLoadRailListFirst;
::OpexLoadRailListFirst = OpexLoadRailListFirstBlocked;
