-- =============================================================================
-- pkg_reportes_saldos (spec) - V7 (2026-12-04)
--
-- Antiguedad de saldos (por cobrar y por pagar) y estado de cuenta de un cliente o proveedor, como HTML.
-- p_tipo: 'C' clientes (facturas y notas de debito procesadas), 'P' proveedores (compras no borrador).
-- Los montos van en bolivares, cada documento a la tasa de su propia fecha. El saldo es el SALDO ACTUAL del
-- documento; la fecha de corte solo decide en que tramo de vencimiento cae (dias = corte - vencimiento).
-- Tramos: por vencer, 1-30, 31-60, 61-90 y mas de 90 dias. Devuelven NULL si el usuario no tiene la empresa.
-- =============================================================================
create or replace package pkg_reportes_saldos as
    function fn_antiguedad(p_empresa in number, p_tipo in varchar2, p_corte in date) return clob;
    function fn_estado_cuenta(p_empresa in number, p_tipo in varchar2, p_id_tercero in number,
                              p_corte in date) return clob;
end pkg_reportes_saldos;
/
