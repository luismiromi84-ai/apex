#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V5, otros movimientos de caja y banco, en navegador real (2026-12-03). Empresa 1, usuario temporal ADMIN,
cuentas propias «DIAG MOV ...» que se borran al final.

  N1 la pantalla 60 tiene sus pestanas (Mostrar todo, lista y formulario) y se ve el menu «Movimientos de caja y banco»
  N2 el formulario cambia con el tipo: destino solo en transferencia y deposito; monto de destino solo con monedas distintas
  N3 registrar una comision escribiendo 50.5 (con punto): queda 50,50, sale el aviso M-... y la lista la muestra
  N4 una transferencia al mismo origen y destino se rechaza con su aviso y deja abierta la pestana del formulario
  N5 anular desde la lista: queda ANULADO (y la lista lo dice)
  N6 la conciliacion (48) lista las lineas del movimiento, se marcan y suman con su signo al saldo del sistema
  N7 Cajas y bancos (46) trae «Otros movimientos» y el saldo los incluye

    python deploy/diagnostico/20261203_movimientos_navegador.py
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
EMP = 1
USUARIO = "diag.movs"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")


def limpia():
    for s in ("update movimientos_fondos_lin set id_conciliacion = null where id_cuenta in "
              "(select id_cuenta from cuentas_fondos where nombre like 'DIAG MOV%')",
              "delete from conciliaciones where id_cuenta in (select id_cuenta from cuentas_fondos where nombre like 'DIAG MOV%')",
              "delete from movimientos_fondos_lin where id_cuenta in (select id_cuenta from cuentas_fondos where nombre like 'DIAG MOV%')",
              "delete from movimientos_fondos m where not exists (select 1 from movimientos_fondos_lin l where l.id_movimiento = m.id_movimiento)",
              "delete from cuentas_fondos where nombre like 'DIAG MOV%'"):
        cur.execute(s)
        con.commit()
    # el contador de folios vuelve al maximo real (una prueba no deja contadores por delante)
    cur.execute("""update folio_contador set ultimo = nvl((select max(to_number(substr(numero, 3))) from movimientos_fondos
                    where id_empresa = :e), 0) where id_empresa = :e and tipo = 'MOVIMIENTO'""", e=EMP)
    con.commit()


limpia()
cur.execute("""insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
               values (:e, 'DIAG MOV CAJA', 'CAJA', null, 'VES', 'N', 'ACTIVO', 'DIAG')""", e=EMP)
cur.execute("""insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
               values (:e, 'DIAG MOV BANCO', 'BANCO', 'Banco DIAG', 'VES', 'N', 'ACTIVO', 'DIAG')""", e=EMP)
cur.execute("""insert into cuentas_fondos (id_empresa, nombre, tipo, banco, cod_moneda, es_principal, estado, creado_por)
               values (:e, 'DIAG MOV USD', 'BANCO', 'Banco DIAG', 'USD', 'N', 'ACTIVO', 'DIAG')""", e=EMP)
con.commit()
cur.execute("select id_cuenta, nombre from cuentas_fondos where nombre like 'DIAG MOV%'")
CTA = {n: i for i, n in cur.fetchall()}
CAJA, BANCO, USD = CTA["DIAG MOV CAJA"], CTA["DIAG MOV BANCO"], CTA["DIAG MOV USD"]
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()

LISTA = "R43000000000002646"
FORM = "R43000000000002647"
nav = None
try:
    nav = aud.Nav(puerto=9441)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    if not ses:
        sys.exit("login fallido")
    nav.js('window.location.href="%s/f?p=100:60:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P60_TIPO")', 60)
    time.sleep(2)

    # N1
    d = json.loads(nav.js('JSON.stringify({t: [...document.querySelectorAll(".apex-rds li a, .apex-rds-item a")]'
                          '.map(function(a){return a.innerText.trim();}),'
                          ' l: !!document.getElementById("%s"), f: !!document.getElementById("%s")})' % (LISTA, FORM)))
    ok("N1 la pantalla 60 tiene la lista y el formulario en pestanas", d["l"] and d["f"] and
       d["t"] == ["Mostrar todo", "Movimientos registrados", "Registrar movimiento"], d)

    # N2: el formulario cambia con el tipo y las monedas
    def vis(item):
        return nav.js('!!(document.getElementById("%s_CONTAINER") || {}).offsetParent' % item)

    base = (bool(vis("P60_CUENTA_DEST")), bool(vis("P60_MONTO_DEST")))
    nav.js('apex.item("P60_TIPO").setValue("TRANSFERENCIA"); apex.item("P60_CUENTA").setValue("%d");'
           ' apex.item("P60_CUENTA_DEST").setValue("%d");' % (BANCO, CAJA))
    time.sleep(1)
    misma = (bool(vis("P60_CUENTA_DEST")), bool(vis("P60_MONTO_DEST")))
    nav.js('apex.item("P60_CUENTA_DEST").setValue("%d");' % USD)
    time.sleep(1)
    otra = (bool(vis("P60_CUENTA_DEST")), bool(vis("P60_MONTO_DEST")))
    nav.js('apex.item("P60_TIPO").setValue("COMISION");')
    time.sleep(1)
    vuelta = (bool(vis("P60_CUENTA_DEST")), bool(vis("P60_MONTO_DEST")))
    ok("N2 el formulario cambia con el tipo y las monedas",
       base == (False, False) and misma == (True, False) and otra == (True, True) and vuelta == (False, False),
       (base, misma, otra, vuelta))

    # N3: comision escrita con punto
    nav.js('apex.item("P60_TIPO").setValue("COMISION"); apex.item("P60_CUENTA").setValue("%d");'
           ' apex.item("P60_FECHA").setValue(apex.item("P60_FECHA").getValue());'
           ' apex.item("P60_CONCEPTO").setValue("Comision de prueba"); apex.item("P60_REFERENCIA").setValue("DIAG-NAV");'
           ' var m = document.getElementById("P60_MONTO"); m.value = "50.5"; m.dispatchEvent(new Event("change", {bubbles: true}));'
           % BANCO)
    time.sleep(1)
    monto_formateado = nav.js('document.getElementById("P60_MONTO").value')
    nav.js('[...document.querySelectorAll("button")].find(function(b){return /Guardar movimiento/.test(b.innerText);}).click()')
    time.sleep(5)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P60_TIPO")', 60)
    time.sleep(2)
    aviso = nav.js('((document.querySelector("#t_Alert_Success") || {}).innerText || "")')
    tabla = nav.js('(document.querySelector("#%s table.spx-cc") || {}).innerText || ""' % LISTA)
    cur.execute("select m.id_movimiento, m.numero, l.monto, l.signo from movimientos_fondos m join movimientos_fondos_lin l "
                "on l.id_movimiento = m.id_movimiento where m.id_empresa = :e and m.referencia = 'DIAG-NAV'", e=EMP)
    fila = cur.fetchone()
    ok("N3 la comision escrita con punto (50.5) queda 50,50, con su numero y su aviso, y la lista la muestra",
       monto_formateado == "50,50" and fila is not None and float(fila[2]) == 50.5 and fila[3] == -1
       and fila[1] in str(aviso) and fila[1] in str(tabla) and "50,50 VES" in str(tabla),
       (monto_formateado, fila, aviso, str(tabla)[:200]))
    ID_COM = fila[0] if fila else None

    # N4: origen = destino
    nav.js('apex.item("P60_TIPO").setValue("TRANSFERENCIA"); apex.item("P60_CUENTA").setValue("%d");'
           ' apex.item("P60_CUENTA_DEST").setValue("%d"); apex.item("P60_MONTO").setValue("10");' % (BANCO, BANCO))
    nav.js('[...document.querySelectorAll("button")].find(function(b){return /Guardar movimiento/.test(b.innerText);}).click()')
    time.sleep(4)
    # el aviso de error de esta pagina se dibuja con retraso: se espera el aviso y despues la pestana del formulario
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.querySelector("#t_Alert_Notification")', 60)
    TAB = ('(function(){var a=document.querySelector(".apex-rds li.apex-rds-selected a, .apex-rds-item.apex-rds-selected a");'
           ' return !!a && /Registrar movimiento/.test(a.innerText);})()')
    nav.esperar(TAB, 25)
    error = nav.js('((document.querySelector("#t_Alert_Notification") || {}).innerText || "")')
    forma_abierta = nav.js(TAB)
    ok("N4 origen igual al destino se rechaza con su aviso y deja abierta la pestana del formulario",
       "distintas" in str(error) and forma_abierta is True, (error, forma_abierta))

    # N5: anular desde la lista
    nav.js('[...document.querySelectorAll(".apex-rds li a")].find(function(a){return /Movimientos registrados/.test(a.innerText);}).click()')
    time.sleep(1)
    confirmacion = nav.js('(function(){var a=[...document.querySelectorAll("#%s a")].find(function(x){return /Anular/.test(x.innerText);});'
                          ' return a ? (a.getAttribute("onclick") || "") : "";})()' % LISTA)
    nav.js('(function(){var a=[...document.querySelectorAll("#%s a")].find(function(x){return /Anular/.test(x.innerText);});'
           ' if (a) { a.click(); }})()' % LISTA)
    time.sleep(5)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P60_TIPO")', 60)
    time.sleep(2)
    cur.execute("select m.estado, l.estado from movimientos_fondos m join movimientos_fondos_lin l on l.id_movimiento = m.id_movimiento "
                "where m.id_movimiento = :i", i=ID_COM)
    est = cur.fetchone()
    tabla2 = nav.js('(document.querySelector("#%s table.spx-cc") || {}).innerText || ""' % LISTA)
    ok("N5 anular desde la lista deja el movimiento ANULADO y la lista lo dice",
       est == ("ANULADO", "ANULADO") and "Anulado" in str(tabla2) and "confirm(" in str(confirmacion),
       (est, str(tabla2)[:200], confirmacion))

    # N6: conciliacion con las lineas (se crean por el paquete: la conciliacion misma ya la prueban otras pruebas)
    cur.execute("""declare v1 number; v2 number; v3 number; c number; begin
        pkg_movimientos.prc_registrar(:e, 'COMISION', trunc(sysdate), :ban, null, 40, null, 'Comision N6', 'DIAG-N6A', :u, v1);
        pkg_movimientos.prc_registrar(:e, 'INTERES_GANADO', trunc(sysdate), :ban, null, 15, null, 'Interes N6', 'DIAG-N6B', :u, v2);
        pkg_movimientos.prc_registrar(:e, 'DEPOSITO', trunc(sysdate), :caja, :ban, 100, null, 'Deposito N6', 'DIAG-N6C', :u, v3);
        c := pkg_conciliacion.fn_abrir(:ban, trunc(sysdate), trunc(sysdate), :u); :conc := c; end;""",
                e=EMP, ban=BANCO, caja=CAJA, u=USUARIO, conc=(cx := cur.var(int)))
    con.commit()
    CONC = int(cx.getvalue())
    nav.js('window.location.href="%s/f?p=100:48:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.querySelector("table.spx-cc, .spx-cc")', 60)
    time.sleep(2)
    nav.js('(function(){var tr=[...document.querySelectorAll("tr")].find(function(r){return /DIAG MOV BANCO/.test(r.innerText);});'
           ' var a = tr ? [...tr.querySelectorAll("a")][0] : null; if (a) { a.click(); }})()')
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && document.querySelectorAll("input.spx-mov").length > 0', 60)
    time.sleep(2)
    movs = json.loads(nav.js('JSON.stringify([...document.querySelectorAll("input.spx-mov")].map(function(c){'
                             'return [c.getAttribute("data-t"), c.getAttribute("data-e"), c.getAttribute("data-imp")];}))'))
    nav.js('document.querySelectorAll("input.spx-mov").forEach(function(c){ c.checked = true; }); spxCuadre();')
    sis = nav.js('document.getElementById("spx-cc-sis").textContent')
    # 0 (saldo inicial) - 40 (comision) + 15 (interes) + 100 (deposito al banco) = 75
    ok("N6 la conciliacion lista las 3 lineas del banco y el saldo del sistema las suma con su signo (75,00)",
       len(movs) == 3 and all(m[0] == "M" for m in movs) and sorted(m[1] for m in movs) == ["0", "1", "1"] and sis == "75,00",
       (movs, sis))

    # N7: Cajas y bancos
    nav.js('window.location.href="%s/f?p=100:46:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!document.querySelector("table.spx-cta")', 60)
    time.sleep(2)
    t46 = json.loads(nav.js('JSON.stringify({cab: [...document.querySelectorAll("table.spx-cta th")].map(function(h){return h.innerText.trim();}),'
                            ' fila: ([...document.querySelectorAll("table.spx-cta tr")].find(function(r){return /DIAG MOV BANCO/.test(r.innerText);}) || {innerText: ""}).innerText})'))
    ok("N7 Cajas y bancos trae «Otros movimientos» y el saldo del banco los incluye (75,00)",
       "Otros movimientos (Bs)" in t46["cab"] and "75,00" in t46["fila"].replace("\n", " ").replace("\t", " "), t46)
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
