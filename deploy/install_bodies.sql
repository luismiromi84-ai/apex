-- Synpex - instalación de PACKAGE BODY
-- Los bodies NO están versionados todavía. Primero ejecutar deploy/export_bodies.sql
-- y confirmar que package_bodies/ contiene los 7 archivos.
-- Ejecutar desde la raíz del repositorio:
--   sqlplus usuario/clave@servicio @deploy/install_bodies.sql

set define off
set verify off
set feedback on
whenever sqlerror exit sql.sqlcode rollback

@@../package_bodies/pkg_usuario.sql
@@../package_bodies/pkg_presupuestos.sql
@@../package_bodies/pkg_presupuesto_detalle.sql
@@../package_bodies/pkg_facturacion.sql
@@../package_bodies/pkg_factura_detalle.sql
@@../package_bodies/pkg_gasto_real.sql
@@../package_bodies/pkg_empresa_logo.sql
@@../package_bodies/pkg_reportes_presupuesto.sql
@@../package_bodies/pkg_reportes_factura.sql
@@../package_bodies/pkg_retenciones.sql
@@../package_bodies/pkg_compras.sql
@@../package_bodies/pkg_compra_detalle.sql
@@../package_bodies/pkg_inventario.sql
@@../package_bodies/pkg_reportes_saldos.sql
@@../package_bodies/pkg_ia_consultas.sql
@@../package_bodies/pkg_cobros.sql
@@../package_bodies/pkg_pagos.sql
@@../package_bodies/pkg_toma_fisica.sql
@@../package_bodies/pkg_contabilidad.sql
@@../package_bodies/pkg_conciliacion.sql
@@../package_bodies/pkg_movimientos.sql
@@../package_bodies/pkg_ajustes.sql

prompt Bodies compilados. Ejecutar @deploy/verify.sql
