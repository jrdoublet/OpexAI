// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Reprendre le choix des rames de fret quand le budget de calcul est epuise.
// Le chemin V233 conserve sa tranche exacte et le receveur de rail_fill.nut.
OpexRailGrowSelectBeforeSliced <- OpexRailGrowSelectBase;

function OpexRailGrowSelectYield(owner, year, checkGoodsInput = false)
{
  if (OpexRailGrowBusy(owner)) return true;
  if (!SAVE_FULL_STATE || owner._v257Pending != null || owner._railExpansion != null
      || owner._catalog == null || owner._lines == null) return false;
  if (owner._railSearch != null && owner._railSearch.kind == "upgrade") return false;
  if (owner._trainGrowthState == null) owner._trainGrowthState = { nextDate = 0, dates = {}, loops = {}, pending = null };
  local state = owner._trainGrowthState;
  local date = AIDate.GetCurrentDate();
  if (!checkGoodsInput && date < state.nextDate) return false;
  /* Production industrielle et comptes du mois : le mois economique (AIDate),
   * pas 14 ni 30. La quinzaine serait une autre decoupe arbitraire du mois. */
  if (!checkGoodsInput)
    state.nextDate = date + OpexRailGrowMonthDays(date);
  local best = null;
  local grow = null;
  local kDec = OpexRailGrowDiscountFactor();
  if (DECISION_LOG && !checkGoodsInput) OpexRailGrowDiag(owner, state, date, kDec);
  local growMark = (DECISION_LOG && !checkGoodsInput) ? OpexOpsMeasureBegin() : null;
  local goodsWorkStart = checkGoodsInput ? OpexOpsMeasureBegin() : null;
  foreach (line in owner._lines) {
    if (checkGoodsInput && OpexOpsMeasureEnd(goodsWorkStart) >= LONG_GOODS_SLICE_OPS) break;
    if (checkGoodsInput && !OpexLongGoodsCheckInputTarget(line)) continue;
    if (!("mode" in line) || line.mode != "rail" || !("kind" in line) || line.kind != "freight"
        || !("platformLength" in line) || !("depot" in line) || !("distance" in line)) continue;
    if (line.vehicles.len() != 1 || line.trains != 1 || OpexRailSecondaryWagons(line) > 0) continue;
    if (("tandemTrains" in line) && line.tandemTrains) continue;
    if (("doubleTrack" in line) && line.doubleTrack != 0) continue;
    if (OpexIsRailGrowLineReserved(line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("lastProfit" in line) || line.lastProfit <= 0) continue;
    /* RAIL_PLATFORM_EXTEND >= 2 : memoire de la demande, avant le
     * quota (un refus geometry met la ligne au plafond en quota un an, et le juge
     * de demande plus bas ne voit que les rames sous le plafond). */
    if (RAIL_PLATFORM_EXTEND >= 2 && !checkGoodsInput) OpexRailGrowNoteWant(line, date);
    if ((line.lineId in state.dates) && date < state.dates[line.lineId]) continue;
    if (line.depot == null || !AIRail.IsRailDepotTile(line.depot)) continue;
    local vehicle = line.vehicles[0];
    if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetVehicleType(vehicle) != AIVehicle.VT_RAIL) continue;
    if (owner._vehiclesToRetire != null && (vehicle in owner._vehiclesToRetire)) continue;
    local number = AIVehicle.GetNumWagons(vehicle) - 1;
    if (number < 1 || AIEngine.GetCapacity(AIVehicle.GetEngineType(vehicle)) > 0) continue;
    local wagonId = AIVehicle.GetWagonEngineType(vehicle, 1);
    if (!AIEngine.IsWagon(wagonId) || AIEngine.GetCargoType(wagonId) != line.cargo) continue;
    local homogeneous = true;
    for (local index = 1; index <= number; index++)
      if (AIVehicle.GetWagonEngineType(vehicle, index) != wagonId) homogeneous = false;
    if (!homogeneous || !AIEngine.IsBuildable(wagonId)) continue;
    local station = AIStation.GetStationID(line.stationA);
    if (!AIStation.IsValidStation(station)) continue;
    local waiting = AIStation.GetCargoWaiting(station, line.cargo);
    local capacity = AIVehicle.GetCapacity(vehicle, line.cargo);
    local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
    if (capacity <= 0 || wagon.capacity <= 0 || waiting < wagon.capacity) continue;
    local length = OpexRailGrowMaxTrainLength(line);
    local maxWagons = OpexRailNominalMaxWagons(length);
    /* La longueur mesuree protege aussi les compositions NewGRF plus longues. */
    local atLimit = number >= maxWagons || AIVehicle.GetLength(vehicle) + 8 > length * 16;
    if (checkGoodsInput && !OpexLongGoodsHasSustainedBacklog(line, waiting, atLimit ? capacity : wagon.capacity)) continue;
    if (atLimit && (waiting < capacity || !OpexRailVehicleSlotAvailable())) continue;
    /* Seule la seconde rame hors V233 attend trois ans. */
    if (!checkGoodsInput) {
      if (OpexAvailableCapital() < OpexRailGrowWagonFloorPrice(wagon, number, atLimit)) continue;
      if (atLimit && year < OPEX_START_YEAR + 3) continue;
    }
    if (("railLoop" in line) && line.railLoop == 1) continue;
    if (!checkGoodsInput && !atLimit && ("railGrowStop" in line) && date < line.railGrowStop) continue;
    if (!checkGoodsInput && !atLimit
        && !OpexRailGrowWants(line, vehicle, wagon, number, waiting, capacity)) continue;
    if (atLimit && (line.lineId in state.loops)) continue;
    if (!atLimit && !checkGoodsInput) {
      local priority = line.distance.tofloat() * waiting / capacity;
      if (grow == null || priority > grow.priority)
        grow = { line = line, vehicle = vehicle, wagon = wagon, number = number,
          waiting = waiting, capacity = capacity, add = false, priority = priority, equipment = null };
      continue;
    }
    local quote = OpexRailGrowSelectEquipment(line, vehicle, wagon,
        number + (atLimit ? 0 : 1), atLimit, waiting, kDec);
    if (quote == null) continue;
    if (best == null || quote.project.score > best.equipment.project.score)
      best = { line = line, vehicle = vehicle, wagon = wagon, number = number,
        waiting = waiting, capacity = capacity, add = atLimit, equipment = quote };
  }
  if (growMark != null) OpexDecide("RGROW_OPS", "loop_ops=" + OpexOpsMeasureEnd(growMark));
  if (grow == null && best == null) return false;
  local plan = null;
  if (grow != null) {
    local l = grow.line;
    grow.equipment = OpexRailGrowSelectEquipment(l, grow.vehicle, grow.wagon,
        grow.number + 1, false, grow.waiting, kDec);
    plan = OpexRailFillPlan(l, grow.vehicle, grow.wagon, grow.number,
        OpexRailNominalMaxWagons(OpexRailGrowMaxTrainLength(l)), 0, -1);
    if (plan != null) grow.equipment = plan.equipment;
    if (best == null) best = grow;
    else if (grow.equipment == null) {
      local retry = date + OpexRailGrowYearDays(date);
      state.dates.rawset(l.lineId, retry);
      l.rawset("railGrowStop", retry);
    } else {
      // Un plan de plusieurs wagons a pu etre chiffre sans stock ni kDec.
      // Reprendre le devis final, sans nouveau parcours des locomotives.
      local offer = grow.equipment.project;
      if (plan != null)
        offer = OpexEstimRailGrowProject(l, grow.vehicle, grow.wagon, plan.number,
            OpexLocoReplaceBuildSpec(grow.equipment.engine, l.cargo, false),
            false, grow.waiting, 0, kDec);
      if (offer != null && offer.deltaP > 0 && offer.score > best.equipment.project.score)
        best = grow;
    }
  }
  local line = best.line;
  state.dates.rawset(line.lineId, date + OpexRailGrowCooldownDays(date,
      OpexRailGrowOneWayDays(line, best.vehicle, best.wagon, best.number), best.wagon));
  local number = best.number + (best.add ? 0 : 1);
  if (best == grow && plan != null) number = plan.number;
  local equipment = best.equipment;
  if (equipment == null) {
    /* Idem : le catalogue moteur bouge a l'annee civile mesuree (AIDate). */
    local tractionDays = OpexRailGrowYearDays(date);
    state.dates.rawset(line.lineId, date + tractionDays);
    if (!best.add) line.rawset("railGrowStop", date + tractionDays);
    OpexRailGrowLog("skip", "line=" + line.lineId + " reason=traction");
    return false;
  }
  /* Porte de caisse avant le depot (un refus au depot coute un aller-retour a vide).
   * Prix brut et entretien de la rame visee sur le delai de retour. */
  local chosen = OpexLocoReplaceBuildSpec(equipment.engine, line.cargo, false);
  local derivedLead = OpexRailGrowReturnDays(line, best.vehicle, best.wagon, best.number);
  local gross = OpexRailGrowConsistPrice(chosen, best.wagon, number);
  local annual = OpexRailGrowConsistAnnualCost(chosen, best.wagon, number, line, best.add);
  if (chosen == null || OpexAvailableCapital() < gross + OpexRailGrowRunningReserve(annual, derivedLead)) {
    state.dates.rawset(line.lineId, date + OpexRailGrowMonthDays(date));
    OpexRailGrowLog("skip", "line=" + line.lineId + " reason=grow_cash wagons=" + number
        + " cash=" + OpexAvailableCapital());
    return false;
  }
  local loopPlan = null;
  if (best.add) {
    local previousType = AIRail.GetCurrentRailType();
    AIRail.SetCurrentRailType(AIRail.GetRailType(line.depot));
    loopPlan = OpexRailGrowPlanPassingLoop(line, AIVehicle.GetLength(best.vehicle));
    AIRail.SetCurrentRailType(previousType);
    if (loopPlan == null) {
      state.dates.rawset(line.lineId, date + 365);
      /* Fenetre droite absente : fait de carte. Aucune API ne date la
       * liberation d'une tuile ; l'annee ne fait que borner les opcodes. */
      OpexRailGrowLog("skip", "line=" + line.lineId + " reason=geometry waiting=" + best.waiting);
      return false;
    }
  }
  local loopCost = loopPlan == null ? 0 : loopPlan.pieces.len() * AIRail.GetBuildCost(
      AIRail.GetRailType(line.depot), AIRail.BT_TRACK);
  local loco = OpexLocoReplaceBuildSpec(equipment.engine, line.cargo, false);
  local project = OpexEstimRailGrowProject(line, best.vehicle, best.wagon, number,
      loco, best.add, best.waiting, loopCost, kDec);
  if (project == null || project.deltaP <= 0 || project.score <= 0) return false;
  OpexEstimVLog("V284", line.lineId, project);
  /* Echeance de la rame en service, pas de la locomotive candidate.
   * derivedLead a deja ete mesure pour la meme reserve de caisse. */
  if (derivedLead < 1)
    derivedLead = OpexRailGrowReturnDays(line, best.vehicle, best.wagon, best.number);
  local waitDays = derivedLead;
  local monthDays = OpexRailGrowMonthDays(date);
  state.dates.rawset(line.lineId, date + (waitDays > monthDays ? waitDays : monthDays));
  state.pending = {
    lineId = line.lineId, vehicle = best.vehicle, newVehicle = -1,
    engine = equipment.engine, wagon = best.wagon.id, wagons = number,
    oldWagons = best.number, add = best.add, loopPlan = loopPlan,
    speedMilli = (equipment.speed * 1000).tointeger(),
    oldSpeedMilli = (equipment.oldSpeed * 1000).tointeger(),
    phase = "approach", deadline = date + waitDays, before = null,
    depot = line.depot, waiting = best.waiting, cashBefore = 0
  };
  /* Le rayon n'est calcule que si l'approche le consulte : RAIL-GROW envoie
   * une rame allongee de n'importe ou (growAnywhere) et ne lit pas la distance. */
  state.pending.derived <- true;
  state.pending.leadDays <- derivedLead;
  local railFillPending = !best.add && !checkGoodsInput;
  if (!railFillPending)
    state.pending.approachTiles <- OpexRailGrowApproachRadius(line, best.vehicle, best.wagon, best.number);
  if (checkGoodsInput) state.pending.checksGoodsInput <- true;
  if (railFillPending) state.pending.railFill <- true;
  OpexRailGrowLog("pick", "line=" + line.lineId + " kind=" + (best.add ? "train" : "wagon")
      + " waiting=" + best.waiting + " capacity=" + best.capacity + " distance=" + line.distance
      + " old_wagons=" + best.number + " new_wagons=" + number + " engine=" + equipment.engine
      + " old_engine=" + AIVehicle.GetEngineType(best.vehicle)
      + " speed=" + equipment.oldSpeed.tointeger() + " new_speed=" + equipment.speed.tointeger());
  return true;
}

function OpexRailGrowSelectSliced(owner, year, checkGoodsInput = false)
{
  if (checkGoodsInput) return OpexRailGrowSelectBeforeSliced(owner, year, true);
  return OpexRailGrowSelectYield(owner, year);
}

OpexRailGrowSelectBase = OpexRailGrowSelectSliced;
