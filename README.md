# Zones Plotter — Reaction Mapping para MT5

> Indicador de zonas de Acumulação e Distribuição (S/R institucional) para MetaTrader 5, com **mapeamento visual de reações** — cada toque na zona vira uma seta + cauda colorida mostrando a magnitude da rejeição em ATR, com força dinâmica que escala via histórico de holds vs breaks.

[![Language: MQL5](https://img.shields.io/badge/Language-MQL5-blue)]()
[![Platform: MT5](https://img.shields.io/badge/Platform-MetaTrader%205-green)]()
[![Version](https://img.shields.io/badge/Version-4.0-orange)]()
[![Concept](https://img.shields.io/badge/concept-Reaction%20Mapping-purple)]()
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow)](LICENSE)

---

## Sobre

**ZonesPlotter v4.0** é a evolução final da minha abordagem de zonas Smart Money para MT5. O motor detecta zonas de Acumulação (suporte) e Distribuição (resistência) usando swing pivots com volume institucional alto (>1.3× média de 10 barras), classificadas em 4 forças (`LENDARIA`, `EXTREMA`, `FORTE`, `MODERADA`).

A grande diferença vs versões anteriores: cada **reação** do preço ao tocar na zona é visualmente registrada — você vê com clareza **quantas vezes a zona segurou**, **com que força** e **quão recente** foi o último teste. Zonas que seguram repetidamente ficam mais escuras; zonas novas e fracas ficam pastel.

---

## Capturas de tela

![ZonesPlotter v4.0 plotado em USDJPY Daily — zonas ACUM/DIST como retângulos, setas de reação e painel de status com hold-rate 100%](chart-overview.png)

_ZonesPlotter rodando em USDJPY Daily. Painel superior mostra status em tempo real: 4 zonas ACUM ativas (suporte), 1 DIST (resistência), 21 reações registradas, **hold rate de 100% (21/21)**, força média 43.3, último teste há 77998 segundos. As zonas verdes são bandas de Acumulação (suporte forte) onde múltiplas reações de alta foram detectadas — cada seta verde marca um teste bem-sucedido. A zona vermelha é uma Distribuição (resistência) com 2 testes rejeitados (setas laranja para baixo). As linhas diagonais finas mostram a trajetória das reações do toque até o pico do movimento subsequente._

---

## O que mudou na v4.0 — Reaction Mapping Edition

### 1. Zonas como retângulos, não linhas
Cada zona ocupa uma **banda** de `[centro − ATR·w, centro + ATR·w]` pintada como retângulo semi-transparente. Verde profundo para ACUM (suporte), vermelho profundo para DIST (resistência). Largura configurável via `ZoneWidthAtr`.

### 2. Reações visualizadas — a alma do indicador
Cada vez que o preço **entra** na zona e **sai** com magnitude ≥ `MinReactionAtr · ATR`, o indicador gera:
- **Seta** no ponto de toque (↑ bounce, ↓ rejection)
- **Cauda colorida** do toque até o pico da reação, mostrando a magnitude da rejeição em pixels visuais
- **Etiqueta** com magnitude em pips (ex: "−45p")

### 3. Força dinâmica
$$\text{dyn\_score} = \text{base\_score} + \sum_{i}(\text{reaction.mag\_atr} \cdot \text{decay}_i) + 5 \cdot \text{holds} - 10 \cdot \text{breaks}$$

A cor da zona escala com `dyn_score` — zonas que **seguraram** muitas vezes ficam verde-escuro / vermelho-escuro; zonas novas e fracas ficam pastel.

### 4. Status dinâmico
```
ACTIVE → BREAKING (close 1× além) → INVALIDATED (close N× além)
```
Zonas invalidadas viram cinza e somem após `KeepInvalidatedBars` barras. Holds e breaks são contados separadamente e influenciam a força dinâmica.

### 5. Painel de status
Resumo em tempo real:
- Número de zonas ACUM e DIST ativas
- Quebradas, reações registradas
- **Hold rate** (% de testes que seguraram)
- Força média do conjunto
- Idade do último teste

---

## Robustez de implementação

- **18 validações de input** em `OnInit`
- **Hard cap** `MAX_REACTIONS_PER_ZONE = 40` (defesa contra explosão)
- **Hard cap** `MAX_ZONES = 32`
- **Cleanup atomic** em `OnDeinit` (qualquer reason)
- **Recompute incremental:** cada zona rastreia `last_proc_bar` e só processa barras novas — O(1) amortizado
- **Detecção de break** confirmada por `BreakConfirmBars` consecutivos com close beyond zone — anti-noise de wick
- **Reaction** só registrada quando look-ahead (`ReactionWatchBars`) tiver dados — evita flicker em formação de barra

---

## Estrutura do projeto

```
mt5-zones-plotter/
├── ZonesPlotter.mq5            # Indicador principal (renderização + reaction mapping)
├── include/
│   ├── SmartMoneyCommon.mqh    # Utilities (clean symbol, pip size, JSON, atomic write)
│   └── SMC_Zones.mqh           # Motor de detecção de zonas (port 1:1 do Python)
├── docs/
│   └── images/
│       └── chart-overview.png
├── LICENSE
└── README.md
```

O indicador é dividido em três camadas independentes:

1. **`ZonesPlotter.mq5`** — toda a renderização, reaction tracking e scoring dinâmico
2. **`SMC_Zones.mqh`** — detecção pura de zonas e absorções institucionais (port 1:1 dos algoritmos em Python do meu pipeline de treino)
3. **`SmartMoneyCommon.mqh`** — utilities compartilhados (limpeza de símbolo, cálculo de pip, helpers de JSON)

> O `SmartMoneyCommon.mqh` também contém helpers de I/O que outros indicadores do meu projeto usam para integração com um dashboard externo. **O `ZonesPlotter` em si não usa nada disso** — ele só importa as utilities puras (símbolo, pip, ATR). Para fins de compilar e usar este indicador, os 3 arquivos deste repositório são suficientes e funcionam 100% offline.

---

## Instalação

1. Clone ou baixe este repositório.
2. No MetaTrader 5, abra **Arquivo → Abrir Pasta de Dados**.
3. Copie:
   - `ZonesPlotter.mq5` para `MQL5/Indicators/`
   - `include/SmartMoneyCommon.mqh` e `include/SMC_Zones.mqh` para `MQL5/Include/`
4. Na janela **Navegador** do MT5, clique direito em **Indicadores → Atualizar**.
5. Arraste **ZonesPlotter** para o gráfico desejado.

> **Compilação:** abra `ZonesPlotter.mq5` no MetaEditor (F4 no MT5) e pressione **F7** para compilar. Os includes precisam estar em `MQL5/Include/` antes da compilação.

---

## Parâmetros principais

### Detection
| Parâmetro | Default | Descrição |
|---|---|---|
| `LookbackBars` | 300 | Barras analisadas para detectar zonas |
| `MaxActiveZones` | 16 | Máximo de zonas simultâneas |
| `KeepAllLendarias` | true | Lendárias sempre preservadas (não saem do mapa) |
| `RecomputeEveryBars` | 1 | Recalcular a cada N novas barras |

### Zone Geometry
| Parâmetro | Default | Descrição |
|---|---|---|
| `ZoneWidthAtr` | 0.4 | Largura da banda em ATR (centro ± w) |
| `ZoneExtendRight` | true | Estende retângulo até o futuro |

### Reaction Tracking
| Parâmetro | Default | Descrição |
|---|---|---|
| `ReactionWatchBars` | 12 | Barras para procurar pico após exit |
| `MinReactionAtr` | 0.5 | ATR mínimo para contar reação |
| `BreakConfirmAtr` | 0.8 | Close além da zona para confirmar break |
| `BreakConfirmBars` | 2 | Barras consecutivas para confirmar break |

### Filters
| Parâmetro | Default | Descrição |
|---|---|---|
| `ShowSupport` | true | Mostrar zonas ACUM (suporte) |
| `ShowResistance` | true | Mostrar zonas DIST (resistência) |
| `ShowBroken` | false | Mostrar zonas invalidadas |
| `MinReactionsToShow` | 0 | Filtra zonas sem reações |
| `KeepInvalidatedBars` | 30 | Barras para manter zona quebrada visível |

### Visual
| Parâmetro | Default | Descrição |
|---|---|---|
| `ShowZoneRect` | true | Retângulo semi-transparente da zona |
| `ShowZoneLine` | true | Linha central |

---

## Como interpretar

### Zonas verdes (ACUM)
- Suportes detectados em pivots de fundo com volume institucional
- Quanto mais escura, mais vezes seguraram (mais holds históricos)
- Setas verdes ↑ marcam testes bem-sucedidos
- Cauda verde mostra a magnitude do bounce a partir da zona

### Zonas vermelhas (DIST)
- Resistências detectadas em pivots de topo com volume institucional
- Quanto mais escura, mais vezes rejeitaram
- Setas vermelhas/laranja ↓ marcam rejeições
- Cauda colorida mostra magnitude da queda a partir da zona

### Hold rate (no painel)
- Métrica composta: `holds / (holds + breaks)`
- 100% (como no print) significa que **todas as zonas que estão ativas** seguraram em todos os testes
- Caiu pra <70%? Provavelmente o regime mudou e zonas antigas estão sendo invalidadas — refazer leitura

---

## Aviso

Este indicador foi desenvolvido para fins **educacionais e de estudo**. Não constitui recomendação de investimento e não garante resultados financeiros. Operações no mercado financeiro envolvem risco de perda. Use em conta demo antes de qualquer aplicação em conta real.

---

## Licença

Distribuído sob a [Licença MIT](LICENSE).

---

## Autor

**Hugo Pereira de Sousa**

Estudante de Ciência de Dados e Inteligência Artificial — IESB (Brasília-DF). Foco em análise de dados, IA aplicada e indicadores quantitativos para mercado financeiro.

- LinkedIn: [hugo-sousa-901b2b342](https://www.linkedin.com/in/hugo-sousa-901b2b342)
- GitHub: [@hugopsousa-dev](https://github.com/hugopsousa-dev)
