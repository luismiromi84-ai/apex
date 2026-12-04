create or replace package body pkg_ia_consultas as
    c_max constant pls_integer := 25;

    -- la empresa activa de la sesion, solo si el usuario tiene acceso; si no, NULL
    function empresa return number is
        v_emp number := fn_clean_num(v('F_EMPRESA_ACTIVA'));
        v_n   number;
    begin
        if nvl(v_emp, 0) = 0 then return null; end if;
        select count(*) into v_n
          from v_empresas_usuario
         where upper(username) = upper(apex_application.g_user) and id_empresa = v_emp;
        return case when v_n > 0 then v_emp end;
    end empresa;

    function err(p_msg varchar2) return clob is
    begin
        return to_clob('{"error":"' || replace(p_msg, '"', '''') || '"}');
    end err;

    function fecha(p_txt varchar2) return date is
    begin
        return to_date(trim(p_txt), 'YYYY-MM-DD');
    exception when others then
        return null;
    end fecha;

    function fn_stock_bajo return clob is
        v_emp number := empresa;
        v_j clob;
    begin
        if v_emp is null then return err('No hay una empresa activa con acceso para este usuario.'); end if;
        select json_arrayagg(json_object('codigo' value codigo, 'articulo' value nombre,
                                         'existencia' value existencia, 'minimo' value stock_minimo) returning clob)
          into v_j
          from (select p.codigo, p.nombre, nvl(s.cantidad, 0) existencia, p.stock_minimo
                  from producto_servicio p
                  left join kardex_saldo s on s.id_empresa = p.id_empresa
                                          and s.id_producto_servicio = p.id_producto_servicio
                 where p.id_empresa = v_emp and nvl(p.tipo, 'PRODUCTO') <> 'SERVICIO' and p.estado = 'ACTIVO'
                   and nvl(p.stock_minimo, 0) > 0 and nvl(s.cantidad, 0) <= p.stock_minimo
                 order by nvl(s.cantidad, 0) - p.stock_minimo
                 fetch first c_max rows only);
        return nvl(v_j, to_clob('[]'));
    end fn_stock_bajo;

    function fn_valor_inventario return clob is
        v_emp number := empresa;
        v_art number; v_uni number; v_bs number; v_ref number; v_tasa number; v_j clob;
    begin
        if v_emp is null then return err('No hay una empresa activa con acceso para este usuario.'); end if;
        select count(*), nvl(sum(cantidad), 0), nvl(sum(valor_bs), 0), nvl(sum(valor_ref), 0)
          into v_art, v_uni, v_bs, v_ref from kardex_saldo where id_empresa = v_emp;
        v_tasa := fn_tasa_ves(trunc(sysdate), 'USD');
        select json_object('articulos' value v_art, 'unidades' value v_uni, 'valor_bs' value round(v_bs, 2),
                           'valor_usd_historico' value round(v_ref, 2), 'tasa_usd_hoy' value v_tasa,
                           'valor_usd_a_tasa_de_hoy' value case when v_tasa > 0 then round(v_bs / v_tasa, 2) end
                           returning clob) into v_j from dual;
        return v_j;
    end fn_valor_inventario;

    function fn_buscar_articulo(p_texto in varchar2) return clob is
        v_emp number := empresa;
        v_j clob;
        v_t varchar2(200) := '%' || upper(trim(substr(p_texto, 1, 100))) || '%';
    begin
        if v_emp is null then return err('No hay una empresa activa con acceso para este usuario.'); end if;
        if trim(p_texto) is null then return err('Escribe el nombre o codigo del articulo.'); end if;
        select json_arrayagg(json_object('codigo' value codigo, 'articulo' value nombre, 'tipo' value tipo,
                                         'precio_sugerido' value precio_sugerido, 'existencia' value existencia,
                                         'costo_promedio_bs' value cpp) returning clob)
          into v_j
          from (select p.codigo, p.nombre, p.tipo, p.precio_sugerido, s.cantidad existencia,
                       round(s.costo_promedio_bs, 2) cpp
                  from producto_servicio p
                  left join kardex_saldo s on s.id_empresa = p.id_empresa
                                          and s.id_producto_servicio = p.id_producto_servicio
                 where p.id_empresa = v_emp and p.estado = 'ACTIVO'
                   and (upper(p.nombre) like v_t or upper(p.codigo) like v_t or upper(p.codigo_barras) like v_t)
                 order by p.nombre fetch first c_max rows only);
        return nvl(v_j, to_clob('[]'));
    end fn_buscar_articulo;

    function fn_ventas_periodo(p_desde in varchar2, p_hasta in varchar2) return clob is
        v_emp number := empresa;
        v_d date := fecha(p_desde);
        v_h date := fecha(p_hasta);
        v_n number; v_bs number; v_j clob;
    begin
        if v_emp is null then return err('No hay una empresa activa con acceso para este usuario.'); end if;
        if v_d is null or v_h is null or v_h < v_d then return err('Las fechas deben ser AAAA-MM-DD y desde <= hasta.'); end if;
        -- facturas y notas de debito procesadas menos notas de credito, en Bs sin IVA y con IVA, a la tasa de cada documento
        select count(*), nvl(sum(case when tipo_documento = 'NC' then -1 else 1 end
                                 * round(abs(subtotal) * nvl(nullif(tipo_cambio, 0), 1), 2)), 0)
          into v_n, v_bs
          from facturas
         where id_empresa = v_emp and trunc(fecha_emision) between v_d and v_h
           and tipo_documento in ('FAC', 'ND', 'NC') and estado in ('TIMBRADA', 'PARCIAL', 'PAGADA');
        select json_object('desde' value to_char(v_d, 'YYYY-MM-DD'), 'hasta' value to_char(v_h, 'YYYY-MM-DD'),
                           'documentos' value v_n, 'ventas_netas_bs_sin_iva' value v_bs returning clob) into v_j from dual;
        return v_j;
    end fn_ventas_periodo;

    function fn_saldo_cliente(p_texto in varchar2) return clob is
        v_emp number := empresa;
        v_j clob;
        v_t varchar2(200) := '%' || upper(trim(substr(p_texto, 1, 100))) || '%';
        v_arr json_array_t := json_array_t();
        v_o json_object_t;
        v_deuda number;
        v_k pls_integer := 0;
    begin
        if v_emp is null then return err('No hay una empresa activa con acceso para este usuario.'); end if;
        if trim(p_texto) is null then return err('Escribe el nombre o RIF del cliente.'); end if;
        for c in (select id_cliente, razon_social, rif, dias_credito, limite_credito
                    from clientes
                   where id_empresa = v_emp and (upper(razon_social) like v_t or upper(rif) like v_t)
                   order by razon_social fetch first 10 rows only) loop
            v_deuda := 0;
            for f in (select id_factura, nvl(nullif(tipo_cambio, 0), 1) tc from facturas
                       where id_cliente = c.id_cliente and tipo_documento in ('FAC', 'ND')
                         and estado in ('TIMBRADA', 'PARCIAL')) loop
                v_deuda := v_deuda + fn_saldo_factura(f.id_factura) * f.tc;
            end loop;
            v_o := json_object_t();
            v_o.put('cliente', c.razon_social); v_o.put('rif', c.rif);
            v_o.put('debe_bs', round(v_deuda, 2));
            v_o.put('credito_en_uso_bs', fn_credito_usado_cliente(c.id_cliente));
            v_o.put('dias_credito', nvl(c.dias_credito, 0));
            if c.limite_credito is not null then v_o.put('limite_credito_bs', c.limite_credito); end if;
            v_arr.append(v_o);
            v_k := v_k + 1;
        end loop;
        return v_arr.to_clob;
    end fn_saldo_cliente;
end pkg_ia_consultas;
/
