#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""V2 (XML de retenciones de ISLR y ARC) y V3 (IGTF por quincena), 2026-11-30, en navegador real y
sin modificar datos.

  X1 el boton «XML retenciones ISLR (SENIAT)» del Libro (18) descarga retenciones-islr-AAAAMM.xml
  X2 el XML es valido: raiz RelacionRetencionesISLR con RifAgente (letra + 9 digitos) y Periodo AAAAMM,
     un DetalleRetencion por linea de comprobante ISLR emitido del mes (como en la base)
  X3 formatos de cada detalle: RIF letra + 9 digitos, factura y control solo digitos, fecha DD/MM/AAAA,
     concepto de 3 digitos, monto y porcentaje con punto y 2 decimales; montos = base de la base
  A0 la 57 tiene pestanas: la lista de comprobantes y el comprobante anual (ARC)
  A1 en Comprobantes de retencion (57), «Ver ARC» con proveedor y anio abre el ARC (58) con el
     beneficiario y el total retenido del anio como en la base
  A2 el ARC tiene «Imprimir» y «Volver a Retenciones», que regresa a la 57
  G1 el IGTF percibido del Libro respeta la quincena (1ra quincena = cobros del 1 al 15)

    python deploy/diagnostico/20261130_islr_xml_arc_navegador.py
"""
import importlib.util
import os
import re
import shutil
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

AQUI = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("aud", os.path.join(AQUI, "20261125_auditoria_estandar.py"))
aud = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aud)

fallas = []
DESC = os.path.join(tempfile.gettempdir(), "opencode", "descargas-xml-islr")
shutil.rmtree(DESC, ignore_errors=True)
os.makedirs(DESC, exist_ok=True)


def ok(nombre, cond, det=""):
    print(("  OK   " if cond else "  FALLA") + " " + nombre + ("" if cond else "  -> " + str(det)[:300]))
    if not cond:
        fallas.append(nombre)


def num(s):
    s = str(s or "").strip()
    return float(s.replace(".", "").replace(",", ".")) if s else None


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
cur.execute("""select r.id_empresa, r.periodo_anio, extract(month from r.fecha_emision), count(*)
                 from retenciones r join retenciones_det d on d.id_retencion = r.id_retencion
                 join empresas e on e.id_empresa = r.id_empresa
                where r.tipo = 'ISLR' and r.estado = 'EMITIDO' and e.cod_pais = 'VE' and r.id_empresa < 900000
                group by r.id_empresa, r.periodo_anio, extract(month from r.fecha_emision)
                order by r.id_empresa desc fetch first 1 rows only""")
fila = cur.fetchone()
if not fila:
    print("sin retenciones de ISLR\nRESULTADO: FALLAS=0 OMITIDOS=1")
    sys.exit(0)
EMP, ANIO, MES, N_DET = fila
cur.execute("""select sum(d.base_imponible_bs) from retenciones r join retenciones_det d on d.id_retencion = r.id_retencion
                where r.id_empresa = :e and r.tipo = 'ISLR' and r.estado = 'EMITIDO'
                  and extract(year from r.fecha_emision) = :a and extract(month from r.fecha_emision) = :m""",
            e=EMP, a=ANIO, m=MES)
BASE_MES = float(cur.fetchone()[0])
cur.execute("""select r.id_proveedor, p.razon_social, sum(r.retenido_bs) from retenciones r
                 join proveedores p on p.id_proveedor = r.id_proveedor
                where r.id_empresa = :e and r.tipo = 'ISLR' and r.estado = 'EMITIDO'
                  and extract(year from r.fecha_emision) = :a
                group by r.id_proveedor, p.razon_social fetch first 1 rows only""", e=EMP, a=ANIO)
PROV, NOMBRE_PROV, RET_ANIO = cur.fetchone()
cur.execute("""select count(*) from recibos where id_empresa = :e and estado = 'ACTIVO' and nvl(igtf_bs, 0) > 0
                and extract(year from fecha_cobro) = :a and extract(month from fecha_cobro) = :m
                and extract(day from fecha_cobro) <= 15""", e=EMP, a=ANIO, m=MES)
IGTF_Q1 = cur.fetchone()[0]
cur.execute("""select count(*) from recibos where id_empresa = :e and estado = 'ACTIVO' and nvl(igtf_bs, 0) > 0
                and extract(year from fecha_cobro) = :a and extract(month from fecha_cobro) = :m""", e=EMP, a=ANIO, m=MES)
IGTF_MES = cur.fetchone()[0]
print("empresa %s, %02d/%s: %s lineas ISLR (base %.2f); proveedor %s retenido %s en el anio; IGTF mes %s, Q1 %s"
      % (EMP, MES, ANIO, N_DET, BASE_MES, NOMBRE_PROV, RET_ANIO, IGTF_MES, IGTF_Q1))

USUARIO = "diag.islrxml"
BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")
cur.execute(BORRA, u=USUARIO)
cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
               values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
            u=USUARIO, m=USUARIO + "@synpex.local", p=aud.CLAVE, e=EMP)
con.commit()


def libro(nav, ses, periodo):
    nav.js('window.location.href="%s/f?p=100:18:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P18_MES")', 60)
    time.sleep(2)
    nav.js('(function(){apex.item("P18_MES").setValue("%d"); apex.item("P18_ANIO").setValue("%d");'
           'apex.item("P18_PERIODO").setValue("%s"); apex.submit({showProcessing:true});})()' % (MES, ANIO, periodo))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P18_MES")', 60)
    time.sleep(2)


def espera_archivo(ext, seg=40):
    fin = time.time() + seg
    while time.time() < fin:
        for f in os.listdir(DESC):
            if f.endswith(ext):
                time.sleep(1)
                return os.path.join(DESC, f)
        time.sleep(0.5)
    return None


nav = None
try:
    nav = aud.Nav(puerto=9421)
    aud.USUARIO = USUARIO
    ses = aud.entrar(nav)
    nav.cmd("Browser.setDownloadBehavior", behavior="allow", downloadPath=DESC)

    # X1-X3
    libro(nav, ses, "MES")
    r = nav.js('(function(){var b=[...document.querySelectorAll("button")].find(function(x){return /XML retenciones ISLR/.test(x.innerText);});'
               'if(!b){return "SIN BOTON";} b.click(); return "OK";})()')
    ruta = espera_archivo(".xml")
    nombre = os.path.basename(ruta) if ruta else ""
    ok("X1 descarga retenciones-islr-%d%02d.xml" % (ANIO, MES), r == "OK" and nombre == "retenciones-islr-%d%02d.xml" % (ANIO, MES),
       (r, os.listdir(DESC)))
    det, raiz = [], None
    if ruta:
        crudo = open(ruta, "rb").read()
        try:
            raiz = ET.fromstring(crudo)
            det = raiz.findall("DetalleRetencion")
        except Exception as ex:
            raiz = str(ex)
    ok("X2 XML valido con RifAgente, Periodo y %d detalles" % N_DET,
       hasattr(raiz, "tag") and raiz.tag == "RelacionRetencionesISLR"
       and re.fullmatch(r"[JVEGPC]\d{9}", raiz.get("RifAgente", "")) is not None
       and raiz.get("Periodo") == "%d%02d" % (ANIO, MES) and len(det) == N_DET, raiz if not hasattr(raiz, "tag") else (raiz.attrib, len(det)))
    malos, suma = [], 0.0
    imp = re.compile(r"^\d+\.\d{2}$")
    for d in det:
        v = {h.tag: (h.text or "") for h in d}
        bien = (re.fullmatch(r"[JVEGPC]\d{9}", v.get("RifRetenido", "")) and re.fullmatch(r"\d+", v.get("NumeroFactura", ""))
                and re.fullmatch(r"\d+|NA", v.get("NumeroControl", "")) and re.fullmatch(r"\d{2}/\d{2}/\d{4}", v.get("FechaOperacion", ""))
                and re.fullmatch(r"\d{3}", v.get("CodigoConcepto", "")) and imp.match(v.get("MontoOperacion", ""))
                and imp.match(v.get("PorcentajeRetencion", "")))
        if not bien:
            malos.append(v)
        else:
            suma += float(v["MontoOperacion"])
    ok("X3 formatos de cada detalle y montos como en la base", not malos and abs(suma - BASE_MES) < 0.01, (malos[:1], suma, BASE_MES))

    # G1 IGTF por quincena
    libro(nav, ses, "Q1")
    txt = str(nav.js('(function(){var r=[...document.querySelectorAll(".t-Region")].find(function(x){var t=x.querySelector(".t-Region-title");'
                     'return t && /IGTF percibido/.test(t.innerText);}); return r ? r.innerText : "SIN REGION";})()') or "")
    if IGTF_Q1 == 0:
        ok("G1 en la 1ra quincena no hay IGTF (los %d cobros con IGTF son del 16 en adelante)" % IGTF_MES,
           "No se percibio IGTF" in txt, txt[:200])
    else:
        cobros = re.findall(r"\n\s*(USD|EUR|MXN)\s+(\d+)", txt)
        ok("G1 la 1ra quincena cuenta %d cobros con IGTF" % IGTF_Q1, sum(int(x[1]) for x in cobros) == IGTF_Q1, txt[:200])

    # A1-A2 ARC
    nav.js('window.location.href="%s/f?p=100:57:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P57_ARC_PROVEEDOR")', 60)
    time.sleep(2)
    pest = str(nav.js('[...document.querySelectorAll(".apex-rds a")].map(function(a){return a.innerText.trim();}).join("|")'))
    ok("A0 la 57 tiene pestanas: comprobantes y comprobante anual (ARC)",
       "ARC" in pest and "Comprobantes" in pest and pest.startswith("Mostrar todo") and len(pest.split("|")) == 3, pest)
    nav.js('[...document.querySelectorAll(".apex-rds a")].find(function(a){return /ARC/.test(a.innerText);}).click()')
    time.sleep(1)
    nav.js('(function(){apex.item("P57_ARC_PROVEEDOR").setValue("%d"); apex.item("P57_ARC_ANIO").setValue("%d");'
           '[...document.querySelectorAll("button")].find(function(b){return b.innerText.trim()==="Ver ARC";}).click();})()' % (PROV, ANIO))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && apex.env.APP_PAGE_ID == "58"', 60)
    time.sleep(2)
    doc = str(nav.js('(document.querySelector(".spx-ret")||{}).innerText || ""') or "")
    m = re.search(r"Total del ejercicio \d{4}\s+([\d.,]+)\s+([\d.,]+)", doc)
    ret = num(m.group(2)) if m else None
    ok("A1 el ARC muestra a %s y el retenido del anio (%.2f)" % (NOMBRE_PROV, RET_ANIO),
       NOMBRE_PROV in doc and "AR-C" in doc and ret is not None and abs(ret - float(RET_ANIO)) < 0.01, (doc[:200], ret))
    bot = str(nav.js('[...document.querySelectorAll("button")].map(function(b){return b.innerText.trim();}).join("|")'))
    nav.js('[...document.querySelectorAll("button")].find(function(b){return /Volver a Retenciones/.test(b.innerText);}).click()')
    time.sleep(3)
    nav.esperar('document.readyState === "complete" && !!window.apex', 60)
    time.sleep(2)
    ok("A2 el ARC tiene Imprimir y Volver a Retenciones, que regresa a la 57",
       "Imprimir" in bot and "Volver a Retenciones" in bot and str(nav.js("apex.env.APP_PAGE_ID")) == "57", bot)
finally:
    if nav:
        nav.cerrar()
    cur.execute(BORRA, u=USUARIO)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
