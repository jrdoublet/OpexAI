// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
AIR_TURNOVER_PENDING <- null;
function OpexTurnoverEmpty()
{
  return { date = -1, year = -1, engines = -1, market = null, drain = true,
      refill = false, review = false, blocked = false, limit = -1,
      first = -1, end = -1, due = -1, slots = 0, profit = 0, sold = {}, full = -1 };
}
AIR_TURNOVER <- OpexTurnoverEmpty();

function OpexTurnoverPrice()
{
  local st = AIR_TURNOVER;
  if (!st.refill || st.market == null || st.limit != OpexTurnoverLimit()) return null;
  return st.market;
}

// Des le plein, compter les avions presents toute l'annee precedente. Les numeros de ligne
// sont monotones, tous modes confondus. Compter aussi le courrier et les
// navettes comme lors de la vente. Sans nouvelle ligne, aucun gain prouve.
function OpexTurnoverReview(owner, today)
{
  local st = AIR_TURNOVER;
  local whole = today - AIDate.GetDate(AIDate.GetYear(today) - 1, 1, 1);
  local feeders = OpexAirTurnoverFeeders(owner);
  local slots = 0, profit = 0;
  for (local i = 0; i < owner._lines.len(); i++) {
    local line = owner._lines[i];
    if (line == null || !("mode" in line) || line.mode != "air" || !("lineId" in line)
        || !("vehicles" in line) || line.vehicles == null
        || line.lineId < st.first || line.lineId >= st.end
        || ("scrapping" in line && line.scrapping)) continue;
    local previous = slots;
    local mail = ("mailPlanes" in line) ? line.mailPlanes : null;
    local n = line.vehicles.len();
    local total = n + (mail == null ? 0 : mail.len());
    for (local j = 0; j < total; j++) {
      local v = j < n ? line.vehicles[j] : mail[j - n];
      if (!AIVehicle.IsValidVehicle(v) || AIVehicle.GetAge(v) < whole) continue;
      profit += AIVehicle.GetProfitLastYear(v);
      slots++;
    }
    if (slots > previous && line.lineId in feeders && feeders[line.lineId] != null)
      profit += feeders[line.lineId];
  }
  // Places regarnies dans l'annee de la vente : la premiere annee entiere finit deux janviers plus tard.
  if (slots == 0 && AIDate.GetYear(today) <= st.full + 1) {
    st.due = AIDate.GetYear(today) + 1;
    return;
  }
  st.review = false;
  st.blocked = slots == 0 || profit * st.slots <= st.profit * slots;
  if (DECISION_LOG) OpexDecide("AIR_TURNOVER", "action=review slots=" + slots
      + " profit=" + profit + " blocked=" + (st.blocked ? 1 : 0));
}

function OpexTurnoverStart(owner, year)
{
  local st = AIR_TURNOVER;
  local cash = OpexAvailableCapital();
  local market = OpexAirTurnoverMarket(owner, cash);
  st.market = null;
  if (market == null) return;
  local quote = OpexAirTurnoverQuote(market, cash);
  if (OpexTurnoverRoom() != 0 || AIDate.GetYear(AIDate.GetCurrentDate()) != year) return;
  st.limit = OpexTurnoverLimit();
  // Ne retenir ni le classement ni les references aux lignes vendues.
  st.market = { price = market.price, actual = market.actual, forecast = market.forecast };
  if (quote == null) return;
  local surplus = OpexTurnoverSurplus();
  st.first = owner._nextLineId;
  st.sold = {};
  st.slots = 0;
  st.profit = 0;
  local parents = 0, lines = 0;
  for (local i = 0; i < quote.rows.len(); i++) {
    local row = quote.rows[i];
    local lost = row.profit + row.running;
    if (lost < 0) lost = 0;
    if (lost > surplus) continue;
    if (OpexTurnoverLimit() != st.limit || !AIEngine.IsBuildable(market.engine)
        || OpexAvailableCapital() < (st.slots + row.count) * market.capital) break;
    // Save peut survenir pendant la publication de la vente.
    local next = clone st;
    next.sold = clone st.sold;
    next.drain = true;
    next.refill = true;
    next.slots += row.count;
    next.profit += row.profit;
    foreach (e, x in row.sold) next.sold.rawset(e, true);
    AIR_TURNOVER_PENDING = { line = row.line, state = next };
    local ordered = OpexTurnoverScrap(owner, row.line, st.limit);
    if (!ordered) { AIR_TURNOVER_PENDING = null; continue; }
    st.drain = true;
    st.refill = true;
    st.slots = next.slots;
    st.sold = next.sold;
    st.profit = next.profit;
    AIR_TURNOVER_PENDING = null;
    surplus -= lost;
    parents += row.parentSlots;
    lines++;
  }
  if (DECISION_LOG) OpexDecide("AIR_TURNOVER", "action=start engine=" + market.engine
      + " price=" + market.price + " peak=" + market.peak + " lines=" + lines
      + " eligible_parents=" + market.parents + " slots=" + st.slots + " parents=" + parents + " profit=" + st.profit);
}

// Le renouvellement achete parfois avant de vendre. Le jeu compte
// alors deux avions pour une seule place durablement occupee.
function OpexTurnoverFull(owner)
{
  if (OpexTurnoverRoom() != 0) return false;
  if (owner._vehiclesToRetire != null) {
    foreach (v, ticket in owner._vehiclesToRetire)
      if (AIVehicle.IsValidVehicle(v) && AIVehicle.GetVehicleType(v) == AIVehicle.VT_AIR) return false;
  }
  return true;
}

function OpexTurnoverStep(owner, today)
{
  local st = AIR_TURNOVER;
  local year = AIDate.GetYear(today);
  if (st.drain) {
    foreach (line in owner._lines) {
      if ("turnoverScrap" in line && line.scrapping) {
        owner._scrapDeadLines(year);
        OpexAirProcessRollbacks(owner._lines);
        return;
      }
    }
    st.drain = false;
    if (st.refill && year > st.year && !("sampleDue" in st)
        && today > AIDate.GetDate(year, 1, 1)) st.sampleDue <- year + 1;
  }
  if (st.refill) {
    local stop = false;
    if (OpexTurnoverLimit() != st.limit) {
      stop = true;
    } else if (!OpexTurnoverFull(owner)) {
      // Premier passage de chaque annee apres liquidation. Ne pas extrapoler
      // sur une fraction d'annee ni sur les places d'un autre lot.
      if (year <= st.year || ("sampleDue" in st && year < st.sampleDue)) return;
      local left = OpexTurnoverRoom();
      if ("sampleDue" in st && year == st.sampleDue && "vacant" in st
          && st.vacant > 0 && left > 0 && left > st.vacant - left) stop = true;
      else {
        st.sampleDue <- year + 1;
        st.vacant <- left;
        return;
      }
    }
    if (AIR_TURNOVER_PENDING == null) AIR_TURNOVER_PENDING = { line = null, state = clone st };
    if ("sampleDue" in st) delete st.sampleDue;
    if ("vacant" in st) delete st.vacant;
    if (stop) {
      st.refill = false;
      st.blocked = true;
      st.market = null;
      if (owner._layerRevisions != null) st.engines = owner._layerRevisions.engines.air;
      AIR_TURNOVER_PENDING = null;
      return;
    }
    st.refill = false;
    st.review = true;
    st.end = owner._nextLineId;
    st.due = year;
    st.full = year;
    AIR_TURNOVER_PENDING = null;
  }
  if (!MODE_AIR || owner._catalog == null || owner._layerRevisions == null) return;
  local engines = owner._layerRevisions.engines.air;
  if (st.review) {
    if (year < st.due) return;
    if (AIR_TURNOVER_PENDING == null) AIR_TURNOVER_PENDING = { line = null, state = clone st };
    OpexTurnoverReview(owner, today);
    if (st.blocked) {
      // Un modele paru avant ce bilan ne doit pas lever le blocage.
      st.engines = engines;
    }
    AIR_TURNOVER_PENDING = null;
    if (st.review) return;
    if (st.blocked) return;
  }
  // La revision air avance sur engine_available, y compris les avant-premieres.
  if (st.engines == engines && (st.blocked || st.year == year)) return;
  if (!OpexTurnoverFull(owner)) return;
  st.engines = engines;
  st.year = year;
  st.blocked = false;
  OpexTurnoverStart(owner, year);
}

function OpexTurnoverTick()
{
  local start = AIController.GetTick();
  local today = AIDate.GetCurrentDate();
  if (AIR_TURNOVER.date != today && this._lines != null && this._taskQueue != null) {
    AIR_TURNOVER.date = today;
    try {
      OpexTurnoverStep(this, today);
    } catch (error) {
      AIR_TURNOVER_PENDING = null;
      AIR_TURNOVER.drain = true;
      AILog.Error("air_cap_turnover: " + error);
    }
  }
  return OpexTurnoverPace(this, start);
}

// Le rebut ordinaire peut oublier un avion vivant au bout du delai.
// Renouveler ce delai pour les seuls ordres de campagne, meme si le
// premier appel apres Load vient du bilan annuel et non de la file.
function OpexTurnoverKeepSales(year)
{
  for (local i = 0; i < this._lines.len(); i++) {
    local line = this._lines[i];
    if (!("turnoverScrap" in line || "turnoverFeeder" in line) || !line.scrapping
        || !("scrapStartYear" in line) || year - line.scrapStartYear < SCRAP_TIMEOUT_YEARS) continue;
    line.scrapStartYear = year;
    OpexDropFleetProjection(this, line);
    if ("turnoverFeeder" in line) {
      for (local j = 0; j < line.scrapVehicles.len(); j++) {
        local v = line.scrapVehicles[j];
        if ("_identityForeign" in this && this._identityForeign(line, v)) continue;
        OpexLineHealthSendToDepot(v, line, "scrap_resend");
      }
    }
  }
  this._turnoverBaseScrap(year);
}

// Sauvegarde courte : garder les ordres et les lignes du futur bilan.
function OpexTurnoverKeepLine(st, line)
{
  if ("turnoverScrap" in line || "turnoverFeeder" in line) return true;
  if (!st.refill && !st.review) return false;
  if ("parentAirLineId" in line) return true;
  // La reconciliation doit distinguer les autres avions du meme aeroport.
  return "mode" in line && line.mode == "air";
}

function OpexTurnoverWeakSave()
{
  local data = this._saveBeforeWeak();
  local pending = AIR_TURNOVER_PENDING;
  local st = pending != null && (pending.line == null || pending.line.scrapping) ? pending.state : AIR_TURNOVER;
  local saved = clone st;
  if (st.market != null)
    saved.market = { price = st.market.price, actual = st.market.actual, forecast = st.market.forecast };
  data.airTurnover <- saved;
  return data;
}

function OpexTurnoverWeakLoad(version, data)
{
  this._loadBeforeWeak(version, data);
  local st = OpexTurnoverEmpty();
  if ("weakYear" in AIR_TURNOVER) st.weakYear <- -1;
  AIR_TURNOVER = st;
  AIR_TURNOVER_PENDING = null;
  if (typeof data != "table" || !("airTurnover" in data) || typeof data.airTurnover != "table") return;
  local saved = data.airTurnover;
  foreach (key, value in st) {
    if (key == "weakYear" && !(key in saved)) continue;
    if (!(key in saved) || (key != "market" && typeof saved[key] != typeof value)) return;
  }
  if (saved.market != null) {
    if (typeof saved.market != "table") return;
    foreach (key in ["price", "actual", "forecast"])
      if (!(key in saved.market) || typeof saved.market[key] != "integer") return;
    if (saved.market.forecast <= 0 || saved.market.actual <= 0) return;
  }
  if ((saved.refill || saved.review) && (saved.market == null || saved.slots <= 0)) return;
  AIR_TURNOVER = clone saved;
  if ("weakYear" in st && !("weakYear" in saved)) AIR_TURNOVER.weakYear <- -1;
  // Les deux sauvegardes courantes conservent la revision, y compris
  // un vrai changement de moteur survenu depuis le dernier passage.
  if (!("savedLayerRevisions" in data) || typeof data.savedLayerRevisions != "table"
      || !("engines_air" in data.savedLayerRevisions))
    AIR_TURNOVER.engines = this._layerRevisions.engines.air;
  AIR_TURNOVER.drain = true;
  AIR_TURNOVER.date = -1;
}

function OpexTurnoverInstall()
{
  OpexTurnoverReserveInstall();
  OpexAI._saveBeforeWeak <- OpexAI.Save;
  OpexAI.Save <- OpexTurnoverWeakSave;
  OpexAI._loadBeforeWeak <- OpexAI.Load;
  OpexAI.Load <- OpexTurnoverWeakLoad;
  ::OpexAirContinueRebuildBeforeTurnover <- OpexAirContinueRebuild;
  ::OpexAirContinueRebuild = OpexTurnoverRebuild;
  OpexAI._reconcileBeforeTurnover <- OpexAI._reconcileAfterLoad;
  OpexAI._reconcileAfterLoad <- OpexTurnoverRestoreSales;
  OpexAI._turnoverBaseScrap <- OpexAI._opcodeScrapLines;
  OpexAI._opcodeScrapLines <- OpexTurnoverKeepSales;
  OpexAI._turnoverBaseTick <- OpexAI._runNextTaskWithSlackLedger;
  OpexAI._runNextTaskWithSlackLedger <- OpexTurnoverTick;
}
