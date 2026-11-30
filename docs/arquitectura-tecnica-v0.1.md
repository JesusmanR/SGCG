# Arquitectura técnica — Control de gastos

**Versión:** 0.1  
**Estado:** propuesta para revisión  
**Fecha:** 5 de noviembre de 2026  
**Relacionada con:** [Especificación funcional v0.3](especificacion-funcional-v0.2.md)

## 1. Decisiones principales

| Área | Propuesta | Motivo |
|---|---|---|
| Aplicación | Flutter y Dart | Permite comenzar en Windows y compartir buena parte del código con Android, iOS y web. Cada plataforma requerirá adaptar y validar sus pantallas. |
| Persistencia Windows | SQLite local mediante Drift | Los datos son estructurados y relacionales; Drift añade consultas tipadas, flujos reactivos y migraciones de esquema. |
| Organización | Vistas + ViewModels + repositorios + servicios | Separa la interfaz de las reglas y del almacenamiento, permitiendo cambiar la base local o incorporar una API sin rehacer pantallas. |
| OCR | Tesseract en Windows, ML Kit local en Android y parser de campos/partidas en Dart | Usa el motor adecuado para cada plataforma y procesa comprobantes localmente. |
| Importación Android | Destino de Android Sharesheet para imágenes, PDF y ZIP | Permite recibir archivos elegidos desde WhatsApp y otras apps sin leer sus conversaciones. |
| Cámara Android | Captura puntual integrada al flujo de adjuntar | Se abre desde el formulario; Android gestiona el permiso de cámara si el dispositivo lo requiere. |
| Archivos adjuntos | Archivos locales con metadatos en SQLite | Evita guardar imágenes y PDF grandes como datos binarios dentro de la base. |
| Instalación | Instalador de Windows por usuario | Reduce la necesidad de permisos de administrador y mantiene los datos en el perfil de Windows. |

Flutter documenta SQLite local como alternativa para datos relacionales que no necesitan sincronización inicial y Drift como opción multiplataforma. Su guía recomienda separar la UI de los datos y usar ViewModels, repositorios y servicios. [Persistencia y bases de datos](https://docs.flutter.dev/data-and-backend/persistence/choose-a-database), [arquitectura de Flutter](https://docs.flutter.dev/app-architecture/guide), [plataformas compatibles](https://docs.flutter.dev/reference/supported-platforms).

## 2. Vista general

```mermaid
flowchart LR
    U[Persona usuaria] --> UI[Aplicación Flutter]
    UI --> VM[ViewModels y reglas de pantalla]
    VM --> R[Repositorios]
    R --> DB[(SQLite local / Drift)]
    R --> FS[(Adjuntos y copias locales)]
    R --> EX[Exportación PDF / CSV / XLSX]
    CAM[Foto, archivo o compartir desde otra app] --> IMPORT[Importación local y validación ZIP]
    IMPORT --> OCR[Motor OCR local por plataforma]
    OCR -->|Texto y geometría| PARSER[Parser local de campos y partidas]
    PARSER -->|Borrador de un gasto con detalle| UI
    UI -->|Confirmación| R
```

Las operaciones habituales y el OCR no dependen de internet. La conexión se usará para futuras funciones sincronizadas, si se aprueban.

## 3. Estructura de la aplicación

La aplicación se organizará por funciones para que cada área sea fácil de ampliar:

```text
lib/
  app/             inicio, rutas, tema, manejo de sesión
  core/            formato COP, fechas, errores, validaciones compartidas
  features/
    auth/          perfiles e inicio/cierre de sesión local
    dashboard/     resumen y gráficos
    expenses/      listado, detalle, formulario y papelera
    categories/    categorías y métodos de pago
    reports/       filtros e informes
    attachments/   selección, almacenamiento y visualización
    backup/        copia y restauración
    settings/      preferencias y perfil
  data/
    database/      SQLite/Drift y migraciones
    repositories/  acceso local y reglas de persistencia
    services/      sistema de archivos y clientes de servicios externos
```

Cada función tendrá una vista para presentar datos y un ViewModel para gestionar estado y acciones. Los repositorios serán la fuente de verdad de los datos. Los servicios encapsularán SQLite, archivos, OCR y funcionalidades del sistema operativo. Se añadirá una capa de casos de uso solo cuando una regla compleja necesite reutilizarse.

## 4. Componentes y responsabilidades

### Estado implementado

La primera compilación funcional usa tablas `profiles`, `expense_categories`, `expenses`, `incomes` y `expense_attachments`, con `profile_id` como separación de datos. El modelo con libros (`ledgers` y `ledger_members`) sigue siendo el diseño objetivo si se confirma que habrá libros compartidos; antes de habilitar esa modalidad habrá que añadir la relación y migrar los registros existentes.

La interfaz en desarrollo ya incluye perfiles con clave local, categorías, ingresos y gastos, adjuntos locales, saldo acumulado, papelera y exportación PDF/CSV/XLSX. El OCR de Windows usa Tesseract; Android extrae texto embebido de PDFs digitales y usa ML Kit incluido en el APK para imágenes y PDFs escaneados. El parser local propone comercio, fecha, total y partidas legibles; la interpretación de facturas requiere validarse con comprobantes reales variados. `pdfx` rasteriza páginas cuando hace falta OCR. Android recibe archivos compartidos y procesa ZIP con límites de tamaño. Los respaldos incluyen adjuntos; todavía no están cifrados. El instalador de Windows se genera con Inno Setup.

### Aplicación Windows

- Presenta todas las pantallas y gestiona navegación y sesión activa.
- Valida campos y muestra errores comprensibles.
- Ejecuta cálculos de totales e informes localmente.
- Persiste gastos, categorías y perfiles mediante repositorios.
- Exporta informes en el equipo.
- Procesa el comprobante localmente; los campos reconocidos son sugerencias que la persona debe revisar.

### Base de datos local

Tablas iniciales propuestas:

| Tabla | Contenido principal |
|---|---|
| `profiles` | Identificador, nombre visible, estado, fecha de creación y referencia al verificador de clave. |
| `ledgers` | Libro de gastos. Inicialmente, un libro privado por perfil. |
| `ledger_members` | Relación entre perfil y libro; permite evolucionar a libros compartidos. |
| `categories` | Nombre, color/ícono, orden, estado activo/archivado y libro propietario. |
| `payment_methods` | Nombre, orden y estado activo/archivado. |
| `expenses` | Importe total del comprobante, fecha, nombre, categoría, método, comercio, nota, libro, creador, modificador y campos de papelera. |
| `expense_items` | Artículos/servicios del comprobante: descripción, cantidad, valor unitario, impuestos/descuento por línea y total de línea. Cada fila pertenece a un gasto. |
| `incomes` | Importe, fecha, nombre, origen, nota, perfil y campos de papelera. |
| `attachments` | Tipo, ruta local relativa, tamaño, huella del archivo y gasto asociado. |
| `schema_info` | Versión de esquema para migraciones y restauración compatible. |

Los importes se guardarán como entero en unidades menores de COP para evitar errores de punto flotante; la interfaz presentará COP de forma local y normalmente sin decimales. Cada fila tendrá un UUID estable. Las fechas de gasto serán fechas de calendario; los sellos técnicos de creación y actualización se almacenarán en UTC y se presentarán en America/Bogota.

La papelera se modelará con `deleted_at` y `deleted_by`. Los informes excluirán los gastos en papelera. La eliminación definitiva será una operación explícita y separada.

### Archivos y respaldos

- Los adjuntos se guardarán en carpetas de datos de la aplicación, no dentro de la base de datos.
- Las rutas guardadas serán relativas a la carpeta de datos para facilitar mover y restaurar el conjunto.
- La aplicación comprobará que un adjunto exista antes de abrirlo y mostrará un error recuperable si falta.
- Una copia incluirá la base de datos, perfiles, categorías, adjuntos y un manifiesto con versión y fecha.
- La restauración validará la copia y creará una copia de seguridad de los datos actuales antes de sustituirlos.
- La copia podrá protegerse con una contraseña. Este mecanismo se debe definir junto con la política de cifrado local.

### Inicio de sesión local

- La sesión activa se conservará solo durante la ejecución; el usuario podrá cerrar sesión y cambiar de perfil.
- Se guardará un verificador de contraseña derivado con una biblioteca criptográfica mantenida, nunca la contraseña en texto plano.
- Los campos `created_by` y `updated_by` se asignarán desde la sesión, no desde valores ingresados en el formulario.
- El aislamiento de registros en repositorios se aplicará siempre por `ledger_id` activo.
- El inicio local identifica perfiles dentro de la aplicación; no equivale a una cuenta en línea ni protege frente a otra persona con acceso directo a los archivos del mismo Windows. La decisión de cifrar la base y los adjuntos en reposo debe cerrarse antes de implementar el login.

## 5. OCR, partidas e importación local

1. Windows ejecuta Tesseract 5 con el modelo español. Android ejecuta ML Kit Text Recognition para escritura latina con el modelo incluido en la app, de modo que el reconocimiento no depende de una descarga inicial.
2. `pdfx` rasteriza cada página del PDF en imágenes temporales. Las fotos y las páginas se pasan al motor local; los temporales se eliminan al completar o cancelar.
3. Los motores OCR devuelven texto y posiciones. Un parser Dart compartido organiza campos generales y posibles renglones de artículos, cantidades, importes, impuestos y descuentos.
4. Se crea un borrador único por factura. Los artículos se guardan en `expense_items`; el importe total del gasto se cuenta una vez. Las partidas sirven para mostrar detalle y contrastar importes.
5. Los campos de baja confianza quedan marcados para revisión. Ningún gasto ni línea reconocida se confirma sin acción de la persona.
6. Android recibe `ACTION_SEND`/`ACTION_SEND_MULTIPLE` mediante destinos explícitos del sistema. La app lee los URI compartidos con permiso temporal y copia el archivo a su espacio privado para procesarlo.
7. Los ZIP se extraen en un directorio temporal privado con límites de tamaño, cantidad y tipos permitidos. Se rechaza extracción que escape el directorio, archivos anidados/protegidos y contenido que exceda los límites.
8. La cámara solo se inicializa después de que la persona elige “Tomar foto”. El permiso se solicita entonces; si se deniega, se conserva la importación mediante selector de fotos/archivos.

No se transmiten documentos. El reconocimiento de texto por sí solo no entiende la estructura contable: el parser de recibos debe validarse con un conjunto representativo de comprobantes colombianos y permitir corrección antes de guardar. Los avisos de licencia de cada motor y biblioteca deben acompañar sus paquetes.

## 6. Modelo de acceso flexible

La especificación funcional v0.2 establece provisionalmente que cada perfil verá sus propios gastos. Como todavía falta confirmar si se desea una lista compartida, los gastos se asociarán a un `ledger_id` y los perfiles a uno o más libros mediante `ledger_members`.

- **Supuesto inicial:** cada perfil tiene su propio libro privado.
- **Si se elige un libro común:** los perfiles se vinculan al mismo libro y cada gasto conserva quién lo creó o modificó.
- Esta decisión cambia reglas de acceso y pantallas, pero no requiere cambiar la estructura principal de gastos.

## 7. Evolución a móvil y web

- Android e iOS podrán reutilizar la mayor parte de UI, reglas y modelos.
- El almacenamiento se abstraerá detrás de repositorios. En móvil podrá seguir siendo local inicialmente.
- La web podría usar persistencia local del navegador para la fase de prueba, pero la versión multi-dispositivo deberá usar una API y una base de datos central, con autenticación y sincronización explícitas.
- Cada registro tendrá UUID, fecha de actualización y versión de esquema desde la primera versión.
- La sincronización y resolución de conflictos no se implementarán hasta definir cómo se vinculan los perfiles locales con cuentas en línea y cómo se comparten libros.

## 8. Orden de implementación sugerido

1. Confirmar modelo de perfiles y cifrado local.
2. Crear base Flutter para Windows, navegación y tema visual. **Completado.**
3. Implementar perfiles locales, sesión y migración inicial de SQLite. **Completado para esquema inicial.**
4. Implementar categorías, ingresos, gastos, lista y papelera. **Completado para flujo básico.**
5. Implementar resumen mensual e informes filtrables. **Completado para primera entrega.**
6. Implementar exportación PDF, CSV y XLSX. **Completado para primera entrega.**
7. Implementar adjuntos, copias de seguridad y restauración.
8. OCR local, captura de cámara, recepción compartida y extracción ZIP inicial implementados; queda pendiente validar/ampliar la extracción con comprobantes colombianos variados.
9. Preparar y verificar instalador por usuario para Windows.

La selección concreta de paquetes de gráficos, XLSX, PDF, cifrado e instalador se hará justo antes de programar cada componente, comprobando mantenimiento y compatibilidad con la versión estable disponible en ese momento.

## 9. Decisiones pendientes

1. **Datos por perfil o compartidos:** sigue pendiente la respuesta. Hasta entonces se usa como supuesto un libro privado por perfil, con soporte de modelo para compartir posteriormente.
2. **Cifrado local:** decidir si se cifran base y adjuntos con una clave protegida por Windows, y cómo afectará a la recuperación de clave y a copias de seguridad.
3. **Validación OCR:** reunir comprobantes colombianos de distintas tiendas, formatos y calidades de imagen; medir por separado el reconocimiento de texto y la extracción de campos/partidas antes de distribuir la función.
4. **Nombre y estilo visual:** pendiente.

