local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local WeaponsFolder = ReplicatedStorage:WaitForChild("Weapons")

local MapManager = require(ReplicatedStorage.ModuleScripts:WaitForChild("MapManager"))
local SpawnManager = {}

local state = {
	CurrentMap = nil,
	IsRoundActive = false,
}

function SpawnManager.SetState(currentMap, isRoundActive)
	state.CurrentMap = currentMap
	state.IsRoundActive = isRoundActive
end

function SpawnManager.equipSniperTool(player, lobby)
	local toolTemplate = lobby and WeaponsFolder:FindFirstChild("SniperForLobby") or WeaponsFolder:FindFirstChild("Sniper")
	if not toolTemplate then
		warn("Missing tool template")
		return
	end

	local tool = toolTemplate:Clone()
	local handle = Instance.new("Part")
	handle.Name = "Handle"
	handle.Size = Vector3.new(0.2, 0.2, 0.2)
	handle.Transparency = 1
	handle.Anchored = false
	handle.CanCollide = false
	handle.Massless = true
	handle.Parent = tool

	if not player.Character then
		tool:Destroy()
		return
	end
	local backpack = player:FindFirstChild("Backpack")
	if backpack then
		backpack:ClearAllChildren()
	end
	for _, item in ipairs(player.Character:GetChildren()) do
		if item:IsA("Tool") then
			item:Destroy()
		end
	end
	tool.Parent = player.Character
end

local function getSafeSpawnCFrame(spawnPart)
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = {}

	local origin = spawnPart.Position + Vector3.new(0, 20, 0)
	local result = workspace:Raycast(origin, Vector3.new(0, -100, 0), rayParams)

	if result then
		return CFrame.new(result.Position + Vector3.new(0, 3.5, 0)) * (spawnPart.CFrame - spawnPart.CFrame.Position)
	end
	return spawnPart.CFrame * CFrame.new(0, 3.5, 0)
end

local SAFEZONE_DURATION = 5
local SAFEZONE_BUBBLE_SIZE = 14
local SAFEZONE_COLOR = Color3.fromRGB(0, 170, 255)

local function createSafezoneBubble(character)
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChildWhichIsA("Humanoid")
	if not rootPart or not humanoid then return end

	
	local existingBubble = character:FindFirstChild("SafezoneBubble")
	if existingBubble then existingBubble:Destroy() end
	local existingFF = character:FindFirstChildOfClass("ForceField")
	if existingFF then existingFF:Destroy() end

	
	local bubble = Instance.new("Part")
	bubble.Name = "SafezoneBubble"
	bubble.Shape = Enum.PartType.Ball
	bubble.Size = Vector3.new(SAFEZONE_BUBBLE_SIZE, SAFEZONE_BUBBLE_SIZE, SAFEZONE_BUBBLE_SIZE)
	bubble.CFrame = rootPart.CFrame
	bubble.Anchored = false
	bubble.CanCollide = false
	bubble.CanQuery = false
	bubble.CanTouch = false
	bubble.Massless = true
	bubble.Transparency = 0.3
	bubble.Color = SAFEZONE_COLOR
	bubble.Material = Enum.Material.ForceField

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = bubble
	weld.Part1 = rootPart
	weld.Parent = bubble

	bubble.Parent = character

	
	local forceField = Instance.new("ForceField")
	forceField.Visible = false
	forceField.Parent = character

	local safezoneToken = (character:GetAttribute("SafezoneToken") or 0) + 1
	character:SetAttribute("SafezoneToken", safezoneToken)
	character:SetAttribute("InSafezone", true)

	
	task.delay(SAFEZONE_DURATION - 1, function()
		if not bubble.Parent then return end
		local fadeSteps = 10
		for i = 1, fadeSteps do
			if not bubble.Parent then break end
			bubble.Transparency = 0.3 + (0.7 * (i / fadeSteps))
			task.wait(1 / fadeSteps)
		end
	end)

	
	task.delay(SAFEZONE_DURATION, function()
		if bubble and bubble.Parent then bubble:Destroy() end
		if forceField and forceField.Parent then forceField:Destroy() end
		if character and character.Parent and character:GetAttribute("SafezoneToken") == safezoneToken then
			character:SetAttribute("InSafezone", false)
		end
	end)
end

local spawnDebounce = {}

local function spawnPlayerInner(player)
	-- "busy"/"already" are not failures: a spawn is already happening / done
	if spawnDebounce[player] then return false, "busy" end
	spawnDebounce[player] = true

	local function release()
		spawnDebounce[player] = nil
	end

	if not state.IsRoundActive or not state.CurrentMap then
		
		
		
		local waited = 0
		local RETRY_WINDOW = 6
		local RETRY_STEP = 0.25
		while (not state.IsRoundActive or not state.CurrentMap) and waited < RETRY_WINDOW do
			task.wait(RETRY_STEP)
			waited += RETRY_STEP
		end

		if not state.IsRoundActive or not state.CurrentMap then
			warn(player.Name .. " attempted to spawn outside an active round frame.")
			release()
			return false
		end
	end

	local character = player.Character
	local humanoid = character and character:FindFirstChildWhichIsA("Humanoid")
	local rootPart = character and character:FindFirstChild("HumanoidRootPart")
	
	local inMatchVal = player:FindFirstChild("InMatch")
	if inMatchVal and inMatchVal.Value == true and humanoid and humanoid.Health > 0 and rootPart then
		release()
		return false, "already"
	end
	
	if not character or not rootPart or (humanoid and humanoid.Health <= 0) then
		local loaded = pcall(function()
			player:LoadCharacterAsync()
		end)
		if not loaded then
			release()
			return false
		end

		character = player.Character
		if not character then
			release()
			return false
		end

		rootPart = character:WaitForChild("HumanoidRootPart", 5)
		humanoid = character:WaitForChild("Humanoid", 5)
		if not rootPart or not humanoid then
			release()
			return false
		end
	end

	local chosenSpawn = MapManager.GetRandomSpawn(state.CurrentMap)
	if not chosenSpawn then
		-- Retry a few times: the map may still be streaming in on rare occasions
		for _ = 1, 5 do
			task.wait(0.5)
			chosenSpawn = MapManager.GetRandomSpawn(state.CurrentMap)
			if chosenSpawn then break end
		end
	end
	if not chosenSpawn then
		release()
		return false
	end

	rootPart.CFrame = getSafeSpawnCFrame(chosenSpawn)
	SpawnManager.equipSniperTool(player, false)

	createSafezoneBubble(character)

	
	
	
	local inMatch = player:FindFirstChild("InMatch")
	if inMatch then
		inMatch.Value = true
	end

	release()
	return true
end

function SpawnManager.SpawnPlayer(player)
	local ok, result, reason = pcall(spawnPlayerInner, player)
	if not ok then
		warn("[SpawnManager] SpawnPlayer errored for " .. player.Name .. ": " .. tostring(result))
		spawnDebounce[player] = nil
		return false, "error"
	end
	return result, reason
end

function SpawnManager.CreateSafezoneBubble(character)
	createSafezoneBubble(character)
end

-- Clean up the spawn debounce when players leave so the table never leaks
Players.PlayerRemoving:Connect(function(player)
	spawnDebounce[player] = nil
end)

return SpawnManager