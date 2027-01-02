// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Journal de sortie des avions. Charge au chargement du script, avant que la
 * classe OpexAI ne soit instanciee, seulement si le masque probes allume
 * DECISION_LOG (settings.nut, OpexLoadBusDistrictSettings) : au defaut et a
 * probes=2, ni module ni substitution. Il observe la file d'evenements et ne
 * decide rien : _processEvents est remplace par sa copie generee
 * qui conserve le traitement des evenements a quelques appels d'observation
 * pres. Aucune fonction de l'API du jeu n'est remplacee.
 *
 * AIR_PREVIEW_OFFER : avant-premiere d'avion recue, jugee apres son traitement.
 * Le jeu retire l'offre au bout de 20 jours (engine.cpp, preview_wait) :
 * accepted=0 avec mode_air=1 veut dire une offre traitee trop tard. L'evenement
 * ne donne pas l'identifiant du moteur : une fois l'offre prise, le moteur entre
 * dans AIEngineList pour nous et se retrouve par son nom (matches = moteurs de
 * ce nom, le plus recent est retenu).
 * AIR_ENGINE_PUBLIC : sortie publique d'un avion, lue avant le traitement de
 * l'evenement. in_list = types d'aeroport dont la liste des avions du catalogue
 * contient deja le moteur ; owned = nos exemplaires ; block = blocage des
 * avant-premieres de NewVehicleAvailable (engine.cpp) : avant-premiere prise et
 * aucun exemplaire. preview = -1 et block = -1 quand la partie a ete rechargee
 * apres la date de conception (offre inconnue). Le nom, en dernier champ, relie
 * une offre refusee a sa sortie publique. */

/* Date du chargement du script : celle de la sauvegarde pour une partie reprise. */
OPEX_AIR_INTRO_LOG <- { accepted = {}, scriptDate = AIDate.GetCurrentDate() };

function OpexAirIntroLogDate(date)
{
  if (!AIDate.IsValidDate(date)) return "-1";
  return AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-" + AIDate.GetDayOfMonth(date);
}

/* Nombre de types d'aeroport dont la liste vivante contient le moteur. */
function OpexAirIntroLogListed(owner, engine)
{
  local catalog = owner._catalog;
  if (catalog == null || !("airPlaneChoicesByAirport" in catalog)
      || catalog.airPlaneChoicesByAirport == null) return 0;
  local count = 0;
  foreach (airportType, planes in catalog.airPlaneChoicesByAirport) {
    if (planes == null) continue;
    foreach (plane in planes) {
      if (("id" in plane) && plane.id == engine) {
        count++;
        break;
      }
    }
  }
  return count;
}

function OpexAirIntroLogOffer(event)
{
  local offer = AIEventEnginePreview.Convert(event);
  if (offer == null || offer.GetVehicleType() != AIVehicle.VT_AIR) return;
  return { taken = false, name = offer.GetName(), capacity = offer.GetCapacity(),
      speed = offer.GetMaxSpeed(), seen = AIDate.GetCurrentDate() };
}

function OpexAirIntroLogResolve(offer)
{
  local state = OPEX_AIR_INTRO_LOG;
  local engine = -1;
  local design = -1;
  local matches = 0;
  local engines = AIEngineList(AIVehicle.VT_AIR);
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    if (AIEngine.GetName(e) != offer.name) continue;
    matches++;
    local d = AIEngine.GetDesignDate(e);
    if (engine < 0 || d > design) {
      engine = e;
      design = d;
    }
  }
  if (offer.taken && engine >= 0) state.accepted.rawset(engine, offer.seen);
  OpexDecide("AIR_PREVIEW_OFFER", "accepted=" + (offer.taken ? 1 : 0)
      + " mode_air=" + (MODE_AIR ? 1 : 0) + " engine=" + engine
      + " design=" + OpexAirIntroLogDate(design) + " seen=" + OpexAirIntroLogDate(offer.seen)
      + " matches=" + matches + " capacity=" + offer.capacity + " speed=" + offer.speed
      + " name=" + offer.name);
}

function OpexAirIntroLogPublic(owner, event)
{
  local state = OPEX_AIR_INTRO_LOG;
  local available = AIEventEngineAvailable.Convert(event);
  if (available == null) return;
  local engine = available.GetEngineID();
  if (!AIEngine.IsValidEngine(engine) || AIEngine.GetVehicleType(engine) != AIVehicle.VT_AIR) return;
  local design = AIEngine.GetDesignDate(engine);
  local owned = AIGroup.GetNumEngines(AIGroup.GROUP_ALL, engine);
  local preview = 0;
  if (engine in state.accepted) preview = 1;
  else if (owner._loadedFromSave && design < state.scriptDate) preview = -1;
  local block = 0;
  if (preview == 1 && owned == 0) block = 1;
  else if (preview < 0 && owned == 0) block = -1;
  OpexDecide("AIR_ENGINE_PUBLIC", "engine=" + engine + " design=" + OpexAirIntroLogDate(design)
      + " in_list=" + OpexAirIntroLogListed(owner, engine) + " owned=" + owned
      + " preview=" + preview + " block=" + block + " plane_type=" + AIEngine.GetPlaneType(engine)
      + " capacity=" + AIEngine.GetCapacity(engine) + " name=" + AIEngine.GetName(engine));
}

// Record aircraft offers while processing the normal event queue.
function OpexProcessEventsAirIntro()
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
      OpexAirIntroLogPublic(this, event);
      this._onEngineAvailable(event);
    } else if (eventType == AIEvent.ET_ENGINE_PREVIEW) {
      local offer = OpexAirIntroLogOffer(event);
      if (MODE_AIR) {
        local previewEvt = AIEventEnginePreview.Convert(event);
        if (previewEvt != null && previewEvt.GetVehicleType() == AIVehicle.VT_AIR) {
          if (previewEvt.AcceptPreview()) {
            if (offer != null) offer.taken = true;
            this._recomputeEpochBounds = true;
            if (this._catalog != null) OpexRefreshEpochBounds(this._catalog);
            this._markDirty("engine_available", ["air"], ["air"], true, true, "engine", -1,
                            "air", true);
          }
        }
      }
      /* Le prochain refresh compare les listes de moteurs par type d'aeroport. */
      if (offer != null) OpexAirIntroLogResolve(offer);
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

OpexAI._processEvents <- OpexProcessEventsAirIntro;
