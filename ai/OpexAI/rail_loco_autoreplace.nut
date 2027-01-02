// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Echange de locomotive confie au jeu (rail_loco_autoreplace = 1, le defaut ; a 0, ce module n'est pas charge).
 * La revue choisit la locomotive comme dans rail_loco_swap.nut. Au lieu d'arreter un train au depot pour refaire sa
 * rame, elle range les trains de la ligne dans un groupe qui porte la regle "ancien modele -> nouveau". Le jeu change
 * chaque locomotive a la prochaine visite d'entretien du train : wagons, ordres et recettes restent, seul son numero
 * change (vehicle_identity.nut). Aucun train n'est detourne ni arrete, et la revue passe aussitot a la ligne suivante.
 * Le jeu sauvegarde les groupes, leur nom et leur regle : rien d'autre a sauvegarder. */
OPEX_LOCO_GROUP <- "OpexLoco "; // suivi de l'ancien modele, d'un tiret et du nouveau
OPEX_LOCO_PREFIX_LENGTH <- OPEX_LOCO_GROUP.len();
/* Les rames entieres a changer que la revue fait attendre a quai. rail_platform_fix, charge ensuite, tient cette
 * liste ; sans lui elle reste vide. */
OPEX_PLATFORM_LATE <- { trains = [], refused = false };

/* Un joueur peut renommer le groupe. Ne reconnaitre que le nom produit par Join.
 * Un point fait passer tointeger par un flottant, meme avec du texte apres. */
function OpexLocoGroupModels(name)
{
  if (name == null || name.find(OPEX_LOCO_GROUP) != 0) return null;
  local dash = name.find("-");
  if (!dash || name.find(".") != null) return null;
  try {
    local old = name.slice(OPEX_LOCO_PREFIX_LENGTH, dash).tointeger();
    local engine = name.slice(dash + 1).tointeger();
    if (engine < 0 || name != OPEX_LOCO_GROUP + old + "-" + engine) return null;
    return { current = old, engine = engine };
  } catch (e) {
    return null;
  }
}

/* Le train attend-il encore ? Une fois servi, ou si le nouveau modele n'est plus en vente, il quitte le groupe. */
function OpexLocoGroupWaits(v)
{
  local group = AIVehicle.GetGroupID(v);
  if (OpexLocoGroupModels(AIGroup.GetName(group)) == null) return false;
  return OpexLocoGroupPending(v, group);
}

function OpexLocoGroupPending(v, group)
{
  if (AIEngine.IsBuildable(AIGroup.GetEngineReplacement(group, AIVehicle.GetEngineType(v)))) return true;
  AIGroup.MoveVehicle(AIGroup.GROUP_DEFAULT, v);
  return false;
}

/* Le groupe de ce nom, -1 s'il n'existe pas, et le prix des locomotives promises aux trains qui attendent, toutes
 * lignes comprises. */
function OpexLocoGroupBook(name)
{
  local book = { group = -1, owed = 0 };
  foreach (g, ignored in AIGroupList()) {
    local other = AIGroup.GetName(g);
    local models = OpexLocoGroupModels(other);
    if (models == null) continue;
    if (other == name) book.group = g;
    local waiting = AIGroup.GetNumEngines(g, models.current);
    if (waiting > 0) book.owed += waiting * AIEngine.GetPrice(models.engine);
  }
  return book;
}

/* Une sauvegarde peut tomber entre deux commandes : le groupe nomme mais encore sans regle la recoit ici. */
function OpexLocoGroupReady(book, name, old, engine)
{
  if (book.group < 0) {
    // Le groupe prend ce choix a sa creation : une locomotive plus longue retire un wagon, et le train tient a quai.
    AIGroup.EnableWagonRemoval(true);
    local group = AIGroup.CreateGroup(AIVehicle.VT_RAIL, AIGroup.GROUP_INVALID);
    if (!AIGroup.IsValidGroup(group)) return false;
    if (!AIGroup.SetName(group, name)) {
      AIGroup.DeleteGroup(group);
      return false;
    }
    book.group = group;
  }
  return AIGroup.GetEngineReplacement(book.group, old) == engine || AIGroup.SetAutoReplace(book.group, old, engine);
}

/* Range les trains de l'ancien modele, sauf ceux plus longs que le train juge, tant que la caisse couvre toutes les
 * locomotives promises. Rend le nombre de trains ranges et de trains laisses faute de caisse, null si le jeu refuse. */
function OpexLocoGroupJoin(fleet, best)
{
  local name = OPEX_LOCO_GROUP + best.current + "-" + best.engine;
  local book = OpexLocoGroupBook(name);
  if (!OpexLocoGroupReady(book, name, best.current, best.engine)) return null;
  local price = AIEngine.GetPrice(best.engine);
  local done = { trains = 0, short = 0 };
  foreach (v in fleet) {
    // GetNumWagons compte la locomotive.
    if (AIVehicle.GetEngineType(v) != best.current || AIVehicle.GetNumWagons(v) > best.oldWagons + 1) continue;
    if (AICompany.GetBankBalance(AICompany.COMPANY_SELF) < book.owed + price) done.short++;
    else if (AIGroup.MoveVehicle(book.group, v)) {
      book.owed += price;
      done.trains++;
    }
  }
  return done;
}

/* Remplace OpexRailLocoSwapReview : memes dates et meme choix. La ligne entiere change de modele, y compris ses trains
 * trop jeunes pour etre juges : le plus lent retient les autres. L'echange d'une rame entiere passe d'abord, meme s'il
 * attend qu'elle soit a quai : la ligne est alors revue ce jour-la. */
function OpexRailLocoSwapReviewByGame(owner, line, state, date, force)
{
  if (!SAVE_FULL_STATE || (("scrapping" in line) && line.scrapping) || !("depot" in line)
      || !AIRail.IsRailDepotTile(line.depot) || !("vehicles" in line) || line.vehicles == null
      || OPEX_PLATFORM_LATE.trains.len() > 0 || (!force && date < state.nextDate)) return;
  local railType = AIRail.GetRailType(line.depot);
  local kDec = OpexComputeDiscountFactor().K_dec;
  local retiring = owner._vehiclesToRetire;
  local diag = null;
  if (DECISION_LOG) diag = { rank = OPEX_RAIL_LOCO_SWAP_WHY.skipped, why = "skipped", project = null, engine = -1 };
  local fleet = [];
  local best = null;
  foreach (v in line.vehicles) {
    if (!AIVehicle.IsValidVehicle(v) || (retiring != null && v in retiring) || OpexLocoGroupWaits(v)) continue;
    fleet.append(v);
    local candidate = OpexLocoGroupBest(owner, line, v, state, railType, kDec, -1, diag);
    if (candidate != null && (best == null || candidate.score > best.score)) best = candidate;
  }
  if (best == null)
    OpexRailLocoSwapLog(line.lineId, -1, -1, 0, "no_candidate" + (diag != null ? " why=" + diag.why : ""));
  else if (OpexRailLineLostBlocked(line, "loco_swap"))
    OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 0, "lost_guard");
  else {
    local done = OpexLocoGroupJoin(fleet, best);
    if (done == null) OpexRailLocoSwapLog(line.lineId, best.current, best.engine, 0, "rule");
    else {
      if (done.trains > 0) {
        // Les prochains trains de la ligne naissent avec le nouveau modele.
        line.loco = OpexLocoReplaceBuildSpec(best.engine, line.cargo, false);
        OpexSaveProjectionInvalidate(owner, line);
      }
      OpexRailLocoSwapLog(line.lineId, best.current, best.engine, done.trains > 0 ? 1 : 0,
          (done.trains > 0 ? "depot trains=" + done.trains : "cash") + " short=" + done.short);
      // Le reste de la ligne est revu des le prochain tour, sans attendre un an.
      if (done.short > 0) return;
    }
  }
  state.nextDate = AIDate.GetDate(AIDate.GetYear(date) + 1, AIDate.GetMonth(date), 1) + AIDate.GetDayOfMonth(date) - 1;
}

/* La ligne du train servi. Quand deux trains d'une ligne sont servis entre deux lectures des evenements, le second peut
 * prendre le numero que le premier vient de rendre. Le suivi des numeros croit alors a un achat et oublie le premier :
 * il reprend ici sa place, son travail en cours le suit, et il repart s'il est arrete au depot. */
function OpexLocoGroupLine(owner, old, v)
{
  local lines = [];
  foreach (line in owner._lines) {
    if (OpexLineVehicleType(line) != AIVehicle.VT_RAIL || !("vehicles" in line) || line.vehicles == null) continue;
    if (OpexWaterContains(line.vehicles, v)) return line;
    if (!("scrapping" in line) || !line.scrapping) lines.append(line);
  }
  foreach (line in lines) {
    if (!OpexIdentityMatches(line, v)) continue;
    line.vehicles.append(v);
    OpexIdentityTrain(owner, old, v, line);
    return line;
  }
  // A station disappeared while a group was being served. The replacement
  // and the train reusing its number must still share the same order list.
  if (!AIVehicle.IsPrimaryVehicle(old) || !AIVehicleList_SharedOrders(v).HasItem(old)) return null;
  local found = null;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (!OpexWaterContains(line.vehicles, old) || !("stationA" in line) || !("stationB" in line)) continue;
    local a = AIStation.GetStationID(line.stationA);
    local b = AIStation.GetStationID(line.stationB);
    if (AIStation.IsValidStation(a) == AIStation.IsValidStation(b)) continue;
    if (!OpexVehicleServesStation(v, AIStation.IsValidStation(a) ? a : b)) continue;
    if (found != null) return null;
    found = line;
  }
  if (found != null) {
    found.vehicles.append(v);
    OpexIdentityTrain(owner, old, v, found);
  }
  return found;
}

/* Apres le suivi du nouveau numero : le train servi quitte son groupe. Le chantier d'un second train, lui, suit le
 * numero de son train avant ce suivi, qui compare les deux. */
function OpexOnVehicleAutoreplacedByGame(event)
{
  local e = AIEventVehicleAutoReplaced.Convert(event);
  // rail_pax_service.nut, s'il est charge, l'est apres ce module.
  if (e != null && "_beforeServiceReconcile" in OpexAI)
    foreach (job in PAX_SERVICE.jobs) if (job.vehicle == e.GetOldVehicleID()) job.vehicle = e.GetNewVehicleID();
  this._onVehicleAutoreplacedBeforeByGame(event);
  if (e == null) return;
  local v = e.GetNewVehicleID();
  if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL
      || (this._vehiclesToRetire != null && v in this._vehiclesToRetire)) return;
  local line = OpexLocoGroupLine(this, e.GetOldVehicleID(), v);
  if (line != null && line.trains != line.vehicles.len()) {
    line.trains = line.vehicles.len();
    line.vehCount <- line.trains;
    OpexDropFleetProjection(this, line);
  }
  local group = AIVehicle.GetGroupID(v);
  local models = OpexLocoGroupModels(AIGroup.GetName(group));
  if (models == null || OpexLocoGroupPending(v, group) || !DECISION_LOG) return;
  local current = models.current;
  local engine = AIVehicle.GetEngineType(v);
  if (engine != current) OpexRailLocoSwapLog(line != null ? line.lineId : -1, current, engine, 1, "started");
}

/* Un train appele au depot pour un wagon de plus y change aussi de locomotive. L'evenement attend le passage suivant :
 * le lire d'abord, sinon l'ajout croit son train disparu et s'arrete, ou vend comme un achat rate un autre train de la
 * ligne change dans ce depot. */
function OpexRailServiceRatingTickDirectByGame(owner)
{
  if (OpexRailGrowBusy(owner) && AIEventController.IsEventWaiting()) owner._processEvents();
  return OpexRailServiceRatingTickDirectBeforeByGame(owner);
}

/* De meme pour le train dont la revue attend l'arrivee au depot pour changer la rame entiere. */
function OpexLocoReplaceReactiveStepByGame()
{
  if (this._locoReplacePending != null && AIEventController.IsEventWaiting()) this._processEvents();
  this._locoReplaceReactiveStepBeforeByGame();
}

/* Les chantiers d'un second train passent en fin de tour (rail_pax_service.nut). Le train que le jeu vient de changer
 * leur parait perdu : ils demontent leur evitement, ou le laissent sans second train. Lire d'abord l'evenement. */
function OpexRefreshTownPopulationByGame()
{
  if ("_beforeServiceReconcile" in OpexAI && PAX_SERVICE.jobs.len() > 0 && AIEventController.IsEventWaiting())
    this._processEvents();
  this._refreshTownPopulationBeforeByGame();
}

/* Jusqu'a la lecture de l'evenement, la ligne garde l'ancien numero. Le crible le croit retire par un tiers et interdit
 * deux ans de croissance : rendre la ligne comme elle etait, elle sera revue au passage suivant. */
function OpexRailDensifyScreenByGame(owner, line, now, pax = false)
{
  local seen = ("railDensifyN" in line) ? line.railDensifyN : 0;
  local out = OpexRailDensifyScreenBeforeByGame(owner, line, now, pax);
  if (seen > 0 && line.railDensifyN < seen && AIEventController.IsEventWaiting()) {
    OpexRailDensifyLog(line, "ban_lifted", "reason=unread_events n=" + line.railDensifyN + " seen=" + seen);
    line.railDensifyN = seen;
    delete line.railDensifyBan;
    out.reason = "pending";
  }
  return out;
}

/* Les trains d'une ligne fermee sont vendus au depot : hors du groupe, sinon le jeu les y equiperait juste avant. */
function OpexTriggerScrapLineByGame(line, criterion)
{
  if (OpexLineVehicleType(line) == AIVehicle.VT_RAIL && ("vehicles" in line) && line.vehicles != null)
    foreach (v in line.vehicles)
      if (AIVehicle.IsValidVehicle(v) && AIGroup.IsValidGroup(AIVehicle.GetGroupID(v)))
        AIGroup.MoveVehicle(AIGroup.GROUP_DEFAULT, v);
  return this._triggerScrapLineBeforeByGame(line, criterion);
}

/* Le choix de la revue, pris avant que rail_platform_fix n'en ecarte les trains en marche : aucun n'est envoye ici, et
 * attendre un train a quai retarderait la ligne pour rien. */
OpexLocoGroupBest <- OpexRailLocoSwapBestLoco;
::OpexRailLocoSwapReview = OpexRailLocoSwapReviewByGame;
OpexRailServiceRatingTickDirectBeforeByGame <- OpexRailServiceRatingTickDirect;
::OpexRailServiceRatingTickDirect = OpexRailServiceRatingTickDirectByGame;
OpexRailDensifyScreenBeforeByGame <- OpexRailDensifyScreen;
::OpexRailDensifyScreen = OpexRailDensifyScreenByGame;
OpexAI._locoReplaceReactiveStepBeforeByGame <- OpexAI._locoReplaceReactiveStep;
OpexAI._locoReplaceReactiveStep <- OpexLocoReplaceReactiveStepByGame;
OpexAI._refreshTownPopulationBeforeByGame <- OpexAI._refreshTownPopulationDuringSlack;
OpexAI._refreshTownPopulationDuringSlack <- OpexRefreshTownPopulationByGame;
OpexAI._onVehicleAutoreplacedBeforeByGame <- OpexAI._onVehicleAutoreplaced;
OpexAI._onVehicleAutoreplaced <- OpexOnVehicleAutoreplacedByGame;
OpexAI._triggerScrapLineBeforeByGame <- OpexAI._triggerScrapLine;
OpexAI._triggerScrapLine <- OpexTriggerScrapLineByGame;
