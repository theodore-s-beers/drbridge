# DRBridge

Use a running DragonRealms session from the shell alongside Profanity. The CLI talks to Lich on `127.0.0.1:8067`. It opens a temporary client connection and closes it when the command finishes. No separate daemon or additional game login is required.

## Getting started

Install the [Lich helpers](#installation-and-tests) first. From the parent directory run `./DRBridge/bin/dr status`. The examples below use a shorter command for the current shell.

```sh
cd DRBridge
export PATH="$PWD/bin:$PATH"
dr --help
dr status
dr skills First Aid
dr skills Stealth Skinning Evasion
dr hunt
```

Set `DRBRIDGE_PORT` for another local Lich listener. Check the character with `dr status` before issuing actions. Every command accepts `--json`. A watch writes one JSON object per event. Validation and transport errors go to standard error with exit code 1. An unfinished trip or stopped sequence prints its result and exits with code 2. Ctrl-C exits with code 130.

## Diagnose the bridge

Run `dr doctor` or `dr doctor --json` after updating Lich or when a connection seems unreliable. It checks the installed helper links and runs any diagnostics supplied by a [local training integration](#optional-training-integration). These checks also run when Lich is offline.

With a connected character, doctor checks cached status, the request and command helper revisions, Lich APIs, and inventory feed availability. It reads one watch snapshot unless another watch is already in use. It never sends a game command, refreshes inventory, or starts or stops training. An inventory age describes the existing cache. A successful diagnostic cannot establish that the next game command will work.

`OK` means the check passed. `WARN` calls out an unconfirmed inventory feed or a mismatch with a configured character. `SKIP` indicates a check could not run. A `FAIL` produces exit code 2 and leaves the report on stdout.

## Inspect cached state

| Command               | Result                                                                        |
| --------------------- | ----------------------------------------------------------------------------- |
| `dr status`           | Character, snapshot time, room, living NPCs, vitals, hands, spell and scripts |
| `dr status --json`    | Full snapshot, including skills                                               |
| `dr health`           | Vitals, bleeding indicator and last known encumbrance                         |
| `dr location`         | Room title, map ID and NPC counts                                             |
| `dr scripts`          | Script names, paused flags and hunt mode                                      |
| `dr skills`           | Ranks, progress and mindstates out of 34                                      |
| `dr skills First Aid` | One or more skills, matched locally without regard to case                    |

These views do not issue game commands. The UTC timestamp records when the helper read Lich. Individual fields may be older. Encumbrance can be stale. Use `dr command health` for the game's injury report. The NPC list can include friendly characters. A missing map ID appears as JSON `null`, especially in transit.

Status also shows posture, ordinary and cast roundtime, active spells, cached circle and TDPs. JSON includes player names, hand IDs, and Lich's per-skill rank gains. Use `dr gains` for changed ranks or `dr gains First Aid` for one skill. Gains use Lich's current baseline, which can be reset during a session. Both `skills` and `gains` accept several names from a single snapshot. For example, `dr skills First Aid Stealth` and `dr skills "First Aid,Stealth"` select the same two rows. An unknown name fails the request. Explicitly requested skills include zero gains when available.

### Current hunt

```sh
dr hunt
dr hunt Skinning Evasion
dr hunt --json
```

`dr hunt` recognizes the stock `hunting-buddy` and `combat-trainer` scripts. It shows the room, NPC count, vitality and current mindstates for any skills you name. A local training integration can identify other hunt scripts and supply a profile, start time, targets, goal and starting mindstates. DRBridge prefers this information when a wrapper and its combat script are both active. Changes include drain and travel. Missing starting values stay unknown.

## Inspect inventory and experience

| Command                        | Source                                                          |
| ------------------------------ | --------------------------------------------------------------- |
| `dr items`                     | Fresh Lich inventory, including bag contents and held items     |
| `dr find logbook`              | Search carried names and descriptions, ignoring case            |
| `dr inventory satchel`         | Direct contents and available capacity of one carried container |
| `dr inventory '#12345'`        | Select a container by its current ID when names overlap         |
| `dr equipment`                 | Worn combat list from Lich's DRCI helper                        |
| `dr exp` or `dr exp First Aid` | Fresh EXP ALL or a single game skill report                     |
| `dr health --fresh`            | Game HEALTH with Lich's wound and injury details in JSON        |
| `dr wealth`                    | Game WEALTH with reported copper totals in JSON                 |

The first four commands ask Lich's extended inventory feed for a fresh snapshot. Append `--cached` to read its previous snapshot with its age, including during roundtime. The feed handles pagination and closed bags. Locked containers have unknown contents. Room loot and items at your feet are excluded. The JSON fields for weight and capacity use the feed's raw units. When the feed is unavailable, `dr inventory` still sends plain INVENTORY and `dr command "look in my satchel"` still works.

## Travel and readiness

`dr go ROOM_ID` launches the installed go2 once. DRBridge checks the character and starting room again before launch, then polls Lich until go2 has ended and the destination ID is confirmed. It handles an already reached destination and refuses an unknown starting room. A trip that ends elsewhere is reported as `stopped short`. A timeout or Ctrl-C leaves the game script alone. Check `dr scripts` and `dr location` before deciding whether to use `dr stop go2`. Use `dr run go2 TAG` for nonnumeric destinations.

`dr wait ready` checks Lich's roundtime, cast roundtime and stun indicators. It refuses a dead or webbed character. This checks timing only. Individual actions can still require free hands or a particular posture.

Use `--timeout N` to set the polling budget in seconds. Travel defaults to 300 seconds. Readiness and sequences default to 60. A request already in flight can finish after that budget. This puts no time limit on training.

## Run and control scripts

| Command                           | Effect                                  |
| --------------------------------- | --------------------------------------- |
| `dr run go2 ROOM_ID`              | Start go2 with a destination            |
| `dr pause wait`                   | Pause a script and its current children |
| `dr resume wait`                  | Resume a script and its paused children |
| `dr stop wait`                    | Ask Lich to terminate the named script  |
| `dr watch --until combat-trainer` | Watch until the script disappears       |

Use exact script names without extensions. Replace `ROOM_ID` with a map number. Scripts run with their usual Lich permissions. Check `dr scripts` before starting an activity. DRBridge cannot predict conflicts between arbitrary scripts.

## Optional training integration

The commands above work without a training profile. To connect a custom training dispatcher, put a trusted Ruby file at `scripts/custom/lib/drbridge_integration.rb` in your Lich installation. Keep private settings, profiles and journals outside this repository. Both Lich and the CLI execute this file, so avoid side effects at load time. The CLI looks in a sibling `Lich5` directory by default. Set `DRBRIDGE_LICH` to the installation directory to override that path. Lich uses its own scripts directory.

Define a module named `Adapter` in the file. See [the sample adapter](test/support.rb) for a minimal example using test scripts. The loader gives each file a private namespace.

- `CHARACTER` identifies the character allowed to use the dispatcher. `DISPATCHER` is its extensionless script name.
- `ACTIVITIES` supplies a `ROUTES` hash, the lists `BUSY` and `WRAPPERS`, and two methods. `resolve(route)` returns a worker command or `nil`. `request_stop(script)` returns true when cleanup has been requested.
- Optional `Adapter.hunt(script)` returns `nil` for unrelated scripts. For hunts, return a hash with a `:hunt` baseline and an optional public `:mode`. The baseline can contain `:profile`, `:started_at` in Unix seconds, `:goal`, `:targets` and `:initial` mindstates keyed by skill name. Use an empty baseline if the start was missed.
- Optional `Adapter.diagnostics` yields a check name, status and detail for `dr doctor`. Keep these checks read-only.

Use `dr routes` to list configured routes and `dr train ROUTE` to start one. The dispatcher handles goals and health checks. Known conflicting activities block a launch. A worker can still exit immediately after starting.

Omit the name on `dr pause`, `dr resume` or `dr stop` to select a single active training wrapper. Ambiguous targets are rejected. A cooperative stop resumes paused scripts so they can clean up. A result of `stop requested` means cleanup may still be underway. Pausing during combat can suspend safety checks while game time continues.

### Offline reports

```sh
dr history --last 3
dr history First Aid
dr hunts --last 1
dr rates Evasion --last 20
dr sales --last 3
```

Reports use the local adapter's journals even when logged out. Changing the listener port has no effect on which records they read. History, hunts and sales show the latest five matching records by default. Rates use all matching records unless limited. Sales show local copper payments, buyers and markups where available. A question mark (JSON `null`) means the amount is unknown. A previous hunt gives context only, since loot can come from several hunts.

Report providers supply `Adapter.history` and `Adapter.sales` as chronological arrays of string-keyed records. `ACTIVITIES.history_command` normalizes recorded commands and `ACTIVITIES.display` gives their display names. `Adapter.rates(rows, skill)` returns per-route rate statistics. `Adapter.summary(hunt)` and `Adapter.detail(visit)` format the hunt report. See [the report tests](test/reports_test.rb) for example records and return values.

## Send a command

```sh
dr command "look"
dr command health --json
dr inventory
```

These issue real game commands and Profanity can see the replies. `dr inventory` sends `inventory`. Commands are sent once without automatic roundtime retries. Use one line without semicolons. Use `dr run` for scripts. Capture ends at a game prompt or after four seconds. Other activity can interleave text. JSON reports capture status and lines. A complete capture says a reply was received, not that the game granted the action. For a partial reply or a connection timeout, check the actual game state before repeating a command.

JSON keeps `status` for capture and adds `outcome` (success, failed or unknown), an optional `reason`, and post-command `state`. A complete prompt can accompany a refusal. Only recognized replies can earn a success classification. Raw commands preserve the original exit behavior, so check both fields when automating. EXP needs a skill row and the TDP footer. EXP ALL also needs the ranks total. WEALTH needs a recognized currency amount. Unrecognized reports preserve their lines and remain unknown.

A dropped reply after a send can leave an action unconfirmed. The CLI names the affected command and warns before any retry. JSON reports `no_reply` with reason `delivery_uncertain`. A stopped sequence includes the uncertain step after any earlier confirmed steps and skips the rest. Check `dr status`, `dr scripts` or `dr items` before deciding what to do. The bridge never resends the action automatically.

## Checked sequences

```sh
dr sequence "look in my satchel" "exp first aid"
dr sequence "get my hood from my backpack" "wear my hood"
```

Quote each step separately. The CLI checks all steps before sending any. Supported forms include LOOK, LOOK IN MY, HEALTH, EXP, INVENTORY (plain, COMBAT or CONTAINERS), SIT, STAND, KNEEL, GET MY … FROM MY …, PUT MY … IN MY …, REMOVE MY … and WEAR MY …. Other commands remain available one at a time through `dr command`.

A sequence accepts 1–25 steps and requires an idle, mapped character. It checks scripts, character, room, posture and hands between steps and again inside Lich before sending. It waits for both timers and uses Lich's item patterns and held IDs to verify hand changes. A refusal, uncertain reply, unexpected state change or timeout stops the sequence. Earlier steps remain in effect. The result includes replies received so far. Check the actual state before resuming after a lost response. Avoid typing game commands in Profanity during a sequence because replies can interleave.

For `put my ITEM in my BAG`, use a uniquely named worn container. The sequence checks the held item and destination IDs before sending. After the hand changes, a fresh Lich inventory snapshot must show that exact item inside that exact bag. WEAR checks the item's worn status by ID. The same explicit forms through `dr command` also request confirmation after a successful hand change. This can add one read-only inventory refresh. A missing or stale feed, roundtime, a merged stack, or an unexpected location can result in `destination_unconfirmed`. Inspect the inventory before retrying. Other raw commands such as default STOW or a PUT into a room receptacle lack an explicit personal destination.

## Monitor events

```sh
dr watch --seconds 60
dr watch --lines --until combat-trainer
dr watch --skills "Stealth,Skinning,First Aid" --until hunting-buddy
dr watch --match "you hide" --match "you slip" --seconds 30
dr watch --skills Stealth --match "you hide" --seconds 60
dr watch --json
```

Start with a snapshot, then report changes to location, NPCs, vitals, hands, posture, roundtime, prepared and active spells, scripts and skills, sampled about once a second. Brief changes between samples may be missed. Add `--lines` to include live game text and script output, which may include private messages. `--until NAME` ends on the first sample where that script is absent. Ctrl-C disconnects the observer and leaves the game and other scripts running. One watch can coexist with ordinary requests. Issue ordinary requests sequentially because Lich runs one instance of each helper.

For a quieter watch, `--skills` prints the selected rows once and then only changes to those skills. Use commas between names or repeat the option. `--match` enables game lines and prints those containing any of the supplied phrases (literal, case-insensitive). A match-only watch can stay silent until a line matches. Combine both filters to see both kinds of events. Adding `--lines` to a skills-only watch includes all game lines. Filtering applies to JSON too, including the first snapshot.

Filtered watches suppress unrelated updates, including health and location. Use plain `dr watch` for general monitoring. The CLI filters locally, so matching lines can still contain private text. The time and script exit conditions apply even when the filters produce no output.

## Installation and tests

These examples assume DRBridge and Lich5 are sibling directories. The bundled Ruby CLI uses the standard library. Lich loads the same quiet helper under two names to keep monitoring independent of actions. To restore missing links from the directory above DRBridge, use

```sh
ln -s ../../../DRBridge/lich/drbridge.lic Lich5/scripts/custom/drbridge.lic
ln -s ../../../DRBridge/lich/drbridge.lic Lich5/scripts/custom/drbridge-watch.lic
```

This requires Lich's detachable listener with script_list support and the semicolon command prefix. Use a trusted local listener. Requests carry encoded arguments and a random correlation ID. The helper replies only to the matching loopback peer. Encoding is reversible. Avoid sending secrets, since Lich or the shell may log inputs. Lich caches required Ruby files for the session.

## Development

Run these commands from DRBridge with Ruby 4 and Bundler. The CLI and Lich helpers can still run directly without the development tools.

```sh
bundle install
bundle exec rake
```

The default task runs RuboCop and the offline test suite. To run individual tasks, use

| Command                                        | Effect                                                 |
| ---------------------------------------------- | ------------------------------------------------------ |
| `bundle exec rake lint`                        | Check Ruby layout and lint rules without editing files |
| `bundle exec rake format`                      | Apply safe layout corrections only                     |
| `bundle exec rake test`                        | Run the tests with synthetic data                      |
| `DRBRIDGE_LICH=../Lich5 bundle exec rake test` | Run the same tests with installed Lich parsers         |

RuboCop also checks `bin/dr` and `lich/drbridge.lic`. The tests use local sockets and send no game commands.
