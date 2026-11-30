# Quick Design Spec: Trabalhos livres (MafiaJobs)

**Type**: New Small System (no limite superior: ver "Escopo e fatiamento")
**Scope**: Quatro linhas de trabalho avulso no Free Ride (Entregas, Motorista, Cobrança, Assassinatos),
aceitas com contatos no mapa, pagas em Dinari pelo MafiaEconomy, com calor pelo MafiaPolice e
reputação por linha. Não cria missões, não toca em save do jogo, não usa o sistema de missão nativo.
**Date**: 2026-11-28
**GDD Reference**: sem GDD (`workflow: minimal`). Fontes: `notes/PHASE3_PLAN.md` §1-2,
`notes/ROADMAP.md` (Fase 3), `notes/economy.md`, `notes/police.md`, cabeçalho de
`mods/lua/MafiaJobs/Scripts/main.lua` (rascunho não testado).
**Estimated Implementation**: Fatia A (contatos + Entregas + Motorista, reaproveitando o rascunho)
~3-4 dias; Fatia B (Cobrança) ~2 dias; Fatia C (Assassinatos) ~2-3 dias, sem contar a infra de
"NPC armado hostil" da Fase 3 (pré-requisito das variantes com guarda-costas).

> Escopo e fatiamento: o conjunto passa de uma semana. Ele cabe em quick-spec porque é um módulo
> isolado que só consome APIs existentes (`_G.MafiaEconomy`, `_G.MafiaPolice`, `_G.MFR`,
> `_G.MafiaUI`, `_G.MafiaMapMarkers`), mas deve ser entregue em três fatias, cada uma testada no jogo
> antes da próxima.

---


## Decisões do usuário (2026-11-28) — prevalecem sobre o resto deste documento

1. **Aceitação**: contatos no mapa para Entregas, Cobrança e Assassinatos (E para falar, bilhete).
   **Motorista vira "modo táxi" estilo GTA San Andreas**: só funciona num `BP_ShubertSixTaxi_C`. Ao
   entrar num táxi aparece o prompt "E: começar turno de táxi"; o turno dá corridas em sequência
   (passageiro → destino → próximo passageiro) até o jogador sair do táxi por alguns segundos ou
   cancelar no F12. Sem aceno em carro comum; `TaxiCarBonus` deixa de existir.
2. **Como obter um táxi**: os dois — um ponto de táxi fixo no mapa com um táxi estacionado
   (repõe depois de um tempo se sumir/for destruído) **e** táxis raros no tráfego (MafiaTraffic).
3. **Escopo desta rodada**: Fatia A (contatos + Entregas + modo táxi) implementada e testada no jogo.
   Cobrança e Assassinatos na rodada seguinte.
4. **Capangas, quem matou, mãos para cima**: sondar no jogo já nesta rodada (resultados em
   `notes/jobs-probes.md`).
5. **Mudanças aprovadas em outros mods**: MafiaPolice, MafiaUI, MafiaTraffic, MafiaCivilianCombat
   (e MafiaMapMarkers para os marcadores fixos de contatos e ponto de táxi).
6. **Padrões aplicados**: Pasquale = Entregas, taverneiro = Cobrança, barbeiro = Assassinatos;
   Assassinatos desbloqueiam com Cobrança nível 2; ficar com o dinheiro da cobrança é permitido e
   zera a reputação; parte do jogador na cobrança 35% (medir depois); `[jobs] pay_mult` próprio;
   prompt do pátio do Pasquali separado por situação (desmanche = carro vazio perto; contato =
   jogador a pé ao lado dele).

---

## Overview

O jogador procura um **contato** num ponto fixo do mapa (um NPC parado, com prompt "E: Falar"),
recebe um trabalho da linha daquele contato, executa-o no mundo aberto e é pago na conclusão (ou,
na Cobrança, ao devolver o dinheiro ao contato). Cada linha tem **reputação** própria; ao subir de
nível, o contato oferece variantes mais difíceis e mais bem pagas. Um trabalho por vez. O módulo
reage ao estado existente (procurado, carro destruído, missão, recarga de mundo) e sempre limpa o
que criou.

## Aceitação de trabalhos: opções comparadas

| Opção | Como funciona | A favor | Contra |
|---|---|---|---|
| (a) Teclas dirigindo (rascunho: H/J/K/L) | Aperta a tecla e o trabalho nasce perto | Zero viagem; já rascunhado | **H já é "chamar a gangue" (MafiaAllies)**; viola a regra do projeto "sem teclas novas além de E"; sem lugar no mundo, sem fantasia; vira farm (aceita/cancela até sair fácil) |
| (b) Contatos no mapa | NPC parado num bar/oficina/barbearia; E fala; o "pizzino" (bilhete) descreve o trabalho | Época certa (sem telefone: recado, bilhete, conversa no balcão); dá motivo para cruzar o mapa; cooldown natural por contato; usa só o E | Exige escolher e validar 3-4 pontos no mapa e spawnar NPC fixo (já feito com Pasquale) |
| (c) Entrada no menu F12 | Lista de trabalhos no menu | Fácil de implementar | Quebra imersão; o projeto pediu UI nativa e "nada de menu sem necessidade"; F12 é de configuração |
| (d) Híbrido: (b) + aceno na rua para Motorista | Contatos para 3 linhas; cliente de táxi acena na calçada quando o jogador dirige devagar perto | Táxi vira um loop de rua orgânico (o que um táxi clandestino realmente é) | Mais um gatilho a tunar (chance, raio) |

**Recomendação: (d).** Contatos para Entregas, Cobrança e Assassinatos; Motorista por **aceno na
rua** (cliente com o braço levantado, prompt "E: Pegar passageiro" ao parar ao lado) com um ponto de
táxi opcional como contato. O F12 fica só com ligar/desligar, multiplicador de pagamento e
"Cancelar trabalho atual". Pilar servido: Fantasia (mundo de 1900 sem telefone) e Autonomia
(o jogador escolhe a linha indo até o contato).

Contatos propostos (a confirmar no jogo; posições ainda não validadas, exceto a do Pasquali):

| Linha | Contato | Ponto |
|---|---|---|
| Entregas | Pasquale, no posto do Pasquali (NPC já spawnado pelo MafiaEconomy) | `fence_pasquali` (-102381, 81582, 3604), verificado |
| Cobrança | Oste (dono de taverna) | a escolher (taverna em San Celeste ou Porto Almaro) |
| Assassinatos | Barbeiro | a escolher; só aparece após o desbloqueio (ver Progressão) |
| Motorista (opcional) | Ponto de carruagens/táxi | a escolher; o aceno na rua funciona sem ele |

---

## Core Rules

### Regras comuns

1. **Estado**: `idle` → `offered` → `active` → (`success` | `failed` | `cancelled`) → `cooldown` → `idle`.
2. **Aceitar**: perto do contato (≤ 3 m, a pé), E abre um aviso nativo com o pizzino
   (linha, variante, destino aproximado, pagamento estimado) e as opções "E: Aceitar" e
   "Afastar-se = recusar". Sem painel de lista. Recusar não custa nada; o contato oferece a mesma
   oferta por `OfferHoldSec` (anti-rerrolagem).
3. **Um trabalho ativo por vez.** Com um ativo, os contatos dizem "Termine o que começou".
4. **HUD**: uma linha de objetivo (via `_G.MafiaUI.Objective` se existir; senão o HUD do rascunho)
   com objetivo e distância. Destino no mapa nativo via `_G.MafiaMapMarkers` **se** o marcador
   dinâmico funcionar (ver Riscos R2); senão só HUD com distância e direção cardeal.
5. **Bloqueios de início** (herdados do rascunho): só Free Ride (interruptor `missions` desligado
   por padrão), fora de cinemática/input bloqueado, sem menu F12 aberto, sem roubo de carro em
   andamento, procurado = 0 para aceitar (exceto Assassinatos T3, que aceita com nível I).
6. **Pagamento** sempre por `_G.MafiaEconomy.AddMoney(n)` com leitura antes/depois (padrão do mod);
   ausente o MafiaEconomy, o trabalho não é oferecido (aviso "Contato indisponível").
7. **Atores criados** levam tag `MafiaJobs*` e são **reencontrados por tag a cada tick**
   (`GetAllActorsWithTag`), nunca guardados como UObject entre ticks (memória do projeto: sonda em
   objeto guardado derrubou o jogo após recarga de mundo).
8. **Evento no barramento**: `_G.MFR.emit("job_finished", {line, variant, tier, result, pay, rep})`
   e `job_started` com os mesmos campos menos `pay`.
9. **Cancelar**: entrada F12 "Cancelar trabalho" ou falar com o contato da linha. Cancelar = falha
   sem perda de reputação na primeira vez em `CancelGraceSec`; depois, conta como falha.
10. **Persistência**: reputação e estatística em `...\ue4ss\Mods\MafiaFreeRide\jobs\jobs.json`
    (gravação atômica tmp + rename, `schema` versionado, arquivo corrompido = backup e recomeça).
    Trabalho em andamento **não** persiste.

### Entregas (contato: Pasquale)

Loop: aceitar → ir ao ponto de coleta (ou carregar no próprio posto) com um carro → a carga entra
no carro → dirigir até o destino (300-800 m) → parar (≤ 15 m, ≤ 20 km/h) → pago.

| Variante | Tier | Regra própria |
|---|---|---|
| Mercadoria comum | 1 | tempo limite |
| Frágil (vinho, azeite) | 1+ | integridade cai com batidas; < `FragileFailBelow` = falha |
| Contrabando | 2+ | se um policial do mod **vir** o jogador com a carga a ≤ `SmuggleSeeRadius`, denúncia `contraband` |
| Armas | 3 | como contrabando com calor maior; emboscada opcional (depende da infra R4) |

- Carga: prop anexado ao carro se o anexo funcionar (R3); senão carga "abstrata" (estado do mod,
  ícone no HUD). A regra de jogo é a mesma nos dois casos.
- Troca de carro no meio: a carga fica no carro original; o HUD aponta para ele ("A carga ficou no
  carro"). Carro destruído com a carga = falha.
- Batida (frágil): impacto = queda de velocidade ≥ `ImpactDeltaKmh` entre dois ticks **ou** queda
  de saúde do veículo ≥ `ImpactHealthDelta`; cada impacto tira `ImpactLoss` de integridade.

### Motorista (aceno na rua)

Loop: dirigindo devagar (≤ `HailMaxKmh`) por rua com amostras do MafiaTraffic, um cliente pode
acenar (chance por intervalo) → parar ao lado → E → cliente senta no banco de passageiro
(`UH13SeatComponent:EnterSeat`, verificado pela polícia) → destino 200-600 m → parar → pago, cliente
desce e vai embora.

| Variante | Tier | Regra própria |
|---|---|---|
| Cliente comum | 1 | gorjeta por rapidez e carro inteiro |
| Notável (padre, advogado, dama) | 2+ | exige direção suave: cada impacto ou curva brusca tira `VipComplaintLoss`; 3 reclamações = desce e não paga |
| Fugitivo | 3 | ao embarcar, o mod gera denúncia (procurado I); pagamento só se chegar com nível 0 ou perder a polícia antes do destino |

- Recusa de embarque: procurado ≥ I (exceto Fugitivo), carro com saúde < `MinCarHealth`, carro de
  polícia, sem banco de passageiro livre.
- Cliente morto ou ferido pelo jogador = falha + crime normal pelo MCC (já existe).
- Procurado subir para ≥ II com cliente comum/notável: ele pede para descer no próximo trecho
  parado; paga 30% da corrida percorrida.
- Carro `Shubert Six Taxi` dá `TaxiCarBonus` (o jogo tem o modelo; dá identidade sem obrigar).

### Cobrança (contato: Oste)

Loop: aceitar → ir à área do devedor (círculo de busca de `DebtorSearchRadius`, não ponto exato) →
achar o devedor (HUD mostra distância quando ≤ 60 m) → fazê-lo pagar → **devolver o dinheiro ao
oste** dentro de `ReturnLimitSec` → recebe a parte.

Fazer pagar:
- **Intimidar**: apontar a arma para o devedor a ≤ `IntimidateRadius` por `IntimidateSec` (usa a
  detecção de "ameaça" que o MCC já emite como `civilian_threatened`; ela não gera calor desde 27/11).
- **Bater** (se o MCC expuser dano corpo a corpo; R6): reduz o tempo de intimidação pela metade.
- **Matar**: a dívida morre com ele. Pagamento 0, reputação −1, crime normal.

| Variante | Tier | Regra própria |
|---|---|---|
| Paga com medo | 1 | só intimidar |
| Foge a pé | 1+ | ao ver o jogador a ≤ 15 m, `MCC_API.fleeFrom`; alcançar a ≤ 2,5 m o faz render-se |
| Foge de carro | 2+ | entra num carro e foge (`FleeVehicle` do tráfego); parar o carro (velocidade 0 por 3 s ou saúde < 50%) o faz descer e render-se |
| Guarda-costas | 3 | 1-2 capangas armados hostis (depende da infra R4); sem a infra, variante desligada |

**Escolha do jogador (traição)**: o dinheiro cobrado fica numa "bolsa" do mod, não no saldo. Levar
ao oste = parte `CollectCut`. Não levar dentro do prazo (ou cancelar com a bolsa cheia) = o jogador
fica com 100% da dívida, a reputação da linha zera e o oste recusa trabalho por
`BetrayalLockoutSec`. Escolha real (Autonomia): mais dinheiro agora contra a progressão da linha.

### Assassinatos (contato: Barbeiro)

Loop: aceitar → ir à área do alvo → identificar (HUD de distância ≤ 80 m; descrição curta no
pizzino: "chapéu claro, perto da fonte") → matar → afastar-se `ExfilDist` do corpo → pago na hora
(sem voltar ao contato).

| Variante | Tier | Regra própria |
|---|---|---|
| Alvo a pé, sozinho | 1 | — |
| Alvo dirigindo | 2+ | o alvo dirige no tráfego; foge se atirarem perto |
| Alvo com escolta | 3 | 2 guarda-costas armados hostis (infra R4) |

Condições opcionais sorteadas (0-2 por contrato, mais em tier alto), cada uma com bônus:

| Condição | Detecção | Bônus |
|---|---|---|
| Sem testemunhas | nenhuma denúncia gerada pela morte (R5: precisa de sinal do MafiaPolice) | `BonusNoWitness` |
| Parecer acidente | `civilian_killed.cause == "runover"` (o evento já traz `victim` e `cause`) | `BonusAccident` |
| Dentro do prazo | morte antes de `ContractTimeSec` | `BonusTime` |

- Identificação da morte: `civilian_killed.victim` com a tag `MafiaJobsTarget` (validar o ator
  antes de ler a tag).
- Matar um civil errado: nada especial (crime normal); o contrato segue.
- Alvo some (despawn, recarga): contrato cancelado sem penalidade.
- O calor da morte vem do caminho que já existe (`civilian_killed` → MafiaPolice); o módulo não
  soma calor extra.

### Progressão (reputação por linha)

- `rep` inteiro ≥ 0 por linha. Sucesso +1; sucesso com todas as condições/bônus +2; falha −1;
  traição (Cobrança) = 0.
- Tiers: T1 com `rep` 0-3, T2 com 4-9, T3 com ≥ 10 (`TierThresholds = {4, 10}`).
- O tier decide quais variantes podem ser sorteadas e o `M_tier` do pagamento.
- **Desbloqueio do Barbeiro**: Cobrança T2 (o oste "apresenta" o barbeiro). Dá um arco de
  descoberta: o trabalho mais sombrio é conquistado, não está no mapa desde o início.
- HUD ao subir de tier: toast nativo "Rispetto: Cobrança II".

---

## Fórmulas

Âncoras da economia atual (x1): carros 600-3000 D; desmanche de roubado =
`base × 0,30 × (0,25 + 0,75 × saúde)` (Celeste Mark 2 inteiro = 330 D, Delizia = 750 D, um carro por
ponto a cada 120 s); saque de civil 3-25 D; suborno 50/150 D; bodyshop: pintura 150, rodas 250,
motor 400/900/1600. Roubar e desmanchar rende ~100-200 D/min com risco de calor 20. Os trabalhos
miram a mesma ordem de grandeza: legais abaixo, sujos acima.

**Alvo de rendimento (D por minuto de trabalho, incluindo deslocamento):**

| Linha | T1 | T2 | T3 | Risco |
|---|---|---|---|---|
| Motorista | 40 | 60 | 90 | baixo |
| Entregas | 50 | 80 | 120 | baixo → médio (contrabando) |
| Cobrança | 80 | 120 | 160 | médio |
| Assassinatos | 120 | 180 | 250 | alto (calor 45 por morte testemunhada) |

`pay_mult` é o multiplicador global do F12 (`[jobs] pay_mult`); `M_tier = {1,0; 1,35; 1,75}`.

**Motorista**
`P = round((B_t + k_t × d) × M_tier × M_var × (1 + tip_s × s + tip_h × h) × pay_mult)`
- `d`: distância em linha reta coleta→destino, m (200-600)
- `s = clamp(1 − (T − T_par)/T_par, 0, 1)`, `T_par = d×100/ParSpeed + ParBuffer`
- `h = 1` se a saúde do carro caiu < 10% na corrida, senão 0
- Defaults: `B_t = 45`, `k_t = 0,08`, `tip_s = 0,20`, `tip_h = 0,10`, `M_var`: comum 1, notável 1,8, fugitivo 2,5
- Exemplo T1, 400 m, no par, carro inteiro: (45 + 32) × 1 × 1 × 1,30 = **100 D** em ~2 min ≈ 50 D/min

**Entregas**
`P = round((B_d + k_d × d) × M_tier × M_var × I × (1 + tb × r) × pay_mult)`
- `I`: integridade 0-1 (só frágil; senão 1); `r = clamp(T_rest / T_lim, 0, 1)`
- `T_lim = d×100/LimitSpeed + LimitBuffer` (derivado da distância, não fixo 300 s)
- Defaults: `B_d = 60`, `k_d = 0,10`, `tb = 0,15`, `M_var`: comum 1, frágil 1,3, contrabando 1,8, armas 2,5
- Exemplo T2 contrabando, 600 m, metade do tempo sobrando: (60 + 60) × 1,35 × 1,8 × 1,075 = **313 D** em ~4 min ≈ 78 D/min

**Cobrança**
`D_debt ~ U[Dmin_tier, Dmax_tier]` = T1 150-300, T2 300-600, T3 600-1200
`P_honesto = round(CollectCut × D_debt × pay_mult)`, `CollectCut = 0,35`; `P_traição = D_debt`
- Exemplo T2, dívida 450: honesto **158 D** (+1 rep); traição 450 D (rep 0, bloqueio)
- Ida e volta ~3-4 min → ~45 D/min no T2? Abaixo do alvo: por isso o default de `CollectCut` pode
  subir para 0,5 se o teste medir trabalho > 3 min (knob marcado para validar).

**Assassinatos**
`P = round(B_k[tier] × (1 + Σ bônus_cumpridos) × pay_mult)`, `B_k = {300, 600, 1000}`
- Bônus: `BonusNoWitness = 0,5`, `BonusAccident = 0,4`, `BonusTime = 0,2`
- Exemplo T3 sem testemunhas e no prazo: 1000 × 1,7 = **1700 D** (≈ motor nível 3 do bodyshop)

**Reputação**: `tier = 1 + (rep ≥ 4) + (rep ≥ 10)`.

---

## Polícia e calor

| Situação | Mecanismo | Status da API |
|---|---|---|
| Matar alvo/devedor/cliente | `civilian_killed` já tratado | existe |
| Contrabando/armas vistos | `_G.MafiaPolice.ReportCrime("contraband", loc)` | **precisa** de nova linha em `CONFIG.Crimes` (calor 25 contrabando, 40 armas) e de saber se um policial vê o jogador (hoje interno) |
| Fugitivo no táxi | `ReportCrime("harboring", loc)` no embarque, calor para nível I | nova linha em `CONFIG.Crimes` |
| Sem testemunhas | precisa de um evento `crime_reported {kind, victim?}` ou retorno de `ReportCrime` | **não existe** |
| Suborno | inalterado; serve para salvar um contrato com nível I | existe (B) |

Mudanças no MafiaPolice são de outro dono: pedir ao coordenador (regra de coordenação).

---

## Edge Cases

| Caso | Regra |
|---|---|
| Carro destruído | Entregas: falha. Motorista: falha (cliente sai/ragdoll pelo jogo). Cobrança/Assassinatos: não afeta |
| Jogador sai do carro | Entregas/Motorista: `AbandonSec` (5 s) fora do carro **e** a > 30 m dele = falha; a pé ao lado (ex.: tiroteio) não falha |
| Jogador morre | falha, sem perda de reputação (a morte já custa); bolsa da Cobrança perdida |
| Missão começa / cinemática | cancela em silêncio, limpa atores, sem pagamento e sem penalidade |
| Recarga de mundo / troca de pawn | cancela sem penalidade; nada de UObject guardado; varredura por tag na primeira carga |
| Recarga do mod (Ctrl+R) | `Cleanup` da API anterior antes de trocar (padrão do rascunho) |
| Procurado sobe durante o trabalho | Motorista: regra acima. Entregas: segue (o risco é o jogo). Cobrança: devedor some se nível ≥ II por 60 s. Assassinatos: segue |
| Alvo/devedor/cliente não nasce (spawn falhou) | `SpawnTimeoutSec`, cancela sem penalidade, toast "O contato não achou ninguém" |
| Destino inalcançável (morro, água) | sorteio usa `DestMaxDz`/`DestRelaxedDz` do rascunho; segunda falha = outro destino |
| Saldo/MafiaEconomy ausente | linhas não são oferecidas |
| Jogador tenta farmar recusando | `OfferHoldSec` mantém a mesma oferta |
| Jogador mata o cliente do táxi para saquear | saque civil 3-25 D + crime + falha: não compensa |
| Jogador desmancha o carro da entrega | carga perdida = falha; o desmanche paga o carro (aceito, é escolha) |
| Contrato com nível III | não aceita; T3 aceita com nível I |

## Riscos (tecnologia não provada)

| # | Dependência | Status | Plano se falhar |
|---|---|---|---|
| R1 | NPC contato fixo, parado, com idle | Provado (Pasquale) | — |
| R2 | Marcador **dinâmico** de destino no mapa nativo | `MafiaMapMarkers` adiciona ícones, mas não remove (TArray sem Remove; marca como oculto); trocar a cada trabalho não verificado | HUD com distância e direção; um ícone fixo por contato |
| R3 | Prop de carga anexado ao carro | Rascunho, não testado | carga abstrata (só estado + HUD) |
| R4 | NPC armado hostil não-polícia (guarda-costas, emboscada) | Infra da Fase 3 não construída; a polícia prova facção + awareness só para Carabinieri | variantes T3 com escolta desligadas até a infra existir |
| R5 | Saber se uma morte gerou denúncia | Sem evento | condição "sem testemunhas" desligada até o MafiaPolice emitir `crime_reported` |
| R6 | Detectar dano corpo a corpo no devedor | Não verificado | só intimidação por arma |
| R7 | Cliente acenando (montagem de aceno) e sentando sozinho | Sentar provado (polícia); aceno não | cliente parado na calçada + prompt |
| R8 | Devedor fugindo de carro | `FleeVehicle` existe no tráfego; usar com NPC do mod não verificado | variante desligada |

## Tuning Knobs

Todos em `config.ini`, seção `[jobs]`, lidos com `_G.MFR.getSetting` com defaults no `CONFIG`.

| Knob | Default | Range | Categoria | Razão |
|---|---|---|---|---|
| `enabled` | true | bool | gate | — |
| `missions` | false | bool | gate | padrão do projeto |
| `pay_mult` | 1,0 | 0,5-2,0 | curve | mesmo padrão do `price_mult` da economia |
| `TierThresholds` | {4, 10} | 2-20 | gate | T2 após ~1 h na linha, T3 após ~2-3 h |
| `TierMult` | {1,0; 1,35; 1,75} | 1-3 | curve | T3 ≈ desmanche de carro bom |
| `OfferHoldSec` | 180 | 0-600 | gate | anti-rerrolagem |
| `ContactCooldownSec` | 45 | 0-300 | gate | ritmo entre trabalhos |
| `CancelGraceSec` | 30 | 0-120 | gate | aceitou sem querer |
| `HailChancePerMin` | 0,6 | 0-1 | gate | ~1 cliente por 2 min dirigindo devagar |
| `HailMaxKmh` | 25 | 10-50 | feel | — |
| `TaxiBase` / `TaxiPerMeter` | 45 / 0,08 | — | curve | rascunho; dá ~50 D/min no T1 |
| `TaxiMinDist` / `TaxiMaxDist` | 200 / 600 m | 100-1500 | gate | corrida de 1-3 min |
| `ParSpeed` / `ParBuffer` | 650 cm/s / 18 s | — | feel | rascunho |
| `DeliveryBase` / `DeliveryPerMeter` | 60 / 0,10 | — | curve | rascunho |
| `DeliveryMinDist` / `MaxDist` | 300 / 800 m | 150-2000 | gate | rascunho |
| `LimitSpeed` / `LimitBuffer` | 800 cm/s / 60 s | — | gate | prazo justo para qualquer carro |
| `ImpactDeltaKmh` / `ImpactHealthDelta` / `ImpactLoss` | 20 / 0,05 / 0,15 | — | feel | ~4 batidas fortes quebram a carga |
| `FragileFailBelow` | 0,4 | 0-1 | gate | — |
| `SmuggleSeeRadius` | 30 m | 10-80 | gate | — |
| `CollectCut` | 0,35 | 0,2-0,6 | curve | validar contra o tempo medido |
| `DebtRange` | T1 150-300, T2 300-600, T3 600-1200 | — | curve | — |
| `IntimidateRadius` / `IntimidateSec` | 8 m / 3 s | — | feel | — |
| `ReturnLimitSec` | 600 | 120-1800 | gate | prazo da traição |
| `BetrayalLockoutSec` | 900 | 0-3600 | gate | — |
| `ContractBase` | {300, 600, 1000} | — | curve | — |
| `BonusNoWitness` / `BonusAccident` / `BonusTime` | 0,5 / 0,4 / 0,2 | 0-1 | curve | — |
| `ContractTimeSec` | 480 | 120-1200 | gate | — |
| `ExfilDist` | 100 m | 30-300 | gate | — |
| `AbandonSec` / `MinCarHealth` / `ArriveRadius` / `ArriveMaxSpeed` | 5 s / 0,10 / 15 m / 20 km/h | — | feel | rascunho |

## Acceptance Criteria

Verificação no jogo (hot-reload, UE4SS.log e captura em `production/qa/evidence/`):

Funcionais
- [ ] Perto de cada contato a pé aparece "E: Falar"; E mostra o pizzino com linha, variante e
      pagamento estimado; afastar-se recusa. Nenhuma tecla nova além do E é registrada (log das binds).
- [ ] Recusar e voltar dentro de `OfferHoldSec` mostra a mesma oferta.
- [ ] Motorista: dirigindo ≤ 25 km/h em rua, um cliente acena em até ~3 min; parar ao lado e E faz
      ele sentar no passageiro; chegar ao destino (≤ 15 m, ≤ 20 km/h) paga o valor da fórmula
      (saldo antes/depois no log bate com `P` ±1 D) e ele desce.
- [ ] Entregas frágil: 4 batidas fortes falham o trabalho; sem batidas paga `I = 1`.
- [ ] Contrabando: um Carabiniere do mod ver o jogador com a carga gera denúncia `contraband` (log
      do MafiaPolice) e o nível sobe.
- [ ] Cobrança: apontar a arma 3 s no devedor a ≤ 8 m o faz pagar; devolver ao oste paga
      `CollectCut × dívida`; não devolver em `ReturnLimitSec` soma a dívida inteira, zera a rep da
      linha e o oste recusa por `BetrayalLockoutSec`.
- [ ] Assassinatos: atropelar o alvo marcado paga com `BonusAccident`; matar um civil errado não
      conclui o contrato.
- [ ] Reputação: o 4.º sucesso numa linha mostra o toast de tier II e libera variante T2; `jobs.json`
      guarda a rep e sobrevive a reiniciar o jogo.
- [ ] Barbeiro só aparece com Cobrança ≥ T2.

Casos-limite
- [ ] Explodir o carro com carga ativa falha a entrega e remove os props.
- [ ] Iniciar uma missão (com `missions=false`) cancela o trabalho sem pagar e sem perder rep.
- [ ] Recarregar o mundo com trabalho ativo: nenhum crash; nenhum ator `MafiaJobs*` sobra
      (`GetAllActorsWithTag` = 0 depois da varredura).
- [ ] Ctrl+R com trabalho ativo limpa e não duplica loop nem binds.

Experienciais (playtest)
- [ ] Uma sessão de 20 min mistura pelo menos duas linhas sem o jogador sentir que "só dirige".
- [ ] A escolha honesto × traição na Cobrança é percebida como dilema (perguntar ao testador).
- [ ] Rendimento medido por linha fica a ±30% da tabela de alvo.

Regressão
- [ ] H continua chamando a gangue (MafiaAllies); B continua sendo suborno.
- [ ] Desmanche do Pasquali segue vendendo pelo E com o contato de Entregas no mesmo pátio
      (prompts não se sobrepõem: o desmanche exige carro a ≤ 14 m; o contato, jogador a pé ≤ 3 m
      do NPC e sem carro vazio perto, ou prompts em teclas de contexto distintas: decidir).

## Systems Index

Sem `design/gdd/systems-index.md` (workflow minimal). Registrar em `notes/ROADMAP.md`, Fase 3,
como substituto do item 1 (trabalhos de motorista) e parte do 2 (cargas). Abrir `notes/jobs.md` ao
implementar, no padrão das outras notas.

## Contrato entre mods (Fatia A, 2026-11-28)

Fixado pelo coordenador antes da implementação paralela. Quem implementa um lado não muda o
formato sem combinar.

| Dono | API | Formato |
|---|---|---|
| MafiaTraffic | `_G.MafiaTraffic.GetRoadSamples()` | devolve uma **cópia** (array de `{X=,Y=,Z=}` em cm, números puros, sem UObject); `{}` se ainda não há amostras |
| MafiaTraffic | táxis raros no tráfego | `[traffic] taxi_chance` (padrão 0.03 por carro gerado), spawn de `BP_ShubertSixTaxi_C` por `World:SpawnActor` (ver `notes/garage.md:66-70`), com motorista NPC como os outros carros do tráfego; tag `MafiaTrafficTaxi` |
| MafiaUI | `_G.MafiaUI.SetObjective(ownerId, title, subtitle)` / `_G.MafiaUI.ClearObjective(ownerId)` | escreve no MissionHUD nativo; `ownerId` string; o último dono que escreveu ganha; `ClearObjective` só limpa se o dono for o atual; devolve true/false |
| MafiaPolice | crimes novos em `CONFIG.Crimes` | `contraband_seen` (só conta se um policial vê; peso de nível I→II) e `harboring_fugitive` (nível I); disparados por `_G.MFR.emit(kind, {location={X,Y,Z}, byPlayer=true})` |
| MafiaPolice | `contraband_tip` (adicionado na revisão) | denúncia anônima de contrabando sorteada pelo MafiaJobs (`ContrabandTipChance`); sempre conta, leva ao nível I. Sem ela o contrabando não tinha risco no nível 0, porque os policiais do mod só existem com procurado > 0 |
| MafiaPolice | eventos emitidos | `crime_reported {kind, level, witness=bool, anonymous=bool}` quando uma denúncia amadurece; `player_seen_by_police {level}` quando um policial passa a ver o jogador (no máximo 1 por 5 s) |
| MafiaCivilianCombat | tag `MFR_Scripted` no ator | o MCC **continua emitindo** `civilian_threatened` e `civilian_killed` para esse ator, mas **não aplica** a própria reação (pânico, fuga sorteada, encolher-se); o dono do ator decide |
| MafiaMapMarkers | marcadores fixos de trabalho | lidos de `[jobs_markers]` no config.ini (`taxi_stand=X,Y,Z`, `contact_deliveries=X,Y,Z`, …), com nome/descrição bilíngues; ausência de coordenada = sem marcador |
| MafiaJobs | eventos emitidos | `job_started {line, variant}`, `job_completed {line, variant, pay}`, `job_failed {line, reason}`, `taxi_shift {active=bool}` |

Detecção do táxi pelo MafiaJobs: classe do veículo do jogador com nome `BP_ShubertSixTaxi_C`
(comparar o nome da classe, não guardar o objeto).

## Destino nativo (2026-11-30)

Pedido do usuário: o táxi tinha só o texto do objetivo; a escolta do MafiaEvents já tinha o
marcador 3D com distância e a rota do GPS. Agora entregas e táxi chamam `MafiaUI.SetDestination`
(dono `MafiaJobs`, `CONFIG.NativeDestination`) no alvo de cada etapa:

| Etapa | Alvo |
|---|---|
| Entrega: carregar / carro errado | pátio do Pasquale (contato) |
| Entrega: dirigindo | destino |
| Entrega: fora do carro | carro da carga |
| Táxi: procurando / intervalo / sem corridas / embarcando | nenhum |
| Táxi: pegar passageiro | posição do passageiro |
| Táxi: levando | destino da corrida |

`clearObjective` tira o destino; `forgetAll` e o primeiro tick depois de uma recarga tiram um
destino órfão do dono `MafiaJobs`. O mesmo ponto vai para o mapa de pausa por `MafiaJobs.Shops()`
(id `mafiajobs_target`, título/subtítulo = objetivo atual), lido pelo MafiaMapMarkers como os
eventos. MafiaEvents (todas as variantes) já usava `ev.mapLoc`; não há outro minigame com objetivo.
