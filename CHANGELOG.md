# Changelog

All notable changes to OpexAI are documented in this file. Version numbers
follow [Semantic Versioning](https://semver.org): the major version changes
when savegames of the previous version can no longer be loaded.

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
