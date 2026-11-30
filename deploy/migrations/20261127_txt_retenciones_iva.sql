-- =============================================================================
-- 20261127_txt_retenciones_iva.sql
--
-- TXT de retenciones de IVA para el portal del SENIAT (V1 del cronograma). Crea
-- fn_txt_retenciones_iva; el boton «TXT retenciones IVA (SENIAT)» del Libro de compras y
-- ventas (18) lo baja por la pagina 26 (export). Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261127_txt_retenciones_iva.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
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

    function rif(p in varchar2) return varchar2 is
        v varchar2(40) := replace(replace(upper(trim(p)), '-', ''), ' ', '');
    begin
        if substr(v, 1, 1) in ('V', 'E') and regexp_like(substr(v, 2), '^[0-9]{7,8}$') then
            v := substr(v, 1, 1) || lpad(substr(v, 2), 9, '0');
        end if;
        return v;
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

declare
    v_n number;
begin
    select count(*) into v_n from all_objects
     where owner = 'WKSP_SYPEXWS' and object_name = 'FN_TXT_RETENCIONES_IVA' and status = 'VALID';
    if v_n <> 1 then
        raise_application_error(-20100, 'FN_TXT_RETENCIONES_IVA no quedo VALID');
    end if;
end;
/
