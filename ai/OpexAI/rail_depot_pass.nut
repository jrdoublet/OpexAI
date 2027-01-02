// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_depot_pass (0 ou 1, defaut 1). Une rame de boucle a remplacer ou dont la locomotive change
 * (echange de locomotive) s'arrete a son propre passage au depot de sa ligne. L'envoi du jeu vise le
 * depot le plus proche, demi-tour compris ; quand ce n'est pas un depot de la boucle, l'envoi est annule
 * et retente chaque jour, mais annuler ne rend pas son sens a la rame, qui se perd.
 * La liste d'ordres de la rame passe deja par un depot de la boucle, pour l'entretien
 * (OpexLongGoodsAdjustServiceDepotOrders) : le temps de l'attente, cet entretien devient un arret. La
 * rame finit son trajet, decharge et s'arrete dans le sens de sa voie. L'attente vit dans la liste
 * d'ordres du jeu, que la partie sauvegardee garde : rien d'autre a memoriser.
 * Charge seulement a 1 (OpexLoadRailDepotPass, settings.nut). */

/* Rang du passage au depot de la liste qui porte ce drapeau, -1 sans lui. */
function OpexDepotPassFind(vehicle, flag)
{
  for (local i = AIOrder.GetOrderCount(vehicle) - 1; i >= 0; i--)
    if (AIOrder.IsGotoDepotOrder(vehicle, i) && (AIOrder.GetOrderFlags(vehicle, i) & flag) != 0) return i;
  return -1;
}

/* Changer une liste partagee arreterait toutes ses rames : celle-ci recoit d'abord la sienne. Copie de
 * la meme liste : le jeu garde l'ordre en cours (CmdCloneOrder, meme nombre d'ordres). */
function OpexDepotPassOwnList(vehicle)
{
  local shared = AIVehicleList_SharedOrders(vehicle);
  local peer = shared.Begin();
  if (peer == vehicle) peer = shared.Next();
  return shared.IsEnd() || AIOrder.CopyOrders(vehicle, peer);
}

/* A la place d'OpexLocoReplaceLoopSend, sans jamais rendre "deferred". Une boucle sans depot joignable
 * dans le sens de ses voies n'a pas de passage : l'envoi du jeu n'y trouverait qu'un depot refuse. */
function OpexLocoReplaceLoopSendOnPass(line, vehicle, daysLeft, from = "replace_locomotive")
{
  local at = OpexDepotPassFind(vehicle, AIOrder.OF_SERVICE_IF_NEEDED);
  local target = at < 0 ? -1 : AIOrder.GetOrderDestination(vehicle, at);
  local sent = OpexLongGoodsIsLoopDepot(line, target) && OpexDepotPassOwnList(vehicle)
      && AIOrder.SetOrderFlags(vehicle, at, AIOrder.OF_STOP_IN_DEPOT);
  if (DECISION_LOG)
    OpexLongGoodsLog("LOOP_SERVICE", "line=" + line.lineId + " phase=pass vehicle=" + vehicle
        + " target=" + target + " accepted=" + (sent ? 1 : 0) + " days_left=" + daysLeft);
  return sent ? "sent" : "failed";
}

/* L'arret redevient un entretien. Vrai si la rame attendait son passage. */
function OpexDepotPassEnd(vehicle)
{
  local at = OpexDepotPassFind(vehicle, AIOrder.OF_STOP_IN_DEPOT);
  if (at < 0) return false;
  AIOrder.SetOrderFlags(vehicle, at, AIOrder.OF_SERVICE_IF_NEEDED);
  return true;
}

/* Annuler un envoi du jeu, c'est en faire un second : la rame qui attend son passage n'en a aucun. */
function OpexRailDoubleLinkCancelOnPass(line, vehicle, from)
{
  if (OpexDepotPassEnd(vehicle)) return true;
  local cancelled = OpexRailDoubleLinkCancelBeforeOnPass(line, vehicle, from);
  return cancelled;
}

/* Arrivee : la liste redevient celle de la ligne avant que la rame neuve la copie et avant toute
 * relance. Attente abandonnee en route : la rame garde son service. */
function OpexLocoReplaceStepOnPass()
{
  local vehicle = this._locoReplacePending.vehicle;
  if (AIVehicle.IsStoppedInDepot(vehicle)) OpexDepotPassEnd(vehicle);
  this._locoReplaceStepBeforeOnPass();
  if (this._locoReplacePending == null) OpexDepotPassEnd(vehicle);
}

OpexRailDoubleLinkCancelBeforeOnPass <- OpexRailDoubleLinkCancel;
::OpexLocoReplaceLoopSend = OpexLocoReplaceLoopSendOnPass;
::OpexRailDoubleLinkCancel = OpexRailDoubleLinkCancelOnPass;
OpexAI._locoReplaceStepBeforeOnPass <- OpexAI._locoReplaceStep;
OpexAI._locoReplaceStep <- OpexLocoReplaceStepOnPass;
