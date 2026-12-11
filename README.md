# Mercado Aliso: proyecto final de Servicios Cloud

Prototipo de un comercio minorista que registra pedidos, procesa pagos simulados y genera reportes de ventas con Spark. Todo corre en dos VM de VirtualBox con simuladores de servicios cloud (LocalStack).

## Estructura

| Carpeta | Contenido | Parte |
|---|---|---|
| `infra/` | Creación de las VM y validación del laboratorio | 1 |
| `api/` | API Flask de pedidos | 2 |
| `worker/` | Consumidor de la cola y pasarela simulada | 3 |
| `k8s/` | Manifiestos de Kubernetes y pruebas de cuotas | 4 |
| `dataset/`, `spark/` | Datos de prueba y trabajos de Spark | 5 |
| `monitoreo/`, `pruebas/` | Prometheus, Grafana y pruebas de carga | 6 |
| `evidencias/` | Salidas guardadas de cada validación | todos |

## Laboratorio

| VM | vCPU | RAM | Disco | Redes |
|---|---|---|---|---|
| `aliso-app` | 2 | 4 GiB | 40 GB | NAT, host-only `192.168.56.10`, interna `10.70.20.10` |
| `aliso-datos` | 4 | 6 GiB | 60 GB | NAT, interna `10.70.20.20` |

Windows solo ve `aliso-app`. A `aliso-datos` se llega pasando por `aliso-app`, por la red interna `aliso-interna`.

### Crear las VM en otra PC

1. Instala VirtualBox 7.2. Si lo instalas fuera de `C:\Program Files`, la carpeta de destino solo debe permitir escritura a Administradores y SYSTEM; si no, el instalador falla con `VERR_INVALID_NAME`.
2. Descarga `noble-server-cloudimg-amd64.ova` y `SHA256SUMS` de `https://cloud-images.ubuntu.com/noble/current/` y comprueba el hash.
3. Instala pycdlib: `python -m pip install --target D:\VMs\tools\py pycdlib`.
4. Ejecuta `.\infra\crear-vms.ps1`. Revisa los parámetros al inicio del script si tus rutas son otras.

cloud-init crea el usuario `aliso` con la clave `D:\VMs\ssh\aliso_ed25519`, fija las IP e instala Docker. En `aliso-app` instala también kubectl y Minikube.

### Conectarse

```powershell
ssh -i D:\VMs\ssh\aliso_ed25519 aliso@192.168.56.10
```

```powershell
ssh -i D:\VMs\ssh\aliso_ed25519 -o "ProxyCommand=ssh -i D:\VMs\ssh\aliso_ed25519 -W %h:%p aliso@192.168.56.10" aliso@10.70.20.20
```

### Validar la Fase 0

```powershell
.\infra\validar-fase0.ps1
```

Comprueba la red, el aislamiento de `aliso-datos`, los recursos de cada VM, el dataset de prueba y la cuota de red en Minikube con Calico. La salida queda en `evidencias/fase0/validacion.txt`.

## Fase 1: flujo de pedido en Docker

```powershell
.\infra\sincronizar.ps1
```

```powershell
ssh -F D:\VMs\ssh\config aliso-datos "cd ~/Proyecto-Cloud && docker compose -f infra/aliso-datos/compose.yaml up -d --wait"
```

```powershell
ssh -F D:\VMs\ssh\config aliso-app "cd ~/Proyecto-Cloud && docker compose -f infra/aliso-app/compose.yaml up -d --build"
```

La API queda en `http://192.168.56.10:5000`. Para probar a mano:

```powershell
Invoke-RestMethod -Method Post -Uri http://192.168.56.10:5000/pedidos -ContentType "application/json" -Body '{"categoria":"hogar","monto":40}'
```

`.\pruebas\fase1\validar-fase1.ps1` comprueba los hitos de la fase (validación, prueba común, caché, Redis caído, mensajes repetidos, DLQ y Circuit Breaker). Por defecto prueba el despliegue en Kubernetes y guarda `evidencias/fase1/validacion-k8s.txt`; contra el Compose de esta fase: `-Api http://192.168.56.10:5000 -Archivo validacion.txt`.

`D:\VMs\ssh\config` define los hosts `aliso-app` y `aliso-datos` (este último con `ProxyJump aliso-app`), con la clave del laboratorio.

## Fase 2: Kubernetes

En `aliso-app`, `k8s/desplegar.sh` baja el Compose de la Fase 1, arranca Minikube con Calico, activa los addons `ingress` y `metrics-server`, carga las imágenes y aplica `k8s/*.yaml`. También crea el servicio `aliso-ingress` (socat), que publica el Ingress en el puerto 80 de la VM.

```powershell
ssh -F D:\VMs\ssh\config aliso-app "cd ~/Proyecto-Cloud && bash k8s/desplegar.sh"
```

La API queda en `http://192.168.56.10/pedidos`, entrando por NGINX. Desde aquí la Fase 1 (puerto 5000) ya no corre.

| Manifiesto | Contenido |
|---|---|
| `k8s/00-base.yaml` | Namespace `aliso`, ResourceQuota, ConfigMap y Secret |
| `k8s/api.yaml` | Deployment (2 réplicas), Service y HPA de 2 a 4 réplicas al 60 % de CPU |
| `k8s/worker.yaml` | Worker y pasarela con su Service |
| `k8s/ingress.yaml` | Ingress NGINX hacia la API |

Cada pod declara requests y limits de CPU, memoria y `ephemeral-storage`, y anotaciones de ancho de banda que Calico aplica con `tc`.

`.\pruebas\fase2\validar-fase2.ps1` guarda la evidencia en `evidencias/fase2/validacion.txt`.

## Fase 3: analítica con Spark

Todo corre en `aliso-datos` con `infra/aliso-datos/compose.yaml`: CloudServer (objetos, API S3), Spark Master y 2 Workers. El exportador y el driver de Spark son tareas del perfil `tareas` y corren solo a pedido. Comparten la carpeta `~/datos-spark` de la VM, montada como `/datos`.

```powershell
ssh -F D:\VMs\ssh\config aliso-datos "cd ~/Proyecto-Cloud && docker compose -f infra/aliso-datos/compose.yaml up -d --wait"
```

| Archivo | Qué hace |
|---|---|
| `spark/exportador/exportar.py` | Lee la tabla `pedidos` de DynamoDB, sube el CSV a `s3://aliso-reportes/pedidos/pedidos.csv` en CloudServer y lo recupera en `/datos/pedidos.csv` |
| `spark/exportador/generar_lote.py` | Genera el lote sintético de 10 000 filas (semilla fija) |
| `spark/reporte.py` | Reporte por categoría: pedidos, ventas y total. Usa 4 particiones en caché y guarda la evidencia de la UI en `/datos/evidencia/` |

`pruebas/fase3/remoto.sh` agrupa las acciones; por ejemplo, `bash pruebas/fase3/remoto.sh exportar` o `reporte pedidos.csv`.

### Capturas de la UI de Spark

La UI del Master está en el puerto 8080 y la del trabajo en el 4040, solo en la red interna. Abre un túnel desde Windows:

```powershell
ssh -F D:\VMs\ssh\config -N -L 8080:10.70.20.20:8080 -L 4040:10.70.20.20:4040 aliso-app
```

En otra terminal, lanza el reporte con una pausa en segundos para que la UI del trabajo siga abierta:

```powershell
ssh -F D:\VMs\ssh\config aliso-datos "cd ~/Proyecto-Cloud && docker compose -f infra/aliso-datos/compose.yaml run --rm --service-ports spark-driver /trabajos/reporte.py /datos/lote_10000.csv 300"
```

Luego abre `http://localhost:4040`. Executors muestra los 2 ejecutores, Storage la caché, y Jobs/SQL el DAG y el plan físico. El Master con sus 2 Workers está en `http://localhost:8080`.

`.\pruebas\fase3\validar-fase3.ps1` guarda la evidencia en `evidencias/fase3/`: `validacion.txt`, los JSON de la UI y los reportes.

## Fase 4: observabilidad y resiliencia

Prometheus y Grafana corren en `aliso-datos`. Node Exporter corre en las dos VM y `monitoreo/node-exporter.yaml` lo define una sola vez. Las métricas HTTP de la API salen del controlador NGINX: cuenta las solicitudes por código y su latencia, sumando todas las réplicas, y no pierde la cuenta cuando una réplica cae. `k8s/desplegar.sh` activa esas métricas y las publica en `10.70.20.10:10254`.

| Archivo | Contenido |
|---|---|
| `monitoreo/prometheus.yml` | Objetivos: Node Exporter de las 2 VM, NGINX, kube-state-metrics y el propio Prometheus (cada 5 s) |
| `monitoreo/grafana/tableros/aliso.json` | Tablero exportado: latencia p95, % de solicitudes exitosas, solicitudes por código, disponibilidad, CPU y RAM por VM, réplicas de la API |
| `monitoreo/grafana/provisioning/` | Fuente de datos y carga automática del tablero |
| `k8s/monitoreo.yaml` | NodePort 30254 hacia las métricas de NGINX |
| `k8s/estado.yaml` | kube-state-metrics (réplicas y HPA), NodePort 30255, reenviado a `10.70.20.10:30255` |
| `pruebas/fase4/carga.py` | Generador de carga desde Windows, solo con la biblioteca estándar |

Una solicitud cuenta como exitosa si la respuesta no es 5xx. En `carga.py`, además, tiene que llegar en menos de 5 s. El tablero usa ventanas de 30 s.

`.\infra\sincronizar.ps1` recrea Prometheus y Grafana al final, porque montan archivos de la copia que reemplaza.

### Ver el tablero

```powershell
ssh -F D:\VMs\ssh\config -N -L 3000:10.70.20.20:3000 -L 9090:10.70.20.20:9090 aliso-app
```

Abre `http://localhost:3000`. El tablero "Mercado Aliso" es la página de inicio y se ve sin clave; para editarlo, entra con admin/admin. Prometheus queda en `http://localhost:9090`.

### Demo de caída y escalado

En una terminal, genera carga. Con 16 hilos el HPA sube de 2 réplicas; con 2 hilos no sube:

```powershell
python pruebas\fase4\carga.py 150 16
```

En otra terminal, borra una réplica y mide cuánto tarda en volver:

```powershell
ssh -F D:\VMs\ssh\config aliso-app "bash ~/Proyecto-Cloud/pruebas/fase4/remoto.sh reponer"
```

El HPA baja a 2 réplicas unos 60 s después de retirar la carga, por `stabilizationWindowSeconds` en `k8s/api.yaml`.

`.\pruebas\fase4\validar-fase4.ps1` hace todo esto solo, en unos 10 min. Guarda la evidencia en `evidencias/fase4/`.

## Fase 5: centro de datos y costos

La hoja de costos y el diagrama físico se entregan con el informe, fuera de este repositorio:

- `costos-datacenter.xlsx`: dimensionamiento del centro de datos propio (servidores, disco, red, rack, UPS, aires, generador) y comparación con AWS `sa-east-1` a 36 meses. Cada cálculo es una fórmula. Las hojas `Fuentes` (precios con URL y fecha) y `Supuestos` (celdas azules editables; las amarillas son supuestos sin precio público) alimentan al resto. `Mediciones` toma los resultados de las Fases 2 a 4.
- `diagrama-fisico.png`: plano de la sala, esquema eléctrico, red física y elevación del rack.

Con los supuestos actuales: 4 servidores en N+1, 2 UPS de 6 kVA, 2 aires de 36 000 BTU y un rack al 48 %. A 36 meses el sitio propio cuesta unos S/ 720 000 y la nube unos S/ 207 000 (S/ 260 000 sin reservas). El sitio propio no recupera su inversión dentro del horizonte.

## Fase 6: cierre

- El informe de 5 secciones y las 10 diapositivas se entregan aparte, fuera de este repositorio.
- `evidencias/capturas/`: capturas de Spark y Grafana.
- `.\pruebas\fase6\validar-fase6.ps1` (unos 10 min): caída de réplica con carga alta (con `preStop`), caída abrupta, caída de un Worker de Spark y de un proceso de CloudServer. Guarda `evidencias/fase6/validacion.txt`.
