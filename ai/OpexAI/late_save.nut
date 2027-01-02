// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Bit 2. Compare the live fields even if a writer omitted Drop (service
// observations, annual reports). Nested data stays shared as in persist.nut.
// Keep the witness private: airCrash and railGrowSample also edit published
// copies in place. Never attach metadata to a line or to the saved list.
OPEX_LATE_SAVE_DURATION <- "OpexProjectBeforeDuration" in this;

function OpexLateSaveUpdate(line, entry)
{
  local before = entry.raw;
  if (line.len() != before.len()) return OpexLateSaveEntry(line);
  // VM equality promotes an integer to float, losing bits above 2^24.
  // Read these exceptions separately, including integer-valued floats.
  foreach (key in entry.numeric)
    if (!(key in line) || typeof line[key] != typeof before[key])
      return OpexLateSaveEntry(line);
  local next = entry;
  // A deleted field and a new one can cancel in len(). Only index plain
  // tables here. A missing key throws; a built-in method is not serializable.
  try {
    foreach (key, value in before)
      if (line[key] != value) {
        next = OpexLateSaveChange(entry, next, key, line[key]);
        if (next == null) break;
      }
  } catch (missing) { next = null; }
  return next == null ? OpexLateSaveEntry(line) : next;
}

function OpexLateSaveChange(entry, next, key, v)
{
  local kind = typeof v;
  local exact = 1 << 24;
  // Let the original writer handle floats and the duration extension.
  if (!(kind in OPEX_SAVE_TYPES) || (kind == "integer" && (v > exact || v < -exact))
      || OPEX_LATE_SAVE_DURATION) return null;
  if (next == entry)
    next = { raw = clone entry.raw, projected = clone entry.projected, numeric = entry.numeric };
  next.raw[key] = v;
  if (!(key in OPEX_SAVE_LINE_SKIP)) next.projected[key] = v;
  return next;
}

function OpexLateSaveEntry(line)
{
  local numeric = [];
  local exact = 1 << 24; // float32 significand
  foreach (k, v in line) {
    local t = typeof v;
    if (t == "integer") {
      if (v > exact || v < -exact) numeric.append(k);
    } else if (t == "float") numeric.append(k);
    else if (!(t in OPEX_SAVE_TYPES)) return null;
  }
  return { raw = clone line, numeric = numeric, projected = OpexSaveProjectLine(line) };
}

// Only the writers of _lines establish these edit protocols: append at
// the tail, prepare before remove, Drop on both sides of replacement.
// order holds identities, never projected values. A second prepared removal
// already shortened list but not order: rebuild that batch as a whole.
function OpexLateSaveEdit(owner, cache, pending)
{
  local lines = owner._lines;
  if (cache != owner._saveProjection || !("order" in cache) || cache.lines != lines) return false;
  local n = cache.list.len();
  if (cache.order.len() != n || cache.index.len() != n) return false;
  local rev = ("_layerRevisions" in owner && owner._layerRevisions != null)
      ? owner._layerRevisions.lines : -1;
  if (rev != cache.rev) return false;

  if (cache.removing != null) {
    local at = cache.removing;
    if (lines.len() != n - 1 || cache.dirty.len() != 0) return false;
    local removed = cache.order[at];
    if (pending != null && pending != removed) return false;
    // Save removes the extra slot itself only while list is longer.
    cache.list.remove(at);
    local order = cache.order;
    order.remove(at);
    delete cache.index[removed];
    if (removed in cache) delete cache[removed];
    for (local i = at; i < lines.len(); i++) cache.index[order[i]] = i;
  } else if (lines.len() == n + 1) {
    local added = lines.top();
    if (typeof added != "table" || (added in cache.index)
        || lines[n - 1] != cache.last || lines[0] != cache.first
        || (pending != null && pending != added)) return false;
    // A previous Drop may have been refilled directly by a road writer.
    if (cache.dirty.len() != 0) {
      local prior = cache.dirty.top();
      if (!(prior in cache)) cache[prior] <- OpexSaveProjectLine(prior);
      cache.list[cache.index[prior]] = cache[prior];
      cache.dirty.clear();
    }
    local published = (added in cache) ? cache[added] : OpexSaveProjectLine(added);
    cache.order.append(added);
    cache.index[added] <- n;
    // While the tail marker changes, keep Save on its ordered path.
    // Neither side of append is longer than lines, so no slot is removed.
    // Publish a serializable value before dirty can address the new slot.
    cache.removing = n;
    cache.list.append(published);
    if (pending != null) {
      cache.dirty.append(added);
      cache.list[n] = null;
    } else cache[added] <- published;
  } else {
    if (pending == null || lines.len() != n || cache.dirty.len() != 1
        || (pending in cache.index)) return false;
    local old = cache.dirty[0];
    local at = cache.index[old];
    if (lines[at] != pending) return false;
    // Save resolves dirty against the live array. Install the new key
    // before switching the reader, and retire the old key afterwards.
    cache.index[pending] <- at;
    cache.dirty[0] = pending;
    delete cache.index[old];
    if (old in cache) delete cache[old];
    cache.order[at] = pending;
    cache.list[at] = null;
  }
  cache.first = lines[0];
  cache.last = lines.top();
  cache.removing = null;
  return true;
}

function OpexLateSaveBuild(owner, reuse, loadedLines = null, pending = null)
{
  if (reuse != null || loadedLines != null || pending != null) {
    if (loadedLines == null && reuse != null && OpexLateSaveEdit(owner, reuse, pending))
      return reuse;
    local rebuilt = OpexLateSaveBase(owner, reuse, loadedLines, pending);
    if (loadedLines == null) rebuilt.order <- owner._lines.slice(0);
    // A structural edit during the month rebuilds the order, not the
    // monthly snapshot. Carry its private comparisons to the next month.
    // They never supply published data without checking every live key.
    if (loadedLines == null && reuse != null && ("witness" in reuse)) {
      rebuilt.witness <- reuse.witness;
      rebuilt.skipCount <- reuse.skipCount;
    }
    return rebuilt;
  }
  local lines = owner._lines;
  local previous = owner._saveProjection;
  if (previous == null) previous = owner._saveProjectionPrev;
  local skipCount = OPEX_SAVE_LINE_SKIP.len(); // settings only adds exclusions
  local old = previous != null && ("witness" in previous) && previous.skipCount == skipCount
      ? previous.witness : {};
  local cache = { lines = lines, order = lines.slice(0), list = [], index = {}, dirty = [], removing = null,
    first = lines[0], last = lines.top(), bumping = false,
    rev = ("_layerRevisions" in owner && owner._layerRevisions != null)
        ? owner._layerRevisions.lines : -1, witness = {}, skipCount = skipCount };
  foreach (i, line in lines) {
    local copy = line;
    if (typeof line == "table") {
      cache.index[line] <- i;
      local entry = (line in old) ? OpexLateSaveUpdate(line, old[line]) : OpexLateSaveEntry(line);
      if (entry == null) copy = OpexSaveProjectLine(line);
      else {
        cache.witness[line] <- entry;
        copy = clone entry.projected;
      }
      cache[line] <- copy;
    }
    cache.list.append(copy);
  }
  return cache;
}

::OpexLateSaveBase <- OpexSaveProjectionBuild;
::OpexSaveProjectionBuild = OpexLateSaveBuild;
