-- Testes puros do MafiaJobs (máquinas de estado, fórmulas, reputação). Não toca no jogo.
-- Rodar com qualquer Lua 5.4 na raiz do workspace:  lua tests/jobs_logic_test.lua
-- (ou MAFIA_MODDING_ROOT apontando para o workspace). Saída: PASS/FAIL por caso; erro no fim
-- se algum falhar. Os números esperados são os exemplos de notes/jobs.md, "Fórmulas".
local ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "."):gsub("\\", "/"))
_G.MAFIAJOBS_LOGIC_ONLY = true
local mod = dofile(ROOT .. "/mods/lua/MafiaJobs/Scripts/main.lua")
_G.MAFIAJOBS_LOGIC_ONLY = nil
local L, C = mod.Logic, mod.CONFIG

local failures, total = 0, 0
local function check(name, ok, detail)
    total = total + 1
    if not ok then failures = failures + 1 end
    print(string.format("%s %s%s", ok and "PASS" or "FAIL", name, (not ok and detail) and (" — " .. tostring(detail)) or ""))
end
local function eq(name, got, want) check(name, got == want, string.format("got %s, want %s", tostring(got), tostring(want))) end

-- Cópia da configuração para não depender de ordem entre casos.
local function cfg(over)
    local c = {}
    for k, v in pairs(C) do c[k] = v end
    for k, v in pairs(over or {}) do c[k] = v end
    return c
end

-- 1. Tabelas de transição: todo destino é um estado declarado; o inicial existe.
for name, def in pairs(L.MACHINES) do
    local okAll = def.transitions[def.initial] ~= nil
    for from, row in pairs(def.transitions) do
        for ev, to in pairs(row) do
            if def.transitions[to] == nil then okAll = false; print("  destino indefinido: " .. name .. "." .. from .. "." .. ev .. " -> " .. to) end
        end
    end
    check("máquina " .. name .. ": destinos declarados", okAll)
end

-- 2. Entrega: caminho feliz e retorno ao ocioso.
do
    local m = L.newMachine("delivery")
    local path = { "offer", "accept", "loaded", "arrive", "done", "ready" }
    local want = { "offered", "loading", "driving", "success", "cooldown", "idle" }
    local ok = true
    for i, ev in ipairs(path) do
        local fired, _, to = L.fire(m, ev, i)
        if not fired or to ~= want[i] then ok = false end
    end
    check("entrega: idle->offered->loading->driving->success->cooldown->idle", ok and m.state == "idle")
end
do
    local m = L.newMachine("delivery")
    local fired = L.fire(m, "arrive")
    check("entrega: evento inválido não muda o estado", fired == false and m.state == "idle")
    L.fire(m, "offer"); L.fire(m, "decline")
    eq("entrega: recusar volta a idle", m.state, "idle")
    L.fire(m, "offer"); L.fire(m, "accept"); L.fire(m, "abort")
    eq("entrega: abort (mundo/missão) volta a idle sem cooldown", m.state, "idle")
    L.fire(m, "offer"); L.fire(m, "accept"); L.fire(m, "cancel")
    eq("entrega: cancelar vai a cancelled", m.state, "cancelled")
    check("entrega: cancelled só aceita done", L.can(m, "done") and not L.can(m, "accept"))
end

-- 3. Táxi: turno com duas corridas, falha de corrida e fim do turno.
do
    local m = L.newMachine("taxi")
    local seq = { "enter_taxi", "start", "spawned", "near", "seated", "arrive", "next", "spawned", "fare_failed", "next", "end_shift" }
    local want = { "ready", "seeking", "pickup", "boarding", "riding", "interval", "seeking", "pickup", "interval", "seeking", "off" }
    local ok = true
    for i, ev in ipairs(seq) do
        local fired, _, to = L.fire(m, ev)
        if not fired or to ~= want[i] then ok = false; print("  falhou em " .. ev .. " (estado " .. m.state .. ")") break end
    end
    check("táxi: off->ready->...->interval->seeking->off", ok and m.state == "off")
    local m2 = L.newMachine("taxi")
    check("táxi: não começa turno sem estar num táxi", not L.can(m2, "start"))
    L.fire(m2, "enter_taxi"); L.fire(m2, "leave")
    eq("táxi: sair do táxi antes de começar volta a off", m2.state, "off")
end

-- 4. Tiers e reputação.
local th = C.TierThresholds
eq("tier rep 0", L.tierOf(0, th), 1)
eq("tier rep 3", L.tierOf(3, th), 1)
eq("tier rep 4", L.tierOf(4, th), 2)
eq("tier rep 9", L.tierOf(9, th), 2)
eq("tier rep 10", L.tierOf(10, th), 3)
eq("rep sucesso +1", L.applyRep(3, "success", C), 4)
eq("rep perfeito +2", L.applyRep(3, "perfect", C), 5)
eq("rep falha -1", L.applyRep(3, "fail", C), 2)
eq("rep falha não fica negativa", L.applyRep(0, "fail", C), 0)
eq("rep traição zera", L.applyRep(12, "betrayal", C), 0)
eq("rep resultado neutro não muda", L.applyRep(5, "neutral", C), 5)
check("cancelar na carência é grátis", L.cancelIsFree(10, false, C))
check("cancelar fora da carência custa", not L.cancelIsFree(C.CancelGraceSec + 1, false, C))
check("carência só uma vez", not L.cancelIsFree(1, true, C))

-- 5. Fórmulas (exemplos da spec).
local c1 = cfg({ PayMult = 1 })
eq("prazo 600 m = 600*100/800 + 60", L.deliveryLimitSec(600, c1), 135)
do
    local lim = L.deliveryLimitSec(600, c1)
    local P = L.deliveryPay({ distM = 600, tier = 2, variant = "contrabando", timeLeft = lim / 2, timeLimit = lim }, c1)
    eq("entrega T2 contrabando 600 m, metade do prazo = 313 D", P, 313)
    local P0 = L.deliveryPay({ distM = 600, tier = 2, variant = "contrabando", timeLeft = 0, timeLimit = lim }, c1)
    eq("entrega sem tempo sobrando = sem bônus (292 D)", P0, 292)
    local Pf = L.deliveryPay({ distM = 400, tier = 1, variant = "fragil", integrity = 0.5, timeLeft = 0, timeLimit = 1 }, c1)
    eq("frágil com integridade 0,5 paga metade: (60+40)*1,3*0,5 = 65", Pf, 65)
    local P2 = L.deliveryPay({ distM = 400, tier = 1, variant = "comum", timeLeft = 0, timeLimit = 1 }, cfg({ PayMult = 2 }))
    eq("pay_mult 2 dobra: (60+40)*2 = 200", P2, 200)
end
do
    local par = L.taxiParSec(400, c1)
    eq("par 400 m = 400*100/650 + 18 (arredondado)", math.floor(par + 0.5), 80)
    local total, base, parts = L.taxiPay({ distM = 400, tier = 1, variant = "comum", elapsed = par, healthDrop = 0 }, c1)
    eq("táxi T1 400 m no par, carro inteiro = 100 D", total, 100)
    eq("táxi: base sem gorjeta = 77 D", base, 77)
    check("táxi: s = 1 e h = 1 no par", parts.s == 1 and parts.h == 1)
    local late = L.taxiPay({ distM = 400, tier = 1, variant = "comum", elapsed = par * 2, healthDrop = 0.5 }, c1)
    eq("táxi atrasado (2x par) e carro batido = sem gorjeta (77 D)", late, 77)
    local fast = L.taxiPay({ distM = 400, tier = 1, variant = "comum", elapsed = 1, healthDrop = 0 }, c1)
    eq("táxi mais rápido que o par não passa da gorjeta máxima", fast, 100)
    local vip = L.taxiPay({ distM = 400, tier = 2, variant = "notavel", elapsed = par, healthDrop = 0 }, c1)
    eq("táxi notável T2: 77*1,35*1,8*1,3 = 243 D", vip, 243)
end

-- 6. Variantes por tier (sorteio determinístico numa grade).
do
    local leaked, sawFragile = false, false
    for i = 0, 99 do
        local v = L.pickVariant(C.DeliveryVariantOrder, C.DeliveryVariants, 1, i / 100)
        if v == "contrabando" then leaked = true end
        if v == "fragil" then sawFragile = true end
    end
    check("tier 1 nunca sorteia contrabando", not leaked)
    check("tier 1 sorteia frágil", sawFragile)
    local sawSmuggle = false
    for i = 0, 99 do
        if L.pickVariant(C.DeliveryVariantOrder, C.DeliveryVariants, 2, i / 100) == "contrabando" then sawSmuggle = true end
    end
    check("tier 2 libera contrabando", sawSmuggle)
    local onlyCommon = true
    for i = 0, 99 do
        if L.pickVariant(C.TaxiVariantOrder, C.TaxiVariants, 1, i / 100) ~= "comum" then onlyCommon = false end
    end
    check("táxi tier 1: só passageiro comum", onlyCommon)
    check("sem variante liberada devolve nil", L.pickVariant({ "x" }, { x = { minTier = 3, weight = 1 } }, 1, 0.5) == nil)
end

-- 7. Utilitários.
eq("cardinal +X = norte", L.cardinal(1, 0), "N")
eq("cardinal +Y = leste", L.cardinal(0, 1), "E")
eq("cardinal -X = sul", L.cardinal(-1, 0), "S")
eq("cardinal -Y = oeste", L.cardinal(0, -1), "W")
eq("cardinal diagonal = nordeste", L.cardinal(1, 1), "NE")
check("batida por queda de velocidade (25 km/h)", L.isImpact({ speed = 1000, health = 1 }, { speed = 300, health = 1 }, C))
check("frenagem leve não é batida", not L.isImpact({ speed = 1000, health = 1 }, { speed = 800, health = 1 }, C))
check("batida por queda de saúde", L.isImpact({ speed = 500, health = 1 }, { speed = 500, health = 0.9 }, C))
check("sem leitura anterior não é batida", not L.isImpact(nil, { speed = 0, health = 1 }, C))
do
    local v = L.parseVec(" -102131, 81582.5 ,3604 ")
    check("parseVec lê X,Y,Z", v and v.X == -102131 and v.Y == 81582.5 and v.Z == 3604)
    check("parseVec vazio = nil (ponto de táxi desligado)", L.parseVec("") == nil)
    check("parseVec lixo = nil", L.parseVec("1,2") == nil)
    local l = L.parseList("4, 10")
    check("parseList", #l == 2 and l[1] == 4 and l[2] == 10)
end
eq("snake OfferHoldSec", L.snake("OfferHoldSec"), "offer_hold_sec")
eq("snake PayMult", L.snake("PayMult"), "pay_mult")
eq("snake StandEnabled (= id da opção do F12)", L.snake("StandEnabled"), "stand_enabled")
check("classe do táxi", L.isTaxiClass("BP_ShubertSixTaxi_C", C) and not L.isTaxiClass("BP_ShubertSix_C", C))

-- 8. Denúncia de contrabando (sorteio único por carga, entre 25% e 75% do trajeto).
do
    local c = cfg({ ContrabandTipChance = 0.35 })
    check("denúncia não sorteada acima da chance", L.rollContrabandTip(0.35, 0.5, c) == nil)
    eq("denúncia sorteada: r2 = 0 sai a 25% do trajeto", L.rollContrabandTip(0.1, 0, c), 0.25)
    eq("denúncia sorteada: r2 = 1 sai a 75% do trajeto", L.rollContrabandTip(0.1, 1, c), 0.75)
    check("chance 0 desliga a denúncia", L.rollContrabandTip(0, 0.5, cfg({ ContrabandTipChance = 0 })) == nil)
    local hits = 0
    for i = 0, 99 do if L.rollContrabandTip(i / 100, 0.5, c) then hits = hits + 1 end end
    eq("grade de 100 sorteios: 35 denúncias com chance 0,35", hits, 35)
    eq("progresso no início = 0", L.progress(1000, 1000), 0)
    eq("progresso na metade = 0,5", L.progress(1000, 500), 0.5)
    eq("progresso afastando-se do destino não fica negativo", L.progress(1000, 1500), 0)
end

-- 9. Último carro perto do desmanche expira a pé.
check("último carro vale dentro de 10 s", L.lastCarFresh(100, 105, C))
check("último carro expira depois de 10 s", not L.lastCarFresh(100, 111, C))
check("sem registro não vale", not L.lastCarFresh(nil, 5, C))

print(string.format("%d/%d casos passaram", total - failures, total))
if failures > 0 then error(failures .. " caso(s) falharam") end
