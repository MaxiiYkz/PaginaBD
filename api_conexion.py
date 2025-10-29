import oracledb
from flask import Flask, request, jsonify, send_from_directory
import datetime

# ==========================================================
# AQUÍ VA LA CONEXIÓN A LA BASE DE DATOS
# ==========================================================
DB_USER = "AINTEGRAED"
DB_PASSWORD = "DuocUc..2025"
DB_HOST = "localhost"
DB_PORT = 1521
DB_SERVICE = "XEPDB1"
dsn = f"{DB_HOST}:{DB_PORT}/{DB_SERVICE}"

# Inicializar el "puente" (servidor web)
# Le decimos que la carpeta actual ('.') contiene los archivos estáticos (el HTML)
app = Flask(__name__, static_folder='.', static_url_path='')

# ----------------------------------------
# FN_TOTAL_FACTURADO (¡IMPORTANTE!)
# Debes agregar esta función a tu PAQUETE en Oracle
# para que el resumen funcione.
#
# FUNCTION FN_TOTAL_FACTURADO(p_anno_mes IN NUMBER, p_id_edificio IN NUMBER) RETURN NUMBER IS
#   v_total NUMBER := 0;
# BEGIN
#   SELECT NVL(SUM(monto_total_gc), 0) INTO v_total
#   FROM GASTO_COMUN
#   WHERE anno_mes_pcgc = p_anno_mes AND id_edif = p_id_edificio;
#   RETURN v_total;
# END FN_TOTAL_FACTURADO;
# ----------------------------------------

# 1. RUTA PARA SERVIR EL HTML
@app.route("/")
def serve_html():
    # Sirve el archivo HTML principal
    return send_from_directory('.', 'aintegraedi_panel.html')

# 2. RUTA PARA EL API DE RESUMEN
@app.route("/api/resumen")
def get_resumen():
    periodo = request.args.get('periodo', type=int)
    edificio = request.args.get('edificio', type=int)

    if not periodo or not edificio:
        return jsonify({"error": "Faltan parámetros"}), 400

    facturado = 0
    pagado = 0
    morosos = 0

    try:
        with oracledb.connect(user=DB_USER, password=DB_PASSWORD, dsn=dsn) as connection:
            with connection.cursor() as cursor:
                facturado = cursor.callfunc("PKG_AINTEGRAEDI.FN_TOTAL_FACTURADO", int, [periodo, edificio])
                pagado = cursor.callfunc("PKG_AINTEGRAEDI.FN_TOTAL_PAGOS", int, [periodo, edificio])
                morosos = cursor.callfunc("PKG_AINTEGRAEDI.FN_TOTAL_MOROSOS", int, [periodo, edificio])

        return jsonify({
            "facturado": facturado,
            "pagado": pagado,
            "morosos": morosos
        })

    except oracledb.Error as e:
        print("Error de Oracle:", e)
        return jsonify({"error": "Error al conectar o consultar la BD"}), 500
    except Exception as e:
        print("Error general:", e)
        return jsonify({"error": "Error interno del servidor"}), 500

# 3. RUTA PARA EL API DE MARCAR MOROSOS
@app.route("/api/marcar_morosos", methods=['POST'])
def post_marcar_morosos():
    data = request.json

    # --- INICIO DE LA CORRECCIÓN ---

    # 1. Obtenemos los valores del diccionario (devuelve None si no existen)
    periodo_val = data.get('periodo')
    edificio_val = data.get('edificio')

    # 2. Verificamos que los parámetros existan
    if not periodo_val or not edificio_val:
        return jsonify({"error": "Faltan parámetros 'periodo' o 'edificio'"}), 400

    # 3. Intentamos convertir los valores a enteros
    try:
        periodo = int(periodo_val)
        edificio = int(edificio_val)
    except (ValueError, TypeError):
        # Esto se ejecuta si 'periodo' o 'edificio' no son números (ej: "hola" o null)
        return jsonify({"error": "Los parámetros 'periodo' y 'edificio' deben ser números enteros válidos"}), 400

    # 4. Ahora 'periodo' y 'edificio' son enteros y podemos usarlos
    try:
        # Usamos 'connection' fuera del 'with' para poder hacer rollback en el except
        connection = oracledb.connect(user=DB_USER, password=DB_PASSWORD, dsn=dsn)
        
        # Desactivamos el autocommit para manejar la transacción manualmente
        connection.autocommit = False 
        
        with connection.cursor() as cursor:
            # 1. Ejecutamos el procedimiento
            cursor.callproc("PKG_AINTEGRAEDI.SP_MARCAR_MOROSOS", [periodo, edificio, datetime.datetime.now()])
            
            # 2. CONFIRMAMOS los cambios en la BD
            connection.commit() 
            
            # 3. Devolvemos la respuesta exitosa
            return jsonify({
                "success": True,
                "message": f"Estados y multas actualizados para periodo {periodo}, edificio {edificio}."
            })

    except oracledb.Error as e:
        print("Error de Oracle:", e)
        if 'connection' in locals():
            connection.rollback()
        return jsonify({"error": "Error al ejecutar el procedimiento"}), 500
    
    except Exception as e:
        print("Error general:", e)
        if 'connection' in locals():
            connection.rollback()
        return jsonify({"error": "Error interno del servidor"}), 500
    
    finally:
        # Nos aseguramos de cerrar la conexión
        if 'connection' in locals():
            connection.close()

# 4. INICIAR EL SERVIDOR
if __name__ == '__main__':
    # Ejecuta el servidor en el puerto 5000
    # Servirá tanto el HTML como la API
    app.run(debug=True, port=5000)

