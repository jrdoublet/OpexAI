// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Sonde du vecteur de tension et controles communs des ressources.
 *
 * La sonde rapporte, pour chaque projet deja classe, cout / (disponible - engagements + flux * tau).
 * OpexModeAllowedByGame et OpexModeVehicleRoom participent aussi aux decisions hors sonde.
 *
 * Trois regles de conception, chacune tranchee par une mesure au dossier :
 *   - tau est ENDOGENE : l'horizon d'amortissement de l'action elle-meme, jamais un horizon
 *     de confort choisi a la main ;
 *   - les engagements sont MESURES : entretien mensuel reellement du, pas le compte de resultat
 *     du trimestre -- lequel contient les CHANTIERS, donc ferait reagir la tension a la
 *     construction passee au lieu des obligations a venir ;
 *   - le flux reste SIGNE : une ressource qui SE VIDE est la plus contraignante de toutes, et
 *     c'est tout l'interet du temps-avant-epuisement. Un denominateur nul ou negatif produit la
 *     sentinelle entiere TENSION_INFINITE, si le denominateur est mesure. Une grandeur sans
 *     mesure porte measured=false et tension="na" ; elle ne peut pas etre dominante.
 *
 * Cout d'opcodes : tout ce qui ne depend pas du projet est calcule UNE fois par cycle dans
 * OpexTensionContext. La sonde mesure les opcodes ; elle ne doit pas les gaspiller par un
 * parcours de flotte repete a chaque projet.
 */

const TENSION_INFINITE = -1;

/* Contexte branche uniquement quand tension_probe vaut 1. Le logger historique reste ainsi
 * litteralement celui d'avant sur le chemin par defaut. */
TENSION_BUDGET <- null;
TENSION_SAMPLE_DATE <- null;
TENSION_SAMPLE_TICK <- 0;
TENSION_TICKS_PER_DAY <- 0.0;

function OpexTensionEnable(budget)
{
  TENSION_BUDGET = budget;
  TENSION_SAMPLE_DATE = AIDate.GetCurrentDate();
  TENSION_SAMPLE_TICK = AIController.GetTick();
  TENSION_TICKS_PER_DAY = 0.0;
  ::OpexLogPortfolioRank = OpexLogPortfolioRankWithTension;
}

/* Mesure le debit de la VM par mois de jeu sans supposer 74 ticks par jour. La longueur de
 * l'annee courante vient elle aussi de l'API de date. Avant un jour ecoule, ou apres un retour
 * en arriere de date/tick, le debit est non mesure (null), sans valeur de repli. */
function OpexTensionOpcodeFlowPerMonth()
{
  local date = AIDate.GetCurrentDate();
  local tick = AIController.GetTick();
  if (TENSION_SAMPLE_DATE == null || date < TENSION_SAMPLE_DATE || tick < TENSION_SAMPLE_TICK) {
    TENSION_SAMPLE_DATE = date;
    TENSION_SAMPLE_TICK = tick;
    TENSION_TICKS_PER_DAY = 0.0;
    return null;
  }
  if (date == TENSION_SAMPLE_DATE) return null;

  local elapsedDays = date - TENSION_SAMPLE_DATE;
  local elapsedTicks = tick - TENSION_SAMPLE_TICK;
  TENSION_TICKS_PER_DAY = elapsedTicks.tofloat() / elapsedDays;
  local year = AIDate.GetYear(date);
  local yearDays = AIDate.GetDate(year + 1, 1, 1) - AIDate.GetDate(year, 1, 1);
  return (OPS_PER_TICK.tofloat() * TENSION_TICKS_PER_DAY * yearDays) / 12.0;
}

function OpexTensionModeKey(mode)
{
  if (mode == "rail" || mode == "road" || mode == "air" || mode == "water") return mode;
  if (mode == "fleet") return "air";
  return null;
}

function OpexTensionVehicleSetting(mode)
{
  if (mode == "rail") return "vehicle.max_trains";
  if (mode == "road") return "vehicle.max_roadveh";
  if (mode == "air") return "vehicle.max_aircraft";
  if (mode == "water") return "vehicle.max_ships";
  return null;
}

/* Un mode n'est jouable que si la partie ne l'interdit pas aux IA
 * (ScriptGameSettings::IsDisabledVehicleType, reglages ai.ai_disable_veh_*,
 * script_gamesettings.cpp:49-55) et si son plafond de vehicules n'est pas nul. */
function OpexModeAllowedByGame(mode)
{
  local type = OpexScarcityModeVehicleType(mode);
  if (type < 0) return true;
  if (AIGameSettings.IsDisabledVehicleType(type)) return false;
  local setting = OpexTensionVehicleSetting(mode);
  if (setting != null && AIGameSettings.IsValid(setting) && AIGameSettings.GetValue(setting) <= 0) return false;
  return true;
}

/* Reste-t-il de quoi mettre `planned` vehicules de plus sous le plafond du mode ?
 * Sinon l'infrastructure resterait vide (defaut reproche a LuDiAI sur tipsyfox). */
function OpexModeVehicleRoom(mode, planned)
{
  local type = OpexScarcityModeVehicleType(mode);
  local setting = OpexTensionVehicleSetting(mode == "fleet" ? "air" : mode);
  if (type < 0 || setting == null || !AIGameSettings.IsValid(setting)) return true;
  return AIGroup.GetNumVehicles(AIGroup.GROUP_ALL, type) + planned <= AIGameSettings.GetValue(setting);
}

/* UN SEUL parcours de la flotte par cycle : il rend a la fois les effectifs par type et le cout
 * de fonctionnement. GetRunningCost est annuel (verifie dans script_engine.hpp : "per
 * economy-year"), d'ou la division par 12. */
function OpexTensionFleetScan()
{
  local scan = { rail = 0, road = 0, air = 0, water = 0, runningAnnual = 0 };
  local vehicles = AIVehicleList();
  vehicles.Valuate(AIVehicle.GetRunningCost);
  for (local v = vehicles.Begin(); !vehicles.IsEnd(); v = vehicles.Next()) {
    scan.runningAnnual += vehicles.GetValue(v);
    local type = AIVehicle.GetVehicleType(v);
    if (type == AIVehicle.VT_RAIL) scan.rail++;
    else if (type == AIVehicle.VT_ROAD) scan.road++;
    else if (type == AIVehicle.VT_AIR) scan.air++;
    else if (type == AIVehicle.VT_WATER) scan.water++;
  }
  return scan;
}

/* Entretien d'infrastructure mensuel, deja mensuel cote API (script_infrastructure.hpp). La
 * doc precise qu'INFRASTRUCTURE_RAIL et _ROAD rendent le total TOUS TYPES confondus : six appels
 * suffisent donc, sans interroger chaque type de rail ou de route. */
function OpexTensionInfraMonthly(company)
{
  if (AIGameSettings.IsValid("economy.infrastructure_maintenance")
      && AIGameSettings.GetValue("economy.infrastructure_maintenance") == 0) return 0;
  local total = 0;
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_RAIL);
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_SIGNALS);
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_ROAD);
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_CANAL);
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_STATION);
  total += AIInfrastructure.GetMonthlyInfrastructureCosts(company, AIInfrastructure.INFRASTRUCTURE_AIRPORT);
  return total;
}

/* Tout ce qui NE DEPEND PAS du projet, calcule une seule fois par cycle de portefeuille. */
function OpexTensionContext(projects)
{
  local company = AICompany.COMPANY_SELF;
  local scan = OpexTensionFleetScan();
  local infraMonthly = OpexTensionInfraMonthly(company);

  /* Engagements = ce qu'on DOIT le mois prochain quoi qu'il arrive : fonctionnement de la flotte
   * plus entretien d'infrastructure. Surtout PAS les depenses du trimestre, qui contiennent les
   * chantiers : la tension refleterait alors ce qu'on vient de batir, pas ce qu'on doit. */
  local commitments = (scan.runningAnnual / 12) + infraMonthly;

  /* Flux net mensuel, lu sur le dernier trimestre CLOS (CURRENT_QUARTER = 0, donc 1 est le
   * precedent -- verifie dans script_company.hpp:26). Les depenses sont deja signees negatives
   * en 15.3. Les engagements ne sont PAS rededuits du flux : ils y sont deja. */
  local lastQuarter = AICompany.CURRENT_QUARTER + 1;
  local income = AICompany.GetQuarterlyIncome(company, lastQuarter);
  local expenses = AICompany.GetQuarterlyExpenses(company, lastQuarter);
  local monthlyNet = (income.tofloat() + expenses) / 3.0;

  /* Foncier : additionner les compteurs d'origines effectivement publies par les viviers
   * actifs, sans remplacer une statistique absente par zero. Seul le rail classique les
   * publie (candidates.nut:1987-1996) ; les plans air/eau et le vivier route n'en ont pas.
   * OpexEmptyRailCandidates (projects.nut:62-74) contient des zeros de structure meme lorsque
   * le rail est coupe, differe pour l'avion ou examine par tranches. Ces zeros ne sont pas des mesures.
   * La recherche par tranches remplit candidates/best/all sans renseigner les statistiques.
   * Les compteurs sont des totaux de viviers, pas une union de sites entre modes. */
  local limits = { rail = null, road = null, air = null, water = null };
  local originsFree = null;
  local originsServed = 0;
  local pairsTotal = 0;
  local separationRejected = 0;
  local pool = { rail = 0, road = 0, air = 0, water = 0 };
  foreach (mode, _unused in limits) {
    local key = OpexTensionVehicleSetting(mode);
    if (key != null && AIGameSettings.IsValid(key)) limits[mode] = AIGameSettings.GetValue(key);
    if (projects == null || !(mode in projects) || projects[mode] == null) continue;
    local vivier = projects[mode];
    if ("candidates" in vivier) pool[mode] = vivier.candidates.len();
    local active = (mode == "rail" && MODE_RAIL) || (mode == "road" && MODE_ROAD)
                || (mode == "air" && MODE_AIR) || (mode == "water" && MODE_WATER);
    if (!active || (mode != "air" && MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE)) continue;
    if (mode == "rail" && CANDIDATE_SLICES_MODE > 0) continue;
    if (!("stats" in vivier) || vivier.stats == null) continue;
    local st = vivier.stats;
    if (("townsUnserved" in st) && st.townsUnserved != null) {
      if (originsFree == null) originsFree = 0;
      originsFree += st.townsUnserved;
    }
    if (("industriesUnserved" in st) && st.industriesUnserved != null) {
      if (originsFree == null) originsFree = 0;
      originsFree += st.industriesUnserved;
    }
    if (("townsServed" in st) && st.townsServed != null) originsServed += st.townsServed;
    if (("industriesServed" in st) && st.industriesServed != null) originsServed += st.industriesServed;
    if (("pairsTotal" in st) && st.pairsTotal != null) pairsTotal += st.pairsTotal;
    if (("pairsOriginServed" in st) && st.pairsOriginServed != null) separationRejected += st.pairsOriginServed;
  }
  if (projects != null) {
    if (("airPlans" in projects) && projects.airPlans != null) pool.air = projects.airPlans.len();
    if (("waterPlans" in projects) && projects.waterPlans != null) pool.water = projects.waterPlans.len();
  }

  return {
    moneyAvailable = AICompany.GetBankBalance(company)
                     + (AICompany.GetMaxLoanAmount() - AICompany.GetLoanAmount()),
    moneyCommitments = commitments, moneyFlow = monthlyNet,
    fleet = scan, limits = limits,
    originsFree = originsFree, originsServed = originsServed,
    pairsTotal = pairsTotal, separationRejected = separationRejected, pool = pool,
    opcodeFlow = OpexTensionOpcodeFlowPerMonth(),
  };
}

function OpexTensionProjectVehicleCount(project)
{
  if (!("payload" in project) || project.payload == null) return 0;
  local payload = project.payload;
  if (project.mode == "fleet") {
    return ("want" in payload) ? payload.want : 1;
  }
  if (project.mode == "rail" || project.mode == "road") {
    return ("trains" in payload) ? payload.trains : 0;
  }
  if (project.mode == "air") {
    if ("planes" in payload) return payload.planes;
    if (("economics" in payload) && payload.economics != null
        && ("planes" in payload.economics)) return payload.economics.planes;
    return 0;
  }
  if (project.mode == "water") {
    if (("economics" in payload) && payload.economics != null
        && ("ship" in payload.economics) && payload.economics.ship != null) return 1;
  }
  return 0;
}

/* Nombre d'origines LIBRES reellement consommees par le projet. La ressource
 * fonciere mesure des origines, pas un nombre uniforme d'extremites : une flotte
 * ne prend aucun site, un raccordement n'en prend qu'un et un plan aerien peut
 * reutiliser zero, un ou deux aeroports. Centraliser ce calcul evite que le score
 * continu et le cout reduit divergent a nouveau. */
function OpexTensionProjectOriginCount(project)
{
  if (project == null || project.mode == "fleet") return 0;
  if (!("payload" in project) || project.payload == null) return 2;
  local payload = project.payload;

  if (project.mode == "air") {
    local origins = 2;
    if (("reuseA" in payload) && payload.reuseA) origins--;
    if (("reuseB" in payload) && payload.reuseB) origins--;
    return origins;
  }

  if ((project.mode == "rail" || project.mode == "road")
      && ("originServed" in payload) && payload.originServed) {
    return 1;
  }
  return 2;
}

function OpexTensionEntry(resource, cost, available, commitments, flow, tau)
{
  local measured = cost != null && available != null && commitments != null && flow != null && tau != null;
  local tension = "na";
  if (measured) {
    local denominator = available.tofloat() - commitments.tofloat() + flow.tofloat() * tau;
    tension = denominator <= 0 ? TENSION_INFINITE : cost.tofloat() / denominator;
  }
  return {
    resource = resource, measured = measured, tension = tension, cost = cost, available = available,
    commitments = commitments, flow = flow, tau = tau,
  };
}

function OpexTensionGreater(left, right)
{
  if (!left.measured) return false;
  if (!right.measured) return true;
  if (left.tension == TENSION_INFINITE) return right.tension != TENSION_INFINITE;
  if (right.tension == TENSION_INFINITE) return false;
  return left.tension > right.tension;
}

/* Rend les quatre tensions, la ressource dominante et l'ecart relatif (premiere - seconde) /
 * premiere, parmi les seules grandeurs mesurees. Une seule tension infinie donne l'ecart limite
 * 1 ; deux tensions infinies donnent un ecart nul. Sans deux mesures, l'ecart est "na".
 * tau est exprime en MOIS pour les quatre lignes. */
function OpexTensionVector(project, ctx)
{
  /* tau endogene. Garde explicite : profitAnnual <= 0 est deja ecarte a la creation des projets
   * de candidat (projects.nut, "profitAnnual <= 0 -> null"), mais rien ne le garantit pour tous
   * les modes, et une division par zero ici ferait mourir la sonde -- pas le classement. */
  local cap = ("budgetCapital" in project && project.budgetCapital > 0) ? project.budgetCapital : project.capital;
  local tau = 0.0;
  if (("profitAnnual" in project) && project.profitAnnual > 0) {
    tau = (cap.tofloat() * 12.0) / project.profitAnnual;
  }

  local mode = OpexTensionModeKey(project.mode);
  local fleet = (mode != null && (mode in ctx.fleet)) ? ctx.fleet[mode] : null;
  local limit = (mode != null && (mode in ctx.limits)) ? ctx.limits[mode] : null;
  local slots = fleet != null && limit != null ? limit - fleet : null;

  local vector = [
    OpexTensionEntry("argent", cap, ctx.moneyAvailable,
                     ctx.moneyCommitments, ctx.moneyFlow, tau),
    OpexTensionEntry("slots_vehicules", OpexTensionProjectVehicleCount(project),
                     slots, 0, 0, tau),
    /* Opcodes : debit mensuel de la VM. Contrairement a l'argent, les opcodes ne se stockent pas
     * sur 25 mois : un pathfinder lourd bloque la VM immediatement sur le mois courant (tau = 1). */
    OpexTensionEntry("opcodes", ("expectedOpcodes" in project) ? project.expectedOpcodes : null,
                     0, 0, ctx.opcodeFlow, 1.0),
    /* Une liaison neuve consomme DEUX origines, une a chaque bout : c'est ce qu'elle retire du
     * stock, et c'est pour ca que le cout n'est pas 1. Le flux est nul -- une origine ne se
     * libere que si une ligne meurt, ce que la fondation de villes ne compense pas au mois. */
    OpexTensionEntry("foncier", OpexTensionProjectOriginCount(project),
                     ctx.originsFree, 0, 0, tau),
  ];

  local first = null;
  local second = null;
  foreach (entry in vector) {
    if (!entry.measured) continue;
    if (first == null || OpexTensionGreater(entry, first)) {
      second = first;
      first = entry;
    } else if (second == null || OpexTensionGreater(entry, second)) {
      second = entry;
    }
  }

  local gap = "na";
  if (first != null && second != null) {
    gap = 0.0;
    if (first.tension == TENSION_INFINITE) {
      if (second.tension != TENSION_INFINITE) gap = 1.0;
    } else if (first.tension > 0) {
      gap = (first.tension - second.tension) / first.tension;
    }
  }
  return { vector = vector, dominant = first != null ? first.resource : "na", gapRelative = gap };
}
