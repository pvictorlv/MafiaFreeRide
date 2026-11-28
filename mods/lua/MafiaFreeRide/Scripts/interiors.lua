-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaInteriors/Scripts/main.lua. Não editar.
-- MafiaInteriors: abre no Free Ride interiores de missão que o jogo deixa trancados.
--
-- Um interior fica trancado no Free Ride por duas travas (notes/interiors.md):
--   1. Data Layers: a camada *_Locked fica ativa e as do interior (BASE_RDL/Interior/Unlocked)
--      descarregadas. O mod inverte isso pelo UDataLayerSubsystem.
--   2. Portas: cada BP_Door_C tem IsUsableForPlayer=false. O mod chama as funções do próprio
--      blueprint, SetDoorUsableForPlayer(true) + EnableInteraction(), e o E nativo funciona.
-- Verificado ao vivo em 2026-11-27 (build 24975580): o usuário entrou no Town Hall, no Galante Bar e
-- no Lodge; nos outros 6 a ponte confirmou que todas as portas do prédio ficaram com E.
-- Também realça as luzes de dentro e põe grupos de civis (WISOs) nos interiores com luz.
--
-- Só age no Free Ride fora de job/desafio (o desafio stealth do Town Hall usa o prédio). Ao sair
-- do Free Ride, ao desligar o módulo ou um interior, devolve as camadas e as portas que ele
-- mesmo mudou ao estado anterior, sem desfazer o que o jogo mudou depois.
--
-- Liga/desliga e um item por interior no menu F12 (config.ini, seção "interiors").
-- Os interiores são dados: para acrescentar um, inclua uma entrada em INTERIORS.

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
    MODULE_ID = "interiors",
    TICK_MS = 3000,
    FREE_RIDE_TAG = "FreeRide",          -- Progression.Mode.FreeRide (verificado no MafiaWorld)
    DOOR_CLASS = "/Game/Nero/Items/BP_Door.BP_Door_C",
    NEAR_CM = 30000,                     -- portas só são varridas a menos de 300 m do interior
    -- Varredura de portas: cada porta lida vira uma chamada que devolve struct (posição). O crash
    -- de 2026-11-27 15:41 foi nesse caminho (convert_struct_to_lua_table num loop do game thread),
    -- então a varredura é espaçada e filtrada pelo nome da classe antes de ler qualquer posição.
    DOOR_SCAN_SEC = 15,
    -- Realce das luzes de dentro. Medido no Galante Bar (2026-11-27): com o estado de luz CH11 todas
    -- as luzes ficam Active, mas o teto está com Intensity 0.2 (e o Core em 0), as de mesa com 0.1,
    -- e as de parede são spots de 0.8-1.3 apontados para um lado. Sem o preenchimento da missão o
    -- bar fica meio escuro. O mod multiplica a intensidade, aplica um piso e aumenta o alcance;
    -- devolve os valores originais quando o interior fecha.
    LIGHT_CLASS = "/Game/Nero/Lighting/BP/BP_Light.BP_Light_C",   -- base de todos os BP_Light_*
    LIGHT_BOOST = true,
    LIGHT_SKIP = { "streetlamp", "exterior" },  -- trechos do nome da classe (minúsculas) que não realça
    LIGHT_MULT = 3.0,
    LIGHT_KEY_MIN = 3.0,                 -- piso da luz principal (Key)
    LIGHT_CORE_MIN = 1.0,                -- piso da luz de núcleo (Core)
    LIGHT_ATT_MULT = 1.5,                -- alcance (AttenuationRadius)
    -- Gente dentro. Um WISO "em pé conversando" criado num ponto do interior traz os próprios
    -- civis e os leva junto quando é destruído (verificado no Galante Bar em 2026-11-27). Os
    -- pontos vêm das luzes de teto do interior; a altura do chão vem das portas do prédio.
    NPC_ENABLED = true,
    NPC_GROUPS = 3,                      -- WISOs por interior
    NPC_MIN_SPACING_CM = 350,            -- distância mínima entre dois grupos
    NPC_TAG = "MafiaInteriors",
    -- Interiores sem luz (Citrus Farm, Tonnara, Tannery): os volumes de áudio de sala do jogo
    -- ficam dentro dos cômodos e servem de ponto (medido em 2026-11-27).
    ROOM_CLASS = "/Script/H13Audio.H13SpatialAudioVolume",
    NPC_WISO_CLASSES = {
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/UniversalWIs/BP_WISOStandTalkingDuoFem.BP_WISOStandTalkingDuoFem_C",
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/ConversationSetUps/Trio/TrioMixed/BP_WISOStandTalkingTrioMix_v1.BP_WISOStandTalkingTrioMix_v1_C",
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/UniversalWIs/BP_WISOStandSideTalking_MaleFem_V1.BP_WISOStandSideTalking_MaleFem_V1_C",
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/UniversalWIs/BP_WISOStandingPipeSmoking.BP_WISOStandingPipeSmoking_C",
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/UniversalWIs/BP_WISOStandSideTalkingDuo_V3.BP_WISOStandSideTalkingDuo_V3_C",
        "/Game/Nero/WorldInteractionsLibrary/SharedWIs/UniversalWIs/BP_WISOStandTalkSoloFem.BP_WISOStandTalkSoloFem_C",
    },
    -- Tripwire de diagnóstico: loga módulo/ator/endereço imediatamente antes de cada leitura de
    -- struct (K2_GetActorLocation). Ligar só para investigar um dump; desligado não loga nada.
    DEBUG = false,
}

-- off    = camadas que ficam ativas no Free Ride e trancam o interior (vão para Unloaded)
-- on     = camadas do interior, descarregadas no Free Ride (vão para Activated)
-- doors  = área cujas portas BP_Door_C são liberadas (centro e raio em cm, plano XY)
-- doorClass = prefixos do nome da classe das portas do prédio (sem maiúsculas/minúsculas); só
--          essas têm a posição lida (dumps/interior_door_cells.txt)
-- name/nameEn = nome no menu F12 (name também nos logs, sempre em português)
-- lights = nomes de BP_LocationState_Lights_C (sempre carregados) que acendem o interior
-- As receitas copiam os estados do próprio jogo: os data assets BPDA_<Local>_<Estado> listam as
-- camadas de cada estado (dumps/interior_location_states_bpda.txt). 'verified' = testado ao vivo.
local INTERIORS = {
    {
        id = "town_hall", name = "Prefeitura (San Celeste)", nameEn = "Town Hall (San Celeste)", verified = true,
        -- BPDA_SanCeleste_TownHall_Locked -> _Unlocked. As luzes de dentro só existem nas camadas
        -- da missão e do desafio stealth (FreeRide_Stealth_Townhall, com guardas): sem luz aqui.
        off = { "State0_SC_TownHall_Interior_Locked", "State_SC_TownHall_Exterior_Locked" },
        on = { "State0_SC_TownHall_Interior_BASE_RDL", "State0_SC_TownHall_Interior_Unlocked",
            "State0_SC_TownHall_Interior_1F_Unlocked", "State_SC_TownHall_Exterior_BASE_RDL",
            "State_SC_TownHall_Exterior_Unlocked" },
        doors = { X = -15500, Y = -47500, radius = 6000 },
        doorClass = { "BP_Door_TownHall" },
    },
    {
        id = "galante_bar", name = "Bar do Galante", nameEn = "Galante Bar", verified = true,
        -- BPDA_GalanteBar_Explore -> camadas do BPDA_GalanteBar_CH11 sem a de capítulo.
        off = { "State_GalanteBar_Locked" },
        on = { "State_GalanteBar_BASE_RDL", "State_GalanteBar_Interior" },
        doors = { X = -46369, Y = 142054, radius = 3000 },
        doorClass = { "BP_Door_GalanteBar" },
        -- Galante_CH11: 10 luzes acesas, todas na camada Interior (o CH07 apaga tudo: nunca usar).
        lights = { "BP_LocationState_Lights_C_UAID_FC5CEE443C66386302_1788178901" },
    },
    {
        id = "lodge", name = "Pavilhão de caça (Lodge)", nameEn = "Hunting Lodge",
        -- BPDA_Lodge_Locked -> BPDA_Lodge_Freeride_Stealth sem State_Lodge_StealthChallenge.
        off = { "State_Lodge_GateClosed" },
        on = { "State_Lodge_GateOpened", "State_Lodge_Interior_BASE_RDL", "State_Lodge_Lighting_Interior",
            "State_Lodge_Props_Interior", "State_Lodge_Props_Exterior", "State_Lodge_Props_Cellar",
            "State_Lodge_Props_CellarEntrance", "State_Lodge_PreExplosion" },
        doors = { X = -85000, Y = -182000, radius = 9000 },   -- PlayerStarts Challenges.DLC1.Stealth.B / cp200
        doorClass = { "BP_Door_Lodge" },
    },
    {
        id = "anchillini_villa", name = "Villa Anchillini", nameEn = "Villa Anchillini",
        off = { "State_AnchilliniVilla_Locked" },              -- BPDA_AnchiliniVilla_Locked -> _Unlocked
        on = { "State_AnchilliniVilla_BASE_RDL", "State_AnchilliniVilla_Lights" },
        doors = { X = -17301, Y = 76835, radius = 7000 },      -- centro medido das 4 portas (2026-11-27)
        doorClass = { "BP_Door_Villa" },
    },
    {
        id = "brothel", name = "Bordel (San Celeste)", nameEn = "Brothel (San Celeste)",
        -- BPDA_SanCeleste_Brothel_Unlocked sem State_Brothel_CH07 (decoração do capítulo 7).
        off = { "State_Brothel_Locked" },
        on = { "State_Brothel_Interior_BASE_RDL" },
        doors = { X = 3549, Y = -38595, radius = 6000 },       -- centro medido das 3 portas (2026-11-27)
        doorClass = { "BP_Door_Brothel" },
    },
    {
        id = "citrus_farm", name = "Fazenda de cítricos", nameEn = "Citrus Farm",
        -- BPDA_CitrusFarm_FreeRide (FreeRide + Locked) -> _Unlocked (BASE_RDL + Main). A camada
        -- FreeRide fica como está (conteúdo do Free Ride); só a trava sai.
        off = { "State_CitrusFarm_Locked" },
        on = { "State_CitrusFarm_BASE_RDL", "State_CitrusFarm_Main" },
        doors = { X = 20358, Y = 20240, radius = 6000 },       -- centro medido das 2 portas (2026-11-27)
        doorClass = { "BP_Door_CitrusFarm" },
    },
    {
        id = "tonnara", name = "Tonnara", nameEn = "Tonnara",
        off = { "State_Tonnara_Blocked" },                     -- BPDA_Tonnara_Blocked -> _CH08
        on = { "State_Tonnara_Unlocked_BASE_RDL" },
        doors = { X = -154315, Y = 53075, radius = 8000 },     -- centro medido das 5 portas (2026-11-27)
        doorClass = { "BP_Door_Tonnara" },
    },
    {
        id = "tannery", name = "Curtume (Fiumansa)", nameEn = "Tannery (Fiumansa)",
        -- O Free Ride já usa UnlockedCh08PreChase (BASE_RDL ativa): só as portas.
        off = {}, on = {},
        doors = { X = -72400, Y = -854, radius = 9000 },       -- centro medido das 8 portas (2026-11-27)
        doorClass = { "BP_Door_Tannery" },
    },
    {
        id = "strike_factory", name = "Fábrica da greve", nameEn = "Strike Factory",
        -- O Free Ride já usa Factory_Restored (Unlocked_BASE_RDL ativa): só as portas.
        off = {}, on = {},
        doors = { X = -177866, Y = -49240, radius = 8000 },    -- centro medido das 13 portas (2026-11-27)
        doorClass = { "BP_Door_Strike" },
    },
}

local LIGHT_STATE_CLASS = "/Game/Nero/LocationSystem/BP_LocationState_Lights.BP_LocationState_Lights_C"
local LIGHTS_REASSERT_SEC = 60
-- Orçamento de trabalho por varredura: no máximo ~50 atores por chamada de boostLights/scanRooms.
-- O cursor fica no estado; o resto é processado nos ticks seguintes (o scan de 15 s não pode
-- segurar o game thread com centenas de conversões de struct de uma vez).
local SCAN_CHUNK = 50

local STATE_UNLOADED, STATE_ACTIVATED = 0, 2
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function log(msg)
    print("[MafiaInteriors] " .. tostring(msg) .. "\n")
end

-- valid() vale para todo UObject, inclusive campos de structs (crash 20:31 do AGENT_BRIEF).
-- Objeto condenado pelo GC pode responder IsValid=true: a flag Unreachable também barra.
local function valid(o)
    if o == nil or type(o) ~= "userdata" or not o.IsValid then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    if not (ok and v == true) then return false end
    local okF, dead = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return okF and dead ~= true
end

-- Ator vivo para leitura de struct: valid() (IsValid + Unreachable) e sem destruição pendente.
-- Componentes não têm bActorIsBeingDestroyed; neles o pcall falha e o objeto conta como vivo
-- (alive só é usado em atores, mas valid segue valendo para componentes de luz).
local function alive(a)
    if not valid(a) then return false end
    local okD, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return (not okD) or dying ~= true
end

local function unwrap(e)
    if type(e) == "userdata" and e.get then
        local ok, v = pcall(function() return e:get() end)
        return ok and v or nil
    end
    return e
end

local function nameOf(o)
    local ok, s = pcall(function() return o:GetFName():ToString() end)
    return ok and s or nil
end

local function addrOf(o)
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function boolField(o, field)
    local ok, v = pcall(function() return o[field] end)
    return ok and v == true
end

---------------------------------------------------------------------------------------
-- Estado
---------------------------------------------------------------------------------------
local S = {
    enabled = true,
    wanted = {},          -- [interior id] = true se o jogador quer o interior aberto
    world = nil,          -- endereço do mundo do cache abaixo
    layerAssets = {},     -- nome -> UDataLayerAsset (por mundo)
    original = {},        -- nome da camada -> estado antes da primeira mudança (por mundo)
    applied = {},         -- [interior id] = true enquanto o mod mantém o interior aberto
    doors = {},           -- [interior id] = { [caminho] = true } portas liberadas pelo mod
    lightsAt = {},        -- [interior id] = os.clock() do último StartState do mod
    lightSeen = {},       -- [nome completo do BP_Light] = { a, addr, interior = id|false, comps } (por mundo)
    doorZ = {},           -- [interior id] = { Z das portas do prédio } (por mundo)
    roomSeen = {},        -- [nome completo do volume de sala] = { addr, interior = id|false, spot } (por mundo)
    posCache = {},        -- [nome completo do ator] = { addr, X, Y, Z }: posição estática (por mundo)
    lightCursor = nil,    -- cursor da varredura fatiada de luzes (até SCAN_CHUNK atores/chamada)
    roomCursor = nil,     -- cursor da varredura fatiada de volumes de sala
    npc = {},             -- [interior id] = { WISOs criados pelo mod } (por mundo)
    active = false,      -- último contexto (Free Ride fora de job) para logar a transição
}
for _, def in ipairs(INTERIORS) do S.wanted[def.id] = true end
-- Recarga: as luzes já realçadas pela carga anterior guardam os valores originais aqui. Sem isso a
-- nova carga leria o valor realçado como original e realçaria de novo.
do
    local prev = rawget(_G, "MafiaInteriors")
    if type(prev) == "table" and type(prev.State) == "table" and type(prev.State.lightSeen) == "table" then
        S.lightSeen, S.world = prev.State.lightSeen, prev.State.world
    end
end

local statics = {}
local function findStatic(path)
    local c = statics[path]
    if valid(c) then return c end
    local ok, o = pcall(StaticFindObject, path)
    statics[path] = (ok and valid(o)) and o or nil
    return statics[path]
end

local function worldSubsystem(classPath)
    local world = UEHelpers.GetWorld()
    local lib, cls = findStatic("/Script/Engine.Default__SubsystemBlueprintLibrary"), findStatic(classPath)
    if not (valid(world) and lib and cls) then return nil end
    local ok, ss = pcall(function() return lib:GetWorldSubsystem(world, cls) end)
    return (ok and valid(ss)) and ss or nil
end

-- Mundo trocou (menu, carregamento): tudo que é por mundo é descartado sem tocar em nada.
local function refreshWorld()
    local world = UEHelpers.GetWorld()
    if not valid(world) then return false end
    local addr = addrOf(world)
    if addr ~= S.world then
        S.world, S.layerAssets, S.original, S.applied, S.doors, S.lightsAt = addr, {}, {}, {}, {}, {}
        S.doorScanAt = nil
        S.lightSeen, S.doorZ, S.npc, S.roomSeen = {}, {}, {}, {}
        S.posCache, S.lightCursor, S.roomCursor = {}, nil, nil
    end
    return true
end

local function inFreeRide()
    local ms = worldSubsystem("/Script/H13MissionSystem.H13MissionSubsystem")
    if not ms then return false end
    local okM, mode = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    if not (okM and type(mode) == "string" and mode:find(CONFIG.FREE_RIDE_TAG, 1, true)) then return false end
    local okJ, job = pcall(function() return ms:IsActiveJobActivity() end)
    return not (okJ and job == true)
end

---------------------------------------------------------------------------------------
-- Data Layers
---------------------------------------------------------------------------------------
local function layerAsset(name)
    local a = S.layerAssets[name]
    if valid(a) then return a end
    -- Índice montado uma vez por mundo (FindAllOf só aqui, nunca por tick).
    if next(S.layerAssets) == nil or S.layerAssets[name] ~= nil then
        S.layerAssets = {}
        for _, inst in ipairs(FindAllOf("DataLayerInstanceWithAsset") or {}) do
            if valid(inst) then
                local ok, asset = pcall(function() return inst.DataLayerAsset end)
                if ok and valid(asset) then
                    local n = nameOf(asset)
                    if n then S.layerAssets[n] = asset end
                end
            end
        end
        S.layerAssets["__indexed"] = true
    end
    local found = S.layerAssets[name]
    return valid(found) and found or nil
end

local function layerState(sub, name)
    local a = layerAsset(name)
    if not a then return nil end
    local ok, st = pcall(function() return sub:GetDataLayerInstanceEffectiveRuntimeState(a) end)
    return ok and st or nil
end

local function setLayer(sub, name, state)
    local a = layerAsset(name)
    if not a then return false end
    local ok, err = pcall(function() sub:SetDataLayerInstanceRuntimeState(a, state, false) end)
    if not ok then log("ERRO ao mudar a camada " .. name .. ": " .. tostring(err)) end
    return ok
end

-- Leva as camadas do interior ao estado aberto. Devolve quantas mudou (-1 = camada ausente).
local function openLayers(sub, def)
    -- Receita inteira ou nada: uma camada ausente não pode deixar o prédio pela metade.
    local current = {}
    for _, group in ipairs({ def.off, def.on }) do
        for _, layer in ipairs(group) do
            current[layer] = layerState(sub, layer)
            if current[layer] == nil then return -1 end
        end
    end
    local changed = 0
    for _, group in ipairs({ { def.off, STATE_UNLOADED }, { def.on, STATE_ACTIVATED } }) do
        for _, layer in ipairs(group[1]) do
            local cur = current[layer]
            if cur ~= group[2] then
                if S.original[layer] == nil then S.original[layer] = cur end
                if setLayer(sub, layer, group[2]) then changed = changed + 1 end
            end
        end
    end
    return changed
end

-- Devolve ao estado anterior só as camadas que ainda estão como o mod deixou.
local function restoreLayers(sub, def)
    for _, group in ipairs({ { def.off, STATE_UNLOADED }, { def.on, STATE_ACTIVATED } }) do
        for _, layer in ipairs(group[1]) do
            local orig = S.original[layer]
            if orig ~= nil and layerState(sub, layer) == group[2] then setLayer(sub, layer, orig) end
            S.original[layer] = nil
        end
    end
end

---------------------------------------------------------------------------------------
-- Portas
---------------------------------------------------------------------------------------
local function loadedDoors()
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if not (valid(world) and valid(gs)) then return {} end
    -- Classe /Game sem cache: pode ser coletada longe dos prédios, e um ponteiro guardado
    -- ficaria pendurado. LoadAsset devolve a já carregada; só roda perto de um interior.
    local okC, cls = pcall(LoadAsset, CONFIG.DOOR_CLASS)
    if not (okC and valid(cls)) then return {} end
    local arr, out = {}, {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return out end
    for _, e in ipairs(arr) do
        local door = unwrap(e)
        if alive(door) then out[#out + 1] = door end
    end
    return out
end

-- Filtro barato, sem struct: o nome da classe começa com um dos prefixos do interior.
local function classMatches(door, prefixes)
    if not prefixes then return true end
    if not alive(door) then return false end
    local ok, cn = pcall(function() return door:GetClass():GetFName():ToString() end)
    if not (ok and type(cn) == "string") then return false end
    cn = cn:lower()
    for _, pre in ipairs(prefixes) do
        if cn:sub(1, #pre) == pre:lower() then return true end
    end
    return false
end

-- Tripwire (só com CONFIG.DEBUG): nomeia o ponto exato antes de uma leitura de struct. O pcall
-- não pega access violation; se o dump acontecer, esta linha diz o módulo, a classe, o ator e o
-- endereço. Chamar SEMPRE depois de alive(), nunca em objeto não confirmado.
local function tripwire(site, a)
    if not CONFIG.DEBUG then return end
    local cls = "?"
    pcall(function() cls = a:GetClass():GetFName():ToString() end)
    log(string.format("tripwire %s: %s %s @ %s", site, tostring(cls),
        tostring(nameOf(a)), tostring(addrOf(a))))
end

-- Posição de um ator estático (portas, luzes, volumes de sala), com cache por nome completo +
-- endereço. O ator é lido uma vez por mundo: o scan de 15 s não relê o mesmo struct a cada ciclo;
-- streaming que recria o ator (outro endereço) invalida a entrada.
local function actorLoc(a)
    local okP, key = pcall(function() return a:GetFullName() end)
    if not (okP and type(key) == "string") then return nil end
    local addr = addrOf(a)
    local rec = S.posCache[key]
    if rec and addr ~= nil and rec.addr == addr then return rec end
    if not alive(a) then return nil end
    tripwire("actorLoc " .. key, a)
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if not (ok and l) then return nil end
    rec = { addr = addr, X = l.X, Y = l.Y, Z = l.Z }
    S.posCache[key] = rec
    return rec
end

-- Está na área (plano XY)? A posição vem do cache (actorLoc), nunca relida a cada varredura.
local function inArea(a, area)
    local rec = actorLoc(a)
    if not rec then return false end
    local dx, dy = rec.X - area.X, rec.Y - area.Y
    return dx * dx + dy * dy <= area.radius * area.radius, { X = rec.X, Y = rec.Y, Z = rec.Z }
end

-- Libera as portas da área. Porta aberta conta como liberada: depois de aberta o jogo desliga
-- o E de propósito (EnableInteractionAfterClosing=false). Locked/PermanentlyLocked são do jogo.
local function openDoors(def, doors)
    local set = S.doors[def.id] or {}
    S.doors[def.id] = set
    local released = 0
    local zs = {}
    for _, door in ipairs(doors) do
        local inside, l = false, nil
        if classMatches(door, def.doorClass) then inside, l = inArea(door, def.doors) end
        if inside and l then zs[#zs + 1] = l.Z end
        if inside
            and not (boolField(door, "Locked") or boolField(door, "PermanentlyLocked"))
            and not (boolField(door, "bIsOpen")
                or (boolField(door, "IsUsableForPlayer") and boolField(door, "bIsInteractionAvailable"))) then
            local ok1 = pcall(function() door:SetDoorUsableForPlayer(true) end)
            local ok2 = pcall(function() door:EnableInteraction() end)
            if ok1 and ok2 then
                released = released + 1
                local okP, p = pcall(function() return door:GetFullName() end)
                if okP and p then set[p] = true end
            end
        end
    end
    if #zs > 0 then S.doorZ[def.id] = zs end
    return released
end

local function restoreDoors(def)
    local set = S.doors[def.id]
    S.doors[def.id] = nil
    if not set or next(set) == nil then return end
    for _, door in ipairs(loadedDoors()) do
        local ok, p = pcall(function() return door:GetFullName() end)
        if ok and set[p] then pcall(function() door:SetDoorUsableForPlayer(false) end) end
    end
end

---------------------------------------------------------------------------------------
-- Luzes: BP_LocationState_Lights_C (29 no nível persistente, sempre carregados) guardam um mapa
-- luz -> acesa/apagada; StartState() aplica o mapa às luzes carregadas. No Free Ride ninguém
-- chama o estado do interior, por isso ele fica escuro. Não verificado ao vivo.
---------------------------------------------------------------------------------------
local function lightStates(names)
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if not (valid(world) and valid(gs)) then return {} end
    local okC, cls = pcall(LoadAsset, LIGHT_STATE_CLASS)
    if not (okC and valid(cls)) then return {} end
    local want = {}
    for _, n in ipairs(names) do want[n] = true end
    local arr, out = {}, {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return out end
    for _, e in ipairs(arr) do
        local a = unwrap(e)
        if valid(a) then
            local n = nameOf(a)
            if n and want[n] then out[#out + 1] = a end
        end
    end
    return out
end

local function startLights(def)
    if not def.lights then return end
    local t = os.clock()
    if S.lightsAt[def.id] and t - S.lightsAt[def.id] < LIGHTS_REASSERT_SEC then return end
    local started = 0
    for _, st in ipairs(lightStates(def.lights)) do
        if pcall(function() st:StartState() end) then started = started + 1 end
    end
    if started > 0 and not S.lightsAt[def.id] then
        log(string.format("%s: %d estado(s) de luz iniciado(s)", def.name, started))
    end
    S.lightsAt[def.id] = started > 0 and t or nil
end

local function stopLights(def)
    if not (def.lights and S.lightsAt[def.id]) then return end
    S.lightsAt[def.id] = nil
    for _, st in ipairs(lightStates(def.lights)) do pcall(function() st:StopState() end) end
end

local LIGHT_FIELDS = { "SpotLightKeyComponent", "PointLightKeyComponent",
    "SpotLightCoreComponent", "PointLightCoreComponent" }

local function numField(o, field)
    local ok, v = pcall(function() return o[field] end)
    if ok and type(v) == "number" then return v end
    return nil
end

local function setLight(c, intensity, attenuation)
    pcall(function() c:SetIntensity(intensity) end)
    if attenuation then pcall(function() c:SetAttenuationRadius(attenuation) end) end
end

-- Realça as luzes BP_Light_* dentro da área dos interiores em 'defs'. Cada luz tem a posição lida
-- uma vez por mundo (o nome completo é a chave, e ler nome não converte struct); uma luz recarregada
-- pelo streaming tem outro endereço e é avaliada de novo.
local function boostLights(defs)
    if not CONFIG.LIGHT_BOOST or #defs == 0 then return end
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    if not (valid(world) and valid(gs)) then return end
    local okC, cls = pcall(LoadAsset, CONFIG.LIGHT_CLASS)
    if not (okC and valid(cls)) then return end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return end
    -- Varredura fatiada: até SCAN_CHUNK atores por chamada, cursor no estado (por mundo).
    local first = S.lightCursor or 1
    if first > #arr then first = 1 end
    local last = math.min(#arr, first + SCAN_CHUNK - 1)
    local count = {}
    for i = first, last do
        local a = unwrap(arr[i])
        local key = nil
        if valid(a) then
            local okP, full = pcall(function() return a:GetFullName() end)
            if okP and type(full) == "string" then key = full end
        end
        local rec = key and S.lightSeen[key]
        if rec and rec.addr ~= addrOf(a) then rec = nil end
        if key and not rec then
            rec = { a = a, addr = addrOf(a), interior = false }
            S.lightSeen[key] = rec
            local cn = ""
            pcall(function() cn = a:GetClass():GetFName():ToString():lower() end)
            local skip = false
            for _, pat in ipairs(CONFIG.LIGHT_SKIP) do
                if cn:find(pat, 1, true) then skip = true break end
            end
            local def, at = nil, nil
            if not skip then
                for _, d in ipairs(defs) do
                    local inside, l = inArea(a, d.doors)
                    if inside then def, at = d, l break end
                end
            end
            if def then
                rec.interior, rec.comps = def.id, {}
                -- Ponto candidato para gente (fica no registro: sobrevive à recarga). Luz de teto
                -- fica no meio do cômodo; as outras (parede, mesa) servem de reserva.
                if at then
                    rec.spot = at
                    rec.ceiling = (cn:find("ceiling", 1, true) or cn:find("chandelier", 1, true)) and true or false
                end
                for _, f in ipairs(LIGHT_FIELDS) do
                    local okF, c = pcall(function() return a[f] end)
                    if okF and valid(c) then
                        local i, att = numField(c, "Intensity"), numField(c, "AttenuationRadius")
                        if i then
                            local floor = f:find("Key", 1, true) and CONFIG.LIGHT_KEY_MIN or CONFIG.LIGHT_CORE_MIN
                            setLight(c, math.max(i * CONFIG.LIGHT_MULT, floor), att and att * CONFIG.LIGHT_ATT_MULT)
                            rec.comps[#rec.comps + 1] = { o = c, i = i, att = att }
                        end
                    end
                end
                count[def.id] = (count[def.id] or 0) + 1
            end
        end
    end
    S.lightCursor = last >= #arr and 1 or last + 1
    for _, d in ipairs(defs) do
        if count[d.id] then log(string.format("%s: %d luz(es) realçada(s)", d.name, count[d.id])) end
    end
end


---------------------------------------------------------------------------------------
-- Gente dentro (WISOs "em pé conversando" que trazem os próprios civis)
---------------------------------------------------------------------------------------
-- Chão sob um ponto: a porta mais alta do prédio que fique pelo menos 'gap' cm abaixo dele
-- (1 m para uma luz de teto, 0,5 m para o centro de um volume de sala). Errar para cima é seguro: o
-- civil cai alguns centímetros; errar para baixo o poria dentro do piso.
local function floorUnder(def, z0, gap)
    local best = nil
    for _, z in ipairs(S.doorZ[def.id] or {}) do
        if z <= z0 - gap and (best == nil or z > best) then best = z end
    end
    return best
end

-- Registra os volumes de sala dentro da área dos interiores em 'defs' (posição lida uma vez).
local function scanRooms(defs)
    if not CONFIG.NPC_ENABLED or #defs == 0 then return end
    local world, gs = UEHelpers.GetWorld(), UEHelpers.GetGameplayStatics()
    local cls = findStatic(CONFIG.ROOM_CLASS)
    if not (valid(world) and valid(gs) and cls) then return end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return end
    -- Varredura fatiada (mesmo orçamento das luzes): o resto fica para o próximo tick.
    local first = S.roomCursor or 1
    if first > #arr then first = 1 end
    local last = math.min(#arr, first + SCAN_CHUNK - 1)
    for i = first, last do
        local a = unwrap(arr[i])
        if alive(a) then
            local okP, key = pcall(function() return a:GetFullName() end)
            if okP and type(key) == "string" then
                local rec = S.roomSeen[key]
                if not rec or rec.addr ~= addrOf(a) then
                    rec = { addr = addrOf(a), interior = false }
                    S.roomSeen[key] = rec
                    for _, d in ipairs(defs) do
                        local inside, l = inArea(a, d.doors)
                        if inside then rec.interior, rec.spot = d.id, l break end
                    end
                end
            end
        end
    end
    S.roomCursor = last >= #arr and 1 or last + 1
end

local function destroyActor(a)
    if valid(a) then pcall(function() a:K2_DestroyActor() end) end
end

local function removeNpcs(def)
    local list = S.npc[def.id]
    S.npc[def.id] = nil
    if not list then return end
    for _, g in ipairs(list) do destroyActor(g.a) end
    log(string.format("%s: %d grupo(s) de gente removido(s)", def.name, #list))
end

local function spawnNpcs(def)
    local list = S.npc[def.id] or {}
    if not CONFIG.NPC_ENABLED or #list >= CONFIG.NPC_GROUPS then return end
    -- Ordem de preferência: luz de teto, volume de sala, outras luzes. gap = altura mínima do
    -- ponto acima do chão (ver floorUnder).
    local spots, rooms, spare = {}, {}, {}
    for _, rec in pairs(S.lightSeen) do
        if rec.interior == def.id and rec.spot then
            local sp = { X = rec.spot.X, Y = rec.spot.Y, Z = rec.spot.Z, gap = 100 }
            if rec.ceiling then spots[#spots + 1] = sp else spare[#spare + 1] = sp end
        end
    end
    for _, rec in pairs(S.roomSeen) do
        if rec.interior == def.id and rec.spot then
            rooms[#rooms + 1] = { X = rec.spot.X, Y = rec.spot.Y, Z = rec.spot.Z, gap = 50 }
        end
    end
    for _, sp in ipairs(rooms) do spots[#spots + 1] = sp end
    for _, sp in ipairs(spare) do spots[#spots + 1] = sp end
    if #spots == 0 or not S.doorZ[def.id] then return end
    local world = UEHelpers.GetWorld()
    if not valid(world) then return end
    -- Os grupos que já existem contam no espaçamento; luzes que carregam depois completam a cota.
    local chosen, taken = {}, {}
    for _, g in ipairs(list) do taken[#taken + 1] = g.at end
    for _, sp in ipairs(spots) do
        if #list + #chosen >= CONFIG.NPC_GROUPS then break end
        local z = floorUnder(def, sp.Z, sp.gap)
        local far = true
        for _, c in ipairs(taken) do
            local dx, dy = c.X - sp.X, c.Y - sp.Y
            if dx * dx + dy * dy < CONFIG.NPC_MIN_SPACING_CM ^ 2 then far = false break end
        end
        if z and far then
            local at = { X = sp.X, Y = sp.Y, Z = z + 20 }
            chosen[#chosen + 1] = at
            taken[#taken + 1] = at
        end
    end
    if #chosen == 0 then return end
    S.npc[def.id] = list
    local before = #list
    for _, at in ipairs(chosen) do
        local i = #list + 1
        local path = CONFIG.NPC_WISO_CLASSES[(i - 1) % #CONFIG.NPC_WISO_CLASSES + 1]
        local okC, cls = pcall(LoadAsset, path)
        if okC and valid(cls) then
            local actor = nil
            local ok = pcall(function()
                actor = world:SpawnActor(cls, at, { Pitch = 0, Yaw = math.random(0, 359), Roll = 0 })
            end)
            if ok and valid(actor) then
                pcall(function()
                    local tags = actor.Tags
                    tags[#tags + 1] = FName(CONFIG.NPC_TAG)
                end)
                list[#list + 1] = { a = actor, at = at }
            end
        end
    end
    if #list > before then
        log(string.format("%s: %d grupo(s) de gente criado(s) (total %d)", def.name, #list - before, #list))
    end
end

-- Carga do módulo: WISOs com a nossa tag de uma carga anterior são destruídos (começa limpo).
local function removeTaggedNpcs()
    local tag = FName(CONFIG.NPC_TAG)
    local n = 0
    for _, path in ipairs(CONFIG.NPC_WISO_CLASSES) do
        local short = path:match("%.([%w_]+)$")
        local okF, list = pcall(FindAllOf, short)
        if okF and type(list) == "table" then
            for _, a in ipairs(list) do
                local okT, has = pcall(function() return a:ActorHasTag(tag) end)
                if valid(a) and okT and has then destroyActor(a) n = n + 1 end
            end
        end
    end
    if n > 0 then log(string.format("%d grupo(s) de gente de uma carga anterior removido(s)", n)) end
end

local function restoreBoostedLights(def)
    for key, rec in pairs(S.lightSeen) do
        if rec.interior == def.id then
            for _, c in ipairs(rec.comps or {}) do
                if valid(c.o) then setLight(c.o, c.i, c.att) end
            end
            S.lightSeen[key] = nil
        end
    end
end

---------------------------------------------------------------------------------------
-- Ciclo
---------------------------------------------------------------------------------------
local function playerLocation()
    local p = UEHelpers.GetPlayer()
    if not alive(p) then return nil end
    local ok, l = pcall(function() return p:K2_GetActorLocation() end)
    if not (ok and l) then return nil end
    return { X = l.X, Y = l.Y }
end

local function playerNear(def, l)
    if not l then return false end
    local dx, dy = l.X - def.doors.X, l.Y - def.doors.Y
    return dx * dx + dy * dy <= CONFIG.NEAR_CM * CONFIG.NEAR_CM
end

local function closeInterior(sub, def)
    if not S.applied[def.id] then return end
    stopLights(def)
    restoreBoostedLights(def)
    removeNpcs(def)
    restoreDoors(def)
    if sub then restoreLayers(sub, def) end
    S.applied[def.id] = nil
    log(def.name .. ": devolvido ao estado do jogo")
end

local function closeAll()
    local sub = worldSubsystem("/Script/Engine.DataLayerSubsystem")
    for _, def in ipairs(INTERIORS) do closeInterior(sub, def) end
end

local function tick()
    if not refreshWorld() then return end
    local active = S.enabled and inFreeRide()
    if active ~= S.active then
        S.active = active
        log(active and "ativo (Free Ride)" or "inativo (missão, job, menu ou desligado)")
        if not active then closeAll() end
    end
    if not active then return end

    local sub = worldSubsystem("/Script/Engine.DataLayerSubsystem")
    if not sub then return end
    local doors = nil
    local pl = playerLocation()
    local t = os.clock()
    local scanDoors = t - (S.doorScanAt or -math.huge) >= CONFIG.DOOR_SCAN_SEC
    local near = {}
    for _, def in ipairs(INTERIORS) do
        if not S.wanted[def.id] then
            closeInterior(sub, def)
        else
            local changed = openLayers(sub, def)
            if changed < 0 then
                if not S.applied[def.id] then log(def.name .. ": camada ausente neste mundo; ignorado") end
                S.applied[def.id] = false
            else
                if changed > 0 then
                    log(string.format("%s: %d camada(s) aberta(s)%s", def.name, changed,
                        S.applied[def.id] and " (o jogo tinha desfeito)" or ""))
                end
                S.applied[def.id] = true
                if playerNear(def, pl) then
                    if scanDoors then
                        if not doors then
                            doors = loadedDoors()
                            S.doorScanAt = t
                        end
                        local released = openDoors(def, doors)
                        if released > 0 then log(string.format("%s: %d porta(s) liberada(s)", def.name, released)) end
                        near[#near + 1] = def
                    end
                    startLights(def)
                end
            end
        end
    end
    boostLights(near)
    scanRooms(near)
    for _, def in ipairs(near) do spawnNpcs(def) end
    -- Longe (1,5x o raio de perto): a gente sai; volta quando o jogador se aproximar de novo.
    for _, def in ipairs(INTERIORS) do
        if S.npc[def.id] and pl then
            local dx, dy = pl.X - def.doors.X, pl.Y - def.doors.Y
            if dx * dx + dy * dy > (CONFIG.NEAR_CM * 1.5) ^ 2 then removeNpcs(def) end
        end
    end
end

local function safeTick()
    local ok, err = pcall(tick)
    if not ok then log("ERRO no ciclo: " .. tostring(err)) end
end

---------------------------------------------------------------------------------------
-- Config e menu F12 (via _G.MFR do MafiaFreeRide; sem ele, valem os padrões acima)
---------------------------------------------------------------------------------------
local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        ExecuteInGameThread(function() pcall(closeAll) end)
    end
end

do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        S.enabled = bus.getSetting(CONFIG.MODULE_ID, "enabled", true) == true
        for _, def in ipairs(INTERIORS) do
            S.wanted[def.id] = bus.getSetting(CONFIG.MODULE_ID, def.id, true) == true
        end
    end
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        local options = {}
        for _, def in ipairs(INTERIORS) do
            options[#options + 1] = {
                id = def.id, name = T(def.name, def.nameEn or def.name), kind = "bool",
                get = function() return S.wanted[def.id] == true end,
                set = function(v) S.wanted[def.id] = v == true end,
            }
        end
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Interiores abertos", "Open Interiors"),
            isEnabled = function() return S.enabled end,
            setEnabled = setEnabled,
            options = options,
        })
    end
end

pcall(removeTaggedNpcs)

-- Um loop só: cancela o da carga anterior (recarga segura).
if _G.MafiaInteriors_loop then pcall(CancelDelayedAction, _G.MafiaInteriors_loop) end
do
    local gen = {}
    _G.MafiaInteriors_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
        if _G.MafiaInteriors_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MafiaInteriors_loop = handle
end

_G.MafiaInteriors = { State = S, INTERIORS = INTERIORS, closeAll = closeAll, tick = safeTick }

log(string.format("carregado: %s, %d interior(es) (menu F12)", S.enabled and "ligado" or "desligado", #INTERIORS))
