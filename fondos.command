#!/usr/bin/env -S python3 -I
"""Elige y cambia fondos animados desde la terminal. Doble clic, o: ./fondos.command"""
import curses, json, locale, os, random, re, shutil, signal, subprocess, sys, time, unicodedata

AQUI = os.path.dirname(os.path.realpath(__file__))
PONER, DATOS = AQUI + "/poner-fondo.command", AQUI + "/mis-fondos.json"


def steam():
    """Carpeta steamapps: la primera línea de steam.txt, o la instalación normal de Steam."""
    try: r = open(AQUI + "/steam.txt", encoding="utf-8").readline().strip()
    except OSError: r = ""
    return os.path.expanduser(r or "~/Library/Application Support/Steam/steamapps").rstrip("/")


WORKSHOP = steam() + "/workshop/content/431960"
TIPOS, NOMBRE = ["todos", "video", "scene", "sin avisos", "favoritos", "omitidos"], {"video": "Video", "scene": "Escena", "web": "Web"}
CADA = [0, 5, 15, 30, 60]
AYUDA = [("↑ ↓", "moverte por la lista"), ("Enter", "poner ese fondo"), ("x", "quitar el fondo del escritorio (sigue en la lista)"), ("o", "omitir de la lista, o devolverlo (se ven con t: omitidos)"),
         ("O", "omitir de una vez todos los que no abren"), ("z", "poner uno al azar"),
         ("/", "buscar por nombre o número (Esc borra la búsqueda)"), ("t", "filtrar: todos, video, escena, sin avisos, favoritos, omitidos"),
         ("f", "marcar o desmarcar favorito"), ("v", "ver la vista previa (otra vez: cerrarla)"), ("a", "modo ahorro sí/no (solo escenas)"),
         ("c", "cambio automático: no, 5, 15, 30 o 60 minutos"), ("n", "anotar qué se ve mal, para corregirlo después"),
         ("m", "mapear: sincroniza con Steam Workshop y revisa todos (otra vez: parar)"),
         ("r", "volver a leer los wallpapers de Steam"), ("q", "salir; el fondo se queda puesto")]


def ancho(c):
    if unicodedata.combining(c) or unicodedata.category(c) in ("Cf", "Mn", "Me"): return 0
    return 2 if unicodedata.east_asian_width(c) in "WF" else 1

def ajustar(s, n):
    """Recorta o rellena a n columnas; el chino y los emojis ocupan dos."""
    o, w = "", 0
    for c in s:
        if unicodedata.category(c) == "Cc": continue
        k = ancho(c)
        if w + k > n: return o[:-1] + "…" + " " * (n - w + ancho(o[-1]) - 1) if o and n > 1 else " " * n
        o += c; w += k
    return o + " " * max(0, n - w)


class App:
    def __init__(self):
        self.d = {"favoritos": [], "resultado": {}, "notas": {}, "faltan": {}, "omitidos": [], "ahorro": False}
        try: self.d.update(json.load(open(DATOS, encoding="utf-8")))
        except FileNotFoundError: pass
        except (OSError, ValueError):   # no perder lo que hubiera
            os.replace(DATOS, DATOS + ".dañado")
        self.busca, self.tipo, self.i, self.top = "", 0, 0, 0
        self.trabajo = self.previa = self.actual = None
        self.msg, self.cada, self.sig, self.visto, self.ayuda = "", 0, 0, 0, False
        self.cola, self.mapeo, self.total, self.cambios = [], [], 0, ""
        self.leer(); self.ver_actual()
        ids = [w["id"] for w in self.lista()]
        if self.actual in ids: self.i = ids.index(self.actual)

    def guardar(self):
        t = DATOS + ".tmp"
        with open(t, "w", encoding="utf-8") as f: json.dump(self.d, f, ensure_ascii=False, indent=1)
        os.replace(t, DATOS)

    def leer(self):
        self.todos = []
        try: ids = os.listdir(WORKSHOP)
        except OSError: self.i = 0; self.msg = "No encuentro los wallpapers. Revisa steam.txt o si el disco está conectado."; return
        for i in ids:
            c = f"{WORKSHOP}/{i}"
            try: p = json.load(open(c + "/project.json", encoding="utf-8-sig"))
            except (OSError, ValueError): continue
            self.todos.append({"id": i, "titulo": str(p.get("title") or i).strip(), "tipo": str(p.get("type", "")).lower(),
                               "previa": os.path.join(c, str(p.get("preview") or "preview.jpg"))})
        self.todos.sort(key=lambda w: w["titulo"].casefold())

    def lista(self):
        t, q = TIPOS[self.tipo], self.busca.casefold()
        return [w for w in self.todos if (w["id"] in self.d["omitidos"]) == (t == "omitidos") and (t in ("todos", "omitidos") or w["tipo"] == t or t == "favoritos" and w["id"] in self.d["favoritos"]
                or t == "sin avisos" and self.d["resultado"].get(w["id"]) == "bien")
                and (q in w["titulo"].casefold() or q in w["id"])]

    def ver_actual(self):
        """Mira qué fondo está puesto de verdad, aunque se haya puesto desde otro sitio."""
        self.visto = time.time(); self.actual = None
        r = subprocess.run(["ps", "-U", str(os.getuid()), "-xo", "command="], capture_output=True, text=True, errors="replace")
        for l in r.stdout.splitlines():
            if l.startswith((AQUI + "/escena ", AQUI + "/fondo ")):
                m = re.search(r"/(?:escenas|431960|videos)/(\d+)", l); self.actual = m[1] if m else "?"

    def poner(self, w):
        if self.trabajo: self.msg = "Espera a que termine el cambio actual."; return
        self.trabajo = (w, subprocess.Popen([PONER, w["id"]] + (["--ahorro"] if self.d["ahorro"] else []), stdin=subprocess.DEVNULL,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"))
        self.msg = f"Preparando «{w['titulo']}»…"

    def revisar(self):
        if self.trabajo and self.trabajo[1].poll() is not None:
            w, p = self.trabajo; self.trabajo = None; s = p.stdout.read(); p.stdout.close()
            res, faltan = self.anotar(w, p.returncode, s)
            if res == "falla": self.msg = faltan[0]
            else: self.msg = f"Puesto: {w['titulo']}" + (f"  (puede verse incompleto: {len(faltan)} avisos)" if faltan else "")
            self.guardar(); self.ver_actual()
        self.mapear()
        if time.time() - self.visto > 5 and not self.trabajo: self.ver_actual()
        if self.cada and time.time() >= self.sig and not self.trabajo:
            self.sig = time.time() + self.cada * 60; self.azar()

    def anotar(self, w, codigo, s):
        """Guarda si funciona y qué le falta."""
        if codigo: res, faltan = "falla", (s.split("No se pudo:")[-1].strip().splitlines() or ["No se pudo abrir."])[:1]
        else:
            faltan = [re.sub(r"^(aviso|tipo no soportado): ", "", l[4:]) for l in s.splitlines() if l.startswith("  - ")]
            res = "parcial" if faltan else "bien"
        self.d["resultado"][w["id"]] = res
        if faltan: self.d["faltan"][w["id"]] = faltan
        else: self.d["faltan"].pop(w["id"], None)
        return res, faltan

    def mapear(self):
        """Avanza la revisión de todos, de tres en tres, sin tocar el escritorio."""
        if not self.total: return
        for x in self.mapeo[:]:
            w, p = x
            if p.poll() is not None: self.mapeo.remove(x); self.anotar(w, p.returncode, p.stdout.read()); p.stdout.close(); self.guardar()
        while self.cola and len(self.mapeo) < 3:
            w = self.cola.pop(0)
            self.mapeo.append((w, subprocess.Popen([PONER, w["id"], "--probar", "--temporal"], stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")))
        if not self.mapeo:
            self.total = 0; r = [self.d["resultado"].get(w["id"]) for w in self.todos]
            self.msg = self.cambios + f"Mapa listo: {r.count('bien')} sin avisos, {r.count('parcial')} incompletos, {r.count('falla')} no abren."

    def sincronizar(self):
        """Olvida lo que ya no está en Workshop. Devuelve (nuevos, quitados), o None si no es seguro limpiar."""
        try: hay = {e.name for e in os.scandir(WORKSHOP) if e.is_dir() and any(os.scandir(e.path))}
        except OSError: return None
        if not hay: return None   # SSD desconectado o Steam a medias: no se borra nada
        self.ver_actual(); d = self.d
        nuevos = [w for w in self.todos if w["id"] not in d["resultado"]]
        fuera = {i for i in [*d["resultado"], *d["faltan"], *d["favoritos"], *d["omitidos"], *d["notas"]] if i not in hay}
        for carpeta, patron in (("escenas", r"(\d+)"), ("videos", r"(\d+)-.*\.mp4")):   # copias que creó poner-fondo
            base = f"{AQUI}/{carpeta}"
            for n in os.listdir(base) if os.path.isdir(base) else []:
                m = re.fullmatch(patron, n)
                if not m or m[1] in hay or m[1] == self.actual: continue   # el que está puesto se conserva
                fuera.add(m[1]); x = f"{base}/{n}"
                shutil.rmtree(x, ignore_errors=True) if carpeta == "escenas" else os.remove(x)
        for i in fuera:
            d["resultado"].pop(i, None); d["faltan"].pop(i, None)
            for k in ("favoritos", "omitidos"):
                if i in d[k]: d[k].remove(i)
            if i in d["notas"]: d.setdefault("notas_antiguas", {})[i] = d["notas"].pop(i)   # lo que escribiste no se pierde
        self.guardar(); return len(nuevos), len(fuera)

    def parar_mapeo(self):
        for _, p in self.mapeo: p.send_signal(signal.SIGINT)   # así borra sus archivos temporales
        for _, p in self.mapeo: p.wait(); p.stdout.close()
        self.cola, self.mapeo, self.total = [], [], 0

    def azar(self):
        l = [w for w in self.lista() if w["id"] != self.actual and w["tipo"] in ("video", "scene") and self.d["resultado"].get(w["id"]) != "falla"]
        if l: self.poner(random.choice(l))
        else: self.msg = "No hay otro fondo para elegir en esta lista."

    def cerrar_previa(self):
        if self.previa and self.previa.poll() is None: self.previa.terminate(); self.previa.wait(); return True
        return False

    def tecla(self, k, l):
        w = l[self.i] if l else None
        if self.ayuda: self.ayuda = False; return True
        if k in ("q", "Q"): return False
        elif k == curses.KEY_UP: self.i -= 1
        elif k == curses.KEY_DOWN: self.i += 1
        elif k == curses.KEY_PPAGE: self.i -= 10
        elif k == curses.KEY_NPAGE: self.i += 10
        elif k == curses.KEY_HOME: self.i = 0
        elif k == curses.KEY_END: self.i = len(l) - 1
        elif k in ("\n", "\r", curses.KEY_ENTER) and w: self.poner(w)
        elif k == "x":
            if self.trabajo: self.msg = "Espera a que termine el cambio actual."
            elif not self.actual: self.msg = "No hay ningún fondo puesto. Para sacar este de la lista, pulsa o."
            else: subprocess.run([PONER, "quitar"], stdout=subprocess.DEVNULL); self.cada = 0; self.ver_actual(); self.msg = "Fondo quitado del escritorio. Sigue en la lista; para omitirlo, pulsa o."
        elif k == "z": self.azar()
        elif k == "o" and w:
            o = self.d["omitidos"]; fuera = w["id"] in o; o.remove(w["id"]) if fuera else o.append(w["id"]); self.guardar()
            self.msg = f"De vuelta en la lista: {w['titulo']}" if fuera else f"Omitido: {w['titulo']}  (para verlo: t hasta «omitidos»)"
        elif k == "O":
            n = [x["id"] for x in self.todos if x["id"] not in self.d["omitidos"] and (self.d["resultado"].get(x["id"]) == "falla" or x["tipo"] not in ("video", "scene"))]
            self.d["omitidos"] += n; self.guardar(); self.msg = f"Omitidos {len(n)} que no abren." if n else "No hay wallpapers que no abran en la lista."
        elif k == "/": self.busca = self.escribir("Buscar: ", self.busca, vivo=True) or ""; self.i = 0
        elif k == "\x1b": self.busca = ""; self.i = 0
        elif k == "t": self.tipo = (self.tipo + 1) % len(TIPOS); self.i = 0
        elif k == "a": self.d["ahorro"] = not self.d["ahorro"]; self.guardar(); self.msg = "Se aplicará al poner el próximo fondo."
        elif k == "c":
            self.cada = CADA[(CADA.index(self.cada) + 1) % len(CADA)]; self.sig = time.time() + self.cada * 60
            self.msg = f"Cambiará cada {self.cada} min, entre los de esta lista y mientras no cierres la app." if self.cada else "Cambio automático desactivado."
        elif k == "m":
            if self.total: self.parar_mapeo(); self.msg = "Mapeo detenido; lo ya revisado quedó guardado."
            else:
                self.leer(); c = self.sincronizar()
                if c is None: self.msg = "No encuentro los wallpapers; no se cambió nada. Revisa steam.txt o si el disco está conectado."
                else:
                    self.cambios = f"{c[0]} nuevos, {c[1]} eliminados. " if any(c) else "Sin cambios en Workshop. "
                    self.cola = list(self.todos); self.total = len(self.cola)
        elif k == "r": self.leer(); self.msg = self.msg if not self.todos else f"{len(self.todos)} wallpapers encontrados."
        elif k == "?": self.ayuda = True
        elif k == "f" and w:
            f = self.d["favoritos"]; f.remove(w["id"]) if w["id"] in f else f.append(w["id"]); self.guardar()
        elif k == "v" and w:
            if not self.cerrar_previa():
                if os.path.isfile(w["previa"]): self.previa = subprocess.Popen(["qlmanage", "-p", w["previa"]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                else: self.msg = "Este wallpaper no trae vista previa."
        elif k == "n" and w:
            t = self.escribir("¿Qué se ve mal? ", self.d["notas"].get(w["id"], {}).get("nota", ""))
            if t is not None:
                if t.strip(): self.d["notas"][w["id"]] = {"titulo": w["titulo"], "nota": t.strip()}; self.msg = "Nota guardada."
                else: self.d["notas"].pop(w["id"], None); self.msg = "Sin nota."
                self.guardar()
        return True

    def escribir(self, rotulo, texto, vivo=False):
        """Línea de texto. Enter acepta y Esc cancela."""
        curses.curs_set(1)
        try:
            while True:
                if vivo: self.busca = texto; self.i = 0
                self.revisar(); self.pintar(rotulo + texto)
                try: k = self.s.get_wch()
                except curses.error: continue
                if k in ("\n", "\r", curses.KEY_ENTER): return texto
                if k == "\x1b": return None
                if k in ("\x7f", "\b", curses.KEY_BACKSPACE): texto = texto[:-1]
                elif isinstance(k, str) and k.isprintable(): texto += k
        finally: curses.curs_set(0)

    def linea(self, y, s, a=0):
        h, w = self.s.getmaxyx()
        if 0 <= y < h:
            try: self.s.addstr(y, 0, ajustar(s, w - 1), a)
            except curses.error: pass

    def pintar(self, entrada=None):
        s = self.s; s.erase(); h, w = s.getmaxyx(); l = self.lista(); C = curses.color_pair
        self.i = max(0, min(self.i, len(l) - 1))
        if h < 10 or w < 50: self.linea(0, "Agranda un poco la ventana."); s.refresh(); return l
        self.linea(0, f" FONDOS ANIMADOS   {len(l)} de {len(self.todos)}", C(1) | curses.A_BOLD)
        if self.total: self.linea(0, f" FONDOS ANIMADOS   Mapeando {self.total - len(self.cola) - len(self.mapeo)} de {self.total}…  (m para parar)", C(3) | curses.A_BOLD)
        act = next((x["titulo"] for x in self.todos if x["id"] == self.actual), "otro" if self.actual else "ninguno")
        self.linea(1, f" Puesto: {act}", C(2))
        falta = f" (en {max(0, int(self.sig - time.time())) // 60 + 1})" if self.cada else ""
        self.linea(2, f" Mostrando: {'escena' if TIPOS[self.tipo] == 'scene' else TIPOS[self.tipo]}   Ahorro: {'sí' if self.d['ahorro'] else 'no'}   "
                      f"Cambio automático: {f'cada {self.cada} min' + falta if self.cada else 'no'}" + (f"   Búsqueda: {self.busca}" if self.busca else ""), curses.A_DIM)
        alto = h - 7
        if self.ayuda:
            for n, (k, t) in enumerate(AYUDA[:h - 6]): self.linea(4 + n, f"   {k:<7}{t}")
            self.linea(h - 1, " Pulsa cualquier tecla para volver", C(1)); s.refresh(); return l
        self.top = max(0, min(self.top, self.i, max(0, len(l) - alto))) if self.i < self.top or self.top > max(0, len(l) - alto) else max(self.top, self.i - alto + 1)
        if not l: self.linea(5, "   No hay wallpapers que coincidan.")
        for n, x in enumerate(l[self.top:self.top + alto]):
            r = self.d["resultado"].get(x["id"]); sel = self.top + n == self.i
            marca = ("▶" if x["id"] == self.actual else " ") + ("★" if x["id"] in self.d["favoritos"] else " ") + ("✎" if x["id"] in self.d["notas"] else " ")
            est = {"bien": "", "parcial": "incompleto", "falla": "no abre"}.get(r, "")
            if x["tipo"] not in ("video", "scene"): est = "no compatible"
            tit = max(10, w - 1 - 34)
            self.linea(4 + n, f" {marca} {ajustar(x['titulo'], tit)} {NOMBRE.get(x['tipo'], '?'):<7}{est:<14}",
                       curses.A_REVERSE if sel else C(2) if x["id"] == self.actual else C(3) if est else 0)
        nota = self.d["notas"].get(l[self.i]["id"], {}).get("nota") if l else None
        self.linea(h - 2, " " + (self.msg or (f"Nota: {nota}" if nota else "Falta: " + " · ".join(self.d["faltan"][l[self.i]["id"]]) if l and l[self.i]["id"] in self.d["faltan"] else f"Número: {l[self.i]['id']}" if l else "")), C(3))
        if entrada is not None:
            self.linea(h - 1, " " + entrada, curses.A_BOLD); s.move(h - 1, min(w - 2, 1 + sum(map(ancho, entrada))))
        else: self.linea(h - 1, " Enter poner · / buscar · t tipo · f fav · v ver · z azar · x quitar · o omitir · m mapear · ? ayuda · q salir", C(1))
        s.refresh(); return l

    def correr(self, s):
        self.s = s; curses.curs_set(0); curses.use_default_colors(); s.timeout(300)
        for n, c in ((1, curses.COLOR_CYAN), (2, curses.COLOR_GREEN), (3, curses.COLOR_YELLOW)): curses.init_pair(n, c, -1)
        try:
            while True:
                self.revisar(); l = self.pintar()
                try: k = s.get_wch()
                except curses.error: continue
                if k == curses.KEY_RESIZE: continue
                if not self.trabajo: self.msg = ""
                if not self.tecla(k, l): return
        finally: self.cerrar_previa(); self.parar_mapeo()


if __name__ == "__main__":
    if not sys.stdin.isatty(): sys.exit("Ábrelo en una ventana de Terminal.")
    locale.setlocale(locale.LC_ALL, ""); os.environ.setdefault("ESCDELAY", "25")
    a = App()
    try: curses.wrapper(a.correr)
    except KeyboardInterrupt: pass
    if a.trabajo: print("Terminando de poner el fondo…"); a.trabajo[1].wait()
