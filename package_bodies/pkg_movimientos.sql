-- =============================================================================
-- pkg_movimientos (body) - otros movimientos de caja y banco (V5, 2026-12-03)
-- Mensajes en ASCII (la base no es AL32UTF8).
-- =============================================================================

create or replace package body pkg_movimientos as

    function fn_etiqueta(p_tipo in varchar2) return varchar2 is
    begin
        return case upper(p_tipo)
                 when 'COMISION'       then 'Comision bancaria'
                 when 'INTERES_PAGADO' then 'Interes pagado'
                 when 'INTERES_GANADO' then 'Interes ganado'
                 when 'TRANSFERENCIA'  then 'Transferencia entre cuentas'
                 when 'DEPOSITO'       then 'Deposito de caja a banco'
                 else p_tipo
               end;
    end fn_etiqueta;

    -- La cuenta, de la empresa, activa. Bloquea la fila para que dos movimientos simultaneos no pisen un cierre.
    function cuenta(p_id_cuenta in number, p_id_empresa in number, p_rol in varchar2) return cuentas_fondos%rowtype is
        f cuentas_fondos%rowtype;
    begin
        select * into f from cuentas_fondos where id_cuenta = p_id_cuenta for update;
        if f.id_empresa <> p_id_empresa then
            raise_application_error(-20230, 'La ' || p_rol || ' no es de esta empresa.');
        end if;
        if f.estado <> 'ACTIVO' then
            raise_application_error(-20230, 'La ' || p_rol || ' "' || f.nombre || '" esta inactiva.');
        end if;
        return f;
    exception
        when no_data_found then
            raise_application_error(-20230, 'La ' || p_rol || ' no existe.');
    end cuenta;

    -- Tasa en Bs por unidad de la moneda de la cuenta a la fecha del movimiento (1 si es bolivares).
    function tasa(p_moneda in varchar2, p_fecha in date) return number is
        v number;
    begin
        if upper(p_moneda) in ('VES', 'BS') then
            return 1;
        end if;
        v := nvl(fn_tasa_ves(trunc(p_fecha), upper(p_moneda)), 0);
        if v <= 0 then
            raise_application_error(-20233, 'No hay tasa de ' || upper(p_moneda) || ' para el '
                || to_char(p_fecha, 'DD/MM/YYYY') || '. Cargala en Tasas de cambio.');
        end if;
        return v;
    end tasa;

    -- Un movimiento no puede caer dentro de un periodo que la cuenta ya concilio y cerro.
    procedure valida_periodo(p_id_cuenta in number, p_fecha in date, p_nombre in varchar2) is
        v_ult date;
    begin
        select max(hasta) into v_ult from conciliaciones where id_cuenta = p_id_cuenta and estado = 'CERRADA';
        if v_ult is not null and trunc(p_fecha) <= v_ult then
            raise_application_error(-20234, 'La cuenta "' || p_nombre || '" esta conciliada y cerrada hasta el '
                || to_char(v_ult, 'DD/MM/YYYY') || ': la fecha del movimiento debe ser posterior.');
        end if;
    end valida_periodo;

    procedure linea(p_id_mov in number, p_emp in number, p_f in cuentas_fondos%rowtype, p_signo in number,
                    p_monto in number, p_fecha in date) is
        v_t number := tasa(p_f.cod_moneda, p_fecha);
    begin
        insert into movimientos_fondos_lin (id_movimiento, id_empresa, id_cuenta, signo, cod_moneda, monto,
                                            tipo_cambio, monto_bs)
        values (p_id_mov, p_emp, p_f.id_cuenta, p_signo, p_f.cod_moneda, p_monto, v_t, round(p_monto * v_t, 2));
    end linea;

    procedure prc_registrar(p_id_empresa        in number,
                            p_tipo              in varchar2,
                            p_fecha             in date,
                            p_id_cuenta         in number,
                            p_id_cuenta_destino in number,
                            p_monto             in number,
                            p_monto_destino     in number,
                            p_concepto          in varchar2,
                            p_referencia        in varchar2,
                            p_usuario           in varchar2,
                            p_id_movimiento     out number) is
        v_tipo   varchar2(20) := upper(trim(p_tipo));
        v_monto  number := round(nvl(p_monto, 0), 2);
        v_dest   number := round(nvl(p_monto_destino, 0), 2);
        v_fecha  date := trunc(p_fecha);
        o        cuentas_fondos%rowtype;
        d        cuentas_fondos%rowtype;
        v_trans  boolean := v_tipo in ('TRANSFERENCIA', 'DEPOSITO');
        v_numero varchar2(20);
    begin
        if p_id_empresa is null or not fn_usuario_empresa_valida(p_usuario, p_id_empresa) then
            raise_application_error(-20230, 'Esa empresa no es suya.');
        end if;
        if v_tipo not in ('COMISION', 'INTERES_PAGADO', 'INTERES_GANADO', 'TRANSFERENCIA', 'DEPOSITO') then
            raise_application_error(-20231, 'Elige el tipo de movimiento.');
        end if;
        if v_fecha is null then
            raise_application_error(-20232, 'Escribe la fecha del movimiento.');
        end if;
        if v_fecha > trunc(sysdate) then
            raise_application_error(-20232, 'La fecha del movimiento no puede ser futura.');
        end if;
        if v_monto <= 0 then
            raise_application_error(-20232, 'El monto debe ser mayor que cero.');
        end if;

        o := cuenta(p_id_cuenta, p_id_empresa, case when v_trans then 'cuenta de origen' else 'caja o cuenta' end);
        valida_periodo(o.id_cuenta, v_fecha, o.nombre);

        if v_trans then
            if p_id_cuenta_destino is null then
                raise_application_error(-20231, 'Elige la cuenta de destino.');
            end if;
            if p_id_cuenta_destino = p_id_cuenta then
                raise_application_error(-20231, 'El origen y el destino deben ser cuentas distintas.');
            end if;
            d := cuenta(p_id_cuenta_destino, p_id_empresa, 'cuenta de destino');
            valida_periodo(d.id_cuenta, v_fecha, d.nombre);
            if v_tipo = 'DEPOSITO' and (o.tipo <> 'CAJA' or d.tipo <> 'BANCO') then
                raise_application_error(-20231, 'Un deposito sale de una CAJA y entra a un BANCO.');
            end if;
            if o.cod_moneda = d.cod_moneda then
                if v_dest <> 0 and abs(v_dest - v_monto) > 0.009 then
                    raise_application_error(-20232, 'Las dos cuentas son en ' || o.cod_moneda
                        || ': lo que sale y lo que entra debe ser igual.');
                end if;
                v_dest := v_monto;
            elsif v_dest <= 0 then
                raise_application_error(-20232, 'Las cuentas son de monedas distintas (' || o.cod_moneda || ' y '
                    || d.cod_moneda || '): escribe cuanto entra en la cuenta de destino.');
            end if;
        end if;

        v_numero := fn_asignar_folio(p_id_empresa, 'MOVIMIENTO');
        insert into movimientos_fondos (id_empresa, numero, tipo, fecha, concepto, referencia, creado_por)
        values (p_id_empresa, v_numero, v_tipo, v_fecha, substr(p_concepto, 1, 200), substr(p_referencia, 1, 100),
                p_usuario)
        returning id_movimiento into p_id_movimiento;

        if v_trans then
            linea(p_id_movimiento, p_id_empresa, o, -1, v_monto, v_fecha);
            linea(p_id_movimiento, p_id_empresa, d, 1, v_dest, v_fecha);
        else
            linea(p_id_movimiento, p_id_empresa, o, case v_tipo when 'INTERES_GANADO' then 1 else -1 end,
                  v_monto, v_fecha);
        end if;
    exception
        when others then
            if sqlcode between -20999 and -20000 then
                raise;
            end if;
            prc_log_error(
                p_usuario   => nvl(p_usuario, 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(sqlcode)), 5, '0'),
                p_mensaje   => 'No se pudo registrar el movimiento de caja o banco',
                p_detalle   => sqlerrm,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20239, 'No se pudo registrar el movimiento. Avisa al administrador.');
    end prc_registrar;

    procedure prc_anular(p_id_movimiento in number, p_usuario in varchar2) is
        m        movimientos_fondos%rowtype;
        v_cerrada number;
    begin
        begin
            select * into m from movimientos_fondos where id_movimiento = p_id_movimiento for update;
        exception
            when no_data_found then
                raise_application_error(-20235, 'El movimiento no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, m.id_empresa) then
            raise_application_error(-20235, 'El movimiento es de otra empresa.');
        end if;
        if m.estado = 'ANULADO' then
            return;
        end if;
        select count(*) into v_cerrada
          from movimientos_fondos_lin l join conciliaciones c on c.id_conciliacion = l.id_conciliacion
         where l.id_movimiento = m.id_movimiento and c.estado = 'CERRADA';
        if v_cerrada > 0 then
            raise_application_error(-20236, 'El movimiento ' || m.numero
                || ' esta en una conciliacion cerrada: no se puede anular.');
        end if;
        -- (el SET va en la misma linea del UPDATE: el ejecutor descarta las lineas que empiezan por set)
        update movimientos_fondos_lin set estado = 'ANULADO', conciliado = 'N', fecha_conciliacion = null,
               id_conciliacion = null
         where id_movimiento = m.id_movimiento;
        update movimientos_fondos set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = sysdate
         where id_movimiento = m.id_movimiento;
    exception
        when others then
            if sqlcode between -20999 and -20000 then
                raise;
            end if;
            prc_log_error(
                p_usuario   => nvl(p_usuario, 'SISTEMA'),
                p_codigo    => 'ORA-' || lpad(to_char(abs(sqlcode)), 5, '0'),
                p_mensaje   => 'No se pudo anular el movimiento de caja o banco',
                p_detalle   => sqlerrm,
                p_sentencia => dbms_utility.format_error_backtrace);
            raise_application_error(-20239, 'No se pudo anular el movimiento. Avisa al administrador.');
    end prc_anular;

end pkg_movimientos;
/
