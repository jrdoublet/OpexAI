# OpexAI architecture

This document is an overview of the public OpexAI source code. It describes the intended responsibilities of the modules, rather than a stable extension API. Source files live inside `ai/OpexAI/` in the development tree and at the root of the packaged AI.

## Runtime and entry point

OpexAI is a Squirrel AI for OpenTTD 15 and NoAI API 15, tested with OpenTTD 15.3; earlier versions also ran on OpenTTD 16.0. The game's AI framework enters through `main.nut`. `info.nut` declares the public settings; `settings.nut` loads them. `globals_pre.nut` declares shared values before the implementation modules are loaded and `globals_post.nut` completes shared setup. The order of the `require` statements and function definitions matters; consult the `require` statements in `main.nut` for the authoritative load order.

The AI runs under a bounded opcode budget per game tick. It divides work among resumable tasks instead of blocking the game while it searches for routes or builds a network. The task queue and scheduling logic live in `scheduler.nut`, `scheduler_tasks.nut`, `orchestrator.nut` and the `task_*.nut` modules.

## From an opportunity to a service

1. **Discover demand.** `catalog.nut`, `candidates.nut` and the spatial helpers identify passenger and freight opportunities, available vehicles, compatible cargo and candidate connections.
2. **Evaluate projects.** `economy.nut` estimates income and operating costs. `projects.nut`, `capital.nut`, `budget.nut` and `tension.nut` compare the candidate projects and check available funds. Internal return estimates and scores are selection heuristics, not guarantees of revenue.
3. **Build infrastructure.** `builder_rail.nut`, `builder_road.nut`, `builder_air.nut` and `builder_water.nut` place the infrastructure and acquire vehicles. Each mode has its own construction restrictions. Some projects can be resumed over several ticks. A failed construction may require cleanup before the next attempt.
4. **Operate and expand.** `task_*.nut`, `lines.nut` and associated helpers operate services, replace or add vehicles where permitted, and reconsider opportunities as demand and cash balances change.
5. **Save and resume.** `persist.nut` stores the AI's state in OpenTTD savegames. The reload process reconciles saved data with the physical world and reconstructs transient caches. Save/load compatibility is version-dependent.

## Modes and their differences

| Mode | Main concerns |
|---|---|
| Rail | Station and platform geometry, track pathfinding, train formation, signaling and service capacity. The current dedicated rail pathfinding code lives under `rail_path/`. |
| Road | Road connectivity, bus and truck stops, town demand, access to industries, and road vehicle fleets. |
| Air | Airport suitability, model and range choice, airport throughput, recovery from failed airport construction, aircraft renewal and airport replacement paid from spare cash, and town-centre feeder buses to airports. |
| Water | Dock selection, navigable connections, and ship operations (experimental: at most one ship per game was built in test games). |

The modes share a candidate portfolio and company budget. Disabling a mode in the public settings prevents OpexAI from planning new services in that mode.

## Observability and maintenance

`events.nut` and `event_handlers.nut` process changes in the game world. `probes.nut` and `ledgers.nut` support diagnostics. The public `log_level` setting controls output to the *AI Debug* window, and `show_signs` controls diagnostic map signs; both are off by default in the public profile. Internal diagnostic identifiers in log messages are implementation details and may change between versions.

The code uses OpenTTD's APIs to discover cargo types and vehicle capabilities at runtime. It does not require the player to install a separate AI library. This design has been tested with default OpenGFX vehicles; it is not a promise that every NewGRF or map configuration will behave identically.

For installation, settings, multiplayer and support information, consult [the user guide](../user/README.md). For a public release's user-visible changes, consult [the changelog](../../CHANGELOG.md). The internal laboratory's performance experiments, private infrastructure, benchmarks and development task lists are outside this public architecture description.
