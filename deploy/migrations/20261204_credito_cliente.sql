-- =============================================================================
-- 20261204_credito_cliente.sql
--
-- V16a (2026-12-04): credito del cliente. CLIENTES.DIAS_CREDITO, LIMITE_CREDITO (Bs, nulo = sin limite) y
-- CONTROL_CREDITO (N sin control, A aviso, B bloquear); fn_credito_usado_cliente, fn_aviso_credito y el
-- bloqueo (-20240) en pkg_facturacion.prc_procesar_factura. La ficha del cliente (21) y la factura (9 y 8)
-- van en el export. Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261204_credito_cliente.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_n number;
begin
    select count(*) into v_n from all_tab_columns
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES' and column_name = 'CONTROL_CREDITO';
    if v_n = 0 then
        execute immediate 'alter table clientes add (dias_credito number(3) default 0 not null,'
                       || ' limite_credito number(18,2), control_credito char(1) default ''N'' not null)';
        execute immediate 'alter table clientes add constraint ck_clientes_credito check (dias_credito between 0 and 365'
                       || ' and control_credito in (''N'', ''A'', ''B'') and (limite_credito is null or limite_credito >= 0))';
    end if;
end;
/


-- funciones/fn_credito_usado_cliente.sql
create or replace function fn_credito_usado_cliente (p_id_cliente in number) return number is
    v_deuda number;
begin
    v_deuda := 0;
    -- se recorre en PL/SQL y no con un SUM(fn_saldo_factura(...)) en SQL: dentro de una transaccion abierta (las
    -- pruebas) la funcion llamada por fila desde una consulta no veia los cambios del documento recien procesado
    for f in (select id_factura, nvl(nullif(tipo_cambio, 0), 1) tc
                from facturas
               where id_cliente = p_id_cliente
                 and tipo_documento in ('FAC', 'ND')
                 and estado in ('TIMBRADA', 'PARCIAL')) loop
        v_deuda := v_deuda + fn_saldo_factura(f.id_factura) * f.tc;
    end loop;
    return greatest(round(v_deuda - fn_saldo_favor_cliente(p_id_cliente), 2), 0);
end fn_credito_usado_cliente;
/

-- funciones/fn_aviso_credito.sql
create or replace function fn_aviso_credito (p_id_factura in number) return varchar2 is
    v_ctl  clientes.control_credito%type;
    v_lim  clientes.limite_credito%type;
    v_cli  clientes.id_cliente%type;
    v_nom  clientes.razon_social%type;
    v_uso  number;
    function n(x number) return varchar2 is
    begin
        return to_char(x, 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''');
    end;
begin
    select c.id_cliente, c.razon_social, nvl(c.control_credito, 'N'), c.limite_credito
      into v_cli, v_nom, v_ctl, v_lim
      from facturas f join clientes c on c.id_cliente = f.id_cliente
     where f.id_factura = p_id_factura and f.tipo_documento in ('FAC', 'ND');
    if v_ctl <> 'A' or v_lim is null then
        return null;
    end if;
    v_uso := fn_credito_usado_cliente(v_cli);
    if v_uso <= v_lim then
        return null;
    end if;
    return ' AVISO: ' || v_nom || ' supera su limite de credito: debe ' || n(v_uso) || ' Bs y su limite es '
        || n(v_lim) || ' Bs.';
exception
    when no_data_found then
        return null;
end fn_aviso_credito;
/

-- package_bodies/pkg_facturacion.sql
create or replace PACKAGE BODY pkg_facturacion AS

    ---------------------------------------------------------------------------
    -- El saldo de la factura cambia cuando se procesa o se anula una NOTA sobre
    -- ella; su estado tiene que decirlo: PAGADA si no queda saldo, TIMBRADA si no
    -- hay cobros y vuelve a haber saldo, PARCIAL si hay cobros parciales. Es un
    -- recalculo del SISTEMA, no del usuario, asi que al revertir un PAGADA usa la
    -- escotilla del trigger de transiciones (SYPEX_FORZAR_ESTADO).
    ---------------------------------------------------------------------------
    PROCEDURE actualiza_estado_origen (p_id_factura IN NUMBER, p_usuario IN VARCHAR2) IS
        v_estado facturas.estado%TYPE;
        v_saldo  NUMBER;
        v_cobros NUMBER;
        v_nuevo  facturas.estado%TYPE;
    BEGIN
        IF p_id_factura IS NULL THEN RETURN; END IF;

        BEGIN
            SELECT UPPER(estado) INTO v_estado FROM facturas WHERE id_factura = p_id_factura;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN RETURN;
        END;
        IF v_estado = 'ANULADA' THEN RETURN; END IF;

        v_saldo := NVL(fn_saldo_factura(p_id_factura), 0);
        SELECT COUNT(*) INTO v_cobros
          FROM recibos
         WHERE id_factura = p_id_factura AND estado = 'ACTIVO';

        v_nuevo := CASE WHEN v_saldo <= 0.01 THEN 'PAGADA'
                        WHEN v_cobros = 0      THEN 'TIMBRADA'
                        ELSE 'PARCIAL' END;
        IF v_nuevo = v_estado THEN RETURN; END IF;

        dbms_application_info.set_client_info('SYPEX_FORZAR_ESTADO');
        UPDATE facturas SET
               estado             = v_nuevo,
               fecha_modificacion = SYSDATE,
               modificado_por     = NVL(p_usuario, v('APP_USER'))
         WHERE id_factura = p_id_factura;
        dbms_application_info.set_client_info(NULL);
    END actualiza_estado_origen;

    -- Si el documento es una nota con factura de origen, recalcula el estado de esa
    -- factura. Nunca tumba la operacion: es un remate, no el objetivo del proceso.
    PROCEDURE remata_origen (p_id_factura IN NUMBER, p_usuario IN VARCHAR2) IS
        v_origen NUMBER;
    BEGIN
        BEGIN
            SELECT id_factura_origen INTO v_origen
              FROM facturas WHERE id_factura = p_id_factura;
        EXCEPTION
            WHEN OTHERS THEN RETURN;
        END;
        IF v_origen IS NOT NULL THEN
            actualiza_estado_origen(v_origen, p_usuario);
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            NULL;
    END remata_origen;

--------------------------------------------------------------------------------
-- 1. IMPLEMENTACIÓN DE INSERCIÓN
--------------------------------------------------------------------------------
    PROCEDURE prc_insertar (
        p_id_factura        IN OUT NUMBER,
        p_id_empresa        IN NUMBER,
        p_folio_factura     IN VARCHAR2,
        p_id_cliente        IN NUMBER,
        p_id_presupuesto    IN NUMBER,
        p_rfc_emisor        IN VARCHAR2,
        p_rfc_receptor      IN VARCHAR2,
        p_uuid_fiscal       IN VARCHAR2,
        p_uso_cfdi          IN VARCHAR2,
        p_forma_pago        IN VARCHAR2,
        p_metodo_pago       IN VARCHAR2,
        p_condicion_pago    IN VARCHAR2,
        p_fecha_emision     IN VARCHAR2,
        p_fecha_vencimiento IN VARCHAR2,
        p_estado            IN VARCHAR2,
        p_subtotal          IN NUMBER,
        p_monto_impuesto    IN NUMBER,
        p_monto_total       IN NUMBER,
        p_observaciones     IN VARCHAR2,
        p_cod_moneda        IN VARCHAR2,
        p_tipo_cambio       IN NUMBER,
        p_usuario           IN VARCHAR2,
        p_tipo_documento    IN VARCHAR2 DEFAULT 'FAC',
        p_nro_control       IN VARCHAR2 DEFAULT NULL,
        p_id_factura_origen IN NUMBER DEFAULT NULL
    ) IS
    BEGIN
        -- El cliente tiene que ser de la MISMA empresa que la factura.
        if p_id_cliente is not null then
            declare
                v_hay number;
            begin
                select count(*) into v_hay
                  from clientes c
                 where c.id_cliente = p_id_cliente
                   and c.id_empresa = p_id_empresa;
                if v_hay = 0 then
                    raise_application_error(-20029,
                        'El cliente no es de la empresa de la factura.');
                end if;
            end;
        end if;

        INSERT INTO facturas (
            id_empresa, folio_factura, id_cliente, id_presupuesto, rfc_emisor, 
            rfc_receptor, uuid_fiscal, uso_cfdi, forma_pago, metodo_pago, 
            condicion_pago, creado_por,
            fecha_emision, fecha_vencimiento, estado, subtotal, monto_impuesto, 
            monto_total, observaciones, cod_moneda, tipo_cambio, tipo_documento,
            nro_control, id_factura_origen
        ) VALUES (
            p_id_empresa, p_folio_factura, p_id_cliente, p_id_presupuesto, p_rfc_emisor,
            p_rfc_receptor, p_uuid_fiscal, p_uso_cfdi, p_forma_pago, p_metodo_pago,
            p_condicion_pago, p_usuario,
            CASE WHEN p_fecha_emision IS NOT NULL THEN TO_DATE(p_fecha_emision, 'DD/MM/YYYY') ELSE SYSDATE END,
            CASE WHEN p_fecha_vencimiento IS NOT NULL THEN TO_DATE(p_fecha_vencimiento, 'DD/MM/YYYY') ELSE NULL END,
            NVL(p_estado, 'PENDIENTE'), p_subtotal, p_monto_impuesto,
            p_monto_total, p_observaciones, NVL(p_cod_moneda, 'USD'), p_tipo_cambio,
            NVL(UPPER(TRIM(p_tipo_documento)), 'FAC'),
            p_nro_control, p_id_factura_origen
        ) RETURN id_factura INTO p_id_factura;
    END prc_insertar;

--------------------------------------------------------------------------------
-- 2. IMPLEMENTACIÓN DE ACTUALIZACIÓN
--------------------------------------------------------------------------------
    PROCEDURE prc_actualizar (
        p_id_factura        IN NUMBER,
        p_id_empresa        IN NUMBER,
        p_folio_factura     IN VARCHAR2,
        p_id_cliente        IN NUMBER,
        p_id_presupuesto    IN NUMBER,
        p_rfc_emisor        IN VARCHAR2,
        p_rfc_receptor      IN VARCHAR2,
        p_uuid_fiscal       IN VARCHAR2,
        p_uso_cfdi          IN VARCHAR2,
        p_forma_pago        IN VARCHAR2,
        p_metodo_pago       IN VARCHAR2,
        p_condicion_pago    IN VARCHAR2,
        p_fecha_emision     IN VARCHAR2,
        p_fecha_vencimiento IN VARCHAR2,
        p_estado            IN VARCHAR2,
        p_subtotal          IN NUMBER,
        p_monto_impuesto    IN NUMBER,
        p_monto_total       IN NUMBER,
        p_observaciones     IN VARCHAR2,
        p_cod_moneda        IN VARCHAR2,
        p_tipo_cambio       IN NUMBER,
        p_tipo_documento    IN VARCHAR2 DEFAULT 'FAC',
        p_nro_control       IN VARCHAR2 DEFAULT NULL,
        p_id_factura_origen IN NUMBER DEFAULT NULL
    ) IS
        v_folio  facturas.folio_factura%type;
        v_estado facturas.estado%type;
    BEGIN
        -- Seguridad: la factura existente tiene que ser de una empresa del usuario. Sin esto
        -- un POST con un id ajeno la reescribiria y le cambiaria la empresa.
        if apex_application.g_user is not null
           and not fn_factura_propio(p_id_factura, apex_application.g_user) then
            raise_application_error(-20003,
                'Esa factura no es de una empresa suya: no se puede modificar.');
        end if;

        -- El cliente tiene que ser de la MISMA empresa que la factura.
        if p_id_cliente is not null then
            declare
                v_hay number;
            begin
                select count(*) into v_hay
                  from clientes c
                 where c.id_cliente = p_id_cliente
                   and c.id_empresa = p_id_empresa;
                if v_hay = 0 then
                    raise_application_error(-20029,
                        'El cliente no es de la empresa de la factura.');
                end if;
            end;
        end if;

        -- Un documento cerrado no se edita: PAGADA y ANULADA son estados finales.
        -- Para corregirlo hay que anular la factura y emitir otra.
        IF NOT fn_factura_editable(p_id_factura) THEN
            SELECT folio_factura, UPPER(estado)
              INTO v_folio, v_estado
              FROM facturas
             WHERE id_factura = p_id_factura;

            raise_application_error(-20024,
                'La factura ' || v_folio || ' está ' || v_estado
                || ': no se puede modificar un documento cerrado. '
                || 'Anúlala y emite otra.');
        END IF;

        UPDATE facturas SET
            id_empresa         = p_id_empresa,
            folio_factura      = p_folio_factura,
            tipo_documento     = NVL(UPPER(TRIM(p_tipo_documento)), 'FAC'),
            nro_control        = p_nro_control,
            id_factura_origen  = p_id_factura_origen,
            id_cliente         = p_id_cliente,
            id_presupuesto     = p_id_presupuesto,
            rfc_emisor         = p_rfc_emisor,
            rfc_receptor       = p_rfc_receptor,
            uuid_fiscal        = p_uuid_fiscal,
            uso_cfdi           = p_uso_cfdi,
            forma_pago         = p_forma_pago,
            metodo_pago        = p_metodo_pago,
            condicion_pago     = p_condicion_pago,
            fecha_emision      = CASE WHEN p_fecha_emision IS NOT NULL THEN TO_DATE(p_fecha_emision, 'DD/MM/YYYY') ELSE SYSDATE END,
            fecha_vencimiento  = CASE WHEN p_fecha_vencimiento IS NOT NULL THEN TO_DATE(p_fecha_vencimiento, 'DD/MM/YYYY') ELSE NULL END,
            estado             = NVL(p_estado, 'PENDIENTE'),
            subtotal           = p_subtotal,
            monto_impuesto     = p_monto_impuesto,
            monto_total        = p_monto_total,
            observaciones      = p_observaciones,
            cod_moneda         = NVL(p_cod_moneda, 'USD'),
            tipo_cambio        = p_tipo_cambio
        WHERE id_factura = p_id_factura;
    END prc_actualizar;

--------------------------------------------------------------------------------
-- 3. PROCESAR PRESUPUESTO (CON RECÁLCULO POR TASA DEL DÍA)
--------------------------------------------------------------------------------
  PROCEDURE prc_procesar_presupuesto_factura (
        p_id_presupuesto_str IN VARCHAR2,
        p_fecha_emision_str  IN VARCHAR2,
        p_id_factura         IN NUMBER,
        p_es_vencido         OUT VARCHAR2,
        p_id_empresa         OUT VARCHAR2,
        p_id_cliente         OUT VARCHAR2,
        p_subtotal           OUT VARCHAR2,
        p_monto_impuesto     OUT VARCHAR2,
        p_monto_total        OUT VARCHAR2,
        p_cod_moneda         OUT VARCHAR2,
        p_tipo_cambio        OUT VARCHAR2,
        p_observaciones      OUT VARCHAR2
    ) AS
        v_id_presupuesto     NUMBER;
        v_fecha_emision      DATE;
        v_vencimiento        DATE;
        v_tasa               NUMBER(14,6) := 1;
        v_tasa_presupuesto   NUMBER(14,6) := 1;
        v_factor             NUMBER(14,6) := 1;
    BEGIN
        p_es_vencido := 'N';
        v_id_presupuesto := TO_NUMBER(REGEXP_SUBSTR(p_id_presupuesto_str, '^[0-9]+') DEFAULT NULL ON CONVERSION ERROR);

        IF v_id_presupuesto IS NOT NULL THEN
            IF p_fecha_emision_str IS NULL THEN
                v_fecha_emision := TRUNC(SYSDATE);
            ELSE
                v_fecha_emision := TO_DATE(SUBSTR(p_fecha_emision_str, 1, 10) DEFAULT NULL ON CONVERSION ERROR, 'DD/MM/YYYY');
                IF v_fecha_emision IS NULL THEN
                    v_fecha_emision := TRUNC(SYSDATE);
                END IF;
            END IF;

            -- 1. Validar fecha de vencimiento del presupuesto
            SELECT fecha_vencimiento
              INTO v_vencimiento
              FROM presupuestos
             WHERE id_presupuesto = v_id_presupuesto;

            IF TRUNC(v_vencimiento) < TRUNC(v_fecha_emision) THEN
                p_es_vencido := 'Y';
                p_id_empresa := NULL;
                p_id_cliente := NULL;
                p_subtotal := NULL;
                p_monto_impuesto := NULL;
                p_monto_total := NULL;
                p_cod_moneda := NULL;
                p_tipo_cambio := NULL;
                p_observaciones := NULL;
            ELSE
                -- 2. Obtener moneda y tasa original del presupuesto para calcular la diferencia
                SELECT p.cod_moneda, NVL(p.tipo_cambio, 1)
                  INTO p_cod_moneda, v_tasa_presupuesto
                  FROM presupuestos p
                 WHERE p.id_presupuesto = v_id_presupuesto;

                IF v_tasa_presupuesto <= 0 THEN v_tasa_presupuesto := 1; END IF;

                IF p_cod_moneda IN ('VES', 'BS') THEN
                    v_tasa := 1;
                ELSE
                    BEGIN
                        -- Buscar la tasa vigente exacta para la fecha de emisión[cite: 4]
                        SELECT tasa_cambio  
                          INTO v_tasa  
                          FROM tipo_cambio  
                         WHERE moneda_origen = p_cod_moneda  
                           AND moneda_destino = 'VES'
                           AND tipo_tasa = 'REAL'
                           AND fecha_vigencia = v_fecha_emision;
                    EXCEPTION
                        WHEN NO_DATA_FOUND THEN
                            BEGIN
                                -- Si no existe exacta, buscar la más reciente anterior o igual[cite: 4]
                                SELECT tasa_cambio  
                                  INTO v_tasa  
                                  FROM (SELECT tasa_cambio  
                                          FROM tipo_cambio  
                                         WHERE moneda_origen = p_cod_moneda  
                                           AND moneda_destino = 'VES'
                                           AND tipo_tasa = 'REAL'
                                           AND fecha_vigencia <= v_fecha_emision  
                                         ORDER BY fecha_vigencia DESC)
                                 WHERE ROWNUM = 1;
                            EXCEPTION
                                WHEN OTHERS THEN v_tasa := v_tasa_presupuesto; 
                            END;
                        WHEN OTHERS THEN 
                            v_tasa := v_tasa_presupuesto;
                    END;
                END IF;

                -- Calcular el factor de proporción entre la tasa nueva y la vieja
                v_factor := v_tasa / v_tasa_presupuesto;

                -- 3. Cargar datos principales aplicando el factor de conversión
                SELECT TO_CHAR(p.id_empresa),
                       TO_CHAR(p.id_cliente),
                       TO_CHAR(p.subtotal * v_factor, 'FM9999999990.00'),
                       TO_CHAR(p.impuesto_iva * v_factor, 'FM9999999990.00'),
                       TO_CHAR(p.total * v_factor, 'FM9999999990.00'),
                       p.cod_moneda,
                       TO_CHAR(v_tasa, 'FM9999999990.0000'),
                       p.observaciones
                  INTO p_id_empresa,
                       p_id_cliente,
                       p_subtotal,
                       p_monto_impuesto,
                       p_monto_total,
                       p_cod_moneda,
                       p_tipo_cambio,
                       p_observaciones
                  FROM presupuestos p
                 WHERE p.id_presupuesto = v_id_presupuesto;

                -- 4. Reconstruir el detalle de la factura aplicando también el factor a las líneas.
                --    El INSERT vive en PKG_FACTURA_DETALLE: un solo package escribe en FACTURAS_DET.
                IF p_id_factura IS NOT NULL THEN
                    pkg_factura_detalle.reemplazar_desde_presupuesto(
                        p_id_factura     => p_id_factura,
                        p_id_presupuesto => v_id_presupuesto,
                        p_factor         => v_factor,
                        p_tasa_cambio    => v_tasa,
                        p_usuario        => v('APP_USER'));
                END IF;
            END IF;
        ELSE
            p_id_empresa := NULL;
            p_id_cliente := NULL;
            p_subtotal := NULL;
            p_monto_impuesto := NULL;
            p_monto_total := NULL;
            p_cod_moneda := NULL;
            p_tipo_cambio := NULL;
            p_observaciones := NULL;
        END IF;
    EXCEPTION
        WHEN OTHERS THEN
            p_es_vencido := 'N';
    END prc_procesar_presupuesto_factura;

--------------------------------------------------------------------------------
-- 4. ORQUESTADOR DE GUARDADO
--------------------------------------------------------------------------------
    PROCEDURE prc_guardar_factura (
        p_id_factura         IN OUT NUMBER,
        p_id_empresa         IN NUMBER,
        p_folio_factura      IN VARCHAR2,
        p_id_cliente         IN NUMBER,
        p_id_presupuesto     IN NUMBER,
        p_rfc_emisor         IN VARCHAR2,
        p_rfc_receptor       IN VARCHAR2,
        p_uuid_fiscal        IN VARCHAR2,
        p_uso_cfdi           IN VARCHAR2,
        p_forma_pago         IN VARCHAR2,
        p_metodo_pago        IN VARCHAR2,
        p_condicion_pago     IN VARCHAR2,
        p_fecha_emision      IN VARCHAR2,
        p_fecha_vencimiento  IN VARCHAR2,
        p_estado             IN VARCHAR2,
        p_subtotal           IN NUMBER,       
        p_monto_impuesto     IN NUMBER,       
        p_monto_total        IN NUMBER,       
        p_observaciones      IN VARCHAR2,
        p_cod_moneda         IN VARCHAR2,
        p_tipo_cambio        IN NUMBER,       
        p_usuario            IN VARCHAR2,
        p_tipo_documento     IN VARCHAR2 DEFAULT 'FAC',
        p_nro_control        IN VARCHAR2 DEFAULT NULL,
        p_id_factura_origen  IN NUMBER DEFAULT NULL,
        p_fecha_referencia   IN DATE DEFAULT NULL,
        p_porcentaje_retencion       IN NUMBER DEFAULT NULL,
        p_nro_comprobante_retencion  IN VARCHAR2 DEFAULT NULL
    ) AS
        v_tipo_cambio    NUMBER;
        v_tipo_doc       VARCHAR2(10) := NVL(UPPER(TRIM(p_tipo_documento)), 'FAC');
        v_folio          VARCHAR2(50);
        v_subtotal       NUMBER;
        v_monto_impuesto NUMBER;
        v_monto_total    NUMBER;
        v_id_empresa     NUMBER := NVL(p_id_empresa, 1);
        v_existe         NUMBER := 0;
        v_fecha          DATE;
        v_nro_control    VARCHAR2(60);
        v_pct_retencion  NUMBER;
        v_ret_bs         NUMBER;
    BEGIN
    -- Seguridad: la empresa debe pertenecer al usuario de la sesion APEX
    if apex_application.g_user is not null
       and not fn_usuario_empresa_valida(apex_application.g_user, p_id_empresa) then
        raise_application_error(-20003, 'No tiene acceso a la empresa indicada.');
    end if;

        -- La tasa llega ya como numero: no se pasa por fn_clean_num (TO_CHAR + el
        -- validador de texto anulaba las tasas de 6 decimales, como 47,910741, y
        -- el INSERT moria con ORA-01400 en TIPO_CAMBIO).
        v_tipo_cambio    := p_tipo_cambio;
        v_subtotal       := fn_clean_num(TO_CHAR(p_subtotal));
        v_monto_impuesto := fn_clean_num(TO_CHAR(p_monto_impuesto));
        v_monto_total    := fn_clean_num(TO_CHAR(p_monto_total));

        -- Editar sin tocar la tasa conserva la que ya tenia el documento; una
        -- tasa nueva (o una alta) se valida en fn_validar_tasa_documento.
        IF (v_tipo_cambio IS NULL OR v_tipo_cambio <= 0)
           AND p_id_factura IS NOT NULL AND p_id_factura > 0 THEN
            SELECT MAX(tipo_cambio)
              INTO v_tipo_cambio
              FROM facturas 
             WHERE id_factura = p_id_factura;
        END IF;

        BEGIN
            v_fecha := TO_DATE(p_fecha_emision, 'DD/MM/YYYY');
        EXCEPTION
            WHEN OTHERS THEN
                v_fecha := SYSDATE;
        END;

        IF v_fecha IS NULL THEN
            v_fecha := SYSDATE;
        END IF;

        v_tipo_cambio := fn_validar_tasa_documento(p_cod_moneda, v_fecha, v_tipo_cambio,
                                                   p_fecha_referencia);

        -- Tope de la nota de credito: la suma de las notas de credito no anuladas
        -- de esa factura (sin contar esta) mas el total de esta no puede pasar el
        -- total de la factura que acredita.
        IF v_tipo_doc = 'NC' AND p_id_factura_origen IS NOT NULL THEN
            DECLARE
                v_origen_total NUMBER;
                v_ya_credito   NUMBER;
            BEGIN
                SELECT monto_total INTO v_origen_total
                  FROM facturas WHERE id_factura = p_id_factura_origen;

                SELECT NVL(SUM(f.monto_total), 0) INTO v_ya_credito
                  FROM facturas f
                 WHERE f.tipo_documento = 'NC'
                   AND f.estado <> 'ANULADA'
                   AND f.id_factura_origen = p_id_factura_origen
                   AND f.id_factura <> NVL(p_id_factura, 0);

                IF v_ya_credito + v_monto_total > v_origen_total + 0.01 THEN
                    raise_application_error(-20049,
                        'La nota deja el total acreditado en '
                        || TO_CHAR(v_ya_credito + v_monto_total, 'FM999G999G990D00')
                        || ' y la factura que acredita vale '
                        || TO_CHAR(v_origen_total, 'FM999G999G990D00')
                        || '. No se puede acreditar mas de lo facturado.');
                END IF;
            END;
        END IF;

        IF v_id_empresa <= 0 THEN
            v_id_empresa := 1;
        END IF;

        IF p_id_factura IS NOT NULL AND p_id_factura > 0 THEN
            SELECT COUNT(1) 
              INTO v_existe 
              FROM facturas 
             WHERE id_factura = p_id_factura;
        END IF;  

        -- Numero de control: sale del rango de la providencia (EMPRESA_FISCAL).
        -- Si se teclea, se valida contra el rango. Si no, el borrador queda SIN
        -- control: desde el 2026-12-01 (pedido del dueno) el siguiente se asigna al
        -- PROCESAR (prc_procesar_factura), asi un borrador que no se emite no deja
        -- huecos en la numeracion. Desde el 2026-11-25 (criterio del contador) la
        -- serie es COMPARTIDA: facturas, notas de credito y notas de debito toman el
        -- control de la MISMA secuencia correlativa.
        IF v_tipo_doc IN ('FAC', 'NC', 'ND') THEN
            IF p_nro_control IS NOT NULL THEN
                v_nro_control := fn_control_en_rango(v_id_empresa, p_nro_control);
            ELSIF v_existe > 0 THEN
                SELECT nro_control INTO v_nro_control
                  FROM facturas WHERE id_factura = p_id_factura;
            ELSE
                v_nro_control := NULL;
            END IF;
        ELSE
            v_nro_control := p_nro_control;
        END IF;

        -- 2026-11-25: a un cliente INACTIVO no se le factura (un cliente se
        -- desactiva, por ejemplo, cuando su RIF no es valido). Las notas si se
        -- permiten: hacen falta para anular sus facturas anteriores.
        IF v_tipo_doc = 'FAC' THEN
            DECLARE
                v_inactivo VARCHAR2(200);
            BEGIN
                SELECT MAX(c.razon_social) INTO v_inactivo
                  FROM clientes c
                 WHERE c.id_cliente = p_id_cliente
                   AND NVL(UPPER(c.estado), 'ACTIVO') <> 'ACTIVO';
                IF v_inactivo IS NOT NULL THEN
                    raise_application_error(-20068,
                        'El cliente ' || v_inactivo || ' esta INACTIVO: no se le puede facturar. '
                        || 'Activalo en Clientes (con su RIF correcto) o elige otro cliente.');
                END IF;
            END;
        END IF;


        IF v_existe > 0 THEN
            prc_actualizar(
                p_id_factura        => p_id_factura,
                p_id_empresa        => v_id_empresa,
                p_folio_factura     => p_folio_factura,
                p_id_cliente        => p_id_cliente,
                p_id_presupuesto    => p_id_presupuesto,
                p_rfc_emisor        => p_rfc_emisor,
                p_rfc_receptor      => p_rfc_receptor,
                p_uuid_fiscal       => p_uuid_fiscal,
                p_uso_cfdi          => p_uso_cfdi,
                p_forma_pago        => p_forma_pago,
                p_metodo_pago       => p_metodo_pago,
                p_condicion_pago    => p_condicion_pago,
                p_fecha_emision     => p_fecha_emision,
                p_fecha_vencimiento => p_fecha_vencimiento,
                p_estado            => p_estado,
                p_subtotal          => v_subtotal,
                p_monto_impuesto    => v_monto_impuesto,
                p_monto_total       => v_monto_total,
                p_observaciones     => p_observaciones,
                p_cod_moneda        => p_cod_moneda,
                p_tipo_cambio       => v_tipo_cambio,
                p_tipo_documento    => v_tipo_doc,
                p_nro_control       => v_nro_control,
                p_id_factura_origen => p_id_factura_origen
            );
        ELSE
            p_id_factura := NULL;
            -- El folio lo asigna el contador de la empresa por tipo de documento
            -- (FAC / NC / ND): el que trae la pagina es solo vista previa.
            v_folio := fn_asignar_folio(v_id_empresa, v_tipo_doc);
            prc_insertar(
                p_id_factura        => p_id_factura,
                p_id_empresa        => v_id_empresa,
                p_folio_factura     => v_folio,
                p_id_cliente        => p_id_cliente,
                p_id_presupuesto    => p_id_presupuesto,
                p_rfc_emisor        => p_rfc_emisor,
                p_rfc_receptor      => p_rfc_receptor,
                p_uuid_fiscal       => p_uuid_fiscal,
                p_uso_cfdi          => p_uso_cfdi,
                p_forma_pago        => p_forma_pago,
                p_metodo_pago       => p_metodo_pago,
                p_condicion_pago    => p_condicion_pago,
                p_fecha_emision     => p_fecha_emision,
                p_fecha_vencimiento => p_fecha_vencimiento,
                p_estado            => p_estado,
                p_subtotal          => v_subtotal,
                p_monto_impuesto    => v_monto_impuesto,
                p_monto_total       => v_monto_total,
                p_observaciones     => p_observaciones,
                p_cod_moneda        => p_cod_moneda,
                p_tipo_cambio       => v_tipo_cambio,
                p_usuario           => p_usuario,
                p_tipo_documento    => v_tipo_doc,
                p_nro_control       => v_nro_control,
                p_id_factura_origen => p_id_factura_origen
            );
        END IF;

        -- Retencion de IVA del cliente (2026-11-16). El porcentaje sale del
        -- cliente si la pagina no manda uno; el monto se guarda en bolivares
        -- porque es lo que se declara y lo que dice el comprobante del cliente.
        BEGIN
            IF p_porcentaje_retencion IS NULL THEN
                SELECT CASE WHEN NVL(es_agente_retencion, 'N') = 'S'
                            THEN NVL(porcentaje_retencion, 75) ELSE 0 END
                  INTO v_pct_retencion
                  FROM clientes WHERE id_cliente = p_id_cliente;
            ELSE
                v_pct_retencion := p_porcentaje_retencion;
            END IF;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                v_pct_retencion := 0;
        END;

        IF v_pct_retencion IS NULL OR v_pct_retencion < 0 OR v_pct_retencion > 100 THEN
            raise_application_error(-20082,
                'El porcentaje de retencion debe estar entre 0 y 100.');
        END IF;

        IF p_nro_comprobante_retencion IS NOT NULL
           AND NOT REGEXP_LIKE(TRIM(p_nro_comprobante_retencion), '^[0-9]{14}$') THEN
            raise_application_error(-20081,
                'El comprobante de retencion del cliente debe tener 14 digitos (AAAAMM + 8).');
        END IF;

        -- El comprobante de retencion NO es obligatorio al emitir: en Venezuela lo
        -- emite el cliente DESPUES de recibir la factura, asi que en el momento de
        -- guardar todavia no existe. Se valida el formato si viene (-20081) y se
        -- guarda cuando llegue; el NVL del UPDATE conserva el que ya tuviera.
        -- El monto se calcula sobre el IVA (sin IGTF) y del detalle real, no del
        -- monto_impuesto que manda la pantalla: en un alta la cabecera llega en 0
        -- porque los totales los pone el detalle (pagina 10).
        v_ret_bs := fn_iva_retenido_bs(p_id_factura, v_pct_retencion, v_tipo_cambio);

        UPDATE facturas SET porcentaje_retencion = v_pct_retencion,
               retencion_iva_bs = v_ret_bs,
               nro_comprobante_retencion = NVL(p_nro_comprobante_retencion, nro_comprobante_retencion)
         WHERE id_factura = p_id_factura;

    EXCEPTION
        WHEN DUP_VAL_ON_INDEX THEN
            RAISE_APPLICATION_ERROR(-20022,
                'El folio ' || nvl(v_folio, p_folio_factura) || ' ya existe para esta empresa. Elige otro numero.');
    END prc_guardar_factura;

--------------------------------------------------------------------------------
-- 5. IMPLEMENTACIÓN DE ANULACIÓN DE FACTURA
--------------------------------------------------------------------------------
    PROCEDURE prc_anular_factura (
        p_id_factura     IN NUMBER,
        p_id_presupuesto IN NUMBER,
        p_usuario        IN VARCHAR2
    ) IS
        v_id_factura     NUMBER := fn_clean_num(TO_CHAR(p_id_factura));
        v_id_presupuesto NUMBER := fn_clean_num(TO_CHAR(p_id_presupuesto));
        v_folio          VARCHAR2(30);
        v_cobros         NUMBER;
        v_estado         VARCHAR2(20);
    BEGIN
        -- Se bloquea la cabecera: dos anulaciones simultaneas no pueden reversar
        -- el inventario dos veces.
        SELECT estado INTO v_estado
          FROM facturas
         WHERE id_factura = v_id_factura
           FOR UPDATE;
        IF v_estado = 'ANULADA' THEN
            RETURN;
        END IF;

        -- Con dinero cobrado no se anula el documento: el cobro queda colgando de
        -- una factura muerta y el arqueo no cuadra. Primero se anulan los cobros
        -- (misma regla que «anula la factura antes de cancelar el presupuesto»).
        SELECT folio_factura,
               (SELECT COUNT(*) FROM recibos r
                 WHERE r.id_factura = v_id_factura AND r.estado = 'ACTIVO')
          INTO v_folio, v_cobros
          FROM facturas
         WHERE id_factura = v_id_factura;

        IF v_cobros > 0 THEN
            RAISE_APPLICATION_ERROR(-20091,
                'La factura ' || v_folio || ' tiene ' || v_cobros
                || CASE WHEN v_cobros = 1 THEN ' cobro registrado' ELSE ' cobros registrados' END
                || ': anula primero los cobros y despues la factura.');
        END IF;

        -- Inventario (2026-11-24): si la factura ya tiene su nota de credito
        -- timbrada, la devolucion del stock la hizo la NC; revertir aqui la salida
        -- la devolveria dos veces. Sin NC, se revierte la salida.
        DECLARE
            v_nc NUMBER;
        BEGIN
            -- Cualquier nota viva (aunque este pendiente) va a devolver el stock:
            -- si se revierte aqui tambien, el articulo entra dos veces.
            SELECT COUNT(*) INTO v_nc
              FROM facturas
             WHERE NVL(id_factura_origen, 0) = v_id_factura
               AND tipo_documento = 'NC'
               AND estado <> 'ANULADA';
            IF v_nc = 0 THEN
                pkg_inventario.prc_reversar('FACTURA', v_id_factura,
                    'Anulacion de la factura ' || v_folio, p_usuario);
            END IF;
        END;

        UPDATE facturas SET
               estado             = 'ANULADA',
               observaciones      = observaciones || ' [ANULADA EL ' || TO_CHAR(SYSDATE, 'DD/MM/YYYY HH24:MI') || ']',
               MODIFICADO_POR     = NVL(p_usuario, v('APP_USER')),
               fecha_modificacion = SYSDATE
         WHERE id_factura         = v_id_factura;

        IF v_id_presupuesto IS NOT NULL AND v_id_presupuesto > 0 THEN
            UPDATE presupuestos SET
                   estado             = 'APROBADO',
                   fecha_modificacion = SYSDATE,
                   MODIFICADO_POR     = NVL(p_usuario, v('APP_USER'))
             WHERE id_presupuesto     = v_id_presupuesto;
        END IF;

        -- Al anular una nota, la factura que acreditaba recupera su saldo.
        remata_origen(v_id_factura, p_usuario);
    EXCEPTION
        WHEN OTHERS THEN
            -- Los errores de negocio (-20xxx) se propagan tal cual: envolverlos
            -- le enseña jerga al usuario y le oculta el motivo (el trigger de
            -- transiciones lanza -20070, por ejemplo).
            IF SQLCODE BETWEEN -20999 AND -20000 THEN
                RAISE;
            END IF;
            -- Sin ROLLBACK: el error se propaga y la transaccion la decide quien
            -- llama (APEX revierte su proceso). El detalle tecnico va al log.
            prc_log_error(
                p_usuario   => nvl(v('APP_USER'), 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(SQLCODE)), 5, '0'),
                p_mensaje   => 'No se pudo anular la factura',
                p_detalle   => SQLERRM,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20001,
                'No se pudo anular la factura. Avisa al administrador.');
    END prc_anular_factura;

--------------------------------------------------------------------------------
-- 6. IMPLEMENTACIÓN DE PROCESAR / TIMBRAR FACTURA
--------------------------------------------------------------------------------
   --------------------------------------------------------------------------------
-- 6. IMPLEMENTACIÓN DE PROCESAR / TIMBRAR FACTURA
--------------------------------------------------------------------------------
    PROCEDURE prc_procesar_factura (
        p_id_factura IN NUMBER,
        p_usuario    IN VARCHAR2
    ) IS
        v_id_factura     NUMBER := fn_clean_num(TO_CHAR(p_id_factura));
        v_id_presupuesto NUMBER;
    BEGIN
        IF v_id_factura IS NULL OR v_id_factura <= 0 THEN
            raise_application_error(-20002, 'Error: El ID de la factura es nulo o inválido.');
        END IF;

        -- 2026-11-25: tampoco se emite una factura de un cliente que paso a INACTIVO.
        DECLARE
            v_inactivo VARCHAR2(200);
        BEGIN
            SELECT MAX(c.razon_social) INTO v_inactivo
              FROM facturas f
              JOIN clientes c ON c.id_cliente = f.id_cliente
             WHERE f.id_factura = v_id_factura
               AND NVL(f.tipo_documento, 'FAC') = 'FAC'
               AND NVL(UPPER(c.estado), 'ACTIVO') <> 'ACTIVO';
            IF v_inactivo IS NOT NULL THEN
                raise_application_error(-20068,
                    'El cliente ' || v_inactivo || ' esta INACTIVO: no se puede emitir la factura. '
                    || 'Activalo en Clientes (con su RIF correcto) o anula el borrador.');
            END IF;
        END;

        -- Credito del cliente (V16, 2026-12-04): con control «bloquear» (B) y limite, una factura o nota de debito
        -- que lo haga pasar de su limite no se emite. Con control «aviso» (A) se emite y la pantalla avisa
        -- (fn_aviso_credito). El credito en uso no cuenta el documento que se esta procesando (es PENDIENTE).
        DECLARE
            v_cli   clientes.id_cliente%TYPE;
            v_nom   clientes.razon_social%TYPE;
            v_lim   clientes.limite_credito%TYPE;
            v_nuevo NUMBER;
            v_uso   NUMBER;
            FUNCTION n(x NUMBER) RETURN VARCHAR2 IS
            BEGIN
                RETURN TO_CHAR(x, 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''');
            END;
        BEGIN
            SELECT c.id_cliente, c.razon_social, c.limite_credito,
                   ROUND(NVL(f.monto_total, 0) * NVL(NULLIF(f.tipo_cambio, 0), 1), 2)
              INTO v_cli, v_nom, v_lim, v_nuevo
              FROM facturas f JOIN clientes c ON c.id_cliente = f.id_cliente
             WHERE f.id_factura = v_id_factura AND f.estado = 'PENDIENTE'
               AND f.tipo_documento IN ('FAC', 'ND')
               AND NVL(c.control_credito, 'N') = 'B' AND c.limite_credito IS NOT NULL;
            v_uso := fn_credito_usado_cliente(v_cli);
            IF v_uso + v_nuevo > v_lim THEN
                raise_application_error(-20240,
                    'El cliente ' || v_nom || ' superaria su limite de credito: limite ' || n(v_lim)
                    || ' Bs, debe ' || n(v_uso) || ' Bs y este documento es de ' || n(v_nuevo)
                    || ' Bs. Cobra lo pendiente, sube el limite en su ficha o cambia el control a aviso.');
            END IF;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                NULL;   -- sin control de credito, sin limite o no es un documento por procesar
        END;

        -- N de control (2026-12-01): se asigna al EMITIR, no al guardar el borrador. Si el
        -- borrador ya lo trae (tecleado, o guardado antes de este cambio) se conserva. Sin
        -- rango de la providencia (Mexico) fn_asignar_control devuelve NULL y no se numera.
        -- La fila se bloquea primero: dos «Procesar» a la vez no consumen dos numeros.
        DECLARE
            v_ctl  facturas.nro_control%TYPE;
            v_emp  facturas.id_empresa%TYPE;
            v_tipo facturas.tipo_documento%TYPE;
            v_est  facturas.estado%TYPE;
        BEGIN
            SELECT nro_control, id_empresa, NVL(tipo_documento, 'FAC'), estado
              INTO v_ctl, v_emp, v_tipo, v_est
              FROM facturas
             WHERE id_factura = v_id_factura
               FOR UPDATE;
            IF v_ctl IS NULL AND v_tipo IN ('FAC', 'NC', 'ND') AND v_est = 'PENDIENTE' THEN
                v_ctl := fn_asignar_control(v_emp);
                IF v_ctl IS NOT NULL THEN
                    UPDATE facturas SET nro_control = v_ctl WHERE id_factura = v_id_factura;
                END IF;
            END IF;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                raise_application_error(-20003, 'No se encontró la factura con ID: ' || v_id_factura);
        END;

        UPDATE facturas SET
               estado             = 'TIMBRADA',
               fecha_modificacion = SYSDATE,
               MODIFICADO_POR     = NVL(p_usuario, v('APP_USER'))
         WHERE id_factura         = v_id_factura;

        IF SQL%ROWCOUNT = 0 THEN
            raise_application_error(-20003, 'No se encontró la factura con ID: ' || v_id_factura);
        END IF;

        -- El inventario se mueve con la factura EMITIDA (2026-11-24) y entra con la
        -- nota de credito. Antes de remata_origen y en la misma transaccion.
        pkg_inventario.prc_desde_factura(v_id_factura, p_usuario);

        BEGIN
            SELECT id_presupuesto
              INTO v_id_presupuesto
              FROM facturas
             WHERE id_factura = v_id_factura;
        EXCEPTION
            WHEN OTHERS THEN
                v_id_presupuesto := NULL;
        END; -- <--- CORREGIDO: Era END IF;, debe ser END;

        IF v_id_presupuesto IS NOT NULL AND v_id_presupuesto > 0 THEN
            UPDATE presupuestos SET
                   estado             = 'FACTURADO',
                   fecha_modificacion = SYSDATE,
                   MODIFICADO_POR     = NVL(p_usuario, v('APP_USER'))
             WHERE id_presupuesto     = v_id_presupuesto;
        END IF;

        -- Si lo procesado es una nota, la factura que acredita cambia de saldo.
        remata_origen(v_id_factura, p_usuario);
    EXCEPTION
        WHEN OTHERS THEN
            -- Sin ROLLBACK, igual que en prc_anular_factura, y con los errores
            -- de negocio propagados tal cual.
            IF SQLCODE BETWEEN -20999 AND -20000 THEN
                RAISE;
            END IF;
            prc_log_error(
                p_usuario   => nvl(v('APP_USER'), 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(SQLCODE)), 5, '0'),
                p_mensaje   => 'No se pudo procesar la factura',
                p_detalle   => SQLERRM,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20003,
                'No se pudo procesar la factura. Avisa al administrador.');
    END prc_procesar_factura;

--------------------------------------------------------------------------------
-- 7. COMPROBANTE DE RETENCION DEL CLIENTE (DOCUMENTO YA EMITIDO)
--------------------------------------------------------------------------------
    -- El comprobante llega dias despues de emitir la factura, cuando ya esta
    -- TIMBRADA/PARCIAL/PAGADA y fn_factura_editable la cierra. Esto NO es una
    -- edicion del documento: solo se anota el numero en su columna. No se toca
    -- el estado, los importes ni RETENCION_IVA_BS (que ya se calculo al emitir).
    PROCEDURE prc_registrar_comprobante_retencion (
        p_id_factura IN NUMBER,
        p_nro        IN VARCHAR2,
        p_usuario    IN VARCHAR2
    ) IS
        v_id_factura NUMBER := fn_clean_num(TO_CHAR(p_id_factura));
        v_empresa    NUMBER;
        v_folio      VARCHAR2(30);
        v_estado     VARCHAR2(20);
    BEGIN
        BEGIN
            SELECT id_empresa, folio_factura, UPPER(estado)
              INTO v_empresa, v_folio, v_estado
              FROM facturas
             WHERE id_factura = v_id_factura;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                raise_application_error(-20085,
                    'La factura ' || p_id_factura || ' no existe.');
        END;

        -- Seguridad primero: sin esto un POST con un id ajeno escribiria el
        -- comprobante en la factura de otra empresa.
        IF NOT fn_usuario_empresa_valida(p_usuario, v_empresa) THEN
            raise_application_error(-20003,
                'No tiene acceso a la empresa indicada.');
        END IF;

        -- Una factura anulada no admite papeles: su comprobante ya no respalda nada.
        IF v_estado = 'ANULADA' THEN
            raise_application_error(-20024,
                'La factura ' || v_folio || ' esta ANULADA: '
                || 'no se puede registrar un comprobante de retencion.');
        END IF;

        IF TRIM(p_nro) IS NULL
           OR NOT REGEXP_LIKE(TRIM(p_nro), '^[0-9]{14}$') THEN
            raise_application_error(-20081,
                'El comprobante de retencion del cliente debe tener 14 digitos (AAAAMM + 8).');
        END IF;

        UPDATE facturas set nro_comprobante_retencion = TRIM(p_nro),
               modificado_por            = p_usuario,
               fecha_modificacion        = SYSTIMESTAMP
         WHERE id_factura = v_id_factura;
    END prc_registrar_comprobante_retencion;

END pkg_facturacion;
/

declare
    v_n number;
begin
    dbms_utility.compile_schema('WKSP_SYPEXWS', false);
    select count(*) into v_n from all_objects where owner = 'WKSP_SYPEXWS' and status = 'INVALID';
    if v_n > 0 then
        raise_application_error(-20100, 'Hay ' || v_n || ' objetos invalidos');
    end if;
end;
/
