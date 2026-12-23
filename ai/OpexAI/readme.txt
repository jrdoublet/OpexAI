OpexAI - an AI for OpenTTD
==========================

Version: 1.0.2 (AI version 11)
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


Requirements
------------

- OpenTTD 15 or later (AI API version 15). Tested with OpenTTD 15.3;
  also runs on OpenTTD 16.0.
- No AI libraries need to be installed.


Settings
--------

difficulty         Easy / Medium / Hard (default) / Custom.
                   Controls fair-play rules towards other companies. Easy
                   and Medium add courtesy rules, which make them clearly
                   weaker opponents; they do not slow down construction or
                   cap the number of lines. Custom allows anticompetitive
                   actions such as buying exclusive transport rights.
use_trains         Build railways (default: on).
use_road_vehicles  Build bus and truck services (default: on).
use_aircraft       Build airports and aircraft (default: on).
use_ships          Build docks and ships, experimental (default: on).
show_signs         Show debug signs on the map (default: off); Hard
                   and Custom only. The detailed yearly signs also
                   need log_level 1 or 2.
log_level          AI log verbosity: 0 = off (default); 1 or 2 = decision
                   log. In 1.0.2, values 1 and 2 produce the same log.

Settings are read when the AI starts or a savegame is loaded; they cannot
be changed while the AI is running.


Known limitations
-----------------

- Tested only in the temperate climate, with default OpenGFX vehicles and
  no NewGRFs: 256x256 maps starting in 1930, 1950, 1970 and 1990, and
  512x512 and 1024x1024 maps mostly starting in 1970.
- On maps of 2048x2048 tiles, OpexAI starts very slowly and may build
  little for a long time; this size has only been tried in two-year test
  games. Use maps of up to 1024x1024 tiles.
- Only ordinary, non-electrified railways are built: no electrified rail,
  monorail or maglev.
- Easy and Medium: the rules about primary industries and station catchment
  areas are checked when a route is planned, and not always again just
  before building. On Easy, the catchment rule is not always applied to
  extensions of OpexAI's stations, or to its town bus and mail stops when
  trains, aircraft and ships are all off.
- Ships are experimental: in our test games OpexAI built at most one ship
  per game, and only on some maps.
- Savegames of 1.0.0 and 1.0.1 can be loaded; savegames from development
  versions earlier than 1.0.0 cannot.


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
