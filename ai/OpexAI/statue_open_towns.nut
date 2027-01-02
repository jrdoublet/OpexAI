// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
//
// selection_reuse_lean, bit 16. The monthly statue review, with the same answers. It read the fleet of every line at
// every station, then dropped the towns that have our statue. Here the town of each station is looked at first : late in
// a game most lines only stop in towns that have one, and nothing else is read for them.

/* Is the station on this tile in a town without our statue ? */
function OpexStatueOpenStation(tile)
{
  local station = AIStation.GetStationID(tile);
  if (!AIStation.IsValidStation(station)) return false;
  local town = AIStation.GetNearestTown(station);
  return AITown.IsValidTown(town) && !AITown.HasStatue(town);
}

/* Same tables as OpexStatueGather, filled in the same order, without the towns the review skips. */
function OpexStatueGatherOpen(lines)
{
  // The journal counts the towns that have a statue.
  if (DECISION_LOG) return OpexStatueGatherBeforeOpen(lines);
  local towns = {}, open = {}, count = 0;
  if (lines != null) foreach (line in lines) {
    if (line == null) continue;
    count++;
    local freight = ("kind" in line) && line.kind == "freight";
    local a = line.stationA, b = freight ? a : line.stationB;
    if (!(a in open)) open[a] <- OpexStatueOpenStation(a);
    if (!(b in open)) open[b] <- OpexStatueOpenStation(b);
    if (!open[a] && !open[b]) continue;
    local cargos = [line.cargo];
    if (("cargo2" in line) && line.cargo2 >= 0 && line.cargo2 != line.cargo) cargos.append(line.cargo2);
    local ends = freight ? ["A"] : ["A", "B"];
    foreach (cargo in cargos) {
      if (!AICargo.IsValidCargo(cargo)) continue;
      foreach (end in ends) {
        if (!open[end == "A" ? a : b]) continue;
        local station = OpexLineStationId(line, end);
        if (station < 0 || !AIStation.HasCargoRating(station, cargo)) continue;
        local town = AIStation.GetNearestTown(station);
        if (!(town in towns)) towns[town] <- {};
        local loads = towns[town];
        if (!(cargo in loads)) loads[cargo] <- {};
        local stops = loads[cargo];
        if (!(station in stops)) stops[station] <- [];
        stops[station].append(line);
      }
    }
  }
  return { towns = towns, lines = count };
}

::OpexStatueGatherBeforeOpen <- OpexStatueGather;
::OpexStatueGather = OpexStatueGatherOpen;
