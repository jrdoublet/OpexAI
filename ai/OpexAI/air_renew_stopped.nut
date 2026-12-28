// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Bit 128 of air_review_fix: the grouped renewal leaves stopped planes alone.
 * A plane stopped outside a hangar (VS_STOPPED) accepts a service order and
 * never reaches the hangar. Only the start/stop command leaves a plane there,
 * so a player or a game script, never this AI, and only they start it again.
 * The book reserved its renewal price again every month for as long as it
 * stayed stopped, and the visit could order it. Release it as the book
 * releases a crashed plane: back to its source group, nothing reserved, no
 * order this month. Lines are read in their order, as the visit reads them.
 * Loaded once by OpexLoadSettings, only over the grouped renewal. */

function OpexRenewBookRunning(owner)
{
  local book = OPEX_RENEW_RUNNING.book(owner);
  if (owner._lines == null) return book;
  local api = AIVehicle;
  local stopped = api.VS_STOPPED;
  local pending = book.pending;
  local released = book.released;
  foreach (line in owner._lines) {
    if (line == null || (("mode" in line) && line.mode != "air")) continue;
    if (!("vehicles" in line) || line.vehicles == null) continue;
    foreach (v in line.vehicles) {
      if (api.GetState(v) != stopped) continue;
      released.rawset(v, true);
      // A failed move keeps the plane under the rule: its price stays reserved.
      if (!(v in pending) || !AIGroup.MoveVehicle(OpexRenewSource(api.GetGroupID(v)), v)) continue;
      book.reserved -= pending[v];
      delete pending[v];
    }
  }
  return book;
}

if (!("OPEX_RENEW_RUNNING" in this) && ("OpexRenewBook" in this) && OPEX_IDLE.scan == OpexRenewBook) {
  ::OPEX_RENEW_RUNNING <- { book = OPEX_IDLE.scan };
  OPEX_IDLE.scan = OpexRenewBookRunning;
}
