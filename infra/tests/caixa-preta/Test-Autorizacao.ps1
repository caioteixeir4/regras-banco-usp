# -*- coding: utf-8 -*-
<#
.SYNOPSIS
    Teste de CAIXA-PRETA: as regras da autorizacao (14_autorizacao.sql) valem no BANCO, mesmo para
    quem contorna a API: entra com a conta de execucao da API, e com a do DBA, e tenta furar cada
    trava.

.DESCRIPTION
    No ambiente TESTE_INFRA, com uma conta de API de verdade (execucao, por proxy no _APP):
      - os 6 ambientes tem as tabelas da autorizacao;
      - a API nao apaga nada, nao se promove a administrador da plataforma, nao grava no
        LOG_PERMISSAO nem na lista de permissoes;
      - a API tem de dizer quem fez cada mudanca (USUARIO:<id> ou SCRIPT:<nome>);
      - o autor que a API informa tem de poder fazer a mudanca: so o ADMINISTRADOR da ou tira as duas
        liberacoes de gestao de acessos; quem as recebe so mexe em perfil que nao pode mais do que o dele,
        nunca no proprio; quem e de fora, ou nao tem a liberacao, nada; o administrador da plataforma, so
        enquanto a empresa nasce;
      - o ADMINISTRADOR nao recebe nem perde permissao, nao muda de nome e nao e desativado;
      - do perfil, a API so muda nome, descricao e situacao; perfil em uso nao e desativado, nem com o
        cargo sendo dado no mesmo instante; desativado, ninguem o recebe (nem de volta);
      - o perfil do vinculo e da mesma empresa (chave composta);
      - a empresa nunca fica sem administrador ativo;
      - vinculo, permissao de perfil e perfil nao se apagam, nem pelo DBA;
      - cada troca de cargo vai sozinha para o LOG_PERMISSAO, com de/para e quem; mudanca feita pelo
        DBA fica com o nome do DBA; o log e encadeado (adulteracao aparece na view de quebras);
      - conceder e revogar administrador da plataforma registra quem e vai para o LOG_SEGURANCA.
#>
[CmdletBinding()]
param(
    [string]$EnvFile
)

. (Join-Path $PSScriptRoot '..\lib\TestHelpers.ps1')
$ErrorActionPreference = 'Continue'
if (-not $EnvFile) { $EnvFile = Join-Path $PSScriptRoot '..\..\.env' }

Write-Host "== [CAIXA-PRETA] Autorizacao: as travas valem no banco ==" -ForegroundColor Cyan

$createApi    = Join-Path $PSScriptRoot '..\..\scripts\create-api-account.ps1'
$engineerConn = Get-EngineerConnectString -EnvFile $EnvFile
$VaultToken   = Get-VaultToken -EnvFile $EnvFile
$engenheiro   = (Get-EngineerCredentials -EnvFile $EnvFile).User.ToUpper()
$amb = 'KAWASHI_ENV_TESTE_INFRA'
$L = "${amb}_LOGIN"
$results = @()
$exec = $null
$marca = 'TST_AUT_' + (Get-Random -Maximum 999999)
$empresa = -1 * (Get-Random -Minimum 100000 -Maximum 999999)   # TESTE_INFRA nao tem EMPRESA: sem chave estrangeira, um id qualquer
$outra = $empresa - 1
$terceira = $empresa - 2

function Invoke-Sys {
    param([string]$Sql)
    return (Invoke-SqlPlus -ConnectString '/ as sysdba' -Sql "SET PAGESIZE 0`nSET FEEDBACK OFF`nSET LINESIZE 400`nALTER SESSION SET CONTAINER = FREEPDB1;`n$Sql`nEXIT;`n") -join "`n"
}
function Invoke-Como {
    param([string]$Conn, [string]$Sql)
    return (Invoke-SqlPlus -ConnectString $Conn -Sql "SET PAGESIZE 0`nSET FEEDBACK ON`nSET LINESIZE 400`n$Sql`nEXIT;`n") -join "`n"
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

try {
    $exec = New-ThrowawayUsername -Prefix 'TST_AUTE'
    & $createApi -Username $exec -Ambiente 'TESTE_INFRA' -EnvFile $EnvFile *> $null
    $api = "$exec[${amb}_APP]/$(Get-Senha $exec)@//localhost:1521/FREEPDB1"

    # --- as tabelas ---------------------------------------------------------------------
    $tabelas = Invoke-Sys "SELECT 'T=' || COUNT(*) FROM dba_tables WHERE (owner LIKE 'KAWASHI\_ENV\_%\_LOGIN' ESCAPE '\' AND table_name IN ('ADMIN_PLATAFORMA','PERMISSAO','PERFIL','PERFIL_PERMISSAO','USUARIO_EMPRESA')) OR (owner LIKE 'KAWASHI\_ENV\_%\_LOG' ESCAPE '\' AND table_name = 'LOG_PERMISSAO');"
    $gatilhos = Invoke-Sys "SELECT 'G=' || COUNT(*) FROM dba_triggers WHERE owner LIKE 'KAWASHI\_ENV\_%' ESCAPE '\' AND status = 'ENABLED' AND trigger_name IN ('ADMIN_PLATAFORMA_LOG_TRG','PERFIL_AUTOR_TRG','PERFIL_PERMISSAO_AUTOR_TRG','USUARIO_EMPRESA_AUTOR_TRG','PERFIL_TRG','PERFIL_EM_USO_TRG','PERFIL_PERMISSAO_TRG','USUARIO_EMPRESA_TRG','USUARIO_EMPRESA_ADMIN_TRG','LOG_PERMISSAO_CADEIA_TRG');"
    $conferir = Invoke-Sys "SELECT 'P=' || (SELECT COUNT(*) FROM dba_objects WHERE owner LIKE 'KAWASHI\_ENV\_%\_LOGIN' ESCAPE '\' AND object_name = 'CONFERIR_AUTOR' AND status = 'VALID') || '/' || (SELECT COUNT(*) FROM dba_tab_privs WHERE table_name = 'CONFERIR_AUTOR') FROM dual;"
    $results += New-TestResult -Name "Os 6 ambientes tem as 5 tabelas da autorizacao no _LOGIN e o LOG_PERMISSAO no _LOG (36), com os 10 gatilhos ligados em cada um (60) e a CONFERIR_AUTOR valida, que ninguem mais pode chamar" -Passed (($tabelas -match 'T=36') -and ($gatilhos -match 'G=60') -and ($conferir -match 'P=6/0')) -Details "$tabelas $gatilhos $conferir"

    # --- a lista de permissoes: uma por dado das pessoas e uma por tipo ----------------------------
    $lista = 'CONTATO_REVELAR,DOCUMENTO_REVELAR,EMPRESA_ALTERAR,EMPRESA_LER,FILIAL_GERENCIAR,FILIAL_LER,PERFIL_GERENCIAR,PESSOA_CONTATO_LER,PESSOA_DOCUMENTO_LER,PESSOA_ENDERECO_LER,PESSOA_FUNCAO_LER,PESSOA_GERENCIAR,PESSOA_LER,TIPO_CLIENTE,TIPO_COLABORADOR,TIPO_FORNECEDOR,TIPO_SOCIO,USUARIO_GERENCIAR'
    $porAmbiente = foreach ($a in 'TESTE_DEV', 'TESTE_INFRA', 'DEV', 'INFRA', 'HOMOLOG', 'PROD') {
        "SELECT 'C=' || LISTAGG(CODIGO, ',') WITHIN GROUP (ORDER BY CODIGO) || '|' || LISTAGG(CASE WHEN SO_ADMIN_LIBERA THEN CODIGO END, ',') WITHIN GROUP (ORDER BY CODIGO) FROM KAWASHI_ENV_${a}_LOGIN.PERMISSAO;"
    }
    $listas = (Invoke-Sys "SET LINESIZE 1000`n$($porAmbiente -join "`n")") -split "`n" | Where-Object { $_ -match '^C=' } | ForEach-Object { $_.Trim() }
    $certas = @($listas | Where-Object { $_ -eq "C=$lista|PERFIL_GERENCIAR,USUARIO_GERENCIAR" }).Count
    $results += New-TestResult -Name "Os 6 ambientes tem as mesmas 18 permissoes (uma por dado e uma por tipo de pessoa), e so as 2 de cuidar dos usuarios e dos cargos sao liberadas so pelo ADMINISTRADOR" -Passed ($certas -eq 6) -Detail "ambientes certos: $certas de 6"


    # --- dados de teste, gravados como a API -----------------------------------------------
    $preparo = Invoke-Como $api @"
INSERT INTO $L.USUARIO (PESSOA_ID, EMAIL_CIFRADO, EMAIL_INDICE, HANDLE) VALUES (-11, 'v1:' || RPAD('x', 60, 'x'), LOWER(RAWTOHEX(STANDARD_HASH('$marca-1', 'SHA256'))), SUBSTR(LOWER(RAWTOHEX(STANDARD_HASH('$marca-h1', 'SHA256'))), 1, 43));
INSERT INTO $L.USUARIO (PESSOA_ID, EMAIL_CIFRADO, EMAIL_INDICE, HANDLE) VALUES (-12, 'v1:' || RPAD('x', 60, 'x'), LOWER(RAWTOHEX(STANDARD_HASH('$marca-2', 'SHA256'))), SUBSTR(LOWER(RAWTOHEX(STANDARD_HASH('$marca-h2', 'SHA256'))), 1, 43));
INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, FIXO, ATUALIZADO_POR) VALUES ($empresa, 'ADMINISTRADOR', TRUE, 'SCRIPT:TESTE');
INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, ATUALIZADO_POR) VALUES ($empresa, 'OPERADOR', 'SCRIPT:TESTE');
INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, FIXO, ATUALIZADO_POR) VALUES ($outra, 'ADMINISTRADOR', TRUE, 'SCRIPT:TESTE');
COMMIT;
"@
    $u1 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = LOWER(RAWTOHEX(STANDARD_HASH('$marca-1', 'SHA256')))"
    $u2 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = LOWER(RAWTOHEX(STANDARD_HASH('$marca-2', 'SHA256')))"
    $adm = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $empresa AND NOME = 'ADMINISTRADOR'"
    $ope = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $empresa AND NOME = 'OPERADOR'"
    $admOutra = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $outra AND NOME = 'ADMINISTRADOR'"
    $vinculo = Invoke-Como $api "INSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u1, $empresa, $adm, 'SCRIPT:TESTE');`nCOMMIT;"
    $results += New-TestResult -Name "Preparo: a conta da API cria usuarios, perfis e o vinculo do administrador (com o autor informado)" -Passed (($preparo -notmatch 'ORA-') -and ($vinculo -notmatch 'ORA-') -and $u1 -gt 0 -and $adm -gt 0) -Details "$preparo`n$vinculo"

    # --- o que a API nao consegue ------------------------------------------------------------
    $semAutor = Invoke-Como $api "INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, ATUALIZADO_POR) VALUES ($empresa, 'SEM_AUTOR', 'eu mesmo');"
    $results += New-TestResult -Name "A API tem de dizer quem fez: autor fora do formato USUARIO:<id> / SCRIPT:<nome> e recusado (ORA-20104)" -Passed ($semAutor -match 'ORA-20104') -Details $semAutor

    $apaga = @(
        (Invoke-Como $api "DELETE FROM $L.USUARIO_EMPRESA WHERE USUARIO_ID = $u1;"),
        (Invoke-Como $api "DELETE FROM $L.PERFIL WHERE ID = $ope;"),
        (Invoke-Como $api "DELETE FROM $L.PERFIL_PERMISSAO;`nROLLBACK;"),
        (Invoke-Como $api "INSERT INTO $L.ADMIN_PLATAFORMA (USUARIO_ID, CONCEDIDO_POR, MOTIVO) VALUES ($u1, 'API', 'me promovendo');"),
        (Invoke-Como $api "INSERT INTO $L.PERMISSAO (CODIGO, DESCRICAO) VALUES ('TUDO', 'tudo');"),
        (Invoke-Como $api "INSERT INTO ${amb}_LOG.LOG_PERMISSAO (ORDEM, EVENTO, EMPRESA_ID, FEITO_POR, HASH) VALUES (0, 'PERFIL_TROCADO', $empresa, 'forjado', '-');"))
    $todasRecusadas = @($apaga | Where-Object { $_ -notmatch 'ORA-(01031|41900|00942)' }).Count -eq 0
    $results += New-TestResult -Name "A API nao apaga vinculo, perfil nem permissao; nao se promove a administrador da plataforma; nao cria permissao; nao grava no LOG_PERMISSAO (ORA-01031/41900)" -Passed $todasRecusadas -Details ($apaga -join "`n")

    # --- o ADMINISTRADOR fixo --------------------------------------------------------------------
    $noFixo = Invoke-Como $api "INSERT INTO $L.PERFIL_PERMISSAO (PERFIL_ID, PERMISSAO_ID, ATUALIZADO_POR) SELECT $adm, ID, 'SCRIPT:TESTE' FROM $L.PERMISSAO WHERE CODIGO = 'EMPRESA_LER';"
    $renomeia = Invoke-Como $api "UPDATE $L.PERFIL SET NOME = 'CHEFE', ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $adm;"
    $desativa = Invoke-Como $api "UPDATE $L.PERFIL SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $adm;"
    $viraFixo = Invoke-Como $api "UPDATE $L.PERFIL SET FIXO = TRUE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $ope;"
    $mudaEmpresa = Invoke-Como $api "UPDATE $L.PERFIL SET EMPRESA_ID = $outra, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $ope;"
    # A API so tem UPDATE em NOME, DESCRICAO e ATIVO (16_endurecimento.sql); a trava do ADMINISTRADOR fixo vale ate para o DBA.
    $renomeiaDba = Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nUPDATE $L.PERFIL SET NOME = 'CHEFE' WHERE ID = $adm;"
    $desativaDba = Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nUPDATE $L.PERFIL SET ATIVO = FALSE WHERE ID = $adm;"
    $comum = Invoke-Como $api "INSERT INTO $L.PERFIL_PERMISSAO (PERFIL_ID, PERMISSAO_ID, ATUALIZADO_POR) SELECT $ope, ID, 'SCRIPT:TESTE' FROM $L.PERMISSAO WHERE CODIGO = 'PESSOA_LER';`nCOMMIT;"
    $results += New-TestResult -Name "O ADMINISTRADOR nao recebe permissao (20107); a API nao torna um perfil fixo nem o muda de empresa (ORA-01031/41900), e nem ela nem o DBA renomeiam ou desativam o ADMINISTRADOR (20101); permissao comum entra normalmente" -Passed (($noFixo -match 'ORA-20107') -and ($viraFixo -match 'ORA-(01031|41900)') -and ($mudaEmpresa -match 'ORA-(01031|41900)') -and ($renomeia -match 'ORA-20101') -and ($desativa -match 'ORA-20101') -and ($renomeiaDba -match 'ORA-20101') -and ($desativaDba -match 'ORA-20101') -and ($comum -notmatch 'ORA-')) -Details "$noFixo`n$viraFixo`n$mudaEmpresa`n$renomeia`n$desativa`n$renomeiaDba`n$desativaDba`n$comum"

    # --- perfil da mesma empresa e pelo menos um administrador ----------------------------------
    $deOutra = Invoke-Como $api "INSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u2, $empresa, $admOutra, 'SCRIPT:TESTE');"
    $results += New-TestResult -Name "O perfil do vinculo tem de ser da mesma empresa: perfil de outra empresa e recusado pela chave composta (ORA-02291)" -Passed ($deOutra -match 'ORA-02291') -Details $deOutra

    $ultimo = Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET PERFIL_ID = $ope, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;"
    $desliga = Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;"
    $segundo = Invoke-Como $api "INSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u2, $empresa, $adm, 'SCRIPT:TESTE');`nCOMMIT;"
    $agora = Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET PERFIL_ID = $ope, ATUALIZADO_POR = 'USUARIO:$u2' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;`nCOMMIT;"
    $results += New-TestResult -Name "A empresa nunca fica sem administrador: rebaixar ou desativar o unico e recusado pelo banco (ORA-20103); com um segundo administrador, o primeiro sai do cargo" -Passed (($ultimo -match 'ORA-20103') -and ($desliga -match 'ORA-20103') -and ($segundo -notmatch 'ORA-') -and ($agora -notmatch 'ORA-')) -Details "$ultimo`n$desliga`n$segundo`n$agora"

    # --- renomear, desativar e reativar um perfil ---------------------------------------------------
    # Aqui $u1 (ativo) esta no OPERADOR. Um perfil a mais, vazio, para desativar e para a corrida.
    Invoke-Como $api "INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, ATUALIZADO_POR) VALUES ($outra, 'VAZIO', 'SCRIPT:TESTE');`nINSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u2, $outra, $admOutra, 'SCRIPT:TESTE');`nCOMMIT;" | Out-Null
    $vazio = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $outra AND NOME = 'VAZIO'"
    $emUso = Invoke-Como $api "UPDATE $L.PERFIL SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $ope;"
    $emUsoDba = Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nUPDATE $L.PERFIL SET ATIVO = FALSE WHERE ID = $ope;"
    $muda = Invoke-Como $api "UPDATE $L.PERFIL SET NOME = 'VAZIO2', DESCRICAO = 'nova', ATUALIZADO_POR = 'USUARIO:$u2' WHERE ID = $vazio;`nUPDATE $L.PERFIL SET ATIVO = FALSE, ATUALIZADO_POR = 'USUARIO:$u2' WHERE ID = $vazio;`nCOMMIT;"
    $recebe = Invoke-Como $api "INSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u1, $outra, $vazio, 'SCRIPT:TESTE');"
    # Vinculo inativo num perfil que depois foi desativado: nao volta com ele.
    $volta = Invoke-Como $api "UPDATE $L.PERFIL SET ATIVO = TRUE, ATUALIZADO_POR = 'USUARIO:$u2' WHERE ID = $vazio;`nINSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($u1, $outra, $vazio, 'SCRIPT:TESTE');`nUPDATE $L.USUARIO_EMPRESA SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $outra;`nUPDATE $L.PERFIL SET ATIVO = FALSE, ATUALIZADO_POR = 'USUARIO:$u2' WHERE ID = $vazio;`nCOMMIT;"
    $devolve = Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET ATIVO = TRUE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $outra;"
    $doPerfil = Invoke-Sys "SELECT 'E=' || LISTAGG(EVENTO || ':' || PERFIL_ANTERIOR || '>' || PERFIL_NOVO || ':' || FEITO_POR, ',') WITHIN GROUP (ORDER BY ORDEM) FROM ${amb}_LOG.LOG_PERMISSAO WHERE EMPRESA_ID = $outra AND FEITO_POR = 'USUARIO:$u2';"
    $esperadoDoPerfil = "E=PERFIL_RENOMEADO:VAZIO>VAZIO2:USUARIO:$u2,PERFIL_DESCRICAO_ALTERADA:>VAZIO2:USUARIO:$u2,PERFIL_DESATIVADO:VAZIO2>:USUARIO:$u2,PERFIL_REATIVADO:>VAZIO2:USUARIO:$u2,PERFIL_DESATIVADO:VAZIO2>:USUARIO:$u2"
    $results += New-TestResult -Name "Perfil em uso nao e desativado, nem pelo DBA (ORA-20102); desativado, ninguem o recebe nem volta com ele (ORA-20110); renomear, mudar a descricao, desativar e reativar vao sozinhos para o LOG_PERMISSAO, com quem fez" -Passed (($emUso -match 'ORA-20102') -and ($emUsoDba -match 'ORA-20102') -and ($muda -notmatch 'ORA-') -and ($recebe -match 'ORA-20110') -and ($volta -notmatch 'ORA-') -and ($devolve -match 'ORA-20110') -and (($doPerfil -replace '\s', '') -match [regex]::Escape($esperadoDoPerfil))) -Details "$emUso`n$emUsoDba`n$muda`n$recebe`n$volta`n$devolve`n$doPerfil"

    # --- a corrida: um da o cargo e, antes do COMMIT, outro desativa o perfil (e o contrario) --------
    $lib = (Resolve-Path (Join-Path $PSScriptRoot '..\lib\TestHelpers.ps1')).Path
    $emOutraSessao = {
        param($lib, $conn, $sql)
        . $lib
        (Invoke-SqlPlus -ConnectString $conn -Sql "$sql`nEXIT;`n") -join "`n"
    }
    $espera = "BEGIN DBMS_SESSION.SLEEP(8); END;`n/`nCOMMIT;"
    $daCargo = "UPDATE $L.USUARIO_EMPRESA SET ATIVO = TRUE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $outra;"
    $tiraCargo = "UPDATE $L.PERFIL SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $vazio;"
    $religa = Invoke-Como $api "UPDATE $L.PERFIL SET ATIVO = TRUE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE ID = $vazio;`nCOMMIT;"
    # So comeca o segundo quando o primeiro ja mudou a linha e ainda nao gravou (ha transacao aberta da conta de teste).
    function Wait-TransacaoAberta {
        foreach ($i in 1..40) {
            if ((Invoke-Sys "SELECT 'X=' || COUNT(*) FROM v`$transaction t JOIN v`$session s ON s.taddr = t.addr WHERE s.username = '${amb}_APP';") -match 'X=1') { return $true }
            Start-Sleep -Milliseconds 200
        }
        return $false
    }
    $j = Start-Job -ScriptBlock $emOutraSessao -ArgumentList $lib, $api, "$daCargo`n$espera"
    $aberta1 = Wait-TransacaoAberta
    $desativaDepois = Invoke-Como $api $tiraCargo
    $deu = (Receive-Job $j -Wait -AutoRemoveJob) -join "`n"
    Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET ATIVO = FALSE, ATUALIZADO_POR = 'SCRIPT:TESTE' WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $outra;`nCOMMIT;" | Out-Null
    $j = Start-Job -ScriptBlock $emOutraSessao -ArgumentList $lib, $api, "$tiraCargo`n$espera"
    $aberta2 = Wait-TransacaoAberta
    $daDepois = Invoke-Como $api $daCargo
    $tirou = (Receive-Job $j -Wait -AutoRemoveJob) -join "`n"
    $results += New-TestResult -Name "Dar o cargo e desativa-lo ao mesmo tempo: o segundo espera o primeiro e e recusado, nos dois sentidos (ORA-20102 e ORA-20110). Nunca sobra alguem ativo num cargo desativado" -Passed ($aberta1 -and $aberta2 -and ($religa -notmatch 'ORA-') -and ($deu -notmatch 'ORA-') -and ($desativaDepois -match 'ORA-20102') -and ($tirou -notmatch 'ORA-') -and ($daDepois -match 'ORA-20110')) -Details "$aberta1 $aberta2`n$religa`n$deu`n$desativaDepois`n$tirou`n$daDepois"

    # --- a empresa nasce pelo administrador da plataforma ------------------------------------------------
    # Empresa nova ($terceira): $u3 e so administrador da plataforma, $u1 vira o administrador dela, $u2 o socio.
    Invoke-Como $api (@(3, 4) | ForEach-Object { "INSERT INTO $L.USUARIO (PESSOA_ID, EMAIL_CIFRADO, EMAIL_INDICE, HANDLE) VALUES (-1$_, 'v1:' || RPAD('x', 60, 'x'), LOWER(RAWTOHEX(STANDARD_HASH('$marca-$_', 'SHA256'))), SUBSTR(LOWER(RAWTOHEX(STANDARD_HASH('$marca-h$_', 'SHA256'))), 1, 43));" } | Out-String | ForEach-Object { "$_`nCOMMIT;" }) | Out-Null
    $u3 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = LOWER(RAWTOHEX(STANDARD_HASH('$marca-3', 'SHA256')))"
    $u4 = Get-Id "SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE = LOWER(RAWTOHEX(STANDARD_HASH('$marca-4', 'SHA256')))"
    $poe = { param($usuario, $perfil, $autor) "INSERT INTO $L.USUARIO_EMPRESA (USUARIO_ID, EMPRESA_ID, PERFIL_ID, ATUALIZADO_POR) VALUES ($usuario, $terceira, $perfil, '$autor');" }
    $libera = { param($perfil, $codigos, $autor) "INSERT INTO $L.PERFIL_PERMISSAO (PERFIL_ID, PERMISSAO_ID, ATUALIZADO_POR) SELECT $perfil, ID, '$autor' FROM $L.PERMISSAO WHERE CODIGO IN ('$($codigos -join "','")');" }
    $nasce = "INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, FIXO, ATUALIZADO_POR) VALUES ($terceira, 'ADMINISTRADOR', TRUE, 'USUARIO:$u3');"
    $antesDoPapel = Invoke-Como $api $nasce
    Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nINSERT INTO $L.ADMIN_PLATAFORMA (USUARIO_ID, CONCEDIDO_POR, MOTIVO) VALUES ($u3, 'x', '$marca');`nCOMMIT;" | Out-Null
    $nasceu = Invoke-Como $api "$nasce`nCOMMIT;"
    $adm3 = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $terceira AND NOME = 'ADMINISTRADOR'"
    $aSiMesmo = Invoke-Como $api (& $poe $u3 $adm3 "USUARIO:$u3")
    $primeiro = Invoke-Como $api "$(& $poe $u1 $adm3 "USUARIO:$u3")`nCOMMIT;"
    $depoisDeNascida = Invoke-Como $api (& $poe $u4 $adm3 "USUARIO:$u3")
    Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDELETE FROM $L.ADMIN_PLATAFORMA WHERE USUARIO_ID = $u3;`nCOMMIT;" | Out-Null
    $results += New-TestResult -Name "Empresa nova: so o administrador da plataforma cria os perfis e o primeiro administrador, nunca a si mesmo; com ela nascida, ele nao poe mais ninguem (ORA-20117)" -Passed (($antesDoPapel -match 'ORA-20117') -and ($nasceu -notmatch 'ORA-') -and ($aSiMesmo -match 'ORA-20117') -and ($primeiro -notmatch 'ORA-') -and ($depoisDeNascida -match 'ORA-20117')) -Details "$antesDoPapel`n$nasceu`n$aSiMesmo`n$primeiro`n$depoisDeNascida"

    # --- a liberacao de gestao de acessos: so o ADMINISTRADOR da ou tira ------------------------------
    $socio = "USUARIO:$u2"
    Invoke-Como $api "$(('SOCIO', 'GERENTE', 'ATENDENTE', 'OPERADOR', 'BALCAO') | ForEach-Object { "INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, ATUALIZADO_POR) VALUES ($terceira, '$_', 'USUARIO:$u1');" } | Out-String)`nCOMMIT;" | Out-Null
    $p = @{}
    foreach ($n in 'SOCIO', 'GERENTE', 'ATENDENTE', 'OPERADOR', 'BALCAO') { $p[$n] = Get-Id "SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID = $terceira AND NOME = '$n'" }
    $doAdmin = Invoke-Como $api "$(& $libera $p.SOCIO @('PESSOA_LER', 'TIPO_CLIENTE', 'USUARIO_GERENCIAR', 'PERFIL_GERENCIAR') "USUARIO:$u1")`n$(& $libera $p.GERENTE @('PESSOA_LER', 'USUARIO_GERENCIAR') "USUARIO:$u1")`n$(& $libera $p.ATENDENTE @('PESSOA_LER') "USUARIO:$u1")`n$(& $libera $p.OPERADOR @('PESSOA_LER', 'PESSOA_DOCUMENTO_LER') "USUARIO:$u1")`n$(& $poe $u2 $p.SOCIO "USUARIO:$u1")`n$(& $poe $u4 $p.ATENDENTE "USUARIO:$u1")`nCOMMIT;"
    $tira = { param($perfil, $codigo) "UPDATE $L.PERFIL_PERMISSAO SET ATIVO = FALSE, ATUALIZADO_POR = '$socio' WHERE PERFIL_ID = $perfil AND PERMISSAO_ID = (SELECT ID FROM $L.PERMISSAO WHERE CODIGO = '$codigo');" }
    $doSocio = @(
        (Invoke-Como $api (& $libera $p.ATENDENTE @('PERFIL_GERENCIAR') $socio)),
        (Invoke-Como $api (& $libera $p.BALCAO @('USUARIO_GERENCIAR') $socio)),
        (Invoke-Como $api (& $tira $p.GERENTE 'USUARIO_GERENCIAR')),
        (Invoke-Como $api (& $tira $p.SOCIO 'USUARIO_GERENCIAR')))
    $quemLiberou = Invoke-Sys "SELECT 'Q=' || LISTAGG(DISTINCT FEITO_POR, ',') || '/' || COUNT(*) FROM ${amb}_LOG.LOG_PERMISSAO WHERE EMPRESA_ID = $terceira AND PERMISSAO IN ('USUARIO_GERENCIAR', 'PERFIL_GERENCIAR');"
    $results += New-TestResult -Name "So o ADMINISTRADOR da ou tira as liberacoes de cuidar dos usuarios e dos cargos: quem as recebeu nao as da a outro perfil, nem tira a de outro ou a propria (ORA-20108); o log diz quem liberou" -Passed (($doAdmin -notmatch 'ORA-') -and (@($doSocio | Where-Object { $_ -notmatch 'ORA-20108' }).Count -eq 0) -and ($quemLiberou -match "Q=USUARIO:$u1/3")) -Details "$doAdmin`n$($doSocio -join "`n")`n$quemLiberou"

    # --- quem recebeu a liberacao so mexe no que nao pode mais do que ele --------------------------------
    $troca = { param($usuario, $perfil, $autor) "UPDATE $L.USUARIO_EMPRESA SET PERFIL_ID = $perfil, ATUALIZADO_POR = '$autor' WHERE USUARIO_ID = $usuario AND EMPRESA_ID = $terceira;" }
    $foraDoAlcance = @(
        (Invoke-Como $api (& $troca $u2 $adm3 $socio)),                                  # promover a si mesmo
        (Invoke-Como $api (& $troca $u2 $p.ATENDENTE $socio)),                           # o proprio cargo, nem para menos
        (Invoke-Como $api (& $troca $u4 $adm3 $socio)),
        (Invoke-Como $api (& $troca $u4 $p.GERENTE $socio)),
        (Invoke-Como $api (& $troca $u4 $p.OPERADOR $socio)),                            # ve o documento, ele nao
        (Invoke-Como $api (& $libera $p.ATENDENTE @('PESSOA_DOCUMENTO_LER') $socio)),    # dar o que nao tem
        (Invoke-Como $api (& $tira $p.OPERADOR 'PESSOA_LER')),
        (Invoke-Como $api "UPDATE $L.PERFIL SET NOME = 'X', ATUALIZADO_POR = '$socio' WHERE ID = $($p.GERENTE);"),
        (Invoke-Como $api "UPDATE $L.USUARIO_EMPRESA SET PERFIL_ID = $adm3, ATUALIZADO_POR = '$socio' WHERE EMPRESA_ID = $terceira;"))  # todos de uma vez
    $semPoder = @(
        (Invoke-Como $api (& $poe $u3 $adm3 "USUARIO:$u3")),                             # de fora, se pondo na empresa
        (Invoke-Como $api (& $troca $u4 $adm3 "USUARIO:$u3")),
        (Invoke-Como $api (& $troca $u4 $p.BALCAO "USUARIO:$u4")),                       # da empresa, sem a liberacao
        (Invoke-Como $api "INSERT INTO $L.PERFIL (EMPRESA_ID, NOME, ATUALIZADO_POR) VALUES ($terceira, 'Y', 'USUARIO:$u4');"))
    $aoAlcance = Invoke-Como $api "$(& $libera $p.BALCAO @('PESSOA_LER', 'TIPO_CLIENTE') $socio)`n$(& $troca $u4 $p.BALCAO $socio)`nUPDATE $L.PERFIL SET NOME = 'RECEPCAO', ATUALIZADO_POR = '$socio' WHERE ID = $($p.ATENDENTE);`nUPDATE $L.USUARIO_EMPRESA SET ATIVO = FALSE, ATUALIZADO_POR = '$socio' WHERE USUARIO_ID = $u4 AND EMPRESA_ID = $terceira;`n$(& $poe $u3 $p.BALCAO $socio)`nCOMMIT;"
    $results += New-TestResult -Name "Quem recebeu a liberacao so mexe em perfil que nao pode mais do que o dele: nao se promove, nao muda o proprio cargo, nao da o que nao tem, nao toca no ADMINISTRADOR nem em quem tem liberacao (ORA-20118), nem num UPDATE de todos de uma vez" -Passed ((@($foraDoAlcance | Where-Object { $_ -notmatch 'ORA-20118' }).Count -eq 0) -and ($aoAlcance -notmatch 'ORA-')) -Details "$($foraDoAlcance -join "`n")`n$aoAlcance"
    $results += New-TestResult -Name "O autor que a API informa tem de poder: quem e de fora nao se poe na empresa nem troca cargo, e quem e dela sem a liberacao tambem nao (ORA-20117)" -Passed (@($semPoder | Where-Object { $_ -notmatch 'ORA-20117' }).Count -eq 0) -Details ($semPoder -join "`n")

    # --- a mesma regra pela CONTA (USUARIO.ATIVO), nao so pelo vinculo ----------------------------
    $contaDoUnico = Invoke-Como $api "UPDATE $L.USUARIO SET ATIVO = FALSE WHERE ID = $u2;"
    $contaDoUnicoDba = Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nUPDATE $L.USUARIO SET ATIVO = FALSE WHERE ID = $u2;"
    $contaComum = Invoke-Como $api "UPDATE $L.USUARIO SET ATIVO = FALSE WHERE ID = $u4;`nUPDATE $L.USUARIO SET ATIVO = TRUE WHERE ID = $u4;`nCOMMIT;"
    $logDaConta = Invoke-Sys "SELECT 'S=' || LISTAGG(EVENTO, ',') WITHIN GROUP (ORDER BY ORDEM) FROM ${amb}_LOG.LOG_SEGURANCA WHERE USUARIO_ID = $u4 AND EVENTO LIKE 'CONTA_%';"
    $results += New-TestResult -Name "Desligar a CONTA do unico administrador tambem e recusado, ate para o DBA (ORA-20103); a de quem nao e administrador desliga e religa, e os dois vao sozinhos para o LOG_SEGURANCA" -Passed (($contaDoUnico -match 'ORA-20103') -and ($contaDoUnicoDba -match 'ORA-20103') -and ($contaComum -notmatch 'ORA-') -and ($logDaConta -match 'S=CONTA_DESLIGADA,CONTA_REATIVADA')) -Details "$contaDoUnico`n$contaDoUnicoDba`n$contaComum`n$logDaConta"

    # --- nada se apaga, nem pelo DBA ---------------------------------------------------------------
    $total = "SELECT 'N=' || (SELECT COUNT(*) FROM $L.USUARIO_EMPRESA WHERE EMPRESA_ID = $empresa) || '/' || (SELECT COUNT(*) FROM $L.PERFIL WHERE EMPRESA_ID = $empresa) || '/' || (SELECT COUNT(*) FROM $L.PERFIL_PERMISSAO WHERE PERFIL_ID = $ope) FROM dual;"
    $antesDeApagar = Invoke-Sys $total
    $apagaDba = @(
        (Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDELETE FROM $L.USUARIO_EMPRESA WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;`nROLLBACK;"),
        (Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDELETE FROM $L.PERFIL_PERMISSAO WHERE PERFIL_ID = $ope;`nROLLBACK;"),
        (Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDELETE FROM $L.PERFIL WHERE ID = $admOutra;`nROLLBACK;"),
        (Invoke-Sys "DELETE FROM $L.USUARIO_EMPRESA WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;`nROLLBACK;"))
    $depoisDeApagar = Invoke-Sys $total
    $results += New-TestResult -Name "Vinculo, permissao de perfil e perfil nao se apagam, nem pelo DBA nem pelo SYS (ORA-20116): tirar e desativar, que fica no log" -Passed ((@($apagaDba | Where-Object { $_ -notmatch 'ORA-20116' }).Count -eq 0) -and ($antesDeApagar -match 'N=2/2/1') -and ($depoisDeApagar -match 'N=2/2/1')) -Details "$antesDeApagar`n$($apagaDba -join "`n")`n$depoisDeApagar"

    # --- o log das trocas -----------------------------------------------------------------------
    $troca = Invoke-Sys "SELECT 'L=' || EVENTO || '|' || PERFIL_ANTERIOR || '|' || PERFIL_NOVO || '|' || FEITO_POR FROM ${amb}_LOG.LOG_PERMISSAO WHERE EMPRESA_ID = $empresa AND USUARIO_ID = $u1 ORDER BY ORDEM;"
    $results += New-TestResult -Name "Cada troca de cargo vai SOZINHA para o LOG_PERMISSAO (gatilho, nao a API): vinculo criado e depois ADMINISTRADOR -> OPERADOR, com quem fez" -Passed (($troca -match "L=VINCULO_CRIADO\|\|ADMINISTRADOR\|SCRIPT:TESTE") -and ($troca -match "L=PERFIL_TROCADO\|ADMINISTRADOR\|OPERADOR\|USUARIO:$u2")) -Details $troca

    Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nUPDATE $L.USUARIO_EMPRESA SET PERFIL_ID = $adm WHERE USUARIO_ID = $u1 AND EMPRESA_ID = $empresa;`nCOMMIT;" | Out-Null
    $peloDba = Invoke-Sys "SELECT 'D=' || PERFIL_ANTERIOR || '>' || PERFIL_NOVO || '|' || FEITO_POR FROM ${amb}_LOG.LOG_PERMISSAO WHERE EMPRESA_ID = $empresa AND USUARIO_ID = $u1 ORDER BY ORDEM DESC FETCH FIRST 1 ROW ONLY;"
    $results += New-TestResult -Name "Mudanca de cargo feita direto no banco pelo DBA tambem vai para o log, com o nome dele (nao da para mudar escondido)" -Passed ($peloDba -match "D=OPERADOR>ADMINISTRADOR\|$engenheiro") -Details $peloDba

    $antes = Invoke-Sys "SELECT 'Q=' || COUNT(*) FROM ${amb}_LOG.V_LOG_PERMISSAO_QUEBRAS;"
    Invoke-Sys "UPDATE ${amb}_LOG.LOG_PERMISSAO SET PERFIL_NOVO = 'ALTERADO' WHERE EMPRESA_ID = $empresa AND EVENTO = 'VINCULO_CRIADO' AND USUARIO_ID = $u1;`nCOMMIT;" | Out-Null
    $quebra = Invoke-Sys "SELECT 'Q=' || PROBLEMA FROM ${amb}_LOG.V_LOG_PERMISSAO_QUEBRAS;"
    Invoke-Sys "UPDATE ${amb}_LOG.LOG_PERMISSAO SET PERFIL_NOVO = 'ADMINISTRADOR' WHERE EMPRESA_ID = $empresa AND EVENTO = 'VINCULO_CRIADO' AND USUARIO_ID = $u1;`nCOMMIT;" | Out-Null
    $depois = Invoke-Sys "SELECT 'Q=' || COUNT(*) FROM ${amb}_LOG.V_LOG_PERMISSAO_QUEBRAS;"
    $results += New-TestResult -Name "O LOG_PERMISSAO e encadeado: alterar uma linha (mesmo como DBA) aparece na view de quebras; desfeita a alteracao, a corrente fecha de novo" -Passed (($antes -match 'Q=0') -and ($quebra -match 'conteudo alterado') -and ($depois -match 'Q=0')) -Details "$antes`n$quebra`n$depois"

    # --- administrador da plataforma ------------------------------------------------------------
    Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nINSERT INTO $L.ADMIN_PLATAFORMA (USUARIO_ID, CONCEDIDO_POR, MOTIVO) VALUES ($u1, 'inventado', '$marca');`nCOMMIT;" | Out-Null
    $concedido = Invoke-Sys "SELECT 'C=' || CONCEDIDO_POR FROM $L.ADMIN_PLATAFORMA WHERE USUARIO_ID = $u1;"
    Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDELETE FROM $L.ADMIN_PLATAFORMA WHERE USUARIO_ID = $u1;`nCOMMIT;" | Out-Null
    $logs = Invoke-Sys "SELECT 'S=' || LISTAGG(EVENTO || ':' || FEITO_POR, ',') WITHIN GROUP (ORDER BY ORDEM) FROM ${amb}_LOG.LOG_SEGURANCA WHERE USUARIO_ID = $u1 AND EVENTO LIKE 'ADMIN_PLATAFORMA%';"
    $results += New-TestResult -Name "Conceder administrador da plataforma grava QUEM concedeu (o nome informado e ignorado) e vai para o LOG_SEGURANCA; revogar tambem" -Passed (($concedido -match "C=$engenheiro") -and ($logs -match "S=ADMIN_PLATAFORMA_CONCEDIDO:$engenheiro,ADMIN_PLATAFORMA_REVOGADO:$engenheiro")) -Details "$concedido`n$logs"
}
finally {
    Write-Host "-> Limpando: conta de teste e linhas de teste da autorizacao (os logs ficam, de proposito)..."
    # Perfil, permissao e vinculo nao saem nem pelo SYS: a limpeza desliga os gatilhos so enquanto apaga as linhas de teste.
    Invoke-Sys @"
ALTER TRIGGER $L.USUARIO_EMPRESA_TRG DISABLE;
ALTER TRIGGER $L.PERFIL_PERMISSAO_TRG DISABLE;
ALTER TRIGGER $L.PERFIL_TRG DISABLE;
DELETE FROM $L.ADMIN_PLATAFORMA WHERE USUARIO_ID IN (SELECT ID FROM $L.USUARIO WHERE EMAIL_INDICE IN (SELECT LOWER(RAWTOHEX(STANDARD_HASH('$marca-' || LEVEL, 'SHA256'))) FROM dual CONNECT BY LEVEL <= 4));
DELETE FROM $L.USUARIO_EMPRESA WHERE EMPRESA_ID IN ($empresa, $outra, $terceira);
DELETE FROM $L.PERFIL_PERMISSAO WHERE PERFIL_ID IN (SELECT ID FROM $L.PERFIL WHERE EMPRESA_ID IN ($empresa, $outra, $terceira));
DELETE FROM $L.PERFIL WHERE EMPRESA_ID IN ($empresa, $outra, $terceira);
DELETE FROM $L.USUARIO WHERE EMAIL_INDICE IN (SELECT LOWER(RAWTOHEX(STANDARD_HASH('$marca-' || LEVEL, 'SHA256'))) FROM dual CONNECT BY LEVEL <= 4);
COMMIT;
ALTER TRIGGER $L.USUARIO_EMPRESA_TRG ENABLE;
ALTER TRIGGER $L.PERFIL_PERMISSAO_TRG ENABLE;
ALTER TRIGGER $L.PERFIL_TRG ENABLE;
"@ | Out-Null
    if ($exec) {
        Invoke-Como $engineerConn "ALTER SESSION SET CONTAINER = FREEPDB1;`nDROP USER $exec CASCADE;" | Out-Null
        Invoke-Sys "DELETE FROM SYS.KAWASHI_CONTA WHERE USERNAME = '$exec';`nCOMMIT;" | Out-Null
        docker exec -e VAULT_TOKEN=$VaultToken kawashi-vault vault kv metadata delete "kawashi-secrets/api/$exec" 2>&1 | Out-Null
    }
}

$results | ForEach-Object { Write-TestResult -Result $_ }
return $results
