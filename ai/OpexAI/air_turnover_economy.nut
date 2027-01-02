// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Transient quotes only. The physical model and GetAgeLeft use days.
const AIR_TURNOVER_YEAR = 365;
const AIR_TURNOVER_TURNS = 2; // one campaign step after each ordinary step (air_turnover_pace.nut)

function OpexAirTurnoverBefore(a, b)
{
  local diff = a.profit * b.count - b.profit * a.count;
  if (diff != 0) return diff < 0 ? -1 : 1;
  return a.line.lineId - b.line.lineId;
}

// Last calendar year, including the dedicated mail planes sold by _triggerScrapLine.
// Only the passenger fleet contributes to the observed opening revenue.
function OpexAirTurnoverFleet(owner, line, whole)
{
  local row = { line = line, count = 0, seats = 0, engines = {}, sold = {}, parentSlots = 0, profit = 0, resale = 0,
      days = -1, running = 0, revenue = 0, intact = ("trains0" in line) && line.trains0 == line.vehicles.len()
          && ("planeId" in line) };
  local mail = ("mailPlanes" in line) ? line.mailPlanes : null;
  if (mail != null && mail.len() > 0) row.intact = false;
  local size = line.vehicles.len() + (mail != null ? mail.len() : 0);
  for (local i = 0; i < size; i++) {
    local pax = i < line.vehicles.len();
    local v = pax ? line.vehicles[i] : mail[i - line.vehicles.len()];
    if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
        || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED || AIVehicle.GetAge(v) < whole
        || (owner._vehiclesToRetire != null && (v in owner._vehiclesToRetire))
        || (("OpexRenewPending" in this) && OpexRenewPending(v))) return null;
    local days = AIVehicle.GetAgeLeft(v);
    if (days <= 0) return null;
    if (row.days < 0 || days < row.days) row.days = days;
    local earned = AIVehicle.GetProfitLastYear(v);
    row.profit += earned;
    local running = AIVehicle.GetRunningCost(v);
    row.running += running;
    row.count++;
    row.resale += AIVehicle.GetCurrentValue(v);
    local engine = AIVehicle.GetEngineType(v);
    row.sold.rawset(engine, true);
    if (pax) {
      local seats = AIVehicle.GetCapacity(v, owner._catalog.paxCargo);
      if (seats <= 0) return null;
      if (seats > row.seats) row.seats = seats;
      row.revenue += earned + running;
      row.engines.rawset(engine, true);
      if (row.intact && engine != line.planeId) row.intact = false;
    }
  }
  return row;
}

function OpexAirTurnoverSeats(plane)
{
  local caps = plane.id in OPEX_AIR_ENGINE_CAP_OBSERVED ? OPEX_AIR_ENGINE_CAP_OBSERVED[plane.id] : null;
  return caps != null && caps.pax > 0 ? caps.pax : plane.capacity;
}

// Price the same gross income, net of any cannibalisation, on both sides
// of the sale. Capital is tested separately, so do not deduct amortisation.
function OpexAirTurnoverNet(market, raw, running)
{
  return (raw * market.actual / market.forecast).tointeger() - running;
}

// Reference journey: a full passenger flight over the weakest compatible
// route's distance (no speculative mail). Budget both new airports even for
// a single aircraft, with no assumption that a second flight will share them.
function OpexAirTurnoverWake(catalog, market, cash)
{
  for (local i = 0; i < catalog.airCombos.len(); i++) {
    local airport = catalog.airCombos[i].airport;
    if (!AIAirport.IsValidAirportType(airport.type) || airport.price < 0
        || !(airport.type in catalog.airPlaneChoicesByAirport)) continue;
    local choices = catalog.airPlaneChoicesByAirport[airport.type];
    for (local j = 0; j < choices.len(); j++) {
      local plane = choices[j];
      // Small planes can always be renewed on the existing runways.
      if (!plane.isBig || !airport.allowBig || !AIEngine.IsBuildable(plane.id) || plane.price <= 0) continue;
      local capital = plane.price + 2 * airport.price;
      local seats = OpexAirTurnoverSeats(plane);
      local weak = null;
      for (local k = 0; k < market.rows.len(); k++) {
        local row = market.rows[k];
        if (row.acceptsBig || row.count > market.peak || (cash != null && capital * row.count > cash)
            || (plane.id in row.engines)
            || !OpexAirPlaneInRange(plane, row.line.distance)) continue;
        weak = row;
        break;
      }
      if (weak == null) continue;
      local payment = AIMap.DistanceManhattan(weak.line.stationA, weak.line.stationB);
      local trip = OpexAirPhysicalTripModel({ distance = weak.line.distance, airport = airport,
          siteA = null, siteB = null }, plane);
      if (trip == null || trip.oneWayDays <= 0) continue;
      local fare = AICargo.GetCargoIncome(catalog.paxCargo, payment, OpexAirPhysicalPaymentDays(trip));
      local raw = (AIR_TURNOVER_YEAR * seats * fare / trip.oneWayDays).tointeger();
      local net = OpexAirTurnoverNet(market, raw, plane.runningCost);
      if (net <= 0 || net * weak.count <= weak.profit || net < market.price
          || (net == market.price && capital >= market.capital)) continue;
      market.price = net;
      market.capital = capital;
      market.engine = plane.id;
    }
  }
  return market.engine >= 0;
}

// Transfer credits and the parent's income belong to the same operation.
// Count actual last-year credits even for a bus bought during that year.
// Only city feeders have the city_feeder_parent_missing retirement path.
function OpexAirTurnoverFeeders(owner, costs = null)
{
  local profits = {};
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if (line == null || !("parentAirLineId" in line) || (("scrapping" in line) && line.scrapping)) continue;
    local id = line.parentAirLineId;
    if (costs != null && !(id in costs)) costs.rawset(id, 0);
    if (!(id in profits)) profits.rawset(id, 0);
    if (!("purpose" in line) || line.purpose != "city_feeder"
        || !("vehicles" in line) || line.vehicles == null) profits[id] = null;
    if (profits[id] == null) continue;
    for (local j = 0; j < line.vehicles.len(); j++) {
      local v = line.vehicles[j];
      if (!AIVehicle.IsValidVehicle(v)) continue;
      profits[id] += AIVehicle.GetProfitLastYear(v);
      if (costs != null) costs[id] += AIVehicle.GetRunningCost(v);
    }
  }
  return profits;
}

// Reconstruct the busiest calendar year from all surviving aircraft, including
// reinforcements, dedicated mail and recent lines outside the profit sample.
function OpexAirTurnoverPeak(lines, today)
{
  local years = {};
  local seen = {};
  local peak = 0;
  for (local i = 0; i < lines.len(); i++) {
    local line = lines[i];
    if (line == null || !("mode" in line) || line.mode != "air"
        || !("vehicles" in line) || line.vehicles == null) continue;
    local mail = ("mailPlanes" in line) ? line.mailPlanes : null;
    local size = line.vehicles.len() + (mail != null ? mail.len() : 0);
    for (local j = 0; j < size; j++) {
      local v = j < line.vehicles.len() ? line.vehicles[j] : mail[j - line.vehicles.len()];
      if (v in seen || !AIVehicle.IsValidVehicle(v) || AIVehicle.GetVehicleType(v) != AIVehicle.VT_AIR
          || AIVehicle.GetState(v) == AIVehicle.VS_CRASHED) continue;
      seen.rawset(v, true);
      local year = AIDate.GetYear(today - AIVehicle.GetAge(v));
      if (!(year in years)) years.rawset(year, 0);
      years[year]++;
      if (years[year] > peak) peak = years[year];
    }
  }
  return peak;
}

// The campaign takes at worst every other step of the queue, and the company has opened `peak` aircraft in its best year.
// A year of work has raised its yearly profit by profit / years so far. A place sold must bring more than the time it takes.
function OpexAirTurnoverFloor(owner, year, peak)
{
  local years = year - owner._startYear;
  if (years <= 0 || peak <= 0) return 0;
  local fleet = AIVehicleList();
  fleet.Valuate(AIVehicle.GetProfitLastYear);
  local profit = 0;
  foreach (vehicle, earned in fleet) profit += earned;
  return profit > 0 ? profit / (AIR_TURNOVER_TURNS * years * peak) : 0;
}

// Jusqu'au ticket, seuls les bouts a remplacer designent les gares concernees.
function OpexAirTurnoverSites(owner)
{
  local sites = {};
  local work = AIR_UPGRADE.work;
  if ("closed" in AIR_UPGRADE && AIR_UPGRADE.closed >= 0) sites.rawset(AIR_UPGRADE.closed, true);
  if (work == null || !("to" in work)) return sites;
  local line = owner._findLineById(work.lineId);
  if (line == null) return sites;
  for (local i = 0; i < work.to.len(); i++) {
    if (work.to[i] == null || work.to[i].done) continue;
    local sid = OpexAirLineStationId(line, i);
    if (sid >= 0) sites.rawset(sid, true);
  }
  return sites;
}

function OpexAirTurnoverShares(line, sites)
{
  return sites.len() > 0 && (OpexAirLineStationId(line, 0) in sites || OpexAirLineStationId(line, 1) in sites);
}

function OpexAirTurnoverLanding(owner)
{
  local sites = OpexAirTurnoverSites(owner);
  if (sites.len() == 0) return false;
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if ("turnoverScrap" in line && line.scrapping && line.scrapVehicles.len() > 0
        && OpexAirTurnoverShares(line, sites)) return true;
  }
  return false;
}

function OpexAirTurnoverMarket(owner, cash = null, recent = null)
{
  if (owner._catalog == null || owner._lines == null || !("airCombos" in owner._catalog)
      || owner._catalog.airCombos == null) return null;
  local today = AIDate.GetCurrentDate();
  local year = AIDate.GetYear(today);
  local whole = today - AIDate.GetDate(year - 1, 1, 1);
  local mature = AIDate.GetDate(year - 2, 1, 1);
  local held = {};
  local sites = AIR_AIRPORT_UPGRADE ? OpexAirTurnoverSites(owner) : {};
  if (AIR_AIRPORT_UPGRADE) {
    if (AIR_UPGRADE.work != null) held.rawset(AIR_UPGRADE.work.lineId, true);
    if (AIR_UPGRADE.ticket != null) {
      local touched = OpexAirUpgradeTouched(owner._lines, AIR_UPGRADE.ticket);
      for (local i = 0; i < touched.len(); i++)
        if ("lineId" in touched[i]) held.rawset(touched[i].lineId, true);
    }
  }

  local costs = {};
  local feeders = OpexAirTurnoverFeeders(owner, costs);
  local market = { rows = [], actual = 0, forecast = 0, peak = OpexAirTurnoverPeak(owner._lines, today),
      price = 0, engine = -1, capital = 0, parents = 0, floor = 0 };
  if (recent != null) {
    recent.peak = market.peak;
    recent.rows = market.rows;
  }
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if (line == null || !("mode" in line) || line.mode != "air" || !("lineId" in line)
        || !("buildDate" in line) || !("distance" in line) || line.distance <= 0
        || !("vehicles" in line) || line.vehicles == null || line.vehicles.len() == 0
        || ("airDelivery" in line) || ("mailDelivery" in line)
        || (("scrapping" in line) && line.scrapping)
        || (("airMailAction" in line) && line.airMailAction != null && line.airMailAction.kind != "")) continue;
    local young = line.buildDate > mature;
    if (young && recent == null) continue;
    if (OpexAirTurnoverShares(line, sites)) continue;
    if (recent != null && !OpexTurnoverAvailable(line)) continue;
    local row = OpexAirTurnoverFleet(owner, line, whole);
    if (row == null) continue;
    if (row.intact && !(line.lineId in held) && ("rawAirRevenueAnnual" in line) && line.rawAirRevenueAnnual > 0) {
      if (recent != null) {
        recent.actual += row.revenue;
        recent.forecast += line.rawAirRevenueAnnual;
      }
      if (!young) {
        market.actual += row.revenue;
        market.forecast += line.rawAirRevenueAnnual;
      }
    }

    if (line.lineId in feeders) {
      if (feeders[line.lineId] == null) continue;
      row.profit += feeders[line.lineId];
      row.running += costs[line.lineId];
      row.parentSlots = row.count;
    }
    if (recent != null) recent.all.append(row);
    if (line.lineId in held || young) continue;
    market.parents += row.parentSlots;
    // Keep these lines in the calibration, but leave compatible pairs to
    // air_renew. Read each runway at most once across all candidate models.
    row.acceptsBig <- OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(line.stationA), AIAirport.PT_BIG_PLANE)
        && OpexAirAirportAcceptsPlane(AIAirport.GetAirportType(line.stationB), AIAirport.PT_BIG_PLANE);
    market.rows.append(row);
  }
  if (market.rows.len() == 0 || market.actual <= 0 || market.forecast <= 0
      || AIDate.GetYear(AIDate.GetCurrentDate()) != year) return null;
  market.rows.sort(OpexAirTurnoverBefore);
  if (recent != null) recent.sorted = true;
  // engine_available precede la publication asynchrone du catalogue.
  // Relire seulement les modeles et aeroports achetables au reveil.
  // Aucun site, aucune paire de villes, aucune ecriture dans la passe ordinaire.
  local catalog = owner._catalog;
  if ("_refreshAir" in catalog) {
    catalog = clone catalog;
    catalog._refreshAir();
  }
  if (!OpexAirTurnoverWake(catalog, market, cash)) return null;
  market.floor = OpexAirTurnoverFloor(owner, year, market.peak);
  return market;
}

// Each line must repay on its own before its first retirement. Spend gross
// cash cumulatively; proceeds from sales still in flight cannot be advanced.
function OpexAirTurnoverQuote(market, cash)
{
  if (market == null) return null;
  local sale = { lines = [], rows = [], slots = 0, profit = 0, cost = 0, gain = 0, parents = 0 };
  for (local i = 0; i < market.rows.len(); i++) {
    local row = market.rows[i];
    local slots = sale.slots + row.count;
    if (row.acceptsBig || slots > market.peak || slots * market.capital > cash
        || (market.engine in row.engines)) continue;
    local gain = market.price * row.count - row.profit;
    local cost = market.capital * row.count - row.resale;
    if (gain <= market.floor * row.count || gain * row.days <= cost * AIR_TURNOVER_YEAR) continue;
    sale.lines.append(row.line);
    sale.rows.append(row);
    sale.slots = slots;
    sale.profit += row.profit;
    sale.cost += cost;
    sale.gain += gain;
    sale.parents += row.parentSlots;
  }
  return sale.slots > 0 ? sale : null;
}

// Same year as GetProfitLastYear. Expenses are negative and include interest and
// maintenance. Keep covering them even before the sold fleet stops costing.
function OpexTurnoverSurplus()
{
  local net = 0;
  local elapsed = (AIDate.GetMonth(AIDate.GetCurrentDate()) - 1) / 3;
  for (local q = elapsed + 1; q <= elapsed + 4; q++)
    net += AICompany.GetQuarterlyIncome(AICompany.COMPANY_SELF, q)
        + AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, q);
  return net;
}
