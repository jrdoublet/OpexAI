// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* RAIL-DOUBLE-LINK : ce qui reste de la liaison des deux voies d'une ligne doublee.
 *
 * Le reglage rail_double_link est fige a 2 depuis le 20/12 : seule la retouche des aiguilles
 * (OpexV181TryBuildSwitch, builder_rail.nut) est gardee. La conversion des lignes doublees
 * en double voie a sens unique (bit 1), la mesure a blanc (bit 4) et la croissance des
 * lignes converties (bit 8) sont retirees (docs/reglages_retires.md ; valeur 9 perdante en
 * porte B2, -4,36 %, p = 0,034). Une ligne marquee doubleLink par une ancienne sauvegarde
 * est une ligne doublee ordinaire.
 *
 * Restent ici : l'envoi au depot commun aux sites ferroviaires, la lecture de l'ordre
 * d'entretien courant (boucles V233L, rail_coach_review.nut) et la relance au chargement
 * des rames qu'une conversion en attente avait arretees a quai dans une ancienne sauvegarde. */

function OpexRailDoubleLinkLog(phase, lineId, f)
{
  OpexDecide("RAIL_DOUBLE_LINK", "phase=" + phase + " line=" + lineId + f);
}

function OpexRailDoubleLinkThaw(lineId, frozen, why)
{
  local n = 0;
  if (frozen == null) return n;
  foreach (v, f in frozen) {
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetState(v) != AIVehicle.VS_STOPPED
        || AIVehicle.IsStoppedInDepot(v)) continue;
    if (!AIVehicle.StartStopVehicle(v)) continue;
    OpexRailDoubleLinkLog("thaw", lineId, " vehicle=" + v + " why=" + why);
    n++;
  }
  return n;
}

/* Chargement d'une partie : une ancienne sauvegarde faite sous le bit 1 peut contenir une
 * rame arretee a quai par une conversion en attente, dont l'etat n'etait pas sauvegarde.
 * Relance les rames arretees hors depot des lignes ferroviaires doublees non converties
 * (aucun autre code d'OpexAI n'arrete une rame hors depot). Rend le nombre de rames relancees. */
function OpexRailDoubleLinkThawAfterLoad(lines)
{
  local n = 0;
  if (lines == null) return n;
  foreach (line in lines) {
    if (line == null || !("lineId" in line) || !("mode" in line) || line.mode != "rail") continue;
    if (!("doubleTrack" in line) || line.doubleTrack != 1) continue;
    if (("doubleLink" in line) && line.doubleLink == 1) continue;
    local frozen = {};
    foreach (v in OpexRailLoopLiveVehicles(line)) frozen.rawset(v, { at = "", since = 0 });
    n += OpexRailDoubleLinkThaw(line.lineId, frozen, "load");
  }
  return n;
}

/* "" si l'ordre courant est l'ordre d'entretien de la liste (entretien si besoin, ni arret
 * ni depot le plus proche, meme depot que l'ordre de la liste a l'indice courant) : le jeu
 * le change alors sur place en arret au meme depot, sans recherche ni demi-tour. Sinon le
 * motif du refus. Lecture seule. */
function OpexRailDoubleLinkSendWhy(vehicle)
{
  if (!AIVehicle.IsValidVehicle(vehicle) || !AIOrder.IsGotoDepotOrder(vehicle, AIOrder.ORDER_CURRENT))
    return "not_depot";
  local flags = AIOrder.GetOrderFlags(vehicle, AIOrder.ORDER_CURRENT);
  local dest = AIOrder.GetOrderDestination(vehicle, AIOrder.ORDER_CURRENT);
  local pos = AIOrder.ResolveOrderPosition(vehicle, AIOrder.ORDER_CURRENT);
  if (flags == AIOrder.OF_INVALID || (flags & AIOrder.OF_SERVICE_IF_NEEDED) == 0
      || (flags & (AIOrder.OF_STOP_IN_DEPOT | AIOrder.OF_GOTO_NEAREST_DEPOT)) != 0) return "manual";
  if (pos < 0 || !AIOrder.IsGotoDepotOrder(vehicle, pos)
      || AIOrder.GetOrderDestination(vehicle, pos) != dest) return "not_list";
  return "";
}

/* Envoi au depot commun aux sites ferroviaires : l'appel d'origine, seul. Rend "sent" ou
 * "failed" (commande refusee par le jeu). line, from et quiet servaient a la garde des
 * lignes converties ; rail_platform_fix bit 1 s'en sert et peut rendre "deferred". */
function OpexRailDoubleLinkSend(line, vehicle, from, quiet)
{
  return AIVehicle.SendVehicleToDepot(vehicle) ? "sent" : "failed";
}

/* Annulation d'un envoi au depot (second appel de SendVehicleToDepot) : echeance d'une
 * transaction, retour au Load. Rend faux si l'annulation est refusee par le jeu. */
function OpexRailDoubleLinkCancel(line, vehicle, from)
{
  return AIVehicle.SendVehicleToDepot(vehicle);
}
