// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Globales a definir avant le chargement du budget et du catalogue. */
/* Declare avant les require() : catalog.nut consulte ce drapeau dans son cycle annuel. Repli
 * actif jusqu'a la lecture unique de road_mode dans Start(), comme les autres reglages de
 * decision. Le defaut vrai est celui de info.nut ; 0 reconstitue la baseline sans route, dont le
 * chemin d'opcodes reste alors EXACTEMENT celui des campagnes anterieures. */
ROAD_BUILD_ENABLED <- true;
/* Les interrupteurs de mode permettent de limiter les moyens de transport. Un mode a faux
 * ne genere ni candidat ni balayage de catalogue et ne construit rien ; les quatre a vrai = defaut. */
MODE_AIR <- true;
MODE_RAIL <- true;
MODE_ROAD <- true;
MODE_WATER <- true;
/* Laisser le catalogue construire le premier portefeuille. Option lue par le constructeur. */
CATALOG_BUILDS_INITIAL_POOL <- true;
RAIL_REVIEW_CASES <- 0; // Experimental rail review mask, installed before class instantiation.
OPMAGIC_FIX <- 0; // Initialise par OpexLoadReviewOpcode avant la creation de l'instance.
OPEX_ORIGIN_PASS <- null; // Vue temporaire des lignes durant OpexBuildCandidates.
/* Promotion experimentale d'un projet routier deja qualifie. 0 conserve le classement initial. */
/* Optionally prefer air over an unprepared rail project within fixed limits. Disabled by default. */
/* Try bounded road detours after all standard routes fail. */
/* Observe secondary road freight candidates without adding them to the portfolio. */
/* Distance maximale des candidats rail. Par defaut 160 tuiles. A zero, la limite est derivee
 * du plafond d'A* par la table de noeuds (94 tuiles a 10k) ; N = N tuiles, sans le filtre
 * d'iterations predites. */
RAIL_CANDIDATE_MAX_DIST <- 160;
RAIL_SITE_BIND <- null; // Temoin du chargement de rail_repair_site.nut (OpexRailSiteRepairInstall).
/* La voie 2 d'une ligne GOOD longue peut franchir la voie 1 par un pont court
 * (rail_second_track_bridge.nut, actif en permanence). Temoin d'installation,
 * pose par OpexLoadSettings : ce n'est pas un reglage. */
RAIL_BRIDGE_CROSS_INSTALLED <- false;
/* Attendre que le reseau de depart soit installe avant d'elargir
 * la recherche ferroviaire. Le delai est en annees, zero desactive
 * cet elargissement. Lorsque la liste est vide et la caisse disponible,
 * le catalogue admet aussi les destinations de fret plus eloignees. */
RAIL_LATE_RELAX_YEARS <- 5;
/* Bornes de l'assouplissement tardif du rail en tuiles de distance et en GBP de caisse.
 * Elles ne sont derivees ni du revenu/cout de la ligne ni de l'inflation. */
RAIL_LATE_RELAX_MAX_DIST <- 250;
RAIL_LATE_RELAX_MIN_CASH <- 1000000;
/* Instantanes de flux ferroviaires, reglage independant desactive par defaut. */
RAIL_FLOW_PROBE_ENABLED <- false;
RAIL_FLOW_LAST_DAY <- -1;
RAIL_FLOW_CURSOR <- 0;
/* Sondage passif des tours en attente, sans changer l'ordonnanceur. */
SCHED_IDLE_PROBE_ENABLED <- false;
SCHED_IDLE_PROBE_STATE <- null;
AIR_PICKUP_ARMED <- {}; // Live line -> owner, rebuilt on load. len() counts armed lines.
AIR_PICKUP_ORDER <- []; // Same live lines in lineId order, never iterate the object keys.
AIR_PICKUP_RELEASE <- []; // Orders to release after loading a minimal save without its fleet.
/* AIR-CADENCE-SUM : StationID -> somme de avions / aller-retour (jours) ; recalculee au
 * changement de date ou de nombre de lignes, jamais sauvegardee (relue des vehicules). */
AIR_CADENCE_SUM_INDEX <- null;
AIR_CADENCE_SUM_KEY <- "";
AIR_CADENCE_SUM_LOGGED <- {};
RAIL_GOODS_BYPASS <- false;
LONG_GOODS_STATE <- null; // Fenetres mensuelles entieres, sauvegardees seulement sous l'option.
LONG_GOODS_FUNNEL_CENTER_TEST <- 1; // 0 = off ; 1 = pre-test d'acceptation au centre de la ville.
/* Plafond de longueur des ponts et tunnels proposes par la recherche ferroviaire. Les 20 tuiles
 * sont le plafond historique du candidat, pas AIBridge.GetMaxLength(). La recherche A*
 * applique cette limite au choix des ouvrages. */
const RAIL_MAX_BRIDGE_TUNNEL_LEN = 20;
RAIL_LATE_RELAX_TRIGGERED <- false;
RAIL_LATE_RELAX_ACTIVE <- false;
/* Generation de fret tardif par tranches, desactivee sur tous les profils. */
/* Table commune des plages de distance par mode. Option desactivee. */
/* Generation autonome de bus en route seule. 0 conserve le fonctionnement initial. */
ROAD_SOLO_PAX_ENABLED <- true; // Candidats voyageurs en route seule, actifs par defaut
// Politiques route seule : avant Start, seules celles du chargeur de districts sont disponibles.
ROAD_ONLY <- false;
ROAD_ONLY_STARTED <- false;
ROAD_FREIGHT_DIST_BANDS <- true; // Traces routiers jusqu'a 128 tuiles, candidats fret par bandes 64-128, 32-63, 7-31
ROAD_FREIGHT_ACTIVE_BAND <- -1; // bande courante pendant une generation (-1 = bornes historiques)
ROAD_FREIGHT_BAND_LIMITS <- [[64, 128], [32, 63], [7, 31]];
ROAD_INITIAL_FLEET_SIZE <- 4; // Vehicules par paire de quais des la premiere annee (0 conserve le plafond initial, 4 par defaut)
ROAD_BUS_EXTRA_STOPS_MAX <- 2; // Quais joints supplementaires, opt-in 0..3.
ROAD_BUS_LONG_TRACE_MODE <- 0; // Trace de 192 tuiles sans changer les bandes de fret (0 conserve le trace de 128)
ROAD_BUS_NATIVE_SITES <- true; // Recherche native des sites de bus sur le modele des aeroports
ROAD_BUS_SITE_CACHE <- {}; // Cache des sites de bus par ville (town.id)
ROAD_MAIL_ON_PAX_ENABLED <- false; // Ligne postale fille sur une paire de villes desservies par une ligne de bus rentable
ROAD_FREIGHT_DIVERSITY <- false; // Examiner sur demande deux cargos de fret supplementaires par passe routiere
RAIL_BUILD_OPTIONS_MASK <- 0;
RAIL_BAND_GATE_MASK <- 8; // Reguler le rythme de publication des bandes ferroviaires.
RAIL_SEARCH_POOL_HOLD <- 3; // rail_search_pool_hold (13/12), masque 1/2, defaut 3 depuis le 13/12 (portes B 1930 et 1970) : l'entretien du vivier attend l'A* d'une ligne neuve, lu par settings.nut.
RAIL_LINE_HEALTH_MONTH <- -1; // transitoire : mois (annee * 12 + mois) de la derniere revue d'acceptation, non sauvegarde.
ASYNC_INITIAL_RAIL_JOB <- false; // transitoire : le prochain Load repart d'une demande neuve.
/* Trace experimentale des bandes de rail avec probes=258. Jamais sauvegardee. */
RAIL_BAND_TRACE_SIGN_COUNT <- 0;
RAIL_BAND_TRACE_SIGN_COUNTS_BY_TYPE <- { E4 = 0, E5 = 0, E6 = 0 };
RAIL_BAND_TRACE_SELECTED <- {};
/* RAIL-PLATFORM-EXTEND : allongement du quai des lignes fret au plafond de wagons ; 1 = mesure a blanc seule, strict opt-in. */
RAIL_PLATFORM_EXTEND <- 0;
/* RAIL-FILL retire le 20/11 : subsume par RAIL-GROW (rail_fill.nut garde le code partage). */
/* RAIL-GROW : la capacite d'une ligne fret saturee vient d'abord de sa propre rame, strict opt-in. */
RAIL_DENSIFY <- 0;             // bit 1 : boucle, bit 2 : evitement
RAIL_TRACE_STRUCTURE <- 0;     // rail_trace_structure permet au traceur de croissance de franchir deux ouvrages colles (rail_trace_structure.nut)
OPEX_PRICE_HISTORY <- null;   // Cumul des poses de la partie, sauve depuis le 27/12 (persist.nut).
RAIL_TRACE_PRICE <- 23;        // Valeur fixe 23 (ouvrages, sol, heuristique, capital < dette), encore lue par loan_gate_off.nut au bit 16
RAIL_NET_PROBE <- 0;          // rail_net_probe verifie la connectivite des quais et depots sans modifier le reseau. Defaut 0.

RAIL_PAX_HUB <- 0;            // 1 : noeuds voyageurs ; 2 : separation rail derivee du rayon de captage.
RAIL_SIBLING_ONCE <- false;  // succes de la ligne mere compte une fois
GAME_DATA_RULES <- 0;        // Devis fondes sur les donnees de la partie
RAIL_GROW_YIELD <- false;     // rendement des deux finalistes du renfort fret
RAIL_PAX_CROWD <- 0;          // rail_pax_crowd : 1 voitures de plus pour les voyageurs restes a quai (rail_pax_crowd.nut)
RAIL_ESTIM_VIVIER <- 0;       // 1 recette voyageurs, 2 vivier, 4 recours mairie, 8 capital de classement par classe et distance, 16 couverture train-avion differee avec 2, 32 recette fret, 128 temps de pose selon la longueur.
ESTIM_AGE <- 0;               // estim_age active avec 1 le modele et l'apprentissage aeriens, avec 2 l'apprentissage du rail voyageurs.
AIR_PUBLISH_ROWS <- 0;
AIR_CATALOG_COMPACT <- 0;        // air_catalog_compact : publication et reprise aeriennes allegees
RAIL_SCAN_LEAN <- 0;        // rail_scan_lean : vitesses du lot et desserte du rail
FEEDER_CENTRE_LEAN <- false; // Installed at load only.
PORTFOLIO_REFRESH_LEAN <- false;        // Portfolio merges and line snapshots.
PROJECT_SELECTION_LEAN <- 0; // project_selection_lean : financement du portefeuille
CATCHMENT_LEAN <- 0;
SELECTION_REUSE_LEAN <- 0;
FEEDER_ORIGINS <- false;
AIR_CADENCE_TRIP <- false;
SELECTION_RANK_ONCE <- false;
ROAD_RECOVERY_SCAN <- false;
LAY_COMMANDS_LEAN <- 0; // lay_commands_lean : quais, chaines et clonage a la pose
LATE_GAME_LEAN <- 0; // centre, save projection, air surveys, town shuttles
RAIL_BAND_SPLIT <- false;    // partage des bandes de distance en une passe
PROJECT_UPDATE_LEAN <- 0; // project_update_lean : sommes du capital ferroviaire
POST_BUILD_LEAN <- 0; // post_build_lean : revalidation apres chantier
CATALOG_LEAN <- 0;            // catalog_lean : 1 borne des voyageurs par bande, 2 index du fret, 4 borne du fret
RAIL_BAND_KEEP <- 0;          // rail_band_keep garde les projets des bandes du lot vivant lors de la publication par tranches (1) ou de la reconstruction (2).
RAIL_PLANS_LEAN <- 0; // rail_plans_lean, lie au chargement uniquement.
RAIL_SITE_LEAN <- 0; // 1 filtre fret, 2 avec 1 partage les lectures entre longueurs.
RAIL_ARRIVAL_ACCEPT <- 0;     // 1 destination zone, 2 shared freight station at selection and build
PROBES_MORE <- 0;             // probes_more : second masque de diagnostics ; 1 file des taches, 2 passes de projets sous journal, 4 orchestrateur sous journal allege
RAIL_CUT_LEAN <- 0;          // rail_cut_lean : tri unique des paires sans ville commune
PAX_SCAN_LEAN <- 0;          // pax_scan_lean : parts de captage par contexte de lecture
FREIGHT_ORIGINS <- 0;         // 1 : classement par origine, 2 : reserve des origines non publiees
RAIL_PAX_BIG_MAP <- 0;        // rail_pax_big_map : 1 modele et paliers de villes, 2 garde des villes a aeroport, 4 paliers publies par villes distinctes ; cartes au vivier en tranches (rail_pax_big_map.nut)
RAIL_REAL_PRICE <- 0;         // 1 ligne neuve, 2 seconde voie, 4 retour de boucle, 8 ligne neuve sans essai a l'envers.
RAIL_WEAK_SLOPE <- 0;         // rail_weak_slope (diagnostic) permet de retirer la surcharge de pente (1), appliquer la regle d'AAAHogEx (2) ou journaliser (4).
OPEX_FLOOR_PASS <- null;      // Sommes locales a une passe, jamais sauvegardees.
OPEX_RAIL_CHOICES <- null;    // Cache physique du catalogue, reconstruit apres Load.
RAIL_DEMOLISH_KEPT <- {};     // rail_demolish_guard : tuile -> gare des tuiles de quai a nous refusees a la demolition (deja la avant la transaction), lue au rollback ; non sauvegardee
RAIL_DEMOLISH_REFUSED <- 0;   // rail_demolish_guard : refus de la garde depuis la remise a zero par le poseur ; un refus fait echouer la pose (plan perime) ; non sauvegarde
RAIL_LOST_SCAN <- true; // rail_lost_guard : une ligne peut porter un train perdu (vrai au demarrage, donc apres un chargement ; leve par OpexRailLostNote, baisse quand l'echantillon ne trouve plus rien)
RAIL_TRACK_TX <- [];          // rail_track_guard : entrees { w = reference faible du chemin, rec = registre de pose (pre, laid, pieces, depots), tenu sous le bit 1 ou DECISION_LOG ; non sauvegarde
AIR_ESTIM_LIGNE <- 0;          // 1 utilise les notes NoAI en octets pour le debit aerien existant
ESTIM_JEU <- 0;                // estim_jeu, masque, defaut 4699 ; 0 sous 1024x1024 tuiles sans le bit 32768 (settings.nut)
LINE_REVENUE_PURPOSE <- " purpose="; // Champ du journal prepare au chargement.
RAIL_UPGRADE_QUOTE_NEED <- {}; // transitoire, non sauvegarde : lineId -> dernier besoin exact (voie, quais, depot, rame) refuse pour la caisse ; relu par task_rail.nut
RAIL_DENSIFY_OPTS <- 0;        // rail_densify_opts : 1 releve paresseux, 2 pre-test arriere-quai, 4 nouvel essai d'evitement
/* Modele ferroviaire voyageurs sans avion, partage avec l'arbitrage train-avion et rail_pax_big_map,
 * captage des maisons de la ville en pour cent et arrets de bus joints a chaque gare. */
const RAIL_PAX_CATCHMENT_NO_AIR_PCT = 40;
const RAIL_PAX_JOINED_STOPS_NO_AIR = 2;
/* Part des voyageurs urbains captes par le rail (0 conserve la valeur initiale de 22 %). */
RAIL_PAX_CATCHMENT_PCT <- 0;
/* Courrier comme second cargo des rames de voyageurs. */
RAIL_PAX_WITH_MAIL <- false;
/* Maximum d'arrets de bus traversants joints a chaque gare ferroviaire de voyageurs. */
RAIL_PAX_JOINED_STOPS_MAX <- 0;
/* Arbitrage ferroviaire voyageurs. Masque 15 sans avion, 0 avec avion, 7 en cas d'activation automatique. */
RAIL_PAX_ARBITRAGE_MASK <- 15;
/* Penalites de virage dans la recherche de chemin ferroviaire A*.
 * Les couts de virage guident la recherche vers des trajets plus droits.
 * Un cout nul retablit la penalite historique de 50 pour chaque
 * changement de direction, sans supplement pour un coude serre.
 * Avec RAIL_PATH_TURN_COST > 0, seule la sortie de diagonale coute ce montant.
 * RAIL_PATH_TIGHT_TURN_COST > 0 penalise un coude a 90 degres sur une seule tuile (droite, coin,
 * droite perpendiculaire), 88 km/h en acceleration realiste ; ramene a 100 sous 40 tuiles. */
RAIL_PATH_TURN_COST <- 300;
RAIL_PATH_TIGHT_TURN_COST <- 1500;
TERRAIN_BLOCKS_PROBE_MASK <- 0;  // Releve de cinq motifs du terrain par bloc de 8 x 8 tuiles.
TERRAIN_BLOCKS_PROBE_DONE <- false;
RAIL_ABANDON_AUTOPSY_PROBE <- false;
function OpexRailPaxMailEnabled()
{
  // Le chargement des reglages et l'arbitrage air-rail activent ensemble les trois options voyageurs.
  return RAIL_PAX_WITH_MAIL;
}
RAIL_ENGINE_VALUE <- 0;          // rail_engine_value, defaut 53, lu par settings.nut. Choix de la locomotive, compatibilite des wagons (16) et echec du depot (32).
/* La fenetre de fret long concerne le modele physique et la regeneration par mode. 0 la desactive. */
/* Donner plus de poids a la distance restante pour trouver vite un premier trajet.
 * En cas d'echec, reprendre la recherche segment par segment. */
const RAIL_PATH_ADAPT_WEIGHT_PCT = 400;
ESTIMATOR_SCORES_PROBE <- false;
RIVALS_OBSERVER_PROBE <- false;
RIVALS_LAST_QUARTER <- -1;
/* Annee et date du dernier inventaire des ouvrages orphelins. Non sauvegardees
 * (un rechargement un 1er decembre peut journaliser une seconde fois).
 * Aucune decision ne lit ces valeurs. */
ORPHAN_ASSETS_LAST_YEAR <- -1;
ORPHAN_ASSETS_LAST_DATE <- -1;
/* Selection voyageurs. 0 garde le choix initial, 1 observe la liste courte, 2 teste une priorite aerienne bornee. */
/* Le fret ferroviaire pret a construire ne peut gagner qu'un rang parmi les projets finances. */
/* La marque de selection temporaire invalide les annotations du classement precedent. */
/* Motif final "cash" d'une passe depuis le dernier passage statue ; la passe peut
 * avoir continue et construit. Vrai au depart (premier mois ignore), non sauvegarde. */
STATUE_CASH_STOP_ACTIVE <- true;
/* Motif final "cash" d'une passe depuis le dernier rafraichissement aerien, meme
 * si elle a continue et construit. Vrai au depart. Pas sauvegarde. */
OPEX_AIR_RENEW_CASH_STOP <- true;
/* Comme pour les statues, motif final "cash" depuis le dernier examen des campagnes. La passe
 * peut avoir continue et construit. Vrai au depart. Pas sauvegarde. */
PUB_CASH_STOP <- true;
/* Remplacement des ponts ferroviaires qui limitent la vitesse (task_bridge_renew.nut). */
BRIDGE_RENEW_MODE <- 0;
/* Publication rapide des projets aeriens et filtre indexe de nouvelle selection. */
OPEX_AIR_FAST_PUBLISH_MODE <- 0;
/* Le poids de l'heuristique A* du rail vaut 200 % quelle que soit la distance. */
const RAIL_PATH_WEIGHT_PCT = 200;
/* Limite de 300 iterations pour le test A* en sens inverse. */
RAIL_PATH_REVERSE_PROBE_OPS <- 300;
/* La distance maximale des candidats rail vaut 200 tuiles, independamment du nombre d'iterations. */
const RAIL_CANDIDATE_DIST_CAP = 200;
/* Duree de chargement et de dechargement des bus de voyageurs, en jours.
 * Les 6 jours ne viennent pas d'une lecture API ni d'une mesure citee. */
const ROAD_PAX_STOP_DWELL_DAYS = 6;
/* Le modele applique un facteur historique de 104 % au revenu des
 * voyageurs aeriens. Il intervient avant le calcul du profit et des
 * scores pour conserver la meme base de comparaison. Il ne modifie
 * ni le revenu du courrier ni les frais d'exploitation. */
AIR_PAX_REVENUE_CALIBRATION_PCT <- 104;
/* Le numerateur du score de densite du portefeuille exclut les bonus. */
/* Panneaux de diagnostic : cette initialisation precede OpexLoadSettings. La valeur de jeu
 * vient du bit 2 de probes (defaut probes=0, donc panneaux desactives) ; debug_signs n'est
 * plus un reglage. AILog.Info est aussi capturable avec -d script=4 : les panneaux ne sont
 * pas l'unique canal de mesure. */
DEBUG_SIGNS <- true;
/* Masque de probes apres expansion du bit 1 par settings.nut. */
OPEX_PROBE_MASK <- 2;
FAIR_PLAY_COURTESY <- false; // Mode courtoisie pour parties normales/humaines (defaut OFF).
IDLE_SLACK_OPCODE_RESERVE <- 2500; // Marge historique d'opcodes du travail au repos ; cout minimal actuel non mesure.
IDLE_TOWN_SCAN_CURSOR <- 0;
ASYNC_LAST_PUBLISH_DATE <- { air = 0, rail = 0, road = 0, water = 0, fleet = 0 };
ASYNC_DEFER_SINCE_DATE <- { road = 0, water = 0, fleet = 0 };
/* Durees de validite de 30 jours pour la route et la flotte, de 90 jours pour l'eau et les reports.
 * Ce sont des approximations de mois/trimestre choisies pour le candidat qualifie ; elles
 * ne lisent ni le calendrier du mois ni AITown.GetGrowthRate. */
ASYNC_MODE_MIN_FRESH_DAYS <- { road = 30, water = 90, fleet = 30 };
const ASYNC_MODE_MAX_DEFER_DAYS = 90;
ASYNC_DEFER_RETRY_STATE <- null; // Transient all-deferred snapshot; never saved.
CAPEX_SPEND_LEDGER <- { capexRoad = 0, capexAir = 0, vehBuyAir = 0, lastCash = 0, lastLoan = 0 };
/* Mesure ponctuelle : un panneau par ligne reussie, donc desactivee par defaut pour ne pas
 * changer le profil d'opcodes de la baseline. */
RAIL_COST_PROBE <- false;
/* Symetrique aerien de RAIL_COST_PROBE : un panneau AC| par tentative, reussie ou non. C'est le
 * seul moyen de chiffrer le nivellement et les aeroports batis puis rases. */
AIR_COST_PROBE <- false;
/* Relever le cout des tentatives routieres, y compris les chantiers annules.
 * Un panneau RP par tentative permet de les distinguer des autres modes. */
ROAD_COST_PROBE <- false;
/* Le chantier de l'aeroport inclut les arrets de rabattement joints. */
/* Sonde passive de la couverture aerienne apres chantier. Au defaut 0, aucune tuile
 * supplementaire n'est inspectee dans le comportement livre. */
AIR_CATCHMENT_PROBE <- false;
/* Sonde passive du choix de materiel avant calcul du rendement. Elle n'est jamais lue par les
 * regles de selection ; elle autorise uniquement les comparatifs et logs de diagnostic. */
EQUIPMENT_ROI_PROBE <- false;
/* Plafond historique de deux arrets bus annexes partageant le StationID de l'aeroport.
 * Il ne derive pas de station.station_spread ni du rayon de captage. */
AIR_JOINED_STOP_LIMIT <- 2;
/* Early-slot: prioritise profitable air projects that claim a first airport in large towns.
 * The 6 towns / 1000 inhabitants / 50 percent are historical policy values, retained by
 * the 29/10 decision; no derivation from airport throughput or measured rival loss is
 * recorded for those values. */
AIR_EARLY_SLOT_TARGET_TOWNS <- 6;
AIR_EARLY_SLOT_MIN_POP <- 1000;
AIR_EARLY_SLOT_BONUS_PCT <- 50;
/* L'objectif de couverture des villes est distinct du bonus de premier creneau.
 * L'ablation du 2026-09-24 a teste 24 villes, mais les 18 villes marginales
 * ajoutaient des courses moins propres et degradaient la valeur au 5x6 ;
 * conserver le coeur des 6 plus grandes villes tant qu'un elargissement n'est
 * pas requalifie. */
OPEX_AIR_SLOT_TARGET_TOWNS <- 6;
/* Refaire le sac a dos contre la caisse vivante, sans repayer la generation des candidats. */
/* Mise a jour incrementale du vivier apres chantier. */
/* Compatibilite de cadence VM apres suppression des flags economy morts. Constante interne, jamais configurable ni vraie. */
/* Observation des invalidations. A 1, les evenements marquent les
 * dependances qui SERAIENT rafraichies et journalisent la passe mensuelle actuelle ;
 * ils ne changent ni sa cadence, ni les candidats, ni les decisions. */
PROBE_POOL_INVALIDATION <- false;
/* Mesure l'effet d'une invalidation sur le catalogue et le premier projet. */
PROBE_DECISION_DELTA <- false;
/* Explique pourquoi les combinaisons ecartent un avion annonce par EngineAvailable. */
PROBE_AIR_ENGINE_REASON <- false;
/* Journal des revisions et des acquittements de chaque couche pour les taches ciblees. */
PROBE_LAYER_REVISIONS <- false;
/* Compatibilite d'opcodes des anciens flags WATER tous forces false. Ce slot ne pilote
 * aucune fonctionnalite et ne possede aucun reglage utilisateur. */
/* Le registre de l'ordonnanceur observe les taches sans modifier leur calendrier. */
LEDGER_SLACK_ENABLED <- false;
/* Repartition mensuelle du temps du controleur pour le diagnostic. */
LEDGER_MONTHLY_BUSY_ENABLED <- false;
/* Delai par couche entre la premiere invalidation du lot et son acquittement. */
LEDGER_STALENESS_ENABLED <- false;
/* Compare les couches encore invalides au budget d'opcodes restant de l'ordonnanceur.
 * Il ne choisit ni ne reporte aucune tache : il borne d'abord le canal de delestage possible. */
LEDGER_OPPORTUNITY_ENABLED <- false;
/* Simulation de l'admission d'une micro-tache. Le seul cas declare est le petit
 * refresh water ; ajouter route/rail/air exige d'abord leur point d'entree cible et son cout. */
LEDGER_ADMISSION_ENABLED <- false;
/* Compte les tours de file avec et sans travail effectif.
 * Activation par le bit 10 de probes ou le groupe 8, sans effet sur l'admission. Defaut 0. */
LEDGER_SCHED_IDLE_ENABLED <- false;
/* Repartition du cout de generation des candidats routiers. */
PROFILE_ROAD_CANDIDATES <- false;
/* Detail des trajets de fret entre producteurs et destinataires. */
PROFILE_ROAD_FREIGHT <- false;
/* Index spatial local des origines de fret deja desservies par route. */
/* Cout de la recherche des villes destinataires du fret routier. */
PROFILE_ROAD_FREIGHT_TOWN <- false;
/* Index experimental des villes qui acceptent la marchandise. */
/* Cout et debit des projets ferroviaires jusqu'au portefeuille, sans preemption. */
PROFILE_RAIL_PORTFOLIO <- false;
/* Repartition du cout entre voyageurs, fret et classement des candidats ferroviaires. */
PROFILE_RAIL_CANDIDATES <- false;
/* Cout des paires de villes pour le rail voyageurs. */
PROFILE_RAIL_PAX <- false;
/* Detail de la creation d'un candidat ferroviaire voyageurs. */
PROFILE_RAIL_PAX_CANDIDATE <- false;
/* Cout de l'evaluation economique du rail voyageurs. */
PROFILE_RAIL_PAX_ECON <- false;
/* Detail du calcul de vitesse effective des trains de voyageurs. */
PROFILE_RAIL_PAX_SPEED <- false;
/* Detail et reutilisation a l'identique des calculs de vitesse des trains de voyageurs. */
PROFILE_RAIL_PAX_SPEED_DETAIL <- false;
/* Reutilisation a l'identique de la vitesse de croisiere des trains de voyageurs. */
PROFILE_RAIL_PAX_CRUISE <- false;
/* Cache des vitesses de croisiere voyageurs limite a une generation de candidats. */
/* Repartition du cout de generation du fret ferroviaire. */
PROFILE_RAIL_FREIGHT <- false;
/* Cout des candidats dans les deux parcours du fret ferroviaire. */
PROFILE_RAIL_FREIGHT_CANDIDATE <- false;
PROFILE_RAIL_FREIGHT_ECON <- false;
PROFILE_RAIL_FREIGHT_ECON_DETAIL <- false;
PROFILE_RAIL_FREIGHT_ECON_SETUP <- false;
PROFILE_RAIL_FREIGHT_CONSIST <- false;
/* Cache local des vitesses de croisiere du fret pour une generation de candidats. */
PROFILE_RAIL_FREIGHT_CRUISE <- false;
PROFILE_RAIL_FREIGHT_SPEED_DET <- false;
PROFILE_RAIL_FREIGHT_EFF_SPEED <- false;
PROFILE_RAIL_FREIGHT_GUARDS <- false;
/* La sonde des vehicules perdus se limite a observer les evenements,
 * elle n'ecrit ni compteur de ligne ni signe, et n'arme aucune tache. */
PROBE_VEHICLE_LOST <- false;
/* Etat observable du train a l'alerte de perte, sans tentative de reparation. */
PROBE_RAIL_LOST_DETAIL <- false;
/* Inventaire annuel des vehicules via l'API, uniquement si la sonde est active. */
PROBE_VEHICLE_ORDERS <- false;
/* Rapproche les alertes de trains perdus de la topologie sauvegardee, sans intervenir. */
PROBE_RAIL_LOST_TOPOLOGY <- false;
/* Observe les approches et depots d'une ligne double en cas de perte, sans tracer ni modifier. */
PROBE_RAIL_LOST_PHYSICAL <- false;
/* Reparation experimentale et idempotente, limitee aux approches simples d'une ligne
 * double ayant reellement emis VehicleLost. */
RAIL_LOST_SIGNAL_REPAIR <- false;
/* Test local de connectivite sans recherche de chemin ni commande. */
PROBE_RAIL_LOST_CONNECTIVITY <- false;
/* Reparation du seul raccord manquant repere par le test de connectivite (une branche
 * candidate non ambigue) -- AITestMode d'abord, commande reelle seulement si le meme raccord
 * reussit en test. */
RAIL_LOST_JUNCTION_REPAIR <- false;
/* Separe les opcodes nets d'une tranche _continueRailSearch() de ceux de la tache de
 * file executee dans la meme passe de _runNextTask. Le registre de l'ordonnanceur agrege les
 * deux des que _railSearch est non nul en entree de passe. Purement observatoire. */
LEDGER_RAIL_SLICE_ENABLED <- false;
/* Un manque de tresorerie libere la recherche comme le ferait un echec du plan.
 * _consumeRailSearch() libere _railSearch des le premier blocage cash au lieu de le garder
 * indefiniment, ce qui debloque _expandRailLines et les AUTRES candidats rail du portefeuille.
 * candidate.railPlan est conserve. Correctif de blocage, pas un arbitrage.
 * Le chantier peut ainsi reprendre le plan quand la tresorerie le permet. */
/* Observation en fin de tranche de recherche (CONT/done=false). Rien n'est
 * interrompu. La sonde compte les occasions de comparer les projets concurrents. */
PROBE_RAIL_DOMINATION <- false;
/* Observer la selection des projets dans
 * _tryBuildProjects, active seulement pendant une recherche rail (kind=="primary",
 * phase=="search"). La sonde observe si le parcours du
 * portefeuille (un candidat rail rejete search_in_progress n'interrompt pas la boucle) essaie et
 * construit deja les projets financables hors rail en fin de tranche, avant
 * d'ecrire une regle de decision, savoir si elle a deja lieu par defaut. */
PROBE_PROJECTS_FALLTHROUGH <- false;
/* Mesure la cadence de la tache projects. Le repli 0 ne doit ajouter ni appel
 * d'API ni calcul dans la boucle ordinaire. */
PROBE_PROJECTS_CADENCE <- false;
/* Mesurer les jours, ticks et opcodes consommes lors d'une
 * passe de _runNextTask, decompose entre la seule tranche A* et la tache de file jouee dans la
 * MEME passe, ventile par nom de tache et par presence de tranche. Reglage NOUVEAU et
 * independant de LEDGER_RAIL_SLICE_ENABLED afin de conserver la mesure de la tranche ferroviaire.
 * Le repli 0 ne doit ajouter ni appel d'API ni calcul au chemin livre. */
LEDGER_PASS_CLOCK_ENABLED <- false;
/* Releve ce qui empeche la construction d'un projet.
 * Le repli 0 ne doit atteindre ni lecture de tresorerie finale, ni plafond de vehicules, ni
 * allocation de ledger. */
LEDGER_SCARCITY_ENABLED <- false;
/* Mesure l'effet du filtre d'origine routiere. Le registre reste nul hors sonde. */
PROBE_ROAD_ORIGIN_RELAX <- false;
LEDGER_ROAD_ORIGIN_RELAX <- null;
/* Releve les projets de bus refuses a la revalidation car l'origine est deja desservie. */
PROBE_ROAD_PAX_TRACE <- false;
LEDGER_ROAD_PAX_TRACE <- null;
/* Observe les notes municipales des villes visees. */
PROBE_TOWN_RATING_EXPOSURE <- false;
LEDGER_TOWN_RATING_EXPOSURE <- null;
/* Journal immediat des taches lancees, desactive hors sonde. */
PROBE_TASK_DISPATCH_TRACE <- false;
TASK_TRACE_LOOP_TICK_COUNT <- 0;
/* Cumul des tranches de la tache active, pour le journal uniquement. */
TASK_TRACE_WORKER_ACC <- null;
/* Chronologie de la tresorerie, du profit par ligne et des projets construits ou refuses. */
PROBE_CHRONOLOGY_ENABLED <- false;
/* Registre annuel des depenses, recettes et occasions d'investir. Nul hors sonde. */
PROBE_INVEST_LEDGER_ENABLED <- false;
INVEST_OPPORTUNITY_LEDGER <- null;
/* Rapport entre resultat et prevision par mode, recalcule au bilan annuel et au chargement. */
MODE_REALIZATION_FACTOR <- { rail = 1.0, road = 1.0, air = 1.0, water = 1.0 };
/* Au depart, la compagnie doit estimer ses recettes sans historique.
 * Appliquer un rapport initial entre recettes realisees et prevues
 * pour chaque mode, avant les frais et l'amortissement.
 * Le poids commun de ces estimations vaut 15 annees-lignes.
 * Les resultats des lignes en service permettent ensuite de corriger
 * le rapport initial a mesure que la flotte prend de l'age. */
ESTIM_K_R_PRIOR <- { rail = 0.75, road = 0.57, air = 2.00, water = 1.0 };
ESTIM_K_R_PRIOR_WEIGHT <- 15.0;
ESTIM_K_R <- { rail = 0.75, road = 0.57, air = 2.00, water = 1.0 };
/* Profil ferroviaire fixe par distance, centre sur le rapport initial de 0.92
 * du corpus (pas sur le prior rail courant 0.75 sous le bit 1). L'apprentissage en jeu
 * conserve un seul facteur de niveau. */
ESTIM_RAIL_KR_PROFILE_A <- 0.5722990662;
ESTIM_RAIL_KR_PROFILE_B <- 0.00258519378;
/* Le profil ferroviaire est centre sur un rapport historique de 0,92,
 * centre du profil ci-dessus, diviseur de OpexEstimRailRevenueFactor. */
ESTIM_RAIL_KR_PROFILE_CENTER <- 0.92;
ESTIM_RAIL_KC_A <- 1.0778667894;
ESTIM_RAIL_KC_B <- 0.00324189259;
RAIL_SCORE_TRACE_COUNT <- 0;
/* Observe le facteur limitant du classement P / max(C, F*tau). */
/* L'annee de creation de la compagnie, sauvegardee dans _startYear, sert au calcul de F et
 * de tau. 1970 n'est qu'un repli, pose avant Start(). */
OPEX_START_YEAR <- 1970;
PROBE_BOTTLENECK_ENABLED <- false;
/* Le calcul de tau exige de conserver les dates des chantiers. */
DISCOUNT_BUILD_DATES <- null;
DISCOUNT_BUILD_ORDER <- { dates = null, checked = 0 };
BOTTLENECK_PENDING_FOLLOWUPS <- null;
DISCOUNT_BUILD_PASS_COUNT <- 0;
BOTTLENECK_LAST_AFFORDABLE <- null;
DISCOUNT_LAST_COMPUTED_DATA <- null;
/* Observe le choix d'avion selon le facteur limitant du classement. */
DISCOUNT_CACHED_DATE <- -1;
DISCOUNT_CACHED_VALUE <- 0;
OPEX_AIR_DISCOUNT_CHOICE_CALLS <- 0;
OPEX_AIR_DISCOUNT_DIFFER_ROI <- 0;
OPEX_AIR_DISCOUNT_DIFFER_COUNT <- 0;
/* Observe le vivier avant selection et les passes du portefeuille. */
POOL_PIPELINE_LEDGER <- null;
/* L'implantation d'un aeroport n'exige pas 600 habitants. Les 100 habitants
 * sont un seuil historique de hameau, sans derivation de la production/capacite d'un avion
 * dans le code ; ce n'est pas un reglage. */
OPEX_AIRPORT_MIN_TOWN_POP <- 100;
OPEX_AIR_LAZY_SITES_ENABLED <- false;
OPEX_AIR_LAZY_VALIDITY_MEMO <- null;
OPEX_AIR_LAZY_SITE_EPOCH <- 0;
/* La recherche s'arrete apres quatre sites valides et un anneau supplementaire.
 * Il s'agit de limites fixes, independantes du cout de chaque site. */
OPEX_AIR_SITE_MAX_VALID <- 4;
OPEX_AIR_SITE_EXTRA_RINGS <- 1;
/* Cout cumule des recherches de site, meme interrompues, hors Save. */
AIR_SITE_OPS_MARK <- null;
AIR_SITE_SEARCH_OPS <- 0;
AIR_SITE_SEARCH_CALLS <- 0;
OPEX_AIR_THROUGHPUT_STEP_DAYS <- 2; // Pas historique de mesure en jours ; compromis de quantification/cout, pas cadence derivee du moteur.
OPEX_AIR_THROUGHPUT_LAST_DATE <- -1;
OPEX_AIR_THROUGHPUT_LINE_STATE <- {};
OPEX_AIR_THROUGHPUT_VEH_STATE <- {};
/* Trois fenetres de mesure par ligne, temporaires et ignorees quand la sonde est inactive. */
/* Serie des modeles choisis par type d'aeroport, pour le journal des appareils gagnants. */
OPEX_AIR_WINNER_ENGINE_STATE <- {};
/* Seuils de classification des lignes aeriennes en proportions pour mille, nombre de lignes et
 * annees d'observation. Aucun dimensionnement statistique cite. */
OPEX_AIR_REAL_MIN_CONTESTABLE_PERMILLE <- 650;
OPEX_AIR_REAL_MAX_OPEN_PERMILLE <- 200;
OPEX_AIR_REAL_MIN_PRESSURED <- 3;
OPEX_AIR_REAL_CLASSIFY_YEARS <- 2;
OPEX_AIR_REAL_YEARS_OBSERVED <- 0;
/* -1 = observation/non classe, 0 = race, 1 = efficiency. Une fois classe,
 * le regime reste stable pour eviter qu'une politique modifie son propre
 * signal de classification. */
OPEX_AIR_REAL_REGIME <- -1;
OPEX_AIR_PRESSURE_ACCUM <- null;
OPEX_AIR_PRESSURE_PREV <- null;
OPEX_AIR_REGIME_SHADOW_PROBE <- false;
/* La sonde de menace locale observe les creneaux d'aeroport sans influer sur le choix.
 * Elle relie le passage au dernier creneau libre (remaining=1) a un projet aerien deja
 * vivant/finance, puis suit le meme TownID jusqu'a claimed/lost. */
OPEX_AIR_THREAT_PROBE <- false;
OPEX_AIR_THREAT_WATCH <- {};
OPEX_AIR_THREAT_SEQ <- 0;
OPEX_AIR_ENGINE_CAP_OBSERVED <- {};
/* Calibration recente des recettes des nouvelles lignes aeriennes par variante. Le
 * cold-start reste 1.0. Le rapport annuel remplace ensuite cette valeur par une
 * moyenne recente realise/brut, lisible en O(1) pendant le scoring. */
OPEX_AIR_REALIZATION_FACTOR <- { newpair = 1.0, hubsite = 1.0, hubhub = 1.0 };
OPEX_AIR_REALIZATION_MIN_LINES <- 2; // Minimum historique d'echantillon, sans seuil de precision mesure.
/* Cache transitoire reconstruit au rapport annuel et apres Load. */
OPEX_AIR_DIRECT_REAL_ACTIVE <- false;
OPEX_AIR_DIRECT_REAL_FACTOR <- { hubsite = 1.0, hubhub = 1.0 };
/* Cout total de l'evaluation physique pendant une passe de planification aerienne.
 * La table est recreee a chaque planification (ou conservee dans resumeState
 * pour une passe slicee) et ne participe a aucune decision. */
OPEX_AIR_PLAN_PERF_STATS <- null;
/* Sondage opcodes boucle (probes bit 11 ou groupe 8) : agregats annuels. */
PROBE_LOOP_OPS <- false;
/* Intervalles dates des micro-taches (probes bit 12 ou groupe 8). Defaut 0. */
PROBE_SPAN_TRACE <- false;
/* Sonde passive de la file d'evenements, desactivee par defaut. */
PROBE_EVENT_BACKLOG <- false;
/* Sonde de rejet de selection portefeuille AIR (cash, floor, dedupe, topk). Defaut 0. */
PROBE_SELECT_REJECT <- false;
EVENT_BACKLOG_CALLS <- 0;
EVENT_BACKLOG_EVENTS <- 0;
EVENT_BACKLOG_MAX_BURST <- 0;
EVENT_BACKLOG_OPS_TOTAL <- 0;
EVENT_BACKLOG_OPS_MAX <- 0;
EVENT_BACKLOG_MONTH <- -1;
SPAN_STACK <- null;
SPAN_BY_ID <- null;
SPAN_NEXT_ID <- 1;
SPAN_LINES <- 0;
SPAN_AGG_LINES <- 0;
SPAN_YEAR <- -1;
SPAN_ROOT_AGG <- null;
OPEX_LOOP_PROF <- null;
OPEX_LOOP_PROF_YEAR <- -1;
OPEX_LOOP_PROF_START_TICK <- 0;
OPEX_AIR_FIRST_LIVE_GROWTH_YRS <- 0;
OPEX_AIR_FIRST_LIVE_STATE <- {};
OPEX_AIR_CAT_FIRST_YEAR_ACTIVE <- false;
/* Derive du monde, volontairement absent de Save(). */
OPEX_AIR_CATALOG_CACHE <- {};
OPEX_AIR_CAT_AIRPORT_PRICES <- {};
OPEX_AIR_CAT_AIRPORT_REV <- {};
OPEX_AIR_CAT_STATION_REV <- {};
OPEX_AIR_CAT_STATION_LINES <- {};
OPEX_AIR_CAT_HUB_LEARN_REV <- {};
OPEX_AIR_CAT_AIRPORT_LEARN_REV <- {};
OPEX_AIR_CAT_ARM_LEARN_REV <- {};
OPEX_AIR_CAT_TOWN_PRIORITY <- {};
OPEX_AIR_CAT_TOWN_REV <- {};
OPEX_AIR_CAT_TOWN_POP <- {};
OPEX_AIR_CAT_TOWN_PROD <- {};
OPEX_AIR_CAT_TOWN_CURSOR <- 0;
OPEX_AIR_CAT_TOWN_BATCH_DATE <- -1;
/* Cache des extremites limite a une passe de planification aerienne. Un meme site
 * (ancre/type/cargo/etat de reutilisation) est evalue une fois puis reutilise
 * pour toutes les paires de cette passe. */
OPEX_AIR_ENDPOINT_CACHE <- null;
/* Pour ajuster les temps de trajet, chaque gare publie la moyenne du residu
 * operationnel observe sur une fenetre recente d'environ un trimestre.
 * Le residu reste signe pendant l'accumulation pour ne pas biaiser la
 * mesure obtenue par echantillonnage tous les deux jours. Seule
 * l'estimation publiee, interpretee comme un delai, est bornee a >= 0. */
OPEX_AIR_HUB_DELAY_STATE <- {};
OPEX_AIR_HUB_DELAY_WINDOW_DAYS <- 91; // Un trimestre approche : partie entiere de 365 / 4 jours, pas le trimestre calendaire courant.
OPEX_AIR_HUB_DELAY_MIN_OBS <- 2; // Minimum historique de deux observations ; dispersion non utilisee pour dimensionner ce seuil.
OPEX_AIR_HUB_DELAY_UPDATE_OPS <- 0;
OPEX_AIR_HUB_DELAY_SAMPLES <- 0;
/* Cargo passagers retenu pour le catchment de site. -1 tant qu'il n'est pas connu. */
AIR_DEMAND_PAX_CARGO <- -1;
/* Plusieurs chantiers par passe sont possibles si Capital < K_pass et Capital <= Disponible. */
/* Une seule ligne neuve financable peut depasser K_pass pendant une passe. Defaut 0. */
CHAIN_BUILD_BYPASS_LEDGER <- null;
CHAIN_BUILD_BYPASS_YEAR <- -1;
/* Facteur interne de financement rail applique dans OpexProjectFinanceCapital.
 * Decision du 26/09 : 100 %, soit aucune majoration ; le reglage a ete retire. Les
 * corrections du cout estime ESTIM restent distinctes de ce facteur de financement. */
RAIL_FINANCE_BIAS_PCT <- 100;
CHAIN_BUILD_PASS_DATES <- null;
CHAIN_BUILD_PASS_ORDER <- { dates = null, checked = 0 };
CHAIN_BUILD_YEAR_LEDGER <- null;
/* Observe la regeneration du vivier lorsque PROBE_POOL_INVALIDATION est actif. */
LAYER_REGEN_PREV_STATE <- null;
LAYER_REGEN_YEAR_LEDGER <- null;
LAYER_REGEN_PENDING_EVENTS <- null;
/* Mesure l'intervalle entre les deux premiers aeroports adverses d'une ville.
 * Opex publie son vivier AIR a chaque passage projects ; le harnais shared fournit les build_date AAA. */
PROBE_AIR_SLOT_INTERCEPT <- false;
OPEX_AIR_SLOT_PROBE_PASSES <- 0;

/* Tunnel mensuel candidats/acceptes/finances/tentes/construits. Defaut 0 : un AILog
 * par passe projects, sans changer la selection. */
MONTHLY_FUNNEL <- false;
CHRONO_REFUSE_DEDUP_CACHE <- {};
CHRONO_NON_EXPANSION_LEDGER <- null;
/* Test du seuil de fret en attente avant d'ajouter un second train sur une ligne. */
/* air_fleet_probe : _resizeAirFleets n'emet que ses SUCCES (FG|). Quand une ligne aerienne
 * n'grandit pas, la cause est invisible. FR| donne le premier refus rencontre, une fois par ligne
 * et par an. */
AIR_FLEET_PROBE <- false;
/* Seule la sonde de flotte parcourt le vivier au moment des achats d'avions. */
OPEX_AIR_FLEET_SHADOW_PROBE <- false;
OPEX_AIR_FLEET_SHADOW_KDEC <- -1;
OPEX_AIR_FLEET_SHADOW_TICK <- -1;
/* Memoire ephemere de la derniere passe : ne modifie aucune decision. */
OPEX_AIR_FLEET_SHADOW_RAIL <- null;
/* Sonde de tension : aucun calcul ni journal supplementaire sur le chemin par defaut. */
TENSION_PROBE <- false;
/* Garde unique du logger de portefeuille : evite un OR supplementaire dans le chemin chaud. */
PORTFOLIO_LOG <- false;
/* Conserver l'etat des decisions pour poursuivre les chantiers
 * et les calculs apres le chargement d'une partie. */
SAVE_FULL_STATE <- true;
/* A 1, le portefeuille arbitre seul la construction des lignes aeriennes. */
/* A 1, le portefeuille arbitre seul les achats de renforts aeriens. */
/* Bonus fixes de classement du fret, desactives a 0. */
/* Simuler les commandes avec AITestMode et AIAccounting avant de payer les travaux. */
/* Inclure le cout du depot dans le capital d'infrastructure ferroviaire. */
/* RAIL-DEPOT masque 0..15 (defaut effectif 3 lu par settings.nut): 1 = gorge depart,
 * 2 = arrivee B, 4 = evitements, 8 = intermediaires, 15 = tout. */
/* settings.nut lit le masque air_review_fix (defaut 141). Le bit 1 ajuste le service de piste
 * AT_LARGE au sens du moteur (pas axiaux a pleine vitesse, diagonaux a 3/4) et pas comptes sur airport_movement.h
 * (OpexAirRunwayServiceDays). Avec le bit 2, un renfort verrouille garde le modele de son devis
 * (OpexAirAddPlane). Avec le bit 4, un aeroport dont le type n'est plus constructible garde ses
 * appareils au catalogue (OpexAirTypeKnown, OpexAirRetiredTypeOwned). */
AIR_REVIEW_FIX <- 13;  // Avant lecture. Le defaut ajoute le bit 128 aux bits 1, 4 et 8.
/* settings.nut charge deux controles du revenu et des couts de construction au sol.
 * Le bit 1 conserve le revenu unitaire non tronque (OpexCargoIncomeUnit) pour le rail et la route.
 * Le bit 2 compte deux morceaux de route par tuile neuve, comme pour les lignes de rabattement. */
ECON_DISTANCE_AND_ROAD_MASK <- 3;
/* Flotte routiere a l'extremite B pour les statues et les campagnes publicitaires. */
OPEX_ENDB_INDEX <- null; // Index utilise pour les statues apres OpexConfigureEndB.
// Lot S : 1 lignes ecartees, 2 accidents, 4 reprise des envois au depot.
// Le bit 8 restaure les revisions apres l'autotest du vivier, le bit 32 compte le profit des remplaces. Defaut 103 avec le filet (bit 64).
SAVE_REVIEW_FIX <- 7;
/* Vitesse API directe : 1 = avion parent des feeders, 2 = bornes d'epoque, 4 = navires.
 * Bit 8 : borne d'offre de l'avion (OpexAirSupplyDominanceDistance, air_supply_bound.nut), qui
 * remplace la separation modale que l'erreur d'unite produisait par accident. */
SPEED_UNITS_FIX <- 15;  // Conserver les unites de vitesse fournies par le jeu.
AIR_SUPPLY_BOUND_CACHE <- { year = -1, towns = -1, routes = -1, value = 0 };
MAGIC_FIX <- 47;
LOAN_GATE_OFF <- false;       // Ignore the loan and its repayment floor for spending decisions only.
SCALE_FIX <- 0;                // scale_fix, bits 1 a 262144 (65536 reserve), defaut 2023 depuis le 28/12, lu au chargement par settings.nut
CHAIN_SINGLE_BYPASS <- true; // One financeable opening beyond the threshold per pass unless bit 4096.
MAIL_STATION_BAND <- 0;      // mail_station_band, prefiltre spatial de la revue postale.
AIR_MAIL_LEAN <- 1;            // air_mail_lean, defaut 1 depuis le 22/12, lu au chargement par settings.nut (air_mail_lean.nut)
FEEDER_OBSERVE_LEAN <- 0;
AIR_TOWN_SHUTTLE <- 1;         // air_town_shuttle, masque 0..63 (8 : index, 16 : reserve avec 1, 32 : avions de la ligne mere), defaut 9 depuis le 23/12, lu au chargement par settings.nut (air_town_shuttle.nut)
CARGODIST_FIX <- 0;            // bit 1 : dechargement des avions
AIR_HANGAR_ORDERS <- 0;        // air_hangar_orders, defaut 0, lu au chargement par settings.nut (air_hangar_orders.nut)
AIR_FIRST_LOAD <- 0;           // air_first_load, 0 ou 1, defaut 0, lu au chargement par settings.nut (air_first_load.nut)
TOWN_FEEDER_WAIT <- 0; // Monthly parent observations, opt-in.
FEEDER_ROUND_ROBIN <- 0; // 1: rotate centre searches, 2: monthly reviews during ordinary scans.
INVEST_ARBITRAGE <- false;    // invest_arbitrage, defaut 0, lu par settings.nut (invest_arbitrage.nut)
AIR_SCAN_FIX <- 0;            // air_scan_fix (air_scan_fix.nut), defaut 31 depuis le 22/12, balayage aerien complet : 1 part de la boucle, 2 emplacements refaits, 4 passe courte, 8 creneau deja a nous, 16 pas de ligne entre deux de nos aeroports aux places en trop
RAIL_DEPOT_PLACE <- 0;
MODE_PRIO_SLICES <- 0;
RAIL_LOT_FRESH <- 0;          // Actualiser les trains, sites de fret et lignes entre deux bandes.
MODE_PRIO_STATE <- 0;            // decision de l'annee de depart, sauvegardee (mode_prio.nut)
MODE_PRIO_RA <- 0;               // meilleur rendement air neutre vu, pour mille, sauvegarde
MODE_PRIO_ABSORB <- 0;           // mode_prio_absorb, defaut 0, lu au chargement par settings.nut (mode_prio_absorb.nut)
MODE_PRIO_ABSORB_NEED <- 0;      // capital de la meilleure ligne air payable, releve a chaque selection pendant la retenue
MODE_PRIO_ABSORB_DATE <- -1;     // verdict en cache : date du calcul
MODE_PRIO_ABSORB_CASH <- 0;      // verdict en cache : caisse du calcul
MODE_PRIO_ABSORB_FREE <- false;  // verdict en cache : air libere ; recalcule des comptes, non sauvegarde
_budgetSignIds <- {};
_currentTaskName <- null;
_currentTaskLogged <- false;
/* Reserve de tresorerie dynamique : adaptee a la taille de la flotte pour liberer le capital
 * des les premieres annees (15 000 GBP au lieu de 50 000 GBP) et eviter les soldes oisifs. */
/* Financement des devis estimes (multiplicateur de 1,0 pour le rail et 1,21 pour la route),
 * implementation commune dans projects_finance.nut. Aucun multiplicateur sur un devis reel. */
/* Un refus faute de liquidites peut disparaitre des le prochain versement.
 * Le memoriser comme un obstacle durable risquerait de bloquer une paire
 * dont le trace est pourtant realisable. Distinguer les echecs de paiement
 * apres la selection des autres refus de construction. */
/* stationA et stationB contiennent des tuiles d'aeroport. Pour retrouver
 * les liaisons existantes, convertir chaque tuile en identifiant de gare.
 * Comparer directement une tuile et un StationID ferait manquer les vols
 * deja proposes entre deux villes. Le nombre de routes sert a la fois
 * au plafond maxRoutes et a la decote de saturation. Une gare non reconnue
 * serait traitee comme vide et recevrait des vols en double. */
/* Delai minimal de sept jours entre deux agrandissements de la flotte.
 * Elle n'est pas derivee du cycle de vol mesure. */
AIR_FLEET_CADENCE_DAYS <- 7;
/* Reserve de fret au sol pour dimensionner l'achat. La valeur initiale -1 est inactive,
 * settings.nut le fixe ensuite a 0. Aucun reglage air_fleet_buffer n'est encore expose. */
AIR_FLEET_BUFFER <- -1;
/* Bras experimental : reutiliser un aeroport rentable pour une nouvelle destination. */
/* Reconstitution du vivier de fret ferroviaire quand la tresorerie reste inutilisee.
 * Les 100000 GBP et deux projets sont les seuils historiques ; ils ne sont pas derives
 * du devis du vivier ou d'un taux de transport mesure. */
REUSE_HUB_IDLE_CASH_MIN <- 100000;
REUSE_HUB_POOL_MIN <- 2;
REUSE_HUB_LAST_MONTH <- -1;
REUSE_HUB_REGEN_NO_PAX <- false;
/* RAIL-SIBLING lot 1 (inconditionnel depuis le 18/11). */
/* Majoration plafonnee (realise/prevu de la ligne mere, %) et seuil de saturation (%).
 * 200/60 sont les bornes historiques de RAIL-SIBLING, pas des limites du moteur. */
RAIL_SIBLING_MAX_REV_PCT <- 200;
RAIL_SIBLING_TRANSPORTED_PCT <- 60;
/* RAIL-OPEN (inconditionnel depuis le 18/11). Seuils de caisse historiques en GBP,
 * sans indexation sur l'inflation ni sur les devis du vivier. */
RAIL_OPEN_MIN_CASH <- 250000;
RAIL_OPEN_CASH_HEADROOM <- 50000;
/* RAIL-CONSIST : rame fret dimensionnee pour ce % de l'offre calibree (100 = historique). */
RAIL_CONSIST_PCT <- 100;
OPEX_AIR_SITE_VALIDITY_STATE <- null;
/* Eviter de doubler la flotte routiere pendant le cycle de construction. */
/* Chiffrer le renouvellement avec le modele de la ligne, meme si le catalogue en prefere un autre. */
/* Plafond physique de la flotte aerienne derive du debit de la piste. */
/* Toujours mettre a jour les references lors de ET_VEHICLE_AUTOREPLACED. */
/* Bilan annuel des changements de references. Le registre reste nul hors sonde. */
PROBE_AUTOREPLACE_ENABLED <- false;
AUTOREPLACE_EVENT_LEDGER <- null;
/* Frequence des evenements. Le registre reste nul hors sonde. */
PROBE_EVENT_EXPOSURE <- false;
EVENT_EXPOSURE_LEDGER <- null;
PROBE_VEHICLE_CRASH_LOG <- false;
PROBE_UNPROFITABLE_LOG <- false;
/* Observe la premiere desserte d'une gare (ET_STATION_FIRST_VEHICLE). */
PROBE_STATION_FIRST_VEH_LOG <- false;
/* Une nouvelle ville ou industrie rend le portefeuille obsolete.
 * Le rafraichissement reactif est rare et evite d'attendre le prochain mois. */
/* Plafond interne historique du pathfinder, en iterations. pathfinder_hard_cap_k n'est
 * plus un reglage et Start() ne remplace pas ces 5000. Ce plafond n'est pas calcule a
 * partir du budget ni du cout mesure d'une iteration. */
HARD_ITERATION_CAP <- 5000;
/* Garde geometrique rail (adoptee le 20/11/2026, sans reglage) : identite [lead, station_exit],
 * refus avant depense des raccords terminaux infermables, memoire des TRKFAIL geometriques
 * persistants, rafraichissement des quais sur un devis STNFAIL (builder_rail.nut). */
/* Revalidation incrementale du vivier (0 parcours initial, 1 index, 2 controle). */
const INCR_REVALIDATE_INDEX = 1;
/* Sondes de tentatives / refus de proximite ferroviaires, OFF par defaut. */
RAIL_FAILURE_AUDIT <- false;
/* Optimisation experimentale des regenerations ciblees industrie : dans le fallback multi-cargo,
 * ignorer un cargo seulement si le catalogue prouve que l'industrie cible n'est ni source d'une
 * paire valide ni puits d'une paire valide pour CE cargo. Defaut 0 pendant qualification. */

/* La sonde de desserte maritime dispose de la carte par blocs. L'ancien reglage
 * de service 0/1 n'existe plus. Aucun consommateur economique n'est branche. */

/* Sonde de desserte maritime dans task_terrain.nut, desactivee a 0 par defaut.
 * WATER_EXPOSURE_SLACK_HOOK indique si la sonde utilise le temps restant du tour. */
WATER_EXPOSURE_PROBE <- false;
WATER_EXPOSURE_SLACK_HOOK <- false;
WATER_EXPOSURE_STATE <- null;

/* Une revision des industries ou des moteurs terrestres ou navals ne regenere que les
 * modes qui en dependent (rail, route, eau). Cette regle est permanente. */

MARGINAL_FLOOR_LEDGER <- null;

/* Sonde incrementale air sous probes bit 17 ou groupe 128.
 * La cle deferred = 0 est creee par OpexLoadSettings dans le bloc deja garde
 * par PROBE_BOTTLENECK_ENABLED. Sonde inactive, le cout d'initialisation reste inchange. */
OPEX_AIR_INC_REBUILD_COUNTS <- { full = 0, targeted = 0, none = 0 };

/* Annee de la derniere generation de projets aeriens consignee par la sonde des creneaux. */
OPEX_AIR_GEN_LOG_YEAR <- -1;

/* La limite de trois lignes par aeroport de correspondance est fixe. Elle ne derive
 * pas du debit mesure de l'aeroport ; air_hub_max_routes n'est plus un reglage. */
AIR_HUB_MAX_ROUTES <- 3;

/* L'A* ferroviaire de rail_path/rail_path.nut (OpexRailPath) a ete ecrit de zero sous
 * GPL v3 en remplacement de la bibliotheque retiree pour incompatibilite de licence. */

/* Recherche ferroviaire A* a heuristique ponderee.
 * Multiplicateur en pourcentage de l'heuristique octile (cost.astar_weight_pct, pris une fois
 * a l'initialisation). 100 = admissible ; > 100 accelere la recherche au prix de traces
 * legerement sub-optimaux. Defaut 120 depuis le 2026-09-24 (decision utilisateur). */
RAIL_ASTAR_WEIGHT_PCT <- 120;
/* Tables de pas de l'A* ferroviaire (rail_path/rail_path.nut), partagees par jeu de couts.
 * Cache d'execution seulement, jamais sauvegarde. */
OPEX_RAIL_PATH_TABLES <- null;



/* Ne relancer la selection dans _removeExpiredSubsidy que si
 * la purge a reellement retire des candidats de subvention. 0 = inconditionnel (historique) ; defaut 1 depuis le 11/10. */

IN_CATALOG_PHASE_DISPATCH <- false;
OPEX_AIR_PHASE_TASK_INDEX <- -1;

/* Insertion par dichotomie dans OpexProjectInsertDefensive pour economiser des opcodes.
 * 0 = insertion lineaire historique (defaut) ; 1 = dichotomie sur cles mises en cache. */
SELECT_BISECT_STAMP <- 0;
/* La taille de carte est connue au chargement des reglages, apres le constructeur. */
LARGE_MAP_SITE_CACHE <- false;
OPEX_LINES_REVISION <- 0;
OPEX_AIR_SITE_EPOCH <- 0;
OPEX_ABANDON_REVISION <- 0;
OPEX_AIR_ROLLBACK_REVISION <- 0;
LARGE_MAP_FILTER_STAMP_ID <- 0;
LARGE_MAP_LAST_MONTH <- -1;
LARGE_MAP_LAST_LINES_REV <- -1;
LARGE_MAP_LAST_SITE_EPOCH <- -1;
LARGE_MAP_LAST_ABND_REV <- -1;
LARGE_MAP_LAST_ROLLBACK_REV <- -1;
LARGE_MAP_LAST_HAS_LINES <- null;
LARGE_MAP_FILTER_HITS <- 0;
LARGE_MAP_FILTER_MISSES <- 0;
LARGE_MAP_LAST_STATS_MONTH <- -1;

/* Un ecart entre le trace groupe et le plan arrete la pose groupee
 * jusqu'au prochain chargement, qui reinitialise cet etat non sauvegarde. */
RAIL_BATCH_TRACE_MISMATCH <- false;

ASYNC_REGEN_ENABLED <- true; // Regeneration asynchrone activee par defaut
ASYNC_KEEP_NON_AIR_ON_INVAL <- false;
CATALOG_EARLY_LAYERS <- null; // Etat de travail prive, reconstruit apres Load.
/* Lorsque la deduction du fret concurrent est active, la generation par tranches et
 * la recherche par bandes retirent la part deja transportee par un rival, comme les producteurs
 * synchrones (OpexEstimRivalAvailableMonthly, economy.nut). */
ASYNC_SUBTRACT_RIVAL_CARGO <- true;  // Deduire le fret deja capte par les concurrents.
/* Delai limite de report d'une intention reactive, soit 365 jours par convention,
 * pas la duree mesuree d'une reconstruction. L'expiration d'une subvention est verifiee
 * separement par AISubsidy.GetExpireDate dans _dispatchReactiveIntention. */
const INTENT_MAX_DEFER_DAYS = 365;

ROAD_SAVED_STOPS_ACTIVE <- false; // Set only by reconciliation after Load.
AIR_GROW_IDLE <- false;
AIR_RENEW_IDLE <- false;     // air_renew_idle : renouvellement des avions paye par la caisse que les projets laissent dormir (air_renew.nut)
AIR_RENEW_FORECAST <- false; // Bit 8 requires a forecast before quoting stock.
AIR_RENEW_BURST <- false; // Bit 4 removes the line quota.
AIR_AIRPORT_UPGRADE <- false; // air_airport_upgrade : aeroports en place agrandis (air_airport_upgrade.nut), defaut 29
FEEDER_SLICE <- false;       // feeder_slice : une ouverture de rabattement par passe (feeder_slice.nut), defaut 0
ASYNC_ABANDON_SKIP_BUMP <- true; // Synchroniser les revisions sans invalider les lignes quand une paire est abandonnee.
OPEX_AIRPORT_TOWN_ACCESS <- 0; // airport_town_access
AIR_CAP_TURNOVER <- 0; // air_cap_turnover, achat au plafond apres vente de lignes entieres
