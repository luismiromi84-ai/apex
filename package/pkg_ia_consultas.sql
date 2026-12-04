-- =============================================================================
-- pkg_ia_consultas (spec)
--
-- Herramientas de SOLO CONSULTA para el asistente virtual (AI Agent de APEX). Cada funcion devuelve un JSON
-- (CLOB) con datos reales de la EMPRESA ACTIVA de la sesion (F_EMPRESA_ACTIVA), y solo si el usuario de la
-- sesion tiene acceso a esa empresa (USUARIO_EMPRESA). Nunca escriben. Fechas como 'AAAA-MM-DD'. Maximo 25 filas.
-- Errores: devuelven {"error": "..."} (el modelo lo lee y se lo dice al usuario).
-- =============================================================================
create or replace package pkg_ia_consultas as
    function fn_stock_bajo return clob;
    function fn_valor_inventario return clob;
    function fn_buscar_articulo(p_texto in varchar2) return clob;
    function fn_ventas_periodo(p_desde in varchar2, p_hasta in varchar2) return clob;
    function fn_saldo_cliente(p_texto in varchar2) return clob;
end pkg_ia_consultas;
/
