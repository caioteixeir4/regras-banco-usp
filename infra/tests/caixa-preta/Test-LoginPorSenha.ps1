# -*- coding: utf-8 -*-
<#
.SYNOPSIS
    Teste de CAIXA-PRETA: as regras do passo 20 (20_login_por_senha.sql) valem no BANCO, mesmo para
    quem contorna a API.

.DESCRIPTION
    No ambiente TESTE_INFRA, com uma conta de API de verdade (execucao, por proxy no _APP) e com o DBA:
      - os 6 ambientes tem as colunas novas do USUARIO, a tabela DISPOSITIVO_CONFIAVEL, os 2 gatilhos e
        os 5 parametros novos;
      - a senha so entra como hash Argon2id (texto puro e recusado); a data da troca e posta pelo banco
        e a troca vai sozinha para o LOG_SEGURANCA;
      - nome de usuario: minusculas, 3 a 30, nunca so numeros, unico;
      - login pelo celular so com celular E 2FA ativo (CK_USUARIO_TELEFONE_2FA); ativar o 2FA e mudar
        identificador vao para o log;
      - a API nao muda HANDLE nem e-mail, nem a data da troca de senha;
      - computador de confianca: confiar e revogar vao para o log; dono, segredo, origem e prazo nao
        mudam, e revogado nao volta, nem pelo DBA (ORA-20115); a API nao apaga;
      - as listas novas: convite REDEFINIR_SENHA, desafio SEGUNDO_FATOR, escopo CONFIGURAR_2FA, motivo
        TOTP_ATIVADO, metodos e motivos da tentativa.
#>
[CmdletBinding()]
param(
    [string]$EnvFile
)

. (Join-Path $PSScriptRoot '..\lib\TestHelpers.ps1')
$ErrorActionPreference = 'Continue'
if (-not $EnvFile) { $EnvFile = Join-Path $PSScriptRoot '..\..\.env' }

Write-Host "== [CAIXA-PRETA] Login por senha, 2FA, identificadores e computador de confianca: as travas valem no banco ==" -ForegroundColor Cyan

$createApi    = Join-Path $PSScriptRoot '..\..\scripts\create-api-account.ps1'
$engineerConn = Get-EngineerConnectString -EnvFile $EnvFile
$VaultToken   = Get-VaultToken -EnvFile $EnvFile
$amb = 'KAWASHI_ENV_TESTE_INFRA'
$L = "${amb}_LOGIN"
$S = "${amb}_SESSAO"
$G = "${amb}_LOG"
$results = @()
$exec = $null
$marca = 'TST_SNH_' + (Get-Random -Maximum 999999)
$apelido = 'tst.' + (Get-Random -Maximum 999999)

function Invoke-Sys {
    param([string]$Sql)
    return (Invoke-SqlPlus -ConnectString '/ as sysdba' -Sql "SET PAGESIZE 0`nSET FEEDBACK OFF`nSET LINESIZE 400`nALTER SESSION SET CONTAINER = FREEPDB1;`n$Sql`nEXIT;`n") -join "`n"
}
function Invoke-Como {
    param([string]$Conn, [string]$Sql)
    return (Invoke-SqlPlus -ConnectString $Conn -Sql "SET PAGESIZE 0`nSET FEEDBACK ON`nSET LINESIZE 400`n$Sql`nEXIT;`n") -join "`n"
}
function Invoke-Dba {
    param([string]$Sql)
    return Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`n$Sql"
}
function Get-Senha {
    param([string]$Conta)
    $c = '-field=db_password'
    return ((docker exec -e VAULT_TOKEN=$VaultToken kawashi-vault vault kv get $c "kawashi-secrets/api/$Conta" 2>$null) -join '').Trim()
}
function Get-Id {
    param([string]$Select)
    return [long]((Invoke-Sys "SELECT 'I=' || ($Select) FROM dual;") -replace '(?s).*I=(-?\d+).*', '$1')
}
function Get-Hash {
    param([string]$Texto)
    return (-join ([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Texto)) | ForEach-Object { $_.ToString('x2') }))
}
function Get-Eventos {
    param([long]$UsuarioId)
    return Invoke-Sys "SELECT 'V=' || LISTAGG(EVENTO, ',') WITHIN GROUP (ORDER BY ORDEM) FROM $G.LOG_SEGURANCA WHERE USUARIO_ID = $UsuarioId;"
}

$indice1 = "LOWER(RAWTOHEX(STANDARD_HASH('$marca-1', 'SHA256')))"
$indice2 = "LOWER(RAWTOHEX(STANDARD_HASH('$marca-2', 'SHA256')))"
$hashArgon = '$argon2id$v=19$m=19456,t=2,p=1$c2FsdGRldGVzdGU$aGFzaGRldGVzdGVoYXNoZGV0ZXN0ZQ'

try {
    $exec = New-ThrowawayUsername -Prefix 'TST_SNHE'
    & $createApi -Username $exec -Ambiente 'TESTE_INFRA' -EnvFile $EnvFile *> $null
    $api = "$exec[${amb}_APP]/$(Get-Senha $exec)@//localhost:1521/FREEPDB1"

    # --- a estrutura nos 6 ambientes ------------------------------------------------------------
    $colunas = Invoke-Sys "SELECT 'C=' || COUNT(*) FROM dba_tab_columns WHERE owner LIKE 'KAWASHI\_ENV\_%' ESCAPE '\' AND table_name = 'USUARIO' AND column_name IN ('SENHA_HASH','SENHA_ALTERADA_EM','TOTP_SEGREDO_CIFRADO','TOTP_ATIVADO_EM','TOTP_ULTIMO_PASSO','NOME_USUARIO','TELEFONE_CIFRADO','TELEFONE_INDICE','LOGIN_POR_TELEFONE');"
    $tabelas = Invoke-Sys "SELECT 'T=' || COUNT(*) FROM dba_tables WHERE owner LIKE 'KAWASHI\_ENV\_%\_SESSAO' ESCAPE '\' AND table_name = 'DISPOSITIVO_CONFIAVEL';"
    $gatilhos = Invoke-Sys "SELECT 'G=' || COUNT(*) FROM dba_triggers WHERE owner LIKE 'KAWASHI\_ENV\_%' ESCAPE '\' AND status = 'ENABLED' AND trigger_name IN ('USUARIO_CREDENCIAIS_TRG','DISPOSITIVO_CONFIAVEL_TRG');"
    $params = Invoke-Sys "SELECT 'P=' || ((SELECT COUNT(*) FROM KAWASHI_ENV_TESTE_DEV_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS')) + (SELECT COUNT(*) FROM KAWASHI_ENV_TESTE_INFRA_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS')) + (SELECT COUNT(*) FROM KAWASHI_ENV_DEV_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS')) + (SELECT COUNT(*) FROM KAWASHI_ENV_INFRA_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS')) + (SELECT COUNT(*) FROM KAWASHI_ENV_HOMOLOG_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS')) + (SELECT COUNT(*) FROM KAWASHI_ENV_PROD_LOGIN.PARAMETRO_SEGURANCA WHERE CHAVE IN ('SENHA_MIN_CARACTERES','CONTA_MAX_FALHAS','CONTA_BLOQUEIO_MINUTOS','DISPOSITIVO_CONFIAVEL_DIAS','REDEFINICAO_SENHA_MINUTOS'))) FROM dual;"
    $results += New-TestResult -Name "Os 6 ambientes tem as 9 colunas novas do USUARIO (54), a tabela DISPOSITIVO_CONFIAVEL (6), os 2 gatilhos ligados (12) e os 5 parametros novos (30)" -Passed (($colunas -match 'C=54') -and ($tabelas -match 'T=6') -and ($gatilhos -match 'G=12') -and ($params -match 'P=30')) -Details "$colunas $tabelas $gatilhos $params"

    # --- usuarios de teste --------------------------------------------------------------------------
    $preparo = Invoke-Como $api @"
INSERT INTO $L.USUARIO (PESSOA_ID, EMAIL_CIFRADO, EMAIL_INDICE, HANDLE) VALUES (-41, 'v1:' || RPAD('x', 60, 'x'), $indice1, SUBSTR(LOWER(RAWTOHEX(STANDARD_HASH('$marca-h1', 'SHA256'))), 1, 43));
INSERT INTO $L.USUARIO (PESSOA_ID, EMAIL_CIFRADO, EMAIL_INDICE, HANDLE) VALUES (-42, 'v1:' || RPAD('x', 60, 'x'), $indice2, SUBSTR(LOWER(RAWTOHEX(STANDARD_HASH('$marca-h2', 'SHA256'))), 1, 43));
COMMIT;
"@
    $u1 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = $indice1"
    $u2 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = $indice2"

    # --- senha ----------------------------------------------------------------------------------------
    $textoPuro = Invoke-Como $api "UPDATE $L.USUARIO SET SENHA_HASH = 'MinhaSenha123' WHERE ID = $u1;"
    $bcrypt = Invoke-Como $api "UPDATE $L.USUARIO SET SENHA_HASH = '`$2a`$10`$abcdefghijklmnopqrstuv' WHERE ID = $u1;"
    $argon = Invoke-Como $api "UPDATE $L.USUARIO SET SENHA_HASH = '$hashArgon' WHERE ID = $u1;`nCOMMIT;"
    $quando = Invoke-Sys "SELECT 'Q=' || CASE WHEN SENHA_ALTERADA_EM > SYS_EXTRACT_UTC(SYSTIMESTAMP) - INTERVAL '5' MINUTE THEN 'agora' ELSE 'nao' END FROM $L.USUARIO WHERE ID = $u1;"
    $forjaData = Invoke-Como $api "UPDATE $L.USUARIO SET SENHA_ALTERADA_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) - INTERVAL '1' YEAR WHERE ID = $u1;"
    $results += New-TestResult -Name "A senha so entra como hash Argon2id: texto puro e bcrypt sao recusados (CK_USUARIO_SENHA, ORA-02290); a data da troca e posta pelo gatilho e a API nao a muda (ORA-01031/41900)" -Passed (($preparo -notmatch 'ORA-') -and ($textoPuro -match 'ORA-02290') -and ($bcrypt -match 'ORA-02290') -and ($argon -notmatch 'ORA-') -and ($quando -match 'Q=agora') -and ($forjaData -match 'ORA-(01031|41900)')) -Details "$textoPuro`n$bcrypt`n$argon`n$quando`n$forjaData"

    $handle = Invoke-Como $api "UPDATE $L.USUARIO SET HANDLE = RPAD('h', 43, 'h') WHERE ID = $u1;"
    $email = Invoke-Como $api "UPDATE $L.USUARIO SET EMAIL_INDICE = $indice2 WHERE ID = $u1;"
    $results += New-TestResult -Name "A API continua sem mudar HANDLE e e-mail da conta (so as colunas do passo 20 e ATIVO; ORA-01031/41900)" -Passed (($handle -match 'ORA-(01031|41900)') -and ($email -match 'ORA-(01031|41900)')) -Details "$handle`n$email"

    # --- nome de usuario --------------------------------------------------------------------------------
    $maiuscula = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = 'Caio.Dev' WHERE ID = $u1;"
    $soNumero = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = '123456789' WHERE ID = $u1;"
    $curto = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = 'ab' WHERE ID = $u1;"
    $arroba = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = 'a@b.com' WHERE ID = $u1;"
    $bom = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = '$apelido' WHERE ID = $u1;`nCOMMIT;"
    $repetido = Invoke-Como $api "UPDATE $L.USUARIO SET NOME_USUARIO = '$apelido' WHERE ID = $u2;"
    $results += New-TestResult -Name "Nome de usuario: maiuscula, so numeros, curto ou com @ sao recusados (CK_USUARIO_NOME_USUARIO, ORA-02290); repetido, ORA-00001" -Passed (($maiuscula -match 'ORA-02290') -and ($soNumero -match 'ORA-02290') -and ($curto -match 'ORA-02290') -and ($arroba -match 'ORA-02290') -and ($bom -notmatch 'ORA-') -and ($repetido -match 'ORA-00001')) -Details "$maiuscula`n$soNumero`n$curto`n$arroba`n$bom`n$repetido"

    # --- celular e 2FA ------------------------------------------------------------------------------------
    $telIndice = Get-Hash "$marca-tel"
    $semCelular = Invoke-Como $api "UPDATE $L.USUARIO SET LOGIN_POR_TELEFONE = TRUE WHERE ID = $u1;"
    $comCelular = Invoke-Como $api "UPDATE $L.USUARIO SET TELEFONE_CIFRADO = 'v1:' || RPAD('t', 40, 't'), TELEFONE_INDICE = '$telIndice' WHERE ID = $u1;`nCOMMIT;"
    $sem2fa = Invoke-Como $api "UPDATE $L.USUARIO SET LOGIN_POR_TELEFONE = TRUE WHERE ID = $u1;"
    $segredoClaro = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_SEGREDO_CIFRADO = 'JBSWY3DPEHPK3PXP', TOTP_ATIVADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) WHERE ID = $u1;"
    $ativa = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_SEGREDO_CIFRADO = 'v1:' || RPAD('s', 60, 's'), TOTP_ATIVADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) - INTERVAL '30' DAY WHERE ID = $u1;`nCOMMIT;"
    $ativadoEm = Invoke-Sys "SELECT 'A=' || CASE WHEN TOTP_ATIVADO_EM > SYS_EXTRACT_UTC(SYSTIMESTAMP) - INTERVAL '5' MINUTE THEN 'agora' ELSE 'forjado' END FROM $L.USUARIO WHERE ID = $u1;"
    $com2fa = Invoke-Como $api "UPDATE $L.USUARIO SET LOGIN_POR_TELEFONE = TRUE WHERE ID = $u1;`nCOMMIT;"
    $desliga2fa = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_ATIVADO_EM = NULL WHERE ID = $u1;"
    $telRepetido = Invoke-Como $api "UPDATE $L.USUARIO SET TELEFONE_CIFRADO = 'v1:' || RPAD('t', 40, 't'), TELEFONE_INDICE = '$telIndice' WHERE ID = $u2;"
    $results += New-TestResult -Name "Login pelo celular so com celular E 2FA ativo, e o 2FA nao desliga com ele ligado (CK_USUARIO_TELEFONE_2FA, ORA-02290); segredo do 2FA so cifrado (CK_USUARIO_TOTP); a data de ativacao e do banco; celular repetido, ORA-00001" -Passed (($semCelular -match 'ORA-02290') -and ($comCelular -notmatch 'ORA-') -and ($sem2fa -match 'ORA-02290') -and ($segredoClaro -match 'ORA-02290') -and ($ativa -notmatch 'ORA-') -and ($ativadoEm -match 'A=agora') -and ($com2fa -notmatch 'ORA-') -and ($desliga2fa -match 'ORA-02290') -and ($telRepetido -match 'ORA-00001')) -Details "$semCelular`n$comCelular`n$sem2fa`n$segredoClaro`n$ativa`n$ativadoEm`n$com2fa`n$desliga2fa`n$telRepetido"

    $eventos = Get-Eventos $u1
    $results += New-TestResult -Name "Trocar senha, ativar o 2FA e mudar identificador foram sozinhos para o LOG_SEGURANCA (gatilho), sem a API registrar nada" -Passed (($eventos -match 'SENHA_ALTERADA') -and ($eventos -match 'TOTP_ATIVADO') -and ($eventos -match 'IDENTIFICADOR_ALTERADO')) -Details $eventos

    # --- o CHECK nao aceita o que da NULL ------------------------------------------------------------------------
    $sem2faSegredo = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_SEGREDO_CIFRADO = NULL WHERE ID = $u1;"
    $ativaSemSegredo = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_ATIVADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) WHERE ID = $u2;"
    $meioTelefone = Invoke-Como $api "UPDATE $L.USUARIO SET TELEFONE_CIFRADO = 'v1:' || RPAD('t', 40, 't') WHERE ID = $u2;"
    $results += New-TestResult -Name "2FA ativo sem segredo e celular pela metade (so o cifrado, sem a impressao digital) sao recusados (ORA-02290)" -Passed (($sem2faSegredo -match 'ORA-02290') -and ($ativaSemSegredo -match 'ORA-02290') -and ($meioTelefone -match 'ORA-02290')) -Details "$sem2faSegredo`n$ativaSemSegredo`n$meioTelefone"

    $trocaSegredo = Invoke-Como $api "UPDATE $L.USUARIO SET TOTP_SEGREDO_CIFRADO = 'v1:' || RPAD('z', 60, 'z') WHERE ID = $u1;`nCOMMIT;"
    $logDaTroca = Invoke-Sys "SELECT 'D=' || DETALHE FROM $G.LOG_SEGURANCA WHERE USUARIO_ID = $u1 AND EVENTO = 'TOTP_ATIVADO' ORDER BY ORDEM DESC FETCH FIRST 1 ROW ONLY;"
    $results += New-TestResult -Name "Trocar o segredo do 2FA com ele ja ativo (quem troca passa a ter os codigos) nao passa em silencio: vai para o LOG_SEGURANCA" -Passed (($trocaSegredo -notmatch 'ORA-') -and ($logDaTroca -match 'D=segredo trocado')) -Details "$trocaSegredo`n$logDaTroca"

    # --- token: motivo e confirmacao ------------------------------------------------------------------------------
    $hashV = Get-Hash "$marca-v"
    $futuro = Invoke-Como $api "INSERT INTO $S.TOKEN (USUARIO_ID, TOKEN_HASH, EXPIRA_EM, EXPIRA_ABSOLUTO_EM, VERIFICADO_EM) VALUES ($u2, '$hashV', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '15' MINUTE, SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '8' HOUR, SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '7' HOUR);`nCOMMIT;"
    $confirmadoEm = Invoke-Sys "SELECT 'V=' || CASE WHEN VERIFICADO_EM <= SYS_EXTRACT_UTC(SYSTIMESTAMP) THEN 'agora' ELSE 'futuro' END FROM $S.TOKEN WHERE TOKEN_HASH = '$hashV';"
    $semMotivo = Invoke-Como $api "UPDATE $S.TOKEN SET REVOGADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) WHERE TOKEN_HASH = '$hashV';"
    $results += New-TestResult -Name "Token: a confirmacao recente nao nasce no futuro (o gatilho poe a hora do banco) e revogar sem dizer o motivo e recusado (ORA-02290)" -Passed (($futuro -notmatch 'ORA-') -and ($confirmadoEm -match 'V=agora') -and ($semMotivo -match 'ORA-02290')) -Details "$futuro`n$confirmadoEm`n$semMotivo"

    # --- computador de confianca ----------------------------------------------------------------------------
    $dispHash = Get-Hash "$marca-d"
    $confia = Invoke-Como $api "INSERT INTO $S.DISPOSITIVO_CONFIAVEL (USUARIO_ID, TOKEN_HASH, NOME, IP_ORIGEM, EXPIRA_EM, REVOGADO_EM) VALUES ($u1, '$dispHash', 'Chrome no Windows', '203.0.113.9', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '30' DAY, SYS_EXTRACT_UTC(SYSTIMESTAMP));`nCOMMIT;"
    $nasceValendo = Invoke-Sys "SELECT 'R=' || CASE WHEN REVOGADO_EM IS NULL THEN 'valendo' ELSE 'revogado' END FROM $S.DISPOSITIVO_CONFIAVEL WHERE TOKEN_HASH = '$dispHash';"
    $usa = Invoke-Como $api "UPDATE $S.DISPOSITIVO_CONFIAVEL SET ULTIMO_USO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) WHERE TOKEN_HASH = '$dispHash';`nCOMMIT;"
    $estendeApi = Invoke-Como $api "UPDATE $S.DISPOSITIVO_CONFIAVEL SET EXPIRA_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '90' DAY WHERE TOKEN_HASH = '$dispHash';"
    $estendeDba = Invoke-Dba "UPDATE $S.DISPOSITIVO_CONFIAVEL SET EXPIRA_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '90' DAY WHERE TOKEN_HASH = '$dispHash';"
    $trocaDono = Invoke-Dba "UPDATE $S.DISPOSITIVO_CONFIAVEL SET USUARIO_ID = $u2 WHERE TOKEN_HASH = '$dispHash';"
    $revoga = Invoke-Como $api "UPDATE $S.DISPOSITIVO_CONFIAVEL SET REVOGADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP) WHERE TOKEN_HASH = '$dispHash';`nCOMMIT;"
    $volta = Invoke-Dba "UPDATE $S.DISPOSITIVO_CONFIAVEL SET REVOGADO_EM = NULL WHERE TOKEN_HASH = '$dispHash';"
    $apaga = Invoke-Como $api "DELETE FROM $S.DISPOSITIVO_CONFIAVEL WHERE TOKEN_HASH = '$dispHash';"
    $hashRuim = Invoke-Como $api "INSERT INTO $S.DISPOSITIVO_CONFIAVEL (USUARIO_ID, TOKEN_HASH, EXPIRA_EM) VALUES ($u1, 'kwd_segredo_em_claro', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '1' DAY);"
    $results += New-TestResult -Name "Computador de confianca: nasce valendo (gatilho), so o hash do segredo (CK_DISPOSITIVO_TOKEN), a API so marca uso e revoga; prazo, dono e revogacao nao voltam nem pelo DBA (ORA-20115); a API nao apaga" -Passed (($confia -notmatch 'ORA-') -and ($nasceValendo -match 'R=valendo') -and ($usa -notmatch 'ORA-') -and ($estendeApi -match 'ORA-(01031|41900)') -and ($estendeDba -match 'ORA-20115') -and ($trocaDono -match 'ORA-20115') -and ($revoga -notmatch 'ORA-') -and ($volta -match 'ORA-20115') -and ($apaga -match 'ORA-(01031|41900)') -and ($hashRuim -match 'ORA-02290')) -Details "$confia`n$nasceValendo`n$usa`n$estendeApi`n$estendeDba`n$trocaDono`n$revoga`n$volta`n$apaga`n$hashRuim"

    $eventos = Get-Eventos $u1
    $results += New-TestResult -Name "Confiar e revogar o computador foram sozinhos para o LOG_SEGURANCA (DISPOSITIVO_CONFIADO, DISPOSITIVO_REVOGADO)" -Passed (($eventos -match 'DISPOSITIVO_CONFIADO') -and ($eventos -match 'DISPOSITIVO_REVOGADO')) -Details $eventos

    # --- as listas novas ----------------------------------------------------------------------------------------
    $convite = Invoke-Como $api "INSERT INTO $L.CONVITE (USUARIO_ID, TOKEN_HASH, FINALIDADE, CRIADO_POR, EXPIRA_EM, ENVIADO_POR_EMAIL) VALUES ($u2, '$(Get-Hash "$marca-c")', 'REDEFINIR_SENHA', 'USUARIO:$u2', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '60' MINUTE, TRUE);"
    $desafio = Invoke-Como $api "INSERT INTO $S.DESAFIO (VALOR, FINALIDADE, USUARIO_ID, EXPIRA_EM) VALUES (RPAD('s', 43, 'f'), 'SEGUNDO_FATOR', $u2, SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '5' MINUTE);"
    $token = Invoke-Como $api "INSERT INTO $S.TOKEN (USUARIO_ID, TOKEN_HASH, ESCOPO, EXPIRA_EM, EXPIRA_ABSOLUTO_EM) VALUES ($u2, '$(Get-Hash "$marca-t")', 'CONFIGURAR_2FA', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '15' MINUTE, SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '8' HOUR);`nUPDATE $S.TOKEN SET REVOGADO_EM = SYS_EXTRACT_UTC(SYSTIMESTAMP), MOTIVO_REVOGACAO = 'TOTP_ATIVADO' WHERE TOKEN_HASH = '$(Get-Hash "$marca-t")';"
    $tentativa = Invoke-Como $api "INSERT INTO $G.TENTATIVA_LOGIN (METODO, USUARIO_ID, IP_ORIGEM, IP_GRUPO, SUCESSO, MOTIVO) VALUES ('SENHA', $u2, '203.0.113.9', '203.0.113.9', FALSE, 'SENHA_INVALIDA');`nINSERT INTO $G.TENTATIVA_LOGIN (METODO, USUARIO_ID, IP_ORIGEM, IP_GRUPO, SUCESSO, MOTIVO) VALUES ('SEGUNDO_FATOR', $u2, '203.0.113.9', '203.0.113.9', FALSE, 'CODIGO_2FA_INVALIDO');`nINSERT INTO $G.TENTATIVA_LOGIN (METODO, USUARIO_ID, IP_ORIGEM, IP_GRUPO, SUCESSO, MOTIVO) VALUES ('SENHA', $u2, '203.0.113.9', '203.0.113.9', FALSE, 'CONTA_BLOQUEADA');"
    $inventado = Invoke-Como $api "INSERT INTO $S.TOKEN (USUARIO_ID, TOKEN_HASH, ESCOPO, EXPIRA_EM, EXPIRA_ABSOLUTO_EM) VALUES ($u2, '$(Get-Hash "$marca-t2")', 'ADMIN_TOTAL', SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '15' MINUTE, SYS_EXTRACT_UTC(SYSTIMESTAMP) + INTERVAL '8' HOUR);`nROLLBACK;"
    $results += New-TestResult -Name "As listas novas valem: convite REDEFINIR_SENHA, desafio SEGUNDO_FATOR, escopo CONFIGURAR_2FA, motivo TOTP_ATIVADO, tentativas de SENHA e SEGUNDO_FATOR (e escopo inventado continua recusado, ORA-02290)" -Passed (($convite -notmatch 'ORA-') -and ($desafio -notmatch 'ORA-') -and ($token -notmatch 'ORA-') -and ($tentativa -notmatch 'ORA-') -and ($inventado -match 'ORA-02290')) -Details "$convite`n$desafio`n$token`n$tentativa`n$inventado"
}
finally {
    Write-Host "-> Limpando: computadores, tokens, desafios, convites, usuarios e conta de teste..."
    Invoke-Sys @"
DELETE FROM $S.DISPOSITIVO_CONFIAVEL WHERE USUARIO_ID IN (SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE IN ($indice1, $indice2));
DELETE FROM $S.TOKEN WHERE USUARIO_ID IN (SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE IN ($indice1, $indice2));
DELETE FROM $S.DESAFIO WHERE USUARIO_ID IN (SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE IN ($indice1, $indice2));
DELETE FROM $L.CONVITE WHERE USUARIO_ID IN (SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE IN ($indice1, $indice2));
DELETE FROM $L.USUARIO WHERE EMAIL_INDICE IN ($indice1, $indice2);
COMMIT;
"@ | Out-Null
    if ($exec) {
        Invoke-Dba "DROP USER $exec CASCADE;" | Out-Null
        Invoke-Sys "DELETE FROM SYS.KAWASHI_CONTA WHERE USERNAME = '$exec';`nCOMMIT;" | Out-Null
        docker exec -e VAULT_TOKEN=$VaultToken kawashi-vault vault kv metadata delete "kawashi-secrets/api/$exec" 2>&1 | Out-Null
    }
}

$results | ForEach-Object { Write-TestResult -Result $_ }
return $results
