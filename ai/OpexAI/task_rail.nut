// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 : deplace depuis main.nut (passe 1, deplacement pur, aucun corps retouche). */
function OpexRailApproachLead(platform, fallbackExit = null)
{
  if (platform == null) return null;
  local exit = ("station_exit" in platform) ? platform.station_exit : fallbackExit;
  if (exit == null) return null;
  if ("lead" in platform) return platform.lead;
  if (("anchor" in platform) && ("step" in platform) && ("length" in platform)) {
    return exit == platform.anchor ? exit - platform.step : exit + platform.step;
  }
  return null;
}
/* Un fait local par quai : la voie de sortie existe-t-elle, combien de branches porte-t-elle,
 * et quel signal regarde le quai ? -1 signifie que l'approche ne peut pas etre lue. */
function OpexRailApproachFacts(platform, fallbackExit = null)
{
  local facts = { rail = 0, tracks = 0, signal = -1 };
  if (platform == null) return facts;
  local exit = ("station_exit" in platform) ? platform.station_exit : fallbackExit;
  if (exit == null) return facts;
  local lead = OpexRailApproachLead(platform, fallbackExit);
  /* Les plateformes secondaires anciennes enregistrent ancre/pas/longueur mais pas lead.
   * stationA2/B2 est leur sortie persistee : on reconstitue exactement le voisin immediat,
   * sans explorer la carte. */
  if (lead == null) return facts;
  if (!AIMap.IsValidTile(lead) || !AIMap.IsValidTile(exit) || AIMap.DistanceManhattan(lead, exit) != 1) return facts;
  facts.rail = AIRail.IsRailTile(lead) ? 1 : 0;
  if (!facts.rail) return facts;
  facts.tracks = OpexTileTrackCount(lead);
  facts.signal = AIRail.GetSignalType(lead, exit);
  return facts;
}
/* C41.8 : PBS seulement. Une approche a deux branches est un aiguillage : le moteur refuse
 * souvent d'y poser un signal et C41.7 ne permet pas encore d'en choisir une branche sure.
 * 2=deja PBS, 1=pose, 0=refus, -1=emplacement non eligible, -2=signal non-PBS existant. */
function OpexRailBuildPbsAtApproach(platform, fallbackExit = null)
{
  if (platform == null) return -1;
  local exit = ("station_exit" in platform) ? platform.station_exit : fallbackExit;
  local lead = OpexRailApproachLead(platform, fallbackExit);
  if (exit == null || lead == null || !AIMap.IsValidTile(exit) || !AIMap.IsValidTile(lead) ||
      AIMap.DistanceManhattan(lead, exit) != 1 || !AIRail.IsRailTile(lead) ||
      AIRail.IsRailStationTile(lead) || AIRail.IsRailDepotTile(lead) || OpexTileTrackCount(lead) != 1) return -1;
  local type = AIRail.GetSignalType(lead, exit);
  if (type == AIRail.SIGNALTYPE_PBS) return 2;
  if (type != AIRail.SIGNALTYPE_NONE) return -2;
  return AIRail.BuildSignal(lead, exit, AIRail.SIGNALTYPE_PBS) ? 1 : 0;
}
function OpexRailDepotFrontFacts(depot)
{
  local facts = { rail = 0, tracks = 0 };
  if (!AIMap.IsValidTile(depot) || !AIRail.IsRailDepotTile(depot)) return facts;
  local front = AIRail.GetRailDepotFrontTile(depot);
  if (!AIMap.IsValidTile(front)) return facts;
  facts.rail = AIRail.IsRailTile(front) ? 1 : 0;
  if (facts.rail) facts.tracks = OpexTileTrackCount(front);
  return facts;
}
/* Compte au plus les quatre voisins contigus. Si `exclude` est fourni (sortie de quai ou depot),
 * `links` est le nombre de branches que le moteur reconnait reellement reliees de l'autre cote de
 * la tuile centrale. Ce n'est pas un pathfinding global. */
function OpexRailLocalLinks(center, exclude = null)
{
  local facts = { rail = 0, branches = 0, links = -1 };
  /* C41.10 : AIMap.IsValidTile leve une erreur Squirrel sur `null` au lieu de rendre faux --
   * crash reproduit le 2026-09-08 (ligne sans platformA2/B2 emettant VehicleLost, leadA2 null
   * passe ici depuis le sondage C41.9 dans _processEvents). Garde ajoutee, aucun changement pour
   * un center non-null : le comportement pour toute tuile valide est inchange. */
  if (center == null || !AIMap.IsValidTile(center) || !AIRail.IsRailTile(center)) return facts;
  facts.rail = 1;
  local xStep = AIMap.GetTileIndex(1, 0);
  local yStep = AIMap.GetTileIndex(0, 1);
  local offsets = [xStep, -xStep, yStep, -yStep];
  if (exclude != null && AIMap.IsValidTile(exclude) && AIMap.DistanceManhattan(exclude, center) == 1) facts.links = 0;
  foreach (offset in offsets) {
    local neighbor = center + offset;
    if (!AIMap.IsValidTile(neighbor) || AIMap.DistanceManhattan(center, neighbor) != 1 || !AIRail.IsRailTile(neighbor)) continue;
    facts.branches++;
    if (facts.links >= 0 && neighbor != exclude && AIRail.AreTilesConnected(exclude, center, neighbor)) facts.links++;
  }
  return facts;
}
/* C41.10 : repare le seul raccord manquant trouve par C41.9 -- PAS n'importe quelle branche non
 * reconnue, seulement le cas ou l'approche n'a RECONNU AUCUNE branche sortante du tout
 * (OpexC41RailLocalLinks(center, exclude).links == 0), exactement le critere de C41.9. Verifie
 * au smoke le 2026-09-08 : un premier essai qui acceptait toute branche non connectee, meme aux
 * cotes de branches deja reconnues (links >= 1), s'est revele reparer des jonctions hors du
 * perimetre du constat C41.9 (a2/b2/depot avec links=1 ou 2, jamais 0) des le premier VehicleLost
 * rencontre -- au-dela de " ce seul raccord ", contrairement a la consigne. Corrige avant tout
 * autre test.
 *
 * Uniquement si UNE seule branche est candidate. Meme prudence que C41.8 pour les aiguillages a
 * plusieurs branches, ou C41.7 ne permet pas encore de choisir une sortie sure : 0 ou plusieurs
 * candidats n'est jamais tente. D'abord AITestMode (le meme AIRail.BuildRail que le reel, sans le
 * payer ni modifier la carte) ; commande reelle seulement si ce test reussit. AreTilesConnected
 * est reverifie APRES la pose reelle : une commande acceptee par le moteur ne garantit pas la
 * connexion recherchee (une piece compatible mais differente peut satisfaire BuildRail).
 * -3 = position illisible (tuiles invalides, pas adjacentes, ou centre non-rail).
 * -2 = links != 0 (hors perimetre C41.9), ou 0/plusieurs branches candidates (rien a faire, ou
 *      ambigu -- jamais tente).
 * -4 = AITestMode accepte, mais la commande reelle refuse la pose.
 *  0 = AITestMode refuse la pose.
 *  1 = pose reelle et connexion confirmees.
 *  2 = pose reelle acceptee mais connexion toujours absente (a investiguer). */
function OpexRailRepairJunction(center, exclude)
{
  if (center == null || exclude == null || !AIMap.IsValidTile(center) || !AIMap.IsValidTile(exclude)
      || AIMap.DistanceManhattan(exclude, center) != 1 || !AIRail.IsRailTile(center)) return -3;
  local facts = OpexRailLocalLinks(center, exclude);
  if (facts.links != 0) return -2;
  local xStep = AIMap.GetTileIndex(1, 0);
  local yStep = AIMap.GetTileIndex(0, 1);
  local offsets = [xStep, -xStep, yStep, -yStep];
  local candidate = null;
  local nCandidates = 0;
  foreach (offset in offsets) {
    local neighbor = center + offset;
    if (!AIMap.IsValidTile(neighbor) || AIMap.DistanceManhattan(center, neighbor) != 1 ||
        neighbor == exclude || !AIRail.IsRailTile(neighbor)) continue;
    nCandidates++;
    candidate = neighbor;
  }
  if (nCandidates != 1) return -2;
  local testOk = false;
  {
    local testMode = AITestMode();
    testOk = AIRail.BuildRail(exclude, center, candidate);
  }
  if (!testOk) return 0;
  if (!AIRail.BuildRail(exclude, center, candidate)) return -4;
  return AIRail.AreTilesConnected(exclude, center, candidate) ? 1 : 2;
}

/* C38 etape 2 : une tentative rail est une transaction explicite. Le balayage decide
 * seulement quoi faire ensuite ; cette fonction decide si le candidat a ete construit,
 * refuse, ou suspendu par A*. `passDiscards` reste une reference partagee pour
 * conserver le journal dans le meme ordre que le passage historique. */
function OpexAI::_tryBuildRailProject(year, project, rank, builtCount, passDiscards, anchor, yy)
{
  if (project == null) return { outcome = "no_candidate", discards = passDiscards };
  /* Bit 4 : tant que le job EB14 rail vit, seule une cle republiee part. */
  if (OpexAsyncDeferUnpublishedRail(this, project))
    return { outcome = "deferred", discards = passDiscards };
  local i = rank;
      local candidate = project.payload;
      /* Trace prepare pendant l'annee AIR : il n'est pas dans best. S'il y
       * reapparait quand meme, on refuse sans lancer d'A* et sans stopper la passe. */
      local c121PrepPlan = false;
      if ((MODE_AIR && MODE_RAIL) && candidate != null
          && ("c121PrepStock" in candidate) && candidate.c121PrepStock
          && ("railPlan" in candidate) && candidate.railPlan != null) {
        local stillFirstYear = OPEX_AIR_CAT_FIRST_YEAR_ACTIVE;
        if (!stillFirstYear && this._generationStageMonth >= 0
            && AIDate.GetYear(AIDate.GetCurrentDate()) == (this._generationStageMonth - 1) / 12) {
          stillFirstYear = true;
        }
        /* MODE-PRIORITAIRE : rail prioritaire, le trace prepare se construit des maintenant. */
        if (OpexModePrioRailFirst()) stillFirstYear = false;
        if (stillFirstYear) {
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
            passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst,
                                  reason = "rail_prep_held", extra = "" });
          return { outcome = "rejected", discards = passDiscards };
        }
        c121PrepPlan = true;
      }
      if (this._railSearch != null && !c121PrepPlan
          && (!("railPlan" in candidate) || candidate.railPlan == null)) {
        /* OpexMakeCandidate recoit originServed = (longGood != null) : tout candidat
         * V233L porte originServed vrai sans reutiliser de gare. Son refus pour creneau
         * occupe a son propre evenement ; journal seul, aucun effet sur la decision. */
        if (DECISION_LOG && OpexIsLongGoodsCandidate(candidate)) {
          OpexLongGoodsLog("SEARCH_BUSY", "src=" + candidate.src + " dst=" + candidate.dst
                       + " rank=" + i
                       + " old_kind=" + (("kind" in this._railSearch) ? this._railSearch.kind : "-")
                       + " old_phase=" + (("phase" in this._railSearch) ? this._railSearch.phase : "-")
                       + " old_v233l=" + (("candidate" in this._railSearch)
                           && OpexIsLongGoodsCandidate(this._railSearch.candidate) ? 1 : 0));
        } else if (DECISION_LOG && ("originServed" in candidate) && candidate.originServed) {
          OpexDecide("RAIL_REUSE_BLOCKED_SEARCH", "src=" + candidate.src + " dst=" + candidate.dst
                     + " rank=" + i
                     + " old_kind=" + (("kind" in this._railSearch) ? this._railSearch.kind : "-")
                     + " old_phase=" + (("phase" in this._railSearch) ? this._railSearch.phase : "-")
                     + " old_reuse=" + (("candidate" in this._railSearch)
                         && this._railSearch.candidate != null
                         && ("originServed" in this._railSearch.candidate)
                         && this._railSearch.candidate.originServed ? 1 : 0));
        }
      }
      if (!c121PrepPlan && builtCount > 0 && ("railPlan" in candidate)) {
        /* Le trace A* memorise vise la carte de la generation. Le premier chantier peut avoir
         * occupe un quai, un depot ou une tuile du trace ; le jeter force OpexBuildLine a
         * replanifier sur la carte vivante. Inerte pour maxBatch=1, precedent mesure.
         * Un trace de preparation C121 est revalide plus bas au lieu d'etre jete. */
        /* `ok` peut manquer a un railPlan (cf. :173, projects_generation.nut:525) : en Squirrel,
         * lire une cle absente leve une exception, et ce journal ne tourne que sous sonde. */
        if (DECISION_LOG
            && candidate.railPlan != null) OpexDecide("RAIL_PLAN_DROP", "src=" + candidate.src + " dst=" + candidate.dst + " kind=" + candidate.kind + " rank=" + rank + " builtCount=" + builtCount + " ok=" + ((!("ok" in candidate.railPlan)
            || candidate.railPlan.ok) ? 1 : 0));
        candidate.railPlan = null;
      }
      /* Une recherche est deja en cours (autre candidat, ou upgrade) : ne pas en lancer une
       * seconde, et laisser air/route du portefeuille tourner. Un trace de preparation
       * deja depose a son railPlan : on le pose sans nouvel A*, meme si une autre
       * recherche occupe le slot. */
      local searchBlocked = (this._railSearch != null);
      if (searchBlocked && !c121PrepPlan) {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "search_in_progress");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("early", candidate, "search_in_progress", 0, 0, 0, i);
        if (RAIL_FAILURE_AUDIT) OpexRailSearchBlockerAudit(candidate, this._railSearch, project, i);
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "search_in_progress", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      if (c121PrepPlan) {
        local prepMark = OpexOpsMeasureBegin();
        local reval = this._revalidateRailStockPlan(candidate, candidate.railPlan);
        local prepOps = OpexOpsMeasureEnd(prepMark);
        local prepTicks = AIController.GetTick() - prepMark.tick;
        if (!reval.ok) {
          if (reval.reason == "cash" || reval.reason == "no_vehicle_slot") {
            if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
              passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst,
                                    reason = "rail_prep_" + reval.reason, extra = "" });
            return { outcome = "rejected", discards = passDiscards };
          }
          this._airYearPrepDropStock(candidate, reval.reason, prepOps, prepTicks);
          c121PrepPlan = false;
          if (this._railSearch != null) {
            if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
              passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst,
                                    reason = "search_in_progress", extra = "prep_dropped" });
            return { outcome = "rejected", discards = passDiscards };
          }
        }
      }
      local abandonedKey = OpexAbandonedPairKey(candidate);
      if ((abandonedKey in this._abandonedPairs)) {
        /* rail_fail_memory bit 2 : journal seul, le couple est ecarte par son refroidissement
         * issu d'un DOUBLEFAIL V233L paye (meme date que la signature memorisee). */
        if (DECISION_LOG) OpexRailMemDoubleCooldownLog(this, candidate, abandonedKey);
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "abandoned_pair");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("early", candidate, "abandoned_pair", 0, 0, 0, i);
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "abandoned_pair", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      /* La selection peut survivre a plusieurs releves de l'usine. Verifier
       * l'offre avant A*, sans interdire le trajet au prochain releve. */
      if (OpexIsLongGoodsCandidate(candidate) && !OpexLongGoodsRecheckBeforeBuild(candidate, null, true)) {
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)
          passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst,
                                reason = "stale_supply", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      /* M4/16.2 : aucun A* ni devis terrain pour un projet qui ne pourra physiquement acheter
       * aucun train. OpexExecuteRailPlan refait la meme garde juste avant la premiere depense pour
       * couvrir la course avec une recherche reprenable. */
      if (!OpexRailVehicleSlotAvailable()) {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "vehicle_limit");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("early", candidate, "vehicle_limit", 0, 0, 0, i);
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "vehicle_limit", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      local towns = OpexGetCandidateTownEndpoints(candidate);
      if (PROBE_TOWN_RATING_EXPOSURE) {
        if (towns.srcTown >= 0) OpexObserveTownRatingExposure("rail", "build_precheck", towns.srcTown);
        if (towns.dstTown >= 0) OpexObserveTownRatingExposure("rail", "build_precheck", towns.dstTown);
      }


      if (!("joinPlatform" in candidate)) {
        this._tryAttachSharedDest(candidate);
      }
      /* rail_fail_memory (defaut 1 depuis le 02/12) : refus avant toute recherche quand le meme trajet a
       * echoue sous un autre cargo, ou quand le site source / destination a manque. Place
       * apres _tryAttachSharedDest : un quai joint a sa propre recherche de site. */
      if (!(("railPlan" in candidate) && candidate.railPlan != null)) {
        local memReject = OpexRailMemPreCheck(this, candidate, abandonedKey);
        if (memReject != null) {
          if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY", "cause=" + memReject.cause + " key=" + memReject.key
              + " pair=" + abandonedKey + " src=" + candidate.src + " dst=" + candidate.dst);
          OpexRailMemInheritPair(this, abandonedKey, memReject.entry);
          if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "rail_fail_memory");
          if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("early", candidate, "rail_fail_memory", 0, 0, 0, i);
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "rail_fail_memory", extra = "cause=" + memReject.cause });
          return { outcome = "rejected", discards = passDiscards };
        }
      }

      local close = this._tooClose(candidate);
      if (close.hard >= 0) {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "too_close_hard");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("precheck", candidate, "too_close_hard", 0, 0, 0);
        if (DECISION_LOG || LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED
            || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "too_close_hard", extra = "" });
        this._markPairAbandoned(OpexAbandonedPairKey(candidate));
        return { outcome = "rejected", discards = passDiscards };
      }
      if (close.blocking >= 0) {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "too_close_no_join");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("precheck", candidate, "too_close_no_join", 0, 0, 0);
        if (DECISION_LOG || LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED
            || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "too_close_no_join", extra = "" });
        this._markPairAbandoned(OpexAbandonedPairKey(candidate));
        return { outcome = "rejected", discards = passDiscards };
      }

      local need = OpexEstimFinanceCapital("rail", candidate.capital, candidate.distance,
          ("capitalIsActual" in candidate) && candidate.capitalIsActual,
          ("immobilise" in candidate) ? candidate.immobilise : 0);
      local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
      local lowCash = (money < need);
      /* G3S2 : pour le chemin reprenable sans railPlan, la recherche A* ne coute aucune
       * tresorerie et le cash peut arriver pendant les tranches. On ne saute que le chemin
       * non reprenable (construction immediate). _consumeRailSearch verifiera la caisse a
       * la fin. */
      local willStartSearch = !(("railPlan" in candidate) && candidate.railPlan != null);
      if (lowCash && !willStartSearch) {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "insufficient_cash");
        if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("early", candidate, "insufficient_cash", 0, 0, 0, i);
        if (PROBE_CHRONOLOGY_ENABLED) this._logDedupedCashRefusal("rail", i, candidate.capital, candidate.profitAnnual, candidate.roi, candidate.src, candidate.dst, need, money);
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED
            || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "insufficient_cash", extra = "need=" + need + " cash=" + money });
        return { outcome = "rejected", discards = passDiscards };
      }

      /* v233l_reemit : la tentative commence ici (A* ou trace deja pret), quelle qu'en
       * soit l'issue ; le couple quitte la table des couples reproposes. */
      if (OpexIsLongGoodsCandidate(candidate))
        OpexLongGoodsDropReemitKey(OpexAbandonedPairKey(candidate), "attempt");
      OpexSign(anchor, "IP|" + yy + "|T|" + project.budgetScore + "|" + project.opcodeScore);

      local alternativeRatio = MIN_RATIO;
      local hardCap = HARD_ITERATION_CAP;
      local posPacked = i * TOP_K + this._projects.best.len();
      if (!(("railPlan" in candidate) && candidate.railPlan != null)) {
        if (DECISION_LOG) {
          foreach (d in passDiscards) {
            OpexDecide("PROJECT_DISCARD", "rank=" + d.rank + " mode=" + d.mode + " src=" + d.src + " dst=" + d.dst + " reason=" + d.reason + (d.extra != "" ? " " + d.extra : ""));
          }
          /* Meme contrat qu'air/route/eau : une fois ces rejets publies avant le choix,
           * ils ne doivent pas etre republies au candidat/tour suivant. */
          passDiscards = [];
          local cargoStr = AICargo.GetCargoLabel(candidate.cargo);
          OpexDecide("PROJECT_CHOSEN", "rank=" + i + " mode=rail kind=" + candidate.kind + " cargo=" + cargoStr + " src=" + candidate.src + " dst=" + candidate.dst + " dist=" + candidate.distance + " cost=" + candidate.capital + " profit=" + candidate.profitAnnual + " roi=" + candidate.roi);
        }
        local start = this._startRailSearch(candidate, alternativeRatio, hardCap, posPacked);
        if (start.pending) return { outcome = "pending", discards = passDiscards };
        if (("memoryReject" in start)) {
          /* rail_fail_memory : plans identiques a ceux de l'echec memorise, aucune recherche
           * lancee ; le couple a deja ete remarque par _startRailSearch. */
          if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "rail_fail_memory", extra = "cause=" + start.memoryReject });
          return { outcome = "rejected", discards = passDiscards };
        }
        /* Le candidat n'a pas encore cette cle dans le chemin qui termine sa
         * recherche dans le meme tour : creation de slot Squirrel avec `<-`. */
        candidate.railPlan <- start.plan;
      }
      local railPlanRef = ("railPlan" in candidate) ? candidate.railPlan : null;
      local result = OpexBuildLine(this._catalog, this._budget, candidate, alternativeRatio, hardCap);
      if (result.reason == "CASH") {
        if (OPEX_AIR_FLEET_SHADOW_PROBE) OpexAirFleetShadowRailPath(project, i, "rejected", "cash_at_build");
        if (DECISION_LOG || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL) passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst, reason = "cash_at_build", extra = "" });
        return { outcome = "rejected", discards = passDiscards };
      }
      if (railPlanRef == null && ("railPlan" in candidate)) railPlanRef = candidate.railPlan;
      if (("railPlan" in candidate)) candidate.railPlan = null;

      local recorded = this._recordRailAttempt(candidate, result, posPacked, year, railPlanRef);
      if (c121PrepPlan && candidate != null && this._railReadyStock != null
          && ("kind" in candidate) && ("cargo" in candidate)
          && ("src" in candidate) && ("dst" in candidate)) {
        local prepKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
        if (prepKey in this._railReadyStock) delete this._railReadyStock[prepKey];
        this._airYearPrepRememberStock();
      }
      if (!recorded && (DECISION_LOG || LEDGER_SCARCITY_ENABLED || PROBE_INVEST_LEDGER_ENABLED || MONTHLY_FUNNEL)) {
        local failReason = ("reason" in result && result.reason != "") ? result.reason : "build_failed";
        local failError = ("error" in result) ? result.error : 0;
        passDiscards.append({ rank = i, mode = "rail", src = candidate.src, dst = candidate.dst,
                              reason = failReason, extra = "", error = failError });
      }
      return { outcome = recorded ? "built" : "rejected", discards = passDiscards };

}
/* Choisit au plus UNE expansion par an. L'infrastructure est deja payee et aucun pathfinder ne
 * tourne : le classement porte donc sur le gain annuel marginal, les candidats ayant tous le
 * meme ordre de grandeur d'opcodes. Le revenu a capacite pleine de N+1 wagons est recale par le
 * revenu REEL de N wagons ; ce ratio conserve la physique (traction, temps, capacite) sans croire
 * la demande pax surestimee du catalogue. */
function OpexAI::_expandRailLines(year)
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
  /* G6S1 : le bloc RAIL_REFLEET (second train, double voie) vit ici.
   * L'expansion de wagons (rail_expand) a ete figee a 0 et retiree. */
  if (this._railExpansion != null) return;
  if (OpexCoachSelect(this)) return;
  if (OpexRailLoopSelect(this, year)) return;
  if (OpexLongGoodsSelectGrowthLine(this, year)) return;
  /* RAIL-DENSIFY voyageurs (ancien rail_densify_pax=2) : seconde rame par evitement V284,
   * avant le doublement historique. Une transaction V284 en cours bloque la suite ci-dessous. */
  if (OpexRailDensifyPaxSelect(this, year)) return;
  /* Port du declencheur V270 c71b707 : avant la garde A*, sans prendre son creneau. */
  if (OpexRailGrowSelectLine(this, year)) return;
  /* Une recherche A* en cours (ligne neuve ou upgrade) : ne pas en empiler une seconde. */
  if (this._railSearch != null) return;
  this._budget.begin();
  local decisionOps = this._budget.end("expand_rail_decide");
  OpexSign(AIMap.GetTileIndex(1, 1), "EU|" + (year % 100) + "|0|0|0|0|" + decisionOps);
  {
    foreach (line in this._lines) {
        if (OpexRailGrowBusy(this) && ("lineId" in line)
            && this._v284State.pending.lineId == line.lineId) continue;
        if (("railLoop" in line) && line.railLoop > 0) continue;
        if (this._v284State != null && ("kind" in line) && line.kind == "freight") continue;
        /* RAIL-DENSIFY voyageurs : une ligne a evitement n'est jamais doublee par-dessus. */
        if (this._v284State != null && ("lineId" in line)
            && (line.lineId in this._v284State.loops)) continue;
        if ((("mode" in line) && line.mode != "rail") || !("wagons" in line) || !("loco" in line) || !("kind" in line)) continue;
        /* V181 retire (defaut 0) : plafond historique de 2 trains. */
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
           * derivation citee en revue du 07/12, etape 27 P3-1. */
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
              if (!("c50_rail_cash_ym" in line) || line.c50_rail_cash_ym != ym) {
                line.c50_rail_cash_ym <- ym;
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
              if (!("c50_rail_cash_ym" in line) || line.c50_rail_cash_ym != ym) {
                line.c50_rail_cash_ym <- ym;
                CHRONO_NON_EXPANSION_LEDGER.rail.cash_refused++;
              }
            }
          }
        }
      }
    }
}

/* Avance la transaction sans attente bloquante. Tant que la rame est loin du depot, elle garde
 * ses ordres et son revenu normaux ; l'ordre d'arret temporaire n'est injecte qu'a l'approche. */
function OpexAI::_continueRailExpansion()
{
  if (this._railExpansion == null) return false;
  local state = this._railExpansion;
  local line = this._findLineById(state.lineId);
  local anchor = AIMap.GetTileIndex(1, 1);
  local year = AIDate.GetYear(AIDate.GetCurrentDate()) % 100;
  this._budget.begin();

  if (line == null || !AIVehicle.IsValidVehicle(state.vehicle)) {
    state.ops += this._budget.end("expand_rail_build");
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|V|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }

  if (state.phase == "resume") {
    local resumed = AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    if (resumed) {
      OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|K|" + state.ops + "|" + state.cost);
      this._railExpansion = null;
    } else {
      if (!("resumeAttempts" in state)) state.resumeAttempts <- 0;
      state.resumeAttempts++;
      if (state.resumeAttempts >= 3) {
        line.expandRetryCycle <- this._taskCycle + 3;
        OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|R|" + state.ops
                         + "|" + AIError.GetLastError());
        this._railExpansion = null;
      }
    }
    return true;
  }

  if (state.phase == "approach") {
    if (AIVehicle.IsStoppedInDepot(state.vehicle)) {
      state.phase = "depot";
    } else {
      if (AIDate.GetCurrentDate() - state.decisionDate > state.waitDays) {
        state.ops += this._budget.end("expand_rail_dispatch");
        line.expandStreak <- 0;
        line.expandRetryCycle <- this._taskCycle + 3;
        OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|W|" + state.ops + "|0");
        this._railExpansion = null;
        return true;
      }
      if (!("depot" in line) || !AIRail.IsRailDepotTile(line.depot) ||
          AIMap.DistanceManhattan(AIVehicle.GetLocation(state.vehicle), line.depot)
              > RAIL_EXPAND_APPROACH_TILES) {
        state.ops += this._budget.end("expand_rail_dispatch");
        return true;
      }

      local dispatched = false;
      local position = AIOrder.ResolveOrderPosition(state.vehicle, AIOrder.ORDER_CURRENT);
      if (position != AIOrder.ORDER_INVALID &&
          AIOrder.InsertOrder(state.vehicle, position, line.depot, AIOrder.OF_STOP_IN_DEPOT)) {
        if (AIOrder.SkipToOrder(state.vehicle, position)) {
          dispatched = true;
          state.temporaryOrder = true;
          state.temporaryOrderPosition = position;
        } else {
          AIOrder.RemoveOrder(state.vehicle, position);
        }
      }
      if (!dispatched) {
        /* rail_double_link bit 1 : ligne convertie, envoi garde ; refus sans commande ni
         * tentative comptee, retente au passage suivant jusqu'a l'echeance waitDays (W). */
        local sent = OpexRailDoubleLinkSend(line, state.vehicle, "expand", true);
        if (sent == "deferred") {
          state.ops += this._budget.end("expand_rail_dispatch");
          return true;
        }
        dispatched = sent == "sent";
      }
      state.dispatchAttempts++;
      state.ops += this._budget.end("expand_rail_dispatch");
      if (!dispatched) {
        if (state.dispatchAttempts >= 3) {
          line.expandRetryCycle <- this._taskCycle + 3;
          OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|G|" + state.ops
                           + "|" + AIError.GetLastError());
          this._railExpansion = null;
        }
        return true;
      }
      state.phase = "depot";
      state.startDate = AIDate.GetCurrentDate();
      return true;
    }
  }

  if (!AIVehicle.IsStoppedInDepot(state.vehicle)) {
    if (AIDate.GetCurrentDate() - state.startDate > RAIL_EXPAND_TIMEOUT_DAYS) {
      if (state.temporaryOrder &&
          AIOrder.IsValidVehicleOrder(state.vehicle, state.temporaryOrderPosition)) {
        AIOrder.RemoveOrder(state.vehicle, state.temporaryOrderPosition);
      } else {
        /* Deuxieme appel = annulation documentee de l'ordre depot automatique ; ligne
         * convertie : seulement un arret au depot (OpexRailDoubleLinkCancel). */
        OpexRailDoubleLinkCancel(line, state.vehicle, "expand_timeout");
      }
      state.ops += this._budget.end("expand_rail_build");
      line.expandStreak <- 0;
      line.expandRetryCycle <- this._taskCycle + 3;
      OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|T|" + state.ops + "|0");
      this._railExpansion = null;
      return true;
    }
    state.ops += this._budget.end("expand_rail_build");
    return true;
  }

  if (state.temporaryOrder) {
    if (AIOrder.IsValidVehicleOrder(state.vehicle, state.temporaryOrderPosition) &&
        AIOrder.IsGotoDepotOrder(state.vehicle, state.temporaryOrderPosition)) {
      if (!AIOrder.RemoveOrder(state.vehicle, state.temporaryOrderPosition)) {
        /* Ne jamais abandonner un train arrete avec notre ordre temporaire encore attache. */
        state.ops += this._budget.end("expand_rail_build");
        return true;
      }
    }
    state.temporaryOrder = false;
  }

  local depot = AIVehicle.GetLocation(state.vehicle);
  if (!AIRail.IsRailDepotTile(depot)) {
    AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    line.expandStreak <- 0;
    line.expandRetryCycle <- this._taskCycle + 3;
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|D|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }
  local wagonPrice = AIEngine.GetPrice(state.wagonId);
  if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < wagonPrice) {
    AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|C|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }

  local cashBefore = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  state.commitStage = "build_started";
  state.pendingWagon = -1;
  local car = AIVehicle.BuildVehicle(depot, state.wagonId);
  if (!AIVehicle.IsValidVehicle(car)) {
    state.commitStage = "idle";
    AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    line.expandStreak <- 0;
    line.expandRetryCycle <- this._taskCycle + 3;
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|B|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }

  state.pendingWagon = car;
  state.commitStage = "wagon_built";
  if (AIVehicle.GetLength(state.vehicle) + AIVehicle.GetLength(car) > line.platformLength * 16) {
    AIVehicle.SellVehicle(car);
    state.pendingWagon = -1;
    state.commitStage = "idle";
    AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    line.expandStreak <- 0;
    line.expandBlocked <- true;
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|L|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }
  if (!AIVehicle.MoveWagon(car, 0, state.vehicle, 0)) {
    if (AIVehicle.IsValidVehicle(car)) AIVehicle.SellVehicle(car);
    state.pendingWagon = -1;
    state.commitStage = "idle";
    AIVehicle.StartStopVehicle(state.vehicle);
    state.ops += this._budget.end("expand_rail_build");
    line.expandStreak <- 0;
    line.expandRetryCycle <- this._taskCycle + 3;
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|M|" + state.ops + "|0");
    this._railExpansion = null;
    return true;
  }

  state.pendingWagon = -1;
  state.commitStage = "wagon_moved";
  state.cost = cashBefore - AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  line.wagons = state.newWagons;
  line.wagonId <- state.wagonId;
  line.effectiveSpeed = state.newSpeed;
  line.predOneWayDays = state.newOneWayDays;
  line.headwayDays = 2 * state.newOneWayDays;
  line.expandStreak <- 0;
  local expansionCount = ("railExpansions" in line) ? line.railExpansions : 0;
  line.railExpansions <- expansionCount + 1;
  line.lastExpansionYear <- AIDate.GetYear(AIDate.GetCurrentDate());
  state.commitStage = "metadata_done";
  state.phase = "resume";
  local resumed = AIVehicle.StartStopVehicle(state.vehicle);
  state.ops += this._budget.end("expand_rail_build");
  if (resumed) {
    OpexSign(anchor, "EX|" + year + "|" + state.lineId + "|K|" + state.ops + "|" + state.cost);
    this._railExpansion = null;
  }
  return true;
}
/* Demarre une recherche A* ferroviaire reprenable. Premiere tranche dans ce tour ; si elle
 * ne suffit pas, l'etat vit dans this._railSearch et _continueRailSearch reprend au suivant.
 * Fonction de classe, pas une closure : Squirrel ne capture jamais les locales englobantes. */
function OpexAI::_startRailSearch(candidate, alternativeRatio, hardCap, posPacked)
{
  local plan = OpexPrepareRailRoute(this._catalog, this._budget, candidate, alternativeRatio, hardCap);
  if (plan.plansA == null) return { pending = false, plan = plan };
  /* rail_fail_memory (defaut 1 depuis le 02/12) : un couple qui revient apres un echec memorise (ABND, NOPA,
   * NOPLAN2) n'est relance que si ses plans de quai ont change. Les plans sont deja payes
   * (phaseOps.plans) ; le controle n'ajoute qu'un parcours des leads, bien moins qu'une
   * recherche abandonnee. Plans identiques : _markPairAbandoned prolonge le refroidissement.
   * Bit 2 : la meme signature, posee par un DOUBLEFAIL V233L paye (reason DOUBLEFAIL), refuse
   * de la meme facon une pose double sur les memes plans (cause double_same_plans). */
  {
    local memPairKey = OpexAbandonedPairKey(candidate);
    local sigKey = "railmem|sig|" + memPairKey;
    if (sigKey in this._abandonedPairs) {
      local stored = this._abandonedPairs[sigKey];
      local sig = OpexRailMemSignature(plan);
      if (typeof stored == "table" && ("sig" in stored) && stored.sig == sig) {
        local storedReason = ("reason" in stored) ? stored.reason : "ABND";
        local cause = storedReason == "NOPLAN2" ? "noplan" : (storedReason == "DOUBLEFAIL" ? "double_same_plans" : "same_plans");
        if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY", "cause=" + cause + " key=" + sigKey
            + " pair=" + memPairKey + " src=" + candidate.src + " dst=" + candidate.dst
            + " sig=" + sig + " plans_ops=" + plan.phaseOps.plans);
        this._markPairAbandoned(memPairKey);
        /* Nouveau refroidissement du couple : la signature DOUBLEFAIL en reprend la date. */
        if (("at" in stored)) stored.at = this._abandonedPairs[memPairKey].date;
        OpexRailMemRecord(this, candidate, storedReason, plan);
        plan.reason = "SAMEPLANS";
        return { pending = false, plan = plan, memoryReject = cause };
      }
      delete this._abandonedPairs[sigKey];
    }
  }
  local clearanceTiles = null;
  if (OpexIsLongGoodsCandidate(candidate)) {
    clearanceTiles = OpexLongGoodsBuildDoubleEnds(candidate, plan.plansA, plan.plansB, clearanceTiles);
  }
  local searchWeight = OpexRailAstarWeight(candidate.distance);
  candidate.searchWeight <- searchWeight;
  if (RAIL_PATH_REVERSE_PROBE_OPS > 0) {
    local revSlice = OpexRailProbeReverseEndpoint(plan.plansA, plan.plansB, clearanceTiles, searchWeight, candidate, RAIL_PATH_REVERSE_PROBE_OPS);
    if (revSlice != null) {
      local planResult = OpexCompleteRailRouteAfterSearch(this._catalog, candidate, plan, revSlice);
      return { pending = false, plan = planResult };
    }
  }
  local candidateEngine = OpexRailEngineOf(candidate);
  local pathfinder = null;
  local segmented = OpexCreateSegmentedSearch(plan.plansA, plan.plansB, plan.iterationBudget, clearanceTiles, searchWeight, null, null, candidateEngine);
  if (segmented == null) {
    if (DECISION_LOG) {
      OpexDecide("RAIL_SEARCH", "type=resumable outcome=NOPA iters=0 budget=" + plan.iterationBudget
          + OpexRailSearchBestFields(null));
    }
    plan.reason = "NOPA";
    return { pending = false, plan = plan };
  }
  local curDate = AIDate.GetCurrentDate();
  local curTick = AIController.GetTick();
  if (PROBE_TASK_DISPATCH_TRACE) {
    if (!("v89SelectedDate" in candidate)) candidate.v89SelectedDate <- curDate;
    else candidate.v89SelectedDate = curDate;
    if (!("v89SelectedTick" in candidate)) candidate.v89SelectedTick <- curTick;
    else candidate.v89SelectedTick = curTick;
  }
  local spAstar = PROBE_SPAN_TRACE ? OpexSpanBegin("astar.start") : null;
  this._railSearch = {
    kind = "primary",
    phase = "search",
    pathfinder = pathfinder,
    segmented = segmented,
    weight = searchWeight,
    spent = 0,
    iterationBudget = plan.iterationBudget,
    plan = plan,
    candidate = candidate,
    clearanceTiles = clearanceTiles,
    alternativeRatio = alternativeRatio,
    hardCap = hardCap,
    posPacked = posPacked,
    startDate = curDate,
    startTick = curTick,
    slotIndex = 0,
  };
  if (PROBE_TASK_DISPATCH_TRACE) {
    OpexLogTaskDispatchTrace("RAIL_SEARCH_START", "primary", this._taskCycle,
                   "src=" + candidate.src + " dst=" + candidate.dst
                   + " budget=" + plan.iterationBudget + " hard_cap=" + hardCap);
  }
  if (spAstar != null) OpexSpanEnd(spAstar);
  local astarSlice = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  this._continueRailSearch();
  if (astarSlice != null) OpexSpanAgg("astar.slice", astarSlice);
  if (PROBE_SPAN_TRACE && this._railSearch != null && this._railSearch.phase == "build") {
    OpexSpanEvent("astar_ready", "kind=primary");
  }
  if (this._railSearch == null) {

    return { pending = false, plan = (("railPlan" in candidate) ? candidate.railPlan : plan) };
  }
  if (this._railSearch.phase == "build") {
    local completed = candidate.railPlan;
    {
      this._railSearch = null;
    }
    return { pending = false, plan = completed };
  }
  return { pending = true, plan = null };
}
/* Avance d'une tranche, ou consomme un plan/upgrade pret. Appele en TETE de _runNextTask. */
function OpexAI::_continueRailSearch()
{
  if (this._railSearch == null) return;
  local state = this._railSearch;
  if (state.phase == "build") {
    if (state.kind == "upgrade") this._consumeRailUpgrade();
    return;
  }
  if (state.phase != "search") return;

  this._budget.begin();
  /* C20 : RAIL_SEARCH_SLICE borne seul la tranche (OPEX_TICK_NEVER). */
  local deadlineTick = OPEX_TICK_NEVER;
  local slice;
  local spentBefore = state.spent;
  if (("segmented" in state) && state.segmented != null) {
    slice = OpexAdvanceSegmentedSearch(state.segmented, RAIL_SEARCH_SLICE, deadlineTick);
  } else {
    slice = OpexAdvanceRailPathfinder(state.pathfinder, state.spent, state.iterationBudget,
                                      deadlineTick, RAIL_SEARCH_SLICE);
  }
  /* spent est le CUMUL de toutes les tranches : c'est le denominateur du classement. */
  state.spent = slice.iterations;
  local sliceIters = state.spent - spentBefore;
  if (PROBE_TASK_DISPATCH_TRACE) {
    this._v89YearIters += sliceIters;
    this._v89YearSlices++;
  }
  if (state.kind == "primary") {
    local searchSliceOps = this._budget.end("build_search");
    state.plan.opcodes += searchSliceOps;
    if (("phaseOps" in state.plan) && state.plan.phaseOps != null) {
      if (state.plan.phaseOps.search < 0) state.plan.phaseOps.search = 0;
      state.plan.phaseOps.search += searchSliceOps;
    }
    state.plan.iterations = state.spent;
    /* V129 : opcodes de la seule phase de recherche A*, pour la ligne RAIL_ATTEMPT (journal seulement). */
    if (DECISION_LOG && state.candidate != null) OpexAddRailSearchOps(state.candidate, searchSliceOps);
  } else {
    this._budget.end("build_search");
  }
  if (PROBE_TASK_DISPATCH_TRACE) {
    OpexLogTaskDispatchTrace("RAIL_SLICE", (state.kind == "primary" ? "primary" : "upgrade"), this._taskCycle,
                   "slice_iters=" + sliceIters + " spent=" + state.spent
                   + " budget=" + state.iterationBudget + " done=" + (slice.done ? 1 : 0)
                   + " stop=" + slice.stop);
  }
  if (!slice.done) {
    /* C41.48 : sonde passive a chaque frontiere de tranche (slice.stop == "CONT" ici, la SEULE
     * valeur qui rend done=false -- OpexSegmentedResult, builder_rail.nut). Rien n'est coupe :
     * mesure si un test de domination (C41.49) aurait seulement l'occasion de se declencher.
     * kind == "primary" seulement : une recherche d'upgrade n'a ni candidate ni profit/capital
     * au meme sens (state.line, pas state.candidate). */
    if (PROBE_RAIL_DOMINATION && state.kind == "primary"
        && ("segmented" in state) && state.segmented != null) {
      this._ensureSelection();
      local seg = state.segmented;
      local prefixLen = (seg.prefix != null) ? seg.prefix.len() : 0;
      local distRemaining = -1;
      if (prefixLen > 0) {
        distRemaining = AIMap.DistanceManhattan(seg.prefix[prefixLen - 1], seg.destinationCenter);
      }
      /* Le meilleur projet FINANCABLE, pas seulement le mieux classe : rang 0 peut deja etre
       * le candidat rail en cours de recherche (capital estime, pas encore construit) ou un
       * projet hors de portee de la caisse -- OpexAvailableCapital() est la meme formule
       * centralisee que _consumeRailSearch/_tryBuildProjects utilisent pour decider. */
      local bestRank = -1;
      local bestMode = "none";
      local bestScore = 0;
      local bestCost = 0;
      if (this._projects != null && this._projects.best != null) {
        local available = OpexAvailableCapital();
        for (local i = 0; i < this._projects.best.len(); i++) {
          local p = this._projects.best[i];
          if (p == null || p.capital > available) continue;
          bestRank = i;
          bestMode = p.mode;
          bestScore = p.budgetScore;
          bestCost = p.capital;
          break;
        }
      }
      OpexLogRailDominationProbe("src=" + state.candidate.src + " dst=" + state.candidate.dst
          + " spent=" + state.spent + " remaining=" + (state.iterationBudget - state.spent)
          + " segments=" + slice.segments + " backtracks=" + slice.backtracks
          + " prefix_len=" + prefixLen + " dist_remaining=" + distRemaining
          + " rail_profit=" + state.candidate.profitAnnual + " rail_capital=" + state.candidate.capital
          + " best_rank=" + bestRank + " best_mode=" + bestMode + " best_score=" + bestScore
          + " best_cost=" + bestCost);
    }
    return;
  }

  if (DECISION_LOG) {

    /* RAIL-JOURNAL : best, best_tile et distances aux sorties pour NOPA comme ABND. */
    local bestFields = "";
    if (slice.stop == "NOPA" || slice.stop == "ABND")
      bestFields = OpexRailSearchBestFields(("segmented" in state) ? state.segmented : null);
    OpexDecide("RAIL_SEARCH", "type=resumable outcome=" + slice.stop + " iters=" + state.spent + " budget=" + state.iterationBudget
        + bestFields);
    if (RAIL_ABANDON_AUTOPSY_PROBE && slice.stop == "ABND" && state.kind == "primary") OpexRailAbandonAutopsy(state);
    if (slice.stop == "ABND" && ("segmented" in state) && state.segmented != null) {
      /* Recherche d'upgrade : pas de candidat dans l'etat, src/dst = -1. */
      local abndCand = ("candidate" in state) ? state.candidate : null;
      local abndSrc = (abndCand != null) ? abndCand.src : -1;
      local abndDst = (abndCand != null) ? abndCand.dst : -1;
      OpexRailAbndProbeLog(abndSrc, abndDst, state.segmented);
    }
    if (slice.stop == "OK") {
      local v214Tiles = OpexResolveSearchTiles(slice);
      if (v214Tiles.len() >= 2) {
        local geo = OpexRailComputePathGeometry(v214Tiles);
        OpexDecide("V214_PATH", "start=" + v214Tiles[0] + " end=" + v214Tiles[v214Tiles.len() - 1]
                   + " steps=" + geo.steps + " turns=" + geo.turns + " exits=" + geo.exits
                   + " tight=" + geo.tight + " turn_cost=" + RAIL_PATH_TURN_COST
                   + " tight_cost=" + RAIL_PATH_TIGHT_TURN_COST);
      }
    }
  }

  if (state.kind == "primary") {
    if (PROBE_TASK_DISPATCH_TRACE) {
      local curDate = AIDate.GetCurrentDate();
      local curTick = AIController.GetTick();
      if (!("v89SearchEndDate" in state.candidate)) state.candidate.v89SearchEndDate <- curDate;
      else state.candidate.v89SearchEndDate = curDate;
      if (!("v89SearchEndTick" in state.candidate)) state.candidate.v89SearchEndTick <- curTick;
      else state.candidate.v89SearchEndTick = curTick;
      local searchDays = ("startDate" in state) ? (curDate - state.startDate) : -1;
      local searchTicks = ("startTick" in state) ? (curTick - state.startTick) : -1;
      local outcome = slice.stop;
      local result = (outcome == "OK") ? "found" : ((outcome == "ABND" || outcome == "DEAD") ? "cap" : "none");
      local pathLen = (outcome == "OK" && slice.path != null && slice.path != false) ? OpexResolveSearchTiles(slice).len() : 0;
      local weightUsed = ("weight" in state && state.weight != null) ? state.weight : (RAIL_ASTAR_WEIGHT_PCT);
      OpexLogTaskDispatchTrace("RAIL_SEARCH_END", "primary", this._taskCycle,
                     "src=" + state.candidate.src + " dst=" + state.candidate.dst
                     + " outcome=" + outcome + " result=" + result + " iters=" + state.spent
                     + " len=" + pathLen + " weight=" + weightUsed
                     + " budget=" + state.iterationBudget + " days=" + searchDays
                     + " ticks=" + searchTicks);
    }
    if (DECISION_LOG && ("segmented" in state) && state.segmented != null) {
      /* V294c : le weight= de RAIL_ATTEMPT reste le poids historique ; le poids adaptatif est a part. */
      local seg = state.segmented;
      local adaptLog = seg.v294cWeight + "/" + seg.v294cMin + "/" + seg.v294cSwitches;
      if (!("v294cAdapt" in state.candidate)) state.candidate.v294cAdapt <- adaptLog;
      else state.candidate.v294cAdapt = adaptLog;
    }
    local plan = OpexCompleteRailRouteAfterSearch(this._catalog, state.candidate, state.plan, slice);
    state.candidate.railPlan <- plan;
    state.pathfinder = null;
    state.phase = "build";
    return;
  }
  if (state.kind == "upgrade") {
    if (PROBE_TASK_DISPATCH_TRACE) {
      local outcome = slice.stop;
      local result = (outcome == "OK") ? "found" : ((outcome == "ABND" || outcome == "DEAD") ? "cap" : "none");
      local pathLen = (outcome == "OK" && slice.path != null && slice.path != false) ? OpexResolveSearchTiles(slice).len() : 0;
      local weightUsed = ("weight" in state && state.weight != null) ? state.weight : (RAIL_ASTAR_WEIGHT_PCT);
      OpexLogTaskDispatchTrace("RAIL_SEARCH_END", "upgrade", this._taskCycle,
                     "outcome=" + outcome + " result=" + result + " iters=" + state.spent
                     + " len=" + pathLen + " weight=" + weightUsed
                     + " budget=" + state.iterationBudget);
    }
    /* `search` n'existe pas dans l'etat initial : en Squirrel, une nouvelle
     * cle de table exige `<-`, sinon le premier upgrade leve une exception. */
    state.search <- slice;
    state.pathfinder = null;
    state.phase = "build";
    return;
  }
}
/* Consomme le railPlan produit par la recherche reprenable et conserve le motif
 * d'echec pour les ledgers de la passe appelante. */
function OpexAI::_consumeRailSearch(year)
{
  local state = this._railSearch;
  local candidate = state.candidate;
  /* G3S1 : Un plan en echec (ABND/NOPA/DEAD) n'a besoin d'aucune tresorerie : OpexBuildLine
   * retourne immediatement sans construction. Le test de cash ne doit pas bloquer un plan
   * invalide en phase build indefiniment, sinon _railSearch ne se libere jamais et le
   * pipeline rail est neutralise (l'echec n'est pas non plus transmis a C22). */
  local planFailed = ("railPlan" in candidate) && candidate.railPlan != null
                     && !candidate.railPlan.ok;
  if (!planFailed) {
    local need = OpexEstimFinanceCapital("rail", candidate.capital, candidate.distance,
        ("capitalIsActual" in candidate) && candidate.capitalIsActual,
        ("immobilise" in candidate) ? candidate.immobilise : 0);
    local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
    if (money < need) {
      if (PROBE_CHRONOLOGY_ENABLED) this._logDedupedCashRefusal("rail", -1, candidate.capital, candidate.profitAnnual, candidate.roi, candidate.src, candidate.dst, need, money);
      /* C41.47 : pendant de la garde G3S1 ci-dessus, applique au motif tresorerie -- des le
       * premier blocage constate, liberer _railSearch pour que _expandRailLines et les AUTRES
       * candidats rail du portefeuille ne soient plus geles (main.nut:4445, 2574). candidate.
       * railPlan n'est PAS efface : OpexBuildLine le reutilise deja sans replanification quand
       * la carte n'a pas change (main G3S2), donc rien a revalider en plus du chemin existant. */
      {
        this._railSearch = null;
        if (PROBE_RAIL_DOMINATION) OpexLogRailCashRelease("reason=precheck src=" + candidate.src + " dst=" + candidate.dst
                                  + " need=" + need + " money=" + money);
      }
      return { outcome = "cash", reason = "insufficient_cash", error = 0 };
    }
  }

  local railPlanRef = ("railPlan" in candidate) ? candidate.railPlan : null;
  local result = OpexBuildLine(this._catalog, this._budget, candidate, state.alternativeRatio,
                               state.hardCap);
  /* Ne pas jeter le plan sur CASH : on reessaiera au prochain tour, sans refaire l'A*. */
  if (result.reason == "CASH") {
    if (PROBE_CHRONOLOGY_ENABLED) this._logDedupedCashRefusal("rail", -1, candidate.capital, candidate.profitAnnual, candidate.roi, candidate.src, candidate.dst, candidate.capital, AICompany.GetBankBalance(AICompany.COMPANY_SELF));
    {
      this._railSearch = null;
      if (PROBE_RAIL_DOMINATION) OpexLogRailCashRelease("reason=build_cash src=" + candidate.src + " dst=" + candidate.dst
                                + " capital=" + candidate.capital);
    }
    local cashError = ("error" in result) ? result.error : 0;
    return { outcome = "cash", reason = "cash_at_build", error = cashError };
  }
  if (railPlanRef == null && ("railPlan" in candidate)) railPlanRef = candidate.railPlan;
  candidate.railPlan = null;
  local built = this._recordRailAttempt(candidate, result, state.posPacked, year, railPlanRef);
  local reason = ("reason" in result && result.reason != "") ? result.reason : "build_failed";
  local error = ("error" in result) ? result.error : 0;
  return { outcome = built ? "built" : "failed", reason = reason, error = error };
}
/* Panneaux + enregistrement d'une tentative rail, reussie ou non. Facteur commun au chemin
 * bloquant et au chemin reprenable, pour que le denominateur (result.iterations) et les
 * panneaux OR/OB restent identiques. */

function OpexAI::_recordRailAttempt(candidate, result, posPacked, year, railPlan = null)
{
  local built = this._arbitrageRecordAttempt(candidate, result, posPacked, year, railPlan);
  foreach (s in ARBITRAGE_DEFERRED_STOPS) OpexArbitrageDirectJoinedStops(s[0], s[1], s[2], s[3], s[4]);
  ARBITRAGE_DEFERRED_STOPS.clear();
  return built;
}

function OpexAI::_arbitrageRecordAttempt(candidate, result, posPacked, year, railPlan = null)
{
  if (DECISION_LOG && OpexEstimDTraceActive()) {
    OpexDecide("ESTIM_SPEND", "mode=rail id=rail|" + candidate.src + "|"
        + candidate.dst + "|" + candidate.cargo + "|" + candidate.kind
        + " line=" + this._nextLineId + " rank=-1"
        + " actual_paid=" + (("actualCost" in result) ? result.actualCost : -1)
        + " quote=" + (("capital" in result) ? result.capital : candidate.capital)
        + " ok=" + (result.ok ? 1 : 0) + " reason=" + result.reason);
  }
  if (OpexIsLongGoodsCandidate(candidate) && !result.ok && DECISION_LOG)
    OpexLongGoodsLog("REJECT", "src=" + candidate.src + " dst=" + candidate.dst + " reason=" + result.reason);
  if (RAIL_FAILURE_AUDIT) OpexRailFailureAudit("attempt", candidate,
      (result.ok ? "OK" : (("reason" in result) && result.reason != "" ? result.reason : "UNKNOWN")),
      (result.ok ? 1 : 0), (("actualCost" in result) ? result.actualCost : 0),
      (("opcodes" in result) ? result.opcodes : 0));
  local anchor = AIMap.GetTileIndex(1, 1);
  local yy = year % 100;
  local budgetInfo = (("budgetInfo" in result) && result.budgetInfo != null)
      ? result.budgetInfo : { path = "Z" };
  local iterationBudget = ("iterationBudget" in result) ? result.iterationBudget : 0;
  OpexSign(anchor, "OR|" + yy + "|" + this._nextLineId + "|" + posPacked
                           + "|" + budgetInfo.path + "S"
                           + OpexAttemptReasonCode(result.reason) + "|" + iterationBudget
                           + "|" + result.iterations);
  /* Bras experimental seulement. Sous 31 caracteres : SG|yy|lineId|seg|bt|loc. */
  {
    local segs = ("segmentedSegments" in result) ? result.segmentedSegments : 0;
    local backs = ("segmentedBacktracks" in result) ? result.segmentedBacktracks : 0;
    local locs = ("segmentedLocalChoices" in result) ? result.segmentedLocalChoices : 0;
    OpexSign(anchor, "SG|" + yy + "|" + this._nextLineId + "|" + segs + "|" + backs + "|" + locs);
  }
  OpexSign(anchor, "OB|A|" + yy + "|" + this._nextLineId + "|" + posPacked
                           + "|" + result.opcodes + "|" + candidate.distance);
  if (result.reason == "SITEA" || result.reason == "SITEB" || result.reason == "SITEAB") {
    OpexSign(anchor, "PS|" + yy + "|" + this._nextLineId + "|" + posPacked
                            + "|" + result.siteClear + "|" + result.siteCargo + "|"
                            + result.siteCmd + "|" + result.siteKind + "|N");
  }
  if (result.error != 0) OpexSign(anchor, "OV|" + this._nextLineId + "|" + result.error);
  if (PROBE_INVEST_LEDGER_ENABLED) {
    local railPlanned = ("capital" in result) ? result.capital : candidate.capital;
    local railActual = ("actualCost" in result) ? result.actualCost : 0;
    OpexInvestLedgerRecordSpend("rail", railPlanned, railActual, result.ok);
  }

  if (ESTIMATOR_SCORES_PROBE && result.ok) OpexEstProbeOnRailBuild(candidate);
  if (DECISION_LOG) {
    local phasesStr = "-1/-1/-1/-1/-1";
    if (("phaseOps" in result) && result.phaseOps != null) {
      local p = result.phaseOps;
      phasesStr = (("plans" in p) ? p.plans : -1) + "/"
                + (("search" in p) ? p.search : -1) + "/"
                + (("stations" in p) ? p.stations : -1) + "/"
                + (("track" in p) ? p.track : -1) + "/"
                + (("trains" in p) ? p.trains : -1);
    }
    /* C67.6 rail : une ligne par tentative, reussie ou non, pour l'exposition du cout terrain. */
    OpexDecide("RAIL_ATTEMPT", "src=" + candidate.src + " dst=" + candidate.dst
               + " kind=" + candidate.kind + " manh=" + candidate.distance
               + " reuse=" + ((("originServed" in candidate) && candidate.originServed) ? 1 : 0)
               + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
               + " shared_dest=" + ((("shared_dest" in candidate) && candidate.shared_dest) ? 1 : 0)
               + " pred_profit=" + (("profitAnnual" in candidate) ? candidate.profitAnnual : -1)
               + " pred_roi=" + (("roi" in candidate) ? candidate.roi : -1)
               + " pred_astar=" + (("iterations" in candidate) ? candidate.iterations : -1)
               + " pre=" + (("preCapital" in candidate) ? candidate.preCapital : -1)
               + " model=" + (("modelCapital" in candidate) ? candidate.modelCapital : -1)
               + " quote=" + (("capital" in result) ? result.capital : -1)
               + " actual=" + (("actualCost" in result) ? result.actualCost : -1)
               + " ok=" + (result.ok ? 1 : 0) + " reason=" + (result.reason == "" ? "-" : result.reason)
               + " iters=" + result.iterations + " ops=" + result.opcodes
               + " search_ops=" + (("searchOps" in candidate) ? candidate.searchOps : -1)
               + " startx=" + (("startx" in result) ? result.startx : -1)
               + " endx=" + (("endx" in result) ? result.endx : -1)
               + " weight=" + (("searchWeight" in candidate) ? candidate.searchWeight : (RAIL_ASTAR_WEIGHT_PCT))
               + " adapt=" + (("v294cAdapt" in candidate) ? candidate.v294cAdapt : "-")
               + " len=" + (("routeLen" in candidate) ? candidate.routeLen : -1)
               + " phases=" + phasesStr);
    if (result.ok) {
      local cargoStr = AICargo.GetCargoLabel(candidate.cargo);
      OpexRailBillLog(this._nextLineId, result);
      OpexDecide("RAIL_BUILD", "line=" + this._nextLineId + " src=" + candidate.src + " dst=" + candidate.dst
                 + " cargo=" + cargoStr + " dist=" + candidate.distance
                 + " reuse=" + ((("originServed" in candidate) && candidate.originServed) ? 1 : 0)
                 + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
                 + " shared_dest=" + ((("shared_dest" in candidate) && candidate.shared_dest) ? 1 : 0)
                 + " pred_profit=" + (("profitAnnual" in candidate) ? candidate.profitAnnual : -1)
                 + " cost=" + result.actualCost + " trains=" + result.trains + " wagons=" + result.wagons
                 + ((("wagons2" in candidate) && candidate.wagons2 > 0)
                    ? " cargo2=" + AICargo.GetCargoLabel(candidate.cargo2) + " wagons2=" + candidate.wagons2
                      + " pred_revenue2=" + candidate.revenue2 : ""));
    } else {
      OpexDecide("RAIL_BUILD_FAIL", "line=" + this._nextLineId + " reason=" + result.reason + " error=" + result.error + " iters=" + result.iterations + " budget=" + iterationBudget);
      if (DECISION_LOG && (result.reason == "SITEA" || result.reason == "SITEB" || result.reason == "SITEAB")) {
        local a = ("statsA" in result && result.statsA != null) ? result.statsA
            : ((railPlan != null && ("statsA" in railPlan) && railPlan.statsA != null) ? railPlan.statsA
            : { nClear = 0, nCargo = 0, nCmd = 0 });
        local b = ("statsB" in result && result.statsB != null) ? result.statsB
            : ((railPlan != null && ("statsB" in railPlan) && railPlan.statsB != null) ? railPlan.statsB
            : { nClear = 0, nCargo = 0, nCmd = 0 });
        OpexDecide("RAIL_SITE_DIAG", "line=" + this._nextLineId + " reason=" + result.reason
                   + " src=" + candidate.src + " dst=" + candidate.dst
                   + " kind=" + candidate.kind
                   + " cargo=" + (AICargo.IsValidCargo(candidate.cargo) ? AICargo.GetCargoLabel(candidate.cargo) : "?")
                   + " manh=" + candidate.distance
                   + " reuse=" + ((("originServed" in candidate) && candidate.originServed) ? 1 : 0)
                   + " join_end=" + (("joinEnd" in candidate) ? candidate.joinEnd : "-")
                   + " shared_dest=" + ((("shared_dest" in candidate) && candidate.shared_dest) ? 1 : 0)
                   + " wanted_len=" + (("platformLength" in candidate) ? candidate.platformLength : -1)
                   + " a_clear=" + a.nClear + " a_cargo=" + a.nCargo + " a_cmd=" + a.nCmd
                   + " a_slope=" + (("slope" in a) ? a.slope : 0)
                   + " a_water=" + (("water" in a) ? a.water : 0)
                   + " a_occ=" + (("occupied" in a) ? a.occupied : 0)
                   + " a_oob=" + (("oob" in a) ? a.oob : 0)
                   + " a_cgfail=" + (("cargo_fail" in a) ? a.cargo_fail : 0)
                   + " a_cmdfail=" + (("cmd_fail" in a) ? a.cmd_fail : 0)
                   + " b_clear=" + b.nClear + " b_cargo=" + b.nCargo + " b_cmd=" + b.nCmd
                   + " b_slope=" + (("slope" in b) ? b.slope : 0)
                   + " b_water=" + (("water" in b) ? b.water : 0)
                   + " b_occ=" + (("occupied" in b) ? b.occupied : 0)
                   + " b_oob=" + (("oob" in b) ? b.oob : 0)
                   + " b_cgfail=" + (("cargo_fail" in b) ? b.cargo_fail : 0)
                   + " b_cmdfail=" + (("cmd_fail" in b) ? b.cmd_fail : 0));
      }
    }
  }

  if (result.ok) {
    local idx = this._nextLineId;
    if (RAIL_DEPOT_PLACE > 0 && ("depotLogs" in result) && result.depotLogs != null) {
      foreach (dRec in result.depotLogs) {
        OpexRailDepotLog(idx, dRec.tile, dRec.station, dRec.index, dRec.distPlatform, dRec.clearance,
            ("links" in dRec) ? dRec.links : 2, ("reason" in dRec) ? dRec.reason : null,
            ("spacing" in dRec) ? dRec.spacing : null, ("track" in dRec) ? dRec.track : null);
      }
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0 && ("depotMidSkip" in result) && result.depotMidSkip != null) {
      OpexRailDepotMidSkipLog(idx, result.depotMidSkip.reason, result.depotMidSkip.len,
          result.depotMidSkip.D, ("track" in result.depotMidSkip) ? result.depotMidSkip.track : null);
    }
    if (RAIL_PAX_JOINED_STOPS_MAX > 0 && candidate.kind == "pax") {
      local srcTown = ("srcTown" in candidate && candidate.srcTown >= 0)
          ? candidate.srcTown : AITile.GetClosestTown(result.platformA.anchor);
      local dstTown = ("dstTown" in candidate && candidate.dstTown >= 0)
          ? candidate.dstTown : AITile.GetClosestTown(result.platformB.anchor);
      local stA = AIStation.GetStationID(result.platformA.anchor);
      local stB = AIStation.GetStationID(result.platformB.anchor);
      OpexRailBuildJoinedBusStops(result.platformA, stA, srcTown, candidate.cargo, RAIL_PAX_JOINED_STOPS_MAX);
      OpexRailBuildJoinedBusStops(result.platformB, stB, dstTown, candidate.cargo, RAIL_PAX_JOINED_STOPS_MAX);
    }
    if (PROBE_TASK_DISPATCH_TRACE) {
      local curDate = AIDate.GetCurrentDate();
      local selectDate = ("v89SelectedDate" in candidate) ? candidate.v89SelectedDate : -1;
      local searchEndDate = ("v89SearchEndDate" in candidate) ? candidate.v89SearchEndDate : -1;
      local delaySelectDays = (selectDate >= 0) ? (curDate - selectDate) : -1;
      local delaySearchDays = (searchEndDate >= 0) ? (curDate - searchEndDate) : -1;
      OpexLogTaskDispatchTrace("RAIL_COMMISSION", "primary", this._taskCycle,
                     "line=" + idx + " src=" + candidate.src + " dst=" + candidate.dst
                     + " cost=" + result.capital + " dist=" + candidate.distance + " trains=" + result.trains
                     + " iters=" + result.iterations + " delay_days=" + delaySelectDays
                     + " search_to_service_days=" + delaySearchDays);
    }
    OpexSign(anchor, "OF|" + idx + "|" + candidate.revenueAnnual);
    OpexSign(anchor, "OJ|" + idx + "|" + candidate.runningAnnual);
    OpexSign(anchor, "OK|" + idx + "|" + candidate.amortAnnual);
    OpexSign(anchor, "OQ|" + idx + "|" + candidate.carried + "|" + candidate.trains
                            + "|" + candidate.wagons + "|" + candidate.perTrain);
    OpexSign(anchor, "PT|" + idx + "|" + candidate.offered.tointeger() + "|"
                            + candidate.monthlyCapacity.tointeger() + "|"
                            + candidate.headwayDays.tointeger() + "|"
                            + candidate.stationRating.tointeger() + "|"
                            + candidate.trainsForHeadway);
    OpexSign(anchor, "OT|" + idx + "|" + candidate.oneWayDays.tointeger() + "|" + candidate.distance
                            + "|" + candidate.platformLength + "|" + candidate.effectiveSpeed.tointeger());
    OpexSign(anchor, "OL|" + idx + "|" + candidate.loco.id + "|" + candidate.loco.speed
                            + "|" + candidate.effectiveSpeed.tointeger() + "|" + candidate.loco.power
                            + "|" + candidate.loco.tractiveEffort);
    OpexSign(anchor, "PL|" + idx + "|" + result.platformLength + "|" + result.wagons
                            + "|" + result.trainLength + "|" + result.locoLength
                            + "|" + result.wagonLength);
    OpexSign(anchor, "PD|" + idx + "|" + result.wantedPlatformLength + "|"
                            + result.platformLength + "|" + result.plansA + "|"
                            + result.plansB + "|" + result.slopeRelaxed);
    OpexSign(anchor, "PK|" + idx + "|" + (candidate.kind == "pax" ? "P" : "F")
                             + "|" + candidate.monthly);
    OpexSign(anchor, "PC|" + idx + "|" + AICargo.GetCargoLabel(candidate.cargo));
    if (RAIL_COST_PROBE) {
      OpexSign(anchor, "DC|" + idx + "|" + result.capital + "|" + result.actualCost + "|"
                             + candidate.trains + "|" + result.trains + "|"
                             + result.doubleTrack);
    }
    local lineBridges = [];
    if ("bridges" in result && result.bridges != null && result.bridges.len() > 0) {
      lineBridges = result.bridges;
    } else if (BRIDGE_RENEW_MODE > 0) {
      local activePlan = (railPlan != null) ? railPlan : (("railPlan" in result) ? result.railPlan : null);
      local rType = AIRail.GetCurrentRailType();
      local t1 = ("tiles" in result && result.tiles != null) ? result.tiles : (activePlan != null && ("tiles" in activePlan) ? activePlan.tiles : null);
      local s1 = ("structures" in result && result.structures != null) ? result.structures : (activePlan != null && ("structures" in activePlan) ? activePlan.structures : null);
      if (t1 != null) {
        for (local i = 1; i < t1.len() - 1; i++) {
          local c = t1[i];
          local n = t1[i + 1];
          if (AIMap.DistanceManhattan(c, n) > 1) {
            local kind = OpexPlannedStructureKind(s1, c, n);
            if (kind != "tunnel" && (kind == "bridge" || AITunnel.GetOtherTunnelEnd(c) != n)) {
              lineBridges.append({ start = c, end = n, vtype = AIVehicle.VT_RAIL, railType = rType });
            }
          }
        }
      }
      local t2 = ("tiles2" in result && result.tiles2 != null) ? result.tiles2 : (activePlan != null && ("tiles2" in activePlan) ? activePlan.tiles2 : null);
      local s2 = ("structures2" in result && result.structures2 != null) ? result.structures2 : (activePlan != null && ("structures2" in activePlan) ? activePlan.structures2 : null);
      if (("doubleTrack" in result) && result.doubleTrack == 1 && t2 != null) {
        for (local i = 1; i < t2.len() - 1; i++) {
          local c = t2[i];
          local n = t2[i + 1];
          if (AIMap.DistanceManhattan(c, n) > 1) {
            local kind = OpexPlannedStructureKind(s2, c, n);
            if (kind != "tunnel" && (kind == "bridge" || AITunnel.GetOtherTunnelEnd(c) != n)) {
              lineBridges.append({ start = c, end = n, vtype = AIVehicle.VT_RAIL, railType = rType });
            }
          }
        }
      }
    }
    OpexAirInvalidateSiteValidity();
    this._lines.append({
      stationA = result.stationA, stationB = result.stationB,
      originA = candidate.src, originB = candidate.dst,
      cargo = candidate.cargo,
      predicted = candidate.profitAnnual, iterations = result.iterations,
      trains = result.trains, trains0 = result.trains, distance = candidate.distance, year = year,
      buildDate = AIDate.GetCurrentDate(),
      predRevenue = candidate.revenueAnnual, predRunning = candidate.runningAnnual,
      predAmort = candidate.amortAnnual, predCarried = candidate.carried,
      predTrains = candidate.trains, predOneWayDays = candidate.oneWayDays,
      wagons = candidate.wagons, platformLength = result.platformLength,
      monthly = candidate.monthly, wagonId = this._catalog.wagonByCargo[candidate.cargo].id,
      loco = candidate.loco, effectiveSpeed = candidate.effectiveSpeed,
      headwayDays = candidate.headwayDays, stationRating = candidate.stationRating,
      vehicles = result.vehicles, platformA = result.platformA, platformB = result.platformB,
      depot = result.depot,
      bridges = lineBridges,
      doubleTrack = ("doubleTrack" in result) ? result.doubleTrack : 0,
      loop = ("loop" in result) ? result.loop : 0,
      v181Loop = ("v181Loop" in result) ? result.v181Loop : false,
      v190Independent = ("v190Independent" in result) ? result.v190Independent : false,
      v190Directional = ("v190Directional" in result) ? result.v190Directional : false,
      depot2 = ("depot2" in result) ? result.depot2 : null,
      stationA2 = ("stationA2" in result) ? result.stationA2 : null,
      stationB2 = ("stationB2" in result) ? result.stationB2 : null,
      platformA2 = ("platformA2" in result) ? result.platformA2 : null,
      platformB2 = ("platformB2" in result) ? result.platformB2 : null,
      mode = "rail", kind = candidate.kind,
      srcIndustry = (candidate.kind == "freight") ? AIIndustry.GetIndustryID(candidate.src) : -1,
      dstIndustry = (candidate.kind == "freight") ? AIIndustry.GetIndustryID(candidate.dst) : -1,
      deadStreak = 0, scrapping = false, scrapVehicles = [],
      lastLiveVehicles = result.trains, suspectedCrashes = 0,
      isLowRatio = ("isLowRatio" in candidate) ? candidate.isLowRatio : false,
      opcodeRatio = ("opcodeRatio" in candidate) ? candidate.opcodeRatio : -1,
      lineId = idx,
    });
    if (("originCargoKeep" in candidate) && DECISION_LOG)
      OpexDecide("ORIGIN_CARGO_BUILT", "line=" + idx + " src=" + candidate.src + " dst=" + candidate.dst
          + " cargo=" + candidate.cargo + " distance=" + candidate.distance + " trains=" + result.trains
          + " why=" + candidate.originCargoKeep + " short=" + (("originCargoShort" in candidate) ? 1 : 0)
          + " stationA=" + ((("joinPlatform" in candidate) && candidate.joinPlatform != null
              && !(("joinEnd" in candidate) && candidate.joinEnd == "B")) ? "joined" : "new")
          + " joinB=" + ((("joinEnd" in candidate) && candidate.joinEnd == "B") ? 1 : 0));
    /* v233l_loop_service bit 2 : ordre d'entretien des la mise en service de la boucle. */
    OpexLongGoodsUpdateLoopServiceOrders(this._lines.top());
    /* RAIL-LINE-HEALTH : empreinte de la source (tuile et type de l'industrie). */
    if (candidate.kind == "freight") OpexLineHealthStampSource(this._lines.top(), true);
    if (("eb6Repaired" in result)) this._lines.top().eb6Repaired <- true;
    if (LARGE_MAP_SITE_CACHE) OPEX_LINES_REVISION++;
    /* V163 : la rame porte un second cargo ; les seconds trains et le doublement le reprennent. */
    if (("wagons2" in candidate) && candidate.wagons2 > 0) {
      local built = this._lines[this._lines.len() - 1];
      built.cargo2 <- candidate.cargo2;
      built.wagons2 <- candidate.wagons2;
      built.monthly2 <- candidate.monthly2;
      built.predRevenue2 <- candidate.revenue2;
    }
    if ((RAIL_BUILD_OPTIONS_MASK & 128) != 0) {
      local opened = this._lines.top();
      opened.initialRailWagons <- opened.wagons + (("wagons2" in opened) ? opened.wagons2 : 0);
    }
    if ((RAIL_DEPOT_PLACE & 2) != 0) {
      local builtDepotLine = this._lines[this._lines.len() - 1];
      if (("depotB" in result) && result.depotB != null) builtDepotLine.depotB <- result.depotB;
      if (("depotB2" in result) && result.depotB2 != null) builtDepotLine.depotB2 <- result.depotB2;
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0 && ("midDepots" in result) && result.midDepots != null && result.midDepots.len() > 0) {
      local builtMidLine = this._lines[this._lines.len() - 1];
      builtMidLine.midDepots <- result.midDepots;
    }
    this._nextLineId++;
    if (OpexIsLongGoodsCandidate(candidate)) {
      this._lines[this._lines.len() - 1].v233LongGood <- true;
      this._lines[this._lines.len() - 1].routeDistance <- candidate.v233RouteDistance;
      local factory = AIIndustry.GetIndustryID(candidate.src);
      if (LONG_GOODS_STATE != null && factory in LONG_GOODS_STATE.rows) {
        LONG_GOODS_STATE.rows[factory].exportLine = idx;
        LONG_GOODS_STATE.rows[factory].exportMonth = OpexLongGoodsCurrentMonth();
      }
      if (DECISION_LOG) OpexLongGoodsLog("BUILD", "line=" + idx + " src=" + candidate.src + " dst=" + candidate.dst
          + " trains=" + result.trains + " distance=" + candidate.distance + " wagons=" + candidate.wagons
          + " station=" + AIStation.GetStationID(result.stationA) + " shared_with_input=" + candidate.v233InputStation);
    }
    this._bumpLayerRevision("lines", false);
    return true;
  }
  if (RAIL_COST_PROBE && ("actualCost" in result) && result.actualCost != 0) {
    OpexSign(anchor, "DC|" + this._nextLineId + "|" + result.capital + "|" + result.actualCost + "|"
                           + candidate.trains + "|0|0");
  }
  if (result.reason == "ABND" || result.reason == "SITEA" || result.reason == "SITEB" ||
      result.reason == "SITEAB" || result.reason == "NOPA" || result.reason == "STNFAIL"
      || result.reason == "NOTRAIN" || result.reason == "ORDFAIL"
      || result.reason == "TRKFAIL"
      /* RAIL-1999, rail_engine_value bit 32 : aucun site de depot apres la pose des quais et de la
       * voie, le tout demoli. Motif oublie de cette liste : la meme ligne etait reposee puis
       * demolie a chaque passe (#357, graine 123456 : 10 fois en 1998, puis 20 a 32 par an). */
      || (result.reason == "DEPFAIL" && (RAIL_ENGINE_VALUE & 32) != 0)) {
    this._markPairAbandoned(OpexAbandonedPairKey(candidate));
  }
  /* rail_fail_memory (defaut 1 depuis le 02/12) : NOPLAN2 ne marque pas le couple (V233L avance son site
   * source et relance expres) ; sa signature de plans suffit a refuser une relance identique. */
  OpexRailMemRecord(this, candidate, result.reason, railPlan);
  /* rail_fail_memory bit 2 : DOUBLEFAIL V233L paye puis demoli, absent de la liste ci-dessus. */
  OpexRailMemRecordDouble(this, candidate, result, railPlan);
  return false;
}
function OpexAI::_startRailUpgradeSearch(line, prep)
{
  local searchWeight = OpexRailAstarWeight(line.distance);
  line.searchWeight <- searchWeight;
  local lineEngine = OpexRailEngineOf(line);
  local pathfinder = null;
  local segmented = OpexCreateSegmentedSearch(prep.dualA, prep.dualB, prep.iterationBudget, prep.ignored, searchWeight, null, null, lineEngine);
  if (segmented == null) {
    if (DECISION_LOG) OpexDecide("RAIL_SEARCH", "type=resumable outcome=NOPA iters=0 budget=" + prep.iterationBudget
          + OpexRailSearchBestFields(null));
    OpexSign(AIMap.GetTileIndex(1, 1), "RU|" + (AIDate.GetYear(AIDate.GetCurrentDate()) % 100)
             + "|" + line.lineId + "|NOPATH");
    return;
  }
  local spUpgrade = PROBE_SPAN_TRACE ? OpexSpanBegin("astar.start") : null;
  this._railSearch = {
    kind = "upgrade",
    phase = "search",
    pathfinder = pathfinder,
    segmented = segmented,
    weight = searchWeight,
    spent = 0,
    iterationBudget = prep.iterationBudget,
    line = line,
    prep = prep,
  };
  if (spUpgrade != null) OpexSpanEnd(spUpgrade);
  local upgradeSlice = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  this._continueRailSearch();
  if (upgradeSlice != null) OpexSpanAgg("astar.slice", upgradeSlice);
  if (PROBE_SPAN_TRACE && this._railSearch != null && this._railSearch.phase == "build") {
    OpexSpanEvent("astar_ready", "kind=upgrade");
  }
}
function OpexAI::_consumeRailUpgrade()
{
  local state = this._railSearch;
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  /* rail_lost_guard bit 1 : un train perdu a pu apparaitre pendant l'A* (la garde
   * expand_rail ne voit que le lancement). Le doublement achete sa rame
   * dans OpexExecuteUpgradeAfterSearch, qui demolit la voie 2 si la rame manque :
   * le veto tombe donc avant toute pose, comme le refus CASH (rien de pose, rien
   * de demoli, slot libere, ni memoire V100 ni memoire geometrique). */
  if (OpexRailLineLostBlocked(state.line, "upgrade")) {
    this._railSearch = null;
    return;
  }
  local upgrade = OpexExecuteUpgradeAfterSearch(this._catalog, this._budget, state.line,
                                                state.search, state.prep);
  /* Appliquer au doublement la meme politique de liberation cash que pour
   * une recherche primaire, sinon l'unique slot _railSearch gele tout le rail. */
  if (upgrade.reason == "CASH") {
    if (PROBE_CHRONOLOGY_ENABLED && CHRONO_NON_EXPANSION_LEDGER != null) {
      local ym = year * 12 + AIDate.GetMonth(AIDate.GetCurrentDate());
      if (!("c50_rail_cash_ym" in state.line) || state.line.c50_rail_cash_ym != ym) {
        state.line.c50_rail_cash_ym <- ym;
        CHRONO_NON_EXPANSION_LEDGER.rail.cash_refused++;
      }
    }
    {
      if (PROBE_RAIL_DOMINATION) OpexLogRailCashRelease("reason=upgrade_cash line=" + state.line.lineId);
      this._railSearch = null;
    }
    return;
  }
  local anchor = AIMap.GetTileIndex(1, 1);
  OpexSign(anchor, "RU|" + (year % 100) + "|" + state.line.lineId + "|" + upgrade.reason);
  if (DECISION_LOG) {
    OpexDecide("RAIL_EXPAND", "action=double_track line=" + state.line.lineId + " reason=" + upgrade.reason + " ok=" + (upgrade.ok ? 1 : 0));
  }
  if (upgrade.ok) {
    local line = state.line;
    line.rawset("doubleTrack", 1);
    line.rawset("depot2", upgrade.depot2);
    line.rawset("stationA2", upgrade.stationA2);
    line.rawset("stationB2", upgrade.stationB2);
    line.rawset("platformA2", upgrade.platformA2);
    line.rawset("platformB2", upgrade.platformB2);
    line.vehicles.append(upgrade.train);
    line.trains = line.vehicles.len();
    line.vehCount <- line.vehicles.len();
    if ((RAIL_DEPOT_PLACE & 2) != 0 && ("depotB2" in upgrade) && upgrade.depotB2 != null) {
      line.rawset("depotB2", upgrade.depotB2);
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0 && ("midDepots" in upgrade) && upgrade.midDepots != null && upgrade.midDepots.len() > 0) {
      if (!("midDepots" in line) || line.midDepots == null) line.rawset("midDepots", []);
      foreach (mt in upgrade.midDepots) line.midDepots.append(mt);
    }
    if (RAIL_DEPOT_PLACE > 0 && ("depotLogs" in upgrade) && upgrade.depotLogs != null) {
      foreach (dRec in upgrade.depotLogs) {
        OpexRailDepotLog(line.lineId, dRec.tile, dRec.station, dRec.index, dRec.distPlatform, dRec.clearance,
            ("links" in dRec) ? dRec.links : 2, ("reason" in dRec) ? dRec.reason : null,
            ("spacing" in dRec) ? dRec.spacing : null, ("track" in dRec) ? dRec.track : null);
      }
    }
    if ((RAIL_DEPOT_PLACE & 8) != 0 && ("depotMidSkip" in upgrade) && upgrade.depotMidSkip != null) {
      OpexRailDepotMidSkipLog(line.lineId, upgrade.depotMidSkip.reason, upgrade.depotMidSkip.len,
          upgrade.depotMidSkip.D, ("track" in upgrade.depotMidSkip) ? upgrade.depotMidSkip.track : null);
    }
    if (BRIDGE_RENEW_MODE > 0 && state.search != null) {
      if (!("bridges" in line) || line.bridges == null) line.bridges <- [];
      local rType = AIRail.GetCurrentRailType();
      local t2 = OpexResolveSearchTiles(state.search);
      local s2 = OpexResolveSearchStructures(state.search);
      if (t2 != null) {
        for (local i = 1; i < t2.len() - 1; i++) {
          local c = t2[i];
          local n = t2[i + 1];
          if (AIMap.DistanceManhattan(c, n) > 1) {
            local kind = OpexPlannedStructureKind(s2, c, n);
            if (kind != "tunnel" && (kind == "bridge" || AITunnel.GetOtherTunnelEnd(c) != n)) {
              line.bridges.append({ start = c, end = n, vtype = AIVehicle.VT_RAIL, railType = rType });
            }
          }
        }
      }
    }
    if (PROBE_CHRONOLOGY_ENABLED) {
      if (CHRONO_NON_EXPANSION_LEDGER != null) CHRONO_NON_EXPANSION_LEDGER.rail.double_built++;
      OpexLogChronologyProbe("phase=fleet_built mode=rail line=" + line.lineId + " added=1 total=" + line.trains + " cash_after=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF));
    }
  } else if (PROBE_CHRONOLOGY_ENABLED && CHRONO_NON_EXPANSION_LEDGER != null) {
    CHRONO_NON_EXPANSION_LEDGER.rail.upgrade_failed++;
  }
  /* V100 : memorise l'echec de recherche. _markPairAbandoned leve aussi
   * _hadAbandonsThisPass et peut declencher la purge C76. Le refus de caisse
   * est deja sorti plus haut et n'est pas memorise. */
  if (!upgrade.ok) {
    this._markPairAbandoned(OpexRailUpgradeRejectKey(state.line.lineId));
  }
  this._railSearch = null;
}

/* ============================================================================
 * C80 Etape 2 : Worker RailSearchStock autonome (N=1) sur reliquat
 * ============================================================================ */

/* Initialise la recherche A* d'un candidat pour le stock de traces (C121 prep). */
function OpexAI::_startRailStockSearch(candidate, isRepair = false, repairReason = null, coarseScore = null)
{
  if (coarseScore == null) {
    local paperProject = OpexProjectFromCandidate(candidate);
    if (paperProject != null) {
      local paperFinanceCapital = OpexProjectFinanceCapital(paperProject);
      local paperProfit = OpexCalibratedProfit(paperProject);
      coarseScore = OpexProjectScore(paperProfit, paperFinanceCapital);
    } else {
      coarseScore = 0.0;
    }
  }

  local alternativeRatio = MIN_RATIO;
  local hardCap = HARD_ITERATION_CAP;
  local posPacked = 0;

  local plan = OpexPrepareRailRoute(this._catalog, this._budget, candidate, alternativeRatio, hardCap);
  if (plan.plansA == null) {
    local pairKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
    this._railStockCooldown[pairKey] <- AIDate.GetCurrentDate() + 365;
    if (isRepair && PROBE_TASK_DISPATCH_TRACE) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " reason=" + repairReason + " issue=failed");
    }
    return false;
  }

  local clearanceTiles = null;
  if (OpexIsLongGoodsCandidate(candidate)) {
    clearanceTiles = OpexLongGoodsBuildDoubleEnds(candidate, plan.plansA, plan.plansB, clearanceTiles);
  }
  local searchWeight = OpexRailAstarWeight(candidate.distance);
  candidate.searchWeight <- searchWeight;
  local candidateEngine = OpexRailEngineOf(candidate);
  local pathfinder = null;
  local segmented = OpexCreateSegmentedSearch(plan.plansA, plan.plansB, plan.iterationBudget, clearanceTiles, searchWeight, null, null, candidateEngine);
  if (segmented == null) {
    local pairKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
    this._railStockCooldown[pairKey] <- AIDate.GetCurrentDate() + 365;
    if (isRepair && PROBE_TASK_DISPATCH_TRACE) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " reason=" + repairReason + " issue=failed");
    }
    return false;
  }

  local curDate = AIDate.GetCurrentDate();
  local curTick = AIController.GetTick();
  this._railSearch = {
    kind = "primary",
    phase = "search",
    pathfinder = pathfinder,
    segmented = segmented,
    weight = searchWeight,
    spent = 0,
    iterationBudget = plan.iterationBudget,
    plan = plan,
    candidate = candidate,
    clearanceTiles = clearanceTiles,
    alternativeRatio = alternativeRatio,
    hardCap = hardCap,
    posPacked = posPacked,
    startDate = curDate,
    startTick = curTick,
    isStockSearch = true,
    isRepair = isRepair,
    repairReason = repairReason,
    coarseScore = coarseScore
  };

  this._activeWorker = {
    kind = "rail_stock",
    state = {
      ai = this
    }
  };

  if (PROBE_TASK_DISPATCH_TRACE) {
    local threshold = this._railStockLastFundedScore;
    local thresholdDate = this._railStockLastFundedDate;
    local thresholdDateStr = (thresholdDate >= 0)
        ? (AIDate.GetYear(thresholdDate) + "-" + AIDate.GetMonth(thresholdDate) + "-" + AIDate.GetDayOfMonth(thresholdDate))
        : "none";
    OpexLogTaskDispatchTrace("RAIL_STOCK_START", "rail_stock", this._taskCycle,
                   "src=" + candidate.src + " dst=" + candidate.dst
                   + " budget=" + plan.iterationBudget + " hard_cap=" + hardCap
                   + " threshold=" + threshold + " threshold_date=" + thresholdDateStr);
    if (isRepair) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " reason=" + repairReason + " issue=started");
    }
  }

  return true;
}

/* C80 etape 2 : gestion du depassement de duree maximale (180 jours de jeu) d'une recherche rail. */
function OpexAI::_handleRailStockSearchTimeout()
{
  if (this._railSearch == null) return;
  local state = this._railSearch;
  local candidate = state.candidate;
  local iters = state.spent;
  local curDate = AIDate.GetCurrentDate();
  local days = ("startDate" in state) ? (curDate - state.startDate) : 180;
  local ticks = ("startTick" in state) ? (AIController.GetTick() - state.startTick) : 0;
  local isRepair = ("isRepair" in state) && state.isRepair;
  local repairReason = ("repairReason" in state && state.repairReason != null) ? state.repairReason : "";

  if (PROBE_TASK_DISPATCH_TRACE) {
    OpexLogTaskDispatchTrace("RAIL_STOCK_TIMEOUT", "rail_stock", this._taskCycle,
                   "src=" + candidate.src + " dst=" + candidate.dst
                   + " iters=" + iters + " days=" + days + " ticks=" + ticks);
    if (isRepair) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " reason=" + repairReason + " issue=timeout");
    }
  }

  local pairKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
  // Retrait temporaire pendant 365 jours de jeu (1 an)
  this._railStockCooldown[pairKey] <- curDate + 365;

  if (("pathfinder" in state) && state.pathfinder != null) state.pathfinder = null;
  if (("segmented" in state) && state.segmented != null) state.segmented = null;
  this._railSearch = null;
}

/* C80 etape 2 : gestion de la completion d'une recherche rail par le worker. */
function OpexAI::_handleRailStockSearchCompleted()
{
  if (this._railSearch == null) return;
  local state = this._railSearch;
  local prepSearch = (MODE_AIR && MODE_RAIL)
      && ("isC121RailPrep" in state) && state.isC121RailPrep;
  local candidate = state.candidate;
  local plan = ("railPlan" in candidate && candidate.railPlan != null) ? candidate.railPlan : state.plan;
  local pairKey = OpexProjectPairKey(candidate.kind, candidate.cargo, candidate.src, candidate.dst);
  local curDate = AIDate.GetCurrentDate();
  local iters = state.spent;
  local days = ("startDate" in state) ? (curDate - state.startDate) : 0;
  local ticks = ("startTick" in state) ? (AIController.GetTick() - state.startTick) : 0;
  local opcodes = (plan != null && ("opcodes" in plan)) ? plan.opcodes : 0;
  local isRepair = ("isRepair" in state) && state.isRepair;
  local repairReason = ("repairReason" in state && state.repairReason != null) ? state.repairReason : "";

  local readyProject = (plan != null && ("ok" in plan) && plan.ok)
      ? OpexProjectFromCandidate(candidate) : null;
  if (readyProject != null) {
    local readyFinanceCapital = OpexProjectFinanceCapital(readyProject);
    local readyProfit = OpexCalibratedProfit(readyProject);
    local readyFundScore = OpexProjectScore(readyProfit, readyFinanceCapital);
    readyProject.fundScore <- readyFundScore;


    this._railReadyStock[pairKey] <- {
      plan = plan,
      candidate = candidate,
      project = readyProject,
      pairKey = pairKey,
      readyDate = curDate,
      depositTick = AIController.GetTick()
    };
    if (PROBE_TASK_DISPATCH_TRACE) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_DEPOSIT", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " iters=" + iters + " days=" + days + " ticks=" + ticks
                     + " opcodes=" + opcodes);

      local scoreBefore = ("coarseScore" in state && state.coarseScore != null) ? state.coarseScore : 0.0;
      local scoreAfter = readyFundScore;
      local scoreDiff = scoreAfter - scoreBefore;
      OpexLogTaskDispatchTrace("RAIL_STOCK_SCORE", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " before=" + scoreBefore + " after=" + scoreAfter + " diff=" + scoreDiff);

      if (isRepair) {
        OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                       "src=" + candidate.src + " dst=" + candidate.dst
                       + " reason=" + repairReason + " issue=repaired");
      }
    }
  } else {
    // Echec de recherche : retrait temporaire 365 jours
    this._railStockCooldown[pairKey] <- curDate + 365;
    if (PROBE_TASK_DISPATCH_TRACE && isRepair) {
      OpexLogTaskDispatchTrace("RAIL_STOCK_REPAIR", "rail_stock", this._taskCycle,
                     "src=" + candidate.src + " dst=" + candidate.dst
                     + " reason=" + repairReason + " issue=failed");
    }
  }

  if (readyProject == null && "railPlan" in candidate) candidate.railPlan = null;
  this._railSearch = null;
  if (prepSearch) {
    this._c121RailPrepHold = false;
    this._c121RailPrepYieldLogged = false;
    this._airYearPrepRememberStock();
  }
}

function OpexAI::_revalidateRailStockPlan(candidate, plan)
{
  if (candidate == null || plan == null) return { ok = false, reason = "null_plan" };

  local need = OpexEstimFinanceCapital("rail", candidate.capital, candidate.distance,
      ("capitalIsActual" in candidate) && candidate.capitalIsActual,
      ("immobilise" in candidate) ? candidate.immobilise : 0);
  local money = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (money < need) return { ok = false, reason = "cash" };

  if (!OpexRailVehicleSlotAvailable()) return { ok = false, reason = "no_vehicle_slot" };

  if (candidate.kind != "pax") {
    /* src/dst sont des tuiles (OpexMakeCandidate), pas des IndustryID. */
    if (!AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(candidate.src)) || !AIIndustry.IsValidIndustry(AIIndustry.GetIndustryID(candidate.dst))) {
      return { ok = false, reason = "industry_closed" };
    }
  }

  local planA = plan.planA;
  local planB = plan.planB;
  local tiles = plan.tiles;
  if (planA == null || planB == null || tiles == null || tiles.len() < 3) {
    return { ok = false, reason = "invalid_plan_structure" };
  }

  local testMode = AITestMode();
  local stIdA = ("stationId" in planA) ? planA.stationId : AIStation.STATION_NEW;
  local stIdB = ("stationId" in planB) ? planB.stationId : AIStation.STATION_NEW;
  local okA = AIRail.BuildRailStation(planA.anchor, planA.direction, 1, planA.length, stIdA);
  local okB = AIRail.BuildRailStation(planB.anchor, planB.direction, 1, planB.length, stIdB);
  if (!okA || !okB) return { ok = false, reason = "station_blocked" };

  local trackRes = OpexTestRailTrack(tiles, (("structures" in plan) ? plan.structures : null));
  if (trackRes.failed > 0) {
    return {
      ok = false,
      reason = "track_blocked",
      failedSegments = trackRes.failed,
      firstSegment = trackRes.firstSegment,
      firstTile = trackRes.firstTile
    };
  }

  local depotFound = false;
  local offsets = [
    AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(-1, 0),
    AIMap.GetTileIndex(0, 1), AIMap.GetTileIndex(0, -1)
  ];
  for (local idx = 1; idx < tiles.len() - 1 && !depotFound; idx++) {
    local anchor = tiles[idx];
    foreach (offset in offsets) {
      local cand = anchor + offset;
      if (AIMap.IsValidTile(cand) && AIRail.BuildRailDepot(cand, anchor)) {
        depotFound = true;
        break;
      }
    }
  }
  if (!depotFound) return { ok = false, reason = "depot_blocked" };

  return { ok = true, reason = "ok" };
}

/* V184 : reinitialisation du chemin a une seule recherche, y compris apres chargement. */
function OpexAI::_initRailSearchSlots()
{
  this._v184RailSlots = null;
  this._v184SlotCursor = 0;
}
