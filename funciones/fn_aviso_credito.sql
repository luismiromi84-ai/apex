-- =============================================================================
-- fn_aviso_credito.sql
--
-- Aviso de credito al PROCESAR una factura (V16, 2026-12-04): si el cliente tiene control de credito en
-- «aviso» (CLIENTES.CONTROL_CREDITO = 'A'), limite definido y, con esta factura ya emitida, su credito en uso
-- supera el limite, devuelve el texto del aviso (empieza con un espacio, para anexarlo al mensaje de exito).
-- Devuelve NULL en cualquier otro caso. Con control «bloquear» no hay aviso: la factura ni se procesa
-- (-20240 en pkg_facturacion.prc_procesar_factura).
-- =============================================================================

create or replace function fn_aviso_credito (p_id_factura in number) return varchar2 is
    v_ctl  clientes.control_credito%type;
    v_lim  clientes.limite_credito%type;
    v_cli  clientes.id_cliente%type;
    v_nom  clientes.razon_social%type;
    v_uso  number;
    function n(x number) return varchar2 is
    begin
        return to_char(x, 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS='',.''');
    end;
begin
    select c.id_cliente, c.razon_social, nvl(c.control_credito, 'N'), c.limite_credito
      into v_cli, v_nom, v_ctl, v_lim
      from facturas f join clientes c on c.id_cliente = f.id_cliente
     where f.id_factura = p_id_factura and f.tipo_documento in ('FAC', 'ND');
    if v_ctl <> 'A' or v_lim is null then
        return null;
    end if;
    v_uso := fn_credito_usado_cliente(v_cli);
    if v_uso <= v_lim then
        return null;
    end if;
    return ' AVISO: ' || v_nom || ' supera su limite de credito: debe ' || n(v_uso) || ' Bs y su limite es '
        || n(v_lim) || ' Bs.';
exception
    when no_data_found then
        return null;
end fn_aviso_credito;
/
