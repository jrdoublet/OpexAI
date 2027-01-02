// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

// Seul le ticket de ligne est persistant. Le drapeau evite une seconde
// visite des lignes a chaque tache air_fleet quand rien n'est en attente.
OPEX_AIR_DELIVERY_PENDING <- false;

// Une seule commande en vol pour le remplacement, les navettes et le courrier.
OPEX_BUY_PENDING <- null;
OPEX_AIR_FLEET_ACCOUNT <- null;

// Save entre le paiement et le retour de BuildVehicleWithRefit. La difference
// native exclut aussi un avion identique deja au hangar, meme sans ordres.
// Ne serialiser aucun inventaire, ni retenir arbitrairement le premier venu.
function OpexAirMailIdentifyBuild(build)
{
  local ticket = build.receipt;
  ticket.vehicle = -1;
  local added = AIVehicleList();
  added.RemoveList(build.fleet);
  // Un renouvellement automatique peut aussi changer un numero pendant
  // la commande. Seuls les avions compatibles rendent l'achat ambigu.
  local v = null;
  foreach (id, ignored in added) {
    if (AIVehicle.GetVehicleType(id) != AIVehicle.VT_AIR || !AIVehicle.IsStoppedInDepot(id)
        || AIVehicle.GetLocation(id) != ticket.hangar || AIVehicle.GetEngineType(id) != ticket.engine
        || AIOrder.GetOrderCount(id) != 0 || AIVehicle.GetCapacity(id, ticket.cargo) <= 0) continue;
    if (v != null) return;
    v = id;
  }
  if (v == null) return;
  ticket.unit = AIVehicle.GetUnitNumber(v);
  ticket.vehicle = v;
}

// Une visite interrompue ne peut ni acheter une deuxieme fois ce mois-ci
// ni reserver un droit sans preuve. Seule une commande refusee sur un avion
// identifie justifie une nouvelle tentative de livraison par air_fleet.
function OpexAirMailResumeDelivery(owner, lines, line)
{
  OpexAirMailDropProjection(line);
  local ticket = line.mailDelivery;
  local v = ticket.vehicle;
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
      || !AIVehicle.IsPrimaryVehicle(v) || AIVehicleList_SharedOrders(v).Count() > 1
      || AIVehicle.GetUnitNumber(v) != ticket.unit || AIVehicle.GetEngineType(v) != ticket.engine
      || AIVehicle.GetCapacity(v, ticket.cargo) <= 0 || AIVehicle.GetCapacity(v, line.cargo) != 0
      || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED || ("scrapping" in line && line.scrapping)
      || OpexPurchaseClaimed(owner, lines, line, v, null, true)) return false;
  local listed = false;
  foreach (id in line.mailPlanes) if (id == v) {
    if (listed) return false;
    listed = true;
  }
  local stopped = AIVehicle.IsStoppedInDepot(v);
  local count = AIOrder.GetOrderCount(v);
  local stops = [line.stationA, line.stationB];
  if (count < 0 || count > stops.len() || (!stopped && count != stops.len())
      || (stopped && AIVehicle.GetLocation(v) != ticket.hangar)) return false;
  foreach (i, tile in stops) {
    if (!AIAirport.IsAirportTile(tile) || !AICompany.IsMine(AITile.GetOwner(tile))) return false;
    if (i < count && (!AIOrder.IsGotoStationOrder(v, i) || AIOrder.GetOrderFlags(v, i) != AIOrder.OF_NONE
        || AIStation.GetStationID(AIOrder.GetOrderDestination(v, i)) != AIStation.GetStationID(tile)))
      return false;
  }
  for (local i = count; i < stops.len(); i++)
    if (!AIOrder.AppendOrder(v, stops[i], AIOrder.OF_NONE)) return true;
  // Avant la purge des autres pertes. La somme couvre une nouvelle
  // sauvegarde entre inscription et debit, comme dans OpexAirMailAdd.
  if (!listed) {
    if (ticket.replace) line.rawset("mailPurgeTotal", line.mailPlanes.len() + line.airMailReplace);
    line.mailPlanes.append(v);
    if (ticket.replace) {
      line.airMailReplace--;
      delete line.mailPurgeTotal;
    }
    // Apres un ordre refuse, la cadence du jour a pu etre lue avant
    // le nouvel essai. Un simple nouvel essai de depart ne compte pas.
    OpexAirCadenceSumNote(line, ticket.engine, lines);
  }
  return stopped && !AIVehicle.StartStopVehicle(v);
}

function OpexAirMailRetryDelivery(owner, lines, line)
{
  if (OpexAirMailResumeDelivery(owner, lines, line)) OPEX_AIR_DELIVERY_PENDING = true;
  else delete line.mailDelivery;
}

// Le seul rattachement permis est celui de la livraison en cours.
function OpexPurchaseClaimed(owner, lines, source, v, recipient = null, postal = false)
{
  if (owner._vehiclesToRetire != null && v in owner._vehiclesToRetire) return true;
  foreach (rollback in OPEX_AIR_ROLLBACKS)
    foreach (id in rollback.vehicles) if (id == v) return true;
  foreach (other in lines) {
    if (typeof other != "table") continue;
    local attached = other == source || other == recipient;
    if ((!attached || postal) && "vehicle" in other && other.vehicle == v) return true;
    foreach (key in ["vehicles", "mailPlanes", "scrapVehicles"]) {
      if (attached && key == (postal ? "mailPlanes" : "vehicles")) continue;
      if (!(key in other) || typeof other[key] != "array") continue;
      foreach (id in other[key]) if (id == v) return true;
    }
    foreach (key in ["airDelivery", "feederDelivery", "mailDelivery", "airMailAction"]) {
      if (other == source && (postal ? key == "mailDelivery" :
          (key == "airDelivery" || key == "feederDelivery"))) continue;
      if (key in other && typeof other[key] == "table" && "vehicle" in other[key]
          && other[key].vehicle == v) return true;
    }
  }
  return false;
}

// Recherche unique au demarrage, avant la reparation par les ordres. Ne
// jamais departager deux achats possibles, meme si l'un disparait ensuite.
function OpexIdentifyPurchase(owner, line, ticket, kind)
{
  if (ticket.vehicle != null || !("before" in ticket)) return;
  local found = null;
  local unpaid = "unpaid" in ticket && ticket.unpaid;
  local appeared = false;
  foreach (v, ignored in AIVehicleList()) {
    if (v in ticket.before || !AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != kind) continue;
    appeared = true;
    if (unpaid || !AIVehicle.IsStoppedInDepot(v)
        || AIVehicle.GetLocation(v) != ticket.hangar || AIVehicle.GetEngineType(v) != ticket.engine
        || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED || AIVehicle.GetCapacity(v, line.cargo) <= 0
        || OpexPurchaseClaimed(owner, owner._pendingLines, null, v)) continue;
    if (ticket.shared) {
      if (AIOrder.GetOrderCount(v) != 2 || !AIVehicleList_SharedOrders(ticket.template).HasItem(v)) continue;
    } else if (("copied" in ticket) && ticket.copied && kind == AIVehicle.VT_ROAD) {
      // Save inside CloneVehicle, before the script receives the new ID.
      if (AIOrder.GetOrderCount(v) != 2 || !AIOrder.IsGotoStationOrder(v, 0)
          || !AIOrder.IsGotoStationOrder(v, 1)
          || AIStation.GetStationID(AIOrder.GetOrderDestination(v, 0)) != ticket.source
          || AIStation.GetStationID(AIOrder.GetOrderDestination(v, 1)) != ticket.hub
          || AIOrder.GetOrderFlags(v, 0) != (AIOrder.OF_NON_STOP_INTERMEDIATE | AIOrder.OF_FULL_LOAD_ANY)
          || AIOrder.GetOrderFlags(v, 1) != (AIOrder.OF_TRANSFER | AIOrder.OF_NO_LOAD | AIOrder.OF_NON_STOP_INTERMEDIATE)
          || AIOrder.GetOrderRefit(v, 0) != AICargo.CT_NO_REFIT
          || AIOrder.GetOrderRefit(v, 1) != AICargo.CT_NO_REFIT
          || AIVehicleList_SharedOrders(v).Count() != 1) continue;
    } else if (AIOrder.GetOrderCount(v) != 0) continue;
    if (found != null) { found = null; break; }
    found = v;
  }
  // Neither a debit nor a new vehicle of this type. Unchanged IDs alone
  // would miss a paid vehicle reusing a number. Restore an absolute
  // value so Save can interrupt even the return of the replacement right.
  if (unpaid && !appeared) {
    if (kind == AIVehicle.VT_AIR) {
      line.airCrash.missing = ticket.missing;
      delete line.airDelivery;
    } else delete line.feederDelivery;
    return;
  }
  if (found != null) {
    ticket.unit <- AIVehicle.GetUnitNumber(found);
    ticket.vehicle = found;
  } else {
    OpexDecide("LOAD_PURCHASE", "mode=" + line.mode + " line=" + line.lineId + " action=blocked");
  }
  delete ticket.before;
}

function OpexAirBuyReplacement(line, hangar, engine, template = null)
{
  if ("airDelivery" in line) return { added = 0, reason = "PENDING" };
  if (!MODE_AIR || !OpexModeAllowedByGame("air")) return { added = 0, reason = "MODE" };
  local ticket = { vehicle = null, engine = engine, hangar = hangar,
      shared = template != null, template = template, missing = line.airCrash.missing };
  // Un compteur imbrique masquerait le debit au journal du portefeuille.
  // Le meme projet peut avoir paye un autre appareil avant ce remplacement.
  ::OPEX_BUY_PENDING = { receipt = ticket, fleet = AIVehicleList(),
      costs = OPEX_AIR_FLEET_ACCOUNT != null ? OPEX_AIR_FLEET_ACCOUNT : AIAccounting() };
  if (OPEX_AIR_FLEET_ACCOUNT != null)
    OPEX_BUY_PENDING.spent <- OPEX_AIR_FLEET_ACCOUNT.GetCosts();
  line.airDelivery <- ticket;
  line.airCrash.missing--;
  local v = template != null ? AIVehicle.CloneVehicle(hangar, template, true)
      : AIVehicle.BuildVehicleWithRefit(hangar, engine, line.cargo);
  if (v == null || !AIVehicle.IsValidVehicle(v)) {
    delete line.airDelivery;
    ::OPEX_BUY_PENDING = null;
    return { added = 0, reason = "BUILD" };
  }
  ticket.unit <- AIVehicle.GetUnitNumber(v);
  ticket.vehicle = v;
  ::OPEX_BUY_PENDING = null;
  if ("before" in ticket) delete ticket.before;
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
  line.refleetEngine <- ticket.engine;
  foreach (id in line.vehicles) if (id == v) return;
  if (line.vehicles.len() == 0) line.vehicle <- v;
  line.vehicles.append(v);
}

/* ID rendu ou identifie une fois a la reprise. IsValidVehicle verifie le
 * proprietaire. Comparer les gares, car un ordre peut viser un autre quai
 * de la meme gare. Ne jamais modifier les ordres partages d'un clone. */
function OpexAirResumeDelivery(owner, line, lines)
{
  local ticket = line.airDelivery;
  local v = ticket.vehicle;
  if (v == null) return;
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
      || AIVehicle.GetUnitNumber(v) != ticket.unit || AIVehicle.GetEngineType(v) != ticket.engine
      || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED || (("scrapping" in line) && line.scrapping)) {
    delete line.airDelivery;
    return;
  }
  local stopped = AIVehicle.IsStoppedInDepot(v);
  local count = AIOrder.GetOrderCount(v);
  // An ID and its unit number can both be recycled. Never append to
  // another service's shared orders, even after a second interruption.
  local conflict = AIVehicle.GetCapacity(v, line.cargo) <= 0 ||
      OpexPurchaseClaimed(owner, lines == null ? owner._pendingLines : lines, line, v);
  if (!ticket.shared && count < 2)
    foreach (peer, ignored in AIVehicleList_SharedOrders(v)) if (peer != v) conflict = true;
  if (conflict) {
    delete line.airDelivery;
    return;
  }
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
    if ("mailDelivery" in line) OpexAirMailRetryDelivery(owner, owner._lines, line);
    if (!("airDelivery" in line) || line.airDelivery.vehicle == null) continue;
    OpexAirPickupDropProjection(owner, line);
    OpexAirResumeDelivery(owner, line, owner._lines);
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

function OpexAirPendingUnload(line)
{
  return ("airMailAction" in line)
      && (("unloadOrders" in line.airMailAction) || ("unloadPeer" in line.airMailAction));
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
    if (typeof line != "table" || !("mode" in line)) continue;
    if (line.mode == "road" && "feederDelivery" in line) {
      OpexIdentifyPurchase(owner, line, line.feederDelivery, AIVehicle.VT_ROAD);
      if ("feederDelivery" in line) ::OPEX_FEEDER_DELIVERIES = true;
    }
    if (line.mode != "air") continue;
    if ("mailDelivery" in line || "mailResumeMonth" in line) {
      local now = AIDate.GetCurrentDate();
      local month = AIDate.GetYear(now) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(now);
      if ("mailDelivery" in line) {
        line.rawset("mailResumeMonth", month);
        OpexAirMailRetryDelivery(owner, owner._pendingLines, line);
      }
      if (line.mailResumeMonth == month) AIR_MAIL_STATE.month = month;
      else delete line.mailResumeMonth;
    }
    if ("airDelivery" in line) {
      OpexIdentifyPurchase(owner, line, line.airDelivery, AIVehicle.VT_AIR);
      if ("airDelivery" in line) OpexAirResumeDelivery(owner, line, null);
      if ("airDelivery" in line && line.airDelivery.vehicle != null) OPEX_AIR_DELIVERY_PENDING = true;
    }
    // Avant que la reconciliation des identites efface l'action d'un
    // avion absent et que la purge lui attribue un droit de remplacement.
    if ("airMailAction" in line && line.airMailAction.kind == "selling") {
      local v = line.airMailAction.vehicle;
      if (AIVehicle.IsValidVehicle(v)) line.airMailAction.kind = "sell";
      else {
        OpexAirMailRemove(line.mailPlanes, v);
        OpexAirMailActionClear(line);
      }
    }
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
  local buying = OPEX_BUY_PENDING;
  if (buying != null) {
    // Refaire la difference a chaque Save, meme apres une coupure avant debit.
    if ("postal" in buying) OpexAirMailIdentifyBuild(buying);
    else if (buying.receipt.vehicle == null && buying.fleet != null) {
      if ("costs" in buying && buying.costs != null)
        buying.receipt.unpaid <- buying.costs.GetCosts() == ("spent" in buying ? buying.spent : 0);
      if (!("before" in buying.receipt)) {
        local ids = {};
        foreach (id, ignored in buying.fleet) ids.rawset(id, true);
        buying.receipt.before <- ids;
      }
    }
  }
  local data = this._airSaveBase();
  // Save peut interrompre la reconciliation elle-meme, avant publication de _lines.
  local lines = this._pendingLines != null ? this._pendingLines : this._lines;
  if (SAVE_FULL_STATE) {
    if (this._pendingLines != null) data.lines <- this._pendingLines;
    return data;
  }
  if (typeof lines != "array") return data;
  local pending = [];
  local lot = "airTurnover" in data ? data.airTurnover : null;
  foreach (line in lines) {
    if (typeof line == "table" && "feederDelivery" in line) {
      // A compact save would otherwise lose the recipient of a paid expansion.
      if ("cityExpansionLineId" in line) foreach (target in lines) {
        if (typeof target == "table" && "lineId" in target && target.lineId == line.cityExpansionLineId
            && "purpose" in target && target.purpose == "city_feeder") {
          if (lot == null || !OpexTurnoverKeepLine(lot, target)) pending.append(OpexSaveProjectLine(target));
          break;
        }
      }
      pending.append(OpexSaveProjectLine(line));
    }
    if (lot != null && typeof line == "table" && !("feederDelivery" in line) && OpexTurnoverKeepLine(lot, line)) {
      pending.append(OpexSaveProjectLine(line));
      continue;
    }
    if (typeof line != "table" || !("mode" in line) || line.mode != "air") continue;
    if ((("airCrash" in line) && (line.airCrash.missing > 0 || ("loss" in line.airCrash)))
        || ("airDelivery" in line) || ("mailDelivery" in line)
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
  if (owner._loadedFromSave) {
    // Publier chaque file validee en une fois, avant son premier lecteur.
    if (OPEX_AIR_ROLLBACKS.len() > AIR_QUEUE_LOAD_LIMIT)
      OPEX_AIR_ROLLBACKS = OpexLoadAirRollbacks(OPEX_AIR_ROLLBACKS);
    if (AIR_PICKUP_RELEASE.len() > AIR_QUEUE_LOAD_LIMIT) {
      local valid = [];
      foreach (record in AIR_PICKUP_RELEASE)
        if (OpexAirPickupReleaseValid(record)) valid.append(record);
      AIR_PICKUP_RELEASE = valid;
    }
  }
  // Garder le Save deja selectionne, notamment le registre task_error_guard.
  owner._airSaveBase = owner.Save;
  owner.Save = OpexAirReplacementSave;
}
