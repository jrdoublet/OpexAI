// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
// Reuse group counts during publication to avoid another pass over the portfolio.
// RememberAll creates nonempty groups, counting every insertion and collision.
function OpexCommitGroupCounts(projects, scratch)
{
  projects.all = projects.candidateGroups.len();
  if (projects.stats != null) {
    projects.stats.odProjects = projects.all;
    projects.stats.modeCandidates = scratch.modeCandidates;
    projects.stats.modeAlternatives = scratch.modeAlternatives;
  }
  // Both counted paths bypass OpexProjectsRecountGroups and its reserve hook.
  if (RAIL_PAX_BIG_MAP & 8) OpexReserveChanged(projects);
}

function OpexMergeExisting(winners, project, stats)
{
  // Both callers exclude null. Preserve all special key rules.
  local payload = ("payload" in project) ? project.payload : null;
  if (project.mode == "fleet" || (payload != null &&
      (("isSubsidy" in payload) || ("isRoadExtension" in payload)))) {
    OpexProjectRememberAll(winners, project, stats);
    return;
  }
  stats.modeCandidates++;
  local key = OpexProjectPairKey(project.kind, project.cargo, project.src, project.dst);
  if (!(key in winners)) {
    winners.rawset(key, [project]);
    return;
  }
  stats.modeAlternatives++;
  winners[key].push(project);
}

function OpexInjectFleetProjectsCounted(projects, fleetPlan, abandonedPairs = null, capitalBudget = null, lines = null)
{
  if (projects == null || !(("candidateGroups" in projects)) || projects.candidateGroups == null) {
    return projects;
  }
  if (capitalBudget == null) capitalBudget = OpexAvailableCapital();

  local checkPairs = abandonedPairs != null && abandonedPairs.len() > 0;
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };

  /* 1. Retirer les anciens projets de mode fleet et filtrer les paires abandonnees */
  foreach (groupKey, entry in projects.candidateGroups) {
    local list = (typeof entry == "array") ? entry : [entry];
    foreach (project in list) {
      if (project == null) continue;
      if (project.mode == "fleet") continue;
      if (checkPairs && OpexCandidateIsAbandoned(project, abandonedPairs)) continue;
      OpexMergeExisting(winners, project, scratch);
    }
  }

  /* 2. Injecter les opportunites de flotte fraiches */
  if (fleetPlan != null) {
    foreach (entry in fleetPlan) {
      local p = OpexProjectFromFleet(entry);
      if (p != null) {
        if (PROBE_BOTTLENECK_ENABLED) OpexPoolPipelineRecordProduced("fleet", 1, 1);
        OpexProjectRememberAll(winners, p, scratch);
      } else if (PROBE_BOTTLENECK_ENABLED) {
        OpexPoolPipelineRecordReject("fleet", "profit_nonpositive", 1);
      }
    }
  }

  projects.candidateGroups = winners;
  OpexCommitGroupCounts(projects, scratch);
  return OpexReselectProjects(projects, capitalBudget, abandonedPairs, lines);
}
::OpexInjectFleetProjects = OpexInjectFleetProjectsCounted;

function OpexAsyncRegenMergeModeCounted(projects, generated, mode)
{
  local winners = {};
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  foreach (key, entry in projects.candidateGroups) {
    local list = typeof entry == "array" ? entry : [entry];
    foreach (project in list) {
      if (project != null && (project.mode != mode
          || (mode != "fleet" && OpexProjectIsPersistentSpecial(project))))
        OpexMergeExisting(winners, project, scratch);
    }
  }
  foreach (project in generated.projects) OpexProjectRememberAll(winners, project, scratch);
  projects.candidateGroups = winners;
  if (mode == "rail") { projects.rail = generated.rail; projects.freightCargo = generated.freightCargo; }
  else if (mode == "road") { projects.road = generated.road; projects.freightCargo = generated.freightCargo; }
  else if (mode == "water") { projects.waterPlan = generated.waterPlan; projects.waterPlans = generated.waterPlans; }
  else if (mode == "air") { projects.airPlan = generated.airPlan; projects.airPlans = generated.airPlans; }
  OpexCommitGroupCounts(projects, scratch);
}
::OpexAsyncRegenMergeMode = OpexAsyncRegenMergeModeCounted;

function OpexAsyncCaptureLineStateMerged(lines)
{
  local state = { rail = "", road = "", air = "", water = "", airRail = "" };
  foreach (line in lines) {
    local mode = ("mode" in line) ? line.mode : "rail";
    if (!(mode in state)) continue;
    local record = "|lineId=" + (("lineId" in line) ? line.lineId.tostring() : "-")
        + ";originA=" + (("originA" in line) ? line.originA.tostring() : "-")
        + ";originB=" + (("originB" in line) ? line.originB.tostring() : "-")
        + ";stationA=" + (("stationA" in line) ? line.stationA.tostring() : "-")
        + ";stationB=" + (("stationB" in line) ? line.stationB.tostring() : "-")
        + ";cargo=" + (("cargo" in line) ? line.cargo.tostring() : "-")
        + ";srcTown=" + (("srcTown" in line) ? line.srcTown.tostring() : "-")
        + ";dstTown=" + (("dstTown" in line) ? line.dstTown.tostring() : "-")
        + ";scrapping=" + (("scrapping" in line) ? line.scrapping.tostring() : "-")
        + ";deadStreak" + "=" + (("deadStreak" in line) ? line.deadStreak.tostring() : "-")
        + ";platformLength=" + (("platformLength" in line) ? line.platformLength.tostring() : "-") + ";";
    if (mode == "air" && ("vehicles" in line) && line.vehicles != null)
      record += "vehicles=" + line.vehicles.len();
    foreach (key in ["platformA", "platformB"]) {
      if (!(key in line) || line[key] == null) continue;
      foreach (field in ["direction", "length", "anchor", "step"])
        if (field in line[key]) record += key + "." + field + "=" + line[key][field] + ";";
    }
    state[mode] += record;
    if (mode == "air") state.airRail += "|" + line.originA + "," + line.originB
        + "," + (("scrapping" in line) && line.scrapping ? 1 : 0);
  }
  return state;
}
::OpexAsyncCaptureLineState = OpexAsyncCaptureLineStateMerged;
