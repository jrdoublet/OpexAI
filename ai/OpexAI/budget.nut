// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Comptabilite du budget d'opcodes.
 *
 * Le budget n'est pas un stock mais un DEBIT : OPS_PER_TICK opcodes par tick, non reportables,
 * perdus s'ils ne sont pas consommes. La seule decision d'une IA est donc de savoir OU part le
 * prochain tick de calcul, jamais s'il faut le depenser.
 *
 * GetOpsTillSuspend() rend le RESTE du tick courant. Un bloc de travail qui traverse des ticks se
 * compte donc : reste_au_depart + (ticks_traverses - 1) * OPS_PER_TICK + (OPS_PER_TICK - reste).
 * Le protocole 15.3 utilise script_max_opcode_till_suspend = 10000. La valeur ci-dessous
 * suppose ce budget de script ; elle ne lit pas une modification du reglage du moteur.
 *
 * Les begin()/end() imbriques partagent la mesure externe : begin() conserve sa marque,
 * end() interne rend 0, et seul end() externe impute le cout total a sa categorie.
 */

OPS_PER_TICK <- 10000;

/* Mesure d'opcodes sans passer par l'instance partagee OpexBudget : chaque appel cree son propre
 * "mark" local, donc aucun risque de reentrance meme dans une fonction qui ne recoit pas `budget`.
 * Meme formule que OpexBudget.end(). */
function OpexOpsMeasureBegin()
{
  return { tick = AIController.GetTick(), left = AIController.GetOpsTillSuspend() };
}

function OpexOpsMeasureEnd(mark)
{
  local left = AIController.GetOpsTillSuspend();
  local elapsed = AIController.GetTick() - mark.tick;
  return elapsed <= 0
    ? mark.left - left
    : mark.left + (elapsed - 1) * OPS_PER_TICK + (OPS_PER_TICK - left);
}

/* RAIL-NOMBRES-MAGIQUES (07/12) : echeance qui ne peut jamais etre atteinte.
 * AIController.GetTick() compte les tours du script, pas les ticks de jeu : OpenTTD 15.3
 * (src/ai/ai_core.cpp:79-82) ne fait tourner l'IA qu'un tick de jeu sur 2^(4 - competitor_speed),
 * donc au plus 74 tours par jour de jeu (DAY_TICKS = 74, competitor_speed = 4 ; 18,5 au defaut 2).
 * Le plus petit SQInteger garanti est l'entier signe 32 bits, de maximum 2^31 - 1 = 2147483647.
 * GetTick() ne l'atteint qu'apres 2147483647 / 74 = 29020049 jours, soit 29020049 / 365 = 79506
 * ans de jeu (divisions entieres) au rythme maximal : `GetTick() < OPEX_TICK_NEVER` reste vrai
 * pendant toute partie plus courte, et la valeur est absolue (aucune addition a GetTick() qui
 * deborderait en 32 bits). */
const OPEX_TICK_NEVER = 2147483647;

class OpexBudget {
  totals = null;   // categorie -> opcodes cumules
  _tick = 0;
  _left = 0;
  _open = false;
  /* Nombre d'imbrications detectees. _depth preserve la marque externe ; le cout interne
   * est inclus dans la categorie externe, sans attribution autonome a la categorie interne. */
  nested = 0;

  constructor()
  {
    totals = {};
  }

  _depth = 0;

  function begin()
  {
    /* Imbrication : on compte et on conserve la marque externe, afin que le
     * cout total reste impute a la categorie externe au lieu d'etre perdu. */
    if (this._open) { this.nested++; this._depth++; return; }
    this._tick = AIController.GetTick();
    this._left = AIController.GetOpsTillSuspend();
    this._open = true;
  }

  /* Cloture la mesure externe et l'impute a une categorie. Rend 0 pour un end() interne
   * ou sans begin(), sinon les opcodes consommes par toute la mesure externe. */
  function end(category)
  {
    if (!this._open) return 0;
    if (this._depth > 0) { this._depth--; return 0; }
    local left = AIController.GetOpsTillSuspend();
    local elapsed = AIController.GetTick() - this._tick;
    local spent = elapsed <= 0
      ? this._left - left
      : this._left + (elapsed - 1) * OPS_PER_TICK + (OPS_PER_TICK - left);
    this._open = false;
    if (category in this.totals) this.totals[category] += spent;
    else this.totals.rawset(category, spent);
    return spent;
  }

  function get(category)
  {
    return (category in this.totals) ? this.totals[category] : 0;
  }

  /* The dispatch boundary has no enclosing begin(). A task exception skips
   * its end() calls; later tasks must start their own measurement. */
  function discardOpenMeasurement()
  {
    this._depth = 0;
    this._open = false;
  }

  function total()
  {
    local sum = 0;
    foreach (value in this.totals) sum += value;
    return sum;
  }

  /* Part du debit reellement consommee depuis startTick, en pour mille.
   * C'est l'instrument central : un tick non calcule est un tick perdu. */
  function utilisationPerMille(startTick)
  {
    local elapsed = AIController.GetTick() - startTick;
    if (elapsed <= 0) return 0;
    return (this.total() * 1000) / (elapsed * OPS_PER_TICK);
  }
}
