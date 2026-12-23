// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Bit 64 of air_renew_idle: the month of running costs kept by the purse reads the
 * whole fleet once per visit. OpexRenewReserve reads it again on every new tick, and
 * every batch served issues commands that end the tick: a burst over L lines with F
 * planes walked L * F planes (about 31 opcodes each), the only square of the visit.
 * Our own orders change no running cost before the depot; only an exchange completed
 * during the visit does, by the difference of two models over a month.
 * Loaded once, after air_renew_batch.nut, only when the bit is set. */

function OpexRenewReserveOnce(cache, engine)
{
  if (cache.reads > 0) cache.tick = AIController.GetTick();
  return OpexRenewReserveEach(cache, engine);
}

if (!("OpexRenewReserveEach" in this)) {
  ::OpexRenewReserveEach <- OpexRenewReserve;
  ::OpexRenewReserve = OpexRenewReserveOnce;
}
