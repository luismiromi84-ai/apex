#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V17, Ajustes de cuenta (pagina 62), en navegador real (2026-12-04). Usuario temporal ADMIN; no guarda nada.

  J1 abre con las pestanas «Ajustes registrados» y «Nuevo ajuste», en la primera
  J2 el formulario tiene sus campos dentro de la pestana y las listas de facturas y compras cargan sin error
  J3 «Guardar ajuste» sin nada elegido da su aviso, abre «Nuevo ajuste» y no guarda ningun ajuste

    python deploy/diagnostico/20261204_ajustes_navegador.py
"""
import importlib.util
import json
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
USUARIO = "diag.ajustes"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute("select id_empresa from empresas where cod_pais = 'VE' and id_empresa < 900000 order by 1 fetch first 1 rows only")
EMP = cur.fetchone()[0]
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()
cur.execute("select count(*) from ajustes_cuenta")
ANTES = cur.fetchone()[0]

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


nav = None
try:
    nav = aud.Nav(puerto=9483)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    nav.js('window.location.href="%s/f?p=100:62:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(3)
    d = pestanas(nav)
    ok("J1 pestanas «Ajustes registrados» y «Nuevo ajuste»; abre en la lista",
       d["tabs"] == ["Ajustes registrados", "Nuevo ajuste"] and d["act"] == "Ajustes registrados", d)
    f = json.loads(nav.js('JSON.stringify({dentro: ["P62_FACTURA","P62_COMPRA","P62_SENTIDO","P62_MONTO","P62_FECHA","P62_MOTIVO"].every(function(n){'
                          'return !!document.querySelector("#R43000000000002688 #" + n + "_CONTAINER");}),'
                          ' error: !!document.querySelector(".t-Alert--danger, .a-Notification--error")})'))
    ok("J2 los campos del formulario estan dentro de su pestana, sin error de APEX", f["dentro"] and not f["error"], f)
    nav.js('apex.submit("GUARDAR_AJUSTE")')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    act = ""
    for _ in range(40):
        act = pestanas(nav)["act"]
        if act == "Nuevo ajuste":
            break
        time.sleep(0.5)
    cur.execute("select count(*) from ajustes_cuenta")
    ok("J3 guardar sin elegir nada abre «Nuevo ajuste» y no guarda", act == "Nuevo ajuste" and cur.fetchone()[0] == ANTES, act)
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
