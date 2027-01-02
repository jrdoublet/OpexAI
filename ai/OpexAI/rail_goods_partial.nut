// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* La recherche par tranches donne a OpexFreightCandidates une seule destination. Ne relire que sa
 * cle, car l'absence des autres villes ne dit rien de leur acceptation.
 * La boucle habituelle juge le couple retenu et peut toujours le retirer. */
function OpexGoodsPairReemit(context, source, cargo, townSinks)
{
  local mark = OpexOpsMeasureBegin();
  local towns = [], ids = {};
  foreach (town in townSinks) {
    local key = OpexLongGoodsReemitKey(cargo, source.id, town.id);
    if (!(key in LONG_GOODS_REEMIT_PAIRS)) continue;
    towns.append({ key = key, town = town });
    ids.rawset(town.id, true);
  }
  local n = towns.len();
  context.ops += OpexOpsMeasureEnd(mark);
  return { towns = towns, ids = ids,
    share = n > 0 ? LONG_GOODS_SLICE_OPS * n / (n + LONG_GOODS_TOWNS_PER_PASS) : 0 };
}

/* Avant origin_lean. La portee reste vivante (bindenv garde une reference
 * faible). Aucun changement de fonction globale pendant une evaluation,
 * ni de la purge des absents dans les catalogues complets. */
RAIL_GOODS_PAIR_SCOPE <- { OpexFreightCandidates = OpexFreightCandidates,
                           OpexLongGoodsBeginReemit = OpexGoodsPairReemit };
::OpexEvaluateCandidatePair = OpexEvaluateCandidatePair.bindenv(RAIL_GOODS_PAIR_SCOPE);
