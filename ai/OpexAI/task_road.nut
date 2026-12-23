// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 : deplace depuis main.nut (passe 1, deplacement pur, aucun corps retouche). */
/* Shared feeder primitives are always loaded; their callers guard admission.
 * Recovery also handles transactions restored after the feature is disabled. */
require("airport_feeder.nut");
require("airport_feeder_dispatch.nut");
require("airport_feeder_depot.nut");
require("airport_feeder_connector.nut");
require("airport_feeder_siting.nut");
require("city_feeder.nut");
require("airport_rail_feeder.nut");
require("airport_rail_feeder_dispatch.nut");
/* Historical road thresholds (review 2026-12-07, step 18 P3-7): four lines
 * per town, cash amounts 35000/60000/1000/50000, profit -200, rating 65 and
 * fallback capacity 25 have no measured derivation cited in that review. */
/* C38 etape 2 : tentative synchrone route, y compris le siting vivant. */
function OpexAI::_tryBuildRoadProject(year, project, rank, passDiscards, anchor, yy)
{
  if (project == null) return { outcome = "no_candidate", discards = passDiscards };
  local i = rank;
      if (!ROAD_BUILD_ENABLED || this._catalog.roadType < 0) {
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = project.src, dst = project.dst, reason = "road_disabled", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      local candidate = project.payload;

      local isSubsidy = ("isSubsidy" in candidate) && candidate.isSubsidy;
      if (isSubsidy) {
        local subId = candidate.subsidyId;
        local today = AIDate.GetCurrentDate();
        local oneWay = ("oneWayDays" in candidate) ? candidate.oneWayDays : -1;
        // Au moment de la construction immediate, la latence d'attente de cycle de batch (30j) est deja ecoulee
        local chantier = ("chantierDays" in candidate)
            ? (candidate.chantierDays - 30) : (OpexSubsidyChantierDays(oneWay) - 30);
        if (chantier < 30) chantier = 30;
        if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)
            || (AISubsidy.GetExpireDate(subId) - today < chantier)) {
          if (DECISION_LOG) {
            OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road reason=subsidy_lost sub=" + subId);
          }
          if (this._activeSubsidies != null && (subId in this._activeSubsidies)) {
            delete this._activeSubsidies[subId];
          }
          this._purgeSubsidyFromProjects(subId);
          if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=raise site=try_build_road_project was=" + (this._portfolioInvalidated ? 1 : 0));
          this._portfolioInvalidated = true;
          this._hadAbandonsThisPass = true;
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      local towns = OpexGetCandidateTownEndpoints(candidate);
      if (PROBE_TOWN_RATING_EXPOSURE) {
        if (towns.srcTown >= 0) OpexObserveTownRatingExposure("road", "build_precheck", towns.srcTown);
        if (towns.dstTown >= 0) OpexObserveTownRatingExposure("road", "build_precheck", towns.dstTown);
      }
      if (candidate.kind == "pax") {
        /* Dernier verrou contre un candidat cache : des qu'une des communes a recu une ligne bus,
         * sa croissance passe exclusivement par une extension de cette ligne. */
        if (((towns.srcTown >= 0 && OpexTownBusPaxServed(this._lines, towns.srcTown)) ||
                (towns.dstTown >= 0 && OpexTownBusPaxServed(this._lines, towns.dstTown)))) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) {
            passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
                                  reason = "town_already_bus_served", extra = "" });
          }
          /* ROAD100-25b : le veto est fonde sur les lignes LIVE, pas sur une
           * faillite de la paire. Demander une reelection en fin de passe
           * (sans tombstone persistant ni faux bump de revision `lines`) :
           * le filtre LIVE de la selection retirera la tete perimee. */
          return { outcome = "rejected", discards = passDiscards };
        }
        local alreadyServed = OpexRoadPairServed(this._lines, candidate.src, candidate.dst);
        if (alreadyServed) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED
              || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "pair_already_served", extra = "" });
          local abandonedKey = OpexAbandonedPairKey(candidate);
          this._markPairAbandoned(abandonedKey);
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexTownRoadLineCount(this._lines, candidate.src) >= 4) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "town_road_line_cap", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexTownRoadLineCount(this._lines, candidate.dst) >= 4) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "town_road_line_cap", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
      } else {
        if (OpexOriginServed(this._lines, candidate.src, true)) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "src_origin_served", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
        if (OpexOriginServed(this._lines, candidate.dst, true)) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "dst_origin_served", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      local abandonedKey = OpexAbandonedPairKey(candidate);
      if ((abandonedKey in this._abandonedPairs)) {
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "abandoned_pair", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }

      local need = OpexEstimFinanceCapital("road", candidate.capital, candidate.distance,
          ("capitalIsActual" in candidate) && candidate.capitalIsActual,
          ("immobilise" in candidate) ? candidate.immobilise : 0);
      local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
      if (money < need) {
        if (PROBE_CHRONOLOGY_ENABLED) this._logDedupedCashRefusal("road", i, candidate.capital, candidate.profitAnnual, candidate.roi, candidate.src, candidate.dst, need, money);
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED
            || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "insufficient_cash", extra = "need=" + need + " cash=" + money });
        return { outcome = "rejected", discards = passDiscards };
      }

      OpexSign(anchor, "IP|" + yy + "|R|" + project.budgetScore + "|" + project.opcodeScore);

      this._budget.begin();
      local planning = OpexRoadPlanFor(this._catalog, candidate);
      local planOps = this._budget.end("build_road_plans");
      local plan = planning.plan;
      local idx = this._nextLineId;
      if (plan == null) {
        if (LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({
          rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
          reason = "plan_failed", detail = planning.reason, extra = ""
        });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=plan_failed detail=" + planning.reason);
        }
        local isAbandonable = true;
        if (isAbandonable) {
          this._markPairAbandoned(abandonedKey);
        }
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|" + planning.reason + "|0");
        OpexSign(anchor, "RB|" + yy + "|" + idx + "|1|" + planOps + "|0");
        return { outcome = "rejected", discards = passDiscards };
      }
      /* ROAD100-20e : eviter le second inventaire natif de quartiers si la
       * geometrie et le type routier n'ont PAS change depuis generation.
       * Le constructeur refait les AITest, la connectivite, la couverture
       * marginale et les controles de caisse APRES pose des racines.
       * Tout changement de facade ou de plan force la relecture complete. */
      local actualDist = AIMap.DistanceManhattan(plan.stopA.tile, plan.stopB.tile);
      if (actualDist < 1) actualDist = 1;
      local economics = OpexRoadLineEconomics(this._catalog, candidate.cargo, actualDist,
                                              candidate.monthly, candidate.engine, candidate.kind,
                                              plan.routeDistance,
                                              0);
      if (EQUIPMENT_ROI_PROBE) {
        OpexProbeRoadEquipmentRoi(this._catalog, candidate, actualDist, plan.routeDistance,
                                 economics, "post_route");
      }
      if (economics == null || economics.profitAnnual <= 0) {
        if (PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "road", src = candidate.src, dst = candidate.dst, reason = "unprofitable_after_siting", extra = "" });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=unprofitable_after_siting");
        }
        this._markPairAbandoned(abandonedKey);
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|ECON|0");
        return { outcome = "rejected", discards = passDiscards };
      }
      /* ROAD100-5 : economie nette REVALIDEE apres selection des deux arrets
       * et du trajet, mais avant de construire la moindre tuile. */
      OpexApplyRoadEconomics(candidate, economics, actualDist);

      if (isSubsidy) {
        candidate.baseRevenueAnnual = economics.revenueAnnual;
        candidate.baseProfitAnnual = economics.profitAnnual;
        candidate.baseRoi = economics.roi;
        local mult = ("effectiveMultiplier" in candidate)
            ? candidate.effectiveMultiplier
            : (("subsidyMultiplier" in candidate) ? candidate.subsidyMultiplier : 1.0);
        local subRev = (economics.revenueAnnual * mult).tointeger();
        local subProfit = subRev - economics.runningAnnual - economics.amortAnnual;
        local freightBonus = ("freightBonus" in candidate) ? candidate.freightBonus : 100;
        local subRoi = (subProfit > 0 && candidate.capital > 0) ? (subProfit * 1000) / candidate.capital : 0;
        if (freightBonus != 100) subRoi = (subRoi * freightBonus) / 100;

        candidate.subsidyRevenueAnnual = subRev;
        candidate.subsidyProfitAnnual = subProfit;
        candidate.subsidyRoi = subRoi;

        // Le candidat actif utilise l'economie subventionnee pour sa premiere annee
        candidate.revenueAnnual = subRev;
        candidate.profitAnnual = subProfit;
        candidate.roi = subRoi;
      }
      if (isSubsidy) {
        local subId = candidate.subsidyId;
        if (!AISubsidy.IsValidSubsidy(subId) || AISubsidy.IsAwarded(subId)) {
          if (DECISION_LOG) {
            OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road reason=subsidy_lost_during_planning sub=" + subId);
          }
          if (this._activeSubsidies != null && (subId in this._activeSubsidies)) {
            delete this._activeSubsidies[subId];
          }
          this._purgeSubsidyFromProjects(subId);
          if (DECISION_LOG) OpexDecide("PORTFOLIO_FLAG", "op=raise site=try_build_road_project_2 was=" + (this._portfolioInvalidated ? 1 : 0));
          this._portfolioInvalidated = true;
          this._hadAbandonsThisPass = true;
          return { outcome = "rejected", discards = passDiscards };
        }
      }
      if (ROAD_ONLY) plan.road1ySpreadLineId <- idx;
      local result = OpexBuildRoadRoute(this._catalog, this._budget, plan, candidate);

      if (PROBE_INVEST_LEDGER_ENABLED) OpexInvestLedgerRecordResult("road", result, candidate.capital);
      OpexSign(anchor, "RB|" + yy + "|" + idx + "|1|" + planOps + "|" + result.opcodes);
      if (ROAD_COST_PROBE) {
        OpexSign(anchor, "RP|" + idx + "|" + result.plannedCapital + "|" + result.actualCost
                               + "|" + (result.ok ? result.vehicles.len() : 0));
      }
      if (!result.ok) {
        if (LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({
          rank = i, mode = "road", src = candidate.src, dst = candidate.dst,
          reason = "build_failed", detail = result.reason, error = result.error, extra = ""
        });
        if (DECISION_LOG) {
          OpexDecide("PROJECT_DISCARD", "rank=" + i + " mode=road src=" + candidate.src + " dst=" + candidate.dst + " reason=build_failed detail=" + result.reason + " error=" + result.error);
        }
        if (OpexBuildFailureIsAbandonable(result)) this._markPairAbandoned(abandonedKey);
        OpexSign(anchor, "RA|" + yy + "|" + idx + "|1|" + result.reason + "|" + result.error);
        return { outcome = "rejected", discards = passDiscards };
      }

      if (DECISION_LOG) {
        foreach (d in passDiscards) {
          OpexDecide("PROJECT_DISCARD", "rank=" + d.rank + " mode=" + d.mode + " src=" + d.src + " dst=" + d.dst + " reason=" + d.reason + (d.extra != "" ? " " + d.extra : ""));
        }
        passDiscards = [];
        local cargoStr = AICargo.GetCargoLabel(candidate.cargo);
        local extraSub = (isSubsidy && ("baseProfitAnnual" in candidate))
            ? (" base_profit=" + candidate.baseProfitAnnual + " base_roi=" + candidate.baseRoi
               + " mult=" + candidate.subsidyMultiplier
               + (("subsidyDuration" in candidate) ? (" dur=" + candidate.subsidyDuration) : "")
               + (("slackDays" in candidate) ? (" slack=" + candidate.slackDays) : ""))
            : "";
        local fleetDiag = ("vehiclesForVolume" in candidate)
            ? (" raw_vehs=" + candidate.vehiclesForVolume
               + " berth_cap=" + (("roadBerthCapacity" in candidate) ? candidate.roadBerthCapacity
                                  : OpexRoadPhysicalVehicleCap(1, 1))
               + " fleet_cap=" + (("roadVehicleCap" in candidate) ? candidate.roadVehicleCap : candidate.trains)
               + " capped_vehs=" + candidate.trains)
            : "";
        OpexDecide("PROJECT_CHOSEN", "rank=" + i + " mode=road kind=" + candidate.kind + " cargo=" + cargoStr + " src=" + candidate.src + " dst=" + candidate.dst + " dist=" + candidate.distance + " cost=" + candidate.capital + " profit=" + candidate.profitAnnual + " roi=" + candidate.roi + fleetDiag + extraSub);
        OpexDecide("ROAD_BUILD", "line=" + idx + " src=" + candidate.src + " dst=" + candidate.dst + " cargo=" + cargoStr + " dist=" + candidate.distance + " profit=" + candidate.profitAnnual + " cost=" + result.cost + " vehicles=" + result.vehicles.len());
      }

      OpexSign(anchor, "OF|" + idx + "|" + candidate.revenueAnnual);
      OpexSign(anchor, "OJ|" + idx + "|" + candidate.runningAnnual);
      OpexSign(anchor, "OK|" + idx + "|" + candidate.amortAnnual);
      OpexSign(anchor, "OQ|" + idx + "|" + candidate.carried + "|" + candidate.trains);
      OpexSign(anchor, "OT|" + idx + "|" + candidate.oneWayDays + "|" + candidate.distance);
      OpexSign(anchor, "PK|" + idx + "|" + (candidate.kind == "pax" ? "P" : "F")
                               + "|" + candidate.monthly);
      OpexSign(anchor, "PC|" + idx + "|" + AICargo.GetCargoLabel(candidate.cargo));
      OpexSign(anchor, "PM|" + idx + "|R|" + candidate.distance + "|"
                               + AICargo.GetCargoLabel(candidate.cargo));
      OpexSign(anchor, "RC|" + yy + "|" + idx + "|1|" + result.cost
                               + "|" + result.vehicles.len());
      if (PROBE_TASK_DISPATCH_TRACE) {
        OpexLogTaskDispatchTrace("ROAD_BUILT", candidate.kind, "-",
                       "line=" + idx + " cost=" + candidate.capital + " dist=" + candidate.distance
                       + " veh=" + result.vehicles.len() + " profit=" + candidate.profitAnnual);
      }
      OpexAirInvalidateSiteValidity();
      this._lines.append({
        stationA = result.stopA, stationB = result.stopB,
        originA = candidate.src, originB = candidate.dst,
        cargo = candidate.cargo,
        predicted = candidate.profitAnnual, iterations = candidate.iterations,
        trains = result.vehicles.len(), trains0 = result.vehicles.len(), distance = candidate.distance, year = year,
        predRevenue = candidate.revenueAnnual, predRunning = candidate.runningAnnual,
        predAmort = candidate.amortAnnual, predCarried = candidate.carried,
        predVehiclesForVolume = ("vehiclesForVolume" in candidate) ? candidate.vehiclesForVolume : candidate.trains,
        predRoadBerthCapacity = ("roadBerthCapacity" in candidate) ? candidate.roadBerthCapacity
                               : OpexRoadPhysicalVehicleCap(1, 1),
        predRoadVehicleCap = ("roadVehicleCap" in candidate) ? candidate.roadVehicleCap : candidate.trains,
        predTrains = candidate.trains, predOneWayDays = candidate.oneWayDays,
        effectiveSpeed = candidate.effectiveSpeed,
        catalogSpeed = candidate.engine.speed,
        bridges = ("bridges" in result && result.bridges != null) ? result.bridges : [],
        mode = "road", kind = candidate.kind, depot = result.depot,
        nStopsA = result.nStopsA, nStopsB = result.nStopsB,
        capacity = ("capacity" in result) ? result.capacity : 25,
        srcTown = ("srcTown" in candidate) ? candidate.srcTown : -1,
        dstTown = ("dstTown" in candidate) ? candidate.dstTown : -1,
        srcIndustry = (candidate.kind == "freight" && candidate.srcTown < 0)
                      ? AIIndustry.GetIndustryID(candidate.src) : -1,
        dstIndustry = (candidate.kind == "freight" && candidate.dstTown < 0)
                      ? AIIndustry.GetIndustryID(candidate.dst) : -1,
        deadStreak = 0, scrapping = false, scrapVehicles = [],
        isLowRatio = ("isLowRatio" in candidate) ? candidate.isLowRatio : false,
        opcodeRatio = ("opcodeRatio" in candidate) ? candidate.opcodeRatio : -1,
        purpose = "profit",
        isSubsidy = (("isSubsidy" in candidate) && candidate.isSubsidy),
        subsidyId = (("subsidyId" in candidate) ? candidate.subsidyId : -1),
        baseProfit = (isSubsidy && ("baseProfitAnnual" in candidate)) ? candidate.baseProfitAnnual : candidate.profitAnnual,
        baseRevenue = (isSubsidy && ("baseRevenueAnnual" in candidate)) ? candidate.baseRevenueAnnual : candidate.revenueAnnual,
        subsidyProfit = (isSubsidy && ("subsidyProfitAnnual" in candidate)) ? candidate.subsidyProfitAnnual : candidate.profitAnnual,
        subsidyRevenue = (isSubsidy && ("subsidyRevenueAnnual" in candidate)) ? candidate.subsidyRevenueAnnual : candidate.revenueAnnual,
        subsidyMultiplier = (isSubsidy && ("subsidyMultiplier" in candidate)) ? candidate.subsidyMultiplier : 1.0,
        lineId = idx,
      });
      if ("road1ySpreadA" in result)
        OpexRoadSpreadCopyFields(result, this._lines[this._lines.len() - 1]);
      if (("road100PaxPortfolio" in result) &&
          result.road100PaxPortfolio != null) {
        local port = result.road100PaxPortfolio;
        local satA = [];
        local satB = [];
        if (("stopsA" in port) && typeof port.stopsA == "array") {
          foreach (t in port.stopsA) satA.append(t);
        }
        if (("stopsB" in port) && typeof port.stopsB == "array") {
          foreach (t in port.stopsB) satB.append(t);
        }
        local sidA = ("stationA" in result && result.stationA != null)
            ? result.stationA : AIStation.GetStationID(result.stopA);
        local sidB = ("stationB" in result && result.stationB != null)
            ? result.stationB : AIStation.GetStationID(result.stopB);
        this._lines[this._lines.len() - 1].rawset("road100PaxPortfolio", {
          stopsA = satA,
          stopsB = satB,
          stationA = sidA,
          stationB = sidB,
        });
      }
      if (("road100PaxInitialBays" in result) &&
          result.road100PaxInitialBays != null)
        this._lines[this._lines.len() - 1].rawset(
            "road100PaxInitialBays", result.road100PaxInitialBays);
      if (LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
      if (("isSubsidy" in candidate) && candidate.isSubsidy) {
        if (this._activeSubsidies != null && (candidate.subsidyId in this._activeSubsidies)) {
          delete this._activeSubsidies[candidate.subsidyId];
        }
        this._purgeSubsidyFromProjects(candidate.subsidyId);
        if (DECISION_LOG) {
          OpexDecide("C42_SUBSIDY_BUILD", "line=" + idx + " sub=" + candidate.subsidyId
                     + " cargo=" + AICargo.GetCargoLabel(candidate.cargo)
                     + " mult=" + (("subsidyMultiplier" in candidate) ? candidate.subsidyMultiplier : 1));
        }
      }
      this._nextLineId++;
      this._bumpLayerRevision("lines", false);
      return { outcome = "built", discards = passDiscards };

}
/* Une ligne routiere a zero (ou trop peu de) vehicules avec arrets et depot encore la :
 * l'infrastructure est payee, auto-renouvellement n'a pas suivi. Mesure, plusieurs campagnes
 * graine 42 : 2 -> 1 -> 0, notes 54 -> -1, plus jamais de reconstitution. On complete jusqu'au
 * predTrains d'origine, borne par les quais de la ligne (2 x min(nStops), sinon
 * OpexRoadPhysicalVehicleCap). Avant _tryBuild : un camion sur une route
 * deja posee rapporte plus, a l'opcode, qu'une ligne neuve. Panneau RF|year|id|added|after
 * (succes) ou RF|year|id|0|REASON (echec). Le chemin historique lit vehCount,
 * recompte au bilan annuel : une destruction peut attendre ce bilan avant remplacement. */
function OpexAI::_refleetRoadLines(year)
{
  /* Cleanup is NOT opt-in: disabling bit4 cannot strand previously recorded
   * partial transactions or their vehicles after Save/Load. */
  if (this._lines != null) {
    OpexAirportRailFeederRecover(this);
    OpexAirportFeederRecover(this);
  }
  if (ROAD_SAVED_STOPS_ACTIVE) {
    // Appel direct avec le this courant, retour non terminal pour garder le cout VM.
    local refleet = ::OpexRoadRefleetWithMailAndBays;
    local result = refleet(year);
    return result;
  }

  local anchor = AIMap.GetTileIndex(1, 1);
  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    if (!("mode" in line) || line.mode != "road") continue;
    if (("scrapping" in line) && line.scrapping) continue;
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
    local waitingA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoWaiting(stationA, line.cargo) : 0;
    local waitingB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoWaiting(stationB, line.cargo) : 0;
    local ratingA = AIStation.IsValidStation(stationA) ? AIStation.GetCargoRating(stationA, line.cargo) : 100;
    local ratingB = AIStation.IsValidStation(stationB) ? AIStation.GetCargoRating(stationB, line.cargo) : 100;
    local minRating = (ratingA < ratingB) ? ratingA : ratingB;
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
    if (!("c50_road_ym" in line) || line.c50_road_ym != ym) {
      line.c50_road_ym <- ym;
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
    else if (minRating < 65 && have < physicalCap && !isAnyWaiting && money > 35000) {
      extraNeeded = 1;
    }
    // 3. Si la ligne est tres rentable (> 1000 GBP) et qu'on a du cash
    else if (("lastProfit" in line) && line.lastProfit > 1000 && have < physicalCap && money > 60000 && !isAnyWaiting) {
      extraNeeded = 1;
    }
    /* La politique d'attente reste soumise a la caisse et au plafond
     * temporel et n'ajoute jamais plus de deux bus par mois. */

    if (("road100PaxBalanceTile" in line)
        && line.road100PaxBalanceTile != null
        && ("kind" in line) && line.kind == "pax") {
      /* Achat a vrai prix, reserve 50k, benefice clos et stock de la ligne.
       * Pas de credit de profit pour le quai ; refleet garde les ordres.
       * Limiter l'achat a deux bus par appel au plafond physique courant. */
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
          local canPay = (money - 50000) / busPrice;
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
        local affordableAboveReserve = (money - 50000) / busUnitPrice;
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
      local road1yCap = ROAD_INITIAL_FLEET_SIZE * road1yStops;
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
}
