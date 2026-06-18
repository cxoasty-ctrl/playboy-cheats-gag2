
local Players             = game:GetService("Players")
local UserInputService    = game:GetService("UserInputService")
local RunService          = game:GetService("RunService")
local ProximityPromptService = game:GetService("ProximityPromptService")

local localPlayer = Players.LocalPlayer
local Gardens     = workspace:WaitForChild("Gardens")

local UNLOCK_CODE = "playboy_gag2#24137$"

-- ── STATE ─────────────────────────────────────────────────────────────────────
local autoHarvestRunning     = false
local autoHarvestAllRunning  = false
local autoSellRunning        = false
local autoReplantRunning     = false
local fruitESPEnabled        = false
local plotLabelsEnabled      = false
local cropCounterEnabled     = false
local cyclingPlots           = false
local cycleIndex             = 1
local savedWaypoint          = nil

local espFolder   = Instance.new("Folder") espFolder.Name  = "FruitESP_Folder"  espFolder.Parent = workspace
local labelFolder = Instance.new("Folder") labelFolder.Name = "PlotLabel_Folder" labelFolder.Parent = workspace
local counterGui  = nil

-- ── HELPERS ───────────────────────────────────────────────────────────────────

local function getOwner(plot)
	for _, name in ipairs({"Owner", "Player"}) do
		local val = plot:GetAttribute(name)
		if val and val ~= "" then return val end
	end
	for _, name in ipairs({"Owner", "Player"}) do
		local child = plot:FindFirstChild(name)
		if child then
			if child:IsA("StringValue") and child.Value ~= "" then return child.Value end
			if child:IsA("ObjectValue") and child.Value ~= nil then return child.Value.Name end
		end
	end
	return nil
end

local function findPlotFor(username)
	for _, plot in ipairs(Gardens:GetChildren()) do
		if getOwner(plot) == username then return plot end
	end
	return nil
end

local function getMailboxCFrame(plot)
	for _, desc in ipairs(plot:GetDescendants()) do
		if desc.Name == "HitBox" and desc:IsA("BasePart") then
			return desc.CFrame + Vector3.new(0, 5, 0)
		end
	end
	local ref = plot:FindFirstChild("PlotSizeReference")
	if ref and ref:IsA("BasePart") then
		return ref.CFrame + Vector3.new(0, 5, 0)
	end
	return nil
end

local function teleportTo(cframe)
	local char = localPlayer.Character
	if not char then return end
	local root = char:FindFirstChild("HumanoidRootPart")
	if not root then return end
	for i = 1, 5 do
		root.CFrame = cframe
		task.wait(0.1)
	end
end

local function getReadyFruits(plot)
	local fruits = {}
	local plantsFolder = plot:FindFirstChild("Plants")
	if not plantsFolder then return fruits end
	for _, crop in ipairs(plantsFolder:GetChildren()) do
		local spawnFolder = crop:FindFirstChild("FruitSpawnLocations")
		if spawnFolder then
			for _, part in ipairs(spawnFolder:GetChildren()) do
				if part:IsA("BasePart") then
					table.insert(fruits, {part = part, cropName = crop.Name})
				end
			end
		end
	end
	return fruits
end

local function getAllReadyFruits()
	local all = {}
	for _, plot in ipairs(Gardens:GetChildren()) do
		local owner = getOwner(plot)
		local fruits = getReadyFruits(plot)
		for _, f in ipairs(fruits) do
			table.insert(all, {part = f.part, cropName = f.cropName, owner = owner or "Unknown"})
		end
	end
	return all
end

local function getEmptyCropSlots(plot)
	local slots = {}
	local plantsFolder = plot:FindFirstChild("Plants")
	if not plantsFolder then return slots end
	for _, crop in ipairs(plantsFolder:GetChildren()) do
		local spawnFolder = crop:FindFirstChild("FruitSpawnLocations")
		-- "empty" = no fruit parts inside FruitSpawnLocations
		if spawnFolder and #spawnFolder:GetChildren() == 0 then
			-- look for a seed/interact part on the crop
			local seedPart = crop:FindFirstChild("Seed")
				or crop:FindFirstChild("SeedPart")
				or crop:FindFirstChild("InteractPart")
				or crop:FindFirstChildWhichIsA("BasePart")
			if seedPart then
				table.insert(slots, {part = seedPart, cropName = crop.Name})
			end
		end
	end
	return slots
end

-- find any BasePart / Model whose name suggests a sell zone
local function findSellPoint()
	local keywords = {"sell", "market", "store", "shop", "stand", "vendor", "exchange"}
	local function matches(name)
		local lower = name:lower()
		for _, kw in ipairs(keywords) do
			if lower:find(kw) then return true end
		end
		return false
	end
	-- search workspace top-level and one level deep
	for _, obj in ipairs(workspace:GetChildren()) do
		if obj ~= Gardens and obj ~= espFolder and obj ~= labelFolder then
			if matches(obj.Name) then
				if obj:IsA("BasePart") then return obj.CFrame + Vector3.new(0,4,0), obj end
				local primary = obj:IsA("Model") and obj.PrimaryPart
				if primary then return primary.CFrame + Vector3.new(0,4,0), primary end
			end
			-- one level deeper
			for _, child in ipairs(obj:GetChildren()) do
				if matches(child.Name) then
					if child:IsA("BasePart") then return child.CFrame + Vector3.new(0,4,0), child end
					local primary = child:IsA("Model") and child.PrimaryPart
					if primary then return primary.CFrame + Vector3.new(0,4,0), primary end
				end
			end
		end
	end
	return nil, nil
end

-- fire any ProximityPrompt on/in a part's parent
local function tryTriggerProximityPrompts(part)
	local function checkAndFire(obj)
		for _, desc in ipairs(obj:GetDescendants()) do
			if desc:IsA("ProximityPrompt") then
				pcall(function()
					ProximityPromptService:TriggerPrompt(desc)
				end)
			end
		end
		for _, desc in ipairs(obj:GetDescendants()) do
			if desc:IsA("ClickDetector") then
				pcall(function()
					fireclickdetector(desc)
				end)
			end
		end
	end
	if part.Parent then checkAndFire(part.Parent) end
	checkAndFire(part)
end

local function goHome()
	local ownPlot = findPlotFor(localPlayer.Name)
	if ownPlot then
		local cf = getMailboxCFrame(ownPlot)
		if cf then teleportTo(cf) end
	end
end

-- ── FRUIT TOUR (original) ─────────────────────────────────────────────────────

local isTouringFruits = false
local tourConnection  = nil
local tourIndex       = 1
local tourFruits      = {}

local function endTour()
	isTouringFruits = false
	tourFruits = {}
	tourIndex  = 1
	if tourConnection then tourConnection:Disconnect() tourConnection = nil end
end

local function startFruitTour(targetPlot, notifyFn)
	if isTouringFruits then endTour() end
	local fruits = getReadyFruits(targetPlot)
	if #fruits == 0 then
		if notifyFn then notifyFn("No Ready Fruits", "This plot has no ready fruits to visit.") end
		return
	end
	tourFruits = fruits
	tourIndex  = 1
	isTouringFruits = true

	local function visitCurrent()
		if tourIndex > #tourFruits then endTour() goHome() return end
		local fruit = tourFruits[tourIndex]
		teleportTo(fruit.part.CFrame + Vector3.new(0, 4, 0))
		tryTriggerProximityPrompts(fruit.part)
	end

	visitCurrent()
	tourConnection = UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == Enum.KeyCode.E then
			tourIndex += 1
			visitCurrent()
		end
	end)
end

-- ── AUTO HARVEST (own plot) ───────────────────────────────────────────────────

local function runAutoHarvest(notifyFn)
	autoHarvestRunning = true
	while autoHarvestRunning do
		local ownPlot = findPlotFor(localPlayer.Name)
		if ownPlot then
			local fruits = getReadyFruits(ownPlot)
			if #fruits > 0 then
				for _, f in ipairs(fruits) do
					if not autoHarvestRunning then break end
					teleportTo(f.part.CFrame + Vector3.new(0, 3, 0))
					tryTriggerProximityPrompts(f.part)
					task.wait(0.4)
				end
				if notifyFn then notifyFn("Auto Harvest", "Collected " .. #fruits .. " fruit(s) from your plot.", 2) end
			end
		end
		task.wait(5) -- re-check every 5 seconds
	end
end

-- ── AUTO HARVEST ALL PLAYERS ──────────────────────────────────────────────────

local function runAutoHarvestAll(notifyFn)
	autoHarvestAllRunning = true
	while autoHarvestAllRunning do
		local total = 0
		for _, plot in ipairs(Gardens:GetChildren()) do
			if not autoHarvestAllRunning then break end
			local fruits = getReadyFruits(plot)
			for _, f in ipairs(fruits) do
				if not autoHarvestAllRunning then break end
				teleportTo(f.part.CFrame + Vector3.new(0, 3, 0))
				tryTriggerProximityPrompts(f.part)
				task.wait(0.4)
				total += 1
			end
		end
		if total > 0 and notifyFn then
			notifyFn("Auto Harvest All", "Collected " .. total .. " fruit(s) across all plots.", 2)
		end
		task.wait(6)
	end
	goHome()
end

-- ── AUTO SELL ─────────────────────────────────────────────────────────────────

local function runAutoSell(notifyFn)
	autoSellRunning = true
	while autoSellRunning do
		local cf, part = findSellPoint()
		if cf then
			teleportTo(cf)
			task.wait(0.3)
			if part then tryTriggerProximityPrompts(part) end
			task.wait(0.5)
			if notifyFn then notifyFn("Auto Sell", "Triggered sell interaction.", 2) end
		else
			if notifyFn then notifyFn("Auto Sell", "No sell point found on the map yet.", 3) end
		end
		task.wait(8)
	end
end

-- ── AUTO REPLANT ──────────────────────────────────────────────────────────────

local function runAutoReplant(notifyFn)
	autoReplantRunning = true
	while autoReplantRunning do
		local ownPlot = findPlotFor(localPlayer.Name)
		if ownPlot then
			local slots = getEmptyCropSlots(ownPlot)
			if #slots > 0 then
				for _, s in ipairs(slots) do
					if not autoReplantRunning then break end
					teleportTo(s.part.CFrame + Vector3.new(0, 3, 0))
					tryTriggerProximityPrompts(s.part)
					task.wait(0.5)
				end
				if notifyFn then notifyFn("Auto Replant", "Replanted " .. #slots .. " crop slot(s).", 2) end
			end
		end
		task.wait(7)
	end
end

-- ── FRUIT ESP ─────────────────────────────────────────────────────────────────

local espUpdateConnection = nil

local function clearESP()
	for _, v in ipairs(espFolder:GetChildren()) do v:Destroy() end
end

local function updateFruitESP()
	clearESP()
	if not fruitESPEnabled then return end
	local all = getAllReadyFruits()
	for _, f in ipairs(all) do
		if f.part and f.part.Parent then
			local bb = Instance.new("BillboardGui")
			bb.Name = "FruitESP"
			bb.AlwaysOnTop = true
			bb.Size = UDim2.new(0, 140, 0, 42)
			bb.StudsOffset = Vector3.new(0, 4, 0)
			bb.Adornee = f.part
			bb.Parent = espFolder

			local label = Instance.new("TextLabel")
			label.Size = UDim2.new(1, 0, 1, 0)
			label.BackgroundColor3 = Color3.fromRGB(20, 20, 30)
			label.BackgroundTransparency = 0.3
			label.TextColor3 = Color3.fromRGB(120, 255, 160)
			label.TextSize = 13
			label.Font = Enum.Font.GothamBold
			label.Text = "🍎 " .. f.cropName .. "\n" .. (f.owner or "?")
			label.Parent = bb

			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, 6)
			corner.Parent = label
		end
	end
end

local function startFruitESP()
	fruitESPEnabled = true
	updateFruitESP()
	espUpdateConnection = RunService.Heartbeat:Connect(function()
		-- only re-render every ~3 seconds to stay cheap
	end)
	-- full refresh every 3 seconds
	task.spawn(function()
		while fruitESPEnabled do
			updateFruitESP()
			task.wait(3)
		end
	end)
end

local function stopFruitESP()
	fruitESPEnabled = false
	clearESP()
	if espUpdateConnection then espUpdateConnection:Disconnect() espUpdateConnection = nil end
end

-- ── PLOT OWNER LABELS ─────────────────────────────────────────────────────────

local function clearPlotLabels()
	for _, v in ipairs(labelFolder:GetChildren()) do v:Destroy() end
end

local function updatePlotLabels()
	clearPlotLabels()
	if not plotLabelsEnabled then return end
	for _, plot in ipairs(Gardens:GetChildren()) do
		local owner = getOwner(plot)
		local cf = getMailboxCFrame(plot)
		if owner and cf then
			-- find the HitBox part to adorn
			local adornPart = nil
			for _, desc in ipairs(plot:GetDescendants()) do
				if desc.Name == "HitBox" and desc:IsA("BasePart") then
					adornPart = desc
					break
				end
			end
			if not adornPart then
				local ref = plot:FindFirstChild("PlotSizeReference")
				if ref and ref:IsA("BasePart") then adornPart = ref end
			end
			if adornPart then
				local bb = Instance.new("BillboardGui")
				bb.Name = "PlotLabel"
				bb.AlwaysOnTop = true
				bb.Size = UDim2.new(0, 160, 0, 36)
				bb.StudsOffset = Vector3.new(0, 8, 0)
				bb.Adornee = adornPart
				bb.Parent = labelFolder

				local lbl = Instance.new("TextLabel")
				lbl.Size = UDim2.new(1, 0, 1, 0)
				lbl.BackgroundColor3 = Color3.fromRGB(15, 15, 25)
				lbl.BackgroundTransparency = 0.25
				lbl.TextColor3 = Color3.fromRGB(200, 200, 255)
				lbl.TextSize = 13
				lbl.Font = Enum.Font.GothamBold
				lbl.Text = "🌱 " .. owner
				lbl.Parent = bb

				local corner = Instance.new("UICorner")
				corner.CornerRadius = UDim.new(0, 6)
				corner.Parent = lbl
			end
		end
	end
end

-- ── READY CROP COUNTER HUD ────────────────────────────────────────────────────

local function destroyCounter()
	if counterGui then counterGui:Destroy() counterGui = nil end
end

local function createCounterHUD()
	destroyCounter()
	counterGui = Instance.new("ScreenGui")
	counterGui.Name = "CropCounterHUD"
	counterGui.ResetOnSpawn = false
	counterGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	counterGui.Parent = localPlayer.PlayerGui

	local frame = Instance.new("Frame")
	frame.Name = "CounterFrame"
	frame.Size = UDim2.new(0, 200, 0, 40)
	frame.Position = UDim2.new(0.5, -100, 0, 10)
	frame.BackgroundColor3 = Color3.fromRGB(18, 18, 28)
	frame.BackgroundTransparency = 0.2
	frame.BorderSizePixel = 0
	frame.Parent = counterGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame

	local lbl = Instance.new("TextLabel")
	lbl.Name = "CounterLabel"
	lbl.Size = UDim2.new(1, 0, 1, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextColor3 = Color3.fromRGB(120, 255, 160)
	lbl.TextSize = 13
	lbl.Font = Enum.Font.GothamBold
	lbl.Text = "🍎 Ready Fruits: ..."
	lbl.Parent = frame

	-- update loop
	task.spawn(function()
		while cropCounterEnabled and counterGui and counterGui.Parent do
			local all = getAllReadyFruits()
			local lbRef = counterGui and counterGui:FindFirstChild("CounterFrame") and counterGui.CounterFrame:FindFirstChild("CounterLabel")
			if lbRef then
				lbRef.Text = "🍎 Ready Fruits: " .. #all .. " across " .. #Gardens:GetChildren() .. " plots"
			end
			task.wait(3)
		end
	end)
end

-- ── CYCLE ALL PLOTS ───────────────────────────────────────────────────────────

local cyclePlotConn = nil

local function startCyclePlots(notifyFn)
	cyclingPlots = true
	cycleIndex = 1
	local plots = Gardens:GetChildren()
	if #plots == 0 then
		if notifyFn then notifyFn("Cycle Plots", "No plots found in Gardens.") end
		return
	end

	local function visitPlot()
		if cycleIndex > #plots then
			cycleIndex = 1
			cyclingPlots = false
			if cyclePlotConn then cyclePlotConn:Disconnect() cyclePlotConn = nil end
			goHome()
			if notifyFn then notifyFn("Cycle Plots", "Finished cycling all plots.", 2) end
			return
		end
		local plot = plots[cycleIndex]
		local cf = getMailboxCFrame(plot)
		local owner = getOwner(plot) or "Empty"
		if cf then
			teleportTo(cf)
			if notifyFn then notifyFn("Plot " .. cycleIndex .. "/" .. #plots, "Owner: " .. owner, 2) end
		end
	end

	visitPlot()
	cyclePlotConn = UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == Enum.KeyCode.E and cyclingPlots then
			cycleIndex += 1
			visitPlot()
		end
	end)
end

local function stopCyclePlots()
	cyclingPlots = false
	if cyclePlotConn then cyclePlotConn:Disconnect() cyclePlotConn = nil end
end

-- ── GLOBAL KEYBINDS ───────────────────────────────────────────────────────────

UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.X then
		if isTouringFruits then endTour() end
		if cyclingPlots then stopCyclePlots() end
		goHome()
	end
end)

-- ── PASSWORD SCREEN ───────────────────────────────────────────────────────────

local panelUnlocked = false

local function createPasswordScreen(onSuccess)
	if localPlayer.PlayerGui:FindFirstChild("DevPanelLock") then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "DevPanelLock"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = localPlayer.PlayerGui

	local bg = Instance.new("Frame")
	bg.Size = UDim2.new(1, 0, 1, 0)
	bg.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	bg.BackgroundTransparency = 0.45
	bg.BorderSizePixel = 0
	bg.Parent = gui

	local card = Instance.new("Frame")
	card.Size = UDim2.new(0, 320, 0, 210)
	card.Position = UDim2.new(0.5, -160, 0.5, -105)
	card.BackgroundColor3 = Color3.fromRGB(22, 22, 30)
	card.BorderSizePixel = 0
	card.Parent = bg

	local cardCorner = Instance.new("UICorner")
	cardCorner.CornerRadius = UDim.new(0, 12)
	cardCorner.Parent = card

	local cardStroke = Instance.new("UIStroke")
	cardStroke.Color = Color3.fromRGB(70, 70, 100)
	cardStroke.Thickness = 1.5
	cardStroke.Parent = card

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 50)
	title.Position = UDim2.new(0, 0, 0, 10)
	title.BackgroundTransparency = 1
	title.Text = "playboy cheats | gag2"
	title.TextColor3 = Color3.fromRGB(200, 200, 255)
	title.TextSize = 18
	title.Font = Enum.Font.GothamBold
	title.Parent = card

	local subtitle = Instance.new("TextLabel")
	subtitle.Size = UDim2.new(1, 0, 0, 20)
	subtitle.Position = UDim2.new(0, 0, 0, 38)
	subtitle.BackgroundTransparency = 1
	subtitle.Text = "Enter unlock code"
	subtitle.TextColor3 = Color3.fromRGB(130, 130, 160)
	subtitle.TextSize = 12
	subtitle.Font = Enum.Font.Gotham
	subtitle.Parent = card

	local realText = ""

	local inputDisplay = Instance.new("TextLabel")
	inputDisplay.Size = UDim2.new(1, -24, 0, 38)
	inputDisplay.Position = UDim2.new(0, 12, 0, 68)
	inputDisplay.BackgroundColor3 = Color3.fromRGB(38, 38, 52)
	inputDisplay.BorderSizePixel = 0
	inputDisplay.Text = ""
	inputDisplay.TextColor3 = Color3.fromRGB(220, 220, 235)
	inputDisplay.TextSize = 18
	inputDisplay.Font = Enum.Font.GothamBold
	inputDisplay.TextXAlignment = Enum.TextXAlignment.Left
	inputDisplay.ClipsDescendants = true
	local inputPad = Instance.new("UIPadding")
	inputPad.PaddingLeft = UDim.new(0, 10)
	inputPad.Parent = inputDisplay
	local inputCorner = Instance.new("UICorner")
	inputCorner.CornerRadius = UDim.new(0, 7)
	inputCorner.Parent = inputDisplay
	local inputStroke = Instance.new("UIStroke")
	inputStroke.Color = Color3.fromRGB(80, 80, 110)
	inputStroke.Thickness = 1
	inputStroke.Parent = inputDisplay
	inputDisplay.Parent = card

	local hiddenBox = Instance.new("TextBox")
	hiddenBox.Size = UDim2.new(1, -24, 0, 38)
	hiddenBox.Position = UDim2.new(0, 12, 0, 68)
	hiddenBox.BackgroundTransparency = 1
	hiddenBox.Text = ""
	hiddenBox.TextTransparency = 1
	hiddenBox.PlaceholderText = ""
	hiddenBox.ClearTextOnFocus = true
	hiddenBox.Font = Enum.Font.Gotham
	hiddenBox.TextSize = 14
	hiddenBox.Parent = card
	hiddenBox:CaptureFocus()

	hiddenBox:GetPropertyChangedSignal("Text"):Connect(function()
		realText = hiddenBox.Text
		inputDisplay.Text = string.rep("●", #realText)
	end)

	local errorLabel = Instance.new("TextLabel")
	errorLabel.Size = UDim2.new(1, -24, 0, 20)
	errorLabel.Position = UDim2.new(0, 12, 0, 112)
	errorLabel.BackgroundTransparency = 1
	errorLabel.Text = ""
	errorLabel.TextColor3 = Color3.fromRGB(255, 80, 80)
	errorLabel.TextSize = 11
	errorLabel.Font = Enum.Font.Gotham
	errorLabel.TextXAlignment = Enum.TextXAlignment.Left
	errorLabel.Parent = card

	local submitBtn = Instance.new("TextButton")
	submitBtn.Size = UDim2.new(1, -24, 0, 38)
	submitBtn.Position = UDim2.new(0, 12, 0, 150)
	submitBtn.BackgroundColor3 = Color3.fromRGB(55, 80, 130)
	submitBtn.BorderSizePixel = 0
	submitBtn.Text = "Unlock"
	submitBtn.TextColor3 = Color3.fromRGB(220, 235, 255)
	submitBtn.TextSize = 13
	submitBtn.Font = Enum.Font.GothamBold
	local submitCorner = Instance.new("UICorner")
	submitCorner.CornerRadius = UDim.new(0, 7)
	submitCorner.Parent = submitBtn
	submitBtn.MouseEnter:Connect(function() submitBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 160) end)
	submitBtn.MouseLeave:Connect(function() submitBtn.BackgroundColor3 = Color3.fromRGB(55, 80, 130) end)
	submitBtn.Parent = card

	local function tryUnlock()
		if realText == UNLOCK_CODE then
			gui:Destroy()
			panelUnlocked = true
			onSuccess()
		else
			errorLabel.Text = "Incorrect code. Try again."
			realText = ""
			hiddenBox.Text = ""
			inputDisplay.Text = ""
			hiddenBox:CaptureFocus()
		end
	end

	submitBtn.MouseButton1Click:Connect(tryUnlock)
	hiddenBox.FocusLost:Connect(function(enterPressed)
		if enterPressed then tryUnlock() end
	end)
end

-- ── RAYFIELD PANEL ────────────────────────────────────────────────────────────

local function loadRayfieldPanel()
	local ok, Rayfield = pcall(function()
		return loadstring(game:HttpGet("https://sirius.menu/rayfield"))()
	end)

	if not ok or not Rayfield then
		warn("DevPanel: Failed to load Rayfield.")
		return
	end

	local Window = Rayfield:CreateWindow({
		Name            = "playboy cheats | gag2",
		LoadingTitle    = "playboy cheats | gag2",
		LoadingSubtitle = "gag cheats",
		Theme           = "Default",
		DisableRayfieldPrompts  = true,
		DisableBuildWarnings    = true,
		ConfigurationSaving     = { Enabled = false },
		KeySystem               = false,
	})

	local function notify(title, content, duration)
		Rayfield:Notify({ Title = title, Content = content, Duration = duration or 3 })
	end

	-- ══════════════════════════════════════════════════════════
	-- MAIN TAB
	-- ══════════════════════════════════════════════════════════
	local MainTab = Window:CreateTab("Main", 4483362458)

	local selectedPlayer = nil

	local function getPlayerNames()
		local names = {}
		for _, p in ipairs(Players:GetPlayers()) do table.insert(names, p.Name) end
		if #names == 0 then names = {"(no players)"} end
		return names
	end

	MainTab:CreateSection("Select Player")

	local PlayerDropdown = MainTab:CreateDropdown({
		Name           = "Player",
		Options        = getPlayerNames(),
		CurrentOption  = {getPlayerNames()[1]},
		MultipleOptions = false,
		Flag           = "SelectedPlayer",
		Callback       = function(options)
			selectedPlayer = options[1]
			if selectedPlayer == "(no players)" then selectedPlayer = nil end
		end,
	})

	Players.PlayerAdded:Connect(function()
		task.wait(0.1)
		PlayerDropdown:Refresh(getPlayerNames(), true)
	end)
	Players.PlayerRemoving:Connect(function()
		task.wait(0.1)
		PlayerDropdown:Refresh(getPlayerNames(), true)
		selectedPlayer = nil
	end)

	MainTab:CreateSection("Teleport Actions")

	MainTab:CreateButton({
		Name = "Teleport to Plot",
		Callback = function()
			if not selectedPlayer then notify("No Player Selected", "Pick a player first.") return end
			local plot = findPlotFor(selectedPlayer)
			if not plot then notify("Plot Not Found", selectedPlayer .. " has no plot.") return end
			local cf = getMailboxCFrame(plot)
			if cf then teleportTo(cf) notify("Teleported", "→ " .. selectedPlayer .. "'s plot.", 2) end
		end,
	})

	MainTab:CreateButton({
		Name = "Teleport to Fruits",
		Callback = function()
			if not selectedPlayer then notify("No Player Selected", "Pick a player first.") return end
			local plot = findPlotFor(selectedPlayer)
			if not plot then notify("Plot Not Found", selectedPlayer .. " has no plot.") return end
			startFruitTour(plot, notify)
		end,
	})

	MainTab:CreateButton({
		Name = "Quick Home",
		Callback = function()
			goHome()
			notify("Teleported", "Returned to your garden.", 2)
		end,
	})

	MainTab:CreateSection("Controls")
	MainTab:CreateLabel("E  —  Next fruit / next plot during tours")
	MainTab:CreateLabel("X  —  Return to your garden (anytime)")

	-- ══════════════════════════════════════════════════════════
	-- FARM TAB
	-- ══════════════════════════════════════════════════════════
	local FarmTab = Window:CreateTab("Farm", 4483362458)

	FarmTab:CreateSection("Auto Harvest")

	FarmTab:CreateToggle({
		Name    = "Auto Harvest (Your Plot)",
		CurrentValue = false,
		Flag    = "AutoHarvest",
		Callback = function(val)
			if val then
				notify("Auto Harvest", "Started harvesting your plot every 5s.", 2)
				task.spawn(function() runAutoHarvest(notify) end)
			else
				autoHarvestRunning = false
				notify("Auto Harvest", "Stopped.", 2)
			end
		end,
	})

	FarmTab:CreateToggle({
		Name    = "Auto Harvest All Players",
		CurrentValue = false,
		Flag    = "AutoHarvestAll",
		Callback = function(val)
			if val then
				notify("Auto Harvest All", "Harvesting ALL plots every 6s. Stay buckled.", 2)
				task.spawn(function() runAutoHarvestAll(notify) end)
			else
				autoHarvestAllRunning = false
				notify("Auto Harvest All", "Stopped.", 2)
			end
		end,
	})

	FarmTab:CreateSection("Auto Sell")

	FarmTab:CreateToggle({
		Name    = "Auto Sell",
		CurrentValue = false,
		Flag    = "AutoSell",
		Callback = function(val)
			if val then
				notify("Auto Sell", "Will teleport to sell zone every 8s.", 2)
				task.spawn(function() runAutoSell(notify) end)
			else
				autoSellRunning = false
				notify("Auto Sell", "Stopped.", 2)
			end
		end,
	})

	FarmTab:CreateButton({
		Name = "Sell Once Now",
		Callback = function()
			local cf, part = findSellPoint()
			if cf then
				teleportTo(cf)
				task.wait(0.3)
				if part then tryTriggerProximityPrompts(part) end
				notify("Sold", "Triggered sell interaction.", 2)
			else
				notify("Sell Point Not Found", "Couldn't find a sell zone on this map.", 3)
			end
		end,
	})

	FarmTab:CreateSection("Auto Replant")

	FarmTab:CreateToggle({
		Name    = "Auto Replant (Your Plot)",
		CurrentValue = false,
		Flag    = "AutoReplant",
		Callback = function(val)
			if val then
				notify("Auto Replant", "Will replant empty crop slots every 7s.", 2)
				task.spawn(function() runAutoReplant(notify) end)
			else
				autoReplantRunning = false
				notify("Auto Replant", "Stopped.", 2)
			end
		end,
	})

	FarmTab:CreateButton({
		Name = "Replant Once Now",
		Callback = function()
			local ownPlot = findPlotFor(localPlayer.Name)
			if not ownPlot then notify("No Plot", "You don't own a plot.") return end
			local slots = getEmptyCropSlots(ownPlot)
			if #slots == 0 then notify("Replant", "No empty crop slots found.", 2) return end
			for _, s in ipairs(slots) do
				teleportTo(s.part.CFrame + Vector3.new(0, 3, 0))
				tryTriggerProximityPrompts(s.part)
				task.wait(0.5)
			end
			notify("Replanted", "Triggered " .. #slots .. " replant(s).", 2)
		end,
	})

	-- ══════════════════════════════════════════════════════════
	-- ESP TAB
	-- ══════════════════════════════════════════════════════════
	local ESPTab = Window:CreateTab("ESP", 4483362458)

	ESPTab:CreateSection("Fruit ESP")

	ESPTab:CreateToggle({
		Name    = "Fruit ESP",
		CurrentValue = false,
		Flag    = "FruitESP",
		Callback = function(val)
			if val then
				startFruitESP()
				notify("Fruit ESP", "Showing all ready fruits across all plots.", 2)
			else
				stopFruitESP()
				notify("Fruit ESP", "Disabled.", 2)
			end
		end,
	})

	ESPTab:CreateSection("Plot Owner Labels")

	ESPTab:CreateToggle({
		Name    = "Plot Owner Labels",
		CurrentValue = false,
		Flag    = "PlotLabels",
		Callback = function(val)
			plotLabelsEnabled = val
			if val then
				updatePlotLabels()
				-- keep refreshing every 5s
				task.spawn(function()
					while plotLabelsEnabled do
						updatePlotLabels()
						task.wait(5)
					end
					clearPlotLabels()
				end)
				notify("Plot Labels", "Showing owner names above mailboxes.", 2)
			else
				clearPlotLabels()
				notify("Plot Labels", "Disabled.", 2)
			end
		end,
	})

	ESPTab:CreateSection("Ready Crop Counter")

	ESPTab:CreateToggle({
		Name    = "Ready Crop Counter (HUD)",
		CurrentValue = false,
		Flag    = "CropCounter",
		Callback = function(val)
			cropCounterEnabled = val
			if val then
				createCounterHUD()
				notify("Crop Counter", "Counter displayed at top of screen.", 2)
			else
				destroyCounter()
				notify("Crop Counter", "Disabled.", 2)
			end
		end,
	})

	ESPTab:CreateButton({
		Name = "Count All Ready Fruits Now",
		Callback = function()
			local all = getAllReadyFruits()
			notify("Fruit Count", #all .. " ready fruit(s) across " .. #Gardens:GetChildren() .. " plots.", 4)
		end,
	})

	-- ══════════════════════════════════════════════════════════
	-- TELEPORT TAB
	-- ══════════════════════════════════════════════════════════
	local TeleportTab = Window:CreateTab("Teleport", 4483362458)

	TeleportTab:CreateSection("Quick Navigation")

	TeleportTab:CreateButton({
		Name = "Quick Home",
		Callback = function()
			goHome()
			notify("Teleported", "Returned to your garden.", 2)
		end,
	})

	TeleportTab:CreateButton({
		Name = "Teleport to Random Ready Fruit",
		Callback = function()
			local all = getAllReadyFruits()
			if #all == 0 then
				notify("No Fruits", "No ready fruits found across any plot.", 3)
				return
			end
			local pick = all[math.random(1, #all)]
			teleportTo(pick.part.CFrame + Vector3.new(0, 4, 0))
			tryTriggerProximityPrompts(pick.part)
			notify("Teleported", "Jumped to " .. pick.cropName .. " on " .. pick.owner .. "'s plot.", 2)
		end,
	})

	TeleportTab:CreateSection("Cycle All Plots")

	TeleportTab:CreateButton({
		Name = "Start Cycling Plots  [E = Next]",
		Callback = function()
			if cyclingPlots then
				notify("Already Cycling", "Press E to go to the next plot, X to stop.", 2)
				return
			end
			startCyclePlots(notify)
			notify("Cycle Plots", "Visiting each plot. Press E to advance, X to stop.", 3)
		end,
	})

	TeleportTab:CreateButton({
		Name = "Stop Cycling Plots",
		Callback = function()
			if cyclingPlots then
				stopCyclePlots()
				notify("Cycle Stopped", "Returned home.", 2)
				goHome()
			else
				notify("Not Cycling", "No active plot cycle to stop.", 2)
			end
		end,
	})

	TeleportTab:CreateSection("Waypoint")

	TeleportTab:CreateButton({
		Name = "Drop Waypoint Here",
		Callback = function()
			local char = localPlayer.Character
			local root = char and char:FindFirstChild("HumanoidRootPart")
			if root then
				savedWaypoint = root.CFrame
				notify("Waypoint Saved", "Current position saved as waypoint.", 2)
			end
		end,
	})

	TeleportTab:CreateButton({
		Name = "Teleport to Waypoint",
		Callback = function()
			if savedWaypoint then
				teleportTo(savedWaypoint)
				notify("Waypoint", "Teleported to saved waypoint.", 2)
			else
				notify("No Waypoint", "Drop a waypoint first.", 2)
			end
		end,
	})

	TeleportTab:CreateButton({
		Name = "Clear Waypoint",
		Callback = function()
			savedWaypoint = nil
			notify("Waypoint Cleared", "Waypoint removed.", 2)
		end,
	})

	-- ══════════════════════════════════════════════════════════
	-- SETTINGS TAB
	-- ══════════════════════════════════════════════════════════
	local SettingsTab = Window:CreateTab("Settings", 4483362458)

	SettingsTab:CreateSection("Info")
	SettingsTab:CreateLabel("playboy cheats | gag2 |  Grow a Garden 2")
	SettingsTab:CreateLabel("Unlock: code protected")

	SettingsTab:CreateSection("Stop All Automation")

	SettingsTab:CreateButton({
		Name = "Stop Everything",
		Callback = function()
			autoHarvestRunning    = false
			autoHarvestAllRunning = false
			autoSellRunning       = false
			autoReplantRunning    = false
			fruitESPEnabled       = false
			plotLabelsEnabled     = false
			cropCounterEnabled    = false
			if isTouringFruits then endTour() end
			if cyclingPlots then stopCyclePlots() end
			clearESP()
			clearPlotLabels()
			destroyCounter()
			goHome()
			notify("All Stopped", "Every automation + ESP has been disabled.", 3)
		end,
	})

	SettingsTab:CreateSection("Danger Zone")

	SettingsTab:CreateButton({
		Name = "Return to Garden",
		Callback = function()
			goHome()
			notify("Teleported", "Returned to your own garden.", 2)
		end,
	})

	SettingsTab:CreateButton({
		Name = "Stop Fruit Tour",
		Callback = function()
			if isTouringFruits then
				endTour()
				notify("Tour Stopped", "Fruit tour ended.", 2)
			else
				notify("No Tour Active", "You are not on a fruit tour.", 2)
			end
		end,
	})
end

-- ── BOOT — F4 to open ─────────────────────────────────────────────────────────

UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.F4 then
		if panelUnlocked then return end
		createPasswordScreen(function()
			loadRayfieldPanel()
		end)
	end
end)
