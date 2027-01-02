// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Reprendre le nettoyage complet des qu'une desserte attend sa reprise.
function OpexRefleetRoadLinesTickets(year)
{
  if (this._lines != null) {
    foreach (line in this._lines) {
      if (!("purpose" in line)) continue;
      local kind = line.purpose;
      if (kind == "airport_feeder_recovery")
        return this._refleetRoadLinesBeforeTickets(year);
    }
  }
  return this._roadNoteLines(year, ROAD_SAVED_STOPS_ACTIVE);
}

OpexAI._refleetRoadLinesBeforeTickets <- OpexAI._refleetRoadLines;
OpexAI._refleetRoadLines <- OpexRefleetRoadLinesTickets;
