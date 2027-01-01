import os,re,json,http.client,time,sys
from pathlib import Path
A=Path(__file__).resolve().parents[1]
MODEL='gpt-5.4-mini-2026-03-17'
OM='mimo-v2.6-flash'
def key(provider):
 name={'openai':'OPENAI_API_KEY','ollama':'OLLAMA_API_KEY'}[provider]
 active=False
 location=os.environ.get('NFC_CREDENTIALS_FILE')
 if not location:raise RuntimeError('Définir NFC_CREDENTIALS_FILE pour les seuls essais distants autorisés.')
 with open(location) as stream:
  for line in stream:
   if line.strip().startswith('['):active=line.strip().lower() in ['[nimfactory]','[nomfactory]']
   if active and (m:=re.fullmatch(r'\s*'+name+r'\s*=\s*(\S+)\s*',line)):
    return m[1].strip('"\'')
 raise RuntimeError('identifiant indisponible')
def request(provider,path,body=None):
 assert (provider,path) in [('openai','/v1/models'),('openai','/v1/chat/completions'),('ollama','/api/tags'),('ollama','/api/chat'),('local','/api/tags'),('local','/api/chat'),('local','/api/show')]
 h={'Content-Type':'application/json'}
 if provider=='local':c=http.client.HTTPConnection('127.0.0.1',11434,timeout=140)
 else:
  c=http.client.HTTPSConnection({'openai':'api.openai.com','ollama':'ollama.com'}[provider],timeout=140)
  h['Authorization']='Bearer '+key(provider)
 try:
  c.request('GET' if body is None else 'POST',path,body,h)
  r=c.getresponse()
  return r.status,r.read()
 finally:c.close()
if __name__=='__main__':
 d={}
 for p in ('local','ollama','openai'):
  try:
   t=time.time()
   status,raw=request(p,'/v1/models' if p=='openai' else '/api/tags')
   models=[m.get('id',m.get('name')) for m in (json.loads(raw).get('data' if p=='openai' else 'models',[]) if status==200 else [])]
   d[p]=dict(status=status,count=len(models),selected=[m for m in models if m in [OM,MODEL,'qwen3:4b','qwen3:8b','gpt-5.4-mini']],seconds=time.time()-t)
   if p=='local':
    status,raw=request(p,'/api/show',b'{"model":"qwen3:4b"}')
    meta=json.loads(raw)
    d[p].update(remote=bool(meta.get('remote_host')),capabilities=meta.get('capabilities'),format=meta.get('details',{}).get('format'))
  except Exception as e:d[p]={'error':type(e).__name__}
 print(d)
 (A/'results/providers.json').write_text(json.dumps(d,indent=2))
