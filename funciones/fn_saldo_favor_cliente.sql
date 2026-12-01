-- =============================================================================
-- fn_saldo_favor_cliente.sql
--
-- Saldo a favor disponible de un cliente, en Bs (V6, 2026-12-01): lo que sobro en sus cobros activos
-- (cobros.saldo_favor_bs) menos lo que ya se uso para pagar otras facturas (formas de cobro activas
-- con la forma de pago SALDO_FAVOR). Nunca negativo.
-- =============================================================================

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
