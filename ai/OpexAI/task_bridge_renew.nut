// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* V259 : renouvellement des ponts dont la vitesse limite bride les vehicules.
 * Declenche a l'apparition d'un nouveau type de pont (AIBridgeList comparee a la precedente).
 * Au plus un pont evalue/remplace par passage de la file reactive (curseur).
 * Decision economique sans nombre arbitraire :
 *   - remplacer si vitesse pont < vitesse max des vehicules ET si un modele plus rapide existe pour la longueur
 *   - recette additionnelle = part du cycle gagnee x recette brute de la ligne
 *   - payer si la marge calibree et le score sont positifs et si la caisse suffit
 *   - priorite aux ponts des lignes les plus rentables
 * Zero opcode au defaut hors garde O(1). */

function OpexBridgeRenewCompare(a, b)
{
  if (a.profit > b.profit) return -1;
  if (a.profit < b.profit) return 1;
  return 0;
}

function OpexBridgeRenewSaveQueue(queue)
{
  if (queue == null) return [];
  local out = [];
  foreach (item in queue) {
    if (item == null || !("bridge" in item) || item.bridge == null) continue;
    local b = item.bridge;
    out.append({
      lineId = ("lineId" in item) ? item.lineId : -1,
      profit = ("profit" in item) ? item.profit : 0,
      start = b.start,
      end = b.end,
      vtype = b.vtype,
      railType = ("railType" in b) ? b.railType : -1
    });
  }
  return out;
}

function OpexBridgeRenewLoadQueue(data, lines)
{
  if (data == null) return [];
  local out = [];
  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  foreach (item in data) {
    if (item == null || !("start" in item) || !("end" in item)) continue;
    if (!AIBridge.IsBridgeTile(item.start) || AIBridge.GetOtherBridgeEnd(item.start) != item.end) continue;
    if (AITile.GetOwner(item.start) != self) continue;
    local line = null;
    if (lines != null) {
      foreach (l in lines) {
        if (l != null && typeof l == "table" && ("lineId" in l) && l.lineId == item.lineId) {
          line = l;
          break;
        }
      }
    }
    if (line == null) continue;
    out.append({
      bridge = { start = item.start, end = item.end, vtype = item.vtype, railType = item.railType },
      line = line,
      lineId = item.lineId,
      profit = item.profit
    });
  }
  return out;
}

function OpexBridgeRenewLineProfit(line)
{
  if (line == null) return 0;
  local profit = 0;
  if (("vehicles" in line) && line.vehicles != null) {
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) profit += AIVehicle.GetProfitLastYear(v);
    }
  }
  if (profit <= 0 && ("predicted" in line) && line.predicted != null && line.predicted > 0) {
    profit = line.predicted;
  }
  return profit;
}

function OpexBridgeRenewLineMaxSpeed(line)
{
  if (line == null || typeof line != "table") return 0;
  local maxSp = 0;
  if (("vehicles" in line) && line.vehicles != null) {
    foreach (v in line.vehicles) {
      if (AIVehicle.IsValidVehicle(v)) {
        local sp = AIEngine.GetMaxSpeed(AIVehicle.GetEngineType(v));
        if (sp > maxSp) maxSp = sp;
      }
    }
  }
  if (maxSp <= 0) {
    local locoId = OpexRailEngineOf(line);
    if (locoId != null && AIEngine.IsValidEngine(locoId)) {
      maxSp = AIEngine.GetMaxSpeed(locoId);
    } else if (("loco" in line) && typeof line.loco == "table" && ("speed" in line.loco) && line.loco.speed != null) {
      maxSp = line.loco.speed;
    }
  }
  if (maxSp <= 0 && ("effectiveSpeed" in line) && line.effectiveSpeed != null) {
    maxSp = line.effectiveSpeed;
  }
  return maxSp;
}

function OpexBridgeRenewMeasureCost(vtype, newBridgeType, start, end)
{
  local currentRailType = (vtype == AIVehicle.VT_RAIL) ? AIRail.GetCurrentRailType() : null;
  local bridgeRailType = (vtype == AIVehicle.VT_RAIL) ? AIRail.GetRailType(start) : null;
  if (vtype == AIVehicle.VT_RAIL && bridgeRailType != null && currentRailType != bridgeRailType) {
    AIRail.SetCurrentRailType(bridgeRailType);
  }
  local account = AIAccounting();
  {
    local testMode = AITestMode();
    AIBridge.BuildBridge(vtype, newBridgeType, start, end);
  }
  local cost = account.GetCosts();
  if (vtype == AIVehicle.VT_RAIL && currentRailType != null && currentRailType != bridgeRailType) {
    AIRail.SetCurrentRailType(currentRailType);
  }
  return cost;
}

function OpexAI::_bridgeRenewScanTypes()
{
  if (BRIDGE_RENEW_MODE == 0) return;
  local date = AIDate.GetCurrentDate();
  local ym = AIDate.GetYear(date) * 12 + AIDate.GetMonth(date);
  if (this._v259LastCheckMonth == ym) return;
  this._v259LastCheckMonth = ym;

  local bridgeList = AIBridgeList();
  local curCount = bridgeList.Count();
  if (this._v259KnownBridgesCount < 0) {
    this._v259KnownBridgesCount = curCount;
    return;
  }
  if (curCount > this._v259KnownBridgesCount) {
    this._v259KnownBridgesCount = curCount;
    this._bridgeRenewPrepareQueue();
    this._enqueueReactive("v259_bridge", "v259_bridge", null);
  }
}

function OpexAI::_bridgeRenewPrepareQueue()
{
  this._v259Queue = [];
  this._v259Cursor = 0;
  if (this._lines == null) return;

  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  foreach (line in this._lines) {
    if (line == null) continue;
    if (("scrapping" in line) && line.scrapping) continue;
    if (!("bridges" in line) || line.bridges == null || line.bridges.len() == 0) continue;

    local profit = OpexBridgeRenewLineProfit(line);
    local lineId = ("lineId" in line) ? line.lineId : -1;
    foreach (b in line.bridges) {
      if (b == null) continue;
      if (!AIBridge.IsBridgeTile(b.start) || AIBridge.GetOtherBridgeEnd(b.start) != b.end) continue;
      if (AITile.GetOwner(b.start) != self) continue;
      this._v259Queue.append({
        bridge = b,
        line = line,
        lineId = lineId,
        profit = profit
      });
    }
  }

  this._v259Queue.sort(OpexBridgeRenewCompare);
}

function OpexAI::_bridgeRenewStepQueue()
{
  if (BRIDGE_RENEW_MODE == 0) return true;
  if (this._v259Queue == null || this._v259Cursor >= this._v259Queue.len()) {
    this._v259Queue = [];
    this._v259Cursor = 0;
    return true;
  }

  local item = this._v259Queue[this._v259Cursor];
  this._v259Cursor++;

  this._bridgeRenewEvalAndBuild(item);

  if (this._v259Cursor < this._v259Queue.len()) {
    this._enqueueReactive("v259_bridge", "v259_bridge", null);
  } else {
    this._v259Queue = [];
    this._v259Cursor = 0;
  }
  return true;
}

function OpexAI::_bridgeRenewEvalAndBuild(item)
{
  if (item == null || !("bridge" in item) || item.bridge == null || !("line" in item) || item.line == null) return;
  local b = item.bridge;
  local line = item.line;
  local lineId = item.lineId;
  local start = b.start;
  local end = b.end;
  local vtype = b.vtype;

  local self = AICompany.ResolveCompanyID(AICompany.COMPANY_SELF);
  if (!AIBridge.IsBridgeTile(start) || AIBridge.GetOtherBridgeEnd(start) != end || AITile.GetOwner(start) != self) return;

  local oldBridgeType = AIBridge.GetBridgeType(start);
  local oldSpeed = AIBridge.GetMaxSpeed(oldBridgeType);
  local maxVehSpeed = OpexBridgeRenewLineMaxSpeed(line);

  local bridgeDist = AIMap.DistanceManhattan(start, end);
  local len = bridgeDist + 1;
  local bridges = AIBridgeList_Length(len);
  if (bridges.IsEmpty()) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=-1 new_speed=-1 cost=0 gain=0 decision=skip_speed");
    return;
  }
  OpexBridgeSortBySpeed(bridges);
  local bestBridgeType = bridges.Begin();
  local bestSpeed = AIBridge.GetMaxSpeed(bestBridgeType);

  if (oldSpeed >= maxVehSpeed || bestSpeed <= oldSpeed) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=0 gain=0 decision=skip_speed");
    return;
  }

  local newSpeed = (bestSpeed < maxVehSpeed) ? bestSpeed : maxVehSpeed;
  if (newSpeed <= oldSpeed) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=0 gain=0 decision=skip_speed");
    return;
  }

  local traversals = (("doubleTrack" in line) && line.doubleTrack == 1) ? 1 : 2;
  local oldDays = (traversals * bridgeDist).tofloat() / (0.036 * oldSpeed);
  local newDays = (traversals * bridgeDist).tofloat() / (0.036 * newSpeed);
  local savedDays = oldDays - newDays;

  local cycleDays = 0.0;
  if (("predOneWayDays" in line) && line.predOneWayDays != null && line.predOneWayDays > 0) {
    cycleDays = 2.0 * line.predOneWayDays;
  } else if (("distance" in line) && line.distance > 0 && maxVehSpeed > 0) {
    cycleDays = (2.0 * line.distance).tofloat() / (0.036 * maxVehSpeed);
  }
  if (cycleDays < 1.0) cycleDays = 1.0;

  local cycleFraction = savedDays / cycleDays;
  local revenue = OpexBridgeRenewLineProfit(line);
  local cost = OpexBridgeRenewMeasureCost(vtype, bestBridgeType, start, end);
  if (cost <= 0) cost = AIBridge.GetPrice(bestBridgeType, len);

  /* Rotation plus courte : recette additionnelle sur la meme ligne, sans
   * depense courante nouvelle ni amortissement du pont (infrastructure). */
  if (("vehicles" in line) && line.vehicles != null)
    foreach (vehicle in line.vehicles)
      if (AIVehicle.IsValidVehicle(vehicle)) revenue += AIVehicle.GetRunningCost(vehicle);
  local mode = vtype == AIVehicle.VT_RAIL ? "rail" : "road";
  local project = OpexEstimVProject(mode, cycleFraction * revenue, 0, 0, cost,
      -1, null, line.distance);
  OpexEstimVLog("V259", lineId, project);
  local gain = project.deltaP;
  local estimViable = project.deltaP > 0 && project.score > 0;
  if (!estimViable) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=" + cost + " gain=" + gain + " decision=skip_unprofitable");
    return;
  }

  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  if (cost > 0 && cash < cost) {
    if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
      + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
      + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
      + " cost=" + cost + " gain=" + gain + " decision=skip_cash");
    return;
  }

  local currentRailType = (vtype == AIVehicle.VT_RAIL) ? AIRail.GetCurrentRailType() : null;
  local bridgeRailType = (vtype == AIVehicle.VT_RAIL) ? AIRail.GetRailType(start) : null;
  if (vtype == AIVehicle.VT_RAIL && bridgeRailType != null && currentRailType != bridgeRailType) {
    AIRail.SetCurrentRailType(bridgeRailType);
  }
  local built = AIBridge.BuildBridge(vtype, bestBridgeType, start, end);
  if (vtype == AIVehicle.VT_RAIL && currentRailType != null && currentRailType != bridgeRailType) {
    AIRail.SetCurrentRailType(currentRailType);
  }

  local decision = built ? "renew" : "failed";
  if (DECISION_LOG) OpexDecide("V259_BRIDGE", "line=" + lineId + " tiles=" + start + "->" + end
    + " old_type=" + oldBridgeType + " old_speed=" + oldSpeed
    + " new_type=" + bestBridgeType + " new_speed=" + bestSpeed
    + " cost=" + cost + " gain=" + gain + " decision=" + decision);
}
