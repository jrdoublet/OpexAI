// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_platform_fix (masque, defaut 3). Charge seulement si un bit est pose (OpexLoadRailPlatformFix). */

/* Bit 1. Hors des boucles, que rail_depot_pass traite, seule une rame a l'arret peut etre changee, en entier ou
 * de locomotive seulement. Le jeu envoie une rame au premier depot devant elle, meme au bout de la ligne, et
 * ne la retourne que si aucun n'est devant. Lancee, elle roule alors encore une ou deux cases : si sa queue passe
 * un signal a sens unique, le depot n'est plus accessible et la rame se perd. A quai, ou endormie dans un depot,
 * elle se retourne a l'endroit meme d'ou le jeu a cherche.
 * Si seule une rame en marche paierait, la ligne est revue des que cette rame est a quai. Rien n'est reserve en
 * attendant : la compagnie n'a qu'une transaction, et l'attente bloquerait la croissance de tout le rail. */
OPEX_PLATFORM_LATE <- { trains = [], refused = false };  // revue en cours : rames en marche, envoi refuse
/* Lignes qui attendent une rame a quai, { line, state, trains }, dans l'ordre. La revue passe toutes les lignes
 * de la compagnie une a une : le tour d'une ligne ne revient qu'apres des mois. Rien n'est sauvegarde : apres un
 * chargement, la ligne reprend son tour. */
OPEX_PLATFORM_DUE <- [];

function OpexPlatformSendAsks(line)
{
  return true;
}

/* L'etat du vehicule ne suffit pas : a quai, une rame dont la panne est deja programmee se dit en panne. */
function OpexPlatformStands(line, vehicle)
{
  if (OpexLongGoodsIsLoopLine(line)) return true;
  local at = AIVehicle.GetLocation(vehicle);
  return AIVehicle.GetCurrentSpeed(vehicle) == 0 && (AIRail.IsRailStationTile(at) || AIRail.IsRailDepotTile(at));
}

function OpexPlatformReady(line, vehicle)
{
  if (OpexPlatformStands(line, vehicle)) return true;
  OPEX_PLATFORM_LATE.trains.append(vehicle);
  return false;
}

function OpexPlatformSwapLoco(owner, line, vehicle, state, railType, kDec, onlyEngine = -1, diag = null)
{
  local best = OpexPlatformSwapLocoBefore(owner, line, vehicle, state, railType, kDec, onlyEngine, diag);
  return best != null && OpexPlatformReady(line, vehicle) ? best : null;
}

function OpexPlatformProject(current, target, vehicle, sale, line)
{
  local project = OpexPlatformProjectBefore(current, target, vehicle, sale, line);
  if (project == null || project.deltaP <= 0 || project.score <= 0) return project;
  return OpexPlatformReady(line, vehicle) ? project : null;
}

/* La rame a pu quitter le quai depuis la revue ; et le jeu refuse l'envoi si aucun depot n'est accessible : la
 * ligne attend alors son tour, car la meme rame, toujours a quai, serait refusee a chaque passage. */
function OpexPlatformSend(line, vehicle, daysLeft, from = "replace_locomotive")
{
  if (OpexLongGoodsIsLoopLine(line)) return OpexPlatformSendLoop(line, vehicle, daysLeft, from);
  local ready = OpexPlatformReady(line, vehicle);
  local sent = ready && AIVehicle.SendVehicleToDepot(vehicle);
  if (ready && !sent) OPEX_PLATFORM_LATE.refused = true;
  if (DECISION_LOG)
    OpexDecide("RAIL_PLATFORM", "phase=send line=" + line.lineId + " vehicle=" + vehicle + " at="
        + AIVehicle.GetLocation(vehicle) + " from=" + from + " ready=" + (ready ? 1 : 0) + " ok=" + (sent ? 1 : 0));
  return sent ? "sent" : "failed";
}

function OpexPlatformReview(line, state, date, force)
{
  for (local i = OPEX_PLATFORM_DUE.len() - 1; i >= 0; i--)
    if (OPEX_PLATFORM_DUE[i].line.lineId == line.lineId) OPEX_PLATFORM_DUE.remove(i);
  OPEX_PLATFORM_LATE = { trains = [], refused = false };
  this._locoReplaceReviewBeforePlatform(line, state, date, force);
  local late = OPEX_PLATFORM_LATE;
  if (this._locoReplacePending != null || (late.trains.len() == 0 && !late.refused)) return;
  state.nextDate = date;
  OPEX_PLATFORM_DUE.append({ line = line, state = state, trains = late.trains });  // sans rame : vite oubliee
  if (DECISION_LOG) OpexDecide("RAIL_PLATFORM", "phase=wait line=" + line.lineId);
}

/* Une revue au plus par passage, comme avant : celle d'une ligne dont la rame attendue est a quai, sinon la
 * suivante a son tour. */
function OpexPlatformStep()
{
  if (this._locoReplacePending == null && this._railExpansion == null)
    for (local i = 0; i < OPEX_PLATFORM_DUE.len(); i++) {
      local due = OPEX_PLATFORM_DUE[i], alive = false, stands = false;
      foreach (vehicle in due.trains) {
        if (!AIVehicle.IsValidVehicle(vehicle)) continue;
        alive = true;
        if (OpexPlatformStands(due.line, vehicle)) stands = true;
      }
      if (!alive || (("scrapping" in due.line) && due.line.scrapping)) {
        OPEX_PLATFORM_DUE.remove(i--);
        continue;
      }
      if (!stands) continue;
      this._locoReplaceReviewLine(due.line, due.state, AIDate.GetCurrentDate(), false);
      // Une revue effective retire l'entree, meme si elle en cree une autre.
      // Le second train peut la laisser intacte : passer a la suivante.
      if (i < OPEX_PLATFORM_DUE.len() && OPEX_PLATFORM_DUE[i] == due) continue;
      return;
    }
  this._locoReplaceStepBeforePlatform();
}

/* Les autres envois : une voiture de plus, et la rame gardee au depot pendant la pose d'un evitement de plus.
 * Une ligne a une seule rame n'a pas de signal a sens unique : sa rame part comme avant. */
function OpexPlatformCoachQuote(owner, line, p, sample, date)
{
  local reason = OpexPlatformCoachQuoteBefore(owner, line, p, sample, date);
  if (reason != "grow" || line.vehicles.len() < 2 || OpexPlatformStands(line, p.vehicle)) return reason;
  if (DECISION_LOG) OpexDecide("RAIL_PLATFORM", "phase=wait line=" + line.lineId + " from=coach");
  return "observation";  // l'observation continue : rien n'est ouvert, la ligne est revue a son tour
}

function OpexPlatformLinkSend(line, vehicle, from, quiet)
{
  if ((from == "coach" || from == "train_growth_pick" || from == "train_growth_approach") && line.vehicles.len() > 1
      && !OpexPlatformStands(line, vehicle)) return "deferred";
  return OpexPlatformLinkSendBefore(line, vehicle, from, quiet);
}

/* Bit 2. Une ligne de voyageurs a voie unique n'a qu'un quai par bout et attend le plein aux deux : des la
 * troisieme rame, celle qui charge fait attendre la suivante a l'entree, voyageurs a bord. Quand une rame de la
 * ligne attend ainsi une gare, la rame a quai saute a son ordre suivant, donc part, des qu'elle a fini de decharger
 * et que plus rien ne l'attend sur le quai. Les ordres de la ligne ne changent pas.
 * loads : ce que chaque rame a quai portait au jour lu avant. Rien n'est sauvegarde.
 * lines : les lignes de train de voyageurs, quelques-unes sur des centaines. Elles sont relues au changement de mois
 * et des que la compagnie a une ligne de plus ou de moins ; chaque jour, seules celles-la sont lues. */
OPEX_PLATFORM <- { day = 0, year = 0, month = 0, known = -1, lines = [], loads = {}, early = 0 };

function OpexPlatformTick(owner)
{
  OpexPlatformTickBefore(owner);
  local today = AIDate.GetCurrentDate(), p = OPEX_PLATFORM;
  if (today == p.day) return;
  p.day = today;
  local year = AIDate.GetYear(today), month = year * 12 + AIDate.GetMonth(today);
  if (month != p.month || owner._lines.len() != p.known) {
    p.month = month;
    p.known = owner._lines.len();
    p.lines = OpexPlatformLines(owner._lines);
  }
  if (year != p.year) {
    if (DECISION_LOG && p.year > 0) OpexDecide("RAIL_PLATFORM", "phase=year year=" + p.year + " early=" + p.early);
    p.year = year;
    p.early = 0;
  }
  local before = p.loads;
  p.loads = {};
  foreach (line in p.lines)
    if (("vehicles" in line) && line.vehicles != null && line.vehicles.len() > 2
        && !(("scrapping" in line) && line.scrapping) && !(("doubleTrack" in line) && line.doubleTrack == 1))
      OpexPlatformEarly(line, before);
}

function OpexPlatformLines(lines)
{
  local found = [];
  foreach (line in lines)
    if (line != null && ("mode" in line) && line.mode == "rail" && ("kind" in line) && line.kind == "pax")
      found.append(line);
  return found;
}

function OpexPlatformEarly(line, before)
{
  local trains = OpexRailLoopLiveVehicles(line), docked = [], awaited = {};
  if (trains.len() < 3) return;  // deux rames ont chacune leur quai
  foreach (v in trains) {
    local state = AIVehicle.GetState(v), stands = state == AIVehicle.VS_AT_STATION;  // presque toutes roulent
    if (!stands && (state != AIVehicle.VS_RUNNING || AIVehicle.GetCurrentSpeed(v) != 0)
        || !AIOrder.IsGotoStationOrder(v, AIOrder.ORDER_CURRENT)) continue;
    local station = AIStation.GetStationID(AIOrder.GetOrderDestination(v, AIOrder.ORDER_CURRENT));
    if (stands) docked.append({ vehicle = v, station = station });
    else awaited.rawset(station, true);
  }
  foreach (dock in docked) {
    local v = dock.vehicle, load = 0, left = 0, wanted = dock.station in awaited;
    foreach (cargo in [line.cargo, OpexRailSecondaryCargo(line)]) {
      if (AIVehicle.GetCapacity(v, cargo) <= 0) continue;
      load += AIVehicle.GetCargoLoad(v, cargo);
      if (wanted) left += AIStation.GetCargoWaiting(dock.station, cargo);
    }
    dock.load <- load;
    OPEX_PLATFORM.loads.rawset(v, dock);
    // La charge baisse tant que la rame decharge.
    if (!wanted || left > 0 || !(v in before) || before[v].station != dock.station || load < before[v].load) continue;
    local next = (AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT) + 1) % AIOrder.GetOrderCount(v);
    if (!AIOrder.SkipToOrder(v, next)) continue;
    awaited.rawdelete(dock.station);  // une place liberee suffit
    OPEX_PLATFORM.early++;
  }
}

function OpexPlatformFixInstall(mask)
{
  if (mask & 1) {
    ::OpexPlatformSwapLocoBefore <- ::OpexRailLocoSwapBestLoco;
    ::OpexRailLocoSwapBestLoco = OpexPlatformSwapLoco;
    ::OpexPlatformProjectBefore <- ::OpexEstimLocoReplaceProject;
    ::OpexEstimLocoReplaceProject = OpexPlatformProject;
    ::OpexPlatformSendLoop <- ::OpexLocoReplaceLoopSend;
    ::OpexLocoReplaceLoopSend = OpexPlatformSend;
    ::OpexLocoReplaceSendAsks = OpexPlatformSendAsks;
    ::OpexPlatformCoachQuoteBefore <- ::OpexCoachQuote;
    ::OpexCoachQuote = OpexPlatformCoachQuote;
    ::OpexPlatformLinkSendBefore <- ::OpexRailDoubleLinkSend;
    ::OpexRailDoubleLinkSend = OpexPlatformLinkSend;
    OpexAI._locoReplaceReviewBeforePlatform <- OpexAI._locoReplaceReviewLine;
    OpexAI._locoReplaceReviewLine <- OpexPlatformReview;
    OpexAI._locoReplaceStepBeforePlatform <- OpexAI._locoReplaceReactiveStep;
    OpexAI._locoReplaceReactiveStep <- OpexPlatformStep;
  }
  if (mask & 2) {
    ::OpexPlatformTickBefore <- ::OpexRailGrowTick;
    ::OpexRailGrowTick = OpexPlatformTick;
  }
}
