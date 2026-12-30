// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Verifier les quais disponibles avant de reconstituer la flotte routiere.
function OpexAI::_roadNoteLines(year, saved)
{

  local anchor = AIMap.GetTileIndex(1, 1);
  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (saved && (("kind" in line) && line.kind == "mail_pax")) {
      OpexBusDistrictRefleetMail(this, line, year);
      continue;
    }
    /* ROAD100-31 : les tuiles physiques des deux quais ayant
     * permis quatre bus initiaux traversent Save/Load. Meme
     * avec le reglage OFF au rechargement, une destruction
     * externe n'autorise plus de nouvelles acquisitions selon
     * un plafond de qua i fantome. Ne touche pas le chemin
     * historique sans marqueur. */
    if (("road100PaxInitialBays" in line) &&
        line.road100PaxInitialBays != null) {
      local pairValid = typeof line.road100PaxInitialBays == "array"
          && line.road100PaxInitialBays.len() == 2;
      if (!pairValid) {
        line.nStopsA = 1;
        line.nStopsB = 1;
        line.road100PaxInitialBays = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_INITIAL_FLEET",
            "phase=recover line=" + line.lineId + " reason=BAD_BAYS");
      } else {
        for (local side = 0; side < 2; side++) {
          local bay = line.road100PaxInitialBays[side];
          if (bay == -1) continue;
          local root = side == 0 ? line.stationA : line.stationB;
          local good = typeof bay == "integer" && AIMap.IsValidTile(bay)
              && AIRoad.IsRoadStationTile(root)
              && AIRoad.IsRoadStationTile(bay)
              && AICompany.IsMine(AITile.GetOwner(bay))
              && AIStation.GetStationID(bay) == AIStation.GetStationID(root);
          if (!good) {
            line.road100PaxInitialBays[side] = -1;
            if (side == 0) line.nStopsA = 1;
            else line.nStopsB = 1;
            if (DECISION_LOG) OpexDecide("ROAD100_PAX_INITIAL_FLEET",
                "phase=recover line=" + line.lineId
                + " side=" + side + " reason=LOST_BAY");
          }
        }
      }
    }
    /* ROAD100-20 : les satellites PORTFOLIO et leurs StationID
     * traversent Save/Load. Si un satellite est detruit ou invalide,
     * recalculer nStopsA/nStopsB pour ne pas conserver un plafond fantome.
     * Ce controle survit meme si l'option repasse a OFF. */
    if (("road100PaxPortfolio" in line) &&
        line.road100PaxPortfolio != null) {
      local portValid = typeof line.road100PaxPortfolio == "table";
      if (!portValid) {
        line.nStopsA = 1;
        line.nStopsB = 1;
        line.road100PaxPortfolio = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_PORTFOLIO",
            "phase=recover line=" + line.lineId + " reason=BAD_PORTFOLIO");
      } else {
        local port = line.road100PaxPortfolio;
        local roots = [line.stationA, line.stationB];
        local ids = [
          ("stationA" in port && port.stationA != null) ? port.stationA : -1,
          ("stationB" in port && port.stationB != null) ? port.stationB : -1
        ];
        local stopsArrays = [
          ("stopsA" in port && typeof port.stopsA == "array") ? port.stopsA : null,
          ("stopsB" in port && typeof port.stopsB == "array") ? port.stopsB : null
        ];
        local lostSat = false;
        local newCounts = [1, 1];
        for (local side = 0; side < 2; side++) {
          local root = roots[side];
          local rootId = ids[side];
          if (rootId < 0 && AIRoad.IsRoadStationTile(root)) {
            rootId = AIStation.GetStationID(root);
            if (side == 0) port.stationA <- rootId;
            else port.stationB <- rootId;
          }
          local rootOk = typeof root == "integer" && AIMap.IsValidTile(root)
              && AIRoad.IsRoadStationTile(root)
              && AICompany.IsMine(AITile.GetOwner(root))
              && rootId >= 0 && AIStation.IsValidStation(rootId)
              && AIStation.GetStationID(root) == rootId;
          local remaining = [];
          if (rootOk && stopsArrays[side] != null) {
            foreach (sat in stopsArrays[side]) {
              local good = typeof sat == "integer" && AIMap.IsValidTile(sat)
                  && AIRoad.IsRoadStationTile(sat)
                  && AICompany.IsMine(AITile.GetOwner(sat))
                  && AIStation.GetStationID(sat) == rootId;
              if (good) {
                remaining.append(sat);
              } else {
                lostSat = true;
              }
            }
          } else if (stopsArrays[side] != null && stopsArrays[side].len() > 0) {
            lostSat = true;
          }
          if (side == 0) port.stopsA = remaining;
          else port.stopsB = remaining;
          newCounts[side] = 1 + remaining.len();
        }
        if (lostSat || line.nStopsA != newCounts[0] || line.nStopsB != newCounts[1]) {
          line.nStopsA = newCounts[0];
          line.nStopsB = newCounts[1];
          if (DECISION_LOG) OpexDecide("ROAD100_PAX_PORTFOLIO",
              "phase=recover line=" + line.lineId
              + " stops_a=" + line.nStopsA + " stops_b=" + line.nStopsB
              + " reason=LOST_SATELLITE");
        }
      }
    }
    /* ROAD100-26 : un quai PAX disparu ne laisse pas un plafond fantome.
     * Ce controle fonctionne aussi apres retour du setting a OFF. */
    if (("road100PaxBalanceTile" in line)
        && line.road100PaxBalanceTile != null) {
      local bayTile = line.road100PaxBalanceTile;
      local baySide = ("road100PaxBalanceSide" in line)
          ? line.road100PaxBalanceSide : -1;
      local bayRoot = baySide == 0 ? line.stationA : line.stationB;
      local bayOk = (baySide == 0 || baySide == 1)
          && typeof bayTile == "integer" && AIMap.IsValidTile(bayTile)
          && AIRoad.IsRoadStationTile(bayTile)
          && AICompany.IsMine(AITile.GetOwner(bayTile))
          && AIRoad.IsRoadStationTile(bayRoot)
          && AIStation.GetStationID(bayTile) == AIStation.GetStationID(bayRoot);
      if (!bayOk) {
        local previousStops = ("road100PaxBalancePreviousStops" in line)
            ? line.road100PaxBalancePreviousStops : 1;
        if (previousStops < 1) previousStops = 1;
        if (baySide == 0) line.nStopsA = previousStops;
        else if (baySide == 1) line.nStopsB = previousStops;
        line.road100PaxBalanceTile = null;
        if (DECISION_LOG) OpexDecide("ROAD100_PAX_BERTH",
            "phase=recover line=" + line.lineId + " reason=LOST_BAY");
      }
    }
    /* ROAD100-28 : deux vrais quais distincts de terminus, chacun joint
     * au StationID d'origine. Leurs tuiles sont sauvegardees dans la ligne.
     * La recuperation verifie chaque cote meme si le reglage est OFF :
     * une demolition exterieure ne laisse aucun plafond fantome. */
    if (("road100PaxDoubleBays" in line)
        && line.road100PaxDoubleBays != null
        && (typeof line.road100PaxDoubleBays != "array"
            || line.road100PaxDoubleBays.len() != 2)) {
      /* Un marqueur corrompu ne peut justifier aucune place de quai
       * additionnelle et ne doit pas bloquer un nouveau depart 1/1. */
      line.nStopsA = 1;
      line.nStopsB = 1;
      line.road100PaxDoubleBays = null;
      if (DECISION_LOG) OpexDecide("ROAD100_PAX_DOUBLE",
          "phase=recover line=" + line.lineId + " reason=BAD_BAYS");
    }
    if (("road100PaxDoubleBays" in line)
        && typeof line.road100PaxDoubleBays == "array"
        && line.road100PaxDoubleBays.len() == 2) {
      local doubleRoots = [line.stationA, line.stationB];
      for (local dbSide = 0; dbSide < 2; dbSide++) {
        local bay = line.road100PaxDoubleBays[dbSide];
        if (bay == -1) continue;
        local root = doubleRoots[dbSide];
        local valid = typeof bay == "integer" && AIMap.IsValidTile(bay)
            && AIRoad.IsRoadStationTile(root) && AIRoad.IsRoadStationTile(bay)
            && AICompany.IsMine(AITile.GetOwner(bay))
            && AIStation.GetStationID(bay) == AIStation.GetStationID(root);
        if (!valid) {
          line.road100PaxDoubleBays[dbSide] = -1;
          if (dbSide == 0) line.nStopsA = 1;
          else line.nStopsB = 1;
          if (DECISION_LOG) OpexDecide("ROAD100_PAX_DOUBLE",
              "phase=recover line=" + line.lineId
              + " side=" + dbSide + " reason=LOST_BAY");
        }
      }
      /* Les deux poses ont disparu : revenir a l'etat initial 1/1
       * plutot que garder [-1,-1] et bloquer toute premiere pose. */
      if (line.road100PaxDoubleBays[0] == -1
          && line.road100PaxDoubleBays[1] == -1)
        line.road100PaxDoubleBays = null;
    }
    /* ROAD100-14 : Save/Load ou demolition externe de A1 peuvent invalider
     * un circuit deja paye. Restaurer les DEUX ordres historiques sur les
     * listes partagees pendant la tache normale, jamais dans Load(). Ce
     * garde s'applique meme si le switch de creation est repasse a OFF. */
    if (("road100TourActive" in line) && line.road100TourActive) {
      local tourBroken = ("road100TourNeedsRepair" in line) && line.road100TourNeedsRepair;
      local tourStop = -1;
      if (!("road100TourStops" in line) || typeof line.road100TourStops != "array"
          || line.road100TourStops.len() != 4) {
        tourBroken = true;
      } else {
        tourStop = line.road100TourStops[2];
        if (typeof tourStop != "integer" || !AIMap.IsValidTile(tourStop)
            || !AIRoad.IsRoadStationTile(tourStop)
            || !AICompany.IsMine(AITile.GetOwner(tourStop))) {
          tourBroken = true;
        } else {
          local extraId = AIStation.GetStationID(tourStop);
          if (!AIStation.IsValidStation(extraId)
              || extraId == AIStation.GetStationID(line.stationA)
              || extraId == AIStation.GetStationID(line.stationB)) tourBroken = true;
        }
      }
      if (tourBroken) {
        local allRestored = true;
        local primaryId = AIStation.GetStationID(line.stationA);
        if (AIStation.IsValidStation(primaryId)) {
          foreach (bus in OpexLineVehicleIds(line, primaryId)) {
            if (!AIVehicle.IsValidVehicle(bus)) continue;
            local count = AIOrder.GetOrderCount(bus);
            /* Deux suppressions max, meme si un autre vehicule partage ces
             * ordres. Ne jamais effacer les ordres originaux 0/1. */
            for (local removeCount = 0; count > 2 && removeCount < 2; removeCount++) {
              if (!AIOrder.RemoveOrder(bus, count - 1)) { allRestored = false; break; }
              count = AIOrder.GetOrderCount(bus);
            }
            if (count != 2) allRestored = false;
            if (!allRestored) break;
          }
        }
        if (!allRestored) {
          if (DECISION_LOG) OpexDecide("ROAD100_TOUR", "phase=repair_failed line=" + line.lineId);
          continue;
        }
        line.road100TourActive = false;
        line.road100TourNeedsRepair <- false;
        if (DECISION_LOG) OpexDecide("ROAD100_TOUR", "phase=recover line=" + line.lineId
            + " reason=INVALID_A1 orders=2");
      }
    }
    // Maintenance avant tout veto economique (m1). Invalidation AVANT mutation (M2).
    if (saved && (ROAD_BUS_EXTRA_STOPS_MAX > 0 || ("road1yExtraStops" in line) || ("road1yExtraPending" in line))) {
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexBusDistrictCleanupExtraStop(line);
      OpexBusDistrictReconcileStops(line);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
    }
    if (("expandBlocked" in line) && line.expandBlocked) continue;
    if (("expandRetryCycle" in line) && line.expandRetryCycle > this._taskCycle) continue;
    if (!("depot" in line) || !AIRoad.IsRoadDepotTile(line.depot)) continue;
    if (("deadStreak" in line) && line.deadStreak > 0) continue;
    local have = 0;
    if ("vehCount" in line) {
      have = line.vehCount;
    } else if (("trains" in line)) {
      have = line.trains;
    }
    local target = ("predTrains" in line) ? line.predTrains : (("trains" in line) ? line.trains : 1);
    if (("trains" in line) && line.trains > target) target = line.trains;
    if (target < 1) target = 1;

    /* Une ligne passagers rentable existe deja : plutot que construire un
     * autre depot + 2 terminus, experimenter UN vrai arret complementaire
     * avec StationID autonome et quatre ordres sur la flotte existante.
     * Une absence de site ne change ni la ligne ni ses deux ordres. */

    // Dimensionnement dynamique intelligent base sur les flux physiques
    local stationA = AIStation.GetStationID(line.stationA);
    local stationB = AIStation.GetStationID(line.stationB);
    local validA = AIStation.IsValidStation(stationA);
    local waitingA = validA ? AIStation.GetCargoWaiting(stationA, line.cargo) : 0;
    local validB = AIStation.IsValidStation(stationB);
    local waitingB = validB ? AIStation.GetCargoWaiting(stationB, line.cargo) : 0;
    local freightNote = ("kind" in line) && line.kind == "freight";
    local minRating = 0;
    if (!freightNote) {
      local ratingA = validA ? AIStation.GetCargoRating(stationA, line.cargo) : 100;
      local ratingB = validB ? AIStation.GetCargoRating(stationB, line.cargo) : 100;
      minRating = (ratingA < ratingB) ? ratingA : ratingB;
    }
    local totalWaiting = waitingA + waitingB;

    // Analyse des vehicules de la ligne : y en a-t-il qui attendent a l'arret ?
    local vehicles = OpexLineVehicleIds(line, stationA);
    local isAnyWaiting = false;
    local movingCount = 0;
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      if (AIVehicle.GetCurrentSpeed(v) == 0) {
        isAnyWaiting = true;
      } else movingCount++;
    }

    local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
    local dedupRoad = false;
    if (!("roadReviewCountedMonth" in line) || line.roadReviewCountedMonth != ym) {
      line.roadReviewCountedMonth <- ym;
      dedupRoad = true;
    }

    if (("lastProfit" in line) && line.lastProfit < -200 && have >= 2) {
      if (PROBE_CHRONOLOGY_ENABLED && dedupRoad && CHRONO_NON_EXPANSION_LEDGER != null) {
        CHRONO_NON_EXPANSION_LEDGER.road.loss_hit++;
      }
      continue;
    }

    local capacity = ("capacity" in line && line.capacity > 0) ? line.capacity : 25;
    local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    local extraNeeded = 0;

    /* ROAD100-26 : deux essais sur des lignes distinctes dans l'annee,
     * mais une seule construction. Les villes/stations/origines restent
     * identiques : seul le cote min(nStopsA,B)==1 peut monter a 2.
     * Les attentes sont celles d'une ligne EXISTANTE, jamais un devis. */

    /* ROAD100-28 : la plupart des PAX encore a 1/1 quai ne sont pas
     * eligibles a V26. Deux poses reelles, dans des exercices distincts,
     * preservent A/B, StationIDs, depots, vehicules et ordres. Aucune
     * production de nouveau quartier n'est jamais creditee.
     * Une ligne sans deuxieme pose reste plafonnee a deux bus. */

    if (ROAD_BUS_EXTRA_STOPS_MAX > 0) {
      if (this._saveProjection != null) OpexSaveProjectionDrop(this, line);
      OpexBusDistrictManageStops(this._catalog, line, have, capacity,
          waitingA, waitingB, movingCount, ym);
      if (this._saveProjection != null)
        this._saveProjection[line] <- OpexSaveProjectLine(line);
      money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    }

    if ("road1ySpreadA" in line) OpexRoadSpreadCountStops(line);
    /* Plafond physique historique des arrets. */
    local physicalCap = OpexRoadPhysicalVehicleCap(
        ("nStopsA" in line) ? line.nStopsA : 1, ("nStopsB" in line) ? line.nStopsB : 1);

    if (have >= physicalCap) {
      if (PROBE_CHRONOLOGY_ENABLED && dedupRoad && CHRONO_NON_EXPANSION_LEDGER != null) {
        CHRONO_NON_EXPANSION_LEDGER.road.physical_cap_hit++;
      }
    } else if (isAnyWaiting) {
      if (PROBE_CHRONOLOGY_ENABLED && dedupRoad && CHRONO_NON_EXPANSION_LEDGER != null) {
        CHRONO_NON_EXPANSION_LEDGER.road.congestion_hit++;
      }
    }

    // 1. S'il y a du stock en attente et que les vehicules circulent bien
    if (totalWaiting >= capacity && !isAnyWaiting) {
      extraNeeded = totalWaiting / capacity;
      if (extraNeeded > 3) extraNeeded = 3;
    }
    // 2. Si la note de station s'effondre faute de frequence (distance longue)
    else if (have < physicalCap && !isAnyWaiting) {
      local need = freightNote ? validA && OpexRoadFreightRatingNeedsTruck(line, stationA, vehicles, have, physicalCap, money)
                              : minRating < 65 && money > 35000;
      // 3. Ce que le prochain camion peut charger au depart.
      if (need || ((GAME_DATA_RULES & 4096) && freightNote && !ROAD_ONLY
          ? OpexRoadTruckLoad(line, waitingA, vehicles, money, physicalCap)
          : ("lastProfit" in line) && line.lastProfit > 1000 && money > 60000)) extraNeeded = 1;
    }
    /* La politique d'attente reste soumise a la caisse et au plafond
     * temporel et n'ajoute jamais plus de deux bus par mois. */

    if (("road100PaxBalanceTile" in line)
        && line.road100PaxBalanceTile != null
        && ("kind" in line) && line.kind == "pax") {
      /* Achat a vrai prix, reserve 50k, benefice clos et stock de la ligne.
       * Pas de credit de profit pour le quai ; refleet garde les ordres.
       * Limiter l'achat a deux bus par appel au plafond physique courant. */
      local paxBalanceReserve = 50000;
      if (("lastProfit" in line) && line.lastProfit >= 5000
          && totalWaiting >= 3 * capacity && movingCount > 0
          && !isAnyWaiting && have < physicalCap) {
        local busPrice = 0;
        foreach (bus in vehicles) {
          if (!AIVehicle.IsValidVehicle(bus)) continue;
          busPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(bus));
          if (busPrice > 0) break;
        }
        local wanted = totalWaiting / capacity - have;
        if (wanted > 2) wanted = 2;
        if (wanted > physicalCap - have) wanted = physicalCap - have;
        if (busPrice <= 0) wanted = 0;
        else {
          local canPay = (money - paxBalanceReserve) / busPrice;
          if (wanted > canPay) wanted = canPay;
        }
        if (wanted > 0 && !OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, wanted))
          wanted = 0;
        if (wanted > extraNeeded) extraNeeded = wanted;
      } else if (have >= 2) extraNeeded = 0;
      /* Le refleet historique peut demander plus que la reserve de cash :
       * conserver la meme garde sous le nouveau quai PAX. */
      local busUnitPrice = 0;
      foreach (bus in vehicles) {
        if (AIVehicle.IsValidVehicle(bus)) {
          busUnitPrice = AIEngine.GetPrice(AIVehicle.GetEngineType(bus));
          if (busUnitPrice > 0) break;
        }
      }
      if (busUnitPrice > 0) {
        local affordableAboveReserve = (money - paxBalanceReserve) / busUnitPrice;
        if (extraNeeded > affordableAboveReserve) extraNeeded = affordableAboveReserve;
      } else extraNeeded = 0;
    }
    /* Aucun bus supplementaire sur un bonus de quai purement theorique.
     * Avec 2/2 vrais quais recuperes au debut de la tache, financer
     * au plus deux bus par exercice et conserver 50k de caisse. */

    /* B3 : `physicalCap` garde son ancien nom pour preserver le chemin 0 ; sous le switch pax,
     * sa valeur devient le plafond temporel de flotte. La capacite de quai reste reportee a part. */
    if (have + extraNeeded > physicalCap) extraNeeded = physicalCap - have;
    if (extraNeeded < 0) extraNeeded = 0;

    if (have + extraNeeded > target) target = have + extraNeeded;
    if (target > physicalCap) target = physicalCap;

    /* ROAD1Y : des la premiere annee, le stock reellement en attente
     * commande la flotte, au plus deux vehicules par mois et par ligne,
     * sous un plafond de ROAD1Y_FLEET vehicules par paire de quais. Un
     * vehicule a l'arret qui charge ne bloque pas l'achat. */
    if (ROAD_INITIAL_FLEET_SIZE > 0 && capacity > 0 && movingCount > 0) {
      local road1yStopsA = ("nStopsA" in line) ? line.nStopsA : 1;
      local road1yStopsB = ("nStopsB" in line) ? line.nStopsB : 1;
      local road1yStops = (road1yStopsB < road1yStopsA ? road1yStopsB : road1yStopsA);
      if (road1yStops < 1) road1yStops = 1;
      local fleetPerStop = ROAD_INITIAL_FLEET_SIZE;
      local road1yCap = fleetPerStop * road1yStops;
      local road1yMonth = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
      if (!("road1yMonth" in line) || line.road1yMonth != road1yMonth) {
        local road1yWait = (("kind" in line) && line.kind == "freight") ? waitingA : totalWaiting;
        local road1yWant = road1yWait / capacity;
        if (road1yWant > 2) road1yWant = 2;
        if (have + road1yWant > road1yCap) road1yWant = road1yCap - have;
        if (road1yWant > 0) {
          line.road1yMonth <- road1yMonth;
          if (have + road1yWant > target) target = have + road1yWant;
        }
      }
    }

    /* ROAD1Y truck_fleet : pour les camions fret, la gestion de flotte
     * d'AAAHogEx remplace le plafond fixe 4 x min(quais) ci-dessus. */
    if (saved && (ROAD_ONLY && ("kind" in line) && line.kind == "freight"))
      target = OpexRoadFreightTrimAndTargetFleet(line, have, capacity, waitingA, year);

    if (have >= target) {
      if (PROBE_CHRONOLOGY_ENABLED && dedupRoad && CHRONO_NON_EXPANSION_LEDGER != null && have < physicalCap && !isAnyWaiting) {
        CHRONO_NON_EXPANSION_LEDGER.road.no_demand++;
      }
      if (("needsRefleet" in line) && line.needsRefleet) line.needsRefleet = false;
      continue;
    }
    local refill = OpexRoadRefleet(this._catalog, line, have, target);
    if (refill.added > 0) {
      line.vehCount <- refill.after;
      if (("trains" in line) && line.trains < refill.after) line.trains = refill.after;
      if (refill.after >= target && ("needsRefleet" in line)) line.needsRefleet = false;
      if (PROBE_CHRONOLOGY_ENABLED) {
        if (CHRONO_NON_EXPANSION_LEDGER != null) CHRONO_NON_EXPANSION_LEDGER.road.refill_built += refill.added;
        OpexLogChronologyProbe("phase=fleet_built mode=road line=" + line.lineId + " added=" + refill.added + " total=" + refill.after + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
      }
    } else if (PROBE_CHRONOLOGY_ENABLED) {
      if (CHRONO_NON_EXPANSION_LEDGER != null) {
        if (refill.reason == "CASH") CHRONO_NON_EXPANSION_LEDGER.road.cash_refused++;
        else CHRONO_NON_EXPANSION_LEDGER.road.other_refused++;
      }
      if (refill.reason == "CASH") {
        this._logDedupedCashRefusal("road_refleet", line.lineId, 0, 0, 0, line.stationA, line.stationB, 0, AICompany.GetBankBalance(AICompany.COMPANY_SELF));
      }
    }
    if (DECISION_LOG) {
      if (refill.added > 0) {
        OpexDecide("ROAD_REFLEET", "action=refill line=" + line.lineId + " added=" + refill.added + " total=" + refill.after);
      } else {
        local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
        if (!("lastRefleetRefuseMonth" in line) || line.lastRefleetRefuseMonth != ym) {
          line.lastRefleetRefuseMonth <- ym;
          OpexDecide("ROAD_REFLEET", "action=refuse line=" + line.lineId + " reason=" + refill.reason + " have=" + have + " target=" + target);
        }
      }
    }
    OpexSign(anchor, "RF|" + year + "|" + line.lineId + "|" + refill.added + "|"
                     + (refill.added > 0 ? refill.after : refill.reason));
  }
  if (ROAD_MAIL_ON_PAX_ENABLED) OpexBusDistrictStepMail(this, year);
}
