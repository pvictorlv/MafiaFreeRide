-- Teste de carga do MafiaJobs fora do jogo: roda o main.lua inteiro com stubs mínimos do UE4SS
-- (sem mundo), em TEST_MODE. Prova que o arquivo carrega até o fim, lê [jobs]/[jobs_markers],
-- registra o módulo no F12 sem teclas além do E, e que Tick/Status/Cancel/Cleanup não quebram
-- sem mundo carregado. Rodar com Lua 5.4 na raiz:  lua tests/jobs_load_test.lua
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
_G.FName = function(s) return s end
_G.FText = function(s) return s end
_G.Key = { E = "E", H = "H", J = "J", K = "K", L = "L" }
local binds = {}
_G.RegisterKeyBind = function(k) binds[#binds + 1] = k end
_G.ExecuteInGameThread = function(fn) fn() end
_G.LoopInGameThreadWithDelay = function() return 1 end
_G.CancelDelayedAction = function() end

-- Barramento com config.ini simulado.
local events, registered = {}, nil
local ini = {
    jobs = { pay_mult = "1.5", offer_hold_sec = "90", tier_thresholds = "5,12", variant_fragil_mult = "1.4" },
    jobs_markers = { taxi_stand = "1000, 2000, 300", taxi_stand_yaw = "45" },
}
_G.MFR = {
    text = function(pt) return pt end,
    getSetting = function(sec, key, default)
        local raw = ini[sec] and ini[sec][key]
        if raw == nil then return default end
        if type(default) == "number" then return tonumber(raw) or default end
        if type(default) == "boolean" then return raw == "true" end
        return raw
    end,
    registerModule = function(def) registered = def; return true end,
    on = function() end,
    emit = function(ev, data) events[#events + 1] = { ev = ev, data = data } end,
}
_G.MAFIAJOBS_TEST_MODE = true

local ok, err = pcall(dofile, ROOT .. "/mods/lua/MafiaJobs/Scripts/main.lua")
check("main.lua carrega com stubs", ok, err)
local J = rawget(_G, "MafiaJobs")
check("API _G.MafiaJobs exposta", type(J) == "table" and type(J.Tick) == "function")
if type(J) ~= "table" then error("sem API") end

local C = J.Config
check("pay_mult lido do ini", C.PayMult == 1.5, C.PayMult)
check("offer_hold_sec lido do ini", C.OfferHoldSec == 90, C.OfferHoldSec)
check("tier_thresholds lido do ini", C.TierThresholds[1] == 5 and C.TierThresholds[2] == 12)
check("variant_fragil_mult lido do ini", C.DeliveryVariants.fragil.mult == 1.4)
check("taxi_stand lido de [jobs_markers]", C.TaxiStand and C.TaxiStand.X == 1000 and C.TaxiStand.Z == 300)
check("taxi_stand_yaw lido", C.TaxiStandYaw == 45)
check("contato padrão = Pasquale no fence_pasquali", C.ContactDeliveries.X == -102131)

check("módulo registrado no F12", registered ~= nil and registered.id == "jobs")
local ids, labelsOk = {}, false
for _, o in ipairs(registered and registered.options or {}) do
    ids[o.id] = o
    if o.id == "pay_mult" then
        labelsOk = type(o.labels) == "table" and o.labels[0.5] == "x0.5" and o.labels[1] == "x1" and o.labels[1.25] == "x1.25"
    end
end
check("opções missions/pay_mult/stand_enabled/cancel_job", ids.missions and ids.pay_mult and ids.stand_enabled and ids.cancel_job)
check("pay_mult com rótulos (sem 0.25 cru)", labelsOk)
check("cancel_job sempre lê falso", ids.cancel_job and ids.cancel_job.get() == false)

check("nenhuma tecla registrada em TEST_MODE", #binds == 0)

local okT, errT = pcall(J.Tick)
check("Tick sem mundo não quebra", okT, errT)
local okS, st = pcall(J.Status)
check("Status sem mundo", okS and st.delivery == "idle" and st.taxi == "off", tostring(st))
check("ClaimsInteract falso sem prompt", J.ClaimsInteract() == false)
local okC, errC = pcall(J.Cancel)
check("Cancel sem trabalho não quebra", okC, errC)
local okX, errX = pcall(J.Cleanup, "teste")
check("Cleanup sem mundo não quebra", okX, errX)

check("TEST_MODE não pré-carrega classes (sem LoadAsset fora do jogo)", J.State.assets.done == false)
check("contraband_tip configurável, padrão 0.35", C.ContrabandTipChance == 0.35)

-- Recarga: segunda carga chama o Cleanup da primeira e continua sem teclas.
local ok2, err2 = pcall(dofile, ROOT .. "/mods/lua/MafiaJobs/Scripts/main.lua")
check("recarga (dofile de novo) carrega", ok2, err2)
check("recarga troca a API", rawget(_G, "MafiaJobs") ~= J)

print(string.format("%d/%d casos passaram", total - failures, total))
if failures > 0 then error(failures .. " caso(s) falharam") end
