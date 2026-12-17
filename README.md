# DRBridge

DRBridge lets you inspect and drive a running DragonRealms session from the shell alongside Profanity. Live commands talk to a quiet Lich helper on `127.0.0.1:8067` over local connections – no separate daemon or second login is needed.

## Setup

The bundled Ruby CLI uses only the standard library and requires Lich's detachable listener with `script_list` support and the `;` command prefix. Assuming `DRBridge` and `Lich5` are sibling directories, install the two helper links from their parent directory (Lich loads the same helper under two names so monitoring stays independent of normal requests):

```sh
ln -s ../../../DRBridge/lich/drbridge.lic Lich5/scripts/custom/drbridge.lic
ln -s ../../../DRBridge/lich/drbridge.lic Lich5/scripts/custom/drbridge-watch.lic
```

Add `DRBridge/bin` to your `PATH` (or invoke `./DRBridge/bin/dr` directly), then run `dr --help` for the full command summary or check your session with `dr doctor`:

```sh
export PATH="$PWD/DRBridge/bin:$PATH"
dr doctor
dr status
```

Set `DRBRIDGE_PORT` to target another local Lich port and `DRBRIDGE_LICH` if your Lich installation is not at `../Lich5`.

Run `dr doctor` after updating Lich or whenever the bridge seems unreliable. It checks the installed helper symlinks and any local integration diagnostics even when Lich is offline; when connected, it also verifies cached state, helper revisions, Lich APIs, inventory feed status, and watch connectivity without sending game commands or refreshing inventory.

Use a trusted local listener and avoid sending secrets through the CLI, as Lich or your shell may log inputs. Because Lich caches required Ruby files for the session, restart Lich when idle after updating helper libraries.

## Inspecting state and inventory

Cached views read straight from Lich without sending game commands. `dr status` summarizes your character, room, NPCs, vitals, posture, timers, spells, hands, and scripts, while `dr location`, `dr health`, `dr scripts`, `dr skills`, `dr gains`, and `dr hunt` focus on individual slices. Cached fields such as encumbrance can lag behind the game, and a missing map ID appears as `null` in JSON.

Both `skills` and `gains` (rank changes since Lich's last baseline) accept multiple case-insensitive names – for example, `dr skills First Aid Stealth` or `dr skills "First Aid,Stealth"`. `dr hunt` recognizes stock `hunting-buddy` and `combat-trainer` scripts as well as metadata from a local training integration, reporting room, NPCs, vitality, and mindstates for target or named skills.

For carried inventory, `dr items`, `dr find TEXT`, and `dr inventory CONTAINER` request a fresh snapshot from Lich's extended inventory feed across worn and held items (including closed bags, but excluding room loot and the contents of locked containers). Use `#ID` (such as `dr inventory '#12345'`) when container names overlap, or append `--cached` to read the feed's previous snapshot with its age, even during roundtime.

To query the game directly instead of Lich's cache, use `dr exp [SKILL]`, `dr wealth`, `dr health --fresh`, plain `dr inventory`, or `dr equipment` (worn combat gear via Lich's `DRCI` helper).

## Scripts, travel, and watching

Control Lich scripts with exact, extensionless names via `dr run SCRIPT [ARGS...]`, `dr pause SCRIPT`, `dr resume SCRIPT`, and `dr stop SCRIPT`. Pausing or resuming a script cascades to its child scripts; check `dr scripts` before starting an activity, since DRBridge cannot predict conflicts between arbitrary scripts.

`dr go ROOM_ID` verifies your character and starting room, launches `go2` once, and polls Lich until `go2` exits at the destination (use `dr run go2 TAG` for non-numeric targets). `dr wait ready` waits for roundtime, cast roundtime, and stun to clear while refusing dead or webbed states. Both accept `--timeout N` in seconds, defaulting to 300 for travel and 60 for readiness and sequences. A timeout or Ctrl-C during travel leaves `go2` running, so check `dr scripts` and `dr location` before stopping it.

`dr watch` starts with a snapshot and streams changes roughly once a second while coexisting with sequential normal requests:

```sh
dr watch --seconds 60
dr watch --lines --until combat-trainer
dr watch --skills "Stealth,Skinning,First Aid" --match "you hide" --seconds 60
```

Add `--lines` to include live game and script output (which may contain private messages). Filter locally with `--skills` (comma-separated or repeated) and `--match` (case-insensitive literal substring; implies line capture); filtered watches suppress unrelated state updates such as health and location. Stop automatically with `--seconds N` or `--until SCRIPT`, or disconnect with Ctrl-C without disturbing the game.

## Game commands, sequences, and automation

`dr command "GAME COMMAND"` sends a single line (no semicolons) once, captures output up to a prompt or four seconds, and prints the reply (which Profanity also sees).

For multi-step actions, `dr sequence` accepts 1–25 quoted commands, validates the entire plan up front, requires an idle, mapped character, and rechecks scripts, character, room, posture, hands, and timers before every step:

```sh
dr sequence "get my hood from my backpack" "wear my hood"
```

Supported forms are `LOOK`, `LOOK IN MY ...`, `HEALTH`, `EXP`, `INVENTORY` (plain, `COMBAT`, or `CONTAINERS`), `SIT`, `STAND`, `KNEEL`, `GET MY ... FROM MY ...`, `PUT MY ... IN MY ...`, `REMOVE MY ...`, and `WEAR MY ...`. Any refusal, unexpected state change, or uncertain reply halts a sequence while leaving completed steps in effect; avoid typing commands in Profanity during a sequence so replies do not interleave.

For `PUT MY ... IN MY ...` (using a uniquely named worn container) and `WEAR MY ...`, DRBridge also confirms the item's final location via a fresh inventory snapshot – both in sequences and when issued explicitly through `dr command`.

Every command accepts `--json` (`dr watch` emits one JSON object per event). Command JSON includes capture `status`, parsed `outcome` (`success`, `failed`, or `unknown`), an optional `reason`, and post-command `state`; because a complete capture can still be a game refusal, scripts should check both `status` and `outcome`.

DRBridge never retries an action automatically: if a reply is lost after sending (reported in JSON as `no_reply` / `delivery_uncertain`) or a destination cannot be confirmed, inspect `dr status`, `dr scripts`, or `dr items` before deciding whether to retry. Validation and transport errors go to stderr with exit code 1; failed diagnostics, unfinished trips, stopped sequences, and lost replies under `--json` print their output to stdout and exit with code 2; Ctrl-C exits with code 130.

## Optional training integration and offline reports

Everything above works without a training profile. To connect a custom training dispatcher or offline journals, place a trusted Ruby file at `scripts/custom/lib/drbridge_integration.rb` in your Lich installation (keeping private settings, profiles, and journals outside this repository). Both Lich and the CLI load it into a private namespace, so avoid side effects at load time.

The file should define an `Adapter` module with `CHARACTER`, `DISPATCHER` (extensionless script name), and `ACTIVITIES` (supplying `ROUTES`, `BUSY`, `WRAPPERS`, `resolve(route)`, and `request_stop(script)`), plus optional `Adapter.hunt(script)` and read-only `Adapter.diagnostics`. See `DemoAdapter` in [test/support.rb](test/support.rb) for a minimal example of the module shape (rename or alias it to `Adapter` in your integration file).

Once configured, `dr routes` lists available routes, `dr train ROUTE` invokes your dispatcher, and omitting the script name on `dr pause`, `dr resume`, or `dr stop` targets a single active training wrapper (a cooperative stop resumes paused scripts so they can clean up).

If your adapter also supplies local journal readers – `Adapter.history`, `Adapter.sales`, `Adapter.rates`, `Adapter.summary`, `Adapter.detail`, and `ACTIVITIES.history_command`/`display` (see [test/reports_test.rb](test/reports_test.rb)) – you can query them offline even while logged out:

```sh
dr history First Aid --last 3
dr hunts --last 1
dr rates Evasion --last 20
dr sales --last 3
```

`history`, `hunts`, and `sales` show the latest five matching records by default, while `rates` aggregates all matching records unless limited with `--last N`.

## Development

The CLI and Lich helpers run directly with standard Ruby, while development tasks require Ruby 4 and Bundler:

```sh
bundle install
bundle exec rake
```

The default `bundle exec rake` task runs RuboCop (including `bin/dr` and `lich/drbridge.lic`) and the offline test suite, which uses local sockets and sends no game commands. You can also run `bundle exec rake lint`, `bundle exec rake format` (safe layout fixes only), or `bundle exec rake test` individually, or set `DRBRIDGE_LICH=../Lich5 bundle exec rake test` to run the suite against your installed Lich parsers.
