from gateway import *
def normalize(o):
 if 'objective_contract' in o:
  for f in ('objective_contract','mandate_sketch'):o[f]['goal']=o[f]['goal'].strip()
if __name__=='__main__':
 for id in ('D1_nim','D2_nim','D2_node','D2_go'):
  s=dataset()[id];simulate('clean_'+id,s,s['reference'],'corrected',transform=normalize)
