// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Reuse catalogue data while ranking the available rail engines.

function OpexRefreshRailIndexed()
{
  if (EQUIPMENT_ROI_PROBE || (RAIL_ENGINE_VALUE & 8) != 0) return this._uncachedRail();
  this.loco = null;
  this.railLocos = [];
  this.wagonByCargo = {};
  this.locoByCargoWagons = {};
  this.locoByCargoWagonsDist = {};
  this.wagonChoicesByCargo = {};

  /* `station_spread` est la borne que CmdBuildRailStation controle sur `length`. Dans OpenTTD
   * 15.3 elle est entiere, entre 4 et 64, et vaut 12 dans la configuration gelee ; on lit donc la
   * partie, jamais un "7" suppose. Une valeur invalide signifie API/reglage indisponible : mieux
   * vaut alors rendre le rail non constructible que fabriquer une longueur silencieuse. */
  this.platformLength = AIGameSettings.GetValue("station.station_spread");
  this.maxTrainLength = AIGameSettings.GetValue("vehicle.max_train_length");
  this.freightTrainMultiplier = AIGameSettings.GetValue("vehicle.freight_trains");
  this.railCoverage = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  if (this.platformLength < 1 || this.freightTrainMultiplier < 1 || this.railCoverage < 1) return;
  /* Types disponibles pour la compagnie : preference par ID, puis choix economique
   * optionnel. Aucun type ni aucune date d'introduction n'est code en dur ici. */
  local types = AIRailTypeList();
  types.Valuate(AIRail.IsRailTypeAvailable);
  types.KeepValue(1);
  /* Le choix ne doit PAS dependre de l'ordre d'iteration : le tri par defaut d'une AIList est
   * SORT_BY_VALUE DECROISSANT (script_list.cpp:397-403), donc le Valuate ci-dessus change cet
   * ordre. L'ancien "le dernier gagne" rendait le type de rail dependant du tri -- invisible a
   * 3 ans de partie ou un seul type est disponible, et instable des qu'il y en a plusieurs.
   * Comparer les identifiants pour rendre le choix independant de ce tri. */
  /* Trier la liste native par identifiant. La valeur de disponibilite vaut 1 pour tous.
   * Begin() rend le maximum historique, ou le minimum sous bit 4 (actif au defaut). */
  types.Sort(AIList.SORT_BY_ITEM, AIList.SORT_DESCENDING);
  if ((RAIL_ENGINE_VALUE & 4) != 0) types.Sort(AIList.SORT_BY_ITEM, AIList.SORT_ASCENDING);
  local chosen = types.IsEmpty() ? -1 : types.Begin();
  if (chosen < 0) return;
  this.railType = chosen;
  AIRail.SetCurrentRailType(chosen);
  this.costTrackPerTile = AIRail.GetBuildCost(chosen, AIRail.BT_TRACK);
  this.costStation = AIRail.GetBuildCost(chosen, AIRail.BT_STATION);
  /* Prix du depot disponible aux devis qui le comptent, dont OpexRailLineCapital.
   * Le classement initial d'OpexLineEconomics ne l'inclut pas dans son infraCost. */
  this.costRailDepot = AIRail.GetBuildCost(chosen, AIRail.BT_DEPOT);
  this.costRailSignal = AIRail.GetBuildCost(chosen, AIRail.BT_SIGNAL);

  local engines = AIEngineList(AIVehicle.VT_RAIL);
  engines.Valuate(AIEngine.IsBuildable);
  engines.KeepValue(1);
  /* Sans le filtre du bit 16, on retient pour chaque cargo le plus grand wagon de tous
   * les types de voie. Des que la compagnie dispose du monorail (premiere locomotive, 1998-1999 en
   * tempere), ses wagons plus grands l'emportent alors que `chosen` reste le rail classique : le
   * depot refuse chaque wagon et toute ligne neuve finit en NOTRAIN. Filtre natif, avant la boucle :
   * les moteurs des autres types ne coutent plus d'iteration. */
  if ((RAIL_ENGINE_VALUE & 16) != 0) {
    engines.Valuate(AIEngine.CanRunOnRail, chosen);
    engines.KeepValue(1);
  }
  for (local e = engines.Begin(); !engines.IsEnd(); e = engines.Next()) {
    if (AIEngine.IsWagon(e)) {
      local cargo = AIEngine.GetCargoType(e);
      local capacity = AIEngine.GetCapacity(e);
      if (capacity <= 0) continue;
      /* Retenir le wagon de plus grande capacite par cargo. La sonde de rentabilite conserve en parallele
       * les alternatives SANS changer ce departage, y compris son premier-gagne en cas d'egalite. */
      local replaces = !(cargo in this.wagonByCargo) || capacity > this.wagonByCargo[cargo].capacity;
      if (!replaces) continue;
      local cargoWeight = AICargo.GetWeight(cargo, capacity);
      /* Le moteur applique `vehicle.freight_trains` aux seuls cargos fret dans Train::GetWeight.
       * AICargo.GetWeight livre le poids nu, donc le multiplicateur lu ci-dessus est indispensable
       * pour que la masse utilisee par le catalogue soit celle du convoi plein reel. */
      if (AICargo.IsFreight(cargo)) cargoWeight *= this.freightTrainMultiplier;
      local wagonWeight = AIEngine.GetWeight(e);
      local entry = {
        id = e, capacity = capacity, speed = AIEngine.GetMaxSpeed(e), price = AIEngine.GetPrice(e),
        weight = wagonWeight, fullWeight = wagonWeight + cargoWeight,
        runningCost = AIEngine.GetRunningCost(e), ageYears = AIEngine.GetMaxAge(e) / 365,
      };
      this.wagonByCargo.rawset(cargo, entry);
    } else {
      /* [!] PIEGE D'API, verifie le 2026-08-28. CanRunOnRail() ne suffit PAS : une locomotive
       * ELECTRIQUE "peut rouler" sur une voie non electrifiee (elle peut y etre tractee), mais
       * elle n'y a AUCUNE PUISSANCE. Symptome observe : AIEngine.IsBuildable et CanRunOnRail
       * rendaient tous deux vrai, le depot etait valide, la tresorerie suffisante -- et
       * AIVehicle.BuildVehicle echouait avec ERR_UNKNOWN sur les 100 tentatives. Le diagnostic
       * qui a tranche : engine_rail = 1 (electrifie) contre depot_rail = 0.
       * HasPowerOnRail() est le bon predicat. */
      if (!AIEngine.CanRunOnRail(e, chosen)) continue;
      if (!AIEngine.HasPowerOnRail(e, chosen)) continue;
      local speed = AIEngine.GetMaxSpeed(e);
      local power = AIEngine.GetPower(e);
      local weight = AIEngine.GetWeight(e);
      local tractiveEffort = AIEngine.GetMaxTractiveEffort(e);
      if (speed <= 0 || power <= 0 || weight <= 0 || tractiveEffort <= 0) continue;
      local entry = {
        id = e, speed = speed, power = power, weight = weight, tractiveEffort = tractiveEffort,
        price = AIEngine.GetPrice(e), runningCost = AIEngine.GetRunningCost(e),
        ageYears = AIEngine.GetMaxAge(e) / 365,
      };
      this.railLocos.append(entry);
      /* Conserve seulement le comparateur historique pour OL annuel : il ne decide plus RIEN. */
      if (this.loco == null || speed > this.loco.speed) {
        this.loco = entry;
      }
    }
  }

  local maxWagons = OpexRailNominalMaxWagons(this.platformLength);
  if (maxWagons < 1 || this.railLocos.len() == 0) return;
  for (local i = 1; i < this.railLocos.len(); i++) {
    local current = this.railLocos[i];
    local j = i - 1;
    while (j >= 0 && this.railLocos[j].speed < current.speed) {
      this.railLocos[j + 1] = this.railLocos[j];
      j--;
    }
    this.railLocos[j + 1] = current;
  }
  OpexRailIndexChoices(this, maxWagons);
}
