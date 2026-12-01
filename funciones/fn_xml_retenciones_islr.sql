-- =============================================================================
-- fn_xml_retenciones_islr.sql
--
-- Archivo XML de retenciones de ISLR para el portal del SENIAT (V2 del cronograma, 2026-11-30).
-- El agente de retencion lo declara cada mes («Relacion de retenciones ISLR»).
--
-- Estructura (manual tecnico del SENIAT, la misma que generan Profit (XMLAD2) y otros sistemas):
--
--   <?xml version="1.0" encoding="ISO-8859-1"?>
--   <RelacionRetencionesISLR RifAgente="J123456789" Periodo="AAAAMM">
--     <DetalleRetencion>
--       <RifRetenido>V012345678</RifRetenido>          letra + 9 digitos
--       <NumeroFactura>123</NumeroFactura>             solo digitos
--       <NumeroControl>123456</NumeroControl>          solo digitos (NA si no tiene)
--       <FechaOperacion>DD/MM/AAAA</FechaOperacion>    fecha de la factura
--       <CodigoConcepto>002</CodigoConcepto>           codigo del concepto de ISLR
--       <MontoOperacion>1000.00</MontoOperacion>       monto sujeto a retencion, punto decimal
--       <PorcentajeRetencion>3.00</PorcentajeRetencion>
--     </DetalleRetencion>
--   </RelacionRetencionesISLR>
--
-- Toma los comprobantes de ISLR EMITIDOS cuya fecha de emision cae en el mes, con sus lineas de
-- RETENCIONES_DET. Errores para el usuario en -20198: sin retenciones, RIF de la empresa o de un
-- proveedor que no es letra + 9 digitos (el portal rechaza el archivo entero).
-- Pendiente: validarlo con la «prueba de carga» del portal.
-- =============================================================================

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
