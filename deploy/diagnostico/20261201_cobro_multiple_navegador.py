#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Cobro de varias facturas y con varias formas de pago (pagina 59, V14/V15, 2026-12-01), en navegador real.

Crea sus propios datos en el rango de prueba (cliente 900060 y dos facturas en Bs de la empresa 1) y al final
los borra todos, junto con el cobro, y devuelve el contador de folios COBRO al maximo real.

  W0 el registro va en una sola pantalla (facturas, formas de cobro y resumen con Guardar)
  W6 la retencion de IVA viene sola desde la factura (Todo, proporcional y correccion a mano)\n  W7 con una sola forma de cobro, su monto se propone solo (abono - retenciones)
  W8 tras un cobro parcial, Todo trae el saldo con la retencion que falta
  W9 los numeros se leen como se escriben (2.5 es 2,5 y no 25)
  W10 al salir de un campo de monto, queda en el formato del pais (2.5 -> 2,50)
  W11 el cliente que retiene ISLR: el cobro propone el ISLR y su concepto
  W12 otro concepto de ISLR en la fila recalcula el monto con ese concepto
  W1 al elegir el cliente se listan sus dos facturas por cobrar
  W2 el resumen en vivo: F1 todo (1.160) + F2 300 con 10 Bs de ISLR; formas 1.200 + 300 Bs -> sobran 50
  W3 si falta dinero, el cobro se rechaza diciendo cuanto falta y lo escrito se conserva
  W4 «Guardar cobro» registra el cobro C-...: dos lineas, dos formas, saldo a favor 50, F1 pagada y F2 con 280 (580 - 300; el ISLR va dentro del abono)
  W5 la lista de Recibos (24) muestra el aviso y Registrar cobro abre la 59

    python deploy/diagnostico/20261201_cobro_multiple_navegador.py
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
CLI, F1, F2, EMP = 900060, 900061, 900062, 1
USUARIO = "diag.cobromul"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")


def limpia():
    for s in ("delete from cobros_formas where id_cobro in (select id_cobro from cobros where id_cliente = :c)",
              "delete from recibos where id_factura in (select id_factura from facturas where id_cliente = :c)",
              "delete from cobros where id_cliente = :c",
              "delete from facturas_det where id_factura in (select id_factura from facturas where id_cliente = :c)",
              "delete from facturas where id_cliente = :c",
              "delete from clientes where id_cliente = :c"):
        cur.execute(s, c=CLI)
        con.commit()
    cur.execute("""update folio_contador set ultimo = nvl((select max(to_number(substr(numero, 3))) from cobros
                    where id_empresa = :e), 0) where id_empresa = :e and tipo = 'COBRO'""", e=EMP)
    con.commit()


limpia()
cur.execute("""insert into clientes (id_cliente, id_empresa, rif, razon_social, email, telefono, direccion, estado,
                                     fecha_creacion, cod_pais, tipo_persona, es_agente_retencion, porcentaje_retencion, es_spe)
               values (:c, :e, 'J-90006000-1', 'DIAG COBRO MULTIPLE', 'diag@synpex.local', '0000', 'Prueba', 'ACTIVO',
                       sysdate, 'VE', 'J', 'N', 0, 'N')""", c=CLI, e=EMP)
for fid, sub in ((F1, 1000), (F2, 500)):
    cur.execute("""insert into facturas (id_factura, id_empresa, id_cliente, tipo_documento, folio_factura, nro_control, cod_moneda,
                                         tipo_cambio, fecha_emision, subtotal, monto_impuesto, monto_total, estado, fecha_creacion)
                   values (:f, :e, :c, 'FAC', 'T-' || :f, '00-' || :f, 'VES', 1, trunc(sysdate), :s, :i, :t, 'TIMBRADA', systimestamp)""",
                f=fid, e=EMP, c=CLI, s=sub, i=sub * 0.16, t=sub * 1.16)
    cur.execute("""insert into facturas_det (id_detalle, id_factura, num_linea, descripcion, cantidad, precio_unitario,
                                             porcentaje_impuesto, monto_impuesto, subtotal_linea, monto_total_linea,
                                             tasa_cambio_aplicada, subtotal_bs, total_bs)
                   values (:f, :f, 1, 'Linea de prueba', 1, :s, 16, :i, :s, :t, 1, :s, :t)""",
                f=fid, s=sub, i=sub * 0.16, t=sub * 1.16)
con.commit()
cur.execute("select min(id_concepto) from islr_conceptos")
ISLR = cur.fetchone()[0]
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()


def num(s):
    s = str(s or "").strip()
    return float(s.replace(".", "").replace(",", ".")) if s else None


def llena(nav, abono2, forma2):
    nav.js('''(function(){
        var f1=document.querySelector('tr.spx-doc[data-id="%d"]'), f2=document.querySelector('tr.spx-doc[data-id="%d"]');
        spxTodo(f1.querySelector('button'));
        f2.querySelector('.spx-abono').value="%s"; f2.querySelector('.spx-rislr').value="10";
        f2.querySelector('.spx-concepto').value="%d"; f2.querySelector('.spx-cislr').value="ISLR-DIAG-1";
        var t=document.querySelector('#spx-formas tr.spx-forma'); t.querySelector('.spx-fmonto').value="1200";
        var u=spxAgregar(); u.querySelector('.spx-fmonto').value="%s"; u.querySelector('.spx-fref').value="DIAG-COB";
        spxCalc();})()''' % (F1, F2, abono2, ISLR, forma2))
    time.sleep(1)
    return {k: str(nav.js('(document.getElementById("%s")||{}).textContent' % k)) for k in
            ("spx-r-ab", "spx-r-ret", "spx-r-fo", "spx-r-dif", "spx-r-dift")}


nav = None
try:
    nav = aud.Nav(puerto=9431)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    nav.js('window.location.href="%s/f?p=100:59:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P59_ID_CLIENTE")', 60)
    time.sleep(2)
    nav.js('apex.item("P59_ID_CLIENTE").setValue("%d");' % CLI)   # dispara el change -> recarga
    time.sleep(5)
    nav.esperar('document.readyState === "complete" && document.querySelectorAll("tr.spx-doc").length > 0', 60)
    time.sleep(2)
    ids = nav.js('[...document.querySelectorAll("tr.spx-doc")].map(function(t){return t.getAttribute("data-id");}).join(",")')
    ok("W1 al elegir el cliente se listan sus dos facturas", ids == "%d,%d" % (F1, F2), ids)
    # W0 (2026-12-01): el registro va en UNA sola pantalla (el dueno probo las pestanas y dijo que separar
    # facturas, formas y resumen creaba confusion): sin pestanas y con las tres partes a la vista, el
    # resumen (con «Guardar cobro») debajo de las formas.
    pest = nav.js('JSON.stringify({t: document.querySelectorAll(".apex-rds li a, .apex-rds-item a").length,'
                  ' f: !!(document.getElementById("R43000000000002583") || {}).offsetParent,'
                  ' m: !!(document.getElementById("R43000000000002584") || {}).offsetParent,'
                  ' r: !!(document.getElementById("R43000000000002585") || {}).offsetParent,'
                  ' g: [...document.querySelectorAll("button")].some(function(b){return /Guardar cobro/.test(b.innerText) && !!b.offsetParent;})})')
    import json as _j
    pt = _j.loads(pest or "{}")
    ok("W0 el registro va en una sola pantalla: facturas, formas de cobro y resumen con Guardar, sin pestanas",
       pt.get("t") == 0 and pt.get("f") and pt.get("m") and pt.get("r") and pt.get("g"), pt)
    if os.environ.get("CAPTURA_COBRO"):
        nav.captura(os.environ["CAPTURA_COBRO"])

    # W3 primero: falta dinero (forma 2 = 100 en vez de 300)
    r = llena(nav, "300", "100")
    nav.js("spxGuardar()")
    time.sleep(5)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P59_ID_CLIENTE")', 60)
    time.sleep(3)
    body = str(nav.js("document.body.innerText") or "")
    abono = nav.js('(document.querySelector(\'tr.spx-doc[data-id="%d"] .spx-abono\')||{}).value' % F2)
    cur.execute("select count(*) from cobros where id_cliente = :c", c=CLI)
    ok("W3 si falta dinero se rechaza, dice cuanto falta y conserva lo escrito",
       "Falta dinero" in body and "faltan 150" in body.replace(".", "").replace(",00", "") and num(abono) == 300
       and cur.fetchone()[0] == 0, (body[:250], abono))

    # W2: ahora con 300 -> sobran 50 (reponer recargo lo escrito; se limpia y se llena de nuevo)
    nav.js('window.location.href="%s/f?p=100:59:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && document.querySelectorAll("tr.spx-doc").length > 0', 60)
    time.sleep(2)
    nav.js('''(function(){document.querySelectorAll("tr.spx-doc input").forEach(function(i){i.value="";});
              document.querySelectorAll("#spx-formas tr.spx-forma").forEach(function(t,i){ if(i>0){t.remove();} else {t.querySelector(".spx-fmonto").value="";} });})()''')
    r = llena(nav, "300", "300")
    ok("W2 resumen: abonado 1.460, retenciones 10, dinero 1.500, sobran 50",
       num(r["spx-r-ab"]) == 1460 and num(r["spx-r-ret"]) == 10 and num(r["spx-r-fo"]) == 1500
       and num(r["spx-r-dif"]) == 50 and r["spx-r-dift"].startswith("Sobra"), r)

    # W4
    nav.js("spxGuardar()")
    time.sleep(5)
    nav.esperar('document.readyState === "complete" && !!window.apex && apex.env.APP_PAGE_ID == "24"', 60)
    time.sleep(2)
    body = str(nav.js("document.body.innerText") or "")
    cur.execute("select id_cobro, numero, saldo_favor_bs from cobros where id_cliente = :c", c=CLI)
    cob = cur.fetchone()
    det = ()
    if cob:
        cur.execute("""select (select count(*) from recibos where id_cobro = :k), (select count(*) from cobros_formas where id_cobro = :k),
                              fn_saldo_factura(:f1), fn_saldo_factura(:f2), (select estado from facturas where id_factura = :f1),
                              (select retencion_islr_bs from recibos where id_cobro = :k and id_factura = :f2)
                         from dual""", k=cob[0], f1=F1, f2=F2)
        det = cur.fetchone()
    ok("W4 cobro registrado: 2 lineas, 2 formas, 50 a favor, F1 pagada y F2 con 280 (580 - 300; el ISLR va dentro del abono)",
       cob is not None and float(cob[2]) == 50 and det[0] == 2 and det[1] == 2 and float(det[2]) == 0
       and float(det[3]) == 280 and det[4] == "PAGADA" and float(det[5]) == 10, (cob, det))
    ok("W5 vuelve a Recibos con el aviso del cobro", cob is not None and ("Cobro %s registrado" % cob[1]) in body, body[:200])

    # W6 (2026-12-01, pedido del dueno): la retencion de IVA viene sola de la factura. Factura F3 de 600 + 96
    # de IVA con 72 Bs de retencion (75 %) y su comprobante: «Todo» pone 72,00 y el comprobante; la mitad
    # del abono, 36,00; y lo que el usuario corrige a mano ya no se toca.
    F3 = 900063
    cur.execute("""insert into facturas (id_factura, id_empresa, id_cliente, tipo_documento, folio_factura, nro_control, cod_moneda,
                                         tipo_cambio, fecha_emision, subtotal, monto_impuesto, monto_total, estado, fecha_creacion,
                                         porcentaje_retencion, retencion_iva_bs, nro_comprobante_retencion)
                   values (:f, :e, :c, 'FAC', 'T-' || :f, '00-' || :f, 'VES', 1, trunc(sysdate), 600, 96, 696, 'TIMBRADA',
                           systimestamp, 75, 72, '20261200000007')""", f=F3, e=EMP, c=CLI)
    cur.execute("""insert into facturas_det (id_detalle, id_factura, num_linea, descripcion, cantidad, precio_unitario,
                                             porcentaje_impuesto, monto_impuesto, subtotal_linea, monto_total_linea,
                                             tasa_cambio_aplicada, subtotal_bs, total_bs)
                   values (:f, :f, 1, 'Linea de prueba', 1, 600, 16, 96, 600, 696, 1, 600, 696)""", f=F3)
    con.commit()
    nav.js('window.location.href="%s/f?p=100:59:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P59_ID_CLIENTE")', 60)
    time.sleep(2)
    nav.js('apex.item("P59_ID_CLIENTE").setValue("%d");' % CLI)
    time.sleep(5)
    nav.esperar('document.querySelector(\'tr.spx-doc[data-id="%d"]\')' % F3, 60)
    time.sleep(1)
    SEL = 'document.querySelector(\'tr.spx-doc[data-id="%d"]\')' % F3
    nav.js('spxTodo(%s.querySelector("button"))' % SEL)
    todo = nav.js('%s.querySelector(".spx-riva").value + "|" + %s.querySelector(".spx-civa").value' % (SEL, SEL))
    nav.js('(function(){var tr=%s; tr.querySelector(".spx-abono").value="348"; spxAbono(tr.querySelector(".spx-abono"));})()' % SEL)
    mitad = nav.js('%s.querySelector(".spx-riva").value' % SEL)
    nav.js('(function(){var tr=%s; var r=tr.querySelector(".spx-riva"); r.value="30"; spxManual(r);'
           ' tr.querySelector(".spx-abono").value="696"; spxAbono(tr.querySelector(".spx-abono"));})()' % SEL)
    manual = nav.js('%s.querySelector(".spx-riva").value' % SEL)
    ok("W6 la retencion de IVA viene sola: Todo = 72,00 con su comprobante; la mitad = 36,00; lo corregido a mano se respeta",
       todo == "72,00|20261200000007" and mitad == "36,00" and manual == "30", (todo, mitad, manual))
    # W7 (2026-12-01): con una sola forma de cobro, su monto se propone solo (abono 696 - ret. 30 = 666) y el
    # resumen cuadra; si el usuario lo escribe, ya no se toca.
    sug = nav.js('document.querySelector("#spx-formas .spx-fmonto").value')
    cuad = nav.js('document.getElementById("spx-r-dift").textContent')
    nav.js('(function(){var m=document.querySelector("#spx-formas .spx-fmonto"); m.value="100";'
           ' m.dispatchEvent(new Event("input", {bubbles: true}));'
           ' var tr=%s; tr.querySelector(".spx-abono").value="500"; spxAbono(tr.querySelector(".spx-abono"));})()' % SEL)
    manual_f = nav.js('document.querySelector("#spx-formas .spx-fmonto").value')
    ok("W7 una sola forma de cobro: el monto se propone solo (666,00, cuadra) y lo escrito a mano se respeta",
       sug == "666,00" and cuad == "Cuadra" and manual_f == "100", (sug, cuad, manual_f))
    # W8 (2026-12-01): cobro PARCIAL y despues «Todo» sobre lo que queda. Los cobros reescriben
    # FACTURAS.RETENCION_IVA_BS con lo ya retenido; la retencion pendiente se calcula desde las lineas
    # (72 de la F3 menos los 36 ya retenidos = 36) y el comprobante de la factura no se repite.
    salida = cur.var(int)
    cur.execute("""declare v_c number; begin
        pkg_cobros.prc_registrar_cobro_multiple(:cli, trunc(sysdate),
            '[{"id_factura":' || :f3 || ',"monto":348,"ret_iva":36,"comp_iva":"20261200000008"}]',
            '[{"moneda":"VES","monto":312}]', null, :u, v_c); :out := v_c; end;""",
                cli=CLI, f3=F3, u=USUARIO, out=salida)
    con.commit()
    cur.execute("select retencion_iva_bs, fn_saldo_factura(id_factura) from facturas where id_factura = :f", f=F3)
    ret_f, saldo_f = cur.fetchone()
    nav.js('window.location.href="%s/f?p=100:59:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P59_ID_CLIENTE")', 60)
    time.sleep(2)
    nav.js('apex.item("P59_ID_CLIENTE").setValue("%d");' % CLI)
    time.sleep(5)
    nav.esperar(SEL, 60)
    time.sleep(1)
    nav.js('spxTodo(%s.querySelector("button"))' % SEL)
    ab8 = nav.js('%s.querySelector(".spx-abono").value' % SEL)
    ri8 = nav.js('%s.querySelector(".spx-riva").value' % SEL)
    ci8 = nav.js('%s.querySelector(".spx-civa").value' % SEL)
    ok("W8 tras un cobro parcial, Todo trae el saldo (348,00) con la retencion que falta (36,00) y sin repetir el comprobante",
       float(ret_f) == 36 and float(saldo_f) == 348 and ab8 == "348,00" and ri8 == "36,00" and ci8 == "",
       (ret_f, saldo_f, ab8, ri8, ci8))
    # W9 (2026-12-01): los numeros se leen como se escriben. Con coma decimal, «2.5» se leia como 25 y
    # 2,5 USD a 930,0032 salian como 23.250,08 Bs en vez de 2.325,01.
    lect = nav.js('JSON.stringify(["2.5", "2,5", "2.50", "1.004,00", "1.004", "1004", "1.234.567,89", "0,5", "3.600,5"]'
                  '.map(function(x){return spxNum(x);}))')
    nav.js('(function(){var tr=document.querySelector("#spx-formas tr.spx-forma");'
           ' tr.querySelector(".spx-fmon").value="USD"; spxMoneda(tr.querySelector(".spx-fmon"));'
           ' var m=tr.querySelector(".spx-fmonto"); m.value="2.5"; m.dispatchEvent(new Event("input", {bubbles: true}));})()')
    recibido = nav.js('document.getElementById("spx-r-fo").textContent')
    tasa_usd = nav.js('spxTasa("USD")')
    esperado = nav.js('spxFmt(Math.round(2.5 * spxTasa("USD") * 100) / 100)')
    ok("W9 los numeros se leen como se escriben: 2.5 = 2,5 (no 25) y 1.004,00 = 1.004",
       lect == "[2.5,2.5,2.5,1004,1004,1004,1234567.89,0.5,3600.5]" and recibido == esperado and tasa_usd > 0,
       (lect, recibido, esperado, tasa_usd))
    # W10 (2026-12-01): al salir de un campo de monto, se reescribe en el formato del pais (coma decimal).
    fmt = nav.js('''(function(){
        function sale(el, v){ el.value = v; el.dispatchEvent(new Event("input", {bubbles: true}));
                              el.dispatchEvent(new Event("change", {bubbles: true})); return el.value; }
        var tr = document.querySelector("#spx-formas tr.spx-forma");
        var fila = %s;
        return JSON.stringify([sale(tr.querySelector(".spx-fmonto"), "2.5"),
                               sale(tr.querySelector(".spx-ftasa"), "930.0032"),
                               sale(fila.querySelector(".spx-abono"), "1234.5"),
                               sale(fila.querySelector(".spx-rislr"), "103"),
                               sale(tr.querySelector(".spx-fmonto"), "1.004,5")]);
    })()''' % SEL)
    ok("W10 al salir del campo el monto queda en formato del pais: 2.5 -> 2,50; tasa 930,0032; 1234.5 -> 1.234,50",
       fmt == '["2,50","930,0032","1.234,50","103,00","1.004,50"]', fmt)
    # W11 (2026-12-03): si el cliente retiene ISLR (ficha: retiene_islr + concepto), el cobro propone el
    # ISLR que falta, en proporcion a lo abonado, y elige el concepto; lo corregido a mano se respeta.
    cur.execute("select min(id_concepto) from islr_conceptos where activo = 'S' and nvl(sustraendo_ut, 0) = 0"
                " and tarifa > 0 and base_pct = 100")
    K = cur.fetchone()[0]
    cur.execute("update clientes set retiene_islr = 'S', id_concepto_islr = :k where id_cliente = :c", k=K, c=CLI)
    con.commit()
    cur.execute("select fn_islr_factura_bs(:f, :k) from dual", f=F3, k=K)
    ISLR_F3 = float(cur.fetchone()[0])
    nav.js('window.location.href="%s/f?p=100:59:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P59_ID_CLIENTE")', 60)
    time.sleep(2)
    nav.js('apex.item("P59_ID_CLIENTE").setValue("%d");' % CLI)
    time.sleep(5)
    nav.esperar(SEL, 60)
    time.sleep(1)
    nav.js('spxTodo(%s.querySelector("button"))' % SEL)
    todo_i = nav.js('%s.querySelector(".spx-rislr").value + "|" + %s.querySelector(".spx-concepto").value' % (SEL, SEL))
    nav.js('(function(){var tr=%s; var r=tr.querySelector(".spx-rislr"); r.value="1"; spxManual(r);'
           ' tr.querySelector(".spx-abono").value="174"; spxAbono(tr.querySelector(".spx-abono"));})()' % SEL)
    manual_i = nav.js('%s.querySelector(".spx-rislr").value' % SEL)
    esp = nav.js('spxFmt(%s)' % ISLR_F3)
    ok("W11 el cliente que retiene ISLR: Todo propone el ISLR (%.2f) y su concepto; lo corregido a mano se respeta" % ISLR_F3,
       ISLR_F3 > 0 and todo_i == "%s|%d" % (esp, K) and manual_i == "1", (todo_i, esp, K, manual_i))
    # W12 (2026-12-03): un cliente puede retener varios conceptos: el de la ficha es el sugerido y al elegir
    # otro en la fila el ISLR se recalcula con ESE concepto (otro sin sustraendo; uno con sustraendo que
    # supera lo retenido da 0 y borra el monto; sin concepto no hay ISLR).
    cur.execute("select min(id_concepto) from islr_conceptos where activo = 'S' and nvl(sustraendo_ut, 0) = 0"
                " and tarifa > 0 and base_pct = 100 and id_concepto <> :k", k=K)
    K2 = cur.fetchone()[0]
    cur.execute("select min(id_concepto) from islr_conceptos where activo = 'S' and sustraendo_ut > 0")
    K3 = cur.fetchone()[0]
    cur.execute("select fn_islr_factura_bs(:f, :k2), fn_islr_factura_bs(:f, :k3) from dual", f=F3, k2=K2, k3=K3)
    e2, e3 = [float(x) for x in cur.fetchone()]
    nav.js('spxTodo(%s.querySelector("button"))' % SEL)
    base_i = nav.js('%s.querySelector(".spx-rislr").value' % SEL)
    def elige(k):
        nav.js('(function(){var s=%s.querySelector(".spx-concepto"); s.value="%s"; spxConcepto(s);})()' % (SEL, k))
        return nav.js('%s.querySelector(".spx-rislr").value' % SEL)
    r2 = elige(K2)
    r3 = elige(K3)
    r0 = elige("")
    esp2 = nav.js('spxFmt(%s)' % e2)
    ok("W12 otro concepto en la fila recalcula el ISLR: %s -> %.2f, concepto con sustraendo -> %.2f, sin concepto -> vacio"
       % (K2, e2, e3), e2 > 0 and base_i != esp2 and r2 == esp2 and r3 == ("" if e3 <= 0 else nav.js('spxFmt(%s)' % e3)) and r0 == "",
       (base_i, r2, esp2, r3, e3, r0))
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
