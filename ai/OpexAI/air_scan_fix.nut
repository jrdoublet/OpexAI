// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* air_scan_fix (masque, defaut 31 depuis le 22/12, lu par OpexLoadAirScanFix) : balayage aerien COMPLET.
 * Constat : apres la premiere annee il ne
 * finit presque jamais, et la liste de projets aeriens se vide.
 * Bit 1 : chaque tranche recoit une part egale de la boucle, comptee apres ses frais fixes.
 * Bit 2 : les emplacements sont refaits a chaque releve des aeroports (parcours exhaustif garde).
 * Bit 4 : passe courte, une proposition par place libre, la plus peuplee par ligne d'abord. Finie,
 *   elle veille : une ligne neuve la reveille, l'annee neuve ou un avion neuf la fait rouvrir.
 * Bit 8 : un creneau de ville deja a nous n'est plus propose (Medium et Easy, tous les ans).
 * Bit 16 : aucun balayage ne propose de ligne entre deux de nos aeroports dont les places depassent
 *   deja les voyageurs (tous les ans).
 * Les bits 1, 2 et 4 attendent la deuxieme annee et ne touchent que le balayage aerien : le curseur
 * marque (scanFix) distingue ses appels des balayages cibles, synchrones et asynchrones. */

// Bit 4 : ouverture de la passe precedente, posee pendant un pas du balayage seulement.
AIR_SCAN_CUTOFF <- null;
// Bits 4 et 16 : voyageurs sans place de chaque aeroport deja compte par la passe en cours.
AIR_SCAN_SPARE <- {};

AIR_SCAN_INSTALLED <- false;
// Places par ville libre et type, selon le creneau autorise par la difficulte.
const SCAN_FREE_TOWN_ROOM = 1;
// Charge marginale d'une proposition, une ligne de plus au depart.
const SCAN_PROPOSED_ROUTE = 1;

function OpexScanInstall(mask)
{
  if (AIR_SCAN_INSTALLED || !mask) return;
  AIR_SCAN_INSTALLED = true;
  if (mask & 7) {
    ::OpexAirContinueRebuildBeforeScanned <- OpexAirContinueRebuild;
    ::OpexAirContinueRebuild = OpexAirContinueRebuildScanned;
  }
  if (mask & 1) {
    ::OpexAirPlansStepPrepareBeforeScanned <- OpexAirPlansStepPrepare;
    ::OpexAirPlansStepPrepare = OpexAirPlansStepPrepareScanned;
    ::OpexAirPlansHubDiscoveryPhasePreScanned <- OpexAirPlansHubDiscoveryPhase;
    ::OpexAirPlansHubDiscoveryPhase = OpexAirPlansHubDiscoveryPhaseScanned;
  }
  if (mask & 6) {
    ::OpexAirPlansDiscoverHubsBeforeScanned <- OpexAirPlansDiscoverHubs;
    ::OpexAirPlansDiscoverHubs = OpexAirPlansDiscoverHubsScanned;
  }
  if (mask & 4) {
    ::OpexAirPlansStepFindSitesBeforeScanned <- OpexAirPlansStepFindSites;
    ::OpexAirPlansStepFindSites = OpexAirPlansStepFindSitesScanned;
    ::OpexAirPlansStepNewPairsBeforeScanned <- OpexAirPlansStepNewPairs;
    ::OpexAirPlansStepNewPairs = OpexAirPlansStepNewPairsScanned;
    ::OpexAirPlansHubToSitePhaseBeforeScanned <- OpexAirPlansHubToSitePhase;
    ::OpexAirPlansHubToSitePhase = OpexAirPlansHubToSitePhaseScanned;
    ::OpexAirPlansHubToHubBeforeScanned <- OpexAirPlansHubToHub;
    ::OpexAirPlansHubToHub = OpexAirPlansHubToHubScanned;
    ::OpexAirRepricePublishedPlanBeforeScanned <- OpexAirRepricePublishedPlan;
    ::OpexAirRepricePublishedPlan = OpexAirRepricePublishedPlanScanned;
    ::OpexAirCatalogCanContinueBeforeScanned <- OpexAirCatalogCanContinue;
    ::OpexAirCatalogCanContinue = OpexAirCatalogCanContinueScanned;
  }
  if (mask & 8) {
    ::OpexAirFindSiteBeforeScanned <- OpexAirFindSite;
    ::OpexAirFindSite = OpexAirFindSiteScanned;
    ::OpexAirSiteStillBuildableBeforeScanned <- OpexAirSiteStillBuildable;
    ::OpexAirSiteStillBuildable = OpexAirSiteStillBuildableScanned;
  }
  if (mask & 16) {
    ::OpexAirScanRoutePlaneEnginesPreScanned <- OpexAirScanRoutePlaneEngines;
    ::OpexAirScanRoutePlaneEngines = OpexAirScanRoutePlaneEnginesScanned;
  }
}

// Marquer le curseur d'une passe neuve, ou de celle que la premiere annee a laissee ouverte.
function OpexScanBegin(owner, task, s, year)
{
  // Une passe ouverte l'an passe est coupee sans dater la suivante.
  local fresh = s.cursor.len() == 0 && s.generationStartYear == year;
  local today = AIDate.GetCurrentDate();
  s.cursor.scanFix <- {
    opened = today, previous = ("scanOpened" in task) ? task.scanOpened : 0,
    initial = owner._projects == null, tick = AIController.GetTick(), useful = OPS_PER_TICK,
    published = 0, portfolio = null, work = null, refused = {}, minDist = 0,
    towns = null, combos = null, asleep = null,
    slices = 0, judged = 0, searched = 0, passes = 0, cut = 0
  };
  if (fresh) task.rawset("scanOpened", today);
  s.cursor.scanFix.spare <- {};
  if (AIR_SCAN_FIX & 4) {
    s.cursor.scanFix.epoch <- OPEX_AIR_ENDPOINT_EPOCH;
    s.cursor.scanFix.revisions <- clone OPEX_AIR_CAT_STATION_REV;
  }
  /* Bit 4 : la liste precedente reste bonne a batir. Sinon le bilan de janvier, qui invalide le
   * portefeuille, arreterait les chantiers de tous les modes jusqu'a la premiere publication. */
  if ((AIR_SCAN_FIX & 4) && owner._projects != null) s.published = true;
}

/* Une modernisation conserve les effectifs mais change la revision de la gare.
 * Une simple expiration du cache de couverture ne doit pas reveiller la passe. */
function OpexScanStationsChanged(scan)
{
  if (scan.epoch == OPEX_AIR_ENDPOINT_EPOCH) return false;
  scan.epoch = OPEX_AIR_ENDPOINT_EPOCH;
  local old = scan.revisions;
  scan.revisions = clone OPEX_AIR_CAT_STATION_REV;
  if (old.len() != scan.revisions.len()) return true;
  local stations = AIStationList(AIStation.STATION_AIRPORT);
  for (local id = stations.Begin(); !stations.IsEnd(); id = stations.Next()) {
    if ((id in old) != (id in scan.revisions)
        || ((id in old) && old[id] != scan.revisions[id])) return true;
  }
  return false;
}

/* Un pas du balayage : clore ou laisser dormir la passe (bit 4), sinon mesurer la part due a
 * cette tranche. */
function OpexAirContinueRebuildScanned(owner, task, year)
{
  local s = ("airRebuildState" in task) ? task.airRebuildState : null;
  if (s == null || typeof s != "table" || year <= owner._startYear)
    return OpexAirContinueRebuildBeforeScanned(owner, task, year);
  if (!("scanFix" in s.cursor)) OpexScanBegin(owner, task, s, year);
  local scan = s.cursor.scanFix;
  local scanning = OpexAirPhaseCurrent(s) == "air_cat_scan";
  if (scanning) {
    local tick = AIController.GetTick();
    if ((AIR_SCAN_FIX & 4) && OpexScanOutdated(owner, s, year)) {
      s.cursor.rawset("done", true);
      scan.cut = 1;
      scan.asleep = null;
    } else if ((AIR_SCAN_FIX & 4) && OpexScanStationsChanged(scan)) {
      scan.asleep = null;
      if ("savedHubSnapshot" in s.cursor) delete s.cursor.savedHubSnapshot;
    } else if (scan.asleep != null) {
      if (scan.asleep == OpexAirHubTopologySignature(owner._lines)) {
        scan.tick = tick;
        return false;
      }
      scan.asleep = null;
    }
    /* Bit 1 : le balayage est une tache parmi celles de la file. Il recoit sa part du temps
     * ecoule depuis sa tranche precedente, et au moins un tick. */
    local tasks = 0;
    foreach (entry in owner._taskQueue) if (entry.enabled) tasks++;
    // Un tick utile au minimum, a confronter au cout median d'une paire apres preparation.
    local minimum = OPS_PER_TICK;
    local share = tasks > 0 ? (tick - scan.tick) * minimum / tasks : 0;
    scan.useful = share > minimum ? share : minimum;
    scan.tick = tick;
    scan.slices++;
    scan.published = s.lastPublishedCount;
    scan.portfolio = owner._projects;
  }
  local cutoff = AIR_SCAN_CUTOFF;
  local spare = AIR_SCAN_SPARE;
  if (AIR_SCAN_FIX & 4) {
    AIR_SCAN_CUTOFF = scan.previous;
    AIR_SCAN_SPARE = scan.spare;
  }
  local done;
  try {
    done = OpexAirContinueRebuildBeforeScanned(owner, task, year);
  } catch (error) {
    AIR_SCAN_CUTOFF = cutoff;
    AIR_SCAN_SPARE = spare;
    throw error;
  }
  AIR_SCAN_CUTOFF = cutoff;
  AIR_SCAN_SPARE = spare;
  // Le portefeuille initial attend la vraie fin de sa passe (apres une relecture).
  if ((AIR_SCAN_FIX & 4) && scanning && s.phase == "apply" && scan.cut == 0 && !scan.initial)
    OpexScanSleep(owner, s, scan);
  if (done && DECISION_LOG) {
    OpexDecide("AIR_SCAN_FIX", "mask=" + AIR_SCAN_FIX + " opened=" + scan.opened
        + " days=" + (AIDate.GetCurrentDate() - scan.opened) + " plans=" + s.plans.len()
        + " judged=" + scan.judged + " searched=" + scan.searched
        + " slices=" + scan.slices + " passes=" + scan.passes + " cut=" + scan.cut);
    if ("loss" in scan) foreach (stage, counts in scan.loss) {
      local fields = "opened=" + scan.opened + " stage=" + stage;
      foreach (reason, count in counts) fields += " " + reason + "=" + count;
      OpexDecide("AIR_SCAN_LOSS", fields);
    }
  }
  return done;
}

/* Bit 4. L'ouverture relit les avions, les villes et leurs populations : la passe en cours laisse
 * la place des que l'annee ou la liste des avions a change. */
function OpexScanOutdated(owner, s, year)
{
  return year > s.generationStartYear || (s.generationStartRevisions != null
      && owner._layerRevisions.engines.air > s.generationStartRevisions.engines_air);
}

/* Bit 4. Tout est juge. La passe reste ouverte sans rien faire, son curseur ramene au depart :
 * fermee, elle rendrait sa cadence entiere au catalogue des autres modes, qui referait le parcours
 * exhaustif, et la premiere ligne de n'importe quel mode la rouvrirait. */
function OpexScanSleep(owner, s, scan)
{
  s.phase = "primary";
  s.partialPending = s.plans.len() > s.lastPublishedCount;
  s.partialBestPlan = s.bestPlan;
  s.cursor.done = false;
  s.cursor.combo = 0;
  s.cursor.towns = scan.towns;
  s.cursor.combos = scan.combos;
  scan.asleep = OpexAirHubTopologySignature(owner._lines);
  scan.passes++;
}

/* Bit 4. La boucle principale relance le balayage tant qu'il reste du temps dans le tick : elle
 * tournerait a vide sur une passe endormie. */
function OpexAirCatalogCanContinueScanned(owner, continuationTick)
{
  local task = owner._taskQueue[0];
  local s = ("airRebuildState" in task) ? task.airRebuildState : null;
  if (s != null && ("scanFix" in s.cursor) && s.cursor.scanFix.asleep != null
      && OpexAirPhaseCurrent(s) == "air_cat_scan") return false;
  return OpexAirCatalogCanContinueBeforeScanned(owner, continuationTick);
}

// L'etat de la passe, ou null hors du balayage complet.
function OpexScanState(ctx)
{
  return ctx.sliced && ("scanFix" in ctx.resumeState) ? ctx.resumeState.scanFix : null;
}

/* Bit 1. Les frais fixes (preparation, instantane des aeroports) depassent souvent un demi-tick :
 * comptes dans le budget, ils ne laissaient passer qu'une paire, parfois aucune. */
function OpexScanBudget(ctx)
{
  local scan = OpexScanState(ctx);
  if (scan != null) ctx.opsBudget = OpexAirCalcDeltaOps(ctx.t0_all, ctx.l0_all) + scan.useful;
}

function OpexAirPlansStepPrepareScanned(ctx)
{
  if (!OpexAirPlansStepPrepareBeforeScanned(ctx)) return false;
  OpexScanBudget(ctx);
  return true;
}

function OpexAirPlansHubDiscoveryPhaseScanned(ctx, comboIndex, combo, airport, plane)
{
  OpexAirPlansHubDiscoveryPhasePreScanned(ctx, comboIndex, combo, airport, plane);
  OpexScanBudget(ctx);
}

/* Bit 2. La liste d'emplacements date de l'ouverture : la decouverte la comparait a son plafond
 * AVANT d'en retirer les morts, et ne la completait donc jamais. Bit 4 : la passe cherche
 * elle-meme ses emplacements, il ne reste ici qu'a relever nos aeroports. */
function OpexAirPlansDiscoverHubsScanned(ctx, combo, airport, plane)
{
  local scan = OpexScanState(ctx);
  local limit = ctx.limit;
  if (scan != null && (AIR_SCAN_FIX & 4)) {
    ctx.limit = 0;
  } else if (scan != null) {
    local kept = [];
    foreach (site in ctx.sites) {
      if ((("secondAirportSlot" in site) || !OpexAirTownServed(site.town, ctx.lines))
          && OpexAirSiteStillBuildable(site, airport, plane, false, ctx.stationLimitedTowns))
        kept.append(site);
    }
    ctx.sites = kept;
  }
  OpexAirPlansDiscoverHubsBeforeScanned(ctx, combo, airport, plane);
  ctx.limit = limit;
}

function OpexAirPlansStepFindSitesScanned(ctx, comboIndex, combo, airport, plane, resumingCombo)
{
  if (OpexScanState(ctx) != null) return true;
  return OpexAirPlansStepFindSitesBeforeScanned(ctx, comboIndex, combo, airport, plane, resumingCombo);
}

function OpexAirPlansStepNewPairsScanned(ctx, comboIndex, combo, airport, plane, minDist, resumingCombo)
{
  local scan = OpexScanState(ctx);
  if (scan == null)
    return OpexAirPlansStepNewPairsBeforeScanned(ctx, comboIndex, combo, airport, plane, minDist, resumingCombo);
  scan.minDist = minDist;
  return true;
}

function OpexAirPlansHubToHubScanned(ctx, combo, airport, plane)
{
  if (OpexScanState(ctx) != null) return true;
  return OpexAirPlansHubToHubBeforeScanned(ctx, combo, airport, plane);
}

/* Bit 4. Un bout est un de nos aeroports ou une ville sans aeroport a nous. Sa promesse est le
 * trafic que lui prete le planificateur : population / (lignes + 1), propositions comprises. */
function OpexScanBefore(a, b)
{
  if (a.promise != b.promise) return a.promise > b.promise ? -1 : 1;
  return a.rank < b.rank ? -1 : (a.rank > b.rank ? 1 : 0);
}

function OpexScanEnd(town, hub, room)
{
  return { town = town, hub = hub != null, site = hub, load = hub != null ? hub.routes : 0,
           room = room, promise = 0, rank = 0 };
}

/* Propositions aeriennes evaluees pendant cette passe : celles du portefeuille, puis celles qui
 * attendent leur publication. Une ligne ouverte entre-temps a deja retire les siennes. */
function OpexScanLive(ctx, scan)
{
  local live = [];
  local groups = scan.portfolio != null && ("candidateGroups" in scan.portfolio)
      ? scan.portfolio.candidateGroups : null;
  if (groups != null) {
    foreach (entry in groups) {
      local list = typeof entry == "array" ? entry : [entry];
      foreach (project in list) {
        if (project != null && project.mode == "air" && project.economicsDate >= scan.opened)
          live.append(project.payload);
      }
    }
  }
  for (local i = scan.published; i < ctx.projects.len(); i++) live.append(ctx.projects[i]);
  return live;
}

/* Dresser la liste des bouts libres. Refait a chaque releve des aeroports, donc apres chaque
 * ligne ouverte : nouvel aeroport, places prises et propositions retirees sont vus tout de suite. */
function OpexScanOpen(ctx, scan, airport)
{
  local ends = [];
  local index = {};
  foreach (hub in ctx.hubs) {
    local room = hub.hubRouteLimitReached ? 0
        : OpexAirAirportMaxRoutes(AIAirport.GetAirportType(hub.anchor)) - hub.routes;
    ends.append(OpexScanEnd(hub.town, hub, room));
    index.rawset("h" + hub.stationId, ends.top());
  }
  local ours = OpexAirServedMemo().towns;
  local first = ends.len();
  for (local i = 0; i < ctx.limit; i++) {
    local town = ctx.towns[i];
    // Population minimale selon la production qui rentabilise une rotation.
    if (town.pop < OPEX_AIRPORT_MIN_TOWN_POP || (("t" + town.id) in scan.refused)
        || ((town.id in ours) && !(town.id in ctx.topSlotTownIds))) continue;
    ends.append(OpexScanEnd(town, null, SCAN_FREE_TOWN_ROOM));
    index.rawset("t" + town.id, ends.top());
  }
  local taken = {};
  foreach (plan in OpexScanLive(ctx, scan)) {
    local same = plan.airport.type == airport.type;
    local keyA = (plan.reuseA ? "h" + plan.siteA.stationId : "t" + plan.siteA.town.id);
    local keyB = (plan.reuseB ? "h" + plan.siteB.stationId : "t" + plan.siteB.town.id);
    /* Une place d'aeroport est prise par tout type de proposition ; une ville garde une
     * alternative par type d'aeroport, comme le parcours exhaustif. */
    if ((keyA in index) && (same || plan.reuseA)) { index[keyA].room--; index[keyA].load++; }
    if ((keyB in index) && (same || plan.reuseB)) { index[keyB].room--; index[keyB].load++; }
    if (same || (plan.reuseA && plan.reuseB)) taken.rawset(OpexAirPairKey(plan.siteA, plan.siteB), true);
  }
  local open = [];
  foreach (rank, end in ends) {
    if (end.room <= 0) continue;
    end.rank = rank;
    end.promise = end.town.pop / (end.load + SCAN_PROPOSED_ROUTE);
    open.append(end);
  }
  open.sort(OpexScanBefore);
  scan.work = { open = open, taken = taken, townsLeft = ends.len() - first,
      // Sondes par passe selon le budget restant divise par le cout par sonde.
      probes = { left = AIR_MAX_SITE_PROBES, townsLeft = 0, tested = 0, cheapSkip = 0,
                 stationLimitedTowns = ctx.stationLimitedTowns } };
}

// Memes filtres de ville que OpexAirPlansFindSites.
function OpexScanFindTown(ctx, scan, town, airport)
{
  if (OPEX_LEVEL_LIMITS && !OpexTownAirportAllowedByLevel(town, null, -1, ctx.catalog)) return null;
  local second = false;
  if (OpexAirTownServed(town, ctx.lines, ctx.servedDiag)) {
    second = (town.id in ctx.topSlotTownIds) && OpexAirSecondSlotOpen(town);
    if (!second) return null;
  }
  scan.searched++;
  scan.work.probes.townsLeft = scan.work.townsLeft--;
  local site = OpexAirFindSite(town, airport, scan.work.probes);
  if (site != null && second) site.secondAirportSlot <- true;
  return site;
}

/* Vrai si le bout a un emplacement encore utilisable. Un seul travail cher par appel : une ville
 * sans emplacement est cherchee, et l'appelant relit son budget avant de juger une paire. */
function OpexScanReady(ctx, scan, at, airport, plane)
{
  local end = scan.work.open[at];
  local ok = true;
  if (end.site == null) {
    end.site = OpexScanFindTown(ctx, scan, end.town, airport);
    if (end.site != null) return false;
    scan.refused.rawset("t" + end.town.id, true);
    ok = false;
  } else {
    ok = end.hub ? OpexAirRestoredHubUsable(ctx, end.site)
          && AIStation.GetStationID(end.site.anchor) == end.site.stationId
        : OpexAirRestoredSiteUsable(ctx, end.site, airport, plane);
  }
  if (!ok) scan.work.open.remove(at);
  return ok;
}

// Premier partenaire, dans l'ordre des promesses, a une distance de vol admise ; -1 sinon.
function OpexScanPartner(ctx, scan)
{
  local open = scan.work.open;
  local a = open[0];
  local tileA = a.site.anchor;
  local taken = scan.work.taken, refused = scan.refused;
  // Sans exclusions, la saturation suffit. Sinon priorite aux cles deja prises.
  local exclusions = taken.len() || refused.len();
  local seats = a.hub && (AIR_SCAN_FIX & 16);
  local count = open.len();
  for (local k = 1; k < count; k++) {
    local b = open[k];
    if (exclusions) {
      local key = OpexAirPairKey(a, b);
      if ((key in taken) || (key in refused)) continue;
    }
    if (seats && b.hub && OpexScanFull(a.site.stationId, b.site.stationId)) continue;
    // Le centre de la ville tient lieu d'ancre tant que l'emplacement n'est pas cherche.
    if (OpexAirPairInBand(ctx.catalog, AIMap.DistanceManhattan(a.town.tile, b.town.tile),
        OpexFlightDistance(tileA, b.site != null ? b.site.anchor : b.town.tile), ctx.paxBand)) return k;
  }
  return -1;
}

/* Juger une paire par les fonctions du planificateur : memes refus, meme economie. Le contexte
 * copie est hors tranche, donc sans curseur ni marque. */
function OpexScanJudge(ctx, scan, combo, airport, plane, a, b)
{
  local before = ctx.projects.len();
  local work = clone ctx;
  work.sliced = false;
  work.hubSnapshotRestored = false;
  work.skippedHubPairs = null;
  if (a.hub && b.hub) {
    work.hubs = [a.site, b.site];
    OpexAirPlansHubToHub(work, combo, airport, plane);
  } else if (a.hub || b.hub) {
    work.hubs = [a.hub ? a.site : b.site];
    work.sites = [a.hub ? b.site : a.site];
    OpexAirPlansHubToSite(work, combo, airport, plane);
  } else {
    /* La ville visee en tete borne le parcours a ses paires ; repetee, elle ecarte par la distance
     * la paire (0, 1), seule a ecrire trois panneaux d'un tick chacun. */
    work.targetTownId = a.town.id;
    work.sites = [a.site, a.site, b.site];
    OpexAirPlansNewPairs(work, 0, combo, airport, plane, scan.minDist, false);
  }
  ctx.bestPlan = work.bestPlan;
  scan.judged++;
  return ctx.projects.len() > before;
}

// Une place de prise : le bout redescend a son nouveau rang, ou sort s'il est plein.
function OpexScanReserve(open, at)
{
  local end = open[at];
  open.remove(at);
  end.load++;
  end.room--;
  if (end.room <= 0) return;
  end.promise = end.town.pop / (end.load + SCAN_PROPOSED_ROUTE);
  while (at < open.len() && OpexScanBefore(open[at], end) < 0) at++;
  open.insert(at, end);
}

/* La passe : le bout le plus prometteur, son meilleur partenaire, une proposition, et ainsi de
 * suite jusqu'a ce qu'il ne reste plus de place libre. */
function OpexAirPlansHubToSitePhaseScanned(ctx, combo, airport, plane)
{
  local scan = OpexScanState(ctx);
  if (scan == null) return OpexAirPlansHubToSitePhaseBeforeScanned(ctx, combo, airport, plane);
  if (scan.work == null || !ctx.hubSnapshotRestored) OpexScanOpen(ctx, scan, airport);
  local open = scan.work.open;
  for (local started = false; open.len() > 1; started = true) {
    if (started && OpexAirLazyBudgetSpent(ctx)) {
      ctx.resumeState.bestPlan = ctx.bestPlan;
      return false;
    }
    if (!OpexScanReady(ctx, scan, 0, airport, plane)) continue;
    local at = OpexScanPartner(ctx, scan);
    if (at < 0) {
      open.remove(0);
      continue;
    }
    if (!OpexScanReady(ctx, scan, at, airport, plane)) continue;
    local key = OpexAirPairKey(open[0], open[at]);
    if (OpexScanJudge(ctx, scan, combo, airport, plane, open[0], open[at])) {
      scan.work.taken.rawset(key, true);
      OpexScanReserve(open, at);
      OpexScanReserve(open, 0);
    } else {
      scan.refused.rawset(key, true);
    }
  }
  // Les refus valent pour un type d'aeroport. Villes et types servent au reveil.
  scan.work = null;
  scan.refused = {};
  scan.towns = ctx.towns;
  scan.combos = ctx.combos;
  return true;
}

/* Bit 4. La premiere publication d'une passe reevaluait tous les projets publies d'un seul bloc.
 * La passe les propose a nouveau : garder ceux de la passe precedente, retirer les plus vieux. */
function OpexAirRepricePublishedPlanScanned(catalog, project, lines, planningOps)
{
  if (AIR_SCAN_CUTOFF == null) return OpexAirRepricePublishedPlanBeforeScanned(catalog, project, lines, planningOps);
  if (project.economicsDate < AIR_SCAN_CUTOFF) return null;
  project.planningOpcodes = planningOps;
  return project;
}

/* Bit 8. La construction refuse un second aeroport dans une ville qui en a deja un a nous
 * (SAMETOWN, OpexAirPlanOwnTownTaken) et abandonne la paire ; la recherche l'ignorait. */
function OpexScanSlotOurs(anchor)
{
  return !OpexLevelAllows("second_airport_same_town")
      && (OpexAirSlotTownId(anchor) in OpexAirServedMemo().towns);
}

function OpexAirFindSiteScanned(town, airport, probes, requiredSlotTownId = -1)
{
  local site = OpexAirFindSiteBeforeScanned(town, airport, probes, requiredSlotTownId);
  if (site == null || !OpexScanSlotOurs(site.anchor)) return site;
  if (requiredSlotTownId >= 0 || (town.id in OpexAirServedMemo().towns)) return null;
  // Chercher dans le creneau de la ville elle-meme, et corriger la memoire des emplacements.
  local key = town.id + "_" + airport.type;
  site = OpexAirFindSiteBeforeScanned(town, airport, probes, town.id);
  if (site != null) AIR_SITE_CACHE.rawset(key, site.anchor);
  else if (probes.left > 0 && !((key + "_" + town.id) in OPEX_AIR_SLOT_WAIT_TOWNS)) AIR_SITE_CACHE.rawset(key, null);
  return site;
}

function OpexAirSiteStillBuildableScanned(site, airport, plane, reuse, stationLimitedTowns = null)
{
  if (!reuse && site != null && ("anchor" in site) && OpexScanSlotOurs(site.anchor)) return false;
  return OpexAirSiteStillBuildableBeforeScanned(site, airport, plane, reuse, stationLimitedTowns);
}

/* Bit 16. Voyageurs que la zone de la gare produit par mois, moins les places qu'y offrent deja ses
 * lignes. Une piste saturee ne laisse passer qu'une part des avions, comme dans le modele de trafic. */
function OpexScanSpare(plan, end)
{
  local service = plan["airStationService" + end];
  local runway = plan.sharedAircraftInputs["runwayRate" + end];
  local places = service.paxRate * OpexEstimDaysPerMonth();
  if (runway > 0.0 && service.pickupRate > runway) places = places * runway / service.pickupRate;
  local spare = plan.sharedAircraftInputs["paxRaw" + end] - places;
  if (AIR_SCAN_CUTOFF != null) {
    local id = OpexAirHubStationId(plan["site" + end], true);
    AIR_SCAN_SPARE.rawset(id, { spare = spare, rev = id in OPEX_AIR_CAT_STATION_REV ? OPEX_AIR_CAT_STATION_REV[id] : 0 });
  }
  return spare;
}

/* Bit 16. Entre deux de nos aeroports, une ligne n'apporte que des places. Quand les lignes en place
 * en offrent deja plus que les deux zones ne produisent de voyageurs, elle prend a ses voisines ce
 * qu'elle gagne : refusee avant l'evaluation des avions, le plus cher du calcul. */
function OpexAirScanRoutePlaneEnginesScanned(catalog, plan)
{
  if (plan.reuseA && plan.reuseB && OpexScanSpare(plan, "A") + OpexScanSpare(plan, "B") <= 0) return null;
  return OpexAirScanRoutePlaneEnginesPreScanned(catalog, plan);
}

// La clef numerique de gare suffit si les deux revisions correspondent encore.
function OpexScanFull(a, b)
{
  local memo = AIR_SCAN_SPARE;
  if (!(a in memo) || !(b in memo)) return false;
  local rev = OPEX_AIR_CAT_STATION_REV;
  return memo[a].rev == (a in rev ? rev[a] : 0)
      && memo[b].rev == (b in rev ? rev[b] : 0)
      && memo[a].spare + memo[b].spare <= 0;
}
