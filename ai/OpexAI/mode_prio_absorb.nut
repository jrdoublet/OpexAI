// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* MODE-PRIORITAIRE, absorption mesuree (reglage mode_prio_absorb, defaut 0).
 *
 * Constat (multimodal 1930, graines 42, 12345 et 723002, parties de reference du 14 et du
 * 15/12, docs/journaux/estim1930_conception_20261215.md) : le rail gagne l'arbitrage de
 * l'annee de depart et l'air est retenu jusqu'au 31 decembre. La regle suppose que le rail
 * absorbe le capital de depart a rythme constant dans l'annee (attente moyenne d'une demi-annee,
 * mode_prio.nut). Mesure : 74 a 145 k sur 300 k ne sont pas consommes par le rail avant la fin de
 * l'annee, 223 a 227 k restent immobiles six mois sur la graine 723002, pendant qu'une ligne
 * air payable attend.
 *
 * Correction : le rythme d'absorption est mesure au lieu d'etre suppose. Pendant la retenue,
 *   S   = capital investi depuis la creation de la compagnie ;
 *   e   = jours ecoules depuis le 1er janvier de l'annee de depart, tau = jours restants ;
 *   R   = S * tau / e, ce que le rail consommera encore d'ici la fin de l'annee a ce rythme ;
 *   B   = caisse ; A = capital a financer de la meilleure ligne air payable.
 * L'air cesse d'etre retenu tant que S >= A et B - R >= A. Avant que le rail ait absorbe
 * l'enjeu de la decision (S < A), son rythme n'est pas observe : la retenue de mode_prio
 * s'applique telle quelle. Apres l'achat, B baisse et la retenue reprend d'elle-meme.
 * S compte aussi les lignes air liberees : R est alors surestime, biais prudent.
 *
 * S se lit sans etat sauvegarde. La compagnie nait avec money = current_loan
 * (src/company_cmd.cpp:619). Toute depense debite money, mais seuls les recettes et les couts
 * d'exploitation, d'entretien et d'interets entrent dans cur_economy
 * (src/company_cmd.cpp:284-304), que lisent GetQuarterlyIncome et GetQuarterlyExpenses
 * (src/script/api/script_company.cpp:136-157). Construction et achats de vehicules valent donc
 * emprunt - caisse + somme des (recettes + depenses) trimestrielles depuis la creation.
 *
 * Aucun etat sauvegarde : A est releve a chaque selection faite pendant la retenue, le verdict
 * se recalcule des comptes. Apres un chargement, la retenue vaut jusqu'a la selection suivante. */

/* Appele pendant l'annee de depart seulement : les trimestres 0 a n couvrent la vie de la
 * compagnie. Les depenses trimestrielles sont negatives. */
function OpexAbsorbInvested(cash, date)
{
  local quarters = (AIDate.GetMonth(date) - 1) / 3;
  local net = 0;
  for (local q = 0; q <= quarters; q++)
    net += AICompany.GetQuarterlyIncome(AICompany.COMPANY_SELF, q)
        + AICompany.GetQuarterlyExpenses(AICompany.COMPANY_SELF, q);
  return AICompany.GetLoanAmount() - cash + net;
}

/* Remplace OpexModePrioHoldsAir. Le verdict ne change qu'avec la date ou la caisse. */
function OpexModePrioHoldsAirAbsorbed()
{
  if (!OpexModePrioHoldsAirBeforeAbsorbed()) return false;
  if (MODE_PRIO_STATE != MODE_PRIO_RAIL || MODE_PRIO_ABSORB_NEED <= 0) return true;
  local cash = AICompany.GetBankBalance(AICompany.COMPANY_SELF);
  local date = AIDate.GetCurrentDate();
  if (date == MODE_PRIO_ABSORB_DATE && cash == MODE_PRIO_ABSORB_CASH)
    return !MODE_PRIO_ABSORB_FREE;
  local elapsed = date - AIDate.GetDate(OPEX_START_YEAR, 1, 1);
  local left = AIDate.GetDate(OPEX_START_YEAR + 1, 1, 1) - date;
  local invested = OpexAbsorbInvested(cash, date);
  local need = MODE_PRIO_ABSORB_NEED;
  /* S >= A et B - S * tau / e >= A, ecrit sans division : faux le 1er janvier (e = 0). */
  local free = invested >= need && (cash - need) * elapsed >= invested * left;
  if (free != MODE_PRIO_ABSORB_FREE && DECISION_LOG)
    OpexDecide("MODE_PRIO_ABSORB", "decision=" + (free ? "release" : "hold")
        + " cash=" + cash + " invested=" + invested + " elapsed=" + elapsed
        + " left=" + left + " need=" + need);
  MODE_PRIO_ABSORB_DATE = date;
  MODE_PRIO_ABSORB_CASH = cash;
  MODE_PRIO_ABSORB_FREE = free;
  return !free;
}

/* Remplace OpexModePrioWithoutAir, appele par les trois selections pendant la retenue :
 * releve le capital a financer de la meilleure ligne air payable, au rendement neutre de
 * mode_prio, avant de retirer l'air de la liste. */
function OpexModePrioWithoutAirAbsorbed(alternatives)
{
  if (MODE_PRIO_STATE == MODE_PRIO_RAIL) {
    local cash = OpexAvailableCapital();
    local best = 0;
    local need = 0;
    foreach (project in alternatives) {
      if (project == null || !("mode" in project) || project.mode != "air") continue;
      local finance = OpexProjectFinanceCapital(project);
      if (finance <= 0 || finance > cash) continue;
      local r = OpexAbsorbReturn(project);
      if (r > best) {
        best = r;
        need = finance;
      }
    }
    MODE_PRIO_ABSORB_NEED = need;
  }
  return OpexModePrioWithoutAirBeforeAbsorbed(alternatives);
}
