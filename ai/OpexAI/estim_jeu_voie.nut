// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* estim_jeu 2. Prix du rail nu de Manhattan et facture simulee de voie,
 * tous traces chiffrables confondus. Un refus apres devis compte autant
 * qu'une pose. Le catalogue est une reference transitoire, jamais sauvee. */
ESTIM_JEU_VOIE <- { n = 0, flat = 0, cost = 0 };
ESTIM_JEU_VOIE_CATALOG <- null;

function OpexJeuVoieStart()
{
  ::ESTIM_JEU_VOIE_CATALOG = this._catalog;
  return this._jeuVoieStartBase();
}

function OpexJeuVoieSave()
{
  local data = this._jeuVoieSaveBase();
  if (ESTIM_JEU_VOIE.n > 0) data.estimJeuVoie <- clone ESTIM_JEU_VOIE;
  return data;
}

function OpexJeuVoieLoad(version, data)
{
  this._jeuVoieLoadBase(version, data);
  ::ESTIM_JEU_VOIE = { n = 0, flat = 0, cost = 0 };
  if (typeof data != "table" || !("estimJeuVoie" in data)) return;
  local s = data.estimJeuVoie;
  if (typeof s != "table") return;
  foreach (k in ["n", "flat", "cost"])
    if (!(k in s) || typeof s[k] != "integer" || s[k] < 0) return;
  if (s.n > 0 && s.flat > 0) ::ESTIM_JEU_VOIE = { n = s.n, flat = s.flat, cost = s.cost };
}

/* Diagnostic des finalistes : quartiles interieurs du segment entre quais.
 * script_tile.cpp:338-352 ne donne ni le nombre d'arbres ni le cout du
 * defrichage d'une foret. Ne pas facturer une fondation pour chaque pente.
 * La simulation mesure deja le terrain du chemin effectivement choisi. */
function OpexJeuVoieSol(a, b)
{
  local x = AIMap.GetTileX(a), y = AIMap.GetTileY(a);
  local dx = AIMap.GetTileX(b) - x, dy = AIMap.GetTileY(b) - y;
  local fields = 0, rocks = 0, rough = 0, trees = 0, slopes = 0;
  for (local i = 1; i < 4; i++) {
    local tile = AIMap.GetTileIndex(x + dx * i / 4, y + dy * i / 4);
    if (AITile.IsFarmTile(tile)) fields++;
    else if (AITile.IsRockTile(tile)) rocks++;
    else if (AITile.IsRoughTile(tile)) rough++;
    if (AITile.HasTreeOnTile(tile)) trees++;
    if (AITile.GetSlope(tile) != AITile.SLOPE_FLAT) slopes++;
  }
  local clear = fields * AITile.GetBuildCost(AITile.BT_CLEAR_FIELDS)
      + rocks * AITile.GetBuildCost(AITile.BT_CLEAR_ROCKY)
      + rough * AITile.GetBuildCost(AITile.BT_CLEAR_ROUGH);
  return " fields=" + fields + " rocks=" + rocks + " rough=" + rough
      + " trees=" + trees + " slopes=" + slopes + " clear_sample=" + clear;
}

/* Rejouer uniquement les commandes de gare du devis (builder_rail.nut,
 * OpexSimulateRailInfraCost). BT_STATION exclut le rail du quai et le
 * prix de longueur n'est pas facture a chaque case (station_cmd.cpp:1373).
 * Isoler aussi le degagement, sans toucher au compteur du constructeur. */
function OpexJeuVoieStation(p, station)
{
  local test = AITestMode();
  local meter = AIAccounting();
  for (local i = 0; i < p.length; i++) AITile.DemolishTile(p.anchor + p.step * i);
  if (!AIRail.BuildRailStation(p.anchor, p.direction, 1, p.length, station)) return null;
  local cost = meter.GetCosts();
  return cost;
}

function OpexJeuVoiePlatforms(plan, tracks)
{
  local cost = 0;
  foreach (p in [plan.planA, plan.planB]) {
    local id = ("stationId" in p) ? p.stationId : AIStation.STATION_NEW;
    local billed = OpexJeuVoieStation(p, id);
    if (billed == null) return null;
    cost += billed;
  }
  if (tracks == 2) {
    local a = AIStation.GetStationID(plan.planA.anchor);
    local b = AIStation.GetStationID(plan.planB.anchor);
    local ca = OpexJeuVoieStation(plan.planA2, AIStation.IsValidStation(a) ? a : AIStation.STATION_NEW);
    local cb = OpexJeuVoieStation(plan.planB2, AIStation.IsValidStation(b) ? b : AIStation.STATION_NEW);
    if (ca == null || cb == null) return null;
    cost += ca + cb;
  }
  return cost;
}

function OpexJeuVoieObserve(catalog, candidate, plan, realInfra)
{
  local unit = catalog.costTrackPerTile;
  local tracks = 1;
  if (OpexIsLongGoodsCandidate(plan) && ("doubleTrack" in plan) && plan.doubleTrack == 1
      && ("tiles2" in plan) && plan.tiles2 != null
      && ("planA2" in plan) && plan.planA2 != null
      && ("planB2" in plan) && plan.planB2 != null) {
    tracks++;
  }
  local flat = candidate.distance * unit * tracks;
  local platforms = OpexJeuVoiePlatforms(plan, tracks);
  if (platforms == null) return;
  local cost = realInfra - platforms;
  if (flat <= 0 || cost < 0) return;
  local s = ESTIM_JEU_VOIE;
  ::ESTIM_JEU_VOIE = { n = s.n + 1, flat = s.flat + flat, cost = s.cost + cost };
  if (DECISION_LOG) OpexDecide("ESTIM_JEU_VOIE", "n=" + ESTIM_JEU_VOIE.n
      + " flat=" + flat + " cost=" + cost + " infra=" + realInfra
      + OpexJeuVoieSol(plan.planA.anchor, plan.planB.anchor));
}

/* Parite testee avec builder_rail.nut, chemins direct et reprenable.
 * Mesurer avant les gardes et l'ecrasement du devis par le cout paye. */
function OpexJeuVoieQuote(catalog, candidate, plan, failure = null)
{
  local realInfra = OpexSimulateRailInfraCost(plan, failure);
  if (realInfra == null) {
    if (failure != null && ("index2" in failure)) realInfra = OpexQuoteSecondTrackDetour(candidate, plan, failure);
    if (realInfra == null) return null;
  }
  if (realInfra <= 0) return 0;
  OpexJeuVoieObserve(catalog, candidate, plan, realInfra);
  local depotCost = catalog.costRailDepot + 2 * catalog.costTrackPerTile;
  if (OpexIsLongGoodsCandidate(candidate) && ("doubleTrack" in plan) && plan.doubleTrack == 1) {
    depotCost = 2 * depotCost;
  }
  local vehicleCost = ("vehicleCost" in candidate) ? candidate.vehicleCost : 0;
  if (vehicleCost <= 0 && ("loco" in candidate) && candidate.loco != null &&
      (candidate.cargo in catalog.wagonByCargo)) {
    vehicleCost = candidate.trains * (candidate.loco.price
        + candidate.wagons * catalog.wagonByCargo[candidate.cargo].price
        + OpexRailSecondaryWagonsPrice(catalog, candidate));
  }
  return realInfra + depotCost + vehicleCost;
}

/* Avant le premier devis, tester une section droite aux trois quartiles,
 * selon l'axe dominant. Les projets du portefeuille ont un payload, les
 * paires encore en competition dans OpexTopKPortfolio n'en ont pas.
 * Les cases non constructibles ne renseignent pas le prix d'un ouvrage.
 * Chaque section ne facture que sa case centrale (script_rail.cpp:245-255,
 * BuildRailTrack). Le compteur local isole les simulations du chantier. */
function OpexJeuVoieSample(a, b, unit)
{
  local x = AIMap.GetTileX(a), y = AIMap.GetTileY(a);
  local dx = AIMap.GetTileX(b) - x, dy = AIMap.GetTileY(b) - y;
  local axis = abs(dx) >= abs(dy) ? AIRail.RAILTRACK_NE_SW : AIRail.RAILTRACK_NW_SE;
  local test = AITestMode();
  local meter = AIAccounting();
  local count = 0, last = -1;
  for (local i = 1; i < 4; i++) {
    local tile = AIMap.GetTileIndex(x + dx * i / 4, y + dy * i / 4);
    if (tile == last || !AIMap.IsValidTile(tile)) continue;
    last = tile;
    if (AIRail.BuildRailTrack(tile, axis)) count++;
  }
  local cost = meter.GetCosts();
  return count > 0 ? cost * 1.0 / count : unit;
}

// Hors degagement, un quai vaut partout le meme prix, celui de sa longueur
// (station_cmd.cpp:1363-1396). Avant le trace, un seul sondage par longueur
// sert donc tous les projets, tant que les prix du catalogue ne changent pas.
ESTIM_JEU_VOIE_QUAIS <- { prices = "", cost = {} };

function OpexJeuVoieQuais(cat)
{
  local prices = cat.railType + " " + cat.costTrackPerTile + " " + cat.costStation;
  if (ESTIM_JEU_VOIE_QUAIS.prices != prices) ::ESTIM_JEU_VOIE_QUAIS = { prices = prices, cost = {} };
  return ESTIM_JEU_VOIE_QUAIS.cost;
}

// Avant A*, prendre le premier site constructible de chaque cote sans
// intervention municipale. Le plan du stock prime des qu'il est disponible.
// Le compteur exterieur isole aussi les commandes d'essai de la recherche.
function OpexJeuVoieFinaliste(project, c, cat, tracks)
{
  local ready = ("railPlan" in c) ? c.railPlan : null;
  local known = ready == null ? OpexJeuVoieQuais(cat) : null;
  local key = 2 * c.platformLength + tracks;
  if (known != null && (key in known)) return known[key];
  if (("jeuQuaiPlan" in project) && project.jeuQuaiPlan == ready
      && project.jeuQuaiLength == c.platformLength) return project.jeuQuaiCost;
  // Garder aussi l'echec, sinon une recherche sans site repart a chaque choix.
  project.jeuQuaiCost <- 0;
  project.jeuQuaiLength <- c.platformLength;
  project.jeuQuaiPlan <- ready;
  local plan = ready;
  if (plan == null) {
    if (!("payload" in project) || !("src" in c) || !("dst" in c)) return 0;
    local meter = AIAccounting();
    local a = OpexRailPassengerSitePlansDirect(c.src, c.dst, STATION_SEARCH_RADIUS,
        c.platformLength, 1, c.cargo, cat.railCoverage, true, null, tracks == 2, tracks == 2);
    if (!a.len()) return 0;
    local b = OpexRailPassengerSitePlansDirect(c.dst, c.src, STATION_SEARCH_RADIUS,
        c.platformLength, 1, c.cargo, cat.railCoverage, c.kind == "pax", null, tracks == 2, tracks == 2);
    if (!b.len()) return 0;
    plan = { planA = a[0], planB = b[0] };
    if (tracks == 2) {
      plan.planA2 <- a[0].parallel;
      plan.planB2 <- b[0].parallel;
    }
  }
  if (!("planA" in plan) || plan.planA == null || !("planB" in plan) || plan.planB == null
      || (tracks == 2 && (!("planA2" in plan) || plan.planA2 == null
          || !("planB2" in plan) || plan.planB2 == null))) return 0;
  local cost = OpexJeuVoiePlatforms(plan, tracks);
  if (cost == null) return 0;
  project.jeuQuaiCost = cost;
  if (known != null) known.rawset(key, cost);
  return cost;
}

/* economy.nut:386-390 compte deja BT_STATION et la voie de pleine ligne.
 * Ajouter le rail des quais et le depot avec son raccord, comme le devis
 * (rail_cmd.cpp:1025-1026, builder_rail.nut:5750). Un trace moyen de poids
 * un au prix catalogue. Ne jamais modifier le financement ni un prix connu. */
function OpexJeuVoieScore(project, capital)
{
  if (project == null || !("mode" in project) || project.mode != "rail"
      || !("distance" in project) || project.distance <= 0
      || !("capital" in project) || project.capital <= 0
      || (("capitalIsActual" in project) && project.capitalIsActual)) return capital;
  local c = ("payload" in project) && project.payload != null ? project.payload : project;
  local cat = ESTIM_JEU_VOIE_CATALOG;
  if (cat == null || cat.costTrackPerTile <= 0 || !("platformLength" in c)
      || c.platformLength <= 0 || (("capitalIsActual" in c) && c.capitalIsActual)) return capital;
  local tracks = OpexIsLongGoodsCandidate(c) ? 2 : 1;
  local unit = cat.costTrackPerTile;
  local fixed = tracks * (cat.costRailDepot + (2 + 2 * c.platformLength) * unit);
  if ((("payload" in project) || ("railPlan" in c)) && ("railType" in cat)
      && AIRail.GetCurrentRailType() == cat.railType) {
    local platforms = OpexJeuVoieFinaliste(project, c, cat, tracks);
    if (platforms > 0)
      fixed = tracks * (cat.costRailDepot + 2 * unit - 2 * c.platformLength * cat.costStation) + platforms;
  }
  local s = ESTIM_JEU_VOIE;
  local flat = tracks * project.distance * unit;
  if (s.n == 0) {
    if (!("payload" in project) || !("src" in project) || !("dst" in project)
        || AIRail.GetCurrentRailType() != cat.railType) return capital + fixed;
    if (!("jeuVoieUnit" in project))
      project.jeuVoieUnit <- OpexJeuVoieSample(project.src, project.dst, unit);
    return capital + fixed - flat + (tracks * project.distance * project.jeuVoieUnit + 0.5).tointeger();
  }
  local factor = (1.0 + s.n * (s.cost.tofloat() / s.flat)) / (s.n + 1);
  return capital + fixed - flat + (flat * factor + 0.5).tointeger();
}

// Une passe de classement ne change ni catalogue, ni type courant, ni
// observations. Seul le prix commun d'un quai peut apparaitre en cours de passe.
function OpexJeuVoieListe()
{
  local cat = ESTIM_JEU_VOIE_CATALOG;
  if (ESTIM_JEU_VOIE.n <= 0 || cat == null || cat.costTrackPerTile <= 0
      || !("railType" in cat) || AIRail.GetCurrentRailType() != cat.railType) return null;
  return { bySize = {} };
}

function OpexJeuVoieListeScore(p, quote)
{
  local c = p.payload;
  if (p.distance <= 0 || p.capital <= 0 || (("capitalIsActual" in p) && p.capitalIsActual)
      || (("capitalIsActual" in c) && c.capitalIsActual) || (("railPlan" in c) && c.railPlan != null)
      || !("platformLength" in c) || c.platformLength <= 0) return OpexJeuVoieScore(p, quote);
  local key = 2 * c.platformLength + (OpexIsLongGoodsCandidate(c) ? 2 : 1);
  if (!(key in this.bySize)) {
    // Un echec de recherche est propre au projet. Ne jamais le partager.
    if (!(key in OpexJeuVoieQuais(ESTIM_JEU_VOIE_CATALOG))) return OpexJeuVoieScore(p, quote);
    this.bySize.rawset(key, {});
  }
  local prices = this.bySize[key];
  if (!(p.distance in prices)) prices.rawset(p.distance, OpexJeuVoieScore(p, quote) - quote);
  return quote + prices[p.distance];
}

OpexAI._jeuVoieStartBase <- OpexAI.Start;
OpexAI.Start <- OpexJeuVoieStart;
OpexAI._jeuVoieSaveBase <- OpexAI.Save;
OpexAI.Save <- OpexJeuVoieSave;
OpexAI._jeuVoieLoadBase <- OpexAI.Load;
OpexAI.Load <- OpexJeuVoieLoad;
::OpexQuoteRailCapital = OpexJeuVoieQuote;
::OpexEstimRailScoreCapital = OpexJeuVoieScore;
