#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V7, Saldos y antiguedad (pagina 61), en navegador real (2026-12-04). Usuario temporal ADMIN con la empresa de trabajo.
Solo lee: no guarda nada.

  S1 abre con las pestanas «Por cobrar (clientes)», «Por pagar (proveedores)» y «Estado de cuenta», en la primera
  S2 la antiguedad de clientes tiene sus tramos y una fila de Total
  S3 pulsar un nombre abre «Estado de cuenta» con ese cliente y su total pendiente
  S4 elegir un proveedor y pulsar Ver abre «Estado de cuenta» con ese proveedor
  S5 el total de la antiguedad de clientes = la suma de saldo x tasa de sus facturas procesadas (calculo aparte)

    python deploy/diagnostico/20261204_saldos_navegador.py
"""
import importlib.util
import json
import os
import re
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
USUARIO = "diag.saldos"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
# empresa con un cliente con saldo y un proveedor con saldo
cur.execute("""select f.id_empresa, f.id_cliente from facturas f
                where f.tipo_documento in ('FAC','ND') and f.estado in ('TIMBRADA','PARCIAL') and f.id_empresa < 900000
                  and fn_saldo_factura(f.id_factura) > 0.01 order by f.id_empresa, f.id_cliente fetch first 1 rows only""")
EMP, CLI = cur.fetchone()
cur.execute("""select k.id_proveedor from compras k where k.id_empresa = :e and k.tipo_documento in ('FAC','ND')
                  and k.estado in ('REGISTRADA','PARCIAL') and fn_saldo_compra(k.id_compra) > 0.01 fetch first 1 rows only""", e=EMP)
r = cur.fetchone()
PRV = r[0] if r else None
cur.execute("select razon_social from clientes where id_cliente = :c", c=CLI)
NOM = cur.fetchone()[0]
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()

TABS = """(function(){var t=[...document.querySelectorAll(".apex-rds li a")];
  var act=document.querySelector(".apex-rds li.apex-rds-selected a");
  return JSON.stringify({tabs:t.map(function(a){return a.innerText.trim();}), act:act?act.innerText.trim():""});})()"""


def pestanas(nav):
    for _ in range(14):
        try:
            d = json.loads(nav.js(TABS))
            if d["tabs"]:
                return d
        except Exception:
            pass
        time.sleep(0.5)
    return {"tabs": [], "act": ""}


def espera_pestana(nav, nombre):
    act = ""
    for _ in range(40):
        act = pestanas(nav)["act"]
        if act == nombre:
            return act
        time.sleep(0.5)
    return act


nav = None
try:
    nav = aud.Nav(puerto=9481)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    nav.js('window.location.href="%s/f?p=100:61:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(3)
    d = pestanas(nav)
    ok("S1 pestanas Por cobrar, Por pagar y Estado de cuenta; abre en Por cobrar",
       d["tabs"] == ["Por cobrar (clientes)", "Por pagar (proveedores)", "Estado de cuenta"] and d["act"] == "Por cobrar (clientes)", d)
    txt = nav.js('document.getElementById("R43000000000002681") ? document.getElementById("R43000000000002681").innerText : ""')
    ok("S2 la antiguedad de clientes tiene sus tramos, el cliente y un Total",
       "Por vencer" in txt and "Más de 90" in txt and NOM in txt and "Total" in txt, txt[:200])
    # S5: el total contra un calculo aparte
    cur.execute("""select nvl(sum(fn_saldo_factura(id_factura) * nvl(nullif(tipo_cambio,0),1)),0) from facturas
                    where id_empresa = :e and tipo_documento in ('FAC','ND') and estado in ('TIMBRADA','PARCIAL')
                      and fn_saldo_factura(id_factura) > 0.005 and trunc(fecha_emision) <= trunc(sysdate)""", e=EMP)
    esperado = float(cur.fetchone()[0])
    m = re.findall(r"Total\s+([\d\.,\s]+)", txt)
    ult = re.findall(r"([\d\.]+,\d\d)", txt.split("Total")[-1]) if "Total" in txt else []
    tot = float(ult[-1].replace(".", "").replace(",", ".")) if ult else None
    ok("S5 el total de clientes coincide con el calculo aparte", tot is not None and abs(tot - round(esperado, 2)) < 0.02, (tot, esperado))
    # S3: pulsar el nombre
    nav.js('(function(){var tr=[...document.querySelectorAll("#R43000000000002681 tr.spx-clic")][0]; if(tr){tr.click();}})()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    act = espera_pestana(nav, "Estado de cuenta")
    txt = nav.js('document.getElementById("R43000000000002683") ? document.getElementById("R43000000000002683").innerText : ""')
    ok("S3 pulsar un cliente abre su Estado de cuenta con el total pendiente", act == "Estado de cuenta" and "Total pendiente" in txt, (act, txt[:120]))
    if PRV:
        nav.js('window.location.href="%s/f?p=100:61:%s"' % (aud.BASE, ses))
        nav.esperar('document.readyState === "complete" && !!window.apex', 60)
        time.sleep(3)
        nav.js('apex.jQuery("#P61_PROVEEDOR").val("%d").trigger("change")' % PRV)
        nav.js('document.getElementById("B43000000000002679").click()')
        time.sleep(1)
        time.sleep(3)
        nav.esperar('document.readyState === "complete" && !!window.apex', 60)
        act = espera_pestana(nav, "Estado de cuenta")
        txt = nav.js('document.getElementById("R43000000000002683") ? document.getElementById("R43000000000002683").innerText : ""')
        ok("S4 elegir un proveedor y Ver abre su Estado de cuenta", act == "Estado de cuenta" and "por pagar" in txt, (act, txt[:120]))
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
