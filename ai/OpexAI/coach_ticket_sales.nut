// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
function OpexCoachTicketSales(train, lostShare, oldFare, oldCycle)
{
  // Depuis l'achat, le profit des deux exercices couvre toute la vie de la rame.
  // Attendre au moins un aller-retour et une preuve de vente avant de reduire
  // la perte. Ne jamais valoriser plus de places que la rame n'en offre.
  local age = AIVehicle.GetAge(train);
  local full = 2 * oldFare * (365.0 / oldCycle);
  local sales = full;
  if (age >= oldCycle && age > 0) {
    local profit = AIVehicle.GetProfitLastYear(train) + AIVehicle.GetProfitThisYear(train);
    if (profit > 0) {
      local gross = profit * 365.0 / age + AIVehicle.GetRunningCost(train);
      if (gross < full) sales = gross;
    }
  }
  return lostShare * sales;
}

::OpexCoachEarlyLoss = OpexCoachTicketSales;

// Comme pour l'exercice clos, retrancher les billets perdus apres
// calibration des recettes. La perte reste locale a ce seul devis.
function OpexCoachRecordLoss(train, lostShare, oldFare, oldCycle)
{
  this.lost = ::OpexCoachEarlyLoss(train, lostShare, oldFare, oldCycle);
  return 0.0;
}

function OpexCoachNetProject(mode, revenue, cost, amort, price, discount, parts, distance)
{
  return ::OpexEstimVProject(mode, revenue, cost + this.lost, amort, price, discount, parts, distance);
}

function OpexCoachQuoteWithSales(owner, line, p, sample, date)
{
  // AICargo peut deja porter la distance entre gares (2097152).
  local view = { AICargo = AICargo, lost = 0.0, quote = OpexCoachQuoteBeforeSales,
      OpexCoachEarlyLoss = OpexCoachRecordLoss, OpexEstimVProject = OpexCoachNetProject };
  return view.quote(owner, line, p, sample, date);
}

::OpexCoachQuoteBeforeSales <- OpexCoachQuote;
::OpexCoachQuote = OpexCoachQuoteWithSales;
