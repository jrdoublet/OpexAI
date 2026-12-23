// Generated public settings from ai/OpexAI/settings.nut and src/opexai_info.nut.in.
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
OPEX_SETTING_DEFAULTS <- {
  opmagic_fix = 402620416,
  rail_consist_pct = 100,
  catalog_early_layers = 0,
  po01c_regen_split = 3,
  c77_air_regen_fix = 1,
  rival_fix_po01c = 1,
  v278_air_lazy_sites = 2,
  probes = 0,
  v286_rail_flow_probe = 0,
  save_full_state = 1,
  opex_difficulty = 2,
  fair_play_courtesy = 0,
  mode_air = 1,
  mode_rail = 1,
  mode_road = 1,
  mode_water = 1,
  road100_solo_pax = 1,
  road100_freight_diversity = 1,
  road1y_dist_bands = 1,
  road1y_fleet = 4,
  road1y_extra_stops = 2,
  road1y_long_v3 = 1,
  road1y_mail_on_pax = 1,
  road1y_pax_sites = 1,
  v269_rail_late_relax = 5,
  v233_funnel_center_test = 1,
  v276_cand_slices = 3,
  v259_bridge_renew = 0,
  v277_air_pub_fast = 3,
  air_grow_idle = 0,
  air_renew_idle = 79,
  air_airport_upgrade = 13,
  feeder_slice = 0,
  rail_platform_extend = 0,
  rail_densify = 0,
  rail_trace_structure = 1,
  rail_net_probe = 0,
  rail_pax_hub = 0,
  rail_pax_crowd = 0,
  rail_estim_vivier = 123,
  air_estim_ligne = 7,
  estim_age = 0,
  rail_densify_opts = 0,
  rail_engine_value = 53,
  pfix_po01c_abandon_ack = 1,
  mode_prio_absorb = 0,
  speed_units_fix = 15,
  air_review_fix = 13,
  rail_depot_place = 3,
  rail_review_p2 = 112,
  rail_eb14_open_fix = 8,
  rail_search_pool_hold = 3,
  magic_fix = 47,
  save_review_fix = 7,
  revue_p2_fix = 3,
  loan_gate_off = 0,
  ops_lean = 21503,
  scale_fix = 935,
  air_mail_lean = 1,
  air_town_shuttle = 9,
  air_hangar_orders = 0,
  invest_arbitrage = 0,
  air_scan_fix = 31,
};

function OpexGetSetting(name)
{
  // OpenTTD 15.3 ScriptInfo::GetSettingDefaultValue returns -1 for an absent name.
  local value = AIController.GetSetting(name);
  if (value != -1) return value;
  if (name == "opex_difficulty") return AIController.GetSetting("difficulty");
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

/* Niveau 0..3. Sur OpenTTD <= 13.4, script.settings_profile (0 facile, 1 moyen,
 * 2 difficile ; 3 personnalise existait hors menu) fait foi. Sur 14/15.3 le
 * reglage a disparu : opex_difficulty, dont les quatre valeurs valent 2, est
 * le niveau. Un banc qui ne le passe pas joue donc en difficile. */
function OpexResolveDifficulty()
{
  if (AIGameSettings.IsValid("script.settings_profile")) {
    local profile = AIGameSettings.GetValue("script.settings_profile");
    if (profile == null || profile < 0) return 0;
    if (profile > 3) return 3;
    return profile;
  }
  local value = OpexGetSetting("opex_difficulty");
  if (value == null || value < 0) return 2;
  if (value > 3) return 3;
  return value;
}

/* Lu au constructeur : a zero, le registre garde la fonction historique. */
function OpexLoadCatalogRegenSettings()
{
  CATALOG_BUILDS_INITIAL_POOL = OpexGetSetting("c77_air_regen_fix") == 1;
  if (CATALOG_BUILDS_INITIAL_POOL)
    OPEX_WORKER_REGISTRY.regen_candidates.step = OpexWorkerRegenCandidatesCatalogStep;
}

function OpexConfigureEndB()
{
  // bindenv garde une reference faible. Limiter les substitutions a PUB et
  // V249 : le renouvellement et le ferraillage gardent leur inventaire complet.
  ::OPEX_ENDB_INDEX <- { OpexLineStationId = OpexEndBActiveStationId };
  ::OpexPubIndexLine = OpexPubIndexLine.bindenv(OPEX_ENDB_INDEX);
  ::OpexStatueDispatchMarginal = OpexStatueDispatchMarginal.bindenv(OPEX_ENDB_INDEX);

  ::OPEX_ENDB_PRICE <- { OpexLineVehicleIds = OpexEndBLineVehicleIds };
  OPEX_ENDB_PRICE.OpexStatueLineProfit <- OpexStatueLineProfit.bindenv(OPEX_ENDB_PRICE);
  ::OpexPubStationUnit = OpexPubStationUnit.bindenv(OPEX_ENDB_PRICE);
  ::OpexStatueLineGrossRevenue = OpexStatueLineGrossRevenue.bindenv(OPEX_ENDB_PRICE);
}

/* C65 passe 2 & regroupement macro-politiques : lecture unique des reglages.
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
  local split = OpexGetSetting("po01c_regen_split");
  ASYNC_REGEN_ENABLED = (split & 1) != 0;
  ASYNC_KEEP_NON_AIR_ON_INVAL = split == 3;
  CATALOG_EARLY_LAYERS = ASYNC_REGEN_ENABLED && OpexGetSetting("catalog_early_layers") == 1
      ? { layer = null, ack = {} } : null;
  /* REVUE P0-2 : 1 = correction rivale dans les copies PO01C/EB-14 ; absent (-1), 0 : defaut 0. */
  ASYNC_SUBTRACT_RIVAL_CARGO = OpexGetSetting("rival_fix_po01c") != 0;  // defaut 1 depuis le 10/12
  /* V276/V278 (defaut auto depuis le 20/10, decision utilisateur) : qualifies ensemble a 1024x1024
   * seulement (portes A +631 k et B +1,11 M), sans gain mesure a 256x256 ; actifs des 1024x1024 tuiles. */
  local bigMap = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024;
  local v278 = OpexGetSetting("v278_air_lazy_sites");
  OPEX_AIR_LAZY_SITES_ENABLED = v278 == 1 || (v278 == 2 && bigMap);
  /* V277/V279 (defaut auto depuis le 20/10, decision utilisateur) : qualifies a 1024x1024 par V287
   * (porte B +680 k, porte A +237 k non significative) ; negatifs a 256x256 (banc PC -195 k, 6/14).
   * V279 suit toujours la surface de la carte. */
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

  // V166 : interrupteurs de mode conserves pour les bancs monomodes.
  MODE_AIR = OpexGetSetting("mode_air") != 0;
  MODE_RAIL = OpexGetSetting("mode_rail") != 0;
  MODE_ROAD = OpexGetSetting("mode_road") != 0;
  MODE_WATER = OpexGetSetting("mode_water") != 0;
  // V261 point 6 : couper aussi les modes que la partie interdit aux IA ou dont le plafond vaut 0.
  if (MODE_AIR && !OpexModeAllowedByGame("air")) MODE_AIR = false;
  if (MODE_RAIL && !OpexModeAllowedByGame("rail")) MODE_RAIL = false;
  if (MODE_ROAD && !OpexModeAllowedByGame("road")) MODE_ROAD = false;
  if (MODE_WATER && !OpexModeAllowedByGame("water")) MODE_WATER = false;
  /* Mode unique seulement : les bus autonomes avaient cannibalise AIR en multimodal. */
  ROAD_SOLO_PAX_ENABLED = OpexGetSetting("road100_solo_pax") == 1
      && MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  /* ROAD1Y : uniquement route seule, meme condition de modes que ROAD100_SOLO_PAX.
   * Hors route seule, chaque variable reprend la valeur de origin/master. */
  local road1yRoadOnly = MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  ROAD_ONLY = road1yRoadOnly;
  ROAD_ONLY_STARTED = road1yRoadOnly;
  ROAD_FREIGHT_DIST_BANDS = OpexGetSetting("road1y_dist_bands") == 1;
  if (!road1yRoadOnly) ROAD_FREIGHT_DIST_BANDS = false;
  ROAD_MAX_TRACE_TILES = ROAD_FREIGHT_DIST_BANDS ? 128 : 48;
  ROAD_INITIAL_FLEET_SIZE = OpexGetSetting("road1y_fleet");
  if (ROAD_INITIAL_FLEET_SIZE < 0) ROAD_INITIAL_FLEET_SIZE = 0;
  if (ROAD_INITIAL_FLEET_SIZE > 16) ROAD_INITIAL_FLEET_SIZE = 16;
  if (!road1yRoadOnly) ROAD_INITIAL_FLEET_SIZE = 0;
  ROAD_MAIL_ON_PAX_ENABLED = OpexGetSetting("road1y_mail_on_pax") == 1;
  if (!road1yRoadOnly) ROAD_MAIL_ON_PAX_ENABLED = false;
  ROAD_FREIGHT_BAND_LIMITS = [[64, 128], [32, 63], [7, 31]];
  /* ROAD1Y-G : trace 192 pour le PAX (bande -1, BFS, L) sans reordonner
   * les bandes fret. La premiere bande non vide reste 64-128.
   * Hors route seule le trace reste 48.
   * bus_districts_overrides.nut lit ROAD_MAX_TRACE_TILES dans des fonctions,
   * pas au require ; main.nut appelle OpexLoadBusDistrictSettings() (qui fait
   * ce require) au chargement avant Start() / OpexLoadSettings(). */
  ROAD_BUS_LONG_TRACE_MODE = OpexGetSetting("road1y_long_v3");
  if (ROAD_BUS_LONG_TRACE_MODE != 1) ROAD_BUS_LONG_TRACE_MODE = 0;
  if (!road1yRoadOnly) ROAD_BUS_LONG_TRACE_MODE = 0;
  if (ROAD_BUS_LONG_TRACE_MODE == 1 && ROAD_FREIGHT_DIST_BANDS)
    ROAD_MAX_TRACE_TILES = 192;

  ROAD_FREIGHT_DIVERSITY = OpexGetSetting("road100_freight_diversity") == 1
      && MODE_ROAD && !MODE_AIR && !MODE_RAIL && !MODE_WATER;
  ESTIMATOR_SCORES_PROBE = OpexProbeEnabled(536870912);
  RIVALS_OBSERVER_PROBE = OpexProbeEnabled(1073741824);
  local lateRelax = OpexGetSetting("v269_rail_late_relax");
  RAIL_SCORE_TRACE_COUNT = 0;
  foreach (m, k in ESTIM_K_R_PRIOR) ESTIM_K_R[m] = k;
  /* Devis d'une autre implantation de gare (ancien rail_repair_site, fige a 1 le 20/12) : le
   * module capture les executants a son chargement, une seule fois. */
  if (RAIL_SITE_BIND == null) require("rail_repair_site.nut");
  if (RAIL_SITE_BIND != null) RAIL_SITE_BIND();
  /* Pont court de la voie 2 (ancien v233l_track2_bridge, fige a 1 le 20/12) : une seule
   * installation, meme si OpexLoadSettings est rappelee. */
  if (!RAIL_BRIDGE_CROSS_INSTALLED) {
    RAIL_BRIDGE_CROSS_INSTALLED = true;
    require("rail_second_track_bridge.nut");
  }
  LONG_GOODS_FUNNEL_CENTER_TEST = OpexGetSetting("v233_funnel_center_test") == 0 ? 0 : 1;
  SCHED_IDLE_PROBE_ENABLED = OpexProbeEnabled(67108864);
  RAIL_FLOW_PROBE_ENABLED = OpexGetSetting("v286_rail_flow_probe") == 1;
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
  /* Etat initial du paquet V275/V207. Avec AIR, v275_auto.nut peut
   * encore activer le paquet apres observation ou rechargement. */
  RAIL_PAX_ARBITRAGE_MASK = MODE_AIR ? 0 : 15;
  RAIL_PAX_CATCHMENT_PCT = MODE_AIR ? 0 : 40;
  RAIL_PAX_WITH_MAIL = !MODE_AIR;
  RAIL_PAX_JOINED_STOPS_MAX = MODE_AIR ? 0 : 2;
  local v259Renew = OpexGetSetting("v259_bridge_renew");
  BRIDGE_RENEW_MODE = (v259Renew != null && v259Renew == 1) ? 1 : 0;
  local v277Pub = OpexGetSetting("v277_air_pub_fast");
  if (v277Pub == 3) v277Pub = AIMap.GetMapSizeX() * AIMap.GetMapSizeY() >= 1024 * 1024 ? 1 : 0;
  OPEX_AIR_FAST_PUBLISH_MODE = (v277Pub != null && v277Pub >= 0 && v277Pub <= 2) ? v277Pub : 0;
  /* V294f est fige a 300 iterations, sans nouveau reglage experimental. */
  local railEngineValue = OpexGetSetting("rail_engine_value");
  RAIL_ENGINE_VALUE = (railEngineValue != null && railEngineValue > 0) ? railEngineValue : 0;

  // V246 : paquets adoptes figes ; les interrupteurs de mode restent actifs.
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
   * decision du 11/10 : docs/c121_live_air_priority_retrait_20261011.md.
   * Comparaison phase 0/4 : docs/analyse_perdantes_c121_B_20261004.md ; adoption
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
    local c52EventFields = [
      "vehicle_crashed", "crashed_train", "crashed_other", "vehicle_waiting_in_depot",
      "industry_open", "industry_close", "town_founded", "engine_available", "vehicle_lost",
      "subsidy_offer", "subsidy_offer_expired", "subsidy_awarded", "subsidy_expired",
      "vehicle_autoreplaced", "vehicle_unprofitable", "vehicle_unprofitable_distinct",
      "aircraft_dest_too_far", "station_first_vehicle", "road_reconstruction", "engine_preview",
      "exclusive_transport_rights", "other",
    ];
    local c52EventTotals = {};
    foreach (field in c52EventFields) c52EventTotals.rawset(field, 0);
    EVENT_EXPOSURE_LEDGER = {
      fields = c52EventFields, totals = c52EventTotals, unprofitable_vehicles = {},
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
  /* R7 : zero global conserve ; le reglage defensif C121 ne retablit pas de plancher positif. */
  PORTFOLIO_FLOOR_PCT = 0;
  WATER_EXPOSURE_PROBE = OpexProbeEnabled(4194304, 64);
  WATER_EXPOSURE_SLACK_HOOK = WATER_EXPOSURE_PROBE;
  /* C77 corrige est permanent et repose sur le socle du double registre. */
  RAIL_LOST_SIGNAL_REPAIR = false;
  RAIL_LOST_JUNCTION_REPAIR = false;
  if ((OPMAGIC_FIX & 1048576) != 0 && OpexAirRankedClipDistance != OpexAirRankedClipDistanceEdges) {
    ::OpexAirRankedClipDistanceBeforeEdges <- OpexAirRankedClipDistance;
    ::OpexAirRankedClipDistance = OpexAirRankedClipDistanceEdges;
  }
  local railConsist = OpexGetSetting("rail_consist_pct");
  RAIL_CONSIST_PCT = (railConsist != null && railConsist > 100 && railConsist <= 400) ? railConsist : 100;
  REUSE_HUB_LAST_MONTH = -1;
  local v276 = OpexGetSetting("v276_cand_slices");
  CANDIDATE_SLICES_MODE = (v276 == 3) ? (bigMap ? 2 : 0) : v276;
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
  RAIL_BUILD_OPTIONS_MASK = OpexGetSetting("rail_review_p2");
  /* 112 = bits 16, 32 et 64, le defaut depuis le 23/12. */
  if (RAIL_BUILD_OPTIONS_MASK < 0 || RAIL_BUILD_OPTIONS_MASK > 255) RAIL_BUILD_OPTIONS_MASK = 112;
  if ((OPMAGIC_FIX & 268435456) != 0)
    ::OpexRailPassengerSitePlansDirect = (RAIL_BUILD_OPTIONS_MASK & 16) != 0 ? OpexRailPassengerSitePlansDirectOffsets
        : (RAIL_BUILD_OPTIONS_MASK & 1) != 0 ? OpexStationPlansReuse : OpexRailPassengerSitePlansDirectRing;
  RAIL_BAND_GATE_MASK = OpexGetSetting("rail_eb14_open_fix");
  /* 15 = bits 1, 2, 4 et 8. */
  if (RAIL_BAND_GATE_MASK < 0 || RAIL_BAND_GATE_MASK > 15) RAIL_BAND_GATE_MASK = 0;
  RAIL_SEARCH_POOL_HOLD = OpexGetSetting("rail_search_pool_hold");
  /* 3 = bits 1 et 2. */
  if (RAIL_SEARCH_POOL_HOLD < 0 || RAIL_SEARCH_POOL_HOLD > 3) RAIL_SEARCH_POOL_HOLD = 0;
  ASYNC_INITIAL_RAIL_JOB = false;
  RAIL_BAND_TRACE_SIGN_COUNT = 0;
  RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE = { E4 = 0, E5 = 0, E6 = 0 };
  RAIL_BAND_TRACE_SELECTED = {};
  /* EB-14 ne force pas V278 sur 256x256 : son classement AIR popA*popB
   * est independant, et sa qualification historique concerne 1024x1024.
   * Respecter l'option v278_air_lazy_sites et l'auto du monde courant. */
  /* AIR doit etre reellement permis par la partie, cf. V261 ci-dessus. */
  // PFIX_PO01C_ABANDON_ACK deja lu par OpexLoadBusDistrictSettings avant Start.
  /* REVUE-AIR-P1 : 0..127 (bornes d'info.nut) gardes tels quels ; absent ou hors bornes : defaut 13 depuis le 22/12. */
  local airReviewFix = OpexGetSetting("air_review_fix");
  AIR_REVIEW_FIX = (airReviewFix >= 0 && airReviewFix <= 127) ? airReviewFix : 13;
  /* Bits 32 et 64 : avions postaux et saturation des pistes sans condition d'emprunt. Le module
   * remplace les deux fonctions par leurs copies sans emprunt ; un second chargement les relie a
   * nouveau aux memes copies. Eteints, ni module ni substitution. */
  const AIR_MAIL_NO_LOAN_BIT = 32;
  const AIR_RUNWAY_NO_LOAN_BIT = 64;
  if ((AIR_REVIEW_FIX & (AIR_MAIL_NO_LOAN_BIT | AIR_RUNWAY_NO_LOAN_BIT)) != 0) require("air_loan_free.nut");
  if ((AIR_REVIEW_FIX & 8) && OpexAirRecordCrash != OpexAirRecordCrashChecked) {
    ::OpexAirRecordCrashBeforeChecked <- OpexAirRecordCrash;
    ::OpexAirCrashQuoteBeforeChecked <- OpexAirCrashQuote;
    ::OpexAirRecordCrash = OpexAirRecordCrashChecked;
    ::OpexAirCrashQuote = OpexAirCrashQuoteChecked;
  }
  /* Revue 07/12, lot D : 0..3 (bornes d'info.nut) ; absent ou hors bornes : defaut 3 depuis le 18/12. */
  local revueP2Fix = OpexGetSetting("revue_p2_fix");
  ECON_DISTANCE_AND_ROAD_MASK = (revueP2Fix >= 0 && revueP2Fix <= 3) ? revueP2Fix : 3;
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
  if ((RAIL_DEPOT_PLACE & 2) != 0 && OPEX_SAVE_LINE_SKIP != null) {
    OPEX_SAVE_LINE_SKIP.rawset("depotB", true);
    OPEX_SAVE_LINE_SKIP.rawset("depotB2", true);
  }
  if ((RAIL_DEPOT_PLACE & 8) != 0 && OPEX_SAVE_LINE_SKIP != null) {
    OPEX_SAVE_LINE_SKIP.rawset("midDepots", true);
  }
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
function OpexLoadBusDistrictSettings()
{
  /* Appele au chargement, avant Start : MODE_* n'est pas encore pose. */
  FAIR_PLAY_COURTESY = OpexGetSetting("fair_play_courtesy") == 1;
  local road1yRoadOnly = OpexGetSetting("mode_road") != 0
      && OpexGetSetting("mode_air") == 0
      && OpexGetSetting("mode_rail") == 0
      && OpexGetSetting("mode_water") == 0;
  ROAD_ONLY = road1yRoadOnly;
  ROAD_BUS_EXTRA_STOPS_MAX = OpexGetSetting("road1y_extra_stops");
  if (ROAD_BUS_EXTRA_STOPS_MAX < 0) ROAD_BUS_EXTRA_STOPS_MAX = 0;
  if (ROAD_BUS_EXTRA_STOPS_MAX > 3) ROAD_BUS_EXTRA_STOPS_MAX = 3;
  if (!road1yRoadOnly) ROAD_BUS_EXTRA_STOPS_MAX = 0;
  ROAD_BUS_NATIVE_SITES = OpexGetSetting("road1y_pax_sites") == 1;
  if (!road1yRoadOnly) ROAD_BUS_NATIVE_SITES = false;
  ROAD_MAIL_ON_PAX_ENABLED = OpexGetSetting("road1y_mail_on_pax") == 1;
  if (!road1yRoadOnly) ROAD_MAIL_ON_PAX_ENABLED = false;
  ASYNC_ABANDON_SKIP_BUMP = OpexGetSetting("pfix_po01c_abandon_ack") == 1;
  { // Definitions also needed for saved markers after ON -> OFF.
    require("bus_districts.nut");
    require("bus_districts_overrides.nut");
    require("road_note_fix.nut");
  }
  require("city_feeder_centre.nut");
  // Apres la surcharge bus de _reconcileAfterLoad, avant le verrouillage de la classe.
  local saveReviewFix = OpexGetSetting("save_review_fix");
  SAVE_REVIEW_FIX = (saveReviewFix >= 0 && saveReviewFix <= 15) ? saveReviewFix : 7;
  if (SAVE_REVIEW_FIX != 0) OpexInstallSaveReview();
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
  const AIR_RENEW_MASK = 127;
  local renewBits = OpexGetSetting("air_renew_idle");
  AIR_RENEW_IDLE = renewBits >= AIR_RENEW_ENABLE && renewBits <= AIR_RENEW_MASK && (renewBits & AIR_RENEW_ENABLE) != 0;
  AIR_RENEW_FORECAST = AIR_RENEW_IDLE && (renewBits & AIR_RENEW_FORECAST_BIT) != 0;
  AIR_RENEW_BURST = (renewBits & AIR_RENEW_BURST_BIT) != 0;
  const AIR_UPGRADE_JOIN = 2;
  const AIR_UPGRADE_FOLLOW = 4;
  const AIR_UPGRADE_EARLY = 8;
  const AIR_UPGRADE_MASK = 15;
  local upgradeBits = OpexGetSetting("air_airport_upgrade");
  AIR_AIRPORT_UPGRADE = upgradeBits > 0 && upgradeBits <= AIR_UPGRADE_MASK && (upgradeBits & 1) != 0;
  AIR_GROW_IDLE = OpexGetSetting("air_grow_idle") == 1;
  // Caisse commune : chargee une seule fois, sinon son crochet s'appelle lui-meme.
  if ((AIR_RENEW_IDLE || AIR_AIRPORT_UPGRADE || AIR_GROW_IDLE) && !("_idleBaseOutcome" in OpexAI)) require("idle_cash.nut");
  if (AIR_RENEW_IDLE) {
    require("air_renew.nut");
    if (renewBits & AIR_RENEW_PAYBACK_BIT) require("air_renew_payback.nut");
  }
  if (AIR_RENEW_IDLE && (renewBits & AIR_RENEW_LOAD_BIT)) ::OpexRenewDemand = OpexRenewObservedQuote;
  if (AIR_RENEW_IDLE && (renewBits & AIR_RENEW_BATCH_BITS) != 0) {
    require("air_renew_batch.nut");
    if (renewBits & AIR_RENEW_RESERVE_ONCE_BIT) require("air_renew_reserve_once.nut");
  }
  if (AIR_GROW_IDLE && !("_growBaseRenew" in OpexAI)) require("air_grow_idle.nut");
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
  const AIR_INTRO_DECISION_BITS = 508;
  if (mask & (AIR_INTRO_DECISION_BITS | 1)) require("air_intro_log.nut");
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

OPEX_AIR_RAIL_ARBITRAGE_MANUAL <- false; // v275_auto.nut tient compte du paquet deja actif sans AIR.
LOAN_GATE_OFF = OpexGetSetting("loan_gate_off") == 1;
INVEST_ARBITRAGE = OpexGetSetting("invest_arbitrage") == 1;

/* Apres les definitions et avant le constructeur. A zero, aucune substitution :
 * les fonctions de mode_prio.nut restent celles du defaut. */
function OpexLoadModePrioAbsorb()
{
  MODE_PRIO_ABSORB = OpexGetSetting("mode_prio_absorb") == 1 ? 1 : 0;
  if (!MODE_PRIO_ABSORB) return;
  require("mode_prio_absorb.nut");
  ::OpexAbsorbBaseHolds <- OpexModePrioHoldsAir;
  ::OpexAbsorbBaseWithout <- OpexModePrioWithoutAir;
  ::OpexAbsorbReturn <- OpexModePrioReturn;
  ::OpexModePrioHoldsAir = OpexAbsorbHoldsAir;
  ::OpexModePrioWithoutAir = OpexAbsorbWithoutAir;
}

/* Lu une seule fois avant le constructeur, y compris au rechargement. */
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
  RAIL_ESTIM_VIVIER = (mask >= 1 && mask <= 127) ? mask : 123;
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
}

/* Lot O : installer les huit surcharges apres AIR, bus, sauvegarde et emprunt,
 * avant de creer l'instance. Les hubs et les parcours d'eau sont deja integres. */
function OpexLoadReviewOpcode()
{
  local mask = OpexGetSetting("opmagic_fix");
  // Portes #117 et #118 du 18/12 : bits 2^15 a 2^26, soit (1 << 27) - (1 << 15) ;
  // portes #151 et #152 du 19/12 : + 2^28 (parcours en anneau des gares).
  OPMAGIC_FIX = (mask != null && mask >= 0 && mask <= 536870911) ? mask : 402620416;
  // Les dix optimisations du 15/12 restent permanentes, meme avec un masque nul.
  OpexInstallDepotIndex();
  OpexInstallOpcodeWater();
  require("review_opcode_generated.nut");
  OpexCatalog._uncachedRail <- OpexCatalog._refreshRail;
  OpexCatalog._refreshRail <- OpexRefreshRailIndexed;
  if (OPMAGIC_FIX & 16777216) OpexCatalog._refreshIndustries <- OpexRefreshIndustriesBuckets;
  if (OPMAGIC_FIX & 4194304) OpexInstallOriginIndex();
  if (OPMAGIC_FIX & 67108864) {
    ::OpexPublishCandidatesByScan <- OpexPublishCandidates;
    ::OpexPublishCandidates = OpexPublishCandidatesIndexed;
  }
  if (OPMAGIC_FIX & (8388608 | 33554432)) require("opmagic_tasks_generated.nut");
  if (OPMAGIC_FIX & 8388608) OpexAI._refillRailFromAirHubs <- OpexRefillRailFromAirHubsNearby;
  if (OPMAGIC_FIX & 33554432) {
    OpexAI._expandRailLines <- OpexExpandRailLinesEligible;
    ::OpexRailLineHealthStep = OpexRailLineHealthStepPending;
  }
  if (OPMAGIC_FIX & 2097152) ::OpexMailReserveByScan = OpexMailReserveByScanBinary;
  if (OPMAGIC_FIX & 524288) OpexInstallAirOrigins();
  if (OPMAGIC_FIX & 262144) {
    require("air_opmagic_generated.nut");
    ::OpexAirThroughputStep = OpexAirThroughputStepDemand;
  }
  if ((OPMAGIC_FIX & 131072) && ROAD_BUS_NATIVE_SITES) {
    ::OpexBusPaxScan <- OpexRoadSoloPaxCandidates;
    ::OpexRoadSoloPaxCandidates = OpexBusPaxIndexed;
  }
  if (OPMAGIC_FIX & 65536) ::OpexAirportFeederRoadReachable = OpexAirportFeederRoadReachableIndexed;
  if (OPMAGIC_FIX & 32768) {
    ::OpexWaterFindConnection = OpexWaterFindIndexed;
    ::OpexAsyncWaterFindConnection = OpexAsyncWaterFindIndexed;
  }
  if (OPMAGIC_FIX & 16384) ::OpexRoadBfsPath = OpexRoadBfsBounded;
  // Bits 27 et 28 hors du defaut : un seul test, comme avant l'ajout du parcours en anneau.
  const OPMAGIC_ROAD_OR_RING = 402653184; // (1 << 27) | (1 << 28)
  if (OPMAGIC_FIX & OPMAGIC_ROAD_OR_RING) {
    if (OPMAGIC_FIX & 134217728) {
      ::OpexRoadBfsLocal <- OpexRoadBfsPath;
      ::OpexRoadBfsPath = OpexRoadBfsByArea;
    }
    if (OPMAGIC_FIX & 268435456) {
      require("opmagic_station_generated.nut");
      // Garder l'enveloppe voyageurs deja installee et ne remplacer que son parcours.
      ::OpexRailPassengerSitePlansDirect = OpexRailPassengerSitePlansDirectRing;
    }
  }
}

/* Apres rail_pax_marginal_first : les enveloppes reprennent les fonctions
 * deja liees. Bits 1 et 2 de l'ancien rail_service_rating, figes le 20/12 (lot 15). */
function OpexLoadRailServiceRating()
{
  require("rail_service_rating.nut");
}

/* Seule la revue des voitures utilise la longueur libre de l'evitement. */
function OpexLoadRailSidingFull()
{
  require("rail_siding_full.nut");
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
  if (RAIL_PAX_CROWD || owner._v284State.crowdParked == null) return;
  require("rail_pax_crowd.nut");
  OpexCrowdReturn(owner);
}

/* TRACEUR-OUVRAGES : a 0, ni module ni substitution ; OpexV284Trace reste celui
 * de task_v284.nut. */
function OpexLoadRailTraceStructure()
{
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
  /* 65535 = bits 1 a 32768. 8, 16, 64, 1024, 2048, 4096, 8192, 16384 et 32768 restent hors du defaut. */
  local active = (mask == 935 || (mask >= 0 && mask <= 65535)) ? mask : 935;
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
  }
}

function OpexLoadOpsLean()
{
  local mask = OpexGetSetting("ops_lean");
  // Defaut : les dix premiers bits, 4096 et 16384.
  if (mask < 0 || mask > 4095) {
    // Jusqu'a 8191, le chemin de master ; le bit 8192 est reserve a une autre branche.
    if (mask < 0 || mask > 8191) {
      // Hors bornes : le defaut et ses deux modules. Garder le else : au defaut, memes opcodes
      // que le chargeur joue par les portes de tenue (test_air_supply_bound).
      if (mask < 0 || mask > 32767) {
        mask = 21503;
        require("rail_band.nut");
        require("air_supply_bound.nut");
      }
      else {
        if (mask & 4096) require("rail_band.nut");
        if (mask & 16384) require("air_supply_bound.nut");
      }
    }
    else require("rail_band.nut");
  }
  OPS_LEAN = mask;
  if (mask) require("ops_lean.nut");
}

/* Apres air_mail_planes.nut et air_replacement.nut, dont il enveloppe le pas quotidien et la vente
 * d'un avion. A zero, ni module ni substitution. */
function OpexLoadAirHangarOrders()
{
  AIR_HANGAR_ORDERS = OpexGetSetting("air_hangar_orders") == 1 ? 1 : 0;
  if (AIR_HANGAR_ORDERS) require("air_hangar_orders.nut");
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
