// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* RAIL-DENSIFY (rail_densify, defaut 0) : rames en plus sur les lignes fret
 * existantes, payees par la caisse qui dort. Principe de l'aerien (2,5 avions
 * par aeroport) : faire travailler l'infrastructure deja posee.
 *
 * Un seul selecteur decide, par ligne et au plus une fois par cycle de rame,
 * du nombre de rames. La boucle ne decide plus des admissions et clones. L'evitement garde la
 * croissance des wagons mais plus la seconde rame (rail_densify > 0).
 *  - bit 1 : boucle RAIL-LOOP (admission, puis clones jusqu'a railLoopCap) ;
 *  - bit 2, repli sur un evitement pour deux rames quand la boucle est refusee.
 *
 * Critere de la rame N+1 (OpexRailDensifyEval) : offre REELLE de l'industrie
 * (production x note / gares, jamais le fret deja emporte), saturation
 * observee (stock >= une demi-rame, ou offre >= 90 % de la capacite des N
 * rames), capacite de la voie (cycle aller + retour + chargement, rendement
 * de croisement), debit futur min(offre a la note desaturee, capacite N+1),
 * gain de debit positif, puis marge (achat entier sous 35 % d'utilisation) :
 * revenu marginal recale sur le revenu realise de la ligne, moins
 * l'entretien de la rame. Retour <= 3 ans sur infrastructure + demi-rame.
 * Piege du 18/11 : une rame dimensionnee par RAIL-GROW porte deja 1,5 fois
 * l'offre ; la seconde n'apportait que la hausse de note (+14 u/mois sur
 * 120, 12 %). Un faible gain exige saturation et remboursement integral.
 *
 * Caisse : on ne depense qu'un excedent DURABLE. Minimum de la caisse nette
 * (banque - emprunt) sur trois releves mensuels et maintenant, moins le
 * capital des trois premiers projets du portefeuille (construction et autres
 * modes), moins une reserve. Une action engage au plus la moitie de
 * l'excedent. Apres un Load, aucun achat avant trois releves.
 *
 * Etat : champs de ligne persistants railDensifyNext (prochaine decision),
 * railDensifyN (plus grand parc vu) et railDensifyBan (parc retreci par un
 * tiers : pas de rachat avant deux ans). Le reste est transitoire. Un clone
 * est un seul appel ; un clone orphelin d'un Save entre l'achat et l'ajout a
 * la ligne est repris une fois par VM (OpexRailDensifyReconcile). La boucle
 * et l'evitement reutilisent les transactions persistantes de RAIL-LOOP et
 * du module d'agrandissement ferroviaire. */

RAIL_DENSIFY_CURSOR <- 0;
RAIL_DENSIFY_NEXT <- 0;            // date de la prochaine passe (transitoire)
RAIL_DENSIFY_CASH <- [];           // releves mensuels de caisse nette (transitoire)
RAIL_DENSIFY_CASH_MONTH <- -1;
RAIL_DENSIFY_RECONCILED <- false;  // reprise des clones orphelins, une fois par VM
RAIL_DENSIFY_IDLE_MONTH <- -1;     // dernier mois journalise sans excedent
/* Cadences 7/60/730 jours, 12 lignes, retour en 3 ans et devis de 16 cases :
 * bornes historiques sans derivation citee.
 * Le verrou de 31 jours plus bas est aussi un delai fixe, non un mois AIDate. */
RAIL_DENSIFY_PERIOD <- 7;          // jours entre deux passes
RAIL_DENSIFY_SCAN <- 12;           // lignes fret examinees par passe
RAIL_DENSIFY_SAMPLES <- 3;         // releves mensuels exiges avant toute depense
RAIL_DENSIFY_RESERVE <- 500000;    // jamais engagee
RAIL_DENSIFY_PROJECTS <- 3;        // projets du portefeuille dont le capital est protege
RAIL_DENSIFY_SPEND_PCT <- 50;      // part de l'excedent qu'une action peut engager
RAIL_DENSIFY_MIN_EXTRA_PCT <- 35;  // sous ce taux, rembourser la rame entiere
RAIL_DENSIFY_PAYBACK_YEARS <- 3;
RAIL_DENSIFY_COOLDOWN <- 60;       // jours minimum entre deux decisions sur une ligne
RAIL_DENSIFY_BAN_DAYS <- 730;
RAIL_DENSIFY_LOOP_RETURN <- 1.0;   // preliminary return; measure the native route before construction
RAIL_DENSIFY_SIDING_TILES <- 16;   // Longueur estimee de l'evitement en tuiles avant de tracer son plan.
RAIL_DENSIFY_ORPHAN_AGE <- 60;     // jours : au-dela, une rame arretee n'est pas un clone interrompu

function OpexRailDensifyLog(line, action, fields)
{
  if (!DECISION_LOG) return;
  OpexDecide("RDENSE", "action=" + action
      + " line=" + ((line != null && ("lineId" in line)) ? line.lineId : -1)
      + (fields != "" ? " " + fields : ""));
}

/* --- Caisse ------------------------------------------------------------------ */

function OpexRailDensifyNetCash()
{
  return AICompany.GetBankBalance(AICompany.COMPANY_SELF) - AICompany.GetLoanAmount();
}

function OpexRailDensifySampleCash(now)
{
  local month = AIDate.GetYear(now) * 12 + AIDate.GetMonth(now);
  if (month == RAIL_DENSIFY_CASH_MONTH) return;
  RAIL_DENSIFY_CASH_MONTH = month;
  RAIL_DENSIFY_CASH.append(OpexRailDensifyNetCash());
  while (RAIL_DENSIFY_CASH.len() > RAIL_DENSIFY_SAMPLES) RAIL_DENSIFY_CASH.remove(0);
}

/* Capital des premiers projets retenus : la construction et les autres modes
 * passent avant les rames en plus. */
function OpexRailDensifyProtected(owner)
{
  /* La selection est differee. La recalculer avant de lire best. */
  OpexEnsureSelection(owner);
  if (owner._projects == null || !("best" in owner._projects) || owner._projects.best == null) return 0;
  local need = 0;
  local count = 0;
  foreach (project in owner._projects.best) {
    if (count >= RAIL_DENSIFY_PROJECTS) break;
    need += OpexProjectFinanceCapital(project);
    count++;
  }
  return need;
}

/* Excedent durable : < 0 tant que trois releves n'existent pas. */
function OpexRailDensifySurplus(owner)
{
  if (RAIL_DENSIFY_CASH.len() < RAIL_DENSIFY_SAMPLES) return -1;
  local low = OpexRailDensifyNetCash();
  foreach (sample in RAIL_DENSIFY_CASH) if (sample < low) low = sample;
  local remaining = low - RAIL_DENSIFY_RESERVE;
  if (remaining <= 0) return remaining;
  return remaining - OpexRailDensifyProtected(owner);
}

/* Recheck the protected portfolio at the actual command, after path search
 * or a depot trip. A Load needs three fresh monthly samples. */
function OpexRailDensifyCanSpend(owner, cost)
{
  local spare = OpexRailDensifySurplus(owner);
  return cost >= 0 && spare > 0 && cost <= spare * (RAIL_DENSIFY_SPEND_PCT / 100.0);
}

/* rail_densify_opts bit 1 : le releve n'est lu que par la passe hebdomadaire
 * et seulement quand la caisse nette depasse la reserve. Sous la reserve
 * l'excedent est negatif quel que soit l'historique : aucun releve, aucune
 * lecture du portefeuille. Une caisse retombee sous la reserve vide les
 * releves ; il en faut de nouveau trois, comme apres un Load. */
function OpexRailDensifyLazySurplus(owner, now)
{
  if (OpexRailDensifyNetCash() <= RAIL_DENSIFY_RESERVE) {
    if (RAIL_DENSIFY_CASH.len() > 0) RAIL_DENSIFY_CASH.clear();
    RAIL_DENSIFY_CASH_MONTH = -1;
    return -1;
  }
  OpexRailDensifySampleCash(now);
  return OpexRailDensifySurplus(owner);
}

/* The native station count includes catchments that never collect this cargo.
 * A positive net queue increase over a dated interval is a LOWER bound on
 * arrivals. Count pickups still on the observed trains when queues are sampled.
 * Deliveries between observations can only reduce this lower bound. Never turn a single pile
 * of cargo into a recurring monthly flow. Keep integer observations for Save. */
function OpexRailDensifyArrivals(owner, line, live, waiting, now)
{
  local old = ("railDensifySample" in line) ? line.railDensifySample : null;
  if (old != null && ("onboard" in old) && now - old.date < 14)
    return now <= old.until ? old.rate : 0;
  local onboard = 0;
  foreach (v in live) onboard += AIVehicle.GetCargoLoad(v, line.cargo);
  local rate = 0, expiry = now;
  if (old != null && ("onboard" in old)) {
    local days = now - old.date;
    local pickups = max(0, onboard - old.onboard);
    local received = waiting - old.stock + pickups;
    if (days >= 14 && days <= 60 && received > 0) {
      rate = (received * 30.4375 / days).tointeger();
      expiry = now + 60;
    } else if (now <= old.until) {
      rate = old.rate;
      expiry = old.until;
    }
  }
  line.rawset("railDensifySample", { date = now, stock = waiting, onboard = onboard, rate = rate, until = expiry });
  OpexSaveProjectionDrop(owner, line);
  return rate;
}

/* --- Critere ------------------------------------------------------------------ */

/* Rendement de croisement : une rame seule roule librement ; sur la boucle les
 * rames se suivent par cantons ; sur un evitement elles s'attendent.
 * Pour un evitement, 0,8 correspond a un gain estime de 60 % pour deux
 * rames. Une boucle permet une circulation a sens unique. Le rendement
 * de 0,9 retenu dans ce cas reste une hypothese. */
function OpexRailDensifyEfficiency(kind, trains)
{
  if (trains <= 1) return 1.0;
  return kind == "siding" ? 0.8 : 0.9;
}

function OpexRailDensifyLoopInfra(line, tiles1)
{
  local railType = AIRail.GetRailType(line.depot);
  local unit = AIRail.GetBuildCost(railType, AIRail.BT_TRACK);
  local signal = AIRail.GetBuildCost(railType, AIRail.BT_SIGNAL);
  if (unit <= 0) return -1;
  if (signal < 0) signal = 0;
  local tiles2 = (tiles1 * RAIL_DENSIFY_LOOP_RETURN).tointeger();
  return tiles2 * unit + (tiles1 / 3 + 2) * signal;
}

function OpexRailDensifySidingInfra(line)
{
  local unit = AIRail.GetBuildCost(AIRail.GetRailType(line.depot), AIRail.BT_TRACK);
  return unit <= 0 ? -1 : RAIL_DENSIFY_SIDING_TILES * unit;
}

/* Retour sur investissement de la rame N+1. La rame garde une valeur de
 * revente : seule la moitie de son prix entre dans le delai de retour. */
function OpexRailDensifyPays(ev)
{
  if (ev.infra < 0 || ev.train < 0) return false;
  local maintenance = 0;
  /* Annuitisation forfaitaire historique de 1/20 du capital, pas un cout
   * d'entretien lu dans l'API. */
  if (AIGameSettings.IsValid("economy.infrastructure_maintenance")
      && AIGameSettings.GetValue("economy.infrastructure_maintenance") != 0) maintenance = ev.infra / 20;
  ev.margin = (ev.revenue - ev.running - maintenance).tointeger();
  ev.capex = ev.infra + ev.train;
  /* A modest utilisation gain must pay for the entire train, without
   * credit for resale. A long and well-paid haul can pass with fewer units. */
  local capitalAtRisk = ev.infra + (ev.extra * 100 < RAIL_DENSIFY_MIN_EXTRA_PCT * ev.q1
      ? ev.train : ev.train / 2);
  if (ev.margin <= 0 || capitalAtRisk > RAIL_DENSIFY_PAYBACK_YEARS * ev.margin) return false;
  ev.score = ev.margin.tofloat() / (ev.capex > 0 ? ev.capex : 1);
  return true;
}

function OpexRailDensifyFields(ev)
{
  return "kind=" + ev.kind + " n=" + ev.n + " q1=" + ev.q1.tointeger()
      + " cap_now=" + ev.capNow.tointeger() + " cap_next=" + ev.capNext.tointeger()
      + " production=" + ev.production + " stations=" + ev.stations + " arrivals=" + ev.arrivals
      + " peer_cap=" + ev.peers.tointeger() + " r_now=" + ev.rNow + " r_next=" + ev.rNext.tointeger()
      + " waiting=" + ev.waiting + " train_cap=" + ev.trainCap
      + " carried_now=" + ev.carriedNow.tointeger() + " carried_next=" + ev.carriedNext.tointeger()
      + " extra=" + ev.extra.tointeger() + " cycle=" + ev.cycle.tointeger()
      + " k=" + (ev.k * 100).tointeger() + " rev=" + ev.revenue.tointeger()
      + " run=" + ev.running + " margin=" + ev.margin
      + " infra=" + ev.infra + " train=" + ev.train;
}

/* Modele de la rame N+1. kind : "loop" (boucle certifiee, clone), "admit"
 * (premiere rame d'une boucle a construire), "siding" (evitement pour deux rames).
 * Rend toujours une table ; reason == "" si la rame passe les portes de
 * debit et de marge (la caisse est jugee par le selecteur). */
function OpexRailDensifyEval(line, live, kind, waiting, station, arrivals, returnRatio = null, nativeCost = null, peers = 0.0)
{
  local ev = { reason = "", kind = kind, n = live.len(), q1 = 0.0, capNow = 0.0, capNext = 0.0,
               production = 0, stations = 1, arrivals = arrivals, peers = peers, rNow = 0, rNext = 0.0, waiting = waiting, trainCap = 0,
               carriedNow = 0.0, carriedNext = 0.0, extra = 0.0, cycle = 0.0, k = 0.0,
               revenue = 0.0, running = 0, margin = 0, infra = 0, train = 0, capex = 0, score = 0.0 };
  local model = live[0];
  local n = live.len();
  ev.trainCap = AIVehicle.GetCapacity(model, line.cargo);
  local number = AIVehicle.GetNumWagons(model) - 1;
  local wagonId = number >= 1 ? AIVehicle.GetWagonEngineType(model, 1) : -1;
  if (ev.trainCap <= 0 || !AIEngine.IsWagon(wagonId)) { ev.reason = "consist"; return ev; }
  if (!AIStation.HasCargoRating(station, line.cargo)) { ev.reason = "rating"; return ev; }
  ev.production = OpexRailGrowProduction(line);
  if (ev.production <= 0) {
    ev.reason = ev.production == 0 ? "no_production" : "no_industry";
    return ev;
  }
  ev.stations = AIIndustry.GetAmountOfStationsAround(OpexRailGrowIndustry(line));
  if (ev.stations < 1) ev.stations = 1;

  /* Cycle d'une rame : aller charge, retour (voie 1, ou voie 2 de la boucle),
   * chargement et dechargement. */
  local distance = (("routeDistance" in line) && line.routeDistance > 0) ? line.routeDistance : line.distance;
  local oneWay = 0.0;
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    oneWay = line.predOneWayDays.tofloat();
  } else if (("effectiveSpeed" in line) && line.effectiveSpeed != null && line.effectiveSpeed > 0) {
    oneWay = distance.tofloat() / (0.036 * line.effectiveSpeed);
  }
  if (oneWay <= 0 || distance <= 0) { ev.reason = "speed"; return ev; }
  local back = 1.0;
  if (kind != "siding") {
    back = RAIL_DENSIFY_LOOP_RETURN;
    if (returnRatio != null) back = returnRatio;
    else if (kind == "loop" && ("railDensifyReturn" in line)) back = line.railDensifyReturn / 1000.0;
    else if (kind == "loop" && ("railLoopTrack2" in line) && line.railLoopTrack2 != null)
      back = OpexSidingRouteTiles(line.railLoopTrack2).tofloat() / distance;
  }
  local wagon = OpexLocoReplaceBuildSpec(wagonId, line.cargo, true);
  local dwell = OpexRailStationDwellDays(wagon);
  local cycleNow = (kind == "loop" ? oneWay * (1.0 + back) : 2.0 * oneWay) + dwell;
  ev.cycle = oneWay * (1.0 + back) + dwell;
  local q1Now = ev.trainCap * 30.4375 / cycleNow;
  ev.q1 = ev.trainCap * 30.4375 / ev.cycle;
  ev.capNow = n * q1Now * OpexRailDensifyEfficiency(kind, n);
  ev.capNext = (n + 1) * ev.q1 * OpexRailDensifyEfficiency(kind, n + 1);

  /* Offre non censuree : production x note courante, partagee entre gares. */
  ev.rNow = AIStation.GetCargoRating(station, line.cargo);
  local supply = ev.production.tofloat() / (100.0 * ev.stations);
  /* Estimate effective share from observed arrivals. Bound it by the entire
   * producer at this rating; another source or a transfer may feed the queue. */
  if (ev.rNow > 0 && arrivals > supply * ev.rNow) {
    supply = arrivals.tofloat() / ev.rNow;
    if (supply > ev.production / 100.0) supply = ev.production / 100.0;
  }
  local fNow = supply * ev.rNow - peers;
  if (fNow < 0.0) fNow = 0.0;
  /* Une rame pleine en attente : les N rames emportent deja leur capacite. */
  ev.carriedNow = (waiting >= ev.trainCap || fNow > ev.capNow) ? ev.capNow : fNow;
  /* Saturation observee : sans elle la rame N+1 n'emporte que la hausse de
   * note (piege du 18/11). */
  if (waiting * 2 < ev.trainCap && fNow * 10 < ev.capNow * 9) { ev.reason = "unsaturated"; return ev; }
  /* Apply the pickup-frequency change to the observed rating. */
  local headwayGain = OpexStationRatingForHeadway(ev.cycle / (n + 1))
      - OpexStationRatingForHeadway(cycleNow / n);
  ev.rNext = ev.rNow + (headwayGain > 0 ? headwayGain : 0);
  if (ev.rNext > 100) ev.rNext = 100.0;
  local fNext = supply * ev.rNext - peers;
  if (fNext < 0.0) fNext = 0.0;
  ev.carriedNext = fNext < ev.capNext ? fNext : ev.capNext;
  ev.extra = ev.carriedNext - ev.carriedNow;
  if (ev.extra <= 0) { ev.reason = "extra_low"; return ev; }

  /* Marge : revenu unitaire du jeu, recale sur le revenu realise. */
  local unit = AICargo.GetCargoIncome(line.cargo, line.distance, (oneWay + dwell).tointeger());
  if (unit <= 0) { ev.reason = "income"; return ev; }
  local modelNow = ev.carriedNow * 12.0 * unit;
  ev.k = 0.8;
  if (("lastRevenue" in line) && line.lastRevenue > 0 && modelNow > 0) {
    ev.k = line.lastRevenue / modelNow;
    if (ev.k < 0.5) ev.k = 0.5;
    if (ev.k > 1.0) ev.k = 1.0;
  }
  ev.revenue = ev.extra * 12.0 * unit * ev.k;
  ev.running = AIVehicle.GetRunningCost(model);
  ev.train = OpexRailLoopTrainPrice(model);
  if (nativeCost != null) ev.infra = nativeCost;
  else if (kind == "admit") ev.infra = OpexRailDensifyLoopInfra(line, line.distance);
  else if (kind == "siding") ev.infra = OpexRailDensifySidingInfra(line);
  if (!OpexRailDensifyPays(ev)) ev.reason = "payback";
  return ev;
}

/* A joined station has a single cargo queue for all lines. Deduct the
 * service already offered by sister lines before reserving that queue.
 * Only a candidate that could invest needs the fleet census. */
function OpexRailDensifyOffer(owner, line, live, kind, waiting, station, arrivals, ratio = null, cost = null)
{
  local ev = OpexRailDensifyEval(line, live, kind, waiting, station, arrivals, ratio, cost);
  if (ev.reason != "") return ev;
  local peers = 0.0;
  foreach (other in owner._lines) {
    if (other == null || other == line || !("mode" in other) || other.mode != "rail"
        || !("cargo" in other) || other.cargo != line.cargo || !("stationA" in other)
        || AIStation.GetStationID(other.stationA) != station) continue;
    peers += OpexInvestStallLineCapacity(other);
  }
  return peers > 0 ? OpexRailDensifyEval(line, live, kind, waiting, station, arrivals, ratio, cost, peers) : ev;
}

/* --- Admission d'une ligne -------------------------------------------------- */

/* rail_densify_opts bit 2 : la boucle exige une case libre derriere chaque
 * quai. Meme condition que OpexRailDensifyBackPlan, en lecture seule (ni
 * journal ni commande d'essai) : une ligne dont l'arriere-quai est occupe
 * (voie, industrie, autre gare) ne consomme plus le choix de la passe et
 * passe directement a l'evitement. Cela laisse la recherche de boucle
 * disponible pour les lignes dont les deux sorties sont libres. */
function OpexRailDensifyBackFree(line)
{
  foreach (platform in [line.platformA, line.platformB]) {
    if (OpexRailLoopBackPlan(platform) != null) continue;
    if (!("anchor" in platform) || !("step" in platform) || !("length" in platform)
        || !("station_exit" in platform)) return false;
    local far = platform.anchor + platform.step * (platform.length - 1);
    if (platform.station_exit != far && platform.station_exit != platform.anchor) return false;
    local lead = platform.station_exit == far ? platform.anchor - platform.step : far + platform.step;
    if (!OpexSidingRailSite(lead)) return false;
  }
  return true;
}

/* Gardes bon marche, puis voie de capacite. Rend { reason, kind, live, waiting, station }. */
function OpexRailServiceRatingScreenDirect(owner, line, now, pax = false, minimumAge = 180)
{
  local out = { reason = "", kind = "", live = null, waiting = 0, station = -1 };
  if (("railDensifyLockUntil" in line) && now < line.railDensifyLockUntil) { out.reason = "growth_reserved"; return out; }
  if (("railDensifyNext" in line) && now < line.railDensifyNext) { out.reason = "cooldown"; return out; }
  if (("railDensifyBan" in line) && now < line.railDensifyBan) { out.reason = "ban"; return out; }
  if ((("doubleTrack" in line) && line.doubleTrack != 0) || (("tandemTrains" in line) && line.tandemTrains)
      || (("scrapping" in line) && line.scrapping)
      || !("buildDate" in line) || now - line.buildDate < minimumAge
      || !("platformA" in line) || line.platformA == null || !("platformB" in line) || line.platformB == null
      || !("depot" in line) || line.depot == null || !AIRail.IsRailDepotTile(line.depot)) { out.reason = "shape"; return out; }
  if (!("lastProfit" in line) || line.lastProfit <= 0) { out.reason = "no_profit"; return out; }
  if (("railLoopDate" in line) && now < line.railLoopDate + RAIL_DENSIFY_COOLDOWN) { out.reason = "cooldown"; return out; }
  /* Une transaction en cours sur la ligne decide seule. */
  local busy = OpexRailGrowBusy(owner);
  if ((busy && owner._trainGrowthState.pending.lineId == line.lineId)
      || (owner._locoReplacePending != null && owner._locoReplacePending.lineId == line.lineId)
      || (("railLoop" in line) && line.railLoop == 1)) { out.reason = "pending"; return out; }
  out.live = OpexRailLoopLiveVehicles(line);
  local n = out.live.len();
  if (n == 0) { out.reason = "no_train"; return out; }
  /* Anti achat-vente : un tiers a retire une rame, on ne la rachete pas. */
  local seen = ("railDensifyN" in line) ? line.railDensifyN : 0;
  if (n < seen) {
    line.rawset("railDensifyBan", now + RAIL_DENSIFY_BAN_DAYS);
    line.rawset("railDensifyN", n);
    OpexSaveProjectionDrop(owner, line);
    OpexRailDensifyLog(line, "ban", "reason=fleet_shrunk n=" + n + " seen=" + seen);
    out.reason = "ban";
    return out;
  }
  if (n > seen && seen > 0) { line.rawset("railDensifyN", n); OpexSaveProjectionDrop(owner, line); }
  foreach (v in out.live) {
    if (AIVehicle.IsInDepot(v)
        || (owner._vehiclesToRetire != null && (v in owner._vehiclesToRetire))) { out.reason = "in_depot"; return out; }
  }
  out.station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(out.station)) { out.reason = "station"; return out; }
  out.waiting = AIStation.GetCargoWaiting(out.station, line.cargo);
  /* RAIL-GROW d'abord : une rame qui peut encore s'allonger utilement ne
   * recoit pas de soeur. OpexRailGrowCanFill exclut les voyageurs. */
  if (!pax && n == 1) {
    if (OpexRailGrowCanFill(line)) {
      local model = out.live[0];
      local number = AIVehicle.GetNumWagons(model) - 1;
      local wagonId = number >= 1 ? AIVehicle.GetWagonEngineType(model, 1) : -1;
      local wagon = AIEngine.IsWagon(wagonId) ? OpexLocoReplaceBuildSpec(wagonId, line.cargo, true) : null;
      if (wagon != null && OpexRailGrowWants(line, model, wagon, number, out.waiting,
          AIVehicle.GetCapacity(model, line.cargo))) { out.reason = "grow_first"; return out; }
    }
  }
  if (!OpexRailVehicleSlotAvailable()) { out.reason = "slot"; return out; }
  if (OpexLongGoodsCheckInputTarget(line) || OpexIsLongGoodsCandidate(line)
      || (owner._trainGrowthState != null && (line.lineId in owner._trainGrowthState.dates)
          && now < owner._trainGrowthState.dates[line.lineId])) { out.reason = "growth_reserved"; return out; }
  /* Voie de capacite. */
  if (("railLoop" in line) && line.railLoop == 2) {
    local cap = ("railLoopCap" in line) ? line.railLoopCap : 2;
    if (("railDensifyCloneFails" in line) && line.railDensifyCloneFails >= 3) { out.reason = "clone_limit"; return out; }
    if ((RAIL_DENSIFY & 1) == 0 || n >= cap) { out.reason = "loop_full"; return out; }
    out.kind = "loop";
    return out;
  }
  if (owner._trainGrowthState != null && (line.lineId in owner._trainGrowthState.loops)) {
    /* rail_densify_pax_extend : une rame de plus sur une ligne voyageurs dont
     * l'evitement porte ses extremites (plans d'evitement ecrits depuis le 08/12). */
    local plan = owner._trainGrowthState.loops[line.lineId];
    if (pax && !busy
        && n >= 2 && plan != null && ("spans" in plan)) {
      if ("railDensifyExtendTried" in line) { out.reason = "extend_tried"; return out; }
      out.kind = "siding";
      out.extend <- true;
      return out;
    }
    out.reason = "siding_line";
    return out;
  }
  if (n != 1) { out.reason = "multi_train"; return out; }
  if (!pax && (RAIL_DENSIFY & 1) != 0 && !("railDensifyLoopTried" in line) && OpexRailLoopEligible(line, now)
      && ((RAIL_DENSIFY_OPTS & 2) == 0 || OpexRailDensifyBackFree(line))) {
    if (owner._railLoopState != null) { out.reason = "loop_busy"; return out; }
    out.kind = "admit";
    return out;
  }
  /* The passing place needs no free tile behind either platform. */
  if ((pax || (RAIL_DENSIFY & 2) != 0) && !busy
      && !(("railLoopTrack2" in line) && line.railLoopTrack2 != null)
      && !("railDensifySidingTried" in line)) {
    out.kind = "siding";
    return out;
  }
  out.reason = "no_path";
  return out;
}

/* --- Execution ----------------------------------------------------------------- */

function OpexRailDensifyCooldown(line, ev, now)
{
  local wait = (ev.cycle + 30).tointeger();
  if (wait < RAIL_DENSIFY_COOLDOWN) wait = RAIL_DENSIFY_COOLDOWN;
  line.rawset("railDensifyNext", now + wait);
  line.rawset("railDensifyLockUntil", now + 31);
}

/* true seulement si des fonds sont engages pour un clone ou un evitement. */
function OpexRailServiceRatingApplyDirect(owner, pick, surplus, now)
{
  local line = pick.line;
  local ev = pick.ev;
  if (!("railDensifyN" in line) || line.railDensifyN < ev.n) line.rawset("railDensifyN", ev.n);
  OpexSaveProjectionDrop(owner, line);
  if (ev.kind == "loop") {
    if (!OpexRailDensifyCanSpend(owner, ev.train)) return false;
    local train = OpexRailLoopClone(owner, line);
    if (train == null) {
      line.rawset("railDensifyCloneFails", ("railDensifyCloneFails" in line) ? line.railDensifyCloneFails + 1 : 1);
      line.rawset("railDensifyNext", now + 30);
      OpexRailDensifyLog(line, "fail", "reason=clone " + OpexRailDensifyFields(ev));
      return false;
    }
    line.rawset("railDensifyCloneFails", 0);
    line.rawset("railDensifyN", line.vehicles.len());
    OpexRailDensifyCooldown(line, ev, now);
    OpexRailDensifyLog(line, "clone", "train=" + train + " surplus=" + surplus + " " + OpexRailDensifyFields(ev));
    return true;
  }
  if (ev.kind == "admit") {
    /* Devis reel : la voie 1 tracee remplace l'estimation par la distance. */
    line.rawset("railDensifyLoopTried", true);
    local route = OpexDoubleGrowPrimaryRoute(line);
    if (route == null) {
      line.rawset("railDensifyNext", now + 7);
      OpexRailDensifyLog(line, "fail", "reason=route " + OpexRailDensifyFields(ev));
      return false;
    }
    local started = OpexRailLoopBegin(owner, line, route, pick.waiting, ev.trainCap);
    if (started) OpexRailDensifyCooldown(line, ev, now);
    else line.rawset("railDensifyNext", now + 7);
    OpexRailDensifyLog(line, "loop", "started=" + (started ? 1 : 0) + " surplus=" + surplus
        + " " + OpexRailDensifyFields(ev));
    return false;  // la recherche ne depense rien : le tour d'expansion continue
  }
  /* rail_densify_pax_extend : meme transaction, drapeau et journal propres. */
  local extend = ("extend" in ev) && ev.extend;
  local why = OpexRailDensifyBegin(owner, line, pick.model, pick.waiting, ev);
  /* geometry_resume (rail_siding_shape = 2) : recherche coupee par la garde,
   * reprise au curseur ; ni essai consomme ni delai propre. La garde borne
   * une tranche, pas la recherche : la passe voyageurs suivante a lieu au
   * prochain tour d'expansion (OpexRailDensifyPaxResume y reprend la ligne
   * avant tout autre choix), les autres taches tournent entre deux tranches. */
  if (why == "geometry_resume") RAIL_DENSIFY_PAX_NEXT = now;
  if (why != "busy" && why != "train_growth_busy" && why != "geometry_resume") {
    if (extend) line.rawset("railDensifyExtendTried", true);
    else line.rawset("railDensifySidingTried", true);
  }
  if (why != "") {
    if (why != "geometry_resume") line.rawset("railDensifyNext", now + (why == "geometry" ? 365 : 30));
    if (why == "cash" || why == "payback") OpexRailDensifyDeferQuote(owner, line, false, why);
    if (DECISION_LOG)
      OpexRailDensifyLog(line, "fail", "reason=" + (extend ? "extend_" : "siding_") + why + " "
          + OpexRailDensifyFields(ev) + (("shapeLog" in ev) ? " " + ev.shapeLog : ""));
    return false;
  }
  OpexRailDensifyCooldown(line, ev, now);
  if (DECISION_LOG)
    OpexRailDensifyLog(line, extend ? "extend" : "siding", "surplus=" + surplus + " " + OpexRailDensifyFields(ev)
        + (("shapeLog" in ev) ? " " + ev.shapeLog : ""));
  return true;
}

/* Reprise unique apres demarrage de la VM : un Save entre CloneVehicle et
 * l'ajout a line.vehicles laisse une rame aux ordres partages hors de toute
 * ligne. Elle est rattachee (et demarree) ; jamais de second clone. */
function OpexRailDensifyReconcile(owner)
{
  RAIL_DENSIFY_RECONCILED = true;
  local known = {};
  foreach (line in owner._lines) {
    if (line == null) continue;
    if (("vehicles" in line) && line.vehicles != null) foreach (v in line.vehicles) known.rawset(v, true);
    if (("scrapVehicles" in line) && line.scrapVehicles != null) foreach (v in line.scrapVehicles) known.rawset(v, true);
  }
  if (owner._vehiclesToRetire != null) foreach (v, _ in owner._vehiclesToRetire) known.rawset(v, true);
  if (OpexRailGrowBusy(owner)) {
    known.rawset(owner._trainGrowthState.pending.vehicle, true);
    known.rawset(owner._trainGrowthState.pending.newVehicle, true);
  }
  if (owner._locoReplacePending != null) {
    if ("vehicle" in owner._locoReplacePending) known.rawset(owner._locoReplacePending.vehicle, true);
    if ("newVehicle" in owner._locoReplacePending) known.rawset(owner._locoReplacePending.newVehicle, true);
  }
  foreach (line in owner._lines) {
    if (line == null || !("mode" in line) || line.mode != "rail"
        || !(("railDensifyN" in line) || (("railLoop" in line) && line.railLoop == 2))) continue;
    if ((owner._locoReplacePending != null && owner._locoReplacePending.lineId == line.lineId)
        || (OpexRailGrowBusy(owner) && owner._trainGrowthState.pending.lineId == line.lineId)
        || (("scrapping" in line) && line.scrapping)) continue;
    local live = OpexRailLoopLiveVehicles(line);
    if (live.len() == 0) continue;
    foreach (v, _ in AIVehicleList_SharedOrders(live[0])) {
      if ((v in known) || !AIVehicle.IsValidVehicle(v)) continue;
      known.rawset(v, true);
      if (AIVehicle.IsStoppedInDepot(v)) {
        /* Une rame arretee ancienne appartient a un autre circuit : n'y pas toucher. */
        if (AIVehicle.GetAge(v) > RAIL_DENSIFY_ORPHAN_AGE) continue;
        if (!AIVehicle.StartStopVehicle(v)) {
          AIVehicle.SellVehicle(v);
          OpexRailDensifyLog(line, "reconcile", "vehicle=" + v + " sold=1");
          continue;
        }
      }
      line.vehicles.append(v);
      line.trains = line.vehicles.len();
      line.rawset("vehCount", line.vehicles.len());
      OpexSaveProjectionDrop(owner, line);
      OpexRailDensifyLog(line, "reconcile", "vehicle=" + v + " adopted=1");
    }
  }
}

/* --- Point d'entree --------------------------------------------------------- */

/* Appele par _expandRailLines apres RAIL-LOOP (reprise apres Load) et avant
 * le traitement des biens longue distance et des evitements. true si des fonds ont ete engages. */
function OpexRailDensifySelect(owner, year)
{
  if (RAIL_DENSIFY <= 0 || !MODE_RAIL || owner == null || owner._lines == null
      || owner._lines.len() == 0) return false;
  local now = AIDate.GetCurrentDate();
  local lazy = (RAIL_DENSIFY_OPTS & 1) != 0;
  if (!lazy) OpexRailDensifySampleCash(now);
  if (!RAIL_DENSIFY_RECONCILED) OpexRailDensifyReconcile(owner);
  if (now < RAIL_DENSIFY_NEXT) return false;
  /* Suspendre les extensions pendant une conversion de voie qui modifie les lignes. */
  if (owner._railSearch != null && ("kind" in owner._railSearch) && owner._railSearch.kind == "upgrade") return false;
  RAIL_DENSIFY_NEXT = now + RAIL_DENSIFY_PERIOD;
  local surplus = lazy ? OpexRailDensifyLazySurplus(owner, now) : OpexRailDensifySurplus(owner);
  if (surplus <= 0) {
    if (DECISION_LOG) {
      local month = lazy ? AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) : RAIL_DENSIFY_CASH_MONTH;
      if (RAIL_DENSIFY_IDLE_MONTH != month) {
        RAIL_DENSIFY_IDLE_MONTH = month;
        OpexRailDensifyLog(null, "idle", "surplus=" + surplus + " net=" + OpexRailDensifyNetCash()
            + " samples=" + RAIL_DENSIFY_CASH.len());
      }
    }
    return false;
  }
  local mark = OpexOpsMeasureBegin();
  local count = owner._lines.len();
  local counts = {};
  local best = null;
  local examined = 0;
  local details = 0;
  local visited = 0;
  while (visited < count && examined < RAIL_DENSIFY_SCAN) {
    local line = owner._lines[(RAIL_DENSIFY_CURSOR + visited) % count];
    visited++;
    if (line == null || !("mode" in line) || line.mode != "rail" || !("kind" in line)
        || line.kind != "freight" || !("lineId" in line) || !("cargo" in line)) continue;
    examined++;
    local screen = OpexRailDensifyScreen(owner, line, now);
    local reason = screen.reason;
    local ev = null;
    if (reason == "") {
      local arrivals = OpexRailDensifyArrivals(owner, line, screen.live, screen.waiting, now);
      ev = OpexRailDensifyOffer(owner, line, screen.live, screen.kind, screen.waiting, screen.station, arrivals);
      /* The longer full return track can fail the throughput gate while a
       * shorter passing place pays. Price both permitted topologies. */
      if (ev.reason != "" && screen.kind == "admit" && (RAIL_DENSIFY & 2) != 0
          && !OpexRailGrowBusy(owner) && !("railDensifySidingTried" in line))
        ev = OpexRailDensifyOffer(owner, line, screen.live, "siding", screen.waiting, screen.station, arrivals);
      reason = ev.reason;
      /* Industrie introuvable ou fermee : la recherche par emplacement coute cher, pas avant un an. */
      if (reason == "no_production") { line.rawset("railDensifyNext", now + 30); OpexSaveProjectionDrop(owner, line); }
      if (reason == "no_industry") { line.rawset("railDensifyNext", now + 365); OpexSaveProjectionDrop(owner, line); }
      if (reason == "" && ev.capex > surplus * (RAIL_DENSIFY_SPEND_PCT / 100.0)) reason = "cash";
    }
    local key = reason == "" ? "ok" : reason;
    counts.rawset(key, ((key in counts) ? counts[key] : 0) + 1);
    if (ev != null && reason != "" && reason != "unsaturated" && details < 2) {
      details++;
      OpexRailDensifyLog(line, "reject", "reason=" + reason + " " + OpexRailDensifyFields(ev));
    }
    if (reason != "") continue;
    if (best == null || ev.score > best.ev.score)
      best = { line = line, ev = ev, waiting = screen.waiting, model = screen.live[0] };
  }
  RAIL_DENSIFY_CURSOR = (RAIL_DENSIFY_CURSOR + visited) % count;
  if (DECISION_LOG) {
    local text = "";
    foreach (key, value in counts) text += (text == "" ? "" : ",") + key + ":" + value;
    OpexRailDensifyLog(best != null ? best.line : null, "scan", "surplus=" + surplus
        + " examined=" + examined
        + " reasons=" + text + " ops=" + OpexOpsMeasureEnd(mark));
  }
  if (best == null) return false;
  return OpexRailDensifyApply(owner, best, surplus, now);
}

/* --- Lignes voyageurs (rail_densify_pax, defaut 2) ---------------------------- */

RAIL_DENSIFY_PAX_NEXT <- 0;        // date de la prochaine passe voyageurs (transitoire)
RAIL_DENSIFY_PAX_CURSOR <- 0;

/* Gain relatif d'une rame de plus -> capacite, transport et revenu suivants.
 * Le revenu suit le revenu realise de la ligne. Partage par PaxEval et par
 * l'extension (OpexRailDensifyExtendGain). */
function OpexRailDensifyPaxGain(line, ev, gain)
{
  ev.capNext = ev.capNow * (1.0 + gain);
  ev.carriedNext = ev.capNext;
  ev.extra = ev.capNext - ev.capNow;
  ev.revenue = line.lastRevenue * gain;
  // lastRevenue porte sur l annee civile precedente, y compris si elle est bissextile.
  if ((RAIL_BUILD_OPTIONS_MASK & 64) != 0 && ("buildDate" in line)) {
    local year = AIDate.GetYear(AIDate.GetCurrentDate());
    local first = AIDate.GetDate(year - 1, 1, 1);
    local end = AIDate.GetDate(year, 1, 1);
    if (line.buildDate > first && line.buildDate < end)
      ev.revenue *= (end - first).tofloat() / (end - line.buildDate);
  }
}

/* rail_densify_pax_extend : la rame n+1 ne rend que ce que le goulot laisse
 * passer. Rames utiles avant = min(n, nBefore), apres = min(n + 1, nAfter)
 * (OpexRailDensifyExtendNmax ; negatif = aucun troncon limitant). Une rame
 * roule toujours, meme sans croisement possible : au moins une rame avant.
 * gain = apres x E(n+1) / (avant x E(n)) - 1. nBefore et nAfter sont des
 * flottants, que la sauvegarde refuse : ils quittent le plan ici, avant que
 * le plan entre dans _trainGrowthState. */
function OpexRailServiceRatingExtendDirect(line, ev, plan)
{
  if (!("nBefore" in plan) || !("nAfter" in plan)) return;
  local nBefore = plan.nBefore, nAfter = plan.nAfter;
  plan.rawdelete("nBefore");
  plan.rawdelete("nAfter");
  local nowTrains = ev.n.tofloat();
  if (nBefore >= 0 && nBefore < nowTrains) nowTrains = nBefore;
  if (nowTrains < 1.0) nowTrains = 1.0;
  local nextTrains = (ev.n + 1).tofloat();
  if (nAfter >= 0 && nAfter < nextTrains) nextTrains = nAfter;
  local effNow = OpexRailDensifyEfficiency("siding", ev.n);
  local gain = nextTrains * OpexRailDensifyEfficiency("siding", ev.n + 1) / (nowTrains * effNow) - 1.0;
  ev.capNow = ev.q1 * nowTrains * effNow;
  ev.carriedNow = ev.capNow;
  OpexRailDensifyPaxGain(line, ev, gain);
}

/* Seconde rame d'une ligne voyageurs. Les rames voyageurs chargent a plein
 * aux deux bouts : tant que les deux gares gardent des voyageurs en attente,
 * le revenu de la ligne est borne par sa capacite, pas par l'offre. Critere
 * observe, sans modele d'offre (une ville n'a pas de production lisible) :
 *  - saturation : stock des deux gares >= deux rames, et au moins une
 *    demi-rame a chaque bout (regle d'AAAHogEx : stock > capacite / 2) ;
 *  - gain : revenu realise x (2 x rendement d'evitement - 1), soit +60 %.
 * La seconde rame partage la voie avec la premiere. Le calcul tient
 * compte du temps perdu a attendre le croisement pour ne pas compter
 * deux fois le revenu d'une rame seule.
 *  - retour <= 3 ans sur l'evitement + demi-rame (OpexRailDensifyPays). */
function OpexRailServiceRatingPaxEvalDirect(line, live, waitingA)
{
  /* Cycle de repli 60 jours et sejour 10 jours plus bas : approximations
   * historiques du journal, sans calibration citee. */
  local ev = { reason = "", kind = "siding", n = live.len(), q1 = 0.0, capNow = 0.0, capNext = 0.0,
               production = 0, stations = 2, arrivals = 0, peers = 0.0, rNow = 0, rNext = 0.0, waiting = waitingA, trainCap = 0,
               carriedNow = 0.0, carriedNext = 0.0, extra = 0.0, cycle = 60.0, k = 1.0,
               revenue = 0.0, running = 0, margin = 0, infra = 0, train = 0, capex = 0, score = 0.0 };
  local model = live[0];
  ev.trainCap = AIVehicle.GetCapacity(model, line.cargo);
  if (ev.trainCap <= 0) { ev.reason = "consist"; return ev; }
  local stationB = AIStation.GetStationID(line.stationB);
  if (!AIStation.IsValidStation(stationB)) { ev.reason = "station"; return ev; }
  local waitingB = AIStation.GetCargoWaiting(stationB, line.cargo);
  ev.arrivals = waitingB;  // journal : stock du bout B ; waiting = somme des deux bouts
  ev.waiting = waitingA + waitingB;
  local low = waitingA < waitingB ? waitingA : waitingB;
  if (ev.waiting < 2 * ev.trainCap || low * 2 < ev.trainCap) { ev.reason = "unsaturated"; return ev; }
  if (!("lastRevenue" in line) || line.lastRevenue <= 0) { ev.reason = "no_revenue"; return ev; }
  local oneWay = 0.0;
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    oneWay = line.predOneWayDays.tofloat();
  } else if (("effectiveSpeed" in line) && line.effectiveSpeed != null && line.effectiveSpeed > 0
      && ("distance" in line)) {
    oneWay = line.distance.tofloat() / (0.036 * line.effectiveSpeed);
  }
  if (oneWay > 0) ev.cycle = 2.0 * oneWay + 10.0;
  ev.oneWay <- oneWay;
  /* Rame n+1 : capacite n x E(n) -> (n+1) x E(n+1) ; n = 1 rend +60 % comme avant. */
  local effNext = OpexRailDensifyEfficiency("siding", ev.n + 1);
  local effNow = OpexRailDensifyEfficiency("siding", ev.n);
  local gain = (ev.n + 1) * effNext / (ev.n * effNow) - 1.0;
  ev.q1 = ev.trainCap * 2 * 30.4375 / ev.cycle;
  ev.capNow = ev.q1 * ev.n * effNow;
  ev.carriedNow = ev.capNow;
  OpexRailDensifyPaxGain(line, ev, gain);
  local stationA = AIStation.GetStationID(line.stationA);
  ev.rNow = AIStation.HasCargoRating(stationA, line.cargo) ? AIStation.GetCargoRating(stationA, line.cargo) : 0;
  ev.rNext = ev.rNow.tofloat();
  ev.running = AIVehicle.GetRunningCost(model);
  ev.train = OpexRailLoopTrainPrice(model);
  ev.infra = OpexRailDensifySidingInfra(line);
  if (!OpexRailDensifyPays(ev)) ev.reason = "payback";
  return ev;
}

/* rail_siding_shape = 2 : premiere ligne voyageurs dont la recherche
 * d'evitement a ete coupee par la garde (curseur railDensifyShapeCursor) et
 * qui passe encore le crible du selecteur ce jour (meme suite de tests que la
 * boucle d'OpexRailDensifyPaxSelect). Rend le choix a appliquer, ou null ; une
 * ligne qui ne passe plus le crible garde son curseur pour plus tard. */
function OpexRailDensifyPaxResume(owner, now, limit)
{
  foreach (line in owner._lines) {
    if (line == null || !("railDensifyShapeCursor" in line) || !("mode" in line) || line.mode != "rail"
        || !("kind" in line) || line.kind != "pax" || !("lineId" in line) || !("cargo" in line)
        || !("stationA" in line) || !("stationB" in line)) continue;
    local screen = OpexRailDensifyScreen(owner, line, now, true);
    local wait = screen.reason;
    local ev = null;
    if (wait == "" && (("extend" in screen) && screen.extend)) wait = "extend";
    if (wait == "" && (!("station_exit" in line.platformA) || !("lead" in line.platformA)
        || !("station_exit" in line.platformB) || !("lead" in line.platformB))) wait = "platform";
    if (wait == "") {
      ev = OpexRailDensifyPaxEval(line, screen.live, screen.waiting);
      if (ev.reason != "") wait = ev.reason;
      else if (ev.kind != "siding") wait = "kind";
      else if (ev.capex > limit) wait = "capex";
    }
    if (wait == "") return { line = line, ev = ev, waiting = screen.waiting, model = screen.live[0] };
    /* Motif d'attente d'une ligne en reprise (journal de decision seul). */
    if (DECISION_LOG) OpexRailDensifyLog(line, "pax_resume_wait", "reason=" + wait + " cursor=" + line.railDensifyShapeCursor);
  }
  return null;
}

/* Appele par _expandRailLines avant les evitements. Independant de rail_densify, le
 * fret garde son selecteur. true si les travaux d'evitement ont commence. */
function OpexPaxFirstScan(owner, year)
{
  if (!MODE_RAIL || owner == null
      || owner._lines == null || owner._lines.len() == 0) return false;
  local now = AIDate.GetCurrentDate();
  if (now < RAIL_DENSIFY_PAX_NEXT) return false;
  RAIL_DENSIFY_PAX_NEXT = now + RAIL_DENSIFY_PERIOD;
  if (OpexRailGrowBusy(owner) || !SAVE_FULL_STATE || owner._locoReplacePending != null
      || (owner._railSearch != null && ("kind" in owner._railSearch) && owner._railSearch.kind == "upgrade"))
    return false;
  /* Plafond d'un acte : capital au-dessus de la reserve de flotte. */
  local surplus = OpexAvailableCapital() - RAIL_FILL_RESERVE;
  local limit = surplus;
  if (surplus <= 0) return false;
  /* Une recherche d'evitement coupee par la garde reprend avant tout nouveau choix. */
  local again = OpexRailDensifyPaxResume(owner, now, limit);
  if (again != null) {
    OpexRailDensifyLog(again.line, "pax_resume", "surplus=" + surplus + " cursor=" + again.line.railDensifyShapeCursor);
    return OpexRailDensifyApply(owner, again, surplus, now);
  }
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local lines = owner._lines;
  local count = lines.len();
  local cursor = RAIL_DENSIFY_PAX_CURSOR;
  local scan = RAIL_DENSIFY_SCAN;
  local counts = DECISION_LOG ? {} : null;
  local best = null;
  local examined = 0;
  local details = 0;
  local visited = 0;
  while (visited < count && examined < scan) {
    local line = lines[(cursor + visited) % count];
    visited++;
    if (line == null || !("mode" in line) || line.mode != "rail" || !("kind" in line)
        || line.kind != "pax" || !("lineId" in line) || !("cargo" in line)
        || !("stationA" in line) || !("stationB" in line)) continue;
    examined++;
    local screen = OpexRailDensifyScreen(owner, line, now, true);
    local reason = screen.reason;
    local ev = null;
    if (reason == "" && (!("station_exit" in line.platformA) || !("lead" in line.platformA)
        || !("station_exit" in line.platformB) || !("lead" in line.platformB))) reason = "platform";
    if (reason == "") {
      ev = OpexRailDensifyPaxEval(line, screen.live, screen.waiting);
      if (("extend" in screen) && screen.extend) ev.extend <- true;
      reason = ev.reason;
      if (reason == "" && ev.capex > limit) reason = "cash";
    }
    if (counts != null) {
      local key = reason == "" ? "ok" : reason;
      counts.rawset(key, ((key in counts) ? counts[key] : 0) + 1);
      if (ev != null && reason != "" && reason != "unsaturated" && details < 2) {
        details++;
        OpexRailDensifyLog(line, "pax_reject", "reason=" + reason + " " + OpexRailDensifyFields(ev));
      }
    }
    if (reason != "") continue;
    if (best == null || ev.score > best.ev.score)
      best = { line = line, ev = ev, waiting = screen.waiting, model = screen.live[0] };
  }
  RAIL_DENSIFY_PAX_CURSOR = (cursor + visited) % count;
  if (DECISION_LOG) {
    local text = "";
    foreach (key, value in counts) text += (text == "" ? "" : ",") + key + ":" + value;
    OpexRailDensifyLog(best != null ? best.line : null, "pax_scan", "mode=2"
        + " surplus=" + surplus + " examined=" + examined
        + " reasons=" + text + " ops=" + OpexOpsMeasureEnd(mark));
  }
  if (best == null) return false;
  return OpexRailDensifyApply(owner, best, surplus, now);
}

/* Fin d'un chantier d'evitement ouvert par le selecteur de rames. Le journal distingue
 * enfin l'evitement termine de l'evitement annule. rail_densify_opts bit 4 :
 * une cause passagere (rame jamais rentree au depot, caisse au depot) rend
 * l'evitement a nouveau eligible, au plus deux fois (90 puis 180 jours). */
function OpexRailServiceRatingDirectDensifyEnd(owner, pending, reason)
{
  local line = owner._findLineById(pending.lineId);
  OpexRailDensifyLog(line, reason == "" ? "siding_done" : "siding_cancel",
      reason == "" ? "trains=" + (line != null ? line.vehicles.len() : -1) : "reason=" + reason);
  /* rail_densify_pax_extend : une extension reussie rend la ligne eligible a la suivante. */
  if (line != null && reason == "" && (("railDensifyExtendTried" in line) || ("railDensifyExtendDeferrals" in line))) {
    if ("railDensifyExtendTried" in line) line.rawdelete("railDensifyExtendTried");
    if ("railDensifyExtendDeferrals" in line) line.rawdelete("railDensifyExtendDeferrals");
    OpexSaveProjectionDrop(owner, line);
  }
  if (line == null || (RAIL_DENSIFY_OPTS & 4) == 0) return;
  if (reason == "approach_timeout" || reason == "depot_timeout" || reason == "depot_recheck"
      || reason == "extend_traffic")
    OpexRailDensifyDeferQuote(owner, line, false, reason);
}


/* The default bindings call the original closures directly. A new VM
 * restores an interrupted loop before making any new fleet decision. */
OpexRailLoopSelectOriginal <- OpexRailLoopSelect;
OpexRailLoopFailOriginal <- OpexRailLoopFail;
OpexRailLoopBuildOriginal <- OpexRailLoopBuildSecondTrack;
OpexRailLoopPrecheckOriginal <- OpexRailLoopArmPrecheck;
OpexRailFleetBackPlan <- OpexRailLoopBackPlan;
OpexRailFleetCommitClone <- OpexRailLoopClone;
OpexRailGrowDirectAdopt <- OpexRailGrowAdoptBase;
OpexRailGrowTraffic <- OpexRailLoopLiveVehicles;  // rames que le chantier d'un evitement de plus attend (rail_extend_resume bit 2)
RAIL_EXTEND_NO_HOLD <- false;  // un evitement de plus ne garde aucune rame au depot (rail_extend_resume bit 4)
function OpexRailLineNotReserved(line)
{
  return false;
}
OpexIsRailGrowLineReserved <- OpexRailLineNotReserved;
OpexSidingFleetReserved <- OpexRailLineNotReserved;

function OpexRailDensifyDispatch(owner, year)
{
  if (!RAIL_DENSIFY_RECONCILED && owner._railLoopState == null) {
    foreach (line in owner._lines) {
      if (line != null && ("railLoop" in line) && line.railLoop == 1
          && OpexRailLoopResumeLine(owner, line, AIDate.GetCurrentDate())) break;
    }
  }
  return OpexRailDensifySelect(owner, year);
}

function OpexRailDensifyCommitClone(owner, line)
{
  local live = OpexRailLoopLiveVehicles(line);
  if (live.len() != 1 || !OpexRailDensifyCanSpend(owner, OpexRailLoopTrainPrice(live[0]))) return null;
  return OpexRailLoopClone(owner, line);
}

/* A curved depot throat is usable if both service movements have a legal
 * continuation and the native command quotes the missing exit. */
function OpexRailDensifyDepotPrecheck(route, depot, k, flow)
{
  local why = OpexRailLoopPrecheckOriginal(route, depot, k, flow);
  if (why != "depot_front_curve") return why;
  local front = route[k];
  foreach (dir in [-flow, flow]) {
    local neighbor = route[k + dir];
    local j = k + 2 * dir;
    local beyond = (j >= 0 && j < route.len()) ? route[j] : neighbor + (neighbor - front);
    if ((j < 0 || j >= route.len()) && (!AIRail.IsRailStationTile(beyond)
        || AIStation.GetStationID(beyond) != AIStation.GetStationID(neighbor))) return why;
    if (!OpexSidingPathHasNoSharpTurn([depot, front, neighbor, beyond])) return why;
  }
  local exit = route[k + flow];
  if (AIRail.AreTilesConnected(depot, front, exit)) return "";
  local shield = AIAccounting();
  local test = AITestMode();
  return AIRail.BuildRail(depot, front, exit) ? "" : "depot_exit";
}

/* Price the physical second track, guard and depot turnout together. Each
 * signal run skips at least spacing tiles after a successful placement. */
function OpexRailDensifyTrackQuote(owner, state, tiles, trackCost)
{
  local line = state.line;
  local live = OpexRailLoopLiveVehicles(line);
  local station = AIStation.GetStationID(line.stationA);
  if (!AIStation.IsValidStation(station) || live.len() != 1 || trackCost < 0) return "quote_input";
  local waiting = AIStation.GetCargoWaiting(station, line.cargo);
  local arrivals = OpexRailDensifyArrivals(owner, line, live, waiting, AIDate.GetCurrentDate());
  local ratio = OpexSidingRouteTiles(tiles).tofloat() / OpexSidingRouteTiles(state.route);
  local spacing = OpexRailLoopSpacing(line);
  local signals = 3 + state.route.len() / spacing + tiles.len() / spacing;
  local cost = trackCost + signals * AIRail.GetBuildCost(state.railType, AIRail.BT_SIGNAL)
      + AIRail.GetBuildCost(state.railType, AIRail.BT_TRACK);
  local ev = OpexRailDensifyOffer(owner, line, live, "admit", waiting, station, arrivals, ratio, cost);
  local why = ev.reason;
  if (why == "" && !OpexRailDensifyCanSpend(owner, ev.capex)) why = "surplus";
  OpexRailDensifyLog(line, "quote", "reason=" + (why == "" ? "ok" : why) + " " + OpexRailDensifyFields(ev));
  if (why == "") line.rawset("railDensifyReturn", (ratio * 1000).tointeger());
  return why;
}

/* One reverse frontier after an exhausted search. Keep the scheduler's
 * original slice size and exclude the primary corridor in both directions. */
function OpexRailDensifyLoopFail(owner, line, reason, keptTrack2)
{
  local state = owner._railLoopState;
  if (!keptTrack2 && state != null && state.phase == "search" && !("reverseSearch" in state)
      && reason.len() >= 10 && (reason.slice(0, 10) == "astar_ABND" || reason.slice(0, 10) == "astar_NOPA")) {
    local ignored = [];
    foreach (tile, _ in state.blocked)
      if (tile != state.srcBack.station_exit && tile != state.goalBack.station_exit) ignored.append(tile);
    local oldType = AIRail.GetCurrentRailType();
    AIRail.SetCurrentRailType(state.railType);
    local finder = OpexCreateRailPathfinder([state.goalBack], [state.srcBack], ignored, OpexRailAstarWeight(line.distance));
    AIRail.SetCurrentRailType(oldType);
    if (finder != null) {
      finder._sourceStructs = false;
      state.pathfinder = finder;
      state.reverseSearch <- true;
      state.spent = 0;
      OpexRailLoopLog(line, "reverse", reason);
      return;
    }
  }
  OpexRailLoopFailOriginal(owner, line, reason, keptTrack2);
  if (!keptTrack2 && line != null && (reason == "surplus" || reason == "cash" || reason == "payback"
      || reason == "unsaturated" || reason == "extra_low" || reason == "no_production"))
    OpexRailDensifyDeferQuote(owner, line, true, reason);
}

function OpexRailDensifyBuildSecondTrack(owner, state, search)
{
  if ("reverseSearch" in state) {
    local tiles = OpexResolveSearchTiles(search);
    tiles.reverse();
    search.tiles <- tiles;
  }
  return OpexRailLoopBuildOriginal(owner, state, search);
}

/* Common adoption point, including a Load between launch and adoption.
 * Keep the siding's own selection cooldown in state.dates even when it is longer. */
function OpexRailDensifyGrowAdopt(owner, line, pending)
{
  OpexRailGrowDirectAdopt(owner, line, pending);
  line.rawset("railDensifyLockUntil", AIDate.GetCurrentDate() + 31);
  OpexSaveProjectionDrop(owner, line);
}

function OpexRailDensifyReserved(line)
{
  return line != null && (("railLoop" in line) && line.railLoop == 1
      || ("railDensifyLockUntil" in line) && AIDate.GetCurrentDate() < line.railDensifyLockUntil);
}

function OpexRailDensifyGrowReserved(line)
{
  if (OpexRailDensifyReserved(line)) return true;
  if (OpexLongGoodsCheckInputTarget(line)) return false;
  local v = line.vehicles[0];
  if (!AIVehicle.IsValidVehicle(v)) return true;
  local length = OpexRailGrowMaxTrainLength(line);
  /* Garder 8 unites GetLength de marge, soit une demi-tuile.
   * Cela permet de detecter une rame deja proche de la limite du quai. */
  return AIVehicle.GetNumWagons(v) - 1 >= OpexRailNominalMaxWagons(length)
      || AIVehicle.GetLength(v) + 8 > length * 16;
}

/* Both directions of an existing platform lead to the same opposite end.
 * Let the engine quote the exit rail, including foundations on legal slopes.
 * The pathfinder and final native track quote validate the selected turn. */
function OpexRailDensifyBackPlan(platform)
{
  local back = OpexRailLoopBackPlan(platform);
  if (platform == null || !("anchor" in platform) || !("step" in platform)
      || !("length" in platform) || !("station_exit" in platform) || !("lead" in platform)) return null;
  local far = platform.anchor + platform.step * (platform.length - 1);
  if (platform.station_exit != far && platform.station_exit != platform.anchor) return null;
  local exit = platform.station_exit == far ? platform.anchor : far;
  local dir = platform.station_exit == far ? -platform.step : platform.step;
  local lead = exit + dir;
  if (DECISION_LOG && AIMap.IsValidTile(lead))
    OpexDecide("RDENSE_END", "anchor=" + platform.anchor + " step=" + platform.step + " length=" + platform.length
        + " station_exit=" + platform.station_exit + " lead=" + platform.lead + " back_exit=" + exit
        + " back_lead=" + lead + " slope=" + AITile.GetSlope(lead) + " buildable=" + AITile.IsBuildable(lead)
        + " industry=" + AIIndustry.GetIndustryID(lead) + " station=" + AIStation.GetStationID(lead)
        + " depot=" + AIRail.IsRailDepotTile(lead) + " rail=" + AIRail.IsRailTile(lead));
  if (back != null) return back;
  if (!AIMap.IsValidTile(lead) || AIMap.DistanceManhattan(exit, lead) != 1
      || !AIRail.IsRailStationTile(exit) || AIStation.GetStationID(exit) != AIStation.GetStationID(platform.station_exit)
      || !OpexSidingRailSite(lead)) return null;
  local side = abs(dir) == 1 ? AIMap.GetMapSizeX() : 1;
  local shield = AIAccounting();
  local test = AITestMode();
  foreach (delta in [dir, side, -side]) {
    local next = lead + delta;
    if (AIMap.IsValidTile(next) && AIMap.DistanceManhattan(lead, next) == 1
        && AIRail.BuildRail(exit, lead, next))
      return { anchor = platform.anchor, step = platform.step, length = platform.length,
          direction = platform.direction, station_exit = exit, lead = lead };
  }
  return null;
}


/* Keep the saved pre-construction state and the siding's depot transaction. Trace the
 * actual platform exits (stationA/B may be a joined station's order tile).
 * SIDINGS' native geometry permits bends between private, straight switches. */
function OpexRailFindSidingForLength(owner, line, trainLength)
{
  /* Curseur de reprise lu puis retire tout de suite ; seul un nouvel arret de
   * la garde le repose (fin des deux passes, plan trouve ou route refusee :
   * plus de curseur). */
  local cursor = 0;
  if ("railDensifyShapeCursor" in line) {
    cursor = line.railDensifyShapeCursor;
    line.rawdelete("railDensifyShapeCursor");
  }
  local a = line.platformA, b = line.platformB;
  local route = OpexRailTraceLineTrackTiles(a.station_exit, a.lead, b.station_exit, true);
  if (route == null || !OpexDoubleGrowVerifyRoute(route, a, b)
      || !OpexRailLoopPlatformsExclusive(owner, line)
      || !OpexSidingCorridorExclusive(owner, line, route)
      || !OpexSidingDepotReachable(line.depot, route)) {
    OpexRailDensifyLog(line, "geometry", "reason=route_or_exclusivity");
    return null;
  }
  local length = (trainLength + 15) / 16;
  local count = route.len() - length - 8;
  if (count <= 0) {
    OpexRailDensifyLog(line, "geometry", "reason=short route=" + route.len() + " length=" + length);
    return null;
  }
  local stats = { seen = 0, bent = 0, blocked = 0 };
  local rejects = { depotProof = true };
  stats.cursor <- cursor;
  local budget = { nodes = 0, tests = 0, tested = {}, mark = OpexOpsMeasureBegin() };
  local window = OpexSidingShapeResume(line, route, length, 2, 2 + count - 1, rejects, budget, stats);
  if (window != null) {
    /* Cout de la recherche qui a trouve (journal de decision seul), memes
     * champs que la ligne geometry d'un echec, et rang de depart de la tranche. */
    if (DECISION_LOG) {
      local found = "route=" + route.len() + " tests=" + budget.tests + " windows=" + stats.seen
          + " bent=" + stats.bent + " ops=" + OpexOpsMeasureEnd(budget.mark);
      if ("start" in stats) found += " cursor=" + stats.start;
      foreach (key, value in rejects) if (key != "depotProof") found += " " + key + "=" + value;
      OpexRailDensifyLog(line, "geometry_found", found);
    }
    /* Extremites de l'evitement sur la voie principale, pour rail_densify_pax_extend. */
    window.plan.spans <- [[route[window.first], route[window.last]]];
    return window.plan;
  }
  /* windows : fenetres visitees ; bent : voie principale non droite aux
   * aiguilles ; blocked : cote sans chemin direct (deux par fenetre). */
  local fields = "route=" + route.len() + " tests=" + budget.tests + " windows=" + stats.seen
      + " bent=" + stats.bent + " blocked=" + stats.blocked + " ops=" + OpexOpsMeasureEnd(budget.mark);
  foreach (key, value in rejects) if (key != "depotProof") fields += " " + key + "=" + value;
  fields += " siding_shape=2";
  /* Rang de depart de la tranche et rang de reprise (-1 : les
   * deux passes sont finies, echec de geometrie definitif). */
  if ("next" in stats) {
    fields += " cursor=" + stats.start + " next=" + stats.next;
    if (stats.next >= 0) line.rawset("railDensifyShapeCursor", stats.next);
  }
  OpexRailDensifyLog(line, "geometry", fields);
  return null;
}

/* Insere [lo, hi] (bornes remises dans l'ordre) dans cuts trie par aiguille
 * amont. Tri par insertion : peu d'evitements, pas de fonction anonyme. */
function OpexRailDensifyCutInsert(cuts, lo, hi)
{
  if (lo > hi) { local swap = lo; lo = hi; hi = swap; }
  cuts.append([lo, hi]);
  for (local at = cuts.len() - 1; at > 0 && cuts[at - 1][0] > cuts[at][0]; at--) {
    local moved = cuts[at];
    cuts[at] = cuts[at - 1];
    cuts[at - 1] = moved;
  }
}

/* Rames qu'une ligne a evitements peut faire rouler, troncon par troncon.
 * R cases prennent oneWayDays jours : un troncon a voie unique de d cases est
 * occupe d x oneWayDays / R jours par passage, et chaque rame le passe deux
 * fois par cycle. Un troncon d'extremite garde en plus la rame a quai pendant
 * l'arret, arret = (cycleDays - 2 x oneWayDays) / 2 (modele de cycle de
 * PaxEval) : la ligne densifiable n'a qu'un quai par bout, l'ecran exclut
 * doubleTrack et tandemTrains, seules formes a quais platformA2 / platformB2.
 *   n = cycleDays / (2 x d x oneWayDays / R + bouts x arret),
 * bouts = gares touchees par le troncon (0 : troncon interieur,
 * n = cycleDays x R / (2 x oneWayDays x d) ; 1 : troncon d'extremite ;
 * 2 : ligne sans evitement, une rame). Sans temps de parcours : n = R / d.
 * cuts : [aiguille amont, aiguille aval] tries. Rend { n, d } du troncon le
 * plus limitant ; n = -1 si aucun troncon n'a de longueur. */
function OpexRailDensifyExtendNmax(R, cuts, oneWayDays, cycleDays)
{
  local dwell = (cycleDays - 2.0 * oneWayDays) / 2.0;
  if (dwell < 0) dwell = 0.0;
  local best = { n = -1.0, d = 0 };
  for (local i = 0; i <= cuts.len(); i++) {
    local s = i == 0 ? 0 : cuts[i - 1][1];
    local e = i == cuts.len() ? R - 1 : cuts[i][0];
    local d = e - s;
    if (d <= 0) continue;
    local ends = (i == 0 ? 1 : 0) + (i == cuts.len() ? 1 : 0);
    local n = oneWayDays > 0 ? cycleDays / (2.0 * d * oneWayDays / R + ends * dwell)
                             : R.tofloat() / d;
    if (best.n < 0 || n < best.n) { best.n = n; best.d = d; }
  }
  return best;
}

/* rail_densify_pax_extend (08/12) : evitements de plus pour la rame numero
 * `trains` d'une ligne qui a deja les siens (oldPlan.spans). La voie principale
 * est relue en prenant la voie droite a chaque aiguille en pointe. Seuil de
 * troncon thr = R x cycle / (2 x trains x aller) cases : a vitesse constante,
 * R cases prennent `oneWayDays` jours, et les `trains` rames se croisent
 * 2 x trains fois par cycle ; un troncon a voie unique plus long que l'ecart
 * entre deux croisements fait attendre une rame.
 * Recherche au mieux : liste de travail de troncons [s, e]. Pour un troncon
 * plus long que thr, palier ideal (aiguille amont qui laisse m troncons <= thr)
 * puis palier large (toute position constructible, [s + 3, e - 3 - W]). Une
 * fenetre trouvee remet en liste [s, first] et [last, e] ; un troncon sans
 * fenetre est journalise (tier=wide) et laisse tel quel. Aucun evitement
 * ajoute alors qu'un troncon a ete refuse : null. Le gain est ensuite borne
 * par le goulot reel (OpexRailDensifyExtendNmax) : nBefore, nAfter.
 * Aucune piece d'embranchement de depot, ni signal d'entree de depot : seuls
 * les deux signaux PBS de chaque evitement (OpexRSLoopAt, loopSignals[0] et
 * [1]) sont repris. */
function OpexRailDensifyExtendPlan(owner, line, trainLength16, trains, oneWayDays, cycleDays, oldPlan)
{
  local a = line.platformA, b = line.platformB;
  /* Les champs issue et tile donnent la cause et le lieu de l'arret du traceur (OpexRailGrowTraceAbort). */
  local trace = { stationA = a.station_exit, stationB = b.station_exit,
      platformA = { station_exit = a.station_exit, lead = a.lead }, issue = "", tile = -1 };
  /* rail_siding_shape : pieces d'embranchement connues, pour garder la voie
   * principale a une aiguille qui n'est pas dans l'axe. */
  if ("branches" in oldPlan) trace.branches <- oldPlan.branches;
  local route = OpexRailGrowTraceTrack(trace, true);
  if (route == null || route[route.len() - 1] != b.station_exit) {
    /* sub=null : le traceur s'est arrete (issue, tile) ; sub=end : route
     * rendue qui ne finit pas sur la sortie du quai B. */
    OpexRailDensifyLog(line, "extend_geometry", "reason=trace " + (route == null
        ? "sub=null issue=" + trace.issue + " tile=" + trace.tile
        : "sub=end route=" + route.len()));
    return null;
  }
  if (!OpexDoubleGrowVerifyRoute(route, a, b)
      || !OpexRailLoopPlatformsExclusive(owner, line)
      || !OpexSidingCorridorExclusive(owner, line, route)
      || !OpexSidingDepotReachable(line.depot, route)) {
    OpexRailDensifyLog(line, "extend_geometry", "reason=route_or_exclusivity");
    return null;
  }
  local R = route.len();
  local index = {};
  foreach (i, tile in route) index.rawset(tile, i);
  local oldCuts = [], cuts = [];
  foreach (span in oldPlan.spans) {
    if (!(span[0] in index) || !(span[1] in index)) {
      OpexRailDensifyLog(line, "extend_geometry", "reason=span route=" + R);
      return null;
    }
    OpexRailDensifyCutInsert(oldCuts, index[span[0]], index[span[1]]);
    OpexRailDensifyCutInsert(cuts, index[span[0]], index[span[1]]);
  }
  local thr = oneWayDays > 0 ? R.tofloat() * cycleDays / (2.0 * trains * oneWayDays) : R.tofloat() / trains;
  local length = (trainLength16 + 15) / 16;
  local W = length + 4;  // last - first d'un evitement (OpexRSShapeWindow)
  local work = [];
  local start = 0;
  foreach (cut in oldCuts) { work.append([start, cut[0]]); start = cut[1]; }
  work.append([start, R - 1]);
  local sections = work.len();
  local pieces = [], signals = [], quote = 0, need = 0, refused = 0, wide = 0;
  local spans = [];
  foreach (span in oldPlan.spans) spans.append([span[0], span[1]]);
  local signalCost = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_SIGNAL);
  /* rail_siding_shape : cases des evitements deja retenus dans ce plan (deux
   * evitements neufs ne se disputent aucune case) et embranchements cumules,
   * anciens compris, puisque le plan remplace l'ancien a l'adoption. */
  local reserved = {}, branches = [], shapes = "";
  if ("branches" in oldPlan) foreach (tile in oldPlan.branches) branches.append(tile);
  /* Budget neuf (opcodes et tests natifs) a chaque appel de
   * OpexRSShapeWindow, comme OpexRailDensifySidingPlan. */
  while (work.len() > 0) {
    local section = work.pop();
    local s = section[0], e = section[1];
    if (e - s <= thr) continue;
    /* Palier ideal : m troncons separes par m - 1 evitements couvrent (e - s) cases. */
    local m = 2;
    while ((e - s) - (m - 1) * W > m * thr) m++;
    local low = e - (m - 1) * (W + thr);
    local minFirst = low.tointeger();
    if (minFirst < low) minFirst++;
    if (minFirst < s + 3) minFirst = s + 3;
    local maxFirst = (s + thr).tointeger();
    if (maxFirst > e - 3 - W) maxFirst = e - 3 - W;
    local wideMin = s + 3, wideMax = e - 3 - W;
    local stats = { seen = 0, bent = 0, blocked = 0 };
    /* Formes libres : la place est comptee en pas, last peut aller jusqu'a
     * e - 3, la borne du palier large (wideMax + W). */
    stats.maxLast <- e - 3; stats.reserved <- reserved;
    local rejects = { depotProof = true };
    local tests = 0, ops = 0;
    local window = null, tier = "ideal";
    if (maxFirst >= minFirst) {
      local budget = { nodes = 0, tests = 0, tested = {}, mark = OpexOpsMeasureBegin() };
      window = OpexSidingShapeWindow(line, route, length, minFirst, maxFirst, rejects, budget, stats);
      tests += budget.tests;
      ops += OpexOpsMeasureEnd(budget.mark);
    }
    /* Palier large, sauf s'il ne fait que repeter la plage ideale. */
    if (window == null && wideMax >= wideMin
        && (maxFirst < minFirst || wideMin != minFirst || wideMax != maxFirst)) {
      tier = "wide";
      local budget = { nodes = 0, tests = 0, tested = {}, mark = OpexOpsMeasureBegin() };
      window = OpexSidingShapeWindow(line, route, length, wideMin, wideMax, rejects, budget, stats);
      tests += budget.tests;
      ops += OpexOpsMeasureEnd(budget.mark);
    }
    if (window == null) {
      refused++;
      local fields = "reason=window tier=wide route=" + R + " thr=" + thr + " s=" + s + " e=" + e + " m=" + m
          + " min_first=" + minFirst + " max_first=" + maxFirst + " wide_min=" + wideMin + " wide_max=" + wideMax
          + " tests=" + tests + " windows=" + stats.seen + " bent=" + stats.bent + " blocked=" + stats.blocked
          + " ops=" + ops;
      foreach (key, value in rejects) if (key != "depotProof") fields += " " + key + "=" + value;
      fields += " siding_shape=2";
      OpexRailDensifyLog(line, "extend_geometry", fields);
      continue;
    }
    if (tier == "wide") wide++;
    foreach (piece in window.plan.pieces) pieces.append(piece);
    signals.append(window.loop.signals[0]);
    signals.append(window.loop.signals[1]);
    quote += window.pieceQuote + 2 * signalCost;
    spans.append([route[window.first], route[window.last]]);
    OpexRailDensifyCutInsert(cuts, window.first, window.last);
    if ("branches" in window.plan) {
      foreach (tile in window.plan.branches) branches.append(tile);
      shapes += " [" + window.plan.shapeLog + "]";
    }
    need++;
    work.append([s, window.first]);
    work.append([window.last, e]);
  }
  if (need == 0 && refused > 0) {
    OpexRailDensifyLog(line, "extend_geometry", "reason=none_built route=" + R + " thr=" + thr
        + " refused=" + refused);
    return null;
  }
  /* Chaque evitement gare une rame par sens (signaux PBS a sens unique) : avec k
   * evitements, 2k rames peuvent attendre et une seule rouler sans que deux
   * rames se bloquent face a face. Au-dela, l'interblocage est possible. */
  if (trains > 2 * spans.len() + 1) {
    OpexRailDensifyLog(line, "extend_geometry", "reason=deadlock route=" + R + " thr=" + thr
        + " trains=" + trains + " sidings=" + spans.len());
    return null;
  }
  /* Goulot : la rame `trains` ne sert que si la ligne en porte plus que trains - 1. */
  local before = OpexRailDensifyExtendNmax(R, oldCuts, oneWayDays, cycleDays);
  local after = OpexRailDensifyExtendNmax(R, cuts, oneWayDays, cycleDays);
  if (after.n >= 0 && after.n <= trains - 1) {
    OpexRailDensifyLog(line, "extend_geometry", "reason=bottleneck route=" + R + " trains=" + trains
        + " n_before=" + before.n + " n_after=" + after.n + " d_max=" + after.d
        + " refused=" + refused + " need=" + need);
    return null;
  }
  local plan = { pieces = pieces, signals = signals, quote = quote, started = false, ready = false, spans = spans,
                 nBefore = before.n, nAfter = after.n };
  plan.clearTiles <- ("clearTiles" in oldPlan) ? oldPlan.clearTiles : length;
  /* OpexRailDensifyBegin retire du plan le champ shapeLog reserve au journal. */
  plan.branches <- branches; plan.shapeLog <- "sidings=" + need + shapes;
  OpexRailDensifyLog(line, "extend_plan", "route=" + R + " thr=" + thr + " trains=" + trains
      + " sections=" + sections + " need=" + need + " wide=" + wide + " refused=" + refused
      + " pieces=" + pieces.len() + " quote=" + quote
      + " n_before=" + before.n + " n_after=" + after.n + " d_max=" + after.d + shapes);
  return plan;
}

/* A valid route can lose its surplus or cargo during a depot trip or A*.
 * Give that topology at most two fresh quotes, 90 then 180 days apart.
 * Permanent geometry rejections and installed track never reach this path. */
function OpexRailDensifyDeferQuote(owner, line, loop, reason)
{
  local tried = loop ? "railDensifyLoopTried" : "railDensifySidingTried";
  local counter = loop ? "railDensifyLoopDeferrals" : "railDensifySidingDeferrals";
  /* Une ligne a evitement garde railDensifySidingTried : l'extension a son drapeau. */
  if (!loop && ("railDensifyExtendTried" in line)) {
    tried = "railDensifyExtendTried";
    counter = "railDensifyExtendDeferrals";
  }
  if (!(tried in line)) return;
  local failures = (counter in line) ? line[counter] + 1 : 1;
  line.rawset(counter, failures);
  if (failures < 3) {
    line.rawdelete(tried);
    local nextDate = AIDate.GetCurrentDate() + 90 * failures;
    if (loop) line.rawset("railLoopRetry", nextDate);
    if (!("railDensifyNext" in line) || line.railDensifyNext < nextDate)
      line.rawset("railDensifyNext", nextDate);
  }
  OpexSaveProjectionDrop(owner, line);
  OpexRailDensifyLog(line, "defer_quote", "kind=" + (loop ? "loop" : (tried == "railDensifyExtendTried" ? "extend" : "siding"))
      + " reason=" + reason + " failures=" + failures);
}
