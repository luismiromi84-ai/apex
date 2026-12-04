-- =============================================================================
-- 20261204_ajustes_verificacion.sql
--
-- V17, ajustes de cuenta (2026-12-04): todo dentro de UNA transaccion que se deshace (empresa 6).
--
--   A1  la tabla existe y su CHECK rechaza monto 0 y un ajuste sin documento
--   A2  ajuste positivo a una factura: sube el saldo, no cambia el estado (TIMBRADA) y no pasa del 5 %
--   A3  ajuste negativo: baja el saldo, deja PARCIAL; si lo deja en cero, PAGADA; no baja mas de lo que se debe
--   A4  validaciones: motivo, monto, fecha, empresa ajena (-20250..-20254)
--   A5  anular un ajuste devuelve el saldo y el estado
--   A6  contabilizar: el asiento del ajuste cuadra y mueve CXC contra DIFERENCIAL_CAMBIARIO; anularlo lo reversa
--   A7  proveedor: el ajuste mueve el saldo de la compra y su estado
--   A8  las pantallas: la 62 existe con guarda de rol
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261204_ajustes_verificacion.sql
-- FALLAS=0 = EXITO (el runner sale con codigo 1 aunque sea verde: se lee el mensaje).
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

begin
    begin execute immediate 'drop table tmp_aju_fallas purge'; exception when others then null; end;
end;
/

create table tmp_aju_fallas (caso varchar2(500))
/

declare
    U       constant varchar2(20) := 'diag.aju';
    v_cli   number;
    v_fac   number;
    v_n     number;
    v_forma number;
    v_rec   number;
    v_aj    number;
    v_cre   number; v_rev number; v_err number; v_det varchar2(4000);
    v_s     number;
    v_prov  number; v_comp number;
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
            p_id_factura => v_id, p_id_empresa => 6, p_folio_factura => 'X',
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

    function ajusta(p_tipo varchar2, p_doc number, p_monto number, p_motivo varchar2 default 'prueba',
                    p_fecha date default null, p_emp number default 6) return number is
    begin
        pkg_ajustes.prc_registrar(p_emp, p_tipo, p_doc, nvl(p_fecha, trunc(sysdate)), p_monto, p_motivo, U, v_aj);
        return 0;
    exception
        when others then
            return sqlcode;
    end ajusta;
begin
    savepoint sp_v17;

    insert into usuario (username, email, password_hash, estado, id_empresa, rol_id, debe_cambiar_clave, reintentos_fallidos)
    values (U, U || '@synpex.local', 'x', 'ACTIVO', 6, (select id_rol from syn_roles where codigo_rol = 'ADMIN'), 'N', 0);
    insert into usuario_empresa (usuario_id, id_empresa)
    select usuario_id, 6 from usuario where username = U
       and not exists (select 1 from usuario_empresa x where x.usuario_id = usuario.usuario_id and x.id_empresa = 6);
    insert into clientes (id_empresa, rif, razon_social, es_agente_retencion, porcentaje_retencion)
    values (6, 'J-TESTAJU-1', 'Cliente de ajustes', 'N', 0) returning id_cliente into v_cli;

    -- A1
    select count(*) into v_n from all_tables where owner = 'WKSP_SYPEXWS' and table_name = 'AJUSTES_CUENTA';
    if v_n <> 1 then falla('A1: no existe AJUSTES_CUENTA'); end if;

    v_fac := nueva(1000);
    if procesa(v_fac) <> 0 then falla('A2: no se proceso la factura base'); end if;
    begin
        savepoint sp_chk;
        insert into ajustes_cuenta (id_empresa, tipo, id_factura, fecha, cod_moneda, monto, monto_bs, motivo)
        values (6, 'C', v_fac, sysdate, 'VES', 0, 0, 'x');
        falla('A1: acepto un ajuste de monto 0');
        rollback to sp_chk;
    exception when others then
        rollback to sp_chk;
        if sqlcode <> -2290 then falla('A1: codigo ' || sqlcode || ' con monto 0'); end if;
    end;
    begin
        savepoint sp_chk;
        insert into ajustes_cuenta (id_empresa, tipo, fecha, cod_moneda, monto, monto_bs, motivo)
        values (6, 'C', sysdate, 'VES', 1, 1, 'x');
        falla('A1: acepto un ajuste sin documento');
        rollback to sp_chk;
    exception when others then
        rollback to sp_chk;
        if sqlcode <> -2290 then falla('A1: codigo ' || sqlcode || ' sin documento'); end if;
    end;

    -- A2: positivo (+10 de 1.000)
    if ajusta('C', v_fac, 10) <> 0 then falla('A2: no registro un ajuste positivo de 10'); end if;
    if fn_saldo_factura(v_fac) <> 1010 then falla('A2: el saldo debia ser 1.010 y es ' || fn_saldo_factura(v_fac)); end if;
    select estado into v_txt from facturas where id_factura = v_fac;
    if v_txt <> 'TIMBRADA' then falla('A2: un ajuste que sube la deuda no cambia el estado y quedo ' || v_txt); end if;
    v_n := ajusta('C', v_fac, 50.01);
    if v_n <> -20254 then falla('A2: pasar del 5 % debia dar -20254 y dio ' || v_n); end if;
    v_n := ajusta('C', v_fac, 50);
    if v_n <> 0 then falla('A2: el 5 % exacto debia entrar y dio ' || v_n); end if;

    -- A3: negativo
    if ajusta('C', v_fac, -20) <> 0 then falla('A3: no registro un ajuste negativo de 20'); end if;
    if fn_saldo_factura(v_fac) <> 1040 then falla('A3: el saldo debia ser 1.040 y es ' || fn_saldo_factura(v_fac)); end if;
    select estado into v_txt from facturas where id_factura = v_fac;
    if v_txt <> 'PARCIAL' then falla('A3: un ajuste que baja la deuda deja PARCIAL y quedo ' || v_txt); end if;

    -- A5: anular el negativo devuelve
    pkg_ajustes.prc_anular(v_aj, U);
    if fn_saldo_factura(v_fac) <> 1060 then falla('A5: anulado el -20 el saldo debia ser 1.060 y es ' || fn_saldo_factura(v_fac)); end if;

    -- A4: validaciones (sobre otra factura de 100 para no mezclar)
    v_s := nueva(100);
    if procesa(v_s) <> 0 then falla('A4: no se proceso la factura de 100'); end if;
    if ajusta('C', v_s, 1, '   ') <> -20252 then falla('A4: sin motivo debia dar -20252'); end if;
    if ajusta('C', v_s, 0) <> -20252 then falla('A4: monto 0 debia dar -20252'); end if;
    if ajusta('C', v_s, 1, 'x', trunc(sysdate) + 5) <> -20252 then falla('A4: fecha futura debia dar -20252'); end if;
    if ajusta('C', v_s, 1, 'x', trunc(sysdate) - 4000) <> -20252 then falla('A4: fecha anterior al documento debia dar -20252'); end if;
    if ajusta('C', v_s, 1, 'x', null, 1) <> -20250 then falla('A4: empresa ajena debia dar -20250'); end if;
    v_n := ajusta('C', 999999999, 1);
    if v_n <> -20253 then falla('A4: documento inexistente debia dar -20253 y dio ' || v_n); end if;
    v_fac := nueva(100);   -- borrador
    if ajusta('C', v_fac, 1) <> -20253 then falla('A4: un borrador no se ajusta (-20253)'); end if;
    -- negativo al limite: baja hasta cero -> PAGADA (100 de saldo; el tope del 5 % lo impide, asi que se cobra casi todo)
    select min(id_forma_pago) into v_forma from forma_pago where activo = 'Y' and nvl(genera_igtf, 'N') = 'N' and codigo <> 'SALDO_FAVOR';
    pkg_cobros.prc_registrar_cobro(p_id_factura => v_s, p_fecha => trunc(sysdate), p_id_forma_pago => v_forma,
        p_cod_moneda => 'VES', p_monto => 96, p_usuario => U, p_id_recibo => v_rec, p_aplica_igtf => 'N');
    if ajusta('C', v_s, -5) <> -20254 then falla('A3: bajar mas que el saldo (4) debia dar -20254'); end if;
    if ajusta('C', v_s, -4) <> 0 then falla('A3: bajar 4 de un saldo de 4 debia entrar'); end if;
    select estado into v_txt from facturas where id_factura = v_s;
    if v_txt <> 'PAGADA' or fn_saldo_factura(v_s) <> 0 then
        falla('A3: con saldo en cero debia quedar PAGADA y esta ' || v_txt || ' / ' || fn_saldo_factura(v_s));
    end if;

    -- A6: contabilizar
    pkg_contabilidad.prc_contabilizar_periodo(6, extract(year from sysdate), extract(month from sysdate), U,
                                              v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where id_empresa = 6 and doc_tipo = 'AJUSTE' and origen = 'AUTOMATICO'
       and estado = 'CONFIRMADO' and total_debe = total_haber;
    if v_n < 3 then falla('A6: debia haber asientos cuadrados de los ajustes vivos y hay ' || v_n || ' | ' || v_cre || '/' || v_err || ' ' || v_det); end if;
    select count(*) into v_n from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
      where a.doc_tipo = 'AJUSTE' and a.id_doc = (select max(id_ajuste) from ajustes_cuenta where monto = 10 and tipo = 'C')
        and d.id_cuenta_ctb = pkg_contabilidad.fn_cuenta(6, 'CXC') and d.debe = 10;
    if v_n <> 1 then falla('A6: el ajuste +10 debia debitar 10 a cuentas por cobrar'); end if;
    select max(id_ajuste) into v_aj from ajustes_cuenta where monto = 10;
    pkg_ajustes.prc_anular(v_aj, U);
    pkg_contabilidad.prc_contabilizar_periodo(6, extract(year from sysdate), extract(month from sysdate), U,
                                              v_cre, v_rev, v_err, v_det);
    select count(*) into v_n from ctb_asientos where doc_tipo = 'AJUSTE' and estado = 'REVERSADO' and id_doc = v_aj;
    if v_n <> 1 then falla('A6: anulado el ajuste su asiento debia quedar reversado'); end if;

    -- A7: proveedor
    insert into proveedores (id_empresa, rif, razon_social) values (6, 'J-TESTAJU-2', 'Proveedor de ajustes')
        returning id_proveedor into v_prov;
    insert into compras (id_empresa, id_proveedor, tipo_documento, folio_factura, nro_control, fecha_emision, cod_moneda,
                         tipo_cambio, subtotal, monto_impuesto, monto_total, estado)
    values (6, v_prov, 'FAC', 'AJU-1', '00-1', trunc(sysdate), 'VES', 1, 1000, 0, 1000, 'REGISTRADA')
        returning id_compra into v_comp;
    if fn_saldo_compra(v_comp) <> 1000 then falla('A7: el saldo de la compra debia ser 1.000 y es ' || fn_saldo_compra(v_comp)); end if;
    if ajusta('P', v_comp, -30) <> 0 then falla('A7: no registro el ajuste -30 a la compra'); end if;
    if fn_saldo_compra(v_comp) <> 970 then falla('A7: el saldo debia ser 970 y es ' || fn_saldo_compra(v_comp)); end if;
    select estado into v_txt from compras where id_compra = v_comp;
    if v_txt <> 'PARCIAL' then falla('A7: debia quedar PARCIAL y esta ' || v_txt); end if;
    pkg_ajustes.prc_anular(v_aj, U);
    select estado into v_txt from compras where id_compra = v_comp;
    if fn_saldo_compra(v_comp) <> 1000 or v_txt <> 'REGISTRADA' then
        falla('A7: anulado el ajuste debia volver a 1.000 / REGISTRADA y esta ' || fn_saldo_compra(v_comp) || ' / ' || v_txt);
    end if;

    -- A8: pantalla
    select count(*) into v_n from apex_application_pages where application_id = 100 and page_id = 62;
    if v_n <> 1 then falla('A8: no existe la pagina 62'); end if;
    select count(*) into v_n from apex_application_page_proc
     where application_id = 100 and page_id = 62 and upper(process_name) like 'VALIDA ROL%';
    if v_n <> 1 then falla('A8: la pagina 62 no tiene su guarda de rol'); end if;

    rollback to sp_v17;
    rollback;
    for i in 1 .. v_out.count loop
        insert into tmp_aju_fallas values (v_out(i));
    end loop;
    commit;
exception
    when others then
        v_txt := substr(sqlerrm, 1, 300);
        rollback;
        insert into tmp_aju_fallas values (substr('ERROR: ' || v_txt || ' ' || dbms_utility.format_error_backtrace, 1, 490));
        for i in 1 .. v_out.count loop
            insert into tmp_aju_fallas values (v_out(i));
        end loop;
        commit;
end;
/

declare
    v_fallas number;
    v_lista  varchar2(3000);
begin
    select count(*) into v_fallas from tmp_aju_fallas;
    select substrb(listagg(caso, ' | ' on overflow truncate) within group (order by caso), 1, 3000)
      into v_lista from tmp_aju_fallas;
    execute immediate 'drop table tmp_aju_fallas purge';
    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || ' | ' || v_lista, 1, 3000));
end;
/
