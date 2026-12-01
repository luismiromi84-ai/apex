-- =============================================================================
-- 20261201_cobros_saldo_favor_impreso.sql
--
-- V14 y V6 (2026-12-01): recibo impreso del cobro completo (fn_imprimir_cobro, al que deriva
-- fn_imprimir_recibo cuando el cobro tiene varias facturas, varias formas o saldo a favor) y uso del
-- saldo a favor del cliente (forma de pago SALDO_FAVOR, fn_saldo_favor_cliente, reglas en pkg_cobros
-- y asiento contra ANTICIPO_CLIENTES). Las paginas 24, 25 y 59 van en el export. Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261201_cobros_saldo_favor_impreso.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_n number;
begin
    select count(*) into v_n from forma_pago where codigo = 'SALDO_FAVOR';
    if v_n = 0 then
        insert into forma_pago (codigo, descripcion, requiere_ref, activo, genera_igtf, visible_compras)
        values ('SALDO_FAVOR', 'Saldo a favor del cliente', 'N', 'Y', 'N', 'N');
        commit;
    end if;
end;
/

create or replace function fn_saldo_favor_cliente (p_id_cliente in number) return number is
    v_gen  number;
    v_uso  number;
begin
    select nvl(sum(saldo_favor_bs), 0) into v_gen
      from cobros where id_cliente = p_id_cliente and estado = 'ACTIVO';
    select nvl(sum(f.monto_bs), 0) into v_uso
      from cobros_formas f
      join cobros c on c.id_cobro = f.id_cobro
      join forma_pago fp on fp.id_forma_pago = f.id_forma_pago
     where c.id_cliente = p_id_cliente and f.estado = 'ACTIVO' and fp.codigo = 'SALDO_FAVOR';
    return greatest(round(v_gen - v_uso, 2), 0);
end fn_saldo_favor_cliente;
/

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

create or replace function fn_imprimir_recibo (
    p_id_recibo in number
) return clob is
    v_rec      recibos%rowtype;
    v_emp      varchar2(200);
    v_rif_emp  varchar2(40);
    v_pais     varchar2(2);
    v_dir_emp  varchar2(300);
    v_tel_emp  varchar2(60);
    v_mail_emp varchar2(120);
    v_cli      varchar2(200);
    v_rif_cli  varchar2(30);
    v_folio    varchar2(60);
    v_control  varchar2(40);
    v_fec_fac  date;
    v_tot_fac  number;
    v_mon_fac  varchar2(5);
    v_forma    varchar2(120);
    v_estado   varchar2(20);
    v_moneda   varchar2(5);
    v_logo     clob;
    v_html     clob;
    v_neto_bs  number;

    -- Todo texto que llega a la pantalla pasa por aqui: escape_sc corta el HTML
    -- que alguien meta en una razon social, y un nulo deja la celda vacia.
    function f_txt(p_valor varchar2) return varchar2 is
    begin
        return nvl(sys.htf.escape_sc(p_valor), '&nbsp;');
    end f_txt;

    -- Importes en bolivares con el formato de la factura venezolana: miles con
    -- punto y decimales con coma. OJO con el par de NLS_NUMERIC_CHARACTERS: es
    -- "decimal, miles", asi que el formato de aqui es ',.'. Va explicito para no
    -- depender del NLS de la sesion.
    function f_num(p_valor number) return varchar2 is
    begin
        return to_char(nvl(p_valor, 0), 'FM999G999G999G990D00',
                       'NLS_NUMERIC_CHARACTERS='',.''');
    end f_num;

    -- La tasa se imprime con sus decimales (una tasa de 916,6477 redondeada a
    -- 2 decimales deja de cuadrar con el neto del papel).
    function f_tasa(p_valor number) return varchar2 is
    begin
        return to_char(nvl(p_valor, 1), 'FM999G999G999G990D0000',
                       'NLS_NUMERIC_CHARACTERS='',.''');
    end f_tasa;

    function f_fecha(p_fecha date) return varchar2 is
    begin
        return nvl(to_char(p_fecha, 'DD/MM/YYYY'), '&nbsp;');
    end f_fecha;

    -- Un recibo anulado no se puede entregar como si valiera: el papel lo dice
    -- en grande. No es un calculo, es el estado guardado.
    function f_anulado return varchar2 is
    begin
        if v_rec.estado = 'ANULADO' then
            return '<div class="rc-anulado">RECIBO ANULADO</div>';
        end if;
        return '';
    end f_anulado;
begin
    if p_id_recibo is null then
        return null;
    end if;

    begin
        select * into v_rec
          from recibos
         where id_recibo = p_id_recibo;
    exception
        when no_data_found then
            return null;
    end;

    -- 2026-12-01 (V14): si el recibo es parte de un cobro con varias facturas, varias formas o saldo a
    -- favor, el papel es el del cobro completo (fn_imprimir_cobro). El cobro simple sigue con este.
    if v_rec.id_cobro is not null then
        declare
            v_nr number; v_nf number; v_fav number;
        begin
            select (select count(*) from recibos where id_cobro = v_rec.id_cobro),
                   (select count(*) from cobros_formas where id_cobro = v_rec.id_cobro),
                   (select nvl(saldo_favor_bs, 0) from cobros where id_cobro = v_rec.id_cobro)
              into v_nr, v_nf, v_fav from dual;
            if v_nr > 1 or v_nf > 1 or v_fav > 0 then
                return fn_imprimir_cobro(v_rec.id_cobro);
            end if;
        end;
    end if;

    -- La empresa que cobra. La fila fiscal puede no existir: se imprime vacia.
    select e.nombre_empresa, nvl(fn_formato_rif(e.rfc), '-'),
           nvl(e.cod_pais, 'VE'), f.direccion_fiscal, f.telefono, f.email
      into v_emp, v_rif_emp, v_pais, v_dir_emp, v_tel_emp, v_mail_emp
      from empresas e
      left join empresa_fiscal f on f.id_empresa = e.id_empresa
     where e.id_empresa = v_rec.id_empresa;

    -- La factura que se cobra y su cliente. Son datos guardados del documento;
    -- no se suman ni se convierten.
    select fa.folio_factura, fa.nro_control, fa.fecha_emision, fa.monto_total,
           fa.cod_moneda, c.razon_social, c.rif
      into v_folio, v_control, v_fec_fac, v_tot_fac, v_mon_fac, v_cli, v_rif_cli
      from facturas fa
      join clientes c on c.id_cliente = fa.id_cliente
     where fa.id_factura = v_rec.id_factura;

    begin
        select descripcion into v_forma
          from forma_pago where id_forma_pago = v_rec.id_forma_pago;
    exception
        when no_data_found then
            v_forma := null;
    end;

    v_moneda := upper(nvl(v_rec.cod_moneda, 'VES'));

    -- El estado se lee como lo lee la pantalla del recibo: ACTIVO = EMITIDO.
    v_estado := case when v_rec.estado = 'ACTIVO' then 'EMITIDO'
                     else nvl(v_rec.estado, 'ANULADO') end;

    -- El neto en bolivares no se guarda (lo mismo que hace la pantalla 25): es
    -- el neto por la tasa guardada del recibo.
    v_neto_bs := round(nvl(v_rec.monto_neto, 0) * nvl(v_rec.tipo_cambio, 1), 2);

    v_html := '<style>'
        || '@page{size:A4 portrait;margin:10mm}'
        || '.spx-rec{font-family:Arial,Helvetica,sans-serif;color:#111;font-size:11px;'
        || 'line-height:1.3;background:#fff;max-width:780px;margin:0 auto}'
        || '.spx-rec .rc-logo{margin:0 0 8px 0}'
        || '.spx-rec .rc-cab{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec .rc-cab td{border:none;padding:0;vertical-align:top}'
        || '.spx-rec .rc-emp{font-size:15px;font-weight:bold}'
        || '.spx-rec .rc-datos{font-size:9px;color:#333}'
        || '.spx-rec .rc-tit{font-size:16px;font-weight:bold;text-align:right;'
        || 'color:#005b96;letter-spacing:1px}'
        || '.spx-rec .rc-num{font-size:12px;text-align:right;margin-top:2px}'
        || '.spx-rec table.rc-caja{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec table.rc-caja td{border:1px solid #555;padding:3px 6px;vertical-align:top}'
        || '.spx-rec .rc-lab{font-size:9px;text-transform:uppercase;color:#333;background:#f2f2f2}'
        || '.spx-rec .rc-val{font-size:11px;font-weight:bold}'
        || '.spx-rec table.rc-montos{width:100%;border-collapse:collapse;margin-bottom:8px}'
        || '.spx-rec table.rc-montos th{border:1px solid #555;padding:3px 6px;'
        || 'font-size:9px;text-transform:uppercase;background:#f2f2f2;text-align:left}'
        || '.spx-rec table.rc-montos td{border:1px solid #555;padding:4px 6px;font-size:11px}'
        || '.spx-rec .rc-der{text-align:right;white-space:nowrap}'
        || '.spx-rec .rc-cen{text-align:center}'
        || '.spx-rec .rc-tot td{font-weight:bold;background:#fafafa}'
        || '.spx-rec .rc-neto{margin:0 0 10px 0;padding:6px 10px;border:2px solid #0f766e;'
        || 'background:#f0fdfa;font-size:13px;font-weight:bold;text-align:right;color:#0f766e}'
        || '.spx-rec .rc-firmas{margin-top:34px;width:100%;border-collapse:collapse}'
        || '.spx-rec .rc-firmas td{border:none;padding:0 14px;font-size:10px;vertical-align:bottom}'
        || '.spx-rec .rc-linea{border-bottom:1px solid #111;height:34px;margin-bottom:3px}'
        || '.spx-rec .rc-pie{margin-top:12px;border-top:1px solid #111;padding-top:4px;'
        || 'font-size:9px;text-align:center}'
        || '.spx-rec .rc-anulado{margin:6px 0;padding:4px;border:2px solid #b00;color:#b00;'
        || 'font-size:14px;font-weight:bold;text-align:center;letter-spacing:2px}'
        || '@media print{body *{visibility:hidden}'
        || '.spx-rec,.spx-rec *{visibility:visible}'
        || '.spx-rec{position:absolute;left:0;top:0;width:100%;max-width:none}}'
        || '</style>'
        || '<div class="spx-rec">';

    -- El logo de la empresa que cobra, arriba a la izquierda. Mismo estilo que el
    -- de la factura. Sin logo cargado, fn_logo_img devuelve NULL: se omite el
    -- bloque entero (ni caja vacia ni <img> sin origen).
    v_logo := pkg_empresa_logo.fn_logo_img(
        v_rec.id_empresa,
        'max-height:64px;max-width:220px;display:block;margin:0 0 8px 0;');
    if v_logo is not null then
        v_html := v_html || '<div class="rc-logo">' || v_logo || '</div>';
    end if;

    -- Cabecera: emisor a la izquierda, titulo y numero a la derecha.
    v_html := v_html
        || '<table class="rc-cab"><tr>'
        || '<td style="width:55%">'
        || '<div class="rc-emp">' || f_txt(v_emp) || '</div>'
        || '<div class="rc-datos">'
        || case when v_pais = 'MX' then 'RFC: ' else 'RIF: ' end || f_txt(v_rif_emp)
        || case when v_dir_emp is not null then '<br>' || f_txt(v_dir_emp) end
        || case when v_tel_emp is not null then '<br>Tel.: ' || f_txt(v_tel_emp) end
        || case when v_mail_emp is not null then ' &middot; ' || f_txt(v_mail_emp) end
        || '</div></td>'
        || '<td style="width:45%">'
        || '<div class="rc-tit">RECIBO DE COBRO</div>'
        || '<div class="rc-num"><strong>N&ordm;:</strong> ' || f_txt(to_char(v_rec.id_recibo)) || '</div>'
        || '<div class="rc-num"><strong>Fecha:</strong> ' || f_fecha(v_rec.fecha_cobro) || '</div>'
        || '<div class="rc-num"><strong>Estado:</strong> ' || f_txt(v_estado) || '</div>'
        || '</td></tr></table>'
        || f_anulado();

    -- La factura que este recibo cobra.
    v_html := v_html
        || '<table class="rc-caja">'
        || '<tr><td class="rc-lab" colspan="2">Factura que se cobra</td>'
        || '<td class="rc-lab">N&ordm; de control</td></tr>'
        || '<tr><td class="rc-val" colspan="2">' || f_txt(v_folio)
        || ' &nbsp;&middot;&nbsp; ' || f_fecha(v_fec_fac) || '</td>'
        || '<td class="rc-val rc-cen">' || f_txt(v_control) || '</td></tr>'
        || '<tr><td class="rc-lab" style="width:55%">Cliente</td>'
        || '<td class="rc-lab" style="width:20%">'
        || case when v_pais = 'MX' then 'RFC' else 'RIF' end || '</td>'
        || '<td class="rc-lab">Total de la factura</td></tr>'
        || '<tr><td class="rc-val">' || f_txt(v_cli) || '</td>'
        || '<td class="rc-val">' || f_txt(fn_formato_rif(v_rif_cli)) || '</td>'
        || '<td class="rc-val rc-der">' || f_num(v_tot_fac) || ' '
        || f_txt(upper(nvl(v_mon_fac, 'VES'))) || '</td></tr>'
        || '</table>';

    -- Forma de pago, referencia bancaria (cuando la hay) y la tasa guardada.
    v_html := v_html
        || '<table class="rc-caja"><tr>'
        || '<td class="rc-lab" style="width:35%">Forma de pago</td>'
        || '<td class="rc-lab" style="width:35%">Referencia bancaria</td>'
        || '<td class="rc-lab" style="width:30%">Tasa aplicada</td></tr>'
        || '<tr><td class="rc-val">' || f_txt(v_forma) || '</td>'
        || '<td class="rc-val">'
        || case when v_rec.referencia is not null then f_txt(v_rec.referencia)
                else '&mdash;' end || '</td>'
        || '<td class="rc-val">' || f_tasa(v_rec.tipo_cambio) || ' Bs / ' || f_txt(v_moneda)
        || '</td></tr></table>';

    -- Los cuatro importes, cada uno en la moneda del cobro y en bolivares.
    v_html := v_html
        || '<table class="rc-montos"><thead><tr>'
        || '<th style="width:46%">Concepto</th>'
        || '<th style="width:27%">En ' || f_txt(v_moneda) || '</th>'
        || '<th style="width:27%">En bol&iacute;vares</th>'
        || '</tr></thead><tbody>'
        || '<tr><td>Monto cobrado</td>'
        || '<td class="rc-der">' || f_num(v_rec.monto_cobrado) || '</td>'
        || '<td class="rc-der">' || f_num(v_rec.monto_bs) || '</td></tr>'
        || '<tr><td>IGTF'
        || case when nvl(v_rec.aplica_igtf, 'N') = 'S' and nvl(v_rec.igtf_monto, 0) > 0
                then ' (percibido)' end || '</td>'
        || '<td class="rc-der">' || f_num(v_rec.igtf_monto) || '</td>'
        || '<td class="rc-der">' || f_num(v_rec.igtf_bs) || '</td></tr>'
        || '<tr><td>Retenci&oacute;n de IVA'
        || case when v_rec.nro_comprobante_retencion is not null
                then ' &middot; comp. ' || f_txt(v_rec.nro_comprobante_retencion) end || '</td>'
        || '<td class="rc-der">'
        || case when v_moneda in ('VES', 'BS') then f_num(v_rec.retencion_iva_bs)
                when nvl(v_rec.retencion_iva_bs, 0) > 0
                then f_num(round(v_rec.retencion_iva_bs / nvl(v_rec.tipo_cambio, 1), 2))
                else f_num(0) end || '</td>'
        || '<td class="rc-der">' || f_num(v_rec.retencion_iva_bs) || '</td></tr>'
        || '<tr class="rc-tot"><td>Neto</td>'
        || '<td class="rc-der">' || f_num(v_rec.monto_neto) || '</td>'
        || '<td class="rc-der">' || f_num(v_neto_bs) || '</td></tr>'
        || '</tbody></table>'
        || '<div class="rc-neto">NETO COBRADO: ' || f_num(v_rec.monto_neto) || ' '
        || f_txt(v_moneda) || ' &nbsp;&middot;&nbsp; Bs ' || f_num(v_neto_bs) || '</div>';

    -- Una linea para las firmas: quien entrega (la empresa) y quien recibe.
    v_html := v_html
        || '<table class="rc-firmas"><tr>'
        || '<td style="width:50%"><div class="rc-linea"></div>'
        || '<div>Entregado por: ' || f_txt(v_emp) || ' &middot; '
        || case when v_pais = 'MX' then 'RFC ' else 'RIF ' end || f_txt(v_rif_emp) || '</div>'
        || '</td>'
        || '<td style="width:50%"><div class="rc-linea"></div>'
        || '<div>Recibido por: ' || f_txt(v_cli) || ' &middot; '
        || case when v_pais = 'MX' then 'RFC ' else 'RIF ' end
        || f_txt(fn_formato_rif(v_rif_cli)) || '</div>'
        || '</td></tr></table>'
        || '<div class="rc-pie">Recibo de cobro N&ordm; ' || f_txt(to_char(v_rec.id_recibo))
        || ' de la factura ' || f_txt(v_folio)
        || ' &middot; Documento generado por el sistema el '
        || to_char(sysdate, 'DD/MM/YYYY HH24:MI') || '</div>'
        || '</div>';

    return v_html;
end fn_imprimir_recibo;
/

create or replace package body pkg_cobros as

    ---------------------------------------------------------------------------
    -- Utilidades privadas
    ---------------------------------------------------------------------------

    -- Tasa de una moneda contra el bolivar a una fecha (1 si es VES/BS).
    function tasa_a_bs (p_moneda in varchar2, p_fecha in date) return number is
        v_tasa number;
    begin
        if upper(trim(p_moneda)) in ('VES', 'BS') then
            return 1;
        end if;

        select max(tasa_cambio) keep (dense_rank last order by fecha_vigencia)
          into v_tasa
          from tipo_cambio
         where moneda_origen = upper(trim(p_moneda))
           and moneda_destino = 'VES'
           and tipo_tasa = 'REAL'
           and fecha_vigencia < trunc(nvl(p_fecha, sysdate)) + 1;

        return v_tasa;
    end tasa_a_bs;

    -- Deja la factura en PARCIAL/PAGADA segun el saldo y refresca el resumen de
    -- la retencion que se declara (real, de los recibos activos). Si ya no queda
    -- ningun cobro vivo (se anularon todos), la factura vuelve a TIMBRADA.
    procedure actualiza_factura (p_id_factura in number) is
        v_saldo number;
        v_ret   number;
        v_comp  varchar2(20);
        v_cobros number;
    begin
        v_saldo := fn_saldo_factura(p_id_factura);

        select count(*),
               nvl(sum(retencion_iva_bs), 0),
               max(nro_comprobante_retencion) keep (
                   dense_rank first
                   order by case when nro_comprobante_retencion is not null then 0 else 1 end,
                            fecha_cobro, id_recibo)
          into v_cobros, v_ret, v_comp
          from recibos
         where id_factura = p_id_factura
           and estado = 'ACTIVO';

        update facturas set
               estado = case
                          when v_cobros = 0 then 'TIMBRADA'
                          when v_saldo <= 0.01 then 'PAGADA'
                          else 'PARCIAL'
                        end,
               retencion_iva_bs = v_ret,
               nro_comprobante_retencion = v_comp,
               fecha_modificacion = systimestamp,
               modificado_por = nvl(modificado_por, creado_por)
         where id_factura = p_id_factura;
    end actualiza_factura;

    ---------------------------------------------------------------------------
    -- Lo que la pantalla propone
    ---------------------------------------------------------------------------

    function fn_igtf_sugerido (
        p_id_factura in number,
        p_cod_moneda in varchar2,
        p_monto      in number
    ) return number is
        v_emp    number;
        v_spe    char(1);
        v_alic   number;
    begin
        if upper(trim(p_cod_moneda)) in ('VES', 'BS') then
            return 0;
        end if;

        -- El IGTF es una transaccion entre dos Sujetos Pasivos Especiales: la
        -- empresa (que lo percibe) y el cliente (que lo paga).
        select f.id_empresa,
               case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S'
                    then 'S' else 'N' end
          into v_emp, v_spe
          from facturas f
          join empresas e on e.id_empresa = f.id_empresa
          left join clientes c on c.id_cliente = f.id_cliente
         where f.id_factura = p_id_factura;

        if v_spe <> 'S' then
            return 0;
        end if;

        v_alic := fn_alicuota_igtf(v_emp);
        return round(nvl(p_monto, 0) * v_alic / 100, 2);
    exception
        when no_data_found then
            return 0;
    end fn_igtf_sugerido;

    function fn_retencion_sugerida (
        p_id_factura in number,
        p_monto      in number,
        p_cod_moneda in varchar2 default null
    ) return number is
        v_pct       number;
        v_total     number;
        v_tasa_doc  number;
        v_mon       varchar2(3);   -- moneda de la factura
        v_cobro     varchar2(3);   -- moneda del cobro
        v_tasa      number;
        v_monto_fac number;
        v_iva_bs    number;
    begin
        select nvl(porcentaje_retencion, 0), nvl(monto_total, 0), nvl(tipo_cambio, 1),
               upper(cod_moneda)
          into v_pct, v_total, v_tasa_doc, v_mon
          from facturas
         where id_factura = p_id_factura;

        if v_pct <= 0 or v_total <= 0 then
            return 0;
        end if;

        -- El monto del cobro se lleva a la moneda de la factura antes de prorratear:
        -- si no, pagar en bolivares una factura en dolares proponia una retencion
        -- cientos de veces mayor.
        v_cobro := upper(trim(nvl(p_cod_moneda, v_mon)));
        if v_cobro = v_mon then
            v_monto_fac := nvl(p_monto, 0);
        elsif v_cobro in ('VES', 'BS') then
            v_monto_fac := round(nvl(p_monto, 0) / nvl(v_tasa_doc, 1), 2);
        else
            v_tasa := nvl(tasa_a_bs(v_cobro, sysdate), 1);
            v_monto_fac := round(nvl(p_monto, 0) * v_tasa / nvl(v_tasa_doc, 1), 2);
        end if;

        -- El IVA de la factura en bolivares (fn_iva_retenido_bs con 100 %).
        v_iva_bs := fn_iva_retenido_bs(p_id_factura, 100, v_tasa_doc);

        -- Se prorratea a la parte de la factura que se esta cobrando.
        return round(v_iva_bs * least(v_monto_fac / v_total, 1) * v_pct / 100, 2);
    exception
        when no_data_found then
            return 0;
    end fn_retencion_sugerida;

    ---------------------------------------------------------------------------
    -- Registrar el cobro
    ---------------------------------------------------------------------------

    procedure prc_registrar_cobro (
        p_id_factura     in  number,
        p_fecha          in  date,
        p_id_forma_pago  in  number,
        p_cod_moneda     in  varchar2,
        p_monto          in  number,
        p_tasa           in  number   default null,
        p_retencion_iva_bs in number default 0,
        p_nro_comprobante  in varchar2 default null,
        p_referencia     in  varchar2 default null,
        p_aplica_igtf    in  varchar2 default null,
        p_usuario        in  varchar2,
        p_id_recibo      out number,
        p_id_cuenta      in  number   default null
    ) is
        v_emp      number;
        v_estado   varchar2(20);
        v_mon_doc  varchar2(3);
        v_tasa_doc number;
        v_saldo    number;
        v_moneda   varchar2(3);
        v_tasa     number;
        v_monto    number;
        v_mon_bs   number;
        v_mon_fac  number;
        v_tasa_fac number;
        v_spe      char(1);
        v_alic     number;
        v_aplica   char(1);
        v_igtf     number;
        v_igtf_bs  number;
        v_retencion number;
        v_comprobante varchar2(20);
        v_neto     number;
        v_fecha    date;
        v_fecha_emision date;
        v_iva_bs   number;
    begin
        if p_id_factura is null then
            raise_application_error(-20090, 'No se indico la factura que se esta cobrando.');
        end if;
        -- V6: el saldo a favor se usa desde la pantalla Cobro (prc_registrar_cobro_multiple)
        if p_id_forma_pago is not null then
            declare v_c varchar2(20);
            begin
                select max(codigo) into v_c from forma_pago where id_forma_pago = p_id_forma_pago;
                if v_c = 'SALDO_FAVOR' then
                    raise_application_error(-20090, 'El saldo a favor se usa desde la pantalla Cobro.');
                end if;
            end;
        end if;

        -- FOR UPDATE: dos cobros simultaneos sobre la misma factura tienen que
        -- hacer cola; si no, los dos leen el mismo saldo y la dejan en negativo.
        select f.id_empresa, f.estado, f.cod_moneda, nvl(f.tipo_cambio, 1),
               case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S'
                    then 'S' else 'N' end,
               f.fecha_emision
          into v_emp, v_estado, v_mon_doc, v_tasa_doc, v_spe, v_fecha_emision
          from facturas f
          join empresas e on e.id_empresa = f.id_empresa
          left join clientes c on c.id_cliente = f.id_cliente
         where f.id_factura = p_id_factura
           for update of f.id_factura;

        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Esa factura no es de una empresa suya.');
        end if;

        if v_estado not in ('TIMBRADA', 'PARCIAL') then
            raise_application_error(-20090,
                'La factura no se puede cobrar en estado ' || v_estado
                || case v_estado
                     when 'ANULADA' then ': esta anulada.'
                     when 'PAGADA' then ': ya esta pagada.'
                     else ': procesala antes de cobrarla.'
                   end);
        end if;

        v_fecha := trunc(nvl(p_fecha, sysdate));

        if v_fecha < trunc(nvl(v_fecha_emision, v_fecha)) then
            raise_application_error(-20092,
                'El cobro no puede ser anterior a la factura ('
                || to_char(v_fecha_emision, 'DD/MM/YYYY') || ').');
        end if;

        v_monto := round(nvl(p_monto, 0), 2);
        if v_monto <= 0 then
            raise_application_error(-20092, 'El monto del cobro debe ser mayor que cero.');
        end if;

        v_moneda := upper(trim(nvl(p_cod_moneda, v_mon_doc)));
        v_tasa := case
                    when v_moneda in ('VES', 'BS') then 1
                    else nvl(p_tasa, tasa_a_bs(v_moneda, v_fecha))
                  end;

        if v_tasa is null or v_tasa <= 0
           or (v_moneda not in ('VES', 'BS') and v_tasa = 1) then
            raise_application_error(-20093,
                'No hay una tasa de cambio valida para ' || v_moneda
                || ' al ' || to_char(v_fecha, 'DD/MM/YYYY') || '.');
        end if;

        v_mon_bs := round(v_monto * v_tasa, 2);

        -- Equivalente en la moneda de la factura: si es la misma moneda, el monto;
        -- si la factura es en bolivares, los bolivares; si no, con la tasa de la
        -- moneda de la factura el dia del cobro.
        if v_moneda = upper(v_mon_doc) then
            v_mon_fac := v_monto;
        elsif upper(v_mon_doc) in ('VES', 'BS') then
            v_mon_fac := v_mon_bs;
        else
            v_tasa_fac := tasa_a_bs(v_mon_doc, v_fecha);
            if v_tasa_fac is null or v_tasa_fac <= 0 then
                raise_application_error(-20093,
                    'No hay tasa para la moneda de la factura (' || v_mon_doc || ') al '
                    || to_char(v_fecha, 'DD/MM/YYYY') || '.');
            end if;
            v_mon_fac := round(v_mon_bs / v_tasa_fac, 2);
        end if;

        v_saldo := fn_saldo_factura(p_id_factura);
        if v_mon_fac > v_saldo + 0.01 then
            raise_application_error(-20094,
                'El cobro (' || to_char(v_mon_fac, 'FM999G999G990D00') || ' ' || v_mon_doc
                || ') supera el saldo de la factura ('
                || to_char(v_saldo, 'FM999G999G990D00') || ' ' || v_mon_doc || ').');
        end if;

        -- IGTF
        if p_aplica_igtf is null then
            v_aplica := case when v_moneda not in ('VES', 'BS') and v_spe = 'S' then 'S' else 'N' end;
        else
            v_aplica := case when upper(trim(p_aplica_igtf)) = 'S' then 'S' else 'N' end;
            if v_aplica = 'S' and (v_moneda in ('VES', 'BS') or v_spe <> 'S') then
                raise_application_error(-20093,
                    'El IGTF solo aplica a cobros en moneda extranjera entre dos Sujetos Pasivos Especiales.');
            end if;
        end if;

        if v_aplica = 'S' then
            v_alic := fn_alicuota_igtf(v_emp);
            if v_alic <= 0 then
                raise_application_error(-20093,
                    'La empresa no tiene alicuota de IGTF configurada para su pais.');
            end if;
            v_igtf := round(v_monto * v_alic / 100, 2);
            v_igtf_bs := round(v_igtf * v_tasa, 2);
        else
            v_igtf := 0;
            v_igtf_bs := 0;
        end if;

        -- Retencion de IVA: se teclea la del comprobante; si es mayor que cero el
        -- comprobante es obligatorio y de 14 digitos.
        v_retencion := round(nvl(p_retencion_iva_bs, 0), 2);
        if v_retencion < 0 then
            raise_application_error(-20092, 'La retencion no puede ser negativa.');
        end if;
        if v_retencion > 0 then
            if p_nro_comprobante is null then
                raise_application_error(-20081,
                    'Falta el numero del comprobante de retencion del cliente (14 digitos, AAAAMM + 8). '
                    || 'Escribelo en "N comprobante"; si el cliente no retuvo, deja la retencion en 0.');
            end if;
            if not regexp_like(trim(p_nro_comprobante), '^[0-9]{14}$') then
                raise_application_error(-20081,
                    'El comprobante de retencion del cliente debe tener 14 digitos (AAAAMM + 8).');
            end if;
            v_comprobante := trim(p_nro_comprobante);
        end if;

        -- La retencion se declara en bolivares; el neto va en la moneda del cobro.
        if v_retencion > 0 then
            v_iva_bs := fn_iva_retenido_bs(p_id_factura, 100, v_tasa_doc);
            if v_retencion > v_iva_bs * 1.01 then
                raise_application_error(-20092,
                    'La retencion (' || to_char(v_retencion, 'FM999G999G990D00')
                    || ' Bs) no puede pasar del IVA de la factura ('
                    || to_char(v_iva_bs, 'FM999G999G990D00') || ' Bs).');
            end if;
        end if;

        v_neto := round(v_monto - round(v_retencion / v_tasa, 2) + v_igtf, 2);

        -- 2026-11-25: el dinero entra a una caja o cuenta de la empresa (la principal
        -- si no se elige otra).
        insert into recibos (id_empresa, id_factura, fecha_cobro, id_forma_pago, cod_moneda,
                             tipo_cambio, monto_cobrado, monto_bs, monto_factura, aplica_igtf,
                             igtf_monto, igtf_bs, retencion_iva_bs, nro_comprobante_retencion,
                             monto_neto, referencia, conciliado, estado, creado_por, id_cuenta)
        values (v_emp, p_id_factura, v_fecha, p_id_forma_pago, v_moneda,
                v_tasa, v_monto, v_mon_bs, v_mon_fac, v_aplica,
                v_igtf, v_igtf_bs, v_retencion, v_comprobante,
                v_neto, p_referencia, 'N', 'ACTIVO', p_usuario,
                fn_cuenta_fondos(v_emp, p_id_cuenta))
        returning id_recibo into p_id_recibo;

        -- 2026-11-30 (V14): cabecera y forma del cobro, para que todo cobro tenga su COBRO.
        prc_crear_cobro_de_recibo(p_id_recibo, p_usuario);
        actualiza_factura(p_id_factura);
    end prc_registrar_cobro;

    ---------------------------------------------------------------------------
    -- Anular y conciliar
    ---------------------------------------------------------------------------

    procedure prc_anular_cobro (
        p_id_recibo in number,
        p_usuario   in varchar2
    ) is
        v_id_factura number;
        v_empresa    number;
        v_estado     varchar2(10);
        v_cobro      number;
    begin
        -- 2026-11-30 (V14): el recibo es una linea de un cobro; se anula el cobro entero.
        begin
            select id_cobro into v_cobro from recibos where id_recibo = p_id_recibo;
        exception
            when no_data_found then
                raise_application_error(-20095, 'Ese cobro no existe.');
        end;
        if v_cobro is not null then
            prc_anular(v_cobro, p_usuario);
            return;
        end if;
        select id_factura, id_empresa, estado
          into v_id_factura, v_empresa, v_estado
          from recibos
         where id_recibo = p_id_recibo;

        if not fn_usuario_empresa_valida(p_usuario, v_empresa) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;

        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro ya esta anulado.');
        end if;

        update recibos set
               estado = 'ANULADO',
               modificado_por = p_usuario,
               fecha_modificacion = systimestamp
         where id_recibo = p_id_recibo;

        actualiza_factura(v_id_factura);
    exception
        when no_data_found then
            raise_application_error(-20095, 'Ese cobro no existe.');
    end prc_anular_cobro;

    procedure prc_conciliar (
        p_id_recibo   in number,
        p_referencia  in varchar2,
        p_usuario     in varchar2 default null
    ) is
        v_empresa number;
        v_estado  varchar2(10);
    begin
        select id_empresa, estado into v_empresa, v_estado
          from recibos where id_recibo = p_id_recibo;

        if not fn_usuario_empresa_valida(nvl(p_usuario, v('APP_USER')), v_empresa) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;

        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro esta anulado: no se concilia.');
        end if;

        update recibos set
               conciliado = 'S',
               referencia = nvl(p_referencia, referencia),
               fecha_conciliacion = sysdate,
               fecha_modificacion = systimestamp
         where id_recibo = p_id_recibo;
        -- 2026-11-30 (V14): la conciliacion vive en la forma del cobro.
        update cobros_formas set conciliado = 'S', referencia = nvl(p_referencia, referencia),
               fecha_conciliacion = sysdate
         where id_cobro = (select id_cobro from recibos where id_recibo = p_id_recibo);
    exception
        when no_data_found then
            raise_application_error(-20095, 'Ese cobro no existe.');
    end prc_conciliar;

    ---------------------------------------------------------------------------
    -- V14/V15 (2026-11-30): cobro de varias facturas y con varias formas de pago
    ---------------------------------------------------------------------------

    -- Tasa de una moneda en Bs a una fecha (1 para bolivares). Error si no hay.
    function tasa_doc(p_moneda in varchar2, p_fecha in date) return number is
        v number;
    begin
        if upper(p_moneda) in ('VES', 'BS') then
            return 1;
        end if;
        v := tasa_a_bs(upper(p_moneda), p_fecha);
        if v is null or v <= 0 then
            raise_application_error(-20093, 'No hay una tasa de cambio valida para ' || p_moneda
                || ' al ' || to_char(p_fecha, 'DD/MM/YYYY') || '.');
        end if;
        return v;
    end tasa_doc;

    procedure prc_crear_cobro_de_recibo (
        p_id_recibo in number,
        p_usuario   in varchar2 default null
    ) is
        r        recibos%rowtype;
        v_cli    number;
        v_cobro  number;
        v_monto  number;
    begin
        select * into r from recibos where id_recibo = p_id_recibo for update;
        if r.id_cobro is not null then
            return;
        end if;
        select id_cliente into v_cli from facturas where id_factura = r.id_factura;

        insert into cobros (id_empresa, id_cliente, numero, fecha_cobro, observaciones, estado,
                            creado_por, fecha_creacion)
        values (r.id_empresa, v_cli, fn_asignar_folio(r.id_empresa, 'COBRO'), r.fecha_cobro,
                r.observaciones, r.estado, nvl(p_usuario, r.creado_por), r.fecha_creacion)
        returning id_cobro into v_cobro;

        -- El dinero entregado (sin IGTF) es el neto menos el IGTF: el neto ya descuenta la
        -- retencion. Si la retencion cubrio todo, no hay forma (no entro dinero).
        v_monto := round(nvl(r.monto_neto, 0) - nvl(r.igtf_monto, 0), 2);
        if v_monto > 0 then
            insert into cobros_formas (id_cobro, id_empresa, id_forma_pago, cod_moneda, tipo_cambio,
                                       monto, monto_bs, aplica_igtf, igtf_monto, igtf_bs, id_cuenta,
                                       referencia, conciliado, fecha_conciliacion, id_conciliacion,
                                       estado, id_recibo_origen, fecha_creacion)
            values (v_cobro, r.id_empresa, r.id_forma_pago, r.cod_moneda, r.tipo_cambio,
                    v_monto, round(v_monto * r.tipo_cambio, 2), r.aplica_igtf, r.igtf_monto, r.igtf_bs,
                    r.id_cuenta, r.referencia, r.conciliado, r.fecha_conciliacion, r.id_conciliacion,
                    r.estado, r.id_recibo, r.fecha_creacion);
        end if;

        update recibos set id_cobro = v_cobro where id_recibo = p_id_recibo;
    end prc_crear_cobro_de_recibo;

    procedure prc_registrar_cobro_multiple (
        p_id_cliente     in  number,
        p_fecha          in  date,
        p_documentos     in  clob,
        p_formas         in  clob,
        p_observaciones  in  varchar2 default null,
        p_usuario        in  varchar2,
        p_id_cobro       out number
    ) is
        v_emp       number;
        v_spe       char(1);
        v_fecha     date := trunc(nvl(p_fecha, sysdate));
        v_docs_bs   number := 0;
        v_ret_bs    number := 0;
        v_formas_bs number := 0;
        v_n_docs    number := 0;
        v_alic      number;
        v_primera   number;
        v_cuenta1   number;
        v_ref1      varchar2(60);
        v_vistas    varchar2(4000) := ',';
        v_favor     number := 0;
        v_codfp     varchar2(20);

        type t_doc is record (id_factura number, mon varchar2(3), tasa number, monto number, mon_bs number,
                              ret_iva number, comp_iva varchar2(20), ret_islr number, id_islr number,
                              comp_islr varchar2(20));
        type t_docs is table of t_doc index by pls_integer;
        d t_docs;
        type t_forma is record (id_forma number, mon varchar2(3), tasa number, monto number, mon_bs number,
                                aplica char(1), igtf number, igtf_bs number, id_cuenta number, ref varchar2(60));
        type t_formas is table of t_forma index by pls_integer;
        f t_formas;
        k pls_integer := 0;
    begin
        begin
            select c.id_empresa, case when nvl(e.es_spe, 'N') = 'S' and nvl(c.es_spe, 'N') = 'S' then 'S' else 'N' end
              into v_emp, v_spe
              from clientes c join empresas e on e.id_empresa = c.id_empresa
             where c.id_cliente = p_id_cliente;
        exception
            when no_data_found then
                raise_application_error(-20088, 'Elige el cliente del cobro.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Ese cliente no es de una empresa suya.');
        end if;

        -- ---------------------------------------------------------- documentos
        for x in (select jt.* from json_table(nvl(p_documentos, '[]'), '$[*]' columns (
                      id_factura number path '$.id_factura', monto number path '$.monto',
                      ret_iva number path '$.ret_iva', comp_iva varchar2(40) path '$.comp_iva',
                      ret_islr number path '$.ret_islr', id_concepto_islr number path '$.id_concepto_islr',
                      comp_islr varchar2(40) path '$.comp_islr')) jt) loop
            if nvl(x.monto, 0) <= 0 then
                continue;
            end if;
            if instr(v_vistas, ',' || x.id_factura || ',') > 0 then
                raise_application_error(-20088, 'Una factura aparece dos veces en el cobro.');
            end if;
            v_vistas := v_vistas || x.id_factura || ',';
            k := d.count + 1;
            declare
                v_cli number; v_emp_f number; v_est varchar2(20); v_emis date; v_folio varchar2(30);
                v_sub number; v_tc number; v_saldo number; v_iva_bs number;
            begin
                select f.id_cliente, f.id_empresa, f.estado, f.fecha_emision, f.folio_factura, f.cod_moneda,
                       f.subtotal, nvl(f.tipo_cambio, 1)
                  into v_cli, v_emp_f, v_est, v_emis, v_folio, d(k).mon, v_sub, v_tc
                  from facturas f where f.id_factura = x.id_factura
                   for update of f.id_factura;
                if v_cli <> p_id_cliente or v_emp_f <> v_emp then
                    raise_application_error(-20088, 'La factura ' || v_folio || ' no es de este cliente.');
                end if;
                if v_est not in ('TIMBRADA', 'PARCIAL') then
                    raise_application_error(-20090, 'La factura ' || v_folio || ' no se puede cobrar: esta ' || v_est || '.');
                end if;
                if v_fecha < trunc(v_emis) then
                    raise_application_error(-20092, 'El cobro no puede ser anterior a la factura ' || v_folio
                        || ' (' || to_char(v_emis, 'DD/MM/YYYY') || ').');
                end if;
                d(k).id_factura := x.id_factura;
                d(k).monto := round(x.monto, 2);
                v_saldo := fn_saldo_factura(x.id_factura);
                if d(k).monto > v_saldo + 0.01 then
                    raise_application_error(-20094, 'Lo abonado a la factura ' || v_folio || ' ('
                        || to_char(d(k).monto, 'FM999G999G990D00') || ' ' || d(k).mon || ') supera su saldo ('
                        || to_char(v_saldo, 'FM999G999G990D00') || ' ' || d(k).mon || ').');
                end if;
                d(k).tasa := tasa_doc(d(k).mon, v_fecha);
                d(k).mon_bs := round(d(k).monto * d(k).tasa, 2);

                -- retencion de IVA (como en el cobro simple)
                d(k).ret_iva := round(nvl(x.ret_iva, 0), 2);
                if d(k).ret_iva < 0 then
                    raise_application_error(-20092, 'La retencion no puede ser negativa.');
                end if;
                if d(k).ret_iva > 0 then
                    if not regexp_like(trim(x.comp_iva), '^[0-9]{14}$') then
                        raise_application_error(-20081, 'El comprobante de retencion de IVA de la factura ' || v_folio
                            || ' debe tener 14 digitos (AAAAMM + 8).');
                    end if;
                    v_iva_bs := fn_iva_retenido_bs(x.id_factura, 100, v_tc);
                    if d(k).ret_iva > v_iva_bs * 1.01 then
                        raise_application_error(-20092, 'La retencion de IVA de la factura ' || v_folio
                            || ' no puede pasar de su IVA (' || to_char(v_iva_bs, 'FM999G999G990D00') || ' Bs).');
                    end if;
                    d(k).comp_iva := trim(x.comp_iva);
                end if;

                -- retencion de ISLR (V15)
                d(k).ret_islr := round(nvl(x.ret_islr, 0), 2);
                if d(k).ret_islr < 0 then
                    raise_application_error(-20099, 'La retencion de ISLR no puede ser negativa.');
                end if;
                if d(k).ret_islr > 0 then
                    if x.id_concepto_islr is null then
                        raise_application_error(-20099, 'Indica el concepto de la retencion de ISLR de la factura ' || v_folio || '.');
                    end if;
                    if trim(x.comp_islr) is null then
                        raise_application_error(-20099, 'Falta el numero del comprobante de retencion de ISLR de la factura ' || v_folio || '.');
                    end if;
                    if d(k).ret_islr > round(nvl(v_sub, 0) * v_tc, 2) * 1.01 then
                        raise_application_error(-20099, 'La retencion de ISLR de la factura ' || v_folio
                            || ' no puede pasar de su base (' || to_char(round(v_sub * v_tc, 2), 'FM999G999G990D00') || ' Bs).');
                    end if;
                    d(k).id_islr := x.id_concepto_islr;
                    d(k).comp_islr := substr(trim(x.comp_islr), 1, 20);
                end if;
                if d(k).ret_iva + d(k).ret_islr > d(k).mon_bs + 0.01 then
                    raise_application_error(-20092, 'Las retenciones de la factura ' || v_folio || ' superan lo abonado.');
                end if;
            exception
                when no_data_found then
                    raise_application_error(-20088, 'Una de las facturas del cobro no existe.');
            end;
            v_docs_bs := v_docs_bs + d(k).mon_bs;
            v_ret_bs := v_ret_bs + d(k).ret_iva + d(k).ret_islr;
        end loop;
        if d.count = 0 then
            raise_application_error(-20088, 'Indica al menos una factura con el monto que se abona.');
        end if;

        -- ---------------------------------------------------------- formas de cobro
        for x in (select jt.* from json_table(nvl(p_formas, '[]'), '$[*]' columns (
                      id_forma_pago number path '$.id_forma_pago', moneda varchar2(10) path '$.moneda',
                      tasa number path '$.tasa', monto number path '$.monto',
                      aplica_igtf varchar2(5) path '$.aplica_igtf', id_cuenta number path '$.id_cuenta',
                      referencia varchar2(60) path '$.referencia')) jt) loop
            if nvl(x.monto, 0) <= 0 then
                continue;
            end if;
            k := f.count + 1;
            f(k).id_forma := x.id_forma_pago;
            f(k).mon := upper(trim(nvl(x.moneda, 'VES')));
            -- V6 (2026-12-01): «saldo a favor del cliente» paga con lo que le sobro en cobros anteriores.
            -- No entra dinero: va en Bs, sin IGTF y sin caja o banco.
            v_codfp := null;
            if x.id_forma_pago is not null then
                select max(codigo) into v_codfp from forma_pago where id_forma_pago = x.id_forma_pago;
            end if;
            if v_codfp = 'SALDO_FAVOR' then
                f(k).mon := 'VES';
                f(k).tasa := 1;
                f(k).monto := round(x.monto, 2);
                f(k).mon_bs := f(k).monto;
                f(k).aplica := 'N';
                f(k).igtf := 0;
                f(k).igtf_bs := 0;
                f(k).id_cuenta := null;
                f(k).ref := x.referencia;
                v_favor := v_favor + f(k).mon_bs;
                v_formas_bs := v_formas_bs + f(k).mon_bs;
                continue;
            end if;
            f(k).tasa := case when f(k).mon in ('VES', 'BS') then 1
                              else nvl(nullif(x.tasa, 0), tasa_doc(f(k).mon, v_fecha)) end;
            if f(k).mon not in ('VES', 'BS') and f(k).tasa = 1 then
                raise_application_error(-20093, 'No hay una tasa de cambio valida para ' || f(k).mon || '.');
            end if;
            f(k).monto := round(x.monto, 2);
            f(k).mon_bs := round(f(k).monto * f(k).tasa, 2);
            if x.aplica_igtf is null then
                f(k).aplica := case when f(k).mon not in ('VES', 'BS') and v_spe = 'S' then 'S' else 'N' end;
            else
                f(k).aplica := case when upper(trim(x.aplica_igtf)) = 'S' then 'S' else 'N' end;
                if f(k).aplica = 'S' and (f(k).mon in ('VES', 'BS') or v_spe <> 'S') then
                    raise_application_error(-20093,
                        'El IGTF solo aplica a cobros en moneda extranjera entre dos Sujetos Pasivos Especiales.');
                end if;
            end if;
            if f(k).aplica = 'S' then
                v_alic := fn_alicuota_igtf(v_emp);
                f(k).igtf := round(f(k).monto * v_alic / 100, 2);
                f(k).igtf_bs := round(f(k).igtf * f(k).tasa, 2);
            else
                f(k).igtf := 0;
                f(k).igtf_bs := 0;
            end if;
            f(k).id_cuenta := fn_cuenta_fondos(v_emp, x.id_cuenta);
            f(k).ref := x.referencia;
            v_formas_bs := v_formas_bs + f(k).mon_bs;
        end loop;

        if v_favor > 0 and v_favor > fn_saldo_favor_cliente(p_id_cliente) + 0.01 then
            raise_application_error(-20098, 'El cliente solo tiene '
                || to_char(fn_saldo_favor_cliente(p_id_cliente), 'FM999G999G999G990D00') || ' Bs de saldo a favor.');
        end if;

        -- ---------------------------------------------------------- cuadre
        if v_formas_bs + v_ret_bs < v_docs_bs - 0.01 then
            raise_application_error(-20098, 'Falta dinero: lo abonado a las facturas es '
                || to_char(v_docs_bs, 'FM999G999G999G990D00') || ' Bs y las formas de cobro mas las retenciones suman '
                || to_char(v_formas_bs + v_ret_bs, 'FM999G999G999G990D00') || ' Bs (faltan '
                || to_char(v_docs_bs - v_formas_bs - v_ret_bs, 'FM999G999G999G990D00') || ' Bs).');
        end if;

        insert into cobros (id_empresa, id_cliente, numero, fecha_cobro, observaciones, saldo_favor_bs,
                            estado, creado_por)
        values (v_emp, p_id_cliente, fn_asignar_folio(v_emp, 'COBRO'), v_fecha, p_observaciones,
                greatest(round(v_formas_bs + v_ret_bs - v_docs_bs, 2), 0), 'ACTIVO', p_usuario)
        returning id_cobro into p_id_cobro;

        if f.count > 0 then
            v_primera := f(1).id_forma;
            v_cuenta1 := f(1).id_cuenta;
            v_ref1 := f(1).ref;
        end if;
        for i in 1 .. f.count loop
            insert into cobros_formas (id_cobro, id_empresa, id_forma_pago, cod_moneda, tipo_cambio, monto,
                                       monto_bs, aplica_igtf, igtf_monto, igtf_bs, id_cuenta, referencia,
                                       conciliado, estado)
            values (p_id_cobro, v_emp, f(i).id_forma, f(i).mon, f(i).tasa, f(i).monto, f(i).mon_bs,
                    f(i).aplica, f(i).igtf, f(i).igtf_bs, f(i).id_cuenta, f(i).ref, 'N', 'ACTIVO');
        end loop;

        -- Una linea (recibo) por factura. Las columnas de dinero del recibo quedan en la moneda de la
        -- factura (lo abonado); el dinero que entra esta en COBROS_FORMAS.
        for i in 1 .. d.count loop
            insert into recibos (id_empresa, id_factura, fecha_cobro, id_forma_pago, cod_moneda, tipo_cambio,
                                 monto_cobrado, monto_bs, monto_factura, aplica_igtf, igtf_monto, igtf_bs,
                                 retencion_iva_bs, nro_comprobante_retencion, retencion_islr_bs, id_concepto_islr,
                                 nro_comprobante_islr, monto_neto, referencia, conciliado, estado, creado_por,
                                 id_cuenta, id_cobro, observaciones)
            values (v_emp, d(i).id_factura, v_fecha, v_primera, d(i).mon, d(i).tasa,
                    d(i).monto, d(i).mon_bs, d(i).monto, 'N', 0, 0,
                    d(i).ret_iva, d(i).comp_iva, d(i).ret_islr, d(i).id_islr,
                    d(i).comp_islr, round(d(i).monto - (d(i).ret_iva + d(i).ret_islr) / d(i).tasa, 2), v_ref1,
                    'N', 'ACTIVO', p_usuario, v_cuenta1, p_id_cobro, p_observaciones);
            actualiza_factura(d(i).id_factura);
        end loop;
    end prc_registrar_cobro_multiple;

    procedure prc_anular (
        p_id_cobro in number,
        p_usuario  in varchar2
    ) is
        v_emp    number;
        v_estado varchar2(10);
        v_n      number;
    begin
        begin
            select id_empresa, estado into v_emp, v_estado from cobros where id_cobro = p_id_cobro for update;
        exception
            when no_data_found then
                raise_application_error(-20095, 'Ese cobro no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20003, 'Ese cobro no es de una empresa suya.');
        end if;
        if v_estado = 'ANULADO' then
            raise_application_error(-20095, 'Ese cobro ya esta anulado.');
        end if;
        -- V6: si dejo saldo a favor y ese saldo ya se uso en otro cobro, no se puede anular primero este
        declare v_fav number; v_cli number;
        begin
            select saldo_favor_bs, id_cliente into v_fav, v_cli from cobros where id_cobro = p_id_cobro;
            if v_fav > 0 and fn_saldo_favor_cliente(v_cli) < v_fav - 0.01 then
                raise_application_error(-20095, 'El saldo a favor de este cobro ya se uso en otro cobro: '
                    || 'anula primero el cobro que lo uso.');
            end if;
        end;
        -- Solo bloquea una conciliacion bancaria CERRADA: anularlo descuadraria un periodo que ya
        -- cuadro con el banco. La marca simple de «conciliado» o una conciliacion abierta no impiden.
        select count(*) into v_n from cobros_formas f join conciliaciones c on c.id_conciliacion = f.id_conciliacion
         where f.id_cobro = p_id_cobro and f.estado = 'ACTIVO' and c.estado = 'CERRADA';
        if v_n > 0 then
            raise_application_error(-20095, 'El cobro esta en una conciliacion bancaria cerrada: no se puede anular.');
        end if;
        -- si estaba en una conciliacion abierta, sale de ella
        update cobros_formas set id_conciliacion = null, conciliado = 'N', fecha_conciliacion = null
         where id_cobro = p_id_cobro and id_conciliacion is not null;
        update cobros set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = systimestamp
         where id_cobro = p_id_cobro;
        update cobros_formas set estado = 'ANULADO' where id_cobro = p_id_cobro;
        for r in (select id_recibo, id_factura from recibos where id_cobro = p_id_cobro and estado = 'ACTIVO') loop
            update recibos set estado = 'ANULADO', modificado_por = p_usuario, fecha_modificacion = systimestamp
             where id_recibo = r.id_recibo;
            actualiza_factura(r.id_factura);
        end loop;
    end prc_anular;

end pkg_cobros;
/

create or replace package body pkg_conciliacion as

    function fn_importe(p_monto in number, p_moneda in varchar2, p_tc in number,
                        p_fecha in date, p_moneda_cuenta in varchar2) return number is
        v_t number;
    begin
        if upper(nvl(p_moneda, '#')) = upper(nvl(p_moneda_cuenta, '#')) then
            return nvl(p_monto, 0);
        end if;
        -- otra moneda: a bolivares con la tasa del movimiento y de ahi a la de la cuenta
        v_t := nvl(fn_tasa_ves(trunc(p_fecha), upper(p_moneda_cuenta)), 0);
        if upper(p_moneda_cuenta) in ('VES', 'BS') then
            v_t := 1;
        end if;
        if v_t = 0 then
            return 0;
        end if;
        return round(nvl(p_monto, 0) * nvl(p_tc, 1) / v_t, 2);
    end fn_importe;

    -- La conciliacion, validada contra la empresa del usuario. Bloquea la fila.
    function lee(p_id in number, p_usuario in varchar2) return conciliaciones%rowtype is
        r conciliaciones%rowtype;
    begin
        begin
            select * into r from conciliaciones where id_conciliacion = p_id for update;
        exception
            when no_data_found then
                raise_application_error(-20173, 'La conciliacion no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, r.id_empresa) then
            raise_application_error(-20173, 'La conciliacion es de otra empresa.');
        end if;
        return r;
    end lee;

    function fn_abrir(p_id_cuenta in number, p_desde in date, p_hasta in date,
                      p_usuario in varchar2) return number is
        v_emp   number;
        v_n     number;
        v_ult   date;
        v_saldo number;
        v_id    number;
    begin
        begin
            select id_empresa into v_emp from cuentas_fondos where id_cuenta = p_id_cuenta;
        exception
            when no_data_found then
                raise_application_error(-20173, 'La caja o cuenta no existe.');
        end;
        if not fn_usuario_empresa_valida(p_usuario, v_emp) then
            raise_application_error(-20173, 'La caja o cuenta es de otra empresa.');
        end if;
        if p_desde is null or p_hasta is null or p_desde > p_hasta then
            raise_application_error(-20171, 'Indica un periodo valido: desde no puede ser mayor que hasta.');
        end if;
        select count(*) into v_n from conciliaciones
         where id_cuenta = p_id_cuenta and estado = 'ABIERTA';
        if v_n > 0 then
            raise_application_error(-20170,
                'Ya hay una conciliacion abierta para esta cuenta: cierrala o anulala antes.');
        end if;
        select max(hasta) into v_ult from conciliaciones
         where id_cuenta = p_id_cuenta and estado = 'CERRADA';
        if v_ult is not null and trunc(p_desde) <= v_ult then
            raise_application_error(-20171,
                'El periodo pisa el ultimo cierre (hasta el ' || to_char(v_ult, 'DD/MM/YYYY')
                || '): empieza despues de esa fecha.');
        end if;
        select max(saldo_banco) keep (dense_rank last order by hasta, id_conciliacion)
          into v_saldo
          from conciliaciones
         where id_cuenta = p_id_cuenta and estado = 'CERRADA';
        -- 2026-11-26: la primera conciliacion arranca con el saldo inicial de la cuenta
        -- (el que tenia antes de usar Synpex), no en cero.
        if v_saldo is null then
            select nvl(saldo_inicial, 0) into v_saldo from cuentas_fondos where id_cuenta = p_id_cuenta;
        end if;

        insert into conciliaciones (id_empresa, id_cuenta, desde, hasta, saldo_inicial, estado, creado_por)
        values (v_emp, p_id_cuenta, trunc(p_desde), trunc(p_hasta), nvl(v_saldo, 0), 'ABIERTA', p_usuario)
        returning id_conciliacion into v_id;
        return v_id;
    end fn_abrir;

    procedure prc_marcar(p_id_conciliacion in number, p_json in clob, p_usuario in varchar2) is
        r conciliaciones%rowtype;
    begin
        r := lee(p_id_conciliacion, p_usuario);
        if r.estado <> 'ABIERTA' then
            raise_application_error(-20174, 'La conciliacion esta ' || r.estado || ': no se puede cambiar.');
        end if;
        for m in (select jt.t, jt.id, jt.ok
                    from json_table(nvl(p_json, '[]'), '$[*]'
                         columns (t varchar2(1) path '$.t', id number path '$.id', ok number path '$.ok')) jt) loop
            if m.t = 'R' then
                -- 2026-11-30 (V14): una entrada es una forma de cobro (COBROS_FORMAS), no un recibo.
                update cobros_formas x set x.conciliado = case when m.ok = 1 then 'S' else 'N' end,
                       x.fecha_conciliacion = case when m.ok = 1 then nvl(x.fecha_conciliacion, sysdate) end,
                       x.id_conciliacion = case when m.ok = 1 then p_id_conciliacion end
                 where x.id_cobro_forma = m.id
                   and x.id_cuenta = r.id_cuenta
                   and x.estado = 'ACTIVO'
                   and (x.id_conciliacion is null or x.id_conciliacion = p_id_conciliacion);
            elsif m.t = 'P' then
                update pagos y set y.conciliado = case when m.ok = 1 then 'S' else 'N' end,
                       y.fecha_conciliacion = case when m.ok = 1 then nvl(y.fecha_conciliacion, sysdate) end,
                       y.id_conciliacion = case when m.ok = 1 then p_id_conciliacion end
                 where y.id_pago = m.id
                   and y.id_cuenta = r.id_cuenta
                   and y.estado = 'ACTIVO'
                   and (y.id_conciliacion is null or y.id_conciliacion = p_id_conciliacion);
            end if;
        end loop;
    end prc_marcar;

    function fn_saldo_sistema(p_id_conciliacion in number) return number is
        v_ini number;
        v_mon varchar2(3);
        v_ent number;
        v_sal number;
    begin
        select c.saldo_inicial, f.cod_moneda into v_ini, v_mon
          from conciliaciones c join cuentas_fondos f on f.id_cuenta = c.id_cuenta
         where c.id_conciliacion = p_id_conciliacion;
        select nvl(sum(fn_importe(x.monto + nvl(x.igtf_monto, 0), x.cod_moneda, x.tipo_cambio, c.fecha_cobro, v_mon)), 0)
          into v_ent from cobros_formas x join cobros c on c.id_cobro = x.id_cobro
         where x.id_conciliacion = p_id_conciliacion and x.estado = 'ACTIVO';
        select nvl(sum(fn_importe(y.monto + nvl(y.igtf_monto, 0), y.cod_moneda, y.tipo_cambio, y.fecha_pago, v_mon)), 0)
          into v_sal from pagos y
         where y.id_conciliacion = p_id_conciliacion and y.estado = 'ACTIVO';
        return round(nvl(v_ini, 0) + v_ent - v_sal, 2);
    end fn_saldo_sistema;

    procedure prc_cerrar(p_id_conciliacion in number, p_saldo_banco in number, p_usuario in varchar2) is
        r     conciliaciones%rowtype;
        v_sis number;
        v_dif number;
    begin
        r := lee(p_id_conciliacion, p_usuario);
        if r.estado <> 'ABIERTA' then
            raise_application_error(-20174, 'La conciliacion ya esta ' || r.estado || '.');
        end if;
        if p_saldo_banco is null then
            raise_application_error(-20172, 'Escribe el saldo segun el banco (el del extracto al cierre del periodo).');
        end if;
        v_sis := fn_saldo_sistema(p_id_conciliacion);
        v_dif := round(p_saldo_banco - v_sis, 2);
        if abs(v_dif) > 0.01 then
            raise_application_error(-20172,
                'No cuadra: el banco dice ' || to_char(p_saldo_banco, 'FM999G999G999G990D00')
                || ' y el sistema ' || to_char(v_sis, 'FM999G999G999G990D00')
                || ' (diferencia ' || to_char(v_dif, 'FM999G999G999G990D00')
                || '). Revisa los movimientos marcados.');
        end if;
        update conciliaciones c set c.estado = 'CERRADA', c.saldo_banco = p_saldo_banco, c.saldo_sistema = v_sis,
               c.diferencia = v_dif, c.cerrado_por = p_usuario, c.fecha_cierre = sysdate
         where c.id_conciliacion = p_id_conciliacion;
    end prc_cerrar;

    procedure prc_anular(p_id_conciliacion in number, p_usuario in varchar2) is
        r conciliaciones%rowtype;
    begin
        r := lee(p_id_conciliacion, p_usuario);
        if r.estado <> 'ABIERTA' then
            raise_application_error(-20174, 'Solo se anula una conciliacion abierta (esta ' || r.estado || ').');
        end if;
        update cobros_formas x set x.conciliado = 'N', x.fecha_conciliacion = null, x.id_conciliacion = null
         where x.id_conciliacion = p_id_conciliacion;
        update pagos y set y.conciliado = 'N', y.fecha_conciliacion = null, y.id_conciliacion = null
         where y.id_conciliacion = p_id_conciliacion;
        update conciliaciones c set c.estado = 'ANULADA' where c.id_conciliacion = p_id_conciliacion;
    end prc_anular;

end pkg_conciliacion;
/

create or replace package body pkg_contabilidad as

    g_purgando boolean := false;
    g_interno  boolean := false;   -- el lote reversa asientos automaticos (fn_reversar lo permite)
    -- lineas del asiento automatico en construccion (lote de la fase 4)
    type t_lin is record (id_cta number, debe number, haber number, descr varchar2(400),
                          mon varchar2(3), monto number, tasa number, tt varchar2(1), idt number);
    type t_lins is table of t_lin index by pls_integer;
    g_l t_lins;

    procedure valida_empresa(p_usuario in varchar2, p_id_empresa in number) is
    begin
        if not fn_usuario_empresa_valida(p_usuario, p_id_empresa) then
            raise_application_error(-20190, 'No tiene acceso a la empresa indicada.');
        end if;
    end valida_empresa;

    -- El asiento, bloqueado y validado contra la empresa del usuario.
    function lee_asiento(p_id_asiento in number, p_usuario in varchar2) return ctb_asientos%rowtype is
        r ctb_asientos%rowtype;
    begin
        begin
            select * into r from ctb_asientos where id_asiento = p_id_asiento for update;
        exception
            when no_data_found then
                raise_application_error(-20190, 'El asiento no existe.');
        end;
        valida_empresa(p_usuario, r.id_empresa);
        return r;
    end lee_asiento;

    -- Codigo del padre: '1.1.1.20.010' -> '1.1.1.20.' ; '1.1.1.20.' -> '1.1.1.' ; '1.' -> null
    function codigo_padre(p_codigo in varchar2) return varchar2 is
        v varchar2(30) := rtrim(p_codigo, '.');
        i pls_integer;
    begin
        i := instr(v, '.', -1);
        if i = 0 then
            return null;
        end if;
        return substr(v, 1, i);
    end codigo_padre;

    function fn_instalar_plan(p_id_empresa in number, p_usuario in varchar2) return number is
        v_pais  empresas.cod_pais%type;
        v_n     number := 0;
        v_padre number;
        v_id    number;
        v_cp    varchar2(30);
    begin
        valida_empresa(p_usuario, p_id_empresa);
        select cod_pais into v_pais from empresas where id_empresa = p_id_empresa;
        select count(*) into v_id from ctb_plantilla_cuentas where cod_pais = v_pais;
        if v_id = 0 then
            raise_application_error(-20180, 'No hay plantilla de plan de cuentas para el pais ' || v_pais || '.');
        end if;

        -- los padres primero (por nivel), para enlazar id_padre
        for r in (select p.codigo, p.nombre, p.origen, p.naturaleza, p.codigo_agrupador_sat,
                         regexp_count(rtrim(p.codigo, '.'), '\.') + 1 nivel
                    from ctb_plantilla_cuentas p
                   where p.cod_pais = v_pais
                     and not exists (select 1 from ctb_cuentas c
                                      where c.id_empresa = p_id_empresa and c.codigo = p.codigo)
                   order by regexp_count(rtrim(p.codigo, '.'), '\.'), p.codigo) loop
            v_padre := null;
            v_cp := codigo_padre(r.codigo);
            if v_cp is not null then
                begin
                    select id_cuenta_ctb into v_padre from ctb_cuentas
                     where id_empresa = p_id_empresa and codigo = v_cp;
                exception
                    when no_data_found then
                        v_padre := null;
                end;
            end if;
            insert into ctb_cuentas (id_empresa, codigo, nombre, nivel, id_padre, tipo, naturaleza,
                                     acepta_movimiento, origen, creado_por, codigo_agrupador_sat)
            values (p_id_empresa, r.codigo, r.nombre, r.nivel, v_padre,
                    case substr(r.codigo, 1, 1)
                        when '1' then 'ACTIVO' when '2' then 'PASIVO' when '3' then 'PATRIMONIO'
                        when '4' then 'INGRESO' when '5' then 'COSTO' else 'GASTO' end,
                    nvl(r.naturaleza, case when substr(r.codigo, 1, 1) in ('1', '5', '6') then 'D' else 'H' end),
                    case when r.codigo like '%.' then 'N' else 'S' end,
                    r.origen, p_usuario, r.codigo_agrupador_sat);
            v_n := v_n + 1;
        end loop;

        insert into ctb_mapeo (id_empresa, concepto, id_cuenta_ctb, descripcion)
        select p_id_empresa, m.concepto, c.id_cuenta_ctb, m.descripcion
          from ctb_plantilla_mapeo m
          join ctb_cuentas c on c.id_empresa = p_id_empresa and c.codigo = m.codigo
         where m.cod_pais = v_pais
           and not exists (select 1 from ctb_mapeo x
                            where x.id_empresa = p_id_empresa and x.concepto = m.concepto);

        for f in (select id_cuenta from cuentas_fondos
                   where id_empresa = p_id_empresa and id_cuenta_ctb is null) loop
            v_id := fn_cuenta_fondo(f.id_cuenta, p_usuario);
            v_n := v_n + 1;
        end loop;
        return v_n;
    exception
        when no_data_found then
            raise_application_error(-20190, 'La empresa no existe.');
    end fn_instalar_plan;

    function fn_cuenta(p_id_empresa in number, p_concepto in varchar2) return number is
        v_id number;
    begin
        select id_cuenta_ctb into v_id from ctb_mapeo
         where id_empresa = p_id_empresa and concepto = upper(p_concepto);
        return v_id;
    exception
        when no_data_found then
            raise_application_error(-20181,
                'Falta asignar la cuenta contable del concepto ' || upper(p_concepto) || '.');
    end fn_cuenta;

    function fn_cuenta_fondo(p_id_cuenta in number, p_usuario in varchar2) return number is
        f       cuentas_fondos%rowtype;
        g       ctb_cuentas%rowtype;
        v_local varchar2(3);
        v_suf   number;
        v_id    number;
    begin
        select * into f from cuentas_fondos where id_cuenta = p_id_cuenta for update;
        valida_empresa(p_usuario, f.id_empresa);
        if f.id_cuenta_ctb is not null then
            return f.id_cuenta_ctb;
        end if;
        select max(pa.moneda_local) into v_local
          from empresas e left join paises pa on pa.cod_pais = e.cod_pais
         where e.id_empresa = f.id_empresa;
        select * into g from ctb_cuentas
         where id_cuenta_ctb = fn_cuenta(f.id_empresa,
                   case when f.tipo = 'CAJA' then 'GRUPO_CAJA'
                        when f.cod_moneda = nvl(v_local, f.cod_moneda) then 'GRUPO_BANCO_VES'
                        else 'GRUPO_BANCO_DIVISA' end);
        select nvl(max(to_number(substr(codigo, length(g.codigo) + 1))), 0) + 10 into v_suf
          from ctb_cuentas
         where id_padre = g.id_cuenta_ctb
           and regexp_like(substr(codigo, length(g.codigo) + 1), '^[0-9]+$');
        -- la subcuenta hereda el codigo agrupador del SAT de su grupo (Mexico: 101.01 / 102.01)
        insert into ctb_cuentas (id_empresa, codigo, nombre, nivel, id_padre, tipo, naturaleza,
                                 acepta_movimiento, origen, creado_por, codigo_agrupador_sat)
        values (f.id_empresa, g.codigo || lpad(v_suf, 3, '0'),
                substr(upper(f.nombre) || ' (' || f.cod_moneda || ')', 1, 150),
                g.nivel + 1, g.id_cuenta_ctb, g.tipo, g.naturaleza, 'S', 'EMPRESA', p_usuario,
                g.codigo_agrupador_sat)
        returning id_cuenta_ctb into v_id;
        update cuentas_fondos set id_cuenta_ctb = v_id where id_cuenta = p_id_cuenta;
        return v_id;
    exception
        when no_data_found then
            raise_application_error(-20190, 'La caja o banco no existe.');
    end fn_cuenta_fondo;

    function fn_periodo_abierto(p_id_empresa in number, p_fecha in date) return varchar2 is
        v_estado ctb_periodos.estado%type;
    begin
        select max(estado) into v_estado from ctb_periodos
         where id_empresa = p_id_empresa
           and anio = extract(year from p_fecha) and mes = extract(month from p_fecha);
        return case when nvl(v_estado, 'ABIERTO') = 'ABIERTO' then 'S' else 'N' end;
    end fn_periodo_abierto;

    function fn_fecha_contable(p_id_empresa in number, p_fecha in date) return date is
        v_f date := trunc(nvl(p_fecha, sysdate));
    begin
        for i in 1 .. 36 loop
            if fn_periodo_abierto(p_id_empresa, v_f) = 'S' then
                return v_f;
            end if;
            v_f := add_months(trunc(v_f, 'MM'), 1);
        end loop;
        raise_application_error(-20184, 'No hay un periodo contable abierto despues de esa fecha.');
    end fn_fecha_contable;

    procedure prc_guardar_cuenta(p_id_empresa in number, p_codigo in varchar2, p_nombre in varchar2,
                                 p_estado in varchar2, p_usuario in varchar2) is
        v_cod varchar2(30) := trim(p_codigo);
        v_nom varchar2(150) := upper(trim(p_nombre));
        v_cp  varchar2(30);
        g     ctb_cuentas%rowtype;
        v_n   number;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        if v_cod is null or not regexp_like(v_cod, '^[0-9]+(\.[0-9]+)*\.?$') or v_nom is null then
            raise_application_error(-20191, 'Indica un codigo valido (por ejemplo 6.1.1.40.950) y el nombre de la cuenta.');
        end if;
        if nvl(p_estado, 'ACTIVO') not in ('ACTIVO', 'INACTIVO') then
            raise_application_error(-20191, 'Estado de cuenta invalido.');
        end if;
        select count(*) into v_n from ctb_cuentas where id_empresa = p_id_empresa and codigo = v_cod;
        if v_n > 0 then
            update ctb_cuentas set nombre = v_nom, estado = nvl(p_estado, 'ACTIVO')
             where id_empresa = p_id_empresa and codigo = v_cod;
            return;
        end if;
        v_cp := codigo_padre(v_cod);
        begin
            select * into g from ctb_cuentas
             where id_empresa = p_id_empresa and codigo = v_cp and acepta_movimiento = 'N';
        exception
            when no_data_found then
                raise_application_error(-20191, 'El grupo ' || nvl(v_cp, '(ninguno)') ||
                    ' no existe: crea primero el grupo (codigo terminado en punto).');
        end;
        insert into ctb_cuentas (id_empresa, codigo, nombre, nivel, id_padre, tipo, naturaleza,
                                 acepta_movimiento, estado, origen, creado_por)
        values (p_id_empresa, v_cod, v_nom, g.nivel + 1, g.id_cuenta_ctb, g.tipo, g.naturaleza,
                case when v_cod like '%.' then 'N' else 'S' end, nvl(p_estado, 'ACTIVO'), 'EMPRESA', p_usuario);
    end prc_guardar_cuenta;

    procedure prc_asignar_concepto(p_id_empresa in number, p_concepto in varchar2,
                                   p_id_cuenta_ctb in number, p_usuario in varchar2) is
        v_con varchar2(40) := upper(trim(p_concepto));
        v_n   number;
        c     ctb_cuentas%rowtype;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        select count(*) into v_n from ctb_mapeo where id_empresa = p_id_empresa and concepto = v_con;
        if v_n = 0 then
            raise_application_error(-20191, 'Concepto contable desconocido: ' || v_con || '.');
        end if;
        begin
            select * into c from ctb_cuentas
             where id_cuenta_ctb = p_id_cuenta_ctb and id_empresa = p_id_empresa and estado = 'ACTIVO';
        exception
            when no_data_found then
                raise_application_error(-20183, 'La cuenta no es de la empresa o esta inactiva.');
        end;
        if substr(v_con, 1, 6) = 'GRUPO_' and c.acepta_movimiento = 'S' then
            raise_application_error(-20183, 'Este concepto necesita una cuenta de grupo (codigo terminado en punto).');
        elsif substr(v_con, 1, 6) <> 'GRUPO_' and c.acepta_movimiento = 'N' then
            raise_application_error(-20183, 'Este concepto necesita una cuenta que acepte movimiento, no un grupo.');
        end if;
        update ctb_mapeo set id_cuenta_ctb = p_id_cuenta_ctb where id_empresa = p_id_empresa and concepto = v_con;
    end prc_asignar_concepto;

    procedure prc_guardar_asiento(p_id_asiento in out number,
                                  p_id_empresa in number,
                                  p_fecha      in date,
                                  p_concepto   in varchar2,
                                  p_lineas     in clob,
                                  p_usuario    in varchar2) is
        r     ctb_asientos%rowtype;
        v_lin number := 0;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        if p_fecha is null or trim(p_concepto) is null then
            raise_application_error(-20191, 'El asiento necesita fecha y concepto.');
        end if;
        if fn_periodo_abierto(p_id_empresa, p_fecha) = 'N' then
            raise_application_error(-20184, 'El periodo ' || to_char(p_fecha, 'MM/YYYY') || ' esta cerrado.');
        end if;

        if p_id_asiento is null then
            insert into ctb_asientos (id_empresa, anio, mes, fecha, concepto, origen, estado, creado_por)
            values (p_id_empresa, extract(year from p_fecha), extract(month from p_fecha), trunc(p_fecha),
                    substr(trim(p_concepto), 1, 400), 'MANUAL', 'BORRADOR', p_usuario)
            returning id_asiento into p_id_asiento;
        else
            r := lee_asiento(p_id_asiento, p_usuario);
            if r.estado <> 'BORRADOR' then
                raise_application_error(-20182, 'El asiento esta ' || r.estado || ': no se modifica, se corrige con un reverso.');
            end if;
            if r.id_empresa <> p_id_empresa or r.origen <> 'MANUAL' then
                raise_application_error(-20190, 'El asiento no es un asiento manual de esta empresa.');
            end if;
            delete from ctb_asiento_det where id_asiento = p_id_asiento;
            update ctb_asientos set fecha = trunc(p_fecha), anio = extract(year from p_fecha), mes = extract(month from p_fecha),
                   concepto = substr(trim(p_concepto), 1, 400)
             where id_asiento = p_id_asiento;
        end if;

        for l in (select j.id_cta, round(nvl(j.debe, 0), 2) debe, round(nvl(j.haber, 0), 2) haber, j.descr
                    from json_table(nvl(p_lineas, '[]'), '$[*]'
                           columns (id_cta number path '$.id',
                                    debe   number path '$.debe',
                                    haber  number path '$.haber',
                                    descr  varchar2(400) path '$.desc')) j) loop
            if l.debe = 0 and l.haber = 0 then
                continue;
            end if;
            if l.debe < 0 or l.haber < 0 or (l.debe > 0 and l.haber > 0) then
                raise_application_error(-20191,
                    'Cada linea lleva un importe positivo en el debe o en el haber, no en los dos.');
            end if;
            v_lin := v_lin + 1;
            insert into ctb_asiento_det (id_asiento, linea, id_cuenta_ctb, descripcion, debe, haber)
            values (p_id_asiento, v_lin, l.id_cta, l.descr, l.debe, l.haber);
        end loop;
    end prc_guardar_asiento;

    -- Numero correlativo del mes (bloquea la fila del periodo). Exige el mes abierto.
    function siguiente_numero(p_id_empresa in number, p_anio in number, p_mes in number) return number is
        v_estado ctb_periodos.estado%type;
        v_num    number;
    begin
        merge into ctb_periodos t
        using (select p_id_empresa e, p_anio a, p_mes m from dual) s
           on (t.id_empresa = s.e and t.anio = s.a and t.mes = s.m)
         when not matched then insert (id_empresa, anio, mes, estado, ultimo_numero)
              values (s.e, s.a, s.m, 'ABIERTO', 0);
        select estado, ultimo_numero + 1 into v_estado, v_num from ctb_periodos
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes for update;
        if v_estado <> 'ABIERTO' then
            raise_application_error(-20184, 'El periodo ' || lpad(p_mes, 2, '0') || '/' || p_anio || ' esta cerrado.');
        end if;
        update ctb_periodos set ultimo_numero = v_num
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes;
        return v_num;
    end siguiente_numero;

    procedure prc_confirmar(p_id_asiento in number, p_usuario in varchar2) is
        r   ctb_asientos%rowtype;
        v_n number;
        v_num number;
    begin
        r := lee_asiento(p_id_asiento, p_usuario);
        if r.estado <> 'BORRADOR' then
            raise_application_error(-20182, 'El asiento ya esta ' || r.estado || '.');
        end if;
        select count(*) into v_n from ctb_asiento_det where id_asiento = p_id_asiento;
        if v_n < 2 or r.total_debe <= 0 or r.total_debe <> r.total_haber then
            raise_application_error(-20185,
                'El asiento no cuadra: debe ' || to_char(r.total_debe, 'FM999G999G999G990D00') ||
                ', haber ' || to_char(r.total_haber, 'FM999G999G999G990D00') || ' (minimo dos lineas).');
        end if;
        v_num := siguiente_numero(r.id_empresa, r.anio, r.mes);
        update ctb_asientos set estado = 'CONFIRMADO', numero = v_num,
               confirmado_por = p_usuario, fecha_confirmacion = sysdate
         where id_asiento = p_id_asiento;
    end prc_confirmar;

    function fn_reversar(p_id_asiento in number, p_motivo in varchar2,
                         p_usuario in varchar2, p_fecha in date default null) return number is
        r     ctb_asientos%rowtype;
        v_f   date;
        v_id  number;
    begin
        r := lee_asiento(p_id_asiento, p_usuario);
        if r.estado <> 'CONFIRMADO' then
            raise_application_error(-20186, 'Solo se reversa un asiento CONFIRMADO (este esta ' || r.estado || ').');
        end if;
        if r.origen = 'AUTOMATICO' and not g_interno then
            raise_application_error(-20186,
                'Un asiento automatico no se reversa a mano: anula el documento de origen y contabiliza el periodo.');
        end if;
        if trim(p_motivo) is null then
            raise_application_error(-20191, 'Indica el motivo del reverso.');
        end if;
        v_f := fn_fecha_contable(r.id_empresa, nvl(p_fecha, r.fecha));
        insert into ctb_asientos (id_empresa, anio, mes, fecha, concepto, origen, doc_tipo, id_doc, evento,
                                  estado, id_asiento_original, creado_por)
        values (r.id_empresa, extract(year from v_f), extract(month from v_f), v_f,
                substr('Reverso del asiento ' || r.numero || ' de ' || lpad(r.mes, 2, '0') || '/' || r.anio
                       || ': ' || trim(p_motivo), 1, 400),
                'REVERSO', r.doc_tipo, r.id_doc, r.evento, 'BORRADOR', r.id_asiento, p_usuario)
        returning id_asiento into v_id;
        insert into ctb_asiento_det (id_asiento, linea, id_cuenta_ctb, descripcion, debe, haber,
                                     cod_moneda, monto_moneda, tasa, tercero_tipo, id_tercero)
        select v_id, linea, id_cuenta_ctb, descripcion, haber, debe,
               cod_moneda, monto_moneda, tasa, tercero_tipo, id_tercero
          from ctb_asiento_det where id_asiento = p_id_asiento;
        prc_confirmar(v_id, p_usuario);
        update ctb_asientos set estado = 'REVERSADO', id_asiento_reverso = v_id where id_asiento = p_id_asiento;
        return v_id;
    end fn_reversar;

    procedure prc_eliminar(p_id_asiento in number, p_usuario in varchar2) is
        r ctb_asientos%rowtype;
    begin
        r := lee_asiento(p_id_asiento, p_usuario);
        if r.estado <> 'BORRADOR' then
            raise_application_error(-20182, 'Un asiento ' || r.estado || ' no se borra: se reversa.');
        end if;
        delete from ctb_asiento_det where id_asiento = p_id_asiento;
        delete from ctb_asientos where id_asiento = p_id_asiento;
    end prc_eliminar;

    procedure prc_cerrar_periodo(p_id_empresa in number, p_anio in number, p_mes in number,
                                 p_usuario in varchar2) is
        v_n      number;
        v_estado ctb_periodos.estado%type;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        select count(*) into v_n from ctb_asientos
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes and estado = 'BORRADOR';
        if v_n > 0 then
            raise_application_error(-20187,
                'Hay ' || v_n || ' asiento(s) en borrador en el periodo: confirmalos o borralos antes de cerrar.');
        end if;
        merge into ctb_periodos t
        using (select p_id_empresa e, p_anio a, p_mes m from dual) s
           on (t.id_empresa = s.e and t.anio = s.a and t.mes = s.m)
         when not matched then insert (id_empresa, anio, mes, estado, ultimo_numero)
              values (s.e, s.a, s.m, 'ABIERTO', 0);
        select estado into v_estado from ctb_periodos
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes for update;
        if v_estado = 'CERRADO' then
            raise_application_error(-20188, 'El periodo ya esta cerrado.');
        end if;
        update ctb_periodos set estado = 'CERRADO', cerrado_por = p_usuario, fecha_cierre = sysdate
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes;
    end prc_cerrar_periodo;

    procedure prc_reabrir_periodo(p_id_empresa in number, p_anio in number, p_mes in number,
                                  p_usuario in varchar2) is
        v_n      number;
        v_estado ctb_periodos.estado%type;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        begin
            select estado into v_estado from ctb_periodos
             where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes for update;
        exception
            when no_data_found then
                v_estado := 'ABIERTO';
        end;
        if v_estado <> 'CERRADO' then
            raise_application_error(-20188, 'El periodo ya esta abierto.');
        end if;
        select count(*) into v_n from ctb_periodos
         where id_empresa = p_id_empresa and estado = 'CERRADO' and anio * 100 + mes > p_anio * 100 + p_mes;
        if v_n > 0 then
            raise_application_error(-20189, 'Hay un periodo posterior cerrado: reabre primero el mas reciente.');
        end if;
        update ctb_periodos set estado = 'ABIERTO', cerrado_por = null, fecha_cierre = null
         where id_empresa = p_id_empresa and anio = p_anio and mes = p_mes;
    end prc_reabrir_periodo;

    -- ===================================================================== lote (fase 4)

    procedure l_add(p_cta number, p_imp number, p_lado varchar2, p_desc varchar2 default null,
                    p_mon varchar2 default null, p_monto number default null, p_tasa number default null,
                    p_tt varchar2 default null, p_idt number default null) is
        v_imp number := round(nvl(p_imp, 0), 2);
        v_lado varchar2(1) := p_lado;
        k pls_integer;
    begin
        if v_imp = 0 then
            return;
        end if;
        if v_imp < 0 then
            v_imp := -v_imp;
            v_lado := case p_lado when 'D' then 'H' else 'D' end;
        end if;
        k := g_l.count + 1;
        g_l(k).id_cta := p_cta;
        g_l(k).debe := case v_lado when 'D' then v_imp else 0 end;
        g_l(k).haber := case v_lado when 'H' then v_imp else 0 end;
        g_l(k).descr := substr(p_desc, 1, 400);
        g_l(k).mon := p_mon;
        g_l(k).monto := p_monto;
        g_l(k).tasa := p_tasa;
        g_l(k).tt := p_tt;
        g_l(k).idt := p_idt;
    end l_add;

    function hecho(p_emp number, p_doc varchar2, p_id number, p_evento varchar2) return boolean is
        v_n number;
    begin
        select count(*) into v_n from ctb_asientos
         where id_empresa = p_emp and origen = 'AUTOMATICO' and doc_tipo = p_doc and id_doc = p_id and evento = p_evento;
        return v_n > 0;
    end hecho;

    -- Crea y confirma el asiento automatico con las lineas de g_l. Devuelve el id (null si no hay importe).
    function asentar(p_emp number, p_fecha date, p_concepto varchar2, p_doc varchar2, p_id number,
                     p_evento varchar2, p_usuario varchar2, p_origen varchar2 default 'AUTOMATICO') return number is
        v_f  date := fn_fecha_contable(p_emp, p_fecha);
        v_id number;
        v_d  number := 0;
        v_h  number := 0;
    begin
        for k in 1 .. g_l.count loop
            v_d := v_d + g_l(k).debe;
            v_h := v_h + g_l(k).haber;
        end loop;
        if g_l.count = 0 or v_d = 0 then
            g_l.delete;
            return null;
        end if;
        if v_d <> v_h then
            g_l.delete;
            raise_application_error(-20185, 'El asiento de ' || p_concepto || ' no cuadra (debe ' || v_d || ', haber ' || v_h || ').');
        end if;
        insert into ctb_asientos (id_empresa, anio, mes, fecha, concepto, origen, doc_tipo, id_doc, evento, estado, creado_por)
        values (p_emp, extract(year from v_f), extract(month from v_f), v_f, substr(p_concepto, 1, 400), p_origen,
                p_doc, p_id, p_evento, 'BORRADOR', p_usuario)
        returning id_asiento into v_id;
        for k in 1 .. g_l.count loop
            insert into ctb_asiento_det (id_asiento, linea, id_cuenta_ctb, descripcion, debe, haber,
                                         cod_moneda, monto_moneda, tasa, tercero_tipo, id_tercero)
            values (v_id, k, g_l(k).id_cta, g_l(k).descr, g_l(k).debe, g_l(k).haber,
                    g_l(k).mon, g_l(k).monto, g_l(k).tasa, g_l(k).tt, g_l(k).idt);
        end loop;
        g_l.delete;
        prc_confirmar(v_id, p_usuario);
        return v_id;
    end asentar;

    -- Reversa los asientos automaticos confirmados de un documento anulado. Devuelve cuantos.
    function reversar_doc(p_emp number, p_doc varchar2, p_id number, p_fecha date, p_usuario varchar2) return number is
        v_n  number := 0;
        v_id number;
    begin
        for a in (select id_asiento from ctb_asientos
                   where id_empresa = p_emp and origen = 'AUTOMATICO' and doc_tipo = p_doc and id_doc = p_id
                     and estado = 'CONFIRMADO') loop
            g_interno := true;
            v_id := fn_reversar(a.id_asiento, 'documento anulado', p_usuario, p_fecha);
            g_interno := false;
            v_n := v_n + 1;
        end loop;
        return v_n;
    exception
        when others then
            g_interno := false;
            raise;
    end reversar_doc;

    -- Cuenta de un concepto opcional (null si la empresa no lo tiene asignado).
    function cuenta_opc(p_emp number, p_concepto varchar2) return number is
        v_id number;
    begin
        select max(id_cuenta_ctb) into v_id from ctb_mapeo where id_empresa = p_emp and concepto = p_concepto;
        return v_id;
    end cuenta_opc;

    procedure prc_contabilizar_periodo(p_id_empresa in number, p_anio in number, p_mes in number,
                                       p_usuario in varchar2, p_creados out number, p_reversos out number,
                                       p_errores out number, p_detalle out varchar2) is
        E      constant number := p_id_empresa;
        v_ini  date := to_date(p_anio || lpad(p_mes, 2, '0') || '01', 'YYYYMMDD');
        v_fin  date := last_day(v_ini);
        v_spe  varchar2(1);
        v_id   number;
        v_tc   number;
        v_base number;
        v_iva  number;
        v_inv  number;
        v_cxc  number;
        v_dif  number;
        v_cxp  number;
        v_fon  number;
        v_pri  number;
        v_gas  number;

        procedure falla(p_doc varchar2) is
        begin
            p_errores := p_errores + 1;
            if nvl(length(p_detalle), 0) < 3500 then
                p_detalle := p_detalle || p_doc || ': ' || regexp_replace(sqlerrm, '^ORA-[0-9]+: ', '') || ' | ';
            end if;
        end falla;

        function fondo(p_id_cuenta number) return number is
        begin
            return fn_cuenta_fondo(nvl(p_id_cuenta, v_pri), p_usuario);
        end fondo;
    begin
        valida_empresa(p_usuario, E);
        p_creados := 0;
        p_reversos := 0;
        p_errores := 0;
        p_detalle := null;
        if fn_periodo_abierto(E, v_ini) = 'N' then
            raise_application_error(-20184, 'El periodo ' || lpad(p_mes, 2, '0') || '/' || p_anio || ' esta cerrado.');
        end if;
        select nvl(max(es_spe), 'N') into v_spe from empresas where id_empresa = E;
        select max(id_cuenta) into v_pri from cuentas_fondos where id_empresa = E and es_principal = 'S';

        -- 1. facturas, notas de debito y notas de credito de venta (las procesadas)
        for f in (select x.id_factura, x.tipo_documento, x.folio_factura, x.fecha_emision, x.cod_moneda, x.tipo_cambio,
                         x.subtotal, x.monto_impuesto, x.monto_total, x.id_cliente
                    from facturas x
                   where x.id_empresa = E and trunc(x.fecha_emision) <= v_fin
                     and x.tipo_documento in ('FAC', 'ND', 'NC')
                     and x.estado <> 'PENDIENTE' and not (x.estado = 'ANULADA' and x.nro_control is null)
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'FACTURA' and a.id_doc = x.id_factura and a.evento = 'EMISION')
                   order by x.fecha_emision, x.id_factura) loop
            savepoint sp_doc;
            begin
                v_tc := nvl(nullif(f.tipo_cambio, 0), 1);
                v_base := round(abs(f.subtotal) * v_tc, 2);
                v_iva := round(abs(f.monto_impuesto) * v_tc, 2);
                if f.tipo_documento = 'NC' then
                    l_add(fn_cuenta(E, 'DEVOLUCIONES_VENTAS'), v_base, 'D', 'Nota de credito ' || f.folio_factura);
                    l_add(fn_cuenta(E, 'IVA_DEBITO'), v_iva, 'D', 'IVA de la nota ' || f.folio_factura);
                    l_add(fn_cuenta(E, 'CXC'), v_base + v_iva, 'H', 'Nota de credito ' || f.folio_factura,
                          f.cod_moneda, abs(f.monto_total), v_tc, 'C', f.id_cliente);
                else
                    l_add(fn_cuenta(E, 'CXC'), v_base + v_iva, 'D', f.folio_factura,
                          f.cod_moneda, abs(f.monto_total), v_tc, 'C', f.id_cliente);
                    l_add(fn_cuenta(E, 'VENTAS'), v_base, 'H', 'Venta ' || f.folio_factura);
                    l_add(fn_cuenta(E, 'IVA_DEBITO'), v_iva, 'H', 'IVA ' || f.folio_factura);
                end if;
                v_id := asentar(E, f.fecha_emision,
                                case f.tipo_documento when 'NC' then 'Nota de credito ' when 'ND' then 'Nota de debito '
                                     else 'Factura ' end || f.folio_factura, 'FACTURA', f.id_factura, 'EMISION', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Factura ' || f.folio_factura);
            end;
        end loop;

        -- 2. cobros (2026-11-30, V14): UN asiento por cobro. Debe: cada caja o banco (dinero + IGTF), las
        --    retenciones de IVA y de ISLR del cliente. Haber: la cuenta por cobrar de cada factura (a su
        --    tasa), el IGTF, el saldo a favor (anticipo del cliente) y la diferencia de tasa. Los cobros
        --    cuyos recibos ya se asentaron uno por uno (doc_tipo RECIBO, antes del 2026-11-30) no se tocan.
        for c in (select co.id_cobro, co.numero, co.fecha_cobro, co.saldo_favor_bs, co.id_cliente
                    from cobros co
                   where co.id_empresa = E and trunc(co.fecha_cobro) <= v_fin and co.estado = 'ACTIVO'
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'COBRO' and a.id_doc = co.id_cobro and a.evento = 'COBRO')
                     and not exists (select 1 from recibos x join ctb_asientos a on a.id_empresa = E
                                        and a.origen = 'AUTOMATICO' and a.doc_tipo = 'RECIBO' and a.id_doc = x.id_recibo
                                        and a.evento = 'COBRO'
                                      where x.id_cobro = co.id_cobro)
                   order by co.fecha_cobro, co.id_cobro) loop
            savepoint sp_doc;
            begin
                v_dif := 0;
                for fm in (select f.*, (select codigo from forma_pago p where p.id_forma_pago = f.id_forma_pago) codfp
                             from cobros_formas f where f.id_cobro = c.id_cobro and f.estado = 'ACTIVO') loop
                    if fm.codfp = 'SALDO_FAVOR' then
                        -- V6: se paga con el anticipo del cliente, no entra dinero
                        l_add(fn_cuenta(E, 'ANTICIPO_CLIENTES'), fm.monto_bs, 'D', 'Uso del saldo a favor, cobro ' || c.numero,
                              null, null, null, 'C', c.id_cliente);
                    else
                        l_add(fondo(fm.id_cuenta), nvl(fm.monto_bs, 0) + nvl(fm.igtf_bs, 0), 'D', 'Cobro ' || c.numero,
                              fm.cod_moneda, nvl(fm.monto, 0) + nvl(fm.igtf_monto, 0), fm.tipo_cambio);
                    end if;
                    if nvl(fm.igtf_bs, 0) <> 0 then
                        l_add(fn_cuenta(E, case v_spe when 'S' then 'IGTF_POR_ENTERAR' else 'IGTF_PERCIBIDO' end),
                              fm.igtf_bs, 'H', 'IGTF del cobro ' || c.numero);
                    end if;
                    v_dif := v_dif + nvl(fm.monto_bs, 0);
                end loop;
                for x in (select r.monto_factura, r.retencion_iva_bs, r.retencion_islr_bs, f.folio_factura,
                                 f.tipo_cambio tc_fact, f.cod_moneda mon_fact, f.id_cliente
                            from recibos r join facturas f on f.id_factura = r.id_factura
                           where r.id_cobro = c.id_cobro and r.estado = 'ACTIVO') loop
                    v_cxc := round(nvl(x.monto_factura, 0) * nvl(nullif(x.tc_fact, 0), 1), 2);
                    l_add(fn_cuenta(E, 'RET_IVA_CLIENTES'), x.retencion_iva_bs, 'D',
                          'Retencion de IVA del cliente, ' || x.folio_factura);
                    if nvl(x.retencion_islr_bs, 0) <> 0 then
                        l_add(fn_cuenta(E, 'RET_ISLR_CLIENTES'), x.retencion_islr_bs, 'D',
                              'Retencion de ISLR del cliente, ' || x.folio_factura);
                    end if;
                    l_add(fn_cuenta(E, 'CXC'), v_cxc, 'H', 'Cobro de ' || x.folio_factura,
                          x.mon_fact, x.monto_factura, x.tc_fact, 'C', x.id_cliente);
                    v_dif := v_dif + nvl(x.retencion_iva_bs, 0) + nvl(x.retencion_islr_bs, 0) - v_cxc;
                end loop;
                if nvl(c.saldo_favor_bs, 0) <> 0 then
                    l_add(fn_cuenta(E, 'ANTICIPO_CLIENTES'), c.saldo_favor_bs, 'H', 'Saldo a favor del cliente',
                          null, null, null, 'C', c.id_cliente);
                    v_dif := v_dif - c.saldo_favor_bs;
                end if;
                l_add(fn_cuenta(E, 'DIFERENCIAL_CAMBIARIO'), v_dif, 'H', 'Diferencia de tasa');
                v_id := asentar(E, c.fecha_cobro, 'Cobro ' || c.numero, 'COBRO', c.id_cobro, 'COBRO', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Cobro ' || c.numero);
            end;
        end loop;

        -- 2b. recibos SIN cobro (2026-12-01): no los crea la app (todo cobro tiene su COBRO desde el
        --     2026-11-30), pero una prueba puede insertarlos directo; se asientan uno por uno como antes.
        for r in (select x.id_recibo, x.fecha_cobro, x.cod_moneda, x.tipo_cambio, x.monto_cobrado, x.monto_bs,
                         x.monto_factura, x.igtf_bs, x.retencion_iva_bs, x.id_cuenta,
                         f.folio_factura, f.tipo_cambio tc_fact, f.cod_moneda mon_fact, f.id_cliente
                    from recibos x join facturas f on f.id_factura = x.id_factura
                   where x.id_empresa = E and trunc(x.fecha_cobro) <= v_fin and x.estado = 'ACTIVO'
                     and x.id_cobro is null
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'RECIBO' and a.id_doc = x.id_recibo and a.evento = 'COBRO')
                   order by x.fecha_cobro, x.id_recibo) loop
            savepoint sp_doc;
            begin
                v_cxc := round(nvl(r.monto_factura, 0) * nvl(nullif(r.tc_fact, 0), 1), 2);
                l_add(fondo(r.id_cuenta), nvl(r.monto_bs, 0) - nvl(r.retencion_iva_bs, 0) + nvl(r.igtf_bs, 0), 'D',
                      'Cobro de ' || r.folio_factura, r.cod_moneda, r.monto_cobrado, r.tipo_cambio);
                l_add(fn_cuenta(E, 'RET_IVA_CLIENTES'), r.retencion_iva_bs, 'D', 'Retencion de IVA del cliente');
                l_add(fn_cuenta(E, 'CXC'), v_cxc, 'H', 'Cobro de ' || r.folio_factura,
                      r.mon_fact, r.monto_factura, r.tc_fact, 'C', r.id_cliente);
                if nvl(r.igtf_bs, 0) <> 0 then
                    l_add(fn_cuenta(E, case v_spe when 'S' then 'IGTF_POR_ENTERAR' else 'IGTF_PERCIBIDO' end),
                          r.igtf_bs, 'H', 'IGTF del cobro');
                end if;
                l_add(fn_cuenta(E, 'DIFERENCIAL_CAMBIARIO'), nvl(r.monto_bs, 0) - v_cxc, 'H', 'Diferencia de tasa');
                v_id := asentar(E, r.fecha_cobro, 'Cobro de ' || r.folio_factura, 'RECIBO', r.id_recibo, 'COBRO', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Cobro de ' || r.folio_factura);
            end;
        end loop;

        -- 3. compras: inventario (lo que entro al kardex) + gasto + IVA credito contra cuentas por pagar
        for c in (select x.id_compra, x.tipo_documento, x.folio_factura, x.nro_control, x.fecha_emision, x.cod_moneda,
                         x.tipo_cambio, x.subtotal, x.monto_impuesto, x.monto_total, x.id_proveedor, x.id_concepto_islr
                    from compras x
                   where x.id_empresa = E and trunc(x.fecha_emision) <= v_fin and x.estado not in ('BORRADOR', 'ANULADA')
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'COMPRA' and a.id_doc = x.id_compra and a.evento = 'REGISTRO')
                   order by x.fecha_emision, x.id_compra) loop
            savepoint sp_doc;
            begin
                v_tc := nvl(nullif(c.tipo_cambio, 0), 1);
                v_base := round(abs(c.subtotal) * v_tc, 2);
                v_iva := round(abs(c.monto_impuesto) * v_tc, 2);
                select least(v_base, round(abs(nvl(sum(costo_total_bs), 0)), 2)) into v_inv from kardex_mov
                 where id_empresa = E and doc_tipo = 'COMPRA' and id_doc = c.id_compra;
                v_gas := nvl(cuenta_opc(E, 'ISLR_' || c.id_concepto_islr), fn_cuenta(E, 'GASTO_GENERAL'));
                if c.tipo_documento = 'NC' then
                    l_add(fn_cuenta(E, 'CXP'), v_base + v_iva, 'D', 'Nota de credito ' || c.folio_factura,
                          c.cod_moneda, abs(c.monto_total), v_tc, 'P', c.id_proveedor);
                    l_add(fn_cuenta(E, 'INVENTARIO'), v_inv, 'H', 'Devolucion al proveedor');
                    l_add(v_gas, v_base - v_inv, 'H', 'Nota de credito ' || c.folio_factura);
                    l_add(fn_cuenta(E, 'IVA_CREDITO'), v_iva, 'H', 'IVA de la nota ' || c.folio_factura);
                else
                    l_add(fn_cuenta(E, 'INVENTARIO'), v_inv, 'D', 'Mercancia de la compra ' || c.folio_factura);
                    l_add(v_gas, v_base - v_inv, 'D', 'Compra ' || c.folio_factura);
                    l_add(fn_cuenta(E, 'IVA_CREDITO'), v_iva, 'D', 'IVA de la compra ' || c.folio_factura);
                    l_add(fn_cuenta(E, 'CXP'), v_base + v_iva, 'H', 'Compra ' || c.folio_factura,
                          c.cod_moneda, abs(c.monto_total), v_tc, 'P', c.id_proveedor);
                end if;
                v_id := asentar(E, c.fecha_emision, case c.tipo_documento when 'NC' then 'Nota de credito de compra '
                                else 'Compra ' end || c.folio_factura || ' (control ' || c.nro_control || ')',
                                'COMPRA', c.id_compra, 'REGISTRO', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Compra ' || c.folio_factura);
            end;
        end loop;

        -- 4. comprobantes de retencion que emitimos al proveedor
        for t in (select x.id_retencion, x.tipo, x.numero_comprobante, x.fecha_emision, x.retenido_bs, x.id_proveedor
                    from retenciones x
                   where x.id_empresa = E and trunc(x.fecha_emision) <= v_fin and x.estado not in ('ANULADO', 'ANULADA')
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'RETENCION' and a.id_doc = x.id_retencion and a.evento = 'EMISION')
                   order by x.fecha_emision, x.id_retencion) loop
            savepoint sp_doc;
            begin
                l_add(fn_cuenta(E, 'CXP'), t.retenido_bs, 'D', 'Retencion ' || t.tipo || ' ' || t.numero_comprobante,
                      null, null, null, 'P', t.id_proveedor);
                l_add(fn_cuenta(E, case t.tipo when 'ISLR' then 'RET_ISLR_PROVEEDORES' else 'RET_IVA_PROVEEDORES' end),
                      t.retenido_bs, 'H', 'Comprobante ' || t.numero_comprobante);
                v_id := asentar(E, t.fecha_emision, 'Retencion de ' || t.tipo || ' comprobante ' || t.numero_comprobante,
                                'RETENCION', t.id_retencion, 'EMISION', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Retencion ' || t.numero_comprobante);
            end;
        end loop;

        -- 5. pagos a proveedores: cuentas por pagar (a la tasa de cada compra) + IGTF contra caja o banco
        for p in (select x.id_pago, x.fecha_pago, x.cod_moneda, x.tipo_cambio, x.monto, x.monto_bs, x.igtf_bs,
                         x.id_cuenta, x.id_proveedor, x.referencia
                    from pagos x
                   where x.id_empresa = E and trunc(x.fecha_pago) <= v_fin and x.estado = 'ACTIVO'
                     and not exists (select 1 from ctb_asientos a where a.id_empresa = E and a.origen = 'AUTOMATICO'
                                        and a.doc_tipo = 'PAGO' and a.id_doc = x.id_pago and a.evento = 'PAGO')
                   order by x.fecha_pago, x.id_pago) loop
            savepoint sp_doc;
            begin
                select round(sum(d.monto_aplicado * nvl(nullif(c.tipo_cambio, 0), 1)), 2) into v_cxp
                  from pagos_detalle d join compras c on c.id_compra = d.id_compra
                 where d.id_pago = p.id_pago;
                v_cxp := nvl(v_cxp, nvl(p.monto_bs, 0));
                l_add(fn_cuenta(E, 'CXP'), v_cxp, 'D', 'Pago ' || p.referencia, p.cod_moneda, p.monto, p.tipo_cambio,
                      'P', p.id_proveedor);
                l_add(fn_cuenta(E, 'IGTF_GASTO'), p.igtf_bs, 'D', 'IGTF del pago');
                l_add(fondo(p.id_cuenta), nvl(p.monto_bs, 0) + nvl(p.igtf_bs, 0), 'H', 'Pago ' || p.referencia,
                      p.cod_moneda, p.monto, p.tipo_cambio);
                l_add(fn_cuenta(E, 'DIFERENCIAL_CAMBIARIO'), nvl(p.monto_bs, 0) - v_cxp, 'D', 'Diferencia de tasa');
                v_id := asentar(E, p.fecha_pago, 'Pago a proveedor ' || p.referencia, 'PAGO', p.id_pago, 'PAGO', p_usuario);
                if v_id is not null then p_creados := p_creados + 1; end if;
            exception
                when others then
                    g_l.delete;
                    rollback to sp_doc;
                    falla('Pago ' || p.referencia);
            end;
        end loop;

        -- 6. kardex (menos las entradas de compra, que van en el asiento de la compra)
        for k in (select m.doc_tipo, nvl(m.id_doc, min(m.id_movimiento)) id_doc, m.tipo_movimiento,
                         min(trunc(m.fecha_movimiento)) fecha,
                         round(sum(pkg_inventario.fn_signo(m.tipo_movimiento) * m.costo_total_bs), 2) imp
                    from kardex_mov m
                   where m.id_empresa = E and m.doc_tipo <> 'COMPRA' and trunc(m.fecha_movimiento) <= v_fin
                   group by m.doc_tipo, m.id_doc, m.tipo_movimiento
                   order by 4, 2) loop
            if not hecho(E, substr('KARDEX_' || k.doc_tipo, 1, 20), k.id_doc, substr(k.tipo_movimiento, 1, 20)) then
                savepoint sp_doc;
                begin
                    l_add(fn_cuenta(E, 'INVENTARIO'), k.imp, 'D', initcap(replace(k.tipo_movimiento, '_', ' ')));
                    l_add(fn_cuenta(E, case
                              when k.tipo_movimiento in ('SALIDA_FACTURA', 'SALIDA_ND_CLIENTE', 'ENTRADA_NC_CLIENTE') then 'COSTO_VENTAS'
                              when k.tipo_movimiento = 'SALDO_INICIAL' then 'APERTURA'
                              when k.imp > 0 then 'SOBRANTE_INVENTARIO'
                              else 'FALTANTE_INVENTARIO' end),
                          k.imp, 'H', initcap(replace(k.tipo_movimiento, '_', ' ')));
                    v_id := asentar(E, k.fecha, case
                                        when k.tipo_movimiento in ('SALIDA_FACTURA', 'SALIDA_ND_CLIENTE') then 'Costo de venta'
                                        when k.tipo_movimiento = 'ENTRADA_NC_CLIENTE' then 'Devolucion de mercancia (costo)'
                                        when k.tipo_movimiento = 'SALDO_INICIAL' then 'Saldo inicial de inventario'
                                        else 'Ajuste de inventario' end
                                    || ' (' || lower(k.doc_tipo) || ' ' || k.id_doc || ')',
                                    substr('KARDEX_' || k.doc_tipo, 1, 20), k.id_doc, substr(k.tipo_movimiento, 1, 20), p_usuario);
                    if v_id is not null then p_creados := p_creados + 1; end if;
                exception
                    when others then
                        g_l.delete;
                        rollback to sp_doc;
                        falla('Kardex ' || k.doc_tipo || ' ' || k.id_doc);
                end;
            end if;
        end loop;

        -- 7. anulaciones de documentos ya contabilizados: su reverso en el mes abierto
        for a in (select 'RECIBO' doc, x.id_recibo id, nvl(x.fecha_modificacion, sysdate) fecha
                    from recibos x where x.id_empresa = E and x.estado = 'ANULADO'
                  union all
                  select 'COBRO', x.id_cobro, nvl(x.fecha_modificacion, sysdate) from cobros x
                   where x.id_empresa = E and x.estado = 'ANULADO'
                  union all
                  select 'PAGO', x.id_pago, nvl(x.fecha_modificacion, sysdate) from pagos x
                   where x.id_empresa = E and x.estado = 'ANULADO'
                  union all
                  select 'COMPRA', x.id_compra, nvl(x.fecha_modificacion, sysdate) from compras x
                   where x.id_empresa = E and x.estado = 'ANULADA'
                  union all
                  select 'RETENCION', x.id_retencion, sysdate from retenciones x
                   where x.id_empresa = E and x.estado in ('ANULADO', 'ANULADA')) loop
            if trunc(a.fecha) <= v_fin then
                savepoint sp_doc;
                begin
                    p_reversos := p_reversos + reversar_doc(E, a.doc, a.id, a.fecha, p_usuario);
                exception
                    when others then
                        rollback to sp_doc;
                        falla('Anulacion ' || lower(a.doc) || ' ' || a.id);
                end;
            end if;
        end loop;
        p_detalle := rtrim(p_detalle, ' |');
    end prc_contabilizar_periodo;

    -- ===================================================================== fase 5
    function fn_saldo_concepto(p_id_empresa in number, p_concepto in varchar2, p_hasta in date default null) return number is
        v number;
    begin
        select nvl(sum(d.haber - d.debe), 0) into v
          from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
         where a.id_empresa = p_id_empresa and a.estado in ('CONFIRMADO', 'REVERSADO')
           and a.fecha <= nvl(p_hasta, date '2999-12-31')
           and d.id_cuenta_ctb = fn_cuenta(p_id_empresa, p_concepto);
        return v;
    end fn_saldo_concepto;

    procedure prc_cierre_anual(p_id_empresa in number, p_anio in number, p_usuario in varchar2,
                               p_id_asiento out number) is
        v_ini   date := to_date(p_anio || '0101', 'YYYYMMDD');
        v_fin   date := to_date(p_anio || '1231', 'YYYYMMDD');
        v_total number := 0;
        v_n     number;
        v_res   number;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        select count(*) into v_n from ctb_asientos
         where id_empresa = p_id_empresa and origen = 'CIERRE' and doc_tipo = 'CIERRE_ANUAL' and id_doc = p_anio
           and estado = 'CONFIRMADO';
        if v_n > 0 then
            raise_application_error(-20192, 'El ejercicio ' || p_anio || ' ya esta cerrado. Para rehacerlo, reversa su asiento de cierre.');
        end if;
        if fn_periodo_abierto(p_id_empresa, v_fin) = 'N' then
            raise_application_error(-20184, 'Diciembre de ' || p_anio || ' esta cerrado: reabrelo para registrar el cierre anual.');
        end if;
        v_res := fn_cuenta(p_id_empresa, 'RESULTADO_EJERCICIO');
        g_l.delete;
        for c in (select d.id_cuenta_ctb, sum(d.debe - d.haber) s
                    from ctb_asiento_det d
                    join ctb_asientos a on a.id_asiento = d.id_asiento
                    join ctb_cuentas cu on cu.id_cuenta_ctb = d.id_cuenta_ctb
                   where a.id_empresa = p_id_empresa and a.estado in ('CONFIRMADO', 'REVERSADO')
                     and a.fecha between v_ini and v_fin and substr(cu.codigo, 1, 1) in ('4', '5', '6', '7')
                   group by d.id_cuenta_ctb
                  having sum(d.debe - d.haber) <> 0) loop
            l_add(c.id_cuenta_ctb, c.s, 'H', 'Cierre del ejercicio ' || p_anio);
            v_total := v_total + c.s;
        end loop;
        if g_l.count = 0 then
            raise_application_error(-20192, 'No hay ingresos, costos ni gastos en ' || p_anio || ': no hay nada que cerrar.');
        end if;
        l_add(v_res, v_total, 'D', case when v_total <= 0 then 'Utilidad' else 'Perdida' end || ' del ejercicio ' || p_anio);
        p_id_asiento := asentar(p_id_empresa, v_fin, 'Cierre del ejercicio ' || p_anio, 'CIERRE_ANUAL', p_anio,
                                'CIERRE', p_usuario, 'CIERRE');
    end prc_cierre_anual;

    procedure prc_pagar_seniat(p_id_empresa in number, p_concepto in varchar2, p_fecha in date,
                               p_id_cuenta in number, p_monto in number, p_referencia in varchar2,
                               p_usuario in varchar2, p_id_asiento out number) is
        v_con   varchar2(40) := upper(trim(p_concepto));
        v_monto number := round(nvl(p_monto, 0), 2);
        v_pend  number;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        if v_con is null or v_con not in ('RET_IVA_PROVEEDORES', 'RET_ISLR_PROVEEDORES', 'IGTF_POR_ENTERAR', 'IVA_POR_PAGAR') then
            raise_application_error(-20191, 'Elige que se paga: IVA por pagar, retenciones de IVA, retenciones de ISLR o IGTF.');
        end if;
        if p_fecha is null or p_id_cuenta is null or v_monto <= 0 then
            raise_application_error(-20191, 'Indica la fecha, el banco y un monto mayor que cero.');
        end if;
        v_pend := fn_saldo_concepto(p_id_empresa, v_con, p_fecha);
        if v_monto > v_pend + 0.01 then
            raise_application_error(-20193, 'El monto supera lo pendiente por enterar a esa fecha ('
                || to_char(v_pend, 'FM999G999G999G990D00') || ').');
        end if;
        g_l.delete;
        l_add(fn_cuenta(p_id_empresa, v_con), v_monto, 'D', 'Entero al SENIAT ' || p_referencia);
        l_add(fn_cuenta_fondo(p_id_cuenta, p_usuario), v_monto, 'H', 'Entero al SENIAT ' || p_referencia);
        p_id_asiento := asentar(p_id_empresa, p_fecha,
                                'Pago al SENIAT: ' || case v_con when 'RET_IVA_PROVEEDORES' then 'retenciones de IVA'
                                    when 'RET_ISLR_PROVEEDORES' then 'retenciones de ISLR'
                                    when 'IVA_POR_PAGAR' then 'IVA del periodo' else 'IGTF' end
                                || case when trim(p_referencia) is not null then ' (ref. ' || trim(p_referencia) || ')' end,
                                'SENIAT', null, v_con, p_usuario, 'MANUAL');
    end prc_pagar_seniat;

    procedure prc_liquidar_iva(p_id_empresa in number, p_anio in number, p_mes in number,
                               p_usuario in varchar2, p_id_asiento out number) is
        v_fin   date := last_day(to_date(p_anio || lpad(p_mes, 2, '0') || '01', 'YYYYMMDD'));
        v_n     number;
        v_deb   number;
        v_cre   number;
        v_exc   number;
        v_ret   number;
        v_cuota number;
        v_retu  number;

        function saldo(p_concepto varchar2) return number is
            v number;
        begin
            select nvl(sum(d.debe - d.haber), 0) into v
              from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
             where a.id_empresa = p_id_empresa and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_fin
               and d.id_cuenta_ctb = fn_cuenta(p_id_empresa, p_concepto);
            return v;
        end saldo;
    begin
        valida_empresa(p_usuario, p_id_empresa);
        if fn_periodo_abierto(p_id_empresa, v_fin) = 'N' then
            raise_application_error(-20184, 'El periodo ' || lpad(p_mes, 2, '0') || '/' || p_anio || ' esta cerrado.');
        end if;
        select count(*) into v_n from ctb_asientos
         where id_empresa = p_id_empresa and doc_tipo = 'LIQ_IVA' and id_doc = p_anio * 100 + p_mes and estado = 'CONFIRMADO';
        if v_n > 0 then
            raise_application_error(-20194, 'El IVA de ' || lpad(p_mes, 2, '0') || '/' || p_anio
                || ' ya esta liquidado. Para rehacerlo, reversa ese asiento.');
        end if;
        v_deb := -saldo('IVA_DEBITO');            -- acreedor
        v_cre := saldo('IVA_CREDITO');            -- deudor
        v_exc := saldo('IVA_EXCEDENTE');          -- deudor (excedente de meses anteriores)
        v_ret := saldo('RET_IVA_CLIENTES');       -- deudor (retenciones que nos hicieron)
        if v_deb = 0 and v_cre = 0 then
            raise_application_error(-20194, 'No hay IVA que liquidar hasta ' || to_char(v_fin, 'DD/MM/YYYY')
                || ': contabiliza el mes primero.');
        end if;
        v_cuota := v_deb - v_cre - v_exc;
        v_retu := least(v_ret, greatest(v_cuota, 0));
        g_l.delete;
        l_add(fn_cuenta(p_id_empresa, 'IVA_DEBITO'), v_deb, 'D', 'Debito fiscal del periodo');
        l_add(fn_cuenta(p_id_empresa, 'IVA_CREDITO'), v_cre, 'H', 'Credito fiscal del periodo');
        l_add(fn_cuenta(p_id_empresa, 'IVA_EXCEDENTE'), greatest(-v_cuota, 0) - v_exc, 'D', 'Excedente de credito fiscal');
        l_add(fn_cuenta(p_id_empresa, 'RET_IVA_CLIENTES'), v_retu, 'H', 'Retenciones de clientes descontadas');
        l_add(fn_cuenta(p_id_empresa, 'IVA_POR_PAGAR'), greatest(v_cuota, 0) - v_retu, 'H', 'IVA a pagar al SENIAT');
        p_id_asiento := asentar(p_id_empresa, v_fin, 'Liquidacion del IVA ' || lpad(p_mes, 2, '0') || '/' || p_anio,
                                'LIQ_IVA', p_anio * 100 + p_mes, 'LIQUIDACION', p_usuario, 'MANUAL');
    end prc_liquidar_iva;

    function fn_purgando return boolean is
    begin
        return g_purgando;
    end fn_purgando;

    procedure prc_purgar_prueba(p_id_empresa in number) is
    begin
        if p_id_empresa is null or p_id_empresa not between 900000 and 900999 then
            raise_application_error(-20190, 'La purga solo se permite en empresas de prueba (900000-900999).');
        end if;
        g_purgando := true;
        delete from ctb_asiento_det where id_asiento in (select id_asiento from ctb_asientos where id_empresa = p_id_empresa);
        commit;
        update ctb_asientos set id_asiento_original = null, id_asiento_reverso = null where id_empresa = p_id_empresa;
        commit;
        delete from ctb_asientos where id_empresa = p_id_empresa;
        commit;
        delete from ctb_periodos where id_empresa = p_id_empresa;
        commit;
        delete from ctb_mapeo where id_empresa = p_id_empresa;
        commit;
        update cuentas_fondos set id_cuenta_ctb = null where id_empresa = p_id_empresa;
        commit;
        update ctb_cuentas set id_padre = null where id_empresa = p_id_empresa;
        commit;
        delete from ctb_cuentas where id_empresa = p_id_empresa;
        commit;
        g_purgando := false;
    exception
        when others then
            g_purgando := false;
            raise;
    end prc_purgar_prueba;

end pkg_contabilidad;
/

create or replace function fn_ctb_libro (
    p_libro     in varchar2,
    p_desde     in date,
    p_hasta     in date,
    p_id_cuenta in number,
    p_empresa   in number,
    p_formato   in varchar2 default 'HTML'
) return clob is
    v_xls   boolean := upper(p_formato) = 'XLS';
    v_lib   varchar2(20) := upper(nvl(p_libro, 'BALANCE'));
    v_desde date := trunc(nvl(p_desde, trunc(sysdate, 'YYYY')));
    v_hasta date := trunc(nvl(p_hasta, sysdate));
    v_html  clob;
    v_emp   varchar2(200);
    v_rif   varchar2(40);
    v_tit   varchar2(100);
    v_td    number := 0;
    v_th    number := 0;
    v_ts    number := 0;
    v_saldo number;
    v_cxx   number;
    v_hay   boolean := false;

    procedure w(s varchar2) is
    begin
        v_html := v_html || s;
    end w;

    -- celda de texto; p_css = estilo adicional (sangria, negrita)
    function t(s varchar2, p_css varchar2 default null) return varchar2 is
        v_css varchar2(200) := case when v_xls then 'mso-number-format:''\@'';' end || p_css;
    begin
        return '<td' || case when v_css is not null then ' style="' || v_css || '"' end || '>'
            || sys.htf.escape_sc(s) || '</td>';
    end t;

    function n(x number, p_negrita boolean default false) return varchar2 is
    begin
        if v_xls then
            return '<td style="mso-number-format:''#\,##0\.00''' || case when p_negrita then ';font-weight:bold' end
                || '">' || to_char(nvl(x, 0), 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''') || '</td>';
        end if;
        return '<td class="num"' || case when p_negrita then ' style="font-weight:600"' end || '>'
            || to_char(nvl(x, 0), 'FM999G999G999G990D00') || '</td>';
    end n;

    function asiento_ref(p_mes number, p_anio number, p_num number) return varchar2 is
    begin
        return lpad(p_mes, 2, '0') || '/' || p_anio || '-' || lpad(p_num, 4, '0');
    end asiento_ref;

    -- Saldo con signo de presentacion (p_signo = 1: debe - haber; -1: haber - debe) de las cuentas
    -- del prefijo entre p_d y p_h, con sus grupos; escribe las filas y devuelve el total.
    function seccion(p_pref varchar2, p_titulo varchar2, p_signo number, p_d date, p_h date,
                     p_sin_cierre boolean) return number is
        v_tot number := 0;
        v_sc  varchar2(1) := case when p_sin_cierre then 'S' else 'N' end;
    begin
        w('<tr class="spx-grp"><td colspan="3"><b>' || p_titulo || '</b></td></tr>');
        for b in (with mov as (
                      select d.id_cuenta_ctb, sum(d.debe - d.haber) s
                        from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
                       where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO')
                         and a.fecha between p_d and p_h
                         and (v_sc = 'N' or a.origen <> 'CIERRE')
                       group by d.id_cuenta_ctb),
                  hoja as (
                      select c.codigo, m.s from ctb_cuentas c join mov m on m.id_cuenta_ctb = c.id_cuenta_ctb
                       where c.codigo like p_pref || '%')
                  select c.codigo, c.nombre, c.nivel, c.acepta_movimiento, sum(h.s) s
                    from ctb_cuentas c
                    join hoja h on (h.codigo = c.codigo
                                    or (c.acepta_movimiento = 'N' and substr(h.codigo, 1, length(c.codigo)) = c.codigo))
                   where c.id_empresa = p_empresa and c.codigo like p_pref || '%' and c.codigo <> p_pref
                   group by c.codigo, c.nombre, c.nivel, c.acepta_movimiento
                  having sum(h.s) <> 0
                   order by c.codigo) loop
            w('<tr' || case when b.acepta_movimiento = 'N' then ' class="spx-grp"' end || '>' || t(b.codigo)
              || t(b.nombre, 'padding-left:' || to_char((b.nivel - 1) * 14 + 6) || 'px'
                   || case when b.acepta_movimiento = 'N' then ';font-weight:bold' end)
              || n(p_signo * b.s, b.acepta_movimiento = 'N') || '</tr>');
            if b.acepta_movimiento = 'S' then
                v_tot := v_tot + p_signo * b.s;
            end if;
        end loop;
        w('<tr class="spx-tot"><td colspan="2"><b>Total ' || lower(p_titulo) || '</b></td>' || n(v_tot, true) || '</tr>');
        return v_tot;
    end seccion;
begin
    select e.nombre_empresa, e.rfc into v_emp, v_rif from empresas e where e.id_empresa = p_empresa;
    v_tit := case v_lib when 'DIARIO' then 'Libro diario'
                        when 'MAYOR' then 'Mayor anal&iacute;tico'
                        when 'RESULTADOS' then 'Estado de resultados'
                        when 'SITUACION' then 'Balance general (estado de situaci&oacute;n financiera)'
                        when 'IMPUESTOS' then 'Resumen de impuestos del per&iacute;odo'
                        when 'RETENCIONES' then 'Retenciones de IVA e ISLR'
                        when 'FLUJO' then 'Estado de flujo de efectivo (m&eacute;todo directo)'
                        when 'PATRIMONIO' then 'Estado de cambios en el patrimonio'
                        when 'INVENTARIOS' then 'Libro de inventarios'
                        else 'Balance de comprobaci&oacute;n' end;

    if v_xls then
        w('<html><head><meta charset="utf-8"></head><body><table border="1">'
          || '<tr><td colspan="7" style="font-weight:bold;font-size:14pt">' || sys.htf.escape_sc(v_emp) || '</td></tr>'
          || '<tr><td colspan="7">RIF: ' || sys.htf.escape_sc(v_rif) || '</td></tr>'
          || '<tr><td colspan="7" style="font-weight:bold">' || v_tit || '</td></tr>'
          || '<tr><td colspan="7">' || case when v_lib = 'SITUACION' then 'Al ' || to_char(v_hasta, 'DD/MM/YYYY')
             else 'Del ' || to_char(v_desde, 'DD/MM/YYYY') || ' al ' || to_char(v_hasta, 'DD/MM/YYYY') end
          || ' - generado el ' || to_char(sysdate, 'DD/MM/YYYY HH24:MI') || '</td></tr><tr></tr>');
    else
        w('<table class="spx-cc spx-libro">');
    end if;

    if v_lib = 'DIARIO' then
        w('<tr class="spx-th"><th>Fecha</th><th>Asiento</th><th>C&oacute;digo</th><th>Cuenta</th>'
          || '<th>Descripci&oacute;n</th><th class="num">Debe</th><th class="num">Haber</th></tr>');
        for a in (select id_asiento, fecha, anio, mes, numero, concepto, estado
                    from ctb_asientos
                   where id_empresa = p_empresa and estado in ('CONFIRMADO', 'REVERSADO')
                     and fecha between v_desde and v_hasta
                   order by fecha, anio, mes, numero) loop
            v_hay := true;
            w('<tr class="spx-grp">' || t(to_char(a.fecha, 'DD/MM/YYYY')) || t(asiento_ref(a.mes, a.anio, a.numero))
              || '<td colspan="5"' || case when v_xls then ' style="font-weight:bold"' end || '>'
              || sys.htf.escape_sc(a.concepto) || case when a.estado = 'REVERSADO' then ' (reversado)' end
              || '</td></tr>');
            for l in (select c.codigo, c.nombre, d.descripcion, d.debe, d.haber
                        from ctb_asiento_det d join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
                       where d.id_asiento = a.id_asiento order by d.linea) loop
                w('<tr><td></td><td></td>' || t(l.codigo) || t(l.nombre) || t(l.descripcion)
                  || n(l.debe) || n(l.haber) || '</tr>');
                v_td := v_td + l.debe;
                v_th := v_th + l.haber;
            end loop;
        end loop;
        if not v_hay then
            w('<tr><td colspan="7">No hay asientos confirmados en el periodo.</td></tr>');
        end if;
        w('<tr class="spx-tot"><td colspan="5"><b>TOTALES</b></td>' || n(v_td, true) || n(v_th, true) || '</tr>');

    elsif v_lib = 'RESULTADOS' then
        w('<tr class="spx-th"><th>C&oacute;digo</th><th>Cuenta</th><th class="num">Importe</th></tr>');
        v_ts := seccion('4.', 'INGRESOS', -1, v_desde, v_hasta, true);
        v_td := seccion('5.', 'COSTOS', 1, v_desde, v_hasta, true);
        v_th := seccion('6.', 'GASTOS', 1, v_desde, v_hasta, true);
        -- clase 7 del codigo agrupador del SAT (Mexico): resultado integral de financiamiento
        v_cxx := 0;
        select count(*) into v_saldo from ctb_cuentas where id_empresa = p_empresa and codigo = '7.';
        if v_saldo > 0 then
            v_cxx := seccion('7.', 'RESULTADO INTEGRAL DE FINANCIAMIENTO', 1, v_desde, v_hasta, true);
        end if;
        w('<tr class="spx-tot"><td colspan="2"><b>' || case when v_ts - v_td - v_th - v_cxx >= 0 then 'UTILIDAD' else 'P&Eacute;RDIDA' end
          || ' DEL PER&Iacute;ODO</b> (ingresos - costos - gastos' || case when v_saldo > 0 then ' - financiamiento' end
          || ')</td>' || n(v_ts - v_td - v_th - v_cxx, true) || '</tr>');

    elsif v_lib = 'SITUACION' then
        w('<tr class="spx-th"><th>C&oacute;digo</th><th>Cuenta</th><th class="num">Saldo</th></tr>');
        v_ts := seccion('1.', 'ACTIVO', 1, date '1900-01-01', v_hasta, false);
        v_td := seccion('2.', 'PASIVO', -1, date '1900-01-01', v_hasta, false);
        v_th := seccion('3.', 'PATRIMONIO', -1, date '1900-01-01', v_hasta, false);
        -- resultado aun no llevado al patrimonio por el cierre anual
        select nvl(sum(d.haber - d.debe), 0) into v_saldo
          from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
          join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
         where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_hasta
           and substr(c.codigo, 1, 1) in ('4', '5', '6', '7');
        w('<tr><td></td><td>Resultado del ejercicio a&uacute;n no cerrado</td>' || n(v_saldo, true) || '</tr>');
        w('<tr class="spx-tot"><td colspan="2"><b>Total pasivo + patrimonio + resultado</b></td>'
          || n(v_td + v_th + v_saldo, true) || '</tr>');
        w('<tr><td colspan="3">' || case when abs(v_ts - (v_td + v_th + v_saldo)) < 0.005 then 'Cuadra: activo = pasivo + patrimonio + resultado'
          else 'NO CUADRA: diferencia ' || to_char(v_ts - (v_td + v_th + v_saldo), 'FM999G999G999G990D00') end || '</td></tr>');

    elsif v_lib = 'IMPUESTOS' then
        -- desde los documentos del periodo (no hace falta haber contabilizado)
        declare
            v_bv number; v_iv number; v_bc number; v_ic number; v_rr number; v_ri number; v_rs number;
            v_gc number; v_gp number; v_nr number; v_rsc number;
        begin
            select nvl(sum(case when f.tipo_documento = 'NC' then -1 else 1 end * round(abs(f.subtotal) * nvl(nullif(f.tipo_cambio, 0), 1), 2)), 0),
                   nvl(sum(case when f.tipo_documento = 'NC' then -1 else 1 end * round(abs(f.monto_impuesto) * nvl(nullif(f.tipo_cambio, 0), 1), 2)), 0)
              into v_bv, v_iv
              from facturas f
             where f.id_empresa = p_empresa and f.tipo_documento in ('FAC', 'ND', 'NC')
               and f.estado <> 'PENDIENTE' and not (f.estado = 'ANULADA' and f.nro_control is null)
               and trunc(f.fecha_emision) between v_desde and v_hasta;
            select nvl(sum(case when c.tipo_documento = 'NC' then -1 else 1 end * round(abs(c.subtotal) * nvl(nullif(c.tipo_cambio, 0), 1), 2)), 0),
                   nvl(sum(case when c.tipo_documento = 'NC' then -1 else 1 end * round(abs(c.monto_impuesto) * nvl(nullif(c.tipo_cambio, 0), 1), 2)), 0)
              into v_bc, v_ic
              from compras c
             where c.id_empresa = p_empresa and c.estado not in ('BORRADOR', 'ANULADA')
               and trunc(c.fecha_emision) between v_desde and v_hasta;
            select nvl(sum(r.retencion_iva_bs), 0), count(case when r.retencion_iva_bs > 0 then 1 end),
                   nvl(sum(r.retencion_islr_bs), 0)
              into v_rr, v_nr, v_rsc
              from recibos r
             where r.id_empresa = p_empresa and r.estado = 'ACTIVO' and trunc(r.fecha_cobro) between v_desde and v_hasta;
            -- 2026-11-30 (V14): el IGTF percibido esta en las formas de cobro
            select nvl(sum(x.igtf_bs), 0) into v_gc
              from cobros_formas x join cobros c on c.id_cobro = x.id_cobro
             where x.id_empresa = p_empresa and x.estado = 'ACTIVO' and trunc(c.fecha_cobro) between v_desde and v_hasta;
            select nvl(sum(case when x.tipo = 'IVA' then x.retenido_bs end), 0), nvl(sum(case when x.tipo = 'ISLR' then x.retenido_bs end), 0)
              into v_ri, v_rs
              from retenciones x
             where x.id_empresa = p_empresa and x.estado not in ('ANULADO', 'ANULADA')
               and trunc(x.fecha_emision) between v_desde and v_hasta;
            select nvl(sum(p.igtf_bs), 0) into v_gp
              from pagos p
             where p.id_empresa = p_empresa and p.estado = 'ACTIVO' and trunc(p.fecha_pago) between v_desde and v_hasta;
            w('<tr class="spx-th"><th>Concepto</th><th class="num">Base (Bs)</th><th class="num">Impuesto (Bs)</th></tr>');
            w('<tr class="spx-grp"><td colspan="3"><b>IVA</b></td></tr>');
            w('<tr>' || '<td>Ventas (d&eacute;bito fiscal), notas de cr&eacute;dito restadas</td>' || n(v_bv) || n(v_iv) || '</tr>');
            w('<tr>' || '<td>Compras (cr&eacute;dito fiscal), notas de cr&eacute;dito restadas</td>' || n(v_bc) || n(v_ic) || '</tr>');
            w('<tr class="spx-tot"><td colspan="2"><b>Cuota del per&iacute;odo (d&eacute;bito - cr&eacute;dito)</b></td>' || n(v_iv - v_ic, true) || '</tr>');
            w('<tr>' || '<td>Retenciones de IVA que te hicieron los clientes (' || to_char(v_nr) || ' comprobantes)</td>' || '<td></td>' || n(v_rr) || '</tr>');
            w('<tr class="spx-tot"><td colspan="2"><b>'
              || case when v_iv - v_ic - v_rr >= 0 then 'IVA a pagar estimado' else 'Excedente de cr&eacute;dito estimado' end
              || '</b> (sin excedentes de meses anteriores)</td>' || n(abs(v_iv - v_ic - v_rr), true) || '</tr>');
            w('<tr>' || '<td>Retenciones de ISLR que te hicieron los clientes (anticipo del impuesto)</td>' || '<td></td>' || n(v_rsc) || '</tr>');
            w('<tr class="spx-grp"><td colspan="3"><b>RETENCIONES QUE SE ENTERAN AL SENIAT</b></td></tr>');
            w('<tr>' || '<td>Retenciones de IVA practicadas a proveedores</td>' || '<td></td>' || n(v_ri) || '</tr>');
            w('<tr>' || '<td>Retenciones de ISLR practicadas a proveedores</td>' || '<td></td>' || n(v_rs) || '</tr>');
            w('<tr class="spx-grp"><td colspan="3"><b>IGTF</b></td></tr>');
            w('<tr>' || '<td>IGTF percibido en cobros en divisa</td>' || '<td></td>' || n(v_gc) || '</tr>');
            w('<tr>' || '<td>IGTF pagado en pagos a proveedores (gasto)</td>' || '<td></td>' || n(v_gp) || '</tr>');
        end;

    elsif v_lib = 'RETENCIONES' then
        w('<tr class="spx-grp"><td colspan="6"><b>RETENCIONES DE IVA RECIBIDAS (las que te hicieron los clientes)</b></td></tr>');
        w('<tr class="spx-th"><th>Fecha</th><th>Comprobante</th><th>RIF</th><th>Cliente</th><th>Factura</th><th class="num">Retenido (Bs)</th></tr>');
        for r in (select r.fecha_cobro, r.nro_comprobante_retencion, c.rif, c.razon_social, f.folio_factura, r.retencion_iva_bs
                    from recibos r join facturas f on f.id_factura = r.id_factura
                    left join clientes c on c.id_cliente = f.id_cliente
                   where r.id_empresa = p_empresa and r.estado = 'ACTIVO' and nvl(r.retencion_iva_bs, 0) > 0
                     and trunc(r.fecha_cobro) between v_desde and v_hasta
                   order by r.fecha_cobro, r.id_recibo) loop
            v_hay := true;
            v_td := v_td + r.retencion_iva_bs;
            w('<tr>' || t(to_char(r.fecha_cobro, 'DD/MM/YYYY')) || t(r.nro_comprobante_retencion) || t(r.rif)
              || t(r.razon_social) || t(r.folio_factura) || n(r.retencion_iva_bs) || '</tr>');
        end loop;
        w('<tr class="spx-tot"><td colspan="5"><b>Total recibidas</b></td>' || n(v_td, true) || '</tr>');
        w('<tr class="spx-grp"><td colspan="6"><b>RETENCIONES PRACTICADAS A PROVEEDORES (se enteran al SENIAT)</b></td></tr>');
        w('<tr class="spx-th"><th>Fecha</th><th>Tipo / comprobante</th><th>RIF</th><th>Proveedor</th><th class="num">Base (Bs)</th><th class="num">Retenido (Bs)</th></tr>');
        for x in (select x.fecha_emision, x.tipo, x.numero_comprobante, p.rif, p.razon_social, x.base_imponible_bs, x.retenido_bs
                    from retenciones x left join proveedores p on p.id_proveedor = x.id_proveedor
                   where x.id_empresa = p_empresa and x.estado not in ('ANULADO', 'ANULADA')
                     and trunc(x.fecha_emision) between v_desde and v_hasta
                   order by x.tipo, x.fecha_emision, x.numero_comprobante) loop
            v_hay := true;
            if x.tipo = 'IVA' then v_th := v_th + x.retenido_bs; else v_ts := v_ts + x.retenido_bs; end if;
            w('<tr>' || t(to_char(x.fecha_emision, 'DD/MM/YYYY')) || t(x.tipo || ' ' || x.numero_comprobante) || t(x.rif)
              || t(x.razon_social) || n(x.base_imponible_bs) || n(x.retenido_bs) || '</tr>');
        end loop;
        w('<tr class="spx-tot"><td colspan="5"><b>Total practicadas de IVA</b></td>' || n(v_th, true) || '</tr>');
        w('<tr class="spx-tot"><td colspan="5"><b>Total practicadas de ISLR</b></td>' || n(v_ts, true) || '</tr>');

    elsif v_lib = 'FLUJO' then
        -- metodo directo: los movimientos de las cuentas de caja y bancos (1.1.1.) por su origen
        select nvl(sum(d.debe - d.haber), 0) into v_saldo
          from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
          join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
         where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha < v_desde
           and c.codigo like '1.1.1.%';
        w('<tr class="spx-th"><th>Concepto</th><th class="num">Entradas</th><th class="num">Salidas</th><th class="num">Neto</th></tr>');
        w('<tr class="spx-grp"><td><b>Efectivo al inicio (caja y bancos)</b></td><td></td><td></td>' || n(v_saldo, true) || '</tr>');
        for f in (select case a.doc_tipo when 'RECIBO' then '1 Cobros a clientes'
                                        when 'PAGO' then '2 Pagos a proveedores'
                                        when 'SENIAT' then '3 Pagos de impuestos (SENIAT)'
                                        else '4 Otros movimientos (asientos manuales y traspasos)' end grupo,
                         sum(d.debe) entra, sum(d.haber) sale
                    from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
                    join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
                   where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO')
                     and a.fecha between v_desde and v_hasta and c.codigo like '1.1.1.%'
                   group by case a.doc_tipo when 'RECIBO' then '1 Cobros a clientes'
                                           when 'PAGO' then '2 Pagos a proveedores'
                                           when 'SENIAT' then '3 Pagos de impuestos (SENIAT)'
                                           else '4 Otros movimientos (asientos manuales y traspasos)' end
                   order by 1) loop
            v_hay := true;
            v_td := v_td + f.entra;
            v_th := v_th + f.sale;
            w('<tr>' || t(substr(f.grupo, 3)) || n(f.entra) || n(f.sale) || n(f.entra - f.sale) || '</tr>');
        end loop;
        if not v_hay then
            w('<tr><td colspan="4">No hubo movimientos de caja ni de bancos en el per&iacute;odo.</td></tr>');
        end if;
        w('<tr class="spx-tot"><td><b>Variaci&oacute;n del per&iacute;odo</b></td>' || n(v_td, true) || n(v_th, true) || n(v_td - v_th, true) || '</tr>');
        w('<tr class="spx-tot"><td><b>Efectivo al final</b></td><td></td><td></td>' || n(v_saldo + v_td - v_th, true) || '</tr>');

    elsif v_lib = 'PATRIMONIO' then
        w('<tr class="spx-th"><th>C&oacute;digo</th><th>Cuenta</th><th class="num">Saldo inicial</th><th class="num">Aumentos</th>'
          || '<th class="num">Disminuciones</th><th class="num">Saldo final</th></tr>');
        for c in (select c.codigo, c.nombre,
                         nvl(sum(case when a.fecha < v_desde then d.haber - d.debe end), 0) ini,
                         nvl(sum(case when a.fecha >= v_desde then d.haber end), 0) aum,
                         nvl(sum(case when a.fecha >= v_desde then d.debe end), 0) dis
                    from ctb_cuentas c
                    join ctb_asiento_det d on d.id_cuenta_ctb = c.id_cuenta_ctb
                    join ctb_asientos a on a.id_asiento = d.id_asiento
                   where c.id_empresa = p_empresa and c.codigo like '3.%'
                     and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_hasta
                   group by c.codigo, c.nombre
                   order by c.codigo) loop
            v_hay := true;
            v_ts := v_ts + c.ini;
            v_td := v_td + c.aum;
            v_th := v_th + c.dis;
            w('<tr>' || t(c.codigo) || t(c.nombre) || n(c.ini) || n(c.aum) || n(c.dis) || n(c.ini + c.aum - c.dis) || '</tr>');
        end loop;
        -- resultado aun no llevado al patrimonio (antes y durante el periodo)
        select nvl(sum(case when a.fecha < v_desde then d.haber - d.debe end), 0),
               nvl(sum(case when a.fecha >= v_desde then d.haber - d.debe end), 0)
          into v_saldo, v_cxx
          from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
          join ctb_cuentas c on c.id_cuenta_ctb = d.id_cuenta_ctb
         where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_hasta
           and substr(c.codigo, 1, 1) in ('4', '5', '6', '7');
        w('<tr><td></td>' || '<td>Resultado del ejercicio a&uacute;n no cerrado</td>' || n(v_saldo) || n(greatest(v_cxx, 0)) || n(greatest(-v_cxx, 0))
          || n(v_saldo + v_cxx) || '</tr>');
        w('<tr class="spx-tot"><td colspan="2"><b>Total patrimonio</b></td>' || n(v_ts + v_saldo, true)
          || n(v_td + greatest(v_cxx, 0), true) || n(v_th + greatest(-v_cxx, 0), true)
          || n(v_ts + v_td - v_th + v_saldo + v_cxx, true) || '</tr>');

    elsif v_lib = 'INVENTARIOS' then
        w('<tr class="spx-th"><th>C&oacute;digo</th><th>Art&iacute;culo</th><th class="num">Exist. inicial</th><th class="num">Entradas</th>'
          || '<th class="num">Salidas</th><th class="num">Exist. final</th><th class="num">Valor inicial (Bs)</th>'
          || '<th class="num">Valor final (Bs)</th></tr>');
        for k in (select p.codigo, p.nombre,
                         nvl(sum(case when m.fecha_movimiento < v_desde then pkg_inventario.fn_signo(m.tipo_movimiento) * m.cantidad end), 0) qi,
                         nvl(sum(case when m.fecha_movimiento >= v_desde and pkg_inventario.fn_signo(m.tipo_movimiento) > 0 then m.cantidad end), 0) qe,
                         nvl(sum(case when m.fecha_movimiento >= v_desde and pkg_inventario.fn_signo(m.tipo_movimiento) < 0 then m.cantidad end), 0) qs,
                         nvl(sum(case when m.fecha_movimiento < v_desde then pkg_inventario.fn_signo(m.tipo_movimiento) * m.costo_total_bs end), 0) vi,
                         nvl(sum(pkg_inventario.fn_signo(m.tipo_movimiento) * m.costo_total_bs), 0) vf
                    from kardex_mov m join producto_servicio p on p.id_producto_servicio = m.id_producto_servicio
                   where m.id_empresa = p_empresa and m.fecha_movimiento < v_hasta + 1
                   group by p.codigo, p.nombre
                   order by p.nombre) loop
            v_hay := true;
            v_ts := v_ts + k.vi;
            v_td := v_td + k.vf;
            w('<tr>' || t(k.codigo) || t(k.nombre) || n(k.qi) || n(k.qe) || n(k.qs) || n(k.qi + k.qe - k.qs)
              || n(k.vi) || n(k.vf) || '</tr>');
        end loop;
        if not v_hay then
            w('<tr><td colspan="8">No hay movimientos de inventario hasta la fecha de corte.</td></tr>');
        end if;
        w('<tr class="spx-tot"><td colspan="6"><b>Total del inventario</b></td>' || n(v_ts, true) || n(v_td, true) || '</tr>');
        begin
            select nvl(sum(d.debe - d.haber), 0) into v_saldo
              from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
             where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_hasta
               and d.id_cuenta_ctb = pkg_contabilidad.fn_cuenta(p_empresa, 'INVENTARIO');
            w('<tr><td colspan="7">Inventario seg&uacute;n la contabilidad (cuenta de inventario)'
              || case when abs(v_saldo - v_td) < 0.05 then ': coincide con el kardex'
                      else ': difiere del kardex (contabiliza los meses pendientes)' end || '</td>' || n(v_saldo, true) || '</tr>');
        exception
            when others then
                null;   -- sin plan de cuentas: solo el kardex
        end;

    elsif v_lib = 'MAYOR' then
        w('<tr class="spx-th"><th>Fecha</th><th>Asiento</th><th>Concepto</th><th>Descripci&oacute;n</th>'
          || '<th class="num">Debe</th><th class="num">Haber</th><th class="num">Saldo</th></tr>');
        for c in (select c.id_cuenta_ctb, c.codigo, c.nombre,
                         nvl(sum(case when a.fecha < v_desde then d.debe - d.haber end), 0) ini,
                         count(case when a.fecha >= v_desde then 1 end) movs
                    from ctb_cuentas c
                    join ctb_asiento_det d on d.id_cuenta_ctb = c.id_cuenta_ctb
                    join ctb_asientos a on a.id_asiento = d.id_asiento
                   where c.id_empresa = p_empresa
                     and (p_id_cuenta is null or c.id_cuenta_ctb = p_id_cuenta)
                     and a.estado in ('CONFIRMADO', 'REVERSADO') and a.fecha <= v_hasta
                   group by c.id_cuenta_ctb, c.codigo, c.nombre
                  having count(case when a.fecha >= v_desde then 1 end) > 0
                      or nvl(sum(case when a.fecha < v_desde then d.debe - d.haber end), 0) <> 0
                   order by c.codigo) loop
            v_hay := true;
            v_saldo := c.ini;
            w('<tr class="spx-grp"><td colspan="7"' || case when v_xls then ' style="font-weight:bold"' end || '>'
              || sys.htf.escape_sc(c.codigo || '  ' || c.nombre) || '</td></tr>');
            w('<tr><td colspan="4">Saldo inicial</td><td></td><td></td>' || n(c.ini) || '</tr>');
            v_td := 0;
            v_th := 0;
            for l in (select a.fecha, a.anio, a.mes, a.numero, a.concepto, d.descripcion, d.debe, d.haber
                        from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
                       where d.id_cuenta_ctb = c.id_cuenta_ctb and a.estado in ('CONFIRMADO', 'REVERSADO')
                         and a.fecha between v_desde and v_hasta
                       order by a.fecha, a.anio, a.mes, a.numero, d.linea) loop
                v_saldo := v_saldo + l.debe - l.haber;
                v_td := v_td + l.debe;
                v_th := v_th + l.haber;
                w('<tr>' || t(to_char(l.fecha, 'DD/MM/YYYY')) || t(asiento_ref(l.mes, l.anio, l.numero))
                  || t(l.concepto) || t(l.descripcion) || n(l.debe) || n(l.haber) || n(v_saldo) || '</tr>');
            end loop;
            w('<tr class="spx-tot"><td colspan="4"><b>Total ' || sys.htf.escape_sc(c.codigo) || '</b></td>'
              || n(v_td, true) || n(v_th, true) || n(v_saldo, true) || '</tr>');
        end loop;
        if not v_hay then
            w('<tr><td colspan="7">La cuenta no tiene movimientos ni saldo en el periodo.</td></tr>');
        end if;

    else
        w('<tr class="spx-th"><th>C&oacute;digo</th><th>Descripci&oacute;n</th><th class="num">Saldo inicial</th>'
          || '<th class="num">Debe</th><th class="num">Haber</th><th class="num">Saldo actual</th><th></th></tr>');
        for b in (with mov as (
                      select d.id_cuenta_ctb,
                             sum(case when a.fecha < v_desde then d.debe - d.haber else 0 end) ini,
                             sum(case when a.fecha >= v_desde then d.debe else 0 end) debe,
                             sum(case when a.fecha >= v_desde then d.haber else 0 end) haber
                        from ctb_asiento_det d join ctb_asientos a on a.id_asiento = d.id_asiento
                       where a.id_empresa = p_empresa and a.estado in ('CONFIRMADO', 'REVERSADO')
                         and a.fecha <= v_hasta
                       group by d.id_cuenta_ctb),
                  hoja as (
                      select c.codigo, m.ini, m.debe, m.haber
                        from ctb_cuentas c join mov m on m.id_cuenta_ctb = c.id_cuenta_ctb)
                  select c.codigo, c.nombre, c.nivel, c.acepta_movimiento,
                         sum(h.ini) ini, sum(h.debe) debe, sum(h.haber) haber
                    from ctb_cuentas c
                    join hoja h on (h.codigo = c.codigo
                                    or (c.acepta_movimiento = 'N' and substr(h.codigo, 1, length(c.codigo)) = c.codigo))
                   where c.id_empresa = p_empresa
                   group by c.codigo, c.nombre, c.nivel, c.acepta_movimiento
                  having sum(h.ini) <> 0 or sum(h.debe) <> 0 or sum(h.haber) <> 0
                   order by c.codigo) loop
            v_hay := true;
            w('<tr' || case when b.acepta_movimiento = 'N' then ' class="spx-grp"' end || '>'
              || t(b.codigo) || t(b.nombre, 'padding-left:' || ((b.nivel - 1) * 14 + 6) || 'px'
                                   || case when b.acepta_movimiento = 'N' then ';font-weight:bold' end)
              || n(b.ini, b.acepta_movimiento = 'N') || n(b.debe, b.acepta_movimiento = 'N')
              || n(b.haber, b.acepta_movimiento = 'N') || n(b.ini + b.debe - b.haber, b.acepta_movimiento = 'N')
              || '<td></td></tr>');
            if b.acepta_movimiento = 'S' then
                v_ts := v_ts + b.ini;
                v_td := v_td + b.debe;
                v_th := v_th + b.haber;
            end if;
        end loop;
        if not v_hay then
            w('<tr><td colspan="7">No hay movimientos hasta la fecha de corte.</td></tr>');
        end if;
        w('<tr class="spx-tot"><td colspan="2"><b>Total balance de comprobaci&oacute;n</b></td>'
          || n(v_ts, true) || n(v_td, true) || n(v_th, true) || n(v_ts + v_td - v_th, true)
          || '<td>' || case when v_td = v_th then 'Cuadra' else 'NO CUADRA' end || '</td></tr>');
    end if;

    w('</table>');
    if v_xls then
        w('<p>Saldos = debe - haber (los acreedores salen negativos). Moneda funcional de la empresa.</p></body></html>');
    end if;
    return v_html;
exception
    when no_data_found then
        return null;
end fn_ctb_libro;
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
