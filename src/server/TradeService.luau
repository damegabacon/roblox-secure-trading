--[[
	Server-side trading. The client only ever asks; this module decides.

	Everything a client sends arrives through handleCommand(player, action, payload), where it is
	rate limited and type checked before any handler sees it. Exploiters can send any value of
	any type, so nothing from the client is trusted: not uids, not amounts, not user ids.

	Dependencies are passed in, so the whole service runs in unit tests with fake players,
	fake data and a fake clock:
		config, Items
		getData(player) -> Data?        the player's loaded (session-locked) data
		saveNow(player)                 save right away; called in its own thread
		send(player, kind, payload)     message to that player's client
		getPlayer(userId) -> player?
		now() -> number                 a monotonic clock in seconds
		time() -> number                wall-clock time for history records
		newId() -> string               unique ids
		log(event, fields)              audit log
		onInventoryChanged(player, data)  optional
]]

local Inventory = require(script.Parent.Inventory)
local TradeSession = require(script.Parent.TradeSession)
local RateLimiter = require(script.Parent.RateLimiter)

local MAX_UID_LENGTH = 64
local MAX_USER_ID = 2 ^ 53 -- Studio test players have negative ids (-1, -2, ...)

local TradeService = {}
TradeService.__index = TradeService

function TradeService.new(deps)
	local self = setmetatable({}, TradeService)
	self.deps = deps
	self.config = deps.config
	self.Items = deps.Items
	self.sessions = {} -- [userId] = TradeSession
	self.players = {} -- [sessionId] = { [userId] = player }
	self.requests = {} -- [fromUserId] = { to = userId, expires = number }
	self.lastAsked = {} -- ["from>to"] = time of the last request, for the cooldown
	self.limiter = RateLimiter.new(deps.config.RATE_BURST, deps.config.RATE_PER_SECOND)
	return self
end

-- Validation helpers ---------------------------------------------------------------------------

local function isWholeNumber(value: any, min: number, max: number): boolean
	return type(value) == "number"
		and value == value -- NaN is the only value not equal to itself
		and value >= min
		and value <= max
		and math.floor(value) == value
end

local function isUid(value: any): boolean
	return type(value) == "string" and #value > 0 and #value <= MAX_UID_LENGTH
end

-- Messaging ------------------------------------------------------------------------------------

function TradeService:notify(player, text: string)
	self.deps.send(player, "notice", { text = text })
end

function TradeService:sendInventory(player)
	local data = self.deps.getData(player)
	if not data then
		return
	end
	local history = {}
	for i = 1, math.min(10, #data.history) do
		history[i] = data.history[i]
	end
	self.deps.send(player, "inventory", {
		coins = data.coins,
		items = Inventory.list(data, self.Items),
		history = history,
	})
	if self.deps.onInventoryChanged then
		self.deps.onInventoryChanged(player, data)
	end
end

function TradeService:snapshotFor(session, userId: number)
	local now = self.deps.now()
	local players = self.players[session.id]
	local function side(id: number)
		local offer = session:offerOf(id)
		local data = self.deps.getData(players[id])
		local items = {}
		for _, uid in offer.order do
			table.insert(items, { uid = uid, id = data and Inventory.itemId(data, uid) or "?" })
		end
		return { items = items, coins = offer.coins, ready = session.ready[id], confirmed = session.confirmed[id] }
	end
	local partnerId = session:other(userId)
	local partner = players[partnerId]
	return {
		id = session.id,
		version = session.version,
		partner = { userId = partnerId, name = partner.DisplayName or partner.Name },
		mine = side(userId),
		theirs = side(partnerId),
		confirmIn = session:confirmIn(now),
		confirmDelay = self.config.CONFIRM_DELAY,
	}
end

function TradeService:broadcast(session)
	for userId, player in self.players[session.id] do
		self.deps.send(player, "trade", self:snapshotFor(session, userId))
	end
end

-- Session lifecycle ----------------------------------------------------------------------------

function TradeService:isTrading(userId: number): boolean
	return self.sessions[userId] ~= nil
end

-- Other systems (selling, deleting, equipping a consumable...) should refuse to touch an item
-- while it is offered in a trade. The final swap re-checks ownership either way.
function TradeService:isLocked(userId: number, uid: string): boolean
	local session = self.sessions[userId]
	return session ~= nil and session:offerOf(userId).items[uid] == true
end

function TradeService:clearRequestsInvolving(userId: number)
	for from, request in self.requests do
		if from == userId or request.to == userId then
			self.requests[from] = nil
		end
	end
end

function TradeService:open(playerA, playerB)
	local session = TradeSession.new(self.deps.newId(), playerA.UserId, playerB.UserId, self.deps.now(), self.config)
	self.sessions[playerA.UserId] = session
	self.sessions[playerB.UserId] = session
	self.players[session.id] = { [playerA.UserId] = playerA, [playerB.UserId] = playerB }
	self:clearRequestsInvolving(playerA.UserId)
	self:clearRequestsInvolving(playerB.UserId)
	self.deps.log("trade_opened", { trade = session.id, a = playerA.UserId, b = playerB.UserId })
	self:broadcast(session)
	return session
end

function TradeService:close(session, status: string, reason: string?)
	session.status = status
	local players = self.players[session.id] or {}
	for userId in players do
		if self.sessions[userId] == session then
			self.sessions[userId] = nil
		end
	end
	self.players[session.id] = nil
	for _, player in players do
		self.deps.send(player, "tradeClosed", { id = session.id, status = status, reason = reason })
	end
end

function TradeService:cancel(session, reason: string)
	if session.status ~= "open" then
		return
	end
	self.deps.log("trade_cancelled", { trade = session.id, reason = reason })
	self:close(session, "cancelled", reason)
end

-- Checks an offer against the giver's data right now. Returns a problem or nil.
function TradeService:offerProblem(data, offer): string?
	for _, uid in offer.order do
		local itemId = Inventory.itemId(data, uid)
		if not itemId then
			return "an offered item is no longer in its owner's inventory"
		end
		if not self.Items.isTradable(itemId) then
			return "an offered item can't be traded"
		end
	end
	if not isWholeNumber(offer.coins, 0, self.config.MAX_COINS) or offer.coins > data.coins then
		return "a player doesn't have the coins they offered"
	end
	return nil
end

-- The swap. Everything is checked first; then both inventories change with no yield in
-- between, so no other command, save or player leaving can run in the middle of it.
function TradeService:commit(session)
	local a, b = session.users[1], session.users[2]
	local players = self.players[session.id]
	local playerA, playerB = players[a], players[b]
	local dataA, dataB = self.deps.getData(playerA), self.deps.getData(playerB)
	if not (dataA and dataB) then
		return self:cancel(session, "Trade failed: a player's data isn't available.")
	end
	local offerA, offerB = session:offerOf(a), session:offerOf(b)

	local problem = self:offerProblem(dataA, offerA) or self:offerProblem(dataB, offerB)
	if not problem then
		for _, uid in offerA.order do
			if Inventory.owns(dataB, uid) then
				problem = "an item exists in both inventories"
			end
		end
		for _, uid in offerB.order do
			if Inventory.owns(dataA, uid) then
				problem = "an item exists in both inventories"
			end
		end
	end
	if not problem then
		local max = self.config.MAX_INVENTORY
		if Inventory.count(dataA) - #offerA.order + #offerB.order > max
			or Inventory.count(dataB) - #offerB.order + #offerA.order > max then
			problem = ("an inventory would go over %d items"):format(max)
		end
	end
	if problem then
		self.deps.log("trade_rejected", { trade = session.id, problem = problem })
		return self:cancel(session, "Trade cancelled: " .. problem .. ".")
	end

	-- Point of no return. No yields from here until both inventories are updated.
	local gaveA, gaveB = {}, {}
	for _, uid in offerA.order do
		local itemId = Inventory.remove(dataA, uid) :: string
		Inventory.add(dataB, uid, itemId)
		table.insert(gaveA, itemId)
	end
	for _, uid in offerB.order do
		local itemId = Inventory.remove(dataB, uid) :: string
		Inventory.add(dataA, uid, itemId)
		table.insert(gaveB, itemId)
	end
	dataA.coins += offerB.coins - offerA.coins
	dataB.coins += offerA.coins - offerB.coins

	local at = self.deps.time()
	local limit = self.config.HISTORY_LENGTH
	Inventory.pushHistory(dataA, {
		trade = session.id, at = at, partner = playerB.Name, partnerId = b,
		gave = gaveA, got = gaveB, coinsGave = offerA.coins, coinsGot = offerB.coins,
	}, limit)
	Inventory.pushHistory(dataB, {
		trade = session.id, at = at, partner = playerA.Name, partnerId = a,
		gave = gaveB, got = gaveA, coinsGave = offerB.coins, coinsGot = offerA.coins,
	}, limit)
	-- Swap done.

	self.deps.log("trade_completed", {
		trade = session.id, a = a, b = b,
		aGave = offerA.order, bGave = offerB.order, aCoins = offerA.coins, bCoins = offerB.coins,
	})
	self:close(session, "completed")
	self:sendInventory(playerA)
	self:sendInventory(playerB)
	-- Save both straight away, so a server crash can only lose the trade, not half of it
	-- (see the README for the remaining edge case and how a ledger would close it).
	task.spawn(self.deps.saveNow, playerA)
	task.spawn(self.deps.saveNow, playerB)
end

-- Commands from clients --------------------------------------------------------------------------

local Commands = {}

function Commands.sync(self, player)
	self:sendInventory(player)
	local session = self.sessions[player.UserId]
	if session then
		self.deps.send(player, "trade", self:snapshotFor(session, player.UserId))
	end
end

function Commands.request(self, player, payload)
	local targetId = payload.userId
	if not isWholeNumber(targetId, -MAX_USER_ID, MAX_USER_ID) or targetId == player.UserId then
		return self:notify(player, "You can't trade with that player.")
	end
	local target = self.deps.getPlayer(targetId)
	if not target or not self.deps.getData(target) then
		return self:notify(player, "That player isn't available.")
	end
	if self:isTrading(player.UserId) then
		return self:notify(player, "Finish your current trade first.")
	end
	if self:isTrading(targetId) then
		return self:notify(player, target.DisplayName .. " is already trading.")
	end
	local now = self.deps.now()
	-- They already asked us: treat our request as accepting theirs.
	local theirs = self.requests[targetId]
	if theirs and theirs.to == player.UserId and theirs.expires > now then
		self:open(target, player)
		return
	end
	local key = player.UserId .. ">" .. targetId
	if self.lastAsked[key] and now - self.lastAsked[key] < self.config.REQUEST_COOLDOWN then
		return self:notify(player, "Wait a moment before asking again.")
	end
	self.lastAsked[key] = now
	self.requests[player.UserId] = { to = targetId, expires = now + self.config.REQUEST_TIMEOUT }
	self.deps.send(target, "request", {
		from = player.UserId, name = player.DisplayName, expiresIn = self.config.REQUEST_TIMEOUT,
	})
	self:notify(player, "Trade request sent to " .. target.DisplayName .. ".")
end

function Commands.respond(self, player, payload)
	local fromId = payload.userId
	if not isWholeNumber(fromId, -MAX_USER_ID, MAX_USER_ID) then
		return
	end
	local request = self.requests[fromId]
	if not request or request.to ~= player.UserId or request.expires <= self.deps.now() then
		return self:notify(player, "That trade request has expired.")
	end
	self.requests[fromId] = nil
	local requester = self.deps.getPlayer(fromId)
	if not requester then
		return self:notify(player, "That player has left.")
	end
	if payload.accept ~= true then
		return self:notify(requester, player.DisplayName .. " declined your trade request.")
	end
	if self:isTrading(fromId) or self:isTrading(player.UserId) then
		return self:notify(player, "One of you is already in a trade.")
	end
	self:open(requester, player)
end

function Commands.setItem(self, player, payload, session)
	local uid, include = payload.uid, payload.include
	if not isUid(uid) or type(include) ~= "boolean" then
		return
	end
	if include then
		local data = self.deps.getData(player)
		local itemId = Inventory.itemId(data, uid)
		if not itemId then
			return self:notify(player, "You don't own that item.")
		end
		if not self.Items.isTradable(itemId) then
			return self:notify(player, "That item can't be traded.")
		end
	end
	local ok, err = session:setItem(player.UserId, uid, include, self.deps.now())
	if not ok then
		return self:notify(player, err)
	end
	self:broadcast(session)
end

function Commands.setCoins(self, player, payload, session)
	local amount = payload.amount
	if not isWholeNumber(amount, 0, self.config.MAX_COINS) then
		return self:notify(player, "Enter a whole number of coins.")
	end
	if amount > self.deps.getData(player).coins then
		return self:notify(player, "You don't have that many coins.")
	end
	local ok, err = session:setCoins(player.UserId, amount, self.deps.now())
	if not ok then
		return self:notify(player, err)
	end
	self:broadcast(session)
end

function Commands.ready(self, player, payload, session)
	if type(payload.ready) ~= "boolean" then
		return
	end
	local ok, err = session:setReady(player.UserId, payload.ready, self.deps.now())
	if not ok then
		return self:notify(player, err)
	end
	self:broadcast(session)
end

function Commands.confirm(self, player, payload, session)
	if not isWholeNumber(payload.version, 1, math.huge) then
		return
	end
	local ok, err, complete = session:confirm(player.UserId, payload.version, self.deps.now())
	if not ok then
		self:notify(player, err)
		return self:broadcast(session) -- resend the current state so the client catches up
	end
	if complete then
		self:commit(session)
	else
		self:broadcast(session)
	end
end

function Commands.cancel(self, player, _payload, session)
	self:cancel(session, player.DisplayName .. " cancelled the trade.")
end

-- Commands that need an open trade get it as a fourth argument.
local NEEDS_SESSION = { setItem = true, setCoins = true, ready = true, confirm = true, cancel = true }

function TradeService:handleCommand(player, action: any, payload: any)
	local handler = type(action) == "string" and Commands[action]
	if not handler then
		return
	end
	if not self.limiter:allow(player.UserId, self.deps.now()) then
		return -- a real client never sends this fast; drop it
	end
	if not self.deps.getData(player) then
		return self:notify(player, "Your data is still loading.")
	end
	if type(payload) ~= "table" then
		payload = {}
	end
	local session = self.sessions[player.UserId]
	if NEEDS_SESSION[action] then
		if not session then
			return self:notify(player, "You're not in a trade.")
		end
		return handler(self, player, payload, session)
	end
	return handler(self, player, payload)
end

-- Called by the game -----------------------------------------------------------------------------

function TradeService:playerReady(player)
	self:sendInventory(player)
end

function TradeService:playerRemoving(player)
	local session = self.sessions[player.UserId]
	if session then
		self:cancel(session, player.DisplayName .. " left the game.")
	end
	self:clearRequestsInvolving(player.UserId)
	self.limiter:forget(player.UserId)
	local asker, asked = player.UserId .. ">", ">" .. player.UserId
	for key in self.lastAsked do
		-- plain comparisons: a "-" in a negative id would be a pattern character for find()
		if key:sub(1, #asker) == asker or key:sub(-#asked) == asked then
			self.lastAsked[key] = nil
		end
	end
end

-- Expires old requests and idle trades. Call about once a second.
function TradeService:update()
	local now = self.deps.now()
	for from, request in self.requests do
		if request.expires <= now then
			self.requests[from] = nil
			local requester = self.deps.getPlayer(from)
			if requester then
				self:notify(requester, "Your trade request wasn't answered.")
			end
		end
	end
	local seen = {}
	for _, session in self.sessions do
		if not seen[session] then
			seen[session] = true
			if session:isIdle(now) then
				self:cancel(session, "The trade was cancelled after a long time without changes.")
			end
		end
	end
end

return TradeService
