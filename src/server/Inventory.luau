--[[
	Pure functions over a player's saved data. No Roblox services, so it is easy to test.

	Data shape:
		{
			version = 1,
			coins = number,
			items = { [uid]: itemId },
			history = { TradeRecord },  -- newest first
		}
]]

export type Data = {
	version: number,
	coins: number,
	items: { [string]: string },
	history: { any },
}

local Inventory = {}

function Inventory.template(): Data
	return { version = 1, coins = 0, items = {}, history = {} }
end

function Inventory.owns(data: Data, uid: string): boolean
	return data.items[uid] ~= nil
end

function Inventory.itemId(data: Data, uid: string): string?
	return data.items[uid]
end

function Inventory.count(data: Data): number
	local n = 0
	for _ in data.items do
		n += 1
	end
	return n
end

function Inventory.add(data: Data, uid: string, itemId: string)
	assert(data.items[uid] == nil, "uid already in this inventory: " .. uid)
	data.items[uid] = itemId
end

function Inventory.remove(data: Data, uid: string): string?
	local itemId = data.items[uid]
	data.items[uid] = nil
	return itemId
end

-- Items as an array for the UI: best rarity first, then by name, then uid (stable order).
function Inventory.list(data: Data, Items): { { uid: string, id: string } }
	local out = {}
	for uid, id in data.items do
		table.insert(out, { uid = uid, id = id })
	end
	table.sort(out, function(a, b)
		local ra, rb = Items.rarityOrder(a.id), Items.rarityOrder(b.id)
		if ra ~= rb then
			return ra > rb
		end
		if a.id ~= b.id then
			return a.id < b.id
		end
		return a.uid < b.uid
	end)
	return out
end

function Inventory.pushHistory(data: Data, record, limit: number)
	table.insert(data.history, 1, record)
	while #data.history > limit do
		table.remove(data.history)
	end
end

return Inventory
