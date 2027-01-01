from gateway import *
if __name__=='__main__':
 p=sys.argv[1]
 for n in sys.argv[3:]:
  for sid in sys.argv[2].split(','):
   id=f'compact_main_{p}_{sid}_{n}'
   simulate(id,dataset()[sid],None,'live',p)
   m=json.loads((A/'results/reservations.json').read_text())
   if id in m and any(c['unknown'] for c in m[id]['calls']):raise RuntimeError('Issue financière inconnue')
