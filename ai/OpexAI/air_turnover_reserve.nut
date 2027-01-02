// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
function OpexTurnoverLimit()
{
  if (!AIGameSettings.IsValid("vehicle.max_aircraft")
      || AIGameSettings.IsDisabledVehicleType(AIVehicle.VT_AIR)) return -1;
  return AIGameSettings.GetValue("vehicle.max_aircraft");
}

function OpexTurnoverRoom()
{
  local limit = OpexTurnoverLimit();
  if (limit <= 0) return -1;
  return limit - AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, AIVehicle.VT_AIR);
}

// Meme profit par avion que pour la vente. La depense initiale est deja
// dans le delai de retour de la campagne, donc pas de second amortissement.
// Exclure les modeles vendus, puis comparer les moyennes sans arrondi.
function OpexTurnoverAccept(raw, running, slots, engine)
{
  local market = OpexTurnoverPrice();
  if (market == null) return true;
  local st = AIR_TURNOVER;
  return slots > 0 && !(engine in st.sold) && st.slots > 0
      && OpexAirTurnoverNet(market, raw, running) * st.slots >= st.profit * slots;
}

// La marge du modele physique conserve le brut, perte des voisins deduite.
// Pour le calcul a la volee, retirer le facteur ordinaire avant de recaler.
function OpexTurnoverMarginAccepted(line, have, source, revenue, running, engine)
{
  if (source == "air_trip_model" && ("estimMarginalBaseVehicles" in line)
      && line.estimMarginalBaseVehicles == have && ("estimMarginalRawRevenue" in line))
    return OpexTurnoverAccept(line.estimMarginalRawRevenue, running, 1, engine);
  return ESTIM_K_R.air > 0 && OpexTurnoverAccept((revenue / ESTIM_K_R.air).tointeger(), running, 1, engine);
}

function OpexTurnoverMargin(line, catalog, have, neighbours)
{
  local margin = OpexAirMarginBeforeTurnover(line, catalog, have, neighbours);
  if (margin == null || OpexTurnoverPrice() == null) return margin;
  return OpexTurnoverMarginAccepted(line, have, margin.source, margin.revenue, margin.running, margin.engine)
      ? margin : null;
}

// Les deux revues du courrier eprouvent chaque appareil avant classement.
// Une recette nulle rend le devis non rentable sans masquer un autre modele.
function OpexTurnoverMail(line, engine, capacity, mail, residualA, residualB, cache)
{
  local raw = OpexAirMailRevenueBeforeTurnover(line, engine, capacity, mail, residualA, residualB, cache);
  if (line.airMailReplace > 0 || OpexTurnoverPrice() == null) return raw;
  return OpexTurnoverAccept(raw, AIEngine.GetRunningCost(engine), 1, engine) ? raw : 0;
}

// Le portefeuille peut contenir des devis anterieurs a la campagne.
// Chiffrer les avions de l'ouverture, pas la flotte cible du classement.
function OpexTurnoverProjectAccepted(project)
{
  if (project == null || (project.mode != "air" && project.mode != "fleet")) return true;
  local plan = project.payload;
  if (plan == null) return false;
  if (project.mode == "fleet") {
    if ("crashEngine" in plan) return true;
    return ("marginalFleetSize" in plan) && plan.line != null && OpexTurnoverMarginAccepted(plan.line,
        plan.marginalFleetSize, plan.marginalAirSource, plan.marginalRevenueGain, plan.marginalRunningCost, plan.marginalAircraftEngine);
  }
  local eco = plan.economics;
  return eco != null && ("rawRevenueAnnual" in eco) && ("rawCannibalLossAnnual" in eco)
      && OpexTurnoverAccept(eco.rawRevenueAnnual - eco.rawCannibalLossAnnual, eco.runningAnnual, plan.planes, plan.plane.id);
}

function OpexTurnoverSelect(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  // Comme air_full_rest, filtrer la liste de travail avant le top K.
  if (realSelection && OpexTurnoverPrice() != null) {
    for (local i = alternatives.len() - 1; i >= 0; i--) {
      if (!OpexTurnoverProjectAccepted(alternatives[i])) alternatives.remove(i);
    }
  }
  return OpexProjectSelectAffordableBeforeTurnover(alternatives, capitalBudget, limit, realSelection, abandonedPairs);
}

// Une selection anterieure peut deja etre financee. La flotte revoit sa
// marge au paiement dans _tryBuildFleetProject. Faire de meme a l'ouverture.
function OpexTurnoverBuild(year, project, rank, builtCount, passDiscards, anchor, yy)
{
  if (OpexTurnoverPrice() != null && !OpexTurnoverProjectAccepted(project))
    return { outcome = "rejected", discards = passDiscards };
  return this._tryBuildAirProjectBeforeTurnover(year, project, rank, builtCount, passDiscards, anchor, yy);
}

// Retirer les navettes avec leur ligne. La passe des navettes de centre ne
// cherche jamais la mere, et un bus qui s'en sert garde l'aeroport debout.
function OpexTurnoverSellFeeders(owner, line)
{
  for (local j = 0; j < owner._lines.len(); j++) {
    local bus = owner._lines[j];
    if (!("parentAirLineId" in bus) || bus.parentAirLineId != line.lineId
        || !("purpose" in bus) || bus.purpose != "city_feeder"
        || ("turnoverFeeder" in bus && bus.scrapping)) continue;
    bus.rawset("turnoverFeeder", true);
    OpexDropFleetProjection(owner, bus);
    if ("_saveBeforeWeak" in owner && !("_opcodeTriggerScrapBeforeReviewed" in owner) && !bus.scrapping)
      bus.scrapVehicles = clone bus.vehicles;
    owner._triggerScrapLine(bus, "air_cap_turnover");
  }
}

// Save peut couper le declenchement avant scrapping ou avant les navettes.
function OpexTurnoverRestoreSales()
{
  this._reconcileBeforeTurnover();
  foreach (line in this._lines) {
    if (!("turnoverScrap" in line)) continue;
    if (line.scrapping) OpexTurnoverSellFeeders(this, line);
    else {
      delete line.turnoverScrap;
      OpexDropFleetProjection(this, line);
    }
  }
}

function OpexTurnoverScrap(owner, line, limit = null)
{
  // Le retrait des ordres peut suspendre ou echouer. Ne publier la vente
  // qu'une fois l'avion libere. En cas d'echec la veille reprendra le retrait.
  if (("airPickup" in line) && !OpexAirPickupClear(line)) return false;
  if (limit != null && OpexTurnoverLimit() != limit) return false;
  // Sans le bit 4 de save_review_fix, la fonction historique annonce
  // scrapping avant de publier les numeros. Une fin de budget suffit pour
  // qu'une sauvegarde se glisse entre les deux. La cotation a deja valide
  // les deux flottes. Le declencheur refait ensuite ses controles usuels.
  if (!("_opcodeTriggerScrapBeforeReviewed" in owner)) {
    local ids = clone line.vehicles;
    if ("mailPlanes" in line && line.mailPlanes != null) ids.extend(line.mailPlanes);
    line.scrapVehicles = ids;
  }
  line.rawset("turnoverScrap", true);
  OpexDropFleetProjection(owner, line);
  owner._triggerScrapLine(line, "air_cap_turnover");
  if (!line.scrapping) {
    delete line.turnoverScrap;
    OpexDropFleetProjection(owner, line);
    return false;
  }
  OpexTurnoverSellFeeders(owner, line);
  return true;
}

/* _scrapDeadLines appelle cette methode juste avant chaque retrait, en
 * ordre decroissant. Seule la derniere ligne d'un hub le rend. Le ticket
 * persiste avant le retrait, y compris si Save les separe. La file normale
 * recontrole le proprietaire, les lignes et les usagers physiques avant de
 * deposer les aeroports, puis invalide le cache des villes desservies. */
function OpexTurnoverPrepareRemoval(i)
{
  local line = this._lines[i];
  if ("turnoverScrap" in line && line.scrapping && line.scrapVehicles.len() == 0) {
    OpexTurnoverSellFeeders(this, line);
    local airports = [];
    foreach (tile in [line.stationA, line.stationB]) {
      if (!AIAirport.IsAirportTile(tile) || OpexAirRecoveryOwnsAirport(tile)) continue;
      local shared = false;
      foreach (other in this._lines) {
        if (other != line && (other.stationA == tile || other.stationB == tile)) {
          shared = true;
          break;
        }
      }
      if (!shared) airports.append(tile);
    }
    if (airports.len() > 0) {
      OPEX_AIR_ROLLBACKS.append({ version = 1, vehicles = [], airports = airports, pairKey = "", nextDate = 0 });
      if (LARGE_MAP_SITE_CACHE) OPEX_AIR_ROLLBACK_REVISION++;
      OpexAirInvalidateSiteValidity();
    }
  }
  this._prepareSaveRemovalBeforeTurnover(i);
}

function OpexTurnoverReserveInstall()
{
  if ("OpexAirMarginBeforeTurnover" in this) return;
  ::OpexAirMarginBeforeTurnover <- OpexAirMarginalNextPlane;
  ::OpexAirMarginalNextPlane = OpexTurnoverMargin;
  ::OpexAirMailRevenueBeforeTurnover <- OpexAirMailRevenue;
  ::OpexAirMailRevenue = OpexTurnoverMail;
  ::OpexProjectSelectAffordableBeforeTurnover <- OpexProjectSelectAffordable;
  ::OpexProjectSelectAffordable = OpexTurnoverSelect;
  OpexAI._tryBuildAirProjectBeforeTurnover <- OpexAI._tryBuildAirProject;
  OpexAI._tryBuildAirProject <- OpexTurnoverBuild;
  OpexAI._prepareSaveRemovalBeforeTurnover <- OpexAI._prepareSaveRemoval;
  OpexAI._prepareSaveRemoval <- OpexTurnoverPrepareRemoval;
}
