-- =============================================================================
-- pkg_movimientos (spec) - otros movimientos de caja y banco (V5, 2026-12-03)
--
-- Comision bancaria, interes pagado o ganado, transferencia entre cuentas propias y deposito de caja a
-- banco. Las reglas viven aqui (no en la pantalla): empresa del usuario, cuentas activas, monto, fecha
-- (ni futura ni dentro de un periodo ya conciliado y cerrado) y tipos de cuenta del deposito.
-- Errores de negocio: -20230 .. -20239.
-- =============================================================================

create or replace package pkg_movimientos as

    -- Registra el movimiento y sus lineas (una por cuenta afectada). p_id_cuenta es la cuenta que se afecta
    -- (o el ORIGEN de una transferencia / deposito); p_id_cuenta_destino solo se usa en estos dos.
    -- p_monto va en la moneda de p_id_cuenta; p_monto_destino, en la de la cuenta destino (si las monedas
    -- son distintas es obligatorio; si son la misma, es igual a p_monto).
    procedure prc_registrar(p_id_empresa        in number,
                            p_tipo              in varchar2,
                            p_fecha             in date,
                            p_id_cuenta         in number,
                            p_id_cuenta_destino in number,
                            p_monto             in number,
                            p_monto_destino     in number,
                            p_concepto          in varchar2,
                            p_referencia        in varchar2,
                            p_usuario           in varchar2,
                            p_id_movimiento     out number);

    -- Anula el movimiento (no se borra). Se bloquea si una de sus lineas esta en una conciliacion cerrada;
    -- en una abierta, la linea se libera sola.
    procedure prc_anular(p_id_movimiento in number, p_usuario in varchar2);

    -- Rotulo del tipo para pantallas e impresos.
    function fn_etiqueta(p_tipo in varchar2) return varchar2;

end pkg_movimientos;
/
