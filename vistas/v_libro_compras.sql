-- =============================================================================
-- vistas/v_libro_compras.sql
--
-- Libro de compras de Venezuela con el formato del SENIAT (2026-12-01). Una fila por documento
-- (factura, nota de débito, nota de crédito del proveedor), en Bs. La consumen la pantalla del libro
-- (18), el Excel y el PDF (fn_libro_seniat) y las verificaciones.
--
-- Reglas:
--   - Un borrador (BORRADOR) no va al libro: no esta registrado. Una compra anulada si (03-anu, en 0).
--   - Notas de crédito en negativo; un documento ANULADO sale con importes en 0 y transacción 03-anu.
--   - SIN_CREDITO = compras exentas o no gravadas (sin derecho a crédito fiscal).
--   - Las líneas de IGTF y el IGTF congelado de la compra (compras.igtf_bs) van en IGTF_PAGADO; no
--     entran en el total con IVA.
--   - IVA_RETENIDO: el de la factura (retencion_iva_bs); en una nota, el IVA de la nota por el
--     porcentaje retenido en la factura de origen (la misma regla que tenía la pantalla).
--   - COMPROBANTE: el comprobante de retención de IVA activo de la compra.
--   - TIPO_PROVEEDOR como lo pide el SENIAT: PJD / PNR (domiciliado o residente) y PJND / PNNR.
--   - No hay importaciones en el sistema: las columnas de importación del libro salen en 0.
--
-- No filtra empresa ni período: lo hace quien la consulta (id_empresa y fecha_emision).
-- =============================================================================

create or replace view v_libro_compras as
with lin as (
    select d.id_compra,
           nvl(d.porcentaje_impuesto, 0) as pct,
           case when i.cod_impuesto = 'IGTF' then 'S' else 'N' end as es_igtf,
           nvl(d.subtotal_bs, 0) as base_bs,
           -- IVA en Bs = total de la linea en Bs - base en Bs (= base x alicuota): asi base + IVA cuadra
           -- con el total, sin el redondeo de pasar el IVA en divisa por la tasa.
           nvl(d.total_bs - d.subtotal_bs, nvl(d.monto_impuesto, 0) * nvl(d.tasa_cambio_aplicada, co.tipo_cambio)) as iva_bs
      from compras_det d
      join compras co on co.id_compra = d.id_compra
      left join impuestos i on i.id_impuesto = d.id_impuesto
), tot as (
    select id_compra,
           sum(case when es_igtf = 'N' and pct = 0 then base_bs else 0 end) as sin_credito,
           sum(case when es_igtf = 'N' and pct > 0 then base_bs else 0 end) as base_imponible,
           sum(case when es_igtf = 'N' and pct > 0 then iva_bs else 0 end) as iva,
           max(case when es_igtf = 'N' and pct > 0 then pct end) as alicuota,
           sum(case when es_igtf = 'N' and pct = 16 then base_bs else 0 end) as base_general,
           sum(case when es_igtf = 'N' and pct = 16 then iva_bs else 0 end) as iva_general,
           sum(case when es_igtf = 'N' and pct > 0 and pct < 16 then base_bs else 0 end) as base_reducida,
           sum(case when es_igtf = 'N' and pct > 0 and pct < 16 then iva_bs else 0 end) as iva_reducida,
           sum(case when es_igtf = 'N' and pct > 16 then base_bs else 0 end) as base_adicional,
           sum(case when es_igtf = 'N' and pct > 16 then iva_bs else 0 end) as iva_adicional,
           sum(case when es_igtf = 'S' then iva_bs else 0 end) as igtf_lineas,
           sum(iva_bs) as iva_todo
      from lin
     group by id_compra
)
select co.id_empresa,
       co.id_compra as id_doc,
       co.fecha_emision,
       co.tipo_documento,
       co.folio_factura as folio,
       p.rif,
       p.razon_social,
       case when nvl(p.cod_pais, 'VE') = 'VE'
            then case when p.tipo_persona = 'N' then 'PNR' else 'PJD' end
            else case when p.tipo_persona = 'N' then 'PNNR' else 'PJND' end end as tipo_proveedor,
       (select max(r.numero_comprobante) from retenciones r
         where r.id_compra = co.id_compra and r.tipo = 'IVA' and r.estado not like 'ANULAD%') as comprobante,
       co.nro_control,
       case when co.tipo_documento = 'FAC' then co.folio_factura end as nro_factura,
       case when co.tipo_documento = 'ND' then co.folio_factura end as nro_nd,
       case when co.tipo_documento = 'NC' then co.folio_factura end as nro_nc,
       case when co.estado = 'ANULADA' then '03-anu' else '01-reg' end as transaccion,
       og.folio_factura as afectada,
       round(s.sg * (nvl(t.sin_credito, 0) + nvl(t.base_imponible, 0) + nvl(t.iva, 0)), 2) as total_con_iva,
       round(s.sg * nvl(t.sin_credito, 0), 2) as sin_credito,
       round(s.sg * nvl(t.base_imponible, 0), 2) as base_imponible,
       t.alicuota,
       round(s.sg * nvl(t.iva, 0), 2) as iva,
       round(s.sg * nvl(t.base_general, 0), 2) as base_general,
       round(s.sg * nvl(t.iva_general, 0), 2) as iva_general,
       round(s.sg * nvl(t.base_reducida, 0), 2) as base_reducida,
       round(s.sg * nvl(t.iva_reducida, 0), 2) as iva_reducida,
       round(s.sg * nvl(t.base_adicional, 0), 2) as base_adicional,
       round(s.sg * nvl(t.iva_adicional, 0), 2) as iva_adicional,
       round(s.sg * case when co.tipo_documento = 'FAC' then nvl(co.retencion_iva_bs, 0)
                         else round(nvl(t.iva_todo, 0) * nvl(og.porcentaje_retencion, 0) / 100, 2) end, 2)
           as iva_retenido,
       round(s.sg * (nvl(co.igtf_bs, 0) + nvl(t.igtf_lineas, 0)), 2) as igtf_pagado,
       co.estado
  from compras co
  join proveedores p on p.id_proveedor = co.id_proveedor
  left join compras og on og.id_compra = co.id_compra_origen
  left join tot t on t.id_compra = co.id_compra
  cross join lateral (
      select case when co.estado = 'ANULADA' then 0 else 1 end
             * case when co.tipo_documento = 'NC' then -1 else 1 end as sg
        from dual) s
 where co.estado <> 'BORRADOR'
/
