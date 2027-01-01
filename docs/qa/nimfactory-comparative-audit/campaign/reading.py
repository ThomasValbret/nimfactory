from pathlib import Path
from base64 import b64encode
import markdown,html,re
from bs4 import BeautifulSoup
a=Path(__file__).resolve().parents[1]
parts=[];nav=[]
for p in sorted((a/'reports').glob('*.md')):
 src=p.read_text()
 src=re.sub(r'\]\((?:\./)?([\w-]+)\.md\)',r'](#\1)',src).replace('](../','](')
 dom=BeautifulSoup(markdown.markdown(src,extensions=['tables','fenced_code','sane_lists']),'html.parser')
 for table in dom.find_all('table'):table.wrap(dom.new_tag('div',attrs={'class':'table'}))
 for l in dom.find_all('a',href=True):
  if l['href'].startswith('evidence/screenshots/') and (a/l['href']).is_file():
   l['href']='#shot-'+Path(l['href']).stem
 title=dom.h1.get_text()
 nav.append('<a href="#'+p.stem+'">'+html.escape(title)+'</a>')
 parts.append('<section id="'+p.stem+'">'+str(dom)+'</section>')
nav.append('<a href="#galerie">Captures des essais</a>')
parts.append('<section id="galerie"><h1>Captures des essais</h1>')
for p in sorted((a/'evidence/screenshots').glob('*.png')):
 parts.append('<figure id="shot-'+p.stem+'"><figcaption>'+p.name+'</figcaption><img loading="lazy" alt="'+p.name+'" src="data:image/png;base64,'+b64encode(p.read_bytes()).decode()+'"></figure>')
parts.append('</section>')
doc='''<!doctype html><html lang="fr"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>NimFactory · audit comparatif</title>
<style>
*{box-sizing:border-box}body{margin:0;color:#1b3242;background:#f4f6f7;font:17px/1.58 system-ui,sans-serif}nav{background:#102839;color:white;padding:2em 1.4em;font-size:14px;position:fixed;inset:0 auto 0 0;width:278px;overflow:auto}nav a{display:block;color:#dbebee;padding:.52em 0;line-height:1.35;text-decoration:none;border-bottom:1px solid #274456}nav a:hover{color:#8fe5cc}nav b{color:#9fe5d5;letter-spacing:1px}main{max-width:1220px;margin-left:278px;padding:2vw 3vw}section,header{background:white;margin-bottom:28px;padding:3vw;box-shadow:0 1px 5px #0e212512}header{border-top:5px solid #00816a}h1{font-size:clamp(28px,3vw,42px);line-height:1.14;letter-spacing:-.03em}h2{font-size:1.4em;margin-top:1.8em}h3{font-size:1.13em}h1,h2,h3{color:#11374e}a{color:#006d65}code,pre{font: .85em/1.5 monospace;background:#eff4f7}code{overflow-wrap:anywhere}pre{padding:1em;overflow:auto}td,th{padding:.68em .8em;vertical-align:top;text-align:left}th{background:#19435a;color:white}tr:nth-child(even){background:#edf4f6}table{border-collapse:collapse;font-size:.88em;width:100%}.table{overflow:auto}p,td,li{overflow-wrap:anywhere}li{margin-bottom:.55em}figure{margin:2em 0}img{max-width:100%;border:1px solid #ddd}figcaption{color:#006d65;font-weight:bold}nav p{color:#c4d2da}header div{display:grid;grid-template-columns:9em 1fr 4em;align-items:center;margin:.55em 0}i{display:block;background:#127c74;height:14px}header b{font-size:14px}header small{color:#486371} @media(max-width:850px){nav{position:static;width:auto;max-height:220px}main{margin:0;padding:10px}body{font-size:15px}section{padding:1em}table{min-width:550px}} @media print{nav{display:none}main{margin:0;padding:0}section{break-before:page;box-shadow:none;padding:0}body{font-size:10pt}tr,figure{break-inside:avoid}.table{overflow:visible}pre{white-space:pre-wrap}}
</style><nav><b>NIMFACTORY · 01.01.2027</b><p>Audit comparatif</p>'''+''.join(nav)+'''</nav><main><header><small>GÉNÉRATION LIVE · MÊME MODÈLE OPENAI · 13 OBJECTIFS</small><h2>Livraisons validées par le banc</h2>'''
for title,n in [('NimFactory 2',20),('main compact',13),('main standard',1)]:doc+=f'<div><b>{title}</b><i style="width:{n*4}%"></i><b>{n} / 25</b></div>'
doc+='''<small>Six objectifs répétés trois fois. Les rapports et captures sont intégrés. Pour ouvrir les preuves JSON, CSV et les journaux liés, utiliser cette page dans le dossier décompressé.</small></header>'''+''.join(parts)+'</main></html>'
(a/'AUDIT.html').write_text(doc)
