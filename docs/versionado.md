# Versionado de la aplicación

La versión única del producto vive en `app/pubspec.yaml` con el formato:

```text
MAJOR.MINOR.PATCH+BUILD
```

- **MAJOR:** cambios incompatibles o una nueva etapa principal.
- **MINOR:** una funcionalidad nueva compatible.
- **PATCH:** correcciones y mejoras compatibles.
- **BUILD:** entero que aumenta en cada compilación publicada para Android.

Android toma `versionName` y `versionCode` desde Flutter. Windows toma la versión de archivo desde Flutter, y el instalador Inno Setup recibe la misma versión durante su compilación. No se mantienen números de versión independientes en esos destinos.

Antes de guardar un cambio de la app en Git, aumenta la versión y el build:

```powershell
.\scripts\bump-version.ps1
```

El script incrementa PATCH y BUILD. Para preparar una funcionalidad nueva o una etapa principal:

```powershell
.\scripts\bump-version.ps1 -Bump minor
.\scripts\bump-version.ps1 -Bump major
```

La verificación de GitHub Actions compara la versión con la rama base y falla si cambió `app/` sin incrementar el nombre de versión y el número de build. Esto evita aceptar cambios de app sin versionar.

Las versiones entregadas no se reutilizan: una vez compartido un APK/EXE, cualquier nuevo paquete debe usar un `BUILD` superior.
