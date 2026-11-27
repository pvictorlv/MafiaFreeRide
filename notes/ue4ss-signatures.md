# UE4SS neste jogo: por que não funcionava e como foi resolvido

Build Steam 24975580 (2026-11-26), UE 5.4, Denuvo, compilado com **Clang**.
Os AOBs embutidos no UE4SS são feitos para código MSVC, por isso o scan falhava
(`Fatal Error: PS scan timed out`). O `FName::ToString` que o UE4SS "achava" sozinho
(`0x14079AB70`) também estava errado.

## Arquivos

Fonte versionada em `ue4ss-config/`; copiar para `Binaries\Win64\ue4ss\`.

| Arquivo | Alvo | Endereço | Como foi achado |
|---|---|---|---|
| `GUObjectArray.lua` | `GUObjectArray` | `0x14B03F1F0` | Varredura de `.data1` pelo layout de `FChunkedFixedUObjectArray` (Num/Max/Chunks coerentes); assinatura num `lea rcx, GUObjectArray` |
| `FName_ToString.lua` | `FString FName::ToString() const` | `0x1431FE000` | Chamado por `execConv_NameToString` (UFunction `KismetStringLibrary.Conv_NameToString`, `Func` em `+0xD8`) |
| `FName_Constructor.lua` | `FName(const WIDECHAR*, EFindName)` | `0x143230AF0` | Um dos 2 candidatos do patternsleuth; é o que lê a string em words. Verificado pelo UE4SS em runtime |
| `StaticConstructObject.lua` | `StaticConstructObject_Internal` | `0x143346A40` | Chamado por `execSpawnObject`; corpo bate com o fonte (lê Params, testa `CLASS_Native\|CLASS_Intrinsic`, chama `StaticAllocateObject`) |
| `GMalloc.lua` | `GMalloc` | `0x14AF46038` | Patternsleuth achava certo; assinatura própria por robustez |
| `GameEngineTick.lua` | `UGameEngine::Tick` | `0x143816D00` | vtable[95] de `GameEngine`; o slot 95 do `Engine` é o stub PURE_VIRTUAL que referencia `"UEngine::Tick"`. Exigido para validar o FName ctor |
| `GNatives.lua` | `GNatives` | `0x14B03D750` | `lea rsi` dentro de `ProcessInternal` (`0x144175800`), usado como `GNatives[*Code++]` |
| `GUObjectHashTables.lua` | instância `FUObjectHashTables` (não o `Get()`) | `0x14B03EF80` | `lea rsi, [tabelas]` + `EnterCriticalSection` em `ShrinkUObjectHashTables` (`0x1441F2320`, ponteiro do console command `"ShrinkUObjectHashTables"`). Ver seção abaixo |
| `MemberVariableLayout.ini` | `FUObjectItem` | 20 bytes | Item compactado (Object, Flags, ClusterRootIndex, SerialNumber, sem padding); o padrão da 5.4 é 24 |

Outras estruturas da engine conferidas e padrão da 5.4: `UObjectBase` (Class `+0x10`, Name `+0x18`,
Outer `+0x20`), `UFunction::Func` `+0xD8`, `FNamePool` em `0x14AF52540` (entrada: header u16 =
`Len << 6 | ProbeHash << 1 | bIsWide`).

## Pendências

- `ProcessLocalScriptFunction` não encontrado: só afeta eventos customizados chamados de Blueprint
  para Lua (`RegisterCustomEvent`). Lua, hooks e BPModLoader funcionam.
- `ConsoleManager`: opcional, não encontrado.

## FUObjectHashTables (2026-11-26)

Sem ela, o `StaticFindObject` do UE4SS varre o GUObjectArray inteiro e pode tocar objetos em destruição.
Esse foi o crash das 19:56 (`GetOutermost` em `ForEachUObject`).

- `FUObjectHashTables::Get()` fica em `0x1442B79C0`. Ela só roda a inicialização do static
  thread-safe (`gs:[0x58]`, `_Init_thread_header`) e chama o construtor em `0x144179D50` com
  `rcx = 0x14B03EF80`. **Ela não devolve a instância**: o Clang removeu o retorno, e o caminho rápido
  sai com `eax` = época da guarda. Só 6 chamadores; o resto usa a global direto (72 referências RIP).
  Nenhuma função faz `lea rax, [tabelas]; ret`.
- Por isso a assinatura devolve a **instância**. O `SetupGetAddress` do UE4SS (desmontado com o
  `UE4SS.pdb`) chama `VirtualQuery` no endereço recebido. Se a página for executável, ele guarda o
  endereço como `Get`; se não for, guarda como o próprio singleton, e `FUObjectHashTables::Get()`
  passa a devolvê-lo direto.
- Layout conferido na memória (shipping 5.4, padrão):
  - `+0x00` CriticalSection (0x28);
  - `+0x28` Hash;
  - `+0x78` HashOuter;
  - `+0xC8` ObjectOuterMap;
  - `+0x118` ClassToObjectListMap;
  - `+0x168` ClassToChildListMap;
  - `+0x1B8` ClassToChildListMapVersion;
  - `+0x1C8` PackageToObjectListMap e `+0x218` ObjectToPackageMap, os dois vazios.

  Cada mapa (TSet) ocupa 0x50. Nas amostras de 400 chaves de ClassToObjectListMap,
  ClassToChildListMap e ObjectOuterMap, todas são UObjects vivos. ObjectOuterMap e HashOuter têm
  contagens compatíveis com os cerca de 360 mil objetos.
- AOB (único em todo o código): `56 48 83 EC 20 E8 ?? ?? ?? ?? 80 3D ?? ?? ?? ?? 00 75 24 48 8D 35 ?? ?? ?? ?? 48 89 F1 FF 15`.
  O alvo é `Match + 0x1A + int32(Match + 0x16)`.
- Para conferir no `UE4SS.log`: `GUObjectHashTables_Get address: ... <- Lua Script` seguido de
  `[HashTables] Self test passed`. Se aparecer `Self test failed` ou `Faulted while reading`, o
  layout dos membros não bate: ajuste em `MemberVariableLayout.ini`.

## Depois de um update do jogo

As assinaturas são AOB e costumam sobreviver a patches pequenos. Se o UE4SS voltar a falhar:
1. Abrir o jogo (o UE4SS falha, mas o processo fica de pé).
2. `python scripts/re/find_names.py` acha GNames e GUObjectArray de novo e valida o layout.
3. Repetir as buscas acima com `scripts/re/ue_mem.py` (`find_rip_refs`, `unique_sig`, `call_targets`)
   e `scripts/re/uobjects.py` (`World.find`) e atualizar os `.lua`.
4. A chave AES pode mudar: `python -I scripts/find_aes_key.py`.
