// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Keep the opening loss as a warning for growth. At the next loss,
// count it toward retirement only if service began by January 1.
// The report for year covers year - 1. Its predecessor covers year - 2.
function OpexAirFullYearHealth(line, year, anchor, profit)
{
  if (profit < 0 && ("deadStreak" in line) && line.deadStreak == 1
      && ("buildDate" in line) && line.buildDate > 0
      && line.buildDate > AIDate.GetDate(year - 2, 1, 1)
      && line.buildDate < AIDate.GetDate(year - 1, 1, 1)
      && ("airCrash" in line) && line.airCrash.profit <= 0
      && !(("scrapping" in line) && line.scrapping)) {
    // Keep the streak if earnings are missing or a crash forecast is positive.
    // A small loss can round to zero when divided among the aircraft.
    line.deadStreak = 0;
  }
  OpexAirHealthBeforeFullYear(line, year, anchor, profit);
}

::OpexAirHealthBeforeFullYear <- OpexUpdateAirLineHealth;
::OpexUpdateAirLineHealth = OpexAirFullYearHealth;
