--[[
    =====================================================
      NPC & PORTAL NAVIGATOR  (Roblox, LocalScript / Executor)
    =====================================================
    Fitur:
      • Scan seluruh NPC & portal di map
      • Hasil scan tampil di pop-up (filter Semua/NPC/Portal + pencarian)
      • TP     : teleport ke DEPAN NPC / ke BELAKANG portal
      • Jalan  : berjalan manual memakai WASD
                 - rute dihitung dulu (PathfindingService) & divalidasi
                 - jalan hanya kalau rute valid
                 - tersangkut -> mundur -> hitung ulang rute
                 - lompat otomatis kalau perlu
      • Floating window bisa digeser, tombol minimize (–) & tutup (X)
]]

---------------------------------------------------------------------
-- Hentikan instance lama kalau script dijalankan ulang
---------------------------------------------------------------------
local genv = (getgenv and getgenv()) or _G
if genv.__NavNPCPortalCleanup then
    pcall(genv.__NavNPCPortalCleanup)
end

---------------------------------------------------------------------
-- Services
---------------------------------------------------------------------
local Players     = game:GetService("Players")
local RunService  = game:GetService("RunService")
local UIS         = game:GetService("UserInputService")
local PFS         = game:GetService("PathfindingService")
local LP          = Players.LocalPlayer

local VIM
pcall(function() VIM = game:GetService("VirtualInputManager") end)

---------------------------------------------------------------------
-- Pengaturan
---------------------------------------------------------------------
local CONFIG = {
    NPC_FRONT_DIST    = 4,     -- jarak berdiri di depan NPC
    PORTAL_BACK_DIST  = 5,     -- jarak di belakang portal (TP)
    WAYPOINT_REACH    = 2.2,   -- dianggap sampai di waypoint
    ARRIVE_DIST       = 3,     -- dianggap sampai di tujuan
    STUCK_TIME        = 1.0,   -- interval cek tersangkut (detik)
    STUCK_MIN_MOVE    = 0.8,   -- minimal gerak per interval (stud)
    WAYPOINT_TIMEOUT  = 8,     -- maksimal waktu per waypoint (detik)
    MAX_RETRY         = 8,     -- maksimal hitung ulang rute
    BACKOFF_TIME      = 0.7,   -- lama mundur saat tersangkut
    RETARGET_DIST     = 6,     -- NPC pindah sejauh ini -> hitung ulang
    PORTAL_KEYWORDS   = { "portal", "teleport", "warp", "gateway", "gate" },
    NPC_KEYWORDS      = { "npc", "quest", "merchant", "shop", "vendor", "trader", "dealer" },
}

local State = {
    entries  = {},
    token    = nil,         -- token proses jalan aktif
    useVIM   = VIM ~= nil,  -- true = WASD (VirtualInputManager), false = Humanoid:Move
    showPath = true,
    pressed  = {},
    conns    = {},
}

---------------------------------------------------------------------
-- Helper karakter
---------------------------------------------------------------------
local function getChar()
    local c = LP.Character
    if not c then return end
    local h = c:FindFirstChildOfClass("Humanoid")
    local r = c:FindFirstChild("HumanoidRootPart")
    if h and r and h.Health > 0 then
        return c, h, r
    end
end

local function flat(v)
    return Vector3.new(v.X, 0, v.Z)
end

local function flatLook(cf)
    local lv = flat(cf.LookVector)
    if lv.Magnitude < 0.01 then return Vector3.new(0, 0, -1) end
    return lv.Unit
end

---------------------------------------------------------------------
-- Folder visual rute
---------------------------------------------------------------------
local pathFolder = Instance.new("Folder")
pathFolder.Name = "__NavPathVisual"
pathFolder.Parent = workspace.CurrentCamera

local function getPathFolder()
    if not pathFolder or not pathFolder.Parent then
        pathFolder = Instance.new("Folder")
        pathFolder.Name = "__NavPathVisual"
        pathFolder.Parent = workspace.CurrentCamera
    end
    return pathFolder
end

local function clearPath()
    if pathFolder then pathFolder:ClearAllChildren() end
end

local function drawPath(wps)
    clearPath()
    if not State.showPath then return end
    local f = getPathFolder()
    for i, wp in ipairs(wps) do
        local p = Instance.new("Part")
        p.Shape = Enum.PartType.Ball
        p.Size = Vector3.new(0.7, 0.7, 0.7)
        p.Anchored = true
        p.CanCollide = false
        p.CanQuery = false
        p.CanTouch = false
        p.Material = Enum.Material.Neon
        p.Color = (wp.Action == Enum.PathWaypointAction.Jump) and Color3.fromRGB(255, 80, 80)
            or (i == #wps and Color3.fromRGB(80, 255, 120))
            or Color3.fromRGB(0, 200, 255)
        p.Position = wp.Position + Vector3.new(0, 0.5, 0)
        p.Parent = f
    end
end

---------------------------------------------------------------------
-- Raycast
---------------------------------------------------------------------
local function rayParams(extra)
    local p = RaycastParams.new()
    p.FilterType = Enum.RaycastFilterType.Exclude
    local ex = { getPathFolder() }
    if LP.Character then table.insert(ex, LP.Character) end
    if extra then table.insert(ex, extra) end
    p.FilterDescendantsInstances = ex
    return p
end

local function groundAt(pos, exclude)
    local res = workspace:Raycast(pos + Vector3.new(0, 8, 0), Vector3.new(0, -80, 0), rayParams(exclude))
    return res and res.Position or pos
end

-- "jump" = rintangan rendah (bisa dilompati), "wall" = tembok tinggi, nil = bebas
local function obstacleAhead(root, dir)
    if not dir or dir.Magnitude < 0.01 then return nil end
    local p = rayParams()
    local low  = workspace:Raycast(root.Position + Vector3.new(0, -1.6, 0), dir * 3, p)
    if not low or not low.Instance.CanCollide then return nil end
    local high = workspace:Raycast(root.Position + Vector3.new(0, 1.8, 0), dir * 3, p)
    if high and high.Instance.CanCollide then return "wall" end
    return "jump"
end

---------------------------------------------------------------------
-- Input WASD
---------------------------------------------------------------------
local KEYS = { W = Enum.KeyCode.W, A = Enum.KeyCode.A, S = Enum.KeyCode.S, D = Enum.KeyCode.D }

local function sendKey(down, key)
    if not VIM then return false end
    return pcall(function() VIM:SendKeyEvent(down, key, false, game) end)
end

local function setKeys(want)
    for name, kc in pairs(KEYS) do
        local w = want[name] == true
        if State.pressed[name] ~= w then
            State.pressed[name] = w
            sendKey(w, kc)
        end
    end
end

local function releaseAll()
    setKeys({})
    local _, h = getChar()
    if h then h:Move(Vector3.zero, false) end
end

-- Gerak ke arah dunia 'dir' dengan menekan kombinasi WASD relatif kamera
local function moveDir(dir)
    local _, h, r = getChar()
    if not h then return end
    dir = flat(dir)
    if dir.Magnitude < 0.05 then releaseAll() return end
    dir = dir.Unit

    if State.useVIM and VIM then
        local tb = UIS:GetFocusedTextBox()
        if tb then tb:ReleaseFocus() end

        local cam = workspace.CurrentCamera
        local f = flat(cam.CFrame.LookVector)
        if f.Magnitude < 0.01 then f = flatLook(r.CFrame) end
        f = f.Unit
        local rt = f:Cross(Vector3.new(0, 1, 0))

        local fd, rd = dir:Dot(f), dir:Dot(rt)
        local T = 0.38 -- ambang 8 arah
        setKeys({
            W = fd >  T,
            S = fd < -T,
            D = rd >  T,
            A = rd < -T,
        })
    else
        h:Move(dir, false)
    end
end

local function doJump()
    local _, h = getChar()
    if not h or h.FloorMaterial == Enum.Material.Air then return end
    if State.useVIM and VIM then
        sendKey(true, Enum.KeyCode.Space)
        task.delay(0.15, function() sendKey(false, Enum.KeyCode.Space) end)
    end
    h.Jump = true
end

---------------------------------------------------------------------
-- Data target
---------------------------------------------------------------------
local function entryValid(e)
    return e and e.inst and e.inst.Parent ~= nil and e.inst:IsDescendantOf(workspace)
end

local function entryCF(e)
    if e.part and e.part.Parent then
        if e.kind == "NPC" then
            return e.part.CFrame, e.part.Size
        end
    end
    local inst = e.inst
    if inst:IsA("BasePart") then
        return inst.CFrame, inst.Size
    elseif inst:IsA("Model") then
        local ok, cf = pcall(inst.GetPivot, inst)
        local ok2, size = pcall(inst.GetExtentsSize, inst)
        if ok then return cf, (ok2 and size or Vector3.new(4, 4, 4)) end
    end
    return CFrame.new(), Vector3.one
end

local function standOffset()
    local _, h, r = getChar()
    if not h then return 3 end
    return h.HipHeight + r.Size.Y / 2 + 0.3
end

-- Posisi berdiri depan NPC / belakang portal (untuk TP)
local function tpCFrame(e)
    local cf, size = entryCF(e)
    local look = flatLook(cf)
    local stand
    if e.kind == "NPC" then
        stand = cf.Position + look * CONFIG.NPC_FRONT_DIST
    else
        stand = cf.Position - look * (size.Z / 2 + CONFIG.PORTAL_BACK_DIST)
    end
    local g = groundAt(stand, e.inst)
    local pos = g + Vector3.new(0, standOffset(), 0)
    local lookAt = Vector3.new(cf.Position.X, pos.Y, cf.Position.Z)
    if (lookAt - pos).Magnitude < 0.1 then lookAt = pos + look end
    return CFrame.lookAt(pos, lookAt)
end

-- Titik tujuan jalan: depan NPC / tengah portal (masuk)
local function walkGoal(e)
    local cf = entryCF(e)
    if e.kind == "NPC" then
        return groundAt(cf.Position + flatLook(cf) * CONFIG.NPC_FRONT_DIST, e.inst)
    else
        return groundAt(cf.Position, e.inst)
    end
end

---------------------------------------------------------------------
-- SCAN
---------------------------------------------------------------------
local function hasKeyword(s, list)
    s = string.lower(s)
    for _, k in ipairs(list) do
        if string.find(s, k, 1, true) then return true end
    end
    return false
end

local function scanMap()
    local results, added = {}, {}

    added[getPathFolder()] = true
    for _, pl in ipairs(Players:GetPlayers()) do
        if pl.Character then added[pl.Character] = true end
    end

    local function underAdded(inst)
        local p = inst.Parent
        while p and p ~= workspace do
            if added[p] then return true end
            p = p.Parent
        end
        return false
    end

    local function add(inst, kind, part, name)
        added[inst] = true
        table.insert(results, { inst = inst, kind = kind, part = part, name = name })
    end

    local list = workspace:GetDescendants()
    for i, d in ipairs(list) do
        if i % 4000 == 0 then task.wait() end

        if added[d] or d:IsA("Terrain") or underAdded(d) then
            -- lewati
        elseif d:IsA("Model") then
            local hum = d:FindFirstChildOfClass("Humanoid")
            if hum and not Players:GetPlayerFromCharacter(d) then
                local root = d:FindFirstChild("HumanoidRootPart") or d.PrimaryPart
                    or d:FindFirstChild("Torso") or d:FindFirstChild("Head")
                    or d:FindFirstChildWhichIsA("BasePart")
                if root then add(d, "NPC", root, d.Name) end
            elseif hasKeyword(d.Name, CONFIG.PORTAL_KEYWORDS) and d:FindFirstChildWhichIsA("BasePart", true) then
                add(d, "Portal", nil, d.Name)
            elseif hasKeyword(d.Name, CONFIG.NPC_KEYWORDS) then
                local looksLikeNpc = d:FindFirstChild("Head")
                    or d:FindFirstChildOfClass("AnimationController")
                    or d:FindFirstChildWhichIsA("ProximityPrompt", true)
                local part = d.PrimaryPart or d:FindFirstChild("Head") or d:FindFirstChildWhichIsA("BasePart", true)
                if looksLikeNpc and part then add(d, "NPC", part, d.Name) end
            end
        elseif d:IsA("BasePart") then
            local parent = d.Parent
            local inPortalFolder = parent and parent:IsA("Folder") and hasKeyword(parent.Name, CONFIG.PORTAL_KEYWORDS)
            if hasKeyword(d.Name, CONFIG.PORTAL_KEYWORDS) or inPortalFolder then
                local nm = d.Name
                if parent and parent ~= workspace then nm = nm .. " · " .. parent.Name end
                add(d, "Portal", d, nm)
            end
        end
    end

    State.entries = results
    return results
end

---------------------------------------------------------------------
-- PATHFINDING
---------------------------------------------------------------------
local function computePath(from, goal)
    local path = PFS:CreatePath({
        AgentRadius = 2,
        AgentHeight = 5,
        AgentCanJump = true,
        AgentCanClimb = true,
        WaypointSpacing = 4,
    })
    local ok = pcall(function() path:ComputeAsync(from, goal) end)
    if ok and path.Status == Enum.PathStatus.Success then
        local wps = path:GetWaypoints()
        if #wps > 0 then
            -- validasi: titik terakhir benar-benar dekat tujuan
            if (wps[#wps].Position - goal).Magnitude <= 6 then
                return path, wps
            end
        end
    end
end

-- Cari rute; kalau titik tujuan tak terjangkau, coba titik di sekelilingnya
local function findRoute(goal, e, token)
    local _, _, r = getChar()
    if not r then return end
    local from = r.Position

    local path, wps = computePath(from, goal)
    if path then return path, wps, goal end

    for _, rad in ipairs({ 4, 7, 10 }) do
        for i = 0, 7 do
            if State.token ~= token then return end
            local a = i * math.pi / 4
            local g = groundAt(goal + Vector3.new(math.cos(a) * rad, 0, math.sin(a) * rad), e.inst)
            path, wps = computePath(from, g)
            if path then return path, wps, g end
        end
    end
end

---------------------------------------------------------------------
-- STATUS (diisi setelah GUI dibuat)
---------------------------------------------------------------------
local setStatus = function() end

---------------------------------------------------------------------
-- Gerak: ikuti rute, mundur, pendekatan akhir
---------------------------------------------------------------------
local function backOff(lastDir, token)
    local _, _, r = getChar()
    if not r then return end
    local dir = (lastDir and lastDir.Magnitude > 0.01) and -lastDir or -flatLook(r.CFrame)
    local t0 = os.clock()
    local jumped = false
    while os.clock() - t0 < CONFIG.BACKOFF_TIME and State.token == token do
        moveDir(dir)
        if not jumped and os.clock() - t0 > CONFIG.BACKOFF_TIME / 2 then
            doJump()
            jumped = true
        end
        RunService.Heartbeat:Wait()
    end
    if State.token == token then releaseAll() end
    task.wait(0.15)
end

local function followPath(path, wps, e, token, origGoal)
    local result = "arrived"
    local curIndex = 2
    local blocked = false
    local bconn = path.Blocked:Connect(function(idx)
        if idx >= curIndex then blocked = true end
    end)

    local _, _, r0 = getChar()
    local lastCheckPos = r0 and r0.Position or Vector3.zero
    local lastCheckT = os.clock()
    local stuckHits = 0
    local lastDir = Vector3.zero

    for i = 2, #wps do
        curIndex = i
        local wp = wps[i]
        if wp.Action == Enum.PathWaypointAction.Jump then doJump() end
        local t0 = os.clock()

        while true do
            if State.token ~= token then result = "cancel" break end
            local _, _, r = getChar()
            if not r then result = "cancel" break end
            if blocked then result = "blocked" break end

            local diff = wp.Position - r.Position
            local fl = flat(diff)
            if fl.Magnitude < CONFIG.WAYPOINT_REACH and math.abs(diff.Y) < 6 then break end

            if fl.Magnitude > 0.01 then lastDir = fl.Unit end
            moveDir(fl)

            -- lompat bila perlu
            if obstacleAhead(r, lastDir) == "jump" then doJump() end
            if diff.Y > 2.5 and fl.Magnitude < 6 then doJump() end

            -- deteksi tersangkut
            if os.clock() - lastCheckT >= CONFIG.STUCK_TIME then
                local moved = flat(r.Position - lastCheckPos).Magnitude
                if moved < CONFIG.STUCK_MIN_MOVE then
                    stuckHits += 1
                    if stuckHits == 1 then
                        doJump() -- coba lompat dulu
                    else
                        result = "stuck"
                        break
                    end
                else
                    stuckHits = 0
                end
                lastCheckPos = r.Position
                lastCheckT = os.clock()
            end

            -- NPC berpindah tempat
            if e.kind == "NPC" and entryValid(e) then
                local ng = walkGoal(e)
                if (ng - origGoal).Magnitude > CONFIG.RETARGET_DIST then
                    result = "retarget"
                    break
                end
            end

            if os.clock() - t0 > CONFIG.WAYPOINT_TIMEOUT then result = "stuck" break end
            RunService.Heartbeat:Wait()
        end

        if result ~= "arrived" then break end
    end

    bconn:Disconnect()
    return result, lastDir
end

-- Langkah terakhir langsung ke target (tanpa path)
local function finalApproach(e, token)
    local t0 = os.clock()
    while os.clock() - t0 < 2.5 and State.token == token and entryValid(e) do
        local _, _, r = getChar()
        if not r then break end
        local target, reach
        if e.kind == "NPC" then
            target = walkGoal(e)
            reach = CONFIG.ARRIVE_DIST
        else
            local cf, size = entryCF(e)
            target = cf.Position
            reach = math.max(size.X, size.Z) / 2 + 0.5
        end
        local fl = flat(target - r.Position)
        if fl.Magnitude < reach then break end
        moveDir(fl)
        if obstacleAhead(r, fl.Unit) == "jump" then doJump() end
        RunService.Heartbeat:Wait()
    end
    releaseAll()

    -- hadapkan badan ke NPC
    if e.kind == "NPC" and entryValid(e) then
        local _, _, r = getChar()
        if r then
            local p = entryCF(e).Position
            local look = Vector3.new(p.X, r.Position.Y, p.Z)
            if (look - r.Position).Magnitude > 0.1 then
                r.CFrame = CFrame.lookAt(r.Position, look)
            end
        end
    end
end

---------------------------------------------------------------------
-- Kontrol utama
---------------------------------------------------------------------
local COLOR_OK   = Color3.fromRGB(120, 255, 140)
local COLOR_WARN = Color3.fromRGB(255, 210, 90)
local COLOR_BAD  = Color3.fromRGB(255, 110, 110)
local COLOR_INFO = Color3.fromRGB(200, 220, 255)

local function stopWalk(msg)
    State.token = nil
    releaseAll()
    clearPath()
    if msg then setStatus(msg, COLOR_INFO) end
end

local function teleportTo(e)
    stopWalk()
    if not entryValid(e) then setStatus("❌ Target sudah tidak ada", COLOR_BAD) return end
    local _, _, r = getChar()
    if not r then setStatus("❌ Karakter belum siap", COLOR_BAD) return end
    r.AssemblyLinearVelocity = Vector3.zero
    r.CFrame = tpCFrame(e)
    setStatus(("⚡ Teleport ke %s %s"):format(e.kind == "NPC" and "depan" or "belakang", e.name), COLOR_OK)
end

local function startWalk(e)
    stopWalk()
    local token = {}
    State.token = token

    task.spawn(function()
        local retries = 0
        local lastDir

        while State.token == token do
            if not entryValid(e) then setStatus("❌ Target sudah tidak ada", COLOR_BAD) break end
            if not getChar() then setStatus("❌ Karakter belum siap", COLOR_BAD) break end

            local goal = walkGoal(e)
            setStatus(("🧮 Menghitung rute ke %s... (%d/%d)"):format(e.name, retries + 1, CONFIG.MAX_RETRY + 1), COLOR_INFO)

            local path, wps = findRoute(goal, e, token)
            if State.token ~= token then break end

            if not path then
                retries += 1
                if retries > CONFIG.MAX_RETRY then
                    setStatus("❌ Rute tidak ditemukan. Coba TP.", COLOR_BAD)
                    break
                end
                setStatus(("⚠ Rute belum valid, mundur & coba lagi (%d/%d)"):format(retries, CONFIG.MAX_RETRY), COLOR_WARN)
                backOff(lastDir, token)
                continue
            end

            -- rute valid -> baru jalan
            drawPath(wps)
            setStatus(("✅ Rute valid (%d titik). Berjalan..."):format(#wps), COLOR_OK)

            local result
            result, lastDir = followPath(path, wps, e, token, goal)

            if result == "arrived" then
                setStatus("🚶 Mendekati target...", COLOR_OK)
                finalApproach(e, token)
                if State.token == token then
                    setStatus("🎯 Sampai di " .. e.name, COLOR_OK)
                end
                break
            elseif result == "cancel" then
                break
            elseif result == "retarget" then
                setStatus("↻ NPC berpindah, hitung ulang rute...", COLOR_WARN)
                releaseAll()
            else
                retries += 1
                if retries > CONFIG.MAX_RETRY then
                    setStatus("❌ Gagal: terlalu sering tersangkut", COLOR_BAD)
                    break
                end
                setStatus(("⚠ %s! Mundur & hitung ulang (%d/%d)"):format(
                    result == "blocked" and "Rute terhalang" or "Tersangkut", retries, CONFIG.MAX_RETRY), COLOR_WARN)
                clearPath()
                backOff(lastDir, token)
            end
        end

        if State.token == token then
            State.token = nil
            releaseAll()
            clearPath()
        end
    end)
end

---------------------------------------------------------------------
-- GUI
---------------------------------------------------------------------
local function new(class, props, children)
    local o = Instance.new(class)
    for k, v in pairs(props or {}) do o[k] = v end
    for _, c in ipairs(children or {}) do c.Parent = o end
    return o
end

local function corner(r) return new("UICorner", { CornerRadius = UDim.new(0, r or 6) }) end
local function stroke(c) return new("UIStroke", { Color = c or Color3.fromRGB(70, 80, 110), Thickness = 1 }) end

local BG     = Color3.fromRGB(24, 26, 34)
local BG2    = Color3.fromRGB(34, 37, 48)
local ACCENT = Color3.fromRGB(70, 130, 255)
local TEXT   = Color3.fromRGB(235, 238, 245)
local SUB    = Color3.fromRGB(150, 158, 180)

local gui = new("ScreenGui", {
    Name = "NavNPCPortal",
    ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    IgnoreGuiInset = true,
})
local okParent = pcall(function()
    gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
end)
if not okParent or not gui.Parent then
    gui.Parent = LP:WaitForChild("PlayerGui")
end

local function makeDraggable(handle, frame)
    local dragging, startInput, startPos
    handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            startInput = input.Position
            startPos = frame.Position
            local c
            c = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    c:Disconnect()
                end
            end)
        end
    end)
    table.insert(State.conns, UIS.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - startInput
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
end

local function button(text, color, props)
    local b = new("TextButton", {
        Text = text,
        BackgroundColor3 = color or BG2,
        TextColor3 = TEXT,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        AutoButtonColor = true,
        Size = UDim2.new(1, 0, 0, 30),
    }, { corner(6) })
    for k, v in pairs(props or {}) do b[k] = v end
    return b
end

local function titleBar(parent, titleText, withMinimize)
    local bar = new("Frame", {
        Size = UDim2.new(1, 0, 0, 30),
        BackgroundColor3 = BG2,
        Parent = parent,
    }, { corner(8) })
    new("TextLabel", {
        Text = titleText,
        Size = UDim2.new(1, -70, 1, 0),
        Position = UDim2.new(0, 10, 0, 0),
        BackgroundTransparency = 1,
        TextColor3 = TEXT,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextXAlignment = Enum.TextXAlignment.Left,
        Name = "Title",
        Parent = bar,
    })
    local close = button("X", Color3.fromRGB(200, 60, 60), {
        Size = UDim2.new(0, 24, 0, 22),
        Position = UDim2.new(1, -28, 0, 4),
        Parent = bar,
    })
    local mini
    if withMinimize then
        mini = button("–", Color3.fromRGB(70, 76, 96), {
            Size = UDim2.new(0, 24, 0, 22),
            Position = UDim2.new(1, -56, 0, 4),
            Parent = bar,
        })
    end
    return bar, close, mini
end

-------------------- MAIN WINDOW --------------------
local MAIN_H = 252
local main = new("Frame", {
    Size = UDim2.new(0, 250, 0, MAIN_H),
    Position = UDim2.new(0, 40, 0.3, 0),
    BackgroundColor3 = BG,
    ClipsDescendants = true,
    Parent = gui,
}, { corner(8), stroke() })

local bar, btnClose, btnMini = titleBar(main, "🧭 NPC & Portal Nav", true)
makeDraggable(bar, main)

local body = new("Frame", {
    Size = UDim2.new(1, -16, 1, -40),
    Position = UDim2.new(0, 8, 0, 36),
    BackgroundTransparency = 1,
    Parent = main,
}, {
    new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
})

local btnScan = button("🔍 Scan NPC & Portal", ACCENT, { LayoutOrder = 1, Parent = body })

local statusLbl = new("TextLabel", {
    Text = "Siap. Tekan Scan.",
    Size = UDim2.new(1, 0, 0, 44),
    BackgroundColor3 = BG2,
    TextColor3 = COLOR_INFO,
    Font = Enum.Font.Gotham,
    TextSize = 12,
    TextWrapped = true,
    LayoutOrder = 2,
    Parent = body,
}, { corner(6), new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }) })

local btnStop  = button("⏹ Stop Jalan", Color3.fromRGB(150, 60, 60), { LayoutOrder = 3, Parent = body })
local btnInput = button("", BG2, { LayoutOrder = 4, Parent = body })
local btnPath  = button("", BG2, { LayoutOrder = 5, Parent = body })

new("TextLabel", {
    Text = "TP: depan NPC / belakang portal • Jalan: WASD + pathfinding",
    Size = UDim2.new(1, 0, 0, 28),
    BackgroundTransparency = 1,
    TextColor3 = SUB,
    Font = Enum.Font.Gotham,
    TextSize = 10,
    TextWrapped = true,
    LayoutOrder = 6,
    Parent = body,
})

setStatus = function(text, color)
    if statusLbl and statusLbl.Parent then
        statusLbl.Text = text
        statusLbl.TextColor3 = color or COLOR_INFO
    end
end

local function refreshToggles()
    btnInput.Text = State.useVIM and "⌨ Input: WASD" or "🕹 Input: Humanoid:Move"
    btnPath.Text = State.showPath and "👁 Tampilkan Rute: ON" or "👁 Tampilkan Rute: OFF"
end
refreshToggles()

btnInput.MouseButton1Click:Connect(function()
    if not VIM and not State.useVIM then
        setStatus("VirtualInputManager tidak tersedia, pakai Move()", COLOR_WARN)
        return
    end
    releaseAll()
    State.useVIM = not State.useVIM
    refreshToggles()
end)

btnPath.MouseButton1Click:Connect(function()
    State.showPath = not State.showPath
    if not State.showPath then clearPath() end
    refreshToggles()
end)

btnStop.MouseButton1Click:Connect(function()
    stopWalk("⏹ Dihentikan")
end)

local minimized = false
btnMini.MouseButton1Click:Connect(function()
    minimized = not minimized
    body.Visible = not minimized
    main.Size = UDim2.new(0, 250, 0, minimized and 30 or MAIN_H)
    btnMini.Text = minimized and "+" or "–"
end)

-------------------- POPUP HASIL SCAN --------------------
local popup = new("Frame", {
    Size = UDim2.new(0, 360, 0, 400),
    Position = UDim2.new(0.5, -180, 0.5, -200),
    BackgroundColor3 = BG,
    Visible = false,
    ZIndex = 5,
    Parent = gui,
}, { corner(8), stroke(ACCENT) })

local pBar, pClose = titleBar(popup, "Hasil Scan", false)
makeDraggable(pBar, popup)
local pTitle = pBar:FindFirstChild("Title")

local tabsFrame = new("Frame", {
    Size = UDim2.new(1, -16, 0, 26),
    Position = UDim2.new(0, 8, 0, 36),
    BackgroundTransparency = 1,
    Parent = popup,
}, { new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6) }) })

local searchBox = new("TextBox", {
    PlaceholderText = "Cari nama...",
    Text = "",
    ClearTextOnFocus = false,
    Size = UDim2.new(1, -16, 0, 26),
    Position = UDim2.new(0, 8, 0, 68),
    BackgroundColor3 = BG2,
    TextColor3 = TEXT,
    PlaceholderColor3 = SUB,
    Font = Enum.Font.Gotham,
    TextSize = 12,
    Parent = popup,
}, { corner(6), new("UIPadding", { PaddingLeft = UDim.new(0, 8) }) })

local listFrame = new("ScrollingFrame", {
    Size = UDim2.new(1, -16, 1, -142),
    Position = UDim2.new(0, 8, 0, 100),
    BackgroundTransparency = 1,
    ScrollBarThickness = 5,
    CanvasSize = UDim2.new(),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
    BorderSizePixel = 0,
    Parent = popup,
}, { new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }) })

local btnRescan = button("🔄 Scan Ulang", ACCENT, {
    Size = UDim2.new(1, -16, 0, 28),
    Position = UDim2.new(0, 8, 1, -36),
    Parent = popup,
})

local currentFilter = "Semua"
local tabButtons = {}

local renderList -- forward

for _, name in ipairs({ "Semua", "NPC", "Portal" }) do
    local t = button(name, BG2, { Size = UDim2.new(0, 70, 1, 0), TextSize = 12, Parent = tabsFrame })
    tabButtons[name] = t
    t.MouseButton1Click:Connect(function()
        currentFilter = name
        renderList()
    end)
end

renderList = function()
    for name, t in pairs(tabButtons) do
        t.BackgroundColor3 = (name == currentFilter) and ACCENT or BG2
    end
    for _, c in ipairs(listFrame:GetChildren()) do
        if c:IsA("Frame") or c:IsA("TextLabel") then c:Destroy() end
    end

    local _, _, r = getChar()
    local myPos = r and r.Position or Vector3.zero
    local q = string.lower(searchBox.Text or "")

    local shown = {}
    local nNpc, nPortal = 0, 0
    for _, e in ipairs(State.entries) do
        if entryValid(e) then
            e.dist = (entryCF(e).Position - myPos).Magnitude
            if e.kind == "NPC" then nNpc += 1 else nPortal += 1 end
            local passFilter = currentFilter == "Semua" or currentFilter == e.kind
            local passSearch = q == "" or string.find(string.lower(e.name), q, 1, true)
            if passFilter and passSearch then table.insert(shown, e) end
        end
    end
    table.sort(shown, function(a, b) return a.dist < b.dist end)

    pTitle.Text = ("Hasil Scan  •  NPC: %d  Portal: %d"):format(nNpc, nPortal)

    if #shown == 0 then
        new("TextLabel", {
            Text = "Tidak ada hasil.",
            Size = UDim2.new(1, 0, 0, 30),
            BackgroundTransparency = 1,
            TextColor3 = SUB,
            Font = Enum.Font.Gotham,
            TextSize = 12,
            Parent = listFrame,
        })
        return
    end

    for i, e in ipairs(shown) do
        local item = new("Frame", {
            Size = UDim2.new(1, -6, 0, 46),
            BackgroundColor3 = BG2,
            LayoutOrder = i,
            Parent = listFrame,
        }, { corner(6) })

        new("TextLabel", {
            Text = (e.kind == "NPC" and "👤 " or "🌀 ") .. e.name,
            Size = UDim2.new(1, -130, 0, 22),
            Position = UDim2.new(0, 8, 0, 3),
            BackgroundTransparency = 1,
            TextColor3 = TEXT,
            Font = Enum.Font.GothamBold,
            TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Parent = item,
        })
        new("TextLabel", {
            Text = ("%s • %d stud"):format(e.kind, math.floor(e.dist)),
            Size = UDim2.new(1, -130, 0, 16),
            Position = UDim2.new(0, 8, 0, 25),
            BackgroundTransparency = 1,
            TextColor3 = e.kind == "NPC" and Color3.fromRGB(140, 200, 255) or Color3.fromRGB(200, 150, 255),
            Font = Enum.Font.Gotham,
            TextSize = 11,
            TextXAlignment = Enum.TextXAlignment.Left,
            Parent = item,
        })

        local tp = button("TP", Color3.fromRGB(150, 90, 230), {
            Size = UDim2.new(0, 52, 0, 30),
            Position = UDim2.new(1, -118, 0, 8),
            TextSize = 12,
            Parent = item,
        })
        local walk = button("Jalan", Color3.fromRGB(40, 160, 90), {
            Size = UDim2.new(0, 58, 0, 30),
            Position = UDim2.new(1, -62, 0, 8),
            TextSize = 12,
            Parent = item,
        })

        tp.MouseButton1Click:Connect(function()
            popup.Visible = false
            teleportTo(e)
        end)
        walk.MouseButton1Click:Connect(function()
            popup.Visible = false
            startWalk(e)
        end)
    end
end

searchBox:GetPropertyChangedSignal("Text"):Connect(function()
    if popup.Visible then renderList() end
end)

local scanning = false
local function doScan()
    if scanning then return end
    scanning = true
    setStatus("🔍 Scanning map...", COLOR_INFO)
    local ok, res = pcall(scanMap)
    scanning = false
    if not ok then
        setStatus("❌ Scan gagal: " .. tostring(res), COLOR_BAD)
        return
    end
    local nNpc, nPortal = 0, 0
    for _, e in ipairs(res) do
        if e.kind == "NPC" then nNpc += 1 else nPortal += 1 end
    end
    setStatus(("✅ Ditemukan %d NPC & %d portal. Pilih tujuan."):format(nNpc, nPortal), COLOR_OK)
    popup.Visible = true
    renderList()
end

btnScan.MouseButton1Click:Connect(doScan)
btnRescan.MouseButton1Click:Connect(doScan)
pClose.MouseButton1Click:Connect(function() popup.Visible = false end)

---------------------------------------------------------------------
-- Respawn & cleanup
---------------------------------------------------------------------
table.insert(State.conns, LP.CharacterAdded:Connect(function()
    if State.token then stopWalk("⚠ Respawn, jalan dihentikan") end
    State.pressed = {}
end))

local function cleanup()
    State.token = nil
    pcall(releaseAll)
    for _, c in ipairs(State.conns) do pcall(function() c:Disconnect() end) end
    State.conns = {}
    pcall(function() pathFolder:Destroy() end)
    pcall(function() gui:Destroy() end)
    genv.__NavNPCPortalCleanup = nil
end
genv.__NavNPCPortalCleanup = cleanup

btnClose.MouseButton1Click:Connect(cleanup)

setStatus(VIM and "Siap. Tekan Scan." or "Siap (VIM tidak ada → mode Move()).", COLOR_INFO)
if not VIM then State.useVIM = false refreshToggles() end
