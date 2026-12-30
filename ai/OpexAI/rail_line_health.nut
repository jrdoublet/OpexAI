// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* RAIL-LINE-HEALTH.
 *
 * - Une fois par mois, chaque ligne fret rail vivante verifie que sa gare B accepte
 *   encore son cargo. Sinon on tente d'y joindre une piece (arret routier traversant ou
 *   tuile de gare rail) dont la tuile seule atteint le seuil d'acceptation du moteur ;
 *   a defaut, on attend une rotation de ses trains puis on passe par _triggerScrapLine.
 * - La source d'une ligne fret rail est revalidee par son empreinte (tuile de
 *   l'industrie et type) : un IndustryID reattribue par le moteur ne la maintient plus en
 *   vie (voir OpexLineHealthSourceDead).
 * - Ferraillage complet (voir _triggerScrapLine et _scrapDeadLines, task_report.nut).
 *
 * Etat par ligne (champs entiers, booleens, tableaux ou tables d'entiers : sauvegardes par
 * OpexSaveProjectLine sans liste a tenir) :
 *   lhAcceptLost  date de la perte constatee (-1 = acceptation presente) ;
 *   lhRemedyDue   un balayage de remede est attendu ;
 *   lhRemedyMonth mois (annee * 12 + mois) du dernier balayage, un seul par mois ;
 *   lhFix         piece posee en attente de confirmation {tile, kind, date, accept, cost} ;
 *   lhTried       tuiles deja posees puis retirees faute d'acceptation ;
 *   lhNoFix       date du constat sans remede (-1 = aucun) ;
 *   lhSrcTile / lhSrcType  empreinte de la source, -1 = inverifiable ;
 *   lhSrcId       IndustryID de la source retrouve par sa tuile de catalogue ;
 *   lhSrcClosed   fermeture de la source annoncee par _onIndustryClose.
 */

/* OpenTTD date_type.h : la station recalcule son acceptation toutes les
 * STATION_ACCEPTANCE_TICKS = 250 ticks (StationHandleBigTick), et un jour dure DAY_TICKS = 74
 * ticks. Une piece posee est donc prise en compte au plus tard ceil(250 / 74) = 4 jours apres. */
const LINE_HEALTH_STATION_ACCEPTANCE_TICKS = 250;
const LINE_HEALTH_DAY_TICKS = 74;

function OpexLineHealthSet(line, key, value)
{
  line.rawset(key, value);
}

function OpexLineHealthGet(line, key, fallback)
{
  return (key in line) ? line[key] : fallback;
}

function OpexLineHealthIsRailFreight(line)
{
  if (line == null || typeof line != "table") return false;
  if (OpexLineVehicleType(line) != AIVehicle.VT_RAIL) return false;
  return ("kind" in line) && line.kind == "freight" && ("cargo" in line);
}

/* Delai de prise en compte d'une piece, en jours entiers (division arrondie au superieur). */
function OpexLineHealthConfirmDays()
{
  return (LINE_HEALTH_STATION_ACCEPTANCE_TICKS + LINE_HEALTH_DAY_TICKS - 1) / LINE_HEALTH_DAY_TICKS;
}

/* Rotation d'un train de la ligne, en jours : aller-retour 2 * oneWayDays, avec la formule de
 * economy.nut (OpexRailEconomics) oneWayDays = distance / (0.036 * vitesse effective). On prend
 * d'abord l'estimation memorisee a la construction (predOneWayDays), sinon distance et vitesse
 * effective de la ligne, sinon la vitesse maximale du premier train vivant et la distance de
 * Manhattan entre les deux gares. Rend -1 si rien n'est connu (aucun train a attendre). */
function OpexLineHealthRotationDays(line)
{
  local oneWay = OpexLineHealthGet(line, "predOneWayDays", 0);
  if (oneWay != null && oneWay > 0) return (2 * oneWay).tointeger() + 1;
  local dist = OpexLineHealthGet(line, "distance", 0);
  local speed = OpexLineHealthGet(line, "effectiveSpeed", 0);
  if ((dist == null || dist <= 0) && ("stationA" in line) && ("stationB" in line)) {
    dist = AIMap.DistanceManhattan(line.stationA, line.stationB);
  }
  if (speed == null || speed <= 0) {
    local vehicles = OpexLineHealthGet(line, "vehicles", []);
    if (vehicles == null) vehicles = [];
    foreach (v in vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      speed = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v));
      break;
    }
  }
  if (dist == null || dist <= 0 || speed == null || speed <= 0) return -1;
  return (2 * dist.tofloat() / (0.036 * speed)).tointeger() + 1;
}

function OpexLineHealthLog(evt, line, stationId, fields)
{
  if (!DECISION_LOG) return;
  OpexDecide("LINE_HEALTH", "event=" + evt + " line=" + line.lineId + " station=" + stationId
             + " cargo=" + line.cargo + fields);
}

/* Empreinte de la source. trusted = true a la creation (task_rail.nut) : l'IndustryID
 * vient d'etre lu, l'empreinte est posee sans autre controle (originA = candidate.src =
 * AIIndustry.GetLocation(id), coin nord de l'emprise, qui n'est pas toujours une tuile de
 * l'industrie). trusted = false au premier passage tardif (ligne ancienne, d'un autre
 * constructeur ou rechargee) : l'empreinte n'est posee que si originA appartient toujours a
 * l'IndustryID de la ligne ; sinon elle est marquee inverifiable (-1) et ne declarera jamais la
 * source morte : pas de faux positif sur une ligne rechargee. */
/* IndustryID de la source. srcIndustry (task_rail.nut) est lu par
 * AIIndustry.GetIndustryID(candidate.src) sur le coin nord de l'emprise, qui peut n'etre aucune
 * tuile d'industrie (-1) ou celle d'une autre. Le catalogue connait l'identifiant : chaque
 * entree de OpexCatalog::_refreshIndustries est { id, tile = AIIndustry.GetLocation(id) } et
 * candidate.src = originA est cette tuile. L'industrie est donc celle dont GetLocation vaut
 * exactement originA (deux industries n'ont pas le meme coin nord). La resolution est faite une
 * fois et memorisee dans lhSrcId ; si aucune industrie n'a ce coin, srcIndustry est garde. */
function OpexLineHealthSourceId(line)
{
  if ("lhSrcId" in line) return line.lhSrcId;
  local raw = OpexLineHealthGet(line, "srcIndustry", -1);
  if (raw == null) raw = -1;
  local id = raw;
  local origin = OpexLineHealthGet(line, "originA", -1);
  if (origin != null && origin >= 0 && AIMap.IsValidTile(origin)
      && !(raw >= 0 && AIIndustry.IsValidIndustry(raw) && AIIndustry.GetLocation(raw) == origin)) {
    foreach (i, _ in AIIndustryList()) {
      if (AIIndustry.GetLocation(i) != origin) continue;
      id = i;
      break;
    }
    if (id != raw) OpexLineHealthLog("src_id", line, OpexLineStationId(line, "A"),
        " industry=" + raw + " resolved=" + id + " origin=" + origin);
  }
  OpexLineHealthSet(line, "lhSrcId", id);
  return id;
}

function OpexLineHealthStampSource(line, trusted)
{
  if ("lhSrcTile" in line) return;
  local id = OpexLineHealthSourceId(line);
  local tile = -1;
  local type = -1;
  if (id != null && id >= 0 && AIIndustry.IsValidIndustry(id)) {
    local origin = OpexLineHealthGet(line, "originA", -1);
    if (trusted || (origin != null && origin >= 0 && AIMap.IsValidTile(origin)
        && (AIIndustry.GetIndustryID(origin) == id || AIIndustry.GetLocation(id) == origin))) {
      tile = AIIndustry.GetLocation(id);
      type = AIIndustry.GetIndustryType(id);
    }
  }
  OpexLineHealthSet(line, "lhSrcTile", tile);
  OpexLineHealthSet(line, "lhSrcType", type);
}

/* Source morte : id invalide, fermeture annoncee (lhSrcClosed, _onIndustryClose), empreinte
 * differente (l'id a ete reattribue a une autre industrie) ou cargo plus produit (srcProd < 0). */
function OpexLineHealthSourceDead(line, srcProd)
{
  local id = OpexLineHealthSourceId(line);
  if (id == null || id < 0 || !AIIndustry.IsValidIndustry(id)) return true;
  if (OpexLineHealthGet(line, "lhSrcClosed", false)) return true;
  OpexLineHealthStampSource(line, false);
  if (line.lhSrcTile >= 0) {
    if (AIIndustry.GetLocation(id) != line.lhSrcTile) return true;
    if (AIIndustry.GetIndustryType(id) != line.lhSrcType) return true;
  }
  /* srcProd est lu par task_report.nut sur ce meme identifiant (OpexLineHealthSourceId). */
  return srcProd < 0;
}

/* Evenement de fermeture. L'id sera reattribue plus tard par le moteur ; on marque la
 * ligne tout de suite pour que le prochain rapport annuel ne la croie pas vivante. */
function OpexLineHealthOnIndustryClose(owner, industryId)
{
  if (owner._lines == null) return;
  foreach (line in owner._lines) {
    if (!OpexLineHealthIsRailFreight(line)) continue;
    if (OpexLineHealthSourceId(line) != industryId) continue;
    OpexLineHealthSet(line, "lhSrcClosed", true);
    OpexSaveProjectionDrop(owner, line);
    OpexLineHealthLog("src_closed", line, OpexLineStationId(line, "A"), " industry=" + industryId);
  }
}

/* Retour de l'acceptation : suppression des champs de la perte (aucune valeur neutre gardee). */
function OpexLineHealthClearAcceptState(line)
{
  /* lhScrapProtected n'est plus pose (PUB-25 lot 3b) ; garde pour purger les anciennes sauvegardes. */
  foreach (key in ["lhAcceptLost", "lhRemedyDue", "lhRemedyMonth", "lhFix", "lhTried", "lhNoFix",
                   "lhScrapProtected"]) {
    if (key in line) delete line[key];
  }
}

/* Le Squirrel de NoAI n'a pas array.find : recherche lineaire (lhTried ne garde que les pieces
 * deja retirees de cette ligne). */
function OpexLineHealthTileTried(tried, tile)
{
  foreach (t in tried) {
    if (t == tile) return true;
  }
  return false;
}

function OpexLineHealthAccepts(stationId, cargo)
{
  if (!AIStation.IsValidStation(stationId) || !AICargo.IsValidCargo(cargo)) return false;
  return AICargoList_StationAccepting(stationId).HasItem(cargo);
}

/* Retire une piece posee par le remede. Arret routier : RemoveRoadStation garde la chaussee de la
 * ville ; tuile rail : RemoveRailStationTileRectangle sans garder la voie. */
function OpexLineHealthRemovePiece(fix)
{
  if (fix.kind == "road") return AIRoad.RemoveRoadStation(fix.tile);
  return AIRail.RemoveRailStationTileRectangle(fix.tile, fix.tile, false);
}

function OpexLineHealthSortCandidates(a, b)
{
  if (a.accept > b.accept) return -1;
  if (a.accept < b.accept) return 1;
  /* A acceptation egale, l'arret routier d'abord : il se pose sur une chaussee existante sans
   * occuper de terrain libre ni ajouter de tuile de voie a entretenir. */
  if (a.kind != b.kind) return (a.kind == "road") ? -1 : 1;
  if (a.dist < b.dist) return -1;
  if (a.dist > b.dist) return 1;
  return 0;
}

/* Pose une piece en mode test sous bouclier AIAccounting (le cout simule ne compte pas). */
function OpexLineHealthTestRoad(tile, front, joinId)
{
  local ok = false;
  {
    local shield = AIAccounting();
    local test = AITestMode();
    ok = AIRoad.BuildDriveThroughRoadStation(tile, front, AIRoad.ROADVEHTYPE_TRUCK, joinId);
    test = null;
    shield = null;
  }
  return ok;
}

function OpexLineHealthTestRail(tile, track, joinId)
{
  local ok = false;
  {
    local shield = AIAccounting();
    local test = AITestMode();
    ok = AIRail.BuildRailStation(tile, track, 1, 1, joinId);
    test = null;
    shield = null;
  }
  return ok;
}

/* Choisit le type de route de la tuile parmi ceux que le jeu propose (pas de tram). */
function OpexLineHealthTileRoadType(tile)
{
  foreach (rt, _ in AIRoadTypeList(AIRoad.ROADTRAMTYPES_ROAD)) {
    if (AIRoad.HasRoadType(tile, rt)) return rt;
  }
  return -1;
}

/* Balayage de remede pour une ligne. Rend "built", "no_fix" ou "retry" (argent manquant). */
function OpexLineHealthRemedy(owner, line, stationId)
{
  local cargo = line.cargo;
  local all = AITileList_StationType(stationId, AIStation.STATION_ANY);
  if (all.Count() == 0) return "no_fix";
  local minX = AIMap.GetMapSizeX();
  local minY = AIMap.GetMapSizeY();
  local maxX = 0;
  local maxY = 0;
  foreach (t, _ in all) {
    local x = AIMap.GetTileX(t);
    local y = AIMap.GetTileY(t);
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  local trainTiles = AITileList_StationType(stationId, AIStation.STATION_TRAIN);

  /* Boite de jonction. distant_join_stations : la gare peut s'etendre tant que son emprise
   * totale tient dans station_spread tuiles par cote, d'ou [max - spread + 1, min + spread - 1].
   * Sans jonction lointaine, seule une piece contigue rejoint la gare (STATION_JOIN_ADJACENT) :
   * l'emprise elargie d'une tuile. Le bord de carte (tuiles void x = 0, y = 0 et derniere
   * rangee) est exclu. */
  local distant = AIGameSettings.GetValue("station.distant_join_stations") != 0;
  local spread = AIGameSettings.GetValue("station.station_spread");
  local joinId = distant ? stationId : AIStation.STATION_JOIN_ADJACENT;
  local bx0 = distant ? maxX - spread + 1 : minX - 1;
  local bx1 = distant ? minX + spread - 1 : maxX + 1;
  local by0 = distant ? maxY - spread + 1 : minY - 1;
  local by1 = distant ? minY + spread - 1 : maxY + 1;
  if (bx0 < 1) bx0 = 1;
  if (by0 < 1) by0 = 1;
  if (bx1 > AIMap.GetMapSizeX() - 2) bx1 = AIMap.GetMapSizeX() - 2;
  if (by1 > AIMap.GetMapSizeY() - 2) by1 = AIMap.GetMapSizeY() - 2;

  local truckRadius = AIStation.GetCoverageRadius(AIStation.STATION_TRUCK_STOP);
  local trainRadius = AIStation.GetCoverageRadius(AIStation.STATION_TRAIN);
  local tried = OpexLineHealthGet(line, "lhTried", []);
  if (tried == null) tried = [];
  local anchor = AIStation.GetLocation(stationId);
  local cands = [];
  for (local x = bx0; x <= bx1; x++) {
    for (local y = by0; y <= by1; y++) {
      local tile = AIMap.GetTileIndex(x, y);
      if (!AIMap.IsValidTile(tile)) continue;
      if (AITile.IsStationTile(tile)) continue;
      if (OpexLineHealthTileTried(tried, tile)) continue;
      if (!distant) {
        /* Sans jonction lointaine : la piece doit toucher une tuile de cette gare. */
        local touches = false;
        for (local dx = -1; dx <= 1 && !touches; dx++) {
          for (local dy = -1; dy <= 1; dy++) {
            if (all.HasItem(AIMap.GetTileIndex(x + dx, y + dy))) { touches = true; break; }
          }
        }
        if (!touches) continue;
      }
      if (AIRoad.IsRoadTile(tile)) {
        if (AIRoad.IsRoadDepotTile(tile)) continue;
        local acc = AITile.GetCargoAcceptance(tile, cargo, 1, 1, truckRadius);
        if (acc >= ROAD_ACCEPTANCE_FULL_UNIT) {
          cands.append({ tile = tile, kind = "road", accept = acc,
                         dist = AIMap.DistanceManhattan(tile, anchor) });
        }
      } else if (AITile.IsBuildable(tile) && trainTiles.Count() > 0) {
        /* Une tuile rail contigue a un quai de la gare, dans son axe, allongerait ce quai au lieu
         * d'ajouter une piece isolee : on ecarte les huit voisines des tuiles rail de la gare. */
        local nearPlatform = false;
        for (local dx = -1; dx <= 1 && !nearPlatform; dx++) {
          for (local dy = -1; dy <= 1; dy++) {
            if (trainTiles.HasItem(AIMap.GetTileIndex(x + dx, y + dy))) { nearPlatform = true; break; }
          }
        }
        if (nearPlatform) continue;
        local acc = AITile.GetCargoAcceptance(tile, cargo, 1, 1, trainRadius);
        if (acc >= ROAD_ACCEPTANCE_FULL_UNIT) {
          cands.append({ tile = tile, kind = "rail", accept = acc,
                         dist = AIMap.DistanceManhattan(tile, anchor) });
        }
      }
    }
  }
  if (cands.len() == 0) return "no_fix";
  cands.sort(OpexLineHealthSortCandidates);

  local railType = -1;
  foreach (t, _ in trainTiles) { railType = AIRail.GetRailType(t); break; }
  local prevRail = AIRail.GetCurrentRailType();
  local prevRoad = AIRoad.GetCurrentRoadType();
  local dirs = [AIMap.GetTileIndex(1, 0), AIMap.GetTileIndex(0, 1),
                AIMap.GetTileIndex(-1, 0), AIMap.GetTileIndex(0, -1)];
  local result = "no_fix";
  foreach (cand in cands) {
    local ok = false;
    local cost = 0;
    if (cand.kind == "road") {
      local rt = OpexLineHealthTileRoadType(cand.tile);
      if (rt < 0) continue;
      AIRoad.SetCurrentRoadType(rt);
      local front = null;
      foreach (d in dirs) {
        local f = cand.tile + d;
        if (!AIMap.IsValidTile(f) || !AIRoad.IsRoadTile(f)) continue;
        if (!AIRoad.AreRoadTilesConnected(cand.tile, f)) continue;
        if (OpexLineHealthTestRoad(cand.tile, f, joinId)) { front = f; break; }
      }
      if (front == null) continue;
      local acct = AIAccounting();
      ok = AIRoad.BuildDriveThroughRoadStation(cand.tile, front, AIRoad.ROADVEHTYPE_TRUCK, joinId);
      cost = acct.GetCosts();
      acct = null;
    } else {
      if (railType < 0 || !AIRail.IsRailTypeAvailable(railType)) continue;
      AIRail.SetCurrentRailType(railType);
      local track = -1;
      foreach (tr in [AIRail.RAILTRACK_NE_SW, AIRail.RAILTRACK_NW_SE]) {
        if (OpexLineHealthTestRail(cand.tile, tr, joinId)) { track = tr; break; }
      }
      if (track < 0) continue;
      local acct = AIAccounting();
      ok = AIRail.BuildRailStation(cand.tile, track, 1, 1, joinId);
      cost = acct.GetCosts();
      acct = null;
    }
    if (!ok) {
      if (AIError.GetLastError() == AIError.ERR_NOT_ENOUGH_CASH) { result = "retry"; break; }
      continue;
    }
    local fix = { tile = cand.tile, kind = cand.kind, date = AIDate.GetCurrentDate(),
                  accept = cand.accept, cost = cost };
    /* La piece doit appartenir a la gare de la ligne (jonction adjacente : une autre gare
     * voisine aurait pu la prendre). Sinon on la retire et on passe au candidat suivant. */
    if (AIStation.GetStationID(cand.tile) != stationId) {
      OpexLineHealthRemovePiece(fix);
      tried.append(cand.tile);
      continue;
    }
    OpexAirInvalidateSiteValidity();
    OpexLineHealthSet(line, "lhFix", fix);
    local after = OpexLineHealthAccepts(stationId, cargo) ? 1 : 0;
    OpexLineHealthLog("accept_fix_built", line, stationId, " tile=" + cand.tile + " piece=" + cand.kind
        + " tile_accept=" + cand.accept + " accept_before=0 accept_after=" + after + " cost=" + cost
        + " candidates=" + cands.len());
    result = "built";
    break;
  }
  OpexLineHealthSet(line, "lhTried", tried);
  if (prevRail != AIRail.RAILTYPE_INVALID) AIRail.SetCurrentRailType(prevRail);
  if (prevRoad != AIRoad.ROADTYPE_INVALID) AIRoad.SetCurrentRoadType(prevRoad);
  return result;
}

/* Appele a chaque passage de la tache scrap. Une revue de
 * l'acceptation par mois ; au plus un balayage de remede par passage, une fois par mois par ligne. */
function OpexRailLineHealthStep(owner, year)
{
  if (owner._lines == null) return;
  local now = AIDate.GetCurrentDate();
  local ym = year * 12 + AIDate.GetMonth(now);
  local sweep = (RAIL_LINE_HEALTH_MONTH != ym);
  if (sweep) RAIL_LINE_HEALTH_MONTH = ym;
  local remedyDone = false;
  foreach (line in owner._lines) {
    if (!OpexLineHealthIsRailFreight(line)) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    local stationId = OpexLineStationId(line, "B");
    if (stationId < 0) continue;

    if (sweep) {
      local lost = OpexLineHealthGet(line, "lhAcceptLost", -1);
      local fix = OpexLineHealthGet(line, "lhFix", null);
      if (OpexLineHealthAccepts(stationId, line.cargo)) {
        if (lost >= 0) {
          OpexLineHealthLog("accept_restored", line, stationId, " lost_date=" + lost
              + " tile=" + (fix != null ? fix.tile : -1)
              + " piece=" + (fix != null ? fix.kind : "none")
              + " tile_accept=" + (fix != null ? fix.accept : -1)
              + " accept_before=0 accept_after=1"
              + " cost=" + (fix != null ? fix.cost : 0));
        }
        /* Une ligne saine ne porte aucun champ lh* hormis l'empreinte de source : rien n'est
         * ecrit tant que l'acceptation tient, et les champs d'une perte passee sont supprimes
         * (cout de Save(), voir OPEX_SAVE_LINE_SKIP dans persist.nut). */
        if (lost >= 0) {
          OpexLineHealthClearAcceptState(line);
          OpexSaveProjectionDrop(owner, line);
        }
      } else if (lost < 0) {
        OpexLineHealthSet(line, "lhAcceptLost", now);
        OpexLineHealthSet(line, "lhRemedyDue", true);
        OpexSaveProjectionDrop(owner, line);
        OpexLineHealthLog("accept_lost", line, stationId, " tile=" + line.stationB
            + " accept_before=1 accept_after=0 cost=0");
      } else if (fix != null) {
        if (now - fix.date >= OpexLineHealthConfirmDays()) {
          /* La piece n'a pas ramene l'acceptation apres un recalcul du moteur : retiree. */
          local acct = AIAccounting();
          local removed = OpexLineHealthRemovePiece(fix);
          local cost = acct.GetCosts();
          acct = null;
          local tried = OpexLineHealthGet(line, "lhTried", []);
          if (tried == null) tried = [];
          tried.append(fix.tile);
          OpexLineHealthSet(line, "lhTried", tried);
          OpexLineHealthSet(line, "lhFix", null);
          OpexLineHealthSet(line, "lhRemedyDue", true);
          OpexSaveProjectionDrop(owner, line);
          OpexLineHealthLog("accept_fix_failed", line, stationId, " tile=" + fix.tile
              + " piece=" + fix.kind + " tile_accept=" + fix.accept
              + " accept_before=0 accept_after=0 cost=" + fix.cost
              + " removed=" + (removed ? 1 : 0) + " remove_cost=" + cost);
        }
      } else {
        local noFix = OpexLineHealthGet(line, "lhNoFix", -1);
        if (noFix >= 0) {
          local rotation = OpexLineHealthRotationDays(line);
          if (now - noFix >= rotation) {
            local detail = " tile=" + line.stationB + " lost_date=" + lost + " no_fix_date=" + noFix
                + " rotation_days=" + rotation + " accept_before=0 accept_after=0 cost=0";
            /* _triggerScrapLine pose toujours scrapping (plus de ligne protegee
             * depuis PUB-25 lot 3b). */
            owner._triggerScrapLine(line, "accept_lost");
            OpexLineHealthLog("accept_scrap", line, stationId, detail);
            continue;
          }
        }
      }
    }

    if (remedyDone || !OpexLineHealthGet(line, "lhRemedyDue", false)) continue;
    if (OpexLineHealthGet(line, "lhRemedyMonth", -1) == ym) continue;
    OpexLineHealthSet(line, "lhRemedyMonth", ym);
    // La pose peut suspendre le script, garder la ligne vivante pendant le remede.
    OpexSaveProjectionDrop(owner, line);
    remedyDone = true;
    local res = OpexLineHealthRemedy(owner, line, stationId);
    if (res == "built") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
    } else if (res == "no_fix") {
      OpexLineHealthSet(line, "lhRemedyDue", false);
      OpexLineHealthSet(line, "lhNoFix", now);
      OpexLineHealthLog("accept_no_fix", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0 rotation_days=" + OpexLineHealthRotationDays(line));
    } else {
      OpexLineHealthLog("accept_retry_cash", line, stationId, " tile=" + line.stationB
          + " accept_before=0 accept_after=0 cost=0");
    }
    OpexSaveProjectionDrop(owner, line);
  }
}

/* Renvoi au depot d'un train de ligne en ferraillage, sans annuler un ordre deja actif
 * (SendVehicleToDepot bascule : sur un train qui va deja s'arreter au depot, il annule l'ordre).
 * Meme garde que R22 (_scrapRetiredVehicles) ; un simple entretien est converti en arret.
 * line : ligne du train (null pour les avions) ; sur une ligne convertie par rail_double_link,
 * envoi garde (OpexRailDoubleLinkSend) : refus sans commande, retente au passage suivant de
 * la tache de ferraillage (journal sous DECISION_LOG). */
function OpexLineHealthSendToDepot(vehicle, line = null, from = "line_health")
{
  if (!AIVehicle.IsValidVehicle(vehicle)) return false;
  if (AIVehicle.IsStoppedInDepot(vehicle)) return false;
  if (AIVehicle.GetState(vehicle) == AIVehicle.VS_CRASHED) return false;
  if (AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT)) {
    local flags = AIOrder.GetOrderFlags(vehicle, AIOrder.ORDER_CURRENT);
    if (flags == AIOrder.OF_INVALID || (flags & AIOrder.OF_STOP_IN_DEPOT) != 0) return false;
  }
  return OpexRailDoubleLinkSend(line, vehicle, from, true) == "sent";
}
