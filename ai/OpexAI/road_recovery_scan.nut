// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// En multimodal, OpexRoadNoteRefleet commence par deux nettoyages.
// Sans ticket, aucun des deux ne touche aux lignes. Au premier ticket,
// reprendre la methode entiere (ordre rail puis route, retraits inclus).
function OpexRefleetRoadLinesTickets(year)
{
  if (this._lines != null) {
    foreach (line in this._lines) {
      if (!("purpose" in line)) continue;
      local kind = line.purpose;
      if (kind == "airport_rail_feeder_recovery" || kind == "airport_feeder_recovery")
        return this._refleetRoadLinesBeforeTickets(year);
    }
  }
  return this._roadNoteLines(year, ROAD_SAVED_STOPS_ACTIVE);
}

OpexAI._refleetRoadLinesBeforeTickets <- OpexAI._refleetRoadLines;
OpexAI._refleetRoadLines <- OpexRefleetRoadLinesTickets;
