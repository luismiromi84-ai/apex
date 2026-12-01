-- =============================================================================
-- fn_imprimir_arc.sql
--
-- Comprobante anual de retenciones de ISLR (AR-C) de un proveedor (V2 del cronograma, 2026-11-30).
-- Todo agente de retencion lo entrega al beneficiario cada anio: la relacion de las retenciones de
-- ISLR que le practico, mes a mes, con sus totales. Lo sirve la pagina 58.
--
-- Toma los comprobantes de ISLR EMITIDOS del anio (por fecha de emision) del proveedor, con sus
-- lineas de RETENCIONES_DET. Devuelve NULL si el proveedor no es de la empresa o no tiene
-- retenciones de ISLR ese anio. Mismo estilo que fn_imprimir_retencion (pagina 31).
-- =============================================================================

create or replace function fn_imprimir_arc (
    p_id_empresa   in number,
    p_id_proveedor in number,
    p_anio         in number
) return clob is
    v_emp     varchar2(200);
    v_rif_emp varchar2(30);
    v_dir_emp varchar2(300);
    v_prov    varchar2(200);
    v_rif_pro varchar2(30);
    v_dir_pro varchar2(300);
    v_html    clob;
    v_logo    clob;
    v_n       number := 0;
    v_tot_bas number := 0;
    v_tot_ret number := 0;
    v_mes_ant number := -1;
    v_mes_bas number := 0;
    v_mes_ret number := 0;

    function n(x number) return varchar2 is
    begin
        return to_char(nvl(x, 0), 'FM999G999G999G990D00');
    end;

    function e(x varchar2) return varchar2 is
    begin
        return sys.htf.escape_sc(x);
    end;

    function subtotal_mes(p_mes number) return varchar2 is
    begin
        return '<tr class="rt-tot"><td colspan="6">Total ' || initcap(to_char(to_date(p_mes, 'MM'), 'Month', 'nls_date_language=spanish'))
            || '</td><td class="rt-num">' || n(v_mes_bas) || '</td><td></td><td></td><td class="rt-num">'
            || n(v_mes_ret) || '</td></tr>';
    end;
begin
    begin
        select p.razon_social, nvl(fn_formato_rif(p.rif), '-'), p.direccion
          into v_prov, v_rif_pro, v_dir_pro
          from proveedores p
         where p.id_proveedor = p_id_proveedor and p.id_empresa = p_id_empresa;
    exception
        when no_data_found then
            return null;
    end;
    select e.nombre_empresa, nvl(fn_formato_rif(e.rfc), '-'), f.direccion_fiscal
      into v_emp, v_rif_emp, v_dir_emp
      from empresas e
      left join empresa_fiscal f on f.id_empresa = e.id_empresa
     where e.id_empresa = p_id_empresa;

    v_html := '<style>'
        || '@page{size:A4 portrait;margin:10mm}'
        || '.spx-ret{font-family:Arial,Helvetica,sans-serif;color:#111;font-size:11px;'
        || 'line-height:1.25;background:#fff;max-width:980px;margin:0 auto}'
        || '.spx-ret .rt-tit{font-size:15px;font-weight:bold;text-align:center;margin-top:4px}'
        || '.spx-ret .rt-sub{font-size:12px;font-weight:bold;text-align:center;margin-bottom:8px}'
        || '.spx-ret table{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-ret td,.spx-ret th{border:1px solid #555;padding:3px 5px;vertical-align:top}'
        || '.spx-ret .rt-lab{font-size:9px;text-transform:uppercase;color:#333;background:#f2f2f2}'
        || '.spx-ret .rt-val{font-size:11px;font-weight:bold}'
        || '.spx-ret .rt-tabla th{font-size:9px;text-align:center;background:#f2f2f2}'
        || '.spx-ret .rt-tabla td{font-size:10px}'
        || '.spx-ret .rt-num{text-align:right;white-space:nowrap}'
        || '.spx-ret .rt-cen{text-align:center}'
        || '.spx-ret .rt-tot td{font-weight:bold;background:#fafafa}'
        || '.spx-ret .rt-gran td{font-weight:bold;background:#e8eef3;font-size:11px}'
        || '.spx-ret .rt-firmas{margin-top:36px}'
        || '.spx-ret .rt-firmas td{border:none;padding:0 14px;font-size:10px;vertical-align:bottom}'
        || '.spx-ret .rt-linea{border-bottom:1px solid #111;height:32px;margin-bottom:3px}'
        || '@media print{body *{visibility:hidden}'
        || '.spx-ret,.spx-ret *{visibility:visible}'
        || '.spx-ret{position:absolute;left:0;top:0;width:100%;max-width:none}}'
        || '</style><div class="spx-ret">';

    v_logo := pkg_empresa_logo.fn_logo_img(p_id_empresa,
        'max-height:64px;max-width:220px;display:block;margin:0 0 8px 0;');
    if v_logo is not null then
        v_html := v_html || '<div>' || v_logo || '</div>';
    end if;

    v_html := v_html
        || '<div class="rt-tit">Comprobante de Retenciones Varias del Impuesto sobre la Renta (AR-C)</div>'
        || '<div class="rt-sub">Ejercicio fiscal ' || to_char(p_anio) || ': del 01/01/' || to_char(p_anio)
        || ' al 31/12/' || to_char(p_anio) || '</div>'
        || '<table><tr><td class="rt-lab" style="width:60%">Agente de retenci&oacute;n</td>'
        || '<td class="rt-lab">R.I.F. del agente</td></tr>'
        || '<tr><td class="rt-val">' || e(v_emp) || '</td><td class="rt-val">' || e(v_rif_emp) || '</td></tr>'
        || '<tr><td class="rt-lab" colspan="2">Direcci&oacute;n fiscal del agente</td></tr>'
        || '<tr><td colspan="2">' || nvl(e(v_dir_emp), '&nbsp;') || '</td></tr>'
        || '<tr><td class="rt-lab">Beneficiario (sujeto retenido)</td><td class="rt-lab">R.I.F. del beneficiario</td></tr>'
        || '<tr><td class="rt-val">' || e(v_prov) || '</td><td class="rt-val">' || e(v_rif_pro) || '</td></tr>'
        || '<tr><td class="rt-lab" colspan="2">Direcci&oacute;n del beneficiario</td></tr>'
        || '<tr><td colspan="2">' || nvl(e(v_dir_pro), '&nbsp;') || '</td></tr></table>'
        || '<table class="rt-tabla"><thead><tr><th>Mes</th><th>Fecha factura</th><th>N&ordm; factura</th>'
        || '<th>N&ordm; control</th><th>Concepto</th><th>Comprobante</th><th>Monto pagado o abonado (Bs)</th>'
        || '<th>%</th><th>Sustraendo (Bs)</th><th>Impuesto retenido (Bs)</th></tr></thead><tbody>';

    for r in (select extract(month from r.fecha_emision) mes, r.numero_comprobante, r.codigo_concepto, r.actividad,
                     d.fecha_factura, d.nro_factura, d.nro_control, d.base_imponible_bs, d.tarifa,
                     d.sustraendo_bs, d.retenido_bs
                from retenciones r
                join retenciones_det d on d.id_retencion = r.id_retencion
               where r.id_empresa = p_id_empresa and r.id_proveedor = p_id_proveedor
                 and r.tipo = 'ISLR' and r.estado = 'EMITIDO'
                 and r.fecha_emision >= to_date(to_char(p_anio) || '0101', 'YYYYMMDD')
                 and r.fecha_emision <  to_date(to_char(p_anio + 1) || '0101', 'YYYYMMDD')
               order by r.fecha_emision, r.numero_comprobante, d.id_linea) loop
        if r.mes <> v_mes_ant and v_mes_ant <> -1 then
            v_html := v_html || subtotal_mes(v_mes_ant);
            v_mes_bas := 0;
            v_mes_ret := 0;
        end if;
        v_mes_ant := r.mes;
        v_n := v_n + 1;
        v_mes_bas := v_mes_bas + nvl(r.base_imponible_bs, 0);
        v_mes_ret := v_mes_ret + nvl(r.retenido_bs, 0);
        v_tot_bas := v_tot_bas + nvl(r.base_imponible_bs, 0);
        v_tot_ret := v_tot_ret + nvl(r.retenido_bs, 0);
        v_html := v_html || '<tr><td>' || initcap(to_char(to_date(r.mes, 'MM'), 'Month', 'nls_date_language=spanish'))
            || '</td><td class="rt-cen">' || to_char(r.fecha_factura, 'DD/MM/YYYY')
            || '</td><td class="rt-cen">' || e(r.nro_factura) || '</td><td class="rt-cen">' || e(r.nro_control)
            || '</td><td>' || e(r.codigo_concepto) || ' - ' || e(r.actividad)
            || '</td><td class="rt-cen">' || r.numero_comprobante
            || '</td><td class="rt-num">' || n(r.base_imponible_bs) || '</td><td class="rt-num">' || n(r.tarifa)
            || '</td><td class="rt-num">' || n(r.sustraendo_bs) || '</td><td class="rt-num">' || n(r.retenido_bs)
            || '</td></tr>';
    end loop;
    if v_n = 0 then
        return null;
    end if;
    v_html := v_html || subtotal_mes(v_mes_ant)
        || '<tr class="rt-gran"><td colspan="6">Total del ejercicio ' || to_char(p_anio)
        || '</td><td class="rt-num">' || n(v_tot_bas) || '</td><td></td><td></td><td class="rt-num">'
        || n(v_tot_ret) || '</td></tr></tbody></table>'
        || '<table class="rt-firmas"><tr><td style="width:50%"><div class="rt-linea"></div>'
        || 'Firma y sello del agente de retenci&oacute;n</td>'
        || '<td><div class="rt-linea"></div>Fecha de entrega</td></tr></table>'
        || '</div>';
    return v_html;
end fn_imprimir_arc;
/
