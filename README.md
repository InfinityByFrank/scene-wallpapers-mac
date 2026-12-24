# Scene Wallpapers Mac

> Unofficial project, not affiliated with or endorsed by Wallpaper Engine or its authors.

Usa en macOS los wallpapers animados de [Wallpaper Engine](https://store.steampowered.com/app/431960/) que ya tienes en Steam: los de **video** y los de **escena** (`scene.pkg`). Se eligen desde una aplicación de terminal.

Es un proyecto personal y experimental. No tiene relación con Wallpaper Engine ni con sus autores, y **no incluye wallpapers ni archivos del programa**: necesitas tu propia copia comprada.

## Qué hace

- Dibuja las escenas con OpenGL, usando los shaders de tu copia de Wallpaper Engine.
- Personajes animados, partículas, efectos, resplandor, texturas de video, relojes y fechas.
- Se pausa cuando el escritorio está tapado y tiene un modo ahorro.
- Lista con búsqueda, filtros, favoritos, cambio automático y revisión de compatibilidad.

## Requisitos

- macOS con chip Apple. Probado solo en un M4 Pro con macOS 26 y una pantalla.
- Herramientas de Apple: `xcode-select --install`
- Wallpaper Engine descargado con Steam. Es una aplicación de Windows, así que en Mac hace falta Steam dentro de Wine o copiar las carpetas desde una PC.
- `ffmpeg`, solo para videos que no sean mp4, m4v o mov.

## Instalación

1. Compila una vez: `./compilar.command`
2. Crea `steam.txt` junto a los programas, con la ruta de tu carpeta `steamapps`. Dentro deben estar `workshop/content/431960` y `common/wallpaper_engine/assets`.
3. Abre `./fondos.command`

## Uso

En la lista, **Enter** pone el fondo, **m** revisa todos los wallpapers, **x** quita el fondo del escritorio, **o** omite un wallpaper de la lista, **O** omite todos los que no abren y **?** muestra todas las teclas.

También sirve sin la lista:

```bash
./poner-fondo.command 3028090166      # número o enlace de Workshop, carpeta, .pkg o .mp4
./poner-fondo.command quitar
```

## Limitaciones

- No escucha el audio: las barras de música quedan quietas y no hay sonido.
- No abre wallpapers de tipo web ni aplicación.
- Algunos scripts, luces y partículas por eventos no están implementados.
- No todas las escenas se ven idénticas al original.

## Licencia

MIT para el código de este repositorio. Los wallpapers y los archivos de Wallpaper Engine pertenecen a sus autores.
