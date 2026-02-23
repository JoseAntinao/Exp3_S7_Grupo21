/* Función almacenada independiente para obtener el nombre de la especialidad. */
CREATE OR REPLACE FUNCTION fn_nombre_especialidad(p_esp_id NUMBER) 
RETURN VARCHAR2 IS
    v_nombre VARCHAR2(25);
BEGIN
    SELECT nombre 
    INTO v_nombre 
    FROM ESPECIALIDAD 
    WHERE esp_id = p_esp_id;

    RETURN v_nombre;
EXCEPTION
    WHEN NO_DATA_FOUND THEN
        RETURN 'No definida';
    WHEN OTHERS THEN
        RETURN 'Error';
END;
/





/* Especificación del Package. */
CREATE OR REPLACE PACKAGE PKG_CLINICA_MAXSALUD IS
    -- VARRAY para almacenar las multas diarias 
    TYPE t_multas IS VARRAY(7) OF NUMBER;
    v_multas_diarias t_multas := t_multas(1200, 1300, 1700, 1900, 1100, 2000, 2300);

    -- Variables públicas
    v_monto_multa NUMBER;
    v_monto_descto NUMBER;

    -- Función pública para el descuento de 3ra edad
    FUNCTION fn_descto_3ra_edad(p_edad NUMBER) RETURN NUMBER;

    -- Procedimiento principal 
    PROCEDURE pr_generar_informe_morosidad(
        p_total_procesados OUT NUMBER,
        p_estado OUT VARCHAR2
    );
END PKG_CLINICA_MAXSALUD;
/

/* Cuerpo del Package con la lógica de negocio y captura de errores. */
CREATE OR REPLACE PACKAGE BODY PKG_CLINICA_MAXSALUD IS

    -- Implementación de la función de descuento
    FUNCTION fn_descto_3ra_edad(p_edad NUMBER) RETURN NUMBER IS
        v_porc NUMBER := 0;
    BEGIN
        IF p_edad > 70 THEN
            SELECT porcentaje_descto / 100 
            INTO v_porc 
            FROM PORC_DESCTO_3RA_EDAD 
            WHERE p_edad BETWEEN anno_ini AND anno_ter;
        END IF;
        RETURN v_porc;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN RETURN 0;
    END fn_descto_3ra_edad;

    -- Subprograma modular para la inserción 
    PROCEDURE pr_insertar_moroso(
        p_run NUMBER, p_dv VARCHAR2, p_nombre VARCHAR2, p_ate NUMBER, 
        p_venc DATE, p_pago DATE, p_dias NUMBER, p_espec VARCHAR2, 
        p_costo NUMBER, p_multa NUMBER, p_obs VARCHAR2
    ) IS
    BEGIN
        INSERT INTO PAGO_MOROSO (
            pac_run, pac_dv_run, pac_nombre, ate_id, fecha_venc_pago, fecha_pago,
            dias_morosidad, especialidad_atencion, costo_atencion, monto_multa, observacion
        ) VALUES (
            p_run, p_dv, p_nombre, p_ate, p_venc, p_pago,
            p_dias, p_espec, p_costo, p_multa, p_obs
        );
    END pr_insertar_moroso;

    -- Implementación del procedimiento principal
    PROCEDURE pr_generar_informe_morosidad(
        p_total_procesados OUT NUMBER,
        p_estado OUT VARCHAR2
    ) IS
        --  Un solo cursor usando JOIN
        CURSOR c_morosos IS
            SELECT 
                pa.pac_run, pa.dv_run,
                pa.pnombre || ' ' || pa.apaterno || ' ' || pa.amaterno AS nombre_completo,
                p.ate_id, p.fecha_venc_pago, p.fecha_pago,
                (p.fecha_pago - p.fecha_venc_pago) AS dias_atraso,
                m.esp_id, a.costo,
                TRUNC(MONTHS_BETWEEN(a.fecha_atencion, pa.fecha_nacimiento) / 12) AS edad
            FROM PAGO_ATENCION p
            JOIN ATENCION a ON p.ate_id = a.ate_id
            JOIN PACIENTE pa ON a.pac_run = pa.pac_run
            JOIN MEDICO m ON a.med_run = m.med_run
            WHERE EXTRACT(YEAR FROM p.fecha_pago) = EXTRACT(YEAR FROM SYSDATE) - 1
              AND p.fecha_pago > p.fecha_venc_pago
            ORDER BY p.fecha_venc_pago ASC, pa.apaterno ASC;

        v_m_diaria NUMBER;
        v_espec_nom VARCHAR2(25);
        v_obs VARCHAR2(100);
        v_err_msg VARCHAR2(500);
        v_corr NUMBER;
    BEGIN
        p_total_procesados := 0;

        -- Limpiar tabla temporal al inicio 
        EXECUTE IMMEDIATE 'TRUNCATE TABLE PAGO_MOROSO';

        FOR r IN c_morosos LOOP
            -- Llama a la función externa
            v_espec_nom := fn_nombre_especialidad(r.esp_id);

            -- Control Condicional para el VARRAY 
            IF v_espec_nom = 'Medicina General' THEN v_m_diaria := v_multas_diarias(1);
            ELSIF v_espec_nom = 'Traumatologia' THEN v_m_diaria := v_multas_diarias(2);
            ELSIF v_espec_nom IN ('Neurologia', 'Pediatria') THEN v_m_diaria := v_multas_diarias(3);
            ELSIF v_espec_nom = 'Oftalmologia' THEN v_m_diaria := v_multas_diarias(4);
            ELSIF v_espec_nom = 'Geriatria' THEN v_m_diaria := v_multas_diarias(5);
            ELSIF v_espec_nom IN ('Ginecologia', 'Gastroenterologia') THEN v_m_diaria := v_multas_diarias(6);
            ELSIF v_espec_nom = 'Dermatologia' THEN v_m_diaria := v_multas_diarias(7);
            ELSE v_m_diaria := 0;
            END IF;

            -- Operaciones con variables públicas
            v_monto_multa := v_m_diaria * r.dias_atraso;
            v_monto_descto := v_monto_multa * fn_descto_3ra_edad(r.edad);
            v_monto_multa := v_monto_multa - v_monto_descto;

            IF v_monto_descto > 0 THEN v_obs := 'Se aplicó descuento 3ra edad.';
            ELSE v_obs := 'Sin descuento.';
            END IF;

            -- Llamado al subprograma de inserción
            pr_insertar_moroso(
                r.pac_run, r.dv_run, r.nombre_completo, r.ate_id, r.fecha_venc_pago,
                r.fecha_pago, r.dias_atraso, v_espec_nom, r.costo, v_monto_multa, v_obs
            );
            
            p_total_procesados := p_total_procesados + 1;
        END LOOP;
        
        COMMIT;
        p_estado := 'PROCESO EXITOSO';
        
    EXCEPTION
        -- Captura de errores para evitar caídas abruptas 
        WHEN OTHERS THEN
            ROLLBACK;
            p_estado := 'ERROR EN EL PROCESO';
            v_err_msg := SUBSTR(SQLERRM, 1, 500);
            SELECT NVL(MAX(nro_correlativo), 0) + 1 INTO v_corr FROM ERRORES_PROCESO;
            INSERT INTO ERRORES_PROCESO (nro_correlativo, subprograma_error, descripcion_error) 
            VALUES (v_corr, 'PKG_CLINICA_MAXSALUD.pr_generar_informe_morosidad', v_err_msg);
            COMMIT;
    END pr_generar_informe_morosidad;

END PKG_CLINICA_MAXSALUD;
/

/* DOCUMENTACIÓN: Trigger que audita pagos, impidiendo que se registren fechas futuras. */
CREATE OR REPLACE TRIGGER TRG_AUDITA_PAGO_ATENCION
BEFORE INSERT OR UPDATE ON PAGO_ATENCION
FOR EACH ROW
BEGIN
    IF :NEW.fecha_pago > SYSDATE THEN
        RAISE_APPLICATION_ERROR(-20001, 'Error: La fecha de pago no puede ser futura.');
    END IF;
END;
/

SET SERVEROUTPUT ON;

DECLARE
    v_total NUMBER;
    v_estado VARCHAR2(100);
BEGIN
    -- Ejecutamos el package pasandole las variables para que reciba los parámetros OUT
    PKG_CLINICA_MAXSALUD.pr_generar_informe_morosidad(v_total, v_estado);
    
    DBMS_OUTPUT.PUT_LINE('ESTADO: ' || v_estado);
    DBMS_OUTPUT.PUT_LINE('TOTAL REGISTROS: ' || v_total);
END;
/

-- Tabla
SELECT * FROM PAGO_MOROSO ORDER BY fecha_venc_pago ASC;