-- =============================================================================
-- 20261203_cliente_islr_verificacion.sql
--
-- El cliente que retiene ISLR (2026-12-03): CLIENTES.RETIENE_ISLR / ID_CONCEPTO_ISLR y la funcion
-- fn_islr_factura_bs, con la que la pantalla de cobro (59) propone la retencion de ISLR.
--
--   I1 las dos columnas existen, con su CHECK (S/N) y su llave al catalogo de conceptos
--   I2 fn_islr_factura_bs = base sin IGTF x base_pct x tarifa - sustraendo (concepto sin sustraendo)
--   I3 un concepto cuyo sustraendo supera lo retenido da 0 (nunca negativo); concepto nulo o
--      inexistente da 0
--   I4 la ficha del cliente (21) tiene sus dos campos y los carga y guarda
--   I5 la pantalla de cobro (59) trae el ISLR pendiente y el concepto del cliente en cada fila
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261203_cliente_islr_verificacion.sql
-- FALLAS=0 = EXITO.
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_fallas number := 0;
    v_lista  varchar2(3000) := '';
    v_n      number;
    v_fac    number;
    v_base   number;
    v_esp    number;
    v_val    number;
    v_con    number;
    v_con2   number;

    procedure falla(p_caso varchar2, p_detalle varchar2) is
    begin
        v_fallas := v_fallas + 1;
        v_lista  := v_lista || ' | ' || p_caso || ': ' || substrb(p_detalle, 1, 150);
    end;
begin
    -- I1
    select count(*) into v_n from all_tab_columns
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES' and column_name in ('RETIENE_ISLR', 'ID_CONCEPTO_ISLR');
    if v_n <> 2 then falla('I1', 'faltan columnas en CLIENTES'); end if;
    select count(*) into v_n from all_constraints
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES'
       and constraint_name in ('CK_CLIENTES_RETIENE_ISLR', 'FK_CLIENTES_CONCEPTO_ISLR');
    if v_n <> 2 then falla('I1', 'faltan el CHECK o la llave a islr_conceptos'); end if;
    begin
        savepoint sp_i1;
        update clientes set retiene_islr = 'X' where rownum = 1;
        rollback to sp_i1;
        falla('I1', 'acepto retiene_islr = X');
    exception
        when others then
            rollback to sp_i1;
            if sqlcode <> -2290 then falla('I1', sqlerrm); end if;
    end;

    -- concepto sin sustraendo (p. ej. 055 Servicios, 2 %) y concepto con sustraendo (002)
    select min(id_concepto) into v_con from islr_conceptos
     where activo = 'S' and nvl(sustraendo_ut, 0) = 0 and tarifa > 0 and base_pct = 100;
    select min(id_concepto) into v_con2 from islr_conceptos where activo = 'S' and sustraendo_ut > 0;

    -- I2: una factura real de venta con lineas
    select min(f.id_factura) into v_fac
      from facturas f where f.id_empresa < 900000 and f.tipo_documento = 'FAC'
       and exists (select 1 from facturas_det d where d.id_factura = f.id_factura and d.subtotal_bs > 0);
    if v_fac is null or v_con is null then
        falla('I2', 'faltan datos base (factura o concepto)');
    else
        select nvl(sum(d.subtotal_bs), 0) into v_base
          from facturas_det d left join impuestos i on i.id_impuesto = d.id_impuesto
         where d.id_factura = v_fac and nvl(i.cod_impuesto, 'X') <> 'IGTF';
        select round(v_base * base_pct / 100 * tarifa / 100, 2) into v_esp from islr_conceptos where id_concepto = v_con;
        v_val := fn_islr_factura_bs(v_fac, v_con);
        if abs(v_val - v_esp) > 0.01 then
            falla('I2', 'la funcion da ' || v_val || ' y se esperaba ' || v_esp);
        end if;
    end if;

    -- I3
    if v_con2 is not null and v_fac is not null then
        select round(v_base * base_pct / 100 * tarifa / 100, 2) - pkg_retenciones.fn_islr_sustraendo_bs(id_concepto)
          into v_esp from islr_conceptos where id_concepto = v_con2;
        v_val := fn_islr_factura_bs(v_fac, v_con2);
        if v_val <> greatest(v_esp, 0) or v_val < 0 then
            falla('I3', 'concepto con sustraendo: da ' || v_val || ' y se esperaba ' || greatest(v_esp, 0));
        end if;
    end if;
    if fn_islr_factura_bs(v_fac, null) <> 0 or fn_islr_factura_bs(v_fac, -1) <> 0 or fn_islr_factura_bs(null, v_con) <> 0 then
        falla('I3', 'concepto nulo o inexistente no da 0');
    end if;

    -- I4
    select count(*) into v_n from apex_application_page_items
     where application_id = 100 and page_id = 21 and item_name in ('P21_RETIENE_ISLR', 'P21_ID_CONCEPTO_ISLR');
    if v_n <> 2 then falla('I4', 'la ficha del cliente no tiene los dos campos'); end if;
    select count(*) into v_n from apex_application_page_proc
     where application_id = 100 and page_id = 21 and instr(upper(process_source), 'RETIENE_ISLR') > 0;
    if v_n < 2 then falla('I4', 'la ficha no carga y guarda retiene_islr (' || v_n || ' procesos)'); end if;

    -- I5
    select count(*) into v_n from apex_application_page_regions
     where application_id = 100 and page_id = 59 and region_static_id = 'cobro-facturas'
       and instr(lower(region_source), 'fn_islr_factura_bs') > 0 and instr(lower(region_source), 'data-ipend') > 0
       and instr(lower(region_source), 'data-icon') > 0;
    if v_n <> 1 then falla('I5', 'la pantalla de cobro no trae el ISLR pendiente y el concepto'); end if;

    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || v_lista, 1, 3900));
exception
    when others then
        if sqlcode = -20100 then raise; end if;
        raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || (v_fallas + 1) || v_lista
            || ' | ERROR: ' || sqlerrm, 1, 3900));
end;
/
