// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* AVIONS-EN-PANNE (reglage air_hangar_orders, defaut 0). Charge par OpexLoadAirHangarOrders
 * (settings.nut), apres air_mail_planes.nut dont il enveloppe le pas quotidien.
 *
 * Regles du jeu (OpenTTD 15.3, vehicle.cpp et aircraft_cmd.cpp, pannes reduites) :
 * - chaque jour ou l'avion roule ou vole, un compteur gagne 1, et 25 de plus une fois sur 25 ; la
 *   panne arrive quand il atteint un seuil qui depend de la fiabilite ;
 * - en panne, l'avion vole a 320 km/h jusqu'a l'atterrissage : un reacteur met trois fois plus de
 *   temps a finir son trajet ;
 * - un passage au hangar remet le compteur a zero et la fiabilite a celle du modele ;
 * - sans ordre de hangar dans la liste, le jeu ne revise qu'au premier atterrissage apres 100 jours.
 *   Une etape de 60 jours attend donc 120 jours, une etape de 90 jours en attend 180.
 *
 * Constat (docs/journaux/avions_en_panne_20261222.md) : 15 % de nos avions volent en panne sur une
 * carte de 512x512 et 22 % sur 1024x1024, contre 1 a 9 % pour AAAHogEx, qui met un ordre de hangar
 * dans la liste de chaque avion. L'envoi par l'IA (air_service_cliff, retire) echouait : un ordre
 * donne en vol peut viser l'aeroport quitte. Une liste d'ordres n'a pas ce defaut.
 *
 * Quoi : pour chaque ligne, la cadence qui perd le moins de jours par etape, pannes et detour au
 * sol compris : celle du jeu, un hangar par aller-retour, ou un hangar a chaque bout. Sur une etape
 * courte, le detour coute plus que les pannes evitees : la cadence du jeu reste.
 *
 * Comment : les ordres de hangar sont ajoutes en FIN de liste. L'ordre 0 reste l'aeroport A et
 * l'ordre 1 l'aeroport B, comme partout dans l'IA. [A, B, hangar de B] passe au hangar de B en
 * quittant le terminal ; [A, B, hangar de A] passe au hangar de A avant le terminal.
 *
 * Etat : transitoire. Les ordres sont dans la sauvegarde du jeu ; la cadence est rechoisie apres un
 * chargement, puis chaque annee et a chaque changement de modele. */

// CheckVehicleBreakdown : un bonus de 25 une fois sur 25, 24 autres issues.
const AHO_BONUS = 25;
const AHO_OUTCOMES = 25.0;
const AHO_ORDINARY = 24.0;
// Six bits de poids fort de la fiabilite 16 bits pour les 64 seuils du jeu.
const AHO_LEVEL_SHIFT = 10;
const AHO_LAST_LEVEL = 63;
const AHO_RELIABILITY_SCALE = 65536;
// Approximation des pannes successives, a calibrer par ecart aux tirages journaliers.
const AHO_MIN_BRANCH_PROBABILITY = 0.01;
// _breakdown_chance (vehicle.cpp) : seuil du compteur, a l'indice de OpexAhoLevel.
AHO_BREAKDOWN_CHANCE <- [3, 3, 3, 3, 3, 3, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7,
    8, 8, 9, 9, 10, 10, 11, 11, 12, 13, 13, 13, 13, 14, 15, 16,
    17, 19, 21, 25, 28, 31, 34, 37, 40, 44, 48, 52, 56, 60, 64, 68,
    72, 80, 90, 100, 110, 120, 130, 140, 150, 170, 190, 210, 230, 250, 250, 250];
const AHO_BROKEN_SPEED = 320.0; // SPEED_LIMIT_BROKEN (aircraft_cmd.cpp), avant le diviseur plane_speed.
const AHO_SERVICE_DAYS = 100.0; // DEF_SERVINT_AIRCRAFT (vehicle_type.h), reglage des compagnies d'IA.
const AHO_DECAY = 80; // decay_speed 20 (table/engines.h) << 2 (engine.cpp) : perte par jour, sur 65536.
const AHO_REDUCED = 0x6666; // CheckVehicleBreakdown (vehicle.cpp), pannes reduites.
/* Jours qu'ajoute un passage au hangar, moyenne des terminaux : [avant le terminal, apres]. Trajets
 * au sol rejoues hors jeu avec les tables d'airport_movement.h et les regles d'AircraftController,
 * sans autre avion. AHO_HANGAR_OTHER, pour un aeroport inconnu : le plus long des deux colonnes. */
AHO_HANGAR_DAYS <- {
  [AIAirport.AT_SMALL] = [3.4, 2.2],
  [AIAirport.AT_COMMUTER] = [4.2, 1.9],
  [AIAirport.AT_LARGE] = [3.3, 3.4],
  [AIAirport.AT_METROPOLITAN] = [3.7, 3.3],
  [AIAirport.AT_INTERNATIONAL] = [1.8, 3.2],
  [AIAirport.AT_INTERCON] = [2.0, 3.6],
};
AHO_HANGAR_OTHER <- [4.2, 3.6];

/* month : dernier mois commence ; next : prochaine ligne a voir ce mois-ci ; plans : numero de ligne
 * -> cadence choisie, avec l'annee et le modele ; tables : probabilites de panne par seuil. */
OPEX_AHO <- { month = -1, next = 0, plans = {}, tables = {} };

/* ------------------------------------------------------------------ la loi de panne */

/* Prolonge jusqu'au jour n les tables d'un seuil : p[n], probabilite d'une panne en n jours roules
 * depuis le hangar ; sum[n], somme des p ; none, probabilite qu'aucun jour n'ait encore ajoute 25.
 * Compteur = n + 25 K, ou K suit une loi binomiale (n, 1/25). */
function OpexAhoTable(threshold, n)
{
  local tables = OPEX_AHO.tables;
  if (!(threshold in tables)) tables.rawset(threshold, { p = [0.0], sum = [0.0], none = 1.0 });
  local t = tables[threshold];
  for (local day = t.p.len(); day <= n; day++) {
    t.none *= AHO_ORDINARY / AHO_OUTCOMES;
    local p = 1.0;
    if (day < threshold) {
      local most = (threshold - day - 1) / AHO_BONUS;
      if (most > day) most = day;
      local term = t.none;
      local safe = term;
      for (local k = 1; k <= most; k++) {
        term = term * (day - k + 1) / (AHO_ORDINARY * k);
        safe += term;
      }
      p = safe < 1.0 ? 1.0 - safe : 0.0;
    }
    t.p.append(p);
    t.sum.append(t.sum[day - 1] + p);
  }
  return t;
}

/* Indice du seuil pour une fiabilite sur 65536 (pannes reduites : 0x6666 de mieux). */
function OpexAhoLevel(reliability)
{
  local value = (reliability > 0 ? reliability : 0) + AHO_REDUCED;
  return value > 0xFFFF ? AHO_LAST_LEVEL : value >> AHO_LEVEL_SHIFT;
}

/* Probabilite d'etre deja en panne apres `day` jours roules, avec la fiabilite de ce jour. */
function OpexAhoBroken(reliability, day)
{
  return OpexAhoTable(AHO_BREAKDOWN_CHANCE[OpexAhoLevel(reliability)], day).p[day];
}

/* Jours de vol a pleine vitesse perdus en panne pendant `legs` etapes apres un passage au hangar.
 * Une etape dure `leg` jours, dont `flight` en vol et `roll` au sol en roulant. Le compteur ne fait
 * que monter et le seuil que baisser : l'avion est tombe en panne avant le soir du jour n si le
 * compteur de ce jour atteint le seuil de ce jour. Une panne au sol ralentit tout le vol suivant ;
 * une panne en vol, le reste du trajet. Elle remet le compteur a zero : les etapes suivantes se
 * comptent alors depuis l'atterrissage (`counted`, jours deja roules au premier depart). */
function OpexAhoLost(flight, roll, leg, legs, reliability, counted = 0.0)
{
  local lost = 0.0, broken = 0.0, days = flight.tointeger();
  for (local j = 0; j < legs; j++) {
    local rolled = (counted + j * (flight + roll)).tointeger();
    local worn = reliability - (AHO_DECAY * j * leg).tointeger();
    local start = OpexAhoBroken(worn, rolled);
    if (start < broken) start = broken;
    lost += (start - broken) * flight;
    local during = 0.0;
    for (local day = 1; day < days;) {
      // Une table par tranche de jours ou le seuil ne change pas.
      local now = worn - AHO_DECAY * day, level = OpexAhoLevel(now);
      local last = now > 0 ? day + (now + AHO_REDUCED - (level << AHO_LEVEL_SHIFT)) / AHO_DECAY : days;
      if (last >= days) last = days - 1;
      local sum = OpexAhoTable(AHO_BREAKDOWN_CHANCE[level], rolled + last).sum;
      during += sum[rolled + last] - sum[rolled + day - 1];
      day = last + 1;
    }
    during -= start * (days - 1);
    if (during > 0.0) lost += during;
    local end = OpexAhoBroken(worn - AHO_DECAY * days, rolled + days);
    if (end < start) end = start;
    // Au-dela d'une chance sur cent, suivre aussi l'avion qui vient de tomber en panne.
    if (j + 1 < legs && end - broken > AHO_MIN_BRANCH_PROBABILITY)
      lost += (end - broken) * OpexAhoLost(flight, roll, leg, legs - j - 1,
          worn - (AHO_DECAY * leg).tointeger(), roll);
    broken = end;
  }
  return lost;
}

function OpexAhoHangarDays(airport, after)
{
  local type = AIAirport.GetAirportType(airport);
  return ((type in AHO_HANGAR_DAYS) ? AHO_HANGAR_DAYS[type] : AHO_HANGAR_OTHER)[after];
}

/* Cadence d'une ligne, en masque : 1 = hangar de B, 2 = hangar de A, 0 = cadence du jeu. Compare
 * les jours perdus par etape, pannes et detours. Pour la cadence du jeu, l'echeance de 100 jours
 * tombe a un moment quelconque d'une etape : elle est depassee d'une demi-etape en moyenne. */
function OpexAhoChoose(line, engine)
{
  if (!AIEngine.IsValidEngine(engine) || !AIAirport.IsAirportTile(line.stationA)
      || !AIAirport.IsAirportTile(line.stationB)) return 0;
  local slow = AIEngine.GetMaxSpeed(engine).tofloat() * OpexPlaneSpeedDivisor() / AHO_BROKEN_SPEED - 1.0;
  if (slow <= 0.0) return 0;
  local distance = ("distance" in line) ? line.distance : 0;
  if (distance <= 0) distance = OpexFlightDistance(line.stationA, line.stationB);
  local trip = OpexAirPhysicalOneWayDays(distance, engine, AIAirport.GetAirportType(line.stationA),
      AIAirport.GetAirportType(line.stationB));
  if (trip == null) return 0;
  local flight = trip.flightDays, roll = trip.maneuverDays;
  // Attente et chargement mesures aux deux aeroports, repartis sur les deux etapes.
  local leg = trip.oneWayDays + (OpexAirHubDelayDays(AIStation.GetStationID(line.stationA))
      + OpexAirHubDelayDays(AIStation.GetStationID(line.stationB))) / 2.0;
  local reliability = AIEngine.GetReliability(engine) * AHO_RELIABILITY_SCALE / 100;
  local atB = OpexAhoHangarDays(line.stationB, 1), atA = OpexAhoHangarDays(line.stationA, 0);

  local steps = AHO_SERVICE_DAYS / leg + 0.5;
  local legs = steps > 1.0 ? steps.tointeger() : 1;
  local more = steps > legs ? steps - legs : 0.0;
  local game = (atA + OpexAhoHangarDays(line.stationB, 0)) / 2.0
      + slow * ((1.0 - more) * OpexAhoLost(flight, roll, leg, legs, reliability)
          + (more > 0.0 ? more * OpexAhoLost(flight, roll, leg, legs + 1, reliability) : 0.0));
  game = game / (legs + more);
  local one = ((atB <= atA ? atB : atA) + slow * OpexAhoLost(flight, roll, leg, 2, reliability)) / 2.0;
  local both = (atA + atB) / 2.0 + slow * OpexAhoLost(flight, roll, leg, 1, reliability);
  local plan = 0;
  if (one < game && one <= both) plan = atB <= atA ? 1 : 2;
  else if (both < game) plan = 3;
  if (DECISION_LOG) OpexDecide("AIR_HANGAR", "line=" + line.lineId + " engine=" + engine
      + " dist=" + distance + " flight=" + flight + " leg=" + leg + " rel=" + AIEngine.GetReliability(engine)
      + " game=" + game + " one=" + one + " both=" + both + " plan=" + plan);
  return plan;
}

function OpexAhoPlan(line, engine)
{
  local year = AIDate.GetYear(AIDate.GetCurrentDate()), plans = OPEX_AHO.plans;
  if ((line.lineId in plans) && plans[line.lineId].year == year
      && plans[line.lineId].engine == engine) return plans[line.lineId].plan;
  local plan = OpexAhoChoose(line, engine);
  plans.rawset(line.lineId, { year = year, engine = engine, plan = plan });
  return plan;
}

/* ------------------------------------------------------------------ les listes d'ordres */

/* Un passage au hangar sans arret : ni une vente (arret au hangar), ni une gare. */
function OpexAhoVisit(v, position)
{
  return AIOrder.IsGotoDepotOrder(v, position) && AIOrder.GetOrderFlags(v, position) == AIOrder.OF_NONE;
}

// Le parent reste une ligne a deux gares si tout le suffixe est de l'entretien.
function OpexAhoRoute(v)
{
  local count = AIOrder.GetOrderCount(v);
  if (count < 3 || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) return false;
  for (local i = 2; i < count; i++) if (!OpexAhoVisit(v, i)) return false;
  return true;
}

// Ne pas compter un trajet supplementaire vers le hangar.
function OpexAhoStationLeg(v)
{
  if (!OpexAhoRoute(v) || !AIOrder.IsCurrentOrderPartOfOrderList(v)) return false;
  local at = AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT);
  return at == 0 || at == 1;
}

/* Met la fin de la liste de l'avion en accord avec la cadence. Les avions d'une ligne partagent le
 * plus souvent leur liste : le premier la change pour tous. Une liste qui porte autre chose que
 * A, B et des passages au hangar (avion en vente) n'est jamais touchee. */
function OpexAhoApply(line, v, plan)
{
  local count = AIOrder.GetOrderCount(v);
  local want = [];
  if (plan & 1) want.append(line.stationB);
  if (plan & 2) want.append(line.stationA);
  local same = count == 2 + want.len();
  for (local i = 2; i < count; i++) {
    if (!OpexAhoVisit(v, i)) return;
    if (same && AIStation.GetStationID(AIOrder.GetOrderDestination(v, i))
        != AIStation.GetStationID(want[i - 2])) same = false;
  }
  if (same || OpexAirPickupOrderStation(v, 0) != AIStation.GetStationID(line.stationA)
      || OpexAirPickupOrderStation(v, 1) != AIStation.GetStationID(line.stationB)) return;
  for (local i = count - 1; i >= 2; i--) if (!AIOrder.RemoveOrder(v, i)) return;
  for (local i = 0; i < want.len(); i++) {
    if (!AIOrder.AppendOrder(v, AIAirport.GetHangarOfAirport(want[i]), AIOrder.OF_NONE)) return;
  }
}

/* Une vente ecrit la fin de liste de l'avion (dechargement, puis arret au hangar) et la relit par
 * position : lui rendre d'abord une liste a lui, limitee a A et B. */
function OpexAhoStrip(v)
{
  if (!AIVehicle.IsValidVehicle(v) || AIOrder.GetOrderCount(v) < 3 || !OpexAhoVisit(v, 2)) return;
  local shared = AIVehicleList_SharedOrders(v);
  local peer = shared.Begin();
  if (peer == v) peer = shared.Next();
  if (!shared.IsEnd() && !AIOrder.CopyOrders(v, peer)) return;
  for (local i = AIOrder.GetOrderCount(v) - 1; i >= 2; i--) {
    if (!OpexAhoVisit(v, i) || !AIOrder.RemoveOrder(v, i)) return;
  }
}

/* Releves de trajets (OpexAirThroughputStep) : un passage au hangar appartient a l'etape vers
 * son aeroport, 0 pour A et 1 pour B. */
function OpexAhoLeg(v, position)
{
  if (position < 2 || !OpexAhoVisit(v, position)) return position;
  local station = AIStation.GetStationID(AIOrder.GetOrderDestination(v, position));
  for (local i = 0; i < 2; i++) if (OpexAirPickupOrderStation(v, i) == station) return i;
  return position;
}

/* ------------------------------------------------------------------ le passage mensuel */

function OpexAhoReview(line)
{
  local busy = ("airMailAction" in line) && line.airMailAction.kind != "" ? line.airMailAction.vehicle : -1;
  local mail = ("mailPlanes" in line) && line.mailPlanes != null ? line.mailPlanes : [];
  local plan = -1;
  for (local i = 0; i < line.vehicles.len() + mail.len(); i++) {
    local v = i < line.vehicles.len() ? line.vehicles[i] : mail[i - line.vehicles.len()];
    if (v == busy || !AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
    if (plan < 0) plan = OpexAhoPlan(line, AIVehicle.GetEngineType(v));
    OpexAhoApply(line, v, plan);
  }
}

/* Une ligne aerienne par tour de boucle, chacune une fois par mois. Une ligne au premier service
 * (airPickup) garde sa liste : son chargement complet y est ecrit par position. */
function OpexAhoStep(owner)
{
  local st = OPEX_AHO, lines = owner._lines;
  if (lines == null) return;
  if (st.month < 0 || st.next >= lines.len()) {
    local now = AIDate.GetCurrentDate();
    local month = AIDate.GetYear(now) * AIR_MAIL_MONTHS_PER_YEAR + AIDate.GetMonth(now);
    if (month == st.month) return;
    st.month = month;
    st.next = 0;
  }
  while (st.next < lines.len()) {
    local line = lines[st.next++];
    if (line == null || !("mode" in line) || line.mode != "air" || !("lineId" in line)
        || !("vehicles" in line) || line.vehicles == null || ("airPickup" in line)
        || (("scrapping" in line) && line.scrapping)) continue;
    OpexAhoReview(line);
    return;
  }
}

function OpexAirMailStepServiced(owner)
{
  OpexAirMailStepBeforeServiced(owner);
  OpexAhoStep(owner);
}

function OpexAirUnloadBeforeHangarServiced(line, v)
{
  OpexAhoStrip(v);
  OpexAirUnloadBeforeHangarPreServiced(line, v);
}

/* La loi n'est ecrite que pour les pannes reduites : a zero il n'y a rien a eviter, et en pannes
 * normales le hangar ne remet pas le compteur a zero. */
if (AIGameSettings.IsValid("difficulty.vehicle_breakdowns")
    && AIGameSettings.GetValue("difficulty.vehicle_breakdowns") == 1) {
  ::OpexAirMailStepBeforeServiced <- OpexAirMailStep;
  ::OpexAirMailStep = OpexAirMailStepServiced;
  ::OpexAirUnloadBeforeHangarPreServiced <- OpexAirUnloadBeforeHangar;
  ::OpexAirUnloadBeforeHangar = OpexAirUnloadBeforeHangarServiced;
}
