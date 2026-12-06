# Secure Trading System for Roblox

Player-to-player trading for items and coins, built so that the usual ways trading systems get
broken don't work: item duplication, last-second item swaps, and modified clients sending
whatever they like. It's server-authoritative, session-locked and covered by 40 unit tests
that run inside Studio.

![Trade window](docs/trade-window.png)

## What it defends against

| Attack | What happens |
|---|---|
| **Dupe by rejoining**: trade, then join another server before the first one saves | Player data is session-locked. A second server can't load it until the first has saved and released it. A server whose lock was taken over can never write its stale copy back. |
| **Bait and switch**: swap a valuable item for a cheap one just before the other player confirms | Any change to either offer resets both players' Ready and Confirm and restarts a countdown. A confirm must name the exact offer version the player saw, so a confirm for the old offer is refused. The other player's offer box flashes and they get a warning. |
| **Offering items you don't own**, someone else's item id, account-bound items | The server checks ownership and tradability when an item is offered and again at the moment of the swap. |
| **Bad numbers**: negative, fractional, NaN, infinite or text coin amounts | Rejected. Coins must be a whole number between 0 and what the player actually has. |
| **Spending an offered item elsewhere** before the trade completes | The final swap re-checks everything. If anything changed, the whole trade is cancelled and nothing moves. Other systems can call `isLocked(userId, uid)` to refuse to touch offered items. |
| **Half-finished trades**: crash, leave or error during the swap | All checks happen first, then both inventories change with no yield in between, so nothing can run in the middle. Leaving mid-trade cancels it. Both players are saved straight after. |
| **Spam and junk**: flooding remotes, malformed arguments | One remote, one entry point: every message is rate-limited (token bucket) and type-checked before any handler runs. Handler errors are caught and never break the server. |
| **Confirm spam** | The swap runs once. Later confirms find no open trade. |

## How a trade works

```mermaid
stateDiagram-v2
    [*] --> Requested: A asks B
    Requested --> Open: B accepts (or both ask each other)
    Requested --> [*]: declined / 20 s timeout
    Open --> Open: add / remove items or coins<br>(version + 1, both un-ready)
    Open --> BothReady: both press Ready
    BothReady --> Open: any change or un-ready
    BothReady --> Confirming: 4 s countdown passes
    Confirming --> Swapped: both confirm the same version<br>and the final re-check passes
    Confirming --> Cancelled: re-check fails
    Open --> Cancelled: cancel, player leaves, 5 min idle
    Swapped --> [*]: both inventories saved
    Cancelled --> [*]: nothing moved
```

## Try it

**Without installing anything:** open `build/TradingDemo.rbxlx` in Roblox Studio and press Play.
You start with coins and some random items. Click **Trade** and choose **Test Bot (Studio only)**:
a server-side bot accepts, offers its best item, gets ready after you and confirms when allowed.
Once per trade it also tries the classic scam: right after you're both ready, it swaps its best
item for its worst. Watch your Ready reset and the warning appear, then decide whether you still
want the trade. (Set `STUDIO_BOT_SWITCHES = false` in `TradeConfig` for an honest bot.)
The bot exists only in Studio and goes through the same checks as a real player.

**With two real players:** in Studio, **Test > Clients and Servers**, 2 players, **Start**.

Build the place file yourself from the sources (Python 3, no Rojo needed):

```powershell
python tools/build_place.py
```

Or sync with [Rojo](https://rojo.space) using `default.project.json`.

## Tests

40 unit tests, in `tests/`, run inside Studio during Play. Players, data and the clock are all
faked, so the tests cover two-player trades and multi-server locking without a second player
or a live DataStore.

- **TradeService**: a full trade both ways, every attack in the table above, request rules,
  expiry, mutual requests, item and inventory limits, rate limiting, Studio's negative user ids
- **TradeSession**: versioning, the ready/confirm state machine, countdown, caps, idle timeout
- **PlayerData**: lock claiming, a second server being refused, release and hand-over, taking
  over a crashed server's lock, a server that lost its lock not overwriting, a late save not
  re-locking after the player left, schema migration, store errors

To run them: enable `ServerScriptService.RunTests` and press Play, or with an MCP client run
`require(game.ServerStorage.UnitTest.RunUnitTest)()` on the server during Play.

The tests were also checked for teeth: with the version check or the final re-check disabled,
the matching tests fail.

## Layout

```
src/shared/   Items.luau (catalog, rarities), TradeConfig.luau (all limits in one place)
src/server/   init.server.luau   wiring: remotes, data, players, autosave, shutdown, Studio bot
              TradeService.luau  validation, requests, sessions, the swap
              TradeSession.luau  one trade's state machine (pure, clock passed in)
              PlayerData.luau    session-locked saving over UpdateAsync
              Inventory.luau     item and coin helpers (pure)
              RateLimiter.luau   token bucket per player
src/client/   init.client.luau   the whole UI, built in code; shows server state, never decides
tests/        RunUnitTest.luau + Cases/*_Test.luau
tools/        build_place.py     sources -> .rbxlx
```

The server modules take their dependencies (data access, clock, messaging) as arguments,
which is what makes them testable and easy to plug into an existing game.

## Putting it in your game

- Replace `Items.Catalog` with your items, and keep inventories as `{ [uid] = itemId }`.
- If you already use ProfileStore or another data layer, pass its data to `TradeService` through
  `getData` / `saveNow` and drop `PlayerData`.
- Call `service:isLocked(userId, uid)` from anything else that removes items (selling,
  crafting, deleting).
- Tune limits in `TradeConfig`.

## Limits, honestly

- After a swap both players are saved straight away, but as two separate DataStore writes. If
  the server dies in the moment between them, one player's copy can roll back and the other's
  not. Closing that gap completely needs a trade ledger (write the trade first, apply it to each
  player idempotently on load). That's the natural next step for a game with valuable items.
- An unpublished place can't use DataStores, so the demo keeps data in memory and says so.
  Publish the place and enable Studio API access to use real saving.
- The audit log prints to the output; a live game would send it to its own logging.
