#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Revision de pantallas pedida por el duenio (2026-11-25), en navegador real y SIN modificar datos.

  R1 Facturacion (8): las facturas PAGADAS no salen en la lista (siguen en Reportes)
  R2b Libro (18): libro de ventas y de compras en pestanas, cada uno con su resumen del SENIAT
  R2 Libro (18): sin estado (formato del SENIAT); columna «Tipo de transaccion» con 01-reg / 03-anu
  R3 Libro (18): en una fila de venta la celda «Ver compra» queda vacia (y viceversa)
  R4 Compra impresa (39): boton «Volver a la compra» que regresa a la compra (28)
  R5 Kardex (43) filtrado por un articulo: sin «modelo de formato numerico no valido»
  R6 Panel (13): «Facturas por estado» usa los mismos estados que las listas (PROCESADA, no TIMBRADA)
  R7 Reportes (17): una sola columna «Ver» por fila (venta, compra o presupuesto) y estados en mayuscula
     con insignia
  R8 Recibo impreso (35): boton «Volver a Recibos»
  R9 Recibos (24): Desde y Hasta en la misma fila; Conciliado y Estado debajo, en la misma fila

Usa la empresa con mas documentos de Venezuela y un usuario temporal ADMIN.

    python deploy/diagnostico/20261125_revision_pantallas_navegador.py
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
omitidos = []


def ok(nombre, cond, det=""):
    print(("  OK   " if cond else "  FALLA") + " " + nombre + ("" if cond else "  -> " + str(det)[:240]))
    if not cond:
        fallas.append(nombre)


def omite(nombre, motivo):
    print("  [OMITIDO] " + nombre + ": " + motivo)
    omitidos.append(nombre)


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
cur.execute("""select e.id_empresa from empresas e where e.cod_pais = 'VE' and e.id_empresa < 900000
                order by (select count(*) from facturas f where f.id_empresa = e.id_empresa)
                       + (select count(*) from compras c where c.id_empresa = e.id_empresa) desc
                fetch first 1 rows only""")
EMP = cur.fetchone()[0]
cur.execute("""select max(k.id_producto_servicio) from kardex_mov k where k.id_empresa = :e""", e=EMP)
ART = cur.fetchone()[0]
# 2026-12-01: los filtros del Libro (18) y de Reportes (17) arrancan en el mes en curso, que al empezar un mes
# puede no tener documentos; la prueba se fija en el ultimo mes con facturas o compras de la empresa.
cur.execute("""select max(f) from (select max(fecha_emision) f from facturas where id_empresa = :e
                                   union all select max(fecha_emision) from compras where id_empresa = :e)""", e=EMP)
ULT = cur.fetchone()[0]
MES, ANIO = ULT.month, ULT.year

U = "diag.revision"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute(BORRA, u=U)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=U, m=U + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()

nav = aud.Nav(puerto=9316)


def abre(pag, esp='document.readyState === "complete" && !!window.apex'):
    nav.js('window.location.href="%s/f?p=100:%d:%s"' % (aud.BASE, pag, ses))
    nav.esperar(esp, 40)
    time.sleep(2.5)


def ve(url_js):
    nav.js("window.location.href=" + url_js)
    nav.esperar('document.readyState === "complete" && !!window.apex', 40)
    time.sleep(2.5)


def texto():
    return str(nav.js("document.body.innerText") or "")


try:
    aud.USUARIO = U
    ses = aud.entrar(nav)
    if not ses:
        sys.exit("login fallido")

    # R1
    abre(8)
    estados = nav.js('[...document.querySelectorAll(".status-badge")].map(function(b){return b.innerText.trim();}).join(",")')
    ok("R1 la lista de facturacion no muestra PAGADAS", "PAGADA" not in str(estados).split(","), estados)

    # R2 / R3
    abre(18, 'document.readyState === "complete" && !!window.apex && !!apex.item("P18_MES")')
    nav.js('(function(){apex.item("P18_MES").setValue("%d"); apex.item("P18_ANIO").setValue("%d");'
           'apex.submit({showProcessing:true});})()' % (MES, ANIO))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && document.querySelectorAll("table.a-IRR-table").length > 0', 40)
    time.sleep(2)
    # 2026-12-01: el libro no lleva estado; el tipo de transaccion (01-reg / 03-anu) lo reemplaza
    insignias = nav.js('document.querySelectorAll("table.a-IRR-table .status-badge").length')
    cab = nav.js('[...document.querySelectorAll("table.a-IRR-table th")].map(function(h){return h.innerText.trim();}).join("|")')
    tipos = nav.js('[...document.querySelectorAll("table.a-IRR-table td")].map(function(td){return td.innerText.trim();})'
                   '.filter(function(x){return x==="01-reg"||x==="03-anu";}).length')
    ok("R2 el libro no lleva estado y si el tipo de transaccion",
       (insignias or 0) == 0 and "Estado" not in str(cab).split("|") and "transacci" in str(cab) and (tipos or 0) > 0,
       (insignias, tipos, cab))
    # 2026-12-01: formato del SENIAT, en pestanas (sin «Mostrar todo»): cada libro con su resumen debajo
    libros = nav.js('JSON.stringify({t: [...document.querySelectorAll(".apex-rds li a, .apex-rds-item a")]'
                    '.map(function(a){return a.innerText.trim();}),'
                    ' v: !!document.getElementById("R43000000000000710"),'
                    ' c: !!document.getElementById("R43000000000002611"),'
                    ' rv: ((document.getElementById("R43000000000000730") || {}).textContent || "").slice(0, 3000),'
                    ' rc: ((document.getElementById("R43000000000002637") || {}).textContent || "").slice(0, 3000),'
                    ' vv: !!(document.getElementById("R43000000000000710") || {}).offsetParent,'
                    ' cv: !!(document.getElementById("R43000000000002611") || {}).offsetParent})')
    import json as _j
    lb = _j.loads(libros or "{}")
    ok("R2b libros de ventas y de compras en pestanas, cada uno con su resumen del SENIAT",
       lb.get("t") == ["Libro de ventas", "Libro de compras"] and lb.get("v") and lb.get("c")
       and lb.get("vv") and not lb.get("cv")
       and "Resumen del libro de ventas" in lb.get("rv", "") and "Débito fiscal" in lb.get("rv", "")
       and "Resumen del libro de compras" in lb.get("rc", "") and "Crédito fiscal" in lb.get("rc", ""),
       (lb.get("t"), lb.get("vv"), lb.get("cv"), lb.get("rv", "")[:80], lb.get("rc", "")[:80]))
    if os.environ.get("DEPURA_LIBRO"):
        print("DEPURA", nav.js('(function(){var p=document.getElementById("R43000000000002635");'
              'return JSON.stringify({p: !!p, html: p ? p.outerHTML.slice(0, 1500) : "",'
              ' err: (document.querySelector(".a-Notification--error, .t-Alert--danger")||{}).innerText || ""});})()'))
    if os.environ.get("CAPTURA_LIBRO"):
        nav.captura(os.environ["CAPTURA_LIBRO"])
    malas = nav.js('''(function(){var n=0;document.querySelectorAll("table.a-IRR-table td a").forEach(function(a){
        var h=decodeURIComponent(a.getAttribute("href")||"");
        if (/p28_id_compra=(&|,|$)/.test(h) || /p9_id_factura=(&|,|$)/.test(h)) { n++; } });return n;})()''')
    ok("R3 ninguna celda del libro lleva un enlace sin documento", malas == 0, malas)

    # R7 (reportes) y de alli R4 (compra impresa)
    abre(17, 'document.readyState === "complete" && !!window.apex && !!apex.item("P17_DESDE")')
    nav.js('(function(){apex.item("P17_DESDE").setValue("01/%02d/%d"); apex.item("P17_HASTA").setValue("");'
           'apex.submit({request:"APLICAR", showProcessing:true});})()' % (MES, ANIO))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && document.querySelectorAll("table.a-IRR-table").length > 0', 40)
    time.sleep(2)
    cab = nav.js('[...document.querySelectorAll("table.a-IRR-table th")].map(function(h){return h.innerText.trim();}).join("|")')
    sin_ver = nav.js('''(function(){var n=0;document.querySelectorAll("table.a-IRR-table tr").forEach(function(tr,i){
        if(i===0){return;} if(tr.querySelectorAll("td").length && !tr.querySelector("td a[href]")){n++;} });return n;})()''')
    est = nav.js('[...document.querySelectorAll("table.a-IRR-table td")].filter(function(td){return td.querySelector(".status-dot");})'
                 '.map(function(td){return td.innerText.trim();}).join(",")')
    est_l = [x for x in str(est).split(",") if x and x not in ("Venta", "Compra", "Presupuesto")]
    ok("R7 una sola columna Ver en cada fila y estados en mayuscula con insignia",
       "Ver compra" not in str(cab) and "Ver presup" not in str(cab) and sin_ver == 0
       and est_l and all(x == x.upper() for x in est_l), (cab, sin_ver, est_l[:8]))
    url_compra = nav.js('''(function(){var a=[...document.querySelectorAll("table.a-IRR-table td a")].find(function(a){
        return /p28_id_compra=[0-9]/.test(decodeURIComponent(a.getAttribute("href")||""));});return a?a.href:"";})()''')
    if url_compra:
        ve('"%s"' % url_compra)
        nav.js('document.getElementById("B43000000000001716").click()')
        nav.esperar('document.readyState === "complete" && !!document.getElementById("B43000000000002393")', 40)
        time.sleep(2)
        hay = nav.js('!!document.getElementById("B43000000000002393")')
        nav.js('document.getElementById("B43000000000002393").click()')
        nav.esperar('document.readyState === "complete" && !!document.getElementById("B43000000000001716")', 40)
        vuelta = nav.js('apex.item("P28_ID_COMPRA").getValue()')
        ok("R4 la compra impresa vuelve a su compra", hay and str(vuelta).strip() != "", (hay, vuelta))
    else:
        omite("R4", "la empresa no tiene compras en Reportes")

    # R5
    if ART:
        abre(43, '!!document.getElementById("P43_ID_ARTICULO")')
        nav.js('apex.item("P43_ID_ARTICULO").setValue("%d");apex.item("P43_DESDE").setValue("");' % ART)
        nav.js('apex.submit({request:"FILTRAR"})')
        nav.esperar('document.readyState === "complete" && !!window.apex', 40)
        time.sleep(3)
        tx = texto()
        ok("R5 el kardex filtrado por articulo no da error de formato",
           "formato num" not in tx.lower() and "ORA-" not in tx, tx[-300:])
    else:
        omite("R5", "sin movimientos de kardex")

    # R6
    abre(13, 'document.readyState === "complete" && !!window.apex')
    time.sleep(4)
    tx = texto()
    ok("R6 el panel usa PROCESADA y no TIMBRADA", "TIMBRADA" not in tx, tx[:200])

    # R8 (desde la lista de recibos) y R9
    abre(24, '!!document.getElementById("P24_DESDE")')
    fila = nav.js('''(function(){function y(n){var e=document.getElementById(n+"_CONTAINER")||document.getElementById(n);
        return e?Math.round(e.getBoundingClientRect().top):-1;}
        return [y("P24_DESDE"),y("P24_HASTA"),y("P24_CONCILIADO"),y("P24_ESTADO")].join(",");})()''')
    ys = [int(x) for x in str(fila).split(",")]
    ok("R9 Desde/Hasta en una fila y Conciliado/Estado en la siguiente",
       ys[0] == ys[1] and ys[2] == ys[3] and ys[2] > ys[0] >= 0, fila)
    url_rec = nav.js('''(function(){var a=[...document.querySelectorAll("a[href]")].find(function(a){
        var h=decodeURIComponent(a.getAttribute("href")||"");return /p35_id_recibo=[0-9]/.test(h);});return a?a.href:"";})()''')
    if url_rec:
        ve('"%s"' % url_rec)
        nav.esperar('!!document.getElementById("B43000000000002394")', 30)
        ok("R8 el recibo impreso tiene «Volver a Recibos»", nav.js('!!document.getElementById("B43000000000002394")'))
    else:
        # al recibo impreso se llega desde el dialogo del recibo: se comprueba el boton en el diccionario
        cur.execute("""select count(*) from apex_application_page_buttons
                        where application_id = 100 and page_id = 35 and button_name = 'BTN_VOLVER'
                          and redirect_url like '%:24:%'""")
        ok("R8 el recibo impreso tiene «Volver a Recibos» (diccionario)", cur.fetchone()[0] == 1)
finally:
    nav.cerrar()
    cur.execute(BORRA, u=U)
    con.close()

print("\nRESULTADO: FALLAS=%d%s" % (len(fallas), (" OMITIDOS=%d" % len(omitidos)) if omitidos else ""))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
