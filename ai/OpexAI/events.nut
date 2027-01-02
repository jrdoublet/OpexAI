// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Methodes de la tache, chargees apres la declaration de la classe OpexAI. */
/* Compte avant toute branche de _processEvents : les continue existants ne doivent jamais
 * rendre un evenement invisible. Les conversions restent limitees au seul ID necessaire pour
 * dedoublonner ET_VEHICLE_UNPROFITABLE dans la fenetre annuelle. */
function OpexObserveEventExposure(event, eventType)
{
  if (!PROBE_EVENT_EXPOSURE || EVENT_EXPOSURE_LEDGER == null) return;
  local entry = EVENT_EXPOSURE_LEDGER;
  if (eventType == AIEvent.ET_VEHICLE_CRASHED) {
    entry.vehicle_crashed++;
    local crash = AIEventVehicleCrashed.Convert(event);
    if (crash != null && crash.GetCrashReason() == AIEventVehicleCrashed.CRASH_TRAIN) {
      entry.crashed_train++;
    } else entry.crashed_other++;
  } else if (eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT) entry.vehicle_waiting_in_depot++;
  else if (eventType == AIEvent.ET_INDUSTRY_OPEN) entry.industry_open++;
  else if (eventType == AIEvent.ET_INDUSTRY_CLOSE) entry.industry_close++;
  else if (eventType == AIEvent.ET_TOWN_FOUNDED) entry.town_founded++;
  else if (eventType == AIEvent.ET_ENGINE_AVAILABLE) entry.engine_available++;
  else if (eventType == AIEvent.ET_VEHICLE_LOST) entry.vehicle_lost++;
  else if (eventType == AIEvent.ET_SUBSIDY_OFFER) entry.subsidy_offer++;
  else if (eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED) entry.subsidy_offer_expired++;
  else if (eventType == AIEvent.ET_SUBSIDY_AWARDED) entry.subsidy_awarded++;
  else if (eventType == AIEvent.ET_SUBSIDY_EXPIRED) entry.subsidy_expired++;
  else if (eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) entry.vehicle_autoreplaced++;
  else if (eventType == AIEvent.ET_VEHICLE_UNPROFITABLE) {
    entry.vehicle_unprofitable++;
    local unprofitable = AIEventVehicleUnprofitable.Convert(event);
    if (unprofitable != null) entry.unprofitable_vehicles.rawset(unprofitable.GetVehicleID(), true);
  } else if (eventType == AIEvent.ET_AIRCRAFT_DEST_TOO_FAR) entry.aircraft_dest_too_far++;
  else if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) entry.station_first_vehicle++;
  else if (eventType == AIEvent.ET_ROAD_RECONSTRUCTION) entry.road_reconstruction++;
  else if (eventType == AIEvent.ET_ENGINE_PREVIEW) entry.engine_preview++;
  else if (eventType == AIEvent.ET_EXCLUSIVE_TRANSPORT_RIGHTS) entry.exclusive_transport_rights++;
  else entry.other++;
}
/* note une invalidation sans la consommer. Les listes sont volontairement passees par
 * valeur, ce qui garde l'etat serialisable et le routeur sans dependance aux objets de plan.
 * Cette tranche ne change AUCUN dueCycle, ni `_portfolioInvalidated`, ni un candidat. */
function OpexAI::_markDirty(reason, catalogLayers = null, candidateLayers = null,
                            portfolio = false, selection = false, affectedKind = null,
                            affectedId = -1, affectedMode = null, targetedRelevant = true)
{
  {
    if (reason == "industry_open" || reason == "industry_close") {
      this._bumpLayerRevision("industries", true);
    } else if (reason == "town_founded") {
      this._bumpLayerRevision("towns", true);
    } else if (reason == "engine_available" && affectedMode != null) {
      this._bumpLayerRevision("engines." + affectedMode, true);
    }
  }
  {
    if (reason == "town_founded" && affectedId >= 0)
      OPEX_AIR_CAT_TOWN_REV.rawset(affectedId,
          (affectedId in OPEX_AIR_CAT_TOWN_REV ? OPEX_AIR_CAT_TOWN_REV[affectedId] : 0) + 1);
    /* Le prochain refresh compare les listes de moteurs par type d'aeroport. */
  }
  if (CATALOG_EARLY_LAYERS != null && this._layerRevisions != null) {
    local key = reason == "engine_available" && (affectedMode == "rail" || affectedMode == "road")
        ? "engines." + affectedMode
        : (reason == "industry_open" || reason == "industry_close" ? "industries" : null);
    if (key != null) {
      this._asyncGenerationPending = true;
      if (DECISION_LOG) OpexDecide("PO01C_EVENT", "layer=" + key
          + " revision=" + this._getLayerRevision(key) + " reason=" + reason + " id=" + affectedId);
    }
  }
  /* Le routeur alimente en permanence la file reactive ; le catalogue suit ses propres revisions ci-dessus. */
  if (this._staleness == null) return;
  local revisionBumped = false;
  if (PROBE_DECISION_DELTA && !this._staleness.topBeforeCaptured) {
    this._ensureSelection();
    this._staleness.topBefore = OpexFormatBestProjectSig(this._projects);
    this._staleness.topBeforeCaptured = true;
  }
  if (catalogLayers != null) {
    foreach (layer in catalogLayers) {
      if (layer in this._staleness.catalog) {
        if (targetedRelevant && !this._staleness.catalog[layer]) {
          this._staleness.revisions.catalog[layer]++;
          this._staleness.dirtySince.catalog[layer] = AIDate.GetCurrentDate();
          if (layer == "water") {
            this._staleness.waterCatalogDirtyDate = AIDate.GetCurrentDate();
            this._staleness.waterCatalogDirtyTick = AIController.GetTick();
          }
          revisionBumped = true;
        }
        this._staleness.catalog[layer] = true;
      }
    }
  }
  if (candidateLayers != null) {
    foreach (layer in candidateLayers) {
      if (layer in this._staleness.candidates) {
        if (targetedRelevant && !this._staleness.candidates[layer]) {
          this._staleness.revisions.candidates[layer]++;
          this._staleness.dirtySince.candidates[layer] = AIDate.GetCurrentDate();
          revisionBumped = true;
        }
        this._staleness.candidates[layer] = true;
      }
    }
  }
  if (portfolio) {
    if (targetedRelevant && !this._staleness.portfolio) {
      this._staleness.revisions.portfolio++;
      this._staleness.dirtySince.portfolio = AIDate.GetCurrentDate();
      revisionBumped = true;
    }
    this._staleness.portfolio = true;
  }
  if (selection) {
    if (targetedRelevant && !this._staleness.selection) {
      this._staleness.revisions.selection++;
      this._staleness.dirtySince.selection = AIDate.GetCurrentDate();
      revisionBumped = true;
    }
    this._staleness.selection = true;
  }
  this._staleness.events++;
  if (reason in this._staleness.reasons) this._staleness.reasons[reason]++;
  else this._staleness.reasons.rawset(reason, 1);
  if (affectedId >= 0) {
    if (affectedKind == "town") this._staleness.towns.rawset("" + affectedId, true);
    else if (affectedKind == "industry") this._staleness.industries.rawset("" + affectedId, true);
    else if (affectedKind == "engine") {
      this._staleness.engines.rawset("" + affectedId, true);
      if (affectedMode != null) this._staleness.engineModes.rawset("" + affectedId, affectedMode);
    }
  }
  OpexLogCatalogueProbe("C39_DIRTY", "reason=" + reason + " catalog=" + (catalogLayers != null ? catalogLayers.len() : 0)
             + " candidates=" + (candidateLayers != null ? candidateLayers.len() : 0)
             + " portfolio=" + (portfolio ? 1 : 0) + " selection=" + (selection ? 1 : 0)
             + " id=" + affectedId);
  if (PROBE_LAYER_REVISIONS && revisionBumped) {
    OpexLogCatalogueProbe("C41_REVISION", OpexFormatLayerRevisions(this._staleness.revisions));
  }
  if (targetedRelevant && candidateLayers != null) {
    local targeted = affectedId >= 0 && (affectedKind == "town" || affectedKind == "industry")
        && reason != "industry_close";
    /* Un moteur neuf releve d'une regeneration de mode ; sa couche
     * engines a deja enfile la regeneration complete et le routeur ne la double pas. */
    local shouldRoute = targeted;
    local modes = [];
    foreach (layer in candidateLayers) {
      if (targeted && affectedKind == "town" && layer == "water") continue;
      modes.append(layer);
    }
    if (shouldRoute && modes.len() > 0) {
      this._enqueueEntityRefresh(modes, targeted ? affectedKind : null,
                             targeted ? affectedId : -1, targeted, reason);
    }
  }
}
/* photographie coalescee juste avant de jeter l'etat, apres la regeneration mensuelle
 * historique. La signature du premier projet ne sert pas encore a DECIDER : elle donne au
 * diagnostic le resultat auquel les futures invalidations devront etre comparees. */
function OpexAI::_logStalenessRefresh(reason)
{
  if (!PROBE_POOL_INVALIDATION || this._staleness == null) return;
  local cat = "";
  foreach (layer in ["cargos", "towns", "industries", "rail", "road", "air", "water"]) {
    if (!this._staleness.catalog[layer]) continue;
    /* `slice`/`substr` differs between Squirrel builds; names explicites gardent la sonde
     * compatible avec l'API embarquee d'OpenTTD. */
    if (layer == "cargos") cat += "c";
    else if (layer == "towns") cat += "t";
    else if (layer == "industries") cat += "i";
    else if (layer == "rail") cat += "r";
    else if (layer == "road") cat += "d";
    else if (layer == "air") cat += "a";
    else if (layer == "water") cat += "w";
  }
  if (cat == "") cat = "-";
  local cand = "";
  foreach (layer in ["rail", "road", "air", "water"]) {
    if (!this._staleness.candidates[layer]) continue;
    if (layer == "rail") cand += "r";
    else if (layer == "road") cand += "d";
    else if (layer == "air") cand += "a";
    else if (layer == "water") cand += "w";
  }
  if (cand == "") cand = "-";
  local towns = 0;
  foreach (key, value in this._staleness.towns) towns++;
  local industries = 0;
  foreach (key, value in this._staleness.industries) industries++;
  local engines = 0;
  foreach (key, value in this._staleness.engines) engines++;
  local top = OpexFormatBestProjectSig(this._projects);
  local topBefore = this._staleness.topBeforeCaptured ? this._staleness.topBefore : top;
  local topChanged = topBefore != top;
  local waterAgeDays = this._staleness.waterCatalogDirtyDate >= 0
      ? AIDate.GetCurrentDate() - this._staleness.waterCatalogDirtyDate : -1;
  OpexLogCatalogueProbe("C39_REFRESH", "reason=" + reason + " events=" + this._staleness.events
             + " cat=" + cat + " cand=" + cand + " portfolio=" + (this._staleness.portfolio ? 1 : 0)
             + " selection=" + (this._staleness.selection ? 1 : 0) + " towns=" + towns
             + " industries=" + industries + " engines=" + engines + " top=" + top);
  if (PROBE_DECISION_DELTA && this._staleness.events > 0) {
    OpexLogCatalogueProbe("C39_DECISION_DELTA", "events=" + this._staleness.events + " top_before="
               + topBefore + " top_after=" + top + " top_changed=" + (topChanged ? 1 : 0));
    foreach (engine, mode in this._staleness.engineModes) {
      OpexLogCatalogueProbe("C39_ENGINE_DELTA", "engine=" + engine + " mode=" + mode + " retained="
                 + (OpexCatalogContainsEngine(this._catalog, engine.tointeger(), mode) ? 1 : 0)
                 + " top_changed=" + (topChanged ? 1 : 0));
      if (PROBE_AIR_ENGINE_REASON && mode == "air") {
        local engineId = engine.tointeger();
        local planeType = AIEngine.IsValidEngine(engineId) ? AIEngine.GetPlaneType(engineId) : -1;
        local capacity = AIEngine.IsValidEngine(engineId) ? AIEngine.GetCapacity(engineId) : -1;
        OpexLogCatalogueProbe("C39_AIR_ENGINE_REASON", "engine=" + engine + " reason="
                   + OpexDiagnoseUnusedAirEngine(this._catalog, engineId) + " plane_type="
                   + planeType + " capacity=" + capacity);
      }
    }
  }
  /* le rebuild historique vient effectivement de refaire tout le catalogue et le
   * portefeuille ; il peut donc acquitter toutes les couches. Les micro-taches futures ne
   * copieront que leurs propres revisions. */
  if (PROBE_LAYER_REVISIONS) {
    /* publier AVANT de remettre les dates a blanc. Seules les revisions reellement
     * marquees ont un horodatage >= 0 ; une invalidation prefiltree n'est pas un faux age. */
    if (LEDGER_STALENESS_ENABLED) {
      foreach (layer in ["cargos", "towns", "industries", "rail", "road", "air", "water"]) {
        local since = this._staleness.dirtySince.catalog[layer];
        if (since >= 0) {
          OpexLogLayerStalenessProbe("C41_STALENESS_ACK", "layer=catalog." + layer + " method=full"
                              + " revision=" + this._staleness.revisions.catalog[layer]
                              + " age_days=" + (AIDate.GetCurrentDate() - since));
        }
      }
      foreach (layer in ["rail", "road", "air", "water"]) {
        local since = this._staleness.dirtySince.candidates[layer];
        if (since >= 0) {
          OpexLogLayerStalenessProbe("C41_STALENESS_ACK", "layer=candidates." + layer + " method=full"
                              + " revision=" + this._staleness.revisions.candidates[layer]
                              + " age_days=" + (AIDate.GetCurrentDate() - since));
        }
      }
      if (this._staleness.dirtySince.portfolio >= 0) {
        OpexLogLayerStalenessProbe("C41_STALENESS_ACK", "layer=portfolio method=full revision="
                            + this._staleness.revisions.portfolio + " age_days="
                            + (AIDate.GetCurrentDate() - this._staleness.dirtySince.portfolio));
      }
      if (this._staleness.dirtySince.selection >= 0) {
        OpexLogLayerStalenessProbe("C41_STALENESS_ACK", "layer=selection method=full revision="
                            + this._staleness.revisions.selection + " age_days="
                            + (AIDate.GetCurrentDate() - this._staleness.dirtySince.selection));
      }
    }
    this._staleness.acknowledged.catalog = {
      cargos = this._staleness.revisions.catalog.cargos, towns = this._staleness.revisions.catalog.towns,
      industries = this._staleness.revisions.catalog.industries, rail = this._staleness.revisions.catalog.rail,
      road = this._staleness.revisions.catalog.road, air = this._staleness.revisions.catalog.air,
      water = this._staleness.revisions.catalog.water,
    };
    this._staleness.acknowledged.candidates = {
      rail = this._staleness.revisions.candidates.rail, road = this._staleness.revisions.candidates.road,
      air = this._staleness.revisions.candidates.air, water = this._staleness.revisions.candidates.water,
    };
    this._staleness.acknowledged.portfolio = this._staleness.revisions.portfolio;
    this._staleness.acknowledged.selection = this._staleness.revisions.selection;
    if (this._staleness.events > 0) {
      OpexLogCatalogueProbe("C41_ACK", "reason=" + reason + " "
                 + OpexFormatLayerRevisions(this._staleness.acknowledged)
                 + " water_staleness_age_days=" + waterAgeDays);
    }
  }
  this._staleness.catalog = { cargos = false, towns = false, industries = false, rail = false,
                              road = false, air = false, water = false };
  this._staleness.candidates = { rail = false, road = false, air = false, water = false };
  this._staleness.portfolio = false;
  this._staleness.selection = false;
  this._staleness.reasons = {};
  this._staleness.towns = {};
  this._staleness.industries = {};
  this._staleness.engines = {};
  this._staleness.engineModes = {};
  this._staleness.events = 0;
  this._staleness.topBefore = "none";
  this._staleness.topBeforeCaptured = false;
  this._staleness.waterCatalogDirtyDate = -1;
  this._staleness.waterCatalogDirtyTick = -1;
  this._staleness.dirtySince = {
    catalog = { cargos = -1, towns = -1, industries = -1, rail = -1, road = -1, air = -1, water = -1 },
    candidates = { rail = -1, road = -1, air = -1, water = -1 }, portfolio = -1, selection = -1,
  };
}
/* File d'evenements. Date au format YYYY-MM-DD avec zeros initiaux. */
function OpexEventBacklogDateText(date)
{
  local month = AIDate.GetMonth(date);
  local day = AIDate.GetDayOfMonth(date);
  return AIDate.GetYear(date) + "-"
      + (month < 10 ? "0" + month : "" + month) + "-"
      + (day < 10 ? "0" + day : "" + day);
}

function OpexEventBacklogFlush(curDate)
{
  local dateText = OpexEventBacklogDateText(curDate);
  OpexDiagLog("EVENT_BACKLOG date=" + dateText
      + " calls=" + EVENT_BACKLOG_CALLS
      + " events=" + EVENT_BACKLOG_EVENTS
      + " max_burst=" + EVENT_BACKLOG_MAX_BURST
      + " ops_total=" + EVENT_BACKLOG_OPS_TOTAL
      + " ops_max=" + EVENT_BACKLOG_OPS_MAX);
  EVENT_BACKLOG_CALLS = 0;
  EVENT_BACKLOG_EVENTS = 0;
  EVENT_BACKLOG_MAX_BURST = 0;
  EVENT_BACKLOG_OPS_TOTAL = 0;
  EVENT_BACKLOG_OPS_MAX = 0;
  EVENT_BACKLOG_MONTH = AIDate.GetYear(curDate) * 12 + AIDate.GetMonth(curDate);
}

/* Event moteur exact : CRASH_TRAIN est emis dans train_cmd.cpp au moment ou deux trains
 * entrent en collision. XC garde la ligne, le vehicule, la tuile et les victimes ; RX reste le
 * filet annuel pour toute disparition sans evenement reconnu.
 * EVENT_BACKLOG : une seule boucle. Flag eteint, le dispatch est celui d'origine ;
 * la sonde ne fait que tester `backlog` (avant, dans, et apres la boucle). */
function OpexAI::_processEvents()
{
  if (AIR_PICKUP_RELEASE.len() > 0) {
    for (local i = AIR_PICKUP_RELEASE.len() - 1; i >= 0; i--) {
      local line = AIR_PICKUP_RELEASE[i];
      if (!("airPickup" in line) || OpexAirPickupClear(line)) AIR_PICKUP_RELEASE.remove(i);
    }
  }
  local backlog = PROBE_EVENT_BACKLOG;
  local eventCount = 0;
  local mark = null;
  if (backlog) {
    local curDate = AIDate.GetCurrentDate();
    local ym = AIDate.GetYear(curDate) * 12 + AIDate.GetMonth(curDate);
    if (EVENT_BACKLOG_MONTH >= 0 && ym != EVENT_BACKLOG_MONTH) {
      OpexEventBacklogFlush(curDate);
    }
    if (EVENT_BACKLOG_MONTH < 0) {
      EVENT_BACKLOG_MONTH = ym;
    }
    mark = OpexOpsMeasureBegin();
  }
  while (AIEventController.IsEventWaiting()) {
    local event = AIEventController.GetNextEvent();
    if (event == null) continue;
    if (backlog) eventCount++;
    local eventType = event.GetEventType();
    if (PROBE_EVENT_EXPOSURE) OpexObserveEventExposure(event, eventType);
    if (PROBE_POOL_INVALIDATION) OpexLayerRegenObserveEvent(eventType);

    local spEv = PROBE_SPAN_TRACE ? OpexSpanBegin(OpexSpanEventKind(eventType)) : null;
    if (eventType == AIEvent.ET_VEHICLE_CRASHED) {
      this._onVehicleCrashed(event);
    } else if (eventType == AIEvent.ET_VEHICLE_WAITING_IN_DEPOT) {
    } else if (eventType == AIEvent.ET_VEHICLE_AUTOREPLACED) {
      this._onVehicleAutoreplaced(event);
    } else if (eventType == AIEvent.ET_VEHICLE_UNPROFITABLE) {
      this._onVehicleUnprofitable(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_CLOSE) {
      this._onIndustryClose(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER) {
      this._onSubsidyOffer(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_OFFER_EXPIRED) {
      this._onSubsidyOfferExpired(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_AWARDED) {
      this._onSubsidyAwarded(event);
    } else if (eventType == AIEvent.ET_SUBSIDY_EXPIRED) {
      this._onSubsidyExpired(event);
    } else if (eventType == AIEvent.ET_VEHICLE_LOST) {
      this._onVehicleLost(event);
    } else if (eventType == AIEvent.ET_INDUSTRY_OPEN) {
      this._onIndustryOpen(event);
    } else if (eventType == AIEvent.ET_TOWN_FOUNDED) {
      this._onTownFounded(event);
    } else if (eventType == AIEvent.ET_ENGINE_AVAILABLE) {
      this._onEngineAvailable(event);
    } else if (eventType == AIEvent.ET_ENGINE_PREVIEW) {
      if (MODE_AIR) {
        local previewEvt = AIEventEnginePreview.Convert(event);
        if (previewEvt != null && previewEvt.GetVehicleType() == AIVehicle.VT_AIR) {
          if (previewEvt.AcceptPreview()) {
            this._recomputeEpochBounds = true;
            if (this._catalog != null) OpexRefreshEpochBounds(this._catalog);
            this._markDirty("engine_available", ["air"], ["air"], true, true, "engine", -1,
                            "air", true);
          }
        }
      }
      /* Le prochain refresh compare les listes de moteurs par type d'aeroport. */
    } else if (eventType == AIEvent.ET_STATION_FIRST_VEHICLE) {
      this._onStationFirstVehicle(event);
    }
    if (spEv != null) OpexSpanEnd(spEv);
  }
  if (backlog) {
    local ops = OpexOpsMeasureEnd(mark);
    if (ops < 0) ops = 0;
    EVENT_BACKLOG_CALLS++;
    EVENT_BACKLOG_EVENTS += eventCount;
    if (eventCount > EVENT_BACKLOG_MAX_BURST) EVENT_BACKLOG_MAX_BURST = eventCount;
    EVENT_BACKLOG_OPS_TOTAL += ops;
    if (ops > EVENT_BACKLOG_OPS_MAX) EVENT_BACKLOG_OPS_MAX = ops;
  }
  // Depot arrival can precede autoreplacement. Read the updated fleet
  // after draining both events, including on the first pass after Load.
  if (OPEX_ROAD_SALES.len() > 0) OpexFinishRoadSales(this);
}
