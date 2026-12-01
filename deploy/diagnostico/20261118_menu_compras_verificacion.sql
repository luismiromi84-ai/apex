-- =============================================================================
-- 20261118_menu_compras_verificacion.sql
--
-- Coherencia del menu lateral. Reescrita el 2026-11-30, cuando el menu se reorganizo por modulos,
-- igual a la pantalla principal. La version anterior comprobaba el grupo «Compras» del menu viejo,
-- con sus ids y esquemas, que ya no existen.
--
--   V1 el menu tiene 9 entradas de primer nivel, en orden: Inicio, Ventas, Compras, Inventario,
--      Impuestos, Finanzas, Contabilidad, Reportes, Administracion
--   V2 ninguna pagina aparece dos veces en el menu
--   V3 cada entrada hija muestra su pagina exactamente a los roles de la guarda «Valida rol» de esa
--      pagina: ni un rol que la pagina rechazaria, ni uno que falte
--   V4 cada grupo se muestra a la union de los roles de sus hijas
--   V5 Compras: Proveedores (22), Facturas de compra (27) y Pagos (36), en ese orden
--
--   python deploy/conexion/importar_export.py deploy/diagnostico/20261118_menu_compras_verificacion.sql
-- FALLAS=0 = EXITO.
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    v_fallas number := 0;
    v_lista  varchar2(4000) := '';
    v_n      number;
    v_txt    varchar2(4000);

    procedure falla(p_caso varchar2, p_detalle varchar2) is
    begin
        v_fallas := v_fallas + 1;
        v_lista  := substrb(v_lista || ' | ' || p_caso || ': ' || p_detalle, 1, 3500);
    end;

    -- lista de roles ordenada y sin repetidos, para comparar
    function norm(p in varchar2) return varchar2 is
        v varchar2(4000);
    begin
        select listagg(distinct trim(column_value), ',') within group (order by trim(column_value))
          into v from table(apex_string.split(p, ','));
        return v;
    end;

    function roles_cond(p in varchar2) return varchar2 is
    begin
        return regexp_substr(p, 'fn_tiene_rol\(''([^'']+)''\)', 1, 1, null, 1);
    end;
begin
    -- V1
    select listagg(entry_text, '|') within group (order by display_sequence) into v_txt
      from apex_260100.apex_application_list_entries
     where application_id = 100 and list_name = 'Navigation Menu' and list_entry_parent_id is null;
    if v_txt <> 'Inicio|Ventas|Compras|Inventario|Impuestos|Finanzas|Contabilidad|Reportes|Administraci'
                || unistr('\00F3') || 'n' then
        falla('V1', 'primer nivel: ' || v_txt);
    end if;

    -- V2
    for r in (select regexp_substr(entry_target, ':(\d+):', 1, 1, null, 1) pag, count(*) c
                from apex_260100.apex_application_list_entries
               where application_id = 100 and list_name = 'Navigation Menu'
                 and list_entry_parent_id is not null
               group by regexp_substr(entry_target, ':(\d+):', 1, 1, null, 1)
              having count(*) > 1) loop
        falla('V2', 'la pagina ' || r.pag || ' aparece ' || r.c || ' veces');
    end loop;

    -- V3
    v_n := 0;
    for r in (select e.entry_text, to_number(regexp_substr(e.entry_target, ':(\d+):', 1, 1, null, 1)) pag,
                     e.condition_expression1 cond
                from apex_260100.apex_application_list_entries e
               where e.application_id = 100 and e.list_name = 'Navigation Menu'
                 and e.list_entry_parent_id is not null) loop
        v_n := v_n + 1;
        for g in (select regexp_substr(to_char(substr(process_source, 1, 2000)), 'fn_tiene_rol\(''([^'']+)''\)', 1, 1, null, 1) roles
                    from apex_260100.apex_application_page_proc
                   where application_id = 100 and page_id = r.pag
                     and process_point_code = 'BEFORE_HEADER' and upper(process_name) like 'VALIDA ROL%') loop
            if nvl(norm(g.roles), '#') <> nvl(norm(roles_cond(r.cond)), '#') then
                falla('V3', r.entry_text || ' (' || r.pag || '): menu ' || roles_cond(r.cond) || ' / guarda ' || g.roles);
            end if;
        end loop;
    end loop;
    if v_n < 25 then
        falla('V3', 'solo hay ' || v_n || ' entradas hijas');
    end if;

    -- V4
    for p in (select e.list_entry_id, e.entry_text, e.condition_expression1 cond
                from apex_260100.apex_application_list_entries e
               where e.application_id = 100 and e.list_name = 'Navigation Menu'
                 and e.list_entry_parent_id is null and e.entry_text <> 'Inicio') loop
        -- (la funcion local no se puede usar en SQL: PLS-00231)
        select listagg(regexp_substr(h.condition_expression1, 'fn_tiene_rol\(''([^'']+)''\)', 1, 1, null, 1), ',') within group (order by h.display_sequence)
          into v_txt
          from apex_260100.apex_application_list_entries h
         where h.application_id = 100 and h.list_name = 'Navigation Menu' and h.list_entry_parent_id = p.list_entry_id;
        v_txt := norm(v_txt);
        if nvl(v_txt, '#') <> nvl(norm(roles_cond(p.cond)), '#') then
            falla('V4', p.entry_text || ': grupo ' || roles_cond(p.cond) || ' / hijas ' || v_txt);
        end if;
    end loop;

    -- V5
    select listagg(h.entry_text || '=' || regexp_substr(h.entry_target, ':(\d+):', 1, 1, null, 1), '|')
               within group (order by h.display_sequence)
      into v_txt
      from apex_260100.apex_application_list_entries h
      join apex_260100.apex_application_list_entries p on p.list_entry_id = h.list_entry_parent_id
     where h.application_id = 100 and h.list_name = 'Navigation Menu' and p.static_id = 'compras-grupo';
    if v_txt <> 'Proveedores=22|Facturas de compra=27|Pagos=36' then
        falla('V5', 'Compras: ' || v_txt);
    end if;

    raise_application_error(-20100, substrb('RESULTADO: FALLAS=' || v_fallas || v_lista, 1, 3900));
end;
/
