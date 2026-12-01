local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Player = Players.LocalPlayer

local VMState = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("VMState"))

local Character, Humanoid, RootPart
local currentTool = nil

local childAddedConn, childRemovedConn, characterAddedConn, renderSteppedConn

local SWAY_SPEED = 12
local SWAY_LIMIT = 0.15

local BOB_FREQ = 14
local BOB_AMP = 0.08
local BOB_DAMP = 10
local IDLE_BOB_DAMP = 5

local POSE_DAMP = 12

local swayPos = Vector3.new()
local swayRot = Vector3.new()
local bobPos = Vector3.new()
local bobRot = Vector3.new()

local posePos = Vector3.new()
local poseRot = Vector3.new()

local walkTime = 0
local jumpOffset = 0
local lastYVel = 0
local wasInAir = false

local pivotToPrimaryOffset = CFrame.new()
local vmPivotOffsetCache = nil
local lastVM = nil

local function onCharacterAdded(character)
	if childAddedConn then childAddedConn:Disconnect() end
	if childRemovedConn then childRemovedConn:Disconnect() end

	Character = character
	Humanoid = character:WaitForChild("Humanoid")
	RootPart = character:WaitForChild("HumanoidRootPart")
	currentTool = character:FindFirstChildOfClass("Tool")

	childAddedConn = character.ChildAdded:Connect(function(child)
		if child:IsA("Tool") then
			currentTool = child
		end
	end)
	childRemovedConn = character.ChildRemoved:Connect(function(child)
		if child == currentTool then
			currentTool = character:FindFirstChildOfClass("Tool")
		end
	end)

	swayPos = Vector3.new()
	swayRot = Vector3.new()
	bobPos = Vector3.new()
	bobRot = Vector3.new()
	posePos = Vector3.new()
	poseRot = Vector3.new()
	walkTime = 0
	jumpOffset = 0
	lastYVel = 0
	wasInAir = false
	vmPivotOffsetCache = nil
end

renderSteppedConn = RunService.RenderStepped:Connect(function(dt)
	if not (Character and Humanoid and RootPart) then return end

	if not currentTool then return end

	local vm = VMState.activeVM
	if not vm or not vm.Parent then return end

	if not vm.PrimaryPart then
		local fallback = vm:FindFirstChild("Head") or vm:FindFirstChildWhichIsA("BasePart", true)
		if fallback then
			vm.PrimaryPart = fallback
		else
			return
		end
	end

	if not vmPivotOffsetCache or vm ~= lastVM then
		vmPivotOffsetCache = vm:GetPivot():Inverse() * vm.PrimaryPart.CFrame
		lastVM = vm
	end
	pivotToPrimaryOffset = vmPivotOffsetCache

	local camera = workspace.CurrentCamera
	if not camera then return end

	local velocity = RootPart.AssemblyLinearVelocity
	local horizontalSpeed = math.sqrt(velocity.X * velocity.X + velocity.Z * velocity.Z)

	local mouseDelta = UserInputService:GetMouseDelta()

	local isSprinting = Character:GetAttribute("IsSprinting") == true
	local isSliding = Character:GetAttribute("IsSliding") == true
	local isProne = Character:GetAttribute("IsProne") == true

	local mX = math.clamp(mouseDelta.X * 0.003, -SWAY_LIMIT, SWAY_LIMIT)
	local mY = math.clamp(mouseDelta.Y * 0.003, -SWAY_LIMIT, SWAY_LIMIT)

	local localVel = RootPart.CFrame:VectorToObjectSpace(velocity)
	local strafeSway = math.clamp(-localVel.X * 0.002, -0.1, 0.1)

	local damp = 1 - math.exp(-SWAY_SPEED * dt)
	swayPos = Vector3.new(
		swayPos.X + (mX - swayPos.X) * damp,
		swayPos.Y + (-mY - swayPos.Y) * damp,
		swayPos.Z + (0 - swayPos.Z) * damp
	)
	swayRot = Vector3.new(
		swayRot.X + (mY - swayRot.X) * damp,
		swayRot.Y + (mX - swayRot.Y) * damp,
		swayRot.Z + (strafeSway - swayRot.Z) * damp
	)

	local swayCurrent = CFrame.new(swayPos) * CFrame.Angles(swayRot.X, swayRot.Y, swayRot.Z)

	local humanoidState = Humanoid:GetState()
	local grounded = humanoidState ~= Enum.HumanoidStateType.Freefall and humanoidState ~= Enum.HumanoidStateType.Jumping

	if horizontalSpeed > 1 and grounded then
		walkTime += dt * BOB_FREQ * (horizontalSpeed / 16)

		local currentAmp = (isSprinting or isSliding) and (BOB_AMP * 1.5)
			or (isProne and (BOB_AMP * 0.5) or BOB_AMP)

		local xBob = math.cos(walkTime * 0.5) * currentAmp
		local yBob = math.abs(math.sin(walkTime)) * currentAmp

		local bobDamp = 1 - math.exp(-BOB_DAMP * dt)
		bobPos = Vector3.new(
			bobPos.X + (xBob - bobPos.X) * bobDamp,
			bobPos.Y + (yBob - bobPos.Y) * bobDamp,
			bobPos.Z + (0 - bobPos.Z) * bobDamp
		)
		bobRot = Vector3.new(
			bobRot.X + (math.rad(yBob * 5) - bobRot.X) * bobDamp,
			bobRot.Y + (math.rad(xBob * 5) - bobRot.Y) * bobDamp,
			bobRot.Z + (0 - bobRot.Z) * bobDamp
		)
	else
		walkTime += dt * 2
		local idleY = math.sin(walkTime) * 0.02

		local idleDamp = 1 - math.exp(-IDLE_BOB_DAMP * dt)
		bobPos = Vector3.new(
			bobPos.X + (0 - bobPos.X) * idleDamp,
			bobPos.Y + (idleY - bobPos.Y) * idleDamp,
			bobPos.Z + (0 - bobPos.Z) * idleDamp
		)
		bobRot = Vector3.new(
			bobRot.X + (0 - bobRot.X) * idleDamp,
			bobRot.Y + (0 - bobRot.Y) * idleDamp,
			bobRot.Z + (0 - bobRot.Z) * idleDamp
		)
	end

	local bobCurrent = CFrame.new(bobPos) * CFrame.Angles(bobRot.X, bobRot.Y, bobRot.Z)

	if wasInAir and grounded then
		jumpOffset = math.clamp(lastYVel * 0.015, -0.8, 0)
	end

	jumpOffset = jumpOffset + (0 - jumpOffset) * (1 - math.exp(-15 * dt))

	wasInAir = not grounded
	lastYVel = velocity.Y

	local dropCFrame = CFrame.new(0, jumpOffset, 0)
		* CFrame.Angles(math.rad(jumpOffset * -15), 0, 0)

	local targetPosX, targetPosY, targetPosZ = 0, 0, 0
	local targetRotX, targetRotY, targetRotZ = 0, 0, 0

	if isSliding then
		targetPosY, targetPosZ = -0.2, 0.2
	elseif isSprinting and horizontalSpeed > 1 then
		targetPosY = 0.1
		targetRotX, targetRotY, targetRotZ = math.rad(-10), math.rad(15), math.rad(-5)
	elseif isProne then
		targetPosY, targetPosZ = -0.3, 0.1
	end

	local poseDamp = 1 - math.exp(-POSE_DAMP * dt)
	posePos = Vector3.new(
		posePos.X + (targetPosX - posePos.X) * poseDamp,
		posePos.Y + (targetPosY - posePos.Y) * poseDamp,
		posePos.Z + (targetPosZ - posePos.Z) * poseDamp
	)
	poseRot = Vector3.new(
		poseRot.X + (targetRotX - poseRot.X) * poseDamp,
		poseRot.Y + (targetRotY - poseRot.Y) * poseDamp,
		poseRot.Z + (targetRotZ - poseRot.Z) * poseDamp
	)

	local currentPose = CFrame.new(posePos) * CFrame.Angles(poseRot.X, poseRot.Y, poseRot.Z)

	local finalCFrame = camera.CFrame * VMState.reloadOffset * currentPose * swayCurrent * bobCurrent * dropCFrame

	vm:PivotTo(finalCFrame * pivotToPrimaryOffset:Inverse())
end)

if Player.Character then
	onCharacterAdded(Player.Character)
end

characterAddedConn = Player.CharacterAdded:Connect(onCharacterAdded)

script.Destroying:Connect(function()
	if childAddedConn then childAddedConn:Disconnect() end
	if childRemovedConn then childRemovedConn:Disconnect() end
	if characterAddedConn then characterAddedConn:Disconnect() end
	if renderSteppedConn then renderSteppedConn:Disconnect() end
end)