// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Prix des ouvrages et du sol dans l'A* rail (ancien rail_trace_price, fige a 23
 * le 20/12 : ouvrages, sol, heuristique, capital < dette). Cache local a une
 * recherche, reconstruit aussi en cas de relance. */
/* La voie 2 specialise cette classe plus tard dans OpexLoadSettings.
 * Conserver la classe initiale pour les appels directs a ses methodes. */
OpexRailUnpricedPath <- OpexRailPath;

/* Capital mobilisable apres extinction de la dette. Choisir une seule
 * classe par recherche, y compris si la caisse change entre tranches. */
function OpexRailCapitalPathfinder()
{
  if (OpexAvailableCapital() >= AICompany.GetLoanAmount()) return OpexRailUnpricedPath();
  return OpexRailPricedClass();
}

function OpexRailTracePriceInstall()
{
  // La voie 2 specialisee garde ses regles de franchissement sans tarification.
  ::OpexRailPricedClass <- OpexRailTerrainPath;
  ::OpexNewRailPathfinder = OpexRailCapitalPathfinder;
}

/* Historique de session reconstruit apres Load. Les montants nus ponderent
 * les observations par longueur et tarif de la voie au moment de la pose. */
OPEX_PRICE_HISTORY = { bare = 0, works = 0, ground = 0 };

function OpexRailPriceBegin(costs, tiles)
{
  return { meter = costs, start = costs.GetCosts(), works = 0,
      ordinary = tiles.len() - 2, span = 0 };
}

function OpexRailPriceRecord(bill)
{
  local unit = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_TRACK);
  local bare = unit * (bill.ordinary + bill.span);
  if (bare <= 0) return;
  local works = bill.works - bill.span * unit;
  local ground = bill.meter.GetCosts() - bill.start - bill.works - bill.ordinary * unit;
  local history = OPEX_PRICE_HISTORY;
  history.bare += bare;
  if (works > 0) history.works += works;
  if (ground > 0) history.ground += ground;
}

class OpexRailPricePath extends OpexRailPath
{
  _unit = 0;
  _bridges = null;
  _tunnels = null;
  _flat = null;
  _fromTile = -1;

  /* Alias des methodes de la classe mere. L'appel par la fonction native
   * "call" est interdit ici : sous un cadre natif, OpenTTD refuse toute
   * commande, meme en AITestMode (BuildTunnel de _FindTunnel, banc #203). */
  _UnpricedPrepare = OpexRailUnpricedPath._Prepare;
  _UnpricedFindTunnel = OpexRailUnpricedPath._FindTunnel;
  _UnpricedPushStruct = OpexRailUnpricedPath._PushStruct;
  _UnpricedStructCost = OpexRailUnpricedPath._StructCost;

  function _Prepare()
  {
    this._UnpricedPrepare();
    this._unit = AIRail.GetBuildCost(AIRail.GetCurrentRailType(), AIRail.BT_TRACK);
    /* Ajouter le supplement une seule fois, meme au poids adaptatif.
     * A froid : un franchissement minimal (deux tetes et un obstacle)
     * sur la distance a parcourir, et deblaiement d'herbe par case. */
    if (this._unit > 0 && this.cost.astar_weight_pct > 0) {
      local history = OPEX_PRICE_HISTORY;
      local bare = history.bare;
      local premium = history.works + history.ground;
      if (bare == 0) {
        local span = 3;
        local cells = this._v214RouteDist < span ? span : this._v214RouteDist;
        bare = cells * this._unit;
        local model = this._BridgeType(span);
        if (model >= 0) {
          local deck = AIBridge.GetPrice(model, span);
          if (deck > 0) premium += deck;
        }
        local clear = AITile.GetBuildCost(AITile.BT_CLEAR_GRASS);
        if (clear > 0) premium += cells * clear;
      }
      this._aW += premium * this._costTile / bare;
    }
    this._bridges = {};
    this._tunnels = {};
    this._flat = {};
  }

  /* Pas de tarif tunnel dans NoAI. Isoler la commande deja testee sous AITestMode.
   * Le relief des tetes peut differer a longueur egale : cache par entree. */
  function _FindTunnel(t)
  {
    local account = AIAccounting();
    local far = this._UnpricedFindTunnel(t);
    if (far >= 0) {
      local length = AIMap.DistanceManhattan(t, far) + 1;
      this._tunnels[t] <- account.GetCosts() - length * this._unit;
    }
    return far;
  }

  function _PushStruct(n, t, far, c, g, isBridge)
  {
    this._fromTile = t;
    this._UnpricedPushStruct(n, t, far, c, g, isBridge);
  }

  /* CmdBuildBridge facture le tablier EN PLUS du rail. Le pas d'entree
   * et celui de sortie paient les tetes. Remplacer les forfaits V294,
   * en gardant la longueur nue et les penalites de conduite. */
  function _StructCost(len, isBridge)
  {
    if (this._unit <= 0)
      return this._UnpricedStructCost(len, isBridge);
    local amount = -1;
    if (isBridge) {
      if (!(len in this._bridges)) {
        local model = this._BridgeType(len + 1);
        this._bridges[len] <- model < 0 ? -1 : AIBridge.GetPrice(model, len + 1);
      }
      amount = this._bridges[len];
    } else if (this._fromTile in this._tunnels) {
      amount = this._tunnels[this._fromTile];
    }
    if (amount < 0) return this._UnpricedStructCost(len, isBridge);
    return (len - 1) * this._costTile + amount * this._costTile / this._unit;
  }
}

class OpexRailTerrainPath extends OpexRailPricePath
{
  /* Sur plat, le deblaiement est commun aux directions. Sur pente ou route,
   * reutiliser le test obligatoire de chaque piece (fondation selon son axe).
   * Un echec sur plat garde la validation tardive de la classe mere. */
  function _Ground(pt, t, nt, free)
  {
    local account = AIAccounting();
    this._nTests++;
    if (!AIRail.BuildRail(pt, t, nt)) return free == 0 ? -1 : 0;
    local excess = account.GetCosts() - this._unit;
    local score = (this._unit > 0 && excess > 0) ? excess * this._costTile / this._unit : 0;
    if (free != 0) this._flat[t] <- score;
    return score;
  }

  // BEGIN generated
  function FindPath(iterations)
  {
    this._consumed = 0;
    if (this._finished) return this._result;
    if (this._open == null) return null;
    if (iterations < 1) iterations = 1;
    local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
    local open = this._open;
    local flat = this._flat;
    local tiles = this._tile;
    local pars = this._par;
    local gs = this._g;
    local codes = this._code;
    local tab = this._tab;
    local gFirst = this._gFirst;
    local goals = this._goalExits;
    local trans = this._trans;
    local nexts = this._next;
    local bitOf = this._bitOf;
    local closeOf = this._closeOf;
    local offs = this._offs;
    local maxCost = this._maxCost;
    local guided = this._guide != null;
    local srcStruct = this._sourceStructs;
    /* RAIL_ABND_PROBE : suivi par noeud developpe sous decision_log seulement. */
    local dbg = (DECISION_LOG && this._goalCount > 0) ? this._dbg : null;
    /* Tests de pose (pentes, routes, ponts, tunnels) : jamais de construction reelle. */
    local testMode = AITestMode();
    local pops = 0;
    while (pops < iterations) {
      local id = open.Begin();
      if (id >= 0) {
        /* Identifiants toujours negatifs : file vide, tout l'atteignable sous max_cost est vu. */
        this._finished = true;
        this._result = null;
        break;
      }
      open.RemoveItem(id);
      pops++;
      local n = -id;
      local c = codes[n];
      /* Sortie de quai : le chemin complet le moins cher sort ici (point 12). Une relance
       * (point 6) remplace toutes les tables : la tranche s'arrete la. */
      if (c >= OPEX_RP_EXIT) {
        this._Complete(n);
        break;
      }
      local t = tiles[n];
      local ent = tab[t];
      if ((ent & bitOf[c]) != 0) {
        if (dbg != null && (t in goals)) dbg.gClosed++;
        continue;
      }
      local g = gs[n];
      if ((ent & OPEX_RP_CLOSED) == 0) {
        gFirst[t] <- g;
      } else {
        local gf = gFirst[t];
        if (g < gf) {
          gFirst[t] = g;
        } else {
          /* Anti-boucle : un ancetre sur t a un g >= gf ; au-dessous, inutile de remonter. */
          local a = pars[n];
          local steps = 0;
          while (a > 0 && gs[a] >= gf && tiles[a] != t) {
            a = pars[a];
            steps++;
          }
          this._nScans++;
          this._nScanSteps += steps;
          if (a > 0 && tiles[a] == t) {
            if (dbg != null && (t in goals)) dbg.gLoop++;
            continue;
          }
        }
      }
      tab[t] = ent | closeOf[c];
      if (dbg != null) {
        local dg = this._CellMin(t % this._mx, t / this._mx);
        if (dbg.near < 0 || dg < dbg.near) {
          dbg.near = dg;
          dbg.tile = t;
          dbg.nearIter = dbg.pops + pops;
        }
      }

      local d1 = c & 3;
      local cb = c << 2;
      local cc0 = (c & 15) << 2;
      /* Tuile plate et constructible, ou tete de sortie d'ouvrage : aucun test de pose. */
      local free = (ent & OPEX_RP_PLAIN) | (c & OPEX_RP_STRUCT);
      local pt = -1;
      local extra = 0;
      local extraStraight = 0;
      if (free == 0) {
        pt = tiles[pars[n]];
        /* Bits 3-4 : axes ou la voie droite monte (point 7) ; want = axe du pas d'entree. */
        local ax = (ent >> 3) & 3;
        local want = (d1 >> 1) + 1;
        if ((ent & 3) == OPEX_RP_ROAD) extra = this._costCrossing;
        else if (ax == want && (g > 0 || srcStruct)) this._TryTunnel(n, t, c, g);
        if ((ax & want) != 0) extraStraight = this._costSlope;
      }
      foreach (dn in nexts[c]) {
        local nt = t + offs[dn];
        local e2 = (nt in tab) ? tab[nt] : this._Probe(nt);
        /* Obstacle, route ou cote devant : pont tente tout droit (point 8). */
        if ((e2 & (OPEX_RP_LAND | OPEX_RP_COAST)) != OPEX_RP_LAND) {
          if (dn == d1 && free < OPEX_RP_STRUCT && (ent & 3) != OPEX_RP_ROAD && (g > 0 || srcStruct))
            this._TryBridge(n, t, c, g);
          if ((e2 & 3) == 0) continue;
        }
        local cc = cc0 | dn;
        if ((e2 & bitOf[cc]) != 0) continue;
        local ng = g + trans[cb + dn];
        if (flat != null && free == OPEX_RP_PLAIN) {
          ng += (t in flat) ? flat[t] : this._Ground(this._tile[this._par[n]], t, nt, free);
        }
        if (free == 0) {
          local fee = this._Ground(pt, t, nt, free);
          if (fee < 0) continue;
          ng += fee;
          ng += extra;
          if (dn == d1) ng += extraStraight;
        }
        if (guided) ng = ((e2 & OPEX_RP_GUIDE) != 0) ? g + (ng - g) / 2 : g + (ng - g) * 2;
        if (ng > maxCost) continue;
        local m = tiles.len();
        tiles.push(nt);
        pars.push(n);
        gs.push(ng);
        codes.push(cc);
        open.AddItem(-m, ng + (e2 >> OPEX_RP_H_SHIFT));
      }
      if (t in goals) this._PushExits(n, t, c, g, free, pt, extra, extraStraight);
    }
    if (!this._finished) this._CompleteAtHead();
    this._consumed = pops;
    this._nPops += pops;
    if (dbg != null) dbg.pops += pops;
    if (mark != null) this._nOps += OpexOpsMeasureEnd(mark);
    if (!this._finished) return false;
    this._LogEnd(this._result == null ? "NOPA" : "OK");
    this._open = null;
    return this._result;
  }

  function _PushExits(n, t, c, g, free, pt, extra, extraStraight)
  {
    /* RAIL_ABND_PROBE : issue de chaque lead d'arrivee developpe (decision_log seulement). */
    local dbg = DECISION_LOG ? this._dbg : null;
    if (dbg != null) {
      dbg.gExp++;
      if ((c & OPEX_RP_STRUCT) != 0) dbg.gStruct++;
    }
    if ((c & OPEX_RP_STRUCT) != 0) return;
    local exits = this._goalExits[t];
    local flat = this._flat;
    local cb = c << 2;
    local cc0 = (c & 15) << 2;
    local d1 = c & 3;
    for (local i = 0; i < exits.len(); i += 2) {
      local ex = exits[i];
      local dir = exits[i + 1];
      local step = this._trans[cb + dir];
      /* Piece d'essai refusee : xBuild = xSeen - xTrans - xCost - xPush (OpexRailAbndProbeLog). */
      if (dbg != null) {
        dbg.xSeen++;
        if (step < 0) dbg.xTrans++;
      }
      if (step < 0) continue;
      local ng = g + step;
      if (flat != null && free == OPEX_RP_PLAIN) {
        ng += (t in flat) ? flat[t] : this._Ground(this._tile[this._par[n]], t, ex, free);
      }
      if (free == 0) {
        local fee = this._Ground(pt, t, ex, free);
        if (fee < 0) continue;
        ng += fee;
        ng += extra;
        if (dir == d1) ng += extraStraight;
      }
      if (this._guide != null) ng = (ex in this._guide) ? g + (ng - g) / 2 : g + (ng - g) * 2;
      if (dbg != null && ng > this._maxCost) dbg.xCost++;
      if (ng > this._maxCost) continue;
      local m = this._AddNode(ex, n, ng, OPEX_RP_EXIT | cc0 | dir);
      this._open.AddItem(-m, ng);
      if (dbg != null) dbg.xPush++;
    }
  }
  // END generated
}
