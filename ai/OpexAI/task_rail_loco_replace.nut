// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V257 : file reactive rail privee, round-robin O(1) sur les lignes.
 * Sans interrupteur propre : _runOrchestratorTick evite l'appel pendant une transaction
 * rail longue ou lorsque le travail V284 concurrent est occupe.
 * Les deltas de dechargement sont une borne observee, PAS un compteur exhaustif.
 * Physique et cadence : helpers catalogue/economie existants uniquement. */

function OpexLocoReplaceBuildSpec(engine, cargo, wagon)
{
  local weight = AIEngine.GetWeight(engine);
  local capacity = AIEngine.GetCapacity(engine);
  local cargoWeight = wagon ? AICargo.GetWeight(cargo, capacity) : 0;
  if (wagon && AICargo.IsFreight(cargo)) cargoWeight *= AIGameSettings.GetValue("vehicle.freight_trains");
  return {
    id = engine, speed = AIEngine.GetMaxSpeed(engine), power = AIEngine.GetPower(engine),
    weight = weight, tractiveEffort = AIEngine.GetMaxTractiveEffort(engine),
    price = AIEngine.GetPrice(engine), runningCost = AIEngine.GetRunningCost(engine),
    ageYears = AIEngine.GetMaxAge(engine) / 365, capacity = capacity,
    fullWeight = weight + cargoWeight
  };
}

/* train_cmd.cpp:184-188 : cached_max_speed est le min des vitesses non nulles.
 * Un wagon ne compte que si vehicle.wagon_speed_limits est actif ; une vitesse
 * 0 signifie " pas de plafond ", pas un min a zero. economy.cpp:1747-1764
 * copie ensuite ce cache dans last_speed, tronque a un uint8. GetMaxSpeed rail
 * est deja cette unite (engine.cpp:360, km-ish/h), avant le plafond.
 * OpexRailCruiseSpeed ignore aussi le 0, mais c'est une vitesse de trajet :
 * elle ne plaque pas a 255 et ne lit pas le reglage. */
function OpexLocoReplaceWagonSpeedLimit()
{
  if (!AIGameSettings.IsValid("vehicle.wagon_speed_limits")) return false;
  return AIGameSettings.GetValue("vehicle.wagon_speed_limits") != 0;
}

function OpexLocoReplaceConsistSpeed(loco, wagon, wagonLimits)
{
  local speed = loco.speed;
  if (wagonLimits && wagon != null && wagon.speed > 0 && wagon.speed < speed) speed = wagon.speed;
  if (speed > 255) speed = 255;
  if (speed < 0) speed = 0;
  return speed;
}

/* station_cmd.cpp:4048-4049 : rating += (last_speed - 85) >> 2 si last_speed >= 85.
 * OpexC121SpeedRatingPoints est ce meme terme APRES conversion avion
 * (plane_speed, puis * 10 / 128). L'appeler avec une vitesse rail fausserait
 * les points. OpexStationRatingForHeadway ne fait varier que le ramassage
 * d'une ligne neuve et ecraserait la note observee. */
function OpexLocoReplaceSpeedPoints(lastSpeed)
{
  if (lastSpeed > 255) lastSpeed = 255;
  if (lastSpeed <= 85) return 0;
  return (lastSpeed - 85) >> 2;
}

/* Note prevue = note observee (octet, via l'inverse deja livre) + ecart de
 * points de vitesse. MoveGoodsToStation, gare seule (station_cmd.cpp:4629-4632)
 * puis UpdateStationWaiting (station_cmd.cpp:4411, amount >>= 8) :
 * production captee = production * (note + 1) / 256. La demande observee est
 * deja cette part. Le ratio (note_prevue + 1) / (note_observee + 1) reutilise
 * OpexC121StationAllocatedMonthly, cas sans concurrent. note 0 exclut la gare
 * (station_cmd.cpp:4584). Meme vitesse : la demande observee, sans derivee. */
function OpexLocoReplaceCapturedMonthly(monthly, ratingPercent, serviceSpeed, planSpeed)
{
  if (monthly <= 0 || ratingPercent < 0) return monthly;
  if (planSpeed == serviceSpeed) return monthly;
  local observed = OpexAirRatingPctToByteMid(ratingPercent);
  local predicted = observed + OpexLocoReplaceSpeedPoints(planSpeed) - OpexLocoReplaceSpeedPoints(serviceSpeed);
  if (predicted < 0) predicted = 0;
  if (predicted > 255) predicted = 255;
  if (predicted <= 0) return 0;
  if (observed <= 0) return monthly;
  local observedShare = OpexAirStationAllocMonthly(1.0, observed, null);
  local predictedShare = OpexAirStationAllocMonthly(1.0, predicted, null);
  if (observedShare <= 0) return monthly;
  return monthly.tofloat() * predictedShare / observedShare;
}

/* V257 demande non censuree : l'industrie est la source du flux, non la
 * quantite que l'ancienne petite rame a effectivement livree. Une rame a
 * quai donne une perspective de ramassage d'au moins 75 %, sans promettre
 * davantage que la production mensuelle reelle. Meme division par le nombre
 * de rames que le modele observe, pour ne pas multiplier la production. */
function OpexLocoReplaceRawDemand(line, vehicles, rating, fallback)
{
  if (line.kind != "freight" || vehicles == null || vehicles.len() == 0) return fallback;
  local industry = -1;
  if ("srcIndustry" in line) industry = line.srcIndustry;
  else if ("originA" in line) industry = AIIndustry.GetIndustryID(line.originA);
  if (!AIIndustry.IsValidIndustry(industry)) return fallback;
  local production = AIIndustry.GetLastMonthProduction(industry, line.cargo);
  if (production <= 0) return fallback;
  local predictedRating = rating;
  local sourceStation = AIStation.GetStationID(line.stationA);
  if (AIStation.IsValidStation(sourceStation)) {
    foreach (vehicle in vehicles) {
      if (!AIVehicle.IsValidVehicle(vehicle)) continue;
      if (AIVehicle.IsStoppedInDepot(vehicle)) continue;
      if (AIStation.GetStationID(AIVehicle.GetLocation(vehicle)) == sourceStation) {
        if (predictedRating < 75) predictedRating = 75;
        break;
      }
    }
  }
  if (predictedRating < 0) return fallback;
  if (predictedRating > 100) predictedRating = 100;
  return production.tofloat() * predictedRating / (100.0 * vehicles.len());
}

/* Cash-flow annuel d'UNE rame, sans amortissement : le remboursement compte deja
 * l'achat net. monthly est le flux capte observe. Chaque plan le recale sur
 * sa propre note de vitesse avant de plafonner le transport. */
function OpexLocoReplaceEvalPlan(line, loco, wagon, wagons, monthly, rating, serviceSpeed, wagonLimits)
{
  local distance = ("routeDistance" in line) ? line.routeDistance : line.distance;
  local speed = OpexRailEffectiveSpeed(loco, wagon, wagons, distance);
  if (speed <= 0 || monthly <= 0) return null;
  local captured = OpexLocoReplaceCapturedMonthly(monthly, rating, serviceSpeed, OpexLocoReplaceConsistSpeed(loco, wagon, wagonLimits));
  if (captured <= 0) return null;
  local days = distance.tofloat() / (0.036 * speed);
  if (days < 1) days = 1;
  local dwell = OpexRailStationDwellDays(wagon);
  local trips = OpexLoadedTripsPerMonth(days + dwell, 2 * days + dwell, line.kind == "pax");
  local capacity = wagons * wagon.capacity;
  local carried = capacity * trips;
  /* Le plafond est la demande de CE plan. Deux plans de meme last_speed
   * gardent le meme plafond : leur ecart de recette ne vient plus que du
   * trajet. Un plan plus lent perd des points de note, donc du fret remis,
   * meme s'il saturait l'ancienne demande. Les wagons vanilla ont une classe
   * de cout courant nulle, donc leur nombre ne change pas l'entretien. */
  if (carried > captured) carried = captured;
  local revenue = 12 * carried * AICargo.GetCargoIncome(line.cargo, line.distance, OpexCeilDiv(days, 1));
  return { loco = loco, wagon = wagon, wagons = wagons, revenue = revenue,
           running = loco.runningCost + wagons * wagon.runningCost,
           price = loco.price + wagons * wagon.price, speed = speed, days = days };
}

/* ESTIM-1 : meme modele de trafic avant/apres remplacement, recettes corrigees
 * via k_R rail, entretien reel des deux compositions et amortissement net du
 * nouveau vehicule sur sa duree utile. Aucun horizon de retour sur achat. */
function OpexEstimLocoReplaceProject(current, target, oldVehicle, sale, line)
{
  if (current == null || target == null || sale == null || line == null
      || current.revenue <= 0) return null;
  local years = AIEngine.GetMaxAge(target.loco.id).tofloat() / 365.0;
  if (years <= 0) return null;
  local netPrice = target.price - sale;
  if (netPrice < 0) netPrice = 0;
  return OpexEstimVProject("rail", target.revenue - current.revenue,
      target.running - AIVehicle.GetRunningCost(oldVehicle),
      netPrice / years, netPrice, -1, null, line.distance);
}

function OpexLocoReplaceLogReview(line, current, best, gain, cost, decision, reason, profit = 0, waiting = 0, rating = -1, load = 0, delivered = 0)
{
  if (DECISION_LOG) OpexDecide("V257_REVIEW", "line=" + line.lineId + " current=" + current
      + " best=" + best + " gain=" + gain + " cost=" + cost + " decision=" + decision
      + " reason=" + reason + " line_profit=" + profit + " waiting=" + waiting
      + " rating=" + rating + " load=" + load + " delivered_lower_bound=" + delivered);
}

/* GetCurrentValue(tete) exclut les wagons en API 15.3. Avant le depot,
 * cette valeur donne seulement une borne prudente du prix net. Au depot,
 * simuler la vente de TOUTE la rame fournit sa vraie recette de revente.
 * L'accounting local absorbe les couts simules sans toucher au caller. */
function OpexLocoReplaceSaleValue(vehicle)
{
  if (!AIVehicle.IsStoppedInDepot(vehicle)) return AIVehicle.GetCurrentValue(vehicle);
  local accounting = AIAccounting();
  local test = AITestMode();
  if (!AIVehicle.SellVehicle(vehicle)) return null;
  return -accounting.GetCosts();
}

function OpexLocoReplaceDiscardTrain(owner, vehicle)
{
  if (!AIVehicle.IsValidVehicle(vehicle)) return;
  if (AIVehicle.IsStoppedInDepot(vehicle) && AIVehicle.SellVehicle(vehicle)) return;
  /* Une commande refusee conserve une identite suivie. lineId=-1 empeche le
   * retireur de reinserer un wagon libre ou une rame incomplete dans la ligne. */
  if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
  owner._vehiclesToRetire.rawset(vehicle, { lineId = -1,
    startedDate = AIDate.GetCurrentDate(), lastSendDate = AIDate.GetCurrentDate(), attempts = 1 });
}

function OpexAI::_locoReplaceReactiveStep()
{
  /* Le format court ne conserve pas les lignes : aucune transaction de flotte
   * n'y est ouverte. Le defaut save_full_state=1 reste intact. */
  if (!SAVE_FULL_STATE) return;
  local mark = OpexOpsMeasureBegin();
  local span = PROBE_SPAN_TRACE ? OpexSpanBegin("task.v257_rail_refresh") : null;
  if (this._locoReplaceStates == null) this._locoReplaceStates = {};
  if (this._locoReplaceCache == null) this._locoReplaceCache = {};
  if (this._catalog != null) {
    local revision = this._getLayerRevision("engines.rail");
    if (this._locoReplaceCatalog != this._catalog.railLocos || this._locoReplaceEngineRevision != revision) {
      /* Invalidation O(1), aucune boucle sur les lignes lors d'un evenement.
       * Le premier catalogue apres Load reconstruit les caches sans effacer la cadence. */
      local changed = this._locoReplaceCatalog != null
          || (this._locoReplaceEngineRevision >= 0 && this._locoReplaceEngineRevision != revision);
      this._locoReplaceCatalog = this._catalog.railLocos;
      this._locoReplaceEngineRevision = revision;
      this._locoReplaceCache = {};
      if (changed) {
        this._locoReplaceCursor = 0;
        this._locoReplacePriorityRemaining = this._lines != null ? this._lines.len() : 0;
      }
    }
  }
  if (this._locoReplacePending != null) {
    this._locoReplaceStep();
  } else if (this._lines != null && this._lines.len() > 0 && this._catalog != null) {
    if (this._locoReplaceCursor < 0 || this._locoReplaceCursor >= this._lines.len()) this._locoReplaceCursor = 0;
    local line = this._lines[this._locoReplaceCursor++];
    local force = this._locoReplacePriorityRemaining > 0;
    if (force) this._locoReplacePriorityRemaining--;
    if (line != null && ("mode" in line) && line.mode == "rail"
        && (!("scrapping" in line) || !line.scrapping)) {
      if (!(line.lineId in this._locoReplaceStates)) {
        this._locoReplaceStates.rawset(line.lineId, {
          since = AIDate.GetCurrentDate(), nextDate = -1, delivered = 0, loads = {},
          annualDelivered = 0, annualDays = 0
        });
      }
      /* v233l_loop_service bit 2 : ordre d'entretien de la boucle, repasse a chaque
       * tour du curseur pour les trains ajoutes depuis (croissance, renouvellement). */
      OpexLongGoodsUpdateLoopServiceOrders(line);
      this._locoReplaceReviewLine(line, this._locoReplaceStates[line.lineId], AIDate.GetCurrentDate(), force);
    }
  }
  local ops = OpexOpsMeasureEnd(mark);
  if (span != null) OpexSpanEnd(span);
  if (DECISION_LOG) OpexDecide("V257_OPS", "ops=" + ops + " cursor=" + this._locoReplaceCursor);
}

/* Meilleur couple pour UNE rame en service. La note prevue depend de sa
 * last_speed : le cache inclut donc la note observee et cette vitesse.
 * Deux rames de vitesses differentes ne partagent pas le meme choix. */
function OpexLocoReplaceFindBest(owner, line, monthly, rating, serviceSpeed, railType, wagonLimits)
{
  if (owner._locoReplaceCache == null) owner._locoReplaceCache = {};
  local cached = (line.lineId in owner._locoReplaceCache) ? owner._locoReplaceCache[line.lineId] : null;
  if (cached != null && cached.monthly == monthly && cached.railType == railType
      && cached.platformLength == line.platformLength && cached.rating == rating
      && cached.serviceSpeed == serviceSpeed && cached.wagonLimits == wagonLimits) {
    return cached.target;
  }
  local best = null;
  local locos = [];
  local wagons = [];
  local engines = AIEngineList(AIVehicle.VT_RAIL);
  /* OPCODE-AILIST L4 : predicats API natifs sur la liste deja construite.
   * Le departage metier est inchange ; la parite d'ordre a ete observee sur
   * les moteurs de 36 appels, suivie du banc economique neutre 20x10. */
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  engines.Valuate(AIEngine.CanRunOnRail, railType);
  engines.KeepValue(1);
  for (local engine = engines.Begin(); !engines.IsEnd(); engine = engines.Next()) {
    /* GetCapacity vaut -1, jamais 0, si aucune partie ne porte de cargo
     * (OpenTTD 15.3 ScriptEngine::GetCapacity). == 0 excluait toute locomotive. */
    if (AIEngine.IsWagon(engine)) {
      if (AIEngine.GetCargoType(engine) == line.cargo && AIEngine.GetCapacity(engine) > 0)
        wagons.append(OpexLocoReplaceBuildSpec(engine, line.cargo, true));
    } else if (AIEngine.HasPowerOnRail(engine, railType) && AIEngine.GetCapacity(engine) <= 0 && AIEngine.GetPower(engine) > 0
               && AIEngine.GetMaxSpeed(engine) > 0 && AIEngine.GetMaxTractiveEffort(engine) > 0) {
      locos.append(OpexLocoReplaceBuildSpec(engine, line.cargo, false));
    }
  }
  local length = line.platformLength;
  local maxLength = AIGameSettings.GetValue("vehicle.max_train_length");
  if (maxLength < length) length = maxLength;
  foreach (loco in locos) {
    foreach (wagon in wagons) {
      for (local number = 1; number <= OpexRailNominalMaxWagons(length); number++) {
        local plan = OpexLocoReplaceEvalPlan(line, loco, wagon, number, monthly, rating, serviceSpeed, wagonLimits);
        if (plan == null) continue;
        if (best == null || plan.revenue - plan.running > best.revenue - best.running
            || (plan.revenue - plan.running == best.revenue - best.running
                && (number * wagon.capacity > best.wagons * best.wagon.capacity
                    || (number * wagon.capacity == best.wagons * best.wagon.capacity && plan.price < best.price)))) best = plan;
      }
    }
  }
  owner._locoReplaceCache.rawset(line.lineId, { target = best, monthly = monthly,
      railType = railType, platformLength = line.platformLength, rating = rating,
      serviceSpeed = serviceSpeed, wagonLimits = wagonLimits });
  return best;
}

function OpexAI::_locoReplaceReviewLine(line, state, date, force)
{
  /* V257 ne sait pas revoir ces rames (RAIL-GROW, rame mixte). */
  if ((("railFill" in line) && line.railFill)
      || (("wagons2" in line) && line.wagons2 > 0)) {
    OpexRailLocoSwapReview(this, line, state, date, force);
    return;
  }
  if (!("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0) return;
  if (!("depot" in line) || !AIRail.IsRailDepotTile(line.depot)) return;
  if (this._railExpansion != null) return;
  local stationA = AIStation.GetStationID(line.stationA);
  local stationB = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(stationA) || !AIStation.IsValidStation(stationB)) return;
  local waiting = AIStation.GetCargoWaiting(stationA, line.cargo);
  local rating = AIStation.GetCargoRating(stationA, line.cargo);
  if (line.kind == "pax") {
    waiting += AIStation.GetCargoWaiting(stationB, line.cargo);
    local ratingB = AIStation.GetCargoRating(stationB, line.cargo);
    if (ratingB < rating) rating = ratingB;
  }
  local load = 0;
  local lineProfit = 0;
  local count = 0;
  local liveLoads = {};
  foreach (vehicle in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle)) continue;
    count++;
    lineProfit += AIVehicle.GetProfitLastYear(vehicle);
    local amount = AIVehicle.GetCargoLoad(vehicle, line.cargo);
    load += amount;
    /* Ne compter que la baisse constatee a une gare payee ; pas une disparition
     * de vehicule ni un transfert au depot. Les livraisons manquees restent inconnues. */
    local atStation = AIStation.GetStationID(AIVehicle.GetLocation(vehicle));
    if ((vehicle in state.loads) && state.loads[vehicle] > amount
        && (atStation == stationB || (line.kind == "pax" && atStation == stationA))) {
      state.delivered += state.loads[vehicle] - amount;
    }
    liveLoads.rawset(vehicle, amount);
  }
  state.loads = liveLoads;
  local year = AIDate.GetYear(date);
  local elapsed = date - state.since;
  if (elapsed >= AIDate.GetDate(year + 1, 1, 1) - AIDate.GetDate(year, 1, 1)) {
    state.annualDelivered = state.delivered;
    state.annualDays = elapsed;
    state.delivered = 0;
    state.since = date;
  }
  if (count == 0 || (!force && date < state.nextDate)) return;
  /* Un an d'observation et une annee civile pleine pour le profit de chaque train.
   * L'absence de preuve ne devient jamais une demande nulle rentable par convention. */
  if (state.annualDays <= 0 || state.annualDelivered <= 0 || rating < 0) {
    OpexLocoReplaceLogReview(line, -1, -1, 0, 0, "keep", "observation", lineProfit, waiting, rating, load, state.annualDelivered);
    OpexRailLocoSwapReview(this, line, state, date, force);
    return;
  }
  state.nextDate = AIDate.GetDate(year + 1, AIDate.GetMonth(date), 1) + AIDate.GetDayOfMonth(date) - 1;
  local railType = AIRail.GetRailType(line.depot);
  /* Stock en attente amorti sur un an, jamais considere comme un flux mensuel.
   * La moyenne mesuree et le stock sont partages entre les rames de la ligne. */
  local monthly = (state.annualDelivered * 365.0 / state.annualDays + waiting) / (12 * count);
  monthly = OpexLocoReplaceRawDemand(line, line.vehicles, rating, monthly);
  local selected = null;
  local selectedVehicle = -1;
  local selectedGain = 0;
  local selectedScore = 0;
  local selectedCost = 0;
  local selectedCurrent = -1;
  local currentYearStart = AIDate.GetDate(year - 1, 1, 1);
  /* Le choix depend de la last_speed de la rame en service. Une composition
   * non modelisable (automotrice, rame mixte, trop courte) garde l'ancien
   * catalogue non recale, seulement pour le journal. */
  local wagonLimits = OpexLocoReplaceWagonSpeedLimit();
  local catalogueLogged = false;
  foreach (vehicle in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(vehicle)) continue;
    if (this._vehiclesToRetire != null && (vehicle in this._vehiclesToRetire)) continue;
    local currentEngine = AIVehicle.GetEngineType(vehicle);
    local number = AIVehicle.GetNumWagons(vehicle) - 1; // API 15.3 inclut la locomotive.
    local wagonEngine = -1;
    local homogeneous = false;
    if (number >= 1) {
      wagonEngine = AIVehicle.GetWagonEngineType(vehicle, 1);
      homogeneous = true;
      for (local index = 1; index <= number; index++) {
        if (AIVehicle.GetWagonEngineType(vehicle, index) != wagonEngine) homogeneous = false;
      }
    }
    local serviceLoco = null;
    local serviceWagon = null;
    local serviceSpeed = 0;
    local planRating = -1;
    if (number >= 1 && homogeneous && AIEngine.GetCapacity(currentEngine) <= 0
        && AIEngine.IsWagon(wagonEngine) && AIEngine.GetCargoType(wagonEngine) == line.cargo) {
      serviceLoco = OpexLocoReplaceBuildSpec(currentEngine, line.cargo, false);
      serviceWagon = OpexLocoReplaceBuildSpec(wagonEngine, line.cargo, true);
      serviceSpeed = OpexLocoReplaceConsistSpeed(serviceLoco, serviceWagon, wagonLimits);
      planRating = rating;
    }
    local best = OpexLocoReplaceFindBest(this, line, monthly, planRating, serviceSpeed, railType, wagonLimits);
    if (best == null) {
      /* Une autre rame de la ligne peut encore avoir un plan. Ne pas effacer
       * un remplacement deja retenu en sortant de la boucle. */
      if (!catalogueLogged) {
        OpexLocoReplaceLogReview(line, -1, -1, 0, 0, "keep", "catalogue", lineProfit, waiting, rating, load, state.delivered);
        catalogueLogged = true;
      }
      continue;
    }
    if (date - AIVehicle.GetAge(vehicle) > currentYearStart) {
      OpexLocoReplaceLogReview(line, currentEngine, best.loco.id, 0, 0, "keep", "partial_profit_year");
      continue;
    }
    if (AIEngine.GetCapacity(currentEngine) > 0) continue; // automotrices : modele dedie necessaire.
    if (number < 1) continue;
    if (!homogeneous || !AIEngine.IsWagon(wagonEngine) || AIEngine.GetCargoType(wagonEngine) != line.cargo) continue;
    if (currentEngine == best.loco.id && number == best.wagons && wagonEngine == best.wagon.id) {
      OpexLocoReplaceLogReview(line, currentEngine, best.loco.id, 0, 0, "keep", "current_best");
      continue;
    }
    local current = OpexLocoReplaceEvalPlan(line, serviceLoco, serviceWagon, number, monthly, planRating, serviceSpeed, wagonLimits);
    if (current == null || current.revenue <= 0) continue;
    /* Ecarter une rame sans recette reelle avant de comparer les plans. */
    local realRevenue = AIVehicle.GetProfitLastYear(vehicle) + AIVehicle.GetRunningCost(vehicle);
    if (realRevenue <= 0) continue;
    local sale = OpexLocoReplaceSaleValue(vehicle);
    if (sale == null) continue;
    local cost = best.price - sale;
    local estimProject = OpexEstimLocoReplaceProject(current, best, vehicle, sale, line);
    if (estimProject == null) continue;
    OpexEstimVLog("V257", line.lineId, estimProject);
    local gain = estimProject.deltaP;
    local pays = gain > 0 && estimProject.score > 0;
    OpexLocoReplaceLogReview(line, currentEngine, best.loco.id, gain, cost, pays ? "replace" : "keep",
        pays ? "payback" : "payback_failed", lineProfit, waiting, rating, load, state.annualDelivered);
    if (pays && (selected == null || estimProject.score > selectedScore)) {
      selected = best; selectedVehicle = vehicle; selectedGain = gain;
      selectedCost = cost; selectedCurrent = currentEngine;
      selectedScore = estimProject.score;
    }
  }
  if (selected != null) {
    /* Le depot atteint decide du depot de reconstruction, pas le premier depot
     * de la ligne : important pour les deux voies independantes. */
    this._locoReplacePending = { lineId = line.lineId, vehicle = selectedVehicle,
      engine = selected.loco.id, wagon = selected.wagon.id, wagons = selected.wagons,
      gain = selectedGain.tointeger(), cost = selectedCost, current = selectedCurrent,
      deadline = state.nextDate, newVehicle = -1, phase = "depot",
      order = AIOrder.ResolveOrderPosition(selectedVehicle, AIOrder.ORDER_CURRENT),
      lineProfit = lineProfit, waiting = waiting, rating = rating, load = load,
      delivered = state.annualDelivered };
    this._locoReplacePendingLine = line;
    /* 15.3 Vehicle::SendToDepot renvoie une erreur si la rame est deja arretee
     * au depot. La transaction continue au passage suivant. Tout autre echec
     * est journalise ; l'ancienne rame n'est pas vendue. */
    local loopSend = OpexLocoReplaceSendAsks(line)
        && !AIVehicle.IsStoppedInDepot(selectedVehicle);
    local loopOutcome = loopSend ? OpexLocoReplaceLoopSend(line, selectedVehicle, state.nextDate - date) : "";
    if (loopOutcome == "deferred") {
      this._locoReplacePending.loopDeferred <- 1;
      this._locoReplacePending.loopTry <- date;
    }
    if (loopSend ? loopOutcome == "failed"
        : (!AIVehicle.IsStoppedInDepot(selectedVehicle) && !AIVehicle.SendVehicleToDepot(selectedVehicle))) {
      OpexLocoReplaceLogReview(line, selectedCurrent, selected.loco.id, selectedGain, selectedCost, "keep",
          "depot_send_failed", lineProfit, waiting, rating, load, state.annualDelivered);
      this._locoReplacePending = null; this._locoReplacePendingLine = null;
    }
  } else {
    // V257 already checked the due date and advanced it for the next review.
    OpexRailLocoSwapReview(this, line, state, date, true);
  }
}

/* v233l_loop_service bit 1 (porte B integ7_gateB_rail_50x10_p2_20261202, classe C) :
 * SendVehicleToDepot laisse OpenTTD prendre le depot le plus proche, demi-tour compris.
 * Sur une boucle a sens unique, ce depot peut n'etre joignable ou ne sortir qu'a
 * contresens (17/421, 515222/366, 442018/1098 perdus). L'envoi n'est garde que si le
 * depot vise est un depot de la boucle ; sinon il est annule (second appel) et retente
 * plus tard. Rend "sent", "deferred" ou "failed". */
function OpexLocoReplaceLoopSend(line, vehicle, daysLeft, from = "v257")
{
  if (!AIVehicle.SendVehicleToDepot(vehicle)) return "failed";
  local target = AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT)
      ? AIOrder.GetOrderDestination(vehicle, AIOrder.ORDER_CURRENT) : -1;
  local accepted = OpexLongGoodsIsLoopDepot(line, target);
  if (!accepted) AIVehicle.SendVehicleToDepot(vehicle); // deuxieme appel : annule l'envoi.
  if (DECISION_LOG)
    OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=send vehicle=" + vehicle
        + " target=" + target + " accepted=" + (accepted ? 1 : 0) + " days_left=" + daysLeft);
  return accepted ? "sent" : "deferred";
}

// Lignes dont l'envoi au depot passe par cette fonction (rail_platform_fix bit 1 : toutes).
OpexLocoReplaceSendAsks <- OpexLongGoodsIsLoopLine;

/* Relance d'une ancienne rame arretee au depot (resume, depot_recheck, echec de la
 * reconstruction, Load). Bit 1 : depuis un depot de boucle, elle repart vers la gare
 * en aval de ce depot, jamais sur un ordre qu'elle n'atteindrait qu'a contresens. Changement
 * d'ordre refuse : faux, elle reste au depot et la transaction la relance au passage suivant.
 * last : plus rien ne la relancerait (echeance passee, etat non sauvegarde), elle repart sur
 * l'ordre qu'elle a. */
function OpexLocoReplaceRestartTrain(line, vehicle, last = false)
{
  if (OpexLongGoodsIsLoopLine(line)) {
    local depot = AIVehicle.GetLocation(vehicle);
    local order = OpexRailLoopDownstreamOrder(line, vehicle, depot);
    local here = AIOrder.ResolveOrderPosition(vehicle, AIOrder.ORDER_CURRENT);
    local ready = order < 0 || here == order || AIOrder.SkipToOrder(vehicle, order);
    if (DECISION_LOG)
      OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=restart vehicle=" + vehicle
          + " depot=" + depot + " old_order=" + here + " order=" + order + (ready ? "" : " skip=refused"));
    if (!ready && !last) return false;
  }
  return AIVehicle.StartStopVehicle(vehicle);
}

function OpexAI::_locoReplaceStep()
{
  local pending = this._locoReplacePending;
  local line = this._locoReplacePendingLine; // pas de recherche O(nombre de lignes) par passage.
  if (("locoSwap" in pending) && pending.locoSwap) {
    OpexRailLocoSwapReplaceStep(this, pending, line);
    return;
  }
  local oldVehicle = pending.vehicle;
  /* Champs absents d'une sauvegarde anterieure : les defauts du journal. */
  local lineProfit = ("lineProfit" in pending) ? pending.lineProfit : 0;
  local waiting = ("waiting" in pending) ? pending.waiting : 0;
  local rating = ("rating" in pending) ? pending.rating : -1;
  local load = ("load" in pending) ? pending.load : 0;
  local delivered = ("delivered" in pending) ? pending.delivered : 0;
  if (line == null || (("scrapping" in line) && line.scrapping) || !AIVehicle.IsValidVehicle(oldVehicle)) {
    this._locoReplacePending = null; this._locoReplacePendingLine = null;
    return;
  }
  if (!AIVehicle.IsStoppedInDepot(oldVehicle)) {
    /* v233l_loop_service bit 1 : aucun envoi en cours tant que le depot le plus
     * proche n'est pas un depot de la boucle ; un essai par jour au plus. */
    if (("loopDeferred" in pending) && pending.loopDeferred == 1) {
      if (AIDate.GetCurrentDate() >= pending.deadline) {
        OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, pending.cost, "keep",
            "loop_depot_timeout", lineProfit, waiting, rating, load, delivered);
        this._locoReplacePending = null; this._locoReplacePendingLine = null;
      } else if (AIDate.GetCurrentDate() > pending.loopTry) {
        pending.loopTry = AIDate.GetCurrentDate();
        local outcome = OpexLocoReplaceLoopSend(line, oldVehicle, pending.deadline - pending.loopTry);
        if (outcome == "sent") pending.loopDeferred = 0;
      }
      return;
    }
    if (AIDate.GetCurrentDate() >= pending.deadline) {
      /* deuxieme appel : annule l'ordre automatique ; ligne convertie : seulement un arret
       * au depot (rail_double_link.nut, OpexRailDoubleLinkCancel). */
      OpexRailDoubleLinkCancel(line, oldVehicle, "v257_timeout");
      OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, pending.cost, "keep", "depot_timeout",
          lineProfit, waiting, rating, load, delivered);
      this._locoReplacePending = null; this._locoReplacePendingLine = null;
    }
    return;
  }
  if (pending.phase == "resume") {
    if (OpexLocoReplaceRestartTrain(line, oldVehicle, AIDate.GetCurrentDate() >= pending.deadline)) {
      this._locoReplacePending = null; this._locoReplacePendingLine = null;
    }
    return;
  }
  local depot = AIVehicle.GetLocation(oldVehicle);
  /* v233l_loop_depot : sur une boucle V233L, la rame neuve repart sur l'ordre
   * A. Le depot atteint par l'ancienne rame peut etre celui de voie 1, d'ou A
   * n'est accessible qu'a contresens : reconstruire au depot de voie 2 (ou
   * renoncer s'il manque, la recompatibilite ci-dessous echoue alors). */
  local loopRenewal = false;
  if (OpexLongGoodsLoopDepot(line) != line.depot) {
    loopRenewal = true;
    local reached = depot;
    depot = OpexLongGoodsLoopDepot(line);
    if (DECISION_LOG)
      OpexLongGoodsLog("LOOP_DEPOT", "line=" + line.lineId + " phase=renewal reached=" + reached
          + " depot=" + depot + " track=" + (depot < 0 ? "none" : "track2")
          + " reason=" + (depot < 0 ? "no_track2_depot" : "first_order_A_with_flow"));
  }
  /* rail_depot_guard bit 1 : SendVehicleToDepot a laisse OpenTTD choisir le depot le
   * plus proche, qui peut appartenir a une autre ligne quand les reseaux se touchent
   * (porte B pontsgardetrk mm, graine 924377 : rame neuve perdue 75 mois). L'ancienne
   * rame y est vendue comme avant ; la neuve nait au premier depot de la ligne. */
  local guard = null;
  if (!loopRenewal && !OpexRailLineOwnsDepot(line, depot)) {
    local home = (("depot" in line) && line.depot != null && AIRail.IsRailDepotTile(line.depot)) ? line.depot : -1;
    guard = { reached = depot, depot = home };
    depot = home;
    /* Sans depot de ligne, la recompatibilite ci-dessous echoue : resume existant. */
    if (home < 0) OpexRailDepotGuardLog("v257", line.lineId, guard, -1, "no_line_depot");
  }
  local loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
  local wagon = OpexLocoReplaceBuildSpec(pending.wagon, line.cargo, true);
  local price = loco.price + pending.wagons * wagon.price;
  local sale = OpexLocoReplaceSaleValue(oldVehicle);
  local cost = sale != null ? price - sale : price;
  /* Recontrole au depot : prix, projet marginal, compatibilite et liquidite brute.
   * La revente ne finance jamais un achat qui pourrait echouer ensuite. */
  local compatible = AIRail.IsRailDepotTile(depot) && AIEngine.IsBuildable(pending.engine)
      && AIEngine.IsBuildable(pending.wagon) && AIEngine.HasPowerOnRail(pending.engine, AIRail.GetRailType(depot))
      && AIEngine.CanRunOnRail(pending.wagon, AIRail.GetRailType(depot));
  /* Le trajet jusqu'au depot peut traverser un nouvel exercice ou une variation
   * de prix. Recalculer le gain avec l'entretien actuel et le stock
   * maintenant observe, sans figer le gain du jour de l'envoi. */
  local state = (line.lineId in this._locoReplaceStates) ? this._locoReplaceStates[line.lineId] : null;
  local number = AIVehicle.GetNumWagons(oldVehicle) - 1;
  local currentPlan = null;
  local targetPlan = null;
  if (state != null && state.annualDays > 0 && number > 0 && line.vehicles.len() > 0) {
    local wagonEngine = AIVehicle.GetWagonEngineType(oldVehicle, 1);
    local stock = AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationA), line.cargo);
    if (line.kind == "pax") stock += AIStation.GetCargoWaiting(AIStation.GetStationID(line.stationB), line.cargo);
    local monthly = (state.annualDelivered * 365.0 / state.annualDays + stock) / (12 * line.vehicles.len());
    local stationA = AIStation.GetStationID(line.stationA);
    if (AIStation.IsValidStation(stationA)) {
      local ratingNow = AIStation.GetCargoRating(stationA, line.cargo);
      if (line.kind == "pax") {
        local stationB = AIStation.GetStationID(line.stationB);
        if (AIStation.IsValidStation(stationB)) {
          local ratingB = AIStation.GetCargoRating(stationB, line.cargo);
          if (ratingB < ratingNow) ratingNow = ratingB;
        }
      }
      if (ratingNow >= 0) rating = ratingNow;
    }
    monthly = OpexLocoReplaceRawDemand(line, line.vehicles, rating, monthly);
    local wagonLimits = OpexLocoReplaceWagonSpeedLimit();
    local serviceLoco = OpexLocoReplaceBuildSpec(AIVehicle.GetEngineType(oldVehicle), line.cargo, false);
    local serviceWagon = OpexLocoReplaceBuildSpec(wagonEngine, line.cargo, true);
    local serviceSpeed = OpexLocoReplaceConsistSpeed(serviceLoco, serviceWagon, wagonLimits);
    currentPlan = OpexLocoReplaceEvalPlan(line, serviceLoco, serviceWagon, number, monthly, rating, serviceSpeed, wagonLimits);
    targetPlan = OpexLocoReplaceEvalPlan(line, loco, wagon, pending.wagons, monthly, rating, serviceSpeed, wagonLimits);
  }
  local refreshed = OpexEstimLocoReplaceProject(currentPlan, targetPlan, oldVehicle, sale, line);
  local estimPays = false;
  if (refreshed != null) {
    pending.gain = refreshed.deltaP;
    OpexEstimVLog("V257_DEPOT", line.lineId, refreshed);
    estimPays = refreshed.deltaP > 0 && refreshed.score > 0;
  } else {
    /* Sans projet valable, conserver le gain historique du journal et de
     * la transaction en attente de redemarrage. Aucun achat dans ce cas. */
    pending.gain = 0;
    if (currentPlan != null && targetPlan != null && currentPlan.revenue > 0) {
      local running = AIVehicle.GetRunningCost(oldVehicle);
      local realRevenue = AIVehicle.GetProfitLastYear(oldVehicle) + running;
      if (realRevenue > 0)
        pending.gain = (realRevenue * (targetPlan.revenue.tofloat() / currentPlan.revenue - 1.0)
            + running - targetPlan.running).tointeger();
    }
  }
  if (sale == null || !compatible || !estimPays
      /* rail_lost_guard bit 1 : la rame d'origine repart, pas de rame neuve sur une ligne perdue. */
      || OpexRailLineLostBlocked(line, "v257")
      || AICompany.GetBankBalance(AICompany.COMPANY_SELF) <
          OpexEstimFinanceCapital("rail", price, 0, true)) {
    pending.phase = "resume";
    local resumed = OpexLocoReplaceRestartTrain(line, oldVehicle);
    if (guard != null && guard.depot >= 0) OpexRailDepotGuardLog("v257", line.lineId, guard, -1, "depot_recheck");
    OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, cost, "keep", "depot_recheck",
        lineProfit, waiting, rating, load, delivered);
    if (resumed) { this._locoReplacePending = null; this._locoReplacePendingLine = null; }
    return;
  }
  local previousType = AIRail.GetCurrentRailType();
  AIRail.SetCurrentRailType(AIRail.GetRailType(depot));
  /* Le builder existant mesure la longueur reelle et conserve chaque wagon
   * pour rollback. Il ne demarre aucun vehicule avant validation des ordres. */
  local equipment = { wagonByCargo = {} };
  equipment.wagonByCargo.rawset(line.cargo, wagon);
  /* Une sauvegarde peut interrompre les commandes du builder. Conserver le
   * contenu initial du depot pour retrouver ses creations partielles au Load. */
  pending.depot <- depot;
  pending.before <- [];
  local before = AIVehicleList(); // inclut les wagons libres, contrairement a la liste par ordres.
  for (local vehicle = before.Begin(); !before.IsEnd(); vehicle = before.Next()) {
    if (AIVehicle.GetLocation(vehicle) == depot) pending.before.append(vehicle);
  }
  pending.phase = "building";
  local built = OpexBuildTrains(equipment, line.cargo, line.kind, depot,
      line.stationA, line.stationB, 1, loco, pending.wagons, line.platformLength, false);
  AIRail.SetCurrentRailType(previousType);
  local newVehicle = built.vehicles.len() > 0 ? built.vehicles[0] : -1;
  pending.newVehicle = newVehicle;
  /* CopyOrders ne reinitialise l'index que si le nombre d'ordres differe
   * (15.3 CmdCloneOrder). La rame neuve est deja sur l'ordre 0, et
   * CmdSkipToOrder refuse l'ordre deja courant. Deja courant = succes. */
  local reason = null;
  if (built.failed) {
    reason = "build_failed";
  } else if (!AIOrder.CopyOrders(newVehicle, oldVehicle)) {
    reason = "copy_orders_failed";
  } else {
    local here = AIOrder.ResolveOrderPosition(newVehicle, AIOrder.ORDER_CURRENT);
    /* Boucle V233L : la rame neuve est au depot de voie 2 (B->A). L'ordre courant
     * de l'ancienne rame (souvent B) n'y est accessible qu'apres un rebroussement
     * au terminus A : la rame est perdue jusque-la (porte B integ7, classe A).
     * Elle part donc vers la gare en aval de son depot. */
    local order = pending.order;
    /* v233l_loop_service bit 1 : l'ancienne rame n'a ete envoyee qu'a un depot de
     * la boucle ; la neuve, nee la, part aussi vers la gare en aval. */
    if (!loopRenewal && OpexLongGoodsIsLoopLine(line)
        && OpexLongGoodsIsLoopDepot(line, depot)) loopRenewal = true;
    if (loopRenewal) {
      order = OpexRailLoopDownstreamOrder(line, newVehicle, depot);
      if (DECISION_LOG)
        OpexLongGoodsLog("LOOP_ORDER", "line=" + line.lineId + " phase=renewal vehicle=" + newVehicle
            + " depot=" + depot + " old_order=" + pending.order + " order=" + order);
    } else if (guard != null) {
      /* Ordre d'une rame nee au premier depot de la ligne, cherche par gare :
       * pending.order valait depuis le depot etranger, pas depuis celui-ci. */
      order = OpexRailDepotGuardOrder(line, newVehicle, depot);
    }
    if (guard != null) guard.order <- order;
    if (order < 0) {
      reason = "loop_order_missing";
      if (guard != null) reason = "guard_order_missing";
    } else if (here != order && !AIOrder.SkipToOrder(newVehicle, order)) {
      reason = "skip_order_failed";
    } else if (!AIVehicle.StartStopVehicle(newVehicle)) {
      reason = "start_failed";
    }
  }
  if (reason != null) {
    foreach (vehicle in built.rollbackVehicles) {
      OpexLocoReplaceDiscardTrain(this, vehicle);
    }
    pending.newVehicle = -1; // vendu : le prochain achat peut reprendre ce numero.
    pending.phase = "resume";
    local resumed = OpexLocoReplaceRestartTrain(line, oldVehicle);
    if (guard != null) OpexRailDepotGuardLog("v257", line.lineId, guard, ("order" in guard) ? guard.order : -1, reason);
    OpexLocoReplaceLogReview(line, pending.current, pending.engine, pending.gain, cost, "keep", reason,
        lineProfit, waiting, rating, load, delivered);
    if (resumed) { this._locoReplacePending = null; this._locoReplacePendingLine = null; }
    return;
  }
  pending.phase = "started";
  for (local index = 0; index < line.vehicles.len(); index++) {
    if (line.vehicles[index] == oldVehicle) { line.vehicles[index] = newVehicle; break; }
  }
  line.loco = loco;
  line.wagons = pending.wagons;
  line.wagonId = pending.wagon;
  OpexSaveProjectionInvalidate(this, line); // identites de flotte a jour des la prochaine sauvegarde.
  /* L'ancien train est arrete au depot ; le retireur existant reessaie une vente refusee. */
  if (!AIVehicle.SellVehicle(oldVehicle)) {
    if (this._vehiclesToRetire == null) this._vehiclesToRetire = {};
    this._vehiclesToRetire.rawset(oldVehicle, { lineId = line.lineId,
      startedDate = AIDate.GetCurrentDate(), lastSendDate = AIDate.GetCurrentDate(), attempts = 1 });
  }
  if (guard != null) OpexRailDepotGuardLog("v257", line.lineId, guard, guard.order, "replaced");
  if (DECISION_LOG) OpexDecide("V257_REPLACE", "line=" + line.lineId + " old_veh=" + oldVehicle
      + " new_veh=" + newVehicle + " current=" + pending.current + " best=" + pending.engine
      + " wagons=" + pending.wagons + " price=" + price + " cost=" + cost + " gain=" + pending.gain);
  this._locoReplacePending = null; this._locoReplacePendingLine = null;
}

/* Apres liveLines : cadence/charges exactes conservees hors projection, caches
 * reconstruits. Une ancienne sauvegarde initialise simplement un curseur nul.
 * Une transaction interrompue avant Start est annulee ; apres Start elle est
 * adoptee par identite, y compris si l'ancienne tete a deja ete vendue. */
function OpexLocoReplaceReconcile(owner)
{
  owner._locoReplaceCache = null;
  owner._locoReplaceCatalog = null;
  owner._locoReplacePendingLine = null;
  if (owner._locoReplaceCursor < 0 || owner._locoReplaceCursor >= owner._lines.len()) owner._locoReplaceCursor = 0;
  if (owner._locoReplacePriorityRemaining < 0) owner._locoReplacePriorityRemaining = 0;
  if (owner._locoReplacePriorityRemaining > owner._lines.len()) owner._locoReplacePriorityRemaining = owner._lines.len();
  local states = {};
  if (SAVE_FULL_STATE && owner._locoReplaceStates != null) {
    foreach (line in owner._lines) {
      if (!(line.lineId in owner._locoReplaceStates)) continue;
      local state = owner._locoReplaceStates[line.lineId];
      if (typeof state != "table" || !("since" in state) || !("nextDate" in state)
          || !("delivered" in state) || !("loads" in state) || typeof state.loads != "table"
          || !("annualDelivered" in state) || !("annualDays" in state)) continue;
      states.rawset(line.lineId, state);
    }
  }
  owner._locoReplaceStates = SAVE_FULL_STATE ? states : null;
  local pending = owner._locoReplacePending;
  if (pending == null) return;
  local line = owner._findLineById(pending.lineId);
  owner._locoReplacePendingLine = line;
  if (("locoSwap" in pending) && pending.locoSwap) {
    OpexRailLocoSwapReconcile(owner, pending, line);
    return;
  }
  local newVehicle = pending.newVehicle;
  local adopted = line != null && AIVehicle.IsValidVehicle(newVehicle)
      && !AIVehicle.IsStoppedInDepot(newVehicle);
  if (line == null && AIVehicle.IsValidVehicle(newVehicle)) OpexLocoReplaceDiscardTrain(owner, newVehicle);
  if (line == null && AIVehicle.IsValidVehicle(pending.vehicle)) OpexLocoReplaceDiscardTrain(owner, pending.vehicle);
  if (adopted) {
    local mapped = false;
    for (local index = 0; index < line.vehicles.len(); index++) {
      if (line.vehicles[index] == newVehicle) mapped = true;
      if (line.vehicles[index] == pending.vehicle) { line.vehicles[index] = newVehicle; mapped = true; }
    }
    if (!mapped) line.vehicles.append(newVehicle);
    line.loco = OpexLocoReplaceBuildSpec(pending.engine, line.cargo, false);
    line.wagons = pending.wagons;
    line.wagonId = pending.wagon;
    if (AIVehicle.IsValidVehicle(pending.vehicle) && AIVehicle.IsStoppedInDepot(pending.vehicle)) {
      if (!AIVehicle.SellVehicle(pending.vehicle)) {
        if (owner._vehiclesToRetire == null) owner._vehiclesToRetire = {};
        owner._vehiclesToRetire.rawset(pending.vehicle, { lineId = line.lineId,
          startedDate = AIDate.GetCurrentDate(), lastSendDate = AIDate.GetCurrentDate(), attempts = 1 });
      }
    }
  } else if (("depot" in pending) && ("before" in pending) && AIRail.IsRailDepotTile(pending.depot)) {
    local vehicles = AIVehicleList();
    for (local vehicle = vehicles.Begin(); !vehicles.IsEnd(); vehicle = vehicles.Next()) {
      if (AIVehicle.GetLocation(vehicle) == pending.depot && AIVehicle.IsStoppedInDepot(vehicle)
          && !OpexWaterContains(pending.before, vehicle) && !OpexIdentityListed(owner._lines, vehicle))
        OpexLocoReplaceDiscardTrain(owner, vehicle);
    }
    pending.newVehicle = -1;
  }
  if (adopted || !SAVE_FULL_STATE || line == null || pending.phase != "depot") {
    local keepResume = false;
    if (!adopted && line != null && (!("scrapping" in line) || !line.scrapping)
        && AIVehicle.IsValidVehicle(pending.vehicle)) {
      if (AIVehicle.IsStoppedInDepot(pending.vehicle)) {
        if (!OpexLocoReplaceRestartTrain(line, pending.vehicle, !SAVE_FULL_STATE) && SAVE_FULL_STATE) {
          pending.phase = "resume";
          keepResume = true;
        }
      }
      else if (pending.phase == "depot" && !(("loopDeferred" in pending) && pending.loopDeferred == 1))
        OpexRailDoubleLinkCancel(line, pending.vehicle, "v257_load"); // un envoi differe n'a aucun ordre a annuler.
    }
    if (!keepResume) { owner._locoReplacePending = null; owner._locoReplacePendingLine = null; }
  }
  OpexSaveProjectionInvalidate(owner, line);
}
