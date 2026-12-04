-- =============================================================================
-- fn_islr_factura_bs.sql
--
-- ISLR que el CLIENTE le retiene a la empresa por una factura de venta, en bolivares (2026-12-03):
-- base (lineas sin IGTF, en Bs, por el % de base del concepto) x tarifa del concepto, menos el
-- sustraendo en UT. Es la misma regla que usa el sistema para el ISLR de las compras
-- (pkg_retenciones.fn_islr_retencion_bs). Nunca negativa; 0 si el concepto no existe.
--
-- La pantalla de cobro (59) la usa para proponer la retencion de ISLR cuando el cliente esta marcado
-- como agente de retencion de ISLR (CLIENTES.RETIENE_ISLR + CLIENTES.ID_CONCEPTO_ISLR).
-- =============================================================================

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
