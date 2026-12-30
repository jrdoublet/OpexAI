// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// A Save between the depot exchange and its event still lists the dead ID.
// IdentityRepair adopts an unclaimed aircraft only on an unambiguous route.
// Pair each newly adopted postal in a completed renewal group with one dead
// slot, before persist counts missing aircraft as crashes.
function OpexIdentityRepairMailRenew(owner, lines)
{
  local missing = [];
  foreach (line in lines) {
    if (typeof line != "table" || !("mailPlanes" in line) || typeof line.mailPlanes != "array") continue;
    local ids = line.mailPlanes;
    foreach (v in ids) if (!AIVehicle.IsValidVehicle(v)) {
      missing.append({ line = line, saved = clone ids });
      break;
    }
  }
  OpexIdentityRepairBeforeMailRenew(owner, lines);
  foreach (entry in missing) {
    local old = {};
    foreach (v in entry.saved) old.rawset(v, true);
    local ids = entry.line.mailPlanes;
    local hole = 0;
    for (local i = ids.len() - 1; i >= 0; i--) {
      local v = ids[i];
      if (v in old) continue;
      local group = AIVehicle.GetGroupID(v);
      if (!AIGroup.IsValidGroup(group)) continue;
      local name = AIGroup.GetName(group);
      local prefix = "OpexRenew ";
      if (name == null || name.len() < prefix.len() || name.slice(0, prefix.len()) != prefix
          || OpexRenewPending(v)) continue;
      while (hole < i && AIVehicle.IsValidVehicle(ids[hole])) hole++;
      if (hole >= i) break;
      ids[hole] = v;
      ids.remove(i);
    }
  }
}

// A review can cross ticks after _processEvents. Until the next drain,
// an invalid ID in the order book may still be needed by the remapper.
// Leave the register intact for that drain and skip sales on this line.
function OpexRenewMailWaitingEvent(line)
{
  local book = OPEX_IDLE.book;
  if (book == null || !book.pending.len()) return false;
  foreach (v in line.mailPlanes)
    if (v in book.pending && !AIVehicle.IsValidVehicle(v)) return true;
  return false;
}

function OpexAirMailPurgeMailRenew(line)
{
  if (!OpexRenewMailWaitingEvent(line)) OpexAirMailPurgeBeforeMailRenew(line);
}

// Never issue a sale against a service order. On the day of replacement the
// age denominator in LeastProfitable is zero. A last-year result on a plane
// built this year is inherited (OpenTTD CopyVehicleConfigAndStatistics).
function OpexRenewMailProtected(v, now)
{
  if (!AIVehicle.IsValidVehicle(v)) return false;
  if (OpexRenewPending(v)) return true;
  local age = AIVehicle.GetAge(v);
  return age == 0 || (now - age >= AIDate.GetDate(AIDate.GetYear(now), 1, 1)
      && AIVehicle.GetProfitLastYear(v) != 0);
}

function OpexRenewMailSeller(line, now, select)
{
  if (OpexRenewMailWaitingEvent(line)) return null;
  local worst = select(line, now);
  if (worst == null || !OpexRenewMailProtected(worst.vehicle, now)) return worst;
  local eligible = [];
  foreach (v in line.mailPlanes) if (!OpexRenewMailProtected(v, now)) eligible.append(v);
  return select({ mailPlanes = eligible }, now);
}

function OpexAirMailWorstLoserMailRenew(line, now)
{
  return OpexRenewMailSeller(line, now, OpexAirMailWorstLoserBeforeMailRenew);
}

function OpexAirMailLeastProfitableMailRenew(line, now)
{
  return OpexRenewMailSeller(line, now, OpexAirMailLeastProfitablePreMailRenew);
}

// An upgrade may also be chosen after the mail order, while the aircraft
// is still flying to its hangar. Wait as for passenger orders.
function OpexAirUpgradeWorkMailRenew(owner)
{
  local line = owner._findLineById(AIR_UPGRADE.work.lineId);
  if (line != null && ("mailPlanes" in line) && line.mailPlanes != null) {
    foreach (v in line.mailPlanes)
      if (AIVehicle.IsValidVehicle(v) && OpexRenewPending(v)) return;
  }
  OpexAirUpgradeWorkBeforeMailRenew(owner);
}

if (!("OpexIdentityRepairBeforeMailRenew" in this)) {
  if ("OpexAirUpgradeWork" in this) {
    ::OpexAirUpgradeWorkBeforeMailRenew <- OpexAirUpgradeWork;
    ::OpexAirUpgradeWork = OpexAirUpgradeWorkMailRenew;
  }
  ::OpexIdentityRepairBeforeMailRenew <- OpexIdentityRepair;
  ::OpexIdentityRepair = OpexIdentityRepairMailRenew;
  ::OpexAirMailPurgeBeforeMailRenew <- OpexAirMailPurge;
  ::OpexAirMailPurge = OpexAirMailPurgeMailRenew;
  ::OpexAirMailWorstLoserBeforeMailRenew <- OpexAirMailWorstLoser;
  ::OpexAirMailWorstLoser = OpexAirMailWorstLoserMailRenew;
  ::OpexAirMailLeastProfitablePreMailRenew <- OpexAirMailLeastProfitable;
  ::OpexAirMailLeastProfitable = OpexAirMailLeastProfitableMailRenew;
}
