--[[
    Build and Conquer - ESP Pesawat & Kapal (lihat dari jauh)
    ------------------------------------------------------------
    Berdiri sendiri: tidak mengunduh apa pun, tidak mengirim apa pun, tanpa webhook / auto rejoin.

    Menampilkan label di atas setiap pesawat/heli (workspace.Helicopters) dan kapal/kapal selam
    (workspace.Ships) yang terlihat dari jarak berapa pun, tembus gedung dan medan:
        [jenis] [pemilik] HP% status jarak

    Panel: geser judulnya. Tombol RightShift = sembunyikan/tampilkan panel.
    Jalankan ulang = versi lama berhenti sendiri.
]]
if game.GameId ~= 10757247806 and game.PlaceId ~= 128932993700586 then
    warn("[BC ESP] Bukan game Build and Conquer, script berhenti.")
    return
end

local G = (getgenv and getgenv()) or _G
if G.BC_AIRNAV_ESP then pcall(G.BC_AIRNAV_ESP.stop) G.BC_AIRNAV_ESP = nil end
if not game:IsLoaded() then game.Loaded:Wait() end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local lp = Players.LocalPlayer
local GUI_PARENT = (gethui and gethui()) or game:GetService("CoreGui")

---------------------------------------------------------------------
-- Pengaturan
---------------------------------------------------------------------
local K = {
    M_PER_STUD = 0.28,      -- konversi jarak ke meter (sama dengan game)
    MAX_DIST_M = 0,         -- 0 = tanpa batas jarak
    UPDATE_EVERY = 0.25,    -- detik antar update label
    RESCAN_EVERY = 3,       -- detik antar scan ulang folder
    STREAM_EVERY = 60,      -- detik antar "muat area jauh"
    TOGGLE_KEY = Enum.KeyCode.RightShift,
    SUB_DIVE_Z = 1.5,
}

local CATS = {
    { id = "air",  label = "Pesawat / Heli", color = Color3.fromRGB(255, 200, 60),  on = true },
    { id = "ship", label = "Kapal",          color = Color3.fromRGB(90, 160, 255),  on = true },
    { id = "sub",  label = "Kapal selam",    color = Color3.fromRGB(0, 255, 190),   on = true },
}
local CAT = {}
for _, c in ipairs(CATS) do CAT[c.id] = c end

local MINE_COLOR = Color3.fromRGB(80, 220, 80)
local DEAD_COLOR = Color3.fromRGB(150, 150, 150)

local opt = {
    show = true,        -- sakelar utama
    mine = false,       -- tampilkan unit milik sendiri
    hideDead = true,
    stream = true,      -- minta server memuat area sekitar semua plot (StreamingEnabled)
    highlight = false,  -- garis tepi unit (maks ~31 Highlight dari Roblox, yang terdekat didahulukan)
    panel = true,
}

---------------------------------------------------------------------
-- State
---------------------------------------------------------------------
local alive = true
local conns = {}
local entries = {}  -- model -> entry
local status = "Siap"

local function connect(sig, fn) conns[#conns + 1] = sig:Connect(fn) end
local function attr(i, k)
    local ok, v = pcall(i.GetAttribute, i, k)
    return ok and v or nil
end
local function num(i, ...)
    for _, k in ipairs({ ... }) do
        local v = tonumber(attr(i, k))
        if v then return v end
    end
    return nil
end
local function playerName(id)
    local p = id and Players:GetPlayerByUserId(id)
    return p and p.Name or (id and tostring(id) or "?")
end

local ShipKinds
task.spawn(function()
    pcall(function() ShipKinds = require(RS:WaitForChild("ShipKinds", 10)) end)
end)

local holder = Instance.new("Folder")
holder.Name = "BCAirNavEsp"
holder.Parent = GUI_PARENT

---------------------------------------------------------------------
-- Entry & label
---------------------------------------------------------------------
local function firstPart(m)
    if m:IsA("Model") and m.PrimaryPart then return m.PrimaryPart end
    return m:FindFirstChildWhichIsA("BasePart", true)
end

local function makeLabel(e)
    local bb = Instance.new("BillboardGui")
    bb.Name = "Esp"
    bb.AlwaysOnTop, bb.LightInfluence, bb.ResetOnSpawn = true, 0, false
    bb.Size = UDim2.fromOffset(280, 30)
    bb.StudsOffsetWorldSpace = Vector3.new(0, e.kind == "air" and 8 or 14, 0)
    bb.MaxDistance = K.MAX_DIST_M > 0 and (K.MAX_DIST_M / K.M_PER_STUD) or math.huge
    bb.Adornee = e.part

    local dot = Instance.new("Frame")
    dot.AnchorPoint = Vector2.new(0.5, 1)
    dot.Position = UDim2.new(0.5, 0, 1, 0)
    dot.Size = UDim2.fromOffset(8, 8)
    dot.BorderSizePixel = 0
    Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)
    dot.Parent = bb

    local t = Instance.new("TextLabel")
    t.BackgroundTransparency = 1
    t.Size = UDim2.new(1, 0, 1, -10)
    t.Font, t.TextSize, t.TextStrokeTransparency = Enum.Font.GothamBold, 13, 0
    t.Parent = bb

    bb.Enabled = false
    bb.Parent = holder
    e.bb, e.txt, e.dot = bb, t, dot
end

local function newEntry(m, kind)
    local part = firstPart(m)
    if not part then return nil end
    local e = { model = m, part = part, kind = kind, name = m.Name }
    if kind == "air" then
        e.name = tostring(attr(m, "HeliKind") or m.Name)
    elseif ShipKinds then
        task.spawn(function()
            local ok, n = pcall(ShipKinds.ClassName, m)
            if ok and n then e.name = tostring(n) end
        end)
    end
    makeLabel(e)
    return e
end

local function dropEntry(m)
    local e = entries[m]
    if not e then return end
    pcall(function() e.bb:Destroy() end)
    if e.hl then pcall(function() e.hl:Destroy() end) end
    entries[m] = nil
end

local function scanFolder(name, kindOf, seen)
    local f = workspace:FindFirstChild(name)
    for _, m in ipairs(f and f:GetChildren() or {}) do
        seen[m] = true
        local e = entries[m]
        if e and (not e.part or not e.part:IsDescendantOf(m)) then
            dropEntry(m)   -- part lama hilang (streaming), buat ulang
            e = nil
        end
        if not e and m:IsA("Model") then
            entries[m] = newEntry(m, kindOf(m))
        end
    end
end

local function scan()
    local seen = {}
    scanFolder("Helicopters", function() return "air" end, seen)
    scanFolder("Ships", function(m) return attr(m, "Submarine") == true and "sub" or "ship" end, seen)
    for m in pairs(entries) do
        if not seen[m] or not m.Parent then dropEntry(m) end
    end
end

---------------------------------------------------------------------
-- Info per unit
---------------------------------------------------------------------
local function ownerOf(e) return tonumber(attr(e.model, "OwnerUserId")) end
local function isMine(e) return ownerOf(e) == lp.UserId end
local function isDead(e) return attr(e.model, "Destroyed") == true end
local function submerged(e)
    local mo = attr(e.model, "ShipMotion")
    return typeof(mo) == "Vector3" and mo.Z > K.SUB_DIVE_Z
end

local function healthText(e)
    local hp, mx
    if e.kind == "air" then
        hp = num(e.model, "HeliHealth", "Health", "HP")
        mx = num(e.model, "HeliHealthMax", "MaxHealth", "HealthMax", "MaxHP")
    else
        hp = num(e.model, "ShipHealth", "Health")
        mx = num(e.model, "ShipHealthMax", "MaxHealth", "HealthMax")
    end
    if hp and mx and mx > 0 then return (" %d%%"):format(hp / mx * 100) end
    return ""
end

local function stateText(e)
    if e.kind == "air" then
        local mode = attr(e.model, "HeliMode")
        if mode == "Parked" or mode == "Landed" then return " DARAT" end
        if mode == "Flying" or mode == "Hover" then return " TERBANG" end
        return mode and (" " .. tostring(mode)) or ""
    end
    if e.kind == "sub" and submerged(e) then return " SELAM" end
    return ""
end

local function wanted(e, dead)
    if not opt.show or not CAT[e.kind].on then return false end
    if dead and opt.hideDead then return false end
    if isMine(e) then return opt.mine end
    return true
end

local function setHighlight(e, on, color)
    if on then
        if not e.hl then
            local h = Instance.new("Highlight")
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.FillTransparency, h.OutlineTransparency = 0.75, 0
            h.Adornee = e.model
            h.Parent = holder
            e.hl = h
        end
        e.hl.FillColor, e.hl.OutlineColor = color, color
    elseif e.hl then
        e.hl:Destroy()
        e.hl = nil
    end
end

local counts = { air = 0, ship = 0, sub = 0 }

local function updateLabels()
    local cam = workspace.CurrentCamera
    local camPos = cam and cam.CFrame.Position or Vector3.zero
    counts.air, counts.ship, counts.sub = 0, 0, 0
    local hlList = {}

    for m, e in pairs(entries) do
        if not m.Parent then dropEntry(m) continue end
        local dead = isDead(e)
        local show = wanted(e, dead)
        if show then
            counts[e.kind] += 1
            local ok, cf = pcall(m.GetPivot, m)
            local pos = ok and cf.Position or e.part.Position
            local dist = (pos - camPos).Magnitude
            local color = dead and DEAD_COLOR or (isMine(e) and MINE_COLOR or CAT[e.kind].color)
            e.txt.Text = ("%s%s [%s]%s%s %dm"):format(dead and "[HANCUR] " or "", e.name, playerName(ownerOf(e)),
                healthText(e), stateText(e), math.floor(dist * K.M_PER_STUD + 0.5))
            e.txt.TextColor3, e.dot.BackgroundColor3 = color, color
            if opt.highlight and not dead then hlList[#hlList + 1] = { e = e, d = dist, c = color } end
        end
        if e.bb.Enabled ~= show then e.bb.Enabled = show end
    end

    -- Highlight: hanya 30 terdekat (batas Roblox ~31)
    table.sort(hlList, function(a, b) return a.d < b.d end)
    local keep = {}
    for i = 1, math.min(30, #hlList) do keep[hlList[i].e] = hlList[i].c end
    for _, e in pairs(entries) do
        pcall(setHighlight, e, keep[e] ~= nil, keep[e])
    end
end

---------------------------------------------------------------------
-- Muat area jauh (StreamingEnabled): server hanya mengirim unit di dekat kita.
-- RequestStreamAroundAsync meminta server memuat area sekitar tiap plot pemain.
---------------------------------------------------------------------
local streaming = false
local function streamAll()
    if streaming or not workspace.StreamingEnabled then return end
    streaming = true
    status = "Memuat area jauh..."
    local points = {}
    local plots = workspace:FindFirstChild("Plots")
    for _, p in ipairs(plots and plots:GetChildren() or {}) do
        local ok, c = pcall(function() return p:IsA("BasePart") and p.Position or p:GetPivot().Position end)
        if ok then points[#points + 1] = c end
    end
    -- juga posisi terakhir unit yang sudah dikenal (supaya tetap termuat saat bergerak jauh)
    for m, e in pairs(entries) do
        local ok, cf = pcall(m.GetPivot, m)
        if ok then points[#points + 1] = cf.Position end
    end
    for _, c in ipairs(points) do
        if not alive or not opt.stream then break end
        pcall(lp.RequestStreamAroundAsync, lp, c, 10)
    end
    status = ("Area dimuat (%d titik)"):format(#points)
    streaming = false
end

---------------------------------------------------------------------
-- Panel
---------------------------------------------------------------------
local gui = Instance.new("ScreenGui")
gui.Name, gui.ResetOnSpawn, gui.DisplayOrder = "BCAirNavEspPanel", false, 60
local W = 230
local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(W, 10)
frame.Position = UDim2.new(0, 20, 0.35, 0)
frame.BackgroundColor3, frame.BorderSizePixel = Color3.fromRGB(22, 24, 30), 0
frame.Active, frame.Draggable = true, true
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

local y = 6
local function label(text, size, color, h)
    local t = Instance.new("TextLabel")
    t.BackgroundTransparency = 1
    t.Position, t.Size = UDim2.fromOffset(10, y), UDim2.fromOffset(W - 20, h or 20)
    t.Font, t.TextSize, t.TextColor3 = Enum.Font.GothamBold, size, color
    t.TextXAlignment, t.TextWrapped = Enum.TextXAlignment.Left, true
    t.Text = text
    t.Parent = frame
    y += (h or 20) + 2
    return t
end
local function toggle(text, get, set, color)
    local b = Instance.new("TextButton")
    b.Position, b.Size = UDim2.fromOffset(10, y), UDim2.fromOffset(W - 20, 24)
    b.BorderSizePixel = 0
    b.Font, b.TextSize, b.TextColor3 = Enum.Font.GothamBold, 12, Color3.new(1, 1, 1)
    b.Parent = frame
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
    local function refresh()
        local on = get()
        b.Text = ("%s: %s"):format(text, on and "ON" or "OFF")
        b.BackgroundColor3 = on and (color or Color3.fromRGB(40, 150, 80)) or Color3.fromRGB(55, 60, 75)
    end
    connect(b.MouseButton1Click, function() set(not get()) refresh() end)
    refresh()
    y += 28
end

label("ESP Pesawat & Kapal", 14, Color3.fromRGB(225, 228, 235))
toggle("ESP", function() return opt.show end, function(v) opt.show = v end)
for _, c in ipairs(CATS) do
    toggle(c.label, function() return c.on end, function(v) c.on = v end, c.color:Lerp(Color3.new(0, 0, 0), 0.35))
end
toggle("Milik sendiri", function() return opt.mine end, function(v) opt.mine = v end)
toggle("Sembunyikan yang hancur", function() return opt.hideDead end, function(v) opt.hideDead = v end)
toggle("Garis tepi (Highlight)", function() return opt.highlight end, function(v) opt.highlight = v end)
toggle("Muat area jauh", function() return opt.stream end, function(v)
    opt.stream = v
    if v then task.spawn(streamAll) end
end)
local info = label("", 11, Color3.fromRGB(150, 155, 165), 46)
frame.Size = UDim2.fromOffset(W, y + 4)
gui.Parent = GUI_PARENT

connect(UIS.InputBegan, function(input, processed)
    if processed then return end
    if input.KeyCode == K.TOGGLE_KEY then
        opt.panel = not opt.panel
        frame.Visible = opt.panel
    end
end)

---------------------------------------------------------------------
-- Watcher & loop
---------------------------------------------------------------------
local dirty = true
for _, name in ipairs({ "Helicopters", "Ships" }) do
    task.spawn(function()
        local f = workspace:WaitForChild(name, 60)
        if not f or not alive then return end
        connect(f.ChildAdded, function() dirty = true end)
        connect(f.ChildRemoved, function(m) dropEntry(m) end)
        dirty = true
    end)
end

local function stop()
    alive = false
    for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    for m in pairs(entries) do dropEntry(m) end
    pcall(function() holder:Destroy() end)
    pcall(function() gui:Destroy() end)
end
G.BC_AIRNAV_ESP = { stop = stop }

task.spawn(function()
    local lastScan, lastStream = -math.huge, -math.huge
    while alive do
        local now = os.clock()
        if dirty or now - lastScan >= K.RESCAN_EVERY then
            dirty, lastScan = false, now
            local ok, err = pcall(scan)
            if not ok then status = "Scan error: " .. tostring(err) end
        end
        if opt.stream and now - lastStream >= K.STREAM_EVERY then
            lastStream = now
            task.spawn(streamAll)
        end
        local ok, err = pcall(updateLabels)
        if not ok then status = "Update error: " .. tostring(err) end
        info.Text = ("Pesawat %d | Kapal %d | Selam %d\n%s\n[RightShift] sembunyikan panel")
            :format(counts.air, counts.ship, counts.sub, status)
        task.wait(K.UPDATE_EVERY)
    end
end)

print("[BC ESP] Pesawat & kapal aktif. RightShift = sembunyikan panel.")
