// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet
/* rail_band_keep. Tant que le lot PO01C vit, une cle de publishedRailPairs designe un projet rail
 * present au portefeuille, ou un projet qui n'est plus valide. Une bande ne republie jamais une
 * cle de cette table ; deux chemins remplacent pourtant tout le rail par le seul lot V276 :
 *   bit 1 : la publication V276 non ciblee du mode rail garde les projets des bandes ;
 *   bit 2 : la reconstruction synchrone du portefeuille les garde.
 * Charge seulement en tranches avec un bit allume (OpexLoadRailBandKeep, settings.nut). Rien n'est
 * sauvegarde : le lot ne l'est pas, sa table est vide apres Load et rien n'est garde.
 * La publication indexee tourne avec une table pour `this` (candidates_sliced.nut) : toute
 * ecriture d'un global passe par `::`, et aucun appel ne passe par .call. */

const BAND_KEEP_PUBLISH_BIT = 1;
const BAND_KEEP_REBUILD_BIT = 2;

BAND_KEEP_PENDING <- null;  // Collecte posee pendant une publication V276 non ciblee du rail.

/* Conserver le test du mode pose dans Start et le cout des enveloppes qualifiees en tranches. */
function OpexBandKeepActive()
{
  return CANDIDATE_SLICES_MODE > 0;
}

/* Tuiles des industries vivantes d'une liste du catalogue pour une cargaison : les listes que
 * parcourt la bande (catalog.producers, catalog.acceptors). id < 0 : industrie fermee. */
function OpexBandKeepCargoTiles(catalog, table, cargo)
{
  local tiles = {};
  if (!(cargo in table)) return tiles;
  local industries = catalog.industries;
  foreach (index in table[cargo]) {
    local industry = industries[index];
    if (industry.id >= 0) tiles[industry.tile] <- true;
  }
  return tiles;
}

/* Projets rail du portefeuille dont la cle est dans la table du lot vivant. Garde : le test que
 * la publication d'une bande applique au rail en place, puis, pour le fret, la source encore
 * industrie vivante qui produit la cargaison et l'arrivee encore industrie qui l'accepte (une
 * arrivee en ville n'est pas relue). Rien a tenir : null. */
function OpexBandKeepCollect(owner)
{
  local job = owner._po01cJob;
  if (job == null || !("publishedRailPairs" in job)) return null;
  local published = job.publishedRailPairs;
  if (published == null || published.len() == 0) return null;
  local projects = owner._projects;
  if (projects == null || !("candidateGroups" in projects)) return null;
  local groups = projects.candidateGroups;
  if (groups == null) return null;
  local live = owner._lines;
  local abandoned = owner._abandonedPairs;
  local catalog = owner._catalog;
  local ctx = null;
  local sources = {};
  local sinks = {};
  local kept = [];
  local held = 0;
  local invalid = 0;
  local closed = 0;
  foreach (key, flag in published) {
    if (!(key in groups)) continue;
    local group = groups[key];
    local list = typeof group == "array" ? group : [group];
    foreach (project in list) {
      if (project == null || project.mode != "rail") continue;
      held++;
      if (ctx == null) ctx = OpexRailPublishContext(live, false);
      if (!OpexCandidateStillValidIndexed(project, live, abandoned, ctx)) {
        invalid++;
        continue;
      }
      if (project.kind == "freight") {
        local cargo = project.cargo;
        if (!(cargo in sources)) {
          sources.rawset(cargo, OpexBandKeepCargoTiles(catalog, catalog.producers, cargo));
          sinks.rawset(cargo, OpexBandKeepCargoTiles(catalog, catalog.acceptors, cargo));
        }
        local payload = project.payload;
        local town = payload != null && ("dstTown" in payload) && payload.dstTown >= 0;
        if (!(project.src in sources[cargo]) || (!town && !(project.dst in sinks[cargo]))) {
          closed++;
          continue;
        }
      }
      kept.append(project);
    }
  }
  if (held == 0) return null;
  return { job = job, kept = kept, held = held, invalid = invalid, closed = closed };
}

/* Journal seulement. Une ligne par passage qui tient au moins une cle ; la premiere fois qu'un
 * projet est garde dans ce lot, ses champs de RAIL_BUILD et la date de son estimation. */
function OpexBandKeepLog(site, pending, added, replaced)
{
  local today = AIDate.GetCurrentDate();
  local maxAge = 0;
  local job = pending.job;
  if (!("bandKeepLogged" in job)) job.bandKeepLogged <- {};
  local logged = job.bandKeepLogged;
  foreach (project in added) {
    local age = today - project.economicsDate;
    if (age > maxAge) maxAge = age;
    local seen = OpexProjectKeyFor(project) + "@" + project.economicsDate;
    if (seen in logged) continue;
    logged[seen] <- true;
    OpexDecide("RAIL_BAND_KEEP_KEY", "src=" + project.src + " dst=" + project.dst
        + " cargo=" + AICargo.GetCargoLabel(project.cargo) + " estim=" + project.economicsDate);
  }
  OpexDecide("RAIL_BAND_KEEP", "site=" + site + " held=" + pending.held + " kept=" + added.len()
      + " invalid=" + pending.invalid + " closed=" + pending.closed + " replaced=" + replaced
      + " max_age=" + maxAge);
}

/* Bit 1, application du mode : les projets gardes dont la cle n'est pas dans le lot V276
 * rejoignent generated.projects ; a cle egale, la version V276 l'emporte. Une seule selection,
 * celle de la base. */
function OpexBandKeepApply(projects, generated, abandonedPairs, mode, entityKind = null, entityId = -1, lines = null)
{
  if (!OpexBandKeepActive()) {
    local base = OpexApplyGeneratedModeProjectsBeforeKeep(projects, generated, abandonedPairs, mode,
        entityKind, entityId, lines);
    return base;
  }
  local pending = ::BAND_KEEP_PENDING;
  if (pending != null && mode == "rail" && !(entityKind != null && entityId >= 0)) {
    ::BAND_KEEP_PENDING = null;
    local fresh = {};
    foreach (project in generated.projects) fresh[OpexProjectKeyFor(project)] <- true;
    local added = [];
    local replaced = 0;
    foreach (project in pending.kept) {
      if (OpexProjectKeyFor(project) in fresh) {
        replaced++;
        continue;
      }
      generated.projects.append(project);
      added.append(project);
    }
    if (DECISION_LOG) OpexBandKeepLog("publish", pending, added, replaced);
  }
  local applied = OpexApplyGeneratedModeProjectsBeforeKeep(projects, generated, abandonedPairs, mode,
      entityKind, entityId, lines);
  return applied;
}

/* Bit 1, publication : la collecte n'est posee que pour une publication rail non ciblee (le
 * test de OpexApplyGeneratedModeProjects), puis effacee, meme si la base sort tot. */
function OpexPublishCandidatesKeepBands(owner, task, s, u)
{
  if (!OpexBandKeepActive()) {
    OpexPublishCandidatesBeforeKeep(owner, task, s, u);
    return;
  }
  if (u.mode == "rail" && !(s.kind != null && s.id >= 0)) ::BAND_KEEP_PENDING = OpexBandKeepCollect(owner);
  OpexPublishCandidatesBeforeKeep(owner, task, s, u);
  ::BAND_KEEP_PENDING = null;
}

/* Bit 2. Apres la reconstruction, les projets gardes dont la cle n'a plus de projet rail
 * reviennent comme les remet la publication d'une bande : groupes, recomptage, reselection.
 * projects.rail, freightCargo et _ranked restent ceux de la reconstruction. */
function OpexRebuildProjectsKeepBands(fleetPlan, airOverride = null, advanceStage = true)
{
  if (!OpexBandKeepActive()) {
    this._rebuildProjectsBeforeKeep(fleetPlan, airOverride, advanceStage);
    return;
  }
  local pending = OpexBandKeepCollect(this);
  this._rebuildProjectsBeforeKeep(fleetPlan, airOverride, advanceStage);
  if (pending == null || this._projects == null || !("candidateGroups" in this._projects)) return;
  local groups = this._projects.candidateGroups;
  if (groups == null) return;
  local scratch = { modeCandidates = 0, modeAlternatives = 0 };
  local added = [];
  local replaced = 0;
  foreach (project in pending.kept) {
    local key = OpexProjectKeyFor(project);
    local present = false;
    if (key in groups) {
      local group = groups[key];
      local list = typeof group == "array" ? group : [group];
      foreach (other in list) {
        if (other != null && other.mode == "rail") present = true;
      }
    }
    if (present) {
      replaced++;
      continue;
    }
    added.append(project);
  }
  // Tester toutes les cles sur la seule reconstruction, avant toute reinsertion.
  foreach (project in added) OpexProjectRememberAll(groups, project, scratch);
  if (DECISION_LOG) OpexBandKeepLog("rebuild", pending, added, replaced);
  if (added.len() == 0) return;
  OpexProjectsRecountGroups(this._projects);
  this._projects = OpexReselectProjects(this._projects, OpexAvailableCapital(), this._abandonedPairs, this._lines);
}

/* Avant la creation de l'instance : une classe instanciee ne se modifie plus, et le
 * constructeur lie _rebuildCatalogProjects a _rebuildProjects. */
function OpexBandKeepInstall(mask)
{
  if (mask & BAND_KEEP_PUBLISH_BIT) {
    ::OpexPublishCandidatesBeforeKeep <- ::OpexPublishCandidates;
    ::OpexPublishCandidates = OpexPublishCandidatesKeepBands;
    ::OpexApplyGeneratedModeProjectsBeforeKeep <- ::OpexApplyGeneratedModeProjects;
    ::OpexApplyGeneratedModeProjects = OpexBandKeepApply;
  }
  if (mask & BAND_KEEP_REBUILD_BIT) {
    OpexAI._rebuildProjectsBeforeKeep <- OpexAI._rebuildProjects;
    OpexAI._rebuildProjects <- OpexRebuildProjectsKeepBands;
  }
}
