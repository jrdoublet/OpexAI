// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Module AIR extrait de builder_air.nut. Suivi des flottes aeriennes et ajout d'avions. */
/* Ajoute un avion a une liaison existante en partageant ses ordres, sans recherche de
 * sites ni nouvelle infrastructure. L'admission et le financement passent par les taches
 * de portefeuille. Les conditions d'observation dependent du mode de croissance de la flotte. */
/* The same forecast gates model selection and the idle cash quote. */
function OpexAirRenewForecast(line)
{
  return ("airMonthlyPax" in line && line.airMonthlyPax > 0) ? line.airMonthlyPax
      : (("monthlyPax" in line) ? line.monthlyPax : 0);
}

/* En mode 1, determiner le meilleur modele d'avion actuellement constructible
 * pour une ligne donnee selon le critere du catalogue aerien (OpexAirEconomics).
 * Retourne l'EngineID retenu, ou null si choix indisponible ou impossible. */
function OpexAirBestEngineForLine(line, catalog)
{
  if (catalog == null || !("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null) {
    return null;
  }
  if (line == null || !("stationA" in line) || !("stationB" in line)) return null;
  if (!AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return null;

  local typeA = AIAirport.GetAirportType(line.stationA);
  local typeB = AIAirport.GetAirportType(line.stationB);
  if (!OpexAirTypeKnown(typeA) || !OpexAirTypeKnown(typeB)) return null;

  local airportType = (typeA == AIAirport.AT_SMALL || typeA == AIAirport.AT_COMMUTER) ? typeA
      : ((typeB == AIAirport.AT_SMALL || typeB == AIAirport.AT_COMMUTER) ? typeB : typeA);

  if (!(airportType in catalog.airPlaneChoicesByAirport)) return null;
  local choices = catalog.airPlaneChoicesByAirport[airportType];
  if (choices == null || choices.len() == 0) return null;

  local distance = ("distance" in line && line.distance > 0) ? line.distance : 0;
  if (distance <= 0) {
    distance = AIMap.DistanceManhattan(line.stationA, line.stationB);
  }
  local cargo = ("cargo" in line) ? line.cargo : catalog.paxCargo;
  /* Demande inconnue : pas de choix, le renfort clone comme avant. */
  local monthlyPax = OpexAirRenewForecast(line);
  if (monthlyPax <= 0) return null;

  local airportTile = ("originA" in line) && AIAirport.IsAirportTile(line.originA)
      ? line.originA : line.stationA;
  local hangar = AIAirport.GetHangarOfAirport(airportTile);
  local hasHangar = AIMap.IsValidTile(hangar) && AIAirport.IsHangarTile(hangar);

  local bestPlaneId = -1;
  local bestEconomics = null;
  /* OpexAirEconomics lit price et maintenance sans condition : aeroports deja payes. */
  local airportObj = { type = airportType, price = 0, maintenance = 0 };

  foreach (plane in choices) {
    if (!AIEngine.IsValidEngine(plane.id) || !AIEngine.IsBuildable(plane.id)) continue;
    if (!OpexAirPlaneInRange(plane, distance)) continue;
    if (!OpexAirAirportAcceptsPlane(typeA, plane.planeType) || !OpexAirAirportAcceptsPlane(typeB, plane.planeType)) continue;
    if (!AIEngine.CanRefitCargo(plane.id, cargo)) continue;
    if (hasHangar && AIVehicle.GetBuildWithRefitCapacity(hangar, plane.id, cargo) <= 0) continue;

    local economics = OpexAirEconomics(catalog, airportObj, plane, distance, monthlyPax, false, 0, 0, 0, 1);
    if (economics == null) continue;

    if (bestEconomics == null || economics.profitAnnual > bestEconomics.profitAnnual ||
        (economics.profitAnnual == bestEconomics.profitAnnual && economics.roi > bestEconomics.roi)) {
      bestEconomics = economics;
      bestPlaneId = plane.id;
    }
  }

  if (bestPlaneId < 0) return null;
  return bestPlaneId;
}

/* OpenTTD 15.3 : script_engine.cpp:128 et vehicle_cmd.cpp:114,120,169-173.
 * Pour un autre cargo, le devis au hangar inclut achat et reamenagement. */
function OpexAirReinforcementCost(line, hangar, engine, price)
{
  if (!("cargo" in line) || line.cargo == AIEngine.GetCargoType(engine)) return price;
  local cost = OpexAirMailTestBuildCost(hangar, engine, line.cargo);
  return cost > 0 ? cost : null;
}

// A failed command or resale can span ticks. Requote the actual fallback
// against the current balance, including any outstanding train commitment.
function OpexAirRetryFunded(line, hangar, engine, price)
{
  if (price <= 0) return false;
  local need = (MAGIC_FIX & 2) != 0 ? OpexAirReinforcementCost(line, hangar, engine, price)
      : OpexEstimFinanceCapital("fleet", price, 0);
  return need != null && OpexAvailableCapital() >= need && MODE_AIR && OpexModeAllowedByGame("air");
}

function OpexAirAddPlane(line, catalog = null, lines = null, forcedEngine = null)
{
  local result = { added = 0, reason = "" };
  if (!("vehicles" in line) || line.vehicles.len() == 0) {
    result.reason = "NOVEH"; return result;
  }
  local airportTile = ("originA" in line) && AIAirport.IsAirportTile(line.originA)
      ? line.originA
      : (AIAirport.IsAirportTile(line.stationA) ? line.stationA : null);
  if (airportTile == null) {
    result.reason = "NOAIR"; return result;
  }
  local hangar = AIAirport.GetHangarOfAirport(airportTile);
  if (!AIMap.IsValidTile(hangar) || !AIAirport.IsHangarTile(hangar)) {
    result.reason = "HANG"; return result;
  }
  local template = null;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR) {
      if (("airMailAction" in line) && line.airMailAction.vehicle == v) continue;
      template = v;
      break;
    }
  }
  if (template == null) { result.reason = "NOLIVE"; return result; }
  local oldEngine = AIVehicle.GetEngineType(template);
  local targetEngine = oldEngine;
  // Un devis compare par modele engage le hangar, meme si le clone coute moins.
  local exact = forcedEngine != null && (GAME_DATA_RULES & 512);
  if (forcedEngine != null && ((!exact && forcedEngine != oldEngine)
      || !AIEngine.IsValidEngine(forcedEngine) || !AIEngine.IsBuildable(forcedEngine))) {
    result.reason = "MARGINAL_ENGINE_STALE"; return result;
  }

  if (exact) {
    targetEngine = forcedEngine;
  } else if (catalog != null && forcedEngine == null) {
    local candidate = OpexAirBestEngineForLine(line, catalog);
    if (candidate != null && candidate != oldEngine && AIEngine.IsBuildable(candidate)) {
      targetEngine = candidate;
    }
  } else if (catalog != null && forcedEngine == oldEngine) {
    /* Avec le bit 2 d'air_review_fix, le devis du prochain avion (recette, entretien,
     * amortissement, ROI et rang du portefeuille) ne chiffre que oldEngine ; le renfort
     * verrouille garde donc ce moteur et laisse le changement de modele au renouvellement. */
    local candidate = (AIR_REVIEW_FIX & 2) != 0 ? null : OpexAirBestEngineForLine(line, catalog);
    if (candidate != null && candidate != oldEngine && AIEngine.IsBuildable(candidate)) {
      local oldPrice = AIEngine.GetPrice(oldEngine);
      local newPrice = AIEngine.GetPrice(candidate);
      local oldPax = AIEngine.GetCapacity(oldEngine);
      local newPax = AIEngine.GetCapacity(candidate);
      local oldSpd = AIEngine.GetMaxSpeed(oldEngine);
      local newSpd = AIEngine.GetMaxSpeed(candidate);
      if (newPax >= oldPax && newSpd >= oldSpd && oldPrice > 0 && newPrice > 0
          && newPrice * 100 <= oldPrice * 125) {
        targetEngine = candidate;
      }
    }
  }

  local price = AIEngine.GetPrice(targetEngine);
  if (price <= 0) { result.reason = "PRICE"; return result; }
  local need;
  /* MAGIC_FIX bit 2 chiffre la commande au hangar, y compris au repli
   * sur l'ancien moteur. Sinon le financement commun s'applique. */
  if ((MAGIC_FIX & 2) != 0) {
    need = OpexAirReinforcementCost(line, hangar, targetEngine, price);
  } else {
    need = OpexEstimFinanceCapital("fleet", price, 0);
  }
  /* Le moteur retenu au hangar peut couter plus que le devis du portefeuille. */
  local money = OpexAvailableCapital();
  if (need == null || money < need) {
    if (!exact && targetEngine != oldEngine) {
      local fallbackPrice = AIEngine.GetPrice(oldEngine);
      if (fallbackPrice > 0) {
        local fallbackNeed;
        if ((MAGIC_FIX & 2) != 0) {
          fallbackNeed = OpexAirReinforcementCost(line, hangar, oldEngine, fallbackPrice);
        } else {
          fallbackNeed = OpexEstimFinanceCapital("fleet", fallbackPrice, 0);
        }
        if (fallbackNeed != null && money >= fallbackNeed) {
          targetEngine = oldEngine;
          price = fallbackPrice;
          need = fallbackNeed;
        }
      }
    }
    if (need == null) { result.reason = "PRICE"; return result; }
    if (money < need) {
      result.reason = "CASH"; return result;
    }
  }

  /* AIR-CADENCE-SUM : l'avion ajoute, au moteur retenu, doit tenir dans le creneau des deux pistes. */
  if (!OpexAirCadenceSumAllows(("lineId" in line) ? ("" + line.lineId) : "?",
      line.stationA, line.stationB, targetEngine, lines)) {
    result.reason = "CADENCE_SUM"; return result;
  }
  /* AIVehicle.IsValidVehicle attend un VehicleID entier, jamais null. */
  if (("airCrash" in line) && line.airCrash.missing > 0) {
    local shared = targetEngine == oldEngine
        && !(line in AIR_PICKUP_ARMED) && AIR_PICKUP_RELEASE.len() == 0;
    local replacement = OpexAirBuyReplacement(line, hangar, targetEngine, shared ? template : null);
    if (replacement.added > 0) OpexAirCadenceSumNote(line, targetEngine, lines);
    return replacement;
  }
  if (!MODE_AIR || !OpexModeAllowedByGame("air")) { result.reason = "MODE"; return result; }
  local extra = -1;
  if ((AIR_PICKUP_ARMED.len() > 0 && (line in AIR_PICKUP_ARMED)) || AIR_PICKUP_RELEASE.len() > 0) {
    // Even an unshared clone would copy the founder's full-load flag.
    extra = OpexAirPickupBuildOrdinary(line, hangar, targetEngine);
    if (extra < 0 && !exact && targetEngine != oldEngine) {
      targetEngine = oldEngine;
      price = AIEngine.GetPrice(oldEngine);
      if (!OpexAirRetryFunded(line, hangar, oldEngine, price)) { result.reason = "CASH"; return result; }
      extra = OpexAirPickupBuildOrdinary(line, hangar, oldEngine);
    }
  } else if (targetEngine == oldEngine) {
    extra = AIVehicle.CloneVehicle(hangar, template, true);
    if (extra == null || !AIVehicle.IsValidVehicle(extra)) {
      local engine = exact ? targetEngine : AIVehicle.GetEngineType(template);
      local cargo = ("cargo" in line) ? line.cargo : 0;
      if (!OpexAirRetryFunded(line, hangar, engine, AIEngine.GetPrice(engine))) { result.reason = "CASH"; return result; }
      extra = AIVehicle.BuildVehicleWithRefit(hangar, engine, cargo);
      if (extra != null && AIVehicle.IsValidVehicle(extra)) {
        if (!AIOrder.ShareOrders(extra, template)) {
          if (AIR_GROW_IDLE) OpexAirRollback(null, null, [extra]);
          else if (AIVehicle.IsStoppedInDepot(extra)) AIVehicle.SellVehicle(extra);
          result.reason = "ORDER"; return result;
        }
      }
    }
  } else {
    local cargo = ("cargo" in line) ? line.cargo : 0;
    extra = AIVehicle.BuildVehicleWithRefit(hangar, targetEngine, cargo);
    if (extra != null && AIVehicle.IsValidVehicle(extra)) {
      if (!AIOrder.ShareOrders(extra, template) && !AIOrder.CopyOrders(extra, template)) {
        if (AIR_GROW_IDLE) OpexAirRollback(null, null, [extra]);
        else if (AIVehicle.IsStoppedInDepot(extra)) AIVehicle.SellVehicle(extra);
        /* L'avion a ete revendu : repli sur le clonage de l'ancien modele. */
        extra = -1;
      }
    }
    if (extra == null || !AIVehicle.IsValidVehicle(extra)) {
      if (exact) { result.reason = "BUILD"; return result; }
      targetEngine = oldEngine;
      price = AIEngine.GetPrice(oldEngine);
      if (!OpexAirRetryFunded(line, hangar, oldEngine, price)) { result.reason = "CASH"; return result; }
      extra = AIVehicle.CloneVehicle(hangar, template, true);
    }
  }

  if (extra == null || !AIVehicle.IsValidVehicle(extra)) {
    result.reason = "CLONE|" + AIError.GetLastError();
    return result;
  }
  if (!AIVehicle.StartStopVehicle(extra)) {
    if (AIR_GROW_IDLE) OpexAirRollback(null, null, [extra]);
    else if (AIVehicle.IsStoppedInDepot(extra)) AIVehicle.SellVehicle(extra);
    result.reason = "START"; return result;
  }
  line.vehicles.append(extra);
  OpexAirCadenceSumNote(line, targetEngine, lines);
  if (catalog != null && ("paxCargo" in catalog) && catalog.paxCargo >= 0
      && !(targetEngine in OPEX_AIR_ENGINE_CAP_OBSERVED)) {
    local obsPax = AIVehicle.GetCapacity(extra, catalog.paxCargo);
    local obsMail = (("mailCargo" in catalog) && catalog.mailCargo >= 0)
        ? AIVehicle.GetCapacity(extra, catalog.mailCargo) : 0;
    if (obsPax > 0 && obsMail >= 0) {
      OPEX_AIR_ENGINE_CAP_OBSERVED.rawset(targetEngine, { pax = obsPax, mail = obsMail });
      if ("airport" in line) {
        local rev = (line.airport in OPEX_AIR_CAT_AIRPORT_LEARN_REV)
            ? OPEX_AIR_CAT_AIRPORT_LEARN_REV[line.airport] : 0;
        OPEX_AIR_CAT_AIRPORT_LEARN_REV.rawset(line.airport, rev + 1);
      }
    }
  }
  if (targetEngine != oldEngine) {
    line.refleetEngine = targetEngine;
    if (DECISION_LOG) OpexDecide("V252_ENGINE", "action=reinforce line=" + (("lineId" in line) ? line.lineId : -1)
                 + " old_engine=" + oldEngine + " new_engine=" + targetEngine + " price=" + price
                 + " reason=reinforce");
  }
  result.added = 1;
  result.reason = "OK";
  return result;
}

function OpexAirLastGrowthLost(line)
{
  return ("airGrowthSampleCount" in line) && line.airGrowthSampleCount > 0
      && ("lastExtraPlaneProfit" in line) && line.lastExtraPlaneProfit <= 0;
}

/* Valeur nette annuelle en GBP de l'achat d'un avion supplementaire.
 * Le modele physique chiffre la perte de trafic du reste du reseau au passage de n a n+1 avions.
 * Une marge observee sur un palier precedent n'est pas celle du prochain.
 * Sur une ligne isolee, le modele physique permet une nouvelle comparaison.
 * Sur un hub sans estimation physique a jour, refuser car le modele simplifie
 * ne connait pas le manque a gagner des autres lignes de ce hub. */
function OpexAirMarginalNextPlane(line, catalog, have, neighbours)
{
  if (line == null || catalog == null || have <= 0 || !("vehicles" in line)
      || line.vehicles == null || !("cargo" in line)) return null;
  local template = null;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR) {
      template = v; break;
    }
  }
  if (template == null) return null;
  local engineId = AIVehicle.GetEngineType(template);
  /* Le devis de renfort porte sur le moteur de la flotte en place. */
  if (!AIEngine.IsValidEngine(engineId) || !AIEngine.IsBuildable(engineId)) return null;
  local price = AIEngine.GetPrice(engineId);
  if (price <= 0) return null;
  /* Une observation du dernier renfort deficitaire constitue un veto. */
  if (OpexAirLastGrowthLost(line))
    return null;

  if (("extraPlaneQuoteFleetSize" in line) && line.extraPlaneQuoteFleetSize == have
      && ("airGrowthSampleCount" in line) && line.airGrowthSampleCount == 0
      && ("extraPlaneProfit" in line) && ("extraPlaneRevenue" in line)
      && ("extraPlaneRunningCost" in line) && ("extraPlaneDepreciation" in line)) {
    local dR = line.extraPlaneRevenue;
    local dE = line.extraPlaneRunningCost;
    local dA = line.extraPlaneDepreciation;
    if (("estimMarginalBaseVehicles" in line)
        && line.estimMarginalBaseVehicles == have
        && ("estimMarginalRawRevenue" in line)
        && ("estimMarginalRunning" in line) && ("estimMarginalAmort" in line)) {
      dR = (line.estimMarginalRawRevenue.tofloat() * ESTIM_K_R.air).tointeger();
      dE = line.estimMarginalRunning;
      dA = line.estimMarginalAmort;
    }
    /* Save/Load arrondit les floats top-level separement : reconstruire le
     * profit depuis les trois composantes sauvegardees reste exact pour le
     * classement, meme si l'ancien champ extraPlaneProfit differait d'1 GBP. */
    local dP = dR - dE - dA;
    if (dP <= 0 || dR <= 0 || dE < 0 || dA < 0) return null;
    return { revenue = dR, running = dE, amort = dA, profit = dP,
             price = price, engine = engineId, baseVehicles = have, source = "air_trip_model" };
  }
  if (neighbours > 0) return null;
  local monthlyPax = ("airMonthlyPax" in line && line.airMonthlyPax > 0)
      ? line.airMonthlyPax : (("monthlyPax" in line && line.monthlyPax > 0) ? line.monthlyPax : 0);
  if (monthlyPax <= 0 || !("stationA" in line) || !("stationB" in line)
      || !AIAirport.IsAirportTile(line.stationA) || !AIAirport.IsAirportTile(line.stationB)) return null;
  local typeA = AIAirport.GetAirportType(line.stationA);
  local typeB = AIAirport.GetAirportType(line.stationB);
  if (!OpexAirTypeKnown(typeA) || !OpexAirTypeKnown(typeB)) return null;
  local airportType = (typeA == AIAirport.AT_SMALL || typeA == AIAirport.AT_COMMUTER)
      ? typeA : ((typeB == AIAirport.AT_SMALL || typeB == AIAirport.AT_COMMUTER)
          ? typeB : typeA);
  if (!("airPlaneChoicesByAirport" in catalog) || catalog.airPlaneChoicesByAirport == null
      || !(airportType in catalog.airPlaneChoicesByAirport)) return null;
  local plane = null;
  foreach (choice in catalog.airPlaneChoicesByAirport[airportType]) {
    if (choice.id == engineId) { plane = choice; break; }
  }
  if (plane == null) return null;
  local distance = ("distance" in line && line.distance > 0) ? line.distance
      : AIMap.DistanceManhattan(line.stationA, line.stationB);
  if (distance <= 0 || !OpexAirPlaneInRange(plane, distance)) return null;
  local airport = { type = airportType, price = 0, maintenance = 0 };
  local before = OpexAirEconomics(catalog, airport, plane, distance,
      monthlyPax, false, 0, 0, 0, have);
  local after = OpexAirEconomics(catalog, airport, plane, distance,
      monthlyPax, false, 0, 0, 0, have + 1);
  if (before == null || after == null) return null;
  local dR = after.revenueAnnual - before.revenueAnnual;
  local dE = after.runningAnnual - before.runningAnnual;
  local dA = after.amortAnnual - before.amortAnnual;
  dR = (dR.tofloat() * ESTIM_K_R.air).tointeger();
  local dP = dR - dE - dA;
  if (dR <= 0 || dP <= 0 || dE < 0 || dA < 0) return null;
  return { revenue = dR, running = dE, amort = dA, profit = dP,
           price = price, engine = engineId, baseVehicles = have, source = "physical" };
}

function OpexAirHubNeighbourCount(line, routesIndex)
{
  if (line == null || routesIndex == null) return 0;
  local a = OpexAirLineStationId(line, 0);
  local b = OpexAirLineStationId(line, 1);
  local count = 0;
  if (a in routesIndex) count += routesIndex[a] - 1;
  if (b != a && (b in routesIndex)) count += routesIndex[b] - 1;
  return count > 0 ? count : 0;
}

// UpdateStationRating (OpenTTD 15.3, station_cmd.cpp).
// The attainable rating assumes the top pickup tier (130 points). All other
// terms belong to this aircraft and station. The model caps rated stock at waiting/2.
function OpexAirPickupTargetPct(station, cargo, plane, now)
{
  local age = AIDate.GetYear(now) - AIDate.GetYear(now - AIVehicle.GetAge(plane));
  local agePoints = age < 1 ? 33 : (age < 2 ? 20 : (age < 3 ? 10 : 0));
  local points = 130 + agePoints + OpexAirSpeedRatingPoints({ id = AIVehicle.GetEngineType(plane) })
      + OpexAirStockRatingPoints(AIStation.GetCargoWaiting(station, cargo) / 2)
      + OpexAirStatueRatingPoints({ id = AIStation.GetNearestTown(station) });
  return (min(255, points) * 101) >> 8; // ToPercent8, the unit of GetCargoRating.
}

function OpexAirPickupOrderStation(v, order)
{
  if (!AIOrder.IsGotoStationOrder(v, order)) return -1;
  local dest = AIOrder.GetOrderDestination(v, order);
  return AIMap.IsValidTile(dest) ? AIStation.GetStationID(dest) : -1;
}

function OpexAirPickupLoading(v, order)
{
  return AIVehicle.GetState(v) == AIVehicle.VS_AT_STATION
      && AIOrder.IsCurrentOrderPartOfOrderList(v)
      && AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) == order;
}

function OpexAirPickupLineHasVehicle(line, vehicle)
{
  foreach (v in line.vehicles) if (v == vehicle) return true;
  return false;
}

// Actual station orders also see a neighbouring service absent from a minimal save.
function OpexAirPickupEndFree(line, station)
{
  foreach (v, unused in AIVehicleList_Station(station, AIVehicle.VT_AIR)) {
    if (!OpexAirPickupLineHasVehicle(line, v)) return false;
  }
  return true;
}

// New lines normally append. Restore may arrive out of order. Use the reserved
// station (unique among holds) to break ties if a save reused a lineId.
function OpexAirPickupArm(owner, line)
{
  local i = AIR_PICKUP_ORDER.len();
  while (i > 0) {
    local prev = AIR_PICKUP_ORDER[i - 1];
    if (prev.lineId < line.lineId) break;
    if (prev.lineId == line.lineId && prev.airPickup.stations[prev.airPickup.order]
        < line.airPickup.stations[line.airPickup.order]) break;
    i--;
  }
  AIR_PICKUP_ARMED.rawset(line, owner);
  AIR_PICKUP_ORDER.insert(i, line);
}

function OpexAirPickupDisarm(line)
{
  foreach (i, armed in AIR_PICKUP_ORDER) {
    if (armed != line) continue;
    AIR_PICKUP_ORDER.remove(i);
    break;
  }
  delete AIR_PICKUP_ARMED[line];
}

function OpexAirPickupReserved(station)
{
  foreach (other in AIR_PICKUP_ORDER) {
    local pickup = other.airPickup;
    if (pickup.stations[pickup.order] == station) return true;
  }
  return false;
}

function OpexAirPickupOrdinaryOrders(plane, line)
{
  return AIOrder.AppendOrder(plane, line.stationA, AIOrder.OF_NONE)
      && AIOrder.AppendOrder(plane, line.stationB, AIOrder.OF_NONE);
}

function OpexAirPickupBuildOrdinary(line, hangar, engine)
{
  local plane = AIVehicle.BuildVehicleWithRefit(hangar, engine, line.cargo);
  if (plane == null || !AIVehicle.IsValidVehicle(plane)) return -1;
  if (OpexAirPickupOrdinaryOrders(plane, line)) return plane;
  if (AIR_GROW_IDLE) OpexAirRollback(null, null, [plane]);
  else AIVehicle.SellVehicle(plane);
  return -1;
}

function OpexAirPickupLog(line, pickup, action)
{
  if (DECISION_LOG) OpexDecide("AIR_PICKUP_EARLY", "line=" + line.lineId
      + " end=" + (pickup.order == 0 ? "A" : "B")
      + " waiting_a=" + AIStation.GetCargoWaiting(pickup.stations[0], line.cargo)
      + " waiting_b=" + AIStation.GetCargoWaiting(pickup.stations[1], line.cargo)
      + " rating=" + AIStation.GetCargoRating(pickup.stations[pickup.order], line.cargo)
      + " action=" + action);
}

function OpexAirPickupDropProjection(owner, line)
{
  OpexSaveProjectionDrop(owner, line);
  if (owner._saveProjectionPrev != null && (line in owner._saveProjectionPrev))
    delete owner._saveProjectionPrev[line];
}

// Locate the station even if deleting the opposite stop shifted its order index.
function OpexAirPickupClear(line)
{
  local pickup = line.airPickup;
  local station = pickup.stations[pickup.order];
  pickup.clearing <- true;
  local vehicles = [pickup.plane];
  // Engine autorenew transfers the orders to a new vehicle ID. This can
  // precede the inventory event, including while a compact save is pending.
  if (!AIVehicle.IsValidVehicle(pickup.plane)
      || OpexAirPickupOrderStation(pickup.plane, pickup.order) != station
      || !OpexAirPickupLineHasVehicle(line, pickup.plane)) {
    local opposite = 1 - pickup.order;
    foreach (v, unused in AIVehicleList_Station(station, AIVehicle.VT_AIR)) {
      if (OpexAirPickupOrderStation(v, opposite) == pickup.stations[opposite])
        vehicles.append(v);
    }
  }
  foreach (v in vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
    for (local order = 0; order < AIOrder.GetOrderCount(v); order++) {
      if (OpexAirPickupOrderStation(v, order) != station
          || AIOrder.GetOrderFlags(v, order) != AIOrder.OF_FULL_LOAD_ANY) continue;
      if (!AIOrder.SetOrderFlags(v, order, AIOrder.OF_NONE)) return false;
      OpexAirPickupLog(line, pickup, "clear");
    }
  }
  // Rejoin the original group only if its two ordinary orders still match.
  if (("peer" in pickup) && OpexAirPickupLineHasVehicle(line, pickup.plane)
      && OpexAirPickupLineHasVehicle(line, pickup.peer) && AIVehicle.IsValidVehicle(pickup.peer)
      && AIVehicle.IsValidVehicle(pickup.plane)) {
    local match = true;
    foreach (v in [pickup.plane, pickup.peer]) {
      if (AIOrder.GetOrderCount(v) != pickup.stations.len()) match = false;
      foreach (order, st in pickup.stations) {
        if (OpexAirPickupOrderStation(v, order) != st
            || AIOrder.GetOrderFlags(v, order) != AIOrder.OF_NONE) match = false;
      }
    }
    if (match) AIOrder.ShareOrders(pickup.plane, pickup.peer);
  }
  if (line in AIR_PICKUP_ARMED) {
    OpexAirPickupDropProjection(AIR_PICKUP_ARMED[line], line);
    OpexAirPickupDisarm(line);
  }
  delete line.airPickup;
  return true;
}

function OpexAirPickupSet(owner, line, plane, buildPlan)
{
  if (AIR_PICKUP_RELEASE.len() > 0 || (line in AIR_PICKUP_ARMED)) return;
  local stations = [OpexAirLineStationId(line, 0), OpexAirLineStationId(line, 1)];
  if (stations[0] == stations[1]) return;
  // The same flags select STATION_NEW in OpexBuildAirRoute.
  local reused = [("reuseA" in buildPlan) && buildPlan.reuseA, ("reuseB" in buildPlan) && buildPlan.reuseB];
  local now = AIDate.GetCurrentDate();
  local oneWay = OpexAirProbePhysicalOneWay(line, AIVehicle.GetEngineType(plane));
  if (oneWay <= 0.0) return;
  foreach (order, st in stations) {
    if (reused[order] || !AIStation.IsValidStation(st) || AIStation.GetCargoRating(st, line.cargo) != -1
        || OpexAirPickupReserved(st) || OpexAirPickupOrderStation(plane, order) != st
        || AIOrder.GetOrderFlags(plane, order) != AIOrder.OF_NONE
        || !OpexAirPickupEndFree(line, st)) continue;
    // Before the first rating the engine starts at INITIAL_STATION_RATING (175).
    if (((175 * 101) >> 8) >= OpexAirPickupTargetPct(st, line.cargo, plane, now)) continue;

    // Game dates are integral. elapsed > floor(oneWay) iff elapsed > oneWay.
    local pickup = { plane = plane, order = order, stations = stations, clearing = false,
        waitDays = oneWay.tointeger(), deadline = -1 };
    foreach (v, unused in AIVehicleList_SharedOrders(plane)) {
      if (v == plane) continue;
      if (!AIOrder.CopyOrders(plane, v)) return;
      pickup.peer <- v;
      break;
    }
    line.airPickup <- pickup;
    OpexAirPickupArm(owner, line);
    OpexAirPickupDropProjection(owner, line);
    // CopyOrders is a game command and can advance the date before we resume.
    if (AIStation.GetCargoRating(st, line.cargo) == -1
        && AIOrder.SetOrderFlags(plane, order, AIOrder.OF_FULL_LOAD_ANY)) {
      OpexAirPickupLog(line, pickup, "set");
      return;
    }
    if (!OpexAirPickupClear(line)) return;
  }
}

function OpexAirPickupStep(now)
{
  local release = [];
  foreach (line in AIR_PICKUP_ORDER) {
    local pickup = line.airPickup;
    local v = pickup.plane, order = pickup.order, st = pickup.stations[order];
    if (pickup.clearing || !AIVehicle.IsValidVehicle(v) || !OpexAirPickupLineHasVehicle(line, v)
        || OpexAirPickupOrderStation(v, order) != st || AIOrder.GetOrderFlags(v, order) != AIOrder.OF_FULL_LOAD_ANY
        || !OpexAirPickupEndFree(line, st)
        || AIStation.GetCargoRating(st, line.cargo) >= OpexAirPickupTargetPct(st, line.cargo, v, now)) {
      release.append(line);
    } else if (OpexAirPickupLoading(v, order)) {
      if (pickup.deadline < 0) pickup.deadline = now + pickup.waitDays;
      if (now > pickup.deadline) release.append(line);
    } else {
      pickup.deadline = -1;
    }
  }
  foreach (line in release) OpexAirPickupClear(line);
}

/* Terminaux de la machine a etats de chaque type (OpenTTD airport_movement.h), repris tels quels
 * par AAAHogEx (ai/AAAHogEx-115/air.nut airportTraits). 0 : pas de terminal d'avion (heliports). */
function OpexAirportTerminals(airportType)
{
  switch (airportType) {
    case AIAirport.AT_SMALL: return 2;
    case AIAirport.AT_COMMUTER: return 3;
    case AIAirport.AT_LARGE: return 3;
    case AIAirport.AT_METROPOLITAN: return 3;
    case AIAirport.AT_INTERNATIONAL: return 6;
    case AIAirport.AT_INTERCON: return 8;
  }
  return 0;
}

function OpexAirObserveCrashEarnings(owner, line, profit, revenue, planes)
{
  local perPlaneProfit = profit / planes;
  local perPlaneRevenue = revenue / planes;
  if ("airCrash" in line) {
    line.airCrash.profit = perPlaneProfit;
    line.airCrash.revenue = perPlaneRevenue;
    return;
  }
  line.airCrash <- { missing = 0, profit = perPlaneProfit, revenue = perPlaneRevenue };
  foreach (cache in [owner._saveProjection, owner._saveProjectionPrev]) {
    if (cache != null && (line in cache)) cache[line].airCrash <- line.airCrash;
  }
}

/* Le droit et l'ID forment une seule ecriture. Une sauvegarde entre le retrait
 * du vehicule et le recalcul rejoue la meme valeur absolue. */
function OpexAirFinishLoss(owner, line, vehicle)
{
  OpexAirPickupDropProjection(owner, line);
  if (("airCrash" in line) && ("loss" in line.airCrash))
    line.airCrash.missing = line.airCrash.loss.missing;
  OpexAirMailRemove(line.vehicles, vehicle);
  local live = OpexAirMailLivePax(line);
  line.vehCount <- live.len();
  line.trains <- live.len();
  if (("vehicle" in line) && line.vehicle == vehicle)
    line.vehicle = live.len() > 0 ? live[0] : AIVehicle.VEHICLE_INVALID;
  if (("airCrash" in line) && ("loss" in line.airCrash)) delete line.airCrash.loss;
}

function OpexAirRecordCrash(owner, line, vehicle)
{
  if ((("scrapping" in line) && line.scrapping) || !("vehicles" in line) || line.vehicles == null
      || (AIVehicle.IsValidVehicle(vehicle) && AIVehicle.GetState(vehicle) != AIVehicle.VS_CRASHED)) return;
  foreach (id in line.vehicles) {
    if (id != vehicle) continue;
    OpexAirPickupDropProjection(owner, line);
    if (!("airCrash" in line) && ("lastProfit" in line) && line.lastProfit > 0
        && ("lastRevenue" in line) && ("vehCount" in line) && line.vehCount > 0)
      OpexAirObserveCrashEarnings(owner, line, line.lastProfit, line.lastRevenue, line.vehCount);
    if (("airCrash" in line) && line.airCrash.profit > 0 && !("loss" in line.airCrash))
      line.airCrash.loss <- { vehicle = vehicle, missing = line.airCrash.missing + 1 };
    OpexAirFinishLoss(owner, line, vehicle);
    return;
  }
}

function OpexAirCrashQuote(line, catalog)
{
  if (!("airCrash" in line) || line.airCrash.missing <= 0 || (("scrapping" in line) && line.scrapping)
      || line.airCrash.profit <= 0 || !AIAirport.IsAirportTile(line.stationA)
      || !AIAirport.IsAirportTile(line.stationB)) return null;
  local engine = ("refleetEngine" in line) ? line.refleetEngine : -1;
  if (!AIEngine.IsBuildable(engine)) engine = OpexAirBestEngineForLine(line, catalog);
  if (engine == null) return null;
  local hangar = AIAirport.GetHangarOfAirport(line.stationA);
  if (!AIAirport.IsHangarTile(hangar)
      || AIVehicle.GetBuildWithRefitCapacity(hangar, engine, line.cargo) <= 0) return null;
  local price = OpexAirReinforcementCost(line, hangar, engine, AIEngine.GetPrice(engine));
  if (price == null || price <= 0) return null;
  local profit = line.airCrash.revenue - AIEngine.GetRunningCost(engine)
      - price / OpexAirPlaneLifeYears({ id = engine });
  if (profit <= 0) return null;
  return { line = line, want = 1, baseVehicles = line.vehCount, crashEngine = engine,
      planePrice = price, profit = profit, revenue = line.airCrash.revenue };
}

/* Bit 8. Le premier janvier apres ouverture ne couvre qu'une fraction
 * d'annee. Le rapport suivant ecrase normalement la prevision, meme a perte.
 * _lastReportYear et year survivent au chargement. */
function OpexAirRecordCrashChecked(owner, line, vehicle)
{
  if (("year" in line) && owner._lastReportYear < line.year + 2
      && ("predTrains" in line) && line.predTrains > 0
      && ("predRevenue" in line) && ("predicted" in line)
      && ("vehicles" in line) && line.vehicles != null
      && !(("scrapping" in line) && line.scrapping)
      && (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetState(vehicle) == AIVehicle.VS_CRASHED)) {
    foreach (id in line.vehicles) {
      if (id != vehicle) continue;
      OpexAirObserveCrashEarnings(owner, line, line.predicted, line.predRevenue, line.predTrains);
      break;
    }
  }
  OpexAirRecordCrashBeforeChecked(owner, line, vehicle);
}

/* Garder le devis et sa revalidation avant achat. Ne pas memoriser le
 * moteur de repli avant la livraison, ni modifier la ligne dans le devis. */
function OpexAirCrashQuoteChecked(line, catalog)
{
  if (!("airCrash" in line) || line.airCrash.missing <= 0
      || (("scrapping" in line) && line.scrapping)) return null;
  local offer = line, engine = ("refleetEngine" in line) ? line.refleetEngine : -1;
  foreach (tile in [line.stationA, line.stationB]) {
    if (!AIAirport.IsAirportTile(tile) || AIStation.IsAirportClosed(AIStation.GetStationID(tile))) {
      if (DECISION_LOG) OpexDecide("CRASH_REFUSE", "line=" + line.lineId + " reason=airport");
      return null;
    }
    if (offer == line && AIEngine.IsBuildable(engine)
        && !OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(tile), AIEngine.GetPlaneType(engine))) {
      offer = clone line;
      offer.refleetEngine = -1;
    }
  }
  local quote = OpexAirCrashQuoteBeforeChecked(offer, catalog);
  if (quote != null) quote.line = line;
  else if (DECISION_LOG) OpexDecide("CRASH_REFUSE", "line=" + line.lineId + " reason=quote");
  return quote;
}
