// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* OpexAI -- une IA qui traite les opcodes comme une ressource de jeu.
 *
 * Le budget du VM est un debit non reportable : le calcul disponible doit etre alloue aux
 * projets et a leur execution. Les scores de profit, capital et opcodes sont des heuristiques ;
 * leur hausse ne prouve pas une hausse du profit economique mesure en partie.
 *
 * Le catalogue et les generateurs alimentent le portefeuille multimodal ; les modeles
 * estiment les projets, le portefeuille les classe et les taches executent les constructions.
 * L'orchestrateur partage le temps entre intentions, travailleurs et file de maintenance.
 * Chaque mode fournit ses propres constructeurs au portefeuille commun.
 *
 * Instrumentation : les harnais capturent AILog.Info avec le niveau de journal approprie.
 * Les panneaux restent un canal distinct, limite a 31 caracteres par AISign.BuildSign.
 */

require("globals_pre.nut");
require("difficulty.nut");

/* Delai historique de l'expansion rail, sans duree calibree
 * pour chaque taille de reseau. Ce n'est pas une constante du calendrier du jeu. */
const RAIL_EXPAND_TIMEOUT_DAYS = 120;
/* Meme enveloppe locale que les signaux d'approche rail
 * (builder_rail.nut::OpexPlacePathApproachSignal, maxDistance=8). L'expansion ne deroute donc
 * une rame vers le depot qu'une fois entree dans cette zone locale. */
const RAIL_EXPAND_APPROACH_TILES = 8;

require("budget.nut");
require("catalog.nut");
require("economy.nut");
require("spatial.nut");
require("terrain_map.nut");
require("water_graph.nut");
require("candidates.nut");
require("rail_long_goods.nut");
require("candidates_sliced.nut");
require("tension.nut");
require("projects.nut");
require("rail_path/min_queue.nut");
require("rail_path/rail_path.nut");
require("builder_rail.nut");
require("rail_directional_build.nut");
require("builder_air.nut");
require("builder_water.nut");
require("builder_road.nut");
require("road_bus_astar.nut");
require("road_distributed_catchment.nut");
require("road_freight_fleet.nut");
require("opcode_exact.nut");
require("globals_post.nut");

/* Filet physique : deux gares reellement posees trop pres l'une de l'autre partagent leur bassin
 * de desserte, MEME si ce sont deux villes/industries differentes. Un rayon de couverture de gare
 * "petite" standard est ~4 tuiles ; MIN_SEPARATION couvre le double (dos-a-dos) plus une marge.
 * Cette limite a ete reduite de 15 a 10. Les rejets les plus frequents de _tooClose
 * concernaient la MEME origine deja servie, a moins de 5 cases (ORIGIN_SEPARATION
 * ci-dessous traite ce cas). Parmi les autres rejets, certains ecartaient
 * une ville VOISINE mais DIFFERENTE -- un faux positif du au seuil de 15, bien au-dela de tout
 * recouvrement de bassin plausible. Les panneaux GT et GN distinguent les deux cas.
 * Cette distance ne sert que de valeur de repli.
 * rail_pax_hub bit 2 remplace ce repli historique au chargement, pour tous
 * les controles rail, sans branche de plus dans les boucles de paires. */
MIN_SEPARATION <- 10;

/* Identite d'origine : candidate.src/dst est TOUJOURS la tuile exacte du catalogue (ville ou
 * industrie), stable d'une annee sur l'autre -- une reutilisation reelle de la MEME origine tombe
 * donc a distance 0 quel que soit l'endroit ou la gare a fini par etre posee (jusqu'a
 * STATION_SEARCH_RADIUS = 30 tuiles plus loin, builder_rail.nut). C'est la vraie protection
 * "pas de second raccordement sur une extremite deja servie" -- MIN_SEPARATION comparait a tort
 * l'origine du candidat a la gare BATIE d'une ligne existante, un proxy bruite par cet ecart de
 * recherche. La marge de 3 est une precaution historique, sans calibration citee par
 * une mesure. Le test d'identite reste la protection principale. */
const LEGACY_ORIGIN_SEPARATION = 3;
ORIGIN_SEPARATION <- LEGACY_ORIGIN_SEPARATION;

/* La marge de pose ajoutait 3000 tours du script aux boucles non rail (travailleurs
 * de planification et tranches de plan AIR). Le rail utilise OPEX_TICK_NEVER pour
 * laisser son propre budget d'iterations ou d'opcodes borner la boucle.
 * Le delai inclut le temps passe a poser les ouvrages.
 * Origine de la valeur : une "fenetre de temps accordee a une
 * tentative, en plus du budget d'iterations", ou "la marge couvre la pose elle-meme",
 * a cote d'un debit estime de 3,7 iterations A* par tick. Aucun calcul de 3000 n'est
 * cite pour cette marge : valeur historique. L'unite est le
 * tour du script (AIController.GetTick), ni le jour ni le tick du jeu. Une autre valeur
 * deplacerait des echeances, donc des parties : pas sans porte. */
const BUILD_TICK_MARGIN = 3000;

/* Gain absolu minimal avant de rejouer la generation : seuil historique de 50 000 livres,
 * sans mesure de la rentabilite du calcul.
 * Il ne se deduit actuellement ni du capital d'un projet ni du budget d'opcodes. */
const PORTFOLIO_REFRESH_MIN_GAIN = 50000;

/* Ligne fret morte (2026-08-28) : une industrie source qui ferme NE garantit PAS l'effondrement --
 * la gare peut recuperer une industrie voisine du meme cargo et rester
 * rentable malgre srcAlive=0. Le diagnostic se fie donc a la performance REELLE
 * (revenus et profits des vehicules), jamais a srcAlive seul, ET exige DEUX annees CONSECUTIVES
 * de confirmation pour exclure un accroc transitoire -- cf. OpexAI::_reportLines. */
const DEAD_STREAK_THRESHOLD = 2;
/* Duree maximale de la phase de ferraillage. Au-dela, la ligne est retiree meme s'il reste des
 * vehicules injoignables : mieux vaut abandonner quelques camions que garder a vie une ligne qui
 * paie son exploitation et bloque ses origines pour de nouveaux candidats. Deux ans laissent
 * largement le temps a un vehicule sain de rejoindre son depot. */
const SCRAP_TIMEOUT_YEARS = 2;

class OpexAI extends AIController {
  _budget = null;
  _catalog = null;
  _startTick = 0;
  _lines = null;        // [{stationA, stationB, cargo, predicted, iterations, trains, lineId, ...
                         //   deadStreak, scrapping, scrapVehicles (lignes des differents modes, cf.
                         //   _reportLines / _scrapDeadLines)}]
  /* Lignes brutes de Save : aucune lecture du monde dans Load(), la reconciliation attend Start(). */
  _pendingLines = null;
  /* Les definitions OpexAI:: initialisent ces slots. Start selectionne les
   * chemins AIR une fois, avec le this et la suspension NoAI ordinaires. */
  _tryBuildFleetProject = null;
  _reconcileAfterLoad = null;
  _airSaveBase = null;
  /* Paires qui ont rendu ABND : table indexee par cle chaine, donc test O(1), et volontairement
   * petite (quelques abandons par partie) plutot qu'un historique de toutes les tentatives. */
  _abandonedPairs = null;
  _abandonCounts = null;
  _airBuilt = false;
  _waterBuilt = false;
  /* Ordonnanceur permanent : une tache utile et due par tour de file. dueCycle reporte le
   * travail inutile a un tour futur ; le calendrier du jeu ne reordonne jamais la file. */
  _taskQueue = null;
  _reloadTaskDue = null; // Les dernieres taches sont creees par Start, apres Load.
  _failedTasks = null; // Task names quarantined after a dispatch error.
  _opcodeScrapIdle = null; // Inconnu au chargement, invalide avant rapport ou retrait.
  _guardActiveTask = null; // Transient dispatch frame observed by Save.
  _rebuildCatalogProjects = null;
  Save = null;
  _taskCursor = 0;
  _taskCycle = 0;
  _ranked = null;
  _projects = null;
  /* compteurs annuels de selection paresseuse sous DECISION_LOG. */
  _lazyPubsYear = 0;
  _lazyDeferredYear = 0;
  _lazyMaterializedYear = 0;
  _generationStage = 0;
  _generationStageMonth = -1;
  _lastFreightCargo = -1;
  _bootstrapFreightCargo = -1;
  _loadedFromSave = false;
  _saveProjection = null;       // {line -> copie serialisable}, voir _refreshSaveProjection
  _saveProjectionPrev = null;   // derniere projection avant invalidation complete (secours de Save)
  _saveProjectionMonth = -1;
  _reportBefore = null; // Image avant bilan, valable seulement sur la pile du rapport.
  _recomputeEpochBounds = false;
  /* Transaction asynchrone d'expansion rail : le train roule vers son depot pendant que la
   * boucle principale continue par pas de dix jours. Jamais de Sleep bloquant dans la tache. */
  _railExpansion = null;
  _coachRecovery = false; // Transaction chargee a terminer meme si le reglage change.
  _trainGrowthState = null; // entiers/identites uniquement ; transaction et cadence hors projection.
  _railLongV2Pending = null; // transaction d'agrandissement A/B, persistee meme option coupee.
  _loadedLongGoodsState = null; // donnees brutes de Load, consommees apres lecture des reglages.
  /* Recherche A* ferroviaire reprise d'un tour de file a l'autre. Meme
   * patron que _railExpansion : l'etat vit ici, il est repris en TETE de _runNextTask, et on
   * termine en remettant _railSearch = null. Le pathfinder lui-meme est dans state.pathfinder. */
  _railSearch = null;
  _doubleGrowV2State = null; // Recherche secondaire A* opt-in, transitoire et preemptable.
  _railLoopState = null; // RAIL-LOOP : recherche/armement transitoire, hors slot _railSearch.
  /* etat des slots reinitialise au demarrage et au rechargement (une recherche). */
  _railSearchSlots = null;
  _railSearchSlotIndex = 0;
  /* orchestrateur a double registre (intentions reactives et registre d'execution). */
  _reactiveQueue = null;
  _activeWorker = null;
  _po01cJob = null;
  _po01cPending = false;
  _lastAsyncGenerationTick = -1;
  /* Bit 4 : demande de republication en cours, et sa date. Transitoire. */
  _waitingForRailPublication = false;
  _railRepublishStartDate = -1;
  _asyncLineSnapshot = null;
  _railWorkerSteppedThisTick = false;
  /* table des traces rail prets valides par les workers, indexee par pairKey.
   * Transitoire / reconstructible : initialisee a {}, jamais persistee dans Save(). */
  _railReadyStock = null;
  /* table des paires en retrait temporaire (cooldown), indexee par pairKey.
   * Transitoire / reconstructible : initialisee a {}, jamais persistee dans Save(). */
  _railStockCooldown = null;
  /* Preparation rail de l'annee AIR : liste de candidats et mois de generation.
   * Non sauvegardes. Reconstructibles au prochain passage projects si le reglage est arme.
   * MinAirCap : -1 = aucun plan AIR vivant au dernier scan (fin de passe). */
  _rankedRailPrepCandidates = null;
  _railPrepRankingMonth = -1;
  _railPrepOnHold = false;
  _railPrepYieldLogged = false;
  _cheapestLiveAirCapitalGBP = -1;
  /* seuil de score grossier pour le worker rail (score du dernier projet finance
   * lors de la derniere selection non vide). Memoire transitoire, reinitialisee a 0 au chargement. */
  _railStockLastFundedScore = 0.0;
  _railStockLastFundedDate = -1;
  /* sonde passive d'exposition eau, jamais sauvegardee. */
  _waterExposureState = null;
  /* 11.6 : _railSearch contient un pathfinder vivant. Il n'est pas serialise ;
   * Save/Load conserve sa presence pour forcer une reconstruction propre du portefeuille. */
  _reloadDroppedRailSearch = false;
  /* Le diagnostic mono-bus (_roadDiag, _reportRoad, echantillon trimestriel RQ/RE/RI) a ete retire
   * le 2026-08-29 : il servait a trouver pourquoi UNE liaison ne chargeait rien, la reponse est
   * connue et documentee (builder_road.nut), et les lignes routieres rejoignent desormais _lines,
   * donc _reportLines les mesure comme les autres avec OY/OZ/OU/OO. */
  /* Identite stable des lignes pour les panneaux (2026-08-28) : this._lines.len() n'est plus un
   * identifiant valide des que _scrapDeadLines peut retirer un element -- Array.remove() DECALE
   * tous les indices suivants, donc un panneau IA|5|... loggue une annee peut, apres un retrait,
   * pointer sur une ligne totalement differente l'annee suivante (collision mesuree sur la
   * premiere execution : l'indice 5 melangeait une ligne fret morte 1977-1979 et une ligne saine
   * qui avait glisse dans ce slot). _nextLineId ne recule jamais, contrairement a _lines.len(). */
  _nextLineId = 0;
  _lastCatalogMonth = -1;
  _lastReportYear = -1;
  _lastPassengerTraceYear = -1;
  _lastPassengerTraceFlushYear = -1;
  /* dernier compte cumulatif publie, pour ne journaliser que le delta annuel. */
  _portfolioRefreshProbeLastChecks = 0;
  _portfolioRefreshProbeLastGainOk = 0;
  _portfolioRefreshProbeLastDoubleOk = 0;
  _portfolioRefreshProbeLastDoubleOnly = 0;
  _portfolioRefreshProbeLastRefreshOps = 0;
  _portfolioRefreshProbeLastRefreshCount = 0;
  _lastRepayMonth = -1;
  /* mois du dernier passage statue, persiste pour eviter une seconde passe apres Load. */
  _lastStatueMonth = -1;
  /* PUB-CAMPAGNE : mois persiste si la passe est achevee. Le travail decoupe reste
   * transitoire : Save ecrit -1 pour une passe en cours afin de la reprendre apres Load. */
  _pubCampaignMonth = -1;
  _pubCampaignWork = null;
  /* mois du dernier rafraichissement aerien actif, persiste comme la cadence des statues. */
  _lastAirRenewalReviewMonth = -1;
  /* annee du dernier essai infructueux de pose du QG (au plus une fois par an). */
  _lastHeadquartersAttemptYear = -1;
  /* cadence/observations/transaction persistantes ; cache reconstructible. */
  _v257Cursor = 0;
  _v257State = null;
  _v257Pending = null;
  _v257PendingLine = null; // reference vivante, reliee par lineId apres Load.
  _v257Cache = null;
  _v257CatalogRef = null;
  _v257EngineRevision = -1;
  _v257PriorityRemaining = 0;
  /* cadence mensuelle, villes ciblees, villes dont le creneau a deja ete journalise. */
  _lastRightsCheckMonth = -1;
  _rightsTargetsByTown = null;  // Initialise au niveau 2 seulement, y compris avant le premier achat.
  _freedRightsTowns = {};
  /* renouvellement des ponts */
  _knownBridgeCount = -1;
  _bridgeReviewQueue = null;
  _bridgeQueueIndex = 0;
  _lastBridgeReviewMonth = -1;
  /* debit de recherche A* rail opportuniste et instrumentation passive.
   * 2000 est l'amorce historique de l'estimation, avant la premiere tranche mesuree ;
   * la distribution des couts avant la premiere tranche reste inconnue. */
  _estimatedRailSliceOps = 2000;
  _lastSearchSampleDate = -1;
  _railIterationsThisYear = 0;
  _railSlicesThisYear = 0;
  _railSearchDaysThisYear = 0;
  /* une ouverture d'industrie ou fondation de ville rend le catalogue ET le
   * portefeuille derive perimes. dueCycle = 0 ne suffit pas : catalog peut deja
   * avoir tourne ce mois-ci et sortir par son garde de cadence. */
  _portfolioInvalidated = false;
  /* etat plat, coalescable et serialisable de ce qui est devenu stale.
   * Il est strictement observatoire dans cette tranche : `_runNextTask` ne le lit
   * jamais pour choisir ou eviter un travail. */
  _staleness = null;
  _taskSlackLedger = null;
  _monthlyTaskLoadLedger = null;
  _taskLoadMonth = -1;
  _layerOpportunityLedger = null;
  _taskAdmissionLedger = null;
  /* accumulateur unique (pas par categorie) -- separe la tranche A* nette de la tache de
   * file executee dans la meme passe de _runNextTask. Les trois champs _lastRailSlice* sont un
   * scratch REMIS A -1/0 a chaque passe, lu par le wrapper juste apres _runNextTask(). */
  _railSliceCostLedger = null;
  _lastRailSliceOps = -1;
  _lastRailSliceIterations = 0;
  _lastRailSliceFinished = false;
  _lastDispatchedTaskName = "idle";
  /* scratch de la SEULE tranche A* pour la passe courante -- meme patron que
   * _lastRailSlice* : sentinelle -1 = aucune tranche cette passe, remise a chaque entree dans
   * _runNextTask, lue par _runNextTaskWithSlackLedger juste apres son retour. Independant des
   * champs _lastRailSlice* ci-dessus (reglages differents, duree de vie identique). */
  _passRailSliceDays = -1;
  _passRailSliceTicks = -1;
  _passRailSliceOps = -1;
  /* accumulateur annuel, cle = "<nom de tache>|slice" ou "<nom de tache>|noslice". */
  _passDurationLedger = null;
  /* pile de frames observatoires (selection de tache). Jamais sauvegardee. */
  _schedIdlePeekTask = null;
  _schedIdlePredReason = null;
  _schedIdlePredClass = null;
  _schedIdlePreVehCount = 0;
  _schedIdlePreLinesCount = 0;
  _schedIdlePreLoan = 0;
  _schedIdlePreRailSearch = null;
  _schedIdlePreActiveWorker = null;
  _schedIdlePreProjects = null;
  _schedIdlePreBestLen = 0;
  _schedIdlePreHadAbandons = false;
  _airRebuildBeforeDispatch = null;
  _schedIdlePreDate = -1;
  _schedIdlePreTick = -1;
  _schedIdleLastWorkDate = null;
  _schedIdleLastWorkTick = null;
  _schedIdleProjectsLastDate = -1;
  _schedIdleProjectsLastTick = -1;
  _schedIdleSinceProjectsSel = 0;
  _schedIdleSinceProjectsWork = 0;
  /* observatoire du cycle de vie du portefeuille post-build (sous probe_scheduler). */
  _buildTraceSequence = 0;
  _buildsAwaitingRefill = null;
  _capitalBeforeDispatchPounds = 0;
  _candidateGroupsBeforeDispatch = 0;
  _catalogReasonBeforeDispatch = null;
  /* observatoire de reconciliation des passages projects (sous probe_scheduler). */
  _projectPassSequence = 0;
  _tasksSinceProjectPass = null;
  _lastFundedProjectCount = -1;
  _lastProjectCapitalPounds = -1;
  /* observatoire pre-planification A* rail et reliquat d'attente (sous probe_scheduler). */
  _refillTraceActive = false;
  _refillTraceBuildId = -1;
  _refillUnusedOps = 0;
  _refillUsedOps = 0;
  _refillDispatchCount = 0;
  _railSearchTraceSequence = 0;
  _activeRailSearchTrace = null;
  _lastTrackedRailSearch = null;
  /* Meme hypothese de budget initial que OPS_PER_TICK (budget.nut), sans lecture moteur. */
  _schedIdlePreMarkLeft = 10000;
  /* deux accumulateurs annuels distincts : une ligne par tentative et la vue par passe. */
  _resourceScarcityLedger = null;
  _resourceScarcityRegime = "cash";
  /* cache mensuel des refus de tresorerie et memoire du dernier mois de releve tresorerie. */
  _treasuryRefusalCache = null;
  _lastTreasurySampleMonth = null;
  _lastCadenceDate = null;
  _lastCadenceTick = null;
  _lastCadenceCycle = null;
  _fundableSinceByProject = null;
  _startYear = -1;
  /* Dates de chantiers et de passes lues dans la sauvegarde, restaurees par _reconcileAfterLoad(). */
  _loadedBuildDates = null;
  _loadedBuildPassDates = null;
  /* appliques par _reconcileAfterLoad seulement au niveau 2. */
  _loadedRightsTargets = null;
  _loadedFreedTowns = null;
  /* ponts et queue recharges */
  _loadedBridgeCount = null;
  _loadedBridgeQueueIndex = null;
  _loadedBridgeQueue = null;
  /* Retraites unitaires, consommees par la tache de rebut dediee. */
  _vehiclesToRetire = null;
  /* suivi des annees consecutives de deficit par vehicule */
  _unprofitableStreaks = null;
  /* ensemble coalesce par ligne, consomme par une seule micro-tache. */
  _signalRepairLines = null;
  /* meme schema, reparation de raccord au lieu de pose PBS. */
  _junctionRepairLines = null;
  _activeSubsidies = null;
  /* drapeau pose par _markPairAbandoned dans _tryBuildProjects, lu en fin de passe
   * pour declencher la reelection incrementale sans dependre de DECISION_LOG. */
  _hadAbandonsThisPass = false;
  /* Consommes par _c63RecordPassAndProbe : sonde empty_probe a la transition
   * non-vide->vide ou une fois par mois, pas a chaque passe vide. */
  _lastBestCount = -1;
  _lastEmptyProbeMonth = -1;
  /* Revisions reelles du vivier pilotees par les invalidations */
  _layerRevisions = null;
  _acknowledgedLayerRevisions = null;
  _revisionsUsedByMode = null;
  _revisionSumByMode = null;
  _lastFullRegenYear = -1;
  _regenerateAfterLoad = false;
  /* cache reconstructible townId -> etat slot/possession Opex.
   * Non serialise : apres Load, les villes sont resondees. */
  _watchedAirportSlots = null;

  constructor()
  {
    // OpenTTD 15.3 renouvelle le budget de la VM avant Load puis avant Start.
    OpexConfigureEndB();
    this._failedTasks = {};
    this._rebuildCatalogProjects = this._rebuildProjects;
    this._lastBestCount = -1;
    this._lastEmptyProbeMonth = -1;
    this._layerRevisions = {
      towns = 0,
      industries = 0,
      lines = 0,
      engines = { rail = 0, road = 0, air = 0, water = 0 }
    };
    this._acknowledgedLayerRevisions = {
      towns = 0,
      industries = 0,
      lines = 0,
      engines = { rail = 0, road = 0, air = 0, water = 0 }
    };
    this._revisionsUsedByMode = {};
    this._revisionSumByMode = {};
    this._lastFullRegenYear = -1;
    this._regenerateAfterLoad = false;
    this._watchedAirportSlots = {};
    this._budget = OpexBudget();
    this._catalog = OpexCatalog();
    this._lines = [];
    this._pendingLines = null;
    this._abandonedPairs = {};
    this._abandonCounts = {};
    this._vehiclesToRetire = {};
    this._unprofitableStreaks = {};
    /* Avant Start(), vider les caches sans avancer l'epoque geometrique,
     * comme avant le chargement des anciens interrupteurs de l'aerien. */
    OpexAirResetSiteCache(false);
    this._activeSubsidies = {};
    this._railReadyStock = {};
    this._railStockCooldown = {};
    this._railStockLastFundedScore = 0.0;
    this._railStockLastFundedDate = -1;
    this._rankedRailPrepCandidates = null;
    this._railPrepRankingMonth = -1;
    this._railPrepOnHold = false;
    this._railPrepYieldLogged = false;
    this._cheapestLiveAirCapitalGBP = -1;
    this._signalRepairLines = {};
    this._junctionRepairLines = {};
    this._staleness = {
      catalog = { cargos = false, towns = false, industries = false, rail = false,
                  road = false, air = false, water = false },
      candidates = { rail = false, road = false, air = false, water = false },
      portfolio = false, selection = false,
      reasons = {}, towns = {}, industries = {}, engines = {}, engineModes = {}, events = 0,
      topBefore = "none", topBeforeCaptured = false,
      revisions = {
        catalog = { cargos = 0, towns = 0, industries = 0, rail = 0, road = 0, air = 0, water = 0 },
        candidates = { rail = 0, road = 0, air = 0, water = 0 }, portfolio = 0, selection = 0,
      },
      acknowledged = {
        catalog = { cargos = 0, towns = 0, industries = 0, rail = 0, road = 0, air = 0, water = 0 },
        candidates = { rail = 0, road = 0, air = 0, water = 0 }, portfolio = 0, selection = 0,
      },
      /* horodatage du premier salissement coalesce de catalog.water. Les revisions
       * restent l'autorite ; ces deux scalaires ne servent qu'a mesurer sa fraicheur. */
      waterCatalogDirtyDate = -1, waterCatalogDirtyTick = -1,
      dirtySince = {
        catalog = { cargos = -1, towns = -1, industries = -1, rail = -1, road = -1, air = -1, water = -1 },
        candidates = { rail = -1, road = -1, air = -1, water = -1 }, portfolio = -1, selection = -1,
      },
    };
    this._taskSlackLedger = {};
    this._layerOpportunityLedger = {};
    this._taskAdmissionLedger = {};
    this._passDurationLedger = {};
    this._lastCadenceDate = -1;
    this._lastCadenceTick = -1;
    this._lastCadenceCycle = -1;
    this._fundableSinceByProject = {};
    this._generationStage = 0;
    this._generationStageMonth = -1;
    this._lastFreightCargo = -1;
    this._bootstrapFreightCargo = -1;
    this._loadedFromSave = false;
    this._recomputeEpochBounds = false;
    this._reactiveQueue = OpexReactiveQueue();
    this._activeWorker = null;
    /* Priorite : donnees et stop-loss, croissance des flottes existantes avant nouveaux projets,
     * portefeuille multimodal ROI, dette. */
    this._taskQueue = [
      { name = "catalog", dueCycle = 0, enabled = true },
      /* Slots historiques conserves pour la compatibilite du taskCursor numerique des sauvegardes.
       * Ils restent toujours desactives et n'ont plus de dispatcher. */
      { name = "reserved_water", externalName = "c41_water", dueCycle = 2147483647, enabled = false },
      { name = "reserved_road", externalName = "c41_road", dueCycle = 2147483647, enabled = false },
      /* ne travaille qu'une ligne rail explicitement signalee par VehicleLost. */
      { name = "repair_rail_signals", externalName = "c41_rail_signals", dueCycle = 2147483647, enabled = false },
      /* idem, reparation de raccord au lieu de pose PBS. */
      { name = "repair_rail_junction", externalName = "c41_rail_junction", dueCycle = 2147483647, enabled = false },
      { name = "report", dueCycle = 0, enabled = true },
      { name = "scrap", dueCycle = 0, enabled = true },
      { name = "air", dueCycle = 0, enabled = true },
      { name = "air_fleet", dueCycle = 0, enabled = true },
      { name = "projects", dueCycle = 0, enabled = true },
      { name = "expand", dueCycle = 0, enabled = true },
      { name = "refleet", dueCycle = 0, enabled = true },
      /* Reserved inert slot: preserve numeric taskCursor from legacy saves. No dispatcher. */
      { name = "town_growth", dueCycle = 2147483647, enabled = false },
      { name = "repay", dueCycle = 0, enabled = true },
    ];
    OpexLoadCatalogRegenSettings();
  }

  Start = null;
  function Load(version, data);
  function _tooClose(candidate);
  function _tryAttachSharedDest(candidate);
  function _tryBuildProjects(year);
  function _ensureSelection();
  function _logAirLazySelect(year);
  function _stampProjectsFinanceable(capital = null, isProjectsTurn = false);
  function _markTownGrowthRejected(townId);
  function _runNextTask();
  _runNextTaskWithSlackLedger = null;
  function _logAnnualSlackLedger(year);
  function _recordStaleLayerOpportunity(slackLeft);
  function _logLayerOpportunityLedger(year);
  function _logTaskAdmissionLedger(year);
  function _recordRailSliceOpsLedger(netOps, taskOps, iterDelta, done);
  function _logRailSliceOpsLedger(year);
  function _recordPassClockLedger(key, days, ticks, ops, sliceDays, sliceTicks, sliceOps);
  function _logPassClockLedger(year);
  function _schedIdleEnsure();
  function _schedIdlePreDispatch();
  function _schedIdlePostDispatch(taskName, ran, ops, days, ticks);
  function _probeOnRailSearchStart(kind, cand, budget);
  function _probeOnRailSearchEnd(state, outcome, result);
  function _recordCapitalScarcityPass(best, builtRanks, attemptedRanks, passDiscards);
  function _logCapitalScarcityLedger(year);
  function _logAnnualVehicleOrders(year);
  function _recordDiscountBuildPass(year, projects, builtProjects);
  function _reportYear(year, ranked);
  function _reportLines(year);
  function _reportAirPoolCandidates(year);
  _scrapDeadLines = null;
  function _scrapRetiredVehicles(year);
  function _tryBuildCompanyHq(year);
  function _purgeUnprofitableStreaks();
  _triggerScrapLine = null;
  function _refleetRoadLines(year);
  function _refleetCrashedWaterLines(year);
  _resizeAirFleets = null;
  function _expandRailLines(year);
  function _continueRailExpansion();
  function _startRailSearch(candidate, alternativeRatio, hardCap, projectIndex);
  function _continueRailSearch();
  function _consumeRailSearch(year);
  function _recordRailAttempt(candidate, result, posPacked, year, railPlan = null);
  function _startRailUpgradeSearch(line, prep);
  function _consumeRailUpgrade();
  function _initRailSearchSlots();
  function _findLineById(lineId);
  function _processEvents();
  function _markDirty(reason, catalogLayers = null, candidateLayers = null,
                      portfolio = false, selection = false, affectedKind = null, affectedId = -1,
                      affectedMode = null, targetedRelevant = true);
  function _logStalenessRefresh(reason);
  function _markPairAbandoned(key);
  function _pruneAbandonedPairs(now);
  function _purgeSubsidyFromProjects(subId);
  _onVehicleCrashed = null;
  function _onVehicleAutoreplaced(event);
  function _onVehicleUnprofitable(event);
  function _onIndustryClose(event);
  function _onSubsidyOffer(event);
  function _onSubsidyOfferExpired(event);
  function _onSubsidyAwarded(event);
  function _onSubsidyExpired(event);
  function _onVehicleLost(event);
  function _onIndustryOpen(event);
  function _onTownFounded(event);
  function _onEngineAvailable(event);
  function _onStationFirstVehicle(event);
  function _probeAirSlotOnPass();
  function _dispatchCatalog(task, year);
  function _handleTaskError(task, error);
  function _continueAirCatalogPhase(task, year);
  function _dispatchAirCatalogPhase(task, year);
  function _dispatchLostRailSignalRepair(task, year);
  function _dispatchLostRailJunctionHeal(task, year);
  function _dispatchReport(task, year);
  function _dispatchScrap(task, year);
  function _dispatchAir(task, year);
  function _dispatchAirFleet(task, year);
  function _dispatchProjects(task, year);
  function _dispatchExpand(task, year);
  function _dispatchRefleet(task, year);
  function _dispatchRepay(task, year);
  function _dispatchTownStatue(task, year);
  _dispatchAirFleetRenew = null;
  function _locoReplaceReactiveStep();
  function _locoReplaceReviewLine(line, state, date, force);
  function _locoReplaceStep();
  function _dispatchExclusiveRights(task, year);
  function _dispatchPubCampaign(task, year);
  function _bridgeRenewScanTypes();
  function _bridgeRenewStepQueue() { return true; } // consume a restored intention even when disabled
  function _bridgeRenewEvalAndBuild(item);
  function _recordLayerRegenMetric(kind, ops, days, year, reason = "unknown");
  function _recordAvoidedLayerRegen(year);
  function _bumpLayerRevision(layer, isEvent = false);
  function _getLayerRevision(layer);
  function _getModeLayerDeps(mode);
  function _modeNeedsRegen(mode);
  function _anyLayerChanged();
  function _acknowledgeAllLayers();
  function _doFullLayerRegen(reason, year);
  function _modeRegenTargets();
  function _doTargetedModeRegen(modes, reason, year);
  function _saveLayerRevisions();
  function _loadLayerRevisions(data);
  function _runLayerRegenSelfTest();
  function _runOrchestratorTick();
  function _stepWaterExposureSlack();
  function _logWaterExposureYear();
  function _nextWaterExposureQuery(job);
  function _finishWaterExposureQuery(job, result, reason, cdist);
  function _stepWaterExposure();
  function _runBackgroundQueue();
  function _dispatchReactiveIntention(intention);
  function _enqueueReactive(key, kind, payload);
  function _popReactive();
  function _hasReactiveIntentions();
  function _clearReactiveQueue();
  function _runReactiveQueueSelfTest();
  function _advanceRailSearchSliceWithLedgers();
  function _enqueueEntityRefresh(modes, entityKind = null, entityId = -1, buildAfter = false,
                             reason = "event");
  function _refillRailFromAirHubs();
  function _refreshModeCatalogNow(mode);
  function _injectSubsidyCandidate(subId);
  function _removeExpiredSubsidy(subId);
  function _watchAirSlotTransitions();
  function enqueue(key, kind, payload);
  function pop();
  function _advanceRailSearchThroughput(maxSlices = -1);
  function _trackRailSearchDays(now);
  function _logAnnualRailSearchOps(year);
  function _startRailStockSearch(candidate, isRepair = false, repairReason = null, coarseScore = null);
  function _handleRailStockSearchTimeout();
  function _handleRailStockSearchCompleted();
  function _revalidateRailStockPlan(candidate, plan);
  function _cheapestLivingAirCap();
  function _airYearPrepAirFundable();
  function _airYearPrepCheapFundable();
  function _airYearPrepCashBelowAir();
  function _railSearchIsAirYearPrep();
  function _airYearPrepTrigger();
  function _airYearPrepRememberStock();
  function _airYearPrepDropStock(candidate, reason, ops, ticks);
  function _airYearPrepOnPassStart();
  function _airYearPrepAfterPass();
  function _airYearPrepMaybeCatalog();
  function _tryStartAirYearRailPrep();
}

/* modules extraits de main.nut, requis APRES la classe OpexAI. */
require("capital.nut");
require("events.nut");
require("event_handlers.nut");
require("ledgers.nut");
require("lines.nut");
require("orchestrator.nut");
require("candidates_async.nut");
require("async_regen.nut");
require("persist.nut");
require("probes.nut");
require("probe_estimator_scores.nut");
require("rivals_observer.nut");
require("probe_orphan_assets.nut");
require("scheduler.nut");
require("scheduler_tasks.nut");
require("settings.nut");
require("task_air.nut");
require("task_projects.nut");
require("task_rail.nut");
require("rail_pair_geometry.nut");
require("rail_sidings_geometry.nut");
require("rail_siding_shape.nut");
require("rail_sidings_runtime.nut");
require("rail_sidings_expand.nut");
require("rail_air_year_prep.nut");
require("task_report.nut");
require("rail_line_health.nut");
require("task_road.nut");
require("task_terrain.nut");
require("task_water.nut");
require("task_town_statue.nut");
require("task_air_fleet_renew.nut");
require("task_rail_loco_replace.nut");
require("rail_coach_review.nut");
require("rail_loco_swap.nut");
require("mode_prio.nut");
require("air_mail_planes.nut");
require("task_rail_freight_grow.nut");
require("rail_net_probe.nut");
require("task_rail_long_extension.nut");
require("task_rail_long_fleet.nut");
require("double_grow_geometry.nut");
require("rail_loop.nut");
require("rail_loop_resume.nut");
require("rail_double_link.nut");
require("rail_fill.nut");
require("rail_densify.nut");
require("task_exclusive_rights.nut");
require("task_pub_campaign.nut");
OpexLoadBridgeRenew();
require("air_replacement.nut");
require("probe_rail_abandon_autopsy.nut");
require("probe_terrain_blocks.nut");
require("selftests.nut");

function OpexAI::Start()
{
  OpexAirSelectReplacement(this);
  if (this._loadedFromSave) {
    OpexRestoreLineFieldNames(this._pendingLines);
    OpexAirRestoreDates(this);
  }
  /* PUB-27: set company name once at Start() with bounded fallback OpexAI #2..#20;
   * skip renaming on reload when the company is already named OpexAI*. */
  local companyName = AICompany.GetName(AICompany.COMPANY_SELF);
  if (companyName == null || (companyName != "OpexAI"
      && (companyName.len() < 8 || companyName.slice(0, 8) != "OpexAI #"))) {
    if (!AICompany.SetName("OpexAI")) {
      for (local n = 2; n <= 20; n++) {
        if (AICompany.SetName("OpexAI #" + n)) break;
      }
    }
  }
  this._startTick = AIController.GetTick();

  OpexLoadSettings();
  if (OpexLevelAllows("exclusive_rights")) this._rightsTargetsByTown = {};
  OpexAirPhaseInitQueue(this);
  LONG_GOODS_STATE = OpexLongGoodsLoadState(this._loadedLongGoodsState);
  this._loadedLongGoodsState = null;
  if (SCHED_IDLE_PROBE_ENABLED) SCHED_IDLE_PROBE_STATE = null;
  if (CANDIDATE_SLICES_MODE > 0) CANDIDATE_SLICE_TASK = this._taskQueue[0];
  this._initRailSearchSlots();
  /* Apres les phases du catalogue aerien : un index insere avant elles decalerait taskCursor. */
  if (this._taskQueue != null) {
    local firstLateTask = this._taskQueue.len();
    this._taskQueue.append({ name = "town_statue", externalName = "v249_statue", dueCycle = 0, enabled = true });
    this._taskQueue.append({ name = "renew_aircraft", externalName = "v252_air_engine_refresh", dueCycle = 0, enabled = true });
    this._taskQueue.append({ name = "buy_exclusive_rights", externalName = "v250_rights", dueCycle = 0, enabled = this._rightsTargetsByTown != null });
    /* En Easy, ajouter les campagnes en fin de file pour conserver les indices. */
    if (OpexPubCampaignEnabled()) this._taskQueue.append({ name = "pub_campaign", dueCycle = 0, enabled = true });
    if (this._reloadTaskDue != null) {
      for (local i = firstLateTask; i < this._taskQueue.len(); i++) {
        local task = this._taskQueue[i];
        local key = OpexTaskExternalName(task);
        if (key in this._reloadTaskDue && typeof this._reloadTaskDue[key] == "integer")
          task.dueCycle = this._reloadTaskDue[key];
      }
      this._reloadTaskDue = null;
    }
  }

  /* Normalise aussi les stades conserves dans les anciennes sauvegardes. */
  this._generationStage = OPEX_STAGE_COMPLETE;

  if (TENSION_PROBE) OpexTensionEnable(this._budget);
  if (LEDGER_SCARCITY_ENABLED) {
    this._resourceScarcityLedger = { passes = 0, cash = 0, vehicles = 0, site = 0,
        decision_attempted = 0, decision_unattempted = 0, none = 0,
        stop_k_pass = 0, stop_cash = 0, stop_rail_search = 0, stop_list_end = 0, stop_other = 0 };
    this._resourceScarcityRegime = "cash";
  }
  if (PROBE_CHRONOLOGY_ENABLED) {
    this._treasuryRefusalCache = {};
    this._lastTreasurySampleMonth = -1;
  }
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
  }
  {
    CHAIN_BUILD_PASS_DATES = [];
    OpexChainBuildResetLedger();
  }
  if (this._loadedFromSave && this._airSaveBase != null) OpexAirRecoverReplacements(this);
  if (this._loadedFromSave) this._reconcileAfterLoad();
  if (DECISION_LOG) {
    OpexDecide("SETTINGS", "road_pax_voirie=" + true
               + " road_pax_overlap=" + true);
    OpexRailBillInstall();
    if (AIR_SCAN_FIX & 4) require("air_scan_log.nut");
    if ("_idleBaseOutcome" in OpexAI) require("idle_cash_log.nut");
  }
  OpexLogIndustryTypesOnce();
  OpexAirResetSiteCache();

  /* RENOUVELLEMENT AUTOMATIQUE. Des lignes routieres peuvent
   * finir avec vehCount = 0 et un profit nul, alors que
   * leurs gares gardent une note de 48 a 60 et que l'industrie source produit toujours. Elles ne
   * sont pas mortes economiquement : leurs vehicules ont atteint l'age maximal et ont disparu, et
   * rien dans le code n'en rebatit. Un camion vit ~12 ans quand une locomotive en vit 20 a 30 --
   * d'ou un mode d'echec qui ne se voyait pas tant que l'IA ne roulait qu'en rail sur 20 ans, mais
   * qui amputait la ligne routiere du tiers de sa vie utile.
   *
   * [!] Ce reglage vaut pour TOUTE la compagnie, rail compris : ce n'est donc PAS un morceau du mode
   * route, et il ne doit pas etre attribue a lui dans le rapport. Les mois negatifs veulent dire "avant"
   * l'age maximal ; -6 est une avance historique de six mois, sans mesure du retour au depot
   * documentee. Le plancher de tresorerie est nul. */
  AICompany.SetAutoRenewStatus(true);
  AICompany.SetAutoRenewMonths(-6);
  AICompany.SetAutoRenewMoney(0);

  /* L'emprunt maximal des le depart : la note de compagnie recompense l'emprunt a zero (5 %),
   * mais une ligne non construite faute de tresorerie coute bien davantage. Le remboursement
   * viendra quand la tresorerie le permettra. */
  if (!this._loadedFromSave || this._startYear < 0) {
    /* Une sauvegarde porte son annee de debut : ne pas remettre yearsElapsed a zero au reload. */
    this._startYear = AIDate.GetYear(AIDate.GetCurrentDate());
  }
  OPEX_START_YEAR = this._startYear;
  if (!this._loadedFromSave) {
    /* Le reload reprend la dette effectivement choisie : ne pas reemprunter sans decision. */
    local spLoan = PROBE_SPAN_TRACE ? OpexSpanBegin("start.loan") : null;
    AICompany.SetLoanAmount(AICompany.GetMaxLoanAmount());
    if (DECISION_LOG) {
      OpexDecide("LOAN", "action=initial_borrow amount=" + AICompany.GetLoanAmount() + " max_loan=" + AICompany.GetMaxLoanAmount());
    }
    if (spLoan != null) OpexSpanEnd(spLoan);
  }

  local spSelf = PROBE_SPAN_TRACE ? OpexSpanBegin("start.selftest") : null;
  this._runReactiveQueueSelfTest();
  {
    this._runLayerRegenSelfTest();
  }
  if (spSelf != null) OpexSpanEnd(spSelf);

  if (PROBE_LOOP_OPS) this._mainLoopProfiled();
  while (true) {
    if (RAIL_NET_PROBE) OpexRailNetProbeStep(this);
    if (SCHED_IDLE_PROBE_ENABLED) OpexIdleProbeLoopBegin();
    if (ASYNC_REGEN_ENABLED && (this._po01cPending || this._po01cJob != null || OpexAsyncHasDeferredModeDue())) OpexAsyncRegenStep(this);
    if (PROBE_SPAN_TRACE) {
      OpexSpanRescueOrphans();
      OpexSpanYearRoll();
    }
    if (PROBE_TASK_DISPATCH_TRACE) {
      /* une trace tous les 200 tours pour ne pas noyer le journal. */
      TASK_TRACE_LOOP_TICK_COUNT++;
      if (TASK_TRACE_LOOP_TICK_COUNT % 200 == 0) {
        OpexLogTaskDispatchTrace("LOOP_TICK", "-", this._taskCycle);
      }
    }
    local spEvents = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.events") : null;
    this._processEvents();
    if (TERRAIN_BLOCKS_PROBE_MASK > 0) OpexTerrainProbeRunOnce(this._loadedFromSave);
    if (spEvents != null) OpexSpanEnd(spEvents);
    if (this._lines != null && this._lines.len() >= SAVE_PROJECTION_MIN_LINES) {
      local spSave = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.save_projection") : null;
      this._refreshSaveProjection();
      if (spSave != null) OpexSpanEnd(spSave);
    } else if (this._saveProjection != null) this._saveProjection = null;
    local airThroughputSpan = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.c117") : null;
    OpexAirThroughputStep(this._lines, this._catalog);
    if (airThroughputSpan != null) OpexSpanEnd(airThroughputSpan);
    if (MODE_AIR) OpexAirMailStep(this);
    if (RAIL_FLOW_PROBE_ENABLED) OpexSampleRailFlowSnapshots(this._lines);
    if (PROBE_TASK_DISPATCH_TRACE) this._trackRailSearchDays(AIDate.GetCurrentDate());
    local spOrch = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.orch") : null;
    this._runOrchestratorTick();
    if (spOrch != null) OpexSpanEnd(spOrch);
    /* place immediatement apres l'orchestrateur et avant la reprise
     * AIR (qui consomme jusqu'a 2 000 opcodes restants alors qu'OpexStepCandidateSlices
     * en exige > 3 000, privant les paires par tranches de passages utiles). */
    if (CANDIDATE_SLICES_MODE > 0) {
      local candidateSlicesSpan = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.v276") : null;
      OpexStepCandidateSlices(this);
      if (candidateSlicesSpan != null) OpexSpanEnd(candidateSlicesSpan);
    }
    {
      local spResume = null;
      local catalogPending = true;
      local continuationTick = AIController.GetTick();
      while (catalogPending && OpexAirCatalogCanContinue(this, continuationTick)) {
        catalogPending = false;
        foreach (queuedTask in this._taskQueue) {
          if (queuedTask.name == "catalog" && ("c78AirRebuild" in queuedTask)
              && queuedTask.c78AirRebuild != null) {
            if (spResume == null && PROBE_SPAN_TRACE) spResume = OpexSpanBegin("loop.c121_catalog_resume");
            catalogPending = true;
            local spCat = PROBE_SPAN_TRACE ? OpexSpanBegin("task.catalog") : null;
            {
              local phaseTask = OpexAirPhaseActiveTask(this);
              if (phaseTask != null) this._continueAirCatalogPhase(phaseTask, AIDate.GetYear(AIDate.GetCurrentDate()));
            }
            if (spCat != null) OpexSpanEnd(spCat);
            break;
          }
        }
        local spMid = (PROBE_SPAN_TRACE && catalogPending) ? OpexSpanBegin("loop.orch") : null;
        if (catalogPending) this._runOrchestratorTick();
        if (spMid != null) OpexSpanEnd(spMid);
      }
      if (spResume != null) OpexSpanEnd(spResume);
    }
    local spAstar = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.astar_v89") : null;
    this._advanceRailSearchThroughput();
    if (spAstar != null) OpexSpanEnd(spAstar);
    if (WATER_EXPOSURE_SLACK_HOOK) {
      local waterExposureSpan = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.c67") : null;
      this._stepWaterExposureSlack();
      if (waterExposureSpan != null) OpexSpanEnd(waterExposureSpan);
    }
    if (SCHED_IDLE_PROBE_ENABLED) OpexIdleProbeLoopEnd(this);
    this._refreshTownPopulationDuringSlack();
    local spSleep = PROBE_SPAN_TRACE ? OpexSpanBegin("loop.sleep") : null;
    AIController.Sleep(1);
    if (spSleep != null) OpexSpanEnd(spSleep);
  }
}

// Install optional methods before OpenTTD instantiates OpexAI.
require("air_rail_arbitrage.nut");
require("rail_second_depot.nut");
require("invest_queue.nut");
OpexLoadRailLotFresh();
OpexLoadModePrioAbsorb();
OpexLoadRailProximityLean();
OpexLoadRailPaxHub();
require("rail_pax_marginal_first.nut");
OpexLoadRailServiceRating();
require("rail_pax_site.nut");
OpexLoadRailSidingFull();
OpexLoadRailGrowYield();
OpexLoadRailPaxCrowd();
OpexLoadRailTraceStructure();
OpexLoadRailTracePrice();
OpexLoadAirEstimLigne();
OpexLoadRailEstimVivier();
OpexLoadEstimAge();
OpexLoadAirScanFix();
require("rail_band.nut");
require("air_supply_bound.nut");
OpexLoadEventsLean();
OpexLoadAirPublishRows();
OpexLoadCatalogLean();
OpexLoadBusDistrictSettings();
OpexLoadScaleFix();
OpexLoadAirMailLean();
OpexLoadAirTownShuttle();
OpexLoadAirHangarOrders();
OpexLoadAirFirstLoad();
OpexLoadGameDataRules();
if (LOAN_GATE_OFF) require("loan_gate_off.nut");
OpexLoadAirCatalogCompact();
OpexLoadRailScanLean();
OpexLoadFeederLean();
OpexLoadPortfolioRefreshLean();
OpexLoadProjectSelectionLean();
OpexLoadReviewOpcode();
OpexLoadRailReviewCases();
OpexLoadRefillLean();
OpexLoadRailBandKeep();
OpexLoadRailArrivalAccept();
OpexLoadAgendaProbe();
OpexLoadRailPaxBigMap();
OpexLoadRailWeakSlope();
OpexLoadProjectListMix();
OpexLoadAirFullRest();
OpexLoadRailDepotPass();
OpexLoadRailExtendResume();
OpexLoadRailBackFree();
OpexLoadTownFeederWait();
OpexLoadRailPlansLean();
OpexLoadPostBuildLean();
OpexLoadCargodistFix();
// En dernier, dans cet ordre : leurs enveloppes reprennent les fonctions liees par les modules precedents.
if (INVEST_ARBITRAGE) require("invest_arbitrage.nut");
OpexLoadModePrioSlices();
OpexLoadRailListFirst();
