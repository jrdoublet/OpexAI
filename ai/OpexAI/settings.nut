// Generated public settings from ai/OpexAI/settings.nut and src/opexai_info.nut.in.
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
OPEX_SETTING_DEFAULTS <- {
  opmagic_fix = 402620416,
  rail_consist_pct = 100,
  catalog_early_layers = 0,
  async_regeneration = 3,
  catalog_first_regeneration = 1,
  async_subtract_rival = 1,
  air_lazy_sites = 2,
  probes = 0,
  probes_more = 0,
  rail_flow_probe = 0,
  save_full_state = 1,
  opex_level = 1,
  fair_play_courtesy = 0,
  mode_air = 1,
  mode_rail = 1,
  mode_road = 1,
  mode_water = 1,
  road_solo_passengers = 1,
  road_freight_diversity = 1,
  road_freight_distance_bands = 1,
  road_initial_fleet = 4,
  road_extra_stops = 2,
  road_long_trace = 1,
  road_mail_on_bus_routes = 1,
  road_native_bus_sites = 1,
  rail_late_relax = 5,
  rail_goods_bypass = 0,
  goods_center_acceptance = 1,
  rail_goods_partial = 0,
  candidate_slices = 3,
  rail_bridge_renewal = 1,
  air_fast_publication = 3,
  air_grow_idle = 0,
  mail_station_band = 1,
  idle_awaited_lean = 1,
  air_renew_idle = 7759,
  air_airport_upgrade = 29,
  feeder_slice = 0,
  rail_platform_extend = 0,
  rail_siding_ranks = 0,
  rail_densify = 0,
  rail_trace_structure = 1,
  rail_net_probe = 0,
  rail_pax_hub = 0,
  rail_pax_crowd = 0,
  rail_estim_vivier = 123,
  air_estim_ligne = 7,
  estim_age = 0,
  estim_jeu = 4699,
  rail_densify_opts = 0,
  rail_engine_value = 53,
  async_abandon_ack = 1,
  mode_prio_absorb = 0,
  speed_units_fix = 15,
  air_review_fix = 141,
  rail_depot_place = 3,
  rail_build_options = 112,
  rail_band_opening = 8,
  air_publish_rows = 1,
  air_catalog_compact = 1,
  feeder_centre_lean = 1,
  sample_lean = 1,
  origin_lean = 1,
  statue_fleet = 1,
  statue_service = 1,
  statue_lean = 1,
  feeder_cost_lean = 1,
  mail_fast = 1,
  mail_group = 0,
  annual_sort = 0,
  refill_lean = 1,
  rail_proximity_lean = 1,
  origin_index_lean = 1,
  events_index = 1,
  events_lean = 1,
  portfolio_refresh_lean = 1,
  project_selection_lean = 1,
  feeder_origins = 0,
  road_recovery_scan = 0,
  selection_rank_once = 0,
  air_cadence_trip = 0,
  catchment_lean = 7,
  selection_reuse_lean = 127,
  late_game_lean = 255,
  lay_commands_lean = 15,
  project_update_lean = 1,
  post_build_lean = 1,
  catalog_lean = 7,
  mode_prio_slices = 1,
  rail_scan_lean = 1,
  rail_band_keep = 3,
  rail_weak_slope = 1,
  rail_pax_serve = 15,
  rail_list_first = 0,
  rail_lot_fresh = 0,
  first_freight_loop = 0,
  project_list_mix = 0,
  airport_town_access = 3,
  air_cap_turnover = 1,
  air_full_rest = 3,
  rail_plans_lean = 1,
  rail_site_lean = 3,
  rail_depot_pass = 1,
  rail_platform_fix = 3,
  rail_loco_autoreplace = 1,
  rail_extend_resume = 7,
  rail_band_split = 0,
  rail_grow_yield = 0,
  rail_sibling_once = 0,
  game_data_rules = 0,
  additional_game_rules = 0,
  rail_back_free = 0,
  rail_real_price = 14,
  rail_review_cases = 0,
  rail_arrival_accept = 3,
  pax_pair_lean = 1,
  pax_scan_lean = 1,
  rail_cut_lean = 1,
  freight_origins = 0,
  rail_pax_big_map = 253,
  rail_search_pool_hold = 3,
  magic_fix = 47,
  save_review_fix = 103,
  distance_and_road_costs = 3,
  loan_gate_off = 0,
  scale_fix = 133095,
  air_mail_lean = 1,
  feeder_observe_lean = 1,
  air_town_shuttle = 9,
  cargodist_fix = 1,
  air_hangar_orders = 0,
  air_first_load = 1,
  feeder_round_robin = 0,
  town_feeder_wait = 0,
  invest_arbitrage = 0,
  air_scan_fix = 31,
};

function OpexGetSetting(name)
{
  // OpenTTD 15.3 ScriptInfo::GetSettingDefaultValue returns -1 for an absent name.
  local value = AIController.GetSetting(name);
  if (value != -1) return value;
  if (name == "opex_level") return AIController.GetSetting("level");
  if (name == "mode_rail") return AIController.GetSetting("use_trains");
  if (name == "mode_road") return AIController.GetSetting("use_road_vehicles");
  if (name == "mode_air") return AIController.GetSetting("use_aircraft");
  if (name == "mode_water") return AIController.GetSetting("use_ships");
  if (name == "probes") {
    local signs = AIController.GetSetting("show_signs");
    local level = AIController.GetSetting("log_level");
    return (signs == 1 ? 2 : 0) | (level == 2 ? 256 : (level == 1 ? 4 : 0));
  }
  return OPEX_SETTING_DEFAULTS[name];
}

function OpexDiagLog(msg)
{
  if (DECISION_LOG) AILog.Info(msg);
}

/* Canonical developer settings loader. src/opexai_schema.py generates the public
 * copy with OpexGetSetting: public aliases and schema defaults for absent names.
 * Keep the decision logic here, shared by both generated profiles. */

/* Entier signe 32 bits : bits 0..30, max 2147483647.
 *   1 = toutes les sondes, 2 = panneaux, 4 = ancien alias journal,
 *   8/16/32/64/128 = groupes historiques, 256 = journal seul.
 *   512..1073741824 = canaux dedies. Le bit d'un canal individuel ne doit
 *   allumer aucun canal voisin ni forcer DECISION_LOG.
 * Les groupes historiques continuent a allumer leur ensemble et le journal. */
function OpexProbeEnabled(bit, legacyGroup = 0)
{
  return (OPEX_PROBE_MASK & (bit | legacyGroup)) != 0;
}

/* Textes de sonde (journaux, chaines). Le bit 2048 seul est PROBE_LOOP_OPS :
 * il ne rallume pas ces textes, pour que sleep_left mesure le reliquat.
 * probes=2 (bit 2) et tout autre bit les laissent actifs. */
function OpexProbeText()
{
  return OPEX_PROBE_MASK != 0 && OPEX_PROBE_MASK != 2048;
}

/* Load precede Start. Une nouvelle sauvegarde peut interrompre Start
 * avant que le niveau actif soit publie. */
function OpexRestoreLevel(data)
{
  if (data != null && "level" in data && typeof data.level == "integer") {
    if (data.level >= 0 && data.level <= 2) return data.level;
    if (data.level == 3) {
      // Manual switch between the last review and Save: restore ordinary
      // orders once after reconciliation without installing network hooks.
      if (!("_paxLinkReconcile" in OpexAI) && ("paxLink" in data) && typeof data.paxLink == "table"
          && ("orders" in data.paxLink) && typeof data.paxLink.orders == "table"
          && ("hubs" in data.paxLink.orders) && typeof data.paxLink.orders.hubs == "array") {
        // _pendingLines survives another Save before reconciliation.
        if ("lines" in data && typeof data.lines == "array" && data.lines.len()
            && typeof data.lines[0] == "table") data.lines[0].rawset("manualHubs", data.paxLink.orders.hubs);
      }
      return 1;
    }
  }
  return null;
}

function OpexResolveDifficulty()
{
  if (OPEX_RELOAD_LEVEL != null) return OPEX_RELOAD_LEVEL;
  local value = OpexGetSetting("opex_level");
  if (value == null || value < 0 || value > 2) return 1;
  return value;
}

/* Lu au constructeur : a zero, le registre garde la fonction historique. */
function OpexLoadCatalogRegenSettings()
{
  CATALOG_BUILDS_INITIAL_POOL = OpexGetSetting("catalog_first_regeneration") == 1;
  if (CATALOG_BUILDS_INITIAL_POOL)
    OPEX_WORKER_REGISTRY.regen_candidates.step = OpexWorkerRegenCandidatesCatalogStep;
}

function OpexConfigureEndB()
{
  // bindenv garde une reference faible. Limiter les substitutions a PUB et
  // Le renouvellement et le ferraillage gardent leur inventaire complet.
  ::OPEX_ENDB_INDEX <- { OpexLineStationId = OpexEndBActiveStationId };
  ::OpexPubIndexLine = OpexPubIndexLine.bindenv(OPEX_ENDB_INDEX);
  ::OpexStatueDispatchMarginal = OpexStatueDispatchMarginal.bindenv(OPEX_ENDB_INDEX);

  ::OPEX_ENDB_PRICE <- { OpexLineVehicleIds = OpexEndBLineVehicleIds };
  OPEX_ENDB_PRICE.OpexStatueLineProfit <- OpexStatueLineProfit.bindenv(OPEX_ENDB_PRICE);
  ::OpexPubStationUnit = OpexPubStationUnit.bindenv(OPEX_ENDB_PRICE);
  ::OpexStatueLineGrossRevenue = OpexStatueLineGrossRevenue.bindenv(OPEX_ENDB_PRICE);
}

function OpexLoadBridgeRenew()
{
  if (OpexGetSetting("rail_bridge_renewal") == 1) {
    BRIDGE_RENEW_MODE = 1;
    require("task_bridge_renew.nut");
  }
}

/* Les politiques partagent une seule lecture des reglages.
 * Fonction libre : n'affecte que des globales. Les mutations d'instance
 * restent dans Start(), juste apres l'appel. */
function OpexLoadSettings()
{
  /* Le masque doit etre initialise avant la toute premiere sonde AIR. */
  local probes = OpexGetSetting("probes");
  if (probes < 0) probes = 0;
  if ((probes & 1) != 0) probes = 2147483647;
  OPEX_PROBE_MASK = probes;
  OPEX_AIR_FLEET_SHADOW_PROBE = OpexProbeEnabled(8388608);
  local split = OpexGetSetting("async_regeneration");
  ASYNC_REGEN_ENABLED = (split & 1) != 0;
  ASYNC_KEEP_NON_AIR_ON_INVAL = split == 3;
  CATALOG_EARLY_LAYERS = ASYNC_REGEN_ENABLED && OpexGetSetting("catalog_early_layers") == 1
      ? { layer = null, ack = {} } : null;
  /* La valeur 1 deduit la part rivale dans les copies asynchrones et les bandes de rail. */
  ASYNC_SUBTRACT_RIVAL_CARGO = OpexGetSetting("async_subtract_rival") != 0;  // defaut 1 depuis le 10/12
  /* Recherche par tranches et sites aeriens a la demande, evalues ensemble a 1024x1024
   * seulement (portes A +631 k et B +1,11 M), sans gain mesure a 256x256 ; actifs des 1024x1024 tuiles. */
  local bigMap = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024;
  local lazyAirSitesSetting = OpexGetSetting("air_lazy_sites");
  OPEX_AIR_LAZY_SITES_ENABLED = lazyAirSitesSetting == 1 || (lazyAirSitesSetting == 2 && bigMap);
  /* Publication aerienne rapide et cache des sites, evalues ensemble a 1024x1024
   * (porte B +680 k, porte A +237 k non significative) ; negatifs a 256x256 (banc PC -195 k, 6/14).
   * Le cache des sites suit toujours la surface de la carte. */
  LARGE_MAP_SITE_CACHE = bigMap;
  /* --- 1. Systeme et persistance --- */
  DEBUG_SIGNS = (probes & 2) != 0;
  DECISION_LOG = (probes & 508) != 0;
  PORTFOLIO_LOG = DECISION_LOG;
  SAVE_FULL_STATE = OpexGetSetting("save_full_state") != 0;
  OPEX_DIFFICULTY = OpexResolveDifficulty();
  OPEX_LEVEL_LIMITS = !OpexLevelAllows("encroach_rival_catchment") || !OpexLevelAllows("compete_primary_industry")
      || !OpexLevelAllows("airport_rival_town") || !OpexLevelAllows("preempt_last_airport_slot");
  FAIR_PLAY_COURTESY = OpexGetSetting("fair_play_courtesy") == 1;
  if (FAIR_PLAY_COURTESY) OPEX_LEVEL_LIMITS = true;
  // Crochets de l'echange d'aeroport selon le niveau : poses ici, une fois, sans garde par passe.
  if (AIR_AIRPORT_UPGRADE) OpexAirUpgradeDifficultyHooks();

  /* --- 2. Interrupteurs de mode et options rail --- */

  // Les interrupteurs permettent de limiter les moyens de transport disponibles.
  MODE_AIR = OpexGetSetting("mode_air") != 0;
  MODE_RAIL = OpexGetSetting("mode_rail") != 0;
  MODE_ROAD = OpexGetSetting("mode_road") != 0;
  MODE_WATER = OpexGetSetting("mode_water") != 0;
  // Couper aussi les modes que la partie interdit aux IA ou dont le plafond vaut 0.
  if (MODE_AIR && !OpexModeAllowedByGame("air")) MODE_AIR = false;
  if (MODE_RAIL && !OpexModeAllowedByGame("rail")) MODE_RAIL = false;
  if (MODE_ROAD && !OpexModeAllowedByGame("road")) MODE_ROAD = false;
  if (MODE_WATER && !OpexModeAllowedByGame("water")) MODE_WATER = false;
  /* Mode unique seulement : les bus autonomes avaient cannibalise AIR en multimodal. */
  ROAD_SOLO_PAX_ENABLED = OpexGetSetting("road_solo_passengers") == 1
      && MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  /* Uniquement en route seule, comme les bus sans autres modes de transport.
   * Si un autre mode est actif, conserver les valeurs multimodales. */
  local roadOnly = MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  ROAD_ONLY = roadOnly;
  ROAD_ONLY_STARTED = roadOnly;
  ROAD_FREIGHT_DIST_BANDS = OpexGetSetting("road_freight_distance_bands") == 1;
  if (!roadOnly) ROAD_FREIGHT_DIST_BANDS = false;
  ROAD_MAX_TRACE_TILES = ROAD_FREIGHT_DIST_BANDS ? 128 : 48;
  ROAD_INITIAL_FLEET_SIZE = OpexGetSetting("road_initial_fleet");
  if (ROAD_INITIAL_FLEET_SIZE < 0) ROAD_INITIAL_FLEET_SIZE = 0;
  if (ROAD_INITIAL_FLEET_SIZE > 16) ROAD_INITIAL_FLEET_SIZE = 16;
  if (!roadOnly) ROAD_INITIAL_FLEET_SIZE = 0;
  ROAD_MAIL_ON_PAX_ENABLED = OpexGetSetting("road_mail_on_bus_routes") == 1;
  if (!roadOnly) ROAD_MAIL_ON_PAX_ENABLED = false;
  ROAD_FREIGHT_BAND_LIMITS = [[64, 128], [32, 63], [7, 31]];
  /* Trace de 192 tuiles pour les voyageurs (bande -1, BFS, L) sans reordonner
   * les bandes fret. La premiere bande non vide reste 64-128.
   * Hors route seule le trace reste 48.
   * bus_districts_overrides.nut lit ROAD_MAX_TRACE_TILES dans des fonctions,
   * pas au require ; main.nut appelle OpexLoadBusDistrictSettings() (qui fait
   * ce require) au chargement avant Start() / OpexLoadSettings(). */
  ROAD_BUS_LONG_TRACE_MODE = OpexGetSetting("road_long_trace");
  if (ROAD_BUS_LONG_TRACE_MODE != 1) ROAD_BUS_LONG_TRACE_MODE = 0;
  if (!roadOnly) ROAD_BUS_LONG_TRACE_MODE = 0;
  if (ROAD_BUS_LONG_TRACE_MODE == 1 && ROAD_FREIGHT_DIST_BANDS)
    ROAD_MAX_TRACE_TILES = 192;

  ROAD_FREIGHT_DIVERSITY = OpexGetSetting("road_freight_diversity") == 1
      && MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  ESTIMATOR_SCORES_PROBE = OpexProbeEnabled(536870912);
  RIVALS_OBSERVER_PROBE = OpexProbeEnabled(1073741824);
  local lateRelax = OpexGetSetting("rail_late_relax");
  RAIL_SCORE_TRACE_COUNT = 0;
  foreach (m, k in ESTIM_K_R_PRIOR) ESTIM_K_R[m] = k;
  /* Devis d'une autre implantation de gare (ancien rail_repair_site, fige a 1 le 20/12) : le
   * module capture les executants a son chargement, une seule fois. */
  if (RAIL_SITE_BIND == null) require("rail_repair_site.nut");
  if (RAIL_SITE_BIND != null) RAIL_SITE_BIND();
  /* Pont court de la voie 2 au-dessus de la voie 1. Une seule
   * installation, meme si OpexLoadSettings est rappelee. */
  if (!RAIL_BRIDGE_CROSS_INSTALLED) {
    RAIL_BRIDGE_CROSS_INSTALLED = true;
    require("rail_second_track_bridge.nut");
  }
  LONG_GOODS_FUNNEL_CENTER_TEST = OpexGetSetting("goods_center_acceptance") == 0 ? 0 : 1;
  SCHED_IDLE_PROBE_ENABLED = OpexProbeEnabled(67108864);
  RAIL_FLOW_PROBE_ENABLED = OpexGetSetting("rail_flow_probe") == 1;
  RAIL_FLOW_LAST_DAY = -1;
  RAIL_FLOW_CURSOR = 0;
  TERRAIN_BLOCKS_PROBE_MASK = OpexProbeEnabled(134217728) ? 1 : 0;
  RAIL_ABANDON_AUTOPSY_PROBE = OpexProbeEnabled(268435456);
  RAIL_LATE_RELAX_YEARS = (lateRelax != null && lateRelax > 0 && lateRelax <= 9) ? lateRelax : 0;
  RAIL_PLATFORM_EXTEND = OpexGetSetting("rail_platform_extend");
  RAIL_DENSIFY = OpexGetSetting("rail_densify");
  ::OpexRailLoopSelect = RAIL_DENSIFY > 0 ? OpexRailDensifyDispatch : OpexRailLoopSelectOriginal;
  ::OpexRailLoopFail = RAIL_DENSIFY > 0 ? OpexRailDensifyLoopFail : OpexRailLoopFailOriginal;
  ::OpexRailLoopBuildSecondTrack = RAIL_DENSIFY > 0 ? OpexRailDensifyBuildSecondTrack : OpexRailLoopBuildOriginal;
  ::OpexRailLoopArmPrecheck = RAIL_DENSIFY > 0 ? OpexRailDensifyDepotPrecheck : OpexRailLoopPrecheckOriginal;
  ::OpexRailFleetBackPlan = RAIL_DENSIFY > 0 ? OpexRailDensifyBackPlan : OpexRailLoopBackPlan;
  ::OpexRailFleetCommitClone = RAIL_DENSIFY > 0 ? OpexRailDensifyCommitClone : OpexRailLoopClone;
  ::OpexRailGrowAdoptBase = RAIL_DENSIFY > 0 ? OpexRailDensifyGrowAdopt : OpexRailGrowDirectAdopt;
  ::OpexIsRailGrowLineReserved = RAIL_DENSIFY > 0 ? OpexRailDensifyGrowReserved : OpexRailLineNotReserved;
  ::OpexSidingFleetReserved = RAIL_DENSIFY > 0 ? OpexRailDensifyReserved : OpexRailLineNotReserved;
  local netProbe = OpexGetSetting("rail_net_probe");
  /* Part des opcodes du script accordee a la sonde pendant un tour, en pour cent. */
  RAIL_NET_PROBE = (netProbe != null && netProbe >= 0 && netProbe <= 100) ? netProbe : 0;
  local densifyOpts = OpexGetSetting("rail_densify_opts");
  RAIL_DENSIFY_OPTS = (densifyOpts != null && densifyOpts >= 1 && densifyOpts <= 7) ? densifyOpts : 0;
  /* Etat initial de l'arbitrage et du captage. Avec les avions, air_rail_arbitrage.nut peut
   * encore activer le paquet apres observation ou rechargement. */
  RAIL_PAX_ARBITRAGE_MASK = MODE_AIR ? 0 : 15;
  RAIL_PAX_CATCHMENT_PCT = MODE_AIR ? 0 : RAIL_PAX_CATCHMENT_NO_AIR_PCT;
  RAIL_PAX_WITH_MAIL = !MODE_AIR;
  RAIL_PAX_JOINED_STOPS_MAX = MODE_AIR ? 0 : RAIL_PAX_JOINED_STOPS_NO_AIR;
  local airPublishSetting = OpexGetSetting("air_fast_publication");
  if (airPublishSetting == 3) airPublishSetting = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024 ? 1 : 0;
  OPEX_AIR_FAST_PUBLISH_MODE = (airPublishSetting != null && airPublishSetting >= 0 && airPublishSetting <= 2) ? airPublishSetting : 0;
  /* Le traceur ferroviaire conserve sa tranche de 300 iterations. */
  local railEngineValue = OpexGetSetting("rail_engine_value");
  RAIL_ENGINE_VALUE = (railEngineValue != null && railEngineValue > 0) ? railEngineValue : 0;

  // Les interrupteurs de mode commandent la construction.
  ROAD_BUILD_ENABLED = MODE_ROAD;

  /* --- 3. Calibrations physiques et options reelles --- */

  RAIL_FAILURE_AUDIT = OpexProbeEnabled(2097152, 32);

  /* --- 4. Canaux de diagnostic dedies et groupes historiques --- */

  // 1. Couts de construction (dedie 512, groupe 64).
  local probeCost = OpexProbeEnabled(512, 64);
  RAIL_COST_PROBE = probeCost;
  AIR_COST_PROBE = probeCost;
  ROAD_COST_PROBE = probeCost;

  // 2. Ordonnanceur (dedie 1024), boucle (2048), spans (4096), groupe 8.
  local probeScheduler = OpexProbeEnabled(1024, 8);
  PROBE_LOOP_OPS = OpexProbeEnabled(2048, 8);
  PROBE_SPAN_TRACE = OpexProbeEnabled(4096, 8);
  PROBE_EVENT_BACKLOG = (OPEX_PROBE_MASK & 8) != 0;
  PROBE_SELECT_REJECT = OpexProbeEnabled(8192, 16);
  if (PROBE_EVENT_BACKLOG) {
    EVENT_BACKLOG_CALLS = 0;
    EVENT_BACKLOG_EVENTS = 0;
    EVENT_BACKLOG_MAX_BURST = 0;
    EVENT_BACKLOG_OPS_TOTAL = 0;
    EVENT_BACKLOG_OPS_MAX = 0;
    EVENT_BACKLOG_MONTH = -1;
  }
  LEDGER_SLACK_ENABLED = probeScheduler;
  LEDGER_MONTHLY_BUSY_ENABLED = probeScheduler;
  LEDGER_STALENESS_ENABLED = probeScheduler;
  LEDGER_OPPORTUNITY_ENABLED = probeScheduler;
  LEDGER_ADMISSION_ENABLED = probeScheduler;
  LEDGER_PASS_CLOCK_ENABLED = probeScheduler;
  LEDGER_RAIL_SLICE_ENABLED = probeScheduler;
  LEDGER_SCHED_IDLE_ENABLED = probeScheduler;

  // 3. Profils routiers (bit 8) : pax, freight, town sinks
  local probeCandRoad = (OPEX_PROBE_MASK & 8) != 0;
  PROFILE_ROAD_CANDIDATES = probeCandRoad;
  PROFILE_ROAD_FREIGHT = probeCandRoad;
  PROFILE_ROAD_FREIGHT_TOWN = probeCandRoad;

  // 4. Candidats rail (dedie 16384, groupe 8).
  local probeCandRail = OpexProbeEnabled(16384, 8);
  PROFILE_RAIL_PORTFOLIO = probeCandRail;
  PROFILE_RAIL_CANDIDATES = probeCandRail;
  PROFILE_RAIL_PAX = probeCandRail;
  PROFILE_RAIL_PAX_CANDIDATE = probeCandRail;
  PROFILE_RAIL_PAX_ECON = probeCandRail;
  PROFILE_RAIL_PAX_SPEED = probeCandRail;
  PROFILE_RAIL_PAX_SPEED_DETAIL = probeCandRail;
  PROFILE_RAIL_PAX_CRUISE = probeCandRail;
  PROFILE_RAIL_FREIGHT = probeCandRail;
  PROFILE_RAIL_FREIGHT_CANDIDATE = probeCandRail;
  PROFILE_RAIL_FREIGHT_ECON = probeCandRail;
  PROFILE_RAIL_FREIGHT_ECON_DETAIL = probeCandRail;
  PROFILE_RAIL_FREIGHT_ECON_SETUP = probeCandRail;
  PROFILE_RAIL_FREIGHT_CONSIST = probeCandRail;
  PROFILE_RAIL_FREIGHT_CRUISE = probeCandRail;
  PROFILE_RAIL_FREIGHT_SPEED_DET = probeCandRail;
  PROFILE_RAIL_FREIGHT_EFF_SPEED = probeCandRail;
  PROFILE_RAIL_FREIGHT_GUARDS = probeCandRail;

  // 5. Catalogue (dedie 32768, groupe 8).
  local probeCat = OpexProbeEnabled(32768, 8);
  PROBE_POOL_INVALIDATION = probeCat;
  PROBE_DECISION_DELTA = probeCat;
  PROBE_AIR_ENGINE_REASON = probeCat;
  PROBE_LAYER_REVISIONS = probeCat;
  if (PROBE_POOL_INVALIDATION) OpexLayerRegenProbeReset();

  // 6. Recherche rail (bit 32) : domination, fallthrough, projects cadence
  local probeRailSearch = (OPEX_PROBE_MASK & 32) != 0;
  PROBE_RAIL_DOMINATION = probeRailSearch;
  PROBE_PROJECTS_FALLTHROUGH = probeRailSearch;
  PROBE_PROJECTS_CADENCE = probeRailSearch;

  // 7. Vehicules perdus (dedie 65536, groupe 128).
  local probeLost = OpexProbeEnabled(65536, 128);
  PROBE_RAIL_LOST_TOPOLOGY = probeLost;
  PROBE_RAIL_LOST_PHYSICAL = probeLost;
  PROBE_RAIL_LOST_CONNECTIVITY = probeLost;
  PROBE_RAIL_LOST_DETAIL = probeLost;
  PROBE_VEHICLE_LOST = probeLost;

  // 8. Portefeuille (dedie 131072, groupe 128).
  local probePort = OpexProbeEnabled(131072, 128);
  LEDGER_SCARCITY_ENABLED = probePort;
  PROBE_CHRONOLOGY_ENABLED = probePort;
  if (PROBE_CHRONOLOGY_ENABLED) {
    OpexResetNonExpansionLedger();
  }
  PROBE_INVEST_LEDGER_ENABLED = probePort;
  if (PROBE_INVEST_LEDGER_ENABLED) OpexInvestLedgerReset();
  PROBE_BOTTLENECK_ENABLED = probePort;
  OPEX_AIR_CAT_FIRST_YEAR_ACTIVE = false;
  /* Fenetre historique de quatre annees depuis OPEX_START_YEAR, conservee par
   * choix de strategie pour la priorite aerienne de debut de partie.
   * La comparaison avec un demarrage sans cette fenetre a conduit a une adoption
   * explicite malgre A non passee, pas une constante physique ni un gain prouve ici. */
  OPEX_AIR_FIRST_LIVE_GROWTH_YRS = 4;
  OPEX_AIR_FIRST_LIVE_STATE = {};
  {
    OPEX_AIR_CATALOG_CACHE.clear();
    OPEX_AIR_ENDPOINT_CACHE = null;
    OpexAirInvalidateEndpointGeo();
    OPEX_AIR_CAT_TOWN_REV.clear();
    OPEX_AIR_CAT_TOWN_POP.clear();
    OPEX_AIR_CAT_TOWN_PROD.clear();
    OPEX_AIR_CAT_TOWN_CURSOR = 0;
    OPEX_AIR_CAT_TOWN_BATCH_DATE = -1;
    OPEX_AIR_CAT_AIRPORT_PRICES.clear();
    OPEX_AIR_CAT_AIRPORT_REV.clear();
    OPEX_AIR_CAT_STATION_REV.clear();
    OPEX_AIR_CAT_STATION_LINES.clear();
    OPEX_AIR_CAT_HUB_LEARN_REV.clear();
    OPEX_AIR_CAT_AIRPORT_LEARN_REV.clear();
    OPEX_AIR_CAT_ARM_LEARN_REV.clear();
    OPEX_AIR_CAT_TOWN_PRIORITY.clear();
  }
  OPEX_AIR_DIRECT_REAL_ACTIVE = false;
  OPEX_AIR_DIRECT_REAL_FACTOR.hubsite = 1.0;
  OPEX_AIR_DIRECT_REAL_FACTOR.hubhub = 1.0;
  OPEX_AIR_PRESSURE_ACCUM = null;
  OPEX_AIR_PRESSURE_PREV = null;
  OPEX_AIR_REGIME_SHADOW_PROBE = OpexProbeEnabled(262144, 16);
  OPEX_AIR_THREAT_PROBE = OpexProbeEnabled(524288, 16);
  OPEX_AIR_THREAT_WATCH.clear();
  OPEX_AIR_THREAT_SEQ = 0;
  OPEX_AIR_ENGINE_CAP_OBSERVED.clear();
  OPEX_AIR_REALIZATION_FACTOR.newpair = 1.0;
  OPEX_AIR_REALIZATION_FACTOR.hubsite = 1.0;
  OPEX_AIR_REALIZATION_FACTOR.hubhub = 1.0;
  OPEX_AIR_THROUGHPUT_LAST_DATE = -1;
  OPEX_AIR_THROUGHPUT_LINE_STATE = {};
  OPEX_AIR_THROUGHPUT_VEH_STATE = {};
  {
    DISCOUNT_BUILD_DATES = [];
    BOTTLENECK_PENDING_FOLLOWUPS = [];
    DISCOUNT_BUILD_PASS_COUNT = 0;
    BOTTLENECK_LAST_AFFORDABLE = null;
    DISCOUNT_LAST_COMPUTED_DATA = null;
    DISCOUNT_CACHED_DATE = -1;
    DISCOUNT_CACHED_VALUE = 0;
    OPEX_AIR_DISCOUNT_CHOICE_CALLS = 0;
    OPEX_AIR_DISCOUNT_DIFFER_ROI = 0;
    OPEX_AIR_DISCOUNT_DIFFER_COUNT = 0;
    if (PROBE_BOTTLENECK_ENABLED) {
      OpexPoolPipelineResetLedger();
      MARGINAL_FLOOR_LEDGER = { discards = 0, discard_profit = 0 };
      OPEX_AIR_INC_REBUILD_COUNTS.full = 0;
      OPEX_AIR_INC_REBUILD_COUNTS.targeted = 0;
      OPEX_AIR_INC_REBUILD_COUNTS.none = 0;
      OPEX_AIR_INC_REBUILD_COUNTS.deferred <- 0;
    }
  }
  {
    OpexChainBypassResetLedger();
  }
  {
    CHAIN_BUILD_PASS_DATES = [];
    OpexChainBuildResetLedger();
  }
  MONTHLY_FUNNEL = probePort;
  TENSION_PROBE = probePort;
  if (TENSION_PROBE) {
    PORTFOLIO_LOG = true;
  }
  PORTFOLIO_REFRESH_PROBE = probePort;
  PROBE_ROAD_ORIGIN_RELAX = probePort;
  if (PROBE_ROAD_ORIGIN_RELAX) {
    LEDGER_ROAD_ORIGIN_RELAX = {
      candidates_seen = 0, rejected_total = 0, both_served = 0, one_served = 0,
      one_served_pax = 0, one_served_freight = 0, duplicate_exact = 0,
      total_candidates_seen = 0, total_rejected_total = 0, total_both_served = 0,
      total_one_served = 0, total_one_served_pax = 0, total_one_served_freight = 0,
      total_duplicate_exact = 0,
    };
  }
  PROBE_ROAD_PAX_TRACE = probePort;
  if (PROBE_ROAD_PAX_TRACE) {
    LEDGER_ROAD_PAX_TRACE = {
      revalidated = 0, origin_blocked = 0,
      total_revalidated = 0, total_origin_blocked = 0,
    };
  }
  PROBE_TOWN_RATING_EXPOSURE = probePort;
  if (PROBE_TOWN_RATING_EXPOSURE) {
    LEDGER_TOWN_RATING_EXPOSURE = {
      checks = 0, none = 0, ok = 0, very_poor = 0, appalling = 0,
      by_mode = {
        road = { checks = 0, refused = 0 },
        rail = { checks = 0, refused = 0 },
        air = { checks = 0, refused = 0 }
      }
    };
  }

  // 9. Evenements (dedie 1048576, groupe 128).
  local probeEvents = OpexProbeEnabled(1048576, 128);
  PROBE_AUTOREPLACE_ENABLED = probeEvents;
  if (PROBE_AUTOREPLACE_ENABLED) {
    AUTOREPLACE_EVENT_LEDGER = {
      events = 0, remap_line_vehicles = 0, remap_line_vehicle = 0, remap_scrap_vehicles = 0,
      untracked = 0, rail = 0, road = 0, air = 0, water = 0, unknown = 0,
      line_rail = 0, line_road = 0, line_air = 0, line_water = 0,
      total_events = 0, total_remap_line_vehicles = 0, total_remap_line_vehicle = 0,
      total_remap_scrap_vehicles = 0, total_untracked = 0,
      total_rail = 0, total_road = 0, total_air = 0, total_water = 0, total_unknown = 0,
    };
  }
  PROBE_EVENT_EXPOSURE = probeEvents;
  if (PROBE_EVENT_EXPOSURE) {
    local eventCounterNames = [
      "vehicle_crashed", "crashed_train", "crashed_other", "vehicle_waiting_in_depot",
      "industry_open", "industry_close", "town_founded", "engine_available", "vehicle_lost",
      "subsidy_offer", "subsidy_offer_expired", "subsidy_awarded", "subsidy_expired",
      "vehicle_autoreplaced", "vehicle_unprofitable", "vehicle_unprofitable_distinct",
      "aircraft_dest_too_far", "station_first_vehicle", "road_reconstruction", "engine_preview",
      "exclusive_transport_rights", "other",
    ];
    local eventCounterTotals = {};
    foreach (field in eventCounterNames) eventCounterTotals.rawset(field, 0);
    EVENT_EXPOSURE_LEDGER = {
      fields = eventCounterNames, totals = eventCounterTotals, unprofitable_vehicles = {},
      vehicle_crashed = 0, crashed_train = 0, crashed_other = 0, vehicle_waiting_in_depot = 0,
      industry_open = 0, industry_close = 0, town_founded = 0, engine_available = 0,
      vehicle_lost = 0, subsidy_offer = 0, subsidy_offer_expired = 0, subsidy_awarded = 0,
      subsidy_expired = 0, vehicle_autoreplaced = 0, vehicle_unprofitable = 0,
      vehicle_unprofitable_distinct = 0, aircraft_dest_too_far = 0, station_first_vehicle = 0,
      road_reconstruction = 0, engine_preview = 0, exclusive_transport_rights = 0, other = 0,
    };
  }
  PROBE_VEHICLE_CRASH_LOG = probeEvents;
  PROBE_UNPROFITABLE_LOG = probeEvents;
  PROBE_STATION_FIRST_VEH_LOG = probeEvents;
  PROBE_TASK_DISPATCH_TRACE = probeEvents;
  if (PROBE_TASK_DISPATCH_TRACE) TASK_TRACE_LOOP_TICK_COUNT = 0;
  AIR_FLEET_PROBE = probeEvents;
  AIR_CATCHMENT_PROBE = probeEvents;
  EQUIPMENT_ROI_PROBE = probeEvents;
  PROBE_VEHICLE_ORDERS = probeEvents;
  PROBE_AIR_SLOT_INTERCEPT = probePort;

  /* --- 5. Pistes formellement abandonnees / constantes neutres verrouillees --- */
  /* Le plancher global reste nul, y compris pour la strategie aerienne defensive. */
  PORTFOLIO_FLOOR_PCT = 0;
  WATER_EXPOSURE_PROBE = OpexProbeEnabled(4194304, 64);
  WATER_EXPOSURE_SLACK_HOOK = WATER_EXPOSURE_PROBE;
  /* La file reactive s'appuie sur le double registre. */
  RAIL_LOST_SIGNAL_REPAIR = false;
  RAIL_LOST_JUNCTION_REPAIR = false;
  if ((OPMAGIC_FIX & 1048576) != 0 && OpexAirRankedClipDistance != OpexAirRankedClipDistanceEdges) {
    ::OpexAirRankedClipDistanceBeforeEdges <- OpexAirRankedClipDistance;
    ::OpexAirRankedClipDistance = OpexAirRankedClipDistanceEdges;
  }
  local railConsist = OpexGetSetting("rail_consist_pct");
  RAIL_CONSIST_PCT = (railConsist != null && railConsist > 100 && railConsist <= 400) ? railConsist : 100;
  REUSE_HUB_LAST_MONTH = -1;
  local candidateSliceSetting = OpexGetSetting("candidate_slices");
  CANDIDATE_SLICES_MODE = (candidateSliceSetting == 3) ? (bigMap ? 2 : 0) : candidateSliceSetting;
  CANDIDATE_SLICE_TASK = null;
  CARGO_ORDER_YEAR = -1;
  CARGO_ORDER_MONTH = -1;
  CARGO_ORDER_CACHE = null;
  OPEX_AIR_SITE_VALIDITY_STATE = null;
  AIR_MAX_DISTANCE = 0;
  TRANSIT_COST_PERMILLE = 0;
  INFRA_AMORT_PCT = 0;
  PORTFOLIO_MAX_BATCH = 1;
  AIR_FLEET_BUFFER = 0;
  RAIL_BUILD_OPTIONS_MASK = OpexGetSetting("rail_build_options");
  /* 112 = bits 16, 32 et 64, le defaut depuis le 23/12. */
  if (RAIL_BUILD_OPTIONS_MASK < 0 || RAIL_BUILD_OPTIONS_MASK > 255) RAIL_BUILD_OPTIONS_MASK = 112;
  if ((OPMAGIC_FIX & 268435456) != 0)
    ::OpexRailPassengerSitePlansDirect = (RAIL_BUILD_OPTIONS_MASK & 16) != 0 ? OpexRailPassengerSitePlansDirectOffsets
        : (RAIL_BUILD_OPTIONS_MASK & 1) != 0 ? OpexStationPlansReuse : OpexRailPassengerSitePlansDirectRing;
  RAIL_BAND_GATE_MASK = OpexGetSetting("rail_band_opening");
  /* 15 = bits 1, 2, 4 et 8. */
  if (RAIL_BAND_GATE_MASK < 0 || RAIL_BAND_GATE_MASK > 15) RAIL_BAND_GATE_MASK = 0;
  RAIL_SEARCH_POOL_HOLD = OpexGetSetting("rail_search_pool_hold");
  /* 3 = bits 1 et 2. */
  if (RAIL_SEARCH_POOL_HOLD < 0 || RAIL_SEARCH_POOL_HOLD > 3) RAIL_SEARCH_POOL_HOLD = 0;
  ASYNC_INITIAL_RAIL_JOB = false;
  RAIL_BAND_TRACE_SIGN_COUNT = 0;
  RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE = { E4 = 0, E5 = 0, E6 = 0 };
  RAIL_BAND_TRACE_SELECTED = {};
  /* Les bandes de rail ne forcent pas les sites aeriens a la demande sur 256x256. Le classement AIR popA*popB
   * est independant, et sa qualification historique concerne 1024x1024.
   * Respecter le reglage de calcul des sites a la demande et le mode automatique de la carte. */
  /* La partie doit autoriser les avions. */
  // OpexLoadBusDistrictSettings lit deja ASYNC_ABANDON_SKIP_BUMP avant Start.
  /* Pour air_review_fix, conserver les valeurs de 0 a 255. En dehors de ces bornes ou si absent, retenir 141. */
  local airReviewFix = OpexGetSetting("air_review_fix");
  AIR_REVIEW_FIX = (airReviewFix >= 0 && airReviewFix <= 255) ? airReviewFix : 141;
  /* Bits 32 et 64 : avions postaux et saturation des pistes sans condition d'emprunt. Le module
   * remplace les deux fonctions par leurs copies sans emprunt ; un second chargement les relie a
   * nouveau aux memes copies. Eteints, ni module ni substitution. */
  const AIR_MAIL_NO_LOAN_BIT = 32;
  const AIR_RUNWAY_NO_LOAN_BIT = 64;
  // Bit 128 : seul VS_STOPPED est visible, VS_BROKEN peut masquer un arret.
  const AIR_RENEW_STOPPED_BIT = 128;
  const AIR_REVIEW_MODULE_BITS = 224; // 32 | 64 | 128
  if ((AIR_REVIEW_FIX & AIR_REVIEW_MODULE_BITS) != 0) {
    if ((AIR_REVIEW_FIX & (AIR_MAIL_NO_LOAN_BIT | AIR_RUNWAY_NO_LOAN_BIT)) != 0) require("air_loan_free.nut");
    if (AIR_REVIEW_FIX & AIR_RENEW_STOPPED_BIT) require("air_renew_stopped.nut");
  }
  if ((AIR_REVIEW_FIX & 8) && OpexAirRecordCrash != OpexAirRecordCrashChecked) {
    ::OpexAirRecordCrashBeforeChecked <- OpexAirRecordCrash;
    ::OpexAirCrashQuoteBeforeChecked <- OpexAirCrashQuote;
    ::OpexAirRecordCrash = OpexAirRecordCrashChecked;
    ::OpexAirCrashQuote = OpexAirCrashQuoteChecked;
  }
  /* Revue 07/12, lot D : 0..3 (bornes d'info.nut) ; absent ou hors bornes : defaut 3 depuis le 18/12. */
  local distanceAndRoadMask = OpexGetSetting("distance_and_road_costs");
  ECON_DISTANCE_AND_ROAD_MASK = (distanceAndRoadMask >= 0 && distanceAndRoadMask <= 3) ? distanceAndRoadMask : 3;
  local speedUnitsFix = OpexGetSetting("speed_units_fix");
  SPEED_UNITS_FIX = (speedUnitsFix >= 0 && speedUnitsFix <= 15) ? speedUnitsFix : 15;
  local magicFix = OpexGetSetting("magic_fix");
  /* 0..63 (bornes d'info.nut) ; absent ou hors bornes : defaut 47 (bits 1, 2, 4, 8, 32) depuis le 11/12. */
  MAGIC_FIX = (magicFix >= 0 && magicFix <= 63) ? magicFix : 47;
  /* Bit 16 : a priori neutres avant toute estimation. */
  if ((MAGIC_FIX & 16) != 0) OpexEstimNeutralPriors();
  /* map.cpp:169 : sur des tuiles entieres, Manhattan < 1 signifie meme tuile.
   * Les index utilisent ce meme seuil moins un comme rayon. */
  ORIGIN_SEPARATION = (MAGIC_FIX & 4) != 0 ? 1 : LEGACY_ORIGIN_SEPARATION;
  local railDepotPlace = OpexGetSetting("rail_depot_place");
  RAIL_DEPOT_PLACE = (railDepotPlace >= 0 && railDepotPlace <= 15) ? railDepotPlace : 3;
  if (ASYNC_KEEP_NON_AIR_ON_INVAL || DECISION_LOG) OpexAsyncInstallAnnualGuard(this);

  /* Apres les reglages communs, appliquer le choix air-rail avant de liberer la reserve. */
  if (MODE_AIR && MODE_RAIL) {
    OPEX_AIR_RAIL_ARBITRAGE_MANUAL = OPEX_AIR_RAIL_ARBITRAGE_MANUAL || OpexRailPaxMailEnabled();
    if (OPEX_AIR_RAIL_ARBITRAGE_MANUAL && OPEX_AIR_RAIL_ARBITRAGE_CHOICE == 1) OPEX_AIR_RAIL_ARBITRAGE_CHOICE = 0;
    if (OPEX_AIR_RAIL_ARBITRAGE_CHOICE == -1) ::OpexModePrioSet = OpexModePrioSetArbitrated.bindenv(this);
    OpexArbitrageApplyChoice();
  }
  ::RAIL_FILL_RESERVE = 0;
}

/* Read once before class instantiation: Squirrel forbids replacing class methods later. */
const SAVE_REVIEW_PROFIT_BIT = 32;
function OpexLoadBusDistrictSettings()
{
  /* Appele au chargement, avant Start : MODE_* n'est pas encore pose. */
  FAIR_PLAY_COURTESY = OpexGetSetting("fair_play_courtesy") == 1;
  local roadOnly = OpexGetSetting("mode_road") != 0
      && OpexGetSetting("mode_air") == 0
      && OpexGetSetting("mode_rail") == 0
      && OpexGetSetting("mode_water") == 0;
  ROAD_ONLY = roadOnly;
  ROAD_BUS_EXTRA_STOPS_MAX = OpexGetSetting("road_extra_stops");
  if (ROAD_BUS_EXTRA_STOPS_MAX < 0) ROAD_BUS_EXTRA_STOPS_MAX = 0;
  if (ROAD_BUS_EXTRA_STOPS_MAX > 3) ROAD_BUS_EXTRA_STOPS_MAX = 3;
  if (!roadOnly) ROAD_BUS_EXTRA_STOPS_MAX = 0;
  ROAD_BUS_NATIVE_SITES = OpexGetSetting("road_native_bus_sites") == 1;
  if (!roadOnly) ROAD_BUS_NATIVE_SITES = false;
  ROAD_MAIL_ON_PAX_ENABLED = OpexGetSetting("road_mail_on_bus_routes") == 1;
  if (!roadOnly) ROAD_MAIL_ON_PAX_ENABLED = false;
  ASYNC_ABANDON_SKIP_BUMP = OpexGetSetting("async_abandon_ack") == 1;
  { // Definitions also needed for saved markers after ON -> OFF.
    require("bus_districts.nut");
    require("bus_districts_overrides.nut");
    require("road_note_fix.nut");
  }
  require("city_feeder_centre.nut");
  // Apres la surcharge bus de _reconcileAfterLoad, avant le verrouillage de la classe.
  local saveReviewFix = OpexGetSetting("save_review_fix");
  // Le jeu borne la valeur a 0..127. Le bit 16 est reserve et reste sans consommateur.
  if (saveReviewFix < 0 || saveReviewFix > 127) saveReviewFix = 103;
  SAVE_REVIEW_FIX = saveReviewFix;
  if (saveReviewFix) OpexInstallSaveReview();
  // No setting: a saved game keeps its own values and must be repaired too.
  require("vehicle_identity.nut");
  // Install after centre and before the class is locked. No per-pass gate.
  FEEDER_SLICE = OpexGetSetting("feeder_slice") == 1;
  if (FEEDER_SLICE) require("feeder_slice.nut");
  const AIR_RENEW_ENABLE = 1;
  const AIR_RENEW_BATCH_BITS = 6; // achat groupe ou rafale
  const AIR_RENEW_BURST_BIT = 4;
  const AIR_RENEW_FORECAST_BIT = 8;
  const AIR_RENEW_LOAD_BIT = 16;
  const AIR_RENEW_PAYBACK_BIT = 32; // un echange se rembourse avant le renouvellement de toute facon
  const AIR_RENEW_RESERVE_ONCE_BIT = 64; // une lecture de la flotte par visite pour la reserve
  const AIR_RENEW_CAPACITY_BIT = 128;
  const AIR_RENEW_DECLINE_BIT = 256;
  const AIR_RENEW_BATCH_EXTENSIONS = 192; // 64 | 128
  const AIR_RENEW_WORN_BIT = 512;
  const AIR_RENEW_PURSE_LASTS_BIT = 1024; // la bourse dure jusqu'au releve suivant
  const AIR_RENEW_MODEL_BIT = 2048;
  const AIR_RENEW_MASK = 8191;
  local renewBits = OpexGetSetting("air_renew_idle");
  AIR_RENEW_IDLE = renewBits >= AIR_RENEW_ENABLE && renewBits <= AIR_RENEW_MASK && (renewBits & AIR_RENEW_ENABLE) != 0;
  AIR_RENEW_FORECAST = AIR_RENEW_IDLE && (renewBits & AIR_RENEW_FORECAST_BIT) != 0;
  AIR_RENEW_BURST = (renewBits & AIR_RENEW_BURST_BIT) != 0;
  const AIR_UPGRADE_JOIN = 2;
  const AIR_UPGRADE_FOLLOW = 4;
  const AIR_UPGRADE_EARLY = 8;
  // Bits 16 et 32 : air_upgrade_inplace.nut, lus par OpexLoadAirUpgradeInPlace.
  const AIR_UPGRADE_MASK = 63;
  local upgradeBits = OpexGetSetting("air_airport_upgrade");
  AIR_AIRPORT_UPGRADE = upgradeBits > 0 && upgradeBits <= AIR_UPGRADE_MASK && (upgradeBits & 1) != 0;
  AIR_GROW_IDLE = OpexGetSetting("air_grow_idle") == 1;
  // Caisse commune : chargee une seule fois, sinon son crochet s'appelle lui-meme.
  if ((AIR_RENEW_IDLE || AIR_AIRPORT_UPGRADE || AIR_GROW_IDLE) && !("_idleBaseOutcome" in OpexAI)) require("idle_cash.nut");
  if (OpexGetSetting("idle_awaited_lean") == 1 && ("OpexIdleAwaited" in this)) require("idle_awaited_lean.nut");
  if (AIR_RENEW_IDLE) {
    if ((renewBits & AIR_RENEW_PURSE_LASTS_BIT) && !("OpexIdleMonthDated" in this)) require("idle_cash_hold.nut");
    require("air_renew.nut");
    if (renewBits & AIR_RENEW_PAYBACK_BIT) require("air_renew_payback.nut");
    if (renewBits & AIR_RENEW_LOAD_BIT) ::OpexRenewDemand = OpexRenewObservedQuote;
    if (renewBits & AIR_RENEW_BATCH_BITS) {
      require("air_renew_batch.nut");
      if (renewBits & AIR_RENEW_BATCH_EXTENSIONS) {
        if (renewBits & AIR_RENEW_CAPACITY_BIT) {
          require("air_renew_capacity.nut");
          if ((renewBits & AIR_RENEW_RESERVE_ONCE_BIT) && !("OpexRenewReserveEach" in this)) require("air_renew_reserve_once.nut");
        } else if (!("OpexRenewReserveEach" in this)) {
          // Seul le bit 64 reste possible. Ne pas le tester deux fois au chargement.
          require("air_renew_reserve_once.nut");
        }
      }
    }
  }
  if (AIR_GROW_IDLE && !("_dispatchAirFleetRenewBeforeIdleGrow" in OpexAI)) require("air_grow_idle.nut");
  if (("AIGroupList" in this) && !("_renewBaseCompleted" in OpexAI)) {
    OpexAI._renewRetry <- null;
    OpexAI._renewRetryBase <- null;
    OpexAI._renewOffResume <- OpexRenewOffResume;
  }
  // Apres OpexInstallSaveReview : la reprise d'un echange passe avant toute autre reconciliation.
  if (AIR_AIRPORT_UPGRADE && !("_airUpgradeBasePass" in OpexAI)) {
    OpexLoadAirportUpgrade();
    AIR_UPGRADE.early = (upgradeBits & AIR_UPGRADE_EARLY) != 0;
    if (upgradeBits & AIR_UPGRADE_JOIN) ::OpexAirUpgradeApart = OpexAirUpgradeExplicitJoin;
    // Pose au demarrage, selon le niveau que OpexLoadSettings lit (OpexAirUpgradeDifficultyHooks).
    AIR_UPGRADE.follow = (upgradeBits & AIR_UPGRADE_FOLLOW) != 0;
  }
  if (!AIR_AIRPORT_UPGRADE && ("OpexLoadAirportOff" in this) && !("_loadBeforeAirportOff" in OpexAI)) {
    OpexAI._loadBeforeAirportOff <- OpexAI.Load;
    OpexAI._airportPendingSave <- null;
    OpexAI._airportPendingSwap <- null;
    OpexAI._airportOriginalPass <- null;
    OpexAI.Load <- OpexLoadAirportOff;
  }
  local mask = OpexGetSetting("probes");
  if (mask < 0) mask = 0;
  if (mask == 33620226) OpexInstallHangarDemand(); // 33554432 | 65536 | 256 | 2
  if (mask & 2057) { // 2048 | 8 | 1
    require("loop_counters.nut"); // Explicit modifier below preserves "all" (bit 1).
    local compactLoop = 33554432 | 2048 | 2;
    if ((mask & (compactLoop | 1)) == compactLoop) require("loop_wait.nut");
  }
  // Journal de sortie des avions : meme masque que DECISION_LOG (OpexLoadSettings), bit 1 compris.
  const AIR_INTRO_DECISION_BITS = 509;
  if (mask & AIR_INTRO_DECISION_BITS) {
    ::OpexCityFeederCentreRun = OpexCityFeederCentreRunLogged;
    require("air_intro_log.nut");
  }
  // Filet de la societe : en dernier, sa copie des evenements suit celle du journal.
  const SAVE_REVIEW_TROUBLE_BIT = 64;
  if (SAVE_REVIEW_FIX & SAVE_REVIEW_TROUBLE_BIT) require("company_trouble.nut");
  if ((renewBits & AIR_RENEW_MODEL_BIT) && AIR_RENEW_IDLE && (renewBits & AIR_RENEW_BATCH_BITS) && !("_modelDirtyBase" in OpexAI)) require("air_renew_model.nut");
  const AIR_RENEW_MAIL_BIT = 4096;
  const AIR_RENEW_LATE_BITS = 4864; // 256 | 512 | 4096, after the model hook
  if (renewBits & AIR_RENEW_LATE_BITS) {
    if ((renewBits & AIR_RENEW_DECLINE_BIT) && ("_renewVisit" in OpexAI) && !("_declineVisitBase" in OpexAI)) require("air_renew_decline.nut");
    if ((renewBits & AIR_RENEW_MAIL_BIT) && ("_renewVisit" in OpexAI) && !("OpexRenewMailVisit" in this)) {
      require("air_renew_mail.nut");
      require("air_renew_mail_identity.nut");
    }
    // Last: the mail module replaces the whole visit.
    if ((renewBits & AIR_RENEW_WORN_BIT) && ("_renewVisit" in OpexAI) && !("_wornVisitBase" in OpexAI)) require("air_renew_worn.nut");
  }
  // Keep the same identity chain on new and restored games, including
  // group renewals. The scan runs only in Start, outside the Load budget.
  if ("OpexIdentityRepair" in this && "OpexRepairSavedFleet" in this && !("OpexRepairBeforeRecovery" in this)) {
    ::OpexRepairBeforeRecovery <- OpexIdentityRepair;
    ::OpexIdentityRepair = OpexRepairSavedFleet;
  }
}

// A 0, seule une sauvegarde interrompue declenche la reprise. Ne toucher
// ni au Save ordinaire, ni au planificateur. Une VM par chargement.

function OpexLoadAirportOff(version, data)
{
  this._loadBeforeAirportOff(version, data);
  if (typeof data != "table" || (!("airAirportUpgrade" in data) && !("airAirportClosed" in data))) return;
  this._airportPendingSwap = {};
  foreach (key in ["airAirportUpgrade", "airAirportClosed"]) {
    if (key in data) this._airportPendingSwap.rawset(key, data[key]);
  }
  this._airportPendingSave = this.Save;
  this.Save = OpexAirportPendingSave;
}

function OpexAirportPendingSave()
{
  local data = this._airportPendingSave();
  if (this._airportPendingSwap != null) {
    foreach (key, value in this._airportPendingSwap) data.rawset(key, value);
  }
  else {
    if (AIR_UPGRADE.ticket != null) data.airAirportUpgrade <- clone AIR_UPGRADE.ticket;
    if (AIR_UPGRADE.closed >= 0) data.airAirportClosed <- AIR_UPGRADE.closed;
  }
  return data;
}

function OpexLoadAirportUpgrade()
{
  require("air_airport_upgrade.nut");
}

function OpexInstallSaveReview()
{
  if ((SAVE_REVIEW_FIX & (1 | 4)) != 0 && !("_reconcileAfterLoadBeforeReviewed" in OpexAI)) {
    OpexAI._reconcileAfterLoadBeforeReviewed <- OpexAI._reconcileAfterLoad;
    OpexAI._reconcileAfterLoad <- OpexReconcileAfterLoadReviewed;
  }
  if ((SAVE_REVIEW_FIX & 2) != 0 && !("_onVehicleCrashedBeforeReviewed" in OpexAI)) {
    OpexAI._onVehicleCrashedBeforeReviewed <- OpexAI._onVehicleCrashed;
    OpexAI._onVehicleCrashed <- OpexOnVehicleCrashedReviewed;
  }
  if ((SAVE_REVIEW_FIX & 4) != 0 && !("_opcodeTriggerScrapBeforeReviewed" in OpexAI)) {
    OpexAI._opcodeTriggerScrapBeforeReviewed <- OpexAI._opcodeTriggerScrap;
    OpexAI._opcodeTriggerScrap <- OpexOpcodeTriggerScrapReviewed;
  }
}

OPEX_AIR_RAIL_ARBITRAGE_MANUAL <- false; // air_rail_arbitrage.nut tient compte des reglages deja actifs sans avions.
LOAN_GATE_OFF = OpexGetSetting("loan_gate_off") == 1;
INVEST_ARBITRAGE = OpexGetSetting("invest_arbitrage") == 1;

/* Apres les definitions et avant le constructeur. A zero, aucune substitution :
 * les fonctions de mode_prio.nut restent celles du defaut. */
function OpexLoadModePrioAbsorb()
{
  MODE_PRIO_ABSORB = OpexGetSetting("mode_prio_absorb") == 1 ? 1 : 0;
  if (!MODE_PRIO_ABSORB) return;
  require("mode_prio_absorb.nut");
  ::OpexModePrioHoldsAirBeforeAbsorbed <- OpexModePrioHoldsAir;
  ::OpexModePrioWithoutAirBeforeAbsorbed <- OpexModePrioWithoutAir;
  ::OpexAbsorbReturn <- OpexModePrioReturn;
  ::OpexModePrioHoldsAir = OpexModePrioHoldsAirAbsorbed;
  ::OpexModePrioWithoutAir = OpexModePrioWithoutAirAbsorbed;
}

// The proximity check already has its own grid without the hub. Only the distance-first
// variant skips distant station reads, so leave the original path alone.
function OpexLoadRefillLean()
{
  if (OpexGetSetting("refill_lean") != 1) return;
  if ((OPMAGIC_FIX & 8388608) && ("_tooCloseBeforeHub" in OpexAI)
      && ("OpexRailCloseByDistance" in this) && OpexAI._tooCloseBeforeHub == OpexRailCloseByDistance)
    require("refill_lean.nut");
}

/* Lu une seule fois avant le constructeur, y compris au rechargement. */
function OpexLoadRailProximityLean()
{
  if (OpexGetSetting("rail_proximity_lean") == 1) require("rail_proximity_lean.nut");
}

function OpexLoadRailPaxHub()
{
  local mask = OpexGetSetting("rail_pax_hub");
  RAIL_PAX_HUB = (mask != null && mask >= 0 && mask <= 3) ? mask : 0;
  if (!RAIL_PAX_HUB) return;
  if (RAIL_PAX_HUB & 2) {
    /* Sur un axe, deux intervalles inclusifs de rayon r ont encore une
     * case commune a distance 2r. Premier ecart disjoint : 2r + 1.
     * Les tests gardent leur distance de Manhattan entre tuiles reperes,
     * approximation pour des quais etendus ou decales sur les deux axes. */
    local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
    if (radius >= 0) MIN_SEPARATION = 2 * radius + 1;
  }
  if (RAIL_PAX_HUB & 1) require("rail_pax_hub.nut");
}

/* Apres les chargeurs du hub, de la note de gare et de l'estimateur air,
 * avant le constructeur (ordre detaille dans rail_estim_vivier.nut).
 * A zero, ni module ni substitution. Le bit 2 reprend l'ouverture de
 * rail_pax_hub si elle n'est pas deja reglee. */
function OpexLoadRailEstimVivier()
{
  local mask = OpexGetSetting("rail_estim_vivier");
  // Lecture unique avant Start. La globale est deja a zero.
  if (!mask || mask == 16 || mask == 64 || mask == 80) return;
  RAIL_ESTIM_VIVIER = (mask >= 1 && mask <= 255) ? mask : 123;
  if (RAIL_ESTIM_VIVIER & 2) {
    if (!(RAIL_PAX_HUB & 2)) {
      // Meme derivation que le bit 2 de rail_pax_hub : premier ecart disjoint.
      local radius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
      if (radius >= 0) MIN_SEPARATION = 2 * radius + 1;
    }
    if (!(RAIL_PAX_HUB & 1)) require("rail_pax_hub.nut");
    RAIL_PAX_HUB = 3;
  }
  require("rail_estim_vivier.nut");
  OpexRailPoolEstimateInstall(RAIL_ESTIM_VIVIER);
  if (RAIL_ESTIM_VIVIER & 128) require("rail_laid_floor.nut");
  RAIL_SIBLING_ONCE = OpexGetSetting("rail_sibling_once") == 1;
  if (RAIL_SIBLING_ONCE && (RAIL_ESTIM_VIVIER & 32)) require("rail_sibling_once.nut");
}

/* Lot O : apres AIR, bus, sauvegarde et emprunt, avant de creer l'instance. */
function OpexLoadReviewOpcode()
{
  // Apres loan_gate_off et avant invest_arbitrage, qui enveloppe le renouvellement.
  if (SAVE_REVIEW_FIX & SAVE_REVIEW_PROFIT_BIT) require("replaced_profit.nut");
  OpexLoadAirUpgradeInPlace(); // apres replaced_profit.nut, qui remplace l'achat de l'echange
  local mask = OpexGetSetting("opmagic_fix");
  // #117/118 (18/12) : bits 15 a 26. #151/152 (19/12) : bit 28 (parcours en anneau des gares).
  OPMAGIC_FIX = (mask != null && mask >= 0 && mask <= 536870911) ? mask : 402620416;
  // Les dix optimisations du 15/12 restent permanentes, meme avec un masque nul.
  if (OpexGetSetting("statue_lean") == 1) require("statue_lean.nut");
  if (OpexGetSetting("statue_fleet") == 1) require("statue_fleet.nut");
  if (OpexGetSetting("statue_service") == 1) require("statue_service.nut");
  if (OpexGetSetting("events_index") == 1) require("events_index.nut");
  OpexInstallDepotIndex();
  // Installer la vue partielle avant la capture par origin_lean.
  if (OpexGetSetting("rail_goods_partial") == 1) require("rail_goods_partial.nut");
  require("review_opcode_generated.nut");
  OpexCatalog._uncachedRail <- OpexCatalog._refreshRail;
  OpexCatalog._refreshRail <- OpexRefreshRailIndexed;
  if (OPMAGIC_FIX & 16777216) OpexCatalog._refreshIndustries <- OpexRefreshIndustriesBuckets;
  if (OpexGetSetting("origin_lean") == 1) require("origin_lean.nut");
  if (OpexGetSetting("origin_index_lean") == 1 && ("OpexOriginBeforePair" in this)) require("origin_index_lean.nut");
  if (OPMAGIC_FIX & 4194304) OpexInstallOriginIndex();
  if (OPMAGIC_FIX & 67108864) {
    ::OpexPublishCandidatesByScan <- OpexPublishCandidates;
    ::OpexPublishCandidates = OpexPublishCandidatesIndexed;
  }
  if (OPMAGIC_FIX & (8388608 | 33554432)) require("rail_task_shortcuts_generated.nut");
  if (OPMAGIC_FIX & 8388608) OpexAI._refillRailFromAirHubs <- OpexRefillRailFromAirHubsNearby;
  if (OPMAGIC_FIX & 33554432) {
    OpexAI._expandRailLines <- OpexExpandRailLinesEligible;
    ::OpexRailLineHealthStep = OpexRailLineHealthStepPending;
  }
  if (OPMAGIC_FIX & 2097152) ::OpexMailReserveByScan = OpexMailReserveByScanBinary;
  if (OPMAGIC_FIX & 524288) OpexInstallAirOrigins();
  if (OPMAGIC_FIX & 262144) {
    require("air_demand_sample_generated.nut");
    ::OpexAirThroughputStep = OpexAirThroughputStepDemand;
    if (OpexGetSetting("sample_lean") == 1) require("sample_lean.nut");
  }
  if ((OPMAGIC_FIX & 131072) && ROAD_BUS_NATIVE_SITES) {
    ::OpexRoadSoloPaxCandidatesBeforeIndexed <- OpexRoadSoloPaxCandidates;
    ::OpexRoadSoloPaxCandidates = OpexRoadSoloPaxCandidatesIndexed;
  }
  if (OPMAGIC_FIX & 65536) ::OpexAirportFeederRoadReachable = OpexAirportFeederRoadReachableIndexed;
  if (OPMAGIC_FIX & 32768) {
    ::OpexWaterFindConnection = OpexWaterFindConnectionIndexed;
    ::OpexAsyncWaterFindConnection = OpexAsyncWaterFindConnectionIndexed;
  }
  if (OPMAGIC_FIX & 16384) ::OpexRoadBfsPath = OpexRoadBfsPathBounded;
  // Bits 27 et 28 hors du defaut : un seul test, comme avant l'ajout du parcours en anneau.
  const OPMAGIC_ROAD_OR_RING = 402653184; // (1 << 27) | (1 << 28)
  if (OPMAGIC_FIX & OPMAGIC_ROAD_OR_RING) {
    if (OPMAGIC_FIX & 134217728) {
      ::OpexRoadBfsPathBeforeByArea <- OpexRoadBfsPath;
      ::OpexRoadBfsPath = OpexRoadBfsPathByArea;
    }
    if (OPMAGIC_FIX & 268435456) {
      require("rail_station_search_generated.nut");
      // Garder l'enveloppe voyageurs deja installee et ne remplacer que son parcours.
      ::OpexRailPassengerSitePlansDirect = OpexRailPassengerSitePlansDirectRing;
    }
  }
}

/* Bit 16 d'air_airport_upgrade : l'echange au plafond d'avions (air_upgrade_inplace.nut) ; bit 32 avec lui :
 * la flotte laissee au renouvellement. Appele par OpexLoadReviewOpcode au niveau du fichier, jamais sous
 * Start ; apres replaced_profit.nut, qui remplace l'achat de l'echange, et seulement sur le renouvellement
 * groupe, dont il prend les groupes. */
function OpexLoadAirUpgradeInPlace()
{
  const AIR_UPGRADE_INPLACE_BIT = 16;
  const AIR_UPGRADE_LEAVE_BIT = 32;
  if (!AIR_AIRPORT_UPGRADE || !("OpexRenewGroup" in this)) return;
  local bits = OpexGetSetting("air_airport_upgrade");
  if ((bits & AIR_UPGRADE_INPLACE_BIT) == 0) return;
  require("air_upgrade_inplace.nut");
  ::AIR_UPGRADE_LEAVE <- (bits & AIR_UPGRADE_LEAVE_BIT) != 0;
}

/* Apres rail_pax_marginal_first : les enveloppes reprennent les fonctions
 * deja liees. Bits 1 et 2 de l'ancien rail_service_rating, figes le 20/12 (lot 15). */
function OpexLoadRailServiceRating()
{
  require("rail_service_rating.nut");
}

function OpexLoadRailSidingFull()
{
  if (OpexGetSetting("rail_siding_ranks") == 1) require("rail_siding_ranks.nut");
  require("rail_siding_full.nut");
}

// Avant que le module voyageurs memorise le selecteur de fret.
function OpexLoadRailGrowYield()
{
  RAIL_GROW_YIELD = OpexGetSetting("rail_grow_yield") == 1;
  if (RAIL_GROW_YIELD) require("rail_grow_yield_generated.nut");
}

/* FOULES-EN-GARE, apres le chargeur des evitements : la revue des voitures lit leur
 * longueur libre. A 0, ni module ni substitution. */
function OpexLoadRailPaxCrowd()
{
  RAIL_PAX_CROWD = OpexGetSetting("rail_pax_crowd") == 1 ? 1 : 0;
  if (!RAIL_PAX_CROWD) return;
  require("rail_pax_crowd.nut");
  OpexCrowdInstall();
}

/* Reglage remis a zero entre Save et Load : la visite qu'une passe d'extension avait ecartee
 * reprend la transaction, ou sa rame ses ordres. Sinon la rame s'arreterait au depot pour toujours. */
function OpexReloadRailPaxCrowd(owner)
{
  if (RAIL_PAX_CROWD || owner._trainGrowthState.crowdParked == null) return;
  require("rail_pax_crowd.nut");
  OpexCrowdReturn(owner);
}

/* Detour du fret et traceur de rame independants. A 0, aucun module ni substitution. */
function OpexLoadRailTraceStructure()
{
  RAIL_GOODS_BYPASS = OpexGetSetting("rail_goods_bypass") == 1;
  if (RAIL_GOODS_BYPASS) require("rail_goods_bypass.nut");
  RAIL_TRACE_STRUCTURE = OpexGetSetting("rail_trace_structure") == 1 ? 1 : 0;
  if (!RAIL_TRACE_STRUCTURE) return;
  require("rail_trace_structure.nut");
  OpexTraceStructureInstall();
}
/* Avant Start : charger la classe tarifee pour les recherches hors voie 2. */
function OpexLoadRailTracePrice()
{
  require("rail_path/price.nut");
  OpexRailTracePriceInstall();
}

/* Charge uniquement quand air_estim_ligne != 0. A zero : ni module ni substitution. */
function OpexLoadAirEstimLigne()
{
  local mask = OpexGetSetting("air_estim_ligne");
  if (!mask) return;
  AIR_ESTIM_LIGNE = (mask >= 1 && mask <= 7) ? mask : 7;
  require("air_estim_ligne.nut");
  OpexAirLineEstimateInstall(AIR_ESTIM_LIGNE);
}

/* Apres les deux estimateurs, pour normaliser l'annee avant tout cumul.
 * La physique de la note de gare est toujours chargee avant (reglage retire le 20/12). */
function OpexLoadEstimAge()
{
  local mask = OpexGetSetting("estim_age");
  ESTIM_AGE = (mask && mask >= 1 && mask <= 3) ? mask : 0;
  if (ESTIM_AGE == 0) return;
  require("estim_age.nut");
  OpexAgeInstall(mask);
}

function OpexLoadEstimJeu()
{
  local mask = OpexGetSetting("estim_jeu");
  if (!mask) return;
  // 1024 et 2048 restent reserves aux essais de trajet et de partage.
  if (mask < 1 || (mask & ~(1023 | 4096 | 8192 | 16384 | 32768)) != 0) mask = 4699;
  // Comme les tranches de candidats : des 1024x1024 tuiles. 32768 garde la calibration en dessous, pour les essais.
  if ((mask & 32768) == 0 && AIMap.GetMapSizeX() * AIMap.GetMapSizeY() < 1024 * 1024) return;
  mask = mask & ~32768;
  if (!mask) return;
  ESTIM_JEU = mask;
  LINE_REVENUE_PURPOSE = " estim_jeu=" + ESTIM_JEU + " purpose=";
  // First: the rail bits wrap the function replaced here.
  if (ESTIM_JEU & 256) require("estim_jeu_un_train_generated.nut");
  // The game slows only the vehicles that stand on a slope, not an assumed eighth of the trip.
  if (ESTIM_JEU & 512) RAIL_GRADE_FRACTION = 0.0;
  if ((ESTIM_JEU & 31) != 0) require("estim_jeu_rail.nut");
  if ((ESTIM_JEU & 224) != 0) require("estim_jeu_air_route.nut");
}

/* Balayage aerien complet. A zero : ni module ni substitution. Avant OpexLoadReviewOpcode, dont
 * l'index des origines enveloppe alors aussi ce releve des aeroports. */
function OpexLoadAirScanFix()
{
  local mask = OpexGetSetting("air_scan_fix");
  // Le defaut evite les deux bornes et le test du bit de reprise.
  if (mask != 31) {
    if (mask == null || mask < 0 || mask > 63) mask = 31;
    if (mask & 32) require("portfolio_resume.nut");
  }
  AIR_SCAN_FIX = mask;
  if (!AIR_SCAN_FIX) return;
  require("air_scan_fix.nut");
  OpexScanInstall(AIR_SCAN_FIX);
}

/* Apres les enveloppes de city_feeder.nut, avant le constructeur. A zero, ni module ni
 * substitution. */
function OpexLoadScaleFix()
{
  local mask = OpexGetSetting("scale_fix");
  /* Tous les bits jusqu'a 262144 inclus (2 * 262144 - 1). 65536 reste reserve et sans effet.
   * 8, 16, 2048, 4096, 8192, 16384, 32768 et 262144 restent hors du defaut (133095). */
  const SCALE_FIX_MAX = 524287;
  local active = (mask >= 0 && mask <= SCALE_FIX_MAX) ? mask : 133095;
  SCALE_FIX = active;
  // One load per script. Existing masks keep the initial bypass and tick budget.
  if (active > 4095) {
    if (active & 32768) require("catalog_step.nut");
    CHAIN_SINGLE_BYPASS = (SCALE_FIX & 4096) == 0;
    if (active & 8192) {
      local key = "script.script_max_opcode_till_suspend";
      if (AIGameSettings.IsValid(key)) {
        local limit = AIGameSettings.GetValue(key);
        if (limit > 0) OPS_PER_TICK = limit;
        const SCALE_CATALOG_BUDGETS = 16384;
        const CATALOG_BASE_TICK = 10000;
        if ((active & SCALE_CATALOG_BUDGETS) && OPS_PER_TICK != CATALOG_BASE_TICK) OpexScaleComputeBudgets();
      }
    }
  }
  if (SCALE_FIX) require("scale_fix.nut");
  if (SCALE_FIX > 31) require("scale_pace.nut");
}

/* Apres invest_queue.nut et air_mail_planes.nut, dont il reprend la revue mensuelle. A zero, ni module
 * ni substitution. */
function OpexLoadAirMailLean()
{
  AIR_MAIL_LEAN = OpexGetSetting("air_mail_lean") != 0 ? 1 : 0;
  if (AIR_MAIL_LEAN) require("air_mail_lean.nut");
  MAIL_STATION_BAND = OpexGetSetting("mail_station_band") == 1 ? 1 : 0;
  if (AIR_MAIL_LEAN && MAIL_STATION_BAND) require("mail_station_band.nut");
  if (AIR_MAIL_LEAN && MAIL_STATION_BAND && OpexGetSetting("mail_group") == 1) require("mail_group.nut");
  if (AIR_MAIL_LEAN && MAIL_STATION_BAND && OpexGetSetting("mail_fast") == 1) require("mail_fast.nut");
}

/* Apres city_feeder_centre.nut, dont il reprend la transaction, et scale_fix.nut, qui enveloppe
 * aussi l'orchestrateur. A zero, ni module ni substitution. */
function OpexLoadAirTownShuttle()
{
  local mask = OpexGetSetting("air_town_shuttle");
  // Six bits. Le defaut associe le service (1) et son index (8).
  if (mask < 0 || mask > 63) mask = 9;
  AIR_TOWN_SHUTTLE = mask;
  if (mask) require("air_town_shuttle.nut");
  if (mask & 1) {
    if (mask & 8) require("air_shuttle_index.nut");
    if (mask & 16) require("air_shuttle_reserve.nut");
    // La passe quotidienne specialise uniquement la garde installee par les navettes.
    if ("OpexCityFeederObserveServicePreShuttle" in this) {
      ::FEEDER_OBSERVE_LEAN = OpexGetSetting("feeder_observe_lean") == 1 ? 1 : 0;
      if (FEEDER_OBSERVE_LEAN) require("feeder_observe_lean.nut");
    }
  }
}

/* Echange de locomotive confie au jeu. Avant OpexLoadRailPlatformFix : le module garde pour lui le choix de
 * locomotive, sans la condition du quai qui y est ajoutee ensuite. A 0, ou sans l'etat complet (aucun echange n'est
 * alors ouvert) : ni module ni substitution. Le releve annuel des trains suit le journal, quel que soit le reglage. */
function OpexLoadRailLocoAutoreplace()
{
  local journal = OpexGetSetting("probes");
  if (journal < 0) journal = 0;
  if (journal & AIR_INTRO_DECISION_BITS) require("rail_train_log.nut");
  if (OpexGetSetting("rail_loco_autoreplace") == 1 && OpexGetSetting("save_full_state") != 0)
    require("rail_loco_autoreplace.nut");
}

function OpexLoadGameDataRules()
{
  local mask = OpexGetSetting("game_data_rules");
  local more = OpexGetSetting("additional_game_rules");
  // Read once, before instantiation. GAME_DATA_RULES starts at zero.
  if (!(mask | more)) return;
  // Keep the original loader cost for every previous mask.
  if (more < 0 || more >= 32) {
    if (!(more >= 0 && more < 128)) {
      if (more < 0 || more > 255) {
        if (more < 0 || more > 2047) {
          if (more < 0 || more > 4095) more = 0;
          if ((more & 2048) && AIR_RENEW_IDLE && AIR_RENEW_BURST && OpexRenewDemand == OpexRenewQuote)
            require("renewal_stock.nut");
        }
        if (more & 256) require("mail_review_after_purchase.nut");
        if (more & 512) require("centre_sale_review.nut");
        if (more & 1024) require("air_opening_accounts.nut");
      }
      if ((more & 128) && (AIR_TOWN_SHUTTLE & 1)) require("shuttle_recent_load.nut");
    }
    if ((more & 32) && (AIR_TOWN_SHUTTLE & 1)) require("statue_flight_seats.nut");
    if (more & 64) require("air_slot_retry.nut");
  }
  if ((more & 1) && ("_renewVisit" in OpexAI)) require("renewal_fleet.nut");
  if (more & 2) require("centre_loading.nut");
  if (more & 4) require("mail_passenger_slot.nut");
  if (more & 8) require("mail_recovered_loss.nut");
  if (more & 16) require("freight_source_closure.nut");
  GAME_DATA_RULES = mask < 0 || mask > 1073741823 ? 0 : mask;
  if (!GAME_DATA_RULES) return;
  if (GAME_DATA_RULES & (16 | 128 | 8192 | 32768)) require("line_duration.nut");
  if (GAME_DATA_RULES & (256 | 512)) require("air_growth_accounts.nut");
  if ((GAME_DATA_RULES & 1) && (AIR_TOWN_SHUTTLE & 1)) require("shuttle_opening_quote.nut");
  if (GAME_DATA_RULES & 2) require("siding_quote.nut");
  if (GAME_DATA_RULES & 4) require("truck_frequency.nut");
  if (GAME_DATA_RULES & 16) require("passenger_round_trip.nut");
  if (GAME_DATA_RULES & 32) require("airport_opening_fleet.nut");
  if (GAME_DATA_RULES & 64) require("coach_ticket_sales.nut");
  if (GAME_DATA_RULES & 128) require("statue_spare_capacity.nut");
  if (GAME_DATA_RULES & 512) require("air_extra_profit.nut");
  if (GAME_DATA_RULES & 256) require("air_service_year.nut");
  if (GAME_DATA_RULES & 8) require("airport_passenger_forecast.nut");
  if (GAME_DATA_RULES & 1024) require("centre_stop_acceptance.nut");
  if (GAME_DATA_RULES & 2048) require("ferry_passengers.nut");
  if (GAME_DATA_RULES & 4096) require("truck_load.nut");
  if ((GAME_DATA_RULES & 8192) && (AIR_TOWN_SHUTTLE & 1)) require("shuttle_flight_days.nut");
  if (GAME_DATA_RULES & 16384) require("shuttle_vehicle_capacity.nut");
  if ((GAME_DATA_RULES & 32768) && (AIR_TOWN_SHUTTLE & 1)) require("shuttle_plane_capacity.nut");
  if (GAME_DATA_RULES & 65536) require("freight_dispatches.nut");
  if (GAME_DATA_RULES & 131072) require("freight_waiting_stock.nut");
  if (GAME_DATA_RULES & 262144) require("mail_refit_cost.nut");
  if (GAME_DATA_RULES & 524288) require("train_journey_fare.nut");
  if (GAME_DATA_RULES & 1048576) require("town_production_shares.nut");
  if (GAME_DATA_RULES & 2097152) require("coach_station_fare.nut");
  if (GAME_DATA_RULES & 4194304) require("road_operating_reserve.nut");
  if (GAME_DATA_RULES & 8388608) require("centre_opening_demand.nut");
  if (GAME_DATA_RULES & 16777216) require("centre_return_capacity.nut");
  if (GAME_DATA_RULES & 33554432) require("centre_sale_load.nut");
  if (GAME_DATA_RULES & 67108864) require("air_runway_rotation.nut");
  if (GAME_DATA_RULES & 134217728) require("train_platform_demand.nut");
  if (GAME_DATA_RULES & 268435456) require("freight_cycle_load.nut");
  if (GAME_DATA_RULES & 536870912) require("rail_opening_stops.nut");
}

function OpexLoadAirPublishRows()
{
  ::AIR_PUBLISH_ROWS = OpexGetSetting("air_publish_rows") == 1 ? 1 : 0;
  if (AIR_PUBLISH_ROWS) require("air_publish_rows.nut");
}

function OpexLoadAirCatalogCompact()
{
  ::AIR_CATALOG_COMPACT = OpexGetSetting("air_catalog_compact") == 1 ? 1 : 0;
  if (AIR_CATALOG_COMPACT) require("air_catalog_compact.nut");
}

function OpexLoadRailScanLean()
{
  ::RAIL_SCAN_LEAN = OpexGetSetting("rail_scan_lean") == 1 ? 1 : 0;
  if (RAIL_SCAN_LEAN) require("rail_scan_lean.nut");
}

function OpexLoadFeederLean()
{
  ::FEEDER_CENTRE_LEAN = OpexGetSetting("feeder_centre_lean") == 1;
  if (!FEEDER_CENTRE_LEAN) return;
  // Preserve all rejection reasons under DECISION_LOG, including all probes.
  local logging = OpexGetSetting("probes");
  const FEEDER_DECISION_OR_ALL = 509; // 508 (OpexLoadSettings) | 1
  if (logging < 0) logging = 0;
  if (!(logging & FEEDER_DECISION_OR_ALL)) {
    require("feeder_centre_lean.nut");
    if (OpexGetSetting("feeder_cost_lean") == 1) require("feeder_cost_lean.nut");
  }
}

function OpexLoadPortfolioRefreshLean()
{
  ::PORTFOLIO_REFRESH_LEAN = OpexGetSetting("portfolio_refresh_lean") == 1;
  if (PORTFOLIO_REFRESH_LEAN) require("portfolio_refresh_lean.nut");
}

function OpexLoadProjectSelectionLean()
{
  ::PROJECT_SELECTION_LEAN = OpexGetSetting("project_selection_lean") == 1 ? 1 : 0;
  if (PROJECT_SELECTION_LEAN) require("project_selection_lean.nut");
  ::SELECTION_RANK_ONCE = OpexGetSetting("selection_rank_once") == 1;
  if (SELECTION_RANK_ONCE && PROJECT_SELECTION_LEAN) require("selection_rank_once.nut");
  local reuse = OpexGetSetting("selection_reuse_lean");
  if (reuse < 0 || reuse > 127) reuse = 127;
  ::SELECTION_REUSE_LEAN = reuse & 1;
  if (SELECTION_REUSE_LEAN) require("selection_reuse_lean.nut");
  // The direct loops replace the quotes, the insertion and the empty pool hint of both modules above.
  if ((reuse & 3) == 3 && PROJECT_SELECTION_LEAN && !SELECTION_RANK_ONCE) require("project_list_direct.nut");
  if (reuse & 4) require("air_footprint_lean.nut");
  // After mail_fast, which reads the snapshots of the covered tiles in both forms.
  if (reuse & 8) require("air_demand_near.nut");
  if (reuse & 16) require("statue_open_towns.nut");
  if (reuse & 32) require("town_trees_rows.nut");
  if ((reuse & 64) && (RAIL_ESTIM_VIVIER & 2)) require("air_town_gain.nut");
  ::FEEDER_ORIGINS = OpexGetSetting("feeder_origins") == 1;
  if (FEEDER_ORIGINS) require("feeder_origins.nut");
  ::AIR_CADENCE_TRIP = OpexGetSetting("air_cadence_trip") == 1;
  if (AIR_CADENCE_TRIP) require("air_cadence_trip.nut");
  // Apres road_note_fix, une fois ROAD_ONLY connu et la methode installee.
  ::ROAD_RECOVERY_SCAN = OpexGetSetting("road_recovery_scan") == 1;
  if (ROAD_RECOVERY_SCAN && !ROAD_ONLY) require("road_recovery_scan.nut");
}

// Apres air_town_gain : garder son arbitrage a la demande et partager
// le releve mensuel avec les paliers et les compteurs charges ensuite.
function OpexLoadCatchmentLean()
{
  local mask = OpexGetSetting("catchment_lean");
  if (mask && !(mask & ~7)) {
    require("catchment_lean.nut");
    OpexInstallCatchmentLean(mask);
  }
}

function OpexLoadPostBuildLean()
{
  ::LAY_COMMANDS_LEAN = OpexGetSetting("lay_commands_lean");
  if (LAY_COMMANDS_LEAN) {
    if (LAY_COMMANDS_LEAN < 0 || LAY_COMMANDS_LEAN > 15) LAY_COMMANDS_LEAN = 15;
    if (LAY_COMMANDS_LEAN & 1) require("lay_commands_lean.nut");
    if (LAY_COMMANDS_LEAN & 6) require("lay_trains_lean.nut");
  }
  ::POST_BUILD_LEAN = OpexGetSetting("post_build_lean") == 1 ? 1 : 0;
  if (POST_BUILD_LEAN) require("post_build_lean.nut");
  ::PROJECT_UPDATE_LEAN = OpexGetSetting("project_update_lean") == 1 ? 1 : 0;
  if (PROJECT_UPDATE_LEAN && (RAIL_ESTIM_VIVIER & 8)) require("project_update_lean.nut");
  RAIL_BAND_SPLIT = OpexGetSetting("rail_band_split") == 1;
  if (RAIL_BAND_SPLIT && PROJECT_UPDATE_LEAN && (RAIL_ESTIM_VIVIER & 8)) require("rail_band_split.nut");
}

function OpexLoadCatalogLean()
{
  local mask = OpexGetSetting("catalog_lean");
  if (mask == null || mask < 0 || mask > 7) mask = 7;
  ::CATALOG_LEAN = mask;
  if (mask & 1) require("catalog_lean_pax.nut");
  if (mask & 6) {
    if (mask & 2) require("catalog_lean_freight.nut");
    if (mask & 4) require("catalog_lean_bound.nut");
  }
}

/* Apres OpexLoadReviewOpcode, qui lie la publication indexee par tranches, et avant invest_arbitrage.
 * OpenTTD 15.3 a deja alloue la carte, meme a la reprise. Resoudre les tranches avant Start
 * evite toute enveloppe hors tranches. Copie d'OpexLoadSettings liee par test_rail_band_keep. */
function OpexLoadRailBandKeep()
{
  local mask = OpexGetSetting("rail_band_keep");
  RAIL_BAND_KEEP = (mask >= 0 && mask <= 3) ? mask : 3;
  if (RAIL_BAND_KEEP == 0) return;
  local bigMap = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024;
  local slices = OpexGetSetting("candidate_slices");
  local mode = (slices == 3) ? (bigMap ? 2 : 0) : slices;
  if (mode == 0) {
    RAIL_BAND_KEEP = 0;
    return;
  }
  require("rail_band_keep.nut");
  OpexBandKeepInstall(RAIL_BAND_KEEP);
}

/* Apres OpexLoadReviewOpcode. OpexLoadSettings lie ensuite la variante par decalages
 * si le masque de revision ferroviaire contient le bit 16. Les autres parcours restent inchanges. */
function OpexLoadRailPlansLean()
{
  ::RAIL_PLANS_LEAN = OpexGetSetting("rail_plans_lean") == 1 ? 1 : 0;
  if (RAIL_PLANS_LEAN)
    require("rail_plans_lean.nut");
}

function OpexLoadRailSiteLean()
{
  local mask = OpexGetSetting("rail_site_lean");
  ::RAIL_SITE_LEAN = mask == 1 || mask == 3 ? mask : 0;
  if (RAIL_SITE_LEAN) {
    require("rail_site_lean.nut");
    OpexRailSiteLeanBind();
  }
}

/* Apres OpexLoadRailBandKeep. Independent checks, installed before Start. */
function OpexLoadRailArrivalAccept()
{
  local mask = OpexGetSetting("rail_arrival_accept");
  ::RAIL_ARRIVAL_ACCEPT = mask >= 0 && mask <= 3 ? mask : 3;
  if (RAIL_ARRIVAL_ACCEPT == 0) return;
  if (RAIL_ARRIVAL_ACCEPT & 1) {
    require("rail_arrival_accept.nut");
    OpexArrivalAcceptInstall();
  }
  if (RAIL_ARRIVAL_ACCEPT & 2) {
    require("rail_join_accept.nut");
  }
}

function OpexLoadTownFeederWait()
{
  ::TOWN_FEEDER_WAIT = OpexGetSetting("town_feeder_wait") == 1 ? 1 : 0;
  if (TOWN_FEEDER_WAIT) require("town_feeder_wait.nut");
  // Ranking by waiting already replaces the centre pass, including its admission test.
  local turns = OpexGetSetting("feeder_round_robin");
  if (turns < 0 || turns > 7) turns = 0;
  if (TOWN_FEEDER_WAIT) turns = turns & 6;
  if (!turns) return;
  ::FEEDER_ROUND_ROBIN = turns;
  if (turns & 1) require("city_feeder_rotation.nut");
  if (turns & 2) require("city_feeder_maintenance.nut");
  if (turns & 3) require("feeder_round_robin.nut");
}

// Envelopper le selecteur apres OpexLoadProjectSelectionLean. air_full_rest filtrera son entree
// et invest_arbitrage examinera la liste obtenue.
function OpexLoadProjectListMix()
{
  if (OpexGetSetting("project_list_mix") == 1) require("project_list_mix.nut");
}

/* Apres OpexLoadAirScanFix et OpexLoadProjectListMix, dont il enveloppe les fonctions. Hors de 1 et 3, ou sans
 * le bit 4 d'air_scan_fix : ni module ni substitution. */
function OpexLoadAirFullRest()
{
  local mask = OpexGetSetting("air_full_rest");
  if ((mask != 1 && mask != 3) || !(AIR_SCAN_FIX & 4)) return;
  require("air_full_rest.nut");
  OpexAirRestInstall(mask);
}

/* Apres OpexLoadReviewOpcode, qui installe le renouvellement des locomotives (replaced_profit.nut). La rame attend
 * son passage a travers une sauvegarde : sans l'etat complet, comme a 0, ni module ni substitution. */
function OpexLoadRailDepotPass()
{
  if (OpexGetSetting("rail_depot_pass") != 1 || OpexGetSetting("save_full_state") == 0) return;
  require("rail_depot_pass.nut");
}

/* Apres OpexLoadReviewOpcode, qui pose la transaction V257 en service, et OpexLoadRailDepotPass, qui pose l'envoi
 * des boucles : le bit 1 enveloppe les deux. A 0, ni module ni substitution. */
function OpexLoadRailPlatformFix()
{
  local mask = OpexGetSetting("rail_platform_fix");
  if (!mask || (mask & ~3)) return;
  require("rail_platform_fix.nut");
  OpexPlatformFixInstall(mask);
}

/* Evitement de plus d'une ligne voyageurs, apres tous les modules d'evitement et de seconde rame, dont ces
 * deux fichiers enveloppent des fonctions. Bit 1 : recherche reprise ; bit 2 : chantier ouvert des que sa
 * place est libre ; bit 4 : comme le bit 2, sans garder de rame au depot. A 0 ou sans l'etat complet (aucun
 * evitement n'est alors pose), rien n'est charge. */
function OpexLoadRailExtendResume()
{
  local mask = OpexGetSetting("rail_extend_resume");
  if (!mask || (mask & ~7) || OpexGetSetting("save_full_state") == 0) return;
  if (mask & 1) require("rail_extend_resume.nut");
  if (mask & 6) require("rail_extend_works.nut");
  if (mask & 4) ::RAIL_EXTEND_NO_HOLD = true;
}

function OpexLoadRailReviewCases()
{
  local mask = OpexGetSetting("rail_review_cases");
  if (!mask || (mask & ~255)) return;
  RAIL_REVIEW_CASES = mask;
  require("rail_review_cases.nut");
  OpexInstallRailReviewCases();
}

/* Apres OpexLoadRailWeakSlope et OpexLoadRailExtendResume : enveloppe la preparation d'une route de fret et la
 * recherche de voie telles que ces modules les laissent. A zero, ni module ni substitution. */
function OpexLoadRailBackFree()
{
  local value = OpexGetSetting("rail_back_free");
  if (value == 0) return;
  require("rail_back_free.nut");
  OpexRailBackFreeInstall(value);
}

/* Apres tous les chargeurs qui enveloppent _runNextTask ou _runOrchestratorTick (scale_pace, rail_band,
 * scale_fix, air_town_shuttle) : la sonde est l'enveloppe la plus exterieure. Bit 1 independant.
 * Le bit 2 exige le journal de decision (meme expansion de probes=1 que dans OpexLoadSettings). */
function OpexLoadAgendaProbe()
{
  local mask = OpexGetSetting("probes_more");
  ::PROBES_MORE = (mask != null && mask >= 0 && mask <= 7) ? mask : 0;
  if (PROBES_MORE == 0) return;
  // Bit 4 : seul loop_wait.nut installe ce temoin sous journal allege.
  if ((PROBES_MORE & 4) && ("OpexLoopWait" in this)) require("orch_probe.nut");
  if (PROBES_MORE & 1) require("agenda_probe.nut");
  if (PROBES_MORE & 2) {
    local journal = OpexGetSetting("probes");
    if (journal < 0) journal = 0;
    if (!FAIR_PLAY_COURTESY && (journal & (508 | 1))) require("project_pass_probe.nut");
  }
}

/* Apres OpexLoadRailBandKeep et OpexLoadScaleFix : ses enveloppes passent par-dessus celles du bit 32768.
 * Lecture au chargement du fichier, hors du budget de Start. MODE_RAIL vaut encore true ici : mode_rail
 * est lu par GetSetting. Les paliers passent par le balayage des voyageurs de rail_pax_hub (bit 1, pose
 * aussi par le bit 2 du vivier rail) : sans lui, ni module ni substitution. Sans bit 1 : rien. */
// Complement of (510 | 1024). Keep bit 512 reserved for the separate
// occupied-town experiment. A literal const saves the VM bitwise negation.
const RAIL_PAX_REQUIRED_BITS = -1535;
function OpexLoadRailPaxBigMap()
{
  local mask = OpexGetSetting("rail_pax_big_map");
  // After removing the optional bits, only bit 1 must remain.
  // mode_rail is a boolean setting (0/1). Only the low hub bit enables tiers.
  // Called once at file load. The global already holds zero.
  if (!mask) return;
  if ((mask & RAIL_PAX_REQUIRED_BITS) != 1) return;
  if (!(OpexGetSetting("mode_rail") & RAIL_PAX_HUB)) return;
  RAIL_PAX_BIG_MAP = mask;
  require("rail_pax_big_map.nut");
  local lean = OpexGetSetting("pax_scan_lean");
  PAX_SCAN_LEAN = lean;
  // Separate tests avoid the two intermediate boolean results at load.
  if (lean == 1) if (RAIL_BAND_KEEP || OpexPaxScanSlices()) require("pax_scan_lean.nut");
  if (OpexGetSetting("pax_pair_lean") == 1) if (OpexPaxScanSlices()) require("pax_pair_lean.nut");
  if (mask & 1024) if (OpexPaxScanSlices()) require("rail_pax_refresh.nut");
  if (mask & 64) require("rail_next.nut");
  // Comme OpexLoadRailBandKeep, la carte existe avant Start. Les bits 16 et 32
  // restent reserves aux grandes cartes, meme si les tranches sont forcees.
  if (mask & 256) require("rail_pax_profit.nut");
  else if (OpexGetSetting("rail_cut_lean") == 1) {
    if (mask & 12) { // 4 (publication) or 8 (reserve)
      RAIL_CUT_LEAN = 1;
      require("rail_cut_lean.nut");
    }
  }
  if (!(mask & 48)) return; // 16 | 32
  if (AIMap.GetMapSizeX() * AIMap.GetMapSizeY() < 1024 * 1024 || OpexGetSetting("candidate_slices") == 0) return;
  if (mask & 16) require("rail_pax_consist.nut");
  // Installer le releve apres celui des rabattements, sans modifier leur chargeur au defaut.
  if (mask & 32) {
    ::OpexTownWaitLoadBeforeStops <- OpexLoadTownFeederWait;
    function OpexTownWaitLoadWithStops()
    {
      OpexTownWaitLoadBeforeStops();
      require("rail_pax_stops.nut");
    }
    ::OpexLoadTownFeederWait = OpexTownWaitLoadWithStops;
  }
}

// Avant Start, ne charger pax_scan_lean que pour les bandes en tranches.
function OpexPaxScanSlices()
{
  local slices = OpexGetSetting("candidate_slices");
  return slices == 3 ? AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024 : slices > 0;
}

/* Meme resolution avant Start que pour rail_band_keep. */
function OpexLoadModePrioSlices()
{
  OpexLoadPrioritySlices();
  local mask = OpexGetSetting("airport_town_access");
  if (mask == null || mask < 0 || mask > 7) mask = 3;
  if (!mask) return;
  ::OPEX_AIRPORT_TOWN_ACCESS = mask;
  if ((mask & 3) && !("OpexTreesArea" in this)) require("town_trees_rows.nut");
  if (mask & 3) require("airport_town_access.nut");
  if (mask & 1) require("airport_joined_access.nut");
  if (mask & 2) require("airport_shuttle_access.nut");
  if (mask & 4) require("airport_road_access.nut");
}

function OpexLoadPrioritySlices()
{
  local choice = OpexGetSetting("mode_prio_slices");
  ::MODE_PRIO_SLICES = choice != null ? choice : 0;
  if (!MODE_PRIO_SLICES) return;
  if (choice != 1 && choice != 2) { ::MODE_PRIO_SLICES = 0; return; }
  local bigMap = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024;
  local slices = OpexGetSetting("candidate_slices");
  local mode = (slices == 3) ? (bigMap ? 2 : 0) : slices;
  if (mode <= 0 && choice != 2) {
    ::MODE_PRIO_SLICES = 0;
    // Sans decoupage en tranches, garder le depart classique. La generation asynchrone reste active meme sur petite carte.
    local key = "script.script_max_opcode_till_suspend";
    if (!AIGameSettings.IsValid(key) || AIGameSettings.GetValue(key) >= OPS_PER_TICK) return;
  }
  require("mode_prio_slices.nut");
}

/* Apres OpexLoadRailBandKeep, avant invest_arbitrage. Diagnostic de la pente des locomotives faibles
 * (OpexRailApplySlopeEngineCosts). Masque de 0 a 7, defaut 1. Le bit 1
 * l'emporte sur le bit 2. Le bit 4 ne vaut que sous journal de decision : meme masque de probes que
 * DECISION_LOG (OpexLoadSettings), bit 1 compris. Sans bit utile : ni module ni substitution. */
function OpexLoadRailWeakSlope()
{
  const RAIL_WEAK_SLOPE_DECISION_BITS = 508;
  local mask = OpexGetSetting("rail_weak_slope");
  if (mask < 0 || mask > 7) mask = 1;
  if ((mask & 1) != 0) mask = mask & 5;
  if ((mask & 4) != 0) {
    local probes = OpexGetSetting("probes");
    if (probes < 0) probes = 0;
    if (!(probes & (RAIL_WEAK_SLOPE_DECISION_BITS | 1))) mask = mask & 3;
  }
  ::RAIL_WEAK_SLOPE = mask;
  if (mask == 0) return;
  require("rail_weak_slope.nut");
  if ((mask & 2) != 0) require("rail_weak_slope_generated.nut");
  OpexWeakSlopeInstall(mask);
}

/* Apres air_mail_planes.nut et air_replacement.nut, dont il enveloppe le pas quotidien et la vente
 * d'un avion. A zero, ni module ni substitution. */
function OpexLoadAirHangarOrders()
{
  AIR_HANGAR_ORDERS = OpexGetSetting("air_hangar_orders") == 1 ? 1 : 0;
  if (AIR_HANGAR_ORDERS) require("air_hangar_orders.nut");
}

/* Apres OpexLoadAirHangarOrders, avant loan_gate_off, OpexLoadReviewOpcode et invest_arbitrage : aucun
 * d'eux ne garde de reference au constructeur aerien ni a la pose ; invest_arbitrage enveloppe Save
 * apres lui. Seule la valeur 1 charge les deux fichiers ; a 0, ni module ni substitution. */
function OpexLoadAirFirstLoad()
{
  ::AIR_FIRST_LOAD = OpexGetSetting("air_first_load") == 1 ? 1 : 0;
  if (AIR_FIRST_LOAD == 0) return;
  require("air_first_load_route_generated.nut");
  require("air_first_load.nut");
}

function OpexRenewRetryInstall(owner)
{
  owner._renewRetry = AIDate.GetCurrentDate();
  owner._renewRetryBase = owner._runNextTaskWithSlackLedger;
  owner._runNextTaskWithSlackLedger = OpexRenewRetryPass;
}

function OpexRenewRetryPass()
{
  local day = AIDate.GetCurrentDate();
  if (day != this._renewRetry) {
    this._renewRetry = day;
    if (this._renewOffResume()) this._runNextTaskWithSlackLedger = this._renewRetryBase;
  }
  local waiting = this._runNextTaskWithSlackLedger == OpexRenewRetryPass;
  local result = this._renewRetryBase();
  // The airport recovery pass can uninstall itself first.
  if (waiting && this._runNextTaskWithSlackLedger != OpexRenewRetryPass) {
    this._renewRetryBase = this._runNextTaskWithSlackLedger;
    this._runNextTaskWithSlackLedger = OpexRenewRetryPass;
  }
  return result;
}

// Called only on reload, before any project can spend. The engine saves the
// rule even when the script was suspended inside MoveVehicle. Cancel first,
// then restore membership (also safe after a second save between commands).
function OpexRenewOffResume()
{
  local marker = "OpexRenew ";
  local parents = {}, empty = [];
  local done = true;
  foreach (g, ignored in AIGroupList()) {
    local source = AIGroup.GetParent(g);
    if (AIGroup.IsValidGroup(source)) parents.rawset(source, true);
    local name = AIGroup.GetName(g);
    if (name == null || name.len() < marker.len() || name.slice(0, marker.len()) != marker) continue;
    // The last old aircraft may already have left, or the group may be empty.
    local dash = marker.len();
    while (dash < name.len() && name.slice(dash, dash + 1) != "-") dash++;
    if (dash == name.len() || dash == marker.len()) continue;
    local old = null;
    try { old = name.slice(marker.len(), dash).tointeger(); } catch (e) { continue; }
    if (marker + old != name.slice(0, dash)) continue;
    if (AIEngine.IsValidEngine(AIGroup.GetEngineReplacement(g, old)) && !AIGroup.StopAutoReplace(g, old)) done = false;
    // Never re-enter an ancestor whose reverse rule may still be armed.
    local prior = source;
    while (AIGroup.IsValidGroup(prior)) {
      local parentName = AIGroup.GetName(prior);
      if (parentName == null || parentName.len() < marker.len() || parentName.slice(0, marker.len()) != marker) break;
      prior = AIGroup.GetParent(prior);
    }
    if (!AIGroup.IsValidGroup(prior)) prior = AIGroup.GROUP_DEFAULT;
    foreach (v, unused in AIVehicleList_Group(g)) {
      if (AIVehicle.GetGroupID(v) != g) continue;
      if (!AIGroup.MoveVehicle(prior, v)) done = false;
    }
    empty.append(g);
  }
  // DeleteGroup also deletes descendants. Release nested renewals from leaves up.
  for (local i = 0; i < empty.len(); i++) {
    local g = empty[i];
    if (g in parents || AIGroup.GetNumVehicles(g, AIVehicle.VT_AIR) != 0 || !AIGroup.DeleteGroup(g)) done = false;
  }
  return done;
}

function OpexLoadRailLotFresh()
{
  local mask = OpexGetSetting("rail_lot_fresh");
  if (mask == null || mask < 0 || mask > 127) mask = 0;
  if (!(mask & 4)) mask = mask & 95;
  if (!(mask & 1)) mask = mask & 103;
  if (!mask) return;
  if (mask & 32) require("rail_lot_factory.nut");
  ::RAIL_LOT_FRESH = mask;
  require("rail_lot_fresh.nut");
  if (mask & (8 | 16 | 64)) require("rail_lot_revisit.nut");
  if (mask & 16) require("rail_lot_tiers.nut");
  if (mask & 2) require("rail_lot_sites.nut");
  if (mask & 4) require("rail_lot_origin.nut");
  if (mask & 64) require("rail_lot_inedit.nut");
}

// Apres le choix de publication de scale_fix et avant ses enveloppes voyageurs.
// Les deux bits ont besoin de voir la coupe, meme si le classement reste celui du jeu de base.
function OpexLoadFreightOrigins()
{
  local mask = OpexGetSetting("freight_origins");
  if (mask == null || mask < 0 || mask > 3) mask = 0;
  FREIGHT_ORIGINS = mask;
  if (mask) require("freight_origins.nut");
}

// La reserve enveloppe le pas de recherche et le chargement definitifs.
function OpexLoadFreightReserve()
{
  require("freight_reserve.nut");
  OpexFreightReserveInstall();
}

function OpexLoadRailPaxServe()
{
  local mask = OpexGetSetting("rail_pax_serve");
  if (mask != 1 && mask != 3 && mask != 7 && mask != 11 && mask != 15) return;
  require("rail_pax_serve.nut");
  OpexRailPaxServeInstall(mask & 7);
  if (mask & 2) {
    require("rail_pax_service.nut");
    if (mask & 8) PAX_SERVICE.fix = true;
    OpexPaxServeInstallSleep();
    if (mask & 4) {
      // Same mask as DECISION_LOG (OpexLoadSettings), bit 1 included.
      const PAX_SERVE_DECISION_BITS = 509;
      local probes = OpexGetSetting("probes");
      if (probes < 0) probes = 0;
      if (probes & PAX_SERVE_DECISION_BITS) OpexPaxServeInstallCount();
    }
  }
}

function OpexLoadRailListFirst()
{
  local mask = OpexGetSetting("rail_list_first");
  if (!mask) return;
  require("rail_list_first.nut");
  OpexRailListInstall(mask);
}

// Before vehicle_identity captures the event handler.
function OpexLoadEventsLean()
{
  if (OpexGetSetting("events_lean") == 1) require("events_lean.nut");
}

// lines.nut is already loaded. Install once, before the constructor and Start.
if (OpexGetSetting("annual_sort") == 1) require("annual_sort.nut");

// Diagnostic mensuel seul. La politique de hangar reste chargee separement.
function OpexInstallHangarDemand()
{
  // La file est celle de la gare entiere. Conserver son identifiant pour les gares partagees.
  function OpexAhoDemandEnd(line, which, suffix)
  {
    local station = OpexAirLineStationId(line, which);
    local valid = AIStation.IsValidStation(station);
    local waiting = valid ? AIStation.GetCargoWaiting(station, line.cargo) : -1;
    local rating = valid && AIStation.HasCargoRating(station, line.cargo)
        ? AIStation.GetCargoRating(station, line.cargo) : -1;
    local tile = which == 0 ? line.stationA : line.stationB;
    local type = valid && AIAirport.IsAirportTile(tile) ? AIAirport.GetAirportType(tile) : -1;
    return " station_" + suffix + "=" + station + " waiting_" + suffix + "=" + waiting
        + " rating_" + suffix + "=" + rating + " type_" + suffix + "=" + type;
  }

  function OpexAhoDemandLine(line)
  {
    local count = 0, seats = 0, load = 0, engine = -1, withVisit = 0;
    for (local i = 0; i < line.vehicles.len(); i++) {
      local v = line.vehicles[i];
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
          || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      local cap = AIVehicle.GetCapacity(v, line.cargo);
      if (cap <= 0) continue;
      if (!count) engine = AIVehicle.GetEngineType(v);
      count++;
      seats += cap;
      load += AIVehicle.GetCargoLoad(v, line.cargo);
      if (AIOrder.GetOrderCount(v) > 2 && AIOrder.IsGotoDepotOrder(v, 2)
          && AIOrder.GetOrderFlags(v, 2) == AIOrder.OF_NONE) withVisit++;
    }
    OpexDecide("AIR_HANGAR_DEMAND", "line=" + line.lineId + " cargo=" + line.cargo
        + " engine=" + engine + " planes=" + count + " seats=" + seats + " load=" + load
        + " with_visit=" + withVisit + OpexAhoDemandEnd(line, 0, "a") + OpexAhoDemandEnd(line, 1, "b"));
  }

  // Curseur de telemetrie transitoire, sans etat dans les lignes ni dans la sauvegarde.
  OPEX_AHO_DEMAND <- { day = -1, month = -1, next = 0, end = -1 };
  function OpexAhoDemandStep(owner)
  {
    if (!DECISION_LOG || owner._lines == null) return;
    local lines = owner._lines, st = OPEX_AHO_DEMAND;
    local now = AIDate.GetCurrentDate();
    if (st.day == now) return;
    st.day = now;
    local year = AIDate.GetYear(now), m = AIDate.GetMonth(now);
    local month = year * AIR_MAIL_MONTHS_PER_YEAR + m;
    if (st.month != month) {
      st.month = month;
      st.next = 0;
      st.end = m == AIR_MAIL_MONTHS_PER_YEAR ? AIDate.GetDate(year + 1, 1, 1) : AIDate.GetDate(year, m + 1, 1);
    }
    // Repartir le reste sur les jours encore disponibles, meme si la boucle saute des dates.
    local days = st.end - now;
    if (days <= 0 || st.next >= lines.len()) return;
    local stop = st.next + (lines.len() - st.next + days - 1) / days;
    while (st.next < stop) {
      local line = lines[st.next++];
      if (line == null || !("mode" in line) || line.mode != "air" || !("lineId" in line)
          || !("stationA" in line) || !("stationB" in line)
          || !("vehicles" in line) || line.vehicles == null || !("cargo" in line)
          || !AICargo.IsValidCargo(line.cargo) || ("scrapping" in line && line.scrapping)) continue;
      OpexAhoDemandLine(line);
    }
  }

  ::OpexAhoDemandBaseMail <- OpexAirMailStep;
  function OpexAhoDemandMail(owner)
  {
    OpexAhoDemandBaseMail(owner);
    OpexAhoDemandStep(owner);
  }
  ::OpexAirMailStep = OpexAhoDemandMail;
}

/* Apres air_mail_lean : enveloppe la revue mensuelle effectivement retenue. */
function OpexLoadCargodistFix()
{
  CARGODIST_FIX = OpexGetSetting("cargodist_fix") == 1 ? 1 : 0;
  if (CARGODIST_FIX) require("cargodist_air.nut");
  // The menu is available before instantiation. Load later resolves
  // permissions independently, including the Medium fallback.
  if (OpexGetSetting("opex_level") != 3) return;
  // SQClass::NewSlot refuses changes after instantiation. Bind the
  // methods now, but consult the live distribution before using them.
  require("pax_link.nut");
}

// Bind after the optional reviews, before the first OpexAI instance.
function OpexLoadLateGameLean()
{
  // Install after turnover and the fleet reviews.
  if (FEEDER_ROUND_ROBIN & 4) require("feeder_orphan.nut");
  local mask = OpexGetSetting("late_game_lean");
  if (mask == null || mask < 0 || mask > 255) mask = 255;
  ::LATE_GAME_LEAN = mask;
  if (!mask) return;
  if ((mask & 9) && ("OpexCityFeederCashReserveFiltered" in this)
      && OpexCityFeederCashReserve == OpexCityFeederCashReserveFiltered) require("late_feeder_spend.nut");
  if (mask & 1) require("late_centre.nut");
  if (mask & (2 | 32)) require("late_save.nut");
  if (mask & 4) require("late_air.nut");
  if (mask & 32) {
    require("late_save_accounts.nut");
    require("late_air_accounts.nut");
    if ("OpexEventOwners" in this) require("late_event_accounts.nut");
  }
  if ((mask & 8) && (AIR_TOWN_SHUTTLE & 1)) require("late_shuttle.nut");
  if (mask & 16) {
    require("late_feeder_buy.nut");
    require("late_feeder_open.nut");
  }
  if (mask & 64) require("late_feeder_lines.nut");
  if (mask & 128) require("late_feeder_slots.nut");
}

/* Apres rail_weak_slope, avant rail_back_free. A zero, alias direct pour
 * la boucle et aucun changement des fonctions de recherche. */
function OpexLoadRailRealPrice()
{
  ::OpexCreateRailLoopFinder <- ::OpexCreateRailPathfinder;
  local mask = OpexGetSetting("rail_real_price");
  if (mask < 0 || mask > 15) mask = 14;
  ::RAIL_REAL_PRICE = mask;
  /* L'essai a l'envers, borne, qui ouvre la recherche d'une ligne neuve echoue plus d'une fois sur deux, et la
   * recherche normale repart alors du debut : son travail est perdu et il n'ecarte aucune arrivee bouchee. */
  if (mask & 8) ::RAIL_PATH_REVERSE_PROBE_OPS = 0;
  if ((mask & 7) == 0) return;
  require("rail_real_price.nut");
  OpexRailRealPriceInstall(mask & 7);
}

function OpexLoadFirstFreightLoop()
{
  // Both freight hooks need the final rail step and passenger Load.
  // The reserve must also work when the opening loop is disabled.
  if (FREIGHT_ORIGINS & 2) OpexLoadFreightReserve();
  if (OpexGetSetting("first_freight_loop") != 1) return;
  require("floop_choice.nut");
  require("floop_build.nut");
  require("floop_life.nut");
  require("floop.nut");
}

function OpexLoadAirCapTurnover()
{
  local mask = OpexGetSetting("air_cap_turnover");
  if (mask != 1 && mask != 3) return;
  AIR_CAP_TURNOVER = mask;
  require("air_turnover_economy.nut");
  require("air_turnover_reserve.nut");
  require("air_turnover_pace.nut");
  require("air_turnover.nut");
  OpexTurnoverInstall();
  if (mask == 3) require("air_turnover_weak.nut");
}
