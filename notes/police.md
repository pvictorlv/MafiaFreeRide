# Polícia e nível de procurado (MafiaPolice)

Mod: `mods/lua/MafiaPolice/Scripts/main.lua` (+ `enabled.txt`). Arquivo único. Não instalado: será um
módulo do MafiaFreeRide. Testes pela ponte em `mods/lua/MafiaPolice/tests/`.

- Liga/desliga, missões, indicador e dificuldade pelo **menu F12** (`_G.MFR.registerModule`, id `police`,
  persistido no `config.ini`). O Ctrl+F12 saiu. Começa ligado.
- Vale no **Free Ride** (`Progression.Mode.FreeRide`). Nas missões fica **desligado por padrão**
  (`CONFIG.ActiveInMissions = false`); ver "Missões".
- Loop de 500 ms. Nenhum `FindAllOf`/`FindFirstOf` no mod. `StaticFindObject`/`LoadAsset` só uma vez
  por caminho (cache permanente de `/Script`, falha guardada) ou na pré-carga das classes ao ativar.

## Resumo do que foi verificado ao vivo (26/11, canal g, NeroWorld, Free Ride)

| Etapa | Estado |
|---|---|
| Carabinieri spawnáveis | **Verificado**: `BP_Spawner_Char_Guarda_Pistolero` cria `BP_Carabinieri_Pistolero_C` (`> BP_Carabinieri_C > BP_NPCCharacterMale_C > NeroNPCCharacter > NeroCharacter`), controller `BP_NeroNPCAIController_C` (`> NeroAINPCController > H13NPCAIController > H13AIControllerBase`) |
| Hostil ao jogador | **Verificado**: `UNeroFactionSubsystem:GetAttitudeTowards("Carabinieri","PlayerFaction") = 2` (Hostile) já no padrão; `H13AIFunctionLibrary:GetTeamAttitude(cop, player) = 2`; depois de `SetAgentToFullyAwareForTarget` (Result 0 = Success) o ASC do policial tem `H13.AI.Human.Combat.Hostile` e ele corre até o jogador (vel. 500–600) |
| Policial atirando no jogador | **Verificado** ao ar livre (~20:25): 1 policial a pé nasceu a 40 m fora da vista, viu o jogador (`LineOfSightTo`), avançou e atirou: vida do jogador 15 → 9 → 6 em ~10 s. Encerrado com `Shutdown()` antes de matar o jogador. (Antes, com o jogador dentro da casa inicial, o policial chegou a 6–8 m sem linha de visão e não atirou.) |
| Indicador na tela | **Verificado com captura**: "PROCURADO ★☆☆" + "Carabinieri na sua cola" / "Fora da vista: N s" no canto superior direito |
| Fuga (rodada 1, substituída) | Verificado na 1ª versão; a lógica foi refeita na rodada 2 (ver "Visão e fuga") |
| Viatura + perseguição | **Verificado**: viatura da polícia (Dufort Camionette Police) com 2 policiais sentados percorreu ~75 m pelo spline dinâmico do mod, a 20–44 km/h, freou a 20 m, equipe desceu e virou policial a pé hostil |
| Fim da perseguição e limpeza | **Verificado**: nível 0 → policiais e viatura removidos fora da vista; 0 atores com a tag `MafiaPolice` e 0 `BP_Carabinieri_C` depois |
| Órfãos de uma carga anterior | **Verificado**: estado Lua novo achou 2 atores com a tag e destruiu |
| Crimes pelo barramento | **Verificado** (emitidos à mão pela ponte): `shots_fired` com 1 testemunha +12, `civilian_threatened` +8 (histórico; removido em 27/11), `civilian_killed` com 2 testemunhas +45 (nível 2); `civilian_killed` sem testemunha +0 |
| Loop real, tecla, recarga no MafiaFreeRide, morte do jogador | **Não verificado** (ver "Teste manual"). Todo o resto rodou com o código do mod (modo de teste, `Tick()` chamado pela ponte) |

## Nível de procurado

0 a 3. Cada crime soma "calor" e o nível é o maior degrau alcançado (`LevelThresholds = {10, 50, 110}`):

| Crime (evento `_G.MFR`) | Calor com testemunha | Sem testemunha |
|---|---|---|
| `civilian_killed` | 45 | 0 |
| `shots_fired` (cooldown 3 s) | 12 | 0 |
| `car_stolen` (o motorista conta como testemunha) | 20 | 0 |
| ~~`civilian_threatened`~~ (removido em 27/11: ver abaixo) | — | — |
| `cop_killed` (detectado pelo mod) | 50 | ×0,5 |

- Testemunha: civil vivo (`NeroCivilianCharacter`, sem ragdoll) no raio do crime (25–40 m), lido com
  `GetAllActorsOfClass` só quando um crime chega. Policial do mod vendo o jogador vale como
  testemunha e multiplica por 2.
- Fuga: área de busca em volta da última posição conhecida (ver "Visão e fuga", rodada 2).
- Morte do jogador (`NeroHealthComponent:IsAlive() == false`) ou troca do pawn: nível 0.
- Morte de policial: só conta como crime com o jogador a até 80 m e não nos 5 s depois de descer da
  viatura (sem instigador à mão).
- Tempo: `GameplayStatics:GetTimeSeconds` (para na pausa).
- **`civilian_threatened` não é mais crime (27/11, ~18:00).** A linha saiu de
  `CONFIG.Crimes`: apontar a arma para um civil não gera calor nem denúncia. O evento continua
  sendo emitido pelo MCC para medo/voz dos NPCs. O procurado segue subindo por tiros
  (`shots_fired`), mortes (`civilian_killed`, `cop_killed`), roubo de carro, explosões e venda
  suspeita. `reportCrime` já retorna cedo quando o tipo não está na tabela.

## Resposta

| Nível | A pé | Viaturas (2 policiais cada) |
|---|---|---|
| 1 | 2 | 0 |
| 2 | 2 | 1 |
| 3 | 3 | 2 |

Teto de 7 policiais vivos; um spawn a cada 4 s.

**A pé**: `BP_Spawner_Char_Guarda_{Pistolero,Longgunner,Shotgunner}` (Pistolero com peso 2).
Ponto: o **rastro do jogador** (posições gravadas a cada 8 m, até 300), do mais novo para o mais
velho, entre 35 e 70 m e fora da vista. Sem rastro (jogador parado): ponto atrás da câmera com
caminho pelo navmesh até o jogador (`FindPathToLocationSynchronously`). Quando a instância aparece:
tag, spawner solto e destruído (`RemoveSpawnedActorInstance`), `SetFactionOfAgent(cop, 4)` e
`SetAgentToFullyAwareForTarget(cop, player, out, false, false)` de `UNeroAIFunctionLibrary`. A cada
8 s sem ver o jogador, repete o aviso ("rádio") e manda `MoveToActor` se ele estiver parado a mais
de 25 m. Longe (>200 m) e fora da vista: removido e reposto.

**Viatura**: `BP_Spawner_Vehicle_DufortCamionette_Police`. Ponto no rastro a 90–180 m fora da vista,
virada para o próximo ponto do rastro; sem rastro, um ponto das ruas do MafiaTraffic
(`_G.MafiaTraffic.State.samples`, só tabelas Lua). A equipe nasce de spawners ao lado e senta com
`UH13SeatComponent:EnterSeat` nos bancos 0 e 1.

### Perseguição de carro: fallback com spline dinâmico

O jogo não tem "seguir ator" para carros. `AH13Vehicle` só tem `FollowSplinePath`, `FollowRoadmap`,
`SetAIDesiredDistance`/`EnableRubberBanding` (ajuste de velocidade das perseguições roteirizadas,
que andam em splines fixos) e `StartTakedownStunt` (efeito de batida). `BP_AIJob_ChasePlayer` e
`ST_ChasePlayer` são perseguição a pé. Então o mod:

1. Cria um `AActor` vazio na origem (tag `MafiaPolice`) com um `USplineComponent` como raiz
   (`AddComponentByClass` com `KismetMathLibrary:MakeTransform` de identidade). Coordenadas locais =
   mundo.
2. A cada 1,5 s: `SetSplinePoints(pontos, World, true)` com carro → rastro do jogador a partir do
   ponto mais perto do carro (até 60 pontos) → jogador + velocidade × 1,5 s, e de novo
   `FollowSplinePath(spline, Stop, avoid=true, canHit=true)`, `SetAIStyle(Racing)`,
   `SetAISpeedLimit(1800/2200/2800 cm/s)`.
3. O rastro são lugares por onde o jogador passou: dirigível se ele foi de carro; a pé pode passar
   por lugares estreitos (a viatura trava e a equipe desce).
4. Jogador a pé a menos de 22 m, ou viatura parada 8 s: freia, espera < 1,5 m/s (máx. 4 s), a equipe
   desce (`EjectAllCharacters`) e vira policial a pé. Com o jogador num veículo (attach a um
   `H13Vehicle` ou velocidade > 10 m/s), a viatura continua seguindo.
5. Viatura tomada pelo jogador: o mod a esquece sem destruir.

Ao vivo, o primeiro teste ejetou a equipe com a viatura a 24 km/h e um policial morreu na hora; por
isso a fase `stopping`. Repetido com a correção: equipe desceu com a viatura parada, sem mortes.

## Fim e limpeza

- Nível 0: policiais a pé recebem `AddBrainPauseTag("MafiaPolice_Stand")` + `StopMovement`; viaturas
  param. Cada um é destruído quando sai da vista e está a mais de 25 m, ou fora da vista depois de
  60 s. Se o nível voltar a subir antes, a pausa sai e eles voltam a caçar.
- Desligar (menu F12), sair do Free Ride, `Shutdown()`: remove tudo na hora, apaga o indicador e solta
  as classes.
- Troca de mundo: esquece tudo sem tocar (a engine já destruiu).
- Estado Lua novo (o UE4SS recarrega o MafiaFreeRide inteiro): no 1º tick com mundo,
  `GetAllActorsWithTag("MafiaPolice")` e destruição do que não está nos registros (o carro em que o
  jogador está é poupado). `dofile` no mesmo estado herda o estado (`State.version`).
- Conjunto vivo: a cada tick, os endereços de `GetAllActorsWithTag("MafiaPolice")`. Objeto guardado
  só é tocado se o endereço está lá e o nome bate. Ator criado no tick entra no conjunto na hora
  (correção: a equipe da viatura sumia do registro no 1º teste).

## Indicador na tela

O HUD do jogo é Noesis (presenters/view models em `NeroUI.hpp`); nada simples de chamar.
`BPFL_FreerideChallengeUtility.StartFreerideTimer/StartFreerideObjective` existem, mas mexem no
timer/objetivos das atividades do Free Ride (e o objetivo passa pelo sistema de missão): descartados.
`PrintString` não aparece em build Shipping. Solução: `UserWidget` construído em código
(`StaticConstructObject` de `UserWidget`, `WidgetTree`, `CanvasPanel`, `TextBlock`), `AddToViewport(50)`,
âncora no canto superior direito, `SetRenderScale(1.3)` com pivô (1,0), cor por
`UserWidget:SetColorAndOpacity`. Nada de `FSlateFontInfo`/`FSlateColor` montado à mão. Visibilidade
`Collapsed` (1) sem nível e `HitTestInvisible` (3) com nível. Os caracteres ★/☆ aparecem na fonte padrão.
Viewport 1920×1080 (escala 1.0).

## Classes e assets (fixação)

- Classes Blueprint dos spawners: carregadas com `LoadAsset` e fixadas num `UObjectLibrary` com
  RootSet (`_G.MAFIAPOLICE_PIN`, nome automático; pacote transiente via
  `GameInstance:GetOuter():GetOuter()`, porque `StaticFindObject("/Engine/Transient")` falha com
  "Name wasn't long"). Pré-carga ao ativar; no tick só se lê o cache, recusando `Unreachable`.
  Verificado: 4 classes fixadas, `ObjectLibrary.Objects` com 4. Soltas (array vazio) ao desligar.
- Nativos (`/Script/...`): cache permanente, cada caminho buscado no máximo uma vez.
- Acesso ao mundo/jogador sem varredura (mesmo caminho do MafiaFreeRide: `GameViewport.World` +
  `GameplayStatics:GetPlayerPawn/GetPlayerController(world, 0)`), para o módulo também funcionar na
  ponte a..h, onde o `UEHelpers` original faz `FindAllOf` em cada `GetPlayer`.

## Missões

Padrão: **desligado em missão** (`ActiveInMissions = false`). Motivo: a resposta do mod é criar NPCs
hostis armados perto do jogador e uma facção que o jogo usa em sequências roteirizadas (há Carabinieri
aliados, duelos com o capitão e perseguições de missão). Isso pode quebrar uma sequência, matar um NPC
de missão em fogo cruzado ou bloquear um objetivo, e o mod não tem como saber o que a missão espera.
O mod nunca toca atores que não criou, então o risco está só no que ele cria. Com `true`, vale também
em missão, sem agir em cinemática (`PlayerController.bCinematicMode`, não verificado) nem com o jogo
pausado.

## API `_G.MafiaPolice`

`ReportCrime(kind, data)`, `SetLevel(n)`, `GetLevel()`, `ClearAll()`, `Shutdown()`, `Tick()`,
`OnToggleKey()`, `State`, `Config`. Inscrito no barramento com o dono `"MafiaPolice"`. Se `_G.MFR` não
existir (rodando avulso), cria um barramento com a mesma assinatura.

## Integração (para o coordenador)

- Adicionar ao build do MafiaFreeRide como módulo (ex.: `police.lua`), depois de `civilian_combat`,
  `car_theft` e `traffic` (não depende da ordem: tudo é resolvido na hora).
- Teste: `_G.POLICE_TEST_MODE = true` antes do `dofile` (sem tecla nem loop; `Tick()` manual;
  logs em `_G.POLICE_logbuf`). Ver `tests/load_test.lua`, `status.lua`, `seed.lua` (rastro artificial
  a partir de um spline de rua, só para teste com o jogador parado), `crimes.lua`, `leftovers.lua`.

## Incidentes durante os testes

- 19:37 (travamento) e 19:56 (crash em `FindObject` do UE4SS): nenhum comando meu estava rodando; o
  das 19:56 aconteceu 12 s depois de eu spawnar 1 Carabinieri de teste (destruído pelo reinício).
- ~20:15:45: o jogo parou de ler a ponte durante o 1º teste de viatura (2ª viatura a caminho, um
  policial "morto" ao descer da 1ª) e foi reiniciado às ~20:16; sem dump de crash. Causa
  desconhecida; pode ter relação com o teste. Depois disso fiz um único teste com 1 viatura e as
  correções (fase `stopping`, viatura parada conta no limite), sem problema.

## Limitações conhecidas / suposições

- Policial em combate não "perde" o jogador sozinho; o nível cai pelas regras do mod, não pela IA.
- A viatura segue o rastro: se o jogador cortou caminho a pé por lugar estreito, ela trava e a equipe
  desce. Não usa a malha de ruas para rotas (só para o ponto de spawn sem rastro).
- Passageiros não atiram da viatura (não testado se a IA atira sentada).
- `bCinematicMode` e o attach do jogador ao carro: suposições não verificadas.
- `cop_killed` sem instigador: morte por outro motivo perto do jogador conta como crime dele.
- Testemunha conta civil vivo no raio, sem checar linha de visão.

## Teste manual (usuário)

1. Free Ride, ao ar livre, perto de civis. Atirar para o alto: "PROCURADO ★☆☆" no canto superior
   direito (depende do MafiaCivilianCombat emitir `shots_fired`). Log: `[MafiaPolice] nível 1 (shots_fired)`.
2. Em ~5–10 s aparecem Carabinieri a pé, vindos de trás, que atacam. Esperado: eles atiram.
3. Matar um civil na frente de outros: nível 2, chega uma viatura pela estrada por onde você veio;
   ela para perto e os dois policiais descem.
4. Fugir de carro e ficar fora da vista: "Fora da vista: N s" conta até 0 e o nível cai um degrau por
   vez. No 0 o indicador some e os policiais desaparecem fora da vista.
5. Morrer com nível > 0: nível volta a 0.
6. Menu F12 → Polícia (procurado) desligada: `[MafiaPolice] desligado`, tudo removido na hora.
7. Entrar numa missão: `[MafiaPolice] inativo` (com `ActiveInMissions = false`).

## Rodada 2 (26/11, ~20:40–21:00): visão e fuga refeitas

Retorno do usuário: "o fora de vista não está funcionando bem". Bugs da versão 1:
- **Contava "fora da vista" com o policial em cima do jogador**: o único teste era
  `AController:LineOfSightTo`, que dava false a 4–8 m (visto nos testes da rodada 1).
- **Às vezes nunca contava**: todo crime com calor zerava o relógio, mesmo sem a polícia saber onde
  o jogador estava, e a carência de 15 s depois de cada subida somava; com o jogador atirando em
  policiais, o nível ficava preso no 3.
- O "rádio" a cada 8 s dava a posição exata do jogador a todos os policiais mesmo sem contato
  (`SetAgentToFullyAwareForTarget`): não havia como se esconder.

### Visão
Por policial do mod (a pé ou sentado na viatura), a cada 1 s, `perceives()`:
1. **contato**: vivo, a menos de 8 m e mesma altura (±4 m);
2. **percepção da IA do jogo**: `AAIController:GetAIPerceptionComponent()` (`H13AIPerceptionComponent`) →
   `GetCurrentlyPerceivedActors(AISense_Sight, out)` contém o pawn do jogador ou o carro em que ele está;
3. **reserva**: `LineOfSightTo` só até 25 m.
Teto de 60 m a pé e 90 m na viatura. "Visto" = algum policial percebeu há menos de `SeenMemorySec`
(3 s). Crime com testemunha também conta como contato naquele ponto.
O `H13AIAwarenessComponent` não serve aqui: com o policial em combate (`H13.AI.Human.Combat.Hostile`,
que está nos `AwarenessBlockedTags`) a consciência fica 0. Verificado na rodada 1.

### Área de busca
- Contato: LKP = posição do jogador, raio = `SearchRadius[nível]` (60/90/130 m), estado **seen**.
- Sem contato: o raio cresce 0,6 m/s até 1,5× o do nível. Jogador dentro: **search** (o nível não cai).
  Fora: **escape**; depois de `EscapeSeconds[nível]` (10/15/20 s) fora e sem ser visto, cai um nível.
  A busca continua na mesma LKP com o raio do novo nível, então a queda segue degrau a degrau.
- Ser visto de novo: LKP e círculo vão para a posição atual e a contagem zera.
- Com cinemática ou o menu F12 aberto (`_G.MafiaMenu.IsOpen()`), o relógio não anda.
- Policiais a pé sem contato: `MoveToLocation` para a LKP e depois para pontos sorteados dentro de 60% do
  raio (novo ponto quando a IA para, mínimo 3 s, ou a cada 12 s). Com contato, quem não vê recebe a
  posição pelo "rádio" (`SetAgentToFullyAwareForTarget`, a cada 6 s). Policial novo sem contato só
  recebe a facção (não "sabe" onde o jogador está) e nasce perto da LKP, se houver rastro lá.
- Viaturas: com contato seguem o jogador; sem contato vão até a LKP pelo rastro e a equipe desce para
  procurar. Mudança de estado refaz o caminho na hora. A visão da equipe sentada conta.
- Equipe desce pela saída animada do jogo (`UNeroVehicleDismountAsyncAction:DismountCharacterFromVehicle`
  + `Activate`), confirmada por `UH13SeatComponent.SeatedCharacter`; quem ainda estiver sentado
  depois de 4 s é ejetado (`EjectAllCharacters`). Motivo: na 1ª partida com o usuário, `EjectAllCharacters`
  direto deixou um policial morto na hora e outro sem controller.

### Indicador
"PROCURADO ★★☆" e uma linha de estado: `VISTO: Carabinieri na sua cola` / `BUSCANDO: saia da área (N m)`
(N = quanto falta para a borda do círculo) / `ESCAPANDO: N s`. Sem contato, as estrelas piscam
(cheias e vazias a cada 0,5 s).

### Menu F12
Opções `enabled`, `missions`, `hud` (integração do agente do menu, mantida) e **`difficulty`** (nova):
`baixa` ×0,6, `normal` ×1, `alta` ×1,6 sobre o calor de cada crime. `STATE_VERSION` passou para 2.

### Verificado ao vivo (canal w, estado real do MafiaFreeRide, build + `dofile` de `police.lua`, usuário jogando)
- Percepção nativa: `VE:percepção` em policiais a pé a 10–34 m e na equipe **sentada** na viatura; `contato`
  a 7 m; `linha de visão` a 14–24 m.
- Estados: seen → search (com "saia da área (N m)" diminuindo) → seen de novo quando um policial achou o
  jogador; o indicador piscou com o jogador fora da vista (captura de tela: "PROCURADO ★☆☆ / BUSCANDO:
  saia da área (90 m)").
- Viatura presa → `stopping` → `dismounting` (animação) → `parked`; em outra, 4 policiais ativos depois da
  descida, sem mortes nem perda de controller (1 foi ejetado após 4 s).
- Morte do jogador zerou o nível 2 vezes (`nível 0 (jogador morreu)`), com limpeza.
- Fuga, com a LKP deslocada 200–300 m pela ponte (o usuário estava parado): `escape` contou 10 s e o nível
  foi a 0 (limpeza total); com `EscapeSeconds = 4` temporário: 3 → 2 → 1 → 0, com o raio caindo 195 → 135
  → 90 m. Valores restaurados.
- `difficulty` aparece registrada no menu (`normal`).
Não verificado: o jogador de verdade saindo do círculo a pé ou de carro e escapando; a busca dentro de
casa deixa os policiais parados quando a LKP é inalcançável (andar de cima da casa inicial), e nesse caso o
jogador fica em "buscando" até sair do círculo.

## Rodada 21:20–21:50 (feita pelo agente do MafiaVehicleDamage, autorizada pelo coordenador)

- **Atribuição**: `reportCrime` ignora qualquer crime com `data.byPlayer == false` (log "ignorado (não foi o
  jogador)"); `civilian_killed` sem `byPlayer` consulta `_G.MafiaVehicleDamage.KillInfo(victim)`. Novo crime
  `vehicle_exploded` (calor 35, sem testemunha x0,3, raio 40 m, cooldown 8 s) só com `byPlayer == true`.
  Verificado: `byPlayer=false` ignorado nos dois eventos; `byPlayer=true` não testado (subiria o procurado).
- **Garagem**: `destroyActor` nunca destrói ator com a tag `MafiaGarageVehicle`.
- **Desmanche** (`vehicle_sold` do MafiaEconomy): só `suspicious == true` e `origin ~= "bought"`. Civis não
  contam. Policial do mod vendo o jogador ou a até 50 m do local: calor 8 x2 = 16; senão denúncia com chance
  `FenceTipChance` (15%): +8; senão nada. Cooldown 30 s. Teste: `_G.POLICE_SOLD_ROLL` força o sorteio.
  Verificado ao vivo (21:50, canal v, com o estado salvo e restaurado a cada caso, nível real 1 / calor 20
  intactos): venda legal +0; suspeita com 2 policiais a 50 m: +16 (com e sem sorte); suspeita longe dos
  policiais: sorteio 0,99 → "sem denúncia", +0; sorteio 0,0 → +8.

## Rodada 27/11 (ai-programmer): polícia dinâmica — denúncia atrasada, nível I, suborno, interrogação e bloqueio

Status: **implementado e parseado (luaparser 4.2.0, 2876 linhas)**. **Nada foi testado ao vivo nesta
rodada por ordem do coordenador** (não abrir o jogo, não rodar build). O que está marcado como
"verificado" é a infraestrutura herdada das seções acima; o que é novo está marcado como suposição.

### Máquina de estados

`S.status`: `none` → `pending` → `dispatched` → `seen` / `search` / `escape` → (nível cai).

| Estado | Entrada | Saída | Efeito |
|---|---|---|---|
| `none` | sem nível | calor sobe | HUD some; nenhum spawn |
| `pending` | calor subiu, denúncia ainda não madura (sem LKP) | denúncia madura → `dispatched`; policial vê → `seen` | HUD "DENÚNCIA: aguardando Central"; **nenhum spawn** |
| `dispatched` | denúncia madura: LKP = local do crime | `DispatchDelaySec` → `search`; policial vê → `seen` | toast "CENTRAL: Carabinieri a caminho"; spawn bloqueado até o prazo |
| `seen` | algum policial do mod percebeu o jogador | perde contato por `SeenMemorySec` → `search`/`escape` | LKP = posição atual; rádio (nível 2+); nível 1 agenda escalada |
| `search` | jogador dentro do círculo/LKP | visto → `seen`; fora + `EscapeSeconds` → `escape`/nível | busca em volta da LKP; nível 1 investiga (`InvestigateRadius`) |
| `escape` | jogador fora do círculo | visto → `seen`; `EscapeSeconds` → cai um degrau | HUD "ESCAPANDO: N s" |

- A denúncia (`reportCrime`) **não** dá LKP nem `seen`: soma calor e enfileira.
- **Nível 1** não chama `makeHostile` nem `SetAgentToFullyAwareForTarget`: viatura + policiais a pé
  vão à LKP e investigam. Se um policial **vê** o jogador: `seen`, e após `EscalateDelaySec` sobe para
  o nível 2 e aí sim `makeHostile`/rádio em todos (`escalateCops`).
- Exceção explícita: a **recusa do suborno** arma o policial mesmo no nível 1 (pedido do usuário).
- Nível 3 mantém a perseguição antiga e ganha o bloqueio de rua.

### Denúncia com atraso (fila)

- `S.reports` (teto `MaxPendingReports = 8`; a mais antiga sai):
  `{kind, loc, at, due, heat, radius, witnessAddr, witnessName, copSaw, anonymous}`.
- **Policial viu**: `due = at + CopReportDelaySec` (0,5 s). **Testemunha civil**: `at + ReportDelaySec`
  (7 s). **Sem testemunha mas com calor** (`cop_killed`, `vehicle_exploded`, desmanche): denúncia
  anônima, também 7 s. Sem calor (`factor <= 0`) não há denúncia.
- Ao amadurecer: se o nível ainda é > 0 e o jogador não está visível, LKP = `loc`, status
  `dispatched`, `dispatchAt = agora`, `escapeFor = 0`. Várias no mesmo tick: a **última LKP vence**,
  sem reiniciar o prazo do despacho.
- **Revalidação da testemunha**: reencontra o ator por endereço/nome em
  `GetAllActorsOfClass(NeroCivilianCharacter)`; se sumiu/morreu, qualquer outra testemunha viva no
  raio do crime mantém a denúncia; senão cancela ("denúncia cancelada (testemunha morta)"). Nenhum
  UObject é guardado entre ticks.
- Se o jogador está **visível** quando a denúncia matura, a LKP atual (mais nova) não é sobrescrita.
- Nível 0 ao amadurecer: descarta.
- **API de teste**: `SetLevel(n)` continua disparando na hora; se não há LKP, usa a posição do
  jogador e status `dispatched` (não quebra os testes antigos).

### CONFIG novos

| Chave | Valor | Uso |
|---|---|---|
| `ReportDelaySec` | 7 | denúncia civil |
| `CopReportDelaySec` | 0,5 | rádio do policial que viu |
| `DispatchDelaySec` | 3 | aviso da CENTRAL → primeiros spawns |
| `MaxPendingReports` | 8 | teto da fila |
| `DispatchToast` | "CENTRAL: Carabinieri a caminho" | toast |
| `Response[1]` | foot 2, cars 1 | nível 1 investiga com viatura |
| `InvestigateRadius` | 2500 cm | pontos de busca do nível 1 |
| `EscalateDelaySec` | 2 | policial viu → nível 2 |
| `VehicleSwitchShrink` | 0,3 | troca de veículo sem ser visto |
| `Bribe.*` | B; 50/150 D; 85%/55%; raio 400 cm; cooldown 120 s; recusa +15 | suborno |
| `Blockade.*` | nível 3; cooldown 25 s; 120–220 m; cone dot 0,25 | bloqueio |
| `Question.*` | cooldown 20 s; raio 40 m; walk 60 m; talk 2,5 m; 4 s; pânico 50% | interrogatório |
| `HudPending` / `HudDispatched` / `HudInvestigating` | linhas curtas | HUD |

**Tecla B**: livre nos mods (E, G, H, J, K, L, F12, setas, Ctrl+F5..F8). O binding do jogo em si não
foi verificado; se colidir ao vivo, trocar `CONFIG.Bribe.Key` e o `Key` no registro (o handler lê a
tabela `_G.MAFIAPOLICE_DISPATCH`, então a recarga por `dofile` não duplica o bind).

### Suborno — decisões

- Prompt/ação só com policial do mod **vivo**, fase `active`, a ≤4 m, nível 1–2, status ≠ `seen` e o
  policial não vendo o jogador.
- "Em combate" é aproximado por "sendo visto": não há leitura barata do estado de combate da IA
  (verificar ao vivo se um policial em combate sem ver o jogador ainda permite o prompt).
- O dinheiro **só é debitado quando o policial aceita** (recusa não cobra). Um débito só:
  `MafiaEconomy.TrySpend` ou `BPFL_Economy.RemoveDinari`, com `GetMoney`/`GetDinari` antes e depois.
- Sucesso: nível 0, calor 0, fila de denúncias limpa, cooldown 120 s (persiste depois de zerar).
- Recusa: +15 de calor, o policial fica hostil e `markSeen` no local.
- Nível 3: recusa sempre (toast), sem cobrar.

### Interrogatório proxy (nível 1)

- A cada 20 s, com status `search`/`dispatched`: escolhe a testemunha viva mais perto da LKP (≤40 m) e
  o policial ativo mais perto dela (≤60 m). Um por vez.
- O policial anda com `MoveToLocation` até 2,5 m; para, `pauseBrain`, `SetControlRotation` para a
  testemunha, toca a montagem (`AM_Male_PoliceStandObstruct01Fidget`, fallback
  `AM_Male_PacePolice_Pacing_male`) e o MafiaUI mostra "CARABINIERE: Diga o que viu." por 4 s.
- 50% de chance de `MCC_API.threatenCivilian` na testemunha (pânico); **não mexe no calor**.
- Se a testemunha sumir antes do encontro, cancela.
- Asset: `LoadAsset` com caminho completo, valida `UAnimMontage` e fixa no RootSet; falha → só encara
  (retry de 60 s). `PlayAnimMontage(anim, 1.0, FName("None"))` é a assinatura verificada no
  MafiaCivilianCombat.

### Bloqueio de rua (nível 3) e papéis

- Papéis: `lead` (viatura perseguidora), `blocker` (viatura atravessada), `support` (policial a pé).
  `_G.MafiaPolice.Roles()` conta carros + policiais por papel.
- 1 bloqueador por vez; cooldown 25 s; no máximo 2 viaturas (uma pode ser o bloqueador). Com o
  jogador em veículo, uma vaga de viatura fica reservada ao bloqueio.
- Ponto: amostras de rua do MafiaTraffic (`State.samples`, tabela Lua) no anel 120–220 m, cone de 25°
  à frente da direção de marcha, fora da vista e fora de `MafiaTraffic.NarrowAt` (ruas estreitas).
  Sem amostra: ponto geométrico à frente validado pelo navmesh (pedestre; **verificar ao vivo**).
- Spawn perpendicular à via, equipe de 2; a viatura fica parada, a equipe desce e se posiciona atrás
  dela (`holdPos`); toast "CERCO: bloqueio à frente".
- O bloqueio não ocorre na denúncia pendente/despacho (só `seen`/`search`/`escape`).

### Despiste

- Troca de veículo (attach parent `H13Vehicle` diferente) **sem estar visto**, nível > 0: raio de
  busca ×0,7 (`VehicleSwitchShrink`), uma vez por caçada; toast "DISPISTE: busca reduzida".
- A troca é detectada pelo attach parent do pawn; se o pawn não refletir o carro, não detecta
  (verificar ao vivo).

### HUD/toast/prompt

- HUD do mod: "VISTO: Carabinieri", "DENÚNCIA: aguardando Central", "A CAMINHO: Carabinieri",
  "INVESTIGANDO: Carabinieri no local", "BUSCANDO: saia da área (N m)", "ESCAPANDO: N s". O texto
  antigo "na sua cola" saiu.
- Toast via MafiaUI (despacho, bloqueio, suborno, despiste); prompt via MafiaUI para o suborno.
- Sem painel de debug.

### Segurança

- Sem `FindAllOf`/`FindFirstOf`/`StaticFindObject` em loop; `/Game` só por `LoadAsset` com caminho
  completo, fixado no RootSet (`MAFIAPOLICE_PIN`); `/Script` em cache permanente.
- Civis e testemunhas só por endereço/nome; UObject nunca guardado entre ticks.
- Nenhuma varredura nova no tick além de `GetAllActorsOfClass(NeroCivilianCharacter)` quando uma
  denúncia com testemunha amadurece (uma por tick) e na interrogação (a cada 20 s).
- Atores do mod continuam revalidados pelo conjunto vivo; atores de terceiros (civis) só recebem
  `MCC_API.threatenCivilian` (decisão do usuário para o interrogatório).
- Missões continuam desligadas por padrão; nenhum save/missão/progressão tocado.

### Verificado vs suposição (nesta rodada)

**Verificado (infraestrutura herdada, seções acima):** percepção nativa, spawners, viatura/spline,
dismount, facção/awareness, HUD UMG, MafiaUI Toast/Prompt, economia (`GetMoney`/`TrySpend`),
`PlayAnimMontage` em civil, `SetControlRotation` em controller, tags do Traffic e `NarrowAt`.

**Não verificado ao vivo (novo):**
- fluxo completo denúncia → `dispatched` → spawn → nível 1 investigando → escalada → nível 2;
- prompt/toast/tecla B e o débito pelo MafiaEconomy (e o fallback BPFL_Economy);
- interrogatório (movimento, animação, fala, pânico, cancelamento por testemunha morta);
- bloqueio (ponto de rua, spawn atravessado, equipe se posicionando, cooldown, `NarrowAt`);
- troca de veículo e redução do raio (attach parent do pawn);
- nível 1 sem hostilidade: a IA nativa do Carabiniere pode reagir sozinha ao ver o jogador (a facção
  já é hostil por padrão). O mod não chama awareness, mas a reação nativa é incerta;
- B pode colidir com um binding do jogo (não verificável estaticamente).

### Teste ao vivo (roteiro pela ponte, canal do coordenador)

Pré: Free Ride, mod carregado (log "carregado"; "tecla B" registrada). Usar `player.lock` se mover o jogador.

1. **Fila e despacho (sem spawn imediato)**: `_G.MafiaPolice.ReportCrime("shots_fired",
   {location = <pos>})` perto de civis. `ReportQueue()`: 1 item, `dueIn` ~7 s;
   `Status().status` = "pending" (se o nível subiu); HUD "DENÚNCIA: aguardando Central"; nenhum policial.
2. **Amadurecimento**: esperar 7 s; `ReportQueue()` vazio, `Status().status` = "dispatched",
   `dispatchIn` ~3 s, toast. Após 3 s, "search"; em ~4 s aparece viatura/policial indo à LKP.
3. **Testemunha morta**: com 1 civil testemunha, disparar a denúncia e matar a testemunha pelo
   MafiaCivilianCombat antes de 7 s (`MCC_API.killCivilian`). Esperado: "denúncia cancelada"; nenhum
   LKP novo. Repetir com 2 civis: a denúncia segue.
4. **Nível 1 investigativo**: `SetLevel(1)` (dispara na hora) ou crime leve (shots_fired = 12).
   `Roles()`: carro lead + support. Conferir que vão à LKP, não ao jogador; ficam no raio de 25 m;
   não atiram. Aproximar pela frente: após ~1 s de visão, `Status().escalateIn` ~2 s → nível 2 e log
   "escalada: policiais hostis".
5. **Suborno**: nível 1–2, aproximar por trás de um policial a ≤4 m sem ser visto. Prompt
   "B Subornar (50/150 D)". Ler Dinari; `TryBribe()` (ou B). Sucesso: `Status().level = 0`,
   `BribeCooldown()` ~120 s, saldo −custo uma vez. Recusa (repetir até 15%): +15 de calor, policial
   hostil, sem débito. Nível 3: recusado, sem débito.
6. **Interrogação**: nível 1 `search` com civil vivo perto da LKP. Em até 20 s, log "interrogatório:
   policial a caminho da testemunha"; `Question()` = walking → talking; toast por 4 s; a testemunha
   pode fugir. Testemunha morta antes: "interrogatório cancelado".
7. **Bloqueio**: nível 3, dirigir em velocidade e ser visto. Em até 25 s, toast "CERCO: bloqueio à
   frente"; `Roles().blocker = 1`; viatura parada atravessada 120–220 m à frente, fora da vista; 2
   policiais descem e se posicionam. Não deve nascer em NarrowZone.
8. **Despiste**: nível ≥1, sem ser visto, entrar em outro veículo. `Status()`: `searchShrink` 0,7,
   `vehicleShrinkUsed = true`, toast. Uma vez só.
9. **HUD/textos**: linhas curtas, sem "na sua cola"; toast/prompt com fonte nativa.
10. **Recarga**: `dofile` do police.lua; sem tecla duplicada; estado versão 3 novo (órfãos da carga
    anterior são destruídos no 1º tick). Com herança do mesmo `dofile`, a caçada continua.

### Riscos conhecidos

- A IA nativa do Carabiniere pode atacar sozinha no nível 1 (facção hostil por padrão). Se acontecer,
  o nível 1 "não hostil" precisa de outra abordagem (facção neutra é experimento futuro, fora deste
  escopo por decisão do usuário).
- O ponto do bloqueio depende de `MafiaTraffic.State.samples`; sem o Traffic no mesmo estado, o
  fallback por navmesh é pedestre e pode pôr a viatura em lugar ruim.
- `playerVel`/attach do pawn podem não refletir o veículo em todos os casos; o bloqueio e o despiste
  dependem disso.
- O prompt do MafiaUI é único: o prompt do suborno pode sobrescrever/esconder um prompt de outro mod
  (E) por um instante. Raio de 4 m e nível 1–2 tornam o caso raro.
- `LoadAsset` da montagem/economia pode custar um engasgo no primeiro interrogatório/suborno; depois
  fica fixado.

Arquivos alterados nesta rodada: `mods/lua/MafiaPolice/Scripts/main.lua`,
`notes/police.md` (esta seção).

### Verificação ao vivo (2026-11-27)

- Módulo recarregado por `dofile` no NeroWorld com `STATE_VERSION = 3`, sem erro.
- Denúncia atrasada provada sem deixar a polícia spawnar: `ReportCrime("cop_killed")` subiu o
  calor para 50 (nível 2) na hora, mas `Status().status = "none"`, `reports = 1`,
  `dueIn = 7.0 s` e testemunha `BP_CivilianMale_...`. O item foi removido da fila e o estado
  foi limpo com `ClearAll()`.
- Pendente de teste ao vivo: fluxo completo denúncia → despacho → nível I → escalada;
  suborno B; interrogação; bloqueio; HUD visual. O jogo foi fechado logo após o teste não
  intrusivo.

## 2026-11-27 — banner nativo de evento no procurado (experimental)

O HUD de procurado continua sendo o UMG persistente (TextBlock com Clarika/cores nativas, canto
superior direito). O jogo não tem um HUD persistente equivalente; o encaixe nativo mais próximo é
o `TrespassHUDWindow`, que é um banner transitório (texto laranja/vermelho, fade em 4,5 s). Por
isso o MafiaPolice o usa só como ALERTA de EVENTO:

- dispara quando `nível|status` muda (`pending`, `dispatched`, `seen`, `search`, `escape`);
- textos curtos: `PROCURADO I/II/III - DENÚNCIA|A CAMINHO|VISTO|INVESTIGANDO|BUSCANDO|ESCAPANDO`;
- `status == "none"` (denúncia ainda não madura) não alerta;
- o widget não é recriado a cada tick: um por sessão no MafiaUI; o banner é re-disparado com
  `None(0)` → `Hostile(2)` (50 ms) para repetir o storyboard;
- fallback: sem MafiaUI, sem `NativeAlert` ou com a UI nativa desligada no F12, o HUD UMG fica
  exatamente como antes; `NativeAlert` devolve false e nada mais acontece;
- desligar o indicador no F12 (`hud=false`), desligar o módulo ou trocar de mundo remove o widget
  nativo (`MafiaUI.NativeRelease`); `checkWorld` também zera a chave do último alerta.

Config: `[police] native_alert` (default true) desliga só o banner da polícia; o F12 → Interface
→ "UI nativa do jogo (experimental)" desliga toda a UI nativa do MafiaUI. Não há opção nova no
F12 da polícia.

Mapeamento nativo: `TrespassState` = 0 None / 1 Trespassing / 2 Hostile. O XAML só tem
storyboards para None e Hostile; `Trespassing` não anima. Todo alerta visível usa Hostile (2) e o
texto carrega o estado. `AlertText` é rich text (evitar `<`, `>`, `&`).

Verificado: só a infraestrutura (classes/XAML/append e instância com `IsInViewport=true`,
canal a, 27/11). Pendente: render/reaplicação do storyboard, sensação de input e o banner numa
perseguição real. Roteiro: crime testemunhado → `pending` ("DENÚNCIA") → `dispatched`
("A CAMINHO") → `search` ("INVESTIGANDO" no nível 1, "BUSCANDO" no 2+) → `seen` ("VISTO") →
`escape` ("ESCAPANDO"); conferir que o HUD UMG não pisca nem some e que o banner some sozinho.

## `alive` endurecido (2026-11-27, crash 18:30)

- `alive(a)` passou a exigir `IsValid`, ausência de `HasAnyInternalFlags(0x10000000)` (Unreachable,
  objeto condenado pelo GC) e `bActorIsBeingDestroyed ~= true` (pcall). Antes só olhava o campo de
  destruição. Vale para todos os usos (spawn, perseguição, veículos, HUD).
- `ClearAll` **não** foi reestruturado: o crash de 18:30 veio 17 s depois dele e sem comando da
  ponte; ele é risco de limpeza de teste, não a causa do frame. O log `removidos N policiais e M
  viaturas` segue informativo.
- Parse OK; bundle `police.lua` rebuildado. Nada testado ao vivo.

## Crimes e eventos do contrato Fatia A (2026-11-28)

Crimes novos em `CONFIG.Crimes` (o laço de inscrição pega todas as chaves; emita
`_G.MFR.emit(kind, {location={X,Y,Z}, byPlayer=true})`):

- `contraband_seen` (heat 40, cooldown 20 s, `copOnly`): só conta com policial do mod vendo o
  jogador ou a menos de 40 m do local; sem multiplicador de testemunha; denúncia pelo rádio
  (`CopReportDelaySec`). 40 de calor = um degrau I->II (limiares 10/50). **Limite:** policiais do
  mod só existem com procurado > 0, então em nível 0 o crime não conta.
- `harboring_fugitive` (heat 10, unwitnessed 1, cooldown 30 s): sempre leva ao nível I; denúncia
  com testemunha civil ou anônima.

Eventos emitidos (só números, strings e booleanos; nunca UObject), via `emitPolice`:

- `crime_reported {kind, level, witness, anonymous}` em `updateReports`, quando a denúncia amadurece
  e a testemunha ainda vale (antes de `dispatchReport`). `witness` = testemunha civil ou policial.
- `player_seen_by_police {level}` quando nenhum policial via e um passa a ver (checagem de visão,
  `SightCheckSec`), no máximo um a cada `SeenEventMinSec = 5` s. Só existe com procurado > 0.

## 2026-11-28 — procurado "sem motivo": atropelamento do trânsito NPC

- Queixa do usuário: "às vezes do nada fico sendo procurado; só de andar com arma na rua já vem polícia".
- Log do dia: os dois únicos crimes foram `civilian_killed` (21:25 e 22:09), ambos
  `civil morto (atropelado a 21-28 km/h)` por carro do MafiaTraffic com o jogador a pé. O
  MafiaCivilianCombat emitia o evento sem autor e o `reportCrime` trata `byPlayer == nil` como o
  jogador (só consulta o `KillInfo` de explosão). Nível 1, um policial vê o jogador armado, nível 2.
- Arma na mão não é crime (`civilian_threatened` saiu da tabela em 27/11); a escalada veio do atropelamento.
- Correção no MafiaCivilianCombat: `M.killCivilian(..., byPlayer)` e `killCivilianCore` levam o autor até
  os dois `emit("civilian_killed")`; os dois caminhos de atropelamento (`onTouch` e `checkRunover`)
  passam `drivenByPlayer(veículo)` (pawn é o veículo ou está preso a ele). O MafiaPolice já ignorava
  `byPlayer == false`.
- Ao vivo (hot-reload, 22:13): `killCivilian` de um civil a 29 m com `byPlayer=false` →
  `civilian_killed ignorado (não foi o jogador)`, nível 0. Não testado: atropelamento com o jogador
  dirigindo (caminho `true`), que segue contando como crime.
