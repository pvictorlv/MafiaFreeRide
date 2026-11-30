-- GERADO por scripts/build-freeride.ps1 a partir de mods/lua/MafiaAmbient/Scripts/main.lua. Não editar.
-- MafiaAmbient: NPCs de cenário (puppets/crowd) como gente de verdade.
--
-- PROBLEMA VERIFICADO AO VIVO (mercado de San Celeste): os NPCs ambientes que não são
-- NeroCivilianCharacter são BP_PuppetMale_C / BP_PuppetFemale_C (base
-- /Script/Nero.NeroPuppetCharacter e, acima dela, /Script/H13CapsuleChar.H13PuppetCharacterBase;
-- H13CrowdCharacterBase herda da mesma base). Eles têm bCanBeDamaged=true, mas NÃO têm health
-- component, NÃO têm ragdoll e NÃO têm controller: ficam presos a WISOs (BP_WISOPuppetsStandTalkingDuo_C,
-- BP_WISOPuppetStandSmoke_C, BP_WISOPuppetSideLeanWall_C, BP_WISOPuppetStandBrowseWaresTable_NoEntry_C)
-- e o jogo não aplica dano neles. O MCC só varre NeroCivilianCharacter, então nunca os vê.
--
-- SOLUÇÃO: promoção. O puppet é escondido (continua existindo, preso ao WISO, para poder voltar
-- depois) e um NeroCivilianCharacter de verdade é spawnado no mesmo ponto por um
-- BP_Spawner_Char_Civ_* do jogo. A partir daí a IA, o dano e o ragdoll são nativos; o MCC_API
-- (carregado antes deste módulo no bundle) recebe killCivilian/fleeFrom no civil promovido.
-- Para "sair para andar", o civil promovido anda (MoveToLocation no navmesh; sem navmesh, um
-- fallback direto por SetActorLocation em passos) e, depois, é destruído e o puppet reaparece
-- no mesmo lugar/rotação. No caminho normal de walker/fuga o WISO do puppet NÃO é tocado:
-- mantê-lo como participante escondido é o que permite reaparecer sem re-provider. Quando uma
-- falha terminal destrói o puppet escondido (morte, civil morto/sumido, desligar, restoreAll),
-- destroyPuppetClean libera o WISO e para a animação ANTES de destruir o ator.
--
-- Decisões de segurança:
--  * nada de memória crua, FindAllOf/FindFirstOf ou struct complexo montado à mão; atores vêm de
--    GetAllActorsOfClass e todo acesso a UObject passa por valid/alive + pcall;
--  * o puppet só é escondido DEPOIS que o civil promovido existe, é NeroCivilianCharacter e tem
--    NPCSpawnDefinition válida (o isAmbientCivilian do MCC recusa antes disso e não cacheia);
--  * se o spawn/definição falhar, o puppet não é escondido: para tiro/fuga cai no fallback estreito
--    (libera o WISO, toca animação de morte ou some), nunca deixa o puppet imortal;
--  * orçamentos: 1 morte por evento de tiro, 1-2 fugas por tiro, max_active e cooldowns por puppet,
--    para não transformar fogo cruzado em uma varredura/promoção por projétil;
--  * cinemática/missão: só age com jogador válido e _G.MCC.active == true; quando MCC.mode existe,
--    exige "freeride" (o MCC fica ativo em missões). WISO com path de asset contendo
--    challenge/mission/story/cine/quest/main é recusado; se o puppet tem tag/attach de WISO mas o
--    ator não pode ser lido, também recusa (falha fechada). Classes com "Cinematic", tags de
--    cinemática e puppets com controller (missão/roteiro) nunca entram.
--
-- API de diagnóstico: _G.MafiaAmbient = { CONFIG, State, census(), promoteNearest(kind),
-- restoreAll(), promotionCiv(path), findAimedPuppetForView(cam, fwd) (alias testShotView), stats }.
-- kind = "walker" | "death" | "flee".
-- Menu F12 (MFR.registerModule): liga/desliga, reagir a tiros/ameaça, sair para andar, logs.

local TAG = "[MafiaAmbient] "
local MODULE_ID = "ambient"
local STATE_VERSION = 1

local function log(msg)
    print(TAG .. tostring(msg) .. "\n")
end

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

---------------------------------------------------------------------------
-- Configuração (nada de número de gameplay espalhado pelo código)
---------------------------------------------------------------------------
local CONFIG = {
    ModuleId = MODULE_ID,
    StartEnabled = true,

    -- Ritmo. O tick de 500 ms é o mesmo dos outros módulos; a varredura de puppets é mais cara
    -- (GetAllActorsOfClass) e roda a cada 3 s, nunca a cada tick. Enquanto há promoção ativa, a
    -- lista de civis é renovada a cada 1 s para nunca tocar referência antiga de ator.
    UpdateIntervalMs = 500,
    PuppetRefreshSec = 3,
    LiveRefreshSec = 1,
    CivMissingGraceSec = 3,            -- s: sumiu do mundo há quanto tempo vira "morto/despawnado"

    -- Opções do F12.
    React = true,                       -- reagir a tiros e a arma apontada
    Walkers = true,                     -- "sair para andar" (rework para não ficar plantado)
    Logs = false,                       -- log de cada promoção/fallback

    -- Classes.
    PuppetClass = "/Script/H13CapsuleChar.H13PuppetCharacterBase",
    CharacterClass = "/Script/Engine.Character",
    CivClass = "/Script/Nero.NeroCivilianCharacter",
    NpcClass = "/Script/Nero.NeroNPCCharacter",
    CharacterChainName = "H13PuppetCharacterBase",
    CivChainName = "NeroCivilianCharacter",
    NpcChainName = "NeroNPCCharacter",
    WiClass = "/Script/H13WorldInteractions.H13BaseAnimSequenceWiActor",
    WiLibClass = "/Script/H13WorldInteractions.H13WorldInteractionBlueprintFunctionLibrary",
    WisoTag = "WorldInteraction.Character.InWorldInteraction",

    -- Admissão de puppet: GENÉRICA por cadeia de classe, não allowlist. Verificado nos BPs ao
    -- vivo (GetSuperStruct): BP_PuppetMale/Female/Child > BP_PuppetBase_C > NeroPuppetCharacter >
    -- H13PuppetCharacterBase; BP_AdvancedPuppetMale > BP_AdvancedPuppetBase_C > idem;
    -- BP_CrowdCharacter > H13CrowdCharacterBase > H13PuppetCharacterBase. A allowlist antiga
    -- listava só Male/Female/Advanced e deixava PuppetChild e Crowd inertes em todo o mapa.
    -- A cadeia é a admissão; quem NÃO é ambiente é excluído pelas regras abaixo:
    --   NeroCivilianCharacter (MCC), NeroNPCCharacter (vida/IA nativa), cinemática,
    --   controller (puppet de missão/roteiro), def protegida e WISO de missão/desafio.
    -- H13DeadNPCCharacter nem entra na varredura (não é H13PuppetCharacterBase).
    -- O filtro por definição é proteção extra caso alguma subclasse BP exponha NPCSpawnDefinition.
    AmbientPuppetDefDirs = {
        "/SpawnerDefinitions/Puppets/Civilian/",
        "/SpawnerDefinitions/Puppets/Generic/",
        -- Crowd NÃO entra: o puppet nativo não expõe NPCSpawnDefinition e a allowlist de classe
        -- é a admissão efetiva; admitir Crowd por definição seria uma contradição (multidão de
        -- missão não é distinguível). Para cobrir crowd, adicione a classe à allowlist ao vivo.
    },
    AmbientPuppetDefNames = {
        DA_Spawner_Char_Puppet_Male = true,
        DA_Spawner_Char_Puppet_Female = true,
    },
    ProtectedPuppetDefDirs = {
        "/SpawnerDefinitions/Main/",
        "/SpawnerDefinitions/Puppets/Main/",
        "/SpawnerDefinitions/Puppets/Guarda/",
        "/SpawnerDefinitions/Puppets/Galante/",
        "/SpawnerDefinitions/Puppets/Gamblers/",
        "/SpawnerDefinitions/Puppets/Clergy/",
    },

    -- Spawners do jogo. O feminino foi verificado ao vivo em 27/11/2026 (gera
    -- BP_CivilianFemale_C + BP_CivilianController_C + DA_Spawner_Char_Civ_Female_01, ambiental).
    -- O masculino é o Townsfolk Regular Male do MafiaPedestrians. Escolhe pelo nome da classe do
    -- puppet ("Female" -> feminino), com queda para o masculino se o asset não carregar.
    SpawnerMale = "/Game/Nero/Core/Spawners/Characters/Civilian/Townsfolk/BP_Spawner_Char_Civ_Townsfolk_Regular_Male.BP_Spawner_Char_Civ_Townsfolk_Regular_Male_C",
    SpawnerFemale = "/Game/Nero/Core/Spawners/Characters/Civilian/BP_Spawner_Char_Civ_Female_01.BP_Spawner_Char_Civ_Female_01_C",

    -- Pré-checagem da definição do civil promovido com as mesmas regras do isAmbientCivilian do
    -- MCC (evita esconder o puppet para um civil que o MCC vai recusar). Os spawners verificados
    -- passam; listas em minúsculas para busca por substring.
    MccCivDefPrefix = "DA_Spawner_Char_Civ_",
    MccCivDefRequireDir = "/SpawnerDefinitions/Civilian/",
    MccCivDefExcludeDirs = {
        "/SpawnerDefinitions/Main/",
        "/Civilian/Guarda/",
        "/Civilian/MafiosiGuards/",
        "/Civilian/Spadaro/",
        "/Civilian/Torrisi/",
        "/Civilian/Galante/",
    },
    MccCivDefExcludeNames = { "nopanic", "noreact", "_ch0", "_ch1", "mission", "story", "cine" },

    -- Correção de altura (validada ao vivo): o spawner trata a loc como ponto no chão e o ator
    -- puppet está no centro da cápsula. Sem subtrair a meia-altura o civil nasce ~90 cm alto.
    DefaultCapsuleHalfHeight = 88,
    SpawnZOffset = 0,
    -- Antes de spawnar, projeta o ponto no navmesh (WISO em balcão/cerca pode não ter navmesh).
    -- Só aceita se a projeção estiver a <= SpawnNavSnapMax do ponto bruto; senão usa o bruto.
    SpawnNavExtent = { X = 400, Y = 400, Z = 400 },
    SpawnNavSnapMax = 300,

    -- Timeouts da promoção. O NPCSpawnDefinition pode demorar a existir depois que a instância
    -- aparece; o MCC recusa o civil sem ela. 6 s é margem para o primeiro spawn após reload/
    -- streaming (no mercado os spawns reais são 0,2-0,6 s); depois disso, fallback/revert.
    SpawnTimeoutMs = 6000,
    DefTimeoutMs = 6000,
    ActionRetryMs = 300,
    MaxActionTries = 5,
    ActionTimeoutSec = 5,              -- teto próprio da ação MCC (não é cortado pelo timeout da def)
    -- Teto de promoções simultâneas. 14 cobre a multidão visível de um tiro (o mercado tem ~70
    -- puppets no total, mas o pânico é limitado pelo raio e pela fila), sem custo por tick alto:
    -- cada promoção é uma entrada em advancePromotions a cada 500 ms.
    MaxActive = 14,

    -- Reação a tiro do jogador. O raio é o da câmera; o alvo é o MENOR perpendicular ao raio
    -- (não a menor distância). O teto fixo de 150 cm vale para perto; longe, o cone de 2,5 graus
    -- cresce com a distância (a 20 m = 262 cm, a 40 m = 524 cm) — antes um alvo a 40 m com mira
    -- ligeiramente fora do centro ficava sem reação. Exige estar na frente e, quando o trace
    -- existe, LOS para torso, cabeça ou centro da cápsula (cobre puppet sentado/agachado).
    ShotRange = 10000,
    ShotPerpMax = 150,
    ShotConeDeg = 4,                   -- cone de mira: 150 cm perto; cresce com a distância
    ShotPerpFarMax = 400,              -- teto do cone longe (não vira um "aimbot" de 100 m)
    ShotCivTieCm = 300,
    ShotCivFrontEpsilon = 10,          -- cm: civil real só suprime se estiver à frente do puppet
    ShotReactCooldownSec = 0.75,
    ShotEventMaxAgeSec = 2,
    ShotPuppetCooldownSec = 10,

    -- Arma apontada (ameaça). Cone de 12 graus, alcance 25 m; com LOS indisponível aperta para
    -- 8 graus (o fallback que o probe ao vivo indicou: LineOfSightTo do controller deu ERR).
    AimRange = 2500,
    AimConeDeg = 12,
    AimConeDegNoLos = 8,
    AimGlobalCooldownSec = 2,
    AimPuppetCooldownSec = 8,
    -- Arma apenas sacada, sem mirar (o jogo só põe Character.Aiming quando a mira está ativa).
    -- O puppet em WISO com o jogador armado a 2 m não pode continuar plantado. Raio curto,
    -- cone largo e o mesmo cooldown por puppet.
    WeaponOutReact = true,
    WeaponOutRange = 700,
    WeaponOutConeDeg = 25,
    -- O puppet só toma medo da arma se estiver VENDO o jogador: a frente dele precisa apontar
    -- para o jogador dentro deste meio-ângulo (150° total). De costas não reage à arma; o
    -- pânico de TIRO continua valendo para todos (ele ouve o disparo).
    NpcFovDeg = 75,
    -- Arma apontada para um grupo: além do alvo, os puppets num raio curto também se assustam.
    AimGroupRadius = 800,
    AimGroupMax = 3,

    -- Pânico ao redor do tiro/alvo. O raio é em volta do IMPACTO (ou do alvo mirado); o tiro em
    -- si é o gatilho. O evento entrega no máximo PanicStartPerShot promoções imediatas e enfileira
    -- o resto (até PanicMaxPerShot) para os ticks seguintes; a fila é o que faz "a multidão toda
    -- reagir" sem 30 spawns no mesmo frame.
    PanicRadius = 3500,
    PanicMaxPerShot = 30,              -- orçamento total por evento (imediatas + fila)
    PanicStartPerShot = 2,             -- promoções imediatas por evento (o resto vai para a fila)
    PanicPerTick = 2,                  -- promoções drenadas por tick de 500 ms
    PanicQueueMax = 32,                -- teto global da fila (novos eventos entram por prioridade)
    PanicQueueTtlSec = 12,             -- item expira (e reage pelo fallback) se não houver vaga
    PanicReserveSlots = 1,             -- vaga que o pânico deixa livre para o alvo mirado
    PanicGlobalCooldownSec = 0.8,
    PanicMaxDistanceFromPlayer = 10000,
    PanicPuppetCooldownSec = 8,

    -- Fallback de susto (fila cheia/expirada, criança sem spawner): esconde o puppet por alguns
    -- segundos e o devolve no mesmo WISO. Diferente do fallback terminal de fuga, NÃO destrói o
    -- NPC — uma multidão grande não pode despovoar o mercado para sempre.
    ScareHideSec = 5,
    ScareCooldownSec = 20,

    -- Classes que não podem ser promovidas: o spawner civil não tem versão infantil, então
    -- puppet criança foge pelo susto (esconde e volta) e morre pelo fallback de morte, em vez de
    -- virar um adulto no lugar.
    ChildFallback = true,

    -- "Sair para andar". A cada 60-180 s, com 10 s de calma desde o último tiro, escolhe 1 puppet
    -- entre 25 e 60 m que não esteja à vista (atrás do jogador, ângulo > 90 graus, ou LOS
    -- bloqueado). O civil real anda com a IA nativa. Depois de 120-240 s (ou longe/fora de vista
    -- e vivo), o civil é destruído e o puppet reaparece no mesmo lugar.
    -- 2026-11-29: era 12 m / 35 graus; o usuário via vendedores do mercado sumirem perto dele
    -- (35 graus é menos que o campo de visão da câmera: um NPC ao lado contava como "fora de
    -- vista"). O mesmo ângulo vale para a volta do puppet e para sumir com o civil.
    WalkerIntervalMin = 60,
    WalkerIntervalMax = 180,
    WalkerCombatQuietSec = 10,
    WalkerMinDist = 2500,
    WalkerMaxDist = 6000,
    WalkerViewDeg = 90,
    WalkerLifeMin = 120,
    WalkerLifeMax = 240,
    WalkerEarlyRestoreSec = 60,
    WalkerRestoreDistance = 8000,
    WalkerRestoreSafeDist = 4000,
    WalkerRestoreRetrySec = 10,
    WalkerPuppetCooldownSec = 90,
    MaxWalkers = 2,

    -- Driver de pernas do walker. O civil recém-spawnado não anda sozinho: a cada
    -- WalkerLegSec ordenamos um destino curto em volta do ponto do WISO (walkerHome), projetado
    -- no navmesh. O MCC também precisa suspender o congelamento de civis por distância
    -- (H13.CivFreeze.IgnoreDist), senão um civil fora de vista não ticka e a ordem não roda.
    WalkerLegSec = 8,
    WalkLegMin = 600,
    WalkLegMax = 1400,
    WalkLegAcceptRadius = 60,
    WalkLegAttempts = 4,
    WalkerNavExtent = { X = 500, Y = 500, Z = 1000 },
    WalkerNavSnapMax = 300,
    WalkerFreezeExtraSec = 30,

    -- Fuga (ameaça/pânico). O civil promovido corre; depois some e o puppet reaparece, a menos
    -- que o civil tenha morrido (aí o corpo fica para o MCC e o puppet é destruído).
    FleeLifeSec = 45,
    FleeRestoreSafeDist = 4000,
    RestoreCooldownSec = 20,

    -- Verificação/driver da fuga. O MCC pode devolver true em fleeFrom e só agendar retries; sem
    -- uma perna aceita o civil fica parado (o WISO pode estar fora do navmesh). Após FleeCheckSec,
    -- se o civil não está fugindo OU andou menos de FleeMoveMinCm, o módulo assume o movimento.
    FleeCheckSec = 1.2,
    FleeMoveMinCm = 80,
    FleeFreezeExtraSec = 10,
    FleeLegSec = 2.2,
    FleeLegMin = 700,
    FleeLegMax = 1400,
    FleeJitterDeg = 35,
    FleeNavExtent = { X = 400, Y = 400, Z = 400 },
    FleeNavSnapMax = 400,
    FleeTeleportMin = 50,              -- cm (3D) fora do navmesh para teleportar uma única vez
    FleeMccMovingCmS = 50,             -- cm/s: com isFleeing true e velocidade acima, o MCC assumiu

    -- Fallback de movimento SEM navmesh (WISOs em balcão/cerca onde MoveToLocation retorna 0).
    -- O tick do módulo move o ator em passos com K2_SetActorLocation (teleport, sweep=false),
    -- virando para a direção; para ao chegar. Pode deslizar, mas o NPC não fica plantado.
    DirectMoveStep = 150,              -- cm por tick de 500 ms (~300 cm/s)
    DirectMoveArrive = 100,            -- cm: chegou

    -- WISOs de missão/desafio/cinemática: nunca promover. A checagem usa o path do WISO do
    -- puppet (o MCC fica ativo em missão, então MCC.active não basta). Falha fechada.
    MissionWisoPatterns = { "challenge", "mission", "story", "cine", "quest", "main" },

    -- LOS. Canal 0 = TraceTypeQuery1 (Visibility), o mesmo usado pelo MafiaWorld com
    -- KismetSystemLibrary:LineTraceSingle e FHitResult em tabela Lua (verificado ao vivo).
    LosChannel = 0,
    TorsoOffset = 40,

    -- Fallback de morte do puppet (não existe ragdoll em puppet): WISO liberado, animação de
    -- morte do jogo, colisão desligada e ator escondido/destruído em 1,5 s.
    FallbackDeathMontage = "/Game/Nero/Anims/Game/Male/Shared/Death/AM_male_1h_alert_death_fatal_f_chest.AM_male_1h_alert_death_fatal_f_chest",
    FallbackDeathHideMs = 1500,
    FallbackFleeHideMs = 400,
    WISOSlotExitMode = 5,              -- EH13AnimationSequenceExitMode::Emergency

    -- Tags de cena de missão/cinemática que nunca devem ser tocadas.
    CinematicTags = { ["Character.InCinematic"] = true, ["Character.Cinematic"] = true },
    AimTag = "Character.Aiming",
    WeaponTag = "Character.WeaponUnholstered",
}

---------------------------------------------------------------------------
-- Estado. Reaproveitado entre recargas de dofile: os UObjects promovidos continuam válidos no
-- mesmo estado Lua e não podem ficar escondidos sem registro. Funções não entram no estado.
---------------------------------------------------------------------------
local prevApi = rawget(_G, "MafiaAmbient")
local prevState = type(prevApi) == "table" and type(prevApi.State) == "table" and prevApi.State or nil
local S
if prevState and prevState.version == STATE_VERSION and not _G.MAFIAAMBIENT_TEST_MODE then
    S = prevState
    S.menuRegistered = false
else
    S = {
        version = STATE_VERSION,
        enabled = CONFIG.StartEnabled,
        puppets = {},          -- [caminho] = { actor, path, cooldownUntil, lastSeen }
        promotions = {},       -- [caminho do puppet] = registro da promoção em andamento
        liveCivs = {},         -- [caminho] = ator civil da varredura recente (só enquanto promove)
        liveCivAt = 0,
        liveCivsFailed = false,
        classCache = {},       -- [caminho] = UClass/asset (LoadAsset; /Script nunca é liberado)
        spawnerCache = {},     -- [caminho] = UClass de spawner fixada no RootSet
        spawnerFailAt = {},    -- [caminho] = os.clock() da última falha de LoadAsset
        stats = {
            started = 0, adopted = 0, killed = 0, fled = 0, walked = 0,
            panic = 0, threat = 0, restored = 0, deadCivil = 0,
            fallback = 0, failed = 0, reverted = 0,
        },
        pendingShot = nil,
        lastShotAt = nil,
        lastThreatAt = nil,
        panicQueue = {},       -- [i] = {path, kind, threat, cooldown, at, expiresAt}
        knownPuppetClasses = {}, -- [classe] = true: já logada na admissão genérica
        nextAimAt = 0,
        nextPanicAt = 0,
        nextWalkerAt = nil,
        lastPuppetScanAt = nil,
        lastLiveAt = nil,
        worldAddr = nil,
        worldName = nil,
        menuRegistered = false,
        losWarned = false,
        puppetClassWarned = false,
        femaleWarned = false,
        fleeWarned = false,
        wisoWarned = {},       -- [caminho do puppet] = true: WISO de missão já logado
    }
end
S.puppets = S.puppets or {}
S.panicQueue = S.panicQueue or {}
S.knownPuppetClasses = S.knownPuppetClasses or {}
S.scares = S.scares or {}
S.promotions = S.promotions or {}
S.liveCivs = S.liveCivs or {}
S.liveCivsFailed = S.liveCivsFailed or false
S.wisoWarned = S.wisoWarned or {}
S.stats = S.stats or {}

-- Config lida a cada carga: o config.ini é a fonte da verdade (o menu grava cada mudança).
do
    local bus = rawget(_G, "MFR")
    local function setting(key, default)
        if type(bus) == "table" and type(bus.getSetting) == "function" then
            local ok, v = pcall(bus.getSetting, MODULE_ID, key, default)
            if ok and type(v) == type(default) then return v end
        end
        return default
    end
    S.enabled = setting("enabled", CONFIG.StartEnabled)
    CONFIG.React = setting("react", CONFIG.React)
    CONFIG.Walkers = setting("walkers", CONFIG.Walkers)
    CONFIG.Logs = setting("logs", CONFIG.Logs)
end

local function dbg(msg)
    if CONFIG.Logs or _G.MAFIAAMBIENT_TEST_MODE then log(msg) end
end

---------------------------------------------------------------------------
-- Utilitários (pcall não pega access violation: confira a validade antes de tocar)
---------------------------------------------------------------------------
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- Ator utilizável: válido, não condenado pelo GC e não marcado para destruição. O MCC usa a
-- mesma checagem de Unreachable porque IsValid() pode devolver true para objeto já condenado.
local function alive(a)
    if not valid(a) then return false end
    -- 0x10000000 = RF_INTERNAL_UNREACHABLE (literal: as constantes de flags são declaradas
    -- mais abaixo, e um upvalue local não existiria neste ponto do chunk).
    local okU, unreach = pcall(function() return a:HasAnyInternalFlags(0x10000000) end)
    if not okU or unreach then return false end
    local ok, dying = pcall(function() return a.bActorIsBeingDestroyed end)
    return ok and dying ~= true
end

local function now() return os.clock() end

local function objPath(o)
    local ok, s = pcall(function() return o:GetFullName() end)
    if not ok or type(s) ~= "string" then return nil end
    return (s:gsub("^%S+ ", ""))
end

local function shortName(s)
    return tostring(s or "?"):match("[^.]+$") or tostring(s or "?")
end

local function addrOf(o)
    if o == nil then return nil end
    local ok, a = pcall(function() return o:GetAddress() end)
    return ok and a or nil
end

local function classNameOf(o)
    local ok, n = pcall(function() return o:GetClass():GetFName():ToString() end)
    return ok and n or ""
end

-- Eventos para o MafiaVoice (voz). O payload é só tabela (sem UObject).
local function emitEvent(event, data)
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.emit) == "function" then
        pcall(bus.emit, event, data)
    end
end

local function genderOfActor(a)
    local s = ((objPath(a) or "") .. " " .. (classNameOf(a) or "")):lower()
    if s:find("female", 1, true) or s:find("fem", 1, true) then return "female" end
    return "male"
end

local function locOf(o)
    if not alive(o) then return nil end
    local ok, l = pcall(function() return o:K2_GetActorLocation() end)
    if ok and type(l) == "table" and type(l.X) == "number" then return l end
    return nil
end

local function rotOf(o)
    if not alive(o) then return nil end
    local r = nil
    pcall(function() r = o:K2_GetActorRotation() end)
    if type(r) ~= "table" or type(r.Yaw) ~= "number" then
        pcall(function() r = o:GetActorRotation() end)
    end
    if type(r) == "table" and type(r.Yaw) == "number" then return r end
    return nil
end

local function dist3(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, (a.Z or 0) - (b.Z or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function copyLoc(l)
    if type(l) ~= "table" or type(l.X) ~= "number" or type(l.Y) ~= "number" then return nil end
    return { X = l.X, Y = l.Y, Z = l.Z or 0 }
end

local function destroyActor(o)
    if alive(o) then pcall(function() o:K2_DestroyActor() end) end
end

---------------------------------------------------------------------------
-- Classes (LoadAsset; /Script fica em cache, BP de spawner é fixado no RootSet)
---------------------------------------------------------------------------
local MISSING = {}
local RF_INTERNAL_ROOTSET = 0x40000000
local RF_INTERNAL_UNREACHABLE = 0x10000000
local SPAWNER_FAIL_RETRY_SEC = 30

local function condemned(o)
    local ok, r = pcall(function() return o:HasAnyInternalFlags(RF_INTERNAL_UNREACHABLE) end)
    return (not ok) or r == true
end

local function resolve(path)
    if not path then return nil end
    local c = S.classCache[path]
    if valid(c) and not condemned(c) then return c end
    if MISSING[path] then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if ok and valid(loaded) and not condemned(loaded) then
        S.classCache[path] = loaded
        return loaded
    end
    -- StaticFindObject só para /Script nativo (uma tentativa por caminho, nunca em loop).
    local ok2, found = pcall(StaticFindObject, path)
    if ok2 and valid(found) and not condemned(found) then
        S.classCache[path] = found
        return found
    end
    MISSING[path] = true
    log("não encontrado: " .. tostring(path))
    return nil
end

-- CDO de uma classe (biblioteca de funções nativas).
local function cdo(path)
    local cls = resolve(path)
    if not cls then return nil end
    local ok, d = pcall(function() return cls:GetCDO() end)
    if ok and valid(d) then return d end
    return nil
end

---------------------------------------------------------------------------
-- Navmesh (mesmo padrão verificado do MafiaPedestrians): projeta um ponto no navmesh
-- antes de ordenar o movimento do walker. O CDO do NavigationSystemV1 é nativo e fica em cache.
---------------------------------------------------------------------------
local NAV_CACHE = nil
local NAV_FAIL_AT = nil
local NAV_TRIES = 0
local NAV_WARNED = false
local function navigation()
    if valid(NAV_CACHE) then return NAV_CACHE end
    -- Não usa resolve(): ele marca MISSING permanente e uma falha transitória na carga deixaria
    -- o walker sem navmesh para sempre. O CDO é nativo e achado por StaticFindObject.
    if NAV_TRIES >= 3 then return nil end
    if NAV_FAIL_AT and now() - NAV_FAIL_AT < 30 then return nil end
    local ok, found = pcall(StaticFindObject, "/Script/NavigationSystem.Default__NavigationSystemV1")
    if ok and valid(found) then
        NAV_CACHE = found
        NAV_FAIL_AT = nil
        NAV_TRIES = 0
        return found
    end
    NAV_TRIES = NAV_TRIES + 1
    if NAV_TRIES >= 3 and not NAV_WARNED then
        NAV_WARNED = true
        log("NavigationSystemV1 não encontrado; movimento direto assume")
    end
    NAV_FAIL_AT = now()
    return nil
end

local function projectToNav(nav, world, p, extent)
    if not (valid(nav) and valid(world) and p) then return nil end
    local out = {}
    local ok, r = pcall(function()
        return nav:K2_ProjectPointToNavigation(world, p, out, nil, nil, extent or CONFIG.WalkerNavExtent)
    end)
    if ok and r == true and type(out) == "table"
        and type(out.X) == "number" and type(out.Y) == "number" and type(out.Z) == "number" then
        return out
    end
    return nil
end

-- Objeto de fixação no RootSet (mesmo padrão verificado do MafiaPedestrians): classes /Game
-- carregadas por LoadAsset podem ser coletadas se ninguém as segura, e o spawner depende delas.
local function pinLibrary()
    local lib = rawget(_G, "MAFIAAMBIENT_PIN")
    if valid(lib) then return lib end
    local libCls = resolve("/Script/Engine.ObjectLibrary")
    local pkg = nil
    pcall(function()
        local world = UEHelpers.GetWorld()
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
    _G.MAFIAAMBIENT_PIN = created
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

-- Classe de spawner BP: cache + fixação; falha espera 30 s para não repetir LoadAsset por tick.
local function spawnerClass(path)
    local c = S.spawnerCache[path]
    if valid(c) and not condemned(c) then return c end
    local failedAt = S.spawnerFailAt[path]
    if failedAt and now() - failedAt < SPAWNER_FAIL_RETRY_SEC then return nil end
    local ok, loaded = pcall(LoadAsset, path)
    if ok and valid(loaded) and not condemned(loaded) and pinObject(loaded) then
        S.spawnerCache[path] = loaded
        S.spawnerFailAt[path] = nil
        return loaded
    end
    S.spawnerFailAt[path] = now()
    log("classe de spawner indisponível: " .. shortName(path))
    return nil
end

---------------------------------------------------------------------------
-- Mundo/ator (caminho sem FindAllOf; o UEHelpers do bundle já é corrigido)
---------------------------------------------------------------------------
local function getWorld()
    local ok, w = pcall(function() return UEHelpers.GetWorld() end)
    if ok and valid(w) then return w end
    return nil
end

local function getPlayer()
    local ok, p = pcall(function() return UEHelpers.GetPlayer() end)
    if ok and alive(p) then return p end
    return nil
end

-- nil = falha da varredura (classe/world/GameplayStatics/GetAllActorsOfClass), DIFERENTE de
-- uma varredura válida sem atores ({}). Quem mantém estado (mapa de civis) deve preservar o
-- anterior em nil, senão uma falha transitória parece "civil sumiu".
local function actorsOfClass(cls)
    if not valid(cls) then return nil end
    local world = getWorld()
    if not world then return nil end
    local gs = nil
    pcall(function() gs = UEHelpers.GetGameplayStatics() end)
    if not valid(gs) then return nil end
    local arr = {}
    if not pcall(function() gs:GetAllActorsOfClass(world, cls, arr) end) then return nil end
    local out = {}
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

local function isA(o, cls)
    if not (o and cls) then return false end
    local ok, r = pcall(function() return o:IsA(cls) end)
    return ok and r == true
end

-- Sobe a hierarquia de classes por nome (fallback quando o UClass base não carrega).
local function classChainHas(actor, needle)
    local c = nil
    pcall(function() c = actor:GetClass() end)
    local guard = 0
    while valid(c) and guard < 32 do
        local n = nil
        pcall(function() n = c:GetFName():ToString() end)
        if n == needle then return true end
        local sup = nil
        pcall(function() sup = c:GetSuperStruct() end)
        c = valid(sup) and sup or nil
        guard = guard + 1
    end
    return false
end

local function classNamesOf(actors)
    local counts = {}
    for _, a in ipairs(actors) do
        local n = classNameOf(a)
        if n ~= "" then counts[n] = (counts[n] or 0) + 1 end
    end
    local list = {}
    for n, c in pairs(counts) do list[#list + 1] = { class = n, count = c } end
    table.sort(list, function(x, y)
        if x.count ~= y.count then return x.count > y.count end
        return x.class < y.class
    end)
    return list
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

local function playerInCinematic(player)
    local t = tagNames(player)
    for k in pairs(CONFIG.CinematicTags) do
        if t[k] == true then return true end
    end
    return false
end

-- MCC_API e estado do MCC. Sem MCC_API não há como promover (o civil promovido precisa de
-- killCivilian/fleeFrom). Se _G.MCC existe, exige active=true (fora de missão/cinemática).
local function mccApi()
    local m = rawget(_G, "MCC_API")
    if type(m) ~= "table" then return nil end
    if type(m.killCivilian) ~= "function" or type(m.fleeFrom) ~= "function" then return nil end
    return m
end

-- MCC ativo/apto. Se _G.MCC existe, exige active=true E mode="freeride": o MCC fica ativo em
-- missões (ACTIVE_IN_MISSIONS=true), então active sozinho não protege missão/roteiro.
local function mccActive()
    local m = mccApi()
    if not m then return false end
    local MCC = rawget(_G, "MCC")
    if type(MCC) == "table" then
        if MCC.active ~= true then return false end
        if MCC.mode ~= nil and MCC.mode ~= "freeride" then return false end
    end
    return true
end

local function mccReady() return mccActive() end

---------------------------------------------------------------------------
-- Câmera, raio e LOS
---------------------------------------------------------------------------
local function cameraView(pawn)
    local ok, loc, fwd = pcall(function()
        local pcm = pawn.Controller.PlayerCameraManager
        local l = pcm:GetCameraLocation()
        local r = pcm:GetCameraRotation()
        local cp, sp = math.cos(math.rad(r.Pitch)), math.sin(math.rad(r.Pitch))
        local cy, sy = math.cos(math.rad(r.Yaw)), math.sin(math.rad(r.Yaw))
        return l, { X = cp * cy, Y = cp * sy, Z = sp }
    end)
    if ok and loc and fwd then return loc, fwd end
    -- Fallback: posição/forward do pawn (sem pitch) quando o PlayerCameraManager não responde.
    local l = locOf(pawn)
    if l then
        local f = nil
        pcall(function() f = pawn:GetActorForwardVector() end)
        if type(f) == "table" and type(f.X) == "number" then
            return { X = l.X, Y = l.Y, Z = l.Z + CONFIG.TorsoOffset }, f
        end
    end
    return nil, nil
end

-- t = projeção no raio (cm), perp = distância perpendicular ao raio (cm).
local function rayMetrics(from, dir, point)
    local dx, dy, dz = point.X - from.X, point.Y - from.Y, (point.Z or 0) - (from.Z or 0)
    local t = dx * dir.X + dy * dir.Y + dz * dir.Z
    local cx, cy, cz = from.X + dir.X * t, from.Y + dir.Y * t, from.Z + dir.Z * t
    local ex, ey, ez = point.X - cx, point.Y - cy, (point.Z or 0) - cz
    return t, math.sqrt(ex * ex + ey * ey + ez * ez)
end

-- LOS por KismetSystemLibrary:LineTraceSingle (canal 0 = Visibility), com FHitResult em tabela
-- Lua — caminho já verificado no MafiaWorld. LineOfSightTo do AIController deu ERR no probe ao
-- vivo, por isso NÃO é usado. Retorna true (livre), false (bloqueado) ou nil (trace indisponível).
local function losAt(player, from, to, ignore)
    local lib = nil
    pcall(function() lib = UEHelpers.GetKismetSystemLibrary() end)
    if not valid(lib) then
        if not S.losWarned then
            S.losWarned = true
            log("LOS indisponível (sem KismetSystemLibrary); usando só o cone/perp")
        end
        return nil
    end
    local hit = {}
    local ok, blocked = pcall(function()
        return lib:LineTraceSingle(player, from, to, CONFIG.LosChannel, false, ignore, 0, hit, true,
            { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if not ok then
        if not S.losWarned then
            S.losWarned = true
            log("LOS indisponível (LineTraceSingle falhou); usando só o cone/perp")
        end
        return nil
    end
    return blocked ~= true
end

-- Ponto de impacto aproximado do tiro, para o pânico da multidão em volta de quem/o que foi
-- atingido (não do cano). A view do disparo é congelada no listener; o trace é barato e só
-- roda no tick do tiro. nil = trace indisponível; o chamador cai na posição do tiro.
local function impactAt(player, cam, fwd)
    if not (type(cam) == "table" and type(fwd) == "table") then return nil end
    local lib = nil
    pcall(function() lib = UEHelpers.GetKismetSystemLibrary() end)
    if not valid(lib) then return nil end
    local to = {
        X = cam.X + fwd.X * CONFIG.ShotRange,
        Y = cam.Y + fwd.Y * CONFIG.ShotRange,
        Z = cam.Z + fwd.Z * CONFIG.ShotRange,
    }
    local hit = {}
    local ok, blocked = pcall(function()
        return lib:LineTraceSingle(player, cam, to, CONFIG.LosChannel, false, { player }, 0, hit,
            true, { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if not ok or blocked ~= true then return nil end
    local l = hit.Location or hit.ImpactPoint
    if type(l) == "table" and type(l.X) == "number" and type(l.Y) == "number" then
        return { X = l.X, Y = l.Y, Z = l.Z or 0 }
    end
    return nil
end

local function capsuleHalf(pup)
    local comp = nil
    pcall(function() comp = pup.CapsuleComponent end)
    local half = nil
    if valid(comp) then
        -- GetScaledCapsuleHalfHeight é método do UCapsuleComponent (não do ACharacter) e
        -- respeita escala; CapsuleHalfHeight é o fallback não escalado.
        pcall(function() half = comp:GetScaledCapsuleHalfHeight() end)
        if type(half) ~= "number" or half <= 0 then
            pcall(function() half = comp.CapsuleHalfHeight end)
        end
    end
    if type(half) ~= "number" or half <= 0 then half = CONFIG.DefaultCapsuleHalfHeight end
    return half
end

-- LOS para torso OU cabeça (o WISO de mesa/parede pode tapar um dos dois). Ignora o jogador, o
-- próprio puppet e o anchor preso nele. `cam` pode ser a view CONGELADA do disparo; sem ela,
-- usa a câmera atual (fallback). nil = trace indisponível (o chamador usa o fallback).
local function puppetLos(player, loc, pup, cam)
    cam = cam or cameraView(player)
    if not cam then return nil end
    local half = capsuleHalf(pup)
    local ignore = { player, pup }
    local par = nil
    pcall(function() par = pup:GetAttachParentActor() end)
    if alive(par) then ignore[#ignore + 1] = par end
    local torso = { X = loc.X, Y = loc.Y, Z = loc.Z + CONFIG.TorsoOffset }
    local head = { X = loc.X, Y = loc.Y, Z = loc.Z + half * 0.7 }
    -- Centro da cápsula: cobre puppet sentado/agachado/deitado em WISO, cujo torso e cabeça
    -- visuais ficam abaixo/acima dos dois pontos fixos.
    local center = { X = loc.X, Y = loc.Y, Z = loc.Z }
    local a = losAt(player, cam, torso, ignore)
    if a == true then return true end
    local b = losAt(player, cam, head, ignore)
    if b == true then return true end
    local c = losAt(player, cam, center, ignore)
    if c == true then return true end
    if a == nil or b == nil or c == nil then return nil end
    return false
end

-- Ângulo do alvo em relação ao forward da câmera (dot normalizado).
local function forwardDot(from, dir, point)
    local dx, dy, dz = point.X - from.X, point.Y - from.Y, (point.Z or 0) - (from.Z or 0)
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    if d < 0.01 then return 1 end
    return (dx * dir.X + dy * dir.Y + dz * dir.Z) / d
end

---------------------------------------------------------------------------
-- Registro de puppets (varredura de 3 s; nunca FindAllOf)
---------------------------------------------------------------------------
-- Definição do puppet (pode ainda não existir em WISO). Nunca cacheia: a definição pode
-- carregar atrasada.
local function puppetDefinition(a)
    local def = nil
    pcall(function() def = a.NPCSpawnDefinition end)
    return valid(def) and def or nil
end

-- Classifica a definição do puppet: true = pasta ambiental conhecida; false = desconhecida;
-- nil = sem definição; segundo retorno = protegida (missão/facção/reações desligadas).
-- A classe verificada ao vivo (BP_PuppetMale/Female) ainda pode entrar com definição
-- desconhecida, mas NUNCA com uma definição protegida.
local function puppetDefinitionState(a)
    local def = puppetDefinition(a)
    if not valid(def) then return nil, false end
    local noReact = false
    pcall(function() if def.bForceDisableReactions == true then noReact = true end end)
    if noReact then return false, true end
    local full = nil
    pcall(function() full = def:GetFullName() end)
    if type(full) == "string" then
        for _, bad in ipairs(CONFIG.ProtectedPuppetDefDirs) do
            if full:find(bad, 1, true) then return false, true end
        end
        for _, good in ipairs(CONFIG.AmbientPuppetDefDirs) do
            if full:find(good, 1, true) then return true, false end
        end
    end
    local name = nil
    pcall(function() name = def:GetFName():ToString() end)
    if name and CONFIG.AmbientPuppetDefNames[name] then return true, false end
    return false, false
end

local function isAmbientPuppet(a, baseCls)
    if not alive(a) then return false end
    if baseCls then
        if not isA(a, baseCls) then return false end
    elseif not classChainHas(a, CONFIG.CharacterChainName) then
        return false
    end
    -- Bandidos/Carabinieri (NeroNPCCharacter) têm vida nativa e não são escopo. Civis reais
    -- (NeroCivilianCharacter) também não: o MCC já cuida deles.
    if classChainHas(a, CONFIG.NpcChainName) or classChainHas(a, CONFIG.CivChainName) then return false end
    -- Cinemática por classe/tag.
    local cn = classNameOf(a)
    if cn:find("Cinematic", 1, true) then return false end
    local tags = tagNames(a)
    for k in pairs(CONFIG.CinematicTags) do
        if tags[k] == true then return false end
    end
    -- Missão/fação: definição protegida bloqueia sempre. Fora isso, a cadeia
    -- H13PuppetCharacterBase (já exigida acima) é a admissão: cobre PuppetMale/Female,
    -- AdvancedPuppet*, PuppetChild e CrowdCharacter — inclusive classes novas que o jogo
    -- adicionar. Era a allowlist exata que deixava child/crowd inertes no mapa todo.
    local _, defProtected = puppetDefinitionState(a)
    if defProtected then return false end
    -- Puppet de missão/roteiro tem controller; os de cenário (WISO) não têm. Na dúvida, não age.
    local ctrl = nil
    pcall(function() ctrl = a.Controller end)
    if alive(ctrl) then return false end
    return true
end

local function puppetCandidates()
    local base = resolve(CONFIG.PuppetClass)
    if valid(base) then
        local list = actorsOfClass(base)
        if list then return list, base end
        -- Falha da varredura com a classe base: cai no fallback Character abaixo.
    end
    -- Fallback: varre Character e confere a hierarquia por nome. Só acontece se o UClass base
    -- não carregar; é mais caro, por isso é registrado uma vez.
    if not S.puppetClassWarned then
        S.puppetClassWarned = true
        log("classe base de puppet não carregou; varrendo Character + hierarquia")
    end
    local characters = actorsOfClass(resolve(CONFIG.CharacterClass)) or {}
    local out = {}
    for _, a in ipairs(characters) do
        if classChainHas(a, CONFIG.CharacterChainName) then out[#out + 1] = a end
    end
    return out, nil
end

local function refreshPuppets(force)
    local t = now()
    if not force and S.lastPuppetScanAt and t - S.lastPuppetScanAt < CONFIG.PuppetRefreshSec then
        return #S.puppets
    end
    -- Sem mundo (carregando/troca): não apaga o registro, senão uma falha transitória da
    -- varredura encerraria todas as promoções em andamento.
    if not getWorld() then return #S.puppets end
    S.lastPuppetScanAt = t
    local list, baseCls = puppetCandidates()
    -- Varredura vazia com registro existente é falha transitória (classe ainda resolvendo,
    -- streaming, GetAllActorsOfClass recusado): NÃO poda enquanto houver ator vivo — podar
    -- deixaria puppets escondidos sem como voltar. Mas se NENHUM registrado está vivo (o jogador
    -- trocou de região e as células descarregaram), o registro está podre: limpa. Sem isso o
    -- estado guardava caminhos/endereços de outra área e o censo/API liam atores com loc 0,0,0.
    if #list == 0 and next(S.puppets) ~= nil then
        local anyAlive = false
        for _, rec in pairs(S.puppets) do
            if alive(rec.actor) then anyAlive = true break end
        end
        if anyAlive then return #S.puppets end
        S.puppets = {}
        S.panicQueue = {}
        log("varredura vazia e nenhum puppet vivo; registro limpo")
        return 0
    end
    local seen = {}
    for _, a in ipairs(list) do
        if isAmbientPuppet(a, baseCls) then
            local p = objPath(a)
            if p then
                -- Observabilidade da admissão genérica: a primeira vez de cada classe no mapa
                -- aparece no log (PuppetChild/CrowdCharacter entram aqui sem allowlist).
                local cn = classNameOf(a)
                if cn ~= "" and not S.knownPuppetClasses[cn] then
                    S.knownPuppetClasses[cn] = true
                    log("puppet ambiente admitido: " .. cn)
                end
                local rec = S.puppets[p]
                if not rec then
                    rec = { path = p }
                    S.puppets[p] = rec
                end
                rec.actor = a
                rec.addr = addrOf(a)
                rec.lastSeen = t
                seen[p] = true
            end
        end
    end
    -- Esquece quem não foi visto, EXCETO puppet com promoção ativa: ele pode estar escondido e
    -- uma varredura que não o viu (streaming) não pode apagar a única forma de restaurá-lo.
    for p in pairs(S.puppets) do
        if not seen[p] and not S.promotions[p] then S.puppets[p] = nil end
    end
    return #S.puppets
end

-- Ator fresco do puppet promovido: só devolve se o caminho ainda está no registro recente e o
-- endereço é o mesmo do início da promoção. Nunca use promo.pup diretamente após esperas longas
-- (walker/fuga podem durar minutos e o ator pode ser destruído pelo streaming).
local function puppetFor(promo)
    local rec = S.puppets[promo.pupPath]
    if not rec then return nil end
    local pup = rec.actor
    if not alive(pup) then return nil end
    if promo.pupAddr and addrOf(pup) ~= promo.pupAddr then return nil end
    return pup
end

-- Uso SOMENTE em limpeza manual/falha terminal (desligar, restoreAll, revert): se a varredura
-- podou o registro ou não viu o puppet, a referência guardada ainda pode ser a única forma de
-- não deixar um ator escondido sem dono. Nunca use no tick de longa duração.
local function puppetForCleanup(promo)
    local pup = puppetFor(promo)
    if pup then return pup end
    local stored = promo.pup
    if alive(stored) then
        if promo.pupAddr and addrOf(stored) ~= promo.pupAddr then return nil end
        return stored
    end
    return nil
end

local function anyPromotions()
    for _ in pairs(S.promotions) do return true end
    return false
end

-- Lista de civis renovada a cada 1 s enquanto há promoções. Os civis promovidos podem andar
-- centenas de metros; guardar o UObject do spawn por minutos é o mesmo risco de access
-- violation que o MafiaPedestrians evita com o conjunto vivo. Caminho + endereço confirmam
-- a identidade.
local function refreshLiveCivs(t, force)
    if not force and not anyPromotions() then
        S.liveCivs = {}
        S.liveCivsFailed = false
        return
    end
    if not force and t - (S.liveCivAt or 0) < CONFIG.LiveRefreshSec then return end
    S.liveCivAt = t
    local cls = resolve(CONFIG.CivClass)
    if not (valid(cls) and getWorld()) then
        S.liveCivsFailed = true
        return
    end
    local actors = actorsOfClass(cls)
    if not actors then
        -- Varredura falhou: preserva o mapa anterior. O tick não pode tratar ausência como
        -- "civil sumiu" enquanto liveCivsFailed estiver true.
        S.liveCivsFailed = true
        return
    end
    S.liveCivsFailed = false
    local map = {}
    for _, a in ipairs(actors) do
        local p = objPath(a)
        if p then map[p] = a end
    end
    S.liveCivs = map
end

local function civFor(promo)
    if not promo.civPath then return nil end
    local civ = S.liveCivs[promo.civPath]
    if not civ then return nil end
    if promo.civAddr and addrOf(civ) ~= promo.civAddr then return nil end
    if not alive(civ) then return nil end
    return civ
end

-- Civil para ações de manutenção (API/desligar). Antes da adoção o spawner ainda segura a
-- instância recém-criada (poucos segundos); depois dela, só a lista viva vale. A referência
-- guardada só é aceita com caminho/endereço/validade conferidos (nunca crua em kill/flee/despawn).
local function promoCiv(promo)
    local civ = civFor(promo)
    if civ then return civ end
    if promo.phase == "spawn" or promo.phase == "def" or promo.phase == "act" then
        local raw = promo.civ
        -- Fecha a janela de endereço reutilizado: além de alive+addr, exige o mesmo caminho.
        -- Registros antigos sem civPath continuam aceitos (compatibilidade de recarga).
        if alive(raw)
            and (not promo.civAddr or addrOf(raw) == promo.civAddr)
            and (not promo.civPath or objPath(raw) == promo.civPath) then
            return raw
        end
    end
    return nil
end

-- API de diagnóstico: civil de uma promoção pelo caminho do puppet, revalidado. Usado pelos
-- probes porque promo.civ é zerado após a adoção (a fase usa a lista viva).
local function promotionCiv(path)
    local promo = S.promotions[path]
    if not promo then return nil end
    return promoCiv(promo)
end

local function eligiblePuppet(path, t)
    if S.promotions[path] then return nil end
    local rec = S.puppets[path]
    if not rec then return nil end
    if rec.cooldownUntil and t < rec.cooldownUntil then return nil end
    if not alive(rec.actor) then return nil end
    if not rec.path then rec.path = path end
    return rec
end

---------------------------------------------------------------------------
-- WISO/fallback do puppet (sem ragdoll: animação de morte única e sumiço)
---------------------------------------------------------------------------
local function puppetWiso(pup)
    if not alive(pup) then return nil end
    local lib = cdo(CONFIG.WiLibClass)
    if not lib then return nil end
    local wi = nil
    pcall(function() wi = lib:GetWorldInteractionFromParticipant(pup) end)
    return alive(wi) and wi or nil
end

-- O puppet PARECE estar num WISO (tag de interação ou attach a um ator WISO)? Usado para falhar
-- fechado quando o WISO não pode ser lido: sem isso, uma leitura falha liberaria a promoção.
local function puppetLooksWiso(pup)
    if not alive(pup) then return false end
    if tagNames(pup)[CONFIG.WisoTag] == true then return true end
    local par = nil
    pcall(function() par = pup:GetAttachParentActor() end)
    if alive(par) then
        local wiCls = resolve(CONFIG.WiClass)
        if wiCls and isA(par, wiCls) then return true end
    end
    return false
end

-- WISO de missão/desafio/cinemática: nunca promover (MCC.active fica true em missão). Falha
-- fechada pelo path do ASSET do WISO (classe), não pelo path da instância no nível — o pacote
-- do mapa pode conter "Main" e gerar falso positivo em WISO ambiental.
local function wisoPathUnsafe(wi)
    local full = nil
    local cls = nil
    pcall(function() cls = wi:GetClass() end)
    if valid(cls) then pcall(function() full = cls:GetFullName() end) end
    if type(full) ~= "string" then
        pcall(function() full = objPath(wi) end)
    end
    if type(full) ~= "string" then return false, nil end
    local l = full:lower()
    for _, pat in ipairs(CONFIG.MissionWisoPatterns) do
        if l:find(pat, 1, true) then return true, pat end
    end
    return false, nil
end

local function releasePuppetWiso(pup)
    local wi = puppetWiso(pup)
    if not wi then return false end
    pcall(function() wi:ForceParticipantOutOfSlot(pup, CONFIG.WISOSlotExitMode) end)
    return true
end

local function stopPuppetAnim(pup)
    if not alive(pup) then return end
    local cur = nil
    pcall(function() cur = pup:GetCurrentMontage() end)
    if valid(cur) then pcall(function() pup:StopAnimMontage(cur) end) end
    local mesh = nil
    pcall(function() mesh = pup.Mesh end)
    if valid(mesh) then pcall(function() mesh:Stop() end) end
end

-- Destruição terminal de puppet escondido: libera o WISO e para a animação ANTES de destruir,
-- senão a cena guarda um participante destruído. Revalida após cada passo (o release pode
-- despawnar o ator).
local function destroyPuppetClean(pup)
    if not alive(pup) then return end
    releasePuppetWiso(pup)
    if not alive(pup) then return end
    stopPuppetAnim(pup)
    if not alive(pup) then return end
    pcall(function() pup:SetActorHiddenInGame(true) end)
    pcall(function() pup:SetActorEnableCollision(false) end)
    destroyActor(pup)
end

-- Fallback de morte: o puppet não tem health/ragdoll. Solta o WISO (senão a animação da
-- interação continua por cima), toca uma morte do jogo e some em 1,5 s. É o caminho quando a
-- promoção não consegue spawnar/validar o civil: o puppet não pode continuar imortal.
local function puppetFallbackDown(pup, from, cause)
    if not alive(pup) then return end
    local p = objPath(pup)
    log("fallback de morte no puppet (" .. tostring(cause or "?") .. "): " .. shortName(p))
    local l = locOf(pup)
    if l then
        emitEvent("puppet_downed", {
            location = { X = l.X, Y = l.Y, Z = l.Z },
            gender = genderOfActor(pup),
            path = p,
        })
    end
    -- Se a promoção já tinha escondido o puppet, reexibe para a morte ser vista; depois o
    -- fallback esconde/destrói de novo.
    pcall(function() pup:SetActorHiddenInGame(false) end)
    releasePuppetWiso(pup)
    if alive(pup) then stopPuppetAnim(pup) end
    local seq = resolve(CONFIG.FallbackDeathMontage)
    local played = false
    if alive(pup) and valid(seq) then
        local ok, r = pcall(function() return pup:PlayAnimMontage(seq, 1.0, FName("None")) end)
        if ok and type(r) == "number" and r > 0 then played = true end
        if not played then
            local mesh = nil
            pcall(function() mesh = pup.Mesh end)
            if valid(mesh) then
                pcall(function() mesh:PlayAnimation(seq, false) end)
                played = true
            end
        end
    end
    pcall(function() pup:SetActorEnableCollision(false) end)
    S.stats.fallback = (S.stats.fallback or 0) + 1
    ExecuteInGameThreadWithDelay(CONFIG.FallbackDeathHideMs, function()
        if alive(pup) then
            pcall(function() pup:SetActorHiddenInGame(true) end)
            destroyActor(pup)
        end
    end)
end

-- Fallback de fuga: solta o WISO e faz o puppet "sair" (esconde/destrói). Sem ragdoll nem
-- animação de morte: ele não foi baleado, apenas fugiu da cena.
local function puppetFallbackFlee(pup)
    if not alive(pup) then return end
    local p = objPath(pup)
    log("fallback de fuga no puppet: " .. shortName(p))
    local l = locOf(pup)
    if l then
        emitEvent("puppet_fled", {
            location = { X = l.X, Y = l.Y, Z = l.Z },
            gender = genderOfActor(pup),
            path = p,
        })
    end
    releasePuppetWiso(pup)
    if alive(pup) then
        pcall(function() pup:SetActorHiddenInGame(true) end)
        pcall(function() pup:SetActorEnableCollision(false) end)
    end
    S.stats.fallback = (S.stats.fallback or 0) + 1
    ExecuteInGameThreadWithDelay(CONFIG.FallbackFleeHideMs, function()
        if alive(pup) then destroyActor(pup) end
    end)
end

-- Susto temporário: esconde o puppet (sem soltar o WISO nem destruir) e o devolve depois de
-- ScareHideSec. É o fallback de quem não conseguiu promoção na multidão (fila cheia/expirada)
-- e da criança sem spawner. O NPC reage e volta ao cenário; não despovoa o mapa.
local function puppetScareFlee(pup, path)
    if not alive(pup) then return false end
    local p = path or objPath(pup)
    if not p or S.scares[p] then return false end
    local l = locOf(pup)
    if l then
        emitEvent("puppet_fled", {
            location = { X = l.X, Y = l.Y, Z = l.Z },
            gender = genderOfActor(pup),
            path = p,
        })
    end
    local hidden0, collision0 = nil, nil
    pcall(function() hidden0 = pup.bHidden end)
    pcall(function() collision0 = pup:GetActorEnableCollision() end)
    S.scares[p] = {
        actor = pup,
        addr = addrOf(pup),
        hideUntil = now() + CONFIG.ScareHideSec,
        hidden0 = hidden0,
        collision0 = collision0,
    }
    pcall(function() pup:SetActorHiddenInGame(true) end)
    pcall(function() pup:SetActorEnableCollision(false) end)
    local rec = S.puppets[p]
    if rec then
        rec.cooldownUntil = math.max(rec.cooldownUntil or 0, now() + CONFIG.ScareCooldownSec)
    end
    S.stats.scared = (S.stats.scared or 0) + 1
    log("puppet assustado (fallback de fuga): " .. shortName(p))
    return true
end

-- Devolve os puppets assustados ao cenário. Remove o registro se o ator morreu/descarregou.
local function restoreScares(t, force)
    local n = 0
    for p, sc in pairs(S.scares) do
        local a = sc.actor
        local ok = a and alive(a) and (not sc.addr or addrOf(a) == sc.addr)
        if ok and (force or t >= sc.hideUntil) then
            pcall(function() a:SetActorHiddenInGame(sc.hidden0 == true) end)
            if type(sc.collision0) == "boolean" then
                pcall(function() a:SetActorEnableCollision(sc.collision0) end)
            else
                pcall(function() a:SetActorEnableCollision(true) end)
            end
            n = n + 1
        end
        if not ok or force or t >= sc.hideUntil then S.scares[p] = nil end
    end
    return n
end

---------------------------------------------------------------------------
-- Promoção: spawner + civil real + MCC
---------------------------------------------------------------------------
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

local function spawnerPathFor(pup)
    local cn = classNameOf(pup):lower()
    if cn:find("female", 1, true) then
        if spawnerClass(CONFIG.SpawnerFemale) then return CONFIG.SpawnerFemale end
        if not S.femaleWarned then
            S.femaleWarned = true
            log("spawner feminino indisponível; usando o masculino")
        end
    end
    return CONFIG.SpawnerMale
end

local function countActivePromotions()
    local n = 0
    for _ in pairs(S.promotions) do n = n + 1 end
    return n
end

local function removePromotion(promo)
    local path = promo.pupPath
    S.promotions[path] = nil
    promo.directMove = nil
    promo.nextLegAt = nil
    promo.nextFleeLegAt = nil
    local rec = S.puppets[path]
    if rec then
        -- Preserva o maior cooldown (o de 90 s do walker não pode virar 20 s ao voltar).
        rec.cooldownUntil = math.max(rec.cooldownUntil or 0, now() + CONFIG.RestoreCooldownSec)
    end
end

local function restorePuppetActor(promo, pup)
    if not alive(pup) then return false end
    local hidden0 = promo.hidden0 == true
    pcall(function() pup:SetActorHiddenInGame(hidden0) end)
    local collision0 = true
    if type(promo.collision0) == "boolean" then collision0 = promo.collision0 end
    pcall(function() pup:SetActorEnableCollision(collision0) end)
    return true
end

local function hidePuppet(promo)
    local pup = puppetFor(promo)
    if not alive(pup) then return false end
    pcall(function() pup:SetActorHiddenInGame(true) end)
    pcall(function() pup:SetActorEnableCollision(false) end)
    promo.hidden = true
    return true
end

-- Forward: despawnCivil consulta civIsDead para nunca apagar corpo do MCC.
local civIsDead

local function despawnCivil(civ)
    if not alive(civ) then return end
    -- Corpo do MCC (ragdoll/marca de morto) NUNCA é destruído pelo módulo: o saque/limpeza é
    -- do MCC. Só civil vivo de promoção é despawnado na restauração/falha.
    if civIsDead(civ) then return end
    -- Para a perna/ordem antes de destruir (walker/fuga).
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    if alive(ctrl) then pcall(function() ctrl:StopMovement() end) end
    destroyActor(civ)
end

function civIsDead(civ)
    if not alive(civ) then return true end
    local ok, rag = pcall(function() return civ:IsRagdollActivated() end)
    if ok and rag == true then return true end
    local cp = objPath(civ)
    local MCC = rawget(_G, "MCC")
    if cp and type(MCC) == "table" and type(MCC.dead) == "table" and MCC.dead[cp] ~= nil then
        return true
    end
    return false
end

-- Mesmas condições do isAmbientCivilian do MCC (nome, pasta, marcas de roteiro e
-- bForceDisableReactions). Só para decidir antes de esconder o puppet; o MCC reavalia.
local function mccDefinitionOk(def)
    if not valid(def) then return false end
    local noReact = false
    pcall(function() if def.bForceDisableReactions == true then noReact = true end end)
    if noReact then return false end
    local name = nil
    pcall(function() name = def:GetFName():ToString() end)
    if type(name) ~= "string" or name:sub(1, #CONFIG.MccCivDefPrefix) ~= CONFIG.MccCivDefPrefix then
        return false
    end
    local l = name:lower()
    for _, bad in ipairs(CONFIG.MccCivDefExcludeNames) do
        if l:find(bad, 1, true) then return false end
    end
    local full = nil
    pcall(function() full = def:GetFullName() end)
    if type(full) ~= "string" or not full:find(CONFIG.MccCivDefRequireDir, 1, true) then
        return false
    end
    for _, bad in ipairs(CONFIG.MccCivDefExcludeDirs) do
        if full:find(bad, 1, true) then return false end
    end
    return true
end

---------------------------------------------------------------------------
-- Driver do walker: o civil spawnado não sai andando sozinho. A cada WalkerLegSec ordenamos
-- um destino curto em volta do walkerHome (o ponto do WISO) pelo navmesh e chamamos
-- AController:MoveToLocation — a mesma chamada verificada no MafiaPedestrians/MCC/Polícia.
-- O freeze de civis por distância é suspenso na adoção (MCC_API.suspendCivilianFreeze), senão
-- um civil a 12-60 m do jogador não ticka e a ordem nunca roda.
---------------------------------------------------------------------------
local function controllerOf(civ)
    if not alive(civ) then return nil end
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    return alive(ctrl) and ctrl or nil
end

local function controllerNavFilter(ctrl)
    if not alive(ctrl) then return nil end
    local f = nil
    pcall(function() f = ctrl.DefaultNavigationFilterClass end)
    if type(f) == "userdata" and valid(f) then return f end
    return nil
end

local function walkerDestination(promo)
    local home = promo.walkerHome or promo.loc
    if not home then return nil end
    local nav, world = navigation(), getWorld()
    local snap2 = CONFIG.WalkerNavSnapMax * CONFIG.WalkerNavSnapMax
    for _ = 1, CONFIG.WalkLegAttempts do
        local a = math.random() * math.pi * 2
        local d = math.random(CONFIG.WalkLegMin, CONFIG.WalkLegMax)
        local raw = { X = home.X + math.cos(a) * d, Y = home.Y + math.sin(a) * d, Z = home.Z }
        local snapped = projectToNav(nav, world, raw)
        if snapped then
            local dx, dy = snapped.X - raw.X, snapped.Y - raw.Y
            if dx * dx + dy * dy <= snap2 then return snapped end
        end
    end
    return nil
end

---------------------------------------------------------------------------
-- Fallback de movimento SEM navmesh: quando MoveToLocation retorna Failed (0) para o destino
-- projetado e para o bruto, o tick move o ator direto com K2_SetActorLocation em passos de
-- DirectMoveStep, virando para a direção. Pode deslizar, mas não fica plantado.
---------------------------------------------------------------------------
local function enableDirectMove(promo, civ, dest, label)
    if not (dest and alive(civ)) then return false end
    promo.directMove = { X = dest.X, Y = dest.Y, Z = dest.Z }
    -- Cancela path pendente para ele não brigar com o teleporte.
    local ctrl = nil
    pcall(function() ctrl = civ.Controller end)
    if alive(ctrl) then pcall(function() ctrl:StopMovement() end) end
    local mv = nil
    pcall(function() mv = civ.CharacterMovement end)
    if valid(mv) then pcall(function() mv:SetMovementMode(1, 0) end) end
    log("direct move (" .. tostring(label) .. ")")
    return true
end

local function stepDirectMove(promo, civ, t)
    local dm = promo.directMove
    if not (dm and alive(civ)) then
        promo.directMove = nil
        return
    end
    local cur = locOf(civ)
    if not cur then
        promo.directMove = nil
        return
    end
    local dx, dy, dz = dm.X - cur.X, dm.Y - cur.Y, (dm.Z or cur.Z) - cur.Z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    if dist <= CONFIG.DirectMoveArrive then
        promo.directMove = nil
        return
    end
    local step = math.min(CONFIG.DirectMoveStep, dist)
    local nx = cur.X + (dx / dist) * step
    local ny = cur.Y + (dy / dist) * step
    local nz = cur.Z + (dz / dist) * step
    local rot = { Pitch = 0, Yaw = math.deg(math.atan(dy, dx)), Roll = 0 }
    pcall(function() civ:K2_SetActorRotation(rot, true) end)
    local ok, moved = pcall(function()
        return civ:K2_SetActorLocation({ X = nx, Y = ny, Z = nz }, false, {}, true)
    end)
    if not ok or moved == false then
        promo.directMove = nil
        dbg("direct move: SetActorLocation recusou")
    end
end

local function beginWalkerLeg(promo, civ, t)
    -- Agenda a próxima perna no tick; nunca recursivo.
    promo.nextLegAt = t + CONFIG.WalkerLegSec
    promo.directMove = nil
    local ctrl = controllerOf(civ)
    if not ctrl then return false end
    -- Não briga com uma fuga nativa do MCC (tiro durante o passeio).
    local m = mccApi()
    if m and type(m.isFleeing) == "function" then
        local ok, fleeing = pcall(m.isFleeing, civ)
        if ok and fleeing == true then return false end
    end
    local navFilter = controllerNavFilter(ctrl)
    local function order(dest)
        if not dest then return false end
        local ok, res = pcall(function()
            return ctrl:MoveToLocation(dest, CONFIG.WalkLegAcceptRadius, false, true, true, false,
                navFilter, true)
        end)
        if not ok then return false end
        -- EPathFollowingRequestResult: 0 = Failed, 1 = AlreadyAtGoal, 2 = RequestSuccessful.
        if type(res) == "number" and res == 0 then return false end
        return true
    end

    local dest = walkerDestination(promo)
    if order(dest) then
        promo.walkerLegs = (promo.walkerLegs or 0) + 1
        dbg(string.format("walker leg %d: %.0f,%.0f,%.0f", promo.walkerLegs, dest.X, dest.Y, dest.Z))
        return true
    end
    -- Destino direto na mesma Z; se o MoveToLocation também falhar, o tick move o ator sem
    -- navmesh (directMove).
    local home = promo.walkerHome or promo.loc
    local direct = nil
    if home then
        local a = math.random() * math.pi * 2
        local d = math.random(CONFIG.WalkLegMin, CONFIG.WalkLegMax)
        direct = { X = home.X + math.cos(a) * d, Y = home.Y + math.sin(a) * d, Z = home.Z }
        if order(direct) then
            promo.walkerLegs = (promo.walkerLegs or 0) + 1
            dbg("walker leg (fallback direto, sem navmesh)")
            return true
        end
    end
    if direct and enableDirectMove(promo, civ, direct, "walker") then
        promo.walkerLegs = (promo.walkerLegs or 0) + 1
        return true
    end
    dbg("walker: nenhuma ordem de movimento aceita; tenta na próxima perna")
    return false
end

---------------------------------------------------------------------------
-- Driver de fuga: o fleeFrom do MCC pode devolver true e só agendar retries; sem perna aceita
-- (WISO fora do navmesh/civil congelado) o civil fica parado. Aqui ele corre para longe da
-- ameaça, com jitter, usando os mesmos helpers de navmesh/leg do walker.
---------------------------------------------------------------------------
local function speedOf(a)
    local ok, v = pcall(function() return a:GetVelocity() end)
    if not ok or type(v) ~= "table" then return 0 end
    local x, y, z = v.X or 0, v.Y or 0, v.Z or 0
    return math.sqrt(x * x + y * y + z * z)
end

-- isFleeing deu ERR no probe ao vivo (não exposta/assinatura diferente). ERR = false, uma vez
-- logado; o driver do módulo assume o movimento.
local function mccFleeing(civ)
    local m = mccApi()
    if not m or type(m.isFleeing) ~= "function" then
        if not S.fleeWarned then
            S.fleeWarned = true
            log("isFleeing indisponível; tratando como false e usando o driver")
        end
        return false
    end
    local ok, res = pcall(m.isFleeing, civ)
    if not ok then
        if not S.fleeWarned then
            S.fleeWarned = true
            log("isFleeing ERR; tratando como false e usando o driver")
        end
        return false
    end
    return res == true
end

local function fleeDestination(promo, civ, cur)
    local threat = promo.threat
    if not threat then
        local player = getPlayer()
        threat = player and locOf(player) or nil
    end
    threat = threat or cur
    local dx, dy = cur.X - threat.X, cur.Y - threat.Y
    local baseAng = 0
    if dx * dx + dy * dy > 1 then baseAng = math.atan(dy, dx) end
    local jitter = math.rad(CONFIG.FleeJitterDeg) * (math.random() * 2 - 1)
    local ang = baseAng + jitter
    local d = math.random(CONFIG.FleeLegMin, CONFIG.FleeLegMax)
    local raw = { X = cur.X + math.cos(ang) * d, Y = cur.Y + math.sin(ang) * d, Z = cur.Z }
    local nav, world = navigation(), getWorld()
    local snapped = projectToNav(nav, world, raw, CONFIG.FleeNavExtent)
    if snapped then
        local ex, ey = snapped.X - raw.X, snapped.Y - raw.Y
        if ex * ex + ey * ey <= CONFIG.FleeNavSnapMax * CONFIG.FleeNavSnapMax then
            return snapped, raw
        end
    end
    return raw, raw
end

local function beginFleeLeg(promo, civ, t)
    promo.nextFleeLegAt = t + CONFIG.FleeLegSec
    promo.directMove = nil
    local ctrl = controllerOf(civ)
    if not ctrl then return false end
    -- Só para o driver se o MCC assumiu de fato (isFleeing true E já em velocidade de corrida).
    -- isFleeing true com o civil parado é justamente o caso que o driver precisa resolver.
    if mccFleeing(civ) and speedOf(civ) > CONFIG.FleeMccMovingCmS then
        promo.fleeDriver = false
        dbg("flee driver: MCC assumiu a fuga")
        return true
    end
    local cur = locOf(civ)
    if not cur then return false end
    local nav, world = navigation(), getWorld()
    -- Correção única se o civil está claramente fora do navmesh. A projeção é chão; o ator
    -- civil é o centro da cápsula, então soma a meia-altura no teleporte.
    if not promo.fleeSnapped then
        local near = projectToNav(nav, world, cur, CONFIG.FleeNavExtent)
        if near then
            local d3 = dist3(near, cur)
            if d3 <= CONFIG.FleeNavSnapMax then
                promo.fleeSnapped = true
                if d3 > CONFIG.FleeTeleportMin then
                    local rot = rotOf(civ) or { Pitch = 0, Yaw = 0, Roll = 0 }
                    local z = near.Z + capsuleHalf(civ)
                    pcall(function() civ:K2_TeleportTo({ X = near.X, Y = near.Y, Z = z }, rot) end)
                    log(string.format("flee driver: civil fora do navmesh, teleportado %.0f cm", d3))
                    cur = locOf(civ) or cur
                end
            end
        end
    end
    local dest, raw = fleeDestination(promo, civ, cur)
    local navFilter = controllerNavFilter(ctrl)
    local function order(d)
        if not d then return false end
        local ok, res = pcall(function()
            return ctrl:MoveToLocation(d, CONFIG.WalkLegAcceptRadius, false, true, true, false,
                navFilter, true)
        end)
        if not ok then return false end
        if type(res) == "number" and res == 0 then return false end
        return true
    end
    if order(dest) then
        promo.fleeLegs = (promo.fleeLegs or 0) + 1
        dbg(string.format("flee leg %d: %.0f,%.0f,%.0f", promo.fleeLegs, dest.X, dest.Y, dest.Z))
        return true
    end
    if dest ~= raw and order(raw) then
        promo.fleeLegs = (promo.fleeLegs or 0) + 1
        dbg("flee leg (fallback direto, sem navmesh)")
        return true
    end
    -- MoveToLocation recusou até o destino bruto: o tick move o ator sem navmesh.
    if enableDirectMove(promo, civ, raw, "flee") then
        promo.fleeLegs = (promo.fleeLegs or 0) + 1
        return true
    end
    dbg("flee driver: nenhuma ordem aceita; tenta na próxima perna")
    return false
end

local function failPromotion(promo, reason)
    if alive(promo.spawner) then detachAndDestroySpawner(promo.spawner, nil) end
    local civ = promoCiv(promo)
    if civ then despawnCivil(civ) end
    removePromotion(promo)
    S.stats.failed = (S.stats.failed or 0) + 1
    log("promoção falhou (" .. tostring(reason) .. "): " .. shortName(promo.pupPath))
    -- Só toca no puppet se ele ainda estiver no registro recente ou na referência guardada
    -- (limpeza de falha imediata); nunca em espera longa.
    local pup = puppetForCleanup(promo)
    if not alive(pup) then return end
    if promo.kind == "death" then
        puppetFallbackDown(pup, promo.from, "shot")
    elseif promo.kind == "flee" then
        puppetFallbackFlee(pup)
    end
end

-- Falha DEPOIS que o puppet já foi escondido (MCC recusou a ação, civil sumiu). Para morte/fuga
-- NÃO reexibe o puppet: usa o fallback terminal (morre/some), senão o tiro voltaria a não contar.
-- Walker não tem contexto de tiro: reexibe, porque o civil só não assumiu o passeio.
local function revertPromotion(promo, reason)
    local pup = puppetForCleanup(promo)
    if promo.kind == "walker" then
        restorePuppetActor(promo, pup)
    elseif alive(pup) then
        if promo.kind == "death" then
            puppetFallbackDown(pup, promo.from, "shot")
        else
            puppetFallbackFlee(pup)
        end
    end
    if alive(promo.spawner) then detachAndDestroySpawner(promo.spawner, nil) end
    local civ = promoCiv(promo)
    if civ then despawnCivil(civ) end
    removePromotion(promo)
    S.stats.reverted = (S.stats.reverted or 0) + 1
    log("promoção encerrada (" .. tostring(reason) .. "): " .. shortName(promo.pupPath))
end

-- Cria o spawner e o registro. O puppet AINDA não é escondido: isso só acontece quando a
-- instância existe (é civil de verdade) e a NPCSpawnDefinition está válida.
local function startPromotion(pup, kind, opts)
    opts = opts or {}
    if not alive(pup) then return false, "puppet inválido" end
    local path = objPath(pup)
    if not path then return false, "puppet sem caminho" end
    if S.promotions[path] then return false, "já promovido" end
    if countActivePromotions() >= CONFIG.MaxActive then return false, "max_active" end

    local lower = kind == "death" and "death" or kind
    if lower == "death" and not mccReady() then return false, "MCC indisponível" end
    if lower == "flee" and not mccReady() then return false, "MCC indisponível" end
    if lower == "walker" then
        if not mccActive() then return false, "MCC inativo" end
        local walkers = 0
        for _, p in pairs(S.promotions) do
            if p.kind == "walker" then walkers = walkers + 1 end
        end
        if walkers >= CONFIG.MaxWalkers then return false, "max_walkers" end
    end

    -- Missão/desafio/cinemática: o MCC fica ativo em missões, então o path do WISO é o gate
    -- decisivo. Falha fechada; loga uma vez por puppet.
    local wi = puppetWiso(pup)
    if wi then
        local unsafe, pat = wisoPathUnsafe(wi)
        if unsafe then
            if not S.wisoWarned[path] then
                S.wisoWarned[path] = true
                log("WISO de missão/desafio (" .. tostring(pat) .. "); não promove: "
                    .. shortName(objPath(wi)))
            end
            return false, "WISO de missão"
        end
    elseif puppetLooksWiso(pup) then
        -- Tag/attach de WISO mas a leitura do ator falhou: falha fechada; tenta de novo depois.
        if not S.wisoWarned[path] then
            S.wisoWarned[path] = true
            log("WISO ilegível (tag/attach presente); não promove: " .. shortName(path))
        end
        return false, "WISO ilegível"
    end

    -- Som de impacto curto do puppet (o MafiaVoice toca; a morte real vem depois pelo MCC ou
    -- pelo puppet_downed do fallback). Não é som de morte.
    if lower == "death" then
        local l = locOf(pup)
        if l then
            emitEvent("puppet_hit", {
                location = { X = l.X, Y = l.Y, Z = l.Z },
                gender = genderOfActor(pup),
                path = path,
            })
        end
    end

    -- Criança: não há spawner civil infantil. Soltar o WISO e usar o fallback direto é melhor
    -- que trocar a criança por um adulto no mesmo lugar. Walker também não se aplica.
    if CONFIG.ChildFallback and classNameOf(pup):lower():find("child", 1, true) then
        S.stats.childFallback = (S.stats.childFallback or 0) + 1
        if lower == "death" then
            puppetFallbackDown(pup, opts.from, "shot")
        elseif lower == "flee" then
            puppetScareFlee(pup, path)
        end
        return false, "criança: fallback direto"
    end

    local spawnerPath = spawnerPathFor(pup)
    local cls = spawnerClass(spawnerPath)
    if not cls then
        -- O puppet não pode ser retentado como candidato enquanto o fallback o está sumindo.
        local rec = S.puppets[path]
        if rec then rec.cooldownUntil = now() + CONFIG.RestoreCooldownSec end
        if lower == "death" then
            puppetFallbackDown(pup, opts.from, "shot")
        elseif lower == "flee" then
            puppetFallbackFlee(pup)
        end
        return false, "sem spawner"
    end

    local world = getWorld()
    if not world then return false, "sem world" end
    local loc = locOf(pup)
    if not loc then return false, "puppet sem posição" end
    local rot = rotOf(pup) or { Pitch = 0, Yaw = 0, Roll = 0 }
    local half = capsuleHalf(pup)
    local spawnLoc = { X = loc.X, Y = loc.Y, Z = loc.Z - half + CONFIG.SpawnZOffset }

    -- Spawn no navmesh: um puppet de WISO pode estar sobre balcão/cerca sem navmesh. A projeção
    -- é um ponto de CHÃO, que é exatamente o que o spawner espera; só aceita se estiver perto do
    -- ponto bruto (<= SpawnNavSnapMax), senão mantém o bruto e deixa o spawner resolver.
    local nav = navigation()
    local snapped = projectToNav(nav, world, spawnLoc, CONFIG.SpawnNavExtent)
    if snapped then
        local dx, dy, dz = snapped.X - spawnLoc.X, snapped.Y - spawnLoc.Y, (snapped.Z or 0) - spawnLoc.Z
        if dx * dx + dy * dy + dz * dz <= CONFIG.SpawnNavSnapMax * CONFIG.SpawnNavSnapMax then
            dbg(string.format("spawn projetado no navmesh: %.0f,%.0f,%.0f", snapped.X, snapped.Y, snapped.Z))
            spawnLoc = { X = snapped.X, Y = snapped.Y, Z = snapped.Z }
        end
    end

    local actor = nil
    local ok, err = pcall(function() actor = world:SpawnActor(cls, spawnLoc, rot) end)
    if not ok or not alive(actor) then
        log("SpawnActor falhou: " .. tostring(err))
        local rec = S.puppets[path]
        if rec then rec.cooldownUntil = now() + CONFIG.RestoreCooldownSec end
        if lower == "death" then
            puppetFallbackDown(pup, opts.from, "shot")
        elseif lower == "flee" then
            puppetFallbackFlee(pup)
        end
        return false, "spawn falhou"
    end

    local comp = nil
    pcall(function() comp = actor.ActorSpawner end)
    if not valid(comp) then
        log("spawner sem ActorSpawner: " .. shortName(spawnerPath))
        destroyActor(actor)
        local rec = S.puppets[path]
        if rec then rec.cooldownUntil = now() + CONFIG.RestoreCooldownSec end
        if lower == "death" then
            puppetFallbackDown(pup, opts.from, "shot")
        elseif lower == "flee" then
            puppetFallbackFlee(pup)
        end
        return false, "sem ActorSpawner"
    end
    local okAuto, auto = pcall(function() return comp.bAutoSpawn end)
    if not (okAuto and auto == true) then
        pcall(function() comp:SpawnAsynchronous() end)
    end

    local hidden0, collision0 = nil, nil
    pcall(function() hidden0 = pup.bHidden end)
    pcall(function() collision0 = pup:GetActorEnableCollision() end)

    local promo = {
        pup = pup,
        pupPath = path,
        pupAddr = addrOf(pup),
        kind = lower,
        phase = "spawn",
        t0 = now(),
        spawner = actor,
        spawnerName = objPath(actor),
        spawnerClassPath = spawnerPath,
        loc = { X = loc.X, Y = loc.Y, Z = loc.Z },
        rot = { Pitch = rot.Pitch or 0, Yaw = rot.Yaw or 0, Roll = rot.Roll or 0 },
        half = half,
        hidden0 = hidden0,
        collision0 = collision0,
        from = copyLoc(opts.from),
        threat = copyLoc(opts.threat),
        cooldown = opts.cooldown or CONFIG.ShotPuppetCooldownSec,
        tries = 0,
        nextAt = 0,
    }
    S.promotions[path] = promo
    S.stats.started = (S.stats.started or 0) + 1
    if lower == "death" then S.stats.deathStarted = (S.stats.deathStarted or 0) + 1 end
    if lower == "flee" then S.stats.fleeStarted = (S.stats.fleeStarted or 0) + 1 end
    if lower == "walker" then S.stats.walkerStarted = (S.stats.walkerStarted or 0) + 1 end
    local rec = S.puppets[path]
    if rec then rec.cooldownUntil = now() + (promo.cooldown or 0) end
    dbg(string.format("promoção %s: %s -> %s", lower, shortName(path), shortName(spawnerPath)))
    return true, promo
end

local function adoptedAction(promo, t)
    -- Chamado com o puppet já escondido e o civil com definição válida. Revalida o civil por
    -- caminho+endereço+validade (nunca usa promo.civ cru para kill/flee).
    local civ = promoCiv(promo)
    if not civ then
        revertPromotion(promo, "civil sumiu antes da ação")
        return
    end
    if promo.kind == "walker" then
        promo.phase = "walker"
        promo.adoptedAt = t
        promo.restoreAt = t + math.random(CONFIG.WalkerLifeMin, CONFIG.WalkerLifeMax)
        promo.walkerHome = { X = promo.loc.X, Y = promo.loc.Y, Z = promo.loc.Z }
        promo.nextLegAt = 0                 -- primeira perna no próximo tick
        promo.walkerLegs = 0
        promo.civ = nil                     -- a fase usa civFor (lista viva)
        -- Sem isto o civil promovido fora de vista fica congelado por distância
        -- (H13.CivFreeze.IgnoreDist = 1000 cm) e nunca ticka. A API estende untilT e agenda
        -- a restauração do valor original; a duração cobre o passeio + 30 s.
        local m = mccApi()
        if m and type(m.suspendCivilianFreeze) == "function" then
            local seconds = math.max(1, (promo.restoreAt or t) - t) + CONFIG.WalkerFreezeExtraSec
            local ok = pcall(m.suspendCivilianFreeze, seconds)
            if not ok then dbg("walker: suspendCivilianFreeze falhou") end
        end
        S.stats.adopted = (S.stats.adopted or 0) + 1
        S.stats.walked = (S.stats.walked or 0) + 1
        log("puppet saiu para andar: " .. shortName(promo.pupPath))
        return
    end

    if t < (promo.nextAt or 0) then return end
    if promo.kind == "death" then
        local m = mccApi()
        if not m then revertPromotion(promo, "MCC_API sumiu") return end
        local cp = objPath(civ)
        local MCC = rawget(_G, "MCC")
        pcall(m.killCivilian, civ, promo.from, false, nil, "shot")
        local after = false
        if cp and type(MCC) == "table" and type(MCC.dead) == "table" then
            after = MCC.dead[cp] ~= nil
        end
        if after then
            -- O civil está marcado como morto pelo MCC (a marca é posta de forma síncrona no
            -- core; se a morte for adiada pelo WISO, a reserva já existe). O corpo é do MCC.
            promo.phase = "dying"
            promo.cleanupAt = t + 2
            promo.civ = nil
            promo.actionDone = true
            S.stats.adopted = (S.stats.adopted or 0) + 1
            S.stats.killed = (S.stats.killed or 0) + 1
            log("puppet promovido e morto como civil real: " .. shortName(promo.pupPath))
        else
            promo.tries = (promo.tries or 0) + 1
            promo.nextAt = t + CONFIG.ActionRetryMs / 1000
            if promo.tries >= CONFIG.MaxActionTries then
                revertPromotion(promo, "MCC recusou killCivilian")
            end
        end
        return
    end

    if promo.kind == "flee" then
        local m = mccApi()
        if not m then revertPromotion(promo, "MCC_API sumiu") return end
        local threat = promo.threat or promo.loc
        local civStart = locOf(civ)
        -- O civil promovido fora de vista pode estar congelado por distância. Sem isto o
        -- fleeFrom agenda retries que nunca rodam e o civil fica parado ("nem corre").
        if type(m.suspendCivilianFreeze) == "function" then
            local okF = pcall(m.suspendCivilianFreeze, CONFIG.FleeLifeSec + CONFIG.FleeFreezeExtraSec)
            if not okF then dbg("flee: suspendCivilianFreeze falhou") end
        end
        local ok, res = pcall(m.fleeFrom, civ, threat)
        if ok and res == true then
            promo.phase = "flee"
            promo.cleanupAt = t + CONFIG.FleeLifeSec
            promo.adoptedAt = t
            promo.actionDone = true
            promo.civ = nil                     -- a fase usa civFor (lista viva)
            promo.civStart = civStart or copyLoc(promo.loc)
            promo.fleeChecked = false
            promo.fleeDriver = false
            promo.fleeLegs = 0
            promo.fleeSnapped = false
            local fleLoc = locOf(civ) or promo.loc
            if fleLoc then
                emitEvent("puppet_fled", {
                    location = { X = fleLoc.X, Y = fleLoc.Y, Z = fleLoc.Z },
                    gender = genderOfActor(civ),
                    path = promo.pupPath,
                })
            end
            S.stats.adopted = (S.stats.adopted or 0) + 1
            S.stats.fled = (S.stats.fled or 0) + 1
            log("puppet promovido e em fuga: " .. shortName(promo.pupPath))
        else
            promo.tries = (promo.tries or 0) + 1
            promo.nextAt = t + CONFIG.ActionRetryMs / 1000
            if promo.tries >= CONFIG.MaxActionTries then
                revertPromotion(promo, "MCC recusou fleeFrom")
            end
        end
    end
end

-- Forward local: advancePromotion usa esta função, mas a definição fica logo abaixo dele.
-- Sem o forward, a referência compilaria como global (_ENV.hiddenFromPlayer) e seria nil.
local hiddenFromPlayer

-- O puppet reaparece no ponto do WISO (promo.loc), não onde o civil promovido está. Antes de
-- despawnar o civil e reexibir, exige que ESSE ponto esteja fora de vista ou longe do jogador,
-- senão o puppet "pula" na frente dele.
local function restoreSpotSafe(player, promo, pup)
    local spot = (pup and locOf(pup)) or promo.loc
    if not spot then return true end
    if not player then return true end
    local ploc = locOf(player)
    if not ploc then return true end
    if hiddenFromPlayer(player, spot, pup) then return true end
    return dist3(spot, ploc) >= CONFIG.WalkerRestoreDistance
end

local function advancePromotion(promo, t)
    local pup = puppetFor(promo)
    if not pup then
        -- O puppet saiu do mundo/streaming: NUNCA toque na referência antiga. Encerra o
        -- registro; na fuga/passeio o civil promovido (se ainda existir) é destruído.
        if promo.phase == "spawn" or promo.phase == "def" then
            failPromotion(promo, "puppet sumiu do mundo")
        elseif promo.phase == "act" then
            local civ = promoCiv(promo)
            if alive(civ) then despawnCivil(civ) end
            removePromotion(promo)
            log("puppet saiu do mundo durante a ação; promoção encerrada: " .. shortName(promo.pupPath))
        elseif promo.phase == "walker" or promo.phase == "flee" then
            local civ = promoCiv(promo)
            if alive(civ) then despawnCivil(civ) end
            removePromotion(promo)
            log("puppet saiu do mundo; promoção encerrada: " .. shortName(promo.pupPath))
        else
            removePromotion(promo)
        end
        return
    end

    if promo.phase == "spawn" then
        if t - promo.t0 > CONFIG.SpawnTimeoutMs / 1000 then
            failPromotion(promo, "timeout de spawn")
            return
        end
        local comp = nil
        if not alive(promo.spawner) then
            failPromotion(promo, "spawner sumiu")
            return
        end
        pcall(function() comp = promo.spawner.ActorSpawner end)
        if not valid(comp) then
            failPromotion(promo, "spawner inválido")
            return
        end
        local inst = nil
        local ok = pcall(function() inst = comp:GetSpawnedActorInstance() end)
        if not (ok and alive(inst)) then return end
        -- Só aceita civil real. O spawner masculino/feminino devolve BP_Civilian*_C.
        if not classChainHas(inst, CONFIG.CivChainName) then
            failPromotion(promo, "instância não é NeroCivilianCharacter")
            return
        end
        promo.civ = inst
        promo.civPath = objPath(inst)
        promo.civAddr = addrOf(inst)
        promo.defWaitAt = t
        promo.phase = "def"
        -- Semente do conjunto vivo: a varredura de civis pode ser do tick anterior ao spawn.
        if promo.civPath then S.liveCivs[promo.civPath] = inst end
        -- Solta a instância do spawner (o civil continua no mundo) e destrói o spawner. Se o
        -- spawner fosse destruído com a instância ainda presa, bAutoDestroy a levaria junto.
        detachAndDestroySpawner(promo.spawner, inst)
        promo.spawner = nil
        promo.spawnerName = nil
        dbg("instância civil adotada: " .. shortName(promo.civPath))
        return
    end

    if promo.phase == "def" then
        local civ = promoCiv(promo)
        if not civ then
            failPromotion(promo, "civil sumiu carregando a definição")
            return
        end
        if t - (promo.defWaitAt or t) > CONFIG.DefTimeoutMs / 1000 then
            failPromotion(promo, "NPCSpawnDefinition não carregou")
            return
        end
        local def = nil
        pcall(function() def = civ.NPCSpawnDefinition end)
        if not valid(def) then return end
        if not mccDefinitionOk(def) then
            failPromotion(promo, "definição recusada pelo MCC")
            return
        end
        if not hidePuppet(promo) then
            failPromotion(promo, "não escondeu o puppet")
            return
        end
        promo.hiddenAt = t
        -- Fase própria: o timeout da definição não pode mais cortar as tentativas do MCC.
        promo.phase = "act"
        promo.actWaitAt = t
        adoptedAction(promo, t)
        return
    end

    if promo.phase == "act" then
        if t - (promo.actWaitAt or t) > CONFIG.ActionTimeoutSec then
            revertPromotion(promo, "timeout da ação MCC")
            return
        end
        adoptedAction(promo, t)
        return
    end

    if promo.phase == "dying" then
        if t >= (promo.cleanupAt or t) then
            destroyPuppetClean(pup)
            removePromotion(promo)
            log("puppet destruído após a morte promovida")
        end
        return
    end

    if promo.phase == "walker" or promo.phase == "flee" then
        local civ = civFor(promo)
        if not civ then
            -- Varredura da lista viva falhou: não é "civil sumiu"; preserva o mapa e espera
            -- a próxima varredura válida. Só conta a carência com varredura boa.
            if S.liveCivsFailed then return end
            -- A lista viva é renovada a cada 1 s; um scan falho/atrasado não pode matar a
            -- promoção. Só depois da carência o civil é considerado perdido.
            promo.civMissingAt = promo.civMissingAt or t
            if t - promo.civMissingAt <= CONFIG.CivMissingGraceSec then return end
            -- Sumir do mundo NÃO é morte confirmada. Só o MCC.dead (ou ragdoll, visto quando o
            -- ator existe) confirma; sem isso, restaura o puppet quando o ponto do WISO é
            -- seguro, ou mantém o registro e tenta de novo.
            local cp = promo.civPath
            local MCC = rawget(_G, "MCC")
            local confirmed = cp and type(MCC) == "table" and type(MCC.dead) == "table"
                and MCC.dead[cp] ~= nil
            if confirmed then
                destroyPuppetClean(pup)
                removePromotion(promo)
                S.stats.deadCivil = (S.stats.deadCivil or 0) + 1
                log("civil promovido morto (MCC); puppet removido: " .. shortName(promo.pupPath))
                return
            end
            local player = getPlayer()
            if restoreSpotSafe(player, promo, pup) then
                restorePuppetActor(promo, pup)
                removePromotion(promo)
                S.stats.lostCivil = (S.stats.lostCivil or 0) + 1
                log("civil promovido sumiu sem confirmação; puppet restaurado: "
                    .. shortName(promo.pupPath))
            else
                promo.civMissingAt = t
                dbg("civil promovido sumiu; aguardando ponto seguro para restaurar o puppet")
            end
            return
        end
        promo.civMissingAt = nil
        if civIsDead(civ) then
            -- O civil promovido morreu: o corpo é do MCC (saque incluído). Não reexibe o puppet.
            destroyPuppetClean(pup)
            removePromotion(promo)
            S.stats.deadCivil = (S.stats.deadCivil or 0) + 1
            log("civil promovido morreu; puppet removido: " .. shortName(promo.pupPath))
            return
        end

        -- Passeio: uma perna por WalkerLegSec. A ordem é agendada no tick (nunca recursiva) e
        -- roda ANTES dos returns de restauração, senão o civil só andaria no tick do resgate.
        if promo.phase == "walker" and t >= (promo.nextLegAt or 0) then
            promo.nextLegAt = t + CONFIG.WalkerLegSec
            local okLeg, errLeg = pcall(beginWalkerLeg, promo, civ, t)
            if not okLeg then log("walker: erro na perna: " .. tostring(errLeg)) end
        end

        -- Fuga: após FleeCheckSec, confirma se o MCC realmente colocou o civil em movimento.
        -- Se isFleeing não for true OU o civil andou menos de FleeMoveMinCm, assume o driver.
        if promo.phase == "flee" then
            local adoptedAt = promo.adoptedAt or t
            if not promo.fleeChecked and t - adoptedAt >= CONFIG.FleeCheckSec then
                promo.fleeChecked = true
                local fleeing = mccFleeing(civ)
                local start = promo.civStart or promo.loc
                local cur = locOf(civ)
                local moved = (start and cur) and dist3(start, cur) or 0
                if (not fleeing) or moved < CONFIG.FleeMoveMinCm then
                    promo.fleeDriver = true
                    promo.nextFleeLegAt = 0
                    log("flee driver (MCC sem perna)")
                end
            end
            if promo.fleeDriver and t >= (promo.nextFleeLegAt or 0) then
                promo.nextFleeLegAt = t + CONFIG.FleeLegSec
                local okDrive, errDrive = pcall(beginFleeLeg, promo, civ, t)
                if not okDrive then log("flee driver: erro na perna: " .. tostring(errDrive)) end
            end
        end

        -- Fallback sem navmesh: move o ator em passos (150 cm/tick) enquanto houver destino.
        -- Vale para walker e fuga; para ao chegar ou quando uma nova perna assume.
        if promo.directMove then
            stepDirectMove(promo, civ, t)
        end

        local player = getPlayer()
        local ploc = player and locOf(player) or nil
        local cloc = locOf(civ)
        local far = cloc and ploc and dist3(cloc, ploc) >= CONFIG.WalkerRestoreDistance
        local inView = false
        if player and cloc then inView = not hiddenFromPlayer(player, cloc, civ) end

        if promo.phase == "walker" then
            local adoptedAt = promo.adoptedAt or t
            local deadline = promo.restoreAt or (adoptedAt + CONFIG.WalkerLifeMin)
            local early = (t - adoptedAt >= CONFIG.WalkerEarlyRestoreSec) and (far or (cloc and not inView))
            if t < deadline and not early then return end
            -- No prazo, evita sumir na cara do jogador perto dele; tenta de novo em 10 s.
            if t >= deadline and player and cloc and ploc then
                if inView and dist3(cloc, ploc) < CONFIG.WalkerRestoreSafeDist then
                    promo.restoreAt = t + CONFIG.WalkerRestoreRetrySec
                    return
                end
            end
            if not restoreSpotSafe(player, promo, pup) then
                promo.restoreAt = t + CONFIG.WalkerRestoreRetrySec
                return
            end
            despawnCivil(civ)
            restorePuppetActor(promo, pup)
            removePromotion(promo)
            S.stats.restored = (S.stats.restored or 0) + 1
            log("puppet reapareceu (fim do passeio): " .. shortName(promo.pupPath))
            return
        end

        -- Fuga: o civil correu. Depois do tempo, some com ele e devolve o puppet ao lugar.
        if t >= (promo.cleanupAt or t) then
            if player and cloc and ploc and inView and dist3(cloc, ploc) < CONFIG.FleeRestoreSafeDist then
                promo.cleanupAt = t + CONFIG.WalkerRestoreRetrySec
                return
            end
            if not restoreSpotSafe(player, promo, pup) then
                promo.cleanupAt = t + CONFIG.WalkerRestoreRetrySec
                return
            end
            despawnCivil(civ)
            restorePuppetActor(promo, pup)
            removePromotion(promo)
            S.stats.restored = (S.stats.restored or 0) + 1
            log("puppet reapareceu (fim da fuga): " .. shortName(promo.pupPath))
        end
    end
end

local function advancePromotions(t)
    local paths = {}
    for p in pairs(S.promotions) do paths[#paths + 1] = p end
    for _, p in ipairs(paths) do
        local promo = S.promotions[p]
        if promo then
            local ok, err = pcall(advancePromotion, promo, t)
            if not ok then log("erro ao avançar promoção: " .. tostring(err)) end
        end
    end
end

---------------------------------------------------------------------------
-- "Não à vista": ângulo > 35 graus OU LOS bloqueado (fallback do probe ao vivo)
---------------------------------------------------------------------------
function hiddenFromPlayer(player, loc, target)
    local cam, fwd = cameraView(player)
    if not cam then return false end
    local point = { X = loc.X, Y = loc.Y, Z = loc.Z + CONFIG.TorsoOffset }
    local dot = forwardDot(cam, fwd, point)
    if dot < math.cos(math.rad(CONFIG.WalkerViewDeg)) then return true end
    local los = nil
    if alive(target) then los = puppetLos(player, loc, target) end
    if los == false then return true end
    return false
end

---------------------------------------------------------------------------
-- Reação a tiro do jogador: identifica o puppet mirado pela câmera
---------------------------------------------------------------------------
local function realCivilianCloser(player, cam, fwd, bestT, bestPerp)
    local cls = resolve(CONFIG.CivClass)
    if not valid(cls) then return false end
    local civs = actorsOfClass(cls)
    if not civs then return false end
    for _, civ in ipairs(civs) do
        if alive(civ) and not civIsDead(civ) then
            local l = locOf(civ)
            if l then
                local tr, perp = rayMetrics(cam, fwd, { X = l.X, Y = l.Y, Z = l.Z + CONFIG.TorsoOffset })
                -- Só suprime se o civil real está À FRENTE do puppet (tr menor), no raio e com
                -- LOS na mesma view do disparo.
                if tr > 0 and tr < bestT - CONFIG.ShotCivFrontEpsilon
                    and tr <= CONFIG.ShotRange and perp <= bestPerp then
                    local los = puppetLos(player, l, civ, cam)
                    if los ~= false then return true end
                end
            end
        end
    end
    return false
end

-- `cam`/`fwd` são a view CONGELADA do disparo (capturada no listener). Sem ela (evento antigo,
-- probe, recarga), calcula a câmera atual como fallback. Não recalcule no tick quando a view do
-- evento existir: recuo/movimento/virada entre o disparo e o tick fariam o alvo sair do raio.
local function findAimedPuppet(player, t, cam, fwd)
    if not (type(cam) == "table" and type(fwd) == "table") then
        cam, fwd = cameraView(player)
    end
    if not cam then return nil, "sem câmera" end
    local best = nil
    for path, rec in pairs(S.puppets) do
        local e = eligiblePuppet(path, t)
        if e then
            local pup = e.actor
            local loc = locOf(pup)
            if loc then
                local tr, perp = rayMetrics(cam, fwd, { X = loc.X, Y = loc.Y, Z = loc.Z + CONFIG.TorsoOffset })
                -- Tolerância cresce com a distância: 150 cm fixos são ~1,4° a 6 m, mas só 0,43°
                -- a 20 m. O cone de 4° evita perder o alvo por alguns pixels de erro; o teto de
                -- 400 cm impede que um tiro a 100 m selecione um NPC a 7 m do raio.
                local perpMax = CONFIG.ShotPerpMax
                if tr > 0 then
                    perpMax = math.min(CONFIG.ShotPerpFarMax,
                        math.max(perpMax, tr * math.tan(math.rad(CONFIG.ShotConeDeg))))
                end
                if tr > 0 and tr <= CONFIG.ShotRange and perp <= perpMax then
                    local los = puppetLos(player, loc, pup, cam)
                    if los ~= false then
                        local score = perp
                        if not best or score < best.score then
                            best = {
                                path = path, pup = pup, rec = e, loc = loc,
                                score = score, t = tr, perp = perp, los = los,
                            }
                        end
                    end
                end
            end
        end
    end
    if not best then return nil, "nenhum puppet no raio" end
    if realCivilianCloser(player, cam, fwd, best.t, best.perp) then
        return nil, "civil real mais perto do raio"
    end
    return best
end

-- Diagnóstico (API de teste): seleciona como o tiro selecionaria, com a view fornecida ou a
-- câmera atual, SEM promover nada. Retorna { path, perp, distance, los, cls } ou nil + motivo.
local function findAimedPuppetForView(cam, fwd)
    local player = getPlayer()
    if not player then return nil, "sem jogador" end
    if not (type(cam) == "table" and type(fwd) == "table") then
        cam, fwd = cameraView(player)
    end
    if not cam then return nil, "sem câmera" end
    refreshPuppets(true)
    local hit, why = findAimedPuppet(player, now(), cam, fwd)
    if not hit then return nil, why end
    return {
        path = hit.path,
        perp = hit.perp,
        distance = hit.t,
        los = hit.los,
        cls = classNameOf(hit.pup),
    }
end

local function panicQueue()
    local q = S.panicQueue
    if not q then q = {}; S.panicQueue = q end
    return q
end

-- Enfileira um puppet para reagir (fuga, ou morte quando é o alvo mirado). A fila é o que
-- permite a multidão inteira reagir sem dezenas de spawns no mesmo frame. `front` dá prioridade
-- ao alvo mirado; um item duplicado é só reposicionado.
local function enqueuePanic(path, kind, threat, cooldown, t, front)
    if not path then return false end
    local q = panicQueue()
    for i = 1, #q do
        if q[i].path == path then
            if front then
                -- O mesmo puppet já estava na fila como fuga; o tiro mirado promove a entrada
                -- para morte (senão ele fugiria em vez de cair).
                local item = q[i]
                if kind then item.kind = kind end
                if threat then item.threat = copyLoc(threat) end
                if cooldown then item.cooldown = cooldown end
                item.expiresAt = math.max(item.expiresAt, (t or now()) + CONFIG.PanicQueueTtlSec)
                if i > 1 then
                    table.remove(q, i)
                    table.insert(q, 1, item)
                end
            end
            return false, "dup"
        end
    end
    if #q >= CONFIG.PanicQueueMax then
        S.stats.panicDropped = (S.stats.panicDropped or 0) + 1
        return false, "full"
    end
    local item = {
        path = path,
        kind = kind or "flee",
        threat = copyLoc(threat),
        cooldown = cooldown or CONFIG.PanicPuppetCooldownSec,
        at = t or now(),
    }
    item.expiresAt = item.at + CONFIG.PanicQueueTtlSec
    if front then table.insert(q, 1, item) else q[#q + 1] = item end
    S.stats.panicQueued = (S.stats.panicQueued or 0) + 1
    return true
end

local function panicCandidatesAround(fromLoc, t, radius)
    local cands = {}
    for path, rec in pairs(S.puppets) do
        local e = eligiblePuppet(path, t)
        if e then
            local loc = locOf(e.actor)
            if loc then
                local d = dist3(loc, fromLoc)
                if d <= radius then
                    cands[#cands + 1] = { path = path, pup = e.actor, loc = loc, d = d }
                end
            end
        end
    end
    table.sort(cands, function(a, b) return a.d < b.d end)
    return cands
end

-- Promove até startN agora e enfileira o resto (até maxN). Devolve quantas promoções começaram.
-- `radius`/`startN`/`force` deixam a mira usar um susto curto sem gastar o cooldown global do tiro.
local function promotePanicAround(fromLoc, t, maxN, radius, startN, force)
    if not fromLoc then return 0 end
    if not force and t < (S.nextPanicAt or 0) then return 0 end
    if not mccReady() then return 0 end
    local player = getPlayer()
    if not player then return 0 end
    local ploc = locOf(player)
    if not ploc then return 0 end
    if dist3(ploc, fromLoc) > CONFIG.PanicMaxDistanceFromPlayer then return 0 end
    S.nextPanicAt = t + CONFIG.PanicGlobalCooldownSec

    radius = radius or CONFIG.PanicRadius
    maxN = maxN or CONFIG.PanicMaxPerShot
    local startCap = math.min(startN or CONFIG.PanicStartPerShot, maxN)
    local cands = panicCandidatesAround(fromLoc, t, radius)

    local n = 0
    for _, c in ipairs(cands) do
        if n >= startCap then break end
        if countActivePromotions() >= (CONFIG.MaxActive - CONFIG.PanicReserveSlots) then break end
        local ok, reason = startPromotion(c.pup, "flee", {
            threat = fromLoc,
            cooldown = CONFIG.PanicPuppetCooldownSec,
        })
        if ok then
            n = n + 1
        elseif reason == "max_active" or reason == "MCC indisponível/inativo" then
            local okQ, whyQ = enqueuePanic(c.path, "flee", fromLoc, CONFIG.PanicPuppetCooldownSec, t)
            if not okQ and whyQ == "full" and alive(c.pup) then
                S.stats.panicOverflow = (S.stats.panicOverflow or 0) + 1
                puppetScareFlee(c.pup, c.path)
            end
        end
        -- Falha permanente (WISO de missão, criança tratada pelo fallback, sem spawner já
        -- resolvido): não enfileira. O puppet foi protegido ou já reagiu pelo fallback.
    end

    local queued = 0
    for _, c in ipairs(cands) do
        if n + queued >= maxN then break end
        -- Revalida: o susto aplicado no laço acima já pôs cooldown no puppet.
        if not S.promotions[c.path] and eligiblePuppet(c.path, t) then
            local okQ, whyQ = enqueuePanic(c.path, "flee", fromLoc, CONFIG.PanicPuppetCooldownSec, t)
            if okQ then
                queued = queued + 1
            elseif whyQ == "full" and alive(c.pup) then
                -- Fila cheia: o puppet não pode ficar parado. O susto esconde e devolve em
                -- seguida — reação visível sem spawn e sem despovoar o cenário.
                S.stats.panicOverflow = (S.stats.panicOverflow or 0) + 1
                puppetScareFlee(c.pup, c.path)
            end
        end
    end

    if n > 0 then
        S.stats.panic = (S.stats.panic or 0) + n
        dbg(string.format("pânico: %d agora, %d na fila", n, queued))
    elseif queued > 0 then
        dbg(string.format("pânico: 0 agora (orçamento), %d na fila", queued))
    end
    return n
end

-- Drena a fila: no máximo PanicPerTick por tick, respeitando o teto de promoções e deixando
-- PanicReserveSlots livre para o alvo mirado de um próximo tiro.
local function drainPanicQueue(t)
    local q = S.panicQueue
    if not q or #q == 0 then return 0 end
    local started = 0
    local i = 1
    while i <= #q do
        local item = q[i]
        if t >= item.expiresAt then
            -- Não houve vaga dentro do TTL. O NPC não pode continuar imóvel: reage pelo fallback
            -- direto (morte para o alvo mirado; fuga/sumiço para a multidão).
            local rec = S.puppets[item.path]
            local pup = rec and rec.actor or nil
            if pup and alive(pup) and not S.promotions[item.path] then
                if item.kind == "death" then
                    puppetFallbackDown(pup, item.threat, "shot")
                else
                    puppetScareFlee(pup, item.path)
                end
            end
            table.remove(q, i)
            S.stats.panicExpired = (S.stats.panicExpired or 0) + 1
        elseif S.promotions[item.path] then
            table.remove(q, i)
        else
            local e = eligiblePuppet(item.path, t)
            if not e then
                table.remove(q, i)   -- morreu/sumiu/cooldown: não adianta insistir
            elseif started >= CONFIG.PanicPerTick then
                break
            elseif countActivePromotions() >=
                (CONFIG.MaxActive - (item.kind == "death" and 0 or CONFIG.PanicReserveSlots)) then
                break
            else
                local ok, reason = startPromotion(e.actor, item.kind, {
                    threat = item.threat,
                    from = item.threat,
                    cooldown = item.cooldown,
                })
                if ok then
                    started = started + 1
                    table.remove(q, i)
                    S.stats.panic = (S.stats.panic or 0) + 1
                elseif reason == "max_active" or reason == "MCC indisponível/inativo" then
                    i = i + 1
                else
                    table.remove(q, i)   -- permanente/protegido: não insiste
                end
            end
        end
    end
    if started > 0 then
        S.stats.panicDrained = (S.stats.panicDrained or 0) + started
        dbg(string.format("fila de pânico: %d drenada(s)", started))
    end
    return started
end

-- O puppet está vendo o jogador? A frente do ator precisa apontar para ele dentro de
-- NpcFovDeg. De costas/virado para outro NPC não toma medo da arma; o pânico de TIRO é outro
-- caminho (ouvir o disparo) e não usa este filtro.
local function puppetSeesPlayer(pup, player)
    local loc = locOf(pup)
    local ploc = locOf(player)
    local f = nil
    pcall(function() f = pup:GetActorForwardVector() end)
    if not (loc and ploc and type(f) == "table" and type(f.X) == "number") then return false end
    local dx, dy, dz = ploc.X - loc.X, ploc.Y - loc.Y, (ploc.Z + 40) - loc.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1 then return true end
    local dot = (dx * f.X + dy * f.Y + dz * f.Z) / len
    return dot >= math.cos(math.rad(CONFIG.NpcFovDeg))
end

-- Susto curto em volta de um alvo (arma apontada): só enfileira; o alvo principal já foi
-- promovido na hora. Devolve quantos entraram na fila. Só entra quem também vê o jogador.
local function enqueuePanicAround(center, t, maxN, radius, cooldown, threat, player)
    if not center then return 0 end
    local cands = panicCandidatesAround(center, t, radius)
    local n = 0
    for _, c in ipairs(cands) do
        if n >= maxN then break end
        if not S.promotions[c.path] and (not player or puppetSeesPlayer(c.pup, player)) then
            if enqueuePanic(c.path, "flee", threat or center, cooldown, t) then
                n = n + 1
            end
        end
    end
    return n
end

local function processPendingShot(t)
    local shot = S.pendingShot
    if not shot then return end
    if t - shot.at > CONFIG.ShotEventMaxAgeSec then
        S.pendingShot = nil
        return
    end
    if not CONFIG.React then
        S.pendingShot = nil
        return
    end
    local player = getPlayer()
    if not player or playerInCinematic(player) then
        S.pendingShot = nil
        return
    end
    if not mccReady() then
        S.pendingShot = nil
        return
    end

    -- Tiro do jogador: primeiro tenta a morte do alvo mirado. O evento entrega a posição do
    -- atirador/tiro, não o alvo; a view congelada no disparo é a fonte do "quem estava na mira"
    -- (recalcular a câmera no tick perderia alvos por recuo/movimento/virada).
    local panicFrom = shot.location
    local hitLoc = nil
    if shot.byPlayer and t >= (S.nextShotReactAt or 0) then
        local hit = findAimedPuppet(player, t, shot.cam, shot.fwd)
        if hit then
            -- O pânico da multidão deve ser em volta de QUEM levou o tiro (o impacto), não do
            -- cano: a multidão em volta do alvo é a que o jogador vê reagir.
            panicFrom = hit.loc
            hitLoc = hit.loc
            local ok, reason = startPromotion(hit.pup, "death", {
                from = shot.location,
                threat = shot.location,
                cooldown = CONFIG.ShotPuppetCooldownSec,
            })
            if ok then
                S.nextShotReactAt = t + CONFIG.ShotReactCooldownSec
                -- A morte do alvo é o susto: a multidão em volta dele foge na hora (2 imediatas)
                -- e o resto entra na fila; `force` porque o cooldown global já pode ter sido
                -- consumido pelo pânico de um tiro anterior no mesmo instante.
                promotePanicAround(hit.loc, t, CONFIG.PanicMaxPerShot, CONFIG.PanicRadius,
                    CONFIG.PanicStartPerShot, true)
                S.pendingShot = nil
                return
            elseif reason == "max_active" or reason == "MCC indisponível/inativo" then
                -- Sem vaga agora: prioriza a morte do alvo na fila (na frente de qualquer fuga).
                local okQ, whyQ = enqueuePanic(hit.path, "death", shot.location,
                    CONFIG.ShotPuppetCooldownSec, t, true)
                if not okQ and whyQ == "full" then
                    S.stats.shotFallback = (S.stats.shotFallback or 0) + 1
                    puppetFallbackDown(hit.pup, shot.location, "shot")
                end
            elseif reason ~= "WISO de missão" and reason ~= "WISO ilegível"
                and reason ~= "já promovido" and reason ~= "criança: fallback direto"
                and reason ~= "sem spawner" and reason ~= "spawn falhou"
                and reason ~= "sem ActorSpawner" then
                -- Falha permanente (sem world/posição): o alvo mirado não pode ficar imóvel.
                -- Os casos de spawner/criança acima já aplicaram o fallback dentro do
                -- startPromotion; chamar de novo tocaria a morte duas vezes.
                S.stats.shotFallback = (S.stats.shotFallback or 0) + 1
                puppetFallbackDown(hit.pup, shot.location, "shot")
            end
        end
    end

    -- Pânico da multidão (inclusive tiro de NPC, com throttle global). Para o tiro do jogador:
    -- alvo mirado, senão o ponto de impacto do trace da câmera (civil real/parede/carro),
    -- senão a posição do tiro e, por último, a do jogador.
    if shot.byPlayer and not hitLoc and shot.cam and shot.fwd then
        panicFrom = impactAt(player, shot.cam, shot.fwd) or panicFrom
    end
    local from = panicFrom or locOf(player)
    if from then
        promotePanicAround(from, t, CONFIG.PanicMaxPerShot, CONFIG.PanicRadius, CONFIG.PanicStartPerShot)
    end
    S.pendingShot = nil
end

local function tryThreatReaction(player, t)
    if not CONFIG.React then return end
    if t < (S.nextAimAt or 0) then return end
    if playerInCinematic(player) then return end
    if not mccReady() then return end
    local tags = tagNames(player)
    local weaponOut = tags[CONFIG.WeaponTag] == true
    local aiming = weaponOut and tags[CONFIG.AimTag] == true
    if not aiming and not (CONFIG.WeaponOutReact and weaponOut) then return end
    local range = aiming and CONFIG.AimRange or CONFIG.WeaponOutRange
    local coneDeg = aiming and CONFIG.AimConeDeg or CONFIG.WeaponOutConeDeg
    local coneNoLos = aiming and CONFIG.AimConeDegNoLos or CONFIG.WeaponOutConeDeg
    -- Mira/arma na mão contam como "combate recente" para o passeio, mesmo sem candidato.
    S.lastThreatAt = t
    -- Janela de varredura: marca ANTES de varrer, mesmo sem candidato, para não varrer todos
    -- os puppets a cada tick enquanto o jogador mantém a mira/arma na mão.
    S.nextAimAt = t + CONFIG.AimGlobalCooldownSec
    local cam, fwd = cameraView(player)
    if not cam then return end
    local ploc = locOf(player)
    if not ploc then return end

    local best = nil
    for path, rec in pairs(S.puppets) do
        local e = eligiblePuppet(path, t)
        if e then
            local pup = e.actor
            local loc = locOf(pup)
            -- Arma apontada/na mão só assusta quem está vendo o jogador.
            if loc and puppetSeesPlayer(pup, player) then
                local point = { X = loc.X, Y = loc.Y, Z = loc.Z + CONFIG.TorsoOffset }
                local tr = rayMetrics(cam, fwd, point)
                if tr > 0 and tr <= range then
                    local dot = forwardDot(cam, fwd, point)
                    local los = puppetLos(player, loc, pup)
                    -- los == false (bloqueado) descarta; só nil (trace indisponível) usa o cone
                    -- estreito de 8 graus.
                    if los ~= false then
                        local cone = math.cos(math.rad(los == nil and coneNoLos or coneDeg))
                        if dot >= cone then
                            local score = dot
                            if not best or score > best.score then
                                best = { path = path, pup = pup, rec = e, loc = loc, score = score }
                            end
                        end
                    end
                end
            end
        end
    end
    if not best then return end
    local ok, reason = startPromotion(best.pup, "flee", {
        threat = ploc,
        from = ploc,
        cooldown = CONFIG.AimPuppetCooldownSec,
    })
    if ok then
        S.stats.threat = (S.stats.threat or 0) + 1
        -- O grupo em volta do alvo mirado também se assusta (raio curto, 3 no máximo). Não gasta
        -- o cooldown global do tiro; a fila drena nos ticks seguintes.
        local n = enqueuePanicAround(best.loc, t, CONFIG.AimGroupMax, CONFIG.AimGroupRadius,
            CONFIG.AimPuppetCooldownSec, ploc, player)
        dbg(string.format("arma apontada: alvo promovido; %d no grupo enfileirado", n))
    elseif reason == "max_active" or reason == "MCC indisponível/inativo" then
        enqueuePanic(best.path, "flee", ploc, CONFIG.AimPuppetCooldownSec, t, true)
    end
end

---------------------------------------------------------------------------
-- "Sair para andar": 1 puppet fora de vista a cada 60-180 s
---------------------------------------------------------------------------
local function tryStartWalker(t)
    if not CONFIG.Walkers then return end
    if not mccActive() then return end
    S.nextWalkerAt = S.nextWalkerAt or (t + math.random(CONFIG.WalkerIntervalMin, CONFIG.WalkerIntervalMax))
    if t < S.nextWalkerAt then return end
    S.nextWalkerAt = t + math.random(CONFIG.WalkerIntervalMin, CONFIG.WalkerIntervalMax)
    if t - (S.lastShotAt or -1e9) < CONFIG.WalkerCombatQuietSec then return end
    if t - (S.lastThreatAt or -1e9) < CONFIG.WalkerCombatQuietSec then return end
    local m = mccApi()
    if m and type(m.isLooting) == "function" then
        local ok, looting = pcall(m.isLooting)
        if ok and looting == true then return end
    end

    local walkers = 0
    for _, p in pairs(S.promotions) do
        if p.kind == "walker" then walkers = walkers + 1 end
    end
    if walkers >= CONFIG.MaxWalkers then return end

    local player = getPlayer()
    if not player or playerInCinematic(player) then return end
    local ploc = locOf(player)
    if not ploc then return end

    local cands = {}
    for path, rec in pairs(S.puppets) do
        local e = eligiblePuppet(path, t)
        if e then
            local pup = e.actor
            local loc = locOf(pup)
            if loc then
                local d = dist3(loc, ploc)
                if d >= CONFIG.WalkerMinDist and d <= CONFIG.WalkerMaxDist
                    and hiddenFromPlayer(player, loc, pup) then
                    cands[#cands + 1] = { path = path, pup = pup, loc = loc, d = d }
                end
            end
        end
    end
    if #cands == 0 then return end
    -- Prefere o mais longe do jogador (menos chance de pop na tela), depois o mais perto do
    -- centro da faixa; embaralha levemente pelo caminho para não escolher sempre o mesmo.
    table.sort(cands, function(a, b)
        if a.d ~= b.d then return a.d > b.d end
        return a.path < b.path
    end)
    local startAt = math.random(math.min(3, #cands))
    for i = startAt, #cands do
        local c = cands[i]
        if startPromotion(c.pup, "walker", { cooldown = CONFIG.WalkerPuppetCooldownSec }) then
            return
        end
    end
end

---------------------------------------------------------------------------
-- Loop/tick
---------------------------------------------------------------------------
local function checkWorld()
    local world = getWorld()
    if not world then return false end
    local name = nil
    pcall(function() name = world:GetFullName() end)
    local addr = addrOf(world)
    -- Só reseta com TODOS os identificadores não-nil: uma leitura transitória de world/addr
    -- não pode limpar o estado e esquecer puppets/promoções válidos.
    if S.worldAddr and S.worldName and addr and name
        and (S.worldAddr ~= addr or S.worldName ~= name) then
        -- Troca de mapa: a engine já destruiu os atores; esquece sem tocar nos guardados.
        S.puppets = {}
        S.promotions = {}
        S.panicQueue = {}
        S.scares = {}
        S.pendingShot = nil
        S.nextWalkerAt = nil
        S.lastPuppetScanAt = nil
        log("mundo mudou: estado de puppets esquecido")
    end
    if addr and name then
        S.worldAddr, S.worldName = addr, name
    end
    return true
end

local function Tick()
    if not S.enabled then return end
    if not checkWorld() then return end
    local t = now()
    -- Renova o registro ANTES de avançar: puppetFor/civFor não podem decidir com dados de
    -- minutos atrás. As reações usam o mesmo registro (no máximo 3 s de idade).
    if CONFIG.React or CONFIG.Walkers or anyPromotions() then
        refreshPuppets(false)
    end
    refreshLiveCivs(t)
    advancePromotions(t)
    -- Drena a fila de pânico mesmo sem jogador válido (um respawn/morte não pode congelar a
    -- multidão já enfileirada; `startPromotion` valida o ator a cada item).
    drainPanicQueue(t)
    restoreScares(t)

    local player = getPlayer()
    if not player then return end

    processPendingShot(t)
    tryThreatReaction(player, t)
    tryStartWalker(t)
end

local function safeTick()
    local ok, err = pcall(Tick)
    if not ok then log("erro no tick: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- API pública / menu / barramento
---------------------------------------------------------------------------
-- Força as duas varreduras antes de uma operação manual (menu/API). Barato: só acontece em
-- desligar, restoreAll e promoteNearest, nunca no tick.
local function freshenActors()
    refreshPuppets(true)
    refreshLiveCivs(now(), true)
end

local function setEnabled(v)
    S.enabled = v == true
    if not S.enabled then
        freshenActors()
        local n = 0
        for path in pairs(S.promotions) do
            local promo = S.promotions[path]
            if promo then
                n = n + 1
                local civ = promoCiv(promo)
                -- Spawner de uma promoção ainda em "spawn"/"def" não pode ficar órfão e
                -- completar o spawn depois que o registro sumiu.
                if alive(promo.spawner) then
                    detachAndDestroySpawner(promo.spawner, civ)
                end
                local pup = puppetForCleanup(promo)
                if promo.kind == "death" and promo.phase == "dying" then
                    -- Já morreu como civil real: o corpo é do MCC; só remove o puppet escondido.
                    if alive(pup) then destroyPuppetClean(pup) end
                elseif civ and civIsDead(civ) then
                    -- Civil promovido morreu: não reexibe o puppet.
                    if alive(pup) then destroyPuppetClean(pup) end
                else
                    if civ then despawnCivil(civ) end
                    restorePuppetActor(promo, pup)
                end
                S.promotions[path] = nil
            end
        end
        S.pendingShot = nil
        S.panicQueue = {}
        restoreScares(now(), true)
        log("desligado" .. (n > 0 and ("; " .. n .. " promoção(ões) encerrada(s)") or ""))
    else
        S.nextWalkerAt = nil
        log("ligado")
    end
end

local function restoreAll()
    freshenActors()
    local paths = {}
    for p in pairs(S.promotions) do paths[#paths + 1] = p end
    local n = 0
    for _, path in ipairs(paths) do
        local promo = S.promotions[path]
        if promo then
            n = n + 1
            local civ = promoCiv(promo)
            if alive(promo.spawner) then
                detachAndDestroySpawner(promo.spawner, civ)
            end
            local pup = puppetForCleanup(promo)
            if promo.kind == "death" and promo.phase == "dying" then
                -- O civil já morreu: o corpo é do MCC (ragdoll/saque). Só some com o puppet.
                if alive(pup) then destroyPuppetClean(pup) end
            elseif civ and civIsDead(civ) then
                -- Não reexibe puppet de civil morto; o corpo fica para o MCC.
                if alive(pup) then destroyPuppetClean(pup) end
            else
                if civ then despawnCivil(civ) end
                restorePuppetActor(promo, pup)
            end
            S.promotions[path] = nil
        end
    end
    S.pendingShot = nil
    S.panicQueue = {}
    restoreScares(now(), true)
    S.nextWalkerAt = nil
    S.liveCivs = {}
    S.liveCivAt = 0
    S.liveCivsFailed = false
    return n
end

local function promoteNearest(kind)
    kind = kind or "walker"
    if kind ~= "walker" and kind ~= "death" and kind ~= "flee" then
        return nil, "kind inválido"
    end
    refreshPuppets(true)
    local player = getPlayer()
    if not player then return nil, "sem jogador" end
    local ploc = locOf(player)
    if not ploc then return nil, "jogador sem posição" end
    if kind == "walker" then
        if not mccActive() then return nil, "MCC inativo" end
    elseif not mccReady() then
        return nil, "MCC_API indisponível/inativo"
    end

    local list = {}
    for path, rec in pairs(S.puppets) do
        if not S.promotions[path] and alive(rec.actor) then
            local loc = locOf(rec.actor)
            if loc then
                list[#list + 1] = { path = path, rec = rec, pup = rec.actor, loc = loc, d = dist3(loc, ploc) }
            end
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)

    for _, c in ipairs(list) do
        local allowed = true
        if kind == "walker" then
            allowed = c.d >= CONFIG.WalkerMinDist and c.d <= CONFIG.WalkerMaxDist
                and hiddenFromPlayer(player, c.loc, c.pup)
        else
            allowed = c.d <= CONFIG.ShotRange
        end
        if allowed then
            local ok, promo = startPromotion(c.pup, kind, {
                from = ploc,
                threat = ploc,
                cooldown = kind == "walker" and CONFIG.WalkerPuppetCooldownSec or CONFIG.ShotPuppetCooldownSec,
            })
            if ok then return promo end
        end
    end
    return nil, "nenhum puppet elegível"
end

local function census()
    refreshPuppets(true)
    local characters = actorsOfClass(resolve(CONFIG.CharacterClass)) or {}
    local puppets = {}
    for _, rec in pairs(S.puppets) do
        if alive(rec.actor) then puppets[#puppets + 1] = rec.actor end
    end
    local wisos = actorsOfClass(resolve(CONFIG.WiClass)) or {}
    local out = {
        characters = #characters,
        classes = classNamesOf(characters),
        puppets = #puppets,
        puppetClasses = classNamesOf(puppets),
        wisos = #wisos,
        wisoClasses = classNamesOf(wisos),
        promotions = countActivePromotions(),
        panicQueue = S.panicQueue and #S.panicQueue or 0,
        stats = S.stats,
    }
    log(string.format("censo: %d Character(s), %d puppet(s), %d WISO(s), %d promoção(ões), %d na fila",
        out.characters, out.puppets, out.wisos, out.promotions, out.panicQueue))
    return out
end

-- Teste ao vivo: dispara o pânico como um tiro faria, sem precisar atirar. Devolve quantas
-- promoções começaram; o resto entra na fila e é drenado pelo tick.
local function panicAround(loc, radius, maxN)
    if type(loc) ~= "table" then return 0 end
    return promotePanicAround(loc, now(), maxN or CONFIG.PanicMaxPerShot,
        radius or CONFIG.PanicRadius, CONFIG.PanicStartPerShot, true)
end

_G.MafiaAmbient = {
    CONFIG = CONFIG,
    State = S,
    Tick = Tick,
    SetEnabled = setEnabled,
    census = census,
    promoteNearest = promoteNearest,
    restoreAll = restoreAll,
    promotionCiv = promotionCiv,
    panicAround = panicAround,
    queueSize = function() return S.panicQueue and #S.panicQueue or 0 end,
    -- Diagnóstico da seleção de tiro com view explícita (ou a câmera atual se nil). Não promove.
    findAimedPuppetForView = findAimedPuppetForView,
    testShotView = findAimedPuppetForView,
    stats = S.stats,
}

-- Barramento MFR: uma inscrição por dono; recarregar substitui. O callback só guarda o último
-- tiro — a varredura cara roda no tick, nunca dentro do hook do AggregateHits do MCC.
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.on) == "function" then
        bus.on("shots_fired", "MafiaAmbient", function(data)
            if not S.enabled or type(data) ~= "table" then return end
            local loc = copyLoc(data.location)
            S.lastShotAt = now()
            if CONFIG.React then
                -- Um tiro do jogador não pode ser encoberto por fogo cruzado de NPC no mesmo
                -- tick: o pendente de jogador tem prioridade; NPC só ocupa a janela vazia.
                local pending = S.pendingShot
                if data.byPlayer == true or not (pending and pending.byPlayer) then
                    -- A view é congelada AQUI, no instante do disparo (o MCC emite no
                    -- AggregateHits). O tick pode rodar até 500 ms depois; recalcular a câmera
                    -- ali perdia o alvo por recuo, movimento ou virada da mira.
                    local cam, fwd = nil, nil
                    if data.byPlayer == true then
                        local player = getPlayer()
                        if player then cam, fwd = cameraView(player) end
                    end
                    S.pendingShot = {
                        location = loc,
                        byPlayer = data.byPlayer == true,
                        at = now(),
                        cam = cam,      -- tabelas Lua de números; sem UObject
                        fwd = fwd,
                    }
                end
            end
        end)
    end
end

-- Menu F12 (MafiaFreeRide). A mudança vale no próximo tick (<= 500 ms).
do
    local bus = rawget(_G, "MFR")
    if type(bus) == "table" and type(bus.registerModule) == "function"
        and not _G.MAFIAAMBIENT_TEST_MODE and not S.menuRegistered then
        S.menuRegistered = true
        bus.registerModule({
            id = MODULE_ID,
            name = T("Puppets ambientes", "Ambient puppets"),
            isEnabled = function() return S.enabled == true end,
            setEnabled = setEnabled,
            options = {
                {
                    id = "react", name = T("Reagir a tiros/ameaça", "React to gunfire/threats"), kind = "bool",
                    get = function() return CONFIG.React == true end,
                    set = function(v) CONFIG.React = v == true end,
                },
                {
                    id = "walkers", name = T("Sair para andar", "Go out walking"), kind = "bool",
                    get = function() return CONFIG.Walkers == true end,
                    set = function(v) CONFIG.Walkers = v == true end,
                },
                {
                    id = "logs", name = "Logs", kind = "bool",
                    get = function() return CONFIG.Logs == true end,
                    set = function(v) CONFIG.Logs = v == true end,
                },
            },
        })
    end
end

-- Loop próprio com cancelamento por geração (recarga por dofile cancela o anterior).
if not _G.MAFIAAMBIENT_TEST_MODE then
    if _G.MAFIAAMBIENT_loop then pcall(CancelDelayedAction, _G.MAFIAAMBIENT_loop) end
    local gen = {}
    _G.MAFIAAMBIENT_loopGen = gen
    local handle
    handle = LoopInGameThreadWithDelay(CONFIG.UpdateIntervalMs, function()
        if _G.MAFIAAMBIENT_loopGen ~= gen then
            if handle then pcall(CancelDelayedAction, handle) end
            return true
        end
        safeTick()
        return false
    end)
    _G.MAFIAAMBIENT_loop = handle
end

-- Se a recarga encontrou promoções de uma instância anterior com o módulo desligado, fecha
-- tudo: nada de puppet escondido sem dono.
if not S.enabled and countActivePromotions() > 0 then
    local n = restoreAll()
    log("módulo desligado: " .. n .. " promoção(ões) encerrada(s) na carga")
end

log("carregado (" .. (S.enabled and "ligado" or "desligado") .. "; menu F12)"
    .. (_G.MAFIAAMBIENT_TEST_MODE and " (modo de teste: sem loop)" or ""))
