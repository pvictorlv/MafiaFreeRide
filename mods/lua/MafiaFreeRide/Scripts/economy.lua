-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaEconomy/Scripts/main.lua. Não editar.
-- MafiaEconomy: o desmanche do Pasquali (o "Fence" do jogo) no Free Ride.
--   * Receptador: E com um carro perto vende direto (sem painel/menu): o carro fica parado, o NPC
--     (Pasquale) inspeciona com a animação do jogo e o pagamento/desmanche acontecem no fim.
--     Preço por modelo x estado, menor ou recusa com nível de procurado.
--   * Só infraestrutura de preços: não há concessionária nem oficina. O jogo já cobre isso
--     (loja de carros nativa do Fence, BP_RefuellingStation e BP_WISOPasqualeCarRepair); ver
--     notes/economy.md.
--   * Sem UI própria: nem painel, nem marcador, nem dica fixa. Só um aviso curto (toast) quando o
--     jogador interage ou a venda termina — a UI nativa do ponto será feita por outro agente.
--   * Funciona sem _G.MafiaGarage: origem do carro pela tag MafiaEconomyBought (senão "stolen");
--     nenhuma chamada a RecordOf/Describe/UpdateRecord/Forget.
-- Interação: E a até 9 m do ponto, a pé, com um carro a até 14 m. Sem menu.
-- Menu F12 (_G.MFR.registerModule, seção [economy] do config.ini): liga/desliga, missões, preços.
--
-- API _G.MafiaEconomy: GetMoney(), AddMoney(n), TrySpend(n), PriceOf(model), FenceOffer(v),
-- Interact(), Sell(v), Tick(), Shops, Catalog, Config, State, Debug.
-- Evento no barramento _G.MFR: vehicle_sold {record, model, name, origin, price, shop, location,
-- wanted, suspicious}.

local UEHelpers = require("UEHelpers")

-- Idioma dos textos para o jogador: segue o idioma do jogo (pt* = português, outro = inglês).
-- No bundle usa _G.MFR.text, que grava o par para trocar os textos já montados quando o jogo
-- aplica o idioma dele (isso acontece depois do carregamento dos mods). Sozinho, relê o idioma
-- do motor a cada 10 s. Logs ficam em português.
local T
do
    local cached, checkedAt = nil, -math.huge
    local function engineLang()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if not lib or not lib:IsValid() then return nil end
        local ok, v = pcall(function() return lib:GetCurrentLanguage():ToString() end)
        if not ok or type(v) ~= "string" or v == "" then return nil end
        return v:lower():match("^pt") and "pt" or "en"
    end
    --- Escolhe o texto do idioma atual do jogo.
    ---@param pt string texto em português
    ---@param en string texto em inglês
    ---@return string
    T = function(pt, en)
        local mfr = rawget(_G, "MFR")
        if type(mfr) == "table" and type(mfr.text) == "function" then return mfr.text(pt, en) end
        local now = os.clock()
        if cached == nil or now - checkedAt >= 10 then
            checkedAt = now
            cached = engineLang() or cached
        end
        return cached == "pt" and pt or en
    end
end

local CONFIG = {
    MODULE_ID = "economy",
    ENABLED = true,
    ACTIVE_IN_MISSIONS = false,     -- padrão desligado em missão (o desmanche mexe em carros e dinheiro)
    PRICE_MULT = 1,                 -- multiplicador de todos os preços (menu)
    PRICE_MULT_VALUES = { 0.5, 0.75, 1, 1.25, 1.5, 2 },

    TICK_MS = 250,
    INTERACT_RADIUS_M = 9,          -- E age a até esta distância do ponto (horizontal)
    INTERACT_MAX_DZ_M = 6,
    VEHICLE_AT_SHOP_RADIUS_M = 14,  -- carro considerado "no desmanche"

    FENCE_COOLDOWN_S = 120,         -- um carro por desmanche a cada N s

    -- Receptador: fração do preço base, vezes o estado (0.25 + 0.75 x saúde)
    FENCE_STOLEN_FRACTION = 0.30,
    FENCE_BOUGHT_FRACTION = 0.45,
    FENCE_WRECK_FRACTION = 0.05,    -- carcaça queimada: sucata
    FENCE_WANTED_MULT = { [1] = 0.5 },  -- nível 1: metade; nível >= FENCE_REFUSE_LEVEL: recusa
    FENCE_REFUSE_LEVEL = 2,

    DEFAULT_BASE_PRICE = 800,       -- modelo fora do catálogo

    BOUGHT_TAG = "MafiaEconomyBought",         -- origem "bought" (só leitura; a compra saiu do mod)
    INSPECT_TAG = "MafiaEconomyInspecting",    -- carro travado durante a inspeção (recarga destrava)

    -- NPC do Pasquale. Primeiro o spawner do personagem da história (char data/outfit do Pasquale:
    -- DA_Spawner_Char_Main_Fence -> BP_WingmanMale + OP_Ma_Fence_001); fallback civil de mecânico.
    NPC_TAG = "MafiaEconomyFenceNpc",
    NPC_SPAWNER_TAG = "MafiaEconomyFenceSpawner",
    NPC_SPAWNERS = {
        "/Game/Nero/Core/Spawners/Characters/Main/Secondary/BP_Spawner_Char_Main_Fence.BP_Spawner_Char_Main_Fence_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Workers/BP_Spawner_Char_Civ_Worker_Factory_Male.BP_Spawner_Char_Civ_Worker_Factory_Male_C",
        "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
    },
    -- Posições relativas ao ponto da loja (cm), tentadas em ordem até o NPC nascer.
    -- O +2,5 m em X foi o que assentou ao vivo; o ponto exato do PlayerStart falhou no spawner
    -- (provável colisão com o próprio PlayerStart/prop), por isso ele é o segundo.
    NPC_SPAWN_OFFSETS = { { 250, 0 }, { 0, 0 }, { -250, 0 }, { 0, 250 }, { 0, -250 } },
    NPC_SPAWN_Z_OFFSET = 50,        -- nasce um pouco acima do ponto; a engine assenta no chão
    NPC_SPAWN_TIMEOUT_S = 5,
    NPC_SPAWN_RANGE_M = 260,        -- cria o NPC quando o jogador chega a esta distância
    NPC_DESPAWN_RANGE_M = 400,      -- remove quando o jogador se afasta mais que isto
    NPC_RETURN_DIST_M = 2,          -- se o NPC sair do posto (IA), volta por teleporte
    NPC_INSPECT_SIDE_CM = 170,      -- NPC ao lado do carro durante a inspeção
    NPC_IDLE_MONTAGE = "/Game/Nero/Anims/Civilians/Calm/AM_Civ_Male_Calm_Idle.AM_Civ_Male_Calm_Idle",
    -- Inspeção: primeiro por SEQUENCE na malha (não depende do slot do AnimBP; mesmo caminho que o
    -- combate a civis usa para as AS). As AS ficam em Script/Chapter/<cap> (as AM em Montages/<cap>).
    NPC_INSPECT_ENTRY_SEQ = "/Game/Nero/Anims/Script/Chapter/Ch_07/FenceCarInspection/AS_Sc_Ch07_FenceCarInspection_Entry.AS_Sc_Ch07_FenceCarInspection_Entry",
    NPC_INSPECT_FIDGET_SEQS = {
        "/Game/Nero/Anims/Script/Chapter/Ch_07/FenceCarInspection/AS_Sc_Ch07_FenceCarInspection_Fidget1.AS_Sc_Ch07_FenceCarInspection_Fidget1",
        "/Game/Nero/Anims/Script/Chapter/Ch_07/FenceCarInspection/AS_Sc_Ch07_FenceCarInspection_Fidget2.AS_Sc_Ch07_FenceCarInspection_Fidget2",
        "/Game/Nero/Anims/Script/Chapter/Ch_07/FenceCarInspection/AS_Sc_Ch07_FenceCarInspection_Fidget3.AS_Sc_Ch07_FenceCarInspection_Fidget3",
    },
    NPC_INSPECT_REPAIR_SEQ = "/Game/Nero/Anims/Script/Chapter/Ch_02/PasqualeCarRepair/AS_Sc_Ch02_PasqualeCarRepair.AS_Sc_Ch02_PasqualeCarRepair",
    -- Montagens (preferidas se o AnimBP aceitar; tentadas antes das sequences).
    NPC_INSPECT_ENTRY = "/Game/Nero/Anims/Script/Chapter/Montages/Ch_07/FenceCarInspection/AM_Sc_Ch07_FenceCarInspection_Entry.AM_Sc_Ch07_FenceCarInspection_Entry",
    NPC_INSPECT_FIDGETS = {
        "/Game/Nero/Anims/Script/Chapter/Montages/Ch_07/FenceCarInspection/AM_Sc_Ch07_FenceCarInspection_Fidget1.AM_Sc_Ch07_FenceCarInspection_Fidget1",
        "/Game/Nero/Anims/Script/Chapter/Montages/Ch_07/FenceCarInspection/AM_Sc_Ch07_FenceCarInspection_Fidget2.AM_Sc_Ch07_FenceCarInspection_Fidget2",
        "/Game/Nero/Anims/Script/Chapter/Montages/Ch_07/FenceCarInspection/AM_Sc_Ch07_FenceCarInspection_Fidget3.AM_Sc_Ch07_FenceCarInspection_Fidget3",
    },
    NPC_INSPECT_FALLBACK = "/Game/Nero/Anims/Script/Chapter/Montages/Ch_02/PasqualeCarRepair/AM_Sc_Ch02_PasqualeCarRepair.AM_Sc_Ch02_PasqualeCarRepair",
    NPC_INSPECT_HOLD_S = 3.0,       -- tempo segurando o fidget em loop (sequence)
    INSPECT_MIN_S = 3.5,            -- inspeção mínima (mesmo sem animação)
    INSPECT_TIMEOUT_S = 14,         -- teto: paga/desmancha mesmo se a animação não terminar

    -- Aviso curto (única UI do mod; some sozinho)
    HUD_Z_ORDER = 40,
    TITLE_COLOR = { R = 1.0, G = 0.82, B = 0.35, A = 1 },
    SHADOW_COLOR = { R = 0, G = 0, B = 0, A = 0.85 },
    TOAST_SECONDS = 3,
}

---------------------------------------------------------------------------
-- Catálogo: preço base por modelo (ver notes/economy.md). Sem spawner/classe de veículo: a
-- concessionária saiu do mod; os preços servem para o desmanche e para PriceOf.
-- gameCost = custo de desbloqueio do modelo no DT_EconomyUnlockData do jogo (GetCost ao vivo).
---------------------------------------------------------------------------
local CATALOG = {
    { id = "BoltModel1", name = "Bolt Model 1", base = 600, gameCost = 0 },
    { id = "Dufort30", name = "Dufort 30", base = 1000, gameCost = 1000 },
    { id = "Beneventi24Hp", name = "Beneventi 24 HP", base = 1000, gameCost = 1000 },
    { id = "CelesteMark2", name = "Celeste Mark 2", base = 1100, gameCost = 0 },
    { id = "CelesteMark2b", name = "Celeste Mark 2 (B)", base = 1200, gameCost = 0 },
    { id = "DufortCamionette", name = "Dufort Camionette", base = 1500, gameCost = 1500 },
    { id = "EckhartSolitaire", name = "Eckhart Solitaire", base = 1500, gameCost = 1500 },
    { id = "TrautenbergRennwagen", name = "Trautenberg Rennwagen", base = 2000, gameCost = 1500 },
    { id = "DeliziaType65", name = "Delizia Type 65", base = 2500, gameCost = 2500 },
    { id = "TrautenbergRennwagen_race", name = T("Trautenberg Rennwagen (corrida)", "Trautenberg Rennwagen (race)"), base = 2800, gameCost = 2000 },
}
-- Campos traduzidos de CATALOG trocam de idioma junto com o jogo (MFR.relocalize).
do
    local mfr = rawget(_G, "MFR")
    if type(mfr) == "table" and type(mfr.trackLocalized) == "function" then
        mfr.trackLocalized(CATALOG, nil)
    end
end
-- Só para avaliar modelos fora do catálogo.
local EXTRA_BASE = {
    GarzaTumulto = 1300, ShubertSixTaxi = 900, Offroad = 2200, Extreme_RaceCar = 3000,
    Racing_car_1 = 2800, DufortCamionette_Police = 1500,
}

---------------------------------------------------------------------------
-- Desmanche: um ponto só, no posto do Pasquali (o Fence do jogo).
-- Ponto = PlayerStart ch_070_race.cp050_drop_off_car (-102381, 81582, 3604), no pátio do
-- FenceGalante, ao lado das torres de combustível BPP_FenceGalante_FuelTower_01 (ver notes).
---------------------------------------------------------------------------
local SHOPS = {
    { id = "fence_pasquali", kind = "fence", name = "Desmanche do Pasquali",
      desc = "o posto do Pasquali (o Fence do jogo)",
      loc = { X = -102381, Y = 81582, Z = 3604 },
      rot = { Pitch = 0, Yaw = -48, Roll = 0 } },
}

local TAG = "[MafiaEconomy] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function try(label, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then log("ERRO em " .. label .. ": " .. tostring(a)); return nil end
    return a, b
end

local function addrOf(o)
    if not valid(o) then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    if not valid(o) then return nil end
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or nil
end

local function emit(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then pcall(bus.emit, event, data) end
end

local function fmtMoney(n)
    n = math.floor((n or 0) + 0.5)
    local s = tostring(math.abs(n))
    local sep = T(".", ",") -- separador de milhar do idioma (1.000 / 1,000)
    local out = s:reverse():gsub("(%d%d%d)", "%1" .. sep):reverse():gsub("^%" .. sep, "")
    return (n < 0 and "-" or "") .. out .. " D"
end

---------------------------------------------------------------------------
-- Estado (preservado entre recargas por dofile)
---------------------------------------------------------------------------
local S = rawget(_G, "MAFIAECO_S")
if type(S) ~= "table" then
    S = { enabled = CONFIG.ENABLED, hud = {}, fenceAt = {}, lastVeh = nil,
          npc = nil, npcJob = nil, npcTry = { cls = 1, off = 1 }, sale = nil,
          worldAddr = nil, tempShops = {}, npcCleanupPending = false }
    _G.MAFIAECO_S = S
end
S.fenceAt = S.fenceAt or {}
S.tempShops = S.tempShops or {}
S.npcTry = S.npcTry or { cls = 1, off = 1 }
S.hud = S.hud or {}
S.npc, S.npcJob, S.sale = nil, nil, nil

local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, CONFIG.MODULE_ID, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end
S.enabled = setting("enabled", CONFIG.ENABLED)
CONFIG.ACTIVE_IN_MISSIONS = setting("missions", CONFIG.ACTIVE_IN_MISSIONS)
do
    local m = setting("price_mult", CONFIG.PRICE_MULT)
    local okv = false
    for _, x in ipairs(CONFIG.PRICE_MULT_VALUES) do if x == m then okv = true end end
    CONFIG.PRICE_MULT = okv and m or 1
end

---------------------------------------------------------------------------
-- Classes e fixação. /Script: cache permanente, StaticFindObject uma vez por caminho (existem).
-- /Game: LoadAsset uma vez e fixado num ObjectLibrary no RootSet (regra do GC do brief).
---------------------------------------------------------------------------
_G.MAFIAECO_classes = rawget(_G, "MAFIAECO_classes") or {}
local NATIVE = _G.MAFIAECO_classes
local function native(p)
    local c = NATIVE[p]
    if valid(c) then return c end
    if c == false then return nil end
    local ok, found = pcall(StaticFindObject, p)
    if ok and valid(found) then NATIVE[p] = found; return found end
    NATIVE[p] = false
    log("não encontrado: " .. p)
    return nil
end

local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end
local function usable(o) return valid(o) and not condemned(o) end

local function pinLibrary()
    local lib = rawget(_G, "MAFIAECO_PIN")
    if usable(lib) then return lib end
    local libCls = native("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local name = string.format("MafiaEconomy_Pin_%d", os.time())
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação"); return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet"); return nil end
    _G.MAFIAECO_PIN = created
    return created
end

local function pinObject(o)
    local lib = pinLibrary()
    if not lib then return false end
    local ok, done = pcall(function()
        local arr = lib.Objects
        local a = o:GetAddress()
        for i = 1, #arr do
            local e = arr[i]
            if e ~= nil and e:GetAddress() == a then return true end
        end
        arr[#arr + 1] = o
        local arr2 = lib.Objects
        local last = arr2[#arr2]
        return last ~= nil and last:GetAddress() == a
    end)
    return ok and done == true
end

_G.MAFIAECO_assets = rawget(_G, "MAFIAECO_assets") or {}
local ASSETS = _G.MAFIAECO_assets
local FAIL_AT = {}
-- Só chamado em ações pontuais (NPC, venda), nunca no loop.
local function gameAsset(p)
    local o = ASSETS[p]
    if o ~= nil then
        if usable(o) then return o end
        ASSETS[p] = nil
    end
    if FAIL_AT[p] and os.clock() - FAIL_AT[p] < 20 then return nil end
    local ok, loaded = pcall(LoadAsset, p)
    if not ok or not usable(loaded) then FAIL_AT[p] = os.clock(); log("não carregou: " .. p); return nil end
    if not pinObject(loaded) then FAIL_AT[p] = os.clock(); log("não fixou: " .. p); return nil end
    ASSETS[p] = loaded
    return loaded
end

local P = {
    economy = "/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C",
    vehicle = "/Script/H13Vehicles.H13Vehicle",
    subsysLib = "/Script/Engine.Default__SubsystemBlueprintLibrary",
    missionSubsys = "/Script/H13MissionSystem.H13MissionSubsystem",
    cineSubsys = "/Script/H13Cinematic.H13CinematicSubsystem",
}

local function getWorld()
    local w = UEHelpers.GetWorld()
    if valid(w) then return w end
    return nil
end
local function getPlayer()
    local p = UEHelpers.GetPlayer()
    if valid(p) then return p end
    return nil
end
local function statics()
    local gs = UEHelpers.GetGameplayStatics()
    if valid(gs) then return gs end
    return nil
end

local function isPaused()
    local gs, w = statics(), getWorld()
    if not (gs and w) then return true end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function dist2D(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

local function yawTo(from, to)
    local dx, dy = to.X - from.X, to.Y - from.Y
    local a
    if math.atan2 then a = math.atan2(dy, dx) else a = math.atan(dy, dx) end
    return math.deg(a)
end

---------------------------------------------------------------------------
-- Dinheiro (Dinari do jogo)
---------------------------------------------------------------------------
local function economyCDO()
    local c = gameAsset(P.economy)
    if not c then return nil end
    local ok, d = pcall(function() return c:GetCDO() end)
    if ok and usable(d) then return d end
    return nil
end

local function getMoney()
    local eco, pawn = economyCDO(), getPlayer()
    if not (eco and pawn) then return nil end
    local out = {}
    local ok = pcall(function() eco:GetDinari(pawn, out) end)
    if ok and type(out.Dinari) == "number" then return out.Dinari end
    return nil
end

local function addMoney(n)
    n = math.floor(n or 0)
    if n <= 0 then return false end
    local eco, pawn = economyCDO(), getPlayer()
    if not (eco and pawn) then return false end
    local before = getMoney()
    local out = {}
    local ok = pcall(function() eco:AddDinari(n, pawn, out) end)
    if not ok then log("falha em AddDinari"); return false end
    local after = getMoney()
    log(string.format("+%d Dinari (%s -> %s)", n, tostring(before), tostring(after)))
    return true
end

-- Debita n se houver saldo. Confere o saldo antes e depois (RemoveDinari do jogo faz clamp em 0).
local function trySpend(n)
    n = math.floor(n or 0)
    if n <= 0 then return true end
    local eco, pawn = economyCDO(), getPlayer()
    if not (eco and pawn) then return false, "economia indisponível" end
    local before = getMoney()
    if not before then return false, "saldo ilegível" end
    if before < n then return false, "saldo insuficiente" end
    local out = {}
    local ok = pcall(function() eco:RemoveDinari(n, pawn, out) end)
    if not ok then return false, "falha ao debitar" end
    local after = getMoney()
    if after ~= before - n then
        log(string.format("AVISO: débito de %d deu %s -> %s", n, tostring(before), tostring(after)))
    end
    log(string.format("-%d Dinari (%s -> %s)", n, tostring(before), tostring(after)))
    return true
end

local function price(base) return math.max(1, math.floor(base * CONFIG.PRICE_MULT + 0.5)) end

---------------------------------------------------------------------------
-- Integrações resolvidas na hora (sem MafiaGarage)
---------------------------------------------------------------------------
local function wantedLevel()
    local pol = rawget(_G, "MafiaPolice")
    if type(pol) == "table" and type(pol.GetLevel) == "function" then
        local ok, l = pcall(pol.GetLevel)
        if ok and type(l) == "number" then return l end
    end
    return 0
end
local function vdStage(v)
    local vd = rawget(_G, "MafiaVehicleDamage")
    if type(vd) == "table" and type(vd.StageOf) == "function" then
        local ok, s = pcall(vd.StageOf, v)
        if ok then return s end
    end
    return nil
end

---------------------------------------------------------------------------
-- Contexto (Free Ride / missão / cinemática). Só leitura.
---------------------------------------------------------------------------
local ctxCache = { at = -1, free = false }
local function missionSubsystem(pawn)
    local lib, cls = native(P.subsysLib), native(P.missionSubsys)
    if not (lib and cls) then return nil end
    local ok, ms = pcall(function() return lib:GetWorldSubsystem(pawn, cls) end)
    if ok and valid(ms) then return ms end
    return nil
end

local function inFreeRide(pawn)
    local t = os.clock()
    if t - ctxCache.at < 3 then return ctxCache.free end
    local free = false
    local ms = missionSubsystem(pawn)
    if ms then
        pcall(function()
            local mode = ms:GetProgressionMode().TagName:ToString()
            free = mode:find("FreeRide", 1, true) ~= nil
        end)
        if free then
            local okj, job = pcall(function() return ms:IsActiveJobActivity() end)
            if okj and job then free = false end
        end
    end
    ctxCache.at, ctxCache.free = t, free
    return free
end

local function cinematicPlaying(pawn)
    local lib, cls = native(P.subsysLib), native(P.cineSubsys)
    if not (lib and cls) then return false end
    local ok, sub = pcall(function() return lib:GetGameInstanceSubsystem(pawn, cls) end)
    if not ok or not valid(sub) then return false end
    local seqActor = sub.PrimaryLevelSequenceActor
    if not valid(seqActor) then return false end
    local seqPlayer = seqActor.SequencePlayer
    if not valid(seqPlayer) then return false end
    local okP, playing = pcall(function() return seqPlayer:IsPlaying() end)
    return okP and playing == true
end

local function isActive(pawn)
    if not S.enabled then return false end
    if CONFIG.ACTIVE_IN_MISSIONS then return true end
    return inFreeRide(pawn)
end

---------------------------------------------------------------------------
-- Veículos
---------------------------------------------------------------------------
local function isVehicle(a)
    local cls = native(P.vehicle)
    if not (cls and valid(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

local function hasTag(a, tag)
    if not valid(a) then return false end
    local ok, r = pcall(function() return a:ActorHasTag(FName(tag)) end)
    return ok and r == true
end

local function addTag(a, tag)
    if not valid(a) or hasTag(a, tag) then return end
    pcall(function() local t = a.Tags; t[#t + 1] = FName(tag) end)
end

local function tagList(a)
    local out = {}
    pcall(function()
        local t = a.Tags
        for i = 1, #t do out[#out + 1] = t[i]:ToString() end
    end)
    return out
end

local MISSION_WORDS = { "mission", "quest", "objective", "story", "cine", "scripted", "job", "activity",
    "chase", "plot", "checkpoint", "nocarjack", "invulner", "nodamage" }
local function missionTagged(v)
    for _, t in ipairs(tagList(v)) do
        local l = t:lower()
        for _, w in ipairs(MISSION_WORDS) do if l:find(w, 1, true) then return t end end
    end
    return nil
end

local function vehicleModelId(v)
    local id = nil
    pcall(function() id = v:GetVehicleId():ToString() end)
    if id and id ~= "" and id ~= "None" then return id end
    local cn = nil
    pcall(function() cn = v:GetClass():GetFName():ToString() end)
    if cn then return (cn:gsub("^BP_", ""):gsub("_C$", "")) end
    return "?"
end

local CATALOG_BY_ID = {}
for _, c in ipairs(CATALOG) do CATALOG_BY_ID[c.id] = c end

local function normId(s) return (tostring(s):lower():gsub("_", "")) end
local function catalogEntry(modelId)
    if CATALOG_BY_ID[modelId] then return CATALOG_BY_ID[modelId] end
    local n = normId(modelId)
    for _, c in ipairs(CATALOG) do if normId(c.id) == n then return c end end
    return nil
end

local function baseOf(modelId)
    local c = catalogEntry(modelId)
    if c then return c.base, c.name end
    if EXTRA_BASE[modelId] then return EXTRA_BASE[modelId], modelId end
    for k, b in pairs(EXTRA_BASE) do if modelId:lower():find(k:lower(), 1, true) then return b, modelId end end
    return CONFIG.DEFAULT_BASE_PRICE, modelId
end

local function vehicleName(v)
    local _, n = baseOf(vehicleModelId(v))
    return n
end

-- Origem para o receptador. Sem MafiaGarage: só a tag MafiaEconomyBought (compra do jogo/mod antigo),
-- senão roubado. Nenhuma chamada a RecordOf/Describe/UpdateRecord/Forget.
local function vehicleOrigin(v)
    if hasTag(v, CONFIG.BOUGHT_TAG) then return "bought" end
    return "stolen"
end

local function healthOf(v)
    local ok, h = pcall(function() return v:GetHealthRatio() end)
    if ok and type(h) == "number" then return math.max(0, math.min(1, h)) end
    return 1
end
local function burnOf(v)
    local ok, b = pcall(function() return v:GetVehicleBurn() end)
    if ok and type(b) == "number" then return b end
    return 0
end
local function isWreck(v)
    if hasTag(v, "MafiaVehicleDamageWreck") then return true end
    if burnOf(v) > 0.3 then return true end
    return vdStage(v) == "wreck"
end

local function occupants(v)
    local n = 0
    pcall(function()
        local seats = v:GetVehicleSeatsComponent()
        if not valid(seats) then return end
        local count = seats:GetSeatsCount() or 0
        for i = 0, count - 1 do
            local s = seats:GetSeat(i)
            if valid(s) then
                local c = s.SeatedCharacter
                if valid(c) then n = n + 1 end
            end
        end
    end)
    return n
end

-- Carro em que o jogador está (attach do personagem ao H13Vehicle), ou nil.
local function playerVehicle(pawn)
    local parent = nil
    pcall(function() parent = pawn:GetAttachParentActor() end)
    if valid(parent) and isVehicle(parent) then return parent end
    return nil
end

-- Último carro que o jogador dirigiu nesta sessão (referência revalidada por endereço + nome).
local function lastVehicle()
    local r = S.lastVeh
    if not r then return nil end
    if valid(r.obj) and addrOf(r.obj) == r.addr and nameOf(r.obj) == r.name then return r.obj end
    S.lastVeh = nil
    return nil
end

local function rememberVehicle(v)
    local a = addrOf(v)
    if not a then return end
    if S.lastVeh and S.lastVeh.addr == a then return end
    S.lastVeh = { obj = v, addr = a, name = nameOf(v) }
end

---------------------------------------------------------------------------
-- Lojas: lista efetiva (fixas + temporárias de teste)
---------------------------------------------------------------------------
local function allShops()
    local list = {}
    for _, s in ipairs(SHOPS) do list[#list + 1] = s end
    for _, s in ipairs(S.tempShops) do list[#list + 1] = s end
    return list
end
local function shopById(id)
    for _, s in ipairs(allShops()) do if s.id == id then return s end end
    return nil
end
local function fenceShop()
    for _, s in ipairs(SHOPS) do if s.kind == "fence" then return s end end
    return nil
end

local function nearestShop(ploc, radiusM)
    local best, bd = nil, (radiusM or CONFIG.INTERACT_RADIUS_M) * 100
    for _, s in ipairs(allShops()) do
        local d = dist2D(ploc, s.loc)
        if d <= bd and math.abs(ploc.Z - s.loc.Z) <= CONFIG.INTERACT_MAX_DZ_M * 100 then best, bd = s, d end
    end
    return best, bd
end

-- Carro alvo do receptor: o que o jogador ocupa, ou o último que dirigiu, perto do ponto.
local function vehicleAtShop(shop, pawn)
    local v = playerVehicle(pawn)
    if not v then v = lastVehicle() end
    if not v then return nil, T("Traga um carro até aqui.", "Bring a car over here.") end
    local ok, l = pcall(function() return v:K2_GetActorLocation() end)
    if not ok or not l then return nil, T("Carro inválido.", "Invalid car.") end
    if dist2D(l, shop.loc) > CONFIG.VEHICLE_AT_SHOP_RADIUS_M * 100 then
        return nil, T("Seu carro está longe demais do desmanche.", "Your car is too far from the chop shop.")
    end
    return v
end

---------------------------------------------------------------------------
-- Aviso curto: única UI do mod (aparece só na interação/venda e some sozinho).
-- Sem painel, sem marcador, sem dica fixa — a UI nativa do ponto é de outro agente.
---------------------------------------------------------------------------
local function construct(cls, outer, what)
    local o = StaticConstructObject(cls, outer, 0)
    if not valid(o) then error(what .. " não construído") end
    return o
end

local function toastClasses()
    local C = {
        uw = native("/Script/UMG.UserWidget"), wt = native("/Script/UMG.WidgetTree"),
        canvas = native("/Script/UMG.CanvasPanel"), border = native("/Script/UMG.Border"),
        text = native("/Script/UMG.TextBlock"),
    }
    for k, v in pairs(C) do if not v then error("classe UMG ausente: " .. k) end end
    return C
end

local function hudAlive()
    local h = S.hud
    if not valid(h.widget) then return false end
    local w = getWorld()
    return w ~= nil and addrOf(w) == h.worldAddr
end

local function destroyHud()
    if hudAlive() then pcall(function() S.hud.widget:RemoveFromParent() end) end
    S.hud = {}
end

local function buildToast()
    local C = toastClasses()
    local world = getWorld()
    if not world then error("sem mundo") end
    local gi = statics():GetGameInstance(world)
    if not valid(gi) then error("sem GameInstance") end
    local w = construct(C.uw, gi, "UserWidget")
    local tree = construct(C.wt, w, "WidgetTree")
    w.WidgetTree = tree
    local canvas = construct(C.canvas, tree, "CanvasPanel")
    tree.RootWidget = canvas
    local box = construct(C.border, tree, "Border")
    box:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.65 })
    box:SetPadding({ Left = 14, Top = 6, Right = 14, Bottom = 6 })
    box:SetContentColorAndOpacity(CONFIG.TITLE_COLOR)
    local tb = construct(C.text, tree, "TextBlock")
    tb:SetShadowOffset({ X = 1.5, Y = 1.5 })
    tb:SetShadowColorAndOpacity(CONFIG.SHADOW_COLOR)
    tb:SetJustification(1)
    box:SetContent(tb)
    local slot = canvas:AddChildToCanvas(box)
    if valid(slot) then
        slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.80 }, Maximum = { X = 0.5, Y = 0.80 } })
        slot:SetAlignment({ X = 0.5, Y = 0.5 })
        slot:SetAutoSize(true)
        slot:SetPosition({ X = 0, Y = 0 })
    end
    box:SetVisibility(1)
    w:AddToViewport(CONFIG.HUD_Z_ORDER)
    w:SetVisibility(3)
    S.hud = { widget = w, box = box, text = tb, shown = false, cache = nil, worldAddr = addrOf(world) }
end

local function ensureHud()
    if hudAlive() then return true end
    S.hud = {}
    if S.hudFailAt and os.clock() - S.hudFailAt < 30 then return false end
    local ok, err = pcall(buildToast)
    if not ok then
        log("aviso na tela indisponível: " .. tostring(err))
        destroyHud()
        S.hudFailAt = os.clock()
        return false
    end
    return true
end

local function showToast(text, seconds)
    S.toastUntil = os.clock() + (seconds or CONFIG.TOAST_SECONDS)
    -- Estilo nativo quando o MafiaUI está carregado (fontes/cores do jogo); senão, o widget antigo.
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        local ok = pcall(ui.Toast, text, seconds or CONFIG.TOAST_SECONDS, "money")
        if ok then S.toastViaUI = true; return end
    end
    S.toastViaUI = false
    if not ensureHud() then return end
    local h = S.hud
    if h.cache ~= text then h.cache = text; pcall(function() h.text:SetText(FText(text)) end) end
    if not h.shown then h.shown = true; pcall(function() h.box:SetVisibility(3) end) end
end

local function hideToast()
    S.toastUntil = nil
    if S.toastViaUI then return end -- o MafiaUI esconde o aviso dele sozinho
    local h = S.hud
    if valid(h.widget) and h.shown then
        h.shown = false
        pcall(function() h.box:SetVisibility(1) end)
    end
end

---------------------------------------------------------------------------
-- Oferta do receptador. Preço, ou nil + motivo da recusa.
---------------------------------------------------------------------------
local function fenceOffer(v)
    local modelId = vehicleModelId(v)
    if hasTag(v, "MafiaPolice") or modelId:lower():find("police", 1, true) then
        return nil, T("Carro da polícia? Nem pensar. Some daqui.", "A police car? Not a chance. Get lost.")
    end
    local mt = missionTagged(v)
    if mt then return nil, string.format(T("Esse carro é problema (%s). Não compro.", "That car is trouble (%s). I'm not buying."), mt) end
    local lvl = wantedLevel()
    if lvl >= CONFIG.FENCE_REFUSE_LEVEL then
        return nil, string.format(T("Você está sendo procurado (nível %d). Volte quando esfriar.", "You're wanted (level %d). Come back when things cool down."), lvl)
    end
    local base = baseOf(modelId)
    local origin = vehicleOrigin(v)
    local value
    if isWreck(v) then
        value = base * CONFIG.FENCE_WRECK_FRACTION
    else
        local frac = origin == "bought" and CONFIG.FENCE_BOUGHT_FRACTION or CONFIG.FENCE_STOLEN_FRACTION
        value = base * frac * (0.25 + 0.75 * healthOf(v))
    end
    local wm = CONFIG.FENCE_WANTED_MULT[lvl]
    if lvl > 0 and wm then value = value * wm end
    return math.max(1, math.floor(value * CONFIG.PRICE_MULT + 0.5)), nil, { origin = origin, wanted = lvl, model = modelId }
end

---------------------------------------------------------------------------
-- NPC do Pasquale: spawner do jogo, parado no posto, idle; readotado/limpo na recarga.
---------------------------------------------------------------------------
local function unwrap(e)
    local a = e
    if type(e) == "userdata" and e.get then pcall(function() a = e:get() end) end
    if valid(a) then return a end
    return nil
end

-- Solta a instância do spawner e destrói o spawner (bAutoDestroy levaria o ator junto).
local function releaseSpawner(sp)
    if not valid(sp) then return end
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if valid(comp) then
        pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        local inst = nil
        pcall(function() inst = comp:GetSpawnedActorInstance() end)
        if valid(inst) then pcall(function() comp:RemoveSpawnedActorInstance(inst) end) end
        local left = 0
        pcall(function()
            local arr = comp.SpawnedActorInstances
            for i = 1, #arr do local e = arr[i]; if e ~= nil and valid(e) then left = left + 1 end end
        end)
        if left > 0 then log("spawner do NPC ainda com instância ligada: mantido"); return end
    end
    pcall(function() sp:K2_DestroyActor() end)
end

local function npcMesh(npc)
    -- ACharacter.Mesh é UPROPERTY; GetMesh() é inline C++ e não existe como UFunction no UE4SS.
    local m = nil
    pcall(function() m = npc.Mesh end)
    if valid(m) then return m end
    return nil
end

local function npcAnim(npc)
    local m = npcMesh(npc)
    if not m then return nil end
    local ai = nil
    pcall(function() ai = m:GetAnimInstance() end)
    if valid(ai) then return ai end
    return nil
end

-- UE 5.4: USkeletalMeshComponent:GetAnimationMode() é void no SDK (Engine.hpp:22722); o valor
-- está na propriedade AnimationMode. Lê só se for número (senão nil).
local function animMode(mesh)
    if not valid(mesh) then return nil end
    local ok, v = pcall(function() return mesh.AnimationMode end)
    if ok and type(v) == "number" then return v end
    return nil
end

-- SetAnimationMode exige 2 parâmetros (modo, bForceInitAnimScriptInstance). Sem modo lido,
-- volta para ABP (0) em vez de deixar a malha presa na sequência de inspeção.
local function setAnimMode(mesh, mode)
    if not valid(mesh) then return false end
    local m = type(mode) == "number" and mode or 0
    return pcall(function() mesh:SetAnimationMode(m, false) end)
end

local function playMontage(npc, montage)
    local ai = npcAnim(npc)
    if not (ai and montage) then return false end
    -- Montage_Play(Montage, PlayRate, ReturnValueType=MontageLength(0), StartTime, bStopAllMontages)
    local ok, r = pcall(function() return ai:Montage_Play(montage, 1.0, 0, 0.0, false) end)
    if not ok then log("Montage_Play falhou: " .. tostring(r)); return false end
    if r == true then return true end
    return type(r) == "number" and r > 0
end

local function montagePlaying(npc, montage)
    local ai = npcAnim(npc)
    if not (ai and montage) then return false end
    local ok, r = pcall(function() return ai:Montage_IsPlaying(montage) end)
    return ok and r == true
end

local function stopMontage(npc, montage)
    local ai = npcAnim(npc)
    if ai and montage then pcall(function() ai:Montage_Stop(0.25, montage) end) end
end

-- Sequence na malha (independe do slot do AnimBP, como o combate a civis faz com as AS).
local function playSequence(npc, seq, loop)
    local m = npcMesh(npc)
    if not (m and seq) then return false end
    local ok = pcall(function() m:PlayAnimation(seq, loop == true) end)
    if not ok then log("PlayAnimation falhou: " .. tostring(seq)); return false end
    return true
end

local npcValid -- definido abaixo; restoreAnimMode o usa no fechamento

local function restoreAnimMode(s)
    local npc = npcValid and npcValid() or nil
    if not npc then return end
    local m = npcMesh(npc)
    if m then
        -- prev pode não ter sido lido (propriedade ausente): volta para ABP (0), nunca deixa a
        -- malha presa na pose da sequência de inspeção.
        setAnimMode(m, s and s.meshPrevMode or 0)
    end
end

-- Para a IA sem matar o idle: pausa o cérebro do controller e zera o movimento.
local function freezeNpc(npc)
    if not valid(npc) then return end
    local ctrl = nil
    pcall(function() ctrl = npc:GetController() end)
    if not valid(ctrl) then return end
    pcall(function() ctrl:StopMovement() end)
    pcall(function() ctrl:AddBrainPauseTag(FName("MafiaEconomyFenceIdle"), npc, false) end)
    pcall(function() ctrl:ClearPawnDesiredLocation() end)
end

npcValid = function()
    local n = S.npc
    if not n then return nil end
    if valid(n.obj) and addrOf(n.obj) == n.addr and nameOf(n.obj) == n.name then return n.obj end
    S.npc = nil
    return nil
end

local function adoptNpc(inst, sp)
    local l, sl = nil, nil
    pcall(function() l = inst:K2_GetActorLocation() end)
    pcall(function() sl = sp:K2_GetActorLocation() end)
    addTag(inst, CONFIG.NPC_TAG)
    local shop = fenceShop()
    local yaw = shop and shop.rot and shop.rot.Yaw or 0
    S.npc = {
        obj = inst, addr = addrOf(inst), name = nameOf(inst),
        -- provisório = posição do spawner; refinado para onde o NPC assentou (se não houver venda)
        home = sl and { X = sl.X, Y = sl.Y, Z = sl.Z } or (l and { X = l.X, Y = l.Y, Z = l.Z } or nil),
        homeSet = false, adoptAt = os.clock(),
        yaw = yaw, idleAt = 0, idleTries = 0, idleOkay = false, idleFail = false, idleAsset = nil,
        spawner = { obj = sp, addr = addrOf(sp), name = nameOf(sp) },
    }
    S.npcJob = nil
    S.npcFailAt = nil
    freezeNpc(inst)
    local m = gameAsset(CONFIG.NPC_IDLE_MONTAGE)
    if m then
        S.npc.idleAsset = m
        if playMontage(inst, m) then S.npc.idleOkay = true end
    end
    log("NPC do desmanche pronto: " .. tostring(S.npc.name))
end

-- Avança para o próximo candidato (offset, depois classe) do NPC.
local function advanceNpcTry()
    local t = S.npcTry
    if t.off < #CONFIG.NPC_SPAWN_OFFSETS then
        t.off = t.off + 1
    else
        t.off = 1
        t.cls = t.cls + 1
    end
end

local function startNpcSpawn(shop)
    local t = S.npcTry
    local clsPath = CONFIG.NPC_SPAWNERS[t.cls]
    if not clsPath then
        if not S.npcFailAt or os.clock() - S.npcFailAt > 60 then
            log("NPC do desmanche: nenhum spawner produziu instância")
            S.npcFailAt = os.clock()
        end
        S.npcTry = { cls = 1, off = 1 }
        return
    end
    local cls = gameAsset(clsPath)
    if not cls then
        -- asset ausente: não adianta tentar os outros offsets com a mesma classe
        S.npcTry = { cls = t.cls + 1, off = 1 }
        return
    end
    local w = getWorld()
    if not w then return end
    local off = CONFIG.NPC_SPAWN_OFFSETS[t.off] or { 0, 0 }
    local loc = { X = shop.loc.X + off[1], Y = shop.loc.Y + off[2], Z = shop.loc.Z + CONFIG.NPC_SPAWN_Z_OFFSET }
    local rot = shop.rot or { Pitch = 0, Yaw = 0, Roll = 0 }
    local ok, sp = pcall(function() return w:SpawnActor(cls, loc, rot) end)
    if not ok or not valid(sp) then
        log("NPC: spawner não criado (" .. tostring(sp) .. ")")
        advanceNpcTry()
        return
    end
    addTag(sp, CONFIG.NPC_SPAWNER_TAG)
    local comp = nil
    pcall(function() comp = sp.ActorSpawner end)
    if valid(comp) and not comp.bAutoSpawn then pcall(function() comp:SpawnAsynchronous() end) end
    S.npcJob = { spawner = { obj = sp, addr = addrOf(sp), name = nameOf(sp) }, startedAt = os.clock() }
end

local function pollNpcJob()
    local job = S.npcJob
    if not job then return end
    local sp = job.spawner.obj
    if valid(sp) and addrOf(sp) == job.spawner.addr and nameOf(sp) == job.spawner.name then
        local comp = nil
        pcall(function() comp = sp.ActorSpawner end)
        local inst = nil
        if valid(comp) then pcall(function() inst = comp:GetSpawnedActorInstance() end) end
        if valid(inst) then adoptNpc(inst, sp); return end
    else
        S.npcJob = nil
        advanceNpcTry()
        return
    end
    if os.clock() - job.startedAt > CONFIG.NPC_SPAWN_TIMEOUT_S then
        try("spawner do NPC", releaseSpawner, sp)
        S.npcJob = nil
        advanceNpcTry()
    end
end

local function despawnNpc(reason)
    local n = S.npc
    S.npc = nil
    if n then
        local npc = n.obj
        local sp = n.spawner and n.spawner.obj or nil
        local spOk = sp and valid(sp) and n.spawner and addrOf(sp) == n.spawner.addr
        if spOk then
            local comp = nil
            pcall(function() comp = sp.ActorSpawner end)
            if valid(comp) and valid(npc) then pcall(function() comp:RemoveSpawnedActorInstance(npc) end) end
        end
        if valid(npc) then pcall(function() npc:K2_DestroyActor() end) end
        if spOk then pcall(function() sp:K2_DestroyActor() end) end
    end
    local job = S.npcJob
    S.npcJob = nil
    if job and valid(job.spawner.obj) and addrOf(job.spawner.obj) == job.spawner.addr then
        try("spawner do NPC", releaseSpawner, job.spawner.obj)
    end
    if reason then log("NPC do desmanche removido (" .. reason .. ")") end
end

-- Mantém o NPC no posto (se a IA andar) e o idle tocando.
local function keepNpc()
    local n = S.npc
    if not n then return end
    local npc = npcValid()
    if not npc then return end
    local now = os.clock()
    if not n.homeSet then
        if now - n.adoptAt < 1.5 then return end
        -- durante uma venda o NPC está ao lado do carro: não use essa posição como casa
        if not S.sale then
            local l = nil
            pcall(function() l = npc:K2_GetActorLocation() end)
            if l then n.home = { X = l.X, Y = l.Y, Z = l.Z } end
        end
        n.homeSet = true
        return
    end
    if S.sale then return end
    local l = nil
    pcall(function() l = npc:K2_GetActorLocation() end)
    if l and n.home and dist2D(l, n.home) > CONFIG.NPC_RETURN_DIST_M * 100 then
        pcall(function() npc:K2_TeleportTo({ X = n.home.X, Y = n.home.Y, Z = n.home.Z + 5 },
            { Pitch = 0, Yaw = n.yaw, Roll = 0 }) end)
    end
    if n.idleAsset and not n.idleFail and not n.idleOkay then
        local ai = npcAnim(npc)
        if ai and not montagePlaying(npc, n.idleAsset) and now - (n.idleAt or 0) > 1.0 then
            n.idleAt = now
            n.idleTries = (n.idleTries or 0) + 1
            if playMontage(npc, n.idleAsset) then
                n.idleOkay = true
            elseif n.idleTries >= 6 then
                n.idleFail = true
                log("idle não tocou no NPC (slot/ABP); fica o idle natural")
            end
        end
    end
end

-- Limpeza única por carga: NPC/spawners de um estado anterior e carros presos em inspeção.
local function cleanupTaggedActors()
    local gs, w = statics(), getWorld()
    if not (gs and w) then return end
    local function destroyTag(tag)
        local out = {}
        if pcall(function() gs:GetAllActorsWithTag(w, FName(tag), out) end) then
            for _, e in ipairs(out) do
                local a = unwrap(e)
                if a then pcall(function() a:K2_DestroyActor() end) end
            end
        end
    end
    destroyTag(CONFIG.NPC_SPAWNER_TAG)
    destroyTag(CONFIG.NPC_TAG)
    local vcls = native(P.vehicle)
    if vcls then
        local out = {}
        if pcall(function() gs:GetAllActorsOfClass(w, vcls, out) end) then
            for _, e in ipairs(out) do
                local a = unwrap(e)
                if a and hasTag(a, CONFIG.INSPECT_TAG) then
                    pcall(function() a:BlockAllPlayerInteractions(false) end)
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Venda com inspeção do Pasquale (sem painel: E vende direto)
---------------------------------------------------------------------------
local function carValid(c)
    return c and valid(c.obj) and addrOf(c.obj) == c.addr and nameOf(c.obj) == c.name
end

local function returnNpcAfterSale(s)
    local npc = npcValid()
    if not npc then return end
    local n = S.npc
    if s and s.montage then stopMontage(npc, s.montage) end
    restoreAnimMode(s)
    if n and n.home and n.homeSet then
        pcall(function() npc:K2_TeleportTo({ X = n.home.X, Y = n.home.Y, Z = n.home.Z + 5 },
            { Pitch = 0, Yaw = n.yaw, Roll = 0 }) end)
    end
    freezeNpc(npc)
    if n then
        n.idleAt = 0
        n.idleOkay = false
        n.idleFail = false
        n.idleTries = 0
    end
end

local function playFidget(s, npc)
    local paths = CONFIG.NPC_INSPECT_FIDGETS
    local i = ((s.fidgetIndex or 0) % #paths) + 1
    s.fidgetIndex = i
    local m = gameAsset(paths[i])
    if m and playMontage(npc, m) then
        s.montage = m
        s.phase = "fidget"
        s.phaseAt = os.clock()
        return true
    end
    return false
end

local function playFidgetSequence(s, npc)
    local paths = CONFIG.NPC_INSPECT_FIDGET_SEQS
    local i = ((s.fidgetIndex or 0) % #paths) + 1
    s.fidgetIndex = i
    local seq = gameAsset(paths[i])
    if seq and playSequence(npc, seq, true) then return true end
    return false
end

local function playInspection(s)
    local npc = npcValid()
    local car = s.car and s.car.obj
    if not (npc and car and carValid(s.car)) then
        s.phase = "fallback"; s.phaseAt = os.clock(); return
    end
    local l, r = nil, nil
    pcall(function() l = car:K2_GetActorLocation() end)
    pcall(function() r = car:K2_GetActorRotation() end)
    if l then
        local yaw = math.rad(r and r.Yaw or 0)
        local px = l.X - math.sin(yaw) * CONFIG.NPC_INSPECT_SIDE_CM
        local py = l.Y + math.cos(yaw) * CONFIG.NPC_INSPECT_SIDE_CM
        local pz = l.Z + 5
        local face = yawTo({ X = px, Y = py, Z = pz }, l)
        pcall(function()
            npc:K2_TeleportTo({ X = px, Y = py, Z = pz }, { Pitch = 0, Yaw = face, Roll = 0 })
        end)
    end
    -- 1) sequence na malha (mais robusta: não depende do slot do AnimBP)
    local mesh = npcMesh(npc)
    if mesh then s.meshPrevMode = animMode(mesh) end
    local seq = gameAsset(CONFIG.NPC_INSPECT_ENTRY_SEQ)
    if seq and playSequence(npc, seq, false) then
        local len = 0
        pcall(function() len = seq:GetPlayLength() end)
        if type(len) ~= "number" or len <= 0 then len = 2.5 end
        s.mode = "seq"
        s.phase = "seq_entry"
        s.phaseAt = os.clock()
        s.seqEntryUntil = os.clock() + len
        s.seqCompleteAt = os.clock() + len + CONFIG.NPC_INSPECT_HOLD_S
        return
    end
    local rseq = gameAsset(CONFIG.NPC_INSPECT_REPAIR_SEQ)
    if rseq and playSequence(npc, rseq, false) then
        local len = 0
        pcall(function() len = rseq:GetPlayLength() end)
        if type(len) ~= "number" or len <= 0 then len = 3 end
        s.mode = "seq"
        s.phase = "seq_hold"
        s.phaseAt = os.clock()
        s.seqCompleteAt = os.clock() + len
        return
    end
    -- 2) montagem no AnimInstance
    local m = gameAsset(CONFIG.NPC_INSPECT_ENTRY)
    if m and playMontage(npc, m) then
        s.montage = m
        s.phase = "entry"
        s.phaseAt = os.clock()
        return
    end
    local fb = gameAsset(CONFIG.NPC_INSPECT_FALLBACK)
    if fb and playMontage(npc, fb) then
        s.montage = fb
        s.phase = "fidget"
        s.phaseAt = os.clock()
        return
    end
    log("inspeção sem animação (sequences e montagens não tocaram); usando o tempo mínimo")
    s.phase = "fallback"
    s.phaseAt = os.clock()
end

local function startSale(shop, v)
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    if S.sale then return false, T("Uma venda já está em andamento.", "A sale is already in progress.") end
    if playerVehicle(pawn) then return false, T("Saia do carro primeiro.", "Get out of the car first.") end
    local last = S.fenceAt[shop.id]
    if last and os.clock() - last < CONFIG.FENCE_COOLDOWN_S then
        return false, string.format(T("Já comprei um agora. Volte em %d s.", "I just bought one. Come back in %d s."),
            math.ceil(CONFIG.FENCE_COOLDOWN_S - (os.clock() - last)))
    end
    if occupants(v) > 0 then return false, T("Tem gente dentro do carro.", "There's someone in the car.") end
    local offer, why, info = fenceOffer(v)
    if not offer then return false, why end
    local name = vehicleName(v)
    local loc = nil
    pcall(function() loc = v:K2_GetActorLocation() end)
    local rec = { model = info.model, name = name, origin = info.origin, health = healthOf(v) }
    addTag(v, CONFIG.INSPECT_TAG)
    pcall(function() v:BlockAllPlayerInteractions(true) end)
    local now = os.clock()
    S.sale = {
        shop = shop, car = { obj = v, addr = addrOf(v), name = nameOf(v) },
        offer = offer, name = name, info = info, rec = rec, loc = loc,
        startedAt = now, deadline = now + CONFIG.INSPECT_TIMEOUT_S, minUntil = now + CONFIG.INSPECT_MIN_S,
        phase = "start", phaseAt = now, montage = nil, fidgetIndex = 0,
    }
    showToast(string.format(T("Pasquale vai inspecionar: %s por %s", "Pasquale will inspect: %s for %s"), name, fmtMoney(offer)), 3)
    playInspection(S.sale)
    return true
end

-- Pagamento e desmanche no FIM da inspeção (carro travado durante ela).
local function completeSale()
    local s = S.sale
    if not s then return end
    S.sale = nil
    local car = s.car
    local okCar = carValid(car)
    if okCar then
        pcall(function() car.obj:BlockAllPlayerInteractions(false) end)
        pcall(function()
            local tr = rawget(_G, "MafiaTraffic")
            if type(tr) == "table" and type(tr.IsTrafficVehicle) == "function"
                and type(tr.ReleaseVehicle) == "function" and tr.IsTrafficVehicle(car.obj) then
                tr.ReleaseVehicle(car.obj)
            end
        end)
        local okDel = pcall(function() car.obj:K2_DestroyActor() end)
        if not okDel then
            log("falhou ao desmanchar: " .. tostring(s.name))
            showToast(T("Falhou ao desmanchar o carro.", "Failed to strip the car."), 3)
        else
            addMoney(s.offer)
            S.fenceAt[s.shop.id] = os.clock()
            if S.lastVeh and S.lastVeh.obj == car.obj then S.lastVeh = nil end
            log(string.format("vendido: %s (%s, procurado %d) por %d no %s", s.name, s.info.origin,
                s.info.wanted, s.offer, s.shop.id))
            emit("vehicle_sold", {
                id = nil, record = s.rec, model = s.info.model, name = s.name, origin = s.info.origin,
                price = s.offer, shop = s.shop.id, location = s.loc,
                wanted = s.info.wanted, suspicious = s.info.wanted > 0,
            })
            showToast(string.format(T("%s desmanchado. +%s", "%s stripped. +%s"), s.name, fmtMoney(s.offer)), 4)
        end
    else
        showToast(T("O carro sumiu. Venda cancelada.", "The car is gone. Sale cancelled."), 3)
    end
    returnNpcAfterSale(s)
end

-- reason vai para o log (português); notify, se for texto, é o motivo mostrado na tela.
local function cancelSale(reason, notify)
    local s = S.sale
    if not s then return end
    S.sale = nil
    if carValid(s.car) then pcall(function() s.car.obj:BlockAllPlayerInteractions(false) end) end
    returnNpcAfterSale(s)
    log("venda cancelada: " .. tostring(reason))
    if notify then
        local shown = type(notify) == "string" and notify or tostring(reason)
        showToast(string.format(T("Venda cancelada: %s", "Sale cancelled: %s"), shown), 3)
    end
end

local function updateSale()
    local s = S.sale
    if not s then return end
    local now = os.clock()
    if not carValid(s.car) then cancelSale("o carro sumiu", false); return end
    if s.phase == "seq_entry" then
        if now >= s.seqEntryUntil then
            local npc = npcValid()
            if not (npc and playFidgetSequence(s, npc)) then
                -- segue sem fidget; o entry já foi visto
            end
            s.phase = "seq_hold"
            s.phaseAt = now
        end
    elseif s.phase == "seq_hold" then
        if now >= (s.seqCompleteAt or s.minUntil) then completeSale(); return end
    elseif (s.phase == "entry" or s.phase == "fidget") and now - s.phaseAt > 0.6 then
        local npc = npcValid()
        if not s.montage or not montagePlaying(npc, s.montage) then
            if s.phase == "entry" then
                if not (npc and playFidget(s, npc)) then
                    s.phase = "fallback"; s.phaseAt = now
                end
            else
                completeSale()
                return
            end
        end
    end
    if now >= s.deadline then completeSale(); return end
    if s.phase == "fallback" and now >= s.minUntil then completeSale(); return end
end

---------------------------------------------------------------------------
-- E no desmanche: venda direta (sem menu)
---------------------------------------------------------------------------
local function interactAt(shop, opts)
    opts = opts or {}
    local pawn = getPlayer()
    if not pawn then return false, "sem jogador" end
    if isPaused() then return false, "jogo pausado" end
    if not opts.force then
        if not isActive(pawn) then return false, "inativo" end
        if cinematicPlaying(pawn) then return false, "cinemática" end
    end
    if S.sale then
        showToast(T("Pasquale está ocupado com outro carro.", "Pasquale is busy with another car."), 3)
        return false, "venda em andamento"
    end
    if playerVehicle(pawn) then
        showToast(T("Saia do carro para vender.", "Get out of the car to sell it."), 3)
        return false, "no carro"
    end
    local v, why = vehicleAtShop(shop, pawn)
    if not v then
        showToast(why or T("Traga um carro até aqui.", "Bring a car over here."), 3)
        return false, "sem carro"
    end
    local ok, err = startSale(shop, v)
    if not ok then
        showToast(tostring(err or T("Não deu para vender.", "Couldn't sell it.")), 3)
        return false, err
    end
    return true
end

local function onKey(name)
    if name == "e" then
        -- O contato de Entregas do MafiaJobs fica ao lado do Pasquale: com o jogador a pé junto
        -- dele (e sem carro vazio perto), o E é do contato, não do desmanche.
        local jobs = rawget(_G, "MafiaJobs")
        if type(jobs) == "table" and type(jobs.ClaimsInteract) == "function" then
            local okc, claimed = pcall(jobs.ClaimsInteract)
            if okc and claimed then return end
        end
        -- MafiaEvents: com o aviso de um evento de rua na tela, o E é do evento.
        local ev = rawget(_G, "MafiaEvents")
        if type(ev) == "table" and type(ev.ClaimsInteract) == "function" then
            local oke, evClaimed = pcall(ev.ClaimsInteract)
            if oke and evClaimed then return end
        end
        local pawn = getPlayer()
        if not pawn or not isActive(pawn) then return end
        local ok, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
        if not ok or not ploc then return end
        local shop = nearestShop(ploc)
        if not shop then return end
        -- O E do roubo de carro tem prioridade quando o jogador a pé mira um carro perto.
        if not playerVehicle(pawn) then
            local ct = rawget(_G, "CARTHEFT")
            if type(ct) == "table" and type(ct.findNearestVehicle) == "function" then
                local okf, veh = pcall(ct.findNearestVehicle, pawn, true)
                if okf and veh ~= nil and valid(veh) then return end
            end
        end
        local okI, why = interactAt(shop)
        if not okI and why then log("desmanche não abriu: " .. tostring(why)) end
        return
    end
end

---------------------------------------------------------------------------
-- Tick
---------------------------------------------------------------------------
local function tick()
    local w = getWorld()
    local waddr = w and addrOf(w) or nil
    if waddr ~= S.worldAddr then
        -- troca de mundo: esquece widgets e referências sem tocar neles
        S.worldAddr = waddr
        S.hud, S.lastVeh = {}, nil
        S.sale, S.npc, S.npcJob = nil, nil, nil
        S.npcCleanupPending = true
    end
    local pawn = getPlayer()
    if not (w and pawn) then return end
    if S.npcCleanupPending then S.npcCleanupPending = false; try("limpeza do NPC", cleanupTaggedActors) end
    if isPaused() then
        if S.sale and not S.sale.pausedAt then S.sale.pausedAt = os.clock() end
        return
    end
    -- pausa longa não consome a inspeção
    if S.sale and S.sale.pausedAt then
        local dt = os.clock() - S.sale.pausedAt
        S.sale.pausedAt = nil
        S.sale.startedAt = S.sale.startedAt + dt
        S.sale.deadline = S.sale.deadline + dt
        S.sale.minUntil = S.sale.minUntil + dt
        S.sale.seqEntryUntil = S.sale.seqEntryUntil and (S.sale.seqEntryUntil + dt) or nil
        S.sale.seqCompleteAt = S.sale.seqCompleteAt and (S.sale.seqCompleteAt + dt) or nil
        S.sale.phaseAt = S.sale.phaseAt + dt
    end
    local active = isActive(pawn)
    local okL, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not okL or not ploc then return end
    local veh = playerVehicle(pawn)
    if veh then rememberVehicle(veh) end

    if S.sale then
        if not active then cancelSale("inativo", T("inativo", "inactive")) else try("venda", updateSale) end
    end

    -- NPC do Pasquale: só no Free Ride, sem cinemática, perto do posto.
    local shop = fenceShop()
    local freeRide = inFreeRide(pawn)
    local npcAllowed = S.enabled and freeRide and not cinematicPlaying(pawn)
    if shop and npcAllowed and (S.sale ~= nil or dist2D(ploc, shop.loc) <= CONFIG.NPC_SPAWN_RANGE_M * 100) then
        if S.npc or S.npcJob then
            try("NPC", function() pollNpcJob(); keepNpc() end)
        elseif not S.npcFailAt or os.clock() - S.npcFailAt > 60 then
            try("NPC", startNpcSpawn, shop)
        end
    elseif S.npc or S.npcJob then
        despawnNpc(npcAllowed and "longe" or (freeRide and "inativo" or "missão/cinemática"))
    end

    -- aviso curto some sozinho
    if S.toastUntil and os.clock() >= S.toastUntil then hideToast() end
end

---------------------------------------------------------------------------
-- Recarga, teclas, loop, menu, API
---------------------------------------------------------------------------
do -- recarga por dofile: fecha o aviso e esquece o estado de UI anterior
    if hudAlive() then destroyHud() else S.hud = {} end
    S.hudFailAt = nil
    S.toastUntil = nil
    S.sale, S.npc, S.npcJob = nil, nil, nil
    S.npcCleanupPending = true
end

_G.MAFIAECO_DISPATCH = { key = function(name) try("tecla " .. name, onKey, name) end }

if not rawget(_G, "MAFIAECO_TEST_MODE") then
    if not rawget(_G, "MAFIAECO_keysRegistered") then
        _G.MAFIAECO_keysRegistered = true
        local function bind(key, name)
            RegisterKeyBind(key, function()
                ExecuteInGameThread(function()
                    local d = rawget(_G, "MAFIAECO_DISPATCH")
                    if type(d) == "table" and type(d.key) == "function" then d.key(name) end
                end)
            end)
        end
        bind(Key.E, "e")
    end

    if rawget(_G, "MAFIAECO_loop") then pcall(CancelDelayedAction, _G.MAFIAECO_loop) end
    local gen = {}
    _G.MAFIAECO_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
        if _G.MAFIAECO_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        try("tick", tick)
        return false
    end)
    _G.MAFIAECO_loop = handle
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        if S.sale then cancelSale("desligado", false) end
        if S.npc or S.npcJob then despawnNpc("desligado") end
        hideToast()
        destroyHud()
    end
    log(S.enabled and "ligado" or "desligado")
end

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        local labels = {}
        for _, x in ipairs(CONFIG.PRICE_MULT_VALUES) do
            local n = tostring(x)
            labels[x] = "x" .. T((n:gsub("%.", ",")), n)
        end
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Economia (desmanche)", "Economy (chop shop)"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                { id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                  get = function() return CONFIG.ACTIVE_IN_MISSIONS == true end,
                  set = function(v) CONFIG.ACTIVE_IN_MISSIONS = v == true end },
                { id = "price_mult", name = T("Preços", "Prices"), kind = "choice", values = CONFIG.PRICE_MULT_VALUES, labels = labels,
                  get = function() return CONFIG.PRICE_MULT end,
                  set = function(v) if type(v) == "number" then CONFIG.PRICE_MULT = v end end },
            },
        })
    end
end

_G.MafiaEconomy = {
    State = S, Config = CONFIG, Shops = SHOPS, Catalog = CATALOG,
    GetMoney = getMoney,
    AddMoney = addMoney,
    TrySpend = trySpend,
    PriceOf = function(modelId) return price((baseOf(modelId))) end,
    FenceOffer = function(v) if valid(v) then return fenceOffer(v) end return nil, "inválido" end,
    Interact = function(id, force)
        local s = id and shopById(id) or fenceShop()
        if not s then return false, "loja desconhecida" end
        return interactAt(s, { force = force })
    end,
    Sell = function(v, shopId)
        local s = shopId and shopById(shopId) or fenceShop()
        if not (s and valid(v)) then return false, "loja/carro" end
        return startSale(s, v)
    end,
    Tick = function() try("tick", tick) end,
    Debug = {
        -- Loja temporária no lugar do jogador (só para teste; some na recarga do estado Lua).
        AddShopHere = function(kind, spawns, at)
            local pawn = getPlayer()
            if not pawn then return nil end
            local l = at or pawn:K2_GetActorLocation()
            local s = { id = "test_" .. kind, kind = kind, name = "Teste " .. kind, loc = { X = l.X, Y = l.Y, Z = l.Z }, spawns = spawns, temp = true }
            for i, t in ipairs(S.tempShops) do if t.id == s.id then table.remove(S.tempShops, i) break end end
            S.tempShops[#S.tempShops + 1] = s
            return s
        end,
        ClearTempShops = function() S.tempShops = {} end,
        SetLastVehicle = function(v) if valid(v) then S.lastVeh = nil; rememberVehicle(v) end end,
        PlayerVehicle = function() local p = getPlayer(); return p and playerVehicle(p) or nil end,
        Npc = function() return S.npc and S.npc.obj or nil end,
        MeshInfo = function()
            local npc = npcValid()
            if not npc then return "sem NPC" end
            local m = npcMesh(npc)
            local ai = npcAnim(npc)
            local out = { "npc=" .. tostring(nameOf(npc)),
                "class=" .. tostring(npc:GetClass():GetFName():ToString()),
                "mesh=" .. tostring(valid(m)), "ai=" .. tostring(valid(ai)) }
            if valid(m) then
                local sk = nil
                pcall(function() sk = m.SkeletalMesh end)
                if valid(sk) then out[#out + 1] = "skel=" .. tostring(sk:GetFName():ToString()) end
                out[#out + 1] = "mode=" .. tostring(animMode(m))
            end
            if valid(ai) then
                local cm = nil
                pcall(function() cm = ai:GetCurrentActiveMontage() end)
                out[#out + 1] = "montage=" .. tostring(valid(cm) and cm:GetFName():ToString() or "nil")
            end
            return table.concat(out, " | ")
        end,
        AnimTest = function(kind)
            local npc = npcValid()
            if not npc then return "sem NPC" end
            if kind == "seq" or kind == "repair" then
                local path = kind == "seq" and CONFIG.NPC_INSPECT_ENTRY_SEQ or CONFIG.NPC_INSPECT_REPAIR_SEQ
                local seq = gameAsset(path)
                local m = npcMesh(npc)
                if not (seq and m) then return "sem seq/mesh (" .. tostring(seq ~= nil) .. "," .. tostring(m ~= nil) .. ")" end
                local prev = animMode(m)
                local ok, r = pcall(function() m:PlayAnimation(seq, false) end)
                local len = nil
                pcall(function() len = seq:GetPlayLength() end)
                return string.format("%s: ok=%s len=%s prevMode=%s mode=%s (%s)", kind, tostring(ok),
                    tostring(len), tostring(prev), tostring(animMode(m)), tostring(r))
            end
            local mont = gameAsset(CONFIG.NPC_INSPECT_ENTRY)
            local ok = playMontage(npc, mont)
            return "montage ok=" .. tostring(ok) .. " ai=" .. tostring(valid(npcAnim(npc)))
        end,
        SpawnNpc = function() local s = fenceShop(); if s then try("NPC", startNpcSpawn, s) end end,
        DespawnNpc = function() try("NPC", despawnNpc, "debug") end,
        Sale = function()
            local s = S.sale
            if not s then return nil end
            return { phase = s.phase, name = s.name, offer = s.offer, elapsed = os.clock() - s.startedAt }
        end,
    },
}

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12). E no desmanche do Pasquali")
