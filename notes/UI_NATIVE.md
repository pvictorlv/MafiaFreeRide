# UI nativa dos mods (pedido do usuário, 2026-11-26)

Feedback: "o HUD está muito grosseiro, precisa deixar tudo no padrão do jogo pra parecer ferramentas
nativas. Não tem por que ficar aparecendo menu. Já falei isso."

## Princípio

Nada de painel de texto grande, lista de opções em tela cheia, fonte padrão do Slate ou toast com
aparência de debug. O que aparecer na tela deve parecer do jogo: mesma fonte, mesmas cores, mesmo
espaçamento, mesmos ícones/botões, prompts nativos onde possível.

## Inventário do que temos hoje (a refazer)

| Onde | Hoje | Meta |
|---|---|---|
| MafiaMenu F12 | widget próprio, fonte/estilo padrão | estilo do jogo (fonte, cores, painel, botões) |
| MafiaEconomy desmanche | painel grande `OpenPanel` + marcador/dica em texto | sem painel: E vende direto ou confirmação nativa; guia pelo ícone do mapa |
| MafiaEconomy HUD | `$ Concessionária` / `+ oficina` / `? receptador` em TextBlock | remover; usar ícone nativo no mapa/HUD |
| MafiaPolice procurado | HUD próprio em TextBlock | estilo nativo (fonte/cores/ícones) |
| MafiaCivilianCombat saque | toast "+N Dinari" | toast no estilo do jogo |
| MafiaMapMarkers | ícones no mapa | usar o data model/ícone nativo (em andamento) |
| MafiaBodyshop | a definir | usar a tela de garagem nativa (em andamento) |

## Ativos nativos úteis (verificar ao vivo)

- `BP_InteractionPromptsHUDPresenter` (`/Game/Nero/NeroUI/Presenters/GameUI/`) — prompts de
  interação nativos (E, segurar, etc.).
- `BP_ConfirmDialogPresenter` (`/Game/Nero/NeroUI/Presenters/SharedUI/`) e
  `/Game/Nero/NeroUI/Xaml/ConfirmDialogWindow` — diálogo de confirmação nativo.
- `BP_ObjectiveMarkerPresenter` e `UObjectiveMarkerData` — marcador de objetivo na tela.
- `WBP_CounterAttackPrompt` (`/Game/Nero/Abilities/Parry/Common/`) — exemplo de prompt nativo.
- Fontes/brushes/cores: ler de um TextBlock/Border de um WBP nativo já carregado (não montar
  `FSlateFontInfo`/`FSlateColor`/brush à mão; copiar o objeto do jogo), como já é feito com os
  widgets de HUD do MafiaPolice.
- Mensageria de UI: `UH13GameplayMessageSubsystem`/mensagens `NeroUI` (o agente do mapa está
  mapeando `FNeroUIMapIconMessageData` e o `SendIconMessage` do FastTravelManager).

## Caminho recomendado

1. Criar um módulo `MafiaUI` (ou helper dentro do MafiaMenu) que:
   - pega fonte/cores/brush de um widget nativo carregado (ex.: um TextBlock do pause menu);
   - expõe `StyleText(tb, kind)` e `StylePanel(border/canvas)` com os tokens do jogo;
   - expõe `Prompt(text)` e `Toast(text)` no estilo nativo, curtos e discretos.
2. Economia: no desmanche, E com carro perto vende direto; se precisar confirmar, usar o diálogo
   nativo (ou um prompt de uma linha no estilo do jogo). Remover painel/marcador/dica customizados.
3. Polícia/saque: aplicar o estilo nativo nos HUDs/toasts existentes; nada de fonte padrão.
4. F12: aplicar o estilo nativo no menu (fonte, cores, fundo, seleção); se der, usar assets do pause
   menu nativo.
5. Marcadores: o módulo do mapa usa os ícones nativos; o HUD pode usar o presenter de objetivo
   nativo, ou simplesmente não ter marcador de HUD.

## Regras

- Sem tocar em missão/save/progressão.
- Sem `FSlateFontInfo`/`FSlateColor`/brush montados à mão; copiar do jogo.
- Comandos leves; validar todo UObject; sem structs de trace montadas à mão.
- Teste visual é do usuário (a janela do jogo pode não estar visível para o agente); validar por
  leitura da hierarquia do widget (fontes/cores aplicadas, visibilidade) e deixar passos manuais.
