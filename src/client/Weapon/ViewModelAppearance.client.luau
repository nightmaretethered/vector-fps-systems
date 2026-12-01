local Player = game:GetService("Players").LocalPlayer
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local camera = workspace.CurrentCamera

local VMState = require(ReplicatedStorage.ModuleScripts:WaitForChild("VMState"))
local Tool = script.Parent
local viewModelTemplate = ReplicatedStorage:WaitForChild("ViewModel")
local AvailableSnipers = ReplicatedStorage:WaitForChild("AvailableSnipersToBePurchased")
local SpecialBadgeSnipers = ReplicatedStorage:WaitForChild("SpecialBadgeSnipers")
local equippedSniperValue = Player:WaitForChild("EquippedSniper")
local WeaponCFramesModuleScript = require(ReplicatedStorage.ModuleScripts.WeaponCFrames)
local CamoSystem = require(ReplicatedStorage.ModuleScripts:WaitForChild("CamoSystem"))
local Players = game:GetService("Players")
local equipped = false
local playerGui = Player:WaitForChild("PlayerGui")
local viewportFrame

local currentHandle = nil
local currentWeaponName = nil
local cachedRootPart = nil
local cachedToolParts = nil
local cachedVMParts = nil

local equippedSniperConn, renderSteppedConn
local deathConn = nil
local vfxClone = nil
local roarBurstThread = nil
local wasScoped = false

local function copyAppearanceOnce(vm, char)
	local copied = false

	local bodyColors = char:FindFirstChildOfClass("BodyColors")
	if bodyColors then
		local vmBodyColors = vm:FindFirstChildOfClass("BodyColors")
		if not vmBodyColors then
			vmBodyColors = Instance.new("BodyColors")
			vmBodyColors.Parent = vm
		end
		vmBodyColors.HeadColor3 = bodyColors.HeadColor3
		vmBodyColors.LeftArmColor3 = bodyColors.LeftArmColor3
		vmBodyColors.RightArmColor3 = bodyColors.RightArmColor3
		vmBodyColors.LeftLegColor3 = bodyColors.LeftLegColor3
		vmBodyColors.RightLegColor3 = bodyColors.RightLegColor3
		vmBodyColors.TorsoColor3 = bodyColors.TorsoColor3
		copied = true
	end

	local shirt = char:FindFirstChildOfClass("Shirt")
	if shirt then
		local vmShirt = vm:FindFirstChildOfClass("Shirt")
		if not vmShirt then
			vmShirt = Instance.new("Shirt")
			vmShirt.Parent = vm
		end
		vmShirt.ShirtTemplate = shirt.ShirtTemplate
		copied = true
	end

	local pants = char:FindFirstChildOfClass("Pants")
	if pants then
		local vmPants = vm:FindFirstChildOfClass("Pants")
		if not vmPants then
			vmPants = Instance.new("Pants")
			vmPants.Parent = vm
		end
		vmPants.PantsTemplate = pants.PantsTemplate
		copied = true
	end

	-- Fallback for R15 characters where arm color lives on the BasePart itself,
	-- not BodyColors (BodyColors only reliably drives R6 limbs)
	local charRightArm = char:FindFirstChild("RightHand") or char:FindFirstChild("Right Arm")
	local vmRightArm = vm:FindFirstChild("RightHand") or vm:FindFirstChild("Right Arm")
	if charRightArm and vmRightArm and charRightArm:IsA("BasePart") and vmRightArm:IsA("BasePart") then
		vmRightArm.Color = charRightArm.Color
		copied = true
	end
	local charLeftArm = char:FindFirstChild("LeftHand") or char:FindFirstChild("Left Arm")
	local vmLeftArm = vm:FindFirstChild("LeftHand") or vm:FindFirstChild("Left Arm")
	if charLeftArm and vmLeftArm and charLeftArm:IsA("BasePart") and vmLeftArm:IsA("BasePart") then
		vmLeftArm.Color = charLeftArm.Color
		copied = true
	end

	return copied
end

local function syncAppearance(vm)
	if not vm or not vm.Parent then return end
	local char = Player.Character
	if not char then
		local elapsed = 0
		while not Player.Character and elapsed < 3 do
			task.wait(0.1)
			elapsed += 0.1
		end
		char = Player.Character
	end
	if not char then return end

	local success = copyAppearanceOnce(vm, char)
	if not success then
		task.spawn(function()
			for _ = 1, 15 do
				task.wait(0.25)
				if not vm or not vm.Parent then return end
				if not Player.Character or Player.Character ~= char then return end
				if copyAppearanceOnce(vm, char) then
					break
				end
			end
		end)
	end
end

local function AttachGunVisual(vm, sniperName)
	local existingVisual = vm:FindFirstChild("GunVisual")
	if existingVisual then existingVisual:Destroy() end

	local existingHandle = vm:FindFirstChild("Handle")
	if existingHandle then existingHandle:Destroy() end

	local gunSource = AvailableSnipers:FindFirstChild(sniperName)
		or SpecialBadgeSnipers:FindFirstChild(sniperName)
		or AvailableSnipers:FindFirstChild("DefaultSniper")
	if not gunSource then
		warn("No gun source found for: " .. tostring(sniperName))
		return nil
	end

	local resolvedName = gunSource.Name
	local rightArm = vm:FindFirstChild("Right Arm")
	local gunClone = gunSource:Clone()
	gunClone.Name = "GunVisual"
	pcall(CamoSystem.Apply, gunClone, CamoSystem.GetCamo(Player, resolvedName))

	local handlePart

	if gunClone:IsA("BasePart") then
		handlePart = gunClone
		handlePart.Name = "Handle"
		handlePart.Anchored = false
		handlePart.CanCollide = false
		if rightArm then
			handlePart.CFrame = WeaponCFramesModuleScript.WeaponCFrame(resolvedName, rightArm.CFrame)
		end
		handlePart.Parent = vm
	elseif gunClone:IsA("Model") then
		handlePart = gunClone:FindFirstChild("Handle", true)
		if not handlePart then
			warn("No Handle found inside gun source: " .. gunSource:GetFullName())
			gunClone:Destroy()
			return nil
		end

		gunClone.PrimaryPart = handlePart

		-- A muzzle Attachment parented straight to the Model never moves with the gun.
		-- Re-home it onto a real (non-handle) part, keeping its offset, so tracers start at the barrel.
		if not gunClone:FindFirstChild("MuzzleAttachment", true) then
			local looseAtt = gunClone:FindFirstChild("Attachment")
			if looseAtt and looseAtt:IsA("Attachment") and not looseAtt.Parent:IsA("BasePart") then
				local host
				for _, d in ipairs(gunClone:GetDescendants()) do
					if d:IsA("BasePart") and d ~= handlePart then host = d break end
				end
				if host then
					local worldCF = looseAtt.WorldCFrame
					looseAtt.Name = "MuzzleAttachment"
					looseAtt.Parent = host
					looseAtt.CFrame = host.CFrame:ToObjectSpace(worldCF)
				end
			end
		end

		for _, part in ipairs(gunClone:GetDescendants()) do
			if part:IsA("BasePart") then
				part.Anchored = false
				part.CanCollide = false
			end
		end

		if rightArm then
			gunClone:PivotTo(WeaponCFramesModuleScript.WeaponCFrame(resolvedName, rightArm.CFrame))
		end
		gunClone.Parent = vm
		handlePart.Parent = vm
	else
		gunClone:Destroy()
		return nil
	end

	local forgun = rightArm and rightArm:FindFirstChild("Forgun")

	if forgun then
		forgun.C0 = WeaponCFramesModuleScript.GetOffset(resolvedName)
		forgun.C1 = CFrame.new()
		forgun.Part1 = handlePart
		forgun.Enabled = true
	end

	currentHandle = handlePart
	currentWeaponName = resolvedName

	return handlePart
end

local function createVFXClone(sniperName)
	if vfxClone then vfxClone:Destroy() vfxClone = nil end
	if roarBurstThread then task.cancel(roarBurstThread) roarBurstThread = nil end

	local gunSource = AvailableSnipers:FindFirstChild(sniperName)
		or SpecialBadgeSnipers:FindFirstChild(sniperName)
		or AvailableSnipers:FindFirstChild("DefaultSniper")
	if not gunSource or not gunSource:IsA("Model") then return end

	vfxClone = gunSource:Clone()
	vfxClone.Name = "VFXClone"

	local scriptChild = vfxClone:FindFirstChildOfClass("Script")
	if scriptChild then scriptChild:Destroy() end

	for _, descendant in ipairs(vfxClone:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Transparency = 1
			descendant.Anchored = true
			descendant.CanCollide = false
			descendant.CastShadow = false
		end
	end

	local handle = vfxClone:FindFirstChild("Handle", true)
	if handle then
		vfxClone.PrimaryPart = handle
	end

	vfxClone.Parent = workspace
	wasScoped = false

	roarBurstThread = task.spawn(function()
		while vfxClone and vfxClone.Parent do
			task.wait(math.random(4, 7))
			if not vfxClone or not vfxClone.Parent then break end
			for _, instance in ipairs(vfxClone:GetDescendants()) do
				if instance:IsA("ParticleEmitter") and instance.Name == "RoarBurstVFX" then
					instance:Emit(18)
				end
			end
		end
	end)
end

local function setupGun()
	if not VMState.activeVM then return end
	local sniperName = (equippedSniperValue.Value ~= "") and equippedSniperValue.Value or "DefaultSniper"
	AttachGunVisual(VMState.activeVM, sniperName)
	createVFXClone(sniperName)
end

local function onEquipped()
	equipped = true
	VMState.Equipped = true
	Player.CameraMode = Enum.CameraMode.LockFirstPerson
	if VMState.activeVM then VMState.activeVM:Destroy() end
	VMState.activeVM = viewModelTemplate:Clone()
	syncAppearance(VMState.activeVM)

	-- Deferred re-sync as a safety net for slow-loading appearance
	task.spawn(function()
		task.wait(1)
		if VMState.Equipped and VMState.activeVM then
			syncAppearance(VMState.activeVM)
		end
	end)

	-- Ensure ViewPortFrame ScreenGui is always enabled
	local viewPortScreenGui = playerGui:FindFirstChild("ViewPortFrame")
	if viewPortScreenGui then
		viewPortScreenGui.Enabled = true
	end
	local vpScreenGui = playerGui:FindFirstChild("ViewPortFrame")
	if not vpScreenGui then
		if VMState.activeVM then VMState.activeVM:Destroy() VMState.activeVM = nil end
		equipped = false
		return
	end
	viewportFrame = vpScreenGui:FindFirstChild("ViewportFrame")
	if not viewportFrame then
		if VMState.activeVM then VMState.activeVM:Destroy() VMState.activeVM = nil end
		equipped = false
		return
	end
	viewportFrame.CurrentCamera = camera
	VMState.activeVM.Parent = viewportFrame

	setupGun()

	cachedToolParts = {}
	for _, p in ipairs(Tool:GetDescendants()) do
		if p:IsA("BasePart") then
			p.LocalTransparencyModifier = 1
			table.insert(cachedToolParts, p)
		end
	end
	VMState.activeVM:ScaleTo(1)
	cachedRootPart = VMState.activeVM.PrimaryPart or VMState.activeVM:FindFirstChild("HumanoidRootPart") or VMState.activeVM:FindFirstChild("Head")
	cachedVMParts = {}
	for _, p in ipairs(VMState.activeVM:GetDescendants()) do
		if p:IsA("BasePart") and p ~= cachedRootPart then
			table.insert(cachedVMParts, p)
		end
	end
	-- Listen for character death to clean up VM and VFX
	if deathConn then deathConn:Disconnect() deathConn = nil end
	local char = Player.Character
	if char then
		local hum = char:FindFirstChildOfClass("Humanoid")
		if hum then
			-- inside Tool.Equipped, where deathConn is created:
			deathConn = hum.Died:Connect(function()
				if vfxClone then vfxClone:Destroy() vfxClone = nil end
				if roarBurstThread then task.cancel(roarBurstThread) roarBurstThread = nil end
				if VMState.activeVM then VMState.activeVM:Destroy() VMState.activeVM = nil end
				VMState.Equipped = false
				VMState.reloadOffset = CFrame.new()
				Player.CameraMode = Enum.CameraMode.Classic
			end)
		end
	end

	ReplicatedStorage.RemoteEvents.EquipWeapon:FireServer(Tool.Name)
end

Tool.Equipped:Connect(onEquipped)

-- Handle case where tool was already equipped before script started running
if Player.Character and Tool.Parent == Player.Character then
	task.spawn(onEquipped)
end

equippedSniperConn = equippedSniperValue.Changed:Connect(function()
	if equipped then
		setupGun()
	end
end)

-- Re-skin the held gun when its camo is changed in the Locker
local camoConns = {}
local function watchCamoValue(v)
	if v:IsA("StringValue") then
		table.insert(camoConns, v.Changed:Connect(function()
			if equipped and v.Name == ((equippedSniperValue.Value ~= "") and equippedSniperValue.Value or "DefaultSniper") then
				setupGun()
			end
		end))
	end
end
task.spawn(function()
	local camosFolder = Player:WaitForChild("Camos", 30)
	if not camosFolder or not script.Parent then return end
	for _, v in ipairs(camosFolder:GetChildren()) do
		watchCamoValue(v)
	end
	table.insert(camoConns, camosFolder.ChildAdded:Connect(function(v)
		watchCamoValue(v)
		if equipped then setupGun() end
	end))
end)
script.Destroying:Connect(function()
	for _, c in ipairs(camoConns) do c:Disconnect() end
end)
Tool.Unequipped:Connect(function()
	equipped = false
	VMState.Equipped = false
	if VMState.activeVM then
		VMState.activeVM:Destroy()
		VMState.activeVM = nil
	end
	if vfxClone then vfxClone:Destroy() vfxClone = nil end
	if roarBurstThread then task.cancel(roarBurstThread) roarBurstThread = nil end
	currentHandle = nil
	currentWeaponName = nil
	cachedRootPart = nil
	cachedToolParts = nil
	cachedVMParts = nil
	ReplicatedStorage.RemoteEvents.UnequipWeapon:FireServer(Tool.Name)
	Player.CameraMode = Enum.CameraMode.Classic
end)

script.Destroying:Connect(function()
	if equippedSniperConn then equippedSniperConn:Disconnect() end
	if renderSteppedConn then renderSteppedConn:Disconnect() end
	if deathConn then deathConn:Disconnect() end
	if vfxClone then vfxClone:Destroy() end
	if roarBurstThread then task.cancel(roarBurstThread) end
end)

renderSteppedConn = RunService.RenderStepped:Connect(function()
	if not VMState.Equipped or not VMState.activeVM then return end
	if not cachedVMParts or not cachedToolParts then return end

	if viewportFrame and viewportFrame.CurrentCamera then
		viewportFrame.CurrentCamera.CFrame = camera.CFrame - camera.CFrame.LookVector
	end

	local rootPart = cachedRootPart

	-- Only write when a value actually differs (these run every frame)
	if rootPart then
		if not rootPart.Anchored then rootPart.Anchored = true end
		if rootPart.Transparency ~= 1 then rootPart.Transparency = 1 end
		if rootPart.LocalTransparencyModifier ~= 1 then rootPart.LocalTransparencyModifier = 1 end
	end

	local isScoped = Tool:GetAttribute("IsScoped")

	if not isScoped then
		for _, part in ipairs(cachedVMParts) do
			if part.Parent then
				if part.CanCollide then part.CanCollide = false end
				if part.Transparency ~= 0 then part.Transparency = 0 end
				if part.LocalTransparencyModifier ~= 0 then part.LocalTransparencyModifier = 0 end
			end
		end
	else
		for _, part in ipairs(cachedVMParts) do
			if part.Parent and part.CanCollide then
				part.CanCollide = false
			end
		end
	end

	for _, p in ipairs(cachedToolParts) do
		if p.Parent and p.LocalTransparencyModifier ~= 1 then
			p.LocalTransparencyModifier = 1
		end
	end

	if vfxClone and vfxClone.Parent then
		if isScoped ~= wasScoped then
			wasScoped = isScoped
			for _, descendant in ipairs(vfxClone:GetDescendants()) do
				if descendant:IsA("Trail") or descendant:IsA("Beam") or descendant:IsA("ParticleEmitter")
					or descendant:IsA("PointLight") or descendant:IsA("SpotLight") or descendant:IsA("SurfaceLight") then
					descendant.Enabled = not isScoped
				end
			end
		end

		if not isScoped and currentHandle and viewportFrame and viewportFrame.CurrentCamera then
			local viewportCamCF = viewportFrame.CurrentCamera.CFrame
			local relativeCF = viewportCamCF:Inverse() * currentHandle.CFrame
			vfxClone:PivotTo(camera.CFrame * relativeCF)
		end
	end
end)