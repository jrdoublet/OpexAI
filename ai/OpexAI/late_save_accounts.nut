// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep the same clone sequence as bit 2: cloning can reorder hash keys.
// Plain lines need no separate unrounded witness. Only road copies can
// be shared across months: airCrash and railGrowSample edit other modes.
function OpexAccountsSaveEntry(line)
{
  local skip = OPEX_SAVE_LINE_SKIP, accepted = OPEX_SAVE_TYPES;
  local integer = "integer";
  local exact = 1 << 24;
  local negative = -exact;
  foreach (key, v in line) {
    local kind = typeof v;
    if (key in skip || (kind == integer ? v > exact || v < negative : !(kind in accepted)))
      return OpexLateSaveEntry(line);
  }
  return { plain = clone line };
}

function OpexAccountsSaveBuild(owner, reuse, loadedLines = null, pending = null)
{
  if (reuse != null || loadedLines != null || pending != null)
    return OpexLateSaveBuild(owner, reuse, loadedLines, pending);

  local lines = owner._lines;
  // Without bit 2 the reference clones live keys in their current order.
  // Keep that monthly writer, adding only the order used by structural edits.
  if (!(LATE_GAME_LEAN & 2)) {
    local fresh = OpexLateSaveBase(owner, null);
    fresh.order <- lines.slice(0);
    return fresh;
  }
  local previous = owner._saveProjection;
  if (previous == null) previous = owner._saveProjectionPrev;
  local skipCount = OPEX_SAVE_LINE_SKIP.len();
  local old = previous != null && ("witness" in previous) && previous.skipCount == skipCount
      ? previous.witness : {};
  local witness = {}, index = {}, list = lines.slice(0);
  local cache = { lines = lines, order = lines.slice(0), list = list, index = index,
    dirty = [], removing = null, first = lines[0], last = lines.top(), bumping = false,
    rev = ("_layerRevisions" in owner && owner._layerRevisions != null)
        ? owner._layerRevisions.lines : -1, witness = witness, skipCount = skipCount };
  local tableType = "table", plain = "plain", integer = "integer";
  local accepted = OPEX_SAVE_TYPES;
  local exact = 1 << 24;
  local negative = -exact;
  foreach (i, line in lines) {
    if (typeof line != tableType) continue;
    index[line] <- i;
    local entry = null;
    if (line in old) {
      entry = old[line];
      if (plain in entry) {
        local before = entry.plain;
        if (line.len() != before.len()) entry = null;
        else {
          // A delete plus insert can preserve len(). Missing keys fall
          // back to a complete projection, as do new numeric exceptions.
          try {
            foreach (key, v in before) if (line[key] != v) {
              local value = line[key];
              local kind = typeof value;
              if (OPEX_LATE_SAVE_DURATION || (kind == integer ? value > exact || value < negative : !(kind in accepted))) {
                entry = null;
                break;
              }
              if (entry.plain == before) entry = { plain = clone before };
              entry.plain[key] = value;
            }
          } catch (missing) { entry = null; }
        }
        if (entry == null) entry = OpexAccountsSaveEntry(line);
      } else entry = OpexLateSaveUpdate(line, entry);
    } else entry = OpexAccountsSaveEntry(line);

    local copy;
    if (entry == null) copy = OpexSaveProjectLine(line);
    else {
      witness[line] <- entry;
      if ("roadCopy" in entry) copy = entry.roadCopy;
      else if (plain in entry) {
        copy = clone entry.plain;
        if (("mode" in line) && line.mode == "road") entry.roadCopy <- copy;
      } else copy = clone entry.projected;
    }
    cache[line] <- copy;
    list[i] = copy;
  }
  return cache;
}

::OpexSaveProjectionBuild = OpexAccountsSaveBuild;
