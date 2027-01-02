OpexAI - an AI for OpenTTD
==========================

Version: 1.0.5 (AI version 14)
Author:  jrdoublet
URL:     https://github.com/jrdoublet/OpexAI
License: GNU General Public License, version 3 or later (GPL-3.0-or-later)


Description
-----------

OpexAI is a computer-controlled transport company. It can use railways,
road vehicles (buses and trucks) and aircraft; ships are experimental. It
compares possible routes across these modes by their expected return on
investment, builds the selected lines and grows their fleets within the
money available to the company. Its state is stored in the savegame.

Keep a copy of your saved game and the OpexAI package you used to
create it. To resume a game, use the same version of OpexAI. This
build cannot restore the AI's work in progress from older versions.


Requirements
------------

- OpenTTD 15 or later (AI API version 15). Development and testing use
  OpenTTD 15.3.
- No AI libraries need to be installed.


Settings
--------

level              Easy / Medium (default) / Hard / Custom.
                   Easy gives competitors more room. Medium plays like
                   the former Hard. Hard plays like the former Custom.
                   Only Hard allows exclusive transport rights, a second
                   airport in the same town and a ship depot in front of
                   a dock.
                   Custom uses Medium rules. With passenger CargoDist
                   enabled, it looks for connecting trains at shared stations.
use_trains         Build railways (default: on).
use_road_vehicles  Build bus and truck services (default: on).
use_aircraft       Build airports and aircraft (default: on).
use_ships          Build docks and ships, experimental (default: on).
show_signs         Show debug signs on the map (default off). Available
                   on Medium, Hard and Custom. Detailed yearly signs require
                   log_level 1 or 2.
log_level          AI log verbosity: 0 = off (default); 1 or 2 = decision
                   log. Values 1 and 2 produce the same log.

Settings are read when the AI starts or a savegame is loaded; they cannot
be changed while the AI is running.

Easy is a much weaker opponent. In tests before 1.0.0, its yearly profit was about 48% lower than on the old Hard.


Known limitations
-----------------

- If the game blocks a transport mode or sets its vehicle limit to zero
  when you load a save, OpexAI may keep that mode off. After you allow
  it again and set a positive limit, save the game and reload it.
- Tested mainly in the temperate climate, with default OpenGFX vehicles and
  no NewGRFs: 256x256 and 1024x1024 maps starting in 1930, 1950, 1970 and
  1990, and 512x512 maps starting in 1930 and 1970.
- Earlier development versions played 21 games in the arctic, tropical
  and toyland climates starting in 1930 or 1970. OpexAI started slowly
  in 1930, when few vehicles were on sale. In toyland it built nothing
  before 1946.
- On maps of 2048x2048 tiles, OpexAI starts very slowly and may build
  little for a long time; this size has only been tried in two-year test
  games. Use maps of up to 1024x1024 tiles.
- Only ordinary, non-electrified railways are built: no electrified rail,
  monorail or maglev.
- Road vehicles only, on maps of 1024x1024 tiles and larger: OpexAI opens
  almost no bus routes between towns, only those that the game
  subsidises. In a game starting in 1930, it can stay without any vehicle
  for almost three years.
- Very early starts: OpexAI keeps the maximum loan until it earns money.
  In a game that starts several decades before the first vehicles are on
  sale, its company can go bankrupt before it can build anything.
- Debug signs: during development, OpenTTD crashed on Windows after 9 to
  10 years of a game played with all of OpexAI's debug signs on. Leave
  show_signs off in long games.
- Easy: the rules about primary industries and station catchment
  areas are checked when a route is planned, and not always again just
  before building. On Easy, the catchment rule is not always applied to
  extensions of OpexAI's stations, or to its town bus and mail stops when
  trains, aircraft and ships are all off.
- Ships are experimental: in our test games OpexAI built at most one ship
  per game, and only on some maps.


License
-------

Copyright (C) 2026 jrdoublet

This program is free software: you can redistribute it and/or modify it
under the terms of the GNU General Public License as published by the Free
Software Foundation, either version 3 of the License, or (at your option)
any later version.

This program is distributed in the hope that it will be useful, but WITHOUT
ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
more details: <https://www.gnu.org/licenses/>.


Third-party code
----------------

OpexAI contains no third-party code. Its rail pathfinder (rail_path/) was
written from scratch for OpexAI; it replaces earlier modified copies of
OpenTTD NoAI libraries, which were removed.


Credits
-------

- Author: jrdoublet.
- OpenTTD and its AI scripting interface: the OpenTTD team and contributors,
  <https://www.openttd.org>.
