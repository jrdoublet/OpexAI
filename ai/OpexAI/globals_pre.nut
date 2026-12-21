// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 passe 2 : globales du bloc AVANT require(budget/catalog/...). */
/* Declare avant les require() : catalog.nut consulte ce drapeau dans son cycle annuel. Repli
 * actif jusqu'a la lecture unique de road_mode dans Start(), comme les autres reglages de
 * decision. Le defaut vrai est celui de info.nut ; 0 reconstitue la baseline sans route, dont le
 * chemin d'opcodes reste alors EXACTEMENT celui des campagnes anterieures. */
ROAD_BUILD_ENABLED <- true;
/* V166 : interrupteurs de mode (bancs mono-mode, rail contre rail, air contre air). Un mode a faux
 * ne genere ni candidat ni balayage de catalogue et ne construit rien ; les quatre a vrai = defaut. */
MODE_AIR <- true;
MODE_RAIL <- true;
MODE_ROAD <- true;
MODE_WATER <- true;
/* C77 : laisser catalog construire le premier portefeuille, option lue au constructeur. */
C77_AIR_REGEN_FIX <- true;
OPMAGIC_FIX <- 0; // Initialise par OpexLoadReviewOpcode avant la creation de l'instance.
OPEX_ORIGIN_PASS <- null; // Vue temporaire des lignes durant OpexBuildCandidates.
/* MULTI-1 : promotion experimentale d'une ROUTE deja qualifiee ; 0 preserve strictement l'election. */
/* MULTI-1 second pilot: bounded AIR-over-unprepared-RAIL selection, off by default. */
/* MULTI-1 third pilot: bounded ROAD detours after all historical traces fail. */
/* MULTI-1: passive secondary ROAD freight study. Never enters a real portfolio. */
/* V168 : borne de distance des candidats rail. 160 = defaut (portes A et B du 13/10) ; 0 = derivee
 * du plafond d'A* par la table de noeuds (94 tuiles a 10k) ; N = N tuiles, sans le filtre
 * d'iterations predites. */
V168_RAIL_MAX_DIST <- 160;
RAIL_SITE_BIND <- null; // Temoin de chargement de rail_repair_site.nut (OpexEB6Bind), pas un reglage.
/* La voie 2 d'une ligne GOOD longue peut franchir la voie 1 par un pont court
 * (rail_track2_bridge.nut, ancien v233l_track2_bridge fige a 1). Temoin d'installation,
 * pose par OpexLoadSettings : ce n'est pas un reglage. */
RAIL_T2X_INSTALLED <- false;
/* V269 : relachement tardif du vivier rail (orchestrator.nut, _v217RailRefill). 0 = inerte,
 * N = annees apres le depart (defaut 5 depuis le 20/10, decision utilisateur apres le 40x10
 * GitHub +83,1 k, 24/16, IC95 [-8 k ; +174 k]). Quand le vivier est vide et la caisse oisive,
 * la regeneration V217 accepte le fret jusqu'a V269_RAIL_MAX_DIST tuiles. */
V269_RAIL_LATE_RELAX <- 5;
/* Bornes historiques du relachement V269 : distance en tuiles et caisse en GBP.
 * Elles ne sont derivees ni du revenu/cout de la ligne ni de l'inflation (revue 07/12, 01 Q6). */
V269_RAIL_MAX_DIST <- 250;
V269_IDLE_CASH_MIN <- 1000000;
/* V286 : instantanes de flux RAIL, reglage independent OFF au defaut. */
V286_FLOW_PROBE <- false;
V286_FLOW_LAST_DAY <- -1;
V286_FLOW_CURSOR <- 0;
/* V309 : sondage passif des tours en attente, sans changer l'ordonnanceur. */
V309_IDLE_PROBE <- false;
V309_IDLE_STATE <- null;
AIR_PICKUP_ARMED <- {}; // Live line -> owner, rebuilt on load. len() counts armed lines.
AIR_PICKUP_ORDER <- []; // Same live lines in lineId order, never iterate the object keys.
AIR_PICKUP_RELEASE <- []; // Orders to release after loading a minimal save without its fleet.
/* AIR-CADENCE-SUM : StationID -> somme de avions / aller-retour (jours) ; recalculee au
 * changement de date ou de nombre de lignes, jamais sauvegardee (relue des vehicules). */
AIR_CADENCE_SUM_INDEX <- null;
AIR_CADENCE_SUM_KEY <- "";
AIR_CADENCE_SUM_LOGGED <- {};
V233L_STATE <- null; // Fenetres mensuelles entieres, sauvegardees seulement sous l'option.
V233_FUNNEL_CENTER_TEST <- 1; // 0 = off ; 1 = pre-test d'acceptation au centre de la ville.
/* V294 : ponts/tunnels longs (fige a 20 le 18/11, defaut V294all du 21/10). Les 20 tuiles
 * sont le plafond historique du candidat, pas AIBridge.GetMaxLength(). La recherche A*
 * continue V294b est retiree le 20/11. */
const V294_RAIL_BRIDGE_LEN = 20;
V269_RELAXED <- false;
V269_ON <- false;
/* DIST-BORNES-1 : experiment V276 fret tardif, OFF sur tous les profils. */
/* DIST-BORNES-1 : table unique des fenetres modales, opt-in strictement OFF. */
/* ROAD100 : generation de bus autonome strictement en ROAD seul ; 0 = historique. */
ROAD100_SOLO_PAX <- true; // ROAD100 : candidats PAX route seule (active par defaut sur cette branche)
// Politiques route seule : avant Start, seules celles du chargeur de districts sont disponibles.
ROAD_ONLY <- false;
ROAD_ONLY_STARTED <- false;
ROAD1Y_DIST_BANDS <- true; // ROAD1Y : traces route jusqu'a 128 tuiles, candidats fret par bandes 64-128, 32-63, 7-31
ROAD1Y_DIST_BAND <- -1; // bande courante pendant une generation (-1 = bornes historiques)
ROAD1Y_DIST_BAND_LIMITS <- [[64, 128], [32, 63], [7, 31]];
ROAD1Y_FLEET <- 4; // ROAD1Y : vehicules par paire de quais des la premiere annee (0 = plafond historique ; 4 par defaut sur cette branche)
ROAD1Y_EXTRA_STOPS <- 2; // Quais joints supplementaires, opt-in 0..3.
ROAD1Y_LONG_V3 <- 0; // ROAD1Y-G : trace 192 tuiles, bandes fret inchangees (0 = off, trace 128)
ROAD1Y_PAX_SITES <- true; // ROAD1Y-B : scan natif des sites de bus (modele aeroport)
ROAD_BUS_SITE_CACHE <- {}; // ROAD1Y-B : cache des sites de bus par ville (town.id)
ROAD1Y_MAIL_ON_PAX <- false; // ROAD1Y : ligne MAIL fille sur paire de villes bus PAX rentable
ROAD100_FREIGHT_DIVERSITY <- false; // ROAD100-21 : examiner deux cargos fret supplementaires dans une passe ROUTE, opt-in
RAIL_EB14_OPEN_FIX <- 8; // defaut 8 depuis le 30/11 : jauge de rythme (portes B rail seul 1930 et 1970 passees).
RAIL_SEARCH_POOL_HOLD <- 3; // rail_search_pool_hold (13/12), masque 1/2, defaut 3 depuis le 13/12 (portes B 1930 et 1970) : l'entretien du vivier attend l'A* d'une ligne neuve, lu par settings.nut.
RAIL_LINE_HEALTH_MONTH <- -1; // transitoire : mois (annee * 12 + mois) de la derniere revue d'acceptation, non sauvegarde.
EB14_INITIAL_RAIL_JOB <- false; // transitoire : le prochain Load repart d'une demande neuve.
/* Trace EB14 strictement experimentale (EB14 + probes=258). Jamais sauvegardee. */
EB14_TRACE_SIGN_COUNT <- 0;
EB14_TRACE_SIGN_TYPES <- { E4 = 0, E5 = 0, E6 = 0 };
EB14_TRACE_SELECTED <- {};
/* RAIL-PLATFORM-EXTEND : allongement du quai des lignes fret au plafond de wagons ; 1 = mesure a blanc seule, strict opt-in. */
RAIL_PLATFORM_EXTEND <- 0;
/* RAIL-FILL retire le 20/11 : subsume par RAIL-GROW (rail_fill.nut garde le code partage). */
/* RAIL-GROW : la capacite d'une ligne fret saturee vient d'abord de sa propre rame, strict opt-in. */
RAIL_DENSIFY <- 0;             // bit 1 : boucle, bit 2 : evitement
RAIL_TRACE_STRUCTURE <- 0;     // rail_trace_structure : le traceur V284 franchit deux ouvrages colles (rail_trace_structure.nut)
OPEX_PRICE_HISTORY <- null;   // Cumul des poses depuis Start ou Load, hors sauvegarde.
RAIL_TRACE_PRICE <- 23;        // Reglage retire le 20/12, comportement fige a 23 (ouvrages, sol, heuristique, capital < dette) ; garde pour loan_gate_off.nut (verrous-emprunt-1220, bit 16)
RAIL_NET_PROBE <- 0;          // rail_net_probe : sonde lecture seule de l'invariant I1 (refonte rail lot 0), defaut 0

RAIL_PAX_HUB <- 0;            // 1 : noeuds voyageurs ; 2 : separation rail derivee du rayon de captage.
RAIL_ESTIM_VIVIER <- 0;       // 1 recette voyageurs, 2 vivier, 4 recours mairie, 8 capital de classement par classe et distance, 16 couverture V275 differee avec 2, 32 recette fret.
ESTIM_AGE <- 0;               // estim_age : 1 C121 et apprentissage air, 2 apprentissage rail voyageurs.
OPEX_FLOOR_PASS <- null;      // C80 : sommes locales a une passe, jamais sauvegardees.
OPEX_RAIL_CHOICES <- null;    // Cache physique du catalogue, reconstruit apres Load.
RAIL_DEMOLISH_KEPT <- {};     // rail_demolish_guard : tuile -> gare des tuiles de quai a nous refusees a la demolition (deja la avant la transaction), lue au rollback ; non sauvegardee
RAIL_DEMOLISH_REFUSED <- 0;   // rail_demolish_guard : refus de la garde depuis la remise a zero par le poseur ; un refus fait echouer la pose (plan perime) ; non sauvegarde
RAIL_LOST_SCAN <- true; // rail_lost_guard : une ligne peut porter un train perdu (vrai au demarrage, donc apres un chargement ; leve par OpexRailLostNote, baisse quand l'echantillon ne trouve plus rien)
RAIL_TRACK_TX <- [];          // rail_track_guard : entrees { w = reference faible du chemin, rec = registre de pose (pre, laid, pieces, depots), tenu sous le bit 1 ou DECISION_LOG ; non sauvegarde
AIR_ESTIM_LIGNE <- 0;          // 1 : notes NoAI en octets pour le debit existant C121
RAIL_UPGRADE_QUOTE_NEED <- {}; // transitoire, non sauvegarde : lineId -> dernier besoin exact (voie, quais, depot, rame) refuse pour la caisse ; relu par task_rail.nut
RAIL_DENSIFY_OPTS <- 0;        // rail_densify_opts : 1 releve paresseux, 2 pre-test arriere-quai, 4 nouvel essai d'evitement
/* V207 : part de captage des passagers urbains par le rail (0 = historique 22 %). */
V207_RAIL_PAX_SHARE_PCT <- 0;
/* V207 : second cargo courrier sur les rames passagers rail. */
V207_RAIL_MAIL <- false;
/* V207 : nombre maximal d'arrets de bus traversants joints a chaque gare rail passagers. */
V207_RAIL_PAX_JOINED_STOPS <- 0;
/* Etat effectif V275 : 15 sans AIR, 0 avec AIR, 7 si v275_auto active le paquet. */
V275_RAIL_PAX_MM <- 15;
/* V214 : couts de virage du A* rail a la AAAHogEx (pathfinder.nut, InitializeParameters/__Cost).
 * Defaut 300/1500 adopte sur decision utilisateur le 16/10 apres B 20x10 positif,
 * avec portes A 40x3 et 40x5 non qualifiees. 0 = historique (50 a chaque changement de direction,
 * aucun surcout de coude serre).
 * V214_RAIL_TURN_COST > 0 : entrer dans une diagonale est gratuit, en sortir coute ce montant.
 * V214_RAIL_TIGHT_TURN_COST > 0 : coude de 90 degres pris sur une seule tuile (droite, coin,
 * droite perpendiculaire), 88 km/h en acceleration realiste ; ramene a 100 sous 40 tuiles. */
V214_RAIL_TURN_COST <- 300;
V214_RAIL_TIGHT_TURN_COST <- 1500;
V308_CARTO_PROBE <- 0;  // V308 : mesure passive de cinq motifs sur des blocs 8x8
V308_DONE <- false;
V307_ABND_AUTOPSY <- false;
function OpexV207Active()
{
  // Les trois options V207 sont toujours activees ensemble par settings et V275.
  return V207_RAIL_MAIL;
}
RAIL_ENGINE_VALUE <- 0;          // rail_engine_value, defaut 5 depuis le 17/11, lu par settings.nut (catalog.nut OpexRailLocoBetter)
/* P1 : fenetre de fret long, exclusivement sur C121/C80 ; 0 OFF historique. */
/* V294c : depart glouton a 400 %, repli par segment (porte B 20x10 passee, +58,4 k ;
 * defaut du 21/10, fige le 18/11). */
const V294C_RAIL_WEIGHT_ADAPT = 400;
V216_PROBE <- false;
V211_RIVALS <- false;
V211_LAST_QUARTER <- -1;
/* V262 T10/T15 : annee et date du dernier releve orphelins. Non persistes
 * (un rechargement un 1er decembre peut journaliser une seconde fois).
 * Aucune decision ne lit ces valeurs. */
V262_ORPHAN_YEAR <- -1;
V262_ORPHAN_DATE <- -1;
/* FRONT-PAX-2 : 0 historique, 1 shortlist shadow pure, 2 pilote AIR PASS borne. */
/* P2 : fret rail physiquement pret, echange adjacent sur le seul top-K finance. */
/* Provenance P2 transitoire : invalide les annotations d'une election precedente. */
/* Motif final "cash" d'une passe depuis le dernier passage statue ; la passe peut
 * avoir continue et construit. Vrai au depart (premier mois ignore), non sauvegarde. */
V249_CASH_STOP <- true;
/* Motif final "cash" d'une passe depuis le dernier rafraichissement aerien, meme
 * si elle a continue et construit. Vrai au depart. Pas sauvegarde. */
V252_CASH_STOP <- true;
/* Meme motif final "cash" que V249 depuis le dernier passage campagnes ; la passe
 * peut avoir continue et construit. Vrai au depart. Pas sauvegarde. */
PUB_CASH_STOP <- true;
/* V259 : renouvellement des ponts plus rapides (task_v259.nut). */
V259_BRIDGE_RENEW <- 0;
/* V277 : publication rapide des projets air et filtre indexe de re-selection. */
V277_AIR_PUB_FAST <- 0;
/* V294c : poids heuristique A* rail unifie a toutes les distances, AAA : 200 partout (fige le 18/11). */
const V294_RAIL_WEIGHT_PCT = 200;
/* V294f : sonde A* inverse existante, valeur par defaut adoptee figee a 300 iterations. */
V294_RAIL_REVERSE_PROBE <- 300;
/* V294i : distance railMax des candidats decouplee du plafond d'iterations (fige a 200 le 18/11). */
const V294_RAIL_DIST_DECOUPLE = 200;
/* D4 : duree historique de chargement/dechargement des bus passagers, en jours.
 * Les 6 jours ne viennent pas d'une lecture API ni d'une mesure citee (revue 07/12, 01 Q6). */
const ROAD_PAX_STOP_DWELL_DAYS = 6;
/* D4, extension aerienne : le diagnostic 10 ans x 5 graines
 * (results/diag_road_purpose.json) donne revenu reel/predit median = 1,0427 pour
 * air|pax. Le modele etait donc legerement conservateur. Ce facteur ne touche
 * que le revenu passager aerien, avant le calcul du profit et des scores. */
AIR_PAX_REVENUE_CALIBRATION_PCT <- 104;
/* C27 : Sortir les bonus du numerateur de densite du portefeuille (adopte) */
/* Panneaux de diagnostic : cette initialisation precede OpexLoadSettings. La valeur de jeu
 * vient du bit 2 de probes (defaut probes=0, donc panneaux desactives) ; debug_signs n'est
 * plus un reglage. AILog.Info est aussi capturable avec -d script=4 : les panneaux ne sont
 * pas l'unique canal de mesure (docs/ailog_capturable_debug_script.md). */
DEBUG_SIGNS <- true;
/* V167 : masque du reglage `probes` apres expansion du bit 1 (voir settings.nut). */
OPEX_PROBE_MASK <- 2;
FAIR_PLAY_COURTESY <- false; // Mode courtoisie pour parties normales/humaines (defaut OFF).
IDLE1_SLACK_RESERVE <- 2500; // Marge historique d'opcodes du travail au repos ; cout minimal actuel non mesure (revue 07/12, 01 Q6).
IDLE1_TOWN_CURSOR <- 0;
PO02_LAST_PUBLISH_DATE <- { air = 0, rail = 0, road = 0, water = 0, fleet = 0 };
PO02_DEFER_SINCE <- { road = 0, water = 0, fleet = 0 };
/* Fraicheur/report historiques PO02 : 30 jours pour route/flotte, 90 pour eau et report.
 * Ce sont des approximations de mois/trimestre choisies pour le candidat qualifie ; elles
 * ne lisent ni le calendrier du mois ni AITown.GetGrowthRate (revue 07/12, 11 P3-6). */
PO02_MIN_FRESH <- { road = 30, water = 90, fleet = 30 };
const PO02_MAX_DEFER = 90;
PO02_RETRY <- null; // Transient all-deferred snapshot; never saved.
EB7_LEDGER <- { capexRoad = 0, capexAir = 0, vehBuyAir = 0, lastCash = 0, lastLoan = 0 };
/* Mesure ponctuelle : un panneau par ligne reussie, donc desactivee par defaut pour ne pas
 * changer le profil d'opcodes de la baseline. */
RAIL_COST_PROBE <- false;
/* Symetrique aerien de RAIL_COST_PROBE : un panneau AC| par tentative, reussie ou non. C'est le
 * seul moyen de chiffrer le nivellement et les aeroports batis puis rases (S0 unvicies). */
AIR_COST_PROBE <- false;
/* Symetrique route de RAIL_COST_PROBE/AIR_COST_PROBE, jamais construit avant (docs/taches.md,
 * retrouve le 2026-09-08). Panneau RP| par tentative, reussie ou non (RC| deja pris). */
ROAD_COST_PROBE <- false;
/* C33.2 : Arrets de rabattement joints dans le chantier aeroport */
/* B9/G4 : sonde passive post-chantier du catchment AIR. Defaut 0 : aucune tuile
 * supplementaire n'est inspectee dans le comportement livre. */
AIR_CATCHMENT_PROBE <- false;
/* M3/G12 : sonde passive du choix de materiel avant ROI. Elle n'est jamais lue par les
 * regles de selection ; elle autorise uniquement les comparatifs et logs de diagnostic. */
EQUIPMENT_ROI_PROBE <- false;
/* Plafond historique de deux arrets bus annexes partageant le StationID de l'aeroport.
 * Il ne derive pas de station.station_spread ni du rayon de captage (revue 07/12, 01 Q6). */
AIR_JOINED_STOP_LIMIT <- 2;
/* Early-slot: prioritise profitable air projects that claim a first airport in large towns.
 * The 6 towns / 1000 inhabitants / 50 percent are historical policy values, retained by
 * the 29/10 decision; no derivation from airport throughput or measured rival loss is
 * recorded for those values (review 07/12, 10.9). */
AIR_EARLY_SLOT_TARGET_TOWNS <- 6;
AIR_EARLY_SLOT_MIN_POP <- 1000;
AIR_EARLY_SLOT_BONUS_PCT <- 50;
/* C83.1 : objectif territorial distinct du bonus early-slot historique.
 * L'ablation du 2026-09-24 a teste 24 villes, mais les 18 villes marginales
 * ajoutaient des courses moins propres et degradaient la valeur au 5x6 ;
 * conserver le coeur des 6 plus grandes villes tant qu'un elargissement n'est
 * pas requalifie. */
AIR_C83_TARGET_TOWNS <- 6;
/* Refaire le sac a dos contre la caisse vivante, sans repayer la generation des candidats. */
/* C36.1 : Caching incremental du vivier post-chantier. */
/* Compatibilite de cadence VM apres suppression des flags economy morts. Constante interne, jamais configurable ni vraie. */
/* C39.0 : sonde passive du bus d'invalidation. A 1, les evenements marquent les
 * dependances qui SERAIENT rafraichies et journalisent la passe mensuelle actuelle ;
 * ils ne changent ni sa cadence, ni les candidats, ni les decisions. */
C39_INVALIDATION_PROBE <- false;
/* C39.3 : sonde de l'effet reel d'une invalidation sur le catalogue et le premier projet. */
C39_DECISION_DELTA_PROBE <- false;
/* C39.4 : explique pourquoi un EngineAvailable air n'est pas retenu par les combos. */
C39_AIR_REASON_PROBE <- false;
/* C41.0 : registre passif revision/acquittement pour les futures micro-taches ciblees. */
C41_REVISION_PROBE <- false;
/* Compatibilite d'opcodes des anciens flags WATER tous forces false. Ce slot ne pilote
 * aucune fonctionnalite et ne possede aucun reglage utilisateur. */
/* C41.11 : ledger passif du scheduler. Il n'admet ni ne reporte aucune tache. */
C41_SLACK_LEDGER <- false;
/* C41 : attribution mensuelle du temps du controleur, uniquement pour diagnostic. */
C41_MONTHLY_BUSY_LEDGER <- false;
/* C41.12 : age de fraicheur par couche entre premier salissement coalesce et acquittement. */
C41_STALENESS_LEDGER <- false;
/* C41.13 : croise passivement les couches encore sales avec le reliquat d'opcodes du scheduler.
 * Il ne choisit ni ne reporte aucune tache : il borne d'abord le canal de delestage possible. */
C41_OPPORTUNITY_LEDGER <- false;
/* C41.14 : contrat passif d'admission d'une micro-tache. Le seul pilote declare est le petit
 * refresh water ; ajouter route/rail/air exige d'abord leur point d'entree cible et son cout. */
C41_ADMISSION_LEDGER <- false;
/* V95 item 1 : tours de file selectionnes vs no-op, strictement observatoire.
 * Meme gate que les ledgers C41/C39 : probes bit 10 ou groupe 8, defaut 0. Aucune admission. */
V95_SCHED_IDLE_LEDGER <- false;
/* C41.16 : ventilation passive de la generation de candidats route historique. */
C41_ROAD_CANDIDATE_PROFILE <- false;
/* C41.17 : sous-ventilation passive du fret producteur->accepteur. */
C41_ROAD_FREIGHT_PROFILE <- false;
/* C41.18 : index spatial local des origines fret route deja desservies. */
/* C41.19 : profil passif interne des puits urbains du fret route. */
C41_ROAD_FREIGHT_TOWN_PROFILE <- false;
/* C41.20 : index experimental des puits urbains acceptant le cargo fret. */
/* C41.22 : cout et debit du pipeline rail vers le portefeuille, sans preemption. */
C41_RAIL_PORTFOLIO_PROFILE <- false;
/* C41.23 : ventilation passive de la generation rail pax/fret/classement. */
C41_RAIL_CANDIDATE_PROFILE <- false;
/* C41.24 : sous-ventilation passive des paires passagers rail. */
C41_RAIL_PAX_PROFILE <- false;
/* C41.25 : sous-ventilation passive du helper de candidature pax rail. */
C41_RAIL_PAX_CANDIDATE_PROFILE <- false;
/* C41.26 : sous-ventilation passive de l'economie pax rail. */
C41_RAIL_PAX_ECONOMICS_PROFILE <- false;
/* C41.27 : detail passif vitesse effective dans l'economie pax rail. */
C41_RAIL_PAX_SPEED_PROFILE <- false;
/* C41.28 : detail et reutilisation exacte des calculs de vitesse pax rail. */
C41_RAIL_PAX_SPEED_DETAIL_PROFILE <- false;
/* C41.29 : reutilisation exacte de la vitesse de croisiere pax rail. */
C41_RAIL_PAX_CRUISE_PROFILE <- false;
/* C41.30 : cache de croisiere pax, limite a une generation de candidats rail. */
/* C41.31 : ventilation passive du fret rail. */
C41_RAIL_FREIGHT_PROFILE <- false;
/* C41.32 : cout des candidats dans les deux branches fret rail. */
C41_RAIL_FREIGHT_CANDIDATE_PROFILE <- false;
C41_RAIL_FREIGHT_ECONOMICS_PROFILE <- false;
C41_RAIL_FREIGHT_ECONOMICS_DETAIL_PROFILE <- false;
C41_RAIL_FREIGHT_ECONOMICS_SETUP_PROFILE <- false;
C41_RAIL_FREIGHT_ECONOMICS_CONSIST_PROFILE <- false;
/* C41.37/C41.38 : reutilisation exacte puis cache de croisiere fret, local a une generation. */
C41_RAIL_FREIGHT_CRUISE_PROFILE <- false;
C41_RAIL_FREIGHT_SPEED_DETAIL_PROFILE <- false;
C41_RAIL_FREIGHT_EFFECTIVE_SPEED_PROFILE <- false;
C41_RAIL_FREIGHT_TOWN_GUARDS_PROFILE <- false;
/* C41.4 : sonde strictement passive des vehicules perdus. Contrairement a A7.4,
 * elle n'ecrit ni compteur de ligne ni signe, et n'arme aucune tache. */
C41_VEHICLE_LOST_PROBE <- false;
/* C41.5 : detail rail de C41.4 ; aucune reparation, seulement l'etat observable au Lost. */
C41_RAIL_LOST_PROBE <- false;
/* C54 : inventaire annuel des vehicules via API, strictement inerte hors reglage dedie. */
C54_VEHICLE_ORDERS_PROBE <- false;
/* C41.6 : correlation de topologie persistee des memes Lost rail, sans action. */
C41_RAIL_LOST_TOPOLOGY_PROBE <- false;
/* C41.7 : lecture locale des approches/depots d'une ligne double en Lost, sans route ni mutation. */
C41_RAIL_LOST_PHYSICAL_PROBE <- false;
/* C41.8 : reparation experimentale, idempotente et limitee aux approches simples d'une ligne
 * double ayant reellement emis VehicleLost. */
C41_RAIL_LOST_SIGNAL_REPAIR <- false;
/* C41.9 : sonde locale de connectivite, sans recherche de chemin ni commande. */
C41_RAIL_LOST_CONNECTIVITY_PROBE <- false;
/* C41.10 : reparation transactionnelle du seul raccord manque identifie par C41.9 (une branche
 * candidate non ambigue) -- AITestMode d'abord, commande reelle seulement si le meme raccord
 * reussit en test. */
C41_RAIL_LOST_JUNCTION_REPAIR <- false;
/* C41.46 : separe les opcodes nets d'une tranche _continueRailSearch() de ceux de la tache de
 * file executee dans la MEME passe de _runNextTask (main.nut A4) -- le ledger C41.11 agrege les
 * deux des que _railSearch est non nul en entree de passe. Purement observatoire. */
C41_RAIL_SLICE_LEDGER <- false;
/* C41.47 : pendant de la garde G3S1 (plan en echec) applique au blocage tresorerie --
 * _consumeRailSearch() libere _railSearch des le premier blocage cash au lieu de le garder
 * indefiniment, ce qui debloque _expandRailLines et les AUTRES candidats rail du portefeuille.
 * candidate.railPlan est conserve. Correctif de blocage, pas un arbitrage.
 * ADOPTE au banc officiel 20x10 (2026-09-09) : voir info.nut pour les chiffres. */
/* C41.48 : sonde passive a chaque frontiere de tranche segmentee (CONT/done=false). Rien n'est
 * coupe ; mesure si un test de domination (C41.49) aurait meme l'occasion de se declencher. */
C41_RAIL_DOMINATION_PROBE <- false;
/* C41.49 (reformule 2026-09-10, docs/04_arbitrage_rail_search.md) : sonde passive dans
 * _tryBuildProjects, active seulement pendant une recherche rail (kind=="primary",
 * phase=="search", meme garde que C41.48). Ne coupe rien : mesure si le fallthrough du
 * portefeuille (un candidat rail rejete search_in_progress n'interrompt pas la boucle) essaie et
 * construit deja les alternatives non-rail que C41.48 voit financables a la frontiere -- avant
 * d'ecrire une regle de decision, savoir si elle a deja lieu par defaut. */
C41_PROJECTS_FALLTHROUGH_PROBE <- false;
/* C39.5 : sonde passive de cadence de la tache projects. Le repli 0 ne doit ajouter ni appel
 * d'API ni calcul au chemin livre ; voir docs/05_cadence_projects_rail_search.md. */
C39_PROJECTS_CADENCE_PROBE <- false;
/* C39.6 (docs/05_cadence_projects_rail_search.md S4.3) : mesure le delta date/tick/opcodes d'une
 * passe de _runNextTask, decompose entre la seule tranche A* et la tache de file jouee dans la
 * MEME passe, ventile par nom de tache et par presence de tranche. Reglage NOUVEAU et
 * INDEPENDANT de C41_RAIL_SLICE_LEDGER : ne pas etendre ce dernier, sa mesure est deja publiee.
 * Le repli 0 ne doit ajouter ni appel d'API ni calcul au chemin livre. */
C39_PASS_CLOCK_LEDGER <- false;
/* C49 etape 1 : sonde strictement observatoire de la cause prochaine du projet non bati.
 * Le repli 0 ne doit atteindre ni lecture de tresorerie finale, ni plafond de vehicules, ni
 * allocation de ledger. */
C49_SCARCITY_LEDGER <- false;
/* C55 etape 1 : mesure seule du filtre OR route. Le ledger est nul hors sonde. */
C55_ORIGIN_RELAX_PROBE <- false;
C55_ORIGIN_RELAX_LEDGER <- null;
/* C55 : sonde de tracabilite des revalidations PAX routieres bloquees par une origine deja servie. */
C55_PAX_TRACE_PROBE <- false;
C55_PAX_TRACE_LEDGER <- null;
/* C60 : Sonde d'exposition aux notes municipales. */
C60_TOWN_RATING_PROBE <- false;
C60_TOWN_RATING_LEDGER <- null;
/* C56 : trace immediate du dispatch, nulle hors sonde. */
C56_TASK_TRACE <- false;
C56_LOOP_TICK_COUNT <- 0;
/* C56 : cumul des tranches du travailleur actif (trace seulement). */
C56_WORKER_ACC <- null;
/* C50 : Sonde chronologique legere (tresorerie, profit par ligne, projets batis et refuses). */
C50_CHRONOLOGY_PROBE <- false;
/* C63+C58 : ledger annuel depenses / recettes / occasions. Nul hors sonde. */
C63_INVEST_PROBE <- false;
C63_INVEST_LEDGER <- null;
/* C70 : facteur realise/predit par mode, recalcule au rapport annuel et au rechargement. */
C70_MODE_FACTOR <- { rail = 1.0, road = 1.0, air = 1.0, water = 1.0 };
/* ESTIM-1 : facteur de realisation de la recette avant frais et amortissement.
 * A priori AIR et RAIL de la grille 1970 (docs/estim31_default_validation_20261030.md).
 * Le corpus DUEL 40x10 du 21/10 est l'origine de l'etude des ratios realise/brut, pas une
 * justification de toutes ces valeurs ulterieures (docs/estim1_modele_unifie_20261027.md).
 * Le poids commun actuel 15.0 est en annees-lignes ; les poids empiriques distincts
 * AIR 9, RAIL 36, ROUTE 1 du corpus ne sont pas les poids appliques. WATER reste sans mesure. */
ESTIM_K_R_PRIOR <- { rail = 0.75, road = 0.57, air = 2.00, water = 1.0 };
ESTIM_K_R_PRIOR_WEIGHT <- 15.0;
ESTIM_K_R <- { rail = 0.75, road = 0.57, air = 2.00, water = 1.0 };
/* ESTIM-1 : profil RAIL fige par distance, centre sur le ratio historique 0.92
 * du corpus (pas sur le prior rail courant 0.75 sous le bit 1). L'apprentissage en jeu
 * conserve un seul facteur de niveau. */
ESTIM_RAIL_KR_PROFILE_A <- 0.5722990662;
ESTIM_RAIL_KR_PROFILE_B <- 0.00258519378;
/* Recette RAIL realisee / predite du corpus DUEL 40 x 10 du 21/10 (docs/estim1_modele_unifie_20261027.md:144) :
 * centre du profil ci-dessus, diviseur de OpexEstimRailRevenueFactor. */
ESTIM_RAIL_KR_PROFILE_CENTER <- 0.92;
ESTIM_RAIL_KC_A <- 1.0778667894;
ESTIM_RAIL_KC_B <- 0.00324189259;
ESTIM16_RAIL_SCORE_TRACES <- 0;
/* C69 etape 1 : sonde passive goulot de decision P / max(C, F*tau). */
/* Annee de depart de la compagnie (sauvegardee via _startYear) : base des calculs C69/C75 de F et
 * de tau. 1970 n'est qu'un repli, pose avant Start(). */
OPEX_START_YEAR <- 1970;
C69_BOTTLENECK_PROBE <- false;
/* C69 : le levier permanent exige le suivi des dates de chantier pour tau. */
C69_BUILD_DATES <- null;
C69_PENDING_FOLLOWUPS <- null;
C69_BUILD_PASS_COUNT <- 0;
C69_LAST_AFFORDABLE <- null;
C69_LAST_KDEC_DATA <- null;
/* C72 : sonde passive du choix d'avion (C69 etape 1) */
C69_CACHED_KDEC_DATE <- -1;
C69_CACHED_KDEC_VALUE <- 0;
C69_PLANE_CHOICE_CALLS <- 0;
C69_PLANE_CHOICE_DIFFER_ROI <- 0;
C69_PLANE_CHOICE_DIFFER_C69 <- 0;
/* C73 : sonde passive du vivier avant selection et des passes du portefeuille */
C73_VIVIER_LEDGER <- null;
/* V93 fige : pas de plancher a 600 habitants pour poser un aeroport. Les 100 habitants
 * sont un seuil historique de hameau, sans derivation de la production/capacite d'un avion
 * dans le code (revue 07/12, 01 Q6) ; ce n'est pas un reglage. */
V93_AIRPORT_MIN_POP <- 100;
V278_AIR_LAZY_SITES <- false;
V278_AIR_VALIDITY <- null;
V278_AIR_EPOCH <- 0;
/* C96 : plafonds historiques de recherche de sites (4 valides, 1 anneau de plus).
 * Pas de calibration actuelle du cout par site citee dans la revue 07/12, 01 Q6. */
C96_AIR_SITE_MAX_VALID <- 4;
C96_AIR_SITE_EXTRA_RINGS <- 1;
/* Cout cumule des recherches de site, meme interrompues, hors Save. */
AIR_SITE_OPS_MARK <- null;
AIR_SITE_SEARCH_OPS <- 0;
AIR_SITE_SEARCH_CALLS <- 0;
C117_AIR_SAMPLE_DAYS <- 2; // Pas historique de mesure en jours ; compromis de quantification/cout, pas cadence derivee du moteur.
C117_AIR_LAST_DATE <- -1;
C117_AIR_LINE_STATE <- {};
C117_AIR_VEHICLE_STATE <- {};
/* P3 : trois fenetres C117 transitoires par ligne, sans Save/Load ni lecture en OFF. */
/* Serie des appareils gagnants par type d'aeroport, pour le journal C121_GE. */
C121_GAME_ENGINE_STATE <- {};
/* Seuils historiques du classifieur C121 : proportions pour mille, nombre de lignes et
 * annees d'observation. Aucun dimensionnement statistique cite (revue 07/12, 01 Q6). */
C121_AIR_PROJECT_REALIZATION_MIN_CONTESTABLE_PERMILLE <- 650;
C121_AIR_PROJECT_REALIZATION_MAX_OPEN_PERMILLE <- 200;
C121_AIR_PROJECT_REALIZATION_MIN_PRESSURED <- 3;
C121_AIR_PROJECT_REALIZATION_CLASSIFY_YEARS <- 2;
C121_AIR_PROJECT_REALIZATION_YEARS_OBSERVED <- 0;
/* -1 = observation/non classe, 0 = race, 1 = efficiency. Une fois classe,
 * le regime reste stable pour eviter qu'une politique modifie son propre
 * signal de classification. */
C121_AIR_PROJECT_REALIZATION_REGIME <- -1;
C121_AIR_PRESSURE_ACCUM <- null;
C121_AIR_PRESSURE_PREV <- null;
C122_AIR_REGIME_SHADOW <- false;
/* C122.4 : sonde locale de menace territoriale. Elle ne cree aucune politique :
 * elle relie seulement une transition C83 remaining=1 a un projet AIR deja
 * vivant/finance, puis suit le meme TownID jusqu'a claimed/lost. */
C122_AIR_THREAT_PROBE <- false;
C122_AIR_THREAT_WATCH <- {};
C122_AIR_THREAT_SEQ <- 0;
C121_AIR_ENGINE_CAPACITY_OBS <- {};
/* C121 : calibration recente du revenu des NOUVELLES lignes, par bras. Le
 * cold-start reste 1.0. Le rapport annuel remplace ensuite cette valeur par une
 * moyenne recente realise/brut, lisible en O(1) pendant le scoring. */
C121_AIR_REALIZATION_FACTOR <- { newpair = 1.0, hubsite = 1.0, hubhub = 1.0 };
C121_AIR_REALIZATION_MIN_LINES <- 2; // Minimum historique d'echantillon, sans seuil de precision mesure (revue 07/12, 01 Q6).
/* Cache transitoire reconstruit au rapport annuel et apres Load. */
AIR_P0_DIRECT_REALIZATION_ACTIVE <- false;
C121_AIR_P0_DIRECT_FACTOR <- { hubsite = 1.0, hubhub = 1.0 };
/* Diagnostic agrege de cout du chemin causal C121 pendant une passe AIR.
 * La table est recreee a chaque planification (ou conservee dans resumeState
 * pour une passe slicee) et ne participe a aucune decision. */
C121_AIR_PLAN_PERF <- null;
/* Sondage opcodes boucle (probes bit 11 ou groupe 8) : agregats annuels. */
PROBE_LOOP_OPS <- false;
/* Intervalles dates des micro-taches (probes bit 12 ou groupe 8). Defaut 0. */
PROBE_SPAN_TRACE <- false;
/* F-EVENT-BACKLOG-01 : sonde passive de la file d'evenements. Defaut 0. */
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
OPEX_LOOP_PROF_TICK0 <- 0;
C121_AIR_FIRST_LIVE_GROWTH_PHASE_YEARS <- 0;
C121_AIR_FIRST_LIVE_STATE <- {};
C121_CATALOG_FIRST_YEAR_ACTIVE <- false;
/* Derive du monde, volontairement absent de Save(). */
C121_CATALOG_CACHE <- {};
C121_CATALOG_AIRPORT_PRICES <- {};
C121_CATALOG_AIRPORT_REV <- {};
C121_CATALOG_STATION_REV <- {};
C121_CATALOG_STATION_LINES <- {};
C121_CATALOG_HUB_LEARN_REV <- {};
C121_CATALOG_AIRPORT_LEARN_REV <- {};
C121_CATALOG_ARM_LEARN_REV <- {};
C121_CATALOG_TOWN_PRIORITY <- {};
C121_CATALOG_TOWN_REV <- {};
C121_CATALOG_TOWN_POP <- {};
C121_CATALOG_TOWN_PROD <- {};
C121_CATALOG_TOWN_CURSOR <- 0;
C121_CATALOG_TOWN_BATCH_DATE <- -1;
/* Snapshot endpoint C121 limite a une passe de planification AIR. Un meme site
 * (ancre/type/cargo/etat de reutilisation) est evalue une fois puis reutilise
 * pour toutes les paires de cette passe. */
C121_AIR_ENDPOINT_CACHE <- null;
/* C121 timing adaptatif : chaque station publie une moyenne du residu
 * operationnel observe sur une fenetre recente d'environ un trimestre.
 * Le residu reste signe pendant l'accumulation pour ne pas biaiser la
 * quantification de C117 (echantillonnage tous les 2 jours) ; seule
 * l'estimation publiee, interpretee comme un delai, est bornee a >= 0. */
C121_AIR_HUB_DELAY_STATE <- {};
C121_AIR_HUB_DELAY_WINDOW_DAYS <- 91; // Un trimestre approche : partie entiere de 365 / 4 jours, pas le trimestre calendaire courant.
C121_AIR_HUB_DELAY_MIN_OBS <- 2; // Minimum historique de deux observations ; dispersion non utilisee pour dimensionner ce seuil.
C121_AIR_HUB_DELAY_UPDATE_OPS <- 0;
C121_AIR_HUB_DELAY_UPDATE_SAMPLES <- 0;
/* Cargo passagers retenu pour le catchment de site. -1 tant qu'il n'est pas connu. */
AIR_DEMAND_PAX_CARGO <- -1;
/* C75 : plusieurs chantiers par passe en phase riche tant que Capital < K_pass et Capital <= Disponible. */
/* C75 bis : autorise une seule nouvelle ligne financable a franchir K_pass par passe. Defaut 0. */
C75_KPASS_BYPASS_LEDGER <- null;
C75_KPASS_BYPASS_LEDGER_YEAR <- -1;
/* Facteur interne de financement rail applique dans OpexProjectFinanceCapital.
 * Decision du 26/09 : 100 %, soit aucune majoration ; le reglage a ete retire. Les
 * corrections du cout estime ESTIM restent distinctes de ce facteur de financement. */
RAIL_FINANCE_BIAS_PCT <- 100;
C75_PASS_DATES <- null;
C75_YEAR_LEDGER <- null;
/* C76 : sonde passive de la regeneration du vivier sous C39_INVALIDATION_PROBE */
C76_PREV_STATE <- null;
C76_YEAR_LEDGER <- null;
C76_EVENTS_SINCE_PREV <- null;
/* C78 : sonde passive de la fenetre entre le premier et le second aeroport adverse d'une ville.
 * Opex publie son vivier AIR a chaque passage projects ; le harnais shared fournit les build_date AAA. */
C78_SLOT_INTERCEPT_PROBE <- false;
C78_SLOT_PASS_COUNTER <- 0;

/* Tunnel mensuel candidats/acceptes/finances/tentes/construits. Defaut 0 : un AILog
 * par passe projects, sans changer la selection. */
MONTHLY_FUNNEL <- false;
C50_REFUSE_CACHE <- {};
C50_NON_EXPANSION_LEDGER <- null;
/* C50b : test causal du seuil de backlog avant doublement d'une ligne rail existante. */
/* air_fleet_probe : _resizeAirFleets n'emet que ses SUCCES (FG|). Quand une ligne aerienne
 * n'grandit pas, la cause est invisible. FR| donne le premier refus rencontre, une fois par ligne
 * et par an. */
AIR_FLEET_PROBE <- false;
/* AIR-FLOTTE-1 : seule la sonde dediee permet le scan du vivier aux achats AIR. */
AIR_FLOTTE1_SHADOW <- false;
AIR_FLOTTE1_KDEC <- -1;
AIR_FLOTTE1_KDEC_TICK <- -1;
/* Memoire ephemere de la derniere passe : ne modifie aucune decision. */
AIR_FLOTTE1_RAIL_PATH <- null;
/* Sonde de tension : aucun calcul ni journal supplementaire sur le chemin par defaut. */
TENSION_PROBE <- false;
/* Garde unique du logger de portefeuille : evite un OR supplementaire dans le chemin chaud. */
PORTFOLIO_LOG <- false;
/* C45 : persistance complete de l'etat de decision. Defaut aligne sur info.nut (custom_value = 1),
 * adopte au banc officiel 20x10 apparie -- les vingt graines identiques au bit pres. */
SAVE_FULL_STATE <- true;
/* C34.1 : construction aerienne arbitree par le portefeuille seul (1) au lieu de la tache dediee. */
/* C34.2 : croissance de flotte aerienne arbitree par le portefeuille (1) au lieu de la tache dediee. */
/* C32 : bonus forfaitaires de classement du fret. 0 = supprimes. */
/* Devis reel par AITestMode + AIAccounting avant engagement (docs/taches.md C7). */
/* F-RAIL-ECON-01 : prise en compte du cout du depot dans le capital d'infrastructure rail. */
/* RAIL-DEPOT masque 0..15 (defaut effectif 3 lu par settings.nut): 1 = gorge depart,
 * 2 = arrivee B, 4 = evitements, 8 = intermediaires, 15 = tout. */
/* REVUE-AIR-P1 (09/12) : air_review_fix, masque, defaut 0, lu par settings.nut. Bit 1 (P1-4) : service de piste
 * AT_LARGE au sens du moteur (pas axiaux a pleine vitesse, diagonaux a 3/4) et pas comptes sur airport_movement.h
 * (OpexC121AirportRunwayServiceDays) ; bit 2 (P1-5) : un renfort V161 verrouille garde le moteur de son devis
 * (OpexAirAddPlane). */
AIR_REVIEW_FIX <- 1;  // defaut 1 depuis le 10/12 (bit 1 seul : portes B 1930 et 1970 ; bit 2 non adopte)
/* Revue 07/12, lot D (revue_p2_fix, masque 0..3, defaut 3 depuis le 18/12, portes #144 et #145, lu par settings.nut) :
 * bit 1 (08 P2-1) = revenu par unite non tronque (OpexCargoIncomeUnit) dans l'economie rail et route ;
 * bit 2 (08 P2-3) = voirie neuve comptee deux pieces de route par tuile, comme les feeders. */
REVUE_P2_FIX <- 3;
/* P0-7 : flotte route au bout B pour V249 et PUB. */
OPEX_ENDB_INDEX <- null; // Environnement V249 une fois OpexConfigureEndB actif.
// Lot S : 1 lignes ecartees, 2 accidents, 4 reprise des envois au depot.
// Bit 8 : restaurer l'etat des revisions consommees apres l'autotest C76 ; defaut 7 conserve.
SAVE_REVIEW_FIX <- 7;
/* Vitesse API directe : 1 = avion parent des feeders, 2 = bornes d'epoque, 4 = navires.
 * Bit 8 : borne d'offre de l'avion (OpexAirSupplyDominanceDistance, candidates.nut), qui
 * remplace la separation modale que l'erreur d'unite produisait par accident. */
SPEED_UNITS_FIX <- 15;  // defaut 15 depuis le 10/12 (portes B 1930 et 1970)
AIR_SUPPLY_BOUND_CACHE <- { year = -1, towns = -1, routes = -1, value = 0 };
MAGIC_FIX <- 47;
LOAN_GATE_OFF <- false;       // Ignore the loan and its repayment floor for spending decisions only.
INVEST_ARBITRAGE <- false;    // invest_arbitrage, defaut 0, lu par settings.nut (invest_arbitrage.nut)
RAIL_DEPOT_PLACE <- 0;
MODE_PRIO_STATE <- 0;            // decision de l'annee de depart, sauvegardee (mode_prio.nut)
MODE_PRIO_RA <- 0;               // meilleur rendement air neutre vu, pour mille, sauvegarde
MODE_PRIO_ABSORB <- 0;           // mode_prio_absorb, defaut 0, lu au chargement par settings.nut (mode_prio_absorb.nut)
MODE_PRIO_ABSORB_NEED <- 0;      // capital de la meilleure ligne air payable, releve a chaque selection pendant la retenue
MODE_PRIO_ABSORB_DATE <- -1;     // verdict en cache : date du calcul
MODE_PRIO_ABSORB_CASH <- 0;      // verdict en cache : caisse du calcul
MODE_PRIO_ABSORB_FREE <- false;  // verdict en cache : air libere ; recalcule des comptes, non sauvegarde
/* Valeur par defaut de script.script_max_opcode_till_suspend, confirmee dans
 * src/table/settings/script_settings.ini (docs/mecanique_jeu.md, section 15.4).
 * Hypothese de comptage fixe, egalement declaree dans budget.nut ; aucune lecture API ici. */
OPS_PER_TICK <- 10000;
_budgetSignIds <- {};
_currentTaskName <- null;
_currentTaskLogged <- false;
/* Reserve de tresorerie dynamique : adaptee a la taille de la flotte pour liberer le capital
 * des les premieres annees (15 000 GBP au lieu de 50 000 GBP) et eviter les soldes oisifs. */
/* P1 : financement des devis non reels : rail 1.0, route 1.21 depuis la decision du 26/09 ;
 * implementation commune dans projects_finance.nut. Aucun multiplicateur sur un devis reel. */
/* P4 : n'exclut de la memoire d'abandon que les refus transitoires de caisse
 * (CASH / ERR_NOT_ENOUGH_CASH) survenus apres le garde du portefeuille. Reglage
 * ajoute le 2026-09-08 uniquement pour isoler P4 au banc factoriel P1xP3xP4 sans
 * dupliquer d'arbre Git ; 0 reproduit le comportement historique pre-P4. */
/* docs/taches.md S3 undecies (2026-09-03) : les lignes aeriennes rangent des TUILES d'aeroport
 * dans stationA/stationB, mais le code de hub de builder_air.nut les lisait comme des StationID.
 * Consequence mesuree graine 42 : la garde `alreadyConnected` toujours fausse -> NEUF liaisons sur
 * la meme paire de villes en 3 ans, plafond maxRoutes inoperant, et decote de saturation
 * `/(routes+1)` toujours divisee par 1. 1 = resolution correcte tuile -> StationID ;
 * 0 = comportement casse d'avant le 2026-09-03, pour que le banc puisse chiffrer l'ecart. */
/* C15 : cadence minimale historique d'agrandissement : 7 jours, soit une semaine.
 * Elle n'est pas derivee du cycle de vol mesure (revue 07/12, 01 Q6). */
AIR_FLEET_CADENCE_DAYS <- 7;
/* C14 : tampon de cargo au sol pour achat proportionnel. -1 est l'initialisation inactive ;
 * settings.nut le fixe ensuite a 0. Aucun reglage air_fleet_buffer n'est encore expose. */
AIR_FLEET_BUFFER <- -1;
/* Bras experimental : reutiliser un aeroport rentable pour une nouvelle destination. */
/* V217 : recharge du vivier rail (fret seul) sur tresorerie oisive, figee le 18/11.
 * Les 100000 GBP et deux projets sont les seuils historiques ; ils ne sont pas derives
 * du devis du vivier ou d'un taux de transport mesure (revue 07/12, 01 Q6). */
V217_IDLE_CASH_MIN <- 100000;
V217_POOL_MIN <- 2;
V217_LAST_MONTH <- -1;
V217_REGEN_NO_PAX <- false;
/* RAIL-SIBLING lot 1 (inconditionnel depuis le 18/11). */
/* Majoration plafonnee (realise/prevu de la ligne mere, %) et seuil de saturation (%).
 * 200/60 sont les bornes historiques de RAIL-SIBLING, pas des limites du moteur. */
RAIL_SIBLING_MAX_REV_PCT <- 200;
RAIL_SIBLING_TRANSPORTED_PCT <- 60;
/* RAIL-OPEN (inconditionnel depuis le 18/11). Seuils de caisse historiques en GBP,
 * sans indexation sur l'inflation ni sur les devis du vivier (revue 07/12, 01 Q6). */
RAIL_OPEN_MIN_CASH <- 250000;
RAIL_OPEN_CASH_HEADROOM <- 50000;
/* RAIL-CONSIST : rame fret dimensionnee pour ce % de l'offre calibree (100 = historique). */
RAIL_CONSIST_PCT <- 100;
AIR0310_SITE_VALIDITY_STATE <- null;
/* E10 : Correctif du doublement de flotte routiere au cycle de construction */
/* C26a : Pricer l'avion de la ligne lors du refleet au lieu du meilleur avion du catalogue */
/* C16 : Plafond physique de flotte aerienne derive de la cadence d'absorption de la piste */
/* C52 : le remappage ET_VEHICLE_AUTOREPLACED est inconditionnel. */
/* C52 : sonde annuelle des remappages; le ledger reste nul hors sonde. */
C52_AUTOREPLACE_LOG <- false;
C52_AUTOREPLACE_LEDGER <- null;
/* C52 : sonde passive de frequence des evenements. Le ledger reste nul hors sonde. */
C52_EVENT_EXPOSURE_PROBE <- false;
C52_EVENT_EXPOSURE_LEDGER <- null;
C52_CRASH_LOG <- false;
C52_UNPROFITABLE_LOG <- false;
/* C52 #7 : sonde ET_STATION_FIRST_VEHICLE */
C52_STATION_FIRST_VEHICLE_LOG <- false;
/* P3 / A7.5 : une nouvelle ville ou industrie rend le portefeuille obsolete.
 * Le rafraichissement reactif est rare et evite d'attendre le prochain mois. */
/* Plafond interne historique du pathfinder, en iterations. pathfinder_hard_cap_k n'est
 * plus un reglage et Start() ne remplace pas ces 5000. Ce plafond n'est pas calcule a
 * partir du budget ni du cout mesure d'une iteration (revue 07/12, 01 Q6). */
HARD_ITERATION_CAP <- 5000;
/* Garde geometrique rail (adoptee le 20/11/2026, sans reglage) : identite [lead, station_exit],
 * refus avant depense des raccords terminaux infermables, memoire des TRKFAIL geometriques
 * persistants, rafraichissement des quais sur un devis STNFAIL (builder_rail.nut). */
/* V156 : Revalidation incrementale du vivier indexee (0 historique, 1 indexee, 2 controle). */
const INCR_REVALIDATE_INDEX = 1;
/* Sondes de tentatives / refus de proximite ferroviaires, OFF par defaut. */
RAIL_FAILURE_AUDIT <- false;
/* Optimisation experimentale des regenerations ciblees industrie : dans le fallback multi-cargo,
 * ignorer un cargo seulement si le catalogue prouve que l'industrie cible n'est ni source d'une
 * paire valide ni puits d'une paire valide pour CE cargo. Defaut 0 pendant qualification. */

/* C67.4 : carte par blocs disponible au service C67.6 ; l'ancien reglage
 * de service 0/1 n'existe plus. Aucun consommateur economique n'est branche. */

/* C67.6 : sonde passive d'exposition eau (task_terrain.nut), 0 = absente (defaut).
 * C67_SLACK_HOOK vaut vrai si au moins un service C67 utilise le reliquat de tick. */
C67_WATER_EXPOSURE <- false;
C67_SLACK_HOOK <- false;
C67_WATER_EXPO <- null;

/* C80 tranche 4 : sous C76, une couche industries ou moteurs non aeriens ne regenere que les
 * modes qui en dependent (rail, route, eau). Ce chemin est permanent, sans interrupteur C80. */

C80_MARGINAL_FLOOR_LEDGER <- null;

/* Sonde incrementale air sous probes bit 17 ou groupe 128.
 * La cle deferred = 0 est creee par OpexLoadSettings dans le bloc deja garde
 * C69_BOTTLENECK_PROBE : aucun opcode ajoute a l'initialisation sonde coupee. */
C80_AIR_INC_COUNTS <- { full = 0, targeted = 0, none = 0 };

/* C78 etape 2 : annee de la derniere generation aerienne journalisee par la sonde C78 etape 2. */
C78_GEN_LOG_YEAR <- -1;

/* V86 : plafond interne historique de trois routes par aeroport hub. Ce reliquat ne derive
 * pas du debit mesure de l'aeroport ; air_hub_max_routes n'est plus un reglage. */
AIR_HUB_MAX_ROUTES <- 3;

/* PUB-05b (23/11) : l'A* rail est rail_path/rail_path.nut (OpexRailPath), ecrit de zero sous
 * GPL v3 ; il remplace pathfinder_v90/ (V90, V129, V296), retire faute de licence compatible. */

/* V91 : heuristique ponderee A* rail (weighted A*).
 * Multiplicateur en pourcentage de l'heuristique octile (cost.astar_weight_pct, pris une fois
 * a l'initialisation). 100 = admissible ; > 100 accelere la recherche au prix de traces
 * legerement sub-optimaux. Defaut 120 depuis le 2026-09-24 (decision utilisateur). */
V91_ASTAR_WEIGHT_PCT <- 120;
/* PUB-05b : tables de pas de l'A* rail (rail_path/rail_path.nut), partagees par jeu de couts.
 * Cache d'execution seulement, jamais sauvegarde. */
OPEX_RAIL_PATH_TABLES <- null;



/* F-EVENT-BACKLOG-01 : ne relancer la reselection dans _c77RemoveSubsidy que si
 * la purge a reellement retire des candidats de subvention. 0 = inconditionnel (historique) ; defaut 1 depuis le 11/10. */

V147_IN_PHASE <- false;
V147_TASK_BASE <- -1;

/* V154 : insertion par dichotomie dans OpexProjectInsertDefensive (optimisation opcodes).
 * 0 = insertion lineaire historique (defaut) ; 1 = dichotomie sur cles mises en cache. */
SELECT_BISECT_STAMP <- 0;
/* La taille de carte est connue au chargement des reglages, apres le constructeur. */
V279_LARGE_MAP <- false;
OPEX_LINES_REVISION <- 0;
OPEX_AIR_SITE_EPOCH <- 0;
OPEX_ABANDON_REVISION <- 0;
OPEX_AIR_ROLLBACK_REVISION <- 0;
V279_FILTER_STAMP_ID <- 0;
V279_LAST_MONTH <- -1;
V279_LAST_LINES_REV <- -1;
V279_LAST_SITE_EPOCH <- -1;
V279_LAST_ABND_REV <- -1;
V279_LAST_ROLLBACK_REV <- -1;
V279_LAST_HAS_LINES <- null;
V279_HITS <- 0;
V279_MISSES <- 0;
V279_LAST_STATS_MONTH <- -1;

/* V296a : vrai apres un trace groupe different du trace prevu ; arrete la pose groupee
 * jusqu'au prochain chargement, qui reinitialise cet etat non sauvegarde. */
V296A_MISMATCH <- false;

PO01C_REGEN_SPLIT <- true; // PO-01c : defaut adopte le 23/10
PO01C_KEEP_NON_AIR <- false;
/* REVUE P0-2 (09/12) : rival_fix_po01c, defaut 0. A 1, les copies PO01C (po01c_generators.nut) et
 * EB-14 (po01c_regen.nut) retirent la part deja transportee par un rival, comme les producteurs
 * synchrones (OpexEstimRivalAvailableMonthly, economy.nut). */
RIVAL_FIX_PO01C <- true;  // rival_fix_po01c, defaut 1 depuis le 10/12 (portes B 1930 et 1970)
/* Borne historique de report d'une intention C77 : une annee conventionnelle de 365 jours,
 * pas la duree mesuree d'une reconstruction. L'expiration d'une subvention est verifiee
 * separement par AISubsidy.GetExpireDate dans _dispatchReactiveIntention. */
const C77_INTENT_DEFER_DAYS = 365;

ROAD1Y_SAVED_STOPS <- false; // Set only by reconciliation after Load.
FEEDER_SLICE <- false;       // feeder_slice : une ouverture de rabattement par passe (feeder_slice.nut), defaut 0
PFIX_PO01C_ABANDON_ACK <- true; // PFIX P2-1 : defaut 1 depuis le 04/12 (PUB-25, porte B multimodale neutre), eviter bump lines sur abandon et synchroniser _c76ModeConsumed
