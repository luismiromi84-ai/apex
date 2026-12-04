-- =============================================================================
-- fn_credito_usado_cliente.sql
--
-- Credito que el cliente tiene en uso (V16, 2026-12-04): lo que debe, en bolivares, menos su saldo a favor.
-- Suma el saldo de sus facturas y notas de debito PROCESADAS (TIMBRADA o PARCIAL; las notas de credito ya
-- vienen restadas dentro del saldo de la factura que acreditan), cada una a la tasa de su documento, y resta
-- fn_saldo_favor_cliente. Nunca es negativo. Un borrador (PENDIENTE) no cuenta: no se ha emitido.
-- =============================================================================

create or replace function fn_credito_usado_cliente (p_id_cliente in number) return number is
    v_deuda number;
begin
    v_deuda := 0;
    -- se recorre en PL/SQL y no con un SUM(fn_saldo_factura(...)) en SQL: dentro de una transaccion abierta (las
    -- pruebas) la funcion llamada por fila desde una consulta no veia los cambios del documento recien procesado
    for f in (select id_factura, nvl(nullif(tipo_cambio, 0), 1) tc
                from facturas
               where id_cliente = p_id_cliente
                 and tipo_documento in ('FAC', 'ND')
                 and estado in ('TIMBRADA', 'PARCIAL')) loop
        v_deuda := v_deuda + fn_saldo_factura(f.id_factura) * f.tc;
    end loop;
    return greatest(round(v_deuda - fn_saldo_favor_cliente(p_id_cliente), 2), 0);
end fn_credito_usado_cliente;
/
