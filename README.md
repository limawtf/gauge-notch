<div align="center">

<img src="docs/assets/banner.png" alt="Gauge" width="820">

**Seu uso de Claude, Grok, Codex e Antigravity, vivo no notch do Mac.**

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-5.10-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF)
![Sem Electron](https://img.shields.io/badge/nativo-~1.9MB-34d399)
![Status](https://img.shields.io/badge/status-em%20uso%20diario-brightgreen)

</div>

---

O **Gauge** transforma o notch, aquele entalhe inútil no topo do seu MacBook, num painel de controle das IAs que você usa. Não abre janela, não polui o Dock, não consome token. Você passa o mouse na região do notch e um painel desce, estilo Dynamic Island, mostrando exatamente quanto resta do limite. Tira o mouse e ele some.

<div align="center">

<img src="docs/assets/demo.gif" alt="Tour do Gauge" width="320">

</div>

## Por que Gauge

- 🎯 **Medidores ao vivo.** Limite de sessão (5h) e semanal como barra de bateria, coloridos por estado (verde, amarelo, vermelho). No plano Max, ainda separa Opus e Sonnet.
- 🤖 **Multi-IA.** Claude, Grok, Codex e Antigravity no mesmo painel, com seletor de provider e coleta independente.
- 🪪 **Logos reais.** Ícones oficiais de Claude, Grok, Codex e Antigravity via [Lobe Icons](https://github.com/lobehub/lobe-icons), incluídos localmente sob licença MIT.
- 🪧 **Vive no notch.** Parado, é invisível: notch normal. No hover, o painel desce. Zero ícone ocupando a menu bar.
- 👁️ **Faixa sempre-visível (opcional).** Uma tira compacta colada no notch mostra o ícone e o pior percentual de cada IA com consumo acima de 0%. Providers zerados, offline ou sem token somem em vez de exibir número errado.
- 💸 **Página Consumo.** Gasto de Hoje, Mês e Total, mais as sessões do Claude Code **rodando agora**: contexto, custo, burn rate e os subagents de cada uma.
- 🔔 **Aviso de teto.** Peek automático quando o pior medidor passa de 90%. Você vê antes de bater a parede.
- 🔢 **Números exatos, não estimativa.** Lê o endpoint oficial `oauth/usage`, o mesmo que a Anthropic usa, que **não consome tokens**.
- 🔒 **Privado por design.** Credenciais existentes são lidas localmente e usadas somente nos endpoints oficiais de cada provider. Sem telemetria e sem servidor no meio.
- ⚡ **Nativo e leve.** SwiftUI puro, binário de ~1.9 MB. Nada de Electron.

## Telas

<div align="center">

| Uso (limites) | Uso no plano Max | Consumo (sessões ativas) |
|:---:|:---:|:---:|
| <img src="docs/assets/uso.png" width="260"> | <img src="docs/assets/uso-opus.png" width="260"> | <img src="docs/assets/consumo.png" width="260"> |
| 5h + semanal, color-coded | Opus e Sonnet separados | gasto + subagents + burn |

<br>

<img src="docs/assets/notch-compact.png" alt="Faixa compacta no notch" width="300">

_A faixa compacta: o pior % colado no notch, ou um dot cinza quando o dado não é confiável._

</div>

## Como funciona

1. **Token.** Lê o OAuth do Keychain (service `Claude Code-credentials`) via `/usr/bin/security`, o mesmo item que o Claude Code já usa. Nenhum token é gasto.
2. **Limites.** `GET /api/oauth/usage` (header `anthropic-beta: oauth-2025-04-20`) alimenta os medidores. `GET /api/oauth/profile` resolve o tier (Max 5x / 20x).
3. **Sessões ativas.** A página Consumo lê `claude agents --json` (fonte oficial das sessões interativas) e enriquece cada uma com um scan incremental dos `.jsonl` do Claude Code (contexto, tokens, modelo) e o custo via `ccusage`.
4. **Codex.** Consulta `codex app-server` em sandbox `read-only`/`untrusted`; não lê nem altera `~/.codex/auth.json`.
5. **Antigravity.** Lê a sessão do Antigravity CLI no Keychain e consulta as quotas oficiais do Cloud Code mesmo com o IDE fechado, enquanto o token do CLI estiver válido (o `agy` renova sozinho quando roda). O language server local continua como fallback. Uma lista longa de modelos (20+) entra colapsada com **Ver mais**, pra o rodapé do painel continuar clicável.
6. **Grok.** Lê `~/.grok/auth.json` (login do Grok CLI) e consulta `cli-chat-proxy.grok.com/v1/billing?format=credits` — o mesmo endpoint do Grok CLI / [ClaudeBar](https://github.com/tddworks/ClaudeBar): janela semanal + limites por produto (Build / Imagine / Voice). Sem `format=credits` a API só devolve cota em dólar (SuperGrok chega zerada).

Tudo local, tudo sob demanda. O painel só faz trabalho quando está aberto.

## Privacidade e segurança

- As conexões de usage são restritas a `api.anthropic.com`, `cloudcode-pa.googleapis.com`, `cli-chat-proxy.grok.com`, `api.kimi.com` (ou o `base_url` do kimi-code) e ao language server do Antigravity em `127.0.0.1`; updates continuam consultando o GitHub.
- Os subprocessos são `security` (Keychain), `claude` (sessões), `ccusage` (custo), `codex app-server` em modo read-only e `pgrep`/`lsof` para localizar somente o language server local do Antigravity.
- O Gauge só lê os tokens dos CLIs (Codex, Grok, Kimi, Antigravity): nunca grava, imprime nem renova. Renovar por fora queimaria o login do próprio CLI. Token vencido aparece como desatualizado até o CLI renovar.
- O endpoint de uso é de metadados: os números são exatos e **não descontam** da sua cota.
- Nada é enviado pra lugar nenhum. Sem analytics, sem crash reporter, sem telemetria.

## Instalação

Baixe o `.dmg` pronto na aba **[Releases](https://github.com/limawtf/gauge-notch/releases)** (arraste pra Applications). Depois de instalado, o app se atualiza sozinho: aviso discreto no menu da engrenagem, 1 clique.

Ou compile do código. Requisitos: **macOS 13+** e o toolchain do Swift (Xcode ou Command Line Tools). Opcional: `ccusage` global (`npm i -g ccusage`) pra ligar a seção de gasto em dólar.

```bash
git clone https://github.com/limawtf/gauge-notch.git
cd gauge-notch

bash scripts/make-icon.sh     # gera Resources/AppIcon.icns
bash scripts/make-app.sh      # build release + empacota Gauge.app

cp -R Gauge.app /Applications/
open /Applications/Gauge.app
```

Na primeira execução o macOS pede permissão de Keychain (**Sempre Permitir**) pro `security` ler o token. Precisa estar logado no Claude Code, senão não há token pra ler.

## Configuração

No rodapé do painel, o menu de engrenagem tem:

- **Avisar em uso alto**: liga o peek automático em ≥ 90%.
- **Mostrar uso no notch**: liga/desliga a faixa compacta sempre-visível.
- **IAs monitoradas**: liga/desliga Grok, Codex e Antigravity; Claude permanece como provider principal.
- **Abrir no login**: registra o app pra subir junto com o sistema (via `SMAppService`).

## Desenvolvimento

```bash
swift build                   # debug
swift test                    # testes unitarios (Swift Testing)
```

O app roda 100% verificável **sem tela**, via um renderizador headless que exporta a UI pra PNG (`ImageRenderer`, in-process):

```bash
# renderiza qualquer estado do painel num PNG, sem abrir janela
swift run ClaudeNotch --snapshot out.png \
  --state ok|opus|agents|compact --appearance dark|light

# tabela de decisão do scanner de sessões (por que apareceu/sumiu X)
.build/debug/ClaudeNotch --debug-agents
```

Os assets deste README (banner, gif, screenshots) são todos gerados por script, sem ferramenta externa: `scripts/make-icon.sh`, `scripts/make-readme-assets.swift`.

## Stack

- **SwiftUI** + **AppKit** (agente `LSUIElement`, sem Dock)
- [**DynamicNotchKit**](https://github.com/MrKai77/DynamicNotchKit) `1.1.0` pro efeito de painel no notch
- **SwiftPM** executável, empacotado num `.app` ad-hoc por `scripts/make-app.sh`
- Sem dependências de runtime além do sistema

## Estrutura

```
Sources/ClaudeNotch/
  App/     boot, settings, snapshot headless, alert peek
  Data/    Keychain, API oauth/usage, cache, scanner de sessões, ccusage
  Notch/   controller do notch, hotzone de hover, geometria da tela
  UI/      PanelView, medidores, página Consumo, tema
scripts/   make-app.sh, make-icon.sh, icon-gen.swift, make-readme-assets.swift
docs/      assets do README (screenshots, banner, gif)
```

---

<div align="center">

Feito pra quem vive dentro do Claude Code e cansou de bater no limite sem aviso.

</div>
