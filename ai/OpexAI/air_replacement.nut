// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Aucun inventaire du hangar. Le droit partage avec les projections de Save
 * est consomme avant la seule commande d'achat, meme si elle ne rend pas d'ID. */
function OpexAirBuyReplacement(line, hangar, engine, template = null, legacy = false)
{
  if (legacy) line.needsRefleet = false;
  else line.airCrash.missing--;
  local v = template != null ? AIVehicle.CloneVehicle(hangar, template, true)
      : AIVehicle.BuildVehicleWithRefit(hangar, engine, line.cargo);
  if (v == null || !AIVehicle.IsValidVehicle(v)) return { added = 0, reason = "BUILD" };
  if (template == null && !OpexAirPickupOrdinaryOrders(v, line)) return { added = 0, reason = "ORDER" };
  if (!AIVehicle.StartStopVehicle(v)) return { added = 0, reason = "START" };
  if (legacy) line.vehicles <- ("vehicles" in line) && line.vehicles != null ? OpexAirMailLivePax(line) : [];
  if (line.vehicles.len() == 0) line.vehicle <- v;
  line.vehicles.append(v);
  line.refleetEngine <- engine;
  return { added = 1, reason = "OK" };
}

function OpexAirBuyFleetUnit(owner, line, entry, locked)
{
  if (!("crashEngine" in entry))
    return OpexAirAddPlane(line, owner._catalog, owner._lines, locked);
  OpexAirPickupDropProjection(owner, line);
  local result = OpexAirBuyReplacement(line, AIAirport.GetHangarOfAirport(line.stationA), entry.crashEngine);
  if (result.added > 0) {
    OpexAirCadenceSumNote(line, entry.crashEngine, owner._lines);
    if (DECISION_LOG || C52_CRASH_LOG)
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
  if (price <= 0 || AICompany.GetBankBalance(AICompany.COMPANY_SELF) < price) return { added = 0 };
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
  if (typeof owner._reloadC69BuildDates == "array") C69_BUILD_DATES = owner._reloadC69BuildDates;
  if (typeof owner._reloadC75PassDates == "array") C75_PASS_DATES = owner._reloadC75PassDates;
}

function OpexAirRecoverReplacements(owner)
{
  OpexAirRestoreDates(owner);
  if (typeof owner._pendingLines != "array") return;
  foreach (line in owner._pendingLines) {
    if (typeof line != "table" || !("mode" in line) || line.mode != "air") continue;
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
        || (("needsRefleet" in line) && line.needsRefleet)
        || ("airScrapUnload" in line) || OpexAirPendingUnload(line))
      pending.append(OpexSaveProjectLine(line));
  }
  if (pending.len() > 0) {
    // Avant publication, le Save de base conserve toutes les lignes chargees.
    if (this._pendingLines == null) data.lines <- pending;
    data.c69BuildDates <- C69_BUILD_DATES;
    data.c75PassDates <- C75_PASS_DATES;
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

OpexAirOrdinaryPaxWant <- OpexAirMailPaxWant;
function OpexAirPaxWantAfterCrash(line, catalog, routesIndex)
{
  if (("airCrash" in line) && line.airCrash.missing > 0) {
    local quote = OpexAirCrashQuote(line, catalog);
    if (quote != null) return { count = 1, price = quote.planePrice, have = quote.baseVehicles };
  }
  return OpexAirOrdinaryPaxWant(line, catalog, routesIndex);
}

OpexAirOrdinaryLineHealth <- OpexUpdateAirLineHealth;
function OpexAirCrashLineHealth(line, year, anchor, profit)
{
  if (line.vehCount > 0) OpexAirObserveCrashEarnings(this, line, profit, line.lastRevenue, line.vehCount);
  OpexAirOrdinaryLineHealth(line, year, anchor, profit);
}

/* Une VM neuve par compagnie et par chargement. Aucun appel de commande a travers call/acall/pcall. */
function OpexAirConfigureReplacement()
{
  OpexAI.Start <- OpexAirStart;
  OpexAI._reconcileAfterLoad <- OpexAirReconcileReplacements;
  OpexAI._onVehicleCrashed <- OpexAirCrashEvent;
  OpexAI._resizeAirFleets <- OpexAirResizeAfterCrash;
  OpexAI._tryBuildFleetProject <- OpexAirBuildFleetAfterCrash;
  ::OpexProjectFromFleet = OpexAirCrashProject;
  ::OpexAirMailPaxWant = OpexAirPaxWantAfterCrash;
  ::OpexUpdateAirLineHealth = OpexAirCrashLineHealth;
  OpexAI._triggerScrapLine <- OpexAirTriggerScrapUnload;
  OpexAI._scrapDeadLines <- OpexAirScrapWithUnload;
  OpexAI._dispatchV252AirEngineRefresh <- OpexAirRefreshDuringUnload;
  ::OpexReviewReconcileAfterLoad = OpexAirReviewReconcileAfterLoad;
  ::OpexAirMailAdvance = OpexAirUnloadAdvance;
  ::OpexAirMailAbort = OpexAirUnloadAbort;
  ::OpexAirMailActionClear = OpexAirUnloadActionClear;
  ::OpexAirAddPlane = OpexAirAddPlaneSelected;
}

function OpexAirSelectReplacement(owner)
{
  // Les anciens tickets refleet ne doivent jamais passer au vendeur R19.
  local prefix = "refleet|";
  for (local i = OPEX_AIR_ROLLBACKS.len() - 1; i >= 0; i--) {
    local key = OPEX_AIR_ROLLBACKS[i].pairKey;
    if (key.len() >= prefix.len() && key.slice(0, prefix.len()) == prefix) OPEX_AIR_ROLLBACKS.remove(i);
  }
  // Garder le Save deja selectionne, notamment le registre task_error_guard.
  owner._airSaveBase = owner.Save;
  owner.Save = OpexAirReplacementSave;
}
