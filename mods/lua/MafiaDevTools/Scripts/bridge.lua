-- Ponte de comandos: executa Lua enviado por arquivo, no game thread, e devolve a saída.
-- Cliente: scripts/bridge.py. Canais independentes (a..h) para vários agentes ao mesmo tempo.
--   entrada: bridge/in_<canal>.lua   saída: bridge/out_<canal>.txt
-- No código enviado existem: print (vai para a saída), props(obj), funcs(obj), cls(obj),
-- path(obj), UEHelpers e tudo do ambiente global do UE4SS.

local UEHelpers = require("UEHelpers")

local DIR = "E:/MafiaTOC-Modding/bridge/"
-- Cada estado Lua (mod) que carrega a ponte escuta seus próprios canais: o MafiaDevTools usa
-- a..h; o MafiaFreeRide define _G.BRIDGE_CHANNELS = {x,y,z} para testar os mods no estado real.
local CHANNELS = rawget(_G, "BRIDGE_CHANNELS") or { "a", "b", "c", "d", "e", "f", "g", "h" }
local POLL_MS = 200

local function readAll(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

local function writeAtomic(path, text)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return end
    f:write(text)
    f:close()
    os.remove(path)
    os.rename(tmp, path)
end

-- pcall não pega access violation: chamar método em UObject inválido derruba o jogo.
-- Todo helper confere validade antes de tocar no objeto.
local function valid(obj)
    if obj == nil or type(obj) ~= "userdata" or not obj.IsValid then return false end
    local ok, v = pcall(function() return obj:IsValid() end)
    return ok and v == true
end

local function safeName(obj)
    if not valid(obj) then return "<inválido>" end
    local ok, s = pcall(function() return obj:GetFullName() end)
    return ok and s or "<?>"
end

local function classOf(objOrClass)
    if not valid(objOrClass) then return nil end
    local classClass = StaticFindObject("/Script/CoreUObject.Class")
    if valid(classClass) and objOrClass:IsA(classClass) then return objOrClass end
    return objOrClass:GetClass()
end

local function makeEnv(lines)
    local env = {}
    local function out(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
        lines[#lines + 1] = table.concat(parts, "\t")
    end
    env.print = out
    env.UEHelpers = UEHelpers
    env.path = safeName
    env.valid = valid
    env.cls = function(obj)
        if not valid(obj) then return "<inválido>" end
        local names, c = {}, obj:GetClass()
        while c and c:IsValid() do
            names[#names + 1] = c:GetFName():ToString()
            c = c:GetSuperStruct()
        end
        return table.concat(names, " > ")
    end
    -- Lista propriedades da classe (e superclasses) de um objeto ou UClass.
    env.props = function(objOrClass, withValues)
        local c = classOf(objOrClass)
        if not c then out("<inválido>") return end
        while valid(c) do
            c:ForEachProperty(function(p)
                local name = p:GetFName():ToString()
                local line = string.format("  [%s] %s : %s @0x%X", c:GetFName():ToString(), name,
                    p:GetClass():GetFName():ToString(), p:GetOffset_Internal())
                if withValues and c ~= objOrClass then
                    local ok, v = pcall(function() return objOrClass[name] end)
                    if ok then
                        if valid(v) and v.GetFullName then
                            line = line .. " = " .. safeName(v)
                        elseif type(v) ~= "userdata" then
                            line = line .. " = " .. tostring(v)
                        end
                    end
                end
                out(line)
            end)
            c = c:GetSuperStruct()
        end
    end
    -- Lista funções (UFunction) da classe e superclasses.
    env.funcs = function(objOrClass, stopAt)
        local c = classOf(objOrClass)
        if not c then out("<inválido>") return end
        while valid(c) do
            local cname = c:GetFName():ToString()
            if stopAt and cname == stopAt then break end
            c:ForEachFunction(function(f)
                out(string.format("  [%s] %s", cname, f:GetFName():ToString()))
            end)
            c = c:GetSuperStruct()
        end
    end
    return setmetatable(env, { __index = _G })
end

-- Registra o comando antes de executar: se o jogo crashar, a última entrada é a culpada.
local function logExec(channel, code)
    local f = io.open(DIR .. "exec.log", "ab")
    if not f then return end
    f:write(string.format("==== %s canal %s\n%s\n", os.date("%H:%M:%S"), channel, code))
    f:flush()
    f:close()
end

local function playerReady()
    local ok, p = pcall(UEHelpers.GetPlayer)
    return ok and valid(p)
end

local function run(channel, code)
    if not code:find("%-%-menu%-ok") and not playerReady() then
        writeAtomic(DIR .. "out_" .. channel .. ".txt",
            "RECUSADO: jogador inexistente (menu ou carregando). Adicione --menu-ok se o comando não toca no mundo.\n")
        return
    end
    logExec(channel, code)
    local lines = {}
    local env = makeEnv(lines)
    local chunk, err = load(code, "=bridge_" .. channel, "t", env)
    if not chunk then
        lines[#lines + 1] = "ERRO DE SINTAXE: " .. tostring(err)
    else
        local ok, res = xpcall(chunk, debug.traceback)
        if not ok then
            lines[#lines + 1] = "ERRO: " .. tostring(res)
        elseif res ~= nil then
            lines[#lines + 1] = "=> " .. tostring(res)
        end
    end
    writeAtomic(DIR .. "out_" .. channel .. ".txt", table.concat(lines, "\n") .. "\n")
end

LoopInGameThreadWithDelay(POLL_MS, function()
    for _, ch in ipairs(CHANNELS) do
        local inPath = DIR .. "in_" .. ch .. ".lua"
        local code = readAll(inPath)
        if code then
            os.remove(inPath)
            run(ch, code)
        end
    end
end)

print("[MafiaDevTools] bridge ativo em " .. DIR .. "\n")
