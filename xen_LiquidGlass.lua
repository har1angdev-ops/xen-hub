--[[
    xen — Roblox executor script, LiquidGlass UI
    Based on xen v1.5.2 (team / wall / death check).
    Target: Roblox. Requires an executor with hookmetamethod (optional), Drawing and mouse1press/mouse1release (optional).
    Ragebot section has a timed fake position cycle. Unverified in game: see the status notes.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local StarterGui = game:GetService("StarterGui")
local Workspace = game:GetService("Workspace")

local LiquidGlass = loadstring(game:HttpGet("https://raw.githubusercontent.com/fischgesichtert/LiquidGlass/main/dist/LiquidGlass.lua"))()

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera
local Mouse = LocalPlayer:GetMouse()

local VERSION = "1.5.2-glass"

local Settings = {
	-- Combat
	Ragebot = false,
	RagebotRange = 250,
	SilentAim = false,
	SilentAimFOV = 180,
	SilentAimHitChance = 100,
	Aimbot = false,
	AimbotFOV = 120,
	AimbotSmooth = 0.18,

	-- Rage fake position (timed cycle: attack phase shoots, hide phase moves the root)
	RageFake = false,
	RageFakeMode = "Random",
	RageFakeAttackMs = 300,
	RageFakeHideMs = 300,
	RageFakeDepth = 25,
	RageFakeDistance = 4,

	-- Dead zone: near this height the fake-position cycle teleports to a random safe spot. Height is uncalibrated.
	DeadZoneTeleport = true,
	DeadZoneY = -15,
	DeadZoneMargin = 10,

	-- Checks
	TeamCheck = true,
	WallCheck = false,
	DeathCheck = true,

	-- Void spam
	VoidSpam = false,
	VoidY = -18,
	VoidYMin = -40,
	VoidYMax = -10,
	VoidStayMin = 0.008,
	VoidStayMax = 0.03,
	VoidReturnMin = 0.02,
	VoidReturnMax = 0.08,

	-- Orbit: circles the nearest target. Uncalibrated defaults.
	Orbit = false,
	OrbitRange = 60,
	OrbitRadius = 8,
	OrbitSpeed = 2,
	OrbitHeight = 0,

	-- ESP
	ESP = false,
	ESPBoxes = true,
	ESPNames = true,
	ESPHealth = true,
	ESPTracers = false,
	ESPDistance = true,
	ESPColor = Color3.fromRGB(0, 255, 170),
	ESPEnemyColor = Color3.fromRGB(255, 60, 60),

	-- Movement
	Fly = false,
	FlySpeed = 60,
	Noclip = false,
	Speed = false,
	SpeedValue = 32,
	JumpPower = false,
	JumpPowerValue = 80,
	InfJump = false,
	VoidHide = false,

	-- Misc
	SpoofNickname = false,
	SpoofNicknameText = "xen_user",
	SpoofDevice = false,
	SpoofDeviceType = "PC",
	FakePosition = false,
	FakePositionOffset = Vector3.new(0, 0, 0),
}

local Connections = {}
local DrawingObjects = {}
local OriginalName = LocalPlayer.DisplayName
local OriginalWalkSpeed = 16
local OriginalJumpPower = 50
local LastVoidTick = 0
local AimbotKeyDown = false
local VoidLock = false
local Unloaded = false

-- Config table for the LiquidGlass helpers below.
local function toggle(section, title, key)
	section:AddToggle({ Title = title, Default = Settings[key], Flag = key,
		Callback = function(v) Settings[key] = v end })
end

local function slider(section, title, key, min, max, step)
	section:AddSlider({ Title = title, Min = min, Max = max, Step = step or 1, Default = Settings[key], Flag = key,
		Callback = function(v) Settings[key] = v end })
end

local function choice(section, title, key, options)
	section:AddDropdown({ Title = title, Options = options, Default = Settings[key], Flag = key,
		Callback = function(v) Settings[key] = v end })
end

-- ═══════════════════════════════════════
--  UTILITY + CHECKS
-- ═══════════════════════════════════════
local function IsAlive(plr)
	if not plr or not plr.Character then return false end
	local hum = plr.Character:FindFirstChildOfClass("Humanoid")
	local root = plr.Character:FindFirstChild("HumanoidRootPart")
	if not hum or not root then return false end
	if Settings.DeathCheck and hum.Health <= 0 then return false end
	return true
end

local function MyRoot()
	if not IsAlive(LocalPlayer) then return nil end
	return LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
end

local function PassesTeamCheck(plr)
	if not Settings.TeamCheck then return true end
	if not LocalPlayer.Team or not plr.Team then return true end
	return plr.Team ~= LocalPlayer.Team
end

local function PassesWallCheck(head)
	if not Settings.WallCheck then return true end
	local origin = Camera.CFrame.Position
	local direction = (head.Position - origin)
	local ray = Ray.new(origin, direction.Unit * direction.Magnitude)
	local hit = Workspace:FindPartOnRayWithIgnoreList(ray, { LocalPlayer.Character, Camera })
	if not hit then return true end
	return hit:IsDescendantOf(head.Parent)
end

local function GetClosestPlayer(range, useFOV)
	local closest, best = nil, range or math.huge
	local root = MyRoot()
	if not root then return nil end
	local myPos = root.Position

	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == LocalPlayer then continue end
		if not IsAlive(plr) then continue end
		if not PassesTeamCheck(plr) then continue end

		local head = plr.Character:FindFirstChild("Head")
		if not head then continue end
		if not PassesWallCheck(head) then continue end

		local dist
		if useFOV then
			local screenPos, onScreen = Camera:WorldToViewportPoint(head.Position)
			if not onScreen and (range or 180) < 180 then continue end
			dist = (Vector2.new(screenPos.X, screenPos.Y) - Vector2.new(Mouse.X, Mouse.Y)).Magnitude
		else
			dist = (head.Position - myPos).Magnitude
		end

		if dist < best then
			closest = plr
			best = dist
		end
	end
	return closest
end

local function Protect(fn)
	pcall(fn)
end

-- ═══════════════════════════════════════
--  ANTICHEAT BYPASS (kept from xen v1.5.2)
-- ═══════════════════════════════════════
local function InitACBypass()
	Protect(function()
		if hookmetamethod then
			local old
			old = hookmetamethod(game, "__namecall", function(self, ...)
				local method = getnamecallmethod()
				if method == "FireServer" or method == "InvokeServer" then
					local n = tostring(self.Name):lower()
					if n:find("kick") or n:find("ban") or n:find("detect") or n:find("anticheat") or n:find("ac_") then
						return
					end
				end
				return old(self, ...)
			end)
		end
	end)
end

local function Jitter(cf)
	return cf + Vector3.new((math.random() - 0.5) * 0.12, (math.random() - 0.5) * 0.06, (math.random() - 0.5) * 0.12)
end

InitACBypass()

-- ═══════════════════════════════════════
--  SAFE VOID
-- ═══════════════════════════════════════
local function SafeVoid(root, originCF, stayTime, depthY)
	if VoidLock then return end
	VoidLock = true

	local hum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")

	local ff = Instance.new("ForceField")
	ff.Visible = false
	ff.Parent = LocalPlayer.Character

	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	root.CFrame = CFrame.new(originCF.Position.X, depthY or Settings.VoidY, originCF.Position.Z)

	task.wait(stayTime)

	root.CFrame = Jitter(originCF)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero

	if hum then
		hum:ChangeState(Enum.HumanoidStateType.Running)
	end

	ff:Destroy()
	VoidLock = false
end

-- ═══════════════════════════════════════
--  RAGE FAKE POSITION
-- ═══════════════════════════════════════
-- Attack phase: the ragebot may shoot from the real position. Hide phase: the root is moved to the fake spot for RageFakeHideMs.
local rageFake = { phase = "attack", at = os.clock(), base = nil, hideCF = nil, lastSafe = nil }

local function restoreRageFake()
	if rageFake.base then
		local root = MyRoot()
		if root then
			root.AssemblyLinearVelocity = Vector3.zero
			root.CFrame = rageFake.base
		end
	end
	rageFake.phase, rageFake.at, rageFake.base, rageFake.hideCF = "attack", os.clock(), nil, nil
end

-- Where the hide phase puts the root. Behind target uses the rage target's root.
local function rageFakeCFrame(base, target)
	local mode = Settings.RageFakeMode
	if mode == "Random" then
		-- Fully random: a new direction on the horizontal plane and a new distance up to the depth, every hide phase.
		local angle = math.random() * math.pi * 2
		local dist = math.random() * Settings.RageFakeDepth
		return base * CFrame.new(math.cos(angle) * dist, 0, math.sin(angle) * dist)
	elseif mode == "Behind target" and target then
		local targetRoot = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
		if targetRoot then
			return targetRoot.CFrame * CFrame.new(0, 0, Settings.RageFakeDistance)
		end
	elseif mode == "Left" then
		return base * CFrame.new(-Settings.RageFakeDepth, 0, 0)
	elseif mode == "Right" then
		return base * CFrame.new(Settings.RageFakeDepth, 0, 0)
	end
	return base - Vector3.new(0, Settings.RageFakeDepth, 0)
end

-- True when a position is inside the dead zone (at or below DeadZoneY plus the margin).
local function inDeadZone(cf)
	return Settings.DeadZoneTeleport and cf.Position.Y <= Settings.DeadZoneY + Settings.DeadZoneMargin
end

-- A random spot near the last safe position, at the same height. Used when the cycle reaches the dead zone.
local function randomSafeSpot(anchor)
	local angle = math.random() * math.pi * 2
	local dist = math.random() * Settings.RageFakeDepth
	return anchor * CFrame.new(math.cos(angle) * dist, 0, math.sin(angle) * dist)
end

-- Returns whether the ragebot may shoot this frame.
local function rageFakeStep(target)
	if not Settings.RageFake then
		restoreRageFake()
		return true
	end
	local root = MyRoot()
	if not root then return false end

	local now = os.clock()
	if rageFake.phase == "attack" then
		if inDeadZone(root.CFrame) then
			root.AssemblyLinearVelocity = Vector3.zero
			root.CFrame = randomSafeSpot(rageFake.lastSafe or root.CFrame)
			return false
		end
		if now - rageFake.at < Settings.RageFakeAttackMs / 1000 then
			rageFake.lastSafe = root.CFrame
			return true
		end
		rageFake.base = root.CFrame
		rageFake.hideCF = rageFakeCFrame(rageFake.base, target)
		if inDeadZone(rageFake.hideCF) then
			rageFake.hideCF = randomSafeSpot(rageFake.base)
		end
		rageFake.phase, rageFake.at = "hide", now
	end

	if now - rageFake.at >= Settings.RageFakeHideMs / 1000 then
		restoreRageFake()
		return false
	end
	root.AssemblyLinearVelocity = Vector3.zero
	root.CFrame = rageFake.hideCF
	return false
end

-- ═══════════════════════════════════════
--  COMBAT
-- ═══════════════════════════════════════
local function Ragebot()
	if not Settings.Ragebot or not IsAlive(LocalPlayer) then
		restoreRageFake()
		return
	end

	local target = GetClosestPlayer(Settings.RagebotRange, false)
	if not target then
		restoreRageFake()
		return
	end

	local head = target.Character:FindFirstChild("Head")
	if not head then return end

	Camera.CFrame = CFrame.new(Camera.CFrame.Position, head.Position)

	if not rageFakeStep(target) then return end

	if mouse1press then
		mouse1press()
		task.wait(0.025)
		mouse1release()
	else
		pcall(mouse1click)
	end
end

local function SilentAim()
	if not Settings.SilentAim or not IsAlive(LocalPlayer) then return end
	local target = GetClosestPlayer(Settings.SilentAimFOV, true)
	if not target then return end
	local head = target.Character:FindFirstChild("Head")
	if not head then return end
	if math.random(1, 100) > Settings.SilentAimHitChance then return end

	Camera.CFrame = CFrame.new(Camera.CFrame.Position, head.Position)
end

local function Aimbot()
	if not Settings.Aimbot or not AimbotKeyDown or not IsAlive(LocalPlayer) then return end
	local target = GetClosestPlayer(Settings.AimbotFOV, true)
	if not target then return end
	local head = target.Character:FindFirstChild("Head")
	if not head then return end

	local current = Camera.CFrame
	local goal = CFrame.new(current.Position, head.Position)
	Camera.CFrame = current:Lerp(goal, Settings.AimbotSmooth)
end

-- ═══════════════════════════════════════
--  VOID
-- ═══════════════════════════════════════
local function randBetween(lo, hi)
	return lo + math.random() * (hi - lo)
end

-- Every cycle picks a random mode, depth, stay time and return delay.
local function VoidRun()
	if not Settings.VoidSpam and not Settings.VoidHide then return end
	if not IsAlive(LocalPlayer) or VoidLock then return end

	local root = LocalPlayer.Character.HumanoidRootPart
	local now = tick()

	if Settings.VoidHide then
		root.AssemblyLinearVelocity = Vector3.zero
		root.CFrame = CFrame.new(root.Position.X, Settings.VoidY, root.Position.Z)
		return
	end

	local mode = math.random(1, 3)
	local depthY = randBetween(Settings.VoidYMin, Settings.VoidYMax)
	local stay = randBetween(Settings.VoidStayMin, Settings.VoidStayMax)
	local delay = randBetween(Settings.VoidReturnMin, Settings.VoidReturnMax)

	if mode == 1 then
		if now - LastVoidTick > delay then
			SafeVoid(root, root.CFrame, stay, depthY)
			LastVoidTick = now
		end
	elseif mode == 2 then
		local target = GetClosestPlayer(80, false)
		if target then
			local dist = (root.Position - target.Character.HumanoidRootPart.Position).Magnitude
			if dist < 28 then
				local origin = root.CFrame
				SafeVoid(root, origin, stay, depthY)
				local behind = target.Character.HumanoidRootPart.CFrame * CFrame.new(0, 0, 3.5)
				root.CFrame = Jitter(behind)
				root.AssemblyLinearVelocity = Vector3.zero
			end
		end
	else
		if now - LastVoidTick > delay then
			SafeVoid(root, root.CFrame, stay, depthY)
			LastVoidTick = now
		end
	end
end

-- ═══════════════════════════════════════
--  ORBIT
-- ═══════════════════════════════════════
local orbitAngle = 0

-- Circles the nearest target at OrbitRadius, OrbitHeight above its root, facing it. Skipped while void spam, void hide or the fake position cycle is on.
local function Orbit(dt)
	if not Settings.Orbit or Settings.VoidSpam or Settings.VoidHide or Settings.RageFake then return end
	if not IsAlive(LocalPlayer) then return end

	local target = GetClosestPlayer(Settings.OrbitRange, false)
	local root = MyRoot()
	local targetRoot = target and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
	if not root or not targetRoot then return end

	orbitAngle = orbitAngle + Settings.OrbitSpeed * dt
	local center = targetRoot.Position + Vector3.new(0, Settings.OrbitHeight, 0)
	local pos = center + Vector3.new(math.cos(orbitAngle) * Settings.OrbitRadius, 0, math.sin(orbitAngle) * Settings.OrbitRadius)
	root.AssemblyLinearVelocity = Vector3.zero
	root.CFrame = CFrame.lookAt(pos, targetRoot.Position)
end

-- ═══════════════════════════════════════
--  MOVEMENT
-- ═══════════════════════════════════════
local function Fly()
	if not Settings.Fly or not IsAlive(LocalPlayer) then return end
	local root = LocalPlayer.Character.HumanoidRootPart
	local cam = Camera.CFrame
	local dir = Vector3.zero

	if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir = dir + cam.LookVector end
	if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir = dir - cam.LookVector end
	if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir = dir - cam.RightVector end
	if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir = dir + cam.RightVector end
	if UserInputService:IsKeyDown(Enum.KeyCode.Space) then dir = dir + Vector3.new(0, 1, 0) end
	if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then dir = dir - Vector3.new(0, 1, 0) end

	root.Velocity = dir.Magnitude > 0 and dir.Unit * Settings.FlySpeed or Vector3.zero
end

local function Noclip()
	if not Settings.Noclip or not IsAlive(LocalPlayer) then return end
	for _, part in ipairs(LocalPlayer.Character:GetDescendants()) do
		if part:IsA("BasePart") then
			part.CanCollide = false
		end
	end
end

local function Speed()
	if not IsAlive(LocalPlayer) then return end
	local hum = LocalPlayer.Character.Humanoid
	hum.WalkSpeed = Settings.Speed and Settings.SpeedValue or OriginalWalkSpeed
end

local function Jump()
	if not IsAlive(LocalPlayer) then return end
	local hum = LocalPlayer.Character.Humanoid
	if Settings.JumpPower then
		hum.UseJumpPower = true
		hum.JumpPower = Settings.JumpPowerValue
	else
		hum.JumpPower = OriginalJumpPower
	end
end

local function InfJump()
	if Settings.InfJump and UserInputService:IsKeyDown(Enum.KeyCode.Space) and IsAlive(LocalPlayer) then
		LocalPlayer.Character.Humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
	end
end

-- ═══════════════════════════════════════
--  ESP (Drawing)
-- ═══════════════════════════════════════
local function ESPClear()
	for _, v in pairs(DrawingObjects) do
		if typeof(v) == "table" then
			for _, o in pairs(v) do
				if o and o.Remove then o:Remove() end
			end
		elseif v and v.Remove then
			v:Remove()
		end
	end
	DrawingObjects = {}
end

local function ESPDraw()
	if not Settings.ESP then
		if next(DrawingObjects) then ESPClear() end
		return
	end

	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer and IsAlive(plr) and not DrawingObjects[plr] then
			local color = (plr.Team and LocalPlayer.Team and plr.Team == LocalPlayer.Team) and Settings.ESPColor or Settings.ESPEnemyColor
			local objects = {}

			if Settings.ESPBoxes then
				local box = Drawing.new("Square")
				box.Thickness = 1
				box.Filled = false
				box.Color = color
				box.Visible = false
				objects.Box = box
			end
			if Settings.ESPNames then
				local name = Drawing.new("Text")
				name.Text = plr.DisplayName
				name.Size = 14
				name.Center = true
				name.Outline = true
				name.Color = color
				name.Visible = false
				objects.Name = name
			end
			if Settings.ESPHealth then
				local hp = Drawing.new("Text")
				hp.Size = 12
				hp.Center = true
				hp.Outline = true
				hp.Color = Color3.fromRGB(0, 255, 100)
				hp.Visible = false
				objects.Health = hp
			end
			if Settings.ESPDistance then
				local dist = Drawing.new("Text")
				dist.Size = 12
				dist.Center = true
				dist.Outline = true
				dist.Color = Color3.fromRGB(200, 200, 200)
				dist.Visible = false
				objects.Dist = dist
			end
			if Settings.ESPTracers then
				local line = Drawing.new("Line")
				line.Thickness = 1
				line.Color = color
				line.Visible = false
				objects.Tracer = line
			end
			DrawingObjects[plr] = objects
		end
	end
end

local function ESPUpdate()
	if not Settings.ESP then return end

	for plr, objects in pairs(DrawingObjects) do
		if not IsAlive(plr) then
			for _, o in pairs(objects) do if o.Remove then o:Remove() end end
			DrawingObjects[plr] = nil
			continue
		end

		local head = plr.Character.Head
		local root = plr.Character.HumanoidRootPart
		local hum = plr.Character.Humanoid
		local pos, onScreen = Camera:WorldToViewportPoint(head.Position)

		if objects.Box then
			local size = math.clamp(1800 / pos.Z, 8, 60)
			objects.Box.Size = Vector2.new(size * 0.7, size)
			objects.Box.Position = Vector2.new(pos.X - size * 0.35, pos.Y - size * 0.2)
			objects.Box.Visible = onScreen
		end
		if objects.Name then
			objects.Name.Position = Vector2.new(pos.X, pos.Y - 28)
			objects.Name.Visible = onScreen
		end
		if objects.Health then
			objects.Health.Text = math.floor(hum.Health) .. " HP"
			objects.Health.Position = Vector2.new(pos.X, pos.Y + 12)
			objects.Health.Visible = onScreen
		end
		if objects.Dist and IsAlive(LocalPlayer) then
			local d = (root.Position - LocalPlayer.Character.HumanoidRootPart.Position).Magnitude
			objects.Dist.Text = math.floor(d) .. "m"
			objects.Dist.Position = Vector2.new(pos.X, pos.Y + 26)
			objects.Dist.Visible = onScreen
		end
		if objects.Tracer then
			objects.Tracer.From = Vector2.new(Camera.ViewportSize.X / 2, Camera.ViewportSize.Y)
			objects.Tracer.To = Vector2.new(pos.X, pos.Y)
			objects.Tracer.Visible = onScreen
		end
	end
end

-- ═══════════════════════════════════════
--  MISC
-- ═══════════════════════════════════════
local function SpoofNickname()
	if Settings.SpoofNickname then
		pcall(function()
			LocalPlayer.DisplayName = Settings.SpoofNicknameText
			if IsAlive(LocalPlayer) then
				LocalPlayer.Character.Humanoid.DisplayName = Settings.SpoofNicknameText
			end
		end)
	else
		pcall(function() LocalPlayer.DisplayName = OriginalName end)
	end
end

local function FakePosition()
	if Settings.FakePosition and IsAlive(LocalPlayer) then
		LocalPlayer.Character.HumanoidRootPart.CFrame = LocalPlayer.Character.HumanoidRootPart.CFrame + Settings.FakePositionOffset
	end
end

-- ═══════════════════════════════════════
--  ANIMATION
-- ═══════════════════════════════════════
local CurrentTrack = nil

local function AnimPlay(id)
	if not IsAlive(LocalPlayer) then return end
	local hum = LocalPlayer.Character.Humanoid
	local animator = hum:FindFirstChildOfClass("Animator") or Instance.new("Animator", hum)

	if CurrentTrack then
		CurrentTrack:Stop()
		CurrentTrack = nil
	end

	local anim = Instance.new("Animation")
	anim.AnimationId = "rbxassetid://" .. tostring(id)
	CurrentTrack = animator:LoadAnimation(anim)
	CurrentTrack.Looped = true
	CurrentTrack:Play()
end

local function AnimStop()
	if CurrentTrack then
		CurrentTrack:Stop()
		CurrentTrack = nil
	end
end

local AnimList = {
	{ Name = "Lay", Id = "182391270" },
	{ Name = "Dance1", Id = "507771019" },
	{ Name = "Dance2", Id = "507776043" },
	{ Name = "Dance3", Id = "507776720" },
	{ Name = "Wave", Id = "507770239" },
	{ Name = "Laugh", Id = "507770818" },
	{ Name = "Point", Id = "507770453" },
	{ Name = "Sit", Id = "507768133" },
	{ Name = "Zombie", Id = "3489171152" },
	{ Name = "Funny", Id = "3333499508" },
}

-- ═══════════════════════════════════════
--  UI (LiquidGlass)
-- ═══════════════════════════════════════
local Window = LiquidGlass:CreateWindow({ Title = "xen", Subtitle = "v" .. VERSION, Icon = "bolt" })

local Combat = Window:AddTab({ Title = "Combat", Icon = "bolt" })

local Rage = Combat:AddSection("Ragebot")
toggle(Rage, "Ragebot (head only)", "Ragebot")
slider(Rage, "Ragebot range", "RagebotRange", 50, 500, 1)
toggle(Rage, "Fake position cycle", "RageFake")
choice(Rage, "Fake position mode", "RageFakeMode", { "Random", "Below", "Behind target", "Left", "Right" })
slider(Rage, "Attack phase (ms)", "RageFakeAttackMs", 50, 2000, 10)
slider(Rage, "Hide phase (ms)", "RageFakeHideMs", 50, 2000, 10)
slider(Rage, "Fake depth (studs)", "RageFakeDepth", 1, 100, 1)
slider(Rage, "Behind distance (studs)", "RageFakeDistance", 1, 30, 1)
toggle(Rage, "Dead zone teleport", "DeadZoneTeleport")
slider(Rage, "Dead zone height (studs)", "DeadZoneY", -200, 0, 1)
slider(Rage, "Dead zone margin (studs)", "DeadZoneMargin", 1, 50, 1)
Rage:AddParagraph({ Title = "Fake position", Content = "Random picks a new spot every hide phase. Shots fire only in the attack phase. Dead zone teleport moves you to a random spot near the last safe position when you get near the dead zone height. The dead zone height is uncalibrated, and whether the server accepts the spots is unverified." })

local Silent = Combat:AddSection("Silent aim")
toggle(Silent, "Silent aim", "SilentAim")
slider(Silent, "Silent FOV", "SilentAimFOV", 30, 360, 1)
slider(Silent, "Hit chance %", "SilentAimHitChance", 10, 100, 1)

local Aim = Combat:AddSection("Aimbot (hold E)")
toggle(Aim, "Aimbot", "Aimbot")
slider(Aim, "Aimbot FOV", "AimbotFOV", 30, 360, 1)
slider(Aim, "Aimbot smooth", "AimbotSmooth", 0.05, 1, 0.01)

local Checks = Combat:AddSection("Checks")
toggle(Checks, "Team check", "TeamCheck")
toggle(Checks, "Wall check", "WallCheck")
toggle(Checks, "Death check", "DeathCheck")

local Void = Combat:AddSection("Void spam")
toggle(Void, "Void spam", "VoidSpam")
slider(Void, "Depth min (studs)", "VoidYMin", -100, 0, 1)
slider(Void, "Depth max (studs)", "VoidYMax", -100, 0, 1)
slider(Void, "Stay min (s)", "VoidStayMin", 0.001, 0.2, 0.001)
slider(Void, "Stay max (s)", "VoidStayMax", 0.001, 0.2, 0.001)
slider(Void, "Return delay min (s)", "VoidReturnMin", 0.005, 0.5, 0.001)
slider(Void, "Return delay max (s)", "VoidReturnMax", 0.005, 0.5, 0.001)
Void:AddParagraph({ Title = "Randomized", Content = "Mode (1 continuous, 2 anti-nuke, 3 god dodge), depth, stay and return delay are all randomized every cycle, within the ranges above." })
toggle(Void, "Void hide", "VoidHide")

local OrbitSection = Combat:AddSection("Orbit")
toggle(OrbitSection, "Orbit nearest target", "Orbit")
slider(OrbitSection, "Orbit range (studs)", "OrbitRange", 10, 200, 1)
slider(OrbitSection, "Orbit radius (studs)", "OrbitRadius", 2, 40, 1)
slider(OrbitSection, "Orbit speed (rad/s)", "OrbitSpeed", 0.1, 10, 0.1)
slider(OrbitSection, "Orbit height (studs)", "OrbitHeight", -10, 20, 1)

local Movement = Window:AddTab({ Title = "Movement", Icon = "bolt" })
local Move = Movement:AddSection("Movement")
toggle(Move, "Fly", "Fly")
slider(Move, "Fly speed", "FlySpeed", 20, 150, 1)
toggle(Move, "Noclip", "Noclip")
toggle(Move, "Speed", "Speed")
slider(Move, "Speed value", "SpeedValue", 16, 120, 1)
toggle(Move, "Jump power", "JumpPower")
slider(Move, "Jump value", "JumpPowerValue", 50, 200, 1)
toggle(Move, "Infinite jump", "InfJump")

local Visuals = Window:AddTab({ Title = "Visuals", Icon = "eye" })
local ESP = Visuals:AddSection("ESP")
toggle(ESP, "ESP master", "ESP")
toggle(ESP, "Boxes", "ESPBoxes")
toggle(ESP, "Names", "ESPNames")
toggle(ESP, "Health", "ESPHealth")
toggle(ESP, "Distance", "ESPDistance")
toggle(ESP, "Tracers", "ESPTracers")

local Misc = Window:AddTab({ Title = "Misc", Icon = "layers" })
local Spoof = Misc:AddSection("Spoof")
toggle(Spoof, "Spoof nickname", "SpoofNickname")
toggle(Spoof, "Spoof device", "SpoofDevice")
choice(Spoof, "Device type", "SpoofDeviceType", { "PC", "Mobile", "Gamepad", "VR" })
toggle(Spoof, "Fake position (misc)", "FakePosition")

local Anim = Misc:AddSection("Animation player")
for _, a in ipairs(AnimList) do
	Anim:AddButton({ Title = a.Name, Callback = function() AnimPlay(a.Id) end })
end
Anim:AddButton({ Title = "Stop animation", Callback = AnimStop })

-- ═══════════════════════════════════════
--  LOOPS
-- ═══════════════════════════════════════
UserInputService.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.KeyCode == Enum.KeyCode.E then AimbotKeyDown = true end
end)
UserInputService.InputEnded:Connect(function(input)
	if input.KeyCode == Enum.KeyCode.E then AimbotKeyDown = false end
end)

task.defer(function()
	if IsAlive(LocalPlayer) then
		OriginalWalkSpeed = LocalPlayer.Character.Humanoid.WalkSpeed
		OriginalJumpPower = LocalPlayer.Character.Humanoid.JumpPower
	end
	LocalPlayer.CharacterAdded:Connect(function(char)
		task.wait(0.4)
		local hum = char:FindFirstChildOfClass("Humanoid")
		if hum then
			OriginalWalkSpeed = hum.WalkSpeed
			OriginalJumpPower = hum.JumpPower
		end
		SpoofNickname()
	end)
end)

Connections.Heartbeat = RunService.Heartbeat:Connect(function(dt)
	Protect(function()
		Ragebot()
		SilentAim()
		Aimbot()
		VoidRun()
		Orbit(dt)
		Fly()
		Noclip()
		Speed()
		Jump()
		InfJump()
		FakePosition()
	end)
end)

Connections.Render = RunService.RenderStepped:Connect(function()
	if Settings.ESP then
		Protect(function()
			ESPDraw()
			ESPUpdate()
		end)
	end
end)

local function Unload()
	if Unloaded then return end
	Unloaded = true
	for _, c in pairs(Connections) do
		if c then c:Disconnect() end
	end
	restoreRageFake()
	ESPClear()
	AnimStop()
end

LiquidGlass.OnUnload = Unload

pcall(function()
	StarterGui:SetCore("SendNotification", { Title = "xen", Text = "Loaded · Right Ctrl hides the window", Duration = 3 })
end)
