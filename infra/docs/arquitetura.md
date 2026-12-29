# Arquitetura da Infraestrutura Kawashi

Este documento existe pra dar uma visão de "olho de pássaro" do projeto — como as peças se
conectam — sem precisar ler todos os scripts. Cada diagrama vem acompanhado de uma explicação
do que ele mostra e por quê está desenhado assim.

## 1. Containers e rede

O ambiente local roda cinco containers Docker numa rede privada. O banco, o Vault e o e-mail de teste
sobem com `docker compose up -d`; a API e o site, com o perfil `apps`. O que é publicado sai em portas
**só desta máquina** (`127.0.0.1`), nunca para a rede; a API não é publicada:

```mermaid
flowchart TB
    NAV["Navegador"]
    TIME["Time, com conta própria<br/>(SQL Developer, DBeaver)"]
    INIT["infra/oracle-init/*.sql<br/>01 a 20, só no 1º boot"]
    PS["infra/scripts/*.ps1<br/>(docker exec)"]

    subgraph Rede["kawashi-net (rede Docker privada)"]
        BFF["<b>kawashi-bff</b><br/>site e sessão<br/>127.0.0.1:9090"]
        API["<b>kawashi-api</b><br/>regras de negócio e login<br/><i>sem porta publicada</i>"]
        MAIL["<b>kawashi-mailpit</b><br/>e-mail de teste<br/>127.0.0.1:8025 (página)<br/>127.0.0.1:1025 (SMTP)"]
        ORA[("<b>kawashi-oracle</b><br/>Oracle Database Free<br/>127.0.0.1:1521")]
        VAU[("<b>kawashi-vault</b><br/>Vault, modo dev (memória)<br/>127.0.0.1:8200")]
    end

    V1[/"volume kawashi-oracle-dados<br/>o banco"/]
    V2[/"volume kawashi-oracle-carteira<br/>a chave do TDE"/]

    NAV --> BFF
    BFF -- "segredo do BFF + token" --> API
    API -- "AES-256 + SHA-256,<br/>por proxy" --> ORA
    API --> MAIL
    TIME -- "1521, cifrado" --> ORA
    TIME -- "8200" --> VAU
    PS --> ORA
    PS --> VAU
    INIT -.-> ORA
    ORA --- V1
    ORA --- V2
```

**O que prestar atenção aqui:**
- Os containers só se enxergam pelo nome (`kawashi-oracle`, `kawashi-vault`...) porque estão na mesma
  rede Docker (`kawashi-net`). É assim que a API alcança o banco sem saber IP nenhum.
- **Portas só na máquina local.** O `docker-compose.yml` publica tudo em `127.0.0.1`. Sem o IP na frente, o Docker publica em todas as interfaces, e qualquer um no
  mesmo Wi-Fi alcança o Oracle e o Vault (este em HTTP puro e aceitando o token root, no modo dev).
  Quem precisa acessar de outra máquina vem por VPN ou túnel SSH, não pela rede aberta. A
  `rotina-diaria.ps1` confere o container **ao vivo** todo dia e acusa porta exposta.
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
  precisa rodar de novo toda vez que o container é recriado (ver
  [`infra/oracle-init/09_environments.sql`](../oracle-init/09_environments.sql) e o README
  para o que muda quando isso for para produção/AWS).

### 1.1 A ordem em que as peças nascem

Cada etapa usa algo que a anterior criou. Pular uma é a causa mais comum de erro num ambiente novo:

```mermaid
flowchart LR
    A["<b>docker compose up</b><br/>20 scripts: contas, perfis,<br/>schemas, gatilhos, auditoria"]
    B["<b>vault-init</b><br/>cofre e logins"]
    C["<b>enable-tde</b><br/>disco cifrado"]
    D["<b>apply-network-hardening</b><br/>conexão cifrada"]
    E["<b>create-api-account</b> (2x)<br/>execução e migração,<br/>e o .env da API"]
    F["<b>1ª subida da API</b><br/>Flyway cria os cadastros"]
    G["<b>afterMigrate</b><br/>KAWASHI_LIGAR_LOGIN_PESSOA<br/>KAWASHI_LIGAR_VPD"]
    H["<b>criar-usuario</b> (API)<br/>primeira pessoa"]
    I["<b>conceder-admin-plataforma</b><br/>quem cria empresas"]
    A --> B --> C --> D --> E --> F --> G --> H --> I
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
flowchart LR
    subgraph Pessoas["Perfis de pessoas"]
        EstagiarioDev["🧑‍🎓 EstagiarioDev"]
        EstagiarioInfra["🧑‍🔧 EstagiarioInfra"]
        Desenvolvedor["👩‍💻 Desenvolvedor"]
        Infra["🛠️ Infra"]
        QA["🔍 QA / HomologViewer"]
        Engenheiro["👑 Engenheiro do projeto
        (ENGINEER_USER, privilégio DBA)"]
    end

    subgraph Ambientes["Schemas de ambiente (KAWASHI_ENV_*)"]
        TesteDev[("TESTE_DEV")]
        TesteInfra[("TESTE_INFRA")]
        Dev[("DESENVOLVIMENTO")]
        InfraEnv[("INFRA")]
        Homolog[("HOMOLOGAÇÃO")]
        Prod[("PRODUÇÃO")]
    end

    EstagiarioDev -- "CONNECT THROUGH" --> TesteDev
    EstagiarioInfra -- "CONNECT THROUGH" --> TesteInfra
    Desenvolvedor -- "CONNECT THROUGH" --> Dev
    Desenvolvedor -- "CONNECT THROUGH" --> Homolog
    Infra -- "CONNECT THROUGH" --> InfraEnv
    Infra -- "CONNECT THROUGH" --> Homolog
    QA -- "SELECT (somente leitura)" --> Homolog
    Engenheiro -- "escreve manualmente, 1x/mês,
    só o que foi validado" --> Prod

    TesteDev -. "promoção (PR)" .-> Dev
    TesteInfra -. "promoção (PR)" .-> InfraEnv
    Dev -.-> Homolog
    InfraEnv -.-> Homolog
    Homolog -. "promoção mensal
    curada pelo engenheiro" .-> Prod
```

**O que prestar atenção aqui:**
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

## 2.1 Schema de log da aplicação, um por ambiente

Além do schema do ambiente, cada um dos 6 ambientes tem um schema `KAWASHI_ENV_<AMBIENTE>_LOG`, criado
em [`11_schema_log.sql`](../oracle-init/11_schema_log.sql), com os logs da API. O exemplo usa
TESTE_DEV:

```mermaid
flowchart LR
    API["Conta de EXECUCAO da API<br/>(proxy em KAWASHI_ENV_TESTE_DEV_APP)"]
    subgraph Env["KAWASHI_ENV_TESTE_DEV"]
        Cad["tabelas de cadastro<br/>(criadas pela conta de MIGRACAO, via Flyway)"]
    end
    subgraph Log["KAWASHI_ENV_TESTE_DEV_LOG — ninguém loga aqui"]
        Alt["LOG_ALTERACAO<br/>numerada e encadeada por hash"]
        Ace["LOG_ACESSO"]
        Cadeia["LOG_CADEIA<br/>(controle interno)"]
        Trg["gatilho: ORDEM, hora do servidor, HASH"]
    end

    API -- "só lê e grava linhas" --> Cad
    API -- "só INSERT e SELECT" --> Alt
    API -- "só INSERT e SELECT" --> Ace
    API -. "sem privilégio nenhum" .-> Cadeia
    Trg --> Alt
    Trg --> Cadeia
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

## 2.2 Regras neste repositório, tabelas em outro

Este repositório guarda as **regras** do banco: hardening, ambientes, RBAC, auditoria,
onboarding, Vault e a suíte de testes. As **tabelas de negócio** e a API do banco vivem no
repositório `tabelas-api-banco-usp`. Motivo: ciclos de vida diferentes (regra muda pouco e com
revisão pesada; tabela muda toda semana) e donos diferentes (Infra/SecOps é dono da regra, Dev é
dono da tabela).

```mermaid
flowchart LR
    subgraph Regras["Este repositório — regras do banco"]
        R1["🔒 Hardening, auditoria e trilha de segurança
        (4 tabelas de controle: IPs, ferramentas, log, fallback)"]
        R2["🧭 Ambientes, RBAC e proxy
        (quem alcança o quê)"]
        R3["🧾 Schemas LOG, LOGIN e SESSAO
        (a API usa, mas não é dona)"]
    end

    subgraph Tabelas["tabelas-api-banco-usp"]
        T1["📋 Cadastros
        EMPRESA, FILIAL, PESSOA, CONTATO, ENDERECO"]
        T2["🔑 Uso do login e da autorização
        (as tabelas são criadas aqui)"]
        T3["🔌 API do banco"]
    end

    Tabelas -- "roda dentro dos schemas de" --> R2
    T3 -- "registra em" --> R3
    T2 -- "lê e grava, sem apagar" --> R3
```

**O que prestar atenção aqui:**
- Só três coisas com tabela ficam aqui: as **4 tabelas de controle** de segurança
  (`KAWASHI_ALLOWED_IPS`, `KAWASHI_FORBIDDEN_TOOLS`, `KAWASHI_SECURITY_LOG` e o fallback, em
  `03`), as **tabelas de log da aplicação** do `11` (seção 2.1) e as do **login, da autorização e da
  sessão** (`13` a `20`, seções 2.5 a 2.12). O motivo é o mesmo nas três: quem cria a tabela é dono dela,
  e a API não pode ser dona do que a vigia.
- Criar uma conta de banco (pessoa ou API) **não depende de nenhuma tabela de negócio**: a
  identidade vive no dicionário do Oracle (`DBA_USERS`, `DBA_PROXIES`) e a senha no Vault. As
  únicas tabelas tocadas no caminho são as 4 de controle de segurança: os triggers de auditoria
  gravam em `KAWASHI_SECURITY_LOG` e o de logon lê `KAWASHI_ALLOWED_IPS`/`KAWASHI_FORBIDDEN_TOOLS`.
  O `USUARIO` do schema `LOGIN` é o usuário do **site** — outro conceito, que nunca é
  uma conta de banco.
- **Dois logs diferentes, de propósito.** `KAWASHI_SECURITY_LOG` é a trilha do **banco** (quem
  conectou, quem criou tabela, quem recebeu privilégio). `LOG_ALTERACAO`/`LOG_ACESSO` são os logs
  da **aplicação** (qual cadastro mudou, qual chamada a API recebeu).
- **Nada se perdeu.** A tag git `dominio-completo-pre-separacao` (commit `cadb773`) guarda o
  repositório inteiro como estava antes da separação. Para ler qualquer arquivo de lá:
  `git show dominio-completo-pre-separacao:infra/oracle-init/12_exemplo_dominio_kawashi_core.sql`.

## 2.3 A API entra pelo mesmo caminho das pessoas

A aplicação não usa uma conta solta: ela entra num ambiente por *proxy authentication*, igual a um
desenvolvedor, só que com o perfil de serviço. A conta é criada por
[`create-api-account.ps1`](../scripts/create-api-account.ps1).

```mermaid
flowchart LR
    API["API Java<br/>(tabelas-api-banco-usp)"]
    Exec["Conta de EXECUÇÃO<br/>atende os pedidos"]
    Mig["Conta de MIGRAÇÃO<br/>só na subida (Flyway)"]
    App[("KAWASHI_ENV_TESTE_DEV_APP<br/>schema sem objetos")]
    TesteDev[("KAWASHI_ENV_TESTE_DEV<br/>dono das tabelas")]
    Outros[("DEV, INFRA, HOMOLOG, PROD")]
    Vault["Vault<br/>kawashi-secrets/api/CONTA"]

    API -- "em todo pedido" --> Exec
    API -- "na subida" --> Mig
    Exec -- "CONNECT THROUGH" --> App
    Mig -- "CONNECT THROUGH" --> TesteDev
    App -- "só SELECT, INSERT, UPDATE, DELETE" --> TesteDev
    Exec -. "sem proxy: ORA-01017" .-> TesteDev
    Exec -. "sem proxy: ORA-01017" .-> Outros
    Vault -. "guarda as senhas" .-> API
```

**O que prestar atenção aqui:**
- Perfil de serviço, não de pessoa: o pool JDBC abre mais de 3 conexões e a conta não pode expirar
  a senha sozinha (itens 14 e 4 de [`bugs-primeiro-teste.md`](bugs-primeiro-teste.md)).
- A conta tem só `CREATE SESSION` e nenhum objeto próprio. Tudo o que a API cria ou lê pertence ao
  schema do ambiente. Se a credencial vazar, ela só alcança o ambiente em que foi liberada.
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

## 2.4 Cadastro de contas e criptografia em disco

**Cadastro de contas** (`12_cadastro_de_contas.sql`). O Oracle sabe que a conta existe, mas não quem
ela é. `SYS.KAWASHI_CONTA` guarda só isso (tipo, perfil, nome, cargo, ambiente da API), gravado pelos
scripts de criação através da procedure `KAWASHI_REGISTRAR_CONTA`, que só o engenheiro executa.
Liberações e datas de senha **não** são copiadas: as visões `V_KAWASHI_CONTAS` e
`V_KAWASHI_CONTA_LIBERACOES` leem `DBA_USERS`, `DBA_PROXIES`, `DBA_ROLE_PRIVS`, `DBA_SYS_PRIVS` e
`DBA_TAB_PRIVS` na hora. A regra da senha (limite = `PASSWORD_LIFE_TIME` do `KAWASHI_SECURE_PROFILE`)
mora numa função, `KAWASHI_SITUACAO_DA_SENHA`, testada nas fronteiras sem esperar 90 dias. Só a role
`ROLE_KAWASHI_INFRA` lê o painel. A tabela fica em `TS_KAWASHI_DATA`, que é cifrada.

```mermaid
flowchart LR
    TM[create-team-member.ps1] -->|-Nome -Cargo| P[KAWASHI_REGISTRAR_CONTA]
    API[create-api-account.ps1] -->|-Responsavel| P
    P --> T[(KAWASHI_CONTA)]
    T --> V[V_KAWASHI_CONTAS]
    D[(dicionário: DBA_USERS, DBA_PROXIES, privilégios)] --> V
    D --> L[V_KAWASHI_CONTA_LIBERACOES]
    V --> S[cadastro-de-contas.ps1 Listar / Alertas]
```

**Criptografia em disco** (`scripts/enable-tde.ps1`). Keystore em arquivo em
`/opt/oracle/admin/FREE/wallet/tde` (pasta 700, arquivo 600), com abertura automática para o banco
subir sozinho; chave mestra para a raiz e os PDBs; AES-256 em todas as `TS_KAWASHI_*` e na `USERS`;
`ENCRYPT_NEW_TABLESPACES=ALWAYS`. A senha do keystore fica no `infra/.env` e no Vault. `SYSTEM`,
`SYSAUX`, `UNDOTBS1` e `TEMP` continuam sem cifra (o controle positivo do teste usa a `SYSAUX`);
nenhuma tabela do Kawashi mora nelas, e o teste confirma que a marca gravada num ambiente não aparece
nem no undo nem no redo.

**Desligamento** (`scripts/remove-team-member.ps1` + procedure `KAWASHI_DESLIGAR_CONTA`). Quem sai
do time perde tudo de uma vez: a conta é trancada com a senha expirada, os proxies em todos os
ambientes, as roles, os privilégios e as permissões em objetos são revogados, as sessões abertas
caem e o Vault apaga o login, a policy e os segredos da pessoa. A sessão aberta **por proxy** é o
detalhe difícil: o Oracle a mostra com o nome do ambiente, não da pessoa, e o número de sessão da
auditoria não é o `AUDSID` do `v$session`. O que liga as duas é o processo do servidor: a auditoria
de logon grava o `OS_PROCESS`, e o `v$process` diz qual processo atende cada sessão. A conta não é
apagada por padrão (fica trancada, para a auditoria continuar ligada a um nome que existe); o
cadastro passa a `DESLIGADA`, com data, quem desligou e o motivo, e o painel acusa como alarme se a
conta for destrancada ou receber acesso de novo. Conta de API, administrador e quem tem `DBA` são
recusados.

```mermaid
flowchart LR
    R[remove-team-member.ps1] --> P[KAWASHI_DESLIGAR_CONTA]
    P --> L[tranca + expira a senha]
    P --> V[revoga proxies, roles, privilégios, objetos]
    P --> K[derruba sessões, inclusive por proxy]
    P --> C[(KAWASHI_CONTA: DESLIGADA, motivo)]
    R --> VA[Vault: apaga login, policy e segredos]
    C --> A[painel: alarme se reabrir]
```

**Rotina diária** (`scripts/rotina-diaria.ps1`, agendada por `scripts/agendar-rotina.ps1` no
Agendador de Tarefas do Windows, todo dia às 9h). Junta o que antes dependia de alguém lembrar:
confere se Docker, banco e Vault estão no ar, se as portas estão só na máquina local, se o Vault foi
reiniciado (e o reconfigura), as pendências das contas (`cadastro-de-contas.ps1 -Acao Alertas`) e o
log de alterações de cada ambiente (`ancorar-log.ps1`, que confere e só então avança a âncora).
Grava o relatório em `infra/logs/` (fora do git) e, se algo precisa de atenção, mostra um aviso na
área de notificação. Roda só com o usuário logado, sem senha guardada no Windows; se o computador
estiver desligado no horário, roda quando ele voltar.

**Limite honesto.** O keystore de abertura automática fica no mesmo container que os dados: protege
contra quem leva só os arquivos de dados ou um backup, não contra quem leva o container inteiro. Em
produção o keystore vai para um cofre externo (HSM ou o KMS da nuvem).

## 2.5 Login da aplicação: LOGIN, SESSAO e os logs de segurança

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
flowchart LR
    NAV[navegador] -- "cookie HttpOnly" --> BFF[BFF]
    BFF -- "segredo + token" --> APP[API, schema _APP]
    APP -- "ler/criar/alterar" --> U[(LOGIN.USUARIO, PASSKEY, CONVITE, CODIGO_RECUPERACAO)]
    APP -- "só ler" --> P[(LOGIN.PARAMETRO_SEGURANCA)]
    APP -- "ler/criar/alterar, sem apagar" --> T[(SESSAO.TOKEN, DESAFIO)]
    APP -- "só inserir" --> L[(LOG.LOG_SEGURANCA)]
    P -- "gatilho: mudança vira linha" --> L
    J[job de limpeza] -- "apaga o vencido" --> T
    MIG[conta de migração] -. "nada" .-> U
```
**Hora em UTC.** As colunas de hora são `TIMESTAMP` sem fuso, gravadas e comparadas com
`SYS_EXTRACT_UTC(SYSTIMESTAMP)`. Comparar com `SYSTIMESTAMP` faz o Oracle ler a coluna no fuso da
sessão de quem consulta; com a API em −05:00, um token vencido valia mais 5 horas (achado 31).

## 2.6 Autorização multiempresa: perfis, vínculos e o log das trocas de cargo

`14_autorizacao.sql` acrescenta ao `_LOGIN` de cada ambiente o que diz o que cada usuário pode fazer
e em quais empresas, e o `LOG_PERMISSAO` ao schema de log. A API recebe:

| Tabela | A API pode |
|---|---|
| `PERFIL_PERMISSAO`, `USUARIO_EMPRESA` | ler, criar, alterar (**sem `DELETE`**: tirar permissão ou acesso é desativar) |
| `PERFIL` | ler e criar (sem `UPDATE` desde o `16_endurecimento.sql`: a API não altera perfil) |
| `PERMISSAO`, `ADMIN_PLATAFORMA` | **só ler**: ninguém cria permissão nem se promove a administrador da plataforma pela API |
| `LOG_PERMISSAO` | **só ler**: quem grava são os gatilhos do `_LOGIN` |

As regras de cargo ficam no **banco**, para valerem mesmo para quem contorna a API:

```mermaid
flowchart TB
    API["API (schema _APP)<br/>ATUALIZADO_POR = USUARIO:id"] -- "INSERT / UPDATE" --> UE[(USUARIO_EMPRESA)]
    DBA["DBA, direto no banco"] -- "UPDATE" --> UE
    UE --> T1{"gatilho por linha<br/>autor informado? perfil ativo?<br/>vínculo não muda de usuário nem de empresa?"}
    T1 -- não --> X1["ORA-20104 / 20109 / 20110"]
    T1 -- sim --> LOG[(LOG_PERMISSAO<br/>de/para, quem, quando<br/>encadeado por hash)]
    UE --> T2{"gatilho no fim do comando<br/>trava o ADMINISTRADOR da empresa<br/>sobrou algum administrador ativo?"}
    T2 -- não --> X2["ORA-20103: desfaz tudo"]
    PP[(PERFIL_PERMISSAO)] --> T3{"permissão exclusiva<br/>em outro perfil? perfil fixo?"}
    T3 -- sim --> X3["ORA-20108 / 20107"]
    T3 -- não --> LOG
```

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

## 2.7 Termos de uso e política de privacidade (LGPD)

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

## 2.8 Endurecimento da revisão de segurança

`16_endurecimento.sql` fecha o que uma API comprometida conseguiria a mais do que a API normal: sem
`UPDATE` no `PERFIL`; no `USUARIO`, `UPDATE` só na coluna `ATIVO` (nada de trocar handle ou e-mail;
o passo 20 acrescentou as colunas da senha, do 2FA e dos identificadores, e o `16` passou a revogar o
`UPDATE` da tabela inteira só se ele ainda existir, para uma nova execução não apagar essas permissões
por coluna); e o gatilho `TOKEN_IMUTAVEL_TRG` impede, até para o DBA, desrevogar um token, aumentar o teto dele ou
trocar dono, empresa, escopo ou hash (ORA-20112).

## 2.9 Convite por e-mail, confirmação com passkey e IPv6 por bloco

`17_email_e_confirmacao.sql` dá ao banco o que ele precisa para os achados 1, 4, 5, 8 e 11 da revisão:

| Coluna ou regra | Para quê | Quem garante |
|---|---|---|
| `CONVITE.ENVIADO_POR_EMAIL` | o segredo foi para o e-mail da própria pessoa, não para quem pediu | não muda depois de criado (ORA-20113) |
| `USUARIO.EMAIL_CONFIRMADO_EM` | usar um convite que chegou por e-mail prova que a caixa é da pessoa | o gatilho `CONVITE_CONFIRMA_EMAIL_TRG` grava; a API não tem `UPDATE` nessa coluna |
| `TOKEN.VERIFICADO_EM` | a última vez que a pessoa se confirmou na sessão (com a passkey ou, desde o passo 20, com a senha e o código do 2FA); operação sensível exige que seja de menos de `CONFIRMACAO_MINUTOS` | o `TOKEN_IMUTAVEL_TRG`: só para a frente, nunca no futuro, nem pelo DBA (ORA-20112) |
| desafio `CONFIRMACAO` | a cerimônia de confirmação, presa ao usuário da sessão | `CK_DESAFIO_FINALIDADE` e `CK_DESAFIO_CADASTRO` |
| `TENTATIVA_LOGIN.IP_GRUPO` | contar as falhas pelo IPv4 ou pelo bloco /64 do IPv6 | a API calcula; o `BLOQUEIO_IP` guarda o grupo |

```mermaid
sequenceDiagram
    participant N as Navegador
    participant B as BFF
    participant A as API
    participant D as Banco
    N->>B: pedido sensível (ex.: trocar cargo)
    B->>A: com o token da sessão
    A->>D: TOKEN.VERIFICADO_EM é recente?
    D-->>A: não
    A-->>N: 403 "Confirme com sua passkey"
    N->>B: /bff/auth/confirmar/opcoes
    B->>A: desafio CONFIRMACAO, só as passkeys desta conta
    N->>N: digital, rosto ou PIN
    N->>B: /bff/auth/confirmar com a assinatura
    B->>A: confere a assinatura e que a passkey é desta conta
    A->>D: VERIFICADO_EM = agora e PASSKEY_CONFIRMADA no LOG_SEGURANCA
    N->>B: repete o pedido sensível
    B->>A: agora passa
```

## 2.10 Convite de vínculo: dar acesso a quem já tem conta em outra empresa

`18_convite_de_vinculo.sql`. O administrador de uma empresa convida quem já tem conta; nada muda até a
própria pessoa aceitar, entrando na conta dela.

```mermaid
sequenceDiagram
    participant G as Administrador da empresa B
    participant A as API
    participant D as Banco
    participant P as Pessoa (conta da empresa A)
    G->>A: convidar e-mail, cargo (passkey confirmada)
    A->>D: INSERT CONVITE_VINCULO com quem convidou e o IP
    D->>D: gatilho: hora do banco, VINCULO_CONVIDADO no LOG_PERMISSAO e no LOG_SEGURANCA
    A--)P: e-mail "a empresa B convidou você"
    A-->>G: 202 "enviado para p***@dominio" (sempre igual)
    P->>A: entra (passkey ou senha) e aceita
    A->>D: USUARIO_EMPRESA com CONVITE_VINCULO_ID, convite ACEITO por USUARIO:<a pessoa>
    D->>D: gatilho: só o convidado aceita, CONVITE_ACEITO nos dois logs, com o IP
```

| O que fica registrado | Onde | Pode mudar? |
|---|---|---|
| quem convidou, empresa, cargo, IP e hora do convite | `CONVITE_VINCULO` | não, nem pelo DBA (ORA-20114) |
| a resposta: aceito, recusado ou cancelado, por quem, quando, de qual IP | `CONVITE_VINCULO` | uma vez só |
| o acesso que veio do convite | `USUARIO_EMPRESA.CONVITE_VINCULO_ID` | aponta para o convite |
| a história | `LOG_PERMISSAO` (por quem) e `LOG_SEGURANCA` (com o IP) | encadeados por hash, só recebem linhas |

Para achar quem convidou alguém: `USUARIO_EMPRESA` → `CONVITE_VINCULO_ID` → `CONVIDADO_POR`, `IP_ORIGEM`
e `CRIADO_EM`; ou o `LOG_PERMISSAO` da empresa (evento `VINCULO_CONVIDADO`), que a área do administrador
mostra.

## 2.11 VPD: a equipe de Infra não vê linha de negócio

`19_vpd_infra.sql`. A política `KAWASHI_INFRA_NAO_VE` (função `SYS.KAWASHI_VPD_NEGOCIO`) está nas tabelas
de negócio (`EMPRESA`, `FILIAL`, `PESSOA`, `CONTATO`, `ENDERECO`) de cada ambiente que as tem. Quando quem
entrou por proxy é uma pessoa de perfil Infra ou EstagiarioInfra no cadastro de contas, o Oracle
acrescenta `1 = 0` a toda consulta, inclusão, alteração e exclusão; para todo o resto, nada muda.

```mermaid
flowchart TB
    Q(["consulta em PESSOA"]) --> J{"é um job<br/>(BG_JOB_ID)?"}
    J -- sim --> N["acrescenta <b>1 = 0</b><br/>0 linhas, 0 alterações"]
    J -- não --> P{"entrou por proxy?<br/>(PROXY_USER)"}
    P -- não --> S["sem filtro"]
    P -- sim --> C{"perfil no cadastro de contas<br/>é Infra ou EstagiarioInfra?"}
    C -- sim --> N
    C -- não --> S
```

- **Job também é barrado.** Quem entra por proxy pode criar um job, e o job roda sem `PROXY_USER`: seria
  um jeito de fugir do filtro. Nenhum job do sistema precisa ler cadastro.
- **O que o VPD não faz.** Ele filtra linhas, não comandos: `TRUNCATE`, `DROP` e `CREATE TRIGGER`, para quem
  tem o schema do ambiente, não passam por ele (ficam na auditoria de DDL). E não separa uma empresa da
  outra: esse isolamento é da API.
- Olha a pessoa (`PROXY_USER`), e não as roles: entrando por proxy, a sessão tem as roles do schema do
  ambiente, não as da pessoa.
- Não passam pelo filtro: o `SYS` e quem tiver `EXEMPT ACCESS POLICY` (conceder isso é DDL e fica no
  audit de DDL).
- A política é posta por `SYS.KAWASHI_LIGAR_VPD`, chamada aqui e pelo `afterMigrate.sql` da API, que é
  quem cria as tabelas.

A pesquisa que levou a isso (e aos outros temas: enclaves, criptografia homomórfica, marca d'água) está
em [`pesquisa-protecoes-avancadas.md`](pesquisa-protecoes-avancadas.md).

## 2.12 Login por senha, 2FA e computador de confiança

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
| `_SESSAO.DISPOSITIVO_CONFIAVEL` | o computador de confiança, que dispensa o código do 2FA por `DISPOSITIVO_CONFIAVEL_DIAS` (30); só o SHA-256 do segredo | o gatilho `DISPOSITIVO_CONFIAVEL_TRG`: dono, segredo, origem, criação e prazo não mudam, revogado não volta, nem pelo DBA (ORA-20115) |
| `LOG_SEGURANCA` | `SENHA_ALTERADA`, `TOTP_ATIVADO`, `TOTP_DESATIVADO`, `IDENTIFICADOR_ALTERADO`, `DISPOSITIVO_CONFIADO`, `DISPOSITIVO_REVOGADO` | os gatilhos gravam sozinhos (o `_SESSAO` ganhou `INSERT` no `LOG_SEGURANCA` para isso); `CONTA_BLOQUEADA` e `SENHA_CONFIRMADA` vêm da API |

A API pode alterar do `USUARIO` só `ATIVO` e as colunas acima, nunca o `HANDLE` nem o e-mail; no
`DISPOSITIVO_CONFIAVEL`, lê, cria e só altera `ULTIMO_USO_EM` e `REVOGADO_EM`, sem `DELETE`. As listas
ganharam o convite `REDEFINIR_SENHA`, o desafio `SEGUNDO_FATOR`, as tentativas `SENHA` e
`SEGUNDO_FATOR` (motivos `SENHA_INVALIDA`, `CODIGO_2FA_INVALIDO`, `CONTA_BLOQUEADA`) e o escopo de token
`CONFIGURAR_2FA`; os eventos e os motivos de revogação (`SENHA_ALTERADA`, `TOTP_ATIVADO`) ficam nas
listas únicas do `14_autorizacao.sql`. Cinco parâmetros novos (agora são 16): `SENHA_MIN_CARACTERES`,
`CONTA_MAX_FALHAS`, `CONTA_BLOQUEIO_MINUTOS`, `DISPOSITIVO_CONFIAVEL_DIAS` e
`REDEFINICAO_SENHA_MINUTOS`. Testado em `infra/tests/caixa-preta/Test-LoginPorSenha.ps1`.

```mermaid
sequenceDiagram
    participant N as Navegador
    participant B as BFF
    participant A as API
    participant D as Banco
    N->>B: identificador + senha (e o cookie do computador de confiança, se houver)
    B->>A: /api/auth/senha/login (cookie vira X-Kawashi-Dispositivo)
    A->>D: confere o Argon2id, conta bloqueada? 2FA ativo? computador de confiança válido?
    alt 2FA ativo e computador desconhecido
        A->>D: DESAFIO SEGUNDO_FATOR preso ao usuário
        A-->>N: segundoFator: true (sem sessão)
        N->>B: código do app (e "confiar neste computador")
        B->>A: /api/auth/senha/segundo-fator
        A->>D: TOTP_ULTIMO_PASSO (o mesmo código não vale de novo), DISPOSITIVO_CONFIAVEL se confiar
    end
    A->>D: TOKEN (administrador sem 2FA: escopo CONFIGURAR_2FA)
    A-->>B: token (+ segredo do computador, que vira cookie HttpOnly)
    B-->>N: cookie de sessão, o token e o segredo ficam fora da página
```

**Próxima etapa:** 2FA obrigatório também para as contas do banco da equipe (programadores, infra,
estagiários), ainda em desenho.

## 3. Como uma pessoa nova recebe acesso (onboarding via Vault)

Nenhuma senha passa por chat, e-mail ou arquivo de texto em nenhum momento deste fluxo:

```mermaid
sequenceDiagram
    actor Admin as Engenheiro do projeto
    participant Script as create-team-member.ps1
    participant Oracle as kawashi-oracle
    participant Vault as kawashi-vault
    actor Pessoa as Novo integrante

    Admin->>Script: roda com -Username e -Profile
    Script->>Oracle: cria usuário + senha aleatória temporária
    Script->>Oracle: concede acesso do perfil (CONNECT THROUGH / roles)
    Script->>Vault: cria login pessoal (userpass) + policy restrita à própria pessoa
    Script->>Vault: guarda a senha temporária em onboarding/<usuário>
    Script-->>Admin: mostra só login + senha TEMPORÁRIA do Vault

    Admin->>Pessoa: repassa login + senha do Vault (canal privado)

    Pessoa->>Vault: login com usuário/senha temporária
    Pessoa->>Vault: lê onboarding/<usuário> (senha temporária do Oracle)
    Pessoa->>Oracle: conecta com essa senha temporária
    Oracle-->>Pessoa: recusa e força escolher senha nova (PASSWORD EXPIRE)
    Pessoa->>Oracle: define senha definitiva (só ela sabe o valor)
    Pessoa->>Vault: guarda a senha definitiva em engineers/<usuário>
    Pessoa->>Vault: deleta o segredo onboarding/<usuário> (já cumpriu a função)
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
  da API) — o sistema inteiro em 12 diagramas: contexto, login por risco, sessão, trilha, ameaças.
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
