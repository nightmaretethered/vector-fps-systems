-- Server-side slide cooldown enforcement.
-- Sliding is client-authoritative (the LocalScript drives the character with a
-- velocity constraint on the network-owned assembly), so a modified client
-- could spam slide bursts. This watches every character's horizontal speed and
-- only reacts to bursts that are physically impossible for a legit client.
--
-- Legit timing: a slide lasts up to 1s, then a 0.6s cooldown, so two slide
-- STARTS are always >= ~0.65s apart. Jumps, landings, slopes and pads can also
-- push speed past the threshold, so bursts only count when grounded, use
-- start/stop hysteresis, and a burst is flagged only if it starts < 0.4s after
-- the previous one. A flagged burst briefly loses physics ownership (max
-- 0.75s), never long enough to feel like lag even if something misfires.

local Players = game:GetService("Players")

local BURST_START_SPEED = 62 -- sprint is 50, a slide peaks at 75
local BURST_END_SPEED = 55
local MIN_LEGIT_GAP = 0.4 -- seconds between burst starts
local STRIKES_TO_PUNISH = 2 -- consecutive impossible bursts before acting
local SEIZE_TIME = 0.75
local CHECK_INTERVAL = 0.1
local PAD_GRACE_TIME = 1.0

local states = {}
local Values = game:GetService("ReplicatedStorage"):WaitForChild("Values")

local function getState(player)
	local s = states[player]
	if not s then
		s = {inBurst = false, lastBurstStart = -math.huge, strikes = 0, seizedUntil = 0, padGraceUntil = 0}
		states[player] = s
	end
	return s
end

Players.PlayerRemoving:Connect(function(player)
	states[player] = nil
end)

while task.wait(CHECK_INTERVAL) do
	local now = os.clock()
	-- Speed Demon mode makes everyone legitimately faster
	local speedScale = Values:GetAttribute("ActiveMode") == "SpeedDemon" and 1.4 or 1
	local startSpeed = BURST_START_SPEED * speedScale
	local endSpeed = BURST_END_SPEED * speedScale
	for _, player in ipairs(Players:GetPlayers()) do
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local root = character and character:FindFirstChild("HumanoidRootPart")
		local state = states[player]

		if not humanoid or not root or humanoid.Health <= 0 then
			if state then state.inBurst = false state.strikes = 0 end
			continue
		end
		state = state or getState(player)

		-- Hand ownership back as soon as a punishment window ends
		if state.seizedUntil > 0 and now >= state.seizedUntil then
			state.seizedUntil = 0
			pcall(function() root:SetNetworkOwner(player) end)
		end

		if root:FindFirstChild("SpeedPadBoost") or root:FindFirstChild("JumpPadLaunch") then
			state.padGraceUntil = now + PAD_GRACE_TIME
		end

		local vel = root.AssemblyLinearVelocity
		local speed = Vector3.new(vel.X, 0, vel.Z).Magnitude
		local grounded = humanoid.FloorMaterial ~= Enum.Material.Air

		if not state.inBurst then
			if speed >= startSpeed and grounded and now >= state.padGraceUntil then
				state.inBurst = true
				if now - state.lastBurstStart < MIN_LEGIT_GAP then
					state.strikes += 1
				else
					state.strikes = 0
				end
				state.lastBurstStart = now
				if state.strikes >= STRIKES_TO_PUNISH and state.seizedUntil == 0 then
					state.strikes = 0
					state.seizedUntil = now + SEIZE_TIME
					pcall(function() root:SetNetworkOwner(nil) end)
					root.AssemblyLinearVelocity = Vector3.new(0, vel.Y, 0)
				end
			end
		elseif speed < endSpeed then
			state.inBurst = false
		end
	end
end
