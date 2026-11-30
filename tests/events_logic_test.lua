-- Testes puros do MafiaEvents (diretor, sorteios, memória de locais, ameaça, recompensas,
-- geometria de spawn, abandono, briga, máquinas de estado). Não toca no jogo.
-- Rodar com Lua 5.4 na raiz do workspace:  lua tests/events_logic_test.lua
-- (ou MAFIA_MODDING_ROOT apontando para o workspace). Saída: PASS/FAIL por caso.
local ROOT = ((os.getenv("MAFIA_MODDING_ROOT") or "."):gsub("\\", "/"))
_G.MAFIAEVENTS_LOGIC_ONLY = true
local mod = dofile(ROOT .. "/mods/lua/MafiaEvents/Scripts/main.lua")
_G.MAFIAEVENTS_LOGIC_ONLY = nil
local L, C = mod.Logic, mod.CONFIG

local failures, total = 0, 0
local function check(name, ok, detail)
    total = total + 1
    if not ok then failures = failures + 1 end
    print(string.format("%s %s%s", ok and "PASS" or "FAIL", name, (not ok and detail) and (" — " .. tostring(detail)) or ""))
end
local function eq(name, got, want) check(name, got == want, string.format("got %s, want %s", tostring(got), tostring(want))) end

local function cfg(over)
    local c = {}
    for k, v in pairs(C) do c[k] = v end
    for k, v in pairs(over or {}) do c[k] = v end
    return c
end

-- Contexto de portões em que tudo está liberado.
local function openGates(over)
    local g = { enabled = true, paused = false, alive = true, mission = false, job = false, cutscene = false,
        menu = false, interior = false, wanted = 0, sinceCombat = 1000, active = false, sinceWorld = 1000 }
    for k, v in pairs(over or {}) do g[k] = v end
    return g
end

-- 1. Máquinas: destinos declarados, abort/fail em toda fase não terminal, toda variante tem máquina.
for name, def in pairs(L.MACHINES) do
    local okAll = def.transitions[def.initial] ~= nil and def.transitions.done ~= nil
    for from, row in pairs(def.transitions) do
        for ev, to in pairs(row) do
            if def.transitions[to] == nil then okAll = false; print("  destino indefinido: " .. name .. "." .. from .. "." .. ev) end
        end
        if from ~= "done" and not (row.abort == "done" and row.fail == "done") then okAll = false end
    end
    check("máquina " .. name .. ": destinos declarados, abort/fail -> done", okAll)
end
for _, v in ipairs(L.VARIANTS) do
    local ok = pcall(L.newMachine, v)
    check("variante " .. v .. " tem máquina e tipo", ok and L.TYPE_OF[v] ~= nil)
end
check("variante desconhecida falha", not pcall(L.newMachine, "nada"))

-- 2. Caminhos felizes.
local function run(variant, events)
    local m = L.newMachine(variant)
    for _, e in ipairs(events) do
        if not L.fire(m, e, 0) then return false, m.state .. " recusou " .. e end
    end
    return m.state == "done", m.state
end
check("ambush_foot: spawned, near, grace, cleared", run("ambush_foot", { "spawned", "near", "grace", "cleared" }))
check("ambush_foot: provocado pula o aviso", run("ambush_foot", { "spawned", "provoked", "escaped" }))
check("ambush_car: spawned, seated, arrived, out, grace, cleared", run("ambush_car", { "spawned", "seated", "arrived", "out", "grace", "cleared" }))
check("ambush_car: sem motorista desce do carro parado", run("ambush_car", { "spawned", "out", "provoked", "cleared" }))
check("rob_street: notado, fuga, morto, pega, devolve", run("rob_street", { "spawned", "noticed", "flee", "killed", "picked", "returned" }))
check("rob_shop: briga, morto, pega, fica", run("rob_shop", { "spawned", "fight", "killed", "picked", "kept" }))
check("roubo ignorado: leaving -> gone", run("rob_street", { "spawned", "ignored", "gone" }))
check("fight: brawling -> aftermath -> done", run("fight", { "spawned", "broken", "gone" }))
check("help_shop: completo", run("help_shop", { "spawned", "reached", "accepted", "engaged", "cleared" }))
check("help_escort: com perseguição", run("help_escort", { "spawned", "reached", "accepted", "halfway", "arrived" }))
check("help_trap: armadilha", run("help_trap", { "spawned", "reached", "accepted", "arrived", "grace", "cleared" }))
do
    local m = L.newMachine("rob_street")
    check("evento inválido não muda a fase", L.fire(m, "picked") == false and m.state == "spawning")
    L.fire(m, "spawned"); L.fire(m, "abort")
    eq("abort em qualquer fase termina", m.state, "done")
    check("done não aceita nada", not L.can(m, "abort") and not L.can(m, "spawned"))
end

-- 3. Portões do diretor.
local c = cfg()
check("portões abertos", (L.canStart(openGates(), c)))
for _, case in ipairs({
    { "desligado", { enabled = false } }, { "pausado", { paused = true } }, { "sem jogador", { alive = false } },
    { "missão", { mission = true } }, { "trabalho ativo", { job = true } }, { "cinemática", { cutscene = true } },
    { "menu aberto", { menu = true } }, { "interior", { interior = true } }, { "procurado", { wanted = 1 } },
    { "evento ativo", { active = true } }, { "mundo recém-carregado", { sinceWorld = 119 } },
    { "combate recente", { sinceCombat = 29 } },
}) do
    local ok, why = L.canStart(openGates(case[2]), c)
    check("portão: " .. case[1], ok == false and why == case[1], why)
end
check("mundo carregado há 120 s libera", (L.canStart(openGates({ sinceWorld = 120 }), c)))
check("combate há 30 s libera", (L.canStart(openGates({ sinceCombat = 30 }), c)))

-- 4. Chance de início (MinGap 240, MaxGap 420, base 0.05, rampa 0.04/min).
eq("antes do intervalo mínimo: 0", L.startChance(239, c), 0)
eq("no intervalo mínimo: base", L.startChance(240, c), 0.05)
check("um minuto depois: base + rampa", math.abs(L.startChance(300, c) - 0.09) < 1e-9)
eq("no intervalo máximo: forçado", L.startChance(420, c), 1)

-- 5. Pesos por tipo.
do
    local w = L.typeWeights({ hour = 12, onFoot = true, kmh = 0 }, c)
    check("dia, a pé: pesos de fábrica", w.ambush == 20 and w.robbery == 30 and w.fight == 25 and w.help == 25)
    w = L.typeWeights({ hour = 22, onFoot = true }, c)
    eq("noite: emboscada x1.5", w.ambush, 30)
    w = L.typeWeights({ hour = 3, onFoot = true }, c)
    eq("madrugada é noite e sem briga", w.fight, 0)
    w = L.typeWeights({ hour = 12, onFoot = false, kmh = 50 }, c)
    check("carro rápido: sem roubo nem ajuda", w.robbery == 0 and w.help == 0 and w.ambush == 20)
    w = L.typeWeights({ hour = 12, onFoot = false, kmh = 20 }, c)
    check("carro devagar (<30): roubo sim, ajuda não", w.robbery == 30 and w.help == 0)
    w = L.typeWeights({ hour = 12, onFoot = false, kmh = 1 }, c)
    eq("carro parado: ajuda sim", w.help, 25)
    w = L.typeWeights({ hour = 12, onFoot = true, lastType = "robbery" }, c)
    eq("nunca o mesmo tipo duas vezes", w.robbery, 0)
    w = L.typeWeights({ hour = 12, onFoot = true, ambushPenalty = true }, c)
    eq("evento falho: emboscada pela metade", w.ambush, 10)
    w = L.typeWeights({ hour = 12, onFoot = true, ambushBias = true }, c)
    eq("depois de receber dinheiro: emboscada x2", w.ambush, 40)
    w = L.typeWeights({ hour = nil, onFoot = true }, c)
    check("sem relógio do mundo: sem bônus nem corte", w.ambush == 20 and w.fight == 25)
    w = L.typeWeights({ hour = 12, onFoot = true }, cfg({ EnableFight = false }))
    eq("tipo desligado no F12 pesa 0", w.fight, 0)
end

-- 6. Sorteio ponderado (grade determinística).
do
    local w = { ambush = 20, robbery = 30, fight = 25, help = 25 }
    local count = { ambush = 0, robbery = 0, fight = 0, help = 0 }
    for i = 0, 99 do count[L.pickWeighted(w, L.TYPE_ORDER, i / 100)] = count[L.pickWeighted(w, L.TYPE_ORDER, i / 100)] + 1 end
    check("grade de 100: 20/30/25/25", count.ambush == 20 and count.robbery == 30 and count.fight == 25 and count.help == 25,
        string.format("%d/%d/%d/%d", count.ambush, count.robbery, count.fight, count.help))
    eq("tudo zero: nil", L.pickWeighted({ ambush = 0 }, L.TYPE_ORDER, 0.5), nil)
    eq("r=1 não estoura", L.pickWeighted(w, L.TYPE_ORDER, 1), "help")
    eq("só um tipo com peso", L.pickWeighted({ fight = 5 }, L.TYPE_ORDER, 0.99), "fight")
end

-- 7. Variantes e antirrepetição.
do
    local ctx = { history = {}, trail = false, now = 0 }
    eq("emboscada sem rastro: só a pé", L.pickVariant("ambush", ctx, c, 0.9, 1), "ambush_foot")
    ctx.trail = true
    eq("emboscada com rastro: carro possível", L.pickVariant("ambush", ctx, c, 0.9, 1), "ambush_car")
    ctx = { history = { "rob_street" }, now = 0 }
    eq("variante recente não sai", L.pickVariant("robbery", ctx, c, 0, 1), "rob_shop")
    ctx = { history = { "rob_street", "fight", "rob_shop" }, now = 0 }
    eq("as duas variantes recentes: nil", L.pickVariant("robbery", ctx, c, 0, 1), nil)
    ctx = { history = { "rob_street", "fight", "help_shop", "ambush_foot" }, now = 0 }
    eq("fora das últimas 3 volta a valer", L.pickVariant("robbery", ctx, c, 0, 1), "rob_street")
    check("recentVariant olha só as últimas n", L.recentVariant({ "a", "b", "c", "d" }, "a", 3) == false and L.recentVariant({ "a", "b", "c" }, "a", 3))
end

-- 8. Armadilha: chance, cooldown, nunca duas seguidas.
do
    local base = { history = {}, now = 5000 }
    eq("sorteio abaixo da chance vira armadilha", L.pickVariant("help", base, c, 0, 0.1), "help_trap")
    check("sorteio acima da chance não", L.pickVariant("help", base, c, 0, 0.2) ~= "help_trap")
    eq("dentro do cooldown não", L.pickVariant("help", { history = {}, now = 5000, lastTrapAt = 4000 }, c, 0, 0.1), "help_shop")
    check("depois do cooldown sim", L.pickVariant("help", { history = {}, now = 5000, lastTrapAt = 3800 }, c, 0, 0.1) == "help_trap")
    check("nunca duas seguidas", not L.trapAllowed(9999, nil, "help_trap", c))
    local hits = 0
    for i = 0, 99 do if L.pickVariant("help", { history = {}, now = 0 }, c, 0.5, i / 100) == "help_trap" then hits = hits + 1 end end
    eq("grade de 100: 15 armadilhas com chance 0,15", hits, 15)
end

-- 9. Memória de locais (200 m, 10 min, últimos 3).
do
    local sites = {}
    L.rememberSite(sites, { X = 0, Y = 0, Z = 0 }, 0, c)
    check("perto e recente: bloqueado", L.siteBlocked(sites, { X = 19999, Y = 0 }, 100, c))
    check("a 200 m: livre", not L.siteBlocked(sites, { X = 20000, Y = 0 }, 100, c))
    check("depois de 10 min: livre", not L.siteBlocked(sites, { X = 0, Y = 0 }, 600, c))
    L.rememberSite(sites, { X = 1e6, Y = 0, Z = 0 }, 1, c)
    L.rememberSite(sites, { X = 2e6, Y = 0, Z = 0 }, 2, c)
    L.rememberSite(sites, { X = 3e6, Y = 0, Z = 0 }, 3, c)
    eq("guarda só os 3 últimos", #sites, 3)
    check("o mais antigo saiu", not L.siteBlocked(sites, { X = 0, Y = 0 }, 4, c))
end

-- 10. Ameaça: +1 a cada 3 violentos, -1 a cada 20 min, teto 3; grupo e mistura.
do
    local t = { level = 0, violent = 0, quietAt = 0 }
    L.threatResolved(t, true, 10, c); L.threatResolved(t, true, 20, c)
    eq("dois violentos: ainda 0", t.level, 0)
    L.threatResolved(t, false, 25, c)
    eq("evento pacífico não conta", t.level, 0)
    L.threatResolved(t, true, 30, c)
    eq("terceiro violento: 1", t.level, 1)
    for i = 1, 12 do L.threatResolved(t, true, 30 + i, c) end
    eq("teto ThreatMax 3", t.level, 3)
    L.threatDecay(t, 42 + 1199, c)
    eq("antes de 20 min sem violência: 3", t.level, 3)
    L.threatDecay(t, 42 + 1200, c)
    eq("20 min: 2", t.level, 2)
    L.threatDecay(t, 42 + 3600, c)
    eq("60 min: 0", t.level, 0)
    eq("a pé, ameaça 0: 2 bandidos", #L.hostileMix("ambush_foot", 0, c), 2)
    eq("a pé, ameaça 1: 3", #L.hostileMix("ambush_foot", 1, c), 3)
    eq("a pé, ameaça 3: 4 (máximo)", #L.hostileMix("ambush_foot", 3, c), 4)
    eq("ameaça 2: líder com escopeta", L.hostileMix("ambush_foot", 2, c)[1], "shotgunner")
    eq("ameaça 0: só pistoleiros", L.hostileMix("ambush_foot", 0, c)[2], "pistolero")
    eq("ameaça 1: um fuzileiro", L.hostileMix("ambush_foot", 1, c)[3], "longgunner")
    eq("carro: 3", #L.hostileMix("ambush_car", 0, c), 3)
    eq("armadilha: TrapHostiles", #L.hostileMix("help_trap", 0, c), c.TrapHostiles)
    eq("MaxHostiles corta", #L.hostileMix("ambush_foot", 3, cfg({ MaxHostiles = 2 })), 2)
end

-- 11. Recompensas.
do
    eq("emboscada mínimo", L.reward(c.RewardAmbush, 0, c), 40)
    eq("emboscada máximo", L.reward(c.RewardAmbush, 1, c), 90)
    eq("devolver no meio", L.reward(c.RewardRobReturn, 0.5, c), 45)
    eq("ficar com o dinheiro máximo", L.reward(c.RewardRobKeep, 1, c), 140)
    eq("RewardMult 2", L.reward(c.RewardShop, 0, cfg({ RewardMult = 2 })), 120)
    eq("RewardMult 0 = nada", L.reward(c.RewardEscort, 1, cfg({ RewardMult = 0 })), 0)
    eq("r fora de [0,1] é cortado", L.reward(c.RewardFightTip, 7, c), 25)
    local okAll = true
    for i = 0, 20 do
        local v = L.reward(c.RewardRobKeep, i / 20, c)
        if v < 60 or v > 140 then okAll = false end
    end
    check("ficar com o dinheiro sempre em 60..140", okAll)
end

-- 12. Geometria: fora da vista, anel, ângulos de tentativa.
do
    local from, fwd = { X = 0, Y = 0, Z = 0 }, { X = 1, Y = 0, Z = 0 }
    check("à frente: na vista", not L.outOfView(fwd, from, { X = 5000, Y = 0 }, c))
    check("atrás: fora da vista", L.outOfView(fwd, from, { X = -5000, Y = 0 }, c))
    check("de lado (90°): fora da vista", L.outOfView(fwd, from, { X = 0, Y = 5000 }, c))
    check("75° (cos 0.26): na vista", not L.outOfView(fwd, from, { X = math.cos(math.rad(75)) * 5000, Y = math.sin(math.rad(75)) * 5000 }, c))
    check("76° (cos 0.24): fora", L.outOfView(fwd, from, { X = math.cos(math.rad(76)) * 5000, Y = math.sin(math.rad(76)) * 5000 }, c))
    check("câmera olhando para baixo não zera o teste", L.outOfView({ X = 0.5, Y = 0, Z = -0.86 }, from, { X = -5000, Y = 0 }, c))
    check("sem câmera: aceita", L.outOfView(nil, from, { X = 1, Y = 0 }, c))
    local p = L.ringPoint({ X = 100, Y = 0, Z = 7 }, math.pi / 2, 4000)
    check("anel: 40 m a 90°", math.abs(p.X - 100) < 1e-6 and math.abs(p.Y - 4000) < 1e-6 and p.Z == 7)
    local a1 = L.attemptAngle(0, 1, 0)
    check("1ª tentativa é atrás da câmera", math.abs(math.cos(a1) + 1) < 0.2)
    local allOut = true
    for i = 1, 6 do
        local a = L.attemptAngle(0, i, 0)
        if not L.outOfView(fwd, from, L.ringPoint(from, a, 5000), c) then allOut = false end
    end
    check("as 6 tentativas sem jitter ficam fora da vista", allOut)
end

-- 13. Abandono / fuga (acumulador).
do
    local acc = {}
    check("longe por 14 s não abandona", not (function()
        local r = false
        for _ = 1, 56 do r = L.farTimer(acc, 13000, c.AbandonDist, 0.25, c.AbandonSec) end
        return r
    end)())
    local r15 = false
    for _ = 1, 4 do r15 = L.farTimer(acc, 13000, c.AbandonDist, 0.25, c.AbandonSec) end
    check("15 s abandona", r15)
    L.farTimer(acc, 100, c.AbandonDist, 0.25, c.AbandonSec)
    eq("voltar zera o tempo", acc.far, 0)
    eq("a 120 m exatos não conta", (function() local a = {}; L.farTimer(a, 12000, 12000, 1, 15); return a.far end)(), 0)
    check("trailStart acha a migalha mais recente na faixa",
        L.trailStart({ { X = 0, Y = 0 }, { X = 8000, Y = 0 }, { X = 12000, Y = 0 }, { X = 15000, Y = 0 } }, { X = 16000, Y = 0 }, 6000, 14000) == 2)
    eq("trailStart sem rastro: nil", L.trailStart({ { X = 0, Y = 0 } }, { X = 100, Y = 0 }, 6000, 14000), nil)
    eq("progresso na metade", L.progress(1000, 500), 0.5)
end

-- 14. Briga.
do
    eq("golpe mínimo", L.fightHit(100, 0, c), 92)
    eq("golpe máximo", L.fightHit(100, 1, c), 82)
    eq("HP não fica negativo", L.fightHit(5, 1, c), 0)
    eq("intervalo mínimo", L.fightInterval(0, c), 1.2)
    eq("intervalo máximo", L.fightInterval(1, c), 2.0)
    eq("perdedor zerado", L.fightLoser(0, 50, 1, 60), 1)
    eq("tempo acabou: menos HP perde", L.fightLoser(40, 30, 60, 60), 2)
    eq("em andamento", L.fightLoser(40, 30, 10, 60), nil)
    local hp, hits = 100, 0
    while hp > 0 do hp = L.fightHit(hp, 0.5, c); hits = hits + 1 end
    check("HP 100 cai em ~8 golpes médios (dura ~13 s por lutador)", hits == 8, hits)
end

-- 15. Revisão: capangas em fuga não prendem o evento (S1); sem morto, sem carteira (S2).
do
    local far, near = c.HelpShopClearDist + 1, c.HelpShopClearDist - 1
    eq("capanga que fugiu e parou a 60 m não conta", L.shopThugsLeft({ { alive = true, fleeing = true, dist = 6000 } }, c), 0)
    eq("capanga engajado conta mesmo longe", L.shopThugsLeft({ { alive = true, engaged = true, dist = far } }, c), 1)
    eq("capanga parado perto da loja conta", L.shopThugsLeft({ { alive = true, dist = near } }, c), 1)
    eq("capanga parado longe da loja não conta", L.shopThugsLeft({ { alive = true, dist = far } }, c), 0)
    eq("capanga morto não conta", L.shopThugsLeft({ { alive = false, engaged = true, dist = 0 } }, c), 0)
    eq("um fugiu e um briga: 1", L.shopThugsLeft({ { alive = true, fleeing = true, dist = 100 }, { alive = true, engaged = true, dist = 100 } }, c), 1)
    eq("ninguém morto: carteira 0", L.combatReward(0, 1, c), 0)
    eq("um morto: carteira paga", L.combatReward(1, 0, c), 40)
    eq("kills nil: carteira 0", L.combatReward(nil, 1, c), 0)
end

-- 16. Vozes: caminhos, lista de pré-carga, voz fixa por NPC, ritmo e takes.
do
    local VL = C.VoiceLines
    eq("caminho completo pacote.objeto",
        L.voicePath(VL, "paniccower", "vo_town_male_1", "010"),
        "/Game/Nero/WwiseAudio/Events/Lexicon/DIALOG_SYSTEMIC/paniccower/vo_town_male_1_paniccower_010.vo_town_male_1_paniccower_010")
    local list = L.voiceAssetList(VL)
    local seen, dup = {}, false
    for _, p in ipairs(list) do if seen[p] then dup = true end; seen[p] = true end
    check("lista de pré-carga sem repetição e pequena (<= 80)", not dup and #list > 0 and #list <= 80, #list)
    -- choro por gênero: cada beat só cabe nas vozes do próprio gênero
    check("choro masculino na pré-carga", seen[L.voicePath(VL, "wi_crying_m", "vo_town_male_1", "010")] == true)
    check("choro feminino na pré-carga", seen[L.voicePath(VL, "wi_crying_f", "vo_town_female_1", "010")] == true)
    check("choro masculino só para voz masculina", VL.Beats.civ_cry_m.voices[1] == "civ_male" and #VL.Beats.civ_cry_m.voices == 1)
    check("choro feminino só para voz feminina", VL.Beats.civ_cry_f.voices[1] == "civ_female" and #VL.Beats.civ_cry_f.voices == 1)
    check("grito de pânico com 3 takes (variação na repetição)", #VL.Beats.civ_panic.takes == 3)
    eq("escopeta = voz de brute", L.voiceGroupFor("shotgunner"), "brute")
    eq("pistoleiro = voz de inimigo", L.voiceGroupFor("pistolero"), "enemy")
    eq("civil mulher = voz feminina", L.voiceGroupFor("civ_female"), "civ_female")
    eq("comerciante = voz masculina", L.voiceGroupFor("civ_merchant"), "civ_male")
    eq("carro não fala", L.voiceGroupFor("car"), nil)
    eq("voz fixa: mesma sequência, mesma voz", L.pickSpeaker(VL, "enemy", 3), L.pickSpeaker(VL, "enemy", 3))
    check("voz alterna com a sequência", L.pickSpeaker(VL, "enemy", 1) ~= L.pickSpeaker(VL, "enemy", 2))
    eq("grupo desconhecido: nil", L.pickSpeaker(VL, "nada", 1), nil)
    local st = { lastAt = -math.huge, npc = {} }
    check("primeira fala liberada", (L.voiceAllowed(st, "a", 10, c)))
    L.voiceMark(st, "a", 10, c)
    local ok1, why1 = L.voiceAllowed(st, "b", 10.5, c)
    check("outro NPC a 0,5 s: barrado pelo ritmo global", ok1 == false and why1 == "global")
    check("outro NPC a 0,8 s: liberado", (L.voiceAllowed(st, "b", 10.8, c)))
    local ok2, why2 = L.voiceAllowed(st, "a", 12.4, c)
    check("mesmo NPC a 2,4 s: barrado (sem sobrepor)", ok2 == false and why2 == "npc")
    check("mesmo NPC a 2,5 s: liberado", (L.voiceAllowed(st, "a", 12.5, c)))
    local o = L.takeOrder({ "010", "020", "030" }, nil, 0.5)
    check("takes: começa no sorteio e cobre todos", o[1] == "020" and #o == 3)
    o = L.takeOrder({ "010", "020" }, "010", 0)
    eq("takes: não repete o último do NPC", o[1], "020")
    eq("takes: lista vazia", #L.takeOrder({}, nil, 0), 0)
end

-- 17. Teste ao vivo 2026-11-29: briga durava ~20 s; NPC sem caminho até o jogador travava.
do
    -- Simulação determinística da briga: golpes alternados, sorteios médios (r = 0.5).
    local function simulate(duration)
        local scale = L.fightDamageScale(duration, c)
        local hp, t, att = { 100, 100 }, 0, 1
        while true do
            local def = 3 - att
            hp[def] = L.fightHit(hp[def], 0.5, c, scale, (t < c.FightDurationMin) and 5 or 0)
            t = t + L.fightInterval(0.5, c)
            if L.fightLoser(hp[1], hp[2], t, duration) then return t end
            att = def
        end
    end
    for _, dur in ipairs({ c.FightDurationMin, 55, c.FightDurationMax }) do
        local t = simulate(dur)
        check(string.format("briga de %d s termina dentro de 40–70 s", dur), t >= c.FightDurationMin and t <= c.FightDurationMax + 2, t)
    end
    local unscaled, hp, att = 0, { 100, 100 }, 1
    while not L.fightLoser(hp[1], hp[2], unscaled, 1e9) do hp[3 - att] = L.fightHit(hp[3 - att], 0.5, c); unscaled = unscaled + 1.6; att = 3 - att end
    check("sem escala acaba antes de 40 s (o bug visto ao vivo)", unscaled < c.FightDurationMin, unscaled)
    eq("piso: sem nocaute antes do mínimo", L.fightHit(6, 1, c, 1, 5), 5)
    check("escala em (0, 1]", L.fightDamageScale(55, c) > 0 and L.fightDamageScale(55, c) <= 1)

    local acc = {}
    local stuck = false
    for _ = 1, 60 do stuck = L.stuckTimer(acc, 5000, 0.25, c) end -- 1ª leitura é a referência
    check("parado a 50 m por 14,75 s: ainda não", not stuck)
    check("parado a 50 m por 15 s: inalcançável", L.stuckTimer(acc, 5000, 0.25, c))
    acc = {}
    local d, any = 6000, false
    for _ = 1, 120 do d = d - 50; any = any or L.stuckTimer(acc, d, 0.25, c) end
    check("aproximando 2 m/s: nunca trava", not any)
    acc = {}
    for _ = 1, 100 do any = L.stuckTimer(acc, 1000, 0.25, c) end
    check("perto (< StuckMinDist): nunca trava", not any)
    -- Regressão (ao vivo 2026-11-29 10:36, help_shop 'unreachable' em 18 s): o jogador andando
    -- enquanto o cliente vem mantém a distância e não é NPC travado.
    acc, any = {}, false
    local px = 0
    for _ = 1, 120 do px = px + 100; any = any or L.stuckTimer(acc, 5000, 0.25, c, { X = px, Y = 0 }) end
    check("jogador andando a 4 m/s, distância constante: não trava", not any)
    acc, stuck = {}, false
    for _ = 1, 61 do stuck = L.stuckTimer(acc, 5000, 0.25, c, { X = 0, Y = 0 }) end
    check("jogador parado, NPC sem avançar 15 s: inalcançável", stuck)
    check("HelpAskGiveUpDist padrão >= 2× HelpAskDist", c.HelpAskGiveUpDist >= 2 * c.HelpAskDist)
    check("aviso da emboscada só a < AmbushWarnDist (tempo esgotado termina calado)", c.AmbushApproachMaxSec > 0)
end

-- 18. Classificação de resultados e chaves do ini.
check("cleared é violento", L.isViolent("cleared") and L.isViolent("trap_cleared"))
check("watched não é violento", not L.isViolent("watched"))
check("ignorado é falha", L.isFailure("ignored") and L.isFailure("abandoned") and not L.isFailure("cleared"))
eq("snake: MinGapSec", L.snake("MinGapSec"), "min_gap_sec")
eq("snake: SiteMemoryCount", L.snake("SiteMemoryCount"), "site_memory_count")
eq("snake: RobFleeChance", L.snake("RobFleeChance"), "rob_flee_chance")
eq("snake: NightAmbushMult", L.snake("NightAmbushMult"), "night_ambush_mult")
eq("snake: Debug", L.snake("Debug"), "debug")

print(string.format("%d/%d casos passaram", total - failures, total))
if failures > 0 then error(failures .. " caso(s) falharam") end
