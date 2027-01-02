// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Conserver les quantites qui ont servi a former le total de la paire.
// Un balayage peut en croiser un autre ou changer de mois entre deux
// reprises. Sa table reste attachee au generateur, jamais au catalogue.
function OpexRailTownProduction(town, cargo, service, correctRival, rate, pax)
{
  local amount = ::OpexHubProduction(town, cargo, service, correctRival, rate, pax);
  local rows = this.railTownSupply;
  if (!(cargo in rows)) rows.rawset(cargo, {});
  rows[cargo].rawset(town.tile, amount);
  return amount;
}

function OpexRailSurveyByTown(s, unit, out, stats)
{
  if (unit.kind != "pax") return OpexRailScanBeforeTownWeights(s, unit, out, stats);
  local view = { scan = OpexRailScanBeforeTownWeights, railTownSupply = {},
      OpexHubProduction = OpexRailTownProduction };
  return view.scan(s, unit, out, stats);
}

function OpexRailDemandByTown(box, context, src, dst, cargo, monthly)
{
  local left = -1;
  local right = -1;
  if ("railTownSupply" in this && cargo in this.railTownSupply) {
    local row = this.railTownSupply[cargo];
    if (src in row && dst in row) {
      left = row[src];
      right = row[dst];
    }
  } else if (monthly > 0) {
    // Hors balayage par bandes, relever les deux productions avant
    // toute suspension de la recherche des maisons et des concurrents.
    local a = AITile.GetClosestTown(src);
    local b = AITile.GetClosestTown(dst);
    if (AITown.IsValidTown(a) && AITown.IsValidTown(b)
        && AITown.GetLocation(a) == src && AITown.GetLocation(b) == dst) {
      left = AITown.GetLastMonthProduction(a, cargo);
      right = AITown.GetLastMonthProduction(b, cargo);
    }
  }
  local survey = OpexRailDemandBeforeTownWeights(box, context, src, dst, cargo, monthly);
  while (survey.getstatus() != "dead") {
    resume survey;
    if (survey.getstatus() != "dead") yield null;
  }
  if (monthly <= 0) return;
  local shares = context.shares[cargo];
  if (!(src in shares) || !(dst in shares) || shares[src] == shares[dst]) return;

  // Ne pas substituer des volumes dont le total ne correspond pas.
  local part = RAIL_PAX_CATCHMENT_PCT > 0 ? RAIL_PAX_CATCHMENT_PCT : TOWN_CATCHMENT_SHARE_PCT;
  if (left < 0 || right < 0 || (left + right) * part / 100 != monthly) return;
  local weighted = left * shares[src] + right * shares[dst];
  box.value = monthly * weighted / ((left + right) * 100);
}

// Only change the cached survey. Reopened airport towns use a separate
// calculation that already weights each end by its production.
function OpexLoadRailTownWeights()
{
  OpexLoadRailBeforeTownWeights();
  if (!("OpexPaxScanScale" in this)) return;
  ::OpexRailDemandBeforeTownWeights <- OpexPaxScanScale;
  ::OpexPaxScanScale = OpexRailDemandByTown;
  if ("OpexAsyncScanRailBand" in this) {
    ::OpexRailScanBeforeTownWeights <- OpexAsyncScanRailBand;
    ::OpexAsyncScanRailBand = OpexRailSurveyByTown;
  }
}

::OpexLoadRailBeforeTownWeights <- OpexLoadRailPaxBigMap;
::OpexLoadRailPaxBigMap = OpexLoadRailTownWeights;
