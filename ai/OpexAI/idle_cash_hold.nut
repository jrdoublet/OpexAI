// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Bit 1024 of air_renew_idle: the purse lasts until a reading replaces it.
 *
 * idle_cash.nut opens a purse only from a reading taken in the month that has just ended,
 * and a reading is the end of a completed project pass or a payer's spend. On large maps
 * the task queue can close less than one project pass a month: the purse of every payer
 * is then unknown in many months, while the balance is still the last purse or more.
 *
 * With this bit a month that ends without a reading leaves the purse as it is:
 * - only a reading fills it. OpexIdleSpent still debits it, nothing credits it, and the
 *   first read of each month reserves the exchanges still pending once more;
 * - a reading is still taken at the end of a completed pass or after a spend, and still
 *   opens a purse only once its month has ended, however long ago;
 * - nothing is saved: after a load the purse is unknown until such a month has ended.
 * The live balance, the engaged capital and OpexIdleAwaited bound it as before.
 *
 * A pass stopped for cash is unchanged: OPEX_AIR_RENEW_CASH_STOP still guards one visit,
 * which clears it and buys nothing. A later visit may then buy from the purse kept, within
 * the live balance, the engaged capital and OpexIdleAwaited.
 * No constant. Loaded once, after idle_cash.nut, only when the bit is set. */

// settings.nut guards the alias before the require.
::OpexIdleMonthDated <- OpexIdleMonth;
function OpexIdleMonth()
{
  local date = AIDate.GetCurrentDate();
  local month = AIDate.GetYear(date) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(date);
  if (OPEX_IDLE.month != month) {
    if (OPEX_IDLE.low != null) OPEX_IDLE.purse = OPEX_IDLE.low;
    OPEX_IDLE.month = month;
    OPEX_IDLE.book = null;
    OPEX_IDLE.low = null;
  }
}
