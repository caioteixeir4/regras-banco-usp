# Arquitetura da Infraestrutura Kawashi

Como o banco é montado por dentro e por que cada peça está desenhada assim, sem precisar ler todos os
scripts. Para o sistema inteiro (site, API e banco), comece pelos
[diagramas do sistema](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md).

**Primeira leitura?** As seções 1, 2 e 2.3 bastam para entender o conjunto. As outras são consulta.

| Quero entender... | Seção |
|---|---|
| **O ambiente** | |
| o que roda, e em que portas | [1. Containers e rede](#1-containers-e-rede) |
| o que instalar primeiro | [1.1 A ordem em que as peças nascem](#11-a-ordem-em-que-as-peças-nascem) |
| quem entra em qual ambiente | [2. Ambientes e quem acessa o quê](#2-ambientes-de-ciclo-de-vida-schemas-e-quem-acessa-o-quê) |
| por que são repositórios separados | [2.2 Regras aqui, tabelas em outro](#22-regras-neste-repositório-tabelas-em-outro) |
| **A API no banco** | |
| com que conta a API entra | [2.3 A API entra pelo mesmo caminho das pessoas](#23-a-api-entra-pelo-mesmo-caminho-das-pessoas) |
| por que ela não consegue apagar o log | [2.1 Schema de log da aplicação](#21-schema-de-log-da-aplicação-um-por-ambiente) |
| **A equipe do banco** | |
| como alguém recebe acesso | [3. Onboarding via Vault](#3-como-uma-pessoa-nova-recebe-acesso-onboarding-via-vault) |
| como alguém é desligado, a rotina diária e a cifra do disco | [2.4 Contas, disco e rotina](#24-cadastro-de-contas-e-criptografia-em-disco) |
| por que a Infra não vê cadastro | [2.11 VPD](#211-vpd-a-equipe-de-infra-não-vê-linha-de-negócio) |
| **O login e as permissões do site** | |
| onde ficam contas, passkeys e sessões | [2.5 Login da aplicação](#25-login-da-aplicação-login-sessao-e-os-logs-de-segurança) |
| senha, 2FA e computador de confiança | [2.12 Login por senha](#212-login-por-senha-2fa-e-computador-de-confiança) |
| cargos e histórico de trocas | [2.6 Autorização multiempresa](#26-autorização-multiempresa-perfis-vínculos-e-o-log-das-trocas-de-cargo) |
| convite para outra empresa | [2.10 Convite de vínculo](#210-convite-de-vínculo-dar-acesso-a-quem-já-tem-conta-em-outra-empresa) |
| confirmação antes de operação sensível | [2.9 Convite por e-mail e confirmação](#29-convite-por-e-mail-confirmação-com-passkey-e-ipv6-por-bloco) |
| prova do aceite dos termos (LGPD) | [2.7 Termos de uso](#27-termos-de-uso-e-política-de-privacidade-lgpd) |
| o que uma API invadida não consegue | [2.8 Endurecimento](#28-endurecimento-da-revisão-de-segurança) |

Nos desenhos, seta cheia é o caminho normal; pontilhada, o que acontece só às vezes, por fora, ou o que
é barrado (o texto da seta diz qual). Cilindro é onde o dado fica guardado. As cores são as da
[legenda dos diagramas](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md#como-ler-os-desenhos),
e o passo a passo para mudar um desenho está em
[`como-atualizar-diagramas.md`](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/como-atualizar-diagramas.md).

**Legenda das cores**, a mesma em todos os desenhos do projeto ([explicação completa](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md#como-ler-os-desenhos)):

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart LR
    P["pessoa"]:::pessoa ~~~ S["parte do<br/>sistema"]:::servico ~~~ D[("dado<br/>guardado")]:::dado ~~~ E["de fora<br/>do sistema"]:::externo ~~~ Q{"pergunta"}:::pergunta ~~~ B["aceito"]:::bom ~~~ M["falta um<br/>passo"]:::meio ~~~ R["recusado"]:::ruim

    classDef pessoa fill:#cfe0ff,stroke:#2f5fb3,color:#10254a
    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
    classDef externo fill:#dfe5ec,stroke:#5d6b7c,color:#1d2631
    classDef pergunta fill:#fff6c2,stroke:#a88400,color:#332900
    classDef bom fill:#bdecc9,stroke:#1a7f37,color:#0c2f18
    classDef meio fill:#ffd6a3,stroke:#b35c00,color:#402000
    classDef ruim fill:#ffc9c2,stroke:#b42318,color:#47120d
```

## 1. Containers e rede

O ambiente local roda cinco containers Docker numa rede privada. O banco, o Vault e o e-mail de teste
sobem com `docker compose up -d`; a API e o site, com o perfil `apps`. O que é publicado sai em portas
**só desta máquina** (`127.0.0.1`), nunca para a rede; a API não é publicada:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    NAV["Navegador"]:::pessoa
    TIME["Equipe, com conta própria<br/>(SQL Developer, DBeaver)"]:::pessoa

    subgraph Rede["kawashi-net (rede Docker privada)"]
        BFF["<b>kawashi-bff</b><br/>site e sessão<br/>porta 9090"]:::servico
        API["<b>kawashi-api</b><br/>regras e login<br/><i>sem porta publicada</i>"]:::servico
        MAIL["<b>kawashi-mailpit</b><br/>e-mail de teste<br/>8025 (página), 1025"]:::externo
        ORA[("<b>kawashi-oracle</b><br/>Oracle Free<br/>porta 1521")]:::dado
        VAU[("<b>kawashi-vault</b><br/>modo dev, em memória<br/>porta 8200")]:::dado
    end

    VOL[/"2 volumes: o banco<br/>e a chave do TDE"/]:::dado

    NAV --> BFF
    BFF -- "segredo do BFF<br/>+ token" --> API
    API --> MAIL
    API -- "cifrado,<br/>por proxy" --> ORA
    TIME -- "cifrado" --> ORA
    TIME --> VAU
    ORA --- VOL

    classDef pessoa fill:#cfe0ff,stroke:#2f5fb3,color:#10254a
    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
    classDef externo fill:#dfe5ec,stroke:#5d6b7c,color:#1d2631
```

**O que prestar atenção aqui:**
- Os containers só se enxergam pelo nome (`kawashi-oracle`, `kawashi-vault`...) porque estão na mesma
  rede Docker (`kawashi-net`). É assim que a API alcança o banco sem saber IP nenhum.
- **Portas só na máquina local.** O `docker-compose.yml` publica tudo em `127.0.0.1`. Sem o IP na frente, o Docker publica em todas as interfaces, e qualquer um no
  mesmo Wi-Fi alcança o Oracle e o Vault (este em HTTP puro e aceitando o token root, no modo dev).
  Quem precisa acessar de outra máquina vem por VPN ou túnel SSH, não pela rede aberta. A
  `rotina-diaria.ps1` confere **ao vivo** os containers do banco e do Vault todo dia e acusa porta exposta.
- **A conexão com o banco é cifrada.** O servidor exige AES-256 e conferência SHA-256 em toda
  conexão pela rede, e o listener não aceita ser reconfigurado em tempo de execução
  ([`hardening-rede.md`](hardening-rede.md)). A API e o `sqlplus` negociam sozinhos.
- **O Oracle guarda os dados em dois volumes**, `kawashi-oracle-dados` (o banco) e
  `kawashi-oracle-carteira` (a chave do TDE). `docker compose down` e recriar o container preservam
  tudo; **`docker compose down -v` apaga o banco**. O container antigo, sem volume, foi
  trocado em 28/12/2026 ([`backup-oracle.md`](backup-oracle.md)). O do Vault também foi recriado, e nenhuma
  porta fica aberta para a rede.
- Os scripts de `oracle-init` só rodam **uma única vez**, no primeiro boot de um container novo.
  Depois disso, mudar um arquivo `.sql` ali não faz efeito sozinho: ele precisa ser aplicado à mão
  no banco que já existe (como foi feito com o `12`) ou o container precisa ser recriado.
- O Vault roda em **modo dev** (memória, sem persistência) — por isso o `vault-init.ps1`
  precisa rodar de novo toda vez que o container reinicia (ver
  [`infra/oracle-init/09_environments.sql`](../oracle-init/09_environments.sql) e o README
  para o que muda quando isso for para produção/AWS).

### 1.1 A ordem em que as peças nascem

Cada etapa usa algo que a anterior criou. Pular uma é a causa mais comum de erro num ambiente novo. Antes da
1ª subida, a API também precisa das chaves de cifra e do segredo do BFF (sem eles, ela não sobe). Por fim, o
`criar-usuario -PrimeiraEmpresa` cria a primeira empresa e o administrador dela, já com o convite:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    subgraph S1["1. O banco e o cofre"]
        direction LR
        A["<b>docker compose up</b><br/>20 scripts: contas,<br/>schemas, gatilhos"]:::servico --> B["<b>vault-init</b><br/>cofre e logins"]:::servico --> C["<b>enable-tde</b><br/>disco cifrado"]:::servico --> D["<b>apply-network-<br/>hardening</b><br/>conexão cifrada"]:::servico
    end
    subgraph S2["2. A API"]
        direction LR
        E["<b>create-api-account</b><br/>duas vezes: execução<br/>e migração"]:::servico --> F["<b>1ª subida da API</b><br/>Flyway cria<br/>os cadastros"]:::servico --> G["<b>afterMigrate</b><br/>liga o login à PESSOA<br/>e o filtro da Infra"]:::servico
    end
    subgraph S3["3. As primeiras pessoas"]
        direction LR
        H["<b>criar-usuario</b><br/>primeira empresa e<br/>o administrador"]:::servico --> I["<b>conceder-admin-<br/>plataforma</b><br/>quem cria as próximas"]:::servico
    end
    S1 --> S2 --> S3

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
```

A volta do `afterMigrate` ao banco existe porque as tabelas de cadastro só nascem com a API: a chave
`USUARIO → PESSOA` e o filtro da Infra (VPD) precisam esperar por elas, mas quem os cria é o `SYS`, e
não a API.

## 2. Ambientes de ciclo de vida (schemas) e quem acessa o quê

Cada perfil de pessoa só alcança os ambientes liberados pra ele, via *proxy authentication*
(a pessoa loga com o próprio usuário, mas "atua como" o schema do ambiente). Produção só é
alcançada manualmente, pelo engenheiro do projeto. O antigo ambiente único "TESTE" virou dois -
um por equipe (`TESTE_DEV`/`TESTE_INFRA`) - espelhando a separação que já existia entre
`DEV`/`INFRA`:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart LR
    ED["EstagiarioDev"]:::pessoa
    EI["EstagiarioInfra"]:::pessoa
    DE["Desenvolvedor"]:::pessoa
    IN["Infra"]:::pessoa
    QA["QA / HomologViewer"]:::pessoa
    EN["<b>Engenheiro</b><br/>privilégio DBA"]:::pessoa

    TD[("TESTE_DEV")]:::dado
    TI[("TESTE_INFRA")]:::dado
    DV[("DESENVOLVIMENTO")]:::dado
    IE[("INFRA")]:::dado
    HO[("HOMOLOGAÇÃO")]:::dado
    PR[("PRODUÇÃO")]:::dado

    ED --> TD
    EI --> TI
    DE --> DV
    DE --> HO
    IN --> IE
    IN --> HO
    QA -- "só leitura" --> HO
    EN -- "manual, 1x por mês" --> PR

    TD -. "PR" .-> DV
    TI -. "PR" .-> IE
    DV -. "à mão" .-> HO
    IE -. "à mão" .-> HO
    HO -. "à mão" .-> PR

    classDef pessoa fill:#cfe0ff,stroke:#2f5fb3,color:#10254a
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

**O que prestar atenção aqui:**
- As setas cheias são acesso: a pessoa entra com o próprio usuário e atua no schema do ambiente (`CONNECT
  THROUGH`). A exceção é o QA, que só tem `SELECT`.
- **Ninguém** chega em Produção por acesso direto — nem Desenvolvedor, nem Infra. Só o
  `ENGINEER_USER` (privilégio `DBA`) escreve lá, manualmente, uma vez por mês.
- As setas pontilhadas (`Teste_Dev → Dev`, `Teste_Infra → Infra`, `Dev/Infra → Homologação`,
  `Homologação → Produção`) são o **ciclo de vida** de uma tabela/mudança, não um mecanismo
  automático do banco — nenhuma delas copia nada sozinha entre schemas. `Teste_* → Dev/Infra`
  acontece por commit + pull request revisado pelo supervisor; o resto, por quem já tem acesso
  aos dois ambientes decidir promover manualmente. Sem essas setas o desenho dava a entender,
  por engano, que Teste é um ambiente isolado e solto - ele existe justamente para alimentar
  Dev/Infra.
- Nenhum Estagiário (Dev ou Infra) tem **proxy** chegando em Desenvolvimento, Infra ou
  Homologação - só a seta pontilhada de promoção acima, que é trabalho humano (Git), não acesso
  de banco.
- QA/HomologViewer é o único perfil que **não usa proxy** — ele lê Homologação através de uma
  role de `SELECT`, porque não deveria ter poder de escrita/DDL ali (proxy daria isso de
  brinde, então evitamos).
- Isso é isolamento **lógico** (schemas diferentes), não físico — todos os 6 ambientes ainda
  rodam dentro do mesmo container/instância Oracle. Ver Technical Debts no README.

### 2.1 Schema de log da aplicação, um por ambiente

**Em uma frase:** a API escreve no log, mas quem é dono do log é um schema em que ninguém entra.

Além do schema do ambiente, cada um dos 6 ambientes tem um schema `KAWASHI_ENV_<AMBIENTE>_LOG`, criado
em [`11_schema_log.sql`](../oracle-init/11_schema_log.sql), com os logs da API. O exemplo usa
TESTE_DEV:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    API["<b>Conta de EXECUÇÃO da API</b><br/>proxy em KAWASHI_ENV_TESTE_DEV_APP"]:::servico

    subgraph Env["KAWASHI_ENV_TESTE_DEV"]
        Cad[("<b>cadastros</b><br/>criados pela conta<br/>de MIGRAÇÃO (Flyway)")]:::dado
    end
    subgraph Log["KAWASHI_ENV_TESTE_DEV_LOG: ninguém loga aqui"]
        Ace[("<b>LOG_ACESSO</b><br/>gatilho carimba<br/>a hora")]:::dado
        Alt[("<b>LOG_ALTERACAO</b><br/>encadeada<br/>por hash")]:::dado
        Trg{{"<b>gatilho</b>: ORDEM, hora<br/>do servidor e HASH"}}:::servico
        Cadeia[("<b>LOG_CADEIA</b><br/>a última ORDEM<br/>e o último HASH")]:::dado
    end

    API -- "só lê e grava<br/>linhas" --> Cad
    API -- "só INSERT<br/>e SELECT" --> Ace
    API -- "só INSERT<br/>e SELECT" --> Alt
    Alt -- "a cada linha" --> Trg
    Trg -- "atualiza" --> Cadeia
    API -. "sem privilégio<br/>nenhum" .-x Cadeia

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

**O que prestar atenção aqui:**
- **Por que estas tabelas são criadas aqui**, e não pelo repositório da API como todas as outras
  de negócio: quem é dono de uma tabela consegue alterar e apagar as linhas dela. A API entra no
  banco como o schema do ambiente; se ela criasse as tabelas de log, seria dona delas. Com o dono
  sendo o schema `_LOG` (`NO AUTHENTICATION`, sem `CREATE SESSION`, sem proxy), "a API só insere" é
  uma permissão do banco, não uma promessa do código.
- **Quem insere não escolhe a numeração, a hora nem o hash.** Um gatilho, que roda como o dono,
  numera cada linha de `LOG_ALTERACAO` sem buraco, carimba a hora do servidor e grava
  `HASH = SHA-256(hash da linha anterior + conteúdo desta)`.
- **A conferência é uma view**, `V_LOG_ALTERACAO_QUEBRAS`: vazia quando a corrente está inteira; uma
  linha por problema quando alguém alterou o conteúdo, apagou uma linha do meio ou apagou as últimas.
- **Quem tem `DBA` conseguiria recalcular a corrente inteira** e enganar a view. Por isso existe a
  **âncora**: `scripts/ancorar-log.ps1` guarda no Vault o número e o hash da última linha, e a
  conferência compara o banco com o Vault (vale para os três logs encadeados: `LOG_ALTERACAO`,
  `LOG_SEGURANCA` e `LOG_PERMISSAO`; a rotina diária ancora todo dia) (testado em `Test-AncoraDoLog.ps1`, que faz esse ataque
  de verdade). No desenvolvimento o Vault usa a mesma credencial do DBA; em produção a âncora precisa
  ficar fora do alcance de quem administra o banco.
- **Custo:** o gatilho trava a linha de controle até o fim da transação de quem insere, então as
  gravações de log de um mesmo ambiente acontecem uma de cada vez.
- Tudo isso é testado em
  [`Test-SchemaLogSomenteInsercao.ps1`](../tests/caixa-preta/Test-SchemaLogSomenteInsercao.ps1),
  entrando como uma conta de API de verdade e, depois, adulterando como DBA.

Os schemas de serviço de exemplo que existiam aqui (`SEFAZ`, `SIMPLES_NACIONAL`, com a fixture
`CLIENTE` + `CONFIGURACAO_FISCAL` e o parâmetro `-Servicos`) foram **removidos**: eram só material
de teste. Ver item 22 de [`bugs-primeiro-teste.md`](bugs-primeiro-teste.md).

### 2.2 Regras neste repositório, tabelas em outro

Este repositório guarda as **regras** do banco: hardening, ambientes, RBAC, auditoria,
onboarding, Vault e a suíte de testes. As **tabelas de negócio** e a API do banco vivem no
repositório `tabelas-api-banco-usp`. Motivo: ciclos de vida diferentes (regra muda pouco e com
revisão pesada; tabela muda toda semana) e donos diferentes (Infra/SecOps é dono da regra, Dev é
dono da tabela).

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    subgraph Tabelas["tabelas-api-banco-usp"]
        direction LR
        T2["<b>API do banco</b><br/>cadastros, login<br/>e autorização"]:::servico
        T1[("<b>Cadastros</b><br/>EMPRESA, FILIAL, PESSOA,<br/>CONTATO, ENDERECO")]:::dado
        T2 -- "cria (Flyway),<br/>lê e grava" --> T1
    end
    subgraph Regras["regras-banco-usp: este repositório"]
        direction LR
        R3[("<b>LOG, LOGIN e SESSAO</b><br/>a API usa, mas<br/>não é dona")]:::dado
        R2["<b>Ambientes</b><br/>schemas, papéis e proxy:<br/>quem alcança o quê"]:::servico
        R1["<b>Segurança do banco</b><br/>hardening, auditoria e<br/>5 tabelas de controle"]:::servico
    end

    T2 -- "lê e grava,<br/>sem apagar" --> R3
    T1 -- "vivem num<br/>schema de" --> R2

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

**O que prestar atenção aqui:**
- Só três coisas com tabela ficam aqui: as **5 tabelas de controle** de segurança
  (`KAWASHI_ALLOWED_IPS`, `KAWASHI_FORBIDDEN_TOOLS`, `KAWASHI_SECURITY_LOG` e o fallback, em
  `03`, e o cadastro de contas `KAWASHI_CONTA`, em `12`), as **tabelas de log da aplicação** do `11` (seção 2.1) e as do **login, da autorização e da
  sessão** (`13` a `20`, seções 2.5 a 2.12). O motivo é o mesmo nas três: quem cria a tabela é dono dela,
  e a API não pode ser dona do que a vigia.
- Criar uma conta de banco (pessoa ou API) **não depende de nenhuma tabela de negócio**: a
  identidade vive no dicionário do Oracle (`DBA_USERS`, `DBA_PROXIES`) e a senha no Vault. As
  únicas tabelas tocadas no caminho são as 5 de controle de segurança: o cadastro grava em
  `KAWASHI_CONTA`, os triggers de auditoria gravam em `KAWASHI_SECURITY_LOG` e o de logon lê `KAWASHI_ALLOWED_IPS`/`KAWASHI_FORBIDDEN_TOOLS`.
  O `USUARIO` do schema `LOGIN` é o usuário do **site** — outro conceito, que nunca é
  uma conta de banco.
- **Dois logs diferentes, de propósito.** `KAWASHI_SECURITY_LOG` é a trilha do **banco** (quem
  conectou, quem criou tabela, quem recebeu privilégio). `LOG_ALTERACAO`/`LOG_ACESSO` são os logs
  da **aplicação** (qual cadastro mudou, qual chamada a API recebeu).
- **Nada se perdeu.** A tag git `dominio-completo-pre-separacao` (commit `cadb773`) guarda o
  repositório inteiro como estava antes da separação. Para ler qualquer arquivo de lá:
  `git show dominio-completo-pre-separacao:infra/oracle-init/12_exemplo_dominio_kawashi_core.sql`.

### 2.3 A API entra pelo mesmo caminho das pessoas

**Em uma frase:** a API usa duas contas, e a que atende os pedidos só lê e grava linhas.

A aplicação não usa uma conta solta: ela entra num ambiente por *proxy authentication*, igual a um
desenvolvedor, só que com o perfil de serviço. A conta é criada por
[`create-api-account.ps1`](../scripts/create-api-account.ps1).

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    VA[("<b>Vault</b><br/>guarda as senhas")]:::dado
    API["<b>API Java</b>"]:::servico
    EX["<b>Conta de EXECUÇÃO</b><br/>atende os pedidos"]:::servico
    MI["<b>Conta de MIGRAÇÃO</b><br/>só na subida (Flyway)"]:::servico
    AP[("<b>..._TESTE_DEV_APP</b><br/>schema sem objetos")]:::dado
    TD[("<b>..._TESTE_DEV</b><br/>dono das tabelas")]:::dado
    OU["os outros<br/>ambientes"]:::ruim

    VA -.-> API
    API -- "em todo pedido" --> EX
    API -- "na subida" --> MI
    EX -- "por proxy" --> AP
    MI -- "por proxy" --> TD
    AP -- "só lê e grava linhas" --> TD
    EX -. "recusado:<br/>ORA-01017" .-x OU

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
    classDef ruim fill:#ffc9c2,stroke:#b42318,color:#47120d
```

**O que prestar atenção aqui:**
- Perfil de serviço, não de pessoa: o pool JDBC abre mais de 3 conexões e a conta não pode expirar
  a senha sozinha (itens 14 e 4 de [`bugs-primeiro-teste.md`](bugs-primeiro-teste.md)).
- A conta tem só `CREATE SESSION` e nenhum objeto próprio. Tudo o que a API cria ou lê pertence aos
  schemas do ambiente (o dos cadastros, `_LOGIN`, `_SESSAO` e `_LOG`). Se a credencial vazar, ela só alcança o ambiente em que foi liberada.
- Produção fica de fora, igual às pessoas.
- **São duas contas por ambiente** (item 23). A de **execução** entra em `KAWASHI_ENV_<AMBIENTE>_APP`,
  um schema sem objetos: só lê e grava linhas nas tabelas e insere no log; não cria, altera nem
  apaga tabela. A de **migração** entra no schema do ambiente, como dona, e só é usada na subida da
  aplicação. Quem invadir a API herda a de execução.
- **Troca da senha sem derrubar a API** (`rotate-api-password.ps1`). O perfil de serviço tem
  `PASSWORD_ROLLOVER_TIME` de 1 dia: depois de uma troca, a senha antiga e a nova valem juntas até a
  API ser reiniciada e a antiga ser encerrada. O script troca no Oracle, no Vault e na linha certa
  do `.env`, sem mostrar a senha. A cobrança dos 90 dias vem do painel de contas.
- O usuário JDBC é `CONTA[KAWASHI_ENV_<AMBIENTE>]`. O driver da Oracle aceita essa sintaxe sem
  código especial, e isso foi verificado ao vivo (item 21).

### 2.4 Cadastro de contas e criptografia em disco

**Em uma frase:** quem é cada conta, o que acontece quando alguém sai, a cifra do disco e a conferência de
todo dia.

#### Cadastro de contas

`12_cadastro_de_contas.sql`. O Oracle sabe que a conta existe, mas não quem
ela é. `SYS.KAWASHI_CONTA` guarda só isso (tipo, perfil, nome, cargo, ambiente da API), gravado pelos
scripts de criação através da procedure `KAWASHI_REGISTRAR_CONTA`, que só o engenheiro executa.
Liberações e datas de senha **não** são copiadas: as visões `V_KAWASHI_CONTAS` e
`V_KAWASHI_CONTA_LIBERACOES` leem `DBA_USERS`, `DBA_PROXIES`, `DBA_ROLE_PRIVS`, `DBA_SYS_PRIVS` e
`DBA_TAB_PRIVS` na hora. A regra da senha (limite = `PASSWORD_LIFE_TIME` do `KAWASHI_SECURE_PROFILE`)
mora numa função, `KAWASHI_SITUACAO_DA_SENHA`, testada nas fronteiras sem esperar 90 dias. Só a role
`ROLE_KAWASHI_INFRA` lê o painel. A tabela fica em `TS_KAWASHI_DATA`, que é cifrada.

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    TM["<b>create-team-member.ps1</b><br/>nome e cargo"]:::servico --> P["KAWASHI_REGISTRAR_CONTA"]:::servico
    AC["<b>create-api-account.ps1</b><br/>responsável"]:::servico --> P
    P --> T[("KAWASHI_CONTA")]:::dado
    D[("dicionário do Oracle:<br/>contas, proxies, privilégios")]:::dado
    T --> V["<b>V_KAWASHI_CONTAS</b><br/>quem é cada conta"]:::servico
    D --> V
    D --> L["<b>V_KAWASHI_CONTA_LIBERACOES</b><br/>o que ela alcança"]:::servico
    V --> S["<b>cadastro-de-contas.ps1</b><br/>lista e alertas"]:::servico

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

#### Criptografia em disco

`scripts/enable-tde.ps1`. Keystore em arquivo em
`/opt/oracle/admin/FREE/wallet/tde` (pasta 700, arquivo 600), com abertura automática para o banco
subir sozinho; chave mestra para a raiz e os PDBs; AES-256 em todas as `TS_KAWASHI_*` e na `USERS`;
`ENCRYPT_NEW_TABLESPACES=ALWAYS`. A senha do keystore fica no `infra/.env` e no Vault. `SYSTEM`,
`SYSAUX`, `UNDOTBS1` e `TEMP` continuam sem cifra (o controle positivo do teste usa a `SYSAUX`);
nenhuma tabela do Kawashi mora nelas, e o teste confirma que a marca gravada num ambiente não aparece
nem no undo nem no redo.

**Limite honesto.** O keystore de abertura automática fica no mesmo container que os dados: protege
contra quem leva só os arquivos de dados ou um backup, não contra quem leva o container inteiro. Em
produção o keystore vai para um cofre externo (HSM ou o KMS da nuvem).

#### Desligamento

`scripts/remove-team-member.ps1` + procedure `KAWASHI_DESLIGAR_CONTA`. Quem sai
do time perde tudo de uma vez: a conta é trancada com a senha expirada, os proxies em todos os
ambientes, as roles, os privilégios e as permissões em objetos são revogados, as sessões abertas
caem e o Vault apaga o login, a policy e os segredos da pessoa.

A sessão aberta **por proxy** é o
detalhe difícil: o Oracle a mostra com o nome do ambiente, não da pessoa, e o número de sessão da
auditoria não é o `AUDSID` do `v$session`. O que liga as duas é o processo do servidor: a auditoria
de logon grava o `OS_PROCESS`, e o `v$process` diz qual processo atende cada sessão.

A conta não é
apagada por padrão (fica trancada, para a auditoria continuar ligada a um nome que existe); o
cadastro passa a `DESLIGADA`, com data, quem desligou e o motivo, e o painel acusa como alarme se a
conta for destrancada ou receber acesso de novo. Conta de API, administrador e quem tem `DBA` são
recusados.

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    R["<b>remove-team-member.ps1</b><br/>quem sai, e o motivo"]:::servico
    R --> P["<b>KAWASHI_DESLIGAR_CONTA</b><br/>no banco"]:::servico
    R --> VA[("<b>Vault</b><br/>apaga login, policy<br/>e segredos")]:::dado
    P --> L["<b>1.</b> tranca e<br/>expira a senha"]:::servico
    P --> V["<b>2.</b> revoga proxies, roles,<br/>privilégios e objetos"]:::servico
    P --> K["<b>3.</b> derruba sessões,<br/>inclusive por proxy"]:::servico
    P --> C[("<b>KAWASHI_CONTA</b><br/>DESLIGADA, com<br/>quem e o motivo")]:::dado
    C --> A["<b>painel</b>: alarme<br/>se a conta reabrir"]:::servico

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

#### Rotina diária

`scripts/rotina-diaria.ps1`, agendada por `scripts/agendar-rotina.ps1` no Agendador de Tarefas do
Windows, todo dia às 9h. Junta o que antes dependia de alguém lembrar:
confere se Docker, banco e Vault estão no ar, se as portas estão só na máquina local, se o Vault foi
reiniciado (e o reconfigura), as pendências das contas (`cadastro-de-contas.ps1 -Acao Alertas`) e o
log de alterações de cada ambiente (`ancorar-log.ps1`, que confere e só então avança a âncora).
Grava o relatório em `infra/logs/` (fora do git) e, se algo precisa de atenção, mostra um aviso na
área de notificação. Roda só com o usuário logado, sem senha guardada no Windows; se o computador
estiver desligado no horário, roda quando ele voltar.

### 2.5 Login da aplicação: LOGIN, SESSAO e os logs de segurança

**Em uma frase:** as tabelas do login têm dono próprio, e a API recebe em cada uma só o que precisa.

O login da API nasceu **só por passkey** (WebAuthn); desde 25/11/2026 também aceita **senha** com 2FA
(ver 2.12). `13_schema_login.sql` cria, por ambiente, dois schemas donos de si mesmos (ninguém loga
neles) e duas tabelas no schema de log. A API (schema `_APP`) recebe só o que precisa:

| Onde | Tabela | A API pode |
|---|---|---|
| `_LOGIN` | `USUARIO`, `PASSKEY`, `CONVITE`, `CODIGO_RECUPERACAO` | ler, criar, alterar |
| `_LOGIN` | `PARAMETRO_SEGURANCA` | **só ler** (mudança no banco vai sozinha para o `LOG_SEGURANCA`) |
| `_SESSAO` | `TOKEN`, `DESAFIO`, `BLOQUEIO_IP` | ler, criar, alterar (**não apaga**: quem apaga o vencido é o job `KAWASHI_LIMPEZA_SESSAO_JOB`, todo dia às 3h30) |
| `_LOG` | `TENTATIVA_LOGIN`, `LOG_SEGURANCA` | só inserir e ler |

Nenhum `DELETE`. Do banco não sai nada que sirva para entrar: das passkeys só há a chave **pública**;
de token, convite e código de recuperação, só o SHA-256 (e, desde o passo 20, da senha só o hash
Argon2id). A conta de **migração** da API não recebe
nada: não enxerga nem os e-mails nem as chaves. A chave `USUARIO.PESSOA_ID → PESSOA` cruza schemas e
só pode existir depois que a migração da API cria a `PESSOA`: por isso quem a liga é a procedure
`SYS.KAWASHI_LIGAR_LOGIN_PESSOA`, chamada pelo `afterMigrate.sql` da API e executável só pelos schemas
de ambiente (nem o DBA a enxerga).

Fora do banco, a API só atende o **BFF** (repositório `bff-banco-usp`, o servidor do site): todo
pedido leva um segredo compartilhado, e o token fica guardado no BFF, nunca no navegador. Ver
`tabelas-api-banco-usp/docs/api-e-regras.md`, "Login".

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    APP["<b>API</b><br/>schema _APP"]:::servico
    MIG["<b>conta de migração</b>"]:::servico
    J["<b>job de limpeza</b><br/>todo dia, 3h30"]:::servico
    U[("<b>LOGIN</b><br/>USUARIO, PASSKEY,<br/>CONVITE, códigos")]:::dado
    P[("<b>LOGIN</b><br/>PARAMETRO_<br/>SEGURANCA")]:::dado
    T[("<b>SESSAO</b><br/>TOKEN,<br/>DESAFIO")]:::dado
    L[("<b>LOG</b><br/>LOG_SEGURANCA")]:::dado

    APP -- "lê, cria,<br/>altera" --> U
    APP -- "só lê" --> P
    APP -- "lê, cria, altera;<br/>não apaga" --> T
    APP -- "só insere<br/>e lê" --> L
    P -- "mudança<br/>vira linha" --> L
    J -- "apaga<br/>o vencido" --> T
    MIG -. "não alcança" .-x U

    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
```

**Hora em UTC.** As colunas de hora são `TIMESTAMP` sem fuso, gravadas e comparadas com
`SYS_EXTRACT_UTC(SYSTIMESTAMP)`. Comparar com `SYSTIMESTAMP` faz o Oracle ler a coluna no fuso da
sessão de quem consulta; com a API em −05:00, um token vencido valia mais 5 horas (achado 31).

### 2.6 Autorização multiempresa: perfis, vínculos e o log das trocas de cargo

**Em uma frase:** o cargo é do vínculo da pessoa com a empresa, e as regras de cargo valem no próprio banco.

`14_autorizacao.sql` acrescenta ao `_LOGIN` de cada ambiente o que diz o que cada usuário pode fazer
e em quais empresas, e o `LOG_PERMISSAO` ao schema de log. A API recebe:

| Tabela | A API pode |
|---|---|
| `PERFIL_PERMISSAO`, `USUARIO_EMPRESA` | ler, criar, alterar (**sem `DELETE`**: tirar permissão ou acesso é desativar) |
| `PERFIL` | ler, criar e alterar só `NOME`, `DESCRICAO`, `ATIVO` e `ATUALIZADO_POR` (`16_endurecimento.sql`): mudar de empresa ou virar fixo, nunca |
| `PERMISSAO`, `ADMIN_PLATAFORMA` | **só ler**: ninguém cria permissão nem se promove a administrador da plataforma pela API |
| `LOG_PERMISSAO` | **só ler**: quem grava são os gatilhos do `_LOGIN` |

São 18 permissões. Além das ações (ver, gerenciar), há uma por **dado** das pessoas (documento, contatos,
endereços, cargo e participação) e uma por **tipo** de pessoa: é com elas que o administrador da empresa escolhe o
que cada cargo vê. Quem esconde o dado é a API ([`api-e-regras.md`](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/api-e-regras.md#o-que-cada-cargo-vê-das-pessoas)).
Permissão nova num banco em uso pode **herdar**: no momento em que nasce, vai para os perfis que já viam aquele
dado. Isso acontece uma vez só; rodar o script de novo não devolve o que o administrador tirou.

As regras de cargo ficam no **banco**, para valerem mesmo para quem contorna a API. Apagar é recusado até para
o DBA (ORA-20116): tirar um cargo ou uma permissão é desativar a linha, e isso vai para o `LOG_PERMISSAO`:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    API["<b>API</b><br/>informa o autor:<br/>USUARIO:id"]:::servico -- "cria ou<br/>altera" --> UE[("<b>USUARIO_EMPRESA</b><br/>o cargo de cada um")]:::dado
    DBA["<b>DBA</b><br/>direto no banco"]:::pessoa -- "altera" --> UE
    DBA -. "tenta apagar" .-> X0["recusa<br/>ORA-20116"]:::ruim
    PP[("<b>PERFIL_PERMISSAO</b><br/>o que o cargo pode")]:::dado

    UE --> T1{"autor e cargo<br/>válidos?"}:::pergunta
    UE --> T4{"o autor pode<br/>mexer neste cargo?"}:::pergunta
    PP --> T4
    UE --> T2{"sobrou um<br/>administrador?"}:::pergunta
    PP --> T3{"o cargo não<br/>é o fixo?"}:::pergunta
    T1 -- não --> X1["recusa<br/>ORA-20104, 20109, 20110"]:::ruim
    T1 -- sim --> LOG[("<b>LOG_PERMISSAO</b><br/>de, para, quem, quando")]:::dado
    T4 -- não --> X4["desfaz tudo<br/>ORA-20108, 20117, 20118"]:::ruim
    T2 -- não --> X2["desfaz tudo<br/>ORA-20103"]:::ruim
    T3 -- não --> X3["recusa<br/>ORA-20107"]:::ruim
    T3 -- sim --> LOG2[("<b>LOG_PERMISSAO</b><br/>permissão posta<br/>ou tirada")]:::dado

    classDef pessoa fill:#cfe0ff,stroke:#2f5fb3,color:#10254a
    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef dado fill:#ddd0fb,stroke:#6b46b8,color:#28174e
    classDef pergunta fill:#fff6c2,stroke:#a88400,color:#332900
    classDef ruim fill:#ffc9c2,stroke:#b42318,color:#47120d
```

- **Autor e cargo válidos:** o autor foi informado, o perfil está ativo e o vínculo não mudou de usuário nem
  de empresa. É conferido linha a linha.
- **Sobrou um administrador:** no fim do comando, a empresa ainda precisa ter um `ADMINISTRADOR` ativo; o
  gatilho trava esse perfil enquanto confere.
- **O cargo não é o fixo:** o `ADMINISTRADOR` tem todas as permissões, sem linha nenhuma, e não se altera.
- **O autor pode mexer neste cargo:** vale para o que vem da API com `USUARIO:<id>`; script e DBA passam (e ficam
  no log). A procedure `CONFERIR_AUTOR`, que ninguém chama de fora, confere no fim do comando:
  - o `ADMINISTRADOR` da empresa pode tudo;
  - os outros precisam da liberação que só ele dá: `USUARIO_GERENCIAR` para dar e tirar acesso,
    `PERFIL_GERENCIAR` para os cargos. Sem ela, ou de fora da empresa: `ORA-20117`;
  - com ela, só mexem em cargo que não é fixo, não tem liberação e não pode nada que o do autor não possa
    (`ORA-20118`). O próprio cargo nunca passa nessa conta: ninguém se promove;
  - liberação (`PERMISSAO.SO_ADMIN_LIBERA`), só o `ADMINISTRADOR` dá ou tira (`ORA-20108`);
  - o administrador da plataforma entra só para a empresa nascer: enquanto ela não tem administrador.

  **O limite dela:** quem diz o autor é a API. A procedure segura um defeito na API (uma rota que esqueça de
  conferir), não uma API invadida, que poderia informar outro usuário ou se dizer um script. Para isso ficam as
  travas que não dependem do autor (2.8) e o `LOG_PERMISSAO`, que a API não consegue alterar.

  O mesmo vale para convidar e para cancelar um convite (`18_convite_de_vinculo.sql`). O aceite grava o vínculo
  em nome de quem convidou: se ele não pode mais dar aquele cargo, o convite deixou de valer.

Quem fez cada mudança: pela API, ela é obrigada a informar `USUARIO:<id>` (ou `SCRIPT:<nome>` nos
scripts), senão a gravação é recusada; direto no banco, o gatilho grava a conta de quem está
conectado (a pessoa, quando entra por proxy), e o que veio escrito é ignorado. O perfil do vínculo é
da mesma empresa por chave estrangeira composta. As chaves para `EMPRESA` (que é criada pelo Flyway
da API) e o painel `V_USUARIO_ACESSOS` são feitos pela procedure `SYS.KAWASHI_LIGAR_AUTORIZACAO`,
chamada pelo `afterMigrate.sql` da API, como a do login.

O **administrador da plataforma** (`ADMIN_PLATAFORMA`) cria empresas novas pela API, mas não
enxerga os dados delas. O papel só se concede com `infra/scripts/conceder-admin-plataforma.ps1`,
pela conta do engenheiro: o gatilho grava quem concedeu e manda a concessão (e a revogação) para o
`LOG_SEGURANCA`.

### 2.7 Termos de uso e política de privacidade (LGPD)

**Em uma frase:** fica guardado qual texto cada pessoa aceitou, quando e de onde, e ninguém altera isso depois.

`15_aceite_de_termos.sql` guarda a prova do consentimento: qual texto a pessoa aceitou, quando e de
onde.

| Tabela | O que guarda | A API pode |
|---|---|---|
| `TERMO` | cada versão publicada de cada documento (`TERMOS_DE_USO`, `POLITICA_DE_PRIVACIDADE`), com o texto e o SHA-256 dele; vale a mais recente | **só ler** |
| `ACEITE_TERMO` | quem aceitou qual versão, quando (hora do banco) e de qual IP; uma linha por usuário e versão | ler e **só inserir** |

Os gatilhos garantem: o hash e quem publicou são postos pelo banco; termo publicado não muda nem sai,
nem pelo DBA (ORA-20111); a hora do aceite é a do servidor; e cada aceite vai sozinho para o
`LOG_SEGURANCA` (`TERMO_ACEITO`). Versão nova só com `infra/scripts/publicar-termo.ps1`, que confere
se o hash calculado pelo banco é o do arquivo. Com versão nova publicada, a API recusa (403) as
rotas de negócio de quem ainda não aceitou.

### 2.8 Endurecimento da revisão de segurança

**Em uma frase:** mesmo invadida, a API não transforma um cargo em ADMINISTRADOR nem o leva para outra empresa, não troca o e-mail de ninguém e não desfaz a revogação de uma sessão.

`16_endurecimento.sql` fecha o que uma API comprometida conseguiria a mais do que a API normal: no
`PERFIL`, `UPDATE` só no nome, na descrição e na situação (nada de `FIXO` ou `EMPRESA_ID`); no `USUARIO`, `UPDATE` só na coluna `ATIVO` (nada de trocar handle ou e-mail;
o passo 20 acrescentou as colunas da senha, do 2FA e dos identificadores, e o `16` passou a revogar o
`UPDATE` da tabela inteira só se ele ainda existir, para uma nova execução não apagar essas permissões
por coluna); e o gatilho `TOKEN_IMUTAVEL_TRG` impede, até para o DBA, desrevogar um token, aumentar o teto dele ou
trocar dono, empresa, escopo ou hash (ORA-20112).

### 2.9 Convite por e-mail, confirmação com passkey e IPv6 por bloco

**Em uma frase:** o segredo do convite vai para o e-mail da própria pessoa, e operação sensível pede confirmação recente.

`17_email_e_confirmacao.sql` dá ao banco o que ele precisa para os achados 1, 4, 5, 8 e 11 da revisão:

| Coluna ou regra | Para quê | Quem garante |
|---|---|---|
| `CONVITE.ENVIADO_POR_EMAIL` | o segredo foi para o e-mail da própria pessoa, não para quem pediu | não muda depois de criado (ORA-20113) |
| `USUARIO.EMAIL_CONFIRMADO_EM` | usar um convite que chegou por e-mail prova que a caixa é da pessoa | o gatilho `CONVITE_CONFIRMA_EMAIL_TRG` grava; a API não tem `UPDATE` nessa coluna |
| `TOKEN.VERIFICADO_EM` | a última vez que a pessoa se confirmou na sessão (com a passkey ou, desde o passo 20, com a senha e o código do 2FA); operação sensível exige que seja de menos de `CONFIRMACAO_MINUTOS` | o `TOKEN_IMUTAVEL_TRG`: só para a frente, nunca no futuro, nem pelo DBA (ORA-20112) |
| desafio `CONFIRMACAO` | a cerimônia de confirmação, presa ao usuário da sessão | `CK_DESAFIO_FINALIDADE` e `CK_DESAFIO_CADASTRO` |
| `TENTATIVA_LOGIN.IP_GRUPO` | contar as falhas pelo IPv4 ou pelo bloco /64 do IPv6 | a API calcula; o `BLOQUEIO_IP` guarda o grupo |

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
sequenceDiagram
    autonumber
    box rgb(207, 224, 255)
        participant N as Navegador
    end
    box rgb(191, 234, 228)
        participant B as BFF
        participant A as API
    end
    box rgb(221, 208, 251)
        participant D as Banco
    end

    rect rgb(246, 248, 251)
        Note over N,D: 1. A API segura o pedido
        N->>B: pedido sensível (ex.: trocar cargo)
        B->>A: com o token da sessão
        A->>D: TOKEN.VERIFICADO_EM é recente?
        D-->>A: não
        A-->>N: 403 com confirmar: true
    end

    rect rgb(246, 248, 251)
        Note over N,D: 2. A pessoa confirma
        N->>B: POST /bff/auth/confirmar/opcoes
        B->>A: repassa
        A-->>N: desafio CONFIRMACAO, só para as passkeys desta conta
        Note over N: digital, rosto ou PIN
        N->>B: POST /bff/auth/confirmar com a assinatura
        B->>A: confere a assinatura e que a passkey é desta conta
        A->>D: VERIFICADO_EM = agora e PASSKEY_CONFIRMADA no LOG_SEGURANCA
        A-->>N: 204
    end

    rect rgb(246, 248, 251)
        Note over N,D: 3. O mesmo pedido, de novo
        N->>B: repete o pedido sensível
        B->>A: agora passa
    end
```

### 2.10 Convite de vínculo: dar acesso a quem já tem conta em outra empresa

**Em uma frase:** quem já tem conta só entra em outra empresa se aceitar, e fica registrado quem convidou.

`18_convite_de_vinculo.sql`. O administrador de uma empresa convida quem já tem conta; nada muda até a
própria pessoa aceitar, entrando na conta dela. O passo a passo está desenhado em
[Uma identidade, várias empresas](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md#10-uma-identidade-várias-empresas).
Aqui fica o que o **banco** garante: a hora é a dele, pela API só o convidado consegue aceitar, e o convite e a
resposta vão sozinhos para o `LOG_PERMISSAO` e o `LOG_SEGURANCA`.

| O que fica registrado | Onde | Pode mudar? |
|---|---|---|
| quem convidou, empresa, cargo, IP e hora do convite | `CONVITE_VINCULO` | não, nem pelo DBA (ORA-20114) |
| a resposta: aceito, recusado ou cancelado, por quem, quando, de qual IP | `CONVITE_VINCULO` | uma vez só |
| o acesso que veio do convite | `USUARIO_EMPRESA.CONVITE_VINCULO_ID` | aponta para o convite |
| a história | `LOG_PERMISSAO` (por quem) e `LOG_SEGURANCA` (com o IP) | encadeados por hash, só recebem linhas |

Para achar quem convidou alguém: `USUARIO_EMPRESA` → `CONVITE_VINCULO_ID` → `CONVIDADO_POR`, `IP_ORIGEM`
e `CRIADO_EM`; ou o `LOG_PERMISSAO` da empresa (evento `VINCULO_CONVIDADO`), que a área do administrador
mostra.

### 2.11 VPD: a equipe de Infra não vê linha de negócio

**Em uma frase:** quem é da Infra administra o banco, mas toda consulta dele aos cadastros volta vazia.

`19_vpd_infra.sql`. A política `KAWASHI_INFRA_NAO_VE` (função `SYS.KAWASHI_VPD_NEGOCIO`) está nas tabelas
de negócio (`EMPRESA`, `FILIAL`, `PESSOA`, `CONTATO`, `ENDERECO`) de cada ambiente que as tem. Quando quem
está na sessão, por proxy ou direto, é uma pessoa de perfil Infra ou EstagiarioInfra no cadastro de contas,
o Oracle acrescenta `1 = 0` a toda consulta, inclusão, alteração e exclusão; o mesmo vale para qualquer job.
Para todo o resto, nada muda.

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
flowchart TB
    Q(["consulta em PESSOA"]):::pessoa --> J{"é um job<br/>(BG_JOB_ID)?"}:::pergunta
    J -- sim --> N["acrescenta <b>1 = 0</b><br/>0 linhas, 0 alterações"]:::ruim
    J -- não --> P["<b>quem é a pessoa?</b><br/>quem entrou por proxy<br/>(PROXY_USER) ou, sem<br/>proxy, a própria conta"]:::servico
    P --> C{"no cadastro de contas,<br/>é Infra ou<br/>EstagiarioInfra?"}:::pergunta
    C -- sim --> N
    C -- não --> S["sem filtro"]:::bom

    classDef pessoa fill:#cfe0ff,stroke:#2f5fb3,color:#10254a
    classDef servico fill:#bfeae4,stroke:#0b7c70,color:#08302b
    classDef pergunta fill:#fff6c2,stroke:#a88400,color:#332900
    classDef bom fill:#bdecc9,stroke:#1a7f37,color:#0c2f18
    classDef ruim fill:#ffc9c2,stroke:#b42318,color:#47120d
```

- **Job também é barrado.** Quem entra por proxy pode criar um job, e o job roda sem `PROXY_USER`: seria
  um jeito de fugir do filtro. Nenhum job do sistema precisa ler cadastro.
- **O que o VPD não faz.** Ele filtra linhas, não comandos: `TRUNCATE`, `DROP` e `CREATE TRIGGER`, para quem
  tem o schema do ambiente, não passam por ele (ficam na auditoria de DDL). E não separa uma empresa da
  outra: esse isolamento é da API.
- Olha a pessoa (`PROXY_USER` ou, sem proxy, a conta da sessão), e não as roles: entrando por proxy, a sessão tem as roles do schema do
  ambiente, não as da pessoa.
- Não passam pelo filtro: o `SYS` e quem tiver `EXEMPT ACCESS POLICY` (conceder isso é DDL e fica no
  audit de DDL).
- A política é posta por `SYS.KAWASHI_LIGAR_VPD`, chamada aqui e pelo `afterMigrate.sql` da API, que é
  quem cria as tabelas.

A pesquisa que levou a isso (e aos outros temas: enclaves, criptografia homomórfica, marca d'água) está
em [`pesquisa-protecoes-avancadas.md`](pesquisa-protecoes-avancadas.md).

### 2.12 Login por senha, 2FA e computador de confiança

**Em uma frase:** a senha e o 2FA entram ao lado da passkey, e o banco só guarda hash ou valor cifrado.

`20_login_por_senha.sql` (25/11/2026, idempotente, nos 6 ambientes). Num computador sem Windows Hello e
sem Bluetooth, a janela de passkey do Windows só oferecia uma chave USB, e entrar ficava difícil demais.
A passkey continua disponível e continua sendo a forma mais forte; a senha entra ao lado, com 2FA por
app autenticador (opcional, mas obrigatório para administrador que entra com senha). As regras da
senha (Argon2id, bloqueio da conta, 2FA) ficam na API; o banco guarda e trava o que precisa:

| Onde | O que | Quem garante |
|---|---|---|
| `USUARIO.SENHA_HASH`, `SENHA_ALTERADA_EM` | a senha, só como hash Argon2id; a hora da troca | `CK_USUARIO_SENHA` (só o formato `$argon2id$v=19$m=...`); a hora é posta pelo gatilho `USUARIO_CREDENCIAIS_TRG` |
| `USUARIO.TOTP_SEGREDO_CIFRADO`, `TOTP_ATIVADO_EM`, `TOTP_ULTIMO_PASSO` | o 2FA: segredo cifrado pela API, quando foi ativado, o último código usado | `CK_USUARIO_TOTP` (só cifrado); a hora da ativação é a do banco (gatilho) |
| `USUARIO.NOME_USUARIO`, `TELEFONE_CIFRADO`, `TELEFONE_INDICE`, `LOGIN_POR_TELEFONE` | identificadores opcionais | únicos (`UK_USUARIO_NOME_USUARIO`, `UK_USUARIO_TELEFONE`); formato (`CK_USUARIO_NOME_USUARIO`, `CK_USUARIO_TELEFONE`); login pelo celular só com 2FA (`CK_USUARIO_TELEFONE_2FA`) |
| `_SESSAO.DISPOSITIVO_CONFIAVEL` | o computador de confiança, que dispensa o código do 2FA por `DISPOSITIVO_CONFIAVEL_DIAS` (30); só o SHA-256 do segredo | o gatilho `DISPOSITIVO_CONFIAVEL_TRG`: dono, segredo, origem e criação não mudam, o prazo não aumenta, revogado não volta, nem pelo DBA (ORA-20115) |
| `LOG_SEGURANCA` | `SENHA_ALTERADA`, `TOTP_ATIVADO`, `TOTP_DESATIVADO`, `IDENTIFICADOR_ALTERADO`, `DISPOSITIVO_CONFIADO`, `DISPOSITIVO_REVOGADO` | os gatilhos gravam sozinhos (o `_SESSAO` ganhou `INSERT` no `LOG_SEGURANCA` para isso); `CONTA_BLOQUEADA` e `SENHA_CONFIRMADA` vêm da API |

**O que a API pode alterar**

- No `USUARIO`, só `ATIVO` e as colunas acima; nunca o `HANDLE` nem o e-mail.
- No `DISPOSITIVO_CONFIAVEL`, lê, cria e só altera `ULTIMO_USO_EM` e `REVOGADO_EM`, sem `DELETE`.

**O que entrou nas listas de valores aceitos**

| Lista | Valores novos |
|---|---|
| Convite | `REDEFINIR_SENHA` |
| Desafio | `SEGUNDO_FATOR` |
| Tentativa de login | `SENHA` e `SEGUNDO_FATOR`; motivos `SENHA_INVALIDA`, `CODIGO_2FA_INVALIDO`, `CONTA_BLOQUEADA` |
| Escopo do token | `CONFIGURAR_2FA` |
| Revogação do token | `SENHA_ALTERADA`, `TOTP_ATIVADO` |
| Parâmetros (agora são 16) | `SENHA_MIN_CARACTERES`, `CONTA_MAX_FALHAS`, `CONTA_BLOQUEIO_MINUTOS`, `DISPOSITIVO_CONFIAVEL_DIAS`, `REDEFINICAO_SENHA_MINUTOS` |

Os eventos e os motivos de revogação ficam nas listas únicas do `14_autorizacao.sql`. Testado em
`infra/tests/caixa-preta/Test-LoginPorSenha.ps1`.


O caminho do login está desenhado em
[Decisão do login por risco](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md#6-decisão-do-login-por-risco)
e em [Login com senha, código e confiança](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md#7-login-com-senha-código-e-confiança-no-computador).

**Próxima etapa:** 2FA obrigatório também para as contas do banco da equipe (programadores, infra,
estagiários), ainda em desenho.

## 3. Como uma pessoa nova recebe acesso (onboarding via Vault)

Nenhuma senha do **banco** passa por chat, e-mail ou arquivo de texto neste fluxo. A única que alguém repassa
é a temporária do Vault, por canal privado, e a pessoa deve trocá-la:

```mermaid
%%{init: {"theme": "base", "themeVariables": {"primaryColor": "#eef2f7", "primaryBorderColor": "#5d6b7c", "primaryTextColor": "#10161d", "textColor": "#10161d", "titleColor": "#10161d", "tertiaryColor": "#ffffff", "tertiaryTextColor": "#10161d", "lineColor": "#7d8ca0", "edgeLabelBackground": "#eef2f7", "clusterBkg": "#f6f8fb", "clusterBorder": "#9aa8b8", "actorBkg": "#ffffff", "actorBorder": "#5d6b7c", "actorTextColor": "#10161d", "actorLineColor": "#7d8ca0", "signalColor": "#5d6b7c", "signalTextColor": "#10161d", "sequenceNumberColor": "#ffffff", "noteBkgColor": "#dfe5ec", "noteBorderColor": "#5d6b7c", "noteTextColor": "#10161d"}, "flowchart": {"subGraphTitleMargin": {"top": 4, "bottom": 16}}, "sequence": {"wrap": true, "width": 190, "actorMargin": 30}}}%%
sequenceDiagram
    autonumber
    box rgb(207, 224, 255)
        participant Admin as Engenheiro
    end
    box rgb(191, 234, 228)
        participant Script as create-team-member
    end
    box rgb(221, 208, 251)
        participant Oracle as kawashi-oracle
        participant Vault as kawashi-vault
    end
    box rgb(207, 224, 255)
        participant Pessoa as Novo integrante
    end

    rect rgb(246, 248, 251)
        Note over Admin,Pessoa: 1. O script cria os acessos
        Admin->>Script: roda com o nome e o perfil
        Script->>Oracle: cria usuário + senha aleatória temporária
        Script->>Oracle: concede acesso do perfil (CONNECT THROUGH / roles)
        Script->>Vault: cria o login pessoal e a policy só dele
        Script->>Vault: guarda a senha do Oracle em onboarding/USUARIO
        Script-->>Admin: mostra só login + senha TEMPORÁRIA do Vault
        Admin->>Pessoa: repassa login + senha do Vault (canal privado)
    end

    rect rgb(246, 248, 251)
        Note over Admin,Pessoa: 2. A pessoa troca a senha do Oracle
        Pessoa->>Vault: login com usuário/senha temporária
        Pessoa->>Vault: lê onboarding/USUARIO (senha temporária do Oracle)
        Pessoa->>Oracle: conecta com essa senha temporária
        Oracle-->>Pessoa: recusa e força escolher senha nova (PASSWORD EXPIRE)
        Pessoa->>Oracle: define a senha definitiva
        Pessoa->>Vault: guarda a senha definitiva em engineers/USUARIO
        Pessoa->>Vault: deleta o segredo onboarding/USUARIO (já cumpriu a função)
    end
```

**O que prestar atenção aqui:**
- O admin nunca vê a senha definitiva do Oracle — só a temporária, que expira no primeiro uso.
- A senha definitiva nunca "passa" pelo Vault de forma automática — o próprio Oracle não avisa
  ninguém quando alguém troca a própria senha, então guardar ela de volta no cofre é uma ação
  manual e voluntária da pessoa (Passo 4 do
  [guia de onboarding](onboarding-novo-membro.md)).
- Cada pessoa só enxerga seu próprio espaço no Vault (`onboarding/<usuário>` e
  `engineers/<usuário>`) — a policy criada pelo script restringe isso.

## Documentos relacionados

- [`diagramas.md`](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/diagramas.md) (repositório
  da API) — o sistema inteiro em 12 temas, com legenda: contexto, login por risco, sessão, trilha, ameaças.
- [`avaliacao.md`](https://github.com/caioteixeir4/tabelas-api-banco-usp/blob/main/docs/avaliacao.md) (repositório da
  API) — como a arquitetura é avaliada, com cenários e a trilha como evidência.
- [`resumo-visual.html`](resumo-visual.html) — resumo de uma página do repositório inteiro (abrir no
  navegador).
- [`criar-novo-usuario.md`](criar-novo-usuario.md) — guia do administrador para criar acesso
  (inclui a conta da API).
- [`onboarding-novo-membro.md`](onboarding-novo-membro.md) — guia de quem está recebendo acesso.
- [`../oracle-init/09_environments.sql`](../oracle-init/09_environments.sql) — implementação
  dos ambientes/schemas e o racional completo de cada decisão.
- [`../oracle-init/11_schema_log.sql`](../oracle-init/11_schema_log.sql) — schema de log da
  aplicação por ambiente: tabelas, gatilho de encadeamento, view de conferência e permissões.
- [`../../README.md`](../../README.md) — visão geral do projeto e roadmap.
