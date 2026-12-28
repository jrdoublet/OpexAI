// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Genere par sweeps/rail_weak_slope_generate.py : ne pas editer. rail_weak_slope bit 2 (diagnostic).
 * FindPath et _PushExits de rail_path/rail_path.nut (OpexRailPath) et de rail_path/price.nut
 * (OpexRailTerrainPath), ou la pente relevee de V294j (cost.slope pose par OpexRailApplySlopeEngineCosts,
 * builder_rail.nut) n'est payee qu'aux pas ou AAAHogEx la paie (pathfinder.nut:675-690) : pas d'une case,
 * hauteur maximale de la case neuve et de celle situee _wsMax + 1 cases plus haut dans le chemin,
 * ecart d'au moins _wsMax niveaux dans un sens ou dans l'autre. Ce pas paie alors _wsCost a la place
 * de la pente de la base (cost.slope, piece droite sur pente) ; les autres pas paient la base.
 * _wsMax = 0 : la recherche de la classe mere, appelee telle quelle. */
class OpexRailWeakSlopePath extends OpexRailPath
{
  _wsMax = 0;
  _wsCost = 0;
  _wsH = null;
  _WsBaseFindPath = OpexRailPath.FindPath;
  _WsBasePushExits = OpexRailPath._PushExits;

  /* Hauteur de la case `levels` noeuds avant n (case t[levels + 1] d'AAAHogEx, pathfinder.nut:677),
   * -1 si le chemin est plus court (noeud 0 : avant la racine). */
  function _WsAncestorHeight(n, levels)
  {
    local pars = this._par;
    local a = n;
    for (local i = 0; i < levels; i++) {
      a = pars[a];
      if (a <= 0) return -1;
    }
    local t = this._tile[a];
    if (t in this._wsH) return this._wsH[t];
    local h = this._WsHeight(t);
    return h;
  }

  function _WsHeight(t)
  {
    local h = AITile.GetMaxHeight(t);
    this._wsH[t] <- h;
    return h;
  }

  function FindPath(iterations)
  {
    if (this._wsMax == 0) {
      local r = this._WsBaseFindPath(iterations);
      return r;
    }
    this._consumed = 0;
    if (this._finished) return this._result;
    if (this._open == null) return null;
    if (iterations < 1) iterations = 1;
    local mark = DECISION_LOG ? OpexOpsMeasureBegin() : null;
    local open = this._open;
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
    local wsMax = this._wsMax;
    local wsCost = this._wsCost;
    local wsH = this._wsH;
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
      local wsA = this._WsAncestorHeight(n, wsMax);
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
        local wsHit = false;
        if (wsA >= 0) {
          local wh = (nt in wsH) ? wsH[nt] : this._WsHeight(nt);
          if (wh - wsA >= wsMax || wsA - wh >= wsMax) wsHit = true;
        }
        if (free == 0) {
          this._nTests++;
          if (!AIRail.BuildRail(pt, t, nt)) continue;
          ng += extra;
          if (dn == d1 && !wsHit) ng += extraStraight;
        }
        if (wsHit) ng += wsCost;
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
    if (this._wsMax == 0) {
      this._WsBasePushExits(n, t, c, g, free, pt, extra, extraStraight);
      return;
    }
    local wsMax = this._wsMax;
    local wsA = this._WsAncestorHeight(n, wsMax);
    /* RAIL_ABND_PROBE : issue de chaque lead d'arrivee developpe (decision_log seulement). */
    local dbg = DECISION_LOG ? this._dbg : null;
    if (dbg != null) {
      dbg.gExp++;
      if ((c & OPEX_RP_STRUCT) != 0) dbg.gStruct++;
    }
    if ((c & OPEX_RP_STRUCT) != 0) return;
    local exits = this._goalExits[t];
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
      local wsHit = false;
      if (wsA >= 0) {
        local wh = (ex in this._wsH) ? this._wsH[ex] : this._WsHeight(ex);
        if (wh - wsA >= wsMax || wsA - wh >= wsMax) wsHit = true;
      }
      if (free == 0) {
        this._nTests++;
        if (!AIRail.BuildRail(pt, t, ex)) continue;
        ng += extra;
        if (dir == d1 && !wsHit) ng += extraStraight;
      }
      if (wsHit) ng += this._wsCost;
      if (this._guide != null) ng = (ex in this._guide) ? g + (ng - g) / 2 : g + (ng - g) * 2;
      if (dbg != null && ng > this._maxCost) dbg.xCost++;
      if (ng > this._maxCost) continue;
      local m = this._AddNode(ex, n, ng, OPEX_RP_EXIT | cc0 | dir);
      this._open.AddItem(-m, ng);
      if (dbg != null) dbg.xPush++;
    }
  }
}

class OpexRailWeakSlopeTerrainPath extends OpexRailTerrainPath
{
  _wsMax = 0;
  _wsCost = 0;
  _wsH = null;
  _WsBaseFindPath = OpexRailTerrainPath.FindPath;
  _WsBasePushExits = OpexRailTerrainPath._PushExits;

  /* Hauteur de la case `levels` noeuds avant n (case t[levels + 1] d'AAAHogEx, pathfinder.nut:677),
   * -1 si le chemin est plus court (noeud 0 : avant la racine). */
  function _WsAncestorHeight(n, levels)
  {
    local pars = this._par;
    local a = n;
    for (local i = 0; i < levels; i++) {
      a = pars[a];
      if (a <= 0) return -1;
    }
    local t = this._tile[a];
    if (t in this._wsH) return this._wsH[t];
    local h = this._WsHeight(t);
    return h;
  }

  function _WsHeight(t)
  {
    local h = AITile.GetMaxHeight(t);
    this._wsH[t] <- h;
    return h;
  }

  function FindPath(iterations)
  {
    if (this._wsMax == 0) {
      local r = this._WsBaseFindPath(iterations);
      return r;
    }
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
    local wsMax = this._wsMax;
    local wsCost = this._wsCost;
    local wsH = this._wsH;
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
      local wsA = this._WsAncestorHeight(n, wsMax);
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
        local wsHit = false;
        if (wsA >= 0) {
          local wh = (nt in wsH) ? wsH[nt] : this._WsHeight(nt);
          if (wh - wsA >= wsMax || wsA - wh >= wsMax) wsHit = true;
        }
        if (flat != null && free == OPEX_RP_PLAIN) {
          ng += (t in flat) ? flat[t] : this._Ground(this._tile[this._par[n]], t, nt, free);
        }
        if (free == 0) {
          local fee = this._Ground(pt, t, nt, free);
          if (fee < 0) continue;
          ng += fee;
          ng += extra;
          if (dn == d1 && !wsHit) ng += extraStraight;
        }
        if (wsHit) ng += wsCost;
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
    if (this._wsMax == 0) {
      this._WsBasePushExits(n, t, c, g, free, pt, extra, extraStraight);
      return;
    }
    local wsMax = this._wsMax;
    local wsA = this._WsAncestorHeight(n, wsMax);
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
      local wsHit = false;
      if (wsA >= 0) {
        local wh = (ex in this._wsH) ? this._wsH[ex] : this._WsHeight(ex);
        if (wh - wsA >= wsMax || wsA - wh >= wsMax) wsHit = true;
      }
      if (flat != null && free == OPEX_RP_PLAIN) {
        ng += (t in flat) ? flat[t] : this._Ground(this._tile[this._par[n]], t, ex, free);
      }
      if (free == 0) {
        local fee = this._Ground(pt, t, ex, free);
        if (fee < 0) continue;
        ng += fee;
        ng += extra;
        if (dir == d1 && !wsHit) ng += extraStraight;
      }
      if (wsHit) ng += this._wsCost;
      if (this._guide != null) ng = (ex in this._guide) ? g + (ng - g) / 2 : g + (ng - g) * 2;
      if (dbg != null && ng > this._maxCost) dbg.xCost++;
      if (ng > this._maxCost) continue;
      local m = this._AddNode(ex, n, ng, OPEX_RP_EXIT | cc0 | dir);
      this._open.AddItem(-m, ng);
      if (dbg != null) dbg.xPush++;
    }
  }
}
