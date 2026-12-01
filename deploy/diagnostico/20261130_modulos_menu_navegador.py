#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Reorganizacion de modulos (2026-11-30), en navegador real y sin modificar datos.

  M1 ADMIN ve el menu por modulos, en orden: Inicio, Ventas, Compras, Inventario, Impuestos, Finanzas,
     Contabilidad, Reportes, Administracion (cada pagina una sola vez)
  M2 FACTURACION: Ventas con Facturacion y Cobros (sin Clientes ni Presupuestos); sin Compras,
     Contabilidad ni Administracion
  M3 ALMACEN: Inventario con Ajustes y Toma fisica; Compras sin Pagos; sin Ventas
  T1 Tasas de cambio (55): la ultima tasa USD de la base aparece en la tabla
  T2 una tasa que se aleja mucho de la anterior se rechaza (control de decimales) y no se guarda
  T3 FACTURACION ve las tasas pero no el formulario
  A1 Alicuotas (56): lista los impuestos del pais; Editar carga el formulario con el codigo bloqueado
  A2 un porcentaje fuera de 0-100 se rechaza y no se guarda
  R1 Retenciones (57): lista los comprobantes del periodo como la base
  R2 «Comprobante» abre la 31 con «Volver a Retenciones», que regresa a la 57
  R3 desde la compra, la 31 sigue con «Volver a la compra»

    python deploy/diagnostico/20261130_modulos_menu_navegador.py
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
cur.execute("""select r.id_empresa, trunc(r.fecha_emision, 'MM'), count(*) from retenciones r
                join empresas e on e.id_empresa = r.id_empresa
               where e.cod_pais = 'VE' and r.id_empresa < 900000
               group by r.id_empresa, trunc(r.fecha_emision, 'MM') order by count(*) desc fetch first 1 rows only""")
EMP, MES_RET, N_RET = cur.fetchone()
cur.execute("""select tasa_cambio, to_char(fecha_vigencia, 'DD/MM/YYYY') from tipo_cambio
                where moneda_origen = 'USD' and moneda_destino = 'VES' and tipo_tasa = 'REAL'
                order by fecha_vigencia desc fetch first 1 rows only""")
TASA_USD, FECHA_USD = cur.fetchone()
cur.execute("select count(*), sum(tasa_cambio) from tipo_cambio")
ANTES_TASAS = cur.fetchone()
cur.execute("select count(*), sum(porcentage) from impuestos")
ANTES_IMP = cur.fetchone()
cur.execute("select count(*) from impuestos where cod_pais = 'VE'")
N_IMP_VE = cur.fetchone()[0]
print("empresa %s, retenciones de %s: %s; USD %s del %s" % (EMP, MES_RET.strftime("%m/%Y"), N_RET, TASA_USD, FECHA_USD))

BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
USUARIOS = {"ADMIN": "diag.modadm", "FACTURACION": "diag.modfac", "ALMACEN": "diag.modalm"}
for rol, u in USUARIOS.items():
    cur.execute(BORRA, u=u)
    cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
                   values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol=:r),'N',0)""",
                u=u, m=u + "@synpex.local", p=aud.CLAVE, e=EMP, r=rol)
    con.commit()

MENU_JS = """(function(){var $t=apex.jQuery("#t_TreeNav"); if(!$t.length){return "SIN MENU";}
  var a=$t.treeView("getNodeAdapter"), raiz=a.root(), out=[];
  function rec(n,niv){ for(var i=0;i<a.childCount(n);i++){ var h=a.child(n,i);
      out.push({n:niv, t:a.getLabel(h)}); if(a.hasChildren(h)){rec(h,niv+1);} } }
  rec(raiz,0); return JSON.stringify(out);})()"""


def menu(nav):
    r = nav.js(MENU_JS)
    try:
        return json.loads(r)
    except Exception:
        return r


def ir(nav, ses, pag, cond='true'):
    nav.js('window.location.href="%s/f?p=100:%s:%s"' % (aud.BASE, pag, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && (%s)' % cond, 60)
    time.sleep(2)


def texto(nav, rid):
    return str(nav.js('(function(){var r=[...document.querySelectorAll(".t-Region")].find(function(x){return x.id && '
                      'x.querySelector(".t-Region-title") && x.querySelector(".t-Region-title").innerText.trim()===%s;});'
                      'return r ? r.innerText : "";})()' % json.dumps(rid)) or "")


def hijos(m, grupo):
    out, dentro = [], False
    for x in m:
        if x["n"] == 0:
            dentro = (x["t"] == grupo)
        elif dentro:
            out.append(x["t"])
    return out


nav = None
try:
    nav = aud.Nav(puerto=9401)
    # ---------------------------------------------------------------- ADMIN
    aud.USUARIO = USUARIOS["ADMIN"]
    ses = aud.entrar(nav)
    ir(nav, ses, 1, '!!document.getElementById("t_TreeNav")')
    m = menu(nav)
    top = [x["t"] for x in m if x["n"] == 0] if isinstance(m, list) else m
    esperado = ["Inicio", "Ventas", "Compras", "Inventario", "Impuestos", "Finanzas", "Contabilidad", "Reportes",
                "Administración"]
    hojas = [x["t"] for x in m if x["n"] == 1] if isinstance(m, list) else []
    ok("M1 ADMIN: menu por modulos en orden y sin repetidos",
       top == esperado and len(hojas) == len(set(hojas)) and "Tasas de cambio" in hojas
       and "Comprobantes de retención" in hojas and "Alícuotas de impuestos" in hojas, (top, hojas))

    # T1 / T2: tasas
    ir(nav, ses, 55, '!!document.getElementById("P55_TASA")')
    tx = texto(nav, "Tasas del BCV")
    tasa_txt = ("%.4f" % TASA_USD).replace(".", ",")
    ok("T1 la ultima tasa USD (%s del %s) esta en la tabla" % (tasa_txt, FECHA_USD), FECHA_USD in tx and tasa_txt in tx.replace(".", ""), tx[:300])
    nav.js('(function(){apex.item("P55_MONEDA").setValue("USD"); apex.item("P55_FECHA").setValue("%s");'
           'document.getElementById("P55_TASA").value="%s";'
           '[...document.querySelectorAll("button")].find(function(b){return /Guardar tasa/.test(b.innerText);}).click();})()'
           % (FECHA_USD, ("%.4f" % (TASA_USD * 10)).replace(".", ",")))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    body = str(nav.js("document.body.innerText") or "")
    cur.execute("select count(*), sum(tasa_cambio) from tipo_cambio")
    ok("T2 una tasa 10 veces mayor se rechaza y no se guarda", "se aleja mucho" in body and cur.fetchone() == ANTES_TASAS,
       body[:200])

    # A1 / A2: alicuotas
    ir(nav, ses, 56, '!!document.getElementById("P56_CODIGO")')
    tx = texto(nav, "Impuestos del pais")
    filas = int(nav.js('[...document.querySelectorAll(".spx-cc tbody tr")].length') or 0)
    nav.js('[...document.querySelectorAll(".spx-cc a")].find(function(a){return /Editar/.test(a.innerText);}).click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P56_CODIGO")', 60)
    time.sleep(2)
    cod = nav.js('apex.item("P56_CODIGO").getValue()')
    # APEX 26.1 dibuja un campo de solo lectura como texto fijo: el contenedor lleva is-readonly
    bloqueado = nav.js('(function(){var c=document.getElementById("P56_CODIGO_CONTAINER"); return !!c && c.classList.contains("is-readonly");})()')
    ok("A1 %d impuestos de VE; Editar carga el codigo bloqueado" % N_IMP_VE, filas == N_IMP_VE and str(cod).strip() != "" and bloqueado,
       (filas, cod, bloqueado))
    nav.js('(function(){document.getElementById("P56_PORCENTAJE").value="150";'
           '[...document.querySelectorAll("button")].find(function(b){return b.innerText.trim()==="Guardar";}).click();})()')
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    body = str(nav.js("document.body.innerText") or "")
    cur.execute("select count(*), sum(porcentage) from impuestos")
    ok("A2 porcentaje 150 se rechaza y no se guarda", "entre 0 y 100" in body and cur.fetchone() == ANTES_IMP, body[:200])

    # R1 / R2 / R3: retenciones
    ir(nav, ses, 57, '!!document.getElementById("P57_DESDE")')
    desde = MES_RET.strftime("01/%m/%Y")
    import calendar
    hasta = "%02d/%s" % (calendar.monthrange(MES_RET.year, MES_RET.month)[1], MES_RET.strftime("%m/%Y"))
    nav.js('(function(){apex.item("P57_DESDE").setValue("%s"); apex.item("P57_HASTA").setValue("%s");'
           'apex.item("P57_TIPO").setValue("TODAS");'
           '[...document.querySelectorAll("button")].find(function(b){return b.innerText.trim()==="Ver";}).click();})()' % (desde, hasta))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P57_DESDE")', 60)
    time.sleep(2)
    filas = int(nav.js('[...document.querySelectorAll(".spx-cc tbody tr")].filter(function(r){return r.cells.length>2;}).length') or 0)
    ok("R1 %d comprobantes de %s, como en la base" % (N_RET, MES_RET.strftime("%m/%Y")), filas == N_RET, filas)
    nav.js('[...document.querySelectorAll(".spx-cc a")].find(function(a){return /Comprobante/.test(a.innerText);}).click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P31_ID_COMPRA")', 60)
    time.sleep(2)
    bot = str(nav.js('[...document.querySelectorAll("button")].map(function(b){return b.innerText.trim();}).join("|")'))
    volvio = None
    if "Volver a Retenciones" in bot:
        nav.js('[...document.querySelectorAll("button")].find(function(b){return /Volver a Retenciones/.test(b.innerText);}).click()')
        time.sleep(3)
        nav.esperar('document.readyState === "complete" && !!window.apex', 60)
        time.sleep(2)
        volvio = str(nav.js("apex.env.APP_PAGE_ID"))
    ok("R2 el comprobante tiene Volver a Retenciones y regresa a la 57",
       "Volver a Retenciones" in bot and "Volver a la compra" not in bot and volvio == "57", (bot, volvio))
    # R3: desde la compra
    nav.js('[...document.querySelectorAll(".spx-cc a")].find(function(a){return /p28_id_compra/i.test(decodeURIComponent(a.href));}).click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P28_ID_COMPRA")', 60)
    time.sleep(2)
    href31 = nav.js('(function(){var b=[...document.querySelectorAll("button")].find(function(b){return /Imprimir comprobante/.test(b.innerText);});'
                    'if(!b){return "SIN BOTON";} b.click(); return "OK";})()')
    bot = ""
    if href31 == "OK":
        time.sleep(3)
        nav.esperar('document.readyState === "complete" && !!window.apex && !!document.getElementById("P31_ID_COMPRA")', 60)
        time.sleep(2)
        bot = str(nav.js('[...document.querySelectorAll("button")].map(function(b){return b.innerText.trim();}).join("|")'))
    ok("R3 desde la compra, la 31 vuelve a la compra", "Volver a la compra" in bot and "Volver a Retenciones" not in bot,
       (href31, bot))

    # ---------------------------------------------------------------- FACTURACION
    aud.USUARIO = USUARIOS["FACTURACION"]
    ses = aud.entrar(nav)
    ir(nav, ses, 1, '!!document.getElementById("t_TreeNav")')
    m = menu(nav)
    top = [x["t"] for x in m if x["n"] == 0]
    v = hijos(m, "Ventas")
    ok("M2 FACTURACION: Ventas con Facturacion y Cobros; sin Compras, Contabilidad ni Administracion",
       "Facturación" in v and "Cobros (recibos)" in v and "Clientes" not in v and "Presupuestos" not in v
       and "Compras" not in top and "Contabilidad" not in top and "Administración" not in top, (top, v))
    ir(nav, ses, 55, '!!document.querySelector(".spx-cc")')
    ok("T3 FACTURACION ve las tasas pero no el formulario", nav.js('!document.getElementById("P55_TASA")'))

    # ---------------------------------------------------------------- ALMACEN
    aud.USUARIO = USUARIOS["ALMACEN"]
    ses = aud.entrar(nav)
    ir(nav, ses, 1, '!!document.getElementById("t_TreeNav")')
    m = menu(nav)
    top = [x["t"] for x in m if x["n"] == 0]
    inv, com = hijos(m, "Inventario"), hijos(m, "Compras")
    ok("M3 ALMACEN: Inventario con Ajustes y Toma fisica; Compras sin Pagos; sin Ventas",
       "Ajustes de inventario" in inv and "Toma física" in inv and "Facturas de compra" in com
       and "Pagos" not in com and "Ventas" not in top, (top, inv, com))
finally:
    if nav:
        nav.cerrar()
    for u in USUARIOS.values():
        cur.execute(BORRA, u=u)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
