local MapManager = {}

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ValuesFolder = ReplicatedStorage:WaitForChild("Values")
local MapNameValue = ValuesFolder:WaitForChild("MapName")
local currentMapCache = nil

function MapManager.SetMapAttribute(mapInstance)
	if not mapInstance then return end
	mapInstance:SetAttribute("Map", true)
	currentMapCache = mapInstance
	MapNameValue.Value = mapInstance.Name
end

function MapManager.ClearMapAttribute(mapInstance)
	if not mapInstance then return end
	mapInstance:SetAttribute("Map", nil)
	if currentMapCache == mapInstance then currentMapCache = nil end
	if MapNameValue.Value == mapInstance.Name then
		MapNameValue.Value = ""
	end
end

function MapManager.GetCurrentMap()
	local mapName = MapNameValue.Value
	if mapName == "" then return nil end

	local cached = currentMapCache
	if cached and cached.Parent == workspace and cached.Name == mapName
		and cached:GetAttribute("Map") == true then
		return cached
	end
	currentMapCache = nil

	for _, child in ipairs(workspace:GetChildren()) do
		if child:GetAttribute("Map") == true and child.Name == mapName then
			currentMapCache = child
			return child
		end
	end
	return nil
end

function MapManager.GetRandomSpawn(mapInstance)
	if not mapInstance then return nil end
	local spawnFolder = mapInstance:FindFirstChild("SpawnPoints")
	if not spawnFolder then return nil end

	-- Only consider BaseParts up front so random picks can never miss
	local spawns = {}
	for _, child in ipairs(spawnFolder:GetChildren()) do
		if child:IsA("BasePart") then
			table.insert(spawns, child)
		end
	end
	if #spawns == 0 then return nil end

	for _ = 1, 5 do
		local candidate = spawns[math.random(1, #spawns)]
		if candidate:IsA("BasePart") then
			return candidate
		end
	end
	-- Deterministic fallback: first valid BasePart (guaranteed to exist here)
	return spawns[1]
end

return MapManager