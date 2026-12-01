-- =============================================================================
-- 20261201_libro_seniat.sql
--
-- Libro de compras y libro de ventas con el formato del SENIAT (2026-12-01): ficha del cliente con
-- «Contribuyente de IVA» (parte el libro de ventas), vistas V_LIBRO_VENTAS y V_LIBRO_COMPRAS (una
-- fila por documento) y fn_libro_seniat (Excel y PDF con el resumen al pie), a la que deriva
-- fn_libro_excel para Venezuela. La pagina 18 y la ficha del cliente (21) van en el export.
-- Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261201_libro_seniat.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

-- Contribuyente de IVA: por defecto si; una persona natural que no es agente de retencion arranca
-- como no contribuyente (consumidor final). El dueno lo corrige en la ficha del cliente.
declare
    v_n number;
begin
    select count(*) into v_n from all_tab_columns
     where owner = 'WKSP_SYPEXWS' and table_name = 'CLIENTES' and column_name = 'CONTRIBUYENTE_IVA';
    if v_n = 0 then
        execute immediate 'alter table clientes add (contribuyente_iva char(1) default ''S'' not null)';
        execute immediate 'alter table clientes add constraint ck_clientes_contribuyente '
                       || 'check (contribuyente_iva in (''S'', ''N''))';
        execute immediate 'update clientes set contribuyente_iva = ''N'''
                       || ' where tipo_persona = ''N'' and nvl(es_agente_retencion, ''N'') = ''N''';
        commit;
    end if;
end;
/

-- ==== objetos ====

-- vistas/v_libro_ventas.sql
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

-- vistas/v_libro_compras.sql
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

-- funciones/fn_libro_seniat.sql
create or replace function fn_libro_seniat (
    p_libro      in varchar2,                 -- 'VENTAS' | 'COMPRAS' | 'TODOS'
    p_mes        in number,
    p_anio       in number,
    p_id_empresa in number,
    p_periodo    in varchar2 default 'MES',   -- 'MES' | 'Q1' | 'Q2'
    p_imprimir   in varchar2 default 'N',     -- 'S' = version para imprimir / PDF
    p_parte      in varchar2 default 'TODO'   -- 'TODO' | 'RESUMEN'
) return clob is
    v_html    clob;
    v_libro   varchar2(10) := upper(nvl(p_libro, 'VENTAS'));
    v_imp     boolean := upper(nvl(p_imprimir, 'N')) = 'S';
    v_solo    boolean := upper(nvl(p_parte, 'TODO')) = 'RESUMEN';
    v_desde   date := fn_periodo_desde(p_mes, p_anio, p_periodo);
    v_hasta   date := fn_periodo_hasta(p_mes, p_anio, p_periodo);
    v_empresa varchar2(200);
    v_rif     varchar2(40);
    v_logo    clob;
    v_n       number;

    procedure w(p_txt in varchar2) is
    begin
        v_html := v_html || p_txt;
    end;

    function tx(p_v in varchar2) return varchar2 is
    begin
        return '<td class="txt">' || sys.htf.escape_sc(nvl(p_v, ' ')) || '</td>';
    end;

    function nu(p_v in number, p_clase in varchar2 default 'num') return varchar2 is
    begin
        if p_v is null then
            return '<td class="' || p_clase || '"></td>';
        end if;
        return '<td class="' || p_clase || '">'
            || case when v_imp then to_char(p_v, 'FM999G999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''')
                    else to_char(p_v, 'FM999999999999999990.00', 'NLS_NUMERIC_CHARACTERS=''.,''') end
            || '</td>';
    end;

    -- grupo de cuatro columnas (no gravadas, base, % alicuota, IVA); vacio si no aplica
    function grupo(p_aplica boolean, p_ng number, p_base number, p_pct number, p_iva number) return varchar2 is
    begin
        if not p_aplica then
            return nu(0) || nu(0) || '<td class="num"></td>' || nu(0);
        end if;
        return nu(p_ng) || nu(p_base)
            || case when nvl(p_base, 0) <> 0 then nu(p_pct) else '<td class="num"></td>' end
            || nu(p_iva);
    end;

    function cab(p_txt in varchar2, p_filas in number default 2) return varchar2 is
    begin
        return '<th rowspan="' || p_filas || '">' || p_txt || '</th>';
    end;

    function fila_res(p_txt varchar2, p_base number, p_iva number, p_ret number,
                      p_clase varchar2 default null) return varchar2 is
    begin
        return '<tr' || case when p_clase is not null then ' class="' || p_clase || '"' end || '>'
            || '<td class="txt">' || p_txt || '</td>' || nu(p_base) || nu(p_iva) || nu(p_ret) || '</tr>';
    end;

    -- ------------------------------------------------------------------ ventas
    procedure resumen_ventas is
        r_ng number; r_bg number; r_ig number; r_rg number; r_ba number; r_ia number; r_ra number;
        r_br number; r_ir number; r_rr number; r_igtf number; r_igc number;
    begin
        select nvl(sum(no_gravadas), 0),
               nvl(sum(base_general), 0), nvl(sum(iva_general), 0),
               nvl(sum(case when alicuota = 16 then iva_retenido else 0 end), 0),
               nvl(sum(base_adicional), 0), nvl(sum(iva_adicional), 0),
               nvl(sum(case when alicuota > 16 then iva_retenido else 0 end), 0),
               nvl(sum(base_reducida), 0), nvl(sum(iva_reducida), 0),
               nvl(sum(case when alicuota < 16 then iva_retenido else 0 end), 0),
               nvl(sum(igtf_percibido), 0)
          into r_ng, r_bg, r_ig, r_rg, r_ba, r_ia, r_ra, r_br, r_ir, r_rr, r_igtf
          from v_libro_ventas
         where id_empresa = p_id_empresa and fecha_emision >= v_desde and fecha_emision < v_hasta;
        w('<table class="res"><thead><tr><th>Resumen del libro de ventas</th><th>Base imponible</th>'
          || '<th>D&eacute;bito fiscal</th><th>IVA retenido por el comprador</th></tr></thead><tbody>');
        w(fila_res('Total ventas internas no gravadas', r_ng, 0, 0));
        w(fila_res('Total ventas de exportaci&oacute;n', 0, 0, 0));
        w(fila_res('Total ventas internas afectadas s&oacute;lo al&iacute;cuota general (16%)', r_bg, r_ig, r_rg));
        w(fila_res('Total ventas internas afectadas en al&iacute;cuota general + adicional', r_ba, r_ia, r_ra));
        w(fila_res('Total ventas internas afectadas en al&iacute;cuota reducida', r_br, r_ir, r_rr));
        w(fila_res('Totales', r_ng + r_bg + r_ba + r_br, r_ig + r_ia + r_ir, r_rg + r_ra + r_rr, 'tot'));
        w('</tbody></table>');
        w('<table class="res"><thead><tr><th>Ventas por cuenta de terceros</th><th>Base imponible</th>'
          || '<th>D&eacute;bito fiscal</th><th>IVA retenido por el comprador</th></tr></thead><tbody>');
        w(fila_res('Totales', 0, 0, 0, 'tot'));
        w('</tbody></table>');
        -- El IGTF se declara por la FECHA DEL COBRO (por quincena): es el mismo numero del bloque
        -- «IGTF percibido del periodo» de la pantalla. El de las facturas del libro puede ser otro
        -- (una factura de este mes cobrada el mes que viene, o al reves).
        select nvl(sum(f.igtf_bs), 0) into r_igc
          from cobros_formas f join cobros c on c.id_cobro = f.id_cobro
         where f.estado = 'ACTIVO' and c.id_empresa = p_id_empresa
           and c.fecha_cobro >= v_desde and c.fecha_cobro < v_hasta;
        w('<table class="res"><tbody>'
          || fila_res('IGTF percibido de las facturas del libro (columna IGTF percibido)', null, r_igtf, null)
          || fila_res('IGTF percibido en los cobros del per&iacute;odo (se declara por quincena)', null, r_igc, null, 'tot')
          || '</tbody></table>');
    end;

    procedure libro_ventas is
        v_i number := 0;
        s_tot number := 0; s_cng number := 0; s_cb number := 0; s_ci number := 0;
        s_nng number := 0; s_nb number := 0; s_ni number := 0; s_igtf number := 0; s_ret number := 0;
        v_c boolean;
    begin
        w('<div class="libro">LIBRO DE VENTAS (Desde ' || to_char(v_desde, 'DD/MM/YYYY')
          || ' Hasta ' || to_char(v_hasta - 1, 'DD/MM/YYYY') || ')</div>');
        w('<table class="lib"><thead><tr>'
          || cab('N&ordm;') || cab('Fecha') || cab('RIF') || cab('Nombre o raz&oacute;n social')
          || cab('N&ordm; de control') || cab('N&ordm; de comprobante') || cab('N&ordm; de factura')
          || cab('N&ordm; nota de d&eacute;bito') || cab('N&ordm; nota de cr&eacute;dito')
          || cab('Tipo de transacci&oacute;n') || cab('N&ordm; de factura afectada')
          || cab('Total de ventas incluye IVA')
          || '<th colspan="4">Ventas por cuenta de terceros</th>'
          || '<th colspan="4">Contribuyente</th>'
          || '<th colspan="4">No contribuyente</th>'
          || cab('IGTF percibido') || cab('IVA retenido') || '</tr><tr>');
        for k in 1 .. 3 loop
            w('<th>Ventas internas no gravadas</th><th>Base imponible</th><th>% Al&iacute;c.</th><th>Impuesto IVA</th>');
        end loop;
        w('</tr></thead><tbody>');
        for r in (select * from v_libro_ventas
                   where id_empresa = p_id_empresa and fecha_emision >= v_desde and fecha_emision < v_hasta
                   order by fecha_emision, folio) loop
            v_i := v_i + 1;
            v_c := r.contribuyente = 'S';
            w('<tr><td class="ent">' || v_i || '</td>'
              || '<td class="fec">' || to_char(r.fecha_emision, 'DD/MM/YYYY') || '</td>'
              || tx(fn_formato_rif(r.rif)) || tx(r.razon_social) || tx(r.nro_control) || tx(r.comprobante)
              || tx(r.nro_factura) || tx(r.nro_nd) || tx(r.nro_nc) || tx(r.transaccion) || tx(r.afectada)
              || nu(r.total_con_iva)
              || grupo(false, 0, 0, null, 0)
              || grupo(v_c, r.no_gravadas, r.base_imponible, r.alicuota, r.iva)
              || grupo(not v_c, r.no_gravadas, r.base_imponible, r.alicuota, r.iva)
              || nu(r.igtf_percibido) || nu(r.iva_retenido) || '</tr>');
            s_tot := s_tot + r.total_con_iva;
            if v_c then
                s_cng := s_cng + r.no_gravadas; s_cb := s_cb + r.base_imponible; s_ci := s_ci + r.iva;
            else
                s_nng := s_nng + r.no_gravadas; s_nb := s_nb + r.base_imponible; s_ni := s_ni + r.iva;
            end if;
            s_igtf := s_igtf + r.igtf_percibido;
            s_ret := s_ret + r.iva_retenido;
        end loop;
        if v_i = 0 then
            w('<tr><td class="txt" colspan="26">No hay documentos de venta en el per&iacute;odo.</td></tr>');
        end if;
        w('</tbody><tfoot><tr class="tot"><td class="txt" colspan="11">TOTALES</td>' || nu(s_tot)
          || nu(0) || nu(0) || '<td></td>' || nu(0)
          || nu(s_cng) || nu(s_cb) || '<td></td>' || nu(s_ci)
          || nu(s_nng) || nu(s_nb) || '<td></td>' || nu(s_ni)
          || nu(s_igtf) || nu(s_ret) || '</tr></tfoot></table>');
        resumen_ventas;
    end;

    -- ----------------------------------------------------------------- compras
    procedure resumen_compras is
        r_sc number; r_bg number; r_ig number; r_rg number; r_ba number; r_ia number; r_ra number;
        r_br number; r_ir number; r_rr number; r_igtf number;
    begin
        select nvl(sum(sin_credito), 0),
               nvl(sum(base_general), 0), nvl(sum(iva_general), 0),
               nvl(sum(case when alicuota = 16 then iva_retenido else 0 end), 0),
               nvl(sum(base_adicional), 0), nvl(sum(iva_adicional), 0),
               nvl(sum(case when alicuota > 16 then iva_retenido else 0 end), 0),
               nvl(sum(base_reducida), 0), nvl(sum(iva_reducida), 0),
               nvl(sum(case when alicuota < 16 then iva_retenido else 0 end), 0),
               nvl(sum(igtf_pagado), 0)
          into r_sc, r_bg, r_ig, r_rg, r_ba, r_ia, r_ra, r_br, r_ir, r_rr, r_igtf
          from v_libro_compras
         where id_empresa = p_id_empresa and fecha_emision >= v_desde and fecha_emision < v_hasta;
        w('<table class="res"><thead><tr><th>Resumen del libro de compras</th><th>Base imponible</th>'
          || '<th>Cr&eacute;dito fiscal</th><th>IVA retenido al vendedor</th></tr></thead><tbody>');
        w(fila_res('Total compras exentas y/o sin derecho a cr&eacute;dito fiscal', r_sc, 0, 0));
        w(fila_res('&Sigma; compras de importaci&oacute;n afectadas s&oacute;lo al&iacute;cuota general', 0, 0, 0));
        w(fila_res('&Sigma; compras de importaci&oacute;n afectadas en al&iacute;cuota general + adicional', 0, 0, 0));
        w(fila_res('&Sigma; compras de importaci&oacute;n afectadas en al&iacute;cuota reducida', 0, 0, 0));
        w(fila_res('&Sigma; compras internas afectadas s&oacute;lo al&iacute;cuota general (16%)', r_bg, r_ig, r_rg));
        w(fila_res('&Sigma; compras internas afectadas en al&iacute;cuota general + adicional', r_ba, r_ia, r_ra));
        w(fila_res('&Sigma; compras internas afectadas en al&iacute;cuota reducida', r_br, r_ir, r_rr));
        w(fila_res('Totales', r_sc + r_bg + r_ba + r_br, r_ig + r_ia + r_ir, r_rg + r_ra + r_rr, 'tot'));
        w('</tbody></table>');
        w('<table class="res"><tbody>'
          || fila_res('IGTF pagado en las compras del per&iacute;odo', null, r_igtf, null, 'tot')
          || '</tbody></table>');
    end;

    procedure libro_compras is
        v_i number := 0;
        s_tot number := 0; s_sc number := 0; s_b number := 0; s_iv number := 0; s_ret number := 0;
        s_igtf number := 0;
    begin
        w('<div class="libro">LIBRO DE COMPRAS (Desde ' || to_char(v_desde, 'DD/MM/YYYY')
          || ' Hasta ' || to_char(v_hasta - 1, 'DD/MM/YYYY') || ')</div>');
        w('<table class="lib"><thead><tr>'
          || cab('N&ordm;') || cab('Fecha') || cab('RIF') || cab('Nombre o raz&oacute;n social')
          || cab('Tipo de prov.') || cab('N&ordm; de comprobante') || cab('N&ordm; planilla de importaci&oacute;n')
          || cab('N&ordm; de factura') || cab('N&ordm; de control')
          || cab('N&ordm; nota de d&eacute;bito') || cab('N&ordm; nota de cr&eacute;dito')
          || cab('Tipo de transacci&oacute;n') || cab('N&ordm; de factura afectada')
          || cab('Total compras incluye IVA') || cab('Compras sin derecho a cr&eacute;dito IVA')
          || '<th colspan="3">Importaciones</th><th colspan="3">Compras internas</th>'
          || cab('IVA retenido') || cab('IGTF pagado') || '</tr><tr>'
          || '<th>Base imponible</th><th>% Al&iacute;c.</th><th>Impuesto IVA</th>'
          || '<th>Base imponible</th><th>% Al&iacute;c.</th><th>Impuesto IVA</th>'
          || '</tr></thead><tbody>');
        for r in (select * from v_libro_compras
                   where id_empresa = p_id_empresa and fecha_emision >= v_desde and fecha_emision < v_hasta
                   order by fecha_emision, folio) loop
            v_i := v_i + 1;
            w('<tr><td class="ent">' || v_i || '</td>'
              || '<td class="fec">' || to_char(r.fecha_emision, 'DD/MM/YYYY') || '</td>'
              || tx(fn_formato_rif(r.rif)) || tx(r.razon_social) || tx(r.tipo_proveedor) || tx(r.comprobante)
              || tx(null) || tx(r.nro_factura) || tx(r.nro_control) || tx(r.nro_nd) || tx(r.nro_nc)
              || tx(r.transaccion) || tx(r.afectada)
              || nu(r.total_con_iva) || nu(r.sin_credito)
              || nu(0) || '<td class="num"></td>' || nu(0)
              || nu(r.base_imponible)
              || case when r.base_imponible <> 0 then nu(r.alicuota) else '<td class="num"></td>' end
              || nu(r.iva) || nu(r.iva_retenido) || nu(r.igtf_pagado) || '</tr>');
            s_tot := s_tot + r.total_con_iva; s_sc := s_sc + r.sin_credito;
            s_b := s_b + r.base_imponible; s_iv := s_iv + r.iva;
            s_ret := s_ret + r.iva_retenido; s_igtf := s_igtf + r.igtf_pagado;
        end loop;
        if v_i = 0 then
            w('<tr><td class="txt" colspan="23">No hay documentos de compra en el per&iacute;odo.</td></tr>');
        end if;
        w('</tbody><tfoot><tr class="tot"><td class="txt" colspan="13">TOTALES</td>'
          || nu(s_tot) || nu(s_sc) || nu(0) || '<td></td>' || nu(0)
          || nu(s_b) || '<td></td>' || nu(s_iv) || nu(s_ret) || nu(s_igtf) || '</tr></tfoot></table>');
        resumen_compras;
    end;
    -- Aviso: un borrador (PENDIENTE) no va al libro, pero ya consumio su N de control (se asigna al
    -- guardar). Si queda asi al declarar, la numeracion de control tendria un hueco: hay que
    -- procesarlo o anularlo (anulado si sale en el libro, 03-anu, con su control).
    procedure aviso_borradores is
        v_lista varchar2(2000);
        v_cant  number;
    begin
        select count(*),
               substrb(listagg(folio_factura || ' (control ' || nro_control || ')', ', ')
                       within group (order by nro_control), 1, 1500)
          into v_cant, v_lista
          from facturas
         where id_empresa = p_id_empresa and estado = 'PENDIENTE' and nro_control is not null
           and fecha_emision >= v_desde and fecha_emision < v_hasta;
        if v_cant > 0 then
            w('<p class="aviso"><b>Atenci&oacute;n:</b> ' || v_cant
              || case when v_cant = 1 then ' borrador de venta tiene' else ' borradores de venta tienen' end
              || ' N&ordm; de control y no ' || case when v_cant = 1 then 'est&aacute;' else 'est&aacute;n' end
              || ' en el libro: ' || sys.htf.escape_sc(v_lista)
              || '. Proc&eacute;salos o an&uacute;lalos antes de declarar, para que la numeraci&oacute;n de'
              || ' control no tenga huecos.</p>');
        end if;
    end;
begin
    -- La empresa y el periodo se validan aqui: un id de otra empresa o de otro pais no imprime nada.
    begin
        select e.nombre_empresa, fn_formato_rif(e.rfc) into v_empresa, v_rif
          from empresas e where e.id_empresa = p_id_empresa and nvl(e.cod_pais, 'VE') = 'VE';
    exception
        when no_data_found then
            return null;
    end;

    if v_solo then
        if v_libro in ('VENTAS', 'TODOS') then
            aviso_borradores;
            resumen_ventas;
        end if;
        if v_libro in ('COMPRAS', 'TODOS') then
            resumen_compras;
        end if;
        return v_html;
    end if;

    w('<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">'
      || '<title>' || case v_libro when 'COMPRAS' then 'Libro de compras' when 'VENTAS' then 'Libro de ventas'
                                   else 'Libro de compras y ventas' end || '</title>'
      || '<style>'
      || 'table { border-collapse: collapse; font-family: Arial, sans-serif; font-size: 10px; margin-bottom: 12px; }'
      || 'td, th { border: 1px solid #b8c4cc; padding: 3px 5px; vertical-align: middle; }'
      || 'th { background: #0076ce; color: #fff; font-weight: bold; text-align: center; }'
      || '.titulo { font-size: 15px; font-weight: bold; } .sub { font-size: 11px; color: #334155; margin: 2px 0; }'
      || '.libro { font-size: 13px; font-weight: bold; margin: 10px 0 6px 0; }'
      || '.num { mso-number-format:"#\,##0\.00"; text-align: right; white-space: nowrap; }'
      || '.ent { mso-number-format:"0"; text-align: right; }'
      || '.txt { mso-number-format:"\@"; }'
      || '.fec { mso-number-format:"dd\/mm\/yyyy"; white-space: nowrap; }'
      || '.tot td { background: #eaf3f6; font-weight: bold; }'
      || '.res th:first-child, .res td:first-child { text-align: left; min-width: 360px; }'
      || '.aviso { font-size: 11px; color: #92400e; background: #fef3c7; padding: 4px 8px; margin: 4px 0; }'
      || case when v_imp then
             '@page { size: A4 landscape; margin: 6mm; } body { margin: 0; }'
             || 'thead { display: table-header-group; } tr { page-break-inside: avoid; }'
             || 'th { -webkit-print-color-adjust: exact; print-color-adjust: exact; }'
             || 'table { font-size: 7.5px; } td, th { padding: 2px 3px; }'
         end
      || '</style>'
      || case when v_imp then
             '<script>window.addEventListener("load", function () {'
             || '  window.addEventListener("afterprint", function () { window.history.back(); });'
             || '  window.print();});</script>'
         end
      || '</head><body>');

    -- Membrete: el logo solo en la version para imprimir (en el Excel un data URI no es fiable).
    if v_imp then
        v_logo := pkg_empresa_logo.fn_logo_img(p_id_empresa, 'max-height:56px;max-width:200px;display:block;');
    end if;
    if v_logo is not null then
        w('<table style="border:none;margin:0 0 4px 0"><tr><td style="border:none;padding:0 12px 0 0">');
        v_html := v_html || v_logo;
        w('</td><td style="border:none;padding:0">');
    end if;
    w('<div class="titulo">' || sys.htf.escape_sc(v_empresa) || '</div>'
      || '<div class="sub">RIF: ' || sys.htf.escape_sc(v_rif)
      || case upper(nvl(p_periodo, 'MES'))
             when 'Q1' then ' &nbsp; 1ra quincena' when 'Q2' then ' &nbsp; 2da quincena' else '' end
      || ' &nbsp; Emitido el ' || to_char(sysdate, 'DD/MM/YYYY HH24:MI') || '</div>');
    if v_logo is not null then
        w('</td></tr></table>');
    end if;

    if v_libro in ('VENTAS', 'TODOS') then
        aviso_borradores;
        libro_ventas;
    end if;
    if v_libro in ('COMPRAS', 'TODOS') then
        libro_compras;
    end if;
    w('</body></html>');
    return v_html;
end fn_libro_seniat;
/

-- funciones/fn_libro_excel.sql
create or replace function fn_libro_excel (
    p_libro      in varchar2,     -- 'VENTAS' | 'COMPRAS' | 'TODOS'
    p_mes        in number,
    p_anio       in number,
    p_id_empresa in number,
    p_periodo    in varchar2 default 'MES',   -- 'MES' | 'Q1' | 'Q2'
    p_imprimir   in varchar2 default 'N'      -- 'S' = versión para imprimir/PDF
) return clob is
    type t_suma is table of number index by binary_integer;

    v_region  number;
    v_sql     clob;
    v_html    clob;
    v_c       integer;
    v_ncols   number;
    v_dummy   number;
    v_desc    dbms_sql.desc_tab;
    v_vc      varchar2(4000);
    v_txt     varchar2(4000);
    v_num     number;
    v_empresa varchar2(200);
    v_rif     varchar2(40);
    v_pais    varchar2(2);
    v_cab     clob;
    v_logo    clob;
    v_filas   number := 0;
    v_hay     number;
    v_mes_tx  varchar2(20);
    v_sumas   t_suma;
    v_primera boolean := true;
begin
    -- 1. La consulta guardada del informe. El libro que se imprime depende del
    -- PAIS de la empresa (Venezuela o Mexico), no del filtro de tipo: son dos
    -- regiones distintas, con columnas fiscales distintas.
    select e.nombre_empresa, fn_formato_rif(e.rfc), nvl(e.cod_pais, 'VE')
      into v_empresa, v_rif, v_pais
      from empresas e
     where e.id_empresa = p_id_empresa;

    -- 2026-12-01: Venezuela usa el formato del SENIAT (libros de ventas y de compras separados, con
    -- contribuyente / no contribuyente y el resumen al pie): lo arma fn_libro_seniat desde las vistas
    -- V_LIBRO_VENTAS y V_LIBRO_COMPRAS. Lo de abajo queda para Mexico.
    if v_pais <> 'MX' then
        return fn_libro_seniat(p_libro, p_mes, p_anio, p_id_empresa, p_periodo, p_imprimir);
    end if;

    if v_pais = 'MX' then
        v_region := 43000000000000740;   -- Libro de Mexico
    else
        v_region := 43000000000000710;   -- Libro de Venezuela
    end if;

    select region_source into v_sql
      from apex_application_page_regions
     where application_id = 100 and region_id = v_region;

    v_sql := replace(v_sql, ':F_EMPRESA_ACTIVA', to_char(p_id_empresa));
    v_sql := replace(v_sql, ':P18_ID_EMPRESA', to_char(p_id_empresa));
    v_sql := replace(v_sql, ':P18_LIBRO', '''' || upper(nvl(p_libro, 'TODOS')) || '''');
    v_sql := replace(v_sql, ':P18_MES', to_char(p_mes));
    v_sql := replace(v_sql, ':P18_ANIO', to_char(p_anio));
    v_sql := replace(v_sql, ':P18_PERIODO', '''' || upper(nvl(p_periodo, 'MES')) || '''');
    v_sql := replace(v_sql, ':APP_USER', '''');

    -- 2. Membrete (la empresa ya se leyo arriba, para elegir el libro)
    v_mes_tx := lpad(to_char(p_mes), 2, '0') || '/' || to_char(p_anio);

    v_cab := '<div class="titulo">' || sys.htf.escape_sc(v_empresa) || '</div>'
          || '<div class="sub">'
          || case when v_pais = 'MX' then 'RFC: ' else 'RIF: ' end
          || sys.htf.escape_sc(v_rif)
          || ' &nbsp;&nbsp; Libro de compras y ventas - ' || v_mes_tx
          || case upper(nvl(p_periodo, 'MES'))
                 when 'Q1' then ' (1ra quincena: 1 al 15)'
                 when 'Q2' then ' (2da quincena: 16 al final)'
                 else ' (mes completo)'
             end
          || ' &nbsp;&nbsp; Documentos: '
          || case upper(nvl(p_libro, 'TODOS'))
                 when 'VENTAS'  then 'ventas'
                 when 'COMPRAS' then 'compras'
                 else 'compras y ventas'
             end
          || '</div>';

    -- EL LOGO SOLO EN LA VERSION IMPRIMIBLE (2026-11-21), al lado del nombre, el
    -- RIF y el periodo. En el Excel (p_imprimir='N') NO se pone a proposito: un
    -- <img> con data URI dentro del HTML que abre Excel no es fiable y romperia
    -- el archivo que el cliente ya usa a diario. Esa asimetria es deliberada.
    if upper(nvl(p_imprimir, 'N')) = 'S' then
        v_logo := pkg_empresa_logo.fn_logo_img(
            p_id_empresa,
            'max-height:64px;max-width:220px;display:block;');
        if v_logo is not null then
            v_cab := '<table style="border:none;margin:0 0 6px 0"><tr>'
                  || '<td style="border:none;padding:0 12px 0 0;vertical-align:middle">'
                  || v_logo || '</td>'
                  || '<td style="border:none;padding:0;vertical-align:middle">'
                  || v_cab || '</td></tr></table>';
        end if;
    end if;

    v_html := '<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">'
           || '<style>'
           || 'table { border-collapse: collapse; font-family: Arial, sans-serif; font-size: 11px; }'
           || 'td, th { border: 1px solid #b8c4cc; padding: 3px 6px; }'
           || 'th { background: #0076ce; color: #fff; font-weight: bold; }'
           || '.titulo { font-size: 16px; font-weight: bold; }'
           || '.sub { font-size: 12px; color: #334155; margin: 4px 0 8px 0; }'
           || '.num { mso-number-format:"#\,##0\.00"; text-align: right; }'
           || '.txt { mso-number-format:"\@"; }'
           || '.fec { mso-number-format:"dd\/mm\/yyyy"; }'
           || '.tot { background: #eaf3f6; font-weight: bold; }'
           || case when upper(nvl(p_imprimir, 'N')) = 'S' then
                  -- version para imprimir / PDF: A4 horizontal, la cabecera se repite
                  -- en cada pagina y el navegador abre el dialogo de impresion solo.
                  '@page { size: A4 landscape; margin: 8mm; }'
                  || 'body { margin: 0; }'
                  || 'thead { display: table-header-group; }'
                  || 'tr { page-break-inside: avoid; }'
                  || 'th { -webkit-print-color-adjust: exact; print-color-adjust: exact; }'
              else '' end
           || '</style>'
           || case when upper(nvl(p_imprimir, 'N')) = 'S' then
                  '<title>Libro de compras y ventas</title>'
                  || '<script>window.addEventListener("load", function () {'
                  || '  window.addEventListener("afterprint", function () { window.history.back(); });'
                  || '  window.print();});</script>'
              else '' end
           || '</head><body>'
           || v_cab;

    -- 3. La consulta, en un cursor dinámico
    v_c := dbms_sql.open_cursor;
    dbms_sql.parse(v_c, v_sql, dbms_sql.native);
    dbms_sql.describe_columns(v_c, v_ncols, v_desc);
    for i in 1 .. v_ncols loop
        if v_desc(i).col_type = dbms_sql.number_type then
            dbms_sql.define_column(v_c, i, v_num);
            v_sumas(i) := 0;
        else
            dbms_sql.define_column(v_c, i, v_vc, 4000);
        end if;
    end loop;
    v_dummy := dbms_sql.execute(v_c);

    -- 4. Cabecera
    v_html := v_html || '<table><thead><tr>';
    for i in 1 .. v_ncols loop
        -- Las columnas de enlace del informe («Ver» de la factura y «Ver compra»)
        -- no van en el Excel fiscal: se reconocen por su alias (VER_...), no por
        -- la posicion, para que un cambio en el informe no descuadre el archivo.
        if substr(upper(v_desc(i).col_name), 1, 4) <> 'VER_' then
            v_html := v_html || '<th>' || sys.htf.escape_sc(
                case upper(v_desc(i).col_name)
                    when 'LIBRO' then 'Libro'
                    when 'FECHA_EMISION' then 'Fecha'
                    when 'RIF' then case when v_pais = 'MX' then 'RFC' else 'RIF' end
                    when 'RAZON_SOCIAL' then 'Raz' || unistr('\00F3') || 'n social'
                    when 'TIPO' then 'Tipo'
                    when 'FOLIO' then 'N' || unistr('\00BA') || ' factura'
                    when 'NRO_CONTROL' then case when v_pais = 'MX' then 'UUID (CFDI)'
                                                 else 'N' || unistr('\00BA') || ' control' end
                    when 'MONEDA' then 'Moneda'
                    when 'TASA' then 'Tasa BCV'
                    when 'TOTAL_DIVISA' then 'Total en divisa'
                    when 'BASE16' then 'Base 16%'
                    when 'IVA16' then 'IVA 16%'
                    when 'BASE8' then 'Base 8%'
                    when 'IVA8' then 'IVA 8%'
                    when 'EXENTO' then 'Exento'
                    when 'BASE_IGTF' then 'Base IGTF'
                    when 'IGTF' then 'IGTF 3%'
                    when 'IGTF_COMPRA' then 'IGTF compra'
                    when 'OTRAS_BASE' then 'Otras base'
                    when 'OTRAS_IVA' then 'Otras IVA'
                    when 'TOTAL_BS' then 'Total Bs'
                    when 'COMPROBANTE' then 'N' || unistr('\00BA') || ' comp. retenci' || unistr('\00F3') || 'n'
                    when 'RETENCION_BS' then 'IVA retenido Bs'
                    when 'NETO' then 'Neto Bs'
                    when 'TRANSACCION' then 'Tipo de transacci' || unistr('\00F3') || 'n'
                    when 'AFECTADA' then 'Documento afectado'
                    else upper(v_desc(i).col_name)
                end) || '</th>';
        end if;
    end loop;
    v_html := v_html || '</tr></thead><tbody>';

    -- 5. Filas
    -- OJO: aqui no se usa "exit": importar_export.py descarta las lineas que empiezan
    -- por "exit" y el bucle quedaria SIN SALIDA (cuelgue medido el 2026-11-18). Se
    -- recorre con un while.
    v_hay := dbms_sql.fetch_rows(v_c);
    while v_hay > 0 loop
        v_filas := v_filas + 1;
        v_html := v_html || '<tr>';
        for i in 1 .. v_ncols loop
            continue when substr(upper(v_desc(i).col_name), 1, 4) = 'VER_';
            if v_desc(i).col_type = dbms_sql.number_type then
                dbms_sql.column_value(v_c, i, v_num);
                if v_num is not null then
                    v_sumas(i) := v_sumas(i) + v_num;
                end if;
                v_html := v_html || '<td class="num">'
                    || case when v_num is null then ''
                            else to_char(v_num, 'FM999999999999999990.00',
                                         'NLS_NUMERIC_CHARACTERS=''.,''') end
                    || '</td>';
            else
                dbms_sql.column_value(v_c, i, v_vc);
                if upper(v_desc(i).col_name) like '%FECHA%' then
                    -- La consulta del informe devuelve la fecha ya formateada por
                    -- TO_CHAR (p. ej. 07-NOV-26). Se normaliza a dd/mm/aaaa para
                    -- que Excel la reconozca como fecha y no dependa del idioma de
                    -- los nombres de mes de la sesion.
                    v_txt := v_vc;
                    if v_txt is not null then
                        begin
                            v_txt := to_char(to_date(v_txt, 'DD-MON-RR',
                                                     'NLS_DATE_LANGUAGE=SPANISH'), 'DD/MM/YYYY');
                        exception
                            when others then
                                begin
                                    v_txt := to_char(to_date(v_txt, 'DD-MON-RR',
                                                             'NLS_DATE_LANGUAGE=ENGLISH'), 'DD/MM/YYYY');
                                exception
                                    when others then null;   -- se deja tal cual
                                end;
                        end;
                    end if;
                    v_html := v_html || '<td class="fec">' || sys.htf.escape_sc(nvl(v_txt, ' ')) || '</td>';
                else
                    v_html := v_html || '<td class="txt">' || sys.htf.escape_sc(nvl(v_vc, ' ')) || '</td>';
                end if;
            end if;
        end loop;
        v_html := v_html || '</tr>';
        v_hay := dbms_sql.fetch_rows(v_c);
    end loop;

    dbms_sql.close_cursor(v_c);

    -- 6. Totales: la suma de cada columna de dinero, calculada al recorrer las
    -- filas. La etiqueta TOTALES va en la primera celda que se pinta.
    v_html := v_html || '</tbody><tfoot><tr class="tot">';
    v_primera := true;
    for i in 1 .. v_ncols loop
        if substr(upper(v_desc(i).col_name), 1, 4) = 'VER_' then
            continue;
        end if;
        if v_primera then
            v_html := v_html || '<td class="txt">TOTALES</td>';
            v_primera := false;
        elsif v_desc(i).col_type = dbms_sql.number_type
              and upper(v_desc(i).col_name) <> 'TASA' then
            v_html := v_html || '<td class="num">'
                || to_char(v_sumas(i), 'FM999999999999999990.00',
                           'NLS_NUMERIC_CHARACTERS=''.,''') || '</td>';
        else
            v_html := v_html || '<td class="txt"></td>';   -- una tasa o un texto no se suman
        end if;
    end loop;
    v_html := v_html || '</tr></tfoot></table>'
           || '<p class="sub">Documentos: ' || v_filas || ' - generado el '
           || to_char(sysdate, 'DD/MM/YYYY HH24:MI') || '</p>'
           || '</body></html>';

    return v_html;
exception
    when others then
        if dbms_sql.is_open(v_c) then
            dbms_sql.close_cursor(v_c);
        end if;
        raise;
end fn_libro_excel;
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
