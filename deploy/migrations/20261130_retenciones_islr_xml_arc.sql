-- =============================================================================
-- 20261130_retenciones_islr_xml_arc.sql
--
-- V2 del cronograma (2026-11-30): XML de retenciones de ISLR para el SENIAT (fn_xml_retenciones_islr)
-- y comprobante anual ARC por proveedor (fn_imprimir_arc). La regla del RIF del SENIAT pasa a
-- fn_rif_seniat, que tambien usa el TXT de retenciones de IVA. Las paginas (18, 26, 57 y 58) van en el
-- export. Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261130_retenciones_islr_xml_arc.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

create or replace function fn_rif_seniat (p_rif in varchar2) return varchar2 deterministic is
    v varchar2(40) := replace(replace(upper(trim(p_rif)), '-', ''), ' ', '');
begin
    if substr(v, 1, 1) in ('V', 'E') and regexp_like(substr(v, 2), '^[0-9]{7,8}$') then
        v := substr(v, 1, 1) || lpad(substr(v, 2), 9, '0');
    end if;
    return v;
end fn_rif_seniat;
/

create or replace function fn_txt_retenciones_iva (
    p_id_empresa in number,
    p_mes        in number,
    p_anio       in number,
    p_periodo    in varchar2 default 'MES'    -- 'MES' | 'Q1' | 'Q2'
) return clob is
    c_tab   constant varchar2(1) := chr(9);
    c_fin   constant varchar2(2) := chr(13) || chr(10);
    v_txt   clob;
    v_desde date;
    v_hasta date;
    v_rif   varchar2(20);
    v_n     number := 0;
    v_malos varchar2(4000);

    -- 2026-11-30: la regla vive en fn_rif_seniat (la comparten el TXT, el XML de ISLR y el ARC).
    function rif(p in varchar2) return varchar2 is
    begin
        return fn_rif_seniat(p);
    end;

    function imp(p in number) return varchar2 is
    begin
        return to_char(round(nvl(p, 0), 2), 'FM999999999999990D00', 'nls_numeric_characters=''.,''');
    end;
begin
    if p_mes is null or p_mes not between 1 and 12 or p_anio is null then
        raise_application_error(-20195, 'Indica el mes y el anio de las retenciones.');
    end if;

    v_desde := to_date(to_char(p_anio) || lpad(to_char(p_mes), 2, '0') || '01', 'YYYYMMDD');
    v_hasta := last_day(v_desde);
    if upper(nvl(p_periodo, 'MES')) = 'Q1' then
        v_hasta := v_desde + 14;
    elsif upper(nvl(p_periodo, 'MES')) = 'Q2' then
        v_desde := v_desde + 15;
    end if;

    select max(rfc) into v_rif from empresas where id_empresa = p_id_empresa;
    if v_rif is null then
        raise_application_error(-20195, 'La empresa no tiene RIF: cargalo en Administracion antes de generar el TXT.');
    end if;
    v_rif := rif(v_rif);

    if not regexp_like(v_rif, '^[JVEGPC][0-9]{9}$') then
        raise_application_error(-20195, 'El RIF de la empresa (' || v_rif || ') no tiene letra y 9 digitos: '
            || 'corrigelo en Administracion antes de generar el TXT.');
    end if;

    -- (bucle y no listagg: la funcion local rif() no se puede usar dentro de SQL)
    for p in (select distinct pr.razon_social, pr.rif
                from retenciones r
                join proveedores pr on pr.id_proveedor = r.id_proveedor
               where r.id_empresa = p_id_empresa and r.tipo = 'IVA' and r.estado = 'EMITIDO'
                 and r.fecha_emision >= v_desde and r.fecha_emision < v_hasta + 1
               order by pr.razon_social) loop
        if not regexp_like(nvl(rif(p.rif), '#'), '^[JVEGPC][0-9]{9}$') then
            v_malos := substr(v_malos || case when v_malos is not null then ', ' end
                              || p.razon_social || ' (' || p.rif || ')', 1, 1500);
        end if;
    end loop;
    if v_malos is not null then
        raise_application_error(-20195, 'El SENIAT rechazaria el archivo: estos proveedores no tienen un RIF '
            || 'valido (letra y 9 digitos): ' || v_malos || '. Corrige su RIF en Proveedores y vuelve a generarlo.');
    end if;

    dbms_lob.createtemporary(v_txt, true);
    for r in (select r.periodo_anio, r.periodo_mes, r.numero_comprobante, p.rif rif_prov,
                     d.fecha_factura, d.tipo_documento, d.nro_factura, d.nro_nota_debito,
                     d.nro_nota_credito, d.nro_control, d.nro_factura_afectada,
                     d.base_imponible_bs, d.retenido_bs,
                     d.porcentaje,
                     round(co.monto_total * nvl(nullif(co.tipo_cambio, 0), 1), 2) as total_doc_bs,
                     case when row_number() over (partition by d.id_retencion, d.id_compra
                                                  order by d.id_linea) = 1 then
                          (select round(nvl(sum(x.subtotal_bs), 0), 2)
                             from compras_det x
                            where x.id_compra = d.id_compra
                              and nvl(x.porcentaje_impuesto, 0) = 0
                              and not exists (select 1 from impuestos i
                                               where i.id_impuesto = x.id_impuesto
                                                 and (i.cod_impuesto = 'IGTF' or nvl(i.es_retencion, 'N') = 'S')))
                          else 0 end as exento_bs
                from retenciones r
                join retenciones_det d on d.id_retencion = r.id_retencion
                join proveedores p     on p.id_proveedor = r.id_proveedor
                join compras co        on co.id_compra = d.id_compra
               where r.id_empresa = p_id_empresa
                 and r.tipo = 'IVA'
                 and r.estado = 'EMITIDO'
                 and r.fecha_emision >= v_desde
                 and r.fecha_emision <  v_hasta + 1
               order by r.numero_comprobante, d.id_linea) loop
        v_n := v_n + 1;
        dbms_lob.append(v_txt,
               v_rif
            || c_tab || to_char(r.periodo_anio) || lpad(to_char(r.periodo_mes), 2, '0')
            || c_tab || to_char(r.fecha_factura, 'YYYY-MM-DD')
            || c_tab || 'C'
            || c_tab || case upper(r.tipo_documento) when 'ND' then '02' when 'NC' then '03' else '01' end
            || c_tab || rif(r.rif_prov)
            || c_tab || nvl(trim(case upper(r.tipo_documento)
                                     when 'ND' then r.nro_nota_debito
                                     when 'NC' then r.nro_nota_credito
                                     else r.nro_factura end), '0')
            || c_tab || nvl(trim(r.nro_control), '0')
            || c_tab || imp(r.total_doc_bs)
            || c_tab || imp(r.base_imponible_bs)
            || c_tab || imp(r.retenido_bs)
            || c_tab || nvl(trim(r.nro_factura_afectada), '0')
            || c_tab || r.numero_comprobante
            || c_tab || imp(r.exento_bs)
            || c_tab || imp(r.porcentaje)
            || c_tab || '0'
            || c_fin);
    end loop;

    if v_n = 0 then
        raise_application_error(-20195,
            'No hay comprobantes de retencion de IVA emitidos del ' || to_char(v_desde, 'DD/MM/YYYY')
            || ' al ' || to_char(v_hasta, 'DD/MM/YYYY') || '.');
    end if;
    return v_txt;
end fn_txt_retenciones_iva;
/

create or replace function fn_xml_retenciones_islr (
    p_id_empresa in number,
    p_mes        in number,
    p_anio       in number
) return clob is
    v_xml   clob;
    v_desde date;
    v_hasta date;
    v_rif   varchar2(40);
    v_n     number := 0;
    v_malos varchar2(2000);

    function imp(p in number) return varchar2 is
    begin
        return to_char(round(nvl(p, 0), 2), 'FM999999999999990D00', 'nls_numeric_characters=''.,''');
    end;

    function digitos(p in varchar2, p_vacio in varchar2) return varchar2 is
        v varchar2(60) := regexp_replace(nvl(p, ''), '[^0-9]', '');
    begin
        return nvl(v, p_vacio);
    end;
begin
    if p_mes is null or p_mes not between 1 and 12 or p_anio is null then
        raise_application_error(-20198, 'Indica el mes y el anio de las retenciones.');
    end if;
    v_desde := to_date(to_char(p_anio) || lpad(to_char(p_mes), 2, '0') || '01', 'YYYYMMDD');
    v_hasta := last_day(v_desde);

    select max(fn_rif_seniat(rfc)) into v_rif from empresas where id_empresa = p_id_empresa;
    if v_rif is null or not regexp_like(v_rif, '^[JVEGPC][0-9]{9}$') then
        raise_application_error(-20198, 'El RIF de la empresa (' || nvl(v_rif, 'vacio')
            || ') no tiene letra y 9 digitos: corrigelo en Administracion.');
    end if;

    for p in (select distinct pr.razon_social, pr.rif
                from retenciones r join proveedores pr on pr.id_proveedor = r.id_proveedor
               where r.id_empresa = p_id_empresa and r.tipo = 'ISLR' and r.estado = 'EMITIDO'
                 and r.fecha_emision >= v_desde and r.fecha_emision < v_hasta + 1
               order by pr.razon_social) loop
        if not regexp_like(nvl(fn_rif_seniat(p.rif), '#'), '^[JVEGPC][0-9]{9}$') then
            v_malos := substr(v_malos || case when v_malos is not null then ', ' end
                              || p.razon_social || ' (' || p.rif || ')', 1, 1500);
        end if;
    end loop;
    if v_malos is not null then
        raise_application_error(-20198, 'El SENIAT rechazaria el archivo: estos proveedores no tienen un RIF '
            || 'valido (letra y 9 digitos): ' || v_malos || '. Corrige su RIF en Proveedores y vuelve a generarlo.');
    end if;

    dbms_lob.createtemporary(v_xml, true);
    dbms_lob.append(v_xml, '<?xml version="1.0" encoding="ISO-8859-1"?>' || chr(13) || chr(10)
        || '<RelacionRetencionesISLR RifAgente="' || v_rif || '" Periodo="'
        || to_char(p_anio) || lpad(to_char(p_mes), 2, '0') || '">' || chr(13) || chr(10));
    for r in (select pr.rif, d.nro_factura, d.nro_control, d.fecha_factura, r.codigo_concepto,
                     d.base_imponible_bs, d.tarifa
                from retenciones r
                join retenciones_det d on d.id_retencion = r.id_retencion
                join proveedores pr    on pr.id_proveedor = r.id_proveedor
               where r.id_empresa = p_id_empresa and r.tipo = 'ISLR' and r.estado = 'EMITIDO'
                 and r.fecha_emision >= v_desde and r.fecha_emision < v_hasta + 1
               order by r.numero_comprobante, d.id_linea) loop
        v_n := v_n + 1;
        dbms_lob.append(v_xml,
               '  <DetalleRetencion>' || chr(13) || chr(10)
            || '    <RifRetenido>' || fn_rif_seniat(r.rif) || '</RifRetenido>' || chr(13) || chr(10)
            || '    <NumeroFactura>' || digitos(r.nro_factura, '0') || '</NumeroFactura>' || chr(13) || chr(10)
            || '    <NumeroControl>' || digitos(r.nro_control, 'NA') || '</NumeroControl>' || chr(13) || chr(10)
            || '    <FechaOperacion>' || to_char(r.fecha_factura, 'DD/MM/YYYY') || '</FechaOperacion>' || chr(13) || chr(10)
            || '    <CodigoConcepto>' || lpad(trim(r.codigo_concepto), 3, '0') || '</CodigoConcepto>' || chr(13) || chr(10)
            || '    <MontoOperacion>' || imp(r.base_imponible_bs) || '</MontoOperacion>' || chr(13) || chr(10)
            || '    <PorcentajeRetencion>' || imp(r.tarifa) || '</PorcentajeRetencion>' || chr(13) || chr(10)
            || '  </DetalleRetencion>' || chr(13) || chr(10));
    end loop;
    if v_n = 0 then
        raise_application_error(-20198, 'No hay comprobantes de retencion de ISLR emitidos en '
            || to_char(v_desde, 'MM/YYYY') || '.');
    end if;
    dbms_lob.append(v_xml, '</RelacionRetencionesISLR>' || chr(13) || chr(10));
    return v_xml;
end fn_xml_retenciones_islr;
/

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

declare
    v_n number;
begin
    dbms_utility.compile_schema('WKSP_SYPEXWS', false);
    select count(*) into v_n from all_objects
     where owner = 'WKSP_SYPEXWS' and status = 'VALID'
       and object_name in ('FN_RIF_SENIAT', 'FN_TXT_RETENCIONES_IVA', 'FN_XML_RETENCIONES_ISLR', 'FN_IMPRIMIR_ARC');
    if v_n <> 4 then
        raise_application_error(-20100, 'Las funciones de retenciones no quedaron VALID');
    end if;
end;
/
