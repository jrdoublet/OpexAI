# OpexAI user guide

This guide covers OpexAI 1.0.5 (AI version 14).

## Requirements

- **OpenTTD 15 or later.** OpexAI uses AI API version 15, so OpenTTD 14 and
  older cannot list or load it. This version was tested with OpenTTD 15.3
  only. Earlier versions of OpexAI also ran on OpenTTD 16.0.
- No AI libraries need to be installed: OpexAI does not import any library
  from Online Content.

## Installation

### From Online Content (BaNaNaS)

1. Start OpenTTD and click **Check Online Content** in the main menu.
2. Search for **OpexAI**; the content type is *AI*.
3. Tick OpexAI and click **Download**.

The game installs the AI and it becomes available immediately.

### Manual installation

1. Download `OpexAI` from the [Releases page](https://github.com/jrdoublet/OpexAI/releases), or
   from the BaNaNaS website.
2. Put the archive in the `ai` folder of your OpenTTD user directory. OpenTTD
   reads `.tar` archives directly; you can also extract it so that you get an
   `OpexAI` folder that contains `info.nut` and `main.nut`. Usual locations:
   - Windows: `Documents\OpenTTD\ai\`
   - macOS: `~/Documents/OpenTTD/ai/`
   - Linux: `~/.local/share/openttd/ai/` (older installations may use
     `~/.openttd/ai/`)
3. Restart OpenTTD, or rescan the AIs (`rescan_ai` in the console).

### Choosing OpexAI for a game

Open **AI Settings** (main menu, or *AI/Game Script Settings* in a running
game), select a computer player slot and pick **OpexAI**. Use **Configure** to
change its settings before the company starts.

## Settings

OpexAI has seven settings. They are read when the AI starts and when a saved
game is loaded. They cannot be changed while the AI is running, so choose them
before the company starts.

| Setting | Values | Default | Effect |
|---|---|---|---|
| `level` | Easy (0), Medium (1), Hard (2), Custom (3) | Medium | Play style, see [Difficulty](#difficulty). |
| `use_trains` | on / off | on | Build railways and trains. |
| `use_road_vehicles` | on / off | on | Build bus and truck services. |
| `use_aircraft` | on / off | on | Build airports and aircraft. |
| `use_ships` | on / off | on | Build docks and ships (experimental, see [Known limitations](#known-limitations)). |
| `show_signs` | on / off | off | Show debug signs on the map (Medium, Hard and Custom). |
| `log_level` | 0 (off), 1 or 2 (decision log) | 0 | Amount of information written to the *AI Debug* window. |

Notes:

- When a transport mode is switched off, OpexAI neither searches for nor builds
  routes of that mode.
- With `log_level` set to 0, OpexAI still reports warnings and errors. Values 1
  and 2 enable the same decision log; they may be separated in a later version.
- On Medium, Hard and Custom, enabling `show_signs` with `log_level` at 0 gives you
  a reduced set of signs. For detailed yearly signs per route and per
  vehicle, also set `log_level` to 1 or 2.

## Difficulty

Choose how OpexAI competes with other companies. The level changes which
actions it can take. It does not set a construction speed or a line limit.

**Easy is a much weaker opponent.** In tests before 1.0.0, its yearly profit was about 48% lower than on the old Hard.

- **Easy** gives competitors more room. OpexAI avoids building or upgrading
  airports in towns where another company has an airport. It avoids primary
  industries already served by a competitor and tries to keep rival stations
  outside the catchment areas of new railway stations and road stops. It
  may run town advertising campaigns when the expected gain exceeds the cost.
  It leaves debug signs off even if you enable `show_signs`.
- **Medium (default)** plays like the former Hard. OpexAI may compete for
  the same industries, overlap station catchment areas and use the last
  airport slot in a town. It may add road stops to airports and railway
  stations to reach more passengers and use drive-through stops. It can
  replace an airport with a larger one, but can have only one airport of
  its own in each town.
- **Hard** plays like the former Custom. It allows everything Medium does.
  Only Hard lets OpexAI buy exclusive transport rights, build a second
  airport in the same town or place a ship depot in front of a dock.
  OpexAI buys exclusive rights only if its company value after paying
  would still exceed that of every competitor.
- **Custom** uses Medium rules. When passenger CargoDist is enabled at
  startup, OpexAI looks for another town to serve from either end of a new
  passenger railway. Travellers can change trains at the shared station.

On Easy, OpexAI checks for rival airports when planning a route and again
before construction starts. It checks industries and station catchment
areas during planning, so a competitor can still move in before OpexAI
builds. The catchment rule does not cover airports or docks and can miss
station extensions. In road-only games it can also miss town bus and mail
stops.

Easy usually avoids drive-through stops. Exceptions include town bus and
mail services and busy routes in road-only games, subsidised bus services
and truck stops that restore cargo acceptance at a railway station.

## When the company is short of money

The game warns a company that has been in debt for several months, beyond the
loan it can still take. OpexAI then holds back its new projects and sends one
or more passenger aircraft to a hangar. It sells them only if it is still short
of money the next month, and only as many as it needs. It keeps at least one
aircraft on every route, and it never sells trains, road vehicles, ships, mail
aircraft, stations or airports for this. Projects start again about a month
after the company can pay a month of expenses again.

## Savegames and multiplayer

- OpexAI saves its state, including the selected level, in the savegame.
- To resume a game, use the same version of OpexAI. Keep a copy of the
  original game and AI package before upgrading. This build cannot restore
  the AI's work in progress from older versions.
- Several OpexAI companies can play in the same game. The first company is
  named "OpexAI", the next ones "OpexAI #2", "OpexAI #3" and so on.
- In multiplayer games, AI players run on the server.

## Known limitations

- OpexAI has been tested mainly in the **temperate** climate, with the default
  OpenGFX vehicles and without NewGRFs: on 256x256 and 1024x1024 maps starting
  in 1930, 1950, 1970 and 1990, and on 512x512 maps starting in 1930 and 1970.
  Much smaller or larger maps, other start years and vehicle NewGRFs have not
  been tested and may give poor results or unexpected behaviour.
- The arctic, tropical and toyland climates have been tried in 21 games of 10
  or 20 years with earlier development versions: 18 games on 256x256
  maps starting in 1930 or 1970, and three on 1024x1024 maps starting in 1970.
  There was no script error and no bankruptcy, and OpexAI made a profit in the
  last year of every game.
- In these three climates few vehicles are on sale in 1930: with the default
  vehicles, there is no train before 1944 in the arctic and tropical climates,
  and in toyland no train, road vehicle, ship or aircraft before 1935. OpexAI
  starts slowly there. In the toyland games starting in 1930, it built nothing
  before 1946. Start in 1970 for a stronger opponent.
- In test games on 1024x1024 maps starting in 1970 and 1990, OpexAI 1.0.5
  earned less than 1.0.4 on average in each of the first three years. It
  earned more from the fourth year on.
- With road vehicles only, on maps of 1024x1024 tiles and larger, OpexAI opens
  almost no bus routes between towns, only those that the game subsidises. In
  a game starting in 1930, it can stay without any vehicle for almost three
  years, until the game offers a subsidy. In our few test games
  with road vehicles only, it earned 29% to 48% of the profit of an AAAHogEx
  competitor limited to road vehicles.
- Very early starts: OpexAI borrows the maximum loan at the start and keeps it
  until it earns money. In a game that starts several decades before the first
  vehicles are on sale (before about 1880 with the original vehicles and the
  default interest rate), its company can go bankrupt before it can build
  anything.
- Debug signs: during development, OpenTTD crashed on Windows after 9 to 10
  years of a game played with all of OpexAI's debug signs on. We do not know
  whether `show_signs` alone can cause it. Leave it off in long games.
- On maps of 2048x2048 tiles, OpexAI starts very slowly and may build little
  for a long time. This map size has only been tried in two-year test games.
  Use maps of up to 1024x1024 tiles.
- OpexAI builds only ordinary, non-electrified railways. It does not use
  electrified rail, monorail or maglev.
- Ships are experimental. In our test games OpexAI built at most one ship per
  game, and only on some maps.
- Settings cannot be changed during a running game (see [Settings](#settings)).

## Reporting a problem

Open an issue on the [issue tracker](https://github.com/jrdoublet/OpexAI/issues) with:

- the OpexAI and OpenTTD versions;
- the climate, map size and start year, and the list of NewGRFs, if any;
- if possible, a savegame and the contents of the *AI Debug* window, with
  `log_level` set to 2.
