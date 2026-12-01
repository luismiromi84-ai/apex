#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Tres arreglos del 2026-11-27 (capturas del dueno), en navegador real.

  G1 Recibo (25): con una factura de empresa y cliente SPE y moneda USD, el selector IGTF dice «Si»
     antes de escribir el monto (antes quedaba en «No» hasta escribirlo)
  G2 al escribir el monto, el IGTF es el 3 % (o la alicuota de la empresa)
  G3 Comprobante de pago (38): tiene «Volver al pago» y regresa al mismo pago (37)
  G4 Pago (37): el proceso Guardar deja el pago registrado abierto (P37_ID_PAGO) en vez de un
     formulario nuevo con los mismos datos (revision del codigo en el diccionario: no se registra
     un pago real)

No guarda nada en la base: el recibo no se guarda y el pago ya existe.

    python deploy/diagnostico/20261127_igtf_pago_volver_navegador.py
"""
import importlib.util
import os
import sys
import time

AQUI = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("aud", os.path.join(AQUI, "20261125_auditoria_estandar.py"))
aud = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aud)

fallas = []


def ok(nombre, cond, det=""):
    print(("  OK   " if cond else "  FALLA") + " " + nombre + ("" if cond else "  -> " + str(det)[:300]))
    if not cond:
        fallas.append(nombre)


def num(s):
    s = str(s or "").strip()
    if not s:
        return None
    if "," in s:
        s = s.replace(".", "").replace(",", ".")
    return float(s)


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
# factura con saldo de empresa y cliente SPE
cur.execute("""select f.id_factura, f.id_empresa, fn_alicuota_igtf(f.id_empresa)
                 from facturas f join empresas e on e.id_empresa = f.id_empresa
                 join clientes c on c.id_cliente = f.id_cliente
                where e.es_spe = 'S' and c.es_spe = 'S' and e.cod_pais = 'VE' and f.id_empresa < 900000
                  and f.tipo_documento = 'FAC' and f.estado in ('TIMBRADA', 'PARCIAL')
                  and fn_saldo_factura(f.id_factura) > 0.01
                order by f.id_factura fetch first 1 rows only""")
FAC = cur.fetchone()
cur.execute("""select p.id_pago, p.id_empresa from pagos p where p.estado = 'ACTIVO' and p.id_empresa < 900000
                order by p.id_pago fetch first 1 rows only""")
PAGO = cur.fetchone()
EMP = FAC[1] if FAC else (PAGO[1] if PAGO else 1)
print("factura SPE %s, pago %s, empresa %s" % (FAC, PAGO, EMP))

USUARIO = "diag.igtfpago"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()

# G4: revision del proceso en el diccionario
cur.execute("""select process_source from apex_application_page_proc
                where application_id = 100 and page_id = 37 and process_name = 'Guardar pago'""")
src = str((cur.fetchone() or [""])[0] or "")
ok("G4 Guardar pago deja abierto el pago registrado",
   "set_session_state(''P37_ID_PAGO''" in src or "set_session_state('P37_ID_PAGO'" in src, src[-300:])

nav = None
try:
    nav = aud.Nav(puerto=9395)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)

    if FAC:
        # la 25 es un dialogo: se abre como lo hace el usuario. Desde el 2026-12-01 «Registrar cobro» abre la
        # pantalla Cobro (59); la 25 se abre con «Cobrar» en la fila de la factura, en Facturacion (8).
        nav.js('window.location.href="%s/f?p=100:8:%s"' % (aud.BASE, ses))
        nav.esperar('document.readyState === "complete" && document.querySelectorAll("td a").length > 0', 60)
        time.sleep(2)
        nav.js('''(function(){var a=[...document.querySelectorAll("td a")].find(function(x){
                return new RegExp("p25_id_factura=%d(\\\\D|$)","i").test(decodeURIComponent(x.getAttribute("href")||""));});
            if(a){a.click();}})()''' % FAC[0])
        nav.esperar('(function(){var f=document.querySelector(".ui-dialog iframe"); return f && f.contentWindow '
                    '&& f.contentWindow.apex && f.contentDocument.getElementById("P25_ID_FACTURA");})()', 60)
        time.sleep(4)
        W = 'document.querySelector(".ui-dialog iframe").contentWindow.'
        time.sleep(5)
        nav.js(W + 'apex.item("P25_COD_MONEDA").setValue("USD");')
        time.sleep(5)
        aplica = nav.js(W + 'apex.item("P25_APLICA_IGTF").getValue()')
        ok("G1 sin monto, el IGTF ya dice Si", aplica == "S", aplica)
        nav.js('(function(){var d=document.querySelector(".ui-dialog iframe").contentDocument;'
               'var e=d.getElementById("P25_MONTO"); e.value="100"; e.dispatchEvent(new Event("change",{bubbles:true}));})()')
        time.sleep(5)
        igtf = num(nav.js(W + 'apex.item("P25_IGTF").getValue()'))
        ok("G2 con monto 100 USD el IGTF es %s" % FAC[2], igtf is not None and abs(igtf - float(FAC[2])) < 0.01, igtf)
        # no se guarda nada: se apaga el aviso de cambios sin guardar (un cuadro nativo bloquea la prueba)
        nav.js('(function(){try{' + W + 'apex.page.cancelWarnOnUnsavedChanges();}catch(e){}'
               'var b=document.querySelector(".ui-dialog .ui-dialog-titlebar-close");if(b){b.click();}})()')
        time.sleep(2)
    else:
        print("  OMITIDO G1 y G2: no hay factura con saldo entre dos SPE")

    if PAGO:
        # se entra por la lista de pagos (36): una URL con argumentos sin checksum la rechaza la proteccion C
        nav.js('window.location.href="%s/f?p=100:36:%s"' % (aud.BASE, ses))
        nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P36_DESDE")', 60)
        time.sleep(2)
        # 2026-12-01: la lista arranca en el mes en curso; se amplia el rango para que salga el pago elegido
        nav.js('(function(){apex.item("P36_DESDE").setValue("01/01/2020"); apex.item("P36_HASTA").setValue("");'
               'apex.submit({showProcessing:true});})()')
        time.sleep(4)
        nav.esperar('document.readyState === "complete" && document.querySelectorAll("td a").length > 0', 60)
        time.sleep(2)
        nav.js('''(function(){var a=[...document.querySelectorAll("td a")].find(function(x){
                return new RegExp("p37_id_pago=%d(\\\\D|$)","i").test(decodeURIComponent(x.getAttribute("href")||""));});
            if(a){a.click();}})()''' % PAGO[0])
        time.sleep(4)
        nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P37_ID_PAGO")', 60)
        time.sleep(2)
        nav.js('[...document.querySelectorAll("button")].find(function(b){return /Imprimir comprobante/.test(b.innerText);}).click()')
        time.sleep(4)
        nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P38_ID_PAGO")', 60)
        time.sleep(2)
        bot = str(nav.js('[...document.querySelectorAll("button")].map(function(b){return b.innerText.trim();}).join("|")'))
        tiene = "Volver al pago" in bot
        if tiene:
            nav.js('[...document.querySelectorAll("button")].find(function(b){return /Volver al pago/.test(b.innerText);}).click()')
            time.sleep(4)
            nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P37_ID_PAGO")', 60)
            time.sleep(2)
        pag = str(nav.js("apex.env.APP_PAGE_ID"))
        idp = str(nav.js('apex.item("P37_ID_PAGO").getValue()'))
        ok("G3 el comprobante tiene Volver al pago y regresa al pago %d" % PAGO[0],
           tiene and pag == "37" and idp == str(PAGO[0]), (bot, pag, idp))
    else:
        print("  OMITIDO G3: no hay pagos")
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
