--[[
    Navigator Loader (auto jalan lagi setelah rejoin / pindah server)
    Execute script ini SEKALI di executor. Tidak perlu mengubah file di GitHub.
    Versi ini menampilkan notifikasi di layar di setiap langkah.
]]

local SRC = [==[
local SRC = ...
local LINK = "https://raw.githubusercontent.com/ajimasaziz-lab/navigator/refs/heads/main/navigator.luau"

local function info(msg)
    print("[Navigator] " .. msg)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = "Navigator Loader",
            Text = msg,
            Duration = 5,
        })
    end)
end

info("Loader mulai...")

local env = (getgenv and getgenv()) or _G
local queueteleport = queue_on_teleport
    or (syn and syn.queue_on_teleport)
    or (fluxus and fluxus.queue_on_teleport)

-- 1) Titip loader ini ke server berikutnya (hanya sekali per server)
if queueteleport and not env.__NavQueueHooked then
    env.__NavQueueHooked = true
    game:GetService("Players").LocalPlayer.OnTeleport:Connect(function()
        if not env.__NavQueued then
            env.__NavQueued = true
            queueteleport("loadstring(" .. string.format("%q", SRC) .. ")(" .. string.format("%q", SRC) .. ")")
        end
    end)
    info("Auto-rejoin aktif")
elseif not queueteleport then
    info("Executor TIDAK mendukung queue_on_teleport (auto-rejoin mati)")
end

-- 2) Tunggu game & karakter selesai loading
if not game:IsLoaded() then game.Loaded:Wait() end
local lp = game:GetService("Players").LocalPlayer
if not lp.Character then
    info("Menunggu karakter...")
    lp.CharacterAdded:Wait()
end

-- 3) Ambil Navigator dari GitHub
info("Mengambil script dari GitHub...")
local ok, code = pcall(function() return game:HttpGet(LINK) end)
if not ok or type(code) ~= "string" or code == "" then
    info("GAGAL ambil dari GitHub: " .. tostring(code))
    return
end
info("Berhasil ambil (" .. #code .. " karakter)")

-- 4) Compile
local fn, err = loadstring(code)
if not fn then
    info("Script ERROR (compile): " .. tostring(err))
    return
end

-- 5) Jalankan
local runOk, runErr = pcall(fn)
if runOk then
    info("Navigator berhasil dijalankan")
else
    info("ERROR saat jalan: " .. tostring(runErr))
end
]==]

local f, e = loadstring(SRC)
if not f then
    warn("[Navigator] Loader rusak: " .. tostring(e))
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = "Navigator Loader", Text = "Loader rusak: " .. tostring(e), Duration = 8,
        })
    end)
    return
end
f(SRC)
