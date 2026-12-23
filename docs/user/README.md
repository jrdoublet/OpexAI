# OpexAI user guide

This guide applies to OpexAI 1.0.2.

## Requirements

- **OpenTTD 15 or later.** OpexAI uses AI API version 15, so OpenTTD 14 and
  older cannot list or load it. It was developed and tested with OpenTTD 15.3
  and also runs unchanged on OpenTTD 16.0.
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
| `difficulty` | Easy (0), Medium (1), Hard (2), Custom (3) | Hard | Play style, see [Difficulty](#difficulty). |
| `use_trains` | on / off | on | Build railways and trains. |
| `use_road_vehicles` | on / off | on | Build bus and truck services. |
| `use_aircraft` | on / off | on | Build airports and aircraft. |
| `use_ships` | on / off | on | Build docks and ships (experimental, see [Known limitations](#known-limitations)). |
| `show_signs` | on / off | off | Place debug signs on the map (Hard and Custom only). Useful only for investigating the AI's behaviour. |
| `log_level` | 0 (off), 1 or 2 (decision log) | 0 | Amount of information written to the *AI Debug* window. |

Notes:

- When a transport mode is switched off, OpexAI neither searches for nor builds
  routes of that mode.
- With `log_level` set to 0, OpexAI still reports warnings and errors. In
  version 1.0.2, values 1 and 2 enable the same decision log; they may be
  separated in a later version.
- With `show_signs` on and `log_level` at 0, OpexAI places a reduced set of
  signs. The detailed yearly signs per route and per vehicle also need
  `log_level` at 1 or 2.

## Difficulty

The difficulty setting controls how OpexAI behaves towards other companies. The
lower levels do not slow down construction or cap the number of lines; they rule
out some ways of competing with other companies. **These restrictions still make
Easy and Medium clearly weaker opponents.** In tests made before version 1.0.0
(50 ten-year games per comparison, starting in 1930, against one other AI),
yearly profit was about 48% lower on Easy and 41% lower on Medium than on Hard.
The gap has not been measured again since, nor for other start years.

- **Hard (default):** full play, without anticompetitive actions. OpexAI never
  builds a second airport in a town where it already has one. It may replace
  one of its airports with a larger type in the same town: the old airport is
  removed first, and no houses are demolished.
- **Medium:** as Hard, with additional courtesy rules. OpexAI does not take the
  last airport place of a town where a single other company already has an
  airport (except in the largest towns), does not compete for a primary
  industry already served by another company, does not add bus stops to its
  airports or railway stations to widen their catchment area, and does not
  place debug signs, even when `show_signs` is on. Its bus and mail services to
  airports and railway stations use ordinary road stops, not drive-through
  ones. OpexAI can still build drive-through road stops in three cases: for bus
  and mail services, and on busy road routes, when trains, aircraft and ships
  are all switched off; for a bus service opened for a passenger subsidy; and
  as a truck stop that restores the cargo acceptance of one of its railway
  stations. It also runs town advertising campaigns when their expected gain
  exceeds their cost.
- **Easy:** as Medium, and OpexAI also does not build an airport, or replace
  one of its own with a larger type, in a town where another company already
  has one. It also avoids railway stations and road stops that would have
  another company's station within their catchment area. This last rule does
  not cover airports or docks, and it is not always applied to extensions of
  OpexAI's own stations, or to its town bus and mail stops when trains,
  aircraft and ships are all switched off.
- **Custom:** removes the restrictions above, may build a second airport in a
  town it already serves, and allows anticompetitive actions such as buying
  exclusive transport rights. OpexAI only buys them
  while its company value, once the price is paid, stays above that of every
  other company.

The airport rules of Medium and Easy are checked when a route is planned and
again just before work starts on each new airport (a competitor that builds
while that work is under way is not detected). The rules about primary
industries and catchment areas are checked when OpexAI plans a route and
chooses its station sites: if another company builds there in the meantime,
OpexAI can still build next to it.

## Savegames and multiplayer

- OpexAI saves its state in the savegame and resumes after loading.
- Savegames made with OpexAI 1.0.0 or 1.0.1 can be loaded with 1.0.2; after
  loading, the game continues with the behaviour of 1.0.2.
- Savegames made with development versions earlier than 1.0.0 cannot be
  loaded with OpexAI 1.0.0 or later.
- Several OpexAI companies can play in the same game. The first company is
  named "OpexAI", the next ones "OpexAI #2", "OpexAI #3" and so on.
- In multiplayer games, AI players run on the server.

## Known limitations

- OpexAI has been tested only in the **temperate** climate, with the default
  OpenGFX vehicles and without NewGRFs: on 256x256 maps starting in 1930, 1950,
  1970 and 1990, and on 512x512 and 1024x1024 maps mostly starting in 1970.
  Other climates, much smaller or larger maps, other start years and vehicle
  NewGRFs have not been tested and may give poor results or unexpected
  behaviour.
- On maps of 2048x2048 tiles, OpexAI starts very slowly and may build little
  for a long time. Version 1.0.2 fixes one cause of this, but this map size has
  only been tried in two-year test games. Use maps of up to 1024x1024 tiles.
- OpexAI builds only ordinary, non-electrified railways. It does not use
  electrified rail, monorail or maglev.
- Ships are experimental. In our test games OpexAI built at most one ship per
  game, and only on some maps.
- Easy and Medium were last measured before version 1.0.0, in games starting
  in 1930 (see [Difficulty](#difficulty)).
- Settings cannot be changed during a running game (see [Settings](#settings)).

## Reporting a problem

Open an issue on the [issue tracker](https://github.com/jrdoublet/OpexAI/issues) with:

- the OpexAI and OpenTTD versions;
- the climate, map size and start year, and the list of NewGRFs, if any;
- if possible, a savegame and the contents of the *AI Debug* window, with
  `log_level` set to 2.
