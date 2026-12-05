-- Tests for ServerScriptService.TradingServer.TradeService, with fake players, data and clock.
-- Covers the full trade, every rule a client could try to break, and leaving mid-trade.
return function(t)
	local ReplicatedStorage = game:GetService("ReplicatedStorage")
	local ServerScriptService = game:GetService("ServerScriptService")
	local Items = require(ReplicatedStorage.TradingShared.Items)
	local config = require(ReplicatedStorage.TradingShared.TradeConfig)
	local server = ServerScriptService.TradingServer
	local TradeService = require(server.TradeService)
	local Inventory = require(server.Inventory)
	local expect = t.expect

	local function makeWorld()
		local world = { sent = {}, saves = {}, logs = {}, players = {}, data = {}, clock = 0 }
		local nextId = 0
		world.service = TradeService.new({
			config = config,
			Items = Items,
			getData = function(p) return world.data[p.UserId] end,
			saveNow = function(p) table.insert(world.saves, p.UserId) end,
			send = function(p, kind, payload)
				table.insert(world.sent, { to = p.UserId, kind = kind, payload = payload })
			end,
			getPlayer = function(userId) return world.players[userId] end,
			now = function() return world.clock end,
			time = function() return 1_700_000_000 end,
			newId = function()
				nextId += 1
				return "trade" .. nextId
			end,
			log = function(event) table.insert(world.logs, event) end,
		})
		function world.addPlayer(userId, name, items, coins)
			local player = { UserId = userId, Name = name, DisplayName = name }
			local data = Inventory.template()
			data.coins = coins or 0
			for uid, itemId in items or {} do
				data.items[uid] = itemId
			end
			world.players[userId] = player
			world.data[userId] = data
			return player
		end
		-- Each command moves the clock a little, like a person clicking.
		function world.cmd(player, action, payload)
			world.clock += 0.25
			world.service:handleCommand(player, action, payload)
		end
		function world.session(player)
			return world.service.sessions[player.UserId]
		end
		function world.lastNotice(player)
			for i = #world.sent, 1, -1 do
				local msg = world.sent[i]
				if msg.to == player.UserId and msg.kind == "notice" then
					return msg.payload.text
				end
			end
			return nil
		end
		function world.lastOf(player, kind)
			for i = #world.sent, 1, -1 do
				local msg = world.sent[i]
				if msg.to == player.UserId and msg.kind == kind then
					return msg.payload
				end
			end
			return nil
		end
		function world.open(a, b)
			world.cmd(a, "request", { userId = b.UserId })
			world.cmd(b, "respond", { userId = a.UserId, accept = true })
			return world.session(a)
		end
		function world.readyAndConfirm(a, b)
			world.cmd(a, "ready", { ready = true })
			world.cmd(b, "ready", { ready = true })
			world.clock += config.CONFIRM_DELAY
			local version = world.session(a).version
			world.cmd(a, "confirm", { version = version })
			world.cmd(b, "confirm", { version = version })
		end
		return world
	end

	local function twoTraders()
		local world = makeWorld()
		local alice = world.addPlayer(1, "Alice", { a1 = "golden_dragon", a2 = "wooden_sword", a3 = "founders_badge" }, 500)
		local bob = world.addPlayer(2, "Bob", { b1 = "crystal_fox", b2 = "frog_pet" }, 100)
		return world, alice, bob
	end

	-- A full trade moves the offered items and coins both ways, records history and saves both.
	t.test("completes a trade in both directions", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		world.cmd(alice, "setCoins", { amount = 50 })
		world.cmd(bob, "setItem", { uid = "b1", include = true })
		world.cmd(bob, "setItem", { uid = "b2", include = true })
		world.readyAndConfirm(alice, bob)

		local da, db = world.data[1], world.data[2]
		expect.equal(da.items.a1, nil)
		expect.equal(db.items.a1, "golden_dragon")
		expect.equal(da.items.b1, "crystal_fox")
		expect.equal(da.items.b2, "frog_pet")
		expect.equal(da.coins, 450)
		expect.equal(db.coins, 150)
		expect.equal(Inventory.count(da) + Inventory.count(db), 5)
		expect.equal(da.history[1].partner, "Bob")
		expect.equal(#db.history[1].got, 1)
		expect.equal(#world.saves, 2)
		expect.equal(world.session(alice), nil)
		expect.equal(world.lastOf(bob, "tradeClosed").status, "completed")
	end)

	-- A client can't offer an item it doesn't own, such as the other player's uid.
	t.test("refuses to offer an item the player doesn't own", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "b1", include = true })
		world.cmd(alice, "setItem", { uid = "does-not-exist", include = true })
		expect.equal(#session:offerOf(1).order, 0)
		expect.equal(world.lastNotice(alice), "You don't own that item.")
	end)

	-- Account-bound items stay put even if a modified client asks to trade them.
	t.test("refuses to offer an untradable item", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a3", include = true })
		expect.equal(#session:offerOf(1).order, 0)
		expect.equal(world.lastNotice(alice), "That item can't be traded.")
	end)

	-- Negative, fractional, NaN, infinite, text and too-large amounts are all refused.
	t.test("refuses invalid coin amounts", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		for _, amount in { -5, 0.5, 0 / 0, math.huge, -math.huge, "100", 501, 2 ^ 60 } do
			world.cmd(alice, "setCoins", { amount = amount })
		end
		expect.equal(session:offerOf(1).coins, 0)
		world.cmd(alice, "setCoins", { amount = 500 })
		expect.equal(session:offerOf(1).coins, 500)
	end)

	-- Malformed messages are ignored without raising errors.
	t.test("ignores malformed commands", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		local junk = {
			{ nil, nil }, { 123, {} }, { "setItem", "text" }, { "setItem", { uid = {}, include = true } },
			{ "setItem", { uid = string.rep("x", 5000), include = true } }, { "confirm", { version = "1" } },
			{ "ready", { ready = "yes" } }, { "request", { userId = 1.5 } }, { "respond", { userId = {} } },
			{ "__index", {} }, { "commit", {} }, { "setCoins", { amount = {} } },
		}
		for _, args in junk do
			world.clock += 1
			world.service:handleCommand(alice, args[1], args[2])
		end
		expect.equal(#world.session(alice):offerOf(1).order, 0)
		expect.equal(world.data[1].coins, 500)
	end)

	-- Confirming is refused until both are ready and the countdown has passed.
	t.test("enforces the confirm countdown", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a2", include = true })
		world.cmd(alice, "confirm", { version = session.version })
		expect.equal(world.lastNotice(alice), "Both players need to be ready first.")
		world.cmd(alice, "ready", { ready = true })
		world.cmd(bob, "ready", { ready = true })
		world.cmd(alice, "confirm", { version = session.version })
		expect.equal(world.lastNotice(alice), "Wait for the countdown to finish.")
		expect.falsy(session.confirmed[1])
		world.clock += config.CONFIRM_DELAY
		world.cmd(alice, "confirm", { version = session.version })
		expect.truthy(session.confirmed[1])
	end)

	-- Changing the offer after both are ready clears ready, and a confirm for the old offer fails.
	t.test("blocks the last-second swap", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		world.cmd(alice, "ready", { ready = true })
		world.cmd(bob, "ready", { ready = true })
		world.clock += config.CONFIRM_DELAY
		local seenByBob = session.version
		world.cmd(bob, "confirm", { version = seenByBob })
		-- Alice swaps the dragon for a sword and tries to finish before Bob notices.
		world.cmd(alice, "setItem", { uid = "a1", include = false })
		world.cmd(alice, "setItem", { uid = "a2", include = true })
		expect.falsy(session.ready[2])
		expect.falsy(session.confirmed[2])
		world.cmd(alice, "ready", { ready = true })
		world.cmd(bob, "ready", { ready = true })
		world.clock += config.CONFIRM_DELAY
		world.cmd(alice, "confirm", { version = session.version })
		world.cmd(bob, "confirm", { version = seenByBob }) -- Bob's client still shows the old offer
		expect.equal(world.lastNotice(bob), "The offer changed. Check it again before confirming.")
		expect.equal(world.data[1].items.a2, "wooden_sword") -- nothing moved
		expect.equal(session.status, "open")
	end)

	-- If an offered item leaves the inventory some other way, the swap is cancelled whole.
	t.test("cancels the whole trade if an offered item disappeared", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		world.cmd(bob, "setItem", { uid = "b1", include = true })
		world.cmd(bob, "setCoins", { amount = 100 })
		world.data[1].items.a1 = nil -- e.g. sold through a system that ignored isLocked
		world.readyAndConfirm(alice, bob)
		expect.equal(world.data[2].items.b1, "crystal_fox")
		expect.equal(world.data[2].coins, 100)
		expect.equal(world.data[1].coins, 500)
		expect.equal(world.lastOf(alice, "tradeClosed").status, "cancelled")
		expect.equal(#world.saves, 0)
	end)

	-- Coins spent elsewhere after being offered also cancel the swap.
	t.test("cancels if a player no longer has the offered coins", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(alice, "setCoins", { amount = 400 })
		world.cmd(bob, "setItem", { uid = "b1", include = true })
		world.data[1].coins = 10
		world.readyAndConfirm(alice, bob)
		expect.equal(world.data[2].items.b1, "crystal_fox")
		expect.equal(world.data[1].coins, 10)
	end)

	-- Leaving mid-trade cancels it, nothing moves, and the other player is told.
	t.test("cancels when a player leaves", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		world.cmd(alice, "ready", { ready = true })
		world.service:playerRemoving(alice)
		expect.equal(world.session(bob), nil)
		expect.equal(world.lastOf(bob, "tradeClosed").reason, "Alice left the game.")
		expect.equal(world.data[1].items.a1, "golden_dragon")
	end)

	-- A second confirm after the swap can't run it again.
	t.test("swaps exactly once even if confirm is spammed", function()
		local world, alice, bob = twoTraders()
		local session = world.open(alice, bob)
		world.cmd(alice, "setCoins", { amount = 100 })
		world.cmd(bob, "setItem", { uid = "b2", include = true })
		world.readyAndConfirm(alice, bob)
		for _ = 1, 5 do
			world.cmd(alice, "confirm", { version = session.version })
			world.cmd(bob, "confirm", { version = session.version })
		end
		expect.equal(world.data[1].coins, 400)
		expect.equal(world.data[2].coins, 200)
		expect.equal(#world.saves, 2)
	end)

	-- Requests: not to yourself, not while either player is trading, and they expire.
	t.test("validates trade requests", function()
		local world, alice, bob = twoTraders()
		local carol = world.addPlayer(3, "Carol", {}, 0)
		world.cmd(alice, "request", { userId = 1 })
		expect.equal(world.lastNotice(alice), "You can't trade with that player.")
		world.cmd(alice, "request", { userId = 999 })
		expect.equal(world.lastNotice(alice), "That player isn't available.")
		world.open(alice, bob)
		world.cmd(carol, "request", { userId = 1 })
		expect.equal(world.lastNotice(carol), "Alice is already trading.")
		world.cmd(alice, "request", { userId = 3 })
		expect.equal(world.lastNotice(alice), "Finish your current trade first.")
	end)

	-- An unanswered request expires, and a late accept doesn't open a trade.
	t.test("expires unanswered requests", function()
		local world, alice, bob = twoTraders()
		world.cmd(alice, "request", { userId = 2 })
		world.clock += config.REQUEST_TIMEOUT + 1
		world.service:update()
		expect.equal(world.lastNotice(alice), "Your trade request wasn't answered.")
		world.cmd(bob, "respond", { userId = 1, accept = true })
		expect.equal(world.session(bob), nil)
	end)

	-- Two players asking each other opens the trade straight away.
	t.test("mutual requests open a trade", function()
		local world, alice, bob = twoTraders()
		world.cmd(alice, "request", { userId = 2 })
		world.cmd(bob, "request", { userId = 1 })
		expect.truthy(world.session(alice))
		expect.equal(world.session(alice), world.session(bob))
	end)

	-- Declining tells the requester and opens nothing.
	t.test("declining a request", function()
		local world, alice, bob = twoTraders()
		world.cmd(alice, "request", { userId = 2 })
		world.cmd(bob, "respond", { userId = 1, accept = false })
		expect.equal(world.session(alice), nil)
		expect.equal(world.lastNotice(alice), "Bob declined your trade request.")
	end)

	-- Each side is limited to MAX_ITEMS_PER_SIDE items.
	t.test("limits items per side", function()
		local world = makeWorld()
		local items = {}
		for i = 1, config.MAX_ITEMS_PER_SIDE + 2 do
			items["u" .. i] = "wooden_sword"
		end
		local alice = world.addPlayer(1, "Alice", items, 0)
		local bob = world.addPlayer(2, "Bob", {}, 0)
		local session = world.open(alice, bob)
		for i = 1, config.MAX_ITEMS_PER_SIDE + 2 do
			world.cmd(alice, "setItem", { uid = "u" .. i, include = true })
		end
		expect.equal(#session:offerOf(1).order, config.MAX_ITEMS_PER_SIDE)
	end)

	-- A trade that would overfill an inventory is cancelled before anything moves.
	t.test("refuses to overfill an inventory", function()
		local world = makeWorld()
		local full = {}
		for i = 1, config.MAX_INVENTORY do
			full["f" .. i] = "apple_pet"
		end
		local alice = world.addPlayer(1, "Alice", { a1 = "void_blade" }, 0)
		local bob = world.addPlayer(2, "Bob", full, 50)
		world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		world.cmd(bob, "setCoins", { amount = 50 })
		world.readyAndConfirm(alice, bob)
		expect.equal(world.data[1].items.a1, "void_blade")
		expect.equal(world.data[2].coins, 50)
		expect.equal(world.lastOf(alice, "tradeClosed").status, "cancelled")
	end)

	-- A flood of commands is cut off by the rate limiter.
	t.test("rate limits command spam", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		local session = world.session(alice)
		local before = session.version
		for i = 1, 100 do
			world.service:handleCommand(alice, "setItem", { uid = "a2", include = i % 2 == 1 })
		end
		expect.truthy(session.version - before < 20)
	end)

	-- An offered item reports as locked so other systems leave it alone.
	t.test("locks offered items", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(alice, "setItem", { uid = "a1", include = true })
		expect.truthy(world.service:isLocked(1, "a1"))
		expect.falsy(world.service:isLocked(1, "a2"))
		world.cmd(alice, "cancel", {})
		expect.falsy(world.service:isLocked(1, "a1"))
	end)

	-- Studio's local multi-player test gives players negative user ids; they must work too.
	t.test("works with negative Studio user ids", function()
		local world = makeWorld()
		local p1 = world.addPlayer(-1, "Player1", { x1 = "iron_shield" }, 0)
		local p2 = world.addPlayer(-2, "Player2", {}, 10)
		world.open(p1, p2)
		world.cmd(p1, "setItem", { uid = "x1", include = true })
		world.cmd(p2, "setCoins", { amount = 10 })
		world.readyAndConfirm(p1, p2)
		expect.equal(world.data[-2].items.x1, "iron_shield")
		expect.equal(world.data[-1].coins, 10)
	end)

	-- Leaving clears that player's request cooldowns and nobody else's, even with negative ids
	-- (a "-" is a pattern character, so string patterns would match the wrong keys).
	t.test("leaving clears only that player's cooldowns", function()
		local world = makeWorld()
		local a = world.addPlayer(-1, "A", {}, 0)
		local b = world.addPlayer(-11, "B", {}, 0)
		local c = world.addPlayer(5, "C", {}, 0)
		world.addPlayer(21, "D", {}, 0)
		world.cmd(a, "request", { userId = 5 })
		world.cmd(b, "request", { userId = 5 })
		world.cmd(c, "request", { userId = 21 }) -- "5>21" ends in 1, like "-1"
		world.service:playerRemoving(a)
		expect.equal(world.service.lastAsked["-1>5"], nil)
		expect.truthy(world.service.lastAsked["-11>5"])
		expect.truthy(world.service.lastAsked["5>21"])
	end)

	-- The partner's offer is shown with item ids, so the client can render it.
	t.test("snapshots show both offers", function()
		local world, alice, bob = twoTraders()
		world.open(alice, bob)
		world.cmd(bob, "setItem", { uid = "b1", include = true })
		local snap = world.lastOf(alice, "trade")
		expect.equal(snap.partner.name, "Bob")
		expect.equal(snap.theirs.items[1].id, "crystal_fox")
		expect.equal(#snap.mine.items, 0)
	end)
end
