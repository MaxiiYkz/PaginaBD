--------------------------------------------------------------------------------
-- AINTEGRAEDI_EVAL2.sql
-- Evaluación Parcial N°2 – Implementación de Programas PL/SQL
-- Caso: Administración Integral de Edificios (AINTEGRAEDI)
-- Esquema compatible con: crea_pobla_tabla_bd_AINTEGRAED.sql
-- Autoría: Martín Vergara, Bastián Martínez, Maximiliano Páez
-- Docente: Alejandro Cofré - Duoc UC (Sede Viña del Mar) - 2025
--------------------------------------------------------------------------------

/*******************************************************************************
  NOTAS DE COMPATIBILIDAD
  - Este script NO crea ni modifica tablas del caso (COMUNA, EDIFICIO, GASTO_COMUN,
    PAGO_GASTO_COMUN, MULTA_ATRASO, etc.).
  - Solo crea objetos auxiliares (AUDITORIA_PAGOS_GC + SEQUENCE) y un PACKAGE con:
      * Procedimientos: SP_CALCULAR_TOTAL_EDIFICIO, SP_MARCAR_MOROSOS, SP_RESUMEN_EDIFICIO
      * Funciones: FN_TOTAL_PAGOS, FN_TOTAL_MOROSOS
      * Trigger: TRG_AUDIT_PAGO_GC (sobre PAGO_GASTO_COMUN)
  - Alineado al caso AINTEGRAEDI: cálculo de pagos, morosidad y auditoría.
*******************************************************************************/

-- ============================================================================
-- PASO 1: TRIGGER DE AUDITORÍA SOBRE PAGO_GASTO_COMUN
--   - Se dispara al insertar un pago.
--   - Registra la acción con datos clave para trazabilidad.
-- ============================================================================
CREATE OR REPLACE TRIGGER TRG_AUDIT_PAGO_GC
AFTER INSERT ON PAGO_GASTO_COMUN
FOR EACH ROW
BEGIN
  INSERT INTO AUDITORIA_PAGOS_GC (
    id_auditoria, fecha_accion, usuario_accion, tipo_evento,
    anno_mes_pcgc, id_edif, nro_depto, monto_registrado
  ) VALUES (
    SEQ_AUDITORIA_PAGOS.NEXTVAL, SYSDATE, USER, 'INSERT',
    :NEW.anno_mes_pcgc, :NEW.id_edif, :NEW.nro_depto, :NEW.monto_cancelado_pgc
  );
END;
/
SHOW ERRORS;

-- ============================================================================
-- PASO 2: PACKAGE – ESPECIFICACIÓN
--   Rutinas orientadas a:
--   * Calcular totales por edificio/periodo.
--   * Determinar y marcar morosidad en GASTO_COMUN usando estados de pago.
--   * Resumen ejecutivo (totales + % de cumplimiento).
-- ============================================================================
CREATE OR REPLACE PACKAGE PKG_AINTEGRAEDI AS
  -- Funciones utilitarias
  FUNCTION FN_TOTAL_PAGOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER;
  FUNCTION FN_TOTAL_MOROSOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER;
  FUNCTION FN_TOTAL_FACTURADO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER;

  -- Procedimientos principales
  PROCEDURE SP_CALCULAR_TOTAL_EDIFICIO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER);
  PROCEDURE SP_MARCAR_MOROSOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER, p_fecha_proceso IN DATE);
  PROCEDURE SP_RESUMEN_EDIFICIO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER);
END PKG_AINTEGRAEDI;
/
SHOW ERRORS;

-- ============================================================================
-- PASO 3: PACKAGE – CUERPO (IMPLEMENTACIÓN)
-- ============================================================================
CREATE OR REPLACE PACKAGE BODY PKG_AINTEGRAEDI AS

  -----------------------------------------------------------------------------
  -- Función: FN_TOTAL_PAGOS
  -- Retorna el total pagado (suma de PAGO_GASTO_COMUN.monto_cancelado_pgc)
  -- para un edificio y periodo.
  -----------------------------------------------------------------------------
  FUNCTION FN_TOTAL_PAGOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER IS
    v_total NUMBER := 0;
  BEGIN
    SELECT NVL(SUM(monto_cancelado_pgc), 0)
      INTO v_total
      FROM PAGO_GASTO_COMUN
     WHERE anno_mes_pcgc = p_anno_mes
       AND id_edif       = p_id_edificio;
    RETURN v_total;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RETURN 0;
  END FN_TOTAL_PAGOS;

  -----------------------------------------------------------------------------
  -- Función: FN_TOTAL_MOROSOS
  -- Cuenta departamentos con deuda pendiente para el periodo/edificio:
  --  deuda = GASTO_COMUN.monto_total_gc - SUM(pagos) > 0
  -- Considera todos los deptos del edificio en GASTO_COMUN.
  -----------------------------------------------------------------------------
  FUNCTION FN_TOTAL_MOROSOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER IS
    v_cnt NUMBER := 0;
  BEGIN
    SELECT COUNT(*)
      INTO v_cnt
      FROM (
        SELECT g.nro_depto,
               g.monto_total_gc - NVL( (
                 SELECT SUM(p.monto_cancelado_pgc)
                   FROM PAGO_GASTO_COMUN p
                  WHERE p.anno_mes_pcgc = g.anno_mes_pcgc
                    AND p.id_edif       = g.id_edif
                    AND p.nro_depto     = g.nro_depto
               ), 0) AS deuda
          FROM GASTO_COMUN g
         WHERE g.anno_mes_pcgc = p_anno_mes
           AND g.id_edif       = p_id_edificio
      )
     WHERE deuda > 0;
    RETURN v_cnt;
  EXCEPTION
    WHEN NO_DATA_FOUND THEN
      RETURN 0;
  END FN_TOTAL_MOROSOS;
  
  -----------------------------------------------------------------------------
  -- Procedimiento: FN_TOTAL_FACTURADO
  -----------------------------------------------------------------------------
  
  FUNCTION FN_TOTAL_FACTURADO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER IS
        v_total NUMBER := 0;
      BEGIN
        SELECT NVL(SUM(monto_total_gc), 0)
          INTO v_total
          FROM GASTO_COMUN
         WHERE anno_mes_pcgc = p_anno_mes
           AND id_edif       = p_id_edificio;
        RETURN v_total;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          RETURN 0;
      END FN_TOTAL_FACTURADO;

  -----------------------------------------------------------------------------
  -- Procedimiento: SP_CALCULAR_TOTAL_EDIFICIO
  -- Imprime totales (monto facturado vs monto pagado) y % de cumplimiento.
  -----------------------------------------------------------------------------
  PROCEDURE SP_CALCULAR_TOTAL_EDIFICIO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) IS
    v_facturado NUMBER := 0;
    v_pagado    NUMBER := 0;
    v_pct       NUMBER := 0;
  BEGIN
    SELECT NVL(SUM(monto_total_gc), 0)
      INTO v_facturado
      FROM GASTO_COMUN
     WHERE anno_mes_pcgc = p_anno_mes
       AND id_edif       = p_id_edificio;

    v_pagado := FN_TOTAL_PAGOS(p_anno_mes, p_id_edificio);

    IF v_facturado > 0 THEN
      v_pct := ROUND((v_pagado / v_facturado) * 100, 2);
    ELSE
      v_pct := 0;
    END IF;

    DBMS_OUTPUT.PUT_LINE('--- RESUMEN DE PAGOS ---');
    DBMS_OUTPUT.PUT_LINE('Periodo: ' || p_anno_mes || '  Edificio: ' || p_id_edificio);
    DBMS_OUTPUT.PUT_LINE('Facturado total: $' || v_facturado);
    DBMS_OUTPUT.PUT_LINE('Pagado total   : $' || v_pagado);
    DBMS_OUTPUT.PUT_LINE('Cumplimiento   : ' || v_pct || ' %');
  EXCEPTION
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('Error en SP_CALCULAR_TOTAL_EDIFICIO: ' || SQLERRM);
  END SP_CALCULAR_TOTAL_EDIFICIO;

  -----------------------------------------------------------------------------
  -- Procedimiento: SP_MARCAR_MOROSOS
  -- Actualiza GASTO_COMUN.id_epago (PAGADO TOTAL / PARCIAL / PENDIENTE)
  -- y calcula la multa (GASTO_COMUN.multa_gc) según días de atraso y la tabla
  -- MULTA_ATRASO, para el periodo y edificio dados.
  --
  -- Reglas:
  --  deuda = monto_total_gc - SUM(pagos)
  --  estado:
  --    - PAGADO TOTAL: deuda = 0
  --    - PAGADO PARCIAL: 0 < deuda < monto_total_gc
  --    - PENDIENTE: deuda = monto_total_gc
  --  días de atraso: TRUNC(p_fecha_proceso - g.fecha_hasta_gc)
  --  porcentaje multa: MULTA_ATRASO.porc_ma en rango de días y vigencia.
  -----------------------------------------------------------------------------
  PROCEDURE SP_MARCAR_MOROSOS(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER, p_fecha_proceso IN DATE) IS
    -- IDs de estado de pago
    v_id_total   ESTADO_PAGO.id_epago%TYPE;
    v_id_parcial ESTADO_PAGO.id_epago%TYPE;
    v_id_pend    ESTADO_PAGO.id_epago%TYPE;

    CURSOR c_gc IS
      SELECT g.anno_mes_pcgc, g.id_edif, g.nro_depto,
             g.monto_total_gc, g.fecha_hasta_gc
        FROM GASTO_COMUN g
       WHERE g.anno_mes_pcgc = p_anno_mes
         AND g.id_edif       = p_id_edificio;

    v_pagado    NUMBER;
    v_deuda     NUMBER;
    v_dias      NUMBER;
    v_porc_ma   NUMBER := 0;
  BEGIN
    -- Obtener IDs de estado por descripción para no depender de valores fijos
    SELECT id_epago INTO v_id_total   FROM ESTADO_PAGO WHERE UPPER(descripcion_epago) = 'PAGADO TOTAL';
    SELECT id_epago INTO v_id_parcial FROM ESTADO_PAGO WHERE UPPER(descripcion_epago) = 'PAGADO PARCIAL';
    SELECT id_epago INTO v_id_pend    FROM ESTADO_PAGO WHERE UPPER(descripcion_epago) = 'PENDIENTE';

    FOR r IN c_gc LOOP
      -- total pagado por depto
      SELECT NVL(SUM(p.monto_cancelado_pgc), 0)
        INTO v_pagado
        FROM PAGO_GASTO_COMUN p
       WHERE p.anno_mes_pcgc = r.anno_mes_pcgc
         AND p.id_edif       = r.id_edif
         AND p.nro_depto     = r.nro_depto;

      v_deuda := r.monto_total_gc - v_pagado;

      -- Estado de pago
      IF v_deuda <= 0 THEN
        UPDATE GASTO_COMUN
           SET id_epago = v_id_total,
               multa_gc = 0
         WHERE anno_mes_pcgc = r.anno_mes_pcgc
           AND id_edif       = r.id_edif
           AND nro_depto     = r.nro_depto;
      ELSIF v_deuda < r.monto_total_gc THEN
        -- Pago parcial
        v_dias := GREATEST(TRUNC(p_fecha_proceso - r.fecha_hasta_gc), 0);
        -- Buscar porcentaje de multa vigente para los días de atraso
        BEGIN
          SELECT porc_ma
            INTO v_porc_ma
            FROM MULTA_ATRASO
           WHERE p_fecha_proceso BETWEEN fini_vig_ma AND fter_vig_ma
             AND v_dias BETWEEN tot_dias_inf_ma AND tot_dias_sup_ma;
        EXCEPTION
          WHEN NO_DATA_FOUND THEN
            v_porc_ma := 0;
        END;

        UPDATE GASTO_COMUN
           SET id_epago = v_id_parcial,
               multa_gc = TRUNC(v_deuda * v_porc_ma)
         WHERE anno_mes_pcgc = r.anno_mes_pcgc
           AND id_edif       = r.id_edif
           AND nro_depto     = r.nro_depto;
      ELSE
        -- Sin pagos (pendiente)
        v_dias := GREATEST(TRUNC(p_fecha_proceso - r.fecha_hasta_gc), 0);
        BEGIN
          SELECT porc_ma
            INTO v_porc_ma
            FROM MULTA_ATRASO
           WHERE p_fecha_proceso BETWEEN fini_vig_ma AND fter_vig_ma
             AND v_dias BETWEEN tot_dias_inf_ma AND tot_dias_sup_ma;
        EXCEPTION
          WHEN NO_DATA_FOUND THEN
            v_porc_ma := 0;
        END;

        UPDATE GASTO_COMUN
           SET id_epago = v_id_pend,
               multa_gc = TRUNC(v_deuda * v_porc_ma)
         WHERE anno_mes_pcgc = r.anno_mes_pcgc
           AND id_edif       = r.id_edif
           AND nro_depto     = r.nro_depto;
      END IF;
    END LOOP;

    DBMS_OUTPUT.PUT_LINE('SP_MARCAR_MOROSOS: Estados y multas actualizados para periodo '||p_anno_mes||', edificio '||p_id_edificio||'.');
  EXCEPTION
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('Error en SP_MARCAR_MOROSOS: ' || SQLERRM);
  END SP_MARCAR_MOROSOS;

  -----------------------------------------------------------------------------
  -- Procedimiento: SP_RESUMEN_EDIFICIO
  -- Muestra totales facturados, pagados, % cumplimiento y # morosos.
  -----------------------------------------------------------------------------
  PROCEDURE SP_RESUMEN_EDIFICIO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) IS
    v_facturado NUMBER := 0; 
    v_pagado    NUMBER := 0;
    v_pct       NUMBER := 0;
    v_morosos   NUMBER := 0;
  BEGIN
    SELECT NVL(SUM(monto_total_gc), 0)
      INTO v_facturado
      FROM GASTO_COMUN
     WHERE anno_mes_pcgc = p_anno_mes
       AND id_edif       = p_id_edificio;

    v_pagado  := FN_TOTAL_PAGOS(p_anno_mes, p_id_edificio);
    v_morosos := FN_TOTAL_MOROSOS(p_anno_mes, p_id_edificio);

    IF v_facturado > 0 THEN
      v_pct := ROUND((v_pagado / v_facturado) * 100, 2);
    ELSE
      v_pct := 0;
    END IF;

    DBMS_OUTPUT.PUT_LINE('=== RESUMEN EDIFICIO ===');
    DBMS_OUTPUT.PUT_LINE('Periodo      : ' || p_anno_mes);
    DBMS_OUTPUT.PUT_LINE('Edificio     : ' || p_id_edificio);
    DBMS_OUTPUT.PUT_LINE('Facturado $  : ' || v_facturado);
    DBMS_OUTPUT.PUT_LINE('Pagado $     : ' || v_pagado);
    DBMS_OUTPUT.PUT_LINE('% Cumplimiento: ' || v_pct || ' %');
    DBMS_OUTPUT.PUT_LINE('Morosos (#)  : ' || v_morosos);
  EXCEPTION
    WHEN OTHERS THEN
      DBMS_OUTPUT.PUT_LINE('Error en SP_RESUMEN_EDIFICIO: ' || SQLERRM);
  END SP_RESUMEN_EDIFICIO;

END PKG_AINTEGRAEDI;
/
SHOW ERRORS;

-- ============================================================================
-- PASO 4: PRUEBAS
--   * Ajusta p_anno_mes / p_id_edificio a valores existentes en tu data.
--     El dataset de ejemplo del caso usa varios edificios (10,20,30,...) y
--     periodos tipo YYYYMM.
-- ============================================================================
SET SERVEROUTPUT ON;

DECLARE
  v_anno_mes NUMBER := 202504; -- Periodo de prueba: Mes de Abril
  v_id_edif  NUMBER := 10; -- Ajusta según tu data
BEGIN
  DBMS_OUTPUT.PUT_LINE('>>> PRUEBA: SP_CALCULAR_TOTAL_EDIFICIO');
  PKG_AINTEGRAEDI.SP_CALCULAR_TOTAL_EDIFICIO(v_anno_mes, v_id_edif);

  DBMS_OUTPUT.PUT_LINE(CHR(10) || '>>> PRUEBA: SP_MARCAR_MOROSOS');
  PKG_AINTEGRAEDI.SP_MARCAR_MOROSOS(v_anno_mes, v_id_edif, SYSDATE);

  DBMS_OUTPUT.PUT_LINE(CHR(10) || '>>> PRUEBA: SP_RESUMEN_EDIFICIO');
  PKG_AINTEGRAEDI.SP_RESUMEN_EDIFICIO(v_anno_mes, v_id_edif);
END;

