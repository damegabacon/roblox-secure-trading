-- Tunable limits, shared so the client can show the same numbers the server enforces.
return {
	MAX_ITEMS_PER_SIDE = 8,
	MAX_INVENTORY = 60, -- a trade that would push someone past this is refused
	MAX_COINS = 1_000_000_000,
	CONFIRM_DELAY = 4, -- seconds between "both ready" and confirm being allowed (anti bait-and-switch)
	REQUEST_TIMEOUT = 20, -- seconds a trade request stays open
	REQUEST_COOLDOWN = 3, -- seconds before the same player can be asked again
	IDLE_TIMEOUT = 300, -- a trade with no changes for this long is cancelled
	HISTORY_LENGTH = 20, -- trades kept in each player's history

	-- Commands per player: a burst of RATE_BURST, refilling at RATE_PER_SECOND.
	RATE_BURST = 15,
	RATE_PER_SECOND = 6,

	STARTER_COINS = 500,
	STARTER_ITEMS = 6,

	REMOTES_FOLDER = "TradingRemotes",

	-- In Studio only, a server-side bot you can trade with when you're testing alone.
	STUDIO_BOT_ID = -999,
	STUDIO_BOT_NAME = "Test Bot",
	-- The bot tries one last-second switch per trade (its best item for its worst) so you can
	-- see the bait-and-switch protection work. false = an honest bot.
	STUDIO_BOT_SWITCHES = true,
}
