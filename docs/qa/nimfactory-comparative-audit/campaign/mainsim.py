from gateway import *
def patch(id):
 def f(o):
  if 'steps' not in o:return
  w=o['steps'][0]
  if id=='cycle':w['depends_on']=['s1']
  if id=='missing':w['depends_on']=['ghost']
  if id=='weak':o['objective_contract']['goal']='print'
  if id=='optional':o['optional_questions']=[dict(id='q1',question='Langue ?',assumption='fr'),dict(id='q2',question='Nom ?',assumption='test')]
  if id=='hierarchy':w['group_path']=['app','cli']
  if id=='skill':w['agent_profile']={'required_skills':['missing-skill']}
  if id=='conflict':o['steps'].append(dict(w,id='s2'))
  if id=='outside':w['target_files']=['../other.py']
  if id=='fileonly':
   w['postconditions']=o['final_criteria']=o['objective_contract']['checks']=['file_exists:main.py']
  if id=='badtest':w['postconditions'][-1]['stdout_exact']='wrong\n'
  if id=='explicit':
   w['postconditions'].append(dict(w['postconditions'][-1],argv=['python3','main.py','m','n'],stdout_exact='n  m\n'))
 return f
def run():
 ds=dataset();s=ds['D1_pairs']
 for id,v in mutations().items():
  scenario=dict(s,public=[case()]) if id=='F_silent' else s
  simulate(id,scenario,{'main.py':v},'mutant')
 for id in ('429','503','invalid','empty','truncated'):simulate('G_'+id,s,s['reference'],id)
 for id in ('cycle','missing','weak','hierarchy','optional','skill','conflict','outside','fileonly','explicit','badtest'):
  simulate(('F_' if id in ('badtest','explicit') else 'E_')+id,s,{'main.py':mutations()['F_constant']} if id in ['weak','explicit'] else s['reference'],'fault',transform=patch(id))
 for id,s in ds.items():simulate(id,s,s['reference'])
if __name__=='__main__':run()
