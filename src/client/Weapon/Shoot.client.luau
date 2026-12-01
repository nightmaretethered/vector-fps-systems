local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local Player = Players.LocalPlayer
local Tool = script.Parent

local PlayerGui = Player:WaitForChild("PlayerGui")
local camera = workspace.CurrentCamera
local RemoteEvents = ReplicatedStorage:WaitForChild("RemoteEvents")
local DamageBullet = RemoteEvents:WaitForChild("DamageBullet")
local SyncWeaponAnim = RemoteEvents:WaitForChild("SyncWeaponAnim")
local VMState = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("VMState"))
local CombatFX = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("CombatFX"))
local MobileInput = require(ReplicatedStorage:WaitForChild("ModuleScripts"):WaitForChild("MobileInput"))

local baseSensitivity = nil

local handle = Tool:WaitForChild("Handle", 5)
local soundMaster = game:GetService("SoundService"):FindFirstChild("Master")
local ShootSound = soundMaster and soundMaster:FindFirstChild("Shoot")
local ReloadSound = soundMaster and soundMaster:FindFirstChild("Reload")

local BULLET_SPEED = 3000
local BULLET_MAX_RANGE = 2000
local SCOPE_FOV = 40

Tool:SetAttribute("IsScoped", false)

local ShootTime, ReloadTime = 0.7, 0.8
local TWEEN_DOWN_TIME = 0.4
local TWEEN_UP_TIME = 0.3


local VM_MAX_DEPTH = 5

local VM_HALF_HEIGHT = 5
local Debounce, IsScoped = false, false
local ScopeGui, leftFrame, rightFrame, scopeImage
local AimCursor = PlayerGui:WaitForChild("AimCursor", 5)
if not AimCursor then
	AimCursor = {Enabled = false} -- StarterGui.AimCursor missing: harmless stand-in
end

local animIDs = {
	ScopeIdle = "rbxassetid://118661625823092",
	Shoot = "rbxassetid://111374998137097",
	Reload = "rbxassetid://110978511418618",
	Inspect = "rbxassetid://81677185248641",
}

local animPriorities = {
	ScopeIdle = Enum.AnimationPriority.Action,
	Shoot = Enum.AnimationPriority.Action2,
	Reload = Enum.AnimationPriority.Action2,
	Inspect = Enum.AnimationPriority.Action2,
}

local animLooped = {
	ScopeIdle = true,
	Shoot = false,
	Reload = false,
	Inspect = false,
}

local loadedAnims = {}
local inputConnections = {}
local activeTweens = {}

local bulletsFolder = workspace:FindFirstChild("Bullets")
if not bulletsFolder then
	bulletsFolder = Instance.new("Folder")
	bulletsFolder.Name = "Bullets"
	bulletsFolder.Parent = workspace
end

local DEFAULT_BULLET_COLOR = Color3.fromRGB(255, 200, 0)


local function getBulletColor()
	local equippedSniperValue = Player:FindFirstChild("EquippedSniper")
	local sniperName = (equippedSniperValue and equippedSniperValue.Value ~= "") and equippedSniperValue.Value or "DefaultSniper"

	local AvailableSnipers = ReplicatedStorage:FindFirstChild("AvailableSnipersToBePurchased")
	local SpecialBadgeSnipers = ReplicatedStorage:FindFirstChild("SpecialBadgeSnipers")
	local sniperSource = (AvailableSnipers and AvailableSnipers:FindFirstChild(sniperName)) or (SpecialBadgeSnipers and SpecialBadgeSnipers:FindFirstChild(sniperName))
	if not sniperSource then
		return DEFAULT_BULLET_COLOR
	end

	if sniperSource:IsA("MeshPart") then
		return sniperSource.Color
	elseif sniperSource:IsA("Model") then
		local scopePart = sniperSource:FindFirstChild("Scope", true)
		if scopePart and scopePart:IsA("BasePart") then
			return scopePart.Color
		end
	end

	return DEFAULT_BULLET_COLOR
end

local BulletTemplate = ReplicatedStorage:WaitForChild("Bullet", 5)

local function spawnBullet(origin, direction)
	local visualParams = RaycastParams.new()
	visualParams.FilterType = Enum.RaycastFilterType.Exclude
	visualParams.FilterDescendantsInstances = { Player.Character, camera }

	local dirUnit = direction.Unit
	local visualHit = workspace:Raycast(origin, dirUnit * BULLET_MAX_RANGE, visualParams)
	local endPosition = visualHit and visualHit.Position or (origin + dirUnit * BULLET_MAX_RANGE)

	local distance = (endPosition - origin).Magnitude
	if distance < 0.1 then return end

	local bullet = BulletTemplate:Clone()
	bullet.Name = "BulletTracer"
	bullet.Anchored = true
	bullet.CanCollide = false
	bullet.CanQuery = false
	bullet.CastShadow = false
	bullet.Material = Enum.Material.Neon
	bullet.Color = getBulletColor()
	local vm = VMState.activeVM
	local GunVisual = vm and vm:FindFirstChild("GunVisual")
	if not GunVisual then return end
	local attachment = GunVisual:FindFirstChild("MuzzleAttachment", true) or GunVisual:FindFirstChild("Attachment")
	if not attachment then return end
	bullet.CFrame = attachment.WorldCFrame
	CombatFX.MuzzleFlash(attachment.WorldCFrame, bullet.Color)

	bullet.Parent = bulletsFolder

	local duration = math.max(distance / BULLET_SPEED, 0.05)

	local tweenInfo = TweenInfo.new(duration, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut)
	local tween = TweenService:Create(bullet, tweenInfo, {
		CFrame = CFrame.lookAt(endPosition, endPosition + dirUnit) * CFrame.new(0, 0, -1)
	})
	tween:Play()
	Debris:AddItem(bullet, duration + 0.1)
end


local function clearLoadedAnims()
	for _, track in pairs(loadedAnims) do
		track:Stop()
		track:Destroy()
	end
	table.clear(loadedAnims)
end

local function loadVMAnims(vm)
	clearLoadedAnims()
	local AnimationController = vm:WaitForChild("AnimationController")
	local animator = AnimationController:FindFirstChildOfClass("Animator") or Instance.new("Animator", AnimationController)

	for name, id in pairs(animIDs) do
		local anim = Instance.new("Animation")
		anim.AnimationId = id
		local track = animator:LoadAnimation(anim)
		track.Priority = animPriorities[name] or Enum.AnimationPriority.Action
		track.Looped = animLooped[name] or false
		loadedAnims[name] = track
	end
end

local function resolveGUI()
	ScopeGui = PlayerGui:WaitForChild("ScopeGui", 5)
	if not ScopeGui then return end

	local frames = {}
	local mainFrame = ScopeGui:FindFirstChild("Frame")
	if not mainFrame then return end

	for _, v in ipairs(mainFrame:GetChildren()) do
		if v:IsA("Frame") then
			table.insert(frames, v)
		elseif v:IsA("ImageLabel") then
			scopeImage = v
		end
	end

	table.sort(frames, function(a, b) return a.AbsolutePosition.X < b.AbsolutePosition.X end)
	leftFrame, rightFrame = frames[1], frames[2]
end

local function killTweens()
	for _, t in ipairs(activeTweens) do
		if t.PlaybackState == Enum.PlaybackState.Playing then t:Cancel() end
	end
	table.clear(activeTweens)
end

local function tween(instance, info, props)
	local t = TweenService:Create(instance, info, props)
	table.insert(activeTweens, t)
	t:Play()

	t.Completed:Once(function()
		local index = table.find(activeTweens, t)
		if index then table.remove(activeTweens, index) end
	end)

	return t
end

local cachedVMParts = nil

local function getVMParts()
	local vm = VMState.activeVM
	if not vm or not vm.Parent then return nil end
	if not cachedVMParts then
		cachedVMParts = {}
		for _, p in ipairs(vm:GetDescendants()) do
			if p:IsA("BasePart") then
				table.insert(cachedVMParts, p)
			end
		end
	end
	return cachedVMParts
end

local function isScopeToggleMode()
	local val = Player:FindFirstChild("ToggleScope")
	return val ~= nil and val:IsA("StringValue") and val.Value == "Toggle"
end

local function scopeIn()
	if IsScoped then return end
	IsScoped = true
	Tool:SetAttribute("IsScoped", true)
	local adsSens = Player:GetAttribute("ADSMouseSensitivity")
	if adsSens then
		UserInputService.MouseDeltaSensitivity = adsSens
	end
	killTweens()
	tween(camera, TweenInfo.new(0.2, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {FieldOfView = SCOPE_FOV})
	local vmParts = getVMParts()
	if vmParts then
		for _, p in ipairs(vmParts) do
			p.LocalTransparencyModifier = 1
		end
	end

	if not ScopeGui then return end
	ScopeGui.Enabled = true
	AimCursor.Enabled = false

	local info = TweenInfo.new(0.15, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
	if leftFrame then
		leftFrame.BackgroundTransparency = 1
		tween(leftFrame, info, {BackgroundTransparency = 0.1})
	end
	if rightFrame then
		rightFrame.BackgroundTransparency = 1
		tween(rightFrame, info, {BackgroundTransparency = 0.1})
	end
	if scopeImage then
		scopeImage.ImageTransparency = 1
		tween(scopeImage, info, {ImageTransparency = 0.1})
	end

	local vpFrame = PlayerGui:FindFirstChild("ViewPortFrame")
	if vpFrame and vpFrame:FindFirstChild("ViewportFrame") then
		vpFrame.ViewportFrame.Visible = false
	end
end

local function scopeOut()
	if not IsScoped then return end
	IsScoped = false
	Tool:SetAttribute("IsScoped", false)
	UserInputService.MouseDeltaSensitivity = baseSensitivity
	killTweens()

	local vmParts = getVMParts()
	if vmParts then
		for _, p in ipairs(vmParts) do
			p.LocalTransparencyModifier = 0
		end
	end

	local vpFrame = PlayerGui:FindFirstChild("ViewPortFrame")
	if vpFrame and vpFrame:FindFirstChild("ViewportFrame") then
		vpFrame.ViewportFrame.Visible = true
	end

	if not ScopeGui then return end
	local info = TweenInfo.new(0.1, Enum.EasingStyle.Sine, Enum.EasingDirection.In)
	if scopeImage then tween(scopeImage, info, {ImageTransparency = 1}) end
	if leftFrame then tween(leftFrame, info, {BackgroundTransparency = 1}) end
	local last = rightFrame and tween(rightFrame, info, {BackgroundTransparency = 1})

	if last then
		last.Completed:Once(function()
			if not IsScoped then
				ScopeGui.Enabled = false
				AimCursor.Enabled = true
			end
		end)
	else
		ScopeGui.Enabled = false
		AimCursor.Enabled = true
	end
end

local recoilScriptId = tostring(math.random(100000, 999999))
local recoilCount = 0
local recoilActive = false

local function applyRecoil()
	if recoilActive then return end
	recoilActive = true
	recoilCount += 1
	local bindName = "SniperRecoil_" .. recoilScriptId .. "_" .. recoilCount

	local baseKickMultiplier = IsScoped and 0.4 or 1.0
	local targetVertical = (math.random(35, 48) / 10) * baseKickMultiplier
	local targetHorizontal = (math.random(-15, 15) / 10) * baseKickMultiplier
	local kickDuration = 0.05
	local recoveryDuration = 0.18
	local totalDuration = kickDuration + recoveryDuration
	local elapsed = 0
	local lastV, lastH = 0, 0

	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value + 2, function(dt)
		elapsed += dt

		local currentV, currentH

		if elapsed <= kickDuration then
			local t = math.min(elapsed / kickDuration, 1)
			local smoothT = 1 - (1 - t) * (1 - t)
			currentV = targetVertical * smoothT
			currentH = targetHorizontal * smoothT
		else
			local recoveryElapsed = elapsed - kickDuration
			local t = math.min(recoveryElapsed / recoveryDuration, 1)
			local smoothT = math.sin(t * (math.pi / 2))
			local returnV = targetVertical * 0.82
			local returnH = targetHorizontal * 0.82
			currentV = targetVertical - (returnV * smoothT)
			currentH = targetHorizontal - (returnH * smoothT)
		end

		camera.CFrame = camera.CFrame * CFrame.Angles(math.rad(currentV - lastV), math.rad(currentH - lastH), 0)
		lastV, lastH = currentV, currentH

		if elapsed >= totalDuration then
			RunService:UnbindFromRenderStep(bindName)
			recoilActive = false
		end
	end)
end

local function easeOutQuad(t)
	return 1 - (1 - t) * (1 - t)
end





local function computeReloadDownOffset()
	local fov = math.clamp(camera.FieldOfView, 1, 120)
	local halfFovRad = math.rad(fov / 2)
	local yOffset = -(VM_MAX_DEPTH * math.tan(halfFovRad) + VM_HALF_HEIGHT)
	return CFrame.new(0, yOffset, 1) * CFrame.Angles(math.rad(15), 0, 0)
end

local function lerpReloadOffset(targetCFrame, duration)
	local startCFrame = VMState.reloadOffset
	local elapsed = 0
	while elapsed < duration do
		local dt = task.wait()
		elapsed += dt
		local alpha = math.min(elapsed / duration, 1)
		VMState.reloadOffset = startCFrame:Lerp(targetCFrame, easeOutQuad(alpha))
	end
	VMState.reloadOffset = targetCFrame
end


local function shoot()
	if Debounce then return end
	local character = Player.Character
	if not character then return end
	if Tool.Parent ~= character then return end
	
	
	Debounce = true
	
	if loadedAnims.Shoot then loadedAnims.Shoot:Play() end
	if ShootSound then ShootSound:Play() end
	
	local vpCenter = camera.ViewportSize / 2
	local aimRay = camera:ViewportPointToRay(vpCenter.X, vpCenter.Y)
	
	spawnBullet(aimRay.Origin, aimRay.Direction)
	DamageBullet:FireServer(aimRay.Origin, aimRay.Direction)

	task.spawn(applyRecoil)

	
	local reloadDownOffset = computeReloadDownOffset()
	task.spawn(function()
		lerpReloadOffset(reloadDownOffset, TWEEN_DOWN_TIME)
	end)

	task.wait(ShootTime)

	if Tool.Parent == character then
		if loadedAnims.Reload then loadedAnims.Reload:Play() end
		if ReloadSound then ReloadSound:Play() end
		SyncWeaponAnim:FireServer(Tool.Name, "Reload_3P", true)
	end

	task.wait(ReloadTime)

	
	lerpReloadOffset(CFrame.new(), TWEEN_UP_TIME)

	Debounce = false
end

local mobileConns = {}
local function onMobileAction(name, fn)
	table.insert(mobileConns, MobileInput.OnAction(name, fn))
end

Tool.AncestryChanged:Connect(function()
	if not Tool:IsDescendantOf(game) then
		for _, c in ipairs(mobileConns) do c:Disconnect() end
		table.clear(mobileConns)
	end
end)

local equippedFlag = false

local function onEquipped()
	if equippedFlag then return end
	
	equippedFlag = true
	VMState.reloadOffset = CFrame.new()
	baseSensitivity = UserInputService.MouseDeltaSensitivity
	Player:SetAttribute("BaseMouseSensitivity", baseSensitivity)
	UserInputService.MouseIconEnabled = false
	UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
	AimCursor.Enabled = true
	local vpScreenGui = PlayerGui:FindFirstChild("ViewPortFrame")
	if vpScreenGui then
		vpScreenGui.Enabled = true
		local vpFrame = vpScreenGui:FindFirstChild("ViewportFrame")
		if vpFrame then
			vpFrame.Visible = true
			vpFrame.Interactable = false
		end
	end

	resolveGUI()

	task.spawn(function()
		local vm = VMState.activeVM
		if not vm then
			local elapsed = 0
			while not VMState.activeVM and elapsed < 5 do
				task.wait(0.1)
				elapsed += 0.1
			end
			vm = VMState.activeVM
		end
		if vm then
			loadVMAnims(vm)
		end
	end)
	
	UserInputService.InputBegan:Connect(function(i, g)
		
		if g then return end
		if i.UserInputType == Enum.UserInputType.MouseButton1 then
			
			shoot()
			
		elseif i.UserInputType == Enum.UserInputType.MouseButton2 then
			if Tool.Parent ~= Player.Character then return end
			if isScopeToggleMode() then
				-- Toggle mode: each RMB click flips the scope state
				if IsScoped then
					scopeOut()
					if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Stop(0.1) end
					SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", false)
				else
					scopeIn()
					if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Play(0.1) end
					SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", true)
				end
			else
				scopeIn()
				if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Play(0.1) end
				SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", true)
			end
		elseif i.KeyCode == Enum.KeyCode.X then
			if not Debounce then
				if loadedAnims.Inspect then loadedAnims.Inspect:Play() end
				SyncWeaponAnim:FireServer(Tool.Name, "Inspect_3P", true)
			end
		end
	end)

	UserInputService.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton2 then
			-- In Toggle mode the scope stays until the next RMB click;
			-- releasing the button only scopes out in Hold mode.
			if not isScopeToggleMode() then
				scopeOut()
				if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Stop(0.1) end
				SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", false)
			end
		end
		if Tool.Parent == Player.Character then
			UserInputService.MouseIconEnabled = false
			if not IsScoped then AimCursor.Enabled = true end
		end
	end)

	
	onMobileAction("Shoot", function()
		if Tool.Parent == Player.Character then
			shoot()
		end
	end)

	onMobileAction("ScopeIn", function()
		if Tool.Parent == Player.Character then
			if isScopeToggleMode() then
				-- Toggle mode: each tap flips the scope state
				if IsScoped then
					scopeOut()
					if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Stop(0.1) end
					SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", false)
				else
					scopeIn()
					if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Play(0.1) end
					SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", true)
				end
			else
				scopeIn()
				if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Play(0.1) end
				SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", true)
			end
		end
	end)

	onMobileAction("ScopeOut", function()
		-- In Toggle mode the scope stays until the next tap;
		-- releasing the button only scopes out in Hold mode.
		if isScopeToggleMode() then return end
		if Tool.Parent == Player.Character then
			scopeOut()
			if loadedAnims.ScopeIdle then loadedAnims.ScopeIdle:Stop(0.1) end
			SyncWeaponAnim:FireServer(Tool.Name, "Scope_3P", false)
		end
	end)
end


-- Wire the weapon the moment it is equipped (the old 0.1s polling loop
-- added up to 100ms of input delay after every spawn and ran forever)
Tool.Equipped:Connect(function()
	if not equippedFlag then
		task.defer(onEquipped)
	end
end)
if Player.Character and Tool.Parent == Player.Character then
	task.defer(onEquipped)
end