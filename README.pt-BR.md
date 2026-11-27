# MafiaFreeRide — mods de gameplay para *Mafia: The Old Country*

[Read in English](README.md)

Mods Lua para o [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) que deixam o Free Ride mais vivo e
mais perigoso: roubar carros, assaltar civis, fugir da polícia, vender carro roubado, repintar, e ver
a cidade reagir. Tudo liga e desliga num menu dentro do jogo (F12).

> **Em desenvolvimento.** Feito e testado na build Steam **24975580** (UE 5.4). Um update do jogo
> pode impedir o UE4SS de iniciar até as assinaturas deste repositório serem refeitas.

## Instalação

1. Baixe **`MafiaFreeRide-<versão>-full.zip`** em [Releases](../../releases).
2. Na Steam: botão direito no jogo → **Gerenciar** → **Explorar arquivos locais**.
3. Extraia o zip nessa pasta, substituindo quando perguntar.
4. Entre no Free Ride e aperte **F12**.

O zip full já traz o [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) v4.0.0, na mesma build em que o mod
foi testado, e as assinaturas sem as quais ele não funciona neste jogo (compilado com Clang). Se você
já usa UE4SS e não quer perder o seu `UE4SS-settings.ini` e o `mods.txt`, use o **`-mod-only.zip`**.

As opções ficam em `ue4ss\Mods\MafiaFreeRide\config.ini`, que pode ser editado com o jogo fechado.

**Desinstalar:** apague `ue4ss\Mods\MafiaFreeRide\` (só o mod), ou `MafiaTheOldCountry\Binaries\Win64\dwmapi.dll`
e a pasta `ue4ss` ao lado (tudo).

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
