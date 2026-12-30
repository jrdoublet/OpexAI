// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee pour echantillonner le trafic aerien (bit 262144).
// Preserve every order transition and airport residual. The period
// comes from OpexAirFirstLiveObserve (15.3, timer_game_common.h:149).
function OpexAirThroughputStepDemand(lines, catalog)
{
  // fenetre fixe = 365 / 12 entier (15.3, timer_game_common.h:149-151).
  const OPEX_AIR_DEMAND_BUCKET_DAYS = 30;
  if (lines == null || catalog == null) return;
  local now = AIDate.GetCurrentDate();
  if (OPEX_AIR_THROUGHPUT_LAST_DATE >= 0 && now - OPEX_AIR_THROUGHPUT_LAST_DATE < OPEX_AIR_THROUGHPUT_STEP_DAYS) return;
  OPEX_AIR_THROUGHPUT_LAST_DATE = now;
  local nowYear = AIDate.GetYear(now);

  local vehicle = AIVehicle, orders = AIOrder, invalidOrder = orders.ORDER_INVALID;
  local byLine = OPEX_AIR_THROUGHPUT_LINE_STATE, byVehicle = OPEX_AIR_THROUGHPUT_VEH_STATE;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || !("lineId" in line) || !("buildDate" in line)) continue;
    local ageDays = now - line.buildDate;
    if (ageDays < 0) continue;
    local bucket = ageDays / OPEX_AIR_DEMAND_BUCKET_DAYS;
    local lineKey = line.lineId;
    local state = (lineKey in byLine) ? byLine[lineKey] : null;
    if (state == null) {
      state = OpexAirThroughputInitLine(bucket, now);
      byLine.rawset(lineKey, state);
    } else if (state.bucket != bucket) {
      local bridgeStart = state.lastDate;
      OpexAirThroughputFlushLine(line, state);
      state = OpexAirThroughputInitLine(bucket, bridgeStart);
      byLine.rawset(lineKey, state);
    }

    // FirstLive is the only reader of load, profit and waiting. Its two
    // irreversible gates apply to the NEW sample, after flushing the old one.
    const OPEX_AIR_DEMAND_DAYS = 365;
    local demand = ageDays <= OPEX_AIR_DEMAND_DAYS && !("lastAirFleetYear" in line);
    local live = 0;
    local totalCap = 0;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (v in line.vehicles) {
        if (!vehicle.IsValidVehicle(v) || vehicle.GetVehicleType(v) != vehicle.VT_AIR) continue;
        live++;
        local engine = vehicle.GetEngineType(v);
        local cap = demand ? vehicle.GetCapacity(v, line.cargo) : 0;
        if (cap < 0) cap = 0;
        totalCap += cap;
        local load = cap > 0 ? vehicle.GetCargoLoad(v, line.cargo) : 0;
        local inOrderList = orders.IsCurrentOrderPartOfOrderList(v);
        local curOrder = inOrderList
            ? orders.ResolveOrderPosition(v, orders.ORDER_CURRENT) : invalidOrder;
        // Un hangar appartient au trajet vers son aeroport, des le premier releve.
        if (curOrder > 1 && AIR_HANGAR_ORDERS) curOrder = OpexAhoLeg(v, curOrder);
        local vehicleRunning = vehicle.GetState(v) == vehicle.VS_RUNNING;
        local thisProfit = demand ? vehicle.GetProfitThisYear(v) : 0;
        local vehicleState = (v in byVehicle) ? byVehicle[v] : null;
        if (vehicleState == null || vehicleState.lineId != lineKey
            || vehicleState.engine != engine) {
          local physicalFlightDays = OpexAirProbePhysicalOneWay(line, engine);
          byVehicle.rawset(v, {
            lineId = lineKey, engine = engine, order = curOrder,
            legPaxMax = vehicleRunning ? load : 0, legCap = vehicleRunning ? cap : 0,
            legMoving = vehicleRunning, legStartDate = now, seenTransition = false,
            physicalFlightDays = physicalFlightDays,
            profitYear = nowYear, profitThisYear = thisProfit, lastDate = now
          });
          continue;
        }

        local deltaDays = now - vehicleState.lastDate;
        if (demand && deltaDays > 0) {
          local profitDelta = 0;
          if (vehicleState.profitYear == nowYear) {
            profitDelta = thisProfit - vehicleState.profitThisYear;
          } else if (vehicleState.profitYear + 1 == nowYear) {
            profitDelta = (vehicle.GetProfitLastYear(v) - vehicleState.profitThisYear) + thisProfit;
          }
          state.profit += profitDelta;

        }
        vehicleState.profitYear = nowYear;
        vehicleState.profitThisYear = thisProfit;
        vehicleState.lastDate = now;

        // Seules les positions 0 et 1 sont des etapes, ORDER_INVALID est hors de cette paire.
        if (curOrder & ~1) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }
        if (vehicleState.order == invalidOrder || vehicleState.order < 0
            || vehicleState.order > 1) {
          vehicleState.order = curOrder;
          vehicleState.legPaxMax = vehicleRunning ? load : 0;
          vehicleState.legCap = vehicleRunning ? cap : 0;
          vehicleState.legMoving = vehicleRunning;
          vehicleState.legStartDate = now;
          vehicleState.seenTransition = false;
          continue;
        }
        if (curOrder == vehicleState.order) {
          if (vehicleRunning) {
            vehicleState.legMoving = true;
            if (load > vehicleState.legPaxMax) vehicleState.legPaxMax = load;
            if (cap > vehicleState.legCap) vehicleState.legCap = cap;
          }
          continue;
        }

        if (vehicleState.legMoving) {
          state.pax += vehicleState.legPaxMax;
          state.seatLegs += vehicleState.legCap;
          state.trips++;
          if (vehicleState.order == 0) {
            state.tripsA++;
          } else if (vehicleState.order == 1) {
            state.tripsB++;
          }

          if (vehicleState.seenTransition) {
            local legDays = now - vehicleState.legStartDate;
            if (legDays > 0) {
              local physical = ("physicalFlightDays" in vehicleState)
                  ? vehicleState.physicalFlightDays : -1.0;
              if (physical > 0.0) {
                local residual = legDays.tofloat() - physical;
                if (vehicleState.order == 0) {
                  state.hubResidualASum += residual;
                  state.hubResidualASq += residual * residual;
                  state.hubResidualAN++;

                } else if (vehicleState.order == 1) {
                  state.hubResidualBSum += residual;
                  state.hubResidualBSq += residual * residual;
                  state.hubResidualBN++;

                }
              }
            }
          }
        }
        vehicleState.order = curOrder;
        vehicleState.legPaxMax = vehicleRunning ? load : 0;
        vehicleState.legCap = vehicleRunning ? cap : 0;
        vehicleState.legMoving = vehicleRunning;
        vehicleState.legStartDate = now;
        vehicleState.seenTransition = true;
      }
    }

    state.samples++;
    state.lastLive = live;
    state.lastCap = totalCap;
    state.lastDate = now;

    if (!demand) continue;
    local stationA = OpexAirLineStationId(line, 0);
    local stationB = OpexAirLineStationId(line, 1);
    if (AIStation.IsValidStation(stationA)) {
      local waitA = AIStation.GetCargoWaiting(stationA, line.cargo);
      if (waitA >= 0) {
        state.waitASum += waitA;
        state.waitAN++;

      }
    }
    if (AIStation.IsValidStation(stationB)) {
      local waitB = AIStation.GetCargoWaiting(stationB, line.cargo);
      if (waitB >= 0) {
        state.waitBSum += waitB;
        state.waitBN++;

      }
    }
  }
  if (AIR_PICKUP_ARMED.len() > 0) OpexAirPickupStep(now);
}
