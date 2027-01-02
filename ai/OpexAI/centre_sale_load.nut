// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Two vehicles loading can both be carrying cargo. Only an empty one
// with spare space on another loader can leave without losing a load.
function OpexCentreStockForSale(line)
{
  local stock = OpexCentreStockBeforeSale(line);
  if (("centre" in line) && line.centre && ("cityParentMode" in line)
      && line.cityParentMode == "rail" && stock.waiting == 0 && stock.idle >= 0) {
    local capacity = AIVehicle.GetCapacity(stock.idle, line.cargo);
    stock.spareVehicle <- capacity > 0 && stock.room > capacity
        && AIVehicle.GetCargoLoad(stock.idle, line.cargo) == 0;
  }
  return stock;
}

function OpexCentreHasSpareVehicle(stock, live)
{
  if ("spareVehicle" in stock) return live > 1 && stock.spareVehicle;
  return OpexCentreReductionBeforeSale(stock, live);
}

::OpexCentreStockBeforeSale <- OpexCityFeederSourceStock;
::OpexCentreReductionBeforeSale <- OpexCityFeederNeedsReduction;
::OpexCityFeederSourceStock = OpexCentreStockForSale;
::OpexCityFeederNeedsReduction = OpexCentreHasSpareVehicle;
