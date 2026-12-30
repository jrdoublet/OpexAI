// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Annual signs use temporary arrays of integers (populations or speeds).
// Preserve the in-place ordering and the upper median for even lengths.
function OpexMedianIntSorted(values)
{
  local n = values.len();
  if (n == 0) return 0;
  values.sort();
  return values[n / 2];
}

OpexMedianInt = OpexMedianIntSorted;
