-- Garante que a execucao ocorra no Pluggable Database correto
ALTER SESSION SET CONTAINER = FREEPDB1;

-- #########################################################
-- PASSO 20 - LOGIN POR SENHA, 2FA (APP AUTENTICADOR), IDENTIFICADORES E DISPOSITIVO DE CONFIANCA
-- #########################################################
-- A passkey continua sendo a forma mais forte de entrar, mas nem todo computador consegue usa-la
-- (sem Windows Hello e sem Bluetooth, o Windows so oferece chave USB). Este passo acrescenta:
--
--   USUARIO.SENHA_HASH          a senha, em Argon2id (calculado pela API; o banco confere o formato).
--                               SENHA_ALTERADA_EM e posto pelo gatilho.
--   USUARIO.TOTP_*              o segundo fator: o segredo do app autenticador (cifrado pela API),
--                               quando foi ativado e o ultimo passo usado (o mesmo codigo nao vale duas
--                               vezes).
--   USUARIO.NOME_USUARIO        identificador opcional (letras minusculas, numeros, . _ -; nao so numeros).
--   USUARIO.TELEFONE_*          o celular (cifrado + impressao digital), identificador opcional. Entrar
--                               pelo celular so com o 2FA ativo: o banco recusa ligar o login por
--                               celular sem 2FA (CK_USUARIO_TELEFONE_2FA).
--   _SESSAO.DISPOSITIVO_CONFIAVEL  o computador em que a pessoa marcou "confiar": dispensa o codigo do
--                               2FA por DISPOSITIVO_CONFIAVEL_DIAS. So o hash do segredo (que fica num
--                               cookie HttpOnly do BFF). Revogavel.
--
-- Toda mudanca de senha, de 2FA e de identificador vai sozinha para o LOG_SEGURANCA (gatilho). Os
-- eventos novos ficam na lista unica do 14_autorizacao.sql. Idempotente.

DECLARE
    PROCEDURE executar(p_sql VARCHAR2) IS
    BEGIN
        EXECUTE IMMEDIATE p_sql;
    END;

    FUNCTION existe_tabela(p_dono VARCHAR2, p_tabela VARCHAR2) RETURN BOOLEAN IS
        v_total NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_total FROM dba_tables WHERE owner = p_dono AND table_name = p_tabela;
        RETURN v_total > 0;
    END;

    FUNCTION existe_coluna(p_dono VARCHAR2, p_tabela VARCHAR2, p_coluna VARCHAR2) RETURN BOOLEAN IS
        v_total NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_total FROM dba_tab_columns WHERE owner = p_dono AND table_name = p_tabela AND column_name = p_coluna;
        RETURN v_total > 0;
    END;

    PROCEDURE coluna(p_dono VARCHAR2, p_tabela VARCHAR2, p_coluna VARCHAR2, p_tipo VARCHAR2) IS
    BEGIN
        IF NOT existe_coluna(p_dono, p_tabela, p_coluna) THEN
            executar('ALTER TABLE ' || p_dono || '.' || p_tabela || ' ADD (' || p_coluna || ' ' || p_tipo || ')');
        END IF;
    END;

    PROCEDURE trocar_check(p_dono VARCHAR2, p_tabela VARCHAR2, p_nome VARCHAR2, p_regra VARCHAR2) IS
        v_total NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_total FROM dba_constraints WHERE owner = p_dono AND constraint_name = p_nome;
        IF v_total > 0 THEN
            executar('ALTER TABLE ' || p_dono || '.' || p_tabela || ' DROP CONSTRAINT ' || p_nome);
        END IF;
        executar('ALTER TABLE ' || p_dono || '.' || p_tabela || ' ADD CONSTRAINT ' || p_nome || ' CHECK (' || p_regra || ')');
    END;

    PROCEDURE unico(p_dono VARCHAR2, p_tabela VARCHAR2, p_nome VARCHAR2, p_coluna VARCHAR2) IS
        v_total NUMBER;
    BEGIN
        SELECT COUNT(*) INTO v_total FROM dba_constraints WHERE owner = p_dono AND constraint_name = p_nome;
        IF v_total = 0 THEN
            executar('ALTER TABLE ' || p_dono || '.' || p_tabela || ' ADD CONSTRAINT ' || p_nome || ' UNIQUE (' || p_coluna || ')');
        END IF;
    END;

    PROCEDURE parametro(p_login VARCHAR2, p_chave VARCHAR2, p_valor NUMBER, p_descricao VARCHAR2) IS
        v_total NUMBER;
    BEGIN
        EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM ' || p_login || '.PARAMETRO_SEGURANCA WHERE CHAVE = :c' INTO v_total USING p_chave;
        IF v_total = 0 THEN
            EXECUTE IMMEDIATE 'INSERT INTO ' || p_login || '.PARAMETRO_SEGURANCA (CHAVE, VALOR, DESCRICAO, ATUALIZADO_POR) VALUES (:c, :v, :d, ''INSTALACAO'')'
                USING p_chave, p_valor, p_descricao;
        END IF;
    END;

    PROCEDURE aplicar(p_ambiente VARCHAR2) IS
        v_env    VARCHAR2(60) := 'KAWASHI_ENV_' || p_ambiente;
        v_login  VARCHAR2(60) := v_env || '_LOGIN';
        v_sessao VARCHAR2(60) := v_env || '_SESSAO';
        v_log    VARCHAR2(60) := v_env || '_LOG';
        v_app    VARCHAR2(60) := v_env || '_APP';
        v_agora  VARCHAR2(40) := 'SYS_EXTRACT_UTC(SYSTIMESTAMP)';
    BEGIN
        -- ---------------- USUARIO: senha, 2FA, identificadores ----------------
        coluna(v_login, 'USUARIO', 'SENHA_HASH', 'VARCHAR2(200)');
        coluna(v_login, 'USUARIO', 'SENHA_ALTERADA_EM', 'TIMESTAMP(6)');
        coluna(v_login, 'USUARIO', 'TOTP_SEGREDO_CIFRADO', 'VARCHAR2(500)');
        coluna(v_login, 'USUARIO', 'TOTP_ATIVADO_EM', 'TIMESTAMP(6)');
        coluna(v_login, 'USUARIO', 'TOTP_ULTIMO_PASSO', 'NUMBER(19)');
        coluna(v_login, 'USUARIO', 'NOME_USUARIO', 'VARCHAR2(30)');
        coluna(v_login, 'USUARIO', 'TELEFONE_CIFRADO', 'VARCHAR2(500)');
        coluna(v_login, 'USUARIO', 'TELEFONE_INDICE', 'VARCHAR2(64)');
        coluna(v_login, 'USUARIO', 'LOGIN_POR_TELEFONE', 'BOOLEAN DEFAULT FALSE NOT NULL');
        unico(v_login, 'USUARIO', 'UK_USUARIO_NOME_USUARIO', 'NOME_USUARIO');
        unico(v_login, 'USUARIO', 'UK_USUARIO_TELEFONE', 'TELEFONE_INDICE');
        trocar_check(v_login, 'USUARIO', 'CK_USUARIO_SENHA', q'[SENHA_HASH IS NULL OR SENHA_HASH LIKE '$argon2id$v=19$m=%']');
        trocar_check(v_login, 'USUARIO', 'CK_USUARIO_NOME_USUARIO',
            q'[NOME_USUARIO IS NULL OR (REGEXP_LIKE(NOME_USUARIO, '^[a-z0-9._-]{3,30}$') AND NOT REGEXP_LIKE(NOME_USUARIO, '^[0-9]+$'))]');
        -- Um CHECK aceita o que da NULL (desconhecido): por isso os IS NOT NULL explicitos abaixo.
        trocar_check(v_login, 'USUARIO', 'CK_USUARIO_TELEFONE',
            q'[(TELEFONE_CIFRADO IS NULL AND TELEFONE_INDICE IS NULL) OR (TELEFONE_CIFRADO IS NOT NULL AND TELEFONE_INDICE IS NOT NULL AND TELEFONE_CIFRADO LIKE 'v1:%' AND REGEXP_LIKE(TELEFONE_INDICE, '^[0-9a-f]{64}$'))]');
        trocar_check(v_login, 'USUARIO', 'CK_USUARIO_TOTP',
            q'[(TOTP_SEGREDO_CIFRADO IS NULL OR TOTP_SEGREDO_CIFRADO LIKE 'v1:%') AND (TOTP_ATIVADO_EM IS NULL OR TOTP_SEGREDO_CIFRADO IS NOT NULL)]');
        -- Entrar pelo celular so com o 2FA ativo (o celular nao e verificado por SMS: o 2FA e a garantia).
        trocar_check(v_login, 'USUARIO', 'CK_USUARIO_TELEFONE_2FA',
            q'[NOT LOGIN_POR_TELEFONE OR (TELEFONE_INDICE IS NOT NULL AND TOTP_ATIVADO_EM IS NOT NULL)]');

        -- Mudanca de senha, de 2FA e de identificador vai sozinha para o LOG_SEGURANCA.
        executar('CREATE OR REPLACE TRIGGER ' || v_login || '.USUARIO_CREDENCIAIS_TRG
            BEFORE UPDATE OF SENHA_HASH, TOTP_ATIVADO_EM, TOTP_SEGREDO_CIFRADO, NOME_USUARIO, TELEFONE_INDICE, LOGIN_POR_TELEFONE ON ' || v_login || '.USUARIO
            FOR EACH ROW
            DECLARE
                PROCEDURE registrar(p_evento VARCHAR2, p_detalhe VARCHAR2) IS
                BEGIN
                    INSERT INTO ' || v_log || '.LOG_SEGURANCA (ORDEM, EVENTO, USUARIO_ID, DETALHE, FEITO_POR, HASH)
                    VALUES (0, p_evento, :NEW.ID, p_detalhe,
                            NVL(SYS_CONTEXT(''USERENV'', ''PROXY_USER''), SYS_CONTEXT(''USERENV'', ''SESSION_USER'')), ''-'');
                END;
            BEGIN
                IF NVL(:NEW.SENHA_HASH, ''-'') <> NVL(:OLD.SENHA_HASH, ''-'') THEN
                    :NEW.SENHA_ALTERADA_EM := ' || v_agora || ';
                    registrar(''SENHA_ALTERADA'', CASE WHEN :OLD.SENHA_HASH IS NULL THEN ''senha definida'' WHEN :NEW.SENHA_HASH IS NULL THEN ''senha removida'' ELSE ''senha trocada'' END);
                END IF;
                IF :NEW.TOTP_ATIVADO_EM IS NOT NULL AND :OLD.TOTP_ATIVADO_EM IS NULL THEN
                    :NEW.TOTP_ATIVADO_EM := ' || v_agora || ';
                    registrar(''TOTP_ATIVADO'', ''app autenticador'');
                ELSIF :NEW.TOTP_ATIVADO_EM IS NULL AND :OLD.TOTP_ATIVADO_EM IS NOT NULL THEN
                    registrar(''TOTP_DESATIVADO'', ''app autenticador'');
                ELSIF :NEW.TOTP_ATIVADO_EM IS NOT NULL THEN
                    -- Ja estava ativo: a data da ativacao nao muda, e trocar o segredo (quem trocasse teria
                    -- os codigos da conta) nao passa em silencio.
                    :NEW.TOTP_ATIVADO_EM := :OLD.TOTP_ATIVADO_EM;
                    IF NVL(:NEW.TOTP_SEGREDO_CIFRADO, ''-'') <> NVL(:OLD.TOTP_SEGREDO_CIFRADO, ''-'') THEN
                        registrar(''TOTP_ATIVADO'', ''segredo trocado com o 2FA ja ativo'');
                    END IF;
                END IF;
                IF NVL(:NEW.NOME_USUARIO, ''-'') <> NVL(:OLD.NOME_USUARIO, ''-'') OR NVL(:NEW.TELEFONE_INDICE, ''-'') <> NVL(:OLD.TELEFONE_INDICE, ''-'')
                   OR :NEW.LOGIN_POR_TELEFONE <> :OLD.LOGIN_POR_TELEFONE THEN
                    registrar(''IDENTIFICADOR_ALTERADO'', ''nome de usuario: '' || CASE WHEN :NEW.NOME_USUARIO IS NULL THEN ''nenhum'' ELSE ''sim'' END
                        || ''; celular: '' || CASE WHEN :NEW.TELEFONE_INDICE IS NULL THEN ''nenhum'' ELSE ''sim'' END
                        || ''; login pelo celular: '' || CASE WHEN :NEW.LOGIN_POR_TELEFONE THEN ''sim'' ELSE ''nao'' END);
                END IF;
            END;');

        -- ---------------- convite, desafio, tentativa, token ----------------
        trocar_check(v_login, 'CONVITE', 'CK_CONVITE_FINALIDADE', q'[FINALIDADE IN ('CADASTRO', 'NOVA_PASSKEY', 'REDEFINIR_SENHA')]');
        trocar_check(v_sessao, 'DESAFIO', 'CK_DESAFIO_FINALIDADE', q'[FINALIDADE IN ('LOGIN', 'CADASTRO', 'CONFIRMACAO', 'SEGUNDO_FATOR')]');
        trocar_check(v_log, 'TENTATIVA_LOGIN', 'CK_TENTATIVA_METODO',
            q'[METODO IN ('PASSKEY', 'CODIGO_RECUPERACAO', 'CONVITE', 'CONFIRMACAO', 'SENHA', 'SEGUNDO_FATOR')]');
        trocar_check(v_log, 'TENTATIVA_LOGIN', 'CK_TENTATIVA_MOTIVO',
            q'[MOTIVO IS NULL OR MOTIVO IN ('CREDENCIAL_DESCONHECIDA', 'VERIFICACAO_FALHOU', 'DESAFIO_INVALIDO', 'USUARIO_INATIVO', 'IP_BLOQUEADO', 'CODIGO_INVALIDO', 'CONVITE_INVALIDO', 'CONTADOR_SUSPEITO', 'SENHA_INVALIDA', 'CODIGO_2FA_INVALIDO', 'CONTA_BLOQUEADA')]');
        -- Administrador sem 2FA entra so para ativar o 2FA (escopo CONFIGURAR_2FA).
        trocar_check(v_sessao, 'TOKEN', 'CK_TOKEN_ESCOPO', q'[ESCOPO IN ('COMPLETO', 'CADASTRAR_PASSKEY', 'CONFIGURAR_2FA')]');

        -- ---------------- dispositivo de confianca ----------------
        IF NOT existe_tabela(v_sessao, 'DISPOSITIVO_CONFIAVEL') THEN
            executar('CREATE TABLE ' || v_sessao || '.DISPOSITIVO_CONFIAVEL (
                ID             NUMBER GENERATED ALWAYS AS IDENTITY,
                USUARIO_ID     NUMBER          NOT NULL,
                TOKEN_HASH     VARCHAR2(64)    NOT NULL,
                NOME           VARCHAR2(100 CHAR),
                IP_ORIGEM      VARCHAR2(45),
                CRIADO_EM      TIMESTAMP(6)    DEFAULT ' || v_agora || ' NOT NULL,
                EXPIRA_EM      TIMESTAMP(6)    NOT NULL,
                ULTIMO_USO_EM  TIMESTAMP(6),
                REVOGADO_EM    TIMESTAMP(6),
                CONSTRAINT PK_DISPOSITIVO_CONFIAVEL PRIMARY KEY (ID),
                CONSTRAINT UK_DISPOSITIVO_TOKEN UNIQUE (TOKEN_HASH),
                CONSTRAINT FK_DISPOSITIVO_USUARIO FOREIGN KEY (USUARIO_ID) REFERENCES ' || v_login || '.USUARIO (ID),
                CONSTRAINT CK_DISPOSITIVO_TOKEN CHECK (REGEXP_LIKE(TOKEN_HASH, ''^[0-9a-f]{64}$'')),
                CONSTRAINT CK_DISPOSITIVO_VALIDADE CHECK (EXPIRA_EM > CRIADO_EM))');
            executar('CREATE INDEX ' || v_sessao || '.IX_DISPOSITIVO_USUARIO ON ' || v_sessao || '.DISPOSITIVO_CONFIAVEL (USUARIO_ID, REVOGADO_EM)');
        END IF;
        -- Confiar e revogar vao sozinhos para o LOG_SEGURANCA; quem confiou, quando e de onde nao muda.
        -- O gatilho e do _SESSAO: ele precisa so inserir no log (como o _LOGIN ja pode).
        executar('GRANT INSERT ON ' || v_log || '.LOG_SEGURANCA TO ' || v_sessao);
        executar('CREATE OR REPLACE TRIGGER ' || v_sessao || '.DISPOSITIVO_CONFIAVEL_TRG
            BEFORE INSERT OR UPDATE ON ' || v_sessao || '.DISPOSITIVO_CONFIAVEL
            FOR EACH ROW
            BEGIN
                IF INSERTING THEN
                    :NEW.CRIADO_EM := ' || v_agora || ';
                    :NEW.REVOGADO_EM := NULL;
                    INSERT INTO ' || v_log || '.LOG_SEGURANCA (ORDEM, EVENTO, USUARIO_ID, DETALHE, IP_ORIGEM, FEITO_POR, HASH)
                    VALUES (0, ''DISPOSITIVO_CONFIADO'', :NEW.USUARIO_ID, :NEW.NOME, :NEW.IP_ORIGEM, ''USUARIO:'' || :NEW.USUARIO_ID, ''-'');
                    RETURN;
                END IF;
                IF :NEW.USUARIO_ID <> :OLD.USUARIO_ID OR :NEW.TOKEN_HASH <> :OLD.TOKEN_HASH OR :NEW.CRIADO_EM <> :OLD.CRIADO_EM
                   OR :NEW.EXPIRA_EM > :OLD.EXPIRA_EM OR NVL(:NEW.IP_ORIGEM, ''-'') <> NVL(:OLD.IP_ORIGEM, ''-'')
                   OR (:OLD.REVOGADO_EM IS NOT NULL AND (:NEW.REVOGADO_EM IS NULL OR :NEW.REVOGADO_EM <> :OLD.REVOGADO_EM)) THEN
                    RAISE_APPLICATION_ERROR(-20115, ''Dispositivo de confianca: dono, segredo, origem e prazo nao mudam, e revogado nao volta.'');
                END IF;
                IF :NEW.REVOGADO_EM IS NOT NULL AND :OLD.REVOGADO_EM IS NULL THEN
                    :NEW.REVOGADO_EM := ' || v_agora || ';
                    INSERT INTO ' || v_log || '.LOG_SEGURANCA (ORDEM, EVENTO, USUARIO_ID, DETALHE, FEITO_POR, HASH)
                    VALUES (0, ''DISPOSITIVO_REVOGADO'', :NEW.USUARIO_ID, :NEW.NOME,
                            NVL(SYS_CONTEXT(''USERENV'', ''PROXY_USER''), SYS_CONTEXT(''USERENV'', ''SESSION_USER'')), ''-'');
                END IF;
            END;');

        -- ---------------- parametros ----------------
        parametro(v_login, 'SENHA_MIN_CARACTERES', 10, 'Tamanho minimo da senha.');
        parametro(v_login, 'CONTA_MAX_FALHAS', 5, 'Senhas ou codigos errados para a MESMA conta, dentro da janela, que bloqueiam a conta (contra quem tenta de varios IPs).');
        parametro(v_login, 'CONTA_BLOQUEIO_MINUTOS', 15, 'Minutos que a conta fica sem aceitar senha depois de CONTA_MAX_FALHAS.');
        parametro(v_login, 'DISPOSITIVO_CONFIAVEL_DIAS', 30, 'Dias em que um computador de confianca dispensa o codigo do 2FA.');
        parametro(v_login, 'REDEFINICAO_SENHA_MINUTOS', 60, 'Validade do link de "esqueci minha senha".');

        -- ---------------- permissoes ----------------
        -- Do USUARIO, a API muda so: ligar/desligar, a senha, o 2FA e os identificadores. HANDLE e e-mail, nunca.
        executar('GRANT UPDATE (ATIVO, SENHA_HASH, TOTP_SEGREDO_CIFRADO, TOTP_ATIVADO_EM, TOTP_ULTIMO_PASSO, NOME_USUARIO,
                  TELEFONE_CIFRADO, TELEFONE_INDICE, LOGIN_POR_TELEFONE) ON ' || v_login || '.USUARIO TO ' || v_app);
        executar('GRANT SELECT, INSERT, UPDATE (ULTIMO_USO_EM, REVOGADO_EM) ON ' || v_sessao || '.DISPOSITIVO_CONFIAVEL TO ' || v_app);
    END;
BEGIN
    FOR a IN (SELECT 'TESTE_DEV' amb FROM dual UNION ALL SELECT 'TESTE_INFRA' FROM dual UNION ALL SELECT 'DEV' FROM dual
              UNION ALL SELECT 'INFRA' FROM dual UNION ALL SELECT 'HOMOLOG' FROM dual UNION ALL SELECT 'PROD' FROM dual) LOOP
        aplicar(a.amb);
    END LOOP;
    COMMIT;
    FOR v IN (SELECT owner, object_name, object_type FROM dba_objects
               WHERE owner LIKE 'KAWASHI\_ENV\_%' ESCAPE '\' AND object_type IN ('VIEW', 'TRIGGER') AND status <> 'VALID') LOOP
        EXECUTE IMMEDIATE 'ALTER ' || v.object_type || ' ' || v.owner || '.' || v.object_name || ' COMPILE';
    END LOOP;
END;
/
