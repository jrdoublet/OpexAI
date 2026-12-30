// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Apres retrait du moignon, la pose reprend a left + 1. Seule la partie
 * intacte jusqu'a l'ancre incluse peut deja porter nos rails. Le registre
 * est attache au tableau d'origine, pas a celui cree par la greffe. */
function OpexGoodsBypassDedicated(tiles, joined, left, blocked)
{
  local rec = OpexRailTrackGuardRec(tiles);
  for (local i = 1; i < joined.len() - 1; i++)
    if (joined[i] in blocked) return false;
  if (rec == null || rec.laid.len() == 0) return OpexJoinPathIsDedicated(joined);
  local own = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  for (local i = 1; i <= left; i++) {
    local t = joined[i];
    if (t != tiles[i] || !(t in rec.laid) || (t in rec.pre) || AITile.GetOwner(t) != own
        || !AIRail.IsRailTile(t) || AIRail.IsRailStationTile(t) || AIRail.IsRailDepotTile(t)) return false;
    // Refus conservateur des ouvrages, aiguillages et ruptures de continuite.
    local bit = OpexRailDirTrackBit(joined[i - 1], t, joined[i + 1]);
    if (bit == 0 || AIRail.GetRailTracks(t) != bit
        || !AIRail.AreTilesConnected(joined[i - 1], t, joined[i + 1])) return false;
  }
  return OpexJoinPathIsDedicated(joined.slice(left));
}
