-- =============================================================================
-- pkg_ajustes (spec) - ajustes de cuenta del cliente y del proveedor (V17, 2026-12-04)
-- Un ajuste corrige la diferencia de UN documento sin emitir nota de credito ni de debito; no es fiscal.
-- Monto positivo = sube lo que se debe del documento; negativo = lo baja. Errores -20250..-20259.
-- =============================================================================
create or replace package pkg_ajustes as
    procedure prc_registrar(p_id_empresa in number, p_tipo in varchar2, p_id_documento in number,
                            p_fecha in date, p_monto in number, p_motivo in varchar2,
                            p_usuario in varchar2, p_id_ajuste out number);
    procedure prc_anular(p_id_ajuste in number, p_usuario in varchar2);
    function fn_numero(p_id_ajuste in number) return varchar2;
end pkg_ajustes;
/
