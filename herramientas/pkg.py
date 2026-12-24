"""Extrae un scene.pkg de Wallpaper Engine. Uso: python3 -I pkg.py scene.pkg carpeta_destino"""
import sys,os,struct
src,dst=sys.argv[1],os.path.realpath(sys.argv[2])
b=open(src,'rb').read(); p=0
def u():
    global p
    v=struct.unpack_from('<I',b,p)[0]; p+=4; return v
def s():
    global p
    n=u()
    if p+n>len(b): raise SystemExit('pkg dañado')
    v=b[p:p+n].decode('utf-8'); p+=n; return v
ver=s()
if not ver.startswith('PKGV'): raise SystemExit('no es un pkg')
es=[(s(),u(),u()) for _ in range(u())]
base=p
print(ver,len(es),'archivos')
for n,o,z in es:
    out=os.path.realpath(os.path.join(dst,n))
    if not out.startswith(dst+os.sep): raise SystemExit('ruta insegura: '+n)
    if base+o+z>len(b): raise SystemExit('fuera de rango: '+n)
    os.makedirs(os.path.dirname(out),exist_ok=True)
    d=b[base+o:base+o+z]; open(out,'wb').write(d)
    print(f'{z:>10} {n}', d[:70] if n.endswith('.tex') else '')
