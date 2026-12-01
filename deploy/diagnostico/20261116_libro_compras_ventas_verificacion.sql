-- =============================================================================
-- 20261116_libro_compras_ventas_verificacion.sql
--
-- Libro unificado por pais (Task 8). Sustituye a 20261116_libro_ventas_verificacion.
-- 2026-12-01: Venezuela pasa al formato del SENIAT (libros de ventas y de compras separados, desde
-- V_LIBRO_VENTAS / V_LIBRO_COMPRAS; Excel y PDF de fn_libro_seniat). L2, L4-L8, L10, L11 y L13 se
-- reescribieron sobre las vistas; L15 y L16 son nuevos.
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261116_libro_compras_ventas_verificacion.sql
-- FALLAS=0 = EXITO.
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

begin
    begin execute immediate 'drop table tmp_lcv_fallas purge'; exception when others then null; end;
end;
/

create table tmp_lcv_fallas (caso varchar2(300))
/

-- L1: pagina 18 con el alias nuevo.
insert into tmp_lcv_fallas
select substrb('L1: no existe la pagina 18 con alias LIBRO-COMPRAS-VENTAS', 1, 300)
  from dual
 where not exists (select 1 from apex_application_pages
                    where application_id = 100 and page_id = 18
                      and upper(page_alias) = 'LIBRO-COMPRAS-VENTAS');
/

-- L2 (2026-12-01, formato del SENIAT): Venezuela tiene dos libros, ventas (libro-ve) y compras
-- (libro-compras), que leen las vistas V_LIBRO_VENTAS y V_LIBRO_COMPRAS con la empresa activa.
insert into tmp_lcv_fallas
select substrb('L2: falta la region ' || x.r || ' sobre ' || x.v, 1, 300)
  from (select 'libro-ve' r, 'V_LIBRO_VENTAS' v from dual
        union all select 'libro-compras', 'V_LIBRO_COMPRAS' from dual) x
 where not exists (select 1 from apex_application_page_regions r
                    where r.application_id = 100 and r.page_id = 18
                      and r.region_static_id = x.r
                      and r.source_type_plugin_static_id = 'NATIVE_IR'
                      and instr(upper(r.region_source), x.v) > 0
                      and instr(upper(r.region_source), 'F_EMPRESA_ACTIVA') > 0
                      and instr(upper(r.region_source), 'FN_PERIODO_DESDE') > 0);
/

-- L3: la region de Mexico trae el 8 % y NO la retencion.
insert into tmp_lcv_fallas
select substrb('L3: la region libro-mx no trae base8/iva8 o menciona retencion', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_regions r
                    where r.application_id = 100 and r.page_id = 18
                      and r.region_static_id = 'libro-mx'
                      and r.source_type_plugin_static_id = 'NATIVE_IR'
                      and instr(upper(r.region_source), 'BASE8') > 0
                      and instr(upper(r.region_source), 'IVA8') > 0
                      and instr(upper(r.region_source), 'RETENCION') = 0);
/

-- L4, L5 y L13: los libros de 11/2026 tienen documentos y cada fila cuadra; una factura emitida con
-- retencion sale con su IVA retenido y un borrador (PENDIENTE) no sale (2026-12-01: el libro solo
-- registra documentos emitidos). La factura de prueba vive en un SAVEPOINT: los fallos se anotan
-- DESPUES del rollback o se perderian.
declare
    v_n   number;
    v_cli number;
    v_fac number;
    v_f1  varchar2(300);
    v_f2  varchar2(300);
    v_f3  varchar2(300);
    v_f4  varchar2(300);
begin
    savepoint sp_l4;

    select count(*) into v_n from v_libro_ventas
     where id_empresa = 1 and fecha_emision >= date '2026-11-01' and fecha_emision < date '2026-12-01';
    if v_n = 0 then
        v_f1 := 'L4: el libro de ventas de 11/2026 sale vacio';
    end if;

    select count(*) into v_n
      from (select total_con_iva t, no_gravadas + base_imponible + iva s from v_libro_ventas
            union all
            select total_con_iva, sin_credito + base_imponible + iva from v_libro_compras)
     where abs(t - s) > 0.01;
    if v_n > 0 then
        v_f2 := 'L5: ' || v_n || ' fila(s) donde el total con IVA no es no gravadas + base + IVA';
    end if;

    insert into clientes (id_empresa, rif, razon_social, es_agente_retencion, porcentaje_retencion)
    values (1, 'J-TESTLCV-1', 'Cliente agente del libro', 'S', 75)
    returning id_cliente into v_cli;

    pkg_facturacion.prc_guardar_factura(
        p_id_factura => v_fac, p_id_empresa => 1, p_folio_factura => 'LCV-1',
        p_id_cliente => v_cli, p_id_presupuesto => null,
        p_rfc_emisor => 'J-1', p_rfc_receptor => 'J-2', p_uuid_fiscal => null,
        p_uso_cfdi => null, p_forma_pago => null, p_metodo_pago => null,
        p_condicion_pago => null, p_fecha_emision => '16/11/2026',
        p_fecha_vencimiento => null, p_estado => 'PENDIENTE',
        p_subtotal => 100, p_monto_impuesto => 16, p_monto_total => 116,
        p_observaciones => null, p_cod_moneda => 'VES', p_tipo_cambio => 1,
        p_usuario => 'admin', p_tipo_documento => 'FAC',
        p_nro_comprobante_retencion => '20261100000003');

    insert into facturas_det (id_factura, num_linea, descripcion, cantidad, precio_unitario,
                              id_impuesto, porcentaje_impuesto, monto_impuesto, subtotal_linea,
                              monto_total_linea, tasa_cambio_aplicada, subtotal_bs, total_bs)
    values (v_fac, 1, 'Servicio', 1, 100, 1, 16, 16, 100, 116, 1, 100, 116);

    select count(*) into v_n from v_libro_ventas where id_doc = v_fac;
    if v_n > 0 then
        v_f4 := 'L13: un borrador (PENDIENTE) sale en el libro';
    end if;

    update facturas set estado = 'TIMBRADA', retencion_iva_bs = 12 where id_factura = v_fac;
    select count(*) into v_n from v_libro_ventas
     where id_doc = v_fac and iva_retenido = 12 and comprobante = '20261100000003'
       and base_imponible = 100 and iva = 16 and alicuota = 16 and transaccion = '01-reg';
    if v_n = 0 then
        v_f3 := 'L13: la factura emitida no sale con su base, IVA, comprobante e IVA retenido';
    end if;

    rollback to sp_l4;

    if v_f1 is not null then insert into tmp_lcv_fallas values (substrb(v_f1, 1, 300)); end if;
    if v_f2 is not null then insert into tmp_lcv_fallas values (substrb(v_f2, 1, 300)); end if;
    if v_f3 is not null then insert into tmp_lcv_fallas values (substrb(v_f3, 1, 300)); end if;
    if v_f4 is not null then insert into tmp_lcv_fallas values (substrb(v_f4, 1, 300)); end if;
exception
    when others then
        v_f1 := sqlerrm;
        rollback to sp_l4;
        insert into tmp_lcv_fallas values (substrb('L4: los libros de Venezuela fallan: ' || v_f1, 1, 300));
end;
/

-- L6 y L7: las notas de credito restan y las anuladas salen en 0 (tipo de transaccion 03-anu).
insert into tmp_lcv_fallas
select substrb('L6: hay ' || count(*) || ' notas de credito que no restan', 1, 300)
  from (select tipo_documento, total_con_iva from v_libro_ventas
        union all select tipo_documento, total_con_iva from v_libro_compras)
 where tipo_documento = 'NC' and total_con_iva > 0
having count(*) > 0;
/

insert into tmp_lcv_fallas
select substrb('L7: hay ' || count(*) || ' anuladas con importe', 1, 300)
  from (select transaccion, total_con_iva, iva, iva_retenido from v_libro_ventas
        union all select transaccion, total_con_iva, iva, iva_retenido from v_libro_compras)
 where transaccion = '03-anu' and (total_con_iva <> 0 or iva <> 0 or iva_retenido <> 0)
having count(*) > 0;
/

-- L15 (2026-12-01): ningun borrador en los libros; el contribuyente es el de la ficha del cliente.
insert into tmp_lcv_fallas
select substrb('L15: hay borradores en los libros', 1, 300)
  from dual
 where exists (select 1 from v_libro_ventas where estado = 'PENDIENTE')
    or exists (select 1 from v_libro_compras where estado = 'BORRADOR');
/

insert into tmp_lcv_fallas
select substrb('L15: el contribuyente del libro no es el de la ficha del cliente', 1, 300)
  from dual
 where exists (select 1 from v_libro_ventas v join facturas f on f.id_factura = v.id_doc
                 join clientes c on c.id_cliente = f.id_cliente
                where v.contribuyente <> c.contribuyente_iva);
/

-- L16 (2026-12-01): el Excel / PDF de Venezuela tiene el formato del SENIAT: libros separados, sin
-- estado, contribuyente y no contribuyente, terceros, importaciones y el resumen al pie.
declare
    v_h clob;
    v_falta varchar2(1000);
begin
    v_h := fn_libro_excel('TODOS', 11, 2026, 1, 'MES', 'N');
    for r in (select column_value txt from table(sys.odcivarchar2list(
                  'LIBRO DE VENTAS', 'LIBRO DE COMPRAS', 'Ventas por cuenta de terceros', 'No contribuyente',
                  '>Contribuyente<', 'Tipo de transacci', 'IGTF percibido', 'IVA retenido', 'Importaciones',
                  'Compras internas', 'Resumen del libro de ventas', 'Resumen del libro de compras',
                  'D&eacute;bito fiscal', 'Cr&eacute;dito fiscal', 'TOTALES', '01-reg'))) loop
        if dbms_lob.instr(v_h, r.txt) = 0 then
            v_falta := substrb(v_falta || ' [' || r.txt || ']', 1, 900);
        end if;
    end loop;
    if v_falta is not null then
        insert into tmp_lcv_fallas values (substrb('L16: al libro del SENIAT le falta' || v_falta, 1, 300));
    end if;
    if dbms_lob.instr(v_h, '>Estado<') > 0 then
        insert into tmp_lcv_fallas values ('L16: el libro del SENIAT trae la columna Estado');
    end if;
    v_h := fn_libro_seniat('VENTAS', 11, 2026, 1, 'MES', 'S', 'RESUMEN');
    if dbms_lob.instr(v_h, 'Resumen del libro de ventas') = 0 or dbms_lob.instr(v_h, 'LIBRO DE VENTAS') > 0
       or dbms_lob.instr(v_h, 'Resumen del libro de compras') > 0 then
        insert into tmp_lcv_fallas values ('L16: el resumen de la pantalla no trae solo el resumen de ventas');
    end if;
end;
/

-- L17 (2026-12-01): la ficha del cliente (21) tiene «Contribuyente de IVA», lo carga y lo guarda.
insert into tmp_lcv_fallas
select substrb('L17: la ficha del cliente no maneja Contribuyente de IVA', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_items
                    where application_id = 100 and page_id = 21 and item_name = 'P21_CONTRIBUYENTE_IVA')
    or 2 > (select count(*) from apex_application_page_proc
             where application_id = 100 and page_id = 21
               and instr(upper(process_source), 'CONTRIBUYENTE_IVA') > 0);
/

-- L18 (2026-12-01): un borrador con N de control no va al libro, pero el resumen avisa (si no, la
-- numeracion de control tendria un hueco al declarar). Se mide en cada periodo con borradores.
declare
    v_h clob;
begin
    for r in (select distinct id_empresa, extract(month from fecha_emision) mes, extract(year from fecha_emision) anio
                from facturas f
               where estado = 'PENDIENTE' and nro_control is not null and id_empresa < 900000
                 and exists (select 1 from empresas e where e.id_empresa = f.id_empresa and nvl(e.cod_pais, 'VE') = 'VE')) loop
        v_h := fn_libro_seniat('VENTAS', r.mes, r.anio, r.id_empresa, 'MES', 'S', 'RESUMEN');
        if dbms_lob.instr(v_h, 'borrador') = 0 then
            insert into tmp_lcv_fallas values (substrb('L18: el resumen de ' || r.id_empresa || ' ' || r.mes || '/'
                || r.anio || ' no avisa de los borradores con control', 1, 300));
        end if;
    end loop;
end;
/

-- L19 (2026-12-01): el IGTF cobrado en los cobros sale en el libro de ventas. Desde V14 el IGTF vive
-- en las formas de cobro: la columna IGTF percibido de la factura lo suma (repartido si el cobro abona
-- varias), y el total del libro es el IGTF de los cobros activos de sus facturas.
insert into tmp_lcv_fallas
select substrb('L19: la factura ' || fa.folio_factura || ' no muestra el IGTF de sus cobros ('
               || x.igtf || ' Bs)', 1, 300)
  from (select r.id_factura, sum(g.igtf * r.monto_bs / nullif(t.abonado, 0)) igtf
          from recibos r
          join (select id_cobro, sum(igtf_bs) igtf from cobros_formas where estado = 'ACTIVO' group by id_cobro) g
            on g.id_cobro = r.id_cobro
          join (select id_cobro, sum(monto_bs) abonado from recibos where estado = 'ACTIVO' group by id_cobro) t
            on t.id_cobro = r.id_cobro
         where r.estado = 'ACTIVO'
         group by r.id_factura) x
  join facturas fa on fa.id_factura = x.id_factura
  join v_libro_ventas v on v.id_doc = x.id_factura
 where x.igtf > 0.005 and v.transaccion = '01-reg' and v.igtf_percibido < round(x.igtf, 2) - 0.01;
/

-- L19b: el resumen trae el IGTF de los cobros del periodo (el mismo del bloque «IGTF percibido»).
declare
    v_h   clob;
    v_esp number;
begin
    for r in (select distinct c.id_empresa, extract(month from c.fecha_cobro) mes, extract(year from c.fecha_cobro) anio
                from cobros c join cobros_formas f on f.id_cobro = c.id_cobro
                join empresas e on e.id_empresa = c.id_empresa
               where f.estado = 'ACTIVO' and f.igtf_bs > 0 and nvl(e.cod_pais, 'VE') = 'VE'
                 and c.id_empresa < 900000) loop
        select nvl(sum(f.igtf_bs), 0) into v_esp
          from cobros_formas f join cobros c on c.id_cobro = f.id_cobro
         where f.estado = 'ACTIVO' and c.id_empresa = r.id_empresa
           and extract(month from c.fecha_cobro) = r.mes and extract(year from c.fecha_cobro) = r.anio;
        v_h := fn_libro_seniat('VENTAS', r.mes, r.anio, r.id_empresa, 'MES', 'S', 'RESUMEN');
        if dbms_lob.instr(v_h, 'cobros del per') = 0
           or dbms_lob.instr(v_h, to_char(v_esp, 'FM999G999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''')) = 0 then
            insert into tmp_lcv_fallas values (substrb('L19b: el resumen de ' || r.id_empresa || ' ' || r.mes || '/'
                || r.anio || ' no trae el IGTF de los cobros (' || v_esp || ')', 1, 300));
        end if;
    end loop;
end;
/

-- L8: el filtro Libro muestra un libro, el otro o los dos (condicion de cada region).
insert into tmp_lcv_fallas
select substrb('L8: la region ' || x.r || ' no depende de P18_LIBRO', 1, 300)
  from (select 'libro-ve' r from dual union all select 'libro-compras' from dual) x
 where not exists (select 1 from apex_application_page_regions r
                    where r.application_id = 100 and r.page_id = 18 and r.region_static_id = x.r
                      and instr(upper(r.condition_expression1), 'P18_LIBRO') > 0);
/

-- L9: la region de Venezuela no menciona el 8 % y la de Mexico no menciona IGTF.
insert into tmp_lcv_fallas
select substrb('L9: la region libro-ve menciona BASE8', 1, 300)
  from dual
 where exists (select 1 from apex_application_page_regions r
                where r.application_id = 100 and r.page_id = 18 and r.region_static_id = 'libro-ve'
                  and instr(upper(r.region_source), 'BASE8') > 0);
/

insert into tmp_lcv_fallas
select substrb('L9: la region libro-mx menciona IGTF', 1, 300)
  from dual
 where exists (select 1 from apex_application_page_regions r
                where r.application_id = 100 and r.page_id = 18 and r.region_static_id = 'libro-mx'
                  and instr(upper(r.region_source), 'IGTF') > 0);
/

-- L10: el libro de compras convierte con la tasa del documento (la linea o la cabecera).
insert into tmp_lcv_fallas
select substrb('L10: V_LIBRO_COMPRAS no convierte con la tasa del documento', 1, 300)
  from dual
 where dbms_lob.instr(upper(dbms_metadata.get_ddl('VIEW', 'V_LIBRO_COMPRAS', 'WKSP_SYPEXWS')), 'TIPO_CAMBIO') = 0;
/

-- L11: la retencion de una nota se calcula con el porcentaje de la compra de origen.
insert into tmp_lcv_fallas
select substrb('L11: V_LIBRO_COMPRAS no prorratea la retencion de las notas de compra', 1, 300)
  from dual
 where dbms_lob.instr(upper(dbms_metadata.get_ddl('VIEW', 'V_LIBRO_COMPRAS', 'WKSP_SYPEXWS')), 'ID_COMPRA_ORIGEN') = 0;
/

-- L12: la region de Mexico tambien trae las compras y su columna «Ver compra»
-- (hasta el 2026-11-19 solo traia ventas, y la columna no tenia a donde apuntar).
insert into tmp_lcv_fallas
select substrb('L12: la region libro-mx no incluye las compras', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_regions r
                    where r.application_id = 100 and r.page_id = 18 and r.region_static_id = 'libro-mx'
                      and instr(upper(r.region_source), 'COMPRAS') > 0
                      and instr(upper(r.region_source), 'VER_COMPRA') > 0);
/

-- L12b: la columna «Ver compra» del libro de Mexico apunta a la compra (28).
insert into tmp_lcv_fallas
select substrb('L12b: falta la columna Ver compra en el libro de Mexico', 1, 300)
  from dual
 where not exists (select 1 from apex_260100.apex_application_page_ir_col c
                    where c.application_id = 100 and c.page_id = 18
                      and c.region_name = 'Libro de Mexico'
                      and c.column_alias = 'VER_COMPRA'
                      and lower(c.column_link) like '%p28_id_compra%');
/

-- L14: totales de los dos paises y guarda de rol.
insert into tmp_lcv_fallas
select substrb('L14: falta la region de totales ' || x.t, 1, 300)
  from (select 'libro-ve-totales' t from dual union all select 'libro-mx-totales' from dual) x
 where not exists (select 1 from apex_application_page_regions r
                    where r.application_id = 100 and r.page_id = 18
                      and r.region_static_id = x.t);
/

insert into tmp_lcv_fallas
select substrb('L14: falta la guarda de rol del libro', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_proc p
                    where p.application_id = 100 and p.page_id = 18
                      and p.process_point_code = 'BEFORE_HEADER'
                      and upper(p.process_name) like 'VALIDA ROL%');
/

insert into tmp_lcv_fallas
select substrb('L14: el menu no dice Libro de compras y ventas', 1, 300)
  from dual
 where not exists (select 1 from apex_application_list_entries
                    where application_id = 100 and entry_target like '%:18:%'
                      and upper(entry_text) like '%LIBRO DE COMPRAS Y VENTAS%');
/

-- L9: el IGTF percibido del mes vive en su propio bloque de la pagina 18: se
-- declara por fecha de cobro (se percibe al pagar) y no es ingreso.
insert into tmp_lcv_fallas
select substrb('L9: la 18 no tiene el bloque de IGTF percibido', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_regions
                    where application_id = 100 and page_id = 18
                      and upper(region_name) like '%IGTF%');
/
insert into tmp_lcv_fallas
-- 2026-12-01 (V14): el IGTF percibido se lee de las formas de cobro (cobros_formas), no de recibos.
select substrb('L9: el bloque de IGTF no lee las formas de cobro o no suma el IGTF en Bs', 1, 300)
  from dual
 where not exists (select 1 from apex_application_page_regions
                    where application_id = 100 and page_id = 18
                      and upper(region_name) like '%IGTF%'
                      and instr(lower(to_clob(region_source)), 'cobros_formas') > 0
                      and instr(lower(to_clob(region_source)), 'igtf_bs') > 0);
/

declare
    v_fallas number;
    v_lista  varchar2(3000);
begin
    select count(*) into v_fallas from tmp_lcv_fallas;
    select substrb(listagg(caso, ' | ' on overflow truncate) within group (order by caso), 1, 3000)
      into v_lista from tmp_lcv_fallas;
    execute immediate 'drop table tmp_lcv_fallas purge';
    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || ' | ' || v_lista, 1, 3000));
end;
/
