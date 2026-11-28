--[[
    Navigator Loader (auto jalan lagi setelah rejoin / pindah server)
    Execute script ini SEKALI di executor. Tidak perlu mengubah file di GitHub.
]]

local SRC = [==[
local SRC = ...
local LINK = "https://raw.githubusercontent.com/ajimasaziz-lab/navigator/refs/heads/main/navigator.luau"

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
elseif not queueteleport then
    warn("[Navigator] Executor tidak mendukung queue_on_teleport, auto-rejoin tidak aktif")
end

-- 2) Tunggu game selesai loading
if not game:IsLoaded() then game.Loaded:Wait() end
local Players = game:GetService("Players")
local lp = Players.LocalPlayer
if not lp.Character then lp.CharacterAdded:Wait() end

-- 3) Ambil & jalankan Navigator dari GitHub
local ok, code = pcall(function() return game:HttpGet(LINK) end)
if not ok or type(code) ~= "string" or code == "" then
    warn("[Navigator] Gagal mengambil script dari GitHub: " .. tostring(code))
    return
end

local fn, err = loadstring(code)
if not fn then
    warn("[Navigator] Script error: " .. tostring(err))
    return
end

local runOk, runErr = pcall(fn)
if not runOk then
    warn("[Navigator] Error saat menjalankan: " .. tostring(runErr))
end
]==]

loadstring(SRC)(SRC)
