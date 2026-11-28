-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaAllies/Scripts/main.lua. Não editar.
-- MafiaAllies: aliados recrutáveis (a "gangue") que seguem o jogador, lutam por ele e entram no
-- carro dele. Módulo do MafiaFreeRide (id F12 "allies").
--
-- Escopo (MVP aprovado):
--   * Tecla R contextual: olhando para um aliado a <= 6 m, dispensa; senão recruta o membro do
--     módulo mais próximo (<= 4,5 m), depois um NPC do mundo (Torrisi/MafiosiGuard), depois chama
--     a gangue (spawners do jogo, um membro a cada 2 s, fora da vista) e, por fim, avisa que a
--     gangue está completa.
--   * Membros nascem dos spawners Torrisi do jogo (Pistolero p=2, Longgunner p=1, Sharpshooter p=1),
--     adotam a facção 0 (Player) e andam a 450 cm/s. O combate é 100% nativo: o módulo só ajusta
--     facção/ciência do alvo e deixa a IA de combate do jogo lutar.
--   * Follow por MoveToLocation a cada 500 ms, com teleporte de recuperação (> 80 m por 10 s,
--     "catch_up") quando o aliado fica para trás.
--   * Carro: quando o jogador está sentado e o carro está parado, o aliado anda até a lateral e só
--     então senta (EnterSeat é instantâneo); ao sair do carro, desmonta pela ação nativa e
--     desanexa do veículo se continuar preso.
--   * Carro de escolta (F12 "escort_car"): quem não cabe no carro do jogador vai num segundo carro
--     (Dufort30, tag MafiaAlliesEscort) dirigido por um aliado, que segue SEMPRE atrás por um
--     spline dinâmico; o jogador sai, ela estaciona atrás e os aliados descem (updateEscort).
--   * Postura "defensiva" (só reage a ameaça: tiro de NPC hostil perto do jogador/aliado ou dano
--     no jogador) e "agressiva" (também procura hostis perto do jogador a cada 2 s, a pé).
--   * Nada em missão por padrão, nada com jogo pausado, menu F12 aberto, cinemática/input
--     bloqueado ou jogador morto.
--
-- Regras de segurança aplicadas (notes/AGENT_BRIEF.md):
--   * nunca FindAllOf/FindFirstOf; varreduras por GetAllActorsOfClass/GetAllActorsWithTag só fora
--     de laço apertado (evento de tiro, tecla R, defesa nativa a cada 2 s no máximo);
--   * LoadAsset só com caminho completo de objeto _C e classes /Game fixadas no RootSet
--     (UObjectLibrary, _G.MAFIAALLIES_PIN);
--   * todo UObject guardado é conferido por endereço no conjunto vivo + nome antes de ser tocado
--     (valid() sozinho não basta para ator já liberado);
--   * nada de TMap do jogo nem structs complexos montados à mão;
--   * troca de mundo esquece o estado sem tocar nos atores antigos;
--   * recarga por dofile preserva o estado, cancela o loop anterior e não duplica a tecla.
--
-- Teste pela ponte (sem loop/menu): _G.MAFIAALLIES_TEST_MODE = true antes do dofile; depois
-- _G.MafiaAllies.Tick() roda um passo e _G.MafiaAllies.Status() lê o estado.
-- API pública em _G.MafiaAllies (State, Config, Tick, Status, CallGang, RecruitNearest,
-- DismissAll, SetEnabled, SetMissions, SetStance, Shutdown, onKey).
-- Liga/desliga e opções pelo menu F12 (MFR.registerModule, seção "allies" do config.ini).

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

local MOD = "[MafiaAllies] "

---------------------------------------------------------------------------
-- CONFIG (valores padrão; o config.ini é a fonte da verdade em tempo de execução)
---------------------------------------------------------------------------
local CONFIG = {
    ModuleId = "allies",
    StartEnabled = true,

    -- Onde vale. O modo é lido de UH13MissionSubsystem:GetProgressionMode() (só leitura).
    ActiveInFreeRide = true,
    ActiveInMissions = false,
    FreeRideTagMatch = "freeride",
    MissionSubsystemClass = "/Script/H13MissionSystem.H13MissionSubsystem",

    UpdateIntervalMs = 500,

    -- Gangue
    MaxGang = 3,
    Stance = "defensiva",              -- "defensiva" | "agressiva"
    AutoDefend = true,
    NativeDefend = true,
    Vehicle = true,
    CatchUp = true,
    WorldRecruit = true,
    ForceNativeFaction = false,
    Logs = false,
    -- Decisão do usuário 2026-11-28: a gangue é só quem foi recrutado apontando (R); nada
    -- aparece do nada. Por isso a troca de mundo não repõe membros por spawn.
    PersistGang = false,               -- (antigo) repõe os membros do módulo depois de trocar de mundo
    RegroupMinDistance = 1500,         -- H: só reúne quem está a mais de 15 m

    -- Resistência (pedido do usuário 2026-11-28: "morrem rápido para a polícia"). Lido ao vivo
    -- no UH13HealthAttributeSet: jogador MaxHealth 15, Carabinieri/Bandit 5, DamageResistance 0
    -- em todos (escala desconhecida: não usada). O aliado recebe a vida máxima do jogador e
    -- regenera devagar fora de combate.
    Toughness = true,
    AllyMaxHealth = 15,
    AllyRegenPerSec = 0.5,             -- vida por segundo (15 = cheia em 30 s)
    AllyRegenDelaySec = 6,             -- sem levar dano há 6 s
    HealthAttrSetClass = "/Script/H13Health.H13HealthAttributeSet",

    -- Tecla R (contextual)
    RecruitRadius = 450,               -- cm
    DismissAimRadius = 600,
    DismissAimDot = 0.85,
    LeaveDelaySec = 1.5,               -- caminhada curta antes de sumir (membro do módulo)

    -- Spawn (anel de 20-40 m em volta do jogador)
    SpawnMin = 2000,
    SpawnMax = 4000,
    MinGapFromPlayer = 2000,
    MinGapBetweenAllies = 600,
    InViewMinDistance = 2500,          -- pontos na vista só entram se não houver opção fora dela
    ViewConeCos = 0.35,
    SpawnZOffset = 100,
    NavExtent = nil,                   -- tabela única, preenchida abaixo
    NavSnapMax = 300,
    PreloadRetrySec = 30,
    SpawnTimeoutSec = 14,
    CallCooldownSec = 2,
    CallJoinRadius = 500,              -- "chegou" = 5 m do jogador

    -- Follow
    FollowStopRadius = 250,
    FollowMoveRadius = 400,
    FollowAcceptRadius = 150,
    FollowOrderCooldownSec = 1.0,
    WalkSpeed = 450,
    StuckCheckSec = 8,                 -- >15 m e sem aproximar em 8 s => reemite MoveTo
    StuckMoveMinDist = 1500,
    StuckProgressMin = 200,
    CatchUpDistance = 8000,            -- >80 m
    CatchUpSec = 10,
    -- Aliado ainda em "joining" (IA armada pode ignorar o MoveTo): reúne mais cedo.
    JoinCatchUpDistance = 2000,        -- >20 m
    JoinCatchUpSec = 8,
    TeleportOffset = 400,              -- ~4 m ao lado/atrás
    -- Jogador no carro (bug 2026-11-28: carro de 2 lugares pegou fogo): o catch-up teleportava
    -- os aliados sem banco para 4 m do centro do carro EM MOVIMENTO a cada ~11 s; o carro
    -- atropelava/batia neles até pegar fogo, e o follow mandava quem ficou a pé andar até o
    -- centro do carro (subia/encostava na lataria).
    -- Teleporte com o jogador no carro: SEMPRE atrás (pedido do usuário 2026-11-28: ainda
    -- caíam na frente). 15 m fica atrás da câmera; tenta mais longe/perto se não houver navmesh.
    VehicleBehindDistances = { 1500, 2000, 1200, 2500 },
    VehicleBehindLateral = 300,        -- desvio lateral aleatório (+-3 m) para não empilhar
    VehicleClearRadius = 450,          -- ponto do teleporte pelo menos 4,5 m atrás do centro
    VehicleFollowOffset = 550,         -- a pé, espera ao lado do carro (não anda até o centro)
    VehicleStillSec = 2,               -- catch-up com o jogador no carro só com o carro parado há 2 s
    SeatFailBackoffSec = 10,           -- banco não "pegou" duas vezes: fica a pé por 10 s

    -- Combate
    EngageRadius = 6000,               -- aliados a até 60 m do jogador engajam
    ThreatPlayerRadius = 4000,         -- tiro a até 40 m do jogador
    ThreatAllyRadius = 2500,           -- tiro a até 25 m de um aliado (autodefesa)
    ThreatQueueMax = 8,
    EngagedSec = 10,
    HealthDropThreshold = 0.5,         -- queda de vida que dispara a varredura de hostis
    HurtScanRadius = 3000,             -- 30 m
    NativeDefendRadius = 3500,         -- 35 m
    NativeDefendCooldownSec = 2,
    NativeRestoreSec = 20,             -- sem ameaças, devolve a facção original
    NativeRestoreRetrySec = 5,         -- nova tentativa depois de uma falha (NPC não encontrado)
    NativeRestoreExpireSec = 60,       -- desiste (sem tocar) depois disso
    AggressiveScanSec = 2,
    AggressiveRadius = 3000,           -- 30 m
    AggressiveShotRadius = 3000,       -- tiro do jogador: hostil a até 30 m do local do tiro
    -- Polícia atrás do jogador: a gangue luta mesmo na postura defensiva.
    PoliceAssist = true,
    PoliceAssistLevel = 2,             -- MafiaPolice.State.level >= 2 (perseguição/tiro)
    PoliceAssistRadius = 4000,         -- policial vivo a até 40 m do jogador
    PoliceAssistScanSec = 2,
    PoliceClassWords = { "carabinieri", "police", "polizia" },

    -- Veículo
    VehicleBoardRadius = 1200,         -- 12 m
    VehicleMaxSpeed = 150,             -- cm/s: acima disso o aliado não embarca
    BoardWalkOffset = 250,             -- lateral do carro onde o aliado espera
    BoardWalkAcceptRadius = 80,
    BoardEnterRadius = 300,            -- EnterSeat só a <= 3 m (ou após 5 s)
    BoardTimeoutSec = 5,
    BoardRetrySec = 2,
    DismountTimeoutSec = 3,
    DismountHoldSec = 10,              -- tempo máximo que guardamos a referência do carro

    -- Carro de escolta (F12 "escort_car"): aliados sem banco no carro do jogador vão num segundo
    -- carro, dirigido por um deles, que segue o carro do jogador SEMPRE ATRÁS (spline dinâmico,
    -- técnica da viatura do MafiaPolice). Nada disso foi verificado ao vivo ainda.
    EscortCar = true,
    -- Só esta tag no carro: a ActorTag faria o clearAll destruir o carro mesmo na vista/ocupado.
    -- O holder do spline leva as duas (é nosso e pode sumir a qualquer hora).
    EscortTag = "MafiaAlliesEscort",
    -- Dufort30: 4 bancos, spawner usado pelo MafiaTraffic (notes/traffic.md).
    EscortSpawners = {
        { path = "/Game/Nero/Core/Spawners/Vehicles/BP_Spawner_Vehicle_Dufort30.BP_Spawner_Vehicle_Dufort30_C" },
    },
    EscortRequestDelaySec = 4,         -- sobra de aliado por 4 s antes de pedir (dá tempo do embarque normal)
    EscortRetrySec = 5,                -- espera entre tentativas de spawn/reposição
    -- Ponto de spawn/reposição: só ATRÁS do carro do jogador (projeção no eixo dele <= -25 m).
    EscortSpawnMinBehind = 2500,
    EscortSpawnMax = 7000,
    EscortSpawnPreferred = 3500,       -- entre os candidatos, o mais perto de 35 m
    EscortSpawnBehindDistances = { 3000, 4000, 5000, 2500 }, -- reta atrás no navmesh (último recurso)
    EscortInViewMinDistance = 5000,    -- ponto na vista só a >= 50 m (a preferência é fora da vista)
    EscortClearRadius = 700,           -- nenhum outro carro a menos de 7 m do ponto
    EscortSpawnZOffset = 30,
    EscortRenderedTolerance = 0.3,     -- WasRecentlyRendered(0,3 s) também conta como "na vista"
    -- Embarque na escolta
    EscortWalkRadius = 1500,           -- jogador parado e aliado a <= 15 m da escolta: anda até a porta
    EscortBoardTimeoutSec = 8,         -- andando há 8 s: senta de onde está
    EscortSeatMaxSpeed = 200,          -- cm/s: com a escolta mais rápida que isso ninguém entra
    EscortDriverSettleSec = 1,         -- motorista conferido no banco há 1 s antes de partir
    EscortIdleParkSec = 15,            -- pronta sem ninguém para levar por 15 s: estaciona
    -- Seguir (spline dinâmico refeito a cada EscortRepathSec)
    EscortGap = 1500,                  -- distância-alvo atrás do carro do jogador; mais perto freia
    EscortResumeMargin = 500,          -- histerese: volta a andar a EscortGap + 5 m
    EscortRepathSec = 1.5,
    EscortTrailStep = 800,             -- rastro do carro do jogador: um ponto a cada 8 m
    EscortTrailMax = 120,
    EscortTrailResetDistance = 6000,   -- salto maior que isso entre pontos (teleporte): rastro novo
    EscortPathMaxPoints = 60,
    EscortMinSpeed = 500,              -- cm/s
    EscortCloseBonus = 300,            -- até 2x a distância-alvo: velocidade do jogador + 3 m/s
    EscortCatchUpBonus = 900,          -- mais longe: velocidade do jogador + 9 m/s
    EscortMaxSpeed = 2800,
    EscortCruiseSpeed = 1500,          -- indo estacionar, longe do ponto
    EscortParkSpeed = 700,             -- indo estacionar, a menos de 30 m do ponto
    EscortAIStyle = 1,                 -- EVehicleAIStyle: 0 Casual, 1 Racing (o da viatura)
    EscortAvoidObstacles = true,
    EscortCanHitObstacles = false,     -- nunca bater de propósito
    EscortFarDistance = 15000,         -- > 150 m por 10 s, fora da vista: reposiciona atrás
    EscortFarSec = 10,
    EscortStuckSec = 8,                -- sem andar 3 m em 8 s querendo andar: preso
    EscortStuckProgress = 300,
    EscortReverseTries = 2,            -- ré nativa (bReverseDriving) antes de só esperar a reposição
    EscortReverseSec = 2,
    EscortReverseSpeed = 350,
    EscortReverseDistance = 800,
    -- Parar, estacionar e sumir
    EscortParkBehind = 1000,           -- jogador saiu: para 10 m atrás de onde o carro dele ficou
    EscortParkRadius = 500,
    EscortPlayerClearance = 800,       -- jogador a pé a < 8 m da escolta: freia na hora
    EscortStopTimeoutSec = 20,
    EscortReuseRadius = 6000,          -- jogador entra em outro carro com a escolta a <= 60 m: reusa
    EscortDespawnDistance = 8000,      -- some só vazia, fora da vista e a > 80 m
    EscortRetiredCheckSec = 2,
    EscortAbandonHealth = 0.15,        -- GetHealthRatio <= isso: carro largado (MafiaVehicleDamage pega fogo em 0,06)
    EscortAbandonDismountSec = 3,      -- carro largado: desce mesmo se ainda não parou depois disso
    VehicleDamageWreckTag = "MafiaVehicleDamageWreck",

    -- Facções (ENeroFaction em NeroAI_enums.hpp)
    PlayerFaction = 0,
    TorrisiFaction = 1,
    -- Facção dos membros da gangue. NÃO é a 0: SetFactionOfAgent(0) grava FactionName "Player",
    -- que não existe na tabela do NeroFactionSubsystem (a chave é "PlayerFaction"), e facção
    -- desconhecida sai NEUTRA com todo mundo (verificado ao vivo 2026-11-28: "Player" ->
    -- Carabinieri = 1, aliado -> jogador = 1; os aliados ficavam só olhando a polícia).
    -- TorrisiClan tem a mesma linha de PlayerFaction (jogador 0, Carabinieri 2, Bandits 2,
    -- Spadaro 2) e com ela o aliado -> jogador passou a 0 ao vivo.
    GangFaction = 1,
    HostileAttitude = 2,

    -- Missão/objetivos
    ObjectiveIconClass = "/Script/H13MissionSystem.H13ObjectiveIconActor",
    ObjectiveClearRadius = 8000,       -- 80 m
    ObjectiveRefreshSec = 5,

    -- Classes nativas (CDOs /Script, cache permanente)
    NPCCharacterClass = "/Script/Nero.NeroNPCCharacter",
    VehicleClass = "/Script/H13Vehicles.H13Vehicle",

    -- Tags de ator (nunca usar tags de missão/outros mods)
    ActorTag = "MafiaAllies",          -- spawners e personagens criados pelo módulo
    SpawnerTag = "MafiaAlliesSpawner",
    MemberTag = "MafiaAlliesMember",   -- membros da gangue (inclusive NPCs do mundo)

    -- Filtros de nome de classe (minúsculas)
    RecruitClassInclude = { "torrisi", "mafiosiguard" },
    NativeDefenderInclude = { "torrisi", "mafiosiguard" },
    ClassExclude = { "enemy", "puppet", "wiso", "mission", "story", "cinematic", "cutscene" },
    TagExclude = { "mission", "story", "cinematic", "cutscene", "wiso", "objective", "scripted" },

    -- HUD (F12 "hud"): marcadores "ALIADO n" acima da cabeça + linha fixa "GANGUE n/3".
    Hud = true,
    HudZ = 48,
    HudMarkerHeight = 120,             -- cm acima do ator para projetar o marcador
    HudTitlePos = { X = 24, Y = 24 },
    HudMarkerVisible = 0,              -- ESlateVisibility::Visible
    HudMarkerHidden = 1,               -- ESlateVisibility::Collapsed
    HudHitTestInvisible = 3,           -- ESlateVisibility::HitTestInvisible (não captura input)

    -- Nomes de exibição da gangue. O corpo do spawner não-Civ é uma classe-base genérica
    -- (a classe pode dizer "Carabinieri"), mas a definição é MafiosiGuard: nunca mostramos
    -- o nome da classe; o nome vem daqui e o papel vem da definição (roleOfDefinition).
    GangNames = { "Bruno", "Marco", "Nino", "Salvatore", "Vito", "Rocco", "Turi", "Peppe" },

    -- Spawners de personagem (caminho completo do objeto _C, exigido pelo LoadAsset).
    -- TESTE AO VIVO: os BP_Spawner_Char_Civ_Torrisi_* (pasta Civilian/Torrisi/) geraram
    -- BP_CivilianMale_C com BP_CivilianController_C e SEM NeroHealthComponent — civis, não
    -- combatentes. Os não-Civ de MafiosiGuards são combatentes verificados (NeroHealthComponent
    -- + BP_NeroNPCAIController_C). Pesos: Pistolero 2, Longgunner 1, Shotgunner 1.
    -- Bandit: papel móvel (patrulha/combate) — verificado ao vivo andando até o jogador.
    -- MafiosiGuard/Torrisi são papel de GUARDA estático/tethered (os NPCs parados da Villa).
    Spawners = {
        { path = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Pistolero.BP_Spawner_Char_Bandit_Pistolero_C", weight = 2, role = "Mafioso" },
        { path = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Longgunner.BP_Spawner_Char_Bandit_Longgunner_C", weight = 1, role = "Mafioso" },
        { path = "/Game/Nero/Core/Spawners/Characters/Bandits/BP_Spawner_Char_Bandit_Shotgunner.BP_Spawner_Char_Bandit_Shotgunner_C", weight = 1, role = "Mafioso" },
    },
    -- Reserva: se um Bandit não carregar, usa os MafiosiGuard NÃO-Civ (combatentes, mas de
    -- papel estático de guarda). Nenhum caminho Civilian/ é mais usado.
    FallbackSpawners = {
        { path = "/Game/Nero/Core/Spawners/Characters/MafiosiGuards/BP_Spawner_Char_MafiosiGuard_Pistolero.BP_Spawner_Char_MafiosiGuard_Pistolero_C", weight = 2, role = "Mafioso" },
        { path = "/Game/Nero/Core/Spawners/Characters/MafiosiGuards/BP_Spawner_Char_MafiosiGuard_Longgunner.BP_Spawner_Char_MafiosiGuard_Longgunner_C", weight = 1, role = "Mafioso" },
        { path = "/Game/Nero/Core/Spawners/Characters/MafiosiGuards/BP_Spawner_Char_MafiosiGuard_Shotgunner.BP_Spawner_Char_MafiosiGuard_Shotgunner_C", weight = 1, role = "Mafioso" },
    },
}
CONFIG.NavExtent = { X = 500, Y = 500, Z = 1000 }

local function log(msg)
    print(MOD .. tostring(msg) .. "\n")
    if _G.MAFIAALLIES_TEST_MODE then
        _G.MAFIAALLIES_logbuf = _G.MAFIAALLIES_logbuf or {}
        table.insert(_G.MAFIAALLIES_logbuf, tostring(msg))
    end
end

local function dbg(msg)
    if _G.MAFIAALLIES_TEST_MODE or CONFIG.Logs then log(msg) end
end

local function toast(text, kind)
    if _G.MAFIAALLIES_TEST_MODE then return end
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" and type(ui.Toast) == "function" then
        pcall(ui.Toast, text, 3, kind or "info")
    end
end

local function emit(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, event, data)
    end
end

---------------------------------------------------------------------------
-- Barramento MFR local quando o módulo roda sozinho (mesmo contrato do MafiaPolice).
---------------------------------------------------------------------------
if not rawget(_G, "MFR") then
    _G.MFR = { listeners = {} }
    function _G.MFR.on(event, owner, fn)
        local list = _G.MFR.listeners[event] or {}
        _G.MFR.listeners[event] = list
        list[owner] = fn
    end
    function _G.MFR.emit(event, data)
        for owner, fn in pairs(_G.MFR.listeners[event] or {}) do
            local ok, err = pcall(fn, data)
            if not ok then print(string.format("[MFR] ouvinte %s de %s falhou: %s\n", owner, event, tostring(err))) end
        end
    end
end

---------------------------------------------------------------------------
-- Acesso ao mundo/jogador sem FindAllOf (mesmo caminho do MafiaPedestrians)
---------------------------------------------------------------------------
local function okObj(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function safeWorld()
    local engine = UEHelpers.GetEngine()
    if not okObj(engine) then return nil end
    local vp = engine.GameViewport
    if not okObj(vp) then return nil end
    local w = vp.World
    if okObj(w) then return w end
    return nil
end

local GS = {
    GetGameplayStatics = function() return UEHelpers.GetGameplayStatics() end,
    GetWorld = function() return safeWorld() end,
    GetPlayerController = function()
        local w = safeWorld()
        if not w then return nil end
        local pc = UEHelpers.GetGameplayStatics():GetPlayerController(w, 0)
        if okObj(pc) then return pc end
        return nil
    end,
    GetPlayer = function()
        local w = safeWorld()
        if not w then return nil end
        local p = UEHelpers.GetGameplayStatics():GetPlayerPawn(w, 0)
        if okObj(p) then return p end
        return nil
    end,
}

---------------------------------------------------------------------------
-- Estado (recarga segura)
---------------------------------------------------------------------------
local STATE_VERSION = 1
local prevApi = rawget(_G, "MafiaAllies")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.MAFIAALLIES_TEST_MODE then
    S = prevState
    S.menuRegistered = false
    S.swept = true                     -- os atores já são nossos: varrer de novo os destruiria
else
    S = {
        version = STATE_VERSION,
        gang = {},                    -- { module, world, spawner, char, phase, ... } (UObjects conferidos)
        enabled = false,
        active = false,
        swept = false,
        live = {},                    -- [endereço] = true no tick atual (nunca guarda UObject)
        liveAt = nil,
        objectives = {},
        objectivesAt = nil,
        missionSubsystem = nil,
        classCache = {},              -- nativos /Script: cache permanente
        bpClassCache = {},            -- classes /Game fixadas no RootSet
        preloadAt = nil,
        modeName = nil,
        worldName = nil,
        worldAddr = nil,
        pendingThreats = {},          -- fila { x, y, z, shooter, byPlayer } (callback não toca UObject)
        lastThreatAt = nil,
        nativeDefended = {},          -- [endereço] = { name, faction }
        nextNativeDefendAt = 0,
        lastHealth = nil,
        healthPlayerAddr = nil,
        npcList = nil,
        npcMap = nil,
        npcAt = nil,
        playerVehicle = nil,
        nextAggressiveAt = 0,
        nextCallAt = 0,
        callPending = 0,
        callFail = 0,
        persistCount = nil,
        lastSpawnReason = nil,
        lastError = nil,
        menuRegistered = false,
        stats = { spawned = 0, recruited = 0, dismissed = 0, died = 0, engaged = 0,
                  native = 0, teleports = 0, seated = 0, boardOrders = 0, dismounts = 0, orders = 0 },
    }
end

-- Campos novos também em estado herdado.
S.gang = S.gang or {}
S.stats = S.stats or {}
S.pendingThreats = S.pendingThreats or {}
S.nativeDefended = S.nativeDefended or {}
S.classCache = S.classCache or {}
S.bpClassCache = S.bpClassCache or {}
S.live = S.live or {}
S.liveOk = false                       -- só vira true depois de uma varredura por tag bem-sucedida
S.objectives = S.objectives or {}
S.hud = S.hud or {}
S.playerTeam = S.playerTeam or nil     -- FGenericTeamId do jogador (struct nativo, não UObject)
S.lastReportEnemy = S.lastReportEnemy or nil
S.lastReportAt = S.lastReportAt or 0
S.nextNativeRestoreAt = S.nextNativeRestoreAt or nil
-- Carro de escolta: S.escort = { phase, spawner, vehicle, holder, spline, ... } (refs conferidas
-- por endereço + nome no conjunto vivo); carros largados esperando sumir; rastro do carro do jogador.
S.escort = S.escort or nil
S.escortRetired = S.escortRetired or {}
S.escortTrail = S.escortTrail or {}

-- Config lida a cada carga: o config.ini é a fonte da verdade (o menu grava cada mudança).
do
    local bus = rawget(_G, "MFR")
    local function setting(key, default)
        if type(bus) == "table" and type(bus.getSetting) == "function" then
            local ok, v = pcall(bus.getSetting, CONFIG.ModuleId, key, default)
            if ok and type(v) == type(default) then return v end
        end
        return default
    end
    S.enabled = setting("enabled", CONFIG.StartEnabled)
    CONFIG.ActiveInMissions = setting("missions", CONFIG.ActiveInMissions)
    local stance = setting("stance", CONFIG.Stance)
    if stance == "defensiva" or stance == "agressiva" then CONFIG.Stance = stance end
    CONFIG.AutoDefend = setting("auto_defend", CONFIG.AutoDefend)
    CONFIG.NativeDefend = setting("native_defend", CONFIG.NativeDefend)
    CONFIG.Vehicle = setting("vehicle", CONFIG.Vehicle)
    CONFIG.CatchUp = setting("catch_up", CONFIG.CatchUp)
    CONFIG.WorldRecruit = setting("world_recruit", CONFIG.WorldRecruit)
    CONFIG.ForceNativeFaction = setting("force_faction", CONFIG.ForceNativeFaction)
    CONFIG.Logs = setting("logs", CONFIG.Logs)
    CONFIG.Hud = setting("hud", CONFIG.Hud)
    CONFIG.EscortCar = setting("escort_car", CONFIG.EscortCar)
    CONFIG.Toughness = setting("toughness", CONFIG.Toughness)
end

---------------------------------------------------------------------------
-- Utilitários (pcall NÃO pega access violation: confira antes de tocar)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    if not (ok and r == true) then return false end
    local okU, unreach = pcall(function() return o:HasAnyInternalFlags(0x10000000) end) -- Unreachable
    if okU and unreach then return false end
    -- Só atores têm bActorIsBeingDestroyed; em classe/componente/asset o pcall falha e o objeto
    -- continua válido (valid é usado nos dois casos aqui).
    local okD, dying = pcall(function() return o.bActorIsBeingDestroyed end)
    return not (okD and dying == true)
end

-- Ator vivo: válido e não marcado para destruição. O campo é confiável; IsActorBeingDestroyed()
-- chamado pela Lua devolveu false para atores já destruídos (notes/traffic.md).
local function alive(a)
    if not valid(a) then return false end
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end) -- Unreachable
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

-- Ler o endereço é seguro mesmo em referência já liberada (só lê o ponteiro guardado).
local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and a and a ~= 0 then return a end
    return nil
end

local function nameOf(o)
    if o == nil then return nil end
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    if ok then return n end
    return nil
end

local function sameObj(a, b)
    local x, y = addrOf(a), addrOf(b)
    return x ~= nil and x == y
end

local function classNameOf(actor)
    if actor == nil then return nil end
    local ok, cn = pcall(function() return actor:GetClass():GetFName():ToString() end)
    if ok and type(cn) == "string" then return cn end
    return nil
end

local function vec(x, y, z) return { X = x, Y = y, Z = z } end

-- Distância horizontal, em cm lineares (o bug de comparar com quadrados do MafiaPedestrians
-- foi evitado: todas as comparações deste módulo são lineares).
local function dist(a, b)
    if not (a and b) then return math.huge end
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

local function dist3(a, b)
    if not (a and b) then return math.huge end
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Tempo de jogo (para na pausa). os.clock() é CPU e corre muito mais rápido.
local function now()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if valid(gs) and valid(w) then
        local ok, t = pcall(function() return gs:GetTimeSeconds(w) end)
        if ok and type(t) == "number" then return t end
    end
    return os.time()
end

local function playerContext()
    local world, player, pc = GS.GetWorld(), GS.GetPlayer(), GS.GetPlayerController()
    if not (valid(world) and valid(player)) then return nil end
    local okL, loc = pcall(function() return player:K2_GetActorLocation() end)
    if not okL or type(loc) ~= "table" then return nil end
    local camLoc, camFwd = nil, nil
    if valid(pc) then
        local okC, cm = pcall(function() return pc.PlayerCameraManager end)
        if okC and valid(cm) then
            local ok1, l = pcall(function() return cm:GetCameraLocation() end)
            local ok2, r = pcall(function() return cm:GetCameraRotation() end)
            if ok1 and ok2 and type(l) == "table" and type(r) == "table" then
                camLoc = l
                local yaw, pitch = math.rad(r.Yaw), math.rad(r.Pitch)
                camFwd = vec(math.cos(pitch) * math.cos(yaw),
                             math.cos(pitch) * math.sin(yaw),
                             math.sin(pitch))
            end
        end
    end
    return { world = world, player = player, pc = pc, playerLoc = loc,
             camLoc = camLoc, camFwd = camFwd }
end

local function inView(camLoc, camFwd, p)
    if not (camLoc and camFwd and p) then return false end
    local dx, dy, dz = p.X - camLoc.X, p.Y - camLoc.Y, (p.Z or 0) - camLoc.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    return (dx * camFwd.X + dy * camFwd.Y + dz * camFwd.Z) / len > CONFIG.ViewConeCos
end

local function playerHealth(player)
    if not valid(player) then return nil end
    local ok, hc = pcall(function() return player.NeroHealthComponent end)
    if not (ok and valid(hc)) then return nil end
    local ok2, h = pcall(function() return hc:GetHealth() end)
    if ok2 and type(h) == "number" then return h end
    return nil
end

local function playerAlive(player)
    if not valid(player) then return false end
    local ok, hc = pcall(function() return player.NeroHealthComponent end)
    if not ok or not valid(hc) then return true end
    local ok2, isAlive = pcall(function() return hc:IsAlive() end)
    if ok2 and isAlive == false then return false end
    return true
end

local function gamePaused()
    local gs, w = GS.GetGameplayStatics(), GS.GetWorld()
    if not (valid(gs) and valid(w)) then return false end
    local ok, p = pcall(function() return gs:IsGamePaused(w) end)
    return ok and p == true
end

local function menuOpen()
    local menu = rawget(_G, "MafiaMenu")
    if type(menu) == "table" and type(menu.IsOpen) == "function" then
        local ok, open = pcall(menu.IsOpen)
        return ok and open == true
    end
    return false
end

-- Cinemática/sequência roteirizada/input bloqueado pelo jogo: mesmo gate do MCC
-- (MafiaCivilianCombat/Scripts/main.lua:643-656): IsInputEnabled, movimento E visão
-- ignorados, e tags nativas de cinemática no pawn. O menu F12 é descontado antes.
local function playerBlocked(pc)
    if not valid(pc) then return true end
    local okCtrl, res = pcall(function()
        if pc.IsInputEnabled and not pc:IsInputEnabled() then return false end
        if pc:IsMoveInputIgnored() and pc:IsLookInputIgnored() then return false end
        return true
    end)
    if okCtrl and res == false then return true end
    local cinematic = false
    pcall(function()
        local pawn = pc.Pawn
        if not valid(pawn) then return end
        local t = {}
        pawn:GetOwnedGameplayTags(t)
        for _, x in ipairs(t.GameplayTags or {}) do
            local name = nil
            pcall(function() name = x:get().TagName:ToString() end)
            if name == "Character.InCinematic" or name == "Character.Cinematic" then
                cinematic = true
                break
            end
        end
    end)
    return cinematic
end

local function pickWeighted(list)
    local total = 0
    for _, e in ipairs(list) do total = total + (e.weight or 1) end
    if total <= 0 then return nil end
    local r = math.random() * total
    for _, e in ipairs(list) do
        r = r - (e.weight or 1)
        if r <= 0 then return e end
    end
    return list[#list]
end

local function lowerHas(s, word)
    return type(s) == "string" and s:lower():find(word, 1, true) ~= nil
end

local function classNameExcluded(cn)
    if type(cn) ~= "string" then return true end
    local l = cn:lower()
    for _, w in ipairs(CONFIG.ClassExclude) do
        if l:find(w, 1, true) then return true end
    end
    return false
end

local function classMatchesAny(cn, words)
    if type(cn) ~= "string" then return false end
    local l = cn:lower()
    for _, w in ipairs(words) do
        if l:find(w, 1, true) then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Classes e fixação no RootSet (lição do crash de GC do MafiaTraffic)
---------------------------------------------------------------------------
-- Nativos (/Script/.../Default__...): nunca liberados; cada caminho é resolvido uma vez.
-- LoadAsset primeiro (sem varredura); StaticFindObject só como tentativa única para path nativo.
local MISSING = {}
local function cdo(path)
    local c = S.classCache[path]
    if c ~= nil then return c end
    if MISSING[path] then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    c = (ok and valid(loaded)) and loaded or nil
    if not c then
        local ok2, found = pcall(StaticFindObject, path)
        if ok2 and valid(found) then c = found end
    end
    if valid(c) then S.classCache[path] = c; return c end
    MISSING[path] = true
    log("não encontrado: " .. tostring(path))
    return nil
end

local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

-- Objeto de fixação próprio (um por estado Lua, guardado em _G). Pacote transiente achado por
-- GameInstance -> GameEngine -> Package /Engine/Transient (mesmo caminho verificado no MafiaPolice).
local function pinLibrary()
    local lib = rawget(_G, "MAFIAALLIES_PIN")
    if valid(lib) then return lib end
    local libCls = cdo("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = GS.GetWorld()
        local gi = valid(world) and world.OwningGameInstance or nil
        local eng = valid(gi) and gi:GetOuter() or nil
        local p = valid(eng) and eng:GetOuter() or nil
        if valid(p) and p:GetFullName() == "Package /Engine/Transient" then pkg = p end
    end)
    if not (libCls and valid(pkg)) then
        log("ERRO: sem pacote transiente para fixar classes")
        return nil
    end
    local ok, created = pcall(StaticConstructObject, libCls, pkg, 0, 0, RF_INTERNAL_ROOTSET)
    if not ok or not valid(created) then
        log("ERRO: não criou o objeto de fixação de classes")
        return nil
    end
    local ok2, rooted = pcall(function() return created:HasAnyInternalFlags(RF_INTERNAL_ROOTSET) end)
    if not (ok2 and rooted) then
        log("ERRO: objeto de fixação fora do RootSet")
        return nil
    end
    _G.MAFIAALLIES_PIN = created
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

local function unpinAll()
    local lib = rawget(_G, "MAFIAALLIES_PIN")
    if valid(lib) then pcall(function() lib.Objects:Empty() end) end
    S.bpClassCache = {}
    S.preloadAt = nil
end

local function getClass(fullPath)
    local c = S.bpClassCache and S.bpClassCache[fullPath]
    if c ~= nil and valid(c) and not condemned(c) then return c end
    return nil
end

local function loadAndPin(fullPath)
    local ok, c = pcall(LoadAsset, fullPath)
    if not ok or not valid(c) or condemned(c) then return nil end
    if not pinObject(c) then return nil end
    return c
end

-- Carrega e fixa todas as classes de spawner. Chamado quando ativo; no tick só lê o cache.
-- Uma falha fica em espera de PreloadRetrySec para não repetir LoadAsset a cada tick.
local function preloadClasses(t)
    S.bpClassCache = S.bpClassCache or {}
    local missing = 0
    local function loadList(list)
        for _, entry in ipairs(list) do
            local p = entry.path
            if not getClass(p) then
                if S.preloadAt and t - S.preloadAt < CONFIG.PreloadRetrySec then
                    missing = missing + 1
                else
                    local c = loadAndPin(p)
                    if c then S.bpClassCache[p] = c else missing = missing + 1; dbg("classe indisponível: " .. p) end
                end
            end
        end
    end
    loadList(CONFIG.Spawners)
    loadList(CONFIG.FallbackSpawners)
    loadList(CONFIG.EscortSpawners)
    if missing > 0 and not (S.preloadAt and t - S.preloadAt < CONFIG.PreloadRetrySec) then
        S.preloadAt = t
    end
    return missing == 0
end

---------------------------------------------------------------------------
-- Modo de jogo e subsistema de missão (só leitura)
---------------------------------------------------------------------------
local function missionSubsystem()
    if valid(S.missionSubsystem) then return S.missionSubsystem end
    local lib = cdo("/Script/Engine.Default__SubsystemBlueprintLibrary")
    local cls = cdo(CONFIG.MissionSubsystemClass)
    local world = GS.GetWorld()
    if not (lib and cls and valid(world)) then return nil end
    local ok, ss = pcall(function() return lib:GetWorldSubsystem(world, cls) end)
    if ok and valid(ss) then S.missionSubsystem = ss; return ss end
    return nil
end

local function progressionName()
    local ms = missionSubsystem()
    if not valid(ms) then return nil end
    local ok, name = pcall(function() return ms:GetProgressionMode().TagName:ToString() end)
    if not ok or type(name) ~= "string" or name == "" or name == "None" then return nil end
    return name
end

-- true = pode agir (Free Ride com ActiveInFreeRide ou missão com ActiveInMissions).
local function modeAllowed()
    local mode = progressionName()
    S.modeName = mode
    local fr = nil
    if mode then fr = mode:lower():find(CONFIG.FreeRideTagMatch, 1, true) ~= nil end
    local allowed = (fr == true and CONFIG.ActiveInFreeRide) or (fr == false and CONFIG.ActiveInMissions)
    return allowed == true
end

---------------------------------------------------------------------------
-- Navmesh
---------------------------------------------------------------------------
local function navigation()
    return cdo("/Script/NavigationSystem.Default__NavigationSystemV1")
end

local function projectToNav(nav, world, p, extent)
    if not (nav and world and p) then return nil end
    local out = {}
    local ok, r = pcall(function()
        return nav:K2_ProjectPointToNavigation(world, p, out, nil, nil,
            extent or CONFIG.NavExtent)
    end)
    if ok and r == true and type(out) == "table"
        and type(out.X) == "number" and type(out.Y) == "number" and type(out.Z) == "number" then
        return out
    end
    return nil
end

---------------------------------------------------------------------------
-- Atores do mundo, objetivos e conjunto vivo
---------------------------------------------------------------------------
local function outActors(out)
    local list = {}
    for _, a in ipairs(out) do
        local actor = (type(a) == "userdata" and a.get) and a:get() or a
        if alive(actor) then list[#list + 1] = actor end
    end
    return list
end

local function actorsOfClass(classPath)
    local cls, gs, world = cdo(classPath), GS.GetGameplayStatics(), GS.GetWorld()
    if not (cls and valid(gs) and valid(world)) then return {} end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsOfClass(world, cls, out) end)
    if not ok then return {} end
    return outActors(out)
end

local function actorsWithTag(tag)
    local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
    if not (valid(gs) and valid(world)) then return nil end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsWithTag(world, FName(tag), out) end)
    if not ok then return nil end
    return outActors(out)
end

local function locOf(a)
    if a == nil then return nil end
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if ok and type(l) == "table" then return l end
    return nil
end

local function refreshObjectives()
    local t = now()
    if S.objectivesAt and t - S.objectivesAt < CONFIG.ObjectiveRefreshSec then return end
    S.objectivesAt = t
    local list = {}
    for _, a in ipairs(actorsOfClass(CONFIG.ObjectiveIconClass)) do
        local l = locOf(a)
        if l then list[#list + 1] = vec(l.X, l.Y, l.Z) end
    end
    S.objectives = list
end

local function nearObjective(p)
    for _, o in ipairs(S.objectives or {}) do
        if dist(o, p) < CONFIG.ObjectiveClearRadius then return true end
    end
    return false
end

-- Lê as tags de ator (TArray<FName>) e diz se alguma parece de missão/roteiro.
local function hasMissionishTag(actor)
    if actor == nil then return false end
    local ok, tags = pcall(function() return actor.Tags end)
    if not ok or type(tags) ~= "table" then return false end
    local n = #tags
    if n > 32 then n = 32 end
    for i = 1, n do
        local tag = tags[i]
        if tag ~= nil then
            local name = nil
            pcall(function() name = tag:ToString() end)
            if type(name) == "string" then
                local l = name:lower()
                for _, w in ipairs(CONFIG.TagExclude) do
                    if l:find(w, 1, true) then return true end
                end
            end
        end
    end
    return false
end

local function addTag(actor, tag)
    if not alive(actor) then return end
    pcall(function()
        local name = FName(tag)
        if actor:ActorHasTag(name) then return end
        local tags = actor.Tags
        tags[#tags + 1] = name
    end)
end

-- Remove uma tag de ator. O TArray do UE4SS aceita table.remove (mesmo caminho que usa
-- __len/__index); depois relemos ActorHasTag e avisamos no log se a tag persistiu.
local function removeTag(actor, tag)
    if not alive(actor) then return false end
    local ok = pcall(function()
        if not actor:ActorHasTag(FName(tag)) then return end
        local tags = actor.Tags
        for i = #tags, 1, -1 do
            local e = tags[i]
            if e ~= nil then
                local name = nil
                pcall(function() name = e:ToString() end)
                if name == tag then table.remove(tags, i); break end
            end
        end
    end)
    local still = true
    pcall(function() still = actor:ActorHasTag(FName(tag)) == true end)
    if still then
        log("aviso: tag " .. tostring(tag) .. " não removida de " .. tostring(nameOf(actor)))
    end
    return ok and not still
end

local function refreshLive()
    local a = actorsWithTag(CONFIG.ActorTag)
    local m = actorsWithTag(CONFIG.MemberTag)
    local esc = actorsWithTag(CONFIG.EscortTag)   -- carro de escolta (sem a ActorTag de propósito)
    if a == nil or m == nil or esc == nil then
        -- Varredura falhou: NÃO substitui o conjunto (referências guardadas podem estar
        -- liberadas). O tick não trata "fora do conjunto" como morte enquanto liveOk=false.
        S.liveOk = false
        return false
    end
    local set = {}
    for _, x in ipairs(a) do
        local ad = addrOf(x)
        if ad then set[ad] = true end
    end
    for _, x in ipairs(m) do
        local ad = addrOf(x)
        if ad then set[ad] = true end
    end
    for _, x in ipairs(esc) do
        local ad = addrOf(x)
        if ad then set[ad] = true end
    end
    S.live = set
    S.liveAt = now()
    S.liveOk = true
    return true
end

local function liveAdd(o)
    local ad = addrOf(o)
    if ad then
        S.live = S.live or {}
        S.live[ad] = true
    end
end

local function isLive(o, expectedName)
    if o == nil then return false end
    local ad = addrOf(o)
    if not ad or not (S.live and S.live[ad] == true) then return false end
    if expectedName ~= nil and nameOf(o) ~= expectedName then return false end
    return true
end

local function destroyActor(a)
    if not alive(a) then return end
    pcall(function() a:K2_DestroyActor() end)
end

---------------------------------------------------------------------------
-- Ponto de spawn: anel de 20-40 m, fora da vista quando possível, longe de objetivos
---------------------------------------------------------------------------
-- Amostras de rua do MafiaTraffic: apenas tabelas Lua (nunca toca spline/ator de outro mod).
local function trafficSamples()
    local api = rawget(_G, "MafiaTraffic")
    local state = type(api) == "table" and api.State or nil
    local samples = type(state) == "table" and state.samples or nil
    if type(samples) ~= "table" then return nil end
    return samples
end

local function farFromAllies(p)
    for _, rec in ipairs(S.gang) do
        local o = rec.char or rec.spawner
        local nm = rec.charName or rec.spawnerName
        if o and isLive(o, nm) then
            local l = locOf(o)
            if l and dist(l, p) < CONFIG.MinGapBetweenAllies then return false end
        end
    end
    return true
end

-- Mesmo espírito do spawnPointNear do MafiaPedestrians (com o fix de distância linear): rua
-- deslocada para o lado quando há amostras, senão anel de navmesh. Só pontos fora da vista na
-- primeira escolha; se não houver nenhum, aceita na vista (preferência, não exigência).
local function spawnPointNear(ctx)
    refreshObjectives()
    local nav, world = navigation(), ctx.world
    local samples = trafficSamples()
    local cands = {}

    local function addCandidate(p, outView)
        if type(p) ~= "table" or type(p.X) ~= "number" or type(p.Y) ~= "number" then return end
        local d = dist(p, ctx.playerLoc)
        if d < math.max(CONFIG.SpawnMin, CONFIG.MinGapFromPlayer) or d > CONFIG.SpawnMax then return end
        if nearObjective(p) then return end
        if not farFromAllies(p) then return end
        cands[#cands + 1] = { p = p, outView = outView }
    end

    if samples then
        local added = 0
        for _, pts in pairs(samples) do
            if type(pts) == "table" and #pts >= 2 then
                for i = 1, #pts do
                    local p = pts[i]
                    if type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number" then
                        local d = dist(p, ctx.playerLoc)
                        if d >= math.max(CONFIG.SpawnMin, CONFIG.MinGapFromPlayer) and d <= CONFIG.SpawnMax then
                            local q = pts[i + 1] or pts[i - 1] or p
                            local dx, dy = (q.X or 0) - p.X, (q.Y or 0) - p.Y
                            local len = math.sqrt(dx * dx + dy * dy)
                            local side = (math.random() < 0.5) and -1 or 1
                            local raw = vec(p.X, p.Y, p.Z or 0)
                            if len > 1 then
                                raw = vec(p.X + (-dy / len) * side * 350,
                                          p.Y + (dx / len) * side * 350,
                                          p.Z or 0)
                            end
                            local snapped = projectToNav(nav, world, raw)
                            if snapped and dist(snapped, raw) <= CONFIG.NavSnapMax then
                                addCandidate(vec(snapped.X, snapped.Y, snapped.Z),
                                    not inView(ctx.camLoc, ctx.camFwd, snapped))
                                added = added + 1
                                if added >= 40 then break end
                            end
                        end
                    end
                end
            end
            if added >= 40 then break end
        end
    end

    if #cands < 12 then
        for _ = 1, 16 do
            local a = math.random() * math.pi * 2
            local d = CONFIG.SpawnMin + math.random() * (CONFIG.SpawnMax - CONFIG.SpawnMin)
            local raw = vec(ctx.playerLoc.X + math.cos(a) * d,
                            ctx.playerLoc.Y + math.sin(a) * d,
                            ctx.playerLoc.Z)
            local snapped = projectToNav(nav, world, raw)
            if snapped and dist(snapped, raw) <= CONFIG.NavSnapMax then
                addCandidate(vec(snapped.X, snapped.Y, snapped.Z),
                    not inView(ctx.camLoc, ctx.camFwd, snapped))
            end
            if #cands >= 24 then break end
        end
    end

    S.lastSpawnDiag = { candidates = #cands, samples = samples ~= nil, nav = nav ~= nil }
    if #cands == 0 then S.lastSpawnReason = "sem ponto"; return nil end
    local pool = {}
    for _, c in ipairs(cands) do
        if c.outView then pool[#pool + 1] = c end
    end
    if #pool == 0 then pool = cands end
    local c = pool[math.random(1, #pool)]
    local p = c.p
    return vec(p.X, p.Y, p.Z + CONFIG.SpawnZOffset)
end

---------------------------------------------------------------------------
-- Spawners do jogo (padrão verificado MafiaPolice/MafiaTraffic/MafiaPedestrians)
---------------------------------------------------------------------------
local function spawnSpawner(classPath, loc, rot)
    local cls = getClass(classPath)
    if not cls then S.lastSpawnReason = "classe nao fixada"; dbg("classe não fixada: " .. tostring(classPath)); return nil end
    local world = GS.GetWorld()
    if not valid(world) then S.lastSpawnReason = "sem world"; return nil end
    local actor = nil
    local ok, err = pcall(function() actor = world:SpawnActor(cls, loc, rot) end)
    if not ok then S.lastSpawnReason = "SpawnActor erro: " .. tostring(err); return nil end
    if not alive(actor) then S.lastSpawnReason = "SpawnActor nil"; return nil end
    addTag(actor, CONFIG.ActorTag)
    addTag(actor, CONFIG.SpawnerTag)
    local comp = nil
    pcall(function() comp = actor.ActorSpawner end)
    if not valid(comp) then
        S.lastSpawnReason = "sem ActorSpawner"
        log("spawner sem ActorSpawner: " .. tostring(classPath))
        destroyActor(actor)
        return nil
    end
    local okAuto, auto = pcall(function() return comp.bAutoSpawn end)
    if not (okAuto and auto == true) then
        pcall(function() comp:SpawnAsynchronous() end)
    end
    return actor
end

local function spawnedInstance(spawnerActor)
    if not alive(spawnerActor) then return nil end
    local comp = nil
    pcall(function() comp = spawnerActor.ActorSpawner end)
    if not valid(comp) then return nil end
    local ok, inst = pcall(function() return comp:GetSpawnedActorInstance() end)
    if ok and alive(inst) then return inst end
    return nil
end

-- Cancela pendência, solta a instância (o ator continua no mundo) e destrói o spawner.
-- Destruir um spawner com bAutoDestroy sem soltar destruiria a instância junto.
local function detachAndDestroySpawner(spawner, instance)
    if not alive(spawner) then return end
    local comp = nil
    pcall(function() comp = spawner.ActorSpawner end)
    if valid(comp) then
        pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
        if instance ~= nil and alive(instance) then
            pcall(function() comp:RemoveSpawnedActorInstance(instance) end)
        end
    end
    destroyActor(spawner)
end

---------------------------------------------------------------------------
-- Facção, controle e combate nativo (nada de IA de tiro própria)
---------------------------------------------------------------------------
local function aiLib()
    return cdo("/Script/NeroAI.Default__NeroAIFunctionLibrary")
end

local function h13Lib()
    return cdo("/Script/H13AICore.Default__H13AIFunctionLibrary")
end

local function factionsLib()
    return cdo("/Script/H13AICore.Default__H13Factions")
end

-- FGenericTeamId do jogador, lido uma vez (struct nativo; nunca montamos à mão).
-- SetFactionOfAgent NÃO muda o team ID — sem isto o aliado fica time 1 e a IA não ataca.
local function playerTeamId()
    if S.playerTeam ~= nil then return S.playerTeam end
    local lib = factionsLib()
    if not lib then return nil end
    local ok, team = pcall(function() return lib:GetPlayerTeamID() end)
    if ok and team ~= nil then
        S.playerTeam = team
        return team
    end
    dbg("GetPlayerTeamID indisponível")
    return nil
end

-- Aplica o time no controller: K2_SetGenericTeamID é o caminho; SetTeam é o fallback.
local function setControllerTeam(ctrl, team)
    if not (alive(ctrl) and team ~= nil) then return false end
    local ok = pcall(function() ctrl:K2_SetGenericTeamID(team) end)
    if ok then
        S.stats.teamSet = (S.stats.teamSet or 0) + 1
        return true
    end
    local ok2 = pcall(function() ctrl:SetTeam(team) end)
    if ok2 then S.stats.teamSet = (S.stats.teamSet or 0) + 1 end
    return ok2
end

-- Time original de um NPC do mundo (lido ANTES de qualquer mudança; nil = não mexer).
local function readTeamOf(ctrl)
    local lib = h13Lib()
    local world = GS.GetWorld()
    if not (lib and alive(ctrl) and valid(world)) then return nil end
    local ok, team = pcall(function() return lib:GetTeamID(world, ctrl) end)
    if ok and team ~= nil then return team end
    return nil
end

local function controllerOf(ch)
    if not alive(ch) then return nil end
    local ok, c = pcall(function() return ch.Controller end)
    if ok and alive(c) then return c end
    return nil
end

local function charAlive(ch)
    if not alive(ch) then return false end
    local ok, hc = pcall(function() return ch.NeroHealthComponent end)
    if ok and valid(hc) then
        local ok2, a = pcall(function() return hc:IsAlive() end)
        if ok2 and a == false then return false end
    end
    return true
end

local function setFaction(ch, faction)
    local lib = aiLib()
    if not (lib and alive(ch)) then return false end
    local ok = pcall(function() lib:SetFactionOfAgent(ch, faction) end)
    return ok
end

local function attitudeToPlayer(ctrl, player)
    local lib = h13Lib()
    if not (lib and alive(ctrl) and alive(player)) then return nil end
    local ok, r = pcall(function() return lib:GetTeamAttitude(ctrl, player) end)
    if ok and type(r) == "number" then return r end
    return nil
end

-- Torna o agente ciente do alvo. Ally: sem decaimento e sem bloquear o ícone de estado.
-- NPC nativo de defesa: com decaimento e bloqueio do ícone (true, true), como no brief.
local function makeAware(ch, target, allowDecay, blockIcon)
    local lib = aiLib()
    if not (lib and alive(ch) and alive(target)) then return false end
    local ok = pcall(function()
        lib:SetAgentToFullyAwareForTarget(ch, target, {}, allowDecay == true, blockIcon == true)
    end)
    return ok
end

local function targetingComponent(ctrl)
    if not alive(ctrl) then return nil end
    local ok, tc = pcall(function() return ctrl.TargetingComponent end)
    if ok and valid(tc) then return tc end
    return nil
end

-- Reforço: aponta o componente de alvo nativo para o inimigo (só se o controller expõe).
local function nudgeTarget(ch, enemy)
    local ctrl = controllerOf(ch)
    if not ctrl then return false end
    local tc = targetingComponent(ctrl)
    if not tc then return false end
    local ok = pcall(function() tc:SetTargetActor(enemy) end)
    return ok
end

-- Alvo vivo que não o jogador (usado para não interromper combate nativo com ordens de follow).
local function hasLiveEnemyTarget(ch, player)
    local ctrl = controllerOf(ch)
    if not ctrl then return false end
    local tc = targetingComponent(ctrl)
    if not tc then return false end
    local ok, tgt = pcall(function() return tc:GetTargetActor() end)
    if not (ok and alive(tgt)) then return false end
    if sameObj(tgt, player) then return false end
    return true
end

-- Estímulo forçado-hostil: é o caminho que faz a IA nativa atacar alvo NEUTRO (verificado no
-- teste MafiaPolice/tests/stim.lua). O policial é time 1 e a atitude dele para o aliado é
-- neutra; ciência do alvo sozinha não basta.
local function awarenessComponent(ch, ctrl)
    local cls = cdo("/Script/H13AIPerceptionAndAwareness.H13AIAwarenessComponent")
    if not cls then return nil end
    local comp = nil
    if alive(ctrl) then
        pcall(function() comp = ctrl:GetComponentByClass(cls) end)
    end
    if not valid(comp) and alive(ch) then
        pcall(function() comp = ch:GetComponentByClass(cls) end)
    end
    if valid(comp) then return comp end
    return nil
end

-- O `false` é bCheckAttitude: sem checar atitude, o estímulo entra mesmo sendo neutro.
local function forceHostileStimulus(ch, enemy)
    local ctrl = controllerOf(ch)
    local ac = awarenessComponent(ch, ctrl)
    if not ac then return false end
    local sense = cdo("/Script/AIModule.AISense_Sight")
    local settings = cdo("/Script/NeroAI.Default__NeroAIGameplayTagSettings")
    local tag = nil
    if valid(settings) then
        local okTag, tg = pcall(function() return settings.AIStimulusForceHostileTag end)
        if okTag then tag = tg end
    end
    if not (valid(sense) and tag ~= nil) then return false end
    local ok = pcall(function() ac:ManuallyAddStimulus(enemy, sense, tag, false) end)
    return ok
end

-- Evento de time: o time do jogador recebe o inimigo (reforço ao stimulus).
local function reportTeamEvent(ctx, enemy)
    local lib = h13Lib()
    local world = GS.GetWorld()
    if not (lib and valid(world) and alive(enemy) and alive(ctx.player)) then return false end
    local el = locOf(enemy)
    if not el then return false end
    local ok = pcall(function()
        lib:ReportTeamEvent(world, ctx.player, enemy, el, 5000, 0.0, 1.0)
    end)
    return ok
end

---------------------------------------------------------------------------
-- Identidade e facção dos membros
---------------------------------------------------------------------------
-- Papel pela DEFINIÇÃO do NPC (equivalente a path(def) na ponte): a classe gerada pelo
-- spawner não-Civ pode ser a base Carabinieri, mas a definição diz a facção real.
local function roleOfDefinition(ch)
    if not alive(ch) then return nil end
    local def = nil
    pcall(function() def = ch.NPCSpawnDefinition end)
    if not valid(def) then return nil end
    local full = nil
    pcall(function() full = def:GetFullName() end)
    if type(full) ~= "string" then return nil end
    local l = full:lower()
    if l:find("mafiosiguard", 1, true) then return "Mafioso" end
    if l:find("torrisi", 1, true) then return "Torrisi" end
    if l:find("guarda", 1, true) or l:find("carabinieri", 1, true) then return "Carabiniere" end
    return nil
end

-- Nome legível: prefere o PAPEL da definição (nunca a classe-base); só cai no nome da
-- classe quando não há definição reconhecida.
local function displayNameOf(ch)
    local role = roleOfDefinition(ch)
    if role then return role end
    local cn = classNameOf(ch)
    if type(cn) == "string" and cn ~= "" then
        local s = cn:gsub("^BP_", ""):gsub("_C$", ""):gsub("_", " ")
        return s
    end
    return nameOf(ch) or T("Aliado", "Ally")
end

local function usedGangNames()
    local used = {}
    for _, rec in ipairs(S.gang) do
        if rec.displayName then used[rec.displayName] = true end
    end
    return used
end

-- Nome único entre os membros atuais; pool esgotado => "Mafioso".
local function pickGangName()
    local used = usedGangNames()
    local free = {}
    for _, n in ipairs(CONFIG.GangNames) do
        if not used[n] then free[#free + 1] = n end
    end
    if #free > 0 then return free[math.random(1, #free)] end
    return "Mafioso"
end

-- "Bruno (Mafioso)" para toast/label; o nome puro vai para Status().names e eventos.
local function memberLabel(rec)
    local nm = rec.displayName or rec.charName or T("Aliado", "Ally")
    if rec.role and rec.role ~= "" then return nm .. " (" .. rec.role .. ")" end
    return nm
end

local function maxWalkSpeedOf(ch)
    local ok, cm = pcall(function() return ch.CharacterMovement end)
    if not (ok and valid(cm)) then return nil end
    local ok2, sp = pcall(function() return cm.MaxWalkSpeed end)
    if ok2 and type(sp) == "number" then return sp end
    return nil
end

local function factionEnumFromName(name)
    if type(name) ~= "string" then return nil end
    local l = name:lower()
    if l:find("player", 1, true) then return CONFIG.PlayerFaction end
    if l:find("torrisi", 1, true) then return 1 end
    if l:find("spadaro", 1, true) then return 2 end
    if l:find("galente", 1, true) then return 3 end
    if l:find("carabinieri", 1, true) then return 4 end
    if l:find("bandit", 1, true) then return 5 end
    if l:find("labor", 1, true) then return 6 end
    return nil
end

-- Melhor esforço de leitura da facção original via NPCSpawnDefinition.FactionName; sem isso,
-- assume Torrisi (1) como manda o brief.
local function originalFactionOf(ch)
    local ok, def = pcall(function() return ch.NPCSpawnDefinition end)
    if ok and valid(def) then
        local ok2, fn = pcall(function() return def.FactionName end)
        if ok2 and fn ~= nil then
            local ok3, s = pcall(function() return fn:ToString() end)
            if ok3 then
                local e = factionEnumFromName(s)
                if e ~= nil then return e end
            end
        end
    end
    return CONFIG.TorrisiFaction
end

-- Facção da gangue (GangFaction = TorrisiClan) + velocidade de caminhada de combate. Guarda a velocidade original.
-- Sem a leitura confiável de MaxWalkSpeed, NÃO mexe na velocidade nativa.
-- Vida do aliado pelo atributo nativo (UH13HealthAttributeSet via
-- NeroHealthComponent.AbilitySystemComponent:GetAttributeSet). Escreve só os floats
-- BaseValue/CurrentValue já existentes; nenhum struct é montado nem passado a UFunction.
-- Numa tabela para não somar locais no chunk (limite de 200 do Lua 5.4).
local Toughness = {}

function Toughness.set(rec)
    local ch = rec.char
    if not alive(ch) then return nil end
    local as = rec.attrSet
    if as ~= nil and valid(as) then return as end
    local cls = cdo(CONFIG.HealthAttrSetClass)
    if not cls then return nil end
    local found = nil
    pcall(function()
        local asc = ch.NeroHealthComponent.AbilitySystemComponent
        if valid(asc) then found = asc:GetAttributeSet(cls) end
    end)
    if valid(found) then rec.attrSet = found; return found end
    return nil
end

function Toughness.read(as, field)
    local ok, v = pcall(function() return as[field].CurrentValue end)
    if ok and type(v) == "number" then return v end
    return nil
end

function Toughness.write(as, field, v)
    return pcall(function()
        as[field].BaseValue = v
        as[field].CurrentValue = v
    end)
end

function Toughness.apply(rec)
    if not CONFIG.Toughness or rec.toughApplied then return end
    if not charAlive(rec.char) then return end
    local as = Toughness.set(rec)
    if not as then dbg("resistência: atributo de vida não encontrado"); return end
    local max = Toughness.read(as, "MaxHealth")
    local hp = Toughness.read(as, "Health")
    if not (max and hp) or hp <= 0 then return end
    rec.origMaxHealth = rec.origMaxHealth or max
    if max < CONFIG.AllyMaxHealth then
        Toughness.write(as, "MaxHealth", CONFIG.AllyMaxHealth)
        Toughness.write(as, "Health", CONFIG.AllyMaxHealth)
    end
    rec.toughApplied = true
    rec.lastHp = Toughness.read(as, "Health")
    dbg(string.format("resistência: %s vida %.1f/%.1f -> %s", tostring(rec.displayName), hp, max,
        tostring(rec.lastHp)))
end

-- Regeneração lenta fora de combate; chamada no tick para cada membro vivo.
function Toughness.regen(rec, t)
    if not CONFIG.Toughness or not rec.toughApplied then return end
    if not charAlive(rec.char) then return end
    local as = Toughness.set(rec)
    if not as then return end
    local hp = Toughness.read(as, "Health")
    local max = Toughness.read(as, "MaxHealth")
    if not (hp and max) or hp <= 0 then return end
    if rec.lastHp and hp < rec.lastHp - 0.001 then rec.lastHurtAt = t end
    local dt = rec.lastRegenAt and (t - rec.lastRegenAt) or 0
    rec.lastRegenAt = t
    if hp < max and t - (rec.lastHurtAt or -math.huge) >= CONFIG.AllyRegenDelaySec
        and dt > 0 and dt < 2 then
        local nh = math.min(max, hp + CONFIG.AllyRegenPerSec * dt)
        Toughness.write(as, "Health", nh)
        hp = nh
    end
    rec.lastHp = hp
end

-- Recruta do mundo dispensado volta à vida máxima original (vida atual limitada a ela).
function Toughness.restore(rec)
    if not rec.toughApplied or not rec.origMaxHealth then return end
    if not charAlive(rec.char) then return end
    local as = Toughness.set(rec)
    if not as then return end
    Toughness.write(as, "MaxHealth", rec.origMaxHealth)
    local hp = Toughness.read(as, "Health")
    if hp and hp > rec.origMaxHealth then Toughness.write(as, "Health", rec.origMaxHealth) end
    rec.toughApplied = false
end

local function setupMember(rec)
    local ch = rec.char
    if not alive(ch) then return end
    pcall(setFaction, ch, CONFIG.GangFaction)
    pcall(Toughness.apply, rec)
    -- SetFactionOfAgent não muda o team ID: aplica o time do jogador no controller.
    -- Recruta do mundo só muda se o time original foi lido (senão a defesa nativa age).
    local ctrl = controllerOf(ch)
    if ctrl then
        if rec.world then
            if rec.origTeam ~= nil then setControllerTeam(ctrl, playerTeamId()) end
        else
            setControllerTeam(ctrl, playerTeamId())
        end
    end
    local ok, cm = pcall(function() return ch.CharacterMovement end)
    if ok and valid(cm) then
        if rec.origSpeed == nil then
            rec.origSpeed = maxWalkSpeedOf(ch)
        end
        if rec.origSpeed ~= nil then
            pcall(function() cm.MaxWalkSpeed = CONFIG.WalkSpeed end)
            rec.speedSet = true
        end
    end
end

-- Devolve facção e velocidade originais de um NPC do mundo recrutado. Não toca em morto.
local function restoreWorldMember(rec)
    local ch = rec.char
    if not (alive(ch) and charAlive(ch)) then return end
    pcall(setFaction, ch, rec.origFaction or CONFIG.TorrisiFaction)
    pcall(Toughness.restore, rec)
    -- Só restaura o time se ele foi lido e, portanto, alterado.
    local ctrl = controllerOf(ch)
    if ctrl and rec.origTeam ~= nil then setControllerTeam(ctrl, rec.origTeam) end
    if rec.origSpeed ~= nil then
        local ok, cm = pcall(function() return ch.CharacterMovement end)
        if ok and valid(cm) then pcall(function() cm.MaxWalkSpeed = rec.origSpeed end) end
    end
end

-- Quantos membros ocupam vaga (quem está saindo já liberou a vaga).
local function gangSize()
    local n = 0
    for _, rec in ipairs(S.gang) do
        if rec.phase ~= "leaving" and rec.phase ~= "done" then n = n + 1 end
    end
    return n
end

local function inGang(actor)
    local ad = addrOf(actor)
    if not ad then return false end
    for _, rec in ipairs(S.gang) do
        if addrOf(rec.char) == ad then return true end
    end
    return false
end

local function gangAddrSet()
    local set = {}
    for _, rec in ipairs(S.gang) do
        local ad = addrOf(rec.char)
        if ad then set[ad] = true end
    end
    return set
end

---------------------------------------------------------------------------
-- Varredura de NPCs do jogo (cache curto; nunca tocamos referência guardada fora da janela)
---------------------------------------------------------------------------
-- Devolve a lista e o mapa [endereço] = ator. Uma varredura por tick/evento (cache de 0,3 s).
local function liveNPCs(forceFresh)
    local t = now()
    if not forceFresh and S.npcAt and t - S.npcAt <= 0.3 and S.npcList and S.npcMap then
        return S.npcList, S.npcMap
    end
    local list, map = {}, {}
    for _, a in ipairs(actorsOfClass(CONFIG.NPCCharacterClass)) do
        local ad = addrOf(a)
        if ad then
            list[#list + 1] = a
            map[ad] = a
        end
    end
    S.npcList, S.npcMap, S.npcAt = list, map, t
    return list, map
end

-- Hostil mais próximo de um ponto, com filtro de nome ANTES de ler posição (crash 15:41).
-- classWords (opcional): só classes cujo nome contém uma dessas palavras (ex.: polícia).
-- accept (opcional): predicado extra sobre o candidato (ator), lido no tick.
local function nearestHostileNPC(ctx, center, radius, forceFresh, classWords, accept)
    local list = liveNPCs(forceFresh)
    local best, bestD = nil, nil
    local gangSet = gangAddrSet()
    for _, a in ipairs(list) do
        if not sameObj(a, ctx.player) then
            local cn = classNameOf(a)
            if cn and not classNameExcluded(cn) and not hasMissionishTag(a)
                and (classWords == nil or classMatchesAny(cn, classWords)) then
                local ad = addrOf(a)
                if ad and not gangSet[ad] then
                    local l = locOf(a)
                    if l then
                        local d = dist(l, center)
                        if d <= radius then
                            local ctrl = controllerOf(a)
                            local att = ctrl and attitudeToPlayer(ctrl, ctx.player) or nil
                            if att == CONFIG.HostileAttitude and charAlive(a)
                                and (accept == nil or accept(a)) then
                                if not bestD or d < bestD then
                                    best, bestD = a, d
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

---------------------------------------------------------------------------
-- Follow: parar perto, andar longe, não interromper combate, recuperar quem ficou
---------------------------------------------------------------------------
local function memberEngaged(rec, t, player)
    if (rec.engagedUntil or 0) > t then return true end
    -- Alvo do TargetingComponent só conta como combate se for hostil ao jogador e estiver
    -- perto do aliado; qualquer outro alvo (civil, missão, longe) não suspende o follow.
    local ch = rec.char
    if not ch then return false end
    local ctrl = controllerOf(ch)
    if not ctrl then return false end
    local tc = targetingComponent(ctrl)
    if not tc then return false end
    local ok, tgt = pcall(function() return tc:GetTargetActor() end)
    if not (ok and alive(tgt) and not sameObj(tgt, player)) then return false end
    local tctrl = controllerOf(tgt)
    if not tctrl then return false end
    if attitudeToPlayer(tctrl, player) ~= CONFIG.HostileAttitude then return false end
    local l = locOf(ch)
    local tl = locOf(tgt)
    if not (l and tl) then return false end
    return dist(l, tl) <= CONFIG.EngageRadius
end

local function hdist(a, b)
    local dx, dy = a.X - b.X, a.Y - b.Y
    return math.sqrt(dx * dx + dy * dy)
end

-- O jogador dentro do carro continua sendo o alvo do follow: o destino vira o veículo.
-- Com `from` (posição do aliado), o destino é um ponto ao lado do carro, na direção do aliado,
-- a VehicleFollowOffset do centro: quem ficou sem banco espera ao lado, sem andar contra a
-- lataria. Sem `from`, devolve o centro do carro (distância do catch-up).
local function followDestination(ctx, vehicle, from)
    if vehicle and alive(vehicle) then
        local c = locOf(vehicle)
        if c then
            if from then
                local h = hdist(from, c)
                if h > 1 then
                    local k = CONFIG.VehicleFollowOffset / h
                    return vec(c.X + (from.X - c.X) * k, c.Y + (from.Y - c.Y) * k, c.Z)
                end
            end
            return c
        end
    end
    return ctx.playerLoc
end

-- Pontos candidatos do teleporte. A pé: anel aleatório a TeleportOffset. Com o jogador no carro
-- (vehicle = ator): SEMPRE atrás do carro, a VehicleBehindDistances do centro (atrás da câmera,
-- sem pop-in na frente), com desvio lateral aleatório; nunca na frente (o jogador arranca e
-- atropela). Devolve nil quando o carro não dá a direção: sem direção, não teleporta.
local function teleportCandidates(target, vehicle)
    local list = {}
    if not vehicle then
        for _ = 1, 4 do
            local a = math.random() * math.pi * 2
            list[#list + 1] = vec(target.X + math.cos(a) * CONFIG.TeleportOffset,
                                  target.Y + math.sin(a) * CONFIG.TeleportOffset, target.Z)
        end
        return list, nil
    end
    local fwd = nil
    pcall(function() fwd = vehicle:GetActorForwardVector() end)
    if not (fwd and type(fwd.X) == "number" and type(fwd.Y) == "number") then return nil, nil end
    local fl = math.sqrt(fwd.X * fwd.X + fwd.Y * fwd.Y)
    if fl < 0.1 then return nil, nil end   -- carro de pé/capotado: sem "atrás" confiável
    local fx, fy = fwd.X / fl, fwd.Y / fl
    local rx, ry = -fy, fx
    for _, back in ipairs(CONFIG.VehicleBehindDistances) do
        local side = (math.random() * 2 - 1) * CONFIG.VehicleBehindLateral
        list[#list + 1] = vec(target.X - fx * back + rx * side,
                              target.Y - fy * back + ry * side, target.Z)
    end
    return list, { X = fx, Y = fy }
end

-- vehicle: o carro do jogador (target = seu centro). O ponto precisa continuar atrás do carro
-- depois do snap no navmesh (projeção no eixo do carro <= -VehicleClearRadius).
local function teleportBeside(rec, ctx, target, vehicle)
    local ch = rec.char
    if not (alive(ch) and target) then return false end
    local nav, world = navigation(), ctx.world
    local candidates, fwd = teleportCandidates(target, vehicle)
    if not candidates then return false end
    for _, raw in ipairs(candidates) do
        local snapped = projectToNav(nav, world, raw)
        local behind = true
        if snapped and fwd then
            local along = (snapped.X - target.X) * fwd.X + (snapped.Y - target.Y) * fwd.Y
            behind = along <= -CONFIG.VehicleClearRadius
        end
        if snapped and dist(snapped, raw) <= CONFIG.NavSnapMax and behind then
            local rot = { Pitch = 0, Yaw = 0, Roll = 0 }
            -- K2_TeleportTo devolve bool: já voltou false (sem erro) para um ponto colado no
            -- jogador; sem checar o retorno o catch-up contava teleporte que não aconteceu.
            local ok, ret = pcall(function() return ch:K2_TeleportTo(snapped, rot) end)
            if ok and ret ~= false then return true end
            -- Fallback que funciona ao vivo: K2_SetActorLocation (BlueprintCallable).
            local ok2, ret2 = pcall(function() return ch:K2_SetActorLocation(snapped, false, {}, true) end)
            if ok2 and ret2 == true then return true end
        end
    end
    return false
end

local function updateCatchUp(rec, ctx, t, vehicle)
    if not CONFIG.CatchUp then rec.farSince = nil; return end
    if S.liveOk == false then return end     -- sem conjunto vivo confiável: não toca nas refs
    local phase = rec.phase
    if phase == "seated" or phase == "boarding" or phase == "dismounting" or phase == "leaving" then
        rec.farSince = nil
        return
    end
    -- Jogador no carro: nunca teleporta para perto de um carro em movimento (ele atropela/bate
    -- no aliado). Espera o carro ficar parado VehicleStillSec; aí o aliado reaparece ao lado e o
    -- embarque normal decide se há banco.
    if vehicle then
        local still = S.vehicleStillSince
        if not still or t - still < CONFIG.VehicleStillSec then
            rec.farSince = nil
            return
        end
    end
    local ch = rec.char
    if not (ch and isLive(ch, rec.charName)) then return end
    local l = locOf(ch)
    if not l then return end
    local target = followDestination(ctx, vehicle)
    local d = dist(l, target)
    -- Em "joining" a IA armada pode ignorar o MoveTo (estado nativo de spawn): reúne mais cedo,
    -- com teleporte, para a gangue chegar junta no combate.
    local joining = phase == "joining"
    local farDist = joining and CONFIG.JoinCatchUpDistance or CONFIG.CatchUpDistance
    local farSec = joining and CONFIG.JoinCatchUpSec or CONFIG.CatchUpSec
    if d >= farDist then
        rec.farSince = rec.farSince or t
        if t - rec.farSince >= farSec then
            if teleportBeside(rec, ctx, target, vehicle) then
                rec.farSince = nil
                rec.stopped = false
                rec.lastOrderAt = nil
                rec.stuckAt, rec.stuckDist = nil, nil
                S.stats.teleports = (S.stats.teleports or 0) + 1
                log(joining and "reunião: aliado teleportado para perto do jogador"
                    or "catch-up: aliado teleportado para perto do jogador")
            else
                rec.farSince = t
            end
        end
    else
        rec.farSince = nil
    end
end

local function updateFollow(rec, ctx, t, vehicle)
    if S.liveOk == false then return end     -- sem conjunto vivo confiável: não emite ordens
    local phase = rec.phase
    if phase ~= "active" and phase ~= "joining" then return end
    local ch = rec.char
    if not (ch and isLive(ch, rec.charName)) then return end
    if not charAlive(ch) then return end
    local l = locOf(ch)
    if not l then return end
    local dest = followDestination(ctx, vehicle, l)
    local d = dist(l, dest)

    -- Combate nativo em andamento: não emitir ordem nenhuma.
    if memberEngaged(rec, t, ctx.player) then
        rec.stopped = false
        return
    end

    if d <= CONFIG.FollowStopRadius then
        if not rec.stopped then
            local ctrl = controllerOf(ch)
            if ctrl then pcall(function() ctrl:StopMovement() end) end
            rec.stopped = true
        end
        rec.stuckAt, rec.stuckDist = nil, nil
        return
    end

    -- Stuck check: >15 m do jogador e sem aproximar 2 m em 8 s => reemite o MoveTo.
    local stuck = false
    if d > CONFIG.StuckMoveMinDist then
        if t - (rec.stuckAt or 0) >= CONFIG.StuckCheckSec then
            if rec.stuckDist and d >= rec.stuckDist - CONFIG.StuckProgressMin then stuck = true end
            rec.stuckDist = d
            rec.stuckAt = t
        end
    else
        rec.stuckAt, rec.stuckDist = nil, nil
    end

    if d < CONFIG.FollowMoveRadius and not stuck then return end
    if not stuck and t - (rec.lastOrderAt or 0) < CONFIG.FollowOrderCooldownSec then return end
    local ctrl = controllerOf(ch)
    if not ctrl then return end
    local ok = pcall(function()
        ctrl:MoveToLocation(dest, CONFIG.FollowAcceptRadius, false, true, true, false, nil, false)
    end)
    if ok then
        rec.lastOrderAt = t
        rec.stopped = false
        S.stats.orders = (S.stats.orders or 0) + 1
    end
end

---------------------------------------------------------------------------
-- Veículo: detecção, bancos, embarque andando até a porta e desembarque
---------------------------------------------------------------------------
local function vehicleSpeed(vehicle)
    if not alive(vehicle) then return nil end
    local ok, v = pcall(function() return vehicle:GetVelocity() end)
    if ok and type(v) == "table" and type(v.X) == "number" then
        local x, y, z = v.X, v.Y or 0, v.Z or 0
        return math.sqrt(x * x + y * y + z * z)
    end
    return nil
end

local function isVehicle(a)
    local cls = cdo(CONFIG.VehicleClass)
    if not (cls and alive(a)) then return false end
    local ok, r = pcall(function() return a:IsA(cls) end)
    return ok and r == true
end

-- NPC sentado/preso a um veículo não pode ser recrutado nem receber defesa nativa.
local function seatedInVehicle(a)
    if not alive(a) then return false end
    local par = nil
    pcall(function() par = a:GetAttachParentActor() end)
    return valid(par) and isVehicle(par)
end

-- O pawn do jogador fica anexado ao veículo (ou ao componente de banco, cujo dono é o veículo).
local function playerVehicle(ctx)
    if not ctx then return nil end
    local attach = nil
    pcall(function() attach = ctx.player:GetAttachParentActor() end)
    if not alive(attach) then return nil end
    if not isVehicle(attach) then return nil end
    local ok, r = pcall(function() return attach:IsPlayerInVehicle() end)
    if ok and r == true then return attach end
    return nil
end

local function seatsOf(vehicle)
    if not alive(vehicle) then return nil end
    local ok, s = pcall(function() return vehicle:GetVehicleSeatsComponent() end)
    if ok and valid(s) then return s end
    return nil
end

local function seatIsDriver(seat)
    if not valid(seat) then return true end
    -- Campo verificado pelo MafiaCarTheft; IsDriverSeat() é o fallback.
    local ok, b = pcall(function() return seat.bDriverSeat end)
    if ok and type(b) == "boolean" then return b end
    local ok2, r = pcall(function() return seat:IsDriverSeat() end)
    return ok2 and r == true
end

local function seatOccupant(seat)
    if not valid(seat) then return nil end
    local ok, c = pcall(function() return seat.SeatedCharacter end)
    if ok and valid(c) then return c end
    return nil
end

-- GetSeat(i) é 0-indexado e o índice do motorista varia por modelo: nunca assumir o 0.
local function freePassengerSeat(vehicle, taken)
    local seats = seatsOf(vehicle)
    if not seats then return nil end
    local okN, n = pcall(function() return seats:GetSeatsCount() end)
    if not (okN and type(n) == "number") or n < 1 or n > 16 then return nil end
    for i = 0, n - 1 do
        if not (taken and taken[i]) then
            local okS, seat = pcall(function() return seats:GetSeat(i) end)
            if okS and valid(seat) and not seatIsDriver(seat) then
                if not valid(seatOccupant(seat)) then return i, seat end
            end
        end
    end
    return nil
end

-- Revalida a referência guardada do carro por endereço + nome antes de qualquer toque.
local function vehicleByRec(rec)
    local v = rec.vehicle
    if v == nil then return nil end
    local ad = addrOf(v)
    if not ad or ad ~= rec.vehicleAddr then return nil end
    if not alive(v) then return nil end
    if nameOf(v) ~= rec.vehicleName then return nil end
    return v
end

local function inSeat(vehicle, seatIndex, ch)
    if seatIndex == nil then return false end
    local seats = seatsOf(vehicle)
    if not seats then return false end
    local ok, seat = pcall(function() return seats:GetSeat(seatIndex) end)
    if not (ok and valid(seat)) then return false end
    local occ = seatOccupant(seat)
    return occ ~= nil and sameObj(occ, ch)
end

local function clearVehicleRefs(rec)
    rec.vehicle = nil
    rec.vehicleAddr = nil
    rec.vehicleName = nil
    rec.seatIndex = nil
    rec.boardDest = nil
    rec.boardOrderAt = nil
    rec.escort = nil                   -- sem carro = fora da escolta também
    rec.escortDriver = nil
end

local function finishDismount(rec)
    clearVehicleRefs(rec)
    rec.phase = "active"
    rec.seatedAt = nil
    rec.dismountAt = nil
    rec.stopped = false
    rec.lastOrderAt = nil
    rec.stuckAt, rec.stuckDist = nil, nil
end

-- Solta (KeepWorld) um aliado que ficou anexado ao carro sem estar no banco.
local function detachFromVehicle(ch)
    if not alive(ch) then return end
    local par = nil
    pcall(function() par = ch:GetAttachParentActor() end)
    if valid(par) and isVehicle(par) then
        pcall(function() ch:K2_DetachFromActor(1, 1, 1) end)
    end
end

-- Sai à força do banco (fallback e dispensa). Nunca usa a ejeção em massa do componente de bancos.
local function forceOutOfSeat(rec)
    local ch = rec.char
    if not alive(ch) then clearVehicleRefs(rec); return end
    local vehicle = vehicleByRec(rec)
    if vehicle then
        local seats = seatsOf(vehicle)
        -- Só ejeta quem realmente está sentado; em "boarding" basta desanexar.
        if seats and inSeat(vehicle, rec.seatIndex, ch) then
            pcall(function() seats:ExitSeatAndTeleportOut(ch) end)
        end
    end
    local par = nil
    pcall(function() par = ch:GetAttachParentActor() end)
    if valid(par) then pcall(function() ch:K2_DetachFromActor(1, 1, 1) end) end
    clearVehicleRefs(rec)
end

-- Saída animada nativa (UNeroVehicleDismountAsyncAction), padrão do MafiaCarTheft/MafiaPolice.
local function startDismount(rec, t)
    local ch = rec.char
    if not alive(ch) then return false end
    local act = cdo("/Script/Nero.Default__NeroVehicleDismountAsyncAction")
    local ok = false
    if act then
        ok = pcall(function()
            local a = act:DismountCharacterFromVehicle(ch, ch, true, true)
            if valid(a) then a:Activate() end
        end)
    end
    rec.phase = "dismounting"
    rec.dismountAt = t
    rec.stopped = false
    S.stats.dismounts = (S.stats.dismounts or 0) + 1
    if not ok then dbg("desembarque nativo falhou; fallback em 3 s") end
    return ok
end

-- NPC pode continuar preso ao veículo: desanexa (KeepWorld) antes de retomar o follow.
local function updateDismounting(rec, t)
    local ch = rec.char
    if not alive(ch) then return end
    local vehicle = vehicleByRec(rec)
    local stillSeated = vehicle ~= nil and inSeat(vehicle, rec.seatIndex, ch)
    local attached = nil
    pcall(function() attached = ch:GetAttachParentActor() end)

    if not stillSeated and not valid(attached) then
        finishDismount(rec)
        return
    end
    -- Dá ~1 s para a animação nativa soltar; se continuar preso, desanexa (KeepWorld).
    if valid(attached) and t - (rec.dismountAt or t) >= 1.0 then
        pcall(function() ch:K2_DetachFromActor(1, 1, 1) end)
    end
    if t - (rec.dismountAt or t) >= CONFIG.DismountTimeoutSec then
        if vehicle then
            local seats = seatsOf(vehicle)
            if seats then pcall(function() seats:ExitSeatAndTeleportOut(ch) end) end
        end
        pcall(function() ch:K2_DetachFromActor(1, 1, 1) end)
        finishDismount(rec)
    end
end

-- Anda até a lateral do carro e só então senta (EnterSeat é instantâneo).
local function startBoarding(rec, vehicle, seatIdx, ctx, t)
    local ch = rec.char
    if not (alive(ch) and vehicle) then return false end
    rec.phase = "boarding"
    rec.vehicle = vehicle
    rec.vehicleAddr = addrOf(vehicle)
    rec.vehicleName = nameOf(vehicle)
    rec.seatIndex = seatIdx
    rec.boardingSince = t
    rec.boardOrderAt = 0
    rec.stopped = false
    rec.boardDest = nil

    local cl = locOf(vehicle)
    local right = nil
    pcall(function() right = vehicle:GetActorRightVector() end)
    local l = locOf(ch)
    local side = 1
    if l and cl and right then
        local dot = (l.X - cl.X) * (right.X or 0) + (l.Y - cl.Y) * (right.Y or 0)
        if dot < 0 then side = -1 end
    end
    if cl and right and type(right.X) == "number" then
        local raw = vec(cl.X + right.X * side * CONFIG.BoardWalkOffset,
                        cl.Y + right.Y * side * CONFIG.BoardWalkOffset,
                        cl.Z)
        local snapped = projectToNav(navigation(), ctx.world, raw)
        rec.boardDest = snapped and vec(snapped.X, snapped.Y, snapped.Z) or raw
    end
    S.stats.boardOrders = (S.stats.boardOrders or 0) + 1
    dbg("embarque: indo para a lateral do carro (banco " .. tostring(seatIdx) .. ")")
    return true
end

local function enterSeatNow(rec, t)
    local ch = rec.char
    local vehicle = vehicleByRec(rec)
    if not (alive(ch) and vehicle) then
        rec.phase = "active"
        clearVehicleRefs(rec)
        return false
    end
    local seats = seatsOf(vehicle)
    if not seats then
        rec.phase = "active"
        clearVehicleRefs(rec)
        return false
    end
    if rec.seatIndex == nil then
        rec.phase = "active"
        clearVehicleRefs(rec)
        return false
    end
    local seat = nil
    local okS, s = pcall(function() return seats:GetSeat(rec.seatIndex) end)
    if okS and valid(s) and not seatIsDriver(s) then
        local occ = seatOccupant(s)
        if not valid(occ) or sameObj(occ, ch) then seat = s end
    end
    if not seat then
        -- Não roubar o banco já reservado por outro aliado que está embarcando.
        local taken = {}
        for _, r in ipairs(S.gang) do
            if r ~= rec and (r.phase == "boarding" or r.phase == "seated")
                and r.vehicleAddr == rec.vehicleAddr and r.seatIndex ~= nil then
                taken[r.seatIndex] = true
            end
        end
        local idx, s2 = freePassengerSeat(vehicle, taken)
        if s2 then rec.seatIndex = idx; seat = s2 end
    end
    if not seat then
        rec.phase = "active"
        clearVehicleRefs(rec)
        dbg("embarque: sem banco livre")
        return false
    end
    local ok = pcall(function() seat:EnterSeat(ch) end)
    if ok then
        rec.phase = "seated"
        rec.seatedAt = t
        rec.boardDest = nil
        rec.stopped = false
        S.stats.seated = (S.stats.seated or 0) + 1
        dbg("embarcou: " .. tostring(rec.displayName) .. " banco " .. tostring(rec.seatIndex))
        return true
    end
    rec.phase = "active"
    rec.nextBoardAt = t + CONFIG.BoardRetrySec
    clearVehicleRefs(rec)
    return false
end

local function updateBoarding(rec, ctx, t)
    local ch = rec.char
    local vehicle = vehicleByRec(rec)
    if not (alive(ch) and vehicle) then
        rec.phase = "active"
        clearVehicleRefs(rec)
        return
    end
    local l = locOf(ch)
    local cl = locOf(vehicle)
    if l and cl and dist(l, cl) <= CONFIG.BoardEnterRadius then
        enterSeatNow(rec, t)
        return
    end
    if t - (rec.boardingSince or t) >= CONFIG.BoardTimeoutSec then
        -- Não perde a carona: senta de onde estiver.
        dbg("embarque: tempo esgotado, senta de onde está")
        enterSeatNow(rec, t)
        return
    end
    if rec.boardDest and t - (rec.boardOrderAt or 0) >= 1 then
        local ctrl = controllerOf(ch)
        if ctrl then
            pcall(function()
                ctrl:MoveToLocation(rec.boardDest, CONFIG.BoardWalkAcceptRadius,
                    false, true, true, false, nil, false)
            end)
        end
        rec.boardOrderAt = t
    end
end

---------------------------------------------------------------------------
-- Remoção de membros (dispensa, morte, desligamento)
---------------------------------------------------------------------------
local function announceDismiss(rec, kind)
    local nm = rec.displayName or rec.charName or "Aliado"
    toast(string.format(T("%s saiu da gangue", "%s left the gang"), memberLabel(rec)), "info")
    emit("ally_dismissed", { name = nm })
    S.stats.dismissed = (S.stats.dismissed or 0) + 1
    log("aliado dispensado: " .. tostring(nm))
end

-- Caminhada curta antes de sumir (membro criado pelo módulo).
local function startLeaving(rec, ctx, t)
    local ch = rec.char
    rec.phase = "leaving"
    rec.leaveAt = t + CONFIG.LeaveDelaySec
    if not alive(ch) then return end
    local l = locOf(ch)
    if not l then return end
    local dx, dy = l.X - ctx.playerLoc.X, l.Y - ctx.playerLoc.Y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1 then dx, dy, len = 1, 0, 1 end
    local raw = vec(l.X + dx / len * 800, l.Y + dy / len * 800, l.Z)
    local dest = projectToNav(navigation(), ctx.world, raw) or raw
    local ctrl = controllerOf(ch)
    if ctrl then
        pcall(function()
            ctrl:MoveToLocation(dest, CONFIG.FollowAcceptRadius, false, true, true, false, nil, false)
        end)
    end
end

-- Limpeza pura (sem toast/evento). Só toca UObject que está no conjunto vivo (endereço +
-- nome); fora dele a referência pode ser memória liberada — descarta sem tocar.
local function dismissRecord(rec, reason)
    local wasInCar = rec.phase == "seated" or rec.phase == "boarding" or rec.phase == "dismounting"
    rec.phase = "done"
    local spLive = S.liveOk == true and rec.spawner ~= nil and isLive(rec.spawner, rec.spawnerName)
    local chLive = S.liveOk == true and rec.char ~= nil and isLive(rec.char, rec.charName)
    if spLive then
        pcall(detachAndDestroySpawner, rec.spawner, chLive and rec.char or nil)
    end
    if chLive then
        if wasInCar then pcall(forceOutOfSeat, rec) end
        if rec.world then
            -- Antes de devolver o NPC ao mundo: parar e limpar o alvo (caminho do clearAll).
            local ctrl = controllerOf(rec.char)
            if ctrl then
                pcall(function() ctrl:StopMovement() end)
                local tc = targetingComponent(ctrl)
                if tc then
                    local okClear = pcall(function() tc:ClearTargetActor() end)
                    if not okClear then pcall(function() tc:SetTargetActor(nil) end) end
                end
            end
            pcall(restoreWorldMember, rec)
            pcall(removeTag, rec.char, CONFIG.MemberTag)
        elseif alive(rec.char) then
            pcall(function() rec.char:K2_DestroyActor() end)
        end
    end
    rec.spawner, rec.spawnerName = nil, nil
    rec.char, rec.charName = nil, nil
    dbg("aliado removido (" .. tostring(reason or "?") .. ")")
end

local function findRecIndex(rec)
    for i, r in ipairs(S.gang) do
        if r == rec then return i end
    end
    return nil
end

-- Dispensa pela tecla X: NPC do mundo é liberado (facção/velocidade restauradas); membro do
-- módulo caminha um pouco e some. Sentado sai do banco na hora.
local function dismissMember(rec, ctx, t)
    local i = findRecIndex(rec)
    if not i then return false end
    if rec.char ~= nil and S.liveOk ~= true then
        return false                       -- conjunto vivo não confiável: tenta de novo no tick
    end
    local chLive = rec.char ~= nil and isLive(rec.char, rec.charName)
    announceDismiss(rec)
    local phase = rec.phase
    if phase == "seated" or phase == "boarding" or phase == "dismounting" then
        if chLive then
            pcall(forceOutOfSeat, rec)
            if rec.world then
                pcall(restoreWorldMember, rec)
                pcall(removeTag, rec.char, CONFIG.MemberTag)
            elseif alive(rec.char) then
                pcall(function() rec.char:K2_DestroyActor() end)
            end
        end
        rec.char, rec.charName = nil, nil
        table.remove(S.gang, i)
    elseif rec.world then
        if chLive then
            pcall(restoreWorldMember, rec)
            pcall(removeTag, rec.char, CONFIG.MemberTag)
            local ctrl = controllerOf(rec.char)
            if ctrl then pcall(function() ctrl:StopMovement() end) end
        end
        rec.char, rec.charName = nil, nil
        table.remove(S.gang, i)
    else
        startLeaving(rec, ctx, t)   -- removido quando o tempo da caminhada acaba
    end
    return true
end

-- Morte: slot liberado, sem tocar no cadáver nem no carro (o nativo cuida).
local function handleDeath(rec)
    local nm = rec.displayName or rec.charName or "Aliado"
    S.stats.died = (S.stats.died or 0) + 1
    toast(T("Seu homem caiu", "Your man is down"), "warn")
    emit("ally_died", { name = nm })
    log("aliado morreu: " .. tostring(nm))
end

---------------------------------------------------------------------------
-- HUD: "ALIADO n" acima da cabeça (screen space) + linha fixa "GANGUE n/3"
-- Widgets UMG construídos em código (UserWidget/WidgetTree/CanvasPanel/TextBlock), no padrão
-- do HUD do MafiaPolice/Scripts/main.lua:2243-2325. Fonte/cor pelo MafiaUI; nada de Noesis.
-- O widget raiz fica HitTestInvisible enquanto visível: nunca captura input.
---------------------------------------------------------------------------
local function mafiaUI()
    local ui = rawget(_G, "MafiaUI")
    if type(ui) == "table" then return ui end
    return nil
end

local function hudMakeText(tree, colorKey)
    local tbCls = cdo("/Script/UMG.TextBlock")
    if not tbCls then error("TextBlock ausente") end
    local tb = StaticConstructObject(tbCls, tree, 0)
    if not valid(tb) then error("TextBlock não construído") end
    local ui = mafiaUI()
    if ui and type(ui.StyleText) == "function" then
        local ok, _, color = pcall(ui.StyleText, tb, "hint", true)
        if ok then
            local c = color
            if colorKey and type(ui.Color) == "function" then
                local okC, c2 = pcall(ui.Color, colorKey)
                if okC and c2 then c = c2 end
            end
            if c then pcall(function() tb:SetColorAndOpacity(c) end) end
        end
    end
    return tb
end

local function hudDestroy()
    local h = S.hud
    if type(h) == "table" and valid(h.widget) then
        pcall(function() h.widget:RemoveFromParent() end)
    end
    S.hud = {}
end

local function hudEnsure()
    if type(S.hud) ~= "table" then S.hud = {} end
    local h = S.hud
    if valid(h.widget) and valid(h.canvas) then return true end
    if h.failedAt and now() - h.failedAt < 30 then return false end
    local ok, err = pcall(function()
        local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
        if not (valid(gs) and valid(world)) then error("sem world") end
        local gi = gs:GetGameInstance(world)
        if not valid(gi) then error("sem GameInstance") end
        local uw = cdo("/Script/UMG.UserWidget")
        local wt = cdo("/Script/UMG.WidgetTree")
        local cp = cdo("/Script/UMG.CanvasPanel")
        if not (uw and wt and cp) then error("classes UMG ausentes") end
        local w = StaticConstructObject(uw, gi, 0)
        if not valid(w) then error("UserWidget não construído") end
        local tree = StaticConstructObject(wt, w, 0)
        if not valid(tree) then error("WidgetTree não construída") end
        w.WidgetTree = tree
        local canvas = StaticConstructObject(cp, tree, 0)
        tree.RootWidget = canvas
        if not valid(canvas) then error("CanvasPanel não construído") end
        local nw = { widget = w, canvas = canvas, markers = {} }

        local title = hudMakeText(tree, "yellow")
        local ts = canvas:AddChildToCanvas(title)
        if valid(ts) then
            ts:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 0, Y = 0 } })
            ts:SetAlignment({ X = 0, Y = 0 })
            ts:SetAutoSize(true)
            ts:SetPosition(CONFIG.HudTitlePos)
        end
        pcall(function() title:SetText(FText(string.format(T("GANGUE 0/%d", "GANG 0/%d"), CONFIG.MaxGang))) end)
        nw.title = title

        for i = 1, CONFIG.MaxGang do
            local tb = hudMakeText(tree, "yellow")
            local slot = canvas:AddChildToCanvas(tb)
            if valid(slot) then
                slot:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 0, Y = 0 } })
                slot:SetAlignment({ X = 0.5, Y = 0.5 })   -- centro do texto no ponto projetado
                slot:SetAutoSize(true)
                slot:SetPosition({ X = -2000, Y = -2000 })
            end
            pcall(function() tb:SetText(FText(T("ALIADO ", "ALLY ") .. i)) end)
            pcall(function() tb:SetVisibility(CONFIG.HudMarkerHidden) end)
            nw.markers[i] = { text = tb, slot = slot }
        end

        w:AddToViewport(CONFIG.HudZ)
        w:SetVisibility(CONFIG.HudMarkerHidden)
        S.hud = nw
    end)
    if not ok then
        log("HUD indisponível: " .. tostring(err))
        S.hud = { failedAt = now() }
        return false
    end
    return true
end

local function hudHide()
    local h = S.hud
    if type(h) ~= "table" then return end
    if valid(h.widget) then
        pcall(function() h.widget:SetVisibility(CONFIG.HudMarkerHidden) end)
    end
end

local function shortName(s)
    if type(s) ~= "string" or s == "" then return "?" end
    return s:match("^%S+") or s
end

local function hudUpdate(ctx)
    if not CONFIG.Hud then hudHide(); return end
    if not S.active or not S.enabled then hudHide(); return end
    if #S.gang == 0 then
        if type(S.hud) == "table" and valid(S.hud.widget) then
            pcall(function() S.hud.widget:SetVisibility(CONFIG.HudMarkerHidden) end)
        end
        return
    end
    if not hudEnsure() then return end
    local h = S.hud
    if not (type(h) == "table" and valid(h.widget)) then return end
    pcall(function() h.widget:SetVisibility(CONFIG.HudHitTestInvisible) end)
    -- O MissionHUD nativo mostra a linha GANGUE; esconde so a linha antiga e mantem
    -- os rotulos "ALIADO n" acima da cabeca.
    local mhShows = rawget(_G, "MAFIAUI_MH_SHOWS")
    local nativeGang = type(mhShows) == "table" and mhShows.gang == true

    local pc = ctx.pc
    local viewW, viewH = nil, nil
    if valid(pc) then
        local size = {}
        pcall(function() pc:GetViewportSize(size) end)
        if type(size.X) == "number" and type(size.Y) == "number" then
            viewW, viewH = size.X, size.Y
        end
    end

    local names = {}
    for i = 1, CONFIG.MaxGang do
        local mk = h.markers and h.markers[i]
        local rec = S.gang[i]
        local shown = false
        local sx, sy
        if rec and rec.phase ~= "leaving" then
            local ch = rec.char
            if ch and isLive(ch, rec.charName) and charAlive(ch) then
                names[#names + 1] = shortName(rec.displayName)
                local l = locOf(ch)
                if l and valid(pc) and ctx.camLoc and ctx.camFwd then
                    local target = vec(l.X, l.Y, l.Z + CONFIG.HudMarkerHeight)
                    local dx = target.X - ctx.camLoc.X
                    local dy = target.Y - ctx.camLoc.Y
                    local dz = target.Z - ctx.camLoc.Z
                    local fdot = dx * ctx.camFwd.X + dy * ctx.camFwd.Y + dz * ctx.camFwd.Z
                    if fdot > 0 then     -- atrás da câmera: sem marcador
                        local out = {}
                        local okP, res, out2 = pcall(function()
                            return pc:ProjectWorldLocationToScreen(target, out, false)
                        end)
                        -- O UE4SS pode devolver o out como 1º retorno, 2º retorno ou preencher a
                        -- tabela passada. Aceita as três convenções; só exige sucesso do pcall.
                        local screen = nil
                        if type(res) == "table" and type(res.X) == "number" then
                            screen = res
                        elseif type(out2) == "table" and type(out2.X) == "number" then
                            screen = out2
                        elseif type(out) == "table" and type(out.X) == "number" then
                            screen = out
                        end
                        if okP and res ~= false and screen then
                            sx, sy = screen.X, screen.Y
                            if not (viewW and viewH)
                                or (sx >= 0 and sy >= 0 and sx <= viewW and sy <= viewH) then
                                shown = true
                            end
                        end
                    end
                end
            end
        end
        if mk then
            if shown then
                if valid(mk.slot) then
                    pcall(function() mk.slot:SetPosition({ X = sx, Y = sy }) end)
                end
                if valid(mk.text) then
                    pcall(function() mk.text:SetText(FText(T("ALIADO ", "ALLY ") .. i)) end)
                    pcall(function() mk.text:SetVisibility(CONFIG.HudMarkerVisible) end)
                end
            elseif valid(mk.text) then
                pcall(function() mk.text:SetVisibility(CONFIG.HudMarkerHidden) end)
            end
        end
    end

    if valid(h.title) then
        if nativeGang then
            pcall(function() h.title:SetVisibility(CONFIG.HudMarkerHidden) end)
        else
            local text = string.format(T("GANGUE %d/%d", "GANG %d/%d"), gangSize(), CONFIG.MaxGang)
            if #names > 0 then text = text .. " · " .. table.concat(names, ", ") end
            pcall(function() h.title:SetText(FText(text)) end)
            pcall(function() h.title:SetVisibility(CONFIG.HudMarkerVisible) end)
        end
    end
end

-- Recarga: o widget do estado anterior pode continuar no viewport; solta antes de recriar.
if prevState ~= nil then pcall(hudDestroy) end

---------------------------------------------------------------------------
-- Criação e adoção de membros do módulo
---------------------------------------------------------------------------
local function spawnOne(ctx, t)
    ctx = ctx or playerContext()
    if not ctx then S.lastSpawnReason = "sem ctx"; return false end
    if gangSize() >= CONFIG.MaxGang then S.lastSpawnReason = "gangue cheia"; return false end
    local entry = pickWeighted(CONFIG.Spawners)
    if entry and not getClass(entry.path) then
        local fb = pickWeighted(CONFIG.FallbackSpawners)
        if fb and getClass(fb.path) then
            entry = fb
            S.lastSpawnerSource = "fallback"
        else
            S.lastSpawnerSource = nil
        end
    elseif entry then
        S.lastSpawnerSource = "principal"
    end
    if not entry or not getClass(entry.path) then
        S.lastSpawnReason = "sem classe de spawner"
        return false
    end
    local loc = spawnPointNear(ctx)
    if not loc then return false end
    local yaw = math.random() * 360
    local spawner = spawnSpawner(entry.path, loc, { Pitch = 0, Yaw = yaw, Roll = 0 })
    if not spawner then
        S.lastSpawnReason = string.format("spawner nil em %.0f,%.0f,%.0f", loc.X, loc.Y, loc.Z)
        return false
    end
    local rec = {
        module = true, world = false,
        spawner = spawner, spawnerName = nameOf(spawner),
        phase = "spawning", t0 = t or now(),
        displayName = pickGangName(),          -- sorteado já no pedido; adopt não sobrescreve
        role = entry.role or "Mafioso",
    }
    S.gang[#S.gang + 1] = rec
    liveAdd(spawner)
    S.lastSpawnReason = "ok"
    dbg("spawn pedido: " .. tostring(entry.path))
    return true
end

local function adopt(rec, t)
    local inst = spawnedInstance(rec.spawner)
    if not inst then
        if t - (rec.t0 or t) > CONFIG.SpawnTimeoutSec then
            pcall(detachAndDestroySpawner, rec.spawner, nil)
            rec.spawner, rec.spawnerName = nil, nil
            rec.dead = true
            S.stats.failed = (S.stats.failed or 0) + 1
            S.lastSpawnReason = "timeout de spawn"
            dbg("timeout de spawn do aliado")
        end
        return false
    end
    addTag(inst, CONFIG.ActorTag)
    addTag(inst, CONFIG.MemberTag)
    rec.char = inst
    rec.charName = nameOf(inst)
    if rec.displayName == nil then rec.displayName = displayNameOf(inst) end
    if rec.role == nil then rec.role = "Mafioso" end
    liveAdd(inst)
    -- Solta a instância antes de destruir o spawner (senão bAutoDestroy a leva junto).
    pcall(detachAndDestroySpawner, rec.spawner, inst)
    rec.spawner, rec.spawnerName = nil, nil
    rec.phase = "joining"
    rec.adoptedAt = t
    setupMember(rec)
    S.stats.spawned = (S.stats.spawned or 0) + 1
    dbg("aliado adotado: " .. tostring(rec.displayName))
    return true
end

-- Um membro por chamada e um cooldown de 2 s entre eles (chamada da gangue pela tecla R/API).
local function spawnPending(ctx, t)
    if (S.callPending or 0) <= 0 then return end
    if gangSize() >= CONFIG.MaxGang then S.callPending = 0; return end
    if t < (S.nextCallAt or 0) then return end
    S.nextCallAt = t + CONFIG.CallCooldownSec
    if spawnOne(ctx, t) then
        S.callPending = math.max(0, (S.callPending or 0) - 1)
        S.callFail = 0
    else
        S.callFail = (S.callFail or 0) + 1
        if S.callFail >= 3 then
            S.callPending = 0
            S.callFail = 0
            log("chamada da gangue desistiu: " .. tostring(S.lastSpawnReason))
        end
    end
end

---------------------------------------------------------------------------
-- Carro: passageiro, embarque andando até a porta e desembarque
---------------------------------------------------------------------------
local function updateVehicle(ctx, t)
    if S.liveOk == false then return end   -- sem conjunto vivo confiável: não toca em refs
    local pv = S.playerVehicle
    local pvAddr = addrOf(pv)
    local pvLoc = pv and locOf(pv) or nil
    local speed = pv and vehicleSpeed(pv) or nil
    local low = speed ~= nil and speed < CONFIG.VehicleMaxSpeed

    -- Bancos já reservados na vaga do jogador (nunca dois no mesmo banco).
    local taken = {}
    for _, rec in ipairs(S.gang) do
        if (rec.phase == "boarding" or rec.phase == "seated")
            and rec.vehicleAddr == pvAddr and rec.seatIndex ~= nil then
            taken[rec.seatIndex] = true
        end
    end

    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        if rec.escort and ph ~= "dismounting" then
            -- Carro de escolta: embarque e banco são tratados por updateEscort (o desembarque
            -- nativo, abaixo, é o mesmo para os dois carros).
        elseif ph == "seated" then
            if not (CONFIG.Vehicle and pv and rec.vehicleAddr == pvAddr) then
                if rec.char ~= nil and isLive(rec.char, rec.charName) then
                    pcall(startDismount, rec, t)
                end
            else
                -- Revalida a ocupação do banco; se o jogo soltou o aliado, tenta sentar de novo
                -- UMA vez e só com o carro parado. Antes o EnterSeat era repetido a cada 1 s
                -- para sempre (o pcall "dava certo" mesmo sem o banco pegar), inclusive com o
                -- carro andando: o aliado ficava anexado ao carro em pé, fora do banco.
                if rec.char ~= nil and isLive(rec.char, rec.charName) then
                    local v = vehicleByRec(rec)
                    if v and not inSeat(v, rec.seatIndex, rec.char) then
                        rec.seatCheckAt = rec.seatCheckAt or t
                        if t - rec.seatCheckAt >= 1 then
                            rec.seatCheckAt = nil
                            rec.seatFails = (rec.seatFails or 0) + 1
                            local reseated = low and rec.seatFails < 2 and enterSeatNow(rec, t)
                            if not reseated then
                                dbg("banco não pegou: " .. tostring(rec.displayName) .. " fica a pé")
                                detachFromVehicle(rec.char)
                                finishDismount(rec)
                                rec.seatFails = nil
                                rec.nextBoardAt = t + CONFIG.SeatFailBackoffSec
                            end
                        end
                    else
                        rec.seatCheckAt = nil
                        rec.seatFails = nil
                    end
                end
            end
        elseif ph == "dismounting" then
            if rec.char ~= nil and isLive(rec.char, rec.charName) then
                updateDismounting(rec, t)
            end
        elseif ph == "boarding" then
            if not (CONFIG.Vehicle and pv and rec.vehicleAddr == pvAddr and low) then
                rec.phase = "active"
                clearVehicleRefs(rec)
            elseif rec.char ~= nil and isLive(rec.char, rec.charName) then
                updateBoarding(rec, ctx, t)
            end
        end
    end

    -- Só embarca com o jogador sentado e o carro parado (velocidade baixa).
    if not (CONFIG.Vehicle and pv and low) then return end

    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        if (ph == "active" or ph == "joining") and t >= (rec.nextBoardAt or 0) then
            local ch = rec.char
            if ch and isLive(ch, rec.charName) and charAlive(ch) then
                local l = locOf(ch)
                if l and pvLoc and dist(l, pvLoc) <= CONFIG.VehicleBoardRadius then
                    local idx = freePassengerSeat(pv, taken)
                    if idx then
                        taken[idx] = true
                        startBoarding(rec, pv, idx, ctx, t)
                    end
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Carro de escolta (F12 "escort_car")
-- Aliados que não cabem no carro do jogador vão num segundo carro dirigido por um deles, que
-- segue o carro do jogador por um spline dinâmico (técnica da viatura do MafiaPolice,
-- notes/police.md "Perseguição de carro: fallback com spline dinâmico"), SEMPRE atrás: nasce
-- atrás, o caminho termina EscortGap atrás do jogador e ele freia se ficar perto ou ao lado.
-- Fases do carro (S.escort.phase):
--   spawning -> ready (aliados embarcam) -> following <-> stopping (jogador saiu) -> unloading
--   -> parked (reusado se o jogador pegar outro carro a <= 60 m; some vazio, fora da vista, >80 m)
--   qualquer fase com motorista perdido ou carro destruído -> abandoning -> aposentado
-- Carro aposentado (S.escortRetired) só é destruído vazio, fora da vista e longe.
---------------------------------------------------------------------------
-- Fora da vista: fora do cone da câmera e não renderizado há EscortRenderedTolerance. Sem
-- câmera conhecida, conta como NA vista (nada de teleporte/sumiço às cegas).
-- Funções do carro de escolta numa tabela: o chunk principal passou do limite de 200
-- locais do Lua 5.4 (allies.lua não carregava, 2026-11-28).
local Escort = {}

function Escort.unseen(ctx, actor, loc)
    if not (ctx and ctx.camLoc and ctx.camFwd and loc) then return false end
    if inView(ctx.camLoc, ctx.camFwd, loc) then return false end
    if actor ~= nil then
        local ok, r = pcall(function() return actor:WasRecentlyRendered(CONFIG.EscortRenderedTolerance) end)
        if ok and r == true then return false end
    end
    return true
end

-- Frente horizontal normalizada do ator (nil com o carro de pé/capotado).
function Escort.flatForward(actor)
    local fwd = nil
    pcall(function() fwd = actor:GetActorForwardVector() end)
    if not (fwd and type(fwd.X) == "number" and type(fwd.Y) == "number") then return nil end
    local fl = math.sqrt(fwd.X * fwd.X + fwd.Y * fwd.Y)
    if fl < 0.1 then return nil end
    return { X = fwd.X / fl, Y = fwd.Y / fl }
end

function Escort.seatCountOf(vehicle)
    local seats = seatsOf(vehicle)
    if not seats then return 0, nil end
    local ok, n = pcall(function() return seats:GetSeatsCount() end)
    if not (ok and type(n) == "number") or n < 1 or n > 16 then return 0, seats end
    return n, seats
end

function Escort.freePassengerCount(vehicle, taken)
    local n, seats = Escort.seatCountOf(vehicle)
    local c = 0
    for i = 0, n - 1 do
        if not (taken and taken[i]) then
            local ok, seat = pcall(function() return seats:GetSeat(i) end)
            if ok and valid(seat) and not seatIsDriver(seat) and not valid(seatOccupant(seat)) then
                c = c + 1
            end
        end
    end
    return c
end

-- Jogador ou qualquer personagem (vivo ou não) num banco: carro ocupado nunca é destruído.
function Escort.vehicleOccupied(vehicle)
    local inV = false
    pcall(function() inV = vehicle:IsPlayerInVehicle() == true end)
    if inV then return true end
    local n, seats = Escort.seatCountOf(vehicle)
    for i = 0, n - 1 do
        local ok, seat = pcall(function() return seats:GetSeat(i) end)
        if ok and valid(seat) and valid(seatOccupant(seat)) then return true end
    end
    return false
end

-- Carro da escolta revalidado: endereço guardado + conjunto vivo (tag EscortTag) + nome.
function Escort.escortVehicle(e)
    if not (e and e.vehicle ~= nil) or S.liveOk ~= true then return nil end
    if addrOf(e.vehicle) ~= e.vehicleAddr then return nil end
    if not isLive(e.vehicle, e.vehicleName) then return nil end
    if not alive(e.vehicle) then return nil end
    return e.vehicle
end

function Escort.escortSpline(e)
    if not (e and e.holder ~= nil and e.spline ~= nil) then return nil end
    if not isLive(e.holder, e.holderName) then return nil end
    if not valid(e.spline) then return nil end
    return e.spline
end

-- Ator vazio na origem com um USplineComponent como raiz (MafiaPolice makePathHolder).
function Escort.makeEscortHolder()
    local world = GS.GetWorld()
    local actorCls, splineCls = cdo("/Script/Engine.Actor"), cdo("/Script/Engine.SplineComponent")
    local kml = cdo("/Script/Engine.Default__KismetMathLibrary")
    if not (valid(world) and actorCls and splineCls and kml) then return nil end
    local holder = nil
    pcall(function() holder = world:SpawnActor(actorCls, vec(0, 0, 0), { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not alive(holder) then return nil end
    addTag(holder, CONFIG.ActorTag)
    addTag(holder, CONFIG.EscortTag)
    local comp = nil
    pcall(function()
        local xf = kml:MakeTransform(vec(0, 0, 0), { Pitch = 0, Yaw = 0, Roll = 0 }, vec(1, 1, 1))
        comp = holder:AddComponentByClass(splineCls, false, xf, false)
    end)
    if not valid(comp) then destroyActor(holder); return nil end
    return holder, comp
end

function Escort.stopEscortCar(v, hand)
    if not alive(v) then return end
    pcall(function() if v:IsFollowingSpline() then v:StopFollowingSplinePath() end end)
    pcall(function() v:SetBrake(1) end)
    pcall(function() v:SetHandbrake(hand and 1 or 0) end)
end

-- SetSplinePoints(World) + FollowSplinePath(Stop), como driveCar do MafiaPolice.
function Escort.escortDrive(e, v, pts, limit, reverse)
    local sp = Escort.escortSpline(e)
    if not (sp and v and pts and #pts >= 2) then return false end
    local ok, err = pcall(function()
        sp:SetSplinePoints(pts, 1, true) -- ESplineCoordinateSpace::World
        v:StartEngine(true)
        v:SetAIStyle(CONFIG.EscortAIStyle)
        v:SetAISpeedLimit(limit)
        v:SetBrake(0); v:SetHandbrake(0)
        v:FollowSplinePath(sp, 1, CONFIG.EscortAvoidObstacles, CONFIG.EscortCanHitObstacles,
            reverse == true, false)
    end)
    if not ok then dbg("escolta: FollowSplinePath falhou: " .. tostring(err)); return false end
    e.limit = limit
    return true
end

-- Rastro do carro do jogador (só tabelas Lua): é a rua por onde a escolta vai e de onde ela nasce.
function Escort.recordEscortTrail(pv)
    local l = locOf(pv)
    if not l then return end
    local trail = S.escortTrail
    local last = trail[#trail]
    if last and dist(last, l) > CONFIG.EscortTrailResetDistance then
        trail = {}
        S.escortTrail = trail
        last = nil
    end
    if not last or dist(last, l) >= CONFIG.EscortTrailStep then
        trail[#trail + 1] = vec(l.X, l.Y, l.Z)
        while #trail > CONFIG.EscortTrailMax do table.remove(trail, 1) end
    end
    S.lastPvLoc = vec(l.X, l.Y, l.Z)
    local f = Escort.flatForward(pv)
    if f then S.lastPvFwd = f end
end

-- Caminho: escolta -> rastro do jogador a partir do ponto logo depois do mais perto da escolta,
-- cortado a endGap do alvo -> ponto endGap atrás do alvo no eixo dele. Nunca passa do alvo.
function Escort.escortPathPoints(eLoc, target, fwd, endGap)
    local pts = { vec(eLoc.X, eLoc.Y, eLoc.Z) }
    local trail = S.escortTrail or {}
    local i0, best = nil, math.huge
    for i = 1, #trail do
        local dd = dist(trail[i], eLoc)
        if dd < best then i0, best = i, dd end
    end
    if i0 then
        local first, last = i0 + 1, #trail
        while last >= first and dist(trail[last], target) < endGap do last = last - 1 end
        if last - first + 1 > CONFIG.EscortPathMaxPoints then first = last - CONFIG.EscortPathMaxPoints + 1 end
        for i = first, last do
            local c = trail[i]
            if dist(c, pts[#pts]) > 300 then pts[#pts + 1] = vec(c.X, c.Y, c.Z) end
        end
    end
    local tail = target
    if fwd then tail = vec(target.X - fwd.X * endGap, target.Y - fwd.Y * endGap, target.Z) end
    if dist(tail, pts[#pts]) > 300 then pts[#pts + 1] = tail end
    if #pts < 2 then return nil end
    return pts
end

-- Ponto ATRÁS de ref (eixo fwd): rastro do jogador, depois ruas do MafiaTraffic (leitura), depois
-- reta atrás no navmesh. Sem outro carro a EscortClearRadius. Fora da vista primeiro; na vista só
-- longe (e nunca com requireOut). Uma varredura de veículos por tentativa (nunca por tick).
function Escort.escortSpawnPoint(ctx, ref, fwd, requireOut, exclude)
    if not (ctx and ref and fwd) then return nil end
    local cars = {}
    local exAddr = addrOf(exclude)
    for _, a in ipairs(actorsOfClass(CONFIG.VehicleClass)) do
        if addrOf(a) ~= exAddr then
            local l = locOf(a)
            if l and dist(l, ref) <= CONFIG.EscortSpawnMax + CONFIG.EscortClearRadius then cars[#cars + 1] = l end
        end
    end
    local cands = {}
    local function add(p, yaw)
        if type(p) ~= "table" or type(p.X) ~= "number" or type(p.Y) ~= "number" or type(p.Z) ~= "number" then return end
        local d = dist(p, ref)
        if d < CONFIG.EscortSpawnMinBehind or d > CONFIG.EscortSpawnMax then return end
        local along = (p.X - ref.X) * fwd.X + (p.Y - ref.Y) * fwd.Y
        if along > -CONFIG.EscortSpawnMinBehind then return end          -- só atrás, nunca na frente
        if dist(p, ctx.playerLoc) < CONFIG.EscortSpawnMinBehind then return end
        for _, c in ipairs(cars) do
            if dist(c, p) < CONFIG.EscortClearRadius then return end
        end
        local out = ctx.camLoc ~= nil and ctx.camFwd ~= nil and not inView(ctx.camLoc, ctx.camFwd, p)
        if requireOut and not out then return end
        if not out and d < CONFIG.EscortInViewMinDistance then return end
        cands[#cands + 1] = { p = p, yaw = yaw, out = out, score = math.abs(d - CONFIG.EscortSpawnPreferred) }
    end
    local defaultYaw = math.deg(math.atan(fwd.Y, fwd.X))
    local trail = S.escortTrail or {}
    for i = #trail, 1, -1 do
        local c, nx = trail[i], trail[i + 1]
        local yaw = defaultYaw
        if nx and dist(nx, c) > 1 then yaw = math.deg(math.atan(nx.Y - c.Y, nx.X - c.X)) end
        add(vec(c.X, c.Y, c.Z), yaw)
    end
    if #cands < 6 then
        local samples = trafficSamples()
        if samples then
            local n = 0
            for _, pts in pairs(samples) do
                if type(pts) == "table" then
                    for i = 1, #pts do
                        local p = pts[i]
                        if type(p) == "table" and type(p.X) == "number" and type(p.Y) == "number" then
                            add(vec(p.X, p.Y, type(p.Z) == "number" and p.Z or ref.Z), defaultYaw)
                        end
                        n = n + 1
                        if n >= 3000 then break end
                    end
                end
                if n >= 3000 then break end
            end
        end
    end
    if #cands == 0 then
        local nav = navigation()
        for _, back in ipairs(CONFIG.EscortSpawnBehindDistances) do
            local raw = vec(ref.X - fwd.X * back, ref.Y - fwd.Y * back, ref.Z)
            local snapped = projectToNav(nav, ctx.world, raw)
            if snapped and dist(snapped, raw) <= CONFIG.NavSnapMax then
                add(vec(snapped.X, snapped.Y, snapped.Z), defaultYaw)
            end
        end
    end
    if #cands == 0 then return nil end
    local best = nil
    for _, c in ipairs(cands) do
        if not best or (c.out and not best.out) or (c.out == best.out and c.score < best.score) then best = c end
    end
    return vec(best.p.X, best.p.Y, best.p.Z + CONFIG.EscortSpawnZOffset), best.yaw
end

function Escort.spawnEscort(ctx, t, pv)
    local path = nil
    for _, entry in ipairs(CONFIG.EscortSpawners) do
        if getClass(entry.path) then path = entry.path; break end
    end
    if not path then S.escortReason = "classe do carro não carregada"; return false end
    local ref, fwd = locOf(pv), Escort.flatForward(pv)
    if not (ref and fwd) then S.escortReason = "sem direção do carro do jogador"; return false end
    local p, yaw = Escort.escortSpawnPoint(ctx, ref, fwd, false, nil)
    if not p then S.escortReason = "sem ponto atrás do carro"; dbg("escolta: sem ponto atrás do carro"); return false end
    local sp = spawnSpawner(path, p, { Pitch = 0, Yaw = yaw, Roll = 0 })
    if not sp then S.escortReason = "spawner: " .. tostring(S.lastSpawnReason); return false end
    S.escort = { phase = "spawning", spawner = sp, spawnerName = nameOf(sp), t0 = t, phaseAt = t }
    liveAdd(sp)
    S.escortReason = "ok"
    S.stats.escorts = (S.stats.escorts or 0) + 1
    log(string.format("escolta: carro pedido %.0f m atrás do jogador", dist(p, ref) / 100))
    return true
end

-- Instância pronta: tag, solta do spawner (bAutoDestroy levaria o carro junto), holder do spline.
function Escort.adoptEscort(e, t)
    local v = spawnedInstance(e.spawner)
    if not v then return false end
    addTag(v, CONFIG.EscortTag)
    e.vehicle, e.vehicleAddr, e.vehicleName = v, addrOf(v), nameOf(v)
    liveAdd(v)
    pcall(detachAndDestroySpawner, e.spawner, v)
    e.spawner, e.spawnerName = nil, nil
    local holder, comp = Escort.makeEscortHolder()
    if holder then
        e.holder, e.holderName, e.spline = holder, nameOf(holder), comp
        liveAdd(holder)
    else
        log("escolta: holder do spline não criado; o carro não vai andar")
    end
    Escort.stopEscortCar(v, true)
    e.phase, e.phaseAt = "ready", t
    log("escolta: carro pronto (" .. tostring(e.vehicleName) .. ")")
    return true
end

function Escort.escortRiders()
    local list = {}
    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        if rec.escort and (ph == "boarding" or ph == "seated" or ph == "dismounting") then list[#list + 1] = rec end
    end
    return list
end

function Escort.escortDriverRec()
    for _, rec in ipairs(S.gang) do
        if rec.escort and rec.escortDriver and (rec.phase == "boarding" or rec.phase == "seated") then return rec end
    end
    return nil
end

function Escort.escortTaken()
    local taken = {}
    for _, rec in ipairs(S.gang) do
        if rec.escort and (rec.phase == "boarding" or rec.phase == "seated") and rec.seatIndex ~= nil then
            taken[rec.seatIndex] = true
        end
    end
    return taken
end

-- Banco livre da escolta: o do motorista quando ainda não há motorista, senão passageiro.
function Escort.escortFreeSeat(v, taken, wantDriver)
    local n, seats = Escort.seatCountOf(v)
    for i = 0, n - 1 do
        if not taken[i] then
            local ok, seat = pcall(function() return seats:GetSeat(i) end)
            if ok and valid(seat) and seatIsDriver(seat) == (wantDriver == true)
                and not valid(seatOccupant(seat)) then
                return i
            end
        end
    end
    return nil
end

-- EnterSeat é instantâneo; o SeatedCharacter é conferido num tick seguinte (checkEscortSeat).
function Escort.escortSeatNow(rec, v, idx, t)
    local ch = rec.char
    if not (alive(ch) and v and idx ~= nil) then return false end
    local seats = seatsOf(v)
    if not seats then return false end
    local okS, seat = pcall(function() return seats:GetSeat(idx) end)
    if not (okS and valid(seat)) then return false end
    local occ = seatOccupant(seat)
    if valid(occ) and not sameObj(occ, ch) then return false end
    local ctrl = controllerOf(ch)
    if ctrl then pcall(function() ctrl:StopMovement() end) end
    local ok = pcall(function() seat:EnterSeat(ch) end)
    if not ok then return false end
    rec.phase = "seated"
    rec.escort = true
    rec.escortDriver = seatIsDriver(seat)
    rec.vehicle, rec.vehicleAddr, rec.vehicleName = v, addrOf(v), nameOf(v)
    rec.seatIndex = idx
    rec.seatedAt = t
    rec.boardDest = nil
    rec.stopped = false
    rec.seatCheckAt = nil
    S.stats.escortSeated = (S.stats.escortSeated or 0) + 1
    dbg("escolta: " .. tostring(rec.displayName) .. (rec.escortDriver and " dirige" or " no banco " .. tostring(idx)))
    return true
end

-- Embarque direto (escolta fora da vista): leva o aliado para a lateral do carro e senta.
function Escort.escortDirectSeat(rec, ctx, v, idx, t)
    local ch = rec.char
    local l, cl = locOf(ch), locOf(v)
    if l and cl and dist(l, cl) > CONFIG.BoardEnterRadius then
        local right = nil
        pcall(function() right = v:GetActorRightVector() end)
        if right and type(right.X) == "number" and type(right.Y) == "number" then
            local raw = vec(cl.X + right.X * CONFIG.BoardWalkOffset, cl.Y + right.Y * CONFIG.BoardWalkOffset, cl.Z)
            local p = projectToNav(navigation(), ctx.world, raw) or raw
            pcall(function() return ch:K2_TeleportTo(p, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
        end
    end
    if Escort.escortSeatNow(rec, v, idx, t) then return true end
    rec.nextEscortAt = t + CONFIG.BoardRetrySec
    return false
end

function Escort.updateEscortBoarding(rec, ctx, t, v, canSeat)
    local ch = rec.char
    if not (alive(ch) and v and rec.vehicleAddr == addrOf(v)) then
        rec.phase = "active"
        clearVehicleRefs(rec)
        return
    end
    local l, cl = locOf(ch), locOf(v)
    if l and cl and dist(l, cl) > CONFIG.EscortWalkRadius * 2 then
        rec.phase = "active"                 -- a escolta partiu sem ele: volta a pé
        clearVehicleRefs(rec)
        return
    end
    local close = l and cl and dist(l, cl) <= CONFIG.BoardEnterRadius
    local late = t - (rec.boardingSince or t) >= CONFIG.EscortBoardTimeoutSec
    if close or late then
        if not canSeat then return end       -- escolta andando: espera parar
        if not Escort.escortSeatNow(rec, v, rec.seatIndex, t) then
            rec.phase = "active"
            clearVehicleRefs(rec)
            rec.nextEscortAt = t + CONFIG.BoardRetrySec
        end
        return
    end
    if rec.boardDest and t - (rec.boardOrderAt or 0) >= 1 then
        local ctrl = controllerOf(ch)
        if ctrl then
            pcall(function()
                ctrl:MoveToLocation(rec.boardDest, CONFIG.BoardWalkAcceptRadius, false, true, true, false, nil, false)
            end)
        end
        rec.boardOrderAt = t
    end
end

-- Mesma revalidação do carro do jogador: uma nova tentativa com a escolta parada, depois a pé.
function Escort.checkEscortSeat(rec, v, t, slow)
    local ch = rec.char
    if inSeat(v, rec.seatIndex, ch) then
        rec.seatCheckAt, rec.seatFails = nil, nil
        return
    end
    rec.seatCheckAt = rec.seatCheckAt or t
    if t - rec.seatCheckAt < 1 then return end
    rec.seatCheckAt = nil
    rec.seatFails = (rec.seatFails or 0) + 1
    local reseated = slow and rec.seatFails < 2 and Escort.escortSeatNow(rec, v, rec.seatIndex, t)
    if not reseated then
        dbg("escolta: banco não pegou: " .. tostring(rec.displayName) .. " fica a pé")
        detachFromVehicle(ch)
        finishDismount(rec)
        rec.seatFails = nil
        rec.nextEscortAt = t + CONFIG.SeatFailBackoffSec
    end
end

function Escort.escortDismountAll(t)
    for _, rec in ipairs(S.gang) do
        if rec.escort and rec.char ~= nil and isLive(rec.char, rec.charName) then
            if rec.phase == "seated" then
                pcall(startDismount, rec, t)
            elseif rec.phase == "boarding" then
                rec.phase = "active"
                clearVehicleRefs(rec)
                local ctrl = controllerOf(rec.char)
                if ctrl then pcall(function() ctrl:StopMovement() end) end
            end
        end
    end
end

-- Carro sumiu (streaming/destruído): aliados soltos e a pé, sem tocar no carro.
function Escort.escortDropRiders()
    for _, rec in ipairs(S.gang) do
        if rec.escort then
            if rec.char ~= nil and isLive(rec.char, rec.charName) then pcall(detachFromVehicle, rec.char) end
            finishDismount(rec)
        end
    end
end

-- Destruído/pegando fogo: saúde nativa, tag de carcaça e estágio do MafiaVehicleDamage (leitura).
function Escort.escortWrecked(v)
    local r = nil
    pcall(function() r = v:GetHealthRatio() end)
    if type(r) == "number" and r <= CONFIG.EscortAbandonHealth then return true end
    local wreck = false
    pcall(function() wreck = v:ActorHasTag(FName(CONFIG.VehicleDamageWreckTag)) == true end)
    if wreck then return true end
    local vd = rawget(_G, "MafiaVehicleDamage")
    local cars = type(vd) == "table" and type(vd.State) == "table" and vd.State.cars or nil
    local ad = addrOf(v)
    local entry = (type(cars) == "table" and ad) and cars[ad] or nil
    return type(entry) == "table" and (entry.stage == "burning" or entry.stage == "wreck")
end

-- Larga o carro: freia, destrói o holder e põe na lista de aposentados (some quando der).
function Escort.escortRetire(e, why)
    if not e then return end
    local v = Escort.escortVehicle(e)
    if v then Escort.stopEscortCar(v, true) end
    if Escort.escortSpline(e) then destroyActor(e.holder) end
    if e.spawner ~= nil and isLive(e.spawner, e.spawnerName) then pcall(detachAndDestroySpawner, e.spawner, nil) end
    if v then
        S.escortRetired[#S.escortRetired + 1] = { vehicle = v, addr = e.vehicleAddr, name = e.vehicleName }
    end
    if S.escort == e then S.escort = nil end
    log("escolta: carro largado (" .. tostring(why) .. ")")
end

function Escort.escortDestroy(e, why)
    local v = Escort.escortVehicle(e)
    if v then Escort.stopEscortCar(v, true) end
    if Escort.escortSpline(e) then destroyActor(e.holder) end
    if v then destroyActor(v) end
    if S.escort == e then S.escort = nil end
    log("escolta: carro removido (" .. tostring(why) .. ")")
end

-- O jogador entrou no carro da escolta: vira o carro dele (aliados ficam como passageiros comuns).
function Escort.escortHandover(e, v)
    pcall(function() if v:IsFollowingSpline() then v:StopFollowingSplinePath() end end)
    if Escort.escortSpline(e) then destroyActor(e.holder) end
    pcall(removeTag, v, CONFIG.EscortTag)
    for _, rec in ipairs(S.gang) do
        if rec.escort then rec.escort = nil; rec.escortDriver = nil end
    end
    S.escort = nil
    log("escolta: o jogador assumiu o carro de escolta")
end

-- Reposição: teleporta o carro para um ponto atrás do jogador, FORA da vista (os dois lados:
-- quem chama confere o carro; o ponto é exigido fora da vista aqui).
function Escort.escortReposition(ctx, t, e, v, pvLoc, fwd)
    if not fwd or t < (e.repositionAt or 0) then return false end
    e.repositionAt = t + CONFIG.EscortRetrySec
    local p, yaw = Escort.escortSpawnPoint(ctx, pvLoc, fwd, true, v)
    if not p then return false end
    Escort.stopEscortCar(v, false)
    local ok, r = pcall(function() return v:K2_TeleportTo(p, { Pitch = 0, Yaw = yaw, Roll = 0 }) end)
    if not (ok and r ~= false) then dbg("escolta: K2_TeleportTo do carro recusado"); return false end
    e.repathAt, e.braking, e.progressAt, e.progressLoc, e.limit = 0, nil, nil, nil, nil
    S.stats.escortRepositions = (S.stats.escortRepositions or 0) + 1
    log("escolta: carro reposicionado atrás do jogador (fora da vista)")
    return true
end

-- Ré nativa curta (FollowSplinePath com bReverseDriving, parcialmente verificada no MafiaTraffic).
function Escort.escortReverse(e, v, eLoc, t)
    local f = Escort.flatForward(v)
    if not f then return false end
    local back = vec(eLoc.X - f.X * CONFIG.EscortReverseDistance, eLoc.Y - f.Y * CONFIG.EscortReverseDistance, eLoc.Z)
    if Escort.escortDrive(e, v, { vec(eLoc.X, eLoc.Y, eLoc.Z), back }, CONFIG.EscortReverseSpeed, true) then
        e.reverseUntil = t + CONFIG.EscortReverseSec
        log("escolta: presa, dando ré")
        return true
    end
    return false
end

function Escort.escortFollowStep(ctx, t, e, v, pv, eLoc)
    local pvLoc = locOf(pv)
    if not pvLoc then return end
    local fwd = Escort.flatForward(pv) or S.lastPvFwd
    local d = dist(eLoc, pvLoc)
    local ps = vehicleSpeed(pv) or 0
    local gap = CONFIG.EscortGap
    if e.reverseUntil then
        if t < e.reverseUntil then return end
        e.reverseUntil = nil
        e.repathAt = 0
    end
    -- Nunca na frente nem colado: perto demais, ou ao lado/à frente do jogador, freia e espera.
    local along = fwd and ((eLoc.X - pvLoc.X) * fwd.X + (eLoc.Y - pvLoc.Y) * fwd.Y) or -d
    local beside = along > -gap * 0.5 and d < gap * 3
    if d <= gap or beside or (e.braking and d < gap + CONFIG.EscortResumeMargin) then
        if not e.braking then
            Escort.stopEscortCar(v, false)
            e.braking = true
        end
        e.progressAt, e.progressLoc, e.farSince = nil, nil, nil
        return
    end
    local limit
    if d < gap * 2 then
        limit = math.max(CONFIG.EscortMinSpeed, ps + CONFIG.EscortCloseBonus)
    else
        limit = math.max(CONFIG.EscortMinSpeed * 2, ps + CONFIG.EscortCatchUpBonus)
    end
    limit = math.min(limit, CONFIG.EscortMaxSpeed)
    if e.braking or t >= (e.repathAt or 0) then
        local pts = Escort.escortPathPoints(eLoc, pvLoc, fwd, gap)
        if pts and Escort.escortDrive(e, v, pts, limit, false) then e.braking = nil end
        e.repathAt = t + CONFIG.EscortRepathSec
    elseif e.limit == nil or math.abs(limit - e.limit) >= 100 then
        pcall(function() v:SetAISpeedLimit(limit) end)
        e.limit = limit
    end
    -- Muito atrás por EscortFarSec: reposiciona fora da vista (nunca teleporta na vista).
    if d > CONFIG.EscortFarDistance then
        e.farSince = e.farSince or t
        if t - e.farSince >= CONFIG.EscortFarSec and Escort.unseen(ctx, v, eLoc) then
            if Escort.escortReposition(ctx, t, e, v, pvLoc, fwd) then e.farSince = nil; return end
        end
    else
        e.farSince = nil
    end
    -- Preso: querendo andar e sem sair do lugar por EscortStuckSec.
    if ps > CONFIG.VehicleMaxSpeed or d > gap * 2 then
        if not e.progressAt then
            e.progressAt, e.progressLoc = t, vec(eLoc.X, eLoc.Y, eLoc.Z)
        elseif t - e.progressAt >= CONFIG.EscortStuckSec then
            local moved = dist(eLoc, e.progressLoc)
            e.progressAt, e.progressLoc = t, vec(eLoc.X, eLoc.Y, eLoc.Z)
            if moved < CONFIG.EscortStuckProgress then
                e.stuckTries = (e.stuckTries or 0) + 1
                if Escort.unseen(ctx, v, eLoc) and Escort.escortReposition(ctx, t, e, v, pvLoc, fwd) then
                    e.stuckTries = 0
                elseif e.stuckTries <= CONFIG.EscortReverseTries then
                    Escort.escortReverse(e, v, eLoc, t)
                end
            else
                e.stuckTries = 0
            end
        end
    else
        e.progressAt, e.progressLoc = nil, nil
    end
end

-- Aliados a pé que sobram: a pé (active/joining), vivos, fora de combate, além dos bancos livres
-- de passageiro do carro do jogador. Os mais longe do carro vão para a escolta.
function Escort.escortCandidates(ctx, pv, t)
    local pvAddr = addrOf(pv)
    local taken = {}
    for _, rec in ipairs(S.gang) do
        if not rec.escort and (rec.phase == "boarding" or rec.phase == "seated")
            and rec.vehicleAddr == pvAddr and rec.seatIndex ~= nil then
            taken[rec.seatIndex] = true
        end
    end
    local free = Escort.freePassengerCount(pv, taken)
    local pvLoc = locOf(pv)
    local onFoot = {}
    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        if (ph == "active" or ph == "joining") and t >= (rec.nextEscortAt or 0) then
            local ch = rec.char
            if ch and isLive(ch, rec.charName) and charAlive(ch) and not memberEngaged(rec, t, ctx.player) then
                local l = locOf(ch)
                if l then onFoot[#onFoot + 1] = { rec = rec, loc = l, d = pvLoc and dist(l, pvLoc) or 0 } end
            end
        end
    end
    local need = #onFoot - free
    if need <= 0 then return {} end
    table.sort(onFoot, function(a, b) return a.d > b.d end)
    local list = {}
    for i = 1, need do list[i] = onFoot[i] end
    return list
end

-- Embarque: jogador parado e aliado perto da escolta => anda até a porta; escolta fora da vista
-- e (jogador andando ou aliado fora da vista) => senta direto; senão espera. Escolta andando:
-- ninguém entra.
function Escort.escortAssign(ctx, t, v, cands)
    if #cands == 0 then return end
    if (vehicleSpeed(v) or 0) >= CONFIG.EscortSeatMaxSpeed then return end
    local cl = locOf(v)
    if not cl then return end
    local taken = Escort.escortTaken()
    local escortOut = Escort.unseen(ctx, v, cl)
    local playerStill = S.vehicleStillSince ~= nil
    for _, c in ipairs(cands) do
        local rec = c.rec
        local wantDriver = Escort.escortDriverRec() == nil
        local idx = Escort.escortFreeSeat(v, taken, wantDriver)
        if idx == nil then break end
        if playerStill and dist(c.loc, cl) <= CONFIG.EscortWalkRadius then
            if startBoarding(rec, v, idx, ctx, t) then
                rec.escort = true
                rec.escortDriver = wantDriver
                taken[idx] = true
            end
        elseif escortOut and (not playerStill or Escort.unseen(ctx, rec.char, c.loc)) then
            if Escort.escortDirectSeat(rec, ctx, v, idx, t) then taken[idx] = true end
        end
    end
end

-- Onde estacionar quando o jogador sai: EscortParkBehind atrás de onde o carro dele ficou. Com a
-- escolta desligada no menu, para onde está.
function Escort.escortStopPoint(eLoc)
    if CONFIG.EscortCar and CONFIG.Vehicle and S.lastPvLoc and S.lastPvFwd then
        local l, f = S.lastPvLoc, S.lastPvFwd
        return vec(l.X - f.X * CONFIG.EscortParkBehind, l.Y - f.Y * CONFIG.EscortParkBehind, l.Z), true
    end
    return vec(eLoc.X, eLoc.Y, eLoc.Z), false
end

function Escort.updateEscort(ctx, t)
    if S.liveOk ~= true then return end      -- sem conjunto vivo confiável: não toca em refs
    local pv = S.playerVehicle
    local want = CONFIG.EscortCar == true and CONFIG.Vehicle == true and pv ~= nil
    local e = S.escort

    if e and e.phase == "spawning" then
        if not (e.spawner ~= nil and isLive(e.spawner, e.spawnerName)) then
            S.escort = nil
            S.escortNextSpawnAt = t + CONFIG.EscortRetrySec
            S.escortReason = "spawner sumiu"
            return
        end
        if not Escort.adoptEscort(e, t) then
            if t - (e.t0 or t) > CONFIG.SpawnTimeoutSec then
                pcall(detachAndDestroySpawner, e.spawner, nil)
                S.escort = nil
                S.escortNextSpawnAt = t + CONFIG.EscortRetrySec
                S.escortReason = "timeout de spawn"
                log("escolta: timeout de spawn do carro")
            end
            return
        end
    end

    local v = e and Escort.escortVehicle(e) or nil
    if e and not v then
        Escort.escortDropRiders()
        S.escort, e = nil, nil
        log("escolta: carro sumiu; aliados voltam a pé")
    end
    if v and pv and sameObj(v, pv) then
        Escort.escortHandover(e, v)
        return
    end

    local cands = want and Escort.escortCandidates(ctx, pv, t) or {}
    if #cands > 0 then S.escortNeedSince = S.escortNeedSince or t else S.escortNeedSince = nil end
    local needReady = S.escortNeedSince ~= nil and t - S.escortNeedSince >= CONFIG.EscortRequestDelaySec
    if not needReady then cands = {} end

    if not e then
        if needReady and t >= (S.escortNextSpawnAt or 0) then
            S.escortNextSpawnAt = t + CONFIG.EscortRetrySec
            Escort.spawnEscort(ctx, t, pv)
        end
        return
    end

    local eLoc = locOf(v)
    if not eLoc then return end
    local slow = (vehicleSpeed(v) or 0) < CONFIG.EscortSeatMaxSpeed

    for _, rec in ipairs(S.gang) do
        if rec.escort and rec.char ~= nil and isLive(rec.char, rec.charName) then
            if rec.phase == "boarding" then
                if want and (e.phase == "ready" or e.phase == "following") then
                    Escort.updateEscortBoarding(rec, ctx, t, v, slow)
                else
                    rec.phase = "active"
                    clearVehicleRefs(rec)
                end
            elseif rec.phase == "seated" then
                Escort.checkEscortSeat(rec, v, t, slow)
            end
        end
    end

    local ph = e.phase
    if ph ~= "abandoning" and ph ~= "parked" and Escort.escortWrecked(v) then
        e.phase, e.phaseAt = "abandoning", t
        Escort.stopEscortCar(v, true)
        log("escolta: carro destruído/pegando fogo; aliados descem")
        ph = "abandoning"
    end
    if (ph == "following" or ph == "stopping") then
        local drv = Escort.escortDriverRec()
        if not (drv and drv.phase == "seated") or not Escort.escortSpline(e) then
            e.phase, e.phaseAt = "abandoning", t
            Escort.stopEscortCar(v, true)
            log("escolta: sem motorista (ou sem spline); carro largado")
            ph = "abandoning"
        end
    end

    if ph == "abandoning" then
        if slow or t - (e.phaseAt or t) >= CONFIG.EscortAbandonDismountSec then Escort.escortDismountAll(t) end
        if #Escort.escortRiders() == 0 then
            Escort.escortRetire(e, "abandonado")
            S.escortNextSpawnAt = t + CONFIG.EscortRetrySec
        end
        return
    end

    if ph == "ready" then
        if not want then
            e.phase, e.phaseAt = (#Escort.escortRiders() > 0) and "unloading" or "parked", t
            return
        end
        Escort.escortAssign(ctx, t, v, cands)
        local drv = Escort.escortDriverRec()
        if drv and drv.phase == "seated" and inSeat(v, drv.seatIndex, drv.char)
            and t - (drv.seatedAt or t) >= CONFIG.EscortDriverSettleSec then
            local walking = false
            for _, r in ipairs(S.gang) do
                if r.escort and r.phase == "boarding" then walking = true end
            end
            -- Com o jogador parado espera quem está andando até a porta; andando, parte já.
            if not walking or S.vehicleStillSince == nil then
                e.phase, e.phaseAt = "following", t
                e.repathAt, e.braking, e.progressAt, e.progressLoc, e.farSince, e.stuckTries = 0, nil, nil, nil, nil, 0
                log("escolta: seguindo o carro do jogador")
            end
        elseif #cands == 0 and #Escort.escortRiders() == 0 and t - (e.phaseAt or t) > CONFIG.EscortIdleParkSec then
            e.phase, e.phaseAt = "parked", t
        end
        return
    end

    if ph == "following" then
        if not want then
            e.phase, e.phaseAt = "stopping", t
            e.stopPoint, e.stopDrive = Escort.escortStopPoint(eLoc)
            e.repathAt = 0
            if not e.stopDrive then Escort.stopEscortCar(v, false) end
            return
        end
        Escort.escortAssign(ctx, t, v, cands)
        Escort.escortFollowStep(ctx, t, e, v, pv, eLoc)
        return
    end

    if ph == "stopping" then
        if want then
            e.phase, e.phaseAt, e.repathAt, e.braking = "following", t, 0, nil
            return
        end
        local sp = e.stopPoint or eLoc
        local dS = dist(eLoc, sp)
        if not e.stopDrive or dS <= CONFIG.EscortParkRadius
            or dist(eLoc, ctx.playerLoc) <= CONFIG.EscortPlayerClearance
            or t - (e.phaseAt or t) >= CONFIG.EscortStopTimeoutSec then
            Escort.stopEscortCar(v, true)
            e.phase, e.phaseAt = "unloading", t
            return
        end
        if t >= (e.repathAt or 0) then
            local pts
            if S.lastPvLoc then
                pts = Escort.escortPathPoints(eLoc, S.lastPvLoc, S.lastPvFwd, CONFIG.EscortParkBehind)
            elseif dS > 300 then
                pts = { vec(eLoc.X, eLoc.Y, eLoc.Z), sp }
            end
            local limit = dS > 3000 and CONFIG.EscortCruiseSpeed or CONFIG.EscortParkSpeed
            if not (pts and Escort.escortDrive(e, v, pts, limit, false)) then
                Escort.stopEscortCar(v, true)
                e.phase, e.phaseAt = "unloading", t
                return
            end
            e.repathAt = t + CONFIG.EscortRepathSec
        end
        return
    end

    if ph == "unloading" then
        if want then
            e.phase, e.phaseAt = "ready", t
            return
        end
        if slow then Escort.escortDismountAll(t) end
        if #Escort.escortRiders() == 0 then
            e.phase, e.phaseAt = "parked", t
            dbg("escolta: estacionada")
        end
        return
    end

    if ph == "parked" then
        if Escort.escortWrecked(v) then Escort.escortRetire(e, "carro destruído"); return end
        if want and #cands > 0 then
            local pvLoc = locOf(pv)
            if pvLoc and dist(eLoc, pvLoc) <= CONFIG.EscortReuseRadius then
                e.phase, e.phaseAt = "ready", t
                log("escolta: reusando o carro estacionado")
            else
                Escort.escortRetire(e, "longe demais para reusar")
            end
            return
        end
        if not Escort.vehicleOccupied(v) and dist(eLoc, ctx.playerLoc) > CONFIG.EscortDespawnDistance
            and Escort.unseen(ctx, v, eLoc) then
            Escort.escortDestroy(e, "vazia, longe e fora da vista")
        end
    end
end

-- Carros largados: somem vazios, fora da vista e longe; o jogador dentro => vira carro dele.
-- Uma varredura por tag a cada EscortRetiredCheckSec (lista curta; roda até com o módulo inativo).
function Escort.processEscortRetired(ctx, t)
    local list = S.escortRetired
    if #list == 0 or t < (S.escortRetiredAt or 0) then return end
    S.escortRetiredAt = t + CONFIG.EscortRetiredCheckSec
    local tagged = actorsWithTag(CONFIG.EscortTag)
    if tagged == nil then return end
    local set = {}
    for _, a in ipairs(tagged) do
        local ad = addrOf(a)
        if ad then set[ad] = true end
    end
    for i = #list, 1, -1 do
        local r = list[i]
        local v = r.vehicle
        if not (v ~= nil and addrOf(v) == r.addr and set[r.addr] and nameOf(v) == r.name and alive(v)) then
            table.remove(list, i)
        else
            local inV = false
            pcall(function() inV = v:IsPlayerInVehicle() == true end)
            if inV then
                pcall(removeTag, v, CONFIG.EscortTag)
                table.remove(list, i)
            elseif ctx then
                local l = locOf(v)
                if l and not Escort.vehicleOccupied(v) and dist(l, ctx.playerLoc) > CONFIG.EscortDespawnDistance
                    and Escort.unseen(ctx, v, l) then
                    destroyActor(v)
                    table.remove(list, i)
                    dbg("escolta: carro largado removido")
                end
            end
        end
    end
end

-- clearAll: com mundo válido, freia, destrói o holder e só destrói o carro vazio e fora da vista;
-- senão vai para os aposentados. Sem mundo, só esquece.
function Escort.escortTeardown(worldOk)
    local e = S.escort
    S.escort = nil
    S.escortNeedSince = nil
    if not (worldOk and e) then return end
    if e.spawner ~= nil and isLive(e.spawner, e.spawnerName) then pcall(detachAndDestroySpawner, e.spawner, nil) end
    local v = Escort.escortVehicle(e)
    if Escort.escortSpline(e) then
        if v then pcall(function() if v:IsFollowingSpline() then v:StopFollowingSplinePath() end end) end
        destroyActor(e.holder)
    end
    if not v then return end
    Escort.stopEscortCar(v, true)
    local ctx = playerContext()
    local l = locOf(v)
    if ctx and l and not Escort.vehicleOccupied(v) and Escort.unseen(ctx, v, l) then
        destroyActor(v)
    else
        S.escortRetired[#S.escortRetired + 1] = { vehicle = v, addr = e.vehicleAddr, name = e.vehicleName }
    end
end

---------------------------------------------------------------------------
-- Ciclo dos membros: spawner -> adotado -> entrando -> ativo -> banco -> saindo
---------------------------------------------------------------------------
local function updateGang(ctx, t)
    if S.liveOk == false then return end   -- sem conjunto vivo confiável: tenta no próximo tick
    for i = #S.gang, 1, -1 do
        local rec = S.gang[i]
        local ph = rec.phase
        if ph == "spawning" then
            if rec.spawner == nil or not isLive(rec.spawner, rec.spawnerName) then
                rec.dead = true
                table.remove(S.gang, i)
                S.lastSpawnReason = "spawner sumiu"
            else
                adopt(rec, t)
                if rec.dead then table.remove(S.gang, i) end
            end
        elseif ph == "leaving" then
            if t >= (rec.leaveAt or t) then
                pcall(dismissRecord, rec, "dispensado")
                table.remove(S.gang, i)
            end
        else
            local ch = rec.char
            if ch == nil then
                table.remove(S.gang, i)
            else
                local chLive = isLive(ch, rec.charName)
                if not chLive and S.liveOk == false then
                    -- Varredura por tag falhou: NÃO trata como morte; tenta no próximo tick.
                elseif not chLive or not charAlive(ch) then
                    if ph ~= "done" then handleDeath(rec) end
                    table.remove(S.gang, i)
                elseif ph == "joining" then
                    -- Jogador no carro: o aliado espera ao lado (VehicleFollowOffset do centro),
                    -- então "chegou" é medido a partir do carro com o raio somado.
                    local l = locOf(ch)
                    local ref, radius = ctx.playerLoc, CONFIG.CallJoinRadius
                    local pv = S.playerVehicle
                    local pvl = pv and locOf(pv) or nil
                    if pvl then ref, radius = pvl, CONFIG.CallJoinRadius + CONFIG.VehicleFollowOffset end
                    if l and dist(l, ref) <= radius then
                        rec.phase = "active"
                    end
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Combate: ameaça -> ciência do alvo -> IA nativa luta
---------------------------------------------------------------------------
local function engageEnemy(ctx, enemy, source)
    if S.liveOk == false then return false end  -- sem conjunto vivo confiável: não toca aliados
    if not (enemy and alive(enemy)) then return false end
    if sameObj(enemy, ctx.player) then return false end
    local t = now()
    local team = playerTeamId()
    local awareN, stimN, n = 0, 0, 0
    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        if ph == "active" or ph == "joining" then
            local ch = rec.char
            if ch and isLive(ch, rec.charName) and charAlive(ch) then
                local l = locOf(ch)
                if l and dist(l, ctx.playerLoc) <= CONFIG.EngageRadius then
                    pcall(setFaction, ch, CONFIG.GangFaction)
                    -- Reforço: o jogo pode resetar o time; reaplica o time do jogador.
                    local ctrl = controllerOf(ch)
                    if ctrl and team ~= nil then setControllerTeam(ctrl, team) end
                    if makeAware(ch, enemy, false, false) then awareN = awareN + 1 end
                    pcall(nudgeTarget, ch, enemy)
                    -- Caminho que faz a IA atacar alvo neutro (policial é time 1).
                    if forceHostileStimulus(ch, enemy) then stimN = stimN + 1 end
                    rec.engagedUntil = t + CONFIG.EngagedSec
                    rec.stopped = false
                    n = n + 1
                end
            end
        end
    end
    if n > 0 then
        S.stats.engaged = (S.stats.engaged or 0) + 1
        if stimN > 0 then S.stats.stim = (S.stats.stim or 0) + 1 end
        local enemyAddr = addrOf(enemy)
        local reportOk = false
        -- ReportTeamEvent uma vez por engajamento (mesmo inimigo em 10 s não repete).
        if enemyAddr ~= S.lastReportEnemy or t - (S.lastReportAt or 0) >= 10 then
            reportOk = reportTeamEvent(ctx, enemy)
            if reportOk then
                S.lastReportEnemy = enemyAddr
                S.lastReportAt = t
            end
        end
        S.lastEngageDiag = { aware = awareN, stim = stimN, team = team ~= nil, report = reportOk }
        if CONFIG.Logs then
            log(string.format("engajamento (%s): aliados=%d aware=%d stim=%d team=%s report=%s",
                tostring(source), n, awareN, stimN, tostring(team ~= nil), tostring(reportOk)))
        end
        return true
    end
    return false
end

local function rememberNative(actor)
    local ad = addrOf(actor)
    if not ad then return end
    S.nativeDefended[ad] = { name = nameOf(actor), faction = originalFactionOf(actor) }
end

-- Defesa dos NPCs Torrisi/MafiosiGuard do mundo (no máximo 1 varredura a cada 2 s).
local function nativeDefend(ctx, enemy, t)
    if not CONFIG.NativeDefend then return end
    if t - (S.nextNativeDefendAt or 0) < CONFIG.NativeDefendCooldownSec then return end
    S.nextNativeDefendAt = t
    refreshObjectives()
    local list = liveNPCs()
    local gangSet = gangAddrSet()
    local count = 0
    for _, a in ipairs(list) do
        if not sameObj(a, ctx.player) and not sameObj(a, enemy) and not seatedInVehicle(a) then
            local ad = addrOf(a)
            if ad and not gangSet[ad] then
                local cn = classNameOf(a)
                if classMatchesAny(cn, CONFIG.NativeDefenderInclude) and not classNameExcluded(cn)
                    and not hasMissionishTag(a) then
                    local l = locOf(a)
                    if l and dist(l, ctx.playerLoc) <= CONFIG.NativeDefendRadius
                        and not nearObjective(l) then
                        if charAlive(a) then
                            local ctrl = controllerOf(a)
                            local att = ctrl and attitudeToPlayer(ctrl, ctx.player) or nil
                            if att and att ~= CONFIG.HostileAttitude then
                                if makeAware(a, enemy, true, true) then count = count + 1 end
                                if CONFIG.ForceNativeFaction then
                                    if not S.nativeDefended[ad] then rememberNative(a) end
                                    pcall(setFaction, a, CONFIG.GangFaction)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if count > 0 then
        S.stats.native = (S.stats.native or 0) + count
        dbg("defesa nativa: " .. count .. " NPC(s)")
    end
end

-- Devolve a facção original dos NPCs forçados. Sempre valida endereço + nome numa varredura
-- fresca e nunca toca em quem virou membro da gangue. `force` = desativação/desligamento
-- (ignora o gate de 20 s e descarta pendências sem tocar); no modo normal a pendência tenta
-- de novo a cada NativeRestoreRetrySec e desiste após NativeRestoreExpireSec (não vaza).
local function restoreNativesInternal(force)
    local entries = S.nativeDefended
    local any = false
    for _ in pairs(entries) do any = true; break end
    if not any then return end
    local t = now()
    if not force then
        if t - (S.lastThreatAt or 0) < CONFIG.NativeRestoreSec then return end
        if t < (S.nextNativeRestoreAt or 0) then return end
    end
    if not valid(GS.GetWorld()) then return end
    local _, map = liveNPCs(true)
    local gangSet = gangAddrSet()
    local changed = false
    local pending = false
    for ad, e in pairs(entries) do
        local a = map[ad]
        if gangSet[ad] then
            entries[ad] = nil          -- virou membro da gangue: não é nosso para restaurar
        elseif a and nameOf(a) == e.name then
            pcall(setFaction, a, e.faction or CONFIG.TorrisiFaction)
            entries[ad] = nil
            changed = true
        elseif force then
            entries[ad] = nil          -- desativação: descarta sem tocar
        else
            e.since = e.since or t
            if t - e.since >= CONFIG.NativeRestoreExpireSec then
                entries[ad] = nil      -- expirou: não vaza e não toca em objeto não validado
            else
                pending = true
            end
        end
    end
    if changed then
        S.stats.nativeRestored = (S.stats.nativeRestored or 0) + 1
        dbg("facção dos NPCs nativos restaurada")
    end
    S.nextNativeRestoreAt = pending and (t + CONFIG.NativeRestoreRetrySec) or nil
end

local function restoreNatives(t)
    restoreNativesInternal(false)
end

-- O callback do barramento só copia números e a referência do atirador; o tick processa.
local function onShotFired(data)
    if type(data) ~= "table" then return end
    local l = data.location
    if type(l) ~= "table" or type(l.X) ~= "number" or type(l.Y) ~= "number" then return end
    local q = S.pendingThreats
    if #q >= CONFIG.ThreatQueueMax then table.remove(q, 1) end
    q[#q + 1] = {
        x = l.X, y = l.Y, z = l.Z or 0,
        shooter = data.shooter,
        byPlayer = data.byPlayer == true,
    }
    if _G.MAFIAALLIES_TEST_MODE then
        dbg("tiro enfileirado (byPlayer=" .. tostring(data.byPlayer) .. ")")
    end
end

local function processThreats(ctx, t)
    local q = S.pendingThreats
    if not q or #q == 0 then return end
    S.pendingThreats = {}
    local _, map = liveNPCs(true)
    local allySet = gangAddrSet()
    for _, th in ipairs(q) do
        local shot = vec(th.x, th.y, th.z)
        local shooter = nil
        local sad = addrOf(th.shooter)     -- ler endereço é seguro mesmo em ref. liberada
        if sad then shooter = map[sad] end
        if th.byPlayer then
            -- O jogador começou o fogo: na postura agressiva, hostil perto do tiro é engajado.
            if CONFIG.AutoDefend and CONFIG.Stance == "agressiva" then
                local enemy = nearestHostileNPC(ctx, shot, CONFIG.AggressiveShotRadius)
                if enemy then
                    S.lastThreatAt = t
                    engageEnemy(ctx, enemy, "tiro do jogador")
                end
            end
        elseif CONFIG.AutoDefend then
            local enemy = nil
            if shooter and not sameObj(shooter, ctx.player) then
                local ad = addrOf(shooter)
                local scn = classNameOf(shooter)
                if ad and not allySet[ad] and charAlive(shooter)
                    and scn ~= nil and not classNameExcluded(scn) and not hasMissionishTag(shooter) then
                    local ctrl = controllerOf(shooter)
                    local att = ctrl and attitudeToPlayer(ctrl, ctx.player) or nil
                    if att == CONFIG.HostileAttitude then
                        local nearPlayer = dist(shot, ctx.playerLoc) <= CONFIG.ThreatPlayerRadius
                        local nearAlly = false
                        if not nearPlayer then
                            for _, rec in ipairs(S.gang) do
                                local ch = rec.char
                                if ch and isLive(ch, rec.charName) then
                                    local l = locOf(ch)
                                    if l and dist(l, shot) <= CONFIG.ThreatAllyRadius then
                                        nearAlly = true
                                        break
                                    end
                                end
                            end
                        end
                        if nearPlayer or nearAlly then enemy = shooter end
                    end
                end
            end
            if enemy then
                S.lastThreatAt = t
                engageEnemy(ctx, enemy, "tiro")
                nativeDefend(ctx, enemy, t)
            end
        end
    end
end

-- Sem evento de dano no jogo: amostra a vida do jogador a cada tick; queda >= 0,5 procura
-- o hostil mais próximo a 30 m (varredura fresca, filtro de nome antes da posição).
local function pollPlayerHealth(ctx, t)
    local h = playerHealth(ctx.player)
    if h == nil then return end
    local addr = addrOf(ctx.player)
    if S.healthPlayerAddr ~= addr then
        S.healthPlayerAddr = addr
        S.lastHealth = h
        return
    end
    local prev = S.lastHealth
    S.lastHealth = h
    if not (CONFIG.AutoDefend and prev and h < prev - CONFIG.HealthDropThreshold) then return end
    local enemy = nearestHostileNPC(ctx, ctx.playerLoc, CONFIG.HurtScanRadius, true)
    if enemy then
        S.lastThreatAt = t
        engageEnemy(ctx, enemy, "dano no jogador")
        nativeDefend(ctx, enemy, t)
    end
end

-- Postura agressiva: a cada 2 s, a pé, engaja o hostil mais próximo a 30 m.
local function aggressiveScan(ctx, t)
    if CONFIG.Stance ~= "agressiva" or not CONFIG.AutoDefend then return end
    if gangSize() <= 0 then return end
    if t < (S.nextAggressiveAt or 0) then return end
    S.nextAggressiveAt = t + CONFIG.AggressiveScanSec
    local pv = S.playerVehicle
    if pv and alive(pv) then return end
    local enemy = nearestHostileNPC(ctx, ctx.playerLoc, CONFIG.AggressiveRadius, true)
    if enemy then
        S.lastThreatAt = t
        engageEnemy(ctx, enemy, "agressiva")
        nativeDefend(ctx, enemy, t)
    end
end

-- Nível de procurado do MafiaPolice (só leitura de número; nil sem o módulo).
local function policeWantedLevel()
    local pol = rawget(_G, "MafiaPolice")
    if type(pol) ~= "table" then return nil end
    if type(pol.GetLevel) == "function" then
        local ok, lv = pcall(pol.GetLevel)
        if ok and type(lv) == "number" then return lv end
    end
    local lv = type(pol.State) == "table" and pol.State.level or nil
    if type(lv) == "number" then return lv end
    return nil
end

-- Confronto com a polícia (bug 2026-11-28: "trocação franca e a gangue não ajuda"): na
-- postura defensiva a gangue só reagia a tiro de NPC perto do jogador ou a dano nele; quando
-- o próprio jogador abre fogo, ela esperava a polícia acertá-lo. Com o MafiaPolice no nível
-- >= PoliceAssistLevel, a gangue engaja o policial vivo mais próximo a até PoliceAssistRadius,
-- em qualquer postura, a pé (sentado não luta).
-- O policial está mirando no jogador ou num membro da gangue? Leitura do TargetingComponent
-- no tick (mesmo padrão de memberEngaged); nunca dentro de callback de hook.
local function targetsPlayerOrGang(ctx, a)
    local ctrl = controllerOf(a)
    if not ctrl then return false end
    local tc = targetingComponent(ctrl)
    if not tc then return false end
    local ok, tgt = pcall(function() return tc:GetTargetActor() end)
    if not (ok and alive(tgt)) then return false end
    if sameObj(tgt, ctx.player) then return true end
    local ad = addrOf(tgt)
    return ad ~= nil and gangAddrSet()[ad] == true
end

local function policeAssistScan(ctx, t)
    if not CONFIG.AutoDefend or not CONFIG.PoliceAssist then return end
    if gangSize() <= 0 then return end
    if t < (S.nextPoliceAssistAt or 0) then return end
    S.nextPoliceAssistAt = t + CONFIG.PoliceAssistScanSec
    local pv = S.playerVehicle
    if pv and alive(pv) then return end
    -- Dois gatilhos: o MafiaPolice procurando o jogador (nível >= PoliceAssistLevel) ou um
    -- policial NATIVO mirando no jogador/aliado sem nível nenhum (bug 2026-11-28: o policial
    -- do jogo atacava sozinho com o MafiaPolice em 0 e a regra só olhava o nível).
    local lv = policeWantedLevel()
    local wanted = lv ~= nil and lv >= CONFIG.PoliceAssistLevel
    local accept = nil
    if not wanted then
        accept = function(a) return targetsPlayerOrGang(ctx, a) end
    end
    local enemy = nearestHostileNPC(ctx, ctx.playerLoc, CONFIG.PoliceAssistRadius, true,
        CONFIG.PoliceClassWords, accept)
    if enemy then
        S.lastThreatAt = t
        engageEnemy(ctx, enemy, wanted and ("polícia (nível " .. tostring(lv) .. ")")
            or "policial mirando no jogador/gangue")
    end
end

---------------------------------------------------------------------------
-- Mundo, órfãos e limpeza
---------------------------------------------------------------------------
local function forgetWorld()
    local moduleCount = 0
    for _, rec in ipairs(S.gang) do
        if rec.module and rec.phase ~= "leaving" and rec.phase ~= "done" then
            moduleCount = moduleCount + 1
        end
    end
    S.persistCount = math.max(S.persistCount or 0, moduleCount)
    S.gang = {}
    S.live = {}
    S.pendingThreats = {}
    S.nativeDefended = {}
    S.objectives = {}
    S.objectivesAt = nil
    S.missionSubsystem = nil
    S.npcList, S.npcMap, S.npcAt = nil, nil, nil
    S.lastHealth = nil
    S.healthPlayerAddr = nil
    S.playerVehicle = nil
    S.vehicleStillSince = nil
    -- Escolta: a engine já levou o carro e o holder; só esquece.
    S.escort = nil
    S.escortRetired = {}
    S.escortTrail = {}
    S.escortNeedSince = nil
    S.lastPvLoc, S.lastPvFwd = nil, nil
    S.nextCallAt = 0
    S.callPending = 0
    S.callFail = 0
    S.nextAggressiveAt = 0
    S.nextPoliceAssistAt = 0
    S.nextNativeDefendAt = 0
    S.nextNativeRestoreAt = nil
    S.lastThreatAt = nil
    S.tickAt = nil
    S.swept = true                     -- a engine já destruiu os atores: nunca tocar nos antigos
    log("mundo mudou: estado da gangue esquecido (sem tocar nos atores antigos)")
end

-- Varredura única por estado Lua novo: destrói spawners/personagens do MÓDULO órfãos e devolve
-- a facção dos recrutas do mundo que ficaram com a nossa tag (só a tag, sem destruir o NPC).
local function sweepOrphans()
    local tagList = actorsWithTag(CONFIG.ActorTag)
    local memberList = actorsWithTag(CONFIG.MemberTag)
    if tagList == nil or memberList == nil then
        log("varredura: GetAllActorsWithTag falhou; tento no próximo tick")
        return
    end
    local known = {}
    for _, rec in ipairs(S.gang) do
        local c = addrOf(rec.char); if c then known[c] = true end
        local sp = addrOf(rec.spawner); if sp then known[sp] = true end
    end
    local removed = 0
    local destroyed = {}
    for _, a in ipairs(tagList) do
        local ad = addrOf(a)
        if ad and not known[ad] then
            local comp = nil
            pcall(function() comp = a.ActorSpawner end)
            if valid(comp) then
                pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
            end
            destroyActor(a)
            destroyed[ad] = true
            removed = removed + 1
        end
    end
    for _, a in ipairs(memberList) do
        local ad = addrOf(a)
        if ad and not known[ad] and not destroyed[ad] then
            pcall(removeTag, a, CONFIG.MemberTag)
            pcall(setFaction, a, CONFIG.TorrisiFaction)
            removed = removed + 1
        end
    end
    -- Carros de escolta de uma carga anterior: nunca destruídos na hora (podem estar na vista ou
    -- ocupados). Freiam e entram nos aposentados; o holder (também com a ActorTag) já foi acima.
    local escortList = actorsWithTag(CONFIG.EscortTag)
    if escortList then
        local known = {}
        for _, r in ipairs(S.escortRetired) do if r.addr then known[r.addr] = true end end
        if S.escort and S.escort.vehicleAddr then known[S.escort.vehicleAddr] = true end
        for _, a in ipairs(escortList) do
            local ad = addrOf(a)
            if ad and not destroyed[ad] and not known[ad] then
                if isVehicle(a) then
                    Escort.stopEscortCar(a, true)
                    S.escortRetired[#S.escortRetired + 1] = { vehicle = a, addr = ad, name = nameOf(a) }
                    removed = removed + 1
                else
                    destroyActor(a)
                end
            end
        end
    end
    S.swept = true
    if removed > 0 then log("varredura: " .. removed .. " ator(es) órfão(s) tratado(s)") end
end

local function clearAll(reason)
    local worldOk = valid(GS.GetWorld())
    if worldOk then
        pcall(restoreNativesInternal, true)   -- devolve a facção forçada antes de esquecer
        pcall(refreshLive)
    end
    for i = #S.gang, 1, -1 do
        local rec = S.gang[i]
        if worldOk then pcall(dismissRecord, rec, reason) end
        table.remove(S.gang, i)
    end
    S.gang = {}
    -- Escolta depois dos aliados (já fora dos bancos) e antes de zerar o conjunto vivo: só some
    -- vazia e fora da vista; senão fica freada nos aposentados.
    pcall(Escort.escortTeardown, worldOk)
    if not worldOk then S.escortRetired = {} end
    S.pendingThreats = {}
    S.nativeDefended = {}
    S.callPending = 0
    S.callFail = 0
    S.nextNativeRestoreAt = nil
    -- A transição para inativo (missão) preserva a contagem para repor no Free Ride.
    if reason ~= "inativo" then S.persistCount = nil end
    S.npcList, S.npcMap, S.npcAt = nil, nil, nil
    S.playerVehicle = nil
    S.vehicleStillSince = nil
    S.lastHealth = nil
    S.healthPlayerAddr = nil
    S.live = {}
    S.liveOk = false
    if worldOk then
        -- Restos sem registro com a NOSSA tag de módulo (spawners e personagens órfãos).
        local destroyed = {}
        local tagList = actorsWithTag(CONFIG.ActorTag)
        if tagList then
            for _, a in ipairs(tagList) do
                local ad = addrOf(a)
                local comp = nil
                pcall(function() comp = a.ActorSpawner end)
                if valid(comp) then
                    pcall(function() if comp:HasPendingSpawnRequest() then comp:CancelSpawn() end end)
                end
                destroyActor(a)
                if ad then destroyed[ad] = true end
            end
        end
        -- Sobras só com a tag de membro (recruta do mundo de carga anterior sem registro).
        local memberList = actorsWithTag(CONFIG.MemberTag)
        if memberList then
            for _, a in ipairs(memberList) do
                local ad = addrOf(a)
                if ad and not destroyed[ad] then
                    pcall(removeTag, a, CONFIG.MemberTag)
                    pcall(setFaction, a, CONFIG.TorrisiFaction)
                end
            end
        end
    end
    dbg("gangue limpa (" .. tostring(reason or "?") .. ")")
end

---------------------------------------------------------------------------
-- Mundo atual e tick
---------------------------------------------------------------------------
local function checkWorld()
    local w = GS.GetWorld()
    if not valid(w) then S.worldName, S.worldAddr = nil, nil; return nil end
    local addr, name = addrOf(w), nameOf(w)
    if S.worldAddr ~= nil and (S.worldAddr ~= addr or S.worldName ~= name) then
        forgetWorld()
    end
    S.worldAddr, S.worldName = addr, name
    return w
end

local function Tick()
    local world = checkWorld()
    if not world then return end
    if not S.swept then sweepOrphans() end
    -- Carros de escolta largados somem quando der, mesmo com o módulo inativo.
    if #S.escortRetired > 0 then
        local okR, errR = pcall(function() Escort.processEscortRetired(playerContext(), now()) end)
        if not okR then log("ERRO nos carros largados: " .. tostring(errR)) end
    end

    local allowed = modeAllowed()
    local want = S.enabled and allowed
    if want ~= S.active then
        S.active = want
        log(want and "ativo" or "inativo")
        if not want then
            pcall(clearAll, "inativo")
            pcall(unpinAll)
        end
    end
    if not S.active then
        hudHide()
        return
    end

    local t = now()
    S.tickAt = t
    preloadClasses(t)

    local ctx = playerContext()
    if not ctx then hudHide(); return end
    if gamePaused() then hudHide(); return end
    if menuOpen() then hudHide(); return end
    if playerBlocked(ctx.pc) then hudHide(); return end
    if not playerAlive(ctx.player) then hudHide(); return end

    if #S.gang > 0 or S.escort ~= nil then refreshLive() end
    -- Carro do jogador lido ANTES do updateGang (o "joining" mede a partir do carro) e há
    -- quanto tempo ele está parado (o catch-up nunca teleporta perto de carro em movimento).
    S.playerVehicle = playerVehicle(ctx)
    local pvSpeed = S.playerVehicle and vehicleSpeed(S.playerVehicle) or nil
    if pvSpeed ~= nil and pvSpeed < CONFIG.VehicleMaxSpeed then
        S.vehicleStillSince = S.vehicleStillSince or t
    else
        S.vehicleStillSince = nil
    end
    if S.playerVehicle then Escort.recordEscortTrail(S.playerVehicle) end
    updateGang(ctx, t)

    -- Troca de mundo: repõe os membros do módulo até a contagem anterior (config PersistGang).
    if (S.persistCount or 0) > 0 then
        if CONFIG.PersistGang then
            S.callPending = math.max(S.callPending or 0, math.min(S.persistCount, CONFIG.MaxGang))
            S.nextCallAt = 0
        end
        S.persistCount = 0
    end

    processThreats(ctx, t)
    pollPlayerHealth(ctx, t)
    restoreNatives(t)
    aggressiveScan(ctx, t)
    policeAssistScan(ctx, t)
    updateVehicle(ctx, t)
    local okE, errE = pcall(Escort.updateEscort, ctx, t)
    if not okE then
        S.lastError = tostring(errE)
        log("ERRO na escolta: " .. tostring(errE))
    end
    for _, rec in ipairs(S.gang) do
        if rec.char ~= nil and (rec.phase == "active" or rec.phase == "joining" or rec.phase == "seated")
            and isLive(rec.char, rec.charName) then
            if not rec.toughApplied then pcall(Toughness.apply, rec) end
            pcall(Toughness.regen, rec, t)
        end
        updateCatchUp(rec, ctx, t, S.playerVehicle)
        updateFollow(rec, ctx, t, S.playerVehicle)
    end
    spawnPending(ctx, t)
    hudUpdate(ctx)
end

local function safeTick()
    local ok, err = pcall(Tick)
    if not ok then
        S.lastError = tostring(err)
        log("ERRO no tick: " .. tostring(err))
    end
    return ok
end

---------------------------------------------------------------------------
-- Configuração em tempo real (menu F12)
---------------------------------------------------------------------------
local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        S.active = false
        pcall(clearAll, "menu")
        pcall(unpinAll)
        pcall(hudDestroy)
        log("desligado")
    else
        log("ligado")
    end
end

local function setMissions(v)
    CONFIG.ActiveInMissions = v == true
end

-- Texto exibido da postura; o id ("defensiva"/"agressiva") é o valor gravado no config.ini.
local function stanceLabel(v)
    if v == "defensiva" then return T("defensiva", "defensive") end
    if v == "agressiva" then return T("agressiva", "aggressive") end
    return tostring(v)
end

local function setStance(v)
    if v ~= "defensiva" and v ~= "agressiva" then return false end
    CONFIG.Stance = v
    toast(string.format(T("Gangue: %s", "Gang: %s"), stanceLabel(v)), "info")
    return true
end

local function setAutoDefend(v) CONFIG.AutoDefend = v == true end
local function setNativeDefend(v) CONFIG.NativeDefend = v == true end
local function setCatchUp(v) CONFIG.CatchUp = v == true end
local function setWorldRecruit(v) CONFIG.WorldRecruit = v == true end
local function setForceFaction(v) CONFIG.ForceNativeFaction = v == true end
local function setLogs(v) CONFIG.Logs = v == true end
-- Desligar não mexe no carro aqui: o tick para a escolta onde está, os aliados descem e ela some
-- vazia e fora da vista.
local function setEscortCar(v) CONFIG.EscortCar = v == true end

local function setHud(v)
    CONFIG.Hud = v == true
    if not CONFIG.Hud then pcall(hudDestroy) end
end

local function setVehicle(v)
    CONFIG.Vehicle = v == true
    if not CONFIG.Vehicle then
        if valid(GS.GetWorld()) then pcall(refreshLive) end
        local t = now()
        for _, rec in ipairs(S.gang) do
            -- Escolta: o tick a faz parar antes (want=false) e só então os aliados descem.
            if not rec.escort and S.liveOk == true and rec.char ~= nil and isLive(rec.char, rec.charName) then
                if rec.phase == "seated" then
                    pcall(startDismount, rec, t)
                elseif rec.phase == "boarding" then
                    rec.phase = "active"
                    clearVehicleRefs(rec)
                end
            end
        end
    end
end

---------------------------------------------------------------------------
-- Tecla R: dispensar / recrutar / chamar a gangue
---------------------------------------------------------------------------
local function aimedGangMember(ctx)
    if not (ctx.camLoc and ctx.camFwd) then return nil end
    local best, bestDot = nil, nil
    for _, rec in ipairs(S.gang) do
        local ch = rec.char
        if ch and rec.phase ~= "leaving" and isLive(ch, rec.charName) then
            local l = locOf(ch)
            if l and dist(l, ctx.playerLoc) <= CONFIG.DismissAimRadius then
                local dx, dy, dz = l.X - ctx.camLoc.X, l.Y - ctx.camLoc.Y,
                                   (l.Z + 50) - ctx.camLoc.Z
                local len = math.sqrt(dx * dx + dy * dy + dz * dz)
                if len > 1 then
                    local dot = (dx * ctx.camFwd.X + dy * ctx.camFwd.Y + dz * ctx.camFwd.Z) / len
                    if dot > CONFIG.DismissAimDot and (not bestDot or dot > bestDot) then
                        best, bestDot = rec, dot
                    end
                end
            end
        end
    end
    return best
end

local function moduleCharNearby(ctx)
    local gs, world = GS.GetGameplayStatics(), GS.GetWorld()
    if not (valid(gs) and valid(world)) then return nil end
    local out = {}
    local ok = pcall(function() gs:GetAllActorsWithTag(world, FName(CONFIG.MemberTag), out) end)
    if not ok then return nil end
    local best, bestD = nil, nil
    for _, a in ipairs(outActors(out)) do
        if not inGang(a) then
            local isModule = false
            pcall(function() isModule = a:ActorHasTag(FName(CONFIG.ActorTag)) == true end)
            if isModule and charAlive(a) and controllerOf(a) then
                local l = locOf(a)
                if l then
                    local d = dist(l, ctx.playerLoc)
                    if d <= CONFIG.RecruitRadius and (not bestD or d < bestD) then
                        best, bestD = a, d
                    end
                end
            end
        end
    end
    return best
end

local function worldCandidateNearby(ctx)
    local list = liveNPCs(true)          -- tecla R é rara: varredura fresca, filtro antes da posição
    local best, bestD = nil, nil
    for _, a in ipairs(list) do
        if not sameObj(a, ctx.player) and not inGang(a) and not seatedInVehicle(a) then
            local cn = classNameOf(a)
            if classMatchesAny(cn, CONFIG.RecruitClassInclude) and not classNameExcluded(cn)
                and not hasMissionishTag(a) then
                local l = locOf(a)
                if l then
                    local d = dist(l, ctx.playerLoc)
                    if d <= CONFIG.RecruitRadius then
                        local ctrl = controllerOf(a)
                        if ctrl and charAlive(a) then
                            local att = attitudeToPlayer(ctrl, ctx.player)
                            if att ~= nil and att ~= CONFIG.HostileAttitude
                                and (not bestD or d < bestD) then
                                best, bestD = a, d
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local function recruitExisting(a)
    if gangSize() >= CONFIG.MaxGang then return false end
    local rec = {
        module = true, world = false,
        char = a, charName = nameOf(a),
        displayName = pickGangName(),
        role = "Mafioso",
        phase = "active",
        origSpeed = maxWalkSpeedOf(a),     -- membro do módulo é destruído; não restauramos
    }
    addTag(a, CONFIG.MemberTag)
    liveAdd(a)
    S.gang[#S.gang + 1] = rec
    setupMember(rec)
    local nm = rec.displayName
    local n = gangSize()
    toast(string.format(T("%s entrou na gangue (%d/%d)", "%s joined the gang (%d/%d)"),
        memberLabel(rec), n, CONFIG.MaxGang), "success")
    emit("ally_recruited", { name = nm })
    S.stats.recruited = (S.stats.recruited or 0) + 1
    log("recrutado (módulo): " .. tostring(nm))
    return true
end

local function recruitWorld(a)
    if gangSize() >= CONFIG.MaxGang then return false end
    local rec = {
        module = false, world = true,
        char = a, charName = nameOf(a),
        displayName = pickGangName(),
        role = roleOfDefinition(a),          -- pela definição, não pela classe-base
        phase = "active",
        origFaction = originalFactionOf(a),  -- restaurada ao dispensar/desligar
        origSpeed = maxWalkSpeedOf(a),
        origTeam = readTeamOf(controllerOf(a)), -- lido ANTES de mudar; nil = não mexer no time
    }
    local ad = addrOf(a)
    if ad then S.nativeDefended[ad] = nil end   -- agora é da gangue: não restaurar facção
    addTag(a, CONFIG.MemberTag)
    liveAdd(a)
    S.gang[#S.gang + 1] = rec
    setupMember(rec)
    local nm = rec.displayName
    local n = gangSize()
    toast(string.format(T("%s entrou na gangue (%d/%d)", "%s joined the gang (%d/%d)"),
        memberLabel(rec), n, CONFIG.MaxGang), "success")
    emit("ally_recruited", { name = nm })
    S.stats.recruited = (S.stats.recruited or 0) + 1
    log("recrutado (mundo): " .. tostring(nm))
    return true
end

local function CallGang()
    local ctx = playerContext()
    if not ctx then return false, "sem jogador" end
    if gamePaused() or menuOpen() or playerBlocked(ctx.pc) then
        return false, "pausado/menu/input bloqueado"
    end
    if not S.enabled then return false, "desligado" end
    if not modeAllowed() then return false, "modo inativo" end
    if not playerAlive(ctx.player) then return false, "jogador morto" end
    local missing = CONFIG.MaxGang - gangSize()
    if missing <= 0 then
        toast(string.format(T("Gangue completa (%d/%d)", "Gang is full (%d/%d)"), CONFIG.MaxGang, CONFIG.MaxGang))
        return false, "cheia"
    end
    if (S.callPending or 0) <= 0 then S.nextCallAt = 0 end
    S.callPending = math.max(S.callPending or 0, missing)
    S.callFail = 0
    toast(T("Gangue a caminho", "Gang on the way"), "info")
    emit("gang_called", { count = missing })
    log("gangue chamada: " .. missing .. " membro(s)")
    return true, missing
end

-- R: só recruta quem está por perto; nunca chama a gangue nem dispensa ninguém.
local function recruitKey()
    if _G.MAFIAALLIES_TEST_MODE then return false end
    local ctx = playerContext()
    if not ctx then return false end
    if gamePaused() or menuOpen() or playerBlocked(ctx.pc) or not playerAlive(ctx.player) then
        return false
    end
    if not S.enabled then return false end
    if not modeAllowed() then return false end
    if #S.gang > 0 then pcall(refreshLive) end
    if gangSize() >= CONFIG.MaxGang then
        toast(string.format(T("Gangue completa (%d/%d)", "Gang is full (%d/%d)"), CONFIG.MaxGang, CONFIG.MaxGang))
        return false
    end
    local a = moduleCharNearby(ctx)
    if a and recruitExisting(a) then return true end
    if CONFIG.WorldRecruit then
        local w = worldCandidateNearby(ctx)
        if w and recruitWorld(w) then return true end
    end
    toast(T("Ninguém para recrutar aqui: chegue perto de um mafioso e aperte R",
        "No one to recruit here: get close to a mafioso and press R"), "info")
    return false
end

-- X: dispensa só o aliado na mira; sem alvo, não faz nada além do aviso.
local function dismissKey()
    if _G.MAFIAALLIES_TEST_MODE then return false end
    local ctx = playerContext()
    if not ctx then return false end
    if gamePaused() or menuOpen() or playerBlocked(ctx.pc) or not playerAlive(ctx.player) then
        return false
    end
    if not S.enabled then return false end
    if not modeAllowed() then return false end
    local t = now()
    if #S.gang > 0 then pcall(refreshLive) end
    local aimed = aimedGangMember(ctx)
    if aimed then
        dismissMember(aimed, ctx, t)
        return true
    end
    toast(T("Mire num aliado para dispensar (X)", "Aim at an ally to dismiss them (X)"), "info")
    return false
end

-- H: reúne a gangue (decisão do usuário 2026-11-28). Não cria ninguém: quem já foi recrutado e
-- está a mais de RegroupMinDistance reaparece ATRÁS do jogador (ou do carro parado), pelos
-- mesmos pontos do catch-up (teleportCandidates/teleportBeside, fora da frente e da vista
-- quando possível), e vem correndo pelo follow. Sentado/embarcando/saindo não é mexido.
local function RegroupGang()
    local ctx = playerContext()
    if not ctx then return false, "sem jogador" end
    if gamePaused() or menuOpen() or playerBlocked(ctx.pc) then
        return false, "pausado/menu/input bloqueado"
    end
    if not S.enabled then return false, "desligado" end
    if not modeAllowed() then return false, "modo inativo" end
    if not playerAlive(ctx.player) then return false, "jogador morto" end
    if #S.gang > 0 then pcall(refreshLive) end
    if gangSize() <= 0 then
        toast(T("Gangue vazia: chegue perto de um mafioso e aperte R",
            "Gang is empty: get close to a mafioso and press R"), "info")
        return false, "vazia"
    end
    local pv = S.playerVehicle
    if pv and alive(pv) then
        local sp = vehicleSpeed(pv)
        if not (sp and sp < CONFIG.VehicleMaxSpeed) then
            toast(T("Pare o carro para reunir a gangue", "Stop the car to regroup the gang"), "info")
            return false, "carro andando"
        end
    else
        pv = nil
    end
    -- Âncora: o carro parado ou o próprio jogador (a direção "atrás" vem do ator).
    local anchor = pv or ctx.player
    local target = pv and locOf(pv) or ctx.playerLoc
    if not target then return false, "sem posição" end
    local moved, near = 0, 0
    for _, rec in ipairs(S.gang) do
        local ph = rec.phase
        local ch = rec.char
        if (ph == "active" or ph == "joining") and ch and isLive(ch, rec.charName) and charAlive(ch) then
            local l = locOf(ch)
            if l and dist(l, target) > CONFIG.RegroupMinDistance then
                if teleportBeside(rec, ctx, target, anchor) then
                    moved = moved + 1
                    rec.phase = "active"
                    rec.farSince = nil
                    rec.stopped = false
                    rec.lastOrderAt = nil
                    rec.stuckAt, rec.stuckDist = nil, nil
                    S.stats.teleports = (S.stats.teleports or 0) + 1
                end
            else
                near = near + 1
            end
        end
    end
    if moved > 0 then
        toast(string.format(T("Gangue reunida (%d)", "Gang regrouped (%d)"), moved), "success")
        log("H: " .. moved .. " aliado(s) reunido(s) atrás do jogador")
        emit("gang_called", { count = moved })
        return true, moved
    end
    if near > 0 then
        toast(T("A gangue já está por perto", "The gang is already nearby"), "info")
        return false, "perto"
    end
    toast(T("Não deu para reunir agora (sem lugar livre atrás de você)",
        "Can't regroup now (no free spot behind you)"), "info")
    return false, "sem ponto"
end

local function callKey()
    local ok = RegroupGang()
    return ok
end

local function RecruitNearest()
    local ctx = playerContext()
    if not ctx then return false, "sem jogador" end
    if gamePaused() or menuOpen() or playerBlocked(ctx.pc) or not playerAlive(ctx.player) then
        return false, "pausado/menu/input bloqueado"
    end
    if not S.enabled then return false, "desligado" end
    if not modeAllowed() then return false, "modo inativo" end
    if gangSize() >= CONFIG.MaxGang then return false, "cheia" end
    if #S.gang > 0 then pcall(refreshLive) end
    local a = moduleCharNearby(ctx)
    if a and recruitExisting(a) then return true, "membro do módulo" end
    if CONFIG.WorldRecruit then
        local w = worldCandidateNearby(ctx)
        if w and recruitWorld(w) then return true, "NPC do mundo" end
    end
    return false, "nenhum candidato em 4,5 m"
end

local function DismissAll()
    clearAll("api")
    return true
end

local function Status()
    local names = {}
    local seated, boarding = 0, 0
    local escortRidersNow = 0
    for _, rec in ipairs(S.gang) do
        names[#names + 1] = rec.displayName or rec.charName or "?"
        if rec.phase == "seated" then seated = seated + 1 end
        if rec.phase == "boarding" then boarding = boarding + 1 end
        if rec.escort then escortRidersNow = escortRidersNow + 1 end
    end
    local classes = 0
    for _ in pairs(S.bpClassCache or {}) do classes = classes + 1 end
    return {
        enabled = S.enabled == true,
        active = S.active == true,
        mode = S.modeName,
        gang = gangSize(),
        max = CONFIG.MaxGang,
        names = names,
        stance = CONFIG.Stance,
        spawn = S.stats.spawned or 0,
        recruited = S.stats.recruited or 0,
        dismissed = S.stats.dismissed or 0,
        died = S.stats.died or 0,
        engaged = S.stats.engaged or 0,
        native = S.stats.native or 0,
        teleports = S.stats.teleports or 0,
        seatedTotal = S.stats.seated or 0,
        seatedNow = seated,
        boardingNow = boarding,
        orders = S.stats.orders or 0,
        classes = classes,
        pendingCalls = S.callPending or 0,
        lastSpawnReason = S.lastSpawnReason,
        lastError = S.lastError,
        persistence = S.persistCount,
        spawnerSource = S.lastSpawnerSource,
        hud = CONFIG.Hud == true,
        hudReady = (type(S.hud) == "table" and valid(S.hud.widget) == true),
        stim = S.stats.stim or 0,
        team = S.playerTeam ~= nil,
        lastEngage = S.lastEngageDiag,
        escort = S.escort and S.escort.phase or nil,
        escortCar = CONFIG.EscortCar == true,
        escortRiders = escortRidersNow,
        escortRetired = #(S.escortRetired or {}),
        escortReason = S.escortReason,
        escortsTotal = S.stats.escorts or 0,
        escortRepositions = S.stats.escortRepositions or 0,
    }
end

---------------------------------------------------------------------------
-- API pública (_G.MafiaAllies)
---------------------------------------------------------------------------
_G.MafiaAllies = {
    State = S,
    Config = CONFIG,
    Tick = function() return safeTick() end,
    Status = Status,
    CallGang = CallGang,
    RecruitNearest = RecruitNearest,
    DismissAll = DismissAll,
    SetEnabled = setEnabled,
    SetMissions = setMissions,
    SetStance = setStance,
    onKey = recruitKey,
    DismissAimed = dismissKey,
    Shutdown = function()
        S.enabled = false
        S.active = false
        pcall(clearAll, "shutdown")
        pcall(unpinAll)
        pcall(hudDestroy)
        S.pendingThreats = {}
        S.callPending = 0
        log("shutdown")
    end,
}

---------------------------------------------------------------------------
-- Barramento MFR: só "shots_fired" interessa (o callback não toca UObject).
---------------------------------------------------------------------------
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("shots_fired", "MafiaAllies", function(data)
            pcall(onShotFired, data)
        end)
    end
end

---------------------------------------------------------------------------
-- Menu F12
---------------------------------------------------------------------------
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not _G.MAFIAALLIES_TEST_MODE and not S.menuRegistered then
        S.menuRegistered = true
        local function boolOpt(id, name, getter, setter)
            return {
                id = id, name = name, kind = "bool",
                get = function() return getter() == true end,
                set = function(v) setter(v == true) end,
            }
        end
        bus.registerModule({
            id = CONFIG.ModuleId,
            name = T("Aliados (gangue)", "Allies (gang)"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "missions", name = T("Em missões", "During missions"), kind = "bool",
                    get = function() return CONFIG.ActiveInMissions == true end,
                    set = function(v) setMissions(v == true) end,
                },
                {
                    id = "stance", name = T("Postura", "Stance"), kind = "choice",
                    values = { "defensiva", "agressiva" },
                    labels = { defensiva = stanceLabel("defensiva"), agressiva = stanceLabel("agressiva") },
                    get = function() return CONFIG.Stance end,
                    set = function(v) setStance(v) end,
                },
                boolOpt("auto_defend", T("Defender o jogador", "Defend the player"),
                    function() return CONFIG.AutoDefend end, setAutoDefend),
                boolOpt("native_defend", T("Defesa dos NPCs nativos", "Native NPC defense"),
                    function() return CONFIG.NativeDefend end, setNativeDefend),
                boolOpt("vehicle", T("Entrar no carro do jogador", "Ride in the player's car"),
                    function() return CONFIG.Vehicle end, setVehicle),
                boolOpt("escort_car", T("Carro de escolta", "Escort car"),
                    function() return CONFIG.EscortCar end, setEscortCar),
                boolOpt("toughness", T("Aliados resistentes", "Tougher allies"),
                    function() return CONFIG.Toughness end,
                    function(v) CONFIG.Toughness = v == true end),
                boolOpt("catch_up", T("Alcançar o jogador (teleporte)", "Catch up to the player (teleport)"),
                    function() return CONFIG.CatchUp end, setCatchUp),
                boolOpt("world_recruit", T("Recrutar NPCs do mundo", "Recruit world NPCs"),
                    function() return CONFIG.WorldRecruit end, setWorldRecruit),
                boolOpt("hud", T("Indicador da gangue (HUD)", "Gang indicator (HUD)"),
                    function() return CONFIG.Hud end, setHud),
                boolOpt("force_faction", T("Forçar facção dos aliados nativos", "Force native allies' faction"),
                    function() return CONFIG.ForceNativeFaction end, setForceFaction),
                boolOpt("logs", T("Logs de depuração", "Debug logs"),
                    function() return CONFIG.Logs end, setLogs),
            },
        })
    end
end

---------------------------------------------------------------------------
-- Teclas R (recrutar), H (chamar) e X (dispensar). Uma vez por estado Lua;
-- a recarga só troca a implementação pela tabela de despacho.
---------------------------------------------------------------------------
_G.MAFIAALLIES_DISPATCH = {
    key = function()
        local ok, err = pcall(recruitKey)
        if not ok then
            S.lastError = tostring(err)
            log("ERRO na tecla R: " .. tostring(err))
        end
    end,
    call = function()
        local ok, err = pcall(callKey)
        if not ok then
            S.lastError = tostring(err)
            log("ERRO na tecla H: " .. tostring(err))
        end
    end,
    dismiss = function()
        local ok, err = pcall(dismissKey)
        if not ok then
            S.lastError = tostring(err)
            log("ERRO na tecla X: " .. tostring(err))
        end
    end,
}

if not _G.MAFIAALLIES_TEST_MODE then
    local function bindKey(key, field)
        RegisterKeyBind(key, function()
            ExecuteInGameThread(function()
                local d = rawget(_G, "MAFIAALLIES_DISPATCH")
                if type(d) == "table" and type(d[field]) == "function" then pcall(d[field]) end
            end)
        end)
    end
    if not rawget(_G, "MAFIAALLIES_keysRegistered") then
        _G.MAFIAALLIES_keysRegistered = true
        bindKey(Key.R, "key")
    end
    -- V2: H e X entram numa recarga sem duplicar o R que já estava registrado.
    if not rawget(_G, "MAFIAALLIES_keysRegisteredV2") then
        _G.MAFIAALLIES_keysRegisteredV2 = true
        bindKey(Key.H, "call")
        bindKey(Key.X, "dismiss")
    end
end

---------------------------------------------------------------------------
-- Loop próprio com cancelamento por geração (recarga por dofile cancela o antigo)
---------------------------------------------------------------------------
if not _G.MAFIAALLIES_TEST_MODE then
    if _G.MAFIAALLIES_loop then pcall(CancelDelayedAction, _G.MAFIAALLIES_loop) end
    local gen = {}
    _G.MAFIAALLIES_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.MAFIAALLIES_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MAFIAALLIES_loop = handle
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; R recruta, H reúne, X dispensa; menu F12)"
    .. (_G.MAFIAALLIES_TEST_MODE and " (modo de teste: sem loop/menu/tecla)" or ""))

