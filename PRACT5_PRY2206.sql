
-- Este bloque calcula, para cada profesional, la asignacion de
-- movilizacion extra, la asignacion por tipo de contrato y la
-- asignacion por profesion, tope maximo de $250.000 y registra errores

SET SERVEROUTPUT ON;

-- Variables bind 

-- Periodo a procesar, formato MMYYYY
VARIABLE p_periodo VARCHAR2(6)
-- Monto maximo de asignaciones por profesional
VARIABLE p_monto_limite NUMBER

BEGIN
  :p_periodo       := '062021';    -- Periodo de prueba pedido: junio de 2021
  :p_monto_limite  := 250000;      -- Tope definido 
END;
/


DECLARE

 
  -- Variables que traducen las bind a tipos utilizables

  v_mes_proceso   detalle_asignacion_mes.mes_proceso%TYPE  := TO_NUMBER(SUBSTR(:p_periodo,1,2));
  v_anno_proceso  detalle_asignacion_mes.anno_proceso%TYPE := TO_NUMBER(SUBSTR(:p_periodo,3,4));
  v_monto_limite  NUMBER := :p_monto_limite;


  -- VARRAY con los 5 porcentajes de movilizacion extra.

  TYPE t_varray_movil IS VARRAY(5) OF NUMBER(3,1);
  v_porc_movil t_varray_movil := t_varray_movil(2,4,5,7,9);


  --  Registro para acumular los datos de un profesional antes de
  --  insertarlos en DETALLE_ASIGNACION_MES.
  
  TYPE r_detalle IS RECORD (
    run_prof        detalle_asignacion_mes.run_profesional%TYPE,
    nombre_prof     detalle_asignacion_mes.nombre_profesional%TYPE,
    profesion       detalle_asignacion_mes.profesion%TYPE,
    nro_asesorias   NUMBER,
    monto_honorar   NUMBER,
    monto_movil     NUMBER,
    monto_tipocont  NUMBER,
    monto_asigprof  NUMBER,
    monto_total     NUMBER
  );
  v_det r_detalle;

  --  REGISTRO + COLECCION para el resumen por profesion. 
  
  TYPE r_resumen IS RECORD (
    profesion        resumen_mes_profesion.profesion%TYPE,
    total_asesorias  NUMBER := 0,
    tot_honorarios   NUMBER := 0,
    tot_movil        NUMBER := 0,
    tot_tipocont     NUMBER := 0,
    tot_asigprof     NUMBER := 0,
    tot_asignaciones NUMBER := 0
  );
  TYPE t_tab_resumen IS TABLE OF r_resumen INDEX BY VARCHAR2(25);
  v_resumen      t_tab_resumen;
  v_prof_actual  VARCHAR2(25);
  v_clave        VARCHAR2(25);


 
  --  Cursor explicito . Trae solo los datos basicos
  --  de cada profesional que se necesitan para calcular e insertar
  
  
  CURSOR c_profesionales IS
    SELECT p.numrun_prof, p.dvrun_prof, p.appaterno, p.nombre,
           p.cod_comuna, p.cod_profesion, p.cod_tpcontrato, p.sueldo,
           pr.nombre_profesion
    FROM   profesional p, profesion pr
    WHERE  p.cod_profesion = pr.cod_profesion
    ORDER BY pr.nombre_profesion, p.appaterno, p.nombre;


  -- Variables auxiliares para los calculos de cada vuelta
 
  v_nro_asesorias  NUMBER;
  v_monto_honorar  NUMBER;
  v_porc_tipocont  NUMBER;
  v_porc_asigprof  NUMBER;
  v_porc_movext    NUMBER;
  v_msg_oracle     VARCHAR2(300);  -- guarda SQLERRM antes de insertarlo 

  
  -- Excepcion definida por el usuario: se supero el tope de
  -- asignaciones permitido para un profesional.
 
  ex_tope_superado EXCEPTION;

BEGIN

 
  -- Paso A: dejar las tablas de resultado vacias para que el
  -- bloque se pueda volver a ejecutar cuantas veces se necesite.
  

  EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_asignacion_mes';
  EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_mes_profesion';
  EXECUTE IMMEDIATE 'TRUNCATE TABLE errores_proceso';


  -- Paso B: eliminar y volver a crear la secuencia de errores,
  -- para que el ERROR_ID siempre arranque limpio en cada ejecucion.

  BEGIN
    EXECUTE IMMEDIATE 'DROP SEQUENCE sq_error';
  EXCEPTION
    WHEN OTHERS THEN
      NULL; -- si la secuencia no existia todavia, no es un error real
  END;
  EXECUTE IMMEDIATE 'CREATE SEQUENCE sq_error START WITH 1 INCREMENT BY 1';

 
  -- Paso C: recorrer todods los profesionales 
 
  FOR prof IN c_profesionales LOOP

   
    -- C.1 Cantidad de asesorias y total de honorarios del mes
    --      procesado 
  
    SELECT COUNT(*), NVL(SUM(honorario),0)
    INTO   v_nro_asesorias, v_monto_honorar
    FROM   asesoria
    WHERE  numrun_prof = prof.numrun_prof
    AND    EXTRACT(MONTH FROM inicio_asesoria) = v_mes_proceso
    AND    EXTRACT(YEAR  FROM inicio_asesoria) = v_anno_proceso;

   -- C.2 Porcentaje de incentivo por tipo de contrato
   
    INTO   v_porc_tipocont
    FROM   tipo_contrato
    WHERE  cod_tpcontrato = prof.cod_tpcontrato;
 
 
    -- C.3 Porcentaje de asignacion por profesion. 
    
    BEGIN
      SELECT asignacion
      INTO   v_porc_asigprof
      FROM   porcentaje_profesion
      WHERE  cod_profesion = prof.cod_profesion;
    EXCEPTION
      WHEN OTHERS THEN
        v_porc_asigprof := 0;
        v_msg_oracle := SQLERRM;  -- SQLERRM solo se puede llamar desde PL/SQL, no dentro de un INSERT
        INSERT INTO errores_proceso (error_id, mensaje_error_oracle, mensaje_error_usr)
        VALUES (sq_error.NEXTVAL,
                v_msg_oracle,
                'Error al obtener porcentaje de asignación para el run Nro. ' || prof.numrun_prof);
    END;

    
    -- C.4 Calculo de movilizacion extra. Todo el calculo se hace el VARRAY segun la comuna
    --  y tope de honorarios.
    
    
    v_porc_movext := 0;
    CASE prof.cod_comuna
      WHEN 82 THEN                              -- Santiago
        IF v_monto_honorar < 350000 THEN
          v_porc_movext := v_porc_movil(1);
        END IF;
      WHEN 83 THEN                              -- Nunoa 
        v_porc_movext := v_porc_movil(2);
      WHEN 85 THEN                              -- La Reina
        IF v_monto_honorar < 400000 THEN
          v_porc_movext := v_porc_movil(3);
        END IF;
      WHEN 86 THEN                              -- La Florida
        IF v_monto_honorar < 800000 THEN
          v_porc_movext := v_porc_movil(4);
        END IF;
      WHEN 89 THEN                              -- Macul
        IF v_monto_honorar < 680000 THEN
          v_porc_movext := v_porc_movil(5);
        END IF;
      ELSE
        v_porc_movext := 0;                     -- otra comuna: no aplica
    END CASE;

   
    -- C.5 Montos de cada asignacion, redondeados a entero.
    --   La asignacion por profesion se calcula sobre el sueldo 
    -- las otras dos, sobre la  suma de honorarios del mes
    
    v_det.monto_movil    := ROUND(v_monto_honorar * v_porc_movext   / 100);
    v_det.monto_tipocont := ROUND(v_monto_honorar * v_porc_tipocont / 100);
    v_det.monto_asigprof := ROUND(prof.sueldo      * v_porc_asigprof / 100);

    -- Total de asignaciones = suma de las tres 
    v_det.monto_total := v_det.monto_movil + v_det.monto_tipocont + v_det.monto_asigprof;

   
    -- C.6 Control del tope maximo. Excepcion definida
    --      por el usuario: si se supera el limite, se guarda el
    --      monto original en el mensaje de error y se reemplaza
    --      el total por el monto limite.

    BEGIN
      IF v_det.monto_total > v_monto_limite THEN
        RAISE ex_tope_superado;
      END IF;
    EXCEPTION
      WHEN ex_tope_superado THEN
        INSERT INTO errores_proceso (error_id, mensaje_error_oracle, mensaje_error_usr)
        VALUES (sq_error.NEXTVAL,
                'TOPE_SUPERADO',
                'Se reemplazó el monto total de las asignaciones calculadas de ' ||
                v_det.monto_total || ' por el monto límite de ' || v_monto_limite ||
                ' para el run Nro. ' || prof.numrun_prof);
        v_det.monto_total := v_monto_limite;
    END;

 
    -- C.7 Completar el registro e insertar en DETALLE_ASIGNACION_MES
    
    v_det.run_prof      := TO_CHAR(prof.numrun_prof);
    v_det.nombre_prof   := prof.appaterno || ' ' || prof.nombre;
    v_det.profesion     := prof.nombre_profesion;
    v_det.nro_asesorias := v_nro_asesorias;
    v_det.monto_honorar := v_monto_honorar;

    INSERT INTO detalle_asignacion_mes (
      mes_proceso, anno_proceso, run_profesional, nombre_profesional, profesion,
      nro_asesorias, monto_honorarios, monto_movil_extra, monto_asig_tipocont,
      monto_asig_profesion, monto_total_asignaciones)
    VALUES (
      v_mes_proceso, v_anno_proceso, v_det.run_prof, v_det.nombre_prof, v_det.profesion,
      v_det.nro_asesorias, v_det.monto_honorar, v_det.monto_movil, v_det.monto_tipocont,
      v_det.monto_asigprof, v_det.monto_total);

    -- C.8 Acumular en la coleccion de resumen por profesion. 
    
    v_prof_actual := v_det.profesion;

    IF NOT v_resumen.EXISTS(v_prof_actual) THEN
      DECLARE
        v_nuevo r_resumen;  -- los campos numericos nacen en 0
      BEGIN
        v_nuevo.profesion := v_prof_actual;
        v_resumen(v_prof_actual) := v_nuevo;
      END;
    END IF;

    v_resumen(v_prof_actual).total_asesorias  := v_resumen(v_prof_actual).total_asesorias  + v_det.nro_asesorias;
    v_resumen(v_prof_actual).tot_honorarios   := v_resumen(v_prof_actual).tot_honorarios   + v_det.monto_honorar;
    v_resumen(v_prof_actual).tot_movil        := v_resumen(v_prof_actual).tot_movil        + v_det.monto_movil;
    v_resumen(v_prof_actual).tot_tipocont     := v_resumen(v_prof_actual).tot_tipocont     + v_det.monto_tipocont;
    v_resumen(v_prof_actual).tot_asigprof     := v_resumen(v_prof_actual).tot_asigprof     + v_det.monto_asigprof;
    v_resumen(v_prof_actual).tot_asignaciones := v_resumen(v_prof_actual).tot_asignaciones + v_det.monto_total;

  END LOOP;


  
  v_clave := v_resumen.FIRST;
  WHILE v_clave IS NOT NULL LOOP
    INSERT INTO resumen_mes_profesion (
      anno_mes_proceso, profesion, total_asesorias, monto_total_honorarios,
      monto_total_movil_extra, monto_total_asig_tipocont, monto_total_asig_prof,
      monto_total_asignaciones)
    VALUES (
      v_anno_proceso * 100 + v_mes_proceso,
      v_resumen(v_clave).profesion,
      v_resumen(v_clave).total_asesorias,
      v_resumen(v_clave).tot_honorarios,
      v_resumen(v_clave).tot_movil,
      v_resumen(v_clave).tot_tipocont,
      v_resumen(v_clave).tot_asigprof,
      v_resumen(v_clave).tot_asignaciones);

    v_clave := v_resumen.NEXT(v_clave);
  END LOOP;


  -- Paso E: confirmar la transaccion solo si todo el proceso termino sin errores no controlados.
  

  DBMS_OUTPUT.PUT_LINE('Proceso de asignaciones finalizado correctamente para el periodo ' || :p_periodo);

EXCEPTION
  
  -- Manejo de cualquier error no controlado en los pasos anteriores,
  -- se revierte todo con el rollback y se informa por consola.
  
  WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('Error inesperado en el proceso: ' || SQLCODE || ' - ' || SQLERRM);
END;
/


-- validaciones

SELECT * FROM detalle_asignacion_mes ORDER BY profesion, nombre_profesional;
SELECT * FROM resumen_mes_profesion ORDER BY profesion;
SELECT * FROM errores_proceso ORDER BY error_id;







