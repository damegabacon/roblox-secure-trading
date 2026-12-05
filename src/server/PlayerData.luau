--[[
	Session-locked player data.

	The record saved for each player is { data = Data, lock = { jobId, time }? }.
	- load() claims the lock. If another live server holds it, load waits and retries, then
	  gives up so the player can be asked to rejoin. Two servers never edit the same player's
	  data at once, which closes the classic "trade, then rejoin before the save" dupe.
	- A lock older than lockTimeout belongs to a server that crashed and is taken over.
	- save() only writes while this server still holds the lock. If another server took it over,
	  this server's copy is stale and is never written back.
	- All writes go through UpdateAsync, so each one is a read-check-write in one step.

	`store` is anything with UpdateAsync(key, transform): a DataStore in a live game, or
	PlayerData.LocalStore() in tests and in Studio places without DataStore access.
]]

local PlayerData = {}
PlayerData.__index = PlayerData

local function deepCopy(value)
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deepCopy(v)
	end
	return copy
end

function PlayerData.new(opts)
	local self = setmetatable({}, PlayerData)
	self.store = opts.store
	self.jobId = assert(opts.jobId, "jobId required")
	self.time = opts.time or os.time
	self.wait = opts.wait or task.wait
	self.template = opts.template
	self.lockTimeout = opts.lockTimeout or 180
	self.loadAttempts = opts.loadAttempts or 8
	self.retryDelay = opts.retryDelay or 5
	self.keyPrefix = opts.keyPrefix or "player_"
	self.loaded = {} -- [userId] = Data
	self.releasing = {} -- [userId] = true while the final save is running
	return self
end

function PlayerData:key(userId: number): string
	return self.keyPrefix .. userId
end

function PlayerData:get(userId: number)
	return self.loaded[userId]
end

-- Returns the data, or nil and "locked" / an error message.
function PlayerData:load(userId: number)
	local lastError = "unknown error"
	for attempt = 1, self.loadAttempts do
		local outcome, claimed
		local ok, err = pcall(function()
			self.store:UpdateAsync(self:key(userId), function(record)
				local now = self.time()
				local lock = record and record.lock
				if lock and lock.jobId ~= self.jobId and now - lock.time < self.lockTimeout then
					outcome = "locked"
					return nil -- returning nil cancels the write
				end
				outcome = "claimed"
				claimed = {
					data = if record and record.data then record.data else self.template(),
					lock = { jobId = self.jobId, time = now },
				}
				return claimed
			end)
		end)
		if ok and outcome == "claimed" then
			local data = deepCopy(claimed.data)
			for key, value in self.template() do -- fields added in later versions of the game
				if data[key] == nil then
					data[key] = value
				end
			end
			self.loaded[userId] = data
			return data
		end
		lastError = if ok then "locked" else tostring(err)
		if attempt < self.loadAttempts then
			self.wait(self.retryDelay)
		end
	end
	return nil, lastError
end

-- Writes the loaded data. With release = true the lock is cleared and the data unloaded.
-- Returns true, or false and "lost" (another server owns the lock now) / an error message.
function PlayerData:save(userId: number, release: boolean?)
	local data = self.loaded[userId]
	if not data then
		return false, "not loaded"
	end
	if self.releasing[userId] then
		return false, "releasing" -- the final save is already under way
	end
	if release then
		self.releasing[userId] = true
	end
	local lastError = "unknown error"
	for attempt = 1, 3 do
		local outcome
		local snapshot = deepCopy(data)
		local ok, err = pcall(function()
			self.store:UpdateAsync(self:key(userId), function(record)
				-- An ordinary save that ends up running after the final one must not write,
				-- or it would put the lock back after the player has left.
				if not release and (self.releasing[userId] or self.loaded[userId] ~= data) then
					outcome = "skipped"
					return nil
				end
				local lock = record and record.lock
				if lock and lock.jobId ~= self.jobId then
					outcome = "lost"
					return nil
				end
				outcome = "saved"
				return { data = snapshot, lock = if release then nil else { jobId = self.jobId, time = self.time() } }
			end)
		end)
		if ok and outcome == "skipped" then
			return true
		end
		if ok and (outcome == "saved" or outcome == "lost") then
			if release or outcome == "lost" then
				self.loaded[userId] = nil
				self.releasing[userId] = nil
			end
			if outcome == "lost" then
				return false, "lost"
			end
			return true
		end
		lastError = tostring(err)
		if attempt < 3 then
			self.wait(2 ^ attempt)
		end
	end
	self.releasing[userId] = nil
	return false, lastError
end

function PlayerData:loadedUserIds(): { number }
	local ids = {}
	for userId in self.loaded do
		table.insert(ids, userId)
	end
	return ids
end

-- In-memory store with the same UpdateAsync contract as a DataStore (values are copied in and
-- out, and returning nil from the transform cancels the write).
function PlayerData.LocalStore()
	local store = { records = {} }
	function store:UpdateAsync(key: string, transform)
		local current = self.records[key]
		local new = transform(deepCopy(current))
		if new ~= nil then
			self.records[key] = deepCopy(new)
		end
		return new
	end
	return store
end

return PlayerData
