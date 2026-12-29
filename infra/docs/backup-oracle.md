# Backup e volumes do Oracle

O banco fica em dois volumes do Docker:

| Volume | No container | O que tem |
| --- | --- | --- |
| `kawashi-oracle-dados` | `/opt/oracle/oradata` | os arquivos do banco e a configuração (spfile, listener, sqlnet) |
| `kawashi-oracle-carteira` | `/opt/oracle/admin` | o keystore do TDE; **sem ele, os dados cifrados nunca mais abrem** |

O backup dos dois é guardado em lugares separados: quem tem os dados e a carteira juntos lê o banco.
Nenhum dos dois vai para o git.

## Fazer o backup (com o banco parado)

No Git Bash, em `infra/` (o `MSYS_NO_PATHCONV` impede que ele mude os caminhos do Linux):

```bash
export MSYS_NO_PATHCONV=1
docker stop kawashi-bff kawashi-api
docker stop -t 120 kawashi-oracle
docker run --rm --network none --entrypoint tar -v kawashi-oracle-dados:/v:ro gvenzl/oracle-free:latest -C /v -czf - . > dados.tar.gz
docker run --rm --network none --entrypoint tar -v kawashi-oracle-carteira:/v:ro gvenzl/oracle-free:latest -C /v -czf - . > carteira.tar.gz
docker start kawashi-oracle kawashi-api kawashi-bff
```

Leve os dois arquivos para fora do repositório. Para restaurar, extraia cada um num volume **novo** e
suba o Oracle com eles (dono `54321:54321`). O container precisa de uma rede: com `--network none`, o
Oracle não inicia (`ORA-00600 [ksipc: no private ips avail for use]`).

## Trocar um container criado antes dos volumes

O container antigo guarda os dados dentro dele, em **três** lugares: `oradata`, `admin` e
`product/26ai/dbhomeFree/dbs` (os `ts_kawashi_*.dbf`). O `docker compose up` o **apaga** ao recriar, então:

1. pare a API e o BFF, e o Oracle com `docker stop -t 120`;
2. copie os três lugares para os volumes, com os `ts_kawashi_*.dbf` em `oradata/FREE/FREEPDB1`;
3. num container temporário, `STARTUP MOUNT`, um `ALTER DATABASE RENAME FILE` por arquivo (com
   `CONTAINER = FREEPDB1`), `ALTER DATABASE OPEN` e `SHUTDOWN IMMEDIATE`;
4. compare tabelas, linhas e objetos com o banco original;
5. só então `docker compose up -d --no-deps oracle`.

**Feito em 28/12/2026**, com a cópia refeita com o banco parado: 162 tabelas e 5.087 linhas, idênticas antes
e depois da troca, e a porta 1521 só em `127.0.0.1`. O Vault também foi recriado só em `127.0.0.1`.

Cuidado com uma imagem feita por `docker commit` do container: ela herda o label com que o Docker Desktop
publica a porta 1521, mesmo sem `-p`.
