from live import *
def run():
 s=dataset()['D1_binary'];s.update(id='D1_order',brief="Créer une CLI Python 3 main.py standard qui renverse l’ordre de la séquence des octets lus sur stdin, sans changer la valeur d’un octet. Écrire les octets réordonnés sur stdout sans ajouter de LF, stderr vide, sortie 0. Exemple en hexadécimal : 00 41 ff devient ff 41 00.")
 s['hidden'].append(case(b'abc\x00T',b'T\x00cba'))
 save(A/'campaign/scenarios/D1_order.json',dict(brief=s['brief'],public=s['public'],id=s['id'],maxUSD=1.5,timeout=420,oracle='D1_binary renforcé par un vecteur asymétrique'))
 with tempfile.TemporaryDirectory(dir=W) as t:
  for code,ok in [(s['reference']['main.py'],True),('import sys;sys.stdout.buffer.write(bytes(x^255 for x in sys.stdin.buffer.read()))',False)]:
   assert check(Path(t),s['hidden'],['python3','-c',code])['passed']==ok
 for pref in ['special_nimfactory2','compact_main','live_main']:
  id=pref+'_openai_D1_order_1'
  if pref=='special_nimfactory2':live2(id,s)
  else:simulate(id,s,None,'live','openai')
  if any(c['unknown'] for c in json.loads((A/'results/reservations.json').read_text())[id]['calls']):raise RuntimeError('issue inconnue')
if __name__=='__main__':run()
