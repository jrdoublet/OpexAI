// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Version generee des taches rail, du suivi des lignes et de la file.
function OpexExpandRailLinesEligible(year)
{
  /* rail_lost_guard bit 1 : temoin de levee echantillonne a chaque passe, avant tout retour
   * anticipe, et pas seulement aux tentatives d'achat (parfois espacees de mois). Sans train
   * perdu ouvert, RAIL_LOST_SCAN est faux et la passe ne parcourt pas les lignes. */
  if (RAIL_LOST_SCAN) {
    local lostOpen = 0;
    foreach (lostLine in this._lines)
      if (("lostTrains" in lostLine) && lostLine.lostTrains != null && lostLine.lostTrains.len() > 0)
        lostOpen += OpexRailLostPurge(lostLine, "sample");
    ::RAIL_LOST_SCAN = lostOpen > 0;
  }
  /* Une extension de quai des anciennes sauvegardes bloque les autres
   * selecteurs jusqu'au commit ou au rollback du moteur v2. */
  if (this._railLongV2Pending != null && ("investStall" in this._railLongV2Pending)
      && this._railLongV2Pending.investStall) return;
  /* le bloc RAIL_REFLEET (second train, double voie) vit ici.
   * L'expansion de wagons (rail_expand) a ete figee a 0 et retiree. */
  if (this._railExpansion != null) return;
  if (OpexCoachSelect(this)) return;
  if (OpexRailLoopSelect(this, year)) return;
  if (OpexLongGoodsSelectGrowthLine(this, year)) return;
  /* RAIL-DENSIFY voyageurs (ancien rail_densify_pax=2) : seconde rame par evitement,
   * avant le doublement historique. Une transaction d'extension en cours bloque la suite ci-dessous. */
  if (OpexRailDensifyPaxSelect(this, year)) return;
  /* Declencher le suivi : avant la garde A*, sans prendre son creneau. */
  if (OpexRailGrowSelectLine(this, year)) return;
  /* Une recherche A* en cours (ligne neuve ou upgrade) : ne pas en empiler une seconde. */
  if (this._railSearch != null) return;
  this._budget.begin();
  local decisionOps = this._budget.end("expand_rail_decide");
  OpexSign(AIMap.GetTileIndex(1, 1), "EU|" + (year % 100) + "|0|0|0|0|" + decisionOps);
  {
    local coachBusy = OpexRailGrowBusy(this);
    local growth = this._trainGrowthState != null;
    local densify = this._trainGrowthState != null;
    foreach (line in this._lines) {
        if ((("mode" in line) && line.mode != "rail") || !("wagons" in line) || !("loco" in line) || !("kind" in line)) continue;
        if (coachBusy && ("lineId" in line)
            && this._trainGrowthState.pending.lineId == line.lineId) continue;
        if (("railLoop" in line) && line.railLoop > 0) continue;
        if (growth && line.kind == "freight") continue;
        /* RAIL-DENSIFY voyageurs : une ligne a evitement n'est jamais doublee par-dessus. */
        if (densify && ("lineId" in line)
            && (line.lineId in this._trainGrowthState.loops)) continue;
        /* Plafond historique de 2 trains. */
        if (line.trains >= 2 || line.vehicles.len() >= 2) continue;
        if (("scrapping" in line) && line.scrapping) continue;
        local hasProfit = ("lastProfit" in line) && line.lastProfit > 0;
        if (!hasProfit) continue;
        if (!(line.cargo in this._catalog.wagonByCargo)) continue;
        /* rail_lost_guard bit 1 : ni 2e train (Cas 1) ni doublement avec 2e train (Cas 2). */
        if (OpexRailLineLostBlocked(line, "expand_rail")) continue;

        local wagon = this._catalog.wagonByCargo[line.cargo];
        local waitingA = ("lastWaitingA" in line) ? line.lastWaitingA : 0;
        local waitingB = ("lastWaitingB" in line) ? line.lastWaitingB : 0;
        local waiting = line.kind == "freight" ? waitingA : waitingA + waitingB;

        if (line.trains < 2 && line.vehicles.len() < 2) {
          /* Coefficients historiques 2/4 par wagon, pas par rame ; aucune
           * derivation documentee. */
          local backlogThreshold = line.kind == "freight" ? (2 * wagon.capacity) : (4 * wagon.capacity);
          if (waiting < backlogThreshold) continue;

          // Cas 1 : Ligne deja doublee avec depot2 -> ajout immediat du 2e train
          if (("doubleTrack" in line) && line.doubleTrack == 1 && ("depot2" in line) && line.depot2 != null) {
            local trainCost = line.loco.price + line.wagons * wagon.price + OpexRailSecondaryWagonsPrice(this._catalog, line);
            local need = trainCost;
            local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
            if (money >= need) {
              local secondTrain = OpexBuildSecondTrain(this._catalog, line);
              if (secondTrain.ok) {
                line.vehicles.append(secondTrain.train);
                line.trains = line.vehicles.len();
                line.vehCount <- line.vehicles.len();
                OpexSaveProjectionDrop(this, line);
                if (PROBE_CHRONOLOGY_ENABLED) {
                  if (CHRONO_NON_EXPANSION_LEDGER != null) CHRONO_NON_EXPANSION_LEDGER.rail.second_built++;
                  OpexLogChronologyProbe("phase=fleet_built mode=rail line=" + line.lineId + " added=1 total=" + line.trains + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
                }
                local anchor = AIMap.GetTileIndex(1, 1);
                OpexSign(anchor, "RD|" + (year % 100) + "|" + line.lineId + "|" + line.trains);
                if (DECISION_LOG) {
                  OpexDecide("RAIL_EXPAND", "action=second_train line=" + line.lineId + " trains=" + line.trains);
                }
                return;
              }
            } else if (PROBE_CHRONOLOGY_ENABLED && CHRONO_NON_EXPANSION_LEDGER != null) {
              local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
              if (!("railCashRefusalMonth" in line) || line.railCashRefusalMonth != ym) {
                line.railCashRefusalMonth <- ym;
                CHRONO_NON_EXPANSION_LEDGER.rail.cash_refused++;
              }
            }
          }
          // Cas 2 : Ligne a voie unique -> doublement d'infrastructure et 2e train
          else if ((!("doubleTrack" in line) || line.doubleTrack == 0) &&
                   ("platformA" in line) && ("platformB" in line) &&
                   line.platformA != null && line.platformB != null) {
            if (this._abandonedPairs != null && ("lineId" in line) && (OpexRailUpgradeRejectKey(line.lineId) in this._abandonedPairs)) continue;
            local depotCost = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_DEPOT);
            local trackCost = line.distance * this._catalog.costTrackPerTile + 2 * line.platformLength * this._catalog.costStation + depotCost;
            local trainCost = line.loco.price + line.wagons * wagon.price + OpexRailSecondaryWagonsPrice(this._catalog, line);
            local need = trackCost + trainCost;
            /* rail_upgrade_quote : le dernier besoin exact refuse pour la caisse remplace le forfait
             * tant qu'il est plus haut ; pas de nouvel A* avant que la caisse le couvre. */
            if (("lineId" in line) && (line.lineId in RAIL_UPGRADE_QUOTE_NEED)
                && RAIL_UPGRADE_QUOTE_NEED[line.lineId] > need) need = RAIL_UPGRADE_QUOTE_NEED[line.lineId];
            local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
            if (money >= need) {
              {
                local prep = OpexPrepareUpgradeSearch(line, HARD_ITERATION_CAP);
                local anchor = AIMap.GetTileIndex(1, 1);
                if (!prep.ok) {
                  if (PROBE_CHRONOLOGY_ENABLED && CHRONO_NON_EXPANSION_LEDGER != null) {
                    CHRONO_NON_EXPANSION_LEDGER.rail.prep_failed++;
                  }
                  OpexSign(anchor, "RU|" + (year % 100) + "|" + line.lineId + "|" + prep.reason);
                } else {
                  this._startRailUpgradeSearch(line, prep);
                  return;
                }
              }
            } else if (PROBE_CHRONOLOGY_ENABLED && CHRONO_NON_EXPANSION_LEDGER != null) {
              local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
              if (!("railCashRefusalMonth" in line) || line.railCashRefusalMonth != ym) {
                line.railCashRefusalMonth <- ym;
                CHRONO_NON_EXPANSION_LEDGER.rail.cash_refused++;
              }
            }
          }
        }
      }
    }
}

function OpexRailLineHealthStepPending(owner, year)
{
  if (owner._lines == null) return;
  local now = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(now);
  local sweep = (RAIL_LINE_HEALTH_MONTH != ym);
  if (sweep) RAIL_LINE_HEALTH_MONTH = ym;
  local remedyDone = false;
  foreach (line in owner._lines) {
    if (!sweep) {
      if (remedyDone) break;
      if (typeof line != "table" || !("lhRemedyDue" in line) || !line.lhRemedyDue) continue;
    }
    if (!OpexLineHealthIsRailFreight(line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    local stationId = OpexLineStationId(line, "B");
    if (stationId < 0) continue;

    if (sweep) {
      local lost = OpexLineHealthGet(line, "lhAcceptLost", -1);
      local fix = OpexLineHealthGet(line, "lhFix", null);
      if (OpexLineHealthAccepts(stationId, line.cargo)) {
        if (lost >= 0) {
          OpexLineHealthLog("accept_restored", line, stationId, " lost_date=" + lost
              + " tile=" + (fix != null ? fix.tile : -1)
              + " piece=" + (fix != null ? fix.kind : "none")
              + " tile_accept=" + (fix != null ? fix.accept : -1)
              + " accept_before=0 accept_after=1"
              + " cost=" + (fix != null ? fix.cost : 0));
        }
        /* Une ligne saine ne porte aucun champ lh* hormis l'empreinte de source : rien n'est
         * ecrit tant que l'acceptation tient, et les champs d'une perte passee sont supprimes
         * (cout de Save(), voir OPEX_SAVE_LINE_SKIP dans persist.nut). */
        if (lost >= 0) {
          OpexLineHealthClearAcceptState(line);
          OpexSaveProjectionDrop(owner, line);
        }
      } else if (lost < 0) {
        OpexLineHealthSet(line, "lhAcceptLost", now);
        OpexLineHealthSet(line, "lhRemedyDue", true);
        OpexSaveProjectionDrop(owner, line);
        OpexLineHealthLog("accept_lost", line, stationId, " tile=" + line.stationB
            + " accept_before=1 accept_after=0 cost=0");
      } else if (fix != null) {
        if (now - fix.date >= OpexLineHealthConfirmDays()) {
          /* La piece n'a pas ramene l'acceptation apres un recalcul du moteur : retiree. */
          local acct = AIAccounting();
          local removed = OpexLineHealthRemovePiece(fix);
          local cost = acct.GetCosts();
          acct = null;
          local tried = OpexLineHealthGet(line, "lhTried", []);
          if (tried == null) tried = [];
          tried.append(fix.tile);
          OpexLineHealthSet(line, "lhTried", tried);
          OpexLineHealthSet(line, "lhFix", null);
          OpexLineHealthSet(line, "lhRemedyDue", true);
          OpexSaveProjectionDrop(owner, line);
          OpexLineHealthLog("accept_fix_failed", line, stationId, " tile=" + fix.tile
              + " piece=" + fix.kind + " tile_accept=" + fix.accept
              + " accept_before=0 accept_after=0 cost=" + fix.cost
              + " removed=" + (removed ? 1 : 0) + " remove_cost=" + cost);
        }
      } else {
        local noFix = OpexLineHealthGet(line, "lhNoFix", -1);
        if (noFix >= 0) {
          local rotation = OpexLineHealthRotationDays(line);
          if (now - noFix >= rotation) {
            local detail = " tile=" + line.stationB + " lost_date=" + lost + " no_fix_date=" + noFix
                + " rotation_days=" + rotation + " accept_before=0 accept_after=0 cost=0";
            /* _triggerScrapLine pose toujours scrapping (plus de ligne protegee
             * depuis PUB-25 lot 3b). */
            owner._triggerScrapLine(line, "accept_lost");
            OpexLineHealthLog("accept_scrap", line, stationId, detail);
            continue;
          }
        }
      }
    }

    if (remedyDone || !OpexLineHealthGet(line, "lhRemedyDue", false)) continue;
    if (OpexLineHealthGet(line, "lhRemedyMonth", -1) == ym) continue;
    OpexLineHealthSet(line, "lhRemedyMonth", ym);
    // La pose peut suspendre le script, garder la ligne vivante pendant le remede.
    OpexSaveProjectionDrop(owner, line);
    remedyDone = true;
    local res = OpexLineHealthRemedy(owner, line, stationId);
    if (res == "built") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
    } else if (res == "no_fix") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
      OpexLineHealthSet(line, "lhNoFix", now);
      OpexLineHealthLog("accept_no_fix", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0 rotation_days=" + OpexLineHealthRotationDays(line));
    } else {
      OpexLineHealthLog("accept_retry_cash", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0");
    }
    OpexSaveProjectionDrop(owner, line);
  }
}

function OpexRefillRailFromAirHubsNearby()
{
  if (this._projects == null || this._catalog == null) return;
  local date = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(date);
  local ym = year * 12 + AIDate.GetMonth(date);
  if (REUSE_HUB_LAST_MONTH == ym) return;
  REUSE_HUB_LAST_MONTH = ym;
  if (year < OPEX_START_YEAR + 2) return;
  if (!("candidateGroups" in this._projects) || this._projects.candidateGroups == null) return;
  local cash = OpexAvailableCapital();
  if (cash <= REUSE_HUB_IDLE_CASH_MIN) {
    if (DECISION_LOG) OpexDecide("V217_RAIL_SKIP", "month=" + ym + " reason=cash cash=" + cash);
    return;
  }
  local startable = 0;
  local grid = null;
  // Premier effectif favorable mesure, 30 lignes mixtes + 3 heritees
  // Repli sur les petits reseaux de 13 et 23 lignes.
  const REUSE_HUB_GRID_MIN_LINES = 33;
  local pendingGrid = this._lines != null && this._lines.len() >= REUSE_HUB_GRID_MIN_LINES;
  foreach (key, list in this._projects.candidateGroups) {
    foreach (project in list) {
      if (project == null || project.mode != "rail" || !("payload" in project) || project.payload == null) continue;
      local c = project.payload;
      if (this._abandonedPairs != null && (OpexAbandonedPairKey(c) in this._abandonedPairs)) continue;
      if (pendingGrid) {
        grid = OpexReuseHubSpatialGrid(this);
        pendingGrid = false;
      }
      local close = grid == null ? this._tooClose(c) : OpexReuseHubPairTooClose(this, grid, c);
      if (close.hard >= 0 || close.blocking >= 0) continue;
      startable++;
      if (startable >= REUSE_HUB_POOL_MIN) {
        if (DECISION_LOG) OpexDecide("V217_RAIL_SKIP", "month=" + ym + " reason=pool cash=" + cash);
        return;
      }
    }
  }
  local freightCargos = OpexFreightCargoOrder(this._catalog);
  if (freightCargos.len() == 0) return;
  local nextCargo = 0;
  if (this._lastFreightCargo >= 0) {
    for (local i = 0; i < freightCargos.len(); i++) {
      if (freightCargos[i] == this._lastFreightCargo) {
        nextCargo = (i + 1) % freightCargos.len();
        break;
      }
    }
  }
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  /* La reconstruction aerienne du catalogue peut etre en cours. Elle
   * travaille sur son propre etat et ne lit que le catalogue, les lignes et les abandons. Ne pas
   * rafraichir le catalogue ici (son curseur parcourt les villes) ; le catalogue du jour suffit,
   * comme pour la regeneration mensuelle. */
  this._pruneAbandonedPairs(date);
  this._projects.rawset("freightCargo", freightCargos[nextCargo]);
  REUSE_HUB_REGEN_NO_PAX = true;
  local lateRailRelaxed = false;
  if (RAIL_LATE_RELAX_YEARS > 0) {
    /* vivier vide et caisse oisive, N ans apres le depart. */
    RAIL_LATE_RELAX_TRIGGERED = year >= OPEX_START_YEAR + RAIL_LATE_RELAX_YEARS && cash >= RAIL_LATE_RELAX_MIN_CASH;
    if (RAIL_LATE_RELAX_TRIGGERED && !RAIL_LATE_RELAX_ACTIVE) {
      RAIL_LATE_RELAX_ACTIVE = true;
      /* La reutilisation de la gare d'arrivee est toujours permise. */
      if (DECISION_LOG) OpexDecide("V269", "action=on month=" + ym + " cash=" + cash);
    }
    lateRailRelaxed = RAIL_LATE_RELAX_TRIGGERED;
  }
  this._projects = OpexRegenerateModeProjects(this._projects, this._catalog, this._budget,
      this._lines, this._abandonedPairs, "rail", null, null, -1);
  REUSE_HUB_REGEN_NO_PAX = false;
  if (RAIL_LATE_RELAX_YEARS > 0) RAIL_LATE_RELAX_TRIGGERED = false;
  if (("freightCargo" in this._projects) && this._projects.freightCargo != null) {
    this._lastFreightCargo = this._projects.freightCargo;
  }
  this._ranked = this._projects.rail;
  if (mark != null) {
    local ops = OpexOpsMeasureEnd(mark);
    local n = (this._projects.rail != null && ("candidates" in this._projects.rail)
        && this._projects.rail.candidates != null) ? this._projects.rail.candidates.len() : -1;
    local cargo = (("freightCargo" in this._projects) && this._projects.freightCargo != null)
        ? AICargo.GetCargoLabel(this._projects.freightCargo) : "all";
    local lateRelaxLogSuffix = (RAIL_LATE_RELAX_YEARS > 0) ? (" v269=" + (lateRailRelaxed ? 1 : 0)) : "";
    OpexDecide("V217_RAIL_REFILL", "month=" + ym + " cash=" + cash + " startable=" + startable
        + " cargo=" + cargo + " candidates=" + n + " ops=" + ops + lateRelaxLogSuffix);
  }
}
