// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Extrait de projects.nut (R14) : slots early/defensifs, C121/C122 et selection financable. Requis depuis projects.nut. */

/* Diagnostic R1/R3, jamais un reglage de politique. Le harnais active uniquement
 * cette constante dans une COPIE test-only identifiee et hachee. Etat transitoire,
 * non persiste : les identites doivent etre namespacees par flux/phase au lecteur. */
const SELECT_TRACE_TEST_ONLY = 0;
SELECT_TRACE_SEQ <- 0;
SELECT_TRACE_PASS <- 0;

/* C121 autopsie causale : sonde compile-time uniquement, jamais un reglage de
 * politique. Elle serialise exclusivement l'etat deja calcule par le selecteur ;
 * pas de second tri, pas de nouveau modele economique, pas de scan de carte. */
const OPEX_AIR_AUTOPSY_TEST_ONLY = 0;
OPEX_AIR_AUTOPSY_SELECT_SEQ <- 0;
OPEX_AIR_AUTOPSY_DONE <- false;

function OpexSelectTraceLog(fields)
{
  if (!SELECT_TRACE_TEST_ONLY) return;
  OpexDiagLog("R1R3 test_only=1 date=" + AIDate.GetCurrentDate()
      + " tick=" + AIController.GetTick() + " " + fields);
}

function OpexAirAutopsyLog(kind, fields)
{
  if (!OPEX_AIR_AUTOPSY_TEST_ONLY) return;
  local date = AIDate.GetCurrentDate();
  OpexDiagLog("C121_AUTOPSY kind=" + kind + " date=" + date
      + " y=" + AIDate.GetYear(date) + " m=" + AIDate.GetMonth(date)
      + " d=" + AIDate.GetDayOfMonth(date) + " tick=" + AIController.GetTick()
      + " " + fields);
}

function OpexProjectIsAirRelated(project)
{
  if (project == null || !("mode" in project)) return false;
  if (project.mode == "air") return true;
  if (project.mode != "fleet" || !("payload" in project) || project.payload == null
      || !("line" in project.payload) || project.payload.line == null) return false;
  local line = project.payload.line;
  return ("mode" in line) && line.mode == "air";
}

function OpexAirAutopsyProjectFields(project, rank, seq)
{
  if (project == null || !("mode" in project)) return "seq=" + seq + " rank=" + rank + " mode=unknown";
  local mode = project.mode;
  local fields = "seq=" + seq + " rank=" + rank + " mode=" + mode
      + " key=" + OpexProjectAttemptKey(project)
      + " profit=" + (("profitAnnual" in project) ? project.profitAnnual : 0)
      + " revenue=" + (("revenueAnnual" in project) ? project.revenueAnnual : 0)
      + " finance=" + OpexProjectFinanceCapital(project)
      + " decision_finance=" + (("decisionFinanceCapital" in project) ? project.decisionFinanceCapital : -1)
      + " portfolio_finance=" + (("portfolioDecisionFinanceCapital" in project) ? project.portfolioDecisionFinanceCapital : -1)
      + " portfolio_profit=" + (("portfolioProfitAnnual" in project) ? project.portfolioProfitAnnual : -1)
      + " fund_score=" + (("fundScore" in project) ? project.fundScore : 0)
      + " early_bonus=" + (("earlySlotBonusPct" in project) ? project.earlySlotBonusPct : 0)
      + " defensive_comp=" + (("defensiveCompetitorClaims" in project) ? project.defensiveCompetitorClaims : 0)
      + " defensive_own=" + (("defensiveOwnClaims" in project) ? project.defensiveOwnClaims : 0)
      + " defensive_new=" + (("defensiveNewTownClaims" in project) ? project.defensiveNewTownClaims : 0);

  if (mode == "air" && ("payload" in project) && project.payload != null) {
    local plan = project.payload;
    local econ = ("economics" in plan) ? plan.economics : null;
    local dec = ("decisionEconomics" in plan) ? plan.decisionEconomics : null;
    local port = ("portfolioEconomics" in plan) ? plan.portfolioEconomics : null;
    local demand = ("c121Demand" in plan) ? plan.c121Demand : null;
    local townA = ("siteA" in plan && plan.siteA != null && "town" in plan.siteA
        && plan.siteA.town != null && "id" in plan.siteA.town) ? plan.siteA.town.id : -1;
    local townB = ("siteB" in plan && plan.siteB != null && "town" in plan.siteB
        && plan.siteB.town != null && "id" in plan.siteB.town) ? plan.siteB.town.id : -1;
    fields += " arm=" + (("arm" in plan) ? plan.arm : "unknown")
        + " town_a=" + townA + " town_b=" + townB
        + " distance=" + (("distance" in plan) ? plan.distance : (("distance" in project) ? project.distance : -1))
        + " monthly_pax=" + (("monthlyPax" in plan) ? plan.monthlyPax : -1)
        + " demand_pax_a=" + (demand != null && ("paxA" in demand) ? demand.paxA : -1)
        + " demand_pax_b=" + (demand != null && ("paxB" in demand) ? demand.paxB : -1)
        + " demand_mail_a=" + (demand != null && ("mailA" in demand) ? demand.mailA : -1)
        + " demand_mail_b=" + (demand != null && ("mailB" in demand) ? demand.mailB : -1)
        + " econ_profit=" + (econ != null && ("profitAnnual" in econ) ? econ.profitAnnual : -1)
        + " econ_capital=" + (econ != null && ("capital" in econ) ? econ.capital : -1)
        + " econ_planes=" + (econ != null && ("planes" in econ) ? econ.planes : -1)
        + " decision_profit=" + (dec != null && ("profitAnnual" in dec) ? dec.profitAnnual : -1)
        + " decision_capital=" + (dec != null && ("capital" in dec) ? dec.capital : -1)
        + " decision_planes=" + (dec != null && ("planes" in dec) ? dec.planes : -1)
        + " portfolio_econ_profit=" + (port != null && ("profitAnnual" in port) ? port.profitAnnual : -1)
        + " portfolio_econ_capital=" + (port != null && ("capital" in port) ? port.capital : -1)
        + " target_planes=" + (("targetPlanes" in plan) ? plan.targetPlanes : -1)
        + " plane_price=" + (("plane" in plan) && plan.plane != null && ("price" in plan.plane) ? plan.plane.price : -1)
        + " airport_price=" + (("airport" in plan) && plan.airport != null && ("price" in plan.airport) ? plan.airport.price : -1)
        + " reuse_a=" + ((("reuseA" in plan) && plan.reuseA) ? 1 : 0)
        + " reuse_b=" + ((("reuseB" in plan) && plan.reuseB) ? 1 : 0)
        + " defensive_town_a=" + (("defensiveSlotTownA" in project) ? project.defensiveSlotTownA : -1)
        + " defensive_town_b=" + (("defensiveSlotTownB" in project) ? project.defensiveSlotTownB : -1);
  } else if (mode == "fleet" && OpexProjectIsAirRelated(project)) {
    local entry = project.payload;
    local line = entry.line;
    fields += " line=" + (("lineId" in line) ? line.lineId : -1)
        + " want=" + (("want" in entry) ? entry.want : -1)
        + " have=" + (("vehCount" in line) ? line.vehCount : (("vehicles" in line) ? line.vehicles.len() : -1))
        + " target_planes=" + (("targetAirPlanes" in line) ? line.targetAirPlanes : -1)
        + " marginal_samples=" + (("c121MarginalSamples" in line) ? line.c121MarginalSamples : -1)
        + " marginal_profit=" + (("c121MarginalProfit" in line) ? line.c121MarginalProfit : -1)
        + " marginal_revenue=" + (("c121MarginalRevenue" in line) ? line.c121MarginalRevenue : -1)
        + " plane_price=" + (("planePrice" in entry) ? entry.planePrice : -1);
  }
  return fields;
}

/* Observation du retour EXISTANT du fit, pas de seconde evaluation. Ne touche
 * ni au vivier ni a son payload : seule la copie admise porte la filiation. */
function OpexSelectTraceFit(project, fitted, budget)
{
  if (project == null || project.mode != "fleet") return fitted;
  SELECT_TRACE_SEQ++;
  local entry = project.payload;
  local line = entry.line;
  local id = "f" + SELECT_TRACE_SEQ;
  local fields = "mechanism=R1 phase=fit id=" + id
      + " line=" + (line != null && ("lineId" in line) ? line.lineId : -1)
      + " src=" + project.src + " dst=" + project.dst
      + " original=" + entry.want + " fitted=" + (fitted != null ? fitted.payload.want : "unknown")
      + " admitted=" + (fitted != null ? 1 : 0)
      + " base=" + (("baseVehicles" in entry) ? entry.baseVehicles : "unknown")
      + " have=" + (line != null ? (("vehCount" in line) ? line.vehCount : line.vehicles.len()) : "unknown")
      + " scrapping=" + (line == null || (("scrapping" in line) && line.scrapping) ? 1 : 0)
      + " budget=" + budget + " price=" + entry.planePrice
      + " buffer=1000"
      + " cash=" + AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  OpexSelectTraceLog(fields);
  if (fitted == null) return null;
  local traced = clone fitted;
  traced.r1r3Id <- id;
  return traced;
}

/* Early-slot doit observer l'etat VIVANT au moment du choix final, pas au moment
 * ou OpexAirPlans a genere le candidat. Un vivier peut etre reutilise/reselecte
 * apres un chantier : une annotation faite plus tot deviendrait alors perimee et
 * pourrait continuer a bonifier une ville deja securisee. On scanne donc les
 * aeroports physiques Opex une seule fois par passe de selection. */
function OpexEarlySlotSelectionState()
{
  local state = { servedTowns = {}, servedCount = 0 };

  local ownAirports = AIStationList(AIStation.STATION_AIRPORT);
  for (local st = ownAirports.Begin(); !ownAirports.IsEnd(); st = ownAirports.Next()) {
    local townId = AIStation.GetNearestTown(st);
    if (townId < 0 || !AITown.IsValidTown(townId)) continue;
    if (AITown.GetPopulation(townId) < AIR_EARLY_SLOT_MIN_POP) continue;
    if (townId in state.servedTowns) continue;
    state.servedTowns.rawset(townId, true);
    state.servedCount++;
  }
  return state;
}

function OpexDefensiveSlotSelectionState(earlySlotState = null)
{
  local state = {
    servedTowns = {}, servedCount = 0,
    slotRemaining = {}, defensiveSlotSignal = false,
  };

  if (earlySlotState != null) {
    state.servedTowns = earlySlotState.servedTowns;
    state.servedCount = earlySlotState.servedCount;
  } else {
    local ownAirports = AIStationList(AIStation.STATION_AIRPORT);
    for (local st = ownAirports.Begin(); !ownAirports.IsEnd(); st = ownAirports.Next()) {
      local townId = AIStation.GetNearestTown(st);
      if (townId < 0 || !AITown.IsValidTown(townId)) continue;
      if (AITown.GetPopulation(townId) < AIR_EARLY_SLOT_MIN_POP) continue;
      if (townId in state.servedTowns) continue;
      state.servedTowns.rawset(townId, true);
      state.servedCount++;
    }
  }

  state.defensiveSlotSignal = OpexAirSlotSignalEnabled();
  return state;
}

function OpexAirTownSlotsRemaining(townId, state)
{
  if (state == null || townId < 0 || !AITown.IsValidTown(townId)) return -1;
  if (!("defensiveSlotSignal" in state) || !state.defensiveSlotSignal) return -1;
  if (!(townId in state.slotRemaining)) {
    state.slotRemaining.rawset(townId, AITown.GetAllowedNoise(townId));
  }
  return state.slotRemaining[townId];
}

function OpexAirInitPressureAccum(year)
{
  return { year = year, towns = {}, samples = 0 };
}

/* Cloture l'annee de pression avant le premier scoring de la suivante. Le
 * classifieur adaptatif lit donc toujours une annee complete et stable. */
function OpexAirAdvancePressureYear()
{
  local year = AIDate.GetYear(AIDate.GetCurrentDate());
  if (OPEX_AIR_PRESSURE_ACCUM == null) {
    OPEX_AIR_PRESSURE_ACCUM = OpexAirInitPressureAccum(year);
    return;
  }
  if (OPEX_AIR_PRESSURE_ACCUM.year == year) return;
  local open = 0;
  local competitor = 0;
  local locked = 0;
  local other = 0;
  foreach (townId, remaining in OPEX_AIR_PRESSURE_ACCUM.towns) {
    if (remaining >= 2) open++;
    else if (remaining == 1) competitor++;
    else if (remaining == 0) locked++;
    else other++;
  }
  local pressured = competitor + locked;
  local contestablePermille = pressured > 0
      ? (competitor * 1000) / pressured : -1;
  local observedUseful = open + pressured;
  local openPermille = observedUseful > 0
      ? (open * 1000) / observedUseful : -1;
  OPEX_AIR_PRESSURE_PREV = {
    year = OPEX_AIR_PRESSURE_ACCUM.year,
    open = open,
    competitor = competitor,
    locked = locked,
    other = other,
    uniqueTowns = OPEX_AIR_PRESSURE_ACCUM.towns.len(),
    samples = OPEX_AIR_PRESSURE_ACCUM.samples,
    pressured = pressured,
    contestablePermille = contestablePermille,
    openPermille = openPermille,
  };
  OPEX_AIR_REAL_YEARS_OBSERVED++;
  if (OPEX_AIR_REAL_REGIME < 0
      && OPEX_AIR_REAL_YEARS_OBSERVED
          >= OPEX_AIR_REAL_CLASSIFY_YEARS) {
    local efficiency = pressured >= OPEX_AIR_REAL_MIN_PRESSURED
        && contestablePermille >= OPEX_AIR_REAL_MIN_CONTESTABLE_PERMILLE
        && openPermille >= 0
        && openPermille <= OPEX_AIR_REAL_MAX_OPEN_PERMILLE;
    OPEX_AIR_REAL_REGIME = efficiency ? 1 : 0;
    if (OpexProbeText()) {
      OpexDiagLog("C121_STRATEGY_LOCK source_year=" + OPEX_AIR_PRESSURE_PREV.year
          + " observed_years=" + OPEX_AIR_REAL_YEARS_OBSERVED
          + " pressured=" + pressured + " contestable_permille=" + contestablePermille
          + " open_permille=" + openPermille
          + " regime=" + (efficiency ? "efficiency" : "race"));
    }
  } else if (OpexProbeText()) {
    local regimeName = OPEX_AIR_REAL_REGIME < 0 ? "observe"
        : (OPEX_AIR_REAL_REGIME == 1 ? "efficiency" : "race");
    OpexDiagLog("C121_STRATEGY source_year=" + OPEX_AIR_PRESSURE_PREV.year
        + " observed_years=" + OPEX_AIR_REAL_YEARS_OBSERVED
        + " regime=" + regimeName + " locked="
        + (OPEX_AIR_REAL_REGIME >= 0 ? 1 : 0));
  }
  OPEX_AIR_PRESSURE_ACCUM = OpexAirInitPressureAccum(year);
}

/* Collecte C121 : accumule la pression concurrentielle uniquement sur les
 * villes deja consultees par la selection via C83. Aucun scan de carte,
 * aucune lecture API supplementaire du bruit/slot. Le cumul sert a la
 * classification AIR et reste gere par OpexC121PressureAdvanceYear. */
function OpexAirRecordPressureSnapshot(state)
{
  if (state == null || !("slotRemaining" in state)) return;
  OpexAirAdvancePressureYear();
  foreach (townId, remaining in state.slotRemaining) {
    if (!(townId in OPEX_AIR_PRESSURE_ACCUM.towns)) {
      OPEX_AIR_PRESSURE_ACCUM.towns.rawset(townId, remaining);
    } else if (remaining < OPEX_AIR_PRESSURE_ACCUM.towns[townId]) {
      OPEX_AIR_PRESSURE_ACCUM.towns[townId] = remaining;
    }
  }
  OPEX_AIR_PRESSURE_ACCUM.samples++;
}

/* C78 / course defensive : avec station_noise_level=0 (configuration du duel),
 * OpenTTD implemente AITown.GetAllowedNoise() comme max(0, 2 - nombre d'aeroports)
 * pour TOUTES les compagnies de cette ville. C'est donc directement le nombre de
 * slots physiques restants : 2=libre, 1=un concurrent deja present, 0=verrouille.
 * La ville est deja exclue plus haut si Opex y possede un aeroport. Un seul appel
 * O(1) par ville et par passe remplace ainsi tout scan de carte. Sous la regle de
 * bruit active, ce retour change de semantique ; avec le conseil permissif (=3),
 * le plafond des deux aeroports est lui-meme desactive. Dans ces deux cas on ne
 * declenche pas cette politique. */
function OpexTownHasOneAirSlotLeft(townId, state)
{
  local remaining = OpexAirTownSlotsRemaining(townId, state);
  if (remaining == 1 && PROBE_AIR_SLOT_INTERCEPT) {
    OpexLogAirSlotEvent("phase=competitor_airport town=" + townId + " slots_remaining=1");
  }
  return remaining == 1;
}

function OpexProjectSetEarlySlotField(project, field, value)
{
  if (field in project) project[field] = value;
  else project[field] <- value;
}

/* Classe uniquement les projets air DEJA rentables. Le town associe au slot est
 * derive du site physique (meme convention que le diagnostic 771), ce qui evite
 * de confondre la ville cible commerciale avec la ville qui porte reellement la
 * limite des deux aeroports. Aucun champ economique n'est modifie. */
function OpexProjectRefreshEarlySlot(project, state)
{
  if (project == null || state == null) return;

  local physicalClaims = 0;
  local bonusClaims = 0;
  local claimPopulation = 0;
  local townA = -1;
  local townB = -1;
  local popA = -1;
  local popB = -1;

  if (("mode" in project) && project.mode == "air" && ("payload" in project) && project.payload != null && state.servedCount < AIR_EARLY_SLOT_TARGET_TOWNS) {
    local plan = project.payload;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local claimedTowns = {};

    if (("siteA" in plan) && plan.siteA != null && ("town" in plan.siteA)) {
      townA = AITile.GetClosestTown(plan.siteA.anchor);
      if (townA < 0) townA = plan.siteA.town.id;
      if (townA >= 0 && AITown.IsValidTown(townA)) popA = AITown.GetPopulation(townA);
      if (!reuseA && popA >= AIR_EARLY_SLOT_MIN_POP
          && !(townA in state.servedTowns) && !(townA in claimedTowns)) {
        claimedTowns.rawset(townA, true);
        physicalClaims++;
        claimPopulation += popA;
      }
    }

    if (("siteB" in plan) && plan.siteB != null && ("town" in plan.siteB)) {
      townB = AITile.GetClosestTown(plan.siteB.anchor);
      if (townB < 0) townB = plan.siteB.town.id;
      if (townB >= 0 && AITown.IsValidTown(townB)) popB = AITown.GetPopulation(townB);
      if (!reuseB && popB >= AIR_EARLY_SLOT_MIN_POP
          && !(townB in state.servedTowns) && !(townB in claimedTowns)) {
        claimedTowns.rawset(townB, true);
        physicalClaims++;
        claimPopulation += popB;
      }
    }

    local remaining = AIR_EARLY_SLOT_TARGET_TOWNS - state.servedCount;
    bonusClaims = physicalClaims;
    if (bonusClaims > remaining) bonusClaims = remaining;
  }

  /* Les claims physiques decrivent ce que le chantier securisera reellement.
   * Les bonus claims sont bornes par la cible et seuls eux pilotent la prime. */
  OpexProjectSetEarlySlotField(project, "earlySlotClaims", physicalClaims);
  OpexProjectSetEarlySlotField(project, "earlySlotBonusClaims", bonusClaims);
  OpexProjectSetEarlySlotField(project, "earlySlotClaimPopulation", claimPopulation);
  OpexProjectSetEarlySlotField(project, "earlySlotServedBefore", state.servedCount);
  OpexProjectSetEarlySlotField(project, "earlySlotBonusPct", AIR_EARLY_SLOT_BONUS_PCT * bonusClaims);
  OpexProjectSetEarlySlotField(project, "earlySlotTownA", townA);
  OpexProjectSetEarlySlotField(project, "earlySlotTownB", townB);
  OpexProjectSetEarlySlotField(project, "earlySlotPopA", popA);
  OpexProjectSetEarlySlotField(project, "earlySlotPopB", popB);
}

/* C78 : annotation distincte d'early-slot, actualisee sans garde C77 par la selection
 * et le reclassement du top-K AIR. Chaque appel courant recoit un etat construit
 * par OpexDefensiveSlotSelectionState ; le retour sur etat null reste defensif. */
function OpexProjectRefreshDefensiveSlot(project, state)
{
  if (project == null || state == null) return;

  local claims = 0;
  local competitorClaims = 0;
  local ownClaims = 0;
  local newTownClaims = 0;
  local observeNewTowns = OPEX_AIR_REGIME_SHADOW_PROBE;
  local townA = -1;
  local townB = -1;
  if (("mode" in project) && project.mode == "air"
      && ("payload" in project) && project.payload != null) {
    local plan = project.payload;
    local reuseA = ("reuseA" in plan) && plan.reuseA;
    local reuseB = ("reuseB" in plan) && plan.reuseB;
    local ownSecondA = ("c83OwnSecondSlotA" in plan) && plan.c83OwnSecondSlotA;
    local ownSecondB = ("c83OwnSecondSlotB" in plan) && plan.c83OwnSecondSlotB;
    local claimedTowns = {};
    local newTowns = observeNewTowns ? {} : null;

    if (("siteA" in plan) && plan.siteA != null && ("town" in plan.siteA)) {
      if (("anchor" in plan.siteA) && AIMap.IsValidTile(plan.siteA.anchor)) {
        townA = AITile.GetClosestTown(plan.siteA.anchor);
      }
      if (townA < 0) townA = plan.siteA.town.id;
      if (!reuseA && townA >= 0 && AITown.IsValidTown(townA)
          && AITown.GetPopulation(townA) >= AIR_EARLY_SLOT_MIN_POP
          && !(townA in claimedTowns)) {
        if (observeNewTowns
            && !(townA in state.servedTowns) && !(townA in newTowns)) {
          newTowns.rawset(townA, true);
          newTownClaims++;
        }
        if (ownSecondA && (townA in state.servedTowns)
            && OpexAirTownSlotsRemaining(townA, state) == 1) {
          claimedTowns.rawset(townA, true);
          claims++;
          ownClaims++;
        } else if (!(townA in state.servedTowns)
            && OpexTownHasOneAirSlotLeft(townA, state)) {
          claimedTowns.rawset(townA, true);
          claims++;
          competitorClaims++;
        }
      }
    }

    if (("siteB" in plan) && plan.siteB != null && ("town" in plan.siteB)) {
      if (("anchor" in plan.siteB) && AIMap.IsValidTile(plan.siteB.anchor)) {
        townB = AITile.GetClosestTown(plan.siteB.anchor);
      }
      if (townB < 0) townB = plan.siteB.town.id;
      if (!reuseB && townB >= 0 && AITown.IsValidTown(townB)
          && AITown.GetPopulation(townB) >= AIR_EARLY_SLOT_MIN_POP
          && !(townB in claimedTowns)) {
        if (observeNewTowns
            && !(townB in state.servedTowns) && !(townB in newTowns)) {
          newTowns.rawset(townB, true);
          newTownClaims++;
        }
        if (ownSecondB && (townB in state.servedTowns)
            && OpexAirTownSlotsRemaining(townB, state) == 1) {
          claimedTowns.rawset(townB, true);
          claims++;
          ownClaims++;
        } else if (!(townB in state.servedTowns)
            && OpexTownHasOneAirSlotLeft(townB, state)) {
          claimedTowns.rawset(townB, true);
          claims++;
          competitorClaims++;
        }
      }
    }

  }

  OpexProjectSetEarlySlotField(project, "defensiveSlotClaims", claims);
  OpexProjectSetEarlySlotField(project, "defensiveCompetitorClaims", competitorClaims);
  OpexProjectSetEarlySlotField(project, "defensiveOwnClaims", ownClaims);
  if (observeNewTowns) {
    OpexProjectSetEarlySlotField(project, "defensiveNewTownClaims", newTownClaims);
  }
  OpexProjectSetEarlySlotField(project, "defensiveSlotTownA", townA);
  OpexProjectSetEarlySlotField(project, "defensiveSlotTownB", townB);
}

/* C78 / course defensive au second slot : sous C77, une grande ville ou un
 * concurrent a deja un aeroport et ou Opex peut encore en poser un est une
 * ressource perissable. Aucun champ economique n'est modifie : cette information
 * sert seulement de classe lexicographique devant les projets ordinaires. */
function OpexProjectDefensiveAirPriority(project)
{
  if (project == null) return 0;
  if (!("mode" in project) || project.mode != "air") return 0;
  if (!("profitAnnual" in project) || project.profitAnnual <= 0) return 0;
  local competitorClaims = ("defensiveCompetitorClaims" in project)
      ? project.defensiveCompetitorClaims : 0;
  if (competitorClaims > 0) return 2;
  local ownClaims = ("defensiveOwnClaims" in project) ? project.defensiveOwnClaims : 0;
  if (ownClaims > 0) return 1;
  return 0;
}

/* C122.2 : cle contrefactuelle conservee pour le shadow AIR par regime.
 * Aucun ordre ni champ economique n'est modifie.
 *
 * C77 porte deja le vrai signal perissable de second slot concurrent et reste
 * compare avant le shadow. En race, le diagnostic observe un signal distinct :
 * une extremite neuve dans une ville que l'etat defensif deja calcule marque
 * comme encore non servie par Opex. Cette annotation reste disponible apres la
 * fenetre early-slot et ne demande aucun scan/appel API supplementaire. En
 * observation / efficiency, l'ordre economique C121 reste brut. Aucun arm
 * topologique n'est favorise en soi.
 *
 * L'appelant ne compare cette cle que pour AIR<->AIR ; elle ne promeut aucun
 * projet, y compris devant rail/route/eau. */
function OpexAirRegimeShadowTier(project)
{
  if (OPEX_AIR_REAL_REGIME != 0) return 0;
  if (project == null || !("mode" in project) || project.mode != "air") return 0;
  local newTownClaims = ("defensiveNewTownClaims" in project) ? project.defensiveNewTownClaims : 0;
  if (newTownClaims > 0) return 1;
  return 0;
}

function OpexAirTraceRegimeShadow(winner, project, prior, projectC77Tier, priorC77Tier,
                             projectRegimeTier, priorRegimeTier, field)
{
  if (!OPEX_AIR_REGIME_SHADOW_PROBE || field != "fundScore") return;
  local projectArm = (("payload" in project) && project.payload != null
      && ("arm" in project.payload)) ? project.payload.arm : "none";
  local priorArm = (("payload" in prior) && prior.payload != null
      && ("arm" in prior.payload)) ? prior.payload.arm : "none";
  OpexDiagLog("C122_SHADOW regime=race reason=new_opex_slot_town winner=" + winner
      + " project_arm=" + projectArm + " prior_arm=" + priorArm
      + " c77_project=" + projectC77Tier + " c77_prior=" + priorC77Tier
      + " c122_project=" + projectRegimeTier + " c122_prior=" + priorRegimeTier
      + " project_new=" + (("defensiveNewTownClaims" in project) ? project.defensiveNewTownClaims : 0)
      + " prior_new=" + (("defensiveNewTownClaims" in prior) ? prior.defensiveNewTownClaims : 0)
      + " project_score=" + project[field] + " prior_score=" + prior[field]);
}

/* portfolio_v2 : la selection finale.
 *
 * Remplace le sac a dos 0/1 par " le meilleur projet financable ". Motif (S0 septies, trouvaille
 * B) : `maxBatch = 1` dans main.nut -- UN SEUL projet est construit, puis tout le portefeuille est
 * regenere. Tout le sac a dos etait donc jete sauf un item, et cet item avait ete admis par un
 * empaquetage dont l'objectif etait le REVENU total. A 300 kGBP de budget, le solveur preferait
 * {3 x 100 kGBP / rev 20k} = 60k a {1 x 280 kGBP / rev 55k} = 55k : le meilleur projet etait
 * financable et n'etait jamais construit.
 *
 * Trois defauts tombent d'un coup :
 *   - l'objectif passe du revenu au PROFIT (soupcons 2 et 3) ;
 *   - la contrainte " deux projets ne partagent aucune extremite " disparait (soupcon 4) : elle
 *     interdisait la topologie en etoile que builder_air produit, sans rien apporter puisqu'un
 *     seul projet est bati ;
 *   - le couple garde son alternative financable (soupcon 1), l'election modale se faisant
 *     desormais APRES le test de capital.
 *
 * Le classement est le profit par livre de capital reellement mobilisable. */
function OpexProjectFitFleetToBudget(project, capitalBudget)
{
  if (project == null || project.mode != "fleet") return project;
  local entry = project.payload;
  local line = entry.line;
  if (line == null || (("scrapping" in line) && line.scrapping)) return null;
  local have = ("vehCount" in line) ? line.vehCount : line.vehicles.len();
  if (("baseVehicles" in entry) && have != entry.baseVehicles) return null;
  if (entry.planePrice <= 0 || entry.want <= 0 || capitalBudget < entry.planePrice) return null;
  local quantity = (capitalBudget / entry.planePrice).tointeger();
  if (quantity >= entry.want) return project;

  /* Une seule tranche par demande, jamais des +1 concurrents pour la meme ligne.
   * Ne pas modifier le vivier : une reelection avec davantage de capital doit
   * encore voir la demande complete. R2 : conserver la provenance du profit. */
  local fitted = clone project;
  local reduced = clone entry;
  reduced.want = quantity;
  fitted.payload = reduced;
  fitted.capital = quantity * entry.planePrice;
  fitted.budgetCapital = fitted.capital;
  if (("deltaR" in project)) {
    fitted.deltaR = (project.deltaR / entry.want) * quantity;
    fitted.deltaE = (project.deltaE / entry.want) * quantity;
    fitted.deltaA = (project.deltaA / entry.want) * quantity;
    fitted.deltaC = fitted.capital;
    fitted.deltaP = fitted.deltaR - fitted.deltaE - fitted.deltaA;
  }
  fitted.profitAnnual = (project.profitAnnual / entry.want) * quantity;
  fitted.revenueAnnual = (project.revenueAnnual / entry.want) * quantity;
  if (fitted.profitAnnual <= 0) return null;
  fitted.roi = (fitted.profitAnnual * 1000) / fitted.capital;
  fitted.budgetScore = OpexProjectScore(fitted.revenueAnnual, fitted.budgetCapital);
  fitted.opcodeScore = OpexProjectScore(fitted.revenueAnnual, fitted.expectedOpcodes);
  return fitted;
}

/* Instrumentation du profit calibre utilise pour fundScore. */
function OpexProjectFundProfit(project)
{
  local calibMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
  local calibrated = OpexCalibratedProfit(project);
  if (calibMark != null) OpexSpanAgg("pub.select.calibrate", calibMark);
  return calibrated;
}

function OpexSelectRejectScore(project, kDec)
{
  if (project == null) return 0;
  if ("fundScore" in project) return project.fundScore;
  local financeCapital = OpexProjectFinanceCapital(project);
  local decisionFinanceCapital = financeCapital;
  if (("decisionFinanceCapital" in project) && project.decisionFinanceCapital > 0) {
    decisionFinanceCapital = project.decisionFinanceCapital;
  }
  local denom = (kDec > decisionFinanceCapital) ? kDec : decisionFinanceCapital;
  return OpexProjectScore(OpexProjectFundProfit(project), denom);
}

function OpexSelectRejectLog(project, reason, affordable, scoreKey, kDec)
{
  if (!PROBE_SELECT_REJECT || project == null) return;
  if (!("mode" in project) || project.mode != "air") return;

  local typeStr = "newpair";
  if (("payload" in project) && project.payload != null && ("arm" in project.payload)) {
    typeStr = project.payload.arm;
  }

  local score = OpexSelectRejectScore(project, kDec);
  local topScore = 0;
  local rank = affordable.len();
  if (affordable.len() > 0) {
    local topProj = affordable[0];
    topScore = (scoreKey in topProj) ? topProj[scoreKey] : (("fundScore" in topProj) ? topProj.fundScore : topProj.budgetScore);
    for (local i = 0; i < affordable.len(); i++) {
      local p = affordable[i];
      local pScore = (scoreKey in p) ? p[scoreKey] : (("fundScore" in p) ? p.fundScore : p.budgetScore);
      if (score > pScore) {
        rank = i;
        break;
      }
    }
  }

  local pairStr = project.src + "|" + project.dst;
  OpexDecide("SELECT_REJECT", "pair=" + pairStr + " type=" + typeStr + " reason=" + reason + " rank=" + rank + " score=" + score + " top=" + topScore);
}

function OpexSelectRejectLogTopK(dropped, best, limit)
{
  if (!PROBE_SELECT_REJECT || dropped == null) return;
  if (!("mode" in dropped) || dropped.mode != "air") return;

  local typeStr = "newpair";
  if (("payload" in dropped) && dropped.payload != null && ("arm" in dropped.payload)) {
    typeStr = dropped.payload.arm;
  }

  local score = ("fundScore" in dropped) ? dropped.fundScore : (("budgetScore" in dropped) ? dropped.budgetScore : 0);
  local topScore = 0;
  if (best.len() > 0) {
    local topProj = best[0];
    topScore = ("fundScore" in topProj) ? topProj.fundScore : topProj.budgetScore;
  }

  local pairStr = dropped.src + "|" + dropped.dst;
  OpexDecide("SELECT_REJECT", "pair=" + pairStr + " type=" + typeStr + " reason=topk rank=" + limit + " score=" + score + " top=" + topScore);
}

/* ROAD1Y freight : admission explicite et bornee du fret routier dans le
 * vivier de selection (limit = PROJECT_TOP_K). Remplace le doublement des
 * profits/ratios fret (biais d'admission qui faussait aussi classement et
 * ROI). `pool` tient les meilleurs projets fret routiers financables, classes
 * ENTRE EUX par le meme comparateur que le vivier (fundScore reel), au plus
 * limit / 4. Si le vivier en contient moins de limit / 4, les manquants
 * prennent une place libre ou celle des derniers projets non fret, puis sont
 * inseres a leur rang reel. Aucune valeur economique n'est modifiee.
 * Appele seulement si ROAD_ONLY ; modifie le vivier `best` en place. */
function OpexRoadFreightPoolAdmit(best, pool, field, limit, realSelection)
{
  local quota = limit / 4;
  local freightIn = 0;
  foreach (p in best) {
    if (p.mode == "road" && ("kind" in p) && p.kind == "freight") freightIn++;
  }
  local missing = [];
  foreach (p in pool) {
    local present = false;
    foreach (q in best) {
      if (q == p) {
        present = true;
        break;
      }
    }
    if (!present) missing.append(p);
  }
  local admit = quota - freightIn;
  if (admit > missing.len()) admit = missing.len();
  if (admit <= 0) return;
  local evict = admit - (limit - best.len());
  local evicted = 0;
  for (local i = best.len() - 1; i >= 0 && evicted < evict; i--) {
    local p = best[i];
    if (p.mode == "road" && ("kind" in p) && p.kind == "freight") continue;
    best.remove(i);
    evicted++;
  }
  local added = 0;
  foreach (p in missing) {
    if (added >= admit || best.len() >= limit) break;
    OpexProjectInsertDefensive(best, p, field, limit, true);
    added++;
  }
  if (DECISION_LOG && realSelection)
    OpexDecide("ROAD1Y_FREIGHT_POOL", "limit=" + limit + " quota=" + quota
        + " freight_in=" + freightIn + " pool=" + pool.len() + " admitted=" + added
        + " evicted=" + evicted + " size=" + best.len());
}

function OpexProjectSelectAffordable(alternatives, capitalBudget, limit, realSelection = true, abandonedPairs = null)
{
  SELECT_BISECT_STAMP++;
  local spSelect = PROBE_SPAN_TRACE ? OpexSpanBegin("select.full") : null;
  /* R1 : dimensionnement AVANT plancher, sondes et classement commun a tous
   * les modes. Le budget fourni represente la caisse mobilisable. */
  local fittedAlternatives = [];
  foreach (project in alternatives) {
    local fitMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local fitted = OpexProjectFitFleetToBudget(project, capitalBudget);
    if (SELECT_TRACE_TEST_ONLY) fitted = OpexSelectTraceFit(project, fitted, capitalBudget);
    if (fitted != null) fittedAlternatives.append(fitted);
    if (fitMark != null) OpexSpanAgg("pub.select.score.fit", fitMark);
  }
  alternatives = fittedAlternatives;
  local spStates = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.score.states") : null;
  /* Avant plancher et filtre. */
  /* Le plancher relatif historique a ete retire par V93 : floorProfit est fixe a zero.
   * Le repli plus bas exige floorProfit > 0 et ne s'execute donc pas dans ce code.
   * Les gardes de rentabilite et le score financier restent celles de la boucle courante. */
  local floorProfit = 0;

  local affordable = [];
  local earlySlotState = OpexEarlySlotSelectionState();
  local defensiveSlotState = OpexDefensiveSlotSelectionState(earlySlotState);
  local scoreKey = "fundScore";

  local kDec = 0;
  local kDecData = null;
  local c69Affordable = null;
  {
    kDecData = OpexComputeDiscountFactor();
    kDec = kDecData.K_dec;
    /* AIR-FLOTTE-1 : le K_dec exact n'est normalement pas conserve hors
     * sonde C69. En shadow seulement, retenir la derniere vraie selection. */
    if (OPEX_AIR_FLEET_SHADOW_PROBE && realSelection) {
      ::OPEX_AIR_FLEET_SHADOW_KDEC = kDec;
      ::OPEX_AIR_FLEET_SHADOW_TICK = AIController.GetTick();
    }
    if (ESTIMATOR_SCORES_PROBE && realSelection) ESTIM_PROBE_LAST_KDEC = kDec;
    if (PROBE_BOTTLENECK_ENABLED) c69Affordable = [];
  }
  if (spStates != null) OpexSpanEnd(spStates);

  local road1yFreightPool = ROAD_ONLY ? [] : null;
  foreach (project in alternatives) {
    local fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local slotMark = null;
    local insertMark = null;
    local financeCapital = OpexProjectFinanceCapital(project);

    if (fundMark != null) {
      OpexSpanAgg("pub.select.score.fund_score", fundMark);
      fundMark = null;
    }
    if (financeCapital > capitalBudget) {
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "cash", affordable, scoreKey, kDec);
      }
      continue;
    }
    if (project.profitAnnual < floorProfit) {
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "floor", affordable, scoreKey, kDec);
      }
      continue;
    }
    slotMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    OpexProjectRefreshEarlySlot(project, earlySlotState);
    OpexProjectRefreshDefensiveSlot(project, defensiveSlotState);
    if (slotMark != null) {
      OpexSpanAgg("pub.select.score.refresh_slots", slotMark);
      slotMark = null;
    }
    fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    local decisionFinanceCapital = financeCapital;
    if (project.mode == "air" && ("decisionFinanceCapital" in project)
        && project.decisionFinanceCapital > 0)
      decisionFinanceCapital = project.decisionFinanceCapital;
    local scoreDecisionFinanceCapital = OpexEstimRailScoreCapital(project, decisionFinanceCapital);
    /* C121 : un renfort d'avion est un vrai projet economique concurrent d'une
     * nouvelle ligne. L'exemption historique C69 lui donnerait un denominateur
     * ~= prix avion alors que les lignes AIR sont bornees par K_dec, ce qui
     * surclasse artificiellement les +1 avion. Conserver l'exemption pour le
     * chemin legacy, mais pas pour une flotte portant une marge C121. */
    local fleetExemptDecision = project.mode == "fleet"
        && !OpexAirProjectUsesRealization(project)
        && !(("v161NetMarginalModeled" in project) && project.v161NetMarginalModeled);
    project.fundScore <- OpexProjectScore(OpexProjectFundProfit(project),
        (kDec > scoreDecisionFinanceCapital && !fleetExemptDecision)
            ? kDec : scoreDecisionFinanceCapital);
    /* Revue 07/12 P0-1 (ancien profit_floor_fix, bit 1) : un projet que son propre profit
     * calibre donne deficitaire n'entre pas dans le classement (seuil 0 GBP, comme V252/V284 :
     * deltaP <= 0). */
    if (OpexProjectFundProfit(project) <= 0) {
      if (fundMark != null) {
        OpexSpanAgg("pub.select.score.fund_score", fundMark);
        fundMark = null;
      }
      if (PROBE_SELECT_REJECT && project.mode == "air") {
        OpexSelectRejectLog(project, "calib_profit", affordable, scoreKey, kDec);
      }
      continue;
    }
    if (DECISION_LOG && project.mode == "rail"
        && RAIL_SCORE_TRACE_COUNT < 32) {
      RAIL_SCORE_TRACE_COUNT++;
      OpexDecide("ESTIM16_RAIL_SCORE", "dist=" + project.distance
          + " capital=" + project.capital + " finance=" + financeCapital
          + " score_capital=" + scoreDecisionFinanceCapital
          + " actual=" + ((("capitalIsActual" in project) && project.capitalIsActual) ? 1 : 0)
          + " kR=" + OpexEstimRailRevenueFactor(project.distance)
          + " score=" + project.fundScore);
    }
    if (project.mode == "air" && ("payload" in project) && project.payload != null && ("c121CatalogKey" in project.payload) && project.payload.c121CatalogKey in OPEX_AIR_CATALOG_CACHE)
      OPEX_AIR_CATALOG_CACHE[project.payload.c121CatalogKey].lastScore = project.fundScore;
    if (fundMark != null) {
      OpexSpanAgg("pub.select.score.fund_score", fundMark);
      fundMark = null;
    }
    insertMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
    if (PROBE_BOTTLENECK_ENABLED) {
      local denom = financeCapital > kDec ? financeCapital : kDec;
      project.c69Score <- OpexProjectScore(OpexCalibratedProfit(project), denom);
      OpexProjectInsertDefensive(c69Affordable, project, "c69Score", limit, true);
    }
    OpexProjectInsertDefensive(affordable, project, scoreKey, limit, true);
    if (road1yFreightPool != null && project.mode == "road"
        && ("kind" in project) && project.kind == "freight")
      OpexProjectInsertDefensive(road1yFreightPool, project, scoreKey, limit / 4, true);
    if (insertMark != null) {
      OpexSpanAgg("pub.select.score.insert", insertMark);
      insertMark = null;
    }
  }
  /* Filet de securite : si le plancher a tout ecarte -- il ne le peut pas puisque le meilleur
   * projet l'atteint par construction, mais un profitAnnual nul ou negatif rendrait bestProfit nul
   * et le plancher inoperant -- on retombe sur l'ensemble financable brut plutot que de ne rien
   * batir du tout. */
  if (affordable.len() == 0 && floorProfit > 0) {
    SELECT_BISECT_STAMP++;
    if (PROBE_BOTTLENECK_ENABLED) c69Affordable = [];
    foreach (project in alternatives) {
      local fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      local slotMark = null;
      local insertMark = null;
      local financeCapital = OpexProjectFinanceCapital(project);
      if (fundMark != null) {
        OpexSpanAgg("pub.select.score.fund_score", fundMark);
        fundMark = null;
      }
      if (financeCapital > capitalBudget) continue;
      slotMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      OpexProjectRefreshEarlySlot(project, earlySlotState);
      OpexProjectRefreshDefensiveSlot(project, defensiveSlotState);
      if (slotMark != null) {
        OpexSpanAgg("pub.select.score.refresh_slots", slotMark);
        slotMark = null;
      }
      fundMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      local decisionFinanceCapital = financeCapital;
      if (project.mode == "air" && ("decisionFinanceCapital" in project)
          && project.decisionFinanceCapital > 0)
        decisionFinanceCapital = project.decisionFinanceCapital;
      local scoreDecisionFinanceCapital = OpexEstimRailScoreCapital(project, decisionFinanceCapital);
      local fleetExemptDecision = project.mode == "fleet"
          && !OpexAirProjectUsesRealization(project)
          && !(("v161NetMarginalModeled" in project) && project.v161NetMarginalModeled);
      project.fundScore <- OpexProjectScore(OpexProjectFundProfit(project),
          (kDec > scoreDecisionFinanceCapital && !fleetExemptDecision)
              ? kDec : scoreDecisionFinanceCapital);
      if (OpexProjectFundProfit(project) <= 0) {
        if (fundMark != null) {
          OpexSpanAgg("pub.select.score.fund_score", fundMark);
          fundMark = null;
        }
        continue;
      }
      if (fundMark != null) {
        OpexSpanAgg("pub.select.score.fund_score", fundMark);
        fundMark = null;
      }
      insertMark = PROBE_SPAN_TRACE ? OpexOpsMeasureBegin() : null;
      if (PROBE_BOTTLENECK_ENABLED) {
        local denom = financeCapital > kDec ? financeCapital : kDec;
        project.c69Score <- OpexProjectScore(OpexCalibratedProfit(project), denom);
        OpexProjectInsertDefensive(c69Affordable, project, "c69Score", limit, true);
      }
      OpexProjectInsertDefensive(affordable, project, scoreKey, limit, true);
      if (insertMark != null) {
        OpexSpanAgg("pub.select.score.insert", insertMark);
        insertMark = null;
      }
    }
  }
  if (road1yFreightPool != null)
    OpexRoadFreightPoolAdmit(affordable, road1yFreightPool, scoreKey, limit, realSelection);
  local spEpilogue = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.score.epilogue") : null;

  if (PROBE_BOTTLENECK_ENABLED) {
    ::BOTTLENECK_LAST_AFFORDABLE = c69Affordable;
    ::DISCOUNT_LAST_COMPUTED_DATA = kDecData;
    local toSel = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    local aff = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    local sel = { rail = 0, road = 0, air = 0, water = 0, fleet = 0 };
    foreach (p in alternatives) {
      local m = ("mode" in p) ? p.mode : "unknown";
      if (m in toSel) toSel[m]++;
      local fc = OpexProjectFinanceCapital(p);
      if (fc <= capitalBudget && (floorProfit <= 0 || p.profitAnnual >= floorProfit)) {
        if (m in aff) aff[m]++;
      }
    }
    foreach (p in affordable) {
      local m = ("mode" in p) ? p.mode : "unknown";
      if (m in sel) sel[m]++;
    }
    OpexPoolPipelineRecordSelect(toSel, aff, sel);
  }

  OpexAirRecordPressureSnapshot(defensiveSlotState);
  if (SELECT_TRACE_TEST_ONLY) {
    foreach (project in alternatives) {
      if (!("r1r3Id" in project)) continue;
      local rank = -1;
      for (local k = 0; k < affordable.len(); k++) {
        if (affordable[k] == project) { rank = k; break; }
      }
      OpexSelectTraceLog("mechanism=R1 phase=rank id=" + project.r1r3Id
          + " rank=" + rank + " score=" + (("fundScore" in project) ? project.fundScore : "unknown")
          + " finance=" + OpexProjectFinanceCapital(project) + " budget=" + capitalBudget);
    }
  }
  if (DECISION_LOG)
    OpexEstimDTraceTopK(alternatives, affordable, capitalBudget, kDec, realSelection);
  if (spEpilogue != null) OpexSpanEnd(spEpilogue);
  if (spSelect != null) OpexSpanEnd(spSelect);
  return affordable;
}

/* A score egal, garder le premier en cas d'egalite de recette annuelle. */
function OpexKeepPriorRevenue(priorRevenue, nextRevenue)
{
  return priorRevenue >= nextRevenue;
}

/* Early-slot ne falsifie ni profitAnnual ni revenueAnnual. Le bonus n'existe
 * qu'au moment du classement, afin de payer temporairement une prime strategique
 * pour securiser des slots aeroportuaires dans les grandes villes. */
function OpexProjectSelectionScore(project, field)
{
  if (project == null) return 0.0;
  local score = project[field];
  if (!("mode" in project) || project.mode != "air") return score;
  if (!("earlySlotBonusPct" in project)) return score;
  local bonusPct = project.earlySlotBonusPct;
  if (bonusPct <= 0) return score;
  local factor = (100.0 + bonusPct.tofloat()) / 100.0;
  return score * factor;
}

/* Insertion bornee et stable avec classe defensive C77 permanente. */
function OpexProjectInsertDefensive(best, project, field, limit, applyEarlySlot = false, forceHistoric = false)
{
  local useBisect = !forceHistoric
      && !(OPEX_AIR_REGIME_SHADOW_PROBE && OPEX_AIR_REAL_REGIME == 0);

  local pos = 0;
  if (useBisect) {
    local projectC77Tier = OpexProjectDefensiveAirPriority(project);
    local projectTier = projectC77Tier;
    local projectScore = applyEarlySlot ? OpexProjectSelectionScore(project, field) : project[field];
    local projectRevenue = ("revenueAnnual" in project) ? project.revenueAnnual : 0;

    project.rawset("_bsTier", projectTier);
    project.rawset("_bsScore", projectScore);
    project.rawset("_bsRevenue", projectRevenue);
    project.rawset("_bsField", field);
    project.rawset("_bsEarly", applyEarlySlot);
    project.rawset("_bsStamp", SELECT_BISECT_STAMP);

    local lo = 0;
    local hi = best.len();
    while (lo < hi) {
      local mid = (lo + hi) / 2;
      local prior = best[mid];
      local priorTier = 0;
      local priorScore = 0;
      local priorRevenue = 0;
      if (("_bsStamp" in prior) && prior._bsStamp == SELECT_BISECT_STAMP
          && prior._bsField == field && prior._bsEarly == applyEarlySlot) {
        priorTier = prior._bsTier;
        priorScore = prior._bsScore;
        priorRevenue = prior._bsRevenue;
      } else {
        local priorC77Tier = OpexProjectDefensiveAirPriority(prior);
        priorTier = priorC77Tier;
        priorScore = applyEarlySlot ? OpexProjectSelectionScore(prior, field) : prior[field];
        priorRevenue = ("revenueAnnual" in prior) ? prior.revenueAnnual : 0;
        prior.rawset("_bsTier", priorTier);
        prior.rawset("_bsScore", priorScore);
        prior.rawset("_bsRevenue", priorRevenue);
        prior.rawset("_bsField", field);
        prior.rawset("_bsEarly", applyEarlySlot);
        prior.rawset("_bsStamp", SELECT_BISECT_STAMP);
      }
      local keepsPrior = false;
      if (priorTier > projectTier) {
        keepsPrior = true;
      } else if (priorTier == projectTier) {
        if (priorScore > projectScore) {
          keepsPrior = true;
        } else if (priorScore == projectScore) {
          keepsPrior = OpexKeepPriorRevenue(priorRevenue, projectRevenue);
        }
      }
      if (keepsPrior) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    pos = lo;
  } else {
    local projectC77Tier = OpexProjectDefensiveAirPriority(project);
    local projectTier = projectC77Tier;
    local projectScore = applyEarlySlot ? OpexProjectSelectionScore(project, field) : project[field];
    pos = best.len();
    while (pos > 0) {
      local prior = best[pos - 1];
      local priorC77Tier = OpexProjectDefensiveAirPriority(prior);
      local priorTier = priorC77Tier;
      if (priorTier > projectTier) break;
      if (priorTier < projectTier) {
        pos--;
        continue;
      }
      local priorScore = applyEarlySlot ? OpexProjectSelectionScore(prior, field) : prior[field];
      local projectAir = ("mode" in project) && project.mode == "air";
      local priorAir = ("mode" in prior) && prior.mode == "air";
      /* Shadow seulement : comparer apres le verrou race sans modifier l'ordre. */
      if (OPEX_AIR_REGIME_SHADOW_PROBE
          && OPEX_AIR_REAL_REGIME == 0 && projectAir && priorAir) {
        local projectRegimeTier = OpexAirRegimeShadowTier(project);
        local priorRegimeTier = OpexAirRegimeShadowTier(prior);
        local economicKeepsPrior = priorScore > projectScore
            || (priorScore == projectScore && OpexKeepPriorRevenue(prior.revenueAnnual, project.revenueAnnual));
        if (priorRegimeTier > projectRegimeTier && !economicKeepsPrior) {
          OpexAirTraceRegimeShadow("prior", project, prior, projectC77Tier, priorC77Tier,
              projectRegimeTier, priorRegimeTier, field);
        } else if (priorRegimeTier < projectRegimeTier && economicKeepsPrior) {
          OpexAirTraceRegimeShadow("project", project, prior, projectC77Tier, priorC77Tier,
              projectRegimeTier, priorRegimeTier, field);
        }
      }
      if (priorScore > projectScore) break;
      if (priorScore == projectScore && OpexKeepPriorRevenue(prior.revenueAnnual, project.revenueAnnual)) break;
      pos--;
    }
  }
  best.insert(pos, project);
  if (best.len() > limit) {
    local dropped = best.pop();
    if (PROBE_SELECT_REJECT && limit > 1 && ("mode" in dropped) && dropped.mode == "air") {
      OpexSelectRejectLogTopK(dropped, best, limit);
    }
  }
}

/* C78 / course defensive live : `best` peut survivre plusieurs passages projects
 * sans repasser par OpexReselectProjects. Rafraichir uniquement ce petit ensemble
 * deja finance (PROJECT_TOP_K, 64 par defaut) permet donc de reagir a l'arrivee
 * d'un premier aeroport concurrent sans regenerer ni rescanner tout le vivier.
 * Les projets non AIR gardent leur ordre ; parmi les AIR defensifs, on conserve le
 * meme score/tie-break que la selection finale. */
function OpexPromoteLiveDefensiveAir(projects, capitalBudget)
{
  if (projects == null || !("best" in projects)
      || projects.best == null || projects.best.len() == 0) return null;
  local earlyState = null;
  local defensiveState = null;
  local bestIndex = -1;
  local bestTier = 0;
  local bestScore = 0.0;
  local bestRevenue = 0;
  local limit = projects.best.len() < PROJECT_TOP_K ? projects.best.len() : PROJECT_TOP_K;

  for (local i = 0; i < limit; i++) {
    local project = projects.best[i];
    if (project == null || !("mode" in project) || project.mode != "air") continue;
    if (!("profitAnnual" in project) || project.profitAnnual <= 0) continue;
    if (OpexProjectFinanceCapital(project) > capitalBudget) continue;

    if (defensiveState == null) {
      earlyState = OpexEarlySlotSelectionState();
      defensiveState = OpexDefensiveSlotSelectionState(earlyState);
    }
    OpexProjectRefreshEarlySlot(project, earlyState);
    OpexProjectRefreshDefensiveSlot(project, defensiveState);
    local tier = OpexProjectDefensiveAirPriority(project);
    if (tier <= 0) continue;

    local score = ("fundScore" in project)
        ? OpexProjectSelectionScore(project, "fundScore") : project.budgetScore;
    local revenue = ("revenueAnnual" in project) ? project.revenueAnnual : 0;
    if (bestIndex < 0 || tier > bestTier
        || (tier == bestTier && (score > bestScore
            || (score == bestScore && revenue > bestRevenue)))) {
      bestIndex = i;
      bestTier = tier;
      bestScore = score;
      bestRevenue = revenue;
    }
  }

  if (bestIndex < 0) return null;
  local chosen = projects.best[bestIndex];
  if (bestIndex > 0) {
    projects.best.remove(bestIndex);
    projects.best.insert(0, chosen);
    if (PROBE_AIR_SLOT_INTERCEPT) {
      local defensiveTownA = ("defensiveSlotTownA" in chosen) ? chosen.defensiveSlotTownA : -1;
      local defensiveTownB = ("defensiveSlotTownB" in chosen) ? chosen.defensiveSlotTownB : -1;
      OpexLogAirSlotEvent("phase=defensive_priority action=promote from_rank=" + bestIndex
          + " tick=" + AIController.GetTick()
          + " finance=" + OpexProjectFinanceCapital(chosen)
          + " tier=" + bestTier
          + " townA=" + defensiveTownA + " townB=" + defensiveTownB
          + " defensive_claims=" + chosen.defensiveSlotClaims
          + " competitor_claims=" + (("defensiveCompetitorClaims" in chosen)
              ? chosen.defensiveCompetitorClaims : 0)
          + " own_claims=" + (("defensiveOwnClaims" in chosen) ? chosen.defensiveOwnClaims : 0));
    }
  }
  return chosen;
}

function OpexLogVivier(path, candidates, stats, capitalBudget, capitalRemaining)
{
  if (!DECISION_LOG) return;
  if (DECISION_LOG) {
    local poolCapital = ("selectionPoolCapital" in stats) ? stats.selectionPoolCapital
        : (("selectedCapital" in stats) ? stats.selectedCapital : 0);
    local nextCapital = ("nextProjectCapital" in stats) ? stats.nextProjectCapital : 0;
    OpexDecide("VIVIER", "path=" + path + " considered=" + stats.budgetConsidered
               + " selected=" + stats.budgetSelected + " pool_selected=" + stats.budgetSelected
               + " rejected=" + stats.budgetRejected + " not_selected=" + stats.budgetRejected
               + " budget=" + capitalBudget + " selection_pool_capital=" + poolCapital
               + " next_capital=" + nextCapital + " remaining=" + capitalRemaining
               + " pool_headroom=" + capitalRemaining
               + " sel_ops=" + (("selectionOpcodes" in stats) ? stats.selectionOpcodes : -1));
  }
  if (candidates == null) return;
  if (DECISION_LOG) {
    local rail = 0;
    local road = 0;
    local air = 0;
    local water = 0;
    local seenSrcs = {};
    local seenDsts = {};
    local seenPairs = {};
    local nSrcs = 0;
    local nDsts = 0;
    local nPairs = 0;
    foreach (p in candidates) {
      if (p == null) continue;
      local m = ("mode" in p) ? p.mode : null;
      if (m == "rail") rail++;
      else if (m == "road") road++;
      else if (m == "air") air++;
      else if (m == "water") water++;

      if (("src" in p) && ("dst" in p) && p.src != null && p.dst != null) {
        local s = p.src;
        local d = p.dst;
        local sk = "" + s;
        if (!(sk in seenSrcs)) { seenSrcs[sk] <- true; nSrcs++; }
        local dk = "" + d;
        if (!(dk in seenDsts)) { seenDsts[dk] <- true; nDsts++; }
        local pk = "" + s + ":" + d;
        if (!(pk in seenPairs)) { seenPairs[pk] <- true; nPairs++; }
      }
    }
    local total = candidates.len();
    OpexDecide("VIVIER_MIX", "rail=" + rail + " road=" + road + " air=" + air
               + " water=" + water + " total=" + total);
    OpexDecide("VIVIER_DIV", "srcs=" + nSrcs + " dsts=" + nDsts + " pairs=" + nPairs
               + " total=" + total);
  }
}

function OpexProjectsStampSelectionStats(stats, projects, alternatives, funded, capitalBudget, extras)
{
  local minCap = -1;
  local nextCap = -1;
  foreach (p in alternatives) {
    local cap = OpexProjectFinanceCapital(p);
    if (("mode" in p) && p.mode == "fleet" && ("payload" in p) && p.payload != null
        && ("planePrice" in p.payload) && p.payload.planePrice > 0) {
      local planePrice = p.payload.planePrice;
      local want = ("want" in p.payload) ? p.payload.want : 1;
      local fitQty = (capitalBudget / planePrice).tointeger();
      if (fitQty < 0) fitQty = 0;
      if (fitQty < want) cap = (fitQty + 1) * planePrice;
    }
    if (cap > capitalBudget && (nextCap < 0 || cap < nextCap)) nextCap = cap;
  }
  stats.nextProjectCapital = nextCap;
  /* minCapital ne sert qu'a expliquer une selection vide. Eviter de
   * rescanner tout le vivier quand un projet financable existe deja. */
  if (funded.len() == 0) {
    foreach (p in alternatives) {
      local cap = OpexProjectFinanceCapital(p);
      if (minCap < 0 || cap < minCap) minCap = cap;
    }
  }
  stats.minCapital <- minCap;
  stats.railCandidates <- (("rail" in projects) && projects.rail != null && ("candidates" in projects.rail) && projects.rail.candidates != null) ? projects.rail.candidates.len() : 0;
  stats.roadCandidates <- (("road" in projects) && projects.road != null && ("candidates" in projects.road) && projects.road.candidates != null) ? projects.road.candidates.len() : 0;
  stats.airPlansCount <- (("airPlans" in projects) && projects.airPlans != null) ? projects.airPlans.len() : 0;
  stats.waterPlansCount <- (("waterPlans" in projects) && projects.waterPlans != null) ? projects.waterPlans.len() : 0;
  if (extras != null) {
    stats.abandonFiltered <- ("abandonFiltered" in extras) ? extras.abandonFiltered : 0;
    stats.abandonedPairsCount <- ("abandonedPairsCount" in extras) ? extras.abandonedPairsCount : 0;
    stats.cacheScanned <- ("cacheScanned" in extras) ? extras.cacheScanned : 0;
    stats.cacheRetained <- ("cacheRetained" in extras) ? extras.cacheRetained : 0;
  } else {
    if (!("abandonFiltered" in stats)) stats.abandonFiltered <- 0;
    if (!("abandonedPairsCount" in stats)) stats.abandonedPairsCount <- 0;
    if (!("cacheScanned" in stats)) stats.cacheScanned <- 0;
    if (!("cacheRetained" in stats)) stats.cacheRetained <- 0;
  }
  local emptyCause = "";
  if (funded.len() == 0) {
    if (alternatives.len() == 0) {
      local cacheScanned = stats.cacheScanned;
      local cacheRetained = stats.cacheRetained;
      local abandonFiltered = stats.abandonFiltered;
      local modeC = ("modeCandidates" in stats) ? stats.modeCandidates : 0;
      if (cacheScanned > 0 && cacheRetained == 0) {
        emptyCause = (abandonFiltered > 0) ? "abandon_filtered" : "cache_exhausted";
      } else if (abandonFiltered > 0 && modeC == 0) {
        emptyCause = "abandon_filtered";
      } else if (modeC == 0) {
        emptyCause = "stage_empty";
      } else {
        emptyCause = "empty_pool";
      }
    } else if (minCap > capitalBudget) {
      emptyCause = "all_unaffordable";
    } else {
      emptyCause = "selection_empty";
    }
  }
  stats.emptyCause <- emptyCause;
}

/* V158 : Materialise la selection si elle a ete differee par air_publish_lazy_select. */
function OpexEnsureSelection(owner)
{
  if (owner == null || owner._projects == null) return;
  local projects = owner._projects;
  if (!("selectionStale" in projects) || !projects.selectionStale) return;
  local capital = OpexAvailableCapital();
  local railStock = ("_railReadyStock" in owner) ? owner._railReadyStock : null;
  OpexReselectProjects(projects, capital, owner._abandonedPairs, owner._lines, railStock);
  owner._ranked = ("rail" in projects) ? projects.rail : null;
  if ("_lazyMaterializedYear" in owner) owner._lazyMaterializedYear++;
}

/* Grandes cartes : revalidation incrementale sous estampille.
 * Le second creneau doit etre revalide a chaque passage. */
function OpexFilterAirAltsLargeMap(alternatives, abandonedPairs = null, lines = null)
{
  local month = OpexAirSiteValidityMonth();
  local hasLines = (lines != null);
  if (month != LARGE_MAP_LAST_MONTH
      || OPEX_LINES_REVISION != LARGE_MAP_LAST_LINES_REV
      || OPEX_AIR_SITE_EPOCH != LARGE_MAP_LAST_SITE_EPOCH
      || OPEX_ABANDON_REVISION != LARGE_MAP_LAST_ABND_REV
      || OPEX_AIR_ROLLBACK_REVISION != LARGE_MAP_LAST_ROLLBACK_REV
      || hasLines != LARGE_MAP_LAST_HAS_LINES) {
    LARGE_MAP_FILTER_STAMP_ID++;
    LARGE_MAP_LAST_MONTH = month;
    LARGE_MAP_LAST_LINES_REV = OPEX_LINES_REVISION;
    LARGE_MAP_LAST_SITE_EPOCH = OPEX_AIR_SITE_EPOCH;
    LARGE_MAP_LAST_ABND_REV = OPEX_ABANDON_REVISION;
    LARGE_MAP_LAST_ROLLBACK_REV = OPEX_AIR_ROLLBACK_REVISION;
    LARGE_MAP_LAST_HAS_LINES = hasLines;
  }

  if (LARGE_MAP_LAST_STATS_MONTH < 0) {
    LARGE_MAP_LAST_STATS_MONTH = month;
  } else if (month != LARGE_MAP_LAST_STATS_MONTH) {
    local total = LARGE_MAP_FILTER_HITS + LARGE_MAP_FILTER_MISSES;
    local pct = (total > 0) ? ((LARGE_MAP_FILTER_HITS * 100) / total) : 0;
    OpexDecide("V279_STATS", "month=" + LARGE_MAP_LAST_STATS_MONTH + " hits=" + LARGE_MAP_FILTER_HITS + " misses=" + LARGE_MAP_FILTER_MISSES + " total=" + total + " hit_pct=" + pct);
    LARGE_MAP_LAST_STATS_MONTH = month;
  }

  local live = [];
  local stationLimitedTowns = null;
  local validity = null;

  foreach (project in alternatives) {
    if (project != null && ("mode" in project) && project.mode == "air") {
      local plan = ("payload" in project) ? project.payload : null;
      local isSecondSlot = false;
      if (plan != null) {
        local c83OwnSecondA = ("c83OwnSecondSlotA" in plan) && plan.c83OwnSecondSlotA;
        local c83OwnSecondB = ("c83OwnSecondSlotB" in plan) && plan.c83OwnSecondSlotB;
        isSecondSlot = (c83OwnSecondA || c83OwnSecondB);
      }

      local stampValid = !isSecondSlot && ("_v279Stamp" in project) && project._v279Stamp == LARGE_MAP_FILTER_STAMP_ID;

      if (stampValid) {
        LARGE_MAP_FILTER_HITS++;
        if (project._v279Live) live.append(project);
        continue;
      }

      LARGE_MAP_FILTER_MISSES++;
      if (validity == null) {
        stationLimitedTowns = {};
        validity = OpexAirBeginSiteValidity(stationLimitedTowns);
      }
      local isLive = false;
      if (plan != null && !OpexCandidateIsAbandoned(project, abandonedPairs)) {
        if (("siteA" in plan) && ("siteB" in plan) && ("airport" in plan) && ("plane" in plan)) {
          local reuseA = ("reuseA" in plan) && plan.reuseA;
          local reuseB = ("reuseB" in plan) && plan.reuseB;
          local keyA = (reuseA ? "R|" : "N|") + plan.airport.type + "|" + plan.plane.planeType + "|" + plan.siteA.anchor;
          local keyB = (reuseB ? "R|" : "N|") + plan.airport.type + "|" + plan.plane.planeType + "|" + plan.siteB.anchor;
          if (OpexAirCheckSiteValidity(validity, keyA,
                plan.siteA, plan.airport, plan.plane, reuseA, stationLimitedTowns)
              && OpexAirCheckSiteValidity(validity, keyB,
                plan.siteB, plan.airport, plan.plane, reuseB, stationLimitedTowns)) {
            isLive = true;
          }
        }
      }
      if (!isSecondSlot) {
        project.rawset("_v279Stamp", LARGE_MAP_FILTER_STAMP_ID);
        project.rawset("_v279Live", isLive);
      }
      if (isLive) live.append(project);
    } else {
      live.append(project);
    }
  }
  return live;
}

/* Rejoue UNIQUEMENT la contrainte de capital sur les projets deja produits par le catalogue.
 * candidateGroups porte le vivier ; cette fonction se contente de reaplatir ses alternatives et
 * de retester le capital. Aucune planification rail, recherche de site aerien ou generation de
 * route ne repasse ici. Les statistiques sont remplacees ensemble car IG| et IB| doivent decrire
 * la meme solution que best, y compris lorsque la selection n'a pas prouve son optimum. */
function OpexReselectProjects(projects, capitalBudget, abandonedPairs = null, lines = null, railReadyStock = null)
{
  if (projects != null && ("selectionStale" in projects)) {
    projects.selectionStale = false;
  }
  local spReselect = PROBE_SPAN_TRACE ? OpexSpanBegin("select.reselect") : null;
  local b6BudgetDate = AIDate.GetCurrentDate();
  local funded = null;
  local considered = 0;
  local opsMark = OpexOpsMeasureBegin();
  local alternatives = [];
  local spPubFlat = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.flatten") : null;
  foreach (key, list in projects.candidateGroups) {
    foreach (project in list) alternatives.push(project);
  }
  if (spPubFlat != null) OpexSpanEnd(spPubFlat);
  local spPubMerge = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.merge") : null;
  if ((MODE_AIR && MODE_RAIL) && !OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    if (railReadyStock == null && ("railReadyStock" in projects) && projects.railReadyStock != null)
      railReadyStock = projects.railReadyStock;
    alternatives = OpexRailPrepMergeAlternatives(alternatives, railReadyStock);
  }
  if (spPubMerge != null) OpexSpanEnd(spPubMerge);
  local spPubFilt = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.filter") : null;
  alternatives = LARGE_MAP_SITE_CACHE
      ? OpexFilterAirAltsLargeMap(alternatives, abandonedPairs, lines)
      : OpexFilterAirAlternativesStillValid(alternatives, abandonedPairs, lines);
  /* EB-14 publie RAIL directement dans candidateGroups. Ce parcours de
   * re-selection (contrairement a OpexBuildProjects) doit proteger la
   * premiere liaison AIR : publier un RAIL ne lui donne pas le droit de
   * consommer sa tresorerie avant la premiere construction AIR. */
  if (MODE_AIR && OPEX_AIR_CAT_FIRST_YEAR_ACTIVE) {
    local airFirst = [];
    foreach (project in alternatives)
      if (project.mode == "air") airFirst.append(project);
    alternatives = airFirst;
  }
  if (OpexModePrioHoldsAir()) alternatives = OpexModePrioWithoutAir(alternatives);
  if (spPubFilt != null) OpexSpanEnd(spPubFilt);
  local spPubScore = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.score") : null;
  funded = OpexProjectSelectAffordable(alternatives, capitalBudget, PROJECT_TOP_K, true, abandonedPairs);
  if (RAIL_FAILURE_AUDIT) OpexRailPortfolioAudit("reselect", alternatives, funded,
      capitalBudget, 0, 0);
  if (spPubScore != null) OpexSpanEnd(spPubScore);
  considered = alternatives.len();
  projects.stats.knapsackNodes = 0;
  projects.stats.knapsackExact = false;
  projects.stats.selectionOpcodes <- OpexOpsMeasureEnd(opsMark);
  local spPubLog = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.log") : null;
  OpexLogPoolSelectionCausality("reselect", alternatives, funded, capitalBudget, b6BudgetDate);
  if (ESTIMATOR_SCORES_PROBE) OpexEstProbeLogSelection("reselect", alternatives, funded, capitalBudget);
  if (spPubLog != null) OpexSpanEnd(spPubLog);

  local spPubStats = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.stats") : null;
  projects.stats.budgetConsidered = considered;
  projects.stats.budgetSelected = funded.len();
  projects.stats.budgetRejected = considered - funded.len();

  local selectedRev = 0;
  local selectedCap = 0;
  foreach (project in funded) {
    selectedRev += project.revenueAnnual;
    selectedCap += OpexProjectFinanceCapital(project);
  }
  projects.stats.selectedRevenue = selectedRev;
  projects.stats.selectedCapital = selectedCap;
  if ("selectionPoolCapital" in projects.stats) projects.stats.selectionPoolCapital = selectedCap;
  else projects.stats.selectionPoolCapital <- selectedCap;
  local nextProjectCapital = funded.len() > 0 ? OpexProjectFinanceCapital(funded[0]) : 0;
  if ("nextProjectCapital" in projects.stats) projects.stats.nextProjectCapital = nextProjectCapital;
  else projects.stats.nextProjectCapital <- nextProjectCapital;

  projects.capitalBudget = capitalBudget;
  projects.capitalRemaining = capitalBudget - selectedCap;
  if (projects.capitalRemaining < 0) projects.capitalRemaining = 0;

  OpexProjectsStampSelectionStats(projects.stats, projects, alternatives, funded, capitalBudget, null);

  projects.best = funded;
  if (DECISION_LOG && DEBUG_SIGNS)
    OpexAsyncLogBandSelection(funded);
  if ((MODE_AIR && MODE_RAIL) && railReadyStock != null) {
    if ("railReadyStock" in projects) projects.railReadyStock = railReadyStock;
    else projects.railReadyStock <- railReadyStock;
  }
  if (PROBE_BOTTLENECK_ENABLED) {
    projects.c69Best <- ::BOTTLENECK_LAST_AFFORDABLE;
    projects.c69KDecData <- ::DISCOUNT_LAST_COMPUTED_DATA;
  }
  if (spPubStats != null) OpexSpanEnd(spPubStats);

  local spPubVivier = PROBE_SPAN_TRACE ? OpexSpanBegin("pub.select.vivier") : null;
  if (DECISION_LOG) {
    local vivierPool = [];
    if (("candidateGroups" in projects) && projects.candidateGroups != null) {
      foreach (key, list in projects.candidateGroups) {
        foreach (project in list) vivierPool.push(project);
      }
    }
    OpexLogVivier("reselect", vivierPool, projects.stats, projects.capitalBudget, projects.capitalRemaining);
  }
  if (spPubVivier != null) OpexSpanEnd(spPubVivier);

  if (spReselect != null) OpexSpanEnd(spReselect);
  return projects;
}

/* C76/C77 : reconstruit une seule famille modale et la reinjecte dans le vivier
 * existant. Le classement final reste OpexProjectSelectAffordable via
 * OpexReselectProjects ; aucun score n'est redefini ici. */
function OpexProjectTouchesEntity(project, entityKind, entityId)
{
  if (project == null || entityKind == null || entityId < 0) return false;
  local payload = (("payload" in project) && project.payload != null) ? project.payload : null;
  if (entityKind == "town") {
    if (payload != null) {
      if (("srcTown" in payload) && payload.srcTown == entityId) return true;
      if (("dstTown" in payload) && payload.dstTown == entityId) return true;
      if (("siteA" in payload) && payload.siteA != null && ("town" in payload.siteA)
          && payload.siteA.town != null && ("id" in payload.siteA.town)
          && payload.siteA.town.id == entityId) return true;
      if (("siteB" in payload) && payload.siteB != null && ("town" in payload.siteB)
          && payload.siteB.town != null && ("id" in payload.siteB.town)
          && payload.siteB.town.id == entityId) return true;
    }
    return false;
  }
  if (entityKind == "industry") {
    if (payload != null) {
      if (("srcIndustry" in payload) && payload.srcIndustry == entityId) return true;
      if (("dstIndustry" in payload) && payload.dstIndustry == entityId) return true;
    }
    if (("src" in project) && AIMap.IsValidTile(project.src)
        && AIIndustry.GetIndustryID(project.src) == entityId) return true;
    if (("dst" in project) && AIMap.IsValidTile(project.dst)
        && AIIndustry.GetIndustryID(project.dst) == entityId) return true;
    return false;
  }
  if (entityKind == "subsidy" && payload != null
      && ("isSubsidy" in payload) && payload.isSubsidy
      && ("subsidyId" in payload)) {
    return payload.subsidyId == entityId;
  }
  return false;
}

function OpexProjectIsPersistentSpecial(project)
{
  if (project == null || !(("payload" in project)) || project.payload == null) return false;
  if (("isSubsidy" in project.payload) && project.payload.isSubsidy) return true;
  if (("isRoadExtension" in project.payload) && project.payload.isRoadExtension) return true;
  return false;
}

function OpexProjectsRecountGroups(projects)
{
  if (projects == null || !(("candidateGroups" in projects)) || projects.candidateGroups == null) return;
  local od = 0;
  local n = 0;
  local alternatives = 0;
  foreach (key, list in projects.candidateGroups) {
    if (list == null || list.len() == 0) continue;
    od++;
    n += list.len();
    if (list.len() > 1) alternatives += list.len() - 1;
  }
  projects.all = od;
  if (projects.stats != null) {
    projects.stats.odProjects = od;
    projects.stats.modeCandidates = n;
    projects.stats.modeAlternatives = alternatives;
  }
}
