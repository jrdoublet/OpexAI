// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* Les visites vont aux quarts 2, 1, 3, 0 dans cet ordre. Chaque quart
 * recoit visits / 4 places, puis les premiers servis une place de plus.
 * Le debut d'un quart inclut les places en plus des quarts a sa gauche. */
function OpexSidingShapeFirstByQuarter(minFirst, count, visits, i)
{
  local order = [2, 1, 3, 0];
  local quarter = order[i % 4];
  local rank = quarter * (visits / 4) + i / 4;
  for (local j = 0; j < visits % 4; j++)
    if (order[j] < quarter) rank++;
  local first = minFirst + rank * count / visits;
  return first < 2 ? -1 : first;
}

::OpexSidingShapeFirst = OpexSidingShapeFirstByQuarter;
