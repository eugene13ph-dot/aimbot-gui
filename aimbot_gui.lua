local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local ENV = (getgenv and getgenv()) or _G
if ENV.AimbotCleanup then ENV.AimbotCleanup() end

local cfg = {
	Enabled = false, AlwaysOn = false, TeamCheck = true, WallCheck = true,
	NPCs = false, Humanizer = true, Prediction = true, ShowFOV = true,
	AimPart = "Head",
	FOV = 120,          -- radius, screen pixels
	Smoothing = 0.25,   -- 0 = snap, 1 = slowest
	HumanStrength = 0.5,
	LeadMs = 80,        -- uncalibrated
	BulletSpeed = 0,    -- studs/s, 0 = hitscan; uncalibrated
	MaxDistance = 1000, -- studs
}

local connections, humanoids = {}, {}
local rmbHeld, touchHeld = false, false
local function connect(signal, fn)
	local c = signal:Connect(fn)
	table.insert(connections, c)
	return c
end

---------------- entities ----------------
local function track(inst)
	if inst:IsA("Humanoid") then humanoids[inst] = true end
end
for _, d in ipairs(Workspace:GetDescendants()) do track(d) end
connect(Workspace.DescendantAdded, track)
connect(Workspace.DescendantRemoving, function(d) humanoids[d] = nil end)

local function finite(v)
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z and v.Magnitude < 1e6
end

local function getPart(hum)
	local model = hum.Parent
	if not model then return nil end
	local part = model:FindFirstChild(cfg.AimPart)
	if part and part:IsA("BasePart") then return part end
	return hum.RootPart
end

local function isVisible(camPos, point, model)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore = { Workspace.CurrentCamera, LocalPlayer.Character }
	for _ = 1, 6 do
		params.FilterDescendantsInstances = ignore
		local hit = Workspace:Raycast(camPos, point - camPos, params)
		if not hit or hit.Instance:IsDescendantOf(model) then return true end
		local p = hit.Instance
		-- see through glass, invisible barriers and effects
		if p:IsA("Terrain") or (p.Transparency < 0.8 and p.CanCollide) then return false end
		table.insert(ignore, p)
	end
	return false
end

-- returns part, screen distance from crosshair (or nil if invalid)
local function evaluate(hum, fovLimit)
	local model = hum.Parent
	if not model or model == LocalPlayer.Character or hum.Health <= 0 then return nil end
	local player = Players:GetPlayerFromCharacter(model)
	if player then
		if player == LocalPlayer or model:FindFirstChildOfClass("ForceField") then return nil end
		if cfg.TeamCheck and player.Team and player.Team == LocalPlayer.Team then return nil end
	elseif not cfg.NPCs then
		return nil
	end
	local part = getPart(hum)
	if not part or not finite(part.Position) then return nil end
	local cam = Workspace.CurrentCamera
	local camPos = cam.CFrame.Position
	if (part.Position - camPos).Magnitude > cfg.MaxDistance then return nil end
	local screen = cam:WorldToViewportPoint(part.Position)
	if screen.Z <= 0 then return nil end
	local dist = (Vector2.new(screen.X, screen.Y) - cam.ViewportSize / 2).Magnitude
	if dist > fovLimit then return nil end
	if cfg.WallCheck and not isVisible(camPos, part.Position, model) then return nil end
	return part, dist
end

---------------- aim ----------------
local target, lastPos, measuredVel, reactAt = nil, nil, Vector3.zero, 0
local offset, wantedOffset, nextOffsetAt, speedMul = Vector3.zero, Vector3.zero, 0, 1
local rng = Random.new()

local function resetTarget()
	target, lastPos, measuredVel = nil, nil, Vector3.zero
	offset, wantedOffset, nextOffsetAt = Vector3.zero, Vector3.zero, 0
end

local function acquire()
	if target then
		local part = evaluate(target, cfg.FOV * 1.25)
		if part then return part end
		resetTarget()
	end
	local best, bestPart, bestDist = nil, nil, math.huge
	for hum in pairs(humanoids) do
		local part, dist = evaluate(hum, cfg.FOV)
		if part and dist < bestDist then best, bestPart, bestDist = hum, part, dist end
	end
	if best then
		target = best
		local delay = cfg.Humanizer and rng:NextNumber(0.08, 0.2) * cfg.HumanStrength * 2 or 0
		reactAt = os.clock() + delay
	end
	return bestPart
end

local function step(dt)
	local active = cfg.Enabled and (cfg.AlwaysOn or rmbHeld or touchHeld)
		and not UIS:GetFocusedTextBox()
	local char = LocalPlayer.Character
	local me = char and char:FindFirstChildOfClass("Humanoid")
	if not active or not me or me.Health <= 0 then resetTarget() return end

	local part = acquire()
	if not part then return end

	local cam = Workspace.CurrentCamera
	local pos = part.Position
	if lastPos and dt > 0 then
		local v = (pos - lastPos) / dt
		if v.Magnitude < 300 then -- ignore teleports
			measuredVel = measuredVel:Lerp(v, 1 - math.exp(-dt / 0.1))
		end
	end
	lastPos = pos
	if os.clock() < reactAt then return end

	local aim = pos
	if cfg.Prediction then
		local vel = part.AssemblyLinearVelocity
		if vel.Magnitude < 0.5 then vel = measuredVel end -- CFrame-moved rigs
		local t = cfg.LeadMs / 1000
		if cfg.BulletSpeed > 0 then
			t += (pos - cam.CFrame.Position).Magnitude / cfg.BulletSpeed
		end
		aim += vel * t
	end

	local tau = cfg.Smoothing * 0.3
	if cfg.Humanizer then
		local now = os.clock()
		if now >= nextOffsetAt then
			local r = part.Size * 0.35 * cfg.HumanStrength
			wantedOffset = Vector3.new(rng:NextNumber(-r.X, r.X),
				rng:NextNumber(-r.Y, r.Y), rng:NextNumber(-r.Z, r.Z))
			speedMul = 1 + rng:NextNumber(-0.35, 0.35) * cfg.HumanStrength
			nextOffsetAt = now + rng:NextNumber(0.3, 0.8)
		end
		offset = offset:Lerp(wantedOffset, 1 - math.exp(-dt / 0.15))
		aim += offset
		tau = math.max(tau, 0.04 * cfg.HumanStrength) * speedMul
	end

	local camPos = cam.CFrame.Position
	if not finite(aim) or (aim - camPos).Magnitude < 0.5 then return end
	local goal = CFrame.lookAt(camPos, aim)
	local alpha = tau <= 0 and 1 or 1 - math.exp(-dt / tau)
	cam.CFrame = cam.CFrame:Lerp(goal, alpha)
end

---------------- GUI ----------------
local function make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function round(o, r) make("UICorner", { CornerRadius = UDim.new(0, r or 6) }, o) end

local gui = make("ScreenGui", { Name = "AimbotGui", ResetOnSpawn = false,
	IgnoreGuiInset = true, DisplayOrder = 999 },
	(gethui and gethui()) or LocalPlayer:WaitForChild("PlayerGui"))

local circle = make("Frame", { AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5), BackgroundTransparency = 1 }, gui)
make("UICorner", { CornerRadius = UDim.new(1, 0) }, circle)
make("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.4 }, circle)

local height = math.min(380, Workspace.CurrentCamera.ViewportSize.Y - 100)
local main = make("Frame", { Position = UDim2.fromOffset(20, 60), Size = UDim2.fromOffset(240, height),
	BackgroundColor3 = Color3.fromRGB(24, 24, 30), BorderSizePixel = 0 }, gui)
round(main, 8)

local function button(parent, text, props)
	local b = make("TextButton", { Text = text, Font = Enum.Font.GothamMedium, TextSize = 13,
		TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = Color3.fromRGB(45, 45, 55),
		BorderSizePixel = 0 }, parent)
	for k, v in pairs(props) do b[k] = v end
	round(b)
	return b
end

local title = make("TextLabel", { Text = "  Aimbot", Size = UDim2.new(1, 0, 0, 32), Active = true,
	BackgroundTransparency = 1, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold,
	TextSize = 14, TextXAlignment = Enum.TextXAlignment.Left }, main)
local minBtn = button(main, "-", { Size = UDim2.fromOffset(26, 24), Position = UDim2.new(1, -60, 0, 4) })
local closeBtn = button(main, "X", { Size = UDim2.fromOffset(26, 24), Position = UDim2.new(1, -30, 0, 4) })

local list = make("ScrollingFrame", { Position = UDim2.fromOffset(8, 36), Size = UDim2.new(1, -16, 1, -44),
	BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
	CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, main)
make("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, list)

local order = 0
local function nextOrder() order += 1 return order end

local function toggle(label, key)
	local b = button(list, "", { Size = UDim2.new(1, -6, 0, 30), LayoutOrder = nextOrder() })
	local function draw()
		b.Text = label .. ": " .. (cfg[key] and "ON" or "OFF")
		b.BackgroundColor3 = cfg[key] and Color3.fromRGB(40, 130, 80) or Color3.fromRGB(45, 45, 55)
	end
	connect(b.Activated, function() cfg[key] = not cfg[key] resetTarget() draw() end)
	draw()
end

local drag -- active drag callback
local function slider(label, key, min, max, decimals)
	local b = button(list, "", { Size = UDim2.new(1, -6, 0, 36), LayoutOrder = nextOrder(), AutoButtonColor = false })
	local fill = make("Frame", { BorderSizePixel = 0, BackgroundColor3 = Color3.fromRGB(90, 120, 220),
		Position = UDim2.new(0, 0, 1, -5) }, b)
	local function draw()
		b.Text = label .. ": " .. string.format("%." .. decimals .. "f", cfg[key])
		fill.Size = UDim2.new((cfg[key] - min) / (max - min), 0, 0, 5)
	end
	local function set(x)
		local a = math.clamp((x - b.AbsolutePosition.X) / math.max(b.AbsoluteSize.X, 1), 0, 1)
		local m = 10 ^ decimals
		cfg[key] = math.floor((min + (max - min) * a) * m + 0.5) / m
		draw()
	end
	connect(b.InputBegan, function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			list.ScrollingEnabled = false
			drag = function(input) set(input.Position.X) end
			drag(i)
		end
	end)
	draw()
end

toggle("Aimbot", "Enabled")
toggle("Always on (no key)", "AlwaysOn")
toggle("Team check", "TeamCheck")
toggle("Wall check", "WallCheck")
toggle("Include NPCs", "NPCs")
toggle("Humanizer", "Humanizer")
toggle("Prediction", "Prediction")
toggle("Show FOV", "ShowFOV")

local parts = { "Head", "HumanoidRootPart", "UpperTorso", "Torso" }
local partBtn = button(list, "Aim part: Head", { Size = UDim2.new(1, -6, 0, 30), LayoutOrder = nextOrder() })
connect(partBtn.Activated, function()
	cfg.AimPart = parts[table.find(parts, cfg.AimPart) % #parts + 1]
	partBtn.Text = "Aim part: " .. cfg.AimPart
	resetTarget()
end)

slider("FOV (px)", "FOV", 20, 600, 0)
slider("Smoothing", "Smoothing", 0, 1, 2)
slider("Humanizer strength", "HumanStrength", 0, 1, 2)
slider("Lead (ms)", "LeadMs", 0, 300, 0)
slider("Bullet speed (0=hitscan)", "BulletSpeed", 0, 5000, 0)
slider("Max distance", "MaxDistance", 50, 3000, 0)

local aimBtn
if UIS.TouchEnabled then
	aimBtn = button(gui, "AIM", { Size = UDim2.fromOffset(64, 64), Position = UDim2.new(1, -90, 0.35, 0) })
	connect(aimBtn.Activated, function()
		touchHeld = not touchHeld
		aimBtn.BackgroundColor3 = touchHeld and Color3.fromRGB(40, 130, 80) or Color3.fromRGB(45, 45, 55)
	end)
end

local dragStart, startPos
connect(title.InputBegan, function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
		dragStart, startPos = i.Position, main.Position
		drag = function(input)
			local d = input.Position - dragStart
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
				startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end
end)

connect(UIS.InputChanged, function(i)
	if drag and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		drag(i)
	end
end)
connect(UIS.InputBegan, function(i, processed)
	if i.UserInputType == Enum.UserInputType.MouseButton2 then rmbHeld = true end
	if not processed and i.KeyCode == Enum.KeyCode.RightControl then main.Visible = not main.Visible end
end)
connect(UIS.InputEnded, function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton2 then rmbHeld = false end
	if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
		drag = nil
		list.ScrollingEnabled = true
	end
end)
connect(UIS.WindowFocusReleased, function() rmbHeld, drag = false, nil end)

connect(minBtn.Activated, function()
	list.Visible = not list.Visible
	main.Size = UDim2.fromOffset(240, list.Visible and height or 32)
end)

connect(RunService.RenderStepped, function()
	circle.Visible = cfg.ShowFOV and cfg.Enabled
	circle.Size = UDim2.fromOffset(cfg.FOV * 2, cfg.FOV * 2)
end)

local STEP = "AimbotGuiStep"
RunService:BindToRenderStep(STEP, Enum.RenderPriority.Camera.Value + 1, step)

local function cleanup()
	RunService:UnbindFromRenderStep(STEP)
	for _, c in ipairs(connections) do c:Disconnect() end
	gui:Destroy()
	ENV.AimbotCleanup = nil
end
ENV.AimbotCleanup = cleanup
connect(closeBtn.Activated, cleanup)
