-- =============================================================================
-- 20261203_movimientos_fondos_verificacion.sql
--
-- V5, otros movimientos de caja y banco (pkg_movimientos y su integracion con la conciliacion y la
-- contabilidad). Todo ocurre dentro de UNA transaccion que se deshace (rollback): cuentas, movimientos,
-- conciliaciones, asientos y el contador de folios MOVIMIENTO. No deja nada. Empresa 1 (Venezuela).
--
--   M1 comision bancaria: 1 linea de salida (M-000001...), monto en Bs igual al monto
--   M2 interes ganado: 1 linea de entrada
--   M3 deposito de caja a banco: 2 lineas (sale de la caja, entra al banco)
--   M4 transferencia entre monedas distintas: exige el monto de destino; guarda cada linea en su moneda
--   M5 reglas: tipo, deposito desde banco, mismo origen y destino, monedas, fecha futura, monto cero,
--      cuenta de otra empresa y usuario sin acceso
--   M6 conciliacion: las lineas se marcan (solo en la cuenta que les toca), suman con su signo al saldo
--      del sistema y la conciliacion cierra cuando el banco coincide
--   M7 un periodo ya cerrado no admite movimientos nuevos (-20234)
--   M8 anular: se bloquea con la conciliacion cerrada (-20236); en una abierta, la linea se libera
--   M9 contabilidad: comision (gasto / banco), interes ganado (banco / ingreso), deposito (banco / caja);
--      repetir no duplica; anular un movimiento ya contabilizado genera su reverso
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261203_movimientos_fondos_verificacion.sql
-- FALLAS=0 = EXITO (el runner sale con codigo 1 aunque sea verde: se lee el mensaje).
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

begin
    begin execute immediate 'drop table tmp_mov_fallas purge'; exception when others then null; end;
end;
/

create table tmp_mov_fallas (caso varchar2(500))
/

declare
    U       constant varchar2(20) := 'diag.mov';
    v_hoy   date := trunc(sysdate);
    v_anio  number := extract(year from sysdate);
    v_mes   number := extract(month from sysdate);
    v_caja  number;
    v_ban   number;
    v_usd   number;
    v_m1    number; v_m2 number; v_m3 number; v_m4 number; v_m5 number; v_m6 number; v_m7 number;
    v_n     number;
    v_x     number;
    v_s     number;
    v_conc  number;
    v_conc2 number;
    v_cre   number; v_rev number; v_err number; v_det varchar2(4000);
    v_otra  number;
    v_tasa  number;
    v_cban  number;
    v_ccaja number;
    type t_txt is table of varchar2(500);
    v_out   t_txt := t_txt();

    procedure falla(p varchar2) is
    begin
        v_out.extend;
        v_out(v_out.count) := substr(p, 1, 490);
    end falla;

    -- ejecuta un registro que DEBE fallar con el codigo esperado
    procedure debe_fallar(p_caso varchar2, p_codigo number, p_tipo varchar2, p_fecha date, p_o number, p_d number,
                          p_monto number, p_dest number, p_usr varchar2 default U, p_emp number default 1) is
        v_id number;
    begin
        pkg_movimientos.prc_registrar(p_emp, p_tipo, p_fecha, p_o, p_d, p_monto, p_dest, 'prueba', 'DIAG', p_usr, v_id);
        falla(p_caso || ': se acepto y debia fallar con ' || p_codigo);
    exception
        when others then
            if sqlcode <> p_codigo then
                falla(p_caso || ': codigo ' || sqlcode || ' (' || substr(sqlerrm, 1, 120) || '), se esperaba ' || p_codigo);
            end if;
    end debe_fallar;

    function saldo_ctb(p_codigo varchar2) return number is
        v number;
    begin
        select nvl(sum(d.debe - d.haber), 0) into v
          from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
          join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
         where a.id_empresa = 1 and a.doc_tipo = 'MOVIMIENTO' and a.estado in ('CONFIRMADO', 'REVERSADO')
           and c.codigo = p_codigo;
        return v;
    end saldo_ctb;
begin
    savepoint sp_v5;

    insert into usuario (username, email, password_hash, estado, id_empresa, rol_id, debe_cambiar_clave, reintentos_fallidos)
    values (U, U || '@synpex.local', 'x', 'ACTIVO', 1, (select id_rol from syn_roles where codigo_rol = 'ADMIN'), 'N', 0);
    insert into usuario_empresa (usuario_id, id_empresa)
    select usuario_id, 1 from usuario where username = U
       and not exists (select 1 from usuario_empresa x where x.usuario_id = usuario.usuario_id and x.id_empresa = 1);

    insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
    values (1, 'DIAG MOV CAJA', 'CAJA', null, 'VES', 'N', 'ACTIVO', 'DIAG') returning id_cuenta into v_caja;
    insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
    values (1, 'DIAG MOV BANCO', 'BANCO', 'Banco DIAG', 'VES', 'N', 'ACTIVO', 'DIAG') returning id_cuenta into v_ban;
    insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
    values (1, 'DIAG MOV USD', 'BANCO', 'Banco DIAG', 'USD', 'N', 'ACTIVO', 'DIAG') returning id_cuenta into v_usd;
    v_tasa := nvl(fn_tasa_ves(v_hoy, 'USD'), 0);

    -- M1: comision
    pkg_movimientos.prc_registrar(1, 'COMISION', v_hoy, v_ban, null, 50, null, 'Comision mensual', 'REF-1', U, v_m1);
    select count(*) into v_n from movimientos_fondos m where m.id_movimiento = v_m1 and m.tipo = 'COMISION'
       and m.numero like 'M-%' and m.estado = 'ACTIVO';
    if v_n <> 1 then falla('M1: la comision no quedo con su numero M- y su estado'); end if;
    select count(*) into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m1 and l.id_cuenta = v_ban
       and l.signo = -1 and l.monto = 50 and l.monto_bs = 50 and l.tipo_cambio = 1 and l.cod_moneda = 'VES';
    if v_n <> 1 then falla('M1: la linea de la comision no es una salida de 50 Bs del banco'); end if;
    select count(*) into v_n from movimientos_fondos_lin where id_movimiento = v_m1;
    if v_n <> 1 then falla('M1: la comision debe tener 1 linea y tiene ' || v_n); end if;

    -- M2: interes ganado
    pkg_movimientos.prc_registrar(1, 'INTERES_GANADO', v_hoy, v_ban, null, 12.34, null, 'Interes del mes', 'REF-2', U, v_m2);
    select count(*) into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m2 and l.signo = 1 and l.monto = 12.34;
    if v_n <> 1 then falla('M2: el interes ganado no es una entrada de 12,34'); end if;

    -- M3: deposito de caja a banco
    pkg_movimientos.prc_registrar(1, 'DEPOSITO', v_hoy, v_caja, v_ban, 200, null, 'Deposito de caja', 'REF-3', U, v_m3);
    select count(*) into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m3
       and ((l.id_cuenta = v_caja and l.signo = -1 and l.monto = 200) or (l.id_cuenta = v_ban and l.signo = 1 and l.monto = 200));
    if v_n <> 2 then falla('M3: el deposito debe sacar 200 de la caja y meterlos al banco (' || v_n || ' lineas bien)'); end if;

    -- M4: transferencia entre monedas
    if v_tasa > 0 then
        debe_fallar('M4 sin monto de destino', -20232, 'TRANSFERENCIA', v_hoy, v_ban, v_usd, 9000, null);
        pkg_movimientos.prc_registrar(1, 'TRANSFERENCIA', v_hoy, v_ban, v_usd, 9000, 10, 'A dolares', 'REF-4', U, v_m4);
        select count(*) into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m4
           and ((l.id_cuenta = v_ban and l.signo = -1 and l.monto = 9000 and l.cod_moneda = 'VES')
             or (l.id_cuenta = v_usd and l.signo = 1 and l.monto = 10 and l.cod_moneda = 'USD'
                 and abs(l.tipo_cambio - v_tasa) < 0.000001 and l.monto_bs = round(10 * v_tasa, 2)));
        if v_n <> 2 then falla('M4: cada linea debe quedar en su moneda y con la tasa del dia'); end if;
    end if;

    -- M5: reglas
    debe_fallar('M5 tipo invalido', -20231, 'OTRO', v_hoy, v_ban, null, 10, null);
    debe_fallar('M5 deposito desde banco', -20231, 'DEPOSITO', v_hoy, v_ban, v_caja, 10, null);
    debe_fallar('M5 mismo origen y destino', -20231, 'TRANSFERENCIA', v_hoy, v_ban, v_ban, 10, null);
    debe_fallar('M5 sin destino', -20231, 'TRANSFERENCIA', v_hoy, v_ban, null, 10, null);
    debe_fallar('M5 misma moneda con otro destino', -20232, 'TRANSFERENCIA', v_hoy, v_ban, v_caja, 10, 11);
    debe_fallar('M5 fecha futura', -20232, 'COMISION', v_hoy + 1, v_ban, null, 10, null);
    debe_fallar('M5 sin fecha', -20232, 'COMISION', null, v_ban, null, 10, null);
    debe_fallar('M5 monto cero', -20232, 'COMISION', v_hoy, v_ban, null, 0, null);
    debe_fallar('M5 monto negativo', -20232, 'COMISION', v_hoy, v_ban, null, -5, null);
    debe_fallar('M5 usuario sin acceso', -20230, 'COMISION', v_hoy, v_ban, null, 10, null, 'nadie.no.existe');
    select min(id_cuenta) into v_otra from cuentas_fondos where id_empresa <> 1 and id_empresa < 900000;
    if v_otra is not null then
        debe_fallar('M5 cuenta de otra empresa', -20230, 'COMISION', v_hoy, v_otra, null, 10, null);
    end if;
    update cuentas_fondos set estado = 'INACTIVO' where id_cuenta = v_caja;
    debe_fallar('M5 cuenta inactiva', -20230, 'COMISION', v_hoy, v_caja, null, 10, null);
    update cuentas_fondos set estado = 'ACTIVO' where id_cuenta = v_caja;

    -- M6: conciliacion del banco
    v_conc := pkg_conciliacion.fn_abrir(v_ban, v_hoy, v_hoy, U);
    select l.id_linea into v_x from movimientos_fondos_lin l where l.id_movimiento = v_m1;
    select l.id_linea into v_s from movimientos_fondos_lin l where l.id_movimiento = v_m2;
    pkg_conciliacion.prc_marcar(v_conc, '[{"t":"M","id":' || v_x || ',"ok":1},{"t":"M","id":' || v_s || ',"ok":1}]', U);
    -- la linea de la CAJA del deposito no se puede marcar en la conciliacion del BANCO
    select l.id_linea into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m3 and l.id_cuenta = v_caja;
    pkg_conciliacion.prc_marcar(v_conc, '[{"t":"M","id":' || v_n || ',"ok":1}]', U);
    select count(*) into v_n from movimientos_fondos_lin where id_conciliacion = v_conc;
    if v_n <> 2 then falla('M6: en la conciliacion del banco deben estar 2 lineas y hay ' || v_n); end if;
    select l.id_linea into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m3 and l.id_cuenta = v_ban;
    pkg_conciliacion.prc_marcar(v_conc, '[{"t":"M","id":' || v_n || ',"ok":1}]', U);
    -- 0 - 50 + 12,34 + 200 = 162,34
    if pkg_conciliacion.fn_saldo_sistema(v_conc) <> 162.34 then
        falla('M6: el saldo del sistema debia ser 162,34 y es ' || pkg_conciliacion.fn_saldo_sistema(v_conc));
    end if;
    if v_tasa > 0 then
        -- la linea en Bs de la transferencia a dolares (el banco VES) tambien cuenta: -9000
        select l.id_linea into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m4 and l.id_cuenta = v_ban;
        pkg_conciliacion.prc_marcar(v_conc, '[{"t":"M","id":' || v_n || ',"ok":1}]', U);
        if pkg_conciliacion.fn_saldo_sistema(v_conc) <> 162.34 - 9000 then
            falla('M6: con la transferencia el saldo debia ser ' || (162.34 - 9000) || ' y es ' || pkg_conciliacion.fn_saldo_sistema(v_conc));
        end if;
        pkg_conciliacion.prc_marcar(v_conc, '[{"t":"M","id":' || v_n || ',"ok":0}]', U);
    end if;
    begin
        pkg_conciliacion.prc_cerrar(v_conc, 100, U);
        falla('M6: cerro con el banco en 100 y el sistema en 162,34');
    exception
        when others then
            if sqlcode <> -20172 then falla('M6: codigo ' || sqlcode || ' al cerrar con diferencia'); end if;
    end;
    pkg_conciliacion.prc_cerrar(v_conc, 162.34, U);
    select count(*) into v_n from conciliaciones where id_conciliacion = v_conc and estado = 'CERRADA' and diferencia = 0;
    if v_n <> 1 then falla('M6: la conciliacion no quedo CERRADA con diferencia 0'); end if;

    -- M7: periodo cerrado
    debe_fallar('M7 periodo cerrado', -20234, 'COMISION', v_hoy, v_ban, null, 5, null);
    debe_fallar('M7 destino con periodo cerrado', -20234, 'DEPOSITO', v_hoy, v_caja, v_ban, 5, null);

    -- M8: anular
    begin
        pkg_movimientos.prc_anular(v_m1, U);
        falla('M8: anulo un movimiento de una conciliacion cerrada');
    exception
        when others then
            if sqlcode <> -20236 then falla('M8: codigo ' || sqlcode || ' al anular con conciliacion cerrada'); end if;
    end;
    pkg_movimientos.prc_registrar(1, 'COMISION', v_hoy, v_caja, null, 7, null, 'Comision de caja', 'REF-6', U, v_m6);
    v_conc2 := pkg_conciliacion.fn_abrir(v_caja, v_hoy, v_hoy, U);
    select l.id_linea into v_x from movimientos_fondos_lin l where l.id_movimiento = v_m6;
    pkg_conciliacion.prc_marcar(v_conc2, '[{"t":"M","id":' || v_x || ',"ok":1}]', U);
    if pkg_conciliacion.fn_saldo_sistema(v_conc2) <> -7 then
        falla('M8: el saldo de la caja con la comision debia ser -7 y es ' || pkg_conciliacion.fn_saldo_sistema(v_conc2));
    end if;
    pkg_movimientos.prc_anular(v_m6, U);
    select count(*) into v_n from movimientos_fondos_lin l where l.id_movimiento = v_m6 and l.estado = 'ANULADO'
       and l.id_conciliacion is null and l.conciliado = 'N';
    if v_n <> 1 then falla('M8: anulada, la linea debe quedar ANULADA y fuera de la conciliacion'); end if;
    if pkg_conciliacion.fn_saldo_sistema(v_conc2) <> 0 then
        falla('M8: anulado el movimiento el saldo de la caja debia volver a 0 y es ' || pkg_conciliacion.fn_saldo_sistema(v_conc2));
    end if;
    select count(*) into v_n from movimientos_fondos where id_movimiento = v_m6 and estado = 'ANULADO';
    if v_n <> 1 then falla('M8: el movimiento debe quedar ANULADO'); end if;
    pkg_movimientos.prc_anular(v_m6, U);   -- repetir no falla ni cambia nada
    pkg_conciliacion.prc_anular(v_conc2, U);

    -- M9: contabilidad
    select count(*) into v_n from ctb_cuentas where id_empresa = 1;
    if v_n = 0 then
        v_n := pkg_contabilidad.fn_instalar_plan(1, U);
    end if;
    pkg_contabilidad.prc_contabilizar_periodo(1, v_anio, v_mes, U, v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where id_empresa = 1 and doc_tipo = 'MOVIMIENTO'
       and id_doc in (v_m1, v_m2, v_m3, v_m4) and estado = 'CONFIRMADO';
    if v_n <> case when v_tasa > 0 then 4 else 3 end then
        falla('M9: se esperaban ' || case when v_tasa > 0 then 4 else 3 end || ' asientos de movimientos y hay ' || v_n
              || ' (errores del lote: ' || v_err || ' ' || substr(v_det, 1, 200) || ')');
    end if;
    select count(*) into v_n from ctb_asientos where id_empresa = 1 and doc_tipo = 'MOVIMIENTO' and id_doc = v_m6;
    if v_n <> 0 then falla('M9: un movimiento anulado antes de contabilizar no debe tener asiento'); end if;
    -- comision: debe gasto 50, haber banco; interes: debe banco 12,34, haber ingreso; deposito: debe banco, haber caja
    if saldo_ctb('6.2.1.20.010') <> 50 then falla('M9: comisiones bancarias debia ser 50 y es ' || saldo_ctb('6.2.1.20.010')); end if;
    if saldo_ctb('4.3.1.10.090') <> -12.34 then falla('M9: ingreso por interes debia ser -12,34 y es ' || saldo_ctb('4.3.1.10.090')); end if;
    v_cban := pkg_contabilidad.fn_cuenta_fondo(v_ban, U);     -- (hace DML: no va dentro de un SELECT)
    v_ccaja := pkg_contabilidad.fn_cuenta_fondo(v_caja, U);
    select count(*) into v_n from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
      where a.doc_tipo = 'MOVIMIENTO' and a.id_doc = v_m3 and a.id_empresa = 1
        and ((d.id_cuenta_ctb = v_cban and d.debe = 200) or (d.id_cuenta_ctb = v_ccaja and d.haber = 200));
    if v_n <> 2 then falla('M9: el deposito debe debitar el banco y acreditar la caja por 200 (' || v_n || ' lineas bien)'); end if;
    select count(*) into v_n from ctb_asientos a where a.id_empresa = 1 and a.doc_tipo = 'MOVIMIENTO' and a.id_doc = v_m1
       and (select nvl(sum(debe), 0) - nvl(sum(haber), 0) from ctb_asiento_det where id_asiento = a.id_asiento) = 0;
    if v_n <> 1 then falla('M9: el asiento de la comision no cuadra'); end if;
    -- repetir no duplica
    pkg_contabilidad.prc_contabilizar_periodo(1, v_anio, v_mes, U, v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where id_empresa = 1 and doc_tipo = 'MOVIMIENTO' and id_doc = v_m1;
    if v_n <> 1 then falla('M9: contabilizar de nuevo duplico el asiento de la comision (' || v_n || ')'); end if;
    -- anular uno contabilizado: su reverso
    pkg_movimientos.prc_registrar(1, 'COMISION', v_hoy, v_caja, null, 3, null, 'Comision a anular', 'REF-7', U, v_m7);
    pkg_contabilidad.prc_contabilizar_periodo(1, v_anio, v_mes, U, v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where id_empresa = 1 and doc_tipo = 'MOVIMIENTO' and id_doc = v_m7 and estado = 'CONFIRMADO';
    if v_n <> 1 then falla('M9: la comision nueva no se contabilizo'); end if;
    pkg_movimientos.prc_anular(v_m7, U);
    pkg_contabilidad.prc_contabilizar_periodo(1, v_anio, v_mes, U, v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where id_empresa = 1 and doc_tipo = 'MOVIMIENTO' and id_doc = v_m7 and estado = 'REVERSADO';
    if v_n <> 1 then falla('M9: al anular el movimiento contabilizado su asiento debia quedar REVERSADO'); end if;
    if saldo_ctb('6.2.1.20.010') <> 50 then
        falla('M9: tras el reverso las comisiones debian seguir en 50 y son ' || saldo_ctb('6.2.1.20.010'));
    end if;

    rollback to sp_v5;
    rollback;
    for i in 1 .. v_out.count loop
        insert into tmp_mov_fallas values (v_out(i));
    end loop;
    commit;
exception
    when others then
        v_det := substr(sqlerrm, 1, 400);
        rollback;
        insert into tmp_mov_fallas values (substr('ERROR: ' || v_det || ' ' || dbms_utility.format_error_backtrace, 1, 490));
        for i in 1 .. v_out.count loop
            insert into tmp_mov_fallas values (v_out(i));
        end loop;
        commit;
end;
/

declare
    v_fallas number;
    v_lista  varchar2(3000);
begin
    select count(*) into v_fallas from tmp_mov_fallas;
    select substrb(listagg(caso, ' | ' on overflow truncate) within group (order by caso), 1, 3000)
      into v_lista from tmp_mov_fallas;
    execute immediate 'drop table tmp_mov_fallas purge';
    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || ' | ' || v_lista, 1, 3000));
end;
/
