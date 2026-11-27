# MafiaFreeRide — mods de gameplay para *Mafia: The Old Country*

[Read in English](README.md)

Mods Lua para o [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) que deixam o Free Ride mais vivo e
mais perigoso: roubar carros, assaltar civis, fugir da polícia, vender carro roubado, repintar, e ver
a cidade reagir. Tudo liga e desliga num menu dentro do jogo (F12).

> **Em desenvolvimento.** Feito e testado na build Steam **24975580** (UE 5.4). Um update do jogo
> pode impedir o UE4SS de iniciar até as assinaturas deste repositório serem refeitas.

## Instalação

1. **Instale o UE4SS** (build experimental; testado com v4.0.0-dev) em
   `Mafia The Old Country\MafiaTheOldCountry\Binaries\Win64\`: o `dwmapi.dll` e a pasta `ue4ss\`
   ficam ao lado do executável do jogo.
2. **Baixe `MafiaFreeRide-<versão>.zip`** em [Releases](../../releases) e extraia na pasta do jogo
   (`...\steamapps\common\Mafia The Old Country\`), substituindo quando perguntar. O zip traz o mod e
   as assinaturas do UE4SS para esta build. Sem elas o UE4SS não funciona neste jogo, que é
   compilado com Clang (`PS scan timed out`).
3. Entre no Free Ride e aperte **F12**.

As opções ficam em `ue4ss\Mods\MafiaFreeRide\config.ini`, que pode ser editado com o jogo fechado.

**Desinstalar:** apague `ue4ss\Mods\MafiaFreeRide\`. Para jogar sem UE4SS, use `--disable-ue4ss` nas
opções de inicialização da Steam ou remova o `dwmapi.dll`.

## Teclas

| Tecla | Ação |
|---|---|
| **F12** | Abre e fecha o menu de mods (setas navegam, Enter ou esquerda/direita trocam, Esc fecha) |
| **E** | Olhando para um carro: rouba. Perto de um corpo: saqueia. No Pasquali: vende o carro |
| **B** | Suborna a polícia |
| **G** | Abre a oficina de carroceria (a pé, na loja) |

A lista completa de módulos, a estrutura do repositório e como gerar um release estão no
[README em inglês](README.md). O fluxo de desenvolvimento está em [DEVELOPMENT.md](DEVELOPMENT.md).

## Licença

[MIT](LICENSE). Projeto sem vínculo com os donos de *Mafia: The Old Country* e sem arquivos do jogo.
