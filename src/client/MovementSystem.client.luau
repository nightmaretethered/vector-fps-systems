local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local AdditionalSFX = require(ReplicatedStorage.ModuleScripts:WaitForChild("AdditionalSFX"))
local MobileInput = require(ReplicatedStorage.ModuleScripts:WaitForChild("MobileInput"))
local Camera = workspace.CurrentCamera

local sprintLatched = false -- true while Toggle-mode sprint is active

local function isShiftHeld()
	if sprintLatched then return true end
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) or MobileInput.IsKeyDown(Enum.KeyCode.LeftShift)
end

local function isCHeld()
	return UserInputService:IsKeyDown(Enum.KeyCode.C) or MobileInput.IsKeyDown(Enum.KeyCode.C)
end

local Character, Humanoid, RootPart
local RenderConnection, MoveConnection, MatchStartedConnection, ChildAddedConnection, ChildRemovedConnection

local currentState = "Idle"
local canSlide = true
local slideTime = 0
local slideDuration = 1.0
local slideVector = Vector3.zero
local slideTargetVector = Vector3.zero
local slideAttachment = nil
local slideVelocityConstraint = nil
local sprintBufferTimer = 0
local SPRINT_BUFFER_DURATION = 0.18
local shiftPressCooldown = 0
local proneToggleCooldown = 0
local PRONE_TOGGLE_COOLDOWN = 0.1
local slideCooldown = 0
local SLIDE_COOLDOWN = 0.6 -- seconds after a slide ends before another slide can start
local slideStuckTime = 0 -- how long the slide has been pushing without moving
local R6_ROOT_HEIGHT = 3 -- HumanoidRootPart centre above the floor when standing
local stateDirty = false
local isAlive = false
local cachedSniperTool = nil
local raycastTimer = 0
local RAYCAST_INTERVAL = 0.1
local SLIDE_TURN_SPEED = 9

local Default_FOV
local Sprint_FOV
local Slide_FOV
local Prone_FOV

local Default_Speed = 25

-- Limited-time mode: Speed Demon scales walking/sprinting/sliding while in a match
local ModeValues = game:GetService("ReplicatedStorage"):WaitForChild("Values")
local function modeSpeed()
	if ModeValues:GetAttribute("ActiveMode") ~= "SpeedDemon" then return 1 end
	local inMatch = game:GetService("Players").LocalPlayer:FindFirstChild("InMatch")
	return (inMatch and inMatch.Value) and 1.35 or 1
end
local Sprint_Speed = 50
local Slide_Start_Speed = 75
local Prone_Speed = 25

local currentFOV = 90
local targetFOV = 90

local currentCamOffset = Vector3.zero
local targetCamOffset = Vector3.zero

local currentHipHeight = 0
local targetHipHeight = 0

local Prone_HipHeight = 0.15

local currentSpeed = 25
local targetSpeed = 25

local AnimationTracks = {}
local currentAnimTrack = nil

local raycastParams = RaycastParams.new()
raycastParams.FilterType = Enum.RaycastFilterType.Exclude

local Player = Players.LocalPlayer
local BaseFOVSetting = Player:GetAttribute("SettingsFOV") or 90

local function recalculateFOVConstants()
	Default_FOV = BaseFOVSetting
	Sprint_FOV = BaseFOVSetting + 20
	Slide_FOV = BaseFOVSetting + 30
	Prone_FOV = BaseFOVSetting - 10
end

recalculateFOVConstants()

Player:GetAttributeChangedSignal("SettingsFOV"):Connect(function()
	BaseFOVSetting = Player:GetAttribute("SettingsFOV") or 90
	recalculateFOVConstants()
	stateDirty = true -- re-target the camera FOV right away, not on the next move
end)

local function isSprintToggleMode()
	local val = Player:FindFirstChild("ToggleSprint")
	return val ~= nil and val:IsA("StringValue") and val.Value == "Toggle"
end

local function isProneToggleMode()
	local val = Player:FindFirstChild("ToggleProne")
	return val ~= nil and val:IsA("StringValue") and val.Value == "Toggle"
end

local AnimationIDs = { --IMPORTANT ANIMATION DICTIONARY
	Slide = "rbxassetid://90417286156188",
	RunNoWeapon = "rbxassetid://118065111567489",
	RunWithWeapon = "rbxassetid://81749697894139",
	ProneIdle = "rbxassetid://105096610580533",
	ProneMove = "rbxassetid://85205177869074"
}

local function lerp(a, b, t)
	return a + (b - a) * t
end

local function isObstacleAhead(dir, distance, includeLow)
	if not RootPart or not Character or not dir or dir.Magnitude == 0 then return false end
	raycastParams.FilterDescendantsInstances = {Character}
	local origin = RootPart.Position

	-- Cast at several heights so low obstacles (barriers, crates, ledges) are
	-- caught, not just things at torso height. "includeLow" adds the lower
	-- rays used by the slide check.
	local offsets = {0.5}
	if includeLow then
		offsets = {0.5, 0, -0.5}
	end

	for _, yOffset in ipairs(offsets) do
		local result = workspace:Raycast(origin + Vector3.new(0, yOffset, 0), dir.Unit * distance, raycastParams)
		-- Only treat steep, wall-like surfaces as obstacles. Ramps/slopes have
		-- upward-tilted normals and should never stop the character.
		if result and result.Instance and result.Instance.CanCollide and math.abs(result.Normal.Y) < 0.4 then
			return true
		end
	end
	return false
end

local function playAnimation(name, fadeTime)
	fadeTime = fadeTime or 0.1
	local targetTrack = name and AnimationTracks[name] or nil

	if currentAnimTrack == targetTrack and targetTrack and targetTrack.IsPlaying then
		return
	end

	for _, track in pairs(AnimationTracks) do
		if track ~= targetTrack and track.IsPlaying then
			track:Stop(fadeTime)
		end
	end

	if targetTrack then
		targetTrack:Play(fadeTime)
		currentAnimTrack = targetTrack
	else
		currentAnimTrack = nil
	end
end

local function getRelativeDirection()
	if not RootPart or not Humanoid or Humanoid.MoveDirection.Magnitude == 0 then return nil end
	local localMove = RootPart.CFrame:VectorToObjectSpace(Humanoid.MoveDirection)

	if math.abs(localMove.Z) > math.abs(localMove.X) then
		return localMove.Z < 0 and "W" or "S"
	else
		return localMove.X > 0 and "D" or "A"
	end
end

local function stopSliding(hitObstacle)
	if currentState ~= "Sliding" then return end
	currentState = "Idle"
	-- Cooldown starts when the slide ends, so the slide-start speed boost
	-- cannot be re-triggered rapidly (also enforced server-side)
	slideCooldown = SLIDE_COOLDOWN

	-- Remove the slide's velocity constraint so physics fully returns to the
	-- humanoid and the solver (never leave a stray constraint driving the character)
	if slideVelocityConstraint then
		slideVelocityConstraint:Destroy()
		slideVelocityConstraint = nil
	end
	if slideAttachment then
		slideAttachment:Destroy()
		slideAttachment = nil
	end

	AdditionalSFX.PlayLocal("Slide_End")
	if Character then
		Character:SetAttribute("IsSliding", false)
	end
	-- Never leave the character sunk into the floor: if the slide pushed the
	-- body below standing height (low geometry, ramp lips, seams), lift it
	-- straight back up onto the surface it is standing on.
	if RootPart and Character then
		raycastParams.FilterDescendantsInstances = {Character}
		local hit = workspace:Raycast(RootPart.Position + Vector3.new(0, R6_ROOT_HEIGHT, 0), Vector3.new(0, -(R6_ROOT_HEIGHT * 2 + 1), 0), raycastParams)
		if hit and hit.Instance.CanCollide then
			local above = RootPart.Position.Y - hit.Position.Y
			if above < R6_ROOT_HEIGHT - 0.4 then
				RootPart.CFrame += Vector3.new(0, R6_ROOT_HEIGHT - above + 0.05, 0)
			end
		end
	end
	slideStuckTime = 0
	-- Reset horizontal velocity when stopping slide while airborne to prevent infinite sliding
	if RootPart and Humanoid and Humanoid.FloorMaterial == Enum.Material.Air then
		local vel = RootPart.AssemblyLinearVelocity
		RootPart.AssemblyLinearVelocity = Vector3.new(0, vel.Y, 0)
	-- Stopped because of an obstacle: kill the leftover slide momentum too.
	-- Letting the character keep ramming the wall at slide speed is what makes
	-- the physics solver violently eject (fling) the character.
	elseif hitObstacle and RootPart then
		local vel = RootPart.AssemblyLinearVelocity
		RootPart.AssemblyLinearVelocity = Vector3.new(0, vel.Y, 0)
	end
	task.delay(0.05, function()
		if isAlive then
			canSlide = true
		end
	end)
end

local function startSliding()
	if slideCooldown > 0 then return end
	if not canSlide or currentState == "Sliding" or not RootPart or not Humanoid or Humanoid.MoveDirection.Magnitude == 0 then return end
	if not isShiftHeld() then return end
	if Humanoid.FloorMaterial == Enum.Material.Air then return end -- don't allow starting a slide while airborne (e.g. right after a jump)
	if isObstacleAhead(Humanoid.MoveDirection, 2.5) then return end

	canSlide = false
	currentState = "Sliding"
	slideTime = 0
	slideStuckTime = 0
	AdditionalSFX.PlayLocal("Slide_Start")
	Humanoid.WalkSpeed = 0
	targetCamOffset = Vector3.new(0, -1.5, 0)

	local moveDir = Humanoid.MoveDirection.Unit
	slideVector = Vector3.new(moveDir.X, 0, moveDir.Z)
	slideTargetVector = slideVector

	-- If a speed-pad boost is still active, take over from it so only ONE
	-- velocity controller ever drives the character (two fighting
	-- LinearVelocity constraints cause glitchy movement and ground clipping)
	local padBoost = RootPart:FindFirstChild("SpeedPadBoost")
	if padBoost then padBoost:Destroy() end
	local padAttachment = RootPart:FindFirstChild("SpeedPadAttachment")
	if padAttachment then padAttachment:Destroy() end

	-- Drive the slide with a LinearVelocity constraint instead of writing
	-- AssemblyLinearVelocity every frame. The constraint works WITH the
	-- physics solver: the Y-axis force is 0, so gravity and ground collision
	-- resolution stay intact and the character can never be shoved through
	-- the floor, even at slide speeds or while boosted by a speed pad.
	slideAttachment = Instance.new("Attachment")
	slideAttachment.Name = "SlideAttachment"
	slideAttachment.Parent = RootPart

	slideVelocityConstraint = Instance.new("LinearVelocity")
	slideVelocityConstraint.Name = "SlideVelocity"
	slideVelocityConstraint.Attachment0 = slideAttachment
	slideVelocityConstraint.RelativeTo = Enum.ActuatorRelativeTo.World
	slideVelocityConstraint.ForceLimitMode = Enum.ForceLimitMode.PerAxis
	-- Force cap is intentionally moderate: if the character ever does contact
	-- an obstacle mid-slide, a weaker constraint gives the physics solver far
	-- less force to fight, so any ejection is gentle instead of a fling.
	slideVelocityConstraint.MaxAxesForce = Vector3.new(5e4, 0, 5e4)
	slideVelocityConstraint.VectorVelocity = Vector3.new(slideVector.X * Sprint_Speed, 0, slideVector.Z * Sprint_Speed)
	slideVelocityConstraint.Parent = RootPart

	playAnimation("Slide", 0.05)

	if Character then
		Character:SetAttribute("IsSprinting", false)
		Character:SetAttribute("IsProne", false)
		Character:SetAttribute("IsSliding", true)
	end
end

local function updateState()
	if not Humanoid or not RootPart or not Character then return end
	if currentState == "Sliding" then return end

	local isShiftDown = isShiftHeld()
	local moveDir = getRelativeDirection()
	local isMoving = moveDir ~= nil

	if currentState == "Prone" then
		Character:SetAttribute("IsProne", true)
		Character:SetAttribute("IsSprinting", false)
		targetFOV = Prone_FOV
		targetHipHeight = Prone_HipHeight
		targetCamOffset = Vector3.new(0, -2.2, 0)

		local obstacle = isMoving and isObstacleAhead(Humanoid.MoveDirection, 2.0)
		targetSpeed = (isMoving and not obstacle) and Prone_Speed or 0

		if isMoving and not obstacle then
			playAnimation("ProneMove", 0.12)
		else
			playAnimation("ProneIdle", 0.12)
		end
	elseif isShiftDown and (isMoving or currentState == "Sprinting") then
		Character:SetAttribute("IsProne", false)
		currentState = "Sprinting"
		targetFOV = Sprint_FOV
		targetCamOffset = Vector3.zero
		targetSpeed = isMoving and Sprint_Speed or Default_Speed

		local hasWeapon = Character:FindFirstChild("Weapon") ~= nil
		playAnimation(hasWeapon and "RunWithWeapon" or "RunNoWeapon", 0.1)
		Character:SetAttribute("IsSprinting", true)
	else
		Character:SetAttribute("IsProne", false)
		currentState = "Idle"
		targetFOV = Default_FOV
		targetHipHeight = 0
		targetCamOffset = Vector3.zero
		targetSpeed = Default_Speed

		playAnimation(nil, 0.12)
		Character:SetAttribute("IsSprinting", false)
	end
end

-- Footsteps: SoundService.Additional.Walking loops while the player walks or
-- sprints on the ground (faster while sprinting), silent otherwise.
local walkSound = nil
local walkBaseSpeed = 1
local function updateFootsteps()
	local moving = isAlive and Humanoid ~= nil and Humanoid.Health > 0
		and Humanoid.MoveDirection.Magnitude > 0
		and Humanoid.FloorMaterial ~= Enum.Material.Air
		and currentState ~= "Sliding" and currentState ~= "Prone"
		and Camera.CameraType ~= Enum.CameraType.Scriptable
	if moving then
		if not walkSound then
			local template = game:GetService("SoundService"):FindFirstChild("Additional")
			template = template and template:FindFirstChild("Walking")
			if not template then return end
			walkSound = template:Clone()
			walkSound.Name = "LocalFootsteps"
			walkSound.Looped = true
			walkBaseSpeed = template.PlaybackSpeed
			walkSound.Parent = game:GetService("SoundService")
		end
		walkSound.PlaybackSpeed = walkBaseSpeed * (currentState == "Sprinting" and 1.35 or 1)
		if not walkSound.IsPlaying then walkSound:Play() end
	elseif walkSound and walkSound.IsPlaying then
		walkSound:Stop()
	end
end

local function onRenderStepped(dt)
	if not Humanoid or not RootPart or not Camera then return end
	updateFootsteps()
	if not isAlive then return end
	if Camera.CameraType == Enum.CameraType.Scriptable then
		-- a cinematic / kill cam took the camera: never leave a slide running
		if currentState == "Sliding" then
			stopSliding(true)
			updateState()
		end
		return
	end

	local lerpFactor = 1 - math.exp(-22 * dt)

	if shiftPressCooldown > 0 then
		shiftPressCooldown = math.max(0, shiftPressCooldown - dt)
	end
	if proneToggleCooldown > 0 then
		proneToggleCooldown = math.max(0, proneToggleCooldown - dt)
	end
	if slideCooldown > 0 then
		slideCooldown = math.max(0, slideCooldown - dt)
	end

	if stateDirty then
		stateDirty = false
		updateState()
	end

	if currentState == "Sprinting" and Humanoid.MoveDirection.Magnitude == 0 then
		sprintBufferTimer = sprintBufferTimer + dt
		if sprintBufferTimer >= SPRINT_BUFFER_DURATION then
			sprintBufferTimer = 0
			currentState = "Idle"
			updateState()
		end
	elseif sprintBufferTimer > 0 then
		sprintBufferTimer = 0
	end

	if cachedSniperTool and cachedSniperTool.Parent == Character then
		if cachedSniperTool:GetAttribute("IsScoped") then
			currentFOV = Camera.FieldOfView
		else
			currentFOV = lerp(currentFOV, targetFOV, lerpFactor)
			Camera.FieldOfView = currentFOV
		end
	else
		currentFOV = lerp(currentFOV, targetFOV, lerpFactor)
		Camera.FieldOfView = currentFOV
	end

	currentCamOffset = currentCamOffset:Lerp(targetCamOffset, lerpFactor)
	Humanoid.CameraOffset = currentCamOffset

	currentHipHeight = lerp(currentHipHeight, targetHipHeight, lerpFactor)
	Humanoid.HipHeight = currentHipHeight

	if currentState == "Sliding" then
		slideTime = slideTime + dt
		local progress = slideTime / slideDuration

		local humanoidState = Humanoid:GetState()
		local isAirborne = Humanoid.FloorMaterial == Enum.Material.Air or humanoidState == Enum.HumanoidStateType.Freefall or humanoidState == Enum.HumanoidStateType.Jumping
		local shouldStop = progress >= 1 or Humanoid.MoveDirection.Magnitude == 0 or not isCHeld() or not isShiftHeld() or isAirborne
		local hitObstacle = false

		targetFOV = Slide_FOV
		targetCamOffset = Vector3.new(0, -1.5, 0)

		if Humanoid.MoveDirection.Magnitude > 0 then
			local moveDir = Humanoid.MoveDirection.Unit
			slideTargetVector = Vector3.new(moveDir.X, 0, moveDir.Z)
		end

		local turnFactor = 1 - math.exp(-SLIDE_TURN_SPEED * dt)
		slideVector = slideVector:Lerp(slideTargetVector, turnFactor)
		if slideVector.Magnitude > 0 then
			slideVector = slideVector.Unit
		end

		local slideSpeed
		if progress < 0.1 then
			slideSpeed = lerp(Sprint_Speed, Slide_Start_Speed, progress / 0.1)
		else
			local speedMultiplier = math.pow(1 - progress, 1.8)
			slideSpeed = math.max(Sprint_Speed, Slide_Start_Speed * speedMultiplier)
		end
		slideSpeed *= modeSpeed()

		-- Check for obstacles EVERY frame (the old 0.1s throttle let the
		-- character travel up to ~7 studs into a wall at slide speed before
		-- stopping) with a lookahead that scales with the current slide speed,
		-- so the slide always ends BEFORE the character makes contact. The
		-- velocity constraint shoving the character into a wall while the
		-- physics solver pushes back is what flings the character away.
		if not shouldStop then
			local lookahead = math.max(2.5, slideSpeed * 0.05)
			if isObstacleAhead(slideVector, lookahead, true) then
				shouldStop = true
				hitObstacle = true
			end
		end

		-- Ground guard: the slide pose can drag the body below standing height
		-- on some surfaces (unions, seams, slopes). Keep it on top of the floor
		-- every frame so the player never sinks or gets stuck in the ground.
		if not shouldStop then
			raycastParams.FilterDescendantsInstances = {Character}
			local floor = workspace:Raycast(RootPart.Position + Vector3.new(0, R6_ROOT_HEIGHT, 0), Vector3.new(0, -(R6_ROOT_HEIGHT * 2 + 1), 0), raycastParams)
			if floor and floor.Instance.CanCollide then
				local above = RootPart.Position.Y - floor.Position.Y
				if above < R6_ROOT_HEIGHT - 0.35 then
					RootPart.CFrame += Vector3.new(0, R6_ROOT_HEIGHT - above, 0)
					local v = RootPart.AssemblyLinearVelocity
					if v.Y < 0 then RootPart.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z) end
				end
			end
		end

		-- Wedged (ramp lip, seam, low ceiling): the slide is pushing hard but
		-- the body is barely moving. End it instead of grinding into the floor.
		if not shouldStop and progress > 0.12 then
			local v = RootPart.AssemblyLinearVelocity
			if Vector3.new(v.X, 0, v.Z).Magnitude < slideSpeed * 0.35 then
				slideStuckTime += dt
				if slideStuckTime > 0.12 then
					shouldStop = true
					hitObstacle = true
				end
			else
				slideStuckTime = 0
			end
		end

		if shouldStop then
			stopSliding(hitObstacle)
			updateState()
		elseif RootPart:FindFirstChild("SpeedPadBoost") then
			-- A speed pad just boosted us mid-slide: end the slide so the pad
			-- becomes the only velocity controller (prevents constraint fighting)
			stopSliding()
			updateState()
		elseif slideVelocityConstraint and slideVelocityConstraint.Parent == RootPart then
			slideVelocityConstraint.VectorVelocity = Vector3.new(
				slideVector.X * slideSpeed,
				0,
				slideVector.Z * slideSpeed
			)
		else
			-- Constraint was removed externally -- end the slide cleanly
			stopSliding()
			updateState()
		end
	else
		if currentState == "Prone" then
			raycastTimer += dt
			if raycastTimer >= RAYCAST_INTERVAL then
				raycastTimer = 0
				if Humanoid.MoveDirection.Magnitude > 0 and isObstacleAhead(Humanoid.MoveDirection, 2.0) then
					targetSpeed = 0
					if currentAnimTrack ~= AnimationTracks["ProneIdle"] then
						playAnimation("ProneIdle", 0.12)
					end
				elseif Humanoid.MoveDirection.Magnitude > 0 then
					targetSpeed = Prone_Speed
					if currentAnimTrack ~= AnimationTracks["ProneMove"] then
						playAnimation("ProneMove", 0.12)
					end
				end
			end
		end

		currentSpeed = lerp(currentSpeed, targetSpeed, lerpFactor)
		Humanoid.WalkSpeed = currentSpeed * modeSpeed()
	end
end

local JumpingConnection = nil
local EmotingConnection = nil

local function onCharacterAdded(char)
	if RenderConnection then RenderConnection:Disconnect() end
	if MoveConnection then MoveConnection:Disconnect() end
	-- NOTE: MatchStartedConnection is a one-time global connection; it used to be
	-- disconnected here, which silently disabled the round-end movement reset.
	if ChildAddedConnection then ChildAddedConnection:Disconnect() end
	if ChildRemovedConnection then ChildRemovedConnection:Disconnect() end
	if JumpingConnection then JumpingConnection:Disconnect() end
	if EmotingConnection then EmotingConnection:Disconnect() end

	Character = char
	Humanoid = char:WaitForChild("Humanoid")
	RootPart = char:WaitForChild("HumanoidRootPart")
	Camera = workspace.CurrentCamera

	-- Stop sliding immediately when the player jumps
	-- Jumping also exits prone: otherwise players could bunny-hop around
	-- in prone the entire round, and the lowered prone hitbox makes them
	-- very hard to shoot. Jumping = standing back up.
	JumpingConnection = Humanoid.Jumping:Connect(function()
		if currentState == "Sliding" then
			stopSliding()
			updateState()
		elseif currentState == "Prone" then
			currentState = "Idle"
			updateState()
		end
		end)

	-- Emoting (set by EmoteClient) always stands the player up: emotes are
	-- full-body animations and look broken layered over the prone pose.
	EmotingConnection = char:GetAttributeChangedSignal("Emoting"):Connect(function()
		if char:GetAttribute("Emoting") and Character == char then
			if currentState == "Sliding" then
				stopSliding()
			end
			if currentState == "Prone" then
				currentState = "Idle"
			end
			updateState()
		end
	end)

	cachedSniperTool = char:FindFirstChild("Sniper") or char:FindFirstChild("SniperForLobby")
	ChildAddedConnection = char.ChildAdded:Connect(function(child)
		if child.Name == "Sniper" or child.Name == "SniperForLobby" then
			cachedSniperTool = child
		end
	end)
	ChildRemovedConnection = char.ChildRemoved:Connect(function(child)
		if child == cachedSniperTool then
			cachedSniperTool = char:FindFirstChild("Sniper") or char:FindFirstChild("SniperForLobby")
		end
	end)

	Humanoid.HipHeight = 0
	Humanoid.CameraOffset = Vector3.zero
	Humanoid.EvaluateStateMachine = true

	isAlive = true
	currentState = "Idle"
	canSlide = true
	sprintLatched = false
	sprintBufferTimer = 0
	shiftPressCooldown = 0
	proneToggleCooldown = 0
	slideCooldown = 0
	slideAttachment = nil
	slideVelocityConstraint = nil
	stateDirty = false
	currentFOV = Default_FOV
	targetFOV = Default_FOV
	currentCamOffset = Vector3.zero
	targetCamOffset = Vector3.zero
	currentHipHeight = 0
	targetHipHeight = 0
	currentSpeed = Default_Speed
	targetSpeed = Default_Speed

	local Animator = Humanoid:FindFirstChildOfClass("Animator") or Instance.new("Animator", Humanoid)

	AnimationTracks = {}
	for name, id in pairs(AnimationIDs) do
		local anim = Instance.new("Animation")
		anim.AnimationId = id
		AnimationTracks[name] = Animator:LoadAnimation(anim)
	end

	MoveConnection = Humanoid:GetPropertyChangedSignal("MoveDirection"):Connect(function()
		stateDirty = true
	end)

	RenderConnection = RunService.RenderStepped:Connect(onRenderStepped)
	updateState()
end

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or not Character or not Humanoid then return end

	if input.KeyCode == Enum.KeyCode.LeftShift then
		if isSprintToggleMode() then
			-- Toggle mode: each tap flips the sprint latch
			sprintLatched = not sprintLatched
		else
			if currentState == "Sliding" then
				stopSliding()
			end
			if currentState == "Prone" then
				currentState = "Idle"
			end
		end
		updateState()
	elseif input.KeyCode == Enum.KeyCode.C then
		if currentState == "Sliding" then
			stopSliding()
			updateState()
		elseif canSlide and Humanoid.MoveDirection.Magnitude > 0 and isShiftHeld() then
			-- isShiftHeld() also honours Toggle-sprint mode, so toggle users can slide
			startSliding()
		end
	elseif input.KeyCode == Enum.KeyCode.Z then
		if isProneToggleMode() then
			if proneToggleCooldown > 0 then return end
			proneToggleCooldown = PRONE_TOGGLE_COOLDOWN
			if currentState == "Sliding" then
				stopSliding()
				currentState = "Prone"
			elseif currentState == "Prone" then
				currentState = "Idle"
			else
				currentState = "Prone"
			end
		else
			-- Hold mode: prone while Z is held
			if currentState == "Sliding" then
				stopSliding()
			end
			currentState = "Prone"
		end
		updateState()
	end
end)

UserInputService.InputEnded:Connect(function(input, gameProcessed)
	if gameProcessed or not Character or not Humanoid then return end

	if input.KeyCode == Enum.KeyCode.LeftShift then
		-- In Toggle mode the sprint latch persists after releasing the key
		if not isSprintToggleMode() then
			updateState()
		end
	elseif input.KeyCode == Enum.KeyCode.Z then
		-- In Hold mode, releasing Z stands back up
		if not isProneToggleMode() and currentState == "Prone" then
			currentState = "Idle"
			updateState()
		end
	elseif input.KeyCode == Enum.KeyCode.C then
		if currentState == "Sliding" then
			stopSliding()
			updateState()
		end
	end
end)

-- Mobile input action listeners
MobileInput.OnAction("SprintStart", function()
	if not Character or not Humanoid then return end
	if isSprintToggleMode() then
		-- Toggle mode: each button press flips the sprint latch
		sprintLatched = not sprintLatched
	else
		if currentState == "Sliding" then
			stopSliding()
		end
		if currentState == "Prone" then
			currentState = "Idle"
		end
	end
	updateState()
end)

MobileInput.OnAction("SprintEnd", function()
	if not Character or not Humanoid then return end
	if not isSprintToggleMode() then
		updateState()
	end
end)

MobileInput.OnAction("Slide", function()
	if not Character or not Humanoid then return end
	if currentState == "Sliding" then
		stopSliding()
		updateState()
	elseif canSlide and Humanoid.MoveDirection.Magnitude > 0 and isShiftHeld() then
		startSliding()
	end
end)

MobileInput.OnAction("Prone", function()
	if not Character or not Humanoid then return end
	if isProneToggleMode() then
		if proneToggleCooldown > 0 then return end
		proneToggleCooldown = PRONE_TOGGLE_COOLDOWN
		if currentState == "Sliding" then
			stopSliding()
			currentState = "Prone"
		elseif currentState == "Prone" then
			currentState = "Idle"
		else
			currentState = "Prone"
		end
	else
		-- Hold mode: button press enters prone
		if currentState == "Sliding" then
			stopSliding()
		end
		currentState = "Prone"
	end
	updateState()
end)

-- Hold mode: releasing the mobile prone button stands back up
MobileInput.OnAction("ProneEnd", function()
	if not Character or not Humanoid then return end
	if not isProneToggleMode() and currentState == "Prone" then
		currentState = "Idle"
		updateState()
	end
end)

-- Mobile jump button: works in every movement state. The Humanoid.Jumping
-- handler above already exits Sliding/Prone cleanly, so jumping from any
-- state transitions the player back to standing and jumps.
MobileInput.OnAction("Jump", function()
	if not Character or not Humanoid or not isAlive then return end
	if Humanoid.Health <= 0 then return end
	-- Only jump when grounded (the engine ignores Humanoid.Jump mid-air
	-- anyway, but checking avoids re-triggering the slide/prone exit logic)
	if Humanoid.FloorMaterial == Enum.Material.Air then return end
	Humanoid.Jump = true
end)

local MatchStartedValue = game:GetService("ReplicatedStorage"):WaitForChild("Values"):WaitForChild("MatchStarted")

-- Watch for settings mode changes so latched states release cleanly when
-- a player switches from Toggle back to Hold mid-sprint/mid-prone.
local function watchToggleSetting(name, releaseFn)
	local value = Player:FindFirstChild(name)
	if value and value:IsA("StringValue") then
		value.Changed:Connect(function(newValue)
			if newValue ~= "Toggle" then
				releaseFn()
				if Character and Humanoid then
					updateState()
				end
			end
		end)
	end
end

watchToggleSetting("ToggleSprint", function()
	sprintLatched = false
end)

watchToggleSetting("ToggleProne", function()
	if currentState == "Prone" then
		currentState = "Idle"
	end
end)

MatchStartedConnection = MatchStartedValue.Changed:Connect(function(newValue)
	if newValue == false then
		-- End any slide properly (removes the slide velocity constraint)
		if currentState == "Sliding" then
			stopSliding(true)
		end
		playAnimation(nil, 0.1)
		currentState = "Idle"
		sprintLatched = false
		sprintBufferTimer = 0
		shiftPressCooldown = 0
		proneToggleCooldown = 0
		stateDirty = false
		-- Keep isAlive: the same character is teleported to the lobby and must
		-- still be able to walk afterwards (setting WalkSpeed 0 + isAlive false
		-- here froze players in the lobby until they respawned).
		if Character then
			Character:SetAttribute("IsSliding", false)
			Character:SetAttribute("IsSprinting", false)
			Character:SetAttribute("IsProne", false)
		end
		currentFOV = Default_FOV
		targetFOV = Default_FOV
		currentCamOffset = Vector3.zero
		targetCamOffset = Vector3.zero
		currentHipHeight = 0
		targetHipHeight = 0
		currentSpeed = Default_Speed
		targetSpeed = Default_Speed
		if Humanoid then
			Humanoid.HipHeight = 0
			Humanoid.CameraOffset = Vector3.zero
			Humanoid.WalkSpeed = Default_Speed
		end
		-- Stop all horizontal momentum immediately to prevent sliding during victory scene
		if RootPart then
			RootPart.AssemblyLinearVelocity = Vector3.new(0, RootPart.AssemblyLinearVelocity.Y, 0)
		end
	end
end)

if Player.Character then
	onCharacterAdded(Player.Character)
end
Player.CharacterAdded:Connect(onCharacterAdded)