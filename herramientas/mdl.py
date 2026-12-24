"""Muestra la estructura de un puppet .mdl. Uso: python3 -I mdl.py archivo.mdl"""
import sys,struct
b=open(sys.argv[1],'rb').read();p=0
def r(f):
    global p
    v=struct.unpack_from('<'+f,b,p);p+=struct.calcsize('<'+f);return v if len(v)>1 else v[0]
def s():
    global p
    e=b.index(b'\0',p);v=b[p:e].decode('utf8','replace');p=e+1;return v
i=b.index(struct.pack('<I',0x01800009),20);print('pre',b[9:i].hex());p=i+4
vs=r('I');print('verts',vs/52);p+=vs;n=r('I');print('indices',n/2);p+=n
print('next',p,b[p:p+80])
j=b.index(b'MDLS',p);print('gap',b[p:j][:64].hex(),j-p);p=j;print(s());end=r('I');bn=r('H');print('end',end,'bones',bn,r('H'))
for k in range(bn):
    nm=s();u=r('i');par=r('i');sz=r('I');m=struct.unpack_from('<16f',b,p);p+=sz;sim=s()
    print(k,repr(nm),u,par,sz,[round(x,2) for x in m],sim[:60])
print('post',p,b[p:p+40].hex())
j=b.index(b'MDLA',p);print('MDLA at',j,'mdls end',end);p=j;print(s(),r('I'));an=r('I');print('anims',an)
for a in range(an):
    print('at',p,b[p:p+90])
    ident=r('i');u=r('i');nm=s();mode=s();fps=r('f');ln=r('i');u2=r('i');nb=r('I');print(ident,u,nm,mode,fps,ln,u2,nb)
    for k in range(nb):
        u3=r('i');sz=r('I');q=struct.unpack_from('<9f',b,p);q2=struct.unpack_from('<9f',b,p+36*(sz//72));print(k,u3,sz/36,[round(x,3) for x in q],[round(x,3) for x in q2]);p+=sz
    print('tail',len(b)-p,b[p:p+80].hex())
