from main_native import *
import hashlib
def boxed(key,libs,args):
 parts=['bwrap','--unshare-all','--die-with-parent','--new-session','--proc','/proc','--dev','/dev','--tmpfs','/tmp','--chdir','/tmp']
 for x in ['libc.so.6','libm.so.6','libz.so.1','libzstd.so.1',*libs]:
  src=Path('/usr/lib/x86_64-linux-gnu')/x
  parts.extend(['--ro-bind',str(src.resolve()),'/lib/x86_64-linux-gnu/'+x])
 target='/lib64/ld-linux-x86-64.so.2'
 parts.extend(['--ro-bind',str(Path(target).resolve()),target,'--ro-bind',str(S/'build'/args[0]),'/probe','/probe',*args[1:]])
 log=R/'evidence'/'builds'/('main-boot-'+key+'.log')
 st=time.monotonic()
 with log.open('wb') as out:
  rc=sp.call(parts,env={'NIMFACTORY_DISABLE_KEYS_FILE':'1','HOME':'/tmp'},stdout=out,stderr=sp.STDOUT,timeout=15)
 print(key,rc,flush=True)
 return dict(sha=sha,id=key,libs=libs,args=args,rc=rc,log=str(log.relative_to(R)),seconds=round(time.monotonic()-st,3))
alllibs=['libssl.so.3','libcrypto.so.3','libsqlite3.so.0']
data=[]
for client in ['nimfactory_cli','nimfactory-studio']:
 for mode,libs in [('all',alllibs),('noSSL',alllibs[-1:]),('noSQLite',alllibs[:-1])]:
  data.append(boxed(client+'-'+mode,libs,[client,'--help']))
data.append(boxed('create',alllibs,['nimfactory_cli','project','create','--store','/tmp/db','--cwd','/tmp','--project-id','bare','--objective','Count users']))
(R/'results/main/native-boot.json').write_text(json.dumps(data,indent=2)+'\n')
run('missing-sdk','mkdir -p /tmp/missing; cp -r src config.nims SOURCE_REVISION /tmp/missing/; cd /tmp/missing; nim c --noNimblePath --hints:off --warnings:off src/nimfactory_cli.nim',True)
