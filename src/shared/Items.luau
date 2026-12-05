--[[
	Item catalog shared by server and client.

	An inventory never stores these definitions, only { [uid] = itemId }. Every item a player
	owns has its own uid, so the server can always tell which exact copy is being traded.
]]

export type Rarity = "Common" | "Uncommon" | "Rare" | "Epic" | "Legendary"
export type ItemDef = { name: string, rarity: Rarity, tradable: boolean? }

local Items = {}

Items.Rarities = {
	Common = { order = 1, color = Color3.fromRGB(158, 166, 176) },
	Uncommon = { order = 2, color = Color3.fromRGB(88, 190, 110) },
	Rare = { order = 3, color = Color3.fromRGB(70, 140, 235) },
	Epic = { order = 4, color = Color3.fromRGB(170, 95, 230) },
	Legendary = { order = 5, color = Color3.fromRGB(245, 170, 40) },
}

Items.Catalog = {
	wooden_sword = { name = "Wooden Sword", rarity = "Common" },
	leather_boots = { name = "Leather Boots", rarity = "Common" },
	apple_pet = { name = "Apple Pet", rarity = "Common" },
	iron_shield = { name = "Iron Shield", rarity = "Uncommon" },
	frog_pet = { name = "Frog Pet", rarity = "Uncommon" },
	ember_staff = { name = "Ember Staff", rarity = "Rare" },
	storm_cape = { name = "Storm Cape", rarity = "Rare" },
	crystal_fox = { name = "Crystal Fox", rarity = "Epic" },
	void_blade = { name = "Void Blade", rarity = "Epic" },
	golden_dragon = { name = "Golden Dragon", rarity = "Legendary" },
	-- Account-bound: shows that the server refuses to trade it even if a client asks.
	founders_badge = { name = "Founder's Badge", rarity = "Legendary", tradable = false },
} :: { [string]: ItemDef }

-- Weights for the starter items a new player receives in the demo.
Items.StarterWeights = {
	wooden_sword = 30,
	leather_boots = 30,
	apple_pet = 30,
	iron_shield = 18,
	frog_pet = 18,
	ember_staff = 9,
	storm_cape = 9,
	crystal_fox = 4,
	void_blade = 4,
	golden_dragon = 1,
}

function Items.get(itemId: string): ItemDef?
	return Items.Catalog[itemId]
end

function Items.isTradable(itemId: string): boolean
	local def = Items.Catalog[itemId]
	return def ~= nil and def.tradable ~= false
end

function Items.rarityOrder(itemId: string): number
	local def = Items.Catalog[itemId]
	return if def then Items.Rarities[def.rarity].order else 0
end

-- Picks a weighted random item id. `rng` is a Random object so tests can seed it.
function Items.rollStarter(rng: Random): string
	local total = 0
	for _, weight in Items.StarterWeights do
		total += weight
	end
	local roll = rng:NextNumber() * total
	local ids = {}
	for id in Items.StarterWeights do
		table.insert(ids, id)
	end
	table.sort(ids) -- pairs() order isn't stable; sorting makes a seeded roll repeatable
	for _, id in ids do
		roll -= Items.StarterWeights[id]
		if roll <= 0 then
			return id
		end
	end
	return ids[#ids]
end

return Items
