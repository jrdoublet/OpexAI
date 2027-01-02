# Changelog

All notable changes to OpexAI are documented in this file. Each section says
which savegames can be loaded.

## [1.0.5] - 2027-01-02

OpexAI earns more on large maps. It opens and renews its routes better, works
with CargoDist, and starts building again sooner after you load a game.
Internal AI version 14 (`GetVersion`). Games saved with 1.0.4 or older are not
continued: start a new game, or keep the old package to finish one.

### Test results

We played the same fifty games on twenty map seeds with 1.0.4 and with 1.0.5:
20-year games on 1024x1024 maps in the temperate climate, with many towns
(number of towns: High), without CargoDist, on the default level, with all
transport types on and one AAAHogEx competitor in each game. The table shows
the profit of the last year as a percentage of AAAHogEx's profit in the same
games.

| Start year | Maps | 1.0.4 | 1.0.5 |
|---|---|---|---|
| 1930 | 20 | 87% | 115% |
| 1950 | 10 | 80% | 123% |
| 1970 | 10 | 97% | 130% |
| 1990 | 10 | 86% | 121% |

Averaged over the four start years, the profit of the last year was 37.5%
higher than with 1.0.4 (95% confidence interval: 35.1% to 39.9%). There was no
script error in these fifty games. We also used these maps while developing
this version, so the results may be better than on other maps. The games of
1.0.4 were played before its last fix, the restart of replaced vehicles.

### Added

- Level Custom: it follows the rules of Medium and, when the game distributes
  passengers between destinations (CargoDist), it can extend a passenger
  railway from one of its stations, so that passengers change trains there.
  This is not the Custom of 1.0.0 to 1.0.2, which is now called Hard. Medium
  remains the default.
- Air, at the game's aircraft limit: OpexAI can now replace small airports with
  larger ones and switch their planes to larger models. It can also close its
  least profitable routes between airports that are too small for large planes,
  with their shuttle buses, when new routes with larger planes should earn
  more.
- Air: when vehicle breakdowns are on, OpexAI replaces the planes of an ageing
  model with a more reliable one on routes where breakdowns slow the flights,
  if the purchase should pay for itself.
- Air: with spare cash, OpexAI replaces its mail planes with a model that
  should carry more mail, if this should pay for itself.

### Changed

- Rail and air: OpexAI estimates the profit of its routes from the game in
  progress instead of fixed values. For railways, it uses the cost of the
  tracks it has already planned in that game, the part of a town that the
  station covers, and the effect of the age of trains on station ratings. For
  aircraft, it uses the mail capacity of the planes it has already bought when
  it chooses the planes of a route and their number. On maps smaller than
  1024x1024 tiles, it keeps the fixed values.
- Rail: when OpexAI finds a better engine for the trains of a line, the game
  now changes the engine of each train at its next service visit to a depot.
  Before, OpexAI stopped one train of the whole company at a time to rebuild
  it. Vehicle groups such as "OpexLoco 12-34" may appear in its group list.
- Rail: OpexAI checks its full passenger lines with a single train more often,
  and can give more of them a passing track and a second train.
- Rail: on single-track passenger lines with three trains or more, a train
  that has loaded everything waiting at its station now leaves without a full
  load when another train is waiting for that station. Adding another passing
  track no longer stops every train of the line.
- Rail: the search for a second track gets more time, and takes the real cost
  of bridges, tunnels and slopes into account even when OpexAI has enough cash
  to repay its loan.
- Towns (Medium, Hard and Custom): when a town refuses a bus stop at an
  airport or a shuttle to the town centre, OpexAI plants trees to improve its
  rating and tries again later.
- Many calculations were made cheaper in script time: station sites, the list
  of projects, statues, shuttle buses, and the preparation of saves. OpexAI
  also checks the game's road vehicle limit before it prepares to buy a bus.

### Fixed

- On maps of 1024x1024 tiles and larger, OpexAI could stop working with a
  script error while it updated its list of railway projects. Its vehicles
  kept running, but it built nothing more.
- OpexAI could stop working when a freight wagon was withdrawn from sale while
  a railway line that needed it was being prepared.
- If a shuttle bus stop could not be removed after a failed purchase, OpexAI
  could stop opening town shuttles for years.
- With CargoDist for passengers or mail, planes could leave passengers waiting
  for another plane at an airport where they could have been delivered, and
  OpexAI lost much of its income. Planes now unload everything at each airport
  that accepts all they carry. Games without CargoDist are not affected.
- Trains sent to a depot while moving could turn around in the wrong place and
  get lost. On lines with several trains, OpexAI now sends a train to be
  replaced or lengthened only while it stands at a station or is already in a
  depot. On a one-way freight loop, the train stops at its own scheduled depot
  visit.
- Town shuttle buses that OpexAI wanted to sell could wait in a depot for
  months, and so could trucks in games with road vehicles only.
- Saved games: after loading, OpexAI could build very little for months,
  because it had to search for its railway projects again. It now keeps them
  in the save. In our tests, six months after loading, it still had one to
  three routes fewer than in the same game played without loading.
- Saved games: after loading, OpexAI replaced no airport before the next
  January.
- Saved games: after loading, OpexAI forgot the depots at the far end of its
  railway lines and could cancel an engine change there.
- Saved games: if a game was saved while OpexAI was buying a train, a mail
  plane or a shuttle bus, it could lose track of the vehicle. It now finds it
  again after loading.

### Known limitations

- In the games starting in 1970 and 1990, OpexAI earned less than 1.0.4 on
  average in each of the first three years (for example 19% less in the second
  year from 1970). It earned more from the fourth year on.
- In the games starting in 1930, the lead over AAAHogEx shrinks between years
  10 and 18.
- In the games starting in 1950 and 1990, OpexAI ended with fewer trains than
  1.0.4 on average, but with a higher profit.
- Playing with a single transport type was only checked with one game for each
  start year (two for road vehicles only in 1930), without script error. In the
  last year, against an AAAHogEx limited to the same transport type, OpexAI
  earned 95% to 159% of its profit with trains only, 86% to 235% with aircraft
  only, and 29% to 48% with road vehicles only. So few games are not a
  measurement.
- Road vehicles only, on maps of 1024x1024 tiles and larger: OpexAI opens
  almost no bus routes between towns, only those that the game subsidises. In
  a game starting in 1930, it can stay without any vehicle for almost three
  years, until the game offers a subsidy. 1.0.4 behaves in the same way.
- The profit on Easy, Hard and Custom, on other map sizes, in other climates
  and with CargoDist was not measured with this version.
- Long games: turn on "Vehicles never expire" in the game settings. Without
  it, OpexAI may stop opening railway lines when the last ordinary locomotives
  are withdrawn from sale, after 2021 in the temperate climate and possibly
  from about 2008 in the others.
- Very early starts: OpexAI borrows the maximum loan at the start and keeps it
  until it earns money. In a game that starts several decades before the first
  vehicles are on sale (before about 1880 with the original vehicles and the
  default interest rate), its company can go bankrupt before it can build
  anything.
- Saved games: if a game is saved while OpexAI is opening an air route, one or
  two planes that were already paid for can be left without orders after
  loading.
- When two airports cost more than expected, because of trees or uneven land,
  OpexAI can run out of money for the first plane and remove both airports
  again. We saw this in development games starting in 1970 and 1990.
- Debug signs: during development, OpenTTD crashed on Windows after 9 to 10
  years of a game played with all of OpexAI's debug signs on. We do not know
  whether `show_signs` alone can cause it. Leave it off in long games.
- OpexAI only builds ordinary, non-electrified railways.
- This version was tested with OpenTTD 15.3 only.

## [1.0.4] - 2026-12-30

A reliability release. OpexAI now restarts vehicles that stayed stopped in a
depot after the game replaced them, and saved games keep more of the work in
progress. Internal AI version 13 (`GetVersion`). Savegames of 1.0.0 to 1.0.3
can be loaded, and games saved with 1.0.3 keep their level. Keep a copy of
your saved game before upgrading: an older version may lose track of work in
progress if you load a game saved with 1.0.4.

### Test results

This version is not meant to earn more, and it does not. We compared its code
with 1.0.3 in 20-year games on fifty 1024x1024 maps (20 starting in 1930 and
10 each in 1950, 1970 and 1990), in the temperate climate, with all transport
types on and one AAAHogEx competitor. The average profit of the last year was
0.6% higher and the total profit 0.2% higher. Both differences are too small
to tell apart from chance. There was no script error and no bankruptcy.

The restart of replaced vehicles was added after these games. It made no
measurable difference in 100 ten-year games on 256x256 maps starting in 1930.

### Fixed

- Trains, buses, trucks and planes could stay stopped after the game replaced
  them in a depot or hangar while OpexAI had asked them to stop there. The new
  vehicle has another number, and OpexAI kept waiting for the old one. It now
  follows the new number, and restarts vehicles that no longer need to stay
  there. It also checks for them when a saved game is loaded. In a saved
  test game, two trains stopped in this way ran again after loading. For
  buses, trucks and planes, this was only tested in simulation.
- Air: if a game was saved just after OpexAI recorded a replacement passenger
  plane, OpexAI can finish assigning its orders and start it after loading.
- Air: if a game was saved while OpexAI was recording the crash of a mail
  plane, it still remembers that one plane needs replacing.
- Saved games: if a game was saved during the annual review, OpexAI keeps the
  last complete report on its routes.
- Before some delayed sales, OpexAI checks that the vehicle still serves both
  stations of its route.

### Changed

- Emergency aircraft sales stop when cash and available credit cover one month
  of estimated expenses.
- Rail: when replacing a bridge, OpexAI looks for a cheaper model that can
  still handle the speed of its trains.
- Rail: on long freight routes with two tracks, OpexAI checks the second track
  and its platforms before building the line.

### Known limitations

- In the ten 1024x1024 games starting in 1970, the profit of the last year was
  1.2% lower than with 1.0.3 on average, and lower on nine maps out of ten.
  The total profit over 20 years was 0.5% lower, which may be chance.
- This version was tested with OpenTTD 15.3 only.

## [1.0.3] - 2026-12-29

OpexAI earns much more on large maps. A new safety net sells aircraft when the
company is close to bankruptcy, and there are now three difficulty levels.
Internal AI version 12 (`GetVersion`). Savegames of 1.0.0, 1.0.1 and 1.0.2 can
be loaded; after loading, the game continues with the behaviour of this
version, and the saved level is converted as described below.

### Test results

We changed 39 internal settings together and compared the new defaults with
the former ones. These are 20-year games on 1024x1024 maps in the temperate
climate, five maps per start year, on the default level, with all transport
types on and one AAAHogEx competitor. The average profit of the last year, in
millions of pounds:

| Start year | Former defaults | New defaults | Change |
|---|---|---|---|
| 1930 | 7.9 | 21.1 | 2.7 times |
| 1950 | 27.6 | 42.9 | +55% |
| 1970 | 51.4 | 65.5 | +28% |
| 1990 | 36.0 | 49.2 | +37% |

The new defaults earned more on each of the twenty maps. OpexAI ended these
games with about 360 trains on average, instead of about 100. Both sides used
this version of the code; 1.0.2 itself was not replayed.

In ten-year games on 50 maps each, played with a slightly earlier development
version, the profit of the last year was 40% higher on 512x512 maps starting
in 1930, 3% higher on 512x512 maps starting in 1970 and 4% higher on 256x256
maps starting in 1930. There was no clear difference on 256x256 maps starting
in 1950.

### Added

- Safety net: when the game reports that the company is in trouble, OpexAI
  holds back its new projects and sends one or more passenger aircraft to a
  hangar. It sells them only if its cash plus the loan it can still take is
  still below zero the next month, and only as many as it needs. It keeps at
  least one aircraft on every route and never sells trains, road vehicles,
  ships, mail aircraft, stations or airports for this. Projects start again
  about a month after the company can pay a month of expenses again. In three
  test games on 1024x1024 maps, the company went bankrupt without the safety
  net and survived with it.

### Changed

- Levels: there are now three, Easy, Medium (the default) and Hard. Medium
  plays like the former Hard, and Hard plays like the former Custom. Only Hard
  allows exclusive transport rights, a second airport in the same town and a
  ship depot in front of a dock. When you load an older game, Easy and Medium
  become Easy, Hard becomes Medium and Custom becomes Hard. OpexAI remembers
  that choice in subsequent saves.
- Settings: `difficulty` was renamed to `level`. New games ignore any old
  `difficulty` choice in `openttd.cfg`. Choose a level again or play on Medium.
- Rail, maps of 1024x1024 tiles and larger: OpexAI now builds passenger
  railways when aircraft are enabled too, starting with the largest towns. In
  our earlier test games of this kind, its trains only carried freight. The new
  trains also carry mail and, on Medium and Hard, their stations can get extra
  bus stops to reach more of the town.
- Rail: OpexAI can now plan long railways while only weak locomotives are on
  sale. It used to give slopes a much higher cost with these locomotives, and
  the search for a long route then often failed. This mainly concerns games
  starting in 1930.
- Rail: before planning a freight railway, OpexAI checks that the destination
  accepts the cargo where the station would be.
- Rail: OpexAI now replaces a bridge that slows its trains when the game offers
  a faster model for it, if the time saved should pay for the work and a month
  of expenses stays in the bank. New bridge models appear in 1995, 2005 and
  2010, so this mainly concerns long games. It was added after the tests above.
  In 20-year games on nine 1024x1024 maps starting in 1990, it made no clear
  difference to the profit.
- Start of the game, maps of 1024x1024 tiles and larger: OpexAI compares its
  best railway with its best air route and starts with the one that should
  bring in more money. Until now it started with aircraft whenever it could.
- Air: when a new aircraft model comes on sale, OpexAI reviews its fleet right
  away instead of at its next monthly review.
- Air: at the game's aircraft limit, OpexAI stops looking for new air routes
  and gives the time to its other tasks.
- Towns: OpexAI can build statues in several towns in the same month, if it can
  also pay for its waiting projects.
- Many calculations were made cheaper in script time, so OpexAI comes back to
  construction sooner, above all on large maps.

### Fixed

- Rail: if a game was saved while OpexAI was turning a freight railway into a
  loop, the work was never finished after loading. It is now completed, or
  undone if the land is no longer free.
- Air: if an aircraft was replaced just before a game was saved, its route
  could stop growing for weeks after loading.
- Saved games: if a game was saved again while OpexAI was still restoring it,
  part of what it had remembered was lost, such as its exclusive rights and
  its list of bridges to replace. The planned times of some tasks were also
  lost on every load.
- Saved games: if the first vehicle of a route had disappeared, OpexAI could
  mistake a new vehicle with the same number for one of that route.
- Air: near the edge of the map, OpexAI could count no passengers around a
  possible airport site.
- Air: the first aircraft of a route to a new airport could leave almost empty,
  because its full-load order was given too late.
- The yearly profit of a route now includes the vehicles replaced during the
  year.
- Ships: the expected income of crossings that take more than a month was too
  high.

### Known limitations

- In the 1024x1024 games starting in 1990, the profit of the fifth year was
  about 15% lower than with the former defaults. It was higher from the ninth
  year on.
- The arctic, tropical and toyland climates were played again with a
  development version of December 26 and 27: 21 games of 10 or 20 years, 18 on
  256x256 maps starting in 1930 or 1970 and three on 1024x1024 maps starting in
  1970. There was no script error and no bankruptcy, and OpexAI made a profit
  in the last year of every game.
- In these climates few vehicles are on sale in 1930, and OpexAI starts slowly.
  In the toyland games starting in 1930 it built nothing before 1946, and its
  profit after 20 years was less than a tenth of its competitor's.
- In toyland, with trains or aircraft enabled and the default station
  catchment (both are the defaults), while no bus is on sale OpexAI only
  considers truck routes of up to 7 tiles.

## [1.0.2] - 2026-12-24

OpexAI can now keep finding air routes in later years and spend spare cash on
better aircraft and larger airports. It built much larger networks in our
large-map tests. Internal AI version 11 (`GetVersion`). Savegames of 1.0.0 and
1.0.1 can be loaded; after loading, the game continues with the behaviour of
1.0.2. The seven settings and their defaults are unchanged.

### Added

- Air: OpexAI can now use spare cash to switch the aircraft of profitable
  routes to a better-suited model, also while it is still repaying its loan;
  several routes can be switched in the same month. In 1.0.1 this waited until
  the loan was repaid (the game already renewed worn-out aircraft with the same
  model). The aircraft are sent to a hangar and replaced by the game's
  autoreplace, so temporary vehicle groups such as "OpexRenew 216-221" may
  appear in OpexAI's group list.
- Air: OpexAI can now replace one of its airports with a larger type (City,
  Metropolitan or International) in the same town and under the same station,
  one airport at a time, so that the route can use larger aircraft or reach
  more passengers. The old airport is removed first (a busy airport is closed
  until it is empty), so no second airport is added. Houses are never
  demolished; OpexAI may level ground, clear trees or dead-end pieces of road,
  plant trees to win the town's approval, and remove then rebuild its own
  unused stops joined to the airport. If rebuilding fails, the station stays
  without an airport for a while: OpexAI retries for up to about two months
  and, if nothing works, closes the routes of that airport. A replacement is
  only started when the game's aircraft limit leaves room for all the new
  aircraft; once the airports are done, the new aircraft join the route one by
  one, each starting before an old aircraft unloads and goes to a hangar to be
  sold. If room or money runs out during this change, the route keeps its
  remaining old aircraft for the time being. A game saved during a replacement
  can be loaded: OpexAI then continues the replacement, or drops it and may plan
  it again later. On Hard and Custom, a bus or truck stop that OpexAI serves at
  the airport can be moved to a nearby drive-through stop; on Easy and Medium,
  a replacement that would need this is not attempted. On Easy, no replacement
  is started in a town where another company has an airport.

### Changed

- Air: OpexAI keeps finding new air routes in later years. From its second
  year, its search of the map now runs in small steps shared with its other
  tasks and looks at fewer airport pairs at a time. It also skips new links
  between two of its existing airports when their aircraft already cover the
  estimated demand.
- Air: the limits of 30 new air routes per year and 250 in total are removed;
  money and the game's aircraft limit still apply. This mostly matters on
  large maps.
- Road: on Hard and Custom, OpexAI can now use spare cash to add town-centre
  bus and mail services at more of its airports, where its aircraft leave with
  unused capacity.
- Large maps (512x512 and 1024x1024 tiles): OpexAI builds a much larger
  network. Long calculations that kept it busy for weeks at a time now run in
  small steps shared with its other tasks, and construction comes back more
  often.
- Rail: OpexAI now checks that a factory still has enough goods to spare
  before it looks for a long-distance rail route.
- Several internal calculations were made cheaper in script time (railway
  planning, air and bus reviews, savegame bookkeeping).
- The mix of vehicles can change: in our test games starting in 1950, the
  aircraft and airport changes led to more aircraft and fewer road vehicles on
  average.
- Settings: on Hard and Custom, `show_signs` alone now places fewer debug
  signs; set `log_level` to 1 or 2 as well for the detailed yearly figures per
  route and per vehicle.
- With `log_level` at 1 or 2, the AI Debug window now also logs aircraft
  renewal, airport replacement and vehicle tracking. With `log_level` at 0, an
  unexpected error during an airport replacement can still write an error
  line.
- Internal names in the source code were rewritten to be readable, so script
  error messages and the code are easier to follow. The renaming itself does
  not change how the AI plays.

### Fixed

- Easy and Medium: the airport rules of these levels were only checked when a
  route was planned, so a route planned before another company arrived could
  still be built later. On Easy, OpexAI could thus open an airport in a town
  where another company already had one; on Medium, it could take the last
  airport place of a smaller town where a single other company had an airport.
  Both rules are now checked again just before work starts on each new
  airport. This defect was already present in 1.0.0 and 1.0.1.
- When the game reused the number of a replaced vehicle, OpexAI could list one
  vehicle on two routes and leave another one unlisted. When a savegame is
  loaded, OpexAI now removes such double entries and restores the missing
  links when it can identify the route.
- Rail: once monorail wagons were on sale (from about 1999 in temperate games),
  OpexAI could pick them for its ordinary railway. The depot then refused the
  train, and OpexAI stopped opening new railway lines. It now only picks wagons
  that run on the track it builds.
- Rail: when no depot site could be found for a new line, OpexAI removed the
  unfinished line and could try the same route again right away, several
  times in a row. It now waits before retrying that route.
- Rail: when OpexAI gave up waiting for a train to reach a depot to be
  lengthened, the train could be left stopped in the depot.
- Rail: on passenger lines opened the year before, OpexAI read the income of the
  first, partial year as a full year when deciding whether to add a train, and
  declined too often. That first income is now scaled to a full year.
- Air: from 1960, when the small airport can no longer be built, OpexAI could no
  longer choose aircraft for its existing small airports, so their aircraft
  were no longer replaced by newer models.
- Air: a crash before a route's first full yearly report could leave the route
  empty for good. OpexAI now uses the route's forecast earnings to decide on a
  replacement, and checks both airports before buying.
- Road: on Hard and Custom, when OpexAI removed a new town-centre stop because
  the rest of the service could not be built, and right away built another
  town-centre stop on the same spot, it could stop opening bus and mail services
  between towns and its airports and railway stations, and adding vehicles to
  these services, for the rest of the game.
- Large maps: construction could stall for a long time while OpexAI searched
  after another company opened an airport, or recalculated its projects after
  an industry opened or closed. That search now runs in steps, and an industry
  that opens or closes only updates the listings of that industry.
- Loading a savegame in which OpexAI has several thousand routes could exceed
  the game's time limit for loading and stop the AI.

### Known limitations

- In our ten-year test games starting in 1930, last-year profit was about 1.2%
  lower with the vehicle number fix above (100 paired games). The difference
  is small, close to the noise of these tests, and its cause has not been
  found yet. In games starting in 1950 we measured no difference.
- The aircraft and airport changes paid off in our test games on 256x256 maps
  starting in 1950 and, over twenty years, in 1930. Over twenty years in games
  starting in 1970 or 1990, no gain was measured.
- On large maps, construction can still pause while OpexAI updates its plans.
- With a script opcode limit much higher than OpenTTD's default, OpexAI does
  not yet use the extra budget to refresh its list of projects faster. In a few
  long test games on 1024x1024 maps with such settings, the list stopped being
  refreshed after five to six years.
- Maps of 2048x2048 tiles: one cause of the very slow start is fixed, but this
  size has only been tried in two-year test games, where OpexAI grew slowly.
  Use maps of up to 1024x1024 tiles.
- Easy and Medium: the rules about primary industries and station catchment
  areas are checked when OpexAI plans a route and chooses its station sites,
  and not always again just before building. If another company builds there in
  the meantime, OpexAI can still build next to it. On Easy, the catchment rule
  is not always applied to extensions of OpexAI's existing stations, or to its
  town bus and mail stops when trains, aircraft and ships are all switched off.
- On Easy and Medium, OpexAI can still build drive-through road stops in three
  cases, although the user guide of 1.0.0 and 1.0.1 said it built none: for bus
  and mail services, and on busy road routes, when trains, aircraft and ships
  are all switched off; for a bus service opened for a passenger subsidy
  (possible, though not seen in our test games); and as a truck stop that
  restores the cargo acceptance of one of its railway stations. On these
  levels, OpexAI adds no bus stops to airports or railway stations to widen
  their catchment area, and its bus and mail services to them use ordinary
  stops. The user guide has been corrected.
- Easy and Medium were checked in ten-year games starting in 1950, including a
  save and reload, but their profit has not been compared with Hard again.
- OpexAI builds only ordinary, non-electrified railways. It does not use
  electrified rail, monorail or maglev.
- OpexAI can open many more air routes, so other companies may face more
  competition in the same towns.
- Ships are still experimental. Earlier texts said that OpexAI built no ships in
  our test games; in fact it built at most one ship per game there, and only on
  some maps.
- Development tests used the temperate climate, default vehicles and no
  NewGRFs: games of ten and twenty years on 256x256 maps starting in 1930,
  1950, 1970 and 1990, and games of ten years on 512x512 and 1024x1024 maps
  starting in 1970. Other climates, NewGRF vehicles and other combinations
  have not been tested.

## [1.0.1] - 2026-12-21

Bug fix release. Internal AI version 10 (`GetVersion`). Savegames of 1.0.0 can
be loaded.

### Fixed

- On maps of 1024x1024 tiles or more, OpexAI could stop with a script error
  during its first year ("You are not allowed to execute any DoCommand"). Smaller
  maps were not affected.

### Known limitations

- On maps of 2048x2048 tiles, OpexAI built nothing in a four-year test game: its
  first search for air routes takes too long. Use maps of up to 1024x1024 tiles.

## [1.0.0] - 2026-12-21

First public release. Internal AI version 9 (`GetVersion`); requires OpenTTD 15
or later (AI API 15). Tested with OpenTTD 15.3; also runs on OpenTTD 16.0.

### Features

- Multimodal company: railways, road vehicles (buses and trucks) and aircraft.
  Each mode can be switched off in the settings.
- Route selection that compares candidates across modes by expected return on
  investment, within the money available to the company.
- Construction of stations, track, roads, airports and depots, followed
  by vehicle purchases and fleet growth on existing lines.
- Savegame support: the AI state is stored in the savegame and restored on
  load.
- Several OpexAI companies can share a game; they are named "OpexAI",
  "OpexAI #2", "OpexAI #3" and so on.
- No dependency on AI libraries from Online Content.

### Settings

- Seven player settings: `difficulty`, `use_trains`, `use_road_vehicles`,
  `use_aircraft`, `use_ships`, `show_signs` and `log_level`. See the
  [user guide](docs/user/README.md#settings).
- No debug signs on the map and no decision log by default.
- Difficulty levels Easy, Medium, Hard (default) and Custom control fair-play
  rules towards other companies. Easy and Medium are clearly weaker opponents
  than Hard.

### Known limitations

- Tested only in the temperate climate, on maps from 256x256 to 1024x1024
  tiles, starting in 1930 and 1970, with default OpenGFX vehicles and no
  NewGRFs.
- Ships are experimental: the code for docks and ships is included, but no
  ships were built in our test games.
- Savegames from development versions earlier than 1.0.0 cannot be loaded.
