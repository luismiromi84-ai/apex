#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Imprimir desde Reportes (17) en los tres modulos, 2026-11-27 (captura del dueno), sin modificar datos.

  I1 Venta: «Imprimir» abre la factura impresa (11) con «Volver a Reportes» y sin «Volver a Facturacion»
  I2 Compra: «Imprimir» abre la compra impresa (39) con «Volver a Reportes»
  I3 Presupuesto: «Imprimir» abre el presupuesto impreso (12) con «Volver a Reportes»
  I4 «Volver a Reportes» regresa a la 17
  I5 desde Facturacion (8) la impresion sigue mostrando «Volver a Facturacion» (no «Volver a Reportes»)

    python deploy/diagnostico/20261127_reportes_imprimir_navegador.py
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


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
cur.execute("""select e.id_empresa from empresas e
                where e.id_empresa < 900000
                  and exists (select 1 from facturas f where f.id_empresa = e.id_empresa)
                  and exists (select 1 from compras co where co.id_empresa = e.id_empresa)
                  and exists (select 1 from presupuestos p where p.id_empresa = e.id_empresa)
                order by e.id_empresa fetch first 1 rows only""")
fila = cur.fetchone()
if not fila:
    print("sin empresa con ventas, compras y presupuestos\nRESULTADO: FALLAS=0 OMITIDOS=1")
    sys.exit(0)
EMP = fila[0]
USUARIO = "diag.repimp"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()
print("empresa %s" % EMP)

BOTONES = '[...document.querySelectorAll("button")].map(function(b){return b.innerText.trim();}).join("|")'


def a_reportes(nav, ses, modulo):
    nav.js('window.location.href="%s/f?p=100:17:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P17_MODULO")', 60)
    time.sleep(2)
    nav.js('(function(){apex.item("P17_MODULO").setValue("%s"); apex.submit({request:"APLICAR"});})()' % modulo)
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P17_MODULO")', 60)
    time.sleep(2)


def imprimir(nav, item):
    """Pulsa el primer Imprimir cuyo enlace lleva el item; devuelve (pagina, botones)."""
    r = nav.js('''(function(){var a=[...document.querySelectorAll("td a")].find(function(x){
            return new RegExp("%s=","i").test(decodeURIComponent(x.getAttribute("href")||""))
                && /Imprimir/.test(x.innerText);}); if(!a){return "SIN ENLACE";} a.click(); return "OK";})()''' % item)
    if r != "OK":
        return r, ""
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex && !document.getElementById("P17_MODULO")', 60)
    time.sleep(2)
    return str(nav.js("apex.env.APP_PAGE_ID")), str(nav.js(BOTONES) or "")


nav = None
try:
    nav = aud.Nav(puerto=9391)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)

    a_reportes(nav, ses, "VENTAS")
    pag, bot = imprimir(nav, "p11_id_factura")
    ok("I1 venta: factura impresa (11) con Volver a Reportes", pag == "11" and "Volver a Reportes" in bot
       and "Volver a Facturaci" not in bot, (pag, bot))
    nav.js('[...document.querySelectorAll("button")].find(function(b){return /Volver a Reportes/.test(b.innerText);}).click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    ok("I4 Volver a Reportes regresa a la 17", str(nav.js("apex.env.APP_PAGE_ID")) == "17", nav.js("location.href"))

    a_reportes(nav, ses, "COMPRAS")
    pag, bot = imprimir(nav, "p39_id_compra")
    ok("I2 compra: compra impresa (39) con Volver a Reportes", pag == "39" and "Volver a Reportes" in bot
       and "Volver a la compra" not in bot, (pag, bot))

    a_reportes(nav, ses, "PRESUPUESTOS")
    pag, bot = imprimir(nav, "p12_id_presupuesto")
    ok("I3 presupuesto: impreso (12) con Volver a Reportes", pag == "12" and "Volver a Reportes" in bot
       and "Volver a Presupuestos" not in bot, (pag, bot))

    # I5: desde Facturacion
    nav.js('window.location.href="%s/f?p=100:8:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && document.querySelectorAll("td a").length > 0', 60)
    time.sleep(2)
    # en Facturacion el enlace puede abrir otra pestana: se sigue su href en esta
    href = nav.js('''(function(){var a=[...document.querySelectorAll("td a")].find(function(x){
            return /p11_id_factura=/i.test(decodeURIComponent(x.getAttribute("href")||""));});
        return a ? a.href : "";})()''')
    nav.js('window.location.href = %s' % __import__("json").dumps(str(href)))
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    pag, bot = str(nav.js("apex.env.APP_PAGE_ID")), str(nav.js(BOTONES) or "")
    ok("I5 desde Facturacion sigue Volver a Facturacion", pag == "11" and "Volver a Facturaci" in bot
       and "Volver a Reportes" not in bot, (pag, bot))
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
