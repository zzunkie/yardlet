# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#requisitos)

[English](../../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | [Deutsch](README.de.md) | [Français](README.fr.md) | Português

> Esta é uma tradução para português do Brasil. Caso algum detalhe fique desatualizado, o [README em inglês](../../README.md) é a fonte principal de referência.

**O app de desktop mais leve para agentes de código.**
O Yardlet é um Agentic Development Environment (ADE) e multiplexador de agentes nativo para macOS que roda as CLIs reais dos agentes que você já usa (Codex, Claude Code, OpenCode, Antigravity CLI e outros) lado a lado em uma única janela de projetos e tarefas. Cada agente mantém o loop, o login e o histórico de sessões que já tem, por padrão sem hooks, sem wrappers em torno dos comandos dos agentes e sem gravar nada nas configurações deles (veja [Desativado por padrão](#desativado-por-padrão)).

```sh
brew install --cask zzunkie/tap/yardlet
```

[Baixar para Mac (Apple Silicon)](https://dl.yardlet.app/readme/arm64) · [Intel (.dmg)](https://dl.yardlet.app/readme/x86_64) · [Site (yardlet.app)](https://yardlet.app/pt-BR/) · [Lançamentos](https://github.com/zzunkie/yardlet/releases/latest)

[![Assistir à demo de 36 s do Yardlet (com áudio)](../images/demo-cover.jpg)](https://yardlet.app/pt-BR/?demo=1)

O Yardlet é escrito em Swift e SwiftUI; não é uma web view. Ele consome 53 MiB de memória em repouso após a primeira abertura e 214 MiB com dez tarefas em streaming ao mesmo tempo, sem contar as CLIs dos próprios agentes (Yardlet 0.11.10 em um MacBook Pro M1 Pro com macOS 15.6, novembro de 2026). Ele não substitui os agentes nem faz proxy das suas contas: apenas inicia a CLI que você já usa, com a conta em que você já fez login.

A maioria de nós acaba montando sua própria bancada de agentes. O Yardlet começou assim, criado para trabalhar diariamente com vários agentes e contas, e é compartilhado para quem ainda não tem a sua.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Uma tarefa do Codex no Yardlet: a conversa, acompanhada ao lado pelas alterações, verificações de pull request, progresso e configurações" src="../images/main-light.png">
</picture>

## O que ele faz

- **Uma janela para todos os agentes.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Pi e outros compartilham a mesma barra lateral, visualização de conversa, editor de mensagens e cartões de aprovação. Os controles ficam no mesmo lugar; as opções e os valores vêm de cada agente.
- **As sessões ficam onde o agente as guarda.** O Codex usa seu `CODEX_HOME` normal e o Claude Code usa seu próprio armazenamento, então uma sessão iniciada no Yardlet pode ser retomada no app ou na CLI original, e vice-versa. O Yardlet mantém apenas seu próprio índice, rascunhos e estado de leitura.
- **Pare quando quiser.** Por padrão, o Yardlet não grava nada na configuração própria dos agentes; ele apenas entrega suas ferramentas ao iniciá-los. Feche ou remova o app, e cada agente, seu login e suas sessões continuam exatamente como estavam, prontos no app ou na CLI original (veja [Desinstalação](#desinstalação)).
- **Várias contas.** Cadastre mais de uma conta por provedor e inicie uma tarefa naquela que ainda tem cota disponível; o Yardlet mostra os limites de sessão e semanais de cada conta, além dos tokens registrados pelas próprias transcrições dos agentes no seu Mac, por dia, modelo, projeto e tarefa (veja [Uso de tokens](../TOKEN_USAGE.md)).
- **Revise o trabalho.** Diffs do último turno, restauração de arquivos e fork, uma aba de pull request com verificações pelo seu próprio `gh`, um terminal e um painel de arquivos ao lado da conversa. A pré-visualização de arquivos locais inclui imagens (incluindo animações), PDFs e vídeos e áudios compatíveis com o macOS. Vídeos e áudios começam pausados e param quando você sai da pré-visualização; vídeos se ajustam ao painel sem ampliação.
- **Conectores para todos os agentes.** Gmail, Google Calendar e Google Drive por meio do servidor MCP integrado do Yardlet no seu Mac, além de GitHub, Slack e dezenas de serviços MCP remotos que conectam com um único login. Um conector configurado uma vez fica disponível para os agentes que você roda e pode ser desativado por tarefa.
- **Navegador integrado.** Um painel Chromium que os agentes controlam por meio de ferramentas de navegador enquanto você acompanha.
- **Simuladores iOS, emuladores Android e dispositivos Android.** Uma aba Simulador no painel lateral exibe ao vivo um simulador do seu próprio Xcode, um emulador do seu próprio Android SDK ou um celular acessível via `adb`, e responde aos seus cliques, gestos no trackpad e teclas sem precisar abrir o Simulator.app nem uma janela de emulador (veja [Simuladores](../SIMULATOR.md)).
- **Agentes pessoais.** Converse com seus ChatGPT dots existentes ao lado das tarefas de programação, com rascunhos salvos e pré-visualização nativa de arquivos. A conta fica no runtime do Codex; nenhum navegador precisa ficar aberto (veja [Agentes pessoais](../PERSONAL_AGENTS.md) para as limitações atuais).
- **Tarefas agendadas** que rodam enquanto o Yardlet está aberto, e ferramentas de sessão que permitem que uma tarefa leia, envie mensagens ou inicie outra.
- **Tarefas de outro Mac.** Pareie o Yardlet em outro Mac uma vez com um link de Configurações › Remoto e depois acompanhe e controle as tarefas daquele Mac em uma janela própria (Arquivo › Conectar ao Mac…), na mesma rede, via Tailscale ou pelo relay com criptografia de ponta a ponta. Logins e sessões permanecem no Mac que os executa.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="Revisando as alterações de uma tarefa: o diff de um arquivo abre em um painel ao lado da conversa" src="../images/review-light.png">
</picture>

## Desativado por padrão

Estas opções vão além do que o Yardlet normalmente deixa intacto; por isso, cada uma fica desativada até que você a ative, e desativá-la desfaz a mudança.

- **Enviar agora em tarefas do Antigravity (experimental)** (Configurações > Geral): uma mensagem enviada enquanto uma tarefa do Antigravity está em andamento chega a ela no próximo passo. Enquanto está ativada, o Yardlet adiciona uma pasta de plugin em `~/.gemini/config/plugins/` que o `agy` lê em todas as conversas, inclusive fora do Yardlet; desativar a opção remove a pasta, o que apenas remover o Yardlet não faz.
- **Manter tarefas rodando com a tampa fechada** (Configurações > Geral): registra um auxiliar que roda como root e mantém o Mac acordado com a tampa fechada enquanto houver tarefas em andamento (veja [Permissões](#permissões)). Desative essa opção antes de remover o Yardlet, pois o macOS mantém o item em segundo plano de um app mesmo depois que ele é apagado.

## Requisitos

- macOS 15 ou posterior, em Apple silicon ou Intel. A versão Intel é recente e tem limitações próprias (veja [Limitações conhecidas](#limitações-conhecidas)).
- Pelo menos uma CLI de agente instalada e autenticada, por exemplo `codex` ou `claude`. O Yardlet usa o login próprio da CLI e nunca o copia de outros apps.
- Windows (Preview): Windows 11 em um PC x64.
- Host Linux (Preview): Linux em x86_64 ou aarch64 com glibc 2.35 ou posterior, libcurl e SQLite. Ainda não tem app de desktop: as tarefas dele são usadas no app do Mac, no app do Windows ou no app do celular.

## Instalação

Baixe a imagem de disco notarizada para [Apple silicon (M1 ou posterior)](https://dl.yardlet.app/readme/arm64) ou para [Mac Intel](https://dl.yardlet.app/readme/x86_64) (versões anteriores e checksums estão em [Releases](https://github.com/zzunkie/yardlet/releases)). Abra a imagem e arraste o Yardlet para Aplicativos. Você também pode instalar com o [Homebrew](https://github.com/zzunkie/homebrew-tap), que escolhe automaticamente a versão certa para o seu Mac:

```sh
brew install --cask zzunkie/tap/yardlet
```

De qualquer forma, o Yardlet passa a se atualizar sozinho depois (veja [Atualizações](#atualizações)).

A branch `main` pode estar à frente do último lançamento, então um recurso descrito neste repositório pode ainda não estar no app que você instalou. **Yardlet > Sobre o Yardlet** mostra a versão instalada, e [Releases](https://github.com/zzunkie/yardlet/releases) lista o que cada versão inclui.

Para compilar a partir do código-fonte, veja [Desenvolvimento](#desenvolvimento).

### Windows (Preview)

Baixe `YardletApp-win-Setup.exe` em [Releases](https://github.com/zzunkie/yardlet/releases/latest). Ele instala o Yardlet para o seu usuário do Windows sem permissões de administrador e o mantém atualizado. O `YardletApp-win-Portable.zip`, na mesma página, dispensa instalação: extraia tudo em uma pasta sua e abra o `Yardlet.exe` que está nela. Ele também se atualiza sozinho. O que o app do Windows faz e como ele difere do Mac está em [docs/WINDOWS_APP.md](../WINDOWS_APP.md).

### Host Linux (Preview)

No Linux, o Yardlet roda sem interface e ainda não tem app de desktop: `yardlet host` executa as CLIs de agentes instaladas em um servidor, uma máquina virtual ou um computador que fica ligado, e você trabalha com as tarefas dele no app do Mac, no app do Windows ou no app do celular. Ele é instalado na sua própria conta, sem root:

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` o mantém rodando como serviço de usuário do systemd, e `yardlet host pair` mostra um QR code e um link para parear um dispositivo. Como atualizar, remover e os outros comandos estão em [docs/LINUX_HOST.md](../LINUX_HOST.md).

### Atualizações

O Yardlet se atualiza com o [Sparkle](https://sparkle-project.org). Uma vez por dia, ele consulta `https://yardlet.app/appcast.xml` (`appcast-x86_64.xml` na versão Intel, que atualiza para a versão Intel). Quando há uma versão mais nova, o download ocorre em segundo plano e a instalação acontece quando o Yardlet é encerrado. **Yardlet > Buscar atualizações…** verifica na hora e oferece **Instalar e reiniciar**. Com tarefas em execução, o Yardlet pergunta se deve esperar que elas terminem (Restart When Tasks Finish), instalar e reiniciar agora (Install and Restart; as tarefas que podem continuar seguem após o reinício) ou cancelar; enquanto isso, o menu Yardlet exibe **Aguardando para atualizar**, e **Cancelar atualização** deixa a atualização para o próximo encerramento. Se você desativar **Configurações > Geral > Buscar atualizações automaticamente**, o Yardlet não fará nenhuma verificação até que você verifique manualmente.

Uma atualização só é instalada se estiver assinada com a chave de lançamento embutida no Yardlet e com o mesmo Developer ID, e o arquivo baixado é verificado contra a chave de lançamento antes de ser aberto. O Sparkle guarda suas configurações nas preferências do Yardlet (chaves que começam com `SU`) e os downloads em `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. Ele não instala item de início de sessão, launch agent nem auxiliar de sistema: seu instalador roda apenas durante a aplicação de uma atualização.

### Desinstalação

Encerre o Yardlet e mova-o para a Lixeira, ou execute `brew uninstall --cask zzunkie/tap/yardlet`. Seus agentes, seus logins e suas sessões não mudam.

Se **Configurações > Geral > Manter tarefas rodando com a tampa fechada** estiver ativada, desative-a primeiro: o macOS mantém o item em segundo plano de um app depois que ele é excluído. Depois disso não resta nada em execução, e você também pode desativar o Yardlet em **Ajustes do Sistema > Geral > Itens de Início e Extensões**. Desative também **Enviar agora em tarefas do Antigravity (experimental)** se estiver ligada, para remover a pasta do plugin em `~/.gemini/config/plugins/`.

Se quiser salvar suas senhas do Yardlet antes, use **Exportar** em **Configurações > Senhas**: um backup criptografado que o Yardlet importa de novo, ou um arquivo CSV para outro gerenciador de senhas (passkeys não são exportadas). Para remover também os dados do próprio Yardlet:

- `~/.yardlet` (lista de tarefas, rascunhos, estado de leitura) e `~/Library/Application Support/Yardlet` (perfis do navegador, atualizações preparadas). `brew uninstall --zap --cask zzunkie/tap/yardlet` remove esses diretórios junto com os caches e preferências do Yardlet.
- `~/Library/Logs/Yardlet`, que guarda o log de travamentos descrito em Privacidade.
- `Yardlet Agents` na sua pasta de cache de usuário (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), a cópia do auxiliar sob o qual os agentes rodam.
- No Acesso às Chaves (Keychain Access), os itens cujo nome começa com `Yardlet` (logins de conectores, acesso remoto do celular, cofre de senhas) e `Chromium Safe Storage`, caso você não use o próprio Chromium.
- As entradas do Yardlet em **Ajustes do Sistema > Privacidade e Segurança**.

## Privacidade

O Yardlet não tem telemetria nem analytics: o app não coleta nem envia dados de uso, e nenhum servidor recebe seu trabalho. Metadados de tarefas, rascunhos e caches de leitura ficam em `~/.yardlet`; as sessões dos agentes permanecem no armazenamento próprio de cada agente.

Se você parear um celular ou outro Mac com o acesso remoto e ele estiver fora da sua rede, as mensagens com criptografia de ponta a ponta passam pelo relay do Yardlet em `relay.yardlet.app`, que não consegue lê-las nem armazena nenhuma ([relay/README.md](../../relay/README.md)). O Mac também tenta o mesmo relay em `yardlet-relay-pages.pages.dev`, que costuma ficar mais próximo, e fica com o que responder primeiro. Logins de conectores ficam salvos no Keychain do macOS, e as chamadas de conectores saem diretamente do seu Mac para o serviço. O que um agente lê por meio de um conector é enviado ao provedor desse agente usando a sua conta nele.

A verificação diária de atualizações pede o appcast a `yardlet.app` com as versões do Yardlet e do Sparkle no user agent e não envia perfil de sistema; as atualizações são baixadas do GitHub Releases. Do lado dos servidores, o Yardlet conta apenas o que já chega até eles, de forma anônima: conexões e envios via relay, logins remotos e Macs registrados, verificações de atualização por versão e arquitetura do Yardlet, e downloads via `dl.yardlet.app` por link e arquitetura. Essas contagens não guardam endereço IP, dispositivo, conta, sala nem mensagem ([relay/README.md](../../relay/README.md#what-is-counted)). O feedback enviado pelo app vai de forma privada por e-mail para a equipe do Yardlet, com o que a janela informa que incluirá (versão do app e tela atual e, em um relatório de problema, versão do macOS, agente e código de erro) e o endereço de resposta, caso você forneça um; o relay apenas encaminha, sem guardar cópia nem registrar endereço IP ([relay/README.md](../../relay/README.md#feedback)).

Quando a thread principal do Yardlet fica ocupada por mais de 250 ms, ele grava o horário e a pilha de chamadas (apenas nomes de funções) em `~/Library/Logs/Yardlet/hangs.log`, com entradas anteriores em `hangs.1.log` até `hangs.4.log`, limitadas a cerca de 20 MB no total e nunca enviadas para lugar nenhum. `defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` desativa esse registro a partir da próxima abertura. Veja a [política de privacidade](https://yardlet.app/privacy.html).

## Permissões

O Yardlet não roda em sandbox. Os agentes que ele inicia rodam como o seu usuário, como fariam em um terminal, sob suas próprias configurações de aprovação e sandbox. O Yardlet usa os acessos abaixo apenas para o recurso indicado, e o macOS pede sua confirmação na primeira vez:

- **Câmera e microfone.** Um site que você autorizar no navegador integrado, ou um programa no terminal.
- **Bluetooth e USB.** Passkeys do seu celular ou tablet e chaves de segurança no navegador integrado.
- **Automação (Apple Events).** Um programa no terminal que peça para controlar outro aplicativo.
- **Calendários, Lembretes e Contatos.** Os conectores Apple Calendário, Lembretes e Contatos, depois que você os ativar.
- **Rede local.** Seu celular encontrar este Mac na mesma rede Wi-Fi, quando o acesso remoto pelo celular estiver ativado.

Os agentes solicitam permissões como **Yardlet Agents**. Os agentes iniciados pelo Yardlet, incluindo o Claude Code, e os servidores MCP locais iniciados para eles não usam as permissões concedidas ao Yardlet: eles pedem acesso como Yardlet Agents, que tem os mesmos tipos de acesso listados acima para comandos. O macOS pergunta na primeira vez que um agente precisa de uma permissão, como acessar uma pasta de projeto na Mesa, lista Yardlet Agents separadamente do Yardlet em **Ajustes do Sistema > Privacidade e Segurança**, e preserva o que você autorizou mesmo quando a CLI de um agente se atualiza. Programas que você executa no terminal pedem permissões como Yardlet, assim como fariam no Terminal.

Quatro auxiliares dentro do bundle do aplicativo executam tarefas fora do processo principal:

- **O host do navegador (browser host)** executa o navegador Chromium (CEF) integrado em processos próprios, com seus perfis em `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** é um pequeno servidor MCP stdio que o Yardlet adiciona a cada sessão de agente iniciada, por meio da opção por sessão do próprio agente, nunca nos arquivos de configuração dele. Ele encaminha ao Yardlet em execução, por um socket local, as chamadas do agente para ferramentas de navegador, conectores e ferramentas de sessão.
- **Yardlet Agents** inicia os agentes (veja acima). Ele roda a partir de uma cópia na sua pasta de cache de usuário, verificando-a contra sua própria assinatura, e executa apenas o que o Yardlet que o iniciou solicita.
- **O auxiliar de tampa (lid helper)** roda apenas enquanto **Configurações > Geral > Manter tarefas rodando com a tampa fechada** está ativada (desativada por padrão). É um launch daemon executado como root, porque a configuração do sistema que mantém o Mac acordado com a tampa fechada exige isso. Ele ativa essa configuração só enquanto há tarefas em andamento e a restaura quando terminam, quando o Yardlet encerra ou trava e sempre que o Mac é iniciado. Desativar a opção remove o registro do auxiliar.

## Limitações conhecidas

- A versão Intel é recente. Ela foi testada em um único Mac Intel, um Mac mini 2018 com Intel UHD Graphics 630 no macOS 15.8, no qual inicia, faz streaming de uma tarefa e renderiza o navegador integrado; outras GPUs Intel (Iris, AMD Radeon) e o macOS 26 em Intel ainda não foram testados. O CI a inicia no macOS 15 e 26 em Intel todas as noites e sempre que uma alteração afeta a montagem do bundle, mas esses Macs têm apenas uma GPU virtual, na qual o navegador integrado muitas vezes para antes de desenhar. Se você usa o Yardlet em um Mac Intel, conte para a gente como tem sido, especialmente se o navegador integrado fechar ou ficar em branco: abra um [relatório de bug](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml) selecionando "Intel", ou deixe um relato em [Discussions](https://github.com/zzunkie/yardlet/discussions).
- Em Macs Intel, o navegador integrado não reproduz vídeo H.264 nem áudio AAC, como muitos vídeos MP4 de sites; vídeos WebM (VP9, AV1) funcionam. A versão Intel usa o build padrão do Chromium distribuído pelo CEF, que não inclui esses codecs; a versão para Apple silicon inclui.
- Conectores, ferramentas de navegador e ferramentas de sessão chegam ao Codex, ao Claude Code e aos agentes que usam ACP (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi e Muse Code não têm como adicionar um servidor MCP a uma única sessão, então suas tarefas rodam sem eles.
- Tarefas agendadas rodam apenas enquanto o Yardlet está aberto. Uma execução perdida enquanto ele estava fechado roda uma vez quando ele abre novamente, dentro de 7 dias. Uma continuação única aguarda uma tarefa ocupada ficar disponível por até 24 horas após o horário agendado. Execuções recorrentes e manuais pulam tarefas ocupadas.
- O navegador integrado não consegue usar passkeys salvas nas Chaves do iCloud ([docs/BROWSER_HOST.md](../BROWSER_HOST.md)).
- Agentes pessoais têm limitações próprias ([docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)).
- O Yardlet é mantido por uma única pessoa, e apenas o lançamento mais recente recebe correções ([SECURITY.md](../../SECURITY.md)).

## Roteiro e feedback

O que está em andamento e o que vem a seguir está no [roadmap](https://github.com/users/zzunkie/projects/1), e cada lançamento reúne seu trabalho em um [milestone](https://github.com/zzunkie/yardlet/milestones). Relate bugs e ideias em [issues](https://github.com/zzunkie/yardlet/issues/new/choose), tire dúvidas em [Discussions](https://github.com/zzunkie/yardlet/discussions) e consulte [CONTRIBUTING.md](../../CONTRIBUTING.md) para enviar um pull request.

**Ajuda > Relatar um problema…**, assim como o mesmo item nos detalhes de um erro, abre o formulário de relatório de bug no navegador já preenchido com as versões do Yardlet, do macOS e da CLI do agente, além da mensagem de erro sem sua pasta pessoal, nome de usuário nem endereços de e-mail. Nada é enviado até que você envie o formulário no GitHub. **Ajuda > Mostrar logs de diagnóstico** abre as pastas de log do Yardlet para que você escolha o que anexar.

## Licença

[MIT](../../LICENSE). Softwares de terceiros e marcas incluídos estão listados em [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md). Nomes de produtos e logotipos dos agentes compatíveis pertencem a seus respectivos proprietários; o Yardlet não é afiliado a eles nem endossado por eles.

## Desenvolvimento

Compilar exige Xcode 27.1 ou posterior (Swift 6.4); o Xcode 26 não consegue compilar o Yardlet.

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

O sistema de build padrão também compila os shaders Metal do SwiftTerm e falha quando o toolchain Metal não está instalado; `--build-system native` compila sem ele. `scripts/test-fast.sh` executa todos os testes exceto renderizações, fixtures de QA e execuções de desempenho, como o CI faz em cada pull request que altera mais do que documentação; `scripts/test-fast.sh --excluded` executa apenas esses excluídos, como o CI faz todas as noites na `main`, e `swift test --build-system native` executa todos. Um teste de arrastar e soltar entre os excluídos lê o tipo de tarefa do Yardlet, que o Launch Services só conhece depois que algum app Yardlet tiver sido aberto no Mac.

Para gerar um bundle normal de aplicativo macOS registrado durante o desenvolvimento:

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

Para atualizar o app instalado a partir do próprio Yardlet (por exemplo, de uma tarefa do Yardlet trabalhando no próprio Yardlet), compile um bundle de release, faça o stage dele e escolha **Yardlet > Instalar atualização…**. Um bundle compilado sem o feed e a chave do Sparkle (veja [Lançamentos](#lançamentos)) mostra esse item no lugar de Buscar atualizações… e não faz nenhuma requisição de atualização:

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

O stage verifica o bundle e o copia para `~/Library/Application Support/Yardlet/Updates/Pending`; ele nunca mexe no app instalado. Instalar atualização… pede confirmação, encerra o Yardlet pelo caminho normal de encerramento (que avisa se houver tarefas em execução), e um instalador desacoplado troca o bundle assim que o app termina, guarda o anterior em `Updates/Previous` e reabre o Yardlet. Tarefas, rascunhos e histórico ficam fora do bundle. O log do instalador é `Updates/install.log`.

Instalar atualização… só avança de versão ou troca para outro build com o mesmo número de build (`CFBundleVersion`): um build preparado com número menor que o do app instalado é recusado no stage, ao ser oferecido e novamente pelo instalador. Para voltar a um build anterior, substitua o app manualmente; o bundle anterior fica em `Updates/Previous`. Enquanto há tarefas em andamento, Instalar atualização… também oferece **Reiniciar quando as tarefas terminarem**: o Yardlet aguarda até que nenhuma tarefa ou subagente rode por alguns segundos, confirma que o build preparado ainda é o escolhido e instala usando o mesmo encerramento; o menu Yardlet mostra a espera e **Cancelar atualização** a interrompe.

O Yardlet mostra um build preparado sem precisar ser consultado, da mesma forma que o app do Claude mostra uma atualização baixada: **Reiniciar para atualizar** acima do botão de conta na parte inferior da barra lateral e a mesma linha acima de Encerrar no menu da barra de menus, ambos abrindo Instalar atualização…. Ele verifica quando a janela abre, quando o Yardlet vem para primeiro plano e uma vez por minuto, e confere apenas se o build preparado é do Yardlet, não é o instalado nem é anterior; a assinatura é verificada no momento da instalação. Um build que atualiza com o Sparkle não faz essa verificação.

O script de bundle usa o motor de build nativo do SwiftPM para preservar seu layout estabelecido de recursos. Em toolchains cujo padrão é o Swift Build, use `swift test --build-system native` para o mesmo pipeline. Defina `YARDLET_BUILD_SYSTEM` para sobrescrever o motor usado pelo script de bundle.

Para alterações pequenas, `./scripts/test-fast.sh` executa todos os testes exceto renderizações sem janela, fixtures de QA e execuções de desempenho (cerca de 3 minutos após o build; a suíte completa leva cerca de 15 minutos em série). Ele executa os testes do XCTest em lotes de até 64, cada lote em um processo `xctest` e quatro processos por vez (`scripts/xctest-batches.py`), enquanto `swift test --parallel` abriria um processo para cada teste. Um teste cujo processo sofre crash falha, e o restante do lote roda novamente em um novo processo. Execute a suíte completa antes de um lançamento.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` e o benchmark de desempenho esperam primeiro por um lock compartilhado por todos os checkouts no Mac, `~/Library/Caches/yardlet-heavy-build.lock`, para que builds e execuções de teste iniciados juntos se revezem em vez de rodar lado a lado, e todos exceto o benchmark rodam em baixa prioridade enquanto seguram o lock (`scripts/heavy-lock.sh`). O CI não espera. Para entrar na mesma fila, execute seu próprio build da mesma maneira: `nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

`./scripts/perf-bench/run.sh --build` executa o benchmark de desempenho: cenas fixas do app completo (abertura, repouso, streaming, um histórico longo do Codex, uma barra lateral longa, abas do navegador) em uma cópia de QA fora da tela, além dos benchmarks da suíte de testes, comparados com a execução anterior no mesmo Mac. Veja [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md).

`./scripts/simulator-qa/run-check.sh` verifica o host de simulador (o auxiliar que exibe e controla simuladores iOS) contra um simulador criado para a execução, inicializado sem janela e removido depois, inclusive se a verificação falhar. Ele precisa do Xcode com um runtime de simulador iOS e não mexe em outros simuladores.
`./scripts/simulator-qa/run-panel-check.sh` verifica a aba Simulador da mesma maneira em uma cópia de QA do app iniciada em segundo plano, e chama as ferramentas de simulador dos agentes pelo `yardlet-mcp` dessa cópia ([docs/SIMULATOR.md](../SIMULATOR.md), "Checking it").
`./scripts/simulator-qa/run-android-check.sh` e `./scripts/simulator-qa/run-android-panel-check.sh` verificam a tela Android e a aba Simulador com um emulador Android, usando um AVD criado em uma pasta própria e removido depois (a verificação do painel também o conecta via `adb connect`, como um dispositivo na rede); exigem o Android SDK com uma imagem de sistema instalada e deixam outros emuladores, dispositivos e o servidor `adb` intactos.
`./scripts/simulator-qa/run-android-install-check.sh` instala o Android SDK de verdade pela aba em uma pasta pessoal temporária e a remove em seguida (cerca de 2.3 GB). `./scripts/simulator-qa/run-android-device-check.sh <serial>` verifica a aba com um celular real conectado via USB, acordado e desbloqueado, e abre apenas os Ajustes nele.

Os bundles incluem o navegador na janela (Chromium Embedded Framework em um processo separado de host do navegador). O script usa a distribuição do CEF fixada para a arquitetura do bundle em `~/Library/Caches/Yardlet/CEF/`, verifica seu hash e, quando ela está ausente, para e mostra o comando de download; `YARDLET_DOWNLOAD_CEF=1` faz o download automaticamente. Um bundle de debug pode ser compilado sem ele usando `YARDLET_WITHOUT_CEF=1`; `swift build`, `swift run` e `swift test` nunca precisam do CEF e recorrem à pré-visualização WebKit. Veja [docs/BROWSER_HOST.md](../BROWSER_HOST.md).

Os bundles também levam o servidor scrcpy que exibe as telas dos emuladores Android: o script baixa a versão fixada em `~/Library/Caches/Yardlet/scrcpy/` na primeira vez e verifica seu SHA-256 em todo build ([docs/SIMULATOR.md](../SIMULATOR.md), "The screen").

O bundle é compilado para o Mac que o gera. `YARDLET_ARCHS=x86_64` compila para Macs Intel, com o build Intel do CEF. `YARDLET_ARCHS="arm64 x86_64"` compila um bundle universal, com cada executável unido via `lipo`; trata-se de um bundle de debug compilado com `YARDLET_WITHOUT_CEF=1`, já que cada build do CEF tem uma única arquitetura. O CI compila o bundle de release de cada arquitetura em uma imagem de disco, o inicia no macOS 15 em Apple silicon e em Intel e no macOS 26 em Intel, e abre o painel do navegador ali com um bundle de debug da mesma arquitetura (`.github/workflows/launch.yml`): todas as noites na `main`, manualmente e em pushes e pull requests que alteram como o bundle é montado. Em Intel, a verificação do navegador apenas reporta: os Macs Intel do GitHub têm uma GPU virtual na qual o Chromium muitas vezes não consegue começar a desenhar.

Uma API adicionada por um SDK mais novo sem marcá-la como posterior ao macOS 15 cria um vínculo forte, e o app falha antes do `main` em uma versão do macOS 15 que não a tem. `./scripts/check-macos-symbols.sh <app> <SDK>` verifica as importações de macOS de um bundle contra um SDK mais antigo; o CI as verifica contra o SDK do macOS 15.0 do Xcode 16.0, já que suas imagens de macOS 15 executam a versão 15.x mais recente.

### Aplicativo para iPhone

O app para iPhone fica em `Apps/iOS`, um projeto Xcode que compila o mesmo target de pacote `YardletRemote` do acesso remoto do Mac. Como compilá-lo e executá-lo, com ou sem um Mac, está em [Apps/iOS/README.md](../../Apps/iOS/README.md).

### Capturas de tela e vídeos de demonstração

Builds de debug trazem uma cena de demonstração para capturas de tela e vídeos públicos: projetos, pessoas e contas fictícios, em inglês, com tarefas do Codex, Claude Code e OpenCode e um pull request cujas verificações passaram (`--ui-fixture=showcase`). Com `--ui-fixture-playback`, ele reproduz uma rodada repetidamente para gravação: ao lado de uma tarefa em andamento do Claude Code, uma tarefa do Codex é iniciada na conta com folga disponível. `scripts/showcase/capture.sh <folder>` captura as imagens estáticas e os vídeos em loop nos modos claro e escuro a partir de uma cópia de QA de `.build/Yardlet.app` com identificador de bundle próprio e pasta pessoal temporária, e depois move essa cópia para a Lixeira. Ele precisa da tela desbloqueada e da permissão de Gravação de Tela; veja o cabeçalho do script para as cenas e nomes de arquivos.

### Assinatura e notarização

O build do macOS resolve o SQLite pelo SDK e faz link com `/usr/lib/libsqlite3.dylib` para manter a validação de bibliotecas do Developer ID independente de pacotes locais do Homebrew.

`build-app.sh` assina de forma ad-hoc por padrão, como antes. Para assinar com uma identidade do Keychain (hardened runtime, entitlements de cada parte a partir de `Packaging/Entitlements`, de dentro para fora via `scripts/sign-app.sh`) e depois notarizar:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # apenas verificações locais; nada é enviado
./scripts/notarize.sh             # envia, aguarda e aplica staple: o app e depois .build/Yardlet-<version>.dmg
```

- Uma vez por Mac, armazene as credenciais do serviço de notarização no Terminal; o `notarytool` pede uma senha específica de aplicativo (appleid.apple.com > Início de Sessão e Segurança) e a guarda no Keychain de início de sessão. Os scripts nunca manipulam senhas:
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`.
  Outro nome de perfil pode ser passado via `--keychain-profile <name>` ou `YARDLET_NOTARY_PROFILE`.
- `notarize.sh` primeiro verifica se cada Mach-O tem assinatura Developer ID, carimbo de data/hora seguro, hardened runtime, ausência de `get-task-allow` e se o perfil existe. Em seguida envia o app como zip e aplica o staple, coloca o app com staple ao lado de um link para `/Applications` em uma imagem de disco (`--output <file.dmg>`), assina a imagem com o certificado do app, envia e aplica o staple nela, e executa `spctl` em ambos.
- Entitlements: os auxiliares Renderer e GPU recebem `cs.allow-jit` (como no Chrome); o host do navegador recebe Bluetooth e USB para passkeys; o app recebe Bluetooth para o host que inicia, além de Apple Events, microfone, câmera, calendários e contatos para programas no terminal, que o macOS atribui ao Yardlet; Yardlet Agents recebe os mesmos entitlements de privacidade para os agentes que inicia. Cada um tem sua string de justificativa no respectivo `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) é assinado com `<app identifier>.agents` como identificador. Ele recebe cada programa, com seus argumentos, ambiente e pasta, do Yardlet que o iniciou, por um socket local. O Yardlet só entrega esses dados a um processo rodando o próprio código do auxiliar, pelo seu requisito designado; quando assinado por uma equipe, o auxiliar só os aceita do app com esse identificador assinado pela mesma equipe. Todo agente inicia dessa maneira, qualquer que seja sua própria assinatura, e o auxiliar não executa nenhum programa informado na sua própria linha de comando. Um build sem o auxiliar inicia os agentes como filhos diretos do Yardlet.
- O auxiliar de tampa por trás de Configurações › Geral › "Manter tarefas rodando com a tampa fechada" (`Contents/Helpers/yardlet-lid-helper`, com sua property list do `launchd` em `Contents/Library/LaunchDaemons`) é assinado com seu rótulo, `<app identifier>.lid-helper`, como identificador. O app e o auxiliar só se aceitam quando assinados pela mesma equipe, e a restrição de inicialização da property list (`SpawnConstraint`), cuja equipe `sign-app.sh` preenche, impede que o `launchd` inicie qualquer outro executável como root. Um build com assinatura ad-hoc não tem equipe, então não leva property list nem oferece o auxiliar.
- O host de simulador (`Contents/Helpers/Yardlet Simulator Host.app`) não tem entitlements e o app não tem `disable-library-validation`: ele carrega o SimulatorKit e o CoreSimulator do Xcode em tempo de execução, que são assinados pela Apple. O Yardlet o inicia como responsável por si mesmo no sistema de privacidade do macOS, então ele não herda nenhuma das permissões que a pessoa deu ao Yardlet; um auxiliar localizado dentro de Mesa, Documentos ou Downloads (como um build de desenvolvimento ali) inicia a partir de uma cópia na pasta temporária, para que o macOS não peça acesso a pastas. O auxiliar nunca chama `AXIsProcessTrusted`, o que o listaria em Acessibilidade em Privacidade e Segurança. Ele roda em um sandbox aplicado pelo `sandbox-exec` ao iniciar (`SimulatorHostSandbox`): lê apenas seu próprio bundle, o Xcode, o CoreSimulator e os runtimes de simulador, grava apenas no cache de shaders do Metal, acessa apenas a porta de superfície do Yardlet além do perfil base da Apple e não tem rede.
- Uma identidade Developer ID assina com carimbo de data/hora seguro (servidor de carimbo de data/hora da Apple); outras identidades, como Apple Development para testes locais, assinam sem ele a menos que `YARDLET_SIGNING_TIMESTAMP=1`. Apenas um build Developer ID pode ser notarizado.
- `YARDLET_PROVISIONING_PROFILE=<path>` incorpora um perfil Developer ID no host do navegador (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) com os entitlements que ele concede. O perfil deve ser para o App ID `<team>.com.zzunkie.yardlet.browser-host`; o app principal em si não precisa de nenhum. Passkeys com Touch ID ficam desativadas com o build padrão do CEF, cujo grupo de chaves não tem ID de equipe; `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` atribui a ele o ID da equipe de assinatura (docs/BROWSER_HOST.md §7). Lançamentos incluem ambos: `release.sh` exige o perfil.
- Um build Developer ID guarda a chave de cookies do navegador no Keychain de início de sessão em vez do Keychain simulado (mock keychain), então sites no navegador integrado precisam de novo login uma única vez após a troca.
- Depois que o app instalado está assinado com Developer ID, `stage-update.sh` e Instalar atualização… aceitam apenas um build que atenda ao seu requisito designado (mesmo identificador, mesma equipe). Compile atualizações com a mesma identidade.
- `sign-app.sh` assina o framework do Sparkle de dentro para fora com a mesma identidade, hardened runtime e carimbo de data/hora (seus serviços XPC, `Autoupdate`, `Updater.app` e depois o framework), conforme a documentação do Sparkle para Developer ID; a verificação de notarização cobre todos eles como qualquer outro Mach-O.

### Lançamentos

`scripts/release.sh` prepara um lançamento e não publica nada:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Ele gera o lançamento duas vezes, para Apple silicon e para Macs Intel. Em cada uma, compila o bundle de release daquela arquitetura com seu build do CEF, o feed do Sparkle correspondente (`YARDLET_SPARKLE_FEED_URL`, padrão `https://yardlet.app/appcast.xml`, e o mesmo endereço com `-x86_64` antes de `.xml` para Intel) e a chave pública, notariza o app e sua imagem de disco com `notarize.sh` (`Yardlet-<version>.dmg` e `Yardlet-<version>-x86_64.dmg` para Intel) e executa o `generate_appcast` do Sparkle, que assina a imagem com a chave EdDSA e escreve o appcast daquela arquitetura com o download sob o lançamento `v<version>` no GitHub.

Em seguida verifica se todo executável em cada imagem pertence à sua arquitetura, se o host do navegador contém o perfil e os grupos de chaves do Touch ID e se a chave embutida no app aceita a assinatura. Por fim imprime os passos de publicação: o lançamento no GitHub com ambas as imagens como rascunho; o workflow "Check a release's disk images" (`.github/workflows/release-check.yml`), no qual o macOS 15 e o 26 abrem as imagens do rascunho e iniciam o app e seu host de navegador; a publicação do rascunho assim que isso passar; ambos os appcasts no site; e os dois hashes do cask do Homebrew. Tudo fica em `.build/release-<version>/arm64/` e `.build/release-<version>/x86_64/`.

- Incremente `CFBundleShortVersionString` e `CFBundleVersion` em `Packaging/Info.plist` e faça o commit primeiro: o Sparkle ordena atualizações por `CFBundleVersion`.
- Execute primeiro o benchmark de desempenho nesse commit; nenhum orçamento de desempenho pode falhar ([docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md), "Before a release").
- A chave EdDSA, uma vez por mantenedor: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` cria a chave privada no Keychain de início de sessão e imprime a chave pública, que `release.sh` lê de volta com `generate_keys --account yardlet -p` (ou defina `YARDLET_SPARKLE_PUBLIC_KEY`; outro nome de conta vai em `YARDLET_SPARKLE_ACCOUNT`). Exporte uma cópia com `generate_keys --account yardlet -x <file>` e guarde-a offline, nunca no repositório. Sem a chave, cópias instaladas só recebem atualizações pela rotação de chaves do Sparkle: uma nova chave e o mesmo Developer ID.
- `build-app.sh` grava `SUFeedURL` e `SUPublicEDKey` somente quando tanto `YARDLET_SPARKLE_FEED_URL` quanto `YARDLET_SPARKLE_PUBLIC_KEY` estão definidas; cópias de QA criadas por `prepare-qa.sh` removem ambas.
- `--skip-notarize` testa os passos localmente com uma imagem que não deve ser publicada, e `--ed-key-file <file>` assina com um arquivo de chave em vez do Keychain.

Para QA de Touch ID, registre o App ID explícito `com.zzunkie.yardlet.browser-host` na equipe de assinatura e crie seu perfil de provisionamento **Developer ID** usando o certificado Developer ID Application existente. Armazene o perfil baixado fora do checkout, por exemplo em `~/Library/Developer/Yardlet/`; nunca faça commit dele. Sua equipe e `com.apple.application-identifier` devem corresponder à identidade de assinatura e ao host, sua validade deve estar no futuro e `ProvisionsAllDevices` deve ser verdadeiro. O perfil deve conceder os grupos de chaves usados pelo build corrigido do CEF (`<team>.com.zzunkie.webauthn` e `…webauthn-uvk`, normalmente via `<team>.*`). O portal atual da Apple Developer não tem uma caixa separada de Keychain Sharing; verifique o perfil gerado em vez de habilitar capacidades sem relação. Veja a [documentação de compartilhamento de chaves da Apple](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Compile em uma worktree separada e então prepare uma cópia de QA com as mesmas variáveis de assinatura:

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

Quando um perfil é fornecido, `prepare-qa.sh` preserva o App ID original do host do navegador para que o perfil continue válido; o app principal e os demais auxiliares ainda usam identificadores de QA. Inicie por meio de `qa-launch.sh` com uma pasta pessoal de QA separada e a fixture de conversa. O Keychain de cookies continua simulado, mas o QA de Touch ID usa os grupos de acesso reais do Keychain e exige que a pessoa se autentique. Em um site público de testes como `webauthn.io`, confirme tanto o registro quanto a autenticação com o autenticador de plataforma. Uma assinatura válida ou um autenticador disponível por si só não comprovam que nenhuma das duas cerimônias teve sucesso.
Isso não habilita passkeys das Chaves do iCloud (docs/BROWSER_HOST.md §7).

Os caminhos de runtime são escolhidos por sessão e o índice local é restaurado sem iniciar nenhum dos harnesses antecipadamente.

Metadados de tarefas próprios do Yardlet, rascunhos e caches de leitura ficam em `~/.yardlet`. Novas tarefas usam o armazenamento de sessões original de cada harness. O Codex roda usando o `CODEX_HOME` nativo (normalmente `~/.codex`), de modo que o mesmo ID de sessão do provedor pode ser retomado a partir do Yardlet ou do cliente original do Codex. A Central de Contas usa essa mesma pasta pessoal; o Yardlet não copia credenciais, configurações nem histórico de sessões para outra pasta.

Tarefas isoladas do Codex criadas anteriormente preservam seu escopo salvo e continuam sendo retomadas e bifurcadas em `~/.yardlet/harnesses/codex/home`. Elas não são movidas nem revinculadas silenciosamente a outra sessão. Importações de histórico nativo mantêm seus IDs originais; o índice da barra lateral e o estado local da interface do Yardlet permanecem separados do armazenamento do provedor. Veja [armazenamento nativo de sessões](../NATIVE_SESSION_STORAGE.md) para saber o que cada tarefa armazena e o que o Yardlet lê.

Contas adicionais de provedores podem ser cadastradas em Configurações › Contas de harness. Escolha uma conta para uma nova tarefa de acordo com a cota disponível; tarefas salvas mantêm o ambiente de CLI selecionado. Veja [conexões de provedores](../PROVIDER_CONNECTIONS.md) para os limites compatíveis.

O Claude usa a autenticação própria da CLI oficial selecionada. Se `claude auth status` reportar `loggedIn: false`, execute `claude auth login`; o cliente não importa credenciais do Claude Desktop nem tokens de provedor. Quando nenhum runtime explícito do Claude foi salvo, o cliente prefere a CLI executável mais recente embutida no Claude Desktop antes de um binário mais antigo no PATH; o caminho exato permanece visível e selecionável no painel de nova sessão.
