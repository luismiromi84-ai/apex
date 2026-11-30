#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""TXT de retenciones de IVA para el portal del SENIAT (V1, 2026-11-27), descarga real en el navegador.

  T1 el boton «TXT retenciones IVA (SENIAT)» del Libro (18) descarga retenciones-iva-AAAAMM.txt
  T2 una linea por cada linea de comprobante IVA emitido del mes (como en la base)
  T3 cada linea: 16 campos separados por tabulador, fin CRLF, sin encabezado
  T4 formatos: RIF sin guiones, periodo AAAAMM, fecha AAAA-MM-DD, operacion C, documento 01/02/03,
     importes con punto y 2 decimales, comprobante de 14 digitos, alicuota 16.00, expediente 0
  T5 cuadre de cada documento: total = base + IVA de sus alicuotas + exento
  T6 la quincena filtra por la fecha del comprobante (Q1 = 1 al 15) y sin datos avisa (-20195)
  T7 una empresa de Mexico no ve el boton
  T8 si un proveedor del periodo tiene un RIF invalido, no genera el archivo y lo nombra (-20195)
     (se prueba cambiando un RIF dentro de una transaccion que se deshace)
  T9 el RIF de una persona natural con 7 u 8 digitos sale con ceros a la izquierda (V046667789)

Sin modificar datos. Usa la empresa venezolana con mas comprobantes de IVA.

    python deploy/diagnostico/20261127_txt_retenciones_iva_navegador.py
"""
import importlib.util
import os
import re
import shutil
import sys
import tempfile
import time

AQUI = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("aud", os.path.join(AQUI, "20261125_auditoria_estandar.py"))
aud = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aud)

fallas = []
DESC = os.path.join(tempfile.gettempdir(), "opencode", "descargas-txt-iva")
shutil.rmtree(DESC, ignore_errors=True)
os.makedirs(DESC, exist_ok=True)


def ok(nombre, cond, det=""):
    print(("  OK   " if cond else "  FALLA") + " " + nombre + ("" if cond else "  -> " + str(det)[:300]))
    if not cond:
        fallas.append(nombre)


c = aud.credenciales()
con = aud.oracledb.connect(user=c["DB_USER"], password=c["DB_PASSWORD"], dsn=aud.CS)
cur = con.cursor()
cur.execute("alter session set current_schema = WKSP_SYPEXWS")
cur.execute("""select r.id_empresa, r.periodo_anio, r.periodo_mes, count(*)
                 from retenciones r join retenciones_det d on d.id_retencion = r.id_retencion
                 join empresas e on e.id_empresa = r.id_empresa
                where r.tipo = 'IVA' and r.estado = 'EMITIDO' and e.cod_pais = 'VE' and r.id_empresa < 900000
                  and not exists (select 1 from retenciones r2 join proveedores p on p.id_proveedor = r2.id_proveedor
                                   where r2.id_empresa = r.id_empresa and r2.tipo = 'IVA' and r2.estado = 'EMITIDO'
                                     and not regexp_like(replace(replace(upper(trim(p.rif)), '-', ''), ' ', ''),
                                                         '^([JGPC][0-9]{9}|[VE][0-9]{7,9})$'))
                group by r.id_empresa, r.periodo_anio, r.periodo_mes
                order by count(*) desc fetch first 1 rows only""")
fila = cur.fetchone()
if not fila:
    print("sin comprobantes de IVA\nRESULTADO: FALLAS=0 OMITIDOS=1")
    sys.exit(0)
EMP, ANIO, MES, _ = fila
# lineas esperadas: por la FECHA DE EMISION del comprobante dentro del mes
cur.execute("""select count(*) from retenciones r join retenciones_det d on d.id_retencion = r.id_retencion
                where r.id_empresa = :e and r.tipo = 'IVA' and r.estado = 'EMITIDO'
                  and r.fecha_emision >= to_date(:a || lpad(:m, 2, '0') || '01', 'YYYYMMDD')
                  and r.fecha_emision < add_months(to_date(:a || lpad(:m, 2, '0') || '01', 'YYYYMMDD'), 1)""",
            e=EMP, a=str(ANIO), m=str(MES))
N_MES = cur.fetchone()[0]
cur.execute("""select count(*) from retenciones r join retenciones_det d on d.id_retencion = r.id_retencion
                where r.id_empresa = :e and r.tipo = 'IVA' and r.estado = 'EMITIDO'
                  and r.fecha_emision >= to_date(:a || lpad(:m, 2, '0') || '01', 'YYYYMMDD')
                  and r.fecha_emision < to_date(:a || lpad(:m, 2, '0') || '16', 'YYYYMMDD')""",
            e=EMP, a=str(ANIO), m=str(MES))
N_Q1 = cur.fetchone()[0]
cur.execute("select id_empresa from empresas where cod_pais = 'MX' and id_empresa < 900000 fetch first 1 rows only")
EMP_MX = (cur.fetchone() or [None])[0]
print("empresa %s, %s/%s: %s lineas en el mes, %s en la 1ra quincena; empresa MX %s" % (EMP, MES, ANIO, N_MES, N_Q1, EMP_MX))

BORRA = ("begin delete from usuario_empresa where usuario_id in (select usuario_id from usuario "
         "where upper(username)=upper(:u)); commit; delete from usuario where upper(username)=upper(:u); commit; end;")


def usuario(u, emp):
    cur.execute(BORRA, u=u)
    cur.execute("""insert into usuario (username,email,password_hash,estado,id_empresa,rol_id,debe_cambiar_clave,reintentos_fallidos)
                   values (:u,:m,sypex_hash_password(:p),'ACTIVO',:e,(select id_rol from syn_roles where codigo_rol='ADMIN'),'N',0)""",
                u=u, m=u + "@synpex.local", p=aud.CLAVE, e=emp)
    con.commit()


usuario("diag.txtiva", EMP)
if EMP_MX:
    usuario("diag.txtmx", EMP_MX)


def libro(nav, ses, periodo):
    nav.js('window.location.href="%s/f?p=100:18:%s"' % (aud.BASE, ses))
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P18_MES")', 60)
    time.sleep(2)
    nav.js('(function(){apex.item("P18_MES").setValue("%d"); apex.item("P18_ANIO").setValue("%d");'
           'apex.item("P18_PERIODO").setValue("%s"); apex.submit({showProcessing:true});})()' % (MES, ANIO, periodo))
    time.sleep(4)
    nav.esperar('document.readyState === "complete" && !!window.apex && !!apex.item("P18_MES")', 60)
    time.sleep(2)


def espera_txt(seg=40):
    fin = time.time() + seg
    while time.time() < fin:
        for f in os.listdir(DESC):
            if f.endswith(".txt"):
                time.sleep(1)
                return os.path.join(DESC, f)
        time.sleep(0.5)
    return None


nav = None
try:
    nav = aud.Nav(puerto=9381)
    aud.USUARIO = "diag.txtiva"
    ses = aud.entrar(nav)
    nav.cmd("Browser.setDownloadBehavior", behavior="allow", downloadPath=DESC)
    libro(nav, ses, "MES")
    pulsa = nav.js('(function(){var b=document.getElementById("B43000000000002416"); if(!b){return "SIN BOTON";} b.click(); return "OK";})()')
    ruta = espera_txt()
    nombre = os.path.basename(ruta) if ruta else ""
    ok("T1 el boton descarga retenciones-iva-%d%02d.txt" % (ANIO, MES),
       pulsa == "OK" and nombre == "retenciones-iva-%d%02d.txt" % (ANIO, MES), (pulsa, os.listdir(DESC)))
    crudo = open(ruta, "rb").read() if ruta else b""
    lineas = [x for x in crudo.decode("latin-1").split("\r\n") if x != ""]
    ok("T2 %d lineas, como en la base" % N_MES, len(lineas) == N_MES, len(lineas))
    ok("T3 16 campos con tabulador, CRLF y sin encabezado",
       crudo.endswith(b"\r\n") and crudo.count(b"\n") == crudo.count(b"\r\n")
       and all(len(x.split("\t")) == 16 for x in lineas) and not lineas[0].upper().startswith("RIF"), lineas[:1])
    imp = re.compile(r"^-?\d+\.\d{2}$")
    malos = []
    for x in lineas:
        f = x.split("\t")
        if not (re.fullmatch(r"[JVEGPC]\d{9}", f[0]) and f[1] == "%d%02d" % (ANIO, MES)
                and re.fullmatch(r"\d{4}-\d{2}-\d{2}", f[2]) and f[3] == "C" and f[4] in ("01", "02", "03")
                and re.fullmatch(r"[JVEGPC]\d{9}", f[5]) and f[6] and f[7]
                and all(imp.match(f[i]) for i in (8, 9, 10, 13, 14))
                and re.fullmatch(r"\d{14}", f[12]) and f[12][:6] == "%d%02d" % (ANIO, MES)
                and f[14] in ("16.00", "8.00", "31.00") and f[15] == "0"):
            malos.append(x)
        if f[15] != "0":
            malos.append(x)
    ok("T4 formato de cada campo", not malos, malos[:2])
    # T5: por documento (proveedor + numero), total = sum(base * (1 + alicuota)) + exento
    docs = {}
    for x in lineas:
        f = x.split("\t")
        k = (f[5], f[6], f[12])
        d = docs.setdefault(k, {"total": float(f[8]), "suma": 0.0})
        d["suma"] += round(float(f[9]) * (1 + float(f[14]) / 100), 2) + float(f[13])
    descuadre = {k: v for k, v in docs.items() if abs(v["total"] - v["suma"]) > 0.05}
    ok("T5 cada documento cuadra: total = base + IVA + exento", not descuadre, descuadre)

    # T6: 1ra quincena
    shutil.rmtree(DESC, ignore_errors=True)
    os.makedirs(DESC, exist_ok=True)
    libro(nav, ses, "Q1")
    nav.js('document.getElementById("B43000000000002416").click()')
    if N_Q1 > 0:
        ruta = espera_txt()
        n = len([x for x in open(ruta, "rb").read().decode("latin-1").split("\r\n") if x]) if ruta else -1
        ok("T6 la 1ra quincena trae %d lineas" % N_Q1, n == N_Q1, n)
    else:
        time.sleep(6)
        tx = str(nav.js("document.body.innerText") or "")
        ok("T6 sin retenciones en la 1ra quincena avisa", "No hay comprobantes de retencion de IVA" in tx
           and not os.listdir(DESC), tx[:200])

    # T8: RIF invalido, con un cambio que se deshace (rollback)
    cur.execute("""select r.id_empresa, r.periodo_anio, r.periodo_mes, r.id_proveedor
                     from retenciones r where r.tipo = 'IVA' and r.estado = 'EMITIDO' and r.id_empresa = :e
                    fetch first 1 rows only""", e=EMP)
    e8, a8, m8, prov8 = cur.fetchone()
    try:
        cur.execute("update proveedores set rif = 'J-1234' where id_proveedor = :p", p=prov8)
        v = cur.var(aud.oracledb.DB_TYPE_CLOB)
        cur.execute("begin :r := fn_txt_retenciones_iva(:e, :m, :a, 'MES'); end;", r=v, e=e8, m=m8, a=a8)
        ok("T8 RIF invalido: no genera y lo nombra", False, "genero el archivo")
    except Exception as ex:
        ok("T8 RIF invalido: no genera y lo nombra", "ORA-20195" in str(ex) and "J-1234" in str(ex), str(ex)[:200])
    finally:
        con.rollback()

    # T9: relleno con ceros de la persona natural (en la base, sin navegador)
    cur.execute("""select r.id_empresa, r.periodo_anio, r.periodo_mes, p.rif
                     from retenciones r join proveedores p on p.id_proveedor = r.id_proveedor
                    where r.tipo = 'IVA' and r.estado = 'EMITIDO'
                      and regexp_like(replace(replace(upper(trim(p.rif)), '-', ''), ' ', ''), '^[VE][0-9]{7,8}$')
                    fetch first 1 rows only""")
    corto = cur.fetchone()
    if corto:
        limpio = corto[3].replace("-", "").replace(" ", "").upper()
        esperado = limpio[0] + limpio[1:].rjust(9, "0")
        v = cur.var(aud.oracledb.DB_TYPE_CLOB)
        cur.execute("begin :r := fn_txt_retenciones_iva(:e, :m, :a, 'MES'); end;", r=v, e=corto[0], m=corto[2], a=corto[1])
        txt = v.getvalue().read()
        ok("T9 %s sale como %s" % (corto[3], esperado), ("	%s	" % esperado) in txt, txt[:200])
    else:
        print("  OMITIDO T9: no hay proveedores naturales con RIF de 7 u 8 digitos")

    # Mismo navegador, otro usuario: un segundo Edge con el mismo perfil no arranca mientras
    # quedan procesos hijos del primero (Nav.cerrar solo termina el principal).
    if EMP_MX:
        aud.USUARIO = "diag.txtmx"
        ses2 = aud.entrar(nav)
        nav.js('window.location.href="%s/f?p=100:18:%s"' % (aud.BASE, ses2))
        nav.esperar('document.readyState === "complete" && !!window.apex', 60)
        time.sleep(3)
        ok("T7 una empresa de Mexico no ve el boton", nav.js('!document.getElementById("B43000000000002416")'))
    else:
        print("  OMITIDO T7: no hay empresa de Mexico")
finally:
    if nav:
        nav.cerrar()
    for u in ("diag.txtiva", "diag.txtmx"):
        cur.execute(BORRA, u=u)
    con.close()

print("\nRESULTADO: FALLAS=%d" % len(fallas))
for f in fallas:
    print("  - " + f)
sys.exit(1 if fallas else 0)
