--[[
	TradingClient: the whole trading UI, built in code.

	The client never decides anything. It shows the state the server sends (inventory, the open
	trade, requests, notices) and asks the server to act. A modified client can only send
	requests, and the server checks every one of them.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local Shared = ReplicatedStorage:WaitForChild("TradingShared")
local Items = require(Shared:WaitForChild("Items"))
local config = require(Shared:WaitForChild("TradeConfig"))
local remotes = ReplicatedStorage:WaitForChild(config.REMOTES_FOLDER)
local commandRemote = remotes:WaitForChild("TradeCommand")
local stateRemote = remotes:WaitForChild("TradeState")

local function send(action: string, payload: { [string]: any }?)
	commandRemote:FireServer(action, payload or {})
end

-- Style and small builders ---------------------------------------------------------------------
local C = {
	bg = Color3.fromRGB(22, 25, 32),
	panel = Color3.fromRGB(32, 36, 47),
	raised = Color3.fromRGB(46, 52, 66),
	text = Color3.fromRGB(236, 239, 244),
	muted = Color3.fromRGB(148, 156, 172),
	accent = Color3.fromRGB(78, 146, 255),
	good = Color3.fromRGB(64, 184, 104),
	bad = Color3.fromRGB(222, 84, 84),
	warn = Color3.fromRGB(242, 178, 58),
}

local function make(className: string, props: { [string]: any }?, children: { Instance }?)
	local inst = Instance.new(className)
	for key, value in props or {} do
		if key ~= "Parent" then
			(inst :: any)[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	if props and props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

local function corner(radius: number?)
	return make("UICorner", { CornerRadius = UDim.new(0, radius or 8) })
end

local function stroke(color: Color3?, thickness: number?)
	return make("UIStroke", {
		Color = color or C.raised,
		Thickness = thickness or 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

local function padding(px: number)
	return make("UIPadding", {
		PaddingTop = UDim.new(0, px), PaddingBottom = UDim.new(0, px),
		PaddingLeft = UDim.new(0, px), PaddingRight = UDim.new(0, px),
	})
end

local function merge(base, extra)
	for key, value in extra or {} do
		base[key] = value
	end
	return base
end

local function label(props)
	return make("TextLabel", merge({
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamMedium,
		TextColor3 = C.text,
		TextSize = 16,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, props))
end

local function button(text: string, color: Color3?, props)
	return make("TextButton", merge({
		Text = text,
		BackgroundColor3 = color or C.raised,
		Font = Enum.Font.GothamBold,
		TextColor3 = C.text,
		TextSize = 16,
		AutoButtonColor = true,
	}, props), { corner(8) })
end

local function clear(container: Instance)
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function scroller(props, layout: Instance)
	return make("ScrollingFrame", merge({
		BackgroundColor3 = C.bg,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		ScrollBarImageColor3 = C.raised,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
	}, props), { corner(8), padding(8), layout })
end

local TILE = UDim2.fromOffset(92, 70)

local function tileGrid(props)
	return scroller(props, make("UIGridLayout", {
		CellSize = TILE,
		CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}))
end

-- One item: rarity colour strip, name, rarity, optional badge.
local function itemTile(itemId: string, opts)
	local def = Items.get(itemId)
	local rarity = def and Items.Rarities[def.rarity]
	local color = if rarity then rarity.color else C.muted
	local tile = make("TextButton", {
		Text = "",
		AutoButtonColor = opts.onClick ~= nil,
		BackgroundColor3 = C.raised,
		BackgroundTransparency = if opts.dim then 0.45 else 0,
		LayoutOrder = opts.order or 0,
	}, {
		corner(8),
		make("UIStroke", { Color = color, Thickness = 1.5, Transparency = if opts.dim then 0.6 else 0 }),
		make("Frame", { BackgroundColor3 = color, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 5) }, { corner(8) }),
		label({
			Text = if def then def.name else itemId,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Center,
			TextTransparency = if opts.dim then 0.4 else 0,
			Position = UDim2.fromOffset(4, 14),
			Size = UDim2.new(1, -8, 0, 32),
		}),
		label({
			Text = if def then def.rarity else "?",
			TextSize = 11,
			TextColor3 = color,
			TextXAlignment = Enum.TextXAlignment.Center,
			TextTransparency = if opts.dim then 0.4 else 0,
			Position = UDim2.new(0, 4, 1, -20),
			Size = UDim2.new(1, -8, 0, 16),
		}),
	})
	if opts.badge then
		make("TextLabel", {
			Text = opts.badge,
			Font = Enum.Font.GothamBold,
			TextSize = 10,
			TextColor3 = C.bg,
			BackgroundColor3 = opts.badgeColor or C.warn,
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromOffset(0, 16),
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -6, 0, 3), -- sits on the rarity strip, clear of the name
			Parent = tile,
		}, { corner(4), make("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }) })
	end
	if opts.onClick then
		tile.Activated:Connect(opts.onClick)
	end
	return tile
end

-- Screen ---------------------------------------------------------------------------------------
local gui = make("ScreenGui", {
	Name = "TradingUI",
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	Parent = player:WaitForChild("PlayerGui"),
})
local uiScale = make("UIScale", { Parent = gui })
local function rescale()
	local camera = workspace.CurrentCamera
	if camera then
		uiScale.Scale = math.clamp(camera.ViewportSize.Y / 760, 0.55, 1.15)
	end
end
rescale()
workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(rescale)

local function window(title: string, size: UDim2, props)
	local frame = make("Frame", merge({
		BackgroundColor3 = C.panel,
		Size = size,
		Visible = false,
		Parent = gui,
	}, props), { corner(12), stroke(C.raised, 1) })
	local titleLabel = label({
		Text = title,
		Font = Enum.Font.GothamBold,
		TextSize = 20,
		Position = UDim2.fromOffset(16, 12),
		Size = UDim2.new(1, -72, 0, 28),
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = frame,
	})
	local close = button("X", C.raised, {
		Size = UDim2.fromOffset(32, 32),
		Position = UDim2.new(1, -44, 0, 10),
		TextSize = 14,
		Parent = frame,
	})
	return frame, titleLabel, close
end

-- State from the server --------------------------------------------------------------------------
local inventory = { coins = 0, items = {}, history = {} }
local trade = nil -- the latest snapshot of the open trade, or nil
local confirmDeadline = nil -- os.clock() time when Confirm unlocks
local theirSignature = nil -- to notice when the other side changes their offer

-- HUD ------------------------------------------------------------------------------------------
local hud = make("Frame", {
	BackgroundTransparency = 1,
	AnchorPoint = Vector2.new(0, 0.5),
	Position = UDim2.new(0, 16, 0.5, 0),
	Size = UDim2.fromOffset(150, 100),
	Parent = gui,
}, { make("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }) })
local inventoryButton = button("Inventory", C.panel, { Size = UDim2.fromOffset(150, 46), LayoutOrder = 1, Parent = hud })
local tradeButton = button("Trade", C.accent, { Size = UDim2.fromOffset(150, 46), LayoutOrder = 2, Parent = hud })

-- Players panel ----------------------------------------------------------------------------------
local playersPanel, _, playersClose = window("Trade with...", UDim2.fromOffset(300, 380), {
	Position = UDim2.new(0, 182, 0.5, -190),
})
local playerList = scroller({
	Position = UDim2.fromOffset(12, 52),
	Size = UDim2.new(1, -24, 1, -64),
	Parent = playersPanel,
}, make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }))
local nobodyLabel = label({
	Text = "Nobody else is here yet.\n\nIn Studio: Test > Clients and Servers, 2 players.",
	TextColor3 = C.muted,
	TextSize = 14,
	TextWrapped = true,
	TextXAlignment = Enum.TextXAlignment.Center,
	Position = UDim2.fromOffset(20, 80),
	Size = UDim2.new(1, -40, 0, 90),
	Parent = playersPanel,
})

local function playerRow(name: string, userId: number, order: number)
	local row = make("Frame", {
		BackgroundColor3 = C.raised,
		Size = UDim2.new(1, -4, 0, 44),
		LayoutOrder = order,
		Parent = playerList,
	}, { corner(8) })
	label({
		Text = name,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(12, 0),
		Size = UDim2.new(1, -110, 1, 0),
		Parent = row,
	})
	local ask = button("Trade", C.accent, {
		Size = UDim2.fromOffset(80, 32),
		Position = UDim2.new(1, -88, 0.5, -16),
		TextSize = 14,
		Parent = row,
	})
	ask.Activated:Connect(function()
		send("request", { userId = userId })
	end)
end

local function renderPlayers()
	clear(playerList)
	local count = 0
	for _, other in Players:GetPlayers() do
		if other ~= player then
			count += 1
			playerRow(other.DisplayName, other.UserId, count)
		end
	end
	if RunService:IsStudio() then -- the server-side test bot only exists in Studio
		count += 1
		playerRow(config.STUDIO_BOT_NAME .. " (Studio only)", config.STUDIO_BOT_ID, count)
	end
	nobodyLabel.Visible = count == 0
end

-- Inventory panel --------------------------------------------------------------------------------
local inventoryPanel, _, inventoryClose = window("Inventory", UDim2.fromOffset(440, 530), {
	Position = UDim2.new(0, 182, 0.5, -265),
})
local coinsLabel = label({ Text = "", TextColor3 = C.warn, Position = UDim2.fromOffset(16, 46), Size = UDim2.new(1, -32, 0, 24), Parent = inventoryPanel })
local inventoryGrid = tileGrid({ Position = UDim2.fromOffset(12, 76), Size = UDim2.new(1, -24, 0, 250), Parent = inventoryPanel })
label({ Text = "Recent trades", Font = Enum.Font.GothamBold, Position = UDim2.fromOffset(16, 334), Size = UDim2.new(1, -32, 0, 24), Parent = inventoryPanel })
local historyList = scroller({
	Position = UDim2.fromOffset(12, 362),
	Size = UDim2.new(1, -24, 0, 110),
	Parent = inventoryPanel,
}, make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }))
local testItemsButton = button("Get 3 test items (Studio only)", C.raised, {
	Size = UDim2.new(1, -24, 0, 34),
	Position = UDim2.fromOffset(12, 482),
	TextSize = 14,
	Visible = RunService:IsStudio(),
	Parent = inventoryPanel,
})

local function describe(itemIds, coins: number): string
	local parts = {}
	for _, id in itemIds do
		local def = Items.get(id)
		table.insert(parts, if def then def.name else id)
	end
	if coins > 0 then
		table.insert(parts, coins .. " coins")
	end
	return if #parts > 0 then table.concat(parts, ", ") else "nothing"
end

local function renderInventory()
	coinsLabel.Text = ("Coins: %d   Items: %d / %d"):format(inventory.coins, #inventory.items, config.MAX_INVENTORY)
	clear(inventoryGrid)
	for i, item in inventory.items do
		local tradable = Items.isTradable(item.id)
		itemTile(item.id, {
			order = i,
			badge = if tradable then nil else "Bound",
			badgeColor = C.muted,
		}).Parent = inventoryGrid
	end
	clear(historyList)
	if #inventory.history == 0 then
		label({ Text = "No trades yet.", TextColor3 = C.muted, TextSize = 13, Size = UDim2.new(1, 0, 0, 20), Parent = historyList })
	end
	for i, record in inventory.history do
		label({
			Text = ("With %s: gave %s; got %s"):format(record.partner, describe(record.gave, record.coinsGave), describe(record.got, record.coinsGot)),
			TextSize = 13,
			TextWrapped = true,
			AutomaticSize = Enum.AutomaticSize.Y,
			Size = UDim2.new(1, -4, 0, 18),
			LayoutOrder = i,
			Parent = historyList,
		})
	end
end

-- Trade window -----------------------------------------------------------------------------------
local tradeWindow, tradeTitle, tradeClose = window("Trading", UDim2.fromOffset(780, 590), {
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
})
label({ Text = "Your items", Font = Enum.Font.GothamBold, TextColor3 = C.muted, TextSize = 14, Position = UDim2.fromOffset(16, 52), Size = UDim2.fromOffset(300, 24), Parent = tradeWindow })
local tradeInventoryGrid = tileGrid({ Position = UDim2.fromOffset(16, 80), Size = UDim2.fromOffset(316, 436), Parent = tradeWindow })

local function offerHeader(y: number)
	local title = label({ Font = Enum.Font.GothamBold, Position = UDim2.fromOffset(348, y), Size = UDim2.fromOffset(280, 24), Parent = tradeWindow })
	local pill = make("TextLabel", {
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = C.bg,
		BackgroundColor3 = C.raised,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromOffset(764, y + 2),
		Size = UDim2.fromOffset(104, 20),
		Parent = tradeWindow,
	}, { corner(10) })
	return title, pill
end

local myTitle, myPill = offerHeader(52)
myTitle.Text = "Your offer"
local myOfferGrid = tileGrid({ Position = UDim2.fromOffset(348, 80), Size = UDim2.fromOffset(416, 164), Parent = tradeWindow })
label({ Text = "Coins offered:", TextSize = 14, Position = UDim2.fromOffset(350, 252), Size = UDim2.fromOffset(110, 30), Parent = tradeWindow })
local coinsBox = make("TextBox", {
	Text = "0",
	PlaceholderText = "0",
	ClearTextOnFocus = false,
	Font = Enum.Font.GothamMedium,
	TextSize = 15,
	TextColor3 = C.text,
	BackgroundColor3 = C.bg,
	Position = UDim2.fromOffset(462, 252),
	Size = UDim2.fromOffset(120, 30),
	Parent = tradeWindow,
}, { corner(6), stroke(C.raised, 1) })
local setCoinsButton = button("Set", C.raised, { TextSize = 14, Position = UDim2.fromOffset(590, 252), Size = UDim2.fromOffset(56, 30), Parent = tradeWindow })
local haveCoinsLabel = label({ TextSize = 13, TextColor3 = C.muted, Position = UDim2.fromOffset(656, 252), Size = UDim2.fromOffset(110, 30), Parent = tradeWindow })

local theirTitle, theirPill = offerHeader(292)
local theirOfferGrid = tileGrid({ Position = UDim2.fromOffset(348, 320), Size = UDim2.fromOffset(416, 164), Parent = tradeWindow })
local theirStroke = make("UIStroke", { Color = C.warn, Thickness = 2, Transparency = 1, Parent = theirOfferGrid })
local theirCoinsLabel = label({ TextSize = 14, TextColor3 = C.warn, Position = UDim2.fromOffset(350, 490), Size = UDim2.fromOffset(410, 24), Parent = tradeWindow })

local statusLabel = label({ TextSize = 14, TextColor3 = C.muted, TextWrapped = true, Position = UDim2.fromOffset(16, 528), Size = UDim2.fromOffset(380, 46), Parent = tradeWindow })
local readyButton = button("Ready", C.accent, { Position = UDim2.fromOffset(406, 530), Size = UDim2.fromOffset(120, 44), Parent = tradeWindow })
local confirmButton = button("Confirm", C.raised, { Position = UDim2.fromOffset(534, 530), Size = UDim2.fromOffset(130, 44), AutoButtonColor = false, Parent = tradeWindow })
local cancelButton = button("Cancel", C.bad, { Position = UDim2.fromOffset(672, 530), Size = UDim2.fromOffset(92, 44), Parent = tradeWindow })
local confirmEnabled = false

local function setPill(pill: TextLabel, side)
	if side.confirmed then
		pill.Text, pill.BackgroundColor3 = "CONFIRMED", C.good
	elseif side.ready then
		pill.Text, pill.BackgroundColor3 = "READY", C.accent
	else
		pill.Text, pill.BackgroundColor3 = "NOT READY", C.raised
	end
	pill.TextColor3 = if side.ready or side.confirmed then C.bg else C.muted
end

local function signature(side): string
	local uids = {}
	for _, item in side.items do
		table.insert(uids, item.uid)
	end
	return table.concat(uids, ",") .. "|" .. side.coins
end

local function flashTheirOffer()
	if not theirStroke then
		return
	end
	theirStroke.Transparency = 0
	TweenService:Create(theirStroke, TweenInfo.new(1.6), { Transparency = 1 }):Play()
end

local function renderTrade()
	tradeWindow.Visible = trade ~= nil
	if not trade then
		return
	end
	playersPanel.Visible = false
	inventoryPanel.Visible = false
	tradeTitle.Text = "Trading with " .. trade.partner.name
	theirTitle.Text = trade.partner.name .. "'s offer"

	local offered = {}
	for _, item in trade.mine.items do
		offered[item.uid] = true
	end
	clear(tradeInventoryGrid)
	for i, item in inventory.items do
		local tradable = Items.isTradable(item.id)
		local isOffered = offered[item.uid] == true
		itemTile(item.id, {
			order = i,
			dim = isOffered or not tradable,
			badge = if isOffered then "Offered" elseif not tradable then "Bound" else nil,
			badgeColor = if isOffered then C.warn else C.muted,
			onClick = if tradable
				then function()
					send("setItem", { uid = item.uid, include = not isOffered })
				end
				else nil,
		}).Parent = tradeInventoryGrid
	end

	clear(myOfferGrid)
	for i, item in trade.mine.items do
		itemTile(item.id, {
			order = i,
			onClick = function()
				send("setItem", { uid = item.uid, include = false })
			end,
		}).Parent = myOfferGrid
	end
	clear(theirOfferGrid)
	for i, item in trade.theirs.items do
		itemTile(item.id, { order = i }).Parent = theirOfferGrid
	end

	if not coinsBox:IsFocused() then
		coinsBox.Text = tostring(trade.mine.coins)
	end
	haveCoinsLabel.Text = ("You have %d"):format(inventory.coins)
	theirCoinsLabel.Text = if trade.theirs.coins > 0 then ("+ %d coins"):format(trade.theirs.coins) else ""
	setPill(myPill, trade.mine)
	setPill(theirPill, trade.theirs)

	readyButton.Text = if trade.mine.ready then "Not ready" else "Ready"
	readyButton.BackgroundColor3 = if trade.mine.ready then C.raised else C.accent

	local status
	if trade.mine.confirmed then
		status = "Waiting for " .. trade.partner.name .. " to confirm..."
	elseif trade.mine.ready and trade.theirs.ready then
		status = "Both ready. Check both offers carefully, then confirm."
	elseif trade.mine.ready then
		status = "Waiting for " .. trade.partner.name .. " to get ready..."
	elseif trade.theirs.ready then
		status = trade.partner.name .. " is ready. Check their offer."
	else
		status = "Click your items to offer them. Click an offered item to take it back."
	end
	statusLabel.Text = status
end

-- The Confirm button counts down locally; the server enforces the same delay on its own clock.
RunService.Heartbeat:Connect(function()
	if not trade then
		return
	end
	local text, enabled
	if trade.mine.confirmed then
		text, enabled = "Confirmed", false
	elseif not (trade.mine.ready and trade.theirs.ready) or not confirmDeadline then
		text, enabled = "Confirm", false
	else
		local left = confirmDeadline - os.clock()
		if left > 0 then
			text, enabled = ("Confirm (%d)"):format(math.ceil(left)), false
		else
			text, enabled = "Confirm", true
		end
	end
	confirmEnabled = enabled
	confirmButton.Text = text
	confirmButton.BackgroundColor3 = if enabled then C.good else C.raised
	confirmButton.TextColor3 = if enabled then C.text else C.muted
end)

-- Toasts -----------------------------------------------------------------------------------------
local requestStack = make("Frame", {
	BackgroundTransparency = 1,
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 16),
	Size = UDim2.fromOffset(380, 320),
	Parent = gui,
}, { make("UIListLayout", { Padding = UDim.new(0, 8), HorizontalAlignment = Enum.HorizontalAlignment.Center }) })

local noticeStack = make("Frame", {
	BackgroundTransparency = 1,
	AnchorPoint = Vector2.new(0.5, 1),
	Position = UDim2.new(0.5, 0, 1, -20),
	Size = UDim2.fromOffset(480, 220),
	Parent = gui,
}, {
	make("UIListLayout", {
		Padding = UDim.new(0, 6),
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}),
})

local noticeCount = 0
local function notice(text: string, color: Color3?)
	noticeCount += 1
	local toasts = {}
	for _, child in noticeStack:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(toasts, child)
		end
	end
	if #toasts >= 4 then
		table.sort(toasts, function(a, b)
			return a.LayoutOrder < b.LayoutOrder
		end)
		toasts[1]:Destroy()
	end
	local toast = make("TextLabel", {
		Text = text,
		Font = Enum.Font.GothamMedium,
		TextSize = 15,
		TextColor3 = C.text,
		TextWrapped = true,
		BackgroundColor3 = C.panel,
		Size = UDim2.fromOffset(480, 42),
		LayoutOrder = noticeCount,
		Parent = noticeStack,
	}, { corner(8), stroke(color or C.raised, 1.5), padding(6) })
	task.delay(3.5, function()
		if toast.Parent then
			local fade = TweenInfo.new(0.4)
			TweenService:Create(toast, fade, { BackgroundTransparency = 1, TextTransparency = 1 }):Play()
			task.wait(0.4)
			toast:Destroy()
		end
	end)
end

local requestCards = {}
local function showRequest(payload)
	if requestCards[payload.from] then
		requestCards[payload.from]:Destroy()
	end
	local card = make("Frame", {
		BackgroundColor3 = C.panel,
		Size = UDim2.fromOffset(380, 94),
		Parent = requestStack,
	}, { corner(10), stroke(C.accent, 1.5) })
	requestCards[payload.from] = card
	label({
		Text = payload.name .. " wants to trade with you",
		Font = Enum.Font.GothamBold,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(14, 10),
		Size = UDim2.new(1, -28, 0, 24),
		Parent = card,
	})
	local accept = button("Accept", C.good, { TextSize = 14, Position = UDim2.fromOffset(14, 44), Size = UDim2.fromOffset(110, 34), Parent = card })
	local decline = button("Decline", C.raised, { TextSize = 14, Position = UDim2.fromOffset(132, 44), Size = UDim2.fromOffset(110, 34), Parent = card })
	local bar = make("Frame", {
		BackgroundColor3 = C.accent,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 0, 1, -4),
		Size = UDim2.new(1, 0, 0, 4),
		Parent = card,
	})
	TweenService:Create(bar, TweenInfo.new(payload.expiresIn, Enum.EasingStyle.Linear), { Size = UDim2.new(0, 0, 0, 4) }):Play()
	local function close()
		if requestCards[payload.from] == card then
			requestCards[payload.from] = nil
		end
		card:Destroy()
	end
	accept.Activated:Connect(function()
		send("respond", { userId = payload.from, accept = true })
		close()
	end)
	decline.Activated:Connect(function()
		send("respond", { userId = payload.from, accept = false })
		close()
	end)
	task.delay(payload.expiresIn, function()
		if card.Parent then
			close()
		end
	end)
end

-- Input --------------------------------------------------------------------------------------------
inventoryButton.Activated:Connect(function()
	if trade then
		return
	end
	inventoryPanel.Visible = not inventoryPanel.Visible
	playersPanel.Visible = false
end)
tradeButton.Activated:Connect(function()
	if trade then
		return
	end
	playersPanel.Visible = not playersPanel.Visible
	inventoryPanel.Visible = false
	if playersPanel.Visible then
		renderPlayers()
	end
end)
playersClose.Activated:Connect(function()
	playersPanel.Visible = false
end)
inventoryClose.Activated:Connect(function()
	inventoryPanel.Visible = false
end)
testItemsButton.Activated:Connect(function()
	send("debugGive")
end)

local function submitCoins()
	local amount = tonumber(coinsBox.Text)
	if not amount or amount < 0 or amount ~= math.floor(amount) then
		notice("Enter a whole number of coins.", C.bad)
		if trade then
			coinsBox.Text = tostring(trade.mine.coins)
		end
		return
	end
	send("setCoins", { amount = amount })
end
setCoinsButton.Activated:Connect(submitCoins)
coinsBox.FocusLost:Connect(function(enterPressed)
	if enterPressed then
		submitCoins()
	end
end)

readyButton.Activated:Connect(function()
	if trade then
		send("ready", { ready = not trade.mine.ready })
	end
end)
confirmButton.Activated:Connect(function()
	if trade and confirmEnabled then
		send("confirm", { version = trade.version })
	end
end)
cancelButton.Activated:Connect(function()
	send("cancel")
end)
tradeClose.Activated:Connect(function()
	send("cancel")
end)

Players.PlayerAdded:Connect(function()
	if playersPanel.Visible then
		renderPlayers()
	end
end)
Players.PlayerRemoving:Connect(function()
	task.defer(function()
		if playersPanel.Visible then
			renderPlayers()
		end
	end)
end)

-- Messages from the server ------------------------------------------------------------------------
local handlers = {}

function handlers.inventory(payload)
	inventory = payload
	renderInventory()
	if trade then
		renderTrade()
	end
end

function handlers.trade(payload)
	local sig = signature(payload.theirs)
	if trade and trade.id == payload.id and theirSignature and sig ~= theirSignature then
		flashTheirOffer()
		if trade.mine.ready or trade.mine.confirmed then
			notice(payload.partner.name .. " changed their offer. Check it again.", C.warn)
		end
	end
	theirSignature = sig
	trade = payload
	confirmDeadline = if payload.confirmIn then os.clock() + payload.confirmIn else nil
	renderTrade()
end

function handlers.tradeClosed(payload)
	trade = nil
	confirmDeadline = nil
	theirSignature = nil
	renderTrade()
	if payload.status == "completed" then
		notice("Trade complete!", C.good)
	elseif payload.reason then
		notice(payload.reason, C.bad)
	end
end

function handlers.request(payload)
	showRequest(payload)
end

function handlers.notice(payload)
	notice(payload.text)
end

stateRemote.OnClientEvent:Connect(function(kind, payload)
	local handler = handlers[kind]
	if handler and type(payload) == "table" then
		handler(payload)
	end
end)

renderInventory()
send("sync")
