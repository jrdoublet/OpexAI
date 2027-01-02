// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// The monthly survey normally stops sampling a line once its shuttles
// have been reviewed. Keep observing flights without reopening any stops.
function OpexStatueSurveyLine(line)
{
  if (::OpexAirTownShuttleDue(line)) this.due = true;
  return true;
}

function OpexAirTownShuttleSurveyStatues(owner, now, year)
{
  if (DECISION_LOG) return OpexShuttleSurveyBeforeStatues(owner, now, year);
  local survey = { due = false, OpexAirTownShuttleDue = OpexStatueSurveyLine };
  OpexShuttleSurveyBeforeStatues.bindenv(survey)(owner, now, year);
  if (!survey.due) OPEX_AIR_TOWN_SHUTTLE.todo = [];
}

// For aircraft predCarried includes both directions and mail. Subtracting
// it from one direction's seats can hide empty seats. In that case only,
// use last year's observed passenger vacancies at this end, without scaling
// up to unobserved flights. Keep the existing price and saturation checks.
function OpexStatueServiceByFlight(line, station, cargo, queue = null)
{
  local info = OpexStatueServiceBeforeFlight(line, station, cargo, queue);
  if (info.spareCapacity > 0 || info.unitRevenue <= 0 || !OpexAirTownShuttleAirLine(line)
      || cargo != line.cargo || !AICargo.HasCargoClass(cargo, AICargo.CC_PASSENGERS)) return info;
  local survey = OPEX_AIR_TOWN_SHUTTLE;
  if (survey.year != AIDate.GetYear(AIDate.GetCurrentDate())) return info;
  local endB = ::OpexLineStationId(line, "B") == station;
  local key = OpexAirTownShuttleKey(line, endB);
  if (!(key in survey.before)) return info;
  local sample = survey.before[key];
  if (sample.n < SHUTTLE_MIN_DEPARTURES || sample.load[0] <= 0 || sample.load[0] >= sample.room[0]) return info;

  // station_cmd.cpp:4088, waiting goods can be lost in the lower half
  // of the rating range. The ambiguous 50 percent maps to 128.
  local rating = AIStation.GetCargoRating(station, cargo);
  if (rating < 0 || OpexAirRatingPctToByteMid(rating) * 2 > OPEX_SHARED_RATING_MAX) return info;
  local waiting = queue == null ? AIStation.GetCargoWaiting(station, cargo) : queue;
  if (waiting > 0) info.spareCapacity = sample.room[0] - sample.load[0];
  return info;
}

::OpexShuttleSurveyBeforeStatues <- OpexAirTownShuttleSurvey;
::OpexAirTownShuttleSurvey = OpexAirTownShuttleSurveyStatues;
::OpexStatueServiceBeforeFlight <- OpexStatueLineServiceInfo;
::OpexStatueLineServiceInfo = OpexStatueServiceByFlight;
