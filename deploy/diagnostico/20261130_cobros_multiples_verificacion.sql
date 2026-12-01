-- =============================================================================
-- 20261130_cobros_multiples_verificacion.sql
--
-- V14/V15 fases A y B (2026-11-30): modelo de cobros, conversion y pkg_cobros. Con datos reales y
-- todo dentro de una transaccion que se deshace (rollback): no deja cobros, recibos ni folios.
--
--   B1 cada recibo tiene su cobro; cada forma convertida cuadra con su recibo (monto + IGTF = neto)
--   B2 el cobro simple de siempre (prc_registrar_cobro) crea su cobro C-... y su forma
--   B3 cobro multiple con dos formas (Bs y USD), retencion de ISLR y sobrante: la factura baja lo
--      abonado y el sobrante queda como saldo a favor en Bs
--   B4 si las formas no alcanzan, se rechaza diciendo cuanto falta (-20098)
--   B5 retencion de ISLR sin concepto se rechaza (-20099)
--   B6 anular el cobro devuelve el saldo de la factura y anula sus lineas y formas
--   B7 una factura de otro cliente se rechaza (-20088)
--   B8 (V6) lo que sobro queda disponible como saldo a favor del cliente
--   B9 (V6) otro cobro paga con el saldo a favor y el disponible baja
--   B10 (V6) no se usa mas saldo a favor del disponible (-20098)
--   B11 (V6) no se anula el cobro cuyo saldo a favor ya se uso (-20095)
--   B12 el recibo impreso del cobro trae sus formas y el saldo a favor
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261130_cobros_multiples_verificacion.sql
-- FALLAS=0 = EXITO.
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_fallas  number := 0;
    v_lista   varchar2(4000) := '';
    v_n       number;
    v_usr     varchar2(100);
    v_emp     number;
    v_cli     number;
    v_fac     number;
    v_mon     varchar2(3);
    v_saldo0  number;
    v_saldo1  number;
    v_tasa    number;
    v_cobro   number;
    v_recibo  number;
    v_fav     number;
    v_islr    number;
    v_otra    number;
    v_txt     varchar2(4000);
    v_cobro2  number;
    v_sf      number;
    v_disp    number;
    v_html    clob;

    procedure falla(p_caso varchar2, p_detalle varchar2) is
    begin
        v_fallas := v_fallas + 1;
        v_lista := substrb(v_lista || ' | ' || p_caso || ': ' || p_detalle, 1, 3500);
    end;
begin
    -- B1
    select count(*) into v_n from recibos where id_cobro is null;
    if v_n > 0 then falla('B1', v_n || ' recibos sin cobro'); end if;
    select count(*) into v_n from cobros_formas f join recibos r on r.id_recibo = f.id_recibo_origen
     where abs(f.monto + f.igtf_monto - r.monto_neto) > 0.01;
    if v_n > 0 then falla('B1', v_n || ' formas convertidas no cuadran con su recibo'); end if;

    -- datos: factura en USD con saldo de una empresa VE, y un usuario de esa empresa
    select f.id_factura, f.id_empresa, f.id_cliente, f.cod_moneda
      into v_fac, v_emp, v_cli, v_mon
      from facturas f join empresas e on e.id_empresa = f.id_empresa
     where f.tipo_documento = 'FAC' and f.estado in ('TIMBRADA', 'PARCIAL') and e.cod_pais = 'VE'
       and f.id_empresa < 900000 and f.cod_moneda = 'USD' and fn_saldo_factura(f.id_factura) > 20
     order by f.id_factura fetch first 1 rows only;
    select min(username) into v_usr from v_empresas_usuario where id_empresa = v_emp;
    v_tasa := fn_tasa_ves(trunc(sysdate), 'USD');
    select min(id_concepto) into v_islr from islr_conceptos;
    v_saldo0 := fn_saldo_factura(v_fac);

    -- B2: cobro simple de 1 USD
    pkg_cobros.prc_registrar_cobro(p_id_factura => v_fac, p_fecha => trunc(sysdate), p_id_forma_pago => null,
        p_cod_moneda => 'USD', p_monto => 1, p_usuario => v_usr, p_id_recibo => v_recibo, p_aplica_igtf => 'N');
    select count(*) into v_n from recibos r join cobros c on c.id_cobro = r.id_cobro
      join cobros_formas f on f.id_cobro = c.id_cobro
     where r.id_recibo = v_recibo and c.numero like 'C-%' and f.monto = 1 and f.cod_moneda = 'USD';
    if v_n <> 1 then falla('B2', 'el cobro simple no creo su cobro y su forma'); end if;
    v_saldo0 := fn_saldo_factura(v_fac);

    -- B3: abona 10 USD con 5 USD en Bs + 6 USD en divisas + 1 Bs de ISLR (sobran ~1 USD + 1 Bs)
    pkg_cobros.prc_registrar_cobro_multiple(
        p_id_cliente => v_cli, p_fecha => trunc(sysdate),
        p_documentos => '[{"id_factura":' || v_fac || ',"monto":10,"ret_islr":1,"id_concepto_islr":' || v_islr
                        || ',"comp_islr":"ISLR-0001"}]',
        p_formas => '[{"moneda":"VES","monto":' || to_char(round(5 * v_tasa, 2), 'FM999999999990D00', 'nls_numeric_characters=''.,''')
                    || '},{"moneda":"USD","monto":6,"aplica_igtf":"N"}]',
        p_usuario => v_usr, p_id_cobro => v_cobro);
    v_saldo1 := fn_saldo_factura(v_fac);
    if abs(v_saldo0 - v_saldo1 - 10) > 0.01 then
        falla('B3', 'la factura bajo ' || (v_saldo0 - v_saldo1) || ' y no 10');
    end if;
    select saldo_favor_bs into v_fav from cobros where id_cobro = v_cobro;
    if abs(v_fav - (round(5 * v_tasa, 2) + round(6 * v_tasa, 2) + 1 - round(10 * v_tasa, 2))) > 0.02 then
        falla('B3', 'saldo a favor ' || v_fav);
    end if;
    select count(*) into v_n from cobros_formas where id_cobro = v_cobro;
    if v_n <> 2 then falla('B3', v_n || ' formas'); end if;
    select count(*) into v_n from recibos where id_cobro = v_cobro and retencion_islr_bs = 1 and id_concepto_islr = v_islr;
    if v_n <> 1 then falla('B3', 'la linea no guardo la retencion de ISLR'); end if;

    -- B4
    begin
        pkg_cobros.prc_registrar_cobro_multiple(v_cli, trunc(sysdate),
            '[{"id_factura":' || v_fac || ',"monto":5}]', '[{"moneda":"USD","monto":1,"aplica_igtf":"N"}]',
            null, v_usr, v_n);
        falla('B4', 'acepto un cobro sin dinero suficiente');
    exception when others then
        if sqlcode <> -20098 or instr(sqlerrm, 'faltan') = 0 then falla('B4', sqlerrm); end if;
    end;

    -- B5
    begin
        pkg_cobros.prc_registrar_cobro_multiple(v_cli, trunc(sysdate),
            '[{"id_factura":' || v_fac || ',"monto":1,"ret_islr":1,"comp_islr":"X"}]', '[{"moneda":"USD","monto":1,"aplica_igtf":"N"}]',
            null, v_usr, v_n);
        falla('B5', 'acepto ISLR sin concepto');
    exception when others then
        if sqlcode <> -20099 then falla('B5', sqlerrm); end if;
    end;

    -- B8
    select id_forma_pago into v_sf from forma_pago where codigo = 'SALDO_FAVOR';
    v_disp := fn_saldo_favor_cliente(v_cli);
    if v_disp < v_fav - 0.01 then falla('B8', 'disponible ' || v_disp || ' y el cobro dejo ' || v_fav); end if;

    -- B12 (antes de anular)
    v_html := fn_imprimir_cobro(v_cobro);
    if v_html is null or dbms_lob.instr(v_html, 'SALDO A FAVOR') = 0 or dbms_lob.instr(v_html, 'Formas de pago') = 0 then
        falla('B12', 'el impreso no trae formas o saldo a favor');
    end if;

    -- B9: paga 1 USD de la factura con el saldo a favor
    pkg_cobros.prc_registrar_cobro_multiple(v_cli, trunc(sysdate),
        '[{"id_factura":' || v_fac || ',"monto":1}]',
        '[{"id_forma_pago":' || v_sf || ',"monto":' || to_char(round(v_tasa, 2), 'FM999999999990D00', 'nls_numeric_characters=''.,''') || '}]',
        null, v_usr, v_cobro2);
    if abs(fn_saldo_favor_cliente(v_cli) - (v_disp - round(v_tasa, 2))) > 0.02 then
        falla('B9', 'el disponible quedo en ' || fn_saldo_favor_cliente(v_cli));
    end if;
    select count(*) into v_n from cobros_formas where id_cobro = v_cobro2 and id_cuenta is null and igtf_monto = 0;
    if v_n <> 1 then falla('B9', 'la forma de saldo a favor tiene caja o IGTF'); end if;

    -- B10
    begin
        pkg_cobros.prc_registrar_cobro_multiple(v_cli, trunc(sysdate),
            '[{"id_factura":' || v_fac || ',"monto":1}]',
            '[{"id_forma_pago":' || v_sf || ',"monto":' || to_char(round(v_disp * 10, 2), 'FM999999999990D00', 'nls_numeric_characters=''.,''') || '}]',
            null, v_usr, v_n);
        falla('B10', 'acepto mas saldo a favor del disponible');
    exception when others then
        if sqlcode <> -20098 or instr(sqlerrm, 'saldo a favor') = 0 then falla('B10', sqlerrm); end if;
    end;

    -- B11
    begin
        pkg_cobros.prc_anular(v_cobro, v_usr);
        falla('B11', 'anulo el cobro cuyo saldo a favor ya se uso');
    exception when others then
        if sqlcode <> -20095 then falla('B11', sqlerrm); end if;
    end;
    pkg_cobros.prc_anular(v_cobro2, v_usr);

    -- B6
    pkg_cobros.prc_anular(v_cobro, v_usr);
    if abs(fn_saldo_factura(v_fac) - v_saldo0) > 0.01 then
        falla('B6', 'la factura no recupero su saldo');
    end if;
    select count(*) into v_n from recibos where id_cobro = v_cobro and estado <> 'ANULADO';
    if v_n > 0 then falla('B6', 'quedaron lineas activas'); end if;
    select count(*) into v_n from cobros_formas where id_cobro = v_cobro and estado <> 'ANULADO';
    if v_n > 0 then falla('B6', 'quedaron formas activas'); end if;

    -- B7
    select min(c.id_cliente) into v_otra from clientes c where c.id_empresa = v_emp and c.id_cliente <> v_cli;
    if v_otra is not null then
        begin
            pkg_cobros.prc_registrar_cobro_multiple(v_otra, trunc(sysdate),
                '[{"id_factura":' || v_fac || ',"monto":1}]', '[{"moneda":"USD","monto":1,"aplica_igtf":"N"}]',
                null, v_usr, v_n);
            falla('B7', 'acepto la factura de otro cliente');
        exception when others then
            if sqlcode <> -20088 then falla('B7', sqlerrm); end if;
        end;
    end if;

    rollback;
    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || v_lista, 1, 3900));
exception
    when others then
        if sqlcode = -20100 then raise; end if;
        v_txt := sqlerrm;
        rollback;
        raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || (v_fallas + 1) || v_lista
            || ' | ERROR: ' || v_txt, 1, 3900));
end;
/
