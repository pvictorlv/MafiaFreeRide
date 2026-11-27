# Fase 2: Economia funcional (especificação do coordenador, 2026-11-26 21:30)

> **Histórico.** Esta especificação descreve a fase 2 original (garagem persistente + compra de
> veículos). Em 2026-11-26 o usuário removeu as duas partes: a garagem persistente (o jogo já tem a
> do Enzo) e a compra de carros (o jogo já vende na loja do Pasquali). O estado atual do MafiaEconomy
> está em `notes/economy.md`.

Pedido do usuário: garagem persistente + compra de veículos + venda de veículo clandestino, podendo:
guardar carros roubados ou comprados; selecionar veículos livremente; reparar e abastecer; customizar
carros; salvar veículos no mundo (com limite). "A ideia é caminharmos para uma economia funcional."

Leia antes `notes/AGENT_BRIEF.md` (regras de crash, canais, trava do jogador, menu F12, barramento) e as
notas dos mods existentes (`traffic.md`, `car-theft.md`, `vehicle-damage.md`, `police.md`,
`civilian-combat.md`). Dois agentes trabalham em paralelo; esta interface é o contrato entre eles.

## Princípios

- **Nunca tocar nos saves do jogo.** Persistência própria em arquivo do mod:
  `...\ue4ss\Mods\MafiaFreeRide\economy\*.json` (ou formato que o agente A definir; gravação atômica
  tmp + rename; versão de schema no arquivo; tolerante a arquivo corrompido = backup + recomeça).
- Dinheiro = **Dinari do jogo** (`BPFL_Economy`: `AddDinari` já usado pelo saque; descubra ler saldo e
  debitar). Nada de moeda própria.
- Usar sistemas nativos sempre que existirem: spawners `BP_Spawner_Vehicle_<Modelo>_C`, saúde/dano do
  veículo (`vehicle-damage.md`), entrada nativa, o "lockup" do Free Ride (`IsFreerideLockupUnlocked` em
  `BPFL_FreerideJob`), catálogo de carros (Carcyclopedia), pintura/variantes do veículo se houver.
- Tudo seguro para recarga, no menu F12 (`_G.MFR.registerModule`) e sem teclas novas além de E
  (interação contextual). Missões: desligado por padrão.

## Módulo A: MafiaGarage (núcleo de veículos, garagem e persistência no mundo)

Fonte: `mods/lua/MafiaGarage/Scripts/main.lua`. Expõe `_G.MafiaGarage`:

- `Describe(vehicle) -> record` — estado serializável de um veículo: `model` (caminho da classe do
  spawner/veículo), aparência (cor/pintura/variante/rodas, o que o jogo tiver), `health`, `engineHealth`,
  `fuel` (se o jogo tiver combustível; senão o mod mantém um valor próprio), `origin = "stolen"|"bought"`,
  `id` (único), `name` (nome amigável do modelo).
- `Spawn(record, location, rotation) -> vehicle` — recria o veículo com o mesmo estado (assíncrono ok;
  callback ou polling documentado), marcado com tag `MafiaGarageVehicle` e o `id`.
- `Store(vehicle) -> id|nil, err` — guarda na garagem (remove do mundo) se o jogador estiver numa garagem.
- `List() -> {record...}`, `Retrieve(id, location?) -> vehicle` — retira da garagem.
- `Own(vehicle, origin)` — marca como do jogador (roubado ao assumir pelo MafiaCarTheft via evento
  `car_stolen`, comprado pela loja).
- `GetPlayerVehicle()` — o carro atual/último do jogador.
- Eventos no barramento: `vehicle_stored`, `vehicle_retrieved`, `vehicle_owned {vehicle, record}`.

Requisitos do usuário cobertos pelo A:
1. **Garagem persistente**: um ou mais pontos de garagem (comece pelo lockup do Free Ride, se der; senão
   um ponto fixo documentado em San Celeste). Perto da garagem, E abre um painel com os carros guardados;
   selecionar retira e entrega pronto para dirigir. Capacidade configurável.
2. **Selecionar veículos livremente**: qualquer carro guardado pode ser retirado a qualquer momento.
3. **Salvar veículos no mundo com limite**: carros do jogador deixados na rua persistem entre sessões
   (posição, estado), até N (padrão 5, no menu); acima do limite, o mais antigo vai para a garagem
   (ou é rebocado), nunca some sem registro. Recriados ao carregar o Free Ride, sem duplicar.
4. Integração: carros roubados viram "do jogador" ao serem assumidos; o tráfego/polícia não devem
   remover carros com a tag `MafiaGarageVehicle`.

## Módulo B: MafiaEconomy (lojas: compra, venda clandestina, reparo/abastecimento, customização)

Fonte: `mods/lua/MafiaEconomy/Scripts/main.lua`. Usa `_G.MafiaGarage` (resolvido na hora; se ausente, o
módulo degrada sem falhar). Expõe `_G.MafiaEconomy` com `GetMoney()`, `AddMoney(n)`, `TrySpend(n)`.

1. **Compra de veículos**: concessionária (ponto no mapa) com catálogo dos modelos disponíveis no jogo
   (preço por modelo/classe; documente a tabela), o carro comprado nasce na frente da loja e é `Own(...,
   "bought")`. Débito em Dinari.
2. **Venda de veículo clandestino**: receptador/desmanche (ponto escondido) que compra carros roubados:
   preço por modelo × estado (saúde), com penalidade se procurado (integração com `_G.MafiaPolice`:
   nível > 0 = recusa ou preço menor; venda pode chamar atenção). Carro vendido some (desmanchado).
   Comprados também podem ser vendidos (preço menor).
3. **Reparar e abastecer**: oficina/posto (ponto no mapa ou a própria garagem): restaura saúde/motor
   (desfaz fumaça/fogo) e combustível, com custo proporcional.
4. **Customização**: o que o jogo permitir (cor/pintura, variantes, rodas, placas…); custo por item;
   persistido no `record` via MafiaGarage.
5. Painéis: reutilize a técnica de widget do menu F12 (`mods/lua/MafiaMenu`) para uma UI de loja
   (lista, preço, saldo, confirmar). Pontos de loja com marcador visível se possível (objetivo/marker
   do jogo, `BPFL_FreerideChallengeUtility.MakeFreerideObjectiveMarker`) ou documentados.

## Coordenação

- Canais exclusivos: **y** = MafiaGarage, **w** = MafiaEconomy (estado real MafiaFreeRide). Trava do
  jogador obrigatória para mover/teleportar.
- O coordenador adiciona os módulos ao build (`garage`, `economy`) quando pedirem; até lá testem por
  `dofile` do fonte pelo seu canal.
- Mudanças em mods de outros donos (tráfego, roubo, polícia): peçam ao coordenador.
