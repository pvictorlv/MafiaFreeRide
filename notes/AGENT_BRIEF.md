# Briefing comum para agentes de modding (Mafia: The Old Country)

Leia inteiro antes de começar. Tudo aqui foi verificado.

## Situação

- Jogo: Mafia: The Old Country, UE 5.4 compilado com Clang, Denuvo. Codinome interno **Nero**;
  módulos do estúdio com prefixo **H13** (Hangar 13).
- **UE4SS v4.0.0 funciona** (com assinaturas próprias em `ue4ss-config/`). Lua mods rodam, `RegisterHook`
  funciona, `ExecuteInGameThread` funciona (EngineTick e ProcessEvent disponíveis).
  Não disponível: `RegisterCustomEvent` (falta ProcessLocalScriptFunction).
- O jogo está aberto. O usuário foi instruído a entrar no **Free Ride** (mundo aberto sem missão).
  Antes de testar ao vivo, confira o mundo carregado (ver abaixo). Se ainda estiver no menu
  (`/Game/Nero/Maps/Frontend/...`), faça a pesquisa estática e cheque de novo a cada poucos minutos.
- Workspace: `E:\MafiaTOC-Modding` (veja `README.md`).

## Ponte de comandos (execução ao vivo dentro do jogo)

```
python E:\MafiaTOC-Modding\scripts\bridge.py -c <canal> "código lua"
python E:\MafiaTOC-Modding\scripts\bridge.py -c <canal> -f arquivo.lua -t 120
```

- Cada agente usa **só o seu canal** (informado no seu prompt). O código roda no game thread.
- Ambiente: `print` (vai para a resposta), `props(objOuClasse, comValores)` lista propriedades com
  offset (e valores se `comValores`), `funcs(objOuClasse, pararEm)` lista UFunctions da hierarquia,
  `cls(obj)` mostra a hierarquia de classes, `path(obj)` o nome completo, `UEHelpers`
  (`GetPlayer()`, `GetPlayerController()`, `GetWorld()`, `GetGameplayStatics()`, `GetKismetMathLibrary()`...),
  e toda a API global do UE4SS (`FindFirstOf`, `FindAllOf`, `StaticFindObject`, `LoadAsset`,
  `RegisterHook`, `NotifyOnNewObject`, `StaticConstructObject`...).
- Estado global persiste entre chamadas (`_G`). Use um prefixo próprio nas suas globais
  (ex.: `_G.TRAFFIC_x`) e proteja `RegisterHook` contra registro duplicado.
- Documentação da API Lua: `E:\SteamLibrary\steamapps\common\Mafia The Old Country\MafiaTheOldCountry\Binaries\Win64\ue4ss\Docs\lua-api\`
  e as anotações em `...\ue4ss\Mods\shared\Types.lua`. Exemplos de mods em `...\ue4ss\Mods\`.
- Chamar UFunction: `obj:NomeDaFuncao(args)`. Structs viram tabelas Lua (`{X=..,Y=..,Z=..}`).
  Parâmetros out em hooks: `Param:get()`/`Param:set()`.
- Mundo atual: `print(path(UEHelpers.GetWorld()))`.

## Material de pesquisa estática

- SDK C++ (todas as classes nativas, com offsets): `E:\MafiaTOC-Modding\dumps\sdk\CXXHeaderDump\*.hpp`
  (`Nero.hpp`, `NeroAI.hpp`, `H13Vehicles.hpp`, `H13InteractionSystem.hpp`, `H13Health.hpp`,
  `H13NPCReactions.hpp`, `H13DamageReactions.hpp`, `H13CapsuleChar.hpp`, `H13GAS.hpp`, `NeroWeapons.hpp`,
  `H13AICore.hpp`, `H13DynamicTargeting.hpp`, `H13MissionSystem.hpp` etc.). Gerado no menu: só tem classes
  **nativas**. Classes Blueprint aparecem ao vivo depois que o mundo carrega.
- Tipos Lua: `E:\MafiaTOC-Modding\dumps\sdk\luatypes\`.
- Lista dos 152 mil assets do jogo: `E:\MafiaTOC-Modding\extracted\filelists\ALL_assets.txt`
  (caminhos `../../../MafiaTheOldCountry/Content/X` = `/Game/X`). Blueprints em `/Game/Nero/...`
  (ex.: `Nero/Abilities/Vehicle/`). Animações: `notes/animations.md`.
- Classes já vistas: `ANeroVehicleSpawner`, `ANeroNPCSpawner`, `ANeroCrowdSpawner`, `ANeroSpawnGroup`,
  `ANeroActorSpawner`, `AH13RoadmapRoad`/`AH13RoadmapPartBase` (malha de ruas), `ANeroCivilianCharacter`,
  `AH13CivilianController`, `AH13CrowdCharacterBase`, `UH13NPCSpawnTemplate`, `UH13CharacterSpawnTemplate`.
- Paks: chave AES via `python -I scripts\find_aes_key.py` com o jogo aberto (não fica no repositório), ferramentas em `tools/`
  (retoc, repak). Normalmente não precisa: prefira inspecionar ao vivo.

## ATENÇÃO: UObject inválido derruba o jogo

`pcall` **não** protege contra access violation. Chamar qualquer método (`GetClass`, `GetFullName`,
propriedade, UFunction) num UObject inválido ou nulo crasha o jogo (já aconteceu uma vez).
Sempre: `local p = UEHelpers.GetPlayer(); if not valid(p) then print("sem player") return end`.
A ponte expõe `valid(obj)`; os helpers `path`, `cls`, `props`, `funcs` já conferem validade.
O mesmo vale nos mods: cheque `obj and obj:IsValid()` antes de cada uso, inclusive de objetos
guardados de iterações anteriores (atores podem ter sido destruídos).

### Lições dos crashes

- 17:19: `GetClass()` num jogador inválido no menu.
- 18:30: `RemoveLooseGameplayTags` com um `FGameplayTagContainer` montado à mão numa tabela Lua.
  **Não monte structs complexos à mão** (tag containers, handles, structs com arrays/sets internos).
  Obtenha-os pela API do jogo (`BlueprintGameplayTagLibrary`: `MakeLiteralGameplayTag`,
  `MakeGameplayTagContainerFromTag`, ou um container lido de um objeto) e teste numa chamada só de
  leitura antes de passar para uma função que escreve.
- 18:46: `FindAllOf` crashou dentro do UE4SS (`UObjectBase::IsA` em `IsValidObjectForFindXOf`, pilha
  decodificada com `scripts/symbolize.py`). Foi chamado de um callback Lua (loop/hook) enquanto atores
  morriam ou eram removidos. **Proibido `FindAllOf`/`FindFirstOf` em código que roda repetidamente**
  (loops, hooks, ticks dos mods). Use `UEHelpers.GetGameplayStatics():GetAllActorsOfClass(world, classe, out)`
  (iteração segura da engine; teste o formato do parâmetro de saída numa leitura primeiro), ou mantenha
  referências aos atores que o próprio mod criou/recebeu por hook/`NotifyOnNewObject`, sempre com `valid()`.
  `FindAllOf` só em comandos pontuais de investigação.
- 19:35: crash no **GC da engine** (não no UE4SS): o tráfego guardava ponteiros de `UClass` em cache sem
  mantê-las vivas; a engine descarregou a classe, um spawner foi criado com ela e o GC seguinte percorreu
  memória liberada. **Nunca guarde UClass/UObject carregado por `LoadAsset`/`StaticFindObject` em cache
  sem fixá-lo** (root set / ObjectLibrary com RootSet) ou sem buscar de novo a cada uso recusando
  `Unreachable`. `valid()` pode dar true para objeto já condenado pelo GC.
- 19:56: crash em `StaticFindObject` (UE4SS `FindObject → ObjectSearcherSlowInternal → ForEachUObject`)
  chamado de um loop/timer Lua enquanto um ator era destruído. **Neste jogo `StaticFindObject` varre
  todos os objetos** (falta a FUObjectHashTables; um agente está resolvendo). Até segunda ordem, trate
  `StaticFindObject`/`FindObject`/`LoadAsset` como `FindAllOf`: nunca em código repetido. Faça cache
  **permanente** de classes e CDOs `/Script/...` (vivem o processo inteiro) na primeira busca; para
  assets `/Game/...` siga a regra do GC acima (fixar ou não guardar).
- **20:10: FUObjectHashTables ativa** (assinatura própria, `[HashTables] Self test passed`). As buscas do
  UE4SS (`StaticFindObject`/`FindObject`/`FindFirstOf`/`FindAllOf`) agora usam o hash da engine em vez de
  varrer o GUObjectArray. Continua valendo: cache de classes/CDOs `/Script`, fixar assets `/Game`
  guardados, e nada de buscas em loops apertados (custo e objetos em destruição).
- 20:27: crash de novo em `ForEachUObject`, mesmo com a tabela de hash ativa. Comando da ponte fez
  `StaticFindObject` de classes BP `/Game/...` **não carregadas**: quando o hash não acha, o UE4SS cai na
  varredura lenta de todos os objetos. **`StaticFindObject`/`FindObject` só para objetos que com certeza
  existem** (classes `/Script` nativas, CDOs `/Script`). Para assets `/Game` use `LoadAsset` (carrega pela
  engine) uma vez, e fixe. Nunca use `StaticFindObject` como teste de "está carregado?".
- 20:31: `e.Action:GetFName()` em campo de struct nulo (InputMapping). `valid()` vale também para
  UObjects dentro de structs/arrays.
- 20:46: string Lua passada como parâmetro **TSoftObjectPtr/SoftObjectReference** de UFunction
  (`Conv_SoftObjectReferenceToString("...")`): `push_softobjectproperty` crashou. **Nunca passe string,
  tabela ou nil para parâmetro soft object/soft class.** Só passe um valor desse tipo lido do próprio jogo,
  ou evite a função. Antes de chamar uma UFunction, confira no SDK o tipo de cada parâmetro.
- **22:58: crash em `UObjectBase::setup_member_functions`** — duas práticas perigosas na mesma janela:
  (a) `LoadAsset('/Game/Nero/Vehicles/BP_Garage')` (caminho de PACOTE, sem o objeto) + `funcs(a,'Object')`;
  (b) `ForEach` com callback Lua num **TMap do jogo** (`BP_FastTravelManager.TeleportLocations`),
  reproduzido isoladamente depois pelo agente do mapa; `tl:Find(...)` também travou. Regras:
  **`LoadAsset` só com o caminho completo do objeto** (`.../Pacote.Objeto_C`); **nunca** chame
  `funcs`/`props`/`path`/`GetClass` num objeto sem `valid()` e sem confirmar o tipo (classe, CDO, ator,
  pacote); `funcs` só em UClass/CDO/ator válido; **não itere TMap do jogo por `ForEach`/`Find` com
  callback Lua**. FHitResult/structs de trace: não monte à mão (ver regra de structs).
- **2026-11-27 14:17: crash em `UStruct::setup_member_functions` (leitura em 0x40)**, canal u:
  `c = c:GetSuperStruct()` em loop até `if not s then break end`. No topo da cadeia o UE4SS devolve
  um objeto **inválido, não `nil`**, e a próxima chamada (`GetFullName`/`GetSuperStruct`) derruba o
  jogo. Regra: em qualquer subida de hierarquia, pare com `if not (s and s:IsValid()) then break end`
  (ou use `valid()`); nunca teste só `nil`.
- **2026-11-27 15:41: crash em `luaH_getshortstr` (leitura em 0xffffffffffffffff)**, estado
  MafiaFreeRide, sem comando da ponte em curso (o último foi 15:40:33). Pilha:
  `process_delayed_actions` (loop do game thread) → pcall → pcall → `call_ufunction_from_lua` →
  `push_structproperty` → `convert_struct_to_lua_table` → `luaH_set`. Uma função que devolve struct
  (ex.: `K2_GetActorLocation`) teve o retorno convertido numa tabela Lua corrompida. Na hora: o
  MafiaInteriors recém-carregado lia a posição de todas as `BP_Door_C` carregadas a cada 3 s (o
  jogador estava a 58 m do Galante Bar) e o usuário atropelava civis (dezenas de eventos de
  combate/polícia por segundo). Causa não isolada; o formato bate com a varredura de portas e
  também com outros módulos. Mitigação no MafiaInteriors: filtro pelo nome da classe antes de ler
  posição, varredura a cada 15 s, uma leitura da posição do jogador por ciclo. Regra: **não leia
  posição (ou outro struct) de dezenas de atores por ciclo**; filtre por nome primeiro.
- **2026-11-27 18:03: crash em `push_nameproperty` (leitura em 0x70)** na GameThread, em
  `call_ufunction_from_lua` dentro de um `pcall` da ponte. A sonda chamou
  `UNeroFactionSubsystem:GetAttitudeTowards(a, b)` com strings Lua nos parâmetros `FName`
  (`const FName&`); o UE4SS quebrou convertendo a string. O `MafiaPolice.ClearAll` anterior
  terminou (log próprio). Regra: **nunca passe string crua para parâmetro `FName`**; use
  `FName("...")` (ou evite a função). `pcall` não pega access violation. Nota:
  `notes/crash-2026-11-27-1803.md`; dump em `production/qa/evidence/crash-2026-11-27-1803/`.
- A ponte agora **recusa comandos quando não há jogador válido** (menu/carregando); responda
  "RECUSADO..." Para comandos que não tocam no mundo, inclua o texto `--menu-ok` em qualquer lugar do
  código (por exemplo como comentário no fim; não como primeiro argumento do bridge.py).
- Todo comando executado é registrado em `E:\MafiaTOC-Modding\bridge\exec.log` antes de rodar.
- **2026-11-28 18:22 (e 12:24, e provavelmente 27/11 15:41): heap Lua corrompido por thread
  async.** O minidump mostrou uma thread `update_async` executando Lua (`ExecuteWithDelay` →
  `ExecuteInGameThread` → `luaL_ref`) enquanto o game thread crashava num `lua_rawget`.
  **Proibido `ExecuteWithDelay`, `ExecuteAsync` e `LoopAsync`**, inclusive como atraso antes de
  `ExecuteInGameThread`; use `ExecuteInGameThreadWithDelay`/`LoopInGameThreadWithDelay`.
  Nota: `notes/crash-2026-11-28-1822.md`.
- Depois de um crash o jogo volta para o menu e o usuário precisa entrar no Free Ride de novo:
  cada crash custa tempo dele. Toda escrita no estado do jogo deve ser precedida de uma leitura que
  confirme tipos e valores.

## Canais exclusivos e trava do jogador (21:20, obrigatório)

- Canais (atualizado 21:35, fase 2): **x** tráfego, **y** MafiaGarage, **w** MafiaEconomy, **v** MafiaWorld (clima; dano de veículos encerrado) e
  **u** menu (MafiaMenu), **z** coordenador; estado MafiaDevTools: **a** coordenador,
  **g** polícia, **h** clima. Nunca use o canal de outro agente.
- **Trava do jogador:** só quem tem a trava pode teleportar/mover o jogador, mudar a câmera ou colocá-lo
  num carro. Arquivo `E:\MafiaTOC-Modding\bridge\player.lock` com uma linha `<agente> <epoch_expira>`.
  Para pegar: se não existe, ou expirou, escreva o seu (validade máx. 180 s; renove se precisar). Ao
  terminar, apague. Sem a trava, não toque no jogador; leia apenas. A rede de segurança do tráfego (que
  devolve o jogador ao chão) continua valendo para todos.

## RAM apertada (23:00, 2026-11-26)

A máquina rodou o jogo com ~14 GB e pouca folga; a sessão já foi fechada uma vez por pressão de RAM.
Use comandos **leves e um teste pesado por vez**: evite `LoadAsset` em lote, `GetAllActorsOfClass` de
classes amplas e varrer blackboards/tags de dezenas de atores num único comando. Quebre diagnósticos em
comandos pequenos e leia o resultado antes do próximo.

## Jogo fora de foco (21:15)

O jogo **pausa sozinho quando a janela perde o foco** (o usuário no terminal). Até 21:15 vários testes
ao vivo rodaram num mundo pausado (carros sem andar, dismount sem terminar, NPCs parados). Agora
`scripts/focus_watch.ps1` (rodando em segundo plano) cria `bridge/unfocused` enquanto o jogo não está em
foco e o módulo `keepalive` do MafiaDevTools despausa nesse caso. Antes de concluir que "não funciona ao
vivo", confira `UEHelpers.GetGameplayStatics():IsGamePaused(world)`.

## Integração (estado atual, a partir de 19:30)

- Os mods rodam instalados num único mod, **MafiaFreeRide** (`mods/lua/MafiaFreeRide/Scripts/main.lua`),
  que carrega no mesmo estado Lua as cópias geradas por `scripts/build-freeride.ps1`:
  `civilian_combat.lua`, `car_theft.lua`, `traffic.lua`. **Edite só os originais**
  (`mods/lua/<Mod>/Scripts/main.lua`) e rode o build depois.
- O MafiaFreeRide corrige o `UEHelpers` (GetWorld/GetPlayer/GetPlayerController sem FindAllOf).
  Use sempre `UEHelpers.GetPlayer()`/`GetWorld()` pela tabela, na hora do uso.
- **Canais da ponte no estado real dos mods: x, y, z** (o canal define qual estado Lua executa:
  a..h = MafiaDevTools, x..z = MafiaFreeRide). Pelos canais x/y/z você enxerga `_G.MCC_API`,
  `_G.MafiaTraffic`, `_G.CARTHEFT` dos mods instalados.
- APIs públicas entre mods (resolva com `rawget(_G, ...)` na hora de usar):
  - `_G.MCC_API` (combate a civis): `fleeFrom`, `panicAround`, `panicCivilian`, `killCivilian`, `suspendCivilianFreeze`;
  - `_G.MafiaTraffic`: `ReleaseVehicle`, `IsTrafficVehicle`, `IsTrafficDriver`, `ClearAll`, `State`, `Config`;
  - `_G.CARTHEFT`: estado do roubo, `_G.CARTHEFT_job`.
- **Barramento de eventos** `_G.MFR` (criado pelo MafiaFreeRide antes dos módulos):
  `_G.MFR.on(evento, dono, fn)` (uma inscrição por dono; recarregar substitui) e `_G.MFR.emit(evento, dados)`
  (ouvintes rodam em pcall). Eventos: `civilian_killed {victim, cause, location}`, `shots_fired {location}`,
  `car_stolen {vehicle, driver, location}`, `civilian_threatened {victim, location}`.
  Emita com `local bus = rawget(_G, "MFR"); if bus then bus.emit(...) end`.
  **Nunca passe UObjects que serão usados depois de forma assíncrona sem revalidar** (o ouvinte deve checar `valid()`).
- **Recarga automática DESLIGADA (19:50).** A recarga automática do UE4SS (ao salvar arquivo do mod)
  congelou o jogo às 19:37:38. Agora o build **não** recarrega nada no jogo. Ainda assim, todo módulo que
  cria atores deve, ao carregar, achar os seus por tag (uma vez, via `GetAllActorsOfClass` + `ActorHasTag`)
  e readotá-los ou destruí-los, porque o jogo pode reiniciar com o mod em outro estado.
  **Nunca use Ctrl+R nem RestartMod.**
- **Recarregar o seu módulo** no estado real sem reiniciar o jogo (único jeito): rode o build e então, pelo seu canal
  x/y/z, `dofile('E:/SteamLibrary/steamapps/common/Mafia The Old Country/MafiaTheOldCountry/Binaries/Win64/ue4ss/Mods/MafiaFreeRide/Scripts/<modulo>.lua')`.
  Todo módulo precisa ser seguro para recarga: sem duplicar teclas (flag em `_G` + despacho via tabela
  global), cancelando o loop anterior (handle em `_G` + `CancelDelayedAction`) e preservando ou limpando
  o estado de forma consistente.
- Teclas em uso (não reutilize): **F12** (menu de mods; com ele aberto: setas, Enter, Esc), **E** (roubar carro
  olhando para ele; saquear corpo olhando para ele), Ctrl+F5..F8 (MafiaDevTools), Ctrl+Numpad (UE4SS),
  `~`/F10 (console). Módulos **não** registram teclas de liga/desliga: tudo pelo menu (`_G.MFR.registerModule`).
  `_G.MafiaMenu.IsOpen()` diz se o menu está aberto (ele trava o movimento do jogador).
- **Cada agente edita só os arquivos do seu escopo.** Precisa de mudança em outro mod? Peça ao coordenador.

## Menu de mods (F12) e config.ini (decisão do coordenador, 20:30)

Pedido do usuário: em vez de um atalho por mod, um menu que abre com **F12** e liga/desliga tudo,
persistido num ini. Arquitetura (todos os módulos seguem):
- `MafiaFreeRide/Scripts/main.lua` carrega `config.ini` (em `...\ue4ss\Mods\MafiaFreeRide\config.ini`,
  seções por id de módulo) **antes** dos módulos e expõe em `_G.MFR`:
  - `MFR.getSetting(moduleId, key, default)` / `MFR.setSetting(moduleId, key, value)` (setSetting grava o ini);
  - `MFR.registerModule(def)` com `def = { id, name, isEnabled=fn, setEnabled=fn(bool),
    options = { {id, name, kind="bool"|"choice", values={...} (choice), get=fn, set=fn(v)}, ... } }`.
    Registrar de novo o mesmo id substitui (recarga segura).
- Cada módulo: lê o estado inicial com `getSetting` (ex.: `enabled`, `missions`, `density`), aplica, e se
  registra. Quando o menu muda algo, o módulo aplica na hora (`setEnabled`/`set`) e o valor é gravado.
- **Os módulos não registram mais teclas de liga/desliga** (saem Ctrl+F9, Ctrl+F11, Ctrl+F12, Shift+F9,
  Shift+F11). A tecla **E** (roubar carro / saquear corpo) continua, é ação de jogo.
- O menu (módulo `menu.lua`, fonte em `mods/lua/MafiaMenu/Scripts/main.lua`) desenha a lista de módulos e
  opções, F12 abre/fecha, navegação por setas, Enter/←/→ alternam.

## Política de missões (decisão do coordenador)

Os mods valem no Free Ride e também nas missões da história, com salvaguardas:
- Nunca agir durante cinemáticas/cutscenes, sequências roteirizadas ou quando o input do jogador estiver
  bloqueado pelo jogo.
- Nunca afetar atores relevantes para a missão: NPCs e veículos referenciados pelo sistema de missão,
  criados por spawners de missão, com tags/flags de missão, ou que não sejam civis comuns do mundo vivo.
  Na dúvida, não afete (falso negativo é aceitável; quebrar missão não é).
- Tráfego em missão: densidade menor e suspenso perto de objetivos e de sequências de veículo da missão.
- Cada mod expõe na CONFIG um interruptor separado para missões (padrão ligado, exceto onde o seu
  relatório justificar o contrário).

## Regras (obrigatórias, o jogo é compartilhado por vários agentes ao mesmo tempo)

1. **Não feche, não reinicie, não mande teclas** para o jogo. Não use Ctrl+R. Não mexa nos arquivos de
   `...\Binaries\Win64\ue4ss\` nem em `mods/lua/MafiaDevTools`.
2. Prototipe pela ponte. Chamadas leves: evite `FindAllOf("Object")`/`FindAllOf("Actor")` em loop;
   prefira classes específicas.
3. Se o jogo travar ou fechar (bridge.py dá timeout e `tasklist` não mostra `MafiaTheOldCountry.exe`),
   **pare os testes ao vivo**, anote o último comando (provável causa) e termine o trabalho estaticamente.
   Não relance o jogo.
4. Antes de qualquer ação ao vivo que mude o mundo (spawn, dano, possuir pawn), teste numa escala
   mínima (1 ator) e confirme o efeito lendo estado de volta. Limpe o que criou (destrua atores de teste).
5. Não chame funções de save, de missão ou de progressão (H13SaveGame, H13MissionSystem, entitlements).

## Entrega

- Mod Lua em `E:\MafiaTOC-Modding\mods\lua\<NomeDoMod>\Scripts\main.lua` (+ módulos extras se quiser)
  e um `enabled.txt` vazio. **Não** instale nem ligue o mod no jogo; eu integro no final.
- Padrões do mod: tabela `CONFIG` no topo (valores ajustáveis), log com prefixo `[<NomeDoMod>]`,
  tudo que toca o jogo dentro de `pcall` com log do erro, nenhum loop pesado por frame
  (use `LoopInGameThreadWithDelay` com intervalo >= 250 ms), uma tecla para ligar/desligar
  (escolha F-keys com Ctrl/Shift que não conflitem: MafiaDevTools usa Ctrl+F5..F8, UE4SS usa Ctrl+R,
  Ctrl+Numpad e `~`/F10). O mod deve funcionar mesmo carregando antes do mundo (aguarde o jogador
  existir) e sobreviver a troca de mapa.
- O código final deve ter sido **exercitado ao vivo pela ponte** (o mesmo código ou o núcleo dele),
  com o resultado observado registrado.
- Notas em `E:\MafiaTOC-Modding\notes\<feature>.md`: classes/funções/propriedades relevantes com
  offsets, o que foi verificado ao vivo e como, o que não funcionou e por quê, limitações conhecidas,
  e passos de teste manual para o usuário.
- Resposta final curta: o que funciona (verificado), o que é suposição, arquivos criados, teclas.
