-- =============================================================================
-- fn_imprimir_cobro.sql
--
-- Recibo de un cobro con varias facturas y/o varias formas de pago (V14, 2026-12-01). Mismo estilo
-- que fn_imprimir_recibo (clases .spx-rec). fn_imprimir_recibo lo llama cuando el cobro tiene mas
-- de una factura, mas de una forma o saldo a favor; el cobro simple conserva su papel de siempre.
--
-- Facturas abonadas (abono, retenciones de IVA e ISLR), formas de pago (moneda, tasa, monto, IGTF,
-- caja o banco, referencia), totales en Bs y el saldo a favor del cliente. NULL si no existe.
-- =============================================================================

create or replace function fn_imprimir_cobro (p_id_cobro in number) return clob is
    v_cob      cobros%rowtype;
    v_emp      varchar2(200);
    v_rif_emp  varchar2(30);
    v_pais     varchar2(2);
    v_dir_emp  varchar2(300);
    v_tel_emp  varchar2(60);
    v_mail_emp varchar2(120);
    v_cli      varchar2(200);
    v_rif_cli  varchar2(30);
    v_logo     clob;
    v_html     clob;
    v_ab_bs    number := 0;
    v_ret_bs   number := 0;
    v_fo_bs    number := 0;
    v_ig_bs    number := 0;

    function f_txt(p_valor varchar2) return varchar2 is
    begin
        return nvl(sys.htf.escape_sc(p_valor), '&nbsp;');
    end f_txt;

    function f_num(p_valor number) return varchar2 is
    begin
        return to_char(nvl(p_valor, 0), 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''');
    end f_num;

    function f_tasa(p_valor number) return varchar2 is
    begin
        return to_char(nvl(p_valor, 1), 'FM999G999G999G990D0000', 'NLS_NUMERIC_CHARACTERS='',.''');
    end f_tasa;
begin
    if p_id_cobro is null then
        return null;
    end if;
    begin
        select * into v_cob from cobros where id_cobro = p_id_cobro;
    exception
        when no_data_found then
            return null;
    end;

    select e.nombre_empresa, nvl(fn_formato_rif(e.rfc), '-'), nvl(e.cod_pais, 'VE'),
           f.direccion_fiscal, f.telefono, f.email
      into v_emp, v_rif_emp, v_pais, v_dir_emp, v_tel_emp, v_mail_emp
      from empresas e left join empresa_fiscal f on f.id_empresa = e.id_empresa
     where e.id_empresa = v_cob.id_empresa;
    select razon_social, rif into v_cli, v_rif_cli from clientes where id_cliente = v_cob.id_cliente;

    v_html := '<style>'
        || '@page{size:A4 portrait;margin:10mm}'
        || '.spx-rec{font-family:Arial,Helvetica,sans-serif;color:#111;font-size:11px;'
        || 'line-height:1.3;background:#fff;max-width:780px;margin:0 auto}'
        || '.spx-rec .rc-logo{margin:0 0 8px 0}'
        || '.spx-rec .rc-cab{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec .rc-cab td{border:none;padding:0;vertical-align:top}'
        || '.spx-rec .rc-emp{font-size:15px;font-weight:bold}'
        || '.spx-rec .rc-datos{font-size:9px;color:#333}'
        || '.spx-rec .rc-tit{font-size:16px;font-weight:bold;text-align:right;color:#005b96;letter-spacing:1px}'
        || '.spx-rec .rc-num{font-size:12px;text-align:right;margin-top:2px}'
        || '.spx-rec table.rc-caja{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec table.rc-caja td{border:1px solid #555;padding:3px 6px;vertical-align:top}'
        || '.spx-rec .rc-lab{font-size:9px;text-transform:uppercase;color:#333;background:#f2f2f2}'
        || '.spx-rec .rc-val{font-size:11px;font-weight:bold}'
        || '.spx-rec .rc-sub{font-size:10px;font-weight:bold;margin:6px 0 3px;text-transform:uppercase;color:#005b96}'
        || '.spx-rec table.rc-montos{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec table.rc-montos th{border:1px solid #555;padding:3px 6px;'
        || 'font-size:9px;text-transform:uppercase;background:#f2f2f2;text-align:left}'
        || '.spx-rec table.rc-montos td{border:1px solid #555;padding:4px 6px;font-size:10.5px}'
        || '.spx-rec .rc-der{text-align:right;white-space:nowrap}'
        || '.spx-rec .rc-cen{text-align:center}'
        || '.spx-rec .rc-tot td{font-weight:bold;background:#fafafa}'
        || '.spx-rec .rc-neto{margin:0 0 10px 0;padding:6px 10px;border:2px solid #0f766e;'
        || 'background:#f0fdfa;font-size:13px;font-weight:bold;text-align:right;color:#0f766e}'
        || '.spx-rec .rc-firmas{margin-top:34px;width:100%;border-collapse:collapse}'
        || '.spx-rec .rc-firmas td{border:none;padding:0 14px;font-size:10px;vertical-align:bottom}'
        || '.spx-rec .rc-linea{border-bottom:1px solid #111;height:34px;margin-bottom:3px}'
        || '.spx-rec .rc-anulado{margin:6px 0;padding:4px;border:2px solid #b00;color:#b00;'
        || 'font-size:14px;font-weight:bold;text-align:center;letter-spacing:2px}'
        || '@media print{body *{visibility:hidden}'
        || '.spx-rec,.spx-rec *{visibility:visible}'
        || '.spx-rec{position:absolute;left:0;top:0;width:100%;max-width:none}}'
        || '</style><div class="spx-rec">';

    v_logo := pkg_empresa_logo.fn_logo_img(v_cob.id_empresa,
        'max-height:64px;max-width:220px;display:block;margin:0 0 8px 0;');
    if v_logo is not null then
        v_html := v_html || '<div class="rc-logo">' || v_logo || '</div>';
    end if;

    v_html := v_html
        || '<table class="rc-cab"><tr><td style="width:55%">'
        || '<div class="rc-emp">' || f_txt(v_emp) || '</div><div class="rc-datos">'
        || case when v_pais = 'MX' then 'RFC: ' else 'RIF: ' end || f_txt(v_rif_emp)
        || case when v_dir_emp is not null then '<br>' || f_txt(v_dir_emp) end
        || case when v_tel_emp is not null then '<br>Tel.: ' || f_txt(v_tel_emp) end
        || case when v_mail_emp is not null then ' &middot; ' || f_txt(v_mail_emp) end
        || '</div></td><td style="width:45%">'
        || '<div class="rc-tit">RECIBO DE COBRO</div>'
        || '<div class="rc-num"><strong>N&ordm;:</strong> ' || f_txt(v_cob.numero) || '</div>'
        || '<div class="rc-num"><strong>Fecha:</strong> ' || to_char(v_cob.fecha_cobro, 'DD/MM/YYYY') || '</div>'
        || '<div class="rc-num"><strong>Estado:</strong> '
        || case v_cob.estado when 'ACTIVO' then 'EMITIDO' else v_cob.estado end || '</div>'
        || '</td></tr></table>'
        || case when v_cob.estado = 'ANULADO' then '<div class="rc-anulado">COBRO ANULADO</div>' end
        || '<table class="rc-caja"><tr><td class="rc-lab" style="width:70%">Cliente</td><td class="rc-lab">'
        || case when v_pais = 'MX' then 'RFC' else 'RIF' end || '</td></tr>'
        || '<tr><td class="rc-val">' || f_txt(v_cli) || '</td><td class="rc-val">'
        || f_txt(fn_formato_rif(v_rif_cli)) || '</td></tr></table>';

    -- Facturas abonadas
    v_html := v_html || '<div class="rc-sub">Facturas que se abonan</div><table class="rc-montos"><tr>'
        || '<th>Factura</th><th>N&ordm; control</th><th class="rc-der">Abono</th><th class="rc-der">Abono (Bs)</th>'
        || '<th class="rc-der">Ret. IVA (Bs)</th><th class="rc-der">Ret. ISLR (Bs)</th></tr>';
    for r in (select f.folio_factura, f.nro_control, f.cod_moneda, r.monto_factura, r.monto_bs,
                     r.retencion_iva_bs, r.nro_comprobante_retencion, r.retencion_islr_bs, r.nro_comprobante_islr
                from recibos r join facturas f on f.id_factura = r.id_factura
               where r.id_cobro = p_id_cobro
               order by f.fecha_emision, f.id_factura) loop
        v_ab_bs := v_ab_bs + nvl(r.monto_bs, 0);
        v_ret_bs := v_ret_bs + nvl(r.retencion_iva_bs, 0) + nvl(r.retencion_islr_bs, 0);
        v_html := v_html || '<tr><td>' || f_txt(r.folio_factura) || '</td><td class="rc-cen">' || f_txt(r.nro_control)
            || '</td><td class="rc-der">' || f_num(r.monto_factura) || ' ' || f_txt(r.cod_moneda)
            || '</td><td class="rc-der">' || f_num(r.monto_bs)
            || '</td><td class="rc-der">' || f_num(r.retencion_iva_bs)
            || case when r.nro_comprobante_retencion is not null then '<br><small>' || f_txt(r.nro_comprobante_retencion) || '</small>' end
            || '</td><td class="rc-der">' || f_num(r.retencion_islr_bs)
            || case when r.nro_comprobante_islr is not null then '<br><small>' || f_txt(r.nro_comprobante_islr) || '</small>' end
            || '</td></tr>';
    end loop;
    v_html := v_html || '<tr class="rc-tot"><td colspan="3">Total abonado</td><td class="rc-der">' || f_num(v_ab_bs)
        || '</td><td class="rc-der" colspan="2">Retenciones: ' || f_num(v_ret_bs) || '</td></tr></table>';

    -- Formas de pago
    v_html := v_html || '<div class="rc-sub">Formas de pago</div><table class="rc-montos"><tr>'
        || '<th>Forma de pago</th><th>Moneda</th><th class="rc-der">Tasa</th><th class="rc-der">Monto</th>'
        || '<th class="rc-der">IGTF</th><th class="rc-der">Total (Bs)</th><th>Caja o banco</th><th>Referencia</th></tr>';
    for x in (select fp.descripcion forma, f.cod_moneda, f.tipo_cambio, f.monto, f.igtf_monto, f.monto_bs, f.igtf_bs,
                     cf.nombre cuenta, f.referencia
                from cobros_formas f
                left join forma_pago fp on fp.id_forma_pago = f.id_forma_pago
                left join cuentas_fondos cf on cf.id_cuenta = f.id_cuenta
               where f.id_cobro = p_id_cobro
               order by f.id_cobro_forma) loop
        v_fo_bs := v_fo_bs + nvl(x.monto_bs, 0);
        v_ig_bs := v_ig_bs + nvl(x.igtf_bs, 0);
        v_html := v_html || '<tr><td>' || f_txt(x.forma) || '</td><td class="rc-cen">' || f_txt(x.cod_moneda)
            || '</td><td class="rc-der">' || f_tasa(x.tipo_cambio) || '</td><td class="rc-der">' || f_num(x.monto)
            || '</td><td class="rc-der">' || f_num(x.igtf_monto) || '</td><td class="rc-der">'
            || f_num(nvl(x.monto_bs, 0) + nvl(x.igtf_bs, 0)) || '</td><td>' || f_txt(x.cuenta)
            || '</td><td>' || f_txt(x.referencia) || '</td></tr>';
    end loop;
    v_html := v_html || '<tr class="rc-tot"><td colspan="5">Total recibido</td><td class="rc-der">'
        || f_num(v_fo_bs + v_ig_bs) || '</td><td colspan="2">'
        || case when v_ig_bs > 0 then 'IGTF incluido: ' || f_num(v_ig_bs) end || '</td></tr></table>'
        || '<div class="rc-neto">TOTAL RECIBIDO: Bs ' || f_num(v_fo_bs + v_ig_bs) || '</div>'
        || case when nvl(v_cob.saldo_favor_bs, 0) > 0 then
               '<div class="rc-neto" style="border-color:#1d4ed8;color:#1d4ed8;background:#eff6ff">'
               || 'SALDO A FAVOR DEL CLIENTE: Bs ' || f_num(v_cob.saldo_favor_bs) || '</div>' end
        || case when v_cob.observaciones is not null then '<p><b>Observaciones:</b> ' || f_txt(v_cob.observaciones) || '</p>' end
        || '<table class="rc-firmas"><tr><td style="width:50%"><div class="rc-linea"></div>Recibido por</td>'
        || '<td><div class="rc-linea"></div>Entregado por (cliente)</td></tr></table></div>';
    return v_html;
end fn_imprimir_cobro;
/
