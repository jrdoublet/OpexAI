// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Une seule file par gare et par marchandise. Sans duree fiable pour
// toutes les lignes, garder la limite de saturation de chaque ligne.
function OpexStatueSharedQueue(lines, station, cargo)
{
  foreach (line in lines) {
    if (!("predOneWayDays" in line) || line.predOneWayDays == null || line.predOneWayDays <= 0)
      return null;
  }
  return AIStation.GetCargoWaiting(station, cargo);
}

::OpexStatueStationQueue = OpexStatueSharedQueue;
