// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Les lignes restent celles de _lines, y compris si Save interrompt une
// commande. Les vues de recette ne vivent que pendant le calcul du devis.
require("pax_link_fleet_generated.nut");

// Tables qui remplacent une partie de l'API le temps d'un calcul commun. Elles partent
// de l'API entiere : ce calcul peut y lire une fonction inconnue de ce module.
function OpexPaxLinkWholeApi(api)
{
  local copy = {};
  foreach (name, member in api) copy.rawset(name, member);
  return copy;
}

OPEX_PAX_LINK_API <- { order = OpexPaxLinkWholeApi(AIOrder), station = OpexPaxLinkWholeApi(AIStation),
    vehicle = OpexPaxLinkWholeApi(AIVehicle) };

function OpexPaxLinkWaiting(line, end)
{
  local a = AIStation.GetStationID(line.stationA), b = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(a) || !AIStation.IsValidStation(b) || a == b) return -1;
  return end == "A" ? AIStation.GetCargoWaitingVia(a, b, line.cargo)
                    : AIStation.GetCargoWaitingVia(b, a, line.cargo);
}

// Revenu annuel de la capacite actuelle a saturation. Les deux sens
// paient au tarif du jeu, sans les credits de transfert des vehicules.
function OpexPaxLinkRevenue(line, live)
{
  local days = OpexRailServiceRatingOneWayDays(line);
  if (days <= 0 || live.len() == 0) return 0;
  local fare = AICargo.GetCargoIncome(line.cargo, line.distance, OpexCeilDiv(days, 1));
  if (fare <= 0) return 0;
  local seats = 0;
  foreach (train in live) seats += AIVehicle.GetCapacity(train, line.cargo);
  local cycle = OpexRailServiceRatingCycleDays(line);
  return (2.0 * seats * fare * OpexRailDensifyEfficiency("siding", live.len())
      * OpexRailServiceRatingYearDays(AIDate.GetCurrentDate()) / cycle).tointeger();
}

// Doublement historique : le seuil de wagons demeure dans la passe
// generee. Refuser aussi une ligne vendue. Ne chiffrer qu'apres la
// lecture des stocks, rarement suffisants tous les deux.
function OpexPaxLinkCanGrow(line)
{
  local live = OpexRailLoopLiveVehicles(line);
  return live.len() == 1 && OpexPaxLinkRevenue(line, live) > AIVehicle.GetRunningCost(live[0]);
}

function OpexPaxLinkFareView(line, live)
{
  local view = clone line;
  view.rawset("lastRevenue", OpexPaxLinkRevenue(line, live));
  // Deja annualise, meme pour une ligne ouverte en cours d'annee.
  if ("buildDate" in view) view.rawdelete("buildDate");
  return view;
}

// Le crible a lu A. Le calcul historique teste aussi B et calcule le gain
// de capacite. Ne pas rouvrir ensuite une offre non saturee sur la seule
// production des villes : elle dessert toutes les directions du quai.
function OpexPaxLinkVia(station, cargo)
{
  return ::AIStation.GetCargoWaitingVia(station, this.next, cargo);
}

function OpexPaxLinkStations(next)
{
  local stations = clone OPEX_PAX_LINK_API.station;
  stations.next <- next;
  stations.GetCargoWaiting = OpexPaxLinkVia;
  return stations;
}

function OpexPaxLinkEval(line, live, waitingA)
{
  if (!OpexPaxLinkActive()) return OpexPaxLinkBaseEval(line, live, waitingA);
  local ctx = { run = OpexRailServiceRatingPaxEvalDirect,
      AIStation = OpexPaxLinkStations(AIStation.GetStationID(line.stationA)) };
  local ev = ctx.run(OpexPaxLinkFareView(line, live), live, waitingA);
  if (ev.reason == "" && ev.capex + OpexRailServiceRatingReserve(line)
      > OpexRailServiceRatingFree(RAIL_SERVICE_RATING_HOLD.owner)) ev.reason = "cash";
  if (DECISION_LOG) OpexPaxLinkLogFleet(line, "siding via_a=" + waitingA + " via_b=" + ev.arrivals
      + " reason=" + (ev.reason == "" ? "ok" : ev.reason));
  return ev;
}

function OpexPaxLinkExtend(line, ev, plan)
{
  if (OpexPaxLinkActive()) line = OpexPaxLinkFareView(line, OpexRailLoopLiveVehicles(line));
  return OpexPaxLinkBaseExtend(line, ev, plan);
}

function OpexPaxLinkPayback(line, ev)
{
  if (line.kind == "pax" && OpexPaxLinkActive()) line = OpexPaxLinkFareView(line, OpexRailLoopLiveVehicles(line));
  return OpexPaxLinkBasePayback(line, ev);
}

// A single platform per end must clear even if the second train
// holds the remaining demand. Wait for adoption so rollback leaves the original intact.
function OpexPaxLinkSidingOrders(train)
{
  if (!AIVehicle.IsValidVehicle(train)) return true;
  local n = ::AIOrder.GetOrderCount(train);
  for (local i = 0; i < n; i++) {
    if (!::AIOrder.IsGotoStationOrder(train, i)) continue;
    local flags = ::AIOrder.GetOrderFlags(train, i);
    if ((flags & ::AIOrder.OF_FULL_LOAD_ANY)
        && !::AIOrder.SetOrderFlags(train, i, flags & ~::AIOrder.OF_FULL_LOAD_ANY)) return false;
  }
  return true;
}

// V284 copie les ordres apres CloneVehicle et avant StartStopVehicle.
// Partager a ce meme point : un refus suit le rollback V284 habituel.
function OpexPaxLinkTick(owner)
{
  if (!OpexRailGrowBusy(owner)) return;
  local p = owner._trainGrowthState.pending;
  if (!("densify" in p) || !p.densify || !p.add) return OpexPaxLinkBaseTick(owner);
  local line = owner._findLineById(p.lineId);
  if (line == null || line.kind != "pax" || !OpexPaxLinkActive()) return OpexPaxLinkBaseTick(owner);
  if (p.phase == "committed" && !OpexPaxLinkSidingOrders(p.newVehicle)) return;
  local orders = clone OPEX_PAX_LINK_API.order;
  orders.CopyOrders = AIOrder.ShareOrders;
  local ctx = { run = OpexPaxLinkBaseTick, AIOrder = orders,
      AIStation = OpexPaxLinkStations(AIStation.GetStationID(line.stationB)) };
  local phase = p.phase;
  ctx.run(owner);
  if (DECISION_LOG && phase != p.phase) OpexPaxLinkLogFleet(line, "siding phase=" + p.phase);
}

// A la pose de la deuxieme voie comme au rachat sur une voie existante,
// le constructeur garde la propriete du rollback. Partager avant le depart.
function OpexPaxLinkTwin(catalog, cargo, kind, depot, a, b, wanted, loco, n, length, start, cargo2, n2)
{
  // OpexBuildTrains appends exactly A then B. Refuse before purchase.
  local line = this.line;
  local first = line.vehicles.len() == 1 ? line.vehicles[0] : -1;
  if (!AIVehicle.IsValidVehicle(first) || AIOrder.GetOrderCount(first) != 2
      || !AIOrder.IsGotoStationOrder(first, 0) || !AIOrder.IsGotoStationOrder(first, 1)
      || AIStation.GetStationID(AIOrder.GetOrderDestination(first, 0)) != AIStation.GetStationID(a)
      || AIStation.GetStationID(AIOrder.GetOrderDestination(first, 1)) != AIStation.GetStationID(b))
    return { failed = true, built = 0, failure = "ORDER", error = 0, rollbackVehicles = [] };
  local result = ::OpexBuildTrains(catalog, cargo, kind, depot, a, b, wanted, loco, n, length, false, cargo2, n2);
  if (result.failed || result.built == 0) return result;
  local train = result.vehicles[0];
  local shared = line.vehicles.len() == 1 && AIVehicle.IsValidVehicle(line.vehicles[0])
      && AIOrder.ShareOrders(train, line.vehicles[0]);
  if (!shared || (start && !AIVehicle.StartStopVehicle(train))) {
    result.failed = true;
    result.failure = shared ? "START" : "ORDER";
    result.error = AIError.GetLastError();
  }
  if (DECISION_LOG) OpexPaxLinkLogFleet(line, "double train=" + train + " shared=" + (shared ? 1 : 0)
      + " ok=" + (result.failed ? 0 : 1));
  return result;
}

function OpexPaxLinkSecond(catalog, line)
{
  if (line.kind != "pax" || !OpexPaxLinkActive()) return OpexPaxLinkBaseSecond(catalog, line);
  local ctx = { run = OpexPaxLinkBaseSecond, line = line, OpexBuildTrains = OpexPaxLinkTwin };
  return ctx.run(catalog, line);
}

// OpexExecuteUpgradeAfterSearch pose la deuxieme voie dans une table propre a cet achat,
// qui porte deja la ligne. L'achat des rames se remplace la, et nulle part ailleurs : un
// autre receveur au-dessus n'atteindrait pas cette table et cacherait l'IA a sa fin.
function OpexPaxLinkUpgrade(catalog, budget, line, search, prep)
{
  if (line.kind == "pax" && OpexPaxLinkActive()) this.OpexBuildTrains <- OpexPaxLinkTwin;
  return OpexPaxLinkBaseUpgrade(catalog, budget, line, search, prep);
}

// Voitures : le selecteur resout les deux tuiles dans l'ordre A, B
// avant de parcourir les cargos. Cette paire est locale a sa passe.
// Au depot, on connait deja la ligne et on relit ses deux gares.
function OpexPaxLinkCoachStation(tile)
{
  this.a = this.b;
  this.b = ::AIStation.GetStationID(tile);
  return this.b;
}

function OpexPaxLinkCoachStock(station, cargo)
{
  if (this.a == this.b || (station != this.a && station != this.b)) return -1;
  local via = ::AIStation.GetCargoWaitingVia(station, station == this.a ? this.b : this.a, cargo);
  // A manual switch leaves directed packets until the graph job finishes.
  if (via < 0 || AICargo.GetDistributionType(cargo) != AICargo.DT_MANUAL) return via;
  local free = ::AIStation.GetCargoWaitingVia(station, ::AIStation.STATION_INVALID, cargo);
  return free < 0 ? -1 : via + free;
}

function OpexPaxLinkCoachStations(line = null)
{
  local stations = clone OPEX_PAX_LINK_API.station;
  stations.GetCargoWaiting = OpexPaxLinkCoachStock;
  if (line == null) stations.GetStationID = OpexPaxLinkCoachStation;
  stations.a <- line == null ? null : AIStation.GetStationID(line.stationA);
  stations.b <- line == null ? null : AIStation.GetStationID(line.stationB);
  return stations;
}

function OpexPaxLinkCoachSelect(owner)
{
  if (!OpexPaxLinkActive()) return OpexPaxLinkBaseCoachSelect(owner);
  local ctx = { run = OpexPaxLinkBaseCoachSelect, AIStation = OpexPaxLinkCoachStations() };
  return ctx.run(owner);
}

function OpexPaxLinkCoachVisit(owner, line, p)
{
  if (line == null || p.phase != "depot" || !OpexPaxLinkActive())
    return OpexPaxLinkBaseCoachVisit(owner, line, p);
  local ctx = { run = OpexPaxLinkBaseCoachVisit, AIStation = OpexPaxLinkCoachStations(line) };
  return ctx.run(owner, line, p);
}

// La perte de vitesse des voitures existantes se chiffre sur la recette
// physique des places, comme le devis de la rame. Le devis ajoute lui-meme
// les frais a la marge pour retrouver cette recette.
function OpexPaxLinkCoachMargin(v)
{
  return OpexPaxLinkRevenue(this.line, [v]) - ::AIVehicle.GetRunningCost(v);
}

function OpexPaxLinkCoachQuote(owner, line, p, sample, date)
{
  if (!("kind" in line) || line.kind != "pax" || !OpexPaxLinkActive())
    return OpexPaxLinkBaseCoachQuote(owner, line, p, sample, date);
  local vehicles = clone OPEX_PAX_LINK_API.vehicle;
  vehicles.line <- line;
  vehicles.GetProfitLastYear = OpexPaxLinkCoachMargin;
  local ctx = { run = OpexPaxLinkBaseCoachQuote, AIVehicle = vehicles };
  local reason = ctx.run(owner, line, p, sample, date);
  if (DECISION_LOG && reason == "grow") OpexPaxLinkLogFleet(line, "coach via_a=" + p.waitA + " via_b=" + p.waitB);
  return reason;
}

// Variante rail_pax_crowd : meme lecture des files a la visite et au
// depot. La duree de rotation vient du modele de la ligne.
function OpexPaxLinkCrowdQueues(owner, line)
{
  if (!OpexPaxLinkActive()) return OpexPaxLinkBaseCrowdQueues(owner, line);
  local ctx = { run = OpexPaxLinkBaseCrowdQueues, AIStation = OpexPaxLinkCoachStations(line) };
  return ctx.run(owner, line);
}

function OpexPaxLinkCrowdTurn(v, fare, now)
{
  return OpexRailServiceRatingCycleDays(this.line);
}

function OpexPaxLinkCrowdTrain(line, v, wagons)
{
  if (!("kind" in line) || line.kind != "pax" || !OpexPaxLinkActive())
    return OpexPaxLinkBaseCrowdTrain(line, v, wagons);
  local ctx = { run = OpexPaxLinkBaseCrowdTrain, line = line, OpexCrowdTurn = OpexPaxLinkCrowdTurn };
  return ctx.run(line, v, wagons);
}

OpexPaxLinkBaseCoachSelect <- OpexCoachSelect;
OpexPaxLinkBaseCoachVisit <- OpexCoachTickBase;
OpexPaxLinkBaseCoachQuote <- OpexCoachQuote;
::OpexCoachSelect = OpexPaxLinkCoachSelect;
::OpexCoachTickBase = OpexPaxLinkCoachVisit;
::OpexCoachQuote = OpexPaxLinkCoachQuote;
if (RAIL_PAX_CROWD) {
  ::OpexPaxLinkBaseCrowdQueues <- OpexCrowdQueues;
  ::OpexPaxLinkBaseCrowdTrain <- OpexCrowdTrain;
  ::OpexCrowdQueues = OpexPaxLinkCrowdQueues;
  ::OpexCrowdTrain = OpexPaxLinkCrowdTrain;
}

OpexPaxLinkBaseEval <- OpexRailDensifyPaxEval;
OpexPaxLinkBaseExtend <- OpexRailDensifyExtendGain;
OpexPaxLinkBasePayback <- OpexRailServiceRatingPaybackNeed;
OpexPaxLinkBaseTick <- OpexRailServiceRatingTickDirect;
OpexPaxLinkBaseSecond <- OpexBuildSecondTrain;
OpexPaxLinkBaseUpgrade <- OpexBuildUpgradeWithDepot;
::OpexRailDensifyPaxEval = OpexPaxLinkEval;
::OpexRailDensifyExtendGain = OpexPaxLinkExtend;
::OpexRailServiceRatingPaybackNeed = OpexPaxLinkPayback;
::OpexRailServiceRatingTickDirect = OpexPaxLinkTick;
::OpexBuildSecondTrain = OpexPaxLinkSecond;
::OpexBuildUpgradeWithDepot = OpexPaxLinkUpgrade;
// Le delai d'un aller-retour (game_data_rules, 16) garde son enveloppe.
if ("OpexTrainAgeScreen" in this) ::OpexTrainAgeScreen = OpexPaxLinkScreen;
else ::OpexRailServiceRatingScreenDirect = OpexPaxLinkScreen;
::OpexRailServiceRatingRetry = OpexPaxLinkRetry;
OpexAI._paxLinkExpand <- OpexAI._expandRailLines;
OpexAI._expandRailLines <- OpexPaxLinkExpand;
