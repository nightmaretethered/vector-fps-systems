-- CombatServer (excerpt from Vector's RemoteEvents server script)
-- Server-authoritative sniper combat: lag-tolerant hit detection, headshots,
-- wall penetration, fire-rate and origin validation, kill credit, plus weapon
-- equip and third-person animation sync. Shared state (remotes, sound helpers,
-- kill-streak tracking) is defined earlier in the full script and omitted here.

-- Lag-tolerant bullet cast. The server sees targets ~1 ping behind where the
-- shooter saw them, so a pure thin raycast rejects shots that clearly hit on
-- screen. Characters are tested with a slightly fattened sphere (live
-- humanoids only, never past the first wall); the world uses a normal ray.
local HIT_TOLERANCE_RADIUS = 1.1

-- Head, face, or anything worn on the head (hats, hair) counts as a headshot
local function isHeadPart(part)
	if part.Name == "Head" or part.Name == "Face" then return true end
	local accessory = part:FindFirstAncestorWhichIsA("Accessory")
	if accessory then
		local weld = part:FindFirstChildWhichIsA("JointInstance") or part:FindFirstChildWhichIsA("WeldConstraint")
		local other = weld and ((weld.Part0 ~= part and weld.Part0) or weld.Part1)
		return other ~= nil and other.Name == "Head"
	end
	return false
end
local function castBullet(origin, vec, worldParams, attackerChar, hitCharacters)
	local worldHit = workspace:Raycast(origin, vec, worldParams)

	local include = {}
	local function consider(char)
		if char and char ~= attackerChar and not table.find(hitCharacters, char) then
			local hum = char:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health > 0 then
				table.insert(include, char)
			end
		end
	end
	for _, p in ipairs(Players:GetPlayers()) do
		consider(p.Character)
	end
	local botsFolder = workspace:FindFirstChild("Bots")
	if botsFolder then
		for _, b in ipairs(botsFolder:GetChildren()) do
			consider(b)
		end
	end
	if #include == 0 then return worldHit end

	local maxDist = worldHit and worldHit.Distance or vec.Magnitude
	if maxDist <= 0.05 then return worldHit end

	local charParams = RaycastParams.new()
	charParams.FilterType = Enum.RaycastFilterType.Include
	charParams.FilterDescendantsInstances = include
	local ok, sphereHit = pcall(function()
		return workspace:Spherecast(origin, HIT_TOLERANCE_RADIUS, vec.Unit * maxDist, charParams)
	end)
	if ok and sphereHit then
		-- The fat sphere tells us WHICH character was hit; a precise ray against
		-- that character tells us WHERE (head vs body). Fall back to the sphere
		-- contact only when the precise ray just misses (the lag tolerance case).
		local hitChar = sphereHit.Instance:FindFirstAncestorOfClass("Model")
		if hitChar then
			charParams.FilterDescendantsInstances = {hitChar}
			local precise = workspace:Raycast(origin, vec.Unit * (maxDist + 4), charParams)
			if precise then
				return precise
			end
		end
		return sphereHit
	end
	return worldHit
end

DamageBullet.OnServerEvent:Connect(function(player, origin, direction)
	if typeof(origin) ~= "Vector3" or typeof(direction) ~= "Vector3" then return end
	if direction.Magnitude == 0 then return end
	-- Round-over freeze frame: nobody can score while the match is frozen
	if ReplicatedStorage.Values:GetAttribute("RoundFrozen") then return end

	local attackerChar = player.Character
	if not attackerChar then return end
	local sniperTool = attackerChar:FindFirstChild("Sniper")
	if not sniperTool then return end
	-- Dead players (ragdolls during kill effects) must not be able to shoot
	local attackerHumanoid = attackerChar:FindFirstChildOfClass("Humanoid")
	if not attackerHumanoid or attackerHumanoid.Health <= 0 then return end

	local now = os.clock()
	if playerLastShot[player] and (now - playerLastShot[player]) < (SHOOT_COOLDOWN - 0.1) then
		return
	end
	playerLastShot[player] = now

	ObjectiveSystem.UpdateObjectiveProgress(player, "ShotsFired", 1)

	local currentWep = equippedWeapons[player]
	if currentWep then
		SyncWeaponAnim:FireAllClients(player, currentWep, "Shoot_3P", true)
		noteWeaponAnim(player, "Shoot_3P", true)
	end

	local attackerRoot = attackerChar:FindFirstChild("HumanoidRootPart")
	if attackerRoot and (origin - attackerRoot.Position).Magnitude > 15 then
		return
	end

	local wm = attackerChar:FindFirstChild("WorldModel")
	local shootHandle = wm and (wm.PrimaryPart or wm:FindFirstChild("Handle", true))
	if not shootHandle then
		local sniper = attackerChar:FindFirstChild("Sniper")
		shootHandle = sniper and sniper:FindFirstChild("Handle")
	end
	if shootHandle then
		playGlobalSound("Shoot", shootHandle, player.UserId)
	end

	local dirUnit = direction.Unit

	-- Bullet_Whoosh: a server-authoritative sound carrier that travels the bullet's path,
	-- so nearby players hear it fly past. (The visual tracer in the Shoot LocalScript is
	-- purely client-side and never replicates to other players, so it can't carry this sound.)
	task.spawn(function()
		local whooshParams = RaycastParams.new()
		whooshParams.FilterType = Enum.RaycastFilterType.Exclude
		local excludeList = {attackerChar}
		local bf = workspace:FindFirstChild("Bullets")
		if bf then table.insert(excludeList, bf) end
		whooshParams.FilterDescendantsInstances = excludeList

		local whooshHit = workspace:Raycast(origin, dirUnit * 2000, whooshParams)
		local endPos = whooshHit and whooshHit.Position or (origin + dirUnit * 2000)
		local dist = (endPos - origin).Magnitude
		if dist < 1 then return end

		local carrier = Instance.new("Part")
		carrier.Name = "BulletWhooshCarrier"
		carrier.Anchored = true
		carrier.CanCollide = false
		carrier.CanQuery = false
		carrier.CanTouch = false
		carrier.Transparency = 1
		carrier.Size = Vector3.new(0.2, 0.2, 0.2)
		carrier.CFrame = CFrame.new(origin)
		carrier.Parent = workspace

		local whooshName = (math.random(1, 2) == 1) and "Bullet_Whoosh01" or "Bullet_Whoosh02"
		local original = AdditionalSoundGroup:FindFirstChild(whooshName)
		if original then
			local snd = original:Clone()
			snd.Parent = carrier
			snd:Play()
		end

		local travelTime = math.max(dist / 3000, 0.05) -- matches the client's BULLET_SPEED
		TweenService:Create(carrier, TweenInfo.new(travelTime, Enum.EasingStyle.Linear), {
			CFrame = CFrame.new(endPos),
		}):Play()
		Debris:AddItem(carrier, travelTime + 1)
	end)

	local bulletsFolder = workspace:FindFirstChild("Bullets")
	local hitCharacters = {}
	local currentOrigin = origin
	local remainingDistance = 2000
	local killsThisShot = 0
	local killSoundQueue = {}
	local impacts = {} -- {position, normal, kind} for CombatFX on clients
	local finalPos = origin + dirUnit * 2000

	local raycastParams = RaycastParams.new()
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude

	for _ = 1, 10 do
		local filterList = {attackerChar}
		if bulletsFolder then
			table.insert(filterList, bulletsFolder)
		end
		for _, hitChar in ipairs(hitCharacters) do
			table.insert(filterList, hitChar)
		end
		raycastParams.FilterDescendantsInstances = filterList

		local result = castBullet(currentOrigin, dirUnit * remainingDistance, raycastParams, attackerChar, hitCharacters)
		if not result or not result.Instance then break end

		local hitDistance = (result.Position - currentOrigin).Magnitude
		remainingDistance -= hitDistance
		currentOrigin = result.Position + dirUnit * 0.05

		local targetPart = result.Instance
		local character = targetPart:FindFirstAncestorOfClass("Model")

		if character and character ~= attackerChar then
			local humanoid = character:FindFirstChildOfClass("Humanoid")

			if humanoid and humanoid.Health > 0 then
				table.insert(hitCharacters, character)

				-- Spawn-protected targets take no damage: no hitmarker, no "-100", no kill credit
				local shielded = character:FindFirstChildOfClass("ForceField") ~= nil
				local wasHeadshot = isHeadPart(targetPart)
				-- Deadeye streak power: the next hit on a character is a guaranteed headshot
				if not shielded and not wasHeadshot and ProgressionService.ConsumeDeadeye(player) then
					wasHeadshot = true
				end
				-- Headshots Only mode: body shots do no damage
				local blockedBodyShot = not shielded and not wasHeadshot
					and ReplicatedStorage.Values:GetAttribute("ActiveMode") == "HeadshotsOnly"
				if blockedBodyShot then
					table.insert(impacts, {result.Position, result.Normal, "Body"})
					ReplicatedStorage.RemoteEvents.ProgressionEvent:FireClient(player, "BodyBlocked")
				end
				if not shielded and not blockedBodyShot then

				table.insert(impacts, {result.Position, result.Normal, wasHeadshot and "Head" or "Body"})

				ShowHitmarker:FireClient(player)

				if attackerRoot then
					local indicator = DamageIndicatorPrefab:Clone()
					local textLabel = indicator:FindFirstChildWhichIsA("TextLabel", true)
					if textLabel then textLabel.Text = "-100" end

					local shoulderPart = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso") or targetPart
					local spawnPos = shoulderPart.Position + Vector3.new(math.random(-1, 1), 2, math.random(-1, 1))

					indicator.CFrame = CFrame.lookAt(spawnPos, attackerRoot.Position)
					indicator.Parent = workspace
					TweenService:Create(indicator, TweenInfo.new(0.8), {Position = indicator.Position + Vector3.new(0, 2.5, 0)}):Play()
					Debris:AddItem(indicator, 0.8)
				end

				local highlight = Instance.new("Highlight")
				highlight.Adornee = character
				highlight.OutlineColor = Color3.fromRGB(255, 80, 80)
				highlight.Parent = character
				Debris:AddItem(highlight, 0.6)

				if not deathConnected[character] then
					deathConnected[character] = true

					humanoid.Died:Connect(function()
						-- Credit whoever landed the hit that actually killed this character,
						-- not whoever happened to shoot it first. Deaths from bots, falls,
						-- resets etc. (no recent player hit) credit nobody here.
						local info = lastAttacker[character]
						if not info or (os.clock() - info.time) > KILL_CREDIT_WINDOW then return end
						local player = info.player
						local attackerChar = info.attackerChar
						if not player or not player.Parent then return end

						if flung[character] then return end
						flung[character] = true

						local stats = player:FindFirstChild("StorageFolder")
						local cashEarned = 10
						local victimPlayer = Players:GetPlayerFromCharacter(character)
						if victimPlayer and attackerChar and attackerChar.Parent then
							KillCamEvent:FireClient(victimPlayer, attackerChar)
						end
						local victimName = victimPlayer and victimPlayer.Name or character.Name
						KillFeedEvent:FireAllClients(player.Name, victimName)
						if stats then
							local killsVal = stats:FindFirstChild("Kills")
							if killsVal then
								killsVal.Value += 1

								if not firstBloodAwarded then
									firstBloodAwarded = true
									ReplicatedStorage.Values:SetAttribute("FirstBloodName", player.DisplayName)
									SoundRemoteEvent:FireClient(player, "FirstBlood")
								end

								updateLead(player, killsVal.Value)
							end

							local totalKillsVal = stats:FindFirstChild("TotalKills")
							if totalKillsVal then totalKillsVal.Value += 1 end

							-- Cash pass + friend bonus applied in one place
							cashEarned = RewardBonus.GiveCash(player, 10)

							local levelVal = stats:FindFirstChild("Level")
							if levelVal then
								local reqXP = LevelSystem.GetRequiredXP(levelVal.Value)
								local reward = math.max(10, math.floor(reqXP * 0.05))
								LevelSystem.GrantXP(player, reward)
							end
						end

						ObjectiveSystem.UpdateObjectiveProgress(player, "Kills", 1)
						if humanoid:GetAttribute("LastHitWasHeadshot") then
							ObjectiveSystem.UpdateObjectiveProgress(player, "Headshots", 1)
						end
						ObjectiveSystem.UpdateObjectiveProgress(player, "CashEarned", cashEarned)

						task.wait(0.05)

						-- Killer's equipped death animation first (no-op if none), then the kill effect
						local okAnim, animErr = pcall(DeathAnimService.Play, player, character)
						if not okAnim then
							warn("[RemoteEvents] death animation failed: " .. tostring(animErr))
						end

						-- Play the killer's equipped kill effect on the victim.
						-- "Fling" launches the body. Any other effect ragdolls then plays.
						-- "No Kill Effect" ragdolls the body with no visual effect.
						local equippedEffectVal = player:FindFirstChild("EquippedKillEffect")
						local effectName = equippedEffectVal and equippedEffectVal.Value or "No Kill Effect"

						if effectName ~= "" and effectName ~= "No Kill Effect" then
							KillEffectsModule.PlayKillEffect(effectName, character, true)
						else
							KillEffectsModule.Ragdoll(character)
							character:SetAttribute("KillEffectActive", true)
							task.delay(7, function()
								if character and character.Parent then
									character:Destroy()
								end
							end)
						end
					end)
				end

				humanoid:SetAttribute("LastHitWasHeadshot", wasHeadshot)
				character:SetAttribute("KillHandledByScript", true)
				lastAttacker[character] = {player = player, attackerChar = attackerChar, time = os.clock()}
				DeathAnimService.PrepareVictim(player, humanoid, 100)
				local victimStreakBefore = character:GetAttribute("Streak") or 0
				humanoid:TakeDamage(100)

				if humanoid.Health <= 0 then
					killsThisShot += 1
					local sounds = evaluateKillStreak(player, wasHeadshot)
					local killState = getKillState(player)

					-- Match stats for the victory scene (summary cards + awards)
					if wasHeadshot then
						player:SetAttribute("MatchHeadshots", (player:GetAttribute("MatchHeadshots") or 0) + 1)
					end
					if killState.streak > (player:GetAttribute("MatchBestStreak") or 0) then
						player:SetAttribute("MatchBestStreak", killState.streak)
					end
					local shotDistance = math.floor((result.Position - origin).Magnitude + 0.5)
					if shotDistance > (player:GetAttribute("MatchLongestShot") or 0) then
						player:SetAttribute("MatchLongestShot", shotDistance)
					end

					-- Mastery, revenge, streak powers, weekly kills, titles, event canes
					local okProg, progErr = pcall(ProgressionService.OnPlayerKill, player, character,
						Players:GetPlayerFromCharacter(character),
						{Headshot = wasHeadshot, Distance = shotDistance, Streak = killState.streak})
					if not okProg then
						warn("[RemoteEvents] progression failed: " .. tostring(progErr))
					end

					-- KillDialogue voicelines play on every 2nd kill of the round (2, 4, 6, ...).
					-- Counted per round, not per life, so players who trade deaths still hear them.
					if killState.roundKills % KILL_DIALOGUE_INTERVAL == 0 then
						-- Lines come from the killer's equipped voice pack when it has
						-- any (packs can have extra lines), else from classic Mr. Gun
						local dialogueChoices = KillDialoguesGroup:GetChildren()
						local progression = player:FindFirstChild("Progression")
						local equippedVoice = progression and progression:FindFirstChild("EquippedKillVoice")
						local voicePacks = game:GetService("SoundService"):FindFirstChild("KillVoices")
						local pack = equippedVoice and equippedVoice.Value ~= "" and voicePacks and voicePacks:FindFirstChild(equippedVoice.Value)
						if pack then
							local packLines = {}
							for _, s in ipairs(pack:GetChildren()) do
								if s:IsA("Sound") then table.insert(packLines, s) end
							end
							if #packLines > 0 then dialogueChoices = packLines else pack = nil end
						end
						-- Switching packs reshuffles, so no queued line from the old pack fires
						local packKey = pack and pack.Name or ""
						local queueState = playerDialogueQueues[player]
						if queueState and queueState.Pack ~= packKey then
							queueState.Queue = {}
						end
						local chosenDialogue = getNextDialogue(player, dialogueChoices)
						if playerDialogueQueues[player] then
							playerDialogueQueues[player].Pack = packKey
						end
						if chosenDialogue then
							KillDialogueEvent:FireClient(player, chosenDialogue.Name)
						end
					end

					local victimPlayer = Players:GetPlayerFromCharacter(character)
					local victimName = victimPlayer and victimPlayer.Name or character.Name
					AwardKill:FireClient(player, victimName, killState.streak, wasHeadshot)
					pcall(playKillSound, player, character)

					-- Live streak on the character (read when this fighter is killed)
					if attackerChar and attackerChar.Parent then
						attackerChar:SetAttribute("Streak", killState.streak)
					end
					-- Shut down a streak of more than 5: announce it to the whole server
					if victimStreakBefore >= 6 then
						local okShut, shutErr = pcall(ProgressionService.OnStreakEnded, player, player.DisplayName,
							victimPlayer and victimPlayer.DisplayName or character.Name, victimStreakBefore, victimPlayer)
						if not okShut then
							warn("[RemoteEvents] streak shutdown failed: " .. tostring(shutErr))
						end
					end

					-- Best-kill replay + battle pass XP for the kill
					KillReplayService.RecordKill(player, character, wasHeadshot, origin, result.Position)
					BattlePassService.AddXP(player, BattlePassConfig.KillXP + (wasHeadshot and BattlePassConfig.HeadshotBonusXP or 0))

					local bonus = getStreakBonus(killState.streak)
					if bonus then
						local total = RewardBonus.GiveCash(player, bonus)
						if total > 0 then
							AwardNotification:FireClient(player, killState.streak .. " KILL STREAK! +" .. total .. " Cash")
						end
					end
					for _, soundName in ipairs(sounds) do
						table.insert(killSoundQueue, soundName)
					end
				end
				end -- if not shielded
			else
				-- Hit a character model without a live humanoid (map model, dead body, etc.) – bullet blocked
				table.insert(impacts, {result.Position, result.Normal, "World"})
				finalPos = result.Position
				break
			end
		else
			-- Hit a non-character object (wall, floor, obstacle) – bullet blocked
			playAdditionalPositionalAt("Bullet_Ricochet", result.Position)
			table.insert(impacts, {result.Position, result.Normal, "World"})
			finalPos = result.Position
			break
		end

		if remainingDistance <= 0 then break end
	end

	ShotFX:FireAllClients(player.UserId, origin, finalPos, impacts)

	if killsThisShot >= 2 then
		table.insert(killSoundQueue, 1, "MonsterKill")
	end

	for _, soundName in ipairs(killSoundQueue) do
		SoundRemoteEvent:FireClient(player, soundName)
	end
end)


EquipWeapon.OnServerEvent:Connect(function(player, weaponName)
	if typeof(weaponName) ~= "string" then return end

	local equippedVal = player:FindFirstChild("EquippedSniper")
	local sniperName = (equippedVal and equippedVal.Value ~= "") and equippedVal.Value or "DefaultSniper"

	if player:GetAttribute("IsDJZOMBIE030Mode") and sniperName == "DJZOMBIE030" then

	elseif player:GetAttribute("IsFrontLeadsMode") and sniperName == "frontleads" then

	else
		local ownedFolder = player:FindFirstChild("OwnedSnipers")
		if not ownedFolder or not ownedFolder:FindFirstChild(sniperName) then return end
	end

	local char = player.Character
	if not char then return end
	equippedWeapons[player] = sniperName
	local arm = char:FindFirstChild("Right Arm") or char:FindFirstChild("RightHand")
	if not arm then return end

	if char:FindFirstChild("WorldModel") then char.WorldModel:Destroy() end

	local sniperSource = AvailableSnipers:FindFirstChild(sniperName) or SpecialBadgeSnipers:FindFirstChild(sniperName)
	if not sniperSource then return end

	local wm = Instance.new("Model")
	wm.Name = "WorldModel"

	local gunClone = sniperSource:Clone()
	local handlePart
	-- Mastery / prestige / event camo (everyone sees it on the third-person gun)
	pcall(CamoSystem.Apply, gunClone, CamoSystem.GetCamo(player, sniperName))

	if gunClone:IsA("BasePart") then

		handlePart = gunClone
		handlePart.Name = "Handle"
		handlePart.Anchored = false
		handlePart.CanCollide = false
		handlePart.Parent = wm
	elseif gunClone:IsA("Model") then

		handlePart = gunClone:FindFirstChild("Handle", true)
		if handlePart then
			gunClone.PrimaryPart = handlePart
		end
		gunClone.Parent = wm
	else
		wm:Destroy()
		return
	end

	wm.Parent = char
	if handlePart then
		wm.PrimaryPart = handlePart
	end
	buildWorldWelds(wm, arm, sniperName)

	-- Fix Highlight Adornee for cloned models (e.g. DJZOMBIE030 InfectionHighlight)
	for _, descendant in ipairs(wm:GetDescendants()) do
		if descendant:IsA("Highlight") then
			descendant.Adornee = wm
		end
	end

	SyncWeaponAnim:FireAllClients(player, sniperName, "Idle_3P", true)
	noteWeaponAnim(player, "Idle_3P", true)
end)

UnequipWeapon.OnServerEvent:Connect(function(player, weaponName)
	local character = player.Character
	if character then
		cleanupWorldModel(character)
	end
	equippedWeapons[player] = nil
	SyncWeaponAnim:FireAllClients(player, weaponName, "Idle_3P", false)
	noteWeaponAnim(player, "Idle_3P", false)
end)

local VALID_ANIM_NAMES = {
	Shoot_3P = true,
	Inspect_3P = true,
	Scope_3P = true,
	Idle_3P = true,
	Reload_3P = true,
}

local lastAnimSync = setmetatable({}, {__mode = "k"}) -- weak: leavers drop out
local ANIM_SYNC_COOLDOWN = 0.1

SyncWeaponAnim.OnServerEvent:Connect(function(player, weaponName, animName, isStarting)
	if typeof(weaponName) ~= "string" or typeof(animName) ~= "string" or typeof(isStarting) ~= "boolean" then
		return
	end
	if not VALID_ANIM_NAMES[animName] then return end

	local now = os.clock()
	if lastAnimSync[player] and (now - lastAnimSync[player]) < ANIM_SYNC_COOLDOWN then
		return
	end
	lastAnimSync[player] = now

	if animName == "Reload_3P" and isStarting then
		local character = player.Character
		local wm = character and character:FindFirstChild("WorldModel")
		local handle = wm and (wm.PrimaryPart or wm:FindFirstChild("Handle", true))
		if not handle then
			local sniper = character and character:FindFirstChild("Sniper")
			handle = sniper and sniper:FindFirstChild("Handle")
		end
		if handle then
			playGlobalSound("Reload", handle)
		end
	end
	SyncWeaponAnim:FireAllClients(player, weaponName, animName, isStarting)
	noteWeaponAnim(player, animName, isStarting)
end)
