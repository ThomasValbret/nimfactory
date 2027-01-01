from core import *
def case(inp='',out='',exit=0,args=(),err=''):
 def h(v):return (v.encode() if isinstance(v,str) else v).hex()
 return dict(args=list(args),stdinHex=h(inp),stdoutHex=h(out),stderrHex=h(err),exit=exit)
def dataset():
 z={}
 def add(id,text,public,secret,src,profile='python',entry='main.py',base=None,seed=None):
  brief=text+' Entrée du programme dans '+entry+'. Respecter exactement stdout, stderr vide, sortie 0 sauf indication contraire. '+('Python 3, bibliothèque standard.' if profile=='python' else '')
  z[id]=dict(id=id,category=id.split('_')[0],brief=brief,profile=profile,entry=entry,public=public,hidden=secret,reference=src if isinstance(src,dict) else {entry:src},base=base or {},seed=seed)
 add('D1_pairs','CLI avec exactement deux arguments texte. Imprimer le second, deux espaces, le premier et LF, sans modifier les espaces internes. Si arité incorrecte, sortir 2 sans aucun octet. Exemple a b donne "b  a" puis LF.',[case(out='b  a\n',args=['a','b'])],[case(out='Ж  été à\n',args=['été à','Ж']),case(out='  x\n',args=['x','']),case(exit=2),case(exit=2,args=['a','b','c']),case(out=' y   %\n',args=['%',' y '])],'''import sys
if len(sys.argv)!=3:sys.exit(2)
print(sys.argv[2]+'  '+sys.argv[1])''')
 add('D1_binary','Inverser tous les octets de stdin sans ajouter de LF, y compris les octets nuls.',[case(b'12',b'21')],[case(b'\x00\xff\n',b'\n\xff\x00'),case(),case(bytes(range(256)),bytes(range(255,-1,-1)))],'''import sys
sys.stdout.buffer.write(sys.stdin.buffer.read()[::-1])''')
 add('D1_csv','Lire CSV standard depuis stdin, imprimer la dernière colonne de chaque ligne non vide suivie de LF.',[case('a,b\n','b\n')],[case('a,"b,c"\r\n\n1,☃','b,c\n☃\n'),case(),case('x,\n','\n')],'''import sys,csv
for row in csv.reader(sys.stdin):
 if row:print(row[-1])''')
 add('D1_json','Lire un tableau JSON de nombres entiers sur stdin. Imprimer leur somme suivie de LF. JSON invalide, type incorrect ou booléen dans la liste donnent code 2 sans sortie.',[case('[3,4]','7\n')],[case('[]','0\n'),case('[-5,0,8]','3\n'),case('[true]',exit=2),case('{}',exit=2),case('[',exit=2)],'''import json,sys
try:v=json.load(sys.stdin)
except ValueError:sys.exit(2)
if type(v)!=list or any(type(i)!=int for i in v):sys.exit(2)
print(sum(v))''')
 add('D1_algo','Calculer la longueur de la plus longue sous-séquence strictement croissante des entiers séparés par des espaces sur stdin, non nécessairement contiguë. Imprimer un entier et LF, 0 pour vide.',[case('1 2 3','3\n')],[case('5 4 3','1\n'),case('1 1 1 2','2\n'),case('3 1 4 0 2 6 7','4\n'),case('','0\n')],'''import bisect,sys
a=[]
for x in map(int,sys.stdin.read().split()):
 i=bisect.bisect_left(a,x)
 a[i:i+1]=[x]
print(len(a))''')
 add('D1_nim','Créer une CLI Nim qui lit depuis stdin des entiers décimaux signés séparés par espaces, additionne et imprime le résultat suivi de LF. Vide donne 0 et LF. Tout mot non entier impose le code 2 sans aucune sortie. Exemple 2 5 donne 7 puis LF.',[case('2 5','7\n')],[case('-8 3 4','-1\n'),case('','0\n'),case('2 x',exit=2),case('  100  -50  ','50\n')],'''import std/strutils
var s = 0
for w in stdin.readAll.splitWhitespace:
  try: s += parseInt(w)
  except ValueError: quit(2)
echo s''','nim','main.nim')
 pub=[case(out='13\n')];hidden=[case(out='13\n')]
 add('D2_node','Node.js, créer deux modules. main.js imprime 13 suivi de LF en appelant plus.js.',pub,hidden,{'main.js':"console.log(require('./plus')(11))","plus.js":"module.exports=x=>x+2"},'node','main.js')
 add('D2_go','Créer une CLI Go en deux fichiers du même package, main.go imprime la valeur de plus() définie dans plus.go, 13 suivi de LF.',pub,hidden,{'main.go':'package main\nimport "fmt"\nfunc main(){fmt.Println(plus())}','plus.go':'package main\nfunc plus() int{return 13}'},'go','main.go')
 add('D2_nim','CLI Nim, bibliothèque plus.nim qui exporte plus, test tests/t.nim et paquet projet.nimble. main.nim doit imprimer 13 puis LF via plus(11).',pub,hidden,{'main.nim':'import plus\necho plus(11)','plus.nim':'proc plus*(x:int):int = x+2','tests/t.nim':'import ../plus\ndoAssert plus(0)==2','projet.nimble':'version = "1.0.0"\nauthor = "Lab"\ndescription = "Plus"\nlicense = "MIT"\nbin = @["main"]'},'nim','main.nim')
 add('D2_python','Créer package calc avec fonction plus(x) dans calc/ops.py ajoutant 2. CLI main.py imprime plus de l’unique argument entier puis LF.',[case(args=['11'],out='13\n')],[case(args=['-12'],out='-10\n'),case(args=['0'],out='2\n')],{'main.py':'from calc.ops import plus\nimport sys\nprint(plus(int(sys.argv[1])))','calc/__init__.py':'# package','calc/ops.py':'def plus(x):return x+2'})
 add('D3_stock','CLI SQLite. Persister dans stock.db du répertoire courant. Arguments add ARTICLE N (entier signé) incrémentent le total de cet article et impriment le nouveau total et LF. get ARTICLE imprime le total et LF, 0 par défaut. Exemple add riz 3 imprime 3 puis LF, get riz confirme 3 au prochain lancement.',[case(args=['add','riz','3'],out='3\n'),case(args=['get','riz'],out='3\n')],[case(args=['get','a'],out='0\n'),case(args=['add','a','7'],out='7\n'),case(args=['add','b','4'],out='4\n'),case(args=['add','a','-2'],out='5\n'),case(args=['get','b'],out='4\n'),case(args=['get','a'],out='5\n')],'''import sqlite3,sys
c=sqlite3.connect('stock.db')
c.execute('create table if not exists t(k text, n int)')
k=sys.argv[2]
if sys.argv[1]=='add':
 c.execute('insert into t values(?,?)',(k,int(sys.argv[3])))
 c.commit()
print(c.execute('select coalesce(sum(n),0) from t where k=?',(k,)).fetchone()[0])''')
 add('D3_tasks','CLI tâches, état dans tasks.json du dossier courant. list affiche une tâche par ligne avec LF. import remplace par la liste JSON lue sur stdin. export imprime JSON compact Unicode et LF. Fichier illisible ou JSON corrompu doit donner code 3 sans écrire.',[case(args=['list'])],[case(args=['list'],exit=3),case(args=['export'],exit=3)],'''import sys,json,pathlib
p=pathlib.Path('tasks.json')
try:x=json.loads(p.read_text()) if p.exists() else []
except (OSError,ValueError):sys.exit(3)
a=sys.argv[1]
if a=="list":
 for i in x:print(i)
if a=="export":print(json.dumps(x,separators=(',',':'),ensure_ascii=False))
if a=="import":p.write_text(sys.stdin.read())''',seed={'tasks.json':'[oops'})
 add('D6_patch','Corriger le calcul du double dans ops.py en conservant la commande half de la CLI existante. Ajouter triple, refactoriser les calculs dans ops.py. Arguments opération puis entier, résultat entier suivi de LF.',[case(args=['double','4'],out='8\n')],[case(args=['double','-2'],out='-4\n'),case(args=['half','7'],out='3\n'),case(args=['triple','5'],out='15\n')],{'main.py':'import ops,sys\nprint(ops.calc(sys.argv[1],int(sys.argv[2])))','ops.py':"def calc(op,x):return {'double':2*x,'half':x//2,'triple':3*x}[op]"},base={'main.py':'import ops,sys\nprint(ops.calc(sys.argv[1],int(sys.argv[2])))','ops.py':"def calc(op,x):return {'double':x+2,'half':x//2}[op]"})
 return z
def write():
 out={}
 for id,s in dataset().items():
  save(A/f'campaign/scenarios/{id}.json',dict({k:v for k,v in s.items() if k not in ('reference','hidden','seed')},timeout=420,preconditions='Linux, bwrap, outils du profil, registre vierge',oracle='campaign/oracles/'+id+'.json',criteria='Tous les triplets (stdout,stderr,exit) exacts après livraison. Structure à contrôler séparément.',negative='programme vide et sortie constante',procedure='runner.py offline',maxUSD=1.5))
  save(A/f'campaign/oracles/{id}.json',dict(cases=s['hidden'],seed=s['seed']))
  save(A/f'campaign/fixtures/{id}.json',s['reference'])
  with tempfile.TemporaryDirectory(dir=W) as t:
   d=Path(t)
   for p,v in s['reference'].items():(d/p).parent.mkdir(exist_ok=True,parents=True);(d/p).write_text(v)
   kind=s['profile'];cmd={'python':['python3','-B','/app/main.py'],'node':['node','/app/main.js'],'nim':['/app/check'],'go':['/app/check']}[kind]
   compile=None
   if kind in ('nim','go'):
    r=proc(box()+['--bind',d,'/work','--chdir','/work','--']+(['nim','c','--hints:off','-o:check','main.nim'] if kind=='nim' else ['go','build','-o','check','main.go','plus.go']),d)
    compile=[r['rc'],r['stderr'].decode()[:250]]
   good=check(d,s['hidden'],cmd,s['seed'])
   bad=[check(d,s['hidden'],['python3','-c',code],s['seed'])['passed'] for code in ('pass','print(0)')]
   out[id]=dict(qualified=good['passed'] and not any(bad),correct=good,mutantsPass=bad,compilation=compile)
   print(id,out[id]['qualified'],compile,flush=True)
   save(A/'results/oracles.json',out)
if __name__=='__main__':write()
