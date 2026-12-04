-- =============================================================================
-- pkg_ajustes (body) - V17 (2026-12-04). Mensajes en ASCII (la base no es AL32UTF8).
-- =============================================================================
create or replace package body pkg_ajustes as

    c_tope_pct constant number := 0.05;  -- un ajuste no pasa del 5 % del documento (es para centimos, no para facturar)

    function fn_numero(p_id_ajuste in number) return varchar2 is
    begin
        return 'AJ-' || lpad(to_char(p_id_ajuste), 6, '0');
    end fn_numero;

    -- Deja el documento en el estado que corresponde a su saldo (PAGADA / PARCIAL / de nuevo TIMBRADA o REGISTRADA).
    -- PARCIAL = hay cobros (o pagos) o un ajuste que BAJA la deuda; un ajuste que la sube no lo cambia.
    procedure actualiza_estado(p_tipo in varchar2, p_id in number) is
        v_saldo number;
        v_hay   number;
    begin
        if p_tipo = 'C' then
            v_saldo := fn_saldo_factura(p_id);
            select (select count(*) from recibos where id_factura = p_id and estado = 'ACTIVO')
                 + (select count(*) from ajustes_cuenta where id_factura = p_id and estado = 'ACTIVO' and monto < 0)
              into v_hay from dual;
            update facturas set estado = case when v_saldo <= 0.01 then 'PAGADA'
                                              when v_hay = 0 then 'TIMBRADA' else 'PARCIAL' end,
                   fecha_modificacion = systimestamp
             where id_factura = p_id and estado in ('TIMBRADA', 'PARCIAL', 'PAGADA');
        else
            v_saldo := fn_saldo_compra(p_id);
            select (select count(*) from pagos_detalle d join pagos p on p.id_pago = d.id_pago
                     where d.id_compra = p_id and p.estado = 'ACTIVO')
                 + (select count(*) from ajustes_cuenta where id_compra = p_id and estado = 'ACTIVO' and monto < 0)
              into v_hay from dual;
            update compras set estado = case when v_saldo <= 0.01 then 'PAGADA'
                                             when v_hay = 0 then 'REGISTRADA' else 'PARCIAL' end,
                   fecha_modificacion = sysdate
             where id_compra = p_id and estado in ('REGISTRADA', 'PARCIAL', 'PAGADA');
        end if;
    end actualiza_estado;

    procedure prc_registrar(p_id_empresa in number, p_tipo in varchar2, p_id_documento in number,
                            p_fecha in date, p_monto in number, p_motivo in varchar2,
                            p_usuario in varchar2, p_id_ajuste out number) is
        v_tipo   varchar2(1) := upper(trim(p_tipo));
        v_monto  number := round(nvl(p_monto, 0), 2);
        v_fecha  date := trunc(p_fecha);
        v_emp    number; v_est varchar2(20); v_mon varchar2(3); v_tc number; v_emi date; v_total number;
        v_saldo  number;
        v_base   number;
    begin
        if p_id_empresa is null or not fn_usuario_empresa_valida(p_usuario, p_id_empresa) then
            raise_application_error(-20250, 'Esa empresa no es suya.');
        end if;
        if v_tipo not in ('C', 'P') then
            raise_application_error(-20251, 'Elige si el ajuste es de un cliente o de un proveedor.');
        end if;
        if v_monto = 0 then
            raise_application_error(-20252, 'Escribe el monto del ajuste (positivo sube lo que se debe, negativo lo baja).');
        end if;
        if trim(p_motivo) is null then
            raise_application_error(-20252, 'Escribe el motivo del ajuste.');
        end if;
        if v_fecha is null or v_fecha > trunc(sysdate) then
            raise_application_error(-20252, 'La fecha del ajuste no puede estar vacia ni ser futura.');
        end if;

        begin
            if v_tipo = 'C' then
                select id_empresa, estado, cod_moneda, nvl(nullif(tipo_cambio, 0), 1), trunc(fecha_emision), monto_total
                  into v_emp, v_est, v_mon, v_tc, v_emi, v_total
                  from facturas where id_factura = p_id_documento and tipo_documento in ('FAC', 'ND') for update;
                if v_est not in ('TIMBRADA', 'PARCIAL', 'PAGADA') then
                    raise_application_error(-20253, 'Solo se ajusta una factura o nota de debito ya procesada.');
                end if;
                v_saldo := fn_saldo_factura(p_id_documento);
            else
                select id_empresa, estado, cod_moneda, nvl(nullif(tipo_cambio, 0), 1), trunc(fecha_emision), monto_total
                  into v_emp, v_est, v_mon, v_tc, v_emi, v_total
                  from compras where id_compra = p_id_documento and tipo_documento in ('FAC', 'ND') for update;
                if v_est not in ('REGISTRADA', 'PARCIAL', 'PAGADA') then
                    raise_application_error(-20253, 'Solo se ajusta una compra ya registrada.');
                end if;
                v_saldo := fn_saldo_compra(p_id_documento);
            end if;
        exception
            when no_data_found then
                raise_application_error(-20253, 'El documento no existe.');
        end;
        if v_emp <> p_id_empresa then
            raise_application_error(-20250, 'El documento es de otra empresa.');
        end if;
        if v_fecha < v_emi then
            raise_application_error(-20252, 'La fecha del ajuste no puede ser anterior a la del documento.');
        end if;
        v_base := abs(nvl(v_total, 0));
        if abs(v_monto) > round(v_base * c_tope_pct, 2) then
            raise_application_error(-20254, 'Un ajuste no puede pasar del 5 % del documento ('
                || to_char(round(v_base * c_tope_pct, 2)) || ' ' || v_mon
                || '). Para mas, emite una nota de credito o de debito.');
        end if;
        if v_monto < 0 and abs(v_monto) > v_saldo + 0.005 then
            raise_application_error(-20254, 'El ajuste baja mas de lo que se debe del documento (saldo '
                || to_char(v_saldo) || ' ' || v_mon || ').');
        end if;

        insert into ajustes_cuenta (id_empresa, tipo, id_factura, id_compra, fecha, cod_moneda, tipo_cambio, monto,
                                    monto_bs, motivo, creado_por)
        values (p_id_empresa, v_tipo, case when v_tipo = 'C' then p_id_documento end,
                case when v_tipo = 'P' then p_id_documento end, v_fecha, v_mon, v_tc, v_monto,
                round(v_monto * v_tc, 2), substr(trim(p_motivo), 1, 200), p_usuario)
        returning id_ajuste into p_id_ajuste;
        actualiza_estado(v_tipo, p_id_documento);
    exception
        when others then
            if sqlcode between -20999 and -20000 then
                raise;
            end if;
            prc_log_error(
                p_usuario   => nvl(p_usuario, 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(sqlcode)), 5, '0'),
                p_mensaje   => 'No se pudo registrar el ajuste de cuenta',
                p_detalle   => sqlerrm,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20259, 'No se pudo registrar el ajuste. Avisa al administrador.');
    end prc_registrar;

    procedure prc_anular(p_id_ajuste in number, p_usuario in varchar2) is
        a ajustes_cuenta%rowtype;
        v_saldo number;
    begin
        begin
            select * into a from ajustes_cuenta where id_ajuste = p_id_ajuste for update;
        exception
            when no_data_found then
                raise_application_error(-20255, 'El ajuste no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, a.id_empresa) then
            raise_application_error(-20255, 'El ajuste es de otra empresa.');
        end if;
        if a.estado = 'ANULADO' then
            return;
        end if;
        -- anular un ajuste NEGATIVO devuelve deuda; uno POSITIVO la quita: no puede dejar el documento con saldo negativo
        if a.monto > 0 then
            v_saldo := case when a.tipo = 'C' then fn_saldo_factura(a.id_factura) else fn_saldo_compra(a.id_compra) end;
            if v_saldo - a.monto < -0.005 then
                raise_application_error(-20256, 'No se puede anular ' || fn_numero(a.id_ajuste)
                    || ': el documento ya se cobro o se pago por encima de su valor sin el ajuste.');
            end if;
        end if;
        update ajustes_cuenta set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = sysdate
         where id_ajuste = a.id_ajuste;
        actualiza_estado(a.tipo, nvl(a.id_factura, a.id_compra));
    exception
        when others then
            if sqlcode between -20999 and -20000 then
                raise;
            end if;
            prc_log_error(
                p_usuario   => nvl(p_usuario, 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(sqlcode)), 5, '0'),
                p_mensaje   => 'No se pudo anular el ajuste de cuenta',
                p_detalle   => sqlerrm,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20259, 'No se pudo anular el ajuste. Avisa al administrador.');
    end prc_anular;

end pkg_ajustes;
/
