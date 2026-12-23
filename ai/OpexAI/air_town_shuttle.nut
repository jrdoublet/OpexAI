// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* NAVETTES-AEROPORT (reglage air_town_shuttle, masque, defaut 9 depuis le 23/12 : navettes et index des lignes). Charge par
 * OpexLoadAirTownShuttle (settings.nut), apres city_feeder_centre.nut.
 *
 * Bit 1 : finir les arrets du centre des villes ou nous avons deja un aeroport, quand la caisse
 * dort et que les avions partent avec des places vides.
 * Bit 2, avec le bit 1 : plusieurs villes par tour de boucle (OpexAtsTowns).
 *
 * Constat (docs/journaux/navettes_aeroports_20261222.md). AAAHogEx remplit ses avions par des
 * arrets dans la ville meme de l'aeroport : 170 a 184 liaisons par partie en 512x512, une
 * vingtaine d'aeroports servis chez nous sur une centaine. La passe de city_feeder_centre.nut
 * sert une ville par appel de la tache refleet, qui ne revient que 1 a 12 fois par an sur les
 * grandes cartes : 80 a 100 bouts de ligne n'y sont jamais examines. Sa forme (deux arrets, un
 * transfert, les protections de caisse) est gardee telle quelle : ce module ne change que le
 * rythme, l'ordre et la condition.
 *
 * Quand : la caisse depasse une annee de benefice d'exploitation et couvre tous les projets du
 * portefeuille. Une ville par tour de boucle (davantage avec le bit 2), et jamais plus de la moitie du
 * temps de l'IA.
 * Ou : un bout de ligne aerienne jamais examine par la passe de base, dont les avions partent
 * avec des places vides, releves sur plusieurs departs. La ville qui rapporte le plus d'abord.
 * Quoi : la paire d'arrets de la passe de base, avec un seul vehicule par arret ; la croissance
 * mensuelle de la passe de base ajoute les suivants quand une charge entiere attend.
 *
 * Etat : transitoire. Ce qui doit survivre a une sauvegarde est deja sur les lignes : la date
 * signee du bout (cityCentrePaxA, ...) et la marque `centre` des navettes. Apres un chargement,
 * les departs se relevent de nouveau. */

/* month, year : dernier releve et annee des departs `ends` ; `before` : ceux de l'annee
 * precedente. seen : trajet en cours de chaque avion. todo : bouts a servir ce mois-ci, le
 * meilleur en dernier ; null tant que la liste n'est pas etablie. day, last : dernier jour teste, et
 * tick de ce test. end, spent : tick de fin et duree de la derniere ville (bit 2 : du dernier tour servi).
 * listed : dernier mois ou le portefeuille a ete reclasse avant d'ouvrir.
 * offers, offersMonth : offres aeriennes lues par la premiere ville du mois, tenues a jour de la
 * selection (OpexAirTownShuttleOffers). serving : marque
 * d'une ville de ce module. index : lignes par numero pendant la revue mensuelle des navettes.
 * shut : jours fermes par motif depuis le dernier releve (journal). */
OPEX_AIR_TOWN_SHUTTLE <- { month = -1, year = -1, ends = {}, before = {}, seen = {}, todo = [],
    day = -1, last = null, end = 0, spent = 0, listed = -1, offers = null, offersMonth = -1, serving = false,
    index = null, shut = {} };

const SHUTTLE_RETAINED_ONLY = 4;
// Four calendar years include one leap day, as in the original depreciation.
const SHUTTLE_YEAR_DAYS = 365.25;
const SHUTTLE_YEAR_MONTHS = 12;
// Reserve en trimestres clos selon les decaissements avant les prochaines ouvertures.
const SHUTTLE_YEAR_QUARTERS = 4;
// Premier trajet note selon la prise en compte effective de la note de gare.
const SHUTTLE_FIRST_RATED_LEG = 3;
// Echantillon minimal selon la dispersion du remplissage par bout.
const SHUTTLE_MIN_DEPARTURES = 2;
// Age de la seconde annee conservee selon le nombre de departs recents necessaire.
const SHUTTLE_PREVIOUS_YEAR_AGE = 1;

function OpexAirTownShuttleAirLine(line)
{
  return line != null && ("mode" in line) && line.mode == "air" && ("lineId" in line)
      && ("stationA" in line) && ("stationB" in line) && ("vehicles" in line)
      && line.vehicles != null && !(("scrapping" in line) && line.scrapping);
}

function OpexAirTownShuttleKey(line, endB)
{
  return line.lineId + (endB ? "B" : "A");
}

/* La charge d'un avion en vol est celle de son depart. Un avion lu en vol compte donc pour un
 * depart du bout oppose a sa destination, une fois par trajet : un trajet nouveau se reconnait
 * a une autre destination ou a une distance restante plus grande. Les deux premiers trajets
 * releves d'un avion ne comptent pas : c'est sa premiere rotation, faite avant que l'arret
 * n'ait une note. */
function OpexAirTownShuttleDeparture(line, v, cargos)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  local target = AIOrder.GetOrderDestination(v,
      AIOrder.ResolveOrderPosition(v, AIOrder.ORDER_CURRENT));
  if (!AIMap.IsValidTile(target)) return;
  local to = AIStation.GetStationID(target);
  local endB = to == AIStation.GetStationID(line.stationA);
  if (!endB && to != AIStation.GetStationID(line.stationB)) return;
  local left = AIMap.DistanceManhattan(AIVehicle.GetLocation(v), target);
  if (!(v in st.seen)) {
    st.seen.rawset(v, { id = line.lineId, to = to, left = left, legs = 1 });
    return;
  }
  local leg = st.seen[v];
  local same = leg.to == to && left <= leg.left;
  leg.to = to;
  leg.left = left;
  if (same) return;
  leg.legs++;
  if (leg.legs < SHUTTLE_FIRST_RATED_LEG) return;
  local key = OpexAirTownShuttleKey(line, endB);
  if (!(key in st.ends)) st.ends.rawset(key, { n = 0, room = [0, 0], load = [0, 0] });
  local sum = st.ends[key];
  sum.n++;
  foreach (i, cargo in cargos) {
    sum.room[i] += AIVehicle.GetCapacity(v, cargo);
    sum.load[i] += AIVehicle.GetCargoLoad(v, cargo);
  }
}

/* Departs releves d'un bout cette annee et la precedente. */
function OpexAirTownShuttleFill(key, i)
{
  local fill = { n = 0, room = 0, load = 0 };
  foreach (sums in [OPEX_AIR_TOWN_SHUTTLE.before, OPEX_AIR_TOWN_SHUTTLE.ends]) {
    if (!(key in sums)) continue;
    fill.n += sums[key].n;
    fill.room += sums[key].room[i];
    fill.load += sums[key].load[i];
  }
  return fill;
}

/* Benefice annuel d'une paire d'arrets, par exces : ce que la ville n'expedie pas encore,
 * reduit a la part de places vides, paye au tarif du trajet entier, moins le cout reel d'un
 * vehicule par arret (entretien et prix etale sur sa duree de vie). */
function OpexAirTownShuttleValue(catalog, line, town, cargo, fill)
{
  local engine = (cargo in catalog.roadEngineByCargo) ? catalog.roadEngineByCargo[cargo] : null;
  if (engine == null || !("id" in engine) || !AIEngine.IsBuildable(engine.id)) return 0.0;
  local unsold = AITown.GetLastMonthProduction(town, cargo)
      * (100 - AITown.GetLastMonthTransportedPercentage(town, cargo)) / 100.0;
  local fare = AICargo.GetCargoIncome(cargo,
      AIMap.DistanceManhattan(line.stationA, line.stationB), 0);
  local age = AIEngine.GetMaxAge(engine.id);
  local cost = AIEngine.GetRunningCost(engine.id)
      + (age > 0 ? AIEngine.GetPrice(engine.id) * SHUTTLE_YEAR_DAYS / age : 0.0);
  return unsold * (fill.room - fill.load) / fill.room * fare * SHUTTLE_YEAR_MONTHS - CENTRE_FEEDER_PAIR * cost;
}

/* Station et ville d'un bout, avec les conditions de OpexCityFeederCentreHub ; null si la passe
 * de base le refuserait sans rien chercher. */
function OpexAirTownShuttlePlace(line, endB)
{
  local anchor = endB ? line.stationB : line.stationA;
  if (!AIMap.IsValidTile(anchor) || !AIAirport.IsAirportTile(anchor)) return null;
  local hub = AIStation.GetStationID(anchor);
  local town = AIStation.IsValidStation(hub) ? AIStation.GetNearestTown(hub) : -1;
  if (!AITown.IsValidTown(town) || !OpexLevelAllows("drive_through_road_stops")
      || !OpexCityFeederCentreTownOk(town)) return null;
  return { anchor = anchor, hub = hub, town = town };
}

/* Un bout a servir : jamais examine pour ce cargo (la reprise annuelle reste a la passe de
 * base), au moins deux departs releves, des places vides, un benefice positif. */
function OpexAirTownShuttleCandidate(owner, line, endB, cargos)
{
  local key = OpexAirTownShuttleKey(line, endB);
  if (!(key in OPEX_AIR_TOWN_SHUTTLE.ends) && !(key in OPEX_AIR_TOWN_SHUTTLE.before)) return null;
  local place = null;
  local picks = [];
  local value = 0.0;
  foreach (i, cargo in cargos) {
    if (OpexCityFeederCentreStateKey(i == 0, endB) in line) continue;
    local fill = OpexAirTownShuttleFill(key, i);
    if (fill.n < SHUTTLE_MIN_DEPARTURES || fill.load >= fill.room) continue;
    if (place == null) place = OpexAirTownShuttlePlace(line, endB);
    if (place == null) return null;
    local gain = OpexAirTownShuttleValue(owner._catalog, line, place.town, cargo, fill);
    if (gain <= 0) continue;
    picks.append(i);
    value += gain;
  }
  return picks.len() == 0 ? null : { line = line, endB = endB, picks = picks, value = value };
}

/* Croissant : pop() rend le plus rentable, puis la ligne la plus ancienne, puis le bout A. */
function OpexAirTownShuttleOrder(a, b)
{
  if (a.value != b.value) return a.value > b.value ? 1 : -1;
  if (a.line.lineId != b.line.lineId) return a.line.lineId < b.line.lineId ? 1 : -1;
  return a.endB == b.endB ? 0 : (a.endB ? -1 : 1);
}

/* Reste-t-il un bout de cette ligne que la passe de base n'a pas examine ? */
function OpexAirTownShuttleDue(line)
{
  return !(("cityCentrePaxA" in line) && ("cityCentreMailA" in line)
      && ("cityCentrePaxB" in line) && ("cityCentreMailB" in line));
}

/* Releve mensuel des departs, sans condition de caisse : ils sont connus quand elle s'endort.
 * Une ligne entierement examinee n'apprend plus rien ; seul le journal la suit encore. */
function OpexAirTownShuttleSurvey(owner, now, year)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  if (st.year != year) {
    if (DECISION_LOG) OpexAirTownShuttleYearNote(owner);
    st.before = st.year == year - SHUTTLE_PREVIOUS_YEAR_AGE ? st.ends : {};
    st.ends = {};
    st.year = year;
  }
  local known = st.seen;
  st.seen = {};
  local lines = 0, planes = 0, due = 0;
  foreach (line in owner._lines) {
    if (!OpexAirTownShuttleAirLine(line)) continue;
    lines++;
    if (OpexAirTownShuttleDue(line)) due++;
    else if (!DECISION_LOG) continue;
    foreach (v in line.vehicles) {
      if (!AIVehicle.IsValidVehicle(v)) continue;
      planes++;
      /* Un numero de vehicule resservi, ou un avion passe a une autre ligne, repart de zero. */
      if ((v in known) && known[v].id == line.lineId) st.seen.rawset(v, known[v]);
      if (AIVehicle.GetState(v) != AIVehicle.VS_RUNNING) continue;
      if (AIOrder.GetOrderCount(v) != 2) {
        // Ne compter ni le roulage vers le hangar ni une liste de vente.
        if (!AIR_HANGAR_ORDERS || !OpexAhoStationLeg(v)) continue;
      }
      if (AIOrder.IsCurrentOrderPartOfOrderList(v)) OpexAirTownShuttleDeparture(line, v, cargos);
    }
  }
  st.todo = due > 0 ? null : [];
  if (DECISION_LOG) {
    local shut = "", income = OpexAirTownShuttleYearIncome();
    foreach (reason in ["portfolio", "slots", "income", "cash", "time", "worker", "recover"])
      if (reason in st.shut) shut += (shut == "" ? "" : ",") + reason + ":" + st.shut[reason];
    OpexDecide("AIR_TOWN_SHUTTLE", "action=survey lines=" + lines + " due=" + due
        + " planes=" + planes + " ends=" + st.ends.len()
        + " cash=" + OpexAvailableCapital() + " income=" + (income == null ? "none" : income)
        + " road=" + AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, AIVehicle.VT_ROAD)
        + " shut=" + (shut == "" ? "none" : shut) + " ops=" + OpexOpsMeasureEnd(mark));
  }
  st.shut = {};
}

/* Les bouts a servir, une fois par mois et seulement quand la caisse dort. */
function OpexAirTownShuttleList(owner)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  st.todo = [];
  foreach (line in owner._lines) {
    if (!OpexAirTownShuttleAirLine(line)) continue;
    foreach (endB in [false, true]) {
      local item = OpexAirTownShuttleCandidate(owner, line, endB, cargos);
      if (item != null) st.todo.append(item);
    }
  }
  st.todo.sort(OpexAirTownShuttleOrder);
  if (DECISION_LOG) {
    local total = 0.0;
    foreach (item in st.todo) total += item.value;
    OpexDecide("AIR_TOWN_SHUTTLE", "action=list todo=" + st.todo.len()
        + " best=" + (st.todo.len() > 0 ? st.todo.top().value.tointeger() : 0)
        + " total=" + total.tointeger() + " cash=" + OpexAvailableCapital()
        + " ops=" + OpexOpsMeasureEnd(mark));
  }
}

/* Journal : les departs de l'annee finie, bout par bout, pour comparer les bouts servis aux
 * autres et a eux-memes un an avant. */
function OpexAirTownShuttleYearNote(owner)
{
  foreach (line in owner._lines) {
    if (!OpexAirTownShuttleAirLine(line)) continue;
    foreach (endB in [false, true]) {
      local key = OpexAirTownShuttleKey(line, endB);
      if (!(key in OPEX_AIR_TOWN_SHUTTLE.ends)) continue;
      local sum = OPEX_AIR_TOWN_SHUTTLE.ends[key];
      local pax = OpexCityFeederCentreStateKey(true, endB);
      local mail = OpexCityFeederCentreStateKey(false, endB);
      OpexDecide("AIR_TOWN_SHUTTLE", "action=end year=" + OPEX_AIR_TOWN_SHUTTLE.year + " line=" + line.lineId
          + " end=" + (endB ? "B" : "A") + " n=" + sum.n + " pax=" + sum.load[0] + "/" + sum.room[0]
          + " mail=" + sum.load[1] + "/" + sum.room[1]
          + " pax_date=" + ((pax in line) ? line[pax] : 0)
          + " mail_date=" + ((mail in line) ? line[mail] : 0));
    }
  }
}

/* Benefice d'exploitation des quatre derniers trimestres clos (depenses negatives ; ni travaux
 * ni achats, script_company.cpp GetQuarterlyIncome et GetQuarterlyExpenses). null la premiere
 * annee : une cloture inscrit une valeur d'au moins une livre (economy.cpp
 * CalculateCompanyValue), un trimestre qui n'a pas eu lieu vaut zero. */
function OpexAirTownShuttleYearIncome()
{
  if (AICompany.GetQuarterlyCompanyValue(AICompany.COMPANY_SELF, SHUTTLE_YEAR_QUARTERS) <= 0) return null;
  local net = 0;
  for (local q = 1; q <= SHUTTLE_YEAR_QUARTERS; q++)
    net += AICompany.GetQuarterlyIncome(AICompany.COMPANY_SELF, q)
        + AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, q);
  return net;
}

/* La caisse dort-elle ? null, ou ce qui l'interdit.
 *
 * Le portefeuille seul ne le dit pas : les projets y arrivent quelques-uns a la fois et sa liste
 * est vide a presque toutes les selections de la croissance, caisse a sec comprise. D'ou la
 * premiere condition, sans etat ni montant fixe : plus d'une annee de benefice est restee sans
 * emploi. La seconde est la regle suivante : la caisse couvre tous les projets connus,
 * et le capital des chantiers en cours. Une ouverture d'aeroport ne retient donc que son capital :
 * attendre qu'il n'en reste aucune fermait le module toute la partie en 512x512, ou la liste en
 * contient toujours une (#522). Le partage du temps (OpexAtsStep) laisse l'autre moitie aux
 * passes. Le pret, le plancher et les offres aeriennes restent juges par
 * OpexCityFeederCentreReserve.
 *
 * Lue une fois par tour, pas a chaque achat : une ville peut entamer, d'au plus son propre prix,
 * l'argent garde pour les projets choisis. Les recettes de quelques jours le rendent ; le relire a
 * chaque achat couterait le parcours de toute la selection plusieurs fois par ville. */
function OpexAirTownShuttleGate(owner)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  if (!OpexVehicleSlotAvailable(AIVehicle.VT_ROAD, 1)) return "slots";
  local room = OpexAvailableCapital(), income = OpexAirTownShuttleYearIncome();
  if (income == null || room <= income) return "income";
  room -= OpexCityFeederEngagedCapital(owner);
  local reason = OpexAirTownShuttleListed(owner, room);
  if (reason != null || st.listed == st.month) return reason;
  /* La liste a pu changer sans etre reclassee. Une fois par mois, elle l'est avant d'ouvrir ; la
   * premiere ville du mois le ferait de toute facon (OpexCityFeederCentreOffers). */
  st.listed = st.month;
  OpexEnsureSelection(owner);
  return OpexAirTownShuttleListed(owner, room);
}

/* Ce que la liste des projets, telle qu'elle est, retient de `room`. */
function OpexAirTownShuttleListed(owner, room)
{
  local projects = owner._projects;
  if (projects == null || !("best" in projects) || projects.best == null) return "portfolio";
  foreach (project in projects.best) {
    if (project == null) continue;
    room -= OpexProjectFinanceCapital(project);
    if (room <= 0) return "cash";
  }
  return room > 0 ? null : "cash";
}

/* La selection que la passe de construction lira : reclassee si la liste a change depuis le dernier
 * choix, comme le fait la lecture du mois (OpexCityFeederCentreOffers). */
function OpexAirTownShuttleChosen(owner)
{
  OpexEnsureSelection(owner);
  local projects = owner._projects;
  return projects != null && ("best" in projects) ? projects.best : null;
}

/* Les offres lues par la premiere ville du mois valent pour la selection `chosen`, relevee avant
 * la transaction : un choix fait pendant qu'elle travaille se verra a la ville suivante. `chosen` et
 * `chosenCount` la reconnaissent, `monthOrder` et `monthCheapest` gardent la lecture. */
function OpexAirTownShuttleKeepOffers(offers, chosen)
{
  offers.chosen <- chosen;
  offers.chosenCount <- chosen == null ? 0 : chosen.len();
  offers.monthOrder <- offers.order;
  offers.monthCheapest <- offers.cheapest;
  offers.monthKeys <- null;
}

/* Les offres du mois, a jour de la selection.
 *
 * Gardees telles quelles, elles ignoraient un projet aerien choisi depuis leur lecture : la reserve
 * l'oubliait et une ville depensait l'argent de son ouverture (19 460 livres pour 1 000 libres dans
 * le montage de la revue du 22/12). Chaque choix pose un tableau neuf dans le portefeuille, et un
 * projet construit en sort : tant que le tableau et sa longueur sont les memes, rien n'est lu.
 * Sinon les projets aeriens choisis et absents de la lecture du mois y entrent a leur rang, avec
 * leur devis du jour, dans une copie : ceux du choix precedent n'y restent pas. Le vivier, la
 * partie chere, n'est pas relu. */
function OpexAirTownShuttleOffers(owner, offers, chosen)
{
  local count = chosen == null ? 0 : chosen.len();
  if (chosen == offers.chosen && count == offers.chosenCount) return offers;
  local read = offers.monthOrder;
  // Si le mois a commence avec des offres retenues, elles peuvent toutes sortir.
  // Reprendre la lecture de base, qui ne consulte le vivier qu'en l'absence de choix.
  if ((AIR_TOWN_SHUTTLE & SHUTTLE_RETAINED_ONLY) && read.len() > 0) return null;
  // Publier la nouvelle selection seulement une fois son classement termine.
  local ahead = {};
  if (count > 0) {
    local known = offers.monthKeys;
    local kDec = OpexGetCachedDiscountFactor();
    local isAir = OpexCityFeederCentreIsAir;
    local projectKey = OpexProjectKeyFor;
    foreach (project in chosen) {
      if (!isAir(project)) continue;
      if (known == null) {
        known = {};
        foreach (entry in read) known.rawset(entry.key, true);
        offers.monthKeys = known;
      }
      if (!(projectKey(project) in known))
        OpexCityFeederRankAhead(owner, project, 0.0, kDec, ahead);
    }
  }
  if (ahead.len() == 0) {
    offers.chosen = chosen;
    offers.chosenCount = count;
    offers.order = read;
    offers.cheapest = offers.monthCheapest;
    return offers;
  }
  local order = clone read;
  /* Bit 4, rien de retenu a la lecture du mois : le vivier n'avait donne que son offre la moins
   * chere, qui ne compte plus des qu'un projet est retenu (OpexCityFeederCentreOffers). */
  local cheapest = (AIR_TOWN_SHUTTLE & SHUTTLE_RETAINED_ONLY) ? null : offers.monthCheapest;
  foreach (key, entry in ahead) {
    local offer = { key = key, cost = entry.cost, rank = entry.rank };
    local first = 0;
    local last = order.len();
    while (first < last) {
      local middle = (first + last) / 2;
      if (OpexCityFeederCentreOfferCmp(order[middle], offer) < 0) first = middle + 1;
      else last = middle;
    }
    order.insert(first, offer);
    if (cheapest == null || entry.cost < cheapest) cheapest = entry.cost;
  }
  offers.chosen = chosen;
  offers.chosenCount = count;
  offers.order = order;
  offers.cheapest = cheapest;
  return offers;
}

/* Une ville, par la transaction de la passe de base. Rend true quand une recherche a eu lieu ;
 * un bout deja servi par une ligne voisine, ou sans avion en service, ne coute qu'une lecture.
 * Les cargos sans place vide ne sont ni cherches ni dates : ils restent dus a la passe de base. */
function OpexAirTownShuttleServe(owner, item, now, year, month)
{
  local st = OPEX_AIR_TOWN_SHUTTLE, centre = OPEX_CITY_FEEDER_CENTRE, line = item.line;
  local known = false;
  foreach (other in owner._lines) if (other == line) { known = true; break; }
  if (!known || !OpexAirTownShuttleAirLine(line)) return false;
  // Le dernier avion a pu s'ecraser depuis le releve et garder ses ordres.
  local live = false;
  foreach (v in line.vehicles) {
    if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetState(v) != AIVehicle.VS_CRASHED) {
      live = true;
      break;
    }
  }
  if (!live) return false;
  local place = OpexAirTownShuttlePlace(line, item.endB);
  if (place == null) return false;
  local mark = OpexOpsMeasureBegin();
  local cargos = [owner._catalog.paxCargo, owner._catalog.mailCargo];
  local memo = { sites = null };
  local result = "";
  centre.broke = null;
  centre.worked = false;
  local chosen = OpexAirTownShuttleChosen(owner);
  centre.offers = st.offersMonth == month ? OpexAirTownShuttleOffers(owner, st.offers, chosen) : null;
  centre.spending = true;
  st.serving = true;
  try {
    foreach (i in item.picks) {
      local key = OpexCityFeederCentreStateKey(i == 0, item.endB);
      if (key in line) continue;
      local status = OpexCityFeederCentreCargo(owner, line, place.anchor, place.hub, place.town,
          cargos[i], year, memo);
      result += (result == "" ? "" : ",") + (i == 0 ? "pax:" : "mail:") + status;
      if (status == "defer") { st.todo = []; break; }
      OpexCityFeederCentreRecord(owner, line, key, status == "done" ? now : -now);
    }
  } catch (err) {
    st.serving = false;
    centre.spending = false;
    centre.offers = null;
    throw err;
  }
  if (centre.offers != null && !centre.offers.unknown) {
    if (st.offers != centre.offers) OpexAirTownShuttleKeepOffers(centre.offers, chosen);
    st.offers = centre.offers;
    st.offersMonth = month;
  }
  st.serving = false;
  centre.spending = false;
  centre.offers = null;
  st.end = AIController.GetTick();
  st.spent = st.end - mark.tick;
  if (DECISION_LOG && result != "") {
    local key = OpexAirTownShuttleKey(line, item.endB), fill = "";
    foreach (i in item.picks) {
      local sum = OpexAirTownShuttleFill(key, i);
      fill += (i == 0 ? " pax=" : " mail=") + sum.load + "/" + sum.room + " n=" + sum.n;
    }
    OpexDecide("AIR_TOWN_SHUTTLE", "action=town town=" + place.town + " hub=" + place.hub
        + " line=" + line.lineId + " end=" + (item.endB ? "B" : "A") + " result=" + result + fill
        + " value=" + item.value.tointeger() + " todo=" + st.todo.len()
        + " cash=" + OpexAvailableCapital() + " ticks=" + st.spent
        + " ops=" + OpexOpsMeasureEnd(mark));
  }
  return centre.worked;
}

function OpexAirTownShuttleStep(owner)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  if (!MODE_AIR || !OpexCityFeederEnabled() || owner._lines == null || owner._catalog == null)
    return;
  local now = AIDate.GetCurrentDate();
  if (st.day == now) return;
  local year = AIDate.GetYear(now);
  local month = year * SHUTTLE_YEAR_MONTHS + AIDate.GetMonth(now);
  if (st.month != month) {
    st.month = month;
    OpexAirTownShuttleSurvey(owner, now, year);
  }
  if (st.todo != null && st.todo.len() == 0) return;
  /* Une fois par jour : la caisse et le portefeuille ne tournent pas plus vite. */
  st.day = now;
  local begin = AIController.GetTick(), room = st.last == null ? 0 : begin - st.last;
  st.last = begin;
  /* Un travailleur autre que la recherche rail a deja pris la place de la file de fond. */
  local reason = owner._activeWorker != null && owner._activeWorker.kind != "rail_search"
      ? "worker"
      : AIController.GetTick() - st.end < st.spent ? "time" : OpexAirTownShuttleGate(owner);
  if (reason == null && OPEX_CITY_FEEDER_CENTRE.recovered != month) {
    /* Le controle mensuel de la passe de base, fait par le premier des deux. */
    if (OpexAirportFeederRecover(owner)) reason = "recover";
    else OPEX_CITY_FEEDER_CENTRE.recovered = month;
  }
  if (reason != null) {
    if (!(reason in st.shut)) st.shut.rawset(reason, 0);
    st.shut[reason]++;
    return;
  }
  if (st.todo == null) OpexAirTownShuttleList(owner);
  if (AIR_TOWN_SHUTTLE & 2) {
    OpexAirTownShuttleTowns(owner, begin, room, now, year, month);
    return;
  }
  while (st.todo.len() > 0)
    if (OpexAirTownShuttleServe(owner, st.todo.pop(), now, year, month)) break;
}

/* Bit 2. En 512x512 un tour de boucle dure une a trois semaines : une ville par tour laissait encore 17
 * a 66 bouts de ligne a servir apres dix ans (#550). Un tour en sert autant que le temps passe ailleurs
 * depuis le test precedent en paie, la derniere duree servant de prix ; la moitie du temps reste la
 * limite. Ce temps ne donne pas de credit a la construction (scale_pace.nut, bit 32) : l'une nourrirait
 * l'autre et les taches de la file attendraient. */
function OpexAirTownShuttleTowns(owner, begin, room, now, year, month)
{
  local st = OPEX_AIR_TOWN_SHUTTLE;
  while (st.todo.len() > 0)
    if (OpexAirTownShuttleServe(owner, st.todo.pop(), now, year, month) && st.end - begin + st.spent > room) break;
  st.end = AIController.GetTick();
  st.spent = st.end - begin;
  st.last = st.end;
  if ((SCALE_FIX & 32) && SCALE_BUILD != null) SCALE_BUILD.mark += st.spent;
}

/* ---- Accroches ---- */

function OpexRunOrchestratorTickShuttle()
{
  local result = this._runOrchestratorTickBeforeShuttle();
  OpexAirTownShuttleStep(this);
  return result;
}

/* Un seul vehicule par arret a l'ouverture : l'arret est presque vide (0 a 3 voyageurs en
 * mediane) et le second vehicule est souvent revendu le mois suivant, au prix d'un tiers du
 * temps de la ville. */
function OpexCityFeederCentreAddVehicleShuttle(owner, line, year, action, reason, mark)
{
  if (OPEX_AIR_TOWN_SHUTTLE.serving && action == "vehicle") return false;
  return OpexCityFeederCentreAddVehiclePreShuttle(owner, line, year, action, reason, mark);
}

/* Le releve quotidien d'une navette du centre ne sert qu'a prouver son transfert de l'annee
 * (OpexCityFeederMaintain) : une fois prouve, il ne change plus rien. */
function OpexCityFeederObserveServiceShuttle(line, now, owner)
{
  if (("centre" in line) && line.centre && ("cityStatsYear" in line)
      && line.cityStatsYear == AIDate.GetYear(now) && line.cityStatsTransfer
      && line.cityTransferObserved) return;
  OpexCityFeederObserveServicePreShuttle(line, now, owner);
}

/* Le billet d'un chantier manque attend que son arret soit vide pour le detruire. Quand une
 * navette vivante a repris la tuile, il attendrait toujours, et il ferme la passe du centre tous
 * les mois (40 mois sur la graine 723002 en 1970). L'arret n'est plus le sien. */
function OpexAirportFeederRecoverShuttle(owner)
{
  foreach (ticket in owner._lines) {
    if (ticket == null || !("purpose" in ticket) || ticket.purpose != "airport_feeder_recovery"
        || !("createdSourceStop" in ticket) || !ticket.createdSourceStop
        || !("sourceStopTile" in ticket)) continue;
    foreach (line in owner._lines) {
      if (line == null || !("purpose" in line) || line.purpose != "city_feeder"
          || line.scrapping || line.stationA != ticket.sourceStopTile) continue;
      ticket.createdSourceStop = false;
      OpexSaveProjectionDrop(owner, ticket);
      if (DECISION_LOG) OpexDecide("AIR_TOWN_SHUTTLE", "action=ticket line=" + ticket.lineId
          + " tile=" + ticket.sourceStopTile + " taken_by=" + line.lineId);
      break;
    }
  }
  return OpexAirportFeederRecoverBeforeShuttle(owner);
}

/* La revue mensuelle cherche la ligne aerienne de chaque navette dans toutes les lignes. Avec
 * des centaines de navettes, un index le temps de la revue rend les memes lignes. */
function OpexAirTownShuttleMaintain(owner, year)
{
  local index = {};
  foreach (line in owner._lines) {
    if (line == null || !("lineId" in line)) continue;
    if (line.lineId in index) index[line.lineId].append(line);
    else index.rawset(line.lineId, [line]);
  }
  OPEX_AIR_TOWN_SHUTTLE.index = index;
  local worked = false;
  try { worked = OpexAirTownShuttleDirectMaintain(owner, year); }
  catch (err) {
    OPEX_AIR_TOWN_SHUTTLE.index = null;
    throw err;
  }
  OPEX_AIR_TOWN_SHUTTLE.index = null;
  return worked;
}

function OpexAirTownShuttleLines(lines, id)
{
  local index = OPEX_AIR_TOWN_SHUTTLE.index;
  if (index == null) return lines;
  return (id in index) ? index[id] : [];
}

function OpexAirTownShuttleParent(lines, lineId, hub, cargo)
{
  return OpexAirTownShuttleDirectParent(OpexAirTownShuttleLines(lines, lineId), lineId, hub, cargo);
}

function OpexAirTownShuttleParentProfit(lines, id)
{
  return OpexAirTownShuttleDirectParentProfit(OpexAirTownShuttleLines(lines, id), id);
}

/* Pose au chargement, avant l'instance de l'IA. */
if ((AIR_TOWN_SHUTTLE & 1) != 0) {
  OpexAI._runOrchestratorTickBeforeShuttle <- OpexAI._runOrchestratorTick;
  OpexAI._runOrchestratorTick <- OpexRunOrchestratorTickShuttle;
  ::OpexCityFeederCentreAddVehiclePreShuttle <- OpexCityFeederCentreAddVehicle;
  ::OpexCityFeederCentreAddVehicle = OpexCityFeederCentreAddVehicleShuttle;
  ::OpexCityFeederObserveServicePreShuttle <- OpexCityFeederObserveService;
  ::OpexCityFeederObserveService = OpexCityFeederObserveServiceShuttle;
  ::OpexAirportFeederRecoverBeforeShuttle <- OpexAirportFeederRecover;
  ::OpexAirportFeederRecover = OpexAirportFeederRecoverShuttle;
  /* Le bit 16 d'ops_lean, charge avant, pose deja le meme index. */
  if ((OPS_LEAN & 16) == 0) {
    ::OpexAirTownShuttleDirectMaintain <- OpexCityFeederMaintain;
    ::OpexCityFeederMaintain = OpexAirTownShuttleMaintain;
    ::OpexAirTownShuttleDirectParent <- OpexCityFeederParent;
    ::OpexCityFeederParent = OpexAirTownShuttleParent;
    ::OpexAirTownShuttleDirectParentProfit <- OpexCityFeederParentProfit;
    ::OpexCityFeederParentProfit = OpexAirTownShuttleParentProfit;
  }
}
