// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* v233l_track2_bridge : la voie 2 d'une ligne GOOD longue peut franchir la voie 1 par un
 * pont court (docs/journaux/fable_deuxieme_voie_20261125.md).
 *
 * Charge par settings.nut seulement quand le reglage vaut 1. A 0 ce fichier n'est jamais
 * compile : rail_path/rail_path.nut reste la seule classe d'A*, OpexNewRailPathfinder et
 * OpexV233LPlanDoubleTrack gardent leur code d'origine.
 *
 * Cause visee : la tete de quai secondaire est souvent du mauvais cote de la voie 1 (poche
 * fermee). La voie 1 est interdite en bloc a la voie 2 (OpexV190PlanDoubleTrack), et
 * OpexRailPath._FindBridge refuse d'enjamber une tuile interdite : aucun chemin n'existe.
 * AAAHogEx franchit sa premiere voie par un pont perpendiculaire (pathfinder.nut,
 * _CanChangeBridge). Ici c'est la voie 2 qui passe au-dessus : la voie 1 reste un rail
 * simple, sans croisement a niveau ni signal partage.
 *
 * Portee : uniquement pendant OpexV233LPlanDoubleTrack (table OPEX_T2X_TILES non nulle).
 * Toute autre recherche recoit un OpexRailPath ordinaire. */

/* Tuiles de voie 1 qu'un pont de voie 2 peut enjamber ; null hors planification. */
OPEX_T2X_TILES <- null;
/* Reference des fonctions d'origine, prises une seule fois au chargement. */
OpexT2XBasePlan <- OpexV233LPlanDoubleTrack;
OpexT2XBaseFactory <- OpexNewRailPathfinder;

class OpexRailPathCross extends OpexRailPath
{
  /* Tuiles de voie 1 enjambees par le dernier _FindBridge reussi. */
  _x2Over = 0;
  /* Surcout d'un franchissement, en plus du pont : le detour reste prefere jusqu'a six
   * tuiles de plus. */
  _x2Penalty = 600;
  /* Une voie 1 en diagonale occupe au plus deux tuiles consecutives d'un meme axe. */
  _x2MaxOver = 2;

  /* Meme cache que la classe mere ; un franchissement y est note -(far + 2). */
  function _TryBridge(n, t, c, g)
  {
    local d1 = c & 3;
    local key = t * 4 + d1;
    local far = -1;
    if (key in this._bridgeAt) {
      far = this._bridgeAt[key];
    } else {
      this._x2Over = 0;
      far = this._FindBridge(t, d1);
      if (far >= 0 && this._x2Over > 0) far = -(far + 2);
      this._bridgeAt[key] <- far;
    }
    if (far >= 0) {
      this._PushStruct(n, t, far, c, g, true);
    } else if (far < -1) {
      this._PushStruct(n, t, -far - 2, c, g + this._x2Penalty, true);
    }
  }

  /* Recherche propre au franchissement de voie 2 : _TryBridge appelle seulement
   * _FindBridge, sans enumerer toutes les arrivees de rail_bridge_all_landings.
   * Une tuile interdite qui
   * figure dans OPEX_T2X_TILES (voie 1 planifiee, plate, hors quais et hors ouvrages) est
   * enjambee au lieu d'arreter la recherche. La tuile doit etre sous le tablier : une
   * fois le rail de voie 1 pose, le pont ne doit pas etre refuse a la pose reelle. */
  function _FindBridge(t, d1)
  {
    local tab = this._tab;
    local cross = OPEX_T2X_TILES;
    local off = this._offs[d1];
    local mx = this._mx;
    local row = t / mx;
    local alongX = d1 < 2;
    local tries = 0;
    local over = 0;
    local floor = -1;
    for (local k = 1; k + 1 <= this._maxBridge; k++) {
      local h = t + off * k;
      if (!AIMap.IsValidTile(h) || (alongX && h / mx != row)) return -1;
      if (h in tab) {
        local e = tab[h];
        if ((e & OPEX_RP_FORBID) != 0) {
          if (cross == null || !(h in cross) || over >= this._x2MaxOver) return -1;
          if (floor < 0) floor = AITile.GetMinHeight(t);
          if (AITile.GetMaxHeight(h) > floor) return -1;
          over++;
          continue;
        }
        if (k == 1 || (e & OPEX_RP_LAND) == 0) continue;
      } else if (k == 1 || !AITile.IsBuildable(h)) {
        continue;
      }
      local bridge = this._BridgeType(k + 1);
      if (bridge < 0) continue;
      this._nBridgeTests++;
      if (AIBridge.BuildBridge(AIVehicle.VT_RAIL, bridge, t, h)) {
        if (AITunnel.GetOtherTunnelEnd(t) != h && AITunnel.GetOtherTunnelEnd(h) != t) {
          this._x2Over = over;
          return h;
        }
        continue;
      }
      tries++;
      if (tries >= 2) return -1;
    }
    return -1;
  }
}

/* Fabrique du bras 1 : l'A* franchissant seulement pendant la planification de voie 2. */
function OpexT2XNewRailPathfinder()
{
  if (OPEX_T2X_TILES == null) return OpexT2XBaseFactory();
  return OpexRailPathCross();
}

/* Tuiles de voie 1 enjambables : rail courant et plat. Les deux premieres et les deux
 * dernieres tuiles (sortie de quai et lead) et les tetes d'ouvrage de la voie 1 sont
 * exclues. */
function OpexT2XCrossable(tiles)
{
  local cross = {};
  local last = tiles.len() - 3;
  for (local i = 2; i <= last; i++) {
    local t = tiles[i];
    if (AIMap.DistanceManhattan(tiles[i - 1], t) != 1) continue;
    if (AIMap.DistanceManhattan(t, tiles[i + 1]) != 1) continue;
    if (AITile.GetSlope(t) != AITile.SLOPE_FLAT) continue;
    cross[t] <- true;
  }
  return cross;
}

/* Indices, dans la voie 2, des tetes de depart des ponts qui enjambent au moins une tuile
 * de la table. Meme indice que TRACK_FAIL_idx<N> quand la pose reelle du pont echoue. */
function OpexT2XCrossingStarts(tiles2, cross)
{
  local starts = [];
  for (local i = 1; i < tiles2.len(); i++) {
    local a = tiles2[i - 1];
    local b = tiles2[i];
    local d = AIMap.DistanceManhattan(a, b);
    if (d <= 1) continue;
    local step = (b - a) / d;
    for (local k = 1; k < d; k++) {
      if ((a + step * k) in cross) {
        starts.append(i - 1);
        break;
      }
    }
  }
  return starts;
}

/* Enveloppe de OpexV233LPlanDoubleTrack : ouvre le droit de franchir pendant l'appel
 * d'origine, puis le referme. Rien n'est sauvegarde. */
function OpexT2XPlanDoubleTrack(catalog, candidate, planA, planB, tiles, iterations, deadline, structures)
{
  local cross = OpexT2XCrossable(tiles);
  ::OPEX_T2X_TILES = cross;
  local dual = OpexT2XBasePlan(catalog, candidate, planA, planB, tiles, iterations, deadline, structures);
  ::OPEX_T2X_TILES = null;
  if (DECISION_LOG) {
    local starts = (dual.ok && dual.tiles != null) ? OpexT2XCrossingStarts(dual.tiles, cross) : [];
    local crossings = starts.len();
    local at = "";
    for (local i = 0; i < crossings; i++) at += (i > 0 ? "," : "") + starts[i];
    OpexV233LLog("DOUBLE", "src=" + candidate.src + " dst=" + candidate.dst
        + " phase=t2x reason=" + (crossings > 0 ? "CROSSED" : "NONE") + " ok=" + (dual.ok ? 1 : 0)
        + " crossings=" + crossings + " crossable=" + cross.len() + " step=" + dual.step
        + " at=" + (crossings > 0 ? at : "-"));
  }
  return dual;
}
