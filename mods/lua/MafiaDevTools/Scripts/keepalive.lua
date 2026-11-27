-- Desenvolvimento: mantém o jogo rodando com a janela fora de foco.
-- O jogo pausa sozinho ao perder o foco; com isso os testes ao vivo pela ponte rodavam num mundo
-- parado. scripts/focus_watch.ps1 cria bridge/unfocused só enquanto o jogo NÃO está em primeiro plano;
-- aqui, com esse arquivo presente e o jogo pausado, despausa. Pausa do jogador com o jogo em foco
-- (arquivo ausente) nunca é desfeita. Verificado ao vivo: SetGamePaused(world, false) despausa e mantém.
--
-- O MafiaMenu (outro estado Lua, sem _G compartilhado) pausa o jogo com o menu aberto e anuncia em
-- bridge/menu_paused; com esse arquivo presente o keepalive nunca despausa, mesmo fora de foco.

local UEHelpers = require("UEHelpers")

local FLAG = "E:/MafiaTOC-Modding/bridge/unfocused"
local MENU_FLAG = "E:/MafiaTOC-Modding/bridge/menu_paused"
local INTERVAL_MS = 1000

local function isValid(o)
    return o ~= nil and type(o) == "userdata" and o.IsValid ~= nil and o:IsValid()
end

-- Mundo sem varredura de objetos (o UEHelpers.GetWorld deste estado usa FindAllOf).
local function getWorld()
    local engine = UEHelpers.GetEngine()
    if not isValid(engine) then return nil end
    local vp = engine.GameViewport
    if not isValid(vp) then return nil end
    local w = vp.World
    return isValid(w) and w or nil
end

local function flagPresent(path)
    local ok, f = pcall(io.open, path, "r")
    if not ok or not f then return false end
    pcall(function() f:close() end)
    return true
end

if _G.KEEPALIVE_LOOP then pcall(CancelDelayedAction, _G.KEEPALIVE_LOOP) end
_G.KEEPALIVE_LOOP = LoopInGameThreadWithDelay(INTERVAL_MS, function()
    if not flagPresent(FLAG) then return end
    -- Menu aberto segurando a pausa: é do menu, não da janela; não mexe.
    if flagPresent(MENU_FLAG) then return end
    local ok, err = pcall(function()
        local world = getWorld()
        if not world then return end
        local gs = UEHelpers.GetGameplayStatics()
        if isValid(gs) and gs:IsGamePaused(world) then
            gs:SetGamePaused(world, false)
            print("[MafiaDevTools] keepalive: jogo despausado (janela fora de foco)\n")
        end
    end)
    if not ok then print("[MafiaDevTools] keepalive ERRO: " .. tostring(err) .. "\n") end
end)

print("[MafiaDevTools] keepalive ativo (despausa com " .. FLAG .. ")\n")
