-- =============================================================================
-- fn_rif_seniat.sql
--
-- RIF en el formato de los archivos del SENIAT: letra + 9 digitos, sin guiones ni espacios
-- (J-12345678-9 -> J123456789). El RIF de una persona natural (V/E) es la cedula mas el digito
-- verificador y puede tener 7 u 8 digitos (regla de fn_rif_cliente_valido, decidida por el dueno el
-- 2026-11-19): se rellena con ceros a la izquierda (V-4666778-9 -> V046667789).
-- Si el resultado no es letra + 9 digitos se devuelve igual, y quien la usa lo rechaza.
--
-- La usan el TXT de retenciones de IVA, el XML de retenciones de ISLR y el ARC (2026-11-30).
-- =============================================================================

create or replace function fn_rif_seniat (p_rif in varchar2) return varchar2 deterministic is
    v varchar2(40) := replace(replace(upper(trim(p_rif)), '-', ''), ' ', '');
begin
    if substr(v, 1, 1) in ('V', 'E') and regexp_like(substr(v, 2), '^[0-9]{7,8}$') then
        v := substr(v, 1, 1) || lpad(substr(v, 2), 9, '0');
    end if;
    return v;
end fn_rif_seniat;
/
