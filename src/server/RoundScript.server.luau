game:GetService("Players").CharacterAutoLoads = false

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local MapsFolder = ReplicatedStorage:WaitForChild("Maps")
local RemoteEvents = ReplicatedStorage:WaitForChild("RemoteEvents")
local WeaponsFolder = ReplicatedStorage:WaitForChild("Weapons")
local SniperShopFolder = ReplicatedStorage:WaitForChild("AvailableSnipersToBePurchased")
local ValuesFolder = ReplicatedStorage:WaitForChild("Values")
local MatchStartedValue = ValuesFolder:WaitForChild("MatchStarted")
local MapManager = require(ReplicatedStorage.ModuleScripts:WaitForChild("MapManager"))
local SpawnManager = require(ReplicatedStorage.ModuleScripts:WaitForChild("SpawnManager"))
local VictoryScene = require(ReplicatedStorage.ModuleScripts:WaitForChild("VictoryScene"))
local Transition = require(ReplicatedStorage.ModuleScripts.Transition)
local UpdateTimer = RemoteEvents:WaitForChild("UpdateVoteTimer")
local PlayAdditionalSound = RemoteEvents:WaitForChild("PlayAdditionalSound")
local AwardNotification = RemoteEvents:WaitForChild("AwardNotification")
local LevelSystem = require(ReplicatedStorage.ModuleScripts:WaitForChild("LevelSystem"))
local RewardBonus = require(ReplicatedStorage.ModuleScripts:WaitForChild("RewardBonus"))
local KillReplayService = require(game:GetService("ServerScriptService"):WaitForChild("Services"):WaitForChild("KillReplayService"))
local BattlePassService = require(game:GetService("ServerScriptService"):WaitForChild("Services"):WaitForChild("BattlePassService"))
local BattlePassConfig = require(ReplicatedStorage.ModuleScripts:WaitForChild("BattlePassConfig"))
local ProgressionService = require(game:GetService("ServerScriptService"):WaitForChild("Services"):WaitForChild("ProgressionService"))

-- End-of-match placement rewards (base values, scaled by the Cash Multiplier pass)
local PLACEMENT_REWARDS = {
	{Cash = 150, XP = 300, Label = "1st place"},
	{Cash = 100, XP = 200, Label = "2nd place"},
	{Cash = 50, XP = 100, Label = "3rd place"},
}
local PARTICIPATION_REWARD = {Cash = 20, XP = 50}

local function grantMatchReward(player, cash, xp, label)
	local total = RewardBonus.GiveCash(player, cash)
	if total <= 0 then return 0 end
	pcall(LevelSystem.GrantXP, player, xp)
	AwardNotification:FireClient(player, label .. "! +" .. total .. " Cash, +" .. xp .. " XP")
	return total
end

-- Progress snapshot at match start, so the victory scene can show what each
-- player earned during the whole match (cash, level XP, battle pass XP).
local matchRoundId = 0
local function readProgress(p)
	local stats = p:FindFirstChild("StorageFolder")
	local cash = stats and stats:FindFirstChild("Cash")
	local level = stats and stats:FindFirstChild("Level")
	local xp = p:FindFirstChild("XP")
	local bp = p:FindFirstChild("BattlePass")
	local bpxp = bp and bp:FindFirstChild("XP")
	return cash and cash.Value or 0, level and level.Value or 1, xp and xp.Value or 0, bpxp and bpxp.Value or 0
end
local function snapshotProgress(p)
	local cash, level, xp, bpxp = readProgress(p)
	p:SetAttribute("MatchSnap", matchRoundId)
	p:SetAttribute("SnapCash", cash)
	p:SetAttribute("SnapLevel", level)
	p:SetAttribute("SnapXP", xp)
	p:SetAttribute("SnapBPXP", bpxp)
end

-- Round-over freeze frame: everyone in the match stops dead for a beat,
-- clients flash/desaturate and slam "ROUND OVER" before the results.
local VictoryTimeline = require(ReplicatedStorage.ModuleScripts:WaitForChild("VictoryTimeline"))
local RoundOverEvent = RemoteEvents:FindFirstChild("RoundOver")
if not RoundOverEvent then
	RoundOverEvent = Instance.new("RemoteEvent")
	RoundOverEvent.Name = "RoundOver"
	RoundOverEvent.Parent = RemoteEvents
end
local function runRoundOverFreeze(botsFolder)
	local freezeTime = VictoryTimeline.FreezeTime
	ValuesFolder:SetAttribute("RoundFrozen", true)
	local anchored = {}
	local function freezeChar(char)
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if root and hum and hum.Health > 0 and not root.Anchored then
			root.Anchored = true
			table.insert(anchored, root)
		end
	end
	for _, p in ipairs(Players:GetPlayers()) do
		local inMatch = p:FindFirstChild("InMatch")
		if inMatch and inMatch.Value == true then
			freezeChar(p.Character)
		end
	end
	for _, bot in ipairs(botsFolder:GetChildren()) do
		freezeChar(bot)
	end
	RoundOverEvent:FireAllClients(freezeTime)
	UpdateTimer:FireAllClients("ROUND OVER")
	task.wait(freezeTime)
	for _, root in ipairs(anchored) do
		if root.Parent then
			root.Anchored = false
		end
	end
	ValuesFolder:SetAttribute("RoundFrozen", nil)
end

-- Limited-time modes (Headshots Only / Speed Demon / Juggernaut) + map intro
local ProgressionConfig = require(ReplicatedStorage.ModuleScripts:WaitForChild("ProgressionConfig"))
local MapIntroEvent = RemoteEvents:WaitForChild("MapIntro")
local ProgressionEvent = RemoteEvents:WaitForChild("ProgressionEvent")
local roundCounter = 0
local lastMode = nil
local modeToken = 0

local function pickMode()
	roundCounter += 1
	if roundCounter % ProgressionConfig.ModeEvery() ~= 0 then return nil end
	local options = {}
	for _, id in ipairs(ProgressionConfig.ModeOrder) do
		if id ~= lastMode then table.insert(options, id) end
	end
	if #options == 0 then
		options = table.clone(ProgressionConfig.ModeOrder)
	end
	if #options == 0 then return nil end
	local mode = options[math.random(#options)]
	lastMode = mode
	return mode
end

-- Cheap bounding box (samples every 4th part, ignores huge boundary parts)
local function mapBounds(map)
	local minV, maxV
	local count = 0
	for _, d in ipairs(map:GetDescendants()) do
		if d:IsA("BasePart") and d.Size.Magnitude < 500 then
			count += 1
			if count % 4 == 1 then
				local p = d.Position
				minV = minV and minV:Min(p) or p
				maxV = maxV and maxV:Max(p) or p
			end
		end
	end
	if not minV then return nil, nil end
	return (minV + maxV) / 2, maxV - minV
end

local function liveCharacters()
	local list = {}
	for _, p in ipairs(Players:GetPlayers()) do
		local inMatch = p:FindFirstChild("InMatch")
		local char = p.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if inMatch and inMatch.Value and hum and hum.Health > 0 then
			table.insert(list, {Char = char, Player = p, Name = p.DisplayName})
		end
	end
	return list
end

local function makeJuggernaut(entry)
	local hum = entry.Char:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return false end
	local def = ProgressionConfig.Modes.Juggernaut
	hum.MaxHealth = def.Health
	hum.Health = def.Health
	entry.Char:SetAttribute("Juggernaut", true)
	local aura = Instance.new("Highlight")
	aura.Name = "JuggernautAura"
	aura.FillColor = Color3.fromRGB(255, 40, 40)
	aura.FillTransparency = 0.75
	aura.OutlineColor = Color3.fromRGB(255, 90, 90)
	aura.DepthMode = Enum.HighlightDepthMode.Occluded
	aura.Parent = entry.Char
	ProgressionEvent:FireAllClients("JuggernautChosen", entry.Player, entry.Name, def.BountyCash)
	return true
end

-- Keeps one Juggernaut alive during the round (a new one 8s after a takedown)
-- isActive / botsFolder are passed in: they are declared further down this script
local function juggernautLoop(token, isActive, botsFolder)
	task.wait(10)
	while isActive() and modeToken == token do
		local alive = false
		local function check(char)
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if char and char:GetAttribute("Juggernaut") and hum and hum.Health > 0 then alive = true end
		end
		for _, p in ipairs(Players:GetPlayers()) do check(p.Character) end
		for _, b in ipairs(botsFolder:GetChildren()) do check(b) end
		if not alive then
			local candidates = liveCharacters()
			if #candidates == 0 then
				for _, b in ipairs(botsFolder:GetChildren()) do
					local hum = b:FindFirstChildOfClass("Humanoid")
					if hum and hum.Health > 0 then
						table.insert(candidates, {Char = b, Player = nil, Name = b.Name})
					end
				end
			end
			if #candidates > 0 then
				makeJuggernaut(candidates[math.random(#candidates)])
			end
		end
		task.wait(alive and 2 or 8)
	end
end

local VoteEvent = RemoteEvents:WaitForChild("VoteMap")
local SpawnInEvent = RemoteEvents:WaitForChild("SpawnIn")
local SpawnInFailedEvent = RemoteEvents:WaitForChild("SpawnInFailed")
local SoundRemoteEvent = RemoteEvents:WaitForChild("SoundRemoteEvent")
local victorySceneActive = false
local VictorySceneActive = ValuesFolder:WaitForChild("VictorySceneActive")

local Round_Time = 300 -- 5 minutes (so the "5Minutes" round dialogue plays)
local VOTE_TIME = 10
local RESULTS_TIME = 10 -- "CONTINUING GAME" break after the victory scene (change loadouts)
local LOAD_TIME = 7 -- long enough for the map intro cinematic + Atlas

local currentMap = nil
local isRoundActive = false
local isVotingActive = false

local currentMapPool = {}
local votes = {}
local voters = {}
local playerVotes = {}
local Timer_Sounds = {
	[300] = "5Minutes",
	[180] = "3MinutesRemaining",
	[60] = "1Minute",
	[30] = "30SecondsLeft",
	[10] = "CountDown",
}

local LobbySpawn = workspace:WaitForChild("Lobby"):WaitForChild("LobbySpawn")
local BotsFolder = workspace:WaitForChild("Bots")

local function SetPlayerGuiEnabled(guiName, enabled)
	for _, player in ipairs(Players:GetPlayers()) do
		local playerGui = player:FindFirstChild("PlayerGui")
		local gui = playerGui and playerGui:FindFirstChild(guiName)
		if gui then
			gui.Enabled = enabled
		end
	end
end

-- Enable the MainMenu only for players who are NOT inside the Boundary Part
-- (training zone). The InTrainingZone attribute is the server-side source of
-- truth set by Workspace.Lobby.Boundary.Boundary.
local function EnableMainMenuOutsideBoundary()
	for _, player in ipairs(Players:GetPlayers()) do
		if player:GetAttribute("InTrainingZone") == true then
			continue
		end
		local playerGui = player:FindFirstChild("PlayerGui")
		local gui = playerGui and playerGui:FindFirstChild("MainMenu")
		if gui then
			gui.Enabled = true
		end
	end
end

local function ResetRoundKills()
	for _, player in ipairs(Players:GetPlayers()) do
		local stats = player:FindFirstChild("StorageFolder")
		local killsVal = stats and stats:FindFirstChild("Kills")
		if killsVal then
			killsVal.Value = 0
		end
	end
end


local function TeleportAllToLobby()
	for _, player in ipairs(Players:GetPlayers()) do
		-- Never yield here (CharacterAdded:Wait() could stall the whole round loop)
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local rootPart = character and character:FindFirstChild("HumanoidRootPart")
		local isAlive = humanoid ~= nil and rootPart ~= nil and humanoid.Health > 0
		if not isAlive then
			character = nil -- dead / incomplete characters get a fresh lobby respawn below
		end

		-- Set InMatch false regardless of character state
		local inMatch = player:FindFirstChild("InMatch")
		if inMatch then
			inMatch.Value = false
		end

		if character then
			-- Player is alive — instant teleport (no LoadCharacterAsync needed)
			for _, item in ipairs(character:GetChildren()) do
				if item:IsA("Tool") then
					item:Destroy()
				end
			end

			local backpack = player:FindFirstChild("Backpack")
			if backpack then
				backpack:ClearAllChildren()
			end

			for _, child in ipairs(character:GetChildren()) do
				if child:IsA("ForceField") or child.Name == "SafezoneBubble" then
					child:Destroy()
				end
			end

			humanoid.Health = humanoid.MaxHealth

			character:PivotTo(LobbySpawn.CFrame * CFrame.new(0, 3.5, 0))
			rootPart.AssemblyLinearVelocity = Vector3.zero
			rootPart.AssemblyAngularVelocity = Vector3.zero
		else
			-- Player is dead or has no character — respawn at lobby (async, non-blocking)
			task.spawn(function()
				local success, err = pcall(function()
					player:LoadCharacterAsync()
					local newChar = player.Character
					if newChar then
						local newRoot = newChar:FindFirstChild("HumanoidRootPart")
						if newRoot then
							newChar:PivotTo(LobbySpawn.CFrame * CFrame.new(0, 3.5, 0))
							newRoot.AssemblyLinearVelocity = Vector3.zero
							newRoot.AssemblyAngularVelocity = Vector3.zero
						end
					end
				end)
				if not success then
					warn("[RoundScript] Failed to respawn " .. player.Name .. ": " .. tostring(err))
				end
			end)
		end
	end
end



-- After the victory scene: every player gets a completely fresh character in
-- the lobby (no leftover sniper, third-person gun model, ragdoll or effects).
-- Waits (max 6s) for the respawns so follow-up steps see the new characters.
local function RespawnAllInLobby()
	local pending = 0
	for _, player in ipairs(Players:GetPlayers()) do
		pending += 1
		task.spawn(function()
			local inMatch = player:FindFirstChild("InMatch")
			if inMatch then inMatch.Value = false end
			local backpack = player:FindFirstChild("Backpack")
			if backpack then backpack:ClearAllChildren() end
			local ok, err = pcall(function()
				player:LoadCharacterAsync()
			end)
			if ok then
				local newChar = player.Character
				local root = newChar and newChar:FindFirstChild("HumanoidRootPart")
				if root then
					newChar:PivotTo(LobbySpawn.CFrame * CFrame.new(math.random(-40, 40) / 10, 3.5, math.random(-40, 40) / 10))
					root.AssemblyLinearVelocity = Vector3.zero
				end
			elseif player.Parent then
				warn("[RoundScript] post-victory respawn failed for " .. player.Name .. ": " .. tostring(err))
			end
			pending -= 1
		end)
	end
	local deadline = os.clock() + 6
	while pending > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end

local function CleanUpMap()
	if victorySceneActive then
		return
	end

	if currentMap then
		MapManager.ClearMapAttribute(currentMap)
		currentMap:Destroy()
		currentMap = nil
	end

	for _, bot in ipairs(BotsFolder:GetChildren()) do
		bot:Destroy()
	end

	SpawnManager.SetState(nil, false)
	ResetRoundKills()
end


local function GetWinners()
	local participants = {}

	for _, p in ipairs(Players:GetPlayers()) do
		local stats = p:FindFirstChild("StorageFolder")
		local killsVal = stats and stats:FindFirstChild("Kills")
		table.insert(participants, {
			Name = p.Name,
			DisplayName = p.DisplayName,
			Kills = killsVal and killsVal.Value or 0,
		})
	end

	for _, botChar in ipairs(BotsFolder:GetChildren()) do
		local storage = botChar:FindFirstChild("StorageFolder")
		local killsVal = storage and storage:FindFirstChild("Kills")
		table.insert(participants, {
			Name = botChar.Name,
			DisplayName = botChar.Name,
			Kills = killsVal and killsVal.Value or 0,
		})
	end

	table.sort(participants, function(a, b)
		return a.Kills > b.Kills
	end)

	local winners = {}
	for i = 1, 3 do
		if participants[i] then
			table.insert(winners, {Name = participants[i].Name, DisplayName = participants[i].DisplayName, Kills = participants[i].Kills})
		else
			table.insert(winners, {Name = "N/A", DisplayName = "N/A", Kills = 0})
		end
	end
	return winners
end

local function RefreshMapPool()
	currentMapPool = {}
	votes = {}
	voters = {}
	playerVotes = {}

	local availableMaps = {}
	for _, mapTemplate in ipairs(MapsFolder:GetChildren()) do
		if mapTemplate:IsA("Folder") or mapTemplate:IsA("Model") then
			table.insert(availableMaps, mapTemplate.Name)
		end
	end

	if #availableMaps == 0 then
		warn("CRITICAL: No maps detected inside ReplicatedStorage.Maps folder!")
		return
	end

	local selectionCount = math.min(3, #availableMaps)
	for _ = 1, selectionCount do
		local randomIndex = math.random(1, #availableMaps)
		local selectedName = table.remove(availableMaps, randomIndex)

		table.insert(currentMapPool, selectedName)
		votes[selectedName] = 0
		voters[selectedName] = {}
	end

	UpdateTimer:FireAllClients("SETUP_MAPS", currentMapPool)
end

---------------------------------------------------------------- gamemode vote (right after the map vote)
-- 4 choices: three modes in random order + "None" (classic) always last.
-- Most votes wins; ties (and a vote nobody voted in) are broken at random.
local ModeVoteEvent = RemoteEvents:WaitForChild("VoteMode")
local MODE_VOTE_TIME = 10
local NO_MODE = "None"
local modeVote = nil -- {Options, Tally, Voters, Choice = {[userIdString] = {Option, Power}}, EndsAt, Map}

local function modeVotePower(player)
	local gamePasses = player:FindFirstChild("GamePasses")
	local votesPass = gamePasses and gamePasses:FindFirstChild("Votes")
	local v = votesPass and votesPass.Value
	return (typeof(v) == "number" and v >= 1) and v or 1
end

local function broadcastModeTally()
	local mv = modeVote
	if mv then
		ModeVoteEvent:FireAllClients("UPDATE", {Tally = mv.Tally, Voters = mv.Voters})
	end
end

local function runModeVote(mapLabel)
	local pool = table.clone(ProgressionConfig.ModeOrder)
	for i = #pool, 2, -1 do
		local j = math.random(i)
		pool[i], pool[j] = pool[j], pool[i]
	end
	local options = {}
	for i = 1, math.min(3, #pool) do
		options[i] = pool[i]
	end
	table.insert(options, NO_MODE)
	local tally, voters = {}, {}
	for _, o in ipairs(options) do
		tally[o] = 0
		voters[o] = {}
	end
	modeVote = {Options = options, Tally = tally, Voters = voters, Choice = {}, EndsAt = os.clock() + MODE_VOTE_TIME, Map = mapLabel}
	ModeVoteEvent:FireAllClients("SETUP", {Options = options, Duration = MODE_VOTE_TIME, Map = mapLabel})
	for i = MODE_VOTE_TIME, 1, -1 do
		ModeVoteEvent:FireAllClients("TIME", i)
		task.wait(1)
	end
	local best, tied = -1, {}
	for _, o in ipairs(options) do
		local n = tally[o]
		if n > best then
			best, tied = n, {o}
		elseif n == best then
			table.insert(tied, o)
		end
	end
	local winner = tied[math.random(#tied)] or NO_MODE
	modeVote = nil
	ModeVoteEvent:FireAllClients("RESULT", winner)
	task.wait(2.4) -- let everyone see the result reveal
	return winner ~= NO_MODE and winner or nil
end

-- Voters[option][userId] = {u, v}: where on the card the player clicked
-- (0..1), so every client pins their avatar on that exact spot
local function cardSpot(u, v)
	if typeof(u) ~= "number" or typeof(v) ~= "number" or u ~= u or v ~= v then return true end
	return {math.clamp(u, 0.08, 0.92), math.clamp(v, 0.08, 0.92)}
end

ModeVoteEvent.OnServerEvent:Connect(function(player, index, u, v)
	local mv = modeVote
	if not mv or typeof(index) ~= "number" then return end
	local option = mv.Options[index]
	if not option then return end
	local key = tostring(player.UserId)
	local old = mv.Choice[key]
	if old and old.Option == option then
		-- same card, new spot: just move the avatar (throttled)
		local now = os.clock()
		if now - (old.MovedAt or 0) < 0.15 then return end
		old.MovedAt = now
		mv.Voters[option][key] = cardSpot(u, v)
		broadcastModeTally()
		return
	end
	if old then
		mv.Tally[old.Option] = math.max(0, mv.Tally[old.Option] - old.Power)
		mv.Voters[old.Option][key] = nil
	end
	local power = modeVotePower(player)
	mv.Choice[key] = {Option = option, Power = power}
	mv.Tally[option] += power
	mv.Voters[option][key] = cardSpot(u, v)
	broadcastModeTally()
end)

Players.PlayerRemoving:Connect(function(player)
	local mv = modeVote
	if not mv then return end
	local key = tostring(player.UserId)
	local old = mv.Choice[key]
	if old then
		mv.Tally[old.Option] = math.max(0, mv.Tally[old.Option] - old.Power)
		mv.Voters[old.Option][key] = nil
		mv.Choice[key] = nil
		broadcastModeTally()
	end
end)

-- Joining mid-vote still lets you vote
Players.PlayerAdded:Connect(function(player)
	task.wait(3)
	-- Joined during the map vote: give them the vote screen + current tally
	if isVotingActive and player.Parent and #currentMapPool > 0 then
		UpdateTimer:FireClient(player, "SETUP_MAPS", currentMapPool)
		UpdateTimer:FireClient(player, "VOTE_UPDATE", {pool = currentMapPool, tally = votes, voters = voters})
	end
	local mv = modeVote
	if mv and player.Parent then
		local left = math.floor(mv.EndsAt - os.clock())
		if left >= 2 then
			ModeVoteEvent:FireClient(player, "SETUP", {Options = mv.Options, Duration = left, Map = mv.Map})
			ModeVoteEvent:FireClient(player, "UPDATE", {Tally = mv.Tally, Voters = mv.Voters})
		end
	end
end)

local function RunRoundBody()
	-- Idle (no map clones, bots or timers) while the server is empty
	if #Players:GetPlayers() == 0 then
		Players.PlayerAdded:Wait()
		task.wait(2) -- let the first player's data and character load
	end
	-- Never carry a special mode over from an interrupted round
	ValuesFolder:SetAttribute("ActiveMode", nil)
	CleanUpMap()
	RefreshMapPool()
	if #currentMapPool == 0 then
		warn("No maps available — skipping round.")
		UpdateTimer:FireAllClients("NO MAPS AVAILABLE — WAITING...")
		task.wait(5)
		return
	end
	isVotingActive = true
	isRoundActive = false
	SpawnManager.SetState(currentMap, isRoundActive)

	SetPlayerGuiEnabled("MapVoteGui", true)
	for i = VOTE_TIME, 0, -1 do
		UpdateTimer:FireAllClients("VOTE FOR MAP (" .. i .. "s)")
		task.wait(1)
	end

	isVotingActive = false
	local winnerMapName = currentMapPool[1]
	local highestVotes = -1

	for mapName, count in pairs(votes) do
		if count > highestVotes then
			highestVotes = count
			winnerMapName = mapName
		end
	end

	-- clients play the winner reveal on the vote screen, then it closes
	UpdateTimer:FireAllClients("VOTING_CLOSED", winnerMapName)
	task.wait(3.6) -- MapVoteGui roulette + winner reveal (REVEAL_TIME 3.3 s)
	SetPlayerGuiEnabled("MapVoteGui", false)
	EnableMainMenuOutsideBoundary()
	SetPlayerGuiEnabled("PlayerCount",true)

	if not winnerMapName then
		warn("No winning map determined — skipping round.")
		UpdateTimer:FireAllClients("VOTE FAILED — RESTARTING...")
		task.wait(3)
		return
	end

	-- Gamemode vote (4 choices, the last is always "No gamemode")
	local voteMapLabel
	do
		local template = MapsFolder:FindFirstChild(winnerMapName)
		local number = tostring(winnerMapName):match("%d+")
		voteMapLabel = (template and template:GetAttribute("DisplayName")) or (number and ("MAP " .. number)) or string.upper(tostring(winnerMapName))
	end
	local okVote, votedMode = pcall(runModeVote, voteMapLabel)
	if not okVote then
		warn("[RoundScript] mode vote failed: " .. tostring(votedMode))
		votedMode = nil
		modeVote = nil
	end

	UpdateTimer:FireAllClients("LOADING WINNER: " .. winnerMapName)

	local targetTemplate = MapsFolder:FindFirstChild(winnerMapName)
	if targetTemplate then
		currentMap = targetTemplate:Clone()
		currentMap.Parent = workspace

		MapManager.SetMapAttribute(currentMap)

		if currentMap:IsA("Model") and not currentMap.PrimaryPart then
			local corePart = currentMap:FindFirstChildWhichIsA("BasePart", true)
			if corePart then
				currentMap.PrimaryPart = corePart
			end
		end
		SpawnManager.SetState(currentMap, isRoundActive)
	else
		warn("CRITICAL: Winner map instance missing: " .. tostring(winnerMapName))
	end
	
	-- Special mode for this round (if it's a mode round) + map intro flyover
	local activeMode = votedMode
	ValuesFolder:SetAttribute("ActiveMode", activeMode)
	if currentMap then
		local okBounds, center, size = pcall(mapBounds, currentMap)
		if okBounds and center then
			local number = tostring(winnerMapName):match("%d+")
			local displayName = currentMap:GetAttribute("DisplayName") or (number and ("MAP " .. number)) or string.upper(tostring(winnerMapName))
			MapIntroEvent:FireAllClients(displayName, center, size, activeMode, currentMap)
		end
	end

	-- Atlas announces the map + mode during the intro when those lines exist;
	-- otherwise fall back to the generic "Prepare for battle"
	local hasIntroVoice = false
	do
		local dialogues = game:GetService("SoundService"):FindFirstChild("RoundDialogues")
		local introFolder = dialogues and dialogues:FindFirstChild("MapIntro")
		local number = tostring(winnerMapName):match("%d+")
		local spoken = currentMap and currentMap:GetAttribute("DisplayName") or (number and ("MAP " .. number)) or tostring(winnerMapName)
		hasIntroVoice = introFolder ~= nil and introFolder:FindFirstChild("MapIntro_" .. string.gsub(string.upper(spoken), "%s+", "_")) ~= nil
	end
	if not hasIntroVoice then
		SoundRemoteEvent:FireAllClients("PrepareForBattle")
	end
	
	for i = LOAD_TIME, 0, -1 do
		UpdateTimer:FireAllClients("PREPARING MATCH IN: " .. i)
		if i == 5 then
			PlayAdditionalSound:FireAllClients("5_Seconds_Beep")
		end
		task.wait(1)
	end

	isRoundActive = true
	SpawnManager.SetState(currentMap, isRoundActive)


	MatchStartedValue.Value = true

	matchRoundId += 1
	modeToken += 1
	if activeMode == "Juggernaut" then
		task.spawn(juggernautLoop, modeToken, function() return isRoundActive end, BotsFolder)
	end
	for _, p in ipairs(Players:GetPlayers()) do
		snapshotProgress(p)
	end

	for i = Round_Time, 0, -1 do
		if not isRoundActive then
			break
		end
		-- Everyone left: end the match now instead of running it for nobody
		if #Players:GetPlayers() == 0 then
			break
		end

		local mins = math.floor(i / 60)
		local secs = i % 60
		UpdateTimer:FireAllClients(string.format("MATCH TIME: %02d:%02d", mins, secs))

		local cueSound = Timer_Sounds[i]
		if cueSound then
			SoundRemoteEvent:FireAllClients(cueSound)
		end

		task.wait(1)
	end
	
	isRoundActive = false
	SpawnManager.SetState(currentMap, isRoundActive)

	local okFreeze, freezeErr = pcall(runRoundOverFreeze, BotsFolder)
	if not okFreeze then
		ValuesFolder:SetAttribute("RoundFrozen", nil)
		warn("[RoundScript] Round-over freeze failed: " .. tostring(freezeErr))
	end
	-- Special mode ends with the round
	modeToken += 1
	ValuesFolder:SetAttribute("ActiveMode", nil)

	local participants = {}
	for _, p in ipairs(Players:GetPlayers()) do
		local stats = p:FindFirstChild("StorageFolder")
		local killsVal = stats and stats:FindFirstChild("Kills")
		local inMatch = p:FindFirstChild("InMatch")
		-- Skip AFK / lobby players who never took part in this match
		if not ((inMatch and inMatch.Value == true) or (killsVal and killsVal.Value > 0)) then
			continue
		end
		local equippedSniper = p:FindFirstChild("EquippedSniper")
		local sniperName = (equippedSniper and equippedSniper.Value ~= "") and equippedSniper.Value or "DefaultSniper"
		table.insert(participants, {
			Name = p.Name,
			DisplayName = p.DisplayName,
			Kills = killsVal and killsVal.Value or 0,
			IsBot = false,
			Player = p,
			SniperName = sniperName,
		})
	end
	for _, botChar in ipairs(BotsFolder:GetChildren()) do
		local storage = botChar:FindFirstChild("StorageFolder")
		local killsVal = storage and storage:FindFirstChild("Kills")
		local sniperName = botChar:GetAttribute("SniperName") or "DefaultSniper"
		table.insert(participants, {
			Name = botChar.Name,
			DisplayName = botChar.Name,
			Kills = killsVal and killsVal.Value or 0,
			IsBot = true,
			SniperName = sniperName,
		})
	end
	table.sort(participants, function(a, b)
		return a.Kills > b.Kills
	end)

	-- Set victory scene active BEFORE MatchStartedValue so DeathLocalscript
	-- sees VictorySceneActive = true and doesn't reset the camera prematurely
	victorySceneActive = true
	VictorySceneActive.Value = true
	MatchStartedValue.Value = false

	-- Set InMatch to false for all players during victory scene
	for _, p in ipairs(Players:GetPlayers()) do
		local inMatch = p:FindFirstChild("InMatch")
		if inMatch then
			inMatch.Value = false
		end
	end
	TeleportAllToLobby()
	
	for _, v in ipairs(Players:GetPlayers()) do
		local vpScreenGui = v:FindFirstChild("PlayerGui") and v.PlayerGui:FindFirstChild("ViewPortFrame")
		local viewPortFrame = vpScreenGui and vpScreenGui:FindFirstChild("ViewportFrame")
		if viewPortFrame then
			viewPortFrame.Visible = false
		end
	end

	-- Players who joined mid-match have no start snapshot: only show what they earn now
	for _, p in ipairs(Players:GetPlayers()) do
		if p:GetAttribute("MatchSnap") ~= matchRoundId then
			snapshotProgress(p)
		end
	end

	-- Placement rewards + win/lose voice lines for every real participant
	for rank, entry in ipairs(participants) do
		entry.Rank = rank
		if not entry.IsBot and entry.Player and entry.Player.Parent then
			local reward = PLACEMENT_REWARDS[rank]
			BattlePassService.AddXP(entry.Player, BattlePassConfig.MatchCompleteXP + (BattlePassConfig.PlacementXP[rank] or 0))
			if reward then
				grantMatchReward(entry.Player, reward.Cash, reward.XP, reward.Label)
			else
				grantMatchReward(entry.Player, PARTICIPATION_REWARD.Cash, PARTICIPATION_REWARD.XP, "Match complete")
			end
			SoundRemoteEvent:FireClient(entry.Player, rank == 1 and "Congratulations" or "LostTheMatch")
		end
	end

	-- Wins, titles and Winterfest candy canes
	local okProg, progErr = pcall(ProgressionService.OnMatchEnd, participants)
	if not okProg then
		warn("[RoundScript] progression match end failed: " .. tostring(progErr))
	end

	-- Best-kill replay plays on every client first, then the victory scene
	if currentMap then
		local okReplay, replayTime = pcall(KillReplayService.PlayForAll, currentMap.Name)
		if okReplay and replayTime and replayTime > 0 then
			task.wait(replayTime)
		elseif not okReplay then
			warn("[RoundScript] Kill replay failed: " .. tostring(replayTime))
		end
	end

	if currentMap then
		local ok, err = pcall(function()
			VictoryScene.ShowVictory(
				currentMap.Name,
				participants[1],
				participants[2],
				participants[3],
				participants
			)
		end)

		if not ok then
			warn("[VictoryScene] Error: " .. tostring(err))
		end
	end
	
	EnableMainMenuOutsideBoundary()
	SetPlayerGuiEnabled("PlayerCount",true)

	-- Final safety cleanup, after ShowVictory finishes.
	for _, bot in ipairs(BotsFolder:GetChildren()) do
		bot:Destroy()
	end

	if currentMap then
		MapManager.ClearMapAttribute(currentMap)
		currentMap:Destroy()
		currentMap = nil
	end

	SpawnManager.SetState(nil, false)

	victorySceneActive = false
	VictorySceneActive.Value = false

	-- Fresh characters for everyone (clears the weapon still held after the scene)
	local okRespawn, respawnErr = pcall(RespawnAllInLobby)
	if not okRespawn then
		warn("[RoundScript] RespawnAllInLobby failed: " .. tostring(respawnErr))
	end

	-- Add safezone bubbles to the top three real players.
	for i = 1, math.min(3, #participants) do
		local entry = participants[i]

		if entry and not entry.IsBot and entry.Player and entry.Player.Parent then
			local character = entry.Player.Character

			if character then
				SpawnManager.CreateSafezoneBubble(character)
			end
		end
	end
	
	EnableMainMenuOutsideBoundary()
	SetPlayerGuiEnabled("PlayerCount",true)
	
	-- Short break before the next map vote so everyone can change loadouts
	-- (ContinueCountdownClient shows a countdown panel for these messages)
	for i = RESULTS_TIME, 0, -1 do
		UpdateTimer:FireAllClients("CONTINUING GAME: " .. i)
		task.wait(1)
	end

end

local function StartGameLoop()
	while true do
		local ok, err = pcall(RunRoundBody)
		if not ok then
			warn("[RoundScript] Round errored, recovering: " .. tostring(err))
			-- Put the whole server back into a clean lobby state; every step is
			-- protected so one failure can't stop the rest of the recovery
			local function try(f) local okStep, stepErr = pcall(f) if not okStep then warn("[RoundScript] recovery step: " .. tostring(stepErr)) end end
			isRoundActive = false
			isVotingActive = false
			modeToken += 1
			modeVote = nil
			try(function() MatchStartedValue.Value = false end)
			try(function() ValuesFolder:SetAttribute("RoundFrozen", nil) end)
			try(function() ValuesFolder:SetAttribute("ActiveMode", nil) end)
			try(function() UpdateTimer:FireAllClients("VOTING_CLOSED") end)
			try(function() SetPlayerGuiEnabled("MapVoteGui", false) end)
			try(function()
				for _, bot in ipairs(BotsFolder:GetChildren()) do bot:Destroy() end
			end)
			try(function()
				if currentMap then
					MapManager.ClearMapAttribute(currentMap)
					currentMap:Destroy()
					currentMap = nil
				end
			end)
			try(function() SpawnManager.SetState(nil, false) end)
			try(function()
				for _, p in ipairs(Players:GetPlayers()) do
					local inMatch = p:FindFirstChild("InMatch")
					if inMatch then inMatch.Value = false end
				end
			end)
			try(function()
				VictorySceneActive.Value = false
				victorySceneActive = false
			end)
			try(RespawnAllInLobby)
			try(EnableMainMenuOutsideBoundary)
			task.wait(3)
		end
	end
end

task.spawn(StartGameLoop)
local lastMapVoteAt = setmetatable({}, {__mode = "k"})

-- Where on the map image the voter clicked (0..1 each axis), so every client
-- draws their marker on the same spot. Anything malformed -> no position.
local function voteSpot(u, v)
	if typeof(u) ~= "number" or typeof(v) ~= "number" or u ~= u or v ~= v then
		return true
	end
	return {math.floor(math.clamp(u, 0, 1) * 1000 + 0.5) / 1000, math.floor(math.clamp(v, 0, 1) * 1000 + 0.5) / 1000}
end

VoteEvent.OnServerEvent:Connect(function(player, mapIndex, u, v)
	if not isVotingActive then
		return
	end
	if typeof(mapIndex) ~= "number" then
		return
	end
	local mapName = currentMapPool[mapIndex]
	if not mapName then
		return
	end
	local now = os.clock()
	if now - (lastMapVoteAt[player] or 0) < 0.08 then
		return
	end
	lastMapVoteAt[player] = now
	local key = tostring(player.UserId)
	local gamePasses = player:FindFirstChild("GamePasses")
	local votesPass = gamePasses and gamePasses:FindFirstChild("Votes")
	local votePower = (votesPass and votesPass.Value) or 1
	local oldVote = playerVotes[player.UserId]
	if oldVote then
		if oldVote == mapName then
			-- Same map clicked again: just move the marker
			voters[mapName] = voters[mapName] or {}
			voters[mapName][key] = voteSpot(u, v)
			UpdateTimer:FireAllClients("VOTE_UPDATE", {pool = currentMapPool, tally = votes, voters = voters})
			return
		end
		votes[oldVote] = math.max(0, (votes[oldVote] or 0) - votePower)
		if voters[oldVote] then
			voters[oldVote][tostring(player.UserId)] = nil
		end
	end
	playerVotes[player.UserId] = mapName
	votes[mapName] = (votes[mapName] or 0) + votePower
	voters[mapName] = voters[mapName] or {}
	voters[mapName][key] = voteSpot(u, v)
	UpdateTimer:FireAllClients("VOTE_UPDATE", {pool = currentMapPool, tally = votes, voters = voters})
end)

Players.PlayerAdded:Connect(function(Player)
	local ok, err = pcall(function()
		Player:LoadCharacterAsync()
	end)
	if not ok then
		warn("[RoundScript] Initial spawn failed for " .. Player.Name .. ": " .. tostring(err))
		return
	end
	-- Only touch the JOINING player's GUIs; enabling MainMenu for everyone
	-- popped the menu up over players who were mid-match.
	local playerGui = Player:FindFirstChild("PlayerGui")
	if not playerGui then return end
	for _, guiName in ipairs({"MainMenu", "PlayerCount", "ViewPortFrame"}) do
		local gui = playerGui:FindFirstChild(guiName)
		if gui then
			gui.Enabled = true
		end
	end
end)

Players.PlayerRemoving:Connect(function(player)
	local oldVote = playerVotes[player.UserId]
	if oldVote and voters[oldVote] then
		voters[oldVote][tostring(player.UserId)] = nil
	end
	if oldVote and votes[oldVote] then
		local gamePasses = player:FindFirstChild("GamePasses")
		local votesPass = gamePasses and gamePasses:FindFirstChild("Votes")
		local votePower = (votesPass and votesPass.Value) or 1
		votes[oldVote] = math.max(0, votes[oldVote] - votePower)
	end
	playerVotes[player.UserId] = nil

	if isVotingActive then
		UpdateTimer:FireAllClients("VOTE_UPDATE", {pool = currentMapPool, tally = votes, voters = voters})
	end
end)

SpawnInEvent.OnServerEvent:Connect(function(player)
	local spawned, reason = SpawnManager.SpawnPlayer(player)
	-- Extra clicks while a spawn is in flight, or once already in, are ignored
	if not spawned and reason ~= "busy" and reason ~= "already" then
		warn(player.Name .. " failed to spawn.")
		-- Tell the client so it can restore the menu and let the player retry
		SpawnInFailedEvent:FireClient(player)
	end
end)