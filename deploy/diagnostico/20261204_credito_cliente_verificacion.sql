-- =============================================================================
-- 20261204_credito_cliente_verificacion.sql
--
-- V16a, credito del cliente (2026-12-04): dias, limite y control (sin control / aviso / bloquear). Todo
-- dentro de UNA transaccion que se deshace (empresa 1): cliente, facturas, cobros y folios. No deja nada.
--
--   C1 las columnas existen con su CHECK (control N/A/B, dias 0..365, limite >= 0)
--   C2 sin control (N) se procesa cualquier monto
--   C3 con bloqueo (B): hasta el limite se procesa (el limite exacto entra); pasarse da -20240
--   C4 el credito en uso = lo que debe (facturas procesadas) en Bs; un borrador no cuenta
--   C5 un cobro baja el credito en uso y deja procesar lo que antes se bloqueaba
--   C6 una factura en divisas cuenta a su tasa (1 USD a 1.000 = 1.000 Bs)
--   C7 con aviso (A): se procesa aunque pase y fn_aviso_credito avisa; sin pasarse o sin control no avisa
--   C8 las pantallas: la ficha del cliente (21) tiene los campos y los guarda, la factura (9) propone la
--      condicion de pago del cliente y Facturacion (8) agrega el aviso al mensaje
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261204_credito_cliente_verificacion.sql
-- FALLAS=0 = EXITO (el runner sale con codigo 1 aunque sea verde: se lee el mensaje).
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

begin
    begin execute immediate 'drop table tmp_cre_fallas purge'; exception when others then null; end;
end;
/

create table tmp_cre_fallas (caso varchar2(500))
/

declare
    U       constant varchar2(20) := 'diag.cre';
    v_cli   number;
    v_fac   number;
    v_n     number;
    v_forma number;
    v_rec   number;
    v_txt   varchar2(500);
    type t_txt is table of varchar2(500);
    v_out   t_txt := t_txt();

    procedure falla(p varchar2) is
    begin
        v_out.extend;
        v_out(v_out.count) := substr(p, 1, 490);
    end falla;

    -- una factura de venta en borrador del cliente, con una linea de p_total (en la moneda dada)
    function nueva(p_total number, p_mon varchar2 default 'VES', p_tc number default 1) return number is
        v_id number := null;
    begin
        pkg_facturacion.prc_guardar_factura(
            p_id_factura => v_id, p_id_empresa => 1, p_folio_factura => 'X',
            p_id_cliente => v_cli, p_id_presupuesto => null,
            p_rfc_emisor => 'J-1', p_rfc_receptor => 'J-2', p_uuid_fiscal => null,
            p_uso_cfdi => null, p_forma_pago => null, p_metodo_pago => null,
            p_condicion_pago => null, p_fecha_emision => to_char(sysdate, 'DD/MM/YYYY'),
            p_fecha_vencimiento => null, p_estado => 'PENDIENTE',
            p_subtotal => p_total, p_monto_impuesto => 0, p_monto_total => p_total,
            p_observaciones => 'prueba credito', p_cod_moneda => p_mon, p_tipo_cambio => p_tc,
            p_usuario => U, p_tipo_documento => 'FAC');
        insert into facturas_det (id_factura, num_linea, descripcion, cantidad, precio_unitario,
                                  id_impuesto, porcentaje_impuesto, monto_impuesto, subtotal_linea,
                                  monto_total_linea, tasa_cambio_aplicada, subtotal_bs, total_bs)
        values (v_id, 1, 'Servicio', 1, p_total, 1, 0, 0, p_total, p_total, p_tc, p_total * p_tc, p_total * p_tc);
        return v_id;
    end nueva;

    -- procesa y devuelve el codigo de error (0 si salio bien)
    function procesa(p_id number) return number is
    begin
        pkg_facturacion.prc_procesar_factura(p_id, U);
        return 0;
    exception
        when others then
            return sqlcode;
    end procesa;

    procedure control(p_ctl varchar2, p_lim number) is
    begin
        update clientes set control_credito = p_ctl, limite_credito = p_lim where id_cliente = v_cli;
    end control;
begin
    savepoint sp_v16;

    insert into usuario (username, email, password_hash, estado, id_empresa, rol_id, debe_cambiar_clave, reintentos_fallidos)
    values (U, U || '@synpex.local', 'x', 'ACTIVO', 1, (select id_rol from syn_roles where codigo_rol = 'ADMIN'), 'N', 0);
    insert into usuario_empresa (usuario_id, id_empresa)
    select usuario_id, 1 from usuario where username = U
       and not exists (select 1 from usuario_empresa x where x.usuario_id = usuario.usuario_id and x.id_empresa = 1);

    insert into clientes (id_empresa, rif, razon_social, es_agente_retencion, porcentaje_retencion)
    values (1, 'J-TESTCRE-1', 'Cliente de credito', 'N', 0) returning id_cliente into v_cli;

    -- C1
    select count(*) into v_n from all_tab_columns
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES' and column_name in ('DIAS_CREDITO', 'LIMITE_CREDITO', 'CONTROL_CREDITO');
    if v_n <> 3 then falla('C1: faltan columnas de credito en CLIENTES (' || v_n || ' de 3)'); end if;
    for x in (select 'update clientes set control_credito = ''X'' where id_cliente = ' || v_cli q from dual
              union all select 'update clientes set dias_credito = 400 where id_cliente = ' || v_cli from dual
              union all select 'update clientes set limite_credito = -1 where id_cliente = ' || v_cli from dual) loop
        begin
            savepoint sp_chk;
            execute immediate x.q;
            falla('C1: acepto un valor invalido: ' || x.q);
            rollback to sp_chk;
        exception
            when others then
                rollback to sp_chk;
                if sqlcode <> -2290 then falla('C1: codigo ' || sqlcode || ' en ' || x.q); end if;
        end;
    end loop;

    -- C2: sin control
    control('N', 1000);
    v_fac := nueva(5000);
    if procesa(v_fac) <> 0 then falla('C2: sin control no se proceso una factura de 5.000 con limite 1.000'); end if;

    -- C3/C4: con bloqueo; lo anterior (5.000 procesados) ya es deuda: el limite sube para probar
    control('B', 6000);
    if fn_credito_usado_cliente(v_cli) <> 5000 then
        falla('C4: el credito en uso debia ser 5.000 y es ' || fn_credito_usado_cliente(v_cli));
    end if;
    v_fac := nueva(1000);
    if procesa(v_fac) <> 0 then falla('C3: 5.000 + 1.000 = 6.000 (el limite exacto) debia procesarse'); end if;
    v_fac := nueva(1);
    v_n := procesa(v_fac);
    if v_n <> -20240 then falla('C3: pasarse del limite debia dar -20240 y dio ' || v_n); end if;
    select estado into v_txt from facturas where id_factura = v_fac;
    if v_txt <> 'PENDIENTE' then falla('C3: la factura bloqueada debe seguir PENDIENTE y esta ' || v_txt); end if;
    -- un borrador no cuenta como deuda
    if fn_credito_usado_cliente(v_cli) <> 6000 then
        falla('C4: con un borrador bloqueado la deuda debia seguir en 6.000 y es ' || fn_credito_usado_cliente(v_cli));
    end if;

    -- C5: un cobro libera credito
    select min(id_forma_pago) into v_forma from forma_pago where activo = 'Y' and nvl(genera_igtf, 'N') = 'N' and codigo <> 'SALDO_FAVOR';
    select id_factura into v_n from (select id_factura from facturas where id_cliente = v_cli and estado = 'TIMBRADA'
                                      order by monto_total fetch first 1 rows only);
    pkg_cobros.prc_registrar_cobro(p_id_factura => v_n, p_fecha => trunc(sysdate), p_id_forma_pago => v_forma,
        p_cod_moneda => 'VES', p_monto => 1000, p_usuario => U, p_id_recibo => v_rec, p_aplica_igtf => 'N');
    if fn_credito_usado_cliente(v_cli) <> 5000 then
        falla('C5: tras cobrar 1.000 la deuda debia ser 5.000 y es ' || fn_credito_usado_cliente(v_cli));
    end if;
    v_fac := nueva(1000);
    if procesa(v_fac) <> 0 then falla('C5: con 1.000 de credito liberado debia procesarse una factura de 1.000'); end if;
    v_fac := nueva(1);
    if procesa(v_fac) <> -20240 then falla('C5: lleno de nuevo el limite debia bloquear'); end if;

    -- C6: divisas a la tasa del documento
    control('B', 100000);
    v_cli := v_cli;   -- mismo cliente
    declare
        v_antes number := fn_credito_usado_cliente(v_cli);
    begin
        v_fac := nueva(1, 'USD', 1000);
        if procesa(v_fac) <> 0 then falla('C6: la factura en USD no se proceso'); end if;
        if fn_credito_usado_cliente(v_cli) - v_antes <> 1000 then
            falla('C6: 1 USD a 1.000 debia sumar 1.000 Bs y sumo ' || (fn_credito_usado_cliente(v_cli) - v_antes));
        end if;
    end;

    -- C7: aviso
    control('A', 7001);   -- debe 7.000: con 1 mas queda justo en el limite (7.001) y no pasa
    v_fac := nueva(1);
    if procesa(v_fac) <> 0 then falla('C7: con aviso debia procesarse'); end if;
    if fn_aviso_credito(v_fac) is not null then falla('C7: justo en el limite no debia haber aviso'); end if;
    v_fac := nueva(500);
    if procesa(v_fac) <> 0 then falla('C7: con aviso debia procesarse aunque pase el limite'); end if;
    v_txt := fn_aviso_credito(v_fac);
    if v_txt is null or instr(v_txt, 'AVISO') = 0 or instr(v_txt, 'Cliente de credito') = 0 then
        falla('C7: pasado el limite debia avisar y dio [' || v_txt || ']');
    end if;
    control('N', 7000);
    if fn_aviso_credito(v_fac) is not null then falla('C7: sin control no debe avisar'); end if;
    control('B', 7000);
    if fn_aviso_credito(v_fac) is not null then falla('C7: con bloqueo no hay aviso (se bloquea)'); end if;

    -- C8: pantallas
    select count(*) into v_n from apex_application_page_items
     where application_id = 100 and page_id = 21
       and item_name in ('P21_DIAS_CREDITO', 'P21_LIMITE_CREDITO', 'P21_CONTROL_CREDITO', 'P21_CREDITO_USADO');
    if v_n <> 4 then falla('C8: la ficha del cliente no tiene los 4 campos de credito (' || v_n || ')'); end if;
    select count(*) into v_n from apex_application_page_proc
     where application_id = 100 and page_id = 21 and instr(upper(process_source), 'CONTROL_CREDITO') > 0;
    if v_n < 2 then falla('C8: la ficha no carga y guarda control_credito (' || v_n || ' procesos)'); end if;
    select count(*) into v_n from apex_application_page_proc
     where application_id = 100 and page_id = 8 and instr(upper(process_source), 'FN_AVISO_CREDITO') > 0;
    if v_n <> 1 then falla('C8: Facturacion no agrega el aviso de credito al procesar'); end if;
    select count(*) into v_n from apex_application_page_da
     where application_id = 100 and page_id = 9 and static_id = 'condicion-del-cliente';
    if v_n <> 1 then falla('C8: la factura no propone la condicion de pago del cliente'); end if;

    rollback to sp_v16;
    rollback;
    for i in 1 .. v_out.count loop
        insert into tmp_cre_fallas values (v_out(i));
    end loop;
    commit;
exception
    when others then
        v_txt := substr(sqlerrm, 1, 300);
        rollback;
        insert into tmp_cre_fallas values (substr('ERROR: ' || v_txt || ' ' || dbms_utility.format_error_backtrace, 1, 490));
        for i in 1 .. v_out.count loop
            insert into tmp_cre_fallas values (v_out(i));
        end loop;
        commit;
end;
/

declare
    v_fallas number;
    v_lista  varchar2(3000);
begin
    select count(*) into v_fallas from tmp_cre_fallas;
    select substrb(listagg(caso, ' | ' on overflow truncate) within group (order by caso), 1, 3000)
      into v_lista from tmp_cre_fallas;
    execute immediate 'drop table tmp_cre_fallas purge';
    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || ' | ' || v_lista, 1, 3000));
end;
/
