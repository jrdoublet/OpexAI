// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// rail_list_first 4. The cursor and clock belong to the transient asynchronous
// job. Load discards both along with its suspended generator.
LIST_DUE_REST <- "OpexRailListStepBase" in this;

function OpexListDueIndex(owner, s)
{
  if (!("listUnits" in s)) return -1;
  if ((RAIL_PAX_BIG_MAP & 8) && RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.spare.len()) return -1;
  local units = s.listUnits;
  for (local i = s.listIndex; i < units.len(); i++) {
    if (!("tier" in units[i]) || ("lotReplay" in units[i])) continue;
    OpexEnsureSelection(owner);
    if (owner._projects != null && owner._projects.best != null) {
      local available = OpexAvailableCapital();
      foreach (p in owner._projects.best)
        if (p != null && p.mode == "rail" && p.kind == "pax"
            && OpexProjectFinanceCapital(p) <= available) return -1;
    }
    return i;
  }
  return -1;
}

// Only the scanner gets extra time. Hand-off, publication, validation,
// pool hold and air admission still run through the ordinary slice.
function OpexListDueRead(s, child)
{
  resume child;
  while (child.getstatus() != "dead" && AIController.GetTick() < s.listUntil) {
    ::ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
    resume child;
  }
}

function OpexRailListRestDue(owner, snapshot)
{
  if (!OpexRailListRestBeforeDue(owner, snapshot)) return false;
  local s = owner._asyncGenerationJob;
  return s == null || snapshot != s.snapshot || OpexListDueIndex(owner, s) < 0;
}

function OpexAsyncRegenStepDue(owner)
{
  local s = owner._asyncGenerationJob;
  if (s == null || !("listUnits" in s)) return OpexAsyncRegenStepBeforeDue(owner);
  s.listUntil = 0;
  if (owner._portfolioInvalidated || owner._regenerateAfterLoad || OpexListDueIndex(owner, s) < 0) {
    s.listMark <- null;
    return OpexAsyncRegenStepBeforeDue(owner);
  }
  local tick = AIController.GetTick();
  // Pay back the previous slice's overrun before admitting another.
  local share = ("listMark" in s) && s.listMark != null ? tick - s.listMark : 0;
  if (share < 0) return false;
  s.listUntil = tick + share;
  local ran = OpexAsyncRegenStepBeforeDue(owner);
  // Never bank a succession of refusals (air, worker or pool hold).
  if (!ran) {
    s.listMark <- tick;
    s.listUntil = 0;
    return false;
  }
  if (!("listUnits" in s) || !s.listUntil) return ran;
  local end = AIController.GetTick();
  s.listMark <- end + (end > s.listUntil ? end - s.listUntil : 0);
  s.listUntil = 0;
  return ran;
}

require("rail_list_due_generated.nut");
::OpexAsyncGenerateRail = OpexAsyncGenerateRailDue;
::OpexRailBandsLogged = OpexRailBandsLoggedDue;
if (LIST_DUE_REST) {
  ::OpexRailListRestBeforeDue <- OpexRailListRest;
  ::OpexRailListRest = OpexRailListRestDue;
}
::OpexAsyncRegenStepBeforeDue <- OpexAsyncRegenStep;
::OpexAsyncRegenStep = OpexAsyncRegenStepDue;
