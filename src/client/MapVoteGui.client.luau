local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local Player = Players.LocalPlayer
local ModuleScripts = ReplicatedStorage:FindFirstChild("ModuleScripts")
if not ModuleScripts then return end
local AdditionalSFXModule = ModuleScripts:FindFirstChild("AdditionalSFX")
if not AdditionalSFXModule then return end
local AdditionalSFX = require(AdditionalSFXModule)
local ScreenGui = script.Parent
local MainFrame = ScreenGui:WaitForChild("MainFrame", 5)
if not MainFrame then return end
local MapContainer = MainFrame:WaitForChild("MapContainer", 5)
local TimerLabel = MainFrame:WaitForChild("TimerLabel", 5)
local TimerBar = MainFrame:FindFirstChild("TimerBar")
local TimerFill = TimerBar and TimerBar:FindFirstChild("Fill")
local Dim = ScreenGui:FindFirstChild("Dim")

-- Every tween this screen starts is tracked, so a reset can cancel them: a
-- late fade finishing after the reset used to leave the whole board invisible.
local liveTweens = {}
local function track(tween)
	liveTweens[tween] = true
	tween.Completed:Once(function() liveTweens[tween] = nil end)
	return tween
end

-- Design-time look of every piece, restored at the start of every vote
local defaults = {}
local function snapshot(inst)
	local d = {}
	if inst:IsA("GuiObject") then
		d.BackgroundTransparency = inst.BackgroundTransparency
		d.ZIndex = inst.ZIndex
		d.Position = inst.Position
	end
	if inst:IsA("TextLabel") or inst:IsA("TextButton") then d.TextTransparency = inst.TextTransparency end
	if inst:IsA("ImageLabel") or inst:IsA("ImageButton") then d.ImageTransparency = inst.ImageTransparency end
	if inst:IsA("UIStroke") then d.Transparency = inst.Transparency; d.Color = inst.Color; d.Thickness = inst.Thickness end
	defaults[inst] = d
end
snapshot(MainFrame)
for _, d in ipairs(MainFrame:GetDescendants()) do snapshot(d) end
if Dim then snapshot(Dim) end

local function resetVisuals()
	for tween in pairs(liveTweens) do tween:Cancel() end
	table.clear(liveTweens)
	for inst, d in pairs(defaults) do
		if inst.Parent then
			for prop, value in pairs(d) do
				pcall(function() inst[prop] = value end)
			end
		else
			defaults[inst] = nil
		end
	end
end

local ImageDictionary = {
	Map1 = "rbxassetid://100596781824620",
	Map2 = "rbxassetid://119706733411316",
	Map3 = "rbxassetid://103029498045518",
}

local currentVoteSlot = nil
local votingEnabled = false
local votingClosed = false

-- GUIs that should never be disabled by MapVoteGui's disableNonExemptGuis
local EXEMPT_GUIS = {
	MainMenu = true,
	PlayerCount = true,
	ViewPortFrame = true,
	MapVoteGui = true,
	KillFeedGui = true,
	-- Owned by MobileControlsStateController / LeftTouchSinkController; never touched here
	MobileControls = true,
	LeftTouchSink = true,
	-- effect layers (click hitmarker, menu open FX)
	ClickFX = true,
	MenuOpenFX = true,
}

local PlayerGui = Player:WaitForChild("PlayerGui", 10)

-- HUD layers the vote switches off are switched back on when voting closes
-- (kill banners, hit flashes, near-miss, playtime chip, ...). Menus,
-- cursors and death/spectate screens stay closed: their owners reopen them.
local NEVER_RESTORE = {
	AimCursor = true, ScopeGui = true, DeathScreenGui = true, SpectateGui = true,
	InventoryMenu = true, ShopMenu = true, SettingsMenu = true, LeaderboardMenu = true,
	GamepassShop = true, BattlePassGui = true, DailyRewards = true, NewsUpdate = true,
	UnboxingGui = true, ClaimGui = true, MobileLayoutDesign = true,
}
-- Menus the player had open when the vote started are re-opened afterwards,
-- but only if they are still in the lobby (never on top of a match).
local REOPEN_MENUS = {
	InventoryMenu = true, ShopMenu = true, SettingsMenu = true, LeaderboardMenu = true,
	GamepassShop = true, BattlePassGui = true, DailyRewards = true, NewsUpdate = true,
	UnboxingGui = true, LockerGui = true, CodesGui = true,
}
local hiddenByVote = {}
local menusHiddenByVote = {}
local function hideGui(gui)
	if gui.Enabled then
		if REOPEN_MENUS[gui.Name] then
			menusHiddenByVote[gui] = true
		elseif not NEVER_RESTORE[gui.Name] then
			hiddenByVote[gui] = true
		end
	end
	gui.Enabled = false
end
local function inLobby()
	local inMatch = Player:FindFirstChild("InMatch")
	return not (inMatch and inMatch.Value) and Player:GetAttribute("InTrainingZone") ~= true
end
local function restoreHiddenGuis()
	for gui in pairs(hiddenByVote) do
		if gui.Parent then gui.Enabled = true end
	end
	table.clear(hiddenByVote)
	local menus = menusHiddenByVote
	menusHiddenByVote = {}
	if not inLobby() then return end
	-- the main menu always comes back in the lobby (the spin screen hides it
	-- again itself if it is one of the menus being reopened)
	local mainMenu = PlayerGui and PlayerGui:FindFirstChild("MainMenu")
	if mainMenu then mainMenu.Enabled = true end
	for gui in pairs(menus) do
		if gui.Parent == PlayerGui then gui.Enabled = true end
	end
end

-- Every screen (main menu and HUD included) is hidden by the shared
-- GuiSuppress while the vote is up; whatever was open comes back once the
-- vote, the gamemode vote and the map intro are all over.
local GuiSuppress = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("GuiSuppress"))
local function disableNonExemptGuis()
	GuiSuppress.Suppress("MapVote")
end

-- Thread references so we can stop them when voting closes
local mapVoteWatcherThread = nil
local guiGuardThread = nil

local function startMapVoteWatcher()
	if mapVoteWatcherThread then task.cancel(mapVoteWatcherThread) end
	mapVoteWatcherThread = task.spawn(function()
		while not votingClosed do
			task.wait(0.3)
			if not ScreenGui.Enabled and not votingClosed then
				ScreenGui.Enabled = true
				disableNonExemptGuis()
			end
		end
	end)
end

local function startGuiGuard()
	if guiGuardThread then task.cancel(guiGuardThread) end
	guiGuardThread = task.spawn(function()
		while not votingClosed do
			task.wait(0.3)
			if votingClosed then break end
			if ScreenGui.Enabled then
				-- Prevent non-exempt GUIs from re-enabling while MapVoteGui is active
				for _, gui in ipairs(PlayerGui:GetChildren()) do
					if gui:IsA("ScreenGui") and not EXEMPT_GUIS[gui.Name] and gui.Enabled then
						hideGui(gui)
					end
				end
			end
		end
	end)
end

local function stopWatchers()
	votingClosed = true
	if mapVoteWatcherThread then
		task.cancel(mapVoteWatcherThread)
		mapVoteWatcherThread = nil
	end
	if guiGuardThread then
		task.cancel(guiGuardThread)
		guiGuardThread = nil
	end
end

local buttons = {}
for i = 1, 3 do
	local btn = MapContainer:FindFirstChild("Map" .. i)
	if btn then table.insert(buttons, btn) end
end

local avatarCache = {}
local voterAvatars = {}
local voterPositions = {}

for i = 1, 3 do
	voterAvatars[i] = {}
	voterPositions[i] = {}
end

local AvatarOverlay = MainFrame:FindFirstChild("AvatarOverlay")

local function getAvatarContent(userId)
	if avatarCache[userId] then
		return avatarCache[userId]
	end
	local success, content = pcall(function()
		return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
	end)
	if success then
		avatarCache[userId] = content
		return content
	end
	return nil
end

local MY_KEY = tostring(Player.UserId)
-- voter headshots: ~24% of the map picture's height (never under 48px)
local AVATAR_MIN_PX = 48
local AVATAR_SHARE = 0.24
local EDGE = 0.12 -- keep markers fully on the map image
local function avatarPx(holder)
	return math.floor(math.max(AVATAR_MIN_PX, holder.AbsoluteSize.Y * AVATAR_SHARE))
end

-- The visible map is the button's ImageLabel (it is larger than the button
-- itself), so that is both the click area and the parent of the markers.
-- Markers are positioned by scale inside it, so they stay exactly where
-- the voter clicked on every screen size.
local function mapImage(slotIndex)
	local b = buttons[slotIndex]
	return b and (b:FindFirstChild("ImageLabel") or b)
end

-- Same colour for a player on every client
local function colorFor(key)
	local n = tonumber(key) or 0
	return Color3.fromHSV((n * 0.61803398875) % 1, 0.7, 1)
end

local function clampUV(u, v)
	return Vector2.new(math.clamp(u, EDGE, 1 - EDGE), math.clamp(v, EDGE, 1 - EDGE))
end

local function toUV(value)
	if type(value) == "table" then
		local u, v = tonumber(value[1]), tonumber(value[2])
		if u and v and u == u and v == v then
			return clampUV(u, v)
		end
	end
	return nil
end

-- Votes without a position (e.g. gamepad) get a stable spot per player
-- Avatar pins and winner-reveal pieces: StarterGui.MapVoteGui.Templates
local VoteTemplates = script.Parent:WaitForChild("Templates")
for _, t in ipairs(VoteTemplates:GetChildren()) do
	if t:IsA("GuiObject") then t.Visible = false end
end

local function fallbackUV(key)
	local n = tonumber(key) or 0
	return clampUV(0.25 + ((n * 0.37) % 1) * 0.5, 0.3 + ((n * 0.71) % 1) * 0.4)
end

local function createAvatarLabel(userId, slotIndex, uv)
	local holder = mapImage(slotIndex)
	if not holder then return nil end
	local key = tostring(userId)
	-- look: StarterGui.MapVoteGui.Templates.AvatarPin
	local avatarLabel = VoteTemplates.AvatarPin:Clone()
	avatarLabel.Name = key
	avatarLabel.Size = UDim2.fromOffset(0, 0)
	avatarLabel.Position = UDim2.fromScale(uv.X, uv.Y)
	avatarLabel.Visible = true
	avatarLabel.Parent = holder

	local border = avatarLabel:FindFirstChildOfClass("UIStroke")
	if border then
		border.Color = key == MY_KEY and Color3.new(1, 1, 1) or colorFor(key)
		border.Thickness = key == MY_KEY and border.Thickness + 1 or border.Thickness
	end

	TweenService:Create(avatarLabel, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Size = UDim2.fromOffset(avatarPx(holder), avatarPx(holder))}):Play()

	task.spawn(function()
		local content = getAvatarContent(userId)
		if content and avatarLabel.Parent then
			avatarLabel.Image = content
		end
	end)
	return avatarLabel
end

local function moveAvatar(avatarLabel, uv)
	local target = UDim2.fromScale(uv.X, uv.Y)
	if avatarLabel.Position ~= target then
		TweenService:Create(avatarLabel, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {Position = target}):Play()
	end
end

local function clearAllVoterAvatars()
	for i = 1, 3 do
		for _, avatarLabel in pairs(voterAvatars[i]) do
			avatarLabel:Destroy()
		end
		voterAvatars[i] = {}
		voterPositions[i] = {}
	end
	if AvatarOverlay then
		for _, child in ipairs(AvatarOverlay:GetChildren()) do
			if child:IsA("ImageLabel") then child:Destroy() end
		end
	end
end

local function removeAvatar(slotIndex, key)
	local existing = voterAvatars[slotIndex][key]
	if existing then existing:Destroy() end
	voterAvatars[slotIndex][key] = nil
	voterPositions[slotIndex][key] = nil
end

local function reconcileVoterAvatars(pool, votersData)
	if type(pool) ~= "table" or type(votersData) ~= "table" then return end

	for i, mapName in ipairs(pool) do
		if buttons[i] and voterAvatars[i] then
			local currentSet = voterAvatars[i]
			local desired = votersData[mapName] or {}

			for key in pairs(currentSet) do
				-- My own marker follows my local choice (no snapping back on latency)
				local keep = desired[key] ~= nil or desired[tonumber(key) or key] ~= nil
				if key == MY_KEY then keep = currentVoteSlot == i end
				if not keep then removeAvatar(i, key) end
			end

			for userId, value in pairs(desired) do
				local key = tostring(userId)
				if key ~= MY_KEY or currentVoteSlot == i then
					local uv
					if key == MY_KEY then
						uv = voterPositions[i][key] or toUV(value) or fallbackUV(key)
					else
						uv = toUV(value) or voterPositions[i][key] or fallbackUV(key)
					end
					voterPositions[i][key] = uv
					local existing = currentSet[key]
					if existing and existing.Parent then
						moveAvatar(existing, uv)
					else
						currentSet[key] = createAvatarLabel(userId, i, uv)
					end
				end
			end
		end
	end
end

local refreshCardStrokes -- defined with the button logic below
local lastVoteAt = 0
local function castVote(slotIndex, uv)
	if not votingEnabled or not buttons[slotIndex] then return end
	local now = os.clock()
	if now - lastVoteAt < 0.1 then return end
	lastVoteAt = now

	if currentVoteSlot ~= slotIndex then
		-- fires on every selection change during the map-vote phase, local to the voter only
		AdditionalSFX.PlayLocal("Map_Select")
		if currentVoteSlot then removeAvatar(currentVoteSlot, MY_KEY) end
	end
	currentVoteSlot = slotIndex
	refreshCardStrokes(slotIndex)

	voterPositions[slotIndex][MY_KEY] = uv
	local existing = voterAvatars[slotIndex][MY_KEY]
	if existing and existing.Parent then
		moveAvatar(existing, uv)
	else
		voterAvatars[slotIndex][MY_KEY] = createAvatarLabel(Player.UserId, slotIndex, uv)
	end

	local RemoteEvents = ReplicatedStorage:FindFirstChild("RemoteEvents")
	local VoteEvent = RemoteEvents and RemoteEvents:FindFirstChild("VoteMap")
	if VoteEvent then
		VoteEvent:FireServer(slotIndex, uv.X, uv.Y)
	end
end

-- Mouse and touch: find the map under the pointer and use the exact spot.
-- InputObject.Position and AbsolutePosition share the same (below-topbar)
-- space, so no inset maths is needed. gameProcessed is ignored on purpose:
-- the map buttons themselves sink the input.
UserInputService.InputBegan:Connect(function(input)
	if not votingEnabled or not ScreenGui.Enabled then return end
	local t = input.UserInputType
	if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
	local p = Vector2.new(input.Position.X, input.Position.Y)
	for i = 1, #buttons do
		local img = mapImage(i)
		if img and img.Visible then
			local ap, as = img.AbsolutePosition, img.AbsoluteSize
			if as.X > 0 and as.Y > 0 and p.X >= ap.X and p.X <= ap.X + as.X and p.Y >= ap.Y and p.Y <= ap.Y + as.Y then
				castVote(i, clampUV((p.X - ap.X) / as.X, (p.Y - ap.Y) / as.Y))
				return
			end
		end
	end
end)

-- Card frame: brightens on hover, turns white on the card you voted for
function refreshCardStrokes(hovered)
	for i, btn in ipairs(buttons) do
		local stroke = btn:FindFirstChildOfClass("UIStroke")
		local d = stroke and defaults[stroke]
		if stroke and d and votingEnabled then
			local mine = currentVoteSlot == i
			track(TweenService:Create(stroke, TweenInfo.new(0.15), {
				Color = mine and Color3.new(1, 1, 1) or d.Color,
				Transparency = (mine or hovered == i) and 0 or d.Transparency,
				Thickness = mine and d.Thickness + 1.5 or (hovered == i and d.Thickness + 0.8 or d.Thickness),
			})):Play()
		end
	end
end

local function setupButtonLogic(button, slotIndex)
	button.MouseEnter:Connect(function()
		if votingEnabled then refreshCardStrokes(slotIndex) end
	end)

	button.MouseLeave:Connect(function()
		if votingEnabled then refreshCardStrokes(nil) end
	end)

	-- Gamepad / keyboard selection has no pointer position
	button.Activated:Connect(function(input)
		if not input then return end
		local t = input.UserInputType
		if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then return end
		if currentVoteSlot == slotIndex then return end
		castVote(slotIndex, fallbackUV(MY_KEY))
	end)
end

for i, btn in ipairs(buttons) do
	setupButtonLogic(btn, i)
end

---------------------------------------------------------------- winner reveal
-- After the vote (about 3.3 s, all pieces in StarterGui.MapVoteGui.Templates):
--   1. ROULETTE  a highlight hops between the maps, ticking, slowing down,
--                and lands on the winner (ticks follow the hops exactly)
--   2. LOCK-IN   flash + screen punch, losing maps shrink and fade away,
--                the winner pops forward with a shockwave ring, a spark
--                burst and a slowly turning icy/gold sunburst behind it
--   3. HEADLINE  gold frame with a running light, light sweep, the
--                "MAP SELECTED" stamp and "NEXT MAP: ..." on the timer line
-- Low graphics skips the sunburst and the sparks.
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local GOLD = Color3.fromRGB(255, 196, 56)
local ICE = Color3.fromRGB(150, 228, 255)
local currentPool = {}
local reveal = nil -- {Undo = {{inst, prop, value}}, Made = {inst}, Conn}
local REVEAL_TIME = 3.3 -- keep RoundScript's wait after VOTING_CLOSED a little longer

local function tw(obj, t, props, style, dir)
	local x = track(TweenService:Create(obj, TweenInfo.new(t, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out), props))
	x:Play()
	return x
end

---------------------------------------------------------------- entrance + snow
-- Board drops in: the dim fades up, title pops, the three cards rise one
-- after another. A light snowfall drifts behind it (skipped on low graphics).
local snowFlakes = {}
local snowConn = nil
local function stopSnow()
	if snowConn then snowConn:Disconnect(); snowConn = nil end
	for _, f in ipairs(snowFlakes) do f.Frame:Destroy() end
	table.clear(snowFlakes)
end
local function startSnow()
	stopSnow()
	if not Dim or Player:GetAttribute("LowGraphics") == true then return end
	for k = 1, 22 do
		local s = 2 + math.random() * 4
		local f = Instance.new("Frame")
		f.Name = "Snow"
		f.BorderSizePixel = 0
		f.BackgroundColor3 = Color3.new(1, 1, 1)
		f.BackgroundTransparency = 0.35 + math.random() * 0.4
		f.Size = UDim2.fromOffset(s, s)
		f.ZIndex = 0
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(1, 0)
		c.Parent = f
		f.Parent = Dim
		table.insert(snowFlakes, {Frame = f, X = math.random(), Y = math.random(), Speed = 0.03 + math.random() * 0.05, Sway = math.random() * 6, Phase = math.random() * 6})
	end
	snowConn = RunService.Heartbeat:Connect(function(dt)
		local t = os.clock()
		for _, f in ipairs(snowFlakes) do
			f.Y += f.Speed * dt
			if f.Y > 1.02 then f.Y = -0.02; f.X = math.random() end
			f.Frame.Position = UDim2.fromScale(f.X + math.sin(t * 0.8 + f.Phase) * 0.008 * f.Sway, f.Y)
		end
	end)
end

local function playEntrance()
	if Dim then
		local d = defaults[Dim]
		Dim.BackgroundTransparency = 1
		tw(Dim, 0.3, {BackgroundTransparency = d and d.BackgroundTransparency or 0.5})
	end
	local title = MainFrame:FindFirstChild("Title")
	if title then
		local s = title:FindFirstChild("EntranceScale") or Instance.new("UIScale")
		s.Name = "EntranceScale"
		s.Scale = 1.35
		s.Parent = title
		tw(s, 0.4, {Scale = 1}, Enum.EasingStyle.Back)
	end
	-- cards are laid out by a UIListLayout, so they pop in with a scale
	-- (removed again afterwards so the winner reveal owns the card's scale)
	for i, btn in ipairs(buttons) do
		local s = Instance.new("UIScale")
		s.Name = "EntranceScale"
		s.Scale = 0.6
		s.Parent = btn
		btn.BackgroundTransparency = 1
		local img = btn:FindFirstChild("ImageLabel")
		if img then img.ImageTransparency = 1 end
		task.delay(0.06 + (i - 1) * 0.08, function()
			if s.Parent then tw(s, 0.42, {Scale = 1}, Enum.EasingStyle.Back) end
			tw(btn, 0.3, {BackgroundTransparency = defaults[btn] and defaults[btn].BackgroundTransparency or 0})
			if img then tw(img, 0.35, {ImageTransparency = defaults[img] and defaults[img].ImageTransparency or 0}) end
			task.delay(0.5, function() s:Destroy() end)
		end)
	end
	AdditionalSFX.PlayLocal("UI_Click", 0.6, 0.8)
end

-- vote bars + LEADING tag
local function updateVoteBars(pool, tally)
	local total, best, bestCount = 0, nil, 0
	for i, name in ipairs(pool) do
		local n = tonumber(tally[name]) or 0
		total += n
		if n > bestCount then best, bestCount = i, n elseif n == bestCount then best = nil end
	end
	for i, btn in ipairs(buttons) do
		local n = tonumber(tally[pool[i]]) or 0
		local fill = btn:FindFirstChild("VoteBar") and btn.VoteBar:FindFirstChild("Fill")
		if fill then tw(fill, 0.25, {Size = UDim2.fromScale(total > 0 and n / total or 0, 1)}) end
		local img = btn:FindFirstChild("ImageLabel")
		local lead = img and img:FindFirstChild("Lead")
		if lead then lead.Visible = votingEnabled and best == i end
		local count = btn:FindFirstChild("VoteCount")
		if count and count.Text ~= tostring(n) then
			count.Text = tostring(n)
			local s = count:FindFirstChild("PopScale") or Instance.new("UIScale")
			s.Name = "PopScale"
			s.Scale = 1.4
			s.Parent = count
			tw(s, 0.3, {Scale = 1}, Enum.EasingStyle.Back)
		end
	end
end

local timerMax = nil
local function updateTimerBar(text)
	if not TimerFill then return end
	local n = tonumber(string.match(tostring(text), "%((%d+)s%)"))
	if not n then return end
	if not timerMax or n > timerMax then timerMax = math.max(n, 1) end
	tw(TimerFill, 0.95, {Size = UDim2.fromScale(math.clamp((n - 1) / timerMax, 0, 1), 1)}, Enum.EasingStyle.Linear)
	TimerFill.BackgroundColor3 = n <= 5 and Color3.fromRGB(255, 90, 90) or ICE
end

local function clearReveal()
	local r = reveal
	reveal = nil
	if not r then return end
	if r.Conn then r.Conn:Disconnect() end
	for i = #r.Undo, 1, -1 do
		local u = r.Undo[i]
		local inst, prop, value = u[1], u[2], u[3]
		pcall(function() inst[prop] = value end)
	end
	for _, inst in ipairs(r.Made) do inst:Destroy() end
end

local function remember(r, inst, prop)
	table.insert(r.Undo, {inst, prop, inst[prop]})
end

local function playRevealSound(name, volume, speed)
	local src = SoundService:FindFirstChild(name, true)
	if src and src:IsA("Sound") then
		local s = src:Clone()
		if volume then s.Volume = volume end
		s.PlaybackSpeed = speed or 1
		s.Parent = SoundService
		s:Play()
		task.delay(4, function() s:Destroy() end)
	end
end

local function made(r, inst)
	table.insert(r.Made, inst)
	return inst
end

-- Hop schedule: n hops whose gaps grow (fast blur -> slow crawl), ending on
-- the winner. Starts on a map so the LAST hop is exactly the winner.
local function rouletteSteps(count, winIndex)
	local hops = count * 3 + 1 -- three full laps then the winner
	local first = ((winIndex - 1 - (hops - 1)) % count) + 1
	local steps = {}
	for k = 0, hops - 1 do
		local t = k / math.max(hops - 1, 1)
		table.insert(steps, {Index = ((first - 1 + k) % count) + 1, Gap = 0.045 + 0.2 * t * t})
	end
	return steps
end

local function lockIn(r, winIndex, low)
	local winBtn = buttons[winIndex]
	local img = mapImage(winIndex)

	-- losers shrink back and fade out
	for i, btn in ipairs(buttons) do
		local scale = btn:FindFirstChild("RevealScale")
		if i == winIndex then
			scale.Scale = 0.9
			tw(scale, 0.55, {Scale = 1.16}, Enum.EasingStyle.Back)
		else
			tw(scale, 0.45, {Scale = 0.8}, Enum.EasingStyle.Quad)
			for _, d in ipairs(btn:GetDescendants()) do
				if d:IsA("ImageLabel") then
					remember(r, d, "ImageTransparency")
					tw(d, 0.45, {ImageTransparency = 0.85})
				elseif d:IsA("TextLabel") then
					remember(r, d, "TextTransparency")
					tw(d, 0.45, {TextTransparency = 0.8})
				end
			end
		end
	end

	-- winner sits above its own effects
	remember(r, img, "ZIndex")
	img.ZIndex = 3
	local nameLabel = winBtn:FindFirstChild("TextLabel")
	if nameLabel then
		remember(r, nameLabel, "ZIndex")
		nameLabel.ZIndex = 4
	end

	-- screen punch
	remember(r, MainFrame, "Position")
	local home = MainFrame.Position
	task.spawn(function()
		for k = 1, 6 do
			if reveal ~= r then return end
			local m = (7 - k) * 1.6
			MainFrame.Position = home + UDim2.fromOffset(math.random(-10, 10) / 10 * m, math.random(-10, 10) / 10 * m)
			task.wait(0.03)
		end
		if reveal == r then MainFrame.Position = home end
	end)

	-- white-gold flash
	local flash = made(r, VoteTemplates.RevealFlash:Clone())
	flash.Visible = true
	flash.Parent = MainFrame
	tw(flash, 0.5, {BackgroundTransparency = 1})

	playRevealSound("Map_Select", nil, 0.9)
	playRevealSound("ImpactSmall", nil, 0.8)

	-- shockwave ring from the winner
	local ring = made(r, VoteTemplates.Shockwave:Clone())
	ring.Visible = true
	ring.Parent = img
	local ringStroke = ring:FindFirstChildOfClass("UIStroke")
	tw(ring, 0.6, {Size = UDim2.fromScale(2.2, 2.2)}, Enum.EasingStyle.Quart)
	if ringStroke then tw(ringStroke, 0.6, {Transparency = 1, Thickness = 1}) end

	-- gold frame with a light running around it
	local stroke = made(r, VoteTemplates.WinnerStroke:Clone())
	local strokeThickness = stroke.Thickness
	stroke.Thickness = 0
	stroke.Enabled = true
	stroke.Parent = img
	tw(stroke, 0.35, {Thickness = strokeThickness})
	local shine = stroke:FindFirstChildOfClass("UIGradient") or Instance.new("UIGradient", stroke)

	local rays
	if not low then
		-- icy/gold sunburst behind the winning map
		rays = made(r, VoteTemplates.RevealRays:Clone())
		rays.Visible = true
		rays.ZIndex = 2
		for _, ray in ipairs(rays:GetChildren()) do
			if ray:IsA("GuiObject") then ray.ZIndex = 2 end
		end
		local raySize = rays.Size
		rays.Size = UDim2.fromScale(0.2, 0.2)
		rays.Parent = winBtn
		tw(rays, 0.55, {Size = raySize}, Enum.EasingStyle.Back)

		-- spark burst flying out of the winner
		local centre = img.AbsolutePosition + img.AbsoluteSize / 2 - MainFrame.AbsolutePosition
		local reach = math.max(img.AbsoluteSize.X, img.AbsoluteSize.Y)
		for k = 1, 14 do
			local spark = made(r, VoteTemplates.Spark:Clone())
			spark.Visible = true
			spark.BackgroundColor3 = (k % 3 == 0) and GOLD or ((k % 3 == 1) and ICE or Color3.new(1, 1, 1))
			spark.Position = UDim2.fromOffset(centre.X, centre.Y)
			spark.Parent = MainFrame
			local ang = (k / 14) * math.pi * 2 + math.random() * 0.4
			local dist = reach * (0.55 + math.random() * 0.45)
			local goal = centre + Vector2.new(math.cos(ang), math.sin(ang)) * dist
			tw(spark, 0.7 + math.random() * 0.3, {
				Position = UDim2.fromOffset(goal.X, goal.Y),
				Rotation = spark.Rotation + math.random(-180, 180),
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(3, 3),
			}, Enum.EasingStyle.Quart)
		end
	end

	-- diagonal light sweep across the picture
	local sweep = made(r, VoteTemplates.RevealSweep:Clone())
	sweep.ZIndex = img.ZIndex + 1
	sweep.Visible = true
	local corner = img:FindFirstChildOfClass("UICorner")
	if corner then corner:Clone().Parent = sweep end
	local grad = sweep:FindFirstChildOfClass("UIGradient") or Instance.new("UIGradient", sweep)
	grad.Offset = Vector2.new(-1, 0)
	sweep.Parent = img
	tw(grad, 0.7, {Offset = Vector2.new(1, 0)}, Enum.EasingStyle.Sine)

	-- "MAP SELECTED" stamp slams in
	local stamp = made(r, VoteTemplates.RevealStamp:Clone())
	local stampBgAlpha = stamp.BackgroundTransparency
	stamp.BackgroundTransparency = 1
	stamp.TextTransparency = 1
	stamp.ZIndex = img.ZIndex + 3
	stamp.Visible = true
	local stampScale = stamp:FindFirstChildOfClass("UIScale") or Instance.new("UIScale", stamp)
	stampScale.Scale = 2.2
	stamp.Parent = img
	task.delay(0.3, function()
		if reveal ~= r then return end
		tw(stamp, 0.18, {BackgroundTransparency = stampBgAlpha, TextTransparency = 0})
		tw(stampScale, 0.35, {Scale = 1}, Enum.EasingStyle.Back)
		playRevealSound("ImpactSmall", nil, 1.1)
	end)

	-- the timer line becomes the headline
	remember(r, TimerLabel, "Text")
	remember(r, TimerLabel, "TextColor3")
	TimerLabel.Text = "NEXT MAP: " .. string.upper(nameLabel and nameLabel.Text ~= "" and nameLabel.Text or tostring(currentPool[winIndex]))
	TimerLabel.TextColor3 = GOLD

	-- one loop drives the running light and the sunburst spin
	r.Conn = RunService.RenderStepped:Connect(function(dt)
		shine.Rotation = (shine.Rotation + dt * 220) % 360
		if rays then rays.Rotation = (rays.Rotation + dt * 25) % 360 end
	end)
end

local function playWinnerReveal(winnerName)
	clearReveal()
	local winIndex
	for i, name in ipairs(currentPool) do
		if name == winnerName then winIndex = i end
	end
	if not winIndex or not buttons[winIndex] then return false end
	local r = {Undo = {}, Made = {}}
	reveal = r
	local low = Player:GetAttribute("LowGraphics") == true

	for _, btn in ipairs(buttons) do
		local scale = made(r, Instance.new("UIScale"))
		scale.Name = "RevealScale"
		scale.Parent = btn
	end

	remember(r, TimerLabel, "Text")
	TimerLabel.Text = "SELECTING MAP..."

	task.spawn(function()
		-- 1. roulette (skipped when only one map is on the board)
		if #buttons > 1 then
			local highlight = made(r, VoteTemplates.RouletteHighlight:Clone())
			highlight.Visible = true
			for _, step in ipairs(rouletteSteps(#buttons, winIndex)) do
				if reveal ~= r then return end
				local img = mapImage(step.Index)
				highlight.Parent = img
				local s = buttons[step.Index]:FindFirstChild("RevealScale")
				if s then
					s.Scale = 1.06
					tw(s, step.Gap * 0.9, {Scale = 1})
				end
				AdditionalSFX.PlayLocal("UI_Click", 1.2 - step.Gap * 1.5, 1.4)
				task.wait(step.Gap)
			end
			highlight:Destroy()
		end
		if reveal ~= r then return end
		-- 2 + 3. lock in the winner
		lockIn(r, winIndex, low)
	end)
	return true
end

-- fades the whole vote screen out, then puts every value back for next time
local function fadeOutVoteScreen()
	local r = reveal
	if not r then return end
	for _, d in ipairs(MainFrame:GetDescendants()) do
		if d:IsA("TextLabel") or d:IsA("TextButton") then
			remember(r, d, "TextTransparency")
			tw(d, 0.25, {TextTransparency = 1})
		elseif d:IsA("ImageLabel") then
			remember(r, d, "ImageTransparency")
			tw(d, 0.25, {ImageTransparency = 1})
		end
	end
end

local RemoteEvents = ReplicatedStorage:FindFirstChild("RemoteEvents")
local UpdateTimer = RemoteEvents and RemoteEvents:FindFirstChild("UpdateVoteTimer")
if not UpdateTimer then return end
UpdateTimer.OnClientEvent:Connect(function(data, extra)
	if data == "SETUP_MAPS" then
		clearReveal()
		resetVisuals()
		currentPool = typeof(extra) == "table" and extra or {}
		local wasOpen = ScreenGui.Enabled and votingEnabled
		votingEnabled = true
		votingClosed = false
		currentVoteSlot = nil
		timerMax = nil
		if TimerFill then TimerFill.Size = UDim2.fromScale(1, 1) end
		clearAllVoterAvatars()
		ScreenGui.Enabled = true
		if not wasOpen then playEntrance() end
		startSnow()
		disableNonExemptGuis()
		startMapVoteWatcher()
		for i, name in ipairs(extra) do
			if buttons[i] then
				buttons[i].Text = name
				local img = buttons[i]:FindFirstChild("ImageLabel")
				if img then
					local imageId = ImageDictionary[name]
					if imageId then
						img.Image = imageId
					end
				end
				local v = buttons[i]:FindFirstChild("VoteCount")
				if v then v.Text = "0" end
				buttons[i].TextLabel.Text = string.upper(tostring(name))
			end
		end
		updateVoteBars(currentPool, {})
	elseif data == "VOTE_UPDATE" then
		if typeof(extra) ~= "table" or typeof(extra.pool) ~= "table" then return end
		updateVoteBars(extra.pool, typeof(extra.tally) == "table" and extra.tally or {})
		reconcileVoterAvatars(extra.pool, extra.voters)
	elseif data == "VOTING_CLOSED" then
		votingEnabled = false
		currentVoteSlot = nil
		clearAllVoterAvatars()
		for _, btn in ipairs(buttons) do
			local lead = btn:FindFirstChild("ImageLabel") and btn.ImageLabel:FindFirstChild("Lead")
			if lead then lead.Visible = false end
		end
		if TimerBar then TimerBar.Visible = false end
		stopWatchers()
		local revealing = typeof(extra) == "string" and ScreenGui.Enabled and playWinnerReveal(extra)
		task.spawn(function()
			if revealing then
				task.wait(REVEAL_TIME)
				if not votingClosed then return end -- a new vote already started
				fadeOutVoteScreen()
				task.wait(0.27)
				if not votingClosed then return end
				ScreenGui.Enabled = false
			end
			if not votingClosed then return end
			ScreenGui.Enabled = false
			clearReveal()
			resetVisuals()
			stopSnow()
			if TimerBar then TimerBar.Visible = true end
			-- the HUD comes back once the gamemode vote (which follows) is over
			local t0 = os.clock()
			task.wait(0.8)
			local function busy(name)
				local g = PlayerGui and PlayerGui:FindFirstChild(name)
				return g ~= nil and g.Enabled
			end
			while (busy("ModeVoteGui") or busy("MapIntroGui")) and os.clock() - t0 < 40 do task.wait(0.25) end
			if votingClosed then GuiSuppress.Release("MapVote") end
		end)
	elseif votingEnabled then
		-- other round texts (match time, loading...) don't belong on the board
		TimerLabel.Text = tostring(data)
		updateTimerBar(data)
	end
end)