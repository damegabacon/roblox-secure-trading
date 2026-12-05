--[[
	One trade between two players, as a state machine. Pure Luau: the clock is passed in.

	Rules that stop the usual scams:
	- Any change to either offer bumps `version` and clears both players' Ready and Confirm.
	- Confirm is only accepted once both are Ready, after CONFIRM_DELAY seconds, and only for
	  the exact `version` the player was looking at. Swapping an item at the last second
	  therefore can't slip through: the other player's confirm would name an old version.
	- The trade completes when both have confirmed. The caller (TradeService) then checks
	  ownership again and swaps the items.
]]

export type Offer = { items: { [string]: boolean }, order: { string }, coins: number }

local TradeSession = {}
TradeSession.__index = TradeSession

function TradeSession.new(id: string, userA: number, userB: number, now: number, config)
	assert(userA ~= userB, "a player can't trade with themselves")
	local self = setmetatable({}, TradeSession)
	self.id = id
	self.users = { userA, userB }
	self.offers = {
		[userA] = { items = {}, order = {}, coins = 0 },
		[userB] = { items = {}, order = {}, coins = 0 },
	}
	self.ready = { [userA] = false, [userB] = false }
	self.confirmed = { [userA] = false, [userB] = false }
	self.version = 1
	self.readyAt = nil :: number?
	self.lastChange = now
	self.status = "open" -- "open" | "completed" | "cancelled"
	self.config = config
	return self
end

function TradeSession:other(userId: number): number
	return if self.users[1] == userId then self.users[2] else self.users[1]
end

function TradeSession:offerOf(userId: number): Offer
	return self.offers[userId]
end

local function offersChanged(self, now: number)
	self.version += 1
	self.lastChange = now
	for userId in self.ready do
		self.ready[userId] = false
		self.confirmed[userId] = false
	end
	self.readyAt = nil
end

local function isEmpty(offer: Offer): boolean
	return #offer.order == 0 and offer.coins == 0
end

function TradeSession:setItem(userId: number, uid: string, include: boolean, now: number): (boolean, string?)
	if self.status ~= "open" then
		return false, "This trade has ended."
	end
	local offer = self.offers[userId]
	if include then
		if offer.items[uid] then
			return true -- already offered: nothing changes
		end
		if #offer.order >= self.config.MAX_ITEMS_PER_SIDE then
			return false, ("You can offer up to %d items."):format(self.config.MAX_ITEMS_PER_SIDE)
		end
		offer.items[uid] = true
		table.insert(offer.order, uid)
	else
		if not offer.items[uid] then
			return true
		end
		offer.items[uid] = nil
		table.remove(offer.order, table.find(offer.order, uid))
	end
	offersChanged(self, now)
	return true
end

-- `amount` must already be validated (a whole number in range, not more than the player has).
function TradeSession:setCoins(userId: number, amount: number, now: number): (boolean, string?)
	if self.status ~= "open" then
		return false, "This trade has ended."
	end
	local offer = self.offers[userId]
	if offer.coins == amount then
		return true
	end
	offer.coins = amount
	offersChanged(self, now)
	return true
end

function TradeSession:setReady(userId: number, ready: boolean, now: number): (boolean, string?)
	if self.status ~= "open" then
		return false, "This trade has ended."
	end
	if self.ready[userId] == ready then
		return true
	end
	if ready and isEmpty(self.offers[self.users[1]]) and isEmpty(self.offers[self.users[2]]) then
		return false, "Add something to the trade first."
	end
	self.ready[userId] = ready
	self.lastChange = now
	if ready and self.ready[self:other(userId)] then
		self.readyAt = now
	else
		self.readyAt = nil
		for id in self.confirmed do
			self.confirmed[id] = false
		end
	end
	return true
end

-- Seconds until confirming is allowed, or nil if the players aren't both ready.
function TradeSession:confirmIn(now: number): number?
	if not self.readyAt then
		return nil
	end
	return math.max(0, self.readyAt + self.config.CONFIRM_DELAY - now)
end

-- Returns ok, error message, and whether both players have now confirmed.
function TradeSession:confirm(userId: number, version: number, now: number): (boolean, string?, boolean)
	if self.status ~= "open" then
		return false, "This trade has ended.", false
	end
	if not self.readyAt then
		return false, "Both players need to be ready first.", false
	end
	if version ~= self.version then
		return false, "The offer changed. Check it again before confirming.", false
	end
	if (self:confirmIn(now) :: number) > 0 then
		return false, "Wait for the countdown to finish.", false
	end
	self.confirmed[userId] = true
	return true, nil, self.confirmed[self:other(userId)] == true
end

function TradeSession:isIdle(now: number): boolean
	return now - self.lastChange >= self.config.IDLE_TIMEOUT
end

return TradeSession
