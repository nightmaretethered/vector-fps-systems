-- CameraUtil: one safe way for every cinematic to hand the camera back.
-- Never restores a "saved" camera state (it can be stale: a loading-screen
-- shot, a dead character, a bot). Always returns to the normal player camera
-- following the player's own humanoid, unless a scene that owns the camera
-- (victory scene, spectating) is running.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CameraUtil = {}

local DEFAULT_FOV = 90

function CameraUtil.DefaultFOV()
	local p = Players.LocalPlayer
	local fov = p and p:GetAttribute("SettingsFOV")
	return typeof(fov) == "number" and math.clamp(fov, 50, 120) or DEFAULT_FOV
end

-- true while another system legitimately owns the camera
function CameraUtil.IsOwned()
	local p = Players.LocalPlayer
	if p and p:GetAttribute("Spectating") then return true end
	local values = ReplicatedStorage:FindFirstChild("Values")
	local vsa = values and values:FindFirstChild("VictorySceneActive")
	return vsa ~= nil and vsa.Value == true
end

-- Hand the camera back to the player. Safe to call any number of times.
function CameraUtil.Restore()
	local camera = workspace.CurrentCamera
	if not camera or CameraUtil.IsOwned() then return end
	local p = Players.LocalPlayer
	local char = p and p.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	camera.CameraType = Enum.CameraType.Custom
	if hum then
		camera.CameraSubject = hum
	else
		-- character not ready yet: attach as soon as it is
		task.spawn(function()
			local c = p.Character or p.CharacterAdded:Wait()
			local h = c:WaitForChild("Humanoid", 5)
			if h and camera.CameraType == Enum.CameraType.Custom then camera.CameraSubject = h end
		end)
	end
	camera.FieldOfView = CameraUtil.DefaultFOV()
end

return CameraUtil
