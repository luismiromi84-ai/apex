#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pestanas en Cajas y bancos (46), Conciliacion (48), Tasas (55) y Alicuotas (56), 2026-11-30
(pedido del dueno: «como en Conceptos de ISLR»), en navegador real y sin modificar datos.

  P1 cada pagina tiene sus pestanas con los nombres de sus regiones
  P2 al entrar se ve «Mostrar todo», como en Conceptos de ISLR (34) y el resto de la app
  P3 Cajas y bancos: «Editar» abre la pestana «Caja o cuenta» con la cuenta cargada
  P4 Conciliacion: al abrir una conciliacion se ve la pestana «Movimientos»
  P5 Alicuotas: «Editar» abre la pestana «Impuesto» con el impuesto cargado
  P6 Tasas: un error al guardar deja la pestana del formulario (para corregir)
  P7 Asientos (51, 2026-12-04): dos pestanas (lista y asiento), abre en la lista y «Nuevo asiento» abre el asiento

    python deploy/diagnostico/20261130_pestanas_navegador.py
"""
import base64
import importlib.util
import json
import os
import sys
import time

AQUI = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("aud", os.path.join(AQUI, "20261125_auditoria_estandar.py"))
aud = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aud)
RES = os.path.join(aud.REPO, "deploy", "resultados")

fallas = []


def ok(nombre, cond, det=""):
    print(("  OK   " if cond else "  FALLA") + " " + nombre + ("" if cond else "  -> " + str(det)[:300]))
    if not cond:
        fallas.append(nombre)


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
cur.execute("""select c.id_empresa from conciliaciones c join empresas e on e.id_empresa = c.id_empresa
                where c.id_empresa < 900000 and e.cod_pais = 'VE' group by c.id_empresa order by count(*) desc
                fetch first 1 rows only""")
fila = cur.fetchone()
EMP = fila[0] if fila else 1
cur.execute("select count(*), sum(tasa_cambio) from tipo_cambio")
ANTES = cur.fetchone()
USUARIO = "diag.pestanas"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()
print("empresa", EMP)

TABS = """(function(){var t=[...document.querySelectorAll(".apex-rds li a, .apex-rds-item a")];
  var act=document.querySelector(".apex-rds li.apex-rds-selected a, .apex-rds-item.apex-rds-selected a, .apex-rds li[aria-selected=true] a");
  return JSON.stringify({tabs:t.map(function(a){return a.innerText.trim();}), act:act?act.innerText.trim():""});})()"""


def pestanas(nav):
    for _ in range(12):
        r = nav.js(TABS)
        try:
            d = json.loads(r)
            if d["tabs"]:
                return d
        except Exception:
            pass
        time.sleep(0.5)
    return {"tabs": [], "act": ""}


def ir(nav, ses, pag):
    nav.js('window.location.href="%s/f?p=100:%d:%s"' % (aud.BASE, pag, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(3)


def captura(nav, nombre):
    r = nav.cmd("Page.captureScreenshot", format="png")
    if r.get("data"):
        with open(os.path.join(RES, nombre), "wb") as fh:
            fh.write(base64.b64decode(r["data"]))


def clic_enlace(nav, patron):
    r = nav.js('(function(){var a=[...document.querySelectorAll("a")].find(function(x){return %s.test(x.innerText) || %s.test(decodeURIComponent(x.href||""));});'
               'if(!a){return "SIN ENLACE";} a.click(); return "OK";})()' % (patron, patron))
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(3)
    return r


nav = None
try:
    nav = aud.Nav(puerto=9411)
    nav.cmd("Emulation.setDeviceMetricsOverride", width=1300, height=800, deviceScaleFactor=1, mobile=False)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    ESPERA = {46: ["Cajas y bancos", "Caja o cuenta"],
              48: ["Conciliaciones", "Nueva conciliación", "Movimientos"],
              55: ["Tasas del BCV", "Cargar o corregir una tasa"],
              56: ["Impuestos del pais", "Impuesto"]}
    for pag, esp in ESPERA.items():
        ir(nav, ses, pag)
        d = pestanas(nav)
        ok("P1 pagina %d con pestanas %s" % (pag, esp), d["tabs"] == ["Mostrar todo"] + esp, d)
        if pag != 48:
            ok("P2 pagina %d abre en Mostrar todo" % pag, d["act"] == "Mostrar todo", d)
        captura(nav, "20261130_pestanas_%d.png" % pag)

    # P3 cajas: Editar
    ir(nav, ses, 46)
    r = clic_enlace(nav, "/Editar/")
    d = pestanas(nav)
    nombre = nav.js('apex.item("P46_NOMBRE").getValue()')
    ok("P3 Editar abre Caja o cuenta con la cuenta cargada", r == "OK" and d["act"] == "Caja o cuenta" and nombre, (r, d, nombre))

    # P4 conciliacion: abrir una de la lista
    ir(nav, ses, 48)
    r = clic_enlace(nav, "/p48_id_conc=/i")
    d = pestanas(nav)
    ok("P4 al abrir una conciliacion se ve Movimientos", r != "OK" or d["act"] == "Movimientos", (r, d))
    if r == "OK":
        captura(nav, "20261130_pestanas_48_movimientos.png")

    # P5 alicuotas: Editar
    ir(nav, ses, 56)
    r = clic_enlace(nav, "/Editar/")
    d = pestanas(nav)
    ok("P5 Editar abre la pestana Impuesto con el impuesto cargado",
       r == "OK" and d["act"] == "Impuesto" and nav.js('apex.item("P56_CODIGO").getValue()'), (r, d))

    # P6 tasas: error al guardar -> pestana del formulario
    ir(nav, ses, 55)
    nav.js('(function(){apex.item("P55_MONEDA").setValue("USD"); document.getElementById("P55_TASA").value="0";'
           '[...document.querySelectorAll("button")].find(function(b){return /Guardar tasa/.test(b.innerText);}).click();})()')
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(3)
    d = pestanas(nav)
    cur.execute("select count(*), sum(tasa_cambio) from tipo_cambio")
    ok("P6 con error al guardar queda la pestana del formulario y no se guarda nada",
       d["act"] == "Cargar o corregir una tasa" and cur.fetchone() == ANTES, d)
    # P7 asientos: abre en la lista y «Nuevo asiento» abre la pestana del asiento (sin guardar nada)
    ir(nav, ses, 51)
    d = pestanas(nav)
    ok("P7 Asientos: pestanas «Asientos del periodo» y «Asiento», y abre en la lista",
       d["tabs"] == ["Asientos del período", "Asiento"] and d["act"] == "Asientos del período", d)
    nav.js('document.getElementById("B43000000000002336").click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    act = ""
    for _ in range(40):
        act = pestanas(nav)["act"]
        if act == "Asiento":
            break
        time.sleep(0.5)
    ok("P7 «Nuevo asiento» abre la pestana del asiento", act == "Asiento", act)
    # los filtros de la lista viven DENTRO de su region: en la pestana del asiento no se ven (2026-12-04: quedaron
    # sueltos en la pagina porque sus items se definieron antes que la region que los contiene)
    f = json.loads(nav.js('JSON.stringify({visible: !!(document.getElementById("P51_DESDE_CONTAINER") || {}).offsetParent,'
                          ' dentro: !!document.querySelector("#R43000000000002331 #P51_DESDE_CONTAINER")})'))
    ok("P7 los filtros de la lista estan dentro de su pestana y no se ven en la del asiento",
       f["dentro"] and not f["visible"], f)
    # P8 Cierre mensual (52): Meses y Pago al SENIAT; el filtro del ano queda sobre las pestanas (2026-12-04)
    ir(nav, ses, 52)
    d = pestanas(nav)
    ok("P8 Cierre mensual: pestanas «Meses» y «Pago al SENIAT», y abre en Meses",
       d["tabs"] == ["Meses", "Pago al SENIAT"] and d["act"] == "Meses", d)
    # se envia el pago SIN monto: el paquete lo rechaza (no se guarda nada) y la pagina vuelve con su pestana abierta
    cur.execute("select count(*) from ctb_asientos")
    n_asi = cur.fetchone()[0]
    # el usuario ve la pestana del pago antes de pulsar el boton
    nav.js('[...document.querySelectorAll(".apex-rds a")].find(function(a){return /SENIAT/.test(a.innerText);}).click()')
    time.sleep(1)
    nav.js('document.getElementById("B43000000000002408").click()')
    time.sleep(2)
    nav.js('(function(){var b=document.querySelector(".js-confirmBtn"); if(b){b.click();}})()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    act = ""
    for _ in range(40):
        act = pestanas(nav)["act"]
        if act == "Pago al SENIAT":
            break
        time.sleep(0.5)
    cur.execute("select count(*) from ctb_asientos")
    ok("P8 al registrar el pago al SENIAT queda abierta su pestana y, sin monto, no se guarda nada",
       act == "Pago al SENIAT" and cur.fetchone()[0] == n_asi, (act, n_asi))
    # P9 Retenciones (57): «Ver» deja la pestana de los comprobantes y los filtros estan dentro de su region
    ir(nav, ses, 57)
    d = pestanas(nav)
    ok("P9 Retenciones: abre en «Comprobantes de retencion»", d["act"] == "Comprobantes de retención", d)
    nav.js('document.getElementById("btn-ver-retenciones").click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    d = pestanas(nav)
    f = json.loads(nav.js('JSON.stringify({dentro: !!document.querySelector("#R4300000000002547 #P57_TIPO_CONTAINER")})'))
    ok("P9 «Ver» conserva la pestana y el filtro Tipo esta dentro de ella",
       d["act"] == "Comprobantes de retención" and f["dentro"], (d, f))
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
