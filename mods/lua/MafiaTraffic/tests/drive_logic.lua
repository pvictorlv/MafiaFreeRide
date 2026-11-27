-- Testes PUROS do comportamento de direção do MafiaTraffic (sem UObject nenhum).
-- Rodar pela ponte com dofile DEPOIS do main.lua carregado:
--   dofile('.../ue4ss/Mods/MafiaFreeRide/Scripts/traffic.lua')  (ou o main fonte)
--   dofile('E:/MafiaTOC-Modding/mods/lua/MafiaTraffic/tests/drive_logic.lua')
-- Nada aqui toca ator, não cria loop e não depende do mundo. Só _G.MafiaTraffic._test.

local api = rawget(_G, "MafiaTraffic")
if type(api) ~= "table" or type(api._test) ~= "table" then
    print("[MafiaTraffic][test] drive_logic: _G.MafiaTraffic._test ausente; carregue o main.lua primeiro")
    return false
end
local T = api._test
local pass, fail = 0, 0

local function ok(cond, name)
    if cond then
        pass = pass + 1
    else
        fail = fail + 1
        print("[MafiaTraffic][test] FAIL: " .. name)
    end
end

local function eq(got, want, name)
    ok(got == want, name .. " (got " .. tostring(got) .. ", want " .. tostring(want) .. ")")
end

local function lt(got, ref, name)
    ok(type(got) == "number" and type(ref) == "number" and got < ref,
        name .. " (got " .. tostring(got) .. ", ref " .. tostring(ref) .. ")")
end

local function le(got, ref, name)
    ok(type(got) == "number" and type(ref) == "number" and got <= ref,
        name .. " (got " .. tostring(got) .. ", ref " .. tostring(ref) .. ")")
end

---------------------------------------------------------------------------
-- desiredSpeedForGap: car-following (auditoria P0-1)
---------------------------------------------------------------------------
-- Fila a 11 m/s com 10 m entre para-choques: não freia (cruise 1100).
eq(T.desiredSpeedForGap(1100, 1100, 1000, 1100), 1100, "fila a 11 m/s a 10 m nao freia")

-- Líder parado a 10 m: reduz (desired = gap/T e hardCap a 300 cm/s²).
local stopped10 = T.desiredSpeedForGap(1100, 0, 1000, 1100)
lt(stopped10, 1100, "lider parado a 10 m reduz")
ok(stopped10 > 1, "lider parado a 10 m nao para de vez")

-- Gap zero (para-choques encostados): parar de vez.
eq(T.desiredSpeedForGap(500, 0, 0, 1100), 1, "gap zero manda 1")

-- Contramão (vLead negativo) reduz mesmo com folga maior.
lt(T.desiredSpeedForGap(1100, -800, 1500, 1100), 1100, "contramao com vLead negativo reduz")

-- Nunca acima do cruise, mesmo com líder rápido e folga enorme.
le(T.desiredSpeedForGap(600, 3000, 5000, 1100), 1100, "nunca acima do cruise")

-- Variação do caso real medido: líder a 7 m/s a 6 m (gap 600) não deve mandar parar.
local lead7 = T.desiredSpeedForGap(700, 700, 600, 1100)
ok(lead7 > 1, "fila a 7 m/s a 6 m nao para")

---------------------------------------------------------------------------
-- classifyObstacle: mesma direção x contramão x estático (auditoria P0-2)
---------------------------------------------------------------------------
eq(T.classifyObstacle(true, 800, 0.8, 700), "sameDirection", "veiculo mesmo heading = sameDirection")
eq(T.classifyObstacle(true, 800, -0.8, -700), "oncoming", "veiculo heading oposto = oncoming")
eq(T.classifyObstacle(true, 0, 0, 0), "static", "veiculo parado sem heading = static")
-- Parado na contramão continua contramão (não vira "mesma faixa").
eq(T.classifyObstacle(true, 0, -0.9, 0), "oncoming", "veiculo parado na contramao = oncoming")
-- Mesmo heading, mas velocidade relativa de aproximação forte: contramão.
eq(T.classifyObstacle(true, 900, 0.1, -150), "oncoming", "vLead muito negativo = oncoming")
-- Sem heading confiável, vLead decide.
eq(T.classifyObstacle(true, 900, 0, 40), "sameDirection", "vLead positivo = sameDirection")
-- Não-veículo: parado = static, andando = actor.
eq(T.classifyObstacle(false, 0, 0, 0), "static", "pedestre parado = static")
eq(T.classifyObstacle(false, 120, 0, 0), "actor", "pedestre andando = actor")

---------------------------------------------------------------------------
-- reverseTrigger: contato por para-choques, não pelo centro (auditoria P0-4)
---------------------------------------------------------------------------
eq(T.reverseTrigger({ dist = 700, veh = true }, 0, 5), true, "dist 700 (gap 200) dispara a re")
eq(T.reverseTrigger({ dist = 1000, veh = true }, 0, 5), false, "dist 1000 (gap 500) nao dispara")
eq(T.reverseTrigger(nil, 0, 5), true, "sem obstaculo (parede/estatico) dispara")
eq(T.reverseTrigger({ dist = 700, veh = true }, 100, 5), false, "andando nao dispara")
eq(T.reverseTrigger({ dist = 700, veh = true }, 0, 1), false, "parado ha menos de StuckSec nao dispara")
-- Obstáculo a pé: só desconta o para-choque da frente (gap = dist - 250).
-- A 450 o gap é 200 (contato); a 600 o gap é 350 (fila/espera, não batida).
eq(T.reverseTrigger({ dist = 450, kind = "ped" }, 0, 5), true, "pedestre a 450 (gap 200) dispara")
eq(T.reverseTrigger({ dist = 600, kind = "ped" }, 0, 5), false, "pedestre a 600 (gap 350) nao dispara")

-- Regressões legadas (auditoria P0-1/P0-4), explícitas no teste:
-- (a) a fórmula antiga sqrt(2*600*gap) mandava 848 cm/s a 10 m e freava a fila que anda;
--     o car-following novo mantém o cruise nesse caso.
local oldFormula = math.floor(math.sqrt(2 * 600 * 600))
ok(T.desiredSpeedForGap(1100, 1100, 1000, 1100) > oldFormula,
    "regressao: formula antiga frearia a fila em movimento")
-- (b) o critério antigo (centro <= 560 cm) não pegava um carro a 700 cm; o novo gap de
--     para-choques (200 cm) manda dar ré.
ok(700 > 560 and T.reverseTrigger({ dist = 700, veh = true }, 0, 5) == true,
    "regressao: centro a 700 passa do criterio antigo de 560 e ainda dispara")

---------------------------------------------------------------------------
-- routeDirection: mão única por largura desconhecida (auditoria P0-2/P1-7)
---------------------------------------------------------------------------
eq(T.routeDirection(nil, false, true, 700), "oneWay", "largura desconhecida = oneWay")
eq(T.routeDirection(400, true, true, 700), "oneWay", "largura 400 = oneWay")
eq(T.routeDirection(900, true, true, 700), "twoWay", "largura 900 com AllowTwoWay = twoWay")
eq(T.routeDirection(900, true, false, 700), "oneWay", "AllowTwoWay desligado = oneWay")
eq(T.routeDirection(600, true, true, 700), "oneWay", "largura 600 abaixo do minimo = oneWay")

---------------------------------------------------------------------------
-- narrowPick: prioridade determinística por tempo de espera (auditoria P0-3)
---------------------------------------------------------------------------
local picked = T.narrowPick({
    { since = 5, name = "carroB" },
    { since = 2, name = "carroA" },
    { since = 5, name = "carroC" },
})
eq(picked and picked.name, "carroA", "narrowPick escolhe quem espera ha mais tempo")
local tie = T.narrowPick({
    { since = 3, name = "zeta" },
    { since = 3, name = "alfa" },
})
eq(tie and tie.name, "alfa", "narrowPick desempata por nome")
eq(T.narrowPick({}), nil, "narrowPick sem candidatos = nil")

---------------------------------------------------------------------------
-- Faróis: noite, madrugada e mau tempo (pedido 2026-11-27)
---------------------------------------------------------------------------
local savedHeadlights = api.Config.HeadlightsEnabled
api.Config.HeadlightsEnabled = true
eq(T.headlightsWanted(23, "clear"), true, "23h liga farol")
eq(T.headlightsWanted(19, "clear"), true, "19h liga farol")
eq(T.headlightsWanted(5, "clear"), true, "5h liga farol")
eq(T.headlightsWanted(7, "clear"), false, "7h desliga farol")
eq(T.headlightsWanted(12, "clear"), false, "12h desliga farol")
eq(T.headlightsWanted(12, "rain"), true, "chuva liga farol")
eq(T.headlightsWanted(12, "storm"), true, "tempestade liga farol")
eq(T.headlightsWanted(12, "fog"), true, "neblina liga farol")
eq(T.headlightsWanted(nil, "clear"), false, "sem hora desliga farol")
api.Config.HeadlightsEnabled = savedHeadlights

---------------------------------------------------------------------------
print(string.format("[MafiaTraffic][test] drive_logic: %d PASS, %d FAIL", pass, fail))
return fail == 0
