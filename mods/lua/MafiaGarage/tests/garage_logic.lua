-- Testes PUROS da lógica da MafiaGarage (sem UObject nenhum).
-- Rodar DEPOIS do main.lua carregado (no jogo pela ponte, ou fora dele com stubs):
--   dofile('E:/MafiaTOC-Modding/mods/lua/MafiaGarage/tests/garage_logic.lua')
-- Cobre: normalização de registro, importação dos registros do bodyshop (uma vez só), garagem
-- mais perto, carro "na garagem", regras de guardar, pontos de saída e ida e volta em JSON.
-- Usa os valores do próprio CONFIG (data-driven) e fixtures construídas por funções.

local api = rawget(_G, "MafiaGarage")
if type(api) ~= "table" or type(api._test) ~= "table" then
    print("[MafiaGarage][test] garage_logic: _G.MafiaGarage._test ausente; carregue o main.lua primeiro")
    return false
end
local X, C, JSON = api._test, api.Config, api.JSON
local pass, fail = 0, 0

local function ok(cond, name)
    if cond then pass = pass + 1 else fail = fail + 1; print("[MafiaGarage][test] FAIL: " .. name) end
end
local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6 end

-- Fixtures
local CLASS = "/Game/Nero/Vehicles/Dufort30/BP_Dufort30.BP_Dufort30_C"
local function bodyshopRecord(id, extra)
    local r = {
        id = id, name = "Dufort30 #" .. id, model = "Dufort30", modelClass = CLASS,
        exterior = "DarkRed", interior = "Beige", livery = "Livery_B",
        plate = { l1 = 1, l2 = 2, l3 = 3, l4 = 4, color = { R = 1, G = 0.5, B = 0, A = 1 } },
        engineStage = 2, roof = true, dirt = 0.4, mud = 0.1, rust = 0.2, burn = 0, wetness = 0,
        spawner = "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C",
        savedAt = "2026-11-28 10:00:00",
        rim = "rim_sport", tire = "tire_white", kit = "stock",
        hiddenParts = { "Bumper_F", "Bumper_F", "Spare" }, accessories = { "roof_rack" },
        perf = { brakes = 1, grip = 3, junk = 0 },
    }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
end
local function emptyDb() return { schema = C.SCHEMA, nextId = 1, cars = {}, spots = {}, migrated = {} } end
local function idGen(d) return function() local id = "g" .. d.nextId; d.nextId = d.nextId + 1; return id end end
local function garages()
    return {
        { id = "a", enabled = true, pos = { X = 0, Y = 0, Z = 0 }, storeRadius = 2500,
          spawn = { X = 6000, Y = 0, Z = 0, Yaw = 90 } },
        { id = "b", enabled = true, pos = { X = 100000, Y = 0, Z = 0 }, storeRadius = 2500 },
        { id = "off", enabled = false, pos = { X = 10, Y = 0, Z = 0 } },
        { id = "nopos", enabled = true, pos = nil },
    }
end
local function storeInfo(extra)
    local i = { enabled = true, atGarage = true, wreck = false, missionTag = nil, speed = 0,
                maxSpeed = C.STORE_MAX_SPEED_CMS, existing = false, count = 0, capacity = C.CAPACITY,
                final = false, playerInside = false, occupants = 0 }
    for k, v in pairs(extra or {}) do i[k] = v end
    return i
end

---------------------------------------------------------------------------
-- normalizeRecord
---------------------------------------------------------------------------
ok(X.normalizeRecord(nil) == nil, "nil não vira registro")
ok(X.normalizeRecord({ model = "Dufort30" }) == nil, "sem id não vira registro")
ok(X.normalizeRecord({ id = "g1" }) == nil, "sem modelo não vira registro")
local r1 = X.normalizeRecord({ id = "g1", modelClass = CLASS })
ok(r1 ~= nil and r1.model == "Dufort30", "modelo deduzido da classe")
ok(r1 and r1.status == "stored", "status padrão = stored")
ok(r1 and r1.spawner:find("BP_Spawner_Vehicle_Dufort30", 1, true) ~= nil, "spawner da lista conferida")
ok(r1 and type(r1.look) == "table" and next(r1.look) == nil, "visual ausente = vazio (não toca)")
ok(r1 and r1.condition == nil, "estado ausente = nil (cheio)")
local taxi = X.normalizeRecord({ id = "g2", modelClass = "/Game/Nero/Vehicles/ShubertSixTaxi/BP_ShubertSixTaxi.BP_ShubertSixTaxi_C" })
ok(taxi and taxi.spawner == "", "modelo sem spawner conferido: spawner vazio (SpawnActor direto)")
local out = X.normalizeRecord({ id = "g3", model = "Dufort30", status = "out",
    condition = { engine = 1.7, body = -1, fuel = "x" } })
ok(out and out.status == "out", "status out preservado")
ok(out and near(out.condition.engine, 1) and near(out.condition.body, 0) and out.condition.fuel == nil,
    "estado limitado a 0..1 e lixo descartado")
local lk = X.normalizeLook({ dirt = 2, rust = -0.5, engineStage = 2.7, roof = "sim", hiddenParts = { "b", "a", "a", 3 },
    perf = { brakes = 2, grip = 0, [1] = 3 } })
ok(near(lk.dirt, 1) and near(lk.rust, 0), "sujeira/ferrugem limitadas a 0..1")
ok(lk.engineStage == 2, "estágio inteiro")
ok(lk.roof == nil, "capota não booleana descartada")
ok(#lk.hiddenParts == 2 and lk.hiddenParts[1] == "a", "lista de peças sem repetição, ordenada")
ok(lk.perf.brakes == 2 and lk.perf.grip == nil and lk.perf[1] == nil, "desempenho: só categoria>=1 com nome")
local pl = X.normalizePlate({ LetterId1 = 5, LetterId2 = 6, LetterId3 = 7, LetterId4 = 8, LettersColor = { R = 0.2, G = 0.3, B = 0.4, A = 1 } })
ok(pl and pl.l1 == 5 and pl.l4 == 8 and near(pl.color.G, 0.3), "placa no formato do jogo")

---------------------------------------------------------------------------
-- Importação do bodyshop
---------------------------------------------------------------------------
local b = X.fromBodyshopRecord(bodyshopRecord(7), "g9")
ok(b and b.id == "g9" and b.origin == "bodyshop" and b.legacyId == 7, "registro do bodyshop vira registro da garagem")
ok(b and b.label == "Dufort30 #7", "nome dado no bodyshop vira label")
ok(b and b.status == "stored", "importado fica guardado")
ok(b and b.look.livery == "Livery_B" and b.look.exterior == "DarkRed" and b.look.interior == "Beige", "cores e livery")
ok(b and b.look.plate.l3 == 3 and near(b.look.plate.color.G, 0.5), "placa")
ok(b and b.look.engineStage == 2 and b.look.roof == true, "motor e capota")
ok(b and b.look.rim == "rim_sport" and b.look.tire == "tire_white" and b.look.kit == "stock", "aro, pneu, kit")
ok(b and #b.look.hiddenParts == 2 and b.look.accessories[1] == "roof_rack", "peças escondidas e acessórios")
ok(b and b.look.perf.grip == 3 and b.look.perf.junk == nil, "desempenho")
ok(b and near(b.look.dirt, 0.4) and near(b.look.rust, 0.2), "sujeira e ferrugem")
ok(X.fromBodyshopRecord({ id = 1 }, "g1") == nil, "registro do bodyshop sem modelo é ignorado")

local d = emptyDb()
local n1 = X.migrateLegacy(d, { bodyshopRecord(1), bodyshopRecord(2), { id = 3 } }, idGen(d))
ok(n1 == 2 and #d.cars == 2, "importa os 2 válidos")
ok(d.cars[1].id == "g1" and d.cars[2].id == "g2", "ids novos em sequência")
ok(type(d.migrated.bodyshop) == "table" and d.migrated.bodyshop.count == 2, "marca a importação")
local n2 = X.migrateLegacy(d, { bodyshopRecord(1), bodyshopRecord(4) }, idGen(d))
ok(n2 == 0 and #d.cars == 2, "segunda importação não roda (uma vez só)")
local d2 = emptyDb()
d2.cars[1] = X.fromBodyshopRecord(bodyshopRecord(5), "g1"); d2.nextId = 2
ok(X.migrateLegacy(d2, { bodyshopRecord(5), bodyshopRecord(6) }, idGen(d2)) == 1, "não duplica legacyId já presente")
ok(X.migrateLegacy(emptyDb(), {}, function() return "g1" end) == 0, "lista vazia: 0")

---------------------------------------------------------------------------
-- Garagem mais perto / carro na garagem
---------------------------------------------------------------------------
local G = garages()
local g, dd = X.nearestGarage({ X = 50, Y = 0, Z = 0 }, G)
ok(g and g.id == "a" and near(dd, 50), "a mais perto (ignora desligada e sem ponto)")
g = X.nearestGarage({ X = 90000, Y = 0, Z = 0 }, G)
ok(g and g.id == "b", "a outra garagem")
g = X.nearestGarage({ X = 50000, Y = 0, Z = 0 }, G, 1000)
ok(g == nil, "longe de todas com raio máximo: nenhuma")
ok(X.nearestGarage(nil, G) == nil, "sem posição: nenhuma")
ok(X.carAtGarage({ X = 2000, Y = 0, Z = 0 }, G[1], C.SPAWN_ACCEPT_RADIUS), "carro dentro do raio")
ok(not X.carAtGarage({ X = 3000, Y = 0, Z = 0 }, G[1], C.SPAWN_ACCEPT_RADIUS), "carro fora do raio")
ok(X.carAtGarage({ X = 6500, Y = 0, Z = 0 }, G[1], C.SPAWN_ACCEPT_RADIUS), "carro na rua de saída conta")
ok(not X.carAtGarage({ X = 99000 + 5000, Y = 0, Z = 0 }, G[2], C.SPAWN_ACCEPT_RADIUS), "garagem sem spawn: só o raio")

-- As garagens do CONFIG: ligadas têm ponto; a loja do Pasquale fica desligada até calibrar.
for _, cg in ipairs(C.GARAGES) do
    if cg.enabled ~= false then ok(type(cg.pos) == "table" and type(cg.pos.X) == "number", cg.id .. " ligada tem pos") end
    if cg.verified then ok(cg.enabled ~= false, cg.id .. " verificada está ligada") end
end

---------------------------------------------------------------------------
-- Regras de guardar
---------------------------------------------------------------------------
ok(X.storeCheck(storeInfo()) == true, "caso normal: pode")
local function why(extra) local _, w = X.storeCheck(storeInfo(extra)); return w end
ok(why({ enabled = false }) == "garagem desligada", "desligada")
ok(why({ atGarage = false }) == "o carro não está na garagem", "longe da garagem")
ok(why({ wreck = true }) == "carcaça não pode ser guardada", "carcaça")
ok(why({ missionTag = "MissionCar" }) == "carro de missão não pode ser guardado", "carro de missão")
ok(why({ speed = C.STORE_MAX_SPEED_CMS + 1 }) == "pare o carro primeiro", "em movimento")
ok(X.storeCheck(storeInfo({ speed = C.STORE_MAX_SPEED_CMS })) == true, "no limite de velocidade: pode")
ok(why({ count = C.CAPACITY }) == string.format("garagem cheia (%d)", C.CAPACITY), "cheia")
ok(X.storeCheck(storeInfo({ count = C.CAPACITY, existing = true })) == true, "cheia, mas carro já registrado: pode")
ok(X.storeCheck(storeInfo({ playerInside = true })) == true, "início (não final): jogador dentro pode")
ok(why({ final = true, playerInside = true }) == "saia do carro primeiro", "final com jogador dentro")
ok(why({ final = true, occupants = 1 }) == "há alguém no carro", "final com passageiro")
ok(X.storeCheck(storeInfo({ final = true })) == true, "final vazio: pode")

---------------------------------------------------------------------------
-- Pontos de saída
---------------------------------------------------------------------------
local cand = X.spawnCandidates({ X = 0, Y = 0, Z = 10, Yaw = 90 }, C.SPAWN_OFFSETS)
ok(#cand == #C.SPAWN_OFFSETS, "um candidato por deslocamento")
ok(near(cand[1].X, 0) and near(cand[1].Y, 0) and cand[1].Z == 10, "o primeiro é o próprio ponto")
ok(math.abs(cand[2].Y - C.SPAWN_OFFSETS[2]) < 1e-6 and math.abs(cand[2].X) < 1e-6, "deslocamento ao longo do yaw")
ok(#X.spawnCandidates(nil, C.SPAWN_OFFSETS) == 0, "sem ponto: nenhum candidato")

---------------------------------------------------------------------------
-- JSON: ida e volta de um banco com registro completo
---------------------------------------------------------------------------
local full = X.fromBodyshopRecord(bodyshopRecord(1), "g1")
full.condition = X.normalizeCondition({ engine = 0.6, body = 0.75, fuel = 0.35 })
local dbOut = { schema = C.SCHEMA, nextId = 2, cars = { full }, spots = { a = { X = 1.5, Y = -2, Z = 3, Yaw = 45 } },
    migrated = { bodyshop = { at = "x", count = 1 } } }
local text = JSON.encode(dbOut)
local back, err = X.parseDb(text)
ok(back ~= nil, "parseDb lê o próprio JSON (" .. tostring(err) .. ")")
local rb = back and back.cars[1]
ok(rb and rb.id == "g1" and rb.model == "Dufort30" and rb.modelClass == CLASS, "id/modelo/classe")
ok(rb and rb.look.livery == "Livery_B" and rb.look.plate.l2 == 2 and near(rb.look.plate.color.R, 1), "visual")
ok(rb and rb.look.perf.brakes == 1 and rb.look.hiddenParts[1] == "Bumper_F", "peças e desempenho")
ok(rb and near(rb.condition.engine, 0.6) and near(rb.condition.body, 0.75) and near(rb.condition.fuel, 0.35), "estado")
ok(back and near(back.spots.a.X, 1.5) and back.spots.a.Yaw == 45, "pontos de saída")
ok(back and back.migrated.bodyshop.count == 1, "marca da importação")
ok(JSON.encode(back) == JSON.encode(X.parseDb(JSON.encode(back))), "segunda volta idêntica")
ok(X.parseDb("{ nao json") == nil, "texto corrompido: nil")
ok(X.parseDb('{"cars": {}}') == nil, "sem nextId: nil")
local dup = X.parseDb(JSON.encode({ nextId = 1, cars = { { id = "g5", model = "Dufort30" }, { id = "g5", model = "Bolt" } } }))
ok(dup and #dup.cars == 1 and dup.nextId == 6, "id repetido descartado; nextId acima do maior id")

---------------------------------------------------------------------------
-- Tela da garagem (2026-11-28): toque x segurar, placa e ficha do carro
---------------------------------------------------------------------------
local TAP = C.TAP_MAX_SEC
ok(X.isTap(10, 10 + TAP * 0.5, TAP), "toque curto abre a tela do mod")
ok(not X.isTap(10, 10 + TAP + 1, TAP), "segurar (tela nativa) não abre a do mod")
ok(X.isTap(10, 10 + TAP, TAP), "limite exato conta como toque")
ok(not X.isTap(10, 9, TAP) and not X.isTap(nil, 1, TAP), "tempo invertido ou ausente: não é toque")
ok(X.plateText({ l1 = 9, l2 = 0, l3 = 5, l4 = 4 }) == "9054", "placa de dígitos vira texto")
ok(X.plateText({ l1 = 12, l2 = 3, l3 = 4, l4 = 5 }) == "12-3-4-5", "placa fora de 0..9 separada por traço")
ok(X.plateText(nil) == nil, "sem placa: nil")
local det = X.recordDetail(X.fromBodyshopRecord(bodyshopRecord(1), "g1"), "stored")
ok(det.brand == "Dufort", "marca = primeira palavra do modelo (" .. tostring(det.brand) .. ")")
ok(#det.rows == 5 and #det.bars == 3, "ficha: 5 linhas (com situação) e 3 barras")
ok(det.rows[3].value == "1234", "ficha mostra a placa")
ok(det.rows[4].value == "Livery B", "ficha mostra a pintura sem sublinhado")
ok(det.bars[1].value == 1 and det.bars[3].value == 1, "estado ausente = barras cheias")
local det2 = X.recordDetail({ model = "BoltModel1", look = {}, condition = { engine = 0.6, fuel = 0.35 } }, nil)
ok(#det2.rows == 4 and near(det2.bars[1].value, 0.6) and near(det2.bars[3].value, 0.35), "barras seguem o estado salvo")
ok(det2.bars[3].label:find("35%%") ~= nil, "rótulo da barra traz a porcentagem")
ok(type(X.recordDetail(nil).rows) == "table", "registro nil não quebra a ficha")

print(string.format("[MafiaGarage][test] garage_logic: %d ok, %d falha(s)", pass, fail))
return fail == 0, pass, fail
