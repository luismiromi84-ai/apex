#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V16a, credito del cliente, en navegador real (2026-12-04). Empresa 1, usuario temporal ADMIN, dos clientes
«DIAG CREDITO ...» que se borran al final. No guarda ninguna factura.

  K1 en una factura nueva (9), al elegir un cliente con 30 dias de credito la condicion de pago se propone sola
     («Credito 30 Dias») y el vencimiento se calcula (emision + 30)
  K2 un cliente sin dias de credito no toca la condicion que el usuario ya habia elegido

    python deploy/diagnostico/20261204_credito_navegador.py
"""
import importlib.util
import json
import os
import sys
import time
from datetime import datetime, timedelta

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
EMP = 1
USUARIO = "diag.credito"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")


def limpia():
    cur.execute("delete from clientes where razon_social like 'DIAG CREDITO%'")
    con.commit()


limpia()
for nombre, rif, dias in (("DIAG CREDITO 30", "J-90030000-1", 30), ("DIAG CREDITO CONTADO", "J-90000000-1", 0)):
    cur.execute("""insert into clientes (id_empresa, rif, razon_social, tipo_persona, cod_pais, estado, dias_credito)
                   values (:e, :r, :n, 'J', 'VE', 'ACTIVO', :d)""", e=EMP, r=rif, n=nombre, d=dias)
con.commit()
cur.execute("select id_cliente, razon_social, rif from clientes where razon_social like 'DIAG CREDITO%'")
CLI = {n: (i, r) for i, n, r in cur.fetchall()}
cur.execute("select id_condicion_pago from condicion_pago where activo = 'Y' and dias_credito = 30")
COND30 = cur.fetchone()[0]
cur.execute("select id_condicion_pago from condicion_pago where activo = 'Y' and dias_credito = 15")
COND15 = cur.fetchone()[0]
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()

W = 'document.querySelector(".ui-dialog iframe").contentWindow.'
nav = None
try:
    nav = aud.Nav(puerto=9461)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    nav.js('window.location.href="%s/f?p=100:8:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    # la factura nueva (9) es un dialogo: se abre como lo hace el usuario
    nav.js('(function(){var b=document.getElementById("nueva-facturas")||[...document.querySelectorAll("button")].find(function(x){return /Nueva factura/.test(x.innerText);});'
           ' if (b) { b.click(); }})()')
    nav.esperar('(function(){var f=document.querySelector(".ui-dialog iframe"); return f && f.contentWindow '
                '&& f.contentWindow.apex && f.contentDocument.getElementById("P9_ID_CLIENTE");})()', 60)
    time.sleep(4)
    emision = nav.js(W + 'apex.item("P9_FECHA_EMISION").getValue()')

    # K1: cliente con 30 dias
    ic, rif = CLI["DIAG CREDITO 30"]
    nav.js(W + 'apex.item("P9_ID_CLIENTE").setValue("%d", "DIAG CREDITO 30 - %s");' % (ic, rif))
    time.sleep(7)
    cond = nav.js(W + 'apex.item("P9_CONDICION_PAGO").getValue()')
    venc = nav.js(W + 'apex.item("P9_FECHA_VENCIMIENTO").getValue()')
    esperado = None
    try:
        esperado = (datetime.strptime(emision, "%d/%m/%Y") + timedelta(days=30)).strftime("%d/%m/%Y")
    except Exception:
        pass
    ok("K1 un cliente con 30 dias propone la condicion Credito 30 Dias y su vencimiento (emision + 30)",
       str(cond) == str(COND30) and venc == esperado, (cond, COND30, emision, venc, esperado))

    # K2: cliente sin dias, con otra condicion ya elegida: no se toca
    nav.js(W + 'apex.item("P9_CONDICION_PAGO").setValue("%d");' % COND15)
    time.sleep(4)
    ic0, rif0 = CLI["DIAG CREDITO CONTADO"]
    nav.js(W + 'apex.item("P9_ID_CLIENTE").setValue("%d", "DIAG CREDITO CONTADO - %s");' % (ic0, rif0))
    time.sleep(6)
    cond2 = nav.js(W + 'apex.item("P9_CONDICION_PAGO").getValue()')
    ok("K2 un cliente sin dias de credito no cambia la condicion elegida", str(cond2) == str(COND15), (cond2, COND15))

    # no se guarda nada: se apaga el aviso de cambios sin guardar y se cierra el dialogo
    nav.js('(function(){try{' + W + 'apex.page.cancelWarnOnUnsavedChanges();}catch(e){}'
           'var b=document.querySelector(".ui-dialog .ui-dialog-titlebar-close");if(b){b.click();}})()')
    time.sleep(2)
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    limpia()
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
