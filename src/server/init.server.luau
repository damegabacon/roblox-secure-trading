--[[
	TradingServer: wires the trading modules into the game.

	Remotes (created here, in ReplicatedStorage.TradingRemotes):
		TradeCommand  client -> server   (action: string, payload: table)
		TradeState    server -> client   (kind: string, payload: table)
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("TradingShared")
local Items = require(Shared.Items)
local config = require(Shared.TradeConfig)
local Inventory = require(script.Inventory)
local PlayerData = require(script.PlayerData)
local TradeService = require(script.TradeService)

local AUTOSAVE_INTERVAL = 45
local DATASTORE_NAME = "TradingDemo_v1"

-- Remotes ------------------------------------------------------------------------------------
local remotes = Instance.new("Folder")
remotes.Name = config.REMOTES_FOLDER
local commandRemote = Instance.new("RemoteEvent")
commandRemote.Name = "TradeCommand"
commandRemote.Parent = remotes
local stateRemote = Instance.new("RemoteEvent")
stateRemote.Name = "TradeState"
stateRemote.Parent = remotes
remotes.Parent = ReplicatedStorage

-- Storage ------------------------------------------------------------------------------------
-- A published game uses its DataStore. An unpublished Studio place (or one without
-- "Enable Studio Access to API Services") can't, so it falls back to memory and says so.
local function openStore()
	local ok, result = pcall(function()
		local store = DataStoreService:GetDataStore(DATASTORE_NAME)
		store:GetAsync("availability_probe")
		return store
	end)
	if ok then
		return result, true
	end
	warn(("[Trading] DataStores aren't available here (%s). Using memory instead: data won't be saved."):format(tostring(result)))
	return PlayerData.LocalStore(), false
end

local store, persistent = openStore()

local function template()
	local data = Inventory.template()
	data.starterGranted = false
	return data
end

local playerData = PlayerData.new({
	store = store,
	jobId = if game.JobId ~= "" then game.JobId else "studio-" .. HttpService:GenerateGUID(false),
	template = template,
})

local function newUid(): string
	return HttpService:GenerateGUID(false)
end

local rng = Random.new()
local function grantStarterItems(data)
	if data.starterGranted then
		return
	end
	data.coins += config.STARTER_COINS
	for _ = 1, config.STARTER_ITEMS do
		Inventory.add(data, newUid(), Items.rollStarter(rng))
	end
	Inventory.add(data, newUid(), "founders_badge")
	data.starterGranted = true
end

-- Studio test bot ------------------------------------------------------------------------------
-- Testing alone in Studio leaves nobody to trade with, so a bot stands in. It acts only through
-- service:handleCommand, the same checked path every real client's message takes.
local bot, botData = nil, nil
if RunService:IsStudio() then
	bot = { UserId = config.STUDIO_BOT_ID, Name = "TestBot", DisplayName = config.STUDIO_BOT_NAME }
	botData = template()
	grantStarterItems(botData)
end
local botReact -- defined once the service exists

-- leaderstats ----------------------------------------------------------------------------------
local function updateLeaderstats(player: Player, data)
	local stats = player:FindFirstChild("leaderstats")
	if not stats then
		stats = Instance.new("Folder")
		stats.Name = "leaderstats"
		local coins = Instance.new("IntValue")
		coins.Name = "Coins"
		coins.Parent = stats
		local items = Instance.new("IntValue")
		items.Name = "Items"
		items.Parent = stats
		stats.Parent = player
	end
	stats.Coins.Value = data.coins
	stats.Items.Value = Inventory.count(data)
end

-- Trading ------------------------------------------------------------------------------------
local service = TradeService.new({
	config = config,
	Items = Items,
	getData = function(player)
		if player == bot then
			return botData
		end
		return playerData:get(player.UserId)
	end,
	saveNow = function(player)
		if player == bot then
			return
		end
		local ok, err = playerData:save(player.UserId, false)
		if not ok and err ~= "not loaded" then
			warn("[Trading] save after trade failed for", player.UserId, err)
		end
	end,
	send = function(player, kind, payload)
		if player == bot then
			task.defer(botReact, kind, payload)
		elseif player.Parent == Players then
			stateRemote:FireClient(player, kind, payload)
		end
	end,
	getPlayer = function(userId)
		if bot and userId == bot.UserId then
			return bot
		end
		return Players:GetPlayerByUserId(userId)
	end,
	now = os.clock,
	time = os.time,
	newId = newUid,
	log = function(event, fields)
		-- A live game would also send these to an analytics/logging service.
		print("[Trading]", event, HttpService:JSONEncode(fields))
	end,
	onInventoryChanged = function(player, data)
		if player ~= bot then
			updateLeaderstats(player, data)
		end
	end,
})

-- The bot accepts requests, offers its best tradable item, gets ready after you do, and
-- confirms once the countdown allows it. With STUDIO_BOT_SWITCHES on, it first tries the
-- classic scam once per trade: when both sides are ready, it swaps its best item for its
-- worst one. The server resets both players' Ready and your client warns you.
local botTrades = {} -- [tradeId] = { best, worst, switched }
function botReact(kind, payload)
	local function act(delay, action, args)
		task.delay(delay, function()
			pcall(service.handleCommand, service, bot, action, args)
		end)
	end
	if kind == "request" then
		act(1, "respond", { userId = payload.from, accept = true })
	elseif kind == "trade" then
		local plan = botTrades[payload.id]
		if not plan then
			local tradable = {}
			for _, item in Inventory.list(botData, Items) do -- best first
				if Items.isTradable(item.id) then
					table.insert(tradable, item)
				end
			end
			plan = {
				best = tradable[1],
				worst = tradable[#tradable],
				switched = not (config.STUDIO_BOT_SWITCHES and #tradable > 1),
			}
			botTrades[payload.id] = plan
			if plan.best then
				act(1, "setItem", { uid = plan.best.uid, include = true })
			end
		end
		if payload.theirs.ready and not payload.mine.ready then
			act(0.8, "ready", { ready = true })
		elseif payload.mine.ready and payload.theirs.ready and not payload.mine.confirmed and payload.confirmIn then
			if not plan.switched then
				plan.switched = true
				local at = math.max(payload.confirmIn - 1.5, 0.5) -- just before you can confirm
				act(at, "setItem", { uid = plan.worst.uid, include = true })
				act(at + 0.15, "setItem", { uid = plan.best.uid, include = false })
			else
				act(payload.confirmIn + 0.3, "confirm", { version = payload.version })
			end
		end
	end
end

commandRemote.OnServerEvent:Connect(function(player, action, payload)
	-- Studio-only helper for demos: more items to trade with.
	if action == "debugGive" and RunService:IsStudio() then
		local data = playerData:get(player.UserId)
		if data and Inventory.count(data) + 3 <= config.MAX_INVENTORY then
			for _ = 1, 3 do
				Inventory.add(data, newUid(), Items.rollStarter(rng))
			end
			service:sendInventory(player)
		end
		return
	end
	local ok, err = pcall(service.handleCommand, service, player, action, payload)
	if not ok then
		warn("[Trading] command error:", tostring(action), err)
	end
end)

-- Players ------------------------------------------------------------------------------------
local function onPlayerAdded(player: Player)
	local data, err = playerData:load(player.UserId)
	if not data then
		if player.Parent == Players then
			player:Kick(if err == "locked"
				then "Your data is still open on another server. Please rejoin in a minute."
				else "Your data couldn't be loaded. Please rejoin.")
		end
		return
	end
	if player.Parent ~= Players then -- left while loading
		playerData:save(player.UserId, true)
		return
	end
	grantStarterItems(data)
	updateLeaderstats(player, data)
	service:playerReady(player)
	if not persistent then
		service:notify(player, "Studio test: data is kept in memory only and won't be saved.")
	end
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	task.spawn(onPlayerAdded, player)
end

Players.PlayerRemoving:Connect(function(player)
	service:playerRemoving(player) -- cancels an open trade first, so nothing is half-offered
	if playerData:get(player.UserId) then
		local ok, err = playerData:save(player.UserId, true)
		if not ok then
			warn("[Trading] final save failed for", player.UserId, err)
		end
	end
end)

game:BindToClose(function()
	local pending = 0
	for _, player in Players:GetPlayers() do
		service:playerRemoving(player)
	end
	for _, userId in playerData:loadedUserIds() do
		pending += 1
		task.spawn(function()
			playerData:save(userId, true)
			pending -= 1
		end)
	end
	local deadline = os.clock() + 25
	while pending > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end)

-- Loops ------------------------------------------------------------------------------------
task.spawn(function()
	while true do
		task.wait(1)
		local ok, err = pcall(service.update, service)
		if not ok then
			warn("[Trading] update error:", err)
		end
	end
end)

task.spawn(function()
	while true do
		task.wait(AUTOSAVE_INTERVAL)
		for _, userId in playerData:loadedUserIds() do
			if Players:GetPlayerByUserId(userId) then
				task.spawn(function()
					local ok, err = playerData:save(userId, false)
					if not ok and err == "lost" then
						local player = Players:GetPlayerByUserId(userId)
						if player then
							player:Kick("Your data was opened on another server. Please rejoin.")
						end
					end
				end)
			end
		end
	end
end)
