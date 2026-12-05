-- Token bucket per key (a player's UserId): `burst` actions at once, refilling at `perSecond`.
local RateLimiter = {}
RateLimiter.__index = RateLimiter

function RateLimiter.new(burst: number, perSecond: number)
	return setmetatable({ burst = burst, rate = perSecond, buckets = {} }, RateLimiter)
end

function RateLimiter:allow(key: any, now: number): boolean
	local bucket = self.buckets[key]
	if not bucket then
		bucket = { tokens = self.burst, at = now }
		self.buckets[key] = bucket
	end
	bucket.tokens = math.min(self.burst, bucket.tokens + (now - bucket.at) * self.rate)
	bucket.at = now
	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens -= 1
	return true
end

function RateLimiter:forget(key: any)
	self.buckets[key] = nil
end

return RateLimiter
