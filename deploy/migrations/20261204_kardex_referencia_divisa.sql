-- =============================================================================
-- 20261204_kardex_referencia_divisa.sql
--
-- Corrige el valor en divisa del kardex (2026-12-04). Un documento en bolivares guarda tasa 1, y la referencia
-- en divisa (COSTO_*_REF, KARDEX_SALDO.VALOR_REF / COSTO_PROMEDIO_REF) se valoraba a 1: quedaba en bolivares y
-- las salidas la llevaban a negativo (tarjeta «Valor (divisa)» de Saldos en -512.920). pkg_inventario ya valora a
-- la tasa USD vigente a la fecha del movimiento; esta migracion reconstruye la referencia de lo ya grabado
-- repitiendo los movimientos de cada articulo en orden. NO toca cantidades ni valores en Bs. Idempotente.
--
--   python deploy/conexion/importar_export.py deploy/migrations/20261204_kardex_referencia_divisa.sql
-- =============================================================================

alter session set current_schema = WKSP_SYPEXWS
/

declare
    c_eps constant number := 0.00005;
    v_cant number; v_val number; v_ref number; v_cpp_ref number;
    v_cant_n number; v_val_n number; v_ref_n number;
    v_tr number; v_tot_ref number; v_unit number; v_signo number; v_n number := 0;
begin
    for a in (select distinct id_empresa, id_producto_servicio from kardex_mov) loop
        v_cant := 0; v_val := 0; v_ref := 0; v_cpp_ref := 0;
        for m in (select * from kardex_mov
                   where id_empresa = a.id_empresa and id_producto_servicio = a.id_producto_servicio
                   order by id_movimiento) loop
            v_signo := pkg_inventario.fn_signo(m.tipo_movimiento);
            v_tr := m.tasa_cambio;
            if v_tr = 1 then
                v_tr := nvl(fn_tasa_ves(m.fecha_movimiento, 'USD'), 1);
            end if;
            v_unit := m.costo_unit_bs;
            if v_signo > 0 then
                v_tot_ref := round(m.costo_total_bs / v_tr, 2);
                v_cant_n := v_cant + m.cantidad;
                v_val_n  := v_val + m.costo_total_bs;
                v_ref_n  := v_ref + v_tot_ref;
                if abs(v_cant_n) > c_eps then
                    v_cpp_ref := round(v_ref_n / v_cant_n, 6);
                elsif abs(v_val_n) > 0.005 then
                    v_cpp_ref := round(v_unit / v_tr, 6);
                else
                    v_cpp_ref := 0;
                end if;
            else
                v_cant_n := v_cant - m.cantidad;
                v_val_n  := v_val - m.costo_total_bs;
                if abs(v_cant - m.cantidad) <= c_eps then
                    v_tot_ref := v_ref; v_ref_n := 0; v_cpp_ref := 0;
                else
                    v_tot_ref := case when m.tipo_movimiento like 'REVERSA%' then round(m.costo_total_bs / v_tr, 2)
                                      else round(m.cantidad * v_cpp_ref, 2) end;
                    v_ref_n := v_ref - v_tot_ref;
                end if;
            end if;
            update kardex_mov set costo_total_ref = v_tot_ref, costo_unit_ref = round(m.costo_unit_bs / v_tr, 6)
             where id_movimiento = m.id_movimiento;
            v_cant := v_cant_n; v_val := v_val_n; v_ref := v_ref_n;
            v_n := v_n + 1;
        end loop;
        update kardex_saldo set valor_ref = v_ref, costo_promedio_ref = v_cpp_ref
         where id_empresa = a.id_empresa and id_producto_servicio = a.id_producto_servicio;
    end loop;
    commit;
    dbms_output.put_line('movimientos recalculados: ' || v_n);
end;
/

begin
    dbms_utility.compile_schema('WKSP_SYPEXWS', false);
end;
/
