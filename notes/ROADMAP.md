# Roteiro

## Fase 1: Free Ride vivo (concluída, 2026-11-26)

- [x] Combate a civis: tiro, morte com ragdoll e sangue, atropelamento, medo ao apontar, saque com E
- [x] Roubo de carros (estacionados e do tráfego, motorista foge)
- [x] Tráfego: estradas do mundo vivo + rotas de veículo; freia para obstáculos, atropela, foge; motorista morto para o carro
- [x] Explosões de carro (cadeia, dano em área), tempo e clima dinâmicos, menu F12 com config.ini
- [x] Polícia: procurado com testemunhas, visão nativa, área de busca, Carabinieri a pé e viaturas
- [x] Política de missões (salvaguardas em cada mod)
- [x] Estabilidade: FUObjectHashTables, fixação de classes/assets, entrada automática no Free Ride

## Fase 2: Economia funcional (revisada em 2026-11-26; ver economy.md)

Revisão por decisão do usuário: a **garagem persistente foi removida** (o jogo já tem a garagem do
Enzo/lockup com todos os carros) e a **compra de veículos foi removida** (o jogo já vende na loja do
Pasquali). Sobrou uma economia de rua enxuta:

1. **Desmanche do Pasquali** (`fence`, no posto do Pasquali/FenceGalante): venda direta pelo E, preço
   por modelo/estado, integração com o nível de procurado da polícia, NPC Pasquale com idle e a
   sequence nativa de inspeção do carro (`AS_Sc_Ch07_FenceCarInspection_Entry`, 10,8 s).
2. **Oficina/posto da nossa loja: removida.** O jogo já tem `BP_RefuellingStation` e o WISO
   `BP_WISOPasqualeCarRepair`; recriar era pior.
3. **Customização:** a tela nativa é Noesis/XAML e não é extensível por Lua; ficou o bodyshop externo
   visual `MafiaBodyshop` (abas Pintura/Rodas/Interior/Motor, prévia ao vivo, preço em Dinari).

Histórico: o fonte do MafiaGarage e o `garage.json` continuam no repositório, mas fora do build.

## Fase 3: Atividades que dão vida ao mapa (pedida pelo usuário)

1. **Trabalhos de motorista:** táxi clandestino, transporte de passageiros importantes e entregas.
2. **Transporte de cargas:** levar mercadorias, contrabando, vinho e armas entre vilarejos.
3. **Eventos aleatórios:** emboscadas, assaltos em andamento, brigas de rua e pedidos de ajuda.
4. **Vida civil:** mercados, bares, igrejas, tavernas, NPCs interativos e pequenos eventos.

Integra com a economia (pagamento em Dinari, compra/venda) e com a polícia (contrabando e armas aumentam
o procurado se flagrado). O jogo já tem atividades de Free Ride reaproveitáveis (`BPFL_FreerideJob`,
`BP_ActivityCMS_FreeRideExt_Job_*`: VehicleDelivery, VehicleTowing, LootCache; objetivos e timer de
`BPFL_FreerideChallengeUtility`).

## Ajustes e limitações em aberto (pedido do usuário, 2026-11-26)

- [x] Cidade: engarrafamento da praça resolvido (medido: 9 parados -> 1; corredor estreito com
      passagem alternada). Ruas internas: a rota customizada por navmesh foi implementada e
      **REPROVADA** no teste com 1 carro (o navmesh é de pedestre; o carro anda 2–5 m e para).
      Rotas/carros de teste removidos; densidade de volta a 14. Precisa de spline de carro real
      ou rota gravada no leito da rua — ver `notes/traffic.md` seção 13.
- [x] Chuva: chão molhado (`MPC_GlobalParameterCollection.WetnessAmount`) e carros molhados
      verificados; cobertura sob toldo implementada (5 traces) mas o teste sob um toldo real ficou
      pendente (o agente não achou um toldo carregado na área). Ver `notes/world-time-weather.md`.
- [x] Raios: trovão Wwise (`MS_Thunder_Roll_Outdoor/Indoor_01`) com atraso por distância,
      verificado (playing ID) em `notes/world-time-weather.md`.
- [x] Marcadores das lojas no mapa nativo via `MafiaMapMarkers` (UMapIconData no
      `PauseMenuMapTabController`; calibração ICP). Falta o usuário abrir o mapa para ver.
- [x] Saque em NPC civil com a animação nativa `AS_hero_nw_loot_body` (1,0 s), pagamento em 60% e
      restore do mesh verificado (0→1→0) em `notes/civilian-combat.md`.
- [x] NPCs "travados" em WorldInteraction: causa raiz (attach tratado como veículo + interação nunca
      encerrada + capsule sem colisão no canal 14) corrigida e verificada (ragdoll e interação
      liberada) em `notes/civilian-combat.md`.
- [x] Garagem persistente removida do build/main; concessionária e oficina removidas.
- [x] UI nativa em todos os recursos: `MafiaUI` com fontes/cores reais dos XAML (Clarika/Accia,
      Brand_*), menu F12, HUD da polícia, bodyshop, toasts da economia/saque e confirm; ver
      `notes/ui-native-impl.md`.
- [x] Roubo de carro com gente pelo E: saca a arma (`MCC_API.drawWeaponAndAim`), o motorista sai
      pela animação nativa e foge; verificado ao vivo; a mira manual virou opção desligada.
- [x] Neblina jogável: teto de densidade (0,06/0,005), sem névoa com tempestade e opção F12
      off/leve/normal; ver `notes/world-time-weather.md`.
- [ ] Roubo de carro com ocupantes está estranho (sem animação de puxar o motorista): trocar por
      apontar a arma para o ocupante, que sai do carro com a animação nativa de saída e foge; E só
      entra no carro vazio. Usar animações do próprio jogo; animação externa só se necessário.
- [ ] Customização de veículo do jogo é simplista: estender a nativa (motor, rodas, interior...) ou
      bodyshop externo com UI visual, parecida com o jogo — não menus arcaicos.
- [ ] UI de TODOS os recursos no padrão do jogo (HUD, prompts, toasts, menu F12): nada de painel de
      texto grosseiro nem menu aparecendo sem necessidade. Ver `notes/UI_NATIVE.md`.
- [x] Roubo de carro pelo E com sequência de assalto (saca a arma/aponta e o motorista sai com a
      animação nativa); a mira manual virou opção desligada por padrão. Ver `notes/car-theft.md`.
- [x] Garagem persistente removida (o jogo já tem a garagem do Enzo).
- [x] Compra de carros removida; oficina/posto removida (o posto do Pasquali já abastece/repara).
      Resta o desmanche no posto do Pasquali.

## Fase 3: PAUSADA a pedido do usuário (2026-11-26 23:39; ver PHASE3_PLAN.md)

- Agente de **gangsters armados + eventos aleatórios**: parado antes de criar o módulo; pesquisa de
  facção/spawners feita (spawners `BP_Spawner_Char_Bandit_*`).
- Agente de **trabalhos de motorista + cargas/contrabando**: parado; deixou um começo de módulo em
  `mods/lua/MafiaJobs/Scripts/main.lua` (NÃO integrado no build, não testado). Retomar por ele.
- Agente de **vida civil**: parado antes de criar o módulo; levantou PlayerStarts/pontos.
- Nada da fase 3 ficou carregado no jogo; sem atores de teste, dinheiro/procurado limpos.
- Para retomar: reler `PHASE3_PLAN.md`, retomar pelos agentes ou por um novo, integrar só depois de
  testar (mesmo padrão dos outros módulos).

## Referências da fase 2

Pontos de partida conhecidos: `BPFL_Economy.AddDinari` (dinheiro do jogador), `IsFreerideLockupUnlocked`
e `BPFL_FreerideJob` (o Free Ride tem um "lockup"), Carcyclopedia (catálogo de carros do jogo),
spawners `BP_Spawner_Vehicle_<Modelo>_C` (ver `notes/traffic.md`), barramento `_G.MFR` (evento
`car_stolen`). Persistência própria em arquivo (não mexer nos saves do jogo).
