// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Un bloc vide ou isole ne peut contenir de doublon. Conserver un
// tableau neuf comme l'original, avec les memes references de projets.
function OpexAirDedupPublishedBlockShort(airBlock)
{
  if (airBlock.len() <= 1) return clone airBlock;
  return OpexAirDedupPublishedBlockBeforeShort(airBlock);
}

::OpexAirDedupPublishedBlockBeforeShort <- OpexAirDedupPublishedBlock;
::OpexAirDedupPublishedBlock = OpexAirDedupPublishedBlockShort;

// L'index de cette tranche est deja complet. Le relire une fois par
// restauration, sans en garder une reference entre deux appels. Les
// orphelins conservent leurs routes jusqu'au controle des correspondances.
function OpexAirRefreshHubRoutesIndexed(ctx, orphan)
{
  local hubs = ctx.hubs;
  if (hubs == null) return;
  if (ctx.hubIndex == null) return OpexAirRefreshHubRoutesBeforeIndexed(ctx, orphan);
  local routes = ctx.hubIndex.routes;
  local flags = orphan == null ? 0 : orphan.len();
  foreach (i, hub in hubs) {
    if (i < flags && orphan[i]) continue;
    local id = hub.stationId;
    hub.routes = id in routes ? routes[id] : 0;
  }
}
::OpexAirRefreshHubRoutesBeforeIndexed <- OpexAirRefreshHubRoutes;
::OpexAirRefreshHubRoutes = OpexAirRefreshHubRoutesIndexed;

// Sans autre mode, aucune intercalation. Pour un seul autre projet,
// son mode suffit a choisir entre la tete et la fin. Les deux tableaux
// restent prives de l'appelant, y compris si l'un des deux est vide.
function OpexAirInsertPlanGroupShort(others, airBlock)
{
  local n = others.len();
  if (n == 0) return clone airBlock;
  if (!airBlock.len()) return clone others;
  if (n == 1) {
    local out = clone airBlock;
    local first = others[0];
    // Garder le meme ordre de priorite que OpexAirLatePriorityMode.
    if (first != null && ("mode" in first) && (first.mode == "water" || first.mode == "fleet"))
      out.append(first);
    else out.insert(0, first);
    return out;
  }
  return OpexAirInsertPlanGroupBeforeShort(others, airBlock);
}

::OpexAirInsertPlanGroupBeforeShort <- OpexAirInsertPlanGroup;
::OpexAirInsertPlanGroup = OpexAirInsertPlanGroupShort;
