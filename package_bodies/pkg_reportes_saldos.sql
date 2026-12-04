create or replace package body pkg_reportes_saldos as
    c_nls constant varchar2(40) := 'NLS_NUMERIC_CHARACTERS=' || chr(39) || ',.' || chr(39);

    function m(p_n number) return varchar2 is
    begin
        return to_char(nvl(p_n, 0), 'FM999G999G999G990D00', c_nls);
    end m;

    function acceso(p_empresa number) return boolean is
        v_n number;
    begin
        select count(*) into v_n from v_empresas_usuario
         where upper(username) = upper(apex_application.g_user) and id_empresa = p_empresa;
        return v_n > 0;
    end acceso;

    function tramo(p_dias number) return pls_integer is
    begin
        return case when p_dias <= 0 then 1 when p_dias <= 30 then 2 when p_dias <= 60 then 3
                    when p_dias <= 90 then 4 else 5 end;
    end tramo;

    function cabecera(p_primera varchar2) return varchar2 is
    begin
        return '<table class="spx-cc"><thead><tr><th>' || p_primera || '</th><th class="num">Por vencer</th>'
            || '<th class="num">1-30</th><th class="num">31-60</th><th class="num">61-90</th>'
            || '<th class="num">M&aacute;s de 90</th><th class="num">Total (Bs)</th></tr></thead><tbody>';
    end cabecera;

    function fila(p_nombre varchar2, p_t1 number, p_t2 number, p_t3 number, p_t4 number, p_t5 number,
                  p_clase varchar2 default null, p_clic varchar2 default null) return varchar2 is
    begin
        return '<tr' || case when p_clase is not null then ' class="' || p_clase || '"' end
            || case when p_clic is not null then ' class="spx-clic" onclick="' || p_clic || '"' end || '>'
            || '<td>' || p_nombre || '</td><td class="num">' || m(p_t1) || '</td><td class="num">' || m(p_t2)
            || '</td><td class="num">' || m(p_t3) || '</td><td class="num">' || m(p_t4)
            || '</td><td class="num">' || m(p_t5) || '</td><td class="num"><b>'
            || m(p_t1 + p_t2 + p_t3 + p_t4 + p_t5) || '</b></td></tr>';
    end fila;

    function fn_antiguedad(p_empresa in number, p_tipo in varchar2, p_corte in date) return clob is
        v_html clob;
        t number := 0; t1 number := 0; t2 number := 0; t3 number := 0; t4 number := 0; t5 number := 0;
        v_hay boolean := false;
        v_corte date := trunc(nvl(p_corte, sysdate));
        type tn is table of number index by pls_integer;
        a tn;
        procedure cierra(p_nombre varchar2, p_clic varchar2) is
        begin
            v_html := v_html || fila(p_nombre, a(1), a(2), a(3), a(4), a(5), null, p_clic);
            t1 := t1 + a(1); t2 := t2 + a(2); t3 := t3 + a(3); t4 := t4 + a(4); t5 := t5 + a(5);
            v_hay := true;
        end cierra;
        procedure limpia is
        begin
            for i in 1 .. 5 loop a(i) := 0; end loop;
        end limpia;
    begin
        if p_empresa is null or not acceso(p_empresa) then return null; end if;
        dbms_lob.createtemporary(v_html, true);
        v_html := cabecera(case when p_tipo = 'C' then 'Cliente' else 'Proveedor' end);
        if p_tipo = 'C' then
            for c in (select cl.id_cliente id, cl.razon_social nombre from clientes cl
                       where cl.id_empresa = p_empresa
                         and exists (select 1 from facturas f where f.id_cliente = cl.id_cliente
                                      and f.tipo_documento in ('FAC', 'ND') and f.estado in ('TIMBRADA', 'PARCIAL'))
                       order by cl.razon_social) loop
                limpia;
                t := 0;
                for f in (select id_factura, nvl(nullif(tipo_cambio, 0), 1) tc,
                                 trunc(nvl(fecha_vencimiento, fecha_emision)) venc
                            from facturas where id_cliente = c.id and id_empresa = p_empresa and tipo_documento in ('FAC', 'ND')
                             and estado in ('TIMBRADA', 'PARCIAL') and trunc(fecha_emision) <= v_corte) loop
                    t := fn_saldo_factura(f.id_factura) * f.tc;
                    if t > 0.005 then
                        a(tramo(v_corte - f.venc)) := a(tramo(v_corte - f.venc)) + t;
                    end if;
                end loop;
                if a(1) + a(2) + a(3) + a(4) + a(5) > 0.005 then
                    cierra(apex_escape.html(c.nombre),
                           'spxEstado(''C'',' || c.id || ')');
                end if;
            end loop;
        else
            for c in (select pr.id_proveedor id, pr.razon_social nombre from proveedores pr
                       where pr.id_empresa = p_empresa
                         and exists (select 1 from compras k where k.id_proveedor = pr.id_proveedor
                                      and k.tipo_documento in ('FAC', 'ND') and k.estado in ('REGISTRADA', 'PARCIAL'))
                       order by pr.razon_social) loop
                limpia;
                for k in (select id_compra, nvl(nullif(tipo_cambio, 0), 1) tc,
                                 trunc(nvl(fecha_vencimiento, fecha_emision)) venc
                            from compras where id_proveedor = c.id and id_empresa = p_empresa and tipo_documento in ('FAC', 'ND')
                             and estado in ('REGISTRADA', 'PARCIAL') and trunc(fecha_emision) <= v_corte) loop
                    t := fn_saldo_compra(k.id_compra) * k.tc;
                    if t > 0.005 then
                        a(tramo(v_corte - k.venc)) := a(tramo(v_corte - k.venc)) + t;
                    end if;
                end loop;
                if a(1) + a(2) + a(3) + a(4) + a(5) > 0.005 then
                    cierra(apex_escape.html(c.nombre),
                           'spxEstado(''P'',' || c.id || ')');
                end if;
            end loop;
        end if;
        if not v_hay then
            return to_clob('<p class="spx-ayuda">No hay saldos pendientes.</p>');
        end if;
        v_html := v_html || fila('Total', t1, t2, t3, t4, t5, 'spx-tot') || '</tbody></table>'
            || '<p class="spx-ayuda">Saldos pendientes al ' || to_char(v_corte, 'DD/MM/YYYY')
            || ', en bol&iacute;vares a la tasa de cada documento. Pulsa un nombre para ver su estado de cuenta.</p>';
        return v_html;
    end fn_antiguedad;

    function fn_estado_cuenta(p_empresa in number, p_tipo in varchar2, p_id_tercero in number,
                              p_corte in date) return clob is
        v_html clob;
        v_corte date := trunc(nvl(p_corte, sysdate));
        v_nombre varchar2(300);
        v_rif varchar2(50);
        v_saldo number; v_bs number; v_tot number := 0; v_dias number; v_n pls_integer := 0;
        v_doc varchar2(60);
    begin
        if p_empresa is null or not acceso(p_empresa) then return null; end if;
        begin
            if p_tipo = 'C' then
                select razon_social, rif into v_nombre, v_rif from clientes
                 where id_cliente = p_id_tercero and id_empresa = p_empresa;
            else
                select razon_social, rif into v_nombre, v_rif from proveedores
                 where id_proveedor = p_id_tercero and id_empresa = p_empresa;
            end if;
        exception when no_data_found then return null;
        end;
        dbms_lob.createtemporary(v_html, true);
        v_html := '<h3>' || apex_escape.html(v_nombre) || ' &middot; ' || apex_escape.html(v_rif) || '</h3>'
            || '<p class="spx-ayuda">Estado de cuenta ' || case when p_tipo = 'C' then 'por cobrar' else 'por pagar' end
            || ' al ' || to_char(v_corte, 'DD/MM/YYYY') || '</p>'
            || '<table class="spx-cc"><thead><tr><th>Documento</th><th>Emisi&oacute;n</th><th>Vence</th>'
            || '<th class="num">D&iacute;as</th><th>Moneda</th><th class="num">Saldo</th>'
            || '<th class="num">Saldo (Bs)</th></tr></thead><tbody>';
        if p_tipo = 'C' then
            for f in (select id_factura, tipo_documento, folio_factura, cod_moneda, fecha_emision,
                             nvl(nullif(tipo_cambio, 0), 1) tc, trunc(nvl(fecha_vencimiento, fecha_emision)) venc
                        from facturas where id_cliente = p_id_tercero and id_empresa = p_empresa
                         and tipo_documento in ('FAC', 'ND') and estado in ('TIMBRADA', 'PARCIAL')
                         and trunc(fecha_emision) <= v_corte order by fecha_emision, id_factura) loop
                v_saldo := fn_saldo_factura(f.id_factura);
                if v_saldo > 0.005 then
                    v_bs := v_saldo * f.tc; v_tot := v_tot + v_bs; v_dias := v_corte - f.venc; v_n := v_n + 1;
                    v_html := v_html || '<tr><td>' || f.tipo_documento || ' ' || apex_escape.html(f.folio_factura)
                        || '</td><td>' || to_char(f.fecha_emision, 'DD/MM/YYYY') || '</td><td>' || to_char(f.venc, 'DD/MM/YYYY')
                        || '</td><td class="num">' || case when v_dias > 0 then to_char(v_dias) else '-' end
                        || '</td><td>' || f.cod_moneda || '</td><td class="num">' || m(v_saldo)
                        || '</td><td class="num">' || m(v_bs) || '</td></tr>';
                end if;
            end loop;
        else
            for k in (select id_compra, tipo_documento, folio_factura, cod_moneda, fecha_emision,
                             nvl(nullif(tipo_cambio, 0), 1) tc, trunc(nvl(fecha_vencimiento, fecha_emision)) venc
                        from compras where id_proveedor = p_id_tercero and id_empresa = p_empresa
                         and tipo_documento in ('FAC', 'ND') and estado in ('REGISTRADA', 'PARCIAL')
                         and trunc(fecha_emision) <= v_corte order by fecha_emision, id_compra) loop
                v_saldo := fn_saldo_compra(k.id_compra);
                if v_saldo > 0.005 then
                    v_bs := v_saldo * k.tc; v_tot := v_tot + v_bs; v_dias := v_corte - k.venc; v_n := v_n + 1;
                    v_html := v_html || '<tr><td>' || k.tipo_documento || ' ' || apex_escape.html(k.folio_factura)
                        || '</td><td>' || to_char(k.fecha_emision, 'DD/MM/YYYY') || '</td><td>' || to_char(k.venc, 'DD/MM/YYYY')
                        || '</td><td class="num">' || case when v_dias > 0 then to_char(v_dias) else '-' end
                        || '</td><td>' || k.cod_moneda || '</td><td class="num">' || m(v_saldo)
                        || '</td><td class="num">' || m(v_bs) || '</td></tr>';
                end if;
            end loop;
        end if;
        if v_n = 0 then
            return v_html || '<tr><td colspan="7">Sin saldos pendientes.</td></tr></tbody></table>';
        end if;
        return v_html || '<tr class="spx-tot"><td colspan="6">Total pendiente</td><td class="num">' || m(v_tot)
            || '</td></tr></tbody></table>';
    end fn_estado_cuenta;
end pkg_reportes_saldos;
/
