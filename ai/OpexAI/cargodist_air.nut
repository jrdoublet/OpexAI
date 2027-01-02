// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Lot 1 (cargodist_fix, bit 1). Quand le jeu repartit les voyageurs ou le courrier, un
 * voyageur depose a un aeroport commun y attend un autre avion : l'avion affiche un credit que la compagnie ne
 * touche pas. "Decharger" (OF_UNLOAD) livre et paie tout le monde au premier aeroport qui accepte
 * (cargopacket.cpp, VehicleCargoList::Stage). Un aeroport qui refuse une marchandise portee garde l'ordre
 * ordinaire : "Decharger" y deviendrait un transfert credite sans etre paye. */
/* Les trois drapeaux de dechargement : en 15.3 OF_NO_UNLOAD vaut 16 a lui seul (script_order.hpp:58), pas la somme des deux autres. */
OPEX_CARGODIST_AIR <- { spread = {}, rest = true, unloads = AIOrder.OF_UNLOAD | AIOrder.OF_TRANSFER | AIOrder.OF_NO_UNLOAD };

/* "Descendre" a cette gare ? Vrai si elle accepte tout ce que portent les avions et si l'une de ces
 * marchandises est repartie, ou l'a ete et garde un plan ici. */
function OpexCargodistAlights(station, cargos)
{
  local accepted = AICargoList_StationAccepting(station), spread = false, allAccepted = true;
  foreach (cargo in cargos) {
    if (!accepted.HasItem(cargo)) allAccepted = false;
    if ((cargo in OPEX_CARGODIST_AIR.spread) || AIStation.GetCargoPlanned(station, cargo) > 0) spread = true;
  }
  // Un ancien plan peut survivre a un refus temporaire.
  if (spread) OPEX_CARGODIST_AIR.rest = true;
  return spread && allAccepted;
}

/* Accorde les ordres 0 et 1 des avions d'un groupe. Leurs listes sont partagees ou copiees : la decision est
 * prise une fois par gare, pour tout le groupe. Les autres drapeaux et les ordres suivants ne bougent pas. */
function OpexCargodistGroup(planes, cargos)
{
  local alights = {}, settled = -1;
  local ends = [null, null];
  foreach (v in planes) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    /* Presque tous les avions d'une ligne partagent leur liste : verifier aussi les destinations des copies. */
    if (settled >= 0 && (AIOrder.GetOrderFlags(v, 0) & OPEX_CARGODIST_AIR.unloads) == settled
        && (AIOrder.GetOrderFlags(v, 1) & OPEX_CARGODIST_AIR.unloads) == settled
        && AIOrder.GetOrderDestination(v, 0) == ends[0] && AIOrder.GetOrderDestination(v, 1) == ends[1]) continue;
    if (AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR) continue;
    ends[0] = null;
    ends[1] = null;
    for (local i = 0; i < 2; i++) {
      if (!AIOrder.IsGotoStationOrder(v, i)) continue;
      local flags = AIOrder.GetOrderFlags(v, i), unload = flags & OPEX_CARGODIST_AIR.unloads;
      if (unload != AIOrder.OF_NONE && unload != AIOrder.OF_UNLOAD) continue;
      ends[i] = AIOrder.GetOrderDestination(v, i);
      local station = AIStation.GetStationID(ends[i]);
      if (!AIStation.IsValidStation(station)) continue;
      if (!(station in alights)) alights.rawset(station, OpexCargodistAlights(station, cargos));
      if (alights[station] == (unload == AIOrder.OF_UNLOAD)) continue;
      if (!AIOrder.SetOrderFlags(v, i, alights[station] ? flags | AIOrder.OF_UNLOAD : flags & ~AIOrder.OF_UNLOAD))
        OPEX_CARGODIST_AIR.rest = true; // retrait refuse en manuel : reessayer le mois suivant
    }
    settled = -1;
    local down = 0;
    foreach (yes in alights) if (yes) down++;
    if (alights.len() > 1 && (down == 0 || down == alights.len())) settled = down > 0 ? AIOrder.OF_UNLOAD : AIOrder.OF_NONE;
  }
}

/* Avant la purge, le numero d'un avion postal disparu peut designer un
 * avion qui partage les ordres des voyageurs. Prendre une seule decision
 * de dechargement pour tous les avions de cette liste. */
function OpexCargodistPostal(line, cargos, mail)
{
  local separate = [];
  foreach (v in line.mailPlanes) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    local mixed = false;
    if (AIVehicle.HasSharedOrders(v)) {
      local shared = AIVehicleList_SharedOrders(v);
      foreach (other in line.vehicles) {
        if (!shared.HasItem(other)) continue;
        mixed = true;
        if (cargos.len() == 1) cargos.append(mail);
        break;
      }
    }
    if (!mixed) separate.append(v);
  }
  return separate;
}

function OpexCargodistPending(planes, pax, mail)
{
  if (planes == null) return false;
  foreach (v in planes) {
    if (!AIVehicle.IsValidVehicle(v)) continue;
    for (local pos = 0; pos < 2; pos++) {
      if (!AIOrder.IsGotoStationOrder(v, pos)) continue;
      if (AIOrder.GetOrderFlags(v, pos) & AIOrder.OF_UNLOAD) return true;
      local station = AIStation.GetStationID(AIOrder.GetOrderDestination(v, pos));
      if (AIStation.IsValidStation(station)
          && (AIStation.GetCargoPlanned(station, pax) > 0 || AIStation.GetCargoPlanned(station, mail) > 0)) return true;
    }
  }
  return false;
}

/* Revenu en manuel : un passage apres un mois reparti retire les ordres laisses, puis plus rien que deux lectures
 * par mois. */
function OpexCargodistAirOrders(lines, pax, mail)
{
  local st = OPEX_CARGODIST_AIR;
  st.spread = {};
  foreach (cargo in [pax, mail]) {
    if (AICargo.GetDistributionType(cargo) != AICargo.DT_MANUAL) st.spread.rawset(cargo, true);
  }
  if (st.spread.len() == 0 && !st.rest) return;
  st.rest = false;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air" || !("vehicles" in line) || line.vehicles == null
        || (("scrapping" in line) && line.scrapping)) continue;
    /* Premier plein (airPickup) ou vente en cours : ces listes sont relues par position et par drapeau exact. */
    if ((("airPickup" in line) && line.airPickup != null) || (("airMailAction" in line) && line.airMailAction.kind != "")) {
      if (!st.rest && (OpexCargodistPending(line.vehicles, pax, mail)
          || (("mailPlanes" in line) && OpexCargodistPending(line.mailPlanes, pax, mail))))
        st.rest = true;
      continue;
    }
    local cargos = [line.cargo];
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetCapacity(v, mail) <= 0) continue;
      cargos.append(mail);
      break;
    }
    if (("mailPlanes" in line) && line.mailPlanes != null && line.mailPlanes.len() > 0) {
      local postal = OpexCargodistPostal(line, cargos, mail);
      OpexCargodistGroup(postal, [mail]);
    }
    OpexCargodistGroup(line.vehicles, cargos);
  }
}

/* Avant la revue mensuelle du courrier : a cet instant aucune vente n'est en cours. */
function OpexAirMailReviewCargodist(owner, catalog, mail, now)
{
  OpexCargodistAirOrders(owner._lines, catalog.paxCargo, mail);
  OpexAirMailReviewBeforeCargodist(owner, catalog, mail, now);
}
::OpexAirMailReviewBeforeCargodist <- OpexAirMailReview;

/* Installe la revue ci-dessus des que le jeu repartit les voyageurs ou le courrier. Appelee au chargement du
 * script puis a chaque sauvegarde : le jeu ne prend aucun de ces deux moments sur le calcul de Start. Tant que
 * rien n'est reparti, la partie est donc la meme que sans ce module, operation pour operation. */
function OpexCargodistWatch()
{
  if (OpexAirMailReview == OpexAirMailReviewCargodist) return;
  foreach (cargo, _ in AICargoList()) {
    if (!AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS)
        && !AICargo.HasCargoClass(cargo, AICargo.CC_MAIL)) continue;
    if (AICargo.GetDistributionType(cargo) == AICargo.DT_MANUAL) continue;
    ::OpexAirMailReview = OpexAirMailReviewCargodist;
    return;
  }
}
// Apres la sauvegarde elle-meme, qui garde une reserve de calcul (SAVE_OPS_RESERVE) : son contenu ne change pas.
function OpexCargodistSave()
{
  local saved = this._saveBeforeCargodist();
  OpexCargodistWatch();
  return saved;
}
OpexAI._saveBeforeCargodist <- OpexAI.Save;
OpexAI.Save <- OpexCargodistSave;
OpexCargodistWatch();
