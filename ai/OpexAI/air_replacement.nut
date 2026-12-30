// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Seul le ticket de ligne est persistant. Le drapeau evite une seconde
// visite des lignes a chaque tache air_fleet quand rien n'est en attente.
OPEX_AIR_DELIVERY_PENDING <- false;

/* Aucun inventaire du hangar. Le droit partage avec les projections de Save
 * est consomme avant la seule commande d'achat, meme si elle ne rend pas d'ID. */
function OpexAirBuyReplacement(line, hangar, engine, template = null, legacy = false)
{
  if ("airDelivery" in line) return { added = 0, reason = "PENDING" };
  if (legacy) line.needsRefleet = false;
  else line.airCrash.missing--;
  local v = template != null ? AIVehicle.CloneVehicle(hangar, template, true)
      : AIVehicle.BuildVehicleWithRefit(hangar, engine, line.cargo);
  if (v == null || !AIVehicle.IsValidVehicle(v)) return { added = 0, reason = "BUILD" };
  line.airDelivery <- { vehicle = v, unit = AIVehicle.GetUnitNumber(v), engine = engine,
      hangar = hangar, shared = template != null, legacy = legacy };
  if (template == null && !OpexAirPickupOrdinaryOrders(v, line)) {
    OPEX_AIR_DELIVERY_PENDING = true;
    return { added = 0, reason = "ORDER" };
  }
  if (!AIVehicle.StartStopVehicle(v)) {
    OPEX_AIR_DELIVERY_PENDING = true;
    return { added = 0, reason = "START" };
  }
  OpexAirAttachReplacement(line, line.airDelivery);
  delete line.airDelivery;
  return { added = 1, reason = "OK" };
}

function OpexAirAttachReplacement(line, ticket)
{
  local v = ticket.vehicle;
  if (ticket.legacy) line.vehicles <- ("vehicles" in line) && line.vehicles != null ? OpexAirMailLivePax(line) : [];
  line.refleetEngine <- ticket.engine;
  foreach (id in line.vehicles) if (id == v) return;
  if (line.vehicles.len() == 0) line.vehicle <- v;
  line.vehicles.append(v);
}

/* Seul l'ID rendu par l'achat est admissible. IsValidVehicle verifie le
 * proprietaire. Comparer les gares, car un ordre peut viser un autre quai
 * de la meme gare. Ne jamais modifier les ordres partages d'un clone. */
function OpexAirResumeDelivery(line, lines)
{
  local ticket = line.airDelivery;
  local v = ticket.vehicle;
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
      || AIVehicle.GetUnitNumber(v) != ticket.unit || AIVehicle.GetEngineType(v) != ticket.engine
      || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED || (("scrapping" in line) && line.scrapping)) {
    delete line.airDelivery;
    return;
  }
  local stopped = AIVehicle.IsStoppedInDepot(v);
  local count = AIOrder.GetOrderCount(v);
  if (count < 0 || count > 2 || (count < 2 && (!stopped || ticket.shared))
      || (stopped && AIVehicle.GetLocation(v) != ticket.hangar)) {
    delete line.airDelivery;
    return;
  }
  local stops = [line.stationA, line.stationB];
  foreach (i, tile in stops) {
    if (!AIAirport.IsAirportTile(tile) || !AICompany.IsMine(AITile.GetOwner(tile))) return;
    if (i < count && (!AIOrder.IsGotoStationOrder(v, i)
        || AIStation.GetStationID(AIOrder.GetOrderDestination(v, i)) != AIStation.GetStationID(tile))) {
      delete line.airDelivery;
      return;
    }
  }
  for (local i = count; i < stops.len(); i++) {
    if (!AIOrder.AppendOrder(v, stops[i], AIOrder.OF_NONE)) return;
  }
  // Une coupure apres le depart ne doit surtout pas arreter l'avion.
  if (stopped && !AIVehicle.StartStopVehicle(v)) return;
  OpexAirAttachReplacement(line, ticket);
  line.vehCount <- line.vehicles.len();
  line.trains <- line.vehCount;
  delete line.airDelivery;
  if (lines != null) OpexAirCadenceSumNote(line, ticket.engine, lines);
}

function OpexAirRetryDeliveries(owner)
{
  OPEX_AIR_DELIVERY_PENDING = false;
  foreach (line in owner._lines) {
    if (!("airDelivery" in line)) continue;
    OpexAirPickupDropProjection(owner, line);
    OpexAirResumeDelivery(line, owner._lines);
    if ("airDelivery" in line) OPEX_AIR_DELIVERY_PENDING = true;
  }
}

function OpexAirBuyFleetUnit(owner, line, entry, locked)
{
  if ("airDelivery" in line) return { added = 0, reason = "PENDING" };
  if (!("crashEngine" in entry)) {
    if (("airCrash" in line) && line.airCrash.missing > 0) OpexAirPickupDropProjection(owner, line);
    return OpexAirAddPlane(line, owner._catalog, owner._lines, locked);
  }
  OpexAirPickupDropProjection(owner, line);
  local result = OpexAirBuyReplacement(line, AIAirport.GetHangarOfAirport(line.stationA), entry.crashEngine);
  if (result.added > 0) {
    OpexAirCadenceSumNote(line, entry.crashEngine, owner._lines);
    if (DECISION_LOG || PROBE_VEHICLE_CRASH_LOG)
      OpexDecide("CRASH_REFLEET", "mode=air line=" + line.lineId + " vehicle=" + line.vehicle
          + " profit=" + entry.profit + " price=" + entry.planePrice);
  }
  return result;
}

/* Ancienne sauvegarde : needsRefleet est deja un droit explicite. */
function OpexAirLegacyReplacement(line, catalog)
{
  if (!("refleetEngine" in line) || line.refleetEngine < 0
      || !AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB))
    return { added = 0 };
  local hangar = AIAirport.GetHangarOfAirport(line.stationA);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) return { added = 0 };
  local old = line.refleetEngine;
  local engine = catalog != null ? OpexAirBestEngineForLine(line, catalog) : null;
  if (engine == null || !AIEngine.IsBuildable(engine)) engine = old;
  if (AIVehicle.GetBuildWithRefitCapacity(hangar, engine, line.cargo) <= 0) {
    if (engine == old || AIVehicle.GetBuildWithRefitCapacity(hangar, old, line.cargo) <= 0) return { added = 0 };
    engine = old;
  }
  local price = AIEngine.GetPrice(engine);
  if (price <= 0 || OpexAvailableCapital() < price) return { added = 0 };
  OpexAirPickupDropProjection(this, line);
  local result = OpexAirBuyReplacement(line, hangar, engine, null, true);
  if (result.added > 0) {
    line.vehCount <- line.vehicles.len();
    line.trains <- line.vehCount;
  }
  return result;
}

function OpexAirPendingUnload(line)
{
  return ("airMailUnloadVehicles" in line) || (("airMailAction" in line)
      && (("unloadOrders" in line.airMailAction) || ("unloadPeer" in line.airMailAction)));
}

/* Le delai de master peut effacer act.vehicle apres un refus de RemoveOrder.
 * Le nettoyage possede donc ses IDs, meme si une autre action postale demarre.
 * Les sauvegardes anterieures peuvent encore contenir airMailUnloadVehicles. */
function OpexAirRecoverMailUnload(line)
{
  if (!("airMailUnloadVehicles" in line)) return;
  local pending = line.airMailUnloadVehicles;
  for (local i = pending.len() - 1; i >= 0; i--) {
    local v = pending[i];
    if (!AIVehicle.IsValidVehicle(v) || !OpexAirHasUnloadOrder(v)
        || OpexAirClearUnloadOrders(v, { unloadOrders = true })) pending.remove(i);
  }
  if (pending.len() == 0) delete line.airMailUnloadVehicles;
}

/* SetName peut suspendre avant OpexLoadSettings. Apres ses remises a zero,
 * restaurer de nouveau les dates avant toute commande de dechargement. */
function OpexAirRestoreDates(owner)
{
  if (typeof owner._loadedBuildDates == "array") DISCOUNT_BUILD_DATES = owner._loadedBuildDates;
  if (typeof owner._loadedBuildPassDates == "array") CHAIN_BUILD_PASS_DATES = owner._loadedBuildPassDates;
}

function OpexAirRecoverReplacements(owner)
{
  OpexAirRestoreDates(owner);
  // Avant de traiter les ordres des avions en vente, retablir leurs gares.
  if ("_loadBeforeAirUpgrade" in OpexAI) OpexAirUpgradeResume(owner);
  if (("_airportPendingSwap" in owner) && owner._airportPendingSwap != null) {
    ::OpexLoadAirportUpgrade();
    OpexAirUpgradeRead(owner._airportPendingSwap);
    OpexAirUpgradeResume(owner);
    owner._airportPendingSwap = null;
    if (AIR_UPGRADE.ticket != null || AIR_UPGRADE.closed >= 0) {
      owner._airportOriginalPass = owner._runNextTaskWithSlackLedger;
      owner._runNextTaskWithSlackLedger = OpexAirUpgradeFinishPass;
    }
  }
  if (typeof owner._pendingLines != "array") return;
  foreach (line in owner._pendingLines) {
    if (typeof line != "table" || !("mode" in line) || line.mode != "air") continue;
    if ("airDelivery" in line) {
      OpexAirResumeDelivery(line, null);
      if ("airDelivery" in line) OPEX_AIR_DELIVERY_PENDING = true;
    }
    OpexAirRecoverMailUnload(line);
    if (("airScrapUnload" in line) && ("scrapVehicles" in line)) {
      if (AIAirport.IsAirportTile(line.stationA)
          && AIAirport.IsAirportTile(line.stationB)) {
        foreach (v in line.scrapVehicles)
          if (AIVehicle.IsValidVehicle(v) && AIOrder.GetOrderCount(v) == 3 && OpexAirHasUnloadOrder(v))
            OpexAirUnloadBeforeHangar(line, v);
      } else if (OpexAirReleaseScrapOrders(line.scrapVehicles)) {
        delete line.airScrapUnload;
      }
    }
    if (!("vehicles" in line) || typeof line.vehicles != "array") continue;
    if (("airCrash" in line) && ("loss" in line.airCrash))
      OpexAirFinishLoss(owner, line, line.airCrash.loss.vehicle);
  }
}

function OpexAirReplacementSave()
{
  local data = this._airSaveBase();
  // Save peut interrompre la reconciliation elle-meme, avant publication de _lines.
  local lines = this._pendingLines != null ? this._pendingLines : this._lines;
  if (SAVE_FULL_STATE) {
    if (this._pendingLines != null) data.lines <- this._pendingLines;
    return data;
  }
  if (typeof lines != "array") return data;
  local pending = [];
  foreach (line in lines) {
    if (typeof line != "table" || !("mode" in line) || line.mode != "air") continue;
    if ((("airCrash" in line) && (line.airCrash.missing > 0 || ("loss" in line.airCrash)))
        || ("airDelivery" in line) || (("needsRefleet" in line) && line.needsRefleet)
        || ("airScrapUnload" in line) || OpexAirPendingUnload(line))
      pending.append(OpexSaveProjectLine(line));
  }
  if (pending.len() > 0) {
    // Avant publication, le Save de base conserve toutes les lignes chargees.
    if (this._pendingLines == null) data.lines <- pending;
    data.discountBuildDates <- DISCOUNT_BUILD_DATES;
    data.chainBuildPassDates <- CHAIN_BUILD_PASS_DATES;
  }
  return data;
}

function OpexAirCrashStillFundable(owner, line, entry, mailPlanes, liveCount)
{
  local quote = OpexAirCrashQuote(line, owner._catalog);
  return quote != null && quote.crashEngine == entry.crashEngine && quote.planePrice == entry.planePrice
      && quote.profit == entry.profit && quote.revenue == entry.revenue && OpexVehicleSlotAvailable(AIVehicle.VT_AIR, 1)
      && (mailPlanes > 0 || liveCount < OpexAirCadenceCap(line, owner._catalog, owner._lines))
      && OpexAirCadenceSumAllows("" + line.lineId, line.stationA, line.stationB,
                                 entry.crashEngine, owner._lines);
}

function OpexAirSelectReplacement(owner)
{
  // Les achats postaux ne recoivent que la ligne. Une compagnie par VM.
  ::OPEX_SAVE_OWNER <- owner.weakref();
  // Les anciens tickets refleet ne doivent jamais passer au vendeur de vehicules.
  local prefix = "refleet|";
  for (local i = OPEX_AIR_ROLLBACKS.len() - 1; i >= 0; i--) {
    local key = OPEX_AIR_ROLLBACKS[i].pairKey;
    if (key.len() >= prefix.len() && key.slice(0, prefix.len()) == prefix) OPEX_AIR_ROLLBACKS.remove(i);
  }
  // Garder le Save deja selectionne, notamment le registre task_error_guard.
  owner._airSaveBase = owner.Save;
  owner.Save = OpexAirReplacementSave;
}
