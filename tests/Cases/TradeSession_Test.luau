-- Tests for ServerScriptService.TradingServer.TradeSession: the trade state machine on its own.
return function(t)
	local TradeSession = require(game:GetService("ServerScriptService").TradingServer.TradeSession)
	local expect = t.expect
	local config = { MAX_ITEMS_PER_SIDE = 2, CONFIRM_DELAY = 3, IDLE_TIMEOUT = 60 }

	local function newSession()
		return TradeSession.new("t1", 1, 2, 0, config)
	end

	-- Every change to an offer bumps the version; repeating the same change doesn't.
	t.test("changes bump the version once", function()
		local s = newSession()
		s:setItem(1, "u1", true, 1)
		s:setItem(1, "u1", true, 2)
		expect.equal(s.version, 2)
		s:setCoins(2, 10, 3)
		s:setCoins(2, 10, 4)
		expect.equal(s.version, 3)
	end)

	-- Nobody can get ready on a trade where neither side offers anything.
	t.test("an empty trade can't be readied", function()
		local s = newSession()
		local ok, err = s:setReady(1, true, 1)
		expect.falsy(ok)
		expect.equal(err, "Add something to the trade first.")
	end)

	-- A one-sided trade (a gift) is allowed.
	t.test("a gift can be readied", function()
		local s = newSession()
		s:setItem(1, "u1", true, 1)
		expect.truthy((s:setReady(2, true, 2)))
	end)

	-- The countdown starts when the second player gets ready.
	t.test("confirmIn counts down from both ready", function()
		local s = newSession()
		s:setItem(1, "u1", true, 0)
		s:setReady(1, true, 1)
		expect.equal(s:confirmIn(1), nil)
		s:setReady(2, true, 2)
		expect.equal(s:confirmIn(2), 3)
		expect.equal(s:confirmIn(4), 1)
		expect.equal(s:confirmIn(10), 0)
	end)

	-- Un-readying clears both confirmations and stops the countdown.
	t.test("unready resets confirmations", function()
		local s = newSession()
		s:setItem(1, "u1", true, 0)
		s:setReady(1, true, 0)
		s:setReady(2, true, 0)
		s:confirm(1, s.version, 5)
		s:setReady(2, false, 6)
		expect.falsy(s.confirmed[1])
		expect.equal(s:confirmIn(6), nil)
	end)

	-- Completion is reported only on the second confirmation.
	t.test("both confirmations complete the trade", function()
		local s = newSession()
		s:setItem(1, "u1", true, 0)
		s:setReady(1, true, 0)
		s:setReady(2, true, 0)
		local ok1, _, done1 = s:confirm(1, s.version, 3)
		local ok2, _, done2 = s:confirm(2, s.version, 3)
		expect.truthy(ok1 and ok2)
		expect.falsy(done1)
		expect.truthy(done2)
	end)

	-- The per-side item cap is enforced and removing frees a slot.
	t.test("item cap and removal", function()
		local s = newSession()
		s:setItem(1, "u1", true, 0)
		s:setItem(1, "u2", true, 0)
		local ok = s:setItem(1, "u3", true, 0)
		expect.falsy(ok)
		s:setItem(1, "u1", false, 0)
		expect.truthy((s:setItem(1, "u3", true, 0)))
		expect.deepEqual(s:offerOf(1).order, { "u2", "u3" })
	end)

	-- A finished session refuses further changes.
	t.test("a closed session refuses changes", function()
		local s = newSession()
		s.status = "cancelled"
		local ok, err = s:setItem(1, "u1", true, 0)
		expect.falsy(ok)
		expect.equal(err, "This trade has ended.")
	end)

	-- Idle detection uses the time of the last change.
	t.test("idle after IDLE_TIMEOUT without changes", function()
		local s = newSession()
		s:setItem(1, "u1", true, 30)
		expect.falsy(s:isIdle(80))
		expect.truthy(s:isIdle(90))
	end)
end
