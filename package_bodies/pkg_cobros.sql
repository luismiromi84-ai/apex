-- =============================================================================
-- pkg_cobros.sql (body)
--
-- Reglas del cobro (2026-11-17):
--   * Solo se cobran facturas TIMBRADA o PARCIAL, de las empresas del usuario.
--   * El monto no puede pasar del saldo (sobrepago -> -20094).
--   * El equivalente en la moneda de la factura usa la tasa del dia del cobro.
--   * IGTF: moneda extranjera + empresa SPE + alicuota de IMPUESTOS. Se puede
--     exceptuar con p_aplica_igtf = 'N' (pagos en divisas del sistema financiero
--     nacional). Nunca se cobra IGTF en bolivares.
--   * neto = monto - retencion + igtf  (el IGTF entra al banco: no es ingreso,
--     es un impuesto por enterar, y por eso se guarda aparte).
--   * La cabecera queda con el resumen de la retencion real (suma de los recibos)
--     y el primer comprobante no nulo, que es lo que leen el libro y el impreso.
-- =============================================================================

create or replace package body pkg_cobros as

    ---------------------------------------------------------------------------
    -- Utilidades privadas
    ---------------------------------------------------------------------------

    -- Tasa de una moneda contra el bolivar a una fecha (1 si es VES/BS).
    function tasa_a_bs (p_moneda in varchar2, p_fecha in date) return number is
        v_tasa number;
    begin
        if upper(trim(p_moneda)) in ('VES', 'BS') then
            return 1;
        end if;

        select max(tasa_cambio) keep (dense_rank last order by fecha_vigencia)
          into v_tasa
          from tipo_cambio
         where moneda_origen = upper(trim(p_moneda))
           and moneda_destino = 'VES'
           and tipo_tasa = 'REAL'
           and fecha_vigencia < trunc(nvl(p_fecha, sysdate)) + 1;

        return v_tasa;
    end tasa_a_bs;

    -- Deja la factura en PARCIAL/PAGADA segun el saldo y refresca el resumen de
    -- la retencion que se declara (real, de los recibos activos). Si ya no queda
    -- ningun cobro vivo (se anularon todos), la factura vuelve a TIMBRADA.
    procedure actualiza_factura (p_id_factura in number) is
        v_saldo number;
        v_ret   number;
        v_comp  varchar2(20);
        v_cobros number;
        v_aj     number;
    begin
        v_saldo := fn_saldo_factura(p_id_factura);
        select count(*) into v_aj from ajustes_cuenta where id_factura = p_id_factura and estado = 'ACTIVO' and monto < 0;

        select count(*),
               nvl(sum(retencion_iva_bs), 0),
               max(nro_comprobante_retencion) keep (
                   dense_rank first
                   order by case when nro_comprobante_retencion is not null then 0 else 1 end,
                            fecha_cobro, id_recibo)
          into v_cobros, v_ret, v_comp
          from recibos
         where id_factura = p_id_factura
           and estado = 'ACTIVO';

        update facturas set
               estado = case
                          when v_cobros = 0 and v_aj = 0 then 'TIMBRADA'
                          when v_saldo <= 0.01 then 'PAGADA'
                          else 'PARCIAL'
                        end,
               retencion_iva_bs = v_ret,
               nro_comprobante_retencion = v_comp,
               fecha_modificacion = systimestamp,
               modificado_por = nvl(modificado_por, creado_por)
         where id_factura = p_id_factura;
    end actualiza_factura;

    ---------------------------------------------------------------------------
    -- Lo que la pantalla propone
    ---------------------------------------------------------------------------

    function fn_igtf_sugerido (
        p_id_factura in number,
        p_cod_moneda in varchar2,
        p_monto      in number
    ) return number is
        v_emp    number;
        v_spe    char(1);
        v_alic   number;
    begin
        if upper(trim(p_cod_moneda)) in ('VES', 'BS') then
            return 0;
        end if;

        -- El IGTF es una transaccion entre dos Sujetos Pasivos Especiales: la
        -- empresa (que lo percibe) y el cliente (que lo paga).
        select f.id_empresa,
               case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S'
                    then 'S' else 'N' end
          into v_emp, v_spe
          from facturas f
          join empresas e on e.id_empresa = f.id_empresa
          left join clientes c on c.id_cliente = f.id_cliente
         where f.id_factura = p_id_factura;

        if v_spe <> 'S' then
            return 0;
        end if;

        v_alic := fn_alicuota_igtf(v_emp);
        return round(nvl(p_monto, 0) * v_alic / 100, 2);
    exception
        when no_data_found then
            return 0;
    end fn_igtf_sugerido;

    function fn_retencion_sugerida (
        p_id_factura in number,
        p_monto      in number,
        p_cod_moneda in varchar2 default null
    ) return number is
        v_pct       number;
        v_total     number;
        v_tasa_doc  number;
        v_mon       varchar2(3);   -- moneda de la factura
        v_cobro     varchar2(3);   -- moneda del cobro
        v_tasa      number;
        v_monto_fac number;
        v_iva_bs    number;
    begin
        select nvl(porcentaje_retencion, 0), nvl(monto_total, 0), nvl(tipo_cambio, 1),
               upper(cod_moneda)
          into v_pct, v_total, v_tasa_doc, v_mon
          from facturas
         where id_factura = p_id_factura;

        if v_pct <= 0 or v_total <= 0 then
            return 0;
        end if;

        -- El monto del cobro se lleva a la moneda de la factura antes de prorratear:
        -- si no, pagar en bolivares una factura en dolares proponia una retencion
        -- cientos de veces mayor.
        v_cobro := upper(trim(nvl(p_cod_moneda, v_mon)));
        if v_cobro = v_mon then
            v_monto_fac := nvl(p_monto, 0);
        elsif v_cobro in ('VES', 'BS') then
            v_monto_fac := round(nvl(p_monto, 0) / nvl(v_tasa_doc, 1), 2);
        else
            v_tasa := nvl(tasa_a_bs(v_cobro, sysdate), 1);
            v_monto_fac := round(nvl(p_monto, 0) * v_tasa / nvl(v_tasa_doc, 1), 2);
        end if;

        -- El IVA de la factura en bolivares (fn_iva_retenido_bs con 100 %).
        v_iva_bs := fn_iva_retenido_bs(p_id_factura, 100, v_tasa_doc);

        -- Se prorratea a la parte de la factura que se esta cobrando.
        return round(v_iva_bs * least(v_monto_fac / v_total, 1) * v_pct / 100, 2);
    exception
        when no_data_found then
            return 0;
    end fn_retencion_sugerida;

    ---------------------------------------------------------------------------
    -- Registrar el cobro
    ---------------------------------------------------------------------------

    procedure prc_registrar_cobro (
        p_id_factura     in  number,
        p_fecha          in  date,
        p_id_forma_pago  in  number,
        p_cod_moneda     in  varchar2,
        p_monto          in  number,
        p_tasa           in  number   default null,
        p_retencion_iva_bs in number default 0,
        p_nro_comprobante  in varchar2 default null,
        p_referencia     in  varchar2 default null,
        p_aplica_igtf    in  varchar2 default null,
        p_usuario        in  varchar2,
        p_id_recibo      out number,
        p_id_cuenta      in  number   default null
    ) is
        v_emp      number;
        v_estado   varchar2(20);
        v_mon_doc  varchar2(3);
        v_tasa_doc number;
        v_saldo    number;
        v_moneda   varchar2(3);
        v_tasa     number;
        v_monto    number;
        v_mon_bs   number;
        v_mon_fac  number;
        v_tasa_fac number;
        v_spe      char(1);
        v_alic     number;
        v_aplica   char(1);
        v_igtf     number;
        v_igtf_bs  number;
        v_retencion number;
        v_comprobante varchar2(20);
        v_neto     number;
        v_fecha    date;
        v_fecha_emision date;
        v_iva_bs   number;
    begin
        if p_id_factura is null then
            raise_application_error(-20090, 'No se indico la factura que se esta cobrando.');
        end if;
        -- V6: el saldo a favor se usa desde la pantalla Cobro (prc_registrar_cobro_multiple)
        if p_id_forma_pago is not null then
            declare v_c varchar2(20);
            begin
                select max(codigo) into v_c from forma_pago where id_forma_pago = p_id_forma_pago;
                if v_c = 'SALDO_FAVOR' then
                    raise_application_error(-20090, 'El saldo a favor se usa desde la pantalla Cobro.');
                end if;
            end;
        end if;

        -- FOR UPDATE: dos cobros simultaneos sobre la misma factura tienen que
        -- hacer cola; si no, los dos leen el mismo saldo y la dejan en negativo.
        select f.id_empresa, f.estado, f.cod_moneda, nvl(f.tipo_cambio, 1),
               case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S'
                    then 'S' else 'N' end,
               f.fecha_emision
          into v_emp, v_estado, v_mon_doc, v_tasa_doc, v_spe, v_fecha_emision
          from facturas f
          join empresas e on e.id_empresa = f.id_empresa
          left join clientes c on c.id_cliente = f.id_cliente
         where f.id_factura = p_id_factura
           for update of f.id_factura;

        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Esa factura no es de una empresa suya.');
        end if;

        if v_estado not in ('TIMBRADA', 'PARCIAL') then
            raise_application_error(-20090,
                'La factura no se puede cobrar en estado ' || v_estado
                || case v_estado
                     when 'ANULADA' then ': esta anulada.'
                     when 'PAGADA' then ': ya esta pagada.'
                     else ': procesala antes de cobrarla.'
                   end);
        end if;

        v_fecha := trunc(nvl(p_fecha, sysdate));

        if v_fecha < trunc(nvl(v_fecha_emision, v_fecha)) then
            raise_application_error(-20092,
                'La fecha del cobro (' || to_char(v_fecha, 'DD/MM/YYYY') || ') no puede ser anterior a la factura ('
                || to_char(v_fecha_emision, 'DD/MM/YYYY') || '). Cambia la fecha del cobro.');
        end if;

        v_monto := round(nvl(p_monto, 0), 2);
        if v_monto <= 0 then
            raise_application_error(-20092, 'El monto del cobro debe ser mayor que cero.');
        end if;

        v_moneda := upper(trim(nvl(p_cod_moneda, v_mon_doc)));
        v_tasa := case
                    when v_moneda in ('VES', 'BS') then 1
                    else nvl(p_tasa, tasa_a_bs(v_moneda, v_fecha))
                  end;

        if v_tasa is null or v_tasa <= 0
           or (v_moneda not in ('VES', 'BS') and v_tasa = 1) then
            raise_application_error(-20093,
                'No hay una tasa de cambio valida para ' || v_moneda
                || ' al ' || to_char(v_fecha, 'DD/MM/YYYY') || '.');
        end if;

        v_mon_bs := round(v_monto * v_tasa, 2);

        -- Equivalente en la moneda de la factura: si es la misma moneda, el monto;
        -- si la factura es en bolivares, los bolivares; si no, con la tasa de la
        -- moneda de la factura el dia del cobro.
        if v_moneda = upper(v_mon_doc) then
            v_mon_fac := v_monto;
        elsif upper(v_mon_doc) in ('VES', 'BS') then
            v_mon_fac := v_mon_bs;
        else
            v_tasa_fac := tasa_a_bs(v_mon_doc, v_fecha);
            if v_tasa_fac is null or v_tasa_fac <= 0 then
                raise_application_error(-20093,
                    'No hay tasa para la moneda de la factura (' || v_mon_doc || ') al '
                    || to_char(v_fecha, 'DD/MM/YYYY') || '.');
            end if;
            v_mon_fac := round(v_mon_bs / v_tasa_fac, 2);
        end if;

        v_saldo := fn_saldo_factura(p_id_factura);
        if v_mon_fac > v_saldo + 0.01 then
            raise_application_error(-20094,
                'El cobro (' || to_char(v_mon_fac, 'FM999G999G990D00') || ' ' || v_mon_doc
                || ') supera el saldo de la factura ('
                || to_char(v_saldo, 'FM999G999G990D00') || ' ' || v_mon_doc || ').');
        end if;

        -- IGTF
        if p_aplica_igtf is null then
            v_aplica := case when v_moneda not in ('VES', 'BS') and v_spe = 'S' then 'S' else 'N' end;
        else
            v_aplica := case when upper(trim(p_aplica_igtf)) = 'S' then 'S' else 'N' end;
            if v_aplica = 'S' and (v_moneda in ('VES', 'BS') or v_spe <> 'S') then
                raise_application_error(-20093,
                    'El IGTF solo aplica a cobros en moneda extranjera entre dos Sujetos Pasivos Especiales.');
            end if;
        end if;

        if v_aplica = 'S' then
            v_alic := fn_alicuota_igtf(v_emp);
            if v_alic <= 0 then
                raise_application_error(-20093,
                    'La empresa no tiene alicuota de IGTF configurada para su pais.');
            end if;
            v_igtf := round(v_monto * v_alic / 100, 2);
            v_igtf_bs := round(v_igtf * v_tasa, 2);
        else
            v_igtf := 0;
            v_igtf_bs := 0;
        end if;

        -- Retencion de IVA: se teclea la del comprobante; si es mayor que cero el
        -- comprobante es obligatorio y de 14 digitos.
        v_retencion := round(nvl(p_retencion_iva_bs, 0), 2);
        if v_retencion < 0 then
            raise_application_error(-20092, 'La retencion no puede ser negativa.');
        end if;
        if v_retencion > 0 then
            if p_nro_comprobante is null then
                raise_application_error(-20081,
                    'Falta el numero del comprobante de retencion del cliente (14 digitos, AAAAMM + 8). '
                    || 'Escribelo en "N comprobante"; si el cliente no retuvo, deja la retencion en 0.');
            end if;
            if not regexp_like(trim(p_nro_comprobante), '^[0-9]{14}$') then
                raise_application_error(-20081,
                    'El comprobante de retencion del cliente debe tener 14 digitos (AAAAMM + 8).');
            end if;
            v_comprobante := trim(p_nro_comprobante);
        end if;

        -- La retencion se declara en bolivares; el neto va en la moneda del cobro.
        if v_retencion > 0 then
            v_iva_bs := fn_iva_retenido_bs(p_id_factura, 100, v_tasa_doc);
            if v_retencion > v_iva_bs * 1.01 then
                raise_application_error(-20092,
                    'La retencion (' || to_char(v_retencion, 'FM999G999G990D00')
                    || ' Bs) no puede pasar del IVA de la factura ('
                    || to_char(v_iva_bs, 'FM999G999G990D00') || ' Bs).');
            end if;
        end if;

        v_neto := round(v_monto - round(v_retencion / v_tasa, 2) + v_igtf, 2);

        -- 2026-11-25: el dinero entra a una caja o cuenta de la empresa (la principal
        -- si no se elige otra).
        insert into recibos (id_empresa, id_factura, fecha_cobro, id_forma_pago, cod_moneda,
                             tipo_cambio, monto_cobrado, monto_bs, monto_factura, aplica_igtf,
                             igtf_monto, igtf_bs, retencion_iva_bs, nro_comprobante_retencion,
                             monto_neto, referencia, conciliado, estado, creado_por, id_cuenta)
        values (v_emp, p_id_factura, v_fecha, p_id_forma_pago, v_moneda,
                v_tasa, v_monto, v_mon_bs, v_mon_fac, v_aplica,
                v_igtf, v_igtf_bs, v_retencion, v_comprobante,
                v_neto, p_referencia, 'N', 'ACTIVO', p_usuario,
                fn_cuenta_fondos(v_emp, p_id_cuenta))
        returning id_recibo into p_id_recibo;

        -- 2026-11-30 (V14): cabecera y forma del cobro, para que todo cobro tenga su COBRO.
        prc_crear_cobro_de_recibo(p_id_recibo, p_usuario);
        actualiza_factura(p_id_factura);
    end prc_registrar_cobro;

    ---------------------------------------------------------------------------
    -- Anular y conciliar
    ---------------------------------------------------------------------------

    procedure prc_anular_cobro (
        p_id_recibo in number,
        p_usuario   in varchar2
    ) is
        v_id_factura number;
        v_empresa    number;
        v_estado     varchar2(10);
        v_cobro      number;
    begin
        -- 2026-11-30 (V14): el recibo es una linea de un cobro; se anula el cobro entero.
        begin
            select id_cobro into v_cobro from recibos where id_recibo = p_id_recibo;
        exception
            when no_data_found then
                raise_application_error(-20095, 'Ese cobro no existe.');
        end;
        if v_cobro is not null then
            prc_anular(v_cobro, p_usuario);
            return;
        end if;
        select id_factura, id_empresa, estado
          into v_id_factura, v_empresa, v_estado
          from recibos
         where id_recibo = p_id_recibo;

        if not fn_usuario_empresa_valida(p_usuario, v_empresa) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;

        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro ya esta anulado.');
        end if;

        update recibos set
               estado = 'ANULADO',
               modificado_por = p_usuario,
               fecha_modificacion = systimestamp
         where id_recibo = p_id_recibo;

        actualiza_factura(v_id_factura);
    exception
        when no_data_found then
            raise_application_error(-20095, 'Ese cobro no existe.');
    end prc_anular_cobro;

    procedure prc_conciliar (
        p_id_recibo   in number,
        p_referencia  in varchar2,
        p_usuario     in varchar2 default null
    ) is
        v_empresa number;
        v_estado  varchar2(10);
    begin
        select id_empresa, estado into v_empresa, v_estado
          from recibos where id_recibo = p_id_recibo;

        if not fn_usuario_empresa_valida(nvl(p_usuario, v('APP_USER')), v_empresa) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;

        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro esta anulado: no se concilia.');
        end if;

        update recibos set
               conciliado = 'S',
               referencia = nvl(p_referencia, referencia),
               fecha_conciliacion = sysdate,
               fecha_modificacion = systimestamp
         where id_recibo = p_id_recibo;
        -- 2026-11-30 (V14): la conciliacion vive en la forma del cobro.
        update cobros_formas set conciliado = 'S', referencia = nvl(p_referencia, referencia),
               fecha_conciliacion = sysdate
         where id_cobro = (select id_cobro from recibos where id_recibo = p_id_recibo);
    exception
        when no_data_found then
            raise_application_error(-20095, 'Ese cobro no existe.');
    end prc_conciliar;

    ---------------------------------------------------------------------------
    -- V14/V15 (2026-11-30): cobro de varias facturas y con varias formas de pago
    ---------------------------------------------------------------------------

    -- Tasa de una moneda en Bs a una fecha (1 para bolivares). Error si no hay.
    function tasa_doc(p_moneda in varchar2, p_fecha in date) return number is
        v number;
    begin
        if upper(p_moneda) in ('VES', 'BS') then
            return 1;
        end if;
        v := tasa_a_bs(upper(p_moneda), p_fecha);
        if v is null or v <= 0 then
            raise_application_error(-20093, 'No hay una tasa de cambio valida para ' || p_moneda
                || ' al ' || to_char(p_fecha, 'DD/MM/YYYY') || '.');
        end if;
        return v;
    end tasa_doc;

    procedure prc_crear_cobro_de_recibo (
        p_id_recibo in number,
        p_usuario   in varchar2 default null
    ) is
        r        recibos%rowtype;
        v_cli    number;
        v_cobro  number;
        v_monto  number;
    begin
        select * into r from recibos where id_recibo = p_id_recibo for update;
        if r.id_cobro is not null then
            return;
        end if;
        select id_cliente into v_cli from facturas where id_factura = r.id_factura;

        insert into cobros (id_empresa, id_cliente, numero, fecha_cobro, observaciones, estado,
                            creado_por, fecha_creacion)
        values (r.id_empresa, v_cli, fn_asignar_folio(r.id_empresa, 'COBRO'), r.fecha_cobro,
                r.observaciones, r.estado, nvl(p_usuario, r.creado_por), r.fecha_creacion)
        returning id_cobro into v_cobro;

        -- El dinero entregado (sin IGTF) es el neto menos el IGTF: el neto ya descuenta la
        -- retencion. Si la retencion cubrio todo, no hay forma (no entro dinero).
        v_monto := round(nvl(r.monto_neto, 0) - nvl(r.igtf_monto, 0), 2);
        if v_monto > 0 then
            insert into cobros_formas (id_cobro, id_empresa, id_forma_pago, cod_moneda, tipo_cambio,
                                       monto, monto_bs, aplica_igtf, igtf_monto, igtf_bs, id_cuenta,
                                       referencia, conciliado, fecha_conciliacion, id_conciliacion,
                                       estado, id_recibo_origen, fecha_creacion)
            values (v_cobro, r.id_empresa, r.id_forma_pago, r.cod_moneda, r.tipo_cambio,
                    v_monto, round(v_monto * r.tipo_cambio, 2), r.aplica_igtf, r.igtf_monto, r.igtf_bs,
                    r.id_cuenta, r.referencia, r.conciliado, r.fecha_conciliacion, r.id_conciliacion,
                    r.estado, r.id_recibo, r.fecha_creacion);
        end if;

        update recibos set id_cobro = v_cobro where id_recibo = p_id_recibo;
    end prc_crear_cobro_de_recibo;

    procedure prc_registrar_cobro_multiple (
        p_id_cliente     in  number,
        p_fecha          in  date,
        p_documentos     in  clob,
        p_formas         in  clob,
        p_observaciones  in  varchar2 default null,
        p_usuario        in  varchar2,
        p_id_cobro       out number
    ) is
        v_emp       number;
        v_spe       char(1);
        v_fecha     date := trunc(nvl(p_fecha, sysdate));
        v_docs_bs   number := 0;
        v_ret_bs    number := 0;
        v_formas_bs number := 0;
        v_n_docs    number := 0;
        v_alic      number;
        v_primera   number;
        v_cuenta1   number;
        v_ref1      varchar2(60);
        v_vistas    varchar2(4000) := ',';
        v_favor     number := 0;
        v_codfp     varchar2(20);

        type t_doc is record (id_factura number, mon varchar2(3), tasa number, monto number, mon_bs number,
                              ret_iva number, comp_iva varchar2(20), ret_islr number, id_islr number,
                              comp_islr varchar2(20));
        type t_docs is table of t_doc index by pls_integer;
        d t_docs;
        type t_forma is record (id_forma number, mon varchar2(3), tasa number, monto number, mon_bs number,
                                aplica char(1), igtf number, igtf_bs number, id_cuenta number, ref varchar2(60));
        type t_formas is table of t_forma index by pls_integer;
        f t_formas;
        k pls_integer := 0;
    begin
        begin
            select c.id_empresa, case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S' then 'S' else 'N' end
              into v_emp, v_spe
              from clientes c join empresas e on e.id_empresa = c.id_empresa
             where c.id_cliente = p_id_cliente;
        exception
            when no_data_found then
                raise_application_error(-20088, 'Elige el cliente del cobro.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Ese cliente no es de una empresa suya.');
        end if;

        -- ---------------------------------------------------------- documentos
        for x in (select jt.* from json_table(nvl(p_documentos, '[]'), '$[*]' columns (
                      id_factura number path '$.id_factura', monto number path '$.monto',
                      ret_iva number path '$.ret_iva', comp_iva varchar2(40) path '$.comp_iva',
                      ret_islr number path '$.ret_islr', id_concepto_islr number path '$.id_concepto_islr',
                      comp_islr varchar2(40) path '$.comp_islr')) jt) loop
            if nvl(x.monto, 0) <= 0 then
                continue;
            end if;
            if instr(v_vistas, ',' || x.id_factura || ',') > 0 then
                raise_application_error(-20088, 'Una factura aparece dos veces en el cobro.');
            end if;
            v_vistas := v_vistas || x.id_factura || ',';
            k := d.count + 1;
            declare
                v_cli number; v_emp_f number; v_est varchar2(20); v_emis date; v_folio varchar2(30);
                v_sub number; v_tc number; v_saldo number; v_iva_bs number;
            begin
                select f.id_cliente, f.id_empresa, f.estado, f.fecha_emision, f.folio_factura, f.cod_moneda,
                       f.subtotal, nvl(f.tipo_cambio, 1)
                  into v_cli, v_emp_f, v_est, v_emis, v_folio, d(k).mon, v_sub, v_tc
                  from facturas f where f.id_factura = x.id_factura
                   for update of f.id_factura;
                if v_cli <> p_id_cliente or v_emp_f <> v_emp then
                    raise_application_error(-20088, 'La factura ' || v_folio || ' no es de este cliente.');
                end if;
                if v_est not in ('TIMBRADA', 'PARCIAL') then
                    raise_application_error(-20090, 'La factura ' || v_folio || ' no se puede cobrar: esta ' || v_est || '.');
                end if;
                if v_fecha < trunc(v_emis) then
                    raise_application_error(-20092, 'La fecha del cobro (' || to_char(v_fecha, 'DD/MM/YYYY')
                        || ') no puede ser anterior a la factura ' || v_folio
                        || ' (' || to_char(v_emis, 'DD/MM/YYYY') || '). Cambia la fecha del cobro.');
                end if;
                d(k).id_factura := x.id_factura;
                d(k).monto := round(x.monto, 2);
                v_saldo := fn_saldo_factura(x.id_factura);
                if d(k).monto > v_saldo + 0.01 then
                    raise_application_error(-20094, 'Lo abonado a la factura ' || v_folio || ' ('
                        || to_char(d(k).monto, 'FM999G999G990D00') || ' ' || d(k).mon || ') supera su saldo ('
                        || to_char(v_saldo, 'FM999G999G990D00') || ' ' || d(k).mon || ').');
                end if;
                d(k).tasa := tasa_doc(d(k).mon, v_fecha);
                d(k).mon_bs := round(d(k).monto * d(k).tasa, 2);

                -- retencion de IVA (como en el cobro simple)
                d(k).ret_iva := round(nvl(x.ret_iva, 0), 2);
                if d(k).ret_iva < 0 then
                    raise_application_error(-20092, 'La retencion no puede ser negativa.');
                end if;
                if d(k).ret_iva > 0 then
                    if not regexp_like(trim(x.comp_iva), '^[0-9]{14}$') then
                        raise_application_error(-20081, 'El comprobante de retencion de IVA de la factura ' || v_folio
                            || ' debe tener 14 digitos (AAAAMM + 8).');
                    end if;
                    v_iva_bs := fn_iva_retenido_bs(x.id_factura, 100, v_tc);
                    if d(k).ret_iva > v_iva_bs * 1.01 then
                        raise_application_error(-20092, 'La retencion de IVA de la factura ' || v_folio
                            || ' no puede pasar de su IVA (' || to_char(v_iva_bs, 'FM999G999G990D00') || ' Bs).');
                    end if;
                    d(k).comp_iva := trim(x.comp_iva);
                end if;

                -- retencion de ISLR (V15)
                d(k).ret_islr := round(nvl(x.ret_islr, 0), 2);
                if d(k).ret_islr < 0 then
                    raise_application_error(-20099, 'La retencion de ISLR no puede ser negativa.');
                end if;
                if d(k).ret_islr > 0 then
                    if x.id_concepto_islr is null then
                        raise_application_error(-20099, 'Indica el concepto de la retencion de ISLR de la factura ' || v_folio || '.');
                    end if;
                    if trim(x.comp_islr) is null then
                        raise_application_error(-20099, 'Falta el numero del comprobante de retencion de ISLR de la factura ' || v_folio || '.');
                    end if;
                    if d(k).ret_islr > round(nvl(v_sub, 0) * v_tc, 2) * 1.01 then
                        raise_application_error(-20099, 'La retencion de ISLR de la factura ' || v_folio
                            || ' no puede pasar de su base (' || to_char(round(v_sub * v_tc, 2), 'FM999G999G990D00') || ' Bs).');
                    end if;
                    d(k).id_islr := x.id_concepto_islr;
                    d(k).comp_islr := substr(trim(x.comp_islr), 1, 20);
                end if;
                if d(k).ret_iva + d(k).ret_islr > d(k).mon_bs + 0.01 then
                    raise_application_error(-20092, 'Las retenciones de la factura ' || v_folio || ' superan lo abonado.');
                end if;
            exception
                when no_data_found then
                    raise_application_error(-20088, 'Una de las facturas del cobro no existe.');
            end;
            v_docs_bs := v_docs_bs + d(k).mon_bs;
            v_ret_bs := v_ret_bs + d(k).ret_iva + d(k).ret_islr;
        end loop;
        if d.count = 0 then
            raise_application_error(-20088, 'Indica al menos una factura con el monto que se abona.');
        end if;

        -- ---------------------------------------------------------- formas de cobro
        for x in (select jt.* from json_table(nvl(p_formas, '[]'), '$[*]' columns (
                      id_forma_pago number path '$.id_forma_pago', moneda varchar2(10) path '$.moneda',
                      tasa number path '$.tasa', monto number path '$.monto',
                      aplica_igtf varchar2(5) path '$.aplica_igtf', id_cuenta number path '$.id_cuenta',
                      referencia varchar2(60) path '$.referencia')) jt) loop
            if nvl(x.monto, 0) <= 0 then
                continue;
            end if;
            k := f.count + 1;
            f(k).id_forma := x.id_forma_pago;
            f(k).mon := upper(trim(nvl(x.moneda, 'VES')));
            -- V6 (2026-12-01): «saldo a favor del cliente» paga con lo que le sobro en cobros anteriores.
            -- No entra dinero: va en Bs, sin IGTF y sin caja o banco.
            v_codfp := null;
            if x.id_forma_pago is not null then
                select max(codigo) into v_codfp from forma_pago where id_forma_pago = x.id_forma_pago;
            end if;
            if v_codfp = 'SALDO_FAVOR' then
                f(k).mon := 'VES';
                f(k).tasa := 1;
                f(k).monto := round(x.monto, 2);
                f(k).mon_bs := f(k).monto;
                f(k).aplica := 'N';
                f(k).igtf := 0;
                f(k).igtf_bs := 0;
                f(k).id_cuenta := null;
                f(k).ref := x.referencia;
                v_favor := v_favor + f(k).mon_bs;
                v_formas_bs := v_formas_bs + f(k).mon_bs;
                continue;
            end if;
            f(k).tasa := case when f(k).mon in ('VES', 'BS') then 1
                              else nvl(nullif(x.tasa, 0), tasa_doc(f(k).mon, v_fecha)) end;
            if f(k).mon not in ('VES', 'BS') and f(k).tasa = 1 then
                raise_application_error(-20093, 'No hay una tasa de cambio valida para ' || f(k).mon || '.');
            end if;
            f(k).monto := round(x.monto, 2);
            f(k).mon_bs := round(f(k).monto * f(k).tasa, 2);
            if x.aplica_igtf is null then
                f(k).aplica := case when f(k).mon not in ('VES', 'BS') and v_spe = 'S' then 'S' else 'N' end;
            else
                f(k).aplica := case when upper(trim(x.aplica_igtf)) = 'S' then 'S' else 'N' end;
                if f(k).aplica = 'S' and (f(k).mon in ('VES', 'BS') or v_spe <> 'S') then
                    raise_application_error(-20093,
                        'El IGTF solo aplica a cobros en moneda extranjera entre dos Sujetos Pasivos Especiales.');
                end if;
            end if;
            if f(k).aplica = 'S' then
                v_alic := fn_alicuota_igtf(v_emp);
                f(k).igtf := round(f(k).monto * v_alic / 100, 2);
                f(k).igtf_bs := round(f(k).igtf * f(k).tasa, 2);
            else
                f(k).igtf := 0;
                f(k).igtf_bs := 0;
            end if;
            f(k).id_cuenta := fn_cuenta_fondos(v_emp, x.id_cuenta);
            f(k).ref := x.referencia;
            v_formas_bs := v_formas_bs + f(k).mon_bs;
        end loop;

        if v_favor > 0 and v_favor > fn_saldo_favor_cliente(p_id_cliente) + 0.01 then
            raise_application_error(-20098, 'El cliente solo tiene '
                || to_char(fn_saldo_favor_cliente(p_id_cliente), 'FM999G999G999G990D00') || ' Bs de saldo a favor.');
        end if;

        -- ---------------------------------------------------------- cuadre
        if v_formas_bs + v_ret_bs < v_docs_bs - 0.01 then
            raise_application_error(-20098, 'Falta dinero: lo abonado a las facturas es '
                || to_char(v_docs_bs, 'FM999G999G999G990D00') || ' Bs y las formas de cobro mas las retenciones suman '
                || to_char(v_formas_bs + v_ret_bs, 'FM999G999G999G990D00') || ' Bs (faltan '
                || to_char(v_docs_bs - v_formas_bs - v_ret_bs, 'FM999G999G999G990D00') || ' Bs).');
        end if;

        insert into cobros (id_empresa, id_cliente, numero, fecha_cobro, observaciones, saldo_favor_bs,
                            estado, creado_por)
        values (v_emp, p_id_cliente, fn_asignar_folio(v_emp, 'COBRO'), v_fecha, p_observaciones,
                greatest(round(v_formas_bs + v_ret_bs - v_docs_bs, 2), 0), 'ACTIVO', p_usuario)
        returning id_cobro into p_id_cobro;

        if f.count > 0 then
            v_primera := f(1).id_forma;
            v_cuenta1 := f(1).id_cuenta;
            v_ref1 := f(1).ref;
        end if;
        for i in 1 .. f.count loop
            insert into cobros_formas (id_cobro, id_empresa, id_forma_pago, cod_moneda, tipo_cambio, monto,
                                       monto_bs, aplica_igtf, igtf_monto, igtf_bs, id_cuenta, referencia,
                                       conciliado, estado)
            values (p_id_cobro, v_emp, f(i).id_forma, f(i).mon, f(i).tasa, f(i).monto, f(i).mon_bs,
                    f(i).aplica, f(i).igtf, f(i).igtf_bs, f(i).id_cuenta, f(i).ref, 'N', 'ACTIVO');
        end loop;

        -- Una linea (recibo) por factura. Las columnas de dinero del recibo quedan en la moneda de la
        -- factura (lo abonado); el dinero que entra esta en COBROS_FORMAS.
        for i in 1 .. d.count loop
            insert into recibos (id_empresa, id_factura, fecha_cobro, id_forma_pago, cod_moneda, tipo_cambio,
                                 monto_cobrado, monto_bs, monto_factura, aplica_igtf, igtf_monto, igtf_bs,
                                 retencion_iva_bs, nro_comprobante_retencion, retencion_islr_bs, id_concepto_islr,
                                 nro_comprobante_islr, monto_neto, referencia, conciliado, estado, creado_por,
                                 id_cuenta, id_cobro, observaciones)
            values (v_emp, d(i).id_factura, v_fecha, v_primera, d(i).mon, d(i).tasa,
                    d(i).monto, d(i).mon_bs, d(i).monto, 'N', 0, 0,
                    d(i).ret_iva, d(i).comp_iva, d(i).ret_islr, d(i).id_islr,
                    d(i).comp_islr, round(d(i).monto - (d(i).ret_iva + d(i).ret_islr) / d(i).tasa, 2), v_ref1,
                    'N', 'ACTIVO', p_usuario, v_cuenta1, p_id_cobro, p_observaciones);
            actualiza_factura(d(i).id_factura);
        end loop;
    end prc_registrar_cobro_multiple;

    procedure prc_anular (
        p_id_cobro in number,
        p_usuario  in varchar2
    ) is
        v_emp    number;
        v_estado varchar2(10);
        v_n      number;
    begin
        begin
            select id_empresa, estado into v_emp, v_estado from cobros where id_cobro = p_id_cobro for update;
        exception
            when no_data_found then
                raise_application_error(-20095, 'Ese cobro no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;
        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro ya esta anulado.');
        end if;
        -- V6: si dejo saldo a favor y ese saldo ya se uso en otro cobro, no se puede anular primero este
        declare v_fav number; v_cli number;
        begin
            select saldo_favor_bs, id_cliente into v_fav, v_cli from cobros where id_cobro = p_id_cobro;
            if v_fav > 0 and fn_saldo_favor_cliente(v_cli) < v_fav - 0.01 then
                raise_application_error(-20095, 'El saldo a favor de este cobro ya se uso en otro cobro: '
                    || 'anula primero el cobro que lo uso.');
            end if;
        end;
        -- Solo bloquea una conciliacion bancaria CERRADA: anularlo descuadraria un periodo que ya
        -- cuadro con el banco. La marca simple de «conciliado» o una conciliacion abierta no impiden.
        select count(*) into v_n from cobros_formas f join conciliaciones c on c.id_conciliacion = f.id_conciliacion
         where f.id_cobro = p_id_cobro and f.estado = 'ACTIVO' and c.estado = 'CERRADA';
        if v_n > 0 then
            raise_application_error(-20095, 'El cobro esta en una conciliacion bancaria cerrada: no se puede anular.');
        end if;
        -- si estaba en una conciliacion abierta, sale de ella
        update cobros_formas set id_conciliacion = null, conciliado = 'N', fecha_conciliacion = null
         where id_cobro = p_id_cobro and id_conciliacion is not null;
        update cobros set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = systimestamp
         where id_cobro = p_id_cobro;
        update cobros_formas set estado = 'ANULADO' where id_cobro = p_id_cobro;
        for r in (select id_recibo, id_factura from recibos where id_cobro = p_id_cobro and estado = 'ACTIVO') loop
            update recibos set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = systimestamp
             where id_recibo = r.id_recibo;
            actualiza_factura(r.id_factura);
        end loop;
    end prc_anular;

end pkg_cobros;
/
