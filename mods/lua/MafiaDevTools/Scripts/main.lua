-- MafiaDevTools: atalhos de investigação para descobrir classes e assets do jogo.
-- Ctrl+F5  info do jogador (pawn, controller, posição, hierarquia de classes)
-- Ctrl+F6  dump das animações carregadas (AnimMontage/AnimSequence) para arquivo
-- Ctrl+F7  dump das classes de atores carregados, com contagem, para arquivo
-- Ctrl+F8  pawns e veículos num raio de 20 m, com hierarquia de classes
-- Ctrl+F9/F10/F11  sonda de interiores (ver interiors_probe.lua)
-- Ctrl+R   recarrega todos os mods (o UE4SS também recarrega sozinho ao salvar)

local UEHelpers = require("UEHelpers")
require("bridge")
pcall(require, "autofreeride") -- inativo sem bridge/autofreeride.on
pcall(require, "keepalive") -- despausa só com bridge/unfocused (scripts/focus_watch.ps1)
pcall(require, "interiors_probe") -- Ctrl+F9/F10/F11: sonda de interiores (Data Layers)

local DUMP_DIR = "E:/MafiaTOC-Modding/dumps/"
local NEARBY_RADIUS_CM = 2000
local ANIM_KEYWORDS = { "car", "vehicle", "veh", "door", "takedown", "jack", "enter", "exit", "drag", "pull", "grab", "driver" }

local function log(msg)
    print("[MafiaDevTools] " .. tostring(msg) .. "\n")
end

local function isValid(obj)
    return obj ~= nil and obj:IsValid()
end

local function classChain(obj)
    local names = {}
    local cls = obj:GetClass()
    while isValid(cls) do
        names[#names + 1] = cls:GetFName():ToString()
        cls = cls:GetSuperStruct()
    end
    return table.concat(names, " > ")
end

local function writeLines(fileName, lines)
    local path = DUMP_DIR .. fileName
    local file, err = io.open(path, "w")
    if not file then
        log("ERRO ao abrir " .. path .. ": " .. tostring(err))
        return
    end
    file:write(table.concat(lines, "\n"), "\n")
    file:close()
    log("Gravado " .. #lines .. " linhas em " .. path)
end

local function timestamp()
    return os.date("%Y%m%d_%H%M%S")
end

local function matchesKeyword(name)
    local lower = name:lower()
    for _, kw in ipairs(ANIM_KEYWORDS) do
        if lower:find(kw, 1, true) then return true end
    end
    return false
end

-- Executa no game thread e registra qualquer erro em vez de derrubar o mod.
local function safeAction(label, fn)
    return function()
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then log("ERRO em " .. label .. ": " .. tostring(err)) end
        end)
    end
end

local function playerInfo()
    local pc = UEHelpers.GetPlayerController()
    if not isValid(pc) then
        log("PlayerController não encontrado (está num menu?)")
        return
    end
    log("Controller: " .. pc:GetFullName())
    log("  hierarquia: " .. classChain(pc))

    local pawn = pc.Pawn
    if not isValid(pawn) then
        log("Pawn não encontrado")
        return
    end
    local loc = pawn:K2_GetActorLocation()
    log("Pawn: " .. pawn:GetFullName())
    log("  hierarquia: " .. classChain(pawn))
    log(string.format("  posição: X=%.0f Y=%.0f Z=%.0f", loc.X, loc.Y, loc.Z))
end

local function dumpAnims()
    local lines, hits = {}, {}
    for _, className in ipairs({ "AnimMontage", "AnimSequence" }) do
        local objs = FindAllOf(className) or {}
        for _, obj in ipairs(objs) do
            if isValid(obj) then
                local name = obj:GetFullName()
                lines[#lines + 1] = name
                if matchesKeyword(name) then hits[#hits + 1] = name end
            end
        end
    end
    table.sort(lines)
    table.sort(hits)
    writeLines("anims_" .. timestamp() .. ".txt", lines)
    log(#hits .. " animações batem com palavras-chave de veículo/takedown:")
    for i = 1, math.min(#hits, 40) do log("  " .. hits[i]) end
end

local function dumpActorClasses()
    local counts = {}
    for _, actor in ipairs(FindAllOf("Actor") or {}) do
        if isValid(actor) then
            local chain = classChain(actor)
            counts[chain] = (counts[chain] or 0) + 1
        end
    end
    local lines = {}
    for chain, n in pairs(counts) do
        lines[#lines + 1] = string.format("%5d  %s", n, chain)
    end
    table.sort(lines, function(a, b) return a > b end)
    writeLines("actors_" .. timestamp() .. ".txt", lines)
end

local function distance(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function nearby()
    local player = UEHelpers.GetPlayer()
    if not isValid(player) then
        log("Jogador não encontrado")
        return
    end
    local origin = player:K2_GetActorLocation()
    local found = {}
    for _, className in ipairs({ "Pawn", "WheeledVehiclePawn" }) do
        for _, actor in ipairs(FindAllOf(className) or {}) do
            if isValid(actor) and actor ~= player then
                local d = distance(origin, actor:K2_GetActorLocation())
                if d <= NEARBY_RADIUS_CM then
                    found[actor:GetFullName()] = { dist = d, chain = classChain(actor) }
                end
            end
        end
    end
    local count = 0
    for name, info in pairs(found) do
        count = count + 1
        log(string.format("%.1f m  %s", info.dist / 100, name))
        log("    " .. info.chain)
    end
    log(count .. " pawns/veículos em " .. NEARBY_RADIUS_CM / 100 .. " m")
end

RegisterKeyBind(Key.F5, { ModifierKey.CONTROL }, safeAction("playerInfo", playerInfo))
RegisterKeyBind(Key.F6, { ModifierKey.CONTROL }, safeAction("dumpAnims", dumpAnims))
RegisterKeyBind(Key.F7, { ModifierKey.CONTROL }, safeAction("dumpActorClasses", dumpActorClasses))
RegisterKeyBind(Key.F8, { ModifierKey.CONTROL }, safeAction("nearby", nearby))

log("carregado. Ctrl+F5 jogador | Ctrl+F6 animações | Ctrl+F7 atores | Ctrl+F8 por perto")
