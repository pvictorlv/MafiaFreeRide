-- Teste de carga do MafiaEvents fora do jogo: roda o main.lua inteiro com stubs mínimos do UE4SS
-- (sem mundo), em TEST_MODE. Prova que o arquivo carrega até o fim, lê [events], registra o
-- módulo no F12 com as opções de disparo, expõe a API do contrato de integração, e que
-- Tick/Status/Force/End/Cleanup/Shops/OnKey não quebram sem mundo carregado.
-- Rodar com Lua 5.4 na raiz:  lua tests/events_load_test.lua
local ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "."):gsub("\\", "/"))

local failures, total = 0, 0
local function check(name, ok, detail)
    total = total + 1
    if not ok then failures = failures + 1 end
    print(string.format("%s %s%s", ok and "PASS" or "FAIL", name, (not ok and detail) and (" — " .. tostring(detail)) or ""))
end

-- Stubs do UE4SS: nenhum objeto existe (menu/carregando).
package.preload["UEHelpers"] = function()
    return { GetEngine = function() return nil end, GetGameplayStatics = function() return nil end }
end
_G.StaticFindObject = function() return nil end
_G.LoadAsset = function() return nil end
_G.StaticConstructObject = function() return nil end
_G.FName = function(s) return s end
_G.FText = function(s) return s end
_G.Key = { E = "E" }
local binds = {}
_G.RegisterKeyBind = function(k) binds[#binds + 1] = k end
_G.ExecuteInGameThread = function(fn) fn() end
local loops = 0
_G.LoopInGameThreadWithDelay = function() loops = loops + 1; return 1 end
_G.CancelDelayedAction = function() end

local registered, listeners = nil, {}
local ini = { events = { min_gap_sec = "300", max_gap_sec = "500", reward_mult = "1.5", enable_fight = "false", debug = "1" } }
_G.MFR = {
    text = function(pt) return pt end,
    getSetting = function(sec, key, default)
        local raw = ini[sec] and ini[sec][key]
        if raw == nil then return default end
        if type(default) == "number" then return tonumber(raw) or default end
        if type(default) == "boolean" then return raw == "true" end
        return raw
    end,
    setSetting = function() end,
    registerModule = function(def) registered = def; return true end,
    on = function(ev, owner, fn) listeners[ev] = fn end,
    emit = function() end,
}
_G.MAFIAEVENTS_TEST_MODE = true

local ok, err = pcall(dofile, ROOT .. "/mods/lua/MafiaEvents/Scripts/main.lua")
check("main.lua carrega com stubs", ok, err)
local E = rawget(_G, "MafiaEvents")
check("API _G.MafiaEvents exposta", type(E) == "table")
if type(E) ~= "table" then error("sem API") end

for _, fn in ipairs({ "Force", "Status", "End", "Cleanup", "SelfDefenseActive", "IsEventActor", "Shops",
    "ClaimsInteract", "Tick", "OnKey", "SetEnabled", "IsEnabled" }) do
    check("API tem " .. fn, type(E[fn]) == "function")
end
check("API tem Logic e CONFIG", type(E.Logic) == "table" and type(E.CONFIG) == "table")

local C = E.CONFIG
check("min_gap_sec lido do ini", C.MinGapSec == 300, C.MinGapSec)
check("max_gap_sec lido do ini", C.MaxGapSec == 500, C.MaxGapSec)
check("reward_mult lido do ini", C.RewardMult == 1.5, C.RewardMult)
check("enable_fight lido do ini", C.EnableFight == false)
check("debug lido do ini", C.Debug == 1)

check("módulo registrado no F12", registered ~= nil and registered.id == "events")
local ids = {}
for _, o in ipairs(registered and registered.options or {}) do ids[o.id] = o end
local forceAll = true
for _, v in ipairs(E.Variants) do if not (ids["force_" .. v] and ids["force_" .. v].get() == false) then forceAll = false end end
check("8 ações de disparo que sempre leem falso", forceAll and #E.Variants == 8)
check("opções por tipo + vozes + encerrar", ids.enable_ambush and ids.enable_robbery and ids.enable_fight and ids.enable_help and ids.voices and ids.end_event)
check("vozes ligadas por padrão", C.Voices == true)
check("gritos das vítimas: opção no F12 e ligados por padrão", ids.victim_shouts ~= nil and C.VictimShouts == true)
check("gritos só a até 60 m e intervalos válidos", C.ShoutHearDist == 6000
    and C.ShoutVictimSec[1] < C.ShoutVictimSec[2] and C.ShoutPleaSec[1] < C.ShoutPleaSec[2] and C.ShoutPanicSec[1] < C.ShoutPanicSec[2])
check("destino nativo (MafiaUI.SetDestination) ligado por padrão", C.NativeDestination == true)
check("ouvintes do barramento", listeners.shots_fired and listeners.civilian_killed and listeners.civilian_threatened
    and listeners.vehicle_sold and listeners.job_completed)
check("nenhuma tecla nem loop em TEST_MODE", #binds == 0 and loops == 0)

local okT, errT = pcall(E.Tick)
check("Tick sem mundo não quebra", okT, errT)
local okS, st = pcall(E.Status)
check("Status sem mundo", okS and st.active == false and st.threat == 0, tostring(st))
local okF, fr, why = pcall(E.Force, "fight")
check("Force sem jogador recusa sem quebrar", okF and fr == false, tostring(why))
local okF2, fr2 = pcall(E.Force, "nada")
check("Force de variante desconhecida recusa", okF2 and fr2 == false)
check("Shops vazio sem evento", #E.Shops() == 0)
check("ClaimsInteract falso sem prompt", E.ClaimsInteract() == false)
check("SelfDefenseActive falso sem evento", E.SelfDefenseActive() == false)
check("IsEventActor(nil) falso", E.IsEventActor(nil) == false)
check("OnKey sem evento não consome o E", E.OnKey("e") == false)
check("End sem evento devolve falso", E.End("teste") == false)
local okX, errX = pcall(E.Cleanup, "teste")
check("Cleanup sem mundo não quebra", okX, errX)

-- Ouvintes só copiam números: payload sem UObject não quebra.
local okL = pcall(listeners.shots_fired, { location = { X = 1, Y = 2, Z = 3 }, byPlayer = true })
check("shots_fired guardado", okL and #E.State.shots == 1 and E.State.lastCombatAt == E.State.clock)
check("payload inválido ignorado", pcall(listeners.shots_fired, nil) and pcall(listeners.civilian_killed, {}))

-- Recarga: segunda carga chama o Cleanup da primeira.
local ok2, err2 = pcall(dofile, ROOT .. "/mods/lua/MafiaEvents/Scripts/main.lua")
check("recarga (dofile de novo) carrega", ok2, err2)
check("recarga troca a API", rawget(_G, "MafiaEvents") ~= E)

print(string.format("%d/%d casos passaram", total - failures, total))
if failures > 0 then error(failures .. " caso(s) falharam") end
