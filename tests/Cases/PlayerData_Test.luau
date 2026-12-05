-- Tests for ServerScriptService.TradingServer.PlayerData: session locking and safe saving.
-- Two PlayerData objects with different job ids sharing one store stand in for two servers.
return function(t)
	local PlayerData = require(game:GetService("ServerScriptService").TradingServer.PlayerData)
	local expect = t.expect

	local function template()
		return { version = 1, coins = 0, items = {}, history = {} }
	end

	local function makeServers()
		local env = { clock = 1000, store = PlayerData.LocalStore() }
		local function server(jobId)
			return PlayerData.new({
				store = env.store,
				jobId = jobId,
				template = template,
				time = function() return env.clock end,
				wait = function() end,
				lockTimeout = 180,
				loadAttempts = 2,
			})
		end
		env.a, env.b = server("server-A"), server("server-B")
		return env
	end

	-- A new player gets the template, and the record is locked to the loading server.
	t.test("load creates data and claims the lock", function()
		local env = makeServers()
		local data = env.a:load(7)
		expect.equal(data.coins, 0)
		expect.equal(env.store.records.player_7.lock.jobId, "server-A")
	end)

	-- While one server holds the data, another can't load it.
	t.test("a second server can't load locked data", function()
		local env = makeServers()
		env.a:load(7)
		local data, err = env.b:load(7)
		expect.equal(data, nil)
		expect.equal(err, "locked")
	end)

	-- Releasing saves the latest data and lets the next server load it.
	t.test("release hands the data to the next server", function()
		local env = makeServers()
		local data = env.a:load(7)
		data.coins = 250
		expect.truthy(env.a:save(7, true))
		expect.equal(env.a:get(7), nil)
		expect.equal(env.store.records.player_7.lock, nil)
		local loaded = env.b:load(7)
		expect.equal(loaded.coins, 250)
	end)

	-- A lock left by a crashed server is taken over once it is older than lockTimeout.
	t.test("a stale lock is taken over", function()
		local env = makeServers()
		env.a:load(7)
		env.clock += 181
		local data = env.b:load(7)
		expect.truthy(data)
		expect.equal(env.store.records.player_7.lock.jobId, "server-B")
	end)

	-- A server whose lock was taken over can never write its stale copy back.
	t.test("a server that lost the lock can't overwrite", function()
		local env = makeServers()
		local stale = env.a:load(7)
		env.clock += 181
		local fresh = env.b:load(7)
		fresh.coins = 999
		env.b:save(7, false)
		stale.coins = 1 -- old server still thinks it owns the player
		local ok, err = env.a:save(7, false)
		expect.falsy(ok)
		expect.equal(err, "lost")
		expect.equal(env.store.records.player_7.data.coins, 999)
		expect.equal(env.a:get(7), nil)
	end)

	-- An ordinary save that runs after the final save must not lock the data again.
	t.test("a late ordinary save doesn't relock released data", function()
		local env = makeServers()
		env.a:load(7)
		local realUpdate = env.store.UpdateAsync
		local raced = false
		env.store.UpdateAsync = function(store, key, transform)
			if not raced then
				raced = true
				env.a:save(7, true) -- the player leaves while this save is in flight
			end
			return realUpdate(store, key, transform)
		end
		expect.truthy(env.a:save(7, false))
		expect.equal(env.store.records.player_7.lock, nil)
		expect.truthy(env.b:load(7))
	end)

	-- Fields added to the template later are filled in for existing players.
	t.test("fills in new template fields", function()
		local env = makeServers()
		env.store.records.player_7 = { data = { version = 1, coins = 5, items = {} } }
		local data = env.a:load(7)
		expect.equal(data.coins, 5)
		expect.equal(type(data.history), "table")
	end)

	-- A store that keeps failing makes load return nil and the error.
	t.test("load reports store errors", function()
		local env = makeServers()
		env.store.UpdateAsync = function()
			error("DataStore request was rejected")
		end
		local data, err = env.a:load(7)
		expect.equal(data, nil)
		expect.truthy(string.find(err, "rejected", 1, true))
	end)

	-- Saving twice in a row after release is a no-op, not an error.
	t.test("saving unloaded data is refused", function()
		local env = makeServers()
		env.a:load(7)
		env.a:save(7, true)
		local ok, err = env.a:save(7, false)
		expect.falsy(ok)
		expect.equal(err, "not loaded")
	end)
end
