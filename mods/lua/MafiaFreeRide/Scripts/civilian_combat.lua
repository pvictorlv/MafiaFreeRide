-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaCivilianCombat/Scripts/main.lua. Não editar.
-- MafiaCivilianCombat: armas livres, civis morrem com tiro e atropelamento, civis com medo da arma
-- apontada, pânico com fuga, saque de civis mortos. Free Ride e (com salvaguardas) missões.
-- Notas completas (o que foi verificado ao vivo e como): notes/civilian-combat.md (no repositório)
--
-- Mecanismo (resumo):
--  1. Armas: desliga a colisão das ANeroZoningVolume que bloqueiam combate (SafeZone/NonCombatZone)
--     e desfaz um bloqueio já aplicado com BPFL_AbilityUtility.UnblockPlayerCombat/UnblockAllPlayerAbilities.
--  2. Mira: UNeroPlayerAimComponent.InnocentDistanceCheck=0 e InnocentClassTypes vazio.
--  3. Tiro: hook em UNeroGAFireWeapon:AggregateHits; civil atingido morre (montage de morte do jogo +
--     ragdoll nativo). A malha do civil passa a receber o traço do tiro (impacto de carne/sangue).
--     Civil que não vier em HitActors: fallback por raio/cápsula ou por participante do WISO
--     efetivamente atingido; ambíguo/bystander só entra em pânico (proximidade do ShotEnd nunca
--     mata). Pânico dirigido curto roda mesmo quando outro civil levou o tiro.
--  4. Atropelamento: segmento percorrido por cada H13Vehicle rápido contra a posição dos civis.
--  5. Pânico: _G.MCC_API.fleeFrom (ForceToPanic + freeze de civis suspenso + pernas pelo navmesh).
--  6. Medo: civil na mira do jogador (mirando, <= THREAT_RANGE) ativa a ability nativa GA_PanicInPlace
--     (encolher de medo) ou foge.
--  7. Saque: E olhando para um civil morto perto dá Dinari pelo BPFL_Economy.AddDinari do jogo.
--  8. Eventos no barramento _G.MFR: civilian_killed, shots_fired, civilian_threatened.
--
-- Segurança: nada de FindAllOf/FindFirstOf em loop ou hook; nenhum struct complexo montado à mão;
-- valid()/vivo() imediatamente antes de cada uso de UObject, inclusive em chamadas atrasadas; pcall
-- em tudo que toca o jogo. Recarga: por dofile no mesmo estado (dispatch por tabela global, loop
-- cancelado) e por estado Lua novo (o UE4SS recarrega o MafiaFreeRide a cada build): ao carregar, o
-- módulo recompõe o que um estado anterior possa ter deixado alterado (ver recoverFromPreviousState).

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
    -- Liga/desliga e as opções abaixo marcadas "(menu)" ficam no menu F12 do MafiaFreeRide
    -- (config.ini, seção civilian_combat); estes valores são só o padrão.
    MODULE_ID = "civilian_combat",
    LOOT_KEY = Key.E,                         -- E olhando para um corpo perto: saqueia (E também é do roubo, que só age olhando para carro)
    START_ENABLED = true,                     -- (menu) enabled

    -- Onde vale
    FREERIDE_DATALAYER = "/Game/Nero/Maps/DataLayers/Plotline/FreeRide.FreeRide",
    ACTIVE_IN_FREERIDE = true,
    ACTIVE_IN_MISSIONS = true,                -- (menu) missions: interruptor das missões (política do coordenador)
    UNBLOCK_WEAPONS_IN_MISSIONS = false,      -- em missão, zonas de "sem armas" são do roteiro: não mexe
    ONLY_AMBIENT_CIVILIANS = true,            -- só civis do mundo vivo (ver isAmbientCivilian)
    WORLD_MAP = "NeroWorld",                  -- só no mapa do mundo aberto

    UNBLOCK_WEAPONS = true,
    ALLOW_AIM_AT_CIVILIANS = true,
    AIM_INNOCENT_DIST_DEFAULT = 60000.0,      -- valor original do jogo (lido ao vivo)

    KILL_CIVILIANS = true,
    HITS_TO_KILL = 1,                         -- tiros para matar (cabeça mata sempre)
    RELEASE_INTERACTION = true,               -- tira o civil da WorldInteraction ao ser alvejado (antes de morrer/fugir)
    REPAIR_WISO_CONTROL = true,               -- após soltar o WISO, revalida/conserta movimento/montage/estado
    REPAIR_WISO_POSSESS = false,              -- repossessão do controller sem pawn: só ligar depois de verificar ao vivo
    -- Tiro que agrega sem civil em HitActors (a trace parou no ator/malha do WISO, num prop ou na
    -- parede). Ordem: 1º) participante do WISO atingido; 2º) raio/cápsula do tiro; 3º) nenhum
    -- kill (pânico). Proximidade do ShotEnd NÃO mata (forense do fumante, 27/11).
    SHOT_RAY_RADIUS_CM = 80.0,                -- distância perpendicular máxima do centro do civil ao raio do tiro
    SHOT_RAY_DECISIVE_CM = 45.0,              -- perp abaixo disso = mira realmente em cima do civil
    SHOT_RAY_PAST_CM = 60.0,                  -- além do ShotEnd para o alvo direto (o centro do capsule fica ~raio atrás do impacto)
    SHOT_RAY_WISO_PAST_CM = 300.0,            -- civil AINDA em WISO: cena/âncora pode parar a trace 1-3 m antes dele
    SHOT_WISO_PARTICIPANT_CM = 300.0,         -- participante do WISO/âncora atingido a até isso do ponto de impacto
    SHOT_AMBIGUITY_MARGIN_CM = 40.0,          -- 2º candidato a menos disso do 1º = ambíguo: NÃO mata
    SHOT_AMBIGUITY_T_CM = 80.0,               -- 2º alvo no raio mais perto que isso ao longo de t = ambíguo
    SHOT_AMBIGUITY_PERP_CM = 25.0,            -- 2º alvo no raio com perp a menos disso do 1º = ambíguo
    SHOT_WISO_FALLBACK_CM = 200.0,            -- LEGADO/NÃO USADO para dano: proximidade do ShotEnd não mata ninguém
    SHOT_WISO_FALLBACK_COOLDOWN_S = 0.5,      -- por civil: o mesmo tiro não conta duas vezes (raio/WISO)
    SHOT_WISO_PANIC_CM = 300.0,               -- pânico dirigido: civil a até isso do ShotEnd ou do raio foge do tiro
    -- Mira bloqueada por obstáculo: o tiro para na cerca/prop, mas o jogador está mirando um
    -- civil em WISO logo atrás. Usa o cone estreito da câmera + LOS do controller.
    SHOT_AIMED_MAX_CM = 6000.0,               -- alvo WISO a até 60 m da câmera
    SHOT_AIMED_COS = 0.95,                    -- ~18 graus de cone (câmera de 3ª pessoa)
    SHOT_AIMED_MARGIN_CM = 80.0,              -- 2º alvo a menos disso = ambíguo: NÃO mata
    KILL_AFTER_RELEASE_DELAY_MS = 50,         -- morte/ragdoll ~1 tick depois de soltar o WISO (revalida por caminho+endereço)
    FLEE_AFTER_RELEASE_DELAY_MS = 50,         -- 1ª perna ~1 tick depois de soltar o WISO (revalida por caminho+endereço)
    USE_DEATH_MONTAGE = true,
    MONTAGE_RAGDOLL_FRACTION = 0.35,          -- fração da montage antes de virar ragdoll
    MONTAGE_RAGDOLL_MAX_MS = 1800,
    RAGDOLL_PELVIS = "pelvis",                -- mesmos nomes que GA_Death usa
    RAGDOLL_PROFILE = "Ragdoll",
    FLESH_HITS = true,                        -- malha do civil recebe o tiro (impacto de carne)
    WEAPON_TRACE_CHANNEL = 14,                -- NeroPlayerAimComponent.AimTraceChannel

    RUNOVER = true,                           -- (menu) runover
    RUNOVER_MIN_KMH = 20.0,
    RUNOVER_IMPULSE_SCALE = 0.6,
    RUNOVER_RADIUS = 220.0,
    RUNOVER_ANY_VEHICLE = true,               -- trânsito também atropela
    RUNOVER_SCAN_RADIUS = 8000.0,

    PANIC = true,
    PANIC_RADIUS = 3500.0,                    -- cm, em volta de tiro/morte
    NPC_SHOT_LOG_COOLDOWN_S = 3.0,            -- log "tiro de NPC: pânico em N civis" no máximo a cada isto
    NPC_PANIC_COOLDOWN_S = 0.5,               -- scans de pânico por tiro de NPC no máximo a cada isto
    PANIC_RUN_AWAY = true,
    PANIC_DESPAWN_OUT_OF_SIGHT = false,
    -- Ordem de tentativa: curta -> longa. A perna curta é a que contorna a cerca/portão; uma
    -- distância recusada não impede tentar a seguinte (a memória de direção ruim é por faixa).
    FLEE_LEG_DISTANCES = { 300.0, 500.0, 900.0, 1400.0 },
    FLEE_ANGLES = { 0, 45, -45, 90, -90, 135, -135, 180 },
    FLEE_FALLBACK_DIST = 500.0,
    FLEE_ARRIVE_CM = 60.0,                    -- raio de chegada de cada MoveTo (era 100 fixo)
    -- Perna aceita é ESTENDIDA nesta distância, na MESMA direção, quando o navmesh permite corrida
    -- limpa: o civil corre até lá sem parar no fim de cada perna curta. Com cerca, o caminho longo
    -- é recusado e a perna curta validada continua valendo (anti-cerca do Pasquali não muda).
    FLEE_CHAIN_EXTEND_CM = 3000.0,
    FLEE_MAX_FAILS = 4,                       -- diagnóstico/legado: não encerra mais a fuga
    FLEE_MAX_LEGS = 40,                       -- teto de segurança; o fim normal é FLEE_SECONDS
    FLEE_SECONDS = 25,
    FLEE_MAX_CIVS = 12,
    -- Fuga pelo navmesh (correção da "esteira": o civil andava reto até a cerca):
    FLEE_MAX_DETOUR = 2.5,                    -- caminho aceito até 2,5x a reta (contorna a cerca)
    FLEE_PATH_QUERIES = 3,                    -- consultas síncronas de path por chamada (não desiste na 1ª)
    FLEE_OFFMESH_MAX_CM = 250.0,              -- civil/destino fora do navmesh além disso: não anda
    FLEE_STUCK_SPEED = 40.0,                  -- cm/s; abaixo disso conta como travado
    FLEE_STUCK_SECONDS = 1.2,                 -- tempo abaixo da velocidade para declarar travado
    FLEE_MAX_STUCK_LEGS = 3,                  -- pernas travadas antes de desistir e encolher (3-4)
    FLEE_BAD_ANGLE_DEG = 35.0,                -- cone das direções ruins memorizadas
    FLEE_BAD_MEMORY_S = 15.0,                 -- validade da memória de direção ruim
    FLEE_DIRECT_FALLBACK = false,             -- false: sem destino no navmesh, não anda em linha reta
    FREEZE_IGNORE_DIST_WHILE_FLEEING = 12000.0,
    FREEZE_IGNORE_DIST_DEFAULT = 1000.0,      -- valor original do CVar H13.CivFreeze.IgnoreDist

    THREATEN = true,                          -- (menu) threaten: medo ao apontar a arma
    THREAT_RANGE = 1500.0,                    -- cm
    THREAT_CONE_DEG = 7.0,                    -- meio-ângulo do cone da mira
    THREAT_COOLDOWN_S = 8.0,                  -- por civil
    THREAT_FLEE_CHANCE = 0.35,                -- chance de fugir em vez de se encolher
    -- Arma na mão SEM mirar (o jogador só sacou; o HUD do jogo não põe Character.Aiming).
    -- Sem isto o civil em WISO (encostado na parede, conversando) fica plantado mesmo com o
    -- jogador armado a 2 m. Raio curto e cone largo porque não há mira; o cooldown acima vale.
    WEAPON_OUT_THREAT = true,                 -- (menu) medo com a arma na mão
    WEAPON_OUT_RANGE = 700.0,                 -- cm
    WEAPON_OUT_CONE_DEG = 22.0,               -- meio-ângulo (não é mira)
    -- O NPC só tem medo se estiver VENDO o jogador: a frente dele precisa apontar para o
    -- jogador dentro deste meio-ângulo. De costas (ou de lado, fora do cone) ele não reage à
    -- arma — só ao OUVRIR o tiro (pânico de tiro continua sem filtro de direção).
    THREAT_NPC_FOV_DEG = 75.0,                -- meio-ângulo da visão do NPC (150° total)
    -- Conversa/cena a dois (WISO com vários participantes): quando um toma medo, os outros da
    -- mesma interação também tomam, mesmo de costas — viram o parceiro entrar em pânico. Sem
    -- isto um fugia e o outro continuava "conversando" com o vazio. Atraso por parceiro (ms).
    THREAT_SPREAD_TO_PARTNERS = true,
    THREAT_PARTNER_DELAY_MS = 350,
    THREAT_VEHICLE_DRIVE_CHANCE = 0.6,       -- motorista ameaçado: acelera e foge (senão sai e corre)
    THREAT_VEHICLE_COOLDOWN_S = 15.0,         -- uma reação por carro nesse intervalo
    DISMOUNT_TIMEOUT_MS = 7000,               -- saída nativa não concluiu: força ExitSeatAndTeleportOut (3,5 s interrompia a saída nativa em andamento)
    THREAT_COWER_ABILITY = "/Game/Nero/Abilities/Civilians/GA_PanicInPlace.GA_PanicInPlace_C",

    LOOT = true,                              -- (menu) loot
    LOOT_RADIUS = 350.0,                      -- cm entre o jogador e a pélvis do corpo
    LOOT_CONE_DEG = 75.0,                     -- corpo mais ou menos à frente (meio-ângulo, horizontal)
    LOOT_MAX_DZ = 200.0,                      -- diferença de altura máxima jogador/pélvis (cm)
    LOOT_ANIMATION = true,                    -- E no corpo toca a animação nativa de saquear do herói
    -- MONTAGEM PRIMEIRO: pawn:PlayAnimMontage mantém o ABP ativo e ele volta sozinho ao fim. A
    -- sequência (UAnimSequence) só é usada como montagem dinâmica no slot; NUNCA mesh:PlayAnimation
    -- no jogador (single-node desligava o ABP e deixava o herói sem animação depois do saque).
    LOOT_ANIM_ASSETS = {
        "/Game/Nero/Anims/Game/Male/Hero/NW/Am_hero_alert_idle_loot_body2.Am_hero_alert_idle_loot_body2",
        "/Game/Nero/Anims/Game/Male/Hero/NW/AS_hero_nw_loot_body.AS_hero_nw_loot_body",
    },
    LOOT_SLOT_NAME = "DefaultSlot",            -- slot do ABP do herói p/ sequência como montagem dinâmica
    LOOT_ANIM_MAX_SECONDS = 1.2,              -- teto de reprodução: o montage nativo tem 8,8 s
    LOOT_ANIM_PAY_FRACTION = 0.6,             -- paga o Dinari a essa fração da animação (se ela tocou)
    -- E de saque x entrada nativa do carro: perto de um carro com prompt de entrada, o saque cede
    -- (a animação de saque desliga o ABP e a entrada nativa deixa o pawn em MovementMode=None).
    VEHICLE_ENTRY_PROMPT_CM = 450.0,          -- raio em volta do jogador para checar carros com prompt

    -- drawWeaponAndAim (API usada pelo roubo de carro): abilities nativas do jogador e fallback visual
    DRAW_WEAPON_MONTAGE = "/Game/Nero/Anims/Game/Male/Hero/1H/AM_hero_1h_alert_unholster.AM_hero_1h_alert_unholster",
    DRAW_WEAPON_AIM_RETRY_MS = 700,           -- depois do unholster, tenta mirar de novo
    TOAST = true,                             -- aviso na tela ("+12 Dinari")
    TOAST_SECONDS = 2.5,
    TOAST_SCALE = 1.6,
    LOOT_MIN = 3, LOOT_MAX = 25,              -- Dinari

    TICK_MS = 250,
    ZONE_SCAN_EVERY_TICKS = 8,                -- 2 s
    LOG_HITS = true,
}

local TAG = "[MafiaCivilianCombat] "
local function log(msg) print(TAG .. tostring(msg) .. "\n") end

local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- Ator utilizável: válido e não sendo destruído pelo jogo (despawn, streaming).
local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end)   -- Unreachable
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a:IsActorBeingDestroyed() end)
    return ok and dying == false
end

local function try(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("erro em " .. label .. ": " .. tostring(err)) end
    return ok
end

local function objPath(o)
    local ok, s = pcall(function() return o:GetFullName() end)
    if not ok or not s then return nil end
    return (s:gsub("^%S+ ", ""))
end

-- Objetos por caminho (lições dos crashes 19:35 e 19:56): neste UE4SS o StaticFindObject pode
-- varrer o GUObjectArray inteiro; IsValid pode dar true para objeto já condenado pelo GC. Regras:
--  * nenhum StaticFindObject/FindObject: todo objeto por caminho vem de LoadAsset (carregador da
--    engine), uma vez, e fica em cache; falha espera RESOLVE_RETRY_SEC antes de tentar de novo;
--  * asset /Game (montages, GA_PanicInPlace, classes BP de biblioteca, data layer) só é usado
--    fixado num UObjectLibrary próprio no RootSet (mesmo padrão do MafiaTraffic);
--  * objeto com a flag interna Unreachable (condenado) nunca é usado nem fixado;
--  * atores nunca são buscados por caminho: iteração GetAllActorsOfClass + caminho como chave.
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local RESOLVE_RETRY_SEC = 20

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function usable(o) return valid(o) and not condemned(o) end

local CACHE, FAIL_AT = {}, {}

-- Objeto de fixação (um por estado Lua; nome único porque um estado novo não enxerga o anterior,
-- que continua no RootSet e é inofensivo). O UE4SS não expõe RemoveFromRoot.
local function pinLibrary()
    local lib = rawget(_G, "MAFIACIVILIAN_PIN")
    if usable(lib) then return lib end
    local libCls = nil
    pcall(function() libCls = LoadAsset("/Script/Engine.ObjectLibrary") end)
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local pk = valid(eng) and eng:GetOuter() or nil
        if valid(pk) and pk:GetFullName() == "Package /Engine/Transient" then pkg = pk end
    end)
    if not (usable(libCls) and valid(pkg)) then return nil end
    local name = string.format("MafiaCivilian_Pin_%d", os.time())
    local ok, created = pcall(StaticConstructObject, libCls, pkg, FName(name), 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then log("ERRO: não criou o objeto de fixação") return nil end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then log("ERRO: objeto de fixação fora do RootSet") return nil end
    _G.MAFIACIVILIAN_PIN = created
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

-- Classe ou asset por caminho completo ("/Script/Mod.Classe" ou "/Game/.../Pacote.Objeto").
local function resolve(p)
    if not p then return nil end
    local o = CACHE[p]
    if o ~= nil then
        if usable(o) then return o end
        CACHE[p] = nil
    end
    if FAIL_AT[p] and os.clock() - FAIL_AT[p] < RESOLVE_RETRY_SEC then return nil end
    local ok, loaded = pcall(LoadAsset, p)
    if not ok or not usable(loaded) then FAIL_AT[p] = os.clock() return nil end
    if p:sub(1, 8) ~= "/Script/" and not pinObject(loaded) then FAIL_AT[p] = os.clock() return nil end
    FAIL_AT[p] = nil
    CACHE[p] = loaded
    return loaded
end
local resolveOrLoad = resolve

-- CDO de uma classe (biblioteca de funções). A classe fica em cache/fixada; o CDO vem dela.
local function cdo(classPath)
    local c = resolve(classPath)
    if not c then return nil end
    local ok, d = pcall(function() return c:GetCDO() end)
    if ok and usable(d) then return d end
    return nil
end

local function emit(event, data)
    local bus = rawget(_G, "MFR")
    if bus and bus.emit then pcall(bus.emit, event, data) end
end

-- Estado (só strings/números; nunca UObject guardado entre chamadas).
_G.MCC = _G.MCC or {}
local S = _G.MCC
-- Estado inicial e opções vêm do config.ini (menu F12), com a CONFIG como padrão. Lido a cada
-- carga: o ini é a fonte da verdade (o menu grava a cada mudança).
local function setting(key, default)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.getSetting) == "function" then
        local ok, v = pcall(bus.getSetting, CONFIG.MODULE_ID, key, default)
        if ok and type(v) == type(default) then return v end
    end
    return default
end
S.enabled = setting("enabled", CONFIG.START_ENABLED)
CONFIG.ACTIVE_IN_MISSIONS = setting("missions", CONFIG.ACTIVE_IN_MISSIONS)
CONFIG.LOOT = setting("loot", CONFIG.LOOT)
CONFIG.RUNOVER = setting("runover", CONFIG.RUNOVER)
CONFIG.THREATEN = setting("threaten", CONFIG.THREATEN)
CONFIG.WEAPON_OUT_THREAT = setting("weapon_out", CONFIG.WEAPON_OUT_THREAT)
S.dead = S.dead or {}          -- [caminho] = { looted=bool }
S.hits = S.hits or {}
S.zones = S.zones or {}
S.aim = S.aim or {}
S.flee = S.flee or {}
S.freeze = S.freeze or {}
S.meshed = S.meshed or {}
S.vehPrev = S.vehPrev or {}
S.threat = S.threat or {}      -- [caminho] = os.clock() do último medo
S.wisoFallback = S.wisoFallback or {}  -- [caminho] = os.clock() do último fallback de tiro em WISO
S.wiso = S.wiso or {}          -- [caminho] = snapshot de colisão/controle do civil em WISO (diagnóstico)
S.fleeDiag = S.fleeDiag or {}  -- [caminho] = diagnóstico da última tentativa de fuga/tiro (lido pela ponte)
S.ambientWhy = S.ambientWhy or {}  -- [caminho] = por que o civil passou/não passou em isAmbientCivilian

local P = {
    -- bibliotecas: caminho da CLASSE; o CDO sai de cdo()
    abilityUtil = "/Game/Nero/Core/Abilities/BPFL_AbilityUtility.BPFL_AbilityUtility_C",
    economy = "/Game/Nero/Core/Game/Economy/BPFL_Economy.BPFL_Economy_C",
    statics = "/Script/Engine.GameplayStatics",
    subsysLib = "/Script/Engine.SubsystemBlueprintLibrary",
    ksl = "/Script/Engine.KismetSystemLibrary",
    nav = "/Script/NavigationSystem.NavigationSystemV1",
    civClass = "/Script/Nero.NeroCivilianCharacter",
    civCtrlClass = "/Script/H13AICore.H13CivilianController",
    zoneClass = "/Script/Nero.NeroZoningVolume",
    aimClass = "/Script/Nero.NeroPlayerAimComponent",
    dlSubsysClass = "/Script/Engine.DataLayerSubsystem",
    vehicleClass = "/Script/H13Vehicles.H13Vehicle",
    pawnClass = "/Script/Engine.Pawn",
    crowdSpawnerClass = "/Script/Nero.NeroCrowdSpawner",
    dismountAction = "/Script/Nero.NeroVehicleDismountAsyncAction",
    npcSpawnerClass = "/Script/Nero.NeroNPCSpawner",
    wiLibClass = "/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary",
    wiClass = "/Script/H13WorldInteractions.H13BaseAnimSequenceWiActor",
    animMontageClass = "/Script/Engine.AnimMontage",
    animSeqClass = "/Script/Engine.AnimSequence",
    kmlClass = "/Script/Engine.KismetMathLibrary",
    unholsterAbility = "/Game/Nero/Abilities/Inventory/GA_UnholsterItem.GA_UnholsterItem_C",
    equipAimAbility = "/Game/Nero/Abilities/Inventory/GA_EquipAny_Aim.GA_EquipAny_Aim_C",
    aimAbility = "/Game/Nero/Abilities/Aim/GA_Aim.GA_Aim_C",
}

local function now() return os.clock() end

local function getPlayer()
    local ok, p = pcall(function() return UEHelpers.GetPlayer() end)
    if ok and alive(p) then return p end
    return nil
end

local function getWorld()
    local ok, w = pcall(function() return UEHelpers.GetWorld() end)
    if ok and valid(w) then return w end
    return nil
end

-- Iteração segura da engine (TActorIterator) em vez de FindAllOf.
local function allActors(classPath)
    local out = {}
    local cls, gs, w = resolve(classPath), cdo(P.statics), getWorld()
    if not (cls and gs and w) then return out end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(w, cls, arr) end) then return out end
    for _, e in ipairs(arr) do
        local a = e
        if type(e) == "userdata" and e.get then
            local ok, v = pcall(function() return e:get() end)
            a = ok and v or nil
        end
        if alive(a) then out[#out + 1] = a end
    end
    return out
end

-- Civis vivos (iteração da engine) cujo caminho está em 'wanted' (tabela caminho -> qualquer).
-- Retorna caminho -> ator. Nunca usa StaticFindObject para atores.
local function civsByPath(wanted)
    local out = {}
    if next(wanted) == nil then return out end
    for _, a in ipairs(allActors(P.civClass)) do
        if alive(a) then
            local ap = objPath(a)
            if ap and wanted[ap] then out[ap] = a end
        end
    end
    return out
end

-- Re-fetch de um civil depois de uma operação que pode destruí-lo/condená-lo (release do WISO).
-- Nunca toca no UObject antigo sem alive(); confere o endereço para não aceitar outro ator com o
-- mesmo caminho (recarga/streaming). Sem endereço conhecido, aceita o caminho.
local function refetchCiv(civ, p, addr)
    if alive(civ) then
        if not addr then return civ end
        local a = nil
        local ok = pcall(function() a = civ:GetAddress() end)
        if ok and a == addr then return civ end
    end
    if not p then return nil end
    local c = civsByPath({ [p] = true })[p]
    if not alive(c) then return nil end
    if addr then
        local a = nil
        local ok = pcall(function() a = c:GetAddress() end)
        if not ok or a ~= addr then return nil end
    end
    return c
end

local function vdist2(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return dx * dx + dy * dy + dz * dz
end

-- Cópia validada de um FVector lido do jogo (nunca monta struct para UFunction; é tabela Lua pura).
local function vec3(v)
    if type(v) == "table" and type(v.X) == "number" and type(v.Y) == "number" and type(v.Z) == "number" then
        return { X = v.X, Y = v.Y, Z = v.Z }
    end
    return nil
end

-- Raio do tiro a partir dos dados do AggregateHits (sem trace manual): ShotStart, ShotEnd e direção.
local function makeShotRay(ab)
    if not valid(ab) then return nil end
    local s, e = nil, nil
    pcall(function() s, e = vec3(ab.ShotStart), vec3(ab.ShotEnd) end)
    if not (s and e) then return nil end
    local dx, dy, dz = e.X - s.X, e.Y - s.Y, e.Z - s.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return { s = s, e = e, d = { X = 0, Y = 0, Z = 0 }, len = 0 } end
    return { s = s, e = e, d = { X = dx / len, Y = dy / len, Z = dz / len }, len = len }
end

-- t = projeção no raio (cm desde ShotStart); perp = distância perpendicular do ponto ao raio.
local function rayPoint(ray, p)
    local dx, dy, dz = p.X - ray.s.X, p.Y - ray.s.Y, p.Z - ray.s.Z
    local t = dx * ray.d.X + dy * ray.d.Y + dz * ray.d.Z
    local cx = ray.s.X + ray.d.X * t
    local cy = ray.s.Y + ray.d.Y * t
    local cz = ray.s.Z + ray.d.Z * t
    return t, math.sqrt((p.X - cx) ^ 2 + (p.Y - cy) ^ 2 + (p.Z - cz) ^ 2)
end

local function tagNames(actor)
    local names = {}
    pcall(function()
        local t = {}
        actor:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do names[x:get().TagName:ToString()] = true end
    end)
    return names
end

---------------------------------------------------------------------------------------
-- Interação de mundo (WISO) e attach: civis em cena sincronizada ignoram tiro/fuga
---------------------------------------------------------------------------------------
-- Verificado ao vivo (canal u): civil em BP_WISOPitchingHay_C (estado Exec=3) tinha a tag
-- WorldInteraction.Character.InWorldInteraction, montage AM_Male_PitchingHay_FidgetV1, capsule
-- QueryAndPhysics (o mod deixava resp14=Ignore), malha QueryOnly resp14=Block, canBeDamaged=true e
-- NÃO estava preso ao ator WISO por attach. Ou seja: a malha skinned/batched da interação não é
-- confiável para o trace do tiro, e a animação da interação continua por cima da morte.
local WI_TAG = "WorldInteraction.Character.InWorldInteraction"

local function inWorldInteraction(civ)
    if not alive(civ) then return false end
    local ok, res = pcall(function()
        local t = {}
        civ:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do
            if x:get().TagName:ToString() == WI_TAG then return true end
        end
        return false
    end)
    return ok and res == true
end

local function isVehicleActor(a)
    if not alive(a) then return false end
    local vcls = resolve(P.vehicleClass)
    if not vcls then return false end
    local ok, r = pcall(function() return a:IsA(vcls) end)
    return ok and r == true
end

-- Veículo de um civil preso por attach (motorista/passageiro). Só conta veículo de verdade:
-- WISO/interação e montaria também usam attach e NÃO são banco de carro (bug: todo attach era
-- tratado como veículo, então o civil em interação "morria sentado" e nunca virava ragdoll).
local function vehicleOfAttachment(civ)
    if not alive(civ) then return nil end
    local par = nil
    pcall(function() par = civ:GetAttachParentActor() end)
    if not alive(par) then return nil end
    if isVehicleActor(par) then return par end
    local owner = nil
    pcall(function() owner = par.Owner end)
    if alive(owner) and isVehicleActor(owner) then return owner end
    local up = nil
    pcall(function() up = par:GetAttachParentActor() end)
    if alive(up) and isVehicleActor(up) then return up end
    return nil
end

-- Montaria do civil (cavaleiro preso por attach a um BP_MountableHorse_*). O cavalo é um pawn
-- próprio, com movimento e IA dele: soltar o cavaleiro em KeepWorld deixava o cavalo seguir em
-- frente e o corpo do cavaleiro "flutuando" para trás com a perna de fuga (bug ao vivo
-- 2026-11-28). Pawn é o critério principal (WISO/anchor nunca é pawn); o nome é reserva.
local function mountOfAttachment(civ)
    if not alive(civ) then return nil end
    local par = nil
    pcall(function() par = civ:GetAttachParentActor() end)
    if not alive(par) or isVehicleActor(par) then return nil end
    local pcls = resolve(P.pawnClass)
    local okP, isPawn = pcall(function() return pcls ~= nil and par:IsA(pcls) end)
    if okP and isPawn then return par end
    local name = nil
    pcall(function() name = par:GetClass():GetFName():ToString() end)
    if name and (name:find("Horse", 1, true) or name:find("Mount", 1, true)) then return par end
    return nil
end

-- Ator WISO do civil (função nativa do jogo). Retorna nil fora de interação.
local function getWorldInteraction(civ)
    if not alive(civ) then return nil end
    local lib = cdo(P.wiLibClass)
    if not lib then return nil end
    local wi = nil
    pcall(function() wi = lib:GetWorldInteractionFromParticipant(civ) end)
    return alive(wi) and wi or nil
end

-- Depois de soltar um civil do WISO (ou de um dismount), o jogo pode devolver o ator com o
-- controller sem pawn, movimento None e a montage da interação ainda atual. Repara só o que é
-- seguro e só para civil ambiental (quem chama já passou por isAmbientCivilian ou por kill/flee,
-- que também checam): missão nunca entra aqui. Retorna nil quando o controle está ok, ou o motivo.
local function repairCivilianControl(civ)
    if not alive(civ) then return "ator inválido" end
    local c = nil
    pcall(function() c = civ.Controller end)
    if not alive(c) then return "sem controller" end
    local pawn = nil
    pcall(function() pawn = c.Pawn end)
    if not valid(pawn) then
        -- Só repossui quando não há pawn nenhum, e só com a opção ligada (é o caminho mais
        -- invasivo; ligar depois de ver ao vivo que o release deixa o controller sem pawn).
        if CONFIG.REPAIR_WISO_POSSESS then
            local ok, err = pcall(function() c:Possess(civ) end)
            if CONFIG.LOG_HITS then
                log("controle: controller sem pawn; possess " .. (ok and "ok" or ("falhou: " .. tostring(err))))
            end
            if not alive(civ) then return "ator inválido" end
            pcall(function() pawn = c.Pawn end)
        end
        if not valid(pawn) then return "controller sem o pawn" end
    end
    local same = false
    pcall(function() same = pawn:GetAddress() == civ:GetAddress() end)
    if not same then return "controller com outro pawn" end   -- não rouba pawn (pode ser missão)
    pcall(function() civ:SetActiveState(true) end)
    local cm = nil
    pcall(function() cm = civ.CharacterMovement end)
    if valid(cm) and cm.MovementMode == 0 then pcall(function() cm:SetMovementMode(1, 0) end) end
    local cur = nil
    pcall(function() cur = civ:GetCurrentMontage() end)
    if valid(cur) then pcall(function() civ:StopAnimMontage(cur) end) end
    return nil
end

-- Tira o civil de uma interação sincronizada (libera o slot/anchor e para a animação do jogo).
-- Só é chamado para civis ambientais (quem chama já passou por isAmbientCivilian): missão/cinemática
-- continua intocada. ExitMode 5 = EH13AnimationSequenceExitMode::Emergency.
local function releaseInteraction(civ)
    if not CONFIG.RELEASE_INTERACTION or not alive(civ) then return false end
    local wi = getWorldInteraction(civ)
    local cp = objPath(civ)
    if wi then
        pcall(function() wi:ForceParticipantOutOfSlot(civ, 5) end)
        if CONFIG.LOG_HITS then log("WISO liberado: " .. (cp or "?")) end
        if not alive(civ) then return true end   -- a interação pode ter destruído/despawnado o ator
    end
    -- Preso a anchor que não é veículo (docking do WISO, montaria): solta em KeepWorld para o
    -- ragdoll/fuga funcionar. Veículo de verdade fica preso (pose sentada de morte é intencional).
    -- Montaria só chega aqui pela MORTE (cavaleiro cai); medo/fuga recusam montado antes
    -- (mountOfAttachment em threatenCivilian/fleeFrom).
    local par = nil
    pcall(function() par = civ:GetAttachParentActor() end)
    if alive(par) and not vehicleOfAttachment(civ) then
        pcall(function() civ:K2_DetachFromActor(1, 1, 1) end)
    end
    if not alive(civ) then return wi ~= nil end
    -- A interação pode ter deixado montagem/estado do jogo por cima: para a montage antes da nossa.
    local cur = nil
    pcall(function() cur = civ:GetCurrentMontage() end)
    if valid(cur) then pcall(function() civ:StopAnimMontage(cur) end) end
    pcall(function() civ:SetActiveState(true) end)
    -- Revalida o controle devolvido pela interação (movimento None, controller sem pawn, montage).
    -- Diagnóstico para o próximo teste: _G.MCC.fleeDiag[caminho] mostra se algo ainda bloqueia.
    if CONFIG.REPAIR_WISO_CONTROL then
        local why = repairCivilianControl(civ)
        if why then
            if cp then
                -- preserva o diagnóstico anterior (ex.: "tiro: fallback WISO ...") em vez de sumir
                local prev = S.fleeDiag[cp]
                S.fleeDiag[cp] = (prev and (prev .. "; ") or "") .. "WISO liberado, controle: " .. why
            end
            if CONFIG.LOG_HITS then log("WISO liberado, controle ainda: " .. why .. " (" .. (cp or "?") .. ")") end
        end
    end
    return wi ~= nil
end

local function blockedAbilityNames(asc)
    local names = {}
    pcall(function()
        for _, x in ipairs(asc:GetBlockedAbilityTags().GameplayTags or {}) do names[x:get().TagName:ToString()] = true end
    end)
    return names
end

local function consoleCmd(cmd)
    local k, p = cdo(P.ksl), getPlayer()
    if not (k and p) then return false end
    return pcall(function() k:ExecuteConsoleCommand(p, cmd, nil) end)
end

---------------------------------------------------------------------------------------
-- Modo de jogo e salvaguardas
---------------------------------------------------------------------------------------
local function inFreeRide()
    local asset, lib, cls, w = resolve(CONFIG.FREERIDE_DATALAYER), cdo(P.subsysLib), resolve(P.dlSubsysClass), getWorld()
    if not (asset and lib and cls and w) then return false end
    local ok, st = pcall(function()
        local sub = lib:GetWorldSubsystem(w, cls)
        if not valid(sub) then return -1 end
        return sub:GetDataLayerInstanceEffectiveRuntimeState(asset)
    end)
    return ok and st == 2      -- EDataLayerRuntimeState::Activated
end

local function inOpenWorld()
    local w = getWorld()
    local p = w and objPath(w) or ""
    return p:find(CONFIG.WORLD_MAP, 1, true) ~= nil
end

-- Cinemática / sequência roteirizada / input bloqueado pelo jogo: não age.
local function playerHasControl(pawn)
    local ok, res = pcall(function()
        local pc = pawn.Controller
        if not valid(pc) then return false end
        if pc.IsInputEnabled and not pc:IsInputEnabled() then return false end
        if pc:IsMoveInputIgnored() and pc:IsLookInputIgnored() then return false end
        return true
    end)
    if not ok then return true end   -- função ausente: não bloqueia por isso
    if not res then return false end
    local t = tagNames(pawn)
    if t["Character.InCinematic"] or t["Character.Cinematic"] then return false end
    return true
end

-- Civil comum do mundo vivo. Verificado ao vivo (Free Ride, 13 civis): todo civil ambiente tem
-- NPCSpawnDefinition (@0x780) genérica "DA_Spawner_Char_Civ_<Townsfolk|Paesant|Rural|Worker|...>",
-- vinda de um BP_Spawner_Char_Civ_* (ANeroNPCSpawner) ou de um BP_WISO* (interação de mundo).
-- Varredura da lista de assets (extracted/filelists/ALL_assets.txt, 27/11/2026) e do SDK:
--  * 64 definições civis ambientais ficam em /SpawnerDefinitions/Civilian/ (fora das subpastas de
--    facção). São cobertas por dano/medo.
--  * /SpawnerDefinitions/Civilian/{Guarda,MafiosiGuards,Spadaro,Torrisi,Galante}/ (22 definições)
--    são combatentes de facção (têm vida nativa, não são "civis do mundo vivo"): protegidos.
--  * /SpawnerDefinitions/Main/Secondary/DA_Spawner_Char_Civ_Cantastoria é personagem de história
--    apesar do prefixo Civ: protegido.
--  * DA_Spawner_Char_Civ_Male_Peasant_06_NOPANIC_Townsman (marca nopanic), DA_Spawner_ch03_...NoReact,
--    DA_Spawner_NOPANIC_..., DA_Spawner_Ch3_...: protegidos (roteiro/sem reação).
--  * Main/* (197), Puppet/* (103), Crowd/* (6): classes ANeroNPCCharacter/AH13PuppetCharacterBase/
--    AH13CrowdCharacterBase, fora de NeroCivilianCharacter e sem ragdoll do mod: protegidos.
-- O flag nativo bForceDisableReactions do NPCSpawnDefinition (SDK Nero.hpp:0x60) também recusa.
-- Na dúvida (sem definição), não age. Cache por caminho do civil.
local AMBIENT_EXCLUDE = { "nopanic", "noreact", "_ch0", "_ch1", "mission", "story", "cine" }
local AMBIENT_REQUIRE_DIR = "/SpawnerDefinitions/Civilian/"
local AMBIENT_EXCLUDE_DIRS = {
    "/SpawnerDefinitions/Main/", -- história/secundária (ex.: Cantastoria)
    "/Civilian/Guarda/",         -- facções/combatentes: vida nativa, fora do escopo
    "/Civilian/MafiosiGuards/",
    "/Civilian/Spadaro/",
    "/Civilian/Torrisi/",
    "/Civilian/Galante/",
}
S.ambient = {}   -- recarga: reavalia (o cache antigo podia ter falso negativo sem definição)

-- Ator do MafiaAllies (recrutável ou membro da gangue) NUNCA é tratado como civil:
-- não toma medo da arma, não foge e não emite civilian_threatened. É tag de ATOR
-- (MafiaAlliesMember/MafiaAllies), não gameplay tag; o MafiaAllies põe as duas no ator.
local function isAlliesActor(a)
    if not alive(a) then return false end
    local hit = false
    pcall(function()
        hit = a:ActorHasTag(FName("MafiaAlliesMember")) or a:ActorHasTag(FName("MafiaAllies"))
    end)
    return hit
end

-- Ator roteirizado por outro mod (tag de ATOR "MFR_Scripted", contrato Fatia A em
-- notes/jobs.md; ex.: passageiro do MafiaJobs). O MCC continua tratando como civil para tiro,
-- morte e eventos (civilian_threatened / civilian_killed), mas NÃO aplica a própria reação:
-- sem pânico, sem fuga sorteada, sem encolher. O dono do ator decide. Gates: fleeFrom (cobre
-- panicAround, pânico do tiro e a fuga sorteada da ameaça), panicCivilian e threatenCivilian.
local SCRIPTED_TAG = "MFR_Scripted"
local function isScriptedActor(a)
    if not alive(a) then return false end
    local hit = false
    pcall(function() hit = a:ActorHasTag(FName(SCRIPTED_TAG)) end)
    return hit == true
end

-- Hostil de evento do MafiaEvents (tag de ATOR "MFR_EventHostile"): é combatente, NUNCA civil.
-- Fora do MCC inteiro (medo, fuga, morte do MCC); matá-lo não emite civilian_killed.
local EVENT_HOSTILE_TAG = "MFR_EventHostile"
local function isEventHostile(a)
    if not alive(a) then return false end
    local hit = false
    pcall(function() hit = a:ActorHasTag(FName(EVENT_HOSTILE_TAG)) end)
    return hit == true
end

local function isAmbientCivilian(civ)
    if isAlliesActor(civ) then return false end
    if isEventHostile(civ) then return false end
    -- Roteirizado: elegível (morte/eventos) mesmo sem definição ambiental; a reação é filtrada
    -- nos gates acima.
    if isScriptedActor(civ) then return true end
    if not CONFIG.ONLY_AMBIENT_CIVILIANS then return true end
    local cp = objPath(civ)
    if cp and S.ambient[cp] ~= nil then return S.ambient[cp] end
    local ok, amb, cacheable, why = pcall(function()
        local def = civ.NPCSpawnDefinition
        if not valid(def) then return false, false, "sem definição" end   -- ainda não carregou: NÃO cacheia
        -- Flag nativa do jogo (NoReact/NoPanic). Lida como propriedade bool; falha = segue os nomes.
        local noReact = false
        pcall(function() if def.bForceDisableReactions == true then noReact = true end end)
        if noReact then return false, true, "reações desligadas (bForceDisableReactions)" end
        local n = def:GetFName():ToString()
        if n:sub(1, 20) ~= "DA_Spawner_Char_Civ_" then return false, true, "definição não-Civ" end
        local l = n:lower()
        for _, bad in ipairs(AMBIENT_EXCLUDE) do
            if l:find(bad, 1, true) then return false, true, "marca de roteiro: " .. bad end
        end
        -- Caminho do pacote: distingue as subpastas de facção e Main/Secondary de forma robusta
        -- (o nome sozinho não basta: Torrisi/Guarda também começam com DA_Spawner_Char_Civ_).
        local full = nil
        pcall(function() full = def:GetFullName() end)
        if type(full) == "string" then
            for _, bad in ipairs(AMBIENT_EXCLUDE_DIRS) do
                if full:find(bad, 1, true) then return false, true, "pasta protegida: " .. bad end
            end
            if not full:find(AMBIENT_REQUIRE_DIR, 1, true) then
                return false, true, "fora de Civilian/ (missão/roteiro)"
            end
        end
        return true, true, "ambiental"
    end)
    local res = ok and amb == true
    -- Cache positivo sempre; negativo só quando a definição existe e é definitivamente não-ambiental.
    -- Sem isso, um civil avaliado antes do NPCSpawnDefinition carregar ficava recusado para sempre
    -- (sintoma: "alguns NPCs" imunes, sem flesh hit/fuga/morte).
    if cp and (res or (ok and cacheable == true)) then S.ambient[cp] = res end
    if cp then
        if ok then S.ambientWhy[cp] = why or (res and "ambiental" or "não-ambiental")
        else S.ambientWhy[cp] = "erro ao ler a definição" end
    end
    return res
end

---------------------------------------------------------------------------------------
-- 1. Zonas que bloqueiam combate
---------------------------------------------------------------------------------------
local function zoneBlocksCombat(v)
    local blocks = false
    pcall(function() if valid(v.PlayerBlockedVerbs) then blocks = true end end)
    if not blocks then
        pcall(function()
            v.CharacterGameplayTags.GameplayTags:ForEach(function(_, e)
                if e:get().TagName:ToString():find("Ability.Blocked", 1, true) then blocks = true return true end
            end)
        end)
    end
    return blocks
end

local function neutralizeZones()
    local n = 0
    for _, v in ipairs(allActors(P.zoneClass)) do
        local p = objPath(v)
        if p and not S.zones[p] and zoneBlocksCombat(v) then
            if pcall(function() v:SetActorEnableCollision(false) end) then
                S.zones[p] = true
                n = n + 1
            end
        end
    end
    return n
end

-- Religa a colisão de TODAS as zonas de bloqueio presentes, inclusive as que um estado Lua anterior
-- (antes de uma recarga) tenha desligado e este estado não conheça.
local function restoreZones()
    for _, v in ipairs(allActors(P.zoneClass)) do
        if zoneBlocksCombat(v) then
            pcall(function()
                if not v:GetActorEnableCollision() then v:SetActorEnableCollision(true) end
            end)
        end
    end
    S.zones = {}
end

local function clearPlayerBlocks(pawn)
    local lib = cdo(P.abilityUtil)
    if not lib then return end
    local owned = tagNames(pawn)
    if owned["Ability.Blocked.Combat"] then
        try("UnblockPlayerCombat", function() lib:UnblockPlayerCombat(pawn) end)
    end
    if owned["Character.SwitchingItem"] or owned["Character.Holstering"] or owned["Character.Unholstering"] then return end
    local asc = pawn.AbilitySystemComponent
    if not valid(asc) then return end
    local b = blockedAbilityNames(asc)
    if b["Ability.Unholster"] or b["Ability.Aim"] or b["Ability.EquipShort"] or b["Ability.EquipLong"] then
        try("UnblockAllPlayerAbilities", function() lib:UnblockAllPlayerAbilities(pawn) end)
    end
end

---------------------------------------------------------------------------------------
-- 2. Mira em civil
---------------------------------------------------------------------------------------
local function getAimComponent(pawn)
    local cls = resolve(P.aimClass)
    if not cls then return nil end
    local ac = nil
    pcall(function()
        local pc = pawn.Controller
        if valid(pc) then ac = pc:GetComponentByClass(cls) end
    end)
    return valid(ac) and ac or nil
end

local function allowAimAtInnocents(pawn)
    local ac = getAimComponent(pawn)
    if not ac then return end
    pcall(function() if ac.InnocentDistanceCheck ~= 0 then ac.InnocentDistanceCheck = 0.0 end end)
    pcall(function() if ac.InnocentClassTypes:GetArrayNum() > 0 then ac.InnocentClassTypes:Empty() end end)
end

-- Restaura a distância com o valor padrão do jogo (um estado anterior pode ter deixado 0, então não
-- dá para confiar no valor lido). InnocentClassTypes volta só ao recarregar o mapa.
local function restoreAim(pawn)
    local ac = pawn and getAimComponent(pawn) or nil
    if ac then pcall(function() ac.InnocentDistanceCheck = CONFIG.AIM_INNOCENT_DIST_DEFAULT end) end
end

---------------------------------------------------------------------------------------
-- 5. Pânico com fuga (API pública _G.MCC_API)
---------------------------------------------------------------------------------------
local M = rawget(_G, "MCC_API") or {}
M.isScriptedActor = isScriptedActor -- tag MFR_Scripted (contrato Fatia A)
_G.MCC_API = M
M.CONFIG = CONFIG   -- leitura/ajuste em tempo real (menu, testes pela ponte)
-- Contrato com o MafiaCarTheft: true enquanto a animação de saque do MCC está rodando (a tecla E
-- do roubo de carro deve ceder nessa janela). Janela = duração da animação + 0,15 s.
M.isLooting = function() return now() < (S.lootBusyUntil or 0) end

local function setFreezeIgnoreDist(v)
    return consoleCmd(string.format("H13.CivFreeze.IgnoreDist %.0f", v))
end

function M.suspendCivilianFreeze(seconds)
    if not S.freeze.boosted then
        if setFreezeIgnoreDist(CONFIG.FREEZE_IGNORE_DIST_WHILE_FLEEING) then S.freeze.boosted = true end
    end
    S.freeze.untilT = math.max(S.freeze.untilT or 0, now() + (seconds or CONFIG.FLEE_SECONDS))
    local ms = math.floor(((seconds or CONFIG.FLEE_SECONDS) + 1) * 1000)
    ExecuteInGameThreadWithDelay(ms, function()
        if S.freeze.boosted and now() > (S.freeze.untilT or 0) and next(S.flee) == nil then
            setFreezeIgnoreDist(CONFIG.FREEZE_IGNORE_DIST_DEFAULT)
            S.freeze.boosted = false
        end
    end)
end

local function restoreFreezeIfDue(force)
    if S.freeze.boosted and (force or now() > (S.freeze.untilT or 0)) then
        setFreezeIgnoreDist(CONFIG.FREEZE_IGNORE_DIST_DEFAULT)
        S.freeze.boosted = false
    end
end

local function fleeDir(civ, l, tx, ty)
    local dx, dy = l.X - tx, l.Y - ty
    local len = math.sqrt(dx * dx + dy * dy)
    if len >= 50 then return dx / len, dy / len end
    local ok, f = pcall(function() return civ:GetActorForwardVector() end)
    if ok and f and (f.X * f.X + f.Y * f.Y) > 0.01 then
        local fl = math.sqrt(f.X * f.X + f.Y * f.Y)
        return -f.X / fl, -f.Y / fl
    end
    return 1, 0
end

-- Projeta um ponto no navmesh do mundo. Mesmo padrão verificado ao vivo em
-- tests/goto_wiso_nav.lua (NavigationSystemV1 CDO + K2_ProjectPointToNavigation com extensão).
-- Retorna o ponto projetado (tabela X/Y/Z) ou nil.
local function projectToNav(nav, w, p, extent)
    local out = {}
    local ok, r = pcall(function()
        return nav:K2_ProjectPointToNavigation(w, p, out, nil, nil,
            extent or { X = 500, Y = 500, Z = 1000 })
    end)
    if ok and r == true and type(out) == "table" and type(out.X) == "number"
        and type(out.Y) == "number" and type(out.Z) == "number" then
        return out
    end
    return nil
end

-- Filtro de navegação do controller, o MESMO usado pelo pathfollowing. TSubclassOf lido da
-- propriedade; se não der para ler, devolve nil (o engine aplica o filtro padrão do controller).
local function controllerNavFilter(ctrl)
    if not alive(ctrl) then return nil end
    local ok, f = pcall(function() return ctrl.DefaultNavigationFilterClass end)
    if ok and type(f) == "userdata" and usable(f) then return f end
    return nil
end

-- Memória de direções ruins por fuga: cone de FLEE_BAD_ANGLE_DEG, expira em FLEE_BAD_MEMORY_S.
-- A memória é por DIREÇÃO e por FAIXA DE DISTÂNCIA (maxD): uma perna curta recusada (a cerca
-- aumenta muito o desvio relativo) não impede a perna longa que contorna o mesmo obstáculo.
-- maxD nil = direção travada fisicamente (watchdog), vale para todas as distâncias.
-- Retorna true se alguma direção expirou (o cursor da varredura volta ao começo para revisitá-la).
local function pruneBadDirections(entry, t)
    local keep, removed = {}, false
    for _, b in ipairs(entry.bad or {}) do
        if type(b) == "table" and b.untilT and t < b.untilT then
            keep[#keep + 1] = b
        elseif type(b) == "table" then
            removed = true
        end
    end
    entry.bad = keep
    return removed
end

local function isBadDirection(entry, dx, dy, dist)
    local cosMax = math.cos(math.rad(CONFIG.FLEE_BAD_ANGLE_DEG))
    for _, b in ipairs(entry.bad or {}) do
        if type(b.dx) == "number" and type(b.dy) == "number"
            and dx * b.dx + dy * b.dy >= cosMax
            and (b.maxD == nil or (type(dist) == "number" and dist <= b.maxD)) then
            return true
        end
    end
    return false
end

local function addBadDirection(entry, dx, dy, maxD)
    if type(dx) ~= "number" or type(dy) ~= "number" then return end
    entry.bad = entry.bad or {}
    entry.bad[#entry.bad + 1] = {
        dx = dx, dy = dy,
        maxD = type(maxD) == "number" and maxD or nil,
        untilT = now() + CONFIG.FLEE_BAD_MEMORY_S,
    }
    while #entry.bad > 40 do table.remove(entry.bad, 1) end   -- 4 distâncias x 8 ângulos + folga
end

-- Lista fixa de candidatos (distância curta->longa, depois ângulos do leque). O índice fica em
-- entry.scan para a chamada seguinte continuar de onde esta parou, sem repetir a varredura.
local function fleeCandidateCount()
    return #CONFIG.FLEE_LEG_DISTANCES * #CONFIG.FLEE_ANGLES
end

local function fleeCandidateAt(idx)
    local nAng = #CONFIG.FLEE_ANGLES
    local di = math.floor((idx - 1) / nAng) + 1
    local ai = (idx - 1) % nAng + 1
    return CONFIG.FLEE_LEG_DISTANCES[di], CONFIG.FLEE_ANGLES[ai]
end

-- Escolhe um destino de fuga fora do alcance do perigo, validado no navmesh.
-- Tenta até CONFIG.FLEE_PATH_QUERIES (3) candidatos de path por chamada, em ordem de distância
-- curta->longa. Um path recusado NÃO encerra a chamada: as outras distâncias/ângulos são tentados,
-- e o cursor entry.scan faz o tick/retry seguinte continuar a varredura (não repetir tudo).
-- Retorna:
--   dest, usePath  -> perna aceita
--   nil, false     -> ainda há candidatos para tentar (não desistir)
--   nil, true      -> varreu todos os candidatos sem rota (pode encolher)
local function pickFleeDest(civ, ctrl, tx, ty, entry)
    local nav, w = cdo(P.nav), getWorld()
    if not (nav and w) then return nil, true end
    local l = civ:K2_GetActorLocation()
    -- Civil fora do navmesh (ex.: em cima de um prop/fora do mapa): não anda.
    local here = projectToNav(nav, w, { X = l.X, Y = l.Y, Z = l.Z })
    if not here then return nil, true end
    if math.sqrt((here.X - l.X) ^ 2 + (here.Y - l.Y) ^ 2) > CONFIG.FLEE_OFFMESH_MAX_CM then return nil, true end
    local dx, dy = fleeDir(civ, l, tx, ty)
    local filter = controllerNavFilter(ctrl)
    local t = now()
    -- Se alguma direção memorizada expirou, recomeça a varredura para poder revisitá-la.
    if pruneBadDirections(entry, t) then entry.scan = 1 end
    local total = fleeCandidateCount()
    local idx = entry.scan or 1
    if type(idx) ~= "number" or idx < 1 or idx > total then idx = 1 end
    local maxQueries = math.max(1, math.floor(tonumber(CONFIG.FLEE_PATH_QUERIES) or 3))
    local queries = 0
    while idx <= total do
        local d, deg = fleeCandidateAt(idx)
        idx = idx + 1
        local a = math.rad(deg)
        local rx, ry = dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a)
        if not isBadDirection(entry, rx, ry, d) then
            local raw = { X = l.X + rx * d, Y = l.Y + ry * d, Z = l.Z }
            local dest = projectToNav(nav, w, raw)
            if dest then
                local moved = math.sqrt((dest.X - raw.X) ^ 2 + (dest.Y - raw.Y) ^ 2)
                local straight = math.sqrt((dest.X - l.X) ^ 2 + (dest.Y - l.Y) ^ 2 + (dest.Z - l.Z) ^ 2)
                if moved <= CONFIG.FLEE_OFFMESH_MAX_CM and straight >= 100 then
                    local ok, good = pcall(function()
                        if not alive(civ) then return false end
                        local path = nav:FindPathToLocationSynchronously(w, l, dest, civ, filter)
                        if not (valid(path) and path:IsValid()) then return false end
                        if path:IsPartial() then return false end   -- parcial NUNCA vira perna reta
                        local len = path:GetPathLength()
                        return type(len) == "number" and len <= straight * CONFIG.FLEE_MAX_DETOUR
                            and len >= straight * 0.5
                    end)
                    queries = queries + 1
                    if ok and good then
                        entry.scan = 1                                  -- próxima perna recomeça do curto
                        entry.lastPick = { dist = d, deg = deg, straight = straight, rx = rx, ry = ry }
                        return dest, true
                    end
                    -- Path recusado: memoriza ESTA direção até esta distância e continua a chamada.
                    addBadDirection(entry, rx, ry, d)
                    if queries >= maxQueries then
                        entry.scan = idx
                        return nil, false
                    end
                end
            end
        end
    end
    entry.scan = 1
    if CONFIG.FLEE_DIRECT_FALLBACK then
        local fd = CONFIG.FLEE_FALLBACK_DIST
        return { X = l.X + dx * fd, Y = l.Y + dy * fd, Z = l.Z }, false
    end
    return nil, true
end

-- Corrida longa: depois de uma perna validada, tenta a MESMA direção a FLEE_CHAIN_EXTEND_CM.
-- Só aceita caminho COMPLETO no navmesh (parcial nunca vira perna reta) e desvio até
-- FLEE_MAX_DETOUR — a mesma regra anti-cerca. Recusar aqui NÃO memoriza a direção como ruim:
-- a perna curta já validada continua sendo usada (cerca do Pasquali intacta). O ganho é em
-- área aberta: um MoveTo longo em vez de parar a cada 300-1400 cm.
local function extendFleeDest(civ, ctrl, entry)
    local ext = tonumber(CONFIG.FLEE_CHAIN_EXTEND_CM) or 0
    local lp = entry.lastPick
    if ext <= 0 or type(lp) ~= "table" or type(lp.rx) ~= "number" or type(lp.ry) ~= "number" then return nil end
    if type(lp.dist) == "number" and ext <= lp.dist then return nil end
    local nav, w = cdo(P.nav), getWorld()
    if not (nav and w) then return nil end
    local l = civ:K2_GetActorLocation()
    local raw = { X = l.X + lp.rx * ext, Y = l.Y + lp.ry * ext, Z = l.Z }
    local dest = projectToNav(nav, w, raw)
    if not dest then return nil end
    local moved = math.sqrt((dest.X - raw.X) ^ 2 + (dest.Y - raw.Y) ^ 2)
    local straight = math.sqrt((dest.X - l.X) ^ 2 + (dest.Y - l.Y) ^ 2 + (dest.Z - l.Z) ^ 2)
    if moved > CONFIG.FLEE_OFFMESH_MAX_CM or straight < 200 then return nil end
    local filter = controllerNavFilter(ctrl)
    local ok, good = pcall(function()
        if not alive(civ) then return false end
        local path = nav:FindPathToLocationSynchronously(w, l, dest, civ, filter)
        if not (valid(path) and path:IsValid()) or path:IsPartial() then return false end
        local len = path:GetPathLength()
        return type(len) == "number" and len <= straight * CONFIG.FLEE_MAX_DETOUR and len >= straight * 0.5
    end)
    if ok and good then return dest end
    return nil
end

-- Uma perna de fuga. Retorna ok, motivo ("nodest" quando não há destino válido) e, nesse caso,
-- exhausted=true quando a varredura de candidatos terminou (senão ainda há candidatos).
local function fleeLeg(civ, entry)
    if not alive(civ) then return false end
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    if not alive(ctrl) then return false end
    local dest, usePath, exhausted = pickFleeDest(civ, ctrl, entry.tx, entry.ty, entry)
    if not (alive(civ) and alive(ctrl)) then return false end
    if not dest then
        entry.fails = (entry.fails or 0) + 1
        entry.lastUsePath = nil
        return false, "nodest", exhausted == true
    end
    -- Perna aceita: tenta estendê-la (corrida contínua). Se o caminho longo não for limpo,
    -- continua com a perna curta validada.
    entry.lastChain = "curta"
    if usePath == true then
        local long = extendFleeDest(civ, ctrl, entry)
        if long then dest, entry.lastChain = long, "longa" end
    end
    -- Crash 2026-11-27 18:30 (família do 15:41): a conversão do FVector de retorno de
    -- K2_GetActorLocation dentro do game thread derrubou o UE4SS (luaH_getshortstr ->
    -- convert_struct_to_lua_table). Reconfere o ator imediatamente antes da leitura; se ele
    -- morreu entre o destino e aqui, pula a perna (pcall não pega access violation).
    local loc = nil
    pcall(function()
        if not alive(civ) then return end
        loc = civ:K2_GetActorLocation()
    end)
    if not loc then
        entry.fails = (entry.fails or 0) + 1
        return false, "gone"
    end
    -- bAllowPartialPath = false (último argumento): caminho parcial não vira "anda reto até a
    -- cerca". O destino já foi projetado/validado; por isso não pedimos projeção ao engine.
    local ok, r = pcall(function()
        return ctrl:MoveToLocation(dest, CONFIG.FLEE_ARRIVE_CM or 60.0, false, usePath == true, false, false, nil, false)
    end)    entry.legs = entry.legs + 1
    local good = ok and r == 2    -- EPathFollowingRequestResult::RequestSuccessful
    entry.lastUsePath = usePath == true
    if good and entry.lastUsePath then
        entry.fails = 0             -- só uma perna pelo navmesh comprovada zera as falhas
    elseif not good then
        entry.fails = (entry.fails or 0) + 1
    end
    entry.dest = dest
    local dx, dy = dest.X - loc.X, dest.Y - loc.Y
    local len = math.sqrt(dx * dx + dy * dy)
    entry.legDX = len >= 1 and dx / len or nil
    entry.legDY = len >= 1 and dy / len or nil
    entry.progLoc = { X = loc.X, Y = loc.Y, Z = loc.Z }
    entry.progT = now()
    entry.sample = { x = loc.X, y = loc.Y, t = entry.progT }
    entry.slowSince = nil
    return good, good and "request" or "request_rejected"
end

-- Põe um civil em pânico e faz ele fugir de threatLoc {X,Y,Z}. true só com uma perna de fuga pelo
-- navmesh aceita; false quando não houve fuga (use outro fallback). Ignora civis de missão.
-- Diagnóstico da última chamada (lido pela ponte): _G.MCC.fleeDiag[caminho] = texto

-- Estado que impede a fuga agora mas passa sozinho (motorista recém-tirado do carro: ainda preso
-- ao veículo, sem controller possuindo o pawn, ou com o movimento desligado; civil em WISO: preso
-- ao anchor da interação).
local function fleeBlocker(civ)
    if not alive(civ) then return "ator inválido" end
    local why = nil
    pcall(function()
        local par = civ:GetAttachParentActor()
        if valid(par) then
            if vehicleOfAttachment(civ) then
                why = "preso a veículo " .. par:GetFName():ToString()
            else
                why = "preso a interação " .. par:GetFName():ToString()
            end
            return
        end
        local c = civ.Controller
        if not alive(c) then why = "sem controller" return end
        if c.Pawn == nil or not valid(c.Pawn) or c.Pawn:GetAddress() ~= civ:GetAddress() then why = "controller sem o pawn" return end
        local cm = civ.CharacterMovement
        if valid(cm) and cm.MovementMode == 0 then why = "movimento None" return end
    end)
    return why
end

-- Para o pedido de movimento do civil. Chamado em TODA remoção de entrada de fuga: sem isto o
-- MoveTo fica órfão e o civil segue andando depois do mod desistir dele.
local function stopFleeMovement(civ)
    if not alive(civ) then return end
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    if alive(ctrl) then pcall(function() ctrl:StopMovement() end) end
end

-- Uma tentativa de fuga. Retorna true se uma perna pelo navmesh foi aceita.
local function fleeAttempt(civ, p, entry)
    local blocker = fleeBlocker(civ)
    if blocker then
        -- Civil preso à interação: solta o anchor/animação do WISO e tenta de novo (o alvo é
        -- ambiental; missão já foi recusada em fleeFrom).
        if blocker:find("preso a interação", 1, true) then
            local addr = nil
            pcall(function() addr = civ:GetAddress() end)
            releaseInteraction(civ)
            civ = refetchCiv(civ, p, addr)
            if not alive(civ) then return false end
            blocker = fleeBlocker(civ)
        end
        -- Movimento None / controller sem pawn (release de WISO, dismount): repara o que é seguro
        -- (SetActiveState, Walking, StopAnimMontage; possessão só se CONFIG.REPAIR_WISO_POSSESS).
        if blocker == "movimento None" or blocker == "controller sem o pawn" then
            repairCivilianControl(civ)
            if not alive(civ) then return false end
            blocker = fleeBlocker(civ)
        end
        if blocker then
            S.fleeDiag[p] = "bloqueado: " .. blocker
            return false
        end
    end
    local ctrl = civ.Controller
    pcall(function() ctrl:ForceToPanic(CONFIG.PANIC_RUN_AWAY, CONFIG.PANIC_DESPAWN_OUT_OF_SIGHT) end)
    local ok, why, exhausted = fleeLeg(civ, entry)
    if not ok and why == "nodest" and exhausted then
        S.fleeDiag[p] = string.format("sem rota: varredura esgotada (falhas=%d)", entry.fails or 0)
    else
        local lp = entry.lastPick
        local pick = lp and string.format(" pick=%.0fcm/%.0fdeg", lp.dist, lp.deg) or ""
        S.fleeDiag[p] = string.format("perna ok=%s navmesh=%s falhas=%d scan=%s%s", tostring(ok),
            tostring(entry.lastUsePath), entry.fails or 0, tostring(entry.scan or 1), pick)
    end
    return ok and entry.lastUsePath == true
end

-- Novas tentativas espaçadas (0,4 a 4 s) para o caso do motorista recém-saído do carro.
local FLEE_RETRY_MS = { 400, 800, 1500, 2500, 4000 }
local function scheduleFleeRetries(p, entry)
    local function attempt(i)
        if not S.flee[p] or S.flee[p] ~= entry or S.dead[p] then return end
        -- A fuga já começou (perna aceita, saída do veículo concluída ou assumida pelo updateFlee):
        -- um retry atrasado NÃO pode reemitir perna/ForceToPanic (era parada/arranque visível).
        if not entry.pending then return end
        local civ = civsByPath({ [p] = true })[p]
        if not alive(civ) then S.flee[p] = nil return end
        if fleeAttempt(civ, p, entry) then
            entry.pending = false
            entry.awaitExit = nil
            entry.exitUntilT = nil
            return
        end
        if FLEE_RETRY_MS[i + 1] then
            ExecuteInGameThreadWithDelay(FLEE_RETRY_MS[i + 1] - FLEE_RETRY_MS[i], function() try("fleeRetry", attempt, i + 1) end)
        else
            entry.pending = false
        end
    end
    ExecuteInGameThreadWithDelay(FLEE_RETRY_MS[1], function() try("fleeRetry", attempt, 1) end)
end

-- Põe um civil em pânico e faz ele fugir de threatLoc {X,Y,Z}.
-- Retorna true quando a fuga saiu (perna pelo navmesh aceita) OU quando o civil está num estado
-- passageiro (saindo de veículo, sem controller por um instante, fora do navmesh) e o módulo vai
-- tentar de novo sozinho por até 4 s. Retorna false só quando não vai fugir (morto, de missão,
-- inválido). M.isFleeing(civ) diz se a fuga está de fato em andamento.
function M.fleeFrom(civ, threatLoc)
    if not alive(civ) or not threatLoc then return false end
    if isAlliesActor(civ) then return false end
    local p = objPath(civ)
    if isScriptedActor(civ) then
        if p then S.fleeDiag[p] = "recusado: MFR_Scripted (o dono do ator reage)" end
        return false
    end
    if not isAmbientCivilian(civ) then
        -- Diagnóstico do próximo teste: por que um NPC (ex.: em WISO) foi ignorado.
        if p then S.fleeDiag[p] = "recusado: definição não-ambiental (missão/roteiro)" end
        return false
    end
    if not p or S.dead[p] then
        if p and S.dead[p] then S.fleeDiag[p] = "recusado: morto" end
        return false
    end
    -- Cavaleiro: não solta da sela para correr a pé (o cavalo seguia e o corpo flutuava atrás).
    if mountOfAttachment(civ) then
        S.fleeDiag[p] = "recusado: montado"
        return false
    end
    -- JÁ EM FUGA: só atualiza a ameaça/tempo. Nada de StopMovement, ForceToPanic nem recomeço da
    -- sequência de pernas — era isto que fazia o civil "correr e parar" a cada tiro de NPC (o
    -- pânico roda a cada 0,5 s durante fogo cruzado e antes recriava a entrada do zero).
    local running = S.flee[p]
    if running then
        running.tx, running.ty = threatLoc.X, threatLoc.Y
        running.untilT = math.max(running.untilT or 0, now() + CONFIG.FLEE_SECONDS)
        M.suspendCivilianFreeze(CONFIG.FLEE_SECONDS)
        if running.awaitExit and vehicleOfAttachment(civ) == nil then
            running.awaitExit = nil
            running.pending = false
            running.fails = 0
        end
        S.fleeDiag[p] = "fuga em andamento: ameaça atualizada"
        return true
    end
    -- Alvejado/ameaçado em interação: libera o WISO antes de tentar fugir (senão a animação da
    -- interação continua por cima e o civil "ignora" o tiro, mesmo sem attach).
    local addr = nil
    pcall(function() addr = civ:GetAddress() end)
    local released = false
    if CONFIG.RELEASE_INTERACTION and inWorldInteraction(civ) then
        releaseInteraction(civ)
        released = true
    end
    if released then
        -- A saída do WISO pode condenar/destruir o ator no mesmo tick: re-busca por caminho+endereço
        -- antes de qualquer leitura e só tenta a perna no tick seguinte (nunca usa o UObject guardado).
        civ = refetchCiv(civ, p, addr)
        if not alive(civ) then return false end
    end
    if not alive(civ) then return false end
    -- Substituir uma fuga em andamento: o pedido antigo não pode ficar órfão.
    if S.flee[p] then stopFleeMovement(civ) end
    M.suspendCivilianFreeze(CONFIG.FLEE_SECONDS)
    local entry = { tx = threatLoc.X, ty = threatLoc.Y, legs = 0, fails = 0, untilT = now() + CONFIG.FLEE_SECONDS }
    S.flee[p] = entry
    if released then
        entry.pending = true
        ExecuteInGameThreadWithDelay(CONFIG.FLEE_AFTER_RELEASE_DELAY_MS or 50, function()
            try("fleeAfterRelease", function()
                local e = S.flee[p]
                if e ~= entry or S.dead[p] then return end
                local c2 = civsByPath({ [p] = true })[p]
                if not alive(c2) then S.flee[p] = nil return end
                if fleeAttempt(c2, p, entry) then entry.pending = false return end
                scheduleFleeRetries(p, entry)
            end)
        end)
        return true
    end
    if fleeAttempt(civ, p, entry) then return true end
    entry.pending = true
    scheduleFleeRetries(p, entry)
    return true
end

-- true se o civil tem uma fuga ativa com perna aceita pelo navmesh (não só agendada).
function M.isFleeing(civ)
    local p = alive(civ) and objPath(civ) or nil
    local e = p and S.flee[p]
    return e ~= nil and not e.pending and e.lastUsePath == true
end

function M.panicCivilian(controller)
    if not alive(controller) then return false end
    local pawn = nil
    pcall(function() pawn = controller.Pawn end)
    if alive(pawn) and isScriptedActor(pawn) then return false end -- MFR_Scripted: sem pânico
    return pcall(function() controller:ForceToPanic(CONFIG.PANIC_RUN_AWAY, CONFIG.PANIC_DESPAWN_OUT_OF_SIGHT) end)
end

function M.panicAround(loc, radius, exceptPath)
    if not CONFIG.PANIC then return 0 end
    local r2, n = (radius or CONFIG.PANIC_RADIUS) ^ 2, 0
    for _, c in ipairs(allActors(P.civCtrlClass)) do
        if n >= CONFIG.FLEE_MAX_CIVS then break end
        -- O fleeFrom de um civil pode soltar um WISO e destruir outro ator da lista no mesmo
        -- tick; revalida o controller antes de ler Pawn (pcall não protege access violation).
        if alive(c) then
            local pawn = nil
            pcall(function() pawn = c.Pawn end)
            if alive(pawn) then
                local pp = objPath(pawn)
                local inVehicle = vehicleOfAttachment(pawn) ~= nil
                if pp and pp ~= exceptPath and not S.dead[pp] and not inVehicle
                    and not isAlliesActor(pawn) then
                    local ok, pl = pcall(function() return pawn:K2_GetActorLocation() end)
                    if ok and vdist2(pl, loc) <= r2 then
                        -- Civil já em fuga: fleeFrom só ATUALIZA a ameaça/tempo (não reinicia a
                        -- perna nem conta como pânico novo).
                        local already = S.flee[pp] ~= nil
                        if M.fleeFrom(pawn, loc) and not already then n = n + 1 end
                    end
                end
            end
        end
    end
    return n
end

-- Jogo pausado (janela sem foco, menu): o movimento não anda; o watchdog de travamento daria
-- falso positivo. Só o watchdog é ignorado (a entrada continua guardada até despausar).
local function gamePaused()
    local gs, w = cdo(P.statics), getWorld()
    if not (gs and w) then return false end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

-- Definida na seção 6 (medo); a fuga sem saída também faz o civil encolher.
local cowerCivilian

-- Fim de fuga sem saída: para o pedido, entra em pânico parado e encolhe (GA_PanicInPlace).
-- A ability só ativa depois que o estado de pânico entra (verificado ao vivo), por isso a
-- segunda tentativa depois de 900 ms.
local function giveUpFlee(civ, p, reason)
    local e = S.flee[p]
    -- Ainda andando numa perna válida: NÃO desiste nem encolhe (só com ele realmente parado).
    local ctrl = nil
    if alive(civ) then pcall(function() ctrl = civ.Controller end) end
    if alive(ctrl) then
        local status = -1
        pcall(function() status = ctrl:GetMoveStatus() end)
        if status == 3 then return end   -- EPathFollowingStatus::Moving
    end
    S.flee[p] = nil
    if not alive(civ) then return end
    if alive(ctrl) then
        pcall(function() ctrl:StopMovement() end)
        pcall(function() ctrl:ForceToPanic(false, false) end)
    end
    if not cowerCivilian(civ) then
        ExecuteInGameThreadWithDelay(900, function()
            try("fleeCower", function()
                if S.dead[p] or S.flee[p] then return end
                local c2 = civsByPath({ [p] = true })[p]
                if alive(c2) then cowerCivilian(c2) end
            end)
        end)
    end
    S.fleeDiag[p] = string.format("sem saída: encolheu (%s; pernas travadas=%d, falhas=%d)",
        reason or "sem rota", e and e.stuck or 0, e and e.fails or 0)
end

local function updateFlee()
    -- Pausado: não expira nem mede travamento (o relógio do jogo está parado).
    if gamePaused() then return end
    local t = now()
    local found = civsByPath(S.flee)
    for p, e in pairs(S.flee) do
        local civ = found[p]
        local ctrl = nil
        if alive(civ) then pcall(function() ctrl = civ.Controller end) end
        local remove = false
        if not civ or S.dead[p] or t > e.untilT or (e.legs or 0) >= CONFIG.FLEE_MAX_LEGS then
            remove = true
        end
        -- Saída do veículo (motorista ameaçado): no TICK em que ele solta do assento a fuga começa
        -- aqui mesmo (updateFlee roda todo tick com fuga ativa) — sem esperar retry e sem ficar
        -- parado na porta. Consumido uma vez; se o dismount estourar, o force-exit assume.
        local justExited = false
        if not remove and e.awaitExit then
            if vehicleOfAttachment(civ) == nil then
                e.awaitExit = nil
                e.pending = false
                e.fails = 0
                justExited = true
            elseif t > (e.exitUntilT or 0) then
                e.awaitExit = nil
                e.pending = false
            end
        end
        if remove then
            -- fim do laço: para o movimento e apaga a entrada
        elseif e.pending then
            -- tentativas agendadas cuidam desta entrada
        elseif justExited then
            -- Motorista que acabou de soltar do assento: ForceToPanic UMA vez + primeira perna,
            -- aqui no mesmo tick. Se falhar, as retries (pending) continuam.
            if not fleeAttempt(civ, p, e) then
                e.pending = true
                scheduleFleeRetries(p, e)
            end
        else
            local status = -1
            if alive(ctrl) then pcall(function() status = ctrl:GetMoveStatus() end) end
            if status == 0 then   -- EPathFollowingStatus::Idle: chegou ou parou
                local ok, why, exhausted = fleeLeg(civ, e)
                if not ok and why == "nodest" and exhausted then
                    -- Só desiste depois de varrer TODAS as distâncias/ângulos; se ainda há
                    -- candidatos, o próximo tick continua a varredura (não encolhe cedo).
                    giveUpFlee(civ, p, "varredura esgotada")
                end
            elseif status == 3 then   -- EPathFollowingStatus::Moving: watchdog de travamento
                local l = nil
                pcall(function() l = civ:K2_GetActorLocation() end)
                if l then
                    local s = e.sample
                    if s and s.t and t - s.t >= 0.1 then
                        local moved = math.sqrt((l.X - s.x) ^ 2 + (l.Y - s.y) ^ 2)
                        local speed = moved / (t - s.t)
                        if speed < CONFIG.FLEE_STUCK_SPEED then
                            e.slowSince = e.slowSince or t
                        else
                            e.slowSince = nil
                        end
                        if e.slowSince and t - e.slowSince >= CONFIG.FLEE_STUCK_SECONDS then
                            -- Travado (cerca/parede): para, memoriza a direção (todas as distâncias)
                            -- e tenta outra perna; o encolher fica para FLEE_MAX_STUCK_LEGS pernas.
                            if alive(ctrl) then pcall(function() ctrl:StopMovement() end) end
                            addBadDirection(e, e.legDX, e.legDY)
                            e.stuck = (e.stuck or 0) + 1
                            e.slowSince = nil
                            e.sample = nil
                            e.scan = 1
                            if e.stuck >= CONFIG.FLEE_MAX_STUCK_LEGS then
                                giveUpFlee(civ, p, string.format("%d pernas travadas", e.stuck))
                            else
                                local ok2, why2, exhausted2 = fleeLeg(civ, e)
                                if not ok2 and why2 == "nodest" and exhausted2 then
                                    giveUpFlee(civ, p, "varredura esgotada após travamento")
                                end
                            end
                        end
                    end
                    if S.flee[p] == e then e.sample = { x = l.X, y = l.Y, t = t } end
                end
            elseif status == -1 then
                remove = true
            end
        end
        if remove then
            stopFleeMovement(civ)
            S.flee[p] = nil
        end
    end
    if next(S.flee) == nil then restoreFreezeIfDue(false) end
end

---------------------------------------------------------------------------------------
-- 3/4. Morte do civil
---------------------------------------------------------------------------------------
local MONTAGE_DIR = "/Game/Nero/Anims/Game/Male/Shared/Death/"
local MONTAGES = {
    f = "AM_male_1h_alert_death_fatal_f_chest", b = "AM_male_1h_alert_death_fatal_b_chest",
    l = "AM_male_1h_alert_death_fatal_l_chest", r = "AM_male_1h_alert_death_fatal_r_chest",
    hf = "AM_male_1h_alert_death_fatal_f_head", hb = "AM_male_1h_alert_death_fatal_b_head",
    hl = "AM_male_1h_alert_death_fatal_l_head", hr = "AM_male_1h_alert_death_fatal_r_head",
}

local function loadMontage(name)
    return resolveOrLoad(MONTAGE_DIR .. name .. "." .. name)
end

local SEATED_DIR = "/Game/Nero/Anims/Game/Male/Shared/Vehicle/"
-- Poses escolhidas por medição ao vivo (cabeça no referencial do carro, motorista de uma Dufort
-- Camionette): estas são as que mais tombam para a frente, sobre o volante (frente +61 a +87 cm,
-- z -40 a -86 cm em relação às variantes mais eretas).
CONFIG.SEATED_DEATH_POSES = CONFIG.SEATED_DEATH_POSES or {
    "AS_hero_car_nw_death_pass_left_v6", "AS_hero_car_nw_death_pass_left_v7",
    "AS_hero_car_nw_death_pass_right_v5", "AS_hero_car_nw_death_pass_right_v6",
}

local function hitSide(civ, from)
    local ok, side = pcall(function()
        local loc, fwd, right = civ:K2_GetActorLocation(), civ:GetActorForwardVector(), civ:GetActorRightVector()
        local dx, dy = from.X - loc.X, from.Y - loc.Y
        local f, r = dx * fwd.X + dy * fwd.Y, dx * right.X + dy * right.Y
        if math.abs(f) >= math.abs(r) then return f >= 0 and "f" or "b" end
        return r >= 0 and "r" or "l"
    end)
    return ok and side or "f"
end

-- Ragdoll de um civil pelo caminho, revalidando tudo na hora (pode ter sido chamado com atraso).
local function ragdollByPath(p, velocity, civ)
    if not alive(civ) then civ = civsByPath({ [p] = true })[p] end
    if not alive(civ) then return end
    local mesh = nil
    pcall(function() mesh = civ.Mesh end)
    if not valid(mesh) then return end
    local ok, already = pcall(function() return civ:IsRagdollActivated() end)
    if not ok or already then return end
    try("EnableRagdoll", function() civ:EnableRagdoll(FName(CONFIG.RAGDOLL_PELVIS), FName(CONFIG.RAGDOLL_PROFILE)) end)
    if alive(civ) and valid(mesh) then
        if velocity then
            pcall(function() mesh:SetAllPhysicsLinearVelocity(velocity, true) end)
        else
            -- Corpo que morre a pé ou sai do carro (dismount/teleporte do roubo): o ragdoll nasce
            -- PARADO. Sem isto, a velocidade residual da pose/teleporte vira o "deslize" visto no
            -- corpo do NPC saindo do veículo.
            pcall(function() mesh:SetAllPhysicsLinearVelocity({ X = 0, Y = 0, Z = 0 }, false) end)
        end
    end
end

local function pauseBrain(civ)
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    if alive(ctrl) then
        pcall(function() ctrl:StopMovement() end)
        pcall(function() ctrl:AddBrainPauseTag(FName("MCC_Dead"), civ, true) end)
    end
    -- Zera a velocidade do CharacterMovement: velocidade residual de corrida/saída do veículo
    -- empurrava o corpo durante a montage de morte (o "deslize" no chão/porta).
    pcall(function()
        local cm = civ.CharacterMovement
        if valid(cm) then cm:StopMovementImmediately() end
    end)
end

-- Corpo que estava no veículo e saiu (dismount do roubo de carro, porta, etc.): agora vira ragdoll.
local function updateSeatedBodies()
    local wanted = {}
    for p, d in pairs(S.dead) do if d.inVehicle then wanted[p] = true end end
    if next(wanted) == nil then return end
    local found = civsByPath(wanted)
    for p in pairs(wanted) do
        local c = found[p]
        if not c then
            S.dead[p].inVehicle = nil
        else
            -- Só continua sentado se ainda está preso a um veículo de verdade. Um estado anterior
            -- pode ter marcado inVehicle por engano (WISO/anchor/attach qualquer): solta e ragdoll.
            if not vehicleOfAttachment(c) then
                S.dead[p].inVehicle = nil
                local addr = nil
                pcall(function() addr = c:GetAddress() end)
                releaseInteraction(c)
                -- O release pode condenar/destruir o corpo: re-busca por caminho+endereço antes de
                -- tocar malha/ragdoll (ragdollByPath revalida de novo por dentro).
                local c2 = refetchCiv(c, p, addr)
                if c2 then
                    if alive(c2) then pcall(function() c2.Mesh:SetAnimationMode(0, false) end) end -- volta ao ABP
                    ragdollByPath(p, nil, c2)
                end
            end
        end
    end
end

-- true se o civil morreu sentado num veículo e ainda está preso a ele. O dismount nativo
-- (DismountCharacterFromVehicle) NÃO tira esse corpo (verificado: fica preso, a malha está na pose
-- de morte e a IA pausada); use H13SeatsComponent:ExitSeatAndTeleportOut (verificado: solta, e o
-- módulo liga o ragdoll sozinho em até 0,5 s).
function M.isDeadInVehicle(civ)
    if not alive(civ) then return false end
    local p = objPath(civ)
    local d = p and S.dead[p]
    if not (d and d.inVehicle) then return false end
    return vehicleOfAttachment(civ) ~= nil
end

-- Corpo da morte, já fora da interação (quando havia). Revalida o ator na entrada; o chamador
-- pode ter esperado 1 tick (marked=true: S.dead[p] já foi posto para o mesmo alvo não contar
-- duas vezes) e re-buscado o ator por caminho+endereço.
-- from: posição do atirador (escolhe a montage); velocity: velocidade do ragdoll (atropelamento)
-- byPlayer (opcional): autor conhecido. Atropelamento passa true/false (carro do jogador ou não);
-- o MafiaPolice ignora civilian_killed com byPlayer == false. nil = desconhecido (tiro etc.).
local function killCivilianCore(civ, p, from, isHead, velocity, cause, marked, byPlayer)
    if not alive(civ) then return end
    if not isAmbientCivilian(civ) then return end
    if not marked and S.dead[p] then return end
    local okLoc, civLoc = pcall(function() return civ:K2_GetActorLocation() end)
    if not okLoc or not civLoc then return end

    -- Morto dentro de veículo (motorista/passageiro preso ao assento): nada de ragdoll nem colisão
    -- enquanto estiver preso (bug visto: o corpo "voava" do carro). Montage de morte sentado do jogo
    -- e pose congelada no fim; o ragdoll só vem se o corpo sair do carro (dismount do roubo, etc.).
    -- Só veículo DE VERDADE: WISO/montaria também usam attach e antes caíam aqui por engano.
    local vehicle = vehicleOfAttachment(civ)
    if vehicle then
        S.dead[p] = { looted = false, inVehicle = true }
        pauseBrain(civ)
        -- As mortes sentado do jogo (AS/AM_hero_car_nw_death_pass_*) são poses de 1 quadro (0,033 s);
        -- a montage não segura a pose no ABP do civil (verificado: termina na hora). Toca a pose como
        -- animação única da malha (PlayAnimation, sem loop): a malha fica nela até o ragdoll.
        local len = 0
        local name = CONFIG.SEATED_DEATH_POSES[math.random(#CONFIG.SEATED_DEATH_POSES)]
        local seq = resolve(SEATED_DIR .. name .. "." .. name)
        if seq and alive(civ) then
            pcall(function()
                local mesh = civ.Mesh
                if valid(mesh) then
                    -- sem isto, fora da tela a pose não é aplicada (visto: cabeça parada até ligar)
                    mesh.VisibilityBasedAnimTickOption = 0   -- AlwaysTickPoseAndRefreshBones
                    mesh:PlayAnimation(seq, false); len = seq:GetPlayLength()
                end
            end)
        end
        local vp = objPath(vehicle)
        emit("civilian_killed", { victim = civ, cause = velocity and "runover" or (cause == "tiro" and "shot" or (cause or "other")),
            location = { X = civLoc.X, Y = civLoc.Y, Z = civLoc.Z }, vehicle = vehicle, inVehicle = true,
            byPlayer = byPlayer })
        local n = M.panicAround(civLoc, CONFIG.PANIC_RADIUS, p)
        if CONFIG.LOG_HITS then
            log(string.format("civil morto no veículo (%s): %s em %s, montage %.2fs, %d civis em pânico",
                cause or "?", p:match("[^.]+$") or p, vp and vp:match("[^.]+$") or "?", len, n))
        end
        return
    end

    S.dead[p] = { looted = false }
    pauseBrain(civ)

    local len = 0
    if CONFIG.USE_DEATH_MONTAGE and from and not velocity and alive(civ) then
        local m = loadMontage(MONTAGES[(isHead and "h" or "") .. hitSide(civ, from)] or MONTAGES.f)
        if m and alive(civ) then
            local ok, r = pcall(function() return civ:PlayAnimMontage(m, 1.0, FName("None")) end)
            if ok and type(r) == "number" then len = r end
        end
    end
    if len > 0 then
        local ms = math.min(math.floor(len * 1000 * CONFIG.MONTAGE_RAGDOLL_FRACTION), CONFIG.MONTAGE_RAGDOLL_MAX_MS)
        ExecuteInGameThreadWithDelay(ms, function() try("ragdoll", ragdollByPath, p, nil) end)
    else
        ragdollByPath(p, velocity, civ)
    end

    local kind = velocity and "runover" or (cause == "tiro" and "shot" or (cause or "other"))
    emit("civilian_killed", { victim = civ, cause = kind, location = { X = civLoc.X, Y = civLoc.Y, Z = civLoc.Z },
        byPlayer = byPlayer })
    local n = M.panicAround(civLoc, CONFIG.PANIC_RADIUS, p)
    if CONFIG.LOG_HITS then
        log(string.format("civil morto (%s): %s, montage %.2fs, %d civis em pânico", cause or "?", p:match("[^.]+$") or p, len, n))
    end
end

-- API pública. Civil em interação sincronizada (WISO): sai da interação ANTES da morte (a
-- interação mantém animação/estado do jogo e pode prender o corpo a um anchor). Depois do
-- release o ator pode ser destruído/condenado no mesmo tick: marca a morte (o mesmo alvo não
-- conta duas vezes), adia 1 tick e re-busca por caminho+endereço antes de tocar mesh/montage/
-- ragdoll. Nenhuma UFunction é chamada no participante recém-liberado neste tick.
function M.killCivilian(civ, from, isHead, velocity, cause, byPlayer)
    if not alive(civ) then return end
    if not isAmbientCivilian(civ) then return end
    local p = objPath(civ)
    if not p or S.dead[p] then return end
    local addr = nil
    pcall(function() addr = civ:GetAddress() end)
    if S.flee[p] then stopFleeMovement(civ) end
    S.flee[p] = nil

    local par0 = nil
    pcall(function() par0 = civ:GetAttachParentActor() end)
    if CONFIG.RELEASE_INTERACTION and (inWorldInteraction(civ) or (alive(par0) and not vehicleOfAttachment(civ))) then
        releaseInteraction(civ)
        S.dead[p] = S.dead[p] or { looted = false }   -- reserva: segundo tiro/atropelamento no mesmo alvo não conta
        local fromCopy = from and { X = from.X, Y = from.Y, Z = from.Z } or nil
        ExecuteInGameThreadWithDelay(CONFIG.KILL_AFTER_RELEASE_DELAY_MS or 50, function()
            try("killAfterRelease", function()
                local c2 = refetchCiv(nil, p, addr)
                if not c2 then
                    if CONFIG.LOG_HITS then
                        log("civil saiu da interação e não existe mais: " .. (p:match("[^.]+$") or p))
                    end
                    return
                end
                killCivilianCore(c2, p, fromCopy, isHead, velocity, cause, true, byPlayer)
            end)
        end)
        return
    end
    killCivilianCore(civ, p, from, isHead, velocity, cause, false, byPlayer)
end

local function onCivilianShot(civ, from, isHead)
    local p = objPath(civ)
    if not p or S.dead[p] then return end
    S.hits[p] = (S.hits[p] or 0) + 1
    if isHead or S.hits[p] >= CONFIG.HITS_TO_KILL then
        M.killCivilian(civ, from, isHead, nil, "tiro")
    else
        M.fleeFrom(civ, from)
    end
end

-- Impacto de carne: a malha do civil é NoCollision e o tiro batia no capsule. Liga a consulta da
-- malha só no canal do tiro e faz o capsule ignorar esse canal (verificado: hit em CharacterMesh0,
-- bone spine_04, PM_Flesh_01_a1). Reaplicado a cada passada (a significância desliga de novo).
-- EXCEÇÃO verificada ao vivo: civil em WorldInteraction tem a malha com resposta 2 no canal, mas o
-- trace do tiro não a acerta (malha skinned/batched do WISO). Nesses, o capsule volta a bloquear o
-- canal para o tiro registrar; a morte libera a interação e o ragdoll assume.
local function enableFleshHits()
    if not CONFIG.FLESH_HITS then return end
    local ch = CONFIG.WEAPON_TRACE_CHANNEL
    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
        local cp = objPath(civ)
        if cp and not S.dead[cp] and isAmbientCivilian(civ) then
            -- WISO e montaria (attach que não é veículo) usam o capsule no canal do tiro: a malha
            -- skinned/batched da cena não é fonte confiável de hit; o capsule é. Fora disso, capsule
            -- Ignore + malha Block mantém o impacto de carne.
            local interact = inWorldInteraction(civ)
            if not interact then
                local par = nil
                pcall(function() par = civ:GetAttachParentActor() end)
                interact = alive(par) and not vehicleOfAttachment(civ)
            end
            local ok = pcall(function()
                local mesh, cap = civ.Mesh, civ.CapsuleComponent
                if not (valid(mesh) and valid(cap)) then error("sem malha/capsule") end
                if not civ:GetActorEnableCollision() then civ:SetActorEnableCollision(true) end
                if mesh:GetCollisionEnabled() == 0 then mesh:SetCollisionEnabled(1) end   -- QueryOnly
                if mesh:GetCollisionResponseToChannel(ch) ~= 2 then mesh:SetCollisionResponseToChannel(ch, 2) end
                local want = interact and 2 or 0
                if interact and cap:GetCollisionEnabled() == 0 then cap:SetCollisionEnabled(3) end -- QueryAndPhysics
                if cap:GetCollisionResponseToChannel(ch) ~= want then cap:SetCollisionResponseToChannel(ch, want) end
            end)
            if ok then S.meshed[cp] = true end
            if interact then
                -- Snapshot para o próximo teste ao vivo (ler _G.MCC.wiso[caminho] pela ponte):
                -- mostra por que um civil em WISO pode ignorar tiro/fuga (collision, controller,
                -- pawn, movimento, attach). Somente leitura; atualizado junto com a passada de 1 s.
                local snap = { t = now() }
                local cap, mesh = nil, nil
                pcall(function() cap, mesh = civ.CapsuleComponent, civ.Mesh end)
                if valid(cap) then
                    pcall(function() snap.capR14 = cap:GetCollisionResponseToChannel(ch) end)
                    pcall(function() snap.capEnabled = cap:GetCollisionEnabled() end)
                end
                if valid(mesh) then
                    pcall(function() snap.meshR14 = mesh:GetCollisionResponseToChannel(ch) end)
                    pcall(function() snap.meshEnabled = mesh:GetCollisionEnabled() end)
                end
                pcall(function()
                    local par = civ:GetAttachParentActor()
                    snap.attach = valid(par) and par:GetFName():ToString() or nil
                end)
                pcall(function()
                    local c = civ.Controller
                    snap.ctrl = alive(c)
                    snap.ctrlPawn = valid(c) and valid(c.Pawn) or false
                    snap.moveMode = valid(civ.CharacterMovement) and civ.CharacterMovement.MovementMode or nil
                end)
                pcall(function() snap.ragdoll = civ:IsRagdollActivated() == true end)
                S.wiso[cp] = snap
            end
        end
        end
    end
end

local function shotIsHeadshot(ab, civ)
    local head = false
    pcall(function()
        ab.CompositeHitResults:ForEach(function(_, e)
            local bone = e:get().HitResult.BoneName:ToString():lower()
            if bone:find("head") or bone:find("neck") then head = true return true end
        end)
    end)
    if head then return true end
    pcall(function()
        local e, loc = ab.ShotEnd, civ:K2_GetActorLocation()
        local half = civ.CapsuleComponent:GetScaledCapsuleHalfHeight()
        if e.Z > loc.Z + half * 0.72 then head = true end
    end)
    return head
end

-- Itera um TArray de parâmetros do AggregateHits. Cada callback roda em pcall próprio: um ator
-- destruído/estranho no meio da lista não aborta o resto (e nada de FindAllOf/struct à mão).
local function eachParam(arr, fn)
    if arr == nil then return end
    pcall(function()
        arr:ForEach(function(_, e)
            pcall(fn, e)
        end)
    end)
end

-- Coleta um ator de HitActors/CompositeHitResults: civil direto ou ator do WISO (o próprio, o
-- Owner ou o attach parent). O mapeamento WISO -> participante é feito por
-- GetWorldInteractionFromParticipant de cada civil (API já verificada); não depende de TArray
-- de saída nem de struct montada à mão.
local function collectHitActor(a, civClass, civs, hitSet, seenCiv, wiClass, wisoHit)
    if not alive(a) then return end
    local isCiv = false
    pcall(function() isCiv = a:IsA(civClass) end)
    if isCiv then
        local addr = nil
        pcall(function() addr = a:GetAddress() end)
        if not addr or not seenCiv[addr] then
            if addr then seenCiv[addr] = true end
            civs[#civs + 1] = a
            local hp = objPath(a)
            if hp then hitSet[hp] = true end
        end
        return
    end
    if not wiClass then return end
    local w = nil
    pcall(function() if a:IsA(wiClass) then w = a end end)
    if not alive(w) then
        pcall(function()
            local owner = a.Owner
            if alive(owner) and owner:IsA(wiClass) then w = owner end
            if not alive(w) then
                local par = a:GetAttachParentActor()
                if alive(par) and par:IsA(wiClass) then w = par end
            end
        end)
    end
    if alive(w) then
        local addr = nil
        pcall(function() addr = w:GetAddress() end)
        if addr then wisoHit[addr] = w end
    end
end

-- Distância ao ponto de impacto real mais próximo (CompositeHitResults) ou ao ShotEnd.
local function impactDist(p, fallback, points)
    local best = nil
    for _, q in ipairs(points or {}) do
        local dx, dy, dz = p.X - q.X, p.Y - q.Y, p.Z - q.Z
        local d = dx * dx + dy * dy + dz * dz
        if not best or d < best then best = d end
    end
    if not best then
        local dx, dy, dz = p.X - fallback.X, p.Y - fallback.Y, p.Z - fallback.Z
        best = dx * dx + dy * dy + dz * dz
    end
    return math.sqrt(best)
end

-- Aplica o dano do fallback com cooldown por civil (o mesmo tiro/rajada não conta duas vezes).
local function fallbackHit(civ, from, why, detail)
    local bp = objPath(civ)
    local t = now()
    if bp and S.wisoFallback[bp] and t - S.wisoFallback[bp] < CONFIG.SHOT_WISO_FALLBACK_COOLDOWN_S then
        S.fleeDiag[bp] = "tiro: fallback em cooldown (" .. why .. ")"
        return false
    end
    if bp then
        S.wisoFallback[bp] = t
        S.fleeDiag[bp] = string.format("tiro: fallback %s%s (não veio em HitActors)", why, detail or "")
    end
    if CONFIG.LOG_HITS then
        log(string.format("tiro: fallback %s (%s)%s; civil não veio em HitActors",
            why, (bp and bp:match("[^.]+$")) or "?", detail or ""))
    end
    -- Não é headshot: o hit real foi no WISO/prop/parede, não no bone do civil.
    onCivilianShot(civ, from, false)
    return true
end

-- Fallback por RAIO/cápsula. Regra de segurança (forense do fumante, 27/11):
--  * PROXIMIDADE DO ShotEnd NÃO MATA NINGUÉM. O fallback antigo matava o WISO mais próximo do
--    ShotEnd (122 cm) mesmo quando a mira estava noutra NPC; um bystander não pode morrer por isso.
--  * Só atribui o hit se o civil for participante do WISO/âncora que o tiro realmente acertou
--    (mapeado por GetWorldInteractionFromParticipant), OU se estiver SOBRE o raio da mira
--    (perpendicular pequena) e for o primeiro ao longo do raio.
--  * Se dois candidatos empatarem/ficarem ambíguos, NÃO mata: o pânico dirigido (panicNearShot)
--    ainda os faz fugir. Na dúvida, falso negativo.
local function shotRayFallback(ab, from, ray, wisoHit, impacts)
    local radius = tonumber(CONFIG.SHOT_RAY_RADIUS_CM) or 0
    local decisive = tonumber(CONFIG.SHOT_RAY_DECISIVE_CM) or 45
    local margin = tonumber(CONFIG.SHOT_AMBIGUITY_MARGIN_CM) or 40
    local tMargin = tonumber(CONFIG.SHOT_AMBIGUITY_T_CM) or 80
    local perpMargin = tonumber(CONFIG.SHOT_AMBIGUITY_PERP_CM) or 25
    local maxD = tonumber(CONFIG.SHOT_WISO_PARTICIPANT_CM) or 300

    -- Fase 1: participantes do WISO/âncora atingido (impacto + raio).
    local wBest, wBestScore, wBestPerp, wBestDetail = nil, math.huge, math.huge, nil
    local wSecond, wCount = math.huge, 0
    -- Fase 2: civis sobre o raio da mira.
    local rayCands = {}

    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
            local cp = objPath(civ)
            if cp and not S.dead[cp] and isAmbientCivilian(civ) and vehicleOfAttachment(civ) == nil then
                local ok, cl = pcall(function() return civ:K2_GetActorLocation() end)
                if ok and cl then
                    local t, perp = rayPoint(ray, cl)
                    local wi = getWorldInteraction(civ)
                    local wiAddr = nil
                    if alive(wi) then pcall(function() wiAddr = wi:GetAddress() end) end
                    local inWiso = wiAddr ~= nil or inWorldInteraction(civ)
                    if wiAddr and wisoHit[wiAddr] then
                        local di = impactDist(cl, ray.e, impacts)
                        if di <= maxD then
                            wCount = wCount + 1
                            local score = di + perp * 2
                            if score < wBestScore then
                                wSecond = wBestScore
                                wBest, wBestScore, wBestPerp = civ, score, perp
                                wBestDetail = string.format(" participante do WISO a %.0f cm do impacto, %.0f cm do raio", di, perp)
                            elseif score < wSecond then
                                wSecond = score
                            end
                        end
                    end
                    if radius > 0 then
                        local past = inWiso and (tonumber(CONFIG.SHOT_RAY_WISO_PAST_CM) or 300)
                            or (tonumber(CONFIG.SHOT_RAY_PAST_CM) or 60)
                        if t >= 0 and t <= ray.len + past and perp <= radius then
                            rayCands[#rayCands + 1] = { civ = civ, t = t, perp = perp }
                        end
                    end
                end
            end
        end
    end

    -- Fase 1 confiável: participante do WISO atingido E sobre o raio (uma cena pode ter vários
    -- participantes; 3 m de distância do impacto não basta). Se houver mais de um, o primeiro
    -- precisa estar SHOT_AMBIGUITY_MARGIN_CM à frente do segundo. Fora do raio/ambíguo = não mata.
    if wBest then
        local confident = wBestPerp <= radius
            and (wCount == 1 or (wBestScore + margin <= wSecond))
        if confident then
            return fallbackHit(wBest, from, "participante do WISO atingido", wBestDetail)
        end
        local bp = objPath(wBest)
        if bp then S.fleeDiag[bp] = "tiro: fallback ambíguo/fora do raio (WISO); não matou" end
        if CONFIG.LOG_HITS then
            log("tiro: fallback WISO ambíguo ou fora do raio; não matou")
        end
    end

    -- Fase 2: primeiro ao longo do raio, mira decisiva e sem empate com o segundo.
    if #rayCands > 0 then
        table.sort(rayCands, function(a, b)
            if a.t ~= b.t then return a.t < b.t end
            return a.perp < b.perp
        end)
        local b = rayCands[1]
        local second = rayCands[2]
        local confident = b.perp <= decisive
        if confident and second then
            local farther = (second.t - b.t) >= tMargin
            local moreOff = second.perp >= b.perp + perpMargin
            confident = farther or moreOff
        end
        if confident then
            return fallbackHit(b.civ, from, "raio",
                string.format(" t=%.0f/%.0f cm, perpendicular=%.0f cm", b.t, ray.len, b.perp))
        end
        local bp = objPath(b.civ)
        if bp then S.fleeDiag[bp] = "tiro: fallback ambíguo (raio); não matou" end
        if CONFIG.LOG_HITS then
            log(string.format("tiro: fallback raio ambíguo (%d civil(is) na linha); não matou", #rayCands))
        end
    end
    return false
end

-- Mira bloqueada: o teste do fumante (27/11) mostrou o tiro parando num StaticMeshActor (cerca)
-- com o civil WISO ~20 m à frente, fora do raio curto do ShotEnd. Usa a câmera/control rotation
-- do jogador: civil AMBIENTAL (em WISO ou recém-saído dele — o pânico/ameaça pode soltar a tag
-- antes do tiro), no cone estreito, com LOS do controller, o mais próximo.
-- Dois candidatos no mesmo cone = ambíguo -> não mata (o pânico dirigido cobre).
local function aimedWisoFallback(ab, from, hitSet)
    local player = getPlayer()
    local pc = player and player.Controller or nil
    S.aimedDiag = { n = 0, amb = 0, cand = 0, los = 0, dotMax = -2 }
    if not (alive(player) and valid(pc)) then S.aimedDiag.why = "sem player/pc"; return false end
    -- Control rotation do controller (o drawWeaponAndAim usa este caminho; a câmera de 3ª
    -- pessoa pode não estar disponível/iniciada no instante do AggregateHits).
    local camLoc, camRot = nil, nil
    pcall(function()
        camLoc = player:K2_GetActorLocation()
        camRot = pc:GetControlRotation()
    end)
    if not (type(camLoc) == "table" and type(camRot) == "table") then
        S.aimedDiag.why = "sem control rotation"
        return false
    end
    local yaw, pitch = math.rad(camRot.Yaw or 0), math.rad(camRot.Pitch or 0)
    local fx = math.cos(pitch) * math.cos(yaw)
    local fy = math.cos(pitch) * math.sin(yaw)
    local fz = math.sin(pitch)
    local maxD = tonumber(CONFIG.SHOT_AIMED_MAX_CM) or 6000
    local cosMin = tonumber(CONFIG.SHOT_AIMED_COS) or 0.95
    local margin = tonumber(CONFIG.SHOT_AIMED_MARGIN_CM) or 80
    local best, bestD, second = nil, nil, nil
    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
            S.aimedDiag.n = S.aimedDiag.n + 1
            local cp = objPath(civ)
            if cp and not S.dead[cp] and not (hitSet and hitSet[cp])
                and isAmbientCivilian(civ) and vehicleOfAttachment(civ) == nil then
                S.aimedDiag.amb = S.aimedDiag.amb + 1
                local ok, cl = pcall(function() return civ:K2_GetActorLocation() end)
                if ok and cl then
                    local dx, dy, dz = cl.X - camLoc.X, cl.Y - camLoc.Y, cl.Z - camLoc.Z
                    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
                    if d > 100 and d <= maxD then
                        local dot = (dx * fx + dy * fy + dz * fz) / math.max(d, 1)
                        if dot > S.aimedDiag.dotMax then S.aimedDiag.dotMax = dot end
                        if dot >= cosMin then
                            S.aimedDiag.cand = S.aimedDiag.cand + 1
                            local los = false
                            pcall(function()
                                los = pc:LineOfSightTo(civ, { X = 0, Y = 0, Z = 0 }, false)
                            end)
                            if los then
                                S.aimedDiag.los = S.aimedDiag.los + 1
                                if not bestD or d < bestD then
                                    second, best, bestD = bestD, civ, d
                                elseif not second or d < second then
                                    second = d
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if best then
        S.aimedDiag.best = objPath(best)
        S.aimedDiag.bestD = bestD
    end
    if not best then return false end
    if second and (second - bestD) < margin then
        local bp = objPath(best)
        if bp then S.fleeDiag[bp] = "tiro: mira ambígua (dois WISO no cone); não matou" end
        if CONFIG.LOG_HITS then log("tiro: mira ambígua (dois WISO no cone); não matou") end
        return false
    end
    return fallbackHit(best, from, "mira (obstáculo à frente)",
        string.format(" alvo a %.0f cm da câmera", bestD))
end

-- Pânico dirigido: roda em TODO tiro, inclusive quando outro civil foi atingido. Alvos: civil
-- ambiental vivo a pé, não atingido (hitSet), não morto e sem fuga, que esteja a até
-- SHOT_WISO_PANIC_CM do ShotEnd OU a até SHOT_RAY_RADIUS_CM do raio (civis em WISO ganham a
-- tolerância de cena). Cobre o fumante do grupo quando o tiro parou no WISO/vítima e o
-- panicAround geral (35 m, teto FLEE_MAX_CIVS) não chegou nele.
local function panicNearShot(ab, from, ray, hitSet)
    if not CONFIG.PANIC then return 0 end
    local radius = tonumber(CONFIG.SHOT_WISO_PANIC_CM) or 0
    local rayR = tonumber(CONFIG.SHOT_RAY_RADIUS_CM) or 0
    if radius <= 0 and rayR <= 0 then return 0 end
    local endPt = ray and ray.e or nil
    local r2, n = radius * radius, 0
    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
            local cp = objPath(civ)
            if cp and not (hitSet and hitSet[cp]) and not S.dead[cp]
                and isAmbientCivilian(civ) and vehicleOfAttachment(civ) == nil then
                local ok, cl = pcall(function() return civ:K2_GetActorLocation() end)
                if ok and cl then
                    local nearEnd = endPt ~= nil and vdist2(cl, endPt) <= r2
                    local onRay = false
                    if ray and rayR > 0 then
                        local inWiso = inWorldInteraction(civ)
                        local t, perp = rayPoint(ray, cl)
                        local past = inWiso and (tonumber(CONFIG.SHOT_RAY_WISO_PAST_CM) or 300)
                            or (tonumber(CONFIG.SHOT_RAY_PAST_CM) or 60)
                        onRay = perp <= rayR and t >= 0 and t <= ray.len + past
                    end
                    if nearEnd or onRay then
                        -- Civil já em fuga: fleeFrom só atualiza a ameaça/tempo (não conta como
                        -- pânico novo nem reinicia a perna).
                        local already = S.flee[cp] ~= nil
                        if M.fleeFrom(civ, from) then
                            if not already then n = n + 1 end
                            if already then
                                S.fleeDiag[cp] = "tiro: fuga em andamento (ameaça atualizada)"
                            else
                                local prev = S.fleeDiag[cp]
                                S.fleeDiag[cp] = "tiro: pânico dirigido ("
                                    .. (nearEnd and "perto do ShotEnd" or "no raio") .. ")"
                                    .. (prev and ("; " .. prev) or "")
                            end
                        end
                    end
                end
            end
        end
    end
    if n > 0 and CONFIG.LOG_HITS then
        log(string.format("tiro: pânico dirigido em %d civil(is) (raio %.0f cm / ShotEnd %.0f cm)", n, rayR, radius))
    end
    return n
end

-- Log do pânico por tiro de NPC: fogo cruzado não pode inundar o log (throttle por tempo).
local lastNpcShotLog = 0

local function onAggregateHits(ctx)
    if not S.active then return end
    local ab = ctx:get()
    if not valid(ab) then return end
    -- O hook recebe TODO tiro (NPC inclusive; o MafiaVehicleDamage usa o mesmo hook com
    -- bFiredByPlayer=false). O portão "só jogador" vale apenas para a morte manual de civil;
    -- evento e pânico valem para qualquer atirador.
    local byPlayer = (ab.bFiredByPlayer == true)
    S.aggregateDiag = { t = now(), active = true, fired = true, byPlayer = byPlayer }
    local ray = nil
    pcall(function() ray = makeShotRay(ab) end)
    local from = ray and ray.s or nil
    if not from then
        local ok, s = pcall(function() return vec3(ab.ShotStart) end)
        from = ok and s or nil
    end
    if not from then
        -- ShotEnd (ponto de impacto) é uma origem de ameaça melhor que o jogador quando o
        -- ShotStart veio nil; vale tanto para tiro de NPC quanto para o do jogador.
        local okE, e = pcall(function() return vec3(ab.ShotEnd) end)
        from = okE and e or nil
    end
    -- Atirador: resolvido do próprio AggregateHits (GetOwningActorFromActorInfo /
    -- GetAvatarActorFromActorInfo, UFUNCTION de UGameplayAbility), nunca presumido jogador.
    -- Se o build não expuser os métodos, fica nil (pcall; revalida antes de usar).
    local shooter = nil
    pcall(function() shooter = ab:GetOwningActorFromActorInfo() end)
    if not alive(shooter) then
        pcall(function() shooter = ab:GetAvatarActorFromActorInfo() end)
    end
    if not alive(shooter) then shooter = nil end
    if not from and shooter then
        local okS, sl = pcall(function() return shooter:K2_GetActorLocation() end)
        from = okS and sl or nil
    end
    if not from then
        -- Último recurso para o pânico: tiro do jogador (neste build o ShotStart veio nil ao
        -- vivo) ou tiro de NPC sem ShotStart/atirador resolvido. A posição do jogador é a ameaça
        -- provável; no caso do NPC serve SÓ para o pânico — a morte manual continua exclusiva
        -- do jogador, no ramo byPlayer abaixo.
        local pl = getPlayer()
        local okL, l = pcall(function() return pl:K2_GetActorLocation() end)
        from = okL and l or nil
    end
    if not from then S.aggregateDiag.from = false; return end
    S.aggregateDiag.from = true
    S.aggregateDiag.shooter = shooter ~= nil
    emit("shots_fired", {
        location = { X = from.X, Y = from.Y, Z = from.Z },
        shooter = shooter,              -- UObject ou nil: o ouvinte não guarda (como victim)
        byPlayer = byPlayer,            -- false = tiro de NPC (polícia/pedestres ignoram o procurado)
    })

    if not byPlayer then
        -- Tiro de NPC: o dano nativo do jogo já cuida dos projéteis dele; o mod NÃO roda morte
        -- manual (onCivilianShot/killCivilian) para não matar/duplicar montage por engano.
        -- Só pânico, para civis em volta e sobre o raio.
        S.aggregateDiag.npc = true
        local n = 0
        local tNPC = now()
        -- Fogo cruzado pode gerar muitos tiros por segundo; os scans de pânico são caros. O
        -- evento acima sai para todo tiro (polícia/IA ouvem), mas o pânico dirigido roda no
        -- máximo a cada NPC_PANIC_COOLDOWN_S. Civis já em fuga não precisam de novo scan.
        if CONFIG.PANIC and (tNPC - (S.lastNpcPanicAt or 0) >= CONFIG.NPC_PANIC_COOLDOWN_S) then
            S.lastNpcPanicAt = tNPC
            n = M.panicAround(from, CONFIG.PANIC_RADIUS, nil)
            if ray then
                local hitSet = {}
                local sp = shooter and objPath(shooter) or nil
                if sp then hitSet[sp] = true end   -- o atirador não é vítima do próprio tiro
                n = n + panicNearShot(ab, from, ray, hitSet)
            end
        end
        S.aggregateDiag.panic = n
        local t = now()
        if n > 0 and CONFIG.LOG_HITS and t - lastNpcShotLog >= CONFIG.NPC_SHOT_LOG_COOLDOWN_S then
            lastNpcShotLog = t
            local cls = shooter and objPath(shooter) or "?"
            log(string.format("tiro de NPC (%s): pânico em %d civis",
                tostring(cls):match("[^.]+$") or tostring(cls), n))
        end
        return
    end

    S.aggregateDiag.kill = CONFIG.KILL_CIVILIANS == true
    if not CONFIG.KILL_CIVILIANS then return end
    local civClass = resolve(P.civClass)
    S.aggregateDiag.civClass = civClass ~= nil
    if not civClass then return end
    local wiClass = resolve(P.wiClass)
    local civs, hitSet, seenCiv = {}, {}, {}
    local wisoHit, impacts = {}, {}
    local function collect(a)
        collectHitActor(a, civClass, civs, hitSet, seenCiv, wiClass, wisoHit)
    end
    eachParam(ab.HitActors, function(e)
        local a = e and e.get and e:get() or nil
        if a then collect(a) end
    end)
    -- CompositeHitResults traz o FHitResult real (ator e Location/ImpactPoint). É a fonte para
    -- mapear o ator WISO atingido ao participante mais próximo do impacto e do raio.
    eachParam(ab.CompositeHitResults, function(e)
        local v = e and e.get and e:get() or nil
        local hr = v and v.HitResult or nil
        if hr then
            local q = vec3(hr.Location or hr.ImpactPoint)
            if q then impacts[#impacts + 1] = q end
            local ha = hr.Actor
            if type(ha) == "userdata" and ha.get then
                local okA, x = pcall(function() return ha:get() end)
                ha = okA and x or nil
            end
            if ha then collect(ha) end
        end
    end)
    for _, civ in ipairs(civs) do
        if alive(civ) then onCivilianShot(civ, from, shotIsHeadshot(ab, civ)) end
    end
    S.aggregateDiag.civs = #civs
    if #civs == 0 then
        -- Nenhum civil em HitActors: raio/cápsula (só mata com mira/WISO confiável; ambíguo não
        -- mata). Se nada confiável, pânico normal em volta. Proximidade do ShotEnd não mata.
        local fb = false
        if ray then fb = shotRayFallback(ab, from, ray, wisoHit, impacts) end
        if not fb then fb = aimedWisoFallback(ab, from, hitSet) end
        S.aggregateDiag.fb = fb
        S.aggregateDiag.aimed = S.aimedDiag ~= nil
        S.aggregateDiag.aimedDiag = S.aimedDiag
        if not fb then M.panicAround(from, CONFIG.PANIC_RADIUS, nil) end
    end
    -- Mesmo com outro civil atingido, o fumante em WISO pode não estar em HitActors (tiro parou
    -- no WISO ou na vítima). Pânico dirigido curto; hitSet evita repetir quem já foi tratado.
    if ray then panicNearShot(ab, from, ray, hitSet) end
end

-- O jogador está neste veículo (é o pawn ou está preso a ele)? Atropelamento por carro do
-- trânsito NPC não é crime do jogador: em 28/11 (21:25 e 22:09) o jogador a pé ficou procurado
-- porque o evento saía sem autor e o MafiaPolice trata autor desconhecido como o jogador.
local function drivenByPlayer(vehicle)
    local pawn = UEHelpers.GetPlayer()
    if not alive(pawn) or not alive(vehicle) then return false end
    local okA, va = pcall(function() return vehicle:GetAddress() end)
    if not okA then return false end
    local okP, pa = pcall(function() return pawn:GetAddress() end)
    if okP and pa == va then return true end
    local okR, par = pcall(function() return pawn:GetAttachParentActor() end)
    if okR and alive(par) then
        local okB, pb = pcall(function() return par:GetAddress() end)
        if okB and pb == va then return true end
    end
    return false
end

local function onTouch(_, _ctx, receiverParam, instigatorParam)
    if not S.active or not CONFIG.RUNOVER then return end
    local ctrl, inst = receiverParam:get(), instigatorParam:get()
    if not alive(ctrl) or not alive(inst) then return end
    local vcls, ccls = resolve(P.vehicleClass), resolve(P.civClass)
    if not (vcls and ccls) then return end
    local civ = nil
    pcall(function() civ = ctrl.Pawn end)
    if not alive(civ) or not civ:IsA(ccls) then return end
    local vehicle = inst
    if not inst:IsA(vcls) then
        local ok, owner = pcall(function() return inst:GetAttachParentActor() end)
        if ok and alive(owner) and owner:IsA(vcls) then vehicle = owner else return end
    end
    local ok, v = pcall(function() return vehicle:GetVelocity() end)
    if not ok then return end
    local kmh = math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z) * 0.036
    if kmh < CONFIG.RUNOVER_MIN_KMH then return end
    local k = CONFIG.RUNOVER_IMPULSE_SCALE
    M.killCivilian(civ, nil, false, { X = v.X * k, Y = v.Y * k, Z = math.max(v.Z * k, 150.0) },
        string.format("atropelado a %.0f km/h", kmh), drivenByPlayer(vehicle))
end

local function playerVehicle(pawn)
    local vcls = resolve(P.vehicleClass)
    if not vcls then return nil end
    if pawn:IsA(vcls) then return pawn end
    local ok, par = pcall(function() return pawn:GetAttachParentActor() end)
    if ok and alive(par) and par:IsA(vcls) then return par end
    return nil
end

local function segDist2(px, py, ax, ay, bx, by)
    local vx, vy = bx - ax, by - ay
    local l2 = vx * vx + vy * vy
    local t = 0
    if l2 > 0 then t = math.max(0, math.min(1, ((px - ax) * vx + (py - ay) * vy) / l2)) end
    local cx, cy = ax + vx * t, ay + vy * t
    return (px - cx) ^ 2 + (py - cy) ^ 2
end

local RUNOVER_DZ = 250   -- diferença de altura máxima entre civil e carro para contar

-- FVector lido do jogo com os três campos numéricos (sem copiar: evita lixo por ator e por tick).
local function isVec3(v)
    return type(v) == "table" and type(v.X) == "number" and type(v.Y) == "number" and type(v.Z) == "number"
end

-- Caixa que contém todos os trechos prev->loc dos veículos em movimento, com folga de 'pad' em
-- X/Y e 'dz' em Z. Civil fora dela não pode passar no teste de segmento.
local function runoverBox(moving, pad, dz)
    local b = { minX = math.huge, maxX = -math.huge, minY = math.huge, maxY = -math.huge,
                minZ = math.huge, maxZ = -math.huge }
    for _, m in ipairs(moving) do
        b.minX = math.min(b.minX, m.prev.X, m.loc.X)
        b.maxX = math.max(b.maxX, m.prev.X, m.loc.X)
        b.minY = math.min(b.minY, m.prev.Y, m.loc.Y)
        b.maxY = math.max(b.maxY, m.prev.Y, m.loc.Y)
        b.minZ = math.min(b.minZ, m.loc.Z)
        b.maxZ = math.max(b.maxZ, m.loc.Z)
    end
    b.minX, b.maxX, b.minY, b.maxY = b.minX - pad, b.maxX + pad, b.minY - pad, b.maxY + pad
    b.minZ, b.maxZ = b.minZ - dz, b.maxZ + dz
    return b
end

local function inBox(b, p)
    return p.X >= b.minX and p.X <= b.maxX and p.Y >= b.minY and p.Y <= b.maxY
        and p.Z >= b.minZ and p.Z <= b.maxZ
end
M._runoverBox, M._inBox, M._segDist2 = runoverBox, inBox, segDist2

-- Atropelamento por varredura (reserva do ReportTouchEvent em onTouch).
-- Crash 2026-11-28 12:24: GC do Lua (traverseproto, leitura em 0x0) dentro do tick, logo depois
-- deste laço, que custava ~10 chamadas ao jogo por civil a cada 250 ms (alive duas vezes,
-- GetFullName, cadeia de attach, posição) e o mesmo por veículo do mundo inteiro, estacionados
-- inclusive. Mesma família do crash 15:41 (AGENT_BRIEF): não ler struct/estado de dezenas de
-- atores por ciclo. Agora cada ator paga uma leitura de posição; o resto (caminho, velocidade,
-- attach) só para veículo dentro do raio e civil dentro da caixa dos trechos em movimento.
local function checkRunover(pawn)
    if not CONFIG.RUNOVER then return end
    local vehicles = {}
    if CONFIG.RUNOVER_ANY_VEHICLE then
        vehicles = allActors(P.vehicleClass)   -- allActors já filtra por alive()
    else
        local v = playerVehicle(pawn)
        if v then vehicles = { v } end
    end
    local okp, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not (okp and isVec3(ploc)) then return end
    local scan2 = CONFIG.RUNOVER_SCAN_RADIUS ^ 2
    local moving, seen = {}, {}
    local tnow = now()
    for _, veh in ipairs(vehicles) do
        local okl, rawLoc = pcall(function() return veh:K2_GetActorLocation() end)
        local loc = okl and isVec3(rawLoc) and rawLoc or nil
        local vp, vel = nil, nil
        if loc and vdist2(loc, ploc) <= scan2 then
            vp = objPath(veh)
            if vp then
                local okv, rawVel = pcall(function() return veh:GetVelocity() end)
                vel = okv and isVec3(rawVel) and rawVel or nil
            end
        end
        if vp and vel then
            seen[vp] = true
            local prev = S.vehPrev[vp]
            S.vehPrev[vp] = { X = loc.X, Y = loc.Y, Z = loc.Z, t = tnow }
            local kmh = math.sqrt(vel.X * vel.X + vel.Y * vel.Y) * 0.036
            -- velocidade pelo deslocamento real: carro longe/dormindo informa velocidade parada
            -- (visto: 29 km/h sem sair do lugar) e "atropelava" quem estivesse ao lado
            if prev and prev.t and tnow > prev.t then
                local real = math.sqrt((loc.X - prev.X) ^ 2 + (loc.Y - prev.Y) ^ 2) / (tnow - prev.t) * 0.036
                kmh = math.min(kmh, real)
            end
            if prev and kmh >= CONFIG.RUNOVER_MIN_KMH then
                moving[#moving + 1] = { prev = prev, loc = loc, vel = vel, kmh = kmh, veh = veh }
            end
        end
    end
    for vp in pairs(S.vehPrev) do if not seen[vp] then S.vehPrev[vp] = nil end end
    if #moving == 0 then return end
    local box = runoverBox(moving, CONFIG.RUNOVER_RADIUS, RUNOVER_DZ)
    local r2 = CONFIG.RUNOVER_RADIUS ^ 2
    local killed = false
    for _, civ in ipairs(allActors(P.civClass)) do
        -- allActors acabou de conferir alive(); só uma morte neste laço (WISO/attach) pode
        -- destruir outro ator da lista, então depois dela confere de novo antes de ler.
        if not killed or alive(civ) then
            local okc, cl = pcall(function() return civ:K2_GetActorLocation() end)
            if okc and isVec3(cl) and inBox(box, cl) then
                for _, m in ipairs(moving) do
                    if math.abs(cl.Z - m.loc.Z) < RUNOVER_DZ and segDist2(cl.X, cl.Y, m.prev.X, m.prev.Y, m.loc.X, m.loc.Y) <= r2 then
                        -- Candidato: só agora o caminho e a cadeia de attach. Civil dentro de
                        -- veículo (motorista/passageiro) nunca é "atropelado" (motoristas do
                        -- tráfego morriam pelo próprio carro); civil em WISO tem attach mas não
                        -- é veículo e pode ser atropelado.
                        local cp = objPath(civ)
                        if cp and not S.dead[cp] and alive(civ) and vehicleOfAttachment(civ) == nil then
                            local k = CONFIG.RUNOVER_IMPULSE_SCALE
                            M.killCivilian(civ, nil, false, { X = m.vel.X * k, Y = m.vel.Y * k, Z = math.max(m.vel.Z * k, 150.0) },
                                string.format("atropelado a %.0f km/h", m.kmh), drivenByPlayer(m.veh))
                            killed = true
                        end
                        break
                    end
                end
            end
        end
    end
end

---------------------------------------------------------------------------------------
-- 6. Medo ao apontar a arma
---------------------------------------------------------------------------------------
local function playerIsAiming(pawn)
    local t = tagNames(pawn)
    return t["Character.Aiming"] == true and t["Character.WeaponUnholstered"] == true
end

local function cameraView(pawn)
    local ok, loc, fwd = pcall(function()
        local pcm = pawn.Controller.PlayerCameraManager
        local l = pcm:GetCameraLocation()
        local r = pcm:GetCameraRotation()
        local cp, sp = math.cos(math.rad(r.Pitch)), math.sin(math.rad(r.Pitch))
        local cy, sy = math.cos(math.rad(r.Yaw)), math.sin(math.rad(r.Yaw))
        return l, { X = cp * cy, Y = cp * sy, Z = sp }
    end)
    if ok then return loc, fwd end
    return nil
end
M._cameraView = cameraView

-- Arma na mão + mira no alvo (API pública usada pelo roubo de carro com gente dentro).
-- ATENÇÃO: muda a câmera do jogador; o chamador precisa ter a trava bridge/player.lock.
-- Retorna true quando já estava armado ou quando uma ability nativa aceitou o pedido; false + motivo
-- caso contrário (trocando arma, sem ASC/ability, ou só o fallback visual de montagem).
local function aimAtActor(pawn, target)
    local pc = nil
    pcall(function() pc = pawn.Controller end)
    if not alive(pc) or not alive(target) then return false end
    local cam = nil
    pcall(function() cam = pc.PlayerCameraManager:GetCameraLocation() end)
    if not cam then pcall(function() cam = pawn:K2_GetActorLocation() end) end
    if not cam then return false end
    local loc = target:K2_GetActorLocation()
    local rot = nil
    local kml = cdo(P.kmlClass)
    if kml then
        local ok, r = pcall(function()
            return kml:FindLookAtRotation(cam, { X = loc.X, Y = loc.Y, Z = loc.Z + 40 })
        end)
        if ok and r then rot = r end
    end
    if not rot then
        local dx, dy, dz = loc.X - cam.X, loc.Y - cam.Y, (loc.Z + 40) - cam.Z
        rot = { Pitch = math.deg(math.atan(dz, math.sqrt(dx * dx + dy * dy))),
                Yaw = math.deg(math.atan(dy, dx)), Roll = 0 }
    end
    return (pcall(function() pc:SetControlRotation(rot) end))
end

local function activatePlayerAbility(pawn, classPath)
    local cls = resolve(classPath)
    local asc = nil
    pcall(function() asc = pawn.AbilitySystemComponent end)
    if not (usable(cls) and valid(asc)) then return false end
    local ok, r = pcall(function() return asc:TryActivateAbilityByClass(cls, true) end)
    return ok and r == true
end

function M.drawWeaponAndAim(pawn, target)
    if not alive(pawn) then return false, "sem pawn" end
    if vehicleOfAttachment(pawn) then return false, "no veículo" end
    local t = tagNames(pawn)
    if t["Character.Unholstering"] or t["Character.Holstering"] or t["Character.SwitchingItem"] then
        return false, "trocando arma"
    end
    if alive(target) then aimAtActor(pawn, target) end
    if t["Character.WeaponUnholstered"] then
        if not t["Character.Aiming"] then
            local _ = activatePlayerAbility(pawn, P.equipAimAbility) or activatePlayerAbility(pawn, P.aimAbility)
        end
        return true, "já armado"
    end
    local okAim = activatePlayerAbility(pawn, P.equipAimAbility)
    local okUn = false
    if not okAim then okUn = activatePlayerAbility(pawn, P.unholsterAbility) end
    if not (okAim or okUn) then
        -- fallback visual: a arma pode não aparecer na mão (o equip é do jogo), por isso devolve false
        local m = resolve(CONFIG.DRAW_WEAPON_MONTAGE)
        if usable(m) then pcall(function() pawn:PlayAnimMontage(m, 1.0, FName("None")) end) end
        return false, "abilities recusadas (só montagem)"
    end
    if not t["Character.Aiming"] then
        -- A arma pode estar saindo do coldre e o GA_EquipAny_Aim pode não entrar em mira sozinho.
        -- Tenta de novo até 3x, sempre revalidando o pawn; a mira sem input é passageira (o jogo
        -- auto-guarda a arma se o jogador ficar parado), mas cobre o momento do assalto.
        local function retryAim(attempt)
            if not alive(pawn) then return end
            if vehicleOfAttachment(pawn) then return end
            local t2 = tagNames(pawn)
            if t2["Character.Aiming"] then return end
            if t2["Character.WeaponUnholstered"] then
                local _ = activatePlayerAbility(pawn, P.equipAimAbility) or activatePlayerAbility(pawn, P.aimAbility)
            elseif attempt < 3 then
                ExecuteInGameThreadWithDelay(CONFIG.DRAW_WEAPON_AIM_RETRY_MS, function()
                    try("drawAimRetry", function() retryAim(attempt + 1) end)
                end)
            end
        end
        ExecuteInGameThreadWithDelay(CONFIG.DRAW_WEAPON_AIM_RETRY_MS, function()
            try("drawAimRetry", function() retryAim(1) end)
        end)
    end
    return true, okAim and "equip+aim" or "unholster"
end

-- Atribui à local declarada antes de updateFlee (fuga sem saída também encolhe).
function cowerCivilian(civ)
    local cls = resolveOrLoad(CONFIG.THREAT_COWER_ABILITY)
    if not cls or not alive(civ) then return false end
    local ok, r = pcall(function()
        local asc = civ.AbilitySystemComponent
        if not valid(asc) then return false end
        return asc:TryActivateAbilityByClass(cls, true)
    end)
    return ok and r == true
end

-- Civil na mira -> medo (encolher) ou fuga. Retorna o nome do civil afetado ou nil.
-- Desce um civil do veículo pelo dismount nativo (UNeroVehicleDismountAsyncAction, o mesmo do roubo).
local function dismountCivilian(civ, playAnim)
    local d = cdo(P.dismountAction)
    if not d or not alive(civ) then return false end
    local ok, action = pcall(function() return d:DismountCharacterFromVehicle(civ, civ, playAnim, true) end)
    if not ok or not valid(action) then return false end
    return (pcall(function() action:Activate() end))
end

-- Motorista do veículo? Usa a API do roubo de carro (assentos) se existir; sem ela, não sabe (nil).
local function isDriverOf(civ, vehicle)
    local CT = rawget(_G, "CARTHEFT")
    if type(CT) ~= "table" or type(CT.getSeatsComponent) ~= "function" then return nil end
    local res = nil
    pcall(function()
        local seats = CT.getSeatsComponent(vehicle)
        local seat = seats and CT.getDriverSeat(seats)
        local drv = seat and CT.seatedCharacter(seat)
        res = valid(drv) and drv:GetAddress() == civ:GetAddress()
    end)
    return res
end

-- Ameaça a um civil dentro de veículo: motorista acelera e foge (API do tráfego) ou sai e corre;
-- passageiro sempre sai e corre. Uma reação por carro a cada THREAT_VEHICLE_COOLDOWN_S.
S.vehThreat = S.vehThreat or {}
local function threatenInVehicle(civ, p, vehicle, fromLoc)
    local vp = objPath(vehicle)
    local t = now()
    if vp and S.vehThreat[vp] and t - S.vehThreat[vp] < CONFIG.THREAT_VEHICLE_COOLDOWN_S then return nil end
    if vp then S.vehThreat[vp] = t end
    local how = nil
    local driver = isDriverOf(civ, vehicle)
    if driver and math.random() < CONFIG.THREAT_VEHICLE_DRIVE_CHANCE then
        local TR = rawget(_G, "MafiaTraffic")
        if type(TR) == "table" and type(TR.FleeVehicle) == "function" then
            local okT, isTraffic = pcall(function() return TR.IsTrafficVehicle == nil or TR.IsTrafficVehicle(vehicle) end)
            if okT and isTraffic then
                local ok, r = pcall(TR.FleeVehicle, vehicle, fromLoc)
                if ok and r ~= false then how = "acelerou" end
            end
        end
    end
    if not how then
        -- Dismount nativo (animação de saída). Visto ao vivo: com o jogo sem renderizar o civil
        -- (janela fora de foco/longe) a saída não conclui e ele fica preso; então, se ainda estiver
        -- preso depois de DISMOUNT_TIMEOUT_MS, tira pelo ExitSeatAndTeleportOut do H13SeatsComponent
        -- (verificado: solta na hora). fleeFrom trata o tempo em que ele ainda está preso.
        M.suspendCivilianFreeze(CONFIG.FLEE_SECONDS)
        -- o dismount nativo só funciona com o carro parado (MafiaCarTheft: < 350 cm/s); freia antes
        pcall(function() vehicle:StopFollowingSplinePath() end)
        pcall(function() vehicle:SetPower(0.0); vehicle:SetBrake(1.0); vehicle:SetHandbrake(1.0) end)
        local started = dismountCivilian(civ, true)
        M.fleeFrom(civ, fromLoc)
        -- A fuga começa UMA vez, no tick em que o dismount nativo solta o civil do assento
        -- (updateFlee consome awaitExit). Antes, retries podiam começar pernas no meio da animação.
        local fe = S.flee[p]
        if fe then
            fe.awaitExit = true
            fe.exitUntilT = now() + (CONFIG.DISMOUNT_TIMEOUT_MS / 1000) + 1
        end
        how = started and "saiu e correu" or "saiu (forçado) e correu"
        local vpath = vp
        ExecuteInGameThreadWithDelay(started and CONFIG.DISMOUNT_TIMEOUT_MS or 50, function()
            try("forceExit", function()
                local c = civsByPath({ [p] = true })[p]
                if not alive(c) or S.dead[p] then return end
                local par = nil
                pcall(function() par = c:GetAttachParentActor() end)
                if not alive(par) or (vpath and objPath(par) ~= vpath) then return end
                local seats = par:GetVehicleSeatsComponent()
                if valid(seats) then
                    local before = c:K2_GetActorLocation()
                    seats:ExitSeatAndTeleportOut(c)
                    pcall(function() c:SetActiveState(true) end)
                    pcall(function() if c.CharacterMovement.MovementMode ~= 1 then c.CharacterMovement:SetMovementMode(1, 0) end end)
                    -- visto ao vivo: solta do assento mas pode ficar no mesmo ponto (dentro do carro);
                    -- nesse caso põe o civil ao lado da porta do lado dele, a 2,2 m do centro do carro
                    local after = c:K2_GetActorLocation()
                    local moved = math.sqrt((after.X - before.X) ^ 2 + (after.Y - before.Y) ^ 2)
                    if moved < 100 and alive(par) and alive(c) then
                        local cl, rv = par:K2_GetActorLocation(), par:GetActorRightVector()
                        local side = ((after.X - cl.X) * rv.X + (after.Y - cl.Y) * rv.Y) >= 0 and 1 or -1
                        local dest = { X = cl.X + rv.X * side * 220, Y = cl.Y + rv.Y * side * 220, Z = after.Z }
                        pcall(function() c:K2_SetActorLocation(dest, false, {}, true) end)
                    end
                    log("saída forçada do veículo: " .. (p:match("[^.]+$") or p))
                    local e = S.flee[p]
                    if e then
                        -- Saída forçada concluída: começa a fuga de verdade (ForceToPanic uma vez
                        -- + perna); se ainda não der, retries com pending ligado.
                        e.awaitExit = nil
                        e.pending = false
                        e.fails = 0
                        if not fleeAttempt(c, p, e) then e.pending = true; scheduleFleeRetries(p, e) end
                    end
                end
            end)
        end)
    end
    local cl = civ:K2_GetActorLocation()
    emit("civilian_threatened", { victim = civ, location = { X = cl.X, Y = cl.Y, Z = cl.Z }, inVehicle = true, vehicle = vehicle })
    if CONFIG.LOG_HITS then
        log(string.format("civil ameaçado no veículo (%s, %s): %s", how, driver and "motorista" or (driver == false and "passageiro" or "assento ?"),
            p:match("[^.]+$") or p))
    end
    return how
end

-- Caminhos dos OUTROS civis na mesma interação (conversa, cena a dois). Lido ANTES do release:
-- depois de ForceParticipantOutOfSlot o civil já não aponta mais para o WISO. Usa a lista nativa
-- (GetAllWorldInteractionParticipants) e, se ela não vier pelo UE4SS, varre os slots.
local function interactionPartnerPaths(civ)
    local out = {}
    if not CONFIG.THREAT_SPREAD_TO_PARTNERS then return out end
    local wi = getWorldInteraction(civ)
    local lib = cdo(P.wiLibClass)
    if not (wi and lib) then return out end
    local selfP, civCls = objPath(civ), resolve(P.civClass)
    local seen = {}
    local function add(a)
        if type(a) == "userdata" and not pcall(function() return a:GetAddress() end) then
            local ok, v = pcall(function() return a:get() end)
            a = ok and v or nil
        end
        if not alive(a) then return end
        local okC, isCiv = pcall(function() return civCls ~= nil and a:IsA(civCls) end)
        if not (okC and isCiv) then return end
        local ap = objPath(a)
        if ap and ap ~= selfP and not seen[ap] then seen[ap] = true; out[#out + 1] = ap end
    end
    local arr = nil
    pcall(function() arr = lib:GetAllWorldInteractionParticipants(wi) end)
    if type(arr) == "table" then
        for _, e in ipairs(arr) do add(e) end
    elseif arr ~= nil then
        pcall(function() arr:ForEach(function(_, e) add(e) end) end)
    end
    if #out == 0 then
        local n = 0
        pcall(function() n = lib:GetWorldInteractionSlotCount(wi) or 0 end)
        for i = 0, math.min(n, 8) - 1 do
            local a = nil
            pcall(function() a = lib:GetWorldInteractionParticipant(wi, i) end)
            add(a)
        end
    end
    return out
end

function M.threatenCivilian(civ, fromLoc)
    if not alive(civ) then return nil end
    if isAlliesActor(civ) then return nil end   -- aliado não é civil: sem medo nem denúncia
    local p = objPath(civ)
    if not isAmbientCivilian(civ) then
        if p then S.fleeDiag[p] = "medo recusado: definição não-ambiental (missão/roteiro)" end
        return nil
    end
    if not p or S.dead[p] then return nil end
    -- Cavaleiro: sem reação à mira. Soltar da sela para encolher/correr a pé deixava o cavalo
    -- seguir e o corpo flutuando para trás (bug ao vivo 2026-11-28). Tiro ainda mata e derruba.
    if mountOfAttachment(civ) then
        S.fleeDiag[p] = "medo recusado: montado"
        return nil
    end
    local t = now()
    if S.threat[p] and t - S.threat[p] < CONFIG.THREAT_COOLDOWN_S then return nil end
    S.threat[p] = t
    -- MFR_Scripted: só o evento (o dono do ator reage); nada de medo, fuga ou saída do carro.
    if isScriptedActor(civ) then
        local okL, cl = pcall(function() return civ:K2_GetActorLocation() end)
        if okL and cl then
            local veh = vehicleOfAttachment(civ)
            emit("civilian_threatened", { victim = civ, location = { X = cl.X, Y = cl.Y, Z = cl.Z },
                inVehicle = veh ~= nil, vehicle = veh, scripted = true })
        end
        if CONFIG.LOG_HITS then log("civil roteirizado ameaçado (só evento): " .. (p:match("[^.]+$") or p)) end
        return "roteirizado"
    end
    if S.flee[p] then
        -- Já em fuga: a ameaça só atualiza o alvo/tempo (fleeFrom não recomeça pernas nem para o
        -- movimento). Antes, este retorno era nil e o civil continuava com a ameaça antiga.
        M.fleeFrom(civ, fromLoc)
        if CONFIG.LOG_HITS then log("civil ameaçado (fuga em andamento): " .. (p:match("[^.]+$") or p)) end
        return "fuga (em andamento)"
    end
    local vehicle = vehicleOfAttachment(civ)
    if vehicle then return threatenInVehicle(civ, p, vehicle, fromLoc) end
    -- Civil em WISO/anchor: libera a interação antes do medo/fuga (senão a animação do jogo
    -- continua e o civil "ignora" a arma apontada).
    local addr = nil
    pcall(function() addr = civ:GetAddress() end)
    local partners = {}
    if CONFIG.RELEASE_INTERACTION and inWorldInteraction(civ) then
        partners = interactionPartnerPaths(civ)
        releaseInteraction(civ)
        civ = refetchCiv(civ, p, addr)
    end
    -- Parceiros da conversa reagem logo depois (viram o outro entrar em pânico), sem filtro de
    -- direção. O cooldown do civil já ameaçado impede o eco de volta.
    local from0 = nil
    if #partners > 0 and fromLoc then
        pcall(function() from0 = { X = fromLoc.X, Y = fromLoc.Y, Z = fromLoc.Z } end)
    end
    for i, pp in ipairs(partners) do
        local fromLoc = from0
        ExecuteInGameThreadWithDelay(CONFIG.THREAT_PARTNER_DELAY_MS * i, function()
            try("threatPartner", function()
                if S.dead[pp] then return end
                local c2 = civsByPath({ [pp] = true })[pp]
                if alive(c2) then
                    local r = M.threatenCivilian(c2, fromLoc)
                    if CONFIG.LOG_HITS then
                        log("parceiro de interação ameaçado (" .. tostring(r) .. "): " .. (pp:match("[^.]+$") or pp))
                    end
                end
            end)
        end)
    end
    if not alive(civ) then return nil end
    local how
    if math.random() < CONFIG.THREAT_FLEE_CHANCE then
        how = M.fleeFrom(civ, fromLoc) and "fuga" or nil
    end
    if not how then
        -- GA_PanicInPlace só ativa depois que o estado de pânico entra (verificado: falha na hora,
        -- ativa ~1 s depois do ForceToPanic). Por isso a ativação é atrasada e revalidada.
        pcall(function() local c = civ.Controller; if alive(c) then c:ForceToPanic(false, false) end end)
        how = "medo"
        ExecuteInGameThreadWithDelay(900, function()
            try("cower", function()
                if S.dead[p] then return end
                local c2 = civsByPath({ [p] = true })[p]
                if alive(c2) and not cowerCivilian(c2) then
                    ExecuteInGameThreadWithDelay(700, function()
                        try("cower2", function()
                            local c3 = civsByPath({ [p] = true })[p]
                            if alive(c3) and not S.dead[p] then cowerCivilian(c3) end
                        end)
                    end)
                end
            end)
        end)
    end
    local cl = civ:K2_GetActorLocation()
    emit("civilian_threatened", { victim = civ, location = { X = cl.X, Y = cl.Y, Z = cl.Z } })
    if CONFIG.LOG_HITS then log("civil ameaçado (" .. how .. "): " .. (p:match("[^.]+$") or p)) end
    return how
end

-- O civil está literalmente vendo o jogador? A frente do ator precisa apontar para o jogador
-- dentro de THREAT_NPC_FOV_DEG. De costas (ou de lado) ele não toma medo da arma; o pânico de
-- TIRO é outro caminho (ouvir o disparo) e não passa por aqui. A visibilidade do jogador para
-- o civil já é checada pelo cone/LOS do `checkThreats`; aqui só entra a direção do NPC.
local function npcSeesPlayer(civ, pawn)
    local cl, pf, pl = nil, nil, nil
    pcall(function() cl = civ:K2_GetActorLocation(); pf = civ:GetActorForwardVector() end)
    pcall(function() pl = pawn:K2_GetActorLocation() end)
    if not (cl and pf and pl) then return false end
    local dx, dy, dz = pl.X - cl.X, pl.Y - cl.Y, (pl.Z + 40) - cl.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    local dot = (dx * pf.X + dy * pf.Y + dz * pf.Z) / len
    return dot >= math.cos(math.rad(CONFIG.THREAT_NPC_FOV_DEG))
end

local function checkThreats(pawn)
    if not CONFIG.THREATEN then return end
    -- Dois gatilhos: mira de verdade (Character.Aiming) com o alcance/cone originais, e arma
    -- apenas sacada (Character.WeaponUnholstered) com alcance curto e cone largo. O segundo
    -- existe porque o jogador vê o NPC plantado em WISO com a arma na mão e o jogo não marca
    -- Character.Aiming enquanto ele não segura a mira.
    local tags = tagNames(pawn)
    local weaponOut = tags["Character.WeaponUnholstered"] == true
    local aiming = weaponOut and tags["Character.Aiming"] == true
    if not aiming and not (CONFIG.WEAPON_OUT_THREAT and weaponOut) then return end
    local cam, fwd = cameraView(pawn)
    if not cam then return end
    local okp, ploc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not okp then return end
    local coneDeg = aiming and CONFIG.THREAT_CONE_DEG or CONFIG.WEAPON_OUT_CONE_DEG
    local range = aiming and CONFIG.THREAT_RANGE or CONFIG.WEAPON_OUT_RANGE
    local cosMax = math.cos(math.rad(coneDeg))
    local r2 = range ^ 2
    local best, bestDot, bestD = nil, cosMax, nil
    for _, civ in ipairs(allActors(P.civClass)) do
        local ok, cl = false, nil
        if alive(civ) then pcall(function() ok, cl = true, civ:K2_GetActorLocation() end) end
        if ok then
            local d2 = vdist2(cl, ploc)
            if d2 <= r2 then
                local dx, dy, dz = cl.X - cam.X, cl.Y - cam.Y, (cl.Z + 40) - cam.Z
                local len = math.sqrt(dx * dx + dy * dy + dz * dz)
                if len > 1 then
                    local dot = (dx * fwd.X + dy * fwd.Y + dz * fwd.Z) / len
                    -- Só vale o civil que está VENDO o jogador; se o melhor pelo cone da
                    -- câmera estiver de costas, o próximo que vê assume.
                    if dot > bestDot and npcSeesPlayer(civ, pawn) then
                        best, bestDot, bestD = civ, dot, math.sqrt(d2)
                    end
                end
            end
        end
    end
    if best then
        -- Perto (raio da arma na mão) o jogador está vendo o NPC: não usa trace. O
        -- LineOfSightTo falhava para civil sentado/encostado em WISO (o prop/cadeira tapa o
        -- centro da cápsula) e o NPC ficava plantado. Longe (só no ramo da mira) mantém o LOS.
        local seen = true
        if (bestD or 0) > CONFIG.WEAPON_OUT_RANGE then
            pcall(function()
                seen = pawn.Controller:LineOfSightTo(best, { X = 0, Y = 0, Z = 0 }, false)
            end)
        end
        if seen then M.threatenCivilian(best, ploc) end
    end
end

---------------------------------------------------------------------------------------
-- 7. Saque de civil morto (Dinari pelo sistema de economia do jogo)
---------------------------------------------------------------------------------------
-- Aviso curto na tela ("+12 Dinari"): UserWidget + WidgetTree + CanvasPanel + TextBlock montados em
-- código (mesmo padrão do indicador do MafiaPolice). Some sozinho depois de TOAST_SECONDS.
S.toast = S.toast or {}
local function toastEnsure()
    local h = S.toast
    if valid(h.widget) and valid(h.text) then return true end
    if h.failedAt and now() - h.failedAt < 30 then return false end
    local ok, err = pcall(function()
        local gs, world = UEHelpers.GetGameplayStatics(), UEHelpers.GetWorld()
        local gi = gs:GetGameInstance(world)
        if not valid(gi) then error("sem GameInstance") end
        local uw, wt = resolve("/Script/UMG.UserWidget"), resolve("/Script/UMG.WidgetTree")
        local cp, tb = resolve("/Script/UMG.CanvasPanel"), resolve("/Script/UMG.TextBlock")
        if not (uw and wt and cp and tb) then error("classes UMG ausentes") end
        local w = StaticConstructObject(uw, gi, 0)
        if not valid(w) then error("UserWidget não construído") end
        local tree = StaticConstructObject(wt, w, 0)
        if not valid(tree) then error("WidgetTree não construída") end
        w.WidgetTree = tree
        local canvas = StaticConstructObject(cp, tree, 0)
        tree.RootWidget = canvas
        local text = StaticConstructObject(tb, tree, 0)
        if not (valid(canvas) and valid(text)) then error("Canvas/TextBlock não construídos") end
        local slot = canvas:AddChildToCanvas(text)
        if valid(slot) then
            slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.62 }, Maximum = { X = 0.5, Y = 0.62 } })
            slot:SetAlignment({ X = 0.5, Y = 0.5 })
            slot:SetAutoSize(true)
            slot:SetPosition({ X = 0, Y = 0 })
        end
        text:SetJustification(1) -- Center
        text:SetRenderScale({ X = CONFIG.TOAST_SCALE, Y = CONFIG.TOAST_SCALE })
        text:SetRenderTransformPivot({ X = 0.5, Y = 0.5 })
        w:SetColorAndOpacity({ R = 1.0, G = 0.85, B = 0.35, A = 1.0 })
        w:AddToViewport(60)
        w:SetVisibility(1) -- Collapsed
        S.toast = { widget = w, text = text }
    end)
    if not ok then
        log("aviso na tela indisponível: " .. tostring(err))
        S.toast = { failedAt = now() }
        return false
    end
    return true
end

function M.toast(msg)
    if not CONFIG.TOAST then return end
    -- Estilo nativo quando o MafiaUI está carregado; o widget antigo fica de fallback.
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        if pcall(ui.Toast, msg, CONFIG.TOAST_SECONDS, "money") then return end
    end
    if not toastEnsure() then return end
    local h = S.toast
    h.seq = (h.seq or 0) + 1
    local my = h.seq
    pcall(function() h.text:SetText(FText(msg)) end)
    pcall(function() h.widget:SetVisibility(3) end) -- HitTestInvisible
    ExecuteInGameThreadWithDelay(math.floor(CONFIG.TOAST_SECONDS * 1000), function()
        local t = S.toast
        if t and t.seq == my and valid(t.widget) then pcall(function() t.widget:SetVisibility(1) end) end
    end)
end

local function bodyPos(civ)
    local ok, loc = pcall(function()
        local mesh = civ.Mesh
        if not valid(mesh) then error("sem malha") end
        return mesh:GetSocketLocation(FName(CONFIG.RAGDOLL_PELVIS))   -- ragdoll: a pélvis é a posição real
    end)
    if ok and loc then return loc end
    local ok2, l2 = pcall(function() return civ:K2_GetActorLocation() end)
    return ok2 and l2 or nil
end

-- Animação nativa de saquear do herói. Regras (bug ao vivo 11:30: jogador SEM animação depois do
-- saque porque a sequência era tocada com mesh:PlayAnimation single-node, desligando o ABP):
--  * montagem -> pawn:PlayAnimMontage (ABP ativo, volta ao fim);
--  * sequência -> montagem DINÂMICA no slot do ABP (PlaySlotAnimationAsDynamicMontage), nunca
--    single-node; sem AnimInstance/slot válido, não toca nada (melhor sem animação que ABP quebrado);
--  * o asset escolhido e a classe são logados uma vez; AnimationMode nunca é alterado pelo mod.
local function lootAnimKind(a)
    local montageCls, seqCls = resolve(P.animMontageClass), resolve(P.animSeqClass)
    local okM, isM = pcall(function() return montageCls ~= nil and a:IsA(montageCls) end)
    if okM and isM then return "montage" end
    local okS, isS = pcall(function() return seqCls ~= nil and a:IsA(seqCls) end)
    if okS and isS then return "sequence" end
    return nil
end

-- Montagem tem prioridade; a sequência só é escolhida se nenhuma montagem da lista carregou.
local function pickLootAnimation()
    local fallback = nil
    for _, path in ipairs(CONFIG.LOOT_ANIM_ASSETS) do
        local a = resolve(path)
        if usable(a) then
            local kind = lootAnimKind(a)
            if kind == "montage" then return a, "montage", path end
            if kind == "sequence" and not fallback then fallback = { a, path } end
        end
    end
    if fallback then return fallback[1], "sequence", fallback[2] end
    return nil
end

local function playLootAnimation(pawn)
    if not CONFIG.LOOT_ANIMATION or not alive(pawn) then return 0 end
    if now() < (S.lootAnimUntil or 0) then return 0 end   -- não reinicia a animação em cima dela mesma
    local mesh = pawn.Mesh
    if not valid(mesh) then return 0 end
    local anim, kind, path = pickLootAnimation()
    if not anim then return 0 end
    if not S.lootAnimLogged then
        S.lootAnimLogged = true
        log(string.format("saque: animação %s (%s): %s", tostring(kind), tostring(path),
            kind == "montage" and "PlayAnimMontage (ABP ativo)"
                or "PlaySlotAnimationAsDynamicMontage no slot (ABP ativo)"))
    end
    local dur = 0
    local dynMont = nil
    if kind == "montage" then
        local ok, r = pcall(function() return pawn:PlayAnimMontage(anim, 1.0, FName("None")) end)
        if ok and type(r) == "number" and r > 0 then dur = r end
    elseif kind == "sequence" then
        -- Sequência como montagem dinâmica no slot: o ABP continua tocando (nada de single-node).
        local view = nil
        pcall(function() view = mesh:GetAnimInstance() end)
        if valid(view) then
            local okM, mont = pcall(function()
                return view:PlaySlotAnimationAsDynamicMontage(anim,
                    FName(CONFIG.LOOT_SLOT_NAME or "DefaultSlot"), 0.15, 0.15, 1.0, 1, -1.0, 0.0)
            end)
            if okM and valid(mont) then
                dynMont = mont
                local len = 0
                pcall(function() len = mont:GetPlayLength() or 0 end)
                if not (type(len) == "number" and len > 0) then
                    pcall(function() len = anim:GetPlayLength() or 0 end)
                end
                if type(len) == "number" and len > 0 then dur = len end
            end
        end
    end
    if dur <= 0 then return 0 end   -- não tocou: não mexe em AnimationMode/ABP
    -- O montage nativo de loot tem 8,8 s; sem cortar, o jogador fica preso e M.isLooting()
    -- bloqueia roubo/entrada por todo esse tempo. Teto curto + StopAnimMontage no fim.
    local playDur = math.min(dur, CONFIG.LOOT_ANIM_MAX_SECONDS)
    S.lootAnimUntil = now() + playDur
    S.lootBusyUntil = now() + playDur + 0.15   -- contrato M.isLooting (o E do roubo cede a janela)
    S.lootHealPending = true              -- o tick confere AnimationMode/ABP (autocura)
    ExecuteInGameThreadWithDelay(math.floor(playDur * 1000) + 80, function()
        if not alive(pawn) then return end
        pcall(function() pawn:StopAnimMontage(kind == "montage" and anim or dynMont) end)
    end)
    return playDur
end

-- Corpo com loot NATIVO (BP_LootInteractableComponent/BPI_Lootable — polícia/gangue): a classe não
-- está refletida no dump deste build, então a detecção é por componente cujo nome de classe contém
-- "LootInteractable"/"Lootable", tudo em pcall. Civis não têm esse componente: o caminho normal
-- (Dinari + animação do herói) continua. Com componente nativo, o E do mod CEDE ao jogo.
local function hasNativeLoot(body)
    if not alive(body) then return false end
    local compCls = resolve("/Script/Engine.ActorComponent")
    local ok, found = pcall(function()
        if not compCls then return false end
        local arr = body:GetComponentsByClass(compCls)
        local n = 0
        if type(arr) == "table" then
            n = #arr
        elseif arr ~= nil then
            local okN, v = pcall(function() return arr:GetArrayNum() end)
            if okN and type(v) == "number" then n = v end
        end
        if n <= 0 then return false end
        for i = 1, n do
            local comp = arr[i]
            if comp and comp.get then comp = comp:get() end
            local cls = nil
            pcall(function() cls = comp:GetClass() end)
            local n = nil
            pcall(function() n = cls:GetFName():ToString():lower() end)
            if n and (n:find("lootinteractable", 1, true) or n:find("lootable", 1, true)) then return true end
        end
        return false
    end)
    return ok and found == true
end

-- Entrada nativa do carro ativa perto do jogador? O E do saque precisa ceder a ela: o saque
-- toca a animação em SingleNode (desliga o ABP) e a entrada nativa (segurar E) deixa o pawn em
-- MovementMode=None, produzindo a pose T. Campos lidos por propriedade, tudo em pcall; campo
-- ausente/nil = false (não dá para afirmar que o prompt está ativo):
--   v.PlayerInInteractZone                       -- BP_BaseCar_C: jogador na zona da porta
--   v:IsPlayerEnteringBlocked()                  -- entrada bloqueada pelo jogo/roubo
--   v.Interactable_Enter                         -- BP_InteractableSceneComponent_C do prompt
--     comp.InteractableState                     -- 3=InRange, 4=BestTarget
--     comp.PrimaryInteraction.CurrentInteractState -- 2=Available
-- (Estados verificados no MafiaCarTheft, notes/car-theft.md.)
local function vehicleEntryPromptActive(pawn)
    if not alive(pawn) then return false end
    local pl = nil
    pcall(function() pl = pawn:K2_GetActorLocation() end)
    if not pl then return false end
    local r2 = (CONFIG.VEHICLE_ENTRY_PROMPT_CM or 450.0) ^ 2
    for _, v in ipairs(allActors(P.vehicleClass)) do
        if alive(v) then
            local okL, vl = pcall(function() return v:K2_GetActorLocation() end)
            if okL and vl and vdist2(vl, pl) <= r2 then
                -- 1) campo do BP do carro: jogador na zona da porta e entrada não bloqueada.
                local inZone, blocked = false, false
                pcall(function() inZone = v.PlayerInInteractZone == true end)
                pcall(function() blocked = v:IsPlayerEnteringBlocked() == true end)
                if inZone and not blocked then return true end
                -- 2) estado do componente do prompt e da interação primária.
                local comp = nil
                pcall(function() comp = v.Interactable_Enter end)
                if valid(comp) then
                    local st = nil
                    pcall(function() st = comp.InteractableState end)
                    if type(st) == "number" and (st == 3 or st == 4) then
                        local pi = nil
                        pcall(function() pi = comp.PrimaryInteraction end)
                        if valid(pi) then
                            local cur = nil
                            pcall(function() cur = pi.CurrentInteractState end)
                            if cur == 2 then return true end
                        end
                    end
                end
            end
        end
    end
    return false
end

-- Tecla E (compartilhada com o roubo de carro, que só age olhando para um carro a até 4,5 m).
-- Saqueia o corpo não saqueado mais próximo cuja pélvis está a até LOOT_RADIUS na horizontal
-- (|dz| < 2 m) e mais ou menos à frente da câmera (direção horizontal, meio-ângulo LOOT_CONE_DEG).
-- Vale para corpos mortos pelo mod e para qualquer civil em ragdoll (outra causa, estado anterior).
-- Sem corpo perto: não faz nada e não loga (o E pode ser do roubo ou do jogo).
function M.lootLookedAtBody()
    local pawn = getPlayer()
    if not pawn or not S.active or not CONFIG.LOOT then return 0 end
    if vehicleOfAttachment(pawn) then return 0 end   -- saque nativo é a pé; no carro o E é do roubo
    -- MafiaEvents: com o aviso de um evento de rua na tela, o E é do evento.
    local ev = rawget(_G, "MafiaEvents")
    if type(ev) == "table" and type(ev.ClaimsInteract) == "function" then
        local oke, evClaimed = pcall(ev.ClaimsInteract)
        if oke and evClaimed then return 0 end
    end
    -- Roubo de carro em andamento PERTO do carro do job, ou prompt nativo de entrada ativo:
    -- o E pertence ao carro. Um job vivo longe (jogador saqueando um corpo a alguns metros)
    -- NÃO pode bloquear o saque. Ceder evita a T-pose (entrada nativa com o ABP desligado
    -- pela animação de saque). Loga uma vez por episódio, não a cada E.
    local theft = rawget(_G, "CARTHEFT_job")
    local theftNear = false
    if type(theft) == "table" and alive(theft.vehicle) then
        local okV, vl = pcall(function() return theft.vehicle:K2_GetActorLocation() end)
        local okP, pl = pcall(function() return pawn:K2_GetActorLocation() end)
        if okV and okP and vl and pl then
            theftNear = vdist2(vl, pl) <= ((CONFIG.VEHICLE_ENTRY_PROMPT_CM or 450.0) ^ 2)
        end
    end
    if theftNear or vehicleEntryPromptActive(pawn) then
        if not S.lootYieldWarned then
            S.lootYieldWarned = true
            if CONFIG.LOG_HITS then
                log(theftNear and "saque adiado: roubo de carro em andamento"
                    or "saque adiado: prompt de entrada do veículo ativo (E do carro)")
            end
        end
        return 0
    end
    S.lootYieldWarned = false
    local cam, fwd = M._cameraView(pawn)
    local ploc = pawn:K2_GetActorLocation()
    local fx, fy = 0, 0
    if fwd then
        local fl = math.sqrt(fwd.X * fwd.X + fwd.Y * fwd.Y)
        if fl > 0.01 then fx, fy = fwd.X / fl, fwd.Y / fl end
    end
    local cosMax = math.cos(math.rad(CONFIG.LOOT_CONE_DEG))
    local r2 = CONFIG.LOOT_RADIUS ^ 2
    local bestP, bestCiv, bestD = nil, nil, r2
    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
        local cp = objPath(civ)
        local d = cp and S.dead[cp]
        local dead = d ~= nil
        if not dead then
            local okr, rag = pcall(function() return civ:IsRagdollActivated() end)
            dead = okr and rag == true
        end
        local attached = true
        pcall(function() attached = valid(civ:GetAttachParentActor()) end)
        if cp and dead and not attached and not (d and d.looted) then
            local loc = bodyPos(civ)
            if loc and math.abs(loc.Z - ploc.Z) < CONFIG.LOOT_MAX_DZ then
                local dx, dy = loc.X - ploc.X, loc.Y - ploc.Y
                local dd = dx * dx + dy * dy
                if dd <= bestD then
                    local facing = true
                    if fx ~= 0 or fy ~= 0 then
                        local len = math.sqrt(dd)
                        -- colado no corpo (< 1,2 m) não exige direção
                        facing = len < 120 or ((dx * fx + dy * fy) / len) >= cosMax
                    end
                    if facing then bestP, bestCiv, bestD = cp, civ, dd end
                end
            end
        end
        end
    end
    if not bestP then return 0 end
    -- Corpo com loot NATIVO (polícia/gangue): o jogo faz a interação; o mod não dá Dinari por fora
    -- nem marca como saqueado. Civis (sem o componente) seguem no caminho normal abaixo.
    if hasNativeLoot(bestCiv) then
        if not S.nativeLootWarnedAt or now() - S.nativeLootWarnedAt > 30 then
            S.nativeLootWarnedAt = now()
            log("saque: corpo com loot nativo; E deixa o jogo interagir: " .. (bestP:match("[^.]+$") or bestP))
        end
        return 0
    end
    local eco = cdo(P.economy)
    if not eco then log("BPFL_Economy não carregado") return 0 end
    local amount = math.random(CONFIG.LOOT_MIN, CONFIG.LOOT_MAX)
    S.dead[bestP] = S.dead[bestP] or {}
    S.dead[bestP].looted = true          -- impede saque duplo enquanto a animação toca
    local dur = 0
    pcall(function() dur = playLootAnimation(pawn) end)
    local function giveLoot()
        local pl = alive(pawn) and pawn or getPlayer()
        if not alive(pl) then return end
        local eco2 = cdo(P.economy)
        if not eco2 then return end
        local out = {}
        local ok = pcall(function() eco2:AddDinari(amount, pl, out) end)
        if not ok then log("falha ao dar Dinari") return end
        local total = nil
        pcall(function() local o2 = {}; eco2:GetDinari(pl, o2); total = o2.Dinari end)
        log(string.format("saque: +%d Dinari (total %s) de %s%s", amount, tostring(total),
            bestP:match("[^.]+$") or bestP, dur > 0 and string.format(", anim %.2fs", dur) or ""))
        local msg = string.format("+%d Dinari", amount)
        -- UI kit nativo: linha de saque do LootingTextWindow; M.toast já cai no Toast UMG
        -- e no widget antigo se o MafiaUI não estiver carregado ou o nativo falhar.
        local ui = rawget(_G, "MafiaUI")
        local okUi, shown = false, false
        if type(ui) == "table" and type(ui.NativeLoot) == "function" then
            okUi, shown = pcall(ui.NativeLoot, msg, 9)
        end
        if not (okUi and shown == true) then M.toast(msg) end
    end
    local waitMs = dur > 0 and math.floor(dur * CONFIG.LOOT_ANIM_PAY_FRACTION * 1000) or 0
    if waitMs > 0 then
        ExecuteInGameThreadWithDelay(waitMs, function() try("lootGive", giveLoot) end)
    else
        giveLoot()
    end
    return amount
end

---------------------------------------------------------------------------------------
-- Hooks (dispatch por tabela global: recarga por dofile troca a função sem duplicar o hook)
---------------------------------------------------------------------------------------
_G.MCC_DISPATCH = _G.MCC_DISPATCH or {}
local D = _G.MCC_DISPATCH
D.aggregate = function(ctx) try("AggregateHits", onAggregateHits, ctx) end
D.touch = function(...) try("ReportTouchEvent", onTouch, ...) end
D.toggle = nil -- liga/desliga saiu da tecla (Ctrl+F11) para o menu F12; um keybind antigo vira no-op
D.loot = function() try("loot", M.lootLookedAtBody) end

local function registerHooks()
    if not S.hookAggregate then
        local ok, pre, post = pcall(RegisterHook, "/Script/Nero.NeroGAFireWeapon:AggregateHits",
            function(ctx) local f = _G.MCC_DISPATCH.aggregate; if f then f(ctx) end end)
        if ok then S.hookAggregate = { pre, post } log("hook AggregateHits registrado")
        else log("falha no hook AggregateHits: " .. tostring(pre)) end
    end
    if not S.hookTouch then
        local ok, pre, post = pcall(RegisterHook, "/Script/H13AICore.H13AIFunctionLibrary:ReportTouchEvent",
            function(...) local f = _G.MCC_DISPATCH.touch; if f then f(...) end end)
        if ok then S.hookTouch = { pre, post } log("hook ReportTouchEvent registrado")
        else log("falha no hook ReportTouchEvent: " .. tostring(pre)) end
    end
end

---------------------------------------------------------------------------------------
-- Recomposição depois de recarga (estado Lua novo não conhece o que o anterior alterou)
---------------------------------------------------------------------------------------
local function deathMontagePlaying(civ)
    local playing = false
    pcall(function()
        local ai = civ.Mesh:GetAnimInstance()
        if not valid(ai) then return end
        for _, name in pairs(MONTAGES) do
            local m = loadMontage(name)   -- busca/carrega uma vez; depois só cache
            if m and ai:Montage_IsPlaying(m) then playing = true return end
        end
    end)
    return playing
end

local function recoverFromPreviousState()
    -- CVar do freeze: só pode estar no valor de fuga se um estado anterior o deixou assim
    local k = cdo(P.ksl)
    if k then
        local ok, v = pcall(function() return k:GetConsoleVariableFloatValue("H13.CivFreeze.IgnoreDist") end)
        if ok and v and math.abs(v - CONFIG.FREEZE_IGNORE_DIST_WHILE_FLEEING) < 1 and next(S.flee) == nil then
            setFreezeIgnoreDist(CONFIG.FREEZE_IGNORE_DIST_DEFAULT)
            log("CVar H13.CivFreeze.IgnoreDist restaurado (estado anterior)")
        end
    end
    -- civis no meio da montage de morte (o ragdoll atrasado do estado anterior se perdeu)
    for _, civ in ipairs(allActors(P.civClass)) do
        if alive(civ) then
        local ok, rag = pcall(function() return civ:IsRagdollActivated() end)
        if ok then
            local cp = objPath(civ)
            local amb = cp and isAmbientCivilian(civ)
            if rag then
                if amb and not S.dead[cp] then S.dead[cp] = { looted = false } end
            elseif deathMontagePlaying(civ) and amb then
                S.dead[cp] = { looted = false }
                ragdollByPath(cp, nil)
                log("ragdoll pendente concluído: " .. (cp:match("[^.]+$") or cp))
            elseif amb and not S.dead[cp] then
                -- morto sentado por um estado anterior: malha em animação única (pose de morte)
                local single = false
                pcall(function()
                    local mesh = civ.Mesh
                    if valid(mesh) then
                        local mode = mesh.AnimationMode
                        single = type(mode) == "number" and mode == 1
                    end
                end)
                if single then
                    if vehicleOfAttachment(civ) then
                        S.dead[cp] = { looted = false, inVehicle = true }   -- updateSeatedBodies cuida da saída
                    else
                        S.dead[cp] = { looted = false }
                        local addr = nil
                        pcall(function() addr = civ:GetAddress() end)
                        releaseInteraction(civ)
                        local c2 = refetchCiv(civ, cp, addr)
                        if c2 then ragdollByPath(cp, nil, c2) end
                        log("corpo fora do carro concluído: " .. (cp:match("[^.]+$") or cp))
                    end
                end
            end
        end
        end
    end
end

---------------------------------------------------------------------------------------
-- Loop principal
---------------------------------------------------------------------------------------
S.tickCount = S.tickCount or 0
local lastWorld = nil

local function deactivate(pawn)
    -- também roda uma vez por mundo/estado mesmo sem ter ativado: desfaz o que um estado Lua
    -- anterior (antes de uma recarga) possa ter deixado alterado
    if S.active or not S.cleaned then
        S.cleaned = true
        -- Desligar/recarregar não deixa pedidos de fuga órfãos (o MoveTo continuaria).
        local fleeing = civsByPath(S.flee)
        for _, civ in pairs(fleeing) do stopFleeMovement(civ) end
        restoreZones()
        restoreAim(pawn)
        S.flee = {}
        restoreFreezeIfDue(true)
        S.active = false
        log("inativo (" .. tostring(S.reason) .. ")")
    end
end

local function decideActive(pawn)
    if not S.enabled then return false, "desligado" end
    if not inOpenWorld() then return false, "fora do mundo aberto" end
    local fr = inFreeRide()
    S.mode = fr and "freeride" or "mission"
    if fr and not CONFIG.ACTIVE_IN_FREERIDE then return false, "Free Ride desativado na CONFIG" end
    if not fr and not CONFIG.ACTIVE_IN_MISSIONS then return false, "missões desativadas na CONFIG" end
    if not playerHasControl(pawn) then return false, "cinemática/input bloqueado" end
    return true, S.mode
end

local function tick()
    S.tickCount = S.tickCount + 1
    local tc = S.tickCount
    local w = getWorld()
    local wname = w and objPath(w) or nil
    -- S.lastWorld (e não um local) para que recarga por dofile não esqueça os mortos do mundo atual
    if wname ~= S.lastWorld then
        S.lastWorld = wname
        -- pedidos de fuga do mundo anterior: para antes de esquecer as entradas
        local fleeing = civsByPath(S.flee)
        for _, civ in pairs(fleeing) do stopFleeMovement(civ) end
        S.dead, S.hits, S.zones, S.flee, S.meshed, S.vehPrev, S.threat, S.ambient, S.vehThreat = {}, {}, {}, {}, {}, {}, {}, {}, {}
        S.wisoFallback, S.wiso, S.fleeDiag, S.ambientWhy = {}, {}, {}, {}
        S.active = false
        S.recovered = false
        S.cleaned = false
        FAIL_AT = {}
    end
    local pawn = getPlayer()
    if not pawn then return end
    if not S.recovered then
        S.recovered = true
        try("recover", recoverFromPreviousState)
    end
    local on, reason = decideActive(pawn)
    S.reason = reason
    if not on then deactivate(pawn) return end
    if not S.active then S.active = true S.cleaned = false log("ativo: " .. reason) end
    registerHooks()
    -- Autocura do saque: se a animação já terminou e o mesh do jogador ficou em SingleNode (ABP
    -- desligado), devolve o ABP. Só depois da janela do saque e uma vez por animação, para não
    -- interferir em outras animações legítimas.
    if S.lootHealPending and now() > (S.lootAnimUntil or 0) + 0.5 then
        S.lootHealPending = false
        local mesh = nil
        pcall(function() mesh = pawn.Mesh end)
        if valid(mesh) then
            local mode = nil
            pcall(function() mode = mesh.AnimationMode end)
            if type(mode) == "number" and mode ~= 0 then
                pcall(function() mesh:SetAnimationMode(0, false) end)
                if CONFIG.LOG_HITS then log("autocura: ABP do jogador restaurado depois do saque") end
            end
        end
    end

    local unblock = CONFIG.UNBLOCK_WEAPONS and (S.mode == "freeride" or CONFIG.UNBLOCK_WEAPONS_IN_MISSIONS)
    if CONFIG.ALLOW_AIM_AT_CIVILIANS then allowAimAtInnocents(pawn) end
    if unblock then
        if tc % CONFIG.ZONE_SCAN_EVERY_TICKS == 1 then
            local n = neutralizeZones()
            if n > 0 then log(n .. " zona(s) de bloqueio de combate desligada(s)") end
        end
        clearPlayerBlocks(pawn)
    end
    checkRunover(pawn)
    -- Fuga ativa: todo tick (250 ms) para emendar a perna seguinte sem parada perceptível.
    if tc % 2 == 0 or next(S.flee) ~= nil then updateFlee() end
    if tc % 2 == 1 then try("seated", updateSeatedBodies) end
    if tc % 2 == 1 then checkThreats(pawn) end
    if tc % 4 == 2 then enableFleshHits() end
end

if S.loop then pcall(CancelDelayedAction, S.loop) end
S.recovered = false
S.cleaned = false
S.loop = LoopInGameThreadWithDelay(CONFIG.TICK_MS, function() try("tick", tick) end)

-- Teclas: registradas uma vez por estado Lua; o callback despacha pela tabela global.
if not rawget(_G, "MCC_KEYS_REGISTERED") then
    _G.MCC_KEYS_REGISTERED = true
    RegisterKeyBind(CONFIG.LOOT_KEY, function()
        ExecuteInGameThread(function() local f = _G.MCC_DISPATCH.loot; if f then f() end end)
    end)
end

-- Menu F12 (MafiaFreeRide): liga/desliga e opções em tempo real. Desligar desfaz tudo no
-- próximo passo do loop, que aqui roda na hora (zonas, mira, CVar do freeze, fugas).
local function applyNow()
    try("tick", tick)
end
local function boolOption(id, name, key)
    return {
        id = id, name = name, kind = "bool",
        get = function() return CONFIG[key] == true end,
        set = function(v) CONFIG[key] = v == true; applyNow() end,
    }
end
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function" then
        bus.registerModule({
            id = CONFIG.MODULE_ID,
            name = T("Combate a civis", "Civilian combat"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = function(v) S.enabled = v == true; applyNow() end,
            options = {
                boolOption("missions", T("Em missões", "During missions"), "ACTIVE_IN_MISSIONS"),
                boolOption("runover", T("Atropelamento", "Run over civilians"), "RUNOVER"),
                boolOption("threaten", T("Medo da arma apontada", "Fear of an aimed gun"), "THREATEN"),
                boolOption("weapon_out", T("Medo com a arma na mão", "Fear of a drawn gun"), "WEAPON_OUT_THREAT"),
                boolOption("loot", T("Saque de corpos (E)", "Loot bodies (E)"), "LOOT"),
                boolOption("toast", T("Aviso na tela do saque", "On-screen loot notice"), "TOAST"),
            },
        })
    end
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12). E olhando para um corpo saqueia")
