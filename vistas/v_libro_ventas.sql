-- =============================================================================
-- vistas/v_libro_ventas.sql
--
-- Libro de ventas de Venezuela con el formato del SENIAT (2026-12-01, pedido del dueño con un libro
-- de Profit de ejemplo). Una fila por documento (factura, nota de débito, nota de crédito), en Bs.
-- La consumen la pantalla del libro (18), el Excel y el PDF (fn_libro_seniat) y las verificaciones:
-- una sola fuente para las reglas del libro.
--
-- Reglas:
--   - Un borrador (PENDIENTE) no va al libro: nunca se emitio. Una factura anulada si (03-anu, en 0),
--     salvo un borrador anulado sin N de control (el control se asigna al procesar, 2026-12-01).
--   - Notas de crédito en negativo; un documento ANULADO sale con importes en 0 y transacción 03-anu.
--   - Las líneas de IGTF no son venta: no entran en el total, la base ni las no gravadas; van en
--     IGTF_PERCIBIDO, junto con el IGTF cobrado en los COBROS de la factura (2026-12-01: desde V14 el
--     IGTF se cobra en las formas de cobro, no en la factura). Si un cobro abona varias facturas, su
--     IGTF se reparte en proporcion a lo abonado a cada una.
--   - TOTAL_CON_IVA = no gravadas + base + IVA (sin IGTF), como la columna «Total de ventas incluye
--     IVA» del SENIAT.
--   - CONTRIBUYENTE viene de la ficha del cliente (clientes.contribuyente_iva): parte las columnas en
--     «Contribuyente» y «No contribuyente».
--   - La alícuota se clasifica como en el resumen del SENIAT: general (16), reducida (menos de 16) y
--     general + adicional (más de 16).
--
-- No filtra empresa ni período: lo hace quien la consulta (id_empresa y fecha_emision).
-- =============================================================================

create or replace view v_libro_ventas as
with lin as (
    select d.id_factura,
           nvl(d.porcentaje_impuesto, 0) as pct,
           case when i.cod_impuesto = 'IGTF' then 'S' else 'N' end as es_igtf,
           nvl(d.subtotal_bs, 0) as base_bs,
           -- IVA en Bs = total de la linea en Bs - base en Bs (= base x alicuota): asi base + IVA cuadra
           -- con el total, sin el redondeo de pasar el IVA en divisa por la tasa.
           nvl(d.total_bs - d.subtotal_bs, nvl(d.monto_impuesto, 0) * nvl(d.tasa_cambio_aplicada, f.tipo_cambio)) as iva_bs
      from facturas_det d
      join facturas f on f.id_factura = d.id_factura
      left join impuestos i on i.id_impuesto = d.id_impuesto
), igc as (
    -- IGTF de los cobros activos, repartido entre sus facturas por lo abonado en Bs
    select r.id_factura,
           sum(g.igtf * r.monto_bs / nullif(t.abonado, 0)) as igtf
      from recibos r
      join (select id_cobro, sum(igtf_bs) as igtf from cobros_formas
             where estado = 'ACTIVO' group by id_cobro) g on g.id_cobro = r.id_cobro
      join (select id_cobro, sum(monto_bs) as abonado from recibos
             where estado = 'ACTIVO' group by id_cobro) t on t.id_cobro = r.id_cobro
     where r.estado = 'ACTIVO'
     group by r.id_factura
), tot as (
    select id_factura,
           sum(case when es_igtf = 'N' and pct = 0 then base_bs else 0 end) as no_gravadas,
           sum(case when es_igtf = 'N' and pct > 0 then base_bs else 0 end) as base_imponible,
           sum(case when es_igtf = 'N' and pct > 0 then iva_bs else 0 end) as iva,
           max(case when es_igtf = 'N' and pct > 0 then pct end) as alicuota,
           sum(case when es_igtf = 'N' and pct = 16 then base_bs else 0 end) as base_general,
           sum(case when es_igtf = 'N' and pct = 16 then iva_bs else 0 end) as iva_general,
           sum(case when es_igtf = 'N' and pct > 0 and pct < 16 then base_bs else 0 end) as base_reducida,
           sum(case when es_igtf = 'N' and pct > 0 and pct < 16 then iva_bs else 0 end) as iva_reducida,
           sum(case when es_igtf = 'N' and pct > 16 then base_bs else 0 end) as base_adicional,
           sum(case when es_igtf = 'N' and pct > 16 then iva_bs else 0 end) as iva_adicional,
           sum(case when es_igtf = 'S' then iva_bs else 0 end) as igtf
      from lin
     group by id_factura
)
select f.id_empresa,
       f.id_factura as id_doc,
       f.fecha_emision,
       f.tipo_documento,
       f.folio_factura as folio,
       c.rif,
       c.razon_social,
       nvl(c.contribuyente_iva, 'S') as contribuyente,
       f.nro_control,
       f.nro_comprobante_retencion as comprobante,
       case when f.tipo_documento = 'FAC' then f.folio_factura end as nro_factura,
       case when f.tipo_documento = 'ND' then f.folio_factura end as nro_nd,
       case when f.tipo_documento = 'NC' then f.folio_factura end as nro_nc,
       case when f.estado = 'ANULADA' then '03-anu' else '01-reg' end as transaccion,
       (select o.folio_factura from facturas o where o.id_factura = f.id_factura_origen) as afectada,
       round(s.sg * (nvl(t.no_gravadas, 0) + nvl(t.base_imponible, 0) + nvl(t.iva, 0)), 2) as total_con_iva,
       round(s.sg * nvl(t.no_gravadas, 0), 2) as no_gravadas,
       round(s.sg * nvl(t.base_imponible, 0), 2) as base_imponible,
       t.alicuota,
       round(s.sg * nvl(t.iva, 0), 2) as iva,
       round(s.sg * nvl(t.base_general, 0), 2) as base_general,
       round(s.sg * nvl(t.iva_general, 0), 2) as iva_general,
       round(s.sg * nvl(t.base_reducida, 0), 2) as base_reducida,
       round(s.sg * nvl(t.iva_reducida, 0), 2) as iva_reducida,
       round(s.sg * nvl(t.base_adicional, 0), 2) as base_adicional,
       round(s.sg * nvl(t.iva_adicional, 0), 2) as iva_adicional,
       round(s.sg * (nvl(t.igtf, 0) + nvl(ig.igtf, 0)), 2) as igtf_percibido,
       round(s.sg * nvl(f.retencion_iva_bs, 0), 2) as iva_retenido,
       f.estado
  from facturas f
  join clientes c on c.id_cliente = f.id_cliente
  left join tot t on t.id_factura = f.id_factura
  left join igc ig on ig.id_factura = f.id_factura
  cross join lateral (
      select case when f.estado = 'ANULADA' then 0 else 1 end
             * case when f.tipo_documento = 'NC' then -1 else 1 end as sg
        from dual) s
 where f.estado <> 'PENDIENTE'
   -- un borrador anulado sin N de control nunca se emitio (desde el 2026-12-01 el control se asigna
   -- al procesar): no va al libro. Solo si la empresa numera con rango; sin rango nadie tiene control.
   and not (f.estado = 'ANULADA' and f.nro_control is null
            and exists (select 1 from empresa_fiscal ef
                         where ef.id_empresa = f.id_empresa and ef.control_desde is not null))
/
