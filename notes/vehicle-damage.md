# Dano, fogo e explosão de veículos (MafiaVehicleDamage)

Mod: `mods/lua/MafiaVehicleDamage/Scripts/main.lua` (+ `enabled.txt`). Arquivo único, feito para rodar
como módulo do MafiaFreeRide (ex.: `vehicle_damage.lua` no `scripts/build-freeride.ps1`). Sem teclas.
Menu F12, seção `vehicle_damage` do `config.ini`: `enabled`, `missions` (padrão ligado) e
`resistance` (`baixa` x1,6 de dano, `normal`, `alta` x0,5). Testes pela ponte em `tests/`.

## Resumo: o jogo já tem tudo, só falta o gatilho

Pedido do usuário: "carros não explodem". Causa (verificada ao vivo, canal v, 26/11 ~20:50–21:10):
o `AH13Vehicle` tem saúde, fumaça, fogo e explosão nativos, mas fora das missões nada chama a
explosão, e saúde 0 só acende o motor (sem explodir). O mod liga esse caminho nativo.

| Peça nativa | Verificado ao vivo |
|---|---|
| `GetHealthRatio()` / `SetHealthRatio(float, bUpdateDriveSmoke)` | carros do tráfego com 0,83–0,98 depois de batidas; escrita lida de volta |
| Fumaça do motor abaixo de 0,5 (`H13VehicleDriveWheeledICE.DamageEffectHealthRatio = 0.5`) | `SetHealthRatio(0.3)` → `NS_Smoke_car_engine_damaged_lp` ativo |
| Fogo em 0 | `SetHealthRatio(0)` → `NS_Fire_car_engine_burning_lp` ativo (e `NS_Smoke_car_engine_destroyed_lp`). **Sem explosão**: o carro fica assim. Num carro, ~1 min depois o fogo tinha apagado |
| `TriggerResidualFire()` | `NS_Burning_Engine` ativo (labareda por `ResidualFireTime` = 3 s) |
| `ScheduleExplosion(3.0)` | explodiu entre 1,5 e 5,5 s depois (van LivingWorld, sem ninguém) |
| `Explode()` | na hora: `H13Health` 50 → 0, `NS_Explosion_Smoke_car_lp`, `NS_Residual_Fire_car_lp`, fogo do motor, carro se desloca (impulso), `GetVehicleBurn()` sobe de 0 a 1,0 em ~30 s (material queimado = carcaça) |
| `H13Health` (`UH13HealthComponent`, `BP_BaseCar_C` @0x18A8) | máx. 50. Batida baixa o `H13Health` e a ratio juntos (vizinho: 38,96/50 = 0,779 = ratio). `SetHealthRatio` **não** mexe no `H13Health` |
| `SetDamageResistance(r)` / `GetIncomingDamageMult()` | 0,5 → mult 0,5; 0 → 1,0; −0,5 → 1,0 (não amplifica) |
| `H13ExplosionComponent` (filho de `H13VehicleFuel`) | padrão: `BaseDamage 10`, `Radius 500`, `InnerRadius 1`, `DamageFalloff 1`, FX `NS_Explosion_car_lp`, som `WEP_PC_Explode_Grenade01`, regras `DA_ExplosionImpactRulesDataAsset`, ruído 10000 |
| Escrita em `ExplosionData` antes do `Explode()` | `Radius 6000`, `BaseDamage 1` (lido de volta) → o jogador a 54 m perdeu 1 de vida (15 → 14) |
| Dano nativo em carros vizinhos | **não há**: vizinho a 3,5 m ficou com `H13Health` 50 e ratio 1,0. A cadeia é do mod |
| `H13VehicleDestructionComponent` | `BaseImpulsePerSquareMeter 1000`, `MainBodyUpliftVelocityImpulse 250`, `VehicleDestroyGameplayEffect` e `KillPassengerGameplayEffect` = `GE_Kill` |

Jogador: `NeroHealthComponent` (máx. 15).

## O que o mod faz

Loop de 500 ms (`LoopInGameThreadWithDelay`, handle em `_G.MVD_loop`, geração em `_G.MVD_loopGen`) e um
hook pré em `/Script/Nero.NeroGAFireWeapon:AggregateHits` (despacho por `_G.MVD_DISPATCH.aggregate`,
registrado uma vez: `_G.MVD_hookAggregate`). Estado em `_G.MVD_STATE` (herdado por `dofile`).

1. **Conjunto vivo**: a cada tick `GetAllActorsOfClass(H13Vehicle)`; entrada por endereço + nome.
   Entrada fora do conjunto some sem ser tocada. Troca de mundo (endereço): esquece tudo.
2. **Elegibilidade** (cache 5 s): precisa ter `H13ExplosionComponent` (carroças não têm) e passar na
   política de missões (igual ao MafiaCarTheft): tag contendo `mission, quest, objective, story, cine,
   scripted, job, activity, chase, plot, checkpoint, nocarjack, invulner, nodamage` nunca; tags
   `LivingWorld`/`MafiaTraffic` sempre; em missão (fora do Free Ride ou job ativo) só essas;
   no Free Ride também `MafiaPolice`, `MafiaVehicleDamage` e carro sem tag. Carcaça (queima > 0,3 ou
   tag `MafiaVehicleDamageWreck`) nunca pega fogo de novo.
3. **Dano**:
   - tiro: carro em `HitActors` perde 0,045 (jogador) ou 0,03 (NPC) × resistência;
   - colisão: o jogo já baixa a ratio; com resistência `baixa` o mod soma mais 60% da queda; com
     `alta`, `SetDamageResistance(0.5)` (o jogo reduz o dano de batida pela metade);
   - explosão nativa (granada, molotov): se `H13Health/Max` < ratio, a ratio desce até lá.
4. **Estágios**: fumaça < 0,5 (nativa). Saúde <= 0,06: **fogo**: `SetHealthRatio(0)` (fogo nativo do
   motor), `TriggerResidualFire` a cada 2,5 s, `MafiaTraffic.ReleaseVehicle`, carro de IA para
   (`StopFollowingSplinePath`, freios), ocupantes NPC saem (`ExitSeatAndTeleportOut`) e civis fogem
   (`MCC_API.fleeFrom`). O jogador não é tirado: ele tem 6 a 9 s (3 a 6 s se o fogo veio de outra
   explosão) para sair.
5. **Explosão**: civis ainda sentados saem e morrem no tick seguinte; `ExplosionData.Radius = 900`,
   `InnerRadius = 200`, `BaseDamage = 10` (lido antes, escrito por propriedade, nunca por UFunction);
   `Explode()`; tag `MafiaVehicleDamageWreck`; efeitos do mod em volta:
   - carros com centro até 5,5 m pegam fogo (cadeia); até 11 m levam dano proporcional à distância
     (0,9 a 0); até 11 m são empurrados (`MeshComponent:AddImpulse`, 700 cm/s no centro, com subida);
   - civis a pé até 5 m: `MCC_API.killCivilian` com ragdoll arremessado para fora; até 30 m:
     `MCC_API.panicAround`;
   - personagens com saúde (jogador, policiais, inimigos): dano nativo da explosão do jogo;
   - evento `vehicle_exploded {vehicle, location, cause}` no `_G.MFR` (`cause`: `shot`, `collision`,
     `explosion`, `damage`, `script`).
6. **Carcaças**: ficam no mundo. Acima de 8 carcaças do mod, as mais velhas fora da vista, a mais de
   250 m e sem o jogador são destruídas (as do tráfego o MafiaTraffic remove: já foram soltas). Estado
   Lua novo: readota pelas tags.
7. **Segurança**: não age com input desligado/movimento ignorado, cinemática tocando ou teleporte do
   jogo; o relógio de quem está queimando é empurrado. Tempo = `GetTimeSeconds` (para na pausa).
8. **Desligar** (menu): carros em chamas voltam a 0,15 (fumaça), resistência volta a 0.

API `_G.MafiaVehicleDamage`: `Damage(v, amount, cause)`, `Ignite(v, cause)`, `StageOf(v)`,
`SetEnabled(bool)`, `Tick()`, `Config`, `State`. Modo de teste: `_G.MVD_TEST_MODE = true` antes do
`dofile` (sem loop, hook nem menu; log também em `_G.MVD_logbuf`).

## Verificado ao vivo (canal v, 26/11 ~20:50 a 21:20, NeroWorld, Free Ride)

| Teste | Resultado |
|---|---|
| Estágios (1 carro parado, sem ninguém, criado pelo spawner com a tag `MafiaVehicleDamage`) | 0,4: fumaça; `Damage` até 0: fogo (`NS_Fire_car_engine_burning_lp`, `NS_Burning_Engine`, `NS_Smoke_car_engine_destroyed_lp`) |
| **Cadeia** (modo de teste, `Tick()` pela ponte; dois carros parados a 3,7 m) | carro 1 aceso (`Ignite`) explodiu 8,3 s depois; o vizinho pegou fogo na mesma hora e explodiu 5,5 s depois; um carro do tráfego parado atrás (5 m) pegou fogo e explodiu 4,8 s depois. Carcaças empurradas 1,3 a 1,5 m. `H13Health` 50 a 0 e queima subindo nos três |
| Ocupantes / civis | motorista do carro do tráfego saiu do banco (log do MafiaTraffic); civis mortos pela explosão (`MafiaCivilianCombat: civil morto (explosão de carro)`) |
| Loop real (mod carregado por `dofile` no canal v) | `Damage(0.6)` duas vezes: fogo e explosão sozinha; ouvinte de teste recebeu `vehicle_exploded cause=shot`. Um carro do tráfego que já estava com `H13Health 0` sem explodir pegou fogo e explodiu ao carregar o mod |
| Dano no jogador | `BaseDamage 1, Radius 6000`: -1 de vida a 54 m. Num teste com `BaseDamage 14`, o jogador chegou a ~6 m do carro em chamas (estava se movendo, não por mim) e **morreu** com essa explosão e a do vizinho. Daí `BaseDamage = 10` |
| Menu | `_G.MFR.modules.vehicle_damage` registrado |
| Hook de tiro | registrado; **nenhum tiro em carro aconteceu** durante os testes |

**Incidente 21:15 (meu teste):** a cadeia com o loop real queimou e explodiu um carro que outro agente
testava e matou o motorista e o jogador. Regras de teste a partir daí: carro a mais de 40 m do jogador e fora
do raio de dano; só carros criados pelo teste (tag `MafiaVehicleDamage`); nada perto do jogador sem a trava
`bridge\player.lock`. `M.Damage`/`M.Ignite` agora recusam sozinhos carro a menos de
`ScriptMinPlayerDistance` (40 m) do jogador ou com outro carro sem a tag de teste a menos de 22 m
(o dobro do raio da cadeia); `force = true` (4º/3º argumento) ignora a trava.

Armadilhas dos testes: carros de teste na rua travam o tráfego (motoristas param ao lado); tirá-los da rua
por teleporte fez um bater no outro; com o jogador a 300 m+ o chão descarrega e os carros caem do mundo
(Z -60000). O jogo pausa sem foco (corrigido pelo coordenador às 21:15): spawns ficam pendentes.

Estado deixado às 21:18: módulo carregado no estado real e desligado. Às 21:20 o coordenador o integrou ao build e ligou pelo menu (ini `enabled=true`); às 21:21 recarreguei `vehicle_damage.lua` e `police.lua` por `dofile` depois do build. Além disso:
carros de teste destruídos; ouvinte de teste removido; `_G.MAFIAVD_PIN` vazio (1 ObjectLibrary vazio por
processo); globais de teste apagadas. Nenhum crash.

## Não verificado / suposições

- **Tiros**: que `HitActors` traga o carro quando o projétil acerta a lataria (`TArray<AActor*>` preenchido
  por `AddHitActor(FHitResult)`; o MafiaCivilianCombat já lê civis do mesmo array) (o hook pega tiros de NPC: verificado às 21:30). Se o jogo já der dano nativo de tiro no `H13Health`, ele entra
  pelo passo 3 e soma.
- Knockdown: civis são arremessados (ragdoll do MCC). Jogador e NPCs com saúde recebem o dano nativo; se a
  regra de impacto da explosão (`DA_ExplosionImpactRulesDataAsset`) derruba, não foi visto.
- Queda do dano nativo com a distância: o jogo aplica `DamageFalloff`; o -1 a 54 m (90% do raio) sugere
  arredondamento ou queda suave. A proporção exata não foi medida.
- Jogador dentro do carro na explosão: o `GE_Kill` de passageiros do jogo deve matar (não testado).
- Captura de tela da explosão: não feita (a câmera nunca estava virada para os carros de teste).
- Missões reais: não testado (lista branca de tags, igual ao roubo).

## Atribuição (polícia), rodada 21:20

Cada carro guarda o último causador do dano (`e.byPlayer`), sobrescrito a cada dano:
- tiro: `bFiredByPlayer` do `AggregateHits`;
- batida: o jogador está neste carro, ou o carro em que ele está (attach) está a menos de 9 m
  (`CrashPlayerRadius`);
- explosão em cadeia: herda o `byPlayer` do carro que explodiu;
- explosão nativa (granada/molotov, só o `H13Health` cai): suposição, conta como do jogador se ele está a
  menos de 40 m (`NativeExplosionPlayerRadius`); o jogo não dá o instigador.

`vehicle_exploded {vehicle, location, cause, byPlayer}`. A `MCC_API.killCivilian(civ, from, isHead, velocity,
cause)` não aceita opções e o `civilian_killed` dela não tem `byPlayer` (o MCC não é do meu escopo). Então o
mod registra cada civil que vai matar (`State.victims[endereço] = {name, byPlayer}`, 15 s) e expõe
`_G.MafiaVehicleDamage.KillInfo(victim) -> {byPlayer, cause="vehicle_explosion"} | nil`.

MafiaPolice (`reportCrime`, autorizado pelo coordenador): `data.byPlayer == false` ignora qualquer crime;
`civilian_killed` sem `byPlayer` consulta `KillInfo` da vítima; novo crime `vehicle_exploded` (calor 35, sem
testemunha ×0,3, raio 40 m, cooldown 8 s para uma cadeia contar uma vez) só com `byPlayer == true`.

Verificado ao vivo (21:21, canal v, módulos recarregados por `dofile` depois do build): `vehicle_exploded`
e `civilian_killed` com `byPlayer=false` → `[MafiaPolice] ... ignorado (não foi o jogador)`, nível 0;
`civilian_killed` sem `byPlayer` de um civil registrado como `byPlayer=false` → `KillInfo` false, ignorado,
nível 0. **Não testado** o caminho `byPlayer=true` (subiria o nível de procurado do usuário).

Hook de tiro (21:22–21:30, contador temporário no despacho, já removido): em ~8 min houve 1 disparo, de
NPC (`bFiredByPlayer=false`), com `HitActors = [BPP_PLA_CarusuAp_BuildingsBlock_02_a_C]`. Logo o hook pega
tiros de NPC e o array traz o ator atingido (inclusive não-personagem). **Ainda não visto** um carro no
array (nenhum tiro acertou carro nesse período).

Jogador dentro do carro na explosão: **não testado de propósito** (o `GE_Kill` de passageiros mataria o
jogador, e uma morte já atrapalhou os outros agentes às 21:15).

## Garagem (`MafiaGarageVehicle`), rodada ~21:35

- Carro com a tag `MafiaGarageVehicle` pode pegar fogo e explodir no Free Ride (tag na lista branca do Free
  Ride; em missão, não). A carcaça **nunca** é removida pelo limite de carcaças; `vehicle_exploded` sai
  normalmente (a garagem ouve).
- MafiaPolice: `destroyActor` recusa qualquer ator com essa tag (cobre viatura, limpeza de órfãos e fim de
  perseguição).
- Build rodado e os dois módulos recarregados por `dofile` no canal v sem erro. A situação "carro de garagem
  explodido" não foi exercitada ao vivo.

## Linha de base / garagem e loja (bug das 21:38), rodada ~21:45

Bug: a garagem recriou um carro salvo e aplicou motor a 0,6 depois da 1ª leitura do mod (1,0); a queda foi
lida como colisão (amplificada pela resistência) e o carro pegou fogo e explodiu a ~4 m do jogador.
Correções:
- `_G.MafiaVehicleDamage.Rebaseline(v)`: linha de base = saúde atual (ratio e `H13Health`), `cause`/`byPlayer`
  limpos; carro em chamas com saúde > `FireAt` deixa de queimar (timer some); carcaça reparada (queima
  <= 0,3) volta a "ok". Nunca aplica dano nem acende.
- Ouvintes no barramento (dono `MafiaVehicleDamage`): `vehicle_state_applied {vehicle, record}` (garagem) e
  `vehicle_repaired {vehicle}` (loja) chamam `Rebaseline`.
- 1ª observação de um carro (e a 1ª depois de recarregar o módulo) só grava a linha de base: nunca dano nem
  fogo, mesmo com saúde baixa. Subida de saúde só rebaseia. Queda de `H13Health` só conta se cair em relação
  à leitura anterior do próprio `H13Health` (antes comparava com a ratio). Fogo pelo tick só depois de uma
  queda observada.
- Efeito colateral: um carro que já aparece com saúde 0 (ex.: morto por outra coisa antes) não explode mais
  sozinho ao ser visto; precisa de dano novo.

Verificado ao vivo (canal v, carro de teste a 51 m do jogador, sem outros carros, loop real):
`SetHealthRatio(0.3)` + `vehicle_state_applied` → "ok" e linha de base 0,30 por 3 s; `SetHealthRatio(0.03)`
(abaixo do limite de fogo) + evento → "ok", sem fogo; `Repair(true)` + `vehicle_repaired` → 1,00, "ok";
`Repair` sem evento depois de 0,4 → "ok", linha de base subiu para 1,00 no tick seguinte. Carro destruído no fim.

## Pontos para o coordenador

- Build: adicionar `'vehicle_damage' = 'MafiaVehicleDamage'` ao `scripts/build-freeride.ps1`.
- Polícia: ouvir `vehicle_exploded` se quiser contar como crime (o evento não diz quem atirou). As mortes de
  civis pela explosão saem como `civilian_killed` do MafiaCivilianCombat, e a polícia culpa o jogador mesmo
  quando a explosão veio de uma batida do tráfego.
- Usa `_G.MCC_API` (`killCivilian`, `fleeFrom`, `panicAround`) e `_G.MafiaTraffic.ReleaseVehicle`, resolvidos
  na hora.

## Teste manual (usuário)

1. F12: "Dano e explosão de veículos" ligado; resistência normal.
2. Atirar num carro parado: depois de ~10 tiros o motor solta fumaça; ~25 tiros: fogo. Log:
   `[MafiaVehicleDamage] ... pegou fogo (shot); explode em N s`. Afastar-se: explode em 6 a 9 s; a carcaça
   escurece (queimada) em ~30 s.
3. Dois carros lado a lado: explodir um; o vizinho pega fogo na hora e explode 3 a 6 s depois.
4. Civis perto morrem arremessados; os de longe fogem. Ficar perto tira vida do jogador.
5. Bater o carro muitas vezes: fumaça e, no fim, fogo. Sair do carro em chamas e correr.
6. Resistência alta: o dobro de tiros/batidas. Baixa: bem menos.

## `alive` endurecido (2026-11-27, crash 18:30)

- `alive(a)` agora exige `IsValid`, ausência de `HasAnyInternalFlags(0x10000000)` (Unreachable,
  objeto condenado pelo GC) e `bActorIsBeingDestroyed ~= true` (pcall). Antes só lia o campo de
  destruição; `IsValid` pode dar true para objeto já condenado pelo GC. Nenhuma lógica de dano
  mudou.
- Parse OK; bundle `vehicle_damage.lua` rebuildado. Nada testado ao vivo.
