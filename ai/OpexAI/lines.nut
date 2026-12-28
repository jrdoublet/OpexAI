// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* C65 : deplace depuis main.nut (passe 1, deplacement pur, aucun corps retouche). */
/* C41.4/C41.5 : l'attribution ne consulte que l'identite deja persistee par la ligne.
 * Elle ne reconstruit pas un voisinage de gares et ne modifie jamais la table retournee. */
function OpexFindPersistedLineForVeh(lines, vehicle)
{
  return OpexFindLineForVehicle(lines, vehicle);
}

/* rail_lost_guard bit 1 : un train signale perdu (AIEventVehicleLost) bloque tout achat de
 * train sur sa ligne. L'API NoAI 15 n'expose pas l'etat perdu d'un vehicule (seul l'evenement
 * le signale, docs/noai_api_15.3.tsv) : le temoin de fin est la destination de l'ordre
 * courant relevee a l'evenement. Tant que le train n'a pas atteint cette destination, elle
 * reste celle de l'ordre courant ; si l'ordre courant vise ailleurs, le train n'est plus perdu.
 * La position seule ne suffit pas : OpexAI insere ou saute vers des ordres de depot sans que
 * le train ait roule (task_rail wagons, task_v257), ce qui decale
 * la position. Un ordre de depot courant n'est donc jamais un temoin de levee ; la position
 * relevee ne sert qu'au journal. L'age releve distingue un identifiant de vehicule reutilise
 * apres une vente (un vehicule ne rajeunit pas). Cles en chaine comme les autres tables
 * sauvegardees ; la table voyage avec la ligne dans la sauvegarde.
 * Le moteur ne renvoie l'evenement qu'apres un chemin retrouve puis reperdu (drapeau
 * VF_PATHFINDER_LOST pose une fois, leve au chemin retrouve). Un nouveau releve vers la meme
 * destination, meme vehicule, garde l'entree du premier ; vers une autre destination, c'est un
 * nouvel episode et le releve remplace l'ancien (sinon la levee serait lue a tort). */
function OpexRailLostNote(line, vehicle)
{
  if (!("lostTrains" in line) || line.lostTrains == null) line.rawset("lostTrains", {});
  local order = AIOrder.ResolveOrderPosition(vehicle, AIOrder.ORDER_CURRENT);
  local dest = AIOrder.GetOrderDestination(vehicle, AIOrder.ORDER_CURRENT);
  local age = AIVehicle.GetAge(vehicle);
  local key = "" + vehicle;
  local action = "note";
  if ((key in line.lostTrains) && line.lostTrains[key][2] == dest && age >= line.lostTrains[key][1]) action = "renote";
  else line.lostTrains.rawset(key, [order, age, dest]);
  ::RAIL_LOST_SCAN = true;
  if (DECISION_LOG) OpexDecide("RAIL_LOST_GUARD", "line=" + (("lineId" in line) ? line.lineId : -1)
      + " action=" + action + " vehicle=" + vehicle + " order=" + order + " dest=" + dest
      + " lost=" + line.lostTrains.len());
}

/* Purge des entrees levees ; rend le nombre de trains encore perdus. */
function OpexRailLostPurge(line, site)
{
  if (line == null || !("lostTrains" in line) || line.lostTrains == null) return 0;
  local lost = line.lostTrains;
  if (lost.len() == 0) return 0;
  local lineId = ("lineId" in line) ? line.lineId : -1;
  local cleared = [];
  foreach (key, seen in lost) {
    local vehicle = key.tointeger();
    local why = null;
    if (!AIVehicle.IsValidVehicle(vehicle) || AIVehicle.GetAge(vehicle) < seen[1]) why = "gone";
    else if (!AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT)
        && AIOrder.GetOrderDestination(vehicle, AIOrder.ORDER_CURRENT) != seen[2]) why = "order";
    if (why != null) cleared.append([key, why]);
  }
  foreach (entry in cleared) {
    delete lost[entry[0]];
    if (DECISION_LOG) OpexDecide("RAIL_LOST_GUARD", "line=" + lineId + " action=clear vehicle=" + entry[0]
        + " reason=" + entry[1] + " site=" + site + " lost=" + lost.len());
  }
  return lost.len();
}

function OpexRailLineLostBlocked(line, site)
{
  if (OpexRailLostPurge(line, site) == 0) return false;
  local lost = line.lostTrains;
  local lineId = ("lineId" in line) ? line.lineId : -1;
  if (DECISION_LOG) OpexDecide("RAIL_LOST_GUARD", "line=" + lineId + " action=veto site=" + site
      + " lost=" + lost.len());
  return true;
}
/* Code d'arret compact pour OR. Le panneau contient deja beaucoup de mesures ; un seul caractere
 * garde le nom sous le plafond silencieux de 31 caracteres. */
function OpexAttemptReasonCode(reason)
{
  if (reason == "OK") return "K";
  if (reason == "ABND") return "A";
  if (reason == "DEAD") return "D";
  if (reason == "NOPA") return "P";
  if (reason == "NOPLAN") return "L";
  if (reason == "SITEA") return "B";
  if (reason == "SITEB") return "C";
  if (reason == "SITEAB") return "G";
  if (reason == "ECON") return "F";
  if (reason == "SHORT") return "H";
  if (reason == "NOMATCH") return "M";
  if (reason == "STNFAIL") return "S";
  if (reason == "TRKFAIL") return "T";
  if (reason == "DEPFAIL") return "E";
  if (reason == "SIGFAIL") return "U";
  if (reason == "ORDFAIL") return "R";
  if (reason == "NOTRAIN") return "V";
  if (reason == "REPLAN_GEOM") return "J";
  if (reason == "DEFER") return "W";
  /* Raisons sans lettre jusqu'au 02/12 (porte integ9 : 1 000 tentatives V233L en X).
   * Mesure seule : un caractere chacune, le panneau OR garde sa longueur. Z reste hors
   * code (lettre du chemin de budget, et code invalide des lecteurs de sweeps/). */
  if (reason == "SITE_PENDING") return "I";
  if (reason == "SITE_LIMIT") return "Q";
  if (reason == "NOPLAN2") return "N";
  if (reason == "STALE") return "O";
  if (reason == "DOUBLEFAIL") return "Y";
  if (reason == "DISTANCE") return "d";
  if (reason == "P1FLEET") return "f";
  if (reason == "P1VALUE") return "v";
  if (reason == "NOSLOT") return "s";
  if (reason == "PRIMARY_BROKEN") return "b";
  if (reason == "STARTFAIL") return "t";
  return "X";
}
/* P4 : la memoire d'abandon ne doit retenir que les impossibilites durables.
 * Un constructeur peut constater une caisse insuffisante APRES le garde du
 * portefeuille (prix reel, re-emprunt refuse ou cout devenu plus eleve que le
 * devis). Ce refus est transitoire : le memoriser retire injustement la paire
 * du vivier, dans le batch comme sur le chemin unitaire. */
function OpexBuildFailureIsAbandonable(result)
{
  if (result == null) return false;
  /* Attente de liquidation R19 : ni impossibilite geometrique ni nouvel echec. */
  if (("reason" in result) && result.reason == "RECOVERY") return false;

  if (("reason" in result) && result.reason == "CASH") return false;
  /* Plafond de vehicules : transitoire, des slots peuvent se liberer. */
  if (("reason" in result) && result.reason == "NOSLOT") return false;
  if (("error" in result) && result.error == AIError.ERR_NOT_ENOUGH_CASH) return false;
  return true;
}
/* Le station_id est l'identite de bassin, pas la tuile de quai : deux lignes raccordees ont des
 * sorties differentes mais le meme ID. Un ancien etat sauvegarde sans la liste vehicles retombe
 * prudemment sur la requete par gare ; les nouvelles lignes rail n'utilisent jamais ce repli
 * ambigu.
 *
 * [!] EXCEPTION ROUTE (2026-08-29), et c'est une correction, pas une commodite. Mesure, campagne
 * 20 ans graine 42 : trois lignes routieres sur quatre finissaient a vehCount = 0 alors que leur
 * gare gardait une note de 48 a 60 -- et l'une d'elles est repassee de 0 a 1 vehicule d'une annee
 * sur l'autre, ce qu'aucune disparition ne peut expliquer. La liste figee a la construction est
 * donc FAUSSE des qu'un vehicule est remplace : le renouvellement automatique detruit l'ancien
 * identifiant et en cree un neuf, et OpenTTD RECYCLE les identifiants liberes -- une liste figee
 * finit par ne plus rien designer, ou pire par designer le vehicule d'une autre ligne.
 *
 * La raison qui imposait la liste figee cote rail ne s'applique pas ici : un arret routier est
 * toujours pose en STATION_NEW et n'est jamais joint a un autre, donc AIVehicleList_Station rend
 * exactement les vehicules de CETTE ligne. C'est la seule source de verite qui survit au
 * renouvellement. */
/* Un vehicule dessert-il cette gare dans ses ordres ? Sert a distinguer NOS vehicules de ceux
 * d'une ligne voisine quand un StationID est partage. */
function OpexVehicleServesStation(vehicle, stationId)
{
  if (!AIStation.IsValidStation(stationId)) return false;
  local count = AIOrder.GetOrderCount(vehicle);
  for (local i = 0; i < count; i++) {
    if (!AIOrder.IsValidVehicleOrder(vehicle, i)) continue;
    local dest = AIOrder.GetOrderDestination(vehicle, i);
    if (AIStation.GetStationID(dest) == stationId) return true;
  }
  return false;
}
function OpexLineVehicleIds(line, stationId)
{
  if (("mode" in line) && line.mode == "road") {
    /* Le commentaire de _scrapDeadLines jure que la liste vient des vehicules POSES PAR CETTE
     * LIGNE, " PAS une interrogation par gare qui prendrait les convois du voisin sur un
     * StationID partage ". C'etait faux ici, et exactement pour la route : AIVehicleList_Station
     * rend TOUS les vehicules qui desservent la gare, donc ferrailler une ligne morte envoyait au
     * depot et vendait les camions de toutes les lignes co-localisees (docs/taches.md S0 nonies).
     *
     * Les lignes routieres ne portent pas de liste `vehicles` par conception. On filtre donc par
     * les ORDRES : un camion de cette ligne dessert forcement son AUTRE extremite. Un voisin qui
     * ne partage que stationA est ainsi ecarte. Si stationB est inconnue ou invalide, on retombe
     * sur l'ancien comportement plutot que de rendre une liste vide -- ne jamais transformer un
     * defaut de precision en perte de ferraillage. */
    local roadIds = [];
    local other = ("stationB" in line) ? AIStation.GetStationID(line.stationB) : AIStation.STATION_INVALID;
    local filter = AIStation.IsValidStation(other) && other != stationId;
    local roadVehicles = AIVehicleList_Station(stationId);
    for (local v = roadVehicles.Begin(); !roadVehicles.IsEnd(); v = roadVehicles.Next()) {
      if (filter && !OpexVehicleServesStation(v, other)) continue;
      if (("cargo" in line) && line.cargo >= 0 && AIVehicle.GetCapacity(v, line.cargo) <= 0) continue;
      roadIds.append(v);
    }
    return roadIds;
  }
  if ("vehicles" in line) return line.vehicles;
  if (("v233SharedStationId" in line) && ("mode" in line) && line.mode == "rail") {
    local ownIds = [];
    local other = OpexLineStationId(line, "B");
    local atStation = AIVehicleList_Station(stationId);
    for (local v = atStation.Begin(); !atStation.IsEnd(); v = atStation.Next()) {
      if (other < 0 || other == stationId || !OpexVehicleServesStation(v, other)) continue;
      if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_RAIL || AIVehicle.GetCapacity(v, line.cargo) <= 0) continue;
      ownIds.append(v);
    }
    return ownIds;
  }
  local ids = [];
  local vehicles = AIVehicleList_Station(stationId);
  for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) ids.append(v);
  return ids;
}
/* Retrouve la ligne proprietaire d'un vehicule quel que soit son mode (rail, route, air, eau),
 * y compris pour la route dont les vehicules ne sont pas tous stockes dans line.vehicles. */
function OpexFindLineForVehicle(lines, vehicle, tile = null)
{
  if (lines == null) return null;
  // 1. Inventaire direct : tableau vehicles, scalaire vehicle, ou scrapVehicles
  foreach (line in lines) {
    if (line == null) continue;
    if (("vehicles" in line) && line.vehicles != null) {
      foreach (known in line.vehicles) {
        if (known == vehicle) return line;
      }
    }
    if (("vehicle" in line) && line.vehicle == vehicle) return line;
    if (("scrapVehicles" in line) && line.scrapVehicles != null) {
      foreach (known in line.scrapVehicles) {
        if (known == vehicle) return line;
      }
    }
  }
  // 2. Si le vehicule est valide, distinction par ordres et stations
  if (AIVehicle.IsValidVehicle(vehicle)) {
    local vType = AIVehicle.GetVehicleType(vehicle);
    local targetMode = (vType == AIVehicle.VT_ROAD) ? "road"
                     : ((vType == AIVehicle.VT_RAIL) ? "rail"
                     : ((vType == AIVehicle.VT_AIR) ? "air" : "water"));
    foreach (line in lines) {
      if (line == null) continue;
      if (("mode" in line) && line.mode != targetMode) continue;
      local stA = ("stationA" in line) ? AIStation.GetStationID(line.stationA) : AIStation.STATION_INVALID;
      local stB = ("stationB" in line) ? AIStation.GetStationID(line.stationB) : AIStation.STATION_INVALID;
      if (OpexVehicleServesStation(vehicle, stA) && OpexVehicleServesStation(vehicle, stB)) {
        return line;
      }
    }
    // Repli : au moins une station desservie
    foreach (line in lines) {
      if (line == null) continue;
      if (("mode" in line) && line.mode != targetMode) continue;
      local stA = ("stationA" in line) ? AIStation.GetStationID(line.stationA) : AIStation.STATION_INVALID;
      local stB = ("stationB" in line) ? AIStation.GetStationID(line.stationB) : AIStation.STATION_INVALID;
      if (OpexVehicleServesStation(vehicle, stA) || OpexVehicleServesStation(vehicle, stB)) {
        return line;
      }
    }
  }
  // 3. Repli spatial si une tuile d'evenement est fournie
  if (tile != null && AIMap.IsValidTile(tile)) {
    local bestLine = null;
    local bestDist = 999999;
    foreach (line in lines) {
      if (line == null) continue;
      local stA = ("stationA" in line) ? AIStation.GetStationID(line.stationA) : AIStation.STATION_INVALID;
      if (AIStation.IsValidStation(stA)) {
        local distA = AIMap.DistanceManhattan(tile, AIStation.GetLocation(stA));
        if (distA < bestDist && distA <= 20) {
          bestDist = distA;
          bestLine = line;
        }
      }
      local stB = ("stationB" in line) ? AIStation.GetStationID(line.stationB) : AIStation.STATION_INVALID;
      if (AIStation.IsValidStation(stB)) {
        local distB = AIMap.DistanceManhattan(tile, AIStation.GetLocation(stB));
        if (distB < bestDist && distB <= 20) {
          bestDist = distB;
          bestLine = line;
        }
      }
    }
    if (bestLine != null) return bestLine;
  }
  return null;
}
/* Le type de vehicule se deduit du mode de la ligne, et d'un seul endroit : _reportLines et
 * _scrapDeadLines le demandaient chacun de leur cote, le second en le codant en dur a VT_RAIL --
 * ce qui aurait laisse une ligne routiere morte rouler pour toujours. */
function OpexMedianInt(values)
{
  local n = values.len();
  if (n == 0) return 0;
  for (local i = 1; i < n; i++) {
    local v = values[i];
    local j = i;
    while (j > 0 && values[j - 1] > v) {
      values[j] = values[j - 1];
      j--;
    }
    values[j] = v;
  }
  return values[n / 2];
}
function OpexLineVehicleType(line)
{
  if (!("mode" in line)) return AIVehicle.VT_RAIL;
  if (line.mode == "air") return AIVehicle.VT_AIR;
  if (line.mode == "water") return AIVehicle.VT_WATER;
  if (line.mode == "road") return AIVehicle.VT_ROAD;
  return AIVehicle.VT_RAIL;
}
function OpexLineStationId(line, end)
{
  local tile = end == "A" ? line.stationA : line.stationB;
  local stationId = AIStation.GetStationID(tile);
  return AIStation.IsValidStation(stationId) ? stationId : -1;
}
function OpexRememberClosest(distance, threshold, closest)
{
  return distance < threshold && (closest < 0 || distance < closest) ? distance : closest;
}
/* Les tuiles candidate.src/dst sont des positions, tandis que les identifiants de ville/industrie
 * restent stables si le plan de gare evolue. Les deux types actuels ont ces identifiants ; le
 * repli sur les tuiles garde la fonction sure pour un futur type de candidat. La cle fret reste
 * orientee (producteur -> accepteur), mais la cle pax normalise les deux villes pour survivre a un
 * changement de l'ordre de catalog.towns entre deux rafraichissements. */
function OpexAbandonedPairKey(candidate)
{

  if (("isSubsidy" in candidate) && candidate.isSubsidy) {
    return "subsidy|" + candidate.subsidyId;
  }
  local src = candidate.src;
  local dst = candidate.dst;
  if (candidate.kind == "pax") {
    /* catalog.nut garde AITown.GetLocation(t), donc GetClosestTown retrouve ici t a distance 0. */
    src = AITile.GetClosestTown(candidate.src);
    dst = AITile.GetClosestTown(candidate.dst);
    if (src > dst) {
      local swap = src;
      src = dst;
      dst = swap;
    }
  } else if (candidate.kind == "freight") {
    src = AIIndustry.GetIndustryID(candidate.src);
    dst = AIIndustry.GetIndustryID(candidate.dst);
    /* G9S1 : Pour du fret vers une ville, GetIndustryID retourne -1 (invalide).
     * La cle devenait freight|cargo|sourceId|-1, partagee par TOUTES les villes du
     * meme producteur/cargo : un seul echec bannissait la famille entiere pendant
     * au moins un an. On utilise dstTown (pose par les generateurs) prefixe "t"
     * pour distinguer ville/industrie sans collision d'identifiants. */
    /* EB-10 (adopte le 20/11/2026) : GetIndustryID rend INVALID_INDUSTRY (65535), pas -1 ;
     * toute extremite qui n'est pas une industrie valide prend la ville du generateur. */
    if (("dstTown" in candidate) && candidate.dstTown >= 0 && !AIIndustry.IsValidIndustry(dst)) dst = "t" + candidate.dstTown;
    if (("srcTown" in candidate) && candidate.srcTown >= 0 && !AIIndustry.IsValidIndustry(src)) src = "t" + candidate.srcTown;
  }
  return candidate.kind + "|" + candidate.cargo + "|" + src + "|" + dst;
}
/* V100 : cle d'echec de doublement de voie d'une ligne dans _abandonedPairs (sauvegardee,
 * purgee par _pruneAbandonedPairs au meme delai que les paires de lignes neuves). */
function OpexRailUpgradeRejectKey(lineId)
{
  return "rail_upgrade|" + lineId;
}
// Plafond historique de cinq annees de 365 jours, commun au journal et a la purge.
const ABANDON_MAX_DAYS = 1825;

/* C33.3 : Enregistre un echec de construction avec horodatage et compteur d'echecs cumules. */
function OpexAI::_markPairAbandoned(key)
{
  local now = AIDate.GetCurrentDate();
  local count = (key in this._abandonCounts) ? (this._abandonCounts[key] + 1) : 1;
  this._abandonCounts[key] <- count;
  this._abandonedPairs[key] <- { date = now, count = count };
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  /* v233l_reemit : un couple V233L abandonne quitte la table (meme cle). */
  OpexLongGoodsDropReemitKey(key, "abandoned");
  /* G4S1 : signaler qu'un abandon a eu lieu dans cette passe. _tryBuildProjects lit ce
   * drapeau pour declencher la reelection incrementale C36.1 apres un echec, sans
   * dependre de passDiscards qui est garde par DECISION_LOG (defaut 0). */
  this._hadAbandonsThisPass = true;
  if (DECISION_LOG) {
    local cooldown = ABANDON_COOLDOWN_DAYS * count;
    if (cooldown > ABANDON_MAX_DAYS) cooldown = ABANDON_MAX_DAYS;
    OpexDecide("ABANDON_PAIR", "key=" + key + " count=" + count + " cooldown=" + cooldown);
  }
  if (!ASYNC_ABANDON_SKIP_BUMP) this._bumpLayerRevision("lines", false);
}
/* C33.3 : Purge les paires dont le delai de reprise est ecoule.
 * Delai = ABANDON_COOLDOWN_DAYS * count (plafonne a 5 ans / 1825 jours). */
function OpexAI::_pruneAbandonedPairs(now)
{
  local toDelete = [];
  foreach (key, val in this._abandonedPairs) {
    if (typeof val != "table" || !("date" in val)) continue;
    local count = ("count" in val) ? val.count : 1;
    local cooldown = ABANDON_COOLDOWN_DAYS * count;
    if (cooldown > ABANDON_MAX_DAYS) cooldown = ABANDON_MAX_DAYS;
    if ((now - val.date) >= cooldown) {
      toDelete.append(key);
    }
  }
  foreach (k in toDelete) {
    delete this._abandonedPairs[k];
  }
  if (toDelete.len() > 0 && LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  if (toDelete.len() > 0 && DECISION_LOG) {
    OpexDecide("ABANDON_PRUNE", "count=" + toDelete.len() + " remaining=" + this._abandonedPairs.len());
  }
}
/* rail_fail_memory (defaut 1 depuis le 02/12) : memoire geometrique des echecs rail. Elle vit dans
 * _abandonedPairs sous des cles prefixees "railmem|", que les filtres amont ne consultent
 * jamais (ils cherchent la cle de couple exacte) : la sauvegarde courte et complete, le
 * rechargement et la purge (meme date, meme compteur, donc meme delai que le couple) sont
 * ceux de la memoire de couple existante. Fonctions libres : Squirrel ne capture pas les
 * locales, et _markPairAbandoned reste intact. */

/* Cle "meme trajet, tout cargo" : la cle de couple sans son champ cargo. La cle est
 * deduite d'OpexAbandonedPairKey (y compris sa redefinition ROAD1Y) pour ne pas dupliquer la
 * regle des extremites ; une cle qui n'a pas la forme kind|cargo| (subvention) n'a pas de
 * geometrie lisible et rend null. */
function OpexRailMemGeoKey(candidate, pairKey)
{
  local prefix = candidate.kind + "|" + candidate.cargo + "|";
  if (pairKey.find(prefix) != 0) return null;
  return "railmem|geo|" + candidate.kind + "|" + pairKey.slice(prefix.len());
}

/* Les sites rail ordinaires viennent d'OpexRailPlatformPlans. Les chemins qui ont leur
 * propre recherche de site (V233L par OD et par tranches, quai joint) ne disent
 * rien d'un site isole : la memoire de site les ignore. */
function OpexRailMemSiteApplies(candidate)
{
  if (OpexIsLongGoodsCandidate(candidate) || ("joinPlatform" in candidate)) return false;
  return true;
}

/* Cle d'une extremite pour SITEA (producing) ou SITEB. OpexStationPlans ne lit pas l'autre
 * extremite : l'echec d'un site ne depend que de cette extremite,
 * de son cargo et de la longueur de quai. Une industrie produit tous ses cargos sur les
 * memes tuiles : le site source d'une industrie ne depend pas du cargo ; toute autre
 * extremite (acceptation, ville) garde le cargo. */
function OpexRailMemSiteKey(candidate, producing)
{
  local tile = producing ? candidate.src : candidate.dst;
  local id = null;
  if (candidate.kind == "freight") {
    local ind = AIIndustry.GetIndustryID(tile);
    if (AIIndustry.IsValidIndustry(ind)) {
      id = "i" + ind;
    } else {
      local field = producing ? "srcTown" : "dstTown";
      id = ((field in candidate) && candidate[field] >= 0) ? ("t" + candidate[field]) : ("x" + tile);
    }
  } else {
    id = "t" + AITile.GetClosestTown(tile);
  }
  local cargoPart = (producing && id.slice(0, 1) == "i") ? "" : (candidate.cargo + "|");
  return "railmem|" + (producing ? "src" : "dst") + "|" + candidate.kind + "|" + cargoPart + id;
}

/* Signature compacte d'une liste de plans de quai par leurs tuiles lead (point de depart
 * de l'A*) : nombre, somme, min et max, independants de l'ordre. Une chaine de longueur
 * bornee (quatre entiers) tient sous la limite de 255 caracteres des chaines sauvegardees,
 * contrairement a la liste de MAX_STATION_PLANS tuiles. */
function OpexRailMemPlansSig(plans)
{
  if (plans == null) return "-";
  local n = 0;
  local sum = 0;
  local lo = -1;
  local hi = -1;
  foreach (p in plans) {
    if (!("lead" in p)) continue;
    n++;
    sum += p.lead;
    if (lo < 0 || p.lead < lo) lo = p.lead;
    if (p.lead > hi) hi = p.lead;
  }
  return n + ":" + sum + ":" + lo + ":" + hi;
}

function OpexRailMemSignature(plan)
{
  if (plan == null || !("plansA" in plan) || plan.plansA == null) return null;
  return OpexRailMemPlansSig(plan.plansA) + "|" + OpexRailMemPlansSig(("plansB" in plan) ? plan.plansB : null);
}

/* Appele par _recordRailAttempt apres le marquage historique du couple (rail_fail_memory).
 * Les entrees reprennent la date et le compteur du couple qui vient d'etre marque : meme
 * refroidissement, sans nouveau delai. La signature n'a pas de date : elle doit survivre a la
 * purge du couple pour etre comparee a son retour ; elle est remplacee a chaque echec et
 * effacee quand les plans ont change, donc bornee par le nombre de couples en echec. */
function OpexRailMemRecord(owner, candidate, reason, railPlan)
{
  local pk = OpexAbandonedPairKey(candidate);
  local now = AIDate.GetCurrentDate();
  local pair = (pk in owner._abandonedPairs) ? owner._abandonedPairs[pk] : null;
  local count = (pair != null && typeof pair == "table" && ("count" in pair)) ? pair.count : 1;
  /* ABND et NOPA : la recherche de voie a echoue entre ces plans de quai, quel que soit
   * le cargo transporte. */
  /* decision_log : une ligne RAIL_FAIL_MEMORY_RECORD par cle memorisee, champs des refus
   * RAIL_FAIL_MEMORY (cause, key, pair, src, dst) plus le motif d'echec. */
  local where = DECISION_LOG ? (" pair=" + pk + " src=" + candidate.src + " dst=" + candidate.dst
      + " reason=" + reason) : "";
  if (reason == "ABND" || reason == "NOPA") {
    local geo = OpexRailMemGeoKey(candidate, pk);
    if (geo != null) {
      owner._abandonedPairs[geo] <- { date = now, count = count };
      if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY_RECORD", "cause=cargo key=" + geo + where
          + " count=" + count);
    }
  }
  if (reason == "ABND" || reason == "NOPA" || reason == "NOPLAN2") {
    local sig = OpexRailMemSignature(railPlan);
    if (sig != null) {
      owner._abandonedPairs["railmem|sig|" + pk] <- { sig = sig, reason = reason };
      if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY_RECORD", "cause=" + (reason == "NOPLAN2" ? "noplan" : "same_plans")
          + " key=railmem|sig|" + pk + where + " sig=" + sig);
    }
  }
  if ((reason == "SITEA" || reason == "SITEB" || reason == "SITEAB") && OpexRailMemSiteApplies(candidate)) {
    /* OpexRailPlatformPlans descend du quai voulu jusqu'au plancher : un site de quai plus
     * long contient un site plus court, donc seul un plancher plus bas peut reussir. */
    local entry = { date = now, count = count, floor = OpexRailMinimumPlatformLength() };
    if (reason != "SITEB") {
      local srcKey = OpexRailMemSiteKey(candidate, true);
      owner._abandonedPairs[srcKey] <- entry;
      if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY_RECORD", "cause=source key=" + srcKey + where
          + " count=" + count + " floor=" + entry.floor);
    }
    if (reason != "SITEA") {
      local dstKey = OpexRailMemSiteKey(candidate, false);
      owner._abandonedPairs[dstKey] <- clone entry;
      if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY_RECORD", "cause=dest key=" + dstKey + where
          + " count=" + count + " floor=" + entry.floor);
    }
  }
}

/* rail_fail_memory bit 2 (defaut 0) : un DOUBLEFAIL V233L (seconde voie, quai, depot ou boucle
 * en echec apres une pose payee puis demolie) n'est pas dans la liste de marquage de
 * _recordRailAttempt : le couple reste en tete du portefeuille et la meme ligne est reposee
 * puis demolie a chaque passe. Mesure des smokes tguard6s3 et deckguard12b du 02/12/2026 :
 * sur 10 couples V233L en echec paye, 1 seule reprise reussie, avec des plans de quai changes ;
 * le couple 10986->13346 a echoue 12 fois sur 12 avec des plans identiques. Regle reprise des
 * ABND/NOPA : refroidissement du couple identique aux autres echecs payes (_markPairAbandoned,
 * ABANDON_COOLDOWN_DAYS * count), puis aucune reprise sur les memes plans de quai (signature
 * "railmem|sig|", verifiee par _startRailSearch). Le champ "at" (date du marquage) n'est pas
 * "date" : la purge du couple ne l'efface pas ; il sert seulement au journal double_cooldown. */
function OpexRailMemRecordDouble(owner, candidate, result, railPlan)
{
  if (result.reason != "DOUBLEFAIL" || !OpexIsLongGoodsCandidate(candidate)) return;
  local paid = ("actualCost" in result) ? result.actualCost : 0;
  if (paid <= 0) return;
  local pk = OpexAbandonedPairKey(candidate);
  owner._markPairAbandoned(pk);
  local pair = owner._abandonedPairs[pk];
  local sig = OpexRailMemSignature(railPlan);
  if (sig != null) owner._abandonedPairs["railmem|sig|" + pk] <- { sig = sig, reason = "DOUBLEFAIL", at = pair.date };
  if (DECISION_LOG) OpexDecide("RAIL_FAIL_MEMORY_RECORD", "cause=double key=railmem|sig|" + pk
      + " pair=" + pk + " src=" + candidate.src + " dst=" + candidate.dst + " reason=DOUBLEFAIL"
      + " double=" + (("doubleReason" in result) ? result.doubleReason : "NONE")
      + " step=" + (("doubleStep" in result) ? result.doubleStep : "-")
      + " paid=" + paid + " count=" + pair.count + " sig=" + (sig != null ? sig : "-"));
}

/* Journal seul (DECISION_LOG et bit 2) : le couple ecarte par abandoned_pair est en
 * refroidissement depuis un DOUBLEFAIL V233L paye (meme date que la signature memorisee). */
function OpexRailMemDoubleCooldownLog(owner, candidate, pairKey)
{
  if (!OpexIsLongGoodsCandidate(candidate)) return;
  local sigKey = "railmem|sig|" + pairKey;
  if (!(sigKey in owner._abandonedPairs)) return;
  local stored = owner._abandonedPairs[sigKey];
  local pair = owner._abandonedPairs[pairKey];
  if (typeof stored != "table" || !("at" in stored) || typeof pair != "table" || !("date" in pair)) return;
  if (stored.at != pair.date) return;
  OpexDecide("RAIL_FAIL_MEMORY", "cause=double_cooldown key=" + pairKey + " pair=" + pairKey
      + " src=" + candidate.src + " dst=" + candidate.dst + " since=" + pair.date
      + " count=" + (("count" in pair) ? pair.count : 1));
}

/* Controle avant recherche (pas de railPlan pret). Rend null ou { cause, key, entry }. */
function OpexRailMemPreCheck(owner, candidate, pairKey)
{
  local geo = OpexRailMemGeoKey(candidate, pairKey);
  if (geo != null && (geo in owner._abandonedPairs)) return { cause = "cargo", key = geo, entry = owner._abandonedPairs[geo] };
  if (!OpexRailMemSiteApplies(candidate)) return null;
  local floor = OpexRailMinimumPlatformLength();
  foreach (side in [true, false]) {
    local key = OpexRailMemSiteKey(candidate, side);
    if (!(key in owner._abandonedPairs)) continue;
    local entry = owner._abandonedPairs[key];
    if (typeof entry == "table" && ("floor" in entry) && floor < entry.floor) continue;
    return { cause = (side ? "source" : "dest"), key = key, entry = entry };
  }
  return null;
}

/* Le couple refuse par la memoire herite du refroidissement restant de l'entree qui l'a
 * refuse (meme date, meme compteur) : il sort du vivier amont comme un couple abandonne,
 * sans prolonger le delai ni toucher _abandonCounts. Memes signaux que _markPairAbandoned. */
function OpexRailMemInheritPair(owner, pairKey, entry)
{
  local count = (typeof entry == "table" && ("count" in entry)) ? entry.count : 1;
  local date = (typeof entry == "table" && ("date" in entry)) ? entry.date : AIDate.GetCurrentDate();
  owner._abandonedPairs[pairKey] <- { date = date, count = count };
  /* Comme _markPairAbandoned : le couple sort aussi de la table des couples V233L
   * reproposes, sinon le generateur le reevalue a chaque passe jusqu'a la purge. */
  OpexLongGoodsDropReemitKey(pairKey, "abandoned");
  if (LARGE_MAP_SITE_CACHE) OPEX_ABANDON_REVISION++;
  owner._hadAbandonsThisPass = true;
  if (!ASYNC_ABANDON_SKIP_BUMP) owner._bumpLayerRevision("lines", false);
}
/* RAIL-TOOCLOSE (adopte le 18/11/2026) : une de nos gares rail d'un autre cargo, posee pour une
 * autre industrie d'origine, ne capte pas le trafic du candidat. Les captures CoS du 17/11 montrent
 * que ces gares provoquaient la plupart des rejets too_close_no_join recycles. Meme cargo ou meme
 * industrie : la separation reste exigee. */
function OpexTooCloseOtherTraffic(candidate, line, lineEnd, entryTile)
{
  if (!("cargo" in line) || !("cargo" in candidate) || line.cargo == candidate.cargo) return false;
  local originTile = lineEnd == "A" ? line.originA : line.originB;
  if (originTile == entryTile) return false;
  local a = AIIndustry.GetIndustryID(originTile);
  if (AIIndustry.IsValidIndustry(a) && a == AIIndustry.GetIndustryID(entryTile)) return false;
  return true;
}
/* Precalcule le trace des meilleurs candidats en avance pendant les ticks d'opcodes dormants. */
/* Verifie les separations d'origine et de gare pour une nouvelle ligne rail. */
function OpexAI::_tooClose(candidate)
{
  /* V178 : la ligne rattachee partage volontairement la gare de la ligne existante. */
  local joinLineId = ("joinLineId" in candidate) ? candidate.joinLineId : -1;
  local joinStationId = ("joinStationId" in candidate) ? candidate.joinStationId : -1;
  local isSharedDest = ("shared_dest" in candidate) && candidate.shared_dest == 1;
  /* V264 : l'extremite B est la gare deja posee a l'industrie. V194 gardait la paire
   * sans jointure et _tooClose la rejetait too_close_no_join (MIN_SEPARATION, main.nut).
   * On n'exempte B que si le candidat porte deja le quai a joindre. A reste controlee. */
  local shareEndB = isSharedDest
      || (("convergent_dest" in candidate) && candidate.convergent_dest == 1);
  /* v233l_dest_shared : la gare B d'une ligne V233L n'est pas posee sur candidate.dst
   * (centre de la ville) mais sur un site choisi par l'entonnoir V233L, qui verifie
   * lui-meme la constructibilite ; la distance du centre aux gares existantes ne dit
   * rien du site reel. On exempte donc B dans les deux boucles. A reste controlee. */
  local v233DestB = OpexLongGoodsSharedDest(candidate);
  /* Source par cargo : un candidat marque ignore, pour son entree A seulement,
   * l'extremite liberee de sa source (bout B, ou bout A d'un autre cargo). */
  local originCargo = ("originCargoKeep" in candidate);
  local originCargoSkips = 0;
  local entries = [["A", candidate.src], ["B", candidate.dst]];

  local originA = -1;
  local originB = -1;
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (joinLineId >= 0 && ("lineId" in line) && line.lineId == joinLineId) continue;
    foreach (lineEnd in ["A", "B"]) {
      local originTile = lineEnd == "A" ? line.originA : line.originB;
      foreach (entry in entries) {
        if (OpexLongGoodsAllowSrcNeighbour(candidate, line, entry[0])) continue;
        if (isSharedDest && entry[0] == "B") continue;
        if (shareEndB && entry[0] == "B") continue;
        if (v233DestB && entry[0] == "B") continue;
        if (originCargo && OpexOriginCargoExempt(candidate, line, lineEnd, entry[0])) { originCargoSkips++; continue; }
        local d = AIMap.DistanceManhattan(entry[1], originTile);
        if (d >= ORIGIN_SEPARATION) continue;
        if (entry[0] == "A") originA = OpexRememberClosest(d, ORIGIN_SEPARATION, originA);
        else originB = OpexRememberClosest(d, ORIGIN_SEPARATION, originB);
      }
    }
  }
  if (originA >= 0 && originB >= 0) {
    if (originCargo && DECISION_LOG) OpexDecide("ORIGIN_CARGO_TOOCLOSE", "src=" + candidate.src
        + " dst=" + candidate.dst + " cargo=" + candidate.cargo + " skips=" + originCargoSkips
        + " result=hard");
    return { hard = (originA < originB ? originA : originB), blocking = -1 };
  }
  local blocking = originA >= 0 ? originA : originB;

  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (joinLineId >= 0 && ("lineId" in line) && line.lineId == joinLineId) continue;
    foreach (lineEnd in ["A", "B"]) {
      local stationId = OpexLineStationId(line, lineEnd);
      if (stationId < 0) continue;
      if (isSharedDest && stationId == joinStationId) continue;
      local stationTile = lineEnd == "A" ? line.stationA : line.stationB;
      foreach (entry in entries) {
        if (OpexLongGoodsAllowSrcNeighbour(candidate, line, entry[0])) continue;
        if (isSharedDest && entry[0] == "B") continue;
        if (shareEndB && entry[0] == "B") continue;
        if (v233DestB && entry[0] == "B") continue;
        if (originCargo && OpexOriginCargoExempt(candidate, line, lineEnd, entry[0])) { originCargoSkips++; continue; }
        if (OpexTooCloseOtherTraffic(candidate, line, lineEnd, entry[1])) continue;
        local d = AIMap.DistanceManhattan(entry[1], stationTile);
        blocking = OpexRememberClosest(d, MIN_SEPARATION, blocking);
      }
    }
  }
  if (originCargo && DECISION_LOG) OpexDecide("ORIGIN_CARGO_TOOCLOSE", "src=" + candidate.src
      + " dst=" + candidate.dst + " cargo=" + candidate.cargo + " skips=" + originCargoSkips
      + " result=" + (blocking >= 0 ? "blocking" : "ok"));
  return { hard = -1, blocking = blocking };
}

/* V178 : rattache un candidat fret a une gare rail existante qui accepte son cargo si la destination
 * est a moins de MIN_SEPARATION, tout en exigeant une source neuve. */
function OpexAI::_tryAttachSharedDest(candidate)
{

  if (candidate == null) return false;
  if (!("kind" in candidate) || candidate.kind != "freight") return false;
  if (!("cargo" in candidate) || !AICargo.IsValidCargo(candidate.cargo)) return false;
  if (!("src" in candidate) || !("dst" in candidate)) return false;
  if (("joinPlatform" in candidate) && candidate.joinPlatform != null) return false;

  /* L'extremite source doit rester neuve : aucune origine a moins de ORIGIN_SEPARATION
   * ni gare rail a moins de MIN_SEPARATION. */
  /* Source par cargo : l'extremite liberee de la source d'un candidat marque ne compte pas. */
  local originCargo = ("originCargoKeep" in candidate);
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    foreach (lineEnd in ["A", "B"]) {
      if (originCargo && OpexOriginCargoExempt(candidate, line, lineEnd, "A")) continue;
      local originTile = lineEnd == "A" ? line.originA : line.originB;
      if (AIMap.DistanceManhattan(candidate.src, originTile) < ORIGIN_SEPARATION) return false;
      local stationId = OpexLineStationId(line, lineEnd);
      if (stationId >= 0) {
        local stationTile = lineEnd == "A" ? line.stationA : line.stationB;
        if (AIMap.DistanceManhattan(candidate.src, stationTile) < MIN_SEPARATION
            && !OpexTooCloseOtherTraffic(candidate, line, lineEnd, candidate.src)) return false;
      }
    }
  }

  /* Cherche parmi nos gares rail existantes une gare a moins de MIN_SEPARATION de candidate.dst
   * qui accepte candidate.cargo. */
  local bestMatch = null;
  local bestDist = MIN_SEPARATION;
  foreach (line in this._lines) {
    if (("mode" in line) && line.mode != "rail") continue;
    if (!("lineId" in line)) continue;
    foreach (lineEnd in ["A", "B"]) {
      local stationId = OpexLineStationId(line, lineEnd);
      if (stationId < 0 || !AIStation.IsValidStation(stationId)) continue;
      local platformKey = lineEnd == "A" ? "platformA" : "platformB";
      if (!(platformKey in line) || line[platformKey] == null) continue;
      local stationTile = lineEnd == "A" ? line.stationA : line.stationB;
      local dStation = AIMap.DistanceManhattan(candidate.dst, stationTile);
      local originTile = lineEnd == "A" ? line.originA : line.originB;
      local dOrigin = AIMap.DistanceManhattan(candidate.dst, originTile);
      if (dStation >= MIN_SEPARATION && dOrigin >= ORIGIN_SEPARATION) continue;

      local accepts = false;
      if (("cargo" in line) && line.cargo == candidate.cargo) {
        accepts = true;
      } else {
        local accepting = AICargoList_StationAccepting(stationId);
        if (accepting.HasItem(candidate.cargo)) accepts = true;
      }
      if (!accepts) continue;

      if (dStation < bestDist) {
        bestDist = dStation;
        bestMatch = {
          line = line,
          lineEnd = lineEnd,
          stationId = stationId,
          platform = line[platformKey]
        };
      }
    }
  }

  if (bestMatch == null) return false;

  candidate.joinPlatform <- bestMatch.platform;
  candidate.joinStationId <- bestMatch.stationId;
  candidate.joinLineId <- bestMatch.line.lineId;
  candidate.joinEnd <- "B";
  candidate.originServed <- true;
  candidate.shared_dest <- 1;
  if (originCargo && DECISION_LOG) OpexDecide("ORIGIN_CARGO_ATTACH", "src=" + candidate.src
      + " dst=" + candidate.dst + " cargo=" + candidate.cargo + " station=" + bestMatch.stationId
      + " why=" + candidate.originCargoKeep);
  return true;
}
function OpexAI::_findLineById(lineId)
{
  foreach (line in this._lines) {
    if (("lineId" in line) && line.lineId == lineId) return line;
  }
  return null;
}

/* P0-7 : le filtre routier historique cherche B dans les ordres. Partir
 * toujours de A, meme pour chiffrer B sur un arret joint a un aeroport. */
function OpexEndBVehicleInService(line, vehicle)
{
  local state = AIVehicle.GetState(vehicle);
  if (state == AIVehicle.VS_STOPPED || state == AIVehicle.VS_CRASHED ||
      AIVehicle.IsStoppedInDepot(vehicle)) return false;
  if (("scrapVehicles" in line) && line.scrapVehicles != null) {
    foreach (v in line.scrapVehicles) if (v == vehicle) return false;
  }
  if (AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT)) {
    local flags = AIOrder.GetOrderFlags(vehicle, AIOrder.ORDER_CURRENT);
    if (flags != AIOrder.OF_INVALID && (flags & AIOrder.OF_STOP_IN_DEPOT) != 0) return false;
  }
  return true;
}

function OpexEndBLineVehicleIds(line, stationId)
{
  local active = [];
  if (("scrapping" in line) && line.scrapping) return active;
  if (("predCarried" in line) && line.predCarried != null && line.predCarried <= 0) return active;
  local type = OpexLineVehicleType(line);
  if (type == AIVehicle.VT_ROAD) {
    stationId = ::OpexLineStationId(line, "A");
    local other = ::OpexLineStationId(line, "B");
    if (stationId < 0 || other < 0 || other == stationId) return active;
  }
  local ids = ::OpexLineVehicleIds(line, stationId);
  if (ids != null) {
    foreach (v in ids) {
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == type &&
          OpexEndBVehicleInService(line, v)) active.append(v);
    }
  }
  return active;
}

/* Indexation par ligne, sans modifier les extremites ni les cargos de la base. */
function OpexEndBActiveStationId(line, end)
{
  local station = ::OpexLineStationId(line, end);
  if (station < 0 || OpexEndBLineVehicleIds(line, station).len() == 0) return -1;
  return station;
}
