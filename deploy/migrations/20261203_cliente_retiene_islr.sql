-- =============================================================================
-- 20261203_cliente_retiene_islr.sql
--
-- El cliente que retiene ISLR (2026-12-03): CLIENTES.RETIENE_ISLR (S/N) y CLIENTES.ID_CONCEPTO_ISLR, y
-- fn_islr_factura_bs, con la que la pantalla de cobro (59) propone la retencion de ISLR. La ficha del
-- cliente (21) y la pantalla de cobro van en el export. Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261203_cliente_retiene_islr.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_n number;
begin
    select count(*) into v_n from all_tab_columns
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES' and column_name = 'RETIENE_ISLR';
    if v_n = 0 then
        execute immediate 'alter table clientes add (retiene_islr char(1) default ''N'' not null,'
                       || ' id_concepto_islr number)';
        execute immediate 'alter table clientes add constraint ck_clientes_retiene_islr'
                       || ' check (retiene_islr in (''S'', ''N''))';
        execute immediate 'alter table clientes add constraint fk_clientes_concepto_islr'
                       || ' foreign key (id_concepto_islr) references islr_conceptos (id_concepto)';
        execute immediate 'create index ix_clientes_concepto_islr on clientes (id_concepto_islr)';
    end if;
end;
/

create or replace function fn_islr_factura_bs (
    p_id_factura  in number,
    p_id_concepto in number
) return number is
    v_tarifa number;
    v_bpct   number;
    v_base   number;
begin
    if p_id_factura is null or p_id_concepto is null then
        return 0;
    end if;

    select nvl(tarifa, 0), nvl(base_pct, 0)
      into v_tarifa, v_bpct
      from islr_conceptos
     where id_concepto = p_id_concepto;

    select nvl(sum(nvl(d.subtotal_bs, 0)), 0)
      into v_base
      from facturas_det d
      left join impuestos i on i.id_impuesto = d.id_impuesto
     where d.id_factura = p_id_factura
       and nvl(i.cod_impuesto, 'X') <> 'IGTF';

    return greatest(round(v_base * v_bpct / 100 * v_tarifa / 100
                          - pkg_retenciones.fn_islr_sustraendo_bs(p_id_concepto), 2), 0);
exception
    when no_data_found then
        return 0;
end fn_islr_factura_bs;
/

declare
    v_n number;
begin
    dbms_utility.compile_schema('WKSP_SYPEXWS', false);
    select count(*) into v_n from all_objects where owner = 'WKSP_SYPEXWS' and status = 'INVALID';
    if v_n > 0 then
        raise_application_error(-20100, 'Hay ' || v_n || ' objetos invalidos');
    end if;
end;
/
