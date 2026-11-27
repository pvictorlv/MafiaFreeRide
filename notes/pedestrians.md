# Pedestres ambientais (MafiaPedestrians)

Status: **MVP implementado em 2026-11-27, sem teste ao vivo** (o jogo foi mantido fechado por
instrução; nada de bridge, build ou lançamento). O arquivo passou por parse check
(`luaparser`, Lua 5.3/5.4 syntax): **OK, 1.562 linhas**. O teste ao vivo é o próximo passo —
ver o roteiro no fim.

## Arquivos

- `mods/lua/MafiaPedestrians/Scripts/main.lua` — módulo completo.
- `mods/lua/MafiaPedestrians/enabled.txt` — vazio (liga o mod avulso no UE4SS).
- `scripts/build-freeride.ps1` — `'pedestrians' = 'MafiaPedestrians'` depois de `police`.
- `mods/lua/MafiaFreeRide/Scripts/main.lua` — `"pedestrians"` no `MODULES`, depois de
  `civilian_combat`/`traffic`/`police` (usa as três APIs) e antes de `menu` (registro no F12).
- `notes/pedestrians.md` — este arquivo.

Ordem de carga escolhida: depois de `ui`, `civilian_combat`, `car_theft`, `traffic` e `police`.
O módulo usa em tempo de execução `_G.MCC_API`, `_G.MafiaTraffic.State.samples`,
`_G.MafiaPolice.GetLevel()` e `_G.MFR`; nenhum deles é necessário no instante do `dofile`,
mas a ordem garante que tudo já exista quando o primeiro tick roda.

## O que o MVP faz

- Spawna pedestres em volta do jogador (anel de 25–90 m), em lotes de 1 por tick (500 ms).
- Três tipos:
  - **civil** — `BP_Spawner_Char_Civ_*`, anda, para/loiter, entra em pânico com tiro;
  - **policial** — `BP_Spawner_Char_Guarda_*` (Carabinieri), anda e reage a crime com a IA
    nativa de combate;
  - **gangster** — `BP_Spawner_Char_Bandit_*` (facção Bandits), anda e reage a crime com a
    mesma mecânica da polícia.
- Anda por pernas curtas com `AController:MoveToLocation` no navmesh; sem trace manual.
  Tenta usar as amostras de rua do MafiaTraffic e desloca ~3,5 m para o lado (calçada
  aproximada); sem amostra, cai no navmesh em volta do jogador.
- Para/loiter: 28% de chance depois de uma perna, 2–6 s parado (idle nativo).
- Despawn: >180 m fora da vista (normal) ou >300 m fora da vista (hostil).
- Teto/densidade: 6 / 12 / 18 (baixa/normal/alta), intervalo de spawn 2,5 / 1,4 / 0,8 s.
- Segurança:
  - só atores criados pelo módulo (tags `MafiaPedestrians*`) são tocados/destruídos;
  - nada em missão por padrão (`ActiveInMissions = false`), nada com jogo pausado, menu F12
    aberto, input bloqueado ou cinemática;
  - nada a menos de 80 m de marcador de objetivo (`H13ObjectiveIconActor`);
  - varredura de órfãos por tag uma vez por estado Lua novo ou troca de mapa;
  - conjunto vivo por `GetAllActorsWithTag` a cada 2 s e antes de cada lote de reação; um
    objeto guardado só é tocado se o endereço está no conjunto e o nome bate.
- Menu F12 (seção `pedestrians` do `config.ini`): `enabled`, `missions`, `density`, `police`,
  `gangsters`. Sem tecla própria.
- API de teste em `_G.MafiaPedestrians`: `State`, `Config`, `Tick()`, `Status()`,
  `SpawnOne(kind)`, `DespawnAll()`, `SetEnabled`, `SetDensity`, `SetMissions`, `SetPolice`,
  `SetGangsters`, `Shutdown()`.
- Modo de teste: `_G.PEDESTRIANS_TEST_MODE = true` antes do `dofile` desliga loop/menu e
  manda os logs para `_G.PEDESTRIANS_logbuf`; `Tick()` roda um passo manualmente.

## APIs e padrões usados (procedência)

| Item | Uso | Evidência |
|---|---|---|
| `ANeroActorSpawner` / `World:SpawnActor(classe, loc, rot)` | cria o spawner de personagem do jogo | verificado ao vivo no MafiaTraffic e MafiaPolice |
| `ActorSpawner:SpawnAsynchronous()` | inicia quando `bAutoSpawn` é false | `notes/traffic.md` |
| `GetSpawnedActorInstance()` / `RemoveSpawnedActorInstance(inst)` | espera a instância e a solta antes de destruir o spawner | verificado ao vivo nos dois mods |
| `UObjectLibrary` no RootSet (`StaticConstructObject` + `Objects`) | fixa as classes `/Game` contra o GC | verificado ao vivo no MafiaPolice (`notes/police.md`, crash das 19:35) |
| `AController:MoveToLocation(dest, ...)` | anda por pernas no navmesh | usado ao vivo pelo MafiaCivilianCombat na fuga de civis |
| `UNavigationSystemV1:K2_ProjectPointToNavigation` | projeta spawn/destino no navmesh | verificado ao vivo pelo MCC (`tests/goto_wiso_nav.lua`) |
| `MafiaTraffic.State.samples` | pontos de rua puros em Lua (sem tocar spline/ator de outro mod) | formato verificado em `notes/traffic.md` |
| `MCC_API.fleeFrom(civ, threatLoc)` | pânico/fuga nativa de civil | verificado ao vivo em `notes/civilian-combat.md` |
| `MCC_API.isFleeing(civ)` | não emitir `MoveTo` por cima da fuga | API pública do MCC |
| `UNeroAIFunctionLibrary:SetFactionOfAgent` | facção nativa (4 Carabinieri, 5 Bandits) | verificado para 4 no MafiaPolice; 5 é a alternativa documentada ali |
| `UNeroAIFunctionLibrary:SetAgentToFullyAwareForTarget` | entra em combate nativo contra o jogador | verificado ao vivo no MafiaPolice (policial corre e atira) |
| `_G.MFR.on("shots_fired"/"civilian_killed")` | gatilho de reação | eventos documentados em `notes/AGENT_BRIEF.md` e emitidos pelo MCC |
| `_G.MafiaPolice.GetLevel()` | sinergia: se já há procurado, a polícia do MafiaPolice responde | API pública do MafiaPolice |

### Spawners escolhidos

Civis (formato `/Game/Nero/Core/Spawners/Characters/Civilian/...`):

- `BP_Spawner_Char_Civ_Paesant_Generic_Male`, `..._Townsfolk_Regular_Male`,
  `..._Townsfolk_Rich_Male`, `..._Townsfolk_Merchant_Male`,
  `..._Paesants/..._Paesant_Farmer_Male` — os cinco já usados ao vivo pelo MafiaTraffic para
  motoristas.
- `BP_Spawner_Char_Civ_Female_01`, `_Female_02`, `BP_Spawner_Char_Civ_Male_Peasant_02` —
  mesma família `Civilian/**/BP_Spawner_Char_Civ_*_C`; caminhos existem em
  `extracted/filelists/ALL_assets.txt`, mas estes três não foram exercitados individualmente.

Polícia (verificado ao vivo pelo MafiaPolice):

- `BP_Spawner_Char_Guarda_Pistolero` (peso 2), `_Longgunner`, `_Shotgunner`.

Gangster (caminho indicado em `notes/ROADMAP.md` e `notes/PHASE3_PLAN.md`):

- `BP_Spawner_Char_Bandit_Pistolero` (peso 2), `_Longgunner`, `_Shotgunner`.
- Facção usada: **5 (Bandits)**, a alternativa documentada no `CONFIG.CopFaction` do
  MafiaPolice. A facção **4 (Carabinieri)** é a única com hostilidade ao jogador **verificada
  ao vivo**.

## Reação a crime (como funciona)

1. O MCC emite `shots_fired {location}` quando o jogador dispara e `civilian_killed
   {location, ...}` quando um civil morre. O callback do módulo **não toca em UObject**: só
   guarda a última posição em `S.pendingThreat`.
2. No tick seguinte (≤500 ms), o módulo renova o conjunto vivo por tag e processa o lote:
   - civil a até 35 m: `MCC_API.fleeFrom(civ, local)`; fallback `ForceToPanic(true, false)` no
     controller se o MCC não estiver carregado. Durante 10 s o módulo não emite `MoveTo` para
     esse civil (a fuga do MCC manda). Se a fuga ainda estiver ativa, o bloqueio é renovado.
   - policial/gangster a até 40 m: `SetFactionOfAgent` com a facção do tipo +
     `SetAgentToFullyAwareForTarget(jogador)`. O módulo para o `MoveTo` e **nunca mais** emite
     movimento para esse NPC: quem persegue e atira é a IA de combate nativa. O módulo não
     implementa tiro, mira ou dano.
   - Sinergia: se `_G.MafiaPolice.GetLevel() > 0`, os policiais ambientais **não** entram em
     combate (o MafiaPolice já está respondendo); gangsters continuam reagindo. Desligável em
     `CONFIG.DeferPoliceToMafiaPolice`.
3. O evento é o tiro **do jogador** (o MCC só emite `bFiredByPlayer`). Tiros de NPC não geram
   evento; gangsters/policiais ambientais não reagem a fogo cruzado de terceiros no MVP.

## Incertezas e riscos (não verificados ao vivo)

1. **Gangster (Bandits) ataca sem provocação?** A hostilidade da facção 5 ao `PlayerFaction` e
   o comportamento do spawner Bandit **não** foram verificados. O spawner é de combate e a
   facção é a alternativa documentada, mas se a IA deles perceber o jogador e abrir fogo no
   spawn, a rua vira um massacre. Teste primeiro com **1 gangster** e o jogador longe/atrás de
   cobertura. Se atacarem sozinhos: desligar "Gangsters" no F12 (ou peso 0) até ajustar.
2. **Andar de policial/gangster com `MoveToLocation`.** Civis já andam por `MoveTo` na fuga do
   MCC, mas o controller armado (`BP_NeroNPCAIController_C`) pode ter state tree/patrulha que
   sobrepõe o pedido. Se ficarem parados ou patrulhando por conta própria, o spawn ainda serve
   como "vida nas ruas", mas o andar controlado precisa de ajuste.
3. **`MaxWalkSpeed = 200` em civis.** O efeito na locomotion/animação do jogo não foi
   verificado. Se o civil "patinar" ou andar dessincronizado, pôr
   `CONFIG.SetCivilWalkSpeed = false`.
4. **Calçada real não existe nos dados.** O módulo desloca 3,5 m para o lado do eixo da rua
   amostrada e projeta no navmesh; em estrada de terra/fora da cidade pode cair no acostamento.
   Não é uma calçada geométrica.
5. **Caminhos de spawner não exercitados** (Female_01/02, Peasant_02): mesma família dos
   verificados, mas se um falhar o log mostra "classe indisponível" e o spawn tenta outro.
6. **Conversa/par de civis não existe no MVP.** "Parar" é loiter idle nativo; conversa em par,
   animações de mercado/Igreja e WISO são fase 2.
7. **Hostil pode demorar a sumir:** despawn hostil só a >300 m e fora da vista, para a luta
   acontecer. Se o jogador fugir de carro, eles podem ficar para trás por um tempo.
8. **Morte do jogador:** o módulo para de spawnar com o jogador morto, mas não reseta os
   hostis existentes; depois do respawn eles podem continuar em combate. O MafiaPolice já
   zera o nível de procurado na morte; aqui não há estado de procurado próprio.
9. **Missão:** o padrão é desligado; ao entrar em missão o módulo limpa tudo e solta as
   classes. Com `Em missões` ligado, ele só evita spawn a <80 m de objetivo e em cinemática;
   não conhece o roteiro da missão.
10. **Performance:** 18 peds, 1 spawn/tick, varredura por tag a cada 2 s e por objetivo a cada
    5 s. Nenhum `FindAllOf`/`FindFirstOf`, nenhum TMap do jogo. O custo real de 18 `MoveTo` e
    das varreduras só se mede ao vivo.

## Fase 2 (não implementado)

- Calçadas/rotas de pedestre reais, se existirem splines de NPC no mundo (as do tráfego são de
  veículo). Cruzar rua em faixa, esperar no meio-fio.
- Conversa em par, animações de idle contextuais (mercado, igreja, taverna), WISO.
- Grupos de gangsters (2–4), pontos de risco (porto/estradas), loot ao morrer, resposta
  policial ao gangster.
- Reação a dano recebido (hoje só a eventos do MFR), fuga de civis em cadeia.
- `MafiosiGuard` (Torrisi/Spadaro/Galante, facções 1–3) como visual de gangster de cidade —
  hoje evitado porque as definições `DA_Spawner_Char_Torrisi_*` são tratadas como
  missão/roteiro pelo MCC; usar só depois de validar que não puxam lógica de história.

## Roteiro de teste ao vivo (quando o jogo puder ser aberto)

Pré-requisito: rodar `.\scripts\build-freeride.ps1` (gera `pedestrians.lua` no MafiaFreeRide;
o script não recarrega o jogo). Entrar no **Free Ride**. Canal da bridge a combinar com o
coordenador (não usar x/y/w/v/u/a/g/h de outros agentes).

1. **Carga e menu**
   - `return _G.MafiaPedestrians.Status()` → `enabled=true`, `active=true` (no Free Ride),
     `classes` > 0 depois do primeiro tick.
   - F12 → "Pedestres (vida nas ruas)" aparece; ligar/desligar; conferir `config.ini`.
2. **Um civil**
   - `_G.MafiaPedestrians.SpawnOne("civil")`; esperar 2–4 s; `Status()` → `civil=1`.
   - Observar 30 s: deve andar em pernas, parar e voltar. Log sem "sem controller"/timeout.
3. **Um policial e um gangster**
   - `SpawnOne("police")` e `SpawnOne("gangster")`, um por vez, longe da vista.
   - Observar se andam; se o gangster abrir fogo sem provocação, desligar a opção no F12.
4. **Pânico**
   - Atirar perto de um civil (ou emitir
     `_G.MFR.emit("shots_fired", {location = <local do civil>})`) → deve correr para longe.
   - `_G.MCC_API.isFleeing(char)` e `Status().panicked` sobem.
5. **Combate nativo**
   - Atirar perto de policial/gangster → eles devem virar, correr e atirar (vida do jogador
     cai). Comparar com o teste verificado do MafiaPolice. Não deve haver erro no log.
   - Com nível de procurado > 0 do MafiaPolice, o policial ambiental deve **não** reagir
     (sinergia), e o gangster deve.
6. **Densidade e despawn**
   - F12 em alta → até 18; baixa → cai para 6 (o excedente mais longe é removido).
   - Dirigir 300 m e voltar: `Status().count` cai; `GetAllActorsWithTag("MafiaPedestrians")`
     não deve devolver órfãos.
7. **Desligar e missão**
   - F12 desligado → `count=0`, nenhum ator com a tag.
   - Entrar numa missão → `active=false`, `count=0`. Ligar "Em missões" → volta a povoar (só
     fora de 80 m de objetivo/cinemática).
8. **Recarga**
   - `dofile('.../MafiaFreeRide/Scripts/pedestrians.lua')` no mesmo estado Lua: os peds
     existentes continuam; sem duplicar menu/loop.
   - Estado Lua novo (relançar o jogo): a primeira varredura destrói spawners/peds órfãos da
     carga anterior.
9. **Crash safety**
   - Se algo der errado, conferir `Binaries\Win64\ue4ss\UE4SS.log` e
     `_G.PEDESTRIANS_logbuf`. O módulo nunca usa `FindAllOf`/`FindFirstOf`; se houver crash,
     o suspeito é acesso a UObject liberado ou `LoadAsset` repetido (log "classe indisponível"
     a cada 30 s é esperado para uma classe que não existe).

## Parse check executado

```
python -c "from luaparser import ast; ast.parse(open(r'.../MafiaPedestrians/Scripts/main.lua', encoding='utf-8').read())"
```

Resultado: `PARSE OK` para `main.lua` (1.562 linhas) e para o loader do MafiaFreeRide.
Nenhum build, nenhum lançamento do jogo, nenhuma chamada à bridge nesta sessão.

## 2026-11-27 — teste ao vivo e correção do spawn

- O build final integrou `pedestrians`; o módulo carregou no MafiaFreeRide.
- `SpawnOne` retornava `false` com 14 classes válidas, 9 ruas/2.683 amostras e navmesh OK
  (`lastSpawnReason=sem ponto`, `spawnPointDiag.cand=0/result=nil`).
- Causa: o `dist2` do módulo devolve distância **linear** (`math.sqrt`), mas o
  `spawnPointNear` comparava com `SpawnMin^2`/`SpawnMax^2`/`InViewMinDistance^2`; nenhum
  candidato passava. Corrigido para comparações lineares (samples e fallback).
- Depois do fix: `SpawnOne('civil')` = true (`reason=ok`, ponto pelo fallback navmesh);
  9 peds ativos — **4 civis, 4 Carabinieri (Pistolero/Longgunner), 1 Bandit**, hostile=0.
- Diagnóstico exposto: `_G.MafiaPedestrians.State.lastSpawnReason` e `spawnPointDiag`.
- Bundle/parse: 31/31 fontes, 13/13 bundle, sync 12/12.
- Ainda a validar ao vivo: gangster hostil sem provocação (hostile=0 no teste), caminhada de
  polícia/gangster, calçada real, despawn e missão. O F12 controla tipos/densidade.
