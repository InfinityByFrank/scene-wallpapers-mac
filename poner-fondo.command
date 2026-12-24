#!/usr/bin/env -S python3 -I
"""Pone un wallpaper de Wallpaper Engine como fondo animado en Mac.

  Doble clic                       pregunta qué wallpaper quieres
  poner-fondo.command RUTA         carpeta del wallpaper, o su .pkg / .mp4
  poner-fondo.command 3028090166   número de Workshop, o el enlace de Steam
  poner-fondo.command quitar       quita el fondo animado
  Opciones: --ahorro (gasta menos)   --probar (revisa sin cambiar el fondo)
            --temporal (con --probar: no guarda la copia extraída)
"""
import json, os, re, shlex, shutil, subprocess, sys, tempfile, time

AQUI = os.path.dirname(os.path.realpath(__file__))


def steam():
    """Carpeta steamapps: la primera línea de steam.txt, o la instalación normal de Steam."""
    try: r = open(AQUI + "/steam.txt", encoding="utf-8").readline().strip()
    except OSError: r = ""
    return os.path.expanduser(r or "~/Library/Application Support/Steam/steamapps").rstrip("/")


STEAM = steam()
WORKSHOP, ASSETS = STEAM + "/workshop/content/431960", STEAM + "/common/wallpaper_engine/assets"
VIDEO_OK, VIDEO = (".mp4", ".m4v", ".mov"), (".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi", ".wmv")


class Problema(Exception): pass


def quitar():
    for p in ("escena", "fondo"):
        subprocess.run(["pkill", "-x", "-U", str(os.getuid()), p])


def localizar(x):
    x = x.strip()
    if not os.path.exists(x):
        m = re.search(r"[?&]id=(\d+)", x) or re.fullmatch(r"(\d{6,})", x)
        if m:
            x = os.path.join(WORKSHOP, m[1])
            if not os.path.isdir(x):
                raise Problema(f"El wallpaper {m[1]} no está en {WORKSHOP}. Revisa la ruta en steam.txt, o si el disco está conectado.")
        else:
            raise Problema(f"No encuentro: {x}")
    x = os.path.realpath(x)
    if os.path.isfile(x):
        if x.lower().endswith(VIDEO): return None, x
        x = os.path.dirname(x)
    return x, None


def video(ruta):
    if ruta.lower().endswith(VIDEO_OK): return ruta
    ff = shutil.which("ffmpeg", path="/opt/homebrew/bin:/usr/local/bin:/usr/bin")
    if not ff: raise Problema("Ese video hay que convertirlo y no está instalado ffmpeg.")
    os.makedirs(AQUI + "/videos", exist_ok=True)
    sal = f"{AQUI}/videos/{os.path.basename(os.path.dirname(ruta))}-{os.path.splitext(os.path.basename(ruta))[0]}.mp4"
    if not os.path.exists(sal):
        print("Convirtiendo el video a mp4…")
        tmp = sal + ".parcial.mp4"
        r = subprocess.run([ff, "-v", "error", "-y", "-i", ruta, "-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p", "-an", tmp])
        if r.returncode: raise Problema("No se pudo convertir el video.")
        os.replace(tmp, sal)
    return sal


def extraer(carpeta, temporal=None):
    pkg = carpeta + "/scene.pkg"
    if not os.path.exists(pkg):
        if os.path.exists(carpeta + "/scene.json"): return carpeta
        raise Problema("No tiene scene.pkg; quizá Steam no terminó de descargarlo.")
    dst = f"{AQUI}/escenas/{os.path.basename(carpeta)}"
    if not os.path.exists(dst + "/scene.json") or os.path.getmtime(dst + "/scene.json") < os.path.getmtime(pkg):
        if temporal: dst = temporal + "/escena"
        print("Extrayendo la escena…")
        tmp = dst + ".parcial"   # solo cuenta como extraída si termina completa
        shutil.rmtree(tmp, ignore_errors=True)
        r = subprocess.run([sys.executable, "-I", AQUI + "/herramientas/pkg.py", pkg, tmp], capture_output=True, text=True)
        if r.returncode == 0:
            shutil.rmtree(dst, ignore_errors=True); os.replace(tmp, dst)
        else: shutil.rmtree(tmp, ignore_errors=True)
        if r.returncode: raise Problema("No se pudo abrir el .pkg: " + r.stderr.strip()[-200:])
    return dst


def probar(dst):
    """Dibuja un cuadro antes de tocar el escritorio."""
    if not os.path.isdir(ASSETS): raise Problema("No encuentro Wallpaper Engine. Revisa la ruta en steam.txt, o si el disco está conectado.")
    with tempfile.TemporaryDirectory() as t:
        try: r = subprocess.run([AQUI + "/escena", dst, ASSETS, "--png", t + "/p", "2"], capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired: raise Problema("La escena tardó demasiado en cargar; no es compatible todavía.")
        if r.returncode or not os.path.exists(t + "/p2.png"):
            m = (r.stderr.strip().splitlines() or ["se cerró al dibujarla"])[0][:300]
            raise Problema(f"Esta escena todavía no es compatible.\nDetalle: {m}")
    return [l for l in r.stdout.splitlines() if l.startswith(("aviso", "tipo no soportado"))]


def poner(entrada, ahorro=False, solo_probar=False, temporal=None):
    if not all(os.path.exists(f"{AQUI}/{x}") for x in ("escena", "fondo")): raise Problema("Falta compilar: ejecuta ./compilar.command una vez.")
    carpeta, vid = localizar(entrada)
    titulo, tipo = os.path.basename(vid or carpeta), "video"
    if carpeta:
        try: p = json.load(open(carpeta + "/project.json", encoding="utf-8-sig"))
        except (OSError, ValueError): raise Problema("Esa carpeta no tiene un project.json válido; no parece un wallpaper completo.")
        titulo, tipo = p.get("title") or titulo, str(p.get("type", "")).lower()
        if tipo == "video": vid = os.path.join(carpeta, p.get("file", ""))
    print(f"Wallpaper: {titulo}  (tipo {tipo or 'desconocido'})")
    faltan = []
    if tipo == "video":
        if not os.path.isfile(vid): raise Problema("Falta el archivo de video.")
        orden = [AQUI + "/fondo", vid if solo_probar else video(vid)]
    elif tipo == "scene":
        dst = extraer(carpeta, temporal)
        print("Comprobando que funcione…")
        faltan = probar(dst)
        orden = [AQUI + "/escena", dst, ASSETS] + (["--fps", "20", "--escala", "0.75"] if ahorro else [])
    else:
        raise Problema(f"El tipo «{tipo or 'desconocido'}» todavía no es compatible. Funcionan los de tipo video y scene.")
    if faltan:
        print("Funciona, pero puede verse incompleto:")
        for l in faltan[:30]: print("  -", l)
    if solo_probar: print("Prueba correcta."); return
    quitar(); time.sleep(0.5)
    with open(AQUI + "/ultimo.log", "w") as log:
        p = subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    time.sleep(3)
    if p.poll() is not None: raise Problema(f"El fondo se cerró al abrirse. Revisa {AQUI}/ultimo.log")
    print("Listo: ya está en tu escritorio.")


def main():
    a = sys.argv[1:]
    if "-h" in a or "--help" in a: print(__doc__); return
    ahorro, solo, temp = "--ahorro" in a, "--probar" in a, "--temporal" in a
    a = [x for x in a if x not in ("--ahorro", "--probar", "--temporal")]
    if not a:
        print("Arrastra aquí la carpeta del wallpaper, o pega su número o enlace de Steam.\nEscribe «quitar» para quitar el fondo animado.\n")
        x = input("> ").strip()
        if not x: return
        if not os.path.exists(x):   # al arrastrar, Terminal escapa los espacios
            try: x = " ".join(shlex.split(x)) if "\\" in x or x[0] in "'\"" else x
            except ValueError: pass
        if x.lower() != "quitar": ahorro = input("¿Modo ahorro? (s/N) ").strip().lower().startswith("s")
        a = [x]
    x = " ".join(a)
    if x.lower() == "quitar": quitar(); print("Fondo animado quitado."); return
    if solo and temp:
        with tempfile.TemporaryDirectory() as t: poner(x, ahorro, solo, t)
    else: poner(x, ahorro, solo)


try: main()
except Problema as e: print(f"\nNo se pudo: {e}"); sys.exit(1)
except (KeyboardInterrupt, EOFError): print()
