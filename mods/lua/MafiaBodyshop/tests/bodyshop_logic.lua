-- Testes PUROS da lógica do MafiaBodyshop (sem UObject nenhum).
-- Rodar DEPOIS do main.lua carregado (no jogo pela ponte, ou fora dele com stubs):
--   dofile('E:/MafiaTOC-Modding/mods/lua/MafiaBodyshop/tests/bodyshop_logic.lua')
-- Cobre: composição da FH13VehicleUpgradeState a partir dos níveis (DESEMPENHO), preço por
-- nível, normalização de registro (compatível com registro antigo), filtro/rótulo de PEÇAS.
-- Usa os valores do próprio CONFIG (data-driven), não números soltos.

local api = rawget(_G, "MafiaBodyshop")
if type(api) ~= "table" or type(api._test) ~= "table" then
    print("[MafiaBodyshop][test] bodyshop_logic: _G.MafiaBodyshop._test ausente; carregue o main.lua primeiro")
    return false
end
local X, C = api._test, api.Config
local pass, fail = 0, 0

local function ok(cond, name)
    if cond then pass = pass + 1 else fail = fail + 1; print("[MafiaBodyshop][test] FAIL: " .. name) end
end
local function near(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6 end
local function cat(id) for _, c in ipairs(C.PERF_CATEGORIES) do if c.id == id then return c end end end

---------------------------------------------------------------------------
-- composeUpgrade
---------------------------------------------------------------------------
local stock = X.composeUpgrade({})
local n = 0
for _, f in ipairs(C.PERF_FIELDS) do
    n = n + 1
    local want = C.PERF_ADDITIVE[f] and 0.0 or 1.0
    ok(near(stock[f], want), "de série: " .. f .. " = " .. tostring(want))
end
ok(n == 22, "struct tem os 22 campos (tem " .. n .. ")")
ok(near(X.composeUpgrade(nil).VehicleMass, 1.0), "nil = de série")

-- Cada categoria no nível máximo mexe só nos campos dela.
for _, c in ipairs(C.PERF_CATEGORIES) do
    local lvls = {}; lvls[c.id] = 3
    local st = X.composeUpgrade(lvls)
    for _, f in ipairs(C.PERF_FIELDS) do
        local vals = c.fields[f]
        if vals then
            ok(near(st[f], vals[3]), c.id .. " III: " .. f)
        else
            ok(near(st[f], stock[f]), c.id .. " III não mexe em " .. f)
        end
    end
end

-- Todas juntas: cada campo recebe o valor da sua categoria (sem sobreposição nos padrões).
local all = {}
for _, c in ipairs(C.PERF_CATEGORIES) do all[c.id] = 2 end
local stAll = X.composeUpgrade(all)
ok(near(stAll.DriveBrake, cat("brakes").fields.DriveBrake[2]), "todas II: DriveBrake")
ok(near(stAll.ShiftTime, cat("gearbox").fields.ShiftTime[2]), "todas II: ShiftTime")
ok(near(stAll.ImpactDeform, cat("armor").fields.ImpactDeform[2]), "todas II: ImpactDeform")
ok(near(stAll.VehicleMass, 1.0), "todas II: VehicleMass intocado")
ok(near(stAll.SuspSwayBarAdd, 0.0), "todas II: SuspSwayBarAdd aditivo em 0")

-- Nível acima do máximo satura; categoria desconhecida é ignorada.
ok(near(X.composeUpgrade({ grip = 9 }).WheelGrip, cat("grip").fields.WheelGrip[3]), "nível 9 satura no III")
ok(near(X.composeUpgrade({ nitro = 3 }).DriveTorque, 1.0), "categoria desconhecida ignorada")

---------------------------------------------------------------------------
-- Preço por nível
---------------------------------------------------------------------------
ok(X.perfLevelPrice(0) == 0, "nível 0 grátis")
local mult = C.PERF_PRICE_MULT or 1.0
for i, p in ipairs(C.PERF_PRICES) do
    ok(X.perfLevelPrice(i) == math.floor(p * mult + 0.5), "preço nível " .. i)
end

---------------------------------------------------------------------------
-- normalizeRecord: registro antigo e novo
---------------------------------------------------------------------------
local old = X.normalizeRecord({ id = 3, name = "Velho", model = "Dufort30", engineStage = 2, exterior = "Red" })
ok(old ~= nil, "registro antigo carrega")
ok(old and old.rim == nil and old.tire == nil and old.kit == nil, "antigo: rim/tire/kit nil (não toca)")
ok(old and old.hiddenParts == nil and old.accessories == nil and old.perf == nil, "antigo: listas nil (não toca)")
ok(old and old.engineStage == 2 and old.exterior == "Red", "antigo: campos de antes intactos")

local new = X.normalizeRecord({
    id = 4, name = "Novo", model = "CelesteMark2", rim = "SM_disc_05", tire = "stock", kit = "corrida",
    hiddenParts = { "part_Horn", "part_Horn", 7, "" }, accessories = { "estepe_traseiro" },
    perf = { brakes = 2, grip = 7, armor = -1, nitro = 3, gearbox = "1" },
})
ok(new.rim == "SM_disc_05" and new.tire == "stock" and new.kit == "corrida", "novo: rim/tire/kit")
ok(#new.hiddenParts == 1 and new.hiddenParts[1] == "part_Horn", "novo: hiddenParts sem repetidos/lixo")
ok(#new.accessories == 1, "novo: accessories")
ok(new.perf.brakes == 2, "perf: nível mantido")
ok(new.perf.grip == #C.PERF_LEVEL_NAMES - 1, "perf: nível acima satura")
ok(new.perf.armor == nil, "perf: nível negativo = série (fora da tabela)")
ok(new.perf.nitro == nil, "perf: categoria desconhecida cai")
ok(new.perf.gearbox == 1, "perf: número em texto aceito")
ok(X.normalizeRecord({ id = 5, name = "x", model = "y", perf = {} }).perf ~= nil, "perf vazio = tabela (reseta)")
ok(X.normalizeRecord({ id = 0, name = "x", model = "y" }) == nil, "id inválido recusado")

---------------------------------------------------------------------------
-- PEÇAS: filtro e rótulo (nomes reais do Dufort30 e do CelesteMark2, sonda 2026-11-28)
---------------------------------------------------------------------------
local allowed = { "part_Lantern_R", "part_Lantern_L", "Dufort30MirrorR", "Dufort30MirrorL", "part_Horn",
    "SM_Dufort30WindowFrame", "SM_Dufort30WindowFrame2", "part_Crank", "part_oil_canister",
    "part_mirror", "part_backupwheel" }
local denied = { "Part_Light_bl", "Part_Light_br", "part_Light_FL", "part_Light_FR", "part_exshaust",
    "SM_CelesteMark2_FuelTank" }
for _, p in ipairs(allowed) do ok(X.partAllowed(p), "permitida: " .. p) end
for _, p in ipairs(denied) do ok(not X.partAllowed(p), "fora: " .. p) end
ok(not X.partAllowed(nil), "nil fora")
ok(X.partLabel("Dufort30MirrorL") ~= X.partLabel("Dufort30MirrorR"), "retrovisores com rótulos distintos")
ok(X.partLabel("part_Lantern_R") ~= X.partLabel("part_Lantern_L"), "lanternas com rótulos distintos")
ok(X.partLabel("part_xyz") == "xyz", "sem padrão: nome cru sem prefixo")

print(string.format("[MafiaBodyshop][test] bodyshop_logic: %d ok, %d falhas", pass, fail))
return fail == 0
