// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Le format de sauvegarde refuse les flottants. Conserver le champ entier
// historique et, seulement pour les lignes concernees, ses decimales en
// binaire. Les 24 bits de precision d'un float sont exacts des un demi-jour.
OPEX_DAY_SCALE <- 1 << 24;

function OpexProjectLineDuration(line)
{
  local copy = OpexProjectBeforeDuration(line);
  if (!("predOneWayDays" in line) || typeof line.predOneWayDays != "float"
      || line.predOneWayDays <= 0 || line.predOneWayDays == copy.predOneWayDays) return copy;
  local mode = ("mode" in line) ? line.mode : null;
  if ((GAME_DATA_RULES & 128)
      || ((GAME_DATA_RULES & 16) && mode == "rail" && ("kind" in line) && line.kind == "pax")
      || ((GAME_DATA_RULES & (8192 | 32768)) && mode == "air" && (AIR_TOWN_SHUTTLE & 1)))
    copy.predOneWayScaled <- (line.predOneWayDays * OPEX_DAY_SCALE).tointeger();
  return copy;
}

function OpexReconcileLineDuration()
{
  // _pendingLines et la projection du chargement restent serialisables,
  // meme si Save interrompt la reprise. Un agrandissement termine pendant
  // la reprise a deja remplace la duree par son nouveau flottant.
  this._reconcileBeforeDuration();
  if (this._lines == null) return;
  foreach (line in this._lines) {
    if (!("predOneWayScaled" in line)) continue;
    local scaled = line.predOneWayScaled;
    if (typeof scaled == "integer" && scaled > 0 && ("predOneWayDays" in line)
        && typeof line.predOneWayDays == "integer") {
      local days = scaled.tofloat() / OPEX_DAY_SCALE;
      if (days.tointeger() == line.predOneWayDays) line.predOneWayDays = days;
    }
    delete line.predOneWayScaled;
  }
}

if (("OpexSaveProjectLine" in this) && ("OpexAI" in this) && ("_reconcileAfterLoad" in OpexAI)) {
  ::OpexProjectBeforeDuration <- OpexSaveProjectLine;
  ::OpexSaveProjectLine = OpexProjectLineDuration;
  OpexAI._reconcileBeforeDuration <- OpexAI._reconcileAfterLoad;
  OpexAI._reconcileAfterLoad <- OpexReconcileLineDuration;
}
