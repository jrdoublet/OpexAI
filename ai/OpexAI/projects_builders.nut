// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* projects.nut charge ce module pour creer les projets a partir des candidats, de la flotte, de l'air et de l'eau. */

/* Nombre de vehicules ou de rames qu'un projet ajoute a la flotte. */
function OpexProjectVehicleCount(project)
{
  if (project == null) return 1;
  local mode = ("mode" in project) ? project.mode : "unknown";
  if (mode == "fleet") {
    if (("payload" in project) && project.payload != null && ("want" in project.payload)) {
      local w = project.payload.want;
      return w > 0 ? w : 1;
    }
    return 1;
  }
  if (mode == "road") {
    if (("selectedRoadVehicles" in project) && project.selectedRoadVehicles > 0) {
      return project.selectedRoadVehicles;
    }
    if (("payload" in project) && project.payload != null && ("trains" in project.payload) && project.payload.trains > 0) {
      return project.payload.trains;
    }
    return 1;
  }
  if (mode == "rail") {
    if (("payload" in project) && project.payload != null && ("trains" in project.payload) && project.payload.trains > 0) {
      return project.payload.trains;
    }
    return 1;
  }
  /* Air : le plan porte le nombre d'avions achetes (plan.planes, economie de la route). */
  if (mode == "air") {
    if (("payload" in project) && project.payload != null && ("planes" in project.payload) && project.payload.planes > 0) {
      return project.payload.planes;
    }
    return 1;
  }
  return 1;
}

/* Filtre de rentabilite des projets marginaux.
 * Ecarte un chantier marginal dont le profit par vehicule calibre est strictement
 * inferieur a la moyenne realisee par vehicule des lignes existantes du meme mode.
 * Un profit calibre non positif est ecarte d'abord, meme sans ligne mature du mode. Sinon,
 * sans lignes matures ou si le profit realise du mode est non positif, ne filtre rien. */
function OpexFloorScan(lines, project)
{
  if (project == null) return false;
  /* le test du profit calibre passe avant
   * celui des lignes matures. Calcule une fois : la fonction est pure. */
  local calibProfit = OpexCalibratedProfit(project);
  if (calibProfit <= 0) return true;
  if (lines == null) return false;
  local mode = ("mode" in project) ? project.mode : "unknown";
  local targetMode = mode;
  if (targetMode == "fleet") targetMode = "air";

  local totalProfit = 0;
  local totalVehs = 0;
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != targetMode) continue;
    if (!("vehCount" in line) || line.vehCount <= 0) continue;
    if (!("lastProfit" in line)) continue;
    totalProfit += line.lastProfit;
    totalVehs += line.vehCount;
  }
  if (totalVehs <= 0 || totalProfit <= 0) return false;

  local projVehs = OpexProjectVehicleCount(project);
  if (projVehs <= 0) projVehs = 1;

  local projProfitPerVeh = calibProfit.tofloat() / projVehs.tofloat();
  local modeProfitPerVeh = totalProfit.tofloat() / totalVehs.tofloat();

  return projProfitPerVeh < modeProfitPerVeh;
}

/* Les totaux progressent au fil de la passe. Les ajouts de lignes et les
 * changements de flotte actualisent le meme index jusqu'a la fin de la passe. */
function OpexProjectBelowMarginalFloor(lines, project)
{
  if (lines == null || project == null) return OpexFloorScan(lines, project);
  local pass = OPEX_FLOOR_PASS;
  if (pass == null || pass.lines != lines || pass.nextLine > lines.len()) {
    pass = { lines = lines, nextLine = 0, totals = {}, members = {} };
    OPEX_FLOOR_PASS = pass;
  }
  for (local i = pass.nextLine; i < lines.len(); i++) {
    local line = lines[i];
    if (line == null || !("mode" in line) || !("lastProfit" in line)) continue;
    local mode = line.mode;
    if (!(mode in pass.totals))
      pass.totals.rawset(mode, [{ mode = mode, vehCount = 0, lastProfit = 0 }]);
    local row = pass.totals[mode][0];
    if (line in pass.members) pass.members[line]++;
    else pass.members.rawset(line, 1);
    if (!("vehCount" in line) || line.vehCount <= 0) continue;
    row.vehCount += line.vehCount;
    row.lastProfit += line.lastProfit;
  }
  pass.nextLine = lines.len();
  local mode = ("mode" in project) ? project.mode : "unknown";
  if (mode == "fleet") mode = "air";
  return OpexFloorScan(mode in pass.totals ? pass.totals[mode] : null, project);
}

/* Meme schema comptable pour les lignes neuves et les
 * operations marginales. Le modele aerien applique deja son facteur k_R.
 * Celle des autres modes est corrigee dans OpexEstimProfit. */
function OpexEstimAttachProjectComponents(project, revenue, running, amort)
{
  if (project == null) return;
  local dR = revenue;
  if (project.mode != "air"
      && project.mode in ESTIM_K_R)
    dR = (revenue.tofloat() * (project.mode == "rail"
        ? OpexEstimRailRevenueFactor(("distance" in project) ? project.distance : 0)
        : ESTIM_K_R[project.mode])).tointeger();
  project.deltaR <- dR;
  project.deltaE <- running;
  project.deltaA <- amort;
  project.deltaC <- project.capital;
  project.deltaP <- dR - running - amort;
}

function OpexProjectFromCandidate(candidate)
{
  if (candidate == null || candidate.profitAnnual <= 0 || candidate.revenueAnnual <= 0 ||
      candidate.capital <= 0) return null;
  local mode = candidate.mode;
  local expectedOps = 0;
  if (mode == "rail") {
    /* Sur les longues distances, candidate.iterations peut prevoir 36 000 a 75 000 iterations,
     * mais le pathfinder reel est plafonne a HARD_ITERATION_CAP (5 000). Ne pas borner ici
     * surestime expectedOps d'un facteur 4 a 7 et penalise le rail dans opcodeScore. */
    local iters = candidate.iterations;
    if (iters > HARD_ITERATION_CAP) iters = HARD_ITERATION_CAP;
    expectedOps = iters * PROJECT_RAIL_OPS_PER_ITERATION
                + PROJECT_RAIL_TRANSACTION_OPS;
  } else if (mode == "road") {
    /* pricing_fix : ERREUR DE DIMENSION. `candidate.iterations` d'un candidat ROUTE vient
     * d'OpexRoadIterations(distance) -- ce n'est PAS un compte d'iterations d'A* rail, et le
     * multiplier par PROJECT_RAIL_OPS_PER_ITERATION (2 700 opcodes par iteration du pathfinder
     * RAIL) n'a aucun sens dimensionnel. Le commentaire d'en-tete de ce fichier dit d'ailleurs que
     * la partie plan est deja mesuree pendant la generation et que les constantes ne couvrent que
     * les commandes transactionnelles restantes : ce terme double-comptait donc une planification
     * deja payee, en la facturant au tarif d'un autre mode.
     * Consequence : opcodeScore route sous-estime, donc la route defavorisee au second tri. */
    expectedOps = PROJECT_ROAD_TRANSACTION_OPS;
  } else {
    return null;
  }
  local budgetCapital = candidate.capital;
  if (("immobilise" in candidate) && candidate.immobilise > 0) {
    budgetCapital += candidate.immobilise;
  }
  local scoreRevenue = candidate.revenueAnnual;
  local project = {
    mode = mode, kind = candidate.kind, cargo = candidate.cargo,
    src = candidate.src, dst = candidate.dst, payload = candidate,
    distance = candidate.distance, capital = candidate.capital,
    budgetCapital = budgetCapital, profitAnnual = candidate.profitAnnual,
    revenueAnnual = candidate.revenueAnnual, roi = candidate.roi,
    expectedOpcodes = expectedOps,
    budgetScore = OpexProjectScore(scoreRevenue, budgetCapital),
    opcodeScore = OpexProjectScore(scoreRevenue, expectedOps),
    planningOpcodes = 0,
    economicsDate = AIDate.GetCurrentDate(),
  };
  /* Pour le diagnostic, distinguer la demande brute, la borne appliquee au classement et la
   * cible retenue. Aucun de ces champs nouveaux n'entre dans un score ou un tri. */
  if (mode == "road") {
    project.vehiclesForVolume <- ("vehiclesForVolume" in candidate) ? candidate.vehiclesForVolume : candidate.trains;
    project.roadVehicleCap <- ("roadVehicleCap" in candidate) ? candidate.roadVehicleCap : candidate.trains;
    project.selectedRoadVehicles <- candidate.trains;
  }
  /* Conserver les composantes du preclassement uniquement pour les mesures. */
  project.turnoverBonus <- ("turnoverBonus" in candidate) ? candidate.turnoverBonus : 100;
  project.generationRatio <- ("ratio" in candidate) ? candidate.ratio : 0;
  OpexEstimAttachProjectComponents(project, candidate.revenueAnnual,
      candidate.runningAnnual, candidate.amortAnnual);
  return project;
}

/* L'achat d'un avion devient un projet en concurrence avec les lignes neuves au lieu
 * d'etre servi d'office avant elles (la tache air_fleet passait avant `projects` dans l'ordre de
 * service, main.nut:626-630, donc elle avait un droit de tirage sur la tresorerie).
 *
 * L'entree vient du MODE A BLANC de _resizeAirFleets : toutes les gardes de refus ont deja ete
 * franchies, y compris celle qui exige que l'equivalent d'un avion plein attende
 * reellement au sol. Il ne reste ici qu'a pricer la marge.
 *
 * Le projet porte sur l'ajout d'un seul avion (n -> n+1), evalue avant
 * publication avec la concurrence entre lignes voisines ou le modele physique seul. */
function OpexProjectFromFleet(entry)
{
  if (entry != null && ("crashEngine" in entry)) {
    local line = entry.line;
    local capital = entry.planePrice;
    return { mode = "fleet", kind = "fleet", cargo = line.cargo, src = line.stationA,
        dst = line.stationB, payload = entry, distance = 0, capital = capital,
        budgetCapital = capital, profitAnnual = entry.profit, revenueAnnual = entry.revenue,
        profitIsObserved = true, roi = OpexProjectScore(entry.profit, capital),
        expectedOpcodes = PROJECT_ROAD_TRANSACTION_OPS, planningOpcodes = 0,
        budgetScore = OpexProjectScore(entry.revenue, capital),
        opcodeScore = OpexProjectScore(entry.revenue, PROJECT_ROAD_TRANSACTION_OPS),
        economicsDate = AIDate.GetCurrentDate() };
  }
  if (OpexEstimFleetStepCurrent(entry))
    return OpexEstimProjectFromFleet(entry);
  if (entry == null || entry.want != 1 || entry.planePrice <= 0) return null;
  local line = entry.line;
  local have = ("vehCount" in line && line.vehCount > 0) ? line.vehCount
             : (("vehicles" in line) ? line.vehicles.len() : 0);
  if (have < 1 || !("marginalFleetSize" in entry) || entry.marginalFleetSize != have
      || !("marginalAirProfit" in entry) || !("marginalRevenueGain" in entry)
      || !("marginalRunningCost" in entry) || !("marginalAmortization" in entry)
      || !("marginalAircraftEngine" in entry) || !("marginalAirSource" in entry)
      || entry.marginalAirProfit != entry.marginalRevenueGain - entry.marginalRunningCost - entry.marginalAmortization
      || entry.marginalAirProfit <= 0 || entry.marginalRevenueGain <= 0) return null;
  local profit = entry.marginalAirProfit;
  local revenue = entry.marginalRevenueGain;

  local capital = entry.planePrice * entry.want;
  /* Un achat d'avion ne coute aucune planification : ni pathfinder, ni sondage de site. Seules
   * les commandes transactionnelles restent, d'ou un opcodeScore structurellement tres favorable
   * -- c'est exact, et c'est precisement ce que l'arbitrage doit pouvoir voir. */
  local expectedOps = PROJECT_ROAD_TRANSACTION_OPS;
  local project = {
    mode = "fleet", kind = "fleet", cargo = line.cargo,
    src = line.stationA, dst = ("stationB" in line) ? line.stationB : line.stationA,
    payload = entry, distance = 0, capital = capital,
    budgetCapital = capital, profitAnnual = profit, revenueAnnual = revenue,
    /* Provenance temporaire du profit. Le modele aerien integre deja son propre
     * facteur de realisation et OpexRealizationAdjustedProfit ne le reapplique pas. */
    profitIsObserved = false,
    roi = capital > 0 ? (profit * 1000) / capital : 0,
    expectedOpcodes = expectedOps,
    budgetScore = OpexProjectScore(revenue, capital),
    opcodeScore = OpexProjectScore(revenue, expectedOps),
    planningOpcodes = 0,
    /* Date de mise en cache des donnees economiques, pour le diagnostic. */
    economicsDate = AIDate.GetCurrentDate(),
  };
  project.marginalAirSource <- entry.marginalAirSource;
  project.modeledProfitPerPlane <- profit;
  project.hasModeledNetMargin <- true;
  project.deltaR <- revenue;
  project.deltaE <- entry.marginalRunningCost;
  project.deltaA <- entry.marginalAmortization;
  project.deltaC <- capital;
  project.deltaP <- profit;
  return project;
}

/* Le renfort conserve l'effet physique de l'achat d'un avion (n -> n+1),
 * recompose sa recette au facteur commun, puis retire exploitation/amortissement.
 * Un palier devenu perime apres un achat ne peut pas etre rejoue sans nouveau
 * calcul du modele aerien. Attendre alors le prochain chantier physique. */
function OpexEstimFleetStepCurrent(entry)
{
  if (entry == null || entry.line == null) return false;
  local line = entry.line;
  local have = ("vehCount" in line) ? line.vehCount
      : (("vehicles" in line) && line.vehicles != null ? line.vehicles.len() : 0);
  return have > 0 && entry.want == 1 && ("marginalFleetSize" in entry)
      && entry.marginalFleetSize == have && ("marginalAirProfit" in entry)
      && ("marginalAirSource" in entry) && entry.marginalAirSource == "air_trip_model"
      && ("estimMarginalRawRevenue" in line)
      && ("estimMarginalBaseVehicles" in line) && line.estimMarginalBaseVehicles == have;
}

function OpexEstimProjectFromFleet(entry)
{
  if (entry == null || entry.line == null || entry.want != 1 || entry.planePrice <= 0) return null;
  local line = entry.line;
  local have = ("vehCount" in line) ? line.vehCount
      : (("vehicles" in line) && line.vehicles != null ? line.vehicles.len() : 0);
  if (have <= 0 || !("estimMarginalRawRevenue" in line)
      || !("estimMarginalRunning" in line) || !("estimMarginalAmort" in line)
      || !("estimMarginalBaseVehicles" in line)
      || line.estimMarginalBaseVehicles != have) return null;
  /* Le calcul porte sur un seul passage de n a n+1 avions. Ne pas extrapoler la
   * marge de ce palier a plusieurs avions, car demande et cannibalisation
   * changent a chaque achat. Le prochain palier sera reevalue apres l'achat. */
  local tranche = clone entry;
  tranche.want = 1;
  local dR = entry.marginalRevenueGain;
  local dE = entry.marginalRunningCost;
  local dA = entry.marginalAmortization;
  local dC = entry.planePrice;
  local dP = dR - dE - dA;
  if (dR <= 0 || dP <= 0 || dC <= 0) return null;
  return {
    mode = "fleet", kind = "fleet", cargo = line.cargo,
    src = line.stationA, dst = ("stationB" in line) ? line.stationB : line.stationA,
    payload = tranche, distance = 0, capital = dC, budgetCapital = dC,
    deltaR = dR, deltaE = dE, deltaA = dA, deltaC = dC, deltaP = dP,
    revenueAnnual = dR, profitAnnual = dP, estimMarginalModeled = true,
    hasModeledNetMargin = true, marginalAirSource = entry.marginalAirSource,
    modeledProfitPerPlane = dP,
    roi = (dP * 1000) / dC, expectedOpcodes = PROJECT_ROAD_TRANSACTION_OPS,
    budgetScore = OpexProjectScore(dR, dC),
    opcodeScore = OpexProjectScore(dR, PROJECT_ROAD_TRANSACTION_OPS),
    planningOpcodes = 0, economicsDate = AIDate.GetCurrentDate(),
  };
}

function OpexProjectFromAir(catalog, plan, planningOps)
{
  if (plan == null || !("economics" in plan)) return null;
  local economics = plan.economics;
  local decisionEconomics = (("decisionEconomics" in plan)
      && plan.decisionEconomics != null) ? plan.decisionEconomics : economics;
  if (economics.profitAnnual <= 0 || economics.revenueAnnual <= 0 ||
      economics.capital <= 0) return null;
  if (decisionEconomics.profitAnnual <= 0 || decisionEconomics.revenueAnnual <= 0 ||
      decisionEconomics.capital <= 0) return null;
  local budgetCapital = economics.capital;
  if (("immobilise" in economics) && economics.immobilise > 0) {
    budgetCapital += economics.immobilise;
  }
  local decisionBudgetCapital = decisionEconomics.capital;
  if (("immobilise" in decisionEconomics) && decisionEconomics.immobilise > 0) {
    decisionBudgetCapital += decisionEconomics.immobilise;
  }
  /* La decouverte a deja ete payee pendant l'etape projets. La contrainte d'execution ne porte
   * que sur les opcodes encore necessaires pour construire le projet. */
  local expectedOps = PROJECT_AIR_TRANSACTION_OPS;
  local project = {
    mode = "air", kind = "pax", cargo = catalog.paxCargo,
    src = plan.siteA.town.tile, dst = plan.siteB.town.tile, payload = plan,
    distance = plan.distance, capital = economics.capital,
    budgetCapital = budgetCapital, decisionFinanceCapital = decisionBudgetCapital,
    decisionConstructionCapital = decisionEconomics.capital,
    profitAnnual = decisionEconomics.profitAnnual,
    revenueAnnual = decisionEconomics.revenueAnnual, roi = decisionEconomics.roi,
    expectedOpcodes = expectedOps,
    budgetScore = OpexProjectScore(decisionEconomics.revenueAnnual, decisionBudgetCapital),
    opcodeScore = OpexProjectScore(decisionEconomics.revenueAnnual, expectedOps),
    planningOpcodes = planningOps,
    economicsDate = AIDate.GetCurrentDate(),
  };
  OpexEstimAttachProjectComponents(project, decisionEconomics.revenueAnnual,
      decisionEconomics.runningAnnual, decisionEconomics.amortAnnual);
  return project;
}

function OpexProjectFromWater(catalog, plan, planningOps)
{
  if (plan == null || !("economics" in plan)) return null;
  local economics = plan.economics;
  if (economics.profitAnnual <= 0 || economics.revenueAnnual <= 0 ||
      economics.capital <= 0) return null;
  local budgetCapital = economics.capital;
  if (("immobilise" in economics) && economics.immobilise > 0) {
    budgetCapital += economics.immobilise;
  }
  local expectedOps = PROJECT_WATER_TRANSACTION_OPS;
  local project = {
    mode = "water", kind = "pax", cargo = catalog.paxCargo,
    src = plan.siteA.town.tile, dst = plan.siteB.town.tile, payload = plan,
    distance = plan.distance, capital = economics.capital,
    budgetCapital = budgetCapital, profitAnnual = economics.profitAnnual,
    revenueAnnual = economics.revenueAnnual, roi = economics.roi,
    expectedOpcodes = expectedOps,
    budgetScore = OpexProjectScore(economics.revenueAnnual, budgetCapital),
    opcodeScore = OpexProjectScore(economics.revenueAnnual, expectedOps),
    planningOpcodes = planningOps,
    /* L'eau est recyclee par OpexIncrementalUpdateProjects : dater son economie
     * permet de mesurer 06.11 au meme titre que rail/route. */
    economicsDate = AIDate.GetCurrentDate(),
  };
  OpexEstimAttachProjectComponents(project, economics.revenueAnnual,
      economics.runningAnnual, economics.amortAnnual);
  return project;
}

/* portfolio_v2 : garde TOUTES les alternatives modales d'un couple origine/destination au lieu
 * d'en elire une avant le test de capital. Une bonne rentabilite ne garantit pas l'achat.
 * OpexProjectModeBetter classe sur `roi`, un RATIO -- une ligne rail a 900 kGBP (roi 180) bat une
 * route a 45 kGBP (roi 170) sur le meme couple, puis echoue au test de capital, et le couple ne
 * rapporte alors RIEN alors qu'une alternative financable existait. */
function OpexProjectRememberAll(winners, project, stats)
{
  if (project == null) return;
  stats.modeCandidates++;
  local key = OpexProjectKeyFor(project);
  if (!(key in winners)) {
    winners.rawset(key, [project]);
    return;
  }
  stats.modeAlternatives++;
  winners[key].push(project);
}
