// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 jrdoublet

/* rail_pax_big_map : voyageurs par le rail sur les cartes au vivier en tranches.
 * Charge par OpexLoadRailPaxBigMap seulement si le bit 1 est allume. Toutes les enveloppes
 * rendent la main a leur base hors du mode tranches ou sans rail.
 * Bit 1 : (a) avec l'avion, le modele de la ligne du jeu sans avion (captage, courrier,
 * arrets joints), sans le recalage du masque d'arbitrage (bit 2 inactif). (b) les trois
 * bandes de voyageurs jusqu'au bord haut de la bande placee tot sont remplacees par des
 * paliers de villes classees par production, lus de la plus grande a la plus petite.
 * Bit 2 avec masque d'arbitrage a 1, garde des villes a aeroport de 256x256 (fermees, sauf volume
 * net rouvert par le vivier rail, son bit 2).
 * Bit 4 : la coupe a TOP_K d'un palier recoit d'abord des paires sans ville commune.
 * Bit 8 : reoffrir les paires ecartees quand le dernier projet de palier sort.
 * Bit 128, avec le bit 8 : les reoffrir aussi des que le fret passe devant les derniers projets, ou
 * qu'un materiel neuf change leurs devis.
 * Les bandes de voyageurs au-dela des paliers gardent la borne de recette de la base au defaut,
 * etendue au courrier : sous le modele, le courrier et la garde ne la desarment plus.
 * La taille des paliers (2 * TOP_K villes, puis le double) et leur place dans la liste sont
 * des conventions d'ordre de travail, pas des seuils d'admission : chaque paire des bandes
 * remplacees est lue une fois, par un seul palier. */

require("rail_pax_big_map_generated.nut");

/* ------------------------------------------------------------- modele */

/* Remplace OpexRailPaxMailEnabled jusqu'a son premier appel : settings.nut le fait juste apres
 * le calcul du mode par tranches et avant l'arbitrage train-avion, sous MODE_AIR && MODE_RAIL. Le modele est
 * pose la, puis la fonction d'origine reprend sa place. Sans avion, rien ne change. */
function OpexRailPaxMailEnabledBigMap()
{
  ::OpexRailPaxMailEnabled = OpexRailPaxMailEnabledBeforeBigMap;
  if (MODE_AIR && MODE_RAIL && CANDIDATE_SLICES_MODE > 0) {
    ::RAIL_PAX_CATCHMENT_PCT = RAIL_PAX_CATCHMENT_NO_AIR_PCT;
    ::RAIL_PAX_WITH_MAIL = true;
    ::RAIL_PAX_JOINED_STOPS_MAX = RAIL_PAX_JOINED_STOPS_NO_AIR;
    // Seul le bit 1 du masque d'arbitrage active la garde. Le bit 2 (recette, capital) reste eteint.
    ::RAIL_PAX_ARBITRAGE_MASK = (RAIL_PAX_BIG_MAP & 2) != 0 ? 1 : 0;
    ::RAIL_PAX_TIER_BEYOND = true;
    if (DECISION_LOG) OpexDecide("RAIL_PAX_TIER", "phase=model catchment=" + RAIL_PAX_CATCHMENT_PCT
        + " mail=" + (RAIL_PAX_WITH_MAIL ? 1 : 0) + " stops=" + RAIL_PAX_JOINED_STOPS_MAX
        + " mask=" + RAIL_PAX_ARBITRAGE_MASK);
  }
  local mail = OpexRailPaxMailEnabled();
  return mail;
}

/* ------------------------------------------------------------- liste des unites */

/* Paliers 0 et 1 en tete, palier 2 a la place de la premiere bande remplacee, paliers 3 et
 * suivants a la place de la deuxieme. Les bandes remplacees sont les bandes de voyageurs
 * dont le bord haut ne depasse pas celui de la premiere bande de voyageurs de la base (la
 * bande placee tot). Les paliers lisent leur union : du plus bas de leurs bords bas au plus
 * haut de leurs bords hauts. */
function OpexAsyncBuildRailUnitsTiers(catalog)
{
  local units = OpexAsyncBuildRailUnitsBeforeTiers(catalog);
  if (!(CANDIDATE_SLICES_MODE > 0) || !MODE_RAIL) return units;
  local limit = OpexRailPaxTierLimit(catalog, units);
  if (limit < 0) return units;
  local low = limit;
  local replaced = 0;
  foreach (unit in units) {
    if (unit.kind == "pax" && unit.high <= limit) {
      replaced++;
      if (unit.low < low) low = unit.low;
    }
  }
  // Distance minimale du rail au-dela du bord haut de la bande placee tot : rien a lire par palier.
  if (replaced == 0) return units;
  // Ici seulement, Start a resolu le mode tranches et les sondes. La sonde transmet
  // la table entiere aux lecteurs directs ; hors paliers, garder aussi le cout de base.
  if (!ESTIMATOR_SCORES_PROBE && OpexAsyncCatchmentCoverage == OpexAsyncCatchmentCoverageBeforeTiers) {
    ::OpexAsyncCatchmentMarkRect = OpexRailPaxTierMarkRect;
    ::OpexAsyncCatchmentCoverage = OpexRailPaxTierCoverage;
  }
  local tiers = OpexRailPaxTierList(catalog, low, limit);
  local out = [];
  for (local n = 0; n < tiers.len() && n < 2; n++) out.append(tiers[n]);
  local seen = 0;
  foreach (unit in units) {
    if (unit.kind != "pax" || unit.high > limit) {
      out.append(unit);
      continue;
    }
    seen++;
    if (seen == 1 && tiers.len() > 2) out.append(tiers[2]);
    // Paliers 3 et suivants : a la deuxieme bande remplacee, ou apres le palier 2 s'il n'y en a qu'une.
    if (seen == 2 || (seen == 1 && replaced == 1))
      for (local n = 3; n < tiers.len(); n++) out.append(tiers[n]);
  }
  return out;
}

/* Bord haut de la bande de voyageurs placee tot, telle que la base l'ecrit. La base rogne ses bandes
 * de voyageurs a la distance minimale du rail (railMin) et retire celles qu'elle vide. Si la premiere
 * bande de voyageurs commence a cette distance, elle peut etre une bande plus lointaine (257-512 si
 * railMin depasse 256) : la liste de la base est relue sans distance minimale, une fois par liste,
 * pour retrouver le bord haut de la bande placee tot. Sinon, la premiere bande est intacte. */
function OpexRailPaxTierLimit(catalog, units)
{
  local first = null;
  foreach (unit in units) {
    if (unit.kind == "pax") {
      first = unit;
      break;
    }
  }
  if (first == null) return -1;
  local bounds = OpexCatalogBounds(catalog);
  if (first.low > bounds.railMin) return first.high;
  local probe = clone catalog;
  probe.bounds = clone bounds;
  probe.bounds.railMin = 0;
  foreach (unit in OpexAsyncBuildRailUnitsBeforeTiers(probe)) if (unit.kind == "pax") return unit.high;
  return -1;
}

/* Palier 0 : rangs 0 a 2 * TOP_K - 1 (vingt lignes sans ville commune demandent deux villes
 * chacune). Palier n : jusqu'au rang 2 * TOP_K * 2^n - 1, le doublement des bandes au-dela de
 * 512 cases. Le dernier s'arrete a la derniere ville du catalogue. */
function OpexRailPaxTierList(catalog, low, high)
{
  local tiers = [];
  local count = catalog.towns.len();
  local first = 0;
  local end = 2 * TOP_K;
  while (first < count) {
    local last = (end < count ? end : count) - 1;
    tiers.append({ kind = "pax", cargo = catalog.paxCargo, low = low, high = high,
        examined = 0, inBand = 0, evaluated = 0, produced = 0,
        tier = tiers.len(), rankLow = first, rankHigh = last, reopened = 0 });
    first = end;
    end = end * 2;
  }
  return tiers;
}

/* ------------------------------------------------------------- balayage d'un palier */

function OpexAsyncScanRailBandTiers(s, unit, out, stats)
{
  if (!("tier" in unit)) {
    if (RAIL_PAX_TIER_BEYOND && unit.kind == "pax") {
      local kept = OpexRailPaxBeyondScan(s, unit, out, stats);
      return kept;
    }
    local base = OpexAsyncScanRailBandBeforeTiers(s, unit, out, stats);
    return base;
  }
  local child = OpexRailPaxTierScanTier(s, unit, out, stats);
  return child;
}

/* Une bande de voyageurs hors des paliers (au-dela de leur bord haut), sous le modele : le courrier
 * coupe la borne de recette du balayage borne, et le masque 1 de la garde envoie la bande vers le
 * balayage sans borne. Les deux producteurs prennent ici la borne de la base au defaut, etendue au
 * courrier. Une paire n'est sautee que si la recette maximale de ses
 * voyageurs et de son courrier ne passe pas MIN_RATIO. Les producteurs sont lus a la creation du
 * generateur, dans cet appel. */
function OpexRailPaxBeyondScan(s, unit, out, stats)
{
  ::OpexHubScan = OpexHubScanKept;
  ::OpexHubScanBounded = OpexHubScanBoundedKept;
  local child = OpexAsyncScanRailBandBeforeTiers(s, unit, out, stats);
  ::OpexHubScan = RAIL_PAX_TIER_HUB;
  ::OpexHubScanBounded = RAIL_PAX_TIER_BOUNDED;
  return child;
}

/* Classement une fois par lot, a la premiere unite de palier : production de voyageurs du
 * mois passe, sinon population fois le taux, lue comme le balayage la lit (OpexHubProduction,
 * sans ville servie ni correction rivale), decroissante ; a production egale, identifiant
 * croissant. Cle entiere : (plus forte production - production) * (plus grand identifiant + 1)
 * + identifiant, triee par le tri natif. Rend le rang de chaque ville du catalogue. */
function OpexRailPaxTierRank(s)
{
  local catalog = s.railScanCatalog;
  local towns = catalog.towns;
  local rate = (MAGIC_FIX & 1) != 0 ? OpexBinomialTownPaxRate() : null;
  local prods = [];
  local top = 0;
  local maxId = 0;
  foreach (town in towns) {
    if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
    local p = OpexHubProduction(town, catalog.paxCargo, null, false, rate, true);
    prods.append(p);
    if (p > top) top = p;
    if (town.id > maxId) maxId = town.id;
  }
  local span = maxId + 1;
  local keys = [];
  local index = {};
  foreach (i, town in towns) {
    keys.append((top - prods[i]) * span + town.id);
    index.rawset(town.id, i);
  }
  keys.sort();
  local rank = array(towns.len(), towns.len());
  foreach (r, key in keys) rank[index[key % span]] = r;
  s.paxTierRank <- rank;
  if (DECISION_LOG) OpexDecide("RAIL_PAX_TIER", "phase=rank towns=" + towns.len() + " top=" + top);
}

/* Les villes des rangs 0 a la fin du palier, dans l'ordre du catalogue (memes paires
 * orientees que les bandes), et pour chacune : est-elle d'un palier anterieur ? */
function OpexRailPaxTierScanTier(s, unit, out, stats)
{
  if (DECISION_LOG) OpexRailPaxTierWatch();
  if (!("paxTierRank" in s)) {
    local ranking = OpexRailPaxTierRank(s);
    while (ranking.getstatus() != "dead") {
      resume ranking;
      if (ranking.getstatus() != "dead") yield null;
    }
  }
  local rank = s.paxTierRank;
  local view = [];
  local old = [];
  foreach (i, town in s.railScanCatalog.towns) {
    local r = rank[i];
    if (r > unit.rankHigh) continue;
    view.append(town);
    old.append(r < unit.rankLow);
  }
  unit.paxTierTowns <- view;
  unit.paxTierOld <- old;
  /* Les producteurs sont lus par leur nom a la creation du generateur, dans cet appel :
   * la variante des paliers ne sert qu'a lui. */
  ::OpexHubScan = OpexHubScanTier;
  ::OpexHubScanBounded = OpexHubScanBoundedTier;
  local child = OpexAsyncScanRailBandBeforeTiers(s, unit, out, stats);
  ::OpexHubScan = RAIL_PAX_TIER_HUB;
  ::OpexHubScanBounded = RAIL_PAX_TIER_BOUNDED;
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
}

/* ------------------------------------------------------------- journal (DECISION_LOG) */

/* Le journal RAIL_PAX_TIER decrit chaque palier apres la fin du balayage de sa bande (phase=band_done)
 * et RAIL_BAND. Les lignes de la base ne changent pas : pas un opcode de plus, bit eteint. */
function OpexRailPaxTierLogText(unit)
{
  return " tier=" + unit.tier + " rank_low=" + unit.rankLow + " rank_high=" + unit.rankHigh
      + " reopened=" + unit.reopened;
}

/* Sous le journal, des la premiere unite de palier : suivre les projets publies par les
 * paliers et dire a chaque reselection et a chaque mise a jour incrementale (qui revalide le
 * portefeuille apres une pose) lesquels l'ont quitte, et pourquoi ; doubler chaque ligne de
 * bande d'un palier d'une ligne RAIL_PAX_TIER. */
function OpexRailPaxTierWatch()
{
  if (RAIL_PAX_TIER_TRACK != null) return;
  ::RAIL_PAX_TIER_TRACK = [];
  ::OpexAsyncPublishRailBandBeforeTierLog <- OpexAsyncPublishRailBand;
  ::OpexAsyncPublishRailBand = OpexRailPaxTierPublishLogged;
  ::OpexReselectProjectsBeforeTierLog <- OpexReselectProjects;
  ::OpexReselectProjects = OpexRailPaxTierReselectLogged;
  ::OpexIncrementalUpdateProjectsBeforeTierLog <- OpexIncrementalUpdateProjects;
  ::OpexIncrementalUpdateProjects = OpexRailPaxTierIncrementalLogged;
  ::OpexRailBandPrint = OpexRailPaxTierBandPrint;
}

/* Apres chaque ligne RAIL_BAND d'un palier (rail_band) : meme phase, meme index de lot. */
function OpexRailPaxTierBandPrint(job, phase)
{
  RAIL_PAX_TIER_PRINT(job, phase);
  if (job == null || !("bandLog" in job) || !("tier" in job.bandLog.unit)) return;
  OpexDecide("RAIL_PAX_TIER", "phase=band_" + phase + " index=" + job.bandLog.index
      + OpexRailPaxTierLogText(job.bandLog.unit));
}

function OpexRailPaxTierPublishLogged(owner, s, generated, unit, candidates, stats)
{
  local before = generated.projects.len();
  OpexAsyncPublishRailBandBeforeTierLog(owner, s, generated, unit, candidates, stats);
  if (!("tier" in unit)) return;
  // lot est le tick de debut du lot asynchrone. unit donne les unites traitees et leur total.
  OpexDecide("RAIL_PAX_TIER", "phase=published" + OpexRailPaxTierLogText(unit) + " low=" + unit.low
      + " high=" + unit.high + " evaluated=" + unit.evaluated + " produced=" + candidates.len()
      + " admitted=" + (generated.projects.len() - before)
      + " lot=" + (("startTick" in s) ? s.startTick : -1)
      + " unit=" + (("railBandsCompleted" in s) ? s.railBandsCompleted + "/" + s.railBandCount : "-"));
  local date = AIDate.GetCurrentDate();
  for (local i = before; i < generated.projects.len(); i++) {
    local project = generated.projects[i];
    RAIL_PAX_TIER_TRACK.append({ key = OpexProjectKeyFor(project), tier = unit.tier,
        project = project, date = date });
  }
}

function OpexRailPaxTierReselectLogged(projects, capitalBudget, abandonedPairs = null, lines = null,
    railReadyStock = null)
{
  local selected = OpexReselectProjectsBeforeTierLog(projects, capitalBudget, abandonedPairs, lines,
      railReadyStock);
  OpexRailPaxTierCensus(selected != null ? selected : projects, abandonedPairs, lines, "reselect");
  return selected;
}

function OpexRailPaxTierIncrementalLogged(projects, catalog, budget, lines, capitalBudget, fleetPlan = null,
    abandonedPairs = null, airTouchedTowns = null, railReadyStock = null)
{
  local updated = OpexIncrementalUpdateProjectsBeforeTierLog(projects, catalog, budget, lines, capitalBudget,
      fleetPlan, abandonedPairs, airTouchedTowns, railReadyStock);
  OpexRailPaxTierCensus(updated != null ? updated : projects, abandonedPairs, lines, "incremental");
  return updated;
}

/* null : l'objet est encore au portefeuille ; "replaced" : un autre projet de voyageurs tient
 * sa cle ; "gone" sinon. */
function OpexRailPaxTierPresence(groups, entry)
{
  if (!(entry.key in groups)) return "gone";
  local group = groups[entry.key];
  local list = typeof group == "array" ? group : [group];
  local other = false;
  foreach (p in list) {
    if (p == entry.project) return null;
    if (p != null && p.mode == "rail" && p.kind == "pax") other = true;
  }
  return other ? "replaced" : "gone";
}

/* Cause lue sans rien changer : ligne batie sur la paire, paire abandonnee, paire fermee par la
 * garde, deux bouts servis par notre rail (le validateur du rail ne retire la paire qu'a cette
 * condition, projects_generation.nut), sinon effacee par une publication. */
function OpexRailPaxTierCause(project, abandoned, ctx, air)
{
  if ((project.cargo + "|" + project.src + "|" + project.dst) in ctx.exactLines) return "built";
  if (OpexCandidateIsAbandoned(project, abandoned)) return "abandoned";
  if ((RAIL_PAX_ARBITRAGE_MASK & 1) && OpexRailPaxTierAirClosed(project, air)) return "air";
  if ((project.src in ctx.servedRailOnly) && (project.dst in ctx.servedRailOnly)) return "served";
  return "erased";
}

/* La garde ferme la paire comme son validateur : ville d'une de nos lignes aeriennes ; sous le vivier
 * rail (bit 2), une ville rouverte ne ferme pas un projet chiffre sur son volume net (revAirA,
 * revAirB, chiffres par le vivier) tant que son gain du mois n'est pas nul. Le gain se lit dans le memo
 * du mois sans le remplir ; inconnu, il ne ferme pas un projet chiffre. */
function OpexRailPaxTierAirClosed(project, air)
{
  local a = project.src in air;
  local b = project.dst in air;
  if (!a && !b) return false;
  if (!(RAIL_ESTIM_VIVIER & 2)) return true;
  local c = (("payload" in project) && project.payload != null) ? project.payload : project;
  local memo = RAIL_POOL_ESTIMATE_AIR_MONTH;
  local now = AIDate.GetCurrentDate();
  local known = (memo.ym == AIDate.GetYear(now) * 12 + AIDate.GetMonth(now) - 1) ? memo.towns : {};
  if (a && (!("revAirA" in c) || ((project.src in known) && known[project.src] <= 0))) return true;
  if (b && (!("revAirB" in c) || ((project.dst in known) && known[project.dst] <= 0))) return true;
  return false;
}

function OpexRailPaxTierCensus(projects, abandoned, lines, site)
{
  local track = RAIL_PAX_TIER_TRACK;
  if (track.len() == 0 || lines == null || projects == null || !("candidateGroups" in projects)
      || projects.candidateGroups == null) return;
  local groups = projects.candidateGroups;
  local keep = [];
  local ctx = null;
  local air = null;
  local now = AIDate.GetCurrentDate();
  foreach (entry in track) {
    local cause = OpexRailPaxTierPresence(groups, entry);
    if (cause == null) {
      keep.append(entry);
      continue;
    }
    if (cause == "gone") {
      if (ctx == null) {
        ctx = OpexRailPublishContext(lines, false);
        air = OpexArbitrageAirTownsPlain(lines);
      }
      cause = OpexRailPaxTierCause(entry.project, abandoned, ctx, air);
    }
    OpexDecide("RAIL_PAX_TIER", "phase=lost tier=" + entry.tier + " src=" + entry.project.src
        + " dst=" + entry.project.dst + " cause=" + cause + " age=" + (now - entry.date) + " site=" + site);
  }
  ::RAIL_PAX_TIER_TRACK = keep;
}

/* Villes de nos lignes aeriennes en service, sans partage ferme ou rouvert : la lecture ne
 * remplit aucun memo du vivier rail. */
function OpexArbitrageAirTownsPlain(lines)
{
  local towns = {};
  foreach (line in lines) {
    if (line == null || !("mode" in line) || line.mode != "air"
        || (("scrapping" in line) && line.scrapping)) continue;
    towns.rawset(line.originA, true);
    towns.rawset(line.originB, true);
  }
  return towns;
}

/* ------------------------------------------------------------- publication par ville (bit 4) */

/* Une ville ne recoit qu'une de nos gares de voyageurs : des qu'une ligne y est batie, _tooClose refuse
 * les autres paires de cette ville (too_close_no_join) et le constructeur les abandonne. La coupe d'un
 * palier (TOP_K projets, 2 * TOP_K villes au palier 0) recoit donc d'abord des paires sans ville commune,
 * dans l'ordre de la coupe elle-meme (OpexTopK), puis, s'il reste des places, les meilleures des autres :
 * elles servent de repli quand la premiere paire d'une ville echoue. Un palier de TOP_K candidats ou
 * moins est publie en entier, comme sans le bit. Aucun etat garde entre deux publications. */

/* Villes ou une de nos lignes de rail a deja un bout : ceux que _tooClose compare. Dans taken, une ville
 * vaut false si seule une de nos lignes la tient, true des qu'une paire la prend. */
function OpexRailPaxTierLineTowns(lines)
{
  local taken = {};
  foreach (line in lines) {
    if (line == null || (("mode" in line) && line.mode != "rail")) continue;
    taken.rawset(line.originA, false);
    taken.rawset(line.originB, false);
  }
  return taken;
}

/* Candidats des paires de voyageurs que le lot a deja publiees et que sa fusion gardera (meme validateur
 * qu'OpexAsyncFilterLiveRail). Les projets d'un lot precedent ne comptent pas : cette fusion les remplace. */
function OpexRailPaxTierWaiting(published, lines, abandoned)
{
  local waiting = [];
  local ctx = null;
  foreach (p in published) {
    if (p.kind != "pax") continue;
    if (ctx == null) ctx = OpexRailPublishContext(lines, false);
    if (OpexCandidateStillValidIndexed(p, lines, abandoned, ctx)) waiting.append(p.payload);
  }
  return waiting;
}

/* Le bout qui rejoint une de nos gares (joinEnd) est exempte de cette ligne, comme dans OpexTooCloseHub ;
 * pas d'une autre paire : la gare n'a de voies que pour peu de lignes de plus. */
function OpexRailPaxTierTownsFree(candidate, taken)
{
  local joined = ("joinEnd" in candidate) ? candidate.joinEnd : null;
  return (!(candidate.src in taken) || (joined == "A" && !taken[candidate.src]))
      && (!(candidate.dst in taken) || (joined == "B" && !taken[candidate.dst]));
}

/* Paires dont la jointure tient encore : les refus "stale" d'OpexTooCloseHub (gare remplacee ou pleine,
 * aeroport ouvert depuis le balayage), lus avant de donner une place. Une lecture par ville jointe. */
function OpexRailPaxTierJoinsLive(candidates, lines)
{
  local kept = [];
  local services = {};
  local air = null;
  foreach (candidate in candidates) {
    if ("joinEnd" in candidate) {
      if (air == null) air = OpexHubAirTowns(lines);
      local joined = candidate.joinEnd == "B" ? candidate.dst : candidate.src;
      if (!(joined in services)) services.rawset(joined, OpexOriginService(lines, joined));
      local live = services[joined];
      if (live == null || live.blocked || live.stationId != candidate.joinStationId
          || (candidate.src in air) || (candidate.dst in air)) continue;
    }
    kept.append(candidate);
  }
  return kept;
}

/* Au plus limit paires sans ville commune, dans l'ordre de la coupe ; leurs villes entrent dans taken.
 * Chaque passe lit les TOP_K meilleures paires encore libres ; la premiere est toujours prise et ferme
 * ses villes, donc la boucle finit. */
function OpexRailPaxTierDistinct(candidates, taken, limit)
{
  local first = [];
  local rest = candidates;
  while (first.len() < limit) {
    local free = [];
    foreach (candidate in rest) if (OpexRailPaxTierTownsFree(candidate, taken)) free.append(candidate);
    rest = free;
    local window = OpexTopK(rest, TOP_K);
    if (window.len() == 0) break;
    foreach (candidate in window) {
      if (first.len() >= limit) break;
      if (!OpexRailPaxTierTownsFree(candidate, taken)) continue;
      first.append(candidate);
      taken.rawset(candidate.src, true);
      taken.rawset(candidate.dst, true);
    }
  }
  return first;
}

function OpexAsyncPublishRailBandTierTowns(owner, s, generated, unit, candidates, stats)
{
  if (!("tier" in unit) || candidates.len() <= TOP_K) {
    OpexAsyncPublishRailBandBeforeTierTowns(owner, s, generated, unit, candidates, stats);
    return;
  }
  local taken = OpexRailPaxTierLineTowns(owner._lines);
  // Les paires des paliers precedents passent avant, par la meme regle : une paire de repli, dont une ville
  // est prise par une meilleure, ne retient pas son autre ville.
  local waiting = OpexRailPaxTierJoinsLive(
      OpexRailPaxTierWaiting(generated.projects, owner._lines, owner._abandonedPairs), owner._lines);
  OpexRailPaxTierDistinct(waiting, taken, waiting.len());
  local chosen = OpexRailPaxTierDistinct(OpexRailPaxTierJoinsLive(candidates, owner._lines), taken, TOP_K);
  local distinct = chosen.len();
  if (distinct < TOP_K) {
    local pairs = {};
    foreach (candidate in chosen) pairs.rawset(candidate.src + "|" + candidate.dst, true);
    local others = [];
    foreach (candidate in candidates)
      if (!((candidate.src + "|" + candidate.dst) in pairs)) others.append(candidate);
    foreach (candidate in OpexTopK(others, TOP_K - distinct)) chosen.append(candidate);
  }
  if (DECISION_LOG) OpexDecide("RAIL_PAX_TIER", "phase=towns tier=" + unit.tier + " produced="
      + candidates.len() + " waiting=" + waiting.len() + " distinct=" + distinct + " chosen=" + chosen.len());
  // La base recoit tous les candidats, que ses comptes et son journal lisent ; seule sa coupe change, le
  // temps de cet appel.
  RAIL_PAX_TIER_CUT = { all = candidates, chosen = OpexTopK(chosen, TOP_K) };
  ::OpexTopK = OpexRailPaxTierCut;
  try { OpexAsyncPublishRailBandBeforeTierTowns(owner, s, generated, unit, candidates, stats); }
  catch (error) {
    ::OpexTopK = OpexTopKBeforeTierTowns;
    RAIL_PAX_TIER_CUT = null;
    throw error;
  }
  ::OpexTopK = OpexTopKBeforeTierTowns;
  RAIL_PAX_TIER_CUT = null;
}

function OpexRailPaxTierCut(all, k)
{
  local ours = all == RAIL_PAX_TIER_CUT.all && k == TOP_K;
  return ours ? RAIL_PAX_TIER_CUT.chosen : OpexTopKBeforeTierTowns(all, k);
}

/* ------------------------------------------------------------- zone couverte par nos gares */

/* La base pose le rectangle de chacune de nos gares sur toute la carte avant d'estimer une paire :
 * le cout de cette operation se repete alors a chaque palier. Ici la lecture
 * range les rectangles par carreau du cote d'un carre de ville ; chaque ville ne pose que ceux des
 * carreaux qu'elle touche. Memes cases, memes notes. Une table deja complete (lecture directe du
 * mois) sert telle quelle. */
function OpexRailPaxTierMarkRect(generatorResult, catchmentWork, table, x0, y0, x1, y1, ratings)
{
  local cover = catchmentWork.cover;
  if (ratings != null && table == cover.own) {
    if (!("rects" in cover)) {
      cover.rects <- {};
      cover.near <- {};
      cover.side <- 2 * AIStation.GetCoverageRadius(AIStation.STATION_TRAIN) + 1;
    }
    local side = cover.side;
    local rects = cover.rects;
    local rect = [x0, y0, x1, y1, ratings];
    for (local x = x0 / side; x <= x1 / side; x++) {
      for (local y = y0 / side; y <= y1 / side; y++) {
        local cell = x * 4096 + y;
        if (cell in rects) rects[cell].append(rect);
        else rects.rawset(cell, [rect]);
      }
    }
    return;
  }
  local child = OpexAsyncCatchmentMarkRectBeforeTiers(generatorResult, catchmentWork, table, x0, y0, x1, y1, ratings);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
}

function OpexRailPaxTierCoverage(generatorResult, catchmentWork, center, cargo, radius)
{
  local cover = catchmentWork.cover;
  local box = { value = null };
  local child = null;
  if ("rects" in cover) {
    // La date du contexte est fixe : ce qu'il a lu vaut jusqu'a sa fin.
    local key = center + "|" + cargo + "|" + radius;
    if (key in cover.cache) { generatorResult.value = cover.cache[key]; return; }
  } else {
    child = OpexAsyncCatchmentRefreshCover(box, catchmentWork);
    while (child.getstatus() != "dead") {
      resume child;
      if (child.getstatus() != "dead") yield null;
    }
  }
  local full = cover.own;
  if ("rects" in cover) {
    local near = center + "|" + radius;
    if (!(near in cover.near)) {
      local own = {};
      local side = cover.side;
      local left = AIMap.GetTileX(center) - radius;
      local top = AIMap.GetTileY(center) - radius;
      local right = left + 2 * radius;
      local bottom = top + 2 * radius;
      for (local x = left / side; x <= right / side; x++) {
        for (local y = top / side; y <= bottom / side; y++) {
          local cell = x * 4096 + y;
          if (!(cell in cover.rects)) continue;
          foreach (r in cover.rects[cell]) {
            if (r[0] > right || r[2] < left || r[1] > bottom || r[3] < top) continue;
            child = OpexAsyncCatchmentMarkRectBeforeTiers(box, catchmentWork, own, r[0] > left ? r[0] : left,
                r[1] > top ? r[1] : top, r[2] < right ? r[2] : right, r[3] < bottom ? r[3] : bottom, r[4]);
            while (child.getstatus() != "dead") {
              resume child;
              if (child.getstatus() != "dead") yield null;
            }
          }
        }
      }
      cover.near.rawset(near, own);
    }
    cover.own = cover.near[near];
  }
  // Le contexte n'a qu'un lecteur : la table de la ville y tient lieu de la table entiere.
  child = OpexAsyncCatchmentCoverageBeforeTiers(generatorResult, catchmentWork, center, cargo, radius);
  while (child.getstatus() != "dead") {
    resume child;
    if (child.getstatus() != "dead") yield null;
  }
  cover.own = full;
}

/* ------------------------------------------------------------- pose */

RAIL_PAX_TIER_TRACK <- null;
RAIL_PAX_TIER_CUT <- null;
RAIL_PAX_TIER_BEYOND <- false;
RAIL_PAX_TIER_HUB <- OpexHubScan;
RAIL_PAX_TIER_BOUNDED <- OpexHubScanBounded;
RAIL_PAX_TIER_PRINT <- OpexRailBandPrint; // rail_band.nut is loaded before the tier loader.
OpexRailPaxMailEnabledBeforeBigMap <- OpexRailPaxMailEnabled;
OpexAsyncBuildRailUnitsBeforeTiers <- OpexAsyncBuildRailUnits;
OpexAsyncScanRailBandBeforeTiers <- OpexAsyncScanRailBand;
OpexRailPaxMailEnabled = OpexRailPaxMailEnabledBigMap;
OpexAsyncBuildRailUnits = OpexAsyncBuildRailUnitsTiers;
OpexAsyncScanRailBand = OpexAsyncScanRailBandTiers;
OpexAsyncCatchmentMarkRectBeforeTiers <- OpexAsyncCatchmentMarkRect;
OpexAsyncCatchmentCoverageBeforeTiers <- OpexAsyncCatchmentCoverage;
if (RAIL_PAX_BIG_MAP & 4) {
  OpexTopKBeforeTierTowns <- OpexTopK;
  OpexAsyncPublishRailBandBeforeTierTowns <- OpexAsyncPublishRailBand;
  OpexAsyncPublishRailBand = OpexAsyncPublishRailBandTierTowns;
}

/* Bit 8. Le lot et ses candidats restent en memoire vive dans la VM courante.
 * Ne jamais rattacher cette liste au portefeuille ni au catalogue persiste. */
if (RAIL_PAX_BIG_MAP & 8) {
  RAIL_PAX_RESERVE <- null;

  // La generation par tranches republie aussi les anciens lots de fret. Apres retrait de la
  // ligne, le test des lignes vivantes laisse repasser son devis avec
  // le quai B deja joint. Consommer cet objet seul, jamais la paire :
  // une offre neuve doit pouvoir choisir un autre quai.
  function OpexRecordRailAttemptReserve(c, result, pos, year, plan = null)
  {
    local built = this._recordRailAttemptBeforeReserve(c, result, pos, year, plan);
    if (built && CANDIDATE_SLICES_MODE > 0 && c.kind == "freight"
        && "shared_dest" in c && c.shared_dest == 1 && "joinEnd" in c && c.joinEnd == "B")
      c.reserveQuoteUsed <- true;
    return built;
  }

  // Point commun aux validations par tranches, par index et par balayage, et a
  // la reconstruction synchrone depuis la copie superficielle des candidats ferroviaires.
  function OpexProjectFromCandidateReserve(c)
  {
    if (c != null && "reserveQuoteUsed" in c) return null;
    local project = OpexProjectFromCandidateBeforeReserve(c);
    return project;
  }

  OpexAI._recordRailAttemptBeforeReserve <- OpexAI._recordRailAttempt;
  OpexAI._recordRailAttempt <- OpexRecordRailAttemptReserve;
  OpexProjectFromCandidateBeforeReserve <- OpexProjectFromCandidate;
  OpexProjectFromCandidate = OpexProjectFromCandidateReserve;

  // The rail band publisher appends the new quote last. Replace the previous batch's rail
  // quote before selection, leaving alternatives from other modes intact.
  function OpexReserveSelectFresh(projects, capital, abandoned, lines)
  {
    local changed = false;
    for (local n = this.first; n < this.batch.len(); n++) {
      local group = projects.candidateGroups[OpexProjectKeyFor(this.batch[n])];
      if (group.len() < 2) continue;
      for (local i = group.len() - 2; i >= 0; i--) {
        if (group[i].mode != "rail") continue;
        group.remove(i);
        changed = true;
      }
    }
    if (changed) OpexProjectsRecountGroups(projects);
    local selected = this.selectFresh(projects, capital, abandoned, lines);
    return selected;
  }

  // Bind only the synchronous publication, below the optional town cut.
  function OpexAsyncPublishRailBandUnique(owner, s, generated, unit, candidates, stats)
  {
    // Keep the starting decision and the local eager publication mask.
    local scope = { OpexReselectProjects = OpexReserveSelectFresh,
        selectFresh = OpexReselectProjects.bindenv(this), RAIL_BAND_GATE_MASK = RAIL_BAND_GATE_MASK,
        batch = generated.projects, first = generated.projects.len() };
    local publish = OpexAsyncPublishRailBandBeforeUnique.bindenv(scope);
    publish(owner, s, generated, unit, candidates, stats);
  }

  if (RAIL_PAX_BIG_MAP & 4) {
    OpexAsyncPublishRailBandBeforeUnique <- OpexAsyncPublishRailBandBeforeTierTowns;
    OpexAsyncPublishRailBandBeforeTierTowns = OpexAsyncPublishRailBandUnique;
  } else {
    OpexAsyncPublishRailBandBeforeUnique <- OpexAsyncPublishRailBand;
    OpexAsyncPublishRailBand = OpexAsyncPublishRailBandUnique;
  }

  function OpexAsyncPublishRailBandReserve(owner, s, generated, unit, candidates, stats)
  {
    local before = generated.projects.len();
    local offers = candidates;
    if ((RAIL_PAX_BIG_MAP & 128) && "lotReplay" in unit && "tier" in unit
        && RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.generated == generated) {
      // Rechiffrer les offres en place ne libere pas leurs villes.
      OpexReserveAdopt(RAIL_PAX_RESERVE);
      local held = OpexReserveHeld(RAIL_PAX_RESERVE);
      offers = [];
      foreach (c in candidates) if (OpexRailPaxTierTownsFree(c, held)) offers.append(c);
    }
    OpexAsyncPublishRailBandBeforeReserve(owner, s, generated, unit, offers, stats);
    if (!("tier" in unit)) {
      // La publication a ticks partages refait ses groupes sans RecountGroups.
      if (generated.projects.len() > before) OpexReserveChanged(owner._projects);
      return;
    }
    if (RAIL_PAX_RESERVE == null || RAIL_PAX_RESERVE.generated != generated) {
      OpexReserveStop();
      // Ne pas retenir les generateurs ni rejouer les couches du catalogue du lot.
      local band = { publishedRailPairs = s.publishedRailPairs, snapshot = null, layers = [] };
      ::RAIL_PAX_RESERVE = { owner = owner, work = null, mark = 0, job = band, generated = generated,
          stats = stats, spare = [], live = [], issued = [], unit = unit, tiers = {}, early = null,
          kit = OpexReserveKit(s.catalog) };
      if (RAIL_PAX_BIG_MAP & 128) OpexReserveBoundary(RAIL_PAX_RESERVE);
    }
    local pool = RAIL_PAX_RESERVE;
    local restart = (RAIL_PAX_BIG_MAP & 128) && pool.work != null &&
        (generated.projects.len() > before || ("lotReplay" in unit && candidates.len() > 0));
    if (!restart && generated.projects.len() > before) OpexReserveStop();
    local admitted = {};
    for (local i = before; i < generated.projects.len(); i++) {
      local p = generated.projects[i];
      admitted.rawset(p.payload, true);
      local entry = { project = p, key = OpexProjectKeyFor(p) };
      pool.live.append(entry);
      pool.issued.append(entry);
    }
    // Une relecture du palier remplace les anciens devis, y compris ceux
    // qui passent maintenant dans les offres. Garder les autres paliers.
    if ((RAIL_PAX_BIG_MAP & 128) && "lotReplay" in unit) {
      local revised = {};
      foreach (c in candidates) revised.rawset(OpexProjectPairKey(c.kind, c.cargo, c.src, c.dst), true);
      local kept = [];
      foreach (c in pool.spare) {
        local key = OpexProjectPairKey(c.kind, c.cargo, c.src, c.dst);
        if (key in revised || key in s.publishedRailPairs) delete pool.tiers[c];
        else kept.append(c);
      }
      pool.spare = kept;
    }
    foreach (c in candidates) if (!(c in admitted)) {
      pool.spare.append(c);
      pool.tiers.rawset(c, unit.tier);
    }
    // The entire cut can become invalid while the scan is suspended.
    // With no admitted project there will be no removal to signal us.
    if (restart) {
      // Ne pas reprendre un generateur qui conserve les anciens devis.
      if (pool.spare.len()) pool.work = OpexReserveDrain(pool);
      else OpexReserveStop();
      return;
    }
    if (!pool.live.len()) OpexReserveWake(pool);
    else if (RAIL_PAX_BIG_MAP & 128) OpexReserveChanged(owner._projects);
  }

  // Un seul temoin suffit tant qu'il reste au vivier. Ne verifier les
  // autres qu'a sa sortie, jamais dans la boucle des passes.
  function OpexReserveChanged(projects)
  {
    local pool = RAIL_PAX_RESERVE;
    if (pool == null || pool.live.len() == 0 || projects == null) return;
    if (!("candidateGroups" in projects) || projects.candidateGroups == null) return;
    local groups = projects.candidateGroups;
    while (pool.live.len() > 0) {
      if (OpexReserveOffered(groups, pool.live.top())) {
        if (!(RAIL_PAX_BIG_MAP & 128) || pool.work != null || pool.spare.len() == 0) return;
        pool.early = OpexReserveOvertaken(pool) ? "freight" : OpexReserveOutdated(pool) ? "trains" : null;
        if (pool.early != null) OpexReserveWake(pool);
        return;
      }
      pool.live.pop();
    }
    if ((RAIL_PAX_BIG_MAP & 128) && pool.work == null) pool.early = null;
    OpexReserveWake(pool);
  }

  // Bit 128 : un devis refait par le catalogue du jour garde la paire offerte.
  function OpexReserveOffered(groups, entry)
  {
    local presence = OpexRailPaxTierPresence(groups, entry);
    return presence == null || ((RAIL_PAX_BIG_MAP & 128) && presence == "replaced");
  }

  // La frontiere est le debut de la coupe, meme si elle doit reprendre.
  // Deux poses le meme jour sont ordonnees par leur identifiant de ligne.
  function OpexReserveBoundary(pool)
  {
    local lines = pool.owner._lines;
    pool.firstId <- pool.owner._nextLineId;
    pool.boundary <- lines.len() ? lines.top() : null;
    pool.last <- pool.boundary;
  }

  function OpexReserveOvertaken(pool)
  {
    local lines = pool.owner._lines;
    local last = lines.len() ? lines.top() : null;
    if (last == pool.last) return false;
    pool.last = last;
    local cargo = pool.owner._catalog.paxCargo;
    local freight = false;
    for (local i = lines.len() - 1; i >= 0; i--) {
      local line = lines[i];
      if (line == pool.boundary) break;
      if (line == null || !("buildDate" in line) || (("mode" in line) && line.mode != "rail")) continue;
      if ("lineId" in line && line.lineId < pool.firstId) break;
      if (line.cargo != cargo) freight = true;
      else if (freight) return true;
    }
    return false;
  }

  function OpexBumpLayerRevisionReserve(layer, isEvent = false, stationsChanged = true)
  {
    this._bumpLayerRevisionBeforeReserve(layer, isEvent, stationsChanged);
    if (layer == "lines" && RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.owner == this)
      OpexReserveChanged(this._projects);
  }

  function OpexCatalogEarlyLayerReserve(owner, fresh)
  {
    local moved = OpexCatalogEarlyLayerBeforeReserve(owner, fresh);
    // Le catalogue anticipe peut etre installe sans recompter les offres.
    if (moved && fresh.layer == null && RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.owner == owner)
      OpexReserveChanged(owner._projects);
    return moved;
  }

  // Le portefeuille peut garder une paire du lot precedent. Le recalcul
  // des prix la verse dans le lot sans passer par la publication par bande ferroviaire.
  function OpexReserveAdopt(pool)
  {
    local known = {};
    foreach (e in pool.issued) known.rawset(e.key, true);
    local added = false;
    foreach (p in pool.generated.projects) {
      if (p.kind != "pax") continue;
      local key = OpexProjectKeyFor(p);
      if (key in known) continue;
      local entry = { project = p, key = key };
      pool.issued.append(entry);
      pool.live.append(entry);
      added = true;
    }
    if (!added) return;
    local kept = [];
    foreach (c in pool.spare) {
      if (OpexProjectPairKey(c.kind, c.cargo, c.src, c.dst) in pool.job.publishedRailPairs)
        delete pool.tiers[c];
      else kept.append(c);
    }
    pool.spare = kept;
    if (pool.work != null) {
      if (kept.len()) pool.work = OpexReserveDrain(pool);
      else OpexReserveStop();
    }
  }

  function OpexReserveLotPublish(owner, s, generated, unit, candidates, stats)
  {
    OpexLotBeforeReserve(owner, s, generated, unit, candidates, stats);
    local pool = RAIL_PAX_RESERVE;
    if ("held" in unit && pool != null && pool.generated == generated) OpexReserveAdopt(pool);
  }

  function OpexAsyncRegenAcknowledgeReserve(owner, s)
  {
    OpexAsyncRegenAcknowledgeBeforeReserve(owner, s);
    // La fusion installe le materiel apres le dernier recompte.
    if (RAIL_PAX_RESERVE != null && RAIL_PAX_RESERVE.owner == owner)
      OpexReserveChanged(owner._projects);
  }

  if (RAIL_PAX_BIG_MAP & 128) {
    if (RAIL_LOT_FRESH & 16) {
      OpexLotBeforeReserve <- OpexLotRevisitPublishBeforeByTier;
      OpexLotRevisitPublishBeforeByTier = OpexReserveLotPublish;
    }
    OpexAsyncRegenAcknowledgeBeforeReserve <- OpexAsyncRegenAcknowledge;
    OpexAsyncRegenAcknowledge = OpexAsyncRegenAcknowledgeReserve;
    OpexCatalogEarlyLayerBeforeReserve <- OpexCatalogEarlyLayer;
    OpexCatalogEarlyLayer = OpexCatalogEarlyLayerReserve;
    OpexAI._bumpLayerRevisionBeforeReserve <- OpexAI._bumpLayerRevision;
    OpexAI._bumpLayerRevision <- OpexBumpLayerRevisionReserve;
  }

  // Bit 128. Materiel de voyageurs change depuis la derniere coupe : tous les devis de la reserve ont vieilli.
  function OpexReserveOutdated(pool)
  {
    local current = pool.owner._catalog;
    local kit = pool.kit;
    if (current.wagonByCargo == kit.wagonByCargo && current.locoByCargoWagons == kit.locoByCargoWagons
        && current.locoByCargoWagonsDist == kit.locoByCargoWagonsDist) return false;
    if (!OpexReserveTrains(kit, current)) return true;
    pool.kit = OpexReserveKit(current); // memes profils, tables neuves : ne pas les relire a chaque passage
    return false;
  }

  function OpexReserveKit(catalog)
  {
    local kit = {};
    foreach (field in ["paxCargo", "mailCargo", "railType", "costTrackPerTile", "costStation", "railCoverage",
        "platformLength", "maxTrainLength", "wagonByCargo", "locoByCargoWagons", "locoByCargoWagonsDist"])
      if (field in catalog) kit.rawset(field, catalog[field]);
    return kit;
  }

  function OpexReserveWake(pool)
  {
    if (pool.spare.len() == 0 || pool.work != null) return;
    pool.work = ::OpexReserveDrain(pool); // Never retain the publishing band's selector.
    if (RAIL_PAX_BIG_MAP & 128) OpexReserveBoundary(pool);
    pool.mark = AIController.GetTick();
    ::OpexAsyncRegenStepBeforeReserve <- OpexAsyncRegenStep;
    ::OpexAsyncHasDeferredModeDueBeforeReserve <- OpexAsyncHasDeferredModeDue;
    ::OpexAsyncRegenStep = OpexAsyncRegenStepReserve;
    OpexAsyncHasDeferredModeDue = OpexAsyncHasDeferredModeDueReserve; // Existing global, no extra root load.
  }

  function OpexProjectsRecountGroupsReserve(projects)
  {
    OpexProjectsRecountGroupsBeforeReserve(projects);
    OpexReserveChanged(projects);
  }

  // The synchronous rebuild can replace every group after the band job
  // has closed. Check the installed portfolio after band retention.
  function OpexRebuildProjectsReserve(fleetPlan, airOverride = null, advanceStage = true)
  {
    this._rebuildProjectsBeforeReserve(fleetPlan, airOverride, advanceStage);
    OpexReserveChanged(this._projects);
  }

  function OpexIncrementalUpdateProjectsReserve(projects, catalog, budget, lines, capitalBudget, fleetPlan = null,
      abandonedPairs = null, airTouchedTowns = null, railReadyStock = null)
  {
    local result = OpexIncrementalUpdateProjectsPreReserve(projects, catalog, budget, lines, capitalBudget,
        fleetPlan, abandonedPairs, airTouchedTowns, railReadyStock);
    OpexReserveChanged(result);
    return result;
  }

  function OpexAsyncHasDeferredModeDueReserve() { return true; }

  function OpexReserveStop()
  {
    if (RAIL_PAX_RESERVE == null || RAIL_PAX_RESERVE.work == null) return;
    ::OpexAsyncRegenStep = OpexAsyncRegenStepBeforeReserve;
    ::OpexAsyncHasDeferredModeDue = OpexAsyncHasDeferredModeDueBeforeReserve;
    RAIL_PAX_RESERVE.work = null;
  }

  /* La boucle passe ici une centaine de fois par an des 1935 : une tranche par passage tiendrait tout
   * le catalogue de rail arrete des mois. La coupe prend au plus autant de tours que le reste de la
   * boucle, a la derniere tranche pres. Reporter son depassement sur les passages suivants. */
  function OpexAsyncRegenStepReserve(owner)
  {
    local pool = RAIL_PAX_RESERVE;
    local tick = AIController.GetTick();
    local share = tick - pool.mark;
    if (share > 0) pool.mark = tick;
    // Let the annual guard wait, or the ordinary step cancel a stale job.
    if (owner._portfolioInvalidated || owner._regenerateAfterLoad) {
      local moved = OpexAsyncRegenStepBeforeReserve(owner);
      return moved;
    }
    if (owner._activeWorker != null && owner._activeWorker.kind == "regen_candidates") return false;
    if (share < 0 || tick == owner._lastAsyncGenerationTick || OpexAsyncPoolHoldWaiting(owner, pool)) return false;
    owner._lastAsyncGenerationTick = tick;
    do {
      ::ASYNC_REGEN_WORK_MARK = OpexOpsMeasureBegin();
      resume pool.work;
    } while (pool.work.getstatus() != "dead" && !OpexAsyncPoolHoldWaiting(owner, pool)
        && AIController.GetTick() - tick < share);
    pool.mark = AIController.GetTick();
    local excess = pool.mark - tick - share;
    if (excess > 0) pool.mark += excess;
    if (pool.work.getstatus() == "dead") {
      OpexReserveStop();
      if (RAIL_PAX_BIG_MAP & 128) OpexReserveChanged(owner._projects);
    }
    return true;
  }

  function OpexLoadReserve(version, data)
  {
    OpexReserveStop();
    ::RAIL_PAX_RESERVE = null;
    // En VM reutilisee, Start relit les reglages apres consommation du premier appel.
    ::OPEX_AIR_RAIL_ARBITRAGE_MANUAL = false;
    ::OpexRailPaxMailEnabled = OpexRailPaxMailEnabledBigMap;
    if (RAIL_PAX_TIER_TRACK != null) ::RAIL_PAX_TIER_TRACK = [];
    this._loadBeforeReserve(version, data);
  }

  // La fusion finale du lot peut reinserer un projet sorti, y compris
  // pendant une suspension. Ne commander la coupe que sur le vivier installe.
  function OpexReserveRestored(pool)
  {
    local projects = pool.owner._projects;
    if (projects == null || !("candidateGroups" in projects) || projects.candidateGroups == null) return true;
    if (pool.early != null) return false; // les paires en retard restent offertes
    foreach (entry in pool.issued) {
      if (OpexReserveOffered(projects.candidateGroups, entry)) pool.live.append(entry);
    }
    local restored = pool.live.len() > 0;
    return restored;
  }

  // La fusion peut restaurer un temoin deja depile, meme apres le
  // dernier devis. Reconstituer la pile sur les groupes installes.
  function OpexReserveHeld(pool)
  {
    local held = {};
    pool.live = [];
    foreach (entry in pool.issued) {
      if (!OpexReserveOffered(pool.owner._projects.candidateGroups, entry)) continue;
      pool.live.append(entry);
      held.rawset(entry.project.src, true);
      held.rawset(entry.project.dst, true);
    }
    return held;
  }

  // Profils de materiel et tables par distance : valeurs scalaires, tableaux et tables sans cycle.
  // Une couche inchangee partage ses objets avec le clone, sans parcours.
  function OpexReserveSameProfile(a, b)
  {
    if (a == b) return true;
    if (typeof a != typeof b || (typeof a != "array" && typeof a != "table")) return false;
    if (a.len() != b.len()) return false;
    foreach (key, value in a) {
      if (!(key in b) || !OpexReserveSameProfile(value, b[key])) return false;
    }
    return true;
  }

  function OpexReserveTrains(catalog, current)
  {
    foreach (field in ["paxCargo", "mailCargo", "railType", "costTrackPerTile", "costStation",
        "railCoverage", "platformLength", "maxTrainLength"])
      if ((field in catalog) != (field in current) || (field in catalog && catalog[field] != current[field])) return false;
    foreach (field in ["wagonByCargo", "locoByCargoWagons", "locoByCargoWagonsDist"]) {
      local old = catalog[field];
      local fresh = current[field];
      if (old == fresh) continue;
      foreach (cargo in [catalog.paxCargo, catalog.mailCargo]) {
        local a = old != null && (cargo in old) ? old[cargo] : null;
        local b = fresh != null && (cargo in fresh) ? fresh[cargo] : null;
        if (!OpexReserveSameProfile(a, b)) return false;
      }
    }
    return true;
  }

  function OpexReserveDrain(pool)
  {
    if (OpexReserveRestored(pool)) return;
    local owner = pool.owner;
    local lines = owner._lines;
    local taken = OpexRailPaxTierLineTowns(lines);
    local ctx = OpexRailPublishContext(lines, false);
    local free = [];
    local total = pool.spare.len();
    local busy = 0;
    local seen = {};
    foreach (c in OpexRailPaxTierJoinsLive(pool.spare, lines)) {
      if (OpexOpsMeasureEnd(ASYNC_REGEN_WORK_MARK) >= ASYNC_REGEN_WORK_OPS) yield null;
      local p = OpexProjectFromCandidate(c);
      if (p == null || !OpexCandidateStillValidIndexed(p, lines, owner._abandonedPairs, ctx)) continue;
      local key = OpexProjectKeyFor(p);
      if (key in seen || key in pool.job.publishedRailPairs) continue;
      seen.rawset(key, true);
      if (!OpexRailPaxTierTownsFree(c, taken)) { busy++; continue; }
      free.append(c);
    }

    // Les villes d'une paire en retard lui restent : les autres paires de ces villes attendent en reserve.
    if (pool.early != null) foreach (tile, _ in OpexReserveHeld(pool)) taken.rawset(tile, true);
    local chosen = OpexRailPaxTierDistinct(free, taken, TOP_K);
    local used = {};
    local fresh = [];
    local stats = OpexRailCandidateStats();
    local unit = clone pool.unit;
    unit.examined = 0;
    unit.inBand = 0;
    unit.evaluated = 0;
    unit.produced = 0;
    unit.paxTierOld = [false, false];
    unit.paxTierContext <- OpexHubContext(null);
    local speeds = {};
    local origins = {};
    // Meme portee que le catalogue de la bande ferroviaire, meme si la borne du catalogue
    // ordinaire s'est raccourcie. Relire aussi les populations de repli.
    local catalog = clone owner._catalog;
    catalog.bounds = clone OpexCatalogBounds(owner._catalog);
    catalog.bounds.railMax = OpexMapManhattanSpan();
    local towns = {};
    foreach (town in catalog.towns) towns.rawset(town.tile, town);
    foreach (c in chosen) {
      used.rawset(c, true);
      if (!(c.src in towns) || !(c.dst in towns)) continue;
      origins.rawset(c.src, pool.tiers[c]);
      unit.paxTierTowns = [towns[c.src], towns[c.dst]];
      local scan = OpexHubScanTier(catalog, lines, fresh, stats, owner._abandonedPairs,
          null, null, speeds, PAX_BAND_ALL, null, -1, null, unit);
      while (scan.getstatus() != "dead") {
        resume scan;
        if (scan.getstatus() != "dead") yield null;
      }
    }
    // Comme une bande : publier apres la seule recherche trouvee en vol ici. Les recherches
    // s'enchainent des annees durant ; attendre qu'aucune ne tourne arretait tout le catalogue.
    if (OpexAsyncPoolHoldBegin(owner, pool, "reserve", unit.tier))
      while (OpexAsyncPoolHoldWaiting(owner, pool)) yield null;
    pool.poolHoldSearch <- null;
    // Une pose peut avoir pris une ville pendant une suspension.
    if (OpexReserveRestored(pool)) return;
    // Un materiel neuf perime tous les devis, les premiers compris : refaire la coupe, candidats et
    // enveloppes du pas gardes. Une relecture des villes, plusieurs fois par an, ne la refait pas.
    if (!OpexReserveTrains(catalog, owner._catalog)) {
      pool.work = OpexReserveDrain(pool);
      return;
    }
    if (pool.early != null) {
      local held = OpexReserveHeld(pool);
      foreach (c in chosen) if (!OpexRailPaxTierTownsFree(c, held)) {
        // Repartir du stock intact pour ne perdre aucune paire bloquee.
        pool.work = OpexReserveDrain(pool);
        return;
      }
    }
    taken = OpexRailPaxTierLineTowns(owner._lines);
    local ready = [];
    foreach (c in OpexRailPaxTierJoinsLive(fresh, owner._lines)) {
      if (OpexRailPaxTierTownsFree(c, taken)) ready.append(c);
      else busy++;
    }
    pool.spare = [];
    local tiers = {};
    foreach (c in free) if (!(c in used)) {
      pool.spare.append(c);
      tiers.rawset(c, pool.tiers[c]);
    }
    pool.tiers = tiers;
    local generated = pool.generated;
    local before = generated.projects.len();
    delete unit.paxTierContext;
    if (ready.len() > 0) {
      OpexAsyncPublishRailBandBeforeReserve(owner, pool.job, generated, unit, ready, pool.stats);
      for (local i = before; i < generated.projects.len(); i++) {
        local p = generated.projects[i];
        local entry = { project = p, key = OpexProjectKeyFor(p) };
        pool.live.append(entry);
        pool.issued.append(entry);
        if (DECISION_LOG) {
          entry.tier <- origins[p.src];
          entry.date <- AIDate.GetCurrentDate();
          RAIL_PAX_TIER_TRACK.append(entry);
        }
      }
    }
    local published = generated.projects.len() - before;
    // An empty cut leaves no live project whose removal could wake the rest.
    // Retry through the usual time slice only while the reserve shrinks.
    local again = published == 0 && pool.spare.len() > 0 && pool.spare.len() < total;
    if (again) pool.work = OpexReserveDrain(pool);
    local invalid = total - pool.spare.len() - busy - published - stats.ratioTooLow;
    if (DECISION_LOG) OpexDecide("RAIL_PAX_TIER", "phase=reserve remaining=" + pool.spare.len()
        + " invalid=" + invalid + " taken=" + busy + " ratio=" + stats.ratioTooLow
        + " published=" + published + " cause=" + (pool.early != null ? pool.early : "empty"));
    if (again) return;
    pool.early = null;
    pool.kit = OpexReserveKit(catalog);
  }

  OpexAI._loadBeforeReserve <- OpexAI.Load;
  OpexAI._rebuildProjectsBeforeReserve <- OpexAI._rebuildProjects;
  OpexAI._rebuildProjects <- OpexRebuildProjectsReserve;
  OpexAI.Load <- OpexLoadReserve;
  OpexProjectsRecountGroupsBeforeReserve <- OpexProjectsRecountGroups;
  OpexProjectsRecountGroups = OpexProjectsRecountGroupsReserve;
  OpexIncrementalUpdateProjectsPreReserve <- OpexIncrementalUpdateProjects;
  OpexIncrementalUpdateProjects = OpexIncrementalUpdateProjectsReserve;
  OpexAsyncPublishRailBandBeforeReserve <- OpexAsyncPublishRailBand;
  OpexAsyncPublishRailBand = OpexAsyncPublishRailBandReserve;
}
