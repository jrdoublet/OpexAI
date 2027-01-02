// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* Bit 8192. Sur le trace reel, comparer la rame neuve a celle dimensionnee
 * avec la prime moyenne du classement (4096). OF_FULL_LOAD_ANY aux deux
 * bouts : a offre identique, conserver chaque possibilite de depart et
 * ne jamais augmenter sa charge a reunir. Un fourgon de plus peut retarder
 * la premiere recette meme si la rame entiere est plus courte. */
function OpexJeuRameChoix(initial, other, distance)
{
  if (other == null || other.trains != initial.trains || other.capital >= initial.capital
      || other.oneWayDays > initial.oneWayDays || other.perTrain > initial.perTrain) return initial;
  if (("perTrain2" in initial) && initial.perTrain2 > 0
      && (!("perTrain2" in other) || other.perTrain2 <= 0 || other.perTrain2 > initial.perTrain2))
    return initial;
  if (OpexEstimFinanceCapital("rail", other.capital, distance, false, other.immobilise)
      > OpexAvailableCapital()) return initial;
  return other;
}

function OpexJeuRameFinale(initial, bonus, cat, cargo, distance, monthly, length, travel,
    profile, cruise, wagon, locos, secondary)
{
  local env = { noteStatue = bonus, noteAgeQuai = true };
  local other = OpexJeuNoteEconomics.bindenv(env)(cat, cargo, distance, monthly, "pax",
      length, travel, profile, cruise, wagon, locos, secondary, false);
  return OpexJeuRameChoix(initial, other, distance);
}
