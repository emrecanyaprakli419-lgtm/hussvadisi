--[[
HUSS VADISI | CLIENT AUDIT CONSOLE
Version: 1.0.0
Target PlaceId: 107535308163741

Purpose:
  Read-only client diagnostics for the owner's Huss Vadisi game.
  This is NOT a cheat, bypass, remote spoofer, or anti-cheat evasion tool.
  It does not fire/invoke remotes, modify movement, change attributes, or alter game state.

Can observe:
  - Replicated RemoteEvent / UnreliableRemoteEvent / RemoteFunction inventory
  - Selected server -> client event responses (event names + argument types)
  - Local character movement telemetry and client-visible attributes
  - Round / role / session attribute transitions
  - Local overlap with visible Safezone* parts
  - Known source-archive findings and unanswered server-side questions

Cannot prove from a client:
  - Whether server OnServerEvent handlers reject forged requests
  - Whether hit claims, movement, dash, safe-zone, role, or rewards are authoritative
  - Whether an anti-cheat flags, rolls back, kicks, or bans a player

Load in an executor only in your own game / authorized test session.
No external UI dependency. Single-file, mobile-friendly Fluent-inspired UI.
]]

local EXPECTED_PLACE_ID = 107535308163741
if game.PlaceId ~= EXPECTED_PLACE_ID then
    warn("[HussVadisi Audit] Wrong PlaceId. Expected " .. EXPECTED_PLACE_ID .. ", got " .. tostring(game.PlaceId) .. ". Stopped.")
    return
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    warn("[HussVadisi Audit] LocalPlayer unavailable.")
    return
end

local GUI_NAME = "HussVadisiClientAudit"
local oldGui
pcall(function()
    oldGui = LocalPlayer:WaitForChild("PlayerGui", 5):FindFirstChild(GUI_NAME)
end)
if oldGui then oldGui:Destroy() end

local COLORS = {
    bg = Color3.fromRGB(16, 18, 24),
    panel = Color3.fromRGB(24, 27, 35),
    panel2 = Color3.fromRGB(31, 35, 45),
    border = Color3.fromRGB(57, 64, 78),
    text = Color3.fromRGB(236, 239, 245),
    muted = Color3.fromRGB(153, 163, 180),
    accent = Color3.fromRGB(115, 102, 245),
    green = Color3.fromRGB(80, 196, 132),
    yellow = Color3.fromRGB(235, 184, 75),
    red = Color3.fromRGB(237, 96, 105),
}

local KNOWN_REMOTE_NOTES = {
    MeleeEvent = "Combat input request (client -> server)",
    HitReplayEvent = "Hit/contact replay request (client -> server)",
    MeleeInputMode = "Input preference notification",
    BoostRequest = "Movement / boost signal",
    MovementGuardEvent = "Movement-guard related event",
    Replicate = "Chrono replication transport",
    SafeReplicate = "Chrono safe replication transport",
    ReplicateFull = "Chrono full replication transport",
    Heartbeat = "Chrono heartbeat transport",
}

local WATCH_REMOTE_PATHS = {
    "ChickenOrHero.Game.MeleeEvent",
    "ChickenOrHero.Game.HitReplayEvent",
    "ChickenOrHero.Game.MeleeInputMode",
    "ChickenOrHero.Presentation.BoostRequest",
    "ChickenOrHero.Presentation.MovementGuardEvent",
    "ChickenOrHero.Game.TeamMatchEvent",
    "ChickenOrHero.Game.SoloMatchEvent",
    "ChickenOrHero.Game.TeamEventRemote",
    "ChickenOrHero.Game.GameAction",
}

local PLAYER_ATTRS = {
    "InMatch", "GameRole", "RunState", "GameMode", "Round", "RoundNumber",
    "Team", "TeamSide", "IsCatcher", "IsRunner", "Safe", "Caught",
}
local CHAR_ATTRS = {
    "MovementLocked", "Ragdolled", "TackleActive", "DashReady", "DashCount",
    "DashCooldownUntil", "MovementSpeed", "MovementState", "ReachStartedAt",
    "MovementReset", "CombatRelocation", "Safe", "SafeZone", "LocalMeleeActive",
    "LocalMeleeStartedAt", "LocalMeleeDirection", "LocalMeleePhase", "DaggerState",
    "DaggerEquipped", "MovementTimeScale", "MovementBlockReason", "MovementBlockSince",
    "SpeedCut", "GearMotion", "SnowHeld", "MovementFreezeDash",
}
local SESSION_ATTRS = { "MapChanging", "GlobalPaused", "AdminMatchMode", "Round", "RoundNumber", "Phase", "State" }

local state = {
    page = "Overview",
    logs = {},
    findings = {},
    remotes = {},
    remoteEvents = 0,
    remoteFunctions = 0,
    movementMaxSpeed = 33.6,
    dashDistance = 10.8,
    dashDuration = 0.28,
    dashCooldown = 1.1,
    sampleCount = 0,
    speedNow = 0,
    horizontalSpeed = 0,
    velocityNow = 0,
    deltaSpeed = 0,
    peakDeltaSpeed = 0,
    peakHorizontalSpeed = 0,
    spikeCount = 0,
    lastSpikeLog = 0,
    lastPos = nil,
    lastSample = 0,
    safeZoneName = "None detected",
    lastSafeZone = nil,
    character = nil,
    humanoid = nil,
    root = nil,
    connections = {},
    charConnections = {},
    remoteConnections = {},
    safeZoneParts = {},
    destroyed = false,
}

local function fullName(inst)
    local ok, value = pcall(function() return inst:GetFullName() end)
    return ok and value or inst.Name
end

local function valueType(value)
    return typeof(value)
end

local function fmt(value)
    local kind = typeof(value)
    if kind == "Vector3" then
        return string.format("(%.1f, %.1f, %.1f)", value.X, value.Y, value.Z)
    elseif kind == "CFrame" then
        local p = value.Position
        return string.format("CFrame(%.1f, %.1f, %.1f)", p.X, p.Y, p.Z)
    elseif kind == "Instance" then
        return fullName(value)
    elseif kind == "number" then
        return string.format("%.3f", value)
    end
    return tostring(value)
end

local function addLog(message, severity)
    local stamp = os.date("%H:%M:%S")
    local prefix = severity or "INFO"
    table.insert(state.logs, 1, string.format("[%s] [%s] %s", stamp, prefix, tostring(message)))
    while #state.logs > 120 do table.remove(state.logs) end
    print("[HussVadisi Audit] [" .. prefix .. "] " .. tostring(message))
end

local function addFinding(level, title, detail)
    table.insert(state.findings, { level = level, title = title, detail = detail })
end

local function cleanupConnections(list)
    for _, connection in ipairs(list) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(list)
end

local function findPath(root, path)
    local current = root
    for part in string.gmatch(path, "[^%.]+") do
        if not current then return nil end
        current = current:FindFirstChild(part)
    end
    return current
end

local function getSession()
    local folder = ReplicatedStorage:FindFirstChild("ChickenOrHero")
    local gameFolder = folder and folder:FindFirstChild("Game")
    return gameFolder and gameFolder:FindFirstChild("Session")
end

local function readMovementConfig()
    -- These are client-replicated configuration values, not server guarantees.
    local root = ReplicatedStorage:FindFirstChild("ChickenOrHero")
    local movement = root and root:FindFirstChild("Movement")
    local module = movement and movement:FindFirstChild("MovementConfig")
    if module and module:IsA("ModuleScript") then
        local ok, config = pcall(require, module)
        if ok and type(config) == "table" then
            if type(config.MaxSpeed) == "number" then state.movementMaxSpeed = config.MaxSpeed end
            if type(config.Dash) == "table" then
                if type(config.Dash.Distance) == "number" then state.dashDistance = config.Dash.Distance end
                if type(config.Dash.Duration) == "number" then state.dashDuration = config.Dash.Duration end
                if type(config.Dash.Cooldown) == "number" then state.dashCooldown = config.Dash.Cooldown end
            end
        else
            addLog("MovementConfig require failed; archive defaults retained.", "WARN")
        end
    else
        addLog("MovementConfig not visible; archive defaults retained.", "WARN")
    end
end

local function isRemote(inst)
    return inst:IsA("RemoteEvent") or inst:IsA("UnreliableRemoteEvent") or inst:IsA("RemoteFunction")
end

local function categorize(inst)
    local n = string.lower(inst.Name)
    local p = string.lower(fullName(inst))
    if string.find(n, "melee", 1, true) or string.find(n, "hit", 1, true) or string.find(p, "combat", 1, true) then
        return "COMBAT"
    elseif string.find(n, "boost", 1, true) or string.find(n, "movement", 1, true) or string.find(p, "chrono", 1, true) then
        return "MOVEMENT / PHYSICS"
    elseif string.find(n, "team", 1, true) or string.find(n, "match", 1, true) or string.find(n, "round", 1, true) then
        return "MATCH / ROUND"
    elseif string.find(n, "buy", 1, true) or string.find(n, "claim", 1, true) or string.find(n, "reward", 1, true) or string.find(n, "crate", 1, true) then
        return "ECONOMY / REWARDS"
    elseif string.find(n, "admin", 1, true) then
        return "ADMIN"
    end
    return "OTHER"
end

local function scanRemotes()
    local list = {}
    state.remoteEvents = 0
    state.remoteFunctions = 0
    for _, inst in ipairs(ReplicatedStorage:GetDescendants()) do
        if isRemote(inst) then
            table.insert(list, inst)
            if inst:IsA("RemoteFunction") then state.remoteFunctions += 1 else state.remoteEvents += 1 end
        end
    end
    table.sort(list, function(a, b) return fullName(a) < fullName(b) end)
    state.remotes = list
    return list
end

local function typeList(...)
    local result = {}
    for i, value in ipairs({...}) do result[i] = valueType(value) end
    return #result > 0 and table.concat(result, ", ") or "(no args)"
end

local function bindRemoteObservers()
    cleanupConnections(state.remoteConnections)
    for _, path in ipairs(WATCH_REMOTE_PATHS) do
        local remote = findPath(ReplicatedStorage, path)
        if remote and remote:IsA("RemoteEvent") then
            local connection = remote.OnClientEvent:Connect(function(...)
                addLog(path .. " received server->client event; arg types: " .. typeList(...), "EVENT")
            end)
            table.insert(state.remoteConnections, connection)
        end
    end
    addLog("Bound passive listeners to visible server->client responses. No client->server request was sent.")
end

local function getAttributes(inst, names)
    local lines = {}
    if not inst then return { "(not currently available)" } end
    for _, name in ipairs(names) do
        local value = inst:GetAttribute(name)
        if value ~= nil then table.insert(lines, name .. " = " .. fmt(value)) end
    end
    if #lines == 0 then table.insert(lines, "No matching attributes currently set.") end
    return lines
end

local function isSafeZonePart(inst)
    if not inst:IsA("BasePart") then return false end
    local name = string.lower(inst.Name)
    local collision = ""
    pcall(function() collision = inst.CollisionGroup end)
    return string.find(name, "safezone", 1, true) ~= nil
        or string.find(name, "safe_zone", 1, true) ~= nil
        or collision == "CoHSafezone"
end

local function refreshSafeZoneParts()
    table.clear(state.safeZoneParts)
    for _, inst in ipairs(workspace:GetDescendants()) do
        if isSafeZonePart(inst) then table.insert(state.safeZoneParts, inst) end
    end
end

local function pointInsidePart(part, point)
    local ok, inside = pcall(function()
        local localPoint = part.CFrame:PointToObjectSpace(point)
        local half = part.Size * 0.5
        return math.abs(localPoint.X) <= half.X
            and math.abs(localPoint.Y) <= half.Y
            and math.abs(localPoint.Z) <= half.Z
    end)
    return ok and inside
end

local function findLocalSafeZone()
    local root = state.root
    if not root or not root.Parent then return "Character not ready" end
    local found = {}
    for _, inst in ipairs(state.safeZoneParts) do
        if inst.Parent and pointInsidePart(inst, root.Position) then
            table.insert(found, fullName(inst))
        end
    end
    if #found > 0 then return table.concat(found, " | ") end
    return "Outside visible Safezone* parts"
end

local function bindCharacter(character)
    cleanupConnections(state.charConnections)
    state.character = character
    state.humanoid = nil
    state.root = nil
    state.lastPos = nil
    state.lastSample = 0
    if not character then return end
    local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 8)
    local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 8)
    if humanoid and humanoid:IsA("Humanoid") then state.humanoid = humanoid end
    if root and root:IsA("BasePart") then state.root = root end
    addLog("Character telemetry attached: " .. character.Name)
    for _, attr in ipairs(CHAR_ATTRS) do
        table.insert(state.charConnections, character:GetAttributeChangedSignal(attr):Connect(function()
            addLog("Character attribute " .. attr .. " -> " .. fmt(character:GetAttribute(attr)), "ATTR")
        end))
    end
end

-- UI -----------------------------------------------------------------------
local playerGui = LocalPlayer:WaitForChild("PlayerGui")
local gui = Instance.new("ScreenGui")
gui.Name = GUI_NAME
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 9999
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = playerGui

local scale = Instance.new("UIScale")
scale.Parent = gui

local main = Instance.new("Frame")
main.Name = "Main"
main.AnchorPoint = Vector2.new(0.5, 0.5)
main.Position = UDim2.fromScale(0.5, 0.53)
main.Size = UDim2.fromOffset(790, 535)
main.BackgroundColor3 = COLORS.bg
main.BorderSizePixel = 0
main.Parent = gui
Instance.new("UICorner", main).CornerRadius = UDim.new(0, 14)
local mainStroke = Instance.new("UIStroke")
mainStroke.Color = COLORS.border
mainStroke.Transparency = 0.15
mainStroke.Parent = main

local top = Instance.new("Frame")
top.Name = "TopBar"
top.Size = UDim2.new(1, 0, 0, 57)
top.BackgroundColor3 = COLORS.panel
 top.BorderSizePixel = 0
top.Parent = main
Instance.new("UICorner", top).CornerRadius = UDim.new(0, 14)

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Position = UDim2.fromOffset(16, 7)
title.Size = UDim2.new(1, -190, 0, 23)
title.Font = Enum.Font.GothamBold
title.Text = "HUSS VADISI  /  CLIENT SECURITY AUDIT"
title.TextColor3 = COLORS.text
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = top

local subtitle = Instance.new("TextLabel")
subtitle.BackgroundTransparency = 1
subtitle.Position = UDim2.fromOffset(17, 31)
subtitle.Size = UDim2.new(1, -190, 0, 15)
subtitle.Font = Enum.Font.Gotham
subtitle.Text = "READ-ONLY TELEMETRY  •  NO REMOTE SPOOFING  •  PLACE LOCKED"
subtitle.TextColor3 = COLORS.green
subtitle.TextSize = 9
subtitle.TextXAlignment = Enum.TextXAlignment.Left
subtitle.Parent = top

local function makeButton(parent, text, size, position, color)
    local button = Instance.new("TextButton")
    button.Size = size
    button.Position = position
    button.BackgroundColor3 = color or COLORS.panel2
    button.BorderSizePixel = 0
    button.AutoButtonColor = true
    button.Font = Enum.Font.GothamSemibold
    button.Text = text
    button.TextColor3 = COLORS.text
    button.TextSize = 10
    button.Parent = parent
    Instance.new("UICorner", button).CornerRadius = UDim.new(0, 7)
    return button
end

local exportButton = makeButton(top, "COPY REPORT", UDim2.fromOffset(88, 29), UDim2.new(1, -208, 0.5, -14), COLORS.panel2)
local refreshButton = makeButton(top, "REFRESH", UDim2.fromOffset(76, 29), UDim2.new(1, -112, 0.5, -14), COLORS.panel2)
local closeButton = makeButton(top, "×", UDim2.fromOffset(27, 27), UDim2.new(1, -32, 0.5, -13), Color3.fromRGB(75, 42, 49))
closeButton.TextSize = 19

local sidebar = Instance.new("Frame")
sidebar.Position = UDim2.fromOffset(11, 68)
sidebar.Size = UDim2.new(0, 150, 1, -80)
sidebar.BackgroundColor3 = COLORS.panel
sidebar.BorderSizePixel = 0
sidebar.Parent = main
Instance.new("UICorner", sidebar).CornerRadius = UDim.new(0, 10)
local navPadding = Instance.new("UIPadding")
navPadding.PaddingTop = UDim.new(0, 9)
navPadding.PaddingLeft = UDim.new(0, 8)
navPadding.PaddingRight = UDim.new(0, 8)
navPadding.Parent = sidebar
local navLayout = Instance.new("UIListLayout")
navLayout.Padding = UDim.new(0, 5)
navLayout.SortOrder = Enum.SortOrder.LayoutOrder
navLayout.Parent = sidebar

local content = Instance.new("Frame")
content.Position = UDim2.fromOffset(171, 68)
content.Size = UDim2.new(1, -182, 1, -80)
content.BackgroundColor3 = COLORS.panel
content.BorderSizePixel = 0
content.Parent = main
Instance.new("UICorner", content).CornerRadius = UDim.new(0, 10)

local pageTitle = Instance.new("TextLabel")
pageTitle.BackgroundTransparency = 1
pageTitle.Position = UDim2.fromOffset(15, 9)
pageTitle.Size = UDim2.new(1, -30, 0, 25)
pageTitle.Font = Enum.Font.GothamBold
pageTitle.TextColor3 = COLORS.text
pageTitle.TextSize = 15
pageTitle.TextXAlignment = Enum.TextXAlignment.Left
pageTitle.Parent = content

local scroll = Instance.new("ScrollingFrame")
scroll.Position = UDim2.fromOffset(14, 40)
scroll.Size = UDim2.new(1, -28, 1, -52)
scroll.BackgroundTransparency = 1
scroll.BorderSizePixel = 0
scroll.ScrollBarThickness = 4
scroll.ScrollBarImageColor3 = COLORS.accent
scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
scroll.CanvasSize = UDim2.new()
scroll.Parent = content

local pageText = Instance.new("TextBox")
pageText.BackgroundTransparency = 1
pageText.Size = UDim2.new(1, -8, 0, 0)
pageText.AutomaticSize = Enum.AutomaticSize.Y
pageText.Font = Enum.Font.Code
pageText.TextColor3 = COLORS.text
pageText.TextSize = 11
pageText.TextWrapped = true
pageText.TextXAlignment = Enum.TextXAlignment.Left
pageText.TextYAlignment = Enum.TextYAlignment.Top
pageText.TextEditable = false
pageText.ClearTextOnFocus = false
pageText.MultiLine = true
pageText.RichText = false
pageText.Parent = scroll

local pages = { "Overview", "Movement", "Combat", "Safe Zone", "Remotes", "Match State", "Findings", "Logs", "Export" }
local navButtons = {}

local function getOverviewText()
    local remotes = scanRemotes()
    local role = LocalPlayer:GetAttribute("GameRole")
    local runState = LocalPlayer:GetAttribute("RunState")
    return table.concat({
        "HUSS VADISI CLIENT AUDIT — RUNNING",
        "════════════════════════════════════════",
        "PlaceId: " .. tostring(game.PlaceId) .. " (target locked)",
        "Player: " .. LocalPlayer.Name .. " / UserId " .. tostring(LocalPlayer.UserId),
        "JobId: " .. (game.JobId ~= "" and game.JobId or "Studio/local session"),
        "Character ready: " .. tostring(state.root ~= nil and state.humanoid ~= nil),
        "Role (client-visible): " .. fmt(role),
        "RunState (client-visible): " .. fmt(runState),
        "InMatch (client-visible): " .. fmt(LocalPlayer:GetAttribute("InMatch")),
        string.format("Visible remotes: %d  |  Events: %d  |  Functions: %d", #remotes, state.remoteEvents, state.remoteFunctions),
        "",
        "CLIENT-OBSERVABLE EVIDENCE",
        "• Visible remote object inventory and their hierarchy paths.",
        "• Server->client responses on selected game remotes (names + argument types).",
        "• Local movement samples, character attributes, and round state transitions.",
        "• Whether the local character overlaps visible Safezone* parts.",
        "",
        "NOT PROVABLE FROM THIS CLIENT",
        "• Server-side acceptance/rejection of forged requests.",
        "• Server-side role, cooldown, hitbox, distance, and safe-zone validation.",
        "• Anti-cheat decision, rollback, kick, or ban logic.",
        "",
        "SAFETY",
        "This tool is passive. It does not send test remotes, spoof hits, alter physics, teleport, or bypass protections.",
        "Use the normal attack/dash/escape controls during an authorized test session and compare the logs.",
    }, "\n")
end

local function getMovementText()
    local h, root = state.humanoid, state.root
    if not h or not root or not h.Parent or not root.Parent then return "Character is not ready." end
    local v = root.AssemblyLinearVelocity
    return table.concat({
        "LOCAL MOVEMENT TELEMETRY",
        "════════════════════════════════════════",
        string.format("Humanoid.WalkSpeed: %.2f", h.WalkSpeed),
        string.format("MovementConfig.MaxSpeed (client-visible): %.2f", state.movementMaxSpeed),
        string.format("Horizontal velocity: %.2f studs/s", Vector3.new(v.X, 0, v.Z).Magnitude),
        string.format("Total AssemblyLinearVelocity: %.2f studs/s", v.Magnitude),
        string.format("Current position-delta speed: %.2f studs/s", state.deltaSpeed),
        string.format("Peak position-delta speed observed: %.2f studs/s", state.peakDeltaSpeed),
        string.format("Peak horizontal velocity observed: %.2f studs/s", state.peakHorizontalSpeed),
        "High-speed samples: " .. tostring(state.spikeCount),
        "Humanoid state: " .. h:GetState().Name,
        "JumpPower / JumpHeight: " .. string.format("%.2f / %.2f", h.JumpPower, h.JumpHeight),
        "PlatformStand / Sit: " .. tostring(h.PlatformStand) .. " / " .. tostring(h.Sit),
        "DashReady (client-visible): " .. fmt(state.character and state.character:GetAttribute("DashReady")),
        "DashCount (client-visible): " .. fmt(state.character and state.character:GetAttribute("DashCount")),
        "MovementBlockReason: " .. fmt(state.character and state.character:GetAttribute("MovementBlockReason")),
        "",
        "ARCHIVE MOVEMENT REFERENCE",
        string.format("Dash distance %.2f studs | duration %.2fs | cooldown %.2fs", state.dashDistance, state.dashDuration, state.dashCooldown),
        "MovementConfig is replicated client data. These figures are reference values, not proof of what the server enforces.",
        "Dashes, knockback, collision impulses, slopes, and lag correction can cause legitimate speed spikes.",
        "A client-side speed spike does not prove a server-side exploit or successful bypass.",
    }, "\n")
end

local function getCombatText()
    local root = ReplicatedStorage:FindFirstChild("ChickenOrHero")
    local gameFolder = root and root:FindFirstChild("Game")
    local melee = gameFolder and gameFolder:FindFirstChild("MeleeEvent")
    local replay = gameFolder and gameFolder:FindFirstChild("HitReplayEvent")
    local inputMode = gameFolder and gameFolder:FindFirstChild("MeleeInputMode")
    return table.concat({
        "COMBAT / CATCH OBSERVATION",
        "════════════════════════════════════════",
        "MeleeEvent present: " .. tostring(melee ~= nil) .. " | class: " .. (melee and melee.ClassName or "missing"),
        "HitReplayEvent present: " .. tostring(replay ~= nil) .. " | class: " .. (replay and replay.ClassName or "missing"),
        "MeleeInputMode present: " .. tostring(inputMode ~= nil),
        "",
        "SOURCE-ARCHIVE FACTS",
        "MeleeInputClient sends a table containing id, at, direction, and position to MeleeEvent.",
        "CombatPrediction uses HitReplayEvent and client-side contact / replay calculations.",
        "CombatClaimMath includes finite-number, vector, compatibility, timestamp, and segment checks.",
        "The archive's FFlags resolves HitModel to Server929 and sets ServerHits = true for that mode.",
        "",
        "WHAT THIS PAGE CAN OBSERVE",
        "• Whether the named remotes are visible in this running client.",
        "• Whether any server->client acknowledgement arrives on the watched remotes.",
        "• Changes to local role / run state / combat-related character attributes.",
        "",
        "WHAT IT CANNOT PROVE",
        "The actual OnServerEvent validation is not exposed by the client. A remote being present or an acknowledgement arriving does not prove that the server independently recomputed the hit.",
        "Perform a normal melee test and inspect Logs for inbound acknowledgements. No fake hit or altered target request is generated.",
    }, "\n")
end

local function getSafeZoneText()
    local current = findLocalSafeZone()
    state.safeZoneName = current
    return table.concat({
        "SAFE-ZONE OBSERVATION",
        "════════════════════════════════════════",
        "Local character overlap: " .. current,
        "Character position: " .. (state.root and fmt(state.root.Position) or "not ready"),
        "Character Safe attribute: " .. fmt(state.character and state.character:GetAttribute("Safe")),
        "Character SafeZone attribute: " .. fmt(state.character and state.character:GetAttribute("SafeZone")),
        "Player RunState: " .. fmt(LocalPlayer:GetAttribute("RunState")),
        "",
        "The overlap check is client geometry against visible BaseParts named Safezone* or assigned collision group CoHSafezone.",
        "It is useful for comparing the visual/replicated boundary with state changes; it is NOT the server's authoritative safe-zone result.",
        "If the game uses a custom volume or server-only map geometry, this page may report no visible overlap.",
    }, "\n")
end

local function getRemotesText()
    local remotes = scanRemotes()
    local lines = {
        "REPLICATED REMOTE INVENTORY",
        "════════════════════════════════════════",
        string.format("Total %d | RemoteEvents %d | RemoteFunctions %d", #remotes, state.remoteEvents, state.remoteFunctions),
        "Replication is normal; visibility alone is not a vulnerability.",
        "No RemoteEvent is fired and no RemoteFunction is invoked by this tool.",
        "",
    }
    local limit = math.min(#remotes, 140)
    for i = 1, limit do
        local item = remotes[i]
        local note = KNOWN_REMOTE_NOTES[item.Name]
        table.insert(lines, string.format("%03d. [%s] [%s] %s%s", i, categorize(item), item.ClassName, fullName(item), note and (" — " .. note) or ""))
    end
    if #remotes > limit then table.insert(lines, string.format("... %d more entries not shown", #remotes - limit)) end
    return table.concat(lines, "\n")
end

local function getMatchText()
    local lines = { "ROUND / ROLE / SESSION SNAPSHOT", "════════════════════════════════════════", "PLAYER ATTRIBUTES:" }
    for _, line in ipairs(getAttributes(LocalPlayer, PLAYER_ATTRS)) do table.insert(lines, "  " .. line) end
    table.insert(lines, "")
    table.insert(lines, "CHARACTER ATTRIBUTES:")
    for _, line in ipairs(getAttributes(state.character, CHAR_ATTRS)) do table.insert(lines, "  " .. line) end
    table.insert(lines, "")
    table.insert(lines, "SESSION ATTRIBUTES:")
    for _, line in ipairs(getAttributes(getSession(), SESSION_ATTRS)) do table.insert(lines, "  " .. line) end
    table.insert(lines, "")
    table.insert(lines, "Attribute values are client-visible snapshots. They may be replicated by the server, but this client cannot prove which values the server trusts.")
    return table.concat(lines, "\n")
end

local function getFindingsText()
    return table.concat({
        "SOURCE-ARCHIVE SECURITY FINDINGS",
        "════════════════════════════════════════",
        "[CONFIRMED DESIGN SURFACE] Chrono network ownership",
        "The captured ReplicatedStorage.chrono.Server.Player module calls SetNetworkOwner(entity, player) for player characters. This means the character physics path has client network ownership. This is a risk surface, not proof of an exploitable movement bypass.",
        "",
        "[CONFIRMED CLIENT INPUT] MeleeEvent",
        "MeleeInputClient sends id / server-time at / direction / position. The server must validate role, round phase, cooldown, origin, direction, age, and target using server-owned state.",
        "",
        "[CONFIRMED CLIENT INPUT] HitReplayEvent",
        "CombatPrediction uses HitReplayEvent and client-generated contact/replay calculations. The server must independently validate candidate hits; the client archive does not show the corresponding server handler.",
        "",
        "[CONFIRMED CLIENT MOVEMENT LOGIC] CharacterMovementClient",
        "The character movement controller uses client-side movement models and writes horizontal AssemblyLinearVelocity during movement. The server-side movement validator is not present in the supplied archive.",
        "",
        "[POSITIVE SIGNAL] Chrono.Server.Receiver",
        "The captured framework receiver checks that an incoming entity update comes from that entity's network owner, rejects older client timestamps, applies a per-frame byte cap, and supports optional middle-man validation callbacks. This is useful infrastructure validation, but it does not prove game-specific movement limits or safe-zone rules are enforced.",
        "",
        "[POSITIVE SIGNAL] CombatClaimMath / HitReplayMath",
        "The shared math modules include finite vector checks, timestamp windows, compatible state checks, and sweep-distance limits. Presence of these helpers does not prove the server invokes them for every combat request.",
        "",
        "[POSITIVE SIGNAL] FFlags",
        "The captured FFlags module resolves HitModel to Server929 and sets ServerHits = true for that mode. This is a positive architectural indicator, not a proof of server-side enforcement.",
        "",
        "[UNKNOWN] Anti-cheat acceptance and sanctions",
        "The supplied archive is an append-only client/source dump and does not contain the game-specific server OnServerEvent handlers for MeleeEvent, HitReplayEvent, BoostRequest, movement state, or safe-zone completion. The live client cannot inspect those handlers.",
        "",
        "VERDICT",
        "Confirmed: client-controlled input surfaces and a client network-owned character physics path exist.",
        "Not confirmed: a successful exploit, server-side validation failure, anti-cheat bypass, or ban failure.",
    }, "\n")
end

local function getLogsText()
    if #state.logs == 0 then return "No events recorded yet." end
    return "LIVE DIAGNOSTIC LOG\n════════════════════════════════════════\n" .. table.concat(state.logs, "\n")
end

local function getExportText()
    local lines = {
        "HUSS VADISI CLIENT AUDIT REPORT",
        "Generated: " .. os.date("%Y-%m-%d %H:%M:%S"),
        "PlaceId: " .. tostring(game.PlaceId),
        "Player: " .. LocalPlayer.Name .. " / " .. tostring(LocalPlayer.UserId),
        "JobId: " .. tostring(game.JobId),
        "",
        getOverviewText(), "", getMovementText(), "", getCombatText(), "", getSafeZoneText(), "", getMatchText(), "", getFindingsText(), "", getRemotesText(), "", getLogsText(),
    }
    return table.concat(lines, "\n")
end

local function renderPage(name)
    state.page = name
    pageTitle.Text = name
    if name == "Overview" then pageText.Text = getOverviewText()
    elseif name == "Movement" then pageText.Text = getMovementText()
    elseif name == "Combat" then pageText.Text = getCombatText()
    elseif name == "Safe Zone" then pageText.Text = getSafeZoneText()
    elseif name == "Remotes" then pageText.Text = getRemotesText()
    elseif name == "Match State" then pageText.Text = getMatchText()
    elseif name == "Findings" then pageText.Text = getFindingsText()
    elseif name == "Logs" then pageText.Text = getLogsText()
    elseif name == "Export" then pageText.Text = getExportText() end
    for navName, button in pairs(navButtons) do
        button.BackgroundColor3 = navName == name and COLORS.accent or COLORS.panel2
    end
    scroll.CanvasPosition = Vector2.zero
end

for index, name in ipairs(pages) do
    local button = makeButton(sidebar, name, UDim2.new(1, 0, 0, 33), UDim2.new(), name == state.page and COLORS.accent or COLORS.panel2)
    button.LayoutOrder = index
    button.Activated:Connect(function() renderPage(name) end)
    navButtons[name] = button
end

local function resizeUi()
    local camera = workspace.CurrentCamera
    if not camera then scale.Scale = 0.65 return end
    local viewport = camera.ViewportSize
    scale.Scale = math.clamp(math.min(viewport.X / 900, viewport.Y / 640), 0.48, 1)
end
resizeUi()
if workspace.CurrentCamera then
    table.insert(state.connections, workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(resizeUi))
end

exportButton.Activated:Connect(function()
    local report = getExportText()
    local ok = pcall(function()
        if type(setclipboard) ~= "function" then error("clipboard API unavailable in this client runner") end
        setclipboard(report)
    end)
    if ok then
        addLog("Audit report copied to clipboard.", "OK")
    else
        addLog("Clipboard API unavailable. Open Export tab and select/copy the report manually.", "WARN")
        renderPage("Export")
    end
end)

refreshButton.Activated:Connect(function()
    readMovementConfig()
    scanRemotes()
    bindRemoteObservers()
    addLog("Manual refresh completed.")
    renderPage(state.page)
end)

local function destroyPanel()
    if state.destroyed then return end
    state.destroyed = true
    cleanupConnections(state.connections)
    cleanupConnections(state.charConnections)
    cleanupConnections(state.remoteConnections)
    pcall(function() gui:Destroy() end)
end
closeButton.Activated:Connect(destroyPanel)

-- Drag window from top bar; supports mouse and touch.
do
    local dragging = false
    local dragInput
    local dragStart
    local startPos
    top.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = main.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end)
    top.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then dragInput = input end
    end)
    table.insert(state.connections, UserInputService.InputChanged:Connect(function(input)
        if dragging and input == dragInput and dragStart and startPos then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end))
end

-- Passive movement sampling (never changes physical properties).
local sampleAccumulator = 0
local refreshAccumulator = 0
local safeAccumulator = 0
table.insert(state.connections, RunService.Heartbeat:Connect(function(dt)
    if state.destroyed then return end
    sampleAccumulator += dt
    refreshAccumulator += dt
    safeAccumulator += dt
    if sampleAccumulator >= 0.10 then
        sampleAccumulator = 0
        local root, humanoid = state.root, state.humanoid
        if root and root.Parent and humanoid and humanoid.Parent then
            local now = os.clock()
            local pos = root.Position
            local vel = root.AssemblyLinearVelocity
            local horizontal = Vector3.new(vel.X, 0, vel.Z).Magnitude
            state.speedNow = humanoid.WalkSpeed
            state.horizontalSpeed = horizontal
            state.velocityNow = vel.Magnitude
            if state.lastPos and state.lastSample > 0 then
                local elapsed = math.max(now - state.lastSample, 1 / 240)
                local delta = (pos - state.lastPos).Magnitude / elapsed
                state.deltaSpeed = delta
                state.peakDeltaSpeed = math.max(state.peakDeltaSpeed, delta)
                state.peakHorizontalSpeed = math.max(state.peakHorizontalSpeed, horizontal)
                local threshold = math.max(state.movementMaxSpeed * 2.5, 90)
                if delta > threshold or horizontal > threshold then
                    state.spikeCount += 1
                    if now - state.lastSpikeLog >= 2.5 then
                        state.lastSpikeLog = now
                        addLog(string.format("Movement spike observed: delta %.1f / horizontal %.1f studs/s. Context required; not proof of cheating.", delta, horizontal), "WARN")
                    end
                end
            end
            state.lastPos = pos
            state.lastSample = now
            state.sampleCount += 1
        end
    end
    if safeAccumulator >= 0.4 then
        safeAccumulator = 0
        local zone = findLocalSafeZone()
        state.safeZoneName = zone
        local normalized = (zone ~= "Outside visible Safezone* parts" and zone ~= "Character not ready") and zone or nil
        if normalized ~= state.lastSafeZone then
            state.lastSafeZone = normalized
            addLog("Local safe-zone overlap changed: " .. (normalized or "outside visible zone geometry"), "ZONE")
        end
    end
    if refreshAccumulator >= 1 then
        refreshAccumulator = 0
        if state.page == "Overview" or state.page == "Movement" or state.page == "Safe Zone" then renderPage(state.page)
        elseif state.page == "Logs" then pageText.Text = getLogsText() end
    end
end))

-- Watch client-visible player and session attribute transitions.
for _, attr in ipairs(PLAYER_ATTRS) do
    table.insert(state.connections, LocalPlayer:GetAttributeChangedSignal(attr):Connect(function()
        addLog("Player attribute " .. attr .. " -> " .. fmt(LocalPlayer:GetAttribute(attr)), "ATTR")
        if state.page == "Overview" or state.page == "Match State" then renderPage(state.page) end
    end))
end
local session = getSession()
if session then
    for _, attr in ipairs(SESSION_ATTRS) do
        table.insert(state.connections, session:GetAttributeChangedSignal(attr):Connect(function()
            addLog("Session attribute " .. attr .. " -> " .. fmt(session:GetAttribute(attr)), "ROUND")
            if state.page == "Match State" then renderPage("Match State") end
        end))
    end
end

table.insert(state.connections, LocalPlayer.CharacterAdded:Connect(function(character)
    bindCharacter(character)
    renderPage(state.page)
end))

-- Detect newly replicated remotes (name/path only; never invoke them).
table.insert(state.connections, ReplicatedStorage.DescendantAdded:Connect(function(inst)
    if isRemote(inst) then
        addLog("New replicated remote visible: " .. fullName(inst), "REMOTE")
        scanRemotes()
        if state.page == "Remotes" then renderPage("Remotes") end
    end
end))

-- Init.
readMovementConfig()
scanRemotes()
refreshSafeZoneParts()
table.insert(state.connections, workspace.DescendantAdded:Connect(function(inst)
    if isSafeZonePart(inst) then table.insert(state.safeZoneParts, inst) end
end))
bindRemoteObservers()
bindCharacter(LocalPlayer.Character)
addLog("Client Audit started. Passive mode; no remotes fired and no game state changed.")
renderPage("Overview")
