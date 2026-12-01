-- ModeVoteClient: the gamemode vote shown right after the map vote.
-- 4 cards (3 random modes + "No gamemode"), live vote counts with voter
-- avatars, a draining timer, and a winner reveal. All UI, cleaned up after.
-- The look lives in StarterGui.ModeVoteGui.Templates (Screen, Card, Pin,
-- Flash, Rays): edit it there. ModeVoteGui is only enabled while voting.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

local player = Players.LocalPlayer
local ModuleScripts = ReplicatedStorage:WaitForChild("ModuleScripts")
local Config = require(ModuleScripts:WaitForChild("ProgressionConfig"))
local FXUI = require(ModuleScripts:WaitForChild("FXUI"))
local VoteMode = ReplicatedStorage:WaitForChild("RemoteEvents"):WaitForChild("VoteMode")

local STYLE = {
	HeadshotsOnly = {Icon = "\u{1F3AF}"},
	SpeedDemon = {Icon = "\u{26A1}"},
	Juggernaut = {Icon = "\u{1F6E1}\u{FE0F}"},
	None = {Icon = "\u{2694}\u{FE0F}", Display = "NO GAMEMODE", Desc = "Classic rules. No modifiers, just pure skill.", Color = Color3.fromRGB(200, 200, 215)},
}
local GAP = 20 -- space between cards; card size comes from Templates.Card
local WHITE = Color3.new(1, 1, 1)
local DARK = Color3.fromRGB(16, 16, 24)

local function modeInfo(id)
	local s = STYLE[id] or {}
	local def = Config.Modes[id]
	return {
		Icon = s.Icon or "\u{2B50}",
		Display = s.Display or (def and def.Display) or tostring(id),
		Desc = s.Desc or (def and def.Desc) or "",
		Color = s.Color or (def and def.Color) or WHITE,
	}
end

local function playLocal(name, volume, speed)
	local src = SoundService:FindFirstChild(name)
	if src and src:IsA("Sound") then
		local s = src:Clone()
		if volume then s.Volume = volume end
		if speed then s.PlaybackSpeed = speed end
		s.Parent = SoundService
		s:Play()
		s.Ended:Once(function() s:Destroy() end)
		task.delay(6, function() if s.Parent then s:Destroy() end end)
	end
end

local function tween(obj, t, props, style, dir)
	local tw = TweenService:Create(obj, TweenInfo.new(t, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out), props)
	tw:Play()
	return tw
end

local function make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end

local function corner(parent, r)
	return make("UICorner", {CornerRadius = r or UDim.new(0, 12)}, parent)
end

local avatarCache = {}
local function avatarOf(userId)
	if avatarCache[userId] then return avatarCache[userId] end
	local ok, content = pcall(function()
		return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size48x48)
	end)
	if ok then avatarCache[userId] = content end
	return ok and content or ""
end

local state = nil -- current vote UI

local function clampSpot(u, v)
	return Vector2.new(math.clamp(u, 0.08, 0.92), math.clamp(v, 0.08, 0.92))
end

-- votes without a pointer position get a stable spot per player
local function fallbackSpot(userId)
	local n = tonumber(userId) or 0
	return clampSpot(0.2 + ((n * 0.37) % 1) * 0.6, 0.6 + ((n * 0.71) % 1) * 0.3)
end

local function spotFrom(value, userId)
	if type(value) == "table" then
		local u, v = tonumber(value[1]), tonumber(value[2])
		if u and v and u == u and v == v then return clampSpot(u, v) end
	end
	return fallbackSpot(userId)
end

-- Same colour for a player on every client
local function colorFor(userId)
	return Color3.fromHSV(((tonumber(userId) or 0) * 0.61803398875) % 1, 0.7, 1)
end


-- Reconciles one card's pins with `voters` ({[userId] = {u, v}}); nil keeps
-- the last known voters (used to move my own pin instantly on click)
local function placePins(c, voters)
	if voters then c.LastVoters = voters end
	voters = c.LastVoters or {}
	local desired = {}
	for key, value in pairs(voters) do
		local uid = tonumber(key)
		if uid and uid ~= player.UserId then desired[uid] = spotFrom(value, uid) end
	end
	-- my pin follows my own click (no snapping back on latency)
	local mine = state and state.MySpot
	if mine and state.Cards[mine.Index] == c then desired[player.UserId] = mine.Spot end
	local shown = 0
	for uid, pin in pairs(c.Pins) do
		if not desired[uid] then
			pin:Destroy()
			c.Pins[uid] = nil
		end
	end
	for uid, spot in pairs(desired) do
		shown += 1
		local pin = c.Pins[uid]
		local target = UDim2.fromScale(spot.X, spot.Y)
		if pin then
			if pin.Position ~= target then tween(pin, 0.18, {Position = target}) end
		elseif shown <= 12 or uid == player.UserId then
			local me = uid == player.UserId
			pin = state.Templates.Pin:Clone()
			local pinSize = pin.Size
			pin.Name = tostring(uid)
			pin.Position = target
			pin.Size = UDim2.fromOffset(0, 0)
			pin.ZIndex = me and pin.ZIndex + 1 or pin.ZIndex
			pin.Visible = true
			local pinStroke = pin:FindFirstChildOfClass("UIStroke")
			if pinStroke then
				pinStroke.Thickness = me and pinStroke.Thickness + 1 or pinStroke.Thickness
				pinStroke.Color = me and Color3.fromRGB(255, 196, 56) or colorFor(uid)
			end
			pin.Parent = c.Avatars
			tween(pin, 0.22, {Size = pinSize}, Enum.EasingStyle.Back)
			c.Pins[uid] = pin
			task.spawn(function()
				local content = avatarOf(uid)
				if pin.Parent then pin.Image = content end
			end)
		end
	end
end

-- Every other screen is hidden while voting and brought back afterwards, so
-- menus the player had open (shop, inventory ...) are still open after.
local KEEP_VISIBLE = {
	ModeVoteGui = true, VectorTransitionGui = true, PerformanceHUD = true, Warnings = true,
	TouchGui = true, Freecam = true, MapIntroGui = true, SeasonIntroGui = true, RoundOverGui = true,
	ViewPortFrame = true, -- the viewmodel layer is kept on by DeathLocalscript
}
-- (the shared GuiSuppress now hides / restores every screen for all the
-- full-screen moments; the old local version is kept below, unused)
local GuiSuppress = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("GuiSuppress"))
local hiddenGuis = nil -- [ScreenGui] = connection keeping it hidden
local function hideOthersLegacy()
	if hiddenGuis then return end
	hiddenGuis = {}
	local pg = player:FindFirstChildOfClass("PlayerGui")
	if not pg then return end
	for _, g in ipairs(pg:GetChildren()) do
		if g:IsA("ScreenGui") and g.Enabled and not KEEP_VISIBLE[g.Name] then
			g.Enabled = false
			-- other scripts may try to re-show it mid-vote; push it back down on
			-- the next frame, but never wrestle a script that insists (3 tries)
			local tries = 0
			hiddenGuis[g] = g:GetPropertyChangedSignal("Enabled"):Connect(function()
				if not g.Enabled or tries >= 3 then return end
				tries += 1
				task.defer(function()
					if hiddenGuis and hiddenGuis[g] and g.Enabled then g.Enabled = false end
				end)
			end)
		end
	end
end
local function hideOthers()
	GuiSuppress.Suppress("ModeVote")
end
local function restoreOthersLegacy()
	local list = hiddenGuis
	hiddenGuis = nil
	if not list then return end
	for _, conn in pairs(list) do conn:Disconnect() end
	task.spawn(function()
		-- the map intro hides the lobby HUD itself; wait for it to finish so the
		-- screens come back after it instead of popping up over the cinematic
		local pg = player:FindFirstChildOfClass("PlayerGui")
		local t0 = os.clock()
		while pg and pg:FindFirstChild("MapIntroGui") and pg.MapIntroGui.Enabled and os.clock() - t0 < 15 do task.wait(0.25) end
		local inMatch = player:FindFirstChild("InMatch")
		local LOBBY_ONLY = {MainMenu = true, PlaytimeRewardsGui = true, PlaytimeRewardsPanel = true, BattlePassGui = true, MapVoteGui = true}
		for g in pairs(list) do
			if g.Parent and not (inMatch and inMatch.Value and LOBBY_ONLY[g.Name]) then g.Enabled = true end
		end
	end)
end

local function restoreOthers()
	GuiSuppress.Release("ModeVote")
end

local function destroyUI()
	if state then
		if state.Conn then state.Conn:Disconnect() end
		state.Screen:Destroy()
		state.Gui.Enabled = false
		state = nil
	end
	restoreOthers()
end

local function setSelected(index)
	if not state then return end
	state.Selected = index
	for i, c in ipairs(state.Cards) do
		local on = i == index
		c.Pill.Visible = on
		tween(c.Stroke, 0.2, {Transparency = on and 0 or 0.55, Thickness = on and 4 or 2})
		tween(c.Scale, 0.25, {Scale = on and 1.05 or 1}, Enum.EasingStyle.Back)
		c.Shine.Enabled = on
	end
end

local function build(data)
	destroyUI()
	local options = data.Options or {}
	local duration = tonumber(data.Duration) or 10
	local low = player:GetAttribute("LowGraphics") == true

	local gui = player:WaitForChild("PlayerGui"):WaitForChild("ModeVoteGui", 10)
	if not gui then return end
	hideOthers()
	local templates = gui:WaitForChild("Templates")
	for _, t in ipairs(templates:GetChildren()) do
		if t:IsA("GuiObject") then t.Visible = false end
	end
	local cardTemplate = templates:WaitForChild("Card")
	local CARD_W, CARD_H = cardTemplate.Size.X.Offset, cardTemplate.Size.Y.Offset
	local cardTop = cardTemplate.Position.Y.Offset

	local screen = templates.Screen:Clone()
	screen.Name = "Live"
	screen.Visible = true
	local dim = screen.Dim
	local dimAlpha = dim.BackgroundTransparency
	dim.BackgroundTransparency = 1
	tween(dim, 0.35, {BackgroundTransparency = dimAlpha})

	local root = screen.Root
	root.Size = UDim2.fromOffset(#options * CARD_W + (#options - 1) * GAP, CARD_H + 190)
	local vp = workspace.CurrentCamera.ViewportSize
	local fit = math.min(1, (vp.X * 0.94) / root.Size.X.Offset, (vp.Y * 0.9) / root.Size.Y.Offset)
	local fitScale = root:FindFirstChildOfClass("UIScale") or make("UIScale", {}, root)
	fitScale.Scale = fit

	local title = root.Title
	local titlePos = title.Position
	title.Position = titlePos - UDim2.fromOffset(0, 30)
	title.TextTransparency = 1
	local sub = root.Sub
	sub.Text = "NEXT MAP: " .. tostring(data.Map or "?") .. "   \u{2022}   MOST VOTES WINS"
	sub.TextTransparency = 1
	tween(title, 0.4, {Position = titlePos, TextTransparency = 0}, Enum.EasingStyle.Back)
	tween(sub, 0.5, {TextTransparency = 0})
	FXUI.linkStroke(title)

	-- timer: number + draining bar
	local timerText = root.TimerText
	timerText.Text = tostring(duration)
	local barFill = root.TimerBar.Fill
	local fillSize = barFill.Size
	tween(barFill, duration, {Size = UDim2.new(0, 0, fillSize.Y.Scale, fillSize.Y.Offset)}, Enum.EasingStyle.Linear)

	local cards = {}
	for i, id in ipairs(options) do
		local info = modeInfo(id)
		local x = (i - 1) * (CARD_W + GAP)
		local holder = cardTemplate:Clone()
		holder.Name = "Card" .. i
		holder.Position = UDim2.fromOffset(x, cardTop + 70)
		holder.Visible = true
		local scale = holder:FindFirstChildOfClass("UIScale") or make("UIScale", {}, holder)
		local card = holder.Button
		local baseColor = card.BackgroundColor3
		local stroke = card:FindFirstChildOfClass("UIStroke")
		stroke.Color = info.Color
		local shine = stroke:FindFirstChildOfClass("UIGradient")
		shine.Enabled = false
		shine.Color = ColorSequence.new({ColorSequenceKeypoint.new(0, info.Color), ColorSequenceKeypoint.new(0.5, WHITE), ColorSequenceKeypoint.new(1, info.Color)})
		card.Band.BackgroundColor3 = info.Color
		card.Icon.Text = info.Icon
		card.ModeName.Text = info.Display
		card.ModeName.TextColor3 = info.Color
		card.Desc.Text = info.Desc
		local votes = card.Votes
		votes.Text = "0"
		local avatars = card.Pins
		local pill = card.Pill
		pill.Visible = false
		holder.Parent = root

		local entry = {Id = id, Holder = holder, Card = card, Stroke = stroke, Shine = shine, Scale = scale, Votes = votes, Avatars = avatars, Pins = {}, Pill = pill, BaseX = x, Count = 0}
		cards[i] = entry

		card.MouseEnter:Connect(function()
			if state and not state.Done and state.Selected ~= i then
				tween(card, 0.15, {Position = UDim2.fromOffset(0, -8), BackgroundColor3 = baseColor:Lerp(Color3.new(1, 1, 1), 0.05)})
			end
		end)
		card.MouseLeave:Connect(function()
			tween(card, 0.15, {Position = UDim2.fromOffset(0, 0), BackgroundColor3 = baseColor})
		end)
		card.Activated:Connect(function(input)
			if not state or state.Done then return end
			-- exact spot on the card (mouse / touch); gamepad gets a stable spot
			local spot = fallbackSpot(player.UserId)
			if input and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
				local ap, as = card.AbsolutePosition, card.AbsoluteSize
				if as.X > 0 and as.Y > 0 then
					spot = clampSpot((input.Position.X - ap.X) / as.X, (input.Position.Y - ap.Y) / as.Y)
				end
			end
			if state.Selected ~= i then
				setSelected(i)
				playLocal("Map_Select", nil, 1.1)
			end
			state.MySpot = {Index = i, Spot = spot}
			placePins(entry, nil)
			for j, other in ipairs(cards) do
				if j ~= i then placePins(other, nil) end
			end
			VoteMode:FireServer(i, spot.X, spot.Y)
		end)

		-- entrance: cards rise in one after another
		task.delay(0.1 + (i - 1) * 0.08, function()
			if holder.Parent then
				tween(holder, 0.45, {Position = UDim2.fromOffset(x, cardTop)}, Enum.EasingStyle.Back)
			end
		end)
	end
	screen.Parent = gui
	gui.Enabled = true

	state = {Gui = gui, Screen = screen, Templates = templates, CardW = CARD_W, CardH = CARD_H, CardTop = cardTop, Dim = dim, Root = root, Cards = cards, TimerText = timerText, Title = title, Sub = sub, Selected = nil, Done = false, Low = low}
	FXUI.sound("Whoosh", 0.35, 1.1)

	-- selected card's border shine sweeps around
	state.Conn = RunService.RenderStepped:Connect(function(dt)
		for _, c in ipairs(cards) do
			if c.Shine.Enabled then
				c.Shine.Rotation = (c.Shine.Rotation + dt * 120) % 360
			end
		end
	end)
end

local function updateTally(data)
	if not state or typeof(data) ~= "table" then return end
	local tally, voters = data.Tally or {}, data.Voters or {}
	for _, c in ipairs(state.Cards) do
		local n = tonumber(tally[c.Id]) or 0
		if n ~= c.Count then
			c.Count = n
			c.Votes.Text = tostring(n)
			local s = c.Votes:FindFirstChildOfClass("UIScale") or make("UIScale", {}, c.Votes)
			s.Scale = 1.35
			tween(s, 0.3, {Scale = 1}, Enum.EasingStyle.Back)
		end
		placePins(c, voters[c.Id] or {})
	end
end

local function setTime(seconds)
	if not state then return end
	state.TimerText.Text = tostring(seconds)
	if seconds <= 3 then
		state.TimerText.TextColor3 = Color3.fromRGB(255, 90, 90)
		local s = state.TimerText:FindFirstChildOfClass("UIScale") or make("UIScale", {}, state.TimerText)
		s.Scale = 1.4
		tween(s, 0.4, {Scale = 1}, Enum.EasingStyle.Back)
		playLocal("UI_Hover", 0.6, 1.3)
	end
end

local function reveal(winnerId)
	if not state then return end
	state.Done = true
	local st = state
	local winner
	for _, c in ipairs(st.Cards) do
		if c.Id == winnerId then winner = c end
	end
	st.TimerText.Text = ""
	for _, c in ipairs(st.Cards) do
		if c ~= winner then
			tween(c.Scale, 0.35, {Scale = 0.82}, Enum.EasingStyle.Back, Enum.EasingDirection.In)
			for _, d in ipairs(c.Holder:GetDescendants()) do
				if d:IsA("TextLabel") then tween(d, 0.3, {TextTransparency = 1})
				elseif d:IsA("ImageLabel") then tween(d, 0.3, {ImageTransparency = 1, BackgroundTransparency = 1})
				elseif d:IsA("Frame") or d:IsA("TextButton") then tween(d, 0.3, {BackgroundTransparency = 1})
				elseif d:IsA("UIStroke") then tween(d, 0.3, {Transparency = 1}) end
			end
		end
	end
	if not winner then return end
	local info = modeInfo(winnerId)
	-- winner slides to the centre and grows
	local centerX = (st.Root.Size.X.Offset - st.CardW) / 2
	tween(winner.Holder, 0.55, {Position = UDim2.fromOffset(centerX, st.CardTop)}, Enum.EasingStyle.Back)
	tween(winner.Scale, 0.55, {Scale = 1.18}, Enum.EasingStyle.Back)
	winner.Shine.Enabled = true
	tween(winner.Stroke, 0.3, {Transparency = 0, Thickness = 5})
	st.Title.Text = winnerId == "None" and "CLASSIC MATCH" or (info.Display .. " WINS!")
	st.Title.TextColor3 = info.Color
	st.Sub.Text = winnerId == "None" and "No modifiers this round" or info.Desc
	local ts = st.Title:FindFirstChildOfClass("UIScale") or make("UIScale", {}, st.Title)
	ts.Scale = 1.5
	tween(ts, 0.45, {Scale = 1}, Enum.EasingStyle.Back)
	FXUI.sound("ImpactBig", 0.45, 1.1)
	-- flash + light rays behind the winner
	if player:GetAttribute("SettingScreenFlashes") ~= false then
		local flash = st.Templates.Flash:Clone()
		flash.BackgroundColor3 = info.Color
		flash.Visible = true
		flash.Parent = st.Screen
		tween(flash, 0.5, {BackgroundTransparency = 1})
	end
	if not st.Low then
		local rays = st.Templates.Rays:Clone()
		rays.Position = UDim2.new(0.5, 0, 0, st.CardTop + st.CardH / 2)
		rays.Visible = true
		for _, ray in ipairs(rays:GetChildren()) do
			if ray:IsA("GuiObject") then ray.BackgroundColor3 = info.Color end
		end
		rays.Parent = st.Root
		winner.Holder.ZIndex = 2
		local spin = RunService.RenderStepped:Connect(function(dt)
			if rays.Parent then rays.Rotation += dt * 25 end
		end)
		task.delay(2.6, function() spin:Disconnect() end)
	end
	-- fade everything out shortly before the map intro takes over
	task.delay(1.9, function()
		if state ~= st then return end
		for _, d in ipairs(st.Screen:GetDescendants()) do
			if d:IsA("TextLabel") then tween(d, 0.35, {TextTransparency = 1})
			elseif d:IsA("ImageLabel") then tween(d, 0.35, {ImageTransparency = 1, BackgroundTransparency = 1})
			elseif d:IsA("Frame") or d:IsA("TextButton") then tween(d, 0.35, {BackgroundTransparency = 1})
			elseif d:IsA("UIStroke") then tween(d, 0.35, {Transparency = 1}) end
		end
		task.delay(0.4, function()
			if state == st then destroyUI() end
		end)
	end)
end

VoteMode.OnClientEvent:Connect(function(kind, data)
	local ok, err = pcall(function()
		if kind == "SETUP" and typeof(data) == "table" then
			build(data)
		elseif kind == "UPDATE" then
			updateTally(data)
		elseif kind == "TIME" then
			setTime(tonumber(data) or 0)
		elseif kind == "RESULT" then
			reveal(data)
		end
	end)
	if not ok then
		warn("[ModeVoteClient] " .. tostring(err))
		destroyUI()
	end
end)
