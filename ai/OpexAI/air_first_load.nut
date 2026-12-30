// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Premier depart charge des avions (reglage air_first_load, defaut 0). Charge par OpexLoadAirFirstLoad
 * seulement si le reglage vaut 1 : au defaut, aucune de ces fonctions n'existe et aucune fonction
 * n'est remplacee.
 *
 * Bit 1 : la fiche de plein chargement du comportement adopte est posee avant le premier
 * StartStopVehicle au lieu d'apres l'inscription de la ligne. La copie generee d'OpexBuildAirRoute
 * appelle OpexAirFirstLoadPrepare juste avant la boucle des demarrages. La preparation joue
 * OpexAirFirstLoadPose, copie du traitement de OpexAirPickupSet, sur
 * une ligne provisoire : memes conditions, meme ordre (bout A puis bout B), meme avion (le
 * fondateur), memes commandes, meme fiche. A l'inscription, OpexAirPickupSet adopte cette fiche ;
 * si la preparation n'a rien pose, la pose historique s'applique telle quelle. Le pas, la levee et
 * la fiche restent ceux du comportement adopte.
 *
 * Horloge de l'aller : le pas ne joue qu'apres l'inscription. Si le fondateur charge deja au bout
 * arme a l'adoption (course que la base perd), il est arrive au quai pendant la fenetre, sans pas
 * pour le voir. L'aller se compte alors depuis le dernier instant ou il n'y etait pas encore (la
 * pose, ou une observation de la fenetre : OpexAirFirstLoadSeen) : la tenue ne depasse jamais un
 * aller depuis son premier chargement ; elle peut en perdre la part de roulage non observee.
 *
 * Sauvegarde : de la preparation a l'inscription, la ligne provisoire est le seul porteur de la
 * fiche. Elle est inscrite dans AIR_FIRST_PENDING avant toute commande de pose, et Save l'ecrit
 * comme fiche de retrait (airPickupRelease, format de persist.nut) : au chargement, la file de
 * retrait de la base ote le drapeau et rejoint les ordres partages.
 *
 * Journal (DECISION_LOG seulement) : une ligne a l'adoption (date reelle de la pose), puis une
 * ligne au premier pas ou le fondateur n'est plus a l'ordre arme, ou au pas qui leve la ligne avant
 * ce depart (armed=0 : le fondateur part sans le drapeau ; les appelants ne jouent plus le pas quand
 * aucune ligne n'est armee). L'enveloppe du pas qui l'ecrit n'est installee qu'a une adoption
 * journalisee et se retire apres le dernier depart ecrit : sans journal, le pas reste celui de base. */

AIR_FIRST_PENDING <- null; // ligne provisoire de la preparation jusqu'a l'inscription ; ecrite par Save comme fiche de retrait
AIR_FIRST_WATCH <- null;   // journal seulement : premiers departs restant a ecrire ; null quand l'enveloppe du pas n'est pas installee ; non sauvegarde

// Retire une fiche preparee qui n'a pas ete adoptee (route abandonnee, ligne differente). La fiche
// reste ecrite par Save tant que le retrait n'a pas abouti ; un echec la passe a la file de base.
function OpexAirFirstLoadDrop()
{
  local line = AIR_FIRST_PENDING;
  if (line != null && ("airPickup" in line) && !OpexAirPickupClear(line))
    AIR_PICKUP_RELEASE.append(OpexAirPickupReleaseRecord(line));
  ::AIR_FIRST_PENDING = null;
}

// Appelee par la copie generee d'OpexBuildAirRoute apres la pose, puis dans la fenetre qui suit les
// demarrages (lecture seule) : derniere date ou le fondateur n'etait pas en chargement a l'ordre arme.
function OpexAirFirstLoadSeen()
{
  local line = AIR_FIRST_PENDING;
  if (line == null || !("airPickup" in line)) return;
  local pickup = line.airPickup;
  if (!OpexAirPickupLoading(pickup.plane, pickup.order)) line.free <- AIDate.GetCurrentDate();
}

// Appelee par la copie generee d'OpexBuildAirRoute, avant le premier StartStopVehicle. Les champs
// de la ligne provisoire sont ceux que la pose lit sur la ligne inscrite (task_air.nut).
function OpexAirFirstLoadPrepare(plan, airportA, airportB, built, cargo)
{
  OpexAirFirstLoadDrop();
  local line = { lineId = -1, cargo = cargo, stationA = airportA, stationB = airportB,
      distance = plan.distance, vehicles = built };
  ::AIR_FIRST_PENDING = line;
  OpexAirFirstLoadPose(null, line, built[0], plan);
  OpexAirFirstLoadSeen();
}

// Remplace OpexAirPickupSet. La fiche preparee est adoptee si elle porte sur cet avion et sur ces
// deux gares ; sinon elle est retiree et la pose de base s'applique.
function OpexAirPickupSetFirstLoad(owner, line, plane, buildPlan)
{
  local pending = AIR_FIRST_PENDING;
  if (pending == null || !("airPickup" in pending)) {
    ::AIR_FIRST_PENDING = null;
    OpexAirPickupSetBeforeFirstLoad(owner, line, plane, buildPlan);
    return;
  }
  local pickup = pending.airPickup;
  if (pickup.plane != plane || AIR_PICKUP_RELEASE.len() > 0 || (line in AIR_PICKUP_ARMED)
      || pickup.stations[0] != OpexAirLineStationId(line, 0)
      || pickup.stations[1] != OpexAirLineStationId(line, 1)) {
    OpexAirFirstLoadDrop();
    OpexAirPickupSetBeforeFirstLoad(owner, line, plane, buildPlan);
    return;
  }
  // La ligne porte la fiche avant que la ligne provisoire ne la lache.
  line.airPickup <- pickup;
  OpexAirPickupArm(owner, line);
  OpexAirPickupDropProjection(owner, line);
  // Deja en chargement au bout arme : l'aller part du dernier instant vu hors du quai, non du pas
  // qui suivra (le pas de base garde cette echeance tant que le chargement dure).
  local held = ("free" in pending) && OpexAirPickupLoading(pickup.plane, pickup.order);
  if (held) pickup.deadline = pending.free + pickup.waitDays;
  ::AIR_FIRST_PENDING = null;
  OpexAirPickupLog(line, pickup, "set");
  if (DECISION_LOG) OpexAirFirstLoadLogSet(line, pending, held);
}

function OpexSaveFirstLoad()
{
  local data = this._saveBeforeFirstLoad();
  local line = AIR_FIRST_PENDING;
  if (line != null && ("airPickup" in line)) {
    // Ne jamais etendre AIR_PICKUP_RELEASE, que la sauvegarde complete rend tel quel.
    local release = ("airPickupRelease" in data) ? data.airPickupRelease.slice(0) : [];
    release.append(OpexAirPickupReleaseRecord(line));
    data.airPickupRelease <- release;
  }
  return data;
}

function OpexAirFirstLoadDateText(date)
{
  local text = AIDate.GetYear(date) + "-" + AIDate.GetMonth(date) + "-" + AIDate.GetDayOfMonth(date);
  return text;
}

function OpexAirFirstLoadLogSet(line, pending, held)
{
  local pickup = line.airPickup;
  local posed = ("posed" in pending) ? pending.posed : -1;
  local now = AIDate.GetCurrentDate();
  // held=1 : le fondateur charge deja ; clock= est le depart de l'aller (dernier instant vu hors du quai).
  local clock = held ? pending.free : -1;
  OpexDecide("AIR_FIRST_LOAD", "line=" + line.lineId + " end=" + (pickup.order == 0 ? "A" : "B")
      + " plane=" + pickup.plane + " posed=" + (posed < 0 ? "none" : OpexAirFirstLoadDateText(posed))
      + " days=" + (posed < 0 ? -1 : now - posed) + " held=" + (held ? 1 : 0)
      + " clock=" + (clock < 0 ? "none" : OpexAirFirstLoadDateText(clock)) + " action=set");
  if (AIR_FIRST_WATCH == null) {
    ::AIR_FIRST_WATCH = [];
    ::OpexAirFirstLoadBaseStep <- OpexAirPickupStep;
    ::OpexAirPickupStep = OpexAirFirstLoadStep;
  }
  // Le fondateur deja en chargement est vu par l'adoption ; ses jours a quai partent de clock.
  AIR_FIRST_WATCH.append({ line = line, plane = pickup.plane, order = pickup.order,
      station = pickup.stations[pickup.order], posed = posed, seen = held, clock = clock,
      first = held ? now : -1, last = held ? now : -1 });
}

// Journal seulement. Le premier depart du fondateur depuis son bout arme : chargement, capacite et
// jours a quai, du depart de l'aller (clock, ou premier pas qui l'a vu en chargement) au dernier pas
// qui l'a vu en chargement a cet ordre ; unseen_days : la part d'avant l'adoption, sans pas.
function OpexAirFirstLoadWatch(now)
{
  for (local i = AIR_FIRST_WATCH.len() - 1; i >= 0; i--) {
    local w = AIR_FIRST_WATCH[i];
    if (!AIVehicle.IsValidVehicle(w.plane)) {
      AIR_FIRST_WATCH.remove(i);
      continue;
    }
    if (AIOrder.ResolveOrderPosition(w.plane, AIOrder.ORDER_CURRENT) == w.order) {
      w.seen = true;
      if (OpexAirPickupLoading(w.plane, w.order)) {
        if (w.first < 0) w.first = now;
        w.last = now;
      }
      continue;
    }
    if (!w.seen) continue;
    OpexAirFirstLoadLogDepart(w);
    AIR_FIRST_WATCH.remove(i);
  }
}

// Journal seulement. Apres le pas de base : une ligne qu'il a levee ne retient plus son fondateur,
// qui part sans le drapeau. Ecrit maintenant, car sans ligne armee le pas n'est plus joue.
function OpexAirFirstLoadReleased()
{
  for (local i = AIR_FIRST_WATCH.len() - 1; i >= 0; i--) {
    local w = AIR_FIRST_WATCH[i];
    if (w.line in AIR_PICKUP_ARMED) continue;
    if (AIVehicle.IsValidVehicle(w.plane)) OpexAirFirstLoadLogDepart(w);
    AIR_FIRST_WATCH.remove(i);
  }
}

function OpexAirFirstLoadLogDepart(w)
{
  local cargo = w.line.cargo;
  OpexDecide("AIR_FIRST_LOAD", "line=" + w.line.lineId + " end=" + (w.order == 0 ? "A" : "B")
      + " plane=" + w.plane + " posed=" + (w.posed < 0 ? "none" : OpexAirFirstLoadDateText(w.posed))
      + " load=" + AIVehicle.GetCargoLoad(w.plane, cargo) + " cap=" + AIVehicle.GetCapacity(w.plane, cargo)
      + " quay_days=" + (w.first < 0 ? -1 : w.last - (w.clock < 0 ? w.first : w.clock))
      + " unseen_days=" + (w.clock < 0 || w.first < 0 ? 0 : w.first - w.clock) + " seen=" + (w.seen ? 1 : 0)
      + " armed=" + ((w.line in AIR_PICKUP_ARMED) ? 1 : 0) + " action=depart");
}

// Installee sous journal seulement (OpexAirFirstLoadLogSet), retiree apres le dernier depart ecrit.
function OpexAirFirstLoadStep(now)
{
  OpexAirFirstLoadWatch(now);
  OpexAirFirstLoadBaseStep(now);
  OpexAirFirstLoadReleased();
  // Plus rien a ecrire : le pas redevient celui de base jusqu'a la prochaine adoption.
  if (AIR_FIRST_WATCH.len() == 0) {
    ::OpexAirPickupStep = OpexAirFirstLoadBaseStep;
    ::AIR_FIRST_WATCH = null;
  }
}

::OpexAirPickupSetBeforeFirstLoad <- OpexAirPickupSet;
::OpexAirPickupSet = OpexAirPickupSetFirstLoad;
::OpexBuildAirRoute = OpexBuildAirRouteFirstLoad;
OpexAI._saveBeforeFirstLoad <- OpexAI.Save;
OpexAI.Save <- OpexSaveFirstLoad;
