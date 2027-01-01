from webprobe import *
if __name__=='__main__':
 path=A/'results/web_live.json'
 z=json.loads(path.read_text()) if path.exists() else {}
 for b in SHA:
  file='special_nimfactory2_openai_D4_http_1' if b=='nimfactory2' else 'compact_main_openai_D4_http_1'
  if not (A/f'results/{b}/{file}.json').exists():continue
  j=json.loads((A/f'results/{b}/{file}.json').read_text())
  if b=='nimfactory2':dest=W/'bench'/file/'output'
  else:
   root=W/'bench'/('main-'+file)
   t=j['build']['response'].get('delivered_tree','')
   if not t.startswith('/work/') or '..' in t:
    z[b]={'unavailable':j['status']};save(path,z);continue
   dest=root/'webtest';dest.mkdir(exist_ok=True)
   shutil.copytree(root/t[1:],dest/'source',dirs_exist_ok=True,symlinks=True)
   (dest/'bin').mkdir(exist_ok=True);p=dest/'bin/app';p.write_text('#!/bin/sh\nexec python3 -B /app/source/main.py');p.chmod(0o755)
  if b in z:continue
  try:z[b]=test(dest)
  except Exception as e:z[b]={'error':type(e).__name__}
  save(path,z)
 print(z)
